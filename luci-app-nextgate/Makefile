# 自动生成：NextGate/scripts/gen-feed-repo.py —— 请勿手改
#
# 本包是**预编译二进制**：构建时从 feed 仓的 Release 下载 bin.tar.gz（只含编译产物），
# 文本层（etc/config、init.d、uci-defaults、luci 页面）就在本目录 files/ 下。
include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-nextgate
PKG_VERSION:=0.1.1
PKG_RELEASE:=7
PKG_BUILD_DIR:=$(BUILD_DIR)/$(PKG_NAME)-$(PKG_VERSION)
PKGARCH:=all
PKG_MAINTAINER:=NextGate <dev@nextgate.local>
PKG_LICENSE:=proprietary
PKG_DESCRIPTION:=NextGate luci-app-nextgate（预编译二进制 + 文本配置层）

include $(INCLUDE_DIR)/package.mk

define Package/luci-app-nextgate
  SECTION:=luci
  CATEGORY:=LuCI
  SUBMENU:=3. Applications
  TITLE:=LuCI for NextGate
  PKGARCH:=all
  DEPENDS:=+nextgate-core +luci-base
endef
define Build/Compile
endef

define Package/luci-app-nextgate/install
	$(CP) ./files/. $(1)/
endef

$(eval $(call BuildPackage,luci-app-nextgate))
