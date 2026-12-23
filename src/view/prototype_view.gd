extends Node3D
## 原型 3D 视图：正交相机 + 静态楼层几何体 + 动态实体对象池 + 昼夜光照。
##
## 契约（供 main.gd / HUD 调用）：
##   setup(world) -> void
##   refresh() -> void
##   set_floor(f: int) -> void
##   get_floor() -> int
##   get_floor_count() -> int
##
## 坐标映射：格子 (x, y) → Vector3(x - w/2.0 + 0.5, 0, y - h/2.0 + 0.5)；1 格 = 1.0 世界单位；y 轴向上。
## 所有可视化均为程序化基础几何体（Box / Cylinder / Sphere）+ 彩色 StandardMaterial3D，无外部美术资源。
## 对 S2 / S4 / S7 / S8 / S10 的读取全部做 null / has_method 防护：系统缺失或方法未实现时只是不显示对应内容。

const Protocol = preload("res://src/core/protocol.gd")

# ---- 尺度与相机 ----
const CELL_SIZE := 1.0
## 相机相对注视点（地面 y=0 上的焦点）的偏移：位于楼上方略偏 +Z，略带倾角俯视。
const CAM_OFFSET := Vector3(0.0, 15.5, 8.0)
const CAM_SIZE_DEFAULT := 15.0
const CAM_SIZE_MIN := 6.0
const CAM_SIZE_MAX := 32.0
const CAM_FOCUS_PAD_X := 8.0
const CAM_FOCUS_PAD_Z := 6.0
const CAM_WHEEL_ZOOM_IN := 0.88
const CAM_WHEEL_ZOOM_OUT := 1.14

# ---- 动态对象池上限 ----
const MAX_ITEMS := 600
const MAX_CUSTOMERS := 300
const MAX_MACHINE_BARS := 128
const MAX_SHELF_BLOCKS := 160
const SHELF_BLOCK_MAX := 8

# ---- 收银台顾客站位 ----
## 顾客站在收银台/自动收银机格中心时会被柜体（高 0.5/0.62，z ±0.31/±0.36）吞没：
## 靠近收银台时把顾客平滑地移到柜台正面（+Z，朝相机一侧），等待中的顾客沿 -X 依次排开。
const CHECKOUT_FRONT_OFFSET_Z := 0.52
const CHECKOUT_APPROACH_RADIUS := 0.95
const CHECKOUT_FRONT_RADIUS := 0.45
const CHECKOUT_QUEUE_SPACING := 0.34

# ---- 静态几何配色 ----
const COL_SLAB := Color(0.09, 0.105, 0.14)
const COL_TILE_EMPTY := Color(0.16, 0.18, 0.23)
const COL_TILE_DARK := Color(0.21, 0.235, 0.29)
const COL_BELT := Color(0.36, 0.44, 0.56)
const COL_SPLITTER := Color(0.29, 0.50, 0.55)
const COL_MERGER := Color(0.42, 0.43, 0.67)
const COL_BELT_ARROW := Color(0.88, 0.93, 1.0)
const COL_VERT_PILLAR := Color(0.17, 0.62, 0.42)
const COL_VERT_UP := Color(0.50, 0.93, 0.65)
const COL_VERT_DOWN := Color(0.43, 0.74, 0.93)
const COL_SOURCE_BASE := Color(0.13, 0.27, 0.18)
const COL_SOURCE := Color(0.25, 0.68, 0.36)
const COL_SOURCE_ARROW := Color(0.68, 0.96, 0.76)
const COL_RECYCLE_BASE := Color(0.21, 0.23, 0.26)
const COL_RECYCLE_SCRAP := Color(0.48, 0.51, 0.56)
const COL_RECYCLE_CASH := Color(0.62, 0.60, 0.52)
const COL_SHELF_BASE := Color(0.31, 0.21, 0.12)
const COL_SHELF := Color(0.48, 0.30, 0.15)
const COL_SHELF_TOP := Color(0.66, 0.47, 0.28)
const COL_WALK_BASE := Color(0.67, 0.70, 0.75)
const COL_WALK_PAD := Color(0.80, 0.83, 0.87)
const COL_ENTRANCE_BASE := Color(0.14, 0.40, 0.23)
const COL_ENTRANCE := Color(0.27, 0.72, 0.42)
const COL_EXIT_BASE := Color(0.46, 0.17, 0.15)
const COL_EXIT := Color(0.82, 0.32, 0.28)
const COL_ESC_BASE := Color(0.32, 0.22, 0.47)
const COL_ESC := Color(0.57, 0.40, 0.78)
const COL_CHECKOUT_BASE := Color(0.10, 0.38, 0.42)
const COL_CHECKOUT := Color(0.24, 0.74, 0.80)
const COL_CHECKOUT_TOP := Color(0.84, 0.97, 0.98)
const COL_AUTO_BASE := Color(0.09, 0.34, 0.35)
const COL_AUTO := Color(0.17, 0.62, 0.62)
const COL_AUTO_TOP := Color(0.74, 0.95, 0.93)

## 机器配色：mill 棕、kneader 蓝、bread_oven 橙、cake_oven 粉、recycler 灰。
const MACHINE_COLORS := {
	"mill": Color(0.55, 0.36, 0.17),
	"kneader": Color(0.24, 0.44, 0.77),
	"bread_oven": Color(0.88, 0.50, 0.18),
	"cake_oven": Color(0.88, 0.44, 0.65),
	"scrap_recycler": Color(0.48, 0.51, 0.56),
	"cash_recycler": Color(0.62, 0.60, 0.52),
}
const MACHINE_DEFAULT_COLOR := Color(0.60, 0.62, 0.66)

## 物品配色：wheat 黄、flour 白、dough 米色、bread 橙棕、cake 粉红、recyclable 灰、scrap 深灰。
const ITEM_COLORS := {
	"wheat": Color(0.90, 0.77, 0.29),
	"flour": Color(0.95, 0.94, 0.90),
	"dough": Color(0.90, 0.81, 0.64),
	"bread": Color(0.79, 0.48, 0.21),
	"cake": Color(0.94, 0.48, 0.63),
	"recyclable": Color(0.60, 0.63, 0.66),
	"scrap": Color(0.29, 0.31, 0.35),
}
const ITEM_DEFAULT_COLOR := Color(0.85, 0.87, 0.90)

## 顾客配色按 want_type。
const CUSTOMER_COLORS := {
	"bread": Color(0.93, 0.62, 0.29),
	"cake": Color(0.95, 0.49, 0.67),
}
const CUSTOMER_DEFAULT_COLOR := Color(0.44, 0.83, 1.0)

## 机器进度条颜色按 S4 状态。
const STATE_COLORS := {
	"running": Color(0.37, 0.89, 0.48),
	"blocked_output": Color(0.88, 0.35, 0.31),
	"no_input": Color(0.55, 0.58, 0.64),
	"no_worker": Color(0.94, 0.65, 0.23),
	"idle": Color(0.91, 0.82, 0.39),
}
const STATE_DEFAULT_COLOR := Color(0.60, 0.62, 0.66)
const COL_BAR_BG := Color(0.06, 0.07, 0.09)
const SHELF_STOCK_DEFAULT_COLOR := Color(0.93, 0.72, 0.30)

# ---- 昼夜配色 ----
const DAY_BG := Color(0.76, 0.87, 0.94)
const DAY_AMB := Color(1.0, 0.95, 0.88)
const DAY_AMB_E := 0.95
const DAY_SUN := Color(1.0, 0.93, 0.80)
const DAY_SUN_E := 1.25
const NIGHT_BG := Color(0.043, 0.071, 0.133)
const NIGHT_AMB := Color(0.32, 0.40, 0.62)
const NIGHT_AMB_E := 0.65
const NIGHT_SUN := Color(0.55, 0.66, 0.95)
const NIGHT_SUN_E := 0.50

var _world = null
var _floor: int = 0
var _floor_count: int = 1

# ---- 场景节点 ----
var _camera: Camera3D = null
var _light: DirectionalLight3D = null
var _env: Environment = null
var _world_env: WorldEnvironment = null
var _static_root: Node3D = null
var _dynamic_root: Node3D = null
var _item_root: Node3D = null
var _cust_root: Node3D = null
var _bar_root: Node3D = null
var _stock_root: Node3D = null
## 建造悬停预览根节点：独立于 _static_root，refresh() 重建静态层时不会消失。
var _hover_root: Node3D = null
var _hover_mats: Dictionary = {}
var _hover_sig: String = ""
var _hover_shown: bool = false

# ---- 静态层缓存 ----
var _static_valid: bool = false
var _static_sig: PackedInt32Array = PackedInt32Array()
var _static_w: int = 0
var _static_h: int = 0
var _static_machines: Array[Vector2i] = []
var _static_shelves: Array = []  # [{anchor: Vector2i, second: Vector2i, center: Vector3}]
var _static_checkouts: Array[Vector2i] = []  # 当前楼层的收银台 / 自动收银机格
# 性能缓存：网格只在 world.tick 变化（命令生效）或切层时才可能改变；动态实体同理。
var _last_sig_tick: int = -1
var _last_sig_floor: int = -1
var _dyn_valid: bool = false
var _last_dyn_tick: int = -1
var _last_dyn_floor: int = -1

# ---- 共享网格 / 材质（按颜色缓存，避免重复创建）----
var _mesh_box: BoxMesh = null
var _mesh_cone: CylinderMesh = null
var _mesh_cyl: CylinderMesh = null
var _mesh_item: BoxMesh = null
var _mesh_customer: SphereMesh = null
var _mat_cache: Dictionary = {}
var _item_mats: Dictionary = {}
var _item_mat_default: StandardMaterial3D = null
var _cust_mats: Dictionary = {}
var _cust_mat_default: StandardMaterial3D = null
var _state_mats: Dictionary = {}
var _state_mat_default: StandardMaterial3D = null
var _bar_bg_mat: StandardMaterial3D = null
var _stock_mat: StandardMaterial3D = null

# ---- 动态对象池 ----
var _item_nodes: Array[MeshInstance3D] = []
var _item_visible: int = 0
var _cust_nodes: Array[MeshInstance3D] = []
var _cust_visible: int = 0
var _bar_nodes: Array[Node3D] = []
var _bar_fills: Array[MeshInstance3D] = []
var _bar_visible: int = 0
var _stock_nodes: Array[MeshInstance3D] = []
var _stock_visible: int = 0

# ---- 相机 ----
var _cam_focus: Vector3 = Vector3.ZERO
var _cam_basis: Basis = Basis.IDENTITY
var _panning: bool = false

# ---- 昼夜光照当前值（平滑插值）----
var _cur_bg: Color = NIGHT_BG
var _cur_amb: Color = NIGHT_AMB
var _cur_amb_e: float = NIGHT_AMB_E
var _cur_sun: Color = NIGHT_SUN
var _cur_sun_e: float = NIGHT_SUN_E

# ============================================================================
# 公开契约
# ============================================================================

func setup(world) -> void:
	_world = world
	_ensure_scene()
	_floor = 0
	_floor_count = maxi(1, _query_floor_count(_get_grid()))
	if _floor >= _floor_count:
		_floor = _floor_count - 1
	_cam_focus = Vector3.ZERO
	_static_valid = false
	_apply_camera()
	_update_lighting(true)
	refresh()

func refresh() -> void:
	if _world == null or _camera == null:
		return
	var wt: int = _world_tick()
	# 布局变化检测：网格只会在 world.step()（tick 变化）或切层时改变；
	# 对比当前楼层的轻量签名（格子类型 / 方向 / 占用者 / 机器类型），变更才重建静态几何体。
	if not _static_valid or wt < 0 or wt != _last_sig_tick or _floor != _last_sig_floor:
		var grid = _get_grid()
		_floor_count = maxi(1, _query_floor_count(grid))
		if _floor < 0:
			_floor = 0
		if _floor >= _floor_count:
			_floor = _floor_count - 1
		var sig: PackedInt32Array = _compute_signature(grid)
		_last_sig_tick = wt
		_last_sig_floor = _floor
		if not _static_valid or sig != _static_sig:
			_static_sig = sig
			_static_valid = true
			_rebuild_static()
			_dyn_valid = false
	# 动态实体：状态随 tick 变化，仅在 tick 或楼层变化（或刚重建）时刷新对象池。
	if not _dyn_valid or wt < 0 or wt != _last_dyn_tick or _floor != _last_dyn_floor:
		_last_dyn_tick = wt
		_last_dyn_floor = _floor
		_dyn_valid = true
		_update_dynamics()
	_update_lighting(false)

func set_floor(f: int) -> void:
	var grid = _get_grid()
	_floor_count = maxi(1, _query_floor_count(grid))
	var nf: int = clampi(f, 0, _floor_count - 1)
	if nf == _floor and _static_valid:
		return
	if nf != _floor:
		clear_hover()
	_floor = nf
	_static_valid = false
	if _camera != null:
		refresh()

func get_floor() -> int:
	return _floor

func get_floor_count() -> int:
	_floor_count = maxi(1, _query_floor_count(_get_grid()))
	return _floor_count

# ============================================================================
# 场景搭建（相机 / 灯光 / 环境 / 根节点）
# ============================================================================

func _ensure_scene() -> void:
	if _camera != null:
		return
	# 确保即使脚本在非典型宿主下也能收到 _unhandled_input（正常场景中覆写该方法时默认也会启用）。
	set_process_unhandled_input(true)

	# 正交相机：位于楼上方略偏 +Z，看向地面焦点；大小约 15（可通过滚轮缩放）。
	_cam_basis = _compute_cam_basis()
	_camera = Camera3D.new()
	_camera.name = "OrthoCamera"
	_camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	_camera.size = CAM_SIZE_DEFAULT
	_camera.near = 0.1
	_camera.far = 200.0
	add_child(_camera)
	_camera.current = true
	_apply_camera()

	# 平行光（白班暖亮，夜班偏冷偏暗）。
	_light = DirectionalLight3D.new()
	_light.name = "Sun"
	_light.rotation_degrees = Vector3(-52.0, -38.0, 0.0)
	_light.light_color = NIGHT_SUN
	_light.light_energy = NIGHT_SUN_E
	_light.shadow_enabled = true
	_light.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	_light.directional_shadow_max_distance = 60.0
	_light.shadow_opacity = 0.5
	add_child(_light)

	# 环境：简单背景色 + 颜色环境光。
	_env = Environment.new()
	_env.background_mode = Environment.BG_COLOR
	_env.background_color = NIGHT_BG
	_env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	_env.ambient_light_color = NIGHT_AMB
	_env.ambient_light_energy = NIGHT_AMB_E
	_env.ambient_light_sky_contribution = 0.0
	_env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	_world_env = WorldEnvironment.new()
	_world_env.name = "WorldEnvironment"
	_world_env.environment = _env
	add_child(_world_env)

	# 共享网格。
	_mesh_box = BoxMesh.new()
	_mesh_box.size = Vector3.ONE

	_mesh_cone = CylinderMesh.new()
	_mesh_cone.top_radius = 0.0
	_mesh_cone.bottom_radius = 0.14
	_mesh_cone.height = 0.28
	_mesh_cone.radial_segments = 12
	_mesh_cone.rings = 1

	_mesh_cyl = CylinderMesh.new()
	_mesh_cyl.top_radius = 0.14
	_mesh_cyl.bottom_radius = 0.17
	_mesh_cyl.height = 1.0
	_mesh_cyl.radial_segments = 12
	_mesh_cyl.rings = 1

	_mesh_item = BoxMesh.new()
	_mesh_item.size = Vector3(0.2, 0.16, 0.2)

	_mesh_customer = SphereMesh.new()
	_mesh_customer.radius = 0.2
	_mesh_customer.height = 0.42
	_mesh_customer.radial_segments = 16
	_mesh_customer.rings = 8

	# 动态实体共享材质（按类型/状态预建）。
	_item_mat_default = _get_mat(ITEM_DEFAULT_COLOR, 0.20)
	for k in ITEM_COLORS.keys():
		_item_mats[k] = _get_mat(ITEM_COLORS[k], 0.24)
	_cust_mat_default = _get_mat(CUSTOMER_DEFAULT_COLOR, 0.30)
	for k in CUSTOMER_COLORS.keys():
		_cust_mats[k] = _get_mat(CUSTOMER_COLORS[k], 0.30)
	_state_mat_default = _get_mat(STATE_DEFAULT_COLOR, 1.0)
	for k in STATE_COLORS.keys():
		_state_mats[k] = _get_mat(STATE_COLORS[k], 1.1)
	_bar_bg_mat = _get_mat(COL_BAR_BG, 0.0)
	_stock_mat = _get_mat(SHELF_STOCK_DEFAULT_COLOR, 0.25)

	# 根节点：静态几何体与动态实体分开。
	_static_root = Node3D.new()
	_static_root.name = "StaticFloor"
	add_child(_static_root)

	# 悬停预览：放在静态层之上（之后加入场景树），静态层重建不影响它。
	_hover_root = Node3D.new()
	_hover_root.name = "HoverPreview"
	_hover_root.visible = false
	add_child(_hover_root)

	_dynamic_root = Node3D.new()
	_dynamic_root.name = "DynamicEntities"
	add_child(_dynamic_root)
	_item_root = Node3D.new()
	_item_root.name = "ItemPool"
	_dynamic_root.add_child(_item_root)
	_cust_root = Node3D.new()
	_cust_root.name = "CustomerPool"
	_dynamic_root.add_child(_cust_root)
	_bar_root = Node3D.new()
	_bar_root.name = "MachineBarPool"
	_dynamic_root.add_child(_bar_root)
	_stock_root = Node3D.new()
	_stock_root.name = "ShelfStockPool"
	_dynamic_root.add_child(_stock_root)

func _compute_cam_basis() -> Basis:
	var backward: Vector3 = CAM_OFFSET.normalized()
	var right: Vector3 = Vector3.UP.cross(backward).normalized()
	var up: Vector3 = backward.cross(right).normalized()
	return Basis(right, up, backward)

func _apply_camera() -> void:
	if _camera == null:
		return
	_camera.transform = Transform3D(_cam_basis, _cam_focus + CAM_OFFSET)

func _get_mat(color: Color, emission: float = 0.0) -> StandardMaterial3D:
	var key := "%d:%d" % [color.to_rgba32(), int(round(emission * 100.0))]
	if _mat_cache.has(key):
		return _mat_cache[key]
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = 0.82
	m.metallic = 0.0
	if emission > 0.0:
		m.emission_enabled = true
		m.emission = color
		m.emission_energy_multiplier = emission
	_mat_cache[key] = m
	return m

# ============================================================================
# 系统访问辅助（全部 null / has_method 防护）
# ============================================================================

func _get_system(id: String):
	if _world == null or not _world.has_method("get_system"):
		return null
	return _world.get_system(id)

func _get_grid():
	return _get_system("S1_grid")

## 当前世界 tick；宿主对象没有 tick 属性（例如测试桩）时返回 -1，表示每帧都刷新。
func _world_tick() -> int:
	if _world == null:
		return -1
	var t = _world.get("tick")
	if t is int or t is float:
		return int(t)
	return -1

func _query_floor_count(grid) -> int:
	if grid == null or not grid.has_method("get_floor_count"):
		return 1
	var n = grid.get_floor_count()
	if n is int or n is float:
		return maxi(1, int(n))
	return 1

func _cell_world(x: int, y: int, w: int, h: int) -> Vector3:
	return Vector3(float(x) - float(w) / 2.0 + 0.5, 0.0, float(y) - float(h) / 2.0 + 0.5)

func _to_cell(v):
	if v is Vector2i:
		return v
	if v is Vector2:
		return Vector2i(int(round((v as Vector2).x)), int(round((v as Vector2).y)))
	if v is Array and (v as Array).size() >= 2:
		return Vector2i(int(round(float(v[0]))), int(round(float(v[1]))))
	if v is Dictionary and (v as Dictionary).has("x") and (v as Dictionary).has("y"):
		return Vector2i(int(round(float(v["x"]))), int(round(float(v["y"]))))
	return null

func _read_meta(grid, floor: int, cell: Vector2i) -> Dictionary:
	if grid == null or not grid.has_method("get_meta"):
		return {}
	# S1 GridLayout 用脚本覆写了 Object.get_meta(floor, cell)；若对象未覆写（例如测试桩/其它实现），
	# 原生 get_meta(StringName) 不接受 (int, Vector2i)，直接跳过以免报错。
	if not _grid_overrides_get_meta(grid):
		return {}
	var m = grid.get_meta(floor, cell)
	if m is Dictionary:
		return m
	return {}

func _grid_overrides_get_meta(grid) -> bool:
	var scr = grid.get_script()
	if scr == null:
		return false
	if scr.has_method("get_script_method_list"):
		var list = scr.get_script_method_list()
		if list is Array:
			for m in list:
				if m is Dictionary and String(m.get("name", "")) == "get_meta":
					return true
			return false
	# 无法读取脚本方法表时，用 S1 特有的 get_anchor 作为判断依据。
	return grid.has_method("get_anchor")

# ============================================================================
# 静态楼层几何体
# ============================================================================

func _compute_signature(grid) -> PackedInt32Array:
	var sig := PackedInt32Array()
	sig.append(_floor)
	if grid == null or not grid.has_method("get_kind") or not grid.has_method("get_floor_size"):
		return sig
	var size = grid.get_floor_size(_floor)
	if not (size is Vector2i):
		return sig
	var w: int = int((size as Vector2i).x)
	var h: int = int((size as Vector2i).y)
	sig.append(w)
	sig.append(h)
	if w <= 0 or h <= 0 or w * h > 4096:
		return sig
	for y in h:
		for x in w:
			var cell := Vector2i(x, y)
			var kind: int = int(grid.get_kind(_floor, cell))
			sig.append(kind)
			if grid.has_method("get_dir"):
				sig.append(int(grid.get_dir(_floor, cell)))
			else:
				sig.append(-1)
			if grid.has_method("get_occupant"):
				sig.append(int(grid.get_occupant(_floor, cell)))
			else:
				sig.append(0)
			if kind == Protocol.TILE_MACHINE:
				var meta: Dictionary = _read_meta(grid, _floor, cell)
				var mid := _machine_id_from_meta(meta)
				sig.append(hash(mid))
	return sig

func _free_children(node: Node3D) -> void:
	if node == null:
		return
	for c in node.get_children():
		node.remove_child(c)
		c.queue_free()

func _rebuild_static() -> void:
	if _static_root == null:
		return
	_free_children(_static_root)
	_static_machines.clear()
	_static_shelves.clear()
	_static_checkouts.clear()
	_static_w = 0
	_static_h = 0
	var grid = _get_grid()
	if grid == null or not grid.has_method("get_kind") or not grid.has_method("get_floor_size"):
		return
	var size = grid.get_floor_size(_floor)
	if not (size is Vector2i):
		return
	var w: int = int((size as Vector2i).x)
	var h: int = int((size as Vector2i).y)
	if w <= 0 or h <= 0:
		return
	_static_w = w
	_static_h = h

	# 楼板底座。
	_add_box(_static_root, Vector3(0.0, -0.17, 0.0), Vector3(float(w) + 0.5, 0.12, float(h) + 0.5), COL_SLAB)

	for y in h:
		for x in w:
			var cell := Vector2i(x, y)
			var kind: int = int(grid.get_kind(_floor, cell))
			var dir: int = int(grid.get_dir(_floor, cell)) if grid.has_method("get_dir") else Protocol.DIR_NONE
			var pos: Vector3 = _cell_world(x, y, w, h)

			if kind == Protocol.TILE_SHELF:
				_build_shelf_cell(grid, cell, dir, pos, w, h)
				continue

			# 每格地砖底座（0.94 见方，留出细缝显示楼板色）。
			_add_box(_static_root, pos + Vector3(0.0, -0.05, 0.0), Vector3(0.94, 0.1, 0.94), _base_color_for(kind))

			match kind:
				Protocol.TILE_BELT:
					_add_box(_static_root, pos + Vector3(0.0, 0.05, 0.0), Vector3(0.84, 0.10, 0.84), COL_BELT)
					if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST:
						_add_cone(_static_root, pos + Vector3(0.0, 0.24, 0.0), COL_BELT_ARROW, _dir_rotation(dir))
				Protocol.TILE_SPLITTER:
					_add_box(_static_root, pos + Vector3(0.0, 0.05, 0.0), Vector3(0.84, 0.10, 0.84), COL_SPLITTER)
					if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST:
						_add_cone(_static_root, pos + Vector3(0.0, 0.24, 0.0), COL_BELT_ARROW, _dir_rotation(dir))
				Protocol.TILE_MERGER:
					_add_box(_static_root, pos + Vector3(0.0, 0.05, 0.0), Vector3(0.84, 0.10, 0.84), COL_MERGER)
					if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST:
						_add_cone(_static_root, pos + Vector3(0.0, 0.24, 0.0), COL_BELT_ARROW, _dir_rotation(dir))
				Protocol.TILE_VERTICAL_BELT:
					_build_vertical_belt(pos, dir)
				Protocol.TILE_MACHINE:
					_build_machine(grid, cell, pos)
					_static_machines.append(cell)
				Protocol.TILE_SOURCE:
					_build_source(pos, dir)
					_static_machines.append(cell)
				Protocol.TILE_RECYCLE_SCRAP:
					_build_recycle(pos, dir, false)
				Protocol.TILE_RECYCLE_CASH:
					_build_recycle(pos, dir, true)
				Protocol.TILE_WALKWAY:
					_add_box(_static_root, pos + Vector3(0.0, 0.02, 0.0), Vector3(0.82, 0.04, 0.82), COL_WALK_PAD)
				Protocol.TILE_ENTRANCE:
					_build_gate(pos, COL_ENTRANCE)
				Protocol.TILE_EXIT:
					_build_gate(pos, COL_EXIT)
				Protocol.TILE_ESCALATOR:
					_build_escalator(pos)
				Protocol.TILE_CHECKOUT:
					_build_checkout(pos, false)
					_static_checkouts.append(cell)
				Protocol.TILE_AUTO_CHECKOUT:
					_build_checkout(pos, true)
					_static_checkouts.append(cell)
				_:
					pass

func _base_color_for(kind: int) -> Color:
	match kind:
		Protocol.TILE_EMPTY:
			return COL_TILE_EMPTY
		Protocol.TILE_WALKWAY:
			return COL_WALK_BASE
		Protocol.TILE_ENTRANCE:
			return COL_ENTRANCE_BASE
		Protocol.TILE_EXIT:
			return COL_EXIT_BASE
		Protocol.TILE_ESCALATOR:
			return COL_ESC_BASE
		Protocol.TILE_CHECKOUT:
			return COL_CHECKOUT_BASE
		Protocol.TILE_AUTO_CHECKOUT:
			return COL_AUTO_BASE
		Protocol.TILE_SOURCE:
			return COL_SOURCE_BASE
		Protocol.TILE_RECYCLE_SCRAP, Protocol.TILE_RECYCLE_CASH:
			return COL_RECYCLE_BASE
	return COL_TILE_DARK

func _build_shelf_cell(grid, cell: Vector2i, dir: int, pos: Vector3, w: int, h: int) -> void:
	# 货架占 1×2 两格：两格都铺棕色底砖，仅在锚点格生成长方体。
	_add_box(_static_root, pos + Vector3(0.0, -0.05, 0.0), Vector3(0.94, 0.1, 0.94), COL_SHELF_BASE)
	if not _is_shelf_anchor(grid, _floor, cell, dir):
		return
	var second: Vector2i = cell
	if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST:
		second = cell + Protocol.DIR_VECTORS[dir]
	var a_pos: Vector3 = _cell_world(cell.x, cell.y, w, h)
	var b_pos: Vector3 = _cell_world(second.x, second.y, w, h)
	var center: Vector3 = (a_pos + b_pos) * 0.5
	var along_x: bool = dir == Protocol.DIR_EAST or dir == Protocol.DIR_WEST or dir < 0 or dir > 3
	var body_size: Vector3 = Vector3(1.86, 0.5, 0.76) if along_x else Vector3(0.76, 0.5, 1.86)
	_add_box(_static_root, center + Vector3(0.0, 0.27, 0.0), body_size, COL_SHELF)
	var top_size: Vector3 = Vector3(1.86, 0.08, 0.86) if along_x else Vector3(0.86, 0.08, 1.86)
	_add_box(_static_root, center + Vector3(0.0, 0.56, 0.0), top_size, COL_SHELF_TOP)
	# 货架两端立柱（轻微装饰）。
	var post_a: Vector3 = a_pos
	var post_b: Vector3 = b_pos
	_add_box(_static_root, post_a + Vector3(0.0, 0.36, 0.0), Vector3(0.1, 0.72, 0.1), COL_SHELF_TOP)
	_add_box(_static_root, post_b + Vector3(0.0, 0.36, 0.0), Vector3(0.1, 0.72, 0.1), COL_SHELF_TOP)
	_static_shelves.append({"anchor": cell, "second": second, "center": center})

func _is_shelf_anchor(grid, floor: int, cell: Vector2i, dir: int) -> bool:
	if grid == null or not grid.has_method("get_kind"):
		return true
	if grid.has_method("get_anchor"):
		var a = grid.get_anchor(floor, cell)
		if a is Vector2i:
			return a == cell
	if dir < Protocol.DIR_NORTH or dir > Protocol.DIR_WEST:
		return true
	var prev: Vector2i = cell - Protocol.DIR_VECTORS[dir]
	if grid.has_method("in_bounds") and not bool(grid.in_bounds(floor, prev)):
		return true
	if int(grid.get_kind(floor, prev)) != Protocol.TILE_SHELF:
		return true
	if grid.has_method("get_dir") and int(grid.get_dir(floor, prev)) != dir:
		return true
	if grid.has_method("get_occupant") and int(grid.get_occupant(floor, prev)) != int(grid.get_occupant(floor, cell)):
		return true
	return false

func _build_vertical_belt(pos: Vector3, dir: int) -> void:
	# 绿色细柱 + 上/下箭头（dir: VERT_UP=0 / VERT_DOWN=1）。
	_add_mesh(_static_root, _mesh_cyl, pos + Vector3(0.0, 0.48, 0.0), Vector3(1.0, 0.96, 1.0), COL_VERT_PILLAR, Vector3.ZERO, 0.18)
	if dir == Protocol.VERT_DOWN:
		_add_cone(_static_root, pos + Vector3(0.0, 1.14, 0.0), COL_VERT_DOWN, Vector3(PI, 0.0, 0.0), 0.35)
	else:
		_add_cone(_static_root, pos + Vector3(0.0, 1.12, 0.0), COL_VERT_UP, Vector3.ZERO, 0.35)

func _build_machine(grid, cell: Vector2i, pos: Vector3) -> void:
	var meta: Dictionary = _read_meta(grid, _floor, cell)
	var col: Color = _machine_color(meta, cell)
	# 机器主体 0.78 见方 + 顶盖。
	_add_box(_static_root, pos + Vector3(0.0, 0.33, 0.0), Vector3(0.78, 0.66, 0.78), col)
	_add_box(_static_root, pos + Vector3(0.0, 0.72, 0.0), Vector3(0.5, 0.12, 0.5), col.lightened(0.22))
	# 小烟囱（右侧）增强机器辨识度。
	_add_mesh(_static_root, _mesh_cyl, pos + Vector3(0.24, 0.9, -0.2), Vector3(0.5, 0.24, 0.5), col.lightened(0.1), Vector3.ZERO, 0.0)

func _build_source(pos: Vector3, dir: int) -> void:
	# 绿色方块 + 方向箭头。
	_add_box(_static_root, pos + Vector3(0.0, 0.29, 0.0), Vector3(0.76, 0.58, 0.76), COL_SOURCE)
	_add_box(_static_root, pos + Vector3(0.0, 0.62, 0.0), Vector3(0.46, 0.08, 0.46), COL_SOURCE.lightened(0.2))
	if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST:
		_add_cone(_static_root, pos + Vector3(0.0, 0.84, 0.0), COL_SOURCE_ARROW, _dir_rotation(dir), 0.25)

func _build_recycle(pos: Vector3, dir: int, is_cash: bool) -> void:
	var col: Color = COL_RECYCLE_CASH if is_cash else COL_RECYCLE_SCRAP
	_add_box(_static_root, pos + Vector3(0.0, 0.28, 0.0), Vector3(0.74, 0.56, 0.74), col)
	_add_box(_static_root, pos + Vector3(0.0, 0.62, 0.0), Vector3(0.44, 0.12, 0.44), col.lightened(0.24))
	# 顶面小标记：废料回收为深色方块，低价回收为亮色小方块。
	var tag_col: Color = Color(0.96, 0.84, 0.35) if is_cash else Color(0.24, 0.26, 0.30)
	_add_box(_static_root, pos + Vector3(0.0, 0.72, 0.0), Vector3(0.2, 0.08, 0.2), tag_col, Vector3.ZERO, 0.25)
	if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST:
		_add_cone(_static_root, pos + Vector3(0.0, 0.9, 0.0), col.lightened(0.3), _dir_rotation(dir), 0.2)

func _build_gate(pos: Vector3, col: Color) -> void:
	# 入口 / 出口：彩色地垫 + 两根立柱。
	_add_box(_static_root, pos + Vector3(0.0, 0.03, 0.0), Vector3(0.84, 0.06, 0.84), col.lightened(0.14))
	_add_box(_static_root, pos + Vector3(-0.34, 0.25, 0.0), Vector3(0.1, 0.5, 0.62), col)
	_add_box(_static_root, pos + Vector3(0.34, 0.25, 0.0), Vector3(0.1, 0.5, 0.62), col)
	_add_box(_static_root, pos + Vector3(0.0, 0.52, 0.0), Vector3(0.78, 0.08, 0.14), col.lightened(0.18))

func _build_escalator(pos: Vector3) -> void:
	# 紫色斜板 + 两侧扶手。
	_add_box(_static_root, pos + Vector3(0.0, 0.2, 0.0), Vector3(0.66, 0.12, 0.98), COL_ESC, Vector3(deg_to_rad(-20.0), 0.0, 0.0))
	_add_box(_static_root, pos + Vector3(-0.38, 0.28, 0.0), Vector3(0.08, 0.36, 1.0), COL_ESC.lightened(0.24))
	_add_box(_static_root, pos + Vector3(0.38, 0.28, 0.0), Vector3(0.08, 0.36, 1.0), COL_ESC.lightened(0.24))

func _build_checkout(pos: Vector3, is_auto: bool) -> void:
	if is_auto:
		# 自动收银机：青色方柜 + 顶屏。
		_add_box(_static_root, pos + Vector3(0.0, 0.31, 0.0), Vector3(0.72, 0.62, 0.72), COL_AUTO)
		_add_box(_static_root, pos + Vector3(0.0, 0.68, -0.08), Vector3(0.44, 0.12, 0.36), COL_AUTO_TOP)
		_add_box(_static_root, pos + Vector3(0.0, 0.78, -0.14), Vector3(0.3, 0.16, 0.08), COL_AUTO_TOP.lightened(0.1), Vector3(deg_to_rad(-14.0), 0.0, 0.0), 0.3)
	else:
		# 收银台：青色柜台 + 收银机。
		_add_box(_static_root, pos + Vector3(0.0, 0.25, 0.0), Vector3(0.82, 0.5, 0.62), COL_CHECKOUT)
		_add_box(_static_root, pos + Vector3(0.2, 0.6, 0.0), Vector3(0.26, 0.2, 0.28), COL_CHECKOUT_TOP, Vector3.ZERO, 0.25)
		_add_box(_static_root, pos + Vector3(0.2, 0.74, 0.0), Vector3(0.18, 0.1, 0.06), COL_CHECKOUT_TOP.lightened(0.2), Vector3.ZERO, 0.4)

# ---- 几何体辅助 ----

func _add_box(parent: Node3D, pos: Vector3, size: Vector3, color: Color, rot: Vector3 = Vector3.ZERO, emission: float = 0.0) -> MeshInstance3D:
	return _add_mesh(parent, _mesh_box, pos, size, color, rot, emission)

func _add_cone(parent: Node3D, pos: Vector3, color: Color, rot: Vector3 = Vector3.ZERO, emission: float = 0.0) -> MeshInstance3D:
	return _add_mesh(parent, _mesh_cone, pos, Vector3.ONE, color, rot, emission)

func _add_mesh(parent: Node3D, mesh: Mesh, pos: Vector3, scale: Vector3, color: Color, rot: Vector3 = Vector3.ZERO, emission: float = 0.0) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = _get_mat(color, emission)
	mi.position = pos
	mi.scale = scale
	mi.rotation = rot
	parent.add_child(mi)
	return mi

## 2D 方向 → 锥体（默认指向 +Y）的欧拉旋转。
func _dir_rotation(dir: int) -> Vector3:
	match dir:
		Protocol.DIR_NORTH:
			return Vector3(-PI / 2.0, 0.0, 0.0)
		Protocol.DIR_EAST:
			return Vector3(0.0, 0.0, -PI / 2.0)
		Protocol.DIR_SOUTH:
			return Vector3(PI / 2.0, 0.0, 0.0)
		Protocol.DIR_WEST:
			return Vector3(0.0, 0.0, PI / 2.0)
	return Vector3.ZERO

func _machine_id_from_meta(meta: Dictionary) -> String:
	if meta.is_empty():
		return ""
	for key in ["machine", "machine_id", "machine_type", "type", "id"]:
		if meta.has(key) and meta[key] != null:
			var s := String(meta[key])
			if s != "":
				return s
	return ""

func _machine_color(meta: Dictionary, cell: Vector2i) -> Color:
	var mid: String = _machine_id_from_meta(meta)
	if mid == "":
		# meta 缺失时退回 S4 的机器状态查询（若有）。
		var prod = _get_system("S4_production")
		if prod != null and prod.has_method("get_machine_state"):
			var st = prod.get_machine_state(_floor, cell)
			if st is Dictionary:
				mid = String((st as Dictionary).get("machine", ""))
	return MACHINE_COLORS.get(mid, MACHINE_DEFAULT_COLOR)

# ============================================================================
# 动态实体刷新（对象池）
# ============================================================================

func _update_dynamics() -> void:
	_update_items()
	_update_machine_bars()
	_update_customers()
	_update_shelf_stock()

# ---- 传送带物品 ----

func _ensure_item_pool() -> void:
	if not _item_nodes.is_empty():
		return
	for _i in MAX_ITEMS:
		var mi := MeshInstance3D.new()
		mi.mesh = _mesh_item
		mi.material_override = _item_mat_default
		mi.visible = false
		_item_root.add_child(mi)
		_item_nodes.append(mi)

func _update_items() -> void:
	var belt = _get_system("S2_belt")
	if belt == null or not belt.has_method("iter_ids") or not belt.has_method("get_item"):
		_hide_some(_item_nodes, 0, _item_visible)
		_item_visible = 0
		return
	var raw = belt.iter_ids()
	if not (raw is PackedInt32Array) and not (raw is Array):
		_hide_some(_item_nodes, 0, _item_visible)
		_item_visible = 0
		return
	_ensure_item_pool()
	var total_ids: int = _raw_size(raw)
	var limit: int = mini(total_ids, MAX_ITEMS)
	var count: int = 0
	for i in limit:
		var id: int = int(raw[i])
		var item = belt.get_item(id)
		if not (item is Dictionary):
			continue
		var d: Dictionary = item
		if d.is_empty():
			continue
		# 楼层过滤：有 floor 字段时只显示当前楼层（-1 等非楼层值自然被过滤）；无 floor 字段则都显示。
		if d.has("floor") and d["floor"] != null:
			if not (d["floor"] is int or d["floor"] is float):
				continue
			if int(d["floor"]) != _floor:
				continue
		var pos: Vector3 = _item_world_pos(d)
		if not pos.is_finite():
			continue
		var itype := String(d.get("type", d.get("item_type", "")))
		var node: MeshInstance3D = _item_nodes[count]
		node.position = pos
		node.visible = true
		node.material_override = _item_mats.get(itype, _item_mat_default)
		count += 1
		if count >= MAX_ITEMS:
			break
	_hide_some(_item_nodes, count, _item_visible)
	_item_visible = count

func _raw_size(raw) -> int:
	if raw is PackedInt32Array:
		return (raw as PackedInt32Array).size()
	if raw is Array:
		return (raw as Array).size()
	return 0

func _item_world_pos(d: Dictionary) -> Vector3:
	var cell = _to_cell(d.get("cell", null))
	if cell == null:
		return Vector3.INF
	var c: Vector2i = cell
	var w: int = _static_w if _static_w > 0 else 12
	var h: int = _static_h if _static_h > 0 else 8
	var base: Vector3 = _cell_world(c.x, c.y, w, h)
	var t: float = clampf(_read_milli(d) / 1000.0, 0.0, 1.0)

	var kind: int = -1
	var dir: int = Protocol.DIR_NONE
	var grid = _get_grid()
	if grid != null and grid.has_method("get_kind"):
		kind = int(grid.get_kind(_floor, c))
		if grid.has_method("get_dir"):
			dir = int(grid.get_dir(_floor, c))

	if kind == Protocol.TILE_SHELF:
		# 已入架物品仍在 ItemPool 中（位置=货架格）；货架库存由 S7 库存方块表现，这里不重复画物品。
		return Vector3.INF
	if kind == Protocol.TILE_RECYCLE_SCRAP or kind == Protocol.TILE_RECYCLE_CASH:
		# 回收设施内的在途物品显示在设施顶部。
		return base + Vector3(0.0, 0.74, 0.0)
	if kind == Protocol.TILE_VERTICAL_BELT:
		# 垂直带上的物品：沿柱子高度表达（pos_milli 0..999 → 上行由下到上 / 下行由上到下）。
		if dir == Protocol.VERT_DOWN:
			return base + Vector3(0.0, 0.98 - t * 0.72, 0.0)
		return base + Vector3(0.0, 0.26 + t * 0.72, 0.0)

	if kind == Protocol.TILE_BELT or kind == Protocol.TILE_SPLITTER or kind == Protocol.TILE_MERGER:
		if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST:
			var dv: Vector2i = Protocol.DIR_VECTORS[dir]
			var off: float = t - 0.5
			return base + Vector3(float(dv.x) * off, 0.30, float(dv.y) * off)
	return base + Vector3(0.0, 0.30, 0.0)

func _read_milli(d: Dictionary) -> float:
	if d.has("pos_milli") and (d["pos_milli"] is int or d["pos_milli"] is float):
		return float(d["pos_milli"])
	if d.has("pos"):
		var p = d["pos"]
		if p is int or p is float:
			var f := float(p)
			return f * 1000.0 if f <= 1.0 else f
		if p is Vector2:
			var fx: float = float((p as Vector2).x)
			return fx * 1000.0 if fx <= 1.0 else fx
	if d.has("progress") and (d["progress"] is int or d["progress"] is float):
		var pr := float(d["progress"])
		return pr * 1000.0 if pr <= 1.0 else pr
	return 500.0

# ---- 机器进度条 ----

func _ensure_bar_pool(needed: int) -> void:
	var target: int = mini(needed, MAX_MACHINE_BARS)
	while _bar_nodes.size() < target:
		var root := Node3D.new()
		root.visible = false
		var bg := MeshInstance3D.new()
		bg.mesh = _mesh_box
		bg.material_override = _bar_bg_mat
		bg.scale = Vector3(0.62, 0.055, 0.10)
		root.add_child(bg)
		var fill := MeshInstance3D.new()
		fill.mesh = _mesh_box
		fill.material_override = _state_mat_default
		root.add_child(fill)
		_bar_root.add_child(root)
		_bar_nodes.append(root)
		_bar_fills.append(fill)

func _update_machine_bars() -> void:
	var prod = _get_system("S4_production")
	if prod == null or not prod.has_method("get_machine_state") or _static_machines.is_empty():
		for i in range(0, _bar_visible):
			_bar_nodes[i].visible = false
		_bar_visible = 0
		return
	var w: int = _static_w if _static_w > 0 else 12
	var h: int = _static_h if _static_h > 0 else 8
	var count: int = 0
	for cell in _static_machines:
		if count >= MAX_MACHINE_BARS:
			break
		var st = prod.get_machine_state(_floor, cell)
		if not (st is Dictionary):
			continue
		var d: Dictionary = st
		if d.is_empty():
			continue
		_ensure_bar_pool(count + 1)
		if count >= _bar_nodes.size():
			break
		var state := String(d.get("state", "idle"))
		var ratio: float = 0.0
		if d.has("progress_ratio") and (d["progress_ratio"] is int or d["progress_ratio"] is float):
			ratio = float(d["progress_ratio"])
		elif d.has("required") and float(d.get("required", 0.0)) > 0.0:
			ratio = float(d.get("progress", 0)) / float(d["required"])
		ratio = clampf(ratio, 0.0, 1.0)

		var root: Node3D = _bar_nodes[count]
		var fill: MeshInstance3D = _bar_fills[count]
		var pos: Vector3 = _cell_world(cell.x, cell.y, w, h)
		root.position = pos + Vector3(0.0, 1.06, 0.0)
		root.visible = true
		var full_w: float = 0.56
		var bar_w: float = full_w * maxf(ratio, 0.06)
		fill.scale = Vector3(bar_w, 0.07, 0.14)
		fill.position = Vector3(-full_w * 0.5 + bar_w * 0.5, 0.012, 0.03)
		fill.material_override = _state_mats.get(state, _state_mat_default)
		fill.visible = true
		count += 1
	for i in range(count, _bar_visible):
		_bar_nodes[i].visible = false
	_bar_visible = count

# ---- 顾客 ----

func _ensure_customer_pool() -> void:
	if not _cust_nodes.is_empty():
		return
	for _i in MAX_CUSTOMERS:
		var mi := MeshInstance3D.new()
		mi.mesh = _mesh_customer
		mi.material_override = _cust_mat_default
		mi.visible = false
		_cust_root.add_child(mi)
		_cust_nodes.append(mi)

func _update_customers() -> void:
	var cust = _get_system("S8_customer")
	if cust == null or not cust.has_method("get_customer_positions"):
		_hide_some(_cust_nodes, 0, _cust_visible)
		_cust_visible = 0
		return
	var raw = cust.get_customer_positions()
	if not (raw is Array):
		_hide_some(_cust_nodes, 0, _cust_visible)
		_cust_visible = 0
		return
	_ensure_customer_pool()
	var w: int = _static_w if _static_w > 0 else 12
	var h: int = _static_h if _static_h > 0 else 8
	var arr: Array = raw
	var count: int = 0
	# 同一收银台前等待中的顾客依次占位（沿 -X 排开），避免叠成一个点。
	var wait_slots: Dictionary = {}
	for e in arr:
		if count >= MAX_CUSTOMERS:
			break
		var pos: Vector3 = Vector3.INF
		var want: String = ""
		var st: String = ""
		if e is Dictionary:
			var d: Dictionary = e
			# 楼层过滤：floor 或 to_floor 任一等于当前楼层即显示（跨层扶梯途中也能看到）。
			if d.has("floor") and (d["floor"] is int or d["floor"] is float):
				var f0: int = int(d["floor"])
				var f1: int = f0
				if d.has("to_floor") and (d["to_floor"] is int or d["to_floor"] is float):
					f1 = int(d["to_floor"])
				if f0 != _floor and f1 != _floor:
					continue
			want = String(d.get("want_type", d.get("type", "")))
			st = String(d.get("state", ""))
			pos = _customer_dict_pos(cust, d, w, h)
		elif e is Vector3:
			pos = _customer_vector3_pos(e, w, h)
		elif e is Vector2i or e is Vector2:
			var c = _to_cell(e)
			if c != null:
				pos = _cell_world(int(c.x), int(c.y), w, h)
		if not pos.is_finite():
			continue
		var px: float = pos.x
		var pz: float = pos.z
		if not _static_checkouts.is_empty():
			var near: Array = _nearest_checkout(pos, w, h)
			var dist: float = float(near[1])
			if dist < CHECKOUT_APPROACH_RADIUS:
				# 靠近收银台时平滑滑到柜台正面（+Z）：dist 越小越贴近正面。
				var t: float = clampf((CHECKOUT_APPROACH_RADIUS - dist) / (CHECKOUT_APPROACH_RADIUS - CHECKOUT_FRONT_RADIUS), 0.0, 1.0)
				t = t * t * (3.0 - 2.0 * t)
				pz += CHECKOUT_FRONT_OFFSET_Z * t
				if st == "wait_checkout" and dist <= CHECKOUT_FRONT_RADIUS:
					var key: Vector2i = near[0]
					var slot: int = int(wait_slots.get(key, 0))
					wait_slots[key] = slot + 1
					px -= CHECKOUT_QUEUE_SPACING * float(slot)
		var node: MeshInstance3D = _cust_nodes[count]
		node.position = Vector3(px, 0.36, pz)
		node.visible = true
		node.material_override = _cust_mats.get(want, _cust_mat_default)
		node.scale = Vector3.ONE
		count += 1
	_hide_some(_cust_nodes, count, _cust_visible)
	_cust_visible = count

## 返回 [最近收银台格: Vector2i, 与格中心的平面距离: float]；_static_checkouts 为空时返回 [Vector2i.ZERO, INF]。
func _nearest_checkout(pos: Vector3, w: int, h: int) -> Array:
	var best_cell: Vector2i = Vector2i.ZERO
	var best_sq: float = INF
	for c in _static_checkouts:
		var cp: Vector3 = _cell_world(int(c.x), int(c.y), w, h)
		var dx: float = pos.x - cp.x
		var dz: float = pos.z - cp.z
		var d2: float = dx * dx + dz * dz
		if d2 < best_sq:
			best_sq = d2
			best_cell = c
	return [best_cell, sqrt(best_sq)]

func _customer_dict_pos(cust, d: Dictionary, w: int, h: int) -> Vector3:
	# 优先使用 S8 提供的插值网格坐标 (x, y)：世界坐标 = 格坐标映射。
	if d.has("x") and d.has("y") and (d["x"] is int or d["x"] is float) and (d["y"] is int or d["y"] is float):
		var gx: float = float(d["x"])
		var gy: float = float(d["y"])
		return Vector3(gx - float(w) / 2.0 + 0.5, 0.0, gy - float(h) / 2.0 + 0.5)
	var cell = _to_cell(d.get("cell", null))
	if cell == null:
		return Vector3.INF
	var c: Vector2i = cell
	var base: Vector3 = _cell_world(c.x, c.y, w, h)
	var t: float = clampf(_read_milli(d) / 1000.0, 0.0, 1.0)
	var dir: int = Protocol.DIR_NONE
	if d.has("dir") and (d["dir"] is int or d["dir"] is float):
		dir = int(d["dir"])
	elif cust != null and cust.has_method("next_dir"):
		var nd = cust.next_dir(_floor, c)
		if (nd is int or nd is float) and int(nd) >= Protocol.DIR_NORTH and int(nd) <= Protocol.DIR_WEST:
			dir = int(nd)
	if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST:
		var dv: Vector2i = Protocol.DIR_VECTORS[dir]
		return base + Vector3(float(dv.x) * (t - 0.5) * 0.8, 0.0, float(dv.y) * (t - 0.5) * 0.8)
	return base

func _customer_vector3_pos(v: Vector3, w: int, h: int) -> Vector3:
	# 兼容两种 Vector3 语义：
	#   - 格子坐标形式 (cell.x, floor, cell.y)：y 为整数且在楼层/格子范围内；
	#   - 世界坐标形式 (worldX, worldY, worldZ)：直接使用。
	if absf(v.y - round(v.y)) < 0.001 \
			and v.x >= 0.0 and v.x <= float(w - 1) \
			and v.z >= 0.0 and v.z <= float(h - 1) \
			and int(round(v.y)) >= 0 and int(round(v.y)) < maxi(1, _floor_count):
		if int(round(v.y)) != _floor:
			return Vector3.INF
		return _cell_world(int(round(v.x)), int(round(v.z)), w, h)
	return Vector3(v.x, 0.0, v.z)

# ---- 货架库存 ----

func _ensure_stock_pool() -> void:
	if not _stock_nodes.is_empty():
		return
	for _i in MAX_SHELF_BLOCKS:
		var mi := MeshInstance3D.new()
		mi.mesh = _mesh_box
		mi.material_override = _stock_mat
		mi.scale = Vector3(0.24, 0.15, 0.24)
		mi.visible = false
		_stock_root.add_child(mi)
		_stock_nodes.append(mi)

func _update_shelf_stock() -> void:
	var retail = _get_system("S7_retail")
	if retail == null or not retail.has_method("get_shelf_total") or _static_shelves.is_empty():
		_hide_some(_stock_nodes, 0, _stock_visible)
		_stock_visible = 0
		return
	var cap: int = 16
	if retail.has_method("get_shelf_capacity"):
		var c = retail.get_shelf_capacity()
		if (c is int or c is float) and int(c) > 0:
			cap = int(c)
	_ensure_stock_pool()
	var per_block: float = maxf(1.0, float(cap) / float(SHELF_BLOCK_MAX))
	var count: int = 0
	for s in _static_shelves:
		if count >= MAX_SHELF_BLOCKS:
			break
		var sd: Dictionary = s
		var anchor: Vector2i = sd["anchor"]
		var center: Vector3 = sd["center"]
		var total = retail.get_shelf_total(_floor, anchor)
		if not (total is int or total is float):
			continue
		var n: int = int(total)
		if n <= 0:
			continue
		var blocks: int = clampi(int(ceil(float(n) / per_block)), 1, SHELF_BLOCK_MAX)
		var col: Color = _shelf_dominant_color(retail, _floor, anchor)
		var mat: StandardMaterial3D = _get_mat(col, 0.25)
		for i in blocks:
			if count >= MAX_SHELF_BLOCKS:
				break
			var node: MeshInstance3D = _stock_nodes[count]
			node.position = center + Vector3(0.0, 0.70 + 0.17 * float(i), 0.0)
			node.visible = true
			node.material_override = mat
			count += 1
	_hide_some(_stock_nodes, count, _stock_visible)
	_stock_visible = count

func _shelf_dominant_color(retail, floor: int, anchor: Vector2i) -> Color:
	if retail.has_method("get_shelf_stock"):
		var stock = retail.get_shelf_stock(floor, anchor)
		if stock is Dictionary and not (stock as Dictionary).is_empty():
			var best_type := ""
			var best_n: int = -1
			for k in (stock as Dictionary).keys():
				var n: int = int((stock as Dictionary)[k])
				if n > best_n:
					best_n = n
					best_type = String(k)
			if best_type != "":
				return ITEM_COLORS.get(best_type, SHELF_STOCK_DEFAULT_COLOR)
	return SHELF_STOCK_DEFAULT_COLOR

func _hide_some(nodes: Array, from_idx: int, prev_visible: int) -> void:
	var end: int = mini(prev_visible, nodes.size())
	for i in range(from_idx, end):
		nodes[i].visible = false

# ============================================================================
# 昼夜光照
# ============================================================================

func _update_lighting(instant: bool) -> void:
	if _env == null or _light == null:
		return
	var phase: int = Protocol.PHASE_NIGHT
	var progress: float = 0.0
	var s10 = _get_system("S10_day_cycle")
	if s10 != null:
		if s10.has_method("get_phase"):
			var p = s10.get_phase()
			if p is int or p is float:
				phase = int(p)
		if s10.has_method("get_phase_progress"):
			var pr = s10.get_phase_progress()
			if pr is int or pr is float:
				progress = clampf(float(pr), 0.0, 1.0)

	var t_bg: Color = NIGHT_BG
	var t_amb: Color = NIGHT_AMB
	var t_amb_e: float = NIGHT_AMB_E
	var t_sun: Color = NIGHT_SUN
	var t_sun_e: float = NIGHT_SUN_E
	if phase == Protocol.PHASE_DAY:
		t_bg = DAY_BG
		t_amb = DAY_AMB
		t_amb_e = DAY_AMB_E
		t_sun = DAY_SUN
		t_sun_e = DAY_SUN_E

	# 阶段尾声（黎明 / 黄昏）向下一阶段轻微过渡。
	if progress > 0.82:
		var edge: float = clampf((progress - 0.82) / 0.18, 0.0, 1.0) * 0.35
		if phase == Protocol.PHASE_DAY:
			t_bg = t_bg.lerp(NIGHT_BG, edge)
			t_amb = t_amb.lerp(NIGHT_AMB, edge)
			t_amb_e = lerpf(t_amb_e, NIGHT_AMB_E, edge)
			t_sun = t_sun.lerp(NIGHT_SUN, edge)
			t_sun_e = lerpf(t_sun_e, NIGHT_SUN_E, edge)
		else:
			t_bg = t_bg.lerp(DAY_BG, edge)
			t_amb = t_amb.lerp(DAY_AMB, edge)
			t_amb_e = lerpf(t_amb_e, DAY_AMB_E, edge)
			t_sun = t_sun.lerp(DAY_SUN, edge)
			t_sun_e = lerpf(t_sun_e, DAY_SUN_E, edge)

	if instant:
		_cur_bg = t_bg
		_cur_amb = t_amb
		_cur_amb_e = t_amb_e
		_cur_sun = t_sun
		_cur_sun_e = t_sun_e
	else:
		var dt: float = 0.016
		if is_inside_tree():
			dt = get_process_delta_time()
		dt = clampf(dt, 0.0, 0.1)
		var alpha: float = 1.0 - exp(-dt * 2.2)
		_cur_bg = _cur_bg.lerp(t_bg, alpha)
		_cur_amb = _cur_amb.lerp(t_amb, alpha)
		_cur_amb_e = lerpf(_cur_amb_e, t_amb_e, alpha)
		_cur_sun = _cur_sun.lerp(t_sun, alpha)
		_cur_sun_e = lerpf(_cur_sun_e, t_sun_e, alpha)

	_env.background_color = _cur_bg
	_env.ambient_light_color = _cur_amb
	_env.ambient_light_energy = _cur_amb_e
	_light.light_color = _cur_sun
	_light.light_energy = _cur_sun_e

# ============================================================================
# 输入：滚轮缩放、中键/右键拖拽平移、Q/E（PageUp/PageDown）切层
# ============================================================================

func _unhandled_input(event: InputEvent) -> void:
	if _camera == null:
		return
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			_zoom_by(CAM_WHEEL_ZOOM_IN)
			_mark_handled()
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_zoom_by(CAM_WHEEL_ZOOM_OUT)
			_mark_handled()
		elif mb.button_index == MOUSE_BUTTON_MIDDLE or mb.button_index == MOUSE_BUTTON_RIGHT:
			_panning = mb.pressed
			if mb.pressed:
				_mark_handled()
	elif event is InputEventMouseMotion:
		if _panning:
			var mm: InputEventMouseMotion = event
			_pan_by_pixels(mm.relative)
			_mark_handled()
	elif event is InputEventKey:
		var ke: InputEventKey = event
		if ke.pressed and not ke.echo:
			if ke.keycode == KEY_Q or ke.keycode == KEY_PAGEUP:
				set_floor(_floor - 1)
				_mark_handled()
			elif ke.keycode == KEY_E or ke.keycode == KEY_PAGEDOWN:
				set_floor(_floor + 1)
				_mark_handled()

func _mark_handled() -> void:
	var vp := get_viewport()
	if vp != null:
		vp.set_input_as_handled()

func _zoom_by(factor: float) -> void:
	if _camera == null:
		return
	_camera.size = clampf(_camera.size * factor, CAM_SIZE_MIN, CAM_SIZE_MAX)

func _pan_by_pixels(rel: Vector2) -> void:
	if _camera == null:
		return
	var vsize: Vector2 = Vector2(1152.0, 648.0)
	var vp := get_viewport()
	if vp != null:
		var vs: Vector2 = vp.get_visible_rect().size
		if vs.y > 1.0:
			vsize = vs
	var wpp: float = _camera.size / vsize.y
	var right: Vector3 = _cam_basis.x
	var up_ground: Vector3 = Vector3(_cam_basis.y.x, 0.0, _cam_basis.y.z)
	if up_ground.length_squared() < 1e-6:
		return
	up_ground = up_ground.normalized()
	# 拖拽时让画面内容跟随光标：水平反向，竖直沿屏幕上方对应的地面方向。
	_cam_focus += (-right * rel.x + up_ground * rel.y) * wpp
	var lim_x: float = float(_static_w) * 0.5 + CAM_FOCUS_PAD_X
	var lim_z: float = float(_static_h) * 0.5 + CAM_FOCUS_PAD_Z
	_cam_focus.x = clampf(_cam_focus.x, -lim_x, lim_x)
	_cam_focus.z = clampf(_cam_focus.z, -lim_z, lim_z)
	_cam_focus.y = 0.0
	_apply_camera()

# ============================================================================
# 建造交互扩展：屏幕拾取 / 格子↔世界 / 悬停预览
# ============================================================================

## 当前楼层网格尺寸；grid 缺失或返回异常时回退到已构建静态层尺寸 / 12×8。
func get_grid_size() -> Vector2i:
	return _current_grid_size()

func _current_grid_size() -> Vector2i:
	var grid = _get_grid()
	if grid != null and grid.has_method("get_floor_size"):
		var size = grid.get_floor_size(_floor)
		if size is Vector2i and (size as Vector2i).x > 0 and (size as Vector2i).y > 0:
			return size
	if _static_w > 0 and _static_h > 0:
		return Vector2i(_static_w, _static_h)
	return Vector2i(12, 8)

## 当前楼层某格中心的世界坐标（与 _cell_world 一致）。
func cell_to_world(cell: Vector2i) -> Vector3:
	var sz: Vector2i = _current_grid_size()
	return _cell_world(cell.x, cell.y, sz.x, sz.y)

## 屏幕坐标 → 当前楼层格子坐标。
## 用正交相机 project_ray_origin/normal 与 y=0 平面求交，再按 _cell_world 的逆映射换算。
## 返回 {ok: bool, floor: int, cell: Vector2i}；越界 / 相机不可用时 ok=false。
func screen_to_cell(screen_pos: Vector2) -> Dictionary:
	var res := {"ok": false, "floor": _floor, "cell": Vector2i(-1, -1)}
	if _camera == null or not is_inside_tree() or not _camera.is_inside_tree():
		return res
	var origin: Vector3 = _camera.project_ray_origin(screen_pos)
	var ray_dir: Vector3 = _camera.project_ray_normal(screen_pos)
	var hit = Plane(Vector3.UP, 0.0).intersects_ray(origin, ray_dir)
	if hit == null or not (hit is Vector3):
		return res
	var world_pos: Vector3 = hit
	if not world_pos.is_finite():
		return res
	var sz: Vector2i = _current_grid_size()
	var w: int = sz.x
	var h: int = sz.y
	if w <= 0 or h <= 0:
		return res
	var cx: int = int(round(world_pos.x + float(w) / 2.0 - 0.5))
	var cy: int = int(round(world_pos.z + float(h) / 2.0 - 0.5))
	res["cell"] = Vector2i(cx, cy)
	res["ok"] = cx >= 0 and cy >= 0 and cx < w and cy < h
	return res

func _ensure_hover_root() -> void:
	if _camera == null:
		_ensure_scene()
	if _hover_root == null:
		_hover_root = Node3D.new()
		_hover_root.name = "HoverPreview"
		_hover_root.visible = false
		add_child(_hover_root)

## 在当前层 cell 上显示/更新半透明预览方块。
## valid=true 绿色 / false 红色；kind 区分形状（传送带扁平、机器方块、货架 1×2 长条、垂直带高柱、
## 动线薄片、kind=-1 拆除红色覆盖）；dir 显示方向箭头。重复调用仅更新，不泄漏节点。
## show=false 等同 clear_hover()。
func set_hover_cell(cell: Vector2i, valid: bool, kind: int, dir: int, show: bool = true) -> void:
	_ensure_hover_root()
	if _hover_root == null:
		return
	if not show:
		clear_hover()
		return
	var sz: Vector2i = _current_grid_size()
	var sig: String = "%d|%d|%d|%d|%d|%d|%d|%d" % [
		_floor, cell.x, cell.y, 1 if valid else 0, kind, dir, sz.x, sz.y,
	]
	if _hover_shown and sig == _hover_sig:
		return
	_hover_sig = sig
	_hover_shown = true
	_free_children(_hover_root)
	_hover_root.visible = true
	_build_hover(cell, valid, kind, dir, sz)

func clear_hover() -> void:
	_hover_shown = false
	_hover_sig = ""
	if _hover_root != null:
		_hover_root.visible = false
		_free_children(_hover_root)

func _hover_mat(valid: bool, accent: bool) -> StandardMaterial3D:
	var key: String = ("v" if valid else "i") + (":a" if accent else ":b")
	if _hover_mats.has(key):
		return _hover_mats[key]
	var col: Color = Color(0.22, 0.95, 0.42) if valid else Color(1.0, 0.24, 0.22)
	if accent:
		col = col.lightened(0.45)
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(col.r, col.g, col.b, 0.94 if accent else 0.52)
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.render_priority = 1
	_hover_mats[key] = m
	return m

func _hover_box(parent: Node3D, pos: Vector3, size: Vector3, mat: Material, rot: Vector3 = Vector3.ZERO) -> MeshInstance3D:
	return _add_hover_mesh(parent, _mesh_box, pos, size, mat, rot)

func _hover_cone(parent: Node3D, pos: Vector3, mat: Material, rot: Vector3 = Vector3.ZERO, scl: float = 1.5) -> MeshInstance3D:
	return _add_hover_mesh(parent, _mesh_cone, pos, Vector3(scl, scl, scl), mat, rot)

func _add_hover_mesh(parent: Node3D, mesh: Mesh, pos: Vector3, scale_v: Vector3, mat: Material, rot: Vector3 = Vector3.ZERO) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.position = pos
	mi.scale = scale_v
	mi.rotation = rot
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
	return mi

func _build_hover(cell: Vector2i, valid: bool, kind: int, dir: int, sz: Vector2i) -> void:
	if _hover_root == null:
		return
	var w: int = sz.x
	var h: int = sz.y
	var pos: Vector3 = _cell_world(cell.x, cell.y, w, h)
	var body: StandardMaterial3D = _hover_mat(valid, false)
	var accent: StandardMaterial3D = _hover_mat(valid, true)
	var has_2d_dir: bool = dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST

	# 拆除工具（kind=-1）：红色半透明覆盖整格，带亮色顶板（无论 valid 均以红色表达拆除）。
	if kind < 0:
		var dem_body: StandardMaterial3D = _hover_mat(false, false)
		var dem_accent: StandardMaterial3D = _hover_mat(false, true)
		_hover_box(_hover_root, pos + Vector3(0.0, 0.42, 0.0), Vector3(0.92, 0.84, 0.92), dem_body)
		_hover_box(_hover_root, pos + Vector3(0.0, 0.87, 0.0), Vector3(0.92, 0.06, 0.92), dem_accent)
		return

	match kind:
		Protocol.TILE_BELT, Protocol.TILE_SPLITTER, Protocol.TILE_MERGER:
			# 扁平带面 + 方向箭头。
			_hover_box(_hover_root, pos + Vector3(0.0, 0.12, 0.0), Vector3(0.86, 0.12, 0.86), body)
			if has_2d_dir:
				_hover_cone(_hover_root, pos + Vector3(0.0, 0.36, 0.0), accent, _dir_rotation(dir))
		Protocol.TILE_VERTICAL_BELT:
			# 高柱 + 上/下箭头（dir: VERT_UP=0 / VERT_DOWN=1）。
			_hover_box(_hover_root, pos + Vector3(0.0, 0.60, 0.0), Vector3(0.34, 1.16, 0.34), body)
			if dir == Protocol.VERT_DOWN:
				_hover_cone(_hover_root, pos + Vector3(0.0, 1.26, 0.0), accent, Vector3(PI, 0.0, 0.0))
			else:
				_hover_cone(_hover_root, pos + Vector3(0.0, 1.26, 0.0), accent, Vector3.ZERO)
		Protocol.TILE_MACHINE:
			# 机器方块 + 顶盖 + 输出方向箭头。
			_hover_box(_hover_root, pos + Vector3(0.0, 0.40, 0.0), Vector3(0.80, 0.78, 0.80), body)
			_hover_box(_hover_root, pos + Vector3(0.0, 0.84, 0.0), Vector3(0.52, 0.14, 0.52), accent)
			if has_2d_dir:
				_hover_cone(_hover_root, pos + Vector3(0.0, 1.10, 0.0), accent, _dir_rotation(dir))
		Protocol.TILE_SOURCE:
			_hover_box(_hover_root, pos + Vector3(0.0, 0.35, 0.0), Vector3(0.78, 0.68, 0.78), body)
			_hover_box(_hover_root, pos + Vector3(0.0, 0.72, 0.0), Vector3(0.48, 0.08, 0.48), accent)
			if has_2d_dir:
				_hover_cone(_hover_root, pos + Vector3(0.0, 0.98, 0.0), accent, _dir_rotation(dir))
		Protocol.TILE_SHELF:
			# 1×2 长条：锚点 cell + dir 指向第二格。
			var second: Vector2i = cell
			if has_2d_dir:
				second = cell + Protocol.DIR_VECTORS[dir]
			var second_pos: Vector3 = _cell_world(second.x, second.y, w, h)
			var center: Vector3 = (pos + second_pos) * 0.5
			var along_x: bool = dir == Protocol.DIR_EAST or dir == Protocol.DIR_WEST or not has_2d_dir
			var body_size: Vector3 = Vector3(1.86, 0.52, 0.78) if along_x else Vector3(0.78, 0.52, 1.86)
			_hover_box(_hover_root, center + Vector3(0.0, 0.30, 0.0), body_size, body)
			var top_size: Vector3 = Vector3(1.88, 0.08, 0.86) if along_x else Vector3(0.86, 0.08, 1.88)
			_hover_box(_hover_root, center + Vector3(0.0, 0.60, 0.0), top_size, accent)
			if has_2d_dir:
				_hover_cone(_hover_root, pos + Vector3(0.0, 0.86, 0.0), accent, _dir_rotation(dir), 1.2)
		Protocol.TILE_RECYCLE_SCRAP, Protocol.TILE_RECYCLE_CASH:
			_hover_box(_hover_root, pos + Vector3(0.0, 0.32, 0.0), Vector3(0.76, 0.64, 0.76), body)
			_hover_box(_hover_root, pos + Vector3(0.0, 0.68, 0.0), Vector3(0.44, 0.10, 0.44), accent)
			if has_2d_dir:
				_hover_cone(_hover_root, pos + Vector3(0.0, 0.92, 0.0), accent, _dir_rotation(dir))
		Protocol.TILE_WALKWAY:
			# 动线薄片。
			_hover_box(_hover_root, pos + Vector3(0.0, 0.04, 0.0), Vector3(0.86, 0.08, 0.86), body)
		Protocol.TILE_ENTRANCE, Protocol.TILE_EXIT:
			_hover_box(_hover_root, pos + Vector3(0.0, 0.05, 0.0), Vector3(0.86, 0.10, 0.86), body)
			_hover_box(_hover_root, pos + Vector3(-0.34, 0.32, 0.0), Vector3(0.10, 0.52, 0.62), accent)
			_hover_box(_hover_root, pos + Vector3(0.34, 0.32, 0.0), Vector3(0.10, 0.52, 0.62), accent)
			_hover_box(_hover_root, pos + Vector3(0.0, 0.60, 0.0), Vector3(0.78, 0.08, 0.14), accent)
		Protocol.TILE_ESCALATOR:
			_hover_box(_hover_root, pos + Vector3(0.0, 0.25, 0.0), Vector3(0.66, 0.14, 0.98), body, Vector3(deg_to_rad(-20.0), 0.0, 0.0))
			_hover_box(_hover_root, pos + Vector3(-0.38, 0.32, 0.0), Vector3(0.08, 0.38, 1.0), accent)
			_hover_box(_hover_root, pos + Vector3(0.38, 0.32, 0.0), Vector3(0.08, 0.38, 1.0), accent)
		Protocol.TILE_CHECKOUT:
			_hover_box(_hover_root, pos + Vector3(0.0, 0.28, 0.0), Vector3(0.82, 0.54, 0.64), body)
			_hover_box(_hover_root, pos + Vector3(0.2, 0.64, 0.0), Vector3(0.26, 0.20, 0.28), accent)
		Protocol.TILE_AUTO_CHECKOUT:
			_hover_box(_hover_root, pos + Vector3(0.0, 0.34, 0.0), Vector3(0.74, 0.66, 0.74), body)
			_hover_box(_hover_root, pos + Vector3(0.0, 0.74, -0.08), Vector3(0.44, 0.12, 0.36), accent)
		_:
			_hover_box(_hover_root, pos + Vector3(0.0, 0.10, 0.0), Vector3(0.86, 0.16, 0.86), body)
