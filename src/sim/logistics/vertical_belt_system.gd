extends "res://src/sim/system_base.gd"
## S3 VerticalBelt — 垂直传送带（提升带）。
##
## 几何模型：
##   - 每段对应 S1 布局中的一个 TILE_VERTICAL_BELT 格 (floor, cell)，方向为 VERT_UP / VERT_DOWN。
##   - 入口恒为格子自身所在层 floor；出口层 exit_floor = floor + 1（UP）或 floor - 1（DOWN）。
##   - 即：VERT_UP 连接 (f, c) 与 (f+1, c)，物品在 (f, c) 进入、从 (f+1, c) 出来；
##         VERT_DOWN 连接 (f, c) 与 (f-1, c)，物品在 (f, c) 进入、从 (f-1, c) 出来。
##   - 同坐标逐层叠放同向垂直带即形成竖井：到达出口层后优先交给同坐标同向的下一段垂直带继续。
##
## 载具参数（整数定点）：
##   - 每段容量 4 槽（SLOT_CAP），槽间距 250 毫格（SPACING_MILLI = 0.25 格）。
##   - 速度 200 毫格/tick（10 tick/秒 → 2 格/秒），1 层 = 1000 毫格，满速 5 tick 走完一层。
##   - pos_milli 沿“入口→出口”方向从 0 递增；到达 1000（POS_EXIT）时尝试交接给对面同坐标接收方。
##     对外报告（池内物品 / 事件 / get_vertical_items）的位置钳制在 0..999。
##
## 回压：出口接收方拒收时队首停在 POS_EXIT，后续物品按 250 毫格间距依次顶停；
##       入口侧要求物品数 < 4 且队尾位置 >= 250（入口槽位空闲）才接收；不丢失、不销毁物品。
##
## 出口交接顺序（对面同坐标 (exit_floor, cell)）：
##   1. 垂直带同向继续：本模块在 (exit_floor, cell) 的同向垂直带段；
##   2. S2_belt.try_accept(exit_floor, cell, item_id)      （平面带 / 分流器 / 合流器）；
##   3. S4_production.try_accept_input(exit_floor, cell, item_id)（机器入口）；
##   4. S7_retail.try_accept(exit_floor, cell, item_id)    （货架）；
##   5. S5_recycle.try_accept(exit_floor, cell, item_id)   （回收设施）。
##   对方为 null、不是 Object、无该方法或返回 null/false 时安全跳过。
##   出口格本身不是接收方（对应格：空或垂直带，只能放垂直带）时，再按 2–5 的顺序尝试出口层相邻四格
##   （N/E/S/W），把物品接到竖井旁边的平面带 / 机器 / 货架 / 回收设施上。
##
## ItemPool：通过 world.get_system("S2_belt") 惰性获取，调用 create/get_item/destroy/transform 等由
##   其他系统完成；本模块仅调用 get_item 校验物品并回写物品的 floor/cell/pos_milli 位置字段。
##   S2 尚未落地（无该模块或无 get_item）时不崩溃：仍可接收并搬运物品。
##
## 布局事件：不 drain world.events，按 production_system.gd 的 _last_event 引用追踪法增量处理
##   EVT_TILE_PLACED（放置 / 旋转）、EVT_TILE_REMOVED、EVT_FLOOR_EXPANDED（扩面积时坐标 +2,+2）。
##   事件队列被 view drain 换成新数组后自动从新数组头部重新扫描（处理函数按格 upsert，幂等）。
##
## 事件：EVT_ITEM_MOVED {item, floor, cell, vertical_dir, pos_milli}
##   仅在物品到达出口并成功交接（跨层 / 交给下一段竖井或对面接收方）时发出；
##   floor/cell 为本段垂直带所在格，pos_milli 为出口处位置（999）。
##
## 存档：to_dict() -> {version, segments: [{floor, x, y, dir, items: [{item, pos}]}]}，
##   items 按队首（靠近出口）→ 队尾排列；from_dict 先完整校验再一次性提交，失败不留半截状态。

const Protocol = preload("res://src/core/protocol.gd")

const MODULE_ID := "S3_vertical_belt"

## 每段槽位容量（v1：4）。
const SLOT_CAP := 4
## 速度：200 毫格/tick = 2 格/秒（10 tick/秒）。
const SPEED_MILLI := 200
## 槽间距 0.25 格。
const SPACING_MILLI := 250
## 一层段长（毫格）；队首到达该位置即尝试出口交接。
const POS_EXIT := 1000
## 对外报告的位置上限（0..999）。
const POS_MILLI_MAX := 999
const SAVE_VERSION := 1
## 与 S1 GridLayout.EXPAND_BORDER 保持一致（扩面积向四周各扩 2 格）。
const EXPAND_BORDER := 2

## 出口交接给其它系统的顺序与方法名（先垂直带同向，再按此表）。
const DELIVERY := [
	{"id": "S2_belt", "method": "try_accept"},
	{"id": "S4_production", "method": "try_accept_input"},
	{"id": "S7_retail", "method": "try_accept"},
	{"id": "S5_recycle", "method": "try_accept"},
]

const INVALID_CELL := Vector2i(-999999, -999999)

var _world = null
## Vector3i(floor, x, y) -> 段记录
## {floor: int, cell: Vector2i, dir: int, items: Array[Dictionary{item:int, pos:int}], blocked: bool}
## items 按队首（靠近出口、pos 最大）→ 队尾（靠近入口）排序。
var _records: Dictionary = {}
var _step_order: Array = []      # Array[Dictionary]，下游→上游推进顺序（与 _records 共享引用）
var _order_dirty: bool = false
var _last_event = null           # world.events 队列中已处理到的最后一个事件（引用）

# ============================================================
# 契约
# ============================================================

func module_id() -> String:
	return MODULE_ID

func setup(world) -> void:
	_world = world
	_records = {}
	_step_order = []
	_order_dirty = false
	_peek_last_event()

## 每个 tick：先增量应用布局事件，再按“下游段在前”的顺序推进各段。
## 这样新交接进下一段的物品不会在同一个 tick 里被再推进一次（每个物品每 tick 最多前进一次）。
func step(_tick: int) -> void:
	_listen_events()
	if _order_dirty:
		_rebuild_order()
	if _step_order.is_empty():
		return
	for rec in _step_order:
		_step_record(rec)

## S3 没有专有命令；布局由 S1 的 EVT_TILE_PLACED / EVT_TILE_REMOVED 通知。
func handle_command(_type: StringName, _payload: Dictionary) -> bool:
	return false

# ============================================================
# 公开接口
# ============================================================

## 入口：把物品塞进 (floor, cell) 处的垂直带入口。
## 条件：该格有垂直带、物品数 < 4、入口槽位空闲（队尾位置 >= 250 或为空）。
func try_accept(floor: int, cell: Vector2i, item_id: int) -> bool:
	_listen_events()
	if item_id <= 0:
		return false
	var rec = _records.get(_key(floor, cell), null)
	if rec == null:
		return false
	var pool = _get_pool()
	if pool != null and pool.has_method("get_item"):
		var it = pool.get_item(item_id)
		if not (it is Dictionary) or (it as Dictionary).is_empty():
			return false
	return _accept_record(rec, item_id)

## 当前是否还能再接收 1 个物品。
func has_space(floor: int, cell: Vector2i) -> bool:
	_listen_events()
	var rec = _records.get(_key(floor, cell), null)
	if rec == null:
		return false
	return _record_has_space(rec)

## 当前在途物品占用的槽位数（0..4）；该格没有垂直带返回 0。
func get_slot_count(floor: int, cell: Vector2i) -> int:
	_listen_events()
	var rec = _records.get(_key(floor, cell), null)
	if rec == null:
		return 0
	return (rec["items"] as Array).size()

## 该格垂直带的槽位容量（v1 = 4）；该格没有垂直带返回 0。
func get_capacity(floor: int, cell: Vector2i) -> int:
	_listen_events()
	if not _records.has(_key(floor, cell)):
		return 0
	return SLOT_CAP

## 该格是否有垂直带（按布局事件登记）。
func has_vertical_belt(floor: int, cell: Vector2i) -> bool:
	_listen_events()
	return _records.has(_key(floor, cell))

## 俯视/剖面表现查询：返回 (floor, cell) 处垂直带段的在途物品与方向；无垂直带返回 {}。
## 返回字段：
##   floor, cell, dir, vertical_dir（VERT_UP/VERT_DOWN）, exit_floor,
##   count（在途数量）, capacity（4）, speed_milli（200）, blocked（出口是否被堵）,
##   items（队首→队尾：[{item, pos_milli}]，pos_milli ∈ 0..999）。
func get_vertical_items(floor: int, cell: Vector2i) -> Dictionary:
	_listen_events()
	var rec = _records.get(_key(floor, cell), null)
	if rec == null:
		return {}
	var dir: int = int(rec["dir"])
	var items: Array = rec["items"]
	var out_items: Array = []
	for e in items:
		out_items.append({
			"item": int(e["item"]),
			"pos_milli": mini(int(e["pos"]), POS_MILLI_MAX),
		})
	return {
		"floor": int(rec["floor"]),
		"cell": cell,
		"dir": dir,
		"vertical_dir": dir,
		"exit_floor": int(rec["floor"]) + _dir_delta(dir),
		"count": items.size(),
		"capacity": SLOT_CAP,
		"speed_milli": SPEED_MILLI,
		"blocked": bool(rec.get("blocked", false)),
		"items": out_items,
	}

## 可选：按 S1 布局全量对账（登记/移除/更新方向）。正常情况下事件监听已足够。
func sync_layout() -> void:
	var grid = _get_grid()
	if grid == null or not grid.has_method("get_floor_count") \
			or not grid.has_method("get_floor_size") or not grid.has_method("get_kind"):
		return
	var seen := {}
	var fc := int(grid.get_floor_count())
	for f in fc:
		var size: Vector2i = grid.get_floor_size(f)
		for y in size.y:
			for x in size.x:
				var c := Vector2i(x, y)
				if int(grid.get_kind(f, c)) != Protocol.TILE_VERTICAL_BELT:
					continue
				var d := Protocol.VERT_UP
				if grid.has_method("get_dir"):
					d = int(grid.get_dir(f, c))
				if d != Protocol.VERT_UP and d != Protocol.VERT_DOWN:
					continue
				var key := _key(f, c)
				seen[key] = true
				var rec = _records.get(key, null)
				if rec != null:
					if int(rec["dir"]) != d:
						rec["dir"] = d
						_order_dirty = true
				else:
					_records[key] = _make_record(f, c, d)
					_order_dirty = true
	var existing := _records.keys()
	for key in existing:
		if not seen.has(key):
			var rec2: Dictionary = _records[key]
			_records.erase(key)
			_order_dirty = true
			_evict_items(rec2)

# ============================================================
# 存档
# ============================================================

func to_dict() -> Dictionary:
	var keys := _records.keys()
	keys.sort_custom(_cmp_key_asc)
	var segs: Array = []
	for key in keys:
		var rec: Dictionary = _records[key]
		var c: Vector2i = rec["cell"]
		var its: Array = []
		for e in rec["items"]:
			its.append({"item": int(e["item"]), "pos": int(e["pos"])})
		segs.append({
			"floor": int(rec["floor"]),
			"x": c.x,
			"y": c.y,
			"dir": int(rec["dir"]),
			"items": its,
		})
	return {"version": SAVE_VERSION, "segments": segs}

func from_dict(d: Dictionary) -> bool:
	if not (d is Dictionary):
		return false
	if not d.has("segments") or not (d["segments"] is Array):
		return false
	var new_records := {}
	var seen_items := {}
	for s_var in d["segments"]:
		if not (s_var is Dictionary):
			return false
		var s: Dictionary = s_var
		for req in ["floor", "x", "y", "dir", "items"]:
			if not s.has(req):
				return false
		var floor_v = _as_strict_int(s["floor"])
		var x_v = _as_strict_int(s["x"])
		var y_v = _as_strict_int(s["y"])
		var dir_v = _as_strict_int(s["dir"])
		if floor_v == null or x_v == null or y_v == null or dir_v == null:
			return false
		var floor: int = int(floor_v)
		var cx: int = int(x_v)
		var cy: int = int(y_v)
		var dir: int = int(dir_v)
		if floor < 0 or cx < 0 or cy < 0:
			return false
		if dir != Protocol.VERT_UP and dir != Protocol.VERT_DOWN:
			return false
		if not (s["items"] is Array):
			return false
		var raw_items: Array = s["items"]
		if raw_items.size() > SLOT_CAP:
			return false
		var cell := Vector2i(cx, cy)
		var key := _key(floor, cell)
		if new_records.has(key):
			return false
		var parsed_items: Array = []
		var prev_pos := -1
		for ie in raw_items:
			if not (ie is Dictionary):
				return false
			if not ie.has("item") or not ie.has("pos"):
				return false
			var iid_v = _as_strict_int(ie["item"])
			var ipos_v = _as_strict_int(ie["pos"])
			if iid_v == null or ipos_v == null:
				return false
			var iid: int = int(iid_v)
			var ipos: int = int(ipos_v)
			if iid <= 0 or ipos < 0 or ipos > POS_EXIT:
				return false
			if seen_items.has(iid):
				return false
			# 队首→队尾位置非递增，且相邻至少相隔 1 个槽间距（250 毫格）
			if prev_pos >= 0 and ipos > prev_pos - SPACING_MILLI:
				return false
			prev_pos = ipos
			seen_items[iid] = true
			parsed_items.append({"item": iid, "pos": ipos})
		var rec := _make_record(floor, cell, dir)
		rec["items"] = parsed_items
		rec["blocked"] = false
		new_records[key] = rec
	# 全部校验通过后再一次性替换状态
	_records = new_records
	_step_order = []
	_order_dirty = true
	_peek_last_event()
	return true

# ============================================================
# 布局事件监听（不 drain；引用追踪，兼容 view drain 换新数组）
# ============================================================

func _peek_last_event() -> void:
	_last_event = null
	if _world == null:
		return
	var evq = _world.get("events")
	if evq == null:
		return
	var items = evq.get("_items")
	if items is Array and items.size() > 0:
		_last_event = items[items.size() - 1]

func _listen_events() -> void:
	if _world == null:
		return
	var evq = _world.get("events")
	if evq == null:
		return
	var items = evq.get("_items")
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

func _on_tile_placed(p: Dictionary) -> void:
	if int(p.get("kind", -1)) != Protocol.TILE_VERTICAL_BELT:
		return
	if not p.has("floor") or not p.has("cell"):
		return
	var floor := int(p["floor"])
	var cell = _to_cell(p["cell"])
	if cell == INVALID_CELL:
		return
	var dir := int(p.get("dir", -1))
	if dir != Protocol.VERT_UP and dir != Protocol.VERT_DOWN:
		return
	var key := _key(floor, cell)
	var rec = _records.get(key, null)
	if rec != null:
		# 旋转：同一格重新发出 TILE_PLACED。更新方向，在途物品保留（继续沿新方向走向出口）。
		if int(rec["dir"]) != dir:
			rec["dir"] = dir
			_order_dirty = true
		return
	_records[key] = _make_record(floor, cell, dir)
	_order_dirty = true

func _on_tile_removed(p: Dictionary) -> void:
	if p.has("kind") and int(p["kind"]) != Protocol.TILE_VERTICAL_BELT:
		return
	if not p.has("floor") or not p.has("cell"):
		return
	var floor := int(p["floor"])
	var cell = _to_cell(p["cell"])
	if cell == INVALID_CELL:
		return
	var key := _key(floor, cell)
	var rec = _records.get(key, null)
	if rec == null:
		return
	_records.erase(key)
	_order_dirty = true
	_evict_items(rec)

func _on_floor_expanded(p: Dictionary) -> void:
	if not p.has("floor"):
		return
	var floor := int(p["floor"])
	var new_records := {}
	var changed := false
	for key in _records.keys():
		var rec: Dictionary = _records[key]
		if int(rec["floor"]) == floor:
			var c: Vector2i = rec["cell"]
			rec["cell"] = Vector2i(c.x + EXPAND_BORDER, c.y + EXPAND_BORDER)
			changed = true
		new_records[_key(int(rec["floor"]), rec["cell"])] = rec
	if changed:
		_records = new_records
		_order_dirty = true

# ============================================================
# 每 tick 推进
# ============================================================

func _step_record(rec: Dictionary) -> void:
	var items: Array = rec["items"]
	if items.is_empty():
		rec["blocked"] = false
		return
	var floor: int = int(rec["floor"])
	var cell: Vector2i = rec["cell"]
	var dir: int = int(rec["dir"])
	var exit_floor: int = floor + _dir_delta(dir)
	var limit: int = POS_EXIT
	var kept: Array = []
	var front_blocked := false
	var n := items.size()
	for i in n:
		var e: Dictionary = items[i]
		var item_id: int = int(e["item"])
		var pos: int = int(e["pos"])
		var target: int = pos + SPEED_MILLI
		if target > limit:
			target = limit
		if target < pos:
			target = pos
		if i == 0 and target >= POS_EXIT:
			# 队首到达出口：尝试交接给对面同坐标接收方
			if _deliver(rec, exit_floor, item_id):
				_emit_moved(item_id, floor, cell, dir)
				# 本物品离带；后续物品的限位仍以出口为基准保持 1 个间距
				limit = POS_EXIT - SPACING_MILLI
				continue
			# 出口被堵：停在出口等待（回压）
			target = POS_EXIT
			front_blocked = true
		e["pos"] = target
		limit = target - SPACING_MILLI
		kept.append(e)
		_write_pool_pos(item_id, floor, cell, mini(target, POS_MILLI_MAX))
	rec["items"] = kept
	if kept.is_empty():
		rec["blocked"] = false
	else:
		rec["blocked"] = front_blocked

func _accept_record(rec: Dictionary, item_id: int) -> bool:
	var items: Array = rec["items"]
	if items.size() >= SLOT_CAP:
		return false
	if not items.is_empty():
		var back: Dictionary = items[items.size() - 1]
		if int(back["pos"]) < SPACING_MILLI:
			return false
	# 防重复：同一物品不能同时占两槽
	for e in items:
		if int(e["item"]) == item_id:
			return false
	items.append({"item": item_id, "pos": 0})
	_write_pool_pos(item_id, int(rec["floor"]), rec["cell"], 0)
	return true

func _record_has_space(rec: Dictionary) -> bool:
	var items: Array = rec["items"]
	if items.size() >= SLOT_CAP:
		return false
	if not items.is_empty():
		var back: Dictionary = items[items.size() - 1]
		if int(back["pos"]) < SPACING_MILLI:
			return false
	return true

## 到达出口后的交接：先垂直带同向继续，再按 S2/S4/S7/S5 顺序尝试对面同坐标接收方。
func _deliver(rec: Dictionary, exit_floor: int, item_id: int) -> bool:
	var cell: Vector2i = rec["cell"]
	var dir: int = int(rec["dir"])
	var next = _records.get(_key(exit_floor, cell), null)
	if next != null and int(next["dir"]) == dir:
		if _accept_record(next, item_id):
			return true
	return _handoff(exit_floor, cell, item_id)

## 把物品交给 (floor, cell) 处的接收方（按 DELIVERY 顺序）；对方缺失/无方法/拒绝时返回 false。
func _handoff_at(floor: int, cell: Vector2i, item_id: int) -> bool:
	for entry in DELIVERY:
		var s = _sys(String(entry["id"]))
		if s == null or not (s is Object):
			continue
		var m := String(entry["method"])
		if not s.has_method(m):
			continue
		var r = s.call(m, floor, cell, item_id)
		if r != null and bool(r):
			return true
	return false

## 把物品交给 (floor, cell) 处的接收方：
##   - 先按 DELIVERY 顺序尝试同格；
##   - 同格不是接收方（竖井的对应格：空或垂直带，只能放垂直带）时，尝试出口层相邻四格（N/E/S/W 顺序），
##     例如从竖井出来接到旁边的平面带上；
##   - 同格是平面带/机器/货架等接收方但拒收（满了）时不外溢到邻格，保持出口回压。
func _handoff(floor: int, cell: Vector2i, item_id: int) -> bool:
	if _handoff_at(floor, cell, item_id):
		return true
	var g = _get_grid()
	if g != null and g.has_method("get_kind"):
		var k := int(g.get_kind(floor, cell))
		if k != Protocol.TILE_EMPTY and k != Protocol.TILE_VERTICAL_BELT:
			return false
	for dv in Protocol.DIR_VECTORS:
		if _handoff_at(floor, cell + dv, item_id):
			return true
	return false

## 垂直带被拆除 / 对账消失时处理在途物品：尽量交给出口侧/入口侧接收方；
## 仍无人接收则留在 ItemPool 中（不销毁、不丢失）。
func _evict_items(rec: Dictionary) -> void:
	var items: Array = rec["items"]
	if items.is_empty():
		return
	var floor: int = int(rec["floor"])
	var cell: Vector2i = rec["cell"]
	var dir: int = int(rec["dir"])
	var exit_floor: int = floor + _dir_delta(dir)
	for e in items:
		var item_id: int = int(e["item"])
		if _deliver(rec, exit_floor, item_id):
			continue
		_handoff(floor, cell, item_id)
	rec["items"] = []

func _emit_moved(item_id: int, floor: int, cell: Vector2i, dir: int) -> void:
	if _world == null:
		return
	var evq = _world.get("events")
	if evq == null:
		return
	evq.emit(Protocol.EVT_ITEM_MOVED, {
		"item": item_id,
		"floor": floor,
		"cell": cell,
		"vertical_dir": dir,
		"pos_milli": POS_MILLI_MAX,
	})

# ============================================================
# 内部工具
# ============================================================

func _make_record(floor: int, cell: Vector2i, dir: int) -> Dictionary:
	return {
		"floor": floor,
		"cell": cell,
		"dir": dir,
		"items": [],
		"blocked": false,
	}

## 下游→上游推进顺序：UP 组按楼层降序（高层段先走），DOWN 组按楼层升序（低层段先走）。
func _rebuild_order() -> void:
	_order_dirty = false
	var ups: Array = []
	var downs: Array = []
	for rec in _records.values():
		if int(rec["dir"]) == Protocol.VERT_UP:
			ups.append(rec)
		else:
			downs.append(rec)
	ups.sort_custom(_cmp_up)
	downs.sort_custom(_cmp_down)
	_step_order = []
	_step_order.append_array(ups)
	_step_order.append_array(downs)

func _cmp_up(a: Dictionary, b: Dictionary) -> bool:
	var fa: int = int(a["floor"])
	var fb: int = int(b["floor"])
	if fa != fb:
		return fa > fb
	var ca: Vector2i = a["cell"]
	var cb: Vector2i = b["cell"]
	if ca.y != cb.y:
		return ca.y < cb.y
	return ca.x < cb.x

func _cmp_down(a: Dictionary, b: Dictionary) -> bool:
	var fa: int = int(a["floor"])
	var fb: int = int(b["floor"])
	if fa != fb:
		return fa < fb
	var ca: Vector2i = a["cell"]
	var cb: Vector2i = b["cell"]
	if ca.y != cb.y:
		return ca.y < cb.y
	return ca.x < cb.x

func _cmp_key_asc(a: Vector3i, b: Vector3i) -> bool:
	if a.x != b.x:
		return a.x < b.x
	if a.z != b.z:
		return a.z < b.z
	return a.y < b.y

func _dir_delta(dir: int) -> int:
	return 1 if dir == Protocol.VERT_UP else -1

func _key(floor: int, cell: Vector2i) -> Vector3i:
	return Vector3i(floor, cell.x, cell.y)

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

func _as_strict_int(v):
	if v is int:
		return v
	if v is float:
		var f := float(v)
		if is_finite(f) and f == floor(f) and absf(f) < 1e15:
			return int(f)
	return null

func _sys(system_id: String):
	if _world == null or not _world.has_method("get_system"):
		return null
	return _world.get_system(system_id)

func _get_pool():
	return _sys("S2_belt")

func _get_grid():
	return _sys("S1_grid")

## 把在途物品的位置字段回写到 ItemPool（get_item 返回的 Dictionary）。
## 若 ItemPool 不可用或返回副本/空字典则静默跳过。
func _write_pool_pos(item_id: int, floor: int, cell: Vector2i, pos_milli: int) -> void:
	var pool = _get_pool()
	if pool == null or not pool.has_method("get_item"):
		return
	var it = pool.get_item(item_id)
	if it is Dictionary and not (it as Dictionary).is_empty():
		it["floor"] = floor
		it["cell"] = cell
		it["pos_milli"] = pos_milli
