ARCH:=arm
SUBTARGET:=ipq53xx_32
BOARDNAME:=Xiaomi Router BE3600
FEATURES:=squashfs fpu nand
CPU_TYPE:=cortex-a7
KERNEL_PATCHVER:=5.4

DEFAULT_PACKAGES.router += -procd-ujail base-files-vendor

DEFAULT_PACKAGES += \
	kmod-bootconfig kmod-gpio-button-hotplug kmod-pwm-rgb \
	kmod-nft-bridge kmod-nft-tproxy kmod-nft-socket kmod-nft-nat \
	kmod-nft-queue kmod-nft-fib kmod-nf-conntrack-netlink \
	kmod-tcp-bbr kmod-inet-diag kmod-netlink-diag kmod-tun kmod-amneziawg \
	kmod-yt-921x-dsa \
	kmod-qca-nss-ppe-lag-mgr kmod-qca-nss-ppe-pppoe-mgr qca-ssdk-shell \
	block-mount ethtool ip-full nand-utils \
	luci \
	luci-theme-openwrt-2020 \
	iw iwinfo kmod-qca-nss-ecm-wifi-plugin \
	wifi-scripts \
	qca-cfg80211tool-vendor qca-cnss-daemon-vendor qca-hostap-vendor \
	qca-hostapd-cli qca-wpa-cli qca-wpa-supplicant-vendor wififw_mount_script

define Target/Description
	Build firmware image for Xiaomi Router BE3600 (RD15/RD16).
endef

KERNEL_TOOLCHAIN_DIR_NAME:=toolchain-arm_cortex-a7+neon-vfpv4_gcc-7.5.0_kernel
KERNEL_TOOLCHAIN_DIR:=$(TOPDIR)/staging_dir/$(KERNEL_TOOLCHAIN_DIR_NAME)
kernel_iremap = -iremap $(1):$(2)
KERNEL_CROSS:=$(KERNEL_TOOLCHAIN_DIR)/bin/arm-openwrt-linux-muslgnueabi-
KERNEL_CC:=$(KERNEL_CROSS)gcc
