# 自动生成：NextGate/scripts/gen-feed-repo.py —— 请勿手改
#
# 本包是**预编译二进制**：构建时从 feed 仓的 Release 下载 bin.tar.gz（只含编译产物），
# 文本层（etc/config、init.d、uci-defaults、luci 页面）就在本目录 files/ 下。
include $(TOPDIR)/rules.mk

PKG_NAME:=nextgate-core
PKG_VERSION:=0.1.1
PKG_RELEASE:=4
PKG_SOURCE:=nextgate-core-0.1.1-r4-x86_64-bin.tar.gz
PKG_SOURCE_URL:=https://github.com/ziguayungui/nextgate-packages/releases/download/v0.1.1-r4
PKG_HASH:=ef8e3ec77f496c76289d591064975ce5b30735903ee45c1f3b7d7cd2683de29e
PKG_BUILD_DIR:=$(BUILD_DIR)/$(PKG_NAME)-$(PKG_VERSION)
PKGARCH:=x86_64
PKG_MAINTAINER:=NextGate <dev@nextgate.local>
PKG_LICENSE:=proprietary
PKG_DESCRIPTION:=NextGate nextgate-core（预编译二进制 + 文本配置层）

include $(INCLUDE_DIR)/package.mk

define Package/nextgate-core
  SECTION:=net
  CATEGORY:=Network
  TITLE:=NextGate core (dataplane + multi-WAN + DPI)
  # kmod 依赖始终保留（2026-12-06 决策 269：删除 NG_FAST_BUILD，不再有"快编"变体）。
  # 依赖是 apk 安装期解析依据 —— 剥掉会让干净镜像不自动拉 kmod，
  # 数据面 attach 失败但进程照常启动（静默失效）。
  DEPENDS:=+libndpi +libubus +libubox +libblobmsg-json +libjson-c +libuci \
	+libbpf +libelf +libnl-core +libnl-route +zlib \
	+ip +nftables +jsonfilter +bpftool \
	+kmod-sched-core +kmod-sched-bpf +kmod-nf-conntrack-netlink \
	+tc-full
# ★ 2026-12-09 设备实测补：**+tc-full 是硬依赖，缺了 QoS 完全失效**。
#   现象（干净安装的 x86 设备，2026-12-09 实测）：
#     /sbin/tc 不存在 → qos: 命令失败(rc=32512=127 command not found)
#     → "LAN 侧类数量不足" → "QoS 下发失败（不影响转发）"
#   即：界面上 QoS 是开着的，实际一个字节都没整形 —— 典型静默失效。
#   装上 tc-full 后立刻恢复：优先级预算下发、nft 标记链建立、
#   桥端口 hfsc 树建成（eth2/eth3 各 10 个类）。
#   为什么必须是 tc-full：HFSC + fw 分类器在 tc-tiny 里不完整。
endef

define Package/nextgate-core/conffiles
/etc/config/nextgate
endef

define Package/nextgate-core/postinst
#!/bin/sh
# ★ Make 转义陷阱（2026-12-09 设备实测发现，代价很大）：
#   这里必须写两个 $，不能写三个。
#   `$$${IPKG_INSTROOT}`：
#       第一个 $$ → 字面 $
#       紧接着 ${IPKG_INSTROOT} → 被 make 当成 **变量展开**（make 变量不存在 → 空）
#     结果生成脚本里是 `[ -n "$" ]` —— 恒非空 → **下一行 exit 0 永远执行**，
#     postinst 后面的重启逻辑从来没跑过（升级后服务一直是旧进程）。
#   `$${IPKG_INSTROOT}`：
#       $$ → 字面 $，后面 {IPKG_INSTROOT} 是普通文本 → 生成 `[ -n "${IPKG_INSTROOT}" ]`，正确。
#   教训：Makefile 里写 shell 变量时，"$ + {名字}" 会被当成 make 变量；
#   必须让 { 紧跟在一个已转义的 $ 后面。
[ -n "$${IPKG_INSTROOT}" ] && exit 0
if [ -f /etc/init.d/nextgate-connattr.apk-new ]; then
	mv -f /etc/init.d/nextgate-connattr.apk-new /etc/init.d/nextgate-connattr
	chmod +x /etc/init.d/nextgate-connattr
fi
if [ -x /usr/sbin/nextgate-start-all ]; then
	# --force-restart 不能省：二进制换了却沿用旧进程，
	# 用户看到的是"升级成功但 bug 还在"（本项目最贵的缺陷形态）。
	#
	# ★ 必须**后台 detached** 执行（2026-12-10 设备实测，代价 8 分钟）：
	#   apk 的安装脚本是同步执行的，而服务启动内部有就绪等待
	#   （dpi 等 wan 的 ubus 对象；wan 要先把 UCI 策略写进数据面才注册对象，
	#    实测约 50s，慢盘更久）。同步调用会让"装个包"看起来卡死：
	#   实测 apk add 卡在 postinst 里 8 分钟无任何输出，最后只能强杀。
	#   后台化之后 apk 立即返回，服务在随后几十秒内自己就绪。
	setsid /usr/sbin/nextgate-start-all --quiet --force-restart \
		>/dev/null 2>&1 </dev/null &
	logger -t nextgate-init "服务已在后台启动（不阻塞安装）"
else
	# 兜底（不该发生）：编排器缺失时逐个 restart，至少别让服务不起来
	for s in nextgate-dp nextgate-wan nextgate-dpi nextgate-connattr; do
		[ -x /etc/init.d/$$s ] || continue
		/etc/init.d/$$s enable 2>/dev/null
		/etc/init.d/$$s restart >/dev/null 2>&1
	done
fi
exit 0
endef
define Build/Prepare
	rm -rf $(PKG_BUILD_DIR)
	mkdir -p $(PKG_BUILD_DIR)/bin
	$(TAR) -xzf $(DL_DIR)/$(PKG_SOURCE) -C $(PKG_BUILD_DIR)/bin
endef

define Build/Compile
endef

define Package/nextgate-core/install
	$(CP) $(PKG_BUILD_DIR)/bin/. $(1)/
	$(CP) ./files/. $(1)/
endef

$(eval $(call BuildPackage,nextgate-core))
