extends "res://src/sim/system_base.gd"
## S10 DayCycle — 昼夜周期系统。
##
## 顺序：NIGHT（夜班）→ DAY（白班）→ 日终结算 → 下一天 NIGHT。
## 开局：day = 1，phase = NIGHT，phase_tick = 0。
## 1 tick = 1/tick_rate 秒；阶段时长（tick）= seconds * tick_rate，默认 600s * 10 = 6000 tick。
##
## 阶段切换事件 EVT_PHASE_CHANGED 载荷约定（重要）：
##   { "day": int, "phase": int, "prev_phase": int }
##   - day 为“切换后的当前天”（切换完成后的 _day）：
##       * NIGHT → DAY：day 保持当天（例如第 1 天夜班结束 → {day: 1, phase: DAY, prev_phase: NIGHT}）。
##       * DAY → 日终 → NIGHT：先以旧 day 调用 S9.finalize_day(day)，再 day += 1，
##         事件中 day 为新一天的编号（例如第 1 天白班结束 → {day: 2, phase: NIGHT, prev_phase: DAY}）。
##   - prev_phase 为切换前的阶段。
##
## 日终顺序（DAY 结束时，在同一 tick 内）：
##   1. 调用 S9 Economy 的 finalize_day(旧 day)（若 S9 不存在/未实现 finalize_day 则安全跳过；EVT_DAY_SETTLED 由 S9 自己发出）
##   2. day += 1
##   3. phase = NIGHT，phase_tick = 0
##   4. 发出 EVT_PHASE_CHANGED {day: 新 day, phase: PHASE_NIGHT, prev_phase: PHASE_DAY}
##
## 速度/暂停属于渲染层 SimClock，不在本模块；本模块始终按 tick 推进。

const Protocol = preload("res://src/core/protocol.gd")

const MODULE_ID := "S10_day_cycle"
const ECONOMY_ID := "S9_economy"

const DEFAULT_TICK_RATE := 10
const DEFAULT_DAY_SECONDS := 600
const DEFAULT_NIGHT_SECONDS := 600

var _world = null
var _day: int = 1
var _phase: int = Protocol.PHASE_NIGHT
var _phase_tick: int = 0
var _day_ticks: int = DEFAULT_DAY_SECONDS * DEFAULT_TICK_RATE
var _night_ticks: int = DEFAULT_NIGHT_SECONDS * DEFAULT_TICK_RATE
var _tick_rate: int = DEFAULT_TICK_RATE

func module_id() -> String:
	return MODULE_ID

func setup(world) -> void:
	_world = world
	_day = 1
	_phase = Protocol.PHASE_NIGHT
	_phase_tick = 0
	_tick_rate = DEFAULT_TICK_RATE
	var day_seconds: float = float(DEFAULT_DAY_SECONDS)
	var night_seconds: float = float(DEFAULT_NIGHT_SECONDS)
	if world != null:
		var data = world.get("data")
		if data != null and data.has_method("get_balance"):
			var bal: Dictionary = data.get_balance()
			if bal != null and not bal.is_empty():
				_tick_rate = maxi(1, int(bal.get("tick_rate", DEFAULT_TICK_RATE)))
				day_seconds = float(bal.get("day_seconds", DEFAULT_DAY_SECONDS))
				night_seconds = float(bal.get("night_seconds", DEFAULT_NIGHT_SECONDS))
	_day_ticks = maxi(1, int(round(day_seconds * float(_tick_rate))))
	_night_ticks = maxi(1, int(round(night_seconds * float(_tick_rate))))

## 测试/调试用：直接覆盖当前阶段的 tick 时长（白班天数时长与夜班时长），不重置天数与阶段进度。
## 每项最小为 1 tick。
func configure(day_ticks: int, night_ticks: int) -> void:
	_day_ticks = maxi(1, day_ticks)
	_night_ticks = maxi(1, night_ticks)

func step(_tick: int) -> void:
	_phase_tick += 1
	var total: int = _phase_ticks_total()
	if _phase_tick < total:
		return
	if _phase == Protocol.PHASE_NIGHT:
		# NIGHT → DAY（同一天）
		_phase = Protocol.PHASE_DAY
		_phase_tick = 0
		_emit_phase_changed(Protocol.PHASE_NIGHT)
	else:
		# DAY 结束 → 日终结算（旧 day）→ day += 1 → NIGHT（新一天）
		var settled_day: int = _day
		_finalize_economy_day(settled_day)
		_day += 1
		_phase = Protocol.PHASE_NIGHT
		_phase_tick = 0
		_emit_phase_changed(Protocol.PHASE_DAY)

func handle_command(_type: StringName, _payload: Dictionary) -> bool:
	# 无专有命令：全部忽略（返回 false，交给后续系统或由 world 发出 CommandRejected）。
	return false

# ---- 查询 API ----

func get_phase() -> int:
	return _phase

func get_phase_name() -> String:
	if _phase >= 0 and _phase < Protocol.PHASE_NAMES.size():
		return String(Protocol.PHASE_NAMES[_phase])
	return "unknown"

func get_day() -> int:
	return _day

func get_phase_ticks_total() -> int:
	return _phase_ticks_total()

func get_phase_tick() -> int:
	return _phase_tick

## 当前阶段进度 0..1（phase_tick / 阶段总 tick）。
func get_phase_progress() -> float:
	var total: int = _phase_ticks_total()
	if total <= 0:
		return 0.0
	return clampf(float(_phase_tick) / float(total), 0.0, 1.0)

# ---- 存档 ----

func to_dict() -> Dictionary:
	return {
		"day": _day,
		"phase": _phase,
		"phase_tick": _phase_tick,
		"day_ticks": _day_ticks,
		"night_ticks": _night_ticks,
		"tick_rate": _tick_rate,
	}

func from_dict(d: Dictionary) -> bool:
	if d == null or not (d is Dictionary):
		return false
	if not d.has("day") or not d.has("phase") or not d.has("phase_tick"):
		return false
	if not (d["day"] is int or d["day"] is float):
		return false
	if not (d["phase"] is int or d["phase"] is float):
		return false
	if not (d["phase_tick"] is int or d["phase_tick"] is float):
		return false
	var new_day: int = int(d["day"])
	var new_phase: int = int(d["phase"])
	var new_tick: int = int(d["phase_tick"])
	var new_day_ticks: int = _day_ticks
	var new_night_ticks: int = _night_ticks
	var new_tick_rate: int = _tick_rate
	if d.has("day_ticks"):
		if not (d["day_ticks"] is int or d["day_ticks"] is float):
			return false
		new_day_ticks = int(d["day_ticks"])
	if d.has("night_ticks"):
		if not (d["night_ticks"] is int or d["night_ticks"] is float):
			return false
		new_night_ticks = int(d["night_ticks"])
	if d.has("tick_rate"):
		if not (d["tick_rate"] is int or d["tick_rate"] is float):
			return false
		new_tick_rate = int(d["tick_rate"])
	# 校验全部字段后再一次性赋值，避免失败时留下半截状态。
	if new_day < 1 or new_tick < 0:
		return false
	if new_phase != Protocol.PHASE_NIGHT and new_phase != Protocol.PHASE_DAY:
		return false
	if new_day_ticks < 1 or new_night_ticks < 1 or new_tick_rate < 1:
		return false
	var total: int = new_day_ticks if new_phase == Protocol.PHASE_DAY else new_night_ticks
	if new_tick > total:
		return false
	_day = new_day
	_phase = new_phase
	_phase_tick = new_tick
	_day_ticks = new_day_ticks
	_night_ticks = new_night_ticks
	_tick_rate = new_tick_rate
	return true

# ---- 内部 ----

func _phase_ticks_total() -> int:
	if _phase == Protocol.PHASE_DAY:
		return _day_ticks
	return _night_ticks

func _emit_phase_changed(prev_phase: int) -> void:
	if _world != null and _world.get("events") != null:
		_world.events.emit(Protocol.EVT_PHASE_CHANGED, {
			"day": _day,
			"phase": _phase,
			"prev_phase": prev_phase,
		})

func _finalize_economy_day(settled_day: int) -> void:
	if _world == null or not _world.has_method("get_system"):
		return
	var economy = _world.get_system(ECONOMY_ID)
	if economy != null and economy.has_method("finalize_day"):
		economy.finalize_day(settled_day)
