extends "res://src/tests/test_base.gd"
## S3 VerticalBelt 测试：入口/出口、上下行速度、三层竖井、出口回压、接收方顺序、事件驱动、存档往返。

const Protocol = preload("res://src/core/protocol.gd")
const Ids = preload("res://src/core/ids.gd")
const SimWorld = preload("res://src/sim/world.gd")

# ------------------------------------------------------------
# 测试桩
# ------------------------------------------------------------

class StubNoop:
	extends "res://src/sim/system_base.gd"
	## 隔离用空壳：顶替并行开发中的其它真实模块。
	var _id: String = ""

	func _init(id: String) -> void:
		_id = id

	func module_id() -> String:
		return _id


class StubPool:
	extends "res://src/sim/system_base.gd"
	## S2_belt 桩：最小 ItemPool + 作为出口对面平面带接收方的 try_accept。
	var _world = null
	var items: Dictionary = {}
	var _next: int = 1
	var accepting: bool = true
	## 非空时只接受这些 Vector3i(floor, x, y) 格（用于测试出口格被拒后交给相邻格）。
	var only_cells: Array = []
	var delivered: Array = []
	var accept_calls: Array = []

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

	func transform_item(id: int, new_type: String) -> bool:
		if not items.has(id):
			return false
		items[id]["type"] = new_type
		return true

	func item_count() -> int:
		return items.size()

	func iter_ids() -> PackedInt32Array:
		var out := PackedInt32Array()
		for k in items.keys():
			out.append(int(k))
		return out

	func try_accept(floor: int, cell: Vector2i, item_id: int) -> bool:
		accept_calls.append({"floor": floor, "cell": cell, "item": item_id})
		if not accepting:
			return false
		if not only_cells.is_empty() and not only_cells.has(Vector3i(floor, cell.x, cell.y)):
			return false
		if not items.has(item_id):
			return false
		items[item_id]["floor"] = floor
		items[item_id]["cell"] = cell
		items[item_id]["pos_milli"] = 0
		delivered.append({"floor": floor, "cell": cell, "item": item_id})
		return true


class StubMachine:
	extends "res://src/sim/system_base.gd"
	## S4_production 桩：try_accept_input。
	var accepting: bool = true
	var calls: Array = []

	func module_id() -> String:
		return "S4_production"

	func try_accept_input(floor: int, cell: Vector2i, item_id: int) -> bool:
		calls.append({"floor": floor, "cell": cell, "item": item_id})
		return accepting


class StubReceiver:
	extends "res://src/sim/system_base.gd"
	## S7_retail / S5_recycle 桩：try_accept。
	var _id: String = ""
	var accepting: bool = true
	var calls: Array = []

	func _init(id: String) -> void:
		_id = id

	func module_id() -> String:
		return _id

	func try_accept(floor: int, cell: Vector2i, item_id: int) -> bool:
		calls.append({"floor": floor, "cell": cell, "item": item_id})
		return accepting


class StubNullReceiver:
	extends "res://src/sim/system_base.gd"
	## try_accept 返回 null：应按“未接收”安全处理。
	var calls: int = 0

	func module_id() -> String:
		return "S7_retail"

	func try_accept(_floor: int, _cell: Vector2i, _item_id: int):
		calls += 1
		return null


# ------------------------------------------------------------
# 辅助
# ------------------------------------------------------------

## 建一个只保留真实 S3 + S1 的世界（其它模块换成空壳），并注入 S2 桩池。
func _make_ctx(floor_count: int, pool_accepting: bool = true) -> Dictionary:
	var w = SimWorld.new(1)
	ok(w.setup("res://src/data"), "world setup failed")
	for i in w.systems.size():
		var s = w.systems[i]
		var mid: String = s.module_id()
		if mid == "S3_vertical_belt" or mid == "S1_grid":
			continue
		var stub := StubNoop.new(mid)
		stub.setup(w)
		w.systems[i] = stub
		w._by_id[mid] = stub
	var grid = w.get_system("S1_grid")
	for _i in range(floor_count - 1):
		ok(grid.add_floor(), "add_floor failed")
	var pool := StubPool.new()
	pool.accepting = pool_accepting
	pool.setup(w)
	w.add_system(pool)
	return {
		"world": w,
		"grid": grid,
		"s3": w.get_system("S3_vertical_belt"),
		"pool": pool,
	}


func _collect_moved(w, out: Array) -> void:
	for e in w.drain_events():
		if e["type"] == Protocol.EVT_ITEM_MOVED:
			out.append(e)


func _place(ctx: Dictionary, floor: int, cell: Vector2i, dir: int) -> bool:
	var ok_place: bool = ctx["grid"].place(floor, cell, Protocol.TILE_VERTICAL_BELT, dir)
	ok(ok_place, "place vertical belt at floor %d cell %s dir %d" % [floor, str(cell), dir])
	return ok_place


func _item_ids(vi: Dictionary) -> Array:
	var out: Array = []
	for e in vi.get("items", []):
		out.append(int(e["item"]))
	return out


func _item_poses(vi: Dictionary) -> Array:
	var out: Array = []
	for e in vi.get("items", []):
		out.append(int(e["pos_milli"]))
	return out


# ------------------------------------------------------------
# 测试
# ------------------------------------------------------------

func test_single_floor_rejects_and_floor_bounds() -> void:
	var ctx := _make_ctx(1)
	var g = ctx["grid"]
	var s3 = ctx["s3"]
	var pool: StubPool = ctx["pool"]
	var w = ctx["world"]
	var c := Vector2i(3, 2)
	# 单层：上下都不存在相邻楼层 → S1 不允许放置
	var chk: Dictionary = g.can_place(0, c, Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP)
	not_ok(bool(chk.get("ok", true)), "single floor cannot place vertical belt up")
	eq(String(chk.get("reason", "")), "no_adjacent_floor", "reason")
	not_ok(g.can_place(0, c, Protocol.TILE_VERTICAL_BELT, Protocol.VERT_DOWN)["ok"], "down also blocked on single floor")
	not_ok(g.place(0, c, Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP), "grid.place must fail")
	var it: int = pool.create_item("wheat", 0)
	# 本模块：不存在的楼层/无垂直带格均拒收，不崩溃
	not_ok(s3.try_accept(0, c, it), "no belt tile -> reject")
	not_ok(s3.try_accept(1, c, it), "nonexistent upper floor -> reject")
	not_ok(s3.try_accept(-1, c, it), "negative floor -> reject")
	not_ok(s3.has_space(0, c), "no tile -> no space")
	eq(s3.get_slot_count(0, c), 0, "slot count 0")
	eq(s3.get_capacity(0, c), 0, "capacity 0 without tile")
	eq(s3.get_vertical_items(0, c), {}, "no vertical items")
	not_ok(s3.has_vertical_belt(0, c), "no belt registered")
	w.step()
	eq(s3.get_slot_count(0, c), 0, "still empty after step")
	# 加层后边界：0F 只能向上，1F 只能向下（由 S1 校验）
	ok(g.add_floor(), "add second floor")
	eq(g.can_place(0, c, Protocol.TILE_VERTICAL_BELT, Protocol.VERT_DOWN)["reason"], "no_adjacent_floor")
	not_ok(g.can_place(1, c, Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP)["ok"], "top floor cannot go up")
	not_ok(s3.try_accept(0, c, it), "still no tile placed -> reject")
	ok(_place(ctx, 0, c, Protocol.VERT_UP), "place 0F up")
	eq(s3.get_capacity(0, c), 4, "v1 capacity is 4")
	ok(s3.has_space(0, c), "has space after placement")
	# 出口层同格 (1, c) 没有垂直带格 → 不能作为入口接收
	not_ok(s3.try_accept(1, c, it), "exit layer cell is not an entry")
	not_ok(s3.try_accept(2, c, it), "floor out of range -> reject")


func test_up_delivery_speed_capacity_and_event() -> void:
	var ctx := _make_ctx(2)
	var g = ctx["grid"]
	var s3 = ctx["s3"]
	var pool: StubPool = ctx["pool"]
	var w = ctx["world"]
	var c := Vector2i(2, 3)
	ok(_place(ctx, 0, c, Protocol.VERT_UP), "place up belt on 0F")
	var vi0: Dictionary = s3.get_vertical_items(0, c)
	eq(int(vi0["count"]), 0, "empty count")
	eq(int(vi0["vertical_dir"]), Protocol.VERT_UP, "vertical_dir up")
	eq(int(vi0["dir"]), Protocol.VERT_UP, "dir alias")
	eq(int(vi0["exit_floor"]), 1, "exit floor is 1F")
	eq(int(vi0["capacity"]), 4, "capacity 4")
	eq(int(vi0["speed_milli"]), 200, "speed 200 milli/tick")
	eq(int(vi0["blocked"]), 0, "not blocked")
	var a: int = pool.create_item("wheat", 0)
	ok(s3.try_accept(0, c, a), "accept at entry floor")
	eq(s3.get_slot_count(0, c), 1, "1 slot used")
	not_ok(s3.has_space(0, c), "entry slot occupied while back item still near entry")
	not_ok(s3.try_accept(0, c, a), "duplicate / entry busy -> reject")
	# 200 毫格/tick：200 → 400 → 600 → 800；第 5 tick 到达出口并交接
	var expected := [200, 400, 600, 800]
	var moved: Array = []
	for i in 4:
		w.step()
		_collect_moved(w, moved)
		var vi: Dictionary = s3.get_vertical_items(0, c)
		eq(int(vi["count"]), 1, "still in transit after step %d" % (i + 1))
		eq(int(vi["items"][0]["item"]), a, "same item in transit")
		eq(int(vi["items"][0]["pos_milli"]), expected[i], "pos after step %d" % (i + 1))
		eq(int(pool.get_item(a).get("pos_milli", -1)), expected[i], "pool item pos synced")
		eq(int(pool.get_item(a).get("floor", -1)), 0, "pool item floor = belt tile floor in transit")
		eq(moved.size(), 0, "no handover before reaching exit")
	eq(pool.delivered.size(), 0, "not delivered after 4 ticks (0.4s)")
	w.step()  # 第 5 tick = 0.5s，恰好 1 格 / 2 格每秒
	_collect_moved(w, moved)
	eq(s3.get_slot_count(0, c), 0, "left belt after 5 ticks")
	eq(int(s3.get_vertical_items(0, c)["count"]), 0, "empty after handover")
	ok(s3.has_space(0, c), "space free again")
	eq(pool.delivered.size(), 1, "delivered to S2 receiver")
	eq(int(pool.delivered[0]["floor"]), 1, "delivered at exit floor 1F")
	eq(pool.delivered[0]["cell"], c, "delivered at same cell")
	eq(int(pool.delivered[0]["item"]), a, "delivered same item")
	eq(moved.size(), 1, "one EVT_ITEM_MOVED on handover")
	var p: Dictionary = moved[0]["payload"]
	eq(int(p["item"]), a, "event item")
	eq(int(p["floor"]), 0, "event floor = belt tile floor")
	eq(p["cell"], c, "event cell")
	eq(int(p["vertical_dir"]), Protocol.VERT_UP, "event vertical_dir")
	ok(int(p["pos_milli"]) >= 0 and int(p["pos_milli"]) <= 999, "event pos_milli in 0..999")


func test_down_delivery() -> void:
	var ctx := _make_ctx(2)
	var g = ctx["grid"]
	var s3 = ctx["s3"]
	var pool: StubPool = ctx["pool"]
	var w = ctx["world"]
	var c := Vector2i(4, 5)
	ok(_place(ctx, 1, c, Protocol.VERT_DOWN), "place down belt on 1F")
	var vi: Dictionary = s3.get_vertical_items(1, c)
	eq(int(vi["vertical_dir"]), Protocol.VERT_DOWN, "vertical_dir down")
	eq(int(vi["exit_floor"]), 0, "exit floor is 0F")
	var a: int = pool.create_item("wheat", 0)
	not_ok(s3.try_accept(0, c, a), "down belt entry is on its own floor 1F")
	ok(s3.try_accept(1, c, a), "accept at 1F")
	var moved: Array = []
	for i in 4:
		w.step()
		_collect_moved(w, moved)
	eq(int(s3.get_vertical_items(1, c)["items"][0]["pos_milli"]), 800, "pos 800 after 4 ticks")
	eq(pool.delivered.size(), 0, "not yet delivered")
	w.step()
	_collect_moved(w, moved)
	eq(s3.get_slot_count(1, c), 0, "left belt after 5 ticks")
	eq(pool.delivered.size(), 1, "delivered to 0F receiver")
	eq(int(pool.delivered[0]["floor"]), 0, "delivered at exit floor 0F")
	eq(pool.delivered[0]["cell"], c, "same cell")
	eq(int(pool.delivered[0]["item"]), a, "same item")
	eq(moved.size(), 1, "one EVT_ITEM_MOVED")
	eq(int(moved[0]["payload"]["vertical_dir"]), Protocol.VERT_DOWN, "event vertical_dir down")
	eq(int(moved[0]["payload"]["floor"]), 1, "event floor = belt tile floor")


func test_three_floor_shaft_up() -> void:
	var ctx := _make_ctx(3)
	var g = ctx["grid"]
	var s3 = ctx["s3"]
	var pool: StubPool = ctx["pool"]
	var w = ctx["world"]
	var c := Vector2i(1, 2)
	ok(_place(ctx, 0, c, Protocol.VERT_UP), "0F up")
	ok(_place(ctx, 1, c, Protocol.VERT_UP), "1F up")
	# 顶楼 2F 同格没有垂直带，由 S2 桩（平面带）接收
	var a: int = pool.create_item("flour", 0)
	ok(s3.try_accept(0, c, a), "accept at 0F")
	var moved: Array = []
	w.step()
	_collect_moved(w, moved)
	for i in 3:
		w.step()
		_collect_moved(w, moved)
	eq(int(s3.get_vertical_items(0, c)["items"][0]["pos_milli"]), 800, "lower segment pos 800 after 4 ticks")
	eq(int(s3.get_vertical_items(1, c)["count"]), 0, "upper segment still empty")
	w.step()  # 第 5 tick：0F 段出口 → 交给 1F 同向段入口
	_collect_moved(w, moved)
	eq(int(s3.get_vertical_items(0, c)["count"]), 0, "left lower segment")
	eq(int(s3.get_vertical_items(1, c)["count"]), 1, "now on upper segment")
	eq(int(s3.get_vertical_items(1, c)["items"][0]["pos_milli"]), 0, "not advanced twice in the same tick")
	eq(_item_ids(s3.get_vertical_items(1, c)), [a], "same item continues")
	eq(pool.delivered.size(), 0, "not yet at top floor")
	eq(moved.size(), 1, "handover to next vertical segment emits EVT_ITEM_MOVED")
	eq(int(moved[0]["payload"]["floor"]), 0, "first handover at 0F segment")
	eq(int(moved[0]["payload"]["vertical_dir"]), Protocol.VERT_UP, "up")
	var seq := [200, 400, 600, 800]
	for i in 4:
		w.step()
		_collect_moved(w, moved)
		eq(int(s3.get_vertical_items(1, c)["items"][0]["pos_milli"]), seq[i], "upper pos step %d" % (i + 1))
	eq(pool.delivered.size(), 0, "not yet delivered after 9 ticks")
	w.step()  # 第 10 tick = 1.0s：两层竖井到达顶楼
	_collect_moved(w, moved)
	eq(pool.delivered.size(), 1, "delivered to top floor after 10 ticks")
	eq(int(pool.delivered[0]["floor"]), 2, "delivered at 2F")
	eq(pool.delivered[0]["cell"], c, "same cell at 2F")
	eq(int(pool.delivered[0]["item"]), a, "same item at 2F")
	eq(s3.get_slot_count(0, c), 0, "lower empty")
	eq(s3.get_slot_count(1, c), 0, "upper empty")
	eq(moved.size(), 2, "one handover per segment")
	eq(int(moved[1]["payload"]["floor"]), 1, "second handover at 1F segment")
	eq(int(moved[1]["payload"]["item"]), a, "second handover item")


func test_three_floor_shaft_down() -> void:
	var ctx := _make_ctx(3)
	var g = ctx["grid"]
	var s3 = ctx["s3"]
	var pool: StubPool = ctx["pool"]
	var w = ctx["world"]
	var c := Vector2i(5, 1)
	ok(_place(ctx, 2, c, Protocol.VERT_DOWN), "2F down")
	ok(_place(ctx, 1, c, Protocol.VERT_DOWN), "1F down")
	var a: int = pool.create_item("cake", 0)
	ok(s3.try_accept(2, c, a), "accept at top floor 2F")
	var moved: Array = []
	for i in 4:
		w.step()
		_collect_moved(w, moved)
	eq(int(s3.get_vertical_items(2, c)["items"][0]["pos_milli"]), 800, "2F segment pos 800")
	w.step()  # 第 5 tick：2F 段出口 → 1F 同向段入口
	_collect_moved(w, moved)
	eq(s3.get_slot_count(2, c), 0, "left 2F segment")
	eq(int(s3.get_vertical_items(1, c)["count"]), 1, "on 1F segment")
	eq(int(s3.get_vertical_items(1, c)["items"][0]["pos_milli"]), 0, "no double advance")
	eq(pool.delivered.size(), 0, "not yet at 0F")
	for i in 4:
		w.step()
		_collect_moved(w, moved)
	eq(pool.delivered.size(), 0, "still in transit after 9 ticks")
	w.step()  # 第 10 tick
	_collect_moved(w, moved)
	eq(pool.delivered.size(), 1, "delivered at 0F after 10 ticks")
	eq(int(pool.delivered[0]["floor"]), 0, "bottom floor 0F")
	eq(pool.delivered[0]["cell"], c, "same cell")
	eq(int(pool.delivered[0]["item"]), a, "same item")
	eq(s3.get_slot_count(1, c), 0, "1F segment empty")
	eq(moved.size(), 2, "two segment handovers")
	eq(int(moved[0]["payload"]["floor"]), 2, "first handover from 2F segment")
	eq(int(moved[1]["payload"]["floor"]), 1, "second handover from 1F segment")
	eq(int(moved[0]["payload"]["vertical_dir"]), Protocol.VERT_DOWN, "down")


func test_slot_capacity_four_items() -> void:
	# 出口被堵状态下精确验证：入口节奏 0→400→塞入、容量 4、第 5 个拒收
	var ctx := _make_ctx(2, false)  # S2 接收方拒收 → 出口堵塞
	var g = ctx["grid"]
	var s3 = ctx["s3"]
	var pool: StubPool = ctx["pool"]
	var w = ctx["world"]
	var c := Vector2i(3, 4)
	ok(_place(ctx, 0, c, Protocol.VERT_UP), "place up belt")
	var a: int = pool.create_item("a", 0)
	ok(s3.try_accept(0, c, a), "t0 accept A at pos 0")
	w.step()  # A 200
	# 队尾仍在入口槽位内（< 250）→ 入口被占，拒收
	var rejected: int = pool.create_item("x", 0)
	not_ok(s3.try_accept(0, c, rejected), "entry slot occupied at tick 1")
	ok(pool.destroy_item(rejected), "discard probe item")
	w.step()  # A 400
	var b: int = pool.create_item("b", 0)
	ok(s3.try_accept(0, c, b), "t2 accept B once A moved past 250")
	eq(s3.get_slot_count(0, c), 2, "2 slots used")
	w.step()  # A 600, B 200
	w.step()  # A 800, B 400
	var cc: int = pool.create_item("c", 0)
	ok(s3.try_accept(0, c, cc), "t4 accept C")
	eq(s3.get_slot_count(0, c), 3, "3 slots used")
	w.step()  # A 1000 blocked, B 600, C 200
	w.step()  # A 1000 blocked, B 750, C 400
	var d: int = pool.create_item("d", 0)
	ok(s3.try_accept(0, c, d), "t6 accept D")
	eq(s3.get_slot_count(0, c), 4, "4 slots used (capacity)")
	eq(s3.get_capacity(0, c), 4, "capacity getter")
	not_ok(s3.has_space(0, c), "full -> no space")
	var e: int = pool.create_item("e", 0)
	not_ok(s3.try_accept(0, c, e), "5th item rejected: capacity is 4")
	eq(_item_ids(s3.get_vertical_items(0, c)), [a, b, cc, d], "front->back order A,B,C,D")
	ok(pool.has_item(e), "rejected item stays untouched in pool")
	eq(pool.delivered.size(), 0, "nothing delivered")


func test_exit_blocked_backpressure_no_loss() -> void:
	var ctx := _make_ctx(2, false)  # 出口对面拒收 → 堵塞
	var g = ctx["grid"]
	var s3 = ctx["s3"]
	var pool: StubPool = ctx["pool"]
	var w = ctx["world"]
	var c := Vector2i(3, 4)
	ok(_place(ctx, 0, c, Protocol.VERT_UP), "place up belt")
	# 下游持续拒收，反复尝试把 4 个物品塞进去
	var accepted_ids: Array = []
	var tries := 0
	while accepted_ids.size() < 4 and tries < 40:
		var id: int = pool.create_item("wheat", w.tick)
		if s3.try_accept(0, c, id):
			accepted_ids.append(id)
		else:
			pool.destroy_item(id)
		w.step()
		tries += 1
	eq(accepted_ids.size(), 4, "4 items can enter over time")
	var extra: int = pool.create_item("extra", 0)
	not_ok(s3.try_accept(0, c, extra), "5th rejected while blocked")
	# 持续堵塞 20 tick：物品不丢、不重叠、不交付
	for i in 20:
		w.step()
		not_ok(s3.try_accept(0, c, extra), "still rejected while blocked (tick %d)" % i)
	eq(pool.delivered.size(), 0, "blocked exit delivers nothing")
	eq(s3.get_slot_count(0, c), 4, "still holds 4 items")
	for id in accepted_ids:
		ok(pool.has_item(id), "in-transit item not destroyed")
	ok(pool.has_item(extra), "rejected item untouched")
	var vi: Dictionary = s3.get_vertical_items(0, c)
	ok(bool(vi["blocked"]), "blocked flag reported")
	eq(int(vi["count"]), 4, "count 4")
	eq(_item_poses(vi), [999, 750, 500, 250], "queue packed behind exit at 250 spacing")
	eq(_item_ids(vi), accepted_ids, "FIFO order preserved under backpressure")
	# 下游恢复：回压解除，按序交付，不丢不重
	pool.accepting = true
	var moved: Array = []
	var steps := 0
	while s3.get_slot_count(0, c) > 0 and steps < 40:
		var cur: Array = s3.get_vertical_items(0, c)["items"]
		for k in range(1, cur.size()):
			ok(int(cur[k - 1]["pos_milli"]) - int(cur[k]["pos_milli"]) >= 249, "spacing preserved at step %d" % steps)
		w.step()
		_collect_moved(w, moved)
		steps += 1
	eq(s3.get_slot_count(0, c), 0, "drained after downstream unblocks")
	eq(pool.delivered.size(), 4, "all 4 delivered")
	for i in 4:
		eq(int(pool.delivered[i]["item"]), int(accepted_ids[i]), "FIFO delivery order %d" % i)
		eq(int(pool.delivered[i]["floor"]), 1, "delivered at 1F")
		eq(pool.delivered[i]["cell"], c, "same cell")
		ok(pool.has_item(int(accepted_ids[i])), "delivered item still in pool")
	eq(moved.size(), 4, "4 handover events")
	not_ok(bool(s3.get_vertical_items(0, c)["blocked"]), "blocked cleared after drain")
	ok(s3.has_space(0, c), "space available again")


func test_vertical_preferred_over_flat_receiver() -> void:
	# 出口层同坐标既有同向垂直带又有可接收的平面带桩时，优先交给垂直带继续
	var ctx := _make_ctx(3, true)
	var g = ctx["grid"]
	var s3 = ctx["s3"]
	var pool: StubPool = ctx["pool"]
	var w = ctx["world"]
	var c := Vector2i(2, 2)
	ok(_place(ctx, 0, c, Protocol.VERT_UP), "0F up")
	ok(_place(ctx, 1, c, Protocol.VERT_UP), "1F up")
	var a: int = pool.create_item("wheat", 0)
	ok(s3.try_accept(0, c, a), "accept at 0F")
	for i in 5:
		w.step()
	eq(pool.delivered.size(), 0, "vertical continuation wins over S2 at 1F")
	eq(pool.accept_calls.size(), 0, "S2 receiver not even tried while vertical accepts")
	eq(int(s3.get_vertical_items(1, c)["count"]), 1, "item continued on 1F segment")
	# 顶层 2F 无垂直带 → 才交给平面带
	for i in 5:
		w.step()
	eq(pool.delivered.size(), 1, "delivered to flat belt at 2F")
	eq(int(pool.delivered[0]["floor"]), 2, "2F")
	eq(int(pool.delivered[0]["item"]), a, "same item")


func test_delivery_receiver_order_and_null_safety() -> void:
	var ctx := _make_ctx(2, false)  # S2 拒收，由后续接收方逐级兜底
	var g = ctx["grid"]
	var s3 = ctx["s3"]
	var pool: StubPool = ctx["pool"]
	var w = ctx["world"]
	var c := Vector2i(2, 2)
	ok(_place(ctx, 0, c, Protocol.VERT_UP), "place up belt")
	var machine := StubMachine.new()
	machine.accepting = true
	machine.setup(w)
	w.add_system(machine)
	var s7 := StubReceiver.new("S7_retail")
	s7.accepting = true
	s7.setup(w)
	w.add_system(s7)
	var s5 := StubReceiver.new("S5_recycle")
	s5.accepting = true
	s5.setup(w)
	w.add_system(s5)

	# 1) S2 拒收 → S4 机器接收（优先于 S7/S5）
	var a: int = pool.create_item("wheat", 0)
	ok(s3.try_accept(0, c, a), "accept a")
	for i in 5:
		w.step()
	eq(pool.accept_calls.size(), 1, "S2 tried first")
	eq(int(pool.accept_calls[0]["floor"]), 1, "S2 called with exit floor")
	eq(pool.accept_calls[0]["cell"], c, "S2 called with target cell")
	eq(machine.calls.size(), 1, "S4 tried after S2 rejects")
	eq(int(machine.calls[0]["floor"]), 1, "S4 gets exit floor")
	eq(machine.calls[0]["cell"], c, "S4 gets target cell")
	eq(int(machine.calls[0]["item"]), a, "S4 gets item")
	eq(s7.calls.size(), 0, "S7 not called once S4 accepts")
	eq(s5.calls.size(), 0, "S5 not called once S4 accepts")
	eq(s3.get_slot_count(0, c), 0, "left belt")

	# 2) S4 拒收 → S7 货架接收（优先于 S5）
	machine.accepting = false
	s7.accepting = true
	s5.accepting = false
	var b: int = pool.create_item("bread", 0)
	ok(s3.try_accept(0, c, b), "accept b")
	for i in 5:
		w.step()
	eq(machine.calls.size(), 2, "S4 tried and rejected")
	eq(s7.calls.size(), 1, "S7 accepts")
	eq(int(s7.calls[0]["floor"]), 1, "S7 exit floor")
	eq(s7.calls[0]["cell"], c, "S7 target cell")
	eq(int(s7.calls[0]["item"]), b, "S7 item")
	eq(s5.calls.size(), 0, "S5 not called once S7 accepts")
	eq(s3.get_slot_count(0, c), 0, "left belt")

	# 3) S4/S7 拒收 → S5 回收接收
	machine.accepting = false
	s7.accepting = false
	s5.accepting = true
	var d: int = pool.create_item("recyclable", 0)
	ok(s3.try_accept(0, c, d), "accept d")
	for i in 5:
		w.step()
	eq(s5.calls.size(), 1, "S5 accepts as last fallback")
	eq(int(s5.calls[0]["floor"]), 1, "S5 exit floor")
	eq(s5.calls[0]["cell"], c, "S5 target cell")
	eq(int(s5.calls[0]["item"]), d, "S5 item")
	eq(s3.get_slot_count(0, c), 0, "left belt")

	# 4) 全部拒收 → 停在出口回压，等待恢复
	s5.accepting = false
	var e: int = pool.create_item("wheat", 0)
	ok(s3.try_accept(0, c, e), "accept e")
	for i in 5:
		w.step()
	eq(s3.get_slot_count(0, c), 1, "nobody accepts -> stays at exit")
	eq(int(s3.get_vertical_items(0, c)["items"][0]["pos_milli"]), 999, "held at exit")
	eq(int(s3.get_vertical_items(0, c)["items"][0]["item"]), e, "same item held")
	ok(bool(s3.get_vertical_items(0, c)["blocked"]), "blocked")
	s5.accepting = true
	w.step()
	eq(s3.get_slot_count(0, c), 0, "delivered as soon as a receiver opens")
	eq(int(s5.calls[s5.calls.size() - 1]["item"]), e, "S5 got delayed item")


func test_receiver_returning_null_or_missing_is_safe() -> void:
	var ctx := _make_ctx(2, false)
	var g = ctx["grid"]
	var s3 = ctx["s3"]
	var pool: StubPool = ctx["pool"]
	var w = ctx["world"]
	var c := Vector2i(1, 4)
	ok(_place(ctx, 0, c, Protocol.VERT_UP), "place up belt")
	var null_rx := StubNullReceiver.new()
	null_rx.setup(w)
	w.add_system(null_rx)  # 覆盖 S7_retail：try_accept 返回 null
	var a: int = pool.create_item("wheat", 0)
	ok(s3.try_accept(0, c, a), "accept a")
	for i in 6:
		w.step()
	ok(null_rx.calls >= 1, "null-returning receiver was tried")
	eq(s3.get_slot_count(0, c), 1, "null result treated as reject; item kept")
	eq(pool.delivered.size(), 0, "S2 still rejecting")
	# S4/S5 为无方法的空壳 → 安全跳过，无崩溃；拆除全部接收方后仍能接收与推进
	w._by_id.erase("S4_production")
	w._by_id.erase("S5_recycle")
	w._by_id.erase("S7_retail")
	for i in 3:
		w.step()
	eq(s3.get_slot_count(0, c), 1, "still held at exit without any receiver")
	eq(int(s3.get_vertical_items(0, c)["items"][0]["item"]), a, "item not lost")


func test_no_item_pool_graceful() -> void:
	var ctx := _make_ctx(2)
	var g = ctx["grid"]
	var s3 = ctx["s3"]
	var w = ctx["world"]
	var c := Vector2i(1, 1)
	ok(_place(ctx, 0, c, Protocol.VERT_UP), "place up belt")
	# 模拟 S2 尚未落地：移除 S2_belt 以及其它接收方
	w._by_id.erase("S2_belt")
	w._by_id.erase("S4_production")
	w._by_id.erase("S7_retail")
	w._by_id.erase("S5_recycle")
	ok(s3.try_accept(0, c, 424242), "accepts without ItemPool (no crash)")
	for i in 5:
		w.step()
	eq(s3.get_slot_count(0, c), 1, "no receiver -> item waits at exit")
	eq(int(s3.get_vertical_items(0, c)["items"][0]["pos_milli"]), 999, "held at exit")
	ok(bool(s3.get_vertical_items(0, c)["blocked"]), "backpressured")
	w.step()
	eq(s3.get_slot_count(0, c), 1, "no loss, no crash on further ticks")


func test_events_after_drain_rotate_remove() -> void:
	var ctx := _make_ctx(3)
	var g = ctx["grid"]
	var s3 = ctx["s3"]
	var pool: StubPool = ctx["pool"]
	var w = ctx["world"]
	var c1 := Vector2i(1, 1)
	var c2 := Vector2i(3, 3)
	var c3 := Vector2i(4, 2)
	var c4 := Vector2i(5, 3)
	ok(_place(ctx, 0, c1, Protocol.VERT_UP), "place belt c1")
	w.step()
	w.drain_events()  # 模拟 view 消费事件并把队列换成新数组
	ok(s3.has_vertical_belt(0, c1), "registration survives drain")
	ok(_place(ctx, 0, c2, Protocol.VERT_UP), "place belt c2 into fresh event array")
	w.step()
	ok(s3.has_vertical_belt(0, c2), "event on fresh array after drain is picked up")
	ok(s3.has_vertical_belt(0, c1), "old registration kept")
	# 不 drain 连续放置：增量处理（同向续接竖井）
	ok(g.place(1, c1, Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP), "place 1F c1 up")
	ok(g.place(1, c2, Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP), "place 1F c2 up")
	w.step()
	ok(s3.has_vertical_belt(1, c1), "1F c1 registered")
	ok(s3.has_vertical_belt(1, c2), "1F c2 registered")
	# 旋转：1F c3 UP -> DOWN（S1 发 TILE_PLACED，dir=VERT_DOWN）；0F c3 为空，竖井可反向
	ok(_place(ctx, 1, c3, Protocol.VERT_UP), "place 1F c3 up")
	w.step()
	ok(g.rotate(1, c3), "rotate 1F c3 to DOWN")
	w.step()
	var vi3: Dictionary = s3.get_vertical_items(1, c3)
	eq(int(vi3["vertical_dir"]), Protocol.VERT_DOWN, "rotation reflected")
	eq(int(vi3["exit_floor"]), 0, "exit floor now 0F")
	# 旋转保留在途物品：1F c4（UP）上的物品随旋转改为下行，最终从 0F 出口交接，不丢失
	ok(_place(ctx, 1, c4, Protocol.VERT_UP), "place 1F c4 up")
	w.step()
	var a: int = pool.create_item("wheat", 0)
	ok(s3.try_accept(1, c4, a), "accept on 1F c4 up belt")
	w.step()
	w.step()
	eq(int(s3.get_vertical_items(1, c4)["items"][0]["pos_milli"]), 400, "in transit pos 400")
	ok(g.rotate(1, c4), "rotate 1F c4 to DOWN (keeps in-flight items)")
	w.step()
	eq(int(s3.get_vertical_items(1, c4)["vertical_dir"]), Protocol.VERT_DOWN, "dir updated with items aboard")
	eq(s3.get_slot_count(1, c4), 1, "in-flight item kept across rotation")
	eq(_item_ids(s3.get_vertical_items(1, c4)), [a], "same item kept")
	for i in 3:
		w.step()
	eq(s3.get_slot_count(1, c4), 0, "delivered toward new exit floor")
	eq(pool.delivered.size(), 1, "item delivered not lost")
	eq(int(pool.delivered[0]["floor"]), 0, "delivered at 0F (new exit)")
	eq(int(pool.delivered[0]["item"]), a, "same item")
	# 同竖井反向：0F c1 UP 在上时，1F c1 不能转成 DOWN（S1 拒绝，方向保持 UP）
	not_ok(g.rotate(1, c1), "rotate 1F c1 to DOWN conflicts with the 0F UP segment")
	eq(g.get_dir(1, c1), Protocol.VERT_UP, "1F c1 dir stays UP")
	# 拆除：先拆掉 1F c2 的上段（没有在途物品），再拆 0F c2 → 在途物品被交接给出口侧接收方，不销毁；槽位记录被移除
	ok(g.remove(1, c2), "remove the upper 1F c2 segment (no items aboard)")
	var b: int = pool.create_item("flour", 0)
	ok(s3.try_accept(0, c2, b), "accept b on 0F c2")
	w.step()
	eq(s3.get_slot_count(0, c2), 1, "b in transit")
	ok(g.remove(0, c2), "remove 0F c2 belt")
	w.step()
	not_ok(s3.has_vertical_belt(0, c2), "record removed on tile_removed")
	eq(s3.get_slot_count(0, c2), 0, "slot count 0 after removal")
	eq(s3.get_vertical_items(0, c2), {}, "no vertical items after removal")
	ok(pool.has_item(b), "evicted item not destroyed")
	eq(pool.delivered.size(), 2, "evicted item handed to exit-side receiver")
	eq(int(pool.delivered[1]["floor"]), 1, "evicted to exit floor 1F")
	eq(pool.delivered[1]["cell"], c2, "same cell")
	eq(int(pool.delivered[1]["item"]), b, "same item")
	var probe: int = pool.create_item("x", 0)
	not_ok(s3.try_accept(0, c2, probe), "removed cell rejects")
	not_ok(s3.has_space(0, c2), "removed cell has no space")

## 出口格本身不是接收方（竖井对应格：空或垂直带）时，物品交给出口层相邻四格（N/E/S/W 顺序）的接收方。
func test_exit_hands_off_to_adjacent_cell_when_exit_is_reserved() -> void:
	var ctx := _make_ctx(2)
	var g = ctx["grid"]
	var s3 = ctx["s3"]
	var pool: StubPool = ctx["pool"]
	var w = ctx["world"]
	var c := Vector2i(4, 4)
	ok(_place(ctx, 0, c, Protocol.VERT_UP), "place up belt at 0F")
	# 出口层同格 (1F c) 是竖井对应格（空）：只让东邻 (1F c+E) 接收
	var east: Vector2i = c + Vector2i(1, 0)
	pool.only_cells = [Vector3i(1, east.x, east.y)]
	var a: int = pool.create_item("wheat", 0)
	ok(s3.try_accept(0, c, a), "accept at 0F")
	for i in 4:
		w.step()
	eq(pool.delivered.size(), 0, "not delivered before reaching the exit")
	w.step()
	eq(pool.delivered.size(), 1, "delivered after 5 ticks")
	eq(int(pool.delivered[0]["floor"]), 1, "delivered on the exit floor")
	eq(pool.delivered[0]["cell"], east, "delivered to the adjacent cell, not the shaft cell")
	eq(int(pool.delivered[0]["item"]), a, "same item")
	# 同格先试（被拒）再按 N/E/S/W 试相邻格
	ok(pool.accept_calls.size() >= 2, "same-cell receiver tried first")
	eq(pool.accept_calls[0]["cell"], c, "first try is the exit cell itself")
	eq(pool.accept_calls[1]["cell"], Vector2i(c.x, c.y - 1), "then neighbours in N/E/S/W order (north first)")
	# 相邻格都不接收 → 物品停在出口回压，不丢失
	pool.only_cells = [Vector3i(1, 99, 99)]
	pool.delivered.clear()
	var b: int = pool.create_item("flour", 0)
	ok(s3.try_accept(0, c, b), "accept b")
	for i in 8:
		w.step()
	eq(pool.delivered.size(), 0, "nothing delivered when no neighbour accepts")
	eq(s3.get_slot_count(0, c), 1, "item held at the exit (backpressure)")
	eq(int(s3.get_vertical_items(0, c)["items"][0]["item"]), b, "held item is b")
	ok(bool(s3.get_vertical_items(0, c)["blocked"]), "blocked flag")
	# 放开东邻后立即交付
	pool.only_cells = [Vector3i(1, east.x, east.y)]
	w.step()
	eq(pool.delivered.size(), 1, "delivered once the adjacent belt frees up")
	eq(pool.delivered[0]["cell"], east, "to the east neighbour")
	eq(int(pool.delivered[0]["item"]), b, "b delivered")

func test_save_roundtrip_and_invalid_dicts() -> void:
	var ctx := _make_ctx(3)
	var g = ctx["grid"]
	var s3 = ctx["s3"]
	var pool: StubPool = ctx["pool"]
	var w = ctx["world"]
	var c := Vector2i(2, 2)
	ok(_place(ctx, 0, c, Protocol.VERT_UP), "0F up")
	ok(_place(ctx, 1, c, Protocol.VERT_UP), "1F up")
	var a: int = pool.create_item("wheat", 0)
	ok(s3.try_accept(0, c, a), "accept a")
	w.step()
	w.step()  # a 到 400
	var b: int = pool.create_item("flour", 0)
	ok(s3.try_accept(0, c, b), "accept b")
	w.step()  # a 600, b 200
	w.step()  # a 800, b 400
	w.step()  # 第 5 tick：a 交接到上层段（pos 0），b 在下层段 600
	eq(_item_ids(s3.get_vertical_items(0, c)), [b], "lower segment holds b")
	eq(_item_poses(s3.get_vertical_items(0, c)), [600], "b at 600")
	eq(_item_ids(s3.get_vertical_items(1, c)), [a], "upper segment holds a")
	eq(_item_poses(s3.get_vertical_items(1, c)), [0], "a at 0")
	var d: Dictionary = s3.to_dict()
	eq(int(d.get("version", -1)), 1, "save version")
	eq((d["segments"] as Array).size(), 2, "two segments saved")
	# 经 JSON 序列化/反序列化（数字变成 float）后仍可还原
	var json_text: String = JSON.stringify(d)
	ok(json_text != "", "to_dict is JSON serializable")
	var parsed = JSON.parse_string(json_text)
	ok(parsed is Dictionary, "JSON parse back to Dictionary")
	var ctx2 := _make_ctx(3)
	var s3b = ctx2["s3"]
	var pool2: StubPool = ctx2["pool"]
	var w2 = ctx2["world"]
	# 让桩池生成与存档中一致的商品 ID
	var a2: int = pool2.create_item("wheat", 0)
	var b2: int = pool2.create_item("flour", 0)
	eq(a2, a, "stub ids deterministic (a)")
	eq(b2, b, "stub ids deterministic (b)")
	ok(s3b.from_dict(parsed), "from_dict accepts JSON-roundtripped save")
	eq(str(s3b.to_dict()), str(d), "to_dict identical after restore (in-flight items intact)")
	# 非法存档：返回 false 且不留下半截状态
	not_ok(s3b.from_dict({}), "missing segments rejected")
	not_ok(s3b.from_dict({"segments": "bad"}), "non-array segments rejected")
	not_ok(s3b.from_dict({"segments": [{"floor": 0, "x": 2, "y": 2, "dir": 7, "items": []}]}), "bad dir rejected")
	not_ok(s3b.from_dict({"segments": [{"floor": 0, "x": 2, "y": 2, "dir": 0, "items": [
		{"item": 1, "pos": 0}, {"item": 2, "pos": 0}, {"item": 3, "pos": 0}, {"item": 4, "pos": 0}, {"item": 5, "pos": 0}]}]}), "over capacity rejected")
	not_ok(s3b.from_dict({"segments": [{"floor": 0, "x": 2, "y": 2, "dir": 0, "items": [{"item": 1, "pos": -5}]}]}), "negative pos rejected")
	not_ok(s3b.from_dict({"segments": [{"floor": 0, "x": 2, "y": 2, "dir": 0, "items": [{"item": 0, "pos": 100}]}]}), "invalid item id rejected")
	# 第一段合法、第二段非法 → 整份拒绝，旧状态保持不变
	not_ok(s3b.from_dict({"segments": [
		{"floor": 0, "x": 1, "y": 1, "dir": 0, "items": []},
		{"floor": 5, "x": 1, "y": 1, "dir": 1, "items": [{"item": 99, "pos": 4000}]},
	]}), "second bad segment rejects whole save")
	eq(str(s3b.to_dict()), str(d), "failed from_dict leaves state untouched")
	# 恢复后继续推进：与原世界行为一致
	var moved1: Array = []
	var moved2: Array = []
	var steps := 0
	while (s3.get_slot_count(0, c) > 0 or s3.get_slot_count(1, c) > 0) and steps < 30:
		w.step()
		_collect_moved(w, moved1)
		w2.step()
		_collect_moved(w2, moved2)
		steps += 1
	eq(steps, 7, "remaining traversal takes identical ticks")
	eq(str(s3b.to_dict()), str(s3.to_dict()), "states identical after continuing")
	eq(pool2.delivered.size(), 2, "both items delivered after restore")
	eq(pool.delivered.size(), 2, "both items delivered in original")
	for i in 2:
		eq(int(pool2.delivered[i]["floor"]), int(pool.delivered[i]["floor"]), "delivery floor %d matches" % i)
		eq(pool2.delivered[i]["cell"], pool.delivered[i]["cell"], "delivery cell %d matches" % i)
		eq(int(pool2.delivered[i]["item"]), int(pool.delivered[i]["item"]), "delivery item %d matches" % i)
	eq(int(pool.delivered[0]["floor"]), 2, "a reached top floor 2F")
	eq(int(pool.delivered[1]["floor"]), 2, "b reached top floor 2F")
	eq(moved2.size(), 3, "handovers after restore: b->upper, a->top, b->top")
	eq(moved1.size(), 4, "original also had the pre-save a->upper handover")


func test_world_save_roundtrip_restores_grid_and_s3() -> void:
	var ctx := _make_ctx(2)
	var g = ctx["grid"]
	var s3 = ctx["s3"]
	var pool: StubPool = ctx["pool"]
	var w = ctx["world"]
	var c := Vector2i(6, 4)
	ok(_place(ctx, 0, c, Protocol.VERT_UP), "place up belt")
	var a: int = pool.create_item("wheat", 0)
	ok(s3.try_accept(0, c, a), "accept a")
	w.step()
	w.step()  # pos 400
	var snap: Dictionary = w.to_dict()
	var ctx2 := _make_ctx(2)
	var w2 = ctx2["world"]
	var s3b = ctx2["s3"]
	var pool2: StubPool = ctx2["pool"]
	ok(pool2.create_item("wheat", 0) == a, "stub id matches")
	ok(w2.from_dict(snap), "world.from_dict succeeds")
	eq(str(s3b.to_dict()), str(s3.to_dict()), "S3 state restored through SimWorld")
	eq(int(s3b.get_vertical_items(0, c)["items"][0]["pos_milli"]), 400, "in-flight pos restored")
	eq(int(ctx2["grid"].get_kind(0, c)), Protocol.TILE_VERTICAL_BELT, "grid tile restored")
	eq(int(ctx2["grid"].get_dir(0, c)), Protocol.VERT_UP, "grid dir restored")
	for i in 6:
		w.step()
		w2.step()
	eq(pool.delivered.size(), 1, "original delivered once")
	eq(pool2.delivered.size(), 1, "restored world delivered once")
	eq(int(pool2.delivered[0]["floor"]), 1, "restored delivery at 1F")
	eq(int(pool2.delivered[0]["item"]), a, "restored delivery same item")
	eq(str(s3b.to_dict()), str(s3.to_dict()), "states identical after continuing")
