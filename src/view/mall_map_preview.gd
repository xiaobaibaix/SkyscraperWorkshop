extends Node3D
## 商场楼体预览场景脚本（场景由 tools/gen_map_preview.gd 生成：src/scenes/mall_map_preview.tscn）。
##
## 用途：设计评审。相机沿用场景里摆好的正交鸟瞰机位（朝向固定，不旋转），
## 右键 / 中键拖拽平移，滚轮缩放；命令行 `-- --shot=<path>`：渲染若干帧后保存 PNG 并退出（自动出图用）。

const ZOOM_IN := 0.88
const ZOOM_OUT := 1.14
const SIZE_MIN := 8.0
const SIZE_MAX := 200.0
const SHOT_FRAMES := 12
const PAN_LIMIT_X := 40.0
const PAN_LIMIT_Z := 40.0

var _camera: Camera3D = null
var _cam_origin: Vector3 = Vector3.ZERO
var _pan_offset: Vector3 = Vector3.ZERO
var _panning: bool = false
var _last_pos: Vector2 = Vector2.ZERO
var _frame: int = 0
var _shot_path: String = ""
var _shot_done: bool = false

func _ready() -> void:
	_camera = get_node_or_null("OrthoCamera") as Camera3D
	if _camera != null:
		_cam_origin = _camera.position
	_parse_args()

func _process(_delta: float) -> void:
	_frame += 1
	if _shot_path != "" and not _shot_done and _frame >= SHOT_FRAMES:
		_take_shot()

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
		elif mb.button_index == MOUSE_BUTTON_MIDDLE or mb.button_index == MOUSE_BUTTON_RIGHT:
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
	_camera.size = clampf(_camera.size * factor, SIZE_MIN, SIZE_MAX)

## 在水平地面上平移相机（保持相机朝向不变）：画面内容跟随光标移动。
func _pan_by_pixels(rel: Vector2) -> void:
	if _camera == null:
		return
	var vsize := get_viewport().get_visible_rect().size
	if vsize.y <= 1.0:
		return
	var wpp: float = _camera.size / vsize.y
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
	# 沿屏幕竖直方向的地面位移需要除以相机上方向在地面上的投影长度（斜俯视时的透视压缩）。
	var move := (-right * rel.x + up_ground * (rel.y / maxf(up_len, 0.2))) * wpp
	_pan_offset += move
	_pan_offset.x = clampf(_pan_offset.x, -PAN_LIMIT_X, PAN_LIMIT_X)
	_pan_offset.z = clampf(_pan_offset.z, -PAN_LIMIT_Z, PAN_LIMIT_Z)
	_pan_offset.y = 0.0
	_camera.position = _cam_origin + _pan_offset

func _parse_args() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shot="):
			var p: String = a.substr(7).strip_edges()
			_shot_path = p.trim_prefix("\"").trim_suffix("\"")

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
