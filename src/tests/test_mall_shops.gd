extends "res://src/tests/test_base.gd"
## 商场店铺 / NPC 步行街地板 / 楼梯间 / 电梯测试：
##   - 数据：machines.json 店铺定义（sells / capacity / footprint 不同面积与形状）、route_tiles.json；
##   - 预制体：shop（面包店 2×2）/ shop_toast（1×2）/ shop_cake（L 形）/ shop_dessert（3×2）/ npc_walkway /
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
const ELEVATOR_PREFAB := "res://src/prefabs/retail/elevator.tscn"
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
	eq(int(sizes["bakery"]), 4, "bakery 2x2 = 4 cells")
	eq(int(sizes["toast_shop"]), 2, "toast shop 1x2 = 2 cells")
	eq(int(sizes["cake_shop"]), 4, "cake shop L-shape = 4 cells")
	eq(int(sizes["dessert_shop"]), 6, "dessert shop 3x2 = 6 cells")
	# 形状不同：蛋糕店 footprint 不是完整矩形（2 宽 3 深缺两角）
	var cake_fp: Array = reg.get_machine("cake_shop")["footprint"]
	ok(cake_fp.size() == 4 and not cake_fp.has([1, 1]) and not cake_fp.has([1, 2]), "cake shop is L-shaped, not a rectangle")
	ok(int(reg.get_route_tile("npc_floor")["cost"]) > 0, "npc_floor cost")
	ok(int(reg.get_route_tile("stairs")["cost"]) > 0, "stairs cost")
	ok(int(reg.get_route_tile("elevator")["cost"]) > 0, "elevator cost")

	for path in [SHOP_PREFAB, SHOP_TOAST_PREFAB, SHOP_CAKE_PREFAB, SHOP_DESSERT_PREFAB, NPC_FLOOR_PREFAB, STAIRS_PREFAB, STAIRS_OPENING_PREFAB, ELEVATOR_PREFAB]:
		var packed = load(String(path))
		ok(packed is PackedScene, "%s should load" % String(path))
		if packed is PackedScene:
			var inst = (packed as PackedScene).instantiate()
			ok(inst is Node3D, "%s root should be Node3D" % String(path))
			if inst is Node3D:
				inst.free()

	# 面包店预制体（retail/shop.tscn）：2×2 四块地板，本地 +X 是店门，-X 是后侧进货口；configure 切换商品陈列
	var sp = load(SHOP_PREFAB)
	if sp is PackedScene:
		var shop = (sp as PackedScene).instantiate() as Node3D
		ok(shop != null and shop.has_method("configure"), "shop prefab has configure")
		if shop != null:
			eq(_prefix_nodes_visible(shop, "Base").size(), 4, "bakery prefab has 4 floor cells (2x2)")
			ok(shop.get_node_or_null("InputPort") is MeshInstance3D, "shop has InputPort")
			ok(shop.get_node_or_null("AccentCounter") is MeshInstance3D, "shop has AccentCounter")
			ok(shop.get_node_or_null("AccentAwning") is MeshInstance3D, "shop has AccentAwning")
			ok(shop.get_node_or_null("AccentSign") is MeshInstance3D, "shop has AccentSign")
			var ip := shop.get_node_or_null("InputPort") as Node3D
			var sign := shop.get_node_or_null("AccentSign") as Node3D
			ok(ip != null and ip.position.x < -0.3, "input port on the back (-X)")
			ok(sign != null and sign.position.x > 0.3, "storefront sign on the front (+X)")
			ok(_prefix_nodes_visible(shop, "Product_Bread").size() == 2, "bakery has bread displays on both front cells")
			ok(_prefix_nodes_visible(shop, "Product_Cake").size() == 2, "bakery prefab also carries cake display nodes (hidden by configure)")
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
	var shapes := [[SHOP_TOAST_PREFAB, 2], [SHOP_CAKE_PREFAB, 4], [SHOP_DESSERT_PREFAB, 6]]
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
	# 楼梯间 2×3：底板 1.94×2.94，九级台阶 + 顶部平台（台阶之间、最高台阶与平台之间都不能缺一段）
	var st = load(STAIRS_PREFAB)
	if st is PackedScene:
		var stairs = (st as PackedScene).instantiate() as Node3D
		ok(stairs != null, "stairs instantiate")
		if stairs != null:
			for i in 9:
				ok(stairs.get_node_or_null("Step_%d" % i) is MeshInstance3D, "stairs has Step_%d" % i)
			var base := stairs.get_node_or_null("Base") as MeshInstance3D
			ok(base != null and base.mesh is BoxMesh, "stairs has Base BoxMesh")
			if base != null and base.mesh is BoxMesh:
				var bm: BoxMesh = base.mesh
				ok(absf(bm.size.x - 1.94) < 0.02 and absf(bm.size.z - 2.94) < 0.02, "stairs base covers 2x3 cells, got %s" % str(bm.size))
			# 台阶连续：Step_i 的 z 后沿 == Step_{i+1} 的 z 前沿；最高台阶后沿 == 平台前沿
			for i in 8:
				var sa := stairs.get_node_or_null("Step_%d" % i) as MeshInstance3D
				var sb := stairs.get_node_or_null("Step_%d" % (i + 1)) as MeshInstance3D
				if sa != null and sb != null and sa.mesh is BoxMesh and sb.mesh is BoxMesh:
					var za: float = sa.position.z + (sa.mesh as BoxMesh).size.z * 0.5
					var zb: float = sb.position.z - (sb.mesh as BoxMesh).size.z * 0.5
					ok(absf(za - zb) < 0.01, "Step_%d meets Step_%d (%.3f vs %.3f)" % [i, i + 1, za, zb])
			var top_step := stairs.get_node_or_null("Step_8") as MeshInstance3D
			var landing := stairs.get_node_or_null("Landing") as MeshInstance3D
			if top_step != null and landing != null and top_step.mesh is BoxMesh and landing.mesh is BoxMesh:
				var zt: float = top_step.position.z + (top_step.mesh as BoxMesh).size.z * 0.5
				var zl: float = landing.position.z - (landing.mesh as BoxMesh).size.z * 0.5
				ok(absf(zt - zl) < 0.01, "top step meets landing with no gap (%.3f vs %.3f)" % [zt, zl])
				ok(landing.position.y + (landing.mesh as BoxMesh).size.y * 0.5 < 1.5, "stairs top stays below floor-view clip plane")
			stairs.free()
	# 楼梯间楼板开口：只保留四周细边框（不再用整块黑色 Hole 盖住洞口，洞口靠楼板挖洞材质透视到下一层）
	var so = load(STAIRS_OPENING_PREFAB)
	if so is PackedScene:
		var opening = (so as PackedScene).instantiate() as Node3D
		ok(opening != null, "stairs opening instantiate")
		if opening != null:
			ok(opening.get_node_or_null("Hole") == null, "stairs opening has no opaque Hole mesh covering the opening")
			for rn in ["Rim_W", "Rim_E", "Rim_N", "Rim_S"]:
				ok(opening.get_node_or_null(rn) is MeshInstance3D, "stairs opening has %s frame strip" % rn)
			opening.free()
	var el = load(ELEVATOR_PREFAB)
	if el is PackedScene:
		var elev = (el as PackedScene).instantiate() as Node3D
		ok(elev != null and elev.get_node_or_null("Body") is MeshInstance3D and elev.get_node_or_null("AccentLamp") is MeshInstance3D, "elevator has car and lamp")
		if elev != null:
			elev.free()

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

	# 面包店 2×2：没有临街步行街 → needs_walkway；未知店铺 → unknown_shop
	eq(String(g.can_place(0, Vector2i(3, 1), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "bakery"}).get("reason", "")), "needs_walkway", "shop without walkway rejected")
	eq(String(g.can_place(0, Vector2i(3, 1), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "nope"}).get("reason", "")), "unknown_shop", "unknown shop rejected")
	eq(String(g.can_place(0, Vector2i(3, 1), Protocol.TILE_SHOP, Protocol.DIR_EAST, {"shop": "bakery"}).get("reason", "")), "needs_walkway", "walkway must be in front, not beside/behind")
	# 朝南的 2×2 面包店锚点 (3,1)：占用 (3,1)(2,1)(3,0)(2,0)，临街格 (3,2)(2,2)
	ok(g.place(0, Vector2i(3, 2), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE), "walkway (3,2)")
	ok(g.place(0, Vector2i(2, 2), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE), "walkway (2,2)")
	ok(bool(g.can_place(0, Vector2i(3, 1), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "bakery"}).get("ok", false)), "shop facing walkway can place")
	ok(g.place(0, Vector2i(3, 1), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "bakery"}), "shop places")
	eq(g.get_kind(0, Vector2i(3, 1)), Protocol.TILE_SHOP)
	eq(g.get_kind(0, Vector2i(2, 0)), Protocol.TILE_SHOP, "footprint extends 2x2 behind the anchor")
	eq(g.get_kind(0, Vector2i(1, 1)), Protocol.TILE_EMPTY, "cell outside footprint stays empty")
	eq(g.get_dir(0, Vector2i(2, 0)), Protocol.DIR_SOUTH, "dir stored on every footprint cell")
	eq(g.get_anchor(0, Vector2i(2, 0)), Vector2i(3, 1), "non-anchor cell resolves to anchor")
	var bcells: Array[Vector2i] = g.get_cells(0, Vector2i(2, 0))
	eq(bcells.size(), 4, "bakery occupies 4 cells")
	ok(_cells_contain(bcells, Vector2i(3, 1)) and _cells_contain(bcells, Vector2i(2, 0)), "get_cells returns full 2x2 footprint")
	eq(g.get_shop_id(0, Vector2i(2, 0)), "bakery", "shop id from meta via non-anchor cell")
	eq(g.get_meta(0, Vector2i(2, 0)).get("shop", ""), "bakery", "meta readable from non-anchor cell")
	eq(g.get_tile_cost(Protocol.TILE_SHOP, {"shop": "bakery"}), 120, "shop cost from machines.json")
	# 旋转：2×2 绕锚点转到西侧，新临街格落在旧店铺格上（不是步行街）→ 拒绝
	not_ok(g.rotate(0, Vector2i(3, 1)), "rotating 2x2 shop whose new frontage is not walkway is rejected")
	eq(g.get_dir(0, Vector2i(3, 1)), Protocol.DIR_SOUTH, "direction unchanged after rejected rotate")

	# 蛋糕店 L 形（4 格）：锚点 (8,3) 朝南 → (8,3)(7,3)(8,2)(8,1)，(7,2) 是缺角
	ok(g.place(0, Vector2i(8, 4), Protocol.TILE_NPC_FLOOR), "walkway (8,4)")
	ok(g.place(0, Vector2i(7, 4), Protocol.TILE_NPC_FLOOR), "walkway (7,4)")
	ok(g.place(0, Vector2i(8, 3), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "cake_shop"}), "L-shaped cake shop places")
	eq(g.get_kind(0, Vector2i(8, 1)), Protocol.TILE_SHOP, "L tail cell (8,1) occupied")
	eq(g.get_kind(0, Vector2i(7, 2)), Protocol.TILE_EMPTY, "L notch (7,2) stays empty")
	eq(g.get_cells(0, Vector2i(8, 3)).size(), 4, "cake shop occupies 4 cells")

	# 甜品屋 3×2（6 格）：锚点 (12,3) 朝南 → x=10..12, y=2..3
	for x in [12, 11, 10]:
		ok(g.place(0, Vector2i(x, 4), Protocol.TILE_NPC_FLOOR), "walkway (%d,4)" % x)
	ok(g.place(0, Vector2i(12, 3), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "dessert_shop"}), "3x2 dessert shop places")
	eq(g.get_cells(0, Vector2i(10, 2)).size(), 6, "dessert shop occupies 6 cells")
	eq(g.get_anchor(0, Vector2i(10, 2)), Vector2i(12, 3), "dessert shop anchor resolves from far corner")

	# 吐司小铺 1×2：锚点 (14,6) 朝南 → (14,6)(14,5)，临街 (14,7)；旋转到朝西需要 (13,6) 为步行街
	ok(g.place(0, Vector2i(14, 7), Protocol.TILE_NPC_FLOOR), "walkway (14,7)")
	ok(g.place(0, Vector2i(14, 6), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "toast_shop"}), "toast shop places")
	ok(g.place(0, Vector2i(13, 6), Protocol.TILE_NPC_FLOOR), "walkway (13,6) for rotation")
	ok(g.rotate(0, Vector2i(14, 5)), "toast shop rotates to face west when west side is walkway")
	eq(g.get_dir(0, Vector2i(14, 6)), Protocol.DIR_WEST, "toast shop rotated to west")
	eq(g.get_kind(0, Vector2i(14, 5)), Protocol.TILE_EMPTY, "old second cell cleared after rotation")
	eq(g.get_kind(0, Vector2i(15, 6)), Protocol.TILE_SHOP, "new second cell (15,6) occupied after rotation")
	eq(g.get_meta(0, Vector2i(15, 6)).get("shop", ""), "toast_shop", "rotation preserves shop meta at anchor")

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

	# 电梯 1×1：不可旋转，有相邻楼层可放
	ok(g.place(1, Vector2i(12, 8), Protocol.TILE_ELEVATOR, Protocol.DIR_NONE), "elevator place on floor 1")
	eq(g.get_dir(1, Vector2i(12, 8)), Protocol.DIR_NONE, "elevator no dir")
	not_ok(g.rotate(1, Vector2i(12, 8)), "elevator not rotatable")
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
	eq(g2.get_kind(0, Vector2i(14, 6)), Protocol.TILE_SHOP)
	eq(g2.get_dir(0, Vector2i(14, 6)), Protocol.DIR_WEST)
	eq(g2.get_cells(0, Vector2i(10, 2)).size(), 6)
	ok(g2.is_stairwell_opening(1, Vector2i(10, 9)), "stairwell opening restored from save")
	ok(not g2.is_stairwell_opening(1, Vector2i(4, 6)), "removed opening stays cleared after save")
	eq(JSON.stringify(g2.to_dict()), JSON.stringify(snap), "save roundtrip equal")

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
	# 面包店 (3,4) 朝南 2×2；甜品屋 (10,4) 朝南 3×2；吐司小铺 (13,4) 朝南 1×2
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

	# 吐司小铺 1×2 旋转保留库存：朝南 → 朝西需要 (12,4) 是步行街
	_place(w, 0, Vector2i(12, 4), Protocol.TILE_NPC_FLOOR)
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
	var w := _make_world()
	var g = _grid(w)
	var s8 = _s8(w)
	ok(g.add_floor(), "add floor 1")
	ok(g.add_floor(), "add floor 2")
	# 0F：入口(0,2) - 步行街(1,2) - 电梯(2,2)
	_place(w, 0, Vector2i(0, 2), Protocol.TILE_ENTRANCE)
	_place(w, 0, Vector2i(1, 2), Protocol.TILE_NPC_FLOOR)
	_place(w, 0, Vector2i(2, 2), Protocol.TILE_ELEVATOR)
	# 1F：同坐标 (2,2) 留空（没有电梯也没有可走格）
	# 2F：电梯(2,2) - 步行街(3,2) - 出口(4,2)
	_place(w, 2, Vector2i(2, 2), Protocol.TILE_ELEVATOR)
	_place(w, 2, Vector2i(3, 2), Protocol.TILE_NPC_FLOOR)
	_place(w, 2, Vector2i(4, 2), Protocol.TILE_EXIT)
	ok(s8.is_walkable(0, Vector2i(2, 2)), "elevator walkable")
	ok(s8.is_walkable(2, Vector2i(2, 2)), "upper elevator walkable")
	# 电梯井快线：0F 电梯直达 2F 电梯（跳过空着的 1F），距离 = 2 + 1 + 2 = 5
	eq(s8.get_flow_distance(0, Vector2i(0, 2)), 5, "elevator connects floor 0 to floor 2 directly")
	var st: Dictionary = s8.next_step(0, Vector2i(2, 2))
	eq(int(st.get("floor", -1)), 2, "elevator express jumps to floor 2")
	eq(int(st.get("vertical", 0)), 1, "elevator going up has vertical +1")
	eq(st.get("cell", Vector2i.ZERO), Vector2i(2, 2), "elevator same coordinate")
	# 把出口改到 0F，验证电梯也能从 2F 直达 0F（向下的竖向边）
	ok(g.remove(2, Vector2i(4, 2)), "remove upper exit")
	_place(w, 0, Vector2i(3, 2), Protocol.TILE_NPC_FLOOR)
	_place(w, 0, Vector2i(4, 2), Protocol.TILE_EXIT)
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

	# 2F 步行街 (37,26)(38,26)；面包店 2×2 朝南锚点 (38,25) → 占用 (38,25)(37,25)(38,24)(37,24)
	inst.select_tool("npc_floor")
	ok(inst.place_at(Vector2i(37, 26)), "npc floor (37,26) places on 2F")
	ok(inst.place_at(Vector2i(38, 26)), "npc floor (38,26) places on 2F")
	var nf_node := f2.get_node_or_null("NpcFloor_2_38_26") as Node3D
	ok(nf_node != null and nf_node.scene_file_path == NPC_FLOOR_PREFAB, "NpcFloor_2_38_26 uses npc_walkway prefab")

	# 店铺：默认朝东时 footprint 会压到步行街 → 不能放；转到朝南（临街 (37,26)(38,26)）→ 可以放
	inst.select_tool("shop_bakery")
	inst._set_hover(Vector2i(38, 25))
	not_ok(inst.is_hover_valid(), "hover shows invalid for shop whose footprint/frontage doesn't fit")
	inst.rotate_tool()  # east -> south
	eq(inst.get_tool_dir(), Protocol.DIR_SOUTH, "shop rotated to south")
	inst._set_hover(Vector2i(38, 25))
	ok(inst.is_hover_valid(), "hover shows valid when all frontage cells face walkway")
	ok(inst.place_at(Vector2i(38, 25)), "2x2 bakery places facing the walkway")
	for c in [Vector2i(38, 25), Vector2i(37, 25), Vector2i(38, 24), Vector2i(37, 24)]:
		eq(int(grid.get_kind(1, c)), Protocol.TILE_SHOP, "bakery footprint cell %s recorded" % str(c))
	eq(grid.get_anchor(1, Vector2i(37, 24)), Vector2i(38, 25), "bakery non-anchor cell resolves to anchor")
	eq(grid.get_shop_id(1, Vector2i(37, 24)), "bakery", "bakery shop id via non-anchor cell")
	eq(grid.get_cells(1, Vector2i(38, 25)).size(), 4, "bakery occupies 4 cells")
	var shop_node := f2.get_node_or_null("Shop_2_38_25") as Node3D
	ok(shop_node != null, "Shop_2_38_25 spawned")
	if shop_node != null:
		eq(shop_node.scene_file_path, SHOP_PREFAB, "bakery uses shop prefab")
		ok(absf(shop_node.rotation.y - (-PI * 0.5)) < 1e-4, "south-facing shop yaw -90°, got %.3f" % shop_node.rotation.y)
		ok(absf(shop_node.position.x - (38.0 - 40.0 + 0.5)) < 1e-4, "shop at anchor cell centre x")
		ok(absf(shop_node.position.z - (25.0 - 24.0 + 0.5)) < 1e-4, "shop at anchor cell centre z")
		ok(_all_visible(shop_node, "Product_Bread"), "bakery shows bread")
		ok(_all_hidden(shop_node, "Product_Cake"), "bakery hides cake")

	# 蛋糕店 L 形朝北放在步行街南侧：锚点 (42,27) 朝北 → 占用 (42,27)(43,27)(42,28)(42,29)，临街 (42,26)(43,26)
	inst.select_tool("npc_floor")
	ok(inst.place_at(Vector2i(42, 26)), "npc floor (42,26)")
	ok(inst.place_at(Vector2i(43, 26)), "npc floor (43,26)")
	inst.select_tool("shop_cake")
	inst.rotate_tool()  # east -> south
	inst.rotate_tool()  # south -> west
	inst.rotate_tool()  # west -> north
	eq(inst.get_tool_dir(), Protocol.DIR_NORTH, "cake shop facing north")
	ok(inst.place_at(Vector2i(42, 27)), "L-shaped cake shop places north of walkway")
	eq(int(grid.get_kind(1, Vector2i(43, 27))), Protocol.TILE_SHOP, "cake front-right cell occupied")
	eq(int(grid.get_kind(1, Vector2i(42, 29))), Protocol.TILE_SHOP, "cake L tail cell occupied")
	eq(int(grid.get_kind(1, Vector2i(43, 28))), Protocol.TILE_EMPTY, "cake L notch stays empty")
	eq(grid.get_shop_id(1, Vector2i(42, 29)), "cake_shop", "cake shop id via tail cell")
	var cake_node := f2.get_node_or_null("Shop_2_42_27") as Node3D
	ok(cake_node != null, "Shop_2_42_27 spawned")
	if cake_node != null:
		eq(cake_node.scene_file_path, SHOP_CAKE_PREFAB, "cake shop uses shop_cake prefab")
		ok(absf(cake_node.rotation.y - (PI * 0.5)) < 1e-4, "north-facing shop yaw +90°, got %.3f" % cake_node.rotation.y)
		ok(_all_visible(cake_node, "Product_Cake"), "cake shop shows cake")
		ok(_all_hidden(cake_node, "Product_Bread"), "cake shop hides bread")

	# 2×3 楼梯间（锚点 (50,24) → 占 x=50..51, y=24..26）与上一层楼板开口
	inst.select_tool("stairs")
	inst._set_hover(Vector2i(50, 24))
	ok(inst.is_hover_valid(), "2x3 stairs hover is valid")
	ok(inst.place_at(Vector2i(50, 24)), "2x3 stairs place on 2F")
	var stair_cells: Array[Vector2i] = grid.get_cells(1, Vector2i(50, 24))
	eq(stair_cells.size(), 6, "stairs occupies 2x3 cells")
	eq(grid.get_anchor(1, Vector2i(51, 26)), Vector2i(50, 24), "stairs anchor from bottom-right cell")
	var st_node := f2.get_node_or_null("Stairs_2_50_24") as Node3D
	ok(st_node != null and st_node.scene_file_path == STAIRS_PREFAB, "Stairs_2_50_24 uses 2x3 stairs prefab")
	var opening_node := f3.get_node_or_null("StairsOpening_2_50_24") as Node3D
	ok(opening_node != null, "StairsOpening_2_50_24 spawned on Floor_3 (floor above)")
	if opening_node != null:
		eq(opening_node.scene_file_path, STAIRS_OPENING_PREFAB, "floor opening uses stairs_opening prefab")
		ok(absf(opening_node.position.x - (50.0 - 40.0 + 0.5)) < 1e-4, "opening at anchor cell centre x")
		ok(absf(opening_node.position.z - (24.0 - 24.0 + 0.5)) < 1e-4, "opening at anchor cell centre z")
	for c in stair_cells:
		ok(grid.is_stairwell_opening(2, c), "floor above %s floor removed" % str(c))

	# 电梯 1×1
	inst.select_tool("elevator")
	ok(inst.place_at(Vector2i(53, 26)), "elevator places on 2F")
	eq(int(grid.get_kind(1, Vector2i(53, 26))), Protocol.TILE_ELEVATOR)
	var el_node := f2.get_node_or_null("Elevator_2_53_26") as Node3D
	ok(el_node != null and el_node.scene_file_path == ELEVATOR_PREFAB, "Elevator_2_53_26 uses elevator prefab")
	# 店铺 2 + 步行街 4 + 楼梯间 1 + 电梯 1 = +8
	eq(inst.get_tile_count(), count0 + 8, "tile count +8 (4 walkways, 2 shops, stairs, elevator)")

	# 拆除：店铺（点非锚点格）、步行街、楼梯间（连上一层开口一起移除）、电梯
	inst.select_tool("demolish")
	ok(inst.demolish_at(Vector2i(37, 24), 1), "demolish bakery via non-anchor cell")
	for c in [Vector2i(38, 25), Vector2i(37, 25), Vector2i(38, 24), Vector2i(37, 24)]:
		eq(int(grid.get_kind(1, c)), Protocol.TILE_EMPTY, "bakery cell %s cleared" % str(c))
	ok(f2.get_node_or_null("Shop_2_38_25") == null, "bakery node removed")
	ok(inst.demolish_at(Vector2i(42, 29), 1), "demolish cake shop via tail cell")
	ok(f2.get_node_or_null("Shop_2_42_27") == null, "cake shop node removed")
	ok(inst.demolish_at(Vector2i(51, 26), 1), "demolish stairs via non-anchor cell")
	ok(f2.get_node_or_null("Stairs_2_50_24") == null, "stairs node removed")
	ok(f3.get_node_or_null("StairsOpening_2_50_24") == null, "floor opening node removed with stairs")
	for c in stair_cells:
		ok(not grid.is_stairwell_opening(2, c), "floor above %s restored after stairs removed" % str(c))
	ok(inst.demolish_at(Vector2i(53, 26), 1), "demolish elevator")
	ok(f2.get_node_or_null("Elevator_2_53_26") == null, "elevator node removed")
	for wc in [Vector2i(37, 26), Vector2i(38, 26), Vector2i(42, 26), Vector2i(43, 26)]:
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
			eq(int(hole_mat.get_shader_parameter("hole_count")), 1, "one hole rectangle on floor above")
			var hr_arr = hole_mat.get_shader_parameter("holes")
			ok(hr_arr is PackedVector4Array and (hr_arr as PackedVector4Array).size() == 1, "holes array has one rect")
			if hr_arr is PackedVector4Array and (hr_arr as PackedVector4Array).size() == 1:
				var rect: Vector4 = (hr_arr as PackedVector4Array)[0]
				ok(absf(rect.x - 20.0) < 1e-3 and absf(rect.y - 6.0) < 1e-3 and absf(rect.z - 23.0) < 1e-3 and absf(rect.w - 8.0) < 1e-3, "hole rect matches 3x2 footprint world bounds, got %s" % str(rect))
	# 重选工具复位为默认 2×3
	inst.select_tool("stairs")
	eq(inst.get_tool_dir(), Protocol.DIR_NORTH, "reselecting stairs resets dir 0")
	# 拆除并清理
	inst.select_tool("demolish")
	ok(inst.demolish_at(Vector2i(62, 31), 1), "demolish rotated stairs via far cell")
	ok(f2.get_node_or_null("Stairs_2_60_30") == null, "rotated stairs node removed")
	ok(f3.get_node_or_null("StairsOpening_2_60_30") == null, "rotated opening node removed")
	if fm73 != null:
		ok(not (fm73.material_override is ShaderMaterial), "floor above restores original material after stairs removed")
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

	# 拖拽拆除多格店铺：2F 步行街 (60,36)(61,36)，面包店 2×2 锚点 (61,35) 朝南 → 占 (61,35)(60,35)(61,34)(60,34)
	inst.select_tool("npc_floor")
	ok(inst.place_at(Vector2i(60, 36)), "walkway (60,36)")
	ok(inst.place_at(Vector2i(61, 36)), "walkway (61,36)")
	inst.select_tool("shop_bakery")
	inst.rotate_tool()  # east -> south
	ok(inst.place_at(Vector2i(61, 35)), "bakery places for demolish drag test")
	ok(f2.get_node_or_null("Shop_2_61_35") != null, "bakery node spawned")
	eq(inst.get_tile_count(), count0 + 3, "2 walkway + 1 shop")
	inst.select_tool("demolish")
	ok(inst._begin_demolish_cell(Vector2i(59, 35)), "demolish drag starts left of shop")
	inst._demolish_to_cell(Vector2i(62, 35))
	ok(f2.get_node_or_null("Shop_2_61_35") == null, "multi-cell shop removed by drag")
	for c in [Vector2i(61, 35), Vector2i(60, 35), Vector2i(61, 34), Vector2i(60, 34)]:
		eq(int(grid.get_kind(1, c)), Protocol.TILE_EMPTY, "shop footprint cell %s cleared" % str(c))
	inst._end_demolish()
	inst.select_tool("demolish")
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
