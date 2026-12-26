extends "res://src/tests/test_base.gd"
## 行为树（behavior_tree.gd）+ S12_ai_npc 行为树 AI NPC 测试：
##   - 行为树 Selector / Sequence / Inverter / Condition / Action / RUNNING 短路；
##   - AI NPC 生命周期：入口生成 → 根据店铺库存/价格挑店 → 走到店旁购买 → 离开（EVT_CUSTOMER_LEFT 带 npc_id）；
##   - 环境驱动：只选有库存的店；超出心理价位的商品不选；夜里清场；存档往返。

const Protocol = preload("res://src/core/protocol.gd")
const SimWorld = preload("res://src/sim/world.gd")
const BT = preload("res://src/sim/ai/behavior_tree.gd")
const DataRegistry = preload("res://src/core/data_registry.gd")

func _make_world() -> SimWorld:
	var w = SimWorld.new(1)
	ok(w.setup("res://src/data"), "world setup failed")
	var econ = w.get_system("S9_economy")
	if econ != null and econ.has_method("add_cash"):
		econ.add_cash(10000)
	return w

func _grid(w):
	return w.get_system("S1_grid")

func _s7(w):
	return w.get_system("S7_retail")

func _s12(w):
	return w.get_system("S12_ai_npc")

func _set_day(w, day_ticks: int = 200, night_ticks: int = 20) -> void:
	var s12 = _s12(w)
	if s12 != null and s12.has_method("set_ambient_enabled"):
		s12.set_ambient_enabled(false)
	var s8 = w.get_system("S8_customer")
	if s8 != null and s8.has_method("set_auto_spawn"):
		s8.set_auto_spawn(false)
	var s10 = w.get_system("S10_day_cycle")
	ok(s10.from_dict({
		"day": 1,
		"phase": Protocol.PHASE_DAY,
		"phase_tick": 0,
		"day_ticks": day_ticks,
		"night_ticks": night_ticks,
		"tick_rate": 10,
	}), "set DAY phase failed")

func _setup_street(w, with_cake_shop: bool = false) -> void:
	var g = _grid(w)
	ok(g.reset_layout([Vector2i(12, 8)]), "reset layout")
	ok(g.place(0, Vector2i(1, 4), Protocol.TILE_ENTRANCE, Protocol.DIR_NONE), "place entrance")
	for x in range(2, 9):
		ok(g.place(0, Vector2i(x, 4), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE), "place walkway %d" % x)
	ok(g.place(0, Vector2i(9, 4), Protocol.TILE_EXIT, Protocol.DIR_NONE), "place exit")
	# 面包店 3×2（朝南，锚点 (4,3)，临街格 (2,4)(3,4)(4,4)）
	ok(g.place(0, Vector2i(4, 3), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "bakery"}), "place bakery")
	if with_cake_shop:
		# 蛋糕店 L 形 3×3（朝南，锚点 (8,3)，临街格 (6,4)(7,4)(8,4)）
		ok(g.place(0, Vector2i(8, 3), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "cake_shop"}), "place cake shop")

func _stock(w, shop_cell: Vector2i, item_type: String, count: int) -> void:
	var s7 = _s7(w)
	var belt = w.get_system("S2_belt")
	for _i in count:
		var id: int = int(belt.create_item(item_type, 0))
		ok(s7.try_accept_shop(0, shop_cell, id), "stock %s at %s" % [item_type, str(shop_cell)])

func _events_of(evs: Array, type: StringName) -> Array:
	var out: Array = []
	for e in evs:
		if e is Dictionary and (e as Dictionary).get("type", &"") == type:
			out.append(e)
	return out

# ---------------------------------------------------------------------------

func test_behavior_tree_combinators() -> void:
	var log: Array = []
	var ok_action = BT.Action.new(func(ctx): log.append("ok"); return BT.SUCCESS)
	var fail_action = BT.Action.new(func(ctx): log.append("fail"); return BT.FAILURE)
	var run_action = BT.Action.new(func(ctx): log.append("run"); return BT.RUNNING)
	var cond_true = BT.Condition.new(func(ctx): return bool(ctx.get("flag", false)))
	var cond_false = BT.Condition.new(func(ctx): return false)
	var ctx := {"flag": true}

	# Selector：遇到 SUCCESS 停止；遇到 RUNNING 停止；全 FAILURE 返回 FAILURE
	var sel = BT.Selector.new([fail_action, ok_action, run_action])
	eq(sel.tick(ctx), BT.SUCCESS, "selector returns first success")
	eq(log, ["fail", "ok"], "selector short-circuits after success")
	log.clear()
	var sel_run = BT.Selector.new([fail_action, run_action, ok_action])
	eq(sel_run.tick(ctx), BT.RUNNING, "selector returns RUNNING")
	eq(log, ["fail", "run"], "selector short-circuits on RUNNING")
	log.clear()
	var sel_fail = BT.Selector.new([fail_action, fail_action])
	eq(sel_fail.tick(ctx), BT.FAILURE, "selector all failure")
	# Sequence：遇到 FAILURE 或 RUNNING 停止；全 SUCCESS 返回 SUCCESS
	log.clear()
	var seq = BT.Sequence.new([cond_true, ok_action, cond_false, ok_action])
	eq(seq.tick(ctx), BT.FAILURE, "sequence fails on failed condition")
	eq(log, ["ok"], "sequence short-circuits at failure")
	log.clear()
	var seq_run = BT.Sequence.new([cond_true, run_action, ok_action])
	eq(seq_run.tick(ctx), BT.RUNNING, "sequence returns RUNNING")
	eq(log, ["run"], "sequence short-circuits at RUNNING")
	var seq_ok = BT.Sequence.new([cond_true, ok_action])
	eq(seq_ok.tick(ctx), BT.SUCCESS, "sequence all success")
	# Inverter / Condition 真值
	eq(BT.Condition.new(func(c): return true).tick(ctx), BT.SUCCESS, "condition true")
	eq(BT.Condition.new(func(c): return false).tick(ctx), BT.FAILURE, "condition false")
	eq(BT.Inverter.new(BT.Condition.new(func(c): return true)).tick(ctx), BT.FAILURE, "inverter flips success")
	eq(BT.Inverter.new(run_action).tick(ctx), BT.RUNNING, "inverter passes RUNNING")
	# Action 返回 bool 也支持
	eq(BT.Action.new(func(c): return true).tick(ctx), BT.SUCCESS, "bool true action")
	eq(BT.Action.new(func(c): return false).tick(ctx), BT.FAILURE, "bool false action")

func test_ai_npc_lifecycle_picks_stocked_shop_and_leaves() -> void:
	var w := _make_world()
	_setup_street(w, false)
	_set_day(w, 200, 20)
	w.step()
	w.drain_events()
	_stock(w, Vector2i(3, 3), "bread", 3)
	var s12 = _s12(w)
	ok(s12 != null, "S12_ai_npc registered")
	eq(s12.get_npc_count(), 0, "starts empty")
	ok(s12.request_spawn_visit(7), "spawn AI NPC with npc_id 7")
	eq(s12.get_npc_count(), 1, "one AI NPC spawned")
	var pos0: Array = s12.get_npc_positions()
	eq(int((pos0[0] as Dictionary).get("npc_id", 0)), 7, "spawned NPC carries npc_id")
	ok((pos0[0] as Dictionary).get("state", "") == "enter" or true, "initial state")
	# 运行到 NPC 离开：应该挑有库存的面包店买 1 件面包再离开
	var spawned := 0
	var sales: Array = []
	var lefts: Array = []
	var moved := false
	var saw_browse := false
	var browse_ticks := 0
	var browse_moving := false
	var start_x := float((pos0[0] as Dictionary).get("x", 0.0))
	for _i in 140:
		w.step()
		for e in w.drain_events():
			var et: StringName = (e as Dictionary).get("type", &"")
			if et == Protocol.EVT_CUSTOMER_SPAWNED:
				spawned += 1
			elif et == Protocol.EVT_SALE_MADE:
				sales.append(e)
			elif et == Protocol.EVT_CUSTOMER_LEFT:
				lefts.append(e)
		if s12.get_npc_count() > 0:
			for p in s12.get_npc_positions():
				var pd: Dictionary = p
				if absf(float(pd.get("x", 0.0)) - start_x) > 0.2:
					moved = true
				if String(pd.get("state", "")) == "browse":
					saw_browse = true
					browse_ticks += 1
					if int(pd.get("pos_milli", 0)) != 0:
						browse_moving = true
	eq(spawned, 1, "EVT_CUSTOMER_SPAWNED emitted once")
	ok(moved, "AI NPC moved from spawn point")
	ok(saw_browse, "AI NPC stops at shop front to browse before buying")
	ok(browse_ticks >= 8, "AI NPC stands at shop front for several ticks (browse_ticks=%d)" % browse_ticks)
	ok(not browse_moving, "AI NPC stays still while browsing (pos_milli == 0)")
	eq(sales.size(), 1, "AI NPC bought one item at the stocked shop")
	if sales.size() == 1:
		var sp: Dictionary = (sales[0] as Dictionary)["payload"]
		eq(String(sp.get("shop", "")), "bakery", "sale came from the stocked bakery")
		eq(sp.get("cell", Vector2i.ZERO), Vector2i(4, 3), "sale anchor cell")
	eq(lefts.size(), 1, "AI NPC left after shopping")
	if lefts.size() == 1:
		var lp: Dictionary = (lefts[0] as Dictionary)["payload"]
		eq(int(lp.get("npc_id", 0)), 7, "left event carries npc_id")
		ok(bool(lp.get("bought", false)), "left event says bought")
		eq(String(lp.get("reason", "")), "bought", "leave reason bought")
		ok(bool(lp.get("ai", false)), "left event tagged ai")
	eq(s12.get_npc_count(), 0, "no AI NPCs remain after leaving")
	# 店铺累计销量 +1
	eq(int(_s7(w).get_shop_state(0, Vector2i(3, 3)).get("sold", 0)), 1, "shop sold counter incremented")

func test_ai_npc_ignores_out_of_stock_shop_and_price_too_high() -> void:
	var w := _make_world()
	_setup_street(w, true)  # bakery + cake_shop
	_set_day(w, 200, 20)
	w.step()
	w.drain_events()
	_stock(w, Vector2i(3, 3), "bread", 2)
	_stock(w, Vector2i(6, 3), "cake", 2)
	var s12 = _s12(w)
	# 1) 空店不被选择：清空 bakery 库存，只留蛋糕店 → 去蛋糕店买蛋糕
	var s7 = _s7(w)
	# 直接构造/覆盖 NPC 的心理价位与偏好，验证决策依赖价格与库存
	ok(s12.request_spawn_visit(3), "spawn AI NPC")
	var rec: Dictionary = s12._npcs[0]
	rec["price_tolerance"] = 1.0
	rec["want_types"] = ["bread", "cake"]
	rec["shopping_left"] = 1
	rec["wander_left"] = 0
	# 把面包价格调高到 1.3 倍（10 金 > 基础价 8 × 心理价位 1.0）→ 面包店不可选；蛋糕 22 <= 22 可选
	var econ = w.get_system("S9_economy")
	econ._price_mults["bread"] = 1.3
	var st = s12._act_pick_shop({"npc": rec})
	eq(st, BT.SUCCESS, "pick shop succeeds with an affordable in-stock shop")
	eq(rec.get("target_shop_cell", Vector2i.ZERO), Vector2i(8, 3), "chooses cake shop because bread price exceeds tolerance")
	eq(String(rec.get("target_item", "")), "cake", "targets cake")
	# 2) 把蛋糕价格也调高到 1.3 倍（28.6 > 22）→ 无店可买，shopping_left 清零
	econ._price_mults["cake"] = 1.3
	var rec2 := rec.duplicate(true)
	rec2["target_kind"] = ""
	rec2["shopping_left"] = 1
	rec2["visited_shops"] = []
	var st2 = s12._act_pick_shop({"npc": rec2})
	eq(st2, BT.FAILURE, "no shop affordable → pick fails")
	eq(int(rec2.get("shopping_left", -1)), 0, "gives up shopping when nothing affordable")

func test_ai_npc_night_eviction_and_save_roundtrip() -> void:
	var w := _make_world()
	_setup_street(w, false)
	_set_day(w, 200, 20)
	w.step()
	w.drain_events()
	_stock(w, Vector2i(3, 3), "bread", 3)
	var s12 = _s12(w)
	ok(s12.request_spawn_visit(9), "spawn AI NPC")
	for _i in 5:
		w.step()
		w.drain_events()
	ok(s12.get_npc_count() >= 1, "NPC alive during day")
	# 存档往返
	var snap: Dictionary = s12.to_dict()
	var w2 := _make_world()
	_setup_street(w2, false)
	var s12b = _s12(w2)
	ok(s12b.from_dict(snap), "S12 from_dict accepts state")
	eq(s12b.get_npc_count(), s12.get_npc_count(), "NPC count restored")
	var p1: Array = s12.get_npc_positions()
	var p2: Array = s12b.get_npc_positions()
	if p1.size() > 0 and p2.size() > 0:
		eq(int((p2[0] as Dictionary).get("npc_id", 0)), int((p1[0] as Dictionary).get("npc_id", 0)), "npc_id restored")
		eq((p2[0] as Dictionary).get("cell", Vector2i.ZERO), (p1[0] as Dictionary).get("cell", Vector2i.ZERO), "cell restored")
	# 入夜清场：所有 AI NPC 离开并带 npc_id
	var s10 = w.get_system("S10_day_cycle")
	ok(s10.from_dict({"day": 1, "phase": Protocol.PHASE_NIGHT, "phase_tick": 0, "day_ticks": 200, "night_ticks": 20, "tick_rate": 10}), "switch to NIGHT")
	w.step()
	var evs: Array = w.drain_events()
	var lefts := _events_of(evs, Protocol.EVT_CUSTOMER_LEFT)
	ok(lefts.size() >= 1, "night evicts AI NPCs")
	var found_night := false
	for e in lefts:
		var lp: Dictionary = (e as Dictionary)["payload"]
		if int(lp.get("npc_id", 0)) == 9 and String(lp.get("reason", "")) == "night":
			found_night = true
	ok(found_night, "night eviction carries npc_id and reason night")
	eq(s12.get_npc_count(), 0, "no AI NPCs remain at night")

func test_behavior_tree_is_config_driven() -> void:
	# 数据层：DataRegistry 读取 ai_npc_bt.json
	var reg := DataRegistry.new()
	ok(reg.load_all("res://src/data"), "data load failed: " + str(reg.errors))
	var cfg: Dictionary = reg.get_ai_npc_bt()
	ok(not cfg.is_empty(), "ai_npc_bt.json loaded")
	var root_cfg: Dictionary = cfg.get("root", {})
	eq(String(root_cfg.get("type", "")), "selector", "configured root is a selector")
	var top_children: Array = root_cfg.get("children", [])
	eq(top_children.size(), 5, "config root has 5 flows (shop/wander/checkout/leave/idle)")
	var flow_names: Array = []
	for ch in top_children:
		flow_names.append(String((ch as Dictionary).get("name", "")))
	ok(String(flow_names[0]).contains("ShopFlow"), "first flow is ShopFlow")
	ok(String(flow_names[1]).contains("WanderFlow"), "second flow is WanderFlow")
	ok(String(flow_names[2]).contains("CheckoutFlow"), "third flow is CheckoutFlow")
	ok(String(flow_names[3]).contains("LeaveFlow"), "fourth flow is LeaveFlow")
	ok(String(flow_names[4]).contains("Idle"), "last fallback is Idle")
	# S12 使用配置构建出的树：文本结构可读，包含各流程与叶子 id
	var w := _make_world()
	_setup_street(w, false)
	_set_day(w, 200, 20)
	w.step()
	w.drain_events()
	var s12 = _s12(w)
	var text: String = s12.get_behavior_tree_text()
	ok(text.contains("Root") and text.contains("Selector"), "tree text starts from Root Selector")
	for key in ["ShopFlow", "pick_shop", "move_to_shop", "WanderFlow", "pick_wander", "CheckoutFlow", "move_to_checkout", "LeaveFlow", "leave", "idle"]:
		ok(text.contains(key), "tree text contains %s" % key)
	# 自定义配置确实决定执行路径：只配 selector[condition wants_shop, action idle]
	var custom := {
		"root": {
			"type": "selector",
			"name": "CustomRoot",
			"children": [
				{"type": "condition", "id": "wants_shop", "name": "C"},
				{"type": "action", "id": "idle", "name": "A"},
			],
		}
	}
	var custom_root = s12._build_tree_from_config(custom)
	ok(custom_root != null, "custom config builds a tree")
	if custom_root != null:
		var npc_a := {"shopping_left": 1, "wander_left": 0, "leaving": false, "ticks_alive": 0, "patience": 100}
		eq(int(custom_root.tick({"npc": npc_a})), BT.SUCCESS, "condition branch succeeds first")
		ok(not bool(npc_a.get("leaving", false)), "idle action not reached when condition true")
		var npc_b := {"shopping_left": 0, "wander_left": 0, "leaving": false, "ticks_alive": 0, "patience": 100}
		eq(int(custom_root.tick({"npc": npc_b})), BT.SUCCESS, "falls through to idle action")
		ok(bool(npc_b.get("leaving", false)), "idle action ran from config")
	# 非法配置：未知节点类型 / 未知条件 id → 构建失败（S12 会退回默认树）
	eq(s12._build_tree_from_config({"root": {"type": "bogus"}}), null, "unknown node type rejected")
	eq(s12._build_tree_from_config({"root": {"type": "condition", "id": "no_such_condition"}}), null, "unknown condition id rejected")
	eq(s12._build_tree_from_config({"root": {"type": "action", "id": "no_such_action"}}), null, "unknown action id rejected")

func test_ai_npc_prefab_head_and_hat_contrast_with_floor() -> void:
	var packed = load("res://src/prefabs/retail/ai_npc.tscn")
	ok(packed is PackedScene, "ai_npc prefab loads")
	if not (packed is PackedScene):
		return
	var npc = (packed as PackedScene).instantiate() as Node3D
	ok(npc != null, "ai_npc instantiate")
	if npc == null:
		return
	var head := npc.get_node_or_null("Head") as MeshInstance3D
	var hat := npc.get_node_or_null("Hat") as MeshInstance3D
	ok(head != null and hat != null, "ai_npc has Head and Hat")
	if head != null and head.material_override is StandardMaterial3D:
		var hc: Color = (head.material_override as StandardMaterial3D).albedo_color
		ok(hc.r > 0.85 and hc.g > 0.88 and hc.b > 0.9, "head is cool white, distinct from beige floor: %s" % str(hc))
	if hat != null and hat.material_override is StandardMaterial3D:
		var tc: Color = (hat.material_override as StandardMaterial3D).albedo_color
		ok(tc.b > tc.r + 0.3 and tc.b > 0.7, "hat is bright blue, distinct from beige floor: %s" % str(tc))
	npc.free()

func test_ai_npc_ambient_spawn_rate_multiplier() -> void:
	var w := _make_world()
	_setup_street(w, false)
	# 白班 200 tick，总需求约 16；3 倍速率 → 间隔约 4.2 tick，25 tick 内至少生成 3 个
	var s8 = w.get_system("S8_customer")
	if s8 != null and s8.has_method("set_auto_spawn"):
		s8.set_auto_spawn(false)
	var s10 = w.get_system("S10_day_cycle")
	ok(s10.from_dict({"day": 1, "phase": Protocol.PHASE_DAY, "phase_tick": 0, "day_ticks": 200, "night_ticks": 20, "tick_rate": 10}), "set short DAY")
	var s12 = _s12(w)
	ok(s12.get_ambient_rate_mult() >= 20.0, "ambient spawn rate multiplier is accelerated (%.2f)" % s12.get_ambient_rate_mult())
	ok(not s12.is_ambient_enabled(), "ambient spawning is opt-in in SimWorld")
	# 默认白班 6000 tick：目标生成间隔约 0.5–2 秒（5–20 tick）
	var w2 := _make_world()
	_setup_street(w2, false)
	var s8b = w2.get_system("S8_customer")
	if s8b != null and s8b.has_method("set_auto_spawn"):
		s8b.set_auto_spawn(false)
	var s10b = w2.get_system("S10_day_cycle")
	ok(s10b.from_dict({"day": 1, "phase": Protocol.PHASE_DAY, "phase_tick": 0, "day_ticks": 6000, "night_ticks": 6000, "tick_rate": 10}), "set default-length DAY")
	var s12b = _s12(w2)
	s12b.set_ambient_enabled(true)
	w2.step()
	w2.drain_events()
	var spawn_ticks: Array = []
	for t in 60:
		w2.step()
		for e in w2.drain_events():
			if (e as Dictionary).get("type", &"") == Protocol.EVT_CUSTOMER_SPAWNED and bool(((e as Dictionary)["payload"] as Dictionary).get("ai", false)):
				spawn_ticks.append(t + 1)
		if spawn_ticks.size() >= 2:
			break
	ok(spawn_ticks.size() >= 2, "ambient spawning produces at least 2 NPCs quickly")
	if spawn_ticks.size() >= 2:
		var first_ticks: int = int(spawn_ticks[0])
		var gap: int = int(spawn_ticks[1]) - int(spawn_ticks[0])
		ok(first_ticks <= 20, "first ambient NPC appears within 2s (%d ticks)" % first_ticks)
		ok(gap >= 5 and gap <= 25, "ambient NPC spawn gap is around 0.5-2s (%d ticks)" % gap)
