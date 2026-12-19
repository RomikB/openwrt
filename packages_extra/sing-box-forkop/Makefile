#
# Copyright (C) 2026 OpenWrt
#
# Built from source: https://github.com/ushan0v/sing-box-forkop (base variant)
#

include $(TOPDIR)/rules.mk

PKG_NAME:=sing-box-forkop
PKG_VERSION:=1.14.4
PKG_RELEASE:=1

PKG_SOURCE:=$(PKG_NAME)-$(PKG_VERSION)-r$(PKG_RELEASE).tar.gz
PKG_SOURCE_URL:=https://codeload.github.com/ushan0v/sing-box-forkop/tar.gz/refs/tags/v$(PKG_VERSION)-r$(PKG_RELEASE)?
PKG_HASH:=7dc4d1799b18205712e23e7bd384af119877c789dc1b3d67aab5eb60970bf16c
PKG_BUILD_DIR:=$(BUILD_DIR)/$(PKG_NAME)-$(PKG_VERSION)-r$(PKG_RELEASE)

PKG_LICENSE:=GPL-3.0-or-later
PKG_LICENSE_FILES:=LICENSE
PKG_MAINTAINER:=ushan0v

PKG_BUILD_DEPENDS:=golang/host
PKG_BUILD_PARALLEL:=1
PKG_BUILD_FLAGS:=no-mips16

GO_PKG:=github.com/sagernet/sing-box
GO_PKG_BUILD_PKG:=$(GO_PKG)/cmd/sing-box
GO_PKG_BUILD_VARS+=CGO_ENABLED=0
# Required + base tags from upstream build.sh (includes WireGuard/AmneziaWG/WARP on gVisor)
GO_PKG_TAGS:=badlinkname,tfogo_checklinkname0,with_anytls,with_clash_api,with_gvisor,with_openvpn,with_quic,with_trusttunnel,with_utls,with_vmess,with_wireguard
GO_PKG_LDFLAGS:=-checklinkname=0
GO_PKG_LDFLAGS_X:=$(GO_PKG)/constant.Version=$(PKG_VERSION)-r$(PKG_RELEASE) \
	runtime.godebugDefault=multipathtcp=0,tlssha1=1

include $(INCLUDE_DIR)/package.mk
include $(TOPDIR)/feeds/packages/lang/golang/golang-package.mk

define Package/sing-box-forkop
  SECTION:=net
  CATEGORY:=Network
  TITLE:=sing-box core for Forkop (base build)
  URL:=https://github.com/ushan0v/sing-box-forkop
  DEPENDS:=$(GO_ARCH_DEPENDS) +ca-bundle
  USERID:=sing-box=5566:sing-box=5566
  PROVIDES:=sing-box
  CONFLICTS:=sing-box sing-box-tiny sing-box-extended podkop-engine podkop-engine-full sing-box-lx sing-box-x rust-x steer-box-connector
endef

define Package/sing-box-forkop/description
  Custom sing-box core for Forkop on OpenWrt (base variant).
  Includes QUIC (Hysteria/Hysteria2/TUIC/DoQ/DoH3/XHTTP H3), uTLS, Clash API,
  gVisor, WireGuard/AmneziaWG/WARP, OpenVPN, TrustTunnel, VMess, and AnyTLS.
endef

define Package/sing-box-forkop/conffiles
/etc/config/sing-box
/etc/sing-box/config.json
endef

define Package/sing-box-forkop/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(GO_PKG_BUILD_BIN_DIR)/sing-box $(1)/usr/bin/sing-box

	$(INSTALL_DIR) $(1)/usr/share/sing-box-forkop
	printf '%s\n' '$(PKG_VERSION)-r$(PKG_RELEASE)' > $(1)/usr/share/sing-box-forkop/version
	printf '%s\n' 'base' > $(1)/usr/share/sing-box-forkop/variant

	$(INSTALL_DIR) $(1)/etc/sing-box
	$(INSTALL_DATA) ./files/config.json $(1)/etc/sing-box/config.json

	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) ./files/sing-box.conf $(1)/etc/config/sing-box

	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/sing-box.init $(1)/etc/init.d/sing-box

	$(INSTALL_DIR) $(1)/lib/upgrade/keep.d
	$(INSTALL_DATA) ./files/sing-box.keep $(1)/lib/upgrade/keep.d/sing-box
endef

$(eval $(call BuildPackage,sing-box-forkop))
