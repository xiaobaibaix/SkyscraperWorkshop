extends "res://src/tests/test_base.gd"
## S4 Production 测试：机器、进货口、配方、缓冲、工人系数、存档往返。

const Protocol = preload("res://src/core/protocol.gd")
const Ids = preload("res://src/core/ids.gd")
const SimWorld = preload("res://src/sim/world.gd")

# ------------------------------------------------------------
# 测试桩
# ------------------------------------------------------------

class StubPool:
	extends "res://src/sim/system_base.gd"
	## S2_belt 桩：ItemPool + 平面传送带 try_accept。
	var _world = null
	var items: Dictionary = {}
	var _next: int = 1
	var accepting: bool = true
	var delivered: Array = []

	func module_id() -> String:
		return "S2_belt"

	func setup(world) -> void:
		_world = world

	func create_item(type: String, born_tick: int) -> int:
		var id := Ids.make(Protocol.ENTITY_ITEM, _next, 0)
		_next += 1
		items[id] = {"type": type, "born_tick": born_tick, "floor": -1, "cell": Vector2i.ZERO, "pos_milli": 0}
		return id

	func get_item(id: int) -> Dictionary:
		return items.get(id, {})

	func has_item(id: int) -> bool:
		return items.has(id)

	func destroy_item(id: int) -> bool:
		if not items.has(id):
			return false
		items.erase(id)
		return true

	func item_count() -> int:
		return items.size()

	func try_accept(floor: int, cell: Vector2i, item_id: int) -> bool:
		if not accepting:
			return false
		if items.has(item_id):
			items[item_id]["floor"] = floor
			items[item_id]["cell"] = cell
		delivered.append({"floor": floor, "cell": cell, "item_id": item_id})
		return true


class StubReceiver:
	extends "res://src/sim/system_base.gd"
	## S3 / S7 桩：仅记录 try_accept。
	var _id: String = ""
	var _world = null
	var accepting: bool = false
	var delivered: Array = []

	func _init(id: String) -> void:
		_id = id

	func module_id() -> String:
		return _id

	func setup(world) -> void:
		_world = world

	func try_accept(floor: int, cell: Vector2i, item_id: int) -> bool:
		if not accepting:
			return false
		delivered.append({"floor": floor, "cell": cell, "item_id": item_id})
		return true


class StubEconomy:
	extends "res://src/sim/system_base.gd"
	var cash: int = 150
	var force_fail: bool = false
	var spend_calls: Array = []

	func module_id() -> String:
		return "S9_economy"

	func spend(amount: int) -> bool:
		spend_calls.append(amount)
		if force_fail or cash < amount:
			return false
		cash -= amount
		return true


class StubNoop:
	extends "res://src/sim/system_base.gd"
	## 隔离用空壳（例如顶替真实 S6，避免其每 tick 覆盖测试手动设置的工人系数）。
	var _id: String = ""

	func _init(id: String) -> void:
		_id = id

	func module_id() -> String:
		return _id

# ------------------------------------------------------------
# 辅助
# ------------------------------------------------------------

func _isolate(w) -> void:
	# 用空壳顶替所有非 S4 的默认系统，隔离并行开发中的其他模块（如真实 S6 每 tick 覆盖工人系数）。
	for i in w.systems.size():
		var s = w.systems[i]
		if s.module_id() == "S4_production":
			continue
		var stub := StubNoop.new(s.module_id())
		stub.setup(w)
		w.systems[i] = stub
		w._by_id[stub.module_id()] = stub

func _make_world(with_eco: bool = true) -> Dictionary:
	var w = SimWorld.new(1)
	ok(w.setup("res://src/data"), "world setup failed")
	_isolate(w)
	var pool := StubPool.new()
	w.add_system(pool)
	pool.setup(w)
	var s3 := StubReceiver.new("S3_vertical_belt")
	w.add_system(s3)
	s3.setup(w)
	var s7 := StubReceiver.new("S7_retail")
	w.add_system(s7)
	s7.setup(w)
	var eco := StubEconomy.new()
	if with_eco:
		w.add_system(eco)
		eco.setup(w)
	return {
		"world": w,
		"prod": w.get_system("S4_production"),
		"pool": pool,
		"s3": s3,
		"s7": s7,
		"eco": eco,
	}

func _place(w, kind: int, floor: int, cell: Vector2i, dir: int, meta: Dictionary = {}) -> void:
	w.events.emit(Protocol.EVT_TILE_PLACED, {"floor": floor, "cell": cell, "kind": kind, "dir": dir, "meta": meta})

func _remove(w, floor: int, cell: Vector2i, kind: int) -> void:
	w.events.emit(Protocol.EVT_TILE_REMOVED, {"floor": floor, "cell": cell, "kind": kind})

func _feed(ctx: Dictionary, cell: Vector2i, item_type: String, floor: int = 0) -> bool:
	var w = ctx["world"]
	var pool: StubPool = ctx["pool"]
	var prod = ctx["prod"]
	var id: int = pool.create_item(item_type, w.tick)
	return prod.try_accept_input(floor, cell, id)

func _events_of(events: Array[Dictionary], type: StringName) -> Array:
	var out: Array = []
	for e in events:
		if e["type"] == type:
			out.append(e)
	return out

func _has_type(events: Array[Dictionary], type: StringName) -> bool:
	return not _events_of(events, type).is_empty()

func _run(w, n: int) -> void:
	for i in n:
		w.step()

# ------------------------------------------------------------
# 测试
# ------------------------------------------------------------

func test_mill_produces_flour_after_20_ticks() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var prod = ctx["prod"]
	var pool: StubPool = ctx["pool"]
	var cell := Vector2i(2, 2)
	_place(w, Protocol.TILE_MACHINE, 0, cell, Protocol.DIR_EAST, {"machine": "mill"})
	w.step()  # tick 0：消费放置事件
	w.drain_events()
	var st: Dictionary = prod.get_machine_state(0, cell)
	ok(not st.is_empty(), "mill should be created")
	eq(st["machine"], "mill")
	eq(st["state"], "no_input")
	eq(Ids.kind_of(int(st["id"])), Protocol.ENTITY_MACHINE, "machine id kind")
	eq(prod.get_floor_demand(0), 1, "mill needs 1 worker")
	eq(prod.get_floor_demand(1), 0)

	# 不接受非配方物品
	not_ok(_feed(ctx, cell, "dough"), "mill rejects dough")
	not_ok(_feed(ctx, cell, "flour"), "mill rejects flour")

	# 输入缓冲上限 4
	for i in 4:
		ok(_feed(ctx, cell, "wheat"), "accept wheat %d" % i)
	eq(prod.get_machine_state(0, cell)["input_count"], 4)
	not_ok(_feed(ctx, cell, "wheat"), "5th wheat rejected (input cap 4)")

	# 第 1 个小麦在 20 tick 后产出，其余继续排队
	for i in 19:
		w.step()
	var evs: Array[Dictionary] = w.drain_events()
	not_ok(_has_type(evs, Protocol.EVT_ITEM_PRODUCED), "no output before 20 ticks")
	eq(int(prod.get_machine_state(0, cell)["produced_total"]), 0)
	eq(prod.get_machine_state(0, cell)["state"], "running")

	w.step()  # 第 20 tick
	evs = w.drain_events()
	var produced := _events_of(evs, Protocol.EVT_ITEM_PRODUCED)
	eq(produced.size(), 1, "one EVT_ITEM_PRODUCED at tick 20")
	var p: Dictionary = produced[0]["payload"]
	eq(p["item_type"], "flour")
	eq(p["floor"], 0)
	eq(p["cell"], cell)
	eq(p["machine"], "mill")
	var fid: int = int(p["item"])
	eq(Ids.kind_of(fid), Protocol.ENTITY_ITEM, "item id kind")
	ok(pool.has_item(fid), "flour item exists in pool")
	eq(pool.get_item(fid)["type"], "flour")

	# 前向投递（朝东 → 前方格 (3,2)）
	eq(pool.delivered.size(), 1, "delivered to downstream belt")
	eq(pool.delivered[0]["cell"], Vector2i(3, 2))
	eq(pool.delivered[0]["item_id"], fid)
	eq(int(prod.get_machine_state(0, cell)["produced_total"]), 1)
	eq(prod.get_machine_state(0, cell)["input_count"], 3)

	# 一次配方生产一件：再跑 19 tick 不出第二个
	for i in 19:
		w.step()
	eq(int(prod.get_machine_state(0, cell)["produced_total"]), 1)
	w.step()
	eq(int(prod.get_machine_state(0, cell)["produced_total"]), 2)

	# 消耗完 4 个小麦后不空转
	_run(w, 100)
	eq(int(prod.get_machine_state(0, cell)["produced_total"]), 4, "exactly 4 flour from 4 wheat")
	var st2: Dictionary = prod.get_machine_state(0, cell)
	eq(st2["input_count"], 0)
	eq(st2["state"], "no_input")
	eq(st2["progress"], 0)
	ok(float(st2["throughput"]) > 0.0, "throughput should be positive")

func test_worker_speed_factor_scales_progress() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var prod = ctx["prod"]
	var a := Vector2i(2, 2)
	var b := Vector2i(4, 4)
	_place(w, Protocol.TILE_MACHINE, 0, a, Protocol.DIR_EAST, {"machine": "mill"})
	_place(w, Protocol.TILE_MACHINE, 0, b, Protocol.DIR_SOUTH, {"machine": "mill"})
	_place(w, Protocol.TILE_SOURCE, 0, Vector2i(0, 0), Protocol.DIR_EAST, {})
	w.step()
	w.drain_events()
	eq(prod.get_floor_demand(0), 2, "two mills need 2 workers, source needs 0")
	eq(prod.get_floor_demand(1), 0)
	ok(_feed(ctx, a, "wheat"))
	ok(_feed(ctx, b, "wheat"))

	# 系数 0.5 → 耗时翻倍（40 tick）
	prod.set_floor_speed_factor(0, 0.5)
	eq(prod.get_floor_speed_factor(0), 0.5)
	var evs: Array[Dictionary] = w.drain_events()
	var st_evs := _events_of(evs, Protocol.EVT_MACHINE_STATE)
	ok(not st_evs.is_empty(), "factor change emits EVT_MACHINE_STATE")
	var found_rate := false
	for e in st_evs:
		if is_equal_approx(float(e["payload"]["rate"]), 0.5):
			found_rate = true
			ok(e["payload"].has("floor") and e["payload"].has("cell") and e["payload"].has("machine") and e["payload"].has("state"), "event fields")
	ok(found_rate, "EVT_MACHINE_STATE carries new rate 0.5")

	_run(w, 20)
	eq(int(prod.get_machine_state(0, a)["produced_total"]), 0, "half speed: not done at 20 ticks")
	eq(prod.get_machine_state(0, a)["progress"], 10000, "half progress at 20 ticks")
	eq(prod.get_machine_state(0, a)["state"], "running")
	_run(w, 19)
	eq(int(prod.get_machine_state(0, a)["produced_total"]), 0)
	_run(w, 1)
	eq(int(prod.get_machine_state(0, a)["produced_total"]), 1, "done at 40 ticks at 0.5")
	eq(int(prod.get_machine_state(0, b)["produced_total"]), 1)

	# 系数 0 → 不推进、状态 no_worker
	var c := Vector2i(6, 6)
	_place(w, Protocol.TILE_MACHINE, 0, c, Protocol.DIR_EAST, {"machine": "mill"})
	w.step()
	ok(_feed(ctx, c, "wheat"))
	prod.set_floor_speed_factor(0, 0.0)
	_run(w, 50)
	var stc: Dictionary = prod.get_machine_state(0, c)
	eq(stc["progress"], 0, "factor 0: no progress")
	eq(int(stc["produced_total"]), 0, "factor 0: no output")
	eq(stc["state"], "no_worker")
	# 恢复系数 1 → 20 tick 完成
	prod.set_floor_speed_factor(0, 1.0)
	_run(w, 20)
	eq(int(prod.get_machine_state(0, c)["produced_total"]), 1, "done after 20 ticks at factor 1")

	# 系数截断到 [0,1]
	prod.set_floor_speed_factor(0, 1.5)
	eq(prod.get_floor_speed_factor(0), 1.0)
	prod.set_floor_speed_factor(0, -2.0)
	eq(prod.get_floor_speed_factor(0), 0.0)

func test_blocked_output_and_resume() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var prod = ctx["prod"]
	var pool: StubPool = ctx["pool"]
	var cell := Vector2i(2, 2)
	_place(w, Protocol.TILE_MACHINE, 0, cell, Protocol.DIR_EAST, {"machine": "mill"})
	w.step()
	w.drain_events()
	pool.accepting = false  # 下游堵住
	for i in 3:
		ok(_feed(ctx, cell, "wheat"))

	_run(w, 40)
	var st: Dictionary = prod.get_machine_state(0, cell)
	eq(int(st["produced_total"]), 2, "two crafts completed into output buffer")
	eq(int(st["output_count"]), 2, "output buffer full (cap 2)")
	eq(st["output_cap"], 2)
	eq(st["outputs"], {"flour": 2})
	eq(st["state"], "blocked_output")
	eq(st["input_count"], 1, "third wheat still waiting")
	eq(pool.delivered.size(), 0, "downstream rejected all")

	# 输出堵塞时不再吃料
	not_ok(_feed(ctx, cell, "wheat"), "blocked machine rejects new input")

	# 堵住期间不再生产
	_run(w, 10)
	st = prod.get_machine_state(0, cell)
	eq(int(st["produced_total"]), 2, "no production while blocked")
	eq(st["progress"], 0)
	eq(st["state"], "blocked_output")

	# 下游恢复 → 输出缓冲被清空
	pool.accepting = true
	w.step()
	st = prod.get_machine_state(0, cell)
	eq(int(st["output_count"]), 0, "outputs flushed after downstream recovers")
	eq(pool.delivered.size(), 2, "two flour delivered")
	eq(pool.delivered[0]["cell"], Vector2i(3, 2))
	eq(pool.delivered[1]["cell"], Vector2i(3, 2))
	eq(pool.get_item(pool.delivered[0]["item_id"])["type"], "flour")
	eq(st["state"], "idle", "ready with remaining input")

	# 继续生产第 3 个
	_run(w, 20)
	st = prod.get_machine_state(0, cell)
	eq(int(st["produced_total"]), 3)
	eq(int(st["input_count"]), 0)
	eq(pool.delivered.size(), 3)
	eq(st["state"], "no_input")

func test_cake_oven_consumes_two_dough() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var prod = ctx["prod"]
	var pool: StubPool = ctx["pool"]
	var cell := Vector2i(5, 5)
	_place(w, Protocol.TILE_MACHINE, 0, cell, Protocol.DIR_WEST, {"machine": "cake_oven"})
	w.step()
	w.drain_events()
	eq(prod.get_machine_state(0, cell)["recipe"], "cake")

	# 只有 1 个面团：不启动，60 tick 也不产出
	ok(_feed(ctx, cell, "dough"))
	_run(w, 60)
	var st: Dictionary = prod.get_machine_state(0, cell)
	eq(int(st["produced_total"]), 0, "needs 2 dough")
	eq(st["progress"], 0)
	eq(st["state"], "no_input")
	eq(st["input_count"], 1)

	# 再补 3 个（共 4，达到输入缓冲上限）
	ok(_feed(ctx, cell, "dough"))
	ok(_feed(ctx, cell, "dough"))
	ok(_feed(ctx, cell, "dough"))
	eq(prod.get_machine_state(0, cell)["input_count"], 4)
	not_ok(_feed(ctx, cell, "dough"), "input cap 4")

	# 6.0s = 60 tick 产出 1 个蛋糕，消耗 2 面团
	_run(w, 59)
	eq(int(prod.get_machine_state(0, cell)["produced_total"]), 0)
	w.drain_events()
	w.step()
	var evs: Array[Dictionary] = w.drain_events()
	var produced := _events_of(evs, Protocol.EVT_ITEM_PRODUCED)
	eq(produced.size(), 1)
	eq(produced[0]["payload"]["item_type"], "cake")
	st = prod.get_machine_state(0, cell)
	eq(int(st["produced_total"]), 1)
	eq(int(st["input_count"]), 2, "consumed exactly 2 dough")
	eq(st["inputs"], {"dough": 2})
	eq(int(st["output_count"]), 0, "cake delivered to front (west → (4,5))")
	eq(pool.delivered.size(), 1)
	eq(pool.delivered[0]["cell"], Vector2i(4, 5))
	eq(pool.get_item(pool.delivered[0]["item_id"])["type"], "cake")

	# 剩下 2 个面团再产 1 个
	_run(w, 60)
	eq(int(prod.get_machine_state(0, cell)["produced_total"]), 2)
	eq(int(prod.get_machine_state(0, cell)["input_count"]), 0)

func test_source_dispenses_seeds_and_spends_cash() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var prod = ctx["prod"]
	var pool: StubPool = ctx["pool"]
	var eco: StubEconomy = ctx["eco"]
	var cell := Vector2i(0, 0)
	_place(w, Protocol.TILE_SOURCE, 0, cell, Protocol.DIR_EAST, {})
	w.step()
	w.drain_events()
	var st: Dictionary = prod.get_machine_state(0, cell)
	eq(st["machine"], "source")
	eq(st["category"], "source")
	eq(prod.get_floor_demand(0), 0, "source needs no worker")

	# 1 件/秒：10 tick 出 1 颗麦种并扣 1 币
	_run(w, 10)
	eq(int(prod.get_machine_state(0, cell)["produced_total"]), 1)
	eq(pool.delivered.size(), 1)
	eq(pool.delivered[0]["cell"], Vector2i(1, 0))
	var wheat_id: int = int(pool.delivered[0]["item_id"])
	eq(pool.get_item(wheat_id)["type"], "wheat_seed", "source dispenses seeds (wheat_seed)")
	eq(eco.spend_calls, [1], "spend(1) called once")
	eq(eco.cash, 149)

	_run(w, 15)
	eq(int(prod.get_machine_state(0, cell)["produced_total"]), 2)
	eq(eco.spend_calls.size(), 2)
	eq(eco.cash, 148)

	# 余额不足 → 停止进货
	eco.force_fail = true
	_run(w, 30)
	eq(int(prod.get_machine_state(0, cell)["produced_total"]), 2, "no seeds without cash")
	eq(prod.get_machine_state(0, cell)["state"], "idle")
	ok(eco.spend_calls.size() > 2, "kept trying to spend")

	# 恢复余额 → 继续
	eco.force_fail = false
	_run(w, 1)
	eq(int(prod.get_machine_state(0, cell)["produced_total"]), 3)
	eq(eco.cash, 147)

	# 停止进货开关
	w.queue_command(Protocol.CMD_TOGGLE_SOURCE, {"floor": 0, "cell": cell, "enabled": false})
	_run(w, 1)
	eq(prod.get_machine_state(0, cell)["state"], "idle")
	_run(w, 30)
	eq(int(prod.get_machine_state(0, cell)["produced_total"]), 3, "disabled source produces nothing")
	w.queue_command(Protocol.CMD_TOGGLE_SOURCE, {"floor": 0, "cell": cell})
	_run(w, 30)
	eq(int(prod.get_machine_state(0, cell)["produced_total"]), 6, "re-enabled source resumes")

	# S9 Economy 未实现（默认空壳无 spend 方法）时视为成功
	var ctx2 := _make_world(false)
	var w2 = ctx2["world"]
	var prod2 = ctx2["prod"]
	var pool2: StubPool = ctx2["pool"]
	_place(w2, Protocol.TILE_SOURCE, 0, cell, Protocol.DIR_EAST, {})
	_run(w2, 10)
	eq(int(prod2.get_machine_state(0, cell)["produced_total"]), 1, "works when S9 spend missing")
	eq(pool2.delivered.size(), 1)

	# 完全无 S9 stub 的默认世界也不崩
	var w3 = SimWorld.new(1)
	w3.setup("res://src/data")
	var prod3 = w3.get_system("S4_production")
	_place(w3, Protocol.TILE_SOURCE, 0, cell, Protocol.DIR_EAST, {})
	_run(w3, 20)
	var st3: Dictionary = prod3.get_machine_state(0, cell)
	eq(int(st3["produced_total"]), 2, "default stubs: source still runs (S9 absent, S2 absent)")
	eq(st3["state"], "blocked_output", "no belt → output buffer (2) fills and blocks")

func test_delivery_fallback_order_s2_s3_s7() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var prod = ctx["prod"]
	var pool: StubPool = ctx["pool"]
	var s3: StubReceiver = ctx["s3"]
	var s7: StubReceiver = ctx["s7"]
	var cell := Vector2i(3, 3)
	_place(w, Protocol.TILE_MACHINE, 0, cell, Protocol.DIR_WEST, {"machine": "mill"})
	w.step()
	var front := Vector2i(2, 3)

	# S2 拒绝 → 落到 S3
	pool.accepting = false
	s3.accepting = true
	s7.accepting = true
	ok(_feed(ctx, cell, "wheat"))
	_run(w, 20)
	eq(s3.delivered.size(), 1, "delivered to S3 when S2 rejects")
	eq(s3.delivered[0]["cell"], front)
	eq(pool.delivered.size(), 0)
	eq(s7.delivered.size(), 0)

	# S2、S3 拒绝 → 落到 S7
	s3.accepting = false
	ok(_feed(ctx, cell, "wheat"))
	_run(w, 20)
	eq(s7.delivered.size(), 1, "delivered to S7 when S2/S3 reject")
	eq(s7.delivered[0]["cell"], front)

	# 全部拒绝 → 缓冲 2 件后 blocked_output
	s7.accepting = false
	ok(_feed(ctx, cell, "wheat"))
	ok(_feed(ctx, cell, "wheat"))
	_run(w, 40)
	var st: Dictionary = prod.get_machine_state(0, cell)
	eq(st["state"], "blocked_output")
	eq(int(st["output_count"]), 2)

	# S2 恢复 → 优先回到 S2
	pool.accepting = true
	_run(w, 1)
	eq(pool.delivered.size(), 2, "S2 preferred again after recovery")
	eq(int(prod.get_machine_state(0, cell)["output_count"]), 0)

func test_layout_events_remove_and_ignore_foreign_machines() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var prod = ctx["prod"]
	var cell := Vector2i(1, 1)
	# 非本模块的机器类型（回收机/货架/分流器）不应创建
	_place(w, Protocol.TILE_MACHINE, 0, Vector2i(7, 7), 1, {"machine": "scrap_recycler"})
	_place(w, Protocol.TILE_MACHINE, 0, Vector2i(8, 7), 1, {"machine": "shelf"})
	_place(w, Protocol.TILE_MACHINE, 0, Vector2i(9, 7), 1, {"machine": "splitter"})
	_place(w, Protocol.TILE_MACHINE, 0, Vector2i(10, 7), 1, {"machine": "cash_recycler"})
	_place(w, Protocol.TILE_MACHINE, 0, cell, 1, {"machine": "mill"})
	w.step()
	ok(prod.has_machine(0, cell))
	not_ok(prod.has_machine(0, Vector2i(7, 7)), "recycler belongs to S5")
	not_ok(prod.has_machine(0, Vector2i(8, 7)), "shelf belongs to S7")
	not_ok(prod.has_machine(0, Vector2i(9, 7)), "splitter belongs to S2")
	not_ok(prod.has_machine(0, Vector2i(10, 7)))
	eq(prod.get_floor_demand(0), 1)

	_remove(w, 0, cell, Protocol.TILE_MACHINE)
	w.step()
	not_ok(prod.has_machine(0, cell), "removed machine dropped on EVT_TILE_REMOVED")
	eq(prod.get_machine_state(0, cell), {})
	eq(prod.get_floor_demand(0), 0)

func test_no_pool_null_safety() -> void:
	# 默认世界（不挂任何测试桩）：S2 未实现/无对应接口时也不崩
	var w = SimWorld.new(1)
	w.setup("res://src/data")
	var prod = w.get_system("S4_production")
	var cell := Vector2i(2, 2)
	_place(w, Protocol.TILE_MACHINE, 0, cell, Protocol.DIR_EAST, {"machine": "mill"})
	w.step()
	w.drain_events()
	not_ok(prod.try_accept_input(0, cell, 12345), "no pool → reject input")
	# 完成配方不依赖输入 id（直接不崩溃检查）：S2 缺失时无法喂料，故用 source 验证
	_place(w, Protocol.TILE_SOURCE, 0, Vector2i(0, 0), Protocol.DIR_EAST, {})
	_run(w, 10)
	eq(int(prod.get_machine_state(0, Vector2i(0, 0))["produced_total"]), 1, "source produced without pool")
	eq(prod.get_machine_state(0, Vector2i(0, 0))["outputs"], {"wheat_seed": 1})

func test_to_dict_from_dict_roundtrip() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var prod = ctx["prod"]
	var pool: StubPool = ctx["pool"]
	var mill_cell := Vector2i(2, 2)
	var cake_cell := Vector2i(4, 4)
	var src_cell := Vector2i(0, 0)
	_place(w, Protocol.TILE_MACHINE, 0, mill_cell, Protocol.DIR_EAST, {"machine": "mill"})
	_place(w, Protocol.TILE_MACHINE, 0, cake_cell, Protocol.DIR_SOUTH, {"machine": "cake_oven"})
	_place(w, Protocol.TILE_SOURCE, 0, src_cell, Protocol.DIR_EAST, {})
	w.step()
	pool.accepting = false  # 保留输出缓冲内容
	for i in 4:
		ok(_feed(ctx, mill_cell, "wheat"))
	for i in 3:
		ok(_feed(ctx, cake_cell, "dough"))
	prod.set_floor_speed_factor(0, 0.75)
	_run(w, 35)

	var before_mill: Dictionary = prod.get_machine_state(0, mill_cell)
	var before_cake: Dictionary = prod.get_machine_state(0, cake_cell)
	var before_src: Dictionary = prod.get_machine_state(0, src_cell)
	ok(before_mill["running"], "mill mid-craft")
	eq(before_mill["state"], "running")
	eq(int(before_mill["output_count"]), 1, "one finished flour waiting in output buffer")
	ok(before_mill["progress"] > 0 and before_mill["progress"] < before_mill["required"], "partial progress")
	ok(before_cake["running"], "cake mid-craft")
	eq(int(before_src["produced_total"]), 2, "source blocked with 2 outputs after 2 deliveries rejected")
	eq(before_src["state"], "blocked_output")
	var saved_dict: Dictionary = prod.to_dict()

	# 反序列化到新世界（系统级 to_dict/from_dict 往返）
	var ctx2 := _make_world()
	var w2 = ctx2["world"]
	var prod2 = ctx2["prod"]
	var pool2: StubPool = ctx2["pool"]
	ok(prod2.from_dict(saved_dict), "from_dict ok")
	eq(prod2.get_machine_state(0, mill_cell), before_mill, "mill state roundtrip")
	eq(prod2.get_machine_state(0, cake_cell), before_cake, "cake state roundtrip")
	eq(prod2.get_machine_state(0, src_cell), before_src, "source state roundtrip")
	eq(prod2.to_dict(), saved_dict, "to_dict roundtrip")
	eq(prod2.get_floor_speed_factor(0), 0.75)
	eq(prod2.get_floor_demand(0), 2)
	# 机器实体 ID 保持不变，后续新机器不冲突
	var before_ids: Array = []
	for c in [mill_cell, cake_cell, src_cell]:
		before_ids.append(int(prod2.get_machine_state(0, c)["id"]))
	eq(before_ids.size(), 3)
	eq(Ids.kind_of(before_ids[0]), Protocol.ENTITY_MACHINE)

	# 继续推进：两边结果一致
	pool.accepting = true
	pool2.accepting = true
	_run(w, 60)
	_run(w2, 60)
	for c in [mill_cell, cake_cell, src_cell]:
		var s1: Dictionary = prod.get_machine_state(0, c)
		var s2: Dictionary = prod2.get_machine_state(0, c)
		eq(s2["produced_total"], s1["produced_total"], "produced_total matches after resume %s" % str(c))
		eq(s2["state"], s1["state"], "state matches after resume %s" % str(c))
		eq(s2["input_count"], s1["input_count"])
	eq(pool.delivered.size(), pool2.delivered.size(), "same deliveries after resume")
	ok(pool2.delivered.size() > 0)
	eq(prod2.to_dict(), prod.to_dict(), "full roundtrip after continued simulation")

	# from_dict 失败不留下半截状态
	var broken: Dictionary = saved_dict.duplicate(true)
	broken["machines"].append({"type": "mill", "floor": 0, "x": 99, "y": 99, "inputs": {"wheat": 99}})
	var snap_before: Dictionary = prod2.to_dict()
	not_ok(prod2.from_dict(broken), "invalid save rejected")
	eq(prod2.to_dict(), snap_before, "state intact after failed from_dict")
	not_ok(prod2.from_dict({}), "missing fields rejected")
	eq(prod2.to_dict(), snap_before)
