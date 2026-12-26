extends "res://src/tests/test_base.gd"
## 微型农田（2×2 多格机器 farm）测试：数据/预制体、放置/旋转/拆除、进出料口、产出与存档往返。
## 运行：godot --headless --path . -s src/tests/run_tests.gd

const Protocol = preload("res://src/core/protocol.gd")
const Ids = preload("res://src/core/ids.gd")
const SimWorld = preload("res://src/sim/world.gd")

class StubPool:
	extends "res://src/sim/system_base.gd"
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

	func to_dict() -> Dictionary:
		return {}

	func from_dict(_d: Dictionary) -> bool:
		return true


class StubEconomy:
	extends "res://src/sim/system_base.gd"
	var cash: int = 10000

	func module_id() -> String:
		return "S9_economy"

	func spend(amount: int) -> bool:
		if cash < amount:
			return false
		cash -= amount
		return true

	func to_dict() -> Dictionary:
		return {}

	func from_dict(_d: Dictionary) -> bool:
		return true


class StubNoop:
	extends "res://src/sim/system_base.gd"
	var _id: String = ""

	func _init(id: String) -> void:
		_id = id

	func module_id() -> String:
		return _id

	func to_dict() -> Dictionary:
		return {}

	func from_dict(_d: Dictionary) -> bool:
		return true


# ------------------------------------------------------------
# 辅助
# ------------------------------------------------------------

func _isolate(w) -> void:
	# 用空壳顶替非 S1 / S4 的默认系统，隔离其它模块（S2 用 StubPool，S9 用 StubEconomy）。
	for i in w.systems.size():
		var s = w.systems[i]
		var mid: String = s.module_id()
		if mid == "S1_grid" or mid == "S4_production":
			continue
		var stub := StubNoop.new(mid)
		stub.setup(w)
		w.systems[i] = stub
		w._by_id[mid] = stub

func _make_world() -> Dictionary:
	var w = SimWorld.new(1)
	ok(w.setup("res://src/data"), "world setup failed")
	_isolate(w)
	var pool := StubPool.new()
	w.add_system(pool)
	pool.setup(w)
	var eco := StubEconomy.new()
	w.add_system(eco)
	eco.setup(w)
	return {
		"world": w,
		"grid": w.get_system("S1_grid"),
		"prod": w.get_system("S4_production"),
		"pool": pool,
		"eco": eco,
	}

func _place(w, kind: int, floor: int, cell: Vector2i, dir: int, meta: Dictionary = {}) -> void:
	w.events.emit(Protocol.EVT_TILE_PLACED, {"floor": floor, "cell": cell, "kind": kind, "dir": dir, "meta": meta})

func _feed(ctx: Dictionary, cell: Vector2i, item_type: String, floor: int = 0) -> bool:
	var w = ctx["world"]
	var pool: StubPool = ctx["pool"]
	var prod = ctx["prod"]
	var id: int = pool.create_item(item_type, w.tick)
	return prod.try_accept_input(floor, cell, id)

func _run(w, n: int) -> void:
	for i in n:
		w.step()

# ------------------------------------------------------------
# 测试
# ------------------------------------------------------------

func test_farm_data_and_prefab() -> void:
	var w = SimWorld.new(1)
	ok(w.setup("res://src/data"), "world setup failed")
	var data = w.data
	var farm: Dictionary = data.get_machine("farm")
	ok(not farm.is_empty(), "farm machine defined")
	eq(String(farm.get("name", "")), "微型农田")
	eq([int(farm["size"][0]), int(farm["size"][1])], [2, 2], "farm size 2x2")
	eq(int(farm.get("workers", 0)), 1, "farm needs 1 worker")
	eq(int(farm.get("cost", 0)), 150, "farm cost 150")
	var fp: Array = farm.get("footprint", [])
	eq(fp.size(), 4, "farm footprint has 4 cells")
	var fp_set: Array = []
	for e in fp:
		fp_set.append(Vector2i(int(e[0]), int(e[1])))
	for c in [Vector2i(0, 0), Vector2i(1, 0), Vector2i(0, 1), Vector2i(1, 1)]:
		ok(fp_set.has(c), "farm footprint contains %s" % str(c))
	var recipe: Dictionary = data.get_recipe("wheat_grow")
	ok(not recipe.is_empty(), "wheat_grow recipe defined")
	eq(String(recipe.get("machine", "")), "farm")
	var r_in: Dictionary = recipe.get("inputs", {})
	var r_out: Dictionary = recipe.get("outputs", {})
	eq(r_in.size(), 1, "recipe has one input")
	eq(int(r_in.get("wheat_seed", 0)), 1, "recipe input 1 wheat_seed")
	eq(r_out.size(), 1, "recipe has one output")
	eq(int(r_out.get("wheat", 0)), 2, "recipe output 2 wheat")
	eq(float(recipe.get("duration", 0.0)), 4.0)
	var seed: Dictionary = data.get_item("wheat_seed")
	ok(not seed.is_empty(), "wheat_seed item defined")
	eq(String(seed.get("name", "")), "麦种")
	eq(int(seed.get("cost", 0)), 1, "seed costs 1 coin")
	eq(int(seed.get("shelf_life_h", 0)), 999, "seed does not expire")
	# 预制体：4 格种植槽 + 4 行麦苗 + 补光灯 + 料斗 + 出料口
	var path := "res://src/prefabs/logistics/farm.tscn"
	ok(ResourceLoader.exists(path), "farm prefab exists")
	var packed = load(path)
	ok(packed is PackedScene, "farm prefab is PackedScene")
	if packed is PackedScene:
		var inst = (packed as PackedScene).instantiate() as Node3D
		ok(inst != null, "farm prefab instantiates as Node3D")
		if inst != null:
			ok(inst.get_node_or_null("Base") != null, "Base cell 0")
			ok(inst.get_node_or_null("Base_1") != null and inst.get_node_or_null("Base_2") != null and inst.get_node_or_null("Base_3") != null, "4 base cells")
			ok(inst.get_node_or_null("Soil_3") != null, "4 soil beds")
			ok(inst.get_node_or_null("Sprout_3_2") != null, "wheat sprouts")
			ok(inst.get_node_or_null("GrowLight_0") != null and inst.get_node_or_null("GrowLight_1") != null, "grow lights")
			ok(inst.get_node_or_null("SeedHopper") != null, "seed hopper on back")
			ok(inst.get_node_or_null("AccentChute") != null, "output chute on front")
			ok(inst.has_method("apply_hover_materials"), "farm prefab has hover material support")
			inst.free()

func test_farm_placement_rotation_remove() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var grid = ctx["grid"]
	var prod = ctx["prod"]
	# 农田朝南锚点 (3,3)：footprint = (3,3)(2,3)(3,2)(2,2)
	var anchor := Vector2i(3, 3)
	var dir := Protocol.DIR_SOUTH
	var fp: Array[Vector2i] = [Vector2i(3, 3), Vector2i(2, 3), Vector2i(3, 2), Vector2i(2, 2)]
	# 先占住其中一格 → 放置失败
	ok(grid.place(0, Vector2i(2, 2), Protocol.TILE_BELT, Protocol.DIR_EAST), "occupy one footprint cell")
	var chk: Dictionary = grid.can_place(0, anchor, Protocol.TILE_MACHINE, dir, {"machine": "farm"})
	not_ok(bool(chk.get("ok", false)), "farm placement rejected when a footprint cell is occupied")
	eq(String(chk.get("reason", "")), "occupied")
	ok(grid.remove(0, Vector2i(2, 2)), "clear blocker")

	ok(grid.place(0, anchor, Protocol.TILE_MACHINE, dir, {"machine": "farm"}), "farm placed")
	w.step()
	w.drain_events()
	for c in fp:
		eq(int(grid.get_kind(0, c)), Protocol.TILE_MACHINE, "farm footprint cell %s" % str(c))
		eq(grid.get_anchor(0, c), anchor, "anchor resolves from %s" % str(c))
		eq(grid.get_machine_id(0, c), "farm", "machine id at %s" % str(c))
	eq(grid.get_cells(0, Vector2i(2, 3)).size(), 4, "get_cells returns 4 cells")
	ok(not bool(grid.can_place(0, Vector2i(2, 3), Protocol.TILE_BELT, Protocol.DIR_EAST).get("ok", true)), "footprint cell is occupied")
	eq(prod.get_floor_demand(0), 1, "farm counts 1 worker")
	for c in fp:
		ok(bool(prod.has_machine(0, c)), "S4 maps every farm cell %s" % str(c))

	# 旋转 90°：绕锚点 (3,3) 顺时针 → 朝西，footprint = (3,3)(3,2)(4,3)(4,2)
	ok(grid.rotate(0, Vector2i(2, 2)), "rotate farm by clicking a non-anchor cell")
	w.step()
	w.drain_events()
	eq(int(grid.get_dir(0, anchor)), Protocol.DIR_WEST, "farm dir rotated to west")
	var new_fp: Array[Vector2i] = [Vector2i(3, 3), Vector2i(3, 2), Vector2i(4, 3), Vector2i(4, 2)]
	for c in new_fp:
		eq(int(grid.get_kind(0, c)), Protocol.TILE_MACHINE, "new footprint cell %s" % str(c))
		eq(grid.get_anchor(0, c), anchor, "anchor after rotate from %s" % str(c))
	eq(int(grid.get_kind(0, Vector2i(2, 2))), Protocol.TILE_EMPTY, "old cell (2,2) freed")
	eq(int(grid.get_kind(0, Vector2i(2, 3))), Protocol.TILE_EMPTY, "old cell (2,3) freed")
	var st: Dictionary = prod.get_machine_state(0, Vector2i(4, 2))
	ok(not st.is_empty(), "S4 record follows rotation")
	if not st.is_empty():
		eq(int(st.get("dir", -1)), Protocol.DIR_WEST, "S4 record dir updated on rotate")
		eq((st.get("cells", []) as Array).size(), 4, "S4 record cells updated")

	# 旋转受阻：新 footprint 里放了东西 → 拒绝并保持原状
	ok(grid.place(0, Vector2i(3, 4), Protocol.TILE_BELT, Protocol.DIR_EAST), "place belt at (3,4)")
	not_ok(grid.rotate(0, anchor), "rotate rejected when new footprint blocked")
	eq(int(grid.get_dir(0, anchor)), Protocol.DIR_WEST, "dir unchanged after failed rotate")
	ok(grid.remove(0, Vector2i(3, 4)), "clear belt")

	# 拆除：点非锚点格整块拆除
	ok(grid.remove(0, Vector2i(4, 2)), "remove farm from non-anchor cell")
	w.step()
	w.drain_events()
	for c in new_fp:
		eq(int(grid.get_kind(0, c)), Protocol.TILE_EMPTY, "cell %s cleared" % str(c))
		not_ok(bool(prod.has_machine(0, c)), "S4 record removed for %s" % str(c))

func test_farm_ports_and_outputs() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var prod = ctx["prod"]
	var pool: StubPool = ctx["pool"]
	# 朝东锚点 (3,0)：footprint (2,0)(3,0)(2,1)(3,1)；背面入口 (2,0)(2,1)；正面出口送到 (4,0)(4,1)
	_place(w, Protocol.TILE_MACHINE, 0, Vector2i(3, 0), Protocol.DIR_EAST, {"machine": "farm"})
	w.step()
	w.drain_events()
	var st0: Dictionary = prod.get_machine_state(0, Vector2i(3, 0))
	eq(st0.get("machine", ""), "farm")
	eq(int(st0.get("input_cap", 0)), 4, "farm input cap 4")
	eq(int(st0.get("output_cap", 0)), 4, "farm output cap 4")
	eq(st0.get("state", ""), "no_input")

	# 入口只认背面一排：正面 (3,0)/(3,1) 拒收麦种，背面 (2,0)/(2,1) 收
	not_ok(_feed(ctx, Vector2i(3, 0), "wheat_seed"), "front cell rejects seed")
	not_ok(_feed(ctx, Vector2i(3, 1), "wheat_seed"), "front cell 2 rejects seed")
	not_ok(_feed(ctx, Vector2i(2, 0), "wheat"), "farm only accepts wheat_seed")
	ok(_feed(ctx, Vector2i(2, 0), "wheat_seed"), "back cell accepts seed")
	ok(_feed(ctx, Vector2i(2, 1), "wheat_seed"), "back cell 2 accepts seed")

	# 1 麦种 → 2 小麦，4.0s（40 tick）
	_run(w, 40)
	var st1: Dictionary = prod.get_machine_state(0, Vector2i(2, 1))
	eq(int(st1.get("produced_total", 0)), 2, "one seed yields 2 wheat after 4.0s")
	eq(int(st1.get("inputs", {}).get("wheat_seed", 0)), 1, "one seed still buffered")
	# 两路出口轮转：两个正面出口格都收到过小麦
	var got_a := 0
	var got_b := 0
	for d in pool.delivered:
		var cell: Vector2i = d["cell"]
		ok(cell == Vector2i(4, 0) or cell == Vector2i(4, 1), "wheat only exits from front ports, got %s" % str(cell))
		eq(pool.get_item(int(d["item_id"]))["type"], "wheat", "delivered item is wheat")
		if cell == Vector2i(4, 0):
			got_a += 1
		else:
			got_b += 1
	ok(got_a >= 1 and got_b >= 1, "both front output ports used (a=%d b=%d)" % [got_a, got_b])
	eq(got_a + got_b, 2, "exactly 2 wheat delivered for 1 seed")

	# 输入缓冲上限 4（此时还剩 1 颗，再喂 3 颗到上限，第 4 颗拒收）
	ok(_feed(ctx, Vector2i(2, 0), "wheat_seed"), "seed 2 accepted")
	ok(_feed(ctx, Vector2i(2, 0), "wheat_seed"), "seed 3 accepted")
	ok(_feed(ctx, Vector2i(2, 1), "wheat_seed"), "seed 4 accepted")
	not_ok(_feed(ctx, Vector2i(2, 0), "wheat_seed"), "5th seed rejected (input cap 4)")

	# 输出堵塞：下游不收 → 最多攒 2 批（4 个小麦）后 blocked_output
	pool.accepting = false
	pool.delivered.clear()
	_run(w, 200)
	var st2: Dictionary = prod.get_machine_state(0, Vector2i(3, 0))
	eq(int(st2.get("output_count", 0)), 4, "output buffer holds 2 batches (4 wheat)")
	eq(st2.get("state", ""), "blocked_output", "farm blocks when output full")
	eq(int(st2.get("produced_total", 0)), 6, "3 batches total (2 before + 2 buffered batches) crafted")
	eq(int(st2.get("inputs", {}).get("wheat_seed", 0)), 2, "2 seeds remain buffered while blocked")
	pool.accepting = true
	_run(w, 40)
	ok(pool.delivered.size() >= 4, "blocked wheat flows out once downstream accepts")

func test_farm_save_roundtrip() -> void:
	# 用完整真实世界（不替换任何系统）做整世界存档往返
	var w = SimWorld.new(1)
	ok(w.setup("res://src/data"), "world setup failed")
	var grid = w.get_system("S1_grid")
	var prod = w.get_system("S4_production")
	var belt = w.get_system("S2_belt")
	var eco = w.get_system("S9_economy")
	if eco != null and eco.has_method("add_cash"):
		eco.add_cash(10000)
	ok(grid.place(0, Vector2i(3, 3), Protocol.TILE_MACHINE, Protocol.DIR_SOUTH, {"machine": "farm"}), "farm placed")
	w.step()
	w.drain_events()
	var seed_id: int = int(belt.create_item("wheat_seed", int(w.tick)))
	ok(prod.try_accept_input(0, Vector2i(3, 2), seed_id), "feed seed into back cell (3,2)")
	_run(w, 15)
	var before: Dictionary = prod.get_machine_state(0, Vector2i(3, 3))
	ok(bool(before.get("running", false)), "farm mid-craft before save")
	var snap = JSON.parse_string(JSON.stringify(w.to_dict()))
	var w2 = SimWorld.new(1)
	ok(w2.setup("res://src/data"), "second world setup")
	ok(w2.from_dict(snap), "world restore ok")
	var g2 = w2.get_system("S1_grid")
	var p2 = w2.get_system("S4_production")
	for c in [Vector2i(3, 3), Vector2i(2, 3), Vector2i(3, 2), Vector2i(2, 2)]:
		eq(int(g2.get_kind(0, c)), Protocol.TILE_MACHINE, "restored farm cell %s" % str(c))
		eq(g2.get_anchor(0, c), Vector2i(3, 3), "restored anchor from %s" % str(c))
		eq(g2.get_machine_id(0, c), "farm", "restored machine id at %s" % str(c))
	var after: Dictionary = p2.get_machine_state(0, Vector2i(2, 2))
	ok(not after.is_empty(), "restored farm record reachable from non-anchor cell")
	if not after.is_empty():
		eq(int(after.get("id", 0)), int(before.get("id", -1)), "machine id preserved")
		eq(int(after.get("dir", -1)), Protocol.DIR_SOUTH, "dir preserved")
		eq(int(after.get("progress", -1)), int(before.get("progress", -2)), "progress preserved")
		eq(int(after.get("inputs", {}).get("wheat_seed", 0)), int(before.get("inputs", {}).get("wheat_seed", -1)), "inputs preserved")
