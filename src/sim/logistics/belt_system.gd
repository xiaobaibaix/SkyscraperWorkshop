extends "res://src/sim/system_base.gd"
## S2 ItemLogistics — 物品池（ItemPool）+ 平面传送带 / 分流器 / 合流器。
##
## 所有权：ItemPool（全部物品实体，ENTITY_ITEM）；TILE_BELT / TILE_SPLITTER / TILE_MERGER / TILE_BRIDGE_BELT 上的物品搬运。
## 平层跨带（TILE_BRIDGE_BELT）：锚点格是上坡段，跨过前方 span 格（meta.span，默认 1；被跨越的格可走其它平面带），
##   在前方第 span+2 格落地出口；本模块把它当作一条 (span+2) 格长的平面带：记录在锚点格，入口从后方进入（pos 0），
##   出口 = 落地格 + 1 格（落地格 = 锚点 + (span+1)×dir）；落地格属于同一条跨带、不是入口（grid.get_anchor 归一化到锚点）。
## TILE_VERTICAL_BELT 归 S3；机器/货源归 S4；货架归 S7；回收设施归 S5。
##
## 平面传送带模型：
##  - 每格 4 个槽位（SLOT_CAP=4），格内位置用整数定点 pos_milli ∈ 0..999（0=入口，999=格尾）。
##  - 速度 100 毫格/tick（10 tick/s → 1.0 格/秒）。物品在格内按队首→队尾顺序推进，
##    相邻物品/跨格入口间距 >= 250 毫格（0.25 格，恰好 4 槽）。物品推进到 >=1000 即到达格尾，
##    尝试按所在格方向交给下一格；对方不收则停在 999（回压，后方依次顶停，最多 4 个/格）。
##  - 方向 dir ∈ 0..3（N/E/S/W）。front = cell + DIR_VECTORS[dir]；right = cell + DIR_VECTORS[(dir+1)%4]。
##      TILE_BELT     ：1 进（后方）1 出（front）。
##      TILE_SPLITTER ：1 进 2 出，输出端口 [front, right]，按 rr 轮询分配；首选出口堵塞时自动走另一出口。
##      TILE_MERGER   ：2 进 1 出，输入端口 [back=cell-DIR_VECTORS[dir], right=cell+DIR_VECTORS[(dir+1)%4]]，
##                      输出 front；两个入口同时有物品待进入时按 rr 交替（不饥饿）。
##  - 推进顺序：活跃格按「下游→上游」拓扑顺序处理（Kahn），保证每个物品每 tick 最多前进一格；
##    环路用每物品 moved_tick 守卫防止重复推进。
##
## 对外接口：
##  - ItemPool：create_item(type, born_tick, floor=-1, cell=Vector2i.ZERO) -> int
##              destroy_item(id) -> bool / has_item(id) -> bool / get_item(id) -> Dictionary（活字典）
##              item_count() -> int / transform_item(id, new_type) -> bool / iter_ids() -> PackedInt32Array
##  - try_accept(from_floor, from_cell, item_id) -> bool
##      兼容两种调用约定：
##        * 目标格约定（S4 Production / S3 VerticalBelt 调用）：from_cell 本身是 S2 管理的传送带/
##          分流器/合流器格，物品从入口（pos 0）进入该格。
##        * 来源格约定（S5 Recycle 调用）：from_cell 是回收设施格（TILE_RECYCLE_*），按该格方向
##          找 front 相邻格并在其为 S2 管理的格子时送入入口。
##  - has_space(floor, cell) -> bool：目标格当前是否还能从入口接收 1 个物品。
##  - 下游投递顺序（按下一格 tile kind 分派；对方为 null/无方法/返回假时安全跳过）：
##      传送带/分流器/合流器 → S2 内部接收；TILE_VERTICAL_BELT → S3_vertical_belt.try_accept(floor, cell, id)
##      TILE_MACHINE → S4_production.try_accept_input(floor, cell, id)（cell = 机器所在格）
##      TILE_SHELF → S7_retail.try_accept(floor, cell, id)；TILE_SHOP → S7_retail.try_accept_shop(floor, cell, id)
##      （S7 无 try_accept_shop 时回退 try_accept）；TILE_RECYCLE_* → S5_recycle.try_accept(floor, cell, id)
##      TILE_SOURCE / 空 / 其它 → 不接。
##  - 事件：EVT_ITEM_MOVED {item, from_floor, from_cell, to_floor, to_cell, pos_milli}（跨格/交接成功时发）。
##  - 布局：监听 world.events 的 EVT_TILE_PLACED / EVT_TILE_REMOVED（不 drain；_last_event 引用追踪，
##    队列被 view drain 换新数组后自动重新扫描）。拆除带物品的格子时保留为孤儿格继续把物品送出去，不丢失。
##  - 存档：to_dict() / from_dict() 完整保存 ItemPool 与所有带格（含在途物品、轮询相位、孤儿格）。

const Protocol = preload("res://src/core/protocol.gd")
const Ids = preload("res://src/core/ids.gd")
const ItemPool = preload("res://src/sim/logistics/item_pool.gd")

const MODULE_ID := "S2_belt"

# ---- 传送带参数 ----
const SLOT_CAP := 4
const CELL_MILLI := 1000
const MAX_POS_MILLI := 999
const SPEED_MILLI_PER_TICK := 100
const MIN_GAP_MILLI := 250

const RECEIVER_VERTICAL := "S3_vertical_belt"
const RECEIVER_PRODUCTION := "S4_production"
const RECEIVER_RETAIL := "S7_retail"
const RECEIVER_RECYCLE := "S5_recycle"

const SAVE_VERSION := 1
const INVALID_CELL := Vector2i(-999999, -999999)
## 与 S1 GridLayout.EXPAND_BORDER 保持一致：扩面积时原格子整体平移 (+2, +2)。
const EXPAND_BORDER := 2

var _world = null
var _pool = ItemPool.new()
## Vector3i(floor, x, y) -> 带格记录（Dictionary，引用稳定）：
## {floor, cell: Vector2i, key: Vector3i, kind, dir, items: Array[int], pos: Array[int],
##  rr: int, removed: bool, active: bool}
## items/pos 按「队尾（入口，pos 小）→ 队首（出口，pos 大）」升序排列。
var _cells: Dictionary = {}
## 事件里见到的格子信息（fallback：当 S1 不存在或测试只发事件不写 grid 时用）
## Vector3i -> Vector2i(kind, dir)
var _tile_kinds: Dictionary = {}
var _active_list: Array = []
var _order: Array = []          # 活跃格记录，按下游→上游处理顺序
var _order_dirty: bool = true
var _last_event = null
var _cur_tick: int = 0

# ============================================================
# SystemBase 契约
# ============================================================

func module_id() -> String:
	return MODULE_ID

func setup(world) -> void:
	_world = world
	_pool = ItemPool.new()
	_cells = {}
	_tile_kinds = {}
	_active_list = []
	_order = []
	_order_dirty = true
	_cur_tick = 0
	_peek_last_event()
	_sync_from_grid()

func step(tick: int) -> void:
	_cur_tick = tick
	_listen_events()
	if _order_dirty:
		_rebuild_order()
	var n := _order.size()
	var i := 0
	while i < n:
		var rec = _order[i]
		if rec != null and bool(rec["active"]):
			_step_cell(rec)
		i += 1

func handle_command(_type: StringName, _payload: Dictionary) -> bool:
	# S2 无专有命令；布局变更由 S1 的 EVT_TILE_PLACED / EVT_TILE_REMOVED 通知。
	return false

# ============================================================
# ItemPool 公开接口（转发到 ItemPool；S3/S4/S5/S7 通过 world.get_system("S2_belt") 调用）
# ============================================================

## 创建物品实体（ENTITY_ITEM），返回 ID；初始 floor=-1、cell=ZERO、pos_milli=0。
func create_item(type: String, born_tick: int, floor: int = -1, cell: Vector2i = Vector2i.ZERO) -> int:
	return _pool.create_item(type, born_tick, floor, cell)

func destroy_item(id: int) -> bool:
	return _pool.destroy_item(id)

func has_item(id: int) -> bool:
	return _pool.has_item(id)

## 返回物品活字典 {type, born_tick, floor, cell, pos_milli, ...}；无效 ID 返回 {}。
func get_item(id: int) -> Dictionary:
	return _pool.get_item(id)

func item_count() -> int:
	return _pool.item_count()

## 同一物品 ID 改类型（S5：过期 → "recyclable"，废料回收 → "scrap"）。
func transform_item(id: int, new_type: String) -> bool:
	return _pool.transform_item(id, new_type)

## 存活物品 ID 列表（只读遍历用；按槽位升序）。
func iter_ids() -> PackedInt32Array:
	return _pool.iter_ids()

## 附加便利接口（与 S5/S7 类似的临期标记/位置查询；可选使用）。
func set_item_discount(id: int, on: bool) -> bool:
	return _pool.set_discount(id, on)

func get_item_discount(id: int) -> bool:
	return _pool.get_discount(id)

func get_item_pos_milli(id: int) -> int:
	return _pool.get_pos_milli(id)

# ============================================================
# 传送带对外接口
# ============================================================

## 从相邻格/机器出口把物品塞进 S2 管理的带格入口。
##   from_cell 是 S2 管理的带格 → 目标格约定（S4/S3 调用）；
##   from_cell 是回收设施格（TILE_RECYCLE_*）→ 来源格约定（S5 调用），按设施方向找 front 相邻带格。
## 成功返回 true（物品位置字段更新为该格 pos 0）。
func try_accept(from_floor: int, from_cell: Vector2i, item_id: int) -> bool:
	_listen_events()
	if item_id <= 0:
		return false
	if not _pool.has_item(item_id):
		return false
	if _item_on_belt(item_id):
		return false
	var floor := from_floor
	var cell := from_cell
	var info := _tile_kind_dir(floor, cell)
	var kind: int = info.x
	var dir: int = info.y
	var target := cell
	var source := cell
	var source_semantics := false
	if kind == Protocol.TILE_RECYCLE_SCRAP or kind == Protocol.TILE_RECYCLE_CASH:
		# S5 约定：传入的是设施自身所在格，按设施朝向找前方带格。
		var itype: String = _pool.get_type(item_id)
		if itype != "recyclable" and itype != "scrap":
			return false
		if dir < Protocol.DIR_NORTH or dir > Protocol.DIR_WEST:
			return false
		target = cell + Protocol.DIR_VECTORS[dir]
		source_semantics = true
		var tinfo := _tile_kind_dir(floor, target)
		kind = tinfo.x
		dir = tinfo.y
	if not _is_s2_kind(kind):
		return false
	var rec = _cells.get(_key(floor, target), null)
	if rec == null or bool(rec["removed"]):
		rec = _ensure_cell(floor, target, kind, dir)
	if rec == null or bool(rec["removed"]):
		return false
	if int(rec["kind"]) == Protocol.TILE_MERGER:
		if not _cell_can_enter(rec, 0):
			return false
		if not _cell_try_enter(rec, item_id, 0):
			return false
		# 外部直接塞入：视作偏好入口，轮询相位翻转
		rec["rr"] = 1 - (int(rec["rr"]) & 1)
	else:
		if not _cell_try_enter(rec, item_id, 0):
			return false
	_pool.place_in_cell(item_id, floor, target, 0, -1)
	if source_semantics:
		_emit_moved(item_id, floor, source, floor, target, 0)
	return true

## 目标格 (floor, cell) 当前是否还能从入口接收 1 个物品（空位 + 入口间距）。
func has_space(floor: int, cell: Vector2i) -> bool:
	_listen_events()
	var info := _tile_kind_dir(floor, cell)
	var kind: int = info.x
	if not _is_s2_kind(kind):
		return false
	var rec = _cells.get(_key(floor, cell), null)
	if rec == null or bool(rec["removed"]):
		rec = _ensure_cell(floor, cell, kind, info.y)
	if rec == null or bool(rec["removed"]):
		return false
	return _cell_can_enter(rec, 0)

# ---- 查询便利接口（测试/表现/其它模块只读查询）----

func is_belt_cell(floor: int, cell: Vector2i) -> bool:
	_listen_events()
	var rec = _cells.get(_key(floor, cell), null)
	return rec != null and not bool(rec["removed"])

## 该格在途物品数（0..4）；非带格返回 0。
func get_item_count(floor: int, cell: Vector2i) -> int:
	_listen_events()
	var rec = _cells.get(_key(floor, cell), null)
	if rec == null:
		return 0
	return (rec["items"] as Array).size()

## 该格在途物品 ID（副本，按队尾→队首，即入口→出口）。
func get_cell_items(floor: int, cell: Vector2i) -> Array:
	_listen_events()
	var rec = _cells.get(_key(floor, cell), null)
	if rec == null:
		return []
	return (rec["items"] as Array).duplicate()

## 该格在途物品的 pos_milli（副本，与 get_cell_items 一一对应，升序）。
func get_cell_positions(floor: int, cell: Vector2i) -> Array:
	_listen_events()
	var rec = _cells.get(_key(floor, cell), null)
	if rec == null:
		return []
	return (rec["pos"] as Array).duplicate()

## 该格状态快照；非 S2 带格返回 {}。
func get_cell_info(floor: int, cell: Vector2i) -> Dictionary:
	_listen_events()
	var rec = _cells.get(_key(floor, cell), null)
	if rec == null:
		return {}
	return {
		"floor": int(rec["floor"]),
		"cell": rec["cell"],
		"kind": int(rec["kind"]),
		"dir": int(rec["dir"]),
		"rr": int(rec["rr"]) & 1,
		"removed": bool(rec["removed"]),
		"count": (rec["items"] as Array).size(),
		"capacity": SLOT_CAP,
		"items": (rec["items"] as Array).duplicate(),
		"positions": (rec["pos"] as Array).duplicate(),
	}

## 供 S1/集成层直接通知布局变更（可选；不调用也会通过事件/网格同步发现）。
func notify_tile_placed(floor: int, cell: Vector2i, kind: int, dir: int) -> void:
	_handle_placed(floor, cell, kind, dir)

func notify_tile_removed(floor: int, cell: Vector2i) -> void:
	_handle_removed(floor, cell)

## 对 S1 布局做一次全量同步（setup 与外部可选调用；正常运行时事件已足够）。
func sync_layout() -> void:
	_sync_from_grid()

# ============================================================
# 存档
# ============================================================

func to_dict() -> Dictionary:
	var keys: Array = _cells.keys()
	keys.sort_custom(_key_less)
	var cells_out: Array = []
	for k in keys:
		var rec: Dictionary = _cells[k]
		var items: Array = rec["items"]
		var pos: Array = rec["pos"]
		var items_out: Array = []
		for i in items.size():
			items_out.append({"item": int(items[i]), "pos": int(pos[i])})
		var c: Vector2i = rec["cell"]
		cells_out.append({
			"floor": int(rec["floor"]),
			"x": c.x,
			"y": c.y,
			"kind": int(rec["kind"]),
			"dir": int(rec["dir"]),
			"rr": int(rec["rr"]) & 1,
			"removed": bool(rec["removed"]),
			"items": items_out,
		})
	return {
		"version": SAVE_VERSION,
		"pool": _pool.to_dict(),
		"cells": cells_out,
	}

## 读档：先完整校验并构造新状态，全部通过后一次性提交；失败返回 false 且不改动现有状态。
func from_dict(d: Dictionary) -> bool:
	if not (d is Dictionary):
		return false
	if not d.has("cells") or not (d["cells"] is Array):
		return false
	if not d.has("pool") or not (d["pool"] is Dictionary):
		return false
	var new_pool := ItemPool.new()
	if not new_pool.from_dict(d["pool"]):
		return false
	var new_cells: Dictionary = {}
	var new_active: Array = []
	var seen_cells: Dictionary = {}
	var seen_items: Dictionary = {}
	for ce in d["cells"]:
		if not (ce is Dictionary):
			return false
		var cd: Dictionary = ce
		for req in ["floor", "x", "y", "kind", "dir"]:
			if not cd.has(req):
				return false
		var fv = cd["floor"]
		var xv = cd["x"]
		var yv = cd["y"]
		var kv = cd["kind"]
		var dv = cd["dir"]
		if not (fv is int or fv is float) or not (xv is int or xv is float) \
				or not (yv is int or yv is float) or not (kv is int or kv is float) \
				or not (dv is int or dv is float):
			return false
		var floor := int(fv)
		var x := int(xv)
		var y := int(yv)
		var kind := int(kv)
		var dir := int(dv)
		if kind != Protocol.TILE_BELT and kind != Protocol.TILE_SPLITTER and kind != Protocol.TILE_MERGER:
			return false
		if dir < Protocol.DIR_NORTH or dir > Protocol.DIR_WEST:
			return false
		var key := Vector3i(floor, x, y)
		if seen_cells.has(key):
			return false
		seen_cells[key] = true
		var items_in = cd.get("items", [])
		if not (items_in is Array):
			return false
		var items_arr: Array = items_in
		if items_arr.size() > SLOT_CAP:
			return false
		var items: Array = []
		var pos: Array = []
		var last_pos := -1
		for e in items_arr:
			if not (e is Dictionary):
				return false
			var ed: Dictionary = e
			if not ed.has("item"):
				return false
			var iid := int(ed["item"])
			if not new_pool.has_item(iid):
				return false
			if seen_items.has(iid):
				return false
			seen_items[iid] = true
			var p := int(ed.get("pos", 0))
			if p < 0 or p > MAX_POS_MILLI:
				return false
			if last_pos >= 0:
				if p - last_pos < MIN_GAP_MILLI:
					return false
			last_pos = p
			items.append(iid)
			pos.append(p)
		var rec := {
			"floor": floor,
			"cell": Vector2i(x, y),
			"key": key,
			"kind": kind,
			"dir": dir,
			"items": items,
			"pos": pos,
			"rr": int(cd.get("rr", 0)) & 1,
			"removed": bool(cd.get("removed", false)),
			"active": not items.is_empty(),
			"listed": not items.is_empty(),
		}
		new_cells[key] = rec
		if not items.is_empty():
			new_active.append(key)
	# 提交
	_pool = new_pool
	_cells = new_cells
	_active_list = new_active
	_order = []
	_order_dirty = true
	_tile_kinds = {}
	_cur_tick = 0
	_peek_last_event()
	return true

# ============================================================
# 事件监听（布局变更）— 与 production_system.gd 相同的 _last_event 引用追踪法
# ============================================================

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
	elif t == Protocol.EVT_FLOOR_EXPANDED:
		var p3 = e.get("payload", {})
		if p3 is Dictionary:
			_on_floor_expanded(p3)

## 楼层扩面积：S1 只把格子整体平移 (+EXPAND_BORDER, +EXPAND_BORDER) 并发 EVT_FLOOR_EXPANDED，
## 不逐格重发 TILE_PLACED，因此本模块需把该层所有带格与在途物品坐标同步平移。
func _on_floor_expanded(p: Dictionary) -> void:
	if not p.has("floor"):
		return
	var floor := int(p["floor"])
	var offset := Vector2i(EXPAND_BORDER, EXPAND_BORDER)
	var shift: Array = []
	for key in _cells.keys():
		var rec = _cells[key]
		if int(rec["floor"]) == floor:
			shift.append(rec)
	if not shift.is_empty():
		for rec in shift:
			_cells.erase(rec["key"])
		for rec in shift:
			var nc: Vector2i = (rec["cell"] as Vector2i) + offset
			rec["cell"] = nc
			rec["key"] = _key(floor, nc)
			_cells[rec["key"]] = rec
			var items: Array = rec["items"]
			var positions: Array = rec["pos"]
			for i in items.size():
				_pool.set_position(int(items[i]), floor, nc, int(positions[i]))
		# 重建活跃列表（键已变）
		_active_list.clear()
		for key in _cells.keys():
			var r2 = _cells[key]
			if bool(r2["active"]):
				r2["listed"] = true
				_active_list.append(key)
			else:
				r2["listed"] = false
		_order_dirty = true
	# 事件缓存的该层旧坐标作废（之后以 S1 Grid 查询为准）
	if not _tile_kinds.is_empty():
		var stale: Array = []
		for tk in _tile_kinds.keys():
			if (tk as Vector3i).x == floor:
				stale.append(tk)
		for tk in stale:
			_tile_kinds.erase(tk)

func _on_tile_placed(p: Dictionary) -> void:
	if not p.has("floor") or not p.has("cell"):
		return
	var floor := int(p["floor"])
	var cell := _to_cell(p["cell"])
	if cell == INVALID_CELL:
		return
	var kind := int(p.get("kind", -1))
	var dir := int(p.get("dir", Protocol.DIR_NORTH))
	if dir < Protocol.DIR_NORTH or dir > Protocol.DIR_WEST:
		dir = Protocol.DIR_NORTH
	_handle_placed(floor, cell, kind, dir)

func _on_tile_removed(p: Dictionary) -> void:
	if not p.has("floor") or not p.has("cell"):
		return
	var floor := int(p["floor"])
	var cell := _to_cell(p["cell"])
	if cell == INVALID_CELL:
		return
	_handle_removed(floor, cell)

func _handle_placed(floor: int, cell: Vector2i, kind: int, dir: int) -> void:
	var key := _key(floor, cell)
	_tile_kinds[key] = Vector2i(kind, dir)
	if _is_s2_kind(kind):
		var rec = _cells.get(key, null)
		if rec == null:
			_create_cell_record(floor, cell, kind, dir)
		else:
			var changed := false
			if bool(rec["removed"]):
				rec["removed"] = false
				changed = true
			if int(rec["kind"]) != kind or int(rec["dir"]) != dir:
				rec["kind"] = kind
				rec["dir"] = dir
				changed = true
			if changed:
				_order_dirty = true
				if not (rec["items"] as Array).is_empty():
					_set_active(rec)
		return
	# 非 S2 管理的格子：若覆盖了原有带格（防御性），原带格转为孤儿继续把物品送出去。
	var old = _cells.get(key, null)
	if old != null and not bool(old["removed"]):
		_orphan_cell(old)

func _handle_removed(floor: int, cell: Vector2i) -> void:
	var key := _key(floor, cell)
	_tile_kinds.erase(key)
	var rec = _cells.get(key, null)
	if rec != null and not bool(rec["removed"]):
		_orphan_cell(rec)

# ============================================================
# 布局查询 / 同步
# ============================================================

## S2 管理的带格类型：平面带 / 分流器 / 合流器 / 平层跨带。
func _is_s2_kind(kind: int) -> bool:
	return kind == Protocol.TILE_BELT or kind == Protocol.TILE_SPLITTER \
			or kind == Protocol.TILE_MERGER or kind == Protocol.TILE_BRIDGE_BELT

## 该带格的出口目标格：普通带/分流器/合流器 = 前方 1 格；跨带 = 锚点 + 3×方向（跨 1 格后落地出口）。
func _front_cell(rec: Dictionary) -> Vector2i:
	var cell: Vector2i = rec["cell"]
	var dir: int = int(rec["dir"])
	if int(rec["kind"]) == Protocol.TILE_BRIDGE_BELT:
		# 跨带：出口 = 落地格 + 1 格（落地格 = 锚点 + (span+1) 格，span 存在 S1 布局里）
		var grid = _get_grid()
		if grid != null and grid.has_method("get_cells"):
			var cells = grid.get_cells(int(rec["floor"]), cell)
			if cells is Array and (cells as Array).size() >= 2:
				var landing: Vector2i = cells[1]
				return landing + Protocol.DIR_VECTORS[dir]
		return cell + Protocol.DIR_VECTORS[dir] * 3
	return cell + Protocol.DIR_VECTORS[dir]

func _tile_kind_dir(floor: int, cell: Vector2i) -> Vector2i:
	# 1) S1 Grid 为主（权威布局）
	var grid = _get_grid()
	if grid != null and grid.has_method("get_kind"):
		var inb := true
		if grid.has_method("in_bounds"):
			var r = grid.in_bounds(floor, cell)
			inb = bool(r) if r != null else false
		if inb:
			var k: int = int(grid.get_kind(floor, cell))
			if k != Protocol.TILE_EMPTY:
				# 跨带的落地格属于同一条跨带（锚点在 2 格之后）：不是入口，按空格处理
				if k == Protocol.TILE_BRIDGE_BELT and grid.has_method("get_anchor"):
					var anc = grid.get_anchor(floor, cell)
					if anc != null and anc != cell:
						return Vector2i(Protocol.TILE_EMPTY, Protocol.DIR_NONE)
				var d: int = Protocol.DIR_NONE
				if grid.has_method("get_dir"):
					var rd = grid.get_dir(floor, cell)
					if rd != null:
						d = int(rd)
				return Vector2i(k, d)
	# 2) Grid 为空/缺失时，退回事件缓存（兼容只用事件驱动布局的测试）。
	var cached = _tile_kinds.get(_key(floor, cell), null)
	if cached is Vector2i:
		return cached
	return Vector2i(Protocol.TILE_EMPTY, Protocol.DIR_NONE)

func _sync_from_grid() -> void:
	var grid = _get_grid()
	if grid == null:
		return
	if not grid.has_method("get_floor_count") or not grid.has_method("get_floor_size") \
			or not grid.has_method("get_kind"):
		return
	var fc: int = int(grid.get_floor_count())
	var seen: Dictionary = {}
	for f in fc:
		var size: Vector2i = grid.get_floor_size(f)
		for y in size.y:
			for x in size.x:
				var cell := Vector2i(x, y)
				var k: int = int(grid.get_kind(f, cell))
				if not _is_s2_kind(k):
					continue
				if k == Protocol.TILE_BRIDGE_BELT and grid.has_method("get_anchor"):
					var anc = grid.get_anchor(f, cell)
					if anc != null and anc != cell:
						continue
				var d: int = 0
				if grid.has_method("get_dir"):
					var rd = grid.get_dir(f, cell)
					if rd != null:
						d = int(rd)
				if d < Protocol.DIR_NORTH or d > Protocol.DIR_WEST:
					d = Protocol.DIR_NORTH
				var key := _key(f, cell)
				seen[key] = true
				var rec = _cells.get(key, null)
				if rec == null:
					_create_cell_record(f, cell, k, d)
				else:
					var changed := false
					if bool(rec["removed"]):
						rec["removed"] = false
						changed = true
					if int(rec["kind"]) != k or int(rec["dir"]) != d:
						rec["kind"] = k
						rec["dir"] = d
						changed = true
					if changed:
						_order_dirty = true
						if not (rec["items"] as Array).is_empty():
							_set_active(rec)
			# end x
		# end y
	# 网格里已不存在的带格 → 孤儿（保留在途物品）
	var keys: Array = _cells.keys()
	for key in keys:
		if not seen.has(key):
			var rec2 = _cells.get(key, null)
			if rec2 != null and not bool(rec2["removed"]):
				_orphan_cell(rec2)

# ============================================================
# 格子记录 / 活跃集合 / 拓扑顺序
# ============================================================

func _create_cell_record(floor: int, cell: Vector2i, kind: int, dir: int) -> Dictionary:
	var key := _key(floor, cell)
	var rec := {
		"floor": floor,
		"cell": cell,
		"key": key,
		"kind": kind,
		"dir": dir,
		"items": [],
		"pos": [],
		"rr": 0,
		"removed": false,
		"active": false,
		"listed": false,
	}
	_cells[key] = rec
	_order_dirty = true
	return rec

func _ensure_cell(floor: int, cell: Vector2i, kind: int, dir: int) -> Dictionary:
	if not _is_s2_kind(kind):
		return {}
	var key := _key(floor, cell)
	var rec = _cells.get(key, null)
	if rec != null:
		if bool(rec["removed"]):
			rec["removed"] = false
			rec["kind"] = kind
			rec["dir"] = dir
			_order_dirty = true
			if not (rec["items"] as Array).is_empty():
				_set_active(rec)
		return rec
	return _create_cell_record(floor, cell, kind, dir)

func _set_active(rec: Dictionary) -> void:
	if bool(rec["active"]):
		return
	rec["active"] = true
	# listed 标记：停用后条目可暂留在 _active_list 中（由 _rebuild_order 惰性清理），
	# 重新激活时若条目仍在列表里就不重复追加。
	if not bool(rec.get("listed", false)):
		rec["listed"] = true
		_active_list.append(rec["key"])
	_order_dirty = true

func _deactivate_if_empty(rec: Dictionary) -> void:
	if not (rec["items"] as Array).is_empty():
		return
	if bool(rec["active"]):
		rec["active"] = false
		_order_dirty = true
	if bool(rec["removed"]):
		_cells.erase(rec["key"])

func _orphan_cell(rec: Dictionary) -> void:
	if bool(rec["removed"]):
		return
	rec["removed"] = true
	_order_dirty = true
	if (rec["items"] as Array).is_empty():
		rec["active"] = false
		_cells.erase(rec["key"])

## 该格的直接下游格 key（同层；front，分流器另有 right）。
func _next_cell_keys(rec: Dictionary) -> Array:
	var floor: int = int(rec["floor"])
	var cell: Vector2i = rec["cell"]
	var dir: int = int(rec["dir"])
	var out: Array = []
	if dir < Protocol.DIR_NORTH or dir > Protocol.DIR_WEST:
		return out
	var f: Vector2i = _front_cell(rec)
	out.append(Vector3i(floor, f.x, f.y))
	if int(rec["kind"]) == Protocol.TILE_SPLITTER:
		var r: Vector2i = cell + Protocol.DIR_VECTORS[(dir + 1) % 4]
		out.append(Vector3i(floor, r.x, r.y))
	return out

## 下游→上游拓扑排序（Kahn）；环路剩余格按 active 顺序追加（moved_tick 守卫防重复推进）。
func _rebuild_order() -> void:
	_order_dirty = false
	_order.clear()
	var active: Array = []
	var seen: Dictionary = {}
	var i := 0
	while i < _active_list.size():
		var k = _active_list[i]
		var rec = _cells.get(k, null)
		if rec == null or not bool(rec["active"]) or seen.has(k):
			if rec != null and not bool(rec["active"]):
				rec["listed"] = false
			_active_list.remove_at(i)
			continue
		seen[k] = true
		active.append(rec)
		i += 1
	if active.is_empty():
		return
	var outdeg: Dictionary = {}
	var preds: Dictionary = {}
	for rec in active:
		outdeg[rec["key"]] = 0
	for rec in active:
		if bool(rec["removed"]):
			continue
		var nexts := _next_cell_keys(rec)
		for nk in nexts:
			var nrec = _cells.get(nk, null)
			if nrec == null or bool(nrec["removed"]) or not bool(nrec["active"]):
				continue
			outdeg[rec["key"]] = int(outdeg[rec["key"]]) + 1
			var plist = preds.get(nk, null)
			if plist == null:
				plist = []
				preds[nk] = plist
			(plist as Array).append(rec["key"])
	var queue: Array = []
	for rec in active:
		if int(outdeg[rec["key"]]) == 0:
			queue.append(rec["key"])
	var qi := 0
	while qi < queue.size():
		var k2 = queue[qi]
		qi += 1
		var r2 = _cells.get(k2, null)
		if r2 == null:
			continue
		_order.append(r2)
		var pl = preds.get(k2, null)
		if pl != null:
			for pk in pl:
				if not outdeg.has(pk):
					continue
				outdeg[pk] = int(outdeg[pk]) - 1
				if int(outdeg[pk]) == 0:
					queue.append(pk)
	if _order.size() < active.size():
		for rec in active:
			if int(outdeg.get(rec["key"], 0)) > 0:
				_order.append(rec)

# ============================================================
# 每 tick 推进
# ============================================================

func _step_cell(rec: Dictionary) -> void:
	var items: Array = rec["items"]
	if items.is_empty():
		_deactivate_if_empty(rec)
		return
	var pos: Array = rec["pos"]
	var limit := 1000000
	var i: int = items.size() - 1
	while i >= 0:
		var id: int = int(items[i])
		var p: int = int(pos[i])
		if _pool.get_moved_tick(id) == _cur_tick:
			# 本 tick 已推进过（环路/乱序防御）：原地占位，作为后方物品的限位。
			limit = p
			i -= 1
			continue
		var np: int = p + SPEED_MILLI_PER_TICK
		if i == items.size() - 1:
			# 队首（出口方向最前）：到达格尾则尝试交给下一格。
			if np >= CELL_MILLI:
				if _try_exit(rec, id, np - CELL_MILLI):
					i -= 1
					continue
				if np > MAX_POS_MILLI:
					np = MAX_POS_MILLI
		else:
			var maxp: int = limit - MIN_GAP_MILLI
			if np > maxp:
				np = maxp
			if np < p:
				np = p
		pos[i] = np
		_pool.advance_in_cell(id, np, _cur_tick)
		limit = np
		i -= 1

## 队首物品到达格尾：按格子类型/方向尝试投递；成功返回 true。
func _try_exit(rec: Dictionary, item_id: int, carry: int) -> bool:
	var floor: int = int(rec["floor"])
	var cell: Vector2i = rec["cell"]
	var dir: int = int(rec["dir"])
	if dir < Protocol.DIR_NORTH or dir > Protocol.DIR_WEST:
		return false
	if bool(rec["removed"]):
		# 孤儿格（原带格已被拆除）：只按旧方向继续把物品送出去。
		return _deliver_to(rec, floor, _front_cell(rec), item_id, carry)
	var kind: int = int(rec["kind"])
	if kind == Protocol.TILE_SPLITTER:
		var out0: Vector2i = cell + Protocol.DIR_VECTORS[dir]
		var out1: Vector2i = cell + Protocol.DIR_VECTORS[(dir + 1) % 4]
		var rr: int = int(rec["rr"]) & 1
		if rr == 0:
			if _deliver_to(rec, floor, out0, item_id, carry):
				rec["rr"] = 1
				return true
			if _deliver_to(rec, floor, out1, item_id, carry):
				rec["rr"] = 0  # 实际送出端口 1（备用）→ 下次仍优先端口 0
				return true
		else:
			if _deliver_to(rec, floor, out1, item_id, carry):
				rec["rr"] = 0
				return true
			if _deliver_to(rec, floor, out0, item_id, carry):
				rec["rr"] = 0
				return true
		return false
	# TILE_BELT / TILE_MERGER / TILE_BRIDGE_BELT：单输出 front（跨带跨 3 格）
	return _deliver_to(rec, floor, _front_cell(rec), item_id, carry)

## 把 src_rec 的队首物品尝试交给 (floor, target_cell)。成功时从源格移除并更新物品池/事件。
func _deliver_to(src_rec: Dictionary, floor: int, target_cell: Vector2i, item_id: int, carry: int) -> bool:
	var target_key := _key(floor, target_cell)
	var trec = _cells.get(target_key, null)
	if trec != null and bool(trec["removed"]):
		trec = null  # 已拆除的孤儿带格不能作为接收方
	if trec != null:
		return _finish_internal(src_rec, trec, floor, target_cell, item_id, carry)
	# 非 S2 带格（或尚未登记的带格）→ 看布局
	var info := _tile_kind_dir(floor, target_cell)
	var kind: int = info.x
	if _is_s2_kind(kind):
		var trec2 = _ensure_cell(floor, target_cell, kind, info.y)
		if trec2 == null or bool(trec2["removed"]):
			return false
		return _finish_internal(src_rec, trec2, floor, target_cell, item_id, carry)
	var delivered := false
	if kind == Protocol.TILE_VERTICAL_BELT:
		delivered = _deliver_external(RECEIVER_VERTICAL, "try_accept", floor, target_cell, item_id)
	elif kind == Protocol.TILE_MACHINE:
		# S4 机器入口约定：try_accept_input(floor, cell, item_id) 的 cell = 机器自身所在格
		# （本模块的带格正是位于机器「后」相邻格、朝前送入机器格）。
		delivered = _deliver_external(RECEIVER_PRODUCTION, "try_accept_input", floor, target_cell, item_id)
	elif kind == Protocol.TILE_SHELF:
		delivered = _deliver_external(RECEIVER_RETAIL, "try_accept", floor, target_cell, item_id)
	elif kind == Protocol.TILE_SHOP:
		# 店铺收货：S7 专用接口 try_accept_shop；测试桩只实现 try_accept 时回退兼容。
		delivered = _deliver_external(RECEIVER_RETAIL, "try_accept_shop", floor, target_cell, item_id)
		if not delivered:
			delivered = _deliver_external(RECEIVER_RETAIL, "try_accept", floor, target_cell, item_id)
	elif kind == Protocol.TILE_RECYCLE_SCRAP or kind == Protocol.TILE_RECYCLE_CASH:
		delivered = _deliver_external(RECEIVER_RECYCLE, "try_accept", floor, target_cell, item_id)
	else:
		return false
	if not delivered:
		return false
	var src_floor: int = int(src_rec["floor"])
	var src_cell: Vector2i = src_rec["cell"]
	_remove_front_item(src_rec)
	# S3/S5/S7 接受后物品仍在 ItemPool：位置更新为目标格；S4 接受时已 destroy，此调用为无害 no-op。
	_pool.set_position(item_id, floor, target_cell, 0)
	_emit_moved(item_id, src_floor, src_cell, floor, target_cell, 0)
	return true

func _finish_internal(src_rec: Dictionary, trec: Dictionary, floor: int, target_cell: Vector2i, item_id: int, carry: int) -> bool:
	var ok := false
	if int(trec["kind"]) == Protocol.TILE_MERGER:
		ok = _merger_try_enter(trec, src_rec, item_id, carry)
	else:
		ok = _cell_try_enter(trec, item_id, carry)
	if not ok:
		return false
	var src_floor: int = int(src_rec["floor"])
	var src_cell: Vector2i = src_rec["cell"]
	_remove_front_item(src_rec)
	_pool.place_in_cell(item_id, floor, target_cell, carry, _cur_tick)
	_emit_moved(item_id, src_floor, src_cell, floor, target_cell, carry)
	return true

func _remove_front_item(rec: Dictionary) -> void:
	var items: Array = rec["items"]
	var pos: Array = rec["pos"]
	if not items.is_empty():
		items.pop_back()
		pos.pop_back()
	_deactivate_if_empty(rec)

## 入口是否能放入一个位于 pos_milli 的物品（槽位未满 + 与队尾间距 >= 250）。
func _cell_can_enter(rec: Dictionary, enter_pos: int) -> bool:
	if bool(rec["removed"]):
		return false
	var items: Array = rec["items"]
	if items.size() >= SLOT_CAP:
		return false
	if items.is_empty():
		return true
	var pos: Array = rec["pos"]
	return int(pos[0]) - enter_pos >= MIN_GAP_MILLI

func _cell_try_enter(rec: Dictionary, item_id: int, enter_pos: int) -> bool:
	if not _cell_can_enter(rec, enter_pos):
		return false
	var items: Array = rec["items"]
	var pos: Array = rec["pos"]
	items.insert(0, item_id)
	pos.insert(0, enter_pos)
	_set_active(rec)
	return true

## 合流器接收：按输入端口（0=back，1=right 侧）轮询交替；仅当偏好端口本 tick 确有物品可送达时才让位。
func _merger_try_enter(rec: Dictionary, src_rec: Dictionary, item_id: int, enter_pos: int) -> bool:
	if not _cell_can_enter(rec, enter_pos):
		return false
	var port := _merger_source_port(rec, src_rec)
	var rr: int = int(rec["rr"]) & 1
	if port >= 0 and port != rr:
		if _merger_port_ready(rec, rr):
			return false
	var items: Array = rec["items"]
	var pos: Array = rec["pos"]
	items.insert(0, item_id)
	pos.insert(0, enter_pos)
	if port >= 0:
		rec["rr"] = 1 - port
	else:
		rec["rr"] = 1 - rr
	_set_active(rec)
	return true

func _merger_source_port(rec: Dictionary, src_rec: Dictionary) -> int:
	if int(src_rec["floor"]) != int(rec["floor"]):
		return -1
	var cell: Vector2i = rec["cell"]
	var dir: int = int(rec["dir"])
	var sdir: int = int(src_rec["dir"])
	if sdir < Protocol.DIR_NORTH or sdir > Protocol.DIR_WEST:
		return -1
	# 按来源的出口格判断（跨带跨 3 格，普通带/分流器 1 格）
	if _front_cell(src_rec) != cell:
		return -1
	if sdir == dir:
		return 0
	if sdir == (dir + 3) % 4:
		return 1
	return -1

## 合流器偏好输入端口的上游带格本 tick 是否确实有一个物品将到达格尾并送往本合流器。
func _merger_port_ready(rec: Dictionary, port: int) -> bool:
	var floor: int = int(rec["floor"])
	var cell: Vector2i = rec["cell"]
	var dir: int = int(rec["dir"])
	# 上游可能在 1 格外（普通带 / 分流器）或更远处（跨带：锚点 + (span+2)×dir = 本合流器，span 最长 12）
	var step: Vector2i
	if port == 0:
		step = Protocol.DIR_VECTORS[dir]
	else:
		step = -Protocol.DIR_VECTORS[(dir + 1) % 4]
	var nrec = null
	for dist in range(1, 16):
		var cand = _cells.get(_key(floor, cell - step * dist), null)
		if cand == null:
			continue
		if _outputs_include(cand, rec["key"]):
			nrec = cand
			break
	if nrec == null:
		return false
	var items: Array = nrec["items"]
	if items.is_empty():
		return false
	var last := items.size() - 1
	# 只按位置判断：队首已到格尾（本 tick 会/已尝试交付）。即使它本 tick 已尝试过但被入口
	# 间距挡下（停在 999），仍视为「偏好端口待发」，让另一端口让位，避免小 carry 插队破坏轮询。
	var fpos: int = int((nrec["pos"] as Array)[last])
	if fpos + SPEED_MILLI_PER_TICK < CELL_MILLI:
		return false
	return _outputs_include(nrec, rec["key"])

func _outputs_include(nrec: Dictionary, target_key: Vector3i) -> bool:
	var dir: int = int(nrec["dir"])
	if dir < Protocol.DIR_NORTH or dir > Protocol.DIR_WEST:
		return false
	var floor: int = int(nrec["floor"])
	var cell: Vector2i = nrec["cell"]
	var f: Vector2i = _front_cell(nrec)
	if _key(floor, f) == target_key:
		return true
	if int(nrec["kind"]) == Protocol.TILE_SPLITTER:
		var r: Vector2i = cell + Protocol.DIR_VECTORS[(dir + 1) % 4]
		if _key(floor, r) == target_key:
			return true
	return false

func _deliver_external(system_id: String, method: String, floor: int, cell: Vector2i, item_id: int) -> bool:
	if _world == null:
		return false
	var s = _get_system(system_id)
	if s == null:
		return false
	if not (s is Object) or not s.has_method(method):
		return false
	var r = s.call(method, floor, cell, item_id)
	if r == null:
		return false
	return bool(r)

func _emit_moved(item_id: int, from_floor: int, from_cell: Vector2i, to_floor: int, to_cell: Vector2i, pos_milli: int) -> void:
	if _world == null or _world.events == null:
		return
	_world.events.emit(Protocol.EVT_ITEM_MOVED, {
		"item": item_id,
		"from_floor": from_floor,
		"from_cell": from_cell,
		"to_floor": to_floor,
		"to_cell": to_cell,
		"pos_milli": pos_milli,
	})

# ============================================================
# 工具
# ============================================================

func _item_on_belt(item_id: int) -> bool:
	var pf := _pool.get_floor(item_id)
	if pf < 0:
		return false
	var rec = _cells.get(_key(pf, _pool.get_cell(item_id)), null)
	if rec == null:
		return false
	return (rec["items"] as Array).has(item_id)

func _get_system(system_id: String):
	if _world == null:
		return null
	if not _world.has_method("get_system"):
		return null
	return _world.get_system(system_id)

func _get_grid():
	return _get_system("S1_grid")

func _key(floor: int, cell: Vector2i) -> Vector3i:
	return Vector3i(floor, cell.x, cell.y)

func _key_less(a: Vector3i, b: Vector3i) -> bool:
	if a.x != b.x:
		return a.x < b.x
	if a.y != b.y:
		return a.y < b.y
	return a.z < b.z

func _to_cell(v) -> Vector2i:
	if v is Vector2i:
		return v
	if v is Vector2:
		return Vector2i(int(round(v.x)), int(round(v.y)))
	if v is Array and (v as Array).size() >= 2:
		return Vector2i(int(v[0]), int(v[1]))
	if v is PackedInt32Array and (v as PackedInt32Array).size() >= 2:
		return Vector2i(int(v[0]), int(v[1]))
	if v is Dictionary and (v as Dictionary).has("x") and (v as Dictionary).has("y"):
		return Vector2i(int(v["x"]), int(v["y"]))
	return INVALID_CELL
