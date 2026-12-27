extends "res://src/tests/test_base.gd"
## 商场店铺 / NPC 步行街地板 / 楼梯间 / 电梯测试：
##   - 数据：machines.json 店铺定义（sells / capacity / footprint 不同面积与形状）、route_tiles.json；
##   - 预制体：shop（面包店 3×2）/ shop_toast（2×3）/ shop_cake（3×3 L 形）/ shop_dessert（4×2）/ npc_walkway /
##     stairs（2×3）/ stairs_opening（2×3 楼板开口）/ elevator；
##   - S1 放置规则：多格店铺 footprint 与全部临街格、旋转重校验、2×3 楼梯间与上一层 openings（去掉楼板）、
##     上层占用拒绝、电梯相邻楼层、存档；
##   - S7 店铺收货 / 容量回压 / 售卖 / 旋转保留 / 拆除销毁 / 存档（多格店铺任意占用格归一到锚点）；
##   - S2 传送带送入多格店铺与满仓回压；
##   - S8 步行街可行走、店铺可购买、2×3 楼梯间上下层连接、电梯多层快线、无货架仅店铺时布局校验通过；
##   - belt_preview 快捷键 7/8/9/L/T、别名、悬停、多格店铺放置与预制体、2×3 楼梯间开口、拆除。

const Protocol = preload("res://src/core/protocol.gd")
const SimWorld = preload("res://src/sim/world.gd")
const DataRegistry = preload("res://src/core/data_registry.gd")

const SHOP_PREFAB := "res://src/prefabs/retail/shop.tscn"
const SHOP_TOAST_PREFAB := "res://src/prefabs/retail/shop_toast.tscn"
const SHOP_CAKE_PREFAB := "res://src/prefabs/retail/shop_cake.tscn"
const SHOP_DESSERT_PREFAB := "res://src/prefabs/retail/shop_dessert.tscn"
const NPC_FLOOR_PREFAB := "res://src/prefabs/retail/npc_walkway.tscn"
const STAIRS_PREFAB := "res://src/prefabs/retail/stairs.tscn"
const STAIRS_OPENING_PREFAB := "res://src/prefabs/retail/stairs_opening.tscn"
const ELEVATOR_SHAFT_PREFAB := "res://src/prefabs/retail/elevator_shaft.tscn"
const ELEVATOR_CAR_PREFAB := "res://src/prefabs/retail/elevator_car.tscn"
const ELEVATOR_MACHINE_ROOM_PREFAB := "res://src/prefabs/retail/elevator_machine_room.tscn"
const DEBUG_WALKER_PREFAB := "res://src/prefabs/retail/debug_walker.tscn"
const PREVIEW_SCENE := "res://src/scenes/belt_preview.tscn"

# ---------------------------------------------------------------------------
# 辅助
# ---------------------------------------------------------------------------

func _make_world(cash: int = 100000) -> SimWorld:
	var w = SimWorld.new(1)
	ok(w.setup("res://src/data"), "world setup failed")
	var econ = w.get_system("S9_economy")
	if econ != null and econ.has_method("add_cash"):
		econ.add_cash(cash)
	return w

func _grid(w):
	return w.get_system("S1_grid")

func _s7(w):
	return w.get_system("S7_retail")

func _s8(w):
	return w.get_system("S8_customer")

func _belt(w):
	return w.get_system("S2_belt")

func _events_of(evs: Array, type: StringName) -> Array:
	var out: Array = []
	for e in evs:
		if e is Dictionary and (e as Dictionary).get("type", &"") == type:
			out.append(e)
	return out

func _place(w, floor: int, cell: Vector2i, kind: int, dir: int = Protocol.DIR_NONE, meta: Dictionary = {}) -> bool:
	var g = _grid(w)
	var okp: bool = g.place(floor, cell, kind, dir, meta)
	ok(okp, "place failed floor=%d cell=%s kind=%d dir=%d meta=%s" % [floor, str(cell), kind, dir, str(meta)])
	return okp

func _set_day(w, day_ticks: int = 600, night_ticks: int = 600, day: int = 1) -> void:
	var s10 = w.get_system("S10_day_cycle")
	ok(s10.from_dict({
		"day": day,
		"phase": Protocol.PHASE_DAY,
		"phase_tick": 0,
		"day_ticks": day_ticks,
		"night_ticks": night_ticks,
		"tick_rate": 10,
	}), "set DAY failed")

func _new_preview():
	var packed = load(PREVIEW_SCENE)
	if not (packed is PackedScene):
		fail("belt_preview scene should load")
		return null
	var inst = (packed as PackedScene).instantiate()
	if not (inst is Node3D):
		fail("belt_preview root should be Node3D")
		return null
	inst._ready()
	return inst

## 与 _new_preview 相同，但补调 MallMap._ready()（离树测试不会自动触发子节点 _ready，相机/视角需要它初始化）。
func _new_preview_ready():
	var inst = _new_preview()
	if inst != null and inst._mall != null:
		inst._mall._ready()
	return inst

func _key_event(code: int, echo: bool = false) -> InputEventKey:
	var ev := InputEventKey.new()
	ev.keycode = code
	ev.pressed = true
	ev.echo = echo
	return ev

func _prefix_nodes_visible(root: Node, prefix: String) -> Array:
	var out: Array = []
	for c in root.get_children():
		if String(c.name).begins_with(prefix):
			out.append(bool((c as Node3D).visible))
	return out

func _all_visible(root: Node, prefix: String) -> bool:
	var v := _prefix_nodes_visible(root, prefix)
	if v.is_empty():
		return false
	for x in v:
		if not bool(x):
			return false
	return true

func _all_hidden(root: Node, prefix: String) -> bool:
	var v := _prefix_nodes_visible(root, prefix)
	if v.is_empty():
		return false
	for x in v:
		if bool(x):
			return false
	return true

func _cells_contain(cells: Array, c: Vector2i) -> bool:
	for x in cells:
		if x == c:
			return true
	return false

# ---------------------------------------------------------------------------
# 数据 / 预制体
# ---------------------------------------------------------------------------

func test_shop_data_and_prefabs() -> void:
	var reg := DataRegistry.new()
	ok(reg.load_all("res://src/data"), "data load failed: " + str(reg.errors))
	var shops := ["bakery", "toast_shop", "cake_shop", "dessert_shop"]
	var sizes := {}
	for sid in shops:
		var m: Dictionary = reg.get_machine(sid)
		eq(String(m.get("category", "")), "shop", "%s should be a shop" % sid)
		ok(int(m.get("cost", 0)) > 0, "%s has cost" % sid)
		ok(int(m.get("capacity", 0)) > 0, "%s has capacity" % sid)
		ok(m.get("sells", []) is Array and (m.get("sells", []) as Array).size() >= 1, "%s sells something" % sid)
		ok(m.get("footprint", []) is Array and (m.get("footprint", []) as Array).size() >= 2, "%s has multi-cell footprint" % sid)
		sizes[sid] = (m.get("footprint", []) as Array).size()
	eq(reg.get_machine("bakery")["sells"], ["bread"], "bakery sells bread")
	eq(reg.get_machine("toast_shop")["sells"], ["bread"], "toast shop also sells bread (same product, different shop)")
	eq(reg.get_machine("cake_shop")["sells"], ["cake"], "cake shop sells cake")
	eq(reg.get_machine("dessert_shop")["sells"], ["bread", "cake"], "dessert shop sells both")
	eq(int(sizes["bakery"]), 6, "bakery 3x2 = 6 cells")
	eq(int(sizes["toast_shop"]), 6, "toast shop 2x3 = 6 cells")
	eq(int(sizes["cake_shop"]), 7, "cake shop L-shape = 7 cells")
	eq(int(sizes["dessert_shop"]), 8, "dessert shop 4x2 = 8 cells")
	# 比例：每种店铺都不小于 2×3 电梯竖井（6 格）
	for sid in shops:
		ok(int(sizes[sid]) >= 6, "%s is at least as large as the 2x3 elevator shaft" % sid)
	# 形状不同：蛋糕店 footprint 不是完整矩形（3 宽 3 深缺两角）
	var cake_fp: Array = reg.get_machine("cake_shop")["footprint"]
	ok(cake_fp.size() == 7 and not cake_fp.has([1, 2]) and not cake_fp.has([2, 2]), "cake shop is L-shaped, not a rectangle")
	ok(int(reg.get_route_tile("npc_floor")["cost"]) > 0, "npc_floor cost")
	ok(int(reg.get_route_tile("stairs")["cost"]) > 0, "stairs cost")
	ok(int(reg.get_route_tile("elevator")["cost"]) > 0, "elevator cost")
	ok(int(reg.get_route_tile("stairs_double")["cost"]) > 0, "double stairs cost")

	for path in [SHOP_PREFAB, SHOP_TOAST_PREFAB, SHOP_CAKE_PREFAB, SHOP_DESSERT_PREFAB, NPC_FLOOR_PREFAB, STAIRS_PREFAB, STAIRS_OPENING_PREFAB, ELEVATOR_SHAFT_PREFAB, ELEVATOR_CAR_PREFAB, ELEVATOR_MACHINE_ROOM_PREFAB]:
		var packed = load(String(path))
		ok(packed is PackedScene, "%s should load" % String(path))
		if packed is PackedScene:
			var inst = (packed as PackedScene).instantiate()
			ok(inst is Node3D, "%s root should be Node3D" % String(path))
			if inst is Node3D:
				inst.free()

	# 面包店预制体（retail/shop.tscn）：3×2 六块地板，本地 +X 是店门，-X 是后侧进货口；configure 切换商品陈列
	var sp = load(SHOP_PREFAB)
	if sp is PackedScene:
		var shop = (sp as PackedScene).instantiate() as Node3D
		ok(shop != null and shop.has_method("configure"), "shop prefab has configure")
		if shop != null:
			eq(_prefix_nodes_visible(shop, "Base").size(), 6, "bakery prefab has 6 floor cells (3x2)")
			ok(shop.get_node_or_null("InputPort") is MeshInstance3D, "shop has InputPort")
			ok(shop.get_node_or_null("AccentCounter") is MeshInstance3D, "shop has AccentCounter")
			ok(shop.get_node_or_null("AccentAwning") is MeshInstance3D, "shop has AccentAwning")
			ok(shop.get_node_or_null("AccentSign") is MeshInstance3D, "shop has AccentSign")
			var ip := shop.get_node_or_null("InputPort") as Node3D
			var sign := shop.get_node_or_null("AccentSign") as Node3D
			ok(ip != null and ip.position.x < -0.3, "input port on the back (-X)")
			ok(sign != null and sign.position.x > 0.3, "storefront sign on the front (+X)")
			# 商场店铺全高到天花板（墙/门头到 1.56，与商场墙柱同高、贴上一层楼板底）
			var wall_top := 0.0
			var header_found := false
			for c in shop.get_children():
				if not (c is MeshInstance3D) or not ((c as MeshInstance3D).mesh is BoxMesh):
					continue
				var nm_c := String(c.name)
				if nm_c.begins_with("FrontHeader"):
					header_found = true
				if nm_c.begins_with("Body") or nm_c.begins_with("FrontHeader"):
					var bm_c: BoxMesh = (c as MeshInstance3D).mesh
					wall_top = maxf(wall_top, (c as Node3D).position.y + bm_c.size.y * 0.5)
			ok(header_found, "shop has FrontHeader above the counter")
			ok(absf(wall_top - 1.56) < 0.02, "shop walls/header reach ceiling height 1.56, got %.3f" % wall_top)
			ok(_prefix_nodes_visible(shop, "Product_Bread").size() == 3, "bakery has bread displays on all three front cells")
			ok(_prefix_nodes_visible(shop, "Product_Cake").size() == 3, "bakery prefab also carries cake display nodes (hidden by configure)")
			shop.call("configure", "bakery")
			ok(_all_visible(shop, "Product_Bread"), "bakery shows bread")
			ok(_all_hidden(shop, "Product_Cake"), "bakery hides cake")
			shop.call("configure", "cake_shop")
			ok(_all_hidden(shop, "Product_Bread"), "cake shop hides bread")
			ok(_all_visible(shop, "Product_Cake"), "cake shop shows cake")
			shop.call("configure", "dessert_shop")
			ok(_all_visible(shop, "Product_Bread") and _all_visible(shop, "Product_Cake"), "dessert shop shows both")
			shop.free()

	# 其它店铺预制体：各自面积 / 形状不同
	var shapes := [[SHOP_TOAST_PREFAB, 6], [SHOP_CAKE_PREFAB, 7], [SHOP_DESSERT_PREFAB, 8]]
	for s in shapes:
		var pk = load(String(s[0]))
		if pk is PackedScene:
			var si = (pk as PackedScene).instantiate() as Node3D
			ok(si != null, "%s instantiate" % String(s[0]))
			if si != null:
				eq(_prefix_nodes_visible(si, "Base").size(), int(s[1]), "%s has %d floor cells" % [String(s[0]), int(s[1])])
				ok(si.has_method("configure"), "%s has configure" % String(s[0]))
				si.free()

	var nf = load(NPC_FLOOR_PREFAB)
	if nf is PackedScene:
		var floor_inst = (nf as PackedScene).instantiate() as Node3D
		ok(floor_inst != null and floor_inst.get_node_or_null("Body") is MeshInstance3D, "npc walkway has Body")
		if floor_inst != null:
			floor_inst.free()
	# 楼梯间 2×3：四周细边框底座（不铺满洞口），11 级台阶 + 顶部平台；最高一级与平台无缝衔接，平台顶面 = 层高 1.68（与 2F 楼面齐平）
	var st = load(STAIRS_PREFAB)
	if st is PackedScene:
		var stairs = (st as PackedScene).instantiate() as Node3D
		ok(stairs != null, "stairs instantiate")
		if stairs != null:
			var step_count := 11
			for i in step_count:
				ok(stairs.get_node_or_null("Step_%d" % i) is MeshInstance3D, "stairs has Step_%d" % i)
			ok(stairs.get_node_or_null("Step_%d" % step_count) == null, "stairs has no extra step beyond %d" % step_count)
			ok(stairs.get_node_or_null("Base") == null, "stairs has no full-footprint Base plate (would close the hole below)")
			for bn in ["Base_N", "Base_S", "Base_W", "Base_E"]:
				ok(stairs.get_node_or_null(bn) is MeshInstance3D, "stairs has border strip %s" % bn)
			var base_n := stairs.get_node_or_null("Base_N") as MeshInstance3D
			if base_n != null and base_n.mesh is BoxMesh:
				var bm: BoxMesh = base_n.mesh
				ok(absf(bm.size.x - 1.88) < 0.02 and absf(bm.size.z - 0.12) < 0.02, "stairs Base_N is a thin edge strip, got %s" % str(bm.size))
			for sn in ["Skirt_W", "Skirt_E", "Skirt_N", "Skirt_S"]:
				var sk := stairs.get_node_or_null(sn) as MeshInstance3D
				ok(sk is MeshInstance3D and sk.mesh is BoxMesh, "stairs has %s slab-edge skirt" % sn)
				if sk != null and sk.mesh is BoxMesh:
					var sm: BoxMesh = sk.mesh
					ok(sk.position.y - sm.size.y * 0.5 <= -0.11 and sk.position.y + sm.size.y * 0.5 >= -0.01, "%s closes the 0.12 slab thickness" % sn)
			# 台阶连续：Step_i 的 z 后沿 == Step_{i+1} 的 z 前沿；每级顶面逐级升高
			var prev_top := 0.0
			for i in step_count:
				var si := stairs.get_node_or_null("Step_%d" % i) as MeshInstance3D
				if si == null or not (si.mesh is BoxMesh):
					continue
				var sm: BoxMesh = si.mesh
				var top_i: float = si.position.y + sm.size.y * 0.5
				ok(top_i > prev_top + 0.05, "Step_%d rises above previous step (%.3f > %.3f)" % [i, top_i, prev_top])
				prev_top = top_i
				if i + 1 < step_count:
					var sb := stairs.get_node_or_null("Step_%d" % (i + 1)) as MeshInstance3D
					if sb != null and sb.mesh is BoxMesh:
						var za: float = si.position.z + sm.size.z * 0.5
						var zb: float = sb.position.z - (sb.mesh as BoxMesh).size.z * 0.5
						ok(absf(za - zb) < 0.01, "Step_%d meets Step_%d (%.3f vs %.3f)" % [i, i + 1, za, zb])
			var top_step := stairs.get_node_or_null("Step_%d" % (step_count - 1)) as MeshInstance3D
			var landing := stairs.get_node_or_null("Landing") as MeshInstance3D
			if top_step != null and landing != null and top_step.mesh is BoxMesh and landing.mesh is BoxMesh:
				var zt: float = top_step.position.z + (top_step.mesh as BoxMesh).size.z * 0.5
				var zl: float = landing.position.z - (landing.mesh as BoxMesh).size.z * 0.5
				ok(absf(zt - zl) < 0.01, "top step meets landing with no gap (%.3f vs %.3f)" % [zt, zl])
				var landing_top: float = landing.position.y + (landing.mesh as BoxMesh).size.y * 0.5
				ok(absf(landing_top - 1.68) < 0.01, "stairs landing top is flush with 2F floor (1.68), got %.3f" % landing_top)
				var top_step_top: float = top_step.position.y + (top_step.mesh as BoxMesh).size.y * 0.5
				ok(absf(landing_top - top_step_top - 0.14) < 0.02, "last rise to landing is one step (%.3f vs %.3f)" % [top_step_top, landing_top])
			stairs.free()
	# 双跑楼梯间 4×3：两条错开并排梯段 + 中间平台 + 顶部平台 + 1.56 高围挡墙（与商场墙同色）
	var sd = load("res://src/prefabs/retail/stairs_double.tscn")
	if sd is PackedScene:
		var dstairs = (sd as PackedScene).instantiate() as Node3D
		ok(dstairs != null, "stairs_double instantiate")
		if dstairs != null:
			eq(String(dstairs.get_meta("footprint", "")), "4x3", "double stairs records 4x3 footprint")
			for nm in ["StepA_0", "StepA_5", "Landing_Mid", "StepB_0", "StepB_4", "Landing_Top", "Base_N", "Base_S", "Base_W", "Base_E", "Wall_W", "Wall_E", "Wall_S", "Divider", "Lintel_L", "Lintel_R"]:
				ok(dstairs.get_node_or_null(nm) is MeshInstance3D, "stairs_double has %s" % nm)
			ok(dstairs.get_node_or_null("Base") == null, "stairs_double has no full-footprint Base plate (stacked upper stairs would seal the stairwell hole)")
			var base_d := dstairs.get_node_or_null("Base_N") as MeshInstance3D
			if base_d != null and base_d.mesh is BoxMesh:
				var bdm: BoxMesh = base_d.mesh
				ok(absf(bdm.size.x - 3.76) < 0.02 and absf(bdm.size.z - 0.12) < 0.02, "stairs_double Base_N is a thin front threshold strip, got %s" % str(bdm.size))
			for sn in ["Skirt_W", "Skirt_E", "Skirt_N", "Skirt_S"]:
				var sk := dstairs.get_node_or_null(sn) as MeshInstance3D
				ok(sk is MeshInstance3D and sk.mesh is BoxMesh, "stairs_double has %s slab-edge skirt" % sn)
				if sk != null and sk.mesh is BoxMesh:
					var sm: BoxMesh = sk.mesh
					ok(sk.position.y - sm.size.y * 0.5 <= -0.11 and sk.position.y + sm.size.y * 0.5 >= -0.01, "stairs_double %s closes the 0.12 slab thickness" % sn)
			# 低处（地面高度）不能有任何铺满 4×3 footprint 的板，否则叠到上一层会把下层楼梯井封死
			for ch in dstairs.get_children():
				if ch is MeshInstance3D and (ch as MeshInstance3D).mesh is BoxMesh:
					var cm: BoxMesh = (ch as MeshInstance3D).mesh
					var cy: float = (ch as MeshInstance3D).position.y
					if cy < 0.15:
						ok(not (cm.size.x > 3.0 and cm.size.z > 2.0), "%s at floor level must not cover the whole stairwell footprint, size=%s" % [String(ch.name), str(cm.size)])
			var mid := dstairs.get_node_or_null("Landing_Mid") as MeshInstance3D
			var top_l := dstairs.get_node_or_null("Landing_Top") as MeshInstance3D
			if mid != null and mid.mesh is BoxMesh:
				ok(absf(mid.position.y + (mid.mesh as BoxMesh).size.y * 0.5 - 0.84) < 0.02, "mid landing top at half story 0.84")
			if top_l != null and top_l.mesh is BoxMesh:
				ok(absf(top_l.position.y + (top_l.mesh as BoxMesh).size.y * 0.5 - 1.68) < 0.02, "top landing flush with upper floor 1.68")
			# 两条梯段错开并排：A 跑在左半 (x≈0.53)，B 跑在右半 (x≈2.47)，中间隔墙分隔
			var sa0 := dstairs.get_node_or_null("StepA_0") as MeshInstance3D
			var sb0 := dstairs.get_node_or_null("StepB_0") as MeshInstance3D
			if sa0 != null and sb0 != null:
				ok(sa0.position.x < 1.0 and sb0.position.x > 2.0, "run A left / run B right staggered side by side")
				ok(sa0.position.y < sb0.position.y, "run A is the lower flight, run B the upper return flight")
			# 围挡墙高 1.56
			var ww := dstairs.get_node_or_null("Wall_W") as MeshInstance3D
			var wwt := dstairs.get_node_or_null("Wall_W_Top") as MeshInstance3D
			if ww != null and wwt != null and ww.mesh is BoxMesh and wwt.mesh is BoxMesh:
				var wall_top: float = wwt.position.y + (wwt.mesh as BoxMesh).size.y * 0.5
				ok(absf(wall_top - 1.56) < 0.02, "enclosure wall reaches 1.56 like mall walls, got %.3f" % wall_top)
			dstairs.free()
	var sdo = load("res://src/prefabs/retail/stairs_double_opening.tscn")
	if sdo is PackedScene:
		var dop = (sdo as PackedScene).instantiate() as Node3D
		ok(dop != null, "stairs_double_opening instantiate")
		if dop != null:
			for rn in ["Rim_W", "Rim_E", "Rim_N", "Rim_S"]:
				ok(dop.get_node_or_null(rn) is MeshInstance3D, "double stairs opening has %s frame strip" % rn)
			for sn in ["Skirt_W", "Skirt_E", "Skirt_N", "Skirt_S"]:
				var sk := dop.get_node_or_null(sn) as MeshInstance3D
				ok(sk is MeshInstance3D and sk.mesh is BoxMesh, "double stairs opening has %s slab-edge skirt" % sn)
				if sk != null and sk.mesh is BoxMesh:
					var sm: BoxMesh = sk.mesh
					ok(sk.position.y - sm.size.y * 0.5 <= -0.11 and sk.position.y + sm.size.y * 0.5 >= -0.01, "%s closes the 0.12 slab thickness (y %.2f..%.2f)" % [sn, sk.position.y - sm.size.y * 0.5, sk.position.y + sm.size.y * 0.5])
			dop.free()
	# 楼梯间楼板开口：只保留四周细边框（不再用整块黑色 Hole 盖住洞口，洞口靠楼板挖洞材质透视到下一层）
	var so = load(STAIRS_OPENING_PREFAB)
	if so is PackedScene:
		var opening = (so as PackedScene).instantiate() as Node3D
		ok(opening != null, "stairs opening instantiate")
		if opening != null:
			ok(opening.get_node_or_null("Hole") == null, "stairs opening has no opaque Hole mesh covering the opening")
			for rn in ["Rim_W", "Rim_E", "Rim_N", "Rim_S"]:
				ok(opening.get_node_or_null(rn) is MeshInstance3D, "stairs opening has %s frame strip" % rn)
			for sn in ["Skirt_W", "Skirt_E", "Skirt_N", "Skirt_S"]:
				var sk := opening.get_node_or_null(sn) as MeshInstance3D
				ok(sk is MeshInstance3D and sk.mesh is BoxMesh, "stairs opening has %s slab-edge skirt" % sn)
				if sk != null and sk.mesh is BoxMesh:
					var sm: BoxMesh = sk.mesh
					ok(sk.position.y - sm.size.y * 0.5 <= -0.11 and sk.position.y + sm.size.y * 0.5 >= -0.01, "%s closes the 0.12 slab thickness" % sn)
			opening.free()
	# 电梯拆成两个预制体：井道（每层一段，2×3，无轿厢）+ 轿厢（每个井道只有一个，单独上下移动）
	var sh = load(ELEVATOR_SHAFT_PREFAB)
	if sh is PackedScene:
		var shaft = (sh as PackedScene).instantiate() as Node3D
		ok(shaft != null, "elevator_shaft instantiate")
		if shaft != null:
			eq(String(shaft.get_meta("footprint", "")), "2x3", "elevator shaft prefab is 2x3 footprint")
			ok(shaft.get_node_or_null("Body") == null and shaft.get_node_or_null("AccentLamp") == null, "elevator shaft prefab has no car body/lamp (car is a separate prefab)")
			var shaft_top := 0.0
			for part in ["Wall_W", "Wall_E", "Wall_S", "Post_NW", "Post_SW", "Post_NE", "Post_SE", "Lintel_N", "Base_N", "Base_S", "Base_W", "Base_E", "Skirt_W", "Skirt_E", "Skirt_N", "Skirt_S"]:
				var pm := shaft.get_node_or_null(part) as MeshInstance3D
				ok(pm is MeshInstance3D, "elevator shaft has %s" % part)
				if pm != null and pm.mesh is BoxMesh:
					shaft_top = maxf(shaft_top, pm.position.y + (pm.mesh as BoxMesh).size.y * 0.5)
			ok(absf(shaft_top - 1.56) < 0.02, "elevator shaft walls/lintel reach column height 1.56 so floors stack seamlessly, got %.3f" % shaft_top)
			# 井道底座不能铺满 2×3 洞口（上层楼板在井道 footprint 处挖洞形成连续竖井）
			ok(shaft.get_node_or_null("Base") == null, "elevator shaft has no full-footprint Base plate")
			for sn in ["Skirt_W", "Skirt_E", "Skirt_N", "Skirt_S"]:
				var sk := shaft.get_node_or_null(sn) as MeshInstance3D
				if sk != null and sk.mesh is BoxMesh:
					var sm: BoxMesh = sk.mesh
					ok(sk.position.y - sm.size.y * 0.5 <= -0.11 and sk.position.y + sm.size.y * 0.5 >= -0.01, "elevator %s closes the 0.12 slab thickness" % sn)
			shaft.free()
	var ca = load(ELEVATOR_CAR_PREFAB)
	if ca is PackedScene:
		var car = (ca as PackedScene).instantiate() as Node3D
		ok(car != null, "elevator_car instantiate")
		if car != null:
			eq(String(car.get_meta("footprint", "")), "2x3", "elevator car prefab is 2x3 footprint")
			var car_top := 0.0
			for part in ["Body", "AccentTop", "AccentLamp", "AccentDoorN", "DoorSeam"]:
				var cm := car.get_node_or_null(part) as MeshInstance3D
				ok(cm is MeshInstance3D, "elevator car has %s" % part)
				if cm != null and cm.mesh is BoxMesh:
					car_top = maxf(car_top, cm.position.y + (cm.mesh as BoxMesh).size.y * 0.5)
			ok(car_top < 1.32, "elevator car fits under the shaft door lintel (top %.3f < 1.32)" % car_top)
			car.free()
	# 楼顶电梯机房：小房间（2×3）+ 曳引机/曳引轮/控制柜 + 顶部屋面板 + 封边条
	var mrp = load(ELEVATOR_MACHINE_ROOM_PREFAB)
	if mrp is PackedScene:
		var mr = (mrp as PackedScene).instantiate() as Node3D
		ok(mr != null, "elevator_machine_room instantiate")
		if mr != null:
			eq(String(mr.get_meta("footprint", "")), "2x3", "machine room prefab is 2x3 footprint")
			for part in ["Floor", "Wall_W", "Wall_E", "Wall_S", "Post_NW", "Post_SE", "Lintel_N", "Roof", "HoistMotor", "HoistDrum", "ControlBox", "Skirt_W", "Skirt_E", "Skirt_N", "Skirt_S"]:
				ok(mr.get_node_or_null(part) is MeshInstance3D, "machine room has %s" % part)
			var lintel := mr.get_node_or_null("Lintel_N") as MeshInstance3D
			if lintel != null and lintel.mesh is BoxMesh:
				var lintel_bottom: float = lintel.position.y - (lintel.mesh as BoxMesh).size.y * 0.5
				ok(lintel_bottom >= 0.86, "machine room door opening is tall enough for walker (lintel bottom %.2f)" % lintel_bottom)
			var mr_roof := mr.get_node_or_null("Roof") as MeshInstance3D
			if mr_roof != null and mr_roof.mesh is BoxMesh:
				var roof_top: float = mr_roof.position.y + (mr_roof.mesh as BoxMesh).size.y * 0.5
				ok(roof_top > 1.3 and roof_top < 1.5, "machine room roof caps the small room (top %.2f)" % roof_top)
			mr.free()

# ---------------------------------------------------------------------------
# S1 放置规则
# ---------------------------------------------------------------------------

func test_grid_npc_floor_shop_stairs_elevator_rules() -> void:
	var w := _make_world()
	var g = _grid(w)
	ok(g.reset_layout([Vector2i(16, 12), Vector2i(16, 12)]), "reset 2 floors 16x12")
	# 步行街地板：无方向、不可旋转、按 route_tiles 计费
	ok(g.place(0, Vector2i(1, 4), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE), "npc floor places")
	eq(g.get_kind(0, Vector2i(1, 4)), Protocol.TILE_NPC_FLOOR)
	eq(g.get_dir(0, Vector2i(1, 4)), Protocol.DIR_NONE, "npc floor has no dir")
	not_ok(g.rotate(0, Vector2i(1, 4)), "npc floor not rotatable")
	eq(g.get_tile_cost(Protocol.TILE_NPC_FLOOR), 3, "npc floor cost from route_tiles")

	# 面包店 3×2：没有临街步行街 → needs_walkway；未知店铺 → unknown_shop
	eq(String(g.can_place(0, Vector2i(3, 1), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "bakery"}).get("reason", "")), "needs_walkway", "shop without walkway rejected")
	eq(String(g.can_place(0, Vector2i(3, 1), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "nope"}).get("reason", "")), "unknown_shop", "unknown shop rejected")
	eq(String(g.can_place(0, Vector2i(3, 1), Protocol.TILE_SHOP, Protocol.DIR_EAST, {"shop": "bakery"}).get("reason", "")), "needs_walkway", "walkway must be in front, not beside/behind")
	# 朝南的 3×2 面包店锚点 (3,1)：占用 x=1..3, y=0..1，临街格 (3,2)(2,2)(1,2)
	ok(g.place(0, Vector2i(3, 2), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE), "walkway (3,2)")
	ok(g.place(0, Vector2i(2, 2), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE), "walkway (2,2)")
	eq(String(g.can_place(0, Vector2i(3, 1), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "bakery"}).get("reason", "")), "needs_walkway", "only two of three frontage cells covered is not enough")
	ok(g.place(0, Vector2i(1, 2), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE), "walkway (1,2)")
	ok(bool(g.can_place(0, Vector2i(3, 1), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "bakery"}).get("ok", false)), "shop facing walkway can place")
	ok(g.place(0, Vector2i(3, 1), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "bakery"}), "shop places")
	eq(g.get_kind(0, Vector2i(3, 1)), Protocol.TILE_SHOP)
	eq(g.get_kind(0, Vector2i(1, 0)), Protocol.TILE_SHOP, "footprint extends 3x2 behind the anchor")
	eq(g.get_kind(0, Vector2i(0, 1)), Protocol.TILE_EMPTY, "cell outside footprint stays empty")
	eq(g.get_dir(0, Vector2i(2, 0)), Protocol.DIR_SOUTH, "dir stored on every footprint cell")
	eq(g.get_anchor(0, Vector2i(2, 0)), Vector2i(3, 1), "non-anchor cell resolves to anchor")
	var bcells: Array[Vector2i] = g.get_cells(0, Vector2i(2, 0))
	eq(bcells.size(), 6, "bakery occupies 6 cells")
	ok(_cells_contain(bcells, Vector2i(3, 1)) and _cells_contain(bcells, Vector2i(1, 0)), "get_cells returns full 3x2 footprint")
	eq(g.get_shop_id(0, Vector2i(2, 0)), "bakery", "shop id from meta via non-anchor cell")
	eq(g.get_meta(0, Vector2i(2, 0)).get("shop", ""), "bakery", "meta readable from non-anchor cell")
	eq(g.get_tile_cost(Protocol.TILE_SHOP, {"shop": "bakery"}), 120, "shop cost from machines.json")
	# 旋转：3×2 绕锚点转到西侧需要 y=-1（越界）→ 拒绝
	not_ok(g.rotate(0, Vector2i(3, 1)), "rotating 3x2 shop out of bounds is rejected")
	eq(g.get_dir(0, Vector2i(3, 1)), Protocol.DIR_SOUTH, "direction unchanged after rejected rotate")

	# 蛋糕店 L 形（7 格，3×3 缺东南两角）：锚点 (8,3) 朝南 → x=6..8, y=2..3 + 尾格 (8,1)，(6,1)(7,1) 是缺角
	for x in [8, 7, 6]:
		ok(g.place(0, Vector2i(x, 4), Protocol.TILE_NPC_FLOOR), "walkway (%d,4)" % x)
	ok(g.place(0, Vector2i(8, 3), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "cake_shop"}), "L-shaped cake shop places")
	eq(g.get_kind(0, Vector2i(8, 1)), Protocol.TILE_SHOP, "L tail cell (8,1) occupied")
	eq(g.get_kind(0, Vector2i(7, 1)), Protocol.TILE_EMPTY, "L notch (7,1) stays empty")
	eq(g.get_kind(0, Vector2i(6, 1)), Protocol.TILE_EMPTY, "L notch (6,1) stays empty")
	eq(g.get_cells(0, Vector2i(8, 3)).size(), 7, "cake shop occupies 7 cells")

	# 甜品屋 4×2（8 格）：锚点 (12,3) 朝南 → x=9..12, y=2..3
	for x in [12, 11, 10, 9]:
		ok(g.place(0, Vector2i(x, 4), Protocol.TILE_NPC_FLOOR), "walkway (%d,4)" % x)
	ok(g.place(0, Vector2i(12, 3), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "dessert_shop"}), "4x2 dessert shop places")
	eq(g.get_cells(0, Vector2i(9, 2)).size(), 8, "dessert shop occupies 8 cells")
	eq(g.get_anchor(0, Vector2i(9, 2)), Vector2i(12, 3), "dessert shop anchor resolves from far corner")

	# 吐司小铺 2×3：锚点 (14,6) 朝南 → x=13..14, y=4..6，临街 (14,7)(13,7)
	ok(g.place(0, Vector2i(14, 7), Protocol.TILE_NPC_FLOOR), "walkway (14,7)")
	ok(g.place(0, Vector2i(13, 7), Protocol.TILE_NPC_FLOOR), "walkway (13,7)")
	ok(g.place(0, Vector2i(14, 6), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "toast_shop"}), "toast shop places")
	eq(g.get_cells(0, Vector2i(13, 4)).size(), 6, "toast shop occupies 2x3 = 6 cells")
	eq(g.get_anchor(0, Vector2i(13, 4)), Vector2i(14, 6), "toast shop anchor resolves from far corner")

	# 2×3 楼梯间：锚点 (4,6) → 占 x=4..5, y=6..8；上一层 (4..5, 6..8) 楼板去掉（openings）
	ok(g.place(0, Vector2i(4, 6), Protocol.TILE_STAIRS, Protocol.DIR_NONE), "2x3 stairs place on floor 0")
	var tcells: Array[Vector2i] = g.get_cells(0, Vector2i(5, 8))
	eq(tcells.size(), 6, "stairs occupies 2x3 = 6 cells")
	eq(g.get_anchor(0, Vector2i(5, 8)), Vector2i(4, 6), "stairs anchor resolves from bottom-right cell")
	eq(g.get_dir(0, Vector2i(4, 6)), Protocol.DIR_NORTH, "stairs DIR_NONE normalizes to default dir 0 (2x3)")
	for tc in tcells:
		ok(g.is_stairwell_opening(1, tc), "floor 1 %s floor removed above stairs" % str(tc))
		eq(g.get_kind(1, tc), Protocol.TILE_EMPTY, "floor 1 %s stays empty kind (opening)" % str(tc))
	eq(g.is_stairwell_opening(1, Vector2i(6, 6)), false, "neighbor cell not opened")
	# 旋转：2×3 (dir 0) → 3×2 (dir 1)，锚点不变，本层与上一层 footprint 都切换
	ok(g.rotate(0, Vector2i(5, 8)), "stairs rotate to 3x2")
	eq(g.get_dir(0, Vector2i(4, 6)), Protocol.DIR_EAST, "stairs rotated dir 1")
	eq(g.get_kind(0, Vector2i(6, 6)), Protocol.TILE_STAIRS, "3x2 footprint reaches (6,6)")
	eq(g.get_kind(0, Vector2i(6, 7)), Protocol.TILE_STAIRS, "3x2 footprint reaches (6,7)")
	eq(g.get_kind(0, Vector2i(4, 8)), Protocol.TILE_EMPTY, "old 2x3 bottom cell (4,8) cleared")
	eq(g.get_kind(0, Vector2i(5, 8)), Protocol.TILE_EMPTY, "old 2x3 bottom cell (5,8) cleared")
	eq(g.get_cells(0, Vector2i(6, 7)).size(), 6, "rotated stairs still occupies 6 cells")
	eq(g.get_anchor(0, Vector2i(6, 7)), Vector2i(4, 6), "rotated stairs anchor from bottom-right cell")
	ok(g.is_stairwell_opening(1, Vector2i(6, 7)), "floor 1 (6,7) opened after rotation")
	ok(not g.is_stairwell_opening(1, Vector2i(4, 8)), "floor 1 (4,8) restored after rotation")
	ok(not g.is_stairwell_opening(1, Vector2i(5, 8)), "floor 1 (5,8) restored after rotation")
	# 再转回 2×3 (dir 2)
	ok(g.rotate(0, Vector2i(4, 6)), "stairs rotate back to 2x3")
	eq(g.get_dir(0, Vector2i(4, 6)), Protocol.DIR_SOUTH, "stairs rotated dir 2")
	eq(g.get_kind(0, Vector2i(6, 6)), Protocol.TILE_EMPTY, "3x2-only cell (6,6) cleared")
	eq(g.get_kind(0, Vector2i(5, 8)), Protocol.TILE_STAIRS, "2x3 bottom cell (5,8) restored")
	ok(g.is_stairwell_opening(1, Vector2i(5, 8)), "floor 1 (5,8) opened again")
	ok(not g.is_stairwell_opening(1, Vector2i(6, 7)), "floor 1 (6,7) restored again")
	# 旋转被上层建筑阻挡：floor 1 (6,6) 放传送带后，转到 3×2 会压到它 → occupied_above，保持 2×3
	ok(g.place(1, Vector2i(6, 6), Protocol.TILE_BELT, Protocol.DIR_EAST), "belt above new footprint cell")
	not_ok(g.rotate(0, Vector2i(4, 6)), "stairs rotation blocked by building above")
	eq(g.get_dir(0, Vector2i(4, 6)), Protocol.DIR_SOUTH, "dir unchanged after rejected rotation")
	eq(g.get_kind(0, Vector2i(4, 8)), Protocol.TILE_STAIRS, "footprint unchanged after rejected rotation")
	ok(g.remove(1, Vector2i(6, 6)), "remove floor 1 belt")
	# 开口格：非楼梯建筑被拒，楼梯间可续接
	eq(String(g.can_place(1, Vector2i(4, 6), Protocol.TILE_BELT, Protocol.DIR_EAST, {}).get("reason", "")), "stairwell_opening", "non-stairs blocked on stairwell opening")
	ok(bool(g.can_place(1, Vector2i(4, 6), Protocol.TILE_STAIRS, Protocol.DIR_NONE, {}).get("ok", false)), "stairs can continue through the opening")
	ok(g.place(1, Vector2i(4, 6), Protocol.TILE_STAIRS, Protocol.DIR_NONE), "stairs continuation places on floor 1")
	ok(g.remove(0, Vector2i(4, 6)), "remove lower stairs")
	ok(not g.is_stairwell_opening(1, Vector2i(4, 6)), "removing lower stairs restores floor 1 openings")
	ok(g.remove(1, Vector2i(4, 6)), "remove upper stairs")

	# 上层被非楼梯建筑占用 → occupied_above
	ok(g.place(1, Vector2i(10, 8), Protocol.TILE_BELT, Protocol.DIR_EAST), "belt on floor 1")
	eq(String(g.can_place(0, Vector2i(9, 7), Protocol.TILE_STAIRS, Protocol.DIR_NONE, {}).get("reason", "")), "occupied_above", "stairs rejected when floor above is occupied")
	ok(g.remove(1, Vector2i(10, 8)), "remove floor 1 belt")

	# 电梯 2×3 竖井：一次放置贯穿所有楼层（每层同 footprint 同 occupant），可旋转 2×3 ↔ 3×2，拆任意层全清
	ok(g.place(1, Vector2i(12, 8), Protocol.TILE_ELEVATOR, Protocol.DIR_NONE), "elevator shaft places on floor 1")
	eq(g.get_dir(1, Vector2i(12, 8)), Protocol.DIR_NORTH, "elevator DIR_NONE normalizes to north (2x3)")
	var e_cells := [Vector2i(12, 8), Vector2i(13, 8), Vector2i(12, 9), Vector2i(13, 9), Vector2i(12, 10), Vector2i(13, 10)]
	for ec in e_cells:
		eq(int(g.get_kind(0, ec)), Protocol.TILE_ELEVATOR, "elevator shaft cell %s on floor 0" % str(ec))
		eq(int(g.get_kind(1, ec)), Protocol.TILE_ELEVATOR, "elevator shaft cell %s on floor 1" % str(ec))
	eq(g.get_cells(0, Vector2i(13, 10)).size(), 6, "elevator occupies 2x3 = 6 cells on every floor")
	eq(g.get_cells(1, Vector2i(13, 10)).size(), 6, "elevator occupies 6 cells on floor 1 too")
	eq(g.get_anchor(0, Vector2i(13, 10)), Vector2i(12, 8), "elevator anchor resolves from bottom-right cell")
	eq(g.get_occupant(0, Vector2i(12, 8)), g.get_occupant(1, Vector2i(12, 8)), "elevator shares occupant across floors")
	ok(g.rotate(1, Vector2i(13, 10)), "elevator shaft rotates to 3x2")
	eq(g.get_dir(0, Vector2i(12, 8)), Protocol.DIR_EAST, "rotation updates dir on floor 0")
	eq(g.get_dir(1, Vector2i(12, 8)), Protocol.DIR_EAST, "rotation updates dir on floor 1")
	eq(int(g.get_kind(0, Vector2i(14, 9))), Protocol.TILE_ELEVATOR, "3x2 shaft reaches (14,9) on floor 0")
	eq(int(g.get_kind(1, Vector2i(14, 9))), Protocol.TILE_ELEVATOR, "3x2 shaft reaches (14,9) on floor 1")
	eq(int(g.get_kind(0, Vector2i(12, 10))), Protocol.TILE_EMPTY, "old 2x3 cell cleared on floor 0")
	eq(int(g.get_kind(1, Vector2i(12, 10))), Protocol.TILE_EMPTY, "old 2x3 cell cleared on floor 1")
	eq(g.get_cells(0, Vector2i(14, 9)).size(), 6, "rotated elevator still occupies 6 cells")
	ok(g.remove(0, Vector2i(12, 8)), "remove elevator shaft from floor 0")
	eq(int(g.get_kind(0, Vector2i(14, 9))), Protocol.TILE_EMPTY, "floor 0 shaft cleared")
	eq(int(g.get_kind(1, Vector2i(14, 9))), Protocol.TILE_EMPTY, "floor 1 shaft cleared by removing on floor 0")
	eq(g.get_tile_cost(Protocol.TILE_ELEVATOR), 150)
	# 单层世界：楼梯间 / 电梯 no_adjacent_floor
	var w_single := _make_world()
	var g_single = _grid(w_single)
	eq(String(g_single.can_place(0, Vector2i(4, 4), Protocol.TILE_STAIRS, Protocol.DIR_NONE, {}).get("reason", "")), "no_adjacent_floor", "stairs need another floor")
	eq(String(g_single.can_place(0, Vector2i(4, 4), Protocol.TILE_ELEVATOR, Protocol.DIR_NONE, {}).get("reason", "")), "no_adjacent_floor", "elevator needs another floor")

	# 存档保留多格店铺 / 楼梯间开口
	ok(g.place(0, Vector2i(9, 7), Protocol.TILE_STAIRS, Protocol.DIR_NONE), "stairs at (9,7) for save")
	var snap: Dictionary = g.to_dict()
	var w2 := _make_world()
	var g2 = _grid(w2)
	ok(g2.from_dict(snap), "grid from_dict accepts multi-cell shops and openings")
	eq(g2.get_kind(0, Vector2i(2, 0)), Protocol.TILE_SHOP)
	eq(g2.get_anchor(0, Vector2i(2, 0)), Vector2i(3, 1))
	eq(g2.get_shop_id(0, Vector2i(2, 0)), "bakery")
	eq(g2.get_kind(0, Vector2i(13, 4)), Protocol.TILE_SHOP)
	eq(g2.get_dir(0, Vector2i(14, 6)), Protocol.DIR_SOUTH)
	eq(g2.get_cells(0, Vector2i(9, 2)).size(), 8)
	ok(g2.is_stairwell_opening(1, Vector2i(10, 9)), "stairwell opening restored from save")
	ok(not g2.is_stairwell_opening(1, Vector2i(4, 6)), "removed opening stays cleared after save")
	eq(JSON.stringify(g2.to_dict()), JSON.stringify(snap), "save roundtrip equal")

	# 大店铺原地旋转 90°：新临街格落在旧 footprint 里的部分自动补成步行街，其余新临街格必须已是步行街
	var w_rot := _make_world()
	var g_rot = _grid(w_rot)
	ok(g_rot.reset_layout([Vector2i(12, 12)]), "reset 12x12 for shop rotation")
	for x in range(0, 12):
		ok(g_rot.place(0, Vector2i(x, 5), Protocol.TILE_NPC_FLOOR), "rotation walkway (%d,5)" % x)
	# 3×2 面包店锚点 (5,4) 朝南 → x=3..5, y=3..4，临街 (3,5)(4,5)(5,5)
	ok(g_rot.place(0, Vector2i(5, 4), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "bakery"}), "3x2 bakery places for rotation")
	# 朝西后新 footprint x=5..6, y=2..4；新临街格 (4,4)(4,3)(4,2)：前两格是旧 footprint，第三格 (4,2) 不是步行街 → 拒绝
	eq(String(g_rot._rotate_checked(0, Vector2i(5, 4))), "needs_walkway", "rotation rejected while a new frontage cell is not walkway")
	eq(g_rot.get_dir(0, Vector2i(5, 4)), Protocol.DIR_SOUTH, "dir unchanged after rejected shop rotation")
	ok(g_rot.place(0, Vector2i(4, 2), Protocol.TILE_NPC_FLOOR), "walkway (4,2) for rotation")
	ok(g_rot.rotate(0, Vector2i(5, 4)), "3x2 bakery rotates in place to face west")
	eq(g_rot.get_dir(0, Vector2i(5, 4)), Protocol.DIR_WEST, "rotated shop dir is west")
	for c in [Vector2i(5, 4), Vector2i(5, 3), Vector2i(5, 2), Vector2i(6, 4), Vector2i(6, 3), Vector2i(6, 2)]:
		eq(int(g_rot.get_kind(0, c)), Protocol.TILE_SHOP, "rotated footprint cell %s occupied" % str(c))
	for c in [Vector2i(3, 3), Vector2i(3, 4)]:
		eq(int(g_rot.get_kind(0, c)), Protocol.TILE_EMPTY, "old footprint cell %s cleared" % str(c))
	for c in [Vector2i(4, 4), Vector2i(4, 3), Vector2i(4, 2)]:
		eq(int(g_rot.get_kind(0, c)), Protocol.TILE_NPC_FLOOR, "new frontage cell %s is walkway" % str(c))
	eq(g_rot.get_shop_id(0, Vector2i(6, 2)), "bakery", "rotated shop keeps shop id on new cells")
	eq(g_rot.get_anchor(0, Vector2i(6, 2)), Vector2i(5, 4), "rotated shop anchor unchanged")
	eq(g_rot.get_cells(0, Vector2i(6, 2)).size(), 6, "rotated shop still occupies 6 cells")

# ---------------------------------------------------------------------------
# S7 店铺
# ---------------------------------------------------------------------------

func test_retail_shop_accept_capacity_sell_rotate_remove() -> void:
	var w := _make_world()
	var g = _grid(w)
	var s7 = _s7(w)
	var belt = _belt(w)
	ok(g.reset_layout([Vector2i(16, 12)]), "reset 16x12")
	for x in range(0, 16):
		_place(w, 0, Vector2i(x, 5), Protocol.TILE_NPC_FLOOR)
	# 面包店 (3,4) 朝南 3×2；甜品屋 (10,4) 朝南 4×2；吐司小铺 (13,4) 朝南 2×3
	_place(w, 0, Vector2i(3, 4), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "bakery"})
	_place(w, 0, Vector2i(10, 4), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "dessert_shop"})
	_place(w, 0, Vector2i(13, 4), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "toast_shop"})
	w.step()

	eq(s7.get_shop_id(0, Vector2i(3, 4)), "bakery")
	eq(s7.get_shop_id(0, Vector2i(2, 3)), "bakery", "shop id query via non-anchor footprint cell")
	eq(s7.get_shop_capacity(0, Vector2i(2, 3)), 12, "bakery capacity from data")
	eq(s7.get_shop_total(0, Vector2i(3, 4)), 0)
	ok(s7.is_shop(0, Vector2i(2, 3)), "is_shop via footprint cell")
	not_ok(s7.is_shop(0, Vector2i(3, 5)), "walkway is not a shop")

	# 从非锚点格送入也归一到同一家店
	var b1: int = int(belt.create_item("bread", 0))
	ok(s7.try_accept_shop(0, Vector2i(2, 3), b1), "bakery accepts bread via non-anchor cell")
	eq(s7.get_shop_stock(0, Vector2i(3, 4)), {"bread": 1})
	eq(s7.get_shop_stock(0, Vector2i(2, 3)), {"bread": 1}, "stock query via non-anchor cell")
	eq(s7.get_shop_types(0, Vector2i(2, 3)), ["bread"])
	ok(s7.has_shop_stock(0, Vector2i(2, 3), "bread"))
	# 拒收不卖的品类，且不销毁物品
	var c1: int = int(belt.create_item("cake", 0))
	not_ok(s7.try_accept_shop(0, Vector2i(2, 3), c1), "bakery rejects cake")
	ok(belt.has_item(c1), "rejected cake stays in pool")
	var wheat: int = int(belt.create_item("wheat", 0))
	not_ok(s7.try_accept_shop(0, Vector2i(3, 4), wheat), "shop rejects raw goods")
	ok(belt.has_item(wheat), "rejected wheat stays in pool")
	# 甜品屋 3×2 同时接受面包和蛋糕
	ok(s7.try_accept_shop(0, Vector2i(9, 3), c1), "dessert shop accepts cake via corner cell")
	var b2: int = int(belt.create_item("bread", 0))
	ok(s7.try_accept_shop(0, Vector2i(10, 4), b2), "dessert shop accepts bread")
	eq(s7.get_shop_stock(0, Vector2i(10, 4)), {"bread": 1, "cake": 1}, "dessert shop mixed stock")
	var ds: Dictionary = s7.get_shop_state(0, Vector2i(9, 3))
	eq(ds.get("shop_id", ""), "dessert_shop")
	eq(ds.get("sells", []), ["bread", "cake"])
	eq(ds.get("cell", Vector2i.ZERO), Vector2i(10, 4), "shop state returns anchor cell")

	# 填满面包店容量 12（已有 1 个）
	for i in 11:
		var id_i: int = int(belt.create_item("bread", 0))
		ok(s7.try_accept_shop(0, Vector2i(2, 3), id_i), "accept bread #%d" % (i + 2))
	eq(s7.get_shop_total(0, Vector2i(3, 4)), 12, "bakery full")
	var extra: int = int(belt.create_item("bread", 0))
	not_ok(s7.try_accept_shop(0, Vector2i(2, 3), extra), "full shop rejects extra bread")
	ok(belt.has_item(extra), "rejected item stays in pool")

	# 售卖：扣库存、销毁物品、发 EVT_SALE_MADE（带 shop 字段与锚点格）
	w.drain_events()
	var res: Dictionary = s7.try_sell_shop(0, Vector2i(2, 3), "bread")
	ok(bool(res.get("ok", false)), "shop sells bread: " + str(res))
	eq(int(res.get("price", -1)), 8, "sale price from economy/items")
	eq(s7.get_shop_total(0, Vector2i(3, 4)), 11, "stock decremented after sale")
	var evs: Array[Dictionary] = w.drain_events()
	var sales := _events_of(evs, Protocol.EVT_SALE_MADE)
	eq(sales.size(), 1, "sale event emitted")
	if sales.size() == 1:
		var sp: Dictionary = sales[0]["payload"]
		eq(String(sp.get("shop", "")), "bakery", "sale event carries shop id")
		eq(String(sp.get("item_type", "")), "bread")
		eq(sp.get("cell", Vector2i.ZERO), Vector2i(3, 4), "sale event uses anchor cell")
	var no_cake: Dictionary = s7.try_sell_shop(0, Vector2i(3, 4), "cake")
	not_ok(bool(no_cake.get("ok", true)), "shop cannot sell goods it does not stock")

	# 吐司小铺 2×3 旋转保留库存：朝南 → 朝西时新临街格 (12,4)(12,3) 正好是旧 footprint，自动补成步行街
	var tbread: int = int(belt.create_item("bread", 0))
	ok(s7.try_accept_shop(0, Vector2i(13, 4), tbread), "toast shop accepts bread")
	var toast_stock: Dictionary = s7.get_shop_stock(0, Vector2i(13, 4))
	ok(g.rotate(0, Vector2i(13, 3)), "rotate toast shop to face west")
	w.step()
	eq(s7.get_shop_stock(0, Vector2i(13, 4)), toast_stock, "rotation keeps stock")
	eq(s7.get_shop_state(0, Vector2i(14, 4)).get("dir", -1), Protocol.DIR_WEST, "state reflects new dir")
	eq(s7.get_shop_state(0, Vector2i(14, 4)).get("cell", Vector2i.ZERO), Vector2i(13, 4), "state cell is anchor after rotation")

	# 存档往返（JSON 化）
	var saved: Dictionary = s7.to_dict()
	ok((saved.get("shops", []) as Array).size() == 3, "three shops saved")
	var parsed = JSON.parse_string(JSON.stringify(saved))
	var w2 := _make_world()
	var s7b = _s7(w2)
	ok(s7b.from_dict(parsed), "retail from_dict accepts multi-cell shops")
	eq(s7b.get_shop_stock(0, Vector2i(3, 4)), s7.get_shop_stock(0, Vector2i(3, 4)), "bakery stock restored")
	eq(s7b.get_shop_id(0, Vector2i(10, 4)), "dessert_shop")
	eq(s7b.get_shop_stock(0, Vector2i(10, 4)), {"bread": 1, "cake": 1})
	eq(s7b.get_shop_stock(0, Vector2i(13, 4)), toast_stock, "toast stock restored")
	not_ok(s7b.from_dict({"shelves": [], "checkouts": [], "shops": [{"floor": 0, "x": 1, "y": 1, "dir": 1, "shop_id": "nope", "stock": {}}]}), "unknown shop id rejected in save")
	not_ok(s7b.from_dict({"shelves": [], "checkouts": [], "shops": [{"floor": 0, "x": 1, "y": 1, "dir": 1, "shop_id": "cake_shop", "stock": {"bread": [1]}}]}), "goods not sold by shop rejected in save")

	# 拆除店铺（点非锚点格）：销毁店内库存
	ok(g.remove(0, Vector2i(2, 3)), "remove bakery via non-anchor cell")
	w.step()
	eq(s7.get_shop_stock(0, Vector2i(3, 4)), {}, "removed shop has no stock")
	ok(not s7.is_shop(0, Vector2i(2, 3)), "removed shop footprint no longer shop")

# ---------------------------------------------------------------------------
# S2 传送带送入店铺
# ---------------------------------------------------------------------------

func test_belt_delivers_into_shop_and_backpressure() -> void:
	var w := _make_world()
	var g = _grid(w)
	var belt = _belt(w)
	var s7 = _s7(w)
	ok(g.reset_layout([Vector2i(16, 12)]), "reset 16x12")
	for x in range(0, 16):
		_place(w, 0, Vector2i(x, 5), Protocol.TILE_NPC_FLOOR)
	# 面包店 (4,4) 朝南 2×2，占用 (4,4)(3,4)(4,3)(3,3)；后侧传送带 (4,2) 朝南送入 (4,3)
	_place(w, 0, Vector2i(4, 4), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "bakery"})
	_place(w, 0, Vector2i(4, 2), Protocol.TILE_BELT, Protocol.DIR_SOUTH)
	# 甜品屋 (11,4) 朝南 3×2，占用 x=9..11,y=3..4；后侧传送带 (10,2) 朝南送入 (10,3)
	_place(w, 0, Vector2i(11, 4), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "dessert_shop"})
	_place(w, 0, Vector2i(10, 2), Protocol.TILE_BELT, Protocol.DIR_SOUTH)
	w.step()
	var item: int = int(belt.create_item("bread", 0))
	ok(belt.try_accept(0, Vector2i(4, 2), item), "item enters belt")
	for _i in 20:
		w.step()
	eq(s7.get_shop_total(0, Vector2i(4, 4)), 1, "belt delivered bread into the shop")
	ok(s7.has_shop_stock(0, Vector2i(4, 4), "bread"))
	eq(belt.get_item(item).get("cell", Vector2i(-1, -1)), Vector2i(4, 3), "item position is the shop footprint cell the belt feeds")
	# 传送带送入蛋糕 → 面包店不收 → 停在带上回压
	var cake_id: int = int(belt.create_item("cake", 0))
	ok(belt.try_accept(0, Vector2i(4, 2), cake_id), "cake enters belt")
	for _i in 25:
		w.step()
	eq(s7.get_shop_total(0, Vector2i(4, 4)), 1, "bakery did not take cake")
	ok(int(belt.get_cell_items(0, Vector2i(4, 2)).size()) >= 1, "cake backs up on the belt")

	# 甜品屋满仓回压：先塞满 10 个面包，再从传送带送入第 11 个
	var cap: int = int(s7.get_shop_capacity(0, Vector2i(11, 4)))
	for _i in cap:
		var fill_id: int = int(belt.create_item("bread", 0))
		ok(s7.try_accept_shop(0, Vector2i(9, 3), fill_id), "prefill dessert shop")
	eq(s7.get_shop_total(0, Vector2i(11, 4)), cap, "dessert shop prefilled")
	var extra_id: int = int(belt.create_item("bread", 0))
	ok(belt.try_accept(0, Vector2i(10, 2), extra_id), "extra bread enters belt")
	for _i in 25:
		w.step()
	eq(s7.get_shop_total(0, Vector2i(11, 4)), cap, "full shop stays at capacity")
	eq(belt.get_item(extra_id).get("cell", Vector2i(-1, -1)), Vector2i(10, 2), "extra bread waits on the belt (backpressure)")

# ---------------------------------------------------------------------------
# S8 顾客：步行街 / 店铺购买 / 2×3 楼梯 / 电梯
# ---------------------------------------------------------------------------

func test_customer_flow_npc_floor_shop_and_stairs() -> void:
	var w := _make_world()
	var g = _grid(w)
	var s8 = _s8(w)
	var s7 = _s7(w)
	var belt = _belt(w)
	ok(g.reset_layout([Vector2i(20, 14), Vector2i(20, 14)]), "reset 2 floors 20x14")
	# 0F：入口(1,6) - 步行街(2,6)(3,6) - 2×3 楼梯 A 锚点(4,5)（含 (4,6)）……楼梯 B 锚点(14,5)（含 (15,6)）- 步行街(16,6) - 出口(17,6)
	_place(w, 0, Vector2i(1, 6), Protocol.TILE_ENTRANCE)
	_place(w, 0, Vector2i(2, 6), Protocol.TILE_NPC_FLOOR)
	_place(w, 0, Vector2i(3, 6), Protocol.TILE_NPC_FLOOR)
	_place(w, 0, Vector2i(4, 5), Protocol.TILE_STAIRS)
	_place(w, 0, Vector2i(14, 5), Protocol.TILE_STAIRS)
	_place(w, 0, Vector2i(16, 6), Protocol.TILE_NPC_FLOOR)
	_place(w, 0, Vector2i(17, 6), Protocol.TILE_EXIT)
	# 1F：楼梯 A(4,5) - 步行街 (6..13,6) - 楼梯 B(14,5)；面包店 2×2 锚点 (8,5) 朝南（临街 (7,6)(8,6)）
	for x in range(6, 14):
		_place(w, 1, Vector2i(x, 6), Protocol.TILE_NPC_FLOOR)
	_place(w, 1, Vector2i(4, 5), Protocol.TILE_STAIRS)
	_place(w, 1, Vector2i(14, 5), Protocol.TILE_STAIRS)
	_place(w, 1, Vector2i(8, 5), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "bakery"})
	w.step()
	for _i in 10:
		var id: int = int(belt.create_item("bread", 0))
		ok(s7.try_accept_shop(1, Vector2i(8, 5), id), "stock bakery")
	# 布局校验：没有货架、只有店铺也应通过
	var issues: Array[String] = s8.validate_layout()
	ok(issues.is_empty(), "shop-only layout should validate: " + str(issues))
	ok(s8.is_walkable(0, Vector2i(2, 6)), "npc floor is walkable")
	ok(s8.is_walkable(0, Vector2i(4, 6)), "2x3 stairs walkable")
	ok(s8.is_walkable(0, Vector2i(5, 7)), "every stairs footprint cell walkable")
	ok(s8.is_walkable(1, Vector2i(7, 6)), "upper walkway walkable")
	not_ok(s8.is_walkable(1, Vector2i(8, 5)), "shop itself is not walkable")
	# 2×3 楼梯连接上下相邻层同坐标
	var up: Dictionary = s8.next_step(0, Vector2i(5, 6))
	eq(int(up.get("floor", -1)), 1, "stairs go up to floor 1")
	eq(up.get("cell", Vector2i.ZERO), Vector2i(5, 6), "stairs stay in the same coordinate")
	eq(int(up.get("vertical", 0)), 1, "stairs vertical +1")
	var down: Dictionary = s8.next_step(1, Vector2i(15, 6))
	eq(int(down.get("floor", -1)), 0, "stairs go down to floor 0")
	eq(int(down.get("vertical", 0)), -1)
	ok(s8.get_flow_distance(0, Vector2i(1, 6)) > 0, "entrance reaches exit via upstairs")

	# 顾客：从 0F 入口上楼 → 在 1F 面包店买面包 → 下楼 → 出口离场
	_set_day(w, 600, 600)
	var evs: Array[Dictionary] = []
	var max_floor := 0
	var bought_upstairs := false
	for _t in 620:
		w.step()
		for e in w.drain_events():
			evs.append(e)
		for p in s8.get_customer_positions():
			if int(p["floor"]) > max_floor:
				max_floor = int(p["floor"])
			if int(p["floor"]) == 1 and bool(p["bought"]):
				bought_upstairs = true
	eq(max_floor, 1, "customers went upstairs via 2x3 stairs")
	ok(bought_upstairs, "customer bought from the shop on floor 1")
	var sales := _events_of(evs, Protocol.EVT_SALE_MADE)
	ok(sales.size() >= 1, "sale made at the shop")
	if sales.size() >= 1:
		eq(String((sales[0]["payload"] as Dictionary).get("shop", "")), "bakery", "sale came from the shop")
		eq((sales[0]["payload"] as Dictionary).get("cell", Vector2i.ZERO), Vector2i(8, 5), "sale event anchor cell")
	var left := _events_of(evs, Protocol.EVT_CUSTOMER_LEFT)
	ok(left.size() >= 1, "customers left after buying")
	eq(s8.get_customer_count(), 0, "no customers remain at the end")

func test_customer_flow_elevator_multi_floor_express() -> void:
	var w = _make_world()
	var g = _grid(w)
	var s8 = _s8(w)
	ok(g.add_floor(), "add floor 1")
	ok(g.add_floor(), "add floor 2")
	# 0F：入口(0,2) - 步行街(1,2) - 电梯竖井锚点(2,2)（2×3 占 (2..3, 2..4)，一次放置贯穿 0/1/2F）
	_place(w, 0, Vector2i(0, 2), Protocol.TILE_ENTRANCE)
	_place(w, 0, Vector2i(1, 2), Protocol.TILE_NPC_FLOOR)
	_place(w, 0, Vector2i(2, 2), Protocol.TILE_ELEVATOR)
	ok(int(g.get_kind(1, Vector2i(2, 2))) == Protocol.TILE_ELEVATOR, "shaft passes through floor 1")
	ok(int(g.get_kind(2, Vector2i(3, 4))) == Protocol.TILE_ELEVATOR, "shaft passes through floor 2 (far corner)")
	# 2F：出口 (1,2) 紧邻 2F 电梯格 (2,2)（0F 同坐标是步行街，不同层互不影响）
	_place(w, 2, Vector2i(1, 2), Protocol.TILE_EXIT)
	ok(s8.is_walkable(0, Vector2i(2, 2)), "elevator walkable on floor 0")
	ok(s8.is_walkable(1, Vector2i(2, 2)), "elevator walkable on floor 1")
	ok(s8.is_walkable(2, Vector2i(2, 2)), "elevator walkable on floor 2")
	# 电梯井快线：0F 电梯(2,2) 直达 2F 电梯(2,2) → 出口(1,2)；
	# 距离 = (0,2)→(1,2)→(2,2) 2 + 快线 1 + 出口 1 = 4（若只能逐层上下则要 5，证明快线跳过了 1F）
	eq(s8.get_flow_distance(0, Vector2i(0, 2)), 4, "elevator connects floor 0 to floor 2 directly (skips floor 1)")
	var st: Dictionary = s8.next_step(0, Vector2i(2, 2))
	ok(int(st.get("floor", -1)) >= 1, "elevator step goes up to a higher floor, got %s" % str(st))
	eq(int(st.get("vertical", 0)), 1, "elevator going up has vertical +1")
	eq(st.get("cell", Vector2i.ZERO), Vector2i(2, 2), "elevator same coordinate")
	# 把出口改到 0F (1,2)（紧邻 0F 电梯格 (2,2)），验证电梯也能从 2F 直达 0F（向下的竖向边）
	ok(g.remove(2, Vector2i(1, 2)), "remove upper exit")
	ok(g.remove(0, Vector2i(1, 2)), "remove 0F walkway (1,2) to put exit there")
	_place(w, 0, Vector2i(1, 2), Protocol.TILE_EXIT)
	var back: Dictionary = s8.next_step(2, Vector2i(2, 2))
	eq(int(back.get("floor", -1)), 0, "elevator goes back down to floor 0")
	eq(int(back.get("vertical", 0)), -1)
	eq(back.get("cell", Vector2i.ZERO), Vector2i(2, 2), "elevator down same coordinate")

# ---------------------------------------------------------------------------
# belt_preview 建造交互
# ---------------------------------------------------------------------------

func test_belt_preview_shop_tools_and_placement() -> void:
	var inst = _new_preview()
	if inst == null:
		return
	if not inst.is_built():
		fail("preview should build")
		inst.free()
		return
	var grid = inst.get_grid()
	var root3: Node3D = inst.get_belt_root()
	var f2 := root3.get_node("Floor_2") as Node3D
	var f3 := root3.get_node("Floor_3") as Node3D
	var count0: int = inst.get_tile_count()
	inst._mall._floor_index = 1
	# 快捷键：7 步行街地板，8 面包店，T 循环店铺类型，9 楼梯间，L 电梯
	inst._input(_key_event(KEY_7))
	eq(inst.get_tool_id(), "npc_floor", "7 selects npc_floor")
	inst._input(_key_event(KEY_8))
	eq(inst.get_tool_id(), "shop_bakery", "8 selects shop_bakery")
	eq(inst.get_tool_dir(), Protocol.DIR_EAST, "shop default dir east")
	inst._input(_key_event(KEY_T))
	eq(inst.get_tool_id(), "shop_cake", "T cycles to cake shop")
	inst._input(_key_event(KEY_T))
	eq(inst.get_tool_id(), "shop_dessert", "T cycles to dessert shop")
	inst._input(_key_event(KEY_T))
	eq(inst.get_tool_id(), "shop_toast", "T cycles to toast shop")
	inst._input(_key_event(KEY_T))
	eq(inst.get_tool_id(), "shop_bakery", "T wraps back to bakery")
	inst._input(_key_event(KEY_9))
	eq(inst.get_tool_id(), "stairs", "9 selects stairs")
	inst._input(_key_event(KEY_L))
	eq(inst.get_tool_id(), "elevator", "L selects elevator")
	# 别名
	inst.select_tool("walkway")
	eq(inst.get_tool_id(), "npc_floor", "walkway alias")
	inst.select_tool("cake_shop")
	eq(inst.get_tool_id(), "shop_cake", "cake_shop alias")
	inst.select_tool("stairwell")
	eq(inst.get_tool_id(), "stairs", "stairwell alias")
	inst.select_tool("lift")
	eq(inst.get_tool_id(), "elevator", "lift alias")
	# 各店铺类型映射到对应面积/形状的预制体
	eq(inst._shop_prefab("bakery").resource_path, SHOP_PREFAB, "bakery uses shop.tscn")
	eq(inst._shop_prefab("toast_shop").resource_path, SHOP_TOAST_PREFAB, "toast uses shop_toast.tscn")
	eq(inst._shop_prefab("cake_shop").resource_path, SHOP_CAKE_PREFAB, "cake uses shop_cake.tscn")
	eq(inst._shop_prefab("dessert_shop").resource_path, SHOP_DESSERT_PREFAB, "dessert uses shop_dessert.tscn")

	# 2F 步行街 (36,26)(37,26)(38,26)；面包店 3×2 朝南锚点 (38,25) → 占用 x=36..38, y=24..25
	inst.select_tool("npc_floor")
	ok(inst.place_at(Vector2i(37, 26)), "npc floor (37,26) places on 2F")
	ok(inst.place_at(Vector2i(38, 26)), "npc floor (38,26) places on 2F")
	ok(inst.place_at(Vector2i(36, 26)), "npc floor (36,26) places on 2F")
	var nf_node := f2.get_node_or_null("NpcFloor_2_38_26") as Node3D
	ok(nf_node != null and nf_node.scene_file_path == NPC_FLOOR_PREFAB, "NpcFloor_2_38_26 uses npc_walkway prefab")

	# 店铺：默认朝东时 footprint 会压到步行街 → 不能放；转到朝南（临街 (36,26)(37,26)(38,26)）→ 可以放
	inst.select_tool("shop_bakery")
	inst._set_hover(Vector2i(38, 25))
	not_ok(inst.is_hover_valid(), "hover shows invalid for shop whose footprint/frontage doesn't fit")
	inst.rotate_tool()  # east -> south
	eq(inst.get_tool_dir(), Protocol.DIR_SOUTH, "shop rotated to south")
	inst._set_hover(Vector2i(38, 25))
	ok(inst.is_hover_valid(), "hover shows valid when all frontage cells face walkway")
	ok(inst.place_at(Vector2i(38, 25)), "3x2 bakery places facing the walkway")
	for c in [Vector2i(38, 25), Vector2i(37, 25), Vector2i(36, 25), Vector2i(38, 24), Vector2i(37, 24), Vector2i(36, 24)]:
		eq(int(grid.get_kind(1, c)), Protocol.TILE_SHOP, "bakery footprint cell %s recorded" % str(c))
	eq(grid.get_anchor(1, Vector2i(36, 24)), Vector2i(38, 25), "bakery non-anchor cell resolves to anchor")
	eq(grid.get_shop_id(1, Vector2i(36, 24)), "bakery", "bakery shop id via non-anchor cell")
	eq(grid.get_cells(1, Vector2i(38, 25)).size(), 6, "bakery occupies 6 cells")
	var shop_node := f2.get_node_or_null("Shop_2_38_25") as Node3D
	ok(shop_node != null, "Shop_2_38_25 spawned")
	if shop_node != null:
		eq(shop_node.scene_file_path, SHOP_PREFAB, "bakery uses shop prefab")
		ok(absf(shop_node.rotation.y - (-PI * 0.5)) < 1e-4, "south-facing shop yaw -90°, got %.3f" % shop_node.rotation.y)
		ok(absf(shop_node.position.x - (38.0 - 40.0 + 0.5)) < 1e-4, "shop at anchor cell centre x")
		ok(absf(shop_node.position.z - (25.0 - 24.0 + 0.5)) < 1e-4, "shop at anchor cell centre z")
		ok(_all_visible(shop_node, "Product_Bread"), "bakery shows bread")
		ok(_all_hidden(shop_node, "Product_Cake"), "bakery hides cake")

	# 蛋糕店 L 形朝北放在步行街南侧：锚点 (42,27) 朝北 → 占用 x=42..44, y=27..28 + 尾格 (42,29)，临街 (42,26)(43,26)(44,26)
	inst.select_tool("npc_floor")
	ok(inst.place_at(Vector2i(42, 26)), "npc floor (42,26)")
	ok(inst.place_at(Vector2i(43, 26)), "npc floor (43,26)")
	ok(inst.place_at(Vector2i(44, 26)), "npc floor (44,26)")
	inst.select_tool("shop_cake")
	inst.rotate_tool()  # east -> south
	inst.rotate_tool()  # south -> west
	inst.rotate_tool()  # west -> north
	eq(inst.get_tool_dir(), Protocol.DIR_NORTH, "cake shop facing north")
	ok(inst.place_at(Vector2i(42, 27)), "L-shaped cake shop places north of walkway")
	eq(int(grid.get_kind(1, Vector2i(43, 27))), Protocol.TILE_SHOP, "cake front-right cell occupied")
	eq(int(grid.get_kind(1, Vector2i(42, 29))), Protocol.TILE_SHOP, "cake L tail cell occupied")
	eq(int(grid.get_kind(1, Vector2i(43, 29))), Protocol.TILE_EMPTY, "cake L notch stays empty")
	eq(int(grid.get_kind(1, Vector2i(44, 29))), Protocol.TILE_EMPTY, "cake L notch (44,29) stays empty")
	eq(grid.get_shop_id(1, Vector2i(42, 29)), "cake_shop", "cake shop id via tail cell")
	var cake_node := f2.get_node_or_null("Shop_2_42_27") as Node3D
	ok(cake_node != null, "Shop_2_42_27 spawned")
	if cake_node != null:
		eq(cake_node.scene_file_path, SHOP_CAKE_PREFAB, "cake shop uses shop_cake prefab")
		ok(absf(cake_node.rotation.y - (PI * 0.5)) < 1e-4, "north-facing shop yaw +90°, got %.3f" % cake_node.rotation.y)
		ok(_all_visible(cake_node, "Product_Cake"), "cake shop shows cake")
		ok(_all_hidden(cake_node, "Product_Bread"), "cake shop hides bread")

	# 2×3 单跑楼梯间（锚点 (56,26) → 占 x=56..57, y=26..28，避开默认双跑楼梯）与上一层楼板开口
	inst.select_tool("stairs")
	inst._set_hover(Vector2i(56, 26))
	ok(inst.is_hover_valid(), "2x3 stairs hover is valid")
	ok(inst.place_at(Vector2i(56, 26)), "2x3 stairs place on 2F")
	var stair_cells: Array[Vector2i] = grid.get_cells(1, Vector2i(56, 26))
	eq(stair_cells.size(), 6, "stairs occupies 2x3 cells")
	eq(grid.get_anchor(1, Vector2i(57, 28)), Vector2i(56, 26), "stairs anchor from bottom-right cell")
	var st_node := f2.get_node_or_null("Stairs_2_56_26") as Node3D
	ok(st_node != null and st_node.scene_file_path == STAIRS_PREFAB, "Stairs_2_56_26 uses 2x3 stairs prefab")
	var opening_node := f3.get_node_or_null("StairsOpening_2_56_26") as Node3D
	ok(opening_node != null, "StairsOpening_2_56_26 spawned on Floor_3 (floor above)")
	if opening_node != null:
		eq(opening_node.scene_file_path, STAIRS_OPENING_PREFAB, "floor opening uses stairs_opening prefab")
		ok(absf(opening_node.position.x - (56.0 - 40.0 + 0.5)) < 1e-4, "opening at anchor cell centre x")
		ok(absf(opening_node.position.z - (26.0 - 24.0 + 0.5)) < 1e-4, "opening at anchor cell centre z")
	for c in stair_cells:
		ok(grid.is_stairwell_opening(2, c), "floor above %s floor removed" % str(c))

	# 电梯 2×3 竖井：锚点 (60,26) 朝北（2 宽 × 3 深，占 (60..61, 26..28)），一次放置贯穿所有楼层
	inst.select_tool("elevator")
	eq(inst.get_tool_dir(), Protocol.DIR_NORTH, "elevator default dir north (2x3)")
	eq(inst.get_tool_dir_name(), "↑ 2×3", "elevator dir label shows 2x3")
	ok(inst.place_at(Vector2i(60, 26)), "elevator shaft places on 2F")
	for fi in 10:
		for ec in [Vector2i(60, 26), Vector2i(61, 28)]:
			eq(int(grid.get_kind(fi, ec)), Protocol.TILE_ELEVATOR, "elevator shaft cell %s on floor %d" % [str(ec), fi])
	var el_node := f2.get_node_or_null("Elevator_2_60_26") as Node3D
	ok(el_node != null and el_node.scene_file_path == ELEVATOR_SHAFT_PREFAB, "Elevator_2_60_26 uses elevator shaft prefab")
	var el_f1 := root3.get_node("Floor_1").get_node_or_null("Elevator_1_60_26") as Node3D
	var el_f3 := f3.get_node_or_null("Elevator_3_60_26") as Node3D
	var f10 := root3.get_node("Floor_10") as Node3D
	ok(el_f1 != null, "elevator shaft visual spawned on Floor_1")
	ok(el_f3 != null, "elevator shaft visual spawned on Floor_3")
	ok(f10.get_node_or_null("Elevator_10_60_26") != null, "elevator shaft visual reaches Floor_10")
	# 整个竖井只有一个轿厢（ElevatorCars/ElevatorCar_60_26），初始停靠在放置层 2F
	var cars_root := inst.get_node_or_null("ElevatorCars") as Node3D
	ok(cars_root != null, "ElevatorCars root exists (sibling of BeltLayer)")
	var car_60 := inst.get_elevator_car(Vector2i(60, 26)) as Node3D
	ok(car_60 != null and car_60.scene_file_path == ELEVATOR_CAR_PREFAB, "elevator shaft has exactly one car prefab")
	if car_60 != null:
		ok(absf(car_60.position.y - 1.68) < 0.01, "car starts at placement floor 2F (y=1.68), got %.2f" % car_60.position.y)
		var car_same_name := 0
		for ch in cars_root.get_children():
			if String(ch.name) == "ElevatorCar_60_26":
				car_same_name += 1
		eq(car_same_name, 1, "exactly one car node for shaft (60,26)")
	# 电梯井 2F 及以上楼板去掉（openings），1F 保留井底楼板
	for ec in [Vector2i(60, 26), Vector2i(61, 28)]:
		ok(not grid.is_stairwell_opening(0, ec), "1F slab kept as shaft pit floor at %s" % str(ec))
		for fi_o in range(1, 10):
			ok(grid.is_stairwell_opening(fi_o, ec), "elevator shaft opens floor %d slab at %s" % [fi_o + 1, str(ec)])
	# 店铺 2 + 步行街 6 + 楼梯间 1 + 电梯 1 = +10（电梯竖井按 1 个逻辑对象计）
	eq(inst.get_tile_count(), count0 + 10, "tile count +10 (6 walkways, 2 shops, stairs, elevator)")

	# 拆除：店铺（点非锚点格）、步行街、楼梯间（连上一层开口一起移除）、电梯
	inst.select_tool("demolish")
	ok(inst.demolish_at(Vector2i(37, 24), 1), "demolish bakery via non-anchor cell")
	for c in [Vector2i(38, 25), Vector2i(37, 25), Vector2i(36, 25), Vector2i(38, 24), Vector2i(37, 24), Vector2i(36, 24)]:
		eq(int(grid.get_kind(1, c)), Protocol.TILE_EMPTY, "bakery cell %s cleared" % str(c))
	ok(f2.get_node_or_null("Shop_2_38_25") == null, "bakery node removed")
	ok(inst.demolish_at(Vector2i(42, 29), 1), "demolish cake shop via tail cell")
	ok(f2.get_node_or_null("Shop_2_42_27") == null, "cake shop node removed")
	ok(inst.demolish_at(Vector2i(57, 28), 1), "demolish stairs via non-anchor cell")
	ok(f2.get_node_or_null("Stairs_2_56_26") == null, "stairs node removed")
	ok(f3.get_node_or_null("StairsOpening_2_56_26") == null, "floor opening node removed with stairs")
	for c in stair_cells:
		ok(not grid.is_stairwell_opening(2, c), "floor above %s restored after stairs removed" % str(c))
	ok(inst.demolish_at(Vector2i(61, 28), 1), "demolish elevator via non-anchor cell on 2F")
	ok(f2.get_node_or_null("Elevator_2_60_26") == null, "elevator node removed on 2F")
	ok(root3.get_node("Floor_1").get_node_or_null("Elevator_1_60_26") == null, "elevator node removed on 1F")
	ok(f3.get_node_or_null("Elevator_3_60_26") == null, "elevator node removed on 3F")
	ok(f10.get_node_or_null("Elevator_10_60_26") == null, "elevator node removed on 10F")
	ok(inst.get_elevator_car(Vector2i(60, 26)) == null, "elevator car node removed with shaft")
	ok(cars_root.get_node_or_null("ElevatorCar_60_26") == null, "no orphan ElevatorCar_60_26 after demolish")
	eq(int(grid.get_kind(0, Vector2i(60, 26))), Protocol.TILE_EMPTY, "elevator shaft cleared on floor 0")
	eq(int(grid.get_kind(9, Vector2i(61, 28))), Protocol.TILE_EMPTY, "elevator shaft cleared on floor 9")
	for fi_o in range(1, 10):
		ok(not grid.is_stairwell_opening(fi_o, Vector2i(60, 26)), "elevator shaft opening cleared on floor %d after demolish" % (fi_o + 1))
	for wc in [Vector2i(37, 26), Vector2i(38, 26), Vector2i(36, 26), Vector2i(42, 26), Vector2i(43, 26), Vector2i(44, 26)]:
		ok(inst.demolish_at(wc, 1), "demolish walkway %s" % str(wc))
	ok(f2.get_node_or_null("NpcFloor_2_38_26") == null, "npc floor node removed")
	eq(inst.get_tile_count(), count0, "tile count restored after cleanup")
	inst.free()

# ---------------------------------------------------------------------------
# belt_preview 步行街地板长按拖拽连续铺设
# ---------------------------------------------------------------------------

func test_belt_preview_npc_floor_drag_paint() -> void:
	var inst = _new_preview()
	if inst == null:
		return
	if not inst.is_built():
		fail("preview should build")
		inst.free()
		return
	var grid = inst.get_grid()
	var root3: Node3D = inst.get_belt_root()
	var f2 := root3.get_node("Floor_2") as Node3D
	var count0: int = inst.get_tile_count()
	inst._mall._floor_index = 1
	# 非步行街地板工具不会进入连续铺设
	inst.select_tool("belt")
	not_ok(inst._begin_paint_cell(Vector2i(60, 30)), "belt tool does not start npc floor painting")
	not_ok(inst._painting, "painting stays off for belt tool")
	# 横向长按拖拽：按下 (60,30) → 拖到 (64,30) 一次补齐 5 格
	inst.select_tool("npc_floor")
	ok(inst._begin_paint_cell(Vector2i(60, 30)), "npc floor press starts painting")
	ok(inst._painting, "painting active after press")
	eq(int(grid.get_kind(1, Vector2i(60, 30))), Protocol.TILE_NPC_FLOOR, "press cell placed immediately")
	inst._paint_to_cell(Vector2i(64, 30))
	for x in range(60, 65):
		eq(int(grid.get_kind(1, Vector2i(x, 30))), Protocol.TILE_NPC_FLOOR, "horizontal drag paints (%d,30)" % x)
		ok(f2.get_node_or_null("NpcFloor_2_%d_30" % x) != null, "NpcFloor_2_%d_30 spawned" % x)
	eq(inst.get_tile_count(), count0 + 5, "horizontal drag placed 5 cells")
	inst._end_paint()
	not_ok(inst._painting, "end paint clears painting state")
	# 结束拖拽后再移动不会继续铺
	inst._paint_to_cell(Vector2i(68, 30))
	eq(int(grid.get_kind(1, Vector2i(68, 30))), Protocol.TILE_EMPTY, "painting after release is a no-op")
	# 斜向快速拖拽：(60,32) → (63,35)，Bresenham 补间不留缺口
	ok(inst._begin_paint_cell(Vector2i(60, 32)), "second stroke starts")
	inst._paint_to_cell(Vector2i(63, 35))
	var line: Array[Vector2i] = inst._grid_line_cells(Vector2i(60, 32), Vector2i(63, 35))
	eq(line.size(), 4, "diagonal line has 4 cells")
	for c in line:
		eq(int(grid.get_kind(1, c)), Protocol.TILE_NPC_FLOOR, "diagonal drag paints %s" % str(c))
	eq(inst.get_tile_count(), count0 + 9, "diagonal drag placed 4 more cells")
	inst._end_paint()
	# 拖过已占用格：跳过占用格，两侧仍继续铺
	inst.select_tool("belt")
	ok(inst.place_at(Vector2i(66, 30), 1), "belt occupies (66,30)")
	inst.select_tool("npc_floor")
	ok(inst._begin_paint_cell(Vector2i(65, 30)), "third stroke starts")
	inst._paint_to_cell(Vector2i(67, 30))
	eq(int(grid.get_kind(1, Vector2i(65, 30))), Protocol.TILE_NPC_FLOOR, "cell before obstacle painted")
	eq(int(grid.get_kind(1, Vector2i(66, 30))), Protocol.TILE_BELT, "occupied cell is skipped, belt stays")
	eq(int(grid.get_kind(1, Vector2i(67, 30))), Protocol.TILE_NPC_FLOOR, "cell after obstacle painted")
	eq(inst.get_tile_count(), count0 + 12, "third stroke added 2 floor cells + 1 belt")
	inst._end_paint()
	# 清理
	inst.select_tool("demolish")
	for x in range(60, 65):
		ok(inst.demolish_at(Vector2i(x, 30), 1), "cleanup floor (%d,30)" % x)
	for c in line:
		ok(inst.demolish_at(c, 1), "cleanup diagonal floor %s" % str(c))
	for x in [65, 66, 67]:
		ok(inst.demolish_at(Vector2i(x, 30), 1), "cleanup floor (%d,30)" % x)
	eq(inst.get_tile_count(), count0, "tile count restored after drag paint cleanup")
	inst.free()

# ---------------------------------------------------------------------------
# belt_preview 楼梯间旋转 / 拆除连续拖拽
# ---------------------------------------------------------------------------

func test_belt_preview_stairs_rotation() -> void:
	var inst = _new_preview()
	if inst == null:
		return
	if not inst.is_built():
		fail("preview should build")
		inst.free()
		return
	var grid = inst.get_grid()
	var root3: Node3D = inst.get_belt_root()
	var f2 := root3.get_node("Floor_2") as Node3D
	var f3 := root3.get_node("Floor_3") as Node3D
	var count0: int = inst.get_tile_count()
	inst._mall._floor_index = 1
	# 默认 2×3，按 R 旋转为 3×2
	inst.select_tool("stairs")
	eq(inst.get_tool_dir(), Protocol.DIR_NORTH, "stairs default dir 0")
	eq(inst.get_tool_dir_name(), "↑ 2×3", "stairs default orientation label (low end north, 2x3)")
	inst.rotate_tool()
	eq(inst.get_tool_dir(), Protocol.DIR_EAST, "R rotates stairs dir to 1")
	eq(inst.get_tool_dir_name(), "→ 3×2", "stairs rotated orientation label (low end east, 3x2)")
	# 悬停预览也按 3×2 旋转 + 平移
	inst._set_hover(Vector2i(60, 30))
	ok(inst.is_hover_valid(), "rotated stairs hover valid")
	var hr := inst.get_node_or_null("HoverPreview") as Node3D
	var hn := hr.get_node_or_null("Hover_stairs") as Node3D if hr != null else null
	ok(hn != null, "Hover_stairs exists")
	if hn != null:
		ok(absf(hn.rotation.y - (-PI * 0.5)) < 1e-4, "low-end-east stairs hover yaw -90°, got %.3f" % hn.rotation.y)
		ok(absf(hn.position.x - ((60.0 - 40.0 + 0.5) + 2.0)) < 1e-4, "low-end-east stairs hover shifted +2 x, got %.3f" % hn.position.x)
		ok(absf(hn.position.z - (30.0 - 24.0 + 0.5)) < 1e-4, "low-end-east stairs hover z unchanged")
	# 放置旋转后的 3×2 楼梯间：锚点 (60,30) → 占 x=60..62, y=30..31
	ok(inst.place_at(Vector2i(60, 30)), "3x2 stairs place on 2F")
	eq(grid.get_dir(1, Vector2i(60, 30)), Protocol.DIR_EAST, "grid stores stairs dir 1")
	var cells: Array[Vector2i] = grid.get_cells(1, Vector2i(60, 30))
	eq(cells.size(), 6, "rotated stairs occupies 6 cells")
	ok(cells.has(Vector2i(62, 31)), "3x2 footprint reaches (62,31)")
	ok(not cells.has(Vector2i(60, 32)), "2x3-only cell (60,32) not part of rotated stairs")
	var sn := f2.get_node_or_null("Stairs_2_60_30") as Node3D
	ok(sn != null, "Stairs_2_60_30 spawned")
	if sn != null:
		ok(absf(sn.rotation.y - (-PI * 0.5)) < 1e-4, "low-end-east stairs node yaw -90°, got %.3f" % sn.rotation.y)
		ok(absf(sn.position.x - ((60.0 - 40.0 + 0.5) + 2.0)) < 1e-4, "low-end-east stairs node shifted +2 x")
		# 视觉 footprint 必须和网格 footprint 对齐：预制体 2×3 本地格中心经节点变换后正好落在 (60..62, 30..31)
		var expected_local := {}
		for cx in range(60, 63):
			for cy in range(30, 32):
				expected_local[Vector3(float(cx) - 40.0 + 0.5, 0.0, float(cy) - 24.0 + 0.5)] = true
		for lx in [0, 1]:
			for lz in [0, 1, 2]:
				var wp: Vector3 = sn.transform * Vector3(float(lx), 0.0, float(lz))
				ok(expected_local.has(wp), "3x2 stairs visual cell (%d,%d) aligns with footprint, got %s" % [lx, lz, str(wp)])
	var opn := f3.get_node_or_null("StairsOpening_2_60_30") as Node3D
	ok(opn != null, "rotated opening node on Floor_3")
	if opn != null:
		ok(absf(opn.rotation.y - (-PI * 0.5)) < 1e-4, "low-end-east opening node yaw -90°")
		ok(absf(opn.position.x - ((60.0 - 40.0 + 0.5) + 2.0)) < 1e-4, "low-end-east opening node shifted +2 x")
	for c in cells:
		ok(grid.is_stairwell_opening(2, c), "floor above %s opened" % str(c))
	ok(not grid.is_stairwell_opening(2, Vector2i(60, 32)), "floor above (60,32) not opened")
	# 上一层楼板真正挖洞：Floor_3 的 Room_7_3 地板套上 floor_with_holes 材质，洞口矩形 = 3×2 世界坐标
	var rooms3: Node = inst._mall.get_node_or_null("Map/Floors/Floor_3/Rooms")
	var room73: Node = rooms3.get_node_or_null("Room_7_3") if rooms3 != null else null
	var fm73: MeshInstance3D = room73.get_node_or_null("Floor") as MeshInstance3D if room73 != null else null
	ok(fm73 != null, "Floor_3 Room_7_3 Floor mesh exists")
	if fm73 != null:
		ok(fm73.material_override is ShaderMaterial, "floor above uses hole-cutting shader material")
		if fm73.material_override is ShaderMaterial:
			var hole_mat: ShaderMaterial = fm73.material_override
			# 默认初始布局在 3F 已有左右两个楼梯洞口 + 4 个电梯井洞口，加上测试楼梯 = 7 个
			eq(int(hole_mat.get_shader_parameter("hole_count")), 7, "seven hole rectangles on floor above (2 default stairs + 4 elevators + test stairs)")
			var hr_arr = hole_mat.get_shader_parameter("holes")
			ok(hr_arr is PackedVector4Array and (hr_arr as PackedVector4Array).size() == 7, "holes array has seven rects")
			var found_rect := false
			if hr_arr is PackedVector4Array:
				for h in hr_arr:
					var rect: Vector4 = h
					if absf(rect.x - 20.0) < 1e-3 and absf(rect.y - 6.0) < 1e-3 and absf(rect.z - 23.0) < 1e-3 and absf(rect.w - 8.0) < 1e-3:
						found_rect = true
			ok(found_rect, "hole rect matches test stairs 3x2 footprint world bounds (20..23, 6..8)")
	# 重选工具复位为默认 2×3
	inst.select_tool("stairs")
	eq(inst.get_tool_dir(), Protocol.DIR_NORTH, "reselecting stairs resets dir 0")
	# 拆除并清理
	inst.select_tool("demolish")
	ok(inst.demolish_at(Vector2i(62, 31), 1), "demolish rotated stairs via far cell")
	ok(f2.get_node_or_null("Stairs_2_60_30") == null, "rotated stairs node removed")
	ok(f3.get_node_or_null("StairsOpening_2_60_30") == null, "rotated opening node removed")
	if fm73 != null:
		ok(fm73.material_override is ShaderMaterial, "floor above keeps shader material for default stairs holes")
		if fm73.material_override is ShaderMaterial:
			var hm2: ShaderMaterial = fm73.material_override
			eq(int(hm2.get_shader_parameter("hole_count")), 6, "test stairs hole removed, 2 default stairs + 4 elevator holes remain on 3F")
			var hr2 = hm2.get_shader_parameter("holes")
			var still_test := false
			if hr2 is PackedVector4Array:
				for h2 in hr2:
					var rect2: Vector4 = h2
					if absf(rect2.x - 20.0) < 1e-3 and absf(rect2.y - 6.0) < 1e-3 and absf(rect2.z - 23.0) < 1e-3 and absf(rect2.w - 8.0) < 1e-3:
						still_test = true
			ok(not still_test, "test stairs hole rect removed from floor above")
	eq(inst.get_tile_count(), count0, "tile count restored")
	inst.free()

func test_belt_preview_demolish_drag() -> void:
	var inst = _new_preview()
	if inst == null:
		return
	if not inst.is_built():
		fail("preview should build")
		inst.free()
		return
	var grid = inst.get_grid()
	var root3: Node3D = inst.get_belt_root()
	var f2 := root3.get_node("Floor_2") as Node3D
	var count0: int = inst.get_tile_count()
	inst._mall._floor_index = 1
	# 先铺 5 格步行街地板 (60..64,30)
	inst.select_tool("npc_floor")
	for x in range(60, 65):
		ok(inst.place_at(Vector2i(x, 30)), "place floor (%d,30)" % x)
	eq(inst.get_tile_count(), count0 + 5, "5 floor tiles placed")
	# 非拆除工具不能开始连续拆除
	not_ok(inst._begin_demolish_cell(Vector2i(60, 30)), "npc_floor tool cannot start demolish drag")
	not_ok(inst._demolishing, "demolishing stays off")
	# 拆除长按拖拽：按下 (60,30) 立即拆，拖到 (64,30) 拆完整条
	inst.select_tool("demolish")
	ok(inst._begin_demolish_cell(Vector2i(60, 30)), "demolish press starts drag")
	ok(inst._demolishing, "demolishing active")
	eq(int(grid.get_kind(1, Vector2i(60, 30))), Protocol.TILE_EMPTY, "press cell demolished immediately")
	ok(f2.get_node_or_null("NpcFloor_2_60_30") == null, "press cell visual removed")
	inst._demolish_to_cell(Vector2i(64, 30))
	for x in range(60, 65):
		eq(int(grid.get_kind(1, Vector2i(x, 30))), Protocol.TILE_EMPTY, "drag demolished (%d,30)" % x)
		ok(f2.get_node_or_null("NpcFloor_2_%d_30" % x) == null, "visual removed (%d,30)" % x)
	eq(inst.get_tile_count(), count0, "horizontal demolish drag removed all 5 tiles")
	inst._end_demolish()
	not_ok(inst._demolishing, "end demolish clears state")
	# 结束拖拽后再拖动不会拆
	inst.select_tool("npc_floor")
	ok(inst.place_at(Vector2i(68, 30)), "place floor (68,30)")
	inst.select_tool("demolish")
	inst._demolish_to_cell(Vector2i(68, 30))
	eq(int(grid.get_kind(1, Vector2i(68, 30))), Protocol.TILE_NPC_FLOOR, "demolish after release is a no-op")
	ok(inst.demolish_at(Vector2i(68, 30), 1), "cleanup floor (68,30)")
	eq(inst.get_tile_count(), count0, "tile count back after cleanup")

	# 拖拽拆除多格店铺：2F 步行街 (59,36)(60,36)(61,36)，面包店 3×2 锚点 (61,35) 朝南 → 占 x=59..61, y=34..35
	inst.select_tool("npc_floor")
	ok(inst.place_at(Vector2i(59, 36)), "walkway (59,36)")
	ok(inst.place_at(Vector2i(60, 36)), "walkway (60,36)")
	ok(inst.place_at(Vector2i(61, 36)), "walkway (61,36)")
	inst.select_tool("shop_bakery")
	inst.rotate_tool()  # east -> south
	ok(inst.place_at(Vector2i(61, 35)), "bakery places for demolish drag test")
	ok(f2.get_node_or_null("Shop_2_61_35") != null, "bakery node spawned")
	eq(inst.get_tile_count(), count0 + 4, "3 walkway + 1 shop")
	inst.select_tool("demolish")
	ok(inst._begin_demolish_cell(Vector2i(59, 35)), "demolish drag starts left of shop")
	inst._demolish_to_cell(Vector2i(62, 35))
	ok(f2.get_node_or_null("Shop_2_61_35") == null, "multi-cell shop removed by drag")
	for c in [Vector2i(61, 35), Vector2i(60, 35), Vector2i(59, 35), Vector2i(61, 34), Vector2i(60, 34), Vector2i(59, 34)]:
		eq(int(grid.get_kind(1, c)), Protocol.TILE_EMPTY, "shop footprint cell %s cleared" % str(c))
	inst._end_demolish()
	inst.select_tool("demolish")
	ok(inst.demolish_at(Vector2i(59, 36), 1), "cleanup walkway (59,36)")
	ok(inst.demolish_at(Vector2i(60, 36), 1), "cleanup walkway (60,36)")
	ok(inst.demolish_at(Vector2i(61, 36), 1), "cleanup walkway (61,36)")
	eq(inst.get_tile_count(), count0, "tile count restored after multi-cell demolish drag")
	inst.free()


func test_belt_preview_stairs_four_directions() -> void:
	var inst = _new_preview()
	if inst == null:
		return
	if not inst.is_built():
		fail("preview should build")
		inst.free()
		return
	inst._mall._floor_index = 1
	inst.select_tool("stairs")
	var labels := ["↑ 2×3", "→ 3×2", "↓ 2×3", "← 3×2"]
	var anchor := Vector2i(60, 30)
	for step in 4:
		var dir: int = step
		eq(inst.get_tool_dir(), dir, "tool dir step %d" % step)
		eq(inst.get_tool_dir_name(), labels[step], "stairs label step %d" % step)
		inst._set_hover(anchor)
		ok(inst.is_hover_valid(), "stairs hover valid for dir %d" % dir)
		var hr := inst.get_node_or_null("HoverPreview") as Node3D
		var hn := hr.get_node_or_null("Hover_stairs") as Node3D if hr != null else null
		ok(hn != null, "Hover_stairs exists for dir %d" % dir)
		if hn != null:
			# 期望的网格 footprint：北/南朝向 2×3，东/西朝向 3×2（都以锚点为左上角）
			var w := 2 if dir % 2 == 0 else 3
			var d := 3 if dir % 2 == 0 else 2
			var expected := {}
			for gx in range(anchor.x, anchor.x + w):
				for gy in range(anchor.y, anchor.y + d):
					var lp: Vector3 = inst._cell_local(Vector2i(gx, gy))
					expected[Vector3(lp.x, 1.0 * 1.68, lp.z)] = true
			# 预制体本地 2×3 的 6 个格中心经节点变换后必须正好落在这 6 格上
			for lx in [0, 1]:
				for lz in [0, 1, 2]:
					var wp: Vector3 = hn.transform * Vector3(float(lx), 0.0, float(lz))
					ok(expected.has(wp), "dir %d visual cell (%d,%d) aligns with footprint, got %s" % [dir, lx, lz, str(wp)])
			# 低处（本地 -Z 端）朝向必须等于 dir 的 2D 方向
			var low_world: Vector3 = hn.transform * Vector3(0.5, 0.0, -0.5)
			var high_world: Vector3 = hn.transform * Vector3(0.5, 0.0, 2.5)
			var facing := low_world - high_world
			facing.y = 0.0
			facing = facing.normalized()
			var dv: Vector2i = Protocol.DIR_VECTORS[dir]
			var want := Vector3(float(dv.x), 0.0, float(dv.y))
			ok(facing.dot(want) > 0.99, "dir %d low end faces %s, got %s" % [dir, str(want), str(facing)])
		inst.rotate_tool()
	inst.select_tool("")
	inst.free()

# ---------------------------------------------------------------------------
# 楼梯与 2F 衔接：平台顶面 = 2F 楼面、上层楼板挖洞、2F 步行街接在平台所在行
# ---------------------------------------------------------------------------

func test_stairs_landing_flush_with_second_floor() -> void:
	var inst = _new_preview_ready()
	if inst == null:
		return
	if not inst.is_built():
		fail("preview should build")
		inst.free()
		return
	var grid = inst.get_grid()
	var root3: Node3D = inst.get_belt_root()
	var f1 := root3.get_node("Floor_1") as Node3D
	var f2 := root3.get_node("Floor_2") as Node3D
	# 2F 楼面高度 = 层高 1.68
	ok(absf(f2.position.y - 1.68) < 1e-4, "Floor_2 root sits at story height 1.68, got %.4f" % f2.position.y)

	# 1F 低端北侧步行街 (60,29)；2F 平台所在行（锚点 y+2 = 32）西侧步行街 (59,32)
	inst._mall._floor_index = 0
	inst.select_tool("npc_floor")
	ok(inst.place_at(Vector2i(64, 29), 0), "1F walkway north of stairs")
	ok(inst.place_at(Vector2i(63, 32), 1), "2F walkway beside top landing row")
	inst.select_tool("stairs")
	eq(inst.get_tool_dir(), Protocol.DIR_NORTH, "stairs default low end faces north")
	ok(inst.place_at(Vector2i(64, 30), 0), "2x3 stairs place on 1F")
	ok(grid.is_stairwell_opening(1, Vector2i(64, 32)), "2F floor cell under landing row is opened")
	ok(grid.is_stairwell_opening(1, Vector2i(65, 32)), "2F floor cell under landing east half is opened")
	eq(grid.get_kind(1, Vector2i(63, 32)), Protocol.TILE_NPC_FLOOR, "2F walkway stays walkable next to landing")

	var st_node := f1.get_node_or_null("Stairs_1_64_30") as Node3D
	ok(st_node != null, "Stairs_1_64_30 spawned on Floor_1")
	# 开口节点命名沿用既有约定：名字里的楼层号 = 下层楼梯所在层号 + 1（1F 楼梯 → StairsOpening_1_*），节点挂在 Floor_2。
	var op_node := f2.get_node_or_null("StairsOpening_1_64_30") as Node3D
	ok(op_node != null, "StairsOpening_1_64_30 spawned on Floor_2")
	if st_node != null and op_node != null:
		var landing := st_node.get_node_or_null("Landing") as MeshInstance3D
		ok(landing != null and landing.mesh is BoxMesh, "stairs has Landing mesh")
		if landing != null and landing.mesh is BoxMesh:
			var lm: BoxMesh = landing.mesh
			var landing_local_top: Vector3 = landing.position + Vector3(0.0, lm.size.y * 0.5, 0.0)
			var landing_world_top: Vector3 = st_node.transform * landing_local_top
			var floor2_top_y: float = f2.position.y
			ok(absf(landing_world_top.y - floor2_top_y) < 0.01, "stairs landing top world y %.3f meets 2F floor %.3f" % [landing_world_top.y, floor2_top_y])
			# 平台位于锚点第 3 行（y+2 = 32），横跨 x=60..61 两格，紧邻 2F 步行街 (59,32)
			var lx0: float = landing_world_top.x - lm.size.x * 0.5
			var lx1: float = landing_world_top.x + lm.size.x * 0.5
			var lz0: float = landing_world_top.z - lm.size.z * 0.5
			var lz1: float = landing_world_top.z + lm.size.z * 0.5
			# 格子范围：cell (x,y) 占世界 [x-40, x-39] × [y-24, y-23]；平台应横跨 x=60..61 两格、位于第 32 行内
			ok(lx0 >= 24.0 - 0.01 and lx1 <= 26.0 + 0.01 and lx0 < 25.0 and lx1 > 25.0 and lz0 >= 8.0 - 0.01 and lz1 <= 9.0 + 0.01, "landing spans cells (64,32) and (65,32), x %.2f..%.2f z %.2f..%.2f" % [lx0, lx1, lz0, lz1])
			var walk_edge_x: float = (63.0 - 40.0 + 0.5) + 0.5
			ok(absf(walk_edge_x - lx0) < 0.2, "2F walkway (63,32) sits directly beside landing (walk edge %.2f vs landing %.2f)" % [walk_edge_x, lx0])
			ok(absf((f2.position.y + op_node.position.y) - floor2_top_y) < 0.01, "opening frame sits on 2F floor plane")
		# 楼板挖洞材质：2F 楼板换成 floor_with_holes，洞口矩形列表里应包含测试楼梯 footprint (x 20..22, z 6..9)
		var mat = inst._floor_hole_mats.get(1, null)
		ok(mat is ShaderMaterial, "2F floor gets floor_with_holes material")
		if mat is ShaderMaterial:
			ok(int((mat as ShaderMaterial).get_shader_parameter("hole_count")) >= 1, "2F hole_count >= 1")
			var holes = (mat as ShaderMaterial).get_shader_parameter("holes")
			ok(holes is PackedVector4Array and (holes as PackedVector4Array).size() >= 1, "2F holes packed array set")
			var covers := false
			if holes is PackedVector4Array:
				for h in holes:
					var rect: Vector4 = h
					if rect.x <= 24.01 and rect.z >= 25.99 and rect.y <= 6.01 and rect.w >= 8.99:
						covers = true
			ok(covers, "2F hole list covers test stairs footprint (24..26, 6..9)")

	# 拆掉测试楼梯后，2F 洞口列表不再覆盖该 footprint（默认初始楼梯的洞口仍保留）
	inst.select_tool("demolish")
	ok(inst.demolish_at(Vector2i(64, 30), 0), "demolish stairs")
	var still_covers := false
	if inst._floor_hole_mats.has(1):
		var mat2 = inst._floor_hole_mats[1]
		if mat2 is ShaderMaterial:
			var holes2 = (mat2 as ShaderMaterial).get_shader_parameter("holes")
			if holes2 is PackedVector4Array:
				for h2 in holes2:
					var rect2: Vector4 = h2
					if rect2.x <= 24.01 and rect2.z >= 25.99 and rect2.y <= 6.01 and rect2.w >= 8.99:
						still_covers = true
	ok(not still_covers, "test stairs hole removed from 2F hole list after demolish")
	ok(not grid.is_stairwell_opening(1, Vector2i(64, 32)), "2F opening cleared after demolish")
	inst.free()

# ---------------------------------------------------------------------------
# 调试自由视角
# ---------------------------------------------------------------------------

func test_preview_free_camera() -> void:
	var inst = _new_preview_ready()
	if inst == null:
		return
	if not inst.is_built():
		fail("preview should build")
		inst.free()
		return
	var mall = inst._mall
	inst.select_tool("npc_floor")
	eq(mall.get_view_mode(), "floor", "select_tool enters floor view")
	mall.set_view_mode("free")
	eq(mall.get_view_mode(), "free", "set_view_mode('free') switches to free camera")
	ok(mall.get_free_camera() is Camera3D, "free camera exists")
	ok(mall.get_free_camera().current, "free camera becomes current")
	ok(inst._pick_cell(Vector2(200, 200)) == Vector2i(-1, -1), "free camera does not pick floor cells")

	# 机位与注视点
	mall.set_free_camera_pose(Vector3(10.0, 5.0, 10.0), Vector3(0.0, 1.0, 0.0))
	var pose: Dictionary = mall.get_free_camera_pose()
	ok((pose["position"] as Vector3).distance_to(Vector3(10.0, 5.0, 10.0)) < 1e-4, "free camera position set")
	var fwd: Vector3 = -mall.get_free_camera().transform.basis.z
	var want: Vector3 = (Vector3(0.0, 1.0, 0.0) - Vector3(10.0, 5.0, 10.0)).normalized()
	ok(fwd.dot(want) > 0.999, "free camera looks at target, dot=%.4f" % fwd.dot(want))

	# 右键拖拽转向
	mall._free_looking = true
	var yaw0: float = float(pose["yaw"])
	var pitch0: float = float(pose["pitch"])
	var mm := InputEventMouseMotion.new()
	mm.relative = Vector2(100.0, -50.0)
	mall._free_unhandled_input(mm)
	var pose2: Dictionary = mall.get_free_camera_pose()
	ok(float(pose2["yaw"]) < yaw0 - 0.1, "dragging right turns yaw right")
	ok(float(pose2["pitch"]) > pitch0 + 0.05, "dragging up raises pitch")
	mall._free_looking = false
	# 俯仰限制
	mall._free_pitch = 0.0
	mall._free_looking = true
	var mm2 := InputEventMouseMotion.new()
	mm2.relative = Vector2(0.0, -100000.0)
	mall._free_unhandled_input(mm2)
	ok(absf(float(mall.get_free_camera_pose()["pitch"]) - 1.45) < 1e-3, "free camera pitch clamped")
	mall._free_looking = false

	# 滚轮调速
	var spd0: float = mall.get_free_speed_mul()
	var wheel := InputEventMouseButton.new()
	wheel.button_index = MOUSE_BUTTON_WHEEL_UP
	wheel.pressed = true
	mall._free_unhandled_input(wheel)
	ok(mall.get_free_speed_mul() > spd0, "wheel up raises free camera speed")

	# V 键切换；退出后回到进入前的视角
	mall._unhandled_input(_key_event(KEY_V))
	eq(mall.get_view_mode(), "floor", "V exits free camera back to floor view")
	mall._unhandled_input(_key_event(KEY_V))
	eq(mall.get_view_mode(), "free", "V enters free camera")
	# 自由视角下按工具快捷键会自动回到楼层俯视
	inst.select_tool("stairs")
	eq(mall.get_view_mode(), "floor", "selecting a tool leaves free camera for floor view")
	inst.select_tool("")
	inst.free()

# ---------------------------------------------------------------------------
# 工具栏 UI：全部建筑按钮 + 动作按钮 + 与键盘选择同步
# ---------------------------------------------------------------------------

## 工具按钮所在分类页是否显示（离树测试不能用 is_visible_in_tree）。
func _tool_page_visible(tb, tool_id: String) -> bool:
	var btn = tb.get_tool_button(tool_id)
	if btn == null:
		return false
	var p = btn.get_parent()
	return p is Control and (p as Control).visible

func test_preview_toolbar_ui() -> void:
	var inst = _new_preview_ready()
	if inst == null:
		return
	if not inst.is_built():
		fail("preview should build")
		inst.free()
		return
	var tb = inst.get_node_or_null("Toolbar")
	ok(tb != null, "belt_preview has Toolbar child (prefab)")
	if tb == null:
		inst.free()
		return
	ok(tb.scene_file_path == "res://src/prefabs/ui/preview_toolbar.tscn", "Toolbar uses prefab scene")
	var expected_tools := ["belt", "splitter", "merger", "vertical_belt", "bridge_belt", "npc_floor", "source", "farm", "mill", "kneader", "bread_oven", "cake_oven", "shop_bakery", "shop_cake", "shop_dessert", "shop_toast", "stairs", "stairs_double", "elevator", "wall", "wall_2", "wall_4", "door", "column", "demolish"]
	eq(tb.get_tool_button_ids().size(), expected_tools.size(), "toolbar has a button for every tool")
	for id in expected_tools:
		var btn: Button = tb.get_tool_button(id)
		ok(btn != null, "toolbar has button for %s" % id)
		if btn != null:
			var nm: String = String((inst.TOOLS[id] as Dictionary).get("name", ""))
			ok(btn.text.contains(nm), "button %s shows name %s, got '%s'" % [id, nm, btn.text])
			ok(btn.text.contains(String(inst.TOOL_HOTKEYS[id])), "button %s shows hotkey %s, got '%s'" % [id, String(inst.TOOL_HOTKEYS[id]), btn.text])
	for aid in ["rotate", "shop_cycle", "free_cam", "view_toggle", "floor_down", "floor_up", "pause"]:
		ok(tb.get_action_button(aid) != null, "toolbar has action button %s" % aid)

	# 分类页签：每个分类一个页签；只显示当前分类的工具按钮；点页签切换；快捷键选到别的分类的工具时自动切页
	var expected_cats := ["logistics", "production", "retail", "traffic", "building", "other"]
	eq(tb.get_category_button_ids().size(), expected_cats.size(), "toolbar has a tab for every tool category")
	for cid in expected_cats:
		ok(tb.get_category_button(cid) != null, "toolbar has category tab %s" % cid)
	eq(tb.get_active_category(), "logistics", "logistics tab active by default")
	ok(_tool_page_visible(tb, "belt"), "belt button visible on logistics tab")
	ok(not _tool_page_visible(tb, "farm"), "farm button hidden on logistics tab")
	ok(tb.press_category("production"), "press production category tab")
	eq(tb.get_active_category(), "production", "production tab active after click")
	ok(_tool_page_visible(tb, "farm"), "farm button visible on production tab")
	ok(not _tool_page_visible(tb, "belt"), "belt button hidden on production tab")
	ok(tb.get_category_button("production").button_pressed, "production tab highlighted")
	ok(tb.press_tool("farm"), "press farm tool button")
	eq(inst.get_tool_id(), "farm", "farm selected from production tab")
	# 快捷键选到别的分类的工具 → 自动切到对应页签
	inst._input(_key_event(KEY_1))
	eq(inst.get_tool_id(), "belt", "key 1 selects belt")
	tb.refresh()
	eq(tb.get_active_category(), "logistics", "hotkey auto-switches to the tool's category tab")
	ok(_tool_page_visible(tb, "belt") and tb.get_tool_button("belt").button_pressed, "belt button visible and highlighted")
	inst._input(_key_event(KEY_U))
	eq(inst.get_tool_id(), "farm", "key U selects farm")
	tb.refresh()
	eq(tb.get_active_category(), "production", "hotkey U auto-switches to production tab")
	ok(_tool_page_visible(tb, "farm") and tb.get_tool_button("farm").button_pressed, "farm button visible and highlighted")

	# 点击工具按钮 = 选择工具，状态文本与高亮同步
	ok(tb.press_tool("stairs"), "press stairs tool button")
	eq(inst.get_tool_id(), "stairs", "toolbar button selects stairs")
	ok(tb.get_tool_button("stairs").button_pressed, "stairs button highlighted")
	ok(tb.get_status_text().contains("楼梯间"), "status shows stairs name, got '%s'" % tb.get_status_text())
	ok(tb.get_status_text().contains("2×3"), "status shows stairs direction/shape")
	ok(tb.press_action("rotate"), "press rotate action")
	eq(inst.get_tool_dir(), Protocol.DIR_EAST, "rotate action rotates stairs to east")
	ok(tb.get_status_text().contains("3×2"), "status updates after rotate")
	ok(tb.get_action_button("rotate").text.contains("→"), "rotate button shows new direction")

	# 店铺按钮 + 切换店铺动作
	ok(tb.press_tool("shop_cake"), "press cake shop button")
	eq(inst.get_tool_id(), "shop_cake", "toolbar selects cake shop directly")
	ok(tb.press_action("shop_cycle"), "press shop cycle action")
	eq(inst.get_tool_id(), "shop_dessert", "shop cycle moves cake -> dessert")

	# 键盘快捷键选择后 UI 高亮同步
	inst._input(_key_event(KEY_7))
	eq(inst.get_tool_id(), "npc_floor", "key 7 selects walkway")
	tb.refresh()
	ok(tb.get_tool_button("npc_floor").button_pressed, "walkway button highlighted after keyboard shortcut")
	ok(not tb.get_tool_button("shop_cake").button_pressed, "previous button unhighlighted")

	# 动作按钮：自由视角、切层、鸟瞰/俯视、暂停
	inst._mall.set_view_mode("floor")
	inst._mall.set_floor_index(0)
	eq(inst._mall.get_view_mode(), "floor", "starts in floor view")
	ok(tb.press_action("free_cam"), "press free camera action")
	eq(inst._mall.get_view_mode(), "free", "free camera action enters free view")
	ok(tb.get_view_text().contains("自由视角"), "view label shows free camera, got '%s'" % tb.get_view_text())
	ok(tb.get_action_button("free_cam").text.contains("退出"), "free button offers exit")
	ok(tb.get_help_text().contains("WASD"), "help text explains free camera controls")
	ok(tb.press_action("free_cam"), "press free camera action again")
	eq(inst._mall.get_view_mode(), "floor", "free camera action returns to floor view")
	var fi0: int = inst._mall.get_floor_index()
	ok(tb.press_action("floor_up"), "press next floor action")
	eq(inst._mall.get_floor_index(), fi0 + 1, "floor_up increments floor")
	ok(tb.press_action("floor_down"), "press previous floor action")
	eq(inst._mall.get_floor_index(), fi0, "floor_down decrements floor")
	ok(tb.press_action("view_toggle"), "press view toggle action")
	eq(inst._mall.get_view_mode(), "overview", "view toggle goes to overview")
	ok(tb.press_action("view_toggle"), "press view toggle again")
	eq(inst._mall.get_view_mode(), "floor", "view toggle returns to floor")
	ok(tb.press_action("pause"), "press pause action")
	ok(inst.is_paused(), "pause action pauses simulation")
	ok(tb.press_action("pause"), "press pause action again")
	ok(not inst.is_paused(), "pause action resumes simulation")

	# 工具栏面板存在并拦截鼠标（面板矩形内的点算 UI）
	tb._status_panel.size = Vector2(240.0, 80.0)
	ok(tb.contains_screen_point(Vector2(20.0, 20.0)), "status panel area counts as UI")
	ok(not tb.contains_screen_point(Vector2(1000.0, 400.0)), "3D viewport area is not UI")
	inst.free()


# ---------------------------------------------------------------------------
# 墙体 / 门 / 承重柱建造工具：S1 多格占用与旋转 + belt_preview 预制体/悬停/拆除 + 工具栏
# ---------------------------------------------------------------------------

func test_wall_build_tools_and_prefabs() -> void:
	for path in [
		"res://src/prefabs/mall/mall_wall_1.tscn",
		"res://src/prefabs/mall/mall_wall_2.tscn",
		"res://src/prefabs/mall/mall_wall_4.tscn",
		"res://src/prefabs/mall/mall_door.tscn",
		"res://src/prefabs/mall/mall_column.tscn",
	]:
		ok(load(path) is PackedScene, "wall prefab loads: %s" % path)

	# S1：墙体 4 格占 4 格、锚点归一、重叠拒绝、旋转横墙↔竖墙
	var w = _make_world()
	var g = _grid(w)
	ok(g.reset_layout([Vector2i(20, 14)]), "reset 20x14")
	ok(g.place(0, Vector2i(3, 5), Protocol.TILE_WALL_4, Protocol.DIR_NORTH), "4-cell wall places horizontal")
	for i in 4:
		eq(int(g.get_kind(0, Vector2i(3 + i, 5))), Protocol.TILE_WALL_4, "wall cell %d occupied" % i)
	eq(g.get_cells(0, Vector2i(6, 5)).size(), 4, "wall get_cells returns 4 cells from non-anchor")
	eq(g.get_anchor(0, Vector2i(5, 5)), Vector2i(3, 5), "wall anchor normalized from middle cell")
	not_ok(g.place(0, Vector2i(5, 5), Protocol.TILE_WALL, Protocol.DIR_NORTH), "overlapping wall rejected")
	ok(g.rotate(0, Vector2i(6, 5)), "4-cell wall rotates around anchor")
	eq(g.get_dir(0, Vector2i(3, 5)), Protocol.DIR_EAST, "rotated wall dir east")
	for i in 4:
		eq(int(g.get_kind(0, Vector2i(3, 5 + i))), Protocol.TILE_WALL_4, "vertical wall cell %d occupied" % i)
	for i in range(1, 4):
		eq(int(g.get_kind(0, Vector2i(3 + i, 5))), Protocol.TILE_EMPTY, "old horizontal wall cell %d cleared" % i)
	ok(g.place(0, Vector2i(10, 2), Protocol.TILE_WALL_2, Protocol.DIR_SOUTH), "2-cell wall places horizontal")
	eq(int(g.get_kind(0, Vector2i(11, 2))), Protocol.TILE_WALL_2, "2-cell wall second cell occupied")
	ok(g.place(0, Vector2i(10, 8), Protocol.TILE_DOOR, Protocol.DIR_EAST), "door places")
	eq(int(g.get_kind(0, Vector2i(10, 8))), Protocol.TILE_DOOR, "door occupies 1 cell")
	ok(g.place(0, Vector2i(14, 8), Protocol.TILE_COLUMN, Protocol.DIR_NONE), "column places")
	eq(int(g.get_kind(0, Vector2i(14, 8))), Protocol.TILE_COLUMN, "column occupies 1 cell")
	eq(g.get_dir(0, Vector2i(14, 8)), Protocol.DIR_NONE, "column has no direction")
	not_ok(g.rotate(0, Vector2i(14, 8)), "column is not rotatable")
	# 存档往返保留墙/门/柱
	var saved: Dictionary = g.to_dict()
	var g2 = _make_world()
	ok(g2.get_system("S1_grid").from_dict(saved), "wall save roundtrip")
	eq(int(g2.get_system("S1_grid").get_kind(0, Vector2i(3, 8))), Protocol.TILE_WALL_4, "wall restored from save")

	# belt_preview：工具选择 / 悬停预览 / 放置预制体 / 多格拆除 / 门与柱
	var inst = _new_preview_ready()
	if inst == null:
		return
	if not inst.is_built():
		fail("preview should build")
		inst.free()
		return
	var grid = inst.get_grid()
	var root3: Node3D = inst.get_belt_root()
	var f1 := root3.get_node("Floor_1") as Node3D
	var tb = inst.get_node("Toolbar")
	for tid in ["wall", "wall_2", "wall_4", "door", "column"]:
		ok(tb.get_tool_button(tid) != null, "toolbar has %s button" % tid)
	inst._mall._floor_index = 0
	ok(tb.press_tool("wall_4"), "click wall_4 button")
	eq(inst.get_tool_id(), "wall_4", "toolbar selects wall_4")
	eq(inst.get_tool_dir(), Protocol.DIR_NORTH, "wall defaults to north edge (horizontal)")
	ok(inst.get_tool_dir_name().contains("北边"), "wall dir label describes north edge, got '%s'" % inst.get_tool_dir_name())
	inst._set_hover(Vector2i(60, 30))
	ok(inst.is_hover_valid(), "wall_4 hover valid")
	var hr := inst.get_node_or_null("HoverPreview") as Node3D
	ok(hr != null and hr.get_node_or_null("Hover_wall_4") != null, "wall hover preview node exists")
	ok(inst.place_at(Vector2i(60, 30), 0), "wall_4 places via preview")
	for i in 4:
		eq(int(grid.get_kind(0, Vector2i(60 + i, 30))), Protocol.TILE_WALL_4, "preview wall cell %d occupied" % i)
	var wn := f1.get_node_or_null("Wall4_1_60_30") as Node3D
	ok(wn != null, "Wall4_1_60_30 spawned on Floor_1")
	if wn != null:
		eq(wn.scene_file_path, "res://src/prefabs/mall/mall_wall_4.tscn", "wall_4 uses mall_wall_4 prefab")
		# 锚点 (60,30) 格中心 (20.5, 6.5)；北边横墙长 4：中心 x=20.5+1.5=22.0, z=6.5-0.5=6.0, yaw 0
		ok(absf(wn.position.x - 22.0) < 1e-3 and absf(wn.position.z - 6.0) < 1e-3, "wall_4 sits on north edge of 4-cell footprint, got %s" % str(wn.position))
		ok(absf(wn.rotation.y) < 1e-4, "horizontal wall yaw 0")
	# 拆除非锚点格 → 整条墙与视觉节点一起移除
	inst.select_tool("demolish")
	ok(inst.demolish_at(Vector2i(62, 30), 0), "demolish wall via non-anchor cell")
	ok(f1.get_node_or_null("Wall4_1_60_30") == null, "wall visual node removed")
	for i in 4:
		eq(int(grid.get_kind(0, Vector2i(60 + i, 30))), Protocol.TILE_EMPTY, "wall cell %d cleared" % i)
	# 门（竖墙，东边）与承重柱
	inst.select_tool("door")
	inst.rotate_tool()
	eq(inst.get_tool_dir(), Protocol.DIR_EAST, "door rotated to east edge")
	ok(inst.place_at(Vector2i(64, 30), 0), "door places")
	var dn := f1.get_node_or_null("Door_1_64_30") as Node3D
	ok(dn != null and dn.scene_file_path == "res://src/prefabs/mall/mall_door.tscn", "Door_1_64_30 uses mall_door prefab")
	if dn != null:
		ok(absf(dn.position.x - 25.0) < 1e-3 and absf(dn.position.z - 6.5) < 1e-3, "door sits on east edge, got %s" % str(dn.position))
		ok(absf(dn.rotation.y - PI * 0.5) < 1e-4, "vertical door yaw +90°")
	inst.select_tool("column")
	ok(inst.place_at(Vector2i(66, 30), 0), "column places")
	var cn := f1.get_node_or_null("Column_1_66_30") as Node3D
	ok(cn != null and cn.scene_file_path == "res://src/prefabs/mall/mall_column.tscn", "Column_1_66_30 uses mall_column prefab")
	if cn != null:
		ok(absf(cn.position.x - 26.5) < 1e-3 and absf(cn.position.z - 6.5) < 1e-3, "column centered in cell, got %s" % str(cn.position))
	inst.select_tool("demolish")
	ok(inst.demolish_at(Vector2i(64, 30), 0), "demolish door")
	ok(inst.demolish_at(Vector2i(66, 30), 0), "demolish column")
	ok(f1.get_node_or_null("Door_1_64_30") == null and f1.get_node_or_null("Column_1_66_30") == null, "door and column visuals removed")
	inst.free()


# ---------------------------------------------------------------------------
# 电梯竖井贯穿所有楼层 + 默认初始布局（楼梯 + 竖排两个电梯 + 东/北副门）
# ---------------------------------------------------------------------------

func test_elevator_shaft_vertical_and_default_layout() -> void:
	var inst = _new_preview_ready()
	if inst == null:
		return
	if not inst.is_built():
		fail("preview should build")
		inst.free()
		return
	var grid = inst.get_grid()
	var root3: Node3D = inst.get_belt_root()
	var f1 := root3.get_node("Floor_1") as Node3D
	var f2 := root3.get_node("Floor_2") as Node3D

	# 默认双跑楼梯：左右对称两组核心筒，各自 0..9 层叠放 3×4 双跑楼梯预制体（右侧朝东、左侧朝西），从 1F 一直通向楼顶
	for f in 10:
		var r_anchor := Vector2i(51, 22)
		var l_anchor := Vector2i(26, 22)
		eq(grid.get_kind(f, r_anchor), Protocol.TILE_STAIRS_DOUBLE, "right double stairs on floor %d" % f)
		eq(grid.get_dir(f, r_anchor), Protocol.DIR_EAST, "right double stairs faces east on floor %d" % f)
		eq(grid.get_kind(f, l_anchor), Protocol.TILE_STAIRS_DOUBLE, "left double stairs on floor %d" % f)
		eq(grid.get_dir(f, l_anchor), Protocol.DIR_WEST, "left double stairs faces west on floor %d" % f)
		var rcells: Array[Vector2i] = grid.get_cells(f, r_anchor)
		var lcells: Array[Vector2i] = grid.get_cells(f, l_anchor)
		eq(rcells.size(), 12, "right double stairs floor %d occupies 3x4 = 12 cells" % f)
		eq(lcells.size(), 12, "left double stairs floor %d occupies 3x4 = 12 cells" % f)
		for rr in range(22, 26):
			ok(rcells.has(Vector2i(51, rr)) and rcells.has(Vector2i(53, rr)), "right double stairs floor %d spans x=51..53 row %d" % [f, rr])
			ok(lcells.has(Vector2i(26, rr)) and lcells.has(Vector2i(28, rr)), "left double stairs floor %d spans x=26..28 row %d" % [f, rr])
		var rn := root3.get_node("Floor_%d" % (f + 1)).get_node_or_null("StairsDouble_%d_51_22" % (f + 1)) as Node3D
		var ln := root3.get_node("Floor_%d" % (f + 1)).get_node_or_null("StairsDouble_%d_26_22" % (f + 1)) as Node3D
		ok(rn != null and rn.scene_file_path == "res://src/prefabs/retail/stairs_double.tscn", "right double stairs prefab on Floor_%d" % (f + 1))
		ok(ln != null and ln.scene_file_path == "res://src/prefabs/retail/stairs_double.tscn", "left double stairs prefab on Floor_%d" % (f + 1))
		# 上一层对应 3×4 footprint 的楼板被去掉（openings）；10F 楼梯上去是屋顶层（屋面板挖洞）
		if f < 9:
			ok(grid.is_stairwell_opening(f + 1, Vector2i(51, 22)) and grid.is_stairwell_opening(f + 1, Vector2i(53, 25)), "right double stairs floor %d opens floor %d" % [f, f + 1])
			ok(grid.is_stairwell_opening(f + 1, Vector2i(26, 22)) and grid.is_stairwell_opening(f + 1, Vector2i(28, 25)), "left double stairs floor %d opens floor %d" % [f, f + 1])
		else:
			for rc in [Vector2i(51, 22), Vector2i(53, 25), Vector2i(26, 22), Vector2i(28, 25)]:
				ok(inst.is_walk_floor_opening(10, rc), "10F stairs open roof slab at %s" % str(rc))
	eq(grid.get_kind(9, Vector2i(51, 22)), Protocol.TILE_STAIRS_DOUBLE, "10F right double stairs reach the roof")
	eq(grid.get_kind(9, Vector2i(26, 22)), Protocol.TILE_STAIRS_DOUBLE, "10F left double stairs reach the roof")
	var f10 := root3.get_node("Floor_10") as Node3D
	var f11 := root3.get_node("Floor_11") as Node3D
	ok(f10.get_node_or_null("StairsDouble_10_51_22") != null and f10.get_node_or_null("StairsDouble_10_26_22") != null, "10F has double stairs on both cores")
	ok(f10.get_node_or_null("StairsOpening_9_51_22") == null, "Floor_10 shows no opening frame where 10F double stairs covers it")
	ok(f11 != null and absf(f11.position.y - 16.8) < 1e-4, "roof level Floor_11 at y=16.8")
	var top_op_r := f11.get_node_or_null("StairsOpening_10_51_22") as Node3D
	var top_op_l := f11.get_node_or_null("StairsOpening_10_26_22") as Node3D
	ok(top_op_r != null and top_op_r.scene_file_path == "res://src/prefabs/retail/stairs_double_opening.tscn", "roof right double stairs opening frame on Floor_11")
	ok(top_op_l != null and top_op_l.scene_file_path == "res://src/prefabs/retail/stairs_double_opening.tscn", "roof left double stairs opening frame on Floor_11")
	ok(f2.get_node_or_null("StairsOpening_1_51_22") == null, "Floor_2 shows no opening frame where Floor_2 double stairs covers it")

	# 默认四个电梯：左右各两个 3×2 竖井，竖向排列在楼梯上方，贯穿 10 层；右侧门朝东、左侧门朝西
	var elev_defs := [
		[Vector2i(51, 18), Protocol.DIR_EAST],
		[Vector2i(51, 20), Protocol.DIR_EAST],
		[Vector2i(26, 18), Protocol.DIR_WEST],
		[Vector2i(26, 20), Protocol.DIR_WEST],
	]
	for ed in elev_defs:
		var ea: Vector2i = ed[0]
		var edir: int = int(ed[1])
		eq(grid.get_dir(0, ea), edir, "default elevator %s faces %d" % [str(ea), edir])
		var ecells: Array[Vector2i] = grid.get_cells(0, ea)
		eq(ecells.size(), 6, "default elevator %s occupies 3x2 = 6 cells" % str(ea))
		for fi in 10:
			for c in ecells:
				eq(int(grid.get_kind(fi, c)), Protocol.TILE_ELEVATOR, "elevator %s cell %s on floor %d" % [str(ea), str(c), fi])
			var en := root3.get_node("Floor_%d" % (fi + 1)).get_node_or_null("Elevator_%d_%d_%d" % [fi + 1, ea.x, ea.y]) as Node3D
			ok(en != null and en.scene_file_path == ELEVATOR_SHAFT_PREFAB, "elevator shaft prefab on Floor_%d for %s" % [fi + 1, str(ea)])
			for c in ecells:
				if fi >= 1:
					ok(grid.is_stairwell_opening(fi, c), "elevator %s opens floor %d slab at %s" % [str(ea), fi + 1, str(c)])
				else:
					ok(not grid.is_stairwell_opening(0, c), "1F slab kept at elevator %s cell %s" % [str(ea), str(c)])
		var dcar := inst.get_elevator_car(ea) as Node3D
		ok(dcar != null and dcar.scene_file_path == ELEVATOR_CAR_PREFAB, "default elevator %s has one car prefab" % str(ea))
		if dcar != null:
			ok(absf(dcar.position.y) < 0.01, "default elevator %s car starts at 1F" % str(ea))
		for c in ecells:
			ok(inst.is_walk_floor_opening(10, c), "elevator %s opens roof slab at %s" % [str(ea), str(c)])
		var mr := f11.get_node_or_null("ElevatorMachine_%d_%d" % [ea.x, ea.y]) as Node3D
		ok(mr != null and mr.scene_file_path == ELEVATOR_MACHINE_ROOM_PREFAB, "default elevator %s has rooftop machine room on Floor_11" % str(ea))
	eq(inst.get_elevator_car_count(), 4, "4 default elevator shafts have 4 cars total (not one per floor)")
	# 两侧：下排电梯底部 (row 21) 紧邻双跑楼梯顶部 (row 22)
	ok(grid.is_stairwell_opening(1, Vector2i(51, 22)) and int(grid.get_kind(1, Vector2i(51, 21))) == Protocol.TILE_ELEVATOR, "right 2F double stairs opening row adjacent to elevator shaft row")
	ok(grid.is_stairwell_opening(1, Vector2i(26, 22)) and int(grid.get_kind(1, Vector2i(26, 21))) == Protocol.TILE_ELEVATOR, "left 2F double stairs opening row adjacent to elevator shaft row")
	# 竖井高度衔接 + 左右朝向视觉对齐
	var e1 := f1.get_node_or_null("Elevator_1_51_18") as Node3D
	var e2 := f2.get_node_or_null("Elevator_2_51_18") as Node3D
	ok(e1 != null and e2 != null, "elevator nodes on Floor_1 and Floor_2")
	if e1 != null and e2 != null:
		var e1_top_world: float = f1.position.y + e1.position.y + 1.56 + 0.12
		var e2_bottom_world: float = f2.position.y + e2.position.y
		ok(absf(e1_top_world - e2_bottom_world) < 1e-4, "elevator shaft stacks seamlessly across floor slab (%.3f vs %.3f)" % [e1_top_world, e2_bottom_world])
		ok(absf(e1.rotation.y - (-PI * 0.5)) < 1e-4, "east-facing elevator yaw -90°")
		for lx in [0, 1]:
			for lz in [0, 1, 2]:
				var wp: Vector3 = e1.transform * Vector3(float(lx), 0.0, float(lz))
				var want_lp: Vector3 = inst._cell_local(Vector2i(51 + 2 - lz, 18 + lx))
				ok(wp.distance_to(want_lp) < 1e-3, "right elevator visual cell (%d,%d) aligns with footprint" % [lx, lz])
	var el := f1.get_node_or_null("Elevator_1_26_18") as Node3D
	if el != null:
		ok(absf(el.rotation.y - (PI * 0.5)) < 1e-4, "west-facing elevator yaw +90°")
		for lx in [0, 1]:
			for lz in [0, 1, 2]:
				var wp2: Vector3 = el.transform * Vector3(float(lx), 0.0, float(lz))
				var want_lp2: Vector3 = inst._cell_local(Vector2i(26 + lz, 18 + 1 - lx))
				ok(wp2.distance_to(want_lp2) < 1e-3, "left elevator visual cell (%d,%d) aligns with footprint" % [lx, lz])
	# 双跑楼梯视觉对齐：右侧朝东（3 宽×4 深），本地 4×3 的 12 个格中心必须落在 footprint 格上
	var sdn := f1.get_node_or_null("StairsDouble_1_51_22") as Node3D
	if sdn != null:
		ok(absf(sdn.rotation.y - (-PI * 0.5)) < 1e-4, "east-facing double stairs yaw -90°")
		for lx in 4:
			for lz in 3:
				var wp3: Vector3 = sdn.transform * Vector3(float(lx), 0.0, float(lz))
				var want_lp3: Vector3 = inst._cell_local(Vector2i(51 + 2 - lz, 22 + lx))
				ok(wp3.distance_to(want_lp3) < 1e-3, "double stairs visual cell (%d,%d) aligns with 3x4 footprint" % [lx, lz])
	var sdn_l := f1.get_node_or_null("StairsDouble_1_26_22") as Node3D
	if sdn_l != null:
		ok(absf(sdn_l.rotation.y - (PI * 0.5)) < 1e-4, "west-facing double stairs yaw +90°")
		for lx in 4:
			for lz in 3:
				var wp4: Vector3 = sdn_l.transform * Vector3(float(lx), 0.0, float(lz))
				var want_lp4: Vector3 = inst._cell_local(Vector2i(26 + lz, 22 + 3 - lx))
				ok(wp4.distance_to(want_lp4) < 1e-3, "left double stairs visual cell (%d,%d) aligns with 3x4 footprint" % [lx, lz])

	# 副门：东/西/北（东段、西段）外圈墙各开一个 8 格宽副门（数据 + 场景节点）
	var doc: Dictionary = inst._read_json("res://src/data/mall_map.json")
	var gates: Array = doc.get("gates", []) if doc is Dictionary else []
	var gate_ids := {}
	for gt in gates:
		if gt is Dictionary:
			gate_ids[String((gt as Dictionary).get("id", ""))] = gt
	for gid in ["east_gate", "west_gate", "north_gate", "north_gate_west"]:
		ok(gate_ids.has(gid), "mall_map.json defines %s" % gid)
	var gate_expect := {
		"east_gate": [40.0, 0.0],
		"west_gate": [-40.0, 0.0],
		"north_gate": [16.0, -24.0],
		"north_gate_west": [-16.0, -24.0],
	}
	for gid2 in gate_expect.keys():
		if gate_ids.has(gid2):
			var gd: Dictionary = gate_ids[gid2]
			var gc = gd.get("center", [])
			var want_c: Array = gate_expect[gid2]
			ok(gc is Array and (gc as Array).size() == 2 and absf(float(gc[0]) - float(want_c[0])) < 1e-4 and absf(float(gc[1]) - float(want_c[1])) < 1e-4, "%s center at walkway end %s" % [gid2, str(want_c)])
	var map_scene = load("res://src/scenes/mall_map_preview.tscn")
	if map_scene is PackedScene:
		var mm = (map_scene as PackedScene).instantiate()
		var mf1 := mm.get_node_or_null("Map/Floors/Floor_1") as Node3D
		ok(mf1 != null, "map preview has Floor_1")
		if mf1 != null:
			for gid3 in gate_expect.keys():
				var gn := mf1.get_node_or_null("Gate_%s" % gid3) as Node3D
				var wc: Array = gate_expect[gid3]
				ok(gn != null and gn.position.distance_to(Vector3(float(wc[0]), 0.0, float(wc[1]))) < 1e-3, "Gate_%s at walkway end" % gid3)
				if gn != null:
					if gid3 == "east_gate":
						ok(absf(gn.rotation.y - PI * 0.5) < 1e-4, "east gate opens outward to +X")
					elif gid3 == "west_gate":
						ok(absf(gn.rotation.y - (-PI * 0.5)) < 1e-4, "west gate opens outward to -X")
					elif gid3 == "north_gate":
						ok(absf(absf(gn.rotation.y) - PI) < 1e-4, "north gate opens outward to -Z")
					elif gid3 == "north_gate_west":
						ok(absf(absf(gn.rotation.y) - PI) < 1e-4, "north-west gate opens outward to -Z")
		mm.free()
	inst.free()

# ---------------------------------------------------------------------------
# 双跑（折返）楼梯间：S1 4×3/3×4 放置、旋转、开口；S8 上下楼；belt_preview 工具/悬停/四向对齐
# ---------------------------------------------------------------------------

func test_stairs_double_grid_rotation_flow_and_tools() -> void:
	# ---- S1 规则 ----
	var w = _make_world()
	var g = _grid(w)
	ok(g.reset_layout([Vector2i(20, 16), Vector2i(20, 16)]), "reset 2 floors 20x16")
	ok(g.place(0, Vector2i(3, 3), Protocol.TILE_STAIRS_DOUBLE, Protocol.DIR_NORTH), "double stairs places 4x3 (north)")
	var cells: Array[Vector2i] = g.get_cells(0, Vector2i(6, 5))
	eq(cells.size(), 12, "double stairs occupies 4x3 = 12 cells")
	eq(g.get_anchor(0, Vector2i(6, 5)), Vector2i(3, 3), "double stairs anchor resolves from far corner")
	for c in cells:
		ok(g.is_stairwell_opening(1, c), "floor above %s opened by double stairs" % str(c))
	eq(g.get_tile_cost(Protocol.TILE_STAIRS_DOUBLE), 120, "double stairs cost from route_tiles")
	# 旋转：4×3 (N) → 3×4 (E)，锚点不变，两层 footprint 与 openings 同步
	ok(g.rotate(0, Vector2i(6, 5)), "double stairs rotates to 3x4")
	eq(g.get_dir(0, Vector2i(3, 3)), Protocol.DIR_EAST, "double stairs dir east after rotate")
	eq(g.get_cells(0, Vector2i(5, 6)).size(), 12, "rotated double stairs still 12 cells (3x4)")
	eq(g.get_kind(0, Vector2i(3, 6)), Protocol.TILE_STAIRS_DOUBLE, "3x4 reaches (3,6)")
	eq(g.get_kind(0, Vector2i(6, 3)), Protocol.TILE_EMPTY, "old 4x3 cell (6,3) cleared")
	ok(g.is_stairwell_opening(1, Vector2i(5, 6)), "floor above (5,6) opened after rotate")
	ok(not g.is_stairwell_opening(1, Vector2i(6, 3)), "floor above (6,3) restored after rotate")
	# 上层非楼梯建筑阻挡旋转（当前 3×4，再转回 4×3 会压到 floor 1 的 (6,3)）
	ok(g.place(1, Vector2i(6, 3), Protocol.TILE_BELT, Protocol.DIR_EAST), "belt on floor 1 at (6,3)")
	not_ok(g.rotate(0, Vector2i(3, 3)), "double stairs rotation blocked by building above")
	ok(g.remove(1, Vector2i(6, 3)), "remove blocking belt")
	ok(g.remove(0, Vector2i(3, 3)), "remove double stairs")
	for c2 in [Vector2i(3, 3), Vector2i(5, 6)]:
		ok(not g.is_stairwell_opening(1, c2), "opening %s restored after double stairs removed" % str(c2))

	# ---- S8 顾客走双跑楼梯上楼 ----
	var w2 = _make_world()
	var g2 = _grid(w2)
	var s8 = _s8(w2)
	ok(g2.add_floor(), "add floor 1")
	_set_day(w2, 600, 600, 1)
	# 0F：入口(1,2) - 步行街(2,2) - 双跑楼梯锚点(3,2) 朝北（占 4×3: cols3..6, rows2..4）
	_place(w2, 0, Vector2i(1, 2), Protocol.TILE_ENTRANCE)
	_place(w2, 0, Vector2i(2, 2), Protocol.TILE_NPC_FLOOR)
	_place(w2, 0, Vector2i(3, 2), Protocol.TILE_STAIRS_DOUBLE, Protocol.DIR_NORTH)
	# 1F：出口 (2,2) 紧邻双跑楼梯在 2F 的开口格 (3,2)（0F 同坐标是步行街）
	_place(w2, 1, Vector2i(2, 2), Protocol.TILE_EXIT)
	ok(s8.is_walkable(1, Vector2i(3, 2)), "double stairs opening cell walkable on floor 1")
	var st: Dictionary = s8.next_step(0, Vector2i(3, 2))
	eq(int(st.get("floor", -1)), 1, "double stairs next_step goes up to floor 1")
	eq(int(st.get("vertical", 0)), 1, "double stairs step has vertical +1")
	eq(st.get("cell", Vector2i.ZERO), Vector2i(3, 2), "double stairs same coordinate")
	eq(s8.get_flow_distance(0, Vector2i(1, 2)), 4, "flow distance via double stairs = entrance->walkway->stairs->up->exit")

	# ---- belt_preview：工具、悬停四向对齐、放置/拆除 ----
	var inst = _new_preview_ready()
	if inst == null:
		return
	if not inst.is_built():
		fail("preview should build")
		inst.free()
		return
	var grid = inst.get_grid()
	var root3: Node3D = inst.get_belt_root()
	var f2 := root3.get_node("Floor_2") as Node3D
	var f3 := root3.get_node("Floor_3") as Node3D
	var tb = inst.get_node("Toolbar")
	ok(tb.get_tool_button("stairs_double") != null, "toolbar has stairs_double button")
	ok(tb.press_tool("stairs_double"), "click stairs_double button")
	eq(inst.get_tool_id(), "stairs_double", "toolbar selects double stairs")
	inst._input(_key_event(KEY_N))
	eq(inst.get_tool_id(), "stairs_double", "N selects double stairs")
	var labels := ["↑ 4×3", "→ 3×4", "↓ 4×3", "← 3×4"]
	var anchor := Vector2i(60, 28)
	inst._mall._floor_index = 1
	for step in 4:
		eq(inst.get_tool_dir(), step, "double stairs tool dir step %d" % step)
		eq(inst.get_tool_dir_name(), labels[step], "double stairs label step %d" % step)
		inst._set_hover(anchor)
		ok(inst.is_hover_valid(), "double stairs hover valid for dir %d" % step)
		var hr := inst.get_node_or_null("HoverPreview") as Node3D
		var hn := hr.get_node_or_null("Hover_stairs_double") as Node3D if hr != null else null
		ok(hn != null, "Hover_stairs_double exists for dir %d" % step)
		if hn != null:
			var fw := 4 if step % 2 == 0 else 3
			var fd := 3 if step % 2 == 0 else 4
			var expected: Array[Vector3] = []
			for gx in range(anchor.x, anchor.x + fw):
				for gy in range(anchor.y, anchor.y + fd):
					var lp: Vector3 = inst._cell_local(Vector2i(gx, gy))
					expected.append(Vector3(lp.x, 1.0 * 1.68, lp.z))
			for lx in 4:
				for lz in 3:
					var wp: Vector3 = hn.transform * Vector3(float(lx), 0.0, float(lz))
					var hit_align := false
					for ep in expected:
						if wp.distance_to(ep) < 1e-3:
							hit_align = true
							break
					ok(hit_align, "double stairs dir %d visual cell (%d,%d) aligns with footprint, got %s" % [step, lx, lz, str(wp)])
		inst.rotate_tool()
	# 回到北向放置到 2F (60,28) → 占 cols60..63 rows28..30，3F 同 footprint 去楼板
	inst.select_tool("stairs_double")
	inst._mall._floor_index = 1
	ok(inst.place_at(Vector2i(60, 28)), "double stairs places on 2F")
	var dn := f2.get_node_or_null("StairsDouble_2_60_28") as Node3D
	ok(dn != null and dn.scene_file_path == "res://src/prefabs/retail/stairs_double.tscn", "StairsDouble_2_60_28 spawned on Floor_2")
	var opn := f3.get_node_or_null("StairsOpening_2_60_28") as Node3D
	ok(opn != null and opn.scene_file_path == "res://src/prefabs/retail/stairs_double_opening.tscn", "double stairs opening spawned on Floor_3")
	for gx in range(60, 64):
		for gy in range(28, 31):
			ok(grid.is_stairwell_opening(2, Vector2i(gx, gy)), "3F %s opened by 2F double stairs" % str(Vector2i(gx, gy)))
	inst.select_tool("demolish")
	ok(inst.demolish_at(Vector2i(63, 30), 1), "demolish double stairs via far cell")
	ok(f2.get_node_or_null("StairsDouble_2_60_28") == null, "double stairs node removed")
	ok(f3.get_node_or_null("StairsOpening_2_60_28") == null, "double stairs opening removed")
	ok(not grid.is_stairwell_opening(2, Vector2i(60, 28)), "3F opening cleared after double stairs removed")
	inst.free()

# ---------------------------------------------------------------------------
# 调试小人（第一人称调试视角）
# ---------------------------------------------------------------------------

func test_debug_walker_prefab_and_controller() -> void:
	var packed = load(DEBUG_WALKER_PREFAB)
	ok(packed is PackedScene, "debug_walker prefab loads")
	if packed is PackedScene:
		var w = (packed as PackedScene).instantiate()
		ok(w is Node3D, "debug_walker root is Node3D")
		ok(String((w as Node).get_meta("kind", "")) == "debug_walker", "debug_walker kind meta")
		ok(w.get_node_or_null("WalkCamera") is Camera3D, "debug_walker has WalkCamera (Camera3D)")
		var cam: Camera3D = w.get_node_or_null("WalkCamera") as Camera3D
		ok(cam != null and cam.top_level, "WalkCamera is top_level (ignores character transform)")
		var model: Node3D = w.get_node_or_null("Model") as Node3D
		ok(model != null, "debug_walker has Model node")
		for part in ["Leg_L", "Leg_R", "Arm_L", "Arm_R", "Torso", "Head", "Visor", "Helmet", "Backpack"]:
			ok(model != null and model.get_node_or_null(part) != null, "debug_walker model part %s" % part)
		w.free()

	var inst = _new_preview_ready()
	if inst == null:
		return
	if not inst.is_built():
		fail("preview should build")
		inst.free()
		return
	var walker = inst.get_debug_walker()
	ok(walker != null, "belt_preview instantiates DebugWalker prefab")
	if walker == null:
		inst.free()
		return
	ok(walker.scene_file_path == DEBUG_WALKER_PREFAB, "DebugWalker uses prefab scene")
	ok(not inst.is_walk_mode(), "walk mode off initially")
	ok(not walker.is_active(), "walker inactive initially")
	ok(not walker.visible, "walker hidden initially")
	ok(not walker.get_camera().current, "walk camera not current initially")

	var mall = inst._mall
	mall.set_view_mode("floor")
	mall.set_floor_index(0)
	var tb = inst.get_node("Toolbar")
	ok(tb.get_action_button("walk_mode") != null, "toolbar has walk_mode action button")
	# 按 G 进入第一人称调试模式
	inst._input(_key_event(KEY_G))
	ok(inst.is_walk_mode(), "G enters walk mode")
	ok(walker.is_active() and walker.visible, "walker active + visible in walk mode")
	eq(mall.get_view_mode(), "walk", "mall switches to walk view mode")
	ok(walker.get_camera().current, "walk camera becomes current")
	ok(not walker.get_node("Model").visible, "character model hidden in first-person mode")
	var cam: Camera3D = walker.get_camera()
	var eye0: Vector3 = cam.transform.origin
	var feet0: Vector3 = walker.get_feet_position()
	ok(eye0.distance_to(feet0 + Vector3(0.0, 0.70, 0.0)) < 0.03, "first-person camera sits at eye height, eye=%s feet=%s" % [str(eye0), str(feet0)])
	ok((-cam.transform.basis.z).dot(Vector3(0.0, 0.0, -1.0)) > 0.99, "first-person camera starts looking north")
	ok(tb.get_view_text().contains("第一人称调试"), "toolbar view label shows first-person debug, got '%s'" % tb.get_view_text())
	ok(tb.get_help_text().contains("WASD"), "toolbar help explains walker controls")
	ok(tb.get_action_button("walk_mode").text.contains("退出"), "walk button offers exit")
	ok(tb.get_status_text().contains("第一人称调试"), "status shows walker position/floor")
	# 在小人模式下按建造快捷键不会选工具（输入被小人模式吞掉）
	inst._input(_key_event(KEY_1))
	eq(inst.get_tool_id(), "", "build hotkeys ignored while walking")
	# 移动：默认出生在 1F 南侧主大门内走廊，向北走
	var p0: Vector3 = walker.get_feet_position()
	ok(p0.distance_to(Vector3(0.5, p0.y, 18.5)) < 0.05, "spawn at main gate corridor cell, got %s" % str(p0))
	ok(p0.y > -0.05 and p0.y < 0.12, "spawn stands on 1F walkway surface, y=%.3f" % p0.y)
	walker.simulate_walk(Vector3(0.0, 0.0, -1.0), 0.5)
	var p1: Vector3 = walker.get_feet_position()
	ok(p1.z < p0.z - 1.2, "WASD walk moves north, dz=%.2f" % (p1.z - p0.z))
	ok(absf(p1.x - p0.x) < 0.05, "straight walk keeps x")
	# 第一人称鼠标拖拽转视角 / 滚轮缩放视野（FOV）
	var fwd0: Vector3 = -cam.transform.basis.z
	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_RIGHT
	press.pressed = true
	inst._input(press)
	var mm := InputEventMouseMotion.new()
	mm.position = Vector2(400, 300)
	mm.relative = Vector2(120, 0)
	inst._input(mm)
	var fwd_right: Vector3 = -cam.transform.basis.z
	ok(fwd0.dot(fwd_right) < 0.98, "mouse drag turns first-person view")
	ok(fwd_right.x > 0.15, "dragging right turns view toward east, fwd=%s" % str(fwd_right))
	var mm_down := InputEventMouseMotion.new()
	mm_down.position = Vector2(400, 360)
	mm_down.relative = Vector2(0, 80)
	inst._input(mm_down)
	var fwd_down: Vector3 = -cam.transform.basis.z
	ok(fwd_down.y < -0.1, "dragging down looks down, fwd=%s" % str(fwd_down))
	var rel := InputEventMouseButton.new()
	rel.button_index = MOUSE_BUTTON_RIGHT
	rel.pressed = false
	inst._input(rel)
	var fov0: float = cam.fov
	var wheel := InputEventMouseButton.new()
	wheel.button_index = MOUSE_BUTTON_WHEEL_DOWN
	wheel.pressed = true
	inst._input(wheel)
	ok(cam.fov > fov0 + 1.0, "mouse wheel widens first-person FOV")
	# 第一人称镜头位置平滑：沿走廊行走镜头不会单帧猛跳
	ok(walker.teleport_to_cell(Vector2i(40, 35), 0), "teleport for first-person smoothness check")
	walker.set_camera_look(0.0, 0.0, 70.0)
	var cam_prev: Vector3 = walker.get_camera().transform.origin
	var cam_max_jump := 0.0
	for _i in 240:
		walker.simulate_walk(Vector3(1.0, 0.0, 0.0), 1.0 / 60.0)
		var cp: Vector3 = walker.get_camera().transform.origin
		cam_max_jump = maxf(cam_max_jump, cp.distance_to(cam_prev))
		cam_prev = cp
	ok(cam_max_jump < 0.12, "first-person camera does not snap while walking (max per-frame jump %.3f)" % cam_max_jump)
	# 小人模式楼层可见性：室内只显示当前层与上下相邻层，室外/露台显示整栋；退出恢复全部
	ok(inst.get_belt_root().get_node("Floor_1").visible, "walk mode keeps current floor visible")
	ok(inst.get_belt_root().get_node("Floor_2").visible, "walk mode keeps next floor visible")
	ok(inst.get_belt_root().get_node("Floor_3").visible, "walk mode keeps floor above next (stairwell ceiling) visible")
	ok(not inst.get_belt_root().get_node("Floor_4").visible, "walk mode hides floors 3+ levels above")
	ok(not (inst._mall.get_node("Map/Floors/Floor_10") as Node3D).visible, "walk mode hides mall floor 10 when indoors on 1F")
	ok(walker.teleport_to(Vector3(50.0, -0.08, 40.0)), "teleport outside building")
	ok((inst._mall.get_node("Map/Floors/Floor_10") as Node3D).visible, "outdoor view shows the whole tower")
	ok(inst.get_belt_root().get_node("Floor_10").visible, "outdoor view shows top BeltLayer floor")
	# 墙体阻挡：1F 东侧外墙（避开东门开口 z∈[-4,4]）
	ok(walker.teleport_to_cell(Vector2i(78, 30), 0), "teleport near east outer wall")
	walker.simulate_walk(Vector3(1.0, 0.0, 0.0), 0.9)
	var pw: Vector3 = walker.get_feet_position()
	ok(pw.x < 39.9, "outer wall blocks walking east, x=%.2f" % pw.x)
	ok(pw.x > 39.2, "walker reached the wall before being blocked, x=%.2f" % pw.x)
	# 双跑楼梯：1F 右核心筒 (51,22) 朝东，沿左跑→中间平台→右跑→上层出口
	ok(walker.teleport_to(Vector3(14.4, 0.0, -0.97)), "teleport to double stairs entrance")
	walker.simulate_walk(Vector3(-1.0, 0.0, 0.0), 0.8)
	var ps1: Vector3 = walker.get_feet_position()
	ok(absf(ps1.y - 0.84) < 0.03, "left run climbs to mid landing 0.84, y=%.3f" % ps1.y)
	walker.simulate_walk(Vector3(0.0, 0.0, 1.0), 0.62)
	var ps2: Vector3 = walker.get_feet_position()
	ok(absf(ps2.y - 0.84) < 0.03, "mid landing stays at 0.84, y=%.3f" % ps2.y)
	walker.simulate_walk(Vector3(1.0, 0.0, 0.0), 0.9)
	var ps3: Vector3 = walker.get_feet_position()
	ok(absf(ps3.y - 1.68) < 0.06, "right run reaches upper floor 1.68, y=%.3f" % ps3.y)
	eq(walker.get_current_floor(), 1, "walker ends on 2F after climbing double stairs")
	# 10F 双跑楼梯通向楼顶：从 10F 楼梯入口沿同样路线爬到屋顶层（index 10, y=16.8）
	ok(walker.teleport_to(Vector3(14.4, 15.12, -0.97)), "teleport to 10F double stairs entrance")
	walker.simulate_walk(Vector3(-1.0, 0.0, 0.0), 0.8)
	walker.simulate_walk(Vector3(0.0, 0.0, 1.0), 0.62)
	walker.simulate_walk(Vector3(1.0, 0.0, 0.0), 0.9)
	var pr: Vector3 = walker.get_feet_position()
	ok(absf(pr.y - 16.8) < 0.06, "10F double stairs reach the roof top (y=%.3f)" % pr.y)
	eq(walker.get_current_floor(), 10, "walker ends on roof level after climbing 10F stairs")
	ok(walker.get_status_text().contains("楼顶"), "status shows 楼顶 on the roof, got '%s'" % walker.get_status_text())
	walker.simulate_walk(Vector3(1.0, 0.0, 0.0), 0.8)
	ok(absf(walker.get_feet_position().y - 16.8) < 0.02, "walker can walk on the roof slab")
	# 电梯：右核心筒电梯 (51,18) 朝东，站在门口 (54,18)，Q/E 上下楼
	ok(walker.teleport_to_cell(Vector2i(54, 18), 0), "teleport to elevator door on 1F")
	var pe0: Vector3 = walker.get_feet_position()
	inst._input(_key_event(KEY_E))
	ok(absf(walker.get_feet_position().y - 1.68) < 0.06, "E rides elevator up to 2F, y=%.3f" % walker.get_feet_position().y)
	eq(walker.get_current_floor(), 1, "elevator up switches floor to 2F")
	ok(absf(walker.get_feet_position().x - pe0.x) < 0.01 and absf(walker.get_feet_position().z - pe0.z) < 0.01, "elevator keeps XZ position")
	# 乘梯会请求该井道的唯一轿厢移动到目标层（平滑升降）
	eq(inst.get_elevator_car_target_floor(Vector2i(51, 18)), 1, "riding elevator requests the single car to move to 2F")
	var el_car := inst.get_elevator_car(Vector2i(51, 18)) as Node3D
	ok(el_car != null, "elevator car node exists for right shaft")
	inst._update_elevator_cars(1.0)
	if el_car != null:
		ok(absf(el_car.position.y - 1.68) < 0.02, "elevator car arrives at 2F (y=%.2f)" % el_car.position.y)
	inst._input(_key_event(KEY_Q))
	eq(walker.get_current_floor(), 0, "Q rides elevator back down to 1F")
	eq(inst.get_elevator_car_target_floor(Vector2i(51, 18)), 0, "riding down requests the car back to 1F")
	inst._update_elevator_cars(1.0)
	if el_car != null:
		ok(absf(el_car.position.y) < 0.02, "elevator car returns to 1F (y=%.2f)" % el_car.position.y)
	# 连续上到 10F 并确认 10F 也能站
	for _i in 9:
		ok(walker.ride_elevator(1), "elevator up from %dF" % (walker.get_current_floor() + 1))
	eq(walker.get_current_floor(), 9, "elevator reaches 10F")
	ok(not walker.ride_elevator(1), "elevator cannot go above 10F")
	# 退出：G 返回进入前视角，并跳到小人所在楼层
	mall.set_floor_index(0)
	mall.set_view_mode("floor")
	inst.set_walk_mode(false)
	inst.set_walk_mode(true)
	walker.teleport_to_cell(Vector2i(54, 18), 0)
	walker.ride_elevator(1)
	walker.ride_elevator(1)
	inst._input(_key_event(KEY_G))
	ok(not inst.is_walk_mode(), "G exits walk mode")
	ok(not walker.is_active() and not walker.visible, "walker hidden after exit")
	ok(not walker.get_camera().current, "walk camera not current after exit")
	ok(walker.get_node("Model").visible, "character model restored visible after exit")
	ok(inst.get_belt_root().get_node("Floor_10").visible and (inst._mall.get_node("Map/Floors/Floor_10") as Node3D).visible, "exiting walk mode restores all floors visible")
	eq(mall.get_view_mode(), "floor", "exits back to floor view")
	eq(mall.get_floor_index(), 2, "exiting jumps overview to walker floor (3F)")
	# 工具栏按钮：进入 / 退出，以及选建造工具时自动退出小人模式
	ok(tb.press_action("walk_mode"), "toolbar walk_mode enters walk mode")
	ok(inst.is_walk_mode(), "toolbar button enters walk mode")
	ok(tb.press_action("walk_mode"), "toolbar walk_mode exits walk mode")
	ok(not inst.is_walk_mode(), "toolbar button exits walk mode")
	inst.set_walk_mode(true)
	ok(inst.is_walk_mode(), "re-enter walk mode")
	inst.select_tool("wall")
	ok(not inst.is_walk_mode(), "selecting a build tool exits walk mode")
	eq(inst.get_tool_id(), "wall", "build tool selected after leaving walk mode")
	eq(mall.get_view_mode(), "floor", "build tool returns to floor view")
	inst.free()
