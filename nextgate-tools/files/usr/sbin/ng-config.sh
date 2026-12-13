#!/bin/sh
# ng-config.sh —— 配置版本快照 / 回滚 / 出厂重置（M1-06）
#
# ===============================================================
# 为什么需要它
# ===============================================================
# 现在的状态：用户改坏了配置，唯一出路是"刷机"或手工 uci set 一条条改回来。
# 网关是家庭网络的入口，改坏 = 全家断网，而**没有后悔药**。
#
# 本工具提供三件事：
#   snapshot   给当前配置拍一个带标签的快照（自动去重，内容没变就不新建）
#   rollback   回到某个快照（回滚前自动给当前配置再拍一张，防止"回滚也回不来"）
#   factory    一键回到出厂配置
#
# ===============================================================
# 三条设计原则
# ===============================================================
# 1. **哈希排除易变字段**：global.revision / config_version / updated_at /
#    last_apply 是服务运行时写的，不参与"配置是否相同"的判断。
#    不排除的话，回滚后哪怕内容一样，哈希也对不上 → 永远"回滚失败"。
# 2. **回滚前先自救**：自动 snapshot（label=auto:before-rollback）。
#    否则用户回滚到一个错误版本，就再也回不到"刚才那版"了。
# 3. **出厂配置来自包内的只读副本**：/usr/share/nextgate/factory/nextgate.config，
#    它由包安装时放入、**不随用户修改而变化**（而 /etc/config/nextgate 是 conffile，
#    升级保留、用户可改）。拿 /etc/config/nextgate 当出厂基线是错的。
#
# 用法：
#   ng-config.sh snapshot [--label "说明"]
#   ng-config.sh list
#   ng-config.sh show <id>
#   ng-config.sh rollback <id|last> [--confirm]
#   ng-config.sh factory [--confirm]
#   ng-config.sh verify [<id>]          # 当前配置与快照/出厂是否一致
#   ng-config.sh -j ...                 # JSON 输出
#
# 退出码：0 成功；1 失败；2 参数错误；3 找不到；4 依赖不可用
set -u

VER_DIR=${NG_CONFIG_VER_DIR:-/usr/data/nextgate/config/versions}
FACTORY=${NG_CONFIG_FACTORY:-/usr/share/nextgate/factory/nextgate.config}
META_DIR="$VER_DIR"
KEEP=20

NG_LIB=/usr/lib/nextgate/ng-output.sh
[ -f "$NG_LIB" ] && . "$NG_LIB"
NG_JSON=${NG_JSON:-0}

EX_OK=0; EX_FAIL=1; EX_USAGE=2; EX_NOTFOUND=3; EX_UNAVAIL=4

log()  { [ "$NG_JSON" -eq 1 ] || echo "$*"; }
jmsg() { [ "$NG_JSON" -eq 1 ] && printf '%s\n' "$1"; }

die() { _c=$1; shift; if [ "$NG_JSON" -eq 1 ]; then
	printf '{"ok":false,"error":"%s"}\n' "$*"; else echo "错误：$*" >&2; fi; exit "$_c"; }

need_uci() { command -v uci >/dev/null 2>&1 || die "$EX_UNAVAIL" "没有 uci"; }

# 当前配置的规范化导出（排除运行时易变字段，见上文原则 1）
export_canon() {
	uci export nextgate 2>/dev/null |
		grep -vE "^\s*option (revision|config_version|updated_at|last_apply) " 
}

hash_canon() {
	sha256sum | cut -d' ' -f1
}

cur_hash() { export_canon | hash_canon; }

snapshot_file_hash() {
	[ -f "$1" ] || { echo ""; return; }
	grep -vE "^\s*option (revision|config_version|updated_at|last_apply) " "$1" | hash_canon
}

# 出厂副本的规范化哈希。
#
# 为什么不能直接哈希文件：默认配置文件里**大量注释**（几百行说明），
# 而 `uci export` 只输出有效配置、且会规范化 section 命名。
# 拿"带注释的原文"和"uci 规范化导出"比哈希，结果永远不等 ——
# 实测表现是"重置成功但 verify 说不是出厂配置"，会把人带偏。
# 做法：把出厂副本放进一个临时 uci 目录，用 uci 自己导出再哈希。
factory_hash() {
	[ -f "$FACTORY" ] || { echo ""; return; }
	_t=$(mktemp -d 2>/dev/null) || return
	mkdir -p "$_t"
	cp "$FACTORY" "$_t/nextgate" 2>/dev/null || { rm -rf "$_t"; return; }
	uci -c "$_t" export nextgate 2>/dev/null |
		grep -vE "^\s*option (revision|config_version|updated_at|last_apply) " | hash_canon
	rm -rf "$_t"
}

next_id() {
	_n=$(ls "$VER_DIR" 2>/dev/null | grep -cE '^[0-9]+\.uci$')
	echo $((_n + 1))
}

do_snapshot() {
	_label=${1:-}
	_force=${2:-0}
	need_uci
	mkdir -p "$VER_DIR" || die "$EX_FAIL" "无法创建 $VER_DIR"
	_h=$(cur_hash)
	# 内容与最新快照相同：不重复建（避免列表被无意义版本淹没）
	_last=$(ls -1 "$VER_DIR"/[0-9]*.uci 2>/dev/null | sort -V | tail -1)
	if [ "$_force" = 0 ] && [ -n "${_last:-}" ] && [ "$(snapshot_file_hash "$_last")" = "$_h" ]; then
		log "配置与最新快照相同（$(basename "$_last")），未新建"
		jmsg "{\"ok\":true,\"created\":false,\"id\":\"$(basename "$_last" .uci)\",\"hash\":\"$_h\"}"
		return 0
	fi
	_id=$(next_id)
	_f="$VER_DIR/$_id.uci"
	export_canon > "$_f" || die "$EX_FAIL" "写快照失败"
	chmod 600 "$_f"
	_ts=$(date +%s)
	_secs=$(grep -cE '^\s*(config|option|list) ' "$_f")
	printf 'id=%s\nts=%s\nlabel=%s\nhash=%s\nbytes=%s\nsections=%s\n' \
		"$_id" "$_ts" "$_label" "$_h" "$(wc -c < "$_f" | tr -d ' ')" "$_secs" \
		> "$VER_DIR/$_id.meta"
	chmod 600 "$VER_DIR/$_id.meta"
	# 只保留最近 KEEP 个
	_n=$(ls -1 "$VER_DIR"/[0-9]*.uci 2>/dev/null | wc -l)
	if [ "$_n" -gt "$KEEP" ]; then
		ls -1 "$VER_DIR"/[0-9]*.uci | sort -n | head -n $((_n - KEEP)) | while read -r old; do
			rm -f "$old" "${old%.uci}.meta"
		done
	fi
	log "已创建快照 #$_id（${_label:-无标签}），hash=$_h"
	jmsg "{\"ok\":true,\"created\":true,\"id\":\"$_id\",\"hash\":\"$_h\",\"label\":\"$_label\"}"
}

meta_get() {
	[ -f "$VER_DIR/$1.meta" ] || { echo ""; return; }
	sed -n "s/^$2=//p" "$VER_DIR/$1.meta"
}

resolve_id() {
	case "$1" in
	last) ls -1 "$VER_DIR"/[0-9]*.uci 2>/dev/null | sort -n | tail -1 | xargs -r basename | sed 's/\.uci$//' ;;
	*) echo "$1" ;;
	esac
}

do_list() {
	if [ "$NG_JSON" -eq 1 ]; then
		printf '{"ok":true,"versions":['
		_first=1
		for f in $(ls -1 "$VER_DIR"/[0-9]*.uci 2>/dev/null | sort -n); do
			id=$(basename "$f" .uci)
			[ "$_first" = 1 ] || printf ','
			_first=0
			printf '{"id":"%s","ts":%s,"label":"%s","hash":"%s","bytes":%s}' \
				"$id" "$(meta_get "$id" ts)" "$(meta_get "$id" label)" \
				"$(meta_get "$id" hash)" "$(meta_get "$id" bytes)"
		done
		printf ']}\n'
		return 0
	fi
	log "配置版本（目录 $VER_DIR）："
	if ! ls "$VER_DIR"/[0-9]*.uci >/dev/null 2>&1; then
		log "  （无）"
		return 0
	fi
	_cur=$(cur_hash)
	for f in $(ls -1 "$VER_DIR"/[0-9]*.uci | sort -n); do
		id=$(basename "$f" .uci)
		_h=$(meta_get "$id" hash)
		_mark=""
		[ "$_h" = "$_cur" ] && _mark=" ← 当前配置"
		printf '  #%-3s %s  %-28s %6s 字节%s\n' "$id" \
			"$(date -d @$(meta_get "$id" ts) '+%Y-%m-%d %H:%M' 2>/dev/null || echo "$(meta_get "$id" ts)")" \
			"$(meta_get "$id" label)" "$(meta_get "$id" bytes)" "$_mark"
	done
}

do_show() {
	id=$(resolve_id "${1:-last}")
	[ -n "$id" ] || die "$EX_NOTFOUND" "没有快照"
	f="$VER_DIR/$id.uci"
	[ -f "$f" ] || die "$EX_NOTFOUND" "快照 #$id 不存在"
	[ "$NG_JSON" -eq 1 ] && { printf '{"ok":true,"id":"%s","content":' "$id"; json_escape < "$f"; printf '}\n'; return 0; }
	cat "$f"
}

apply_config() {
	uci commit nextgate 2>/dev/null || true
	# 用依赖图启动器做"按序重启"，避免并发重启互相抢（M3）
	if [ -x /usr/sbin/nextgate-start-all ]; then
		/usr/sbin/nextgate-start-all >/dev/null 2>&1 || true
	else
		for s in nextgate-dp nextgate-wan nextgate-dpi; do
			/etc/init.d/$s restart >/dev/null 2>&1 || true
		done
	fi
}

do_rollback() {
	id=$(resolve_id "${1:-last}")
	[ -n "$id" ] || die "$EX_NOTFOUND" "没有可回滚的快照"
	f="$VER_DIR/$id.uci"
	[ -f "$f" ] || die "$EX_NOTFOUND" "快照 #$id 不存在"
	_confirm=${2:-}
	[ "$_confirm" = "--confirm" ] || die "$EX_USAGE" "回滚会重写配置并重启服务，需 --confirm"
	_want=$(meta_get "$id" hash)

	# 原则 2：回滚前先自救
	do_snapshot "auto:before-rollback" 1 >/dev/null 2>&1 || true

	uci import nextgate < "$f" || die "$EX_FAIL" "导入快照失败"
	apply_config
	sleep 3
	_got=$(cur_hash)
	if [ "$_got" = "$_want" ]; then
		log "已回滚到 #$id（hash=$_got）"
		jmsg "{\"ok\":true,\"id\":\"$id\",\"hash\":\"$_got\"}"
		return 0
	fi
	die "$EX_FAIL" "回滚后配置与快照不一致（期望 $_want，实际 $_got）"
}

do_factory() {
	_confirm=${1:-}
	[ "$_confirm" = "--confirm" ] || die "$EX_USAGE" "出厂重置会清空当前配置，需 --confirm"
	[ -f "$FACTORY" ] || die "$EX_UNAVAIL" "缺少出厂配置副本 $FACTORY（包未正确安装？）"
	_want=$(factory_hash)

	do_snapshot "auto:before-factory-reset" 1 >/dev/null 2>&1 || true

	cp "$FACTORY" /etc/config/nextgate || die "$EX_FAIL" "写出厂配置失败"
	apply_config
	sleep 3
	_got=$(cur_hash)
	if [ "$_got" = "$_want" ]; then
		log "已恢复出厂配置（hash=$_got）"
		jmsg "{\"ok\":true,\"factory\":true,\"hash\":\"$_got\"}"
		return 0
	fi
	die "$EX_FAIL" "重置后与出厂配置不一致（期望 $_want，实际 $_got）"
}

do_verify() {
	_cur=$(cur_hash)
	if [ $# -ge 1 ]; then
		id=$(resolve_id "$1")
		_want=$(meta_get "$id" hash)
		[ -n "$_want" ] || die "$EX_NOTFOUND" "快照 #$id 不存在"
		[ "$_cur" = "$_want" ] && { log "与快照 #$id 一致（$_cur）"; jmsg "{\"ok\":true,\"same\":true,\"hash\":\"$_cur\"}"; return 0; }
		die "$EX_FAIL" "与快照 #$id 不一致（快照 $_want，当前 $_cur）"
	fi
	_fh=$(factory_hash)
	[ "$_cur" = "$_fh" ] && { log "当前配置 = 出厂配置（$_cur）"; jmsg "{\"ok\":true,\"factory\":true,\"hash\":\"$_cur\"}"; return 0; }
	die "$EX_FAIL" "当前配置 ≠ 出厂配置（出厂 $_fh，当前 $_cur）"
}

json_escape() {
	awk 'BEGIN{ORS=""} { gsub(/\\/,"\\\\"); gsub(/"/,"\\\""); printf "%s\\n", $0 }'
}

CMD=${1:-help}; shift 2>/dev/null || true
case "$CMD" in
-j) NG_JSON=1; CMD=${1:-help}; shift 2>/dev/null || true ;;
esac

case "$CMD" in
snapshot)
	_label=""
	while [ $# -gt 0 ]; do case "$1" in --label) _label=$2; shift 2 ;; *) shift ;; esac; done
	do_snapshot "$_label" ;;
list) do_list ;;
show) do_show "${1:-last}" ;;
rollback) do_rollback "${1:-last}" "${2:-}" ;;
factory|factory-reset) do_factory "${1:-}" ;;
verify) do_verify "$@" ;;
help|-h|--help|*)
	cat <<EOF
ng-config.sh —— 配置版本 / 回滚 / 出厂重置（M1-06）

  snapshot [--label "说明"]     给当前配置拍快照
  list                          列出快照（← 标记当前配置）
  show <id|last>                查看快照内容
  rollback <id|last> --confirm  回滚（回滚前自动自救快照）
  factory --confirm             恢复出厂配置（来自包内只读副本）
  verify [<id>]                 校验当前配置与快照/出厂是否一致

目录：$VER_DIR（保留最近 $KEEP 个）
出厂副本：$FACTORY
EOF
	[ "$CMD" = help ] || [ "$CMD" = -h ] || [ "$CMD" = --help ] || exit "$EX_USAGE"
	;;
esac