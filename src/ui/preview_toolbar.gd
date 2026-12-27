extends CanvasLayer
## 传送带演示场景（belt_preview）的建造工具栏 UI。
##
## 作用：把全部可建造物体按分类做成可点击按钮，按钮上同时标出键盘快捷键；点击按钮与按键盘走同一个
## belt_preview.select_tool(id)，按钮高亮实时跟随键盘选择。分类（物流 / 生产 / 零售 / 交通 / 建筑 / 其他）
## 以页签形式排在工具行上方：点击页签切换显示该分类的工具按钮；用快捷键选到别的分类的工具时自动切到对应页签。
## 底部动作行提供旋转、切换店铺类型、购买 NPC、调试自由视角（V）、鸟瞰/楼层俯视（F）、切层（Q/E）、暂停（空格）。
##
## 结构：CanvasLayer（本节点，预制体 src/prefabs/ui/preview_toolbar.tscn）→ Root(Control) →
##   StatusPanel（左上：当前工具 / 方向 / 楼层 / 视角 / 操作提示）
##   BottomPanel（底部居中：CategoryFlow 分类页签 + ToolPages 当前分类的工具按钮 + ActionFlow 动作按钮）
## 只有面板本身拦截鼠标；根 Control 为 IGNORE，面板外点击穿透到 3D 场景。

const REFRESH_INTERVAL := 0.08

const COL_TEXT := Color(0.94, 0.95, 0.98, 1.0)
const COL_DIM := Color(0.68, 0.72, 0.80, 1.0)
const COL_ACCENT := Color(1.0, 0.78, 0.36, 1.0)
const COL_CYAN := Color(0.62, 0.88, 1.0, 1.0)
const COL_ACTIVE_FONT := Color(0.12, 0.07, 0.01, 1.0)
const COL_WHITE := Color(1.0, 1.0, 1.0, 1.0)
const COL_PANEL_BG := Color(0.07, 0.08, 0.11, 0.92)
const COL_PANEL_BORDER := Color(1.0, 0.80, 0.45, 0.30)
const COL_BTN_BG := Color(0.14, 0.16, 0.22, 0.97)
const COL_BTN_HOVER := Color(0.23, 0.27, 0.36, 1.0)
const COL_BTN_ACTIVE := Color(1.0, 0.72, 0.28, 1.0)
const COL_BTN_FREE := Color(0.28, 0.62, 0.92, 1.0)

const FALLBACK_VIEWPORT := Vector2(1280.0, 720.0)

var _controller = null
var _built: bool = false
var _root: Control = null
var _status_panel: PanelContainer = null
var _status_label: Label = null
var _view_label: Label = null
var _help_label: Label = null
var _bottom_panel: PanelContainer = null
var _category_flow: HFlowContainer = null
var _tool_pages_box: VBoxContainer = null
var _tool_pages: Dictionary = {}        # 分类 id -> HFlowContainer（该分类的工具按钮页）
var _category_buttons: Dictionary = {}  # 分类 id -> Button（页签）
var _category_group: ButtonGroup = null
var _tool_cat_of: Dictionary = {}       # 工具 id -> 分类 id
var _active_category: String = ""
var _last_synced_tool: String = ""
var _action_flow: HFlowContainer = null
var _tool_buttons: Dictionary = {}
var _action_buttons: Dictionary = {}
var _tool_group: ButtonGroup = null
var _refresh_accum: float = 0.0
var _last_vp_size: Vector2 = Vector2.ZERO

var _style_panel: StyleBoxFlat = null
var _style_btn_normal: StyleBoxFlat = null
var _style_btn_hover: StyleBoxFlat = null
var _style_btn_active: StyleBoxFlat = null
var _style_btn_free: StyleBoxFlat = null

# ============================================================================
# 公开接口
# ============================================================================

func setup(controller) -> void:
	_controller = controller
	_teardown()
	_init_styles()
	_build_ui()
	_built = true
	set_process(true)
	refresh()

func refresh() -> void:
	if not _built:
		return
	_sync_state()

## 屏幕坐标是否落在 UI 面板上（belt_preview 的 _input 在 GUI 之前执行，用它避免点到 UI 时误操作 3D 场景）。
func contains_screen_point(pos: Vector2) -> bool:
	if not _built:
		return false
	for p in [_status_panel, _bottom_panel]:
		if p != null and is_instance_valid(p) and p.visible and (p as Control).get_global_rect().has_point(pos):
			return true
	return false

func get_tool_button(tool_id: String) -> Button:
	return _tool_buttons.get(tool_id, null) as Button

func get_action_button(action_id: String) -> Button:
	return _action_buttons.get(action_id, null) as Button

func get_tool_button_ids() -> Array:
	return _tool_buttons.keys()

func get_category_button(category_id: String) -> Button:
	return _category_buttons.get(category_id, null) as Button

func get_category_button_ids() -> Array:
	return _category_buttons.keys()

func get_active_category() -> String:
	return _active_category

## 测试/脚本用：模拟点击分类页签。
func press_category(category_id: String) -> bool:
	var btn := get_category_button(category_id)
	if btn == null:
		return false
	btn.emit_signal("pressed")
	return true

func get_action_button_ids() -> Array:
	return _action_buttons.keys()

func get_status_text() -> String:
	return _status_label.text if _status_label != null else ""

func get_view_text() -> String:
	return _view_label.text if _view_label != null else ""

func get_help_text() -> String:
	return _help_label.text if _help_label != null else ""

## 测试/脚本用：模拟点击工具按钮。
func press_tool(tool_id: String) -> bool:
	var btn := get_tool_button(tool_id)
	if btn == null:
		return false
	btn.emit_signal("pressed")
	return true

## 测试/脚本用：模拟点击动作按钮（rotate / shop_cycle / free_cam / view_toggle / floor_up / floor_down / pause）。
func press_action(action_id: String) -> bool:
	var btn := get_action_button(action_id)
	if btn == null:
		return false
	btn.emit_signal("pressed")
	return true

# ============================================================================
# 生命周期
# ============================================================================

func _ready() -> void:
	set_process(true)
	if _built:
		refresh()

func _process(delta: float) -> void:
	if not _built:
		return
	var vp_size := _viewport_size()
	if vp_size != _last_vp_size:
		_update_layout()
	_refresh_accum += delta
	if _refresh_accum < REFRESH_INTERVAL:
		return
	_refresh_accum = 0.0
	_sync_state()

func _viewport_size() -> Vector2:
	if is_inside_tree():
		var vp := get_viewport()
		if vp != null:
			var sz := vp.get_visible_rect().size
			if sz.x > 1.0 and sz.y > 1.0:
				return sz
	return FALLBACK_VIEWPORT

## 底部工具栏宽度跟随视口：给 HFlowContainer 一个明确宽度，按钮才会横向排列、按需换行（而不是缩成一列）。
func _update_layout() -> void:
	var vp_size := _viewport_size()
	_last_vp_size = vp_size
	var panel_w: float = clampf(vp_size.x - 24.0, 360.0, 1120.0)
	if _bottom_panel != null and is_instance_valid(_bottom_panel):
		_bottom_panel.custom_minimum_size = Vector2(panel_w, 0.0)
	if _status_panel != null and is_instance_valid(_status_panel):
		_status_panel.custom_minimum_size.x = minf(620.0, vp_size.x - 24.0)

func _teardown() -> void:
	_built = false
	_tool_buttons.clear()
	_action_buttons.clear()
	if _root != null and is_instance_valid(_root):
		remove_child(_root)
		_root.queue_free()
	_root = null
	_status_panel = null
	_bottom_panel = null
	_status_label = null
	_view_label = null
	_help_label = null
	_category_flow = null
	_tool_pages_box = null
	_tool_pages.clear()
	_category_buttons.clear()
	_category_group = null
	_tool_cat_of.clear()
	_active_category = ""
	_last_synced_tool = ""
	_action_flow = null
	_tool_group = null

# ============================================================================
# 界面构建
# ============================================================================

func _init_styles() -> void:
	if _style_panel != null:
		return
	_style_panel = _panel_style(COL_PANEL_BG, COL_PANEL_BORDER, 10, 12, 8)
	_style_btn_normal = _panel_style(COL_BTN_BG, Color(1, 1, 1, 0.12), 7, 10, 5)
	_style_btn_hover = _panel_style(COL_BTN_HOVER, Color(1, 1, 1, 0.34), 7, 10, 5)
	_style_btn_active = _panel_style(COL_BTN_ACTIVE, Color(1.0, 0.92, 0.68, 1.0), 7, 10, 5)
	_style_btn_free = _panel_style(COL_BTN_FREE, Color(0.82, 0.94, 1.0, 0.9), 7, 10, 5)

func _panel_style(bg: Color, border: Color, radius: int, pad_h: int, pad_v: int) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(radius)
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v)
	sb.content_margin_bottom = float(pad_v)
	return sb

func _build_ui() -> void:
	_root = Control.new()
	_root.name = "Root"
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(_root)

	# ---- 左上状态面板 ----
	_status_panel = PanelContainer.new()
	_status_panel.name = "StatusPanel"
	_status_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_status_panel.add_theme_stylebox_override("panel", _style_panel)
	_status_panel.position = Vector2(12.0, 10.0)
	_root.add_child(_status_panel)

	var status_box := VBoxContainer.new()
	status_box.name = "StatusBox"
	status_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	status_box.add_theme_constant_override("separation", 2)
	_status_panel.add_child(status_box)

	_status_label = _make_label("当前工具：—", 14, COL_ACCENT)
	_status_label.name = "StatusLabel"
	status_box.add_child(_status_label)
	_view_label = _make_label("", 13, COL_CYAN)
	_view_label.name = "ViewLabel"
	status_box.add_child(_view_label)
	_help_label = _make_label("", 12, COL_DIM)
	_help_label.name = "HelpLabel"
	status_box.add_child(_help_label)

	# ---- 底部工具栏面板 ----
	var bottom_margin := MarginContainer.new()
	bottom_margin.name = "BottomMargin"
	bottom_margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bottom_margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bottom_margin.add_theme_constant_override("margin_left", 12)
	bottom_margin.add_theme_constant_override("margin_right", 12)
	bottom_margin.add_theme_constant_override("margin_top", 8)
	bottom_margin.add_theme_constant_override("margin_bottom", 10)
	_root.add_child(bottom_margin)

	var bottom_col := VBoxContainer.new()
	bottom_col.name = "BottomColumn"
	bottom_col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bottom_col.alignment = BoxContainer.ALIGNMENT_END
	bottom_margin.add_child(bottom_col)

	var center_row := HBoxContainer.new()
	center_row.name = "CenterRow"
	center_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	center_row.alignment = BoxContainer.ALIGNMENT_CENTER
	center_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bottom_col.add_child(center_row)

	_bottom_panel = PanelContainer.new()
	_bottom_panel.name = "ToolbarPanel"
	_bottom_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_bottom_panel.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_bottom_panel.add_theme_stylebox_override("panel", _style_panel)
	center_row.add_child(_bottom_panel)

	var content := VBoxContainer.new()
	content.name = "ContentBox"
	content.mouse_filter = Control.MOUSE_FILTER_IGNORE
	content.add_theme_constant_override("separation", 6)
	_bottom_panel.add_child(content)

	_category_flow = HFlowContainer.new()
	_category_flow.name = "CategoryFlow"
	_category_flow.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_category_flow.alignment = FlowContainer.ALIGNMENT_CENTER
	_category_flow.add_theme_constant_override("h_separation", 4)
	_category_flow.add_theme_constant_override("v_separation", 4)
	_category_flow.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content.add_child(_category_flow)

	_tool_pages_box = VBoxContainer.new()
	_tool_pages_box.name = "ToolPages"
	_tool_pages_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tool_pages_box.add_theme_constant_override("separation", 5)
	content.add_child(_tool_pages_box)

	_action_flow = HFlowContainer.new()
	_action_flow.name = "ActionFlow"
	_action_flow.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_action_flow.alignment = FlowContainer.ALIGNMENT_CENTER
	_action_flow.add_theme_constant_override("h_separation", 5)
	_action_flow.add_theme_constant_override("v_separation", 5)
	_action_flow.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content.add_child(_action_flow)

	_build_tool_buttons()
	_build_action_buttons()
	_update_layout()

func _build_tool_buttons() -> void:
	_tool_group = ButtonGroup.new()
	_tool_group.allow_unpress = true
	_category_group = ButtonGroup.new()
	_category_group.allow_unpress = false
	var tools: Array = []
	if _controller != null and _controller.has_method("get_tools_for_ui"):
		var raw = _controller.call("get_tools_for_ui")
		if raw is Array:
			tools = raw
	var cats: Array = []
	if _controller != null and _controller.has_method("get_tool_categories_for_ui"):
		var rawc = _controller.call("get_tool_categories_for_ui")
		if rawc is Array:
			cats = rawc
	# 1) 分类页签 + 每个分类一页工具容器
	for c in cats:
		if not (c is Dictionary):
			continue
		var cid := String((c as Dictionary).get("id", ""))
		var cname := String((c as Dictionary).get("name", cid))
		if cid == "":
			continue
		var cbtn := _make_button(cname, 0.0, 12)
		cbtn.name = "Category_%s" % cid
		cbtn.toggle_mode = true
		cbtn.button_group = _category_group
		cbtn.tooltip_text = "分类：%s" % cname
		cbtn.pressed.connect(_on_category_pressed.bind(cid))
		_category_flow.add_child(cbtn)
		_category_buttons[cid] = cbtn
		var page := HFlowContainer.new()
		page.name = "ToolPage_%s" % cid
		page.mouse_filter = Control.MOUSE_FILTER_IGNORE
		page.alignment = FlowContainer.ALIGNMENT_CENTER
		page.add_theme_constant_override("h_separation", 5)
		page.add_theme_constant_override("v_separation", 5)
		page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		page.visible = false
		_tool_pages_box.add_child(page)
		_tool_pages[cid] = page
	# 2) 工具按钮放进所属分类页
	var fallback_cat := ""
	if not _tool_pages.is_empty():
		fallback_cat = String(_tool_pages.keys()[0])
	for t in tools:
		if not (t is Dictionary):
			continue
		var item: Dictionary = t
		var id := String(item.get("id", ""))
		var nm := String(item.get("name", id))
		var hk := String(item.get("hotkey", ""))
		if id == "":
			continue
		var cat := String(item.get("category", ""))
		if cat == "" or not _tool_pages.has(cat):
			cat = fallback_cat
		var text := nm if hk == "" else "%s [%s]" % [nm, hk]
		var btn := _make_button(text, 0.0, 13)
		btn.name = "Tool_%s" % id
		btn.toggle_mode = true
		btn.button_group = _tool_group
		btn.tooltip_text = "选择：%s（快捷键 %s）" % [nm, hk if hk != "" else "—"]
		btn.pressed.connect(_on_tool_pressed.bind(id))
		if _tool_pages.has(cat):
			(_tool_pages[cat] as HFlowContainer).add_child(btn)
			_tool_cat_of[id] = cat
		else:
			_tool_pages_box.add_child(btn)
		_tool_buttons[id] = btn
	# 3) 默认选中第一个分类页
	if not _tool_pages.is_empty():
		_set_active_category(String(_tool_pages.keys()[0]))

## 切换当前显示的分类页（只显示该分类的工具按钮，并高亮对应页签）。
func _set_active_category(category_id: String) -> void:
	if category_id == "" or not _tool_pages.has(category_id):
		return
	_active_category = category_id
	for cid in _tool_pages.keys():
		var page: HFlowContainer = _tool_pages[cid]
		if page != null and is_instance_valid(page):
			page.visible = String(cid) == category_id
	for cid2 in _category_buttons.keys():
		var cb: Button = _category_buttons[cid2]
		if cb != null and is_instance_valid(cb):
			var on: bool = String(cid2) == category_id
			cb.set_pressed_no_signal(on)
			cb.add_theme_color_override("font_color", COL_ACCENT if on else COL_DIM)

func _on_category_pressed(category_id: String) -> void:
	_set_active_category(category_id)
	refresh()

func _build_action_buttons() -> void:
	_add_action_button("rotate", "旋转 [R]", "旋转当前工具方向")
	_add_action_button("shop_cycle", "切换店铺 [T]", "在四种店铺之间循环切换")
	_add_action_button("buy_npc", "购买 NPC [P]", "购买一名会员顾客（默认购买成功；白班会立即光顾，每日发薪）")
	_add_action_button("walk_mode", "第一人称调试 [G]", "第一人称调试：WASD 行走 Shift 奔跑 鼠标拖拽转视角 滚轮缩放视野 电梯旁 Q/E 上下楼 G 退出")
	_add_action_button("free_cam", "自由视角 [V]", "调试自由视角：WASD 移动 Q/E 升降 右键拖拽转向 滚轮调速")
	_add_action_button("view_toggle", "鸟瞰/俯视 [F]", "切换鸟瞰与楼层俯视")
	_add_action_button("floor_down", "上一层 [Q]", "切换到上一楼层")
	_add_action_button("floor_up", "下一层 [E]", "切换到下一楼层")
	_add_action_button("pause", "暂停 [空格]", "暂停 / 继续模拟")

func _add_action_button(action_id: String, text: String, tip: String) -> void:
	var btn := _make_button(text, 0.0, 13)
	btn.name = "Action_%s" % action_id
	btn.tooltip_text = tip
	btn.pressed.connect(_on_action_pressed.bind(action_id))
	_action_flow.add_child(btn)
	_action_buttons[action_id] = btn

func _make_button(text: String, min_width: float, font_size: int) -> Button:
	var btn := Button.new()
	btn.text = text
	btn.focus_mode = Control.FOCUS_NONE
	btn.mouse_filter = Control.MOUSE_FILTER_STOP
	btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	btn.custom_minimum_size = Vector2(min_width, 30.0)
	btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	btn.add_theme_font_size_override("font_size", font_size)
	btn.add_theme_stylebox_override("normal", _style_btn_normal)
	btn.add_theme_stylebox_override("hover", _style_btn_hover)
	btn.add_theme_stylebox_override("pressed", _style_btn_active)
	btn.add_theme_stylebox_override("hover_pressed", _style_btn_active)
	btn.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	btn.add_theme_color_override("font_color", COL_TEXT)
	btn.add_theme_color_override("font_hover_color", COL_WHITE)
	btn.add_theme_color_override("font_pressed_color", COL_ACTIVE_FONT)
	btn.add_theme_color_override("font_hover_pressed_color", COL_ACTIVE_FONT)
	return btn

func _make_label(text: String, font_size: int, color: Color) -> Label:
	var l := Label.new()
	l.text = text
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_color_override("font_color", color)
	return l

# ============================================================================
# 交互
# ============================================================================

func _on_tool_pressed(tool_id: String) -> void:
	if _controller != null and _controller.has_method("select_tool"):
		_controller.call("select_tool", tool_id)
	refresh()

func _on_action_pressed(action_id: String) -> void:
	if _controller == null:
		return
	var mall = _mall()
	if action_id != "walk_mode" and action_id in ["free_cam", "view_toggle", "floor_down", "floor_up"]:
		if _controller.has_method("is_walk_mode") and bool(_controller.call("is_walk_mode")) and _controller.has_method("set_walk_mode"):
			_controller.call("set_walk_mode", false)
	match action_id:
		"walk_mode":
			if _controller.has_method("toggle_walk_mode"):
				_controller.call("toggle_walk_mode")
		"rotate":
			if _controller.has_method("rotate_tool"):
				_controller.call("rotate_tool")
		"shop_cycle":
			if _controller.has_method("cycle_shop_type"):
				_controller.call("cycle_shop_type")
		"buy_npc":
			if _controller.has_method("buy_npc"):
				_controller.call("buy_npc", "shopper")
		"free_cam":
			if mall != null and mall.has_method("toggle_free_camera"):
				mall.call("toggle_free_camera")
		"view_toggle":
			if mall != null and mall.has_method("get_view_mode") and mall.has_method("set_view_mode"):
				var mode := String(mall.call("get_view_mode"))
				mall.call("set_view_mode", "overview" if mode == "floor" else "floor")
		"floor_down":
			if mall != null and mall.has_method("get_floor_index") and mall.has_method("set_floor_index"):
				mall.call("set_floor_index", int(mall.call("get_floor_index")) - 1)
		"floor_up":
			if mall != null and mall.has_method("get_floor_index") and mall.has_method("set_floor_index"):
				mall.call("set_floor_index", int(mall.call("get_floor_index")) + 1)
		"pause":
			if _controller.has_method("is_paused") and _controller.has_method("set_paused"):
				_controller.call("set_paused", not bool(_controller.call("is_paused")))
	refresh()

func _mall():
	if _controller == null or not (_controller is Node):
		return null
	var n := (_controller as Node).get_node_or_null("MallMap")
	return n

# ============================================================================
# 状态同步
# ============================================================================

func _sync_state() -> void:
	if _controller == null:
		return
	var tool_id := ""
	if _controller.has_method("get_tool_id"):
		tool_id = String(_controller.call("get_tool_id"))
	var tool_name := ""
	if _controller.has_method("get_tool_name"):
		tool_name = String(_controller.call("get_tool_name"))
	var dir_name := "—"
	if _controller.has_method("get_tool_dir_name"):
		dir_name = String(_controller.call("get_tool_dir_name"))

	# 当前工具变了：自动切到该工具所属分类页（快捷键选到别的分类的工具时也能看到高亮）
	if tool_id != _last_synced_tool:
		_last_synced_tool = tool_id
		if tool_id != "" and _tool_cat_of.has(tool_id):
			_set_active_category(String(_tool_cat_of[tool_id]))

	# 工具按钮高亮跟随当前工具（键盘 / 按钮选择都会同步）。
	for id in _tool_buttons.keys():
		var btn: Button = _tool_buttons[id]
		if btn != null and is_instance_valid(btn):
			btn.set_pressed_no_signal(String(id) == tool_id)
			if String(id) == tool_id:
				btn.add_theme_color_override("font_color", COL_ACCENT)
			else:
				btn.add_theme_color_override("font_color", COL_TEXT)

	var status := "当前工具：—"
	if tool_id != "":
		status = "当前工具：%s  方向：%s" % [tool_name, dir_name]
		if _controller.has_method("get_bridge_span") and tool_id == "bridge_belt":
			status += "  跨越：%d 格" % int(_controller.call("get_bridge_span"))
	elif _controller.has_method("get_npc_status_text"):
		status = String(_controller.call("get_npc_status_text"))
	_status_label.text = status

	var floor_i := 0
	var floor_n := 1
	var view_mode := "floor"
	var mall = _mall()
	if mall != null:
		if mall.has_method("get_floor_index"):
			floor_i = int(mall.call("get_floor_index"))
		if mall.has_method("_max_floor_index"):
			floor_n = int(mall.call("_max_floor_index")) + 1
		if mall.has_method("get_view_mode"):
			view_mode = String(mall.call("get_view_mode"))
	if view_mode == "walk" and _controller.has_method("get_walker_floor"):
		floor_i = int(_controller.call("get_walker_floor"))
	var view_cn := "楼层俯视"
	if view_mode == "overview":
		view_cn = "鸟瞰"
	elif view_mode == "free":
		view_cn = "调试自由视角"
	elif view_mode == "walk":
		view_cn = "第一人称调试"
	var floor_txt := "%dF / %dF" % [floor_i + 1, floor_n]
	if view_mode == "walk" and floor_i >= floor_n:
		floor_txt = "楼顶"
	_view_label.text = "楼层：%s    视角：%s" % [floor_txt, view_cn]
	if view_mode == "walk" and _controller.has_method("get_walker_status"):
		_status_label.text = String(_controller.call("get_walker_status"))

	if view_mode == "walk":
		_help_label.text = "第一人称：WASD 移动  Shift 奔跑  左/右键拖拽转视角  滚轮缩放视野  电梯旁 Q 下楼 / E 上楼  G 退出"
	elif view_mode == "free":
		var spd := 1.0
		if mall != null and mall.has_method("get_free_speed_mul"):
			spd = float(mall.call("get_free_speed_mul"))
		_help_label.text = "自由视角：WASD 移动  Q/E 升降  Shift 加速  右键拖拽转向  滚轮调速(×%.2f)  V 返回" % spd
	else:
		_help_label.text = "左键放置/拖拽铺设  R 旋转  T 切店铺  P 购买NPC  [ / ] 跨带格数  Esc 取消  空格 暂停"

	# 动作按钮状态
	var rot_btn := get_action_button("rotate")
	if rot_btn != null:
		rot_btn.text = "旋转 [R] %s" % (dir_name if tool_id != "" else "—")
	var free_btn := get_action_button("free_cam")
	if free_btn != null:
		var is_free := view_mode == "free"
		free_btn.text = "退出自由视角 [V]" if is_free else "自由视角 [V]"
		free_btn.add_theme_stylebox_override("normal", _style_btn_free if is_free else _style_btn_normal)
		free_btn.add_theme_stylebox_override("hover", _style_btn_free if is_free else _style_btn_hover)
		free_btn.add_theme_color_override("font_color", COL_ACTIVE_FONT if is_free else COL_CYAN)
	var walk_btn := get_action_button("walk_mode")
	if walk_btn != null:
		var is_walk := view_mode == "walk"
		walk_btn.text = "退出调试 [G]" if is_walk else "第一人称调试 [G]"
		walk_btn.add_theme_stylebox_override("normal", _style_btn_free if is_walk else _style_btn_normal)
		walk_btn.add_theme_stylebox_override("hover", _style_btn_free if is_walk else _style_btn_hover)
		walk_btn.add_theme_color_override("font_color", COL_ACTIVE_FONT if is_walk else COL_CYAN)
	var pause_btn := get_action_button("pause")
	if pause_btn != null:
		var paused := false
		if _controller.has_method("is_paused"):
			paused = bool(_controller.call("is_paused"))
		pause_btn.text = "继续 [空格]" if paused else "暂停 [空格]"
