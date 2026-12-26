extends Node
## 建造交互核心：工具状态机 + 放置/拆除/拖拽铺带 + 鼠标键盘输入 + 悬停预览联动。
##
## 公开 API（toolbar、测试与 main 依赖）：
##   setup(world, view)                                  view 可为 null（无头测试）
##   select_tool(tool_id) / get_tool_id() / get_tool_name() / get_tools()
##   rotate() / get_dir() / get_dir_name()
##   add_floor() / expand_floor()
##   place_at(cell, floor=-1) -> bool
##   demolish_at(cell, floor=-1) -> bool
##   drag_belt_step(from_cell, to_cell, floor=-1) -> bool
##   get_hover_cell() -> Vector2i（无悬停时 (-1,-1)）
##
## 命令全部走 world.queue_command（下一个 step 生效）；放置前用 grid.can_place + 现金预检。
## 所有 world 系统获取均做 null / has_method 防护。

const Protocol = preload("res://src/core/protocol.gd")

signal tool_changed(tool_id: String)
signal dir_changed(dir: int)

## 1-9 快捷键对应的工具顺序（常用建造工具）。
const HOTKEY_TOOLS := [
	"belt", "vertical_belt", "source", "mill", "kneader",
	"bread_oven", "cake_oven", "shelf", "splitter",
]

var _world = null
var _view = null

var _tools: Array[Dictionary] = []
var _tool_index: Dictionary = {}
var _current_id: String = "belt"
var _dir: int = Protocol.DIR_EAST

# ---- 悬停 / 拖拽状态 ----
var _hover_cell: Vector2i = Vector2i(-1, -1)
var _hover_floor: int = 0
var _hover_active: bool = false
var _dragging: bool = false
var _last_cell: Vector2i = Vector2i(-1, -1)

func _init() -> void:
	_build_tools()

func _ready() -> void:
	set_process_unhandled_input(true)

func _build_tools() -> void:
	_tools.clear()
	_tool_index.clear()
	_add_tool("belt", "传送带", Protocol.TILE_BELT, Protocol.DIR_EAST, {})
	_add_tool("vertical_belt", "垂直带", Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP, {})
	_add_tool("source", "进货口", Protocol.TILE_SOURCE, Protocol.DIR_EAST, {})
	_add_tool("farm", "微型农田", Protocol.TILE_MACHINE, Protocol.DIR_EAST, {"machine": "farm"})
	_add_tool("mill", "磨粉机", Protocol.TILE_MACHINE, Protocol.DIR_EAST, {"machine": "mill"})
	_add_tool("kneader", "和面机", Protocol.TILE_MACHINE, Protocol.DIR_EAST, {"machine": "kneader"})
	_add_tool("bread_oven", "面包炉", Protocol.TILE_MACHINE, Protocol.DIR_EAST, {"machine": "bread_oven"})
	_add_tool("cake_oven", "蛋糕炉", Protocol.TILE_MACHINE, Protocol.DIR_EAST, {"machine": "cake_oven"})
	_add_tool("shelf", "货架", Protocol.TILE_SHELF, Protocol.DIR_EAST, {})
	_add_tool("splitter", "分流器", Protocol.TILE_SPLITTER, Protocol.DIR_EAST, {})
	_add_tool("merger", "合流器", Protocol.TILE_MERGER, Protocol.DIR_EAST, {})
	_add_tool("scrap_recycler", "废料回收", Protocol.TILE_RECYCLE_SCRAP, Protocol.DIR_EAST, {})
	_add_tool("cash_recycler", "低价回收", Protocol.TILE_RECYCLE_CASH, Protocol.DIR_EAST, {})
	_add_tool("walkway", "通道", Protocol.TILE_WALKWAY, Protocol.DIR_NONE, {})
	_add_tool("entrance", "入口", Protocol.TILE_ENTRANCE, Protocol.DIR_NONE, {})
	_add_tool("exit", "出口", Protocol.TILE_EXIT, Protocol.DIR_NONE, {})
	_add_tool("escalator", "扶梯", Protocol.TILE_ESCALATOR, Protocol.DIR_NONE, {})
	_add_tool("checkout", "收银台", Protocol.TILE_CHECKOUT, Protocol.DIR_NONE, {})
	_add_tool("auto_checkout", "自动收银", Protocol.TILE_AUTO_CHECKOUT, Protocol.DIR_NONE, {})
	_add_tool("demolish", "拆除", -1, Protocol.DIR_NONE, {})

func _add_tool(id: String, tool_name: String, kind: int, dir: int, meta: Dictionary) -> void:
	var entry: Dictionary = {
		"id": id,
		"name": tool_name,
		"kind": kind,
		"dir": dir,
		"meta": meta.duplicate(true),
	}
	_tool_index[id] = _tools.size()
	_tools.append(entry)

# ============================================================================
# 公开 API
# ============================================================================

func setup(world, view) -> void:
	_world = world
	_view = view
	if _tools.is_empty():
		_build_tools()
	_current_id = "belt"
	_dir = Protocol.DIR_EAST
	_dragging = false
	_last_cell = Vector2i(-1, -1)
	_hover_cell = Vector2i(-1, -1)
	_hover_active = false
	_hover_floor = _current_floor()
	set_process_unhandled_input(true)

func select_tool(tool_id: String) -> void:
	if not _tool_index.has(tool_id):
		return
	if _current_id != tool_id:
		_dragging = false
		_last_cell = Vector2i(-1, -1)
	_current_id = tool_id
	var tool: Dictionary = _tool(_current_id)
	_dir = int(tool.get("dir", Protocol.DIR_NONE))
	tool_changed.emit(_current_id)
	dir_changed.emit(_dir)
	_refresh_hover_preview()

func get_tool_id() -> String:
	return _current_id

func get_tool_name() -> String:
	return String(_tool(_current_id).get("name", ""))

func get_tools() -> Array:
	var out: Array = []
	for e in _tools:
		out.append((e as Dictionary).duplicate(true))
	return out

func rotate() -> void:
	var kind: int = int(_tool(_current_id).get("kind", -1))
	if kind == Protocol.TILE_VERTICAL_BELT:
		_dir = Protocol.VERT_DOWN if _dir == Protocol.VERT_UP else Protocol.VERT_UP
	elif _has_2d_dir(kind):
		_dir = (_dir + 1) % 4
	else:
		return
	dir_changed.emit(_dir)
	_refresh_hover_preview()

func get_dir() -> int:
	return _dir

func get_dir_name() -> String:
	# 垂直带的 VERT_UP/VERT_DOWN 与 2D 方向的 0/1 数值重叠，必须按当前工具类型区分解释。
	var kind: int = int(_tool(_current_id).get("kind", -1))
	if kind == Protocol.TILE_VERTICAL_BELT:
		return "下" if _dir == Protocol.VERT_DOWN else "上"
	match _dir:
		Protocol.DIR_NORTH:
			return "↑"
		Protocol.DIR_EAST:
			return "→"
		Protocol.DIR_SOUTH:
			return "↓"
		Protocol.DIR_WEST:
			return "←"
		_:
			return "—"

func add_floor() -> void:
	if not _can_queue():
		return
	_world.queue_command(Protocol.CMD_ADD_FLOOR, {})

func expand_floor() -> void:
	if not _can_queue():
		return
	_world.queue_command(Protocol.CMD_EXPAND_FLOOR, {"floor": _current_floor()})

## 当前工具（非 demolish）在目标格放置。先 can_place + 现金检查，通过才入队并返回 true。
func place_at(cell: Vector2i, floor: int = -1) -> bool:
	if _is_demolish():
		return false
	var tool: Dictionary = _tool(_current_id)
	var kind: int = int(tool.get("kind", -1))
	if kind < 0:
		return false
	var dir: int = _dir
	var meta: Dictionary = tool.get("meta", {})
	var f: int = floor if floor >= 0 else _current_floor()
	if not _check_place(cell, f, kind, dir, meta):
		return false
	if not _can_queue():
		return false
	_world.queue_command(Protocol.CMD_PLACE_TILE, {
		"floor": f,
		"cell": cell,
		"kind": kind,
		"dir": dir,
		"meta": meta.duplicate(true),
	})
	return true

## 目标格非空则入队拆除并返回 true；空格 / 无网格返回 false。
func demolish_at(cell: Vector2i, floor: int = -1) -> bool:
	var f: int = floor if floor >= 0 else _current_floor()
	if not _is_occupied(cell, f):
		return false
	if not _can_queue():
		return false
	_world.queue_command(Protocol.CMD_REMOVE_TILE, {"floor": f, "cell": cell})
	return true

## 拖拽铺带：from → to 必须正交相邻；以该方向在 to_cell 放置传送带（预检 can_place + 现金）。
func drag_belt_step(from_cell: Vector2i, to_cell: Vector2i, floor: int = -1) -> bool:
	var delta: Vector2i = to_cell - from_cell
	if absi(delta.x) + absi(delta.y) != 1:
		return false
	var dir: int = Protocol.DIR_EAST
	if delta.x > 0:
		dir = Protocol.DIR_EAST
	elif delta.x < 0:
		dir = Protocol.DIR_WEST
	elif delta.y > 0:
		dir = Protocol.DIR_SOUTH
	else:
		dir = Protocol.DIR_NORTH
	var f: int = floor if floor >= 0 else _current_floor()
	var meta: Dictionary = {}
	if not _check_place(to_cell, f, Protocol.TILE_BELT, dir, meta):
		return false
	if not _can_queue():
		return false
	_world.queue_command(Protocol.CMD_PLACE_TILE, {
		"floor": f,
		"cell": to_cell,
		"kind": Protocol.TILE_BELT,
		"dir": dir,
		"meta": meta,
	})
	return true

## 最近一次悬停的格子；无悬停返回 Vector2i(-1, -1)。
func get_hover_cell() -> Vector2i:
	if not _hover_active:
		return Vector2i(-1, -1)
	return _hover_cell

# ============================================================================
# 内部：系统访问与校验（全部 null / has_method 防护）
# ============================================================================

func _tool(tool_id: String) -> Dictionary:
	if _tool_index.has(tool_id):
		return _tools[int(_tool_index[tool_id])]
	return {}

func _is_demolish() -> bool:
	return _current_id == "demolish"

func _has_2d_dir(kind: int) -> bool:
	match kind:
		Protocol.TILE_BELT, Protocol.TILE_MACHINE, Protocol.TILE_SHELF, Protocol.TILE_SOURCE, \
				Protocol.TILE_SPLITTER, Protocol.TILE_MERGER, Protocol.TILE_RECYCLE_SCRAP, \
				Protocol.TILE_RECYCLE_CASH:
			return true
	return false

func _view_valid():
	if _view == null:
		return null
	if not is_instance_valid(_view):
		return null
	return _view

func _current_floor() -> int:
	var v = _view_valid()
	if v != null and v.has_method("get_floor"):
		var f = v.get_floor()
		if f is int or f is float:
			return int(f)
	return 0

func _get_system(id: String):
	if _world == null or not is_instance_valid(_world):
		return null
	if not _world.has_method("get_system"):
		return null
	return _world.get_system(id)

func _get_grid():
	return _get_system("S1_grid")

func _can_queue() -> bool:
	if _world == null or not is_instance_valid(_world):
		return false
	return _world.has_method("queue_command")

func _get_cash():
	var econ = _get_system("S9_economy")
	if econ != null and econ.has_method("get_cash"):
		var c = econ.get_cash()
		if c is int or c is float:
			return int(c)
	return null

func _can_afford(cost: int) -> bool:
	if cost <= 0:
		return true
	var cash = _get_cash()
	if cash == null:
		return true
	return int(cash) >= cost

func _check_place(cell: Vector2i, floor: int, kind: int, dir: int, meta: Dictionary) -> bool:
	var grid = _get_grid()
	if grid == null or not grid.has_method("can_place"):
		return false
	var chk = grid.can_place(floor, cell, kind, dir, meta)
	if not (chk is Dictionary):
		return false
	if not bool((chk as Dictionary).get("ok", false)):
		return false
	var cost: int = 0
	if grid.has_method("get_tile_cost"):
		var c = grid.get_tile_cost(kind, meta)
		if c is int or c is float:
			cost = int(c)
	return _can_afford(cost)

func _is_occupied(cell: Vector2i, floor: int) -> bool:
	var grid = _get_grid()
	if grid == null or not grid.has_method("get_kind"):
		return false
	var k = grid.get_kind(floor, cell)
	if k is int or k is float:
		return int(k) != Protocol.TILE_EMPTY
	return false

# ============================================================================
# 悬停预览
# ============================================================================

func _apply_hover(cell: Vector2i, floor: int) -> void:
	_hover_cell = cell
	_hover_floor = floor
	_hover_active = true
	var v = _view_valid()
	if v == null or not v.has_method("set_hover_cell"):
		return
	if _is_demolish():
		var occupied: bool = _is_occupied(cell, floor)
		v.set_hover_cell(cell, occupied, -1, Protocol.DIR_NONE, true)
	else:
		var tool: Dictionary = _tool(_current_id)
		var kind: int = int(tool.get("kind", -1))
		var meta: Dictionary = tool.get("meta", {})
		var valid: bool = _check_place(cell, floor, kind, _dir, meta)
		v.set_hover_cell(cell, valid, kind, _dir, true)

func _clear_hover_state() -> void:
	_hover_cell = Vector2i(-1, -1)
	_hover_active = false
	var v = _view_valid()
	if v != null and v.has_method("clear_hover"):
		v.clear_hover()

func _refresh_hover_preview() -> void:
	if not _hover_active or _hover_cell == Vector2i(-1, -1):
		return
	_apply_hover(_hover_cell, _current_floor())

## 由屏幕坐标求格子信息；view 不可用或不可拾取时返回 {}。
func _pick(screen_pos: Vector2) -> Dictionary:
	var v = _view_valid()
	if v == null or not v.has_method("screen_to_cell"):
		return {}
	var info = v.screen_to_cell(screen_pos)
	if not (info is Dictionary):
		return {}
	return info

func _cell_from_info(info: Dictionary) -> Vector2i:
	var c = info.get("cell", null)
	if c is Vector2i:
		return c
	if c is Vector2:
		return Vector2i(int(round((c as Vector2).x)), int(round((c as Vector2).y)))
	return Vector2i(-1, -1)

func _is_adjacent(a: Vector2i, b: Vector2i) -> bool:
	var d: Vector2i = b - a
	return absi(d.x) + absi(d.y) == 1

# ============================================================================
# 输入：悬停 / 左键放置与拖拽铺带 / R 旋转 / 1-9 选工具
# 不拦截滚轮、右键/中键拖拽、Q/E（由 PrototypeView 处理）。
# ============================================================================

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var mm: InputEventMouseMotion = event
		_on_mouse_motion(mm.position)
	elif event is InputEventMouseButton:
		_on_mouse_button(event as InputEventMouseButton)
	elif event is InputEventKey:
		_on_key(event as InputEventKey)

func _on_mouse_motion(screen_pos: Vector2) -> void:
	var info: Dictionary = _pick(screen_pos)
	if info.is_empty() or not bool(info.get("ok", false)):
		_clear_hover_state()
		return
	var cell: Vector2i = _cell_from_info(info)
	if cell == Vector2i(-1, -1) and not (info.get("cell", null) is Vector2i):
		_clear_hover_state()
		return
	var f: int = int(info.get("floor", _current_floor()))
	_apply_hover(cell, f)
	# 拖拽铺带：仅当前工具为 belt 时，移动到新的正交相邻格才继续铺带。
	if _dragging and _current_id == "belt" and cell != _last_cell:
		if _is_adjacent(_last_cell, cell):
			drag_belt_step(_last_cell, cell, f)
			_last_cell = cell

func _on_mouse_button(mb: InputEventMouseButton) -> void:
	if mb.button_index != MOUSE_BUTTON_LEFT:
		return
	if not mb.pressed:
		_dragging = false
		_last_cell = Vector2i(-1, -1)
		return
	var info: Dictionary = _pick(mb.position)
	if info.is_empty() or not bool(info.get("ok", false)):
		return
	var cell: Vector2i = _cell_from_info(info)
	var f: int = int(info.get("floor", _current_floor()))
	_apply_hover(cell, f)
	if _is_demolish():
		demolish_at(cell, f)
		_refresh_hover_preview()
		_mark_handled()
	elif _current_id == "belt":
		var tool: Dictionary = _tool(_current_id)
		var kind: int = int(tool.get("kind", -1))
		var meta: Dictionary = tool.get("meta", {})
		if _check_place(cell, f, kind, _dir, meta) and place_at(cell, f):
			_dragging = true
			_last_cell = cell
		_mark_handled()
	else:
		place_at(cell, f)
		_refresh_hover_preview()
		_mark_handled()

func _on_key(ke: InputEventKey) -> void:
	if not ke.pressed or ke.echo:
		return
	var kc: int = ke.keycode if ke.keycode != 0 else ke.physical_keycode
	if kc == KEY_R:
		rotate()
		_mark_handled()
		return
	# 1-9 快捷选常用工具。
	var idx: int = -1
	match kc:
		KEY_1: idx = 0
		KEY_2: idx = 1
		KEY_3: idx = 2
		KEY_4: idx = 3
		KEY_5: idx = 4
		KEY_6: idx = 5
		KEY_7: idx = 6
		KEY_8: idx = 7
		KEY_9: idx = 8
	if idx >= 0 and idx < HOTKEY_TOOLS.size():
		select_tool(String(HOTKEY_TOOLS[idx]))
		_mark_handled()

func _mark_handled() -> void:
	if not is_inside_tree():
		return
	var vp := get_viewport()
	if vp != null:
		vp.set_input_as_handled()
