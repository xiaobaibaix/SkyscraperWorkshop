extends "res://src/tests/test_base.gd"
## 原型场景（main.tscn / demo_builder / prototype_view / prototype_hud）冒烟测试。
## 运行：godot --headless --path . --script res://src/tests/run_tests.gd
##
## 覆盖：
##   - 原型入口文件存在且 project.godot 的 main_scene 指向 res://src/scenes/main.tscn
##   - DemoBuilder 在 headless 下把全部演示格放进 S1 Grid（get_kind / get_dir / meta 核对）
##   - SimWorld 连续 step 600 tick 不崩，经济现金变化 / 流水有记录，S10 完成 NIGHT→DAY
##   - PrototypeView 在真实世界与缺失/畸形系统（S2/S7/S8/S4 缺口）下均能构建与刷新
##   - PrototypeHUD 构建、按钮回调、日终结算刷新与 null / 畸形数据降级
##   - main.tscn 真实接线连续推进到日终结算之后仍无异常

const SimWorld = preload("res://src/sim/world.gd")
const DemoBuilder = preload("res://src/demo/demo_builder.gd")
const PrototypeView = preload("res://src/view/prototype_view.gd")
const PrototypeHUD = preload("res://src/ui/prototype_hud.gd")
const SimClock = preload("res://src/core/sim_clock.gd")
const Protocol = preload("res://src/core/protocol.gd")

## 演示布局的期望占格（独立于 demo_builder 的 _layout() 写死，防回归）。
const EXPECTED_KINDS := {
	Vector2i(0, 7): Protocol.TILE_SOURCE,
	Vector2i(0, 6): Protocol.TILE_BELT,
	# 2×2 微型农田（锚点 (0,4) 朝北）：footprint (0,4)(1,4)(0,5)(1,5)
	Vector2i(0, 4): Protocol.TILE_MACHINE,
	Vector2i(1, 4): Protocol.TILE_MACHINE,
	Vector2i(0, 5): Protocol.TILE_MACHINE,
	Vector2i(1, 5): Protocol.TILE_MACHINE,
	Vector2i(0, 3): Protocol.TILE_BELT,
	Vector2i(1, 3): Protocol.TILE_BELT,
	Vector2i(1, 2): Protocol.TILE_BELT,
	Vector2i(1, 1): Protocol.TILE_BELT,
	Vector2i(2, 1): Protocol.TILE_MACHINE,
	Vector2i(3, 1): Protocol.TILE_BELT,
	Vector2i(4, 1): Protocol.TILE_MACHINE,
	Vector2i(5, 1): Protocol.TILE_BELT,
	Vector2i(6, 1): Protocol.TILE_MACHINE,
	Vector2i(7, 1): Protocol.TILE_BELT,
	Vector2i(7, 2): Protocol.TILE_BELT,
	Vector2i(8, 2): Protocol.TILE_SHELF,
	Vector2i(9, 2): Protocol.TILE_SHELF,  # 货架第二格（锚点 (8,2) + EAST）
	Vector2i(4, 3): Protocol.TILE_ENTRANCE,
	Vector2i(5, 3): Protocol.TILE_WALKWAY,
	Vector2i(6, 3): Protocol.TILE_WALKWAY,
	Vector2i(7, 3): Protocol.TILE_WALKWAY,
	Vector2i(8, 3): Protocol.TILE_WALKWAY,
	Vector2i(9, 3): Protocol.TILE_WALKWAY,
	Vector2i(10, 3): Protocol.TILE_CHECKOUT,
	Vector2i(11, 3): Protocol.TILE_EXIT,
}

const EXPECTED_MACHINES := {
	Vector2i(0, 4): "farm",
	Vector2i(2, 1): "mill",
	Vector2i(4, 1): "kneader",
	Vector2i(6, 1): "bread_oven",
}

# ---------------------------------------------------------------------------
# 测试桩：模拟并行模块尚未实现 / 返回畸形数据的世界
# ---------------------------------------------------------------------------

class _FakeWorld:
	extends RefCounted
	var tick: int = 0
	var data = null
	var events = null
	var systems: Array = []
	var _sys: Dictionary = {}
	func get_system(id: String):
		return _sys.get(id, null)

class _EmptySystem:
	extends RefCounted
	func module_id() -> String:
		return ""

class _StubBelt:
	extends RefCounted
	func module_id() -> String:
		return "S2_belt"
	# 故意不实现 iter_ids / get_item（模拟空壳模块）

class _StubRetail:
	extends RefCounted
	func module_id() -> String:
		return "S7_retail"
	func get_shelf_total(_floor: int, _cell: Vector2i):
		return "bad"  # 返回非数值：视图必须安全跳过

class _StubCustomer:
	extends RefCounted
	func module_id() -> String:
		return "S8_customer"
	# 故意不实现 get_customer_positions

class _StubProduction:
	extends RefCounted
	func module_id() -> String:
		return "S4_production"
	func get_machine_state(_floor: int, _cell: Vector2i):
		return 42  # 返回非 Dictionary：视图必须安全跳过

class _FakeView:
	extends RefCounted
	var _floor: int = 0
	var _count: int = 2
	func get_floor() -> int:
		return _floor
	func set_floor(f: int) -> void:
		_floor = clampi(f, 0, _count - 1)
	func get_floor_count() -> int:
		return _count

class _BadWorld:
	extends RefCounted
	var tick: int = 0
	func get_system(id: String):
		if id == "S10_day_cycle":
			return _BadS10.new()
		return null

class _BadS10:
	extends RefCounted
	func get_day():
		return "not_a_day"
	func get_phase():
		return "day"
	func get_phase_progress():
		return "not_a_float"
	func get_phase_name():
		return 123

# ---------------------------------------------------------------------------
# 辅助
# ---------------------------------------------------------------------------

func _make_world():
	var world = SimWorld.new(1)
	world.setup("res://src/data")
	DemoBuilder.build(world)
	return world

func _step_collect(world, ticks: int) -> Array:
	var out: Array = []
	for _i in range(ticks):
		world.step()
		out.append_array(world.drain_events())
	return out

# ---------------------------------------------------------------------------
# 测试
# ---------------------------------------------------------------------------

func test_prototype_files_exist_and_main_scene_configured() -> void:
	var files := [
		"res://src/scenes/main.tscn",
		"res://src/main.gd",
		"res://src/view/prototype_view.gd",
		"res://src/demo/demo_builder.gd",
		"res://src/ui/prototype_hud.gd",
	]
	for p in files:
		ok(FileAccess.file_exists(p), "missing file: " + p)
	eq(String(ProjectSettings.get_setting("application/run/main_scene", "")), "res://src/scenes/main.tscn", "main_scene setting")
	var scene = load("res://src/scenes/main.tscn")
	ok(scene != null and scene is PackedScene, "main.tscn should load as PackedScene")
	if scene is PackedScene:
		var inst = (scene as PackedScene).instantiate()
		ok(inst is Node3D, "main.tscn root should be Node3D")
		if inst != null:
			inst.free()

func test_demo_builder_places_all_demo_tiles() -> void:
	var world = SimWorld.new(1)
	ok(world.setup("res://src/data"), "world.setup should succeed")
	var res = DemoBuilder.build(world)
	ok(res is Dictionary, "DemoBuilder.build should return Dictionary")
	var placed: Array = res.get("placed", [])
	var failed: Array = res.get("failed", [])
	var rejected: Array = res.get("rejected", [])
	eq(failed.size(), 0, "demo failed list should be empty: " + str(failed))
	eq(rejected.size(), 0, "demo rejected list should be empty: " + str(rejected))
	eq(placed.size(), 23, "demo should place 23 layout entries")
	# 23 条布局项 + 货架第二格 1 + 农田 footprint 多出 3 格 = 27 个非空格
	eq(EXPECTED_KINDS.size(), 27, "expected cells table size")

	var grid = world.get_system("S1_grid")
	ok(grid != null and grid.has_method("get_kind"), "S1_grid should exist")
	if grid == null or not grid.has_method("get_kind"):
		return
	for cell in EXPECTED_KINDS.keys():
		var want: int = int(EXPECTED_KINDS[cell])
		eq(int(grid.get_kind(0, cell)), want, "tile kind at %s" % str(cell))

	# 方向核对：传送带 / 货架 / 进货口 / 机器
	eq(int(grid.get_dir(0, Vector2i(0, 7))), Protocol.DIR_NORTH, "source dir")
	eq(int(grid.get_dir(0, Vector2i(0, 6))), Protocol.DIR_NORTH, "belt(0,6) dir")
	eq(int(grid.get_dir(0, Vector2i(0, 4))), Protocol.DIR_NORTH, "farm dir")
	eq(int(grid.get_dir(0, Vector2i(1, 1))), Protocol.DIR_EAST, "belt(1,1) dir")
	eq(int(grid.get_dir(0, Vector2i(3, 1))), Protocol.DIR_EAST, "belt(3,1) dir")
	eq(int(grid.get_dir(0, Vector2i(5, 1))), Protocol.DIR_EAST, "belt(5,1) dir")
	eq(int(grid.get_dir(0, Vector2i(7, 1))), Protocol.DIR_SOUTH, "belt(7,1) dir")
	eq(int(grid.get_dir(0, Vector2i(7, 2))), Protocol.DIR_EAST, "belt(7,2) dir")
	eq(int(grid.get_dir(0, Vector2i(8, 2))), Protocol.DIR_EAST, "shelf(8,2) dir")
	eq(int(grid.get_dir(0, Vector2i(10, 3))), Protocol.DIR_NONE, "checkout has no dir")

	# 货架两格同属一个 occupant
	if grid.has_method("get_occupant"):
		var occ_a: int = int(grid.get_occupant(0, Vector2i(8, 2)))
		var occ_b: int = int(grid.get_occupant(0, Vector2i(9, 2)))
		ok(occ_a > 0, "shelf anchor occupant should be assigned")
		eq(occ_b, occ_a, "shelf second cell should share occupant")

	# 机器 meta 核对（走脚本覆写的 get_meta(floor, cell)）
	if grid.has_method("get_meta"):
		for cell in EXPECTED_MACHINES.keys():
			var meta = grid.get_meta(0, cell)
			ok(meta is Dictionary, "machine meta at %s should be Dictionary" % str(cell))
			if meta is Dictionary:
				eq(String((meta as Dictionary).get("machine", "")), String(EXPECTED_MACHINES[cell]), "machine id at %s" % str(cell))

	# 系统注册核对：S4 机器、S7 货架/收银台、S6 收银员、S8 动线、S10 演示节奏
	var prod = world.get_system("S4_production")
	if prod != null and prod.has_method("has_machine"):
		ok(bool(prod.has_machine(0, Vector2i(0, 7))), "S4 should register source")
		ok(bool(prod.has_machine(0, Vector2i(0, 4))), "S4 should register farm at anchor")
		ok(bool(prod.has_machine(0, Vector2i(1, 5))), "S4 should register farm on every footprint cell")
		ok(bool(prod.has_machine(0, Vector2i(2, 1))), "S4 should register mill")
		ok(bool(prod.has_machine(0, Vector2i(4, 1))), "S4 should register kneader")
		ok(bool(prod.has_machine(0, Vector2i(6, 1))), "S4 should register bread_oven")
	var retail = world.get_system("S7_retail")
	if retail != null and retail.has_method("get_shelf_capacity"):
		ok(int(retail.get_shelf_capacity()) > 0, "S7 shelf capacity should be positive")
	if retail != null and retail.has_method("get_checkout_state"):
		var cs = retail.get_checkout_state(0, Vector2i(10, 3))
		ok(cs is Dictionary and bool((cs as Dictionary).get("staffed", false)), "checkout should be staffed by 1 cashier")
	var wf = world.get_system("S6_workforce")
	if wf != null and wf.has_method("get_cashier_count"):
		eq(int(wf.get_cashier_count()), 1, "demo should assign 1 cashier")
	var cust = world.get_system("S8_customer")
	if cust != null and cust.has_method("validate_layout"):
		var problems = cust.validate_layout()
		ok(problems is Array and (problems as Array).is_empty(), "customer flow layout should be valid: " + str(problems))

	# 演示资金注入与花费
	var econ = world.get_system("S9_economy")
	ok(econ != null, "S9_economy should exist")
	if econ != null:
		var cash: int = int(econ.get_cash())
		ok(cash > 0, "cash should be positive after demo build, got %d" % cash)
		ok(cash < 150 + DemoBuilder.DEMO_CASH, "demo tiles should have spent some cash, got %d" % cash)
	var s10 = world.get_system("S10_day_cycle")
	ok(s10 != null, "S10_day_cycle should exist")
	if s10 != null:
		eq(int(s10.get_day()), 1, "start day")
		eq(int(s10.get_phase()), Protocol.PHASE_NIGHT, "start phase should be NIGHT")
		eq(int(s10.get_phase_ticks_total()), DemoBuilder.DEMO_NIGHT_TICKS, "demo night ticks should be configured")

func test_world_steps_600_ticks_economy_and_customers() -> void:
	var world = _make_world()
	var econ = world.get_system("S9_economy")
	var s10 = world.get_system("S10_day_cycle")
	ok(econ != null and s10 != null, "economy and day cycle should exist")
	if econ == null or s10 == null:
		return
	var cash0: int = int(econ.get_cash())
	var counts := {}
	var saw_night_to_day := false
	var saw_day_settled := false
	var produced_bread := false
	var tick0: int = int(world.tick)
	world.drain_events()
	for _i in range(600):
		world.step()
		var evs: Array = world.drain_events()
		for ev in evs:
			if not (ev is Dictionary):
				continue
			var t := String(ev.get("type", ""))
			counts[t] = int(counts.get(t, 0)) + 1
			var p = ev.get("payload", {})
			var payload: Dictionary = p if p is Dictionary else {}
			if t == String(Protocol.EVT_PHASE_CHANGED):
				if int(payload.get("prev_phase", -1)) == Protocol.PHASE_NIGHT and int(payload.get("phase", -1)) == Protocol.PHASE_DAY:
					saw_night_to_day = true
			elif t == String(Protocol.EVT_DAY_SETTLED):
				if int(payload.get("report", {}).get("day", 0) if payload.get("report", {}) is Dictionary else 0) == 1:
					saw_day_settled = true
			elif t == String(Protocol.EVT_ITEM_PRODUCED):
				if String(payload.get("item_type", "")) == "bread":
					produced_bread = true
	eq(int(world.tick), tick0 + 600, "tick should advance exactly 600")
	ok(int(counts.get(String(Protocol.EVT_ITEM_PRODUCED), 0)) > 0, "production should emit item_produced")
	ok(produced_bread, "demo line should produce at least one bread within 600 ticks")
	ok(int(counts.get(String(Protocol.EVT_CUSTOMER_SPAWNED), 0)) > 0, "customers should spawn during the day phase")
	ok(saw_night_to_day, "S10 should complete NIGHT -> DAY")
	ok(saw_day_settled, "S10 should settle day 1 at end of DAY")
	eq(int(s10.get_day()), 2, "after 300 night + 150 day + 150 night ticks should be day 2")
	eq(int(s10.get_phase()), Protocol.PHASE_NIGHT, "should be back to NIGHT on day 2")

	# 经济：现金有变化，或当日/历史流水有记录
	var cash1: int = int(econ.get_cash())
	var report: Dictionary = econ.get_last_report() if econ.has_method("get_last_report") else {}
	var ledger: Dictionary = econ.get_daily_ledger() if econ.has_method("get_daily_ledger") else {}
	var ledger_has_record: bool = int(ledger.get("revenue", 0)) > 0 \
			or not (ledger.get("costs", {}) as Dictionary).is_empty() \
			or not (ledger.get("sold", {}) as Dictionary).is_empty()
	ok(cash1 != cash0 or ledger_has_record or not report.is_empty(),
			"economy should change cash or record flow (cash %d -> %d)" % [cash0, cash1])
	ok(not report.is_empty(), "day 1 settlement report should exist after DAY ends")
	if not report.is_empty():
		eq(int(report.get("day", 0)), 1, "settlement report day")
		ok(report.has("revenue") and report.has("cash"), "settlement report should include revenue and cash")

func test_day_cycle_night_to_day_transition() -> void:
	var world = _make_world()
	var s10 = world.get_system("S10_day_cycle")
	ok(s10 != null, "S10_day_cycle should exist")
	if s10 == null:
		return
	world.drain_events()
	var night_total: int = int(s10.get_phase_ticks_total())
	eq(night_total, DemoBuilder.DEMO_NIGHT_TICKS, "night total ticks")
	var evs: Array = _step_collect(world, night_total)
	eq(int(s10.get_phase()), Protocol.PHASE_DAY, "phase should be DAY after night ticks")
	eq(int(s10.get_day()), 1, "day should remain 1 after NIGHT -> DAY")
	var found := false
	for ev in evs:
		if ev is Dictionary and ev.get("type", &"") == Protocol.EVT_PHASE_CHANGED:
			var payload: Dictionary = ev.get("payload", {})
			if int(payload.get("prev_phase", -1)) == Protocol.PHASE_NIGHT \
					and int(payload.get("phase", -1)) == Protocol.PHASE_DAY \
					and int(payload.get("day", -1)) == 1:
				found = true
	ok(found, "EVT_PHASE_CHANGED {day:1, phase:DAY, prev_phase:NIGHT} should be emitted once")

	# 白班结束 → 日终结算 → 第 2 天夜班
	var day_total: int = int(s10.get_phase_ticks_total())
	eq(day_total, DemoBuilder.DEMO_DAY_TICKS, "day total ticks")
	var evs2: Array = _step_collect(world, day_total)
	eq(int(s10.get_phase()), Protocol.PHASE_NIGHT, "phase should be NIGHT after day ticks")
	eq(int(s10.get_day()), 2, "day should advance to 2")
	var settled := false
	for ev in evs2:
		if ev is Dictionary and ev.get("type", &"") == Protocol.EVT_DAY_SETTLED:
			settled = true
	ok(settled, "EVT_DAY_SETTLED should be emitted at day end")

func test_view_builds_renders_and_degrades() -> void:
	# 1) 真实世界：静态几何体 + 物品 + 机器进度条 + 货架库存 + 顾客对象池
	var world = _make_world()
	var view = PrototypeView.new()
	view.setup(world)
	ok(view.get_floor_count() == 1, "view floor count should be 1")
	ok(view.get_floor() == 0, "view initial floor should be 0")
	ok(view._static_root != null and view._static_root.get_child_count() > 0, "static floor geometry should be built")
	eq(view._static_shelves.size(), 1, "one demo shelf should be detected")
	ok(view._static_machines.size() >= 4, "source + 3 machines should be registered as static machines")
	view.set_floor(9)
	eq(view.get_floor(), 0, "set_floor should clamp to floor count")
	view.set_floor(-3)
	eq(view.get_floor(), 0, "negative floor should clamp to 0")

	# 推进到白班开始后：物品在途、机器进度条、货架有库存
	_step_collect(world, DemoBuilder.DEMO_NIGHT_TICKS + 2)
	view.refresh()
	ok(view._item_visible > 0, "items should be visible on belts/machines, got %d" % view._item_visible)
	ok(view._bar_visible >= 3, "machine bars should be visible, got %d" % view._bar_visible)
	ok(view._stock_visible > 0, "shelf stock blocks should be visible, got %d" % view._stock_visible)
	ok(view._item_nodes.size() > 0, "item pool should be allocated")

	# 再推进 40 tick（白班中，顾客已生成）
	_step_collect(world, 40)
	view.refresh()
	ok(view._cust_visible > 0, "customers should be visible during DAY, got %d" % view._cust_visible)
	ok(view._cust_nodes.size() > 0, "customer pool should be allocated")
	view.free()

	# 2) 空世界（无任何系统）：只显示空楼层，不崩溃
	var fake = _FakeWorld.new()
	var v_empty = PrototypeView.new()
	v_empty.setup(fake)
	v_empty.refresh()
	eq(v_empty.get_floor_count(), 1, "empty world floor count fallback")
	eq(v_empty._static_root.get_child_count(), 0, "empty world should build no static geometry")
	eq(v_empty._item_visible, 0, "empty world item visible")
	v_empty.set_floor(2)
	eq(v_empty.get_floor(), 0, "empty world clamp floor")
	v_empty.free()

	# 3) 真实布局 + 缺失/畸形 S2/S7/S8/S4：静态几何体照常显示，动态部分安全清空
	var world2 = _make_world()
	world2.add_system(_StubBelt.new())
	world2.add_system(_StubRetail.new())
	world2.add_system(_StubCustomer.new())
	world2.add_system(_StubProduction.new())
	var v_stub = PrototypeView.new()
	v_stub.setup(world2)
	v_stub.refresh()
	ok(v_stub._static_root.get_child_count() > 0, "static geometry should still render with stub systems")
	eq(v_stub._static_shelves.size(), 1, "shelf anchor should still be detected with stub retail")
	eq(v_stub._item_visible, 0, "stub belt should yield 0 visible items")
	eq(v_stub._cust_visible, 0, "stub customer should yield 0 visible customers")
	eq(v_stub._stock_visible, 0, "stub retail returning non-number should yield 0 stock blocks")
	eq(v_stub._bar_visible, 0, "stub production returning non-Dictionary should yield 0 bars")
	v_stub.free()

	# 4) setup(null) 不崩溃
	var v_null = PrototypeView.new()
	v_null.setup(null)
	v_null.refresh()
	eq(v_null.get_floor_count(), 1, "null world floor count fallback")
	v_null.free()

func test_hud_builds_updates_and_degrades() -> void:
	# 1) 真实世界 + 模拟 view（2 层，可切层）+ SimClock
	var world = _make_world()
	var clock = SimClock.new()
	var view = _FakeView.new()
	var hud = PrototypeHUD.new()
	hud.setup(world, clock, view)
	var econ = world.get_system("S9_economy")
	var wf = world.get_system("S6_workforce")
	eq(hud._day_label.text, "第 1 天 · 夜班", "initial day label")
	eq(hud._cash_label.text, "现金 %d" % int(econ.get_cash()), "initial cash label")
	eq(hud._workers_label.text, "工人 %d" % int(wf.get_total_workers()), "initial workers label")
	eq(hud._floor_label.text, "当前楼层 1F", "initial floor label")
	eq(hud._floor_button_list.size(), 2, "floor button count should follow view.get_floor_count")
	ok(hud._speed_buttons[1].button_pressed, "1x speed should be pressed by default")
	ok(not hud._speed_buttons[0].button_pressed, "pause should not be pressed by default")
	ok(hud._settle_body.get_child_count() >= 1, "settlement panel should show placeholder initially")

	# 按钮回调：速度与切层
	hud._on_speed_pressed(2)
	eq(clock.speed, 2, "speed button should set clock speed")
	ok(hud._speed_buttons[2].button_pressed, "2x button should be pressed")
	hud._on_floor_button_pressed(1)
	eq(view.get_floor(), 1, "floor button should call view.set_floor")
	eq(hud._floor_label.text, "当前楼层 2F", "floor label should update after switching floor")
	ok(hud._floor_button_list[1].button_pressed, "floor 2 button should be pressed")

	# 推进 450 tick 并派发事件 → 日终结算摘要应被重建
	var evs: Array = _step_collect(world, DemoBuilder.DEMO_NIGHT_TICKS + DemoBuilder.DEMO_DAY_TICKS)
	hud.on_events(evs)
	var report: Dictionary = hud._read_report()
	ok(not report.is_empty(), "HUD should read settlement report after DAY settles")
	ok(hud._settlement_sig != "__placeholder__", "settlement signature should leave placeholder")
	ok(hud._settle_body.get_child_count() > 1, "settlement rows should be rebuilt, got %d" % hud._settle_body.get_child_count())
	hud._process(0.25)
	eq(hud._day_label.text, "第 2 天 · 夜班", "day label after day settles")
	eq(hud._cash_label.text, "现金 %d" % int(econ.get_cash()), "cash label after refresh")
	hud.free()

	# 2) 全部缺失（null）：显示占位符，不崩溃
	var h_null = PrototypeHUD.new()
	h_null.setup(null, null, null)
	eq(h_null._day_label.text, "第 1 天 · 夜班", "null world day fallback")
	eq(h_null._cash_label.text, "现金 —", "null world cash fallback")
	eq(h_null._workers_label.text, "工人 —", "null world workers fallback")
	eq(h_null._floor_button_list.size(), 1, "null world floor button fallback")
	ok(h_null._settle_body.get_child_count() >= 1, "null world settlement placeholder")
	# 事件载荷缺失 / 类型异常 / 仅回退报告
	h_null.on_events([{}, {"type": Protocol.EVT_DAY_SETTLED, "payload": {}}, {"type": Protocol.EVT_DAY_SETTLED}])
	h_null.on_events([{"type": Protocol.EVT_DAY_SETTLED, "payload": {"report": {"day": 1, "revenue": 12, "cost_total": 5, "net_profit": 7, "cash": 100}}}])
	ok(h_null._settle_body.get_child_count() >= 5, "event fallback report should render settlement rows, got %d" % h_null._settle_body.get_child_count())
	h_null.free()

	# 3) 畸形 S10 返回值：类型防护回退默认值，不崩溃
	var bad = _BadWorld.new()
	var h_bad = PrototypeHUD.new()
	h_bad.setup(bad, null, null)
	eq(h_bad._day_label.text, "第 1 天 · 夜班", "bad S10 types should fall back to default day/phase")
	eq(h_bad._cash_label.text, "现金 —", "bad world without S9 should show dash")
	ok(not h_bad._speed_buttons[1].button_pressed, "missing clock should leave speed buttons unpressed")
	ok(h_bad._speed_buttons[1].disabled, "missing clock should disable speed buttons")
	h_bad.free()

func test_main_scene_wiring_runs_through_day_settlement() -> void:
	var packed = load("res://src/scenes/main.tscn")
	ok(packed is PackedScene, "main.tscn should load")
	if not (packed is PackedScene):
		return
	var main = (packed as PackedScene).instantiate()
	ok(main != null, "main scene should instantiate")
	if main == null:
		return
	# 不在树上直接触发 _ready：验证 main.gd 的真实接线（world + demo + view + hud + clock）
	main._ready()
	ok(main.world != null, "main.world should be created")
	ok(main.view != null, "main.view should be created")
	ok(main.hud != null, "main.hud should be created (HUD script exists)")
	eq(int(main.demo_result.get("placed", []).size()), 23, "main should report 23 placed demo tiles")
	eq(main.demo_result.get("failed", []).size(), 0, "main should report no failed demo tiles")
	eq(main.demo_result.get("rejected", []).size(), 0, "main should report no rejected demo commands")
	if main.world == null or main.view == null or main.hud == null:
		main.free()
		return

	# 模拟每帧 delta=0.1s（≈1 tick/帧）→ 跨过第 1 天白班结束与日终结算
	var settle_tick: int = DemoBuilder.DEMO_NIGHT_TICKS + DemoBuilder.DEMO_DAY_TICKS
	for _i in range(settle_tick + 30):
		main._process(0.1)
	var s10 = main.world.get_system("S10_day_cycle")
	var econ = main.world.get_system("S9_economy")
	ok(int(main.world.tick) >= settle_tick + 10, "main loop should have advanced past day settle, tick=%d" % int(main.world.tick))
	eq(int(s10.get_day()), 2, "main loop day should be 2")
	eq(int(s10.get_phase()), Protocol.PHASE_NIGHT, "main loop phase should be NIGHT")
	ok(not econ.get_last_report().is_empty(), "main loop economy should have day 1 report")
	ok(main.view._static_root.get_child_count() > 0, "main view static geometry should be built")
	ok(main.view._item_visible > 0, "main view should show items in flight, got %d" % main.view._item_visible)
	ok(main.view._bar_visible >= 3, "main view should show machine bars")
	main.hud._process(0.25)
	eq(main.hud._day_label.text, "第 2 天 · 夜班", "main HUD day label after settle")
	eq(main.hud._cash_label.text, "现金 %d" % int(econ.get_cash()), "main HUD cash label after refresh")
	ok(main.hud._settle_body.get_child_count() > 1, "main HUD should render settlement summary after day settled")
	main.free()

# ---------------------------------------------------------------------------
# 预建场景（地板 / 初始大楼尺寸 / 灯光）
# ---------------------------------------------------------------------------

func _read_balance_start_size() -> Vector2i:
	var f := FileAccess.open("res://src/data/balance.json", FileAccess.READ)
	if f != null:
		var data = JSON.parse_string(f.get_as_text())
		if data is Dictionary:
			var bal = (data as Dictionary).get("balance", data)
			if bal is Dictionary:
				return Vector2i(int(bal.get("starting_floor_w", 0)), int(bal.get("starting_floor_h", 0)))
	return Vector2i.ZERO

func test_prebuilt_floor_base_matches_balance_and_is_visible_in_scene() -> void:
	var balance_size: Vector2i = _read_balance_start_size()
	ok(balance_size.x > 0 and balance_size.y > 0, "balance.json should define starting_floor_w/h")
	eq(balance_size, Vector2i(12, 8), "default starting building size")

	# 1) floor_base.tscn：楼板 + 初始楼层整片地砖，元数据记录楼层与网格尺寸
	var fb_path := "res://src/prefabs/floor/floor_base.tscn"
	ok(ResourceLoader.exists(fb_path), "missing prefab: " + fb_path)
	var fb_packed = load(fb_path) if ResourceLoader.exists(fb_path) else null
	ok(fb_packed is PackedScene, "floor_base.tscn should load as PackedScene")
	if fb_packed is PackedScene:
		var fb = (fb_packed as PackedScene).instantiate()
		eq(int(fb.get_meta("floor", -1)), 0, "floor_base meta floor")
		eq(int(fb.get_meta("grid_w", 0)), balance_size.x, "floor_base meta grid_w should match balance starting_floor_w")
		eq(int(fb.get_meta("grid_h", 0)), balance_size.y, "floor_base meta grid_h should match balance starting_floor_h")
		var slab := fb.get_node_or_null("Slab") as Node3D
		ok(slab != null, "floor_base should contain prebuilt Slab")
		if slab != null:
			ok(slab.scale.x >= float(balance_size.x), "slab should cover floor width: " + str(slab.scale))
			ok(slab.scale.z >= float(balance_size.y), "slab should cover floor depth: " + str(slab.scale))
		var tiles := fb.get_node_or_null("Tiles")
		ok(tiles != null, "floor_base should contain Tiles node")
		if tiles != null:
			eq(tiles.get_child_count(), balance_size.x * balance_size.y, "floor_base should prebuild every cell tile")
			var t00 := tiles.get_node_or_null("Tile_0_0") as Node3D
			ok(t00 != null, "Tile_0_0 should exist")
			if t00 != null:
				ok(t00.position.is_equal_approx(Vector3(-float(balance_size.x) / 2.0 + 0.5, -0.05, -float(balance_size.y) / 2.0 + 0.5)), "Tile_0_0 position: " + str(t00.position))
			var tlast := tiles.get_node_or_null("Tile_%d_%d" % [balance_size.x - 1, balance_size.y - 1]) as Node3D
			ok(tlast != null, "last cell tile should exist")
		fb.free()

	# 2) prototype_view.tscn：StaticFloor 下预建 FloorBase；灯光为白班预设
	var view_packed = load("res://src/view/prototype_view.tscn")
	ok(view_packed is PackedScene, "prototype_view.tscn should load")
	if not (view_packed is PackedScene):
		return
	var v = (view_packed as PackedScene).instantiate()
	var sf := v.get_node_or_null("StaticFloor") as Node3D
	ok(sf != null, "prototype_view should contain StaticFloor")
	var prebuilt := sf.get_node_or_null("FloorBase") as Node3D if sf != null else null
	ok(prebuilt != null, "prototype_view.tscn should contain prebuilt FloorBase under StaticFloor")
	var sun := v.get_node_or_null("Sun") as DirectionalLight3D
	ok(sun != null, "Sun light should be prebuilt in scene")
	if sun != null:
		ok(sun.light_energy > 0.9, "prebuilt Sun should use DAY preset (energy): %f" % sun.light_energy)
		ok(sun.light_color.r > sun.light_color.b, "prebuilt Sun should be warm DAY color")
	var we := v.get_node_or_null("WorldEnvironment") as WorldEnvironment
	ok(we != null and we.environment != null, "WorldEnvironment should be prebuilt in scene")
	if we != null and we.environment != null:
		ok(we.environment.ambient_light_energy > 0.8, "prebuilt environment should use DAY preset")
		ok(we.environment.background_color.r > 0.5 and we.environment.background_color.b > 0.5, "prebuilt background should be bright DAY color")
	v.free()

func test_view_reuses_prebuilt_floor_and_rebuilds_on_size_change() -> void:
	var world = _make_world()
	var grid = world.get_system("S1_grid")
	var size: Vector2i = grid.get_floor_size(0) if grid != null and grid.has_method("get_floor_size") else Vector2i(12, 8)
	var view_packed = load("res://src/view/prototype_view.tscn") as PackedScene
	ok(view_packed != null, "prototype_view.tscn should load")
	if view_packed == null:
		return
	var v = view_packed.instantiate()
	var sf := v.get_node_or_null("StaticFloor") as Node3D
	var prebuilt := sf.get_node_or_null("FloorBase") if sf != null else null
	ok(prebuilt != null, "prebuilt FloorBase should exist before setup")
	v.setup(world)
	ok(sf != null and sf.get_node_or_null("FloorBase") == prebuilt, "runtime setup should reuse the prebuilt FloorBase node")
	ok(not is_instance_valid(prebuilt) or prebuilt.get_parent() == sf, "prebuilt FloorBase should stay under StaticFloor")
	eq(v._floor_tiles.size(), size.x * size.y, "runtime should adopt every prebuilt tile")
	ok(sf.get_child_count() > 1, "content objects should be added above the floor base")

	# 预建地砖按格子类型着色（入口 (4,3) 应为入口底色）
	var idx: int = 3 * size.x + 4
	var tile: Node3D = v._floor_tiles[idx] if idx < v._floor_tiles.size() else null
	ok(tile != null, "entrance tile should be present")
	if tile != null:
		var body := tile.get_node_or_null("Body") as MeshInstance3D
		var mat = body.material_override if body != null else null
		ok(mat is StandardMaterial3D and (mat as StandardMaterial3D).albedo_color.is_equal_approx(v._base_color_for(Protocol.TILE_ENTRANCE)),
				"prebuilt tile should be tinted by tile kind")
	v.free()

	# 尺寸与预建不符（其它楼层 / 扩面积）时，按预制体重建同结构的 FloorBase
	var v2 = PrototypeView.new()
	v2.setup(world)
	ok(v2._floor_base != null, "direct view should also build a FloorBase")
	eq(v2._floor_tiles.size(), size.x * size.y, "direct view floor tile count")
	v2._ensure_floor_base(size.x + 2, size.y)
	ok(v2._floor_base != null and int(v2._floor_base.get_meta("grid_w", 0)) == size.x + 2, "FloorBase should rebuild for a different grid size")
	eq(v2._floor_tiles.size(), (size.x + 2) * size.y, "rebuilt FloorBase tile count")
	ok(v2._floor_base.get_node_or_null("Slab") != null, "rebuilt FloorBase should contain a Slab")
	var tiles_node: Node = v2._floor_base.get_node_or_null("Tiles")
	ok(tiles_node != null and tiles_node.get_child_count() == (size.x + 2) * size.y, "rebuilt FloorBase should contain every tile")
	v2.free()

# ---------------------------------------------------------------------------
# 右键拖拽平移：抗光标瞬移 / relative 与 position 矛盾 / 丢失 release / 失焦复位
# ---------------------------------------------------------------------------

func _mm(pos: Vector2, rel: Vector2, mask: int) -> InputEventMouseMotion:
	var ev := InputEventMouseMotion.new()
	ev.position = pos
	ev.relative = rel
	ev.button_mask = mask
	return ev

func _rmb(pos: Vector2, pressed: bool) -> InputEventMouseButton:
	var ev := InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_RIGHT
	ev.pressed = pressed
	ev.position = pos
	return ev

func test_right_drag_pan_resists_cursor_warp_and_stale_release() -> void:
	var view = PrototypeView.new()
	view.setup(null)
	view._cam_focus = Vector3.ZERO
	ok(view._camera != null, "view camera should exist")
	var wpp: float = view._ground_visible_height() / view._visible_size().y

	# 1) 正常拖动：小幅连续移动应平滑平移
	view._unhandled_input(_rmb(Vector2(300, 300), true))
	ok(view._panning, "right press should start panning")
	var f0: Vector3 = view._cam_focus
	view._unhandled_input(_mm(Vector2(310, 300), Vector2(10, 0), MOUSE_BUTTON_MASK_RIGHT))
	var f1: Vector3 = view._cam_focus
	ok(f1.distance_to(f0) > 0.01, "small drag should pan the view")
	ok(f1.distance_to(f0) < 0.5, "small drag should not teleport the view: %s" % str(f1 - f0))

	# 2) 光标瞬移到窗口中心（position 与 relative 同时突变）：忽略该帧，视角保持不动，只重置基准
	view._unhandled_input(_mm(Vector2(576, 324), Vector2(266, 24), MOUSE_BUTTON_MASK_RIGHT))
	ok(view._cam_focus.is_equal_approx(f1), "cursor warp should not jump the view: %s" % str(view._cam_focus - f1))

	# 3) 瞬移后的下一次正常移动从新位置继续生效
	view._unhandled_input(_mm(Vector2(582, 324), Vector2(6, 0), MOUSE_BUTTON_MASK_RIGHT))
	ok(view._cam_focus.distance_to(f1) > 0.001, "panning should continue smoothly after a cursor warp")

	# 4) relative 异常偏大但 position 只走了 4px：按 position 增量平移，不按错误的 relative 跳变
	var f2: Vector3 = view._cam_focus
	view._unhandled_input(_mm(Vector2(586, 324), Vector2(400, 0), MOUSE_BUTTON_MASK_RIGHT))
	var step: Vector3 = view._cam_focus - f2
	ok(step.length() > 0.0001, "mismatched event should still pan by its position delta")
	ok(absf(step.length() - 4.0 * wpp) < 0.001, "mismatched event should pan by 4px, not 400px: %s" % str(step.length() / wpp))

	# 5) relative 异常偏大且 position 也算合理：以 position 为准
	var f3: Vector3 = view._cam_focus
	view._unhandled_input(_mm(Vector2(592, 324), Vector2(-250, 0), MOUSE_BUTTON_MASK_RIGHT))
	ok(absf((view._cam_focus - f3).length() - 6.0 * wpp) < 0.001, "position delta should win over a bogus relative")

	# 6) position 瞬移（例如光标回中）但 relative 很小：忽略该帧
	var f4: Vector3 = view._cam_focus
	view._unhandled_input(_mm(Vector2(300, 200), Vector2(5, 0), MOUSE_BUTTON_MASK_RIGHT))
	ok(view._cam_focus.is_equal_approx(f4), "position jump with tiny relative should be ignored")
	# 之后从新位置继续平滑拖动
	view._unhandled_input(_mm(Vector2(306, 200), Vector2(6, 0), MOUSE_BUTTON_MASK_RIGHT))
	ok(absf((view._cam_focus - f4).length() - 6.0 * wpp) < 0.001, "pan should resume after a position jump")

	# 7) release 被 UI 吞掉时：motion 的 button_mask 不含右键 → 自动停止平移，不跟随移动
	var f5: Vector3 = view._cam_focus
	view._unhandled_input(_mm(Vector2(316, 200), Vector2(10, 0), 0))
	ok(not view._panning, "motion without right button in mask should stop panning")
	ok(view._cam_focus.is_equal_approx(f5), "motion after release should not pan")

	# 8) 按下事件被 UI 吞掉（在面板上起拖）：从第一次带右键的移动开始补基准，不跳变
	var f6: Vector3 = view._cam_focus
	view._unhandled_input(_mm(Vector2(700, 200), Vector2(300, 0), MOUSE_BUTTON_MASK_RIGHT))
	ok(view._panning, "motion with right held should begin panning when press was swallowed")
	ok(view._cam_focus.is_equal_approx(f6), "swallowed press should not cause an initial jump")
	view._unhandled_input(_mm(Vector2(706, 200), Vector2(6, 0), MOUSE_BUTTON_MASK_RIGHT))
	ok(absf((view._cam_focus - f6).length() - 6.0 * wpp) < 0.001, "pan should move smoothly after swallowed press")

	# 9) 失焦时复位平移状态
	view.notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
	ok(not view._panning, "application focus out should stop panning")
	view._unhandled_input(_rmb(Vector2(300, 300), true))
	ok(view._panning, "panning should restart on right press")
	view.notification(Node.NOTIFICATION_WM_WINDOW_FOCUS_OUT)
	ok(not view._panning, "window focus out should stop panning")

	# 10) 中键拖拽同样生效
	view._unhandled_input(_rmb(Vector2(300, 300), false))
	var mmb := InputEventMouseButton.new()
	mmb.button_index = MOUSE_BUTTON_MIDDLE
	mmb.pressed = true
	mmb.position = Vector2(300, 300)
	view._unhandled_input(mmb)
	ok(view._panning, "middle press should start panning")
	var f7: Vector3 = view._cam_focus
	view._unhandled_input(_mm(Vector2(310, 300), Vector2(10, 0), MOUSE_BUTTON_MASK_MIDDLE))
	ok((view._cam_focus - f7).length() > 0.001 and (view._cam_focus - f7).length() < 0.5, "middle drag should pan smoothly")
	view.free()

# ---------------------------------------------------------------------------
# 透视正俯视相机：透视投影、垂直向下（无任何偏转/倾角），滚轮缩放 = 升降相机高度，平移/缩放后朝向不变
# ---------------------------------------------------------------------------

func test_camera_is_locked_top_down_perspective() -> void:
	var expected_basis: Basis = PrototypeView.CAM_BASIS_TOP_DOWN
	var default_height: float = PrototypeView.CAM_HEIGHT_DEFAULT
	ok(default_height > 0.0, "top-down camera should start straight above the focus")

	# 1) 预制体场景里的 TopDownCamera：透视、正俯视（垂直向下，无任何偏转/倾角）
	var packed = load("res://src/view/prototype_view.tscn")
	ok(packed is PackedScene, "prototype_view.tscn should load")
	if packed is PackedScene:
		var pv = (packed as PackedScene).instantiate()
		var cam := pv.get_node_or_null("TopDownCamera") as Camera3D
		ok(cam != null, "prototype_view.tscn should contain TopDownCamera")
		if cam != null:
			eq(cam.projection, Camera3D.PROJECTION_PERSPECTIVE, "camera should be perspective")
			ok(absf(cam.fov - PrototypeView.CAM_FOV) < 1e-3, "prebuilt camera fov should match CAM_FOV: %f" % cam.fov)
			ok(cam.transform.basis.is_equal_approx(expected_basis), "prebuilt camera basis should be straight down: " + str(cam.transform.basis))
			ok((-cam.transform.basis.z).is_equal_approx(Vector3.DOWN), "prebuilt camera should look straight down: " + str(-cam.transform.basis.z))
			ok(cam.transform.origin.is_equal_approx(Vector3(0.0, default_height, 0.0)), "prebuilt camera should sit straight above ground: " + str(cam.transform.origin))
		pv.free()

	# 2) 运行时（脚本直接 new 的视图）：透视相机始终正俯视；平移/缩放后朝向不变，相机始终在焦点正上方
	var view = PrototypeView.new()
	view.setup(null)
	ok(view._camera != null, "view camera should exist")
	eq(view._camera.projection, Camera3D.PROJECTION_PERSPECTIVE, "view camera should be perspective")
	ok(absf(view._camera.fov - PrototypeView.CAM_FOV) < 1e-3, "view camera fov should match CAM_FOV")
	ok(view._camera.transform.basis.is_equal_approx(expected_basis), "view camera basis should be straight down: " + str(view._camera.transform.basis))
	ok((-view._camera.transform.basis.z).is_equal_approx(Vector3.DOWN), "view camera forward should be exactly straight down: " + str(-view._camera.transform.basis.z))
	ok(absf(view._camera.transform.origin.y - default_height) < 1e-4, "view camera should start at default height")

	# 平移后：只有焦点在水平面移动，相机朝向不变、始终位于焦点正上方
	view._unhandled_input(_rmb(Vector2(300, 300), true))
	view._unhandled_input(_mm(Vector2(360, 340), Vector2(60, 40), MOUSE_BUTTON_MASK_RIGHT))
	view._unhandled_input(_rmb(Vector2(360, 340), false))
	ok(view._camera.transform.basis.is_equal_approx(expected_basis), "panning must not rotate the camera")
	var cam_pos: Vector3 = view._camera.transform.origin
	ok(absf(cam_pos.x - view._cam_focus.x) < 1e-5 and absf(cam_pos.z - view._cam_focus.z) < 1e-5, "panning must keep the camera straight above the focus")
	ok(absf(cam_pos.y - default_height) < 1e-5, "panning must not change camera height")

	# 缩放后：朝向仍不变；透视下缩放 = 改变相机高度（滚轮上滚降低高度 = 拉近放大）
	var wheel := InputEventMouseButton.new()
	wheel.button_index = MOUSE_BUTTON_WHEEL_UP
	wheel.pressed = true
	wheel.position = Vector2(360, 340)
	view._unhandled_input(wheel)
	ok(view._camera.transform.basis.is_equal_approx(expected_basis), "zooming must not rotate the camera")
	ok((-view._camera.transform.basis.z).is_equal_approx(Vector3.DOWN), "camera stays straight down after zoom")
	ok(view._camera.transform.origin.y < default_height, "wheel up should lower the perspective camera (zoom in)")
	ok(view._camera.transform.origin.y > 0.5, "perspective camera should stay above the focus plane")
	view.free()
