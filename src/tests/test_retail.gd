extends "res://src/tests/test_base.gd"
## S7 Retail 测试：货架容量/收货/售卖/临期折扣、收银台与自动收银、存档往返。
## 只依赖真实 S1/S6/S9/S10 与测试桩（S2 ItemPool、S5 临期查询），隔离并行开发中的其他模块。

const Protocol = preload("res://src/core/protocol.gd")
const Ids = preload("res://src/core/ids.gd")
const SimWorld = preload("res://src/sim/world.gd")

# ------------------------------------------------------------
# 测试桩
# ------------------------------------------------------------

class StubPool:
	extends "res://src/sim/system_base.gd"
	## S2_belt 桩：ItemPool（create_item / get_item / destroy_item / item_count）。
	var _world = null
	var items: Dictionary = {}
	var _next: int = 1
	var destroy_calls: Array = []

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
		destroy_calls.append(id)
		if not items.has(id):
			return false
		items.erase(id)
		return true

	func item_count() -> int:
		return items.size()


class StubS5:
	extends "res://src/sim/system_base.gd"
	## S5_recycle 桩：可配置临期标记。
	var near_ids: Dictionary = {}

	func module_id() -> String:
		return "S5_recycle"

	func is_near_expiry(item_id: int) -> bool:
		return near_ids.has(item_id)


class StubNoop:
	extends "res://src/sim/system_base.gd"
	var _id: String = ""

	func _init(id: String) -> void:
		_id = id

	func module_id() -> String:
		return _id


# ------------------------------------------------------------
# 辅助
# ------------------------------------------------------------

const KEEP_SYSTEMS := ["S7_retail", "S1_grid", "S6_workforce", "S9_economy", "S10_day_cycle"]

func _isolate(w) -> void:
	for i in w.systems.size():
		var s = w.systems[i]
		if KEEP_SYSTEMS.has(s.module_id()):
			continue
		var stub := StubNoop.new(s.module_id())
		stub.setup(w)
		w.systems[i] = stub
		w._by_id[stub.module_id()] = stub

func _make_world() -> Dictionary:
	var w = SimWorld.new(1)
	ok(w.setup("res://src/data"), "world setup failed")
	_isolate(w)
	var pool := StubPool.new()
	w.add_system(pool)
	pool.setup(w)
	var s5 := StubS5.new()
	w.add_system(s5)
	s5.setup(w)
	return {
		"world": w,
		"s7": w.get_system("S7_retail"),
		"pool": pool,
		"s5": s5,
		"s1": w.get_system("S1_grid"),
		"s6": w.get_system("S6_workforce"),
		"s9": w.get_system("S9_economy"),
		"s10": w.get_system("S10_day_cycle"),
	}

func _place(w, kind: int, floor: int, cell: Vector2i, dir: int, meta: Dictionary = {}) -> void:
	w.events.emit(Protocol.EVT_TILE_PLACED, {"floor": floor, "cell": cell, "kind": kind, "dir": dir, "meta": meta})

func _set_cashiers(ctx: Dictionary, n: int) -> void:
	ctx["s6"].handle_command(Protocol.CMD_SET_STAFFING, {"cashiers": n})

## 切到白班并持续足够久（day_ticks 很大，night_ticks = 1）。
func _enter_day(ctx: Dictionary) -> void:
	ctx["s10"].configure(100000, 1)
	ctx["world"].step()
	eq(int(ctx["s10"].get_phase()), Protocol.PHASE_DAY, "phase should be DAY")

func _run(w, n: int) -> void:
	for i in n:
		w.step()

func _make_item(ctx: Dictionary, item_type: String, born_tick: int) -> int:
	return int(ctx["pool"].create_item(item_type, born_tick))

# ------------------------------------------------------------
# 测试
# ------------------------------------------------------------

func test_shelf_accepts_products_only() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s7 = ctx["s7"]
	var pool: StubPool = ctx["pool"]
	eq(s7.module_id(), "S7_retail")
	var cell := Vector2i(2, 2)
	_place(w, Protocol.TILE_SHELF, 0, cell, Protocol.DIR_EAST)
	w.step()
	eq(s7.get_shelf_capacity(), 16, "shelf capacity from machines.json")
	eq(s7.get_shelf_total(0, cell), 0)
	eq(s7.get_shelf_stock(0, cell), {})
	eq(s7.get_shelf_types(0, cell), [])

	# 成品：面包（锚点格）、蛋糕（第二格 (3,2)）
	var b1 := _make_item(ctx, "bread", 0)
	ok(s7.try_accept(0, cell, b1), "accept bread at anchor")
	eq(s7.get_shelf_stock(0, cell), {"bread": 1}, "stock after 1 bread")
	var c1 := _make_item(ctx, "cake", 0)
	ok(s7.try_accept(0, Vector2i(3, 2), c1), "accept cake via second cell")
	eq(s7.get_shelf_stock(0, cell), {"bread": 1, "cake": 1}, "mixed types on one shelf")
	eq(s7.get_shelf_stock(0, Vector2i(3, 2)), {"bread": 1, "cake": 1}, "query via second cell")
	eq(s7.get_shelf_total(0, cell), 2)
	eq(s7.get_shelf_types(0, cell), ["bread", "cake"])
	ok(s7.has_stock(0, cell, "bread"), "has bread")
	ok(s7.has_stock(0, Vector2i(3, 2), "cake"), "has cake via second cell")
	not_ok(s7.has_stock(0, cell, "flour"), "no flour")

	# 拒绝原料/中间品/回收物，且不销毁物品
	for t in ["wheat", "flour", "dough", "recyclable", "scrap"]:
		var id := _make_item(ctx, t, 0)
		not_ok(s7.try_accept(0, cell, id), "reject " + t)
		ok(pool.has_item(id), t + " item kept in pool after rejection")
	eq(s7.get_shelf_total(0, cell), 2, "rejected items do not occupy shelf")

	# 不存在的物品 id / 非货架格
	not_ok(s7.try_accept(0, cell, 424242), "reject unknown item id")
	var stray := _make_item(ctx, "bread", 0)
	not_ok(s7.try_accept(0, Vector2i(7, 7), stray), "reject non-shelf cell")
	not_ok(s7.try_accept(3, cell, stray), "reject non-existent floor")
	ok(pool.has_item(stray), "stray bread still in pool")

	# 填满到 16
	for i in 14:
		var id2 := _make_item(ctx, "bread", 0)
		ok(s7.try_accept(0, cell, id2), "accept bread #%d" % (i + 3))
	eq(s7.get_shelf_total(0, cell), 16, "total reaches 16")
	eq(s7.get_shelf_stock(0, cell), {"bread": 15, "cake": 1})
	var extra := _make_item(ctx, "bread", 0)
	not_ok(s7.try_accept(0, cell, extra), "17th rejected (full)")
	ok(pool.has_item(extra), "rejected bread kept in pool (backpressure)")
	eq(s7.get_shelf_total(0, cell), 16, "total stays 16")

	# 返回的副本不泄露出内部状态
	var stock_copy: Dictionary = s7.get_shelf_stock(0, cell)
	stock_copy["bread"] = 999
	eq(s7.get_shelf_stock(0, cell)["bread"], 15, "get_shelf_stock returns copy")

func test_layout_events_grid_rotate_remove() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s7 = ctx["s7"]
	var pool: StubPool = ctx["pool"]
	var grid = ctx["s1"]
	var anchor := Vector2i(2, 2)

	# 通过真实 S1 放置货架（锚点 (2,2) dir SOUTH → 第二格 (2,3)）
	ok(grid.place(0, anchor, Protocol.TILE_SHELF, Protocol.DIR_SOUTH), "grid.place shelf")
	w.step()
	ok(s7.try_accept(0, anchor, _make_item(ctx, "bread", 0)), "accept at anchor")
	ok(s7.try_accept(0, Vector2i(2, 3), _make_item(ctx, "cake", 0)), "accept at second cell via grid anchor")
	eq(s7.get_shelf_stock(0, anchor), {"bread": 1, "cake": 1})

	# 第二货架：放置事件被 drain 后再访问 → 惰性向 S1 登记
	var cell2 := Vector2i(5, 2)
	ok(grid.place(0, cell2, Protocol.TILE_SHELF, Protocol.DIR_EAST), "grid.place shelf 2")
	w.drain_events()
	var b2 := _make_item(ctx, "bread", 0)
	ok(s7.try_accept(0, cell2, b2), "lazy register from grid after events drained")
	eq(s7.get_shelf_total(0, cell2), 1)

	# 旋转货架 1：SOUTH(2) → WEST(3)，第二格变为 (1,2)，库存保留
	ok(grid.rotate(0, anchor), "rotate shelf")
	w.step()
	eq(s7.get_shelf_stock(0, anchor), {"bread": 1, "cake": 1}, "stock survives rotation")
	eq(s7.get_shelf_stock(0, Vector2i(1, 2)), {"bread": 1, "cake": 1}, "new second cell resolves")
	var b3 := _make_item(ctx, "bread", 0)
	ok(s7.try_accept(0, Vector2i(1, 2), b3), "accept at new second cell")
	var stray_at_old := _make_item(ctx, "bread", 0)
	not_ok(s7.try_accept(0, Vector2i(2, 3), stray_at_old), "old second cell no longer shelf")
	eq(s7.get_shelf_total(0, anchor), 3)

	# 通过第二格拆除货架 1：记录清除，架上物品从 ItemPool 销毁
	ok(grid.remove(0, Vector2i(1, 2)), "remove shelf via second cell")
	w.step()
	eq(s7.get_shelf_total(0, anchor), 0, "shelf record removed")
	eq(s7.get_shelf_stock(0, anchor), {})
	eq(s7.get_shelf_types(0, anchor), [])
	ok(pool.has_item(b2), "shelf 2 item untouched")
	ok(pool.has_item(stray_at_old), "rejected item stays in pool")
	eq(pool.item_count(), 2, "shelf 1 items destroyed on removal; shelf 2 + stray remain")

	# 拆除货架 2
	ok(grid.remove(0, cell2), "remove shelf 2")
	w.step()
	eq(s7.get_shelf_total(0, cell2), 0)
	eq(pool.item_count(), 1, "all shelf items destroyed")
	ok(pool.has_item(stray_at_old), "stray item still not destroyed")

	# drain 之后继续监听新事件：再放置货架 3 能被事件登记
	var cell3 := Vector2i(8, 4)
	ok(grid.place(0, cell3, Protocol.TILE_SHELF, Protocol.DIR_EAST), "place shelf 3")
	w.step()
	ok(s7.try_accept(0, cell3, _make_item(ctx, "bread", 0)), "event listening works after drain")

func test_try_sell_basic() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s7 = ctx["s7"]
	var pool: StubPool = ctx["pool"]
	var s9 = ctx["s9"]
	var cell := Vector2i(2, 2)
	_place(w, Protocol.TILE_SHELF, 0, cell, Protocol.DIR_EAST)
	w.step()
	for i in 3:
		ok(s7.try_accept(0, cell, _make_item(ctx, "bread", 0)), "accept bread %d" % i)
	eq(pool.item_count(), 3)
	var cash0: int = s9.get_cash()
	eq(cash0, 150)

	# 第 1 件：原价（bread 基础价 8）
	var r: Dictionary = s7.try_sell(0, cell, "bread")
	ok(bool(r.get("ok", false)), "sell 1 ok")
	eq(int(r.get("price", -1)), 8, "full price")
	eq(bool(r.get("discount", true)), false, "not discounted")
	eq(int(s9.get_cash()), cash0 + 8, "cash credited")
	eq(s7.get_shelf_stock(0, cell), {"bread": 2})
	eq(pool.item_count(), 2, "one item destroyed from pool")
	eq(int(s9.get_daily_ledger()["sold"]["bread"]), 1, "sold recorded")
	eq(int(s9.get_daily_ledger()["revenue"]), 8, "revenue recorded")
	eq(int(s9.get_daily_ledger()["sales_by_item"]["bread"]), 8, "sales amount recorded")
	eq(int(s9.get_daily_ledger()["discount_loss"]), 0, "no discount loss")

	# 第 2 件：通过第二格售卖
	var r2: Dictionary = s7.try_sell(0, Vector2i(3, 2), "bread")
	ok(bool(r2.get("ok", false)), "sell via second cell")
	eq(int(r2.get("price", -1)), 8)
	eq(s7.get_shelf_total(0, cell), 1)
	eq(pool.item_count(), 1)

	# 第 3 件：售罄
	var r3: Dictionary = s7.try_sell(0, cell, "bread")
	ok(bool(r3.get("ok", false)), "sell last bread")
	eq(s7.get_shelf_total(0, cell), 0)
	eq(s7.get_shelf_types(0, cell), [])
	eq(pool.item_count(), 0)
	eq(int(s9.get_cash()), cash0 + 24, "3 breads = 24")

	# 缺货
	var r4: Dictionary = s7.try_sell(0, cell, "bread")
	eq(r4.get("ok"), false, "out of stock fails")
	eq(r4.get("reason"), "out_of_stock")
	eq(int(s9.get_cash()), cash0 + 24, "no money on failed sale")
	not_ok(bool(s7.try_sell(0, cell, "cake").get("ok", false)), "unknown type out of stock")
	not_ok(bool(s7.try_sell(0, Vector2i(9, 9), "bread").get("ok", false)), "non-shelf cell fails")

	# 售卖事件
	var evs: Array[Dictionary] = w.drain_events()
	var sale_evs: Array = []
	for e in evs:
		if e["type"] == Protocol.EVT_SALE_MADE:
			sale_evs.append(e)
	eq(sale_evs.size(), 3, "one EVT_SALE_MADE per successful sale")
	eq(int(sale_evs[0]["payload"]["price"]), 8)
	eq(sale_evs[0]["payload"]["item_type"], "bread")
	eq(sale_evs[0]["payload"]["discount"], false)
	eq(sale_evs[0]["payload"]["cell"], cell)

func test_try_sell_near_expiry_discount() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s7 = ctx["s7"]
	var s5: StubS5 = ctx["s5"]
	var s9 = ctx["s9"]
	# 面包 shelf_life 24h → 12000 tick；临期阈值 6h → 3000 tick
	var cell := Vector2i(2, 2)
	_place(w, Protocol.TILE_SHELF, 0, cell, Protocol.DIR_EAST)
	w.step()
	var now: int = int(w.tick) - 1

	# 1) 本模块自行按 born_tick 计算临期：remaining = 12000 - 9001 = 2999 < 3000
	ok(s7.try_accept(0, cell, _make_item(ctx, "bread", now - 9001)), "accept near-expiry bread")
	var cash0: int = s9.get_cash()
	var r: Dictionary = s7.try_sell(0, cell, "bread")
	ok(bool(r.get("ok", false)))
	eq(int(r.get("price", -1)), 4, "near expiry bread 5 折: 8 → 4")
	eq(bool(r.get("discount", false)), true, "discount flag true")
	eq(int(s9.get_cash()), cash0 + 4, "cash credited discounted price")
	eq(int(s9.get_daily_ledger()["discount_loss"]), 4, "discount loss = 8 - 4")
	eq(int(s9.get_daily_ledger()["sales_by_item"]["bread"]), 4, "sales amount is discounted price")

	# 2) 新鲜品原价
	ok(s7.try_accept(0, cell, _make_item(ctx, "bread", now)), "accept fresh bread")
	var r2: Dictionary = s7.try_sell(0, cell, "bread")
	eq(int(r2.get("price", -1)), 8, "fresh bread full price")
	eq(bool(r2.get("discount", true)), false)
	eq(int(s9.get_daily_ledger()["discount_loss"]), 4, "discount loss unchanged")

	# 3) 边界：remaining == 3000 → 非临期
	ok(s7.try_accept(0, cell, _make_item(ctx, "bread", now - 9000)))
	var r3: Dictionary = s7.try_sell(0, cell, "bread")
	eq(int(r3.get("price", -1)), 8, "boundary remaining=3000 is not near expiry")
	eq(bool(r3.get("discount", true)), false)

	# 4) 已过期（remaining <= 0）不按临期折价
	ok(s7.try_accept(0, cell, _make_item(ctx, "bread", now - 12001)))
	var r4: Dictionary = s7.try_sell(0, cell, "bread")
	eq(int(r4.get("price", -1)), 8, "already expired not discounted")
	eq(bool(r4.get("discount", true)), false)

	# 5) 同品类优先卖出 born_tick 最早（临期）的一件
	var cell_b := Vector2i(5, 2)
	_place(w, Protocol.TILE_SHELF, 0, cell_b, Protocol.DIR_EAST)
	w.step()
	now = int(w.tick) - 1
	ok(s7.try_accept(0, cell_b, _make_item(ctx, "bread", now)), "fresh bread accepted first")
	ok(s7.try_accept(0, cell_b, _make_item(ctx, "bread", now - 9001)), "older bread accepted second")
	var rb1: Dictionary = s7.try_sell(0, cell_b, "bread")
	eq(int(rb1.get("price", -1)), 4, "oldest (near expiry) sold first")
	eq(bool(rb1.get("discount", false)), true, "discount for oldest")
	var rb2: Dictionary = s7.try_sell(0, cell_b, "bread")
	eq(int(rb2.get("price", -1)), 8, "fresh one remains full price")
	eq(bool(rb2.get("discount", true)), false)

	# 6) S5.is_near_expiry 标记（新鲜蛋糕）→ 5 折：22 → 11，损失 11
	var cell_c := Vector2i(8, 2)
	_place(w, Protocol.TILE_SHELF, 0, cell_c, Protocol.DIR_EAST)
	w.step()
	now = int(w.tick) - 1
	var cake_id := _make_item(ctx, "cake", now)
	ok(s7.try_accept(0, cell_c, cake_id))
	s5.near_ids[cake_id] = true
	var loss_before: int = int(s9.get_daily_ledger()["discount_loss"])
	var rc: Dictionary = s7.try_sell(0, cell_c, "cake")
	ok(bool(rc.get("ok", false)))
	eq(int(rc.get("price", -1)), 11, "cake 5 折: 22 → 11")
	eq(bool(rc.get("discount", false)), true, "discount by S5 flag")
	eq(int(s9.get_daily_ledger()["discount_loss"]), loss_before + 11, "cake discount loss 11")

	# 7) 调用方显式传入 near_expiry=true 强制折扣
	var cake2 := _make_item(ctx, "cake", now)
	ok(s7.try_accept(0, cell_c, cake2))
	var rf: Dictionary = s7.try_sell(0, cell_c, "cake", true)
	eq(int(rf.get("price", -1)), 11, "explicit near_expiry forces discount")
	eq(bool(rf.get("discount", false)), true)

func test_checkout_busy_and_service_3s() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s7 = ctx["s7"]
	_enter_day(ctx)
	_set_cashiers(ctx, 1)
	var cell := Vector2i(4, 4)
	_place(w, Protocol.TILE_CHECKOUT, 0, cell, Protocol.DIR_NORTH)
	w.step()
	var st0: Dictionary = s7.get_checkout_state(0, cell)
	eq(int(st0.get("duration", -1)), 30, "3.0s at 10 tick/s = 30 ticks")
	eq(bool(st0.get("busy", true)), false)

	ok(s7.request_checkout(0, cell), "first request accepted")
	not_ok(s7.request_checkout(0, cell), "busy → second request false")
	var st1: Dictionary = s7.get_checkout_state(0, cell)
	eq(bool(st1.get("busy", false)), true)
	eq(int(st1.get("progress", -1)), 0)

	_run(w, 29)
	not_ok(s7.request_checkout(0, cell), "still busy after 29 ticks (2.9s)")
	eq(int(s7.get_checkout_state(0, cell)["progress"]), 29)

	w.step()  # 第 30 tick：完成，下一 tick（S8 在本 tick 稍后）可接新单
	var st2: Dictionary = s7.get_checkout_state(0, cell)
	eq(bool(st2.get("busy", true)), false, "free after 30 ticks (3.0s)")
	eq(int(st2.get("served", 0)), 1, "one order served")
	eq(int(st2.get("progress", -1)), 0)
	ok(s7.request_checkout(0, cell), "new order accepted after completion")

	# 再接一单，同样 30 tick 完成
	_run(w, 30)
	eq(int(s7.get_checkout_state(0, cell)["served"]), 2, "second order served after 3.0s")

	# 非收银格
	not_ok(s7.request_checkout(0, Vector2i(9, 9)), "non-checkout cell false")

func test_checkout_night_no_service() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s7 = ctx["s7"]
	var s10 = ctx["s10"]
	_set_cashiers(ctx, 2)
	var a := Vector2i(4, 4)
	var b := Vector2i(6, 4)
	_place(w, Protocol.TILE_CHECKOUT, 0, a, Protocol.DIR_NORTH)
	_place(w, Protocol.TILE_CHECKOUT, 0, b, Protocol.DIR_NORTH)
	s10.configure(1, 1)
	w.step()  # tick0：NIGHT → DAY
	eq(int(s10.get_phase()), Protocol.PHASE_DAY, "day after first tick")
	ok(s7.request_checkout(0, a), "checkout works in DAY")
	w.step()  # tick1：DAY → NIGHT
	eq(int(s10.get_phase()), Protocol.PHASE_NIGHT, "night after day ends")
	not_ok(s7.request_checkout(0, b), "idle checkout refuses new order at NIGHT")

func test_auto_checkout_15_per_minute() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s7 = ctx["s7"]
	_enter_day(ctx)
	_set_cashiers(ctx, 0)
	var cell := Vector2i(6, 3)
	_place(w, Protocol.TILE_AUTO_CHECKOUT, 0, cell, Protocol.DIR_NORTH)
	w.step()
	var st: Dictionary = s7.get_checkout_state(0, cell)
	eq(int(st.get("duration", -1)), 40, "4.0s/order = 40 ticks")
	eq(bool(st.get("usable", false)), true, "auto checkout needs no cashier")

	ok(s7.request_checkout(0, cell), "auto accepts without cashiers")
	not_ok(s7.request_checkout(0, cell), "auto busy → false")
	_run(w, 39)
	not_ok(s7.request_checkout(0, cell), "still busy at 39 ticks (3.9s)")
	w.step()
	eq(int(s7.get_checkout_state(0, cell)["served"]), 1, "one order finished at 40 ticks (4.0s)")
	ok(s7.request_checkout(0, cell), "free after 4.0s")

	# 400 tick（40 s）内可接 400/40 = 10 单 → 15 单/分钟
	var accepted := 0
	for i in 400:
		w.step()
		if s7.request_checkout(0, cell):
			accepted += 1
	eq(accepted, 10, "400 ticks (40s) → 10 more orders = 15 orders/min")
	eq(int(s7.get_checkout_state(0, cell)["served"]), 11, "11 orders served in total")

func test_cashier_shortage_limits_checkouts() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s7 = ctx["s7"]
	var s9 = ctx["s9"]
	_enter_day(ctx)
	_set_cashiers(ctx, 0)
	var a := Vector2i(5, 5)  # 放置顺序在前，但排序在后（rank 1）
	var b := Vector2i(2, 2)  # rank 0
	var aut := Vector2i(8, 3)
	_place(w, Protocol.TILE_CHECKOUT, 0, a, Protocol.DIR_NORTH)
	_place(w, Protocol.TILE_CHECKOUT, 0, b, Protocol.DIR_NORTH)
	_place(w, Protocol.TILE_AUTO_CHECKOUT, 0, aut, Protocol.DIR_NORTH)
	w.step()

	# 0 店员：收银台全部不可用，自动收银机不受影响
	not_ok(s7.request_checkout(0, b), "no cashier → rank0 unusable")
	not_ok(s7.request_checkout(0, a), "no cashier → rank1 unusable")
	ok(s7.request_checkout(0, aut), "auto checkout works with 0 cashiers")
	eq(bool(s7.get_checkout_state(0, b)["usable"]), false)
	eq(bool(s7.get_checkout_state(0, aut)["usable"]), true)

	# 1 店员：只有排序第 0 的收银台可用
	_set_cashiers(ctx, 1)
	eq(bool(s7.get_checkout_state(0, b)["staffed"]), true, "rank0 staffed with 1 cashier")
	eq(bool(s7.get_checkout_state(0, a)["staffed"]), false, "rank1 not staffed with 1 cashier")
	not_ok(s7.request_checkout(0, a), "extra checkout beyond cashier_count refused")
	ok(s7.request_checkout(0, b), "rank0 accepts")

	# 2 店员：多余的台也可用（仍受单台服务中限制）
	_set_cashiers(ctx, 2)
	ok(s7.request_checkout(0, a), "rank1 usable with 2 cashiers")
	not_ok(s7.request_checkout(0, b), "busy checkout still refuses")
	eq(s7.get_checkout_state(0, b)["staffed"], true)

	# 店员降为 0：进行中的单继续完成，完成后不能接新单
	_set_cashiers(ctx, 0)
	eq(bool(s7.get_checkout_state(0, b)["staffed"]), false, "no longer staffed")
	eq(bool(s7.get_checkout_state(0, b)["busy"]), true, "in-progress order continues")
	_run(w, 30)
	eq(bool(s7.get_checkout_state(0, b)["busy"]), false, "order completed")
	eq(int(s7.get_checkout_state(0, b)["served"]), 1)
	eq(int(s7.get_checkout_state(0, a)["served"]), 1)
	not_ok(s7.request_checkout(0, b), "no cashier after completion → refused")
	not_ok(s7.request_checkout(0, a), "no cashier after completion → refused")

	# 本模块只做单点状态，不记录流失
	eq(s9.get_daily_ledger()["lost_sales"], {}, "retail does not record lost sales")

func test_to_dict_from_dict_roundtrip() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s7 = ctx["s7"]
	var s9 = ctx["s9"]
	_enter_day(ctx)
	_set_cashiers(ctx, 2)
	var shelf_cell := Vector2i(2, 2)
	var co_cell := Vector2i(6, 2)
	var auto_cell := Vector2i(8, 2)
	_place(w, Protocol.TILE_SHELF, 0, shelf_cell, Protocol.DIR_EAST)
	_place(w, Protocol.TILE_CHECKOUT, 0, co_cell, Protocol.DIR_NORTH)
	_place(w, Protocol.TILE_AUTO_CHECKOUT, 0, auto_cell, Protocol.DIR_NORTH)
	w.step()
	var now: int = int(w.tick) - 1
	ok(s7.try_accept(0, shelf_cell, _make_item(ctx, "bread", now)))
	ok(s7.try_accept(0, shelf_cell, _make_item(ctx, "bread", now - 9001)))
	ok(s7.try_accept(0, shelf_cell, _make_item(ctx, "cake", now)))
	ok(s7.request_checkout(0, co_cell), "start checkout")
	ok(s7.request_checkout(0, auto_cell), "start auto checkout")
	_run(w, 10)  # 两个设施各进行 10 tick

	var d: Dictionary = s7.to_dict()
	var shelves_saved: Array = d.get("shelves", [])
	eq(shelves_saved.size(), 1, "one shelf saved")
	eq((d.get("checkouts", []) as Array).size(), 2, "two checkouts saved")

	# 经 JSON 序列化往返（数字变为 float）
	var text := JSON.stringify(d)
	var parsed = JSON.parse_string(text)
	ok(parsed is Dictionary, "to_dict is JSON serializable")

	# 读档到新世界
	var ctx_b := _make_world()
	var w_b = ctx_b["world"]
	var s7_b = ctx_b["s7"]
	_enter_day(ctx_b)
	_set_cashiers(ctx_b, 2)
	ok(s7_b.from_dict(parsed), "from_dict accepts JSON-parsed state")
	eq(s7_b.to_dict(), d, "to_dict/from_dict roundtrip equal")
	eq(s7_b.get_shelf_stock(0, shelf_cell), {"bread": 2, "cake": 1}, "stock restored")
	eq(s7_b.get_shelf_stock(0, Vector2i(3, 2)), {"bread": 2, "cake": 1}, "second cell restored")
	eq(s7_b.get_shelf_total(0, shelf_cell), 3)
	eq(s7_b.get_shelf_types(0, shelf_cell), ["bread", "cake"])

	var st_co: Dictionary = s7_b.get_checkout_state(0, co_cell)
	eq(bool(st_co.get("busy", false)), true, "checkout busy restored")
	eq(int(st_co.get("progress", -1)), 10, "checkout progress restored")
	eq(int(st_co.get("duration", -1)), 30)
	var st_auto: Dictionary = s7_b.get_checkout_state(0, auto_cell)
	eq(bool(st_auto.get("busy", false)), true, "auto busy restored")
	eq(int(st_auto.get("progress", -1)), 10)
	eq(int(st_auto.get("duration", -1)), 40)
	not_ok(s7_b.request_checkout(0, co_cell), "restored busy checkout refuses")

	# 继续推进：收银台 20 tick 后完成，自动收银机还需 30 tick
	_run(w_b, 20)
	eq(bool(s7_b.get_checkout_state(0, co_cell)["busy"]), false, "checkout finished after remaining 20 ticks")
	eq(int(s7_b.get_checkout_state(0, co_cell)["served"]), 1)
	eq(bool(s7_b.get_checkout_state(0, auto_cell)["busy"]), true, "auto still busy at progress 30")
	eq(int(s7_b.get_checkout_state(0, auto_cell)["progress"]), 30)
	ok(s7_b.request_checkout(0, co_cell), "restored checkout accepts new order after completion")
	not_ok(s7_b.request_checkout(0, auto_cell), "restored auto still busy")
	_run(w_b, 10)
	eq(bool(s7_b.get_checkout_state(0, auto_cell)["busy"]), false, "auto finished after remaining 30 ticks")
	ok(s7_b.request_checkout(0, auto_cell), "restored auto accepts new order")

	# 读档后的货架仍可售卖（世界 B 的 ItemPool 为空，仅校验库存扣减与记账）
	var rb: Dictionary = s7_b.try_sell(0, shelf_cell, "cake")
	ok(bool(rb.get("ok", false)), "sell after restore")
	eq(s7_b.get_shelf_stock(0, shelf_cell), {"bread": 2})
	ok(s9 != null, "sanity")

func test_from_dict_rejects_invalid_atomically() -> void:
	var ctx := _make_world()
	var w = ctx["world"]
	var s7 = ctx["s7"]
	var cell := Vector2i(2, 2)
	_place(w, Protocol.TILE_SHELF, 0, cell, Protocol.DIR_EAST)
	w.step()
	ok(s7.try_accept(0, cell, _make_item(ctx, "bread", 0)))
	var before: Dictionary = s7.to_dict()

	var too_many: Array = []
	for i in 17:
		too_many.append(i + 1)
	var bad_cases: Array = [
		{},
		{"shelves": "nope", "checkouts": []},
		{"shelves": [], "checkouts": "nope"},
		{"shelves": [{"floor": 0, "x": 2, "y": 2, "dir": 9, "stock": {}}], "checkouts": []},
		{"shelves": [{"floor": 0, "x": 2, "y": 2, "dir": 1, "stock": {"bread": too_many}}], "checkouts": []},
		{"shelves": [{"floor": 0, "x": 2, "y": 2, "dir": 1, "stock": {"bread": "bad"}}], "checkouts": []},
		{"shelves": [
			{"floor": 0, "x": 2, "y": 2, "dir": 1, "stock": {}},
			{"floor": 0, "x": 2, "y": 2, "dir": 1, "stock": {}},
		], "checkouts": []},
		{"shelves": [], "checkouts": [{"floor": 0, "x": 5, "y": 5, "kind": 4, "busy": false, "progress": 0, "duration": 30}]},
		{"shelves": [], "checkouts": [{"floor": 0, "x": 5, "y": 5, "kind": 14, "busy": true, "progress": 30, "duration": 30}]},
		{"shelves": [], "checkouts": [{"floor": 0, "x": 5, "y": 5, "kind": 14, "busy": false, "progress": 5, "duration": 30}]},
		{"shelves": [], "checkouts": [{"floor": 0, "x": 5, "y": 5, "kind": 15, "busy": true, "progress": 1, "duration": 0}]},
	]
	for i in bad_cases.size():
		not_ok(s7.from_dict(bad_cases[i]), "invalid state #%d rejected" % i)
		eq(s7.to_dict(), before, "state unchanged after rejected #%d" % i)
	eq(s7.get_shelf_stock(0, cell), {"bread": 1}, "existing shelf intact")
