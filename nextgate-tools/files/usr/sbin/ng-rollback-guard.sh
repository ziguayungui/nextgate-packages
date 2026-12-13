#!/bin/sh
# ng-rollback-guard.sh —— 高风险配置操作的"失联自动回滚"看门狗（M1-07）
#
# ===============================================================
# 要解决的问题
# ===============================================================
# 用户/网页改"管理网段、LAN IP、DNS、防火墙"这类配置时，最常见的翻车是
# **一改完自己就连不上了**：改错了网段、把管理口划进了错误 VLAN、
# 把自己所在的 IP 段拉黑……此时用户既进不了页面、也没法发命令回滚。
#
# 本工具的做法（业界常见，如企业防火墙的 "commit-confirm"）：
#   1. 改之前先拍快照，然后 arm 一个 60 秒的确认窗口
#   2. 60 秒内用户必须 confirm（页面点"我还在"/命令行 ng-rollback-guard confirm）
#   3. 没确认 → **自动回滚**到改前快照
#   4. 另外：即使没到 60 秒，只要探测到"管理面已经不可达"（LAN 地址丢失、
#      链路 down），立刻回滚，不等窗口结束
#
# ===============================================================
# 为什么必须"独立进程 + 落盘状态"
# ===============================================================
# 因为要防范的场景里，**配置本身被改坏**：服务会重启、ubus 可能连不上、
# 甚至网络栈被重置。看门狗不能依赖 ubus 或任何被重启的服务，只能是
# 一个用 nohup/setsid 脱离终端的 sh 进程 + 一个状态文件。
# ===============================================================
#
# ===============================================================
# 为什么要连 network / dhcp 一起快照（r486 设备实测发现）
# ===============================================================
# 直觉上"回滚配置"就是 ng-config 的 nextgate 包。但**管理面不在这个包里**：
# LAN IP、网段、DHCP 都在 UCI 的 network / dhcp 包。实测把 lan.ipaddr 改掉后，
# 看门狗正确判定了失联、也回滚了 nextgate —— 结果设备依然连不上，
# 因为 network 里的错误地址没人恢复。
#
# 所以本脚本的"回滚"必须是两段：
#   ① 恢复 network / dhcp（管理面本身）
#   ② 恢复 nextgate（业务配置，走 ng-config 的版本机制）
# 顺序不能反：先让管理面回到可达状态，再重启业务服务。
#
# ===============================================================
# 为什么状态文件必须带 token（r486 设备验收抓到）
# ===============================================================
# 状态文件是单一固定路径 /usr/data/nextgate/rollback/state。
# 如果上一个窗口的循环还没退出（回滚本身要重启服务、耗时数秒），
# 此时用户又 arm 了一次新窗口，新状态被写到同一个路径 ——
# 旧循环结束时会 `rm -f` 这个路径，**把新窗口的状态删掉**：
# 表现为"新窗口布防了，但永远不会回滚"（比报错更危险，因为它静默失效）。
#
# 修法：每次 arm 生成 token 写进状态；循环每次动作前校验 token 仍是自己的。
# token 不匹配 → 说明窗口已被替换，循环直接退出，不删任何东西。
#
# 用法：
#   ng-rollback-guard.sh arm [--window 60] [--label "改LAN段"] [--no-probe]
#        拍快照 + 起看门狗，输出快照 id（高风险操作改完后调用 confirm）
#   ng-rollback-guard.sh confirm        # 我还在，确认保留新配置
#   ng-rollback-guard.sh status         # 当前窗口状态（含剩余秒数）
#   ng-rollback-guard.sh disarm         # 取消看门狗（不确认、不回滚）
#
# 退出码：0 成功；1 失败；2 参数错误；3 无窗口；4 依赖不可用
set -u

STATE_DIR=${NG_RB_STATE_DIR:-/usr/data/nextgate/rollback}
STATE="$STATE_DIR/state"
LOG="$STATE_DIR/guard.log"
NG_CONFIG=${NG_CONFIG:-/usr/sbin/ng-config.sh}
LAN_IF=${NG_RB_LAN_IF:-br-lan}
EX_OK=0; EX_FAIL=1; EX_USAGE=2; EX_NONE=3; EX_UNAVAIL=4

mkdir -p "$STATE_DIR" 2>/dev/null
chmod 700 "$STATE_DIR" 2>/dev/null

glogn() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null; }

# 我这个循环还"拥有"当前状态文件吗？（token 一致才算）
state_owns() {
	_st=$1; _tk=$2
	[ -f "$_st" ] || return 1
	_now_tk=$(sed -n 's/^token=//p' "$_st" | head -1)
	[ "$_now_tk" = "$_tk" ]
}

# 恢复管理面（network / dhcp）。这两个包不在 ng-config 的版本体系里，
# 但恰恰是"改坏就进不去"的那部分。
restore_mgmt() {
	for _pkg in network dhcp; do
		_f="$STATE_DIR/pre-$_pkg"
		[ -s "$_f" ] || continue
		if uci import "$_pkg" < "$_f" 2>>"$LOG"; then
			uci commit "$_pkg" 2>>"$LOG" || true
			glogn "管理面 $_pkg 已恢复到布防前"
		else
			glogn "⚠ 管理面 $_pkg 恢复失败（备份在 $_f）"
		fi
	done
	# 让地址/路由立刻生效；reload 比 restart 温和，但地址变更需要 restart 级别
	/etc/init.d/network reload >/dev/null 2>&1 || /etc/init.d/network restart >/dev/null 2>&1 || true
	/etc/init.d/dnsmasq reload >/dev/null 2>&1 || true
	sleep 2
}

state_get() { [ -f "$STATE" ] && sed -n "s/^$1=//p" "$STATE" | head -1; }

lan_addr() {
	ip -4 addr show "$LAN_IF" 2>/dev/null |
		sed -n 's/.*inet \([0-9.]*\)\/.*/\1/p' | head -1
}

lan_up() {
	[ -e "/sys/class/net/$LAN_IF" ] || { echo "0"; return; }
	_s=$(cat "/sys/class/net/$LAN_IF/operstate" 2>/dev/null)
	[ "$_s" = "up" ] && echo 1 || echo 0
}

do_arm() {
	_window=60
	_label=""
	_probe=1
	while [ $# -gt 0 ]; do
		case "$1" in
		--window) _window=$2; shift 2 ;;
		--label)  _label=$2; shift 2 ;;
		--no-probe) _probe=0; shift ;;
		*) shift ;;
		esac
	done
	case "$_window" in ''|*[!0-9]*) echo "window 必须是秒数" >&2; exit $EX_USAGE ;; esac
	[ "$_window" -ge 10 ] || { echo "window 至少 10 秒（太短来不及确认）" >&2; exit $EX_USAGE; }
	[ -x "$NG_CONFIG" ] || { echo "缺少 $NG_CONFIG" >&2; exit $EX_UNAVAIL; }

	# 已在窗口内：先解除旧的，避免两个看门狗互相回滚
	[ -f "$STATE" ] && { glogn "arm 覆盖旧窗口（旧 id=$(state_get id)）"; rm -f "$STATE"; }

	# 1) 快照（自动标签）
	_out=$("$NG_CONFIG" snapshot --label "auto:before-risky${_label:+:$_label}" 2>&1)
	_id=$(echo "$_out" | sed -n 's/^已创建快照 #\([0-9]*\).*/\1/p')
	[ -n "$_id" ] || _id=$("$NG_CONFIG" list 2>/dev/null | sed -n 's/^  #\([0-9]*\) .*/\1/p' | tail -1)
	[ -n "$_id" ] || { echo "拍快照失败" >&2; exit $EX_FAIL; }

	# 管理面（network / dhcp）随窗口一起备份 —— 它不在 nextgate 包里
	for _pkg in network dhcp; do
		uci export "$_pkg" 2>/dev/null > "$STATE_DIR/pre-$_pkg" || true
	done

	_now=$(date +%s)
	_expect_addr=$(lan_addr)
	_token="$(date +%s)-$$"
	cat > "$STATE" <<EOF
token=$_token
id=$_id
label=$_label
armed_at=$_now
window=$_window
deadline=$((_now + _window))
probe=$_probe
lan_if=$LAN_IF
expect_addr=$_expect_addr
EOF
	chmod 600 "$STATE"
	glogn "arm: id=$_id window=${_window}s probe=$_probe expect_lan=$_expect_addr label=${_label:-无}"

	# 2) 起独立看门狗（脱离终端，父进程退出也不受影响）
	setsid sh "$0" _loop "$STATE" >>"$LOG" 2>&1 </dev/null &
	echo "已布防：窗口 ${_window}s，快照 #$_id。改完请执行 confirm（或等超时自动回滚）"
}

do_loop() {
	_st=${1:?内部参数}
	fails=0
	_tk=$(sed -n 's/^token=//p' "$_st" 2>/dev/null | head -1)
	while :; do
		if ! state_owns "$_st" "$_tk"; then
			# 两种情况：已 confirm/disarm（文件被删），或又被 arm 了一次（token 变了）。
			# 两种都不该再回滚 —— 尤其后者：新窗口是用户的**新意图**。
			glogn "loop: 窗口已结束或被替换（token 不再是自己的），退出（不回滚）"
			return 0
		fi
		id=$(sed -n 's/^id=//p' "$_st" | head -1)
		deadline=$(sed -n 's/^deadline=//p' "$_st" | head -1)
		probe=$(sed -n 's/^probe=//p' "$_st" | head -1)
		expect=$(sed -n 's/^expect_addr=//p' "$_st" | head -1)
		now=$(date +%s)

		if [ -n "$deadline" ] && [ "$now" -ge "$deadline" ]; then
			glogn "超时未确认（window 到期）→ 自动回滚到 #$id"
			restore_mgmt
			"$NG_CONFIG" rollback "$id" --confirm >>"$LOG" 2>&1
			state_owns "$_st" "$_tk" && rm -f "$_st"
			rm -f "$STATE_DIR"/pre-network "$STATE_DIR"/pre-dhcp
			glogn "回滚完成，看门狗退出"
			return 0
		fi

		if [ "${probe:-1}" = 1 ]; then
			_cur=$(lan_addr)
			_up=$(lan_up)
			_bad=""
			[ -n "${expect:-}" ] && [ "$_cur" != "$expect" ] && _bad="管理地址变化（期望 $expect，实际 ${_cur:-无}）"
			[ "$_up" = 1 ] || _bad="${_bad:+$_bad；}LAN 链路 down"
			if [ -n "$_bad" ]; then
				fails=$((fails + 1))
				glogn "探测异常 ${fails}/2：$_bad"
				if [ "$fails" -ge 2 ]; then
					glogn "判定管理面已失联 → 立即回滚到 #$id（不等窗口结束）"
					restore_mgmt
					"$NG_CONFIG" rollback "$id" --confirm >>"$LOG" 2>&1
					state_owns "$_st" "$_tk" && rm -f "$_st"
					rm -f "$STATE_DIR"/pre-network "$STATE_DIR"/pre-dhcp
					glogn "回滚完成，看门狗退出"
					return 0
				fi
			else
				fails=0
			fi
		fi
		sleep 3
	done
}

case "${1:-status}" in
arm) shift; do_arm "$@" ;;
_loop) shift; do_loop "$@" ;;
confirm)
	if [ -f "$STATE" ]; then
		_id=$(state_get id)
		rm -f "$STATE" "$STATE_DIR"/pre-network "$STATE_DIR"/pre-dhcp
		glogn "confirm: 用户确认保留新配置（丢弃快照 #$_id 的自动回滚）"
		echo "已确认，新配置保留（快照 #$_id 仍在版本列表里，可手动回滚）"
	else
		echo "当前没有待确认窗口" >&2
		exit $EX_NONE
	fi
	;;
disarm)
	if [ -f "$STATE" ]; then rm -f "$STATE" "$STATE_DIR"/pre-network "$STATE_DIR"/pre-dhcp; glogn "disarm: 手动解除看门狗（未确认未回滚）"; echo "已解除"; else echo "没有窗口" >&2; exit $EX_NONE; fi
	;;
status)
	if [ -f "$STATE" ]; then
		_now=$(date +%s); _dl=$(state_get deadline)
		printf '窗口进行中：快照 #%s，剩余 %s 秒（标签 %s）\n' \
			"$(state_get id)" "$((_dl - _now))" "$(state_get label)"
	else
		echo "没有待确认窗口"
		exit $EX_NONE
	fi
	;;
status-json)
	if [ -f "$STATE" ]; then
		_now=$(date +%s); _dl=$(state_get deadline)
		printf '{"armed":true,"id":"%s","remaining":%s,"label":"%s"}\n' \
			"$(state_get id)" "$((_dl - _now))" "$(state_get label)"
	else
		printf '{"armed":false}\n'
		exit $EX_NONE
	fi
	;;
help|-h|--help|*)
	cat <<EOF
ng-rollback-guard.sh —— 失联自动回滚看门狗（M1-07）

  arm [--window 60] [--label 说明] [--no-probe]
        拍快照并布防；改完高风险配置后必须 confirm
  confirm      确认保留新配置
  status       窗口状态
  status-json  机器可读状态
  disarm       解除看门狗（不确认也不回滚，慎用）

探测（默认开）：每 3 秒检查 LAN 地址是否与布防时一致、链路是否 up；
连续 2 次异常即判定"管理面失联"并立即回滚，不等窗口结束。
状态目录：$STATE_DIR
EOF
	;;
esac