extends CanvasLayer
## 紧凑建造工具栏 — 完全由代码构建的 Control 界面，不依赖场景 / 贴图 / 字体文件。
##
## 公开接口（由装配代码调用）：
##   setup(controller) -> void   保存 controller 引用并（重新）构建界面；可重复调用。
##   refresh() -> void           立即同步一次高亮 / 旋转方向 / 可用状态（可选）。
##
## controller 接口（全部按 has_method 容错；controller 为 null 或缺少方法时优雅降级）：
##   select_tool(tool_id: String) / get_tool_id() -> String / get_tool_name() -> String
##   get_tools() -> Array（元素 {id:String, name:String, kind:int, dir:int, meta:Dictionary}）
##   rotate() / get_dir() -> int / get_dir_name() -> String
##   add_floor() / expand_floor()
##
## 布局：贴近底部居中的紧凑面板（两行：上行工具按钮可横向滚动，下行旋转 / 加层 / 扩面积），
## 位于 HUD 左下提示之上；只有面板自身（mouse_filter = STOP）拦截鼠标，根 Control 为 IGNORE。

const REFRESH_INTERVAL := 0.15

# ---- 布局常量（画布坐标，适配 1024×648 与 1080 竖屏）----
const LAYER_INDEX := 21
const MARGIN_H := 12.0
const MARGIN_TOP := 8.0
const BOTTOM_CLEARANCE := 56.0  # 让开 HUD 左下操作提示（约 40px 高 + 10px 边距）
const PANEL_PAD_H := 12
const PANEL_PAD_V := 8
const MAX_CONTENT_W := 720.0
const MIN_CONTENT_W := 200.0
const BTN_H := 34.0
const TOOL_SEP := 6.0
const ACTION_SEP := 6.0
const ROW_SEP := 6.0
const SCROLLBAR_H := 8.0
const TOOL_FONT_SIZE := 14
const ACTION_FONT_SIZE := 14
const TOOL_MIN_W := 64.0
const ACTION_MIN_W := 88.0
const ROTATE_MIN_W := 100.0
const FALLBACK_VIEWPORT := Vector2(1024.0, 648.0)

const PLACEHOLDER_TEXT := "暂无可用工具"
const ROTATE_PREFIX := "旋转"
const ADD_FLOOR_TEXT := "+ 加层"
const EXPAND_FLOOR_TEXT := "+ 扩面积"

# ---- 配色（与原型 HUD 一致的深色半透明 + 琥珀 / 青色高亮）----
const COL_TEXT := Color(0.94, 0.95, 0.98, 1.0)
const COL_DIM := Color(0.66, 0.70, 0.78, 1.0)
const COL_CYAN := Color(0.62, 0.88, 1.0, 1.0)
const COL_GOLD := Color(1.0, 0.86, 0.56, 1.0)
const COL_ACTIVE_FONT := Color(0.12, 0.07, 0.01, 1.0)
const COL_WHITE := Color(1.0, 1.0, 1.0, 1.0)
const COL_DISABLED_FONT := Color(0.55, 0.58, 0.64, 0.85)

## get_dir_name() 缺失 / 返回空时的方向符号回退（0=北 1=东 2=南 3=西）。
const DIR_SYMBOLS := {0: "↑", 1: "→", 2: "↓", 3: "←"}

# ---- 外部引用 ----
var _controller = null

# ---- 节点引用 ----
var _built: bool = false
var _root: Control = null
var _bottom_margin: MarginContainer = null
var _bottom_col: VBoxContainer = null
var _center_row: HBoxContainer = null
var _panel: PanelContainer = null
var _content_box: VBoxContainer = null
var _tool_scroll: ScrollContainer = null
var _tool_row: HBoxContainer = null
var _action_flow: HFlowContainer = null

var _tool_buttons: Dictionary = {}
var _tool_group: ButtonGroup = null
var _empty_tool_label: Label = null
var _rotate_btn: Button = null
var _add_floor_btn: Button = null
var _expand_btn: Button = null

# ---- 运行状态 ----
var _tool_sig: String = ""
var _fallback_tool_id: String = ""
var _refresh_accum: float = 0.0
var _last_viewport_size: Vector2 = Vector2.ZERO
var _tool_total_w: float = 0.0
var _action_total_w: float = 0.0
var _vp_connected: Viewport = null

# ---- 样式（代码生成，跨重建复用）----
var _style_panel: StyleBoxFlat = null
var _style_btn_normal: StyleBoxFlat = null
var _style_btn_hover: StyleBoxFlat = null
var _style_btn_down: StyleBoxFlat = null
var _style_btn_active: StyleBoxFlat = null
var _style_btn_active_hover: StyleBoxFlat = null
var _style_btn_disabled: StyleBoxFlat = null
var _style_scroll_bg: StyleBoxFlat = null
var _style_scroll_grab: StyleBoxFlat = null
var _style_scroll_grab_hl: StyleBoxFlat = null


# ============================================================================
# 公开接口
# ============================================================================

func setup(controller) -> void:
	_controller = controller
	_fallback_tool_id = ""
	_refresh_accum = 0.0
	_last_viewport_size = Vector2.ZERO
	_teardown_ui()
	_init_styles()
	_build_ui()
	_built = true
	set_process(true)
	_sync_state()
	if is_inside_tree():
		_ensure_viewport_connected()
	else:
		_update_layout()


## 可选：外部在布局 / 事件变化后立即同步一次显示（不重建界面）。
func refresh() -> void:
	if not _built:
		return
	_refresh_accum = 0.0
	_check_viewport()
	_sync_state()


# ============================================================================
# 生命周期
# ============================================================================

func _ready() -> void:
	set_process(true)
	if _built:
		_ensure_viewport_connected()
		_sync_state()


func _process(delta: float) -> void:
	if not _built:
		return
	_refresh_accum += delta
	if _refresh_accum < REFRESH_INTERVAL:
		return
	_refresh_accum = 0.0
	_check_viewport()
	_sync_state()


# ============================================================================
# 界面构建
# ============================================================================

func _build_ui() -> void:
	layer = LAYER_INDEX

	# 全屏根节点仅用于锚定，不接受鼠标（面板外的点击穿透到 3D 场景）。
	_root = Control.new()
	_root.name = "BuildToolbarRoot"
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(_root)

	_bottom_margin = MarginContainer.new()
	_bottom_margin.name = "BottomMargin"
	_bottom_margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_bottom_margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_bottom_margin.add_theme_constant_override("margin_left", int(MARGIN_H))
	_bottom_margin.add_theme_constant_override("margin_right", int(MARGIN_H))
	_bottom_margin.add_theme_constant_override("margin_top", int(MARGIN_TOP))
	_bottom_margin.add_theme_constant_override("margin_bottom", int(BOTTOM_CLEARANCE))
	_root.add_child(_bottom_margin)

	_bottom_col = VBoxContainer.new()
	_bottom_col.name = "BottomColumn"
	_bottom_col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_bottom_col.alignment = BoxContainer.ALIGNMENT_END
	_bottom_col.add_theme_constant_override("separation", 0)
	_bottom_margin.add_child(_bottom_col)

	_center_row = HBoxContainer.new()
	_center_row.name = "CenterRow"
	_center_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_center_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_center_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_bottom_col.add_child(_center_row)

	_panel = PanelContainer.new()
	_panel.name = "ToolbarPanel"
	_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_panel.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_panel.size_flags_vertical = Control.SIZE_SHRINK_END
	_panel.add_theme_stylebox_override("panel", _style_panel)
	_center_row.add_child(_panel)

	_content_box = VBoxContainer.new()
	_content_box.name = "ContentBox"
	_content_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_content_box.add_theme_constant_override("separation", int(ROW_SEP))
	_panel.add_child(_content_box)

	_build_tool_row()
	_build_action_row()

	_tool_sig = JSON.stringify(_read_tools())


func _build_tool_row() -> void:
	_tool_scroll = ScrollContainer.new()
	_tool_scroll.name = "ToolScroll"
	_tool_scroll.mouse_filter = Control.MOUSE_FILTER_STOP
	_tool_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	_tool_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_tool_scroll.follow_focus = false
	_tool_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tool_scroll.custom_minimum_size = Vector2(MIN_CONTENT_W, BTN_H + 2.0)
	_content_box.add_child(_tool_scroll)
	_style_scrollbar()

	_tool_row = HBoxContainer.new()
	_tool_row.name = "ToolRow"
	_tool_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tool_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_tool_row.add_theme_constant_override("separation", int(TOOL_SEP))
	_tool_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tool_scroll.add_child(_tool_row)

	_rebuild_tool_buttons(_read_tools())


func _build_action_row() -> void:
	_action_flow = HFlowContainer.new()
	_action_flow.name = "ActionFlow"
	_action_flow.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_action_flow.alignment = FlowContainer.ALIGNMENT_CENTER
	_action_flow.add_theme_constant_override("h_separation", int(ACTION_SEP))
	_action_flow.add_theme_constant_override("v_separation", int(ACTION_SEP))
	_action_flow.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_box.add_child(_action_flow)

	# 旋转：显示「旋转 <方向符号>」，文本由 _sync_state 按 get_dir_name / get_dir 同步。
	var rotate_text: String = _read_rotate_text()
	_rotate_btn = _make_button(rotate_text, _estimate_action_width(rotate_text, ROTATE_MIN_W), ACTION_FONT_SIZE)
	_rotate_btn.name = "RotateButton"
	_rotate_btn.tooltip_text = "旋转当前工具方向"
	_style_action_button(_rotate_btn, COL_CYAN)
	_rotate_btn.pressed.connect(_on_rotate_pressed)
	_apply_enabled(_rotate_btn, _has_method("rotate"))
	_action_flow.add_child(_rotate_btn)

	_add_floor_btn = _make_button(ADD_FLOOR_TEXT, _estimate_action_width(ADD_FLOOR_TEXT), ACTION_FONT_SIZE)
	_add_floor_btn.name = "AddFloorButton"
	_add_floor_btn.tooltip_text = "新增一层楼"
	_style_action_button(_add_floor_btn, COL_GOLD)
	_add_floor_btn.pressed.connect(_on_add_floor_pressed)
	_apply_enabled(_add_floor_btn, _has_method("add_floor"))
	_action_flow.add_child(_add_floor_btn)

	_expand_btn = _make_button(EXPAND_FLOOR_TEXT, _estimate_action_width(EXPAND_FLOOR_TEXT), ACTION_FONT_SIZE)
	_expand_btn.name = "ExpandFloorButton"
	_expand_btn.tooltip_text = "扩大当前楼层面积"
	_style_action_button(_expand_btn, COL_GOLD)
	_expand_btn.pressed.connect(_on_expand_floor_pressed)
	_apply_enabled(_expand_btn, _has_method("expand_floor"))
	_action_flow.add_child(_expand_btn)


func _rebuild_tool_buttons(tools: Array) -> void:
	if _tool_row == null or not is_instance_valid(_tool_row):
		return
	for c in _tool_row.get_children():
		_tool_row.remove_child(c)
		c.queue_free()
	_tool_buttons.clear()
	_empty_tool_label = null
	_tool_group = ButtonGroup.new()
	_tool_group.allow_unpress = false

	var can_select: bool = _has_method("select_tool")

	if tools.is_empty():
		_empty_tool_label = _make_label(PLACEHOLDER_TEXT, 13, COL_DIM)
		_empty_tool_label.name = "NoToolsLabel"
		_empty_tool_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_empty_tool_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		_empty_tool_label.custom_minimum_size = Vector2(
			ceil(_measure_text_w(PLACEHOLDER_TEXT, 13) + 16.0), BTN_H)
		_tool_row.add_child(_empty_tool_label)
		return

	var index: int = 0
	for tool in tools:
		if not (tool is Dictionary):
			continue
		var item: Dictionary = tool
		var tool_id: String = String(item.get("id", ""))
		var tool_name: String = String(item.get("name", ""))
		if tool_id == "":
			continue
		if tool_name == "":
			tool_name = tool_id

		var btn: Button = _make_button(tool_name, _estimate_tool_width(tool_name), TOOL_FONT_SIZE)
		btn.name = "Tool_%d_%s" % [index, _sanitize_node_name(tool_id)]
		btn.toggle_mode = true
		btn.button_group = _tool_group
		btn.tooltip_text = "选择：%s" % tool_name
		_style_tool_button(btn)
		_apply_enabled(btn, can_select)
		btn.pressed.connect(_on_tool_pressed.bind(tool_id))
		_tool_row.add_child(btn)
		_tool_buttons[tool_id] = btn
		index += 1


func _make_button(text: String, width: float, font_size: int) -> Button:
	var btn := Button.new()
	btn.text = text
	btn.focus_mode = Control.FOCUS_NONE
	btn.mouse_filter = Control.MOUSE_FILTER_STOP
	btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	btn.custom_minimum_size = Vector2(width, BTN_H)
	btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	btn.clip_text = false
	btn.add_theme_font_size_override("font_size", font_size)
	return btn


func _make_label(text: String, font_size: int, color: Color) -> Label:
	var l := Label.new()
	l.text = text
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_color_override("font_color", color)
	return l


func _style_scrollbar() -> void:
	if _tool_scroll == null:
		return
	var bar := _tool_scroll.get_h_scroll_bar()
	if bar == null:
		return
	bar.custom_minimum_size = Vector2(0.0, SCROLLBAR_H)
	bar.add_theme_stylebox_override("scroll", _style_scroll_bg)
	bar.add_theme_stylebox_override("scroll_focus", _style_scroll_bg)
	bar.add_theme_stylebox_override("grabber", _style_scroll_grab)
	bar.add_theme_stylebox_override("grabber_highlight", _style_scroll_grab_hl)
	bar.add_theme_stylebox_override("grabber_pressed", _style_scroll_grab_hl)


func _style_tool_button(btn: Button) -> void:
	btn.add_theme_stylebox_override("normal", _style_btn_normal)
	btn.add_theme_stylebox_override("hover", _style_btn_hover)
	btn.add_theme_stylebox_override("pressed", _style_btn_active)
	btn.add_theme_stylebox_override("hover_pressed", _style_btn_active_hover)
	btn.add_theme_stylebox_override("disabled", _style_btn_disabled)
	btn.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	btn.add_theme_color_override("font_color", COL_TEXT)
	btn.add_theme_color_override("font_hover_color", COL_WHITE)
	btn.add_theme_color_override("font_focus_color", COL_TEXT)
	btn.add_theme_color_override("font_pressed_color", COL_ACTIVE_FONT)
	btn.add_theme_color_override("font_hover_pressed_color", COL_ACTIVE_FONT)
	btn.add_theme_color_override("font_disabled_color", COL_DISABLED_FONT)


func _style_action_button(btn: Button, accent: Color) -> void:
	btn.add_theme_stylebox_override("normal", _style_btn_normal)
	btn.add_theme_stylebox_override("hover", _style_btn_hover)
	btn.add_theme_stylebox_override("pressed", _style_btn_down)
	btn.add_theme_stylebox_override("hover_pressed", _style_btn_hover)
	btn.add_theme_stylebox_override("disabled", _style_btn_disabled)
	btn.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	btn.add_theme_color_override("font_color", accent)
	btn.add_theme_color_override("font_hover_color", COL_WHITE)
	btn.add_theme_color_override("font_focus_color", accent)
	btn.add_theme_color_override("font_pressed_color", COL_WHITE)
	btn.add_theme_color_override("font_hover_pressed_color", COL_WHITE)
	btn.add_theme_color_override("font_disabled_color", COL_DISABLED_FONT)


# ============================================================================
# 样式初始化（程序化 StyleBoxFlat）
# ============================================================================

func _init_styles() -> void:
	if _style_panel != null:
		return

	_style_panel = _make_panel_style(
		Color(0.07, 0.08, 0.11, 0.93), Color(1.0, 0.80, 0.45, 0.30),
		10, PANEL_PAD_H, PANEL_PAD_V)
	_style_panel.border_width_bottom = 2
	_style_panel.shadow_color = Color(0.0, 0.0, 0.0, 0.30)
	_style_panel.shadow_size = 4
	_style_panel.shadow_offset = Vector2(0, 2)

	_style_btn_normal = _make_panel_style(
		Color(0.14, 0.16, 0.22, 0.97), Color(1.0, 1.0, 1.0, 0.12), 7, 11, 5)
	_style_btn_hover = _make_panel_style(
		Color(0.23, 0.27, 0.36, 1.0), Color(1.0, 1.0, 1.0, 0.34), 7, 11, 5)
	_style_btn_down = _make_panel_style(
		Color(0.28, 0.34, 0.46, 1.0), Color(0.72, 0.86, 1.0, 0.55), 7, 11, 5)
	_style_btn_active = _make_panel_style(
		Color(1.0, 0.72, 0.28, 1.0), Color(1.0, 0.92, 0.68, 1.0), 7, 11, 5)
	_style_btn_active_hover = _make_panel_style(
		Color(1.0, 0.78, 0.38, 1.0), Color(1.0, 0.96, 0.80, 1.0), 7, 11, 5)
	_style_btn_disabled = _make_panel_style(
		Color(0.11, 0.12, 0.15, 0.72), Color(1.0, 1.0, 1.0, 0.06), 7, 11, 5)

	_style_scroll_bg = _make_panel_style(Color(1.0, 1.0, 1.0, 0.07), Color(0.0, 0.0, 0.0, 0.0), 4, 0, 0)
	_style_scroll_grab = _make_panel_style(Color(0.90, 0.78, 0.52, 0.80), Color(0.0, 0.0, 0.0, 0.0), 4, 0, 0)
	_style_scroll_grab_hl = _make_panel_style(Color(1.0, 0.86, 0.58, 0.95), Color(0.0, 0.0, 0.0, 0.0), 4, 0, 0)
	for sb in [_style_scroll_bg, _style_scroll_grab, _style_scroll_grab_hl]:
		(sb as StyleBoxFlat).set_border_width_all(0)


func _make_panel_style(bg: Color, border: Color, radius: int, pad_h: int, pad_v: int) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(radius)
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v)
	sb.content_margin_bottom = float(pad_v)
	sb.anti_aliasing = true
	return sb


# ============================================================================
# 自适应布局
# ============================================================================

func _ensure_viewport_connected() -> void:
	if not is_inside_tree():
		return
	var vp := get_viewport()
	if vp == null:
		return
	if _vp_connected != null and is_instance_valid(_vp_connected) and _vp_connected != vp:
		if _vp_connected.size_changed.is_connected(_on_viewport_resized):
			_vp_connected.size_changed.disconnect(_on_viewport_resized)
		_vp_connected = null
	if _vp_connected != vp:
		_vp_connected = vp
		if not vp.size_changed.is_connected(_on_viewport_resized):
			vp.size_changed.connect(_on_viewport_resized)
	_on_viewport_resized()


func _on_viewport_resized() -> void:
	if _built:
		_update_layout()


func _check_viewport() -> void:
	var now := _get_viewport_size()
	if now != _last_viewport_size:
		_update_layout()


func _get_viewport_size() -> Vector2:
	if is_inside_tree():
		var vp := get_viewport()
		if vp != null:
			var s: Vector2 = vp.get_visible_rect().size
			if s.x > 1.0 and s.y > 1.0:
				return s
	return FALLBACK_VIEWPORT


func _update_layout() -> void:
	if not _built or _panel == null or not is_instance_valid(_panel):
		return
	if _root == null or not is_instance_valid(_root):
		return

	var vp_size: Vector2 = _get_viewport_size()
	_last_viewport_size = vp_size
	_recompute_widths()

	# 内容宽度：随按钮实际宽度收缩（紧凑），最多占视口宽度减去两侧边距与面板内边距。
	var available_w: float = maxf(120.0, vp_size.x - 2.0 * MARGIN_H)
	var max_content_w: float = minf(MAX_CONTENT_W, available_w - 2.0 * float(PANEL_PAD_H))
	max_content_w = maxf(max_content_w, 96.0)
	var min_content_w: float = minf(MIN_CONTENT_W, max_content_w)
	var desired_w: float = maxf(_tool_total_w, _action_total_w)
	var content_w: float = clampf(ceil(desired_w), min_content_w, max_content_w)

	_panel.custom_minimum_size.x = content_w + 2.0 * float(PANEL_PAD_H)

	if _tool_scroll != null and is_instance_valid(_tool_scroll):
		var overflow: bool = _tool_total_w > content_w + 0.5
		var sb_h: float = SCROLLBAR_H
		if _tool_scroll.is_inside_tree():
			var hbar := _tool_scroll.get_h_scroll_bar()
			if hbar != null:
				sb_h = maxf(SCROLLBAR_H, hbar.get_combined_minimum_size().y)
		var scroll_h: float = BTN_H + 2.0
		if overflow:
			scroll_h += sb_h + 4.0
		_tool_scroll.custom_minimum_size = Vector2(content_w, scroll_h)
		var max_scroll: int = int(maxf(0.0, _tool_total_w - content_w))
		if not overflow:
			_tool_scroll.scroll_horizontal = 0
		elif _tool_scroll.scroll_horizontal > max_scroll + 1:
			_tool_scroll.scroll_horizontal = max_scroll


func _recompute_widths() -> void:
	_tool_total_w = 0.0
	var tool_count: int = 0
	for id in _tool_buttons.keys():
		var btn: Button = _tool_buttons[id]
		if btn != null and is_instance_valid(btn):
			_tool_total_w += _button_width(btn)
			tool_count += 1
	if tool_count == 0 and _empty_tool_label != null and is_instance_valid(_empty_tool_label):
		_tool_total_w = _button_width(_empty_tool_label)
		tool_count = 1
	if tool_count > 1:
		_tool_total_w += TOOL_SEP * float(tool_count - 1)

	_action_total_w = 0.0
	var action_count: int = 0
	for b in [_rotate_btn, _add_floor_btn, _expand_btn]:
		if b != null and is_instance_valid(b):
			_action_total_w += _button_width(b)
			action_count += 1
	if action_count > 1:
		_action_total_w += ACTION_SEP * float(action_count - 1)


func _button_width(ctrl: Control) -> float:
	var w: float = ctrl.custom_minimum_size.x
	var combined: float = ctrl.get_combined_minimum_size().x
	if combined > w:
		w = combined
	return w


# ============================================================================
# 状态同步
# ============================================================================

func _sync_state() -> void:
	if not _built or _panel == null or not is_instance_valid(_panel):
		return
	_refresh_tools_if_changed()
	_apply_tool_highlight(_read_tool_id())
	_sync_rotate_text()
	_update_enabled_states()


func _refresh_tools_if_changed() -> void:
	var tools: Array = _read_tools()
	var sig: String = JSON.stringify(tools)
	if sig == _tool_sig:
		return
	_tool_sig = sig
	_rebuild_tool_buttons(tools)
	_update_layout()


func _apply_tool_highlight(active_id: String) -> void:
	for id in _tool_buttons.keys():
		var btn: Button = _tool_buttons[id]
		if btn == null or not is_instance_valid(btn):
			continue
		var want: bool = String(id) == active_id
		if btn.button_pressed != want:
			btn.set_pressed_no_signal(want)


func _sync_rotate_text() -> void:
	if _rotate_btn == null or not is_instance_valid(_rotate_btn):
		return
	var text: String = _read_rotate_text()
	if _rotate_btn.text == text:
		return
	_rotate_btn.text = text
	_rotate_btn.custom_minimum_size.x = _estimate_action_width(text, ROTATE_MIN_W)
	_update_layout()


func _update_enabled_states() -> void:
	var can_select: bool = _has_method("select_tool")
	for id in _tool_buttons.keys():
		var btn: Button = _tool_buttons[id]
		if btn != null and is_instance_valid(btn):
			_apply_enabled(btn, can_select)
	_apply_enabled(_rotate_btn, _has_method("rotate"))
	_apply_enabled(_add_floor_btn, _has_method("add_floor"))
	_apply_enabled(_expand_btn, _has_method("expand_floor"))


func _apply_enabled(btn: Button, enabled: bool) -> void:
	if btn == null or not is_instance_valid(btn):
		return
	if btn.disabled == not enabled:
		return
	btn.disabled = not enabled
	btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND if enabled else Control.CURSOR_ARROW


# ============================================================================
# 交互回调
# ============================================================================

func _on_tool_pressed(tool_id: String) -> void:
	if not _has_method("select_tool"):
		return
	_fallback_tool_id = tool_id
	_controller.call("select_tool", tool_id)
	_sync_state()


func _on_rotate_pressed() -> void:
	if _has_method("rotate"):
		_controller.call("rotate")
	_sync_state()


func _on_add_floor_pressed() -> void:
	if _has_method("add_floor"):
		_controller.call("add_floor")
	_sync_state()


func _on_expand_floor_pressed() -> void:
	if _has_method("expand_floor"):
		_controller.call("expand_floor")
	_sync_state()


# ============================================================================
# controller 读取（全部 null / has_method / 类型防护）
# ============================================================================

func _alive(obj) -> bool:
	if obj == null:
		return false
	if obj is Object:
		return is_instance_valid(obj)
	return false


func _has_method(method: String) -> bool:
	return _alive(_controller) and _controller.has_method(method)


func _read_tools() -> Array:
	var out: Array = []
	if not _has_method("get_tools"):
		return out
	var raw = _controller.call("get_tools")
	if not (raw is Array):
		return out
	var seen: Dictionary = {}
	for item in raw:
		if not (item is Dictionary):
			continue
		var d: Dictionary = item
		var id: String = _as_string(d.get("id", ""))
		id = id.strip_edges()
		if id == "" or seen.has(id):
			continue
		var nm: String = _as_string(d.get("name", "")).strip_edges()
		if nm == "":
			nm = id
		seen[id] = true
		out.append({"id": id, "name": nm})
	return out


func _read_tool_id() -> String:
	if _has_method("get_tool_id"):
		var v = _controller.call("get_tool_id")
		if v is String or v is StringName:
			return String(v)
		return ""
	return _fallback_tool_id


func _read_rotate_text() -> String:
	var dir_text: String = ""
	if _has_method("get_dir_name"):
		var v = _controller.call("get_dir_name")
		if v is String or v is StringName:
			dir_text = String(v).strip_edges()
	if dir_text == "" and _has_method("get_dir"):
		var d = _controller.call("get_dir")
		if d is int or d is float:
			dir_text = String(DIR_SYMBOLS.get(int(round(float(d))), ""))
	if dir_text == "":
		return ROTATE_PREFIX
	return "%s %s" % [ROTATE_PREFIX, dir_text]


func _as_string(v) -> String:
	if v is String:
		return String(v)
	if v is StringName:
		return String(v)
	return ""


# ============================================================================
# 文本测量与杂项
# ============================================================================

func _measure_text_w(text: String, font_size: int) -> float:
	var w: float = 0.0
	var fs: float = float(font_size)
	for i in range(text.length()):
		var code: int = text.unicode_at(i)
		if code >= 0x2E80:
			w += fs * 1.02      # CJK / 全角
		elif code >= 0x2000:
			w += fs * 0.9       # 箭头、省略号等符号
		elif code == 32:
			w += fs * 0.35      # 空格
		else:
			w += fs * 0.64      # ASCII / 半角
	return w


func _estimate_tool_width(text: String) -> float:
	return clampf(ceil(_measure_text_w(text, TOOL_FONT_SIZE) + 28.0), TOOL_MIN_W, 190.0)


func _estimate_action_width(text: String, min_w: float = ACTION_MIN_W) -> float:
	return clampf(ceil(_measure_text_w(text, ACTION_FONT_SIZE) + 30.0), min_w, 220.0)


func _sanitize_node_name(raw: String) -> String:
	var out: String = ""
	for i in range(raw.length()):
		var ch: String = raw.substr(i, 1)
		var is_ok: bool = (ch >= "a" and ch <= "z") or (ch >= "A" and ch <= "Z") \
			or (ch >= "0" and ch <= "9") or ch == "_" or ch == "-"
		out += ch if is_ok else "_"
	if out == "":
		out = "tool"
	return out


func _teardown_ui() -> void:
	_built = false
	if _root != null and is_instance_valid(_root):
		if _root.get_parent() != null:
			_root.get_parent().remove_child(_root)
		_root.queue_free()
	_root = null
	_bottom_margin = null
	_bottom_col = null
	_center_row = null
	_panel = null
	_content_box = null
	_tool_scroll = null
	_tool_row = null
	_action_flow = null
	_tool_buttons.clear()
	_tool_group = null
	_empty_tool_label = null
	_rotate_btn = null
	_add_floor_btn = null
	_expand_btn = null
	_tool_sig = ""
	_tool_total_w = 0.0
	_action_total_w = 0.0
	_last_viewport_size = Vector2.ZERO
