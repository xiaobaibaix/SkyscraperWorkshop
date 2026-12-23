extends "res://src/tests/test_base.gd"
## S6 Workforce 测试：初始值、招聘/解雇、白班/夜班人手、楼层权重与 factor、日结工资（含透支）、
## 命令校验、存档往返、依赖缺失防护、与 S10 日终事件的集成。

const Protocol = preload("res://src/core/protocol.gd")
const CommandQueue = preload("res://src/core/command_queue.gd")
const EventQueue = preload("res://src/core/event_queue.gd")
const DataRegistry = preload("res://src/core/data_registry.gd")
const WorkforceSystem = preload("res://src/sim/workforce/workforce_system.gd")

## 运行时加载 SimWorld（而非 preload），避免其他并行模块的脚本临时编译失败牵连本模块测试。
func _load_sim_world_script():
	var s = load("res://src/sim/world.gd")
	if s == null or not (s is GDScript) or not s.can_instantiate():
		return null
	return s

const DEFAULT_FLOOR := 0

# ---------------------------------------------------------------------------
# 桩与假世界
# ---------------------------------------------------------------------------

class _FakeData:
	var bal: Dictionary
	func _init(p_bal: Dictionary) -> void:
		bal = p_bal
	func get_balance() -> Dictionary:
		return bal

class _FakeWorld:
	var data
	var events
	var commands
	var tick: int = 0
	var systems: Dictionary = {}
	func _init(balance: Dictionary) -> void:
		data = _FakeData.new(balance)
		events = EventQueue.new()
		commands = CommandQueue.new()
	func get_system(id: String):
		return systems.get(id, null)
	func queue_command(type: StringName, payload: Dictionary = {}) -> void:
		commands.push(type, payload)

class _StubS9:
	var cash: int = 150
	var costs: Array = []
	var spend_calls: Array = []
	var force_calls: Array = []
	var force_enabled: bool = true
	func record_cost(category: String, amount: int) -> void:
		costs.append({"category": category, "amount": amount})
	func spend(amount: int, force: bool = false) -> bool:
		var f: bool = force and force_enabled
		if not f and cash < amount:
			return false
		cash -= amount
		if f:
			force_calls.append(amount)
		spend_calls.append(amount)
		return true

class _StubS9NoForce:
	var cash: int = 150
	var costs: Array = []
	var spend_calls: int = 0
	func record_cost(category: String, amount: int) -> void:
		costs.append({"category": category, "amount": amount})
	func spend(amount: int) -> bool:
		spend_calls += 1
		if cash < amount:
			return false
		cash -= amount
		return true

class _StubS4:
	var demand: Dictionary = {}
	var factors: Dictionary = {}
	var set_calls: int = 0
	var calls: Array = []
	func get_floor_demand(floor: int) -> int:
		return int(demand.get(floor, 0))
	func set_floor_speed_factor(floor: int, factor: float) -> void:
		factors[floor] = factor
		calls.append([floor, factor])
		set_calls += 1

class _StubS10:
	var phase: int = 0 # Protocol.PHASE_NIGHT
	func get_phase() -> int:
		return phase

class _EmptySystem:
	pass

class _S9CycleStub:
	extends "res://src/sim/system_base.gd"
	## 供真实 S10 调用 finalize_day 的 S9 桩：发出 EVT_DAY_SETTLED 并记账。
	var world_ref = null
	var cash: int = 150
	var costs: Array = []
	var finalized_days: Array = []
	func module_id() -> String:
		return "S9_economy"
	func setup(world) -> void:
		world_ref = world
	func finalize_day(day: int) -> Dictionary:
		finalized_days.append(day)
		if world_ref != null:
			world_ref.events.emit(&"day_settled", {"report": {"day": day}})
		return {"day": day}
	func record_cost(category: String, amount: int) -> void:
		costs.append({"category": category, "amount": amount})
	func spend(amount: int, force: bool = false) -> bool:
		if not force and cash < amount:
			return false
		cash -= amount
		return true

# ---------------------------------------------------------------------------
# 辅助
# ---------------------------------------------------------------------------

func _balance() -> Dictionary:
	var reg = DataRegistry.new()
	reg.load_all("res://src/data")
	return reg.get_balance().duplicate(true)

func _make(opts: Dictionary = {}) -> Dictionary:
	var w = _FakeWorld.new(opts.get("balance", _balance()))
	for id in ["S10_day_cycle", "S4_production", "S9_economy"]:
		if opts.has(id):
			w.systems[id] = opts[id]
	var s6 = WorkforceSystem.new()
	s6.setup(w)
	w.systems["S6_workforce"] = s6
	return {"world": w, "s6": s6}

## 模拟 SimWorld.step：先派发命令，再调用 s6.step(约当前 tick)，可选 drain 事件。
func _tick(env: Dictionary, drain: bool = true) -> Array:
	var w = env["world"]
	var s6 = env["s6"]
	var pending: Array[Dictionary] = w.commands.drain()
	for cmd in pending:
		if not s6.handle_command(cmd["type"], cmd["payload"]):
			w.events.emit(&"command_rejected", {"type": cmd["type"], "reason": "unhandled_command", "payload": cmd["payload"]})
	s6.step(w.tick)
	w.tick += 1
	if drain:
		return w.events.drain()
	return []

func _has_event(events: Array, type: StringName) -> bool:
	for e in events:
		if e is Dictionary and e.get("type", null) == type:
			return true
	return false

func _approx(a: float, b: float) -> bool:
	return absf(a - b) < 1e-6

func _costs_of(stub, category: String) -> Array:
	var out: Array = []
	for c in stub.costs:
		if String(c.get("category", "")) == category:
			out.append(int(c.get("amount", 0)))
	return out

# ---------------------------------------------------------------------------
# 测试
# ---------------------------------------------------------------------------

func test_initial_state() -> void:
	var env = _make()
	var s6 = env["s6"]
	eq(s6.module_id(), "S6_workforce")
	eq(s6.get_total_workers(), 4)
	eq(s6.get_cashier_count(), 0)
	eq(s6.get_assignable_cashiers(), 4)
	eq(s6.get_hire_cost(), 80)
	eq(s6.get_wage_bill(), 20)
	eq(s6.get_floor_factor(DEFAULT_FLOOR), 1.0)
	eq(s6.get_floor_assignment(DEFAULT_FLOOR), 4)
	eq(s6.floor_weights.size(), 1, "default single floor weight")
	eq(int(s6.floor_weights.get(DEFAULT_FLOOR, 0)), 1)
	eq(s6.get_floor_factor(42), 1.0, "unknown floor factor defaults to 1")
	eq(s6.get_floor_assignment(42), 0, "unknown floor assignment is 0")

func test_world_registration_and_step() -> void:
	var sim_world = _load_sim_world_script()
	if sim_world == null:
		return # 其他模块脚本暂时无法编译：跳过真实世界冒烟测试
	var w = sim_world.new(1)
	if not w.setup("res://src/data"):
		return
	var s6 = w.get_system("S6_workforce")
	ok(s6 != null, "S6 registered")
	if s6 == null:
		return
	eq(s6.get_total_workers(), 4)
	eq(s6.get_hire_cost(), 80)
	eq(s6.get_wage_bill(), 20)
	w.step()
	eq(s6.get_floor_assignment(DEFAULT_FLOOR), 4)

func test_hire_cost_growth_and_charge() -> void:
	var s9 = _StubS9.new()
	s9.cash = 500
	var env = _make({"S9_economy": s9})
	var s6 = env["s6"]
	var w = env["world"]

	# 默认招 1 人：80
	w.queue_command(Protocol.CMD_HIRE_WORKER, {})
	_tick(env)
	eq(s6.get_total_workers(), 5)
	eq(s6.get_hire_cost(), 90)
	eq(s9.cash, 420)
	eq(s9.spend_calls.size(), 1)
	eq(int(s9.spend_calls[0]), 80)
	eq(s9.costs.size(), 1)
	eq(String(s9.costs[0]["category"]), "hire")
	eq(int(s9.costs[0]["amount"]), 80)

	# 一次招 2 人：90 + 100 = 190
	eq(s6.get_hire_batch_cost(2), 190)
	w.queue_command(Protocol.CMD_HIRE_WORKER, {"n": 2})
	_tick(env)
	eq(s6.get_total_workers(), 7)
	eq(s6.get_hire_cost(), 110)
	eq(s9.cash, 230)
	eq(s9.costs.size(), 2)
	eq(int(s9.costs[1]["amount"]), 190)
	eq(s6.get_wage_bill(), 35)

func test_hire_insufficient_cash_rejected() -> void:
	var s9 = _StubS9.new()
	s9.cash = 50
	var env = _make({"S9_economy": s9})
	var s6 = env["s6"]
	var w = env["world"]
	w.queue_command(Protocol.CMD_HIRE_WORKER, {})
	var evs = _tick(env)
	eq(s6.get_total_workers(), 4, "no worker added")
	eq(s6.get_hire_cost(), 80, "hire cost unchanged")
	eq(s9.cash, 50, "cash unchanged")
	eq(s9.spend_calls.size(), 0)
	eq(s9.costs.size(), 0)
	ok(_has_event(evs, Protocol.EVT_COMMAND_REJECTED), "should emit CommandRejected")
	var reason := ""
	for e in evs:
		if e["type"] == Protocol.EVT_COMMAND_REJECTED:
			reason = String(e["payload"].get("reason", ""))
	eq(reason, "no_cash")

	# 批量招聘付不起同样整单拒绝
	w.queue_command(Protocol.CMD_HIRE_WORKER, {"n": 2})
	_tick(env)
	eq(s6.get_total_workers(), 4)
	eq(s6.get_hire_cost(), 80)

	# 无 S9 时安全跳过支付：仍可招聘，费用照常递增
	var env2 = _make()
	env2["world"].queue_command(Protocol.CMD_HIRE_WORKER, {"n": 3})
	_tick(env2)
	eq(env2["s6"].get_total_workers(), 7)
	eq(env2["s6"].get_hire_cost(), 110)

	# 非法 n 不处理
	not_ok(s6.handle_command(Protocol.CMD_HIRE_WORKER, {"n": 0}), "n=0 rejected")
	not_ok(s6.handle_command(Protocol.CMD_HIRE_WORKER, {"n": -2}), "negative n rejected")

func test_fire_no_refund() -> void:
	var s9 = _StubS9.new()
	s9.cash = 500
	var env = _make({"S9_economy": s9})
	var s6 = env["s6"]
	var w = env["world"]
	w.queue_command(Protocol.CMD_HIRE_WORKER, {})
	_tick(env)
	eq(s6.get_total_workers(), 5)
	eq(s6.get_hire_cost(), 90)
	eq(s9.cash, 420)
	var cost_count: int = s9.costs.size()

	# 解雇 1 人：人数 -1，不退招聘费，不降当前招聘费
	w.queue_command(Protocol.CMD_FIRE_WORKER, {})
	_tick(env)
	eq(s6.get_total_workers(), 4)
	eq(s6.get_hire_cost(), 90, "hire cost does not drop on fire")
	eq(s9.cash, 420, "no refund")
	eq(s9.costs.size(), cost_count, "no cost record on fire")

	# 解雇超过总人数：截到 0，不报错
	w.queue_command(Protocol.CMD_FIRE_WORKER, {"n": 10})
	_tick(env)
	eq(s6.get_total_workers(), 0)
	eq(s6.get_wage_bill(), 0)
	eq(s6.get_assignable_cashiers(), 0)
	eq(s6.get_hire_cost(), 90)
	not_ok(s6.handle_command(Protocol.CMD_FIRE_WORKER, {"n": 0}), "n=0 rejected")

func test_day_night_factory_workers() -> void:
	var s10 = _StubS10.new() # NIGHT
	var s4 = _StubS4.new()
	var env = _make({"S10_day_cycle": s10, "S4_production": s4})
	var s6 = env["s6"]
	var w = env["world"]
	w.queue_command(Protocol.CMD_SET_STAFFING, {"cashiers": 1})
	_tick(env)
	eq(s6.get_cashier_count(), 1)
	eq(s6.get_assignable_cashiers(), 4)
	# 夜班：店员回厂，全员 4 人可进厂
	eq(s6.get_floor_assignment(DEFAULT_FLOOR), 4)

	# 白班：收银 1 人，工厂可用 3 人
	s10.phase = Protocol.PHASE_DAY
	_tick(env)
	eq(s6.get_floor_assignment(DEFAULT_FLOOR), 3)
	eq(s6.get_available_factory_workers(), 3)

	# 收银员超过总人数 → 限制为总人数；白班工厂 0 人；无需求楼层系数仍为 1
	w.queue_command(Protocol.CMD_SET_STAFFING, {"cashiers": 99})
	_tick(env)
	eq(s6.get_cashier_count(), 4)
	eq(s6.get_floor_assignment(DEFAULT_FLOOR), 0)
	eq(s6.get_floor_factor(DEFAULT_FLOOR), 1.0)

	# 回到夜班：全部回厂
	s10.phase = Protocol.PHASE_NIGHT
	_tick(env)
	eq(s6.get_floor_assignment(DEFAULT_FLOOR), 4)

	# S10 缺失时默认按 NIGHT 处理
	var env2 = _make()
	env2["world"].queue_command(Protocol.CMD_SET_STAFFING, {"cashiers": 2})
	_tick(env2)
	eq(env2["s6"].get_cashier_count(), 2)
	eq(env2["s6"].get_floor_assignment(DEFAULT_FLOOR), 4)

	# 解雇后 cashier_count 自动收敛到总人数
	var env3 = _make({"S10_day_cycle": s10})
	s10.phase = Protocol.PHASE_NIGHT
	env3["world"].queue_command(Protocol.CMD_SET_STAFFING, {"cashiers": 4})
	_tick(env3)
	env3["world"].queue_command(Protocol.CMD_FIRE_WORKER, {"n": 2})
	_tick(env3)
	eq(env3["s6"].get_total_workers(), 2)
	eq(env3["s6"].get_cashier_count(), 2)
	s10.phase = Protocol.PHASE_DAY
	_tick(env3)
	eq(env3["s6"].get_floor_assignment(DEFAULT_FLOOR), 0)

func test_floor_weights_and_factors() -> void:
	var s10 = _StubS10.new()
	var s4 = _StubS4.new()
	var env = _make({"S10_day_cycle": s10, "S4_production": s4})
	var s6 = env["s6"]
	var w = env["world"]
	# 再给 floor 1 权重 1：4 人平分 → 2 / 2
	w.queue_command(Protocol.CMD_SET_STAFFING, {"floor": 1, "weight": 1})
	_tick(env)
	eq(s6.get_floor_assignment(0), 2)
	eq(s6.get_floor_assignment(1), 2)

	# 不足 1：floor0 需求 4，得 2 → 0.5
	# 恰好 1：floor1 需求 2，得 2 → 1.0
	s4.demand[0] = 4
	s4.demand[1] = 2
	_tick(env)
	ok(_approx(s6.get_floor_factor(0), 0.5), "floor0 factor expected 0.5 got %s" % str(s6.get_floor_factor(0)))
	ok(_approx(s6.get_floor_factor(1), 1.0), "floor1 factor expected 1.0 got %s" % str(s6.get_floor_factor(1)))
	ok(_approx(float(s4.factors.get(0, -1.0)), 0.5), "S4 received floor0 0.5")
	ok(_approx(float(s4.factors.get(1, -1.0)), 1.0), "S4 received floor1 1.0")
	var before_push: int = s4.set_calls
	_tick(env)
	eq(s4.set_calls - before_push, 2, "each step pushes once per floor (2 floors)")

	# 超员截断为 1：floor1 需求 1，得 2 → clamp(2/1)=1.0；无需求楼层系数 1
	s4.demand[1] = 1
	w.queue_command(Protocol.CMD_SET_STAFFING, {"floor": 2, "weight": 0})
	_tick(env)
	ok(_approx(s6.get_floor_factor(1), 1.0), "overstaff clamped to 1.0")
	ok(_approx(s6.get_floor_factor(2), 1.0), "no demand -> 1.0")
	eq(s6.get_floor_assignment(2), 0, "zero weight gets no workers")
	before_push = s4.set_calls
	_tick(env)
	eq(s4.set_calls - before_push, 3, "each step pushes once per weighted floor (3 floors)")
	ok(_approx(float(s4.factors.get(2, -1.0)), 1.0), "S4 received floor2 1.0")

	# demand == 0 的楼层系数 1（无设备）
	s4.demand[0] = 0
	_tick(env)
	ok(_approx(s6.get_floor_factor(0), 1.0), "zero demand -> 1.0 even when staffed")

	# 白班扣收银后重新分配并缩放
	s10.phase = Protocol.PHASE_DAY
	s4.demand[0] = 4
	w.queue_command(Protocol.CMD_SET_STAFFING, {"cashiers": 2})
	_tick(env)
	eq(s6.get_floor_assignment(0), 1, "available 2 split 1/1")
	eq(s6.get_floor_assignment(1), 1)
	ok(_approx(s6.get_floor_factor(0), 0.25), "1/4=0.25")
	ok(_approx(s6.get_floor_factor(1), 1.0), "overstaff clamp")

func test_distribution_remainder() -> void:
	var s4 = _StubS4.new()
	var env = _make({"S4_production": s4})
	var s6 = env["s6"]
	var w = env["world"]
	# 权重 1:1，4 人 → 2/2
	w.queue_command(Protocol.CMD_SET_STAFFING, {"floor": 1, "weight": 1})
	_tick(env)
	eq(s6.get_floor_assignment(0), 2)
	eq(s6.get_floor_assignment(1), 2)
	# 3 人 → 最大余数并列，给楼层号小者 → 2/1
	w.queue_command(Protocol.CMD_FIRE_WORKER, {"n": 1})
	_tick(env)
	eq(s6.get_floor_assignment(0), 2)
	eq(s6.get_floor_assignment(1), 1)
	# 3 人，权重 1:3 → 0.75 / 2.25 → base 0/2，余 1 给余数大的 floor0 → 1/2
	w.queue_command(Protocol.CMD_SET_STAFFING, {"floor": 0, "weight": 1})
	w.queue_command(Protocol.CMD_SET_STAFFING, {"floor": 1, "weight": 3})
	_tick(env)
	eq(s6.get_floor_assignment(0), 1)
	eq(s6.get_floor_assignment(1), 2)
	# 2 人，权重 1:3 → 0.5 / 1.5 → base 0/1，余数并列时权重大的 floor1 优先 → 0/2
	w.queue_command(Protocol.CMD_FIRE_WORKER, {"n": 1})
	_tick(env)
	eq(s6.get_floor_assignment(0), 0)
	eq(s6.get_floor_assignment(1), 2)
	# 4 人，权重 1:3 → 恰好 1 / 3
	w.queue_command(Protocol.CMD_HIRE_WORKER, {"n": 2})
	_tick(env)
	eq(s6.get_floor_assignment(0), 1)
	eq(s6.get_floor_assignment(1), 3)
	# 权重全为 0：无人分配，不崩溃
	w.queue_command(Protocol.CMD_SET_STAFFING, {"floor": 0, "weight": 0})
	w.queue_command(Protocol.CMD_SET_STAFFING, {"floor": 1, "weight": 0})
	_tick(env)
	eq(s6.get_floor_assignment(0), 0)
	eq(s6.get_floor_assignment(1), 0)

func test_set_staffing_commands() -> void:
	var env = _make()
	var s6 = env["s6"]
	ok(s6.handle_command(Protocol.CMD_SET_STAFFING, {"cashiers": 2}), "cashiers only")
	eq(s6.get_cashier_count(), 2)
	ok(s6.handle_command(Protocol.CMD_SET_STAFFING, {"floor": 2, "weight": 4}), "floor+weight")
	eq(int(s6.floor_weights.get(2, -1)), 4)
	ok(s6.handle_command(Protocol.CMD_SET_STAFFING, {"cashiers": 1, "floor": 2, "weight": 1}), "both fields")
	eq(s6.get_cashier_count(), 1)
	eq(int(s6.floor_weights.get(2, -1)), 1)
	not_ok(s6.handle_command(Protocol.CMD_SET_STAFFING, {"floor": 2, "weight": -1}), "negative weight rejected")
	not_ok(s6.handle_command(Protocol.CMD_SET_STAFFING, {"floor": 2}), "missing weight rejected")
	not_ok(s6.handle_command(Protocol.CMD_SET_STAFFING, {"weight": 2}), "missing floor rejected")
	not_ok(s6.handle_command(Protocol.CMD_SET_STAFFING, {}), "empty payload rejected")
	not_ok(s6.handle_command(Protocol.CMD_SET_STAFFING, {"cashiers": "x"}), "bad cashiers type rejected")
	not_ok(s6.handle_command(&"unknown_cmd", {}), "unknown command not handled")
	eq(s6.get_cashier_count(), 1, "failed commands leave state unchanged")
	eq(s6.floor_weights.size(), 2, "only floor 0 and floor 2 present")
	ok(s6.handle_command(Protocol.CMD_SET_STAFFING, {"cashiers": -5}), "negative cashiers clamped")
	eq(s6.get_cashier_count(), 0)

func test_daily_wage_settlement() -> void:
	var s9 = _StubS9.new() # cash 150
	var env = _make({"S9_economy": s9})
	var s6 = env["s6"]
	var w = env["world"]
	eq(s6.get_wage_bill(), 20)

	# 仅 phase_changed 不结算工资
	w.events.emit(Protocol.EVT_PHASE_CHANGED, {"day": 2, "phase": Protocol.PHASE_NIGHT, "prev_phase": Protocol.PHASE_DAY})
	_tick(env, false)
	eq(s9.costs.size(), 0)
	eq(s9.cash, 150)
	eq(s6.get_wage_days_settled(), 0)

	# EVT_DAY_SETTLED：未 drain 时连续 step 也只结算一次
	w.events.emit(Protocol.EVT_DAY_SETTLED, {"report": {"day": 1}})
	_tick(env, false)
	_tick(env, false)
	eq(s9.costs.size(), 1, "settled exactly once")
	eq(String(s9.costs[0]["category"]), "wages")
	eq(int(s9.costs[0]["amount"]), 20)
	eq(s9.cash, 130)
	eq(s6.get_wage_days_settled(), 1)
	eq(s6.get_wages_settled_total(), 20)

	# drain 之后空队列不结算；新一天的新事件再次结算
	w.events.drain()
	_tick(env, false)
	eq(s9.costs.size(), 1)

	# 招 1 人后再日终：5 人 × 5 = 25
	w.queue_command(Protocol.CMD_HIRE_WORKER, {})
	w.events.emit(Protocol.EVT_DAY_SETTLED, {"report": {"day": 2}})
	_tick(env)
	eq(s6.get_total_workers(), 5)
	eq(_costs_of(s9, "wages"), [20, 25], "wage cost entries")
	eq(_costs_of(s9, "hire"), [80], "hire fee recorded separately")
	eq(s9.cash, 130 - 80 - 25)
	eq(s6.get_wage_days_settled(), 2)
	eq(s6.get_wages_settled_total(), 45)

	# 无 S9：仍记录天数/总额，不崩溃
	var env2 = _make()
	env2["world"].events.emit(Protocol.EVT_DAY_SETTLED, {"report": {}})
	_tick(env2)
	eq(env2["s6"].get_wages_settled_total(), 20)
	eq(env2["s6"].get_wage_days_settled(), 1)
	eq(env2["s6"].get_total_workers(), 4)

func test_wage_overdraft_and_no_force_stub() -> void:
	# 现金 5 < 工资 20：仍记账并允许透支（force）
	var s9 = _StubS9.new()
	s9.cash = 5
	var env = _make({"S9_economy": s9})
	env["world"].events.emit(Protocol.EVT_DAY_SETTLED, {})
	_tick(env)
	eq(s9.costs.size(), 1)
	eq(String(s9.costs[0]["category"]), "wages")
	eq(int(s9.costs[0]["amount"]), 20)
	eq(s9.cash, -15, "wages may overdraw")
	eq(s9.force_calls.size(), 1)

	# 只有单参数 spend 的 S9：记账后 spend 失败不崩溃、不强扣
	var s9b = _StubS9NoForce.new()
	s9b.cash = 5
	var env2 = _make({"S9_economy": s9b})
	env2["world"].events.emit(Protocol.EVT_DAY_SETTLED, {})
	_tick(env2)
	eq(s9b.costs.size(), 1)
	eq(int(s9b.costs[0]["amount"]), 20)
	eq(s9b.spend_calls, 1)
	eq(s9b.cash, 5)
	eq(env2["s6"].get_wages_settled_total(), 20)

func test_missing_dependencies_safe() -> void:
	var env = _make() # 无 S4 / S9 / S10
	var s6 = env["s6"]
	var w = env["world"]
	s6.step(0)
	s6.step(1)
	eq(s6.get_total_workers(), 4)
	eq(s6.get_floor_assignment(DEFAULT_FLOOR), 4)
	ok(_approx(s6.get_floor_factor(DEFAULT_FLOOR), 1.0))
	ok(_approx(s6.get_floor_factor(99), 1.0))
	eq(s6.get_floor_assignment(99), 0)
	# 依赖对象缺方法时安全跳过
	var bad = _EmptySystem.new()
	var env2 = _make({"S4_production": bad, "S10_day_cycle": bad, "S9_economy": bad})
	var s6b = env2["s6"]
	s6b.step(0)
	ok(_approx(s6b.get_floor_factor(DEFAULT_FLOOR), 1.0))
	env2["world"].queue_command(Protocol.CMD_HIRE_WORKER, {})
	env2["world"].events.emit(Protocol.EVT_DAY_SETTLED, {})
	_tick(env2)
	eq(s6b.get_total_workers(), 5)
	eq(s6b.get_wages_settled_total(), 25)

func test_save_roundtrip() -> void:
	var s10 = _StubS10.new()
	var s4 = _StubS4.new()
	var s9 = _StubS9.new()
	s9.cash = 1000
	var env = _make({"S10_day_cycle": s10, "S4_production": s4, "S9_economy": s9})
	var s6 = env["s6"]
	var w = env["world"]
	w.queue_command(Protocol.CMD_HIRE_WORKER, {"n": 2}) # 4→6, hire 80→100, cash 1000-170=830
	w.queue_command(Protocol.CMD_FIRE_WORKER, {"n": 1}) # 6→5
	w.queue_command(Protocol.CMD_SET_STAFFING, {"cashiers": 2, "floor": 1, "weight": 1})
	s4.demand[0] = 4
	s4.demand[1] = 3
	s10.phase = Protocol.PHASE_DAY
	_tick(env)
	w.events.emit(Protocol.EVT_DAY_SETTLED, {})
	_tick(env)
	eq(s6.get_total_workers(), 5)
	eq(s6.get_cashier_count(), 2)
	eq(s6.get_floor_assignment(0), 2)
	eq(s6.get_floor_assignment(1), 1)
	eq(s6.get_wages_settled_total(), 25)
	var snap: Dictionary = s6.to_dict()

	var env2 = _make({"S10_day_cycle": _StubS10.new(), "S4_production": _StubS4.new()})
	var s6b = env2["s6"]
	ok(s6b.from_dict(snap), "from_dict ok")
	eq(str(s6b.to_dict()), str(snap), "roundtrip dict equal")
	eq(s6b.get_total_workers(), 5)
	eq(s6b.get_hire_cost(), 100)
	eq(s6b.get_cashier_count(), 2)
	eq(s6b.get_wage_bill(), 25)
	eq(s6b.get_floor_assignment(0), 2)
	eq(s6b.get_floor_assignment(1), 1)
	ok(_approx(s6b.get_floor_factor(0), 0.5))
	ok(_approx(s6b.get_floor_factor(1), 1.0 / 3.0))
	eq(s6b.get_wages_settled_total(), 25)
	eq(s6b.get_wage_days_settled(), 1)

	# 无效字典拒绝且不留下半截状态
	var before: String = str(s6b.to_dict())
	not_ok(s6b.from_dict({}), "empty dict rejects")
	not_ok(s6b.from_dict({"total_workers": 3}), "missing fields rejects")
	not_ok(s6b.from_dict({"total_workers": -1, "hire_cost_current": 80, "cashier_count": 0, "floor_weights": {0: 1}}), "negative total rejects")
	not_ok(s6b.from_dict({"total_workers": 2, "hire_cost_current": 80, "cashier_count": 3, "floor_weights": {0: 1}}), "cashiers > total rejects")
	not_ok(s6b.from_dict({"total_workers": 4, "hire_cost_current": 80, "cashier_count": 0, "floor_weights": {0: -1}}), "negative weight rejects")
	not_ok(s6b.from_dict({"total_workers": 4, "hire_cost_current": 80, "cashier_count": 0, "floor_weights": {}}), "empty floor_weights rejects")
	eq(str(s6b.to_dict()), before, "failed from_dict keeps state")

	# 经过 JSON 序列化（键变字符串、数字变浮点）同样能读回
	var parsed = JSON.parse_string(JSON.stringify(snap))
	var env3 = _make()
	var s6c = env3["s6"]
	ok(s6c.from_dict(parsed), "from JSON dict ok")
	eq(s6c.get_total_workers(), 5)
	eq(s6c.get_cashier_count(), 2)
	eq(s6c.get_floor_assignment(0), 2)
	eq(s6c.get_floor_assignment(1), 1)
	eq(int(s6c.floor_weights.get(1, -1)), 1)
	ok(_approx(s6c.get_floor_factor(0), 0.5))

func test_wage_settled_through_real_day_cycle() -> void:
	# 与真实 S10 集成：NIGHT→DAY→日终（S10 调 S9.finalize_day 发出 EVT_DAY_SETTLED）→ S6 同 tick 后续 step 结算工资
	var sim_world = _load_sim_world_script()
	if sim_world == null:
		return # 其他模块脚本暂时无法编译：跳过真实世界集成测试
	var w = sim_world.new(1)
	if not w.setup("res://src/data"):
		return
	var stub = _S9CycleStub.new()
	w.add_system(stub)
	stub.setup(w)
	var dc = w.get_system("S10_day_cycle")
	ok(dc != null and dc.has_method("configure"), "S10 configure available")
	if dc == null or not dc.has_method("configure"):
		return
	dc.configure(2, 2)
	var s6 = w.get_system("S6_workforce")
	# 4 tick：night1, night2(→day), day1, day2(→finalize_day + EVT_DAY_SETTLED)
	for i in 4:
		w.step()
	eq(stub.finalized_days.size(), 1, "finalize_day called once")
	eq(stub.finalized_days[0], 1)
	eq(stub.costs.size(), 1, "wages recorded on day end")
	eq(String(stub.costs[0]["category"]), "wages")
	eq(int(stub.costs[0]["amount"]), 20)
	eq(stub.cash, 130)
	eq(s6.get_wage_days_settled(), 1)
	eq(s6.get_wages_settled_total(), 20)
	# 再跑一个完整昼夜（4 tick）：第 2 天日终再结算一次
	for i in 4:
		w.step()
	eq(stub.costs.size(), 2, "second day settled")
	eq(stub.cash, 110)
	eq(s6.get_wage_days_settled(), 2)
