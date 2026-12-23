extends "res://src/tests/test_base.gd"
## 建造交互测试：BuildController 状态机 / 放置 / 旋转 / 拖拽铺带 / 拆除 / 加层 / 资金 /
## 未知输入降级 / BuildToolbar 构建与交互 / PrototypeView 新增拾取与悬停 API / main.gd 接线。
## 运行：godot --headless --path . --script res://src/tests/run_tests.gd

const Protocol = preload("res://src/core/protocol.gd")
const SimWorld = preload("res://src/sim/world.gd")
const BuildController = preload("res://src/view/build_controller.gd")
const BuildToolbar = preload("res://src/ui/build_toolbar.gd")
const PrototypeView = preload("res://src/view/prototype_view.gd")

# ---------------------------------------------------------------------------
# 辅助
# ---------------------------------------------------------------------------

func _new_world():
	var world = SimWorld.new(1)
	var ok_setup: bool = world.setup("res://src/data")
	ok(ok_setup, "world.setup should succeed")
	return world

func _events_of(events: Array, type_name: StringName) -> Array:
	var out: Array = []
	var want: String = String(type_name)
	for ev in events:
		if ev is Dictionary and String((ev as Dictionary).get("type", "")) == want:
			out.append(ev)
	return out

# ---------------------------------------------------------------------------
# 1) 放置机器：排队 → step 生效 → 网格 / meta / 现金 / 事件；非法格不入队。
# ---------------------------------------------------------------------------

func test_place_mill_queues_and_spends_cash() -> void:
	var world = _new_world()
	var grid = world.get_system("S1_grid")
	var econ = world.get_system("S9_economy")
	ok(grid != null and econ != null, "S1_grid and S9_economy should exist")
	if grid == null or econ == null:
		return

	econ.add_cash(1000)
	var cash0: int = int(econ.get_cash())
	var ctrl = BuildController.new()
	ctrl.setup(world, null)

	# 公开工具表。
	var tools: Array = ctrl.get_tools()
	ok(tools.size() >= 19, "get_tools should expose the full tool list, got %d" % tools.size())
	var ids := {}
	for t in tools:
		if t is Dictionary:
			ids[String((t as Dictionary).get("id", ""))] = true
	for want_id in ["belt", "vertical_belt", "mill", "shelf", "walkway", "demolish"]:
		ok(ids.has(want_id), "get_tools should include " + want_id)

	ctrl.select_tool("mill")
	eq(ctrl.get_tool_id(), "mill", "selected tool id")
	eq(ctrl.get_tool_name(), "磨粉机", "selected tool name")
	eq(ctrl.get_dir(), Protocol.DIR_EAST, "mill default dir should be EAST")

	var cell := Vector2i(2, 1)
	var cost: int = int(grid.get_tile_cost(Protocol.TILE_MACHINE, {"machine": "mill"}))
	ok(cost > 0, "mill should have positive cost, got %d" % cost)

	ok(ctrl.place_at(cell), "place_at(2,1) for mill should return true")
	# 命令在下一个 step 生效：放置前网格仍空、现金未扣。
	eq(int(grid.get_kind(0, cell)), Protocol.TILE_EMPTY, "tile should not exist before world.step()")
	eq(int(econ.get_cash()), cash0, "cash should not change before world.step()")

	world.drain_events()
	world.step()
	var evs: Array = world.drain_events()

	eq(int(grid.get_kind(0, cell)), Protocol.TILE_MACHINE, "grid kind after step")
	var meta: Dictionary = grid.get_meta(0, cell)
	ok(not meta.is_empty(), "machine meta should not be empty")
	eq(String(meta.get("machine", "")), "mill", "machine meta.machine")
	eq(int(econ.get_cash()), cash0 - cost, "cash should decrease by mill cost after step")

	var placed: Array = _events_of(evs, Protocol.EVT_TILE_PLACED)
	var found_placed: bool = false
	for ev in placed:
		var p: Dictionary = ev.get("payload", {})
		if int(p.get("floor", -1)) == 0 and p.get("cell", null) == cell:
			found_placed = true
			eq(int(p.get("kind", -1)), Protocol.TILE_MACHINE, "tile_placed kind")
			eq(String((p.get("meta", {}) as Dictionary).get("machine", "")), "mill", "tile_placed meta.machine")
	ok(found_placed, "EVT_TILE_PLACED should be emitted for (2,1)")

	# 非法格：越界 / 已占用 / 货架第二格越界 / 非法楼层 → false 且不入队。
	world.drain_events()
	var cash_before: int = int(econ.get_cash())
	not_ok(ctrl.place_at(Vector2i(-1, 1)), "out-of-bounds negative should fail")
	not_ok(ctrl.place_at(Vector2i(12, 1)), "out-of-bounds x should fail")
	not_ok(ctrl.place_at(Vector2i(2, 8)), "out-of-bounds y should fail")
	not_ok(ctrl.place_at(cell), "occupied cell should fail")
	ctrl.select_tool("shelf")
	not_ok(ctrl.place_at(Vector2i(11, 1)), "shelf second cell out of bounds should fail")
	ctrl.select_tool("mill")
	not_ok(ctrl.place_at(Vector2i(3, 1), 5), "invalid floor should fail")

	world.step()
	evs = world.drain_events()
	eq(_events_of(evs, Protocol.EVT_TILE_PLACED).size(), 0, "invalid placements should queue nothing")
	eq(_events_of(evs, Protocol.EVT_COMMAND_REJECTED).size(), 0, "invalid placements should be pre-checked")
	eq(int(econ.get_cash()), cash_before, "invalid placements should not change cash")
	eq(int(grid.get_kind(0, Vector2i(0, 0))), Protocol.TILE_EMPTY, "unrelated cell should remain empty")
	eq(int(grid.get_kind(0, Vector2i(11, 1))), Protocol.TILE_EMPTY, "failed shelf attempt should not place anything")

	ctrl.free()

# ---------------------------------------------------------------------------
# 2) 旋转：mill 0→1→2→3→0；vertical_belt 上下切换；无方向工具不变。
# ---------------------------------------------------------------------------

func test_rotate_cycles_by_tool_kind() -> void:
	var world = _new_world()
	var ctrl = BuildController.new()
	ctrl.setup(world, null)

	# mill：默认 EAST；旋转到 NORTH(0) 后严格按 0→1→2→3→0 循环。
	ctrl.select_tool("mill")
	eq(ctrl.get_dir(), Protocol.DIR_EAST, "mill default dir")
	var guard: int = 0
	while ctrl.get_dir() != Protocol.DIR_NORTH and guard < 4:
		ctrl.rotate()
		guard += 1
	eq(ctrl.get_dir(), Protocol.DIR_NORTH, "mill should be rotatable to NORTH(0)")
	var seq: Array = [ctrl.get_dir()]
	for _i in range(4):
		ctrl.rotate()
		seq.append(ctrl.get_dir())
	eq(seq, [0, 1, 2, 3, 0], "mill rotation cycle should be 0→1→2→3→0")

	# 连续旋转 4 次回到起点（方向不漂移）。
	var d0: int = ctrl.get_dir()
	for _i in range(4):
		ctrl.rotate()
	eq(ctrl.get_dir(), d0, "four rotations should return to the same dir")

	# 方向名。
	ctrl.select_tool("mill")
	ctrl.rotate()  # 1 -> 2
	eq(ctrl.get_dir(), Protocol.DIR_SOUTH, "mill rotated to SOUTH")
	eq(ctrl.get_dir_name(), "↓", "mill SOUTH dir name")

	# vertical_belt：VERT_UP ↔ VERT_DOWN。
	ctrl.select_tool("vertical_belt")
	eq(ctrl.get_dir(), Protocol.VERT_UP, "vertical_belt default VERT_UP")
	eq(ctrl.get_dir_name(), "上", "vertical_belt UP name")
	ctrl.rotate()
	eq(ctrl.get_dir(), Protocol.VERT_DOWN, "vertical_belt rotate -> VERT_DOWN")
	eq(ctrl.get_dir_name(), "下", "vertical_belt DOWN name")
	ctrl.rotate()
	eq(ctrl.get_dir(), Protocol.VERT_UP, "vertical_belt rotate -> VERT_UP")
	for _i in range(1):
		ctrl.rotate()
		ctrl.rotate()
	eq(ctrl.get_dir(), Protocol.VERT_UP, "vertical_belt dir should stay in {VERT_UP, VERT_DOWN}")

	# 无方向工具：旋转不变，方向名 "—"。
	for id in ["walkway", "checkout", "auto_checkout", "entrance", "exit", "escalator"]:
		ctrl.select_tool(id)
		eq(ctrl.get_dir(), Protocol.DIR_NONE, "%s default dir should be DIR_NONE" % id)
		for _i in range(3):
			ctrl.rotate()
		eq(ctrl.get_dir(), Protocol.DIR_NONE, "%s rotate should keep DIR_NONE" % id)
		eq(ctrl.get_dir_name(), "—", "%s dir name should be dash" % id)

	# demolish 也不可旋转。
	ctrl.select_tool("demolish")
	eq(ctrl.get_dir(), Protocol.DIR_NONE, "demolish default dir")
	ctrl.rotate()
	eq(ctrl.get_dir(), Protocol.DIR_NONE, "demolish rotate should not change dir")

	# 重选其他工具再选回：方向回到工具默认值。
	ctrl.select_tool("mill")
	ctrl.rotate()
	ctrl.rotate()
	ne(ctrl.get_dir(), Protocol.DIR_EAST, "mill rotated away from default")
	ctrl.select_tool("belt")
	ctrl.select_tool("mill")
	eq(ctrl.get_dir(), Protocol.DIR_EAST, "re-selecting tool should reset to default dir")

	# 信号：tool_changed / dir_changed 在切换与旋转时发出。
	var got_tools: Array = []
	var got_dirs: Array = []
	var on_tool := func(id): got_tools.append(String(id))
	var on_dir := func(dir): got_dirs.append(int(dir))
	ctrl.tool_changed.connect(on_tool)
	ctrl.dir_changed.connect(on_dir)
	ctrl.select_tool("kneader")
	ctrl.rotate()
	ok(got_tools.has("kneader"), "tool_changed should emit selected tool id")
	eq(got_dirs.size(), 2, "dir_changed should emit on select + rotate, got %s" % str(got_dirs))
	eq(got_dirs, [Protocol.DIR_EAST, Protocol.DIR_SOUTH], "dir_changed payloads")

	ctrl.free()

# ---------------------------------------------------------------------------
# 3) 拖拽铺带：相邻格方向（东南西北）、非相邻拒绝、belt 放置 + 连铺。
# ---------------------------------------------------------------------------

func test_drag_belt_builds_chain_with_directions() -> void:
	var world = _new_world()
	var grid = world.get_system("S1_grid")
	ok(grid != null, "S1_grid should exist")
	if grid == null:
		return
	var ctrl = BuildController.new()
	ctrl.setup(world, null)
	ctrl.select_tool("belt")
	eq(ctrl.get_tool_id(), "belt", "belt tool selected")
	eq(ctrl.get_dir(), Protocol.DIR_EAST, "belt default dir EAST")

	# 第一格用 place_at。
	var start := Vector2i(3, 4)
	ok(ctrl.place_at(start), "place first belt at (3,4)")
	world.drain_events()
	world.step()
	var evs: Array = world.drain_events()
	eq(int(grid.get_kind(0, start)), Protocol.TILE_BELT, "first belt kind")
	eq(int(grid.get_dir(0, start)), Protocol.DIR_EAST, "first belt dir")
	eq(_events_of(evs, Protocol.EVT_TILE_PLACED).size(), 1, "one tile_placed event for first belt")

	# 拖拽连铺：东 → 南 → 西 → 西 → 北。
	var chain_steps := [
		[start, Vector2i(4, 4), Protocol.DIR_EAST],
		[Vector2i(4, 4), Vector2i(4, 5), Protocol.DIR_SOUTH],
		[Vector2i(4, 5), Vector2i(3, 5), Protocol.DIR_WEST],
		[Vector2i(3, 5), Vector2i(2, 5), Protocol.DIR_WEST],
		[Vector2i(2, 5), Vector2i(2, 4), Protocol.DIR_NORTH],
	]
	for st in chain_steps:
		ok(ctrl.drag_belt_step(st[0], st[1]), "drag_belt_step %s -> %s should succeed" % [str(st[0]), str(st[1])])
	# 尚未 step：不应已经落到网格上。
	eq(int(grid.get_kind(0, Vector2i(4, 4))), Protocol.TILE_EMPTY, "dragged belts should stay queued until step")
	world.drain_events()
	world.step()
	evs = world.drain_events()
	for st in chain_steps:
		var to_cell: Vector2i = st[1]
		eq(int(grid.get_kind(0, to_cell)), Protocol.TILE_BELT, "belt kind at %s" % str(to_cell))
		eq(int(grid.get_dir(0, to_cell)), int(st[2]), "belt dir at %s" % str(to_cell))

	# 事件里的落格与方向与网格一致。
	var placed_cells := {}
	for ev in _events_of(evs, Protocol.EVT_TILE_PLACED):
		var p: Dictionary = ev.get("payload", {})
		placed_cells[p.get("cell", null)] = int(p.get("dir", -999))
	for st in chain_steps:
		eq(placed_cells.get(st[1], -999), int(st[2]), "tile_placed dir at %s" % str(st[1]))

	# 非相邻（距离 2 / 相同格 / 对角）返回 false 且不入队。
	world.drain_events()
	not_ok(ctrl.drag_belt_step(Vector2i(7, 1), Vector2i(9, 1)), "distance-2 should fail")
	not_ok(ctrl.drag_belt_step(Vector2i(7, 1), Vector2i(7, 1)), "same cell should fail")
	not_ok(ctrl.drag_belt_step(Vector2i(7, 1), Vector2i(8, 2)), "diagonal should fail")
	not_ok(ctrl.drag_belt_step(Vector2i(7, 1), Vector2i(6, 2)), "diagonal 2 should fail")
	world.step()
	evs = world.drain_events()
	eq(_events_of(evs, Protocol.EVT_TILE_PLACED).size(), 0, "non-adjacent drags should queue nothing")
	for c in [Vector2i(9, 1), Vector2i(7, 1), Vector2i(8, 2), Vector2i(6, 2)]:
		eq(int(grid.get_kind(0, c)), Protocol.TILE_EMPTY, "cell %s should stay empty" % str(c))

	# 目标格已占用 / 越界：false 且不入队。
	not_ok(ctrl.drag_belt_step(Vector2i(4, 4), Vector2i(4, 5)), "drag into occupied cell should fail")
	not_ok(ctrl.drag_belt_step(Vector2i(0, 0), Vector2i(-1, 0)), "drag out of bounds west should fail")
	not_ok(ctrl.drag_belt_step(Vector2i(11, 0), Vector2i(12, 0)), "drag out of bounds east should fail")
	not_ok(ctrl.drag_belt_step(Vector2i(0, 0), Vector2i(0, -1)), "drag out of bounds north should fail")
	not_ok(ctrl.drag_belt_step(Vector2i(0, 7), Vector2i(0, 8)), "drag out of bounds south should fail")
	world.step()
	evs = world.drain_events()
	eq(_events_of(evs, Protocol.EVT_TILE_PLACED).size(), 0, "invalid drags should queue nothing")
	eq(_events_of(evs, Protocol.EVT_COMMAND_REJECTED).size(), 0, "invalid drags should be pre-checked")
	eq(int(grid.get_kind(0, Vector2i(12, 0))), Protocol.TILE_EMPTY, "out-of-bounds belt east should not appear")
	eq(int(grid.get_kind(0, Vector2i(0, 8))), Protocol.TILE_EMPTY, "out-of-bounds belt south should not appear")
	eq(int(grid.get_kind(0, Vector2i(-1, 0))), Protocol.TILE_EMPTY, "out-of-bounds belt west should not appear")

	ctrl.free()

# ---------------------------------------------------------------------------
# 4) 拆除：非空格移除；空格 / 越界返回 false；货架 1×2 整组移除。
# ---------------------------------------------------------------------------

func test_demolish_at_removes_tiles_and_empty_returns_false() -> void:
	var world = _new_world()
	var grid = world.get_system("S1_grid")
	var econ = world.get_system("S9_economy")
	ok(grid != null and econ != null, "grid and economy should exist")
	if grid == null or econ == null:
		return
	econ.add_cash(1000)
	var ctrl = BuildController.new()
	ctrl.setup(world, null)

	ctrl.select_tool("mill")
	ok(ctrl.place_at(Vector2i(2, 1)), "place mill")
	world.step()
	eq(int(grid.get_kind(0, Vector2i(2, 1))), Protocol.TILE_MACHINE, "mill placed")

	# 拆除工具：占用格返回 true，step 后变空并广播 tile_removed。
	ctrl.select_tool("demolish")
	eq(ctrl.get_tool_id(), "demolish", "demolish tool selected")
	not_ok(ctrl.place_at(Vector2i(0, 0)), "demolish tool should not place tiles")
	ok(ctrl.demolish_at(Vector2i(2, 1)), "demolish occupied cell should return true")
	eq(int(grid.get_kind(0, Vector2i(2, 1))), Protocol.TILE_MACHINE, "tile should remain before step")
	world.drain_events()
	world.step()
	var evs: Array = world.drain_events()
	eq(int(grid.get_kind(0, Vector2i(2, 1))), Protocol.TILE_EMPTY, "mill removed after step")
	ok(grid.get_meta(0, Vector2i(2, 1)).is_empty(), "meta should be cleared after removal")
	var removed: Array = _events_of(evs, Protocol.EVT_TILE_REMOVED)
	ok(removed.size() >= 1, "EVT_TILE_REMOVED should be emitted")
	var found_removed: bool = false
	for ev in removed:
		var p: Dictionary = ev.get("payload", {})
		if p.get("cell", null) == Vector2i(2, 1) and int(p.get("floor", -1)) == 0:
			found_removed = true
			eq(int(p.get("kind", -1)), Protocol.TILE_MACHINE, "removed kind")
	ok(found_removed, "tile_removed should reference (2,1)")

	# 空格 / 越界 / 非法楼层返回 false 且不入队（不产生 rejected 事件）。
	world.drain_events()
	not_ok(ctrl.demolish_at(Vector2i(2, 1)), "demolish empty cell should return false")
	not_ok(ctrl.demolish_at(Vector2i(0, 0)), "demolish never-used cell should return false")
	not_ok(ctrl.demolish_at(Vector2i(-1, 0)), "demolish out-of-bounds negative should return false")
	not_ok(ctrl.demolish_at(Vector2i(12, 0)), "demolish out-of-bounds x should return false")
	not_ok(ctrl.demolish_at(Vector2i(2, 1), 4), "demolish invalid floor should return false")
	world.step()
	evs = world.drain_events()
	eq(_events_of(evs, Protocol.EVT_TILE_REMOVED).size(), 0, "empty demolish should queue nothing")
	eq(_events_of(evs, Protocol.EVT_COMMAND_REJECTED).size(), 0, "empty demolish should be pre-checked")

	# 货架 1×2：拆除第二格也会整组移除。
	ctrl.select_tool("shelf")
	ok(ctrl.place_at(Vector2i(8, 2)), "place shelf at (8,2) facing east")
	world.step()
	eq(int(grid.get_kind(0, Vector2i(8, 2))), Protocol.TILE_SHELF, "shelf anchor")
	eq(int(grid.get_kind(0, Vector2i(9, 2))), Protocol.TILE_SHELF, "shelf second cell")
	ctrl.select_tool("demolish")
	ok(ctrl.demolish_at(Vector2i(9, 2)), "demolish shelf second cell should return true")
	world.step()
	eq(int(grid.get_kind(0, Vector2i(8, 2))), Protocol.TILE_EMPTY, "shelf anchor removed")
	eq(int(grid.get_kind(0, Vector2i(9, 2))), Protocol.TILE_EMPTY, "shelf second cell removed")
	not_ok(ctrl.demolish_at(Vector2i(8, 2)), "demolish removed shelf anchor should return false")

	ctrl.free()

# ---------------------------------------------------------------------------
# 5) 加层 + 垂直带跨层规则 + 显式 floor 参数。
# ---------------------------------------------------------------------------

func test_add_floor_and_vertical_belt_between_floors() -> void:
	var world = _new_world()
	var grid = world.get_system("S1_grid")
	var econ = world.get_system("S9_economy")
	ok(grid != null and econ != null, "grid and economy should exist")
	if grid == null or econ == null:
		return
	eq(int(grid.get_floor_count()), 1, "initial floor count")
	econ.add_cash(5000)
	var ctrl = BuildController.new()
	ctrl.setup(world, null)

	# 只有一层时垂直带 VERT_UP 不合法（无相邻楼层）。
	ctrl.select_tool("vertical_belt")
	eq(ctrl.get_dir(), Protocol.VERT_UP, "vertical_belt dir VERT_UP")
	not_ok(ctrl.place_at(Vector2i(1, 1)), "vertical_belt up on single floor should fail")
	world.step()
	var evs: Array = world.drain_events()
	eq(int(grid.get_kind(0, Vector2i(1, 1))), Protocol.TILE_EMPTY, "no vertical belt on single floor")
	eq(_events_of(evs, Protocol.EVT_COMMAND_REJECTED).size(), 0, "single-floor vertical belt rejection should be pre-checked")

	# 加层。
	var cash0: int = int(econ.get_cash())
	var floor_cost: int = int(grid.get_add_floor_cost())
	ok(floor_cost > 0, "add floor cost should be positive")
	ctrl.add_floor()
	eq(int(grid.get_floor_count()), 1, "add_floor should queue until step")
	world.drain_events()
	world.step()
	evs = world.drain_events()
	eq(int(grid.get_floor_count()), 2, "floor count after add_floor + step")
	eq(int(econ.get_cash()), cash0 - floor_cost, "add floor should charge its cost")
	eq(_events_of(evs, Protocol.EVT_FLOOR_ADDED).size(), 1, "EVT_FLOOR_ADDED emitted")
	eq(grid.get_floor_size(1), grid.get_floor_size(0), "new floor size should match floor 0")

	# floor 0 放 vertical_belt(VERT_UP) 合法。
	ctrl.select_tool("vertical_belt")
	ok(ctrl.place_at(Vector2i(1, 1)), "vertical_belt VERT_UP at floor 0 should be allowed once floor 1 exists")
	# 旋转到 VERT_DOWN：floor 0 下方无楼层 → 不合法。
	ctrl.rotate()
	eq(ctrl.get_dir(), Protocol.VERT_DOWN, "rotated to VERT_DOWN")
	not_ok(ctrl.place_at(Vector2i(4, 4)), "vertical_belt VERT_DOWN on floor 0 should fail")
	# floor 1 上 VERT_DOWN → 通向 floor 0，合法。
	ok(ctrl.place_at(Vector2i(2, 1), 1), "vertical_belt VERT_DOWN on floor 1 should be allowed")
	world.drain_events()
	world.step()
	evs = world.drain_events()
	eq(int(grid.get_kind(0, Vector2i(1, 1))), Protocol.TILE_VERTICAL_BELT, "vertical belt on floor 0")
	eq(int(grid.get_dir(0, Vector2i(1, 1))), Protocol.VERT_UP, "floor 0 vertical belt dir VERT_UP")
	eq(int(grid.get_kind(1, Vector2i(2, 1))), Protocol.TILE_VERTICAL_BELT, "vertical belt on floor 1")
	eq(int(grid.get_dir(1, Vector2i(2, 1))), Protocol.VERT_DOWN, "floor 1 vertical belt dir VERT_DOWN")
	eq(int(grid.get_kind(0, Vector2i(4, 4))), Protocol.TILE_EMPTY, "rejected VERT_DOWN cell stays empty")

	# 显式 floor 参数 + DIR_NONE 动线格。
	ctrl.select_tool("walkway")
	eq(ctrl.get_dir(), Protocol.DIR_NONE, "walkway dir DIR_NONE")
	ok(ctrl.place_at(Vector2i(3, 3), 1), "place walkway on floor 1 via floor param")
	world.step()
	eq(int(grid.get_kind(1, Vector2i(3, 3))), Protocol.TILE_WALKWAY, "walkway on floor 1")
	eq(int(grid.get_kind(0, Vector2i(3, 3))), Protocol.TILE_EMPTY, "floor 0 untouched by explicit floor placement")
	eq(int(grid.get_dir(1, Vector2i(3, 3))), Protocol.DIR_NONE, "walkway dir stored as DIR_NONE")

	# 无 view 时默认楼层仍是 0。
	ctrl.select_tool("belt")
	ok(ctrl.place_at(Vector2i(0, 0)), "place belt with default floor (no view -> floor 0)")
	world.step()
	eq(int(grid.get_kind(0, Vector2i(0, 0))), Protocol.TILE_BELT, "default floor placement goes to floor 0")
	eq(int(grid.get_kind(1, Vector2i(0, 0))), Protocol.TILE_EMPTY, "floor 1 untouched by default-floor belt")

	ctrl.free()

# ---------------------------------------------------------------------------
# 6) 买不起 / 未知工具 / 未知命令 / 畸形载荷 / world=null 降级。
# ---------------------------------------------------------------------------

func test_cannot_afford_and_unknown_inputs_are_safe() -> void:
	var world = _new_world()
	var grid = world.get_system("S1_grid")
	var econ = world.get_system("S9_economy")
	ok(grid != null and econ != null, "grid and economy should exist")
	if grid == null or econ == null:
		return
	econ.add_cash(1000)
	var ctrl = BuildController.new()
	ctrl.setup(world, null)
	ctrl.select_tool("mill")

	# 买不起：现金清零后 place_at 返回 false 且不入队。
	econ.spend(int(econ.get_cash()))
	eq(int(econ.get_cash()), 0, "cash drained to 0")
	not_ok(ctrl.place_at(Vector2i(2, 1)), "place mill with 0 cash should return false")
	world.drain_events()
	world.step()
	var evs: Array = world.drain_events()
	eq(int(grid.get_kind(0, Vector2i(2, 1))), Protocol.TILE_EMPTY, "unaffordable mill should not be placed")
	eq(_events_of(evs, Protocol.EVT_TILE_PLACED).size(), 0, "unaffordable place should queue nothing")
	eq(_events_of(evs, Protocol.EVT_COMMAND_REJECTED).size(), 0, "unaffordable place should be pre-checked")
	eq(int(econ.get_cash()), 0, "cash should stay 0")

	# 买不起时加层：不崩溃、楼层数不变（控制器不预检加层，由 sim 拒绝）。
	ctrl.add_floor()
	world.step()
	evs = world.drain_events()
	eq(int(grid.get_floor_count()), 1, "unaffordable add_floor should keep 1 floor")

	# 补足资金后同格可正常放置。
	econ.add_cash(500)
	ok(ctrl.place_at(Vector2i(2, 1)), "place mill after topping up cash")
	world.step()
	eq(int(grid.get_kind(0, Vector2i(2, 1))), Protocol.TILE_MACHINE, "mill placed after top-up")
	eq(int(econ.get_cash()), 440, "cash after mill (500 - 60)")

	# 未知工具：不崩溃、当前工具保持不变。
	econ.add_cash(1000)
	ctrl.select_tool("kneader")
	ctrl.select_tool("no_such_tool")
	eq(ctrl.get_tool_id(), "kneader", "unknown tool should not change current tool")
	ctrl.select_tool("")
	eq(ctrl.get_tool_id(), "kneader", "empty tool id should not change current tool")
	ok(ctrl.get_tool_name() != "", "get_tool_name should stay non-empty")

	# 未知命令：world.step 不崩溃并广播 command_rejected。
	world.drain_events()
	world.queue_command(&"no_such_command", {"x": 1})
	world.step()
	evs = world.drain_events()
	var rejected: Array = _events_of(evs, Protocol.EVT_COMMAND_REJECTED)
	ok(rejected.size() >= 1, "unknown command should emit command_rejected")
	var found_unknown: bool = false
	for ev in rejected:
		var p: Dictionary = ev.get("payload", {})
		if String(p.get("type", "")) == "no_such_command" and String(p.get("reason", "")) == "unhandled_command":
			found_unknown = true
	ok(found_unknown, "unknown command rejection should carry unhandled_command reason")

	# 畸形载荷命令：不崩溃、不污染网格。
	world.queue_command(Protocol.CMD_PLACE_TILE, {"floor": 0, "cell": "bad"})
	world.queue_command(Protocol.CMD_REMOVE_TILE, {"floor": 0, "cell": null})
	world.queue_command(Protocol.CMD_ROTATE_TILE, {})
	world.step()
	evs = world.drain_events()
	ok(_events_of(evs, Protocol.EVT_COMMAND_REJECTED).size() >= 1, "malformed commands should be rejected safely")
	eq(int(grid.get_kind(0, Vector2i(2, 1))), Protocol.TILE_MACHINE, "malformed commands should not disturb existing tile")

	# 控制器在 world=null / view=null 下全部公开方法均安全降级。
	var isolated = BuildController.new()
	isolated.setup(null, null)
	not_ok(isolated.place_at(Vector2i(1, 1)), "place_at without world should return false")
	not_ok(isolated.demolish_at(Vector2i(1, 1)), "demolish_at without world should return false")
	not_ok(isolated.drag_belt_step(Vector2i(1, 1), Vector2i(2, 1)), "drag_belt_step without world should return false")
	isolated.add_floor()
	isolated.expand_floor()
	isolated.rotate()
	isolated.select_tool("mill")
	eq(isolated.get_hover_cell(), Vector2i(-1, -1), "hover cell without view should be (-1,-1)")
	eq(isolated.get_tool_id(), "mill", "tool selection should still work without world")
	not_ok(isolated.place_at(Vector2i(1, 1)), "place_at still false after selecting mill without world")
	isolated.free()

	ctrl.free()

# ---------------------------------------------------------------------------
# 7) BuildToolbar：null 控制器 / 真实控制器构建节点树 / 按钮驱动 controller。
# ---------------------------------------------------------------------------

func test_build_toolbar_builds_and_drives_controller() -> void:
	var toolbar = BuildToolbar.new()
	ok(toolbar is Node, "BuildToolbar script should instantiate as Node")
	if not (toolbar is Node):
		return
	toolbar.setup(null)
	ok(toolbar.get_child_count() >= 1, "toolbar with null controller should still build its root")
	eq(toolbar.get_child_count(), 1, "toolbar should have exactly one UI root")
	var rotate_btn = toolbar.find_child("RotateButton", true, false)
	var add_btn = toolbar.find_child("AddFloorButton", true, false)
	var expand_btn = toolbar.find_child("ExpandFloorButton", true, false)
	var tool_row = toolbar.find_child("ToolRow", true, false)
	ok(rotate_btn is Button, "RotateButton should exist")
	ok(add_btn is Button, "AddFloorButton should exist")
	ok(expand_btn is Button, "ExpandFloorButton should exist")
	ok(tool_row is HBoxContainer, "ToolRow should exist")
	if rotate_btn is Button:
		ok(rotate_btn.disabled, "rotate button should be disabled without controller")
	if add_btn is Button:
		ok(add_btn.disabled, "add floor button should be disabled without controller")
	if tool_row is HBoxContainer:
		eq(tool_row.get_child_count(), 1, "null controller should show the no-tools placeholder")
		ok(tool_row.find_child("NoToolsLabel", true, false) is Label, "NoToolsLabel placeholder should exist")
	toolbar.refresh()  # 未连接 controller 时 refresh 不崩

	# 接入真实 controller。
	var world = _new_world()
	var grid = world.get_system("S1_grid")
	var econ = world.get_system("S9_economy")
	ok(grid != null and econ != null, "grid and economy should exist")
	if grid == null or econ == null:
		toolbar.free()
		return
	econ.add_cash(5000)
	var ctrl = BuildController.new()
	ctrl.setup(world, null)
	toolbar.setup(ctrl)
	eq(toolbar.get_child_count(), 1, "re-setup should replace UI root without leaking the old one")

	rotate_btn = toolbar.find_child("RotateButton", true, false)
	add_btn = toolbar.find_child("AddFloorButton", true, false)
	expand_btn = toolbar.find_child("ExpandFloorButton", true, false)
	tool_row = toolbar.find_child("ToolRow", true, false)
	ok(rotate_btn is Button and not rotate_btn.disabled, "rotate button should be enabled with controller")
	ok(add_btn is Button and not add_btn.disabled, "add floor button should be enabled with controller")
	ok(expand_btn is Button and not expand_btn.disabled, "expand floor button should be enabled with controller")

	var tools: Array = ctrl.get_tools()
	ok(tools.size() >= 19, "controller should expose tools")
	if tool_row is HBoxContainer:
		eq(tool_row.get_child_count(), tools.size(), "one tool button per controller tool")

	# 通过按钮文本找到磨粉机 / 传送带按钮并点击 → 控制器切换工具、高亮同步。
	var mill_btn: Button = null
	var belt_btn: Button = null
	var vb_btn: Button = null
	if tool_row is HBoxContainer:
		for child in tool_row.get_children():
			if child is Button:
				if child.text == "磨粉机":
					mill_btn = child
				elif child.text == "传送带":
					belt_btn = child
				elif child.text == "垂直带":
					vb_btn = child
	ok(mill_btn != null, "mill tool button should exist")
	ok(belt_btn != null, "belt tool button should exist")
	ok(vb_btn != null, "vertical_belt tool button should exist")
	if mill_btn != null and belt_btn != null:
		mill_btn.pressed.emit()
		eq(ctrl.get_tool_id(), "mill", "pressing mill button should select mill tool")
		ok(mill_btn.button_pressed, "mill button should be highlighted after press")
		not_ok(belt_btn.button_pressed, "old tool button should not stay pressed")

	if rotate_btn is Button:
		eq(rotate_btn.text, "旋转 →", "rotate button should show mill EAST dir")
		rotate_btn.pressed.emit()
		eq(ctrl.get_dir(), Protocol.DIR_SOUTH, "rotate button should rotate controller dir")
		eq(rotate_btn.text, "旋转 ↓", "rotate button text should update after rotate")
		rotate_btn.pressed.emit()
		eq(ctrl.get_dir(), Protocol.DIR_WEST, "second rotate")
		eq(rotate_btn.text, "旋转 ←", "rotate text WEST")
		rotate_btn.pressed.emit()
		eq(ctrl.get_dir(), Protocol.DIR_NORTH, "third rotate")
		eq(rotate_btn.text, "旋转 ↑", "rotate text NORTH")
		rotate_btn.pressed.emit()
		eq(ctrl.get_dir(), Protocol.DIR_EAST, "fourth rotate returns to EAST")
		eq(rotate_btn.text, "旋转 →", "rotate text back to EAST")

	# 垂直带按钮：旋转文本 上 ↔ 下。
	if vb_btn != null:
		vb_btn.pressed.emit()
	eq(ctrl.get_tool_id(), "vertical_belt", "pressing vertical_belt button should select it")
	if rotate_btn is Button:
		eq(rotate_btn.text, "旋转 上", "rotate text for vertical belt UP")
		rotate_btn.pressed.emit()
		eq(ctrl.get_dir(), Protocol.VERT_DOWN, "rotate button toggles vertical belt down")
		eq(rotate_btn.text, "旋转 下", "rotate text for vertical belt DOWN")
		rotate_btn.pressed.emit()
		eq(ctrl.get_dir(), Protocol.VERT_UP, "rotate button toggles vertical belt back up")
		eq(rotate_btn.text, "旋转 上", "rotate text back to UP")

	# 加层 / 扩面积按钮驱动 controller → world.step 生效。
	world.drain_events()
	if add_btn is Button:
		add_btn.pressed.emit()
	world.step()
	var evs: Array = world.drain_events()
	eq(int(grid.get_floor_count()), 2, "add floor button should add a floor after step")
	eq(_events_of(evs, Protocol.EVT_FLOOR_ADDED).size(), 1, "add floor button should emit floor_added")
	if expand_btn is Button:
		expand_btn.pressed.emit()
	world.step()
	world.drain_events()
	eq(grid.get_floor_size(0), Vector2i(16, 12), "expand floor button should expand floor 0 by 2 cells per side")

	toolbar.refresh()
	eq(toolbar.get_child_count(), 1, "refresh should not rebuild or leak the UI root")
	toolbar.free()
	ctrl.free()

# ---------------------------------------------------------------------------
# 8) PrototypeView 新增拾取/悬停 API + main.gd 接线。
# ---------------------------------------------------------------------------

func test_view_build_api_and_main_wiring() -> void:
	var world = _new_world()
	var view = PrototypeView.new()
	view.setup(world)
	for m in ["screen_to_cell", "cell_to_world", "get_grid_size", "set_hover_cell", "clear_hover"]:
		ok(view.has_method(m), "PrototypeView should implement " + m)
	eq(view.get_grid_size(), Vector2i(12, 8), "view grid size should follow floor 0")

	# cell_to_world：格子中心世界坐标，相邻格间距 1.0，整层绕原点对称。
	var p00: Vector3 = view.cell_to_world(Vector2i(0, 0))
	var p10: Vector3 = view.cell_to_world(Vector2i(1, 0))
	var p01: Vector3 = view.cell_to_world(Vector2i(0, 1))
	var p_last: Vector3 = view.cell_to_world(Vector2i(11, 7))
	ok(p00.is_finite(), "cell_to_world(0,0) should be finite")
	ok(absf((p10 - p00).x - 1.0) < 0.0001, "east neighbour should be +1 on X")
	ok(absf((p10 - p00).z) < 0.0001, "east neighbour should not move on Z")
	ok(absf((p01 - p00).z - 1.0) < 0.0001, "south neighbour should be +1 on Z")
	ok(absf((p01 - p00).x) < 0.0001, "south neighbour should not move on X")
	ok(absf(p00.x + p_last.x) < 0.0001 and absf(p00.z + p_last.z) < 0.0001, "grid should be centered on origin")

	# 无头（view 不在场景树）：screen_to_cell 安全返回 ok=false。
	var res = view.screen_to_cell(Vector2(640, 360))
	ok(res is Dictionary, "screen_to_cell should return a Dictionary")
	if res is Dictionary:
		not_ok(bool(res.get("ok", true)), "screen_to_cell outside tree should return ok=false")
		ok(res.has("cell") and res.has("floor"), "screen_to_cell should carry cell/floor keys")

	# 悬停预览：所有 tile kind + 拆除 + 1×2 货架 + 垂直带方向，均能构建且重复调用不泄漏节点。
	var hover = view.find_child("HoverPreview", true, false)
	var kinds: Array = [
		Protocol.TILE_BELT, Protocol.TILE_VERTICAL_BELT, Protocol.TILE_MACHINE, Protocol.TILE_SHELF,
		Protocol.TILE_SOURCE, Protocol.TILE_SPLITTER, Protocol.TILE_MERGER,
		Protocol.TILE_RECYCLE_SCRAP, Protocol.TILE_RECYCLE_CASH, Protocol.TILE_WALKWAY,
		Protocol.TILE_ENTRANCE, Protocol.TILE_EXIT, Protocol.TILE_ESCALATOR,
		Protocol.TILE_CHECKOUT, Protocol.TILE_AUTO_CHECKOUT, -1,
	]
	for k in kinds:
		var kk: int = int(k)
		var dir: int = Protocol.DIR_EAST
		if kk == Protocol.TILE_VERTICAL_BELT:
			dir = Protocol.VERT_DOWN
		elif kk < 0 or kk == Protocol.TILE_WALKWAY or kk == Protocol.TILE_ENTRANCE \
				or kk == Protocol.TILE_EXIT or kk == Protocol.TILE_ESCALATOR \
				or kk == Protocol.TILE_CHECKOUT or kk == Protocol.TILE_AUTO_CHECKOUT:
			dir = Protocol.DIR_NONE
		view.set_hover_cell(Vector2i(2, 1), true, kk, dir, true)
		hover = view.find_child("HoverPreview", true, false)
		ok(hover is Node3D, "HoverPreview node should exist for kind %d" % kk)
		if hover is Node3D:
			ok(hover.visible, "hover preview should be visible for kind %d" % kk)
			ok(hover.get_child_count() > 0, "hover preview should build geometry for kind %d" % kk)

	# 相同参数重复调用幂等（不重建 / 不增加子节点）。
	view.set_hover_cell(Vector2i(2, 1), true, Protocol.TILE_MACHINE, Protocol.DIR_EAST, true)
	var n1: int = 0
	hover = view.find_child("HoverPreview", true, false)
	if hover is Node3D:
		n1 = hover.get_child_count()
	view.set_hover_cell(Vector2i(2, 1), true, Protocol.TILE_MACHINE, Protocol.DIR_EAST, true)
	hover = view.find_child("HoverPreview", true, false)
	if hover is Node3D:
		eq(hover.get_child_count(), n1, "repeated identical hover should not rebuild children")

	# show=false 与 clear_hover 均隐藏并清空子节点。
	view.set_hover_cell(Vector2i(2, 1), false, Protocol.TILE_BELT, Protocol.DIR_WEST, false)
	hover = view.find_child("HoverPreview", true, false)
	if hover is Node3D:
		not_ok(hover.visible, "show=false should hide hover preview")
		eq(hover.get_child_count(), 0, "show=false should clear hover children")
	view.set_hover_cell(Vector2i(3, 3), false, Protocol.TILE_BELT, Protocol.DIR_NORTH, true)
	view.clear_hover()
	hover = view.find_child("HoverPreview", true, false)
	if hover is Node3D:
		not_ok(hover.visible, "clear_hover should hide hover preview")
		eq(hover.get_child_count(), 0, "clear_hover should clear hover children")

	# 控制器 + 真实 view：place_at 默认楼层跟随 view.get_floor()。
	var econ = world.get_system("S9_economy")
	var grid = world.get_system("S1_grid")
	ok(econ != null and grid != null, "economy and grid should exist")
	if econ != null and grid != null:
		econ.add_cash(5000)
		var ctrl = BuildController.new()
		ctrl.setup(world, view)
		ctrl.add_floor()
		world.step()
		view.set_floor(1)
		eq(view.get_floor(), 1, "view switched to floor 1")
		ctrl.select_tool("mill")
		ok(ctrl.place_at(Vector2i(5, 1)), "place mill on view's current floor without explicit floor arg")
		world.step()
		eq(int(grid.get_kind(1, Vector2i(5, 1))), Protocol.TILE_MACHINE, "mill landed on floor 1")
		eq(int(grid.get_kind(0, Vector2i(5, 1))), Protocol.TILE_EMPTY, "floor 0 untouched by floor-1 placement")
		view.clear_hover()
		ctrl.free()
	view.free()

	# main.gd 接线：controller + build_toolbar 已创建并接入。
	var packed = load("res://src/scenes/main.tscn")
	ok(packed is PackedScene, "main.tscn should load")
	if packed is PackedScene:
		var main = (packed as PackedScene).instantiate()
		ok(main != null, "main scene should instantiate")
		if main != null:
			main._ready()
			ok(main.controller != null, "main.controller should be created")
			ok(main.build_toolbar != null, "main.build_toolbar should be created")
			eq(int(main.demo_result.get("placed", []).size()), 18, "demo placed count")
			eq(main.demo_result.get("failed", []).size(), 0, "demo failed count")
			eq(main.demo_result.get("rejected", []).size(), 0, "demo rejected count")
			if main.controller != null:
				ok(main.controller.has_method("place_at"), "controller exposes place_at")
				eq(main.controller.get_tool_id(), "belt", "controller default tool")
				ok(main.controller.get_tools().size() >= 19, "controller tools available under main")
			if main.build_toolbar != null:
				ok(main.build_toolbar.get_child_count() >= 1, "toolbar should build UI under main")
				var tr = main.build_toolbar.find_child("ToolRow", true, false)
				ok(tr is HBoxContainer, "main toolbar should contain ToolRow")
				if tr is HBoxContainer and main.controller != null:
					eq(tr.get_child_count(), main.controller.get_tools().size(), "main toolbar tool buttons should match controller tools")
			main.free()
