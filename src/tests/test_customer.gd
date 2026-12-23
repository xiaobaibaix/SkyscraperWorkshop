extends "res://src/tests/test_base.gd"
## S8 CustomerFlow 单元测试：
## 动线图/流场、直通道购买离场、no_route / out_of_stock、收银等待与超时、
## 多楼层扶梯、断路、夜班不生成、存档往返、缺失依赖防护。

const Protocol = preload("res://src/core/protocol.gd")
const SimWorld = preload("res://src/sim/world.gd")

# ---------------------------------------------------------------------------
# 测试桩
# ---------------------------------------------------------------------------

## S9 桩：按配置返回有效需求，记录 record_sale / record_lost_sale / spend。
class StubEconomy extends "res://src/sim/system_base.gd":
	var demands: Dictionary = {}
	var lost: Array = []
	var sales: Array = []
	var cash: int = 100000

	func module_id() -> String:
		return "S9_economy"

	func get_effective_demand(item_type: String) -> float:
		return float(demands.get(item_type, 0.0))

	func record_sale(item_type: String, amount: int, discount_loss: int = 0) -> void:
		sales.append({"item_type": item_type, "amount": amount, "discount_loss": discount_loss})
		cash += amount

	func record_lost_sale(reason: String, item_type: String) -> void:
		lost.append({"reason": reason, "item_type": item_type})

	func spend(amount: int, force: bool = false, _category: String = "") -> bool:
		if amount <= 0:
			return true
		if not force and cash < amount:
			return false
		cash -= amount
		return true

	func lost_count(reason: String, item_type: String = "") -> int:
		var n := 0
		for e in lost:
			if String(e["reason"]) == reason and (item_type == "" or String(e["item_type"]) == item_type):
				n += 1
		return n

	func sales_of(item_type: String) -> int:
		var n := 0
		for e in sales:
			if String(e["item_type"]) == item_type:
				n += 1
		return n

## S7 桩：货架库存 / try_sell（通过 S9.record_sale 记账）/ request_checkout 占用控制。
class StubRetail extends "res://src/sim/system_base.gd":
	var world_ref = null
	var stock: Dictionary = {}      # Vector2i anchor -> {item_type: count}
	var prices: Dictionary = {"bread": 8, "cake": 22}
	var sell_calls: Array = []
	var checkout_calls: Array = []  # [{floor, cell, tick}]
	var checkout_accepts: int = 0
	var checkout_blocked: bool = false
	var refuse_first: int = 0       # 前 N 次收银请求返回被占
	var checkout_busy_ticks: int = 0
	var _busy_until: int = -1

	func module_id() -> String:
		return "S7_retail"

	func setup(world) -> void:
		world_ref = world

	func _anchor(floor: int, cell: Vector2i) -> Vector2i:
		if world_ref != null:
			var g = world_ref.get_system("S1_grid")
			if g != null and g.has_method("get_anchor"):
				return g.get_anchor(floor, cell)
		return cell

	func add_shelf(anchor: Vector2i, item_type: String, count: int) -> void:
		if not stock.has(anchor):
			stock[anchor] = {}
		stock[anchor][item_type] = count

	func get_shelf_stock(floor: int, cell: Vector2i) -> Dictionary:
		var s: Dictionary = stock.get(_anchor(floor, cell), {})
		return s.duplicate()

	func get_shelf_total(floor: int, cell: Vector2i) -> int:
		var total := 0
		var s: Dictionary = stock.get(_anchor(floor, cell), {})
		for k in s.keys():
			total += int(s[k])
		return total

	func get_shelf_types(floor: int, cell: Vector2i) -> Array:
		var out: Array = []
		var s: Dictionary = stock.get(_anchor(floor, cell), {})
		for k in s.keys():
			if int(s[k]) > 0:
				out.append(String(k))
		return out

	func has_stock(floor: int, cell: Vector2i, item_type: String) -> bool:
		var s: Dictionary = stock.get(_anchor(floor, cell), {})
		return int(s.get(item_type, 0)) > 0

	func try_sell(floor: int, cell: Vector2i, item_type: String) -> Dictionary:
		var anchor := _anchor(floor, cell)
		sell_calls.append({"floor": floor, "cell": anchor, "item_type": item_type})
		if not stock.has(anchor):
			return {"ok": false, "reason": "no_shelf"}
		var s: Dictionary = stock[anchor]
		if int(s.get(item_type, 0)) <= 0:
			return {"ok": false, "reason": "out_of_stock"}
		s[item_type] = int(s[item_type]) - 1
		var price := int(prices.get(item_type, 0))
		if world_ref != null:
			var e = world_ref.get_system("S9_economy")
			if e != null and e.has_method("record_sale"):
				e.record_sale(item_type, price)
		return {"ok": true, "price": price, "discount": false}

	func request_checkout(floor: int, cell: Vector2i) -> bool:
		var tick := 0
		if world_ref != null:
			tick = int(world_ref.tick)
		checkout_calls.append({"floor": floor, "cell": cell, "tick": tick})
		if checkout_blocked:
			return false
		if checkout_calls.size() <= refuse_first:
			return false
		if checkout_busy_ticks > 0 and tick < _busy_until:
			return false
		_busy_until = tick + maxi(1, checkout_busy_ticks)
		checkout_accepts += 1
		return true

# ---------------------------------------------------------------------------
# 辅助
# ---------------------------------------------------------------------------

func _make_world(demands: Dictionary = {"bread": 4.0}) -> Array:
	var w = SimWorld.new(1)
	ok(w.setup("res://src/data"), "world setup failed")
	var eco := StubEconomy.new()
	eco.demands = demands.duplicate()
	w.add_system(eco)
	var s7 := StubRetail.new()
	w.add_system(s7)
	s7.setup(w)
	return [w, eco, s7]

func _grid(w):
	return w.get_system("S1_grid")

func _s8(w):
	return w.get_system("S8_customer")

func _place(w, floor: int, cell: Vector2i, kind: int, dir: int = Protocol.DIR_NONE, meta: Dictionary = {}) -> bool:
	var g = _grid(w)
	var placed: bool = g.place(floor, cell, kind, dir, meta)
	ok(placed, "place failed floor=%d cell=%s kind=%d" % [floor, str(cell), kind])
	return placed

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

func _set_night(w, day_ticks: int = 600, night_ticks: int = 600, day: int = 1) -> void:
	var s10 = w.get_system("S10_day_cycle")
	ok(s10.from_dict({
		"day": day,
		"phase": Protocol.PHASE_NIGHT,
		"phase_tick": 0,
		"day_ticks": day_ticks,
		"night_ticks": night_ticks,
		"tick_rate": 10,
	}), "set NIGHT failed")

func _events(evs: Array[Dictionary], type: StringName) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e in evs:
		if e["type"] == type:
			out.append(e["payload"])
	return out

## 标准直通道（0F）：入口(0,2) - 通道(1..3,2) - 收银(4,2) - 出口(5,2)；货架 (2,1)-(3,1) 紧邻通道。
func _build_corridor(w, with_checkout: bool = true, with_shelf: bool = true) -> void:
	_place(w, 0, Vector2i(0, 2), Protocol.TILE_ENTRANCE)
	_place(w, 0, Vector2i(1, 2), Protocol.TILE_WALKWAY)
	_place(w, 0, Vector2i(2, 2), Protocol.TILE_WALKWAY)
	_place(w, 0, Vector2i(3, 2), Protocol.TILE_WALKWAY)
	if with_checkout:
		_place(w, 0, Vector2i(4, 2), Protocol.TILE_CHECKOUT)
		_place(w, 0, Vector2i(5, 2), Protocol.TILE_EXIT)
	else:
		_place(w, 0, Vector2i(4, 2), Protocol.TILE_EXIT)
	if with_shelf:
		_place(w, 0, Vector2i(2, 1), Protocol.TILE_SHELF, Protocol.DIR_EAST)

func _issues_contain(issues: Array[String], needle: String) -> bool:
	for s in issues:
		if s.find(needle) >= 0:
			return true
	return false

# ---------------------------------------------------------------------------
# 动线图 / 流场 / validate_layout
# ---------------------------------------------------------------------------

func test_flow_field_and_layout_validation() -> void:
	var r := _make_world({"bread": 1.0})
	var w = r[0]
	var s8 = _s8(w)
	eq(s8.module_id(), "S8_customer")
	_build_corridor(w)

	ok(s8.validate_layout().is_empty(), "valid layout should have no issues")
	ok(s8.is_layout_valid(), "is_layout_valid")
	ok(s8.is_target_exit(), "flow targets exit")

	# 可走格规则
	ok(s8.is_walkable(0, Vector2i(0, 2)), "entrance walkable")
	ok(s8.is_walkable(0, Vector2i(4, 2)), "checkout walkable")
	ok(s8.is_walkable(0, Vector2i(5, 2)), "exit walkable")
	not_ok(s8.is_walkable(0, Vector2i(2, 1)), "shelf not walkable")
	not_ok(s8.is_walkable(0, Vector2i(9, 7)), "empty not walkable")
	not_ok(s8.is_walkable(1, Vector2i(0, 2)), "no floor 1")
	not_ok(s8.is_walkable(0, Vector2i(-1, 0)), "out of bounds")

	# BFS 距离与方向
	eq(s8.get_flow_distance(0, Vector2i(5, 2)), 0, "exit distance 0")
	eq(s8.get_flow_distance(0, Vector2i(4, 2)), 1, "checkout distance 1")
	eq(s8.get_flow_distance(0, Vector2i(0, 2)), 5, "entrance distance 5")
	eq(s8.get_flow_distance(0, Vector2i(2, 1)), -1, "shelf unreachable")
	eq(s8.next_dir(0, Vector2i(1, 2)), Protocol.DIR_EAST, "next_dir east")
	eq(s8.next_dir(0, Vector2i(0, 2)), Protocol.DIR_EAST, "next_dir from entrance east")
	eq(s8.next_dir(0, Vector2i(5, 2)), Protocol.DIR_NONE, "next_dir at exit none")
	eq(s8.next_dir(0, Vector2i(2, 1)), Protocol.DIR_NONE, "next_dir on shelf none")
	var st: Dictionary = s8.next_step(0, Vector2i(1, 2))
	eq(int(st.get("floor", -99)), 0, "next_step floor")
	eq(st.get("cell", Vector2i.ZERO), Vector2i(2, 2), "next_step cell")
	eq(int(st.get("dir", -99)), Protocol.DIR_EAST, "next_step dir")
	eq(int(st.get("vertical", -99)), 0, "next_step vertical")
	eq(s8.next_step(0, Vector2i(5, 2)), {}, "next_step at target empty")

	# 布局变化标脏 → 懒重算：拆掉 (3,2) 后入口不可达
	var g = _grid(w)
	ok(g.remove(0, Vector2i(3, 2)), "remove walkway")
	eq(s8.get_flow_distance(0, Vector2i(0, 2)), -1, "entrance unreachable after cut")
	eq(s8.next_dir(0, Vector2i(1, 2)), Protocol.DIR_NONE, "no dir after cut")
	var issues: Array[String] = s8.validate_layout()
	ok(not issues.is_empty(), "broken layout reports issues")
	ok(_issues_contain(issues, "entrance_disconnected_from_exit"), "reports disconnected")

	# 修复后自动恢复
	ok(g.place(0, Vector2i(3, 2), Protocol.TILE_WALKWAY), "restore walkway")
	eq(s8.get_flow_distance(0, Vector2i(0, 2)), 5, "distance restored")
	ok(s8.validate_layout().is_empty(), "valid again")

	# 缺失出口 / 缺失入口 / 缺失货架
	var r2 := _make_world({"bread": 1.0})
	var w2 = r2[0]
	var s8b = _s8(w2)
	var i_empty: Array[String] = s8b.validate_layout()
	ok(_issues_contain(i_empty, "missing_entrance"), "missing entrance")
	ok(_issues_contain(i_empty, "missing_exit"), "missing exit")
	ok(_issues_contain(i_empty, "missing_shelf"), "missing shelf")

	_place(w2, 0, Vector2i(0, 2), Protocol.TILE_ENTRANCE)
	_place(w2, 0, Vector2i(1, 2), Protocol.TILE_WALKWAY)
	_place(w2, 0, Vector2i(2, 2), Protocol.TILE_EXIT)
	var i_noshelf: Array[String] = s8b.validate_layout()
	ok(_issues_contain(i_noshelf, "missing_shelf"), "still missing shelf")
	ok(not _issues_contain(i_noshelf, "missing_exit"), "exit now present")
	# 货架放在远离通道处 → 动线未经过任何货架
	_place(w2, 0, Vector2i(8, 6), Protocol.TILE_SHELF, Protocol.DIR_EAST)
	var i_off: Array[String] = s8b.validate_layout()
	ok(_issues_contain(i_off, "no_shelf_on_route"), "shelf not on route")

# ---------------------------------------------------------------------------
# 直通道：生成 → 买货 → 收银 → 出口离场
# ---------------------------------------------------------------------------

func test_direct_corridor_buy_and_leave() -> void:
	var r := _make_world({"bread": 6.0})
	var w = r[0]
	var eco: StubEconomy = r[1]
	var s7: StubRetail = r[2]
	var s8 = _s8(w)
	_build_corridor(w)
	s7.add_shelf(Vector2i(2, 1), "bread", 50)
	_set_day(w, 600, 600)

	var evs: Array[Dictionary] = []
	var saw_moving := false
	var pos_fields_ok := true
	for t in 620:
		w.step()
		for e in w.drain_events():
			evs.append(e)
		if not saw_moving:
			for p in s8.get_customer_positions():
				if int(p.get("pos_milli", 0)) > 0 and int(p.get("pos_milli", 0)) < 1000:
					saw_moving = true
					for key in ["id", "floor", "cell", "x", "y", "pos", "pos_milli", "want_type", "state", "bought"]:
						if not p.has(key):
							pos_fields_ok = false

	var spawned := _events(evs, Protocol.EVT_CUSTOMER_SPAWNED)
	var left := _events(evs, Protocol.EVT_CUSTOMER_LEFT)
	ok(spawned.size() >= 4, "expected several customers spawned, got %d" % spawned.size())
	eq(left.size(), spawned.size(), "all spawned customers eventually left")
	for e in spawned:
		ok(e.has("id") and e.has("want_type"), "spawn payload keys")
		eq(String(e["want_type"]), "bread", "want_type")
	for e in left:
		ok(e.has("id") and e.has("bought") and e.has("reason"), "left payload keys")

	var bought_left := 0
	var total_bought := 0
	var night_left := 0
	for e in left:
		if bool(e["bought"]):
			total_bought += 1
		if bool(e["bought"]) and String(e["reason"]) == "bought":
			bought_left += 1
		elif String(e["reason"]) == "night":
			night_left += 1
	ok(bought_left >= 3, "most customers bought and left via exit, got %d" % bought_left)
	eq(bought_left + night_left, left.size(), "only bought/night reasons expected")

	# record_sale 被调用（经 S7.try_sell），每人限购 1 件
	eq(eco.sales.size(), total_bought, "one recorded sale per bought customer")
	eq(eco.sales_of("bread"), total_bought, "bread sales count")
	for s in eco.sales:
		eq(int(s["amount"]), 8, "sale amount = price")
	eq(s7.sell_calls.size(), total_bought, "one try_sell per bought customer (limit 1)")
	eq(eco.lost.size(), 0, "no lost sales in fully served corridor")

	# 经过收银格时 request_checkout 被调用
	ok(s7.checkout_calls.size() >= 1, "request_checkout called")
	ok(s7.checkout_accepts >= 1, "checkout accepted")
	for c in s7.checkout_calls:
		eq(int(c["floor"]), 0)
		eq(c["cell"], Vector2i(4, 2))

	ok(saw_moving, "customer position advanced between cells")
	ok(pos_fields_ok, "get_customer_positions entry has expected fields")
	eq(s8.get_customer_count(), 0, "no customers left after day")
	eq(s8.get_customer_positions().size(), 0, "positions empty at end")
	ok(s8.validate_layout().is_empty(), "layout valid")

# ---------------------------------------------------------------------------
# no_route：无货架在动线上
# ---------------------------------------------------------------------------

func test_no_route_when_no_shelf_on_path() -> void:
	var r := _make_world({"bread": 4.0})
	var w = r[0]
	var eco: StubEconomy = r[1]
	var s7: StubRetail = r[2]
	var s8 = _s8(w)
	# 通道无收银：(0,2)->(1,2)->(2,2)->(3,2)->(4,2) 出口
	_place(w, 0, Vector2i(0, 2), Protocol.TILE_ENTRANCE)
	for x in [1, 2, 3]:
		_place(w, 0, Vector2i(x, 2), Protocol.TILE_WALKWAY)
	_place(w, 0, Vector2i(4, 2), Protocol.TILE_EXIT)
	# 货架存在但远离动线（不紧邻任何可走格）
	_place(w, 0, Vector2i(0, 5), Protocol.TILE_SHELF, Protocol.DIR_EAST)
	s7.add_shelf(Vector2i(0, 5), "bread", 50)
	_set_day(w, 600, 600)

	var issues: Array[String] = s8.validate_layout()
	ok(_issues_contain(issues, "no_shelf_on_route"), "validate_layout reports shelf off route")

	var evs: Array[Dictionary] = []
	for t in 620:
		w.step()
		for e in w.drain_events():
			evs.append(e)
	var spawned := _events(evs, Protocol.EVT_CUSTOMER_SPAWNED)
	var left := _events(evs, Protocol.EVT_CUSTOMER_LEFT)
	ok(spawned.size() >= 3, "customers spawned on connected entrance/exit")
	eq(left.size(), spawned.size(), "all left")
	for e in left:
		eq(bool(e["bought"]), false, "nobody bought")
		eq(String(e["reason"]), "no_route", "reason no_route")
	eq(eco.lost_count("no_route", "bread"), left.size(), "record_lost_sale(no_route, bread)")
	eq(eco.lost_count("out_of_stock"), 0, "no out_of_stock")
	eq(eco.sales.size(), 0, "no sales")
	eq(s7.sell_calls.size(), 0, "try_sell never called for off-route shelf")

# ---------------------------------------------------------------------------
# out_of_stock：货架在动线上但无货
# ---------------------------------------------------------------------------

func test_out_of_stock_when_shelf_on_route_is_empty() -> void:
	# 情况 A：货架声明了 bread 但库存为 0
	var r := _make_world({"bread": 4.0})
	var w = r[0]
	var eco: StubEconomy = r[1]
	var s7: StubRetail = r[2]
	var s8 = _s8(w)
	_build_corridor(w, false)
	s7.add_shelf(Vector2i(2, 1), "bread", 0)
	_set_day(w, 600, 600)
	ok(s8.validate_layout().is_empty(), "layout valid (stock is not layout)")

	var evs: Array[Dictionary] = []
	for t in 620:
		w.step()
		for e in w.drain_events():
			evs.append(e)
	var spawned := _events(evs, Protocol.EVT_CUSTOMER_SPAWNED)
	var left := _events(evs, Protocol.EVT_CUSTOMER_LEFT)
	ok(spawned.size() >= 3, "customers spawned")
	eq(left.size(), spawned.size(), "all left")
	for e in left:
		eq(bool(e["bought"]), false, "nobody bought")
		eq(String(e["reason"]), "out_of_stock", "reason out_of_stock")
	eq(eco.lost_count("out_of_stock", "bread"), left.size(), "record_lost_sale(out_of_stock, bread)")
	eq(eco.lost_count("no_route"), 0, "no no_route")
	eq(eco.sales.size(), 0, "no sales")

	# 情况 B：完全空白货架（无任何类型信息）→ 仍按 out_of_stock
	var r2 := _make_world({"bread": 2.0})
	var w2 = r2[0]
	var eco2: StubEconomy = r2[1]
	_build_corridor(w2, false)
	_set_day(w2, 600, 600)
	var evs2: Array[Dictionary] = []
	for t in 620:
		w2.step()
		for e in w2.drain_events():
			evs2.append(e)
	var left2 := _events(evs2, Protocol.EVT_CUSTOMER_LEFT)
	ok(left2.size() >= 1, "customers left in empty-shelf world")
	for e in left2:
		eq(String(e["reason"]), "out_of_stock", "empty shelf counts as out_of_stock")
	ok(eco2.lost_count("out_of_stock", "bread") >= 1, "empty shelf recorded out_of_stock")

	# 情况 C：动线旁的货架只有蛋糕、顾客想买面包 → 不是该商品货架 → no_route
	var r3 := _make_world({"bread": 2.0})
	var w3 = r3[0]
	var eco3: StubEconomy = r3[1]
	var s73: StubRetail = r3[2]
	_build_corridor(w3, false)
	s73.add_shelf(Vector2i(2, 1), "cake", 10)
	_set_day(w3, 600, 600)
	var evs3: Array[Dictionary] = []
	for t in 620:
		w3.step()
		for e in w3.drain_events():
			evs3.append(e)
	var left3 := _events(evs3, Protocol.EVT_CUSTOMER_LEFT)
	ok(left3.size() >= 1, "customers left in other-product world")
	for e in left3:
		eq(String(e["reason"]), "no_route", "shelf with other product is not the wanted shelf")
	ok(eco3.lost_count("no_route", "bread") >= 1, "other-product shelf → no_route")

# ---------------------------------------------------------------------------
# 收银排队超时 → checkout_full
# ---------------------------------------------------------------------------

func test_checkout_queue_timeout_checkout_full() -> void:
	var r := _make_world({"bread": 2.0})
	var w = r[0]
	var eco: StubEconomy = r[1]
	var s7: StubRetail = r[2]
	var s8 = _s8(w)
	# 入口(0,2)-(1,2)-(2,2)-收银(3,2)-出口(4,2)；货架 (2,1)-(3,1)
	_place(w, 0, Vector2i(0, 2), Protocol.TILE_ENTRANCE)
	_place(w, 0, Vector2i(1, 2), Protocol.TILE_WALKWAY)
	_place(w, 0, Vector2i(2, 2), Protocol.TILE_WALKWAY)
	_place(w, 0, Vector2i(3, 2), Protocol.TILE_CHECKOUT)
	_place(w, 0, Vector2i(4, 2), Protocol.TILE_EXIT)
	_place(w, 0, Vector2i(2, 1), Protocol.TILE_SHELF, Protocol.DIR_EAST)
	s7.add_shelf(Vector2i(2, 1), "bread", 50)
	s7.checkout_blocked = true
	_set_day(w, 600, 600)

	var evs: Array[Dictionary] = []
	for t in 620:
		w.step()
		for e in w.drain_events():
			evs.append(e)
	var spawned := _events(evs, Protocol.EVT_CUSTOMER_SPAWNED)
	var left := _events(evs, Protocol.EVT_CUSTOMER_LEFT)
	ok(spawned.size() >= 1, "customers spawned")
	var timeouts: Array[Dictionary] = []
	for e in left:
		if String(e["reason"]) == "checkout_full":
			timeouts.append(e)
	ok(timeouts.size() >= 1, "at least one checkout_full timeout")
	for e in timeouts:
		eq(bool(e["bought"]), true, "timed-out customer had bought")
	eq(eco.lost_count("checkout_full", "bread"), timeouts.size(), "record_lost_sale(checkout_full, bread)")
	eq(eco.sales.size(), spawned.size(), "every spawned customer bought bread before checkout")

	# 第一个超时顾客：到达收银格当 tick 起共 81 次请求，跨 80 tick = 8.0s
	ok(s7.checkout_calls.size() >= 81, "retries every tick while waiting")
	var t0 := int(s7.checkout_calls[0]["tick"])
	if s7.checkout_calls.size() >= 81:
		for k in 81:
			eq(int(s7.checkout_calls[k]["tick"]), t0 + k, "checkout retry tick offset %d" % k)
	eq(s7.checkout_accepts, 0, "blocked checkout never accepts")
	eq(s8.get_customer_count(), 0, "all customers gone at end")

# ---------------------------------------------------------------------------
# 收银被占但 8 秒内空出 → 等待后成功结账离场
# ---------------------------------------------------------------------------

func test_checkout_wait_then_served() -> void:
	var r := _make_world({"bread": 2.0})
	var w = r[0]
	var eco: StubEconomy = r[1]
	var s7: StubRetail = r[2]
	var s8 = _s8(w)
	_place(w, 0, Vector2i(0, 2), Protocol.TILE_ENTRANCE)
	_place(w, 0, Vector2i(1, 2), Protocol.TILE_WALKWAY)
	_place(w, 0, Vector2i(2, 2), Protocol.TILE_WALKWAY)
	_place(w, 0, Vector2i(3, 2), Protocol.TILE_CHECKOUT)
	_place(w, 0, Vector2i(4, 2), Protocol.TILE_EXIT)
	_place(w, 0, Vector2i(2, 1), Protocol.TILE_SHELF, Protocol.DIR_EAST)
	s7.add_shelf(Vector2i(2, 1), "bread", 50)
	s7.refuse_first = 20  # 前 20 次请求被占（2.0s）
	_set_day(w, 600, 600)

	var evs: Array[Dictionary] = []
	for t in 620:
		w.step()
		for e in w.drain_events():
			evs.append(e)
	var left := _events(evs, Protocol.EVT_CUSTOMER_LEFT)
	ok(left.size() >= 1, "customer left")
	var first_bought := false
	for e in left:
		if bool(e["bought"]) and String(e["reason"]) == "bought":
			first_bought = true
	ok(first_bought, "waited customer eventually checked out and left via exit")
	eq(eco.lost_count("checkout_full"), 0, "no checkout_full timeout under 8s wait")
	eq(eco.sales_of("bread"), 1, "exactly one sale")
	ok(s7.checkout_accepts >= 1, "accepted after waiting")
	ok(s7.checkout_calls.size() >= 21, "20 refusals + 1 acceptance")
	var t0 := int(s7.checkout_calls[0]["tick"])
	for k in 21:
		eq(int(s7.checkout_calls[k]["tick"]), t0 + k, "wait retry tick offset %d" % k)
	eq(s8.get_customer_count(), 0, "no customers at end")

# ---------------------------------------------------------------------------
# 多楼层扶梯：上楼买货再下楼离开
# ---------------------------------------------------------------------------

func test_multifloor_escalator_up_buy_down_leave() -> void:
	var r := _make_world({"bread": 3.0})
	var w = r[0]
	var eco: StubEconomy = r[1]
	var s7: StubRetail = r[2]
	var s8 = _s8(w)
	var g = _grid(w)
	ok(g.add_floor(), "add floor 1")
	# 0F：入口(0,2)-(1,2)-扶梯(2,2) ... 扶梯(5,2 下层为通道)-出口(6,2)
	_place(w, 0, Vector2i(0, 2), Protocol.TILE_ENTRANCE)
	_place(w, 0, Vector2i(1, 2), Protocol.TILE_WALKWAY)
	_place(w, 0, Vector2i(2, 2), Protocol.TILE_ESCALATOR)
	_place(w, 0, Vector2i(5, 2), Protocol.TILE_WALKWAY)
	_place(w, 0, Vector2i(6, 2), Protocol.TILE_EXIT)
	# 1F：扶梯(2,2)-(3,2)-(4,2)-扶梯(5,2)；货架 (3,1)-(4,1)
	_place(w, 1, Vector2i(2, 2), Protocol.TILE_ESCALATOR)
	_place(w, 1, Vector2i(3, 2), Protocol.TILE_WALKWAY)
	_place(w, 1, Vector2i(4, 2), Protocol.TILE_WALKWAY)
	_place(w, 1, Vector2i(5, 2), Protocol.TILE_ESCALATOR)
	_place(w, 1, Vector2i(3, 1), Protocol.TILE_SHELF, Protocol.DIR_EAST)
	s7.add_shelf(Vector2i(3, 1), "bread", 50)
	_set_day(w, 600, 600)

	ok(s8.validate_layout().is_empty(), "two-floor layout valid")
	eq(s8.get_flow_distance(0, Vector2i(0, 2)), 8, "entrance dist via upstairs")
	eq(s8.get_flow_distance(1, Vector2i(3, 2)), 4, "upper floor walkway dist")
	var up: Dictionary = s8.next_step(0, Vector2i(2, 2))
	eq(int(up.get("floor", -1)), 1, "escalator up targets floor 1")
	eq(up.get("cell", Vector2i.ZERO), Vector2i(2, 2), "escalator up same coord")
	eq(int(up.get("vertical", 0)), 1, "vertical +1")
	eq(int(up.get("dir", 0)), Protocol.DIR_NONE, "vertical step has no 2D dir")
	eq(s8.next_dir(0, Vector2i(2, 2)), Protocol.DIR_EAST, "next_dir follows vertical chain to east")
	var down: Dictionary = s8.next_step(1, Vector2i(5, 2))
	eq(int(down.get("floor", -1)), 0, "escalator down targets floor 0")
	eq(int(down.get("vertical", 0)), -1, "vertical -1")
	eq(s8.next_dir(1, Vector2i(5, 2)), Protocol.DIR_EAST, "next_dir after descending goes east to exit")

	var evs: Array[Dictionary] = []
	var max_floor_seen := 0
	var floor1_bought_seen := false
	var floor1_unbought_seen := false
	for t in 620:
		w.step()
		for e in w.drain_events():
			evs.append(e)
		for p in s8.get_customer_positions():
			var pf := int(p["floor"])
			if pf > max_floor_seen:
				max_floor_seen = pf
			if pf == 1:
				if bool(p["bought"]):
					floor1_bought_seen = true
				else:
					floor1_unbought_seen = true

	eq(max_floor_seen, 1, "customers went upstairs")
	ok(floor1_unbought_seen, "customer was upstairs before buying")
	ok(floor1_bought_seen, "customer bought upstairs on floor 1")
	var spawned := _events(evs, Protocol.EVT_CUSTOMER_SPAWNED)
	var left := _events(evs, Protocol.EVT_CUSTOMER_LEFT)
	ok(spawned.size() >= 2, "customers spawned")
	var bought_left := 0
	var total_bought := 0
	for e in left:
		if bool(e["bought"]):
			total_bought += 1
		if bool(e["bought"]) and String(e["reason"]) == "bought":
			bought_left += 1
	ok(bought_left >= 2, "customers bought upstairs then descended and left, got %d" % bought_left)
	eq(eco.sales.size(), total_bought, "one sale per bought customer")
	eq(eco.lost.size(), 0, "no lost sales")
	eq(s7.sell_calls.size(), total_bought, "single try_sell per buyer")
	eq(s8.get_customer_count(), 0, "no customers at end")

# ---------------------------------------------------------------------------
# 断路：不生成 / 无出口立即离场 / 中途拆路不崩溃
# ---------------------------------------------------------------------------

func test_broken_passage_never_crashes() -> void:
	# A. 入口与出口断开 → 不生成顾客，validate_layout 报错
	var r := _make_world({"bread": 4.0})
	var w = r[0]
	var s8 = _s8(w)
	_place(w, 0, Vector2i(0, 2), Protocol.TILE_ENTRANCE)
	_place(w, 0, Vector2i(1, 2), Protocol.TILE_WALKWAY)
	_place(w, 0, Vector2i(5, 2), Protocol.TILE_EXIT)
	_place(w, 0, Vector2i(1, 1), Protocol.TILE_SHELF, Protocol.DIR_EAST)
	_set_day(w, 600, 600)
	var issues: Array[String] = s8.validate_layout()
	ok(_issues_contain(issues, "entrance_disconnected_from_exit"), "disconnected reported")
	var evs: Array[Dictionary] = []
	for t in 200:
		w.step()
		for e in w.drain_events():
			evs.append(e)
	eq(_events(evs, Protocol.EVT_CUSTOMER_SPAWNED).size(), 0, "no spawn when entrance cannot reach exit")
	eq(s8.get_customer_count(), 0, "no customers")

	# B. 只有入口没有出口 → 以入口为目标，顾客生成后立即离场（no_route），不崩溃
	var r2 := _make_world({"bread": 4.0})
	var w2 = r2[0]
	var eco2: StubEconomy = r2[1]
	var s82 = _s8(w2)
	_place(w2, 0, Vector2i(0, 2), Protocol.TILE_ENTRANCE)
	_place(w2, 0, Vector2i(1, 2), Protocol.TILE_WALKWAY)
	_place(w2, 0, Vector2i(1, 1), Protocol.TILE_SHELF, Protocol.DIR_EAST)
	_set_day(w2, 600, 600)
	not_ok(s82.is_target_exit(), "no exit → target is entrance")
	ok(_issues_contain(s82.validate_layout(), "missing_exit"), "missing exit reported")
	eq(s82.get_flow_distance(0, Vector2i(0, 2)), 0, "entrance is target")
	var evs2: Array[Dictionary] = []
	for t in 620:
		w2.step()
		for e in w2.drain_events():
			evs2.append(e)
	var spawned2 := _events(evs2, Protocol.EVT_CUSTOMER_SPAWNED)
	var left2 := _events(evs2, Protocol.EVT_CUSTOMER_LEFT)
	ok(spawned2.size() >= 2, "customers spawned and left immediately")
	eq(left2.size(), spawned2.size(), "each spawned leaves")
	for e in left2:
		eq(bool(e["bought"]), false)
		eq(String(e["reason"]), "no_route")
	eq(eco2.lost_count("no_route", "bread"), left2.size(), "lost no_route recorded")
	eq(s82.get_customer_count(), 0, "no customers remain")

	# C. 行进途中拆掉通道格 → 流场重算，顾客立即以 no_route 离场，不崩溃
	var r3 := _make_world({"bread": 12.0})
	var w3 = r3[0]
	var eco3: StubEconomy = r3[1]
	var s73: StubRetail = r3[2]
	var s83 = _s8(w3)
	_place(w3, 0, Vector2i(0, 2), Protocol.TILE_ENTRANCE)
	_place(w3, 0, Vector2i(1, 2), Protocol.TILE_WALKWAY)
	_place(w3, 0, Vector2i(2, 2), Protocol.TILE_WALKWAY)
	_place(w3, 0, Vector2i(3, 2), Protocol.TILE_WALKWAY)
	_place(w3, 0, Vector2i(4, 2), Protocol.TILE_EXIT)
	_place(w3, 0, Vector2i(2, 1), Protocol.TILE_SHELF, Protocol.DIR_EAST)
	s73.add_shelf(Vector2i(2, 1), "bread", 50)
	_set_day(w3, 600, 600)
	ok(s83.validate_layout().is_empty(), "valid before break")
	var evs3: Array[Dictionary] = []
	var active_before := 0
	for t in 200:
		w3.step()
		for e in w3.drain_events():
			evs3.append(e)
		if s83.get_customer_count() > 0:
			active_before = s83.get_customer_count()
			break
	ok(active_before >= 1, "at least one customer active before break")
	var g3 = _grid(w3)
	ok(g3.remove(0, Vector2i(1, 2)), "remove walkway under route")
	eq(s83.get_flow_distance(0, Vector2i(0, 2)), -1, "entrance disconnected after break")
	for t in 60:
		w3.step()
		for e in w3.drain_events():
			evs3.append(e)
	eq(s83.get_customer_count(), 0, "stranded customers left without crash")
	var left3 := _events(evs3, Protocol.EVT_CUSTOMER_LEFT)
	var stuck_left := 0
	for e in left3:
		if String(e["reason"]) == "no_route":
			stuck_left += 1
	ok(stuck_left >= 1, "stranded customer left with no_route")
	ok(eco3.lost_count("no_route", "bread") >= 1, "stranded lost sale recorded")
	not_ok(s83.validate_layout().is_empty(), "layout invalid after break")

# ---------------------------------------------------------------------------
# 夜班不生成；白班结束顾客离场
# ---------------------------------------------------------------------------

func test_night_no_spawn_and_day_end_eviction() -> void:
	var r := _make_world({"bread": 6.0})
	var w = r[0]
	var s7: StubRetail = r[2]
	var s8 = _s8(w)
	_build_corridor(w, false)
	s7.add_shelf(Vector2i(2, 1), "bread", 50)
	# 默认 NIGHT 阶段
	eq(w.get_system("S10_day_cycle").get_phase(), Protocol.PHASE_NIGHT)
	var evs: Array[Dictionary] = []
	for t in 120:
		w.step()
		for e in w.drain_events():
			evs.append(e)
	eq(_events(evs, Protocol.EVT_CUSTOMER_SPAWNED).size(), 0, "no spawn at night")
	eq(s8.get_customer_count(), 0, "no customers at night")

	# 夜班(20 tick)结束进入白班(300 tick)
	_set_night(w, 300, 20)
	for t in 20:
		w.step()
		for e in w.drain_events():
			evs.append(e)
	eq(_events(evs, Protocol.EVT_CUSTOMER_SPAWNED).size(), 0, "still no spawn during night ticks")
	eq(w.get_system("S10_day_cycle").get_phase(), Protocol.PHASE_DAY, "day phase started")
	for t in 220:
		w.step()
		for e in w.drain_events():
			evs.append(e)
		if s8.get_customer_count() > 0 and t > 40:
			break
	ok(_events(evs, Protocol.EVT_CUSTOMER_SPAWNED).size() >= 1, "customers spawn in DAY phase")
	ok(s8.get_customer_count() >= 1, "some customer active before forced night")
	var active: int = s8.get_customer_count()

	# 强制切入夜班 → 在场顾客立即离场（reason night），之后不再生成
	_set_night(w, 300, 300)
	w.step()
	for e in w.drain_events():
		evs.append(e)
	eq(s8.get_customer_count(), 0, "customers evicted at nightfall")
	var night_left := 0
	for e in _events(evs, Protocol.EVT_CUSTOMER_LEFT):
		if String(e["reason"]) == "night":
			night_left += 1
	ok(night_left >= active, "evicted customers emit left reason night")
	var spawned_at_night_evict := _events(evs, Protocol.EVT_CUSTOMER_SPAWNED).size()
	for t in 80:
		w.step()
		for e in w.drain_events():
			evs.append(e)
	eq(_events(evs, Protocol.EVT_CUSTOMER_SPAWNED).size(), spawned_at_night_evict, "no new spawn at night")
	eq(s8.get_customer_count(), 0, "no customers after night")

# ---------------------------------------------------------------------------
# 存档往返
# ---------------------------------------------------------------------------

func test_save_roundtrip() -> void:
	var r := _make_world({"bread": 48.0})
	var w = r[0]
	var s7: StubRetail = r[2]
	var s8 = _s8(w)
	# 长通道：入口(0,2) - 通道(1..9,2) - 出口(10,2)；货架 (5,1)-(6,1)
	_place(w, 0, Vector2i(0, 2), Protocol.TILE_ENTRANCE)
	for x in range(1, 10):
		_place(w, 0, Vector2i(x, 2), Protocol.TILE_WALKWAY)
	_place(w, 0, Vector2i(10, 2), Protocol.TILE_EXIT)
	_place(w, 0, Vector2i(5, 1), Protocol.TILE_SHELF, Protocol.DIR_EAST)
	s7.add_shelf(Vector2i(5, 1), "bread", 500)
	_set_day(w, 1200, 600)

	var found := false
	for t in 400:
		w.step()
		w.drain_events()
		if s8.get_customer_count() >= 2:
			found = true
			break
	ok(found, "two or more customers active mid-route")
	var snap: Dictionary = s8.to_dict()
	var world_snap: Dictionary = w.to_dict()
	ok((snap.get("customers", []) as Array).size() >= 2, "snapshot contains live customers")
	var snap_fields_ok := true
	for c in snap["customers"]:
		for key in ["id", "floor", "cell", "pos_milli", "want_type", "state", "bought", "wait_ticks"]:
			if not c.has(key):
				snap_fields_ok = false
	ok(snap_fields_ok, "snapshot customer has required fields")

	# 1) 内存字典往返一致
	var r2 := _make_world({"bread": 48.0})
	var w2 = r2[0]
	var s8b = _s8(w2)
	ok(s8b.from_dict(snap), "from_dict(in-memory)")
	eq(s8b.to_dict(), snap, "in-memory roundtrip equal")

	# 2) 经 JSON 序列化往返一致
	var json_text := JSON.stringify(snap)
	var parsed = JSON.parse_string(json_text)
	ok(parsed is Dictionary, "to_dict must be JSON serializable")
	var r3 := _make_world({"bread": 48.0})
	var w3 = r3[0]
	var s8c = _s8(w3)
	ok(s8c.from_dict(parsed), "from_dict(JSON parsed)")
	eq(JSON.stringify(s8c.to_dict()), json_text, "JSON roundtrip to_dict matches")
	eq(s8c.get_customers(), s8.get_customers(), "restored customer structures equal")

	# 3) 世界级存档往返：world.from_dict 正确恢复 S8 状态
	var w4 = SimWorld.new(7)
	ok(w4.setup("res://src/data"), "w4 setup")
	var mini_snap := {
		"version": 1,
		"world_seed": 7,
		"tick": int(w.tick),
		"systems": {"S8_customer": snap},
	}
	ok(w4.from_dict(mini_snap), "world from_dict")
	var s8d = _s8(w4)
	eq(s8d.to_dict(), snap, "world roundtrip restores S8 state")
	eq(s8d.get_customer_count(), s8.get_customer_count(), "world roundtrip customer count")

	# 4) 恢复后继续 step 不崩溃（w2 有相同布局但 S1 未放格，顾客会安全离场）
	_set_day(w2, 1200, 600)
	for t in 80:
		w2.step()
		w2.drain_events()
	eq(s8b.get_customer_count(), 0, "restored customers leave safely when flow unavailable")

	# 5) 非法 from_dict 失败且不改变现有状态
	var before: Dictionary = s8.to_dict()
	not_ok(s8.from_dict({"customers": "bad"}), "customers not array")
	not_ok(s8.from_dict({"foo": 1}), "missing customers")
	not_ok(s8.from_dict({"customers": [{"id": 1}]}), "customer missing fields")
	not_ok(s8.from_dict({"customers": [{"id": 1, "floor": 0, "cell": [0, 0], "pos_milli": 0, "want_type": "bread", "state": "bogus", "bought": false, "wait_ticks": 0}]}), "bad state")
	not_ok(s8.from_dict({"customers": [{"id": 1, "floor": 0, "cell": [0, 0], "pos_milli": 1500, "want_type": "bread", "state": "walk", "bought": false, "wait_ticks": 0}]}), "pos_milli out of range")
	not_ok(s8.from_dict({"customers": [{"id": 1, "floor": 0, "cell": "bad", "pos_milli": 0, "want_type": "bread", "state": "walk", "bought": false, "wait_ticks": 0}]}), "bad cell")
	var dup := {"id": 5, "floor": 0, "cell": [0, 0], "pos_milli": 0, "want_type": "bread", "state": "walk", "bought": false, "wait_ticks": 0}
	not_ok(s8.from_dict({"customers": [dup, dup.duplicate()]}), "duplicate id")
	eq(s8.to_dict(), before, "invalid from_dict must not mutate state")

# ---------------------------------------------------------------------------
# 缺失依赖（S7 无实现方法）安全
# ---------------------------------------------------------------------------

class BareRetail extends "res://src/sim/system_base.gd":
	func module_id() -> String:
		return "S7_retail"

func test_missing_s7_methods_is_safe() -> void:
	var w = SimWorld.new(1)
	ok(w.setup("res://src/data"), "setup")
	var eco := StubEconomy.new()
	eco.demands = {"bread": 4.0}
	w.add_system(eco)
	w.add_system(BareRetail.new())  # 覆盖 _by_id["S7_retail"]：没有任何货架/收银方法
	_build_corridor(w)
	_set_day(w, 600, 600)
	var s8 = _s8(w)
	var evs: Array[Dictionary] = []
	for t in 620:
		w.step()
		for e in w.drain_events():
			evs.append(e)
	var spawned := _events(evs, Protocol.EVT_CUSTOMER_SPAWNED)
	var left := _events(evs, Protocol.EVT_CUSTOMER_LEFT)
	ok(spawned.size() >= 3, "customers still spawn/leave without S7 implementation")
	eq(left.size(), spawned.size(), "all left safely")
	eq(s8.get_customer_count(), 0, "none stuck")
	for e in left:
		eq(bool(e["bought"]), false, "nobody bought")
		eq(String(e["reason"]), "no_route", "no_route without S7 sell API")
	eq(eco.sales.size(), 0, "no sales without S7")

# ---------------------------------------------------------------------------
# 真实模块联调：真实 S7 + 真实 S9 + 真实 S10，空货架在动线上 → out_of_stock 记入真实账本
# ---------------------------------------------------------------------------

func test_real_modules_integration_empty_shelf() -> void:
	var w = SimWorld.new(1)
	ok(w.setup("res://src/data"), "real world setup")
	_place(w, 0, Vector2i(0, 2), Protocol.TILE_ENTRANCE)
	for x in [1, 2, 3]:
		_place(w, 0, Vector2i(x, 2), Protocol.TILE_WALKWAY)
	_place(w, 0, Vector2i(4, 2), Protocol.TILE_EXIT)
	_place(w, 0, Vector2i(2, 1), Protocol.TILE_SHELF, Protocol.DIR_EAST)
	_set_day(w, 600, 600)
	var s8 = _s8(w)
	ok(s8.validate_layout().is_empty(), "real layout valid")
	var evs: Array[Dictionary] = []
	for t in 600:
		w.step()
		for e in w.drain_events():
			evs.append(e)
	# 第 600 tick 白班结束：S10 调 S9.finalize_day(1) → EVT_DAY_SETTLED
	var settled: Array[Dictionary] = []
	for e in evs:
		if e["type"] == Protocol.EVT_DAY_SETTLED:
			settled.append(e["payload"])
	ok(settled.size() >= 1, "day settled at end of DAY")
	var report: Dictionary = (settled[settled.size() - 1] as Dictionary).get("report", {})
	var lost_sales: Dictionary = report.get("lost_sales", {})
	var os_map: Dictionary = lost_sales.get("out_of_stock", {})
	ok(int(os_map.get("bread", 0)) >= 1, "real economy ledger records out_of_stock bread")
	var left := _events(evs, Protocol.EVT_CUSTOMER_LEFT)
	var left_by_item := {}
	# 事件不含 want_type，按 id 对应回 spawned 统计各商品流失数
	var spawned_want := {}
	for e in _events(evs, Protocol.EVT_CUSTOMER_SPAWNED):
		spawned_want[int(e["id"])] = String(e["want_type"])
	for e in left:
		if String(e["reason"]) == "out_of_stock":
			var wt := String(spawned_want.get(int(e["id"]), ""))
			left_by_item[wt] = int(left_by_item.get(wt, 0)) + 1
	eq(left_by_item.size(), os_map.size(), "same lost item types in events and ledger")
	for k in os_map.keys():
		eq(int(left_by_item.get(String(k), 0)), int(os_map[k]), "left events match ledger count for %s" % String(k))
	ok(_events(evs, Protocol.EVT_CUSTOMER_SPAWNED).size() >= 3, "real demand spawns customers")
	eq(s8.get_customer_count(), 0, "no customers after day end")
