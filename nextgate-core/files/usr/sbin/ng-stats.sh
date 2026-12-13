#!/bin/sh
# ng-stats.sh —— 汇总 per-CPU 统计
#
# 注意 bpftool 的输出是 JSON，字段形如：
#     "pkts_total": 20,
# 用 -F'"' 分割会得到：{空} {pkts_total} {: 20,}
# 即 $2=键名、$3=": 20,"。早期版本按 $4 取值，永远拿到空字符串，
# 汇总结果全是 0 —— 而程序其实工作正常，只是脚本读错了。
# 这里改成从 $3 里剥掉非数字字符。
S=/sys/fs/bpf/nextgate/ng_stats

[ -e "$S" ] || { echo "ng_stats 未 pin（数据面未加载）" >&2; exit 1; }

bpftool map dump pinned "$S" 2>/dev/null \
 | grep -oE '"(pkts_total|pkts_vpn_skip|pkts_term_disabled|pkts_blocked|pkts_ratelimit|pkts_rule_hit|pkts_default|marks_set)": *[0-9]+' \
 | sed 's/"//g; s/ //g' \
 | awk -F: '{a[$1]+=$2} END{
       printf "pkts_total=%d  marks_set=%d  rule_hit=%d  default=%d\n",
              a["pkts_total"], a["marks_set"], a["pkts_rule_hit"], a["pkts_default"];
       printf "blocked=%d  vpn_skip=%d  term_disabled=%d  ratelimit=%d\n",
              a["pkts_blocked"], a["pkts_vpn_skip"], a["pkts_term_disabled"], a["pkts_ratelimit"];
   }'
