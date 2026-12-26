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
## 外观约定：场景内物体的几何体与基础材质全部来自 res://src/prefabs/*.tscn 预制体场景
## （可在编辑器里直接改节点/网格/材质），这里只负责实例化、摆位、按方向/类型/状态切换属性。
## 对 S2 / S4 / S7 / S8 / S10 的读取全部做 null / has_method 防护：系统缺失或方法未实现时只是不显示对应内容。

const Protocol = preload("res://src/core/protocol.gd")

# ---- 预制体场景（res://src/prefabs/）----
const PREFAB_SLAB: PackedScene = preload("res://src/prefabs/floor/slab.tscn")
const PREFAB_FLOOR_BASE: PackedScene = preload("res://src/prefabs/floor/floor_base.tscn")
const PREFAB_TILE_BASE: PackedScene = preload("res://src/prefabs/floor/tile_base.tscn")
const PREFAB_BELT: PackedScene = preload("res://src/prefabs/logistics/belt.tscn")
const PREFAB_SPLITTER: PackedScene = preload("res://src/prefabs/logistics/splitter.tscn")
const PREFAB_MERGER: PackedScene = preload("res://src/prefabs/logistics/merger.tscn")
const PREFAB_VERTICAL_BELT: PackedScene = preload("res://src/prefabs/logistics/vertical_belt.tscn")
const PREFAB_MACHINE: PackedScene = preload("res://src/prefabs/logistics/machine.tscn")
const PREFAB_FARM: PackedScene = preload("res://src/prefabs/logistics/farm.tscn")
const PREFAB_SOURCE: PackedScene = preload("res://src/prefabs/logistics/source.tscn")
const PREFAB_SHELF: PackedScene = preload("res://src/prefabs/logistics/shelf.tscn")
const PREFAB_RECYCLE_SCRAP: PackedScene = preload("res://src/prefabs/logistics/recycle_scrap.tscn")
const PREFAB_RECYCLE_CASH: PackedScene = preload("res://src/prefabs/logistics/recycle_cash.tscn")
const PREFAB_ENTRANCE: PackedScene = preload("res://src/prefabs/retail/entrance.tscn")
const PREFAB_EXIT: PackedScene = preload("res://src/prefabs/retail/exit.tscn")
const PREFAB_ESCALATOR: PackedScene = preload("res://src/prefabs/retail/escalator.tscn")
const PREFAB_CHECKOUT: PackedScene = preload("res://src/prefabs/retail/checkout.tscn")
const PREFAB_AUTO_CHECKOUT: PackedScene = preload("res://src/prefabs/retail/auto_checkout.tscn")
const PREFAB_WALKWAY_PAD: PackedScene = preload("res://src/prefabs/logistics/walkway_pad.tscn")
const PREFAB_HOVER_DEMOLISH: PackedScene = preload("res://src/prefabs/logistics/hover_demolish.tscn")
const PREFAB_ITEM: PackedScene = preload("res://src/prefabs/logistics/item.tscn")
const PREFAB_CUSTOMER: PackedScene = preload("res://src/prefabs/retail/customer.tscn")
const PREFAB_MACHINE_BAR: PackedScene = preload("res://src/prefabs/logistics/machine_bar.tscn")
const PREFAB_STOCK_BLOCK: PackedScene = preload("res://src/prefabs/logistics/stock_block.tscn")

# ---- 尺度与相机 ----
const CELL_SIZE := 1.0
## 透视正俯视相机：始终位于注视点（地面 y=0 上的焦点）正上方，垂直向下看（视角固定，不产生任何偏转/倾角）。
## 相机高度决定视野大小（滚轮缩放 = 升降相机高度）；垂直视场角 CAM_FOV。
const CAM_HEIGHT_DEFAULT := 16.0
const CAM_HEIGHT_MIN := 6.4
const CAM_HEIGHT_MAX := 34.5
const CAM_FOV := 50.0
## 正俯视朝向：x=世界 +X（屏幕右），y=世界 -Z（屏幕上，格子 y 增大方向向下），z=世界 +Y（相机后方，看向 -Y）。
const CAM_BASIS_TOP_DOWN := Basis(Vector3(1, 0, 0), Vector3(0, 0, -1), Vector3(0, 1, 0))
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

# ---- 地砖底色（运行时按格子类型给 tile_base 预制体的 Body 节点着色）----
const COL_TILE_EMPTY := Color(0.16, 0.18, 0.23)
const COL_TILE_DARK := Color(0.21, 0.235, 0.29)
const COL_SHELF_BASE := Color(0.31, 0.21, 0.12)
const COL_WALK_BASE := Color(0.67, 0.70, 0.75)
const COL_ENTRANCE_BASE := Color(0.14, 0.40, 0.23)
const COL_EXIT_BASE := Color(0.46, 0.17, 0.15)
const COL_ESC_BASE := Color(0.32, 0.22, 0.47)
const COL_CHECKOUT_BASE := Color(0.10, 0.38, 0.42)
const COL_AUTO_BASE := Color(0.09, 0.34, 0.35)
const COL_SOURCE_BASE := Color(0.13, 0.27, 0.18)
const COL_RECYCLE_BASE := Color(0.21, 0.23, 0.26)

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
## 楼层底座（Slab 楼板 + Tiles 整片地砖）：1F 初始尺寸复用场景里预建的 StaticFloor/FloorBase，
## 其它楼层或扩面积后才用预制体重建；内容物体叠在底座上面，重建内容时不动它。
var _floor_base: Node3D = null
## 底座的地砖节点（tile_base 预制体实例），按 idx = y * w + x 索引，用于按格子类型着色。
var _floor_tiles: Array[Node3D] = []
# 性能缓存：网格只在 world.tick 变化（命令生效）或切层时才可能改变；动态实体同理。
var _last_sig_tick: int = -1
var _last_sig_floor: int = -1
var _dyn_valid: bool = false
var _last_dyn_tick: int = -1
var _last_dyn_floor: int = -1

# ---- 动态实体共享材质（按类型/状态缓存，避免重复创建；几何体来自预制体）----
var _mat_cache: Dictionary = {}
var _item_mats: Dictionary = {}
var _item_mat_default: StandardMaterial3D = null
var _cust_mats: Dictionary = {}
var _cust_mat_default: StandardMaterial3D = null
var _state_mats: Dictionary = {}
var _state_mat_default: StandardMaterial3D = null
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

# ---- 拖拽平移 ----
## 单次鼠标移动事件超过视口高度的这个比例（且至少 PAN_TELEPORT_MIN_PX 像素）视为光标瞬移，忽略该帧位移。
const PAN_TELEPORT_FRAC := 0.3
const PAN_TELEPORT_MIN_PX := 140.0
## position 增量与 relative 不一致的判定阈值（像素）；超过则视为异常事件（内嵌窗口 / 光标回中 / 事件拼接）。
const PAN_SYNC_EPS := 0.75
const PAN_MOUSE_MASK := MOUSE_BUTTON_MASK_RIGHT | MOUSE_BUTTON_MASK_MIDDLE

# ---- 相机 ----
var _cam_focus: Vector3 = Vector3.ZERO
var _cam_basis: Basis = Basis.IDENTITY
## 相机在注视点正上方的高度（透视相机靠升降高度缩放）。
var _cam_height: float = CAM_HEIGHT_DEFAULT
var _panning: bool = false
var _pan_last_pos: Vector2 = Vector2.ZERO
var _pan_has_last: bool = false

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
	_cam_height = CAM_HEIGHT_DEFAULT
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
	# WASD / 方向键持续移动相机（见 _process）。
	set_process(true)

	# 节点优先复用 prototype_view.tscn 里摆好的子节点；脚本直接 new() 时（如测试）再按同样参数创建。
	# 透视相机正俯视（位于楼正上方、垂直向下看，视角固定），高度 CAM_HEIGHT_DEFAULT、视场角 CAM_FOV（可滚轮缩放）。
	_cam_basis = _compute_cam_basis()
	_camera = get_node_or_null("TopDownCamera") as Camera3D
	if _camera == null:
		_camera = get_node_or_null("OrthoCamera") as Camera3D
	if _camera == null:
		_camera = Camera3D.new()
		_camera.name = "TopDownCamera"
		add_child(_camera)
	_camera.projection = Camera3D.PROJECTION_PERSPECTIVE
	_camera.fov = CAM_FOV
	_camera.near = 0.1
	_camera.far = 200.0
	_camera.current = true
	_apply_camera()

	# 平行光（白班暖亮，夜班偏冷偏暗）。
	_light = get_node_or_null("Sun") as DirectionalLight3D
	if _light == null:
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

	# 环境：简单背景色 + 颜色环境光。场景里的 Environment 会被所有实例共享，运行时先复制一份。
	_world_env = get_node_or_null("WorldEnvironment") as WorldEnvironment
	if _world_env == null:
		_world_env = WorldEnvironment.new()
		_world_env.name = "WorldEnvironment"
		add_child(_world_env)
	if _world_env.environment != null:
		_env = _world_env.environment.duplicate()
	else:
		_env = _make_default_env()
	_world_env.environment = _env

	# 动态实体共享材质（按类型/状态预建；几何体来自预制体场景）。
	_item_mat_default = _get_mat(ITEM_DEFAULT_COLOR, 0.20)
	for k in ITEM_COLORS.keys():
		_item_mats[k] = _get_mat(ITEM_COLORS[k], 0.24)
	_cust_mat_default = _get_mat(CUSTOMER_DEFAULT_COLOR, 0.30)
	for k in CUSTOMER_COLORS.keys():
		_cust_mats[k] = _get_mat(CUSTOMER_COLORS[k], 0.30)
	_state_mat_default = _get_mat(STATE_DEFAULT_COLOR, 1.0)
	for k in STATE_COLORS.keys():
		_state_mats[k] = _get_mat(STATE_COLORS[k], 1.1)
	_stock_mat = _get_mat(SHELF_STOCK_DEFAULT_COLOR, 0.25)

	# 初始光照取场景里预建的灯光 / 环境参数（编辑器里看到的就是初始画面），之后按昼夜阶段插值。
	_cur_bg = _env.background_color
	_cur_amb = _env.ambient_light_color
	_cur_amb_e = _env.ambient_light_energy
	if _light != null:
		_cur_sun = _light.light_color
		_cur_sun_e = _light.light_energy

	# 根节点：静态几何体与动态实体分开（场景里有就复用，没有就创建）。
	_static_root = _ensure_root("StaticFloor", self)
	_floor_base = _static_root.get_node_or_null("FloorBase") as Node3D
	_floor_tiles.clear()
	# 悬停预览：放在静态层之上，静态层重建不影响它；默认隐藏。
	_hover_root = _ensure_root("HoverPreview", self)
	_hover_root.visible = false
	_dynamic_root = _ensure_root("DynamicEntities", self)
	_item_root = _ensure_root("ItemPool", _dynamic_root)
	_cust_root = _ensure_root("CustomerPool", _dynamic_root)
	_bar_root = _ensure_root("MachineBarPool", _dynamic_root)
	_stock_root = _ensure_root("ShelfStockPool", _dynamic_root)

func _make_default_env() -> Environment:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = NIGHT_BG
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = NIGHT_AMB
	env.ambient_light_energy = NIGHT_AMB_E
	env.ambient_light_sky_contribution = 0.0
	env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	return env

func _ensure_root(node_name: String, parent: Node) -> Node3D:
	var n := parent.get_node_or_null(node_name) as Node3D
	if n == null:
		n = Node3D.new()
		n.name = node_name
		parent.add_child(n)
	return n

func _compute_cam_basis() -> Basis:
	# 正俯视：相机局部 -Z 指向世界 -Y（垂直向下），屏幕上方对应世界 -Z；没有任何偏转/倾角。
	return CAM_BASIS_TOP_DOWN.orthonormalized()

func _apply_camera() -> void:
	if _camera == null:
		return
	_camera.transform = Transform3D(_cam_basis, _cam_focus + Vector3(0.0, _cam_height, 0.0))

## 地面平面上的可见高度（世界单位）：透视相机正俯视时 = 2 * 高度 * tan(fov/2)。
func _ground_visible_height() -> float:
	return 2.0 * _cam_height * tan(deg_to_rad(CAM_FOV * 0.5))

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
	_static_machines.clear()
	_static_shelves.clear()
	_static_checkouts.clear()
	_static_w = 0
	_static_h = 0
	var grid = _get_grid()
	if grid == null or not grid.has_method("get_kind") or not grid.has_method("get_floor_size"):
		_drop_floor_base()
		_clear_static_content()
		return
	var size = grid.get_floor_size(_floor)
	if not (size is Vector2i):
		_drop_floor_base()
		_clear_static_content()
		return
	var w: int = int((size as Vector2i).x)
	var h: int = int((size as Vector2i).y)
	if w <= 0 or h <= 0:
		_drop_floor_base()
		_clear_static_content()
		return
	_static_w = w
	_static_h = h

	# 地板（楼板 + 每格地砖）：优先复用场景里预建的 FloorBase（floor_base.tscn，尺寸 = 初始大楼大小）；
	# 只有切到其它楼层或大楼扩面积后才按预制体重建底座。内容物体每次清空后叠放在底座上面。
	_ensure_floor_base(w, h)
	_clear_static_content()

	for y in h:
		for x in w:
			var cell := Vector2i(x, y)
			var kind: int = int(grid.get_kind(_floor, cell))
			var dir: int = int(grid.get_dir(_floor, cell)) if grid.has_method("get_dir") else Protocol.DIR_NONE
			var pos: Vector3 = _cell_world(x, y, w, h)

			# 每格地砖底座（FloorBase 里的 tile_base 预制体实例，按格子类型着色；缺格时回退到现场实例化）。
			var tile: Node3D = _floor_tile_at(x, y, w)
			if tile != null:
				if tile.has_method("set_node_color"):
					tile.call("set_node_color", "Body", _base_color_for(kind))
			else:
				var fallback = _spawn_at(PREFAB_TILE_BASE, pos + Vector3(0.0, -0.05, 0.0))
				if fallback != null and fallback.has_method("set_node_color"):
					fallback.call("set_node_color", "Body", _base_color_for(kind))

			if kind == Protocol.TILE_SHELF:
				_build_shelf_cell(grid, cell, dir, w, h)
				continue

			match kind:
				Protocol.TILE_BELT:
					_spawn_arrow_at(PREFAB_BELT, pos, dir)
				Protocol.TILE_SPLITTER:
					_spawn_arrow_at(PREFAB_SPLITTER, pos, dir)
				Protocol.TILE_MERGER:
					_spawn_arrow_at(PREFAB_MERGER, pos, dir)
				Protocol.TILE_VERTICAL_BELT:
					var vb = _spawn_at(PREFAB_VERTICAL_BELT, pos)
					if vb != null and vb.has_method("configure"):
						vb.call("configure", dir)
				Protocol.TILE_MACHINE:
					# 多格机器（如 2×2 农田）只在锚点格生成一个预制体
					if grid.has_method("get_anchor") and grid.get_anchor(_floor, cell) != cell:
						continue
					_build_machine(grid, cell, pos)
					_static_machines.append(cell)
				Protocol.TILE_SOURCE:
					_spawn_arrow_at(PREFAB_SOURCE, pos, dir)
					_static_machines.append(cell)
				Protocol.TILE_RECYCLE_SCRAP:
					_spawn_arrow_at(PREFAB_RECYCLE_SCRAP, pos, dir)
				Protocol.TILE_RECYCLE_CASH:
					_spawn_arrow_at(PREFAB_RECYCLE_CASH, pos, dir)
				Protocol.TILE_WALKWAY:
					_spawn_at(PREFAB_WALKWAY_PAD, pos)
				Protocol.TILE_ENTRANCE:
					_spawn_at(PREFAB_ENTRANCE, pos)
				Protocol.TILE_EXIT:
					_spawn_at(PREFAB_EXIT, pos)
				Protocol.TILE_ESCALATOR:
					_spawn_at(PREFAB_ESCALATOR, pos)
				Protocol.TILE_CHECKOUT:
					_spawn_at(PREFAB_CHECKOUT, pos)
					_static_checkouts.append(cell)
				Protocol.TILE_AUTO_CHECKOUT:
					_spawn_at(PREFAB_AUTO_CHECKOUT, pos)
					_static_checkouts.append(cell)
				_:
					pass

# ---- 楼层底座（预建的 FloorBase 复用 / 按需重建）----

## 清掉静态层里的内容物体，保留楼层底座 FloorBase。
func _clear_static_content() -> void:
	if _static_root == null:
		return
	for c in _static_root.get_children():
		if c == _floor_base:
			continue
		_static_root.remove_child(c)
		c.queue_free()

func _drop_floor_base() -> void:
	if _floor_base != null and is_instance_valid(_floor_base):
		if _floor_base.get_parent() == _static_root:
			_static_root.remove_child(_floor_base)
		_floor_base.queue_free()
	_floor_base = null
	_floor_tiles.clear()

## 确保当前楼层的底座（Slab + Tiles）存在并与 (floor, w, h) 匹配。
## 1F 初始尺寸直接复用场景里预建的 FloorBase（prototype_view.tscn → StaticFloor/FloorBase）；
## 尺寸不符（扩面积）或其它楼层时才用预制体搭一份同结构的底座。
func _ensure_floor_base(w: int, h: int) -> void:
	var existing: Node3D = _floor_base
	if existing == null or not is_instance_valid(existing) or existing.get_parent() != _static_root:
		existing = _static_root.get_node_or_null("FloorBase") as Node3D
	if existing != null and _floor_base_matches(existing, _floor, w, h):
		_floor_base = existing
		if existing.get_index() != 0:
			_static_root.move_child(existing, 0)
		_adopt_floor_tiles(existing, w, h)
		return
	if existing != null:
		if existing.get_parent() == _static_root:
			_static_root.remove_child(existing)
		existing.queue_free()
	_floor_base = null
	_floor_tiles.clear()
	var node: Node3D = null
	if _floor == 0 and PREFAB_FLOOR_BASE != null:
		var inst = PREFAB_FLOOR_BASE.instantiate()
		if inst is Node3D and _floor_base_matches(inst as Node3D, _floor, w, h):
			node = inst as Node3D
		elif inst != null:
			inst.free()
	if node == null:
		node = _build_floor_base(w, h)
	node.name = "FloorBase"
	_static_root.add_child(node)
	_static_root.move_child(node, 0)
	_floor_base = node
	_adopt_floor_tiles(node, w, h)

func _floor_base_matches(node: Node3D, floor: int, w: int, h: int) -> bool:
	if node == null:
		return false
	if node.get_node_or_null("Slab") == null or node.get_node_or_null("Tiles") == null:
		return false
	var mf = node.get_meta("floor", -1)
	var mw = node.get_meta("grid_w", 0)
	var mh = node.get_meta("grid_h", 0)
	if not (mf is int or mf is float) or not (mw is int or mw is float) or not (mh is int or mh is float):
		return false
	return int(mf) == floor and int(mw) == w and int(mh) == h

## 非预建情况下的通用底座：slab + 每格 tile_base 预制体，节点结构与 floor_base.tscn 一致（Slab + Tiles/Tile_x_y）。
func _build_floor_base(w: int, h: int) -> Node3D:
	var root := Node3D.new()
	root.name = "FloorBase"
	root.set_meta("floor", _floor)
	root.set_meta("grid_w", w)
	root.set_meta("grid_h", h)
	var slab = PREFAB_SLAB.instantiate()
	if slab is Node3D:
		var s3: Node3D = slab as Node3D
		s3.name = "Slab"
		s3.position = Vector3(0.0, -0.17, 0.0)
		s3.scale = Vector3(float(w) + 0.5, 0.12, float(h) + 0.5)
		root.add_child(s3)
	var tiles := Node3D.new()
	tiles.name = "Tiles"
	root.add_child(tiles)
	for y in h:
		for x in w:
			var t = PREFAB_TILE_BASE.instantiate()
			if t is Node3D:
				var t3: Node3D = t as Node3D
				t3.name = "Tile_%d_%d" % [x, y]
				t3.position = _cell_world(x, y, w, h) + Vector3(0.0, -0.05, 0.0)
				tiles.add_child(t3)
	return root

func _adopt_floor_tiles(node: Node3D, w: int, h: int) -> void:
	_floor_tiles.clear()
	_floor_tiles.resize(w * h)
	var tiles_node: Node = node.get_node_or_null("Tiles") if node != null else null
	if tiles_node == null:
		return
	for y in h:
		for x in w:
			var t := tiles_node.get_node_or_null("Tile_%d_%d" % [x, y]) as Node3D
			_floor_tiles[y * w + x] = t

func _floor_tile_at(x: int, y: int, w: int) -> Node3D:
	var idx: int = y * w + x
	if idx < 0 or idx >= _floor_tiles.size():
		return null
	var t: Node3D = _floor_tiles[idx]
	if t == null or not is_instance_valid(t):
		return null
	return t

func _base_color_for(kind: int) -> Color:
	match kind:
		Protocol.TILE_EMPTY:
			return COL_TILE_EMPTY
		Protocol.TILE_SHELF:
			return COL_SHELF_BASE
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

# ---- 预制体实例化辅助 ----

## 实例化预制体并挂到静态层，pos 为所在格子中心的世界坐标。
func _spawn_at(packed: PackedScene, pos: Vector3) -> Node3D:
	var node = packed.instantiate()
	if node is Node3D:
		(node as Node3D).position = pos
	_static_root.add_child(node)
	return node as Node3D

## 实例化带 Arrow 子节点的预制体（传送带 / 进货口 / 回收机），并让箭头指向 dir。
func _spawn_arrow_at(packed: PackedScene, pos: Vector3, dir: int) -> Node3D:
	var node: Node3D = _spawn_at(packed, pos)
	if node != null and node.has_method("set_arrow_dir"):
		node.call("set_arrow_dir", dir)
	return node

func _build_shelf_cell(grid, cell: Vector2i, dir: int, w: int, h: int) -> void:
	# 货架占 1×2 两格：两格地砖已在主循环铺好并染成棕色，仅在锚点格放一个 shelf 预制体（默认沿 X，N/S 时旋转 90°）。
	if not _is_shelf_anchor(grid, _floor, cell, dir):
		return
	var second: Vector2i = cell
	if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST:
		second = cell + Protocol.DIR_VECTORS[dir]
	var a_pos: Vector3 = _cell_world(cell.x, cell.y, w, h)
	var b_pos: Vector3 = _cell_world(second.x, second.y, w, h)
	var center: Vector3 = (a_pos + b_pos) * 0.5
	var along_x: bool = dir == Protocol.DIR_EAST or dir == Protocol.DIR_WEST or dir < 0 or dir > 3
	var node: Node3D = _spawn_at(PREFAB_SHELF, center)
	if node != null and not along_x:
		node.rotation.y = PI * 0.5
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

func _build_machine(grid, cell: Vector2i, pos: Vector3) -> void:
	var mid: String = _machine_id_at(grid, cell)
	if mid == "farm":
		# 微型农田：2×2 专用预制体（本地 +X = 正面），按 dir 绕 Y 旋转
		var farm: Node3D = _spawn_at(PREFAB_FARM, pos)
		if farm != null:
			var dir: int = int(grid.get_dir(_floor, cell)) if grid.has_method("get_dir") else Protocol.DIR_EAST
			farm.rotation.y = float(1 - dir) * PI * 0.5 if (dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST) else 0.0
		return
	var node: Node3D = _spawn_at(PREFAB_MACHINE, pos)
	if node != null and node.has_method("configure"):
		node.call("configure", mid)

func _machine_id_from_meta(meta: Dictionary) -> String:
	if meta.is_empty():
		return ""
	for key in ["machine", "machine_id", "machine_type", "type", "id"]:
		if meta.has(key) and meta[key] != null:
			var s := String(meta[key])
			if s != "":
				return s
	return ""

## 机器 ID：优先 S1 格子 meta，缺失时退回 S4 的机器状态查询（若有）。
func _machine_id_at(grid, cell: Vector2i) -> String:
	var meta: Dictionary = _read_meta(grid, _floor, cell)
	var mid: String = _machine_id_from_meta(meta)
	if mid == "":
		var prod = _get_system("S4_production")
		if prod != null and prod.has_method("get_machine_state"):
			var st = prod.get_machine_state(_floor, cell)
			if st is Dictionary:
				mid = String((st as Dictionary).get("machine", ""))
	return mid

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
		var mi := PREFAB_ITEM.instantiate() as MeshInstance3D
		if mi == null:
			break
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
			return base + Vector3(float(dv.x) * off, 0.56, float(dv.y) * off)
	return base + Vector3(0.0, 0.56, 0.0)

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
		# machine_bar 预制体：Bg（底条）+ Fill（填充条），几何体在 .tscn 中定义。
		var root := PREFAB_MACHINE_BAR.instantiate() as Node3D
		if root == null:
			break
		var fill := root.get_node_or_null("Fill") as MeshInstance3D
		if fill == null:
			root.free()
			break
		root.visible = false
		fill.material_override = _state_mat_default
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
		fill.scale = Vector3(bar_w, 1.0, 1.0)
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
		var mi := PREFAB_CUSTOMER.instantiate() as MeshInstance3D
		if mi == null:
			break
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
		var mi := PREFAB_STOCK_BLOCK.instantiate() as MeshInstance3D
		if mi == null:
			break
		mi.material_override = _stock_mat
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
			if mb.pressed:
				_start_pan(mb.position)
				_mark_handled()
			else:
				_stop_pan()
	elif event is InputEventMouseMotion:
		var mm: InputEventMouseMotion = event
		var pan_held: bool = (mm.button_mask & PAN_MOUSE_MASK) != 0
		if _panning:
			if pan_held:
				_pan_motion(mm)
				_mark_handled()
			else:
				# 松开事件被 UI 吞掉时，靠 button_mask 自动结束拖拽平移。
				_stop_pan()
		elif pan_held and _camera != null:
			# 按下事件被 UI 吞掉（在面板上起拖）时，从这次移动开始补上平移基准，不产生跳变。
			_start_pan(mm.position)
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

func _notification(what: int) -> void:
	# 窗口失焦时收不到松开事件：复位平移状态，避免回来拖动时卡住或跳变。
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_WM_WINDOW_FOCUS_OUT:
		_stop_pan()

func _start_pan(pos: Vector2) -> void:
	_panning = true
	_pan_last_pos = pos
	_pan_has_last = true

func _stop_pan() -> void:
	_panning = false
	_pan_has_last = false

## 处理平移中的鼠标移动：
## - 正常情况下 position 增量与 relative 相等，直接用于平移；
## - 两者矛盾时（内嵌窗口转发 / 光标回中 / 事件拼接）：位置增量合理就按位置走，否则整次丢弃；
## - 单步位移超过阈值（光标瞬移）时丢弃该帧，只同步基准位置。
## 起拖瞬间的异常事件不会让视角“闪”出去，下一帧即恢复正常平滑拖动。
func _pan_motion(mm: InputEventMouseMotion) -> void:
	var rel: Vector2 = mm.relative
	var have_last: bool = _pan_has_last
	var pd: Vector2 = (mm.position - _pan_last_pos) if have_last else rel
	_pan_last_pos = mm.position
	_pan_has_last = true
	var max_step: float = _pan_max_step()
	if have_last and pd.distance_to(rel) > PAN_SYNC_EPS:
		rel = pd if pd.length() <= max_step else Vector2.ZERO
	elif rel.length() > max_step:
		rel = Vector2.ZERO
	if rel == Vector2.ZERO:
		return
	_pan_by_pixels(rel)

func _visible_size() -> Vector2:
	var vsize: Vector2 = Vector2(1152.0, 648.0)
	var vp := get_viewport()
	if vp != null:
		var vs: Vector2 = vp.get_visible_rect().size
		if vs.y > 1.0:
			vsize = vs
	return vsize

func _pan_max_step() -> float:
	return maxf(PAN_TELEPORT_MIN_PX, _visible_size().y * PAN_TELEPORT_FRAC)

func _zoom_by(factor: float) -> void:
	if _camera == null:
		return
	# 透视俯视：滚轮缩放 = 升降相机高度（factor < 1 降低相机 = 拉近放大）。
	_cam_height = clampf(_cam_height * factor, CAM_HEIGHT_MIN, CAM_HEIGHT_MAX)
	_apply_camera()

func _pan_by_pixels(rel: Vector2) -> void:
	if _camera == null:
		return
	var vsize: Vector2 = _visible_size()
	var wpp: float = _ground_visible_height() / vsize.y
	var right: Vector3 = _cam_basis.x
	var up_ground: Vector3 = Vector3(_cam_basis.y.x, 0.0, _cam_basis.y.z)
	if up_ground.length_squared() < 1e-6:
		return
	up_ground = up_ground.normalized()
	# 拖拽时让画面内容跟随光标：水平反向，竖直沿屏幕上方对应的地面方向。
	_move_cam_focus((-right * rel.x + up_ground * rel.y) * wpp)

## 键盘持续平移相机：WASD 或方向键（相机高度不变）。
func _process(delta: float) -> void:
	if _camera == null:
		return
	var ix := 0.0
	if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
		ix += 1.0
	if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
		ix -= 1.0
	var iy := 0.0
	if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
		iy += 1.0
	if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
		iy -= 1.0
	if ix == 0.0 and iy == 0.0:
		return
	var right: Vector3 = _cam_basis.x
	var up_ground: Vector3 = Vector3(_cam_basis.y.x, 0.0, _cam_basis.y.z)
	if up_ground.length_squared() < 1e-6:
		return
	up_ground = up_ground.normalized()
	# 约 0.9 秒平移一个可视画面高度。
	var speed: float = _ground_visible_height() * 0.9
	_move_cam_focus((right * ix + up_ground * iy) * speed * delta)

## 平移相机焦点（保持朝向与高度不变），并限制在楼层范围附近。
func _move_cam_focus(delta_focus: Vector3) -> void:
	_cam_focus += delta_focus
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

## 悬停预览用哪个预制体（直接复用正式物体预制体，再用高亮材质覆盖颜色）。
func _hover_prefab_for(kind: int) -> PackedScene:
	match kind:
		Protocol.TILE_BELT:
			return PREFAB_BELT
		Protocol.TILE_VERTICAL_BELT:
			return PREFAB_VERTICAL_BELT
		Protocol.TILE_MACHINE:
			return PREFAB_MACHINE
		Protocol.TILE_SHELF:
			return PREFAB_SHELF
		Protocol.TILE_SOURCE:
			return PREFAB_SOURCE
		Protocol.TILE_SPLITTER:
			return PREFAB_SPLITTER
		Protocol.TILE_MERGER:
			return PREFAB_MERGER
		Protocol.TILE_RECYCLE_SCRAP:
			return PREFAB_RECYCLE_SCRAP
		Protocol.TILE_RECYCLE_CASH:
			return PREFAB_RECYCLE_CASH
		Protocol.TILE_WALKWAY:
			return PREFAB_WALKWAY_PAD
		Protocol.TILE_ENTRANCE:
			return PREFAB_ENTRANCE
		Protocol.TILE_EXIT:
			return PREFAB_EXIT
		Protocol.TILE_ESCALATOR:
			return PREFAB_ESCALATOR
		Protocol.TILE_CHECKOUT:
			return PREFAB_CHECKOUT
		Protocol.TILE_AUTO_CHECKOUT:
			return PREFAB_AUTO_CHECKOUT
	return PREFAB_WALKWAY_PAD

func _build_hover(cell: Vector2i, valid: bool, kind: int, dir: int, sz: Vector2i) -> void:
	if _hover_root == null:
		return
	var w: int = sz.x
	var h: int = sz.y
	var pos: Vector3 = _cell_world(cell.x, cell.y, w, h)
	var has_2d_dir: bool = dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST

	# 拆除工具（kind=-1）：红色半透明覆盖整格（无论 valid 均以红色表达拆除）。
	if kind < 0:
		var dem = PREFAB_HOVER_DEMOLISH.instantiate()
		if dem is Node3D:
			(dem as Node3D).position = pos
		_hover_root.add_child(dem)
		if dem.has_method("apply_hover_materials"):
			dem.call("apply_hover_materials", _hover_mat(false, false), _hover_mat(false, true))
		return

	var packed: PackedScene = _hover_prefab_for(kind)
	if packed == null:
		return
	var node = packed.instantiate()
	if node is Node3D:
		var n3: Node3D = node as Node3D
		var npos: Vector3 = pos
		if kind == Protocol.TILE_SHELF:
			# 1×2 货架：放在两格中点，N/S 方向旋转 90°。
			var second: Vector2i = cell
			if has_2d_dir:
				second = cell + Protocol.DIR_VECTORS[dir]
			npos = (pos + _cell_world(second.x, second.y, w, h)) * 0.5
			if has_2d_dir and (dir == Protocol.DIR_NORTH or dir == Protocol.DIR_SOUTH):
				n3.rotation.y = PI * 0.5
		n3.position = npos
	_hover_root.add_child(node)
	# 先按方向/上下切换预制体部件（箭头朝向等），再用高亮材质统一覆盖颜色。
	if kind == Protocol.TILE_VERTICAL_BELT and node.has_method("configure"):
		node.call("configure", dir)
	elif has_2d_dir and node.has_method("set_arrow_dir"):
		node.call("set_arrow_dir", dir)
	if node.has_method("apply_hover_materials"):
		node.call("apply_hover_materials", _hover_mat(valid, false), _hover_mat(valid, true))
