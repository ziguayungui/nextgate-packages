#!/bin/sh
# ng-dpi-accept.sh —— 设备侧 DPI 验收（只读，T3/T5/T19/T17/T6）
#
# 数据来源（2026-11-29 设备验证修正）：
#   T3/T5 计数在 nextgate.ident stats 的 afpkt 表
#   T19 流表计数在 nextgate.dpi stats（flows_created / flows_expired_total）
#
# 用法：ng-dpi-accept.sh [-j]
set -u

EXIT=0
PASS=0; FAIL=0; WARN=0; SKIP=0
FAILS=""
JSON_MODE=0
[ "${1:-}" = "-j" ] && JSON_MODE=1

rec() {
	_lvl=$1; _name=$2; _detail=${3:-}
	case "$_lvl" in
	PASS) PASS=$((PASS+1)); _m="OK  " ;;
	FAIL) FAIL=$((FAIL+1)); _m="FAIL"; FAILS="$FAILS$_name: $_detail; " ;;
	WARN) WARN=$((WARN+1)); _m="WARN" ;;
	SKIP) SKIP=$((SKIP+1)); _m="SKIP" ;;
	esac
	[ "$JSON_MODE" -eq 1 ] || printf '  [%s] %-10s %s\n' "$_m" "$_name" "$_detail"
}

get_num() {
	printf '%s' "$1" | sed -n 's/.*"'"$2"'":[[:space:]]*\("\)\{0,1\}\([0-9][0-9]*\)\("\)\{0,1\}.*/\2/p' | head -1
}

I=$(ubus call nextgate.ident stats 2>/dev/null) || I=""
D=$(ubus call nextgate.dpi stats 2>/dev/null) || D=""

# T3：新流必采（ident.afpkt）
t=$(get_num "$I" newflow_total)
c=$(get_num "$I" newflow_captured)
if [ -z "$t" ]; then
	rec SKIP "T3 新流必采" "ident stats 缺 newflow_*（dpi 版本旧）"
elif [ "$t" -eq 0 ]; then
	rec WARN "T3 新流必采" "暂无新流样本"
elif [ "$c" -ge "$t" ]; then
	rec PASS "T3 新流必采" "captured/total=$c/$t（100%）"
elif [ $((c * 100)) -ge $((t * 99)) ]; then
	rec PASS "T3 新流必采" "captured/total=$c/$t（≥99%）"
else
	rec FAIL "T3 新流必采" "captured/total=$c/$t（<99%）"
fi

# T5：snaplen（ident.afpkt.max_cap_len）
m=$(get_num "$I" max_cap_len)
if [ -z "$m" ] || [ "$m" -eq 0 ]; then
	rec SKIP "T5 snaplen" "尚无捕获样本"
elif [ "$m" -lt 1280 ]; then
	rec WARN "T5 snaplen" "max_cap_len=$m <1280（ClientHello 可能截断）"
else
	rec PASS "T5 snaplen" "max_cap_len=$m"
fi

# T19：流表生命周期（dpi）
fc=$(get_num "$D" flows_created)
fe=$(get_num "$D" flows_expired_total)
[ -z "$fe" ] && fe=$(get_num "$D" flows_expired)
if [ -z "$fc" ]; then
	rec SKIP "T19 流表" "dpi stats 缺 flows_created"
elif [ "$fc" -eq 0 ]; then
	rec WARN "T19 流表" "尚无新建流"
else
	rec PASS "T19 流表" "created=$fc expired=${fe:-0}"
	[ "${fe:-0}" -eq 0 ] && rec WARN "T19 回收" "expired=0（长期运行应有回收）"
fi

# T17：字段规则安装状态
if [ -f /usr/share/nextgate/field-rules.tsv ]; then
	rec SKIP "T17 字段probe" "已安装规则，需 ng-explain 验证命中证据"
else
	rec SKIP "T17 字段probe" "未安装 field-rules.tsv（probe 关闭，安全）"
fi

# ===============================================================
# T6：连接级归属（契约 v26 起实施）
# ===============================================================
# 检查三件事，缺一不可：
#   ① 契约版本 >= 26（conn_app_v4 存在的前提）
#   ② 只读裁决器能跑（nextgate.dpi adjudicate）并给出可量化指标
#   ③ 执行层状态可见（appctl_ip_layer_skipped / mapped_entries），
#      据此判断"规则由哪一层执行"
#
# 判读要点：
#   mismatch > 0 → "按连接归属"与"按目的 IP"结论不一致。
#     这正是共享 IP 上误伤/漏拦的量化值，**不一定是缺陷**：
#     ip_enforce=1 时必然出现（旧执行面仍在）；
#     ip_enforce=0 且 SNI 层生效时应为 0。
#   所以 mismatch>0 记 WARN 并输出数值，不直接判 FAIL。
DPJ=$(ubus call nextgate.datapath status 2>/dev/null) || DPJ=""
cv=$(get_num "$DPJ" contract_version)
if [ -n "${cv:-}" ] && [ "$cv" -ge 26 ] 2>/dev/null; then
	rec PASS "T6 契约" "contract_version=$cv（conn_app_v4 可用）"
else
	rec WARN "T6 契约" "contract_version=${cv:-未知}（<26，conn_app 不可用）"
fi

ADJ=$(ubus call nextgate.dpi adjudicate 2>/dev/null) || ADJ=""
if [ -n "$ADJ" ]; then
	a_scan=$(get_num "$ADJ" scanned); a_cb=$(get_num "$ADJ" conn_block)
	a_ib=$(get_num "$ADJ" ip_block); a_mm=$(get_num "$ADJ" mismatch)
	a_sg=$(get_num "$ADJ" shared_ip_groups)
	a_p95=$(get_num "$ADJ" p95_us); a_p99=$(get_num "$ADJ" p99_us)

	if [ "${a_mm:-0}" -gt 0 ] 2>/dev/null; then
		rec WARN "T6 连接级裁决" \
"扫描 ${a_scan:-0} 条，连接级BLOCK ${a_cb:-0} / IP级BLOCK ${a_ib:-0}，mismatch=${a_mm}（共享IP组 ${a_sg:-0}）—— 两层结论不一致，检查 ip_enforce"
	else
		rec PASS "T6 连接级裁决" \
"扫描 ${a_scan:-0} 条，mismatch=0，p95=${a_p95:-0}us p99=${a_p99:-0}us"
	fi

	s_skip=$(get_num "$D" appctl_ip_layer_skipped)
	s_map=$(get_num "$D" appctl_mapped_entries)
	if [ "${s_skip:-0}" -gt 0 ] 2>/dev/null; then
		rec PASS "T6 执行层" "ip_layer_skipped=${s_skip}（规则只由 SNI 层执行，单一权威执行者）"
	elif [ "${s_map:-0}" -gt 0 ] 2>/dev/null; then
		rec WARN "T6 执行层" "mapped_entries=${s_map} 且 ip_layer_skipped=0（IP 层粗粒度执行，共享 IP 会误伤）"
	else
		rec SKIP "T6 执行层" "无硬阻断规则"
	fi
else
	rec SKIP "T6 连接级裁决" "adjudicate 不可用（dpi 版本过旧）"
fi

if [ "$JSON_MODE" -eq 1 ]; then
	printf '{"pass":%d,"fail":%d,"warn":%d,"skip":%d,"fails":"%s"}\n' \
		"$PASS" "$FAIL" "$WARN" "$SKIP" "$FAILS"
else
	printf '\n汇总：PASS %d ｜ WARN %d ｜ SKIP %d ｜ FAIL %d\n' "$PASS" "$WARN" "$SKIP" "$FAIL"
	[ "$FAIL" -gt 0 ] && printf '失败项：%s\n' "$FAILS"
fi
[ "$FAIL" -gt 0 ] && exit 1
exit 0
