extends "res://src/sim/system_base.gd"
## S6 Workforce — 工人招募/解雇、每日工资、店员与楼层分配、每层速度系数。
##
## 数据：
##   total_workers        工人总数（初始 balance.starting_workers = 4）
##   hire_cost_current    下一名工人的招聘费（初始 balance.hire_cost = 80，每招 1 人 +hire_cost_growth = 10）
##   cashier_count        白班收银员人数（0..total_workers）
##   floor_weights        {floor: int} 各层工厂人手权重，按比例归一化；默认全部给首层（floor 0 = 1F）
##   wage_per_day         每人每天工资（balance.worker_wage_per_day = 5）
##
## 每 tick（在 S10 之后、S4 之前）：
##   1. 扫描事件队列中尚未处理的 EVT_DAY_SETTLED → 工资日结（record_cost("wages", ...) + spend(...)）
##   2. 白班工厂可用人手 = total_workers - cashier_count；夜班 = total_workers（店员回厂）
##   3. 按 floor_weights 比例整数分配到各层（最大余数法，余数相同给楼层号小者）
##   4. 每层 factor = demand <= 0 ? 1.0 : clamp(assigned / demand, 0, 1)
##      → 调用 S4_production.set_floor_speed_factor(floor, factor)
##
## 跨模块依赖全部通过 world.get_system(id) 动态获取并做 null / has_method 防护，
## 缺失时安全降级（默认 NIGHT、无需求 → factor 1.0、无经济系统 → 免费招聘/仅记账）。

const Protocol = preload("res://src/core/protocol.gd")

const MODULE_ID := "S6_workforce"
const S4_ID := "S4_production"
const S9_ID := "S9_economy"
const S10_ID := "S10_day_cycle"

const DEFAULT_STARTING_WORKERS := 4
const DEFAULT_HIRE_COST := 80
const DEFAULT_HIRE_COST_GROWTH := 10
const DEFAULT_WAGE_PER_DAY := 5
const DEFAULT_FLOOR := 0

const COST_CATEGORY_HIRE := "hire"
const COST_CATEGORY_WAGES := "wages"

var _world = null

# ---- 可序列化状态 ----
var total_workers: int = DEFAULT_STARTING_WORKERS
var hire_cost_current: int = DEFAULT_HIRE_COST
var hire_cost_growth: int = DEFAULT_HIRE_COST_GROWTH
var wage_per_day: int = DEFAULT_WAGE_PER_DAY
var cashier_count: int = 0
var floor_weights: Dictionary = {DEFAULT_FLOOR: 1}
var wages_settled_total: int = 0
var wage_days_settled: int = 0

# ---- 每 tick 派生（也随 to_dict 保存以便原样还原）----
var _floor_assignments: Dictionary = {}
var _floor_factors: Dictionary = {}

# ---- 事件扫描游标 ----
# EventQueue 只追加、由外部 drain()；这里记录“已扫描到的事件数组引用 + 前缀长度”，
# 这样既不会把仍在队列中的旧 EVT_DAY_SETTLED 重复结算，也能在 drain 后识别新数组。
var _events_ref = null
var _event_cursor: int = 0

func module_id() -> String:
	return MODULE_ID

# ============================================================================
# 生命周期
# ============================================================================

func setup(world) -> void:
	_world = world
	total_workers = DEFAULT_STARTING_WORKERS
	hire_cost_current = DEFAULT_HIRE_COST
	hire_cost_growth = DEFAULT_HIRE_COST_GROWTH
	wage_per_day = DEFAULT_WAGE_PER_DAY
	cashier_count = 0
	floor_weights = {DEFAULT_FLOOR: 1}
	_floor_assignments = {}
	_floor_factors = {}
	wages_settled_total = 0
	wage_days_settled = 0

	var bal: Dictionary = _read_balance()
	if not bal.is_empty():
		total_workers = maxi(0, int(bal.get("starting_workers", DEFAULT_STARTING_WORKERS)))
		hire_cost_current = maxi(0, int(bal.get("hire_cost", DEFAULT_HIRE_COST)))
		hire_cost_growth = maxi(0, int(bal.get("hire_cost_growth", DEFAULT_HIRE_COST_GROWTH)))
		wage_per_day = maxi(0, int(bal.get("worker_wage_per_day", DEFAULT_WAGE_PER_DAY)))
	cashier_count = clampi(cashier_count, 0, total_workers)
	# setup 阶段不查询 S4（其他系统可能尚未 setup），只做本地分配；首 tick 时再算 factor 并推送。
	_recompute_assignments()
	_mark_events_seen()

func step(_tick: int) -> void:
	_poll_events()
	_refresh(true)

func handle_command(type: StringName, payload: Dictionary) -> bool:
	match type:
		Protocol.CMD_HIRE_WORKER:
			return _handle_hire(payload)
		Protocol.CMD_FIRE_WORKER:
			return _handle_fire(payload)
		Protocol.CMD_SET_STAFFING:
			return _handle_set_staffing(payload)
	return false

# ============================================================================
# 查询 API
# ============================================================================

func get_total_workers() -> int:
	return total_workers

func get_cashier_count() -> int:
	return cashier_count

## 可指派为店员的上限（= 工人总数）。
func get_assignable_cashiers() -> int:
	return total_workers

## 下一名工人的招聘费。
func get_hire_cost() -> int:
	return hire_cost_current

## 一次招聘 n 人的总费用（按递增后的招聘费逐人累加）；n < 1 返回 0。
func get_hire_batch_cost(n: int) -> int:
	if n < 1:
		return 0
	return _hire_batch_cost(n)

## 每日工资总额 = total_workers × wage_per_day。
func get_wage_bill() -> int:
	return total_workers * wage_per_day

## 该层速度系数；无需求/未计算时为 1.0。
func get_floor_factor(floor: int) -> float:
	return float(_floor_factors.get(int(floor), 1.0))

## 该层当前分配到的工厂人手数（整数）。
func get_floor_assignment(floor: int) -> int:
	return int(_floor_assignments.get(int(floor), 0))

## 各层权重副本 {floor: int}。
func get_floor_weights() -> Dictionary:
	return floor_weights.duplicate()

## 当前时段工厂可用人手（白班扣除收银员，夜班全员回厂）。
func get_available_factory_workers() -> int:
	return _available_factory_workers()

## 累计已结算的工资金额（用于统计/测试）。
func get_wages_settled_total() -> int:
	return wages_settled_total

## 已结算工资的天数。
func get_wage_days_settled() -> int:
	return wage_days_settled

# ============================================================================
# 存档
# ============================================================================

func to_dict() -> Dictionary:
	return {
		"total_workers": total_workers,
		"hire_cost_current": hire_cost_current,
		"hire_cost_growth": hire_cost_growth,
		"wage_per_day": wage_per_day,
		"cashier_count": cashier_count,
		"floor_weights": floor_weights.duplicate(true),
		"floor_assignments": _floor_assignments.duplicate(true),
		"floor_factors": _floor_factors.duplicate(true),
		"wages_settled_total": wages_settled_total,
		"wage_days_settled": wage_days_settled,
	}

func from_dict(d: Dictionary) -> bool:
	if d == null or not (d is Dictionary):
		return false
	for req in ["total_workers", "hire_cost_current", "cashier_count", "floor_weights"]:
		if not d.has(req):
			return false
	if not _is_num(d["total_workers"]) or not _is_num(d["hire_cost_current"]) or not _is_num(d["cashier_count"]):
		return false
	var new_total: int = int(d["total_workers"])
	var new_hire: int = int(d["hire_cost_current"])
	var new_cashiers: int = int(d["cashier_count"])
	if new_total < 0 or new_hire < 0 or new_cashiers < 0 or new_cashiers > new_total:
		return false
	if not (d["floor_weights"] is Dictionary):
		return false
	var new_weights: Dictionary = {}
	for k in d["floor_weights"].keys():
		var fk = _key_to_floor(k)
		if fk == null:
			return false
		var wv = d["floor_weights"][k]
		if not _is_num(wv) or int(wv) < 0:
			return false
		new_weights[int(fk)] = int(wv)
	if new_weights.is_empty():
		return false

	var new_growth: int = hire_cost_growth
	if d.has("hire_cost_growth"):
		if not _is_num(d["hire_cost_growth"]) or int(d["hire_cost_growth"]) < 0:
			return false
		new_growth = int(d["hire_cost_growth"])
	var new_wage: int = wage_per_day
	if d.has("wage_per_day"):
		if not _is_num(d["wage_per_day"]) or int(d["wage_per_day"]) < 0:
			return false
		new_wage = int(d["wage_per_day"])
	var new_wages_total: int = wages_settled_total
	if d.has("wages_settled_total"):
		if not _is_num(d["wages_settled_total"]) or int(d["wages_settled_total"]) < 0:
			return false
		new_wages_total = int(d["wages_settled_total"])
	var new_days: int = wage_days_settled
	if d.has("wage_days_settled"):
		if not _is_num(d["wage_days_settled"]) or int(d["wage_days_settled"]) < 0:
			return false
		new_days = int(d["wage_days_settled"])

	var has_assignments: bool = d.has("floor_assignments")
	var new_assignments: Dictionary = {}
	if has_assignments:
		if not (d["floor_assignments"] is Dictionary):
			return false
		for k in d["floor_assignments"].keys():
			var fk2 = _key_to_floor(k)
			if fk2 == null:
				return false
			var av = d["floor_assignments"][k]
			if not _is_num(av) or int(av) < 0:
				return false
			new_assignments[int(fk2)] = int(av)

	var new_factors: Dictionary = {}
	if d.has("floor_factors"):
		if not (d["floor_factors"] is Dictionary):
			return false
		for k in d["floor_factors"].keys():
			var fk3 = _key_to_floor(k)
			if fk3 == null:
				return false
			var fv = d["floor_factors"][k]
			if not _is_num(fv):
				return false
			new_factors[int(fk3)] = clampf(float(fv), 0.0, 1.0)

	# ---- 全部校验通过，一次性写入，避免半截状态 ----
	total_workers = new_total
	hire_cost_current = new_hire
	hire_cost_growth = new_growth
	wage_per_day = new_wage
	cashier_count = new_cashiers
	floor_weights = new_weights
	if has_assignments:
		_floor_assignments = new_assignments
	else:
		_recompute_assignments()
	_floor_factors = new_factors
	wages_settled_total = new_wages_total
	wage_days_settled = new_days
	_mark_events_seen()
	return true

# ============================================================================
# 命令
# ============================================================================

func _handle_hire(payload: Dictionary) -> bool:
	var n: int = _as_int(payload.get("n", 1), 1)
	if n < 1:
		return false
	var cost: int = _hire_batch_cost(n)
	var econ = _get_system(S9_ID)
	if econ != null and econ.has_method("spend"):
		var paid = econ.spend(cost)
		if not bool(paid):
			_emit_rejected(Protocol.CMD_HIRE_WORKER, "no_cash", payload)
			return true
	if econ != null and econ.has_method("record_cost") and cost > 0:
		econ.record_cost(COST_CATEGORY_HIRE, cost)
	total_workers += n
	hire_cost_current += hire_cost_growth * n
	_refresh(true)
	return true

func _handle_fire(payload: Dictionary) -> bool:
	var n: int = _as_int(payload.get("n", 1), 1)
	if n < 1:
		return false
	# 解雇不退款、不降低招聘费。
	total_workers = maxi(0, total_workers - n)
	if cashier_count > total_workers:
		cashier_count = total_workers
	_refresh(true)
	return true

func _handle_set_staffing(payload: Dictionary) -> bool:
	var has_cashiers: bool = payload.has("cashiers")
	var has_floor: bool = payload.has("floor")
	var has_weight: bool = payload.has("weight")
	if not has_cashiers and not has_floor and not has_weight:
		return false
	if has_floor != has_weight:
		return false

	var new_cashiers: int = cashier_count
	if has_cashiers:
		var cv = payload["cashiers"]
		if not _is_num(cv):
			return false
		new_cashiers = clampi(_as_int(cv, cashier_count), 0, total_workers)

	var floor_key: int = 0
	var new_weight: int = 0
	if has_floor:
		var fv = payload["floor"]
		var wv = payload["weight"]
		if not _is_num(fv) or not _is_num(wv):
			return false
		floor_key = _as_int(fv, -1)
		new_weight = _as_int(wv, -1)
		if floor_key < 0 or new_weight < 0:
			return false

	# 全部校验通过后一次性应用
	if has_cashiers:
		cashier_count = new_cashiers
	if has_floor:
		floor_weights[floor_key] = new_weight
	_refresh(true)
	return true

# ============================================================================
# 每 tick 计算
# ============================================================================

func _refresh(push: bool) -> void:
	_recompute_assignments()
	_floor_factors.clear()
	for k in _floor_assignments.keys():
		var f: int = int(k)
		var demand: int = _get_floor_demand(f)
		var factor: float = 1.0
		if demand > 0:
			# 没有设备的楼层（demand <= 0）系数为 1；否则 clamp(assigned / demand, 0, 1)。
			factor = clampf(float(_floor_assignments[k]) / float(demand), 0.0, 1.0)
		_floor_factors[f] = factor
		if push:
			_push_floor_factor(f, factor)

func _recompute_assignments() -> void:
	_floor_assignments.clear()
	var weights: Dictionary = {}
	var positive_floors: Array = []
	var total_weight: int = 0
	for k in floor_weights.keys():
		var f: int = int(k)
		var w: int = maxi(0, int(floor_weights[k]))
		weights[f] = w
		_floor_assignments[f] = 0
		if w > 0:
			positive_floors.append(f)
			total_weight += w
	positive_floors.sort()
	var available: int = _available_factory_workers()
	if total_weight <= 0 or available <= 0 or positive_floors.is_empty():
		return
	# 最大余数法：先按比例取整，剩余名额按小数余数从大到小分配；
	# 余数并列时权重大的优先，权重也相同则楼层号小者优先。
	var remainders: Array = []
	var assigned: int = 0
	for f in positive_floors:
		var exact: float = float(available) * float(int(weights[f])) / float(total_weight)
		var base: int = int(floor(exact))
		_floor_assignments[f] = base
		assigned += base
		remainders.append([exact - float(base), int(weights[f]), int(f)])
	var left: int = available - assigned
	remainders.sort_custom(func(a, b):
		var ra: float = float(a[0])
		var rb: float = float(b[0])
		if absf(ra - rb) > 1e-9:
			return ra > rb
		if int(a[1]) != int(b[1]):
			return int(a[1]) > int(b[1])
		return int(a[2]) < int(b[2]))
	var idx: int = 0
	while left > 0 and not remainders.is_empty():
		var target: int = int(remainders[idx % remainders.size()][2])
		_floor_assignments[target] = int(_floor_assignments[target]) + 1
		left -= 1
		idx += 1

func _available_factory_workers() -> int:
	if _get_phase() == Protocol.PHASE_DAY:
		# 白班：收银员在收银台，工厂可用 = 总人数 - 店员数。
		return maxi(0, total_workers - cashier_count)
	# 夜班：收银停业，店员全部回厂。
	return maxi(0, total_workers)

func _hire_batch_cost(n: int) -> int:
	# 逐人累加：current + (current + g) + ... + (current + (n-1)g)
	return n * hire_cost_current + hire_cost_growth * (n * (n - 1) / 2)

# ============================================================================
# 事件：日终工资结算
# ============================================================================

func _mark_events_seen() -> void:
	_events_ref = null
	_event_cursor = 0
	if _world == null:
		return
	var q = _world.get("events")
	if q == null:
		return
	var items = q.get("_items")
	if items is Array:
		_events_ref = items
		_event_cursor = items.size()

func _poll_events() -> void:
	if _world == null:
		return
	var q = _world.get("events")
	if q == null:
		return
	var items = q.get("_items")
	if not (items is Array):
		return
	if not is_same(items, _events_ref):
		# drain() 后事件队列换成新数组：从头扫描新事件。
		_events_ref = items
		_event_cursor = 0
	elif _event_cursor > items.size():
		_event_cursor = 0
	while _event_cursor < items.size():
		var ev = items[_event_cursor]
		_event_cursor += 1
		if ev is Dictionary and ev.get("type", null) == Protocol.EVT_DAY_SETTLED:
			_on_day_settled(ev.get("payload", {}))

func _on_day_settled(_payload: Dictionary) -> void:
	var bill: int = get_wage_bill()
	if bill <= 0:
		return
	wages_settled_total += bill
	wage_days_settled += 1
	var econ = _get_system(S9_ID)
	if econ == null:
		return
	if econ.has_method("record_cost"):
		econ.record_cost(COST_CATEGORY_WAGES, bill)
	if econ.has_method("spend"):
		var paid = econ.spend(bill)
		if not bool(paid):
			# 工资允许透支：若 S9 的 spend 支持 force 参数（工资专用），强制扣为负余额；
			# 否则不强扣，留给 S9 自行处理（record_cost 已记入）。
			_try_force_spend(econ, bill)

func _try_force_spend(econ, amount: int) -> bool:
	if econ == null or not econ.has_method("spend"):
		return false
	for m in econ.get_method_list():
		if String(m.get("name", "")) == "spend":
			var margs = m.get("args", [])
			if margs is Array and margs.size() >= 2:
				return bool(econ.spend(amount, true))
			return false
	return false

# ============================================================================
# 内部工具：依赖获取与数据读取
# ============================================================================

func _get_system(id: String):
	if _world == null:
		return null
	if _world.has_method("get_system"):
		return _world.get_system(id)
	return null

func _read_balance() -> Dictionary:
	if _world == null:
		return {}
	var data = _world.get("data")
	if data == null or not data.has_method("get_balance"):
		return {}
	var bal = data.get_balance()
	if bal is Dictionary:
		return bal
	return {}

func _get_phase() -> int:
	var s10 = _get_system(S10_ID)
	if s10 != null and s10.has_method("get_phase"):
		var p = s10.get_phase()
		if _is_num(p):
			return int(p)
	# S10 缺失时默认夜班。
	return Protocol.PHASE_NIGHT

func _get_floor_demand(floor_idx: int) -> int:
	var s4 = _get_system(S4_ID)
	if s4 != null and s4.has_method("get_floor_demand"):
		var d = s4.get_floor_demand(floor_idx)
		if _is_num(d):
			return maxi(0, int(d))
	return 0

func _push_floor_factor(floor_idx: int, factor: float) -> void:
	var s4 = _get_system(S4_ID)
	if s4 != null and s4.has_method("set_floor_speed_factor"):
		s4.set_floor_speed_factor(floor_idx, factor)

func _emit_rejected(type: StringName, reason: String, payload: Dictionary) -> void:
	if _world == null:
		return
	var q = _world.get("events")
	if q != null and q.has_method("emit"):
		q.emit(Protocol.EVT_COMMAND_REJECTED, {"type": type, "reason": reason, "payload": payload})

func _is_num(v) -> bool:
	return v is int or v is float

func _as_int(v, fallback: int) -> int:
	if v is int:
		return int(v)
	if v is float:
		return int(round(float(v)))
	return fallback

func _key_to_floor(k):
	if k is int:
		return int(k)
	if k is float and float(k) == float(int(k)):
		return int(k)
	if k is String and String(k).is_valid_int():
		return int(String(k))
	return null
