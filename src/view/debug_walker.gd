extends Node3D
## 调试小人控制器（预制体 src/prefabs/retail/debug_walker.tscn）。
##
## 用途：第三人称可操控角色，在商场楼体里自由行走观察场景（楼梯、电梯、外墙、店铺、传送带等）。
## 碰撞世界在首次进入小人模式时从场景实际网格（MallMap 楼层 + BeltLayer 建筑/预制体）的 AABB 生成：
##   - 楼板用解析平面（按 mall_map 单元布局 + 楼梯开口，避开视觉挖洞但网格仍在的楼板）；
##   - 墙体 / 柱 / 店铺 / 楼梯台阶 / 楼梯井墙 / 电梯井等用网格 AABB 盒，空间哈希加速查询；
##   - 角色为竖直圆柱（半径 BODY_RADIUS、高 BODY_HEIGHT），台阶高度 ≤ STEP_UP 可直接迈上，
##     下台阶/下路沿 ≤ STEP_DOWN 自动贴地；没有支撑或撞到高障碍则挡住（不会掉出楼外）。
## 操作（进入小人模式后由 belt_preview._input 转发输入）：
##   - WASD / 方向键：相对镜头方向行走；Shift：奔跑；
##   - 左键 / 右键 / 中键拖拽：环绕旋转镜头；滚轮：拉近/拉远；
##   - 电梯旁 Q / E：乘电梯下一层 / 上一层（同 XZ 位置平移到目标层，要求目标层有地面）；
##   - G：退出小人模式（回到进入前的机位）。
## 测试接口：setup(controller) / set_active(on) / teleport_to(pos) / teleport_to_cell(cell, floor) /
##   simulate_walk(world_dir, seconds, run) / ride_elevator(delta_floor) / get_feet_position() /
##   get_current_floor() / get_camera() / get_status_text()。

const Protocol = preload("res://src/core/protocol.gd")

const WALK_SPEED := 3.2
const RUN_SPEED := 5.8
## 角色碰撞圆柱（比视觉模型略窄，便于穿过门洞）。
const BODY_RADIUS := 0.17
const SUPPORT_RADIUS := 0.13
const BODY_HEIGHT := 0.82
## 可直接迈上的高度（楼梯单级 0.14、路沿 ≤0.24、商场门坎 0.05 等）与可直接走下的高度。
const STEP_UP := 0.30
const STEP_DOWN := 0.32
const MAX_SUBSTEP := 0.08

## 第三人称镜头。
const CAM_PITCH_MIN := 0.05
const CAM_PITCH_MAX := 1.25
const CAM_DIST_MIN := 1.2
const CAM_DIST_MAX := 10.0
const CAM_DIST_DEFAULT := 2.8
const CAM_ZOOM_STEP := 1.14
const CAM_ORBIT_SENS := 0.005
const CAM_FOCUS_HEIGHT := 0.62
## 镜头相对当前楼层地面的高度限制：避免第三人称镜头穿进上一层楼板/天花板。
const CAM_MIN_ABOVE_FLOOR := 0.25
const CAM_MAX_ABOVE_FLOOR := 1.44

## 初始出生点：1F 南侧主大门内的 NPC 步行街中央走廊（格中心），面朝北（进楼方向）。
const SPAWN_CELL := Vector2i(40, 42)
const SPAWN_YAW := 0.0
const SPAWN_PITCH := 0.24

## 碰撞空间哈希单元边长（米）。
const HASH_CELL := 2.0

var _controller = null
var _info: Dictionary = {}
var _grid = null
var _w: int = 0
var _h: int = 0
var _floors: int = 0
var _story: float = 1.68
var _room_size: int = 8
var _floor_rows: Array = []

var _active: bool = false
var _has_spawned: bool = false
var _feet: Vector3 = Vector3.ZERO
var _model_yaw: float = 0.0
var _target_yaw: float = 0.0
var _walk_phase: float = 0.0
var _moving: bool = false
var _run_anim: bool = false

var _cam: Camera3D = null
var _model: Node3D = null
var _leg_l: Node3D = null
var _leg_r: Node3D = null
var _arm_l: Node3D = null
var _arm_r: Node3D = null
var _cam_yaw: float = SPAWN_YAW
var _cam_pitch: float = SPAWN_PITCH
var _cam_dist: float = CAM_DIST_DEFAULT
var _cam_actual_dist: float = CAM_DIST_DEFAULT
var _cam_ceiling_y: float = CAM_MAX_ABOVE_FLOOR
var _cam_focus: Vector3 = Vector3.ZERO
## 平滑后的视觉脚底高度（楼梯/地砖高度离散跳变时只影响模型和相机，不影响碰撞）。
var _visual_y: float = 0.0
var _orbiting: bool = false

## 碰撞世界：所有实体网格的 AABB 盒 + 空间哈希（只查询角色附近的盒子）。
var _boxes: Array[AABB] = []
var _cell_boxes: Dictionary = {}
var _box_stamp: PackedInt32Array = PackedInt32Array()
var _query_stamp: int = 0
var _collision_built: bool = false
## 小人模式下只显示当前层与相邻上下层（其余楼层隐藏），大幅减少地面视角的绘制调用。
var _floor_nodes: Array = []
var _floor_nodes_collected: bool = false
var _last_vis_floor: int = -99
var _last_vis_all: bool = false

func _ready() -> void:
	_resolve_nodes()
	set_process(true)

## 缓存预制体里的模型/相机节点引用（离树实例化时 _ready 不会自动调用，setup 里也会补调）。
func _resolve_nodes() -> void:
	_cam = get_node_or_null("WalkCamera") as Camera3D
	_model = get_node_or_null("Model") as Node3D
	_leg_l = get_node_or_null("Model/Leg_L") as Node3D
	_leg_r = get_node_or_null("Model/Leg_R") as Node3D
	_arm_l = get_node_or_null("Model/Arm_L") as Node3D
	_arm_r = get_node_or_null("Model/Arm_R") as Node3D
	if _cam != null:
		_cam.current = false

## 由 belt_preview 在实例化后调用：注入控制器，读取地图/网格信息。
func setup(controller) -> void:
	_resolve_nodes()
	_controller = controller
	_info = {}
	if controller != null and controller.has_method("get_walk_info"):
		var raw = controller.call("get_walk_info")
		if raw is Dictionary:
			_info = raw
	_grid = _info.get("grid", null)
	_w = int(_info.get("w", 0))
	_h = int(_info.get("h", 0))
	_floors = int(_info.get("floors", 0))
	_story = float(_info.get("story", 1.68))
	_room_size = maxi(1, int(_info.get("room_size", 8)))
	var rows = _info.get("floor_rows", [])
	_floor_rows = rows if rows is Array else []
	_collision_built = false
	visible = _active
	if _cam != null:
		_cam.current = false
	set_process(true)

func get_camera() -> Camera3D:
	return _cam

func is_active() -> bool:
	return _active

func get_feet_position() -> Vector3:
	return _feet

func get_current_floor() -> int:
	if _floors <= 0:
		return 0
	var f := int(round(_feet.y / _story))
	return clampi(f, 0, _floors - 1)

func get_status_text() -> String:
	return "调试小人：%dF  位置 (%.1f, %.1f)  电梯旁 Q 下楼 / E 上楼  G 退出" % [get_current_floor() + 1, _feet.x, _feet.z]

## 进入/退出小人模式：进入时重建碰撞世界并让角色可见；退出时隐藏角色并关闭相机。
func set_active(active: bool) -> void:
	if active == _active:
		if not active:
			visible = false
			if _cam != null:
				_cam.current = false
		return
	_active = active
	visible = active
	_orbiting = false
	if not active:
		if _cam != null:
			_cam.current = false
		_restore_floor_visibility()
		return
	_build_collision_world()
	if not _has_spawned:
		reset_to_spawn()
	elif not _snap_current():
		reset_to_spawn()
	_update_camera(0.0, true)
	_apply_model_pose()

## 取消当前鼠标拖拽状态（窗口失焦时调用）。
func cancel_input() -> void:
	_orbiting = false

## 回到出生点（1F 主大门内走廊）。
func reset_to_spawn() -> void:
	var sx := float(SPAWN_CELL.x) - float(_w) * 0.5 + 0.5
	var sz := float(SPAWN_CELL.y) - float(_h) * 0.5 + 0.5
	var sup := _support_at(sx, sz, 0.10)
	if is_nan(sup):
		# 出生格被占/无地面时，退而找附近可站立的格。
		var found := false
		for r in range(1, 8):
			for dy in range(-r, r + 1):
				for dx in range(-r, r + 1):
					if absi(dx) != r and absi(dy) != r:
						continue
					var cx := float(SPAWN_CELL.x + dx) - float(_w) * 0.5 + 0.5
					var cz := float(SPAWN_CELL.y + dy) - float(_h) * 0.5 + 0.5
					var s2 := _support_at(cx, cz, 0.10)
					if not is_nan(s2):
						sx = cx
						sz = cz
						sup = s2
						found = true
						break
				if found:
					break
			if found:
				break
	if is_nan(sup):
		sup = 0.0
	_feet = Vector3(sx, sup, sz)
	_has_spawned = true
	_model_yaw = 0.0
	_target_yaw = 0.0
	_cam_yaw = SPAWN_YAW
	_cam_pitch = SPAWN_PITCH
	_cam_dist = CAM_DIST_DEFAULT
	_cam_focus = _feet + Vector3(0.0, CAM_FOCUS_HEIGHT, 0.0)
	_visual_y = _feet.y
	_walk_phase = 0.0
	_moving = false
	_apply_model_pose()
	_update_camera(0.0, true)

## 传送到世界坐标（XZ 吸附到脚下最近可站立面；找不到支撑返回 false）。
func teleport_to(pos: Vector3) -> bool:
	if not _collision_built:
		_build_collision_world()
	var sup := _support_at(pos.x, pos.z, pos.y + 0.05)
	if is_nan(sup):
		return false
	_feet = Vector3(pos.x, sup, pos.z)
	_has_spawned = true
	_cam_focus = _feet + Vector3(0.0, CAM_FOCUS_HEIGHT, 0.0)
	_visual_y = _feet.y
	_update_camera(0.0, true)
	return true

## 传送到指定楼层的格子中心（floor 从 0 开始）。
func teleport_to_cell(cell: Vector2i, floor: int = 0) -> bool:
	var f := clampi(floor, 0, maxi(0, _floors - 1))
	var x := float(cell.x) - float(_w) * 0.5 + 0.5
	var z := float(cell.y) - float(_h) * 0.5 + 0.5
	return teleport_to(Vector3(x, float(f) * _story, z))

## 设置镜头环绕参数（测试/截图用；dist < 0 保持当前距离）。
func set_camera_orbit(yaw_rad: float, pitch_rad: float = NAN, dist: float = -1.0) -> void:
	_cam_yaw = yaw_rad
	if not is_nan(pitch_rad):
		_cam_pitch = clampf(pitch_rad, CAM_PITCH_MIN, CAM_PITCH_MAX)
	if dist > 0.0:
		_cam_dist = clampf(dist, CAM_DIST_MIN, CAM_DIST_MAX)
	_update_camera(0.0, true)

## 模拟沿世界方向行走（测试用）：world_dir 只需给出水平方向。
func simulate_walk(world_dir: Vector3, seconds: float, run: bool = false) -> void:
	if not _active:
		return
	var steps := maxi(1, int(ceil(seconds * 60.0)))
	var dt := seconds / float(steps)
	for _i in steps:
		_step_movement(dt, world_dir, run)
		_update_camera(dt)
		_animate_model(dt)

## 电梯乘坐：delta_floor = +1 上一层 / -1 下一层。要求角色站在某层电梯井附近且目标层同位置有地面。
func ride_elevator(delta_floor: int) -> bool:
	if _grid == null or _floors <= 0:
		return false
	var f := _floor_level_index()
	if f < 0:
		return false
	var target := f + delta_floor
	if target < 0 or target >= _floors:
		return false
	if not _near_elevator(f):
		return false
	var target_base := float(target) * _story
	var sup := _support_at(_feet.x, _feet.z, target_base + 0.12)
	if is_nan(sup):
		return false
	_feet.y = sup
	_cam_focus = _feet + Vector3(0.0, CAM_FOCUS_HEIGHT, 0.0)
	_visual_y = _feet.y
	_update_camera(0.0, true)
	print("[debug_walker] 电梯 %dF -> %dF" % [f + 1, target + 1])
	return true

# ============================================================================
# 输入（由 belt_preview 转发）
# ============================================================================

## 鼠标：左/右/中键拖拽环绕，滚轮缩放。
func handle_input_event(event: InputEvent) -> bool:
	if not _active:
		return false
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			_cam_dist = clampf(_cam_dist / CAM_ZOOM_STEP, CAM_DIST_MIN, CAM_DIST_MAX)
			_update_camera(0.0, true)
			return true
		if mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			_cam_dist = clampf(_cam_dist * CAM_ZOOM_STEP, CAM_DIST_MIN, CAM_DIST_MAX)
			_update_camera(0.0, true)
			return true
		if mb.button_index == MOUSE_BUTTON_LEFT or mb.button_index == MOUSE_BUTTON_RIGHT or mb.button_index == MOUSE_BUTTON_MIDDLE:
			_orbiting = mb.pressed
			return true
	elif event is InputEventMouseMotion and _orbiting:
		var mm: InputEventMouseMotion = event
		_cam_yaw -= mm.relative.x * CAM_ORBIT_SENS
		_cam_pitch = clampf(_cam_pitch + mm.relative.y * CAM_ORBIT_SENS, CAM_PITCH_MIN, CAM_PITCH_MAX)
		_update_camera(0.0, true)
		return true
	return false

## 键盘单次按键：Q/E 乘电梯下一层/上一层。
func handle_key_event(event: InputEventKey) -> bool:
	if not _active or not event.pressed or event.echo:
		return false
	match event.keycode:
		KEY_Q:
			return ride_elevator(-1)
		KEY_E:
			return ride_elevator(1)
	return false

func _process(delta: float) -> void:
	if not _active:
		return
	var ix := 0.0
	var iz := 0.0
	if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
		iz += 1.0
	if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
		iz -= 1.0
	if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
		ix += 1.0
	if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
		ix -= 1.0
	var run := Input.is_key_pressed(KEY_SHIFT)
	var dir := Vector3.ZERO
	if ix != 0.0 or iz != 0.0:
		var fwd := Vector3(-sin(_cam_yaw), 0.0, -cos(_cam_yaw))
		var right := Vector3(cos(_cam_yaw), 0.0, -sin(_cam_yaw))
		dir = fwd * iz + right * ix
	_step_movement(delta, dir, run)
	_update_camera(delta)
	_animate_model(delta)

# ============================================================================
# 移动与支撑面采样
# ============================================================================

func _step_movement(delta: float, world_dir: Vector3, run: bool) -> void:
	if _grid == null or _floors <= 0:
		return
	var dir := Vector3(world_dir.x, 0.0, world_dir.z)
	if dir.length_squared() < 1e-8:
		_moving = false
		return
	dir = dir.normalized()
	_target_yaw = atan2(-dir.x, -dir.z)
	var speed := RUN_SPEED if run else WALK_SPEED
	var total := speed * delta
	var steps := maxi(1, int(ceil(total / MAX_SUBSTEP)))
	var step_len := total / float(steps)
	var moved := false
	for _i in steps:
		var dx := dir.x * step_len
		var dz := dir.z * step_len
		if _try_move_axis(dx, dz):
			moved = true
		else:
			var mx := _try_move_axis(dx, 0.0)
			var mz := _try_move_axis(0.0, dz)
			if mx or mz:
				moved = true
	_moving = moved
	_run_anim = run
	if moved:
		_walk_phase += delta * (13.0 if run else 9.0)

func _try_move_axis(dx: float, dz: float) -> bool:
	if absf(dx) < 1e-9 and absf(dz) < 1e-9:
		return false
	var nx := _feet.x + dx
	var nz := _feet.z + dz
	if _position_blocked(nx, nz, _feet.y):
		return false
	var sup := _support_at(nx, nz, _feet.y)
	if is_nan(sup):
		return false
	_feet.x = nx
	_feet.z = nz
	_feet.y = sup
	return true

func _snap_current() -> bool:
	var sup := _support_at(_feet.x, _feet.z, _feet.y + 0.05)
	if is_nan(sup):
		return false
	_feet.y = sup
	return true

## 角色圆柱在 (x, z, feet_y) 是否撞到不可迈上的障碍（高墙/柱/店铺/楼梯井墙等）。
func _position_blocked(x: float, z: float, feet_y: float) -> bool:
	var y_lo := feet_y + 0.02
	var y_hi := feet_y + BODY_HEIGHT
	for idx in _query_box_indices(x, z, BODY_RADIUS):
		var b: AABB = _boxes[idx]
		# 很薄的水平板（楼梯底座 5cm、步行街地砖等）只当支撑面，不挡身体（否则上层楼梯底座会挡住下层楼梯净空）。
		if b.size.y <= 0.08:
			continue
		# 顶面在可迈高度内的盒子当台阶处理，不挡水平移动。
		if b.end.y <= feet_y + STEP_UP + 0.001:
			continue
		if b.position.y >= y_hi:
			continue
		if b.end.y <= y_lo:
			continue
		if _circle_hits_aabb_xz(x, z, BODY_RADIUS, b):
			return true
	return false

## (x, z) 处、脚底参考高度 ref_y 附近可站立的最高表面高度；没有支撑返回 NAN。
func _support_at(x: float, z: float, ref_y: float) -> float:
	var best := NAN
	var lo := ref_y - STEP_DOWN
	var hi := ref_y + STEP_UP
	# 楼板：解析平面（按楼层单元布局 + 楼梯开口挖洞）。
	for f in _floors:
		var base := float(f) * _story
		if base < lo - 0.001 or base > hi + 0.001:
			continue
		if _is_slab_at(f, x, z):
			if is_nan(best) or base > best:
				best = base
	# 建筑网格 AABB 的顶面（楼梯台阶/平台、路沿、地块铺装等）。
	for idx in _query_box_indices(x, z, SUPPORT_RADIUS):
		var b: AABB = _boxes[idx]
		var top := b.end.y
		if top < lo - 0.001 or top > hi + 0.001:
			continue
		if _circle_hits_aabb_xz(x, z, SUPPORT_RADIUS, b):
			if is_nan(best) or top > best:
				best = top
	# 室外场地（广场 / 人行道 / 马路 / 草地）。
	var out_h := _outdoor_ground_height(x, z)
	if not is_nan(out_h) and out_h >= lo - 0.001 and out_h <= hi + 0.001:
		if is_nan(best) or out_h > best:
			best = out_h
	return best

func _is_slab_at(floor_i: int, x: float, z: float) -> bool:
	if floor_i < 0 or floor_i >= _floor_rows.size():
		return false
	var cell := _cell_from_world(x, z)
	if cell.x < 0 or cell.y < 0 or cell.x >= _w or cell.y >= _h:
		return false
	if _grid != null and _grid.is_stairwell_opening(floor_i, cell):
		return false
	return _in_floor_footprint(floor_i, x, z)

## 该位置是否位于某层地板单元平面（footprint）内（不扣除楼梯开口）。
func _in_floor_footprint(floor_i: int, x: float, z: float) -> bool:
	if floor_i < 0 or floor_i >= _floor_rows.size():
		return false
	var cell := _cell_from_world(x, z)
	if cell.x < 0 or cell.y < 0 or cell.x >= _w or cell.y >= _h:
		return false
	var rows: Array = _floor_rows[floor_i]
	var uy := cell.y / _room_size
	var ux := cell.x / _room_size
	if uy < 0 or uy >= rows.size():
		return false
	var row := String(rows[uy])
	return ux >= 0 and ux < row.length() and row[ux] == "#"

func _cell_from_world(x: float, z: float) -> Vector2i:
	return Vector2i(int(floor(x + float(_w) * 0.5)), int(floor(z + float(_h) * 0.5)))

func _outdoor_ground_height(x: float, z: float) -> float:
	# 通往南侧主大门的人行道（x ±4，z 24..36，顶面 -0.02）。
	if absf(x) <= 4.0 and z >= 24.0 and z <= 36.0:
		return -0.02
	# 环形马路（南北向路面中心 z=±40，东西向路面中心 x=±56，顶面 -0.08）。
	if absf(absf(z) - 40.0) <= 4.0 and absf(x) <= 60.0:
		return -0.08
	if absf(absf(x) - 56.0) <= 4.0 and absf(z) <= 60.0:
		return -0.08
	# 铺装广场（104×72，顶面 -0.06）。
	if absf(x) <= 52.0 and absf(z) <= 36.0:
		return -0.06
	# 草地（150×110，顶面 -0.30）。
	if absf(x) <= 75.0 and absf(z) <= 55.0:
		return -0.30
	return NAN

func _floor_level_index() -> int:
	for f in _floors:
		if absf(_feet.y - float(f) * _story) <= 0.25:
			return f
	return -1

func _near_elevator(floor_i: int) -> bool:
	var cell := _cell_from_world(_feet.x, _feet.z)
	var seen: Dictionary = {}
	for dy in range(-3, 4):
		for dx in range(-3, 4):
			var c := cell + Vector2i(dx, dy)
			if _grid.get_kind(floor_i, c) != Protocol.TILE_ELEVATOR:
				continue
			var a: Vector2i = _grid.get_anchor(floor_i, c)
			if seen.has(a):
				continue
			seen[a] = true
			var cells = _grid.get_cells(floor_i, c)
			if not (cells is Array):
				continue
			for ec in cells:
				var cv: Vector2i = ec
				var cx := float(cv.x) - float(_w) * 0.5 + 0.5
				var cz := float(cv.y) - float(_h) * 0.5 + 0.5
				var dxw := maxf(0.0, absf(_feet.x - cx) - 0.5)
				var dzw := maxf(0.0, absf(_feet.z - cz) - 0.5)
				if dxw * dxw + dzw * dzw <= 0.9 * 0.9:
					return true
	return false

# ============================================================================
# 小人模式楼层可见性：只保留当前层与上下相邻层
# ============================================================================

func _collect_floor_nodes() -> void:
	_floor_nodes.clear()
	_floor_nodes_collected = true
	if _controller == null or not (_controller is Node):
		return
	var root: Node = _controller
	var belt_root = null
	if _controller.has_method("get_belt_root"):
		belt_root = _controller.call("get_belt_root")
	if belt_root != null and is_instance_valid(belt_root):
		for c in (belt_root as Node).get_children():
			if c is Node3D and String(c.name).begins_with("Floor_"):
				var fi := String(c.name).substr(6).to_int() - 1
				if fi >= 0:
					_floor_nodes.append([fi, c])
	var mall = root.get_node_or_null("MallMap")
	if mall != null:
		var floors = mall.get_node_or_null("Map/Floors")
		if floors != null:
			for c in floors.get_children():
				if c is Node3D and String(c.name).begins_with("Floor_"):
					var fi2 := String(c.name).substr(6).to_int() - 1
					if fi2 >= 0:
						_floor_nodes.append([fi2, c])

func _update_floor_visibility() -> void:
	if not _active:
		return
	if not _floor_nodes_collected:
		_collect_floor_nodes()
	var cur := get_current_floor()
	# 室外 / 露台（头顶没有上一层楼板）时显示整栋楼，方便从外面/露台观察建筑外观；
	# 室内（当前格与上一层都有楼板覆盖）只显示当前层与上下相邻层，地面视角帧率更稳。
	var show_all := false
	if not _in_floor_footprint(cur, _feet.x, _feet.z):
		show_all = true
	elif cur + 1 < _floors and not _in_floor_footprint(cur + 1, _feet.x, _feet.z):
		show_all = true
	if cur == _last_vis_floor and show_all == _last_vis_all:
		return
	_last_vis_floor = cur
	_last_vis_all = show_all
	for entry in _floor_nodes:
		var fi: int = int(entry[0])
		var n: Node3D = entry[1]
		if is_instance_valid(n):
			n.visible = show_all or absi(fi - cur) <= 1

func _restore_floor_visibility() -> void:
	_last_vis_floor = -99
	_last_vis_all = false
	if not _floor_nodes_collected:
		return
	for entry in _floor_nodes:
		var n: Node3D = entry[1]
		if is_instance_valid(n):
			n.visible = true

# ============================================================================
# 碰撞世界：扫描场景网格 AABB + 空间哈希
# ============================================================================

func _build_collision_world() -> void:
	_boxes.clear()
	_cell_boxes.clear()
	_query_stamp = 0
	_collision_built = false
	if _controller == null or not (_controller is Node):
		return
	var root: Node = _controller
	var mall = root.get_node_or_null("MallMap")
	if mall != null:
		var floors = mall.get_node_or_null("Map/Floors")
		if floors != null:
			_collect_boxes(floors, _transform_rel(floors, root), true)
	var belt_root = null
	if _controller.has_method("get_belt_root"):
		belt_root = _controller.call("get_belt_root")
	if belt_root != null and is_instance_valid(belt_root):
		_collect_boxes(belt_root, _transform_rel(belt_root, root), false)
	# 建立空间哈希。
	_box_stamp.resize(_boxes.size())
	for i in _boxes.size():
		var b: AABB = _boxes[i]
		var x0 := int(floor(b.position.x / HASH_CELL))
		var x1 := int(floor(b.end.x / HASH_CELL))
		var z0 := int(floor(b.position.z / HASH_CELL))
		var z1 := int(floor(b.end.z / HASH_CELL))
		for cx in range(x0, x1 + 1):
			for cz in range(z0, z1 + 1):
				var key := Vector2i(cx, cz)
				if not _cell_boxes.has(key):
					_cell_boxes[key] = []
				(_cell_boxes[key] as Array).append(i)
	_collision_built = true

## 节点相对 root 的变换（不依赖节点在场景树里，离树测试同样可用）。
func _transform_rel(node: Node, root: Node) -> Transform3D:
	var t := Transform3D.IDENTITY
	var n: Node = node
	while n != null and n != root:
		if n is Node3D:
			t = (n as Node3D).transform * t
		n = n.get_parent()
	return t

func _collect_boxes(node: Node, xf: Transform3D, mall_mode: bool) -> void:
	var nm := String(node.name)
	if mall_mode:
		# 楼板/屋顶用解析平面，不生成盒子；室外场地单独解析。
		if nm == "Terrain" or nm == "Roof":
			return
	if node is MeshInstance3D:
		var mi: MeshInstance3D = node
		if mall_mode:
			var p := node.get_parent()
			# 房间单元的 8×8 楼板：跳过（用解析楼板 + 楼梯开口）。
			if String(mi.name) == "Floor" and p != null and String(p.name).begins_with("Room_"):
				return
			# 大门玻璃/竖框/横档按可通行处理（调试小人可穿过大门）。
			if String(mi.name) == "Glass" or String(mi.name) == "Transom" or String(mi.name).begins_with("Mullion"):
				return
		if mi.mesh != null:
			var la: AABB = mi.mesh.get_aabb()
			if la.size.x > 0.001 and la.size.y > 0.001 and la.size.z > 0.001:
				var b := _xform_aabb(xf, la)
				if b.size.x > 0.001 and b.size.y > 0.001 and b.size.z > 0.001:
					_boxes.append(b)
	for c in node.get_children():
		var cxf := xf
		if c is Node3D:
			cxf = xf * (c as Node3D).transform
		_collect_boxes(c, cxf, mall_mode)

func _xform_aabb(xf: Transform3D, aabb: AABB) -> AABB:
	var mn := Vector3(INF, INF, INF)
	var mx := Vector3(-INF, -INF, -INF)
	for i in 8:
		var corner := aabb.position + Vector3(
			aabb.size.x if (i & 1) != 0 else 0.0,
			aabb.size.y if (i & 2) != 0 else 0.0,
			aabb.size.z if (i & 4) != 0 else 0.0
		)
		var p := xf * corner
		mn = Vector3(minf(mn.x, p.x), minf(mn.y, p.y), minf(mn.z, p.z))
		mx = Vector3(maxf(mx.x, p.x), maxf(mx.y, p.y), maxf(mx.z, p.z))
	return AABB(mn, mx - mn)

func _query_box_indices(x: float, z: float, radius: float) -> Array:
	var out: Array = []
	if _boxes.is_empty():
		return out
	_query_stamp += 1
	var qid := _query_stamp
	var x0 := int(floor((x - radius) / HASH_CELL))
	var x1 := int(floor((x + radius) / HASH_CELL))
	var z0 := int(floor((z - radius) / HASH_CELL))
	var z1 := int(floor((z + radius) / HASH_CELL))
	for cx in range(x0, x1 + 1):
		for cz in range(z0, z1 + 1):
			var arr = _cell_boxes.get(Vector2i(cx, cz), null)
			if arr == null:
				continue
			for idx in arr:
				if _box_stamp[idx] == qid:
					continue
				_box_stamp[idx] = qid
				out.append(idx)
	return out

func _query_box_indices_rect(minx: float, maxx: float, minz: float, maxz: float) -> Array:
	var out: Array = []
	if _boxes.is_empty():
		return out
	_query_stamp += 1
	var qid := _query_stamp
	var x0 := int(floor(minx / HASH_CELL))
	var x1 := int(floor(maxx / HASH_CELL))
	var z0 := int(floor(minz / HASH_CELL))
	var z1 := int(floor(maxz / HASH_CELL))
	for cx in range(x0, x1 + 1):
		for cz in range(z0, z1 + 1):
			var arr = _cell_boxes.get(Vector2i(cx, cz), null)
			if arr == null:
				continue
			for idx in arr:
				if _box_stamp[idx] == qid:
					continue
				_box_stamp[idx] = qid
				out.append(idx)
	return out

func _circle_hits_aabb_xz(x: float, z: float, radius: float, b: AABB) -> bool:
	var cx := clampf(x, b.position.x, b.end.x)
	var cz := clampf(z, b.position.z, b.end.z)
	var dx := x - cx
	var dz := z - cz
	return dx * dx + dz * dz <= radius * radius

func _point_blocked(p: Vector3, margin: float) -> bool:
	for idx in _query_box_indices(p.x, p.z, margin):
		var b: AABB = _boxes[idx]
		if p.x < b.position.x - margin or p.x > b.end.x + margin:
			continue
		if p.z < b.position.z - margin or p.z > b.end.z + margin:
			continue
		if p.y < b.position.y - margin or p.y > b.end.y + margin:
			continue
		return true
	return false

# ============================================================================
# 镜头与角色动画
# ============================================================================

func _update_camera(delta: float, snap: bool = false) -> void:
	if _cam == null:
		_visual_y = _feet.y
		position = _feet
		return
	# 视觉高度平滑：迈上/迈下楼梯台阶或地砖边缘时脚底高度会离散跳变，模型和相机跟随平滑后的高度，避免一抖一抖。
	if snap or delta <= 0.0:
		_visual_y = _feet.y
	else:
		_visual_y = lerpf(_visual_y, _feet.y, 1.0 - exp(-20.0 * delta))
	# 根节点跟随脚底位置（只平移不旋转，模型朝向由 Model.rotation.y 负责；相机 top_level 不受影响）。
	position = Vector3(_feet.x, _visual_y, _feet.z)
	_update_floor_visibility()
	var target := Vector3(_feet.x, _visual_y, _feet.z) + Vector3(0.0, CAM_FOCUS_HEIGHT, 0.0)
	if snap or delta <= 0.0:
		_cam_focus = target
	else:
		var k := 1.0 - exp(-14.0 * delta)
		_cam_focus = _cam_focus.lerp(target, k)
	var cp := cos(_cam_pitch)
	var fwd := Vector3(-sin(_cam_yaw) * cp, -sin(_cam_pitch), -cos(_cam_yaw) * cp).normalized()
	var back := -fwd
	var dist_limit := _clamp_camera_distance(_cam_focus, back, _cam_dist)
	# 镜头遮挡距离平滑：被遮挡时较快收近（避免穿墙），离开遮挡后缓慢拉回（避免突然弹开造成一顿一顿）。
	if snap or delta <= 0.0:
		_cam_actual_dist = dist_limit
	elif _cam_actual_dist > dist_limit:
		# 收近限速（约 7 m/s）：即使一整面墙突然挡在镜头前也平滑滑近，不会单帧猛跳。
		_cam_actual_dist = maxf(dist_limit, _cam_actual_dist - 7.0 * delta)
	else:
		# 离开遮挡后缓慢拉回（约 3.5 m/s）。
		_cam_actual_dist = minf(dist_limit, _cam_actual_dist + 3.5 * delta)
	_cam_actual_dist = clampf(_cam_actual_dist, 0.55, _cam_dist)
	var cam_pos := _cam_focus + back * _cam_actual_dist
	# 室内层高只有 1.68m（楼板底 1.56）：把镜头压在当前空间的地面与天花板之间，避免穿到上一层楼板上面；
	# 天花板限制同样平滑过渡（上下楼跨过楼层分界时不会突然跳高/跳低）。
	var space_base := float(int(floor((_feet.y + 0.20) / maxf(_story, 0.01)))) * _story
	var target_ceiling := space_base + CAM_MAX_ABOVE_FLOOR
	if snap or delta <= 0.0:
		_cam_ceiling_y = target_ceiling
	else:
		_cam_ceiling_y = lerpf(_cam_ceiling_y, target_ceiling, 1.0 - exp(-6.0 * delta))
	var min_y := _visual_y + CAM_MIN_ABOVE_FLOOR
	cam_pos.y = clampf(cam_pos.y, min_y, maxf(min_y, _cam_ceiling_y))
	var look_dir := _cam_focus - cam_pos
	if look_dir.length_squared() < 1e-8:
		look_dir = fwd
	look_dir = look_dir.normalized()
	_cam.transform = Transform3D(Basis.looking_at(look_dir, Vector3.UP), cam_pos)

## 镜头遮挡：从注视点沿 -back 方向对附近的 AABB 做射线求交，返回不穿墙的最大距离。
## 细小障碍（柱子/门柱/电梯角柱：水平两向都 < 0.8m）不挡镜头，避免走过柱列时镜头反复抽近抽远。
func _clamp_camera_distance(focus: Vector3, back: Vector3, desired: float) -> float:
	if not _collision_built or _boxes.is_empty():
		return desired
	var end := focus + back * desired
	var best := desired
	var idxs := _query_box_indices_rect(
		minf(focus.x, end.x) - 0.12, maxf(focus.x, end.x) + 0.12,
		minf(focus.z, end.z) - 0.12, maxf(focus.z, end.z) + 0.12
	)
	for idx in idxs:
		var b: AABB = _boxes[idx]
		# 薄水平板（楼梯底座、地砖）与细小柱状障碍不参与镜头遮挡。
		if b.size.y <= 0.08:
			continue
		if b.size.x < 0.8 and b.size.z < 0.8:
			continue
		var t := _ray_aabb(focus, back, b.grow(0.10), 0.30, desired)
		if t >= 0.0 and t < best:
			best = t
	return maxf(0.55, best - 0.06)

func _ray_aabb(origin: Vector3, dir: Vector3, b: AABB, tmin: float, tmax: float) -> float:
	var t0 := tmin
	var t1 := tmax
	for axis in 3:
		var o: float = origin[axis]
		var d: float = dir[axis]
		var mn: float = b.position[axis]
		var mx: float = b.end[axis]
		if absf(d) < 1e-6:
			if o < mn or o > mx:
				return -1.0
		else:
			var inv := 1.0 / d
			var ta := (mn - o) * inv
			var tb := (mx - o) * inv
			if ta > tb:
				var tmp := ta
				ta = tb
				tb = tmp
			t0 = maxf(t0, ta)
			t1 = minf(t1, tb)
			if t0 > t1:
				return -1.0
	return t0

func _apply_model_pose() -> void:
	if _model != null:
		_model.rotation.y = _model_yaw

func _animate_model(delta: float) -> void:
	if _model == null:
		return
	_model.rotation.y = lerp_angle(_model.rotation.y, _target_yaw, clampf(delta * 12.0, 0.0, 1.0))
	var swing := 0.0
	if _moving:
		swing = sin(_walk_phase) * (0.68 if _run_anim else 0.52)
	else:
		_walk_phase = 0.0
	var k := clampf(delta * 16.0, 0.0, 1.0)
	if _leg_l != null:
		_leg_l.rotation.x = lerp(_leg_l.rotation.x, swing, k)
	if _leg_r != null:
		_leg_r.rotation.x = lerp(_leg_r.rotation.x, -swing, k)
	if _arm_l != null:
		_arm_l.rotation.x = lerp(_arm_l.rotation.x, -swing * 0.8, k)
	if _arm_r != null:
		_arm_r.rotation.x = lerp(_arm_r.rotation.x, swing * 0.8, k)
	if _moving:
		_model.position.y = absf(sin(_walk_phase)) * 0.022
	else:
		_model.position.y = lerp(_model.position.y, 0.0, k)
