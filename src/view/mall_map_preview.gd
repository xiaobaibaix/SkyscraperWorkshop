extends Node3D
## 商场楼体预览场景脚本（场景由 tools/gen_map_preview.gd 生成：src/scenes/mall_map_preview.tscn）。
##
## 用途：设计评审，两种机位：
##   - overview（默认）：透视鸟瞰，从南偏东上方看整栋 10 层堆叠的楼；右键/中键拖拽 = 环绕（环绕中心 = 商场建筑中心
##     overview_pivot），左键拖拽/WASD = 平移，滚轮缩放 = 沿视线推拉（可拉得很近）；
##   - floor：透视正俯视楼层视图。相机放在目标层楼面上方 _floor_cam_above 处（透视投影，滚轮缩放 = 升降高度），
##     用动态近裁剪面（near）切在目标层柱/墙顶略下一点（= 上一层楼板底面之下），把上面楼层裁掉；
##     far 放得很远（near + FAR_EXTEND），高层俯视时能透过透视看到下面楼层的外墙，有建筑高度感。
##   - free（调试自由视角）：独立透视相机，可任意飞/看（用于检查楼梯与上一层楼面、洞口等跨层衔接）。
##   - walk（第一人称调试）：由 DebugWalker 提供的第一人称眼睛高度相机，在楼内自由行走观察场景（G 进入/退出）。
## 操作：F 切换 鸟瞰/楼层俯视；Q/PageUp、E/PageDown 切换楼层（楼层俯视下生效）；V 切换 调试自由视角；
##       鸟瞰：右键/中键拖拽环绕（绕商场建筑中心）、左键拖拽 / WASD / 方向键平移、滚轮缩放（沿视线推拉，可拉得很近）；
##       楼层俯视：左/右/中键拖拽 / WASD / 方向键平移、滚轮缩放（= 升降相机高度，可拉得很近）；
##       自由视角：WASD 沿视线前后/左右移动、Q/E 降/升、Shift 加速、右键拖拽转向、滚轮调速、V 返回。
## 命令行：`-- --shot=<path>` 渲染若干帧后保存 PNG 并退出；
##         可加 `--view=floor --floor=N`（N 从 1 开始）直接截某一层的俯视图；
##         楼层俯视可加 `--above=<高度>` 指定相机在楼面上方的高度（拉近看细节）。

const ZOOM_IN := 0.88
const ZOOM_OUT := 1.14
const SHOT_FRAMES := 12
## 允许把相机平移到楼体轮廓之外（俯视时从外侧斜看能看到下层外墙立面）。
const PAN_LIMIT_X := 90.0
const PAN_LIMIT_Z := 75.0
## 鸟瞰环绕灵敏度（弧度 / 像素）与俯仰角范围（仰角太低会贴地，太高接近正俯视）。
const OVERVIEW_ORBIT_SENS := 0.006
const OVERVIEW_PITCH_MIN := 0.08
const OVERVIEW_PITCH_MAX := 1.50

## 与预制体一致：承重柱 / 墙高度。
const COLUMN_HEIGHT := 1.56
## 裁剪面贴在本层柱/墙顶略上一点：柱/墙顶盖顶面正好在 1.56（柱高 = 墙高），near 必须 >= 1.56 才不会把顶盖切掉；
## 上一层楼板占 1.56..1.68：底面朝下（俯视时为背面被剔除），顶面在 1.68 被 near 裁掉，所以略高于 1.56 不会挡住俯视。
const CLIP_EPS := 0.01
## 远裁剪面放得很远：保留下面楼层的外墙（透视可见的立面），体现高度感。
const FAR_EXTEND := 300.0
## 楼层俯视相机高度（相对目标层楼面）的缩放范围：滚轮缩放 = 升降相机高度（透视），可拉得很近。
const FLOOR_ABOVE_MIN := 3.0
const FLOOR_ABOVE_MAX := 160.0
## 鸟瞰相机沿视线到注视点的距离范围（滚轮缩放 = 沿视线推拉）；实际可拉近到刚贴着楼体包围盒外沿
## （_overview_min_radius 动态计算），避免相机钻进楼里。
const OVERVIEW_RADIUS_MIN := 6.0
const OVERVIEW_RADIUS_MAX := 500.0
const ROOF_THICKNESS := 0.12
## 调试自由视角：飞行速度、转向灵敏度、俯仰限制。
const FREE_SPEED_BASE := 14.0
const FREE_SPEED_MIN := 0.25
const FREE_SPEED_MAX := 6.0
const FREE_SPEED_STEP := 1.18
const FREE_LOOK_SENS := 0.0045
const FREE_PITCH_LIMIT := 1.45
const FREE_NEAR := 0.05
const FREE_FAR := 800.0

var _overview_cam: Camera3D = null
var _overview_pivot: Vector3 = Vector3.ZERO
var _overview_dir: Vector3 = Vector3.BACK
var _overview_radius: float = 100.0
## 鸟瞰环绕参数：绕 building 中心的方位角（绕 Y）与仰角；初始值取自场景里摆好的机位。
var _overview_yaw: float = 0.0
var _overview_pitch: float = 0.5
var _orbiting: bool = false
var _floor_cam: Camera3D = null
var _camera: Camera3D = null
var _floors_root: Node = null
var _view_mode := "overview"
var _floor_index := 0
## 楼层俯视相机在目标层楼面上方的高度（初始值取自场景里摆好的 FloorCamera）。
var _floor_cam_above: float = 60.0
var _cam_origin: Vector3 = Vector3.ZERO
var _pan_offset: Vector3 = Vector3.ZERO
var _panning: bool = false
var _last_pos: Vector2 = Vector2.ZERO
var _frame: int = 0
var _shot_path: String = ""
var _shot_done: bool = false
var _init_view := ""
var _init_floor := 0
var _init_pan := Vector2.ZERO
var _init_yaw_deg := NAN
var _init_pitch_deg := NAN
var _init_radius := NAN
var _init_above := NAN
## 第一人称调试相机（由 belt_preview 的 DebugWalker 提供并设置，walk 模式下 current）。
var _walk_cam: Camera3D = null
## 调试自由视角状态。
var _free_cam: Camera3D = null
var _free_pos: Vector3 = Vector3.ZERO
var _free_yaw: float = 0.0
var _free_pitch: float = 0.0
var _free_speed_mul: float = 1.0
var _free_looking: bool = false
var _free_ready_pose: bool = false
var _free_return_mode: String = "floor"
var _init_free_cam: Vector3 = Vector3.INF
var _init_free_look: Vector3 = Vector3.INF

func _ready() -> void:
	_overview_cam = get_node_or_null("OverviewCamera") as Camera3D
	if _overview_cam == null:
		_overview_cam = get_node_or_null("OrthoCamera") as Camera3D
	_floor_cam = get_node_or_null("FloorCamera") as Camera3D
	_floors_root = get_node_or_null("Map/Floors")
	# 调试自由视角相机：独立于场景里摆好的两台机位，进入自由视角时才 current。
	_free_cam = Camera3D.new()
	_free_cam.name = "FreeCamera"
	_free_cam.fov = 60.0
	_free_cam.near = FREE_NEAR
	_free_cam.far = FREE_FAR
	_free_cam.current = false
	add_child(_free_cam)
	if _overview_cam != null:
		_overview_pivot = get_meta("overview_pivot", Vector3.ZERO)
		_overview_dir = _overview_cam.transform.basis.z.normalized()
		_overview_radius = maxf(1.0, (_overview_cam.position - _overview_pivot).dot(_overview_dir))
		_overview_pitch = asin(clampf(_overview_dir.y, -1.0, 1.0))
		_overview_yaw = atan2(_overview_dir.x, _overview_dir.z)
	if _floor_cam != null:
		_floor_cam_above = _floor_cam.position.y - _floor_base_y(0)
	_parse_args()
	var max_index := _max_floor_index()
	set_floor_index(clampi(_init_floor, 0, max_index))
	var init_mode := "overview"
	if _init_view == "floor":
		init_mode = "floor"
	elif _init_view == "free":
		init_mode = "free"
	set_view_mode(init_mode)
	if not is_nan(_init_yaw_deg):
		_overview_yaw = deg_to_rad(_init_yaw_deg)
	if not is_nan(_init_pitch_deg):
		_overview_pitch = clampf(deg_to_rad(_init_pitch_deg), OVERVIEW_PITCH_MIN, OVERVIEW_PITCH_MAX)
	if not is_nan(_init_radius):
		_overview_radius = clampf(_init_radius, OVERVIEW_RADIUS_MIN, OVERVIEW_RADIUS_MAX)
	if not is_nan(_init_above):
		_floor_cam_above = clampf(_init_above, FLOOR_ABOVE_MIN, FLOOR_ABOVE_MAX)
		_apply_floor_view()
	if not is_nan(_init_yaw_deg) or not is_nan(_init_pitch_deg) or not is_nan(_init_radius):
		if _view_mode == "overview":
			_apply_overview_orbit()
	if _init_pan != Vector2.ZERO:
		_translate_ground(Vector3(_init_pan.x, 0.0, _init_pan.y))
	if _init_free_cam != Vector3.INF:
		var look_target: Vector3 = _init_free_look
		if look_target == Vector3.INF:
			look_target = Vector3(0.0, _floor_base_y(_floor_index), 0.0)
		set_free_camera_pose(_init_free_cam, look_target)
	print("[mall_map_preview] F=鸟瞰/楼层俯视  V=调试自由视角  Q/E=切层  鸟瞰:RMB/MMB=环绕 LMB/WASD=平移  俯视:LMB/RMB/MMB/WASD=平移  自由:WASD/QE/Shift/RMB/滚轮  滚轮=缩放  (floor=%d/%d view=%s)" % [_floor_index + 1, max_index + 1, _view_mode])

func _max_floor_index() -> int:
	if _floors_root == null:
		return 0
	return maxi(0, _floors_root.get_child_count() - 1)

func _floor_base_y(index: int) -> float:
	if _floors_root != null:
		var n := _floors_root.get_node_or_null("Floor_%d" % (index + 1)) as Node3D
		if n != null:
			return n.position.y
	return float(index) * 1.68

func get_view_mode() -> String:
	return _view_mode

func get_floor_index() -> int:
	return _floor_index

## 设置/读取第一人称调试相机（walk 模式使用；由 belt_preview 注入）。
func set_walk_camera(cam: Camera3D) -> void:
	_walk_cam = cam

func get_walk_camera() -> Camera3D:
	return _walk_cam

## 切换机位： "overview" 鸟瞰整栋楼 / "floor" 正俯视单层（近裁剪面切出目标层） / "free" 调试自由视角 / "walk" 第一人称调试。
func set_view_mode(mode: String) -> void:
	if _overview_cam == null or _floor_cam == null:
		return
	var want := "overview"
	if mode == "floor":
		want = "floor"
	elif mode == "free":
		want = "free"
	elif mode == "walk":
		want = "walk" if _walk_cam != null else "floor"
	if want == "free" and _view_mode != "free":
		_free_return_mode = _view_mode
	_view_mode = want
	_panning = false
	_orbiting = false
	_free_looking = false
	_pan_offset = Vector3.ZERO
	if want == "floor":
		_camera = _floor_cam
		_cam_origin = Vector3(0.0, _floor_base_y(_floor_index) + _floor_cam_above, 0.0)
		_apply_floor_view()
		_overview_cam.current = false
		_free_cam.current = false
		if _walk_cam != null:
			_walk_cam.current = false
		_floor_cam.current = true
	elif want == "free":
		_camera = _free_cam
		_enter_free_camera()
		_overview_cam.current = false
		_floor_cam.current = false
		if _walk_cam != null:
			_walk_cam.current = false
		_free_cam.current = true
	elif want == "walk":
		_camera = _walk_cam
		_overview_cam.current = false
		_floor_cam.current = false
		_free_cam.current = false
		_walk_cam.current = true
	else:
		_camera = _overview_cam
		_apply_overview_orbit()
		_floor_cam.current = false
		_free_cam.current = false
		if _walk_cam != null:
			_walk_cam.current = false
		_overview_cam.current = true

## 调试自由视角：独立透视相机，可飞/转向检查跨层衔接（楼梯、洞口、楼层立面）。
func toggle_free_camera() -> void:
	if _view_mode == "walk":
		return
	if _view_mode == "free":
		set_view_mode(_free_return_mode if _free_return_mode != "free" else "floor")
	else:
		set_view_mode("free")

func is_free_camera() -> bool:
	return _view_mode == "free"

func get_free_camera() -> Camera3D:
	return _free_cam

func get_free_speed_mul() -> float:
	return _free_speed_mul

## 自由视角初始机位：看向当前楼层中心，从南偏东上方斜俯视。
func _enter_free_camera() -> void:
	if _free_cam == null:
		return
	if not _free_ready_pose:
		var base_y := _floor_base_y(_floor_index)
		var center := Vector3(0.0, base_y, 0.0)
		set_free_camera_pose(center + Vector3(20.0, 13.0, 24.0), center)
	_apply_free_cam()

## 设置自由视角相机位置与注视点（yaw/pitch 由方向反推）。
func set_free_camera_pose(pos: Vector3, look_at: Vector3) -> void:
	_free_pos = pos
	var dir := look_at - pos
	if dir.length_squared() < 1e-8:
		dir = Vector3(0.0, 0.0, -1.0)
	dir = dir.normalized()
	_free_yaw = atan2(-dir.x, -dir.z)
	_free_pitch = asin(clampf(dir.y, -1.0, 1.0))
	_free_ready_pose = true
	_apply_free_cam()

func get_free_camera_pose() -> Dictionary:
	return {"position": _free_pos, "yaw": _free_yaw, "pitch": _free_pitch, "speed_mul": _free_speed_mul}

func _apply_free_cam() -> void:
	if _free_cam == null:
		return
	_free_cam.position = _free_pos
	_free_cam.rotation = Vector3(_free_pitch, _free_yaw, 0.0)

## 切换要观察的楼层（0 开始）。楼层俯视下：相机随目标层升高/降低，并同步更新近裁剪面，
## 使近裁剪面始终停在目标层屋顶（本层柱/墙顶略下 = 上一层楼板底面之下）。
func set_floor_index(index: int) -> void:
	_floor_index = clampi(index, 0, _max_floor_index())
	_apply_floor_view()

## 楼层俯视相机的动态视锥：相机高度 = 目标层楼面 base + _floor_cam_above（升层/缩放时升降）；
## near = 相机高度 - 裁剪面高度，裁剪面高度 = base + COLUMN_HEIGHT + CLIP_EPS（始终钉在目标层柱/墙顶略上，
## 让柱/墙顶盖完整露出，同时把上面楼层裁掉）；far = near + FAR_EXTEND（很远），下面楼层的外墙不裁，
## 透视下斜着看到的立面仍可见，营造高度感。
func _apply_floor_view() -> void:
	if _floor_cam == null:
		return
	var base_y := _floor_base_y(_floor_index)
	var cut_y := base_y + COLUMN_HEIGHT + CLIP_EPS
	var cam_y := base_y + _floor_cam_above
	_floor_cam.near = maxf(0.01, cam_y - cut_y)
	_floor_cam.far = _floor_cam.near + FAR_EXTEND
	if _view_mode == "floor" and _camera == _floor_cam:
		_cam_origin.y = cam_y
		_floor_cam.position = _cam_origin + _pan_offset
	else:
		_floor_cam.position.y = cam_y

func _process(delta: float) -> void:
	_keyboard_move(delta)
	_frame += 1
	if _shot_path != "" and not _shot_done and _frame >= SHOT_FRAMES:
		_take_shot()

## 键盘持续移动相机：WASD 或方向键（相机朝向不变；透视楼层视图下高度不变，仅水平移动）。
func _keyboard_move(delta: float) -> void:
	if _camera == null:
		return
	if _view_mode == "walk":
		return
	if _view_mode == "free":
		_free_keyboard_move(delta)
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
	var basis := _camera.transform.basis
	var right := Vector3(basis.x.x, 0.0, basis.x.z)
	if right.length_squared() < 1e-6:
		return
	right = right.normalized()
	var up_ground := Vector3(basis.y.x, 0.0, basis.y.z)
	var up_len := up_ground.length()
	if up_len < 1e-4:
		return
	up_ground /= up_len
	var wpp: float = _world_per_pixel()
	var speed: float = wpp * 480.0 * delta
	_translate_ground((right * ix + up_ground * (iy / maxf(up_len, 0.2))) * speed)

## 自由视角键盘移动：WASD 沿视线前后/左右，Q/E（或 Ctrl/Space）降/升，Shift 加速。
func _free_keyboard_move(delta: float) -> void:
	var ix := 0.0
	if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
		ix += 1.0
	if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
		ix -= 1.0
	var iz := 0.0
	if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
		iz += 1.0
	if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
		iz -= 1.0
	var iy := 0.0
	if Input.is_key_pressed(KEY_E):
		iy += 1.0
	if Input.is_key_pressed(KEY_Q) or Input.is_key_pressed(KEY_CTRL):
		iy -= 1.0
	if ix == 0.0 and iz == 0.0 and iy == 0.0:
		return
	var basis := _camera.transform.basis
	var move := (-basis.z) * iz + basis.x * ix + Vector3.UP * iy
	if move.length_squared() < 1e-8:
		return
	var speed := FREE_SPEED_BASE * _free_speed_mul
	if Input.is_key_pressed(KEY_SHIFT):
		speed *= 3.0
	_free_pos += move.normalized() * speed * delta
	_free_pos.x = clampf(_free_pos.x, -PAN_LIMIT_X - 30.0, PAN_LIMIT_X + 30.0)
	_free_pos.z = clampf(_free_pos.z, -PAN_LIMIT_Z - 30.0, PAN_LIMIT_Z + 30.0)
	_free_pos.y = clampf(_free_pos.y, 0.2, 160.0)
	_apply_free_cam()

func _unhandled_input(event: InputEvent) -> void:
	if _camera == null:
		return
	if _view_mode == "walk":
		return
	if _view_mode == "free":
		_free_unhandled_input(event)
		return
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			_zoom_by(ZOOM_IN)
			_mark_handled()
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_zoom_by(ZOOM_OUT)
			_mark_handled()
		elif mb.button_index == MOUSE_BUTTON_LEFT or mb.button_index == MOUSE_BUTTON_MIDDLE or mb.button_index == MOUSE_BUTTON_RIGHT:
			if mb.pressed:
				# 鸟瞰：右键/中键拖拽 = 环绕商场建筑；左键拖拽（或楼层俯视下任意键）= 平移
				if _view_mode == "overview" and mb.button_index != MOUSE_BUTTON_LEFT:
					_orbiting = true
				else:
					_panning = true
				_last_pos = mb.position
			else:
				_panning = false
				_orbiting = false
			_mark_handled()
	elif event is InputEventMouseMotion and (_panning or _orbiting):
		var mm: InputEventMouseMotion = event
		var rel: Vector2 = mm.position - _last_pos
		_last_pos = mm.position
		if _orbiting:
			_orbit_by_pixels(rel)
		else:
			_pan_by_pixels(rel)
		_mark_handled()
	elif event is InputEventKey and event.pressed and not event.echo:
		var ke: InputEventKey = event
		if ke.keycode == KEY_F:
			set_view_mode("overview" if _view_mode == "floor" else "floor")
			_mark_handled()
		elif ke.keycode == KEY_V:
			toggle_free_camera()
			_mark_handled()
		elif ke.keycode == KEY_Q or ke.keycode == KEY_PAGEUP:
			set_floor_index(_floor_index - 1)
			_mark_handled()
		elif ke.keycode == KEY_E or ke.keycode == KEY_PAGEDOWN:
			set_floor_index(_floor_index + 1)
			_mark_handled()

## 自由视角输入：右键拖拽转向、滚轮调速、V 返回、F 切到楼层俯视。
func _free_unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			_free_speed_mul = clampf(_free_speed_mul * FREE_SPEED_STEP, FREE_SPEED_MIN, FREE_SPEED_MAX)
			_mark_handled()
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_free_speed_mul = clampf(_free_speed_mul / FREE_SPEED_STEP, FREE_SPEED_MIN, FREE_SPEED_MAX)
			_mark_handled()
		elif mb.button_index == MOUSE_BUTTON_RIGHT or mb.button_index == MOUSE_BUTTON_MIDDLE:
			_free_looking = mb.pressed
			_mark_handled()
	elif event is InputEventMouseMotion and _free_looking:
		var mm: InputEventMouseMotion = event
		_free_yaw -= mm.relative.x * FREE_LOOK_SENS
		_free_pitch = clampf(_free_pitch - mm.relative.y * FREE_LOOK_SENS, -FREE_PITCH_LIMIT, FREE_PITCH_LIMIT)
		_apply_free_cam()
		_mark_handled()
	elif event is InputEventKey and event.pressed and not event.echo:
		var ke: InputEventKey = event
		if ke.keycode == KEY_V:
			toggle_free_camera()
			_mark_handled()
		elif ke.keycode == KEY_F:
			set_view_mode("floor")
			_mark_handled()

func _mark_handled() -> void:
	var vp := get_viewport()
	if vp != null:
		vp.set_input_as_handled()

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_WM_WINDOW_FOCUS_OUT:
		_panning = false
		_orbiting = false
		_free_looking = false

func _zoom_by(factor: float) -> void:
	if _camera == null:
		return
	if _camera == _floor_cam:
		# 透视俯视：滚轮缩放 = 升降相机高度（factor < 1 降低相机 = 拉近放大），near/far 随之重算以保证裁剪面钉在屋顶
		_floor_cam_above = clampf(_floor_cam_above * factor, FLOOR_ABOVE_MIN, FLOOR_ABOVE_MAX)
		_apply_floor_view()
	elif _camera == _overview_cam:
		# 透视鸟瞰：滚轮缩放 = 沿视线向注视点推拉相机（可拉得很近；朝向/环绕角度不变）
		_overview_radius = clampf(_overview_radius * factor, _overview_min_radius(), OVERVIEW_RADIUS_MAX)
		_apply_overview_orbit()
	else:
		_camera.size = clampf(_camera.size * factor, 8.0, 200.0)

## 鸟瞰环绕：拖拽像素 → 绕商场建筑中心（_overview_pivot）改变方位角/仰角，相机始终看向建筑中心。
func _orbit_by_pixels(rel: Vector2) -> void:
	if _overview_cam == null:
		return
	_overview_yaw -= rel.x * OVERVIEW_ORBIT_SENS
	_overview_pitch = clampf(_overview_pitch - rel.y * OVERVIEW_ORBIT_SENS, OVERVIEW_PITCH_MIN, OVERVIEW_PITCH_MAX)
	_apply_overview_orbit()

## 按当前环绕参数（_overview_yaw / _overview_pitch / _overview_radius）放置鸟瞰相机：
## 相机 = 建筑中心 + 方向 * 半径 + 平移偏移，朝向建筑中心（无滚转）。
func _apply_overview_orbit() -> void:
	if _overview_cam == null:
		return
	var cp := cos(_overview_pitch)
	_overview_dir = Vector3(sin(_overview_yaw) * cp, sin(_overview_pitch), cos(_overview_yaw) * cp).normalized()
	_overview_radius = clampf(_overview_radius, _overview_min_radius(), OVERVIEW_RADIUS_MAX)
	var look_basis := Basis.looking_at(-_overview_dir, Vector3.UP)
	_cam_origin = _overview_pivot + _overview_dir * _overview_radius
	_overview_cam.transform = Transform3D(look_basis, _cam_origin + _pan_offset)

## 鸟瞰相机沿当前环绕方向不钻进楼体的最小半径：从注视中心沿视线方向走到楼体包围盒
## （x ±w/2、z ±h/2、y 0..屋顶）边界的距离 + 1.5 余量；这样能贴着屋顶/外墙拉得很近又不会穿进楼里。
func _overview_min_radius() -> float:
	var half_w := float(get_meta("map_w", 80)) * 0.5
	var half_d := float(get_meta("map_h", 48)) * 0.5
	var floors := maxi(1, int(get_meta("floors", 1)))
	var sh := float(get_meta("story_height", 1.68))
	var top_y := float(floors - 1) * sh + COLUMN_HEIGHT + ROOF_THICKNESS
	var exit_r := INF
	if absf(_overview_dir.x) > 1e-5:
		var bx: float = half_w if _overview_dir.x > 0.0 else -half_w
		exit_r = minf(exit_r, (bx - _overview_pivot.x) / _overview_dir.x)
	if absf(_overview_dir.z) > 1e-5:
		var bz: float = half_d if _overview_dir.z > 0.0 else -half_d
		exit_r = minf(exit_r, (bz - _overview_pivot.z) / _overview_dir.z)
	if _overview_dir.y > 1e-5:
		exit_r = minf(exit_r, (top_y - _overview_pivot.y) / _overview_dir.y)
	elif _overview_dir.y < -1e-5:
		exit_r = minf(exit_r, (0.0 - _overview_pivot.y) / _overview_dir.y)
	if exit_r == INF or exit_r < 0.0:
		exit_r = OVERVIEW_RADIUS_MIN
	return maxf(OVERVIEW_RADIUS_MIN, exit_r + 1.5)

## 当前相机在目标平面（俯视楼层时为该层楼面，鸟瞰时为地面 y=0）上的每像素世界尺寸。
func _world_per_pixel() -> float:
	if _camera == null:
		return 0.0
	var vsize := get_viewport().get_visible_rect().size
	if vsize.y <= 1.0:
		return 0.0
	if _camera.projection == Camera3D.PROJECTION_ORTHOGONAL:
		return _camera.size / vsize.y
	# 透视：目标平面（俯视楼层时该层楼面；鸟瞰时地面 y=0）上的像素世界尺寸
	# = 2 * 相机沿视线到该平面的距离 * tan(fov/2) / 视口高
	var plane_y := 0.0
	if _camera == _floor_cam:
		plane_y = _floor_base_y(_floor_index)
	var basis := _camera.transform.basis
	var fwd := -basis.z
	var drop: float = _camera.position.y - plane_y
	var along: float = maxf(0.01, -fwd.y)
	var dist: float = maxf(0.1, drop / along)
	return 2.0 * dist * tan(deg_to_rad(_camera.fov * 0.5)) / vsize.y

## 在水平地面上平移相机（保持相机朝向不变）：画面内容跟随光标移动。
func _pan_by_pixels(rel: Vector2) -> void:
	if _camera == null:
		return
	var wpp: float = _world_per_pixel()
	if wpp <= 0.0:
		return
	var basis := _camera.transform.basis
	var right := Vector3(basis.x.x, 0.0, basis.x.z)
	if right.length_squared() < 1e-6:
		return
	right = right.normalized()
	var up_ground := Vector3(basis.y.x, 0.0, basis.y.z)
	var up_len := up_ground.length()
	if up_len < 1e-4:
		return
	up_ground /= up_len
	_translate_ground((-right * rel.x + up_ground * (rel.y / maxf(up_len, 0.2))) * wpp)

## 把当前相机在水平地面上平移 shift（保持高度与朝向；限制在楼体附近）。
func _translate_ground(shift: Vector3) -> void:
	if _camera == null:
		return
	_pan_offset += shift
	_pan_offset.x = clampf(_pan_offset.x, -PAN_LIMIT_X, PAN_LIMIT_X)
	_pan_offset.z = clampf(_pan_offset.z, -PAN_LIMIT_Z, PAN_LIMIT_Z)
	_pan_offset.y = 0.0
	_camera.position = _cam_origin + _pan_offset

func _parse_args() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shot="):
			var p: String = a.substr(7).strip_edges()
			_shot_path = p.trim_prefix("\"").trim_suffix("\"")
		elif a.begins_with("--view="):
			_init_view = a.substr(7).strip_edges().to_lower()
		elif a.begins_with("--floor="):
			var s: String = a.substr(8).strip_edges()
			if s.is_valid_int():
				_init_floor = maxi(0, s.to_int() - 1)
		elif a.begins_with("--pan="):
			var parts: PackedStringArray = a.substr(6).split(",", false)
			if parts.size() == 2 and parts[0].is_valid_float() and parts[1].is_valid_float():
				_init_pan = Vector2(parts[0].to_float(), parts[1].to_float())
		elif a.begins_with("--yaw="):
			var yv: String = a.substr(6).strip_edges()
			if yv.is_valid_float():
				_init_yaw_deg = yv.to_float()
		elif a.begins_with("--pitch="):
			var pv: String = a.substr(8).strip_edges()
			if pv.is_valid_float():
				_init_pitch_deg = pv.to_float()
		elif a.begins_with("--radius="):
			var rv: String = a.substr(9).strip_edges()
			if rv.is_valid_float():
				_init_radius = rv.to_float()
		elif a.begins_with("--above="):
			var av: String = a.substr(8).strip_edges()
			if av.is_valid_float():
				_init_above = av.to_float()
		elif a.begins_with("--cam="):
			var cv := _parse_vec3_arg(a.substr(6))
			if cv != Vector3.INF:
				_init_free_cam = cv
		elif a.begins_with("--look="):
			var lv := _parse_vec3_arg(a.substr(7))
			if lv != Vector3.INF:
				_init_free_look = lv

func _parse_vec3_arg(raw: String) -> Vector3:
	var parts: PackedStringArray = raw.strip_edges().split(",", false)
	if parts.size() != 3:
		return Vector3.INF
	for p in parts:
		if not p.strip_edges().is_valid_float():
			return Vector3.INF
	return Vector3(parts[0].to_float(), parts[1].to_float(), parts[2].to_float())

func _take_shot() -> void:
	_shot_done = true
	var path: String = _shot_path
	if not (path.begins_with("res://") or path.begins_with("user://") or path.is_absolute_path()):
		path = "res://" + path
	var img: Image = null
	if DisplayServer.get_name() != "headless":
		var vp := get_viewport()
		if vp != null:
			var tex := vp.get_texture()
			if tex != null:
				img = tex.get_image()
	if img != null and not img.is_empty():
		var dir_path: String = path.get_base_dir()
		if dir_path != "" and dir_path != "res://" and dir_path != "user://":
			DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir_path))
		var err: int = img.save_png(path)
		print("[mall_map_preview] screenshot %s: %s (%dx%d)" % ["saved" if err == OK else "failed err=%d" % err, path, img.get_width(), img.get_height()])
	else:
		print("[mall_map_preview] screenshot skipped: no viewport image available")
	if is_inside_tree():
		get_tree().quit()
