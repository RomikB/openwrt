#
# Copyright (C) 2026 OpenWrt.org
#
# Custom U-Boot 2016 for Xiaomi Router BE3600 (RD15 / RD16)
# Qualcomm IPQ5332 (Cortex-A7 @ 1.1 GHz)
#

include $(TOPDIR)/rules.mk
include $(INCLUDE_DIR)/kernel.mk

PKG_NAME:=uboot-ipq53xx-be3600
PKG_RELEASE:=1
PKG_TARGETS:=bin
PKG_FLAGS:=nonshared

PKG_SOURCE_PROTO:=git
PKG_SOURCE_URL:=https://github.com/RomikB/u-boot-2016.git
PKG_SOURCE_VERSION:=1f0979a2f6871eeb93e191e1dc9052a222b83919
PKG_SOURCE_DATE:=2026-11-02
PKG_MIRROR_HASH:=0a9cb01d4fb9a56c7e282f5fde9d7736912f9b4a67a5f0f537c3dbd13def8aef

include $(INCLUDE_DIR)/package.mk

define Package/uboot-ipq53xx-be3600
  SECTION:=boot
  CATEGORY:=Boot Loaders
  TITLE:=Custom U-Boot with Webfailsafe for Xiaomi BE3600 (RD15/RD16)
  DEPENDS:=@TARGET_ipq53xx_ipq53xx_32
  DEFAULT:=y if TARGET_ipq53xx_ipq53xx_32
endef

define Package/uboot-ipq53xx-be3600/description
  Custom U-Boot 2016 bootloader with Webfailsafe HTTP recovery (192.168.1.1)
  for Xiaomi Router BE3600 (RD15 / RD16) on Qualcomm IPQ5332 SoC.
  Built using dedicated Linux 5.4 kernel toolchain (GCC 7.5.0).
endef

define Build/Prepare
	@if [ ! -x "$(KERNEL_CC)" ]; then \
		echo "================================================================="; \
		echo " ERROR: Kernel toolchain $(KERNEL_CC) not found!"; \
		echo " U-Boot 2016 requires the dedicated GCC 7.5.0 kernel toolchain."; \
		echo " Please run ./vendor_scripts/build_kmod_toolchain.sh first."; \
		echo "================================================================="; \
		exit 1; \
	fi
	$(call Build/Prepare/Default)
endef

UBOOT_CONFIG:=ipq5332_xiaomi_be306_defconfig

DTC := $(LINUX_DIR)/scripts/dtc/dtc

define Build/Configure
	[ -x "$(DTC)" ] || { echo "ERROR: Kernel DTC $(DTC) not found! Please run make target/linux/compile first." >&2; exit 1; }
	$(if $(wildcard $(CURDIR)/files/ipq5332_be3600_defconfig),\
		$(CP) $(CURDIR)/files/ipq5332_be3600_defconfig $(PKG_BUILD_DIR)/configs/;)
	+$(MAKE) -C $(PKG_BUILD_DIR) \
		CROSS_COMPILE="$(KERNEL_CROSS)" \
		CC="$(KERNEL_CC)" \
		ARCH=arm \
		DTC="$(DTC)" \
		PATH="$(LINUX_DIR)/scripts/dtc:$$$$PATH" \
		$(if $(wildcard $(CURDIR)/files/ipq5332_be3600_defconfig),ipq5332_be3600_defconfig,$(UBOOT_CONFIG))
endef

define Build/Compile
	+$(MAKE) -C $(PKG_BUILD_DIR) \
		CROSS_COMPILE="$(KERNEL_CROSS)" \
		CC="$(KERNEL_CC)" \
		ARCH=arm \
		DTC="$(DTC)" \
		PATH="$(LINUX_DIR)/scripts/dtc:$$$$PATH" \
		-j$(shell nproc) all
	# Generate MBN v6 image with SHA-256 segment hashes for SBL1
	python3 $(CURDIR)/files/elftombn.py \
		-i $(PKG_BUILD_DIR)/u-boot \
		-o $(PKG_BUILD_DIR)/openwrt-ipq53xx-xiaomi_rd15-u-boot.mbn
	# Generate full-layout MIBIB partition table image for RD15
	python3 $(TOPDIR)/vendor_scripts/mibib_gen.py \
		-i $(TOPDIR)/vendor_scripts/rd15_mibib_full.conf \
		-o $(PKG_BUILD_DIR)/openwrt-ipq53xx-xiaomi_rd15-mibib-full.mibib
endef

define Package/uboot-ipq53xx-be3600/install
	$(INSTALL_DIR) $(BIN_DIR)
	# MBN v6 container with ELF header and SHA-256 segment hashes for SBL1
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/openwrt-ipq53xx-xiaomi_rd15-u-boot.mbn $(BIN_DIR)/openwrt-ipq53xx-xiaomi_rd15-u-boot.mbn
	# MIBIB partition table binary matching the full-layout RD15 configuration
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/openwrt-ipq53xx-xiaomi_rd15-mibib-full.mibib $(BIN_DIR)/openwrt-ipq53xx-xiaomi_rd15-mibib-full.mibib
endef

$(eval $(call BuildPackage,uboot-ipq53xx-be3600))