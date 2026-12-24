extends Node3D
## 商场楼体预览场景脚本（场景由 tools/gen_map_preview.gd 生成：src/scenes/mall_map_preview.tscn）。
##
## 用途：设计评审，两种机位（相机朝向都固定，不旋转）：
##   - overview（默认）：透视鸟瞰，从南偏东上方看整栋 10 层堆叠的楼（滚轮缩放 = 沿视线推拉相机）；
##   - floor：透视正俯视楼层视图。相机放在目标层楼面上方 _floor_cam_above 处（透视投影，滚轮缩放 = 升降高度），
##     用动态近裁剪面（near）切在目标层柱/墙顶略下一点（= 上一层楼板底面之下），把上面楼层裁掉；
##     far 放得很远（near + FAR_EXTEND），高层俯视时能透过透视看到下面楼层的外墙，有建筑高度感。
## 操作：F 切换 鸟瞰/楼层俯视；Q/PageUp、E/PageDown 切换楼层（楼层俯视下生效）；
##       左键/右键/中键拖拽平移，WASD/方向键移动，滚轮缩放（透视楼层视图下 = 升降相机高度）。
## 命令行：`-- --shot=<path>` 渲染若干帧后保存 PNG 并退出；
##         可加 `--view=floor --floor=N`（N 从 1 开始）直接截某一层的俯视图。

const ZOOM_IN := 0.88
const ZOOM_OUT := 1.14
const SHOT_FRAMES := 12
## 允许把相机平移到楼体轮廓之外（俯视时从外侧斜看能看到下层外墙立面）。
const PAN_LIMIT_X := 90.0
const PAN_LIMIT_Z := 75.0

## 与预制体一致：承重柱 / 墙高度。
const COLUMN_HEIGHT := 1.56
## 裁剪面贴在本层柱/墙顶略下一点，避免切到上一层楼板底面（楼板底面 = 本层柱顶 = base + 1.56）。
const CLIP_EPS := 0.01
## 远裁剪面放得很远：保留下面楼层的外墙（透视可见的立面），体现高度感。
const FAR_EXTEND := 300.0
## 楼层俯视相机高度（相对目标层楼面）的缩放范围：滚轮缩放 = 升降相机高度（透视）。
const FLOOR_ABOVE_MIN := 8.0
const FLOOR_ABOVE_MAX := 160.0
## 鸟瞰相机沿视线到注视点的距离范围（滚轮缩放 = 沿视线推拉）。
const OVERVIEW_RADIUS_MIN := 30.0
const OVERVIEW_RADIUS_MAX := 500.0

var _overview_cam: Camera3D = null
var _overview_pivot: Vector3 = Vector3.ZERO
var _overview_dir: Vector3 = Vector3.BACK
var _overview_radius: float = 100.0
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

func _ready() -> void:
	_overview_cam = get_node_or_null("OverviewCamera") as Camera3D
	if _overview_cam == null:
		_overview_cam = get_node_or_null("OrthoCamera") as Camera3D
	_floor_cam = get_node_or_null("FloorCamera") as Camera3D
	_floors_root = get_node_or_null("Map/Floors")
	if _overview_cam != null:
		_overview_pivot = get_meta("overview_pivot", Vector3.ZERO)
		_overview_dir = _overview_cam.transform.basis.z.normalized()
		_overview_radius = maxf(1.0, (_overview_cam.position - _overview_pivot).dot(_overview_dir))
	if _floor_cam != null:
		_floor_cam_above = _floor_cam.position.y - _floor_base_y(0)
	_parse_args()
	var max_index := _max_floor_index()
	set_floor_index(clampi(_init_floor, 0, max_index))
	set_view_mode("floor" if _init_view == "floor" else "overview")
	if _init_pan != Vector2.ZERO:
		_translate_ground(Vector3(_init_pan.x, 0.0, _init_pan.y))
	print("[mall_map_preview] F=鸟瞰/楼层俯视  Q/E=切层  LMB/RMB/MMB拖拽 或 WASD/方向键=移动  滚轮=缩放  (floor=%d/%d view=%s)" % [_floor_index + 1, max_index + 1, _view_mode])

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

## 切换机位： "overview" 鸟瞰整栋楼 / "floor" 正俯视单层（近裁剪面切出目标层）。
func set_view_mode(mode: String) -> void:
	if _overview_cam == null or _floor_cam == null:
		return
	var want := "floor" if mode == "floor" else "overview"
	_view_mode = want
	_panning = false
	_pan_offset = Vector3.ZERO
	if want == "floor":
		_camera = _floor_cam
		_cam_origin = Vector3(0.0, _floor_base_y(_floor_index) + _floor_cam_above, 0.0)
		_apply_floor_view()
		_overview_cam.current = false
		_floor_cam.current = true
	else:
		_camera = _overview_cam
		_cam_origin = _overview_pivot + _overview_dir * _overview_radius
		_overview_cam.position = _cam_origin
		_floor_cam.current = false
		_overview_cam.current = true

## 切换要观察的楼层（0 开始）。楼层俯视下：相机随目标层升高/降低，并同步更新近裁剪面，
## 使近裁剪面始终停在目标层屋顶（本层柱/墙顶略下 = 上一层楼板底面之下）。
func set_floor_index(index: int) -> void:
	_floor_index = clampi(index, 0, _max_floor_index())
	_apply_floor_view()

## 楼层俯视相机的动态视锥：相机高度 = 目标层楼面 base + _floor_cam_above（升层/缩放时升降）；
## near = 相机高度 - 裁剪面高度，裁剪面高度 = base + COLUMN_HEIGHT - CLIP_EPS（始终钉在目标层柱/墙顶略下，
## 在上一层楼板底面之下，把上面楼层裁掉）；far = near + FAR_EXTEND（很远），下面楼层的外墙不裁，
## 透视下斜着看到的立面仍可见，营造高度感。
func _apply_floor_view() -> void:
	if _floor_cam == null:
		return
	var base_y := _floor_base_y(_floor_index)
	var cut_y := base_y + COLUMN_HEIGHT - CLIP_EPS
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

func _unhandled_input(event: InputEvent) -> void:
	if _camera == null:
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
				_panning = true
				_last_pos = mb.position
			else:
				_panning = false
			_mark_handled()
	elif event is InputEventMouseMotion and _panning:
		var mm: InputEventMouseMotion = event
		var rel: Vector2 = mm.position - _last_pos
		_last_pos = mm.position
		_pan_by_pixels(rel)
		_mark_handled()
	elif event is InputEventKey and event.pressed and not event.echo:
		var ke: InputEventKey = event
		if ke.keycode == KEY_F:
			set_view_mode("overview" if _view_mode == "floor" else "floor")
			_mark_handled()
		elif ke.keycode == KEY_Q or ke.keycode == KEY_PAGEUP:
			set_floor_index(_floor_index - 1)
			_mark_handled()
		elif ke.keycode == KEY_E or ke.keycode == KEY_PAGEDOWN:
			set_floor_index(_floor_index + 1)
			_mark_handled()

func _mark_handled() -> void:
	var vp := get_viewport()
	if vp != null:
		vp.set_input_as_handled()

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_WM_WINDOW_FOCUS_OUT:
		_panning = false

func _zoom_by(factor: float) -> void:
	if _camera == null:
		return
	if _camera == _floor_cam:
		# 透视俯视：滚轮缩放 = 升降相机高度（factor < 1 降低相机 = 拉近放大），near/far 随之重算以保证裁剪面钉在屋顶
		_floor_cam_above = clampf(_floor_cam_above * factor, FLOOR_ABOVE_MIN, FLOOR_ABOVE_MAX)
		_apply_floor_view()
	elif _camera == _overview_cam:
		# 透视鸟瞰：滚轮缩放 = 沿视线向注视点推拉相机（朝向不变）
		_overview_radius = clampf(_overview_radius * factor, OVERVIEW_RADIUS_MIN, OVERVIEW_RADIUS_MAX)
		_cam_origin = _overview_pivot + _overview_dir * _overview_radius
		_overview_cam.position = _cam_origin + _pan_offset
	else:
		_camera.size = clampf(_camera.size * factor, 8.0, 200.0)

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
