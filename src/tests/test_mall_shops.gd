extends "res://src/tests/test_base.gd"
## 商场店铺 / NPC 步行街地板 / 楼梯间 / 电梯测试：
##   - 数据：machines.json 店铺定义（sells / capacity）、route_tiles.json 步行街 / 楼梯 / 电梯；
##   - 预制体：shop / npc_walkway / stairs / elevator；
##   - S1 放置规则：店铺必须面朝步行街、旋转重校验、楼梯/电梯需要相邻楼层；
##   - S7 店铺收货 / 容量回压 / 售卖 / 旋转保留 / 拆除销毁 / 存档；
##   - S2 传送带送入店铺与满仓回压；
##   - S8 步行街可行走、店铺可购买、楼梯相邻层连接、电梯多层快线、无货架仅店铺时布局校验通过；
##   - belt_preview 快捷键 7/8/9/L/T、别名、悬停、放置与拆除、预制体朝向。

const Protocol = preload("res://src/core/protocol.gd")
const SimWorld = preload("res://src/sim/world.gd")
const DataRegistry = preload("res://src/core/data_registry.gd")

const SHOP_PREFAB := "res://src/prefabs/retail/shop.tscn"
const NPC_FLOOR_PREFAB := "res://src/prefabs/retail/npc_walkway.tscn"
const STAIRS_PREFAB := "res://src/prefabs/retail/stairs.tscn"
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

# ---------------------------------------------------------------------------
# 数据 / 预制体
# ---------------------------------------------------------------------------

func test_shop_data_and_prefabs() -> void:
	var reg := DataRegistry.new()
	ok(reg.load_all("res://src/data"), "data load failed: " + str(reg.errors))
	var shops := ["bakery", "toast_shop", "cake_shop", "dessert_shop"]
	for sid in shops:
		var m: Dictionary = reg.get_machine(sid)
		eq(String(m.get("category", "")), "shop", "%s should be a shop" % sid)
		ok(int(m.get("cost", 0)) > 0, "%s has cost" % sid)
		ok(int(m.get("capacity", 0)) > 0, "%s has capacity" % sid)
		ok(m.get("sells", []) is Array and (m.get("sells", []) as Array).size() >= 1, "%s sells something" % sid)
	eq(reg.get_machine("bakery")["sells"], ["bread"], "bakery sells bread")
	eq(reg.get_machine("toast_shop")["sells"], ["bread"], "toast shop also sells bread (same product, different shop)")
	eq(reg.get_machine("cake_shop")["sells"], ["cake"], "cake shop sells cake")
	eq(reg.get_machine("dessert_shop")["sells"], ["bread", "cake"], "dessert shop sells both")
	ok(int(reg.get_machine("bakery")["capacity"]) > int(reg.get_machine("toast_shop")["capacity"]), "different capacity")
	ok(int(reg.get_route_tile("npc_floor")["cost"]) > 0, "npc_floor cost")
	ok(int(reg.get_route_tile("stairs")["cost"]) > 0, "stairs cost")
	ok(int(reg.get_route_tile("elevator")["cost"]) > 0, "elevator cost")

	for path in [SHOP_PREFAB, NPC_FLOOR_PREFAB, STAIRS_PREFAB, ELEVATOR_PREFAB]:
		var packed = load(String(path))
		ok(packed is PackedScene, "%s should load" % String(path))
		if packed is PackedScene:
			var inst = (packed as PackedScene).instantiate()
			ok(inst is Node3D, "%s root should be Node3D" % String(path))
			if inst is Node3D:
				inst.free()

	# 店铺预制体：本地 +X 是店门，-X 是后侧进货口；configure 切换商品陈列
	var sp = load(SHOP_PREFAB)
	if sp is PackedScene:
		var shop = (sp as PackedScene).instantiate() as Node3D
		ok(shop != null and shop.has_method("configure"), "shop prefab has configure")
		if shop != null:
			ok(shop.get_node_or_null("InputPort") is MeshInstance3D, "shop has InputPort")
			ok(shop.get_node_or_null("AccentCounter") is MeshInstance3D, "shop has AccentCounter")
			ok(shop.get_node_or_null("AccentAwning") is MeshInstance3D, "shop has AccentAwning")
			ok(shop.get_node_or_null("AccentSign") is MeshInstance3D, "shop has AccentSign")
			var ip := shop.get_node_or_null("InputPort") as Node3D
			var sign := shop.get_node_or_null("AccentSign") as Node3D
			ok(ip != null and ip.position.x < -0.3, "input port on the back (-X)")
			ok(sign != null and sign.position.x > 0.3, "storefront sign on the front (+X)")
			var bread := shop.get_node_or_null("Product_Bread") as Node3D
			var cake := shop.get_node_or_null("Product_Cake") as Node3D
			ok(bread != null and cake != null, "shop has product displays")
			shop.call("configure", "bakery")
			ok(bread != null and bread.visible, "bakery shows bread")
			ok(cake != null and not cake.visible, "bakery hides cake")
			shop.call("configure", "cake_shop")
			ok(bread != null and not bread.visible, "cake shop hides bread")
			ok(cake != null and cake.visible, "cake shop shows cake")
			shop.call("configure", "dessert_shop")
			ok(bread != null and bread.visible and cake != null and cake.visible, "dessert shop shows both")
			shop.free()

	var nf = load(NPC_FLOOR_PREFAB)
	if nf is PackedScene:
		var floor_inst = (nf as PackedScene).instantiate() as Node3D
		ok(floor_inst != null and floor_inst.get_node_or_null("Body") is MeshInstance3D, "npc walkway has Body")
		if floor_inst != null:
			floor_inst.free()
	var st = load(STAIRS_PREFAB)
	if st is PackedScene:
		var stairs = (st as PackedScene).instantiate() as Node3D
		ok(stairs != null and stairs.get_node_or_null("Step_0") is MeshInstance3D and stairs.get_node_or_null("Step_4") is MeshInstance3D, "stairs has steps")
		if stairs != null:
			stairs.free()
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
	# 步行街地板：无方向、不可旋转、按 route_tiles 计费
	ok(g.place(0, Vector2i(2, 2), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE), "npc floor places")
	eq(g.get_kind(0, Vector2i(2, 2)), Protocol.TILE_NPC_FLOOR)
	eq(g.get_dir(0, Vector2i(2, 2)), Protocol.DIR_NONE, "npc floor has no dir")
	not_ok(g.rotate(0, Vector2i(2, 2)), "npc floor not rotatable")
	eq(g.get_tile_cost(Protocol.TILE_NPC_FLOOR), 3, "npc floor cost from route_tiles")

	# 店铺没有朝步行街 → needs_walkway；未知店铺 → unknown_shop
	eq(String(g.can_place(0, Vector2i(2, 1), Protocol.TILE_SHOP, Protocol.DIR_NORTH, {"shop": "bakery"}).get("reason", "")), "needs_walkway", "shop without walkway rejected")
	eq(String(g.can_place(0, Vector2i(2, 1), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "nope"}).get("reason", "")), "unknown_shop", "unknown shop rejected")
	eq(String(g.can_place(0, Vector2i(2, 1), Protocol.TILE_SHOP, Protocol.DIR_EAST, {"shop": "bakery"}).get("reason", "")), "needs_walkway", "walkway must be in front, not beside/behind")
	ok(bool(g.can_place(0, Vector2i(2, 1), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "bakery"}).get("ok", false)), "shop facing walkway can place")
	ok(g.place(0, Vector2i(2, 1), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "bakery"}), "shop places")
	eq(g.get_kind(0, Vector2i(2, 1)), Protocol.TILE_SHOP)
	eq(g.get_dir(0, Vector2i(2, 1)), Protocol.DIR_SOUTH)
	eq(g.get_shop_id(0, Vector2i(2, 1)), "bakery", "shop id from meta")
	eq(g.get_shop_id(0, Vector2i(2, 2)), "", "non-shop returns empty shop id")
	eq(g.get_tile_cost(Protocol.TILE_SHOP, {"shop": "bakery"}), 120, "shop cost from machines.json")
	# 旋转：新朝向前方不是步行街 → 拒绝；补上步行街后可以转
	not_ok(g.rotate(0, Vector2i(2, 1)), "rotating shop away from the street is rejected")
	eq(g.get_dir(0, Vector2i(2, 1)), Protocol.DIR_SOUTH, "direction unchanged after rejected rotate")
	ok(g.place(0, Vector2i(1, 1), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE), "walkway west of shop")
	ok(g.rotate(0, Vector2i(2, 1)), "shop can rotate to face another walkway")
	eq(g.get_dir(0, Vector2i(2, 1)), Protocol.DIR_WEST, "shop rotated to west")
	eq(g.get_meta(0, Vector2i(2, 1)).get("shop", ""), "bakery", "rotate preserves shop meta")

	# 楼梯间 / 电梯：单层（没有相邻楼层）拒绝；加层后可放；不可旋转
	eq(String(g.can_place(0, Vector2i(5, 5), Protocol.TILE_STAIRS, Protocol.DIR_NONE).get("reason", "")), "no_adjacent_floor", "stairs need another floor")
	eq(String(g.can_place(0, Vector2i(5, 5), Protocol.TILE_ELEVATOR, Protocol.DIR_NONE).get("reason", "")), "no_adjacent_floor", "elevator needs another floor")
	ok(g.add_floor(), "add second floor")
	ok(g.place(0, Vector2i(5, 5), Protocol.TILE_STAIRS, Protocol.DIR_NONE), "stairs place with floor above")
	ok(g.place(1, Vector2i(6, 5), Protocol.TILE_ELEVATOR, Protocol.DIR_NONE), "elevator place on floor 1")
	eq(g.get_dir(0, Vector2i(5, 5)), Protocol.DIR_NONE, "stairs no dir")
	eq(g.get_dir(1, Vector2i(6, 5)), Protocol.DIR_NONE, "elevator no dir")
	not_ok(g.rotate(0, Vector2i(5, 5)), "stairs not rotatable")
	not_ok(g.rotate(1, Vector2i(6, 5)), "elevator not rotatable")
	eq(g.get_tile_cost(Protocol.TILE_STAIRS), 80)
	eq(g.get_tile_cost(Protocol.TILE_ELEVATOR), 150)
	# 顶部楼层向下也可（有下层）
	ok(g.place(1, Vector2i(7, 5), Protocol.TILE_STAIRS, Protocol.DIR_NONE), "stairs on upper floor connect down")
	# 存档保留新格子与店铺 meta
	var snap: Dictionary = g.to_dict()
	var w2 := _make_world()
	var g2 = _grid(w2)
	ok(g2.from_dict(snap), "grid from_dict accepts new tile kinds")
	eq(g2.get_kind(0, Vector2i(2, 1)), Protocol.TILE_SHOP)
	eq(g2.get_shop_id(0, Vector2i(2, 1)), "bakery")
	eq(g2.get_dir(0, Vector2i(2, 1)), Protocol.DIR_WEST)
	eq(g2.get_kind(1, Vector2i(6, 5)), Protocol.TILE_ELEVATOR)

# ---------------------------------------------------------------------------
# S7 店铺
# ---------------------------------------------------------------------------

func test_retail_shop_accept_capacity_sell_rotate_remove() -> void:
	var w := _make_world()
	var g = _grid(w)
	var s7 = _s7(w)
	var belt = _belt(w)
	# 面包店 (2,1) 朝南，门前步行街 (2,2)
	_place(w, 0, Vector2i(2, 2), Protocol.TILE_NPC_FLOOR)
	_place(w, 0, Vector2i(2, 1), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "bakery"})
	# 甜品屋 (5,1) 朝南，门前步行街 (5,2)
	_place(w, 0, Vector2i(5, 2), Protocol.TILE_NPC_FLOOR)
	_place(w, 0, Vector2i(5, 1), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "dessert_shop"})
	w.step()

	eq(s7.get_shop_id(0, Vector2i(2, 1)), "bakery")
	eq(s7.get_shop_capacity(0, Vector2i(2, 1)), 12, "bakery capacity from data")
	eq(s7.get_shop_total(0, Vector2i(2, 1)), 0)
	eq(s7.get_shop_stock(0, Vector2i(2, 1)), {})
	ok(s7.is_shop(0, Vector2i(2, 1)), "is_shop")
	not_ok(s7.is_shop(0, Vector2i(2, 2)), "walkway is not a shop")

	var b1: int = int(belt.create_item("bread", 0))
	ok(s7.try_accept_shop(0, Vector2i(2, 1), b1), "bakery accepts bread")
	eq(s7.get_shop_stock(0, Vector2i(2, 1)), {"bread": 1})
	eq(s7.get_shop_types(0, Vector2i(2, 1)), ["bread"])
	ok(s7.has_shop_stock(0, Vector2i(2, 1), "bread"))
	# 蛋糕店 / 面包店拒收不卖的品类，且不销毁物品
	var c1: int = int(belt.create_item("cake", 0))
	not_ok(s7.try_accept_shop(0, Vector2i(2, 1), c1), "bakery rejects cake")
	ok(belt.has_item(c1), "rejected cake stays in pool")
	# 非成品拒收
	var wheat: int = int(belt.create_item("wheat", 0))
	not_ok(s7.try_accept_shop(0, Vector2i(2, 1), wheat), "shop rejects raw goods")
	ok(belt.has_item(wheat), "rejected wheat stays in pool")
	# 甜品屋同时接受面包和蛋糕
	ok(s7.try_accept_shop(0, Vector2i(5, 1), c1), "dessert shop accepts cake")
	var b2: int = int(belt.create_item("bread", 0))
	ok(s7.try_accept_shop(0, Vector2i(5, 1), b2), "dessert shop accepts bread")
	eq(s7.get_shop_stock(0, Vector2i(5, 1)), {"bread": 1, "cake": 1}, "dessert shop mixed stock")
	eq(s7.get_shop_state(0, Vector2i(5, 1)).get("shop_id", ""), "dessert_shop")
	eq(s7.get_shop_state(0, Vector2i(5, 1)).get("sells", []), ["bread", "cake"])

	# 填满面包店容量 12（已有 1 个）
	for i in 11:
		var id_i: int = int(belt.create_item("bread", 0))
		ok(s7.try_accept_shop(0, Vector2i(2, 1), id_i), "accept bread #%d" % (i + 2))
	eq(s7.get_shop_total(0, Vector2i(2, 1)), 12, "bakery full")
	var extra: int = int(belt.create_item("bread", 0))
	not_ok(s7.try_accept_shop(0, Vector2i(2, 1), extra), "full shop rejects extra bread")
	ok(belt.has_item(extra), "rejected item stays in pool")

	# 售卖：扣库存、销毁物品、发 EVT_SALE_MADE（带 shop 字段）
	w.drain_events()
	var res: Dictionary = s7.try_sell_shop(0, Vector2i(2, 1), "bread")
	ok(bool(res.get("ok", false)), "shop sells bread: " + str(res))
	eq(int(res.get("price", -1)), 8, "sale price from economy/items")
	eq(s7.get_shop_total(0, Vector2i(2, 1)), 11, "stock decremented after sale")
	var evs: Array[Dictionary] = w.drain_events()
	var sales := _events_of(evs, Protocol.EVT_SALE_MADE)
	eq(sales.size(), 1, "sale event emitted")
	if sales.size() == 1:
		eq(String((sales[0]["payload"] as Dictionary).get("shop", "")), "bakery", "sale event carries shop id")
		eq(String((sales[0]["payload"] as Dictionary).get("item_type", "")), "bread")
	var no_cake: Dictionary = s7.try_sell_shop(0, Vector2i(2, 1), "cake")
	not_ok(bool(no_cake.get("ok", true)), "shop cannot sell goods it does not stock")

	# 旋转保留库存
	var before_stock: Dictionary = s7.get_shop_stock(0, Vector2i(2, 1))
	ok(g.place(0, Vector2i(1, 1), Protocol.TILE_NPC_FLOOR), "walkway west")
	ok(g.rotate(0, Vector2i(2, 1)), "rotate bakery to west")
	w.step()
	eq(s7.get_shop_stock(0, Vector2i(2, 1)), before_stock, "rotation keeps stock")
	eq(s7.get_shop_state(0, Vector2i(2, 1)).get("dir", -1), Protocol.DIR_WEST, "state reflects new dir")

	# 存档往返（JSON 化）
	var saved: Dictionary = s7.to_dict()
	ok((saved.get("shops", []) as Array).size() == 2, "two shops saved")
	var parsed = JSON.parse_string(JSON.stringify(saved))
	var w2 := _make_world()
	var s7b = _s7(w2)
	ok(s7b.from_dict(parsed), "retail from_dict accepts shops")
	eq(s7b.get_shop_stock(0, Vector2i(2, 1)), before_stock, "shop stock restored")
	eq(s7b.get_shop_id(0, Vector2i(5, 1)), "dessert_shop")
	eq(s7b.get_shop_stock(0, Vector2i(5, 1)), {"bread": 1, "cake": 1})
	# 存档拒绝非法店铺
	not_ok(s7b.from_dict({"shelves": [], "checkouts": [], "shops": [{"floor": 0, "x": 1, "y": 1, "dir": 1, "shop_id": "nope", "stock": {}}]}), "unknown shop id rejected in save")
	not_ok(s7b.from_dict({"shelves": [], "checkouts": [], "shops": [{"floor": 0, "x": 1, "y": 1, "dir": 1, "shop_id": "cake_shop", "stock": {"bread": [1]}}]}), "goods not sold by shop rejected in save")

	# 拆除店铺：销毁店内库存
	ok(g.remove(0, Vector2i(2, 1)), "remove bakery")
	w.step()
	eq(s7.get_shop_stock(0, Vector2i(2, 1)), {}, "removed shop has no stock")
	ok(not s7.is_shop(0, Vector2i(2, 1)), "removed shop no longer shop")

# ---------------------------------------------------------------------------
# S2 传送带送入店铺
# ---------------------------------------------------------------------------

func test_belt_delivers_into_shop_and_backpressure() -> void:
	var w := _make_world()
	var g = _grid(w)
	var belt = _belt(w)
	var s7 = _s7(w)
	# 面包店 (3,2) 朝东，门前步行街 (4,2)；后侧传送带 (2,2) 朝东送入
	_place(w, 0, Vector2i(4, 2), Protocol.TILE_NPC_FLOOR)
	_place(w, 0, Vector2i(3, 2), Protocol.TILE_SHOP, Protocol.DIR_EAST, {"shop": "bakery"})
	_place(w, 0, Vector2i(2, 2), Protocol.TILE_BELT, Protocol.DIR_EAST)
	w.step()
	var item: int = int(belt.create_item("bread", 0))
	ok(belt.try_accept(0, Vector2i(2, 2), item), "item enters belt")
	for _i in 20:
		w.step()
	eq(s7.get_shop_total(0, Vector2i(3, 2)), 1, "belt delivered bread into the shop")
	ok(s7.has_shop_stock(0, Vector2i(3, 2), "bread"))
	eq(belt.get_item(item).get("cell", Vector2i(-1, -1)), Vector2i(3, 2), "item position is the shop cell")
	# 传送带送入蛋糕 → 面包店不收 → 停在带上回压
	var cake_id: int = int(belt.create_item("cake", 0))
	ok(belt.try_accept(0, Vector2i(2, 2), cake_id), "cake enters belt")
	for _i in 25:
		w.step()
	eq(s7.get_shop_total(0, Vector2i(3, 2)), 1, "bakery did not take cake")
	ok(int(belt.get_cell_items(0, Vector2i(2, 2)).size()) >= 1, "cake backs up on the belt")

	# 甜品屋 (6,1) 朝南，门前步行街 (6,2)，后侧传送带 (6,0) 朝南送入
	_place(w, 0, Vector2i(6, 2), Protocol.TILE_NPC_FLOOR)
	_place(w, 0, Vector2i(6, 1), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "dessert_shop"})
	_place(w, 0, Vector2i(6, 0), Protocol.TILE_BELT, Protocol.DIR_SOUTH)
	w.step()
	var cap: int = int(s7.get_shop_capacity(0, Vector2i(6, 1)))
	for _i in cap:
		var fill_id: int = int(belt.create_item("bread", 0))
		ok(s7.try_accept_shop(0, Vector2i(6, 1), fill_id), "prefill dessert shop")
	eq(s7.get_shop_total(0, Vector2i(6, 1)), cap, "dessert shop prefilled")
	var extra_id: int = int(belt.create_item("bread", 0))
	ok(belt.try_accept(0, Vector2i(6, 0), extra_id), "extra bread enters belt")
	for _i in 25:
		w.step()
	eq(s7.get_shop_total(0, Vector2i(6, 1)), cap, "full shop stays at capacity")
	eq(belt.get_item(extra_id).get("cell", Vector2i(-1, -1)), Vector2i(6, 0), "extra bread waits on the belt (backpressure)")

# ---------------------------------------------------------------------------
# S8 顾客：步行街 / 店铺购买 / 楼梯 / 电梯
# ---------------------------------------------------------------------------

func test_customer_flow_npc_floor_shop_and_stairs() -> void:
	var w := _make_world()
	var g = _grid(w)
	var s8 = _s8(w)
	var s7 = _s7(w)
	var belt = _belt(w)
	ok(g.add_floor(), "add floor 1")
	# 0F：入口(0,2) - 步行街(1,2) - 楼梯(2,2) …… 楼梯(5,2) - 步行街(6,2)? 出口(6,2)
	_place(w, 0, Vector2i(0, 2), Protocol.TILE_ENTRANCE)
	_place(w, 0, Vector2i(1, 2), Protocol.TILE_NPC_FLOOR)
	_place(w, 0, Vector2i(2, 2), Protocol.TILE_STAIRS)
	_place(w, 0, Vector2i(5, 2), Protocol.TILE_STAIRS)
	_place(w, 0, Vector2i(6, 2), Protocol.TILE_EXIT)
	# 1F：楼梯(2,2) - 步行街(3,2) - 步行街(4,2) - 楼梯(5,2)；店铺 (3,1) 朝南（门前 (3,2)）
	_place(w, 1, Vector2i(2, 2), Protocol.TILE_STAIRS)
	_place(w, 1, Vector2i(3, 2), Protocol.TILE_NPC_FLOOR)
	_place(w, 1, Vector2i(4, 2), Protocol.TILE_NPC_FLOOR)
	_place(w, 1, Vector2i(5, 2), Protocol.TILE_STAIRS)
	_place(w, 1, Vector2i(3, 1), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "bakery"})
	w.step()
	for _i in 10:
		var id: int = int(belt.create_item("bread", 0))
		ok(s7.try_accept_shop(1, Vector2i(3, 1), id), "stock bakery")
	# 布局校验：没有货架、只有店铺也应通过
	var issues: Array[String] = s8.validate_layout()
	ok(issues.is_empty(), "shop-only layout should validate: " + str(issues))
	ok(s8.is_walkable(0, Vector2i(1, 2)), "npc floor is walkable")
	ok(s8.is_walkable(0, Vector2i(2, 2)), "stairs walkable")
	not_ok(s8.is_walkable(1, Vector2i(3, 1)), "shop itself is not walkable")
	# 动线必须经楼梯上 1F 经过店铺再下楼：入口到出口距离 = 8
	eq(s8.get_flow_distance(0, Vector2i(0, 2)), 8, "entrance distance via stairs, upstairs shop, stairs down")
	var up: Dictionary = s8.next_step(0, Vector2i(2, 2))
	eq(int(up.get("floor", -1)), 1, "stairs go up to floor 1")
	eq(up.get("cell", Vector2i.ZERO), Vector2i(2, 2), "stairs stay in the same coordinate")
	eq(int(up.get("vertical", 0)), 1, "stairs vertical +1")
	var down: Dictionary = s8.next_step(1, Vector2i(5, 2))
	eq(int(down.get("floor", -1)), 0, "stairs go down to floor 0")
	eq(int(down.get("vertical", 0)), -1)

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
	eq(max_floor, 1, "customers went upstairs via stairs")
	ok(bought_upstairs, "customer bought from the shop on floor 1")
	var sales := _events_of(evs, Protocol.EVT_SALE_MADE)
	ok(sales.size() >= 1, "sale made at the shop")
	if sales.size() >= 1:
		eq(String((sales[0]["payload"] as Dictionary).get("shop", "")), "bakery", "sale came from the shop")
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

	# 放置步行街地板 (41,20)
	inst.select_tool("npc_floor")
	ok(inst.place_at(Vector2i(41, 20)), "npc floor places on 2F")
	eq(int(grid.get_kind(1, Vector2i(41, 20))), Protocol.TILE_NPC_FLOOR)
	var nf_node := f2.get_node_or_null("NpcFloor_2_41_20") as Node3D
	ok(nf_node != null, "NpcFloor_2_41_20 spawned")
	if nf_node != null:
		eq(nf_node.scene_file_path, NPC_FLOOR_PREFAB, "uses npc_walkway prefab")

	# 店铺：默认朝东，前方 (42,19) 不是步行街 → 不能放；转到朝南（前方 (41,20) 是步行街）→ 可以放
	inst.select_tool("shop_bakery")
	not_ok(inst.place_at(Vector2i(41, 19)), "shop cannot face away from the walkway")
	inst._set_hover(Vector2i(41, 19))
	not_ok(inst.is_hover_valid(), "hover shows invalid when not facing walkway")
	inst.rotate_tool()  # east -> south
	eq(inst.get_tool_dir(), Protocol.DIR_SOUTH, "shop rotated to south")
	inst._set_hover(Vector2i(41, 19))
	ok(inst.is_hover_valid(), "hover shows valid when facing walkway")
	ok(inst.place_at(Vector2i(41, 19)), "shop places facing the walkway")
	eq(int(grid.get_kind(1, Vector2i(41, 19))), Protocol.TILE_SHOP)
	eq(int(grid.get_dir(1, Vector2i(41, 19))), Protocol.DIR_SOUTH)
	eq(grid.get_shop_id(1, Vector2i(41, 19)), "bakery")
	var shop_node := f2.get_node_or_null("Shop_2_41_19") as Node3D
	ok(shop_node != null, "Shop_2_41_19 spawned")
	if shop_node != null:
		eq(shop_node.scene_file_path, SHOP_PREFAB, "uses shop prefab")
		ok(absf(shop_node.rotation.y - (-PI * 0.5)) < 1e-4, "south-facing shop yaw -90°, got %.3f" % shop_node.rotation.y)
		ok(absf(shop_node.position.x - (41.0 - 40.0 + 0.5)) < 1e-4, "shop at cell centre x")
		ok(absf(shop_node.position.z - (19.0 - 24.0 + 0.5)) < 1e-4, "shop at cell centre z")
		var bread := shop_node.get_node_or_null("Product_Bread") as Node3D
		var cake := shop_node.get_node_or_null("Product_Cake") as Node3D
		ok(bread != null and bread.visible, "bakery shows bread")
		ok(cake != null and not cake.visible, "bakery hides cake")
	# 切换到蛋糕店，放到另一侧（朝北，前方 (41,22) 需步行街）
	# 蛋糕店：先放步行街 (41,22)，再旋转朝北放在 (41,23)（前方 (41,22)）
	inst.select_tool("npc_floor")
	ok(inst.place_at(Vector2i(41, 22)), "walkway at (41,22)")
	inst.select_tool("shop_cake")
	inst.rotate_tool()  # east -> south
	inst.rotate_tool()  # south -> west
	inst.rotate_tool()  # west -> north
	eq(inst.get_tool_dir(), Protocol.DIR_NORTH, "cake shop facing north")
	ok(inst.place_at(Vector2i(41, 23)), "cake shop places north of walkway")
	eq(grid.get_shop_id(1, Vector2i(41, 23)), "cake_shop")
	var cake_node := f2.get_node_or_null("Shop_2_41_23") as Node3D
	ok(cake_node != null, "Shop_2_41_23 spawned")
	if cake_node != null:
		ok(absf(cake_node.rotation.y - (PI * 0.5)) < 1e-4, "north-facing shop yaw +90°, got %.3f" % cake_node.rotation.y)
		var cake_p := cake_node.get_node_or_null("Product_Cake") as Node3D
		var bread_p := cake_node.get_node_or_null("Product_Bread") as Node3D
		ok(cake_p != null and cake_p.visible, "cake shop shows cake")
		ok(bread_p != null and not bread_p.visible, "cake shop hides bread")

	# 楼梯间 / 电梯：2F 有相邻楼层，可放
	inst.select_tool("stairs")
	ok(inst.place_at(Vector2i(43, 20)), "stairs place on 2F")
	eq(int(grid.get_kind(1, Vector2i(43, 20))), Protocol.TILE_STAIRS)
	var st_node := f2.get_node_or_null("Stairs_2_43_20") as Node3D
	ok(st_node != null and st_node.scene_file_path == STAIRS_PREFAB, "Stairs_2_43_20 uses stairs prefab")
	inst.select_tool("elevator")
	ok(inst.place_at(Vector2i(44, 20)), "elevator place on 2F")
	eq(int(grid.get_kind(1, Vector2i(44, 20))), Protocol.TILE_ELEVATOR)
	var el_node := f2.get_node_or_null("Elevator_2_44_20") as Node3D
	ok(el_node != null and el_node.scene_file_path == ELEVATOR_PREFAB, "Elevator_2_44_20 uses elevator prefab")
	# 店铺与步行街 / 楼梯 / 电梯数量 +6
	eq(inst.get_tile_count(), count0 + 6, "tile count +6 (2 walkway, 2 shops, stairs, elevator)")

	# 拆除：店铺、步行街、楼梯、电梯节点都移除
	inst.select_tool("demolish")
	ok(inst.demolish_at(Vector2i(41, 19), 1), "demolish bakery")
	ok(f2.get_node_or_null("Shop_2_41_19") == null, "shop node removed")
	ok(inst.demolish_at(Vector2i(41, 23), 1), "demolish cake shop")
	ok(inst.demolish_at(Vector2i(41, 20), 1), "demolish walkway 1")
	ok(f2.get_node_or_null("NpcFloor_2_41_20") == null, "npc floor node removed")
	ok(inst.demolish_at(Vector2i(41, 22), 1), "demolish walkway 2")
	ok(inst.demolish_at(Vector2i(43, 20), 1), "demolish stairs")
	ok(f2.get_node_or_null("Stairs_2_43_20") == null, "stairs node removed")
	ok(inst.demolish_at(Vector2i(44, 20), 1), "demolish elevator")
	ok(f2.get_node_or_null("Elevator_2_44_20") == null, "elevator node removed")
	eq(inst.get_tile_count(), count0, "tile count restored after cleanup")
	inst.free()
