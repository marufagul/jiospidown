# OpenWrt package for jiospidown (plan section 11.1). Scripts only (PKGARCH all): the same
# Makefile gives an .apk with the 25.12 SDK and an .ipk with the 24.10 SDK.
#
# Use it as a feed (the repository's packaging/openwrt directory):
#   echo "src-link jiospidown /path/to/jiospidown/packaging/openwrt" >> feeds.conf
#   ./scripts/feeds update jiospidown && ./scripts/feeds install jiospidown
#   make defconfig && make package/jiospidown/compile V=s
# or let dev/build-packages.sh do all of it in the openwrt/sdk Docker images.
# What goes where, with which mode, is packaging/manifest (the tarballs use the same file);
# packaging/stage.sh lays it out from the repository.

include $(TOPDIR)/rules.mk

PKG_NAME:=jiospidown
PKG_VERSION:=$(strip $(shell cat $(CURDIR)/../../VERSION 2>/dev/null || echo 0.0.0))
PKG_RELEASE:=1

PKG_MAINTAINER:=marufagul
PKG_LICENSE:=LicenseRef-Personal-NonCommercial
PKG_LICENSE_FILES:=LICENSE

include $(INCLUDE_DIR)/package.mk

JIOSPIDOWN_PACKAGING := $(CURDIR)/../..

define Package/jiospidown
  SECTION:=net
  CATEGORY:=Network
  SUBMENU:=Web Servers/Proxies
  TITLE:=Network dashboard that runs on the router
  URL:=https://github.com/marufagul/jiospidown
  PKGARCH:=all
  DEPENDS:=+lua +luci-lib-jsonc +luci-lib-nixio +iw +uhttpd
  USERID:=jiospidown=383:jiospidown=383
endef

define Package/jiospidown/description
  jiospidown shows every device on the network, what it is doing right now, Wi-Fi
  health, DNS activity and history, from a web page served by the router itself.
  After install it waits in setup mode and records nothing until setup is done:
  open the address it prints, or run `jiospidown setup`.
  Recommended: libubus-lua libuci-lua. Optional by feature: tcpdump-mini (packet
  capture), ca-bundle (downloads), nlbwmon (byte accounting with hardware offload).
  App and provider logos (www/icons.js) are shapes from Simple Icons (CC0) and the
  services' own site icons; the names and logos are trademarks of their owners and
  only label which service a device is talking to.
  Remote access (Tailscale, Cloudflare Tunnel) is set up from Settings; nothing
  for it is installed until you ask.
endef

# /etc/jiospidown/ (setup code, key) is kept across sysupgrade by files/jiospidown.keep. It is not
# listed here: the build appends directory conffiles to keep.d, which would list it twice.
define Package/jiospidown/conffiles
/etc/config/jiospidown
endef

define Build/Prepare
	rm -rf $(PKG_BUILD_DIR)
	mkdir -p $(PKG_BUILD_DIR)
endef

# the package's files as packaging/manifest lays them out; every page's scripts and stylesheets
# get a content version (plan 3.2), and jiospidown.init gets uhttpd's flags (packaging/values.conf)
define Build/Compile
	sh $(JIOSPIDOWN_PACKAGING)/stage.sh package $(PKG_BUILD_DIR)/root
endef

define Package/jiospidown/install
	$(CP) $(PKG_BUILD_DIR)/root/. $(1)/
	echo "$(PKG_VERSION)-r$(PKG_RELEASE)" > $(1)/usr/lib/jiospidown/VERSION
endef

# Upgrade: the default post-upgrade only starts the service, and procd leaves a running instance
# alone, so the old collector would keep running next to the new web pages until a reboot (apk
# runs no prerm on upgrade). Restart it.
define Package/jiospidown/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
[ "$${PKG_UPGRADE:-0}" = 1 ] && /etc/init.d/jiospidown restart >/dev/null 2>&1
exit 0
endef

# Removal: the default prerm stops and disables the service (a clean stop that saves history).
# This also drops jiospidown's own firewall rules and its RAM directory. History (data_dir) and
# settings (/etc/jiospidown, /etc/config/jiospidown) stay, so a reinstall needs no setup. On an opkg
# upgrade (PKG_UPGRADE=1) it only stops the service: the new version starts it again.
define Package/jiospidown/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
/etc/init.d/jiospidown stop >/dev/null 2>&1
[ "$${PKG_UPGRADE:-0}" = 1 ] && exit 0
/usr/lib/jiospidown/cli.lua _uninstall 2>/dev/null || true
exit 0
endef

# opkg leaves the package's (now empty) directories behind; remove those, never a file.
define Package/jiospidown/postrm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
for d in /usr/lib/jiospidown /usr/share/jiospidown; do
	[ -d "$$d" ] && find "$$d" -depth -type d -exec rmdir {} \; 2>/dev/null
done
exit 0
endef

$(eval $(call BuildPackage,jiospidown))
