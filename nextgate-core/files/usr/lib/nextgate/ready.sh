# ready.sh —— 启动就绪判据（2026-12-09，M0.6-F1）
#
# ===============================================================
# 这个文件解决什么问题
# ===============================================================
# 原实现把"等基础设施就绪"写成**固定秒数轮询**：
# i=0; while [ $i -lt 15 ]; do ...; sleep 1; i=$((i+1)); done
# 超时后只打一条 logger 就继续启动（fail-open）。
#
# 竞品飞鱼分流为同一模式付出的代价（D 级情报，其更新日志）：
# V5.4.5（2026-02-25）"修复特殊情况下重启路由后服务无法自启动
# （主要发生在路由重启时网络拨号缓慢的情形）"
# V7.4.2（2026-09-09）"修复在网络质量不佳场景下重启路由无法自动启动服务"
# —— **同一故障模式跨 6.5 个月修了两次**。
#
# 根因不是"秒数太小"，而是判据选错了：
# "慢"不等于"坏"**。慢速 PPPoE 拨号是正常场景，不该被当成异常，
# 更不该在 15 秒后放弃并留下一个"看起来在跑、实际降级"的进程。
#
# ===============================================================
# 本文件的判据
# ===============================================================
# ① 就绪 = 条件成立（事件/状态），不是"等够 N 秒"；
# ② 等待**无上限**（默认 300s 只是最终兜底），每 10s 打一条进度日志，
# 让"卡在等什么"在 logread 里可见；
# ③ 真的到上限 → 写降级标记文件（供 ubus/UI 读取）+ 明确告警，
# 而不是只在日志里留一句；
# ④ 轮询间隔**只能是整数秒**（busybox 无 FLOAT_DURATION 时
# `sleep 0.5` 会静默失败，导致宽限期实际归零 —— 已踩过）。
#
# 为什么抽成独立文件：为了**可离线测试**。
# 这段逻辑的失败方式是"看起来起来了、其实降级"，只能靠单测覆盖；
# init 脚本本身（/etc/rc.common）在宿主机无法执行。
#
# 依赖（全部通过 PATH 注入，便于测试打桩）：
# ubus list <obj>   查询对象是否存在
# sleep N           整数秒
# logger -t TAG M   系统日志
# ===============================================================
# 降级标记文件：存在 = dpi 在降级态运行，内容为原因
NG_READY_DEGRADED_MARK="${NG_READY_DEGRADED_MARK:-/tmp/nextgate-dpi.degraded}"

# 默认参数（可在 /etc/config/nextgate 的 global 段覆盖，见 init 脚本）
NG_READY_BASE_MAX="${NG_READY_BASE_MAX:-300}"   # 基础对象等待兜底上限（秒）
NG_READY_DP_MAX="${NG_READY_DP_MAX:-300}"       # 数据面等待兜底上限（秒）
NG_READY_LOG_EVERY="${NG_READY_LOG_EVERY:-10}"  # 每 N 秒打一条进度日志

# ng_ready_wait_objects <max_seconds> <log_every> <obj1> [obj2 ...]
#
# 等所有 ubus 对象都出现。成功返回 0 并清掉降级标记；
# 到上限仍缺则写降级标记、打印明细、返回 1（**调用方决定是否继续启动**）。
ng_ready_wait_objects()
{
	local max="$1" every="$2"
	shift 2
	local i=0 missing=0 o

	# 参数防御：非数字一律按 0 处理，避免 [ -lt ] 报错后静默空转
	case "$max" in ''|*[!0-9]*) max=0 ;; esac
	case "$every" in ''|*[!0-9]*) every=10 ;; esac
	[ "$every" -gt 0 ] || every=10

	while :; do
		missing=0
		for o in "$@"; do
			ubus -t 3 list "$o" >/dev/null 2>&1 || missing=$((missing + 1))
		done
		if [ "$missing" -eq 0 ]; then
			# 成功也要留痕：排查"重启后识别慢"时，需要知道
			# "等了多久才就绪" —— 只有失败日志是查不出慢启动的。
			[ "$i" -gt 0 ] && logger -t nextgate-dpi \
				"基础 ubus 对象已就绪（$# 个），耗时 ${i}s"
			rm -f "$NG_READY_DEGRADED_MARK" 2>/dev/null
			return 0
		fi

		# 每 every 秒报一次"还缺几个、等了多久"，让慢启动可见而不是静默
		if [ $((i % every)) -eq 0 ]; then
			logger -t nextgate-dpi \
				"等待基础 ubus 对象：已等 ${i}s，仍缺 ${missing} 个（上限 ${max}s）"
		fi

		if [ "$max" -gt 0 ] && [ "$i" -ge "$max" ]; then
			logger -t nextgate-dpi \
				"警告：等满 ${max}s 仍有 ${missing} 个基础对象未就绪（启动竞态）"
			for o in "$@"; do
				ubus -t 3 list "$o" >/dev/null 2>&1 || \
					logger -t nextgate-dpi "  缺失: $o"
			done
			printf 'ubus objects missing after %ss: %s\n' \
				"$max" "$missing" >"$NG_READY_DEGRADED_MARK" 2>/dev/null
			return 1
		fi

		sleep 1
		i=$((i + 1))
	done
}

# ng_ready_wait_path <max_seconds> <log_every> <path> <描述>
#
# 等某个内核文件/挂载点出现（典型：/sys/fs/bpf/nextgate/app_map）。
ng_ready_wait_path()
{
	local max="$1" every="$2" path="$3" what="$4"
	local i=0

	case "$max" in ''|*[!0-9]*) max=0 ;; esac
	case "$every" in ''|*[!0-9]*) every=10 ;; esac
	[ "$every" -gt 0 ] || every=10

	while :; do
		if [ -e "$path" ]; then
			[ "$i" -gt 0 ] && logger -t nextgate-dpi \
				"${what}已就绪，耗时 ${i}s"
			rm -f "$NG_READY_DEGRADED_MARK" 2>/dev/null
			return 0
		fi

		if [ $((i % every)) -eq 0 ]; then
			logger -t nextgate-dpi \
				"等待${what}：已等 ${i}s（$path 未出现，上限 ${max}s）"
		fi

		if [ "$max" -gt 0 ] && [ "$i" -ge "$max" ]; then
			logger -t nextgate-dpi \
				"警告：等满 ${max}s，${what}仍未就绪（$path）—— 识别功能降级"
			printf '%s not ready after %ss: %s\n' \
				"$what" "$max" "$path" >"$NG_READY_DEGRADED_MARK" 2>/dev/null
			return 1
		fi

		sleep 1
		i=$((i + 1))
	done
}

# ===============================================================
# ng_svc_wait_deps <svc> —— 按 service-deps.conf 等待前置服务就绪
# ===============================================================
# 为什么统一成一个函数：以前每个 init 各写一段 while+sleep，
# 秒数不同（10 / 60）、超时行为不同（有的 fail-open 有的直接放弃），
# 谁依赖谁只写在注释里 —— 设备实测因此踩过三次（升级卡 5 分钟、
# 慢拨号带降级启动、顺序错导致规则静默不生效）。
#
# 行为：
#   · 依赖表缺失或该服务无前置 → 立即返回 0（不是错误）
#   · 逐个前置等待，任一超时 → 写 degraded 标记并返回 1（**不静默**）
#   · 就绪判据来自表：marker:<路径>（校验 pid 存活）/ ubus:<对象>
#   · 上限：开机 NG_READY_BASE_MAX(300s)；PKG_UPGRADE=1 时收紧 45s
# ===============================================================
# ===============================================================
# ng_ready_wait_spec <spec> <max> <every> <what>
# ===============================================================
# 按"就绪判据字符串"派发等待（M3 后续，2026-12-10）。
#
# 为什么单独抽出来：派发本身有坑，而且是**静默**的 ——
#   case 里的 `ubusready|*)` 实际是"ubusready **或任意字符串**"，
#   于是 ubus:/marker: 判据全被它吞掉（竖线没转义）。
#   2026-12-10 设备实测现象：dpi 等 wan 时日志出现
#     "ubus ubus:nextgate.wan.ubus:nextgate.wan"
#   —— 对象名被当成 ubusready 参数重复拼接。
# 抽出来后 tests/test-ready-dispatch.sh 可以直接喂各种 spec 断言走向。
#
# 格式：
#   ubusready|<obj>|<method>|<field>|<fallback-marker>
#   ubus:<obj>            等 ubus 对象注册
#   marker:<path>         等文件标记（校验 pid 存活）
#   其它 / 空             → 配置错误，明确告警并失败（不假装成功）
# ===============================================================
ng_ready_wait_spec()
{
	_spec="$1"; _max="$2"; _every="$3"; _what="${4:-dep}"

	case "$_spec" in
	ubusready\|*)
		_rest="${_spec#ubusready|}"
		_obj="${_rest%%|*}"; _rest="${_rest#*|}"
		_meth="${_rest%%|*}"; _rest="${_rest#*|}"
		_fld="${_rest%%|*}"; _fb="${_rest#*|}"
		if ng_ready_wait_ubus_ready "$_obj" "$_meth" "$_fld" \
			"$_max" "$_every" "$_what"; then
			return 0
		fi
		# 兜底只接受**绝对路径**：spec 少写字段时 ${_rest#*|} 会退化成
		# 上一段内容（如 "ready"），拿它当路径去等会白等 5s 且日志误导。
		case "$_fb" in
		/*) _fb_ok=1 ;;
		*)  _fb_ok=0 ;;
		esac
		if [ "$_fb_ok" = 1 ] && \
			ng_ready_wait_marker 5 "$_every" "$_fb" "$_what 兜底标记"; then
			logger -t nextgate-dpi \
				"${_what}：ubus 就绪接口不可用，已回退文件标记（旧版本 dp？）"
			return 0
		fi
		return 1
		;;
	marker:*)
		ng_ready_wait_marker "$_max" "$_every" \
			"${_spec#marker:}" "$_what 就绪标记"
		return $?
		;;
	ubus:*)
		# ★ 只传对象名！ng_ready_wait_objects 是**变参**（可等多个对象），
		#   把 $_what 当第 4 个参数传进去 = 让它去等一个名叫
		#   "nextgate-wan"（服务名）的对象 —— 永远不存在，
		#   于是每此开机都等满上限（设备实测 300s）后才降级启动。
		#   2026-12-10 实测现象：
		#     等待基础 ubus 对象：已等 0s，仍缺 2 个
		#     警告：等满 300s 仍有 1 个基础对象未就绪（启动竞态）
		#   教训：变参函数的"最后几个参数"极容易被当成标签误传，
		#   而桩测试如果只断言"被调用了"，就抓不到。
		ng_ready_wait_objects "$_max" "$_every" "${_spec#ubus:}"
		return $?
		;;
	"")
		logger -t nextgate-dpi "依赖判据为空（$_what）—— 配置错误"
		return 1
		;;
	*)
		logger -t nextgate-dpi \
			"无法识别的就绪判据 '$_spec'（$_what）—— 配置错误"
		return 1
		;;
	esac
}

ng_svc_wait_deps()
{
	_svc="$1"
	_conf="${NG_DEPS_CONF:-/usr/lib/nextgate/service-deps.conf}"

	[ -f "$_conf" ] || return 0
	# shellcheck disable=SC1090
	. "$_conf"

	_max="${NG_READY_BASE_MAX:-300}"
	if [ -n "${PKG_UPGRADE:-}" ] && [ "$_max" -gt 45 ]; then
		_max=45
	fi
	_every="${NG_READY_LOG_EVERY:-10}"

	if ! command -v ng_svc_field >/dev/null 2>&1; then
		logger -t nextgate-dpi "依赖表缺少查表函数 ng_svc_field（配置错误）"
		return 1
	fi

	_needs=$(ng_svc_field "$_svc" needs)
	[ -z "$_needs" ] && return 0

	_failed=""
	for _dep in $_needs; do
		_ready=$(ng_svc_field "$_dep" ready)
		# 派发逻辑单独成函数，便于 tests/test-ready-dispatch.sh 直接断言
		# （case 的竖线转义坑无法靠 grep 门禁兜住，必须真跑）。
		ng_ready_wait_spec "$_ready" "$_max" "$_every" "$_dep" \
			|| _failed="$_failed $_dep"
	done

	if [ -n "$_failed" ]; then
		logger -t nextgate-dpi \
			"${_svc} 的前置服务未就绪：$_failed（上限 ${_max}s）—— 降级启动"
		printf '%s deps missing after %ss:%s\n' \
			"$_svc" "$_max" "$_failed" >"${NG_READY_DEGRADED_MARK:-/tmp/nextgate-${_svc}.degraded}" 2>/dev/null
		return 1
	fi
	return 0
}

# ===============================================================
# ng_ready_wait_marker <max> <every> <marker-path> <what>
# ===============================================================
# 就绪标记存在还不够 —— 必须校验**标记里的 pid 还在**。
# 为什么：/tmp 不随重启清空（部分设备），或进程崩溃后残留文件，
# 只看文件存在会读到"旧进程写的就绪"，然后在下游写入全部失败。
# 标记格式："<pid> <epoch> <note>"（首字段必须是 pid）。
# ===============================================================
ng_ready_wait_marker()
{
	_max="$1"; _every="$2"; _mark="$3"; _what="${4:-就绪标记}"
	[ -n "$_max" ] || _max=300
	[ -n "$_every" ] || _every=10
	i=0
	_pid=""
	while :; do
		if [ -f "$_mark" ]; then
			_pid=$(head -c 32 "$_mark" 2>/dev/null | awk '{print $1}')
			if [ -n "$_pid" ] && kill -0 "$_pid" 2>/dev/null; then
				[ "$i" -gt 0 ] && logger -t nextgate-dpi \
					"${_what}：已等 ${i}s 后就绪"
				return 0
			fi
		fi

		if [ $((i % _every)) -eq 0 ]; then
			logger -t nextgate-dpi \
				"等待${_what}：已等 ${i}s（上限 ${_max}s）"
		fi

		if [ "$_max" -gt 0 ] && [ "$i" -ge "$_max" ]; then
			logger -t nextgate-dpi \
				"警告：等满 ${_max}s，${_what}仍未就绪（$_mark）"
			return 1
		fi

		sleep 1
		i=$((i + 1))
	done
}

# ===============================================================
# ng_ready_wait_ubus_ready <obj> <method> <field> <max> <every> <what>
# ===============================================================
# 等"某个 ubus 方法的返回里 field 为真"（M3 后续，2026-12-10）。
#
# 为什么比文件标记优雅：
#   · 文件标记需要读内容 + 校验 pid（约定靠字符串）
#   · 这是**接口**：调用方问服务自己"你好了吗"，服务按内部状态回答
#     （dp 的回答是 loaded && attached && 已初始化 -> ready:true）
#
# 兜底策略：ubus 调用失败（对象未注册/方法不存在）时**继续等**，
# 不直接失败 —— 服务还没起来时对象自然不存在，那是正常中间态。
# 调用方（ng_svc_wait_deps）在整体超时后再决定是否回退到文件标记。
# ===============================================================
ng_ready_wait_ubus_ready()
{
	_obj="$1"; _meth="$2"; _field="${3:-ready}"; _max="$4"; _every="$5"
	_what="${6:-$_obj.$_meth}"
	[ -n "$_max" ] || _max=300
	[ -n "$_every" ] || _every=10
	i=0
	while :; do
		_out=$(ubus -t 3 call "$_obj" "$_meth" 2>/dev/null)
		if [ -n "$_out" ]; then
			_val=$(printf '%s' "$_out" | jsonfilter -e "@.$_field" 2>/dev/null)
			case "$_val" in
			true|1)
				[ "$i" -gt 0 ] && logger -t nextgate-dpi \
					"${_what}：已等 ${i}s 后就绪（ubus 接口）"
				return 0
				;;
			esac
		fi

		if [ $((i % _every)) -eq 0 ]; then
			logger -t nextgate-dpi \
				"等待${_what}：已等 ${i}s（ubus 未就绪，上限 ${_max}s）"
		fi

		if [ "$_max" -gt 0 ] && [ "$i" -ge "$_max" ]; then
			logger -t nextgate-dpi \
				"警告：等满 ${_max}s，${_what}仍未就绪（ubus $_obj.$_meth）"
			return 1
		fi

		sleep 1
		i=$((i + 1))
	done
}
