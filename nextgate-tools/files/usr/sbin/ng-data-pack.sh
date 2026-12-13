#!/bin/sh
# ng-data-pack.sh —— 设备侧数据包工具（T9/T10，无 python 依赖）
#
# 命令：
#   ng-data-pack.sh pack <srcdir> <out.ngdata> [version]
#   ng-data-pack.sh verify <pack.ngdata>
#   ng-data-pack.sh apply <pack.ngdata> <destdir>
#   ng-data-pack.sh rollback <destdir>
#
# 格式：tar.gz + manifest.json（逐文件 sha256 + version）。
# 设计：apply 先校验，再解到临时目录，原子替换 dest（旧版保留 dest.prev）。
set -u

usage() { echo "用法: $0 pack|verify|apply|rollback ..." >&2; exit 2; }
die() { echo "ERROR: $*" >&2; exit 1; }

manifest_field() {
	# $1=manifest file $2=key  (只支持顶层字符串字段 version)
	sed -n 's/.*"'"$2"'"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$1" | head -1
}

manifest_files() {
	# 输出 "sha rel" 行
	sed -n 's/.*"files"[[:space:]]*:[[:space:]]*{\(.*\)}.*/\1/p' "$1" |
		tr ',' '\n' |
		sed -n 's/[[:space:]]*"\([^"]*\)"[[:space:]]*:[[:space:]]*"\([0-9a-f]*\)".*/\2 \1/p'
}

cmd_pack() {
	SRC=$1 OUT=$2 VER=${3:-$(date +%Y%m%d%H%M%S)}
	[ -d "$SRC" ] || die "源目录不存在: $SRC"
	TMP=$(mktemp -d /tmp/ngdp.XXXXXX) || die mktemp
	trap 'rm -rf "$TMP"' EXIT INT TERM
	: >"$TMP/manifest.json"
	printf '{"format":1,"version":"%s","files":{' "$VER" >>"$TMP/manifest.json"
	FIRST=1
	(cd "$SRC" && find . -type f | sed 's|^\./||' | sort) >"$TMP/list"
	while IFS= read -r rel; do
		[ -n "$rel" ] || continue
		h=$(sha256sum "$SRC/$rel" | awk '{print $1}')
		[ $FIRST -eq 1 ] || printf ',' >>"$TMP/manifest.json"
		FIRST=0
		printf '"%s":"%s"' "$rel" "$h" >>"$TMP/manifest.json"
	done <"$TMP/list"
	printf '}}\n' >>"$TMP/manifest.json"

	tar czf "$OUT.tmp" -C "$SRC" $(cat "$TMP/list") || die tar
	tar czf "$OUT.manifest.tmp" -C "$TMP" manifest.json || die tar2
	# 合并两个 tar：解包再打包（简单可靠）
	M=$(mktemp -d /tmp/ngdm.XXXXXX)
	tar xzf "$OUT.manifest.tmp" -C "$M"
	tar xzf "$OUT.tmp" -C "$M"
	( cd "$M" && tar czf "$OUT" $(find . -type f | sed 's|^\./||' | sort) )
	rm -rf "$M" "$OUT.tmp" "$OUT.manifest.tmp"
	echo "packed $(wc -l <"$TMP/list") files → $OUT (version=$VER)"
}

extract_manifest() {
	tar xzf "$1" -O manifest.json 2>/dev/null
}

cmd_verify() {
	P=$1
	[ -f "$P" ] || die "包不存在: $P"
	M=$(mktemp /tmp/ngman.XXXXXX)
	extract_manifest "$P" >"$M" || die "缺 manifest.json"
	BAD=0; N=0
	D=$(mktemp -d /tmp/ngv.XXXXXX); tar xzf "$P" -C "$D" 2>/dev/null || die extract
	manifest_files "$M" >"$M.list"
	while read -r sha rel; do
		[ -n "$rel" ] || continue
		N=$((N+1))
		if [ ! -f "$D/$rel" ]; then echo "  FAIL $rel（缺失）"; BAD=$((BAD+1)); continue; fi
		got=$(sha256sum "$D/$rel" | awk '{print $1}')
		if [ "$got" != "$sha" ]; then echo "  FAIL $rel"; BAD=$((BAD+1)); fi
	done <"$M.list"
	rm -rf "$D"
	VER=$(manifest_field "$M" version)
	rm -f "$M" "$M.list"
	echo "verify: files=$N errors=$BAD version=$VER"
	[ "$BAD" -eq 0 ]
}

cmd_apply() {
	P=$1 DEST=$2
	cmd_verify "$P" || die "校验失败，拒绝应用"
	PARENT=$(dirname "$DEST")
	mkdir -p "$PARENT"
	TMP=$(mktemp -d "$PARENT/.ngdata.XXXXXX") || die mktemp
	tar xzf "$P" -C "$TMP" || die extract
	rm -f "$TMP/manifest.json"
	PREV="$DEST.prev"
	[ -e "$PREV" ] && rm -rf "$PREV"
	[ -e "$DEST" ] && mv "$DEST" "$PREV"
	mv "$TMP" "$DEST" || die move
	echo "applied → $DEST"
}

cmd_rollback() {
	DEST=$1 PREV="$1.prev"
	[ -e "$PREV" ] || die "无回滚版本: $PREV"
	rm -rf "$DEST.rollback"
	[ -e "$DEST" ] && mv "$DEST" "$DEST.rollback"
	mv "$PREV" "$DEST"
	rm -rf "$DEST.rollback"
	echo "rolled back → $DEST"
}

[ $# -ge 1 ] || usage
case "$1" in
pack)     shift; [ $# -ge 2 ] || usage; cmd_pack "$@" ;;
verify)   shift; [ $# -ge 1 ] || usage; cmd_verify "$@" ;;
apply)    shift; [ $# -ge 2 ] || usage; cmd_apply "$@" ;;
rollback) shift; [ $# -ge 1 ] || usage; cmd_rollback "$@" ;;
*) usage ;;
esac
