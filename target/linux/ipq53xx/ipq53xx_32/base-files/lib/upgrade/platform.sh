#
# Copyright (C) 2024-2026 OpenWrt.org
# Platform upgrade script for Xiaomi Router BE3600 (RD15/RD16)
#

platform_check_image() {
	local magic="$(get_magic_long "$1")"

	# Accept both raw factory.ubi and sysupgrade.bin (UBI# header 0x55424923)
	[ "$magic" = "55424923" ] && return 0

	echo "Invalid image: missing UBI signature"
	return 1
}

platform_get_target_part() {
	local arg part

	for arg in $(cat /proc/cmdline); do
		case "$arg" in
			ubi.mtd=*)
				part="${arg#ubi.mtd=}"
				part="${part%%,*}"
				case "$part" in
					rootfs|rootfs_1)
						echo "$part"
						return 0
						;;
				esac
				;;
		esac
	done

	return 1
}

platform_pre_upgrade() {
	# Configuration backup is preserved in RAM and restored to rootfs_data in platform_copy_config()
	[ -d /data ] && rm -f /data/sysupgrade.tgz 2>/dev/null || true
}

platform_do_upgrade() {
	local target_part="$(platform_get_target_part)"

	[ -z "$target_part" ] && {
		echo "Error: unable to determine active slot from /proc/cmdline (expected ubi.mtd=rootfs or ubi.mtd=rootfs_1)"
		return 1
	}

	local target_mtd="$(find_mtd_index "$target_part")"

	[ -z "$target_mtd" ] && {
		echo "Error: target partition $target_part not found!"
		return 1
	}

	echo "Flashing firmware into $target_part (/dev/mtd${target_mtd})..."

	# Detach UBI from target MTD (with force detach for active slot)
	ubidetach -f -m "$target_mtd" 2>/dev/null || ubidetach -m "$target_mtd"

	# Calculate pure UBI size aligned to eraseblock size (trims fwtool metadata if present)
	local file_size="$(wc -c < "$1")"
	local eb_size="$(cat "/sys/class/mtd/mtd${target_mtd}/erasesize" 2>/dev/null || echo 131072)"
	local ubi_size="$(( file_size - (file_size % eb_size) ))"

	ubiformat "/dev/mtd${target_mtd}" -f - -S "$ubi_size" -s 2048 -O 2048 -y < "$1"
	local ret=$?

	if [ "$ret" -eq 0 ]; then
		ubiattach -m "$target_mtd" -O 2048 2>/dev/null || true
	fi

	sync
	return $ret
}

platform_copy_config() {
	local target_part="$(platform_get_target_part)"
	[ -z "$target_part" ] && return 1

	local target_mtd="$(find_mtd_index "$target_part")"

	[ -z "$target_mtd" ] && return 1

	CI_UBIPART="$target_part"
	CI_ROOTPART="ubi_rootfs"

	if [ -z "$(nand_find_ubi "$CI_UBIPART")" ]; then
		ubiattach -m "$target_mtd" -O 2048 || return 1
	fi

	nand_restore_config "$UPGRADE_BACKUP"
	sync
}
