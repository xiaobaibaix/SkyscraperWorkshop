extends "res://src/tests/test_base.gd"
## S11_npc 购买 NPC 测试：数据目录、默认购买成功、现金/上限校验、光顾生成与离开回收、
## 日终维护费、解雇退款、存档往返、belt_preview 默认店铺/入口/出口 + 购买 UI。

const Protocol = preload("res://src/core/protocol.gd")
const SimWorld = preload("res://src/sim/world.gd")
const DataRegistry = preload("res://src/core/data_registry.gd")

const PREVIEW_SCENE := "res://src/scenes/belt_preview.tscn"

func _make_world(cash_add: int = 0) -> SimWorld:
	var w = SimWorld.new(1)
	ok(w.setup("res://src/data"), "world setup failed")
	var econ = w.get_system("S9_economy")
	if econ != null and cash_add > 0 and econ.has_method("add_cash"):
		econ.add_cash(cash_add)
	return w

func _grid(w):
	return w.get_system("S1_grid")

func _s8(w):
	return w.get_system("S8_customer")

func _s9(w):
	return w.get_system("S9_economy")

func _s10(w):
	return w.get_system("S10_day_cycle")

func _s11(w):
	return w.get_system("S11_npc")

func _s12(w):
	return w.get_system("S12_ai_npc")

## 最小可用动线：入口 (2,4) → 步行街 (3,4)(4,4) → 出口 (5,4)。
func _setup_flow(w) -> void:
	var g = _grid(w)
	ok(g.reset_layout([Vector2i(12, 8)]), "reset layout")
	ok(g.place(0, Vector2i(2, 4), Protocol.TILE_ENTRANCE, Protocol.DIR_NONE), "place entrance")
	ok(g.place(0, Vector2i(3, 4), Protocol.TILE_WALKWAY, Protocol.DIR_NONE), "place walkway 1")
	ok(g.place(0, Vector2i(4, 4), Protocol.TILE_WALKWAY, Protocol.DIR_NONE), "place walkway 2")
	ok(g.place(0, Vector2i(5, 4), Protocol.TILE_EXIT, Protocol.DIR_NONE), "place exit")

func _set_day(w, day_ticks: int = 120, night_ticks: int = 120) -> void:
	var s12 = _s12(w)
	if s12 != null and s12.has_method("set_ambient_enabled"):
		s12.set_ambient_enabled(false)
	var s10 = _s10(w)
	ok(s10.from_dict({
		"day": 1,
		"phase": Protocol.PHASE_DAY,
		"phase_tick": 0,
		"day_ticks": day_ticks,
		"night_ticks": night_ticks,
		"tick_rate": 10,
	}), "set DAY phase failed")

func _events_of(evs: Array, type: StringName) -> Array:
	var out: Array = []
	for e in evs:
		if e is Dictionary and (e as Dictionary).get("type", &"") == type:
			out.append(e)
	return out

func _new_preview_ready():
	var packed = load(PREVIEW_SCENE)
	if not (packed is PackedScene):
		fail("belt_preview scene should load")
		return null
	var inst = (packed as PackedScene).instantiate()
	if not (inst is Node3D):
		fail("belt_preview root should be Node3D")
		return null
	inst._ready()
	if inst._mall != null:
		inst._mall._ready()
	return inst

# ---------------------------------------------------------------------------

func test_npc_data_and_catalog() -> void:
	var reg := DataRegistry.new()
	ok(reg.load_all("res://src/data"), "data load failed: " + str(reg.errors))
	var shopper: Dictionary = reg.get_npc("shopper")
	ok(not shopper.is_empty(), "npcs.json should define shopper")
	eq(String(shopper.get("name", "")), "会员顾客", "shopper display name")
	eq(int(shopper.get("cost", 0)), 60, "shopper base cost 60")
	eq(int(shopper.get("cost_growth", 0)), 10, "shopper cost growth 10")
	eq(int(shopper.get("upkeep_per_day", 0)), 2, "shopper daily upkeep 2")
	eq(int(shopper.get("visits_per_day", 0)), 2, "shopper visits per day 2")
	ok(String(shopper.get("prefab", "")).ends_with("ai_npc.tscn"), "shopper uses the unified ai_npc prefab")
	var packed = load(String(shopper.get("prefab", "")))
	ok(packed is PackedScene, "ai_npc prefab loads")

	var w := _make_world()
	var s11 = _s11(w)
	ok(s11 != null, "S11_npc system registered")
	var cat: Array = s11.get_catalog()
	eq(cat.size(), 1, "catalog has shopper")
	eq(String(cat[0].get("id", "")), "shopper", "catalog id")
	eq(int(cat[0].get("cost", 0)), 60, "catalog next cost starts at base cost")
	eq(int(s11.get_owned_count()), 0, "starts with no owned NPCs")

func test_npc_buy_default_success_cost_cap_and_cash() -> void:
	# 默认购买（不改现金、不指定 type）直接成功：起始现金 150 → 花 60 剩 90
	var w := _make_world()
	_setup_flow(w)
	_set_day(w)
	w.step()
	var econ = _s9(w)
	var cash0: int = int(econ.get_cash())
	ok(cash0 >= 60, "default cash after placing minimal flow still affords a shopper: %d" % cash0)
	w.queue_command(Protocol.CMD_BUY_NPC, {})
	w.step()
	var evs: Array = w.drain_events()
	var s11 = _s11(w)
	eq(s11.get_owned_count(), 1, "default purchase succeeds without payload")
	eq(s11.get_owned_count("shopper"), 1, "owned shopper count 1")
	eq(int(econ.get_cash()), cash0 - 60, "first purchase costs 60")
	eq(s11.get_buy_cost("shopper"), 70, "second purchase price grows to 70")
	eq(s11.get_total_upkeep(), 2, "upkeep 2/day")
	var bought := _events_of(evs, Protocol.EVT_NPC_BOUGHT)
	eq(bought.size(), 1, "EVT_NPC_BOUGHT emitted")
	eq(int((bought[0] as Dictionary)["payload"].get("cost", 0)), 60, "bought event carries cost")
	# 白班购买立即光顾：S12 行为树 AI NPC 生成带 npc_id 的 NPC
	var s12 = _s12(w)
	ok(s12.get_npc_count() >= 1, "daytime purchase immediately spawns an AI NPC visit")
	var found_npc_customer := false
	for p in s12.get_npc_positions():
		if int((p as Dictionary).get("npc_id", 0)) == int(s11.get_owned_npcs()[0]["id"]):
			found_npc_customer = true
	ok(found_npc_customer, "spawned AI NPC carries npc_id")
	eq(s11.get_visiting_count(), 1, "owned NPC marked visiting")

	# 连续购买到上限 12：价格 60,70,...,170；第 13 次被拒 max_owned
	var w2 := _make_world(100000)
	_setup_flow(w2)
	_set_day(w2, 600, 600)
	w2.step()
	w2.drain_events()
	var s11b = _s11(w2)
	var cash_base: int = int(_s9(w2).get_cash())
	var expected_total := 0
	for i in 12:
		var c_before: int = int(s11b.get_buy_cost("shopper"))
		expected_total += c_before
		w2.queue_command(Protocol.CMD_BUY_NPC, {"type": "shopper"})
		w2.step()
		w2.drain_events()
	eq(s11b.get_owned_count(), 12, "can own up to max_owned 12")
	eq(int(_s9(w2).get_cash()), cash_base - expected_total, "costs follow base + growth * owned")
	w2.queue_command(Protocol.CMD_BUY_NPC, {"type": "shopper"})
	w2.step()
	var evs2: Array = w2.drain_events()
	var rej := _events_of(evs2, Protocol.EVT_COMMAND_REJECTED)
	ok(rej.size() >= 1 and String((rej[0] as Dictionary)["payload"].get("reason", "")) == "max_owned", "13th purchase rejected with max_owned")
	eq(s11b.get_owned_count(), 12, "rejected purchase does not add NPC")

	# 现金不足：拒绝 no_cash，不入册
	var w3 := _make_world()
	_setup_flow(w3)
	_set_day(w3)
	_s9(w3).cash = 10
	w3.step()
	w3.drain_events()
	w3.queue_command(Protocol.CMD_BUY_NPC, {"type": "shopper"})
	w3.step()
	var evs3: Array = w3.drain_events()
	eq(_s11(w3).get_owned_count(), 0, "no cash → no NPC added")
	var rej3 := _events_of(evs3, Protocol.EVT_COMMAND_REJECTED)
	ok(rej3.size() >= 1 and String((rej3[0] as Dictionary)["payload"].get("reason", "")) == "no_cash", "insufficient cash rejected with no_cash")

func test_npc_visits_leave_and_daily_upkeep() -> void:
	var w := _make_world(1000)
	_setup_flow(w)
	_set_day(w, 80, 20)
	w.step()
	w.drain_events()
	var s11 = _s11(w)
	var s12 = _s12(w)
	var econ = _s9(w)
	w.queue_command(Protocol.CMD_BUY_NPC, {"type": "shopper"})
	w.step()
	w.drain_events()
	eq(s11.get_owned_count(), 1, "shopper bought")
	eq(s11.get_visiting_count(), 1, "immediate visit spawned")
	var cash_after_buy: int = int(econ.get_cash())
	# 顾客走到出口离开（入口 (2,4) → 出口 (5,4) 3 格，2 格/秒 → 约 15 tick）
	var left_event := false
	for _i in 40:
		w.step()
		var evs: Array = w.drain_events()
		for e in _events_of(evs, Protocol.EVT_CUSTOMER_LEFT):
			if int(((e as Dictionary)["payload"] as Dictionary).get("npc_id", 0)) > 0:
				left_event = true
		if left_event:
			break
	ok(left_event, "npc customer leaves and EVT_CUSTOMER_LEFT carries npc_id")
	# 同一 tick S11 扫描到离开事件前/后：再走 1 tick 确保 visiting 清除
	w.step()
	w.drain_events()
	eq(s11.get_visiting_count(), 0, "visiting cleared after npc customer left")
	# 当天第 2 次光顾由调度器在白天内自动发起（day_ticks=80，visits_per_day=2）
	var saw_second := false
	for _i in 70:
		w.step()
		var evs2: Array = w.drain_events()
		if _events_of(evs2, Protocol.EVT_NPC_VISIT).size() > 0 or s11.get_visiting_count() > 0:
			saw_second = true
	# 白天结束 → 日终 EVT_DAY_SETTLED → 扣当日维护费 2
	eq(s11.get_upkeep_days_settled(), 1, "one day settled during run")
	eq(s11.get_upkeep_paid_total(), 2, "daily upkeep 2 charged")
	var wf = w.get_system("S6_workforce")
	var wage_bill := 0
	if wf != null and wf.has_method("get_wage_bill"):
		wage_bill = int(wf.get_wage_bill())
	eq(int(econ.get_cash()), cash_after_buy - 2 - wage_bill, "upkeep (plus wages) deducted from cash")
	ok(saw_second or int(s11.get_owned_npcs()[0].get("visits_left", 0)) == 0, "second daily visit scheduled during daytime")
	eq(int(_s10(w).get_day()), 2, "day advanced after daytime")

func test_npc_remove_refund_and_save_roundtrip() -> void:
	var w := _make_world(1000)
	_setup_flow(w)
	_set_day(w)
	w.step()
	w.drain_events()
	var s11 = _s11(w)
	var econ = _s9(w)
	w.queue_command(Protocol.CMD_BUY_NPC, {"type": "shopper"})
	w.step()
	w.drain_events()
	w.queue_command(Protocol.CMD_BUY_NPC, {"type": "shopper"})
	w.step()
	w.drain_events()
	eq(s11.get_owned_count(), 2, "two shoppers owned")
	var cash_before_remove: int = int(econ.get_cash())
	var first_id := int(s11.get_owned_npcs()[0]["id"])
	w.queue_command(Protocol.CMD_REMOVE_NPC, {"id": first_id})
	w.step()
	var evs: Array = w.drain_events()
	eq(s11.get_owned_count(), 1, "remove NPC by id")
	eq(int(econ.get_cash()), cash_before_remove + 30, "remove refunds half of paid price (60/2=30)")
	var removed := _events_of(evs, Protocol.EVT_NPC_REMOVED)
	eq(removed.size(), 1, "EVT_NPC_REMOVED emitted")
	# 未知 id 被拒 not_found
	w.queue_command(Protocol.CMD_REMOVE_NPC, {"id": 99999})
	w.step()
	var evs2: Array = w.drain_events()
	var rej := _events_of(evs2, Protocol.EVT_COMMAND_REJECTED)
	ok(rej.size() >= 1 and String((rej[0] as Dictionary)["payload"].get("reason", "")) == "not_found", "unknown NPC id rejected")

	# 存档往返：owned / next cost / upkeep 记录恢复
	w.queue_command(Protocol.CMD_BUY_NPC, {"type": "shopper"})
	w.step()
	w.drain_events()
	var snap: Dictionary = w.to_dict()
	var w2 := _make_world()
	ok(w2.from_dict(snap), "world from_dict accepts S11 state")
	var s11b = _s11(w2)
	eq(s11b.get_owned_count(), 2, "owned count restored")
	eq(s11b.get_buy_cost("shopper"), s11.get_buy_cost("shopper"), "next buy cost restored")
	eq(s11b.get_total_upkeep(), s11.get_total_upkeep(), "upkeep restored")
	eq(s11b.get_owned_npcs()[0]["type"], "shopper", "owned record type restored")
	# 非法存档不覆盖原状态
	var bad := {"owned": [{"id": 1, "type": "no_such_npc"}]}
	not_ok(s11b.from_dict(bad), "invalid npc type rejected")
	eq(s11b.get_owned_count(), 2, "failed from_dict keeps old state")

func test_preview_default_shops_entrances_and_buy_npc_ui() -> void:
	var inst = _new_preview_ready()
	if inst == null:
		return
	if not inst.is_built():
		fail("preview should build")
		inst.free()
		return
	eq(inst.get_place_failure_count(), 0, "default layout with shops/entrances places without failures")
	var grid = inst.get_grid()
	var shop_types := {}
	var n_shop := 0
	var n_entrance := 0
	var n_exit := 0
	for y in 48:
		for x in 80:
			var k: int = int(grid.get_kind(0, Vector2i(x, y)))
			if k == Protocol.TILE_SHOP:
				n_shop += 1
				shop_types[String(grid.get_shop_id(0, Vector2i(x, y)))] = true
			elif k == Protocol.TILE_ENTRANCE:
				n_entrance += 1
			elif k == Protocol.TILE_EXIT:
				n_exit += 1
	eq(n_shop, 32, "8 default shops occupy 32 cells ((4+2+4+6) cells x 2)")
	for sid in ["bakery", "toast_shop", "cake_shop", "dessert_shop"]:
		ok(shop_types.has(sid), "default layout includes shop type %s" % sid)
	eq(n_entrance, 3, "three default entrances at main/east/west gates")
	eq(n_exit, 2, "two default exits at north gates")
	var s8 = _s8(inst.get_world())
	var issues: Array = s8.validate_layout()
	ok(issues.is_empty(), "default layout flow valid for customers: %s" % str(issues))
	# 预览默认白班
	eq(int(_s10(inst.get_world()).get_phase()), Protocol.PHASE_DAY, "preview starts in DAY phase")
	# 工具栏有购买 NPC 按钮，状态栏显示 NPC 信息；默认点击购买成功
	var tb = inst.get_node("Toolbar")
	ok(tb.get_action_button("buy_npc") != null, "toolbar has buy_npc action button")
	ok(tb.get_status_text().contains("顾客 NPC"), "status shows NPC roster info, got '%s'" % tb.get_status_text())
	eq(inst.get_npc_owned_count("shopper"), 0, "no shopper owned initially")
	var cash0: int = int(_s9(inst.get_world()).get_cash())
	ok(tb.press_action("buy_npc"), "press buy_npc action")
	eq(inst.get_npc_owned_count("shopper"), 1, "default buy_npc press succeeds")
	eq(int(_s9(inst.get_world()).get_cash()), cash0 - 60, "purchase deducts 60 cash")
	ok(tb.get_status_text().contains("顾客 NPC：1"), "status updates owned count, got '%s'" % tb.get_status_text())
	# 白班立即光顾 → 渲染出 NPC 顾客节点
	var s11 = _s11(inst.get_world())
	var s12p = _s12(inst.get_world())
	eq(s11.get_visiting_count(), 1, "purchased NPC visiting immediately")
	var npc_root := inst.get_node_or_null("AiNpcs") as Node3D
	ok(npc_root != null and npc_root.get_child_count() > 0, "AiNpcs pool exists")
	var visible_shoppers := 0
	if npc_root != null:
		for ch in npc_root.get_children():
			if ch is Node3D and (ch as Node3D).visible:
				visible_shoppers += 1
	ok(visible_shoppers >= 1, "purchased AI NPC rendered in AiNpcs pool (visible=%d)" % visible_shoppers)
	var has_owned_visible := false
	var owned_id := int(_s11(inst.get_world()).get_owned_npcs()[0]["id"])
	var owned_sim_id := -1
	for p in s12p.get_npc_positions():
		if int((p as Dictionary).get("npc_id", 0)) == owned_id:
			has_owned_visible = true
			owned_sim_id = int((p as Dictionary).get("id", -1))
	ok(has_owned_visible, "purchased AI NPC is present in S12 with owned npc_id")
	# 渲染平滑：10Hz 模拟 tick 之间，渲染帧只移动平滑插值的一小步（不是一帧跳 0.2 格）
	inst._update_ai_npcs(0.0)
	var npc_node: Node3D = null
	if npc_root != null:
		for ch in npc_root.get_children():
			if ch is Node3D and int(ch.get_meta("ai_npc_id", -1)) == owned_sim_id:
				npc_node = ch as Node3D
				break
	ok(npc_node != null, "purchased AI NPC render node found by ai_npc_id")
	if npc_node != null:
		var pos_before: Vector3 = npc_node.position
		inst._step_sim()
		inst._update_ai_npcs(1.0 / 60.0)
		var step_dist: float = npc_node.position.distance_to(pos_before)
		ok(step_dist > 0.001, "AI NPC render node advances on a render frame (%.3f)" % step_dist)
		ok(step_dist < 0.12, "AI NPC render interpolates smoothly between ticks, per-frame move %.3f < 0.12" % step_dist)
	# 键盘 P 购买第二只，价格涨到 70
	inst._input(_key_event(KEY_P))
	eq(inst.get_npc_owned_count("shopper"), 2, "P key buys another shopper")
	eq(int(_s11(inst.get_world()).get_buy_cost("shopper")), 80, "next cost after two purchases is 80")
	ok(inst.get_npc_status_text().contains("下次购买 80"), "status text shows next price 80")
	inst.free()

func _key_event(code: int, echo: bool = false) -> InputEventKey:
	var ev := InputEventKey.new()
	ev.keycode = code
	ev.pressed = true
	ev.echo = echo
	return ev
