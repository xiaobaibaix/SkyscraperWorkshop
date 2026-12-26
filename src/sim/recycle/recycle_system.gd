extends "res://src/sim/system_base.gd"
## S5 FreshnessRecycling — 保质期检查、临期折扣标记、过期→待回收物、废料/低价回收设施。
##
## 与本模块交互的其它系统（全部按需惰性查找，对方未实现时安全跳过）：
##  - S2_belt   ：ItemPool（iter_ids / get_item / transform_item / destroy_item）；
##                下游投递 try_accept(from_floor, from_cell, item_id)。
##  - S1_grid   ：布局查询（get_floor_count / get_floor_size / in_bounds / get_kind / get_dir）。
##  - S9_economy：credit_recycle(amount) 折现入账。
##  - S3_vertical_belt / S7_retail：下游投递 try_accept(floor, cell, item_id)。
##
## 时间换算：1 个完整昼夜 = (day_seconds + night_seconds) 秒 = 24 游戏小时，
##           每游戏小时 = (day_seconds + night_seconds) / 24 秒，
##           换算为 tick 再乘 tick_rate（默认 600+600 秒、10 tick/秒 → 500 tick/游戏小时）。

const Protocol = preload("res://src/core/protocol.gd")

const MODULE_ID := "S5_recycle"

const ITEM_RECYCLABLE := "recyclable"
const ITEM_SCRAP := "scrap"
const HOURS_PER_DAY := 24.0
## 剩余保质期 < 6 游戏小时 → 临期（折扣）。
const NEAR_EXPIRY_HOURS := 6.0
const DEFAULT_PROCESS_SECONDS := 2.0
const DEFAULT_CASH_FRACTION := 0.3
const RECIPE_SCRAP := "scrap_from_recyclable"
const RECIPE_CASH := "cash_from_recyclable"
## 每隔多少 tick 对 S1 布局做一次全量扫描（新放置的回收格在 try_accept 时会即时惰性登记）。
const LAYOUT_SCAN_INTERVAL := 10
## 清理 origin / near 跟踪表的周期（tick）。
const PRUNE_INTERVAL := 50

const STATE_IDLE := 0
const STATE_PROCESSING := 1
const STATE_OUTPUT := 2

var _world = null
## Vector3i(floor, x, y) -> 设施记录 {floor, x, y, kind, dir, item, progress, state}
var _facilities: Dictionary = {}
## item_id -> 过期前的原始物品类型（用于折现金额与回收归因）
var _origin_types: Dictionary = {}
## item_id -> true（临期 / discount 标记）
var _near: Dictionary = {}
var _stats: Dictionary = {}
var _current_tick: int = 0

var _ticks_per_hour: float = 500.0
var _scrap_duration_ticks: int = 20
var _cash_duration_ticks: int = 20
var _cash_fraction: float = DEFAULT_CASH_FRACTION
var _config_ready: bool = false
## type -> 保质期 tick 数（-1 表示无保质期 / 不会过期）
var _shelf_ticks_cache: Dictionary = {}
var _ticks_since_scan: int = 0

# ---------------------------------------------------------------- 基础契约

func module_id() -> String:
	return MODULE_ID

func setup(world) -> void:
	_world = world
	_facilities.clear()
	_origin_types.clear()
	_near.clear()
	_stats = _empty_stats()
	_current_tick = 0
	_config_ready = false
	_shelf_ticks_cache.clear()
	_ticks_since_scan = 0
	_ensure_config()
	sync_layout()

func step(tick: int) -> void:
	_current_tick = tick
	_ensure_config()

	# 1) 维护回收设施格子：每 tick 校验已有设施；按间隔对 S1 布局做全量同步。
	var grid = _get_grid()
	if not _facilities.is_empty():
		var keys: Array = _facilities.keys()
		for key in keys:
			var fac: Dictionary = _facilities[key]
			if not _validate_facility(fac, grid):
				_remove_facility(key)
	# 有脏楼层接口时只扫描发生布局变更的楼层（避免每 10 tick 全量扫 10×80×48 格造成周期性卡顿）；
	# 没有该接口时退化为按间隔全量同步。
	if grid != null and grid.has_method("is_floor_dirty") and grid.has_method("get_floor_count"):
		var fc: int = int(grid.get_floor_count())
		for f in fc:
			if bool(grid.is_floor_dirty(f)):
				_sync_floor_layout(f, grid)
		_ticks_since_scan = 0
	else:
		_ticks_since_scan += 1
		if _ticks_since_scan >= LAYOUT_SCAN_INTERVAL:
			_ticks_since_scan = 0
			sync_layout()

	# 2) 回收设施处理进度。
	_step_facilities()

	# 3) 保质期检查（过期 / 临期标记）。
	_step_freshness(tick)

	# 4) 偶尔清理已不存在物品的跟踪项。
	if tick % PRUNE_INTERVAL == 0 and (not _origin_types.is_empty() or not _near.is_empty()):
		_prune_tracking()

func handle_command(_type: StringName, _payload: Dictionary) -> bool:
	# S5 没有专有命令；布局由 S1 通知/查询同步。
	return false

func to_dict() -> Dictionary:
	var facs: Array = []
	for key in _facilities.keys():
		var f: Dictionary = _facilities[key]
		facs.append({
			"floor": int(f["floor"]),
			"x": int(f["x"]),
			"y": int(f["y"]),
			"kind": int(f["kind"]),
			"dir": int(f["dir"]),
			"item": int(f["item"]),
			"progress": int(f["progress"]),
			"state": int(f["state"]),
		})
	var origins := {}
	var origin_keys: Array = _origin_types.keys()
	origin_keys.sort()
	for id in origin_keys:
		origins[int(id)] = String(_origin_types[id])
	var near := {}
	var near_keys: Array = _near.keys()
	near_keys.sort()
	for id in near_keys:
		near[int(id)] = true
	return {
		"facilities": facs,
		"origin_types": origins,
		"near": near,
		"stats": _stats.duplicate(true),
		"tick": _current_tick,
	}

func from_dict(d: Dictionary) -> bool:
	if not (d is Dictionary) or not d.has("facilities") or not (d["facilities"] is Array):
		return false
	# 先完整校验并构造新状态，全部通过后再一次性提交（失败不留半截状态）。
	var new_facs: Dictionary = {}
	for entry in d["facilities"]:
		if not (entry is Dictionary):
			return false
		for req in ["floor", "x", "y", "kind", "dir"]:
			if not entry.has(req):
				return false
		var floor := int(entry["floor"])
		var x := int(entry["x"])
		var y := int(entry["y"])
		var kind := int(entry["kind"])
		if kind != Protocol.TILE_RECYCLE_SCRAP and kind != Protocol.TILE_RECYCLE_CASH:
			return false
		var dir := int(entry["dir"])
		if dir < 0 or dir > 3:
			dir = Protocol.DIR_EAST
		var item := int(entry.get("item", 0))
		var progress := int(entry.get("progress", 0))
		var state := int(entry.get("state", STATE_IDLE))
		if state < STATE_IDLE or state > STATE_OUTPUT:
			return false
		if (item == 0) != (state == STATE_IDLE):
			return false
		if progress < 0:
			progress = 0
		new_facs[Vector3i(floor, x, y)] = {
			"floor": floor, "x": x, "y": y, "kind": kind, "dir": dir,
			"item": item, "progress": progress, "state": state,
		}
	var new_origins: Dictionary = {}
	if d.has("origin_types"):
		if not (d["origin_types"] is Dictionary):
			return false
		for k in d["origin_types"].keys():
			new_origins[int(k)] = String(d["origin_types"][k])
	var new_near: Dictionary = {}
	if d.has("near"):
		if d["near"] is Dictionary:
			for k in d["near"].keys():
				if bool(d["near"][k]):
					new_near[int(k)] = true
		elif d["near"] is Array:
			for k in d["near"]:
				new_near[int(k)] = true
		else:
			return false
	var new_stats: Dictionary = _empty_stats()
	if d.has("stats"):
		if not (d["stats"] is Dictionary):
			return false
		var sd: Dictionary = d["stats"]
		for key in new_stats.keys():
			if not sd.has(key):
				continue
			if new_stats[key] is Dictionary:
				if not (sd[key] is Dictionary):
					return false
				var m: Dictionary = {}
				for mk in sd[key].keys():
					m[String(mk)] = int(sd[key][mk])
				new_stats[key] = m
			else:
				new_stats[key] = int(sd[key])
	_facilities = new_facs
	_origin_types = new_origins
	_near = new_near
	_stats = new_stats
	_current_tick = int(d.get("tick", _current_tick))
	_ticks_since_scan = 0
	return true

# ---------------------------------------------------------------- 公开查询 / 回收接口

## 临期查询（S7 定价用）：剩余保质期 < 6 游戏小时且尚未过期。
func is_near_expiry(item_id: int) -> bool:
	_ensure_config()
	var pool = _pool()
	if pool != null and pool.has_method("get_item"):
		var item = pool.get_item(item_id)
		if item is Dictionary and not item.is_empty():
			var type: String = String(item.get("type", ""))
			if type == "" or type == ITEM_RECYCLABLE or type == ITEM_SCRAP:
				return false
			var shelf: float = _shelf_ticks(type)
			if shelf <= 0.0:
				return false
			var born := int(item.get("born_tick", 0))
			var now: int = _current_tick
			if _world != null:
				var wt = _world.get("tick")
				if wt != null:
					now = int(wt)
			var remaining: float = shelf - float(now - born)
			return remaining > 0.0 and remaining < NEAR_EXPIRY_HOURS * _ticks_per_hour
	# ItemPool 不可用或物品不在池中时退回本模块的跟踪表。
	return _near.has(item_id)

## 临期折扣标记查询（is_near_expiry 的别名）。
func get_discount(item_id: int) -> bool:
	return is_near_expiry(item_id)

## 回收设施入口：只接受 type == "recyclable"；每格 1 个槽位（处理中/待推出时占位拒收）。
## (floor, cell) 为回收设施自身所在格。
func try_accept(floor: int, cell: Vector2i, item_id: int) -> bool:
	if item_id == 0:
		return false
	var key := Vector3i(floor, cell.x, cell.y)
	var fac = _facilities.get(key, null)
	if fac == null:
		# 惰性登记：布局还没来得及同步时直接向 S1 查询该格。
		var grid = _get_grid()
		if grid != null and grid.has_method("get_kind"):
			var k: int = int(grid.get_kind(floor, cell))
			if k == Protocol.TILE_RECYCLE_SCRAP or k == Protocol.TILE_RECYCLE_CASH:
				_register(floor, cell, k, _grid_dir(grid, floor, cell))
				fac = _facilities.get(key, null)
	if fac == null:
		return false
	if int(fac["state"]) != STATE_IDLE or int(fac["item"]) != 0:
		return false
	var pool = _pool()
	if pool == null or not pool.has_method("get_item"):
		return false
	var item = pool.get_item(item_id)
	if not (item is Dictionary) or item.is_empty():
		return false
	if String(item.get("type", "")) != ITEM_RECYCLABLE:
		return false
	fac["item"] = item_id
	fac["progress"] = 0
	fac["state"] = STATE_PROCESSING
	return true

## 设施是否有空槽（未实现回压时给上游的查询便利）。
func has_space(floor: int, cell: Vector2i) -> bool:
	var fac = _facilities.get(Vector3i(floor, cell.x, cell.y), null)
	if fac == null:
		return false
	return int(fac["state"]) == STATE_IDLE and int(fac["item"]) == 0

## 读取某格回收设施状态（副本；不存在返回 {}）。
func get_facility_state(floor: int, cell: Vector2i) -> Dictionary:
	var fac = _facilities.get(Vector3i(floor, cell.x, cell.y), null)
	if fac == null:
		return {}
	return {
		"kind": int(fac["kind"]),
		"dir": int(fac["dir"]),
		"item": int(fac["item"]),
		"progress": int(fac["progress"]),
		"state": int(fac["state"]),
		"busy": int(fac["state"]) != STATE_IDLE,
	}

## 结算归因统计（副本）。
func get_recycled_stats() -> Dictionary:
	return _stats.duplicate(true)

## 折现金额：原成本 × cash_fraction（recipes.json 的 cash_from_recyclable，默认 0.3），四舍五入取整。
func calc_cash_amount(origin_type: String) -> int:
	_ensure_config()
	var cost := 0.0
	if _world != null:
		var data = _world.data
		if data != null and data.has_method("get_item"):
			var d = data.get_item(origin_type)
			if d is Dictionary:
				cost = float(d.get("cost", 0))
	var amount := int(round(cost * _cash_fraction))
	return amount if amount > 0 else 0

## 当前生效的换算参数（调试/测试用）。
func get_time_config() -> Dictionary:
	_ensure_config()
	return {
		"ticks_per_game_hour": _ticks_per_hour,
		"near_expiry_ticks": NEAR_EXPIRY_HOURS * _ticks_per_hour,
		"scrap_duration_ticks": _scrap_duration_ticks,
		"cash_duration_ticks": _cash_duration_ticks,
		"cash_fraction": _cash_fraction,
	}

# ---------------------------------------------------------------- 布局同步（S1）

## 立即对 S1 布局做一次全量同步（登记/移除回收设施格）。
func sync_layout() -> void:
	var grid = _get_grid()
	if grid == null:
		return
	if not grid.has_method("get_floor_count") or not grid.has_method("get_floor_size") or not grid.has_method("get_kind"):
		return
	var floors: int = int(grid.get_floor_count())
	for f in floors:
		_sync_floor_layout(f, grid)

## 同步单层回收设施：只扫描该层网格；新增回收格登记，已不存在的回收格移除。
func _sync_floor_layout(f: int, grid) -> void:
	if grid == null or not grid.has_method("get_floor_size") or not grid.has_method("get_kind"):
		return
	if f < 0 or f >= int(grid.get_floor_count()):
		return
	var size: Vector2i = grid.get_floor_size(f)
	var seen: Dictionary = {}
	for y in size.y:
		for x in size.x:
			var cell := Vector2i(x, y)
			var k: int = int(grid.get_kind(f, cell))
			if k != Protocol.TILE_RECYCLE_SCRAP and k != Protocol.TILE_RECYCLE_CASH:
				continue
			var key := Vector3i(f, x, y)
			seen[key] = true
			var d: int = _grid_dir(grid, f, cell)
			if _facilities.has(key):
				var fac: Dictionary = _facilities[key]
				fac["kind"] = k
				fac["dir"] = d
			else:
				_register(f, cell, k, d)
	if not _facilities.is_empty():
		var keys: Array = _facilities.keys()
		for key in keys:
			if int(key.x) == f and not seen.has(key):
				_remove_facility(key)

## 供 S1/集成层直接通知布局变更（可选；不调用也能通过布局同步发现）。
func notify_tile_placed(floor: int, cell: Vector2i, kind: int, dir: int) -> void:
	if kind != Protocol.TILE_RECYCLE_SCRAP and kind != Protocol.TILE_RECYCLE_CASH:
		return
	if dir < 0 or dir > 3:
		dir = Protocol.DIR_EAST
	var key := Vector3i(floor, cell.x, cell.y)
	if _facilities.has(key):
		var fac: Dictionary = _facilities[key]
		fac["kind"] = kind
		fac["dir"] = dir
	else:
		_register(floor, cell, kind, dir)

func notify_tile_removed(floor: int, cell: Vector2i) -> void:
	var key := Vector3i(floor, cell.x, cell.y)
	if _facilities.has(key):
		_remove_facility(key)

# ---------------------------------------------------------------- 回收设施内部逻辑

func _register(floor: int, cell: Vector2i, kind: int, dir: int) -> void:
	if dir < 0 or dir > 3:
		dir = Protocol.DIR_EAST
	_facilities[Vector3i(floor, cell.x, cell.y)] = {
		"floor": floor, "x": cell.x, "y": cell.y, "kind": kind, "dir": dir,
		"item": 0, "progress": 0, "state": STATE_IDLE,
	}

## 校验设施格是否仍是同类回收格；若格型变化则更新，若被拆除返回 false。
func _validate_facility(fac: Dictionary, grid) -> bool:
	if grid == null or not grid.has_method("get_kind"):
		return true
	var floor: int = int(fac["floor"])
	var cell := Vector2i(int(fac["x"]), int(fac["y"]))
	if grid.has_method("in_bounds") and not bool(grid.in_bounds(floor, cell)):
		return false
	var k: int = int(grid.get_kind(floor, cell))
	if k != Protocol.TILE_RECYCLE_SCRAP and k != Protocol.TILE_RECYCLE_CASH:
		return false
	fac["kind"] = k
	fac["dir"] = _grid_dir(grid, floor, cell)
	return true

func _remove_facility(key: Vector3i) -> void:
	var fac = _facilities.get(key, null)
	if fac == null:
		return
	_facilities.erase(key)
	var item_id: int = int(fac.get("item", 0))
	if item_id == 0:
		return
	# 设施被拆除时：尽量把在处理的物品推到前方相邻格；推不出去就留在 ItemPool 中（不销毁）。
	var floor: int = int(fac["floor"])
	var cell := Vector2i(int(fac["x"]), int(fac["y"]))
	var dir: int = int(fac["dir"])
	if not _push_to_front(floor, cell, dir, item_id):
		pass
	_cleanup_item_tracking(item_id)

func _step_facilities() -> void:
	if _facilities.is_empty():
		return
	var keys: Array = _facilities.keys()
	for key in keys:
		if not _facilities.has(key):
			continue
		var fac: Dictionary = _facilities[key]
		var state: int = int(fac["state"])
		if state == STATE_PROCESSING:
			fac["progress"] = int(fac["progress"]) + 1
			var duration: int = _scrap_duration_ticks if int(fac["kind"]) == Protocol.TILE_RECYCLE_SCRAP else _cash_duration_ticks
			if int(fac["progress"]) >= duration:
				_finish_processing(fac)
		elif state == STATE_OUTPUT:
			_push_output(fac)

func _finish_processing(fac: Dictionary) -> void:
	var item_id: int = int(fac["item"])
	var pool = _pool()
	if item_id == 0 or pool == null or not pool.has_method("get_item"):
		_cleanup_item_tracking(item_id)
		_free_facility(fac)
		return
	var item = pool.get_item(item_id)
	if not (item is Dictionary) or item.is_empty():
		_cleanup_item_tracking(item_id)
		_free_facility(fac)
		return
	if int(fac["kind"]) == Protocol.TILE_RECYCLE_SCRAP:
		# 废料回收：recyclable → scrap（同一 item id 改类型），随后推给前方相邻格。
		if not pool.has_method("transform_item") or not pool.transform_item(item_id, ITEM_SCRAP):
			_cleanup_item_tracking(item_id)
			_free_facility(fac)
			return
		_record_recycled(item_id, "scrap", 0)
		_cleanup_item_tracking(item_id)
		_emit_recycled(item_id, "scrap", -1)
		fac["state"] = STATE_OUTPUT
		fac["progress"] = 0
		_push_output(fac)
	else:
		# 低价回收：销毁待回收物，按原成本 × cash_fraction 折现入账。
		var origin: String = String(_origin_types.get(item_id, ITEM_RECYCLABLE))
		var amount: int = calc_cash_amount(origin)
		if not pool.has_method("destroy_item") or not pool.destroy_item(item_id):
			_cleanup_item_tracking(item_id)
			_free_facility(fac)
			return
		_credit_economy(amount)
		_record_recycled(item_id, "cash", amount)
		_cleanup_item_tracking(item_id)
		_emit_recycled(item_id, "cash", amount)
		_free_facility(fac)

func _push_output(fac: Dictionary) -> void:
	var item_id: int = int(fac["item"])
	if item_id == 0:
		_free_facility(fac)
		return
	var floor: int = int(fac["floor"])
	var cell := Vector2i(int(fac["x"]), int(fac["y"]))
	var dir: int = int(fac["dir"])
	if _push_to_front(floor, cell, dir, item_id):
		_cleanup_item_tracking(item_id)
		_free_facility(fac)
	# 推不出去：保持 STATE_OUTPUT 占位，try_accept 拒收 → 回压。

## 把物品推给前方相邻格的 S2_belt / S3_vertical_belt / S7_retail。
## S2.try_accept(from_floor, from_cell, item_id) 取来源格（本设施格），由 S2 按方向找前方传送带；
## S3.try_accept(floor, cell, item_id) 与 S7.try_accept(floor, cell, item_id) 取目标格（前方相邻格）。
func _push_to_front(floor: int, cell: Vector2i, dir: int, item_id: int) -> bool:
	var ncell: Vector2i = cell + _dir_vec(dir)
	var s2 = _get_system("S2_belt")
	if s2 != null and s2.has_method("try_accept"):
		if bool(s2.try_accept(floor, cell, item_id)):
			return true
	var s3 = _get_system("S3_vertical_belt")
	if s3 != null and s3.has_method("try_accept"):
		if bool(s3.try_accept(floor, ncell, item_id)):
			return true
	var s7 = _get_system("S7_retail")
	if s7 != null and s7.has_method("try_accept"):
		if bool(s7.try_accept(floor, ncell, item_id)):
			return true
	return false

func _free_facility(fac: Dictionary) -> void:
	fac["item"] = 0
	fac["progress"] = 0
	fac["state"] = STATE_IDLE

func _credit_economy(amount: int) -> void:
	var eco = _get_system("S9_economy")
	if eco != null and eco.has_method("credit_recycle"):
		eco.credit_recycle(amount)

func _emit_recycled(item_id: int, mode: String, amount: int) -> void:
	if _world == null:
		return
	var events = _world.events
	if events == null:
		return
	var payload := {"item": item_id, "mode": mode}
	if mode == "cash":
		payload["amount"] = amount
	events.emit(Protocol.EVT_ITEM_RECYCLED, payload)

# ---------------------------------------------------------------- 保质期 / 临期

func _step_freshness(tick: int) -> void:
	var pool = _pool()
	if pool == null:
		return
	if not pool.has_method("iter_ids") or not pool.has_method("get_item") or not pool.has_method("transform_item"):
		return
	var ids = pool.iter_ids()
	if not (ids is PackedInt32Array) and not (ids is Array):
		return
	var near_ticks: float = NEAR_EXPIRY_HOURS * _ticks_per_hour
	for raw_id in ids:
		var id: int = int(raw_id)
		var item = pool.get_item(id)
		if not (item is Dictionary) or item.is_empty():
			if _near.has(id):
				_near.erase(id)
			continue
		var type: String = String(item.get("type", ""))
		if type == "" or type == ITEM_RECYCLABLE or type == ITEM_SCRAP:
			if _near.has(id):
				_near.erase(id)
			continue
		var shelf: float = _shelf_ticks(type)
		if shelf <= 0.0:
			if _near.has(id):
				_near.erase(id)
			continue
		var born: int = int(item.get("born_tick", 0))
		var remaining: float = shelf - float(tick - born)
		if remaining <= 0.0:
			# 过期：改类型为 recyclable，物品仍留在原处（不移动/不销毁）。
			if bool(pool.transform_item(id, ITEM_RECYCLABLE)):
				_origin_types[id] = type
				if _near.has(id):
					_near.erase(id)
				item["discount"] = false
				_record_expired(type)
				if _world != null and _world.events != null:
					_world.events.emit(Protocol.EVT_ITEM_EXPIRED, {"item": id, "from_type": type})
			continue
		if remaining < near_ticks:
			if not _near.has(id):
				_near[id] = true
			item["discount"] = true
		elif _near.has(id):
			_near.erase(id)
			item["discount"] = false

func _record_expired(type: String) -> void:
	_stats["expired_total"] = int(_stats["expired_total"]) + 1
	var by: Dictionary = _stats["expired_by_type"]
	by[type] = int(by.get(type, 0)) + 1

func _record_recycled(item_id: int, mode: String, amount: int) -> void:
	var origin: String = String(_origin_types.get(item_id, ITEM_RECYCLABLE))
	_stats["recycled_total"] = int(_stats["recycled_total"]) + 1
	if mode == "scrap":
		_stats["recycled_scrap"] = int(_stats["recycled_scrap"]) + 1
	else:
		_stats["recycled_cash"] = int(_stats["recycled_cash"]) + 1
		_stats["cash_total"] = int(_stats["cash_total"]) + amount
	var by: Dictionary = _stats["recycled_by_type"]
	by[origin] = int(by.get(origin, 0)) + 1

func _cleanup_item_tracking(item_id: int) -> void:
	_origin_types.erase(item_id)
	_near.erase(item_id)

func _prune_tracking() -> void:
	var pool = _pool()
	if pool == null or not pool.has_method("get_item"):
		return
	var keys: Array = _origin_types.keys()
	for id in keys:
		var item = pool.get_item(int(id))
		if not (item is Dictionary) or item.is_empty():
			_origin_types.erase(id)
	keys = _near.keys()
	for id in keys:
		var item = pool.get_item(int(id))
		if not (item is Dictionary) or item.is_empty():
			_near.erase(id)

# ---------------------------------------------------------------- 配置 / 工具

func _empty_stats() -> Dictionary:
	return {
		"expired_total": 0,
		"expired_by_type": {},
		"recycled_total": 0,
		"recycled_scrap": 0,
		"recycled_cash": 0,
		"cash_total": 0,
		"recycled_by_type": {},
	}

func _ensure_config() -> void:
	if _config_ready:
		return
	var tick_rate := 10.0
	var day_s := 600.0
	var night_s := 600.0
	var data = null
	if _world != null:
		data = _world.data
	if data != null and data.has_method("get_balance"):
		var bal = data.get_balance()
		if bal is Dictionary:
			tick_rate = float(bal.get("tick_rate", 10.0))
			day_s = float(bal.get("day_seconds", 600.0))
			night_s = float(bal.get("night_seconds", 600.0))
	if tick_rate <= 0.0:
		tick_rate = 10.0
	_ticks_per_hour = (day_s + night_s) * tick_rate / HOURS_PER_DAY
	if _ticks_per_hour <= 0.0:
		_ticks_per_hour = 500.0
	_scrap_duration_ticks = _recipe_ticks(RECIPE_SCRAP, DEFAULT_PROCESS_SECONDS, tick_rate)
	_cash_duration_ticks = _recipe_ticks(RECIPE_CASH, DEFAULT_PROCESS_SECONDS, tick_rate)
	_cash_fraction = DEFAULT_CASH_FRACTION
	var rec: Dictionary = _get_recipe(RECIPE_CASH)
	if not rec.is_empty() and rec.has("cash_fraction"):
		_cash_fraction = float(rec["cash_fraction"])
	_shelf_ticks_cache.clear()
	_config_ready = true

func _recipe_ticks(recipe_id: String, default_seconds: float, tick_rate: float) -> int:
	var dur: float = default_seconds
	var rec: Dictionary = _get_recipe(recipe_id)
	if not rec.is_empty():
		dur = float(rec.get("duration", default_seconds))
	var t: int = int(round(dur * tick_rate))
	return t if t > 0 else 1

func _get_recipe(recipe_id: String) -> Dictionary:
	if _world == null:
		return {}
	var data = _world.data
	if data == null or not data.has_method("get_recipe"):
		return {}
	var r = data.get_recipe(recipe_id)
	return r if r is Dictionary else {}

## 物品类型的保质期（tick 数）；<= 0 表示无保质期 / 不会过期。
func _shelf_ticks(type: String) -> float:
	if _shelf_ticks_cache.has(type):
		return float(_shelf_ticks_cache[type])
	var hours := 0.0
	if _world != null:
		var data = _world.data
		if data != null and data.has_method("get_item"):
			var d = data.get_item(type)
			if d is Dictionary and d.has("shelf_life_h"):
				hours = float(d["shelf_life_h"])
	var ticks: float = hours * _ticks_per_hour if hours > 0.0 else -1.0
	_shelf_ticks_cache[type] = ticks
	return ticks

func _get_system(system_id: String):
	if _world == null:
		return null
	if not _world.has_method("get_system"):
		return null
	return _world.get_system(system_id)

func _pool():
	return _get_system("S2_belt")

func _get_grid():
	return _get_system("S1_grid")

func _grid_dir(grid, floor: int, cell: Vector2i) -> int:
	if grid == null or not grid.has_method("get_dir"):
		return Protocol.DIR_EAST
	var d: int = int(grid.get_dir(floor, cell))
	if d < 0 or d > 3:
		return Protocol.DIR_EAST
	return d

func _dir_vec(dir: int) -> Vector2i:
	if dir >= 0 and dir < Protocol.DIR_VECTORS.size():
		return Protocol.DIR_VECTORS[dir]
	return Vector2i.ZERO
