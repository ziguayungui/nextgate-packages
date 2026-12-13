#!/bin/sh
# ng-capture.sh —— 路由侧一键抓包（T38 host 骨架）
#
# 安全约束（评审要求）：
#   * 必须显式 --consent-yes（用户同意书），否则拒绝
#   * 限时长（1..300 秒）与限大小（1..200 MB），避免占满存储
#   * snaplen 65535（平台要求完整 ClientHello）
#   * **本地脱敏未实现**：本脚本只抓原始包；若未脱敏，用户侧 bundle 会被
#     validate-bundle.py 拒绝（anonymized=false）。脱敏应由采集代理完成。
#
# 用法：
#   ng-capture.sh --seconds 60 --max-mb 50 --out /tmp/ngcap --consent-yes
#   ng-capture.sh --dry-run ...            # 只打印将执行的命令
#   ng-capture.sh --self-test
set -u

SECONDS_=60
MAX_MB=50
OUT=/tmp/ngcap
IFACE=br-lan
CONSENT=0
DRY=0

usage() {
	echo "用法: $0 --seconds N --max-mb M --out DIR [--iface IF] --consent-yes [--dry-run]" >&2
	exit 2
}

while [ $# -gt 0 ]; do
	case "$1" in
	--seconds) SECONDS_=$2; shift 2 ;;
	--max-mb) MAX_MB=$2; shift 2 ;;
	--out) OUT=$2; shift 2 ;;
	--iface) IFACE=$2; shift 2 ;;
	--consent-yes) CONSENT=1; shift ;;
	--dry-run) DRY=1; shift ;;
	--self-test) SELF=1; shift ;;
	-h|--help) usage ;;
	*) usage ;;
	esac
done

validate() {
	case "$SECONDS_" in ''|*[!0-9]*) echo "seconds 必须是整数" >&2; return 2;; esac
	case "$MAX_MB" in ''|*[!0-9]*) echo "max-mb 必须是整数" >&2; return 2;; esac
	[ "$SECONDS_" -ge 1 ] && [ "$SECONDS_" -le 300 ] || { echo "seconds 需 1..300" >&2; return 2; }
	[ "$MAX_MB" -ge 1 ] && [ "$MAX_MB" -le 200 ] || { echo "max-mb 需 1..200" >&2; return 2; }
	[ "$CONSENT" -eq 1 ] || { echo "拒绝：缺少 --consent-yes（用户同意书）" >&2; return 3; }
	return 0
}

self_test() {
	SECONDS_=500; CONSENT=1
	validate >/dev/null 2>&1 && { echo "FAIL: 时长越界未拒绝"; return 1; }
	SECONDS_=60; MAX_MB=999; validate >/dev/null 2>&1 && { echo "FAIL: 大小越界未拒绝"; return 1; }
	MAX_MB=50; CONSENT=0; validate >/dev/null 2>&1 && { echo "FAIL: 缺同意书未拒绝"; return 1; }
	CONSENT=1; validate >/dev/null 2>&1 || { echo "FAIL: 合法参数被拒"; return 1; }
	echo "✅ ng-capture self-test 通过（时长/大小/同意书约束）"
	return 0
}

if [ "${SELF:-0}" -eq 1 ]; then
	self_test
	exit $?
fi

validate || exit $?

if [ "$DRY" -eq 1 ]; then
	echo "将执行: tcpdump -i $IFACE -s 65535 -w $OUT/traffic.pcap -G $SECONDS_ -W 1 -C $MAX_MB"
	echo "manifest: source=user consent.granted=true anonymized=false（需采集代理脱敏）"
	exit 0
fi

command -v tcpdump >/dev/null 2>&1 || { echo "缺少 tcpdump" >&2; exit 4; }
mkdir -p "$OUT" || exit 4
tcpdump -i "$IFACE" -s 65535 -w "$OUT/traffic.pcap" -G "$SECONDS_" -W 1 -C "$MAX_MB" >/dev/null 2>&1 || {
	echo "tcpdump 失败（接口/权限？）" >&2
	exit 4
}
SIZE=$(wc -c <"$OUT/traffic.pcap" 2>/dev/null || echo 0)
SHA=$(sha256sum "$OUT/traffic.pcap" 2>/dev/null | awk '{print $1}')
NOW=$(date -Iseconds 2>/dev/null || date)
cat >"$OUT/manifest.json" <<EOF
{
  "bundle_id": "capture-$(date +%Y%m%d%H%M%S)",
  "source": "user",
  "tier": "C",
  "captured_at": "$NOW",
  "device": {"model": "router", "os": "OpenWrt", "package": "n/a", "version": "n/a"},
  "network": {"wan": "dual", "dns": "unknown", "proxy": "none"},
  "scenario": {"actions": ["capture"], "duration_s": $SECONDS_},
  "pcap": {"file": "traffic.pcap", "snaplen": 65535, "sha256": "$SHA"},
  "consent": {"granted": true, "anonymized": false},
  "note": "size=$SIZE; 未脱敏，需采集代理处理后才可入库"
}
EOF
echo "capture → $OUT（size=$SIZE, sha256=$SHA）"
echo "⚠️  未脱敏：anonymized=false，validate-bundle 会拒绝入库"
exit 0
