extends CanvasLayer
## 建筑属性栏（通用渲染器）。
##
## 不关心具体是什么建筑：belt_preview 通过 update_model(model) 传入纯数据模型（见 tile_inspector.gd），
## 本面板按字段 type 实例化 src/prefabs/ui/inspector/ 下的字段预制体渲染；未知 type 自动降级为 text。
## 结构签名（标题 + 分区标题 + 字段 type/label + 动作 id/label）不变时只原地调用各字段 set_field 更新数值，
## 进度条不会因节点重建而闪烁；签名变化才重建节点。
##
## 结构：CanvasLayer（本节点，预制体 src/prefabs/ui/inspector_panel.tscn）→ Root → Margin → Row →
##   Panel（右上角）→ PanelBox（Header：标题 + 关闭 ✕ / 副标题 / Scroll(SectionsBox) / ActionsRow）
## 只有面板本身拦截鼠标；根 Control 为 IGNORE，面板外点击穿透到 3D 场景。

signal action_requested(action_id: String)
signal closed

const InspectorTheme = preload("res://src/ui/inspector/inspector_theme.gd")
const PREFAB_SECTION_HEADER: PackedScene = preload("res://src/prefabs/ui/inspector/section_header.tscn")
const PREFAB_ACTION_BUTTON: PackedScene = preload("res://src/prefabs/ui/inspector/action_button.tscn")
const FIELD_SCENES := {
	"text": preload("res://src/prefabs/ui/inspector/field_text.tscn"),
	"status": preload("res://src/prefabs/ui/inspector/field_status.tscn"),
	"progress": preload("res://src/prefabs/ui/inspector/field_progress.tscn"),
	"items": preload("res://src/prefabs/ui/inspector/field_items.tscn"),
	"chips": preload("res://src/prefabs/ui/inspector/field_chips.tscn"),
	"note": preload("res://src/prefabs/ui/inspector/field_note.tscn"),
}
const DEFAULT_FIELD_TYPE := "text"
## 字段区最大高度（超出后滚动）。
const MAX_SCROLL_HEIGHT := 440.0

var _controller = null
var _bound: bool = false
var _root: Control = null
var _panel: PanelContainer = null
var _title_label: Label = null
var _subtitle_label: Label = null
var _close_button: Button = null
var _scroll: ScrollContainer = null
var _sections_box: VBoxContainer = null
var _actions_row: HFlowContainer = null
var _action_buttons: Dictionary = {}   # action id -> Button
var _field_nodes: Array = []           # 字段控件（与 _field_defs 一一对应）
var _field_defs: Array = []            # 规范化后的字段定义
var _section_titles: Array = []
var _model: Dictionary = {}
var _structure_sig: String = ""
var _has_built: bool = false
var _showing: bool = false

# ============================================================================
# 公开接口
# ============================================================================

func setup(controller) -> void:
	_controller = controller
	if not _bound:
		_bind()

## 传入模型并刷新显示；空模型等同于 clear()。
func update_model(model: Dictionary) -> void:
	if not _bound:
		_bind()
	if model.is_empty() or String(model.get("title", "")) == "":
		clear()
		return
	_model = model.duplicate(true)
	var sig := _structure_sig_of(_model)
	if _has_built and sig == _structure_sig:
		_update_values(_model)
	else:
		_rebuild(_model)
		_structure_sig = sig
		_has_built = true
	_showing = true
	if _panel != null:
		_panel.visible = true
	_fit_scroll_height()
	call_deferred("_fit_scroll_height")

## 隐藏面板并清空内容。
func clear() -> void:
	_model = {}
	_structure_sig = ""
	_has_built = false
	_showing = false
	if _panel != null:
		_panel.visible = false
	_clear_children(_sections_box)
	_clear_children(_actions_row)
	_field_nodes.clear()
	_field_defs.clear()
	_section_titles.clear()
	_action_buttons.clear()

## 屏幕坐标是否落在属性栏面板上（belt_preview 的 _input 先于 GUI 执行，需要避开）。
func contains_screen_point(pos: Vector2) -> bool:
	if not _showing or _panel == null or not is_instance_valid(_panel) or not _panel.visible:
		return false
	return _panel.get_global_rect().has_point(pos)

# ---- 测试 / 脚本辅助 ----

func is_showing() -> bool:
	return _showing and _panel != null and _panel.visible

func get_model() -> Dictionary:
	return _model

func get_title() -> String:
	return _title_label.text if _title_label != null else ""

func get_subtitle() -> String:
	return _subtitle_label.text if _subtitle_label != null else ""

func get_section_titles() -> Array:
	return _section_titles.duplicate()

func get_field_types() -> Array:
	var out: Array = []
	for f in _field_defs:
		out.append(String((f as Dictionary).get("type", DEFAULT_FIELD_TYPE)))
	return out

func get_field_labels() -> Array:
	var out: Array = []
	for f in _field_defs:
		out.append(String((f as Dictionary).get("label", "")))
	return out

## 按字段 label 取当前显示文本（找不到返回 ""）。
func get_field_text(label: String) -> String:
	for i in _field_defs.size():
		var f: Dictionary = _field_defs[i]
		if String(f.get("label", "")) != label:
			continue
		if i >= _field_nodes.size():
			return ""
		var node = _field_nodes[i]
		if node != null and is_instance_valid(node) and node.has_method("get_value_text"):
			return String(node.call("get_value_text"))
		return ""
	return ""

func get_action_button(action_id: String) -> Button:
	return _action_buttons.get(action_id, null) as Button

func get_action_button_ids() -> Array:
	return _action_buttons.keys()

func press_action(action_id: String) -> bool:
	var btn := get_action_button(action_id)
	if btn == null:
		return false
	btn.emit_signal("pressed")
	return true

func press_close() -> bool:
	if _close_button == null:
		return false
	_close_button.emit_signal("pressed")
	return true

# ============================================================================
# 生命周期
# ============================================================================

func _ready() -> void:
	if not _bound:
		_bind()
	if _panel != null:
		_panel.visible = _showing

func _bind() -> void:
	_bound = true
	_root = get_node_or_null("Root") as Control
	_panel = get_node_or_null("Root/Margin/Row/Panel") as PanelContainer
	_title_label = get_node_or_null("Root/Margin/Row/Panel/PanelBox/Header/TitleLabel") as Label
	_close_button = get_node_or_null("Root/Margin/Row/Panel/PanelBox/Header/CloseButton") as Button
	_subtitle_label = get_node_or_null("Root/Margin/Row/Panel/PanelBox/SubtitleLabel") as Label
	_scroll = get_node_or_null("Root/Margin/Row/Panel/PanelBox/Scroll") as ScrollContainer
	_sections_box = get_node_or_null("Root/Margin/Row/Panel/PanelBox/Scroll/SectionsBox") as VBoxContainer
	_actions_row = get_node_or_null("Root/Margin/Row/Panel/PanelBox/ActionsRow") as HFlowContainer
	if _close_button != null and not _close_button.pressed.is_connected(_on_close_pressed):
		_close_button.pressed.connect(_on_close_pressed)
	if _panel != null and not _showing:
		_panel.visible = false

# ============================================================================
# 渲染
# ============================================================================

func _normalized_type(field: Dictionary) -> String:
	var t := String(field.get("type", DEFAULT_FIELD_TYPE))
	return t if FIELD_SCENES.has(t) else DEFAULT_FIELD_TYPE

## 未知 type 降级为 text：保留 label，value 缺失时取 text。
func _normalize_field(field: Dictionary) -> Dictionary:
	var t := String(field.get("type", DEFAULT_FIELD_TYPE))
	if FIELD_SCENES.has(t):
		return field
	var out := field.duplicate()
	out["type"] = DEFAULT_FIELD_TYPE
	if not out.has("value"):
		out["value"] = str(field.get("text", ""))
	return out

func _structure_sig_of(model: Dictionary) -> String:
	var parts: Array = [String(model.get("title", ""))]
	for sec in model.get("sections", []):
		if not (sec is Dictionary):
			continue
		var sd: Dictionary = sec
		parts.append("S:" + String(sd.get("title", "")))
		for f in sd.get("fields", []):
			if not (f is Dictionary):
				continue
			var fd: Dictionary = f
			parts.append("F:%s:%s" % [_normalized_type(fd), String(fd.get("label", ""))])
	for a in model.get("actions", []):
		if not (a is Dictionary):
			continue
		var ad: Dictionary = a
		parts.append("A:%s:%s" % [String(ad.get("id", "")), String(ad.get("label", ""))])
	return "|".join(parts)

func _rebuild(model: Dictionary) -> void:
	_clear_children(_sections_box)
	_clear_children(_actions_row)
	_field_nodes.clear()
	_field_defs.clear()
	_section_titles.clear()
	_action_buttons.clear()
	if _title_label != null:
		_title_label.text = String(model.get("title", ""))
	if _subtitle_label != null:
		_subtitle_label.text = String(model.get("subtitle", ""))
	if _sections_box != null:
		for sec in model.get("sections", []):
			if not (sec is Dictionary):
				continue
			var sd: Dictionary = sec
			var stitle := String(sd.get("title", ""))
			if stitle != "":
				_section_titles.append(stitle)
				var hdr := PREFAB_SECTION_HEADER.instantiate() as Label
				if hdr != null:
					hdr.text = stitle
					_sections_box.add_child(hdr)
			for f in sd.get("fields", []):
				if not (f is Dictionary):
					continue
				var fd := _normalize_field(f)
				var node := _make_field_node(fd)
				if node == null:
					continue
				_sections_box.add_child(node)
				_field_nodes.append(node)
				_field_defs.append(fd)
	if _actions_row != null:
		var actions = model.get("actions", [])
		var count := 0
		if actions is Array:
			for a in actions:
				if not (a is Dictionary):
					continue
				var ad: Dictionary = a
				var aid := String(ad.get("id", ""))
				if aid == "":
					continue
				var btn := PREFAB_ACTION_BUTTON.instantiate() as Button
				if btn == null:
					continue
				btn.name = "Action_%s" % aid
				btn.text = String(ad.get("label", aid))
				if String(ad.get("tone", "")) == "danger":
					btn.add_theme_color_override("font_color", InspectorTheme.TONE_BAD)
					btn.add_theme_color_override("font_hover_color", Color(1.0, 0.62, 0.58, 1.0))
				btn.pressed.connect(_on_action_pressed.bind(aid))
				_actions_row.add_child(btn)
				_action_buttons[aid] = btn
				count += 1
		_actions_row.visible = count > 0

func _update_values(model: Dictionary) -> void:
	if _title_label != null:
		_title_label.text = String(model.get("title", ""))
	if _subtitle_label != null:
		_subtitle_label.text = String(model.get("subtitle", ""))
	var idx := 0
	for sec in model.get("sections", []):
		if not (sec is Dictionary):
			continue
		for f in (sec as Dictionary).get("fields", []):
			if not (f is Dictionary):
				continue
			var fd := _normalize_field(f)
			if idx >= _field_nodes.size():
				return
			var node = _field_nodes[idx]
			idx += 1
			if node != null and is_instance_valid(node) and node.has_method("set_field"):
				node.call("set_field", fd)
			if idx - 1 < _field_defs.size():
				_field_defs[idx - 1] = fd

func _make_field_node(field: Dictionary) -> Control:
	var t := _normalized_type(field)
	var packed: PackedScene = FIELD_SCENES[t]
	var node := packed.instantiate() as Control
	if node == null:
		return null
	node.name = "Field_%s" % String(field.get("label", t))
	if node.has_method("set_field"):
		node.call("set_field", field)
	return node

func _fit_scroll_height() -> void:
	if _scroll == null or _sections_box == null or not is_instance_valid(_scroll) or not is_instance_valid(_sections_box):
		return
	var h := _sections_box.get_combined_minimum_size().y
	_scroll.custom_minimum_size = Vector2(0.0, clampf(h, 0.0, MAX_SCROLL_HEIGHT))

func _clear_children(node: Node) -> void:
	if node == null or not is_instance_valid(node):
		return
	for ch in node.get_children():
		node.remove_child(ch)
		ch.queue_free()

# ============================================================================
# 交互
# ============================================================================

func _on_action_pressed(action_id: String) -> void:
	action_requested.emit(action_id)

func _on_close_pressed() -> void:
	closed.emit()
