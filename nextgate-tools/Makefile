# 自动生成：NextGate/scripts/gen-feed-repo.py —— 请勿手改
#
# 本包是**预编译二进制**：构建时从 feed 仓的 Release 下载 bin.tar.gz（只含编译产物），
# 文本层（etc/config、init.d、uci-defaults、luci 页面）就在本目录 files/ 下。
include $(TOPDIR)/rules.mk

PKG_NAME:=nextgate-tools
PKG_VERSION:=0.1.1
PKG_RELEASE:=4
PKG_BUILD_DIR:=$(BUILD_DIR)/$(PKG_NAME)-$(PKG_VERSION)
PKGARCH:=x86_64
PKG_MAINTAINER:=NextGate <dev@nextgate.local>
PKG_LICENSE:=proprietary
PKG_DESCRIPTION:=NextGate nextgate-tools（预编译二进制 + 文本配置层）

include $(INCLUDE_DIR)/package.mk

define Package/nextgate-tools
  SECTION:=net
  CATEGORY:=Network
  TITLE:=NextGate CLI and read-only diagnostics
  DEPENDS:=+libubus +libubox +libblobmsg-json +libjson-c +libuci \
	+ip +nftables +jsonfilter +bpftool +jq
  PKGARCH:=all
endef
define Build/Compile
endef

define Package/nextgate-tools/install
	$(CP) ./files/. $(1)/
endef

$(eval $(call BuildPackage,nextgate-tools))
