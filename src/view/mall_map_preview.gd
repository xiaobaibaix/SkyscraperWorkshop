extends Node3D
## 商场平面预览场景脚本（场景由 tools/gen_map_preview.gd 生成：src/scenes/mall_map_preview.tscn）。
##
## 用途：设计评审。正俯视正交相机朝向固定（不提供任何旋转/倾斜），
## 右键 / 中键拖拽平移，滚轮缩放。
## 命令行 `-- --shot=<path>`：渲染若干帧后保存 PNG 并退出（自动出图用）。

const ZOOM_IN := 0.88
const ZOOM_OUT := 1.14
const SIZE_MIN := 8.0
const SIZE_MAX := 60.0
const SHOT_FRAMES := 12
const FOCUS_LIMIT_X := 22.0
const FOCUS_LIMIT_Z := 15.0
const CAM_OFFSET_Y := 22.0

var _camera: Camera3D = null
var _focus: Vector3 = Vector3.ZERO
var _panning: bool = false
var _last_pos: Vector2 = Vector2.ZERO
var _frame: int = 0
var _shot_path: String = ""
var _shot_done: bool = false

func _ready() -> void:
	_camera = get_node_or_null("OrthoCamera") as Camera3D
	_parse_args()
	_apply_camera()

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

func _apply_camera() -> void:
	if _camera == null:
		return
	# 正俯视：相机始终位于焦点正上方，局部 -Z 指向世界 -Y，屏幕上方对应世界 -Z。
	var top_down := Basis(Vector3(1, 0, 0), Vector3(0, 0, -1), Vector3(0, 1, 0))
	_camera.transform = Transform3D(top_down, _focus + Vector3(0.0, CAM_OFFSET_Y, 0.0))

func _zoom_by(factor: float) -> void:
	if _camera == null:
		return
	_camera.size = clampf(_camera.size * factor, SIZE_MIN, SIZE_MAX)

func _pan_by_pixels(rel: Vector2) -> void:
	if _camera == null:
		return
	var vsize := get_viewport().get_visible_rect().size
	if vsize.y <= 1.0:
		return
	var wpp: float = _camera.size / vsize.y
	# 拖拽时让画面内容跟随光标：鼠标向右 → 焦点左移；鼠标向下 → 焦点向屏幕上方（世界 -Z）移。
	_focus += Vector3(-rel.x, 0.0, -rel.y) * wpp
	_focus.x = clampf(_focus.x, -FOCUS_LIMIT_X, FOCUS_LIMIT_X)
	_focus.z = clampf(_focus.z, -FOCUS_LIMIT_Z, FOCUS_LIMIT_Z)
	_focus.y = 0.0
	_apply_camera()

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
