#!/bin/sh
# ng-correction.sh —— 识别纠错导出 CLI（M1-05）
#
# 用途：用户/客服发现"某个应用识别错了"，把**本地证据**导出来交给审核方。
#
# ★ 硬约束：只写本地文件，绝不上传。
#   记录里写死 uploaded:false；页面/CLI 也必须显著标注这一点。
#
# 典型用法：
#   ng-correction.sh flows                        # 先看当前流表（找 app_id / 五元组）
#   ng-correction.sh export --app-id 12 --limit 20 --note "这是微信，被判成 QQ"
#   ng-correction.sh export --saddr 192.168.1.20 --daddr 1.2.3.4 --sport 51234 --dport 443 --proto 6
#   ng-correction.sh list                         # 已导出的文件
#   ng-correction.sh show <文件名>                 # 查看某份导出（前 20 行）
#
# 输出契约：-j 输出单个 JSON（与 ng-doctor/ngtool 一致），退出码 0/1/2/4。
set -u

NG_LIB=/usr/lib/nextgate/ng-output.sh
[ -f "$NG_LIB" ] || NG_LIB="$(cd "$(dirname "$0")/../lib/nextgate" 2>/dev/null && pwd)/ng-output.sh"
if [ -f "$NG_LIB" ]; then
	. "$NG_LIB"
else
	echo "缺少 $NG_LIB" >&2
	exit 4
	fi

CMD=${1:-help}
shift 2>/dev/null || true

ubusq() { ubus call "$1" "$2" ${3:+"$3"} 2>/dev/null; }

case "$CMD" in
help|-h|--help)
	cat <<EOF
ng-correction.sh —— 识别纠错证据导出（本地文件，不会上传）

用法：
  ng-correction.sh flows
  ng-correction.sh export [--app-id N] [--limit N] [--note "说明"]
                          [--saddr IP --daddr IP --sport P --dport P --proto N]
  ng-correction.sh list
  ng-correction.sh show <文件名>
EOF
	;;

flows)
	_r=$(ubusq nextgate.dpi flows)
	[ -n "$_r" ] || { echo "nextgate.dpi 不可用" >&2; exit 4; }
	if [ "${NG_JSON:-0}" -eq 1 ] 2>/dev/null; then
		printf '%s\n' "$_r"
	else
		# 人读：列出五元组 + app_id + 置信度
		printf '%s' "$_r" | tr -d '\n' | sed 's/},{/}\n{/g' | while IFS= read -r line; do
			sa=$(printf '%s' "$line" | sed -n 's/.*"saddr":"\([^"]*\)".*/\1/p')
			da=$(printf '%s' "$line" | sed -n 's/.*"daddr":"\([^"]*\)".*/\1/p')
			sp=$(printf '%s' "$line" | sed -n 's/.*"sport":([0-9]*).*/\1/p')
			ap=$(printf '%s' "$line" | sed -n 's/.*"app_id":([0-9]*).*/\1/p')
			cf=$(printf '%s' "$line" | sed -n 's/.*"confidence":([0-9]*).*/\1/p')
			[ -n "$sa" ] && printf '%-15s -> %-15s  app_id=%-4s conf=%s\n' "$sa" "$da" "${ap:-?}" "${cf:-?}"
		done
	fi
	;;

export)
	_app=0; _limit=0; _note=""; _sa=""; _da=""; _sp=""; _dp=""; _pr=""
	while [ $# -gt 0 ]; do
		case "$1" in
		--app-id) _app=$2; shift 2 ;;
		--limit)  _limit=$2; shift 2 ;;
		--note)   _note=$2; shift 2 ;;
		--saddr)  _sa=$2; shift 2 ;;
		--daddr)  _da=$2; shift 2 ;;
		--sport)  _sp=$2; shift 2 ;;
		--dport)  _dp=$2; shift 2 ;;
		--proto)  _pr=$2; shift 2 ;;
		*) echo "未知参数: $1" >&2; exit 2 ;;
		esac
	done
	if [ "$_app" = 0 ] && [ -z "$_sa" ]; then
		echo "必须给 --app-id 或 --saddr/--daddr（不接受无限定导出）" >&2
		exit 2
	fi
	_msg="{"
	[ "$_app" != 0 ] && _msg="$_msg\"app_id\":$_app,"
	[ -n "$_sa" ] && _msg="$_msg\"saddr\":\"$_sa\",\"daddr\":\"$_da\","
	[ -n "$_sp" ] && _msg="$_msg\"sport\":$_sp,"
	[ -n "$_dp" ] && _msg="$_msg\"dport\":$_dp,"
	[ -n "$_pr" ] && _msg="$_msg\"proto\":$_pr,"
	[ "$_limit" != 0 ] && _msg="$_msg\"limit\":$_limit,"
	[ -n "$_note" ] && _msg="$_msg\"note\":\"$_note\","
	_msg=$(printf '%s' "$_msg" | sed 's/,$/}/')
	[ "$_msg" = "{" ] && _msg="{}"
	_r=$(ubusq nextgate.dpi correction_export "$_msg")
	[ -n "$_r" ] || { echo "导出失败：nextgate.dpi 不可用或参数错误" >&2; exit 1; }
	_file=$(printf '%s' "$_r" | sed -n 's/.*"file": "\([^"]*\)".*/\1/p')
	_ent=$(printf '%s' "$_r" | sed -n 's/.*"entries": ([0-9]*).*/\1/p')
	if [ -z "$_file" ] || [ "$_file" = "" ]; then
		_err=$(printf '%s' "$_r" | sed -n 's/.*"error": "\([^"]*\)".*/\1/p')
		echo "未导出：${_err:-没有匹配的流}" >&2
		exit 1
	fi
	if [ "${NG_JSON:-0}" -eq 1 ] 2>/dev/null; then
		printf '%s\n' "$_r"
	else
		echo "已导出 $_ent 条证据（仅保存到本机，不会上传）"
		echo "文件: $_file"
	fi
	;;

list)
	_r=$(ubusq nextgate.dpi correction_list)
	[ -n "$_r" ] || { echo "nextgate.dpi 不可用" >&2; exit 4; }
	if [ "${NG_JSON:-0}" -eq 1 ] 2>/dev/null; then
		printf '%s\n' "$_r"
	else
		_c=$(printf '%s' "$_r" | sed -n 's/.*"count": ([0-9]*).*/\1/p')
		echo "已导出文件 ${_c:-0} 份（仅保存在本机，不会上传）"
		printf '%s' "$_r" | tr -d '\n' | sed 's/"correction-/\n"correction-/g' |
			sed -n 's/^"(correction-[^"]*)"/  \1/p'
	fi
	;;

show)
	_f=${1:?用法: ng-correction.sh show <文件名>}
	_p="/usr/data/nextgate/corrections/$_f"
	[ -f "$_p" ] || { echo "文件不存在: $_p" >&2; exit 3; }
	head -n 20 "$_p"
	;;

*)
	echo "未知命令: $CMD（用 --help）" >&2
	exit 2
	;;
esac