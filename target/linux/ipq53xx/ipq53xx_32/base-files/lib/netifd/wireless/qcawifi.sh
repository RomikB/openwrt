#!/bin/sh
#
# Netifd Wireless Driver Integration for Qualcomm Direct Connect on OpenWrt 24
# Bridges netifd UCI state and ubus 'network.wireless' with qca-hostapd and qca-wpa-supplicant
#

. /lib/netifd/netifd-wireless.sh
. /lib/functions.sh
. /lib/wifi/qcawifi_modes.sh

init_wireless_driver "$@"

drv_mac80211_init_device_config() {
	config_add_string channel band htmode hwmode country txpower phy
}

drv_mac80211_init_iface_config() {
	config_add_boolean disabled mlo
	config_add_string ssid encryption key ifname mode network isolate hidden bssid wds wmm ieee80211w sae_password sae_pwe macaddr mld_mac wps_pushbutton \
		ieee80211r mobility_domain nasid reassociation_deadline ft_over_ds ft_psk_generate_local r0_key_lifetime r1_key_holder pmk_r1_push \
		ieee80211k rrm_neighbor_report rrm_beacon_report \
		ieee80211v time_advertisement time_zone wnm_sleep_mode wnm_sleep_mode_no_keys bss_transition proxy_arp extap txpower
	config_add_array radios
}

drv_mac80211_init_vlan_config() {
	:
}

drv_mac80211_init_station_config() {
	:
}

wait_hostapd_sock() {
	local sock="$1"
	local timeout="${2:-15}"
	local i=0
	while [ $i -lt $timeout ]; do
		[ -S "$sock" ] && return 0
		sleep 1
		i=$((i + 1))
	done
	return 1
}

get_target_hwmode() {
	local dev="$1"
	local ifname="$2"
	local htmode hwmode band channel

	htmode=$(uci -q get wireless."$dev".htmode)
	hwmode=$(uci -q get wireless."$dev".hwmode)
	band=$(uci -q get wireless."$dev".band)
	channel=$(uci -q get wireless."$dev".channel)

	[ -z "$channel" ] || [ "$channel" = "auto" ] || [ "$channel" = "0" ] && {
		[ "$dev" = "radio1" ] && channel=36 || channel=1
	}

	qcawifi_get_target_mode "$dev" "$ifname" "$band" "$hwmode" "$htmode" "$channel"
}

get_iface_mld_addr() {
	local ifname="$1"
	local maddr=""
	[ -d "/sys/class/net/${ifname}" ] || return 0
	maddr=$(iw dev "$ifname" info 2>/dev/null | awk '/mld_addr/ {print $2}')
	[ "$maddr" = "00:00:00:00:00:00" ] && maddr=""
	echo "$maddr"
}

stop_iface_daemons() {
	local ifname="$1"
	local kind="${2:-all}"

	if [ "$kind" = "all" ] || [ "$kind" = "hostapd" ]; then
		local hpid=$(cat "/var/run/hostapd-${ifname}.pid" 2>/dev/null)
		[ -n "$hpid" ] && kill -9 $hpid 2>/dev/null || true
		pkill -9 -f "hostapd.*${ifname}" 2>/dev/null || true
		rm -f "/var/run/hostapd-${ifname}.pid" "/var/run/hostapd-${ifname}.conf.active" "/var/run/hostapd/${ifname}"
	fi
	if [ "$kind" = "all" ] || [ "$kind" = "wpa" ]; then
		wpa_cli -g /var/run/wpa_supplicantglobal interface_remove "$ifname" >/dev/null 2>&1 || true
		local spid=$(cat "/var/run/wpa_supplicant-${ifname}.pid" 2>/dev/null)
		[ -n "$spid" ] && kill -9 $spid 2>/dev/null || true
		pkill -9 -f "wpa_supplicant.*${ifname}" 2>/dev/null || true
		rm -f "/var/run/wpa_supplicant-${ifname}.pid" "/var/run/wpa_supplicant-${ifname}.conf.active" "/var/run/wpa_supplicant/${ifname}"
	fi
}

MLD_LOCK="/var/lock/qca-wifi-mld.lock"

is_safe_mld_ifname() {
	case "$1" in
		mld*) return 0 ;;
		*)    return 1 ;;
	esac
}

mld_mac_in_use_by_links() {
	local want_mac
	want_mac=$(echo "$1" | tr 'A-Z' 'a-z')
	[ -n "$want_mac" ] || return 1
	local d name cur_mld
	for d in /sys/class/net/ath0 /sys/class/net/ath0[0-9]* /sys/class/net/ath1 /sys/class/net/ath1[0-9]*; do
		[ -d "$d" ] || continue
		name=$(basename "$d")
		cur_mld=$(get_iface_mld_addr "$name" | tr 'A-Z' 'a-z')
		[ "$cur_mld" = "$want_mac" ] && return 0
	done
	return 1
}

destroy_mld_netdev() {
	local mld_name="$1"
	[ -d "/sys/class/net/${mld_name}" ] || return 0

	# Detach from every bridge this MLD master may be enslaved to
	local br_entry br_name
	for br_entry in /sys/class/net/*/brif/"${mld_name}"; do
		[ -e "$br_entry" ] || continue
		br_name=$(basename "$(dirname "$(dirname "$br_entry")")")
		brctl delif "$br_name" "$mld_name" 2>/dev/null || true
	done

	if is_safe_mld_ifname "$mld_name"; then
		# Interface name MUST start with "mld" so qca_ol.ko NETDEV_DOWN notifier skips it.
		ip link set "$mld_name" down 2>/dev/null || true
		iw dev "$mld_name" del 2>/dev/null || true
	else
		# Legacy non-"mld*" name: down/del panics qca_ol.ko in NETDEV_DOWN notifier.
		logger -t mac80211 "WARNING: refusing down/del on non-mld* MLD netdev $mld_name (qca_ol panic guard)"
		ip link set "$mld_name" nomaster 2>/dev/null || true
	fi
}

cleanup_mld_masters() {
	local kind="$1"
	local mld_dev mld_name mld_addr patterns
	if [ "$kind" = "ap" ]; then
		patterns="/sys/class/net/mld-ap* /sys/class/net/ap-mld* /sys/class/net/hostap_mld*"
	else
		patterns="/sys/class/net/mld-sta* /sys/class/net/sta-mld*"
	fi

	for mld_dev in $patterns; do
		[ -d "$mld_dev" ] || continue
		mld_name=$(basename "$mld_dev")
		mld_addr=$(cat "$mld_dev/address" 2>/dev/null)
		if [ -n "$mld_addr" ] && [ "$mld_addr" != "00:00:00:00:00:00" ] && mld_mac_in_use_by_links "$mld_addr"; then
			continue
		fi
		destroy_mld_netdev "$mld_name"
	done
}

init_radio_device() {
	local dev="$1"
	local wlandev="wifi0"
	[ "$dev" = "radio1" ] && wlandev="wifi1"
	local country=$(uci -q get wireless."$dev".country)
	[ -z "$country" ] && country="CN"
	country=$(echo "$country" | tr 'a-z' 'A-Z')
	if [ -n "$country" ] && [ -x /usr/sbin/cfg80211tool ]; then
		local i=0
		while [ $i -lt 10 ]; do
			[ -d "/sys/class/net/${wlandev}" ] && break
			sleep 1
			i=$((i + 1))
		done
		# Strip control/binary chars (e.g. trailing ASCII 0x04) returned by driver
		local cur_country=$(/usr/sbin/cfg80211tool "$wlandev" getCountry 2>/dev/null | awk -F: '{print $2}' | tr -cd 'A-Za-z0-9' | cut -c1-2 | tr 'a-z' 'A-Z')
		local init_file="/var/run/mac80211-${wlandev}.init"

		if [ ! -f "$init_file" ] || [ "$cur_country" != "$country" ]; then
			if [ "$cur_country" != "$country" ]; then
				/usr/sbin/cfg80211tool "$wlandev" setCountry "$country" 2>/dev/null || true
			fi
			/usr/sbin/cfg80211tool "$wlandev" bsta_fixed_idmask 255 2>/dev/null || true
			/usr/sbin/cfg80211tool "$wlandev" rpt_max_phy 1 2>/dev/null || true
			/usr/sbin/cfg80211tool "$wlandev" set_bcnburst 1 2>/dev/null || true
			/usr/sbin/cfg80211tool "$wlandev" ce_debug_stats 1 2>/dev/null || true
			/usr/sbin/cfg80211tool "$wlandev" sIgmpDscpOvrid 1 2>/dev/null || true
			/usr/sbin/cfg80211tool "$wlandev" sIgmpDscpTidMap 6 2>/dev/null || true
			/usr/sbin/cfg80211tool "$wlandev" enable_ol_stats 1 2>/dev/null || true
			/usr/sbin/cfg80211tool "$wlandev" txbf_snd_int 100 2>/dev/null || true
			/usr/sbin/cfg80211tool "$wlandev" obss_rssi_th 35 2>/dev/null || true
			/usr/sbin/cfg80211tool "$wlandev" obss_rxrssi_th 35 2>/dev/null || true
			/usr/sbin/cfg80211tool "$wlandev" discon_time 10 2>/dev/null || true
			/usr/sbin/cfg80211tool "$wlandev" reconfig_time 60 2>/dev/null || true
			/usr/sbin/cfg80211tool "$wlandev" CSwOpts 0x31 2>/dev/null || true
			sysctl -w dev.nss.n2hcfg.n2h_queue_limit_core0=256 >/dev/null 2>&1 || true
			sysctl -w dev.nss.n2hcfg.n2h_queue_limit_core1=256 >/dev/null 2>&1 || true
			ip link set "$wlandev" up 2>/dev/null || true
			touch "$init_file"
		fi
	fi
}

schedule_partner_reload() {
	local other_dev="$1"
	local require_up="${2:-0}"
	local kind="${3:-ap}"
	[ -n "$other_dev" ] || return 0
	[ "$(uci -q get wireless."${other_dev}".disabled)" = "1" ] && return 0

	local p_if="ath0" p_sta_if="ath01"
	if [ "$other_dev" = "radio1" ]; then
		p_if="ath1"
		p_sta_if="ath11"
	fi

	(
		sleep 1
		[ "$(uci -q get wireless."${other_dev}".disabled)" = "1" ] && exit 0
		if [ "$require_up" = "1" ]; then
			# Only bounce if netifd still considers partner radio up (not a global wifi down)
			ubus call network.wireless status "{\"device\":\"${other_dev}\"}" 2>/dev/null | grep -q '"up": true' || exit 0
		fi
		if [ "$kind" = "ap" ]; then
			local cur_mld want_mld
			cur_mld=$(get_iface_mld_addr "$p_if" | tr 'A-Z' 'a-z')
			want_mld=$(sed -n 's/^mld_mac_addr=//p' "/var/run/hostapd-${p_if}.conf" 2>/dev/null | head -n 1 | tr 'A-Z' 'a-z')
			[ -S "/var/run/hostapd/${p_if}" ] && [ "$cur_mld" = "$want_mld" ] && exit 0
		elif [ "$kind" = "sta" ]; then
			local cur_mld want_mld
			cur_mld=$(get_iface_mld_addr "$p_sta_if" | tr 'A-Z' 'a-z')
			want_mld=$(sed -n 's/^sta_mld_addr=//p' "/var/run/wpa_supplicant-${p_sta_if}.conf" 2>/dev/null | head -n 1 | tr 'A-Z' 'a-z')
			[ -S "/var/run/wpa_supplicant/${p_sta_if}" ] && [ "$cur_mld" = "$want_mld" ] && exit 0
		fi
		logger -t mac80211 "Reloading partner radio ${other_dev} (${kind}) to synchronize MLO state"
		ubus call network.wireless down "{\"device\":\"${other_dev}\"}" >/dev/null 2>&1 || true
		sleep 1
		ubus call network.wireless up "{\"device\":\"${other_dev}\"}" >/dev/null 2>&1 || true
	) </dev/null >/dev/null 2>&1 &
}

ensure_mld_netdev() {
	local mld_name="$1"
	local mld_mac="$2"
	local bridge="$3"
	local wlanmode="${4:-__ap}"

	[ -n "$mld_name" ] && [ -n "$mld_mac" ] || return 0

	if ! is_safe_mld_ifname "$mld_name"; then
		logger -t mac80211 "WARNING: MLD interface '$mld_name' does not start with 'mld'; qca_ol.ko will panic on NETDEV_DOWN"
	fi

	local cur_mld_mac=""
	local want_mld_mac
	want_mld_mac=$(echo "$mld_mac" | tr 'A-Z' 'a-z')
	[ -r "/sys/class/net/${mld_name}/address" ] && \
		cur_mld_mac=$(cat "/sys/class/net/${mld_name}/address" 2>/dev/null | tr 'A-Z' 'a-z')

	if [ -d "/sys/class/net/${mld_name}" ] && [ "$cur_mld_mac" != "$want_mld_mac" ]; then
		if is_safe_mld_ifname "$mld_name" && ! mld_mac_in_use_by_links "$cur_mld_mac"; then
			destroy_mld_netdev "$mld_name"
		fi
	fi

	if [ ! -d "/sys/class/net/${mld_name}" ]; then
		local mld_phy=""
		[ -f /sys/class/net/wifi0/mldphy_name ] && mld_phy=$(cat /sys/class/net/wifi0/mldphy_name 2>/dev/null)
		[ -z "$mld_phy" ] && mld_phy="mld-phy0"

		iw phy "$mld_phy" interface add "$mld_name" type "$wlanmode" mld_addr "$mld_mac" 2>/dev/null || return 0
		sleep 1
		logger -t mac80211 "MLO: created $mld_name ($mld_mac, $wlanmode) on $mld_phy"
	fi

	ip link set "$mld_name" up 2>/dev/null || true
	if [ -n "$bridge" ] && [ -d "/sys/class/net/${bridge}" ] && [ ! -d "/sys/class/net/${bridge}/brif/${mld_name}" ]; then
		brctl addif "$bridge" "$mld_name" 2>/dev/null || true
	fi
}

ensure_vap_netdev() {
	local dev="$1"
	local ifname="$2"
	local mode="$3"
	local macaddr="$4"
	local target_mode="$5"
	local channel="$6"
	local mld_mac="$7"

	if [ -d "/sys/class/net/${ifname}" ]; then
		local cur_mld=$(get_iface_mld_addr "$ifname")
		if [ "$cur_mld" = "$mld_mac" ]; then
			return 0
		fi
		# MLD mode changed for this VAP: recreate interface so umac.ko updates MLD context
		stop_iface_daemons "$ifname"
		# Never run `ip link set nomaster` on an MLD-bound slave: let `iw dev del`
		# invoke umac.ko's osif_mldev_link_delete_bond to release bonding/PPE LAG cleanly.
		[ -z "$cur_mld" ] && ip link set "$ifname" nomaster 2>/dev/null || true
		ip link set "$ifname" down 2>/dev/null || true
		iw dev "$ifname" del 2>/dev/null || true
		[ -z "$cur_mld" ] && [ -d "/sys/class/net/${ifname}" ] && wlanconfig "$ifname" destroy 2>/dev/null || true
	fi

	local wlandev="wifi0"
	local phy="phy1"
	if [ "$dev" = "radio1" ]; then
		wlandev="wifi1"
		phy="phy2"
	fi

	local i=0
	while [ $i -lt 10 ]; do
		[ -d "/sys/class/net/${wlandev}" ] && break
		sleep 1
		i=$((i + 1))
	done

	local pmode="ap"
	local wlanmode="__ap"
	if [ "$mode" = "sta" ] || [ "$mode" = "sta-wds" ] || [ "$mode" = "sta-extap" ]; then
		pmode="sta"
		wlanmode="managed"
		if [ -z "$macaddr" ] && [ -f "/sys/class/net/${wlandev}/address" ]; then
			local bmac=$(cat "/sys/class/net/${wlandev}/address" 2>/dev/null)
			if [ -n "$bmac" ]; then
				local b0=$(echo "$bmac" | cut -d: -f1)
				local b1=$(echo "$bmac" | cut -d: -f2)
				local b2=$(echo "$bmac" | cut -d: -f3)
				local b3=$(echo "$bmac" | cut -d: -f4)
				local b4=$(echo "$bmac" | cut -d: -f5)
				local b5=$(echo "$bmac" | cut -d: -f6)
				local b0_hex=$(printf "%02x" $(( 0x$b0 ^ 0x06 )))
				macaddr="${b0_hex}:${b1}:${b2}:${b3}:${b4}:${b5}"
			fi
		fi
	fi

	local bssid_opt=""
	[ -n "$macaddr" ] && bssid_opt="-bssid $macaddr"

	if [ -n "$mld_mac" ]; then
		# QSDK creates the MLO link VDEV directly via nl80211 with NL80211_ATTR_MLD_MAC
		iw phy "$phy" interface add "$ifname" type "$wlanmode" mld_addr "$mld_mac" 2>/dev/null || true
	else
		# Two-step VAP creation matching authentic Qualcomm QSDK stock trace:
		# 1. Allocate umac.ko vdev structures via wlanconfig with -cfg80211
		wlanconfig "$ifname" create wlandev "$wlandev" wlanmode "$pmode" $bssid_opt -cfg80211 2>/dev/null || \
		wlanconfig "$ifname" create wlandev "$wlandev" wlanmode "$pmode" $bssid_opt 2>/dev/null || true

		# 2. Bind nl80211 netdev
		iw phy "$phy" interface add "$ifname" type "$wlanmode" 2>/dev/null || true
	fi

	[ -n "$macaddr" ] && ip link set "$ifname" address "$macaddr" 2>/dev/null || true

	if [ -x /usr/sbin/cfg80211tool ]; then
		if [ "$pmode" = "ap" ]; then
			[ -n "$target_mode" ] && /usr/sbin/cfg80211tool "$ifname" mode "$target_mode" 2>/dev/null || true
			[ -n "$channel" ] && /usr/sbin/cfg80211tool "$ifname" channel "$channel" 0 0 0 2>/dev/null || true
			/usr/sbin/cfg80211tool "$ifname" hide_ssid 0 2>/dev/null || true
			/usr/sbin/cfg80211tool "$ifname" countryie 1 2>/dev/null || true
			/usr/sbin/cfg80211tool "$ifname" en_6g_sec_comp 1 2>/dev/null || true
			/usr/sbin/cfg80211tool "$ifname" uapsd 1 2>/dev/null || true
			/usr/sbin/cfg80211tool "$ifname" stafwd 0 2>/dev/null || true
			/usr/sbin/cfg80211tool "$ifname" vhtmubfer 1 2>/dev/null || true
			/usr/sbin/cfg80211tool "$ifname" he_mubfer 1 2>/dev/null || true
			/usr/sbin/cfg80211tool "$ifname" he_ulmumimo 1 2>/dev/null || true
			/usr/sbin/cfg80211tool "$ifname" set_eht_mu_bfmr 3 2>/dev/null || true
			/usr/sbin/cfg80211tool "$ifname" set_eht_ulmumimo 3 2>/dev/null || true
			/usr/sbin/cfg80211tool "$ifname" hlos_tidoverride 0 2>/dev/null || true
			[ "$wlandev" = "wifi0" ] && /usr/sbin/cfg80211tool "$ifname" disablecoext 1 2>/dev/null || true
			/usr/sbin/cfg80211tool "$wlandev" CSwOpts 0x31 2>/dev/null || true
		else
			# STA mode: do not force AP channel/coext/CSwOpts
			/usr/sbin/cfg80211tool "$ifname" stafwd 0 2>/dev/null || true
			/usr/sbin/cfg80211tool "$ifname" uapsd 1 2>/dev/null || true
		fi
	fi
}

apply_hostapd_post_tuning() {
	local ifname="$1"
	if [ -x /usr/sbin/cfg80211tool ]; then
		/usr/sbin/cfg80211tool "$ifname" ap_bridge 1 2>/dev/null || true
		/usr/sbin/cfg80211tool "$ifname" vhtstscap 3 2>/dev/null || true
		/usr/sbin/cfg80211tool "$ifname" dyn_bw_rts 1 2>/dev/null || true
		/usr/sbin/cfg80211tool "$ifname" meshie_disab 1 2>/dev/null || true
		/usr/sbin/cfg80211tool "$ifname" twt_responder 0 2>/dev/null || true
	fi
}

restart_hostapd_instance() {
	local ifname="$1"
	local bridge="$2"
	local target_mode="$3"
	local channel="$4"
	local conf="/var/run/hostapd-${ifname}.conf"
	local active="/var/run/hostapd-${ifname}.conf.active"
	local pid_file="/var/run/hostapd-${ifname}.pid"
	local sock_file="/var/run/hostapd/${ifname}"

	[ -f "$conf" ] || return 0

	local pids=$(pgrep -f "hostapd.*${conf}")
	if [ -n "$pids" ]; then
		# Check if driver VAP mode matches requested target_mode
		local cur_mode=""
		[ -n "$target_mode" ] && [ -x /usr/sbin/cfg80211tool ] && \
			cur_mode=$(cfg80211tool "$ifname" get_mode 2>/dev/null | awk -F: '{print $2}')

		# If socket is ready and active configuration matches AND driver mode matches, keep running instance
		if [ -S "$sock_file" ] && [ -f "$active" ] && cmp -s "$conf" "$active"; then
			if [ -z "$target_mode" ] || [ -z "$cur_mode" ] || [ "$cur_mode" = "$target_mode" ] || [ "$cur_mode" = "${target_mode}PLUS" ] || [ "$cur_mode" = "${target_mode}MINUS" ]; then
				return 0
			fi
		fi

		# If socket is still starting up, wait briefly before killing
		if [ ! -S "$sock_file" ]; then
			if wait_hostapd_sock "$sock_file" 5 && [ -f "$active" ] && cmp -s "$conf" "$active"; then
				return 0
			fi
		fi

		# Check if physical/RF parameters did NOT change between active and new config.
		# If only logical parameters (SSID, encryption, password, PMF, isolate) changed,
		# perform dynamic reload via hostapd_cli to avoid dropping RF link and triggering
		# 60-second DFS CAC on 5 GHz (160 MHz).
		if [ -S "$sock_file" ] && [ -f "$active" ]; then
			local rf_active rf_conf
			rf_active=$(grep -E '^(driver|interface|bridge|hw_mode|channel|country_code|ieee80211[a-z0-9]+|ht_capab|.*_oper_|puncture_bitmap|ssid|mld_)' "$active" 2>/dev/null)
			rf_conf=$(grep -E '^(driver|interface|bridge|hw_mode|channel|country_code|ieee80211[a-z0-9]+|ht_capab|.*_oper_|puncture_bitmap|ssid|mld_)' "$conf" 2>/dev/null)
			if [ "$rf_active" = "$rf_conf" ]; then
				local res
				res=$(hostapd_cli -i "$ifname" reload_config 2>/dev/null)
				[ "$res" != "OK" ] && res=$(hostapd_cli -i "$ifname" reload 2>/dev/null)
				if [ "$res" = "OK" ]; then
					cp -f "$conf" "$active" 2>/dev/null || true
					logger -t mac80211 "Successfully reloaded hostapd for $ifname without RF reset"
					return 0
				fi
			fi
		fi

		# Configuration changed physical parameters or daemon unresponsive: restart cleanly
		kill -15 $pids 2>/dev/null || true
		sleep 1
		kill -9 $pids 2>/dev/null || true
	fi
	local old_pid=$(cat "$pid_file" 2>/dev/null)
	[ -n "$old_pid" ] && kill -9 "$old_pid" 2>/dev/null || true

	rm -f "$pid_file" "$sock_file" "$active"
	mkdir -p /var/run/hostapd

	# Detach from bridge before starting hostapd; hostapd attaches via bridge=
	# in its config and fails with EBUSY if the interface is already enslaved.
	if [ -z "$(get_iface_mld_addr "$ifname")" ]; then
		ip link set "$ifname" nomaster 2>/dev/null || true
		if [ -n "$bridge" ] && [ -d "/sys/class/net/${bridge}" ]; then
			brctl delif "$bridge" "$ifname" 2>/dev/null || true
		fi
	fi
	# Ensure interface is down before hostapd initializes driver mode
	ip link set "$ifname" down 2>/dev/null || true

	# Set physical driver hardware mode (bandwidth/protocol)
	if [ -n "$target_mode" ] && [ -x /usr/sbin/cfg80211tool ]; then
		/usr/sbin/cfg80211tool "$ifname" mode "$target_mode" 2>/dev/null || true
	fi

	# Start fresh hostapd daemon
	/usr/sbin/hostapd -B -P "$pid_file" -e /var/run/entropy.bin "$conf" 2>/dev/null || true
	cp -f "$conf" "$active" 2>/dev/null || true

	# Wait for control socket to be created before returning to netifd
	if ! wait_hostapd_sock "$sock_file" 15; then
		logger -t mac80211 "WARNING: $sock_file not ready within 15s"
	fi

	# Post-hostapd bringup tuning matching authentic QSDK stock trace (Phase 6)
	apply_hostapd_post_tuning "$ifname"
}

restart_mld_hostapd_instance() {
	local mld_ifname="$1"
	local mld_mac="$2"
	local cur_link="$3"
	local cur_dev="$4"
	local cur_target_mode="$5"
	local cur_txpower="$6"

	# Persist per-link RF parameters so the final link startup configures all MLO links
	cat > "/var/run/mld-link-${cur_link}.env" <<EOF
LNK_DEV="${cur_dev}"
LNK_MODE="${cur_target_mode}"
LNK_PWR="${cur_txpower}"
EOF

	local mld_confs="" mld_links="" c
	for c in /var/run/hostapd-ath0*.conf /var/run/hostapd-ath1*.conf; do
		[ -f "$c" ] || continue
		case "$c" in *.active) continue ;; esac
		if grep -q "^mld_mac_addr=${mld_mac}$" "$c" 2>/dev/null; then
			local lnk=$(basename "$c" .conf)
			lnk="${lnk#hostapd-}"
			mld_confs="$mld_confs $c"
			mld_links="$mld_links $lnk"
		fi
	done
	mld_confs="${mld_confs# }"
	mld_links="${mld_links# }"
	[ -z "$mld_confs" ] && return 0

	# All MLO partner link VDEVs must exist in kernel with matching mld_addr before starting hostapd
	local lnk lnk_mld
	for lnk in $mld_links; do
		if [ ! -d "/sys/class/net/${lnk}" ]; then
			logger -t mac80211 "MLO: $cur_link ready, waiting for partner link $lnk"
			return 0
		fi
		lnk_mld=$(get_iface_mld_addr "$lnk")
		if [ "$lnk_mld" != "$mld_mac" ]; then
			logger -t mac80211 "MLO: $cur_link ready, waiting for partner link $lnk mld_addr"
			return 0
		fi
	done

	local mld_pid_file="/var/run/hostapd-mld-${mld_ifname}.pid"
	local mld_pid=$(cat "$mld_pid_file" 2>/dev/null)
	local all_ready=1 all_match=1 rf_changed=0

	if [ -z "$mld_pid" ] || ! kill -0 "$mld_pid" 2>/dev/null; then
		all_ready=0
	fi

	for lnk in $mld_links; do
		local conf="/var/run/hostapd-${lnk}.conf"
		local active="/var/run/hostapd-${lnk}.conf.active"
		local sock="/var/run/hostapd/${lnk}"
		[ -S "$sock" ] || all_ready=0
		[ -f "$active" ] && cmp -s "$conf" "$active" || all_match=0

		local LNK_DEV="" LNK_MODE="" LNK_PWR=""
		[ -f "/var/run/mld-link-${lnk}.env" ] && . "/var/run/mld-link-${lnk}.env"
		if [ -n "$LNK_MODE" ] && [ -x /usr/sbin/cfg80211tool ]; then
			local cur_mode=$(cfg80211tool "$lnk" get_mode 2>/dev/null | awk -F: '{print $2}')
			if [ -n "$cur_mode" ] && [ "$cur_mode" != "$LNK_MODE" ] && [ "$cur_mode" != "${LNK_MODE}PLUS" ] && [ "$cur_mode" != "${LNK_MODE}MINUS" ]; then
				all_match=0
				rf_changed=1
			fi
		fi

		if [ -f "$active" ]; then
			local rf_a=$(grep -E '^(driver|interface|bridge|hw_mode|channel|country_code|ieee80211[a-z0-9]+|ht_capab|.*_oper_|puncture_bitmap|ssid|mld_)' "$active" 2>/dev/null)
			local rf_c=$(grep -E '^(driver|interface|bridge|hw_mode|channel|country_code|ieee80211[a-z0-9]+|ht_capab|.*_oper_|puncture_bitmap|ssid|mld_)' "$conf" 2>/dev/null)
			[ "$rf_a" != "$rf_c" ] && rf_changed=1
		else
			rf_changed=1
		fi
	done

	if [ "$all_ready" -eq 1 ] && [ "$all_match" -eq 1 ]; then
		return 0
	fi

	if [ "$all_ready" -eq 1 ] && [ "$rf_changed" -eq 0 ]; then
		local reload_ok=1
		for lnk in $mld_links; do
			local res=$(hostapd_cli -i "$lnk" reload_config 2>/dev/null)
			[ "$res" != "OK" ] && res=$(hostapd_cli -i "$lnk" reload 2>/dev/null)
			[ "$res" != "OK" ] && reload_ok=0
		done
		if [ "$reload_ok" -eq 1 ]; then
			for lnk in $mld_links; do
				cp -f "/var/run/hostapd-${lnk}.conf" "/var/run/hostapd-${lnk}.conf.active" 2>/dev/null || true
			done
			logger -t mac80211 "MLO: reloaded hostapd for $mld_links without RF reset"
			return 0
		fi
	fi

	# Stop any previous single-link or MLD hostapd processes holding these links
	[ -n "$mld_pid" ] && kill -15 "$mld_pid" 2>/dev/null || true
	for lnk in $mld_links; do
		local hpid=$(cat "/var/run/hostapd-${lnk}.pid" 2>/dev/null)
		[ -n "$hpid" ] && kill -15 "$hpid" 2>/dev/null || true
		pkill -15 -f "hostapd.*hostapd-${lnk}.conf" 2>/dev/null || true
	done
	sleep 1
	[ -n "$mld_pid" ] && kill -9 "$mld_pid" 2>/dev/null || true
	for lnk in $mld_links; do
		pkill -9 -f "hostapd.*hostapd-${lnk}.conf" 2>/dev/null || true
		rm -f "/var/run/hostapd-${lnk}.pid" "/var/run/hostapd-${lnk}.conf.active" "/var/run/hostapd/${lnk}"
		ip link set "$lnk" down 2>/dev/null || true
		local LNK_DEV="" LNK_MODE="" LNK_PWR=""
		[ -f "/var/run/mld-link-${lnk}.env" ] && . "/var/run/mld-link-${lnk}.env"
		[ -n "$LNK_MODE" ] && [ -x /usr/sbin/cfg80211tool ] && \
			/usr/sbin/cfg80211tool "$lnk" mode "$LNK_MODE" 2>/dev/null || true
	done
	rm -f "$mld_pid_file"
	mkdir -p /var/run/hostapd

	# Start a single hostapd process managing all partner MLO link configs
	/usr/sbin/hostapd -B -P "$mld_pid_file" -e /var/run/entropy.bin $mld_confs </dev/null >/dev/null 2>&1 || true

	for lnk in $mld_links; do
		cp -f "/var/run/hostapd-${lnk}.conf" "/var/run/hostapd-${lnk}.conf.active" 2>/dev/null || true
		if ! wait_hostapd_sock "/var/run/hostapd/${lnk}" 15; then
			logger -t mac80211 "WARNING: MLO socket /var/run/hostapd/${lnk} not ready within 15s"
		fi
		apply_hostapd_post_tuning "$lnk"
		local LNK_DEV="" LNK_MODE="" LNK_PWR=""
		[ -f "/var/run/mld-link-${lnk}.env" ] && . "/var/run/mld-link-${lnk}.env"
		[ -n "$LNK_DEV" ] && mac80211_apply_txpower "$LNK_DEV" "$lnk" "$LNK_PWR"
	done
}

ensure_supplicant_bridge() {
	local ifname="$1"
	local bridge="$2"
	local extap="${3:-0}"

	[ -n "$bridge" ] && [ -d "/sys/class/net/${bridge}" ] || return 0

	# If already enslaved, affirm extap if needed
	if [ -d "/sys/class/net/${bridge}/brif/${ifname}" ]; then
		[ "${extap:-0}" -eq 1 ] && [ -x /usr/sbin/cfg80211tool ] && /usr/sbin/cfg80211tool "$ifname" extap 1 2>/dev/null || true
		return 0
	fi

	ip link set "$ifname" down 2>/dev/null || true
	if [ "${extap:-0}" -eq 1 ]; then
		[ -x /usr/sbin/cfg80211tool ] && /usr/sbin/cfg80211tool "$ifname" extap 1 2>/dev/null || true
		iw dev "$ifname" set 4addr on 2>/dev/null || iw "$ifname" set 4addr on 2>/dev/null || true
		[ -e /proc/sys/net/ecm/src_interface_check ] && echo 0 > /proc/sys/net/ecm/src_interface_check
		logger -t mac80211 "Configured Qualcomm ExtAP hardware L2 bridge on $ifname -> $bridge"
	fi
	brctl addif "$bridge" "$ifname" 2>/dev/null || ip link set "$ifname" master "$bridge" 2>/dev/null || true
	ip link set "$ifname" up 2>/dev/null || true

	if [ "${extap:-0}" -eq 1 ]; then
		[ -x /usr/sbin/cfg80211tool ] && /usr/sbin/cfg80211tool "$ifname" extap 1 2>/dev/null || true
	fi
}

restart_supplicant_instance() {
	local ifname="$1"
	local bridge="$2"
	local extap="${3:-0}"
	local conf="/var/run/wpa_supplicant-${ifname}.conf"
	local active="/var/run/wpa_supplicant-${ifname}.conf.active"
	local pid_file="/var/run/wpa_supplicant-${ifname}.pid"
	local sock_file="/var/run/wpa_supplicant/${ifname}"

	[ -f "$conf" ] || return 0

	local pids=$(pgrep -f "wpa_supplicant.*${conf}")
	if [ -n "$pids" ]; then
		if [ -S "$sock_file" ] && [ -f "$active" ] && cmp -s "$conf" "$active"; then
			ensure_supplicant_bridge "$ifname" "$bridge" "$extap"
			return 0
		fi

		if [ ! -S "$sock_file" ]; then
			if wait_hostapd_sock "$sock_file" 5 && [ -f "$active" ] && cmp -s "$conf" "$active"; then
				ensure_supplicant_bridge "$ifname" "$bridge" "$extap"
				return 0
			fi
		fi

		if [ -S "$sock_file" ] && [ -f "$active" ]; then
			if [ "$(wpa_cli -i "$ifname" reconfigure 2>/dev/null)" = "OK" ]; then
				cp -f "$conf" "$active" 2>/dev/null || true
				logger -t mac80211 "Successfully reconfigured wpa_supplicant for $ifname"
				ensure_supplicant_bridge "$ifname" "$bridge" "$extap"
				return 0
			fi
		fi

		kill -15 $pids 2>/dev/null || true
		sleep 1
		kill -9 $pids 2>/dev/null || true
	fi
	local old_pid=$(cat "$pid_file" 2>/dev/null)
	[ -n "$old_pid" ] && kill -9 "$old_pid" 2>/dev/null || true

	rm -f "$pid_file" "$sock_file" "$active"
	mkdir -p /var/run/wpa_supplicant

	# Attach interface to bridge with Qualcomm ExtAP and 4addr
	ensure_supplicant_bridge "$ifname" "$bridge" "$extap"

	local br_opt=""
	[ -n "$bridge" ] && br_opt="-b $bridge"

	# Start fresh wpa_supplicant daemon
	/usr/sbin/wpa_supplicant -B -s -P "$pid_file" -D nl80211 -i "$ifname" -c "$conf" $br_opt 2>/dev/null || true
	cp -f "$conf" "$active" 2>/dev/null || true

	# Wait for control socket to be created
	if ! wait_hostapd_sock "$sock_file" 15; then
		logger -t mac80211 "WARNING: $sock_file not ready within 15s"
	fi
}

ensure_global_supplicant() {
	[ -S /var/run/wpa_supplicantglobal ] && return 0
	/usr/sbin/wpa_supplicant -g /var/run/wpa_supplicantglobal -B -P /var/run/wpa_supplicant-global.pid </dev/null >/dev/null 2>&1 || true
	wait_hostapd_sock "/var/run/wpa_supplicantglobal" 5 || true
}

restart_mld_supplicant_instance() {
	local mld_ifname="$1"
	local mld_mac="$2"
	local cur_link="$3"
	local cur_dev="$4"
	local sta_br="$5"
	local extap="${6:-0}"

	cat > "/var/run/mld-sta-${cur_link}.env" <<EOF
LNK_DEV="${cur_dev}"
LNK_BR="${sta_br}"
LNK_EXTAP="${extap}"
EOF

	local mld_links="" c
	for c in /var/run/wpa_supplicant-ath0*.conf /var/run/wpa_supplicant-ath1*.conf; do
		[ -f "$c" ] || continue
		case "$c" in *.active) continue ;; esac
		if grep -q "^sta_mld_addr=${mld_mac}$" "$c" 2>/dev/null; then
			local lnk=$(basename "$c" .conf)
			lnk="${lnk#wpa_supplicant-}"
			mld_links="$mld_links $lnk"
		fi
	done
	mld_links="${mld_links# }"
	[ -z "$mld_links" ] && return 0

	# Wait until all partner STA MLO link VDEVs exist in kernel with matching mld_addr
	local lnk lnk_mld
	for lnk in $mld_links; do
		if [ ! -d "/sys/class/net/${lnk}" ]; then
			logger -t mac80211 "MLO STA: $cur_link ready, waiting for partner link $lnk"
			return 0
		fi
		lnk_mld=$(get_iface_mld_addr "$lnk")
		if [ "$lnk_mld" != "$mld_mac" ]; then
			logger -t mac80211 "MLO STA: $cur_link ready, waiting for partner link $lnk mld_addr"
			return 0
		fi
	done

	local all_ready=1 all_match=1
	for lnk in $mld_links; do
		local conf="/var/run/wpa_supplicant-${lnk}.conf"
		local active="/var/run/wpa_supplicant-${lnk}.conf.active"
		local sock="/var/run/wpa_supplicant/${lnk}"
		[ -S "$sock" ] || all_ready=0
		[ -f "$active" ] && cmp -s "$conf" "$active" || all_match=0
	done

	if [ "$all_ready" -eq 1 ] && [ "$all_match" -eq 1 ]; then
		return 0
	fi

	ensure_global_supplicant
	mkdir -p /var/run/wpa_supplicant

	for lnk in $mld_links; do
		wpa_cli -g /var/run/wpa_supplicantglobal interface_remove "$lnk" >/dev/null 2>&1 || true
		local spid=$(cat "/var/run/wpa_supplicant-${lnk}.pid" 2>/dev/null)
		[ -n "$spid" ] && kill -9 "$spid" 2>/dev/null || true
		pkill -9 -f "wpa_supplicant.*wpa_supplicant-${lnk}\.conf" 2>/dev/null || true
		rm -f "/var/run/wpa_supplicant-${lnk}.pid" "/var/run/wpa_supplicant-${lnk}.conf.active" "/var/run/wpa_supplicant/${lnk}"
	done

	for lnk in $mld_links; do
		wpa_cli -g /var/run/wpa_supplicantglobal interface_add "$lnk" "/var/run/wpa_supplicant-${lnk}.conf" nl80211 /var/run/wpa_supplicant >/dev/null 2>&1 || true
		cp -f "/var/run/wpa_supplicant-${lnk}.conf" "/var/run/wpa_supplicant-${lnk}.conf.active" 2>/dev/null || true
		if ! wait_hostapd_sock "/var/run/wpa_supplicant/${lnk}" 15; then
			logger -t mac80211 "WARNING: MLO STA socket /var/run/wpa_supplicant/${lnk} not ready within 15s"
		fi
	done
}

bind_sta_network_device() {
	local network="$1"
	local target_dev="$2"
	if [ -n "$network" ] && [ "$network" != "lan" ] && uci -q get "network.${network}" >/dev/null; then
		local cur_dev=$(uci -q get "network.${network}.device")
		if [ "$cur_dev" != "$target_dev" ]; then
			uci -q set "network.${network}.device=$target_dev"
			uci commit network
			ubus call network reload 2>/dev/null || true
		fi
	fi
}

mac80211_apply_txpower() {
	local dev="$1"
	local ifname="$2"
	local pwr="$3"

	[ -z "$pwr" ] && pwr=$(uci -q get wireless."$dev".txpower)

	local def_pwr=29
	[ "$dev" = "radio1" ] && def_pwr=28

	if [ -n "$pwr" ] && [ "$pwr" != "auto" ]; then
		local dbm="$pwr"
		# If passed value is accidentally in mBm (> 100), convert to dBm
		if [ "$pwr" -gt 100 ] 2>/dev/null; then
			dbm=$(( pwr / 100 ))
		fi
		# Qualcomm QSDK takes integer dBm directly.
		# Cap at hardware limits: 29 dBm for 2.4G (radio0), 28 dBm for 5G (radio1)
		if [ "$dev" = "radio1" ] && [ "$dbm" -gt 28 ] 2>/dev/null; then
			dbm=28
		elif [ "$dbm" -gt 29 ] 2>/dev/null; then
			dbm=29
		fi
		iw dev "$ifname" set txpower fixed "$dbm" 2>/dev/null || true
		logger -t mac80211 "Applied fixed TX power: $dbm dBm on $ifname"
	else
		# LuCI "driver default" / auto:
		# Explicitly set the hardware default (29 dBm on 2.4G, 28 dBm on 5G)
		# since Qualcomm driver does not automatically restore registers on "set txpower auto".
		iw dev "$ifname" set txpower fixed "$def_pwr" 2>/dev/null || true
		iw dev "$ifname" set txpower auto 2>/dev/null || true
		logger -t mac80211 "Set TX power to driver default ($def_pwr dBm) on $ifname"
	fi
}

mac80211_setup_vif() {
	local vif="$1"
	local ifname mode network disabled ssid encryption key wds isolate hidden bssid wps_pushbutton macaddr extap txpower mlo
	local network_bridge

	json_get_var network_bridge bridge
	json_select config
	json_get_vars ifname mode network disabled ssid encryption key wds isolate hidden bssid wps_pushbutton macaddr extap txpower mlo
	json_select ..

	[ -z "$mode" ] && mode="ap"
	[ -z "$mlo" ] && mlo=0

	# If STA is attached to LAN or has WDS/ExtAP enabled, automatically activate Qualcomm ExtAP hardware L2 bridge
	local is_sta=0
	if [ "$mode" = "sta" ] || [ "$mode" = "sta-wds" ] || [ "$mode" = "sta-extap" ]; then
		is_sta=1
		if [ "$network" = "lan" ] || [ "${wds:-0}" -eq 1 ] || [ "${extap:-0}" -eq 1 ]; then
			extap=1
			mode="sta"
			[ -z "$network" ] && network="lan"
		fi
	fi

	local mld_ifname=""
	local link_ifname=""
	if [ "$mlo" -eq 1 ]; then
		if [ "$is_sta" -eq 1 ]; then
			# Normalize OpenWrt 25 netifd wireless.uc auto-names (sta-mld0 -> mld-sta0)
			# and enforce the "mld" prefix required by qca_ol.ko NETDEV_DOWN notifier.
			case "$ifname" in
				"")        mld_ifname="mld-sta0" ;;
				sta*-mld*) mld_ifname="mld-${ifname%%-mld*}${ifname#*-mld}" ;;
				mld*)      mld_ifname="$ifname" ;;
				*)         mld_ifname="mld-${ifname}" ;;
			esac
			ifname=""
		elif [ "$mode" = "ap" ] || [ "$mode" = "ap-wds" ]; then
			case "$ifname" in
				"")       mld_ifname="mld-ap0" ;;
				ap*-mld*) mld_ifname="mld-${ifname%%-mld*}${ifname#*-mld}" ;;
				mld*)     mld_ifname="$ifname" ;;
				*)        mld_ifname="mld-${ifname}" ;;
			esac
			ifname=""
		fi
	fi

	if [ -z "$ifname" ]; then
		if [ "$mode" = "sta" ] || [ "$mode" = "sta-wds" ]; then
			if [ "$__netifd_device" = "radio0" ]; then
				ifname="ath01"
			else
				ifname="ath11"
			fi
		else
			# AP mode
			if [ "$__netifd_device" = "radio0" ]; then
				if [ "${primary_ap_used_r0:-0}" -ne 1 ]; then
					ifname="ath0"
					primary_ap_used_r0=1
				else
					vap_count_r0=$(( ${vap_count_r0:-1} + 1 ))
					ifname="ath0${vap_count_r0}"
				fi
			else
				if [ "${primary_ap_used_r1:-0}" -ne 1 ]; then
					ifname="ath1"
					primary_ap_used_r1=1
				else
					vap_count_r1=$(( ${vap_count_r1:-1} + 1 ))
					ifname="ath1${vap_count_r1}"
				fi
			fi
		fi
	fi
	link_ifname="$ifname"

	if [ "${disabled:-0}" -eq 1 ]; then
		if [ -n "$link_ifname" ]; then
			local cur_mld=$(get_iface_mld_addr "$link_ifname")
			stop_iface_daemons "$link_ifname"
			if [ -d "/sys/class/net/${link_ifname}" ]; then
				[ -z "$cur_mld" ] && ip link set "$link_ifname" nomaster 2>/dev/null || true
				ip link set "$link_ifname" down 2>/dev/null || true
				if [ -n "$cur_mld" ] || { [ "$link_ifname" != "ath0" ] && [ "$link_ifname" != "ath1" ]; }; then
					iw dev "$link_ifname" del 2>/dev/null || true
					[ -z "$cur_mld" ] && [ -d "/sys/class/net/${link_ifname}" ] && wlanconfig "$link_ifname" destroy 2>/dev/null || true
				fi
			fi
		fi
		return 0
	fi

	local channel=$(uci -q get wireless."$__netifd_device".channel)
	[ -z "$channel" ] || [ "$channel" = "auto" ] || [ "$channel" = "0" ] && {
		[ "$__netifd_device" = "radio1" ] && channel=36 || channel=1
	}

	local br="$network_bridge"
	if [ -z "$br" ]; then
		if [ "$network" = "lan" ] || [ -z "$network" ]; then
			br="br-lan"
		elif [ -d "/sys/class/net/br-${network}" ]; then
			br="br-${network}"
		elif [ -d "/sys/class/net/${network}" ]; then
			br="${network}"
		fi
	fi

	local resolved_mld_mac=""
	if [ -n "$mld_ifname" ]; then
		if [ "$is_sta" -eq 1 ] && [ -f "/var/run/wpa_supplicant-${link_ifname}.conf" ]; then
			resolved_mld_mac=$(sed -n 's/^sta_mld_addr=//p' "/var/run/wpa_supplicant-${link_ifname}.conf" 2>/dev/null | head -n 1)
		elif [ -f "/var/run/hostapd-${link_ifname}.conf" ]; then
			resolved_mld_mac=$(sed -n 's/^mld_mac_addr=//p' "/var/run/hostapd-${link_ifname}.conf" 2>/dev/null | head -n 1)
		fi
	fi

	local target_mode=""
	[ "$mode" = "ap" ] || [ "$mode" = "ap-wds" ] && target_mode=$(get_target_hwmode "$__netifd_device" "$link_ifname")

	if [ -n "$resolved_mld_mac" ]; then
		if [ "$is_sta" -eq 1 ]; then
			local sta_br=""
			if [ "${extap:-0}" -eq 1 ] || [ "${wds:-0}" -eq 1 ] || [ "$network" = "lan" ]; then
				sta_br="$br"
			fi
			ensure_mld_netdev "$mld_ifname" "$resolved_mld_mac" "$sta_br" "managed"
			ensure_vap_netdev "$__netifd_device" "$link_ifname" "$mode" "$macaddr" "$target_mode" "$channel" "$resolved_mld_mac"
			if [ "${extap:-0}" -eq 1 ]; then
				[ -x /usr/sbin/cfg80211tool ] && /usr/sbin/cfg80211tool "$link_ifname" extap 1 2>/dev/null || true
				[ -e /proc/sys/net/ecm/src_interface_check ] && echo 0 > /proc/sys/net/ecm/src_interface_check
			fi
			restart_mld_supplicant_instance "$mld_ifname" "$resolved_mld_mac" "$link_ifname" "$__netifd_device" "$sta_br" "$extap"
			bind_sta_network_device "$network" "$mld_ifname"
			mac80211_apply_txpower "$__netifd_device" "$link_ifname" "$txpower"
			wireless_add_vif "$vif" "$mld_ifname"
			return 0
		fi
		# Ensure master AP MLD netdev exists before creating the physical link VDEV
		ensure_mld_netdev "$mld_ifname" "$resolved_mld_mac" "$br" "__ap"
		ensure_vap_netdev "$__netifd_device" "$link_ifname" "$mode" "$macaddr" "$target_mode" "$channel" "$resolved_mld_mac"
		restart_mld_hostapd_instance "$mld_ifname" "$resolved_mld_mac" "$link_ifname" "$__netifd_device" "$target_mode" "$txpower"
		wireless_add_vif "$vif" "$mld_ifname"
		return 0
	fi

	# Non-MLO path (including fallback if only one MLO radio is enabled)
	ensure_vap_netdev "$__netifd_device" "$link_ifname" "$mode" "$macaddr" "$target_mode" "$channel" ""

	if [ "$is_sta" -eq 1 ]; then
		local sta_br=""
		if [ "${extap:-0}" -eq 1 ] || [ "${wds:-0}" -eq 1 ] || [ "$network" = "lan" ]; then
			sta_br="$br"
		fi
		restart_supplicant_instance "$link_ifname" "$sta_br" "$extap"
		bind_sta_network_device "$network" "$link_ifname"
	else
		restart_hostapd_instance "$link_ifname" "$br" "$target_mode" "$channel"
	fi

	mac80211_apply_txpower "$__netifd_device" "$link_ifname" "$txpower"

	wireless_add_vif "$vif" "$link_ifname"
}

drv_mac80211_setup() {
	local dev="$1"
	local other_dev="radio1"
	[ "$dev" = "radio1" ] && other_dev="radio0"

	mkdir -p /var/lock
	lock "$MLD_LOCK"

	# Apply country code and baseline parameters to radio physical device
	init_radio_device "$dev"

	# Regenerate hostapd and wpa_supplicant configurations from UCI
	[ -x /lib/wifi/hostapd_config.sh ] && /lib/wifi/hostapd_config.sh all
	[ -x /lib/wifi/wpa_supplicant_config.sh ] && /lib/wifi/wpa_supplicant_config.sh all

	primary_ap_used_r0=0
	primary_ap_used_r1=0
	vap_count_r0=1
	vap_count_r1=1

	local prefix="ath0" other_prefix="ath1"
	if [ "$dev" = "radio1" ]; then
		prefix="ath1"
		other_prefix="ath0"
	fi

	local mld_torn_down=0
	local partner_reload_kind=""

	# Terminate any leftover daemons whose configs no longer exist (e.g. interface disabled)
	for ifname in "${prefix}" "${prefix}1" "${prefix}2" "${prefix}3"; do
		if [ ! -f "/var/run/hostapd-${ifname}.conf" ]; then
			stop_iface_daemons "$ifname" hostapd
			rm -f "/var/run/mld-link-${ifname}.env"
		fi
		if [ ! -f "/var/run/wpa_supplicant-${ifname}.conf" ]; then
			stop_iface_daemons "$ifname" wpa
			rm -f "/var/run/mld-sta-${ifname}.env"
		fi
		if [ ! -f "/var/run/hostapd-${ifname}.conf" ] && [ ! -f "/var/run/wpa_supplicant-${ifname}.conf" ]; then
			local cur_mld=$(get_iface_mld_addr "$ifname")
			if [ -d "/sys/class/net/${ifname}" ]; then
				[ -z "$cur_mld" ] && ip link set "$ifname" nomaster 2>/dev/null || true
				ip link set "$ifname" down 2>/dev/null || true
				if [ -n "$cur_mld" ] || { [ "$ifname" != "ath0" ] && [ "$ifname" != "ath1" ]; }; then
					iw dev "$ifname" del 2>/dev/null || true
					[ -z "$cur_mld" ] && [ -d "/sys/class/net/${ifname}" ] && wlanconfig "$ifname" destroy 2>/dev/null || true
					if [ -n "$cur_mld" ]; then
						mld_torn_down=1
						[ "$ifname" = "$prefix" ] && partner_reload_kind="ap" || partner_reload_kind="sta"
					fi
				fi
			fi
		fi
	done

	# Tear down leftover AP MLD stack if AP MLO is no longer configured
	if ! grep -q "^mld_mac_addr=" /var/run/hostapd-ath*.conf 2>/dev/null; then
		local mld_pidf
		for mld_pidf in /var/run/hostapd-mld-*.pid; do
			[ -f "$mld_pidf" ] || continue
			local mpid=$(cat "$mld_pidf" 2>/dev/null)
			[ -n "$mpid" ] && kill -9 "$mpid" 2>/dev/null || true
			rm -f "$mld_pidf"
			mld_torn_down=1
			partner_reload_kind="ap"
		done
		local p_ap_mld=$(get_iface_mld_addr "$other_prefix")
		if [ -n "$p_ap_mld" ]; then
			stop_iface_daemons "$other_prefix" hostapd
			ip link set "$other_prefix" down 2>/dev/null || true
			iw dev "$other_prefix" del 2>/dev/null || true
			mld_torn_down=1
			partner_reload_kind="ap"
		fi
		cleanup_mld_masters "ap"
	fi
	if ! grep -q "^sta_mld_addr=" /var/run/wpa_supplicant-ath*.conf 2>/dev/null; then
		local p_sta="${other_prefix}1"
		local p_sta_mld=$(get_iface_mld_addr "$p_sta")
		if [ -n "$p_sta_mld" ]; then
			stop_iface_daemons "$p_sta" wpa
			ip link set "$p_sta" down 2>/dev/null || true
			iw dev "$p_sta" del 2>/dev/null || true
			mld_torn_down=1
			[ -z "$partner_reload_kind" ] && partner_reload_kind="sta"
		fi
		cleanup_mld_masters "sta"
	fi

	# Force fresh radio/DFS init if Q6 suspended after MLD VAP deletion
	if [ "$mld_torn_down" -eq 1 ]; then
		rm -f /var/run/mac80211-wifi0.init /var/run/mac80211-wifi1.init
		init_radio_device "$dev"
	fi

	# Clean up orphaned wireless client network interfaces if their wifi-iface was deleted
	local sys_nets="loopback lan wan wan6 guest eth0 eth1 eth0_1 eth0_2 eth0_3"
	local wireless_nets=$(uci -q show wireless | grep -E "\.network=" | cut -d"=" -f2 | tr -d "'" | sort -u)
	local net_changed=0

	for net in $(uci -q show network | grep "=interface" | cut -d. -f2 | cut -d= -f1); do
		local is_sys=0
		for s in $sys_nets; do [ "$net" = "$s" ] && is_sys=1; done
		[ $is_sys -eq 1 ] && continue

		# Never delete virtual, relay, tunnel, or VPN interfaces
		local proto=$(uci -q get "network.${net}.proto")
		case "$proto" in
			relay|wireguard|amneziawg|gre*|vxlan|ipip|6*|dslite|map|ppp*|qmi|mbim)
				continue
				;;
		esac

		local is_used=0
		for w in $wireless_nets; do [ "$net" = "$w" ] && is_used=1; done
		if [ $is_used -eq 0 ]; then
			local dev=$(uci -q get "network.${net}.device")
			if [ -z "$dev" ] || [ "$dev" = "ath01" ] || [ "$dev" = "ath11" ]; then
				logger -t mac80211 "Cleaning up orphaned network interface: $net"
				uci -q delete "network.${net}"
				net_changed=1
			fi
		fi
	done

	# For any active STA interface, ensure it has a distinct route metric to prevent clashing with WAN
	local sta_nets=$(uci -q show wireless | grep -E "\.mode='sta'" | while read -r line; do
		local sec=$(echo "$line" | cut -d. -f2)
		local dis=$(uci -q get "wireless.${sec}.disabled")
		if [ "${dis:-0}" -eq 0 ]; then
			uci -q get "wireless.${sec}.network"
		fi
	done | sort -u)

	for snet in $sta_nets; do
		if [ -n "$snet" ] && [ "$snet" != "lan" ] && uci -q get "network.${snet}" >/dev/null; then
			local cur_metric=$(uci -q get "network.${snet}.metric")
			if [ -z "$cur_metric" ]; then
				logger -t mac80211 "Setting default fallback metric 20 on STA network: $snet"
				uci -q set "network.${snet}.metric=20"
				net_changed=1
			fi
		fi
	done

	if [ "$net_changed" -eq 1 ]; then
		uci commit network
		ubus call network reload 2>/dev/null || true
	fi

	# Process configured VAPs for this device
	for_each_interface "ap sta adhoc mesh monitor" mac80211_setup_vif

	# Detect whether partner radio needs reload to enter MLO alongside this radio
	local want_partner_ap_mld want_partner_sta_mld
	want_partner_ap_mld=$(sed -n 's/^mld_mac_addr=//p' "/var/run/hostapd-${other_prefix}.conf" 2>/dev/null | head -n 1 | tr 'A-Z' 'a-z')
	if [ -n "$want_partner_ap_mld" ]; then
		local cur_partner_ap_mld
		cur_partner_ap_mld=$(get_iface_mld_addr "$other_prefix" | tr 'A-Z' 'a-z')
		if [ "$cur_partner_ap_mld" != "$want_partner_ap_mld" ] || [ ! -S "/var/run/hostapd/${other_prefix}" ]; then
			partner_reload_kind="${partner_reload_kind:-ap}"
		fi
	fi
	want_partner_sta_mld=$(sed -n 's/^sta_mld_addr=//p' "/var/run/wpa_supplicant-${other_prefix}1.conf" 2>/dev/null | head -n 1 | tr 'A-Z' 'a-z')
	if [ -n "$want_partner_sta_mld" ]; then
		local cur_partner_sta_mld
		cur_partner_sta_mld=$(get_iface_mld_addr "${other_prefix}1" | tr 'A-Z' 'a-z')
		if [ "$cur_partner_sta_mld" != "$want_partner_sta_mld" ] || [ ! -S "/var/run/wpa_supplicant/${other_prefix}1" ]; then
			partner_reload_kind="${partner_reload_kind:-sta}"
		fi
	fi

	# Mark radio as up in netifd / ubus
	wireless_set_up
	lock -u "$MLD_LOCK"

	if [ -n "$partner_reload_kind" ]; then
		schedule_partner_reload "$other_dev" 0 "$partner_reload_kind"
	fi

	# Asynchronously synchronize 802.11k neighbor reports between bands (skip when MLO is active)
	if ! grep -q "^mld_mac_addr=" /var/run/hostapd-ath0.conf 2>/dev/null; then
		(
			sleep 2
			if [ -S /var/run/hostapd/ath0 ] && [ -S /var/run/hostapd/ath1 ]; then
				local nr0=$(hostapd_cli -i ath0 show_neighbor 2>/dev/null | grep -E '^[0-9a-fA-F]{2}:' | head -n 1)
				local nr1=$(hostapd_cli -i ath1 show_neighbor 2>/dev/null | grep -E '^[0-9a-fA-F]{2}:' | head -n 1)
				if [ -n "$nr0" ] && [ -n "$nr1" ]; then
					local b0=$(echo "$nr0" | awk '{print $1}')
					local s0=$(echo "$nr0" | awk '{print $2}')
					local r0=$(echo "$nr0" | awk '{print $3}')
					local b1=$(echo "$nr1" | awk '{print $1}')
					local s1=$(echo "$nr1" | awk '{print $2}')
					local r1=$(echo "$nr1" | awk '{print $3}')
					hostapd_cli -i ath0 set_neighbor "$b1" "$s1" "$r1" >/dev/null 2>&1 || true
					hostapd_cli -i ath1 set_neighbor "$b0" "$s0" "$r0" >/dev/null 2>&1 || true
				fi
			fi
		) </dev/null >/dev/null 2>&1 &
	fi
}

drv_mac80211_teardown() {
	local dev="$1"
	local prefix="ath0" other_prefix="ath1"
	local wlandev="wifi0" other_dev="radio1"
	if [ "$dev" = "radio1" ]; then
		prefix="ath1"
		other_prefix="ath0"
		wlandev="wifi1"
		other_dev="radio0"
	fi
	rm -f "/var/run/mac80211-${wlandev}.init"

	mkdir -p /var/lock
	lock "$MLD_LOCK"

	local had_ap_mld=0 had_sta_mld=0
	local mld_pidf
	for mld_pidf in /var/run/hostapd-mld-*.pid; do
		[ -f "$mld_pidf" ] || continue
		local mpid=$(cat "$mld_pidf" 2>/dev/null)
		[ -n "$mpid" ] && kill -9 "$mpid" 2>/dev/null || true
		rm -f "$mld_pidf"
		had_ap_mld=1
	done

	# Stop daemons and clean up VAPs for this radio
	for ifname in "${prefix}" "${prefix}1" "${prefix}2" "${prefix}3"; do
		local cur_mld=$(get_iface_mld_addr "$ifname")
		if [ -n "$cur_mld" ]; then
			if [ "$ifname" = "${prefix}" ]; then
				had_ap_mld=1
			else
				had_sta_mld=1
			fi
		fi

		stop_iface_daemons "$ifname"
		rm -f "/var/run/hostapd-${ifname}.conf" "/var/run/wpa_supplicant-${ifname}.conf" \
			"/var/run/mld-link-${ifname}.env" "/var/run/mld-sta-${ifname}.env"

		if [ -d "/sys/class/net/${ifname}" ]; then
			# Never run `ip link set nomaster` on an MLD-bound slave: let `iw dev del`
			# invoke umac.ko's osif_mldev_link_delete_bond to release bonding/PPE LAG cleanly.
			[ -z "$cur_mld" ] && ip link set "$ifname" nomaster 2>/dev/null || true
			ip link set "$ifname" down 2>/dev/null || true
			if [ -n "$cur_mld" ] || { [ "$ifname" != "ath0" ] && [ "$ifname" != "ath1" ]; }; then
				iw dev "$ifname" del 2>/dev/null || true
				[ -z "$cur_mld" ] && [ -d "/sys/class/net/${ifname}" ] && wlanconfig "$ifname" destroy 2>/dev/null || true
			fi
		fi
	done

	local partner_reload_kind=""
	if [ "$had_ap_mld" -eq 1 ]; then
		local p_ap_mld=$(get_iface_mld_addr "$other_prefix")
		if [ "$(uci -q get wireless."${dev}".disabled)" = "1" ] && [ -n "$p_ap_mld" ]; then
			stop_iface_daemons "$other_prefix" hostapd
			ip link set "$other_prefix" down 2>/dev/null || true
			iw dev "$other_prefix" del 2>/dev/null || true
			partner_reload_kind="ap"
		elif [ -d /sys/class/net/"$other_prefix" ]; then
			partner_reload_kind="ap"
		fi
		cleanup_mld_masters "ap"
		rm -f /var/run/mac80211-wifi0.init /var/run/mac80211-wifi1.init
	fi
	if [ "$had_sta_mld" -eq 1 ]; then
		local p_sta="${other_prefix}1"
		local p_sta_mld=$(get_iface_mld_addr "$p_sta")
		if [ "$(uci -q get wireless."${dev}".disabled)" = "1" ] && [ -n "$p_sta_mld" ]; then
			stop_iface_daemons "$p_sta" wpa
			ip link set "$p_sta" down 2>/dev/null || true
			iw dev "$p_sta" del 2>/dev/null || true
			[ -z "$partner_reload_kind" ] && partner_reload_kind="sta"
		elif [ -d /sys/class/net/"$p_sta" ]; then
			[ -z "$partner_reload_kind" ] && partner_reload_kind="sta"
		fi
		cleanup_mld_masters "sta"
		rm -f /var/run/mac80211-wifi0.init /var/run/mac80211-wifi1.init
	fi

	[ "$prefix" = "ath0" ] && rm -f "/var/run/hostapd-phy1.conf"
	[ "$prefix" = "ath1" ] && rm -f "/var/run/hostapd-phy2.conf"

	lock -u "$MLD_LOCK"

	if [ -n "$partner_reload_kind" ]; then
		schedule_partner_reload "$other_dev" 1 "$partner_reload_kind"
	fi
}

add_driver mac80211
