# LuCI menu entry for jiospidown (plan 11.1; owner's decision 18.1 #11: a menu link and a shared
# login, no settings inside LuCI). Status → jiospidown asks rpcd for a one-time sign-in code
# (`jiospidown _handoff`, root) and opens the dashboard with it, so a LuCI admin needs no access
# key. While setup is not finished it opens the setup wizard with the setup code instead.
# A plain package (not luci.mk), so it builds from the jiospidown feed alone.
include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-jiospidown
PKG_VERSION:=$(strip $(shell cat $(CURDIR)/../../VERSION 2>/dev/null || echo 0.0.0))
PKG_RELEASE:=1

PKG_MAINTAINER:=marufagul
PKG_LICENSE:=LicenseRef-Personal-NonCommercial

include $(INCLUDE_DIR)/package.mk

define Package/luci-app-jiospidown
  SECTION:=luci
  CATEGORY:=LuCI
  SUBMENU:=3. Applications
  TITLE:=LuCI link and shared login for the jiospidown dashboard
  URL:=https://github.com/marufagul/jiospidown
  PKGARCH:=all
  DEPENDS:=+jiospidown +luci-base +rpcd
endef

define Package/luci-app-jiospidown/description
  Adds Status → jiospidown to LuCI. It opens jiospidown's dashboard already signed in
  (a one-time code, valid for 60 seconds), or the setup wizard on first run.
  jiospidown's settings stay in its own dashboard.
endef

define Build/Prepare
	rm -rf $(PKG_BUILD_DIR)
	mkdir -p $(PKG_BUILD_DIR)
	$(CP) $(CURDIR)/files/. $(PKG_BUILD_DIR)/
endef

define Build/Compile
endef

define Package/luci-app-jiospidown/install
	$(INSTALL_DIR) $(1)/usr/share/luci/menu.d $(1)/usr/share/rpcd/acl.d $(1)/usr/libexec/rpcd
	$(INSTALL_DIR) $(1)/www/luci-static/resources/view/jiospidown
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/menu.json $(1)/usr/share/luci/menu.d/luci-app-jiospidown.json
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/acl.json $(1)/usr/share/rpcd/acl.d/luci-app-jiospidown.json
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/rpcd-jiospidown $(1)/usr/libexec/rpcd/jiospidown
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/dashboard.js $(1)/www/luci-static/resources/view/jiospidown/dashboard.js
endef

# rpcd loads plugins and ACL files at start; LuCI caches its menu
define Package/luci-app-jiospidown/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
rm -f /tmp/luci-indexcache* /tmp/luci-modulecache/* 2>/dev/null
/etc/init.d/rpcd reload 2>/dev/null
exit 0
endef

define Package/luci-app-jiospidown/postrm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
rm -f /tmp/luci-indexcache* /tmp/luci-modulecache/* 2>/dev/null
/etc/init.d/rpcd reload 2>/dev/null
exit 0
endef

$(eval $(call BuildPackage,luci-app-jiospidown))
