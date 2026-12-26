extends "res://src/sim/system_base.gd"
## S7 Retail — 货架库存/容量、收货、收银台与自动收银。
##
## 货架（TILE_SHELF，1×2，沿用 S1 锚点格约定：事件中的 cell 为锚点，第二格 = anchor + DIR_VECTORS[dir]）：
##   - 总容量来自 machines.json 的 shelf.capacity（默认 16），可混放多个品类；
##   - try_accept 只接收 items.json 中 kind == "product" 的成品；满则返回 false（回压）；
##     物品保留在 S2 ItemPool 中（货架按类型保存 item_id 列表，便于临期判断与售出时销毁）；
##   - 查询接受锚点格或第二格，内部统一归一到锚点格。
## 售卖（由 S8 调用）：
##   - try_sell 优先卖出同品类中 born_tick 最早的一件，销毁 ItemPool 物品并扣库存；
##   - 临期（S5.is_near_expiry 或按 born_tick + shelf_life_h 计算）按 5 折结算，并向
##     Economy.record_sale(item_type, price, discount_loss) 记账（含临期折价损失）。
## 收银（TILE_CHECKOUT 收银台 / TILE_AUTO_CHECKOUT 自动收银机）：
##   - 仅白班（S10 phase == PHASE_DAY）提供收银服务；
##   - 收银台 3.0s/单、需要 1 名店员岗位；自动收银机 4.0s/单（15 单/分钟）、不占人；
##   - 收银台可用数受 S6.get_cashier_count() 限制：按 (floor, x, y) 排序后前 N 台可用，
##     其余收银台 request_checkout 返回 false（由 S8 处理排队/流失）；
##   - 每 tick 推进服务计时，完成后同一 tick 稍后（S8 的 step 在 S7 之后）即可接新单。
## 商场店铺（TILE_SHOP，1×1，machines.json 中 category == "shop"）：
##   - 定义字段：sells（可收购/售卖的商品类型列表，如 ["bread"] 或 ["bread", "cake"]）、capacity（库存上限）；
##   - 传送带送入（S2 调用 try_accept_shop）：只接收该店 sells 中且 kind == "product" 的成品，总库存 < capacity；
##     满仓或品类不符返回 false（S2 回压，物品留在传送带上）；
##   - 售卖（S8 顾客或外部调用 try_sell_shop）：同货架规则（先卖 born_tick 最早的一件、临期 5 折、记账并销毁物品）；
##   - 布局：监听 S1 EVT_TILE_PLACED / EVT_TILE_REMOVED；旋转保留库存，拆除销毁店内库存物品；
##   - 存档：to_dict 的 "shops" 数组（旧存档缺省视为空）。
## 跨模块依赖全部通过 world.get_system(id) 动态获取并做 null / has_method 防护。

const Protocol = preload("res://src/core/protocol.gd")

const MODULE_ID := "S7_retail"
const S1_ID := "S1_grid"
const S2_ID := "S2_belt"
const S5_ID := "S5_recycle"
const S6_ID := "S6_workforce"
const S9_ID := "S9_economy"
const S10_ID := "S10_day_cycle"

const DEFAULT_SHELF_CAPACITY := 16
const DEFAULT_TICK_RATE := 10
const DEFAULT_DAY_SECONDS := 600.0
const DEFAULT_NIGHT_SECONDS := 600.0
const HOURS_PER_DAY := 24.0
## 剩余保质期 < 6 游戏小时 → 临期（与 S5 一致）
const NEAR_EXPIRY_HOURS := 6.0
## 临期折扣：5 折
const DISCOUNT_RATE := 0.5
const DEFAULT_CHECKOUT_SECONDS := 3.0
const DEFAULT_AUTO_SECONDS := 4.0
const DEFAULT_AUTO_PER_MINUTE := 15.0
const SAVE_VERSION := 1

var _world = null

## 货架表：Vector3i(floor, anchor.x, anchor.y) -> {floor, cell, dir, second, stock: {type: Array[int]}}
var _shelves: Dictionary = {}
## 货架第二格别名：Vector3i(floor, second.x, second.y) -> 锚点 key
var _shelf_alias: Dictionary = {}
## 收银设施表：Vector3i(floor, x, y) -> {floor, cell, kind, busy, progress, duration, served}
var _checkouts: Dictionary = {}
## 店铺表：Vector3i(floor, x, y) -> {floor, cell, dir, shop_id, capacity, sells: Array[String], stock: {type: Array[int]}}
var _shops: Dictionary = {}

var _current_tick: int = 0
var _shelf_capacity: int = DEFAULT_SHELF_CAPACITY
var _tick_rate: float = float(DEFAULT_TICK_RATE)
var _day_seconds: float = DEFAULT_DAY_SECONDS
var _night_seconds: float = DEFAULT_NIGHT_SECONDS
## 事件队列游标（引用最近处理过的事件对象；drain 换新数组后自动从头扫描）
var _last_event = null
## type -> shelf_life_h
var _shelf_life_cache: Dictionary = {}

# ============================================================================
# SystemBase 生命周期
# ============================================================================

func module_id() -> String:
	return MODULE_ID

func setup(world) -> void:
	_world = world
	_shelves.clear()
	_shelf_alias.clear()
	_checkouts.clear()
	_shops.clear()
	_shelf_life_cache.clear()
	_current_tick = 0
	_shelf_capacity = DEFAULT_SHELF_CAPACITY
	_tick_rate = float(DEFAULT_TICK_RATE)
	_day_seconds = DEFAULT_DAY_SECONDS
	_night_seconds = DEFAULT_NIGHT_SECONDS
	if world != null and world.data != null:
		var m: Dictionary = world.data.get_machine("shelf")
		if m is Dictionary and not m.is_empty():
			var cap := int(m.get("capacity", DEFAULT_SHELF_CAPACITY))
			if cap > 0:
				_shelf_capacity = cap
		var bal = world.data.get_balance()
		if bal is Dictionary and not (bal as Dictionary).is_empty():
			var tr := float(bal.get("tick_rate", DEFAULT_TICK_RATE))
			if tr > 0.0:
				_tick_rate = tr
			var ds := float(bal.get("day_seconds", DEFAULT_DAY_SECONDS))
			var ns := float(bal.get("night_seconds", DEFAULT_NIGHT_SECONDS))
			if ds > 0.0:
				_day_seconds = ds
			if ns > 0.0:
				_night_seconds = ns
	_peek_last_event()

func step(tick: int) -> void:
	_current_tick = tick
	_listen_events()
	_advance_checkouts()

func handle_command(_type: StringName, _payload: Dictionary) -> bool:
	# 无专有命令：布局由 S1 事件通知。
	return false

# ============================================================================
# 货架公开接口
# ============================================================================

func get_shelf_capacity() -> int:
	return _shelf_capacity

## 从传送带接收成品。只接受 kind == "product"；货架不存在或已满返回 false（回压）。
func try_accept(floor: int, cell: Vector2i, item_id: int) -> bool:
	var rec = _get_shelf_rec(floor, cell)
	if rec == null:
		return false
	var total := _shelf_total(rec)
	if total >= _shelf_capacity:
		return false
	var pool = _get_pool()
	if pool == null or not pool.has_method("get_item"):
		return false
	var item = pool.get_item(item_id)
	if not (item is Dictionary) or (item as Dictionary).is_empty():
		return false
	var itype := String((item as Dictionary).get("type", ""))
	if itype == "":
		return false
	if not _is_product(itype):
		return false
	var stock: Dictionary = rec["stock"]
	if not stock.has(itype):
		stock[itype] = []
	var ids: Array = stock[itype]
	ids.append(item_id)
	return true

## 某货架库存 {item_type: count}（副本；只含数量 > 0 的品类）。cell 可为锚点格或第二格。
func get_shelf_stock(floor: int, cell: Vector2i) -> Dictionary:
	var rec = _get_shelf_rec(floor, cell)
	var out := {}
	if rec == null:
		return out
	var stock: Dictionary = rec["stock"]
	for t in stock.keys():
		var arr: Array = stock[t]
		if arr.size() > 0:
			out[String(t)] = arr.size()
	return out

func get_shelf_total(floor: int, cell: Vector2i) -> int:
	var rec = _get_shelf_rec(floor, cell)
	if rec == null:
		return 0
	return _shelf_total(rec)

func get_shelf_types(floor: int, cell: Vector2i) -> Array:
	var rec = _get_shelf_rec(floor, cell)
	var out: Array = []
	if rec == null:
		return out
	var stock: Dictionary = rec["stock"]
	for t in stock.keys():
		var arr: Array = stock[t]
		if arr.size() > 0:
			out.append(String(t))
	out.sort()
	return out

func has_stock(floor: int, cell: Vector2i, item_type: String) -> bool:
	var rec = _get_shelf_rec(floor, cell)
	if rec == null:
		return false
	var stock: Dictionary = rec["stock"]
	var arr = stock.get(item_type, null)
	return arr is Array and (arr as Array).size() > 0

## 售卖 1 件 item_type。成功：{ok: true, price, discount}；无货：{ok: false, reason: "out_of_stock"}。
## near_expiry=true 时强制按临期 5 折（S8 可传入 S5.is_near_expiry 结果）；否则本模块自行判断。
func try_sell(floor: int, cell: Vector2i, item_type: String, near_expiry: bool = false) -> Dictionary:
	var rec = _get_shelf_rec(floor, cell)
	if rec == null:
		return {"ok": false, "reason": "not_shelf"}
	if item_type == "":
		return {"ok": false, "reason": "out_of_stock"}
	var stock: Dictionary = rec["stock"]
	var raw_ids = stock.get(item_type, null)
	if not (raw_ids is Array) or (raw_ids as Array).is_empty():
		return {"ok": false, "reason": "out_of_stock"}
	var ids: Array = raw_ids
	var pool = _get_pool()
	var chosen_index := _pick_oldest_index(pool, ids)
	var item_id: int = int(ids[chosen_index])
	var item := _pool_get(pool, item_id)
	# 先判断临期（S5.is_near_expiry 可能查询 ItemPool），再销毁物品。
	var disc := _is_near_expiry(item_id, item_type, item, near_expiry)
	ids.remove_at(chosen_index)
	if ids.is_empty():
		stock.erase(item_type)
	if pool != null and pool.has_method("destroy_item"):
		pool.destroy_item(item_id)
	var base_price := _base_price(item_type)
	var price := base_price
	var loss := 0
	if disc:
		price = int(round(float(base_price) * DISCOUNT_RATE))
		loss = base_price - price
	var econ = _get_system(S9_ID)
	if econ != null and econ.has_method("record_sale"):
		if loss > 0:
			econ.record_sale(item_type, price, loss)
		else:
			econ.record_sale(item_type, price)
	var anchor_cell: Vector2i = rec["cell"]
	_emit(Protocol.EVT_SALE_MADE, {
		"floor": floor,
		"cell": anchor_cell,
		"item": item_id,
		"item_type": item_type,
		"price": price,
		"discount": disc,
	})
	return {"ok": true, "price": price, "discount": disc}

# ============================================================================
# 店铺公开接口
# ============================================================================

## 店铺类型定义（machines.json 中 category == "shop"）；未知 / 非店铺返回 {}。
func _shop_def(shop_id: String) -> Dictionary:
	if shop_id == "" or _world == null or _world.data == null:
		return {}
	var m = _world.data.get_machine(shop_id)
	if not (m is Dictionary) or (m as Dictionary).is_empty():
		return {}
	if String((m as Dictionary).get("category", "")) != "shop":
		return {}
	return m

func _shop_sells(def: Dictionary) -> Array:
	var out: Array = []
	var raw = def.get("sells", [])
	if raw is Array:
		for t in raw:
			var ts := String(t)
			if ts != "" and not out.has(ts):
				out.append(ts)
	return out

## 某格是否为店铺（TILE_SHOP）；不会主动创建记录。
func is_shop(floor: int, cell: Vector2i) -> bool:
	var grid = _get_grid()
	if grid != null and grid.has_method("get_kind"):
		return int(grid.get_kind(floor, cell)) == Protocol.TILE_SHOP
	return _resolve_shop_key(floor, cell) != null

## 从传送带接收商品进入店铺库存（S2 调用）。只收该店 sells 中且 kind == "product" 的成品；满仓返回 false。
func try_accept_shop(floor: int, cell: Vector2i, item_id: int) -> bool:
	var rec = _get_shop_rec(floor, cell)
	if rec == null:
		return false
	if _shop_total(rec) >= int(rec["capacity"]):
		return false
	var pool = _get_pool()
	if pool == null or not pool.has_method("get_item"):
		return false
	var item = pool.get_item(item_id)
	if not (item is Dictionary) or (item as Dictionary).is_empty():
		return false
	var itype := String((item as Dictionary).get("type", ""))
	if itype == "" or not _is_product(itype):
		return false
	var sells: Array = rec["sells"]
	if not sells.has(itype):
		return false
	var stock: Dictionary = rec["stock"]
	if not stock.has(itype):
		stock[itype] = []
	(stock[itype] as Array).append(item_id)
	return true

## 店铺库存 {item_type: count}（副本；只含数量 > 0 的品类）。
func get_shop_stock(floor: int, cell: Vector2i) -> Dictionary:
	var rec = _get_shop_rec(floor, cell)
	var out := {}
	if rec == null:
		return out
	var stock: Dictionary = rec["stock"]
	for t in stock.keys():
		var arr: Array = stock[t]
		if arr.size() > 0:
			out[String(t)] = arr.size()
	return out

func get_shop_total(floor: int, cell: Vector2i) -> int:
	var rec = _get_shop_rec(floor, cell)
	if rec == null:
		return 0
	return _shop_total(rec)

func get_shop_capacity(floor: int, cell: Vector2i) -> int:
	var rec = _get_shop_rec(floor, cell)
	if rec == null:
		return 0
	return int(rec["capacity"])

func get_shop_id(floor: int, cell: Vector2i) -> String:
	var rec = _get_shop_rec(floor, cell)
	if rec == null:
		return ""
	return String(rec["shop_id"])

func get_shop_types(floor: int, cell: Vector2i) -> Array:
	var rec = _get_shop_rec(floor, cell)
	var out: Array = []
	if rec == null:
		return out
	var stock: Dictionary = rec["stock"]
	for t in stock.keys():
		var arr: Array = stock[t]
		if arr.size() > 0:
			out.append(String(t))
	out.sort()
	return out

func has_shop_stock(floor: int, cell: Vector2i, item_type: String) -> bool:
	var rec = _get_shop_rec(floor, cell)
	if rec == null:
		return false
	var stock: Dictionary = rec["stock"]
	var arr = stock.get(item_type, null)
	return arr is Array and (arr as Array).size() > 0

## 店铺状态快照（副本）；非店铺返回 {}。
func get_shop_state(floor: int, cell: Vector2i) -> Dictionary:
	var rec = _get_shop_rec(floor, cell)
	if rec == null:
		return {}
	var sells: Array = rec["sells"]
	return {
		"floor": floor,
		"cell": rec["cell"],
		"dir": int(rec["dir"]),
		"shop_id": String(rec["shop_id"]),
		"sells": sells.duplicate(),
		"capacity": int(rec["capacity"]),
		"total": _shop_total(rec),
		"stock": get_shop_stock(floor, cell),
		"sold": int(rec.get("sold", 0)),
	}

## 全部店铺列表（供 AI NPC 决策：位置、售卖品类、库存、累计销量）。
func get_shop_list() -> Array:
	var keys: Array = _shops.keys()
	keys.sort_custom(_key_sort_less)
	var out: Array = []
	for k in keys:
		var rec: Dictionary = _shops[k]
		var c: Vector2i = rec["cell"]
		out.append({
			"floor": int(rec["floor"]),
			"cell": c,
			"dir": int(rec["dir"]),
			"shop_id": String(rec["shop_id"]),
			"sells": (rec["sells"] as Array).duplicate(),
			"capacity": int(rec["capacity"]),
			"total": _shop_total(rec),
			"stock": get_shop_stock(int(rec["floor"]), c),
			"sold": int(rec.get("sold", 0)),
		})
	return out

## 全部收银设施列表（AI NPC 结账用）。
func get_checkout_list() -> Array:
	var keys: Array = _checkouts.keys()
	keys.sort_custom(_key_sort_less)
	var out: Array = []
	for k in keys:
		var rec: Dictionary = _checkouts[k]
		var c: Vector2i = rec["cell"]
		out.append({
			"floor": int(rec["floor"]),
			"cell": c,
			"kind": int(rec["kind"]),
			"busy": bool(rec["busy"]),
		})
	return out

## 从店铺售卖 1 件 item_type（与货架 try_sell 相同的定价 / 临期 / 记账规则）。
func try_sell_shop(floor: int, cell: Vector2i, item_type: String, near_expiry: bool = false) -> Dictionary:
	var rec = _get_shop_rec(floor, cell)
	if rec == null:
		return {"ok": false, "reason": "not_shop"}
	if item_type == "":
		return {"ok": false, "reason": "out_of_stock"}
	var stock: Dictionary = rec["stock"]
	var raw_ids = stock.get(item_type, null)
	if not (raw_ids is Array) or (raw_ids as Array).is_empty():
		return {"ok": false, "reason": "out_of_stock"}
	var ids: Array = raw_ids
	var pool = _get_pool()
	var chosen_index := _pick_oldest_index(pool, ids)
	var item_id: int = int(ids[chosen_index])
	var item := _pool_get(pool, item_id)
	var disc := _is_near_expiry(item_id, item_type, item, near_expiry)
	ids.remove_at(chosen_index)
	if ids.is_empty():
		stock.erase(item_type)
	if pool != null and pool.has_method("destroy_item"):
		pool.destroy_item(item_id)
	var base_price := _base_price(item_type)
	var price := base_price
	var loss := 0
	if disc:
		price = int(round(float(base_price) * DISCOUNT_RATE))
		loss = base_price - price
	var econ = _get_system(S9_ID)
	if econ != null and econ.has_method("record_sale"):
		if loss > 0:
			econ.record_sale(item_type, price, loss)
		else:
			econ.record_sale(item_type, price)
	rec["sold"] = int(rec.get("sold", 0)) + 1
	_emit(Protocol.EVT_SALE_MADE, {
		"floor": floor,
		"cell": rec["cell"],
		"shop": String(rec["shop_id"]),
		"item": item_id,
		"item_type": item_type,
		"price": price,
		"discount": disc,
	})
	return {"ok": true, "price": price, "discount": disc}

# ============================================================================
# 收银公开接口
# ============================================================================

## 请求占用收银设施开始一单服务。仅白班；收银台服务中/无可用店员岗位，或自动收银机服务中返回 false。
func request_checkout(floor: int, cell: Vector2i) -> bool:
	var rec = _get_checkout_rec(floor, cell)
	if rec == null:
		return false
	if not _is_day():
		return false
	if bool(rec["busy"]):
		return false
	var kind := int(rec["kind"])
	if kind == Protocol.TILE_CHECKOUT:
		if not _is_checkout_staffed(_key(floor, cell)):
			return false
	elif kind != Protocol.TILE_AUTO_CHECKOUT:
		return false
	rec["busy"] = true
	rec["progress"] = 0
	if int(rec["duration"]) <= 0:
		rec["duration"] = _checkout_duration(kind)
	return true

## 查询收银设施状态（副本）；非收银格返回 {}。
func get_checkout_state(floor: int, cell: Vector2i) -> Dictionary:
	var rec = _get_checkout_rec(floor, cell)
	if rec == null:
		return {}
	var k := _key(floor, cell)
	var kind := int(rec["kind"])
	var usable := true
	if kind == Protocol.TILE_CHECKOUT:
		usable = _is_checkout_staffed(k)
	return {
		"kind": kind,
		"busy": bool(rec["busy"]),
		"progress": int(rec["progress"]),
		"duration": int(rec["duration"]),
		"served": int(rec["served"]),
		"usable": usable,
		"staffed": usable,
	}

## 某格是否为收银设施（收银台或自动收银机）。
func is_checkout(floor: int, cell: Vector2i) -> bool:
	return _get_checkout_rec(floor, cell) != null

# ============================================================================
# 存档
# ============================================================================

func to_dict() -> Dictionary:
	var shelf_keys: Array = _shelves.keys()
	shelf_keys.sort_custom(_key_sort_less)
	var shelves_out: Array = []
	for k in shelf_keys:
		var rec: Dictionary = _shelves[k]
		var stock: Dictionary = rec["stock"]
		var stock_out := {}
		var types: Array = stock.keys()
		types.sort()
		for t in types:
			var arr: Array = stock[t]
			if arr.is_empty():
				continue
			var ids_out: Array = []
			for id in arr:
				ids_out.append(int(id))
			stock_out[String(t)] = ids_out
		var c: Vector2i = rec["cell"]
		shelves_out.append({
			"floor": int(rec["floor"]),
			"x": c.x,
			"y": c.y,
			"dir": int(rec["dir"]),
			"stock": stock_out,
		})
	var co_keys: Array = _checkouts.keys()
	co_keys.sort_custom(_key_sort_less)
	var co_out: Array = []
	for k in co_keys:
		var rec2: Dictionary = _checkouts[k]
		var c2: Vector2i = rec2["cell"]
		co_out.append({
			"floor": int(rec2["floor"]),
			"x": c2.x,
			"y": c2.y,
			"kind": int(rec2["kind"]),
			"busy": bool(rec2["busy"]),
			"progress": int(rec2["progress"]),
			"duration": int(rec2["duration"]),
			"served": int(rec2["served"]),
		})
	var shop_keys: Array = _shops.keys()
	shop_keys.sort_custom(_key_sort_less)
	var shops_out: Array = []
	for k in shop_keys:
		var rec3: Dictionary = _shops[k]
		var c3: Vector2i = rec3["cell"]
		var stock3: Dictionary = rec3["stock"]
		var stock3_out := {}
		var types3: Array = stock3.keys()
		types3.sort()
		for t in types3:
			var arr3: Array = stock3[t]
			if arr3.is_empty():
				continue
			var ids3_out: Array = []
			for id in arr3:
				ids3_out.append(int(id))
			stock3_out[String(t)] = ids3_out
		shops_out.append({
			"floor": int(rec3["floor"]),
			"x": c3.x,
			"y": c3.y,
			"dir": int(rec3["dir"]),
			"shop_id": String(rec3["shop_id"]),
			"stock": stock3_out,
			"sold": int(rec3.get("sold", 0)),
		})
	return {
		"version": SAVE_VERSION,
		"shelves": shelves_out,
		"checkouts": co_out,
		"shops": shops_out,
	}

func from_dict(d: Dictionary) -> bool:
	if not (d is Dictionary):
		return false
	if not d.has("shelves") or not (d["shelves"] is Array):
		return false
	if not d.has("checkouts") or not (d["checkouts"] is Array):
		return false

	# ---- 先完整校验并构造新状态，全部通过后再一次性提交 ----
	var new_shelves := {}
	var new_alias := {}
	for e in d["shelves"]:
		if not (e is Dictionary):
			return false
		for req in ["floor", "x", "y", "dir"]:
			if not e.has(req) or not _is_num(e[req]):
				return false
		var floor := int(e["floor"])
		var cx := int(e["x"])
		var cy := int(e["y"])
		var dir := int(e["dir"])
		if dir < 0 or dir > 3:
			return false
		var anchor := Vector2i(cx, cy)
		var key := _key(floor, anchor)
		if new_shelves.has(key):
			return false
		var raw_stock = e.get("stock", {})
		if not (raw_stock is Dictionary):
			return false
		var stock := {}
		var total := 0
		for t in (raw_stock as Dictionary).keys():
			var raw_ids = (raw_stock as Dictionary)[t]
			if not (raw_ids is Array):
				return false
			var ids: Array = []
			for idv in raw_ids:
				if not _is_num(idv):
					return false
				var id_int := int(idv)
				if id_int < 0:
					return false
				ids.append(id_int)
			if ids.is_empty():
				continue
			var tname := String(t)
			if tname == "":
				return false
			stock[tname] = ids
			total += ids.size()
		if total > _shelf_capacity:
			return false
		var second: Vector2i = anchor + Protocol.DIR_VECTORS[dir]
		var second_key := _key(floor, second)
		if new_alias.has(second_key):
			return false
		new_alias[second_key] = key
		new_shelves[key] = {
			"floor": floor,
			"cell": anchor,
			"dir": dir,
			"second": second,
			"stock": stock,
		}
	# 货架第二格不得与另一货架锚点重合
	for sk in new_alias.keys():
		if new_shelves.has(sk):
			return false

	var new_cos := {}
	for e2 in d["checkouts"]:
		if not (e2 is Dictionary):
			return false
		for req2 in ["floor", "x", "y", "kind"]:
			if not e2.has(req2) or not _is_num(e2[req2]):
				return false
		var floor2 := int(e2["floor"])
		var cx2 := int(e2["x"])
		var cy2 := int(e2["y"])
		var kind2 := int(e2["kind"])
		if kind2 != Protocol.TILE_CHECKOUT and kind2 != Protocol.TILE_AUTO_CHECKOUT:
			return false
		var key2 := _key(floor2, Vector2i(cx2, cy2))
		if new_cos.has(key2):
			return false
		if e2.has("busy") and not (e2["busy"] is bool):
			return false
		var busy2 := bool(e2.get("busy", false))
		var prog2 := 0
		if e2.has("progress"):
			if not _is_num(e2["progress"]):
				return false
			prog2 = int(e2["progress"])
		var dur2 := _checkout_duration(kind2)
		if e2.has("duration"):
			if not _is_num(e2["duration"]):
				return false
			dur2 = int(e2["duration"])
		var served2 := 0
		if e2.has("served"):
			if not _is_num(e2["served"]):
				return false
			served2 = int(e2["served"])
		if dur2 <= 0 or prog2 < 0 or served2 < 0:
			return false
		if busy2:
			if prog2 >= dur2:
				return false
		elif prog2 != 0:
			return false
		new_cos[key2] = {
			"floor": floor2,
			"cell": Vector2i(cx2, cy2),
			"kind": kind2,
			"busy": busy2,
			"progress": prog2,
			"duration": dur2,
			"served": served2,
		}

	var new_shops := {}
	var raw_shops = d.get("shops", [])
	if not (raw_shops is Array):
		return false
	for e3 in raw_shops:
		if not (e3 is Dictionary):
			return false
		for req3 in ["floor", "x", "y", "dir", "shop_id"]:
			if not e3.has(req3):
				return false
		if not _is_num(e3["floor"]) or not _is_num(e3["x"]) or not _is_num(e3["y"]) or not _is_num(e3["dir"]):
			return false
		if not (e3["shop_id"] is String):
			return false
		var floor3 := int(e3["floor"])
		var cx3 := int(e3["x"])
		var cy3 := int(e3["y"])
		var dir3 := int(e3["dir"])
		if floor3 < 0 or dir3 < 0 or dir3 > 3:
			return false
		var sid3 := String(e3["shop_id"])
		var def3 := _shop_def(sid3)
		if def3.is_empty():
			return false
		var cap3 := int(def3.get("capacity", 0))
		if cap3 <= 0:
			return false
		var sells3 := _shop_sells(def3)
		var key3 := _key(floor3, Vector2i(cx3, cy3))
		if new_shops.has(key3):
			return false
		var raw_stock3 = e3.get("stock", {})
		if not (raw_stock3 is Dictionary):
			return false
		var stock3 := {}
		var total3 := 0
		for t in (raw_stock3 as Dictionary).keys():
			var raw_ids3 = (raw_stock3 as Dictionary)[t]
			if not (raw_ids3 is Array):
				return false
			var tname3 := String(t)
			if tname3 == "" or not sells3.has(tname3):
				return false
			var ids3: Array = []
			for idv in raw_ids3:
				if not _is_num(idv):
					return false
				var id_int3 := int(idv)
				if id_int3 < 0:
					return false
				ids3.append(id_int3)
			if ids3.is_empty():
				continue
			stock3[tname3] = ids3
			total3 += ids3.size()
		if total3 > cap3:
			return false
		var sold3 := 0
		if e3.has("sold"):
			if not _is_num(e3["sold"]) or int(e3["sold"]) < 0:
				return false
			sold3 = int(e3["sold"])
		new_shops[key3] = {
			"floor": floor3,
			"cell": Vector2i(cx3, cy3),
			"dir": dir3,
			"shop_id": sid3,
			"capacity": cap3,
			"sells": sells3,
			"stock": stock3,
			"sold": sold3,
		}

	_shelves = new_shelves
	_shelf_alias = new_alias
	_checkouts = new_cos
	_shops = new_shops
	_peek_last_event()
	return true

# ============================================================================
# 事件监听（S1 布局变更；不 drain 事件队列）
# ============================================================================

func _peek_last_event() -> void:
	_last_event = null
	if _world == null or _world.events == null:
		return
	var items = _world.events.get("_items")
	if items is Array and items.size() > 0:
		_last_event = items[items.size() - 1]

func _listen_events() -> void:
	if _world == null or _world.events == null:
		return
	var items = _world.events.get("_items")
	if not (items is Array) or items.is_empty():
		return
	var start := 0
	if _last_event != null:
		var found := false
		for i in range(items.size() - 1, -1, -1):
			if is_same(items[i], _last_event):
				start = i + 1
				found = true
				break
		if not found:
			# drain() 后事件队列换成新数组：从头扫描新事件。
			start = 0
	for i in range(start, items.size()):
		var e = items[i]
		if e is Dictionary:
			_handle_world_event(e)
	if items.size() > 0:
		_last_event = items[items.size() - 1]

func _handle_world_event(e: Dictionary) -> void:
	var t = e.get("type", &"")
	if t == Protocol.EVT_TILE_PLACED:
		var p = e.get("payload", {})
		if p is Dictionary:
			_on_tile_placed(p)
	elif t == Protocol.EVT_TILE_REMOVED:
		var p2 = e.get("payload", {})
		if p2 is Dictionary:
			_on_tile_removed(p2)

func _on_tile_placed(p: Dictionary) -> void:
	if not p.has("floor") or not p.has("cell"):
		return
	var floor := int(p["floor"])
	var cell = _to_cell(p["cell"])
	if cell == null:
		return
	var kind := int(p.get("kind", -1))
	var dir := int(p.get("dir", Protocol.DIR_NORTH))
	if kind == Protocol.TILE_SHELF:
		if dir < 0 or dir > 3:
			dir = _grid_dir(floor, cell, Protocol.DIR_EAST)
		_register_shelf(floor, cell, dir)
	elif kind == Protocol.TILE_CHECKOUT or kind == Protocol.TILE_AUTO_CHECKOUT:
		_register_checkout(floor, cell, kind)
	elif kind == Protocol.TILE_SHOP:
		if dir < 0 or dir > 3:
			dir = _grid_dir(floor, cell, Protocol.DIR_EAST)
		var grid0 = _get_grid()
		var anchor_cell: Vector2i = cell
		if grid0 != null and grid0.has_method("get_anchor"):
			var ga = grid0.get_anchor(floor, cell)
			if ga is Vector2i:
				anchor_cell = ga
		var meta_raw = p.get("meta", {})
		var meta_d: Dictionary = meta_raw if meta_raw is Dictionary else {}
		var sid := _shop_id_from_meta(meta_d)
		if sid == "" and grid0 != null and grid0.has_method("get_shop_id"):
			sid = String(grid0.get_shop_id(floor, anchor_cell))
		_register_shop(floor, anchor_cell, sid, dir)

func _on_tile_removed(p: Dictionary) -> void:
	if not p.has("floor") or not p.has("cell"):
		return
	var floor := int(p["floor"])
	var cell = _to_cell(p["cell"])
	if cell == null:
		return
	var k := _key(floor, cell)
	if _shelves.has(k):
		_remove_shelf(k)
	elif _shelf_alias.has(k):
		_remove_shelf(_shelf_alias[k])
	if _checkouts.has(k):
		_checkouts.erase(k)
	if _shops.has(k):
		_remove_shop(k)

# ============================================================================
# 店铺内部逻辑
# ============================================================================

func _shop_id_from_meta(meta: Dictionary) -> String:
	if meta == null or meta.is_empty():
		return ""
	for key in ["shop", "shop_id", "machine", "machine_id", "id", "type"]:
		if meta.has(key) and meta[key] != null:
			var s := String(meta[key])
			if s != "":
				return s
	return ""

func _register_shop(floor: int, cell: Vector2i, shop_id: String, dir: int) -> void:
	var def := _shop_def(shop_id)
	if def.is_empty():
		return
	var key := _key(floor, cell)
	var ndir := dir if (dir >= 0 and dir <= 3) else Protocol.DIR_EAST
	var cap := int(def.get("capacity", 0))
	if cap <= 0:
		cap = 1
	var sells := _shop_sells(def)
	var ex = _shops.get(key, null)
	if ex != null:
		if String(ex["shop_id"]) != shop_id:
			_destroy_stock_items(ex)
			ex["shop_id"] = shop_id
			ex["capacity"] = cap
			ex["sells"] = sells
			ex["stock"] = {}
		ex["dir"] = ndir
		return
	_shops[key] = {
		"floor": floor,
		"cell": cell,
		"dir": ndir,
		"shop_id": shop_id,
		"capacity": cap,
		"sells": sells,
		"stock": {},
		"sold": 0,
	}

func _remove_shop(key: Vector3i) -> void:
	var rec = _shops.get(key, null)
	if rec == null:
		return
	_shops.erase(key)
	_destroy_stock_items(rec)

func _shop_total(rec: Dictionary) -> int:
	var total := 0
	var stock: Dictionary = rec["stock"]
	for t in stock.keys():
		total += (stock[t] as Array).size()
	return total

## 把店铺格解析为已登记的店铺 key；未登记时向 S1 惰性登记（供 S2 在 S7 step 之前调用）。
func _resolve_shop_key(floor: int, cell: Vector2i):
	var k := _key(floor, cell)
	if _shops.has(k):
		return k
	var grid = _get_grid()
	if grid != null and grid.has_method("get_kind"):
		if int(grid.get_kind(floor, cell)) == Protocol.TILE_SHOP:
			# 多格店铺：任意占用格先归一到锚点格
			var anchor_cell := cell
			if grid.has_method("get_anchor"):
				var ga = grid.get_anchor(floor, cell)
				if ga is Vector2i:
					anchor_cell = ga
			var ak := _key(floor, anchor_cell)
			if _shops.has(ak):
				return ak
			var d := Protocol.DIR_EAST
			if grid.has_method("get_dir"):
				var gd := int(grid.get_dir(floor, anchor_cell))
				if gd >= 0 and gd <= 3:
					d = gd
			var sid := ""
			if grid.has_method("get_shop_id"):
				sid = String(grid.get_shop_id(floor, anchor_cell))
			if sid == "" and grid.has_method("get_meta"):
				var m = grid.get_meta(floor, anchor_cell)
				if m is Dictionary:
					sid = _shop_id_from_meta(m)
			_register_shop(floor, anchor_cell, sid, d)
			if _shops.has(ak):
				return ak
	return null

func _get_shop_rec(floor: int, cell: Vector2i):
	var k = _resolve_shop_key(floor, cell)
	if k == null:
		return null
	return _shops.get(k, null)

# ============================================================================
# 货架内部逻辑
# ============================================================================

func _register_shelf(floor: int, anchor: Vector2i, dir: int) -> void:
	var key := _key(floor, anchor)
	var ndir := dir if (dir >= 0 and dir <= 3) else Protocol.DIR_EAST
	var ex = _shelves.get(key, null)
	if ex != null:
		# 旋转/重放：保留库存，仅更新朝向与第二格。
		_set_shelf_dir(ex, ndir)
		return
	var second: Vector2i = anchor + Protocol.DIR_VECTORS[ndir]
	_shelves[key] = {
		"floor": floor,
		"cell": anchor,
		"dir": ndir,
		"second": second,
		"stock": {},
	}
	_shelf_alias[_key(floor, second)] = key

func _set_shelf_dir(rec: Dictionary, dir: int) -> void:
	var floor := int(rec["floor"])
	var anchor: Vector2i = rec["cell"]
	var anchor_key := _key(floor, anchor)
	var old_second: Vector2i = rec["second"]
	var old_skey := _key(floor, old_second)
	if _shelf_alias.get(old_skey, null) == anchor_key:
		_shelf_alias.erase(old_skey)
	rec["dir"] = dir
	var second: Vector2i = anchor + Protocol.DIR_VECTORS[dir]
	rec["second"] = second
	_shelf_alias[_key(floor, second)] = anchor_key

func _remove_shelf(key: Vector3i) -> void:
	var rec = _shelves.get(key, null)
	if rec == null:
		return
	_shelves.erase(key)
	var floor := int(rec["floor"])
	var second: Vector2i = rec["second"]
	var skey := _key(floor, second)
	if _shelf_alias.get(skey, null) == key:
		_shelf_alias.erase(skey)
	_destroy_stock_items(rec)

func _destroy_stock_items(rec: Dictionary) -> void:
	var pool = _get_pool()
	if pool == null or not pool.has_method("destroy_item"):
		return
	var stock: Dictionary = rec["stock"]
	for t in stock.keys():
		var ids: Array = stock[t]
		for id in ids:
			pool.destroy_item(int(id))
	stock.clear()

## 把锚点格或第二格解析为已登记的货架锚点 key；未登记时尝试向 S1 惰性登记。
func _resolve_shelf_key(floor: int, cell: Vector2i) -> Vector3i:
	var k := _key(floor, cell)
	if _shelves.has(k):
		return k
	if _shelf_alias.has(k):
		return _shelf_alias[k]
	var grid = _get_grid()
	if grid != null and grid.has_method("get_kind"):
		if int(grid.get_kind(floor, cell)) == Protocol.TILE_SHELF:
			var anchor_cell := cell
			if grid.has_method("get_anchor"):
				anchor_cell = grid.get_anchor(floor, cell)
			var d := Protocol.DIR_EAST
			if grid.has_method("get_dir"):
				var gd := int(grid.get_dir(floor, anchor_cell))
				if gd >= 0 and gd <= 3:
					d = gd
			_register_shelf(floor, anchor_cell, d)
			var ak := _key(floor, anchor_cell)
			if _shelves.has(ak):
				return ak
	return k

func _get_shelf_rec(floor: int, cell: Vector2i):
	var k := _resolve_shelf_key(floor, cell)
	return _shelves.get(k, null)

func _shelf_total(rec: Dictionary) -> int:
	var total := 0
	var stock: Dictionary = rec["stock"]
	for t in stock.keys():
		total += (stock[t] as Array).size()
	return total

func _is_product(item_type: String) -> bool:
	if _world == null or _world.data == null:
		return false
	var def = _world.data.get_item(item_type)
	if not (def is Dictionary) or (def as Dictionary).is_empty():
		return false
	return String((def as Dictionary).get("kind", "")) == "product"

## 同品类中选 born_tick 最早的一件（临期优先卖出）；池中查不到时退回列表首位。
func _pick_oldest_index(pool, ids: Array) -> int:
	if pool == null or not pool.has_method("get_item") or ids.size() <= 1:
		return 0
	var best := 0
	var best_born := 0
	var have_best := false
	for i in ids.size():
		var it = pool.get_item(int(ids[i]))
		if it is Dictionary and not (it as Dictionary).is_empty():
			var born := int((it as Dictionary).get("born_tick", 0))
			if not have_best or born < best_born:
				have_best = true
				best_born = born
				best = i
	return best

func _pool_get(pool, item_id: int) -> Dictionary:
	if pool == null or not pool.has_method("get_item"):
		return {}
	var it = pool.get_item(item_id)
	if it is Dictionary:
		return it
	return {}

func _is_near_expiry(item_id: int, item_type: String, item: Dictionary, forced: bool) -> bool:
	if forced:
		return true
	var s5 = _get_system(S5_ID)
	if s5 != null and s5.has_method("is_near_expiry"):
		var r = s5.is_near_expiry(item_id)
		if r != null and bool(r):
			return true
	return _own_near_expiry(item, item_type)

## 本模块兜底计算：remaining = shelf_life_h × ticks_per_hour − (now − born_tick)，
## 0 < remaining < 6 游戏小时 → 临期。
func _own_near_expiry(item: Dictionary, item_type: String) -> bool:
	if item.is_empty():
		return false
	var hours := _shelf_life_hours(item_type)
	if hours <= 0.0:
		return false
	var tph := _ticks_per_hour()
	if tph <= 0.0:
		return false
	var born := int(item.get("born_tick", 0))
	var remaining: float = hours * tph - float(_current_tick - born)
	return remaining > 0.0 and remaining < NEAR_EXPIRY_HOURS * tph

func _shelf_life_hours(item_type: String) -> float:
	if _shelf_life_cache.has(item_type):
		return float(_shelf_life_cache[item_type])
	var hours := 0.0
	if _world != null and _world.data != null:
		var def = _world.data.get_item(item_type)
		if def is Dictionary and (def as Dictionary).has("shelf_life_h"):
			hours = float((def as Dictionary)["shelf_life_h"])
	_shelf_life_cache[item_type] = hours
	return hours

func _ticks_per_hour() -> float:
	return (_day_seconds + _night_seconds) * _tick_rate / HOURS_PER_DAY

func _base_price(item_type: String) -> int:
	var econ = _get_system(S9_ID)
	if econ != null and econ.has_method("get_price"):
		var p = econ.get_price(item_type)
		if p is int or p is float:
			return int(p)
	if _world != null and _world.data != null:
		var def = _world.data.get_item(item_type)
		if def is Dictionary:
			return int(round(float((def as Dictionary).get("price", 0.0))))
	return 0

# ============================================================================
# 收银内部逻辑
# ============================================================================

func _register_checkout(floor: int, cell: Vector2i, kind: int) -> Dictionary:
	var key := _key(floor, cell)
	var ex = _checkouts.get(key, null)
	if ex != null:
		if int(ex["kind"]) != kind:
			ex["kind"] = kind
			ex["duration"] = _checkout_duration(kind)
			ex["busy"] = false
			ex["progress"] = 0
		return ex
	var rec := {
		"floor": floor,
		"cell": cell,
		"kind": kind,
		"busy": false,
		"progress": 0,
		"duration": _checkout_duration(kind),
		"served": 0,
	}
	_checkouts[key] = rec
	return rec

func _get_checkout_rec(floor: int, cell: Vector2i):
	var k := _key(floor, cell)
	if _checkouts.has(k):
		return _checkouts[k]
	var grid = _get_grid()
	if grid != null and grid.has_method("get_kind"):
		var kind := int(grid.get_kind(floor, cell))
		if kind == Protocol.TILE_CHECKOUT or kind == Protocol.TILE_AUTO_CHECKOUT:
			return _register_checkout(floor, cell, kind)
	return null

func _advance_checkouts() -> void:
	for k in _checkouts.keys():
		var rec: Dictionary = _checkouts[k]
		if not bool(rec["busy"]):
			continue
		rec["progress"] = int(rec["progress"]) + 1
		var dur := int(rec["duration"])
		if dur <= 0:
			dur = 1
		if int(rec["progress"]) >= dur:
			rec["busy"] = false
			rec["progress"] = 0
			rec["served"] = int(rec["served"]) + 1

## 收银台是否分配到店员岗位：按 (floor, x, y) 排序后的前 cashier_count 台可用。
func _is_checkout_staffed(key: Vector3i) -> bool:
	var count := _cashier_count()
	if count <= 0:
		return false
	var keys: Array = []
	for k in _checkouts.keys():
		if int((_checkouts[k] as Dictionary)["kind"]) == Protocol.TILE_CHECKOUT:
			keys.append(k)
	keys.sort_custom(_key_sort_less)
	for i in keys.size():
		if keys[i] == key:
			return i < count
	return false

func _checkout_duration(kind: int) -> int:
	var seconds := DEFAULT_CHECKOUT_SECONDS
	var rt := {}
	if _world != null and _world.data != null:
		var rt_id := "checkout" if kind == Protocol.TILE_CHECKOUT else "auto_checkout"
		var raw = _world.data.get_route_tile(rt_id)
		if raw is Dictionary:
			rt = raw
	if kind == Protocol.TILE_CHECKOUT:
		seconds = float(rt.get("service_seconds", DEFAULT_CHECKOUT_SECONDS))
	else:
		if rt.has("service_seconds"):
			seconds = float(rt["service_seconds"])
		elif rt.has("per_minute"):
			var pm := float(rt["per_minute"])
			seconds = (60.0 / pm) if pm > 0.0 else DEFAULT_AUTO_SECONDS
		else:
			seconds = DEFAULT_AUTO_SECONDS
	var ticks := int(round(seconds * _tick_rate))
	return ticks if ticks > 0 else 1

func _cashier_count() -> int:
	var s6 = _get_system(S6_ID)
	if s6 != null and s6.has_method("get_cashier_count"):
		var c = s6.get_cashier_count()
		if c is int or c is float:
			return maxi(0, int(c))
	return 0

func _is_day() -> bool:
	var s10 = _get_system(S10_ID)
	if s10 == null or not s10.has_method("get_phase"):
		return false
	var p = s10.get_phase()
	if p is int or p is float:
		return int(p) == Protocol.PHASE_DAY
	return false

# ============================================================================
# 工具
# ============================================================================

func _get_system(id: String):
	if _world == null:
		return null
	if _world.has_method("get_system"):
		return _world.get_system(id)
	return null

func _get_pool():
	return _get_system(S2_ID)

func _get_grid():
	return _get_system(S1_ID)

func _grid_dir(floor: int, cell: Vector2i, fallback: int) -> int:
	var grid = _get_grid()
	if grid == null:
		return fallback
	if grid.has_method("get_anchor") and grid.has_method("get_dir"):
		var anchor: Vector2i = grid.get_anchor(floor, cell)
		var d := int(grid.get_dir(floor, anchor))
		if d >= 0 and d <= 3:
			return d
	elif grid.has_method("get_dir"):
		var d2 := int(grid.get_dir(floor, cell))
		if d2 >= 0 and d2 <= 3:
			return d2
	return fallback

func _key(floor: int, cell: Vector2i) -> Vector3i:
	return Vector3i(floor, cell.x, cell.y)

func _key_sort_less(a, b) -> bool:
	if int(a.x) != int(b.x):
		return int(a.x) < int(b.x)
	if int(a.y) != int(b.y):
		return int(a.y) < int(b.y)
	return int(a.z) < int(b.z)

func _to_cell(v):
	if v is Vector2i:
		return v
	if v is Vector2:
		return Vector2i(int(round(v.x)), int(round(v.y)))
	if v is Array and (v as Array).size() >= 2:
		return Vector2i(int(v[0]), int(v[1]))
	if v is Dictionary and (v as Dictionary).has("x") and (v as Dictionary).has("y"):
		return Vector2i(int(v["x"]), int(v["y"]))
	return null

func _is_num(v) -> bool:
	return v is int or v is float

func _emit(type: StringName, payload: Dictionary) -> void:
	if _world != null and _world.events != null:
		_world.events.emit(type, payload)
