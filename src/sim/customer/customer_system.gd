extends "res://src/sim/system_base.gd"
## S8 CustomerFlow — 顾客动线图、流场缓存、顾客生成/沿路购买/收银/离开。
##
## 纯数据模拟模块：不接触 Node / 时间 / 输入；随机数只用 world.rng.for_system("S8_customer")。
##
## 依赖（全部通过 world.get_system + null / has_method 防护，便于测试注入桩）：
##   S1_grid       get_floor_count / get_floor_size / get_kind / is_floor_dirty / get_anchor / get_meta
##   S7_retail     get_shelf_stock / get_shelf_total / get_shelf_types / has_stock / try_sell / request_checkout
##                 以及店铺接口 get_shop_stock / get_shop_state / has_shop_stock / try_sell_shop
##   S9_economy    get_effective_demand(item_type) / record_lost_sale(reason, item_type)
##   S10_day_cycle get_phase() / get_day() / get_phase_ticks_total()
##
## 动线图：可走格 = WALKWAY / ENTRANCE / EXIT / ESCALATOR / CHECKOUT / AUTO_CHECKOUT /
##   NPC_FLOOR（步行街地板）/ STAIRS（楼梯间）/ ELEVATOR（电梯）；
##   边 = 同层 4 邻接 + 竖向边：
##     - ESCALATOR / STAIRS：与上下相邻层同坐标可走格相连（任一侧是扶梯/楼梯即可）；
##     - ELEVATOR：与上下相邻层同坐标可走格相连；另外同坐标所有 ELEVATOR 楼层之间直接相连（电梯井快线）。
##   另外 S1.is_stairwell_opening 标记的楼梯间开口格（下层楼梯间去掉楼板处）也视为可走格（上楼落脚点）。
##   购物：紧邻 SHELF（货架）或 SHOP（店铺，经 S7 try_sell_shop / 回退 try_sell）的可走格可购买。
##   流场：以所有 EXIT 为多源 BFS（无出口时以 ENTRANCE 为源），按楼层缓存在 _dist；
##   布局变化（S1 脏标记 / 楼层几何变化）标脏，下次 step 或查询时懒重算。
##
## 顾客结构（_customers: Array[Dictionary]）：
##   {id, floor, cell, pos_milli, want_type, state, bought, wait_ticks,
##    to_floor, to_cell, passed_wanted_shelf, checked_out}
##   pos_milli 为从 cell 走向 to_cell 的进度（0..999 千分格）；pos_milli == 0 表示站在 cell 上。

const Protocol = preload("res://src/core/protocol.gd")

const MODULE_ID := "S8_customer"
const RNG_STREAM := "S8_customer"
const SAVE_VERSION := 1

## 顾客步行速度（格/秒），v1 固定 2 格/秒。
const SPEED_CELLS_PER_SEC := 2.0
## 收银被占时的最长等待（秒），超时按 checkout_full 流失。
const CHECKOUT_WAIT_SECONDS := 8.0
const DEFAULT_TICK_RATE := 10
const DEFAULT_DAY_SECONDS := 600.0
## 到达间隔的微小随机抖动倍率（均匀到达 + ±15% 间隔噪声）。
const JITTER_MIN := 0.85
const JITTER_MAX := 1.15
const MAX_CUSTOMERS := 2000
const MAX_SPAWNS_PER_TICK := 8
const MAX_MOVES_PER_TICK := 16

const STATE_WALK := "walk"
const STATE_WAIT_CHECKOUT := "wait_checkout"

const REASON_BOUGHT := "bought"
const REASON_OUT_OF_STOCK := "out_of_stock"
const REASON_NO_ROUTE := "no_route"
const REASON_CHECKOUT_FULL := "checkout_full"
const REASON_NIGHT := "night"

## 可走格类型
const WALK_KINDS := [
	Protocol.TILE_WALKWAY,
	Protocol.TILE_ENTRANCE,
	Protocol.TILE_EXIT,
	Protocol.TILE_ESCALATOR,
	Protocol.TILE_CHECKOUT,
	Protocol.TILE_AUTO_CHECKOUT,
	Protocol.TILE_NPC_FLOOR,
	Protocol.TILE_STAIRS,
	Protocol.TILE_STAIRS_DOUBLE,
	Protocol.TILE_ELEVATOR,
]

const DEMAND_FALLBACK_ITEMS := ["bread", "cake"]

# ---------------------------------------------------------------------------
# 状态
# ---------------------------------------------------------------------------

var _world = null
var _local_rng := RandomNumberGenerator.new()

var _customers: Array[Dictionary] = []
var _next_id: int = 1

# 配置
var _tick_rate: int = DEFAULT_TICK_RATE
var _day_seconds_fallback: float = DEFAULT_DAY_SECONDS

# 昼夜追踪 / 生成调度
var _last_phase: int = -1
var _last_day: int = -1
var _spawn_timer: float = -1.0  # < 0 表示当天尚未初始化到达计时
var _day_ticks_cached: int = 0
## 是否自动按需求生成普通顾客（默认 true；belt_preview 改用 S12 AI NPC 时会关闭）。
var _auto_spawn_enabled: bool = true

# 流场缓存
var _flow_dirty: bool = true
var _flow_built: bool = false
var _floor_sizes: Array[Vector2i] = []
var _floor_offsets: PackedInt32Array = PackedInt32Array()
var _kinds: PackedByteArray = PackedByteArray()
var _walkable: PackedByteArray = PackedByteArray()
var _node_floor: PackedInt32Array = PackedInt32Array()
var _dist: PackedInt32Array = PackedInt32Array()
var _target_is_exit: bool = false
var _spawn_nodes: PackedInt32Array = PackedInt32Array()
var _layout_sig: String = ""
var _last_kinds_sig: int = 0
var _seen_layout_version: int = -1

# ---------------------------------------------------------------------------
# SystemBase 生命周期
# ---------------------------------------------------------------------------

func module_id() -> String:
	return MODULE_ID

func setup(world) -> void:
	_world = world
	_local_rng = RandomNumberGenerator.new()
	_local_rng.seed = 0x5338
	_customers.clear()
	_next_id = 1
	_last_phase = -1
	_last_day = -1
	_spawn_timer = -1.0
	_day_ticks_cached = 0
	_auto_spawn_enabled = true
	_flow_dirty = true
	_flow_built = false
	_layout_sig = ""
	_clear_flow_arrays()
	_load_config()

func step(_tick: int) -> void:
	if _world == null:
		return
	var s10 = _s10()
	var phase: int = Protocol.PHASE_NIGHT
	var day: int = 1
	if s10 != null:
		if s10.has_method("get_phase"):
			phase = int(s10.get_phase())
		if s10.has_method("get_day"):
			day = int(s10.get_day())
	if phase != _last_phase or day != _last_day:
		_on_phase_change(phase, day)
		_last_phase = phase
		_last_day = day
	if phase != Protocol.PHASE_DAY:
		if not _customers.is_empty():
			_evict_all(REASON_NIGHT)
		return
	_ensure_flow()
	_update_spawning()
	_update_customers()

# ---------------------------------------------------------------------------
# 公开查询：动线图 / 流场
# ---------------------------------------------------------------------------

## 显式标记动线图需要重算（正常情况下由 S1 脏标记与几何签名自动触发）。
func mark_layout_dirty() -> void:
	_flow_dirty = true

## 可供顾客/AI NPC 生成的入口点 [{floor, cell}]（入口格且能沿流场走到出口）。
func get_spawn_points() -> Array:
	_ensure_flow()
	var out: Array = []
	for gi in _spawn_nodes:
		out.append({"floor": int(_node_floor[gi]), "cell": _node_cell(gi)})
	return out

## 全部出口点 [{floor, cell}]。
func get_exit_points() -> Array:
	_ensure_flow()
	var out: Array = []
	for gi in _kinds.size():
		if int(_kinds[gi]) == Protocol.TILE_EXIT:
			out.append({"floor": int(_node_floor[gi]), "cell": _node_cell(gi)})
	return out

func is_cell_walkable(floor: int, cell: Vector2i) -> bool:
	_ensure_flow()
	var gi := _node_index(floor, cell)
	return gi >= 0 and int(_walkable[gi]) != 0

## 任意两个可走格之间的最短路（BFS，含竖向楼梯/电梯边；不含起点，返回 [{floor, cell}, ...]）。
func find_path(from_floor: int, from_cell: Vector2i, to_floor: int, to_cell: Vector2i) -> Array:
	_ensure_flow()
	var start := _node_index(from_floor, from_cell)
	var goal := _node_index(to_floor, to_cell)
	if start < 0 or goal < 0 or start == goal:
		return []
	if int(_walkable[start]) == 0 or int(_walkable[goal]) == 0:
		return []
	var total := _kinds.size()
	var prev := PackedInt32Array()
	prev.resize(total)
	prev.fill(-1)
	prev[start] = start
	var queue: Array[int] = [start]
	var head := 0
	var found := false
	while head < queue.size():
		var cur: int = queue[head]
		head += 1
		if cur == goal:
			found = true
			break
		var f := int(_node_floor[cur])
		var sz: Vector2i = _floor_sizes[f]
		var w := sz.x
		var h := sz.y
		var off := int(_floor_offsets[f])
		var local := cur - off
		@warning_ignore("integer_division")
		var y := local / w
		var x := local - y * w
		if x > 0:
			_path_push(off + local - 1, cur, prev, queue)
		if x + 1 < w:
			_path_push(off + local + 1, cur, prev, queue)
		if y > 0:
			_path_push(off + local - w, cur, prev, queue)
		if y + 1 < h:
			_path_push(off + local + w, cur, prev, queue)
		var kcur := int(_kinds[cur])
		for df in [-1, 1]:
			var nf: int = f + int(df)
			if nf < 0 or nf >= _floor_sizes.size():
				continue
			var nsz: Vector2i = _floor_sizes[nf]
			if x >= nsz.x or y >= nsz.y:
				continue
			var ngi := int(_floor_offsets[nf]) + y * nsz.x + x
			if int(_walkable[ngi]) == 0:
				continue
			if not _is_vertical_connector(kcur) and not _is_vertical_connector(int(_kinds[ngi])):
				continue
			_path_push(ngi, cur, prev, queue)
		if kcur == Protocol.TILE_ELEVATOR:
			for nf2 in _floor_sizes.size():
				if nf2 == f:
					continue
				var nsz2: Vector2i = _floor_sizes[nf2]
				if x >= nsz2.x or y >= nsz2.y:
					continue
				var ngi2 := int(_floor_offsets[nf2]) + y * nsz2.x + x
				if int(_walkable[ngi2]) == 0 or int(_kinds[ngi2]) != Protocol.TILE_ELEVATOR:
					continue
				_path_push(ngi2, cur, prev, queue)
	if not found:
		return []
	var rev: Array = []
	var c := goal
	while c != start:
		rev.append({"floor": int(_node_floor[c]), "cell": _node_cell(c)})
		c = int(prev[c])
	rev.reverse()
	return rev

func _path_push(gi: int, from: int, prev: PackedInt32Array, queue: Array[int]) -> void:
	if gi < 0 or gi >= _walkable.size():
		return
	if int(_walkable[gi]) == 0 or prev[gi] != -1:
		return
	prev[gi] = from
	queue.append(gi)

## 某格是否为可走格（含越界/无效楼层返回 false）。
func is_walkable(floor: int, cell: Vector2i) -> bool:
	_ensure_flow()
	var gi := _node_index(floor, cell)
	return gi >= 0 and _walkable[gi] != 0

## 到目标（出口；无出口时为入口）的 BFS 距离；不可达/不可走返回 -1，目标格返回 0。
func get_flow_distance(floor: int, cell: Vector2i) -> int:
	_ensure_flow()
	var gi := _node_index(floor, cell)
	if gi < 0:
		return -1
	return int(_dist[gi])

## 流场的下一步：返回 {floor, cell, dir, vertical}；无路/已在目标返回 {}。
##   dir 为同层 2D 方向（Protocol.DIR_*），跨层时为 DIR_NONE；
##   vertical：+1 上楼、-1 下楼、0 同层。
func next_step(floor: int, cell: Vector2i) -> Dictionary:
	_ensure_flow()
	var gi := _node_index(floor, cell)
	if gi < 0 or _walkable[gi] == 0:
		return {}
	var d := int(_dist[gi])
	if d <= 0:
		return {}
	var nb := _find_next_node(gi, d)
	if nb < 0:
		return {}
	var nf := int(_node_floor[nb])
	var dir := _horizontal_dir_between(gi, nb)
	var vertical := 0
	if nf > int(_node_floor[gi]):
		vertical = 1
	elif nf < int(_node_floor[gi]):
		vertical = -1
	return {"floor": nf, "cell": _node_cell(nb), "dir": dir, "vertical": vertical}

## 流场方向（O(1) 查询）：同层下一步返回 2D 方向 DIR_NORTH..DIR_WEST；
## 若下一步是跨层扶梯，则沿最短流场链路继续前进到下一段同层移动的方向；
## 已在目标、不可达或不可走返回 DIR_NONE。
func next_dir(floor: int, cell: Vector2i) -> int:
	_ensure_flow()
	var gi := _node_index(floor, cell)
	if gi < 0 or _walkable[gi] == 0:
		return Protocol.DIR_NONE
	var cur := gi
	var guard := 0
	while guard < 64:
		guard += 1
		var d := int(_dist[cur])
		if d <= 0:
			return Protocol.DIR_NONE
		var nb := _find_next_node(cur, d)
		if nb < 0:
			return Protocol.DIR_NONE
		var dir := _horizontal_dir_between(cur, nb)
		if dir >= 0:
			return dir
		cur = nb
	return Protocol.DIR_NONE

## 流场目标是否为出口（false 表示无出口、以入口为目标）。
func is_target_exit() -> bool:
	_ensure_flow()
	return _target_is_exit

## 布局连通性校验：入口 → 至少一个货架 → 出口。返回问题列表（空 = 通过）。
func validate_layout() -> Array[String]:
	var issues: Array[String] = []
	var s1 = _s1()
	if s1 == null or not s1.has_method("get_floor_count") or not s1.has_method("get_floor_size") or not s1.has_method("get_kind"):
		issues.append("missing_grid（缺少网格系统 S1）")
		return issues
	_ensure_flow()
	var total := _kinds.size()
	var entrance_nodes: Array[int] = []
	var exit_nodes: Array[int] = []
	var shelf_nodes: Array[int] = []
	var shop_nodes: Array[int] = []
	for gi in total:
		var k := int(_kinds[gi])
		if k == Protocol.TILE_ENTRANCE:
			entrance_nodes.append(gi)
		elif k == Protocol.TILE_EXIT:
			exit_nodes.append(gi)
		elif k == Protocol.TILE_SHELF:
			shelf_nodes.append(gi)
		elif k == Protocol.TILE_SHOP:
			shop_nodes.append(gi)
	if entrance_nodes.is_empty():
		issues.append("missing_entrance（缺少入口）")
	if exit_nodes.is_empty():
		issues.append("missing_exit（缺少出口）")
	if shelf_nodes.is_empty() and shop_nodes.is_empty():
		issues.append("missing_shelf（缺少货架）")

	# 入口 → 出口连通性
	var connected := false
	if not entrance_nodes.is_empty() and not exit_nodes.is_empty():
		for gi in entrance_nodes:
			if int(_dist[gi]) >= 0:
				connected = true
				break
		if not connected:
			issues.append("entrance_disconnected_from_exit（入口与出口不连通）")

	# 货架 / 店铺是否紧邻可走格且在动线连通分量内（入口可到达）
	if not shelf_nodes.is_empty() or not shop_nodes.is_empty():
		var shelf_on_route := false
		for gi in shelf_nodes:
			if _shelf_touches_flow(gi):
				shelf_on_route = true
				break
		if not shelf_on_route:
			for gi in shop_nodes:
				if _shelf_touches_flow(gi):
					shelf_on_route = true
					break
		if not shelf_on_route:
			issues.append("no_shelf_on_route（动线未经过任何货架）")
	return issues

## 布局校验是否通过（快捷方式）。
func is_layout_valid() -> bool:
	return validate_layout().is_empty()

# ---------------------------------------------------------------------------
# 公开查询：顾客
# ---------------------------------------------------------------------------

func get_customer_count() -> int:
	return _customers.size()

## 顾客结构数组的深拷贝（调试 / 测试用；表现层优先用 get_customer_positions）。
func get_customers() -> Array:
	return _customers.duplicate(true)

## 表现层用：每个顾客的当前位置与状态。
## 每项：{id, floor, to_floor, cell, pos_milli, x, y, pos, want_type, state, bought}
func get_customer_positions() -> Array:
	var out: Array = []
	for c in _customers:
		var cell: Vector2i = c["cell"]
		var tcell: Vector2i = c["to_cell"]
		var pm := float(int(c["pos_milli"])) / 1000.0
		var fx := float(cell.x) + float(tcell.x - cell.x) * pm
		var fy := float(cell.y) + float(tcell.y - cell.y) * pm
		out.append({
			"id": int(c["id"]),
			"npc_id": int(c.get("npc_id", 0)),
			"floor": int(c["floor"]),
			"to_floor": int(c["to_floor"]),
			"cell": cell,
			"to_cell": tcell,
			"pos_milli": int(c["pos_milli"]),
			"x": fx,
			"y": fy,
			"pos": Vector2(fx, fy),
			"want_type": String(c["want_type"]),
			"state": String(c["state"]),
			"bought": bool(c["bought"]),
		})
	return out

# ---------------------------------------------------------------------------
# 存档
# ---------------------------------------------------------------------------

func to_dict() -> Dictionary:
	var arr: Array = []
	for c in _customers:
		var cell: Vector2i = c["cell"]
		var tcell: Vector2i = c["to_cell"]
		arr.append({
			"id": int(c["id"]),
			"npc_id": int(c.get("npc_id", 0)),
			"floor": int(c["floor"]),
			"cell": [cell.x, cell.y],
			"pos_milli": int(c["pos_milli"]),
			"want_type": String(c["want_type"]),
			"state": String(c["state"]),
			"bought": bool(c["bought"]),
			"wait_ticks": int(c["wait_ticks"]),
			"to_floor": int(c["to_floor"]),
			"to_cell": [tcell.x, tcell.y],
			"passed_wanted_shelf": bool(c["passed_wanted_shelf"]),
			"checked_out": bool(c["checked_out"]),
		})
	return {
		"version": SAVE_VERSION,
		"next_id": _next_id,
		"customers": arr,
		"spawn_timer": _spawn_timer,
		"day_ticks": _day_ticks_cached,
		"last_phase": _last_phase,
		"last_day": _last_day,
	}

func from_dict(d: Dictionary) -> bool:
	if d == null or not (d is Dictionary):
		return false
	if d.is_empty():
		# 空状态视为无变更（兼容仅聚合到空字典的读档）
		return true
	if not d.has("customers") or not (d["customers"] is Array):
		return false
	var raw_customers: Array = d["customers"]
	var parsed: Array[Dictionary] = []
	var seen_ids: Dictionary = {}
	var max_id := 0
	for item in raw_customers:
		if not (item is Dictionary):
			return false
		var it: Dictionary = item
		for req in ["id", "floor", "cell", "pos_milli", "want_type", "state", "bought", "wait_ticks"]:
			if not it.has(req):
				return false
		if not _is_num(it["id"]) or not _is_num(it["floor"]) or not _is_num(it["pos_milli"]) or not _is_num(it["wait_ticks"]):
			return false
		var cid := int(it["id"])
		var cfloor := int(it["floor"])
		var pos_milli := int(it["pos_milli"])
		var wait_ticks := int(it["wait_ticks"])
		if cid < 0 or cfloor < 0 or pos_milli < 0 or pos_milli > 999 or wait_ticks < 0:
			return false
		if seen_ids.has(cid):
			return false
		seen_ids[cid] = true
		if cid > max_id:
			max_id = cid
		var cell_raw = _parse_cell(it["cell"])
		if cell_raw == null:
			return false
		var cell: Vector2i = cell_raw
		if not (it["want_type"] is String) or not (it["state"] is String):
			return false
		var state := String(it["state"])
		if state != STATE_WALK and state != STATE_WAIT_CHECKOUT:
			return false
		if not (it["bought"] is bool):
			return false
		var to_floor := cfloor
		if it.has("to_floor"):
			if not _is_num(it["to_floor"]):
				return false
			to_floor = int(it["to_floor"])
			if to_floor < 0:
				return false
		var to_cell: Vector2i = cell
		if it.has("to_cell"):
			var tc_raw = _parse_cell(it["to_cell"])
			if tc_raw == null:
				return false
			to_cell = tc_raw
		var passed := false
		if it.has("passed_wanted_shelf"):
			if not (it["passed_wanted_shelf"] is bool):
				return false
			passed = bool(it["passed_wanted_shelf"])
		var checked := false
		if it.has("checked_out"):
			if not (it["checked_out"] is bool):
				return false
			checked = bool(it["checked_out"])
		var npc_id := 0
		if it.has("npc_id"):
			if not _is_num(it["npc_id"]):
				return false
			npc_id = int(it["npc_id"])
			if npc_id < 0:
				return false
		parsed.append({
			"id": cid,
			"npc_id": npc_id,
			"floor": cfloor,
			"cell": cell,
			"pos_milli": pos_milli,
			"want_type": String(it["want_type"]),
			"state": state,
			"bought": bool(it["bought"]),
			"wait_ticks": wait_ticks,
			"to_floor": to_floor,
			"to_cell": to_cell,
			"passed_wanted_shelf": passed,
			"checked_out": checked,
		})
	var new_timer := -1.0
	if d.has("spawn_timer"):
		if not _is_num(d["spawn_timer"]):
			return false
		new_timer = float(d["spawn_timer"])
	var new_day_ticks := 0
	if d.has("day_ticks"):
		if not _is_num(d["day_ticks"]):
			return false
		new_day_ticks = int(d["day_ticks"])
		if new_day_ticks < 0:
			return false
	var new_last_phase := -1
	if d.has("last_phase"):
		if not _is_num(d["last_phase"]):
			return false
		new_last_phase = int(d["last_phase"])
	var new_last_day := -1
	if d.has("last_day"):
		if not _is_num(d["last_day"]):
			return false
		new_last_day = int(d["last_day"])
	var new_next_id := max_id + 1
	if d.has("next_id"):
		if not _is_num(d["next_id"]):
			return false
		new_next_id = int(d["next_id"])
	if new_next_id <= max_id:
		new_next_id = max_id + 1

	# 全部校验通过后一次性提交
	_customers = parsed
	_next_id = new_next_id
	_spawn_timer = new_timer
	_day_ticks_cached = new_day_ticks
	_last_phase = new_last_phase
	_last_day = new_last_day
	_flow_dirty = true
	return true

# ---------------------------------------------------------------------------
# 配置 / 依赖访问
# ---------------------------------------------------------------------------

func _load_config() -> void:
	_tick_rate = DEFAULT_TICK_RATE
	_day_seconds_fallback = DEFAULT_DAY_SECONDS
	if _world == null:
		return
	var data = _world.get("data")
	if data == null or not data.has_method("get_balance"):
		return
	var bal: Dictionary = data.get_balance()
	if bal == null or bal.is_empty():
		return
	var tr = bal.get("tick_rate", DEFAULT_TICK_RATE)
	if tr is int or tr is float:
		_tick_rate = maxi(1, int(tr))
	var ds = bal.get("day_seconds", DEFAULT_DAY_SECONDS)
	if ds is int or ds is float:
		_day_seconds_fallback = maxf(1.0, float(ds))

func _rng() -> RandomNumberGenerator:
	if _world != null and _world.rng != null:
		return _world.rng.for_system(RNG_STREAM)
	return _local_rng

func _get_sys(id: String):
	if _world == null or not _world.has_method("get_system"):
		return null
	return _world.get_system(id)

func _s1():
	return _get_sys("S1_grid")

func _s7():
	return _get_sys("S7_retail")

func _s9():
	return _get_sys("S9_economy")

func _s10():
	return _get_sys("S10_day_cycle")

func _emit(type: StringName, payload: Dictionary) -> void:
	if _world != null and _world.events != null:
		_world.events.emit(type, payload)

func _record_lost_sale(reason: String, item_type: String) -> void:
	var s9 = _s9()
	if s9 == null or not s9.has_method("record_lost_sale"):
		return
	if item_type == "":
		item_type = "unknown"
	s9.record_lost_sale(reason, item_type)

func _is_num(v) -> bool:
	return v is int or v is float

func _parse_cell(v):
	if v is Array and (v as Array).size() >= 2:
		var a: Array = v
		if _is_num(a[0]) and _is_num(a[1]):
			return Vector2i(int(a[0]), int(a[1]))
		return null
	if v is Vector2i:
		return v
	return null

# ---------------------------------------------------------------------------
# 昼夜 / 生成
# ---------------------------------------------------------------------------

func _on_phase_change(phase: int, day: int) -> void:
	if phase == Protocol.PHASE_DAY:
		_day_ticks_cached = _query_day_ticks()
		_spawn_timer = -1.0
		_last_day = day
	else:
		_spawn_timer = -1.0
		if not _customers.is_empty():
			_evict_all(REASON_NIGHT)

func _query_day_ticks() -> int:
	var s10 = _s10()
	if s10 != null and s10.has_method("get_phase_ticks_total"):
		var t = s10.get_phase_ticks_total()
		if _is_num(t) and int(t) > 0:
			return int(t)
	return maxi(1, int(round(_day_seconds_fallback * float(_tick_rate))))

func _move_milli_per_tick() -> int:
	return maxi(1, int(round(SPEED_CELLS_PER_SEC * 1000.0 / float(_tick_rate))))

func _max_wait_ticks() -> int:
	return maxi(1, int(round(CHECKOUT_WAIT_SECONDS * float(_tick_rate))))

## 当天可售商品（data 中 kind == "product" 的物品，按 id 排序；无 data 时退回 S9 需求板）。
func _demand_item_ids() -> Array[String]:
	var out: Array[String] = []
	if _world != null:
		var data = _world.get("data")
		if data != null and data.has_method("get_all_items"):
			var all: Dictionary = data.get_all_items()
			for k in all.keys():
				var it = all[k]
				if it is Dictionary and String((it as Dictionary).get("kind", "")) == "product":
					out.append(String(k))
	if out.is_empty():
		var s9 = _s9()
		if s9 != null and s9.has_method("get_demand_board"):
			var board = s9.get_demand_board()
			if board is Dictionary:
				for k in (board as Dictionary).keys():
					out.append(String(k))
	if out.is_empty():
		for k in DEMAND_FALLBACK_ITEMS:
			out.append(k)
	out.sort()
	return out

## 有效需求列表：Array of [item_type, weight]，仅保留正需求。
func _collect_demands() -> Array:
	var out: Array = []
	var s9 = _s9()
	if s9 == null or not s9.has_method("get_effective_demand"):
		return out
	for it in _demand_item_ids():
		var raw = s9.get_effective_demand(it)
		if not _is_num(raw):
			continue
		var v := float(raw)
		if v > 0.0 and not is_nan(v) and not is_inf(v):
			out.append([it, v])
	return out

func set_auto_spawn(enabled: bool) -> void:
	_auto_spawn_enabled = enabled

func is_auto_spawn_enabled() -> bool:
	return _auto_spawn_enabled

func _update_spawning() -> void:
	if not _auto_spawn_enabled:
		return
	if _customers.size() >= MAX_CUSTOMERS:
		return
	var demands := _collect_demands()
	var total := 0.0
	for e in demands:
		total += float(e[1])
	if total <= 0.0:
		return
	var day_ticks := _day_ticks_cached
	if day_ticks <= 0:
		day_ticks = _query_day_ticks()
		_day_ticks_cached = day_ticks
	if day_ticks <= 0:
		return
	var interval := float(day_ticks) / total
	if _spawn_timer < 0.0:
		_spawn_timer = interval * _rng().randf_range(JITTER_MIN, JITTER_MAX)
	else:
		_spawn_timer -= 1.0
	var spawned := 0
	while _spawn_timer <= 0.0 and spawned < MAX_SPAWNS_PER_TICK:
		if _customers.size() >= MAX_CUSTOMERS:
			break
		if not _spawn_one(demands, total):
			_spawn_timer = 0.0
			break
		spawned += 1
		_spawn_timer += interval * _rng().randf_range(JITTER_MIN, JITTER_MAX)

func _spawn_one(demands: Array, total: float) -> bool:
	if _spawn_nodes.is_empty():
		return false
	var rng := _rng()
	var node_idx := _spawn_nodes[rng.randi_range(0, _spawn_nodes.size() - 1)]
	var s_floor := int(_node_floor[node_idx])
	var s_cell := _node_cell(node_idx)
	var roll := rng.randf() * total
	var acc := 0.0
	var want := String(demands[demands.size() - 1][0])
	for e in demands:
		acc += float(e[1])
		if roll <= acc:
			want = String(e[0])
			break
	var c := {
		"id": _next_id,
		"npc_id": 0,
		"floor": s_floor,
		"cell": s_cell,
		"pos_milli": 0,
		"want_type": want,
		"state": STATE_WALK,
		"bought": false,
		"wait_ticks": 0,
		"to_floor": s_floor,
		"to_cell": s_cell,
		"passed_wanted_shelf": false,
		"checked_out": false,
	}
	_next_id += 1
	_customers.append(c)
	_emit(Protocol.EVT_CUSTOMER_SPAWNED, {"id": int(c["id"]), "want_type": want, "npc_id": 0})
	return true

## 供 S11_npc 调用：为已购买的会员顾客生成一次光顾（从某个可达入口出发，按当前需求挑商品）。
## 没有入口/无需求/无可用动线时返回 false（不消耗 S11 的访问次数）。
func request_spawn_for_npc(npc_id: int, want_type: String = "") -> bool:
	if npc_id <= 0:
		return false
	_ensure_flow()
	if _spawn_nodes.is_empty():
		return false
	var want := want_type
	if want == "":
		var demands := _collect_demands()
		if demands.is_empty():
			return false
		var total := 0.0
		for e in demands:
			total += float(e[1])
		if total <= 0.0:
			return false
		var roll := _rng().randf() * total
		var acc := 0.0
		want = String(demands[demands.size() - 1][0])
		for e in demands:
			acc += float(e[1])
			if roll <= acc:
				want = String(e[0])
				break
	var rng := _rng()
	var node_idx := _spawn_nodes[rng.randi_range(0, _spawn_nodes.size() - 1)]
	var s_floor := int(_node_floor[node_idx])
	var s_cell := _node_cell(node_idx)
	var c := {
		"id": _next_id,
		"npc_id": npc_id,
		"floor": s_floor,
		"cell": s_cell,
		"pos_milli": 0,
		"want_type": want,
		"state": STATE_WALK,
		"bought": false,
		"wait_ticks": 0,
		"to_floor": s_floor,
		"to_cell": s_cell,
		"passed_wanted_shelf": false,
		"checked_out": false,
	}
	_next_id += 1
	_customers.append(c)
	_emit(Protocol.EVT_CUSTOMER_SPAWNED, {"id": int(c["id"]), "want_type": want, "npc_id": npc_id})
	return true

# ---------------------------------------------------------------------------
# 顾客推进
# ---------------------------------------------------------------------------

func _update_customers() -> void:
	var step_milli := _move_milli_per_tick()
	for i in range(_customers.size() - 1, -1, -1):
		var c: Dictionary = _customers[i]
		var alive := true
		if String(c["state"]) == STATE_WAIT_CHECKOUT:
			alive = _update_wait_checkout(c)
			if alive and String(c["state"]) == STATE_WALK:
				alive = _update_walk(c, step_milli)
		else:
			alive = _update_walk(c, step_milli)
		if not alive:
			_customers.remove_at(i)

func _update_wait_checkout(c: Dictionary) -> bool:
	c["wait_ticks"] = int(c["wait_ticks"]) + 1
	if _request_checkout(int(c["floor"]), c["cell"]):
		c["checked_out"] = true
		c["state"] = STATE_WALK
		c["wait_ticks"] = 0
		return true
	if int(c["wait_ticks"]) >= _max_wait_ticks():
		return _leave(c, REASON_CHECKOUT_FULL, REASON_CHECKOUT_FULL)
	return true

func _update_walk(c: Dictionary, budget_milli: int) -> bool:
	var guard := 0
	while guard < MAX_MOVES_PER_TICK:
		guard += 1
		if int(c["pos_milli"]) <= 0:
			c["pos_milli"] = 0
			var floor := int(c["floor"])
			var cell: Vector2i = c["cell"]
			if not _is_walkable_floor_cell(floor, cell):
				return _leave(c, REASON_NO_ROUTE, "" if bool(c["bought"]) else REASON_NO_ROUTE)
			var d := get_flow_distance(floor, cell)
			if d == 0:
				# 到达目标（出口；或无出口时的入口）
				if bool(c["bought"]):
					return _leave(c, REASON_BOUGHT, "")
				var why := REASON_OUT_OF_STOCK if bool(c["passed_wanted_shelf"]) else REASON_NO_ROUTE
				return _leave(c, why, why)
			if d < 0:
				return _leave(c, REASON_NO_ROUTE, "" if bool(c["bought"]) else REASON_NO_ROUTE)
			# 经过/停在紧邻货架的格：尝试购买（每人限购 1 件）
			_try_buy_adjacent(c)
			# 收银格：已购买且尚未结账时请求收银，被占则原地等待
			if bool(c["bought"]) and not bool(c["checked_out"]) and _is_checkout_kind(_kind_at(floor, cell)):
				if _request_checkout(floor, cell):
					c["checked_out"] = true
				else:
					c["state"] = STATE_WAIT_CHECKOUT
					c["wait_ticks"] = 0
					return true
			var st := next_step(floor, cell)
			if st.is_empty():
				return _leave(c, REASON_NO_ROUTE, "" if bool(c["bought"]) else REASON_NO_ROUTE)
			c["to_floor"] = int(st["floor"])
			c["to_cell"] = st["cell"]
		if budget_milli <= 0:
			return true
		var pos := int(c["pos_milli"])
		var remain := 1000 - pos
		if budget_milli < remain:
			c["pos_milli"] = pos + budget_milli
			return true
		budget_milli -= remain
		var tf := int(c["to_floor"])
		var tc: Vector2i = c["to_cell"]
		var cur_floor := int(c["floor"])
		var cur_cell: Vector2i = c["cell"]
		if tf < 0 or tf >= _floor_sizes.size() or (tf == cur_floor and tc == cur_cell):
			# 目标无效（布局已被拆改）→ 回到原地，下一轮重新寻路
			c["pos_milli"] = 0
			return true
		c["floor"] = tf
		c["cell"] = tc
		c["pos_milli"] = 0
		# 到达新格后继续循环处理该格交互
	return true

func _leave(c: Dictionary, reason: String, lost_reason: String) -> bool:
	if lost_reason != "":
		_record_lost_sale(lost_reason, String(c["want_type"]))
	_emit(Protocol.EVT_CUSTOMER_LEFT, {
		"id": int(c["id"]),
		"npc_id": int(c.get("npc_id", 0)),
		"bought": bool(c["bought"]),
		"reason": reason,
	})
	return false

func _evict_all(reason: String) -> void:
	for c in _customers:
		_emit(Protocol.EVT_CUSTOMER_LEFT, {
			"id": int(c["id"]),
			"npc_id": int(c.get("npc_id", 0)),
			"bought": bool(c["bought"]),
			"reason": reason,
		})
	_customers.clear()

# ---------------------------------------------------------------------------
# 购买 / 收银交互（S7）
# ---------------------------------------------------------------------------

func _try_buy_adjacent(c: Dictionary) -> void:
	if bool(c["bought"]):
		return
	var f := int(c["floor"])
	var cell: Vector2i = c["cell"]
	var want := String(c["want_type"])
	var s7 = _s7()
	var s1 = _s1()
	var checked: Dictionary = {}
	for d in 4:
		var nb: Vector2i = cell + Protocol.DIR_VECTORS[d]
		var ngi := _node_index(f, nb)
		if ngi < 0:
			continue
		var nkind := int(_kinds[ngi])
		if nkind == Protocol.TILE_SHOP:
			if checked.has(nb):
				continue
			checked[nb] = true
			var sst := _shop_item_state(f, nb, want)
			if sst == "other":
				continue
			c["passed_wanted_shelf"] = true
			var sres = _try_sell_at_shop(s7, f, nb, want)
			if _try_sell_ok(sres):
				c["bought"] = true
				return
			if sres is Dictionary and String((sres as Dictionary).get("reason", "")) == "out_of_stock":
				c["passed_wanted_shelf"] = true
			continue
		if nkind != Protocol.TILE_SHELF:
			continue
		var anchor := nb
		if s1 != null and s1.has_method("get_anchor"):
			anchor = s1.get_anchor(f, nb)
		if checked.has(anchor):
			continue
		checked[anchor] = true
		var st := _shelf_item_state(f, nb, anchor, want)
		if st == "other":
			continue
		c["passed_wanted_shelf"] = true
		if s7 == null or not s7.has_method("try_sell"):
			continue
		var res = s7.try_sell(f, anchor, want)
		if _try_sell_ok(res):
			c["bought"] = true
			return
		if res is Dictionary and String((res as Dictionary).get("reason", "")) == "out_of_stock":
			c["passed_wanted_shelf"] = true

func _try_sell_ok(res) -> bool:
	if res is Dictionary:
		return bool((res as Dictionary).get("ok", false))
	if res is bool:
		return res
	return false

## 判断相邻货架对 want_type 的关系：
##   "has"    有该商品库存（应尝试 try_sell）
##   "offers" 是该商品货架但当前无货（声明/记录里有该类型但数量为 0）
##   "empty"  货架完全为空且无类型信息（视为可能的该商品货架空置/售罄）
##   "other"  明显是其它商品或无法判断
func _shelf_item_state(f: int, shelf_cell: Vector2i, anchor: Vector2i, want: String) -> String:
	var s7 = _s7()
	var has := false
	var offers := false
	var known_other := false
	var api_seen := false
	if s7 != null:
		if s7.has_method("has_stock"):
			api_seen = true
			if _to_bool_safe(s7.has_stock(f, anchor, want)) or _to_bool_safe(s7.has_stock(f, shelf_cell, want)):
				has = true
		if s7.has_method("get_shelf_stock"):
			api_seen = true
			var stock = s7.get_shelf_stock(f, anchor)
			if stock is Dictionary:
				var sd: Dictionary = stock
				for k in sd.keys():
					var key := String(k)
					var cnt := int(sd[k]) if _is_num(sd[k]) else 0
					if key == want:
						if cnt > 0:
							has = true
						else:
							offers = true
					elif cnt > 0:
						known_other = true
		if not has and s7.has_method("get_shelf_types"):
			api_seen = true
			var types = s7.get_shelf_types(f, anchor)
			if types is Array:
				for t in types:
					var ts := String(t)
					if ts == want:
						offers = true
					elif ts != "":
						known_other = true
		if not has and s7.has_method("get_shelf_type"):
			var one = s7.get_shelf_type(f, anchor)
			if one is String and String(one) != "":
				if String(one) == want:
					offers = true
				else:
					known_other = true
	if has:
		return "has"
	if offers:
		return "offers"
	# S1 元数据可能记录了货架品类
	var declared := ""
	var s1 = _s1()
	if s1 != null and s1.has_method("get_meta"):
		var m = s1.get_meta(f, anchor)
		if m is Dictionary:
			declared = _meta_item_type(m)
	if declared != "":
		return "offers" if declared == want else "other"
	if known_other:
		return "other"
	if api_seen and s7 != null and (s7.has_method("get_shelf_total") or s7.has_method("get_shelf_stock") or s7.has_method("get_shelf_types")):
		return "empty"
	return "other"

## 店铺对 want_type 的关系："has" 有货 / "offers" 卖但无货 / "other" 不卖。
func _shop_item_state(f: int, shop_cell: Vector2i, want: String) -> String:
	var s7 = _s7()
	var sells: Array = []
	var stock: Dictionary = {}
	var has_stock := false
	var api_seen := false
	if s7 != null:
		if s7.has_method("get_shop_state"):
			api_seen = true
			var st = s7.get_shop_state(f, shop_cell)
			if st is Dictionary and not (st as Dictionary).is_empty():
				var sd: Dictionary = st
				var raw_sells = sd.get("sells", [])
				if raw_sells is Array:
					for t in raw_sells:
						sells.append(String(t))
				var raw_stock = sd.get("stock", {})
				if raw_stock is Dictionary:
					stock = raw_stock
		if sells.is_empty() and s7.has_method("get_shop_stock"):
			api_seen = true
			var raw2 = s7.get_shop_stock(f, shop_cell)
			if raw2 is Dictionary:
				stock = raw2
		if sells.is_empty():
			var sid := _shop_id_at(f, shop_cell)
			if sid != "":
				sells = _shop_sells_for(sid)
		if s7.has_method("has_shop_stock"):
			api_seen = true
			if _to_bool_safe(s7.has_shop_stock(f, shop_cell, want)):
				has_stock = true
		if stock.has(want) and _is_num(stock[want]) and int(stock[want]) > 0:
			has_stock = true
	if has_stock:
		return "has"
	if sells.has(want):
		return "offers"
	if not sells.is_empty():
		return "other"
	if not stock.is_empty():
		for k in stock.keys():
			if String(k) == want and _is_num(stock[k]) and int(stock[k]) > 0:
				return "has"
			if _is_num(stock[k]) and int(stock[k]) > 0:
				return "other"
		return "offers" if api_seen else "other"
	# 没有 S7 店铺接口时退回数据定义
	var sid2 := _shop_id_at(f, shop_cell)
	if sid2 != "":
		var sells2 := _shop_sells_for(sid2)
		if sells2.has(want):
			return "offers"
		if not sells2.is_empty():
			return "other"
	return "other"

func _try_sell_at_shop(s7, f: int, shop_cell: Vector2i, want: String):
	if s7 == null:
		return {"ok": false, "reason": "no_shop"}
	if s7.has_method("try_sell_shop"):
		return s7.try_sell_shop(f, shop_cell, want)
	if s7.has_method("try_sell"):
		return s7.try_sell(f, shop_cell, want)
	return {"ok": false, "reason": "no_shop"}

func _shop_id_at(f: int, cell: Vector2i) -> String:
	var s1 = _s1()
	if s1 != null:
		if s1.has_method("get_shop_id"):
			var sid = s1.get_shop_id(f, cell)
			if sid is String:
				return String(sid)
		if s1.has_method("get_meta"):
			var m = s1.get_meta(f, cell)
			if m is Dictionary:
				for key in ["shop", "shop_id", "machine", "machine_id", "id", "type"]:
					if (m as Dictionary).has(key) and (m as Dictionary)[key] != null:
						var s := String((m as Dictionary)[key])
						if s != "":
							return s
	return ""

func _shop_sells_for(shop_id: String) -> Array:
	var out: Array = []
	if _world == null or _world.data == null:
		return out
	var def = _world.data.get_machine(shop_id)
	if not (def is Dictionary) or (def as Dictionary).is_empty():
		return out
	if String((def as Dictionary).get("category", "")) != "shop":
		return out
	var raw = (def as Dictionary).get("sells", [])
	if raw is Array:
		for t in raw:
			out.append(String(t))
	return out

func _meta_item_type(meta: Dictionary) -> String:
	for key in ["item_type", "item", "product", "product_type", "item_id", "sku", "wants"]:
		if meta.has(key) and meta[key] != null:
			var s := String(meta[key])
			if s != "":
				return s
	return ""

func _to_bool_safe(v) -> bool:
	if v is bool:
		return v
	if v is int or v is float:
		return float(v) != 0.0
	return false

## 调用 S7.request_checkout；S7 缺失/无方法时视为可直接通过。
func _request_checkout(floor: int, cell: Vector2i) -> bool:
	var s7 = _s7()
	if s7 == null or not s7.has_method("request_checkout"):
		return true
	var r = s7.request_checkout(floor, cell)
	if r == null:
		return true
	if r is bool:
		return r
	return bool(r)

# ---------------------------------------------------------------------------
# 动线图 / 流场内部实现
# ---------------------------------------------------------------------------

func _clear_flow_arrays() -> void:
	_floor_sizes.clear()
	_floor_offsets = PackedInt32Array()
	_kinds = PackedByteArray()
	_walkable = PackedByteArray()
	_node_floor = PackedInt32Array()
	_dist = PackedInt32Array()
	_spawn_nodes = PackedInt32Array()
	_target_is_exit = false

func _is_walk_kind(k: int) -> bool:
	for wk in WALK_KINDS:
		if k == wk:
			return true
	return false

func _is_checkout_kind(k: int) -> bool:
	return k == Protocol.TILE_CHECKOUT or k == Protocol.TILE_AUTO_CHECKOUT

## 竖向交通设施：扶梯 / 楼梯间 / 电梯（相邻层同坐标可走格之间可上下）。
func _is_vertical_connector(k: int) -> bool:
	return k == Protocol.TILE_ESCALATOR or k == Protocol.TILE_STAIRS or k == Protocol.TILE_STAIRS_DOUBLE or k == Protocol.TILE_ELEVATOR

## 标记脏：优先用 S1 的脏楼层窥探（不消费，S1.step 末尾自行清空），并比较楼层几何签名。
func _sync_layout_dirty() -> void:
	var s1 = _s1()
	if s1 == null:
		if _flow_built:
			_flow_dirty = true
		return
	if s1.has_method("get_layout_version"):
		# 快速路径：S1 布局版本号 O(1) 判断是否有变化（避免每步扫描整层/整楼）
		if int(s1.get_layout_version()) != _seen_layout_version:
			_flow_dirty = true
		if s1.has_method("get_floor_count") and s1.has_method("get_floor_size"):
			if _geom_sig(s1) != _layout_sig:
				_flow_dirty = true
		return
	if s1.has_method("is_floor_dirty") and s1.has_method("get_floor_count"):
		var fc := int(s1.get_floor_count())
		for f in fc:
			if s1.is_floor_dirty(f):
				_flow_dirty = true
				break
	if s1.has_method("get_floor_count") and s1.has_method("get_floor_size"):
		var sig := _geom_sig(s1)
		if sig != _layout_sig:
			_flow_dirty = true
	elif not s1.has_method("is_floor_dirty"):
		# 没有脏标记接口时退化为每次校验 kind 布局摘要
		if _compute_kinds_sig(s1) != _last_kinds_sig:
			_flow_dirty = true

func _geom_sig(s1) -> String:
	var fc := int(s1.get_floor_count())
	var parts: PackedStringArray = PackedStringArray()
	parts.append(str(fc))
	for f in fc:
		var sz: Vector2i = s1.get_floor_size(f)
		parts.append("%dx%d" % [sz.x, sz.y])
	return "|".join(parts)

func _compute_kinds_sig(s1) -> int:
	if not s1.has_method("get_floor_count") or not s1.has_method("get_floor_size") or not s1.has_method("get_kind"):
		return 0
	var h := 17
	var fc := int(s1.get_floor_count())
	for f in fc:
		var sz: Vector2i = s1.get_floor_size(f)
		for y in sz.y:
			for x in sz.x:
				h = int((h * 31 + int(s1.get_kind(f, Vector2i(x, y)))) & 0x7fffffff)
	return h

func _ensure_flow() -> void:
	_sync_layout_dirty()
	if _flow_dirty or not _flow_built:
		_rebuild_flow()

func _rebuild_flow() -> void:
	_flow_built = true
	_flow_dirty = false
	_clear_flow_arrays()
	var s1 = _s1()
	if s1 == null or not s1.has_method("get_floor_count") or not s1.has_method("get_floor_size") or not s1.has_method("get_kind"):
		_layout_sig = ""
		return
	var fc := int(s1.get_floor_count())
	_layout_sig = _geom_sig(s1)
	if fc <= 0:
		return
	var offsets := PackedInt32Array()
	offsets.resize(fc)
	var total := 0
	for f in fc:
		var sz: Vector2i = s1.get_floor_size(f)
		if sz.x < 0:
			sz.x = 0
		if sz.y < 0:
			sz.y = 0
		_floor_sizes.append(sz)
		offsets[f] = total
		total += sz.x * sz.y
	_floor_offsets = offsets
	_kinds.resize(total)
	_walkable.resize(total)
	_node_floor.resize(total)
	_dist.resize(total)
	_dist.fill(-1)
	# 可走格查表：kind → 0/1（避免每格线性遍历 WALK_KINDS）
	var walk_lut := PackedByteArray()
	walk_lut.resize(256)
	walk_lut.fill(0)
	for wk in WALK_KINDS:
		if int(wk) >= 0 and int(wk) < 256:
			walk_lut[int(wk)] = 1
	var bulk_kinds: bool = s1.has_method("get_floor_kinds")
	var bulk_openings: bool = s1.has_method("get_floor_openings")
	for f in fc:
		var sz2: Vector2i = _floor_sizes[f]
		var w := sz2.x
		var h := sz2.y
		var off := int(offsets[f])
		var n := w * h
		if bulk_kinds:
			# 批量路径：整层一次取 kind / openings 的 PackedByteArray，紧密循环填充（逐格调 S1 方法在 10 层大楼上会卡 ~300ms）
			var fk: PackedByteArray = s1.get_floor_kinds(f)
			if fk.size() == n:
				var fo: PackedByteArray = s1.get_floor_openings(f) if bulk_openings else PackedByteArray()
				var has_fo: bool = fo.size() == n
				for i in n:
					var k := int(fk[i])
					var gi := off + i
					_kinds[gi] = k
					var open_cell: bool = has_fo and fo[i] != 0
					_walkable[gi] = 1 if (walk_lut[k] != 0 or open_cell) else 0
					_node_floor[gi] = f
				continue
		for y in h:
			for x in w:
				var k := int(s1.get_kind(f, Vector2i(x, y)))
				if k < 0 or k > 255:
					k = 0
				var gi := off + y * w + x
				_kinds[gi] = k
				var open_cell := false
				if s1.has_method("is_stairwell_opening"):
					var op = s1.is_stairwell_opening(f, Vector2i(x, y))
					open_cell = bool(op) if op != null else false
				_walkable[gi] = 1 if (walk_lut[k] != 0 or open_cell) else 0
				_node_floor[gi] = f
	if s1.has_method("get_layout_version"):
		_seen_layout_version = int(s1.get_layout_version())
		_last_kinds_sig = 0
	else:
		_last_kinds_sig = _compute_kinds_sig(s1)

	# 种子：所有出口；无出口时所有入口
	var has_exit := false
	for gi in total:
		if int(_kinds[gi]) == Protocol.TILE_EXIT:
			has_exit = true
			break
	_target_is_exit = has_exit
	var seed_kind := Protocol.TILE_EXIT if has_exit else Protocol.TILE_ENTRANCE
	var queue: Array[int] = []
	for gi in total:
		if int(_kinds[gi]) == seed_kind and _walkable[gi] != 0:
			_dist[gi] = 0
			queue.append(gi)
	var head := 0
	while head < queue.size():
		var cur: int = queue[head]
		head += 1
		var nd := int(_dist[cur]) + 1
		var f := int(_node_floor[cur])
		var sz3: Vector2i = _floor_sizes[f]
		var w3 := sz3.x
		var h3 := sz3.y
		var off3 := int(_floor_offsets[f])
		var local := cur - off3
		@warning_ignore("integer_division")
		var y3 := local / w3
		var x3 := local - y3 * w3
		if x3 > 0:
			_bfs_push(off3 + local - 1, nd, queue)
		if x3 + 1 < w3:
			_bfs_push(off3 + local + 1, nd, queue)
		if y3 > 0:
			_bfs_push(off3 + local - w3, nd, queue)
		if y3 + 1 < h3:
			_bfs_push(off3 + local + w3, nd, queue)
		# 竖向：扶梯 / 楼梯间 / 电梯连接上下相邻层同坐标可走格（对称：任一侧为竖向设施即可）
		var kcur := int(_kinds[cur])
		for df in [-1, 1]:
			var nf: int = f + int(df)
			if nf < 0 or nf >= fc:
				continue
			var nsz: Vector2i = _floor_sizes[nf]
			if x3 >= nsz.x or y3 >= nsz.y:
				continue
			var ngi := int(_floor_offsets[nf]) + y3 * nsz.x + x3
			if _walkable[ngi] == 0:
				continue
			if not _is_vertical_connector(kcur) and not _is_vertical_connector(int(_kinds[ngi])):
				continue
			_bfs_push(ngi, nd, queue)
		# 电梯井快线：同坐标任意两个 ELEVATOR 楼层直接相连（可跨多层）
		if kcur == Protocol.TILE_ELEVATOR:
			for nf2 in fc:
				if nf2 == f:
					continue
				var nsz2: Vector2i = _floor_sizes[nf2]
				if x3 >= nsz2.x or y3 >= nsz2.y:
					continue
				var ngi2 := int(_floor_offsets[nf2]) + y3 * nsz2.x + x3
				if _walkable[ngi2] == 0 or int(_kinds[ngi2]) != Protocol.TILE_ELEVATOR:
					continue
				_bfs_push(ngi2, nd, queue)

	# 可生成顾客的入口：入口且流场可达（有出口时即能走到出口）
	for gi in total:
		if int(_kinds[gi]) == Protocol.TILE_ENTRANCE and int(_dist[gi]) >= 0:
			_spawn_nodes.append(gi)

func _bfs_push(gi: int, nd: int, queue: Array[int]) -> void:
	if _walkable[gi] != 0 and int(_dist[gi]) < 0:
		_dist[gi] = nd
		queue.append(gi)

func _node_index(floor: int, cell: Vector2i) -> int:
	if floor < 0 or floor >= _floor_sizes.size():
		return -1
	var sz: Vector2i = _floor_sizes[floor]
	if cell.x < 0 or cell.y < 0 or cell.x >= sz.x or cell.y >= sz.y:
		return -1
	return int(_floor_offsets[floor]) + cell.y * sz.x + cell.x

func _node_cell(gi: int) -> Vector2i:
	var f := int(_node_floor[gi])
	var sz: Vector2i = _floor_sizes[f]
	var local := gi - int(_floor_offsets[f])
	@warning_ignore("integer_division")
	var y := local / sz.x
	var x := local - y * sz.x
	return Vector2i(x, y)

func _horizontal_dir_between(a: int, b: int) -> int:
	var fa := int(_node_floor[a])
	var fb := int(_node_floor[b])
	if fa != fb:
		return Protocol.DIR_NONE
	var w := _floor_sizes[fa].x
	var diff := b - a
	if diff == 1:
		return Protocol.DIR_EAST
	if diff == -1:
		return Protocol.DIR_WEST
	if diff == w:
		return Protocol.DIR_SOUTH
	if diff == -w:
		return Protocol.DIR_NORTH
	return Protocol.DIR_NONE

## 在流场中找 gi 的下一节点（dist - 1 的邻居）；找不到返回 -1。
func _find_next_node(gi: int, d: int) -> int:
	var target_d := d - 1
	var f := int(_node_floor[gi])
	var sz: Vector2i = _floor_sizes[f]
	var w := sz.x
	var h := sz.y
	var off := int(_floor_offsets[f])
	var local := gi - off
	@warning_ignore("integer_division")
	var y := local / w
	var x := local - y * w
	# 同层：按 N, E, S, W 优先级
	if y > 0:
		var n0 := gi - w
		if _walkable[n0] != 0 and int(_dist[n0]) == target_d:
			return n0
	if x + 1 < w:
		var n1 := gi + 1
		if _walkable[n1] != 0 and int(_dist[n1]) == target_d:
			return n1
	if y + 1 < h:
		var n2 := gi + w
		if _walkable[n2] != 0 and int(_dist[n2]) == target_d:
			return n2
	if x > 0:
		var n3 := gi - 1
		if _walkable[n3] != 0 and int(_dist[n3]) == target_d:
			return n3
	# 跨层（扶梯 / 楼梯间 / 电梯：相邻楼层）
	var kcur := int(_kinds[gi])
	for df in [-1, 1]:
		var nf: int = f + int(df)
		if nf < 0 or nf >= _floor_sizes.size():
			continue
		var nsz: Vector2i = _floor_sizes[nf]
		if x >= nsz.x or y >= nsz.y:
			continue
		var ngi := int(_floor_offsets[nf]) + y * nsz.x + x
		if _walkable[ngi] == 0 or int(_dist[ngi]) != target_d:
			continue
		if not _is_vertical_connector(kcur) and not _is_vertical_connector(int(_kinds[ngi])):
			continue
		return ngi
	# 电梯井快线（跨多层：同坐标其它 ELEVATOR 楼层）
	if kcur == Protocol.TILE_ELEVATOR:
		for nf2 in _floor_sizes.size():
			if nf2 == f:
				continue
			var nsz2: Vector2i = _floor_sizes[nf2]
			if x >= nsz2.x or y >= nsz2.y:
				continue
			var ngi2 := int(_floor_offsets[nf2]) + y * nsz2.x + x
			if _walkable[ngi2] == 0 or int(_dist[ngi2]) != target_d:
				continue
			if int(_kinds[ngi2]) != Protocol.TILE_ELEVATOR:
				continue
			return ngi2
	return -1

func _kind_at(floor: int, cell: Vector2i) -> int:
	var gi := _node_index(floor, cell)
	if gi < 0:
		return Protocol.TILE_EMPTY
	return int(_kinds[gi])

func _is_walkable_floor_cell(floor: int, cell: Vector2i) -> bool:
	var gi := _node_index(floor, cell)
	return gi >= 0 and _walkable[gi] != 0

## 货架格 gi 是否紧邻可走格且该格在流场连通分量内（可达目标）。
func _shelf_touches_flow(gi: int) -> bool:
	var f := int(_node_floor[gi])
	var sz: Vector2i = _floor_sizes[f]
	var w := sz.x
	var h := sz.y
	var off := int(_floor_offsets[f])
	var local := gi - off
	@warning_ignore("integer_division")
	var y := local / w
	var x := local - y * w
	if y > 0:
		var n0 := gi - w
		if _walkable[n0] != 0 and int(_dist[n0]) >= 0:
			return true
	if x + 1 < w:
		var n1 := gi + 1
		if _walkable[n1] != 0 and int(_dist[n1]) >= 0:
			return true
	if y + 1 < h:
		var n2 := gi + w
		if _walkable[n2] != 0 and int(_dist[n2]) >= 0:
			return true
	if x > 0:
		var n3 := gi - 1
		if _walkable[n3] != 0 and int(_dist[n3]) >= 0:
			return true
	return false
