#!/bin/sh
# ng-output.sh —— NextGate CLI 统一输出与退出码契约
#
# 被 ngtool 与 nextgate-cli 共同 source。
#
# 为什么单独抽一个文件
# -------------------
# 两个 CLI 原先各写一套 `sed -n 's/.*"x": *...'` 提取，同一份状态
# 在两处显示不同；`ngtool -j/--json` 只解析了参数、从未生效
# （又一个"文档承诺、实现为空"）。脚本无法复用断言，测试只能靠 grep 中文。
#
# 统一后的契约（所有 NextGate CLI 必须遵守）：
#   1. 默认 human 模式：把后端返回的同一份 JSON 缩进展开，只给人看，
#      不保证逐字稳定，但结构真实、不丢字段。
#   2. --json 模式：stdout **只**输出一个 JSON 值，不含任何人类文字。
#      出错时也是 JSON（{"status":"error",...}），不会污染 stdout。
#   3. 退出码固定（脚本只依赖这个，不依赖文案）：
#        0  成功
#        1  运行失败（后端报错、写入失败）
#        2  用法错误（参数缺失或非法）
#        3  对象不存在（id / 名称查不到）
#        4  依赖不可用（ubus 对象缺失、sidecar 未运行、缺命令）
#   4. 人类提示一律走 stderr；stdout 只放结果。
#
# 设计取舍：human 模式不做"漂亮的表格"。表格要为每种命令写一套
# 字段映射，字段一改就静默错位（本项目已多次踩到）。直接缩进展开
# 同一份 JSON，字段增减自动跟随，调试时看到的和 --json 完全一致。

NG_JSON=0

NG_EX_OK=0
NG_EX_FAIL=1
NG_EX_USAGE=2
NG_EX_NOTFOUND=3
NG_EX_UNAVAIL=4

ng_json_mode() { [ "$NG_JSON" -eq 1 ]; }

# JSON 字符串转义：反斜杠、双引号、制表符；换行直接去掉。
# 不用 jq —— 目标机不一定装，且这里只需要最小转义。
ng_esc() {
	printf '%s' "$1" | tr -d '\n\r' | \
		sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/	/\\t/g'
}

# 把紧凑 JSON 缩进展开（字符串内的结构字符不参与）。
#
# 用「延迟换行」而不是「见 { 就换行」：后者对空对象 {} / 空数组 []
# 会多输出一个只含空白的行，既难看也会让 diff 抖动。
# pend[d] 记录"第 d 层刚打开、还没遇到内容"，遇到第一个内容字符时才
# 补换行和缩进；遇到闭合时若仍 pend，说明是空容器，直接贴着写。
ng_pretty_json() {
	awk '
	function indent(d,   s, k) {
		s = ""
		for (k = 0; k < d; k++) s = s "  "
		return s
	}
	function flush(d) {
		if (pend[d]) { out = out "\n" indent(d); pend[d] = 0 }
	}
	{ buf = buf $0 "\n" }
	END {
		n = length(buf); depth = 0; ins = 0; out = ""
		for (i = 1; i <= n; i++) {
			c = substr(buf, i, 1)
			if (ins) {
				out = out c
				if (c == "\\") { i++; out = out substr(buf, i, 1); continue }
				if (c == "\"") ins = 0
				continue
			}
			if (c == "\"") { flush(depth); ins = 1; out = out c; continue }
			if (c == "{" || c == "[") {
				flush(depth)
				depth++
				pend[depth] = 1
				out = out c
				continue
			}
			if (c == "}" || c == "]") {
				if (!pend[depth]) out = out "\n" indent(depth - 1)
				out = out c
				depth--
				continue
			}
			if (c == ",") { out = out ",\n" indent(depth); continue }
			if (c == ":") { out = out ": "; continue }
			if (c == " " || c == "\t" || c == "\n" || c == "\r") continue
			flush(depth)
			out = out c
		}
		print out
	}'
}

# 输出一个 JSON 值。human 模式缩进展开，json 模式原样。
ng_out() {
	if ng_json_mode; then
		printf '%s\n' "$1"
	else
		printf '%s\n' "$1" | ng_pretty_json
	fi
}

# 统一错误出口：$1=退出码 $2...=消息
ng_err() {
	_code="$1"
	shift
	_msg="$*"
	if ng_json_mode; then
		printf '{"status":"error","code":%d,"message":"%s"}\n' \
			"$_code" "$(ng_esc "$_msg")"
	else
		printf 'ng: %s\n' "$_msg" >&2
	fi
	exit "$_code"
}

# 成功结果（用于无后端返回值的写操作）
ng_ok() {
	_msg="${1:-ok}"
	if ng_json_mode; then
		printf '{"status":"ok","message":"%s"}\n' "$(ng_esc "$_msg")"
	else
		printf '%s\n' "$_msg"
	fi
}

ng_need_cmd() {
	command -v "$1" >/dev/null 2>&1 || \
		ng_err "$NG_EX_UNAVAIL" "缺少命令 $1"
}

ng_need_ubus() {
	ng_need_cmd ubus
	ubus list "$1" >/dev/null 2>&1 || \
		ng_err "$NG_EX_UNAVAIL" "接口 $1 未注册（sidecar 在跑吗？）"
}

# 调用 ubus 并输出原始 JSON。失败统一转成退出码 1。
ng_ubus() {
	_obj="$1"
	_m="$2"
	shift 2
	if [ $# -gt 0 ]; then
		_out=$(ubus call "$_obj" "$_m" "$1" 2>&1)
	else
		_out=$(ubus call "$_obj" "$_m" 2>&1)
	fi
	_rc=$?
	if [ "$_rc" -ne 0 ]; then
		ng_err "$NG_EX_FAIL" "ubus 调用失败 $_obj.$_m: $_out"
	fi
	ng_out "$_out"
}

# 取原始 JSON 用于拼装（不输出）。失败返回 null，便于组合对象。
ng_raw() {
	_obj="$1"
	_m="$2"
	shift 2
	if [ $# -gt 0 ]; then
		ubus call "$_obj" "$_m" "$1" 2>/dev/null || printf 'null'
	else
		ubus call "$_obj" "$_m" 2>/dev/null || printf 'null'
	fi
}

# 把任意标量转成**合法 JSON 值**：空 -> null，布尔/数字原样，其余加引号。
#
# 为什么必须有它：拼装 JSON 时如果字段缺失（ubus 未运行、方法没返回该字段），
# 直接 printf ',"k":%s' "" 会产出 `"k":,` —— 不是合法 JSON。
# 这类错误在 human 模式下看不出来（只是少一行），只有脚本解析时才炸，
# 且现场往往是"设备有问题"的时候，正好是最不该再出错的时刻。
ng_jval() {
	_v="${1:-}"
	if [ -z "$_v" ]; then printf 'null'; return 0; fi
	case "$_v" in
	true|false) printf '%s' "$_v"; return 0 ;;
	esac
	case "$_v" in
	*[!0-9-]*) printf '"%s"' "$(ng_esc "$_v")" ;;
	*)         printf '%s' "$_v" ;;
	esac
}

# 从（可能多行的）JSON 里取出某个 key 对应的对象/数组原文。
#
# 为什么需要它：ubus 的输出是**缩进过的多行 JSON**：
#     "failover": {
#         "enabled": true,
#         ...
#     },
# 而 `sed -n 's/.*"failover":{//p'` 这类单行正则只对紧凑 JSON 有效，
# 对多行输出会静默返回空 —— 然后 `set -u` 在下游炸出
# "_in_fb: parameter not set"，或者更糟：不炸但显示全空。
#
# 这里用 awk 做括号配平，对多行/紧凑两种形态都成立。
#   用法：ng_jobj <key>  （stdin 读 JSON）
#   输出：该 key 的 { } 或 [ ] 原文；找不到输出空
ng_jobj() {
	awk -v key="$1" '
	BEGIN { inp = 0; depth = 0; ins = 0; out = "" }
	{
		line = $0
		if (!inp) {
			# 在本行找 "key" 后面第一个 { 或 [
			if (match(line, "\"" key "\"[ \t]*:")) {
				rest = substr(line, RSTART + RLENGTH)
				# 找第一个非空白字符
				p = 0
				n = length(rest)
				while (p < n && substr(rest, p + 1, 1) ~ /[ \t]/) p++
				c = substr(rest, p + 1, 1)
				if (c == "{" || c == "[") {
					inp = 1
					line = substr(rest, p + 1)
				} else {
					next
				}
			} else {
				next
			}
		}
		if (inp) {
			i = 1
			m = length(line)
			while (i <= m) {
				ch = substr(line, i, 1)
				if (ins) {
					out = out ch
					if (ch == "\\") { i++; out = out substr(line, i, 1); continue }
					if (ch == "\"") ins = 0
					i++
					continue
				}
				if (ch == "\"") { ins = 1; out = out ch; i++; continue }
				if (ch == "{" || ch == "[") { depth++; out = out ch; i++; continue }
				if (ch == "}" || ch == "]") {
					depth--
					out = out ch
					i++
					if (depth == 0) { print out; exit }
					continue
				}
				out = out ch
				i++
			}
		}
	}'
}

# 从（可能多行的）JSON 里取标量值，跨行也成立。
# ng_get 只对"key 与 value 在同一行"有效，多行 JSON 会漏。
ng_jget() {
	ng_jobj_all "$1" | head -1
}

# 紧凑化：把多行 JSON 压成一行，便于后续用 ng_get 提取。
# 注意只压结构空白，字符串内部不动。
ng_compact() {
	awk '
	BEGIN { ins = 0 }
	{
		n = length($0)
		for (i = 1; i <= n; i++) {
			c = substr($0, i, 1)
			if (ins) {
				out = out c
				if (c == "\\") { i++; out = out substr($0, i, 1); continue }
				if (c == "\"") ins = 0
				continue
			}
			if (c == "\"") { ins = 1; out = out c; continue }
			if (c == " " || c == "\t" || c == "\r" || c == "\n") continue
			out = out c
		}
	}
	END { print out }'
}

# 取某个 key 的所有标量出现（跨行有效）
ng_jobj_all() {
	ng_compact | sed -n "s/.*\"$1\":[[:space:]]*\"\{0,1\}\([^\",}]*\)\"\{0,1\}.*/\1/p"
}

# 从 JSON 里取标量（不依赖 jq）。仅用于 human 提示，不用于断言。
ng_get() {
	sed -n "s/.*\"$1\":[[:space:]]*\"\{0,1\}\([^\",}]*\)\"\{0,1\}.*/\1/p" | head -1
}
