extends "res://src/tests/test_base.gd"
## S5 FreshnessRecycling 单元测试：用桩系统注入 ItemPool(S2)、Economy(S9)、Grid(S1)、Retail(S7)。

const Protocol = preload("res://src/core/protocol.gd")
const RecycleSystem = preload("res://src/sim/recycle/recycle_system.gd")
const DataRegistry = preload("res://src/core/data_registry.gd")
const EventQueue = preload("res://src/core/event_queue.gd")
const SimWorld = preload("res://src/sim/world.gd")

## 真实 balance（600+600 秒、10 tick/秒）：每游戏小时 = 1200/24 = 50 秒 = 500 tick。
const TICKS_PER_HOUR := 500
const SCAN_STEP := 10

# ---------------------------------------------------------------- 桩

class StubWorld extends RefCounted:
	var tick: int = 0
	var data = null
	var events = null
	var _systems: Dictionary = {}

	func add(system_id: String, sys) -> void:
		_systems[system_id] = sys

	func get_system(system_id: String):
		return _systems.get(system_id, null)

class StubS2 extends RefCounted:
	## 最小 ItemPool + 传送带出口桩。
	var items: Dictionary = {}
	var next_index: int = 0
	var accept_front: bool = true
	var accepted: Array = []

	func create_item(type: String, born_tick: int, floor: int = 0, cell: Vector2i = Vector2i.ZERO) -> int:
		var id: int = (1 << 28) | next_index
		next_index += 1
		items[id] = {"type": type, "born_tick": born_tick, "floor": floor, "cell": cell, "pos_milli": 0}
		return id

	func iter_ids() -> PackedInt32Array:
		var out := PackedInt32Array()
		for k in items.keys():
			out.append(int(k))
		return out

	func get_item(id: int) -> Dictionary:
		return items.get(id, {})

	func has_item(id: int) -> bool:
		return items.has(id)

	func transform_item(id: int, new_type: String) -> bool:
		if not items.has(id):
			return false
		items[id]["type"] = new_type
		return true

	func destroy_item(id: int) -> bool:
		if not items.has(id):
			return false
		items.erase(id)
		return true

	func item_count() -> int:
		return items.size()

	func try_accept(_from_floor: int, _from_cell: Vector2i, item_id: int) -> bool:
		if not accept_front:
			return false
		if not items.has(item_id):
			return false
		accepted.append(item_id)
		return true

class StubS9 extends RefCounted:
	var credits: Array = []

	func credit_recycle(amount: int) -> void:
		credits.append(amount)

class StubS7 extends RefCounted:
	var accept_items: bool = false
	var accepted: Array = []

	func try_accept(_floor: int, _cell: Vector2i, item_id: int) -> bool:
		if not accept_items:
			return false
		accepted.append(item_id)
		return true

class StubS3 extends RefCounted:
	var accept_items: bool = false
	var accepted: Array = []

	func try_accept(_floor: int, _cell: Vector2i, item_id: int) -> bool:
		if not accept_items:
			return false
		accepted.append(item_id)
		return true

class StubGrid extends RefCounted:
	var cells: Dictionary = {}
	var size: Vector2i = Vector2i(12, 8)

	func get_floor_count() -> int:
		return 1

	func get_floor_size(_floor: int) -> Vector2i:
		return size

	func in_bounds(floor: int, cell: Vector2i) -> bool:
		return floor == 0 and cell.x >= 0 and cell.y >= 0 and cell.x < size.x and cell.y < size.y

	func get_kind(floor: int, cell: Vector2i) -> int:
		var e = cells.get(Vector3i(floor, cell.x, cell.y), null)
		return int(e[0]) if e != null else 0

	func get_dir(floor: int, cell: Vector2i) -> int:
		var e = cells.get(Vector3i(floor, cell.x, cell.y), null)
		return int(e[1]) if e != null else -1

	func place(floor: int, cell: Vector2i, kind: int, dir: int) -> void:
		cells[Vector3i(floor, cell.x, cell.y)] = [kind, dir]

	func remove(floor: int, cell: Vector2i) -> void:
		cells.erase(Vector3i(floor, cell.x, cell.y))

# ---------------------------------------------------------------- 测试工具

func _new_data():
	var reg = DataRegistry.new()
	reg.load_all("res://src/data")
	return reg

func _make_ctx(with_s9: bool = true, with_s2: bool = true) -> Dictionary:
	var w := StubWorld.new()
	w.data = _new_data()
	w.events = EventQueue.new()
	var s5 = RecycleSystem.new()
	var s2 := StubS2.new()
	var s7 := StubS7.new()
	var s3 := StubS3.new()
	var s1 := StubGrid.new()
	var s9 := StubS9.new()
	w.add("S5_recycle", s5)
	if with_s2:
		w.add("S2_belt", s2)
	w.add("S1_grid", s1)
	if with_s9:
		w.add("S9_economy", s9)
	w.add("S7_retail", s7)
	w.add("S3_vertical_belt", s3)
	s5.setup(w)
	return {"w": w, "s5": s5, "s2": s2, "s1": s1, "s9": s9, "s7": s7, "s3": s3}

func _tick(ctx: Dictionary) -> void:
	var w = ctx["w"]
	ctx["s5"].step(w.tick)
	w.tick += 1

func _steps(ctx: Dictionary, n: int) -> void:
	for i in n:
		_tick(ctx)

## 让 S5 处理到 tick == target（含）；返回后 w.tick == target + 1。
func _tick_until(ctx: Dictionary, target: int) -> void:
	var w = ctx["w"]
	while w.tick <= target:
		_tick(ctx)

func _drain(ctx: Dictionary) -> Array:
	return ctx["w"].events.drain()

func _events_of(evs: Array, type: StringName) -> Array:
	var out: Array = []
	for e in evs:
		if e["type"] == type:
			out.append(e)
	return out

func _first_event(evs: Array, type: StringName) -> Dictionary:
	for e in evs:
		if e["type"] == type:
			return e
	return {}

# ---------------------------------------------------------------- 测试

func test_module_id_and_real_world_boot() -> void:
	var w = SimWorld.new(1)
	ok(w.setup("res://src/data"), "real world setup failed")
	var s5 = w.get_system("S5_recycle")
	ok(s5 != null, "S5 registered")
	eq(s5.module_id(), "S5_recycle")
	# 其它系统仍是桩时 step 必须安全
	for i in 5:
		w.step()
	eq(s5.get_recycled_stats()["expired_total"], 0)
	ok(s5.to_dict().has("facilities"), "to_dict shape")
	ok(s5.from_dict(s5.to_dict()), "own dict restores")

func test_time_conversion() -> void:
	var ctx := _make_ctx()
	var cfg: Dictionary = ctx["s5"].get_time_config()
	eq(cfg["ticks_per_game_hour"], float(TICKS_PER_HOUR), "1 game hour = (day+night)/24 * tick_rate ticks")
	eq(cfg["near_expiry_ticks"], float(6 * TICKS_PER_HOUR), "near-expiry threshold = 6 game hours")
	eq(cfg["scrap_duration_ticks"], 20, "scrap 2.0s = 20 ticks")
	eq(cfg["cash_duration_ticks"], 20, "cash 2.0s = 20 ticks")
	eq(cfg["cash_fraction"], 0.3)
	eq(ctx["s5"].calc_cash_amount("cake"), 1, "round(2 * 0.3) = 1")
	eq(ctx["s5"].calc_cash_amount("bread"), 0, "round(1 * 0.3) = 0")

func test_expiry_transforms_and_stays_in_place() -> void:
	var ctx := _make_ctx()
	var s2 = ctx["s2"]
	var s5 = ctx["s5"]
	var bread: int = s2.create_item("bread", 0, 0, Vector2i(3, 4))
	s2.items[bread]["pos_milli"] = 450
	var cake: int = s2.create_item("cake", 0, 0, Vector2i(5, 1))
	# 面包 24h = 12000 tick；蛋糕 48h = 24000 tick
	_tick_until(ctx, 11999)
	eq(s2.get_item(bread)["type"], "bread", "1 tick before expiry still bread")
	eq(_events_of(_drain(ctx), Protocol.EVT_ITEM_EXPIRED).size(), 0)
	_steps(ctx, 1) # S5 处理 tick 12000
	var item: Dictionary = s2.get_item(bread)
	eq(item["type"], "recyclable", "expired bread becomes recyclable")
	eq(item["floor"], 0, "still on same floor")
	eq(item["cell"], Vector2i(3, 4), "still in same cell")
	eq(item["pos_milli"], 450, "position untouched (occupies belt slot)")
	eq(s2.get_item(cake)["type"], "cake", "unexpired cake unchanged")
	eq(s2.item_count(), 2, "nothing destroyed")
	var evs := _drain(ctx)
	var expired_evs := _events_of(evs, Protocol.EVT_ITEM_EXPIRED)
	eq(expired_evs.size(), 1, "exactly one expired event")
	eq(expired_evs[0]["payload"]["item"], bread)
	eq(expired_evs[0]["payload"]["from_type"], "bread")
	# 再走几 tick 不应重复发事件/重复转换
	_steps(ctx, 5)
	var again := _events_of(_drain(ctx), Protocol.EVT_ITEM_EXPIRED)
	eq(again.size(), 0, "no duplicate expired events")
	eq(s2.get_item(cake)["type"], "cake")
	var stats: Dictionary = s5.get_recycled_stats()
	eq(stats["expired_total"], 1)
	eq(stats["expired_by_type"].get("bread", 0), 1)
	eq(stats["expired_by_type"].get("cake", 0), 0)
	# 到期蛋糕 48h = 24000
	_tick_until(ctx, 24000)
	eq(s2.get_item(cake)["type"], "recyclable", "cake expires at 48h")
	eq(s5.get_recycled_stats()["expired_total"], 2)

func test_near_expiry_threshold_six_hours() -> void:
	var ctx := _make_ctx()
	var s2 = ctx["s2"]
	var s5 = ctx["s5"]
	var w = ctx["w"]
	var bread: int = s2.create_item("bread", 0)
	var cake: int = s2.create_item("cake", 0)
	# 面包 24h：剩余 < 6h ⇔ age > 18h = 9000 tick
	_tick_until(ctx, 8999) # w.tick == 9000，S5 已处理 8999
	eq(w.tick, 9000)
	not_ok(s5.is_near_expiry(bread), "remaining == 6h is not near (on-demand at tick 9000)")
	not_ok(s2.get_item(bread).get("discount", false), "no discount flag at 6h remaining")
	_tick(ctx) # 处理 tick 9000（剩余正好 6h）
	not_ok(s2.get_item(bread).get("discount", false), "tick 9000 (remaining 6h) not marked")
	w.tick = 9000
	not_ok(s5.is_near_expiry(bread), "on-demand boundary remaining==6h -> false")
	w.tick = 9001
	ok(s5.is_near_expiry(bread), "on-demand remaining<6h -> true")
	_tick(ctx) # 处理 tick 9001（剩余 2999 < 3000）
	ok(s2.get_item(bread).get("discount", false), "discount=true once remaining < 6h")
	ok(s5.get_discount(bread), "discount query true")
	not_ok(s5.is_near_expiry(cake), "cake 48h shelf not near at 18h")
	not_ok(s2.get_item(cake).get("discount", false), "cake no discount")
	# 临期后到期：转为 recyclable，临期标记清除
	_tick_until(ctx, 12000)
	eq(s2.get_item(bread)["type"], "recyclable")
	not_ok(s5.is_near_expiry(bread), "expired item is not 'near expiry' (already recyclable)")
	not_ok(s2.get_item(bread).get("discount", false), "discount cleared on expiry")
	var stats: Dictionary = s5.get_recycled_stats()
	eq(stats["expired_total"], 1)

func test_scrap_recycler() -> void:
	var ctx := _make_ctx()
	var s2 = ctx["s2"]
	var s5 = ctx["s5"]
	var s1 = ctx["s1"]
	var cell := Vector2i(5, 2)
	s1.place(0, cell, Protocol.TILE_RECYCLE_SCRAP, Protocol.DIR_EAST)
	s5.sync_layout()
	ok(s5.has_space(0, cell), "idle facility has space")
	var fresh: int = s2.create_item("bread", 0)
	not_ok(s5.try_accept(0, cell, fresh), "non-recyclable rejected")
	eq(s2.get_item(fresh)["type"], "bread", "rejected item unchanged")
	var rec: int = s2.create_item("recyclable", 0, 0, Vector2i(4, 2))
	ok(s5.try_accept(0, cell, rec), "recyclable accepted")
	not_ok(s5.has_space(0, cell), "slot occupied while processing")
	var rec2: int = s2.create_item("recyclable", 0)
	not_ok(s5.try_accept(0, cell, rec2), "single slot rejects second item while processing")
	eq(s5.get_facility_state(0, cell)["state"], 1, "processing")
	_steps(ctx, 19)
	eq(s2.get_item(rec)["type"], "recyclable", "not done before 2.0s")
	eq(s5.get_facility_state(0, cell)["state"], 1)
	not_ok(s2.accepted.has(rec), "not pushed before 2.0s")
	_steps(ctx, 1)
	eq(s2.get_item(rec)["type"], "scrap", "recyclable -> scrap after 2.0s")
	ok(s2.has_item(rec), "same item id kept as scrap")
	ok(s2.accepted.has(rec), "scrap pushed to downstream belt")
	eq(s5.get_facility_state(0, cell)["state"], 0, "facility idle again")
	var evs := _drain(ctx)
	var rec_evs := _events_of(evs, Protocol.EVT_ITEM_RECYCLED)
	eq(rec_evs.size(), 1, "one recycled event")
	eq(rec_evs[0]["payload"]["item"], rec)
	eq(rec_evs[0]["payload"]["mode"], "scrap")
	ok(s5.try_accept(0, cell, rec2), "can accept again after output pushed")
	var stats: Dictionary = s5.get_recycled_stats()
	eq(stats["recycled_scrap"], 1)
	eq(stats["recycled_cash"], 0)
	eq(stats["recycled_total"], 1)

func test_scrap_output_falls_back_to_shelf_or_vertical_belt() -> void:
	# 前方是货架：S2 拒收（不接），S7 接收
	var ctx := _make_ctx()
	var s2 = ctx["s2"]
	var s5 = ctx["s5"]
	var s7 = ctx["s7"]
	var cell := Vector2i(4, 4)
	ctx["s1"].place(0, cell, Protocol.TILE_RECYCLE_SCRAP, Protocol.DIR_SOUTH)
	s2.accept_front = false
	s7.accept_items = true
	var rec: int = s2.create_item("recyclable", 0)
	ok(s5.try_accept(0, cell, rec), "lazy registration without explicit sync_layout")
	_steps(ctx, 20)
	eq(s2.get_item(rec)["type"], "scrap")
	ok(s7.accepted.has(rec), "scrap delivered to front shelf")
	eq(s5.get_facility_state(0, cell)["state"], 0)
	# 前方是垂直带：S3 接收
	var ctx2 := _make_ctx()
	ctx2["s2"].accept_front = false
	ctx2["s3"].accept_items = true
	ctx2["s1"].place(0, cell, Protocol.TILE_RECYCLE_SCRAP, Protocol.DIR_NORTH)
	var r2: int = ctx2["s2"].create_item("recyclable", 0)
	ok(ctx2["s5"].try_accept(0, cell, r2), "accepted via lazy grid lookup")
	_steps(ctx2, 20)
	ok(ctx2["s3"].accepted.has(r2), "scrap delivered to vertical belt at front cell")

func test_cash_recycler_credits_economy() -> void:
	var ctx := _make_ctx()
	var s2 = ctx["s2"]
	var s5 = ctx["s5"]
	var s9 = ctx["s9"]
	var cell := Vector2i(6, 1)
	ctx["s1"].place(0, cell, Protocol.TILE_RECYCLE_CASH, Protocol.DIR_EAST)
	s5.sync_layout()
	# 用负 born_tick 让物品在第 0 tick 就过期（由 S5 记录原始类型）
	var cake: int = s2.create_item("cake", -24000)   # 48h
	var bread: int = s2.create_item("bread", -12000) # 24h
	var fresh: int = s2.create_item("bread", 0)
	_steps(ctx, 1) # 处理 tick 0
	eq(s2.get_item(cake)["type"], "recyclable")
	eq(s2.get_item(bread)["type"], "recyclable")
	eq(s2.get_item(fresh)["type"], "bread")
	_drain(ctx)
	not_ok(s5.try_accept(0, cell, fresh), "fresh bread (not recyclable) rejected")
	ok(s5.try_accept(0, cell, cake), "expired cake accepted")
	_steps(ctx, 10)
	not_ok(s5.try_accept(0, cell, bread), "busy while processing")
	ok(s2.has_item(cake), "still exists mid-processing")
	eq(s9.credits.size(), 0, "no credit before 2.0s")
	_steps(ctx, 10)
	not_ok(s2.has_item(cake), "cake destroyed after 2.0s")
	eq(s9.credits, [1], "economy credited round(2*0.3)=1")
	ok(s5.has_space(0, cell), "free after cash recycling")
	var evs := _drain(ctx)
	var rec_ev := _first_event(evs, Protocol.EVT_ITEM_RECYCLED)
	eq(rec_ev.get("payload", {}).get("item", -1), cake)
	eq(rec_ev["payload"]["mode"], "cash")
	eq(rec_ev["payload"]["amount"], 1)
	var stats: Dictionary = s5.get_recycled_stats()
	eq(stats["recycled_cash"], 1)
	eq(stats["cash_total"], 1)
	eq(stats["recycled_by_type"].get("cake", 0), 1)
	eq(stats["expired_total"], 2)
	eq(stats["expired_by_type"].get("cake", 0), 1)
	eq(stats["expired_by_type"].get("bread", 0), 1)
	# 第二件：面包 cost 1 → round(0.3) = 0，仍调用 credit_recycle(0)
	ok(s5.try_accept(0, cell, bread), "accept expired bread")
	_steps(ctx, 20)
	not_ok(s2.has_item(bread), "bread destroyed")
	eq(s9.credits, [1, 0], "credit_recycle called with rounded amount")
	eq(s5.get_recycled_stats()["cash_total"], 1)
	eq(s5.get_recycled_stats()["recycled_cash"], 2)
	eq(s2.get_item(fresh)["type"], "bread", "fresh bread untouched")

func test_cash_recycler_without_economy_is_safe() -> void:
	var ctx := _make_ctx(false)
	var s2 = ctx["s2"]
	var s5 = ctx["s5"]
	var cell := Vector2i(2, 2)
	ctx["s1"].place(0, cell, Protocol.TILE_RECYCLE_CASH, Protocol.DIR_EAST)
	var rec: int = s2.create_item("recyclable", 0) # 未经 S5 过期，无 origin
	ok(s5.try_accept(0, cell, rec), "accepted")
	_steps(ctx, 20)
	not_ok(s2.has_item(rec), "destroyed even when S9 is absent")
	var stats: Dictionary = s5.get_recycled_stats()
	eq(stats["recycled_cash"], 1)
	eq(stats["cash_total"], 0, "no origin -> cost 0")

func test_backpressure_when_output_blocked() -> void:
	var ctx := _make_ctx()
	var s2 = ctx["s2"]
	var s5 = ctx["s5"]
	var cell := Vector2i(5, 0)
	ctx["s1"].place(0, cell, Protocol.TILE_RECYCLE_SCRAP, Protocol.DIR_EAST)
	s2.accept_front = false # 前方出口堵住
	var r1: int = s2.create_item("recyclable", 0)
	var r2: int = s2.create_item("recyclable", 0)
	ok(s5.try_accept(0, cell, r1), "first item accepted")
	not_ok(s5.try_accept(0, cell, r2), "occupied slot rejects while processing")
	_steps(ctx, 20)
	eq(s2.get_item(r1)["type"], "scrap", "converted to scrap")
	eq(s5.get_facility_state(0, cell)["state"], 2, "holding output")
	ok(s2.accepted.is_empty(), "not delivered")
	not_ok(s5.try_accept(0, cell, r2), "output blocked -> stop accepting (backpressure)")
	_steps(ctx, 50)
	not_ok(s5.try_accept(0, cell, r2), "still backpressured")
	eq(s5.get_facility_state(0, cell)["state"], 2)
	ok(s2.has_item(r1), "held scrap not lost")
	eq(s2.get_item(r1)["type"], "scrap")
	# 下游恢复 → 推出并重新可接收
	s2.accept_front = true
	_steps(ctx, 1)
	ok(s2.accepted.has(r1), "pushed when downstream frees")
	eq(s5.get_facility_state(0, cell)["state"], 0, "idle")
	ok(s5.try_accept(0, cell, r2), "accepts again")

func test_grid_changes_are_followed() -> void:
	var ctx := _make_ctx()
	var s2 = ctx["s2"]
	var s5 = ctx["s5"]
	var s1 = ctx["s1"]
	var cell := Vector2i(8, 3)
	# 惰性登记（未先 sync_layout）
	s1.place(0, cell, Protocol.TILE_RECYCLE_CASH, Protocol.DIR_EAST)
	var r1: int = s2.create_item("recyclable", 0)
	ok(s5.try_accept(0, cell, r1), "lazy registration")
	# 拆除设施：在处理的物品被推出（不销毁），设施记录移除
	s1.remove(0, cell)
	_steps(ctx, 1)
	eq(s5.get_facility_state(0, cell), {}, "facility removed after tile removed")
	ok(s2.has_item(r1), "in-progress item not destroyed on removal")
	ok(s2.accepted.has(r1), "in-progress item ejected to downstream")
	var r2: int = s2.create_item("recyclable", 0)
	not_ok(s5.try_accept(0, cell, r2), "removed cell rejects")
	# 同一格改成废料回收机（同步周期内也能登记）
	s1.place(0, cell, Protocol.TILE_RECYCLE_SCRAP, Protocol.DIR_SOUTH)
	s5.sync_layout()
	eq(s5.get_facility_state(0, cell)["kind"], Protocol.TILE_RECYCLE_SCRAP)
	ok(s5.try_accept(0, cell, r2), "replacement facility accepts")
	# 新放置的格子即使不调 sync_layout，也会被周期扫描发现
	var cell2 := Vector2i(9, 3)
	s1.place(0, cell2, Protocol.TILE_RECYCLE_CASH, Protocol.DIR_WEST)
	_steps(ctx, 10)
	ok(s5.has_space(0, cell2), "periodic layout scan discovers new facility")

func test_save_roundtrip() -> void:
	var ctx := _make_ctx()
	var s2 = ctx["s2"]
	var s5 = ctx["s5"]
	var scrap_cell := Vector2i(5, 2)
	var cash_cell := Vector2i(6, 2)
	ctx["s1"].place(0, scrap_cell, Protocol.TILE_RECYCLE_SCRAP, Protocol.DIR_EAST)
	ctx["s1"].place(0, cash_cell, Protocol.TILE_RECYCLE_CASH, Protocol.DIR_SOUTH)
	s5.sync_layout()
	var exp_bread: int = s2.create_item("bread", -12000)  # tick 0 过期
	var exp_cake: int = s2.create_item("cake", -24000)    # tick 0 过期
	var near_bread: int = s2.create_item("bread", -9001)  # 剩余 2999 tick → 临期
	var wheat: int = s2.create_item("wheat", 0)
	_steps(ctx, 1) # 处理 tick 0
	eq(s2.get_item(exp_bread)["type"], "recyclable")
	eq(s2.get_item(exp_cake)["type"], "recyclable")
	ok(s5.is_near_expiry(near_bread), "near bread flagged")
	eq(s2.get_item(wheat)["type"], "wheat")
	s2.accept_front = false # 让废料留在出口状态，覆盖 STATE_OUTPUT 存档
	ok(s5.try_accept(0, scrap_cell, exp_bread), "scrap slot")
	_steps(ctx, 10)
	ok(s5.try_accept(0, cash_cell, exp_cake), "cash slot")
	_steps(ctx, 10)
	eq(s5.get_facility_state(0, scrap_cell)["state"], 2, "scrap holding output")
	eq(s5.get_facility_state(0, cash_cell)["state"], 1, "cash processing")
	eq(s5.get_facility_state(0, cash_cell)["progress"], 10)
	var d: Dictionary = s5.to_dict()
	# 经 JSON 字符串往返（模拟存档）
	var j = JSON.parse_string(JSON.stringify(d))
	ok(j is Dictionary, "json roundtrip")
	var ctx2 := _make_ctx()
	var s5b = ctx2["s5"]
	s5b.setup(ctx2["w"])
	ok(s5b.from_dict(j), "from_dict ok")
	eq(str(s5b.to_dict()), str(d), "to_dict/from_dict roundtrip identical")
	# 恢复后继续运行：两个设施都按原状态推进完成
	ctx2["w"].add("S2_belt", s2)
	ctx2["w"].add("S9_economy", ctx["s9"])
	ctx2["w"].add("S1_grid", ctx["s1"])
	var w2 = ctx2["w"]
	w2.tick = ctx["w"].tick
	s2.accept_front = true
	_steps(ctx2, 1)
	ok(s2.accepted.has(exp_bread), "restored held scrap pushed")
	_steps(ctx2, 9)
	not_ok(s2.has_item(exp_cake), "restored cash processing completed")
	eq(ctx["s9"].credits, [1], "credit after restore")
	var stats: Dictionary = s5b.get_recycled_stats()
	eq(stats["recycled_total"], 2)
	eq(stats["recycled_scrap"], 1)
	eq(stats["recycled_cash"], 1)
	eq(stats["cash_total"], 1)
	eq(stats["expired_total"], 2)
	ok(s5b.is_near_expiry(near_bread), "near tracking restored")
	# 非法存档：返回 false 且不破坏现有状态
	var before: Dictionary = s5b.to_dict()
	not_ok(s5b.from_dict({}), "missing facilities rejected")
	not_ok(s5b.from_dict({"facilities": [{"floor": 0, "x": 1}]}), "missing fields rejected")
	not_ok(s5b.from_dict({"facilities": [{"floor": 0, "x": 1, "y": 1, "kind": 99, "dir": 1}]}), "bad kind rejected")
	not_ok(s5b.from_dict({"facilities": [{"floor": 0, "x": 1, "y": 1, "kind": Protocol.TILE_RECYCLE_CASH, "dir": 1, "item": 5, "state": 0}]}), "inconsistent state rejected")
	not_ok(s5b.from_dict({"facilities": [], "origin_types": 5}), "bad origin_types rejected")
	eq(str(s5b.to_dict()), str(before), "failed from_dict leaves state untouched")

func test_s2_missing_or_unimplemented_is_safe() -> void:
	# 完全缺少 S2
	var ctx := _make_ctx(true, false)
	var s5 = ctx["s5"]
	s5.sync_layout()
	ctx["s1"].place(0, Vector2i(1, 1), Protocol.TILE_RECYCLE_CASH, Protocol.DIR_EAST)
	_steps(ctx, 2)
	not_ok(s5.is_near_expiry(12345), "no pool -> false")
	not_ok(s5.try_accept(0, Vector2i(1, 1), 12345), "no pool -> reject")
	eq(s5.get_recycled_stats()["expired_total"], 0)
	# S2 是最小空桩（只有 module_id，没有 ItemPool 方法）
	var ctx2 := _make_ctx(true, false)
	ctx2["w"].add("S2_belt", RefCounted.new())
	ctx2["s1"].place(0, Vector2i(1, 1), Protocol.TILE_RECYCLE_SCRAP, Protocol.DIR_EAST)
	_steps(ctx2, 3)
	not_ok(ctx2["s5"].try_accept(0, Vector2i(1, 1), 12345), "stub S2 -> reject safely")
	eq(ctx2["s5"].get_facility_state(0, Vector2i(1, 1))["kind"], Protocol.TILE_RECYCLE_SCRAP, "facility still tracked")
