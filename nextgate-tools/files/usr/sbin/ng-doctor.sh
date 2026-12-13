#!/bin/sh
# ng-doctor.sh —— 只读诊断，生产设备可跑
#
# 与 ng-selftest.sh / ng-smoke.sh / ng-destructive-test.sh 的区别
# --------------------------------------------------------------
#   ng-doctor.sh            只读，零副作用，**任何时候都能跑**
#   ng-smoke.sh             用临时命名对象，读完即删自己建的
#   ng-destructive-test.sh  清空全部配置，必须 --confirm，只能在一次性拓扑
#
# 为什么必须分开：原先只有一个 ng-selftest.sh，它会在中途无条件
# 遍历删除 policy / behavior / DPI / terminal 的**全部**条目
# （见该脚本里 "清空历史规则" 那几段）。这意味着：
#   - 用户在自己的设备上跑一次自检，配置全没了
#   - 没人敢跑它，于是"自检通过"这件事就没人验证
#   - 更糟：它被写进文档让人在生产上跑
#
# 本脚本保证：**不写 UCI、不删规则、不改路由、不碰 Map**。
# 只读 ubus 状态、/proc、ip rule、logread。所有判断基于读到的值。
#
# 输出契约与 ngtool 一致（ng-output.sh）：-j 输出单个 JSON，退出码固定。
#   0 全部检查通过（或只有 WARN/SKIP）
#   1 存在 FAIL
#   4 依赖不可用（连诊断前提都不成立，如 ubus 都没有）
#
# 用法：
#   ng-doctor.sh            人读报告
#   ng-doctor.sh -j         机器读（JSON）
#   ng-doctor.sh --quiet    只输出 FAIL 行（给 CI / 监控用）

set -u

# 输出库。doctor 是生产工具，缺库时降级为最小实现而不是罢工。
NG_LIB=/usr/lib/nextgate/ng-output.sh
[ -f "$NG_LIB" ] || NG_LIB="$(cd "$(dirname "$0")/../lib/nextgate" 2>/dev/null && pwd)/ng-output.sh"
if [ -f "$NG_LIB" ]; then
	. "$NG_LIB"
else
	NG_JSON=0
	NG_EX_OK=0; NG_EX_FAIL=1; NG_EX_USAGE=2; NG_EX_NOTFOUND=3; NG_EX_UNAVAIL=4
	ng_json_mode() { [ "${NG_JSON:-0}" -eq 1 ]; }
	ng_out() { printf '%s\n' "$1"; }
	ng_err() { _c=$1; shift; printf 'ng-doctor: %s\n' "$*" >&2; exit "$_c"; }
	ng_get() { sed -n "s/.*\"$1\":[[:space:]]*\"\{0,1\}\([^\",}]*\)\"\{0,1\}.*/\1/p" | head -1; }
fi

QUIET=0

# 检查结果累积
N_PASS=0; N_FAIL=0; N_WARN=0; N_SKIP=0
FAILS=""

# 记录一条结果。$1=级别 $2=检查名 $3=细节
rec() {
	_lvl="$1"; _name="$2"; _detail="${3:-}"
	case "$_lvl" in
	PASS) N_PASS=$((N_PASS + 1)); _mark="OK  " ;;
	FAIL) N_FAIL=$((N_FAIL + 1)); _mark="FAIL"; FAILS="$FAILS$_name: $_detail
" ;;
	WARN) N_WARN=$((N_WARN + 1)); _mark="WARN" ;;
	SKIP) N_SKIP=$((N_SKIP + 1)); _mark="SKIP" ;;
	esac
	# JSON 模式下绝不能写 stdout —— 否则 -j 的输出不再是合法 JSON。
	# 这是 ngtool 踩过的同一个坑，这里一次性堵死。
	if ! ng_json_mode; then
		if [ "$QUIET" -eq 0 ] || [ "$_lvl" = "FAIL" ]; then
			if [ -n "$_detail" ]; then
				printf '  [%s] %s —— %s\n' "$_mark" "$_name" "$_detail"
			else
				printf '  [%s] %s\n' "$_mark" "$_name"
			fi
		fi
	fi
	# JSON 模式下把结果累到 buffers（避免边算边拼错位）
	J_ITEMS="$J_ITEMS{\"check\":\"$(ng_esc "$_name")\",\"level\":\"$_lvl\",\"detail\":\"$(ng_esc "$_detail")\"},"
}

# 安全取值：ubus 调用失败返回空，不中断
jing() {
	ubus call "$1" "$2" ${3:+"$3"} 2>/dev/null
}

# ---------------------------------------------------------------
# 1. sidecar 进程
# ---------------------------------------------------------------
check_v6() {
	printf '\n== IPv6（决策 251-254）==\n'
	_c=$(ubus call nextgate.datapath status 2>/dev/null |
	     sed -n 's/.*"contract_version": *\([0-9]*\).*/\1/p' | head -1)
	if [ -n "$_c" ] && [ "$_c" -ge 28 ] 2>/dev/null; then
		echo "  ✓ 契约 ${_c}（≥28，含 conn_app_v6/ECH 可观测）"
	else
		echo "  ⚠ 契约版本 = ${_c:-未知}（需 ≥28）"
	fi

	_r=$(ip -6 rule show 2>/dev/null |
	     grep -c 'fwmark 0x[0-9a-f]*/0x[0-9a-f]* lookup 10[0-9]')
	_d=$(ip -6 route show default 2>/dev/null | grep -c 'dev ')
	if [ "$_r" -gt 0 ]; then
		echo "  ✓ v6 fwmark 策略规则 $_r 条"
	elif [ "$_d" -eq 0 ]; then
		echo "  - 未配置 v6 上游，跳过规则断言"
	else
		echo "  ✗ 有 v6 默认路由但无 fwmark 规则（V1 未生效）"
	fi

	for _m in conn_app_v4 conn_app_v6; do
		if [ -e "/sys/fs/bpf/nextgate/$_m" ]; then
			echo "  ✓ $_m pinned"
		else
			echo "  ✗ $_m 缺失"
		fi
	done

	_n6=$(bpftool map dump pinned /sys/fs/bpf/nextgate/conn_app_v6 2>/dev/null |
	      grep -c '"app_id"')
	echo "  · conn_app_v6 条目: ${_n6:-0}（无 v6 流量时为空属正常）"

	_off=$(uci -q get firewall.@defaults[0].flow_offloading 2>/dev/null)
	_offh=$(uci -q get firewall.@defaults[0].flow_offloading_hw 2>/dev/null)
	if [ "${_off:-0}" = "1" ] || [ "${_offh:-0}" = "1" ]; then
		echo "  ⚠ flow offloading 已开启：nft-forward 类执行可能旁路"
	else
		echo "  ✓ flow offloading 关闭"
	fi

	if nft list ruleset 2>/dev/null | grep -qE 'nfproto ipv6 masquerade|ipv6.*masquerade'; then
		echo "  ⚠ v6 启用 masquerade：归属/策略以 NAT 后元组为准，需复核"
	else
		echo "  ✓ v6 未做 NAT（纯路由）"
	fi
}

check_guard_multiwan() {
	printf '\n== 出口守卫 × 多 WAN（决策 255）==\n'
	_sec=$(uci show nextgate 2>/dev/null |
	       sed -n 's/^\(nextgate\.[^.=]*\)=egress_guard$/\1/p' | head -1)
	if [ -z "$_sec" ]; then
		echo "  ✓ 未启用出口守卫（出厂默认）"
		rec PASS "guard-multiwan" "未启用守卫"
		return
	fi
	_en=$(uci get "$_sec.enabled" 2>/dev/null || echo 0)
	if [ "$_en" != "1" ]; then
		echo "  ✓ 出口守卫未启用"
		rec PASS "guard-multiwan" "守卫未启用"
		return
	fi
	_eg=$(uci get "$_sec.egress" 2>/dev/null)
	_follow=$(uci get nextgate.global.guard_follow 2>/dev/null || echo 0)
	_na=$(ubus call nextgate.diag status 2>/dev/null |
	      grep -c '"state_name": "ACTIVE"')
	_nc=$(uci show network 2>/dev/null |
	      grep -cE '^network\.wan[0-9A-Za-z_]*\.device=')
	if [ "$_follow" = "1" ]; then
		echo "  ✓ 守卫启用且 guard_follow=1（出口跟随 active）"
		rec PASS "guard-multiwan" "守卫启用 + follow=1"
	elif [ "${_na:-0}" -ge 2 ] || [ "${_nc:-0}" -ge 2 ]; then
		echo "  ⚠ 守卫启用（egress=${_eg:-?}）但存在多 WAN（ACTIVE=${_na:-0}/配置=${_nc:-0}），且 guard_follow≠1"
		echo "    → 被引导到其它 WAN 的流量会被守卫按设计丢弃（静默丢包、无报错）"
		echo "    → 处理：nextgate.global.guard_follow=1，或 nextgate.guard.enabled=0，"
		echo "            或策略只使用 egress=${_eg:-?} 这一个出口"
		rec WARN "guard-multiwan" "守卫启用+多WAN 且未开 follow（egress=${_eg:-?}, active=${_na:-0}, cfg=${_nc:-0}）"
	else
		echo "  ✓ 守卫启用但仅单 WAN（egress=${_eg:-?}），无冲突"
		rec PASS "guard-multiwan" "守卫启用 + 单 WAN"
	fi
}

check_proc() {
	# 主机（非 OpenWrt）上没有 pidof 也没有这个进程，属"不适用"而非失败。
	# 判据用 /etc/openwrt_release 是否存在，把"跑错环境"和"真故障"分开。
	if [ ! -f /etc/openwrt_release ]; then
		rec SKIP "sidecar 进程" "非 OpenWrt 环境，跳过设备专属检查"
		PROC_OK=0
		OFF_DEVICE=1
		return
	fi
	# 2026-12-05：老的单体进程 nextgate-sidecar 已随三包拆分移除，
	# 现在必须分别检查 dp / wan / dpi 三个 daemon。
	# 踩过的坑：只改包结构不改这里 → 真机上三进程都在跑，doctor 仍报"未运行"。
	_run=""
	_miss=""
	for _d in nextgate-dp nextgate-wan nextgate-dpi; do
		if pidof "$_d" >/dev/null 2>&1; then
			_run="$_run $_d"
		else
			_miss="$_miss $_d"
		fi
	done
	if [ -z "$_miss" ]; then
		rec PASS "三进程" "dp/wan/dpi 均在运行"
		PROC_OK=1
	elif [ -n "$_run" ]; then
		rec FAIL "三进程" "缺失:$_miss（在跑:$_run）"
		PROC_OK=0
	else
		rec FAIL "三进程" "均未运行，执行 /etc/init.d/nextgate-{dp,wan,dpi} start"
		PROC_OK=0
	fi
}

# ---------------------------------------------------------------
# 2. ubus 对象齐全度
# ---------------------------------------------------------------
check_ubus() {
	command -v ubus >/dev/null 2>&1 || {
		rec FAIL "ubus 客户端" "缺少 ubus 命令，无法诊断"
		UBUS_OK=0
		return
	}
	UBUS_OK=1
	if [ "$PROC_OK" -eq 0 ]; then
		rec SKIP "ubus 对象" "sidecar 未运行，对象不可能注册"
		OBJ_N=0
		return
	fi
	OBJ_N=$(ubus list 2>/dev/null | grep -c '^nextgate\.')
	# 契约要求 12 个对象。少于 8 个说明注册大面积失败，属 FAIL；
	# 8~11 个属 WARN —— 可能是某个模块初始化失败但其余可用。
	if [ "$OBJ_N" -ge 12 ]; then
		rec PASS "ubus 对象" "$OBJ_N 个"
	elif [ "$OBJ_N" -ge 8 ]; then
		rec WARN "ubus 对象" "$OBJ_N 个（期望 12），检查 logread | grep nextgate"
	else
		rec FAIL "ubus 对象" "仅 $OBJ_N 个，注册大面积失败"
	fi
}

# ---------------------------------------------------------------
# 3. 数据面：是否加载 / 挂载 / 契约版本
# ---------------------------------------------------------------
check_datapath() {
	DP_JSON=$(jing nextgate.datapath status)
	if [ -z "$DP_JSON" ]; then
		rec SKIP "数据面" "nextgate.datapath 不可用"
		DP_LOADED=""; DP_ATTACHED=""
		return
	fi
	DP_LOADED=$(printf '%s' "$DP_JSON" | ng_get loaded)
	DP_ATTACHED=$(printf '%s' "$DP_JSON" | ng_get attached)
	DP_IFACE=$(printf '%s' "$DP_JSON" | ng_get ifname)
	DP_CONTRACT=$(printf '%s' "$DP_JSON" | ng_get contract_version)

	if [ "$DP_LOADED" = "true" ]; then
		rec PASS "BPF 对象加载" "loaded=true"
	else
		rec FAIL "BPF 对象加载" "loaded=${DP_LOADED:-未知}，检查 /usr/lib/nextgate/nextgate_ingress.bpf.o"
	fi

	if [ "$DP_ATTACHED" = "true" ]; then
		rec PASS "TC 挂载" "ifname=${DP_IFACE:-?}"
	else
		rec FAIL "TC 挂载" "attached=${DP_ATTACHED:-未知}，常见原因是缺 kmod-sched-bpf"
	fi

	# 契约版本必须与安装的 common.h 一致，否则 Map 布局可能不同
	if [ -f /usr/lib/nextgate/common.h ]; then
		_want=$(sed -n 's/^#define NG_CONTRACT_VERSION[[:space:]]*\([0-9]*\).*/\1/p' \
			/usr/lib/nextgate/common.h | head -1)
		if [ -n "$_want" ] && [ -n "$DP_CONTRACT" ]; then
			if [ "$_want" = "$DP_CONTRACT" ]; then
				rec PASS "契约版本" "$DP_CONTRACT"
			else
				rec FAIL "契约版本" "运行中=$DP_CONTRACT，头文件=$_want（包与进程不匹配，需重启 sidecar）"
			fi
		else
			rec WARN "契约版本" "无法比较（运行中=${DP_CONTRACT:-?}, 头文件=${_want:-?}）"
		fi
	else
		rec SKIP "契约版本" "缺少 /usr/lib/nextgate/common.h"
	fi
}

# ---------------------------------------------------------------
# 4. fwmark 路由规则
# ---------------------------------------------------------------
check_rules() {
	if ! command -v ip >/dev/null 2>&1; then
		rec SKIP "fwmark 规则" "缺少 ip 命令"
		RULE_N=0
		return
	fi
	RULE_N=$(ip rule 2>/dev/null | grep -c 'fwmark')
	# 探测出 ACTIVE 的 WAN 才需要规则。这里不判"必须有"，
	# 只把数量报出来：单 WAN 且未启用分流时 0 条是正常的。
	if [ "$RULE_N" -gt 0 ]; then
		rec PASS "fwmark 规则" "$RULE_N 条"
	else
		rec WARN "fwmark 规则" "0 条：打标不会影响选路（若已配置多出口则是异常）"
	fi
}

# ---------------------------------------------------------------
# 4.5 分层识别率（T2，2026-12-02）
#
# 为什么单列一节：
#   一个"UNKNOWN 28%"里混了六种完全不同的流量。短流（≤4 包）与
#   无回包是**算法无解**的，把它们算进"域名覆盖率"的分母会让数字
#   看起来很差、并且误导投入方向（去优化短流而不是补库）。
#
#   本节只报两个能指导行动的派生指标：
#     domain_coverage       —— 有域名证据的流里，落到 app 的比例（补库能改善）
#     unknown_controllable  —— 全部 unknown 里，"有域名却没识别"的占比
# ---------------------------------------------------------------
check_ident_paths() {
	IP_JSON=$(jing nextgate.ident ident_paths)
	if [ -z "$IP_JSON" ]; then
		rec SKIP "分层识别率" "nextgate.ident ident_paths 不可用（引擎未启动？）"
		return
	fi

	# 引擎未激活时后端返回 {"error": ...}
	case "$IP_JSON" in
	*'"error"'*)
		rec SKIP "分层识别率" "引擎未激活"
		return
		;;
	esac

	_tot=$(printf '%s' "$IP_JSON" | sed -n 's/.*"total":[[:space:]]*\([0-9]*\).*/\1/p' | head -1)
	_cov=$(printf '%s' "$IP_JSON" | sed -n 's/.*"domain_coverage":[[:space:]]*\([0-9.]*\).*/\1/p' | head -1)
	_ctl=$(printf '%s' "$IP_JSON" | sed -n 's/.*"unknown_controllable":[[:space:]]*\([0-9.]*\).*/\1/p' | head -1)

	if [ -z "$_tot" ] || [ "$_tot" = "0" ]; then
		rec SKIP "分层识别率" "尚无已结束的流（引擎刚启动？）"
		return
	fi

	_cov_pct=$(awk -v v="${_cov:-0}" 'BEGIN{printf "%.1f", v*100}')
	_ctl_pct=$(awk -v v="${_ctl:-0}" 'BEGIN{printf "%.1f", v*100}')

	# 阈值只是"提示"，不判失败：口径刚上线，先积累基线。
	rec PASS "分层识别率" "已结束流=$_tot 域名覆盖=${_cov_pct}% 可控UNKNOWN=${_ctl_pct}%"

	# 各路径明细（domain/ip_direct/ech/short/no_reply）
	for _p in domain ip_direct ech short no_reply; do
		_line=$(printf '%s' "$IP_JSON" | tr '{' '\n' | grep "\"path\":[[:space:]]*\"$_p\"")
		[ -n "$_line" ] || continue
		_a=$(printf '%s' "$_line" | sed -n 's/.*"app":[[:space:]]*\([0-9]*\).*/\1/p')
		_o=$(printf '%s' "$_line" | sed -n 's/.*"proto_only":[[:space:]]*\([0-9]*\).*/\1/p')
		_u=$(printf '%s' "$_line" | sed -n 's/.*"unknown":[[:space:]]*\([0-9]*\).*/\1/p')
		rec INFO "  $_p" "app=${_a:-0} proto_only=${_o:-0} unknown=${_u:-0}"
	done
}

# ---------------------------------------------------------------
# 4.55 未命中域名 Top（补库线索，2026-12-05）
#
# 为什么放这里：这是**流量反馈闭环的入口**。
# 设备持续记录"解出了域名但库里没有"的条目，运维在这里就能看到
# "该补什么"，不用等抓包分析。
#
# 判据：
#   - 出现次数高 → 补库收益大
#   - 出现次数 = 1~2 → 可能是偶发/新域名，先观察
# ---------------------------------------------------------------
check_miss_top() {
	ST_JSON=$(jing nextgate.ident stats)
	if [ -z "$ST_JSON" ]; then
		rec SKIP "补库线索" "nextgate.ident stats 不可用"
		return
	fi

	# miss_top 是数组，元素形如 {"domain":"x","hits":114}
	_top=$(printf '%s' "$ST_JSON" | tr '{' '\n' \
		| grep '"domain"' \
		| sed -n 's/.*"domain":[[:space:]]*"\([^"]*\)".*"hits":[[:space:]]*\([0-9]*\).*/\1 \2/p' \
		| head -5)

	if [ -z "$_top" ]; then
		rec INFO "补库线索" "暂无未命中域名（库里覆盖良好，或刚重启）"
		return
	fi

	rec INFO "补库线索" "未命中域名 Top5（出现次数），建议补库："
	printf '%s\n' "$_top" | while read -r d n; do
		[ -n "$d" ] || continue
		rec INFO "  $d" "${n} 次"
	done
}

# ---------------------------------------------------------------
# 4.6 网址分类 / 恶意域名 库状态（T11 / T5，2026-12-02）
#
# 为什么单列：这两个库"加载了"和"能命中"是两件事。
#   - site_cat_hit 恒 0 → 库没加载或匹配逻辑错（分类策略静默失效）
#   - mal_hit 恒 0     → 同上（威胁拦截静默失效）
# 没有这一节，用户只能看到"开关是开的"，看不到"到底有没有生效"。
# ---------------------------------------------------------------
check_lexicon() {
	ST_JSON=$(jing nextgate.ident stats)
	if [ -z "$ST_JSON" ]; then
		rec SKIP "分类/威胁库" "nextgate.ident stats 不可用"
		return
	fi

	_sc_h=$(printf '%s' "$ST_JSON" | sed -n 's/.*"site_cat_hit":[[:space:]]*\([0-9]*\).*/\1/p' | head -1)
	_sc_m=$(printf '%s' "$ST_JSON" | sed -n 's/.*"site_cat_miss":[[:space:]]*\([0-9]*\).*/\1/p' | head -1)
	_mal_h=$(printf '%s' "$ST_JSON" | sed -n 's/.*"mal_hit":[[:space:]]*\([0-9]*\).*/\1/p' | head -1)
	_mal_m=$(printf '%s' "$ST_JSON" | sed -n 's/.*"mal_miss":[[:space:]]*\([0-9]*\).*/\1/p' | head -1)

	if [ -z "$_sc_h" ] && [ -z "$_mal_h" ]; then
		rec SKIP "分类/威胁库" "后端未提供计数（旧版本？）"
		return
	fi

	# 注意：这两个计数只在**策略执行路径**（类目/威胁 verdict 下发）里累加。
	# 该路径尚未接入，所以恒 0 表示"未接入"，不是"库坏了"。
	rec INFO "网址分类" "hit=${_sc_h:-0} miss=${_sc_m:-0}（0=策略路径未接入）"
	rec INFO "恶意域名" "hit=${_mal_h:-0} miss=${_mal_m:-0}（0=策略路径未接入）"
}

# ---------------------------------------------------------------
# 4.9 数据表消费体检（2026-12-07）
#
# ===============================================================
# 为什么必须有这一节
# ===============================================================
# 连续发现三个同类缺陷：数据表**建好了、也加载了，但从不产生效果** ——
#   1. ndpi-apps.txt   → 引擎根本看不到它，日志里 app=JD(无id)
#   2. game-ips.txt    → sync 列表漏项，从没进过固件
#   3. field-rules.tsv → 生成器/sync 都没有，文件压根不存在
#                       → field_rules == NULL → 整条字段匹配能力从未生效
#
# 三者都是**静默失败**：fopen 失败返回 0，不报错、无告警、
# 监控指标恒为 0 却当"正常"。靠人工审查数据永远发现不了。
#
# 这一节把"每个产物的加载条数 / 生效计数"逐一列出来，
# **任何一项为 0 都 WARN** —— 让静默失效变成可见告警。
# ---------------------------------------------------------------
check_data_consumption() {
	ST=$(jing nextgate.dpi stats)
	if [ -z "$ST" ]; then
		rec SKIP "数据表消费" "nextgate.dpi stats 不可用"
		return
	fi

	_warn=0

	# 字段规则：加载条数（为 0 = 文件缺失或格式错，能力完全失效）
	_frl=$(printf '%s' "$ST" | sed -n 's/.*"field_rules_loaded":[[:space:]]*\([0-9]*\).*/\1/p' | head -1)
	if [ -z "$_frl" ]; then
		rec INFO "字段规则" "后端未提供 field_rules_loaded（旧版本）"
	elif [ "$_frl" -eq 0 ]; then
		rec WARN "字段规则未加载" \
			"/usr/share/nextgate/field-rules.tsv 缺失或格式错 —— UA/Host 识别能力失效"
		_warn=$((_warn + 1))
	else
		rec PASS "字段规则" "已加载 ${_frl} 条"
	fi

	# nDPI 协议名映射：mapped 为 0 且 nomap 很大 = 映射表没生效
	_mapped=$(printf '%s' "$ST" | sed -n 's/.*"ev_ndpi_app_mapped":[[:space:]]*\([0-9]*\).*/\1/p' | head -1)
	_nomap=$(printf '%s' "$ST" | sed -n 's/.*"ev_ndpi_app_nomap":[[:space:]]*\([0-9]*\).*/\1/p' | head -1)
	if [ -n "$_mapped" ]; then
		if [ "${_mapped:-0}" -eq 0 ] && [ "${_nomap:-0}" -gt 100 ]; then
			rec WARN "nDPI 应用映射未生效" \
				"mapped=0 nomap=${_nomap} —— 检查 /usr/share/nextgate/ndpi-apps.txt"
			_warn=$((_warn + 1))
		else
			rec PASS "nDPI 应用映射" "mapped=${_mapped} nomap=${_nomap:-0}"
		fi
	fi

	# 组合指纹：rules>0 但 ev=0 长期不变 = 规则陈旧（指纹依赖 nDPI 版本）
	_fp2r=$(printf '%s' "$ST" | grep -o 'fp2: rules=[0-9]*' | head -1 | sed -n 's/.*=//p')
	_fp2e=$(printf '%s' "$ST" | grep -o 'ev=[0-9]*' | head -1 | sed -n 's/.*=//p')
	if [ -n "$_fp2r" ] && [ "${_fp2r:-0}" -gt 0 ] && [ "${_fp2e:-0}" -eq 0 ]; then
		rec WARN "组合指纹未命中" \
			"rules=${_fp2r} ev=0 —— 规则可能陈旧（强依赖 nDPI 版本），需重新采集"
		_warn=$((_warn + 1))
	fi

	# 客户对象存储桶被 infra 吞掉（2026-12-07）
	#
	# 现象：midea-file.oss-cn-hangzhou.aliyuncs.com 命中 infra 通配
	#   `.oss-cn-hangzhou.aliyuncs.com`（class=办公协作、无 app_id）
	#   → 用户看到"办公协作"而不是"美的美居"
	#   → 既不算识别成功，也不进 miss_top（那是"库里没这域名"才进的）
	#   → 补库清单里永远看不到 → 静默丢失
	#
	# 现在引擎会把这些域名同时记进 miss_top，这里给出明确提示：
	# 运维可以在 miss_top 里找到它们，补录到对应应用的 domains 下。
	_bs=$(printf '%s' "$ST" | sed -n 's/.*"infra_bucket_shadowed":[[:space:]]*\([0-9]*\).*/\1/p' | head -1)
	if [ -n "$_bs" ] && [ "${_bs:-0}" -gt 0 ]; then
		rec WARN "对象存储桶被 infra 遮蔽" \
			"${_bs} 次 —— 客户业务桶（如 midea-file.oss-*.aliyuncs.com）被云厂商通配规则吃掉，" \
			"用户看到的是「办公协作」而非真实应用；这些域名已进 miss_top，可补录到应用 domains"
		_warn=$((_warn + 1))
	fi

	# 环境变量供汇总用
	DATA_WARN=$_warn
}

# ---------------------------------------------------------------
# 5. 探测状态
# ---------------------------------------------------------------
check_diag() {
	DG_JSON=$(jing nextgate.diag status)
	if [ -z "$DG_JSON" ]; then
		rec SKIP "探测" "nextgate.diag 不可用"
		return
	fi
	_en=$(printf '%s' "$DG_JSON" | ng_get enabled)
	# 统计 ACTIVE / 其他
	_act=$(printf '%s' "$DG_JSON" | grep -o '"state_name":[[:space:]]*"ACTIVE"' | wc -l)
	_non=$(printf '%s' "$DG_JSON" | grep -o '"state_name":[[:space:]]*"[A-Z_]*"' | wc -l)
	if [ "$_en" = "true" ]; then
		rec PASS "探测已启用" "ACTIVE=$_act / 共 $_non 条链路"
	else
		rec WARN "探测未启用" "enabled=${_en:-?}：故障切换不会生效"
	fi
}

# ---------------------------------------------------------------
# 5b. 故障切换的连接语义（不是错误，但必须让用户知道）
# ---------------------------------------------------------------
# 为什么把"既知限制"放进 doctor：
#
# doctor 的定位是"告诉我这台设备现在是什么状态"。而"切换会断开已有
# 连接"是用户最可能误解的一条 —— 网络卡一下、下载断了，第一反应是
# 报 bug。写在这里，用户排查时能看到"这是设计如此"。
#
# 用的是 WARN 而不是 PASS/FAIL：
#   - PASS 会让它混在正常项里被忽略
#   - FAIL 会让人以为设备坏了，去看不存在的问题
# WARN 的语义正好是"需要你知道，但不用修"。
#
# 依据：数据面回退是逐包改道，fwmark 不进 conntrack（实测全部连接
# mark=0），所以出口失效时已建立连接会被改写、源 IP 变化、对端 RST。
# 详见 Docs/2026-11-05_故障切换与既有连接行为.md
check_failover_semantics() {
	DG_JSON=$(jing nextgate.diag status)
	if [ -z "$DG_JSON" ]; then
		rec SKIP "切换连接语义" "nextgate.diag 不可用"
		return
	fi

	_en=$(printf '%s' "$DG_JSON" | ng_get enabled)
	if [ "$_en" != "true" ]; then
		rec SKIP "切换连接语义" "探测未启用，不会发生切换"
		return
	fi

	# 提示本身也要有前提：**存在可切换的目标**才谈得上"切换会断连"。
	#
	# 实测（2026-11-05）：单 WAN 设备注入 eth1 DEAD 后，reason 是
	# "eth1 -> DEAD，但无备用出口可用"，in_fallback 与 switch_count
	# 都没变 —— 根本没有发生切换。此时提"切换会中断连接"是纯噪音。
	#
	# 判据用 links 里不同 outbound_id 的个数：只有一条就无从切换。
	# 这比"WAN 配置条数"更准 —— 两条 WAN 挂在同一出口上同样切不了。
	_nob=$(printf '%s' "$DG_JSON" | sed -n '/"links"/,/]/p' | \
	       sed -n 's/.*"outbound":[ ]*\([0-9]*\).*/\1/p' | sort -u | wc -l | tr -d ' ')
	if [ "${_nob:-0}" -ge 2 ]; then
		rec WARN "切换会中断已有连接" \
		    "逐包改道、会话不迁移：${_nob} 个出口间切换时，已建立的 TCP 连接会被改写、源 IP 变化导致对端 RST。这是当前设计取舍，不是故障"
	else
		rec SKIP "切换连接语义" "只有 ${_nob:-1} 个出口，不构成切换场景"
	fi

	# 关于 fallback_outbound 的一个**已修正的误判**（2026-11-05）
	# ---------------------------------------------------------
	# 上一版这里写的是"fallback_outbound=0 就报 WARN 未配置备用出口"。
	# 那是错的：读 failover.c 发现 ng_dp_set_fallback_outbound() 只在
	# **切换动作发生的那一刻**才被调用（两处：故障回退 / 恢复切回），
	# 它不是"用户配置项"，而是"上次切换的目标"。
	#
	# 所以稳态下它本来就应该等于 active_outbound 或 0。把它当配置项
	# 检查，会在**每一台正常设备**上报一条假警告 —— 而假警告比没有
	# 警告更糟：它训练用户忽略 doctor 输出。
	#
	# 现在改成只检查真正值得注意的一种情况：处于回退中
	# （in_fallback=true）但 fallback_outbound 仍为 0，说明状态自相
	# 矛盾，这才是真问题。
	_infb=$(printf '%s' "$DG_JSON" | sed -n '/"failover"/,/}/p' | \
	        tr -d '\n ' | sed -n 's/.*"in_fallback":\([a-z]*\).*/\1/p')
	_fbo=$(printf '%s' "$DG_JSON" | sed -n '/"failover"/,/}/p' | \
	       tr -d '\n ' | sed -n 's/.*"fallback_outbound":\([0-9]*\).*/\1/p')
	_fbe=$(printf '%s' "$DG_JSON" | sed -n '/"failover"/,/}/p' | \
	       tr -d '\n ' | sed -n 's/.*"fallback_enabled":\([a-z0-9]*\).*/\1/p')

	if [ "${_infb:-false}" = "true" ] && [ "${_fbo:-0}" = "0" ]; then
		rec FAIL "回退状态自相矛盾" \
		    "in_fallback=true 但 fallback_outbound=0：数据面会回退到出口 0（main 表），流量可能绕过分流策略"
	elif [ "${_fbe:-0}" = "1" ]; then
		rec PASS "故障回退已生效" "fallback_outbound=${_fbo:-0}（该值仅在切换后更新，稳态为 0 属正常）"
	else
		rec SKIP "故障回退" "fallback_enabled=${_fbe:-0}：未启用回退时不会改写出口"
	fi
}

# ---------------------------------------------------------------
# 6. 行为记录写入健康度
# ---------------------------------------------------------------
check_bstats() {
	BS_JSON=$(jing nextgate.bstats stats)
	if [ -z "$BS_JSON" ]; then
		rec SKIP "行为记录" "nextgate.bstats 不可用"
		return
	fi
	_w=$(printf '%s' "$BS_JSON" | ng_get written)
	_d=$(printf '%s' "$BS_JSON" | ng_get dropped)
	_op=$(printf '%s' "$BS_JSON" | ng_get opened)
	if [ "$_op" = "true" ]; then
		if [ "${_d:-0}" -gt 0 ] 2>/dev/null; then
			rec WARN "行为记录" "written=$_w dropped=$_d（有丢记录，检查磁盘）"
		else
			rec PASS "行为记录" "written=$_w dropped=${_d:-0}"
		fi
	else
		rec WARN "行为记录" "opened=false，未打开记录文件"
	fi
}

# ---------------------------------------------------------------
# 6.5 采集质量（T5）：新流必采 + snaplen 可见
#
# 为什么必须查：采集是识别的上游。snaplen 过小会让 ClientHello 被
# 静默截断（表现为"识别率莫名很低"）；新流首包被预算挡掉则会让
# 长尾应用完全无法进入识别流程。两者都不会报错，只能靠计数发现。
# ---------------------------------------------------------------
check_collect() {
	# 2026-11-29 设备验证：afpkt 计数在 nextgate.ident stats（不是 dpi）
	_cj=$(jing nextgate.ident stats)
	if [ -z "$_cj" ]; then
		rec SKIP "采集质量" "nextgate.dpi stats 不可用"
		return
	fi
	_t=$(printf '%s' "$_cj" | ng_get newflow_total)
	_c=$(printf '%s' "$_cj" | ng_get newflow_captured)
	_m=$(printf '%s' "$_cj" | ng_get max_cap_len)

	case "${_t:-}" in
	'' | *[!0-9]*)
		rec SKIP "采集质量" "stats 缺 newflow_total（dpi 版本较旧）"
		return
		;;
	esac

	if [ "$_t" -eq 0 ]; then
		rec WARN "采集质量" "尚无新流样本（newflow_total=0）"
	elif [ "${_c:-0}" -eq "$_t" ]; then
		rec PASS "采集质量" "新流必采 100%（$_c/$_t）"
	else
		rec FAIL "采集质量" "新流首包未全采：$_c/$_t"
	fi

	case "${_m:-}" in
	'' | *[!0-9]*) return ;;
	esac
	if [ "$_m" -gt 0 ] && [ "$_m" -lt 1280 ]; then
		rec WARN "采集 snaplen" "max_cap_len=$_m <1280，ClientHello 可能被截断"
	fi
}

# ---------------------------------------------------------------
# 7. 磁盘可写（行为记录与 UCI 都需要）
# ---------------------------------------------------------------
check_disk() {
	if [ "${OFF_DEVICE:-0}" -eq 1 ]; then
		rec SKIP "/etc 可写" "非 OpenWrt 环境"
		return
	fi
	if touch /etc/.ng-doctor-probe 2>/dev/null; then
		rm -f /etc/.ng-doctor-probe
		rec PASS "/etc 可写" "配置与记录能落盘"
	else
		rec FAIL "/etc 可写" "只读文件系统，UCI 无法保存"
	fi
}

# ---------------------------------------------------------------
# 8. 配置一致性抽查（只读）
# ---------------------------------------------------------------
check_config() {
	# 只在 uci 存在时做。注意：**只 show，不 commit、不 set**。
	if ! command -v uci >/dev/null 2>&1; then
		rec SKIP "UCI 配置" "缺少 uci 命令"
		return
	fi
	# 只数 section 定义行（形如 nextgate.pol_2=policy），
	# 不能数所有含 nextgate.pol_ 的行 —— `uci show` 会把每个选项
	# 单独打成一行（nextgate.pol_2.kind='dst_ip' ...），
	# 用 grep -c 'nextgate\.pol_' 会把 1 个 section 数成 6 个，
	# 于是误报"内存与 UCI 不一致"。这个 bug 在真机上第一次跑就暴露了。
	_pol=$(uci show nextgate 2>/dev/null | grep -cE '^nextgate\.pol_[A-Za-z0-9_]+=')
	_beh=$(uci show nextgate 2>/dev/null | grep -cE '^nextgate\.beh_[A-Za-z0-9_]+=')
	# 内存中的数量与 UCI 中的 section 数应一致；
	# 不一致说明有规则只存在一边（重启会丢或重启会复活）。
	if [ "$OBJ_N" -ge 8 ]; then
		_mem=$(jing nextgate.policy list | sed -n 's/.*"total":[[:space:]]*\([0-9]*\).*/\1/p' | head -1)
		if [ -n "$_mem" ] && [ "$_mem" != "$_pol" ]; then
			rec WARN "策略数一致性" "内存=$_mem UCI=$_pol（不一致，重启后行为可能变化）"
		else
			rec PASS "策略数一致性" "内存=${_mem:-?} UCI=$_pol"
		fi
	fi
	rec PASS "UCI 配置可读" "pol=$_pol beh=$_beh"
}

# ---------------------------------------------------------------
# 9. 内核模块
# ---------------------------------------------------------------
check_kmods() {
	if [ "${OFF_DEVICE:-0}" -eq 1 ]; then
		rec SKIP "内核模块" "非 OpenWrt 环境"
		return
	fi
	_miss=""
	lsmod 2>/dev/null | grep -q '^cls_bpf' || _miss="$_miss cls_bpf"
	lsmod 2>/dev/null | grep -q '^sch_ingress' || _miss="$_miss sch_ingress"
	[ -z "$_miss" ] && _miss=""
	if [ -z "$_miss" ]; then
		rec PASS "内核模块" "cls_bpf / sch_ingress 已加载"
	else
		rec FAIL "内核模块" "缺少:$_miss"
	fi
}

# ---------------------------------------------------------------
# 10. 最近错误日志（只读 logread）
# ---------------------------------------------------------------
check_logs() {
	if ! command -v logread >/dev/null 2>&1; then
		rec SKIP "近端日志" "缺少 logread"
		return
	fi

	# 已知良性日志的白名单。
	#
	# 为什么必须过滤：不做过滤时每次启动都会报 WARN，而这条日志
	# 完全无害 —— 实测数据面 loaded=true / attached=true /
	# contract_version=3，一切正常，但 doctor 却说"有错误"。
	#
	# 一条永远存在的假 WARN 比没有 WARN 更糟：它会训练用户忽略
	# 这一行，真有故障时也当噪声跳过。
	#
	#   Exclusivity flag on, cannot modify
	#     libbpf 在 prog 已被 attach 时重复 attach 会打这条内核提示。
	#     我们的 resync/重入路径会触发，属预期行为。
	_benign='Exclusivity flag on, cannot modify'

	_all=$(logread 2>/dev/null | grep 'nextgate.*\(ERR\|error\|failed\)')
	_real=$(printf '%s' "$_all" | grep -v "$_benign" | grep -c . )
	_n=$(printf '%s' "$_all" | grep -c . )

	if [ "${_real:-0}" -eq 0 ]; then
		if [ "${_n:-0}" -gt 0 ]; then
			rec PASS "近端日志" "无实质错误（${_n} 条为已知良性的 attach 提示）"
		else
			rec PASS "近端日志" "无 nextgate 错误"
		fi
	else
		rec WARN "近端日志" "${_real} 条含 error/failed（另有 $(( ${_n:-0} - _real )) 条已知良性）；执行 logread | grep nextgate"
	fi
}

usage() {
	cat <<'EOF'
ng-doctor.sh —— NextGate 只读诊断

本命令**不修改任何配置**：不写 UCI、不删规则、不改路由、不碰 Map。
可在生产设备上随时运行。

用法：ng-doctor.sh [-j] [--quiet]

  -j, --json    输出单个 JSON 对象（给脚本/监控用）
  --quiet       只打印 FAIL 行（给 CI 用）

退出码：
  0  全部通过（WARN/SKIP 不算失败）
  1  存在 FAIL
  2  用法错误
  4  依赖不可用

与其它测试脚本的区别：
  ng-smoke.sh             读后用临时对象，只删自己建的
  ng-destructive-test.sh  清空全部配置，需 --confirm，仅限一次性拓扑
EOF
}

# ---- 主流程 ----
while [ $# -gt 0 ]; do
	case "$1" in
	-j|--json) NG_JSON=1; shift ;;
	--quiet) QUIET=1; shift ;;
	-h|--help) usage; exit 0 ;;
	*) ng_err "$NG_EX_USAGE" "未知参数 '$1'（--help 查看用法）" ;;
	esac
done

J_ITEMS=""
PROC_OK=0; UBUS_OK=0; OBJ_N=0; OFF_DEVICE=0

if [ "$QUIET" -eq 0 ] && ! ng_json_mode; then
	printf '=== NextGate 只读诊断 ===\n'
	printf '（本命令不修改任何配置）\n\n'
fi

# 环境判定（2026-12-05）：非 OpenWrt 设备（CI / 开发机）上，设备专属检查
# 一律 SKIP —— 否则"没有 /sys/fs/bpf/nextgate"会被误报成 FAIL，
# 让主机 CI 永远红，最终没人看这个脚本。
if [ ! -f /etc/config/nextgate ] && [ ! -d /sys/fs/bpf/nextgate ]; then
	if ng_json_mode; then
		printf '{"pass":0,"fail":0,"warn":0,"skip":1,"checks":[{"check":"environment","level":"SKIP","detail":"非 OpenWrt 设备：跳过设备专属检查"}],"failures":[]}\n'
	else
		printf '  [SKIP] environment —— 非 OpenWrt 设备，跳过设备专属检查\n'
		printf '\n=== 汇总 ===\n  PASS 0 ｜ WARN 0 ｜ SKIP 1 ｜ FAIL 0\n'
	fi
	exit 0
fi

# JSON 模式：人类输出全部丢弃（走 /dev/null），最终 JSON 走 fd 4。
# 踩过的坑：check_v6 等段落用裸 echo 打印，-j 的 stdout 被人类文本污染，
# 机器解析直接报 "Expecting value: line 2 column 1"。
if ng_json_mode; then
	exec 4>&1 1>/dev/null
fi

check_proc
check_ubus
check_datapath
check_v6
check_guard_multiwan
check_rules
check_diag
check_ident_paths
check_miss_top
check_lexicon
check_data_consumption
check_failover_semantics
check_bstats
check_collect
check_disk
check_config
check_kmods
check_logs

if ng_json_mode; then
	J_ITEMS="${J_ITEMS%,}"
	# failures 用逐条拼接，避免 awk/sed 组合产出非法序列。
	# （上面 J_ITEMS 已保证无尾逗号，这里同样处理。）
	J_FAILS=""
	_oldifs=$IFS
	IFS='
'
	for _line in $FAILS; do
		[ -z "$_line" ] && continue
		J_FAILS="$J_FAILS${J_FAILS:+,}\"$(ng_esc "$_line")\""
	done
	IFS=$_oldifs
	printf '{"pass":%d,"fail":%d,"warn":%d,"skip":%d,"checks":[%s],"failures":[%s]}\n' \
		"$N_PASS" "$N_FAIL" "$N_WARN" "$N_SKIP" "$J_ITEMS" "$J_FAILS" >&4
	[ "$N_FAIL" -eq 0 ] && exit 0 || exit 1
fi

if [ "$QUIET" -eq 0 ]; then
	printf '\n=== 汇总 ===\n'
	printf '  PASS %d ｜ WARN %d ｜ SKIP %d ｜ FAIL %d\n' \
		"$N_PASS" "$N_WARN" "$N_SKIP" "$N_FAIL"
fi

if [ "$N_FAIL" -gt 0 ]; then
	printf '\n需要处理：\n%s' "$FAILS" >&2
	exit 1
fi

[ "$QUIET" -eq 0 ] && printf '\n未发现阻断性问题。\n'
exit 0
