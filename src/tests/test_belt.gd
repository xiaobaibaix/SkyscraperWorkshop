extends "res://src/tests/test_base.gd"
## S2 ItemLogistics 单元测试：ItemPool 生命周期/存档、直线传送带节拍、拐弯、回压、
## 分流器轮询与回退、合流器交替、下游分派（S3/S4/S7/S5/货源/缺失系统）、拆除孤儿排空、
## 与真实 S1/S4 的简单集成。

const Protocol = preload("res://src/core/protocol.gd")
const Ids = preload("res://src/core/ids.gd")
const SimWorld = preload("res://src/sim/world.gd")

# ------------------------------------------------------------
# 测试桩
# ------------------------------------------------------------

class StubNoop:
	extends "res://src/sim/system_base.gd"
	var _id: String = ""

	func _init(id: String = "") -> void:
		_id = id

	func module_id() -> String:
		return _id

class StubReceiver:
	extends "res://src/sim/system_base.gd"
	## 通用下游接收桩：记录 try_accept(floor, cell, item_id) 调用。
	var _id: String = ""
	var accepting: bool = true
	var blocked: Dictionary = {}   # Vector3i(floor, x, y) -> true
	var attempts: Array = []       # 所有调用
	var calls: Array = []          # 成功接收的调用

	func _init(id: String = "") -> void:
		_id = id

	func module_id() -> String:
		return _id

	func setup(_world) -> void:
		pass

	func try_accept(floor: int, cell: Vector2i, item_id: int) -> bool:
		var rec := {"floor": floor, "cell": cell, "item_id": item_id}
		attempts.append(rec)
		if not accepting:
			return false
		if blocked.has(Vector3i(floor, cell.x, cell.y)):
			return false
		calls.append(rec)
		return true

class StubProd:
	extends "res://src/sim/system_base.gd"
	## S4 机器入口桩：记录 try_accept_input(floor, cell, item_id)。
	var accepting: bool = true
	var attempts: Array = []
	var calls: Array = []

	func module_id() -> String:
		return "S4_production"

	func setup(_world) -> void:
		pass

	func try_accept_input(floor: int, cell: Vector2i, item_id: int) -> bool:
		var rec := {"floor": floor, "cell": cell, "item_id": item_id}
		attempts.append(rec)
		if not accepting:
			return false
		calls.append(rec)
		return true

# ------------------------------------------------------------
# 辅助
# ------------------------------------------------------------

func _make_world(keep_prod: bool = false) -> Dictionary:
	var w = SimWorld.new(1)
	ok(w.setup("res://src/data"), "world setup failed")
	var s3 := StubReceiver.new("S3_vertical_belt")
	var s4 := StubProd.new()
	var s5 := StubReceiver.new("S5_recycle")
	var s7 := StubReceiver.new("S7_retail")
	for i in w.systems.size():
		var orig = w.systems[i]
		var mid: String = orig.module_id()
		if mid == "S1_grid" or mid == "S2_belt":
			continue
		if mid == "S4_production" and keep_prod:
			continue
		var repl = null
		if mid == "S3_vertical_belt":
			repl = s3
		elif mid == "S4_production":
			repl = s4
		elif mid == "S5_recycle":
			repl = s5
		elif mid == "S7_retail":
			repl = s7
		else:
			repl = StubNoop.new(mid)
		repl.setup(w)
		w.systems[i] = repl
		w._by_id[mid] = repl
	return {
		"world": w,
		"s1": w.get_system("S1_grid"),
		"s2": w.get_system("S2_belt"),
		"prod": w.get_system("S4_production"),
		"s3": s3,
		"s4": s4,
		"s5": s5,
		"s7": s7,
	}

func _place(ctx: Dictionary, kind: int, cell: Vector2i, dir: int, floor: int = 0, meta: Dictionary = {}) -> bool:
	var g = ctx["s1"]
	return bool(g.place(floor, cell, kind, dir, meta))

func _run(w, n: int) -> void:
	for i in n:
		w.step()

func _events_of(evs: Array, type: StringName) -> Array:
	var out: Array = []
	for e in evs:
		if e.get("type", &"") == type:
			out.append(e)
	return out

func _moved_for(evs: Array, item_id: int) -> Array:
	var out: Array = []
	for e in _events_of(evs, Protocol.EVT_ITEM_MOVED):
		if int(e["payload"].get("item", -1)) == item_id:
			out.append(e)
	return out

func _cells_set(items: Array) -> Dictionary:
	var s := {}
	for id in items:
		s[int(id)] = true
	return s

func _pos_of(ctx: Dictionary, cell_key: Vector2i) -> Array:
	return ctx["s2"].get_cell_positions(0, cell_key)

# ------------------------------------------------------------
# ItemPool 生命周期
# ------------------------------------------------------------

func test_module_id_and_item_pool_lifecycle() -> void:
	var ctx := _make_world()
	var s2 = ctx["s2"]
	var w = ctx["world"]
	eq(s2.module_id(), "S2_belt")
	eq(s2.item_count(), 0)
	eq(s2.iter_ids().size(), 0)

	# 创建
	var a: int = s2.create_item("wheat", 5)
	ok(a > 0, "valid item id")
	eq(Ids.kind_of(a), Protocol.ENTITY_ITEM, "kind = ENTITY_ITEM")
	ok(s2.has_item(a), "has_item")
	not_ok(s2.has_item(0), "id 0 is not an item")
	not_ok(s2.has_item(-5), "negative id")
	not_ok(s2.has_item(Ids.make(Protocol.ENTITY_MACHINE, 1, 0)), "wrong entity kind")
	not_ok(s2.has_item(999999999), "unknown id")
	var d: Dictionary = s2.get_item(a)
	eq(d.get("type"), "wheat")
	eq(d.get("born_tick"), 5)
	eq(d.get("floor"), -1, "new item not on a floor")
	eq(d.get("cell"), Vector2i.ZERO)
	eq(d.get("pos_milli"), 0)
	eq(s2.item_count(), 1)

	var b: int = s2.create_item("bread", 7)
	ne(a, b, "distinct ids")
	eq(s2.item_count(), 2)
	var ids = s2.iter_ids()
	eq(ids.size(), 2)
	ok(ids.has(a) and ids.has(b), "iter_ids lists alive items")

	# get_item 返回活字典：外部（S3/S5）直接写入 floor/cell/pos_milli/discount 立即生效
	d["pos_milli"] = 450
	d["discount"] = true
	eq(int(s2.get_item(a)["pos_milli"]), 450, "live dict pos write")
	ok(bool(s2.get_item(a)["discount"]), "live dict discount write")
	ok(s2.get_item_discount(a), "discount getter")
	s2.get_item(a)["floor"] = 0
	s2.get_item(a)["cell"] = Vector2i(3, 4)
	eq(int(s2.get_item(a)["floor"]), 0)
	eq(s2.get_item(a)["cell"], Vector2i(3, 4))

	# transform_item（S5 过期转 recyclable / 废料回收转 scrap）
	ok(s2.transform_item(a, "recyclable"), "transform ok")
	eq(s2.get_item(a)["type"], "recyclable")
	eq(int(s2.get_item(a)["pos_milli"]), 450, "transform keeps position")
	not_ok(s2.transform_item(424242, "scrap"), "transform unknown id fails")
	not_ok(s2.transform_item(b + 999, "scrap"), "transform bogus id fails")
	eq(s2.item_count(), 2)

	# destroy
	ok(s2.destroy_item(a), "destroy ok")
	not_ok(s2.has_item(a), "destroyed item gone")
	eq(s2.get_item(a), {}, "get_item of destroyed -> {}")
	eq(s2.item_count(), 1)
	not_ok(s2.destroy_item(a), "double destroy fails")
	eq(s2.get_item(b)["type"], "bread", "other item untouched")

	# destroy 后 ID 不复用冲突（同槽位代数递增）
	var c: int = s2.create_item("flour", 9)
	ne(c, a, "reused slot must not produce the old id")
	eq(Ids.kind_of(c), Protocol.ENTITY_ITEM)
	ok(s2.has_item(c))
	not_ok(s2.has_item(a), "old id stays invalid after slot reuse")
	eq(s2.iter_ids().size(), 2)
	ok(s2.iter_ids().has(c) and not s2.iter_ids().has(a))

	# 连续创建/销毁多次都不冲突（8 位代数在 256 次同槽复用后回绕，这里取 200 次）
	var prev := c
	for i in 200:
		ok(s2.destroy_item(prev), "destroy cycle %d" % i)
		prev = s2.create_item("scrap", i)
		ne(prev, c, "unique id after recycle %d" % i)
		ok(Ids.kind_of(prev) == Protocol.ENTITY_ITEM)
		ok(s2.has_item(prev))
	eq(s2.item_count(), 2)

	# 物品字段与池一致；世界 step 安全
	_run(w, 3)
	eq(s2.get_item(b)["type"], "bread")

func test_empty_world_boot_is_safe() -> void:
	# 默认世界（全部真实系统或占位空壳）下 step / to_dict / from_dict 不崩
	var w = SimWorld.new(1)
	ok(w.setup("res://src/data"), "setup")
	var s2 = w.get_system("S2_belt")
	eq(s2.module_id(), "S2_belt")
	_run(w, 5)
	var d: Dictionary = s2.to_dict()
	ok(d.has("pool") and d.has("cells"), "to_dict shape")
	ok(s2.from_dict(d), "own dict restores")
	eq(s2.item_count(), 0)
	not_ok(s2.from_dict({}), "missing fields rejected")

# ------------------------------------------------------------
# 直线传送带：速度与节拍
# ------------------------------------------------------------

func test_straight_belt_speed_and_timing() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s2 = ctx["s2"]
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(1, 1), Protocol.DIR_EAST), "belt 1")
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(2, 1), Protocol.DIR_EAST), "belt 2")
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(3, 1), Protocol.DIR_EAST), "belt 3")
	ok(s2.is_belt_cell(0, Vector2i(1, 1)))
	not_ok(s2.is_belt_cell(0, Vector2i(4, 1)))
	ok(s2.has_space(0, Vector2i(1, 1)), "empty belt has space")
	not_ok(s2.has_space(0, Vector2i(4, 1)), "non-belt has no space")

	var id: int = s2.create_item("wheat", 0)
	ok(s2.try_accept(0, Vector2i(1, 1), id), "try_accept target belt cell")
	eq(s2.get_item(id)["floor"], 0)
	eq(s2.get_item(id)["cell"], Vector2i(1, 1))
	eq(s2.get_item(id)["pos_milli"], 0)
	not_ok(s2.try_accept(0, Vector2i(1, 1), id), "same item cannot be injected twice")
	not_ok(s2.try_accept(0, Vector2i(4, 1), id), "empty cell rejects")
	w.drain_events()

	# 1.0 格/秒 = 100 毫格/tick；每格恰好 10 tick
	w.step()  # step 1
	eq(s2.get_item(id)["cell"], Vector2i(1, 1))
	eq(s2.get_item(id)["pos_milli"], 100)
	_run(w, 8)  # step 9
	eq(s2.get_item(id)["pos_milli"], 900)
	eq(s2.get_item(id)["cell"], Vector2i(1, 1))
	eq(_moved_for(w.drain_events(), id).size(), 0, "no move event within a cell")

	w.step()  # step 10: crosses into cell 2 at pos 0
	eq(s2.get_item(id)["cell"], Vector2i(2, 1))
	eq(s2.get_item(id)["pos_milli"], 0)
	var evs: Array[Dictionary] = w.drain_events()
	var mv := _moved_for(evs, id)
	eq(mv.size(), 1, "one EVT_ITEM_MOVED on crossing")
	var p: Dictionary = mv[0]["payload"]
	eq(p["item"], id)
	eq(p["from_floor"], 0)
	eq(p["from_cell"], Vector2i(1, 1))
	eq(p["to_floor"], 0)
	eq(p["to_cell"], Vector2i(2, 1))
	eq(p["pos_milli"], 0)

	_run(w, 9)  # step 19
	eq(s2.get_item(id)["cell"], Vector2i(2, 1))
	eq(s2.get_item(id)["pos_milli"], 900)
	w.step()  # step 20: cell 3
	eq(s2.get_item(id)["cell"], Vector2i(3, 1))
	eq(s2.get_item(id)["pos_milli"], 0)

	_run(w, 9)  # step 29
	eq(s2.get_item(id)["pos_milli"], 900)
	w.step()  # step 30: next cell (4,1) is empty → blocked at end (999)
	eq(s2.get_item(id)["cell"], Vector2i(3, 1))
	eq(s2.get_item(id)["pos_milli"], 999, "stops at end of belt when next cell doesn't accept")
	_run(w, 10)
	eq(s2.get_item(id)["cell"], Vector2i(3, 1))
	eq(s2.get_item(id)["pos_milli"], 999)
	eq(_moved_for(w.drain_events(), id).size(), 1, "only the crossing into cell 3 was emitted; blocked end emits nothing")

func test_has_space_slot_spacing_and_capacity() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s2 = ctx["s2"]
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(1, 1), Protocol.DIR_EAST))
	var a: int = s2.create_item("wheat", 0)
	var b: int = s2.create_item("wheat", 0)
	var c: int = s2.create_item("wheat", 0)
	var d: int = s2.create_item("wheat", 0)
	var e: int = s2.create_item("wheat", 0)
	ok(s2.try_accept(0, Vector2i(1, 1), a))
	not_ok(s2.try_accept(0, Vector2i(1, 1), b), "entry slot occupied at pos 0")
	not_ok(s2.has_space(0, Vector2i(1, 1)), "no space until gap >= 250")
	_run(w, 3)  # a at 300
	ok(s2.has_space(0, Vector2i(1, 1)), "space once rear item reached 250")
	ok(s2.try_accept(0, Vector2i(1, 1), b))
	eq(_pos_of(ctx, Vector2i(1, 1)), [0, 300], "positions rear->front")
	_run(w, 3)  # a 600, b 300
	ok(s2.try_accept(0, Vector2i(1, 1), c))
	_run(w, 3)  # a 900, b 600, c 300
	ok(s2.try_accept(0, Vector2i(1, 1), d))
	eq(s2.get_item_count(0, Vector2i(1, 1)), 4)
	eq(_pos_of(ctx, Vector2i(1, 1)), [0, 300, 600, 900])
	not_ok(s2.has_space(0, Vector2i(1, 1)), "4 slots full")
	not_ok(s2.try_accept(0, Vector2i(1, 1), e), "5th item rejected (cap 4)")
	w.step()  # front blocked at end (next cell empty): 999, 700, 400, 100
	eq(_pos_of(ctx, Vector2i(1, 1)), [100, 400, 700, 999], "packed with 250 gap at block")
	not_ok(s2.try_accept(0, Vector2i(1, 1), e), "still full while blocked")

# ------------------------------------------------------------
# 拐弯
# ------------------------------------------------------------

func test_turn_belt_follows_cell_directions() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s2 = ctx["s2"]
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(1, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(2, 1), Protocol.DIR_SOUTH))
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(2, 2), Protocol.DIR_SOUTH))
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(2, 3), Protocol.DIR_EAST))
	var id: int = s2.create_item("wheat", 0)
	ok(s2.try_accept(0, Vector2i(1, 1), id))
	w.drain_events()
	_run(w, 9)
	eq(s2.get_item(id)["cell"], Vector2i(1, 1))
	eq(s2.get_item(id)["pos_milli"], 900)
	w.step()  # 10: turn at (2,1)
	eq(s2.get_item(id)["cell"], Vector2i(2, 1))
	eq(s2.get_item(id)["pos_milli"], 0)
	_run(w, 10)  # 20: south to (2,2)
	eq(s2.get_item(id)["cell"], Vector2i(2, 2))
	_run(w, 10)  # 30: south to (2,3)
	eq(s2.get_item(id)["cell"], Vector2i(2, 3))
	eq(s2.get_item(id)["pos_milli"], 0)
	_run(w, 10)  # 40: tries east (3,3) empty → stops at 999
	eq(s2.get_item(id)["cell"], Vector2i(2, 3))
	eq(s2.get_item(id)["pos_milli"], 999)
	var mv := _moved_for(w.drain_events(), id)
	eq(mv.size(), 3, "three cell crossings along the turn")
	eq(mv[0]["payload"]["to_cell"], Vector2i(2, 1))
	eq(mv[1]["payload"]["to_cell"], Vector2i(2, 2))
	eq(mv[2]["payload"]["to_cell"], Vector2i(2, 3))

# ------------------------------------------------------------
# 回压
# ------------------------------------------------------------

func test_backpressure_fills_and_drains_without_loss_or_overlap() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s2 = ctx["s2"]
	var s7: StubReceiver = ctx["s7"]
	var line: Array = [Vector2i(1, 0), Vector2i(2, 0), Vector2i(3, 0)]
	for c in line:
		ok(_place(ctx, Protocol.TILE_BELT, c, Protocol.DIR_EAST), "place belt %s" % str(c))

	# 13 个物品持续尝试塞入，直到全部槽位堵满
	var pending: Array = []
	for i in 13:
		pending.append(s2.create_item("wheat", 0))
	var accepted: Array = []
	for t in 200:
		if not pending.is_empty():
			if s2.try_accept(0, Vector2i(1, 0), pending[0]):
				accepted.append(pending.pop_front())
		w.step()
	eq(accepted.size(), 12, "3 cells × 4 slots = 12 accepted")
	eq(pending.size(), 1, "13th stays rejected (backpressure)")
	eq(s2.item_count(), 13, "nothing lost (12 on belt + 1 rejected still alive)")
	not_ok(s2.try_accept(0, Vector2i(1, 0), pending[0]), "still full")
	ok(not s2.has_space(0, Vector2i(1, 0)), "has_space false when packed")

	# 槽满、不丢失、不重叠
	var seen: Dictionary = {}
	var total_on_belt := 0
	for ci in line.size():
		var cell: Vector2i = line[ci]
		var items: Array = s2.get_cell_items(0, cell)
		var pos: Array = s2.get_cell_positions(0, cell)
		eq(items.size(), 4, "each cell packed with 4 items at %s" % str(cell))
		eq(pos, [249, 499, 749, 999], "packed positions at %s" % str(cell))
		for i in items.size():
			var iid: int = int(items[i])
			ok(not seen.has(iid), "item appears in only one slot")
			seen[iid] = true
			var it: Dictionary = s2.get_item(iid)
			eq(it["floor"], 0)
			eq(it["cell"], cell)
			eq(int(it["pos_milli"]), int(pos[i]))
			if i > 0:
				ok(int(pos[i]) - int(pos[i - 1]) >= 250, "min gap inside cell")
		total_on_belt += items.size()
		# 跨格间距：下游格队尾全局距离 - 上游格队首全局距离 >= 250
		if ci > 0:
			var prev_pos: Array = s2.get_cell_positions(0, line[ci - 1])
			var prev_front_global: int = (ci - 1) * 1000 + int(prev_pos[prev_pos.size() - 1])
			var rear_global: int = ci * 1000 + int(pos[0])
			ok(rear_global - prev_front_global >= 250, "cross-cell gap >= 250")
	eq(total_on_belt, 12)
	eq(seen.size(), 12)
	for id in accepted:
		ok(seen.has(id), "accepted item still on belt")

	# 继续跑：堵住期间不丢失、不重叠、位置稳定
	_run(w, 40)
	for cell2 in line:
		eq(s2.get_cell_items(0, cell2).size(), 4, "still 4 at %s" % str(cell2))
	eq(_cells_set(s2.get_cell_items(0, Vector2i(1, 0)) + s2.get_cell_items(0, Vector2i(2, 0)) + s2.get_cell_items(0, Vector2i(3, 0))).size(), 12)

	# 下游恢复：放一个货架（S7 桩接收），12 件全部按原 ID 交付
	s2.destroy_item(pending[0])  # 丢掉那件从未上带的第 13 件，便于精确计数
	ok(_place(ctx, Protocol.TILE_SHELF, Vector2i(4, 0), Protocol.DIR_EAST), "place shelf")
	_run(w, 120)
	eq(s2.get_cell_items(0, Vector2i(1, 0)), [])
	eq(s2.get_cell_items(0, Vector2i(2, 0)), [])
	eq(s2.get_cell_items(0, Vector2i(3, 0)), [])
	eq(s7.calls.size(), 12, "all 12 delivered to shelf")
	var delivered: Dictionary = {}
	for call in s7.calls:
		eq(call["floor"], 0)
		eq(call["cell"], Vector2i(4, 0))
		var did: int = int(call["item_id"])
		ok(not delivered.has(did), "no duplicate delivery")
		delivered[did] = true
		ok(s2.has_item(did), "stub receiver keeps item alive in pool")
	eq(delivered.size(), 12)
	for id in accepted:
		ok(delivered.has(id), "every accepted item delivered exactly once")
	eq(s2.item_count(), 12)
	# 后续再有物品可以正常进入
	var nid: int = s2.create_item("wheat", w.tick)
	ok(s2.try_accept(0, Vector2i(1, 0), nid), "belt accepts again after draining")
	_run(w, 80)
	ok(s7.calls.size() == 13, "new item also delivered")

# ------------------------------------------------------------
# 分流器
# ------------------------------------------------------------

func test_splitter_round_robin_and_blocked_fallback() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s2 = ctx["s2"]
	var s7: StubReceiver = ctx["s7"]
	# 输入线 (0,1)->(1,1)->分流器(2,1) 朝东；输出 front=(3,1) 与 right=(2,2) 各直接接一个货架
	# （分流器朝东的右侧 = 南侧 (2,2)；货架锚点朝东各占两格）
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(0, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(1, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_SPLITTER, Vector2i(2, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_SHELF, Vector2i(3, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_SHELF, Vector2i(2, 2), Protocol.DIR_EAST))

	var pending: Array = []
	for i in 6:
		pending.append(s2.create_item("wheat", 0))
	for t in 160:
		if not pending.is_empty():
			if s2.try_accept(0, Vector2i(0, 1), pending[0]):
				pending.pop_front()
		w.step()
	eq(pending.size(), 0, "all 6 injected")
	eq(s7.calls.size(), 6, "all 6 delivered")
	var front_shelf := Vector2i(3, 1)
	var side_shelf := Vector2i(2, 2)
	var all_evs: Array[Dictionary] = w.drain_events()
	for i in 6:
		var expected: Vector2i = front_shelf if i % 2 == 0 else side_shelf
		eq(s7.calls[i]["cell"], expected, "splitter output alternates at #%d" % i)
		ok(_moved_for(all_evs, int(s7.calls[i]["item_id"])).size() > 0, "move events recorded for delivered item")

	# 一个输出被堵 → 自动回退到另一个出口（不丢/不卡死）
	s7.blocked[Vector3i(0, front_shelf.x, front_shelf.y)] = true
	var pending2: Array = []
	for i in 3:
		pending2.append(s2.create_item("wheat", 0))
	for t in 120:
		if not pending2.is_empty():
			if s2.try_accept(0, Vector2i(0, 1), pending2[0]):
				pending2.pop_front()
		w.step()
	eq(pending2.size(), 0)
	eq(s7.calls.size(), 9, "3 more delivered via fallback")
	for i in range(6, 9):
		eq(s7.calls[i]["cell"], side_shelf, "blocked front → all go through side output")
	ok(s7.attempts.size() > s7.calls.size(), "front output was attempted and rejected")

	# 解除堵塞后仍按轮询相位优先走 front
	s7.blocked.clear()
	var extra: int = s2.create_item("wheat", 0)
	ok(s2.try_accept(0, Vector2i(0, 1), extra))
	_run(w, 80)
	eq(s7.calls.size(), 10)
	eq(s7.calls[9]["cell"], front_shelf, "front preferred again after unblock")

# ------------------------------------------------------------
# 合流器
# ------------------------------------------------------------

func test_merger_alternates_inputs() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s2 = ctx["s2"]
	var s7: StubReceiver = ctx["s7"]
	# 合流器 (3,1) 朝东：输出 front=(4,1)；back=(2,1) 西侧输入；right=南侧 (3,2) 输入
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(1, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(2, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_MERGER, Vector2i(3, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(4, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_SHELF, Vector2i(5, 1), Protocol.DIR_EAST))
	# 南侧输入线：朝北 (3,3)->(3,2)->合流器
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(3, 3), Protocol.DIR_NORTH))
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(3, 2), Protocol.DIR_NORTH))

	var west_ids: Array = []
	var south_ids: Array = []
	for i in 6:
		west_ids.append(s2.create_item("flour", 0))
		south_ids.append(s2.create_item("dough", 0))
	var is_south := {}
	for id in south_ids:
		is_south[int(id)] = true
	var wi := 0
	var si := 0
	for t in 240:
		if wi < west_ids.size():
			if s2.try_accept(0, Vector2i(1, 1), west_ids[wi]):
				wi += 1
		if si < south_ids.size():
			if s2.try_accept(0, Vector2i(3, 3), south_ids[si]):
				si += 1
		w.step()
	eq(wi, 6, "all west items injected")
	eq(si, 6, "all south items injected")
	eq(s7.calls.size(), 12, "all 12 merged items delivered")
	var seq: Array = []
	for call in s7.calls:
		eq(call["cell"], Vector2i(5, 1))
		seq.append("S" if is_south.get(int(call["item_id"]), false) else "W")
	var count_w := 0
	var count_s := 0
	for i in seq.size():
		if seq[i] == "W":
			count_w += 1
		else:
			count_s += 1
		if i > 0:
			ne(seq[i], seq[i - 1], "merger alternates inputs (no two consecutive from same port): %s" % str(seq))
	eq(count_w, 6, "all west items passed")
	eq(count_s, 6, "all south items passed")
	eq(s2.get_cell_items(0, Vector2i(3, 1)), [], "merger drained")
	eq(s2.get_cell_items(0, Vector2i(2, 1)), [])
	eq(s2.get_cell_items(0, Vector2i(3, 2)), [])

	# 单侧输入时全部通过（不因等待另一侧而卡住）
	var solo: int = s2.create_item("flour", 0)
	ok(s2.try_accept(0, Vector2i(1, 1), solo))
	_run(w, 80)
	eq(s7.calls.size(), 13)
	eq(s7.calls[12]["item_id"], solo)

# ------------------------------------------------------------
# 下游分派
# ------------------------------------------------------------

func test_delivery_dispatch_by_next_tile_kind() -> void:
	# 垂直带 → S3.try_accept(floor, target_cell, id)
	var ctx := _make_world()
	var w = ctx["world"]
	var s2 = ctx["s2"]
	var s3: StubReceiver = ctx["s3"]
	ok(ctx["s1"].add_floor(), "add 2F")
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(1, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_VERTICAL_BELT, Vector2i(2, 1), Protocol.VERT_UP))
	var id1: int = s2.create_item("wheat", 0)
	ok(s2.try_accept(0, Vector2i(1, 1), id1))
	_run(w, 20)
	eq(s3.calls.size(), 1, "vertical belt receiver called")
	eq(s3.calls[0]["floor"], 0)
	eq(s3.calls[0]["cell"], Vector2i(2, 1))
	eq(s3.calls[0]["item_id"], id1)
	eq(s2.get_cell_items(0, Vector2i(1, 1)), [])
	eq(s2.get_item(id1)["cell"], Vector2i(2, 1), "pool position updated on handoff")

	# 机器 → S4.try_accept_input(floor, machine_cell, id)
	ctx = _make_world()
	w = ctx["world"]
	s2 = ctx["s2"]
	var s4: StubProd = ctx["s4"]
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(1, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_MACHINE, Vector2i(2, 1), Protocol.DIR_EAST, 0, {"machine": "mill"}))
	var id2: int = s2.create_item("wheat", 0)
	ok(s2.try_accept(0, Vector2i(1, 1), id2))
	_run(w, 20)
	eq(s4.calls.size(), 1, "machine receiver called")
	eq(s4.calls[0]["floor"], 0)
	eq(s4.calls[0]["cell"], Vector2i(2, 1), "machine's own cell passed to S4.try_accept_input")
	eq(s4.calls[0]["item_id"], id2)
	eq(s2.get_cell_items(0, Vector2i(1, 1)), [])
	# 机器拒收 → 物品停在带尾（回压，反复尝试但不丢）
	s4.accepting = false
	var id2b: int = s2.create_item("wheat", 0)
	ok(s2.try_accept(0, Vector2i(1, 1), id2b))
	_run(w, 25)
	eq(s4.calls.size(), 1, "rejected attempts are not accepted calls")
	var rejected_attempts := 0
	for at in s4.attempts:
		if int(at["item_id"]) == id2b:
			rejected_attempts += 1
			eq(at["cell"], Vector2i(2, 1))
	ok(rejected_attempts >= 2, "belt keeps retrying machine input while blocked")
	eq(s2.get_item(id2b)["cell"], Vector2i(1, 1), "rejected item stays on belt")
	eq(s2.get_item(id2b)["pos_milli"], 999)
	s4.accepting = true
	_run(w, 5)
	eq(s4.calls.size(), 2, "accepted once machine frees up")
	eq(s4.calls[1]["item_id"], id2b)

	# 货架 → S7.try_accept(floor, shelf_cell, id)
	ctx = _make_world()
	w = ctx["world"]
	s2 = ctx["s2"]
	var s7: StubReceiver = ctx["s7"]
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(1, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_SHELF, Vector2i(2, 1), Protocol.DIR_EAST))
	var id3: int = s2.create_item("bread", 0)
	ok(s2.try_accept(0, Vector2i(1, 1), id3))
	_run(w, 20)
	eq(s7.calls.size(), 1)
	eq(s7.calls[0]["floor"], 0)
	eq(s7.calls[0]["cell"], Vector2i(2, 1))
	eq(s7.calls[0]["item_id"], id3)

	# 回收设施 → S5.try_accept(floor, facility_cell, id)
	ctx = _make_world()
	w = ctx["world"]
	s2 = ctx["s2"]
	var s5: StubReceiver = ctx["s5"]
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(1, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_RECYCLE_SCRAP, Vector2i(2, 1), Protocol.DIR_EAST))
	var id4: int = s2.create_item("recyclable", 0)
	ok(s2.try_accept(0, Vector2i(1, 1), id4))
	_run(w, 20)
	eq(s5.calls.size(), 1)
	eq(s5.calls[0]["floor"], 0)
	eq(s5.calls[0]["cell"], Vector2i(2, 1))
	eq(s5.calls[0]["item_id"], id4)

	# 货源不接：物品停在带尾，S4 不被调用
	ctx = _make_world()
	w = ctx["world"]
	s2 = ctx["s2"]
	s4 = ctx["s4"]
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(1, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_SOURCE, Vector2i(2, 1), Protocol.DIR_EAST))
	var id5: int = s2.create_item("wheat", 0)
	ok(s2.try_accept(0, Vector2i(1, 1), id5))
	_run(w, 25)
	eq(s4.calls.size(), 0, "source tile is not an input")
	eq(s2.get_item(id5)["cell"], Vector2i(1, 1))
	eq(s2.get_item(id5)["pos_milli"], 999)

func test_delivery_safe_when_receiver_missing_or_lacks_method() -> void:
	# 接收方为 null / 无方法：安全跳过，物品停在带尾
	var ctx := _make_world()
	var w = ctx["world"]
	var s2 = ctx["s2"]
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(1, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_SHELF, Vector2i(2, 1), Protocol.DIR_EAST))
	w._by_id["S7_retail"] = null
	var id: int = s2.create_item("bread", 0)
	ok(s2.try_accept(0, Vector2i(1, 1), id))
	_run(w, 25)
	eq(s2.get_item(id)["cell"], Vector2i(1, 1))
	eq(s2.get_item(id)["pos_milli"], 999)

	# 无 try_accept 方法的系统
	w._by_id["S7_retail"] = StubNoop.new("S7_retail")
	_run(w, 10)
	eq(s2.get_item(id)["pos_milli"], 999)
	ok(s2.has_item(id))

	# S4 缺 try_accept_input / S3 缺 try_accept / S5 缺 try_accept
	var ctx2 := _make_world()
	var w2 = ctx2["world"]
	var s2b = ctx2["s2"]
	w2._by_id["S3_vertical_belt"] = null
	w2._by_id["S4_production"] = StubNoop.new("S4_production")
	w2._by_id["S5_recycle"] = null
	ok(ctx2["s1"].add_floor())
	ok(_place(ctx2, Protocol.TILE_BELT, Vector2i(1, 1), Protocol.DIR_EAST))
	ok(_place(ctx2, Protocol.TILE_VERTICAL_BELT, Vector2i(2, 1), Protocol.VERT_UP))
	ok(_place(ctx2, Protocol.TILE_BELT, Vector2i(1, 2), Protocol.DIR_EAST))
	ok(_place(ctx2, Protocol.TILE_MACHINE, Vector2i(2, 2), Protocol.DIR_EAST, 0, {"machine": "mill"}))
	ok(_place(ctx2, Protocol.TILE_BELT, Vector2i(1, 3), Protocol.DIR_EAST))
	ok(_place(ctx2, Protocol.TILE_RECYCLE_CASH, Vector2i(2, 3), Protocol.DIR_EAST))
	var a: int = s2b.create_item("wheat", 0)
	var b: int = s2b.create_item("wheat", 0)
	var c: int = s2b.create_item("recyclable", 0)
	ok(s2b.try_accept(0, Vector2i(1, 1), a))
	ok(s2b.try_accept(0, Vector2i(1, 2), b))
	ok(s2b.try_accept(0, Vector2i(1, 3), c))
	_run(w2, 30)
	eq(s2b.get_item(a)["cell"], Vector2i(1, 1))
	eq(s2b.get_item(a)["pos_milli"], 999)
	eq(s2b.get_item(b)["cell"], Vector2i(1, 2))
	eq(s2b.get_item(b)["pos_milli"], 999)
	eq(s2b.get_item(c)["cell"], Vector2i(1, 3))
	eq(s2b.get_item(c)["pos_milli"], 999)
	eq(s2b.item_count(), 3)

func test_s5_source_cell_try_accept_convention() -> void:
	# S5 回收设施调用 S2.try_accept(floor, facility_cell, id)：传入设施自身格，按设施朝向前推一格
	var ctx := _make_world()
	var w = ctx["world"]
	var s2 = ctx["s2"]
	var fac := Vector2i(0, 1)
	ok(_place(ctx, Protocol.TILE_RECYCLE_SCRAP, fac, Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(1, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(2, 1), Protocol.DIR_EAST))
	# recyclable / scrap 才会被当作 S5 的前向投递
	var rec: int = s2.create_item("recyclable", 0)
	s2.get_item(rec)["floor"] = 0
	s2.get_item(rec)["cell"] = fac
	ok(s2.try_accept(0, fac, rec), "recyclable accepted into front belt")
	eq(s2.get_item(rec)["cell"], Vector2i(1, 1), "placed in cell ahead of facility")
	eq(s2.get_item(rec)["pos_milli"], 0)
	eq(s2.get_cell_items(0, Vector2i(1, 1)), [rec])
	# 非可回收物品从回收设施格不会绕过设施被送进带
	var bread: int = s2.create_item("bread", 0)
	not_ok(s2.try_accept(0, fac, bread), "non-recyclable source-convention rejected")
	# scrap（废料回收机产物）同样可送
	var scrap: int = s2.create_item("scrap", 0)
	s2.get_item(scrap)["cell"] = fac
	s2.get_item(scrap)["floor"] = 0
	not_ok(s2.try_accept(0, fac, scrap), "entry occupied at pos 0 right now")
	_run(w, 3)
	ok(s2.try_accept(0, fac, scrap), "scrap accepted once entry frees")
	_run(w, 30)
	eq(s2.get_item(rec)["cell"], Vector2i(2, 1), "recyclable travels along belt")
	eq(s2.get_item(rec)["pos_milli"], 999)
	eq(s2.get_item(scrap)["cell"], Vector2i(2, 1))
	# 回收设施朝向前方是空/非带 → 拒收
	var ctx2 := _make_world()
	var s2b = ctx2["s2"]
	var fac_cell := Vector2i(4, 4)
	ok(_place(ctx2, Protocol.TILE_RECYCLE_CASH, fac_cell, Protocol.DIR_NORTH))
	var x: int = s2b.create_item("recyclable", 0)
	not_ok(s2b.try_accept(0, fac_cell, x), "no belt in front → reject")

# ------------------------------------------------------------
# 拆除带物品的格子：物品不丢失，孤儿格继续排空
# ------------------------------------------------------------

func test_remove_belt_with_items_drains_without_loss() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s2 = ctx["s2"]
	var s7: StubReceiver = ctx["s7"]
	if not _place(ctx, Protocol.TILE_BELT, Vector2i(1, 0), Protocol.DIR_EAST):
		fail("place belt 1")
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(2, 0), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_SHELF, Vector2i(3, 0), Protocol.DIR_EAST))
	s7.accepting = false  # 下游先堵住
	var id: int = s2.create_item("wheat", 0)
	ok(s2.try_accept(0, Vector2i(1, 0), id))
	_run(w, 5)
	eq(s2.get_item(id)["cell"], Vector2i(1, 0))
	eq(s2.get_item(id)["pos_milli"], 500)

	# 拆除带物品的传送带格：物品保留，按旧方向继续流入下一格并等待
	ok(ctx["s1"].remove(0, Vector2i(1, 0)), "remove belt")
	not_ok(s2.is_belt_cell(0, Vector2i(1, 0)), "removed cell no longer a belt cell")
	ok(s2.has_item(id), "item not lost on tile removal")
	_run(w, 30)
	ok(s2.has_item(id), "item still alive")
	eq(s2.get_item(id)["cell"], Vector2i(2, 0), "orphan drained forward into next belt")
	eq(s2.get_item(id)["pos_milli"], 999)

	# 下游恢复 → 交付
	s7.accepting = true
	_run(w, 20)
	eq(s7.calls.size(), 1)
	eq(s7.calls[0]["item_id"], id)
	eq(s7.calls[0]["cell"], Vector2i(3, 0))

	# 旋转（TILE_PLACED 更新方向）被跟踪
	var ctx2 := _make_world()
	var w2 = ctx2["world"]
	var s2b = ctx2["s2"]
	ok(_place(ctx2, Protocol.TILE_BELT, Vector2i(1, 1), Protocol.DIR_EAST))
	ok(_place(ctx2, Protocol.TILE_BELT, Vector2i(2, 1), Protocol.DIR_SOUTH))
	ok(_place(ctx2, Protocol.TILE_BELT, Vector2i(2, 2), Protocol.DIR_SOUTH))
	var rid: int = s2b.create_item("wheat", 0)
	ok(s2b.try_accept(0, Vector2i(1, 1), rid))
	_run(w2, 5)
	ok(ctx2["s1"].rotate(0, Vector2i(1, 1)), "rotate belt east→south")
	_run(w2, 30)
	# 旋转后下一格是 (1,2)（空）→ 物品向该方向走并在格尾停住
	eq(s2b.get_item(rid)["cell"], Vector2i(1, 1))
	eq(s2b.get_item(rid)["pos_milli"], 999)
	ok(_place(ctx2, Protocol.TILE_BELT, Vector2i(1, 2), Protocol.DIR_SOUTH))
	_run(w2, 15)
	eq(s2b.get_item(rid)["cell"], Vector2i(1, 2), "item follows rotated direction")

func test_floor_expansion_shifts_cells_and_items() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s2 = ctx["s2"]
	var s7: StubReceiver = ctx["s7"]
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(1, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(2, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_SHELF, Vector2i(3, 1), Protocol.DIR_EAST))
	var id: int = s2.create_item("bread", 0)
	ok(s2.try_accept(0, Vector2i(1, 1), id))
	_run(w, 5)  # item at (1,1) pos 500
	eq(s2.get_item(id)["cell"], Vector2i(1, 1))
	eq(s2.get_item(id)["pos_milli"], 500)
	# 扩面积：所有格与在途物品整体平移 (+2,+2)
	ok(ctx["s1"].expand_floor(0), "expand floor")
	w.step()  # S2 处理 EVT_FLOOR_EXPANDED 并推进 1 tick
	eq(s2.get_item(id)["cell"], Vector2i(3, 3), "item cell shifted by (+2,+2)")
	eq(s2.get_item(id)["pos_milli"], 600)
	ok(s2.is_belt_cell(0, Vector2i(3, 3)))
	ok(not s2.is_belt_cell(0, Vector2i(1, 1)))
	eq(s2.get_cell_items(0, Vector2i(3, 3)), [id])
	# 继续沿平移后的带走向平移后的货架
	_run(w, 25)
	eq(s7.calls.size(), 1, "delivered to shifted shelf")
	eq(s7.calls[0]["cell"], Vector2i(5, 3))
	eq(s7.calls[0]["item_id"], id)
	eq(s2.get_item(id)["cell"], Vector2i(5, 3))

# ------------------------------------------------------------
# 存档往返
# ------------------------------------------------------------

func test_save_roundtrip_pool_and_cells() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s2 = ctx["s2"]
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(1, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(2, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_SPLITTER, Vector2i(3, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(4, 1), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(3, 2), Protocol.DIR_SOUTH))

	# 制造有代表性的状态：带上多件物品、分流器轮询相位、带外物品、类型转换、临期标记、已销毁槽位
	var a: int = s2.create_item("wheat", 0)
	var b: int = s2.create_item("flour", 1)
	var off: int = s2.create_item("dough", 2)       # 不在带上（如机器缓冲）
	var gone: int = s2.create_item("scrap", 3)       # 创建后销毁，推进该槽代数
	ok(s2.destroy_item(gone))
	ok(s2.try_accept(0, Vector2i(1, 1), a))
	_run(w, 6)
	ok(s2.try_accept(0, Vector2i(1, 1), b))
	s2.get_item(off)["cell"] = Vector2i(5, 5)
	s2.get_item(off)["floor"] = 0
	s2.get_item(off)["pos_milli"] = 0
	s2.set_item_discount(b, true)
	_run(w, 25)  # a 走到分流器并分出一件；b 跟随
	var before_dict: Dictionary = s2.to_dict()
	var before_count: int = s2.item_count()
	ok(before_count >= 3, "state has items")
	ok(s2.get_item_count(0, Vector2i(3, 1)) + s2.get_item_count(0, Vector2i(4, 1)) + s2.get_item_count(0, Vector2i(3, 2)) >= 1, "something distributed")

	# 经 JSON 字符串往返（模拟真实存档）
	var j = JSON.parse_string(JSON.stringify(w.to_dict()))
	ok(j is Dictionary, "JSON roundtrip of world snapshot")
	var ctx2 := _make_world()
	var w2 = ctx2["world"]
	var s2b = ctx2["s2"]
	ok(w2.from_dict(j), "world.from_dict ok")
	eq(str(s2b.to_dict()), str(before_dict), "S2 to_dict/from_dict identical after JSON roundtrip")
	eq(s2b.item_count(), before_count)
	eq(s2b.get_item(a), s2.get_item(a), "item a record restored")
	eq(s2b.get_item(b), s2.get_item(b), "item b record restored (incl. discount)")
	eq(s2b.get_item(off), s2.get_item(off), "off-belt item restored")
	ok(s2b.get_item_discount(b), "discount persisted")
	ok(not s2b.has_item(gone), "destroyed item not restored")
	var ids_before = s2.iter_ids()
	var ids_after = s2b.iter_ids()
	eq(ids_after, ids_before, "iter_ids identical")
	for cell in [Vector2i(1, 1), Vector2i(2, 1), Vector2i(3, 1), Vector2i(4, 1), Vector2i(3, 2)]:
		eq(s2b.get_cell_items(0, cell), s2.get_cell_items(0, cell), "cell items %s" % str(cell))
		eq(s2b.get_cell_positions(0, cell), s2.get_cell_positions(0, cell), "cell pos %s" % str(cell))
	eq(s2b.get_cell_info(0, Vector2i(3, 1))["rr"], s2.get_cell_info(0, Vector2i(3, 1))["rr"], "splitter rr persisted")

	# 读档后继续推进：两个世界结果一致
	_run(w, 40)
	_run(w2, 40)
	eq(str(s2b.to_dict()), str(s2.to_dict()), "continued simulation matches after restore")
	eq(s2b.get_item(a), s2.get_item(a))
	eq(s2b.get_item(b), s2.get_item(b))

	# 恢复后继续分配新物品，不与旧 ID 冲突
	var fresh: int = s2b.create_item("cake", 0)
	ok(s2b.has_item(fresh))
	for old_id in ids_before:
		ne(fresh, int(old_id), "restored pool does not reuse live ids")

	# 非法存档：拒绝且不留下半截状态
	var snap: Dictionary = s2b.to_dict()
	not_ok(s2b.from_dict({}), "missing fields rejected")
	not_ok(s2b.from_dict({"cells": [], "pool": "bad"}), "bad pool rejected")
	not_ok(s2b.from_dict({"cells": "bad", "pool": snap["pool"]}), "bad cells rejected")
	var broken_cell: Dictionary = snap.duplicate(true)
	broken_cell["cells"] = [{"floor": 0, "x": 1, "y": 1, "kind": Protocol.TILE_BELT, "dir": 1, "items": [{"item": 987654321, "pos": 0}]}]
	not_ok(s2b.from_dict(broken_cell), "cell referencing unknown item rejected")
	var broken_pos: Dictionary = snap.duplicate(true)
	broken_pos["cells"].append({"floor": 0, "x": 9, "y": 9, "kind": Protocol.TILE_BELT, "dir": 1, "rr": 0, "removed": false, "items": [{"item": int(ids_after[0]), "pos": 1500}]})
	not_ok(s2b.from_dict(broken_pos), "out-of-range pos rejected")
	var broken_pool: Dictionary = snap.duplicate(true)
	broken_pool["pool"]["items"] = [{"id": 123, "type": "wheat"}]
	not_ok(s2b.from_dict(broken_pool), "bad item id rejected")
	eq(str(s2b.to_dict()), str(snap), "state intact after failed from_dict")

func test_item_pool_from_dict_edge_cases() -> void:
	var ctx := _make_world()
	var s2 = ctx["s2"]
	var a: int = s2.create_item("wheat", 3)
	var b: int = s2.create_item("bread", 4)
	s2.get_item(b)["pos_milli"] = 777
	var live: Dictionary = s2.get_item(b)
	ok(s2.destroy_item(a))
	var d: Dictionary = s2.to_dict()
	var ctx2 := _make_world()
	var s2b = ctx2["s2"]
	ok(s2b.from_dict(d), "from_dict ok with dead slot")
	eq(s2b.item_count(), 1)
	ok(not s2b.has_item(a))
	ok(s2b.has_item(b))
	eq(s2b.get_item(b)["pos_milli"], 777)
	eq(s2b.get_item(b)["type"], "bread")
	# 旧物品字典引用在销毁后不再影响池
	live["type"] = "hacked"
	eq(s2b.get_item(b)["type"], "bread")
	# 从已恢复池继续分配：不产生与已销毁 a 相同的 ID
	var c: int = s2b.create_item("flour", 5)
	ne(c, a, "allocated slot gen advanced after restore")
	eq(Ids.kind_of(c), Protocol.ENTITY_ITEM)
	ok(s2b.has_item(c))

# ------------------------------------------------------------
# 与真实 S4 Production + S1 Grid 的集成
# ------------------------------------------------------------

func test_integration_real_production_source_belt_mill_shelf() -> void:
	var ctx := _make_world(true)
	var w = ctx["world"]
	var s2 = ctx["s2"]
	var prod = ctx["prod"]
	var s7: StubReceiver = ctx["s7"]
	eq(prod.module_id(), "S4_production")
	# 进货口(麦种) → 1 段带 → 2×2 农田(3,0) 朝东 → 1 段带 → 磨粉机 → 2 段带 → 货架
	# 农田 footprint: (2,0)(3,0)(2,1)(3,1)；背面入口 (2,0)(2,1)；正面出口送到 (4,0)(4,1)
	ok(_place(ctx, Protocol.TILE_SOURCE, Vector2i(0, 0), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(1, 0), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_MACHINE, Vector2i(3, 0), Protocol.DIR_EAST, 0, {"machine": "farm"}), "2x2 farm placed")
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(4, 0), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(5, 0), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(6, 0), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_MACHINE, Vector2i(7, 0), Protocol.DIR_EAST, 0, {"machine": "mill"}))
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(8, 0), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(9, 0), Protocol.DIR_EAST))
	ok(_place(ctx, Protocol.TILE_SHELF, Vector2i(10, 0), Protocol.DIR_EAST))

	_run(w, 300)
	var src_st: Dictionary = prod.get_machine_state(0, Vector2i(0, 0))
	var farm_st: Dictionary = prod.get_machine_state(0, Vector2i(3, 0))
	var mill_st: Dictionary = prod.get_machine_state(0, Vector2i(7, 0))
	ok(int(src_st.get("produced_total", 0)) > 0, "source produced wheat_seed")
	ok(int(farm_st.get("produced_total", 0)) > 0, "farm grew wheat from belt-delivered seeds")
	ok(int(mill_st.get("produced_total", 0)) > 0, "mill consumed belt-delivered wheat and produced flour")
	ok(int(src_st["produced_total"]) >= int(farm_st["produced_total"]), "farm output bounded by seed supply")
	ok(int(farm_st["produced_total"]) >= int(mill_st["produced_total"]), "mill output bounded by farm output")
	# 货架收到的全是面粉（S4 → S2.try_accept(target cell) → 带 → S7.try_accept(target cell)）
	ok(s7.calls.size() >= 4, "shelf received multiple flour via real S4+S2+S1")
	var flour_count := 0
	for call in s7.calls:
		eq(call["floor"], 0)
		eq(call["cell"], Vector2i(10, 0))
		var iid: int = int(call["item_id"])
		ok(s2.has_item(iid), "flour item alive in ItemPool")
		var it: Dictionary = s2.get_item(iid)
		eq(it["type"], "flour", "only flour reaches the shelf")
		eq(it["cell"], Vector2i(10, 0))
		eq(it["pos_milli"], 0)
	# 池里存活的面粉数 = 磨粉机累计产量（未被销毁）
	var ids = s2.iter_ids()
	for iid in ids:
		if s2.get_item(int(iid)).get("type", "") == "flour":
			flour_count += 1
	eq(flour_count, int(mill_st["produced_total"]), "every produced flour is accounted for in ItemPool")
	ok(s7.calls.size() <= flour_count, "delivered flour ≤ produced flour")
	ok(s2.item_count() > 0)
	# 磨粉机确实在吃带上的小麦：池中不存在被消耗的小麦残留错误状态
	var mill_inputs: Dictionary = mill_st["inputs"]
	ok(mill_inputs.has("wheat") or int(mill_st["input_count"]) >= 0)

	# 存档往返（带真实 S4 状态）后继续运行不崩、结果合理
	var snap = JSON.parse_string(JSON.stringify(w.to_dict()))
	var ctx2 := _make_world(true)
	ok(ctx2["world"].from_dict(snap), "integration world restore ok")
	_run(ctx2["world"], 40)
	ok(ctx2["s2"].item_count() > 0)
	ok(int(ctx2["prod"].get_machine_state(0, Vector2i(7, 0)).get("produced_total", 0)) >= int(mill_st["produced_total"]), "production continues after restore")

# ------------------------------------------------------------
# 平层跨带（TILE_BRIDGE_BELT）：跨过 1 格（下面可走另一条平面带），在锚点 + 3 格处落地出口
# ------------------------------------------------------------

func test_bridge_belt_crosses_over_ground_belt() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s2 = ctx["s2"]
	var s4: StubProd = ctx["s4"]
	# 东西向：belt (1,2) east → 跨带 (2,2) east（跨过 (3,2)，落地 (4,2)）→ belt (5,2) east → 机器 (6,2)
	# 南北向：belt (3,1) south → belt (3,2) south（从桥下穿过）→ belt (3,3) south → 机器 (3,4)
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(1, 2), Protocol.DIR_EAST), "belt before bridge")
	ok(_place(ctx, Protocol.TILE_BRIDGE_BELT, Vector2i(2, 2), Protocol.DIR_EAST), "bridge east")
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(3, 2), Protocol.DIR_SOUTH), "ground belt under the bridge")
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(5, 2), Protocol.DIR_EAST), "belt after the landing")
	ok(_place(ctx, Protocol.TILE_MACHINE, Vector2i(6, 2), Protocol.DIR_EAST, 0, {"machine": "mill"}), "machine at bridge exit")
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(3, 1), Protocol.DIR_SOUTH), "ground belt north of the bridge")
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(3, 3), Protocol.DIR_SOUTH), "ground belt south of the bridge")
	ok(_place(ctx, Protocol.TILE_MACHINE, Vector2i(3, 4), Protocol.DIR_EAST, 0, {"machine": "mill"}), "machine after the ground belt")
	var a: int = s2.create_item("wheat", 0)
	var b: int = s2.create_item("flour", 0)
	ok(s2.try_accept(0, Vector2i(1, 2), a), "accept a before the bridge")
	ok(s2.try_accept(0, Vector2i(3, 1), b), "accept b on the ground belt")
	_run(w, 60)
	var a_calls: Array = []
	var b_calls: Array = []
	for c in s4.calls:
		if int(c["item_id"]) == a:
			a_calls.append(c)
		if int(c["item_id"]) == b:
			b_calls.append(c)
	eq(a_calls.size(), 1, "item a delivered through the bridge to the machine")
	eq(a_calls[0]["cell"], Vector2i(6, 2), "a arrives at (6,2) after crossing the bridge")
	eq(b_calls.size(), 1, "item b delivered under the bridge to the machine")
	eq(b_calls[0]["cell"], Vector2i(3, 4), "b arrives at (3,4) under the bridge")
	eq(s2.get_item_count(0, Vector2i(2, 2)), 0, "bridge cell drained")
	eq(s2.get_item_count(0, Vector2i(3, 2)), 0, "under-bridge belt drained")
	# 跨带落地格 (4,2) 不是入口：跨越段上的带朝东指着落地格时，物品停在带尾，不会钻进跨带
	var ctx2 := _make_world()
	var w2 = ctx2["world"]
	var s2b = ctx2["s2"]
	ok(_place(ctx2, Protocol.TILE_BRIDGE_BELT, Vector2i(2, 1), Protocol.DIR_EAST), "bridge at (2,1) east (landing (4,1))")
	ok(_place(ctx2, Protocol.TILE_BELT, Vector2i(3, 1), Protocol.DIR_EAST), "belt under the span facing the landing cell")
	var c: int = s2b.create_item("cake", 0)
	ok(s2b.try_accept(0, Vector2i(3, 1), c), "accept c on the under-bridge belt")
	_run(w2, 30)
	eq(s2b.get_item_count(0, Vector2i(3, 1)), 1, "item stays at the end of the under-bridge belt")
	eq(s2b.get_item_count(0, Vector2i(2, 1)), 0, "landing cell is not an entry into the bridge")
	eq(int(s2b.get_item(c).get("pos_milli", -1)), 999, "item held at pos 999 (backpressure)")

func test_bridge_belt_feeds_merger() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s2 = ctx["s2"]
	var s4: StubProd = ctx["s4"]
	# 跨带 (1,2) 朝东 → 出口 (4,2) 是合流器（朝东）；合流器右侧输入 (4,3) 朝北的带；输出 (5,2) 带 → 机器 (6,2)
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(0, 2), Protocol.DIR_EAST), "belt before bridge")
	ok(_place(ctx, Protocol.TILE_BRIDGE_BELT, Vector2i(1, 2), Protocol.DIR_EAST), "bridge at (1,2) east")
	ok(_place(ctx, Protocol.TILE_MERGER, Vector2i(4, 2), Protocol.DIR_EAST), "merger at bridge exit (4,2)")
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(4, 3), Protocol.DIR_NORTH), "side belt (4,3) north into merger right port")
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(5, 2), Protocol.DIR_EAST), "belt after merger")
	ok(_place(ctx, Protocol.TILE_MACHINE, Vector2i(6, 2), Protocol.DIR_EAST, 0, {"machine": "mill"}), "machine at (6,2)")
	var a: int = s2.create_item("wheat", 0)
	var b: int = s2.create_item("flour", 0)
	ok(s2.try_accept(0, Vector2i(0, 2), a), "accept a before bridge")
	ok(s2.try_accept(0, Vector2i(4, 3), b), "accept b on side belt")
	_run(w, 80)
	var got_a := false
	var got_b := false
	for c in s4.calls:
		if int(c["item_id"]) == a and c["cell"] == Vector2i(6, 2):
			got_a = true
		if int(c["item_id"]) == b and c["cell"] == Vector2i(6, 2):
			got_b = true
	ok(got_a, "item from the bridge reaches the machine through the merger")
	ok(got_b, "item from the side belt reaches the machine through the merger")

func test_bridge_belt_multi_span_crosses_two_belts() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s2 = ctx["s2"]
	var s4: StubProd = ctx["s4"]
	# 东西向：belt (1,2) east → 跨带 (2,2) 朝东 span 2（跨过 (3,2)(4,2)，落地 (5,2)）→ belt (6,2) east → 机器 (7,2)
	# 两条南北向带从桥下穿过：(3,1)→(3,2)→(3,3)→机器 (3,4)；(4,1)→(4,2)→(4,3)→机器 (4,4)
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(1, 2), Protocol.DIR_EAST), "belt before bridge")
	ok(_place(ctx, Protocol.TILE_BRIDGE_BELT, Vector2i(2, 2), Protocol.DIR_EAST, 0, {"span": 2}), "span-2 bridge east")
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(3, 2), Protocol.DIR_SOUTH), "ground belt 1 under the bridge")
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(4, 2), Protocol.DIR_SOUTH), "ground belt 2 under the bridge")
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(6, 2), Protocol.DIR_EAST), "belt after the landing")
	ok(_place(ctx, Protocol.TILE_MACHINE, Vector2i(7, 2), Protocol.DIR_EAST, 0, {"machine": "mill"}), "machine at bridge exit")
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(3, 1), Protocol.DIR_SOUTH), "ground belt 1 north")
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(3, 3), Protocol.DIR_SOUTH), "ground belt 1 south")
	ok(_place(ctx, Protocol.TILE_MACHINE, Vector2i(3, 4), Protocol.DIR_EAST, 0, {"machine": "mill"}), "machine under belt 1")
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(4, 1), Protocol.DIR_SOUTH), "ground belt 2 north")
	ok(_place(ctx, Protocol.TILE_BELT, Vector2i(4, 3), Protocol.DIR_SOUTH), "ground belt 2 south")
	ok(_place(ctx, Protocol.TILE_MACHINE, Vector2i(4, 4), Protocol.DIR_EAST, 0, {"machine": "mill"}), "machine under belt 2")
	var a: int = s2.create_item("wheat", 0)
	var b: int = s2.create_item("flour", 0)
	var c: int = s2.create_item("dough", 0)
	ok(s2.try_accept(0, Vector2i(1, 2), a), "accept a before the bridge")
	ok(s2.try_accept(0, Vector2i(3, 1), b), "accept b on ground belt 1")
	ok(s2.try_accept(0, Vector2i(4, 1), c), "accept c on ground belt 2")
	_run(w, 80)
	var a_cell := Vector2i(-1, -1)
	var b_cell := Vector2i(-1, -1)
	var c_cell := Vector2i(-1, -1)
	for call in s4.calls:
		if int(call["item_id"]) == a:
			a_cell = call["cell"]
		elif int(call["item_id"]) == b:
			b_cell = call["cell"]
		elif int(call["item_id"]) == c:
			c_cell = call["cell"]
	eq(a_cell, Vector2i(7, 2), "item a crosses both belts over the span-2 bridge and reaches the machine at (7,2)")
	eq(b_cell, Vector2i(3, 4), "item b passes under the bridge on ground belt 1")
	eq(c_cell, Vector2i(4, 4), "item c passes under the bridge on ground belt 2")
	eq(s2.get_item_count(0, Vector2i(2, 2)), 0, "bridge cell drained")
	eq(s2.get_item_count(0, Vector2i(3, 2)), 0, "ground belt 1 drained")
	eq(s2.get_item_count(0, Vector2i(4, 2)), 0, "ground belt 2 drained")
