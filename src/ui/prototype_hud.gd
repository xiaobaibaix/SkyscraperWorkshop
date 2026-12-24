extends CanvasLayer
## 原型 HUD（界面占位）— 完全由代码构建的 Control 界面，不依赖场景 / 贴图 / 字体文件。
##
## 接口契约（由 main.gd 调用）：
##   setup(world, clock, view) -> void
##   on_events(events: Array) -> void   （可选；收到 EVT_DAY_SETTLED 时立即刷新结算摘要）
##
## 数据来源（全部 has_method / null 防护，缺失时优雅降级）：
##   S10_day_cycle : get_day / get_phase / get_phase_name / get_phase_progress
##   S9_economy    : get_cash / get_last_report / get_day
##   S6_workforce  : get_total_workers
##   S1_grid       : get_floor_count（view 缺少 get_floor_count 时的回退）
##   view          : get_floor / set_floor / get_floor_count（楼层下标 0 起，显示为 1F..nF）
## 不依赖 S2 / S7 / S8（它们可能仍是空壳）。

const Protocol = preload("res://src/core/protocol.gd")

const S10_ID := "S10_day_cycle"
const S9_ID := "S9_economy"
const S6_ID := "S6_workforce"
const S1_ID := "S1_grid"

const REFRESH_INTERVAL := 0.2
const MAX_FLOORS := 16
const HINT_TEXT := "点击楼层按钮切层 · 滚轮缩放 · 右键拖拽 / WASD 移动"

## 速度选项：0=暂停，1/2/4=倍速（与 SimClock.speed 对应）。
const SPEED_OPTIONS := [
	{"value": 0, "text": "⏸ 暂停", "tip": "暂停（速度 0）", "min_w": 80},
	{"value": 1, "text": "1x", "tip": "正常速度 1x", "min_w": 46},
	{"value": 2, "text": "2x", "tip": "二倍速 2x", "min_w": 46},
	{"value": 4, "text": "4x", "tip": "四倍速 4x", "min_w": 46},
]

# ---- 配色（占位风格：深色半透明面板 + 琥珀 / 青色高亮）----
const COL_TEXT := Color(0.94, 0.95, 0.98, 1.0)
const COL_DIM := Color(0.66, 0.70, 0.78, 1.0)
const COL_DAY := Color(1.0, 0.87, 0.62, 1.0)
const COL_NIGHT := Color(0.62, 0.74, 1.0, 1.0)
const COL_GOLD := Color(1.0, 0.82, 0.36, 1.0)
const COL_CYAN := Color(0.55, 0.84, 0.97, 1.0)
const COL_GREEN := Color(0.49, 0.90, 0.56, 1.0)
const COL_RED := Color(1.0, 0.48, 0.45, 1.0)

const COL_ACTIVE_SPEED_FONT := Color(0.12, 0.07, 0.01, 1.0)
const COL_ACTIVE_FLOOR_FONT := Color(0.02, 0.09, 0.12, 1.0)

# ---- 外部引用 ----
var _world = null
var _clock = null
var _view = null

# ---- 节点引用 ----
var _built: bool = false
var _root: Control = null
var _margin: MarginContainer = null
var _layout: VBoxContainer = null

var _top_panel: PanelContainer = null
var _day_label: Label = null
var _phase_bar: ProgressBar = null
var _phase_caption: Label = null
var _cash_label: Label = null
var _workers_label: Label = null
var _floor_label: Label = null
var _speed_hbox: HBoxContainer = null

var _mid_row: HBoxContainer = null
var _floor_panel: PanelContainer = null
var _floor_title: Label = null
var _floor_buttons: HBoxContainer = null
var _floor_button_list: Array = []
var _floor_group: ButtonGroup = null
var _floor_built_count: int = -1
var _floor_built_can_switch: bool = false

var _settlement_panel: PanelContainer = null
var _settle_title: Label = null
var _settle_body: VBoxContainer = null
var _settlement_sig: String = ""
var _fallback_report: Dictionary = {}

var _hint_panel: PanelContainer = null
var _hint_label: Label = null

# ---- 运行状态 ----
var _refresh_accum: float = 0.0
var _speed_buttons: Dictionary = {}

# ---- 样式（代码生成）----
var _style_panel_top: StyleBoxFlat = null
var _style_panel_side: StyleBoxFlat = null
var _style_panel_settle: StyleBoxFlat = null
var _style_panel_hint: StyleBoxFlat = null
var _style_btn_normal: StyleBoxFlat = null
var _style_btn_hover: StyleBoxFlat = null
var _style_btn_pressed_speed: StyleBoxFlat = null
var _style_btn_pressed_floor: StyleBoxFlat = null
var _style_btn_disabled: StyleBoxFlat = null
var _style_bar_bg: StyleBoxFlat = null
var _style_bar_fill: StyleBoxFlat = null
var _active_fill_color: Color = Color(0, 0, 0, 0)
var _active_fill_color_applied: Color = Color(0, 0, 0, 0)


# ============================================================================
# 公开接口
# ============================================================================

func setup(world, clock, view) -> void:
	_world = world
	_clock = clock
	_view = view
	_fallback_report = {}
	_settlement_sig = ""
	_refresh_accum = 0.0
	_floor_built_count = -1
	_floor_built_can_switch = false
	_ensure_built()
	set_process(true)
	_refresh_all(true)


## 可选：main 若发现本方法存在会派发本 tick 的事件数组。
func on_events(events: Array) -> void:
	if events == null:
		return
	_ensure_built()
	var want_refresh: bool = false
	for ev in events:
		if not (ev is Dictionary):
			continue
		var t = ev.get("type", null)
		var payload = ev.get("payload", null)
		match t:
			Protocol.EVT_DAY_SETTLED:
				# 记录事件载荷里的报告作为回退（S9 缺少 get_last_report 时仍可显示）
				if payload is Dictionary:
					var rep = payload.get("report", null)
					if rep is Dictionary and not (rep as Dictionary).is_empty():
						_fallback_report = rep
				elif ev.get("report", null) is Dictionary:
					_fallback_report = ev["report"]
				want_refresh = true
			Protocol.EVT_PHASE_CHANGED:
				want_refresh = true
			Protocol.EVT_FLOOR_ADDED, Protocol.EVT_FLOOR_EXPANDED:
				want_refresh = true
	if want_refresh:
		_refresh_accum = 0.0
		_refresh_all(true)


# ============================================================================
# 生命周期
# ============================================================================

func _ready() -> void:
	_ensure_built()
	set_process(true)
	_refresh_all(true)


func _process(delta: float) -> void:
	if not _built:
		return
	_refresh_accum += delta
	if _refresh_accum >= REFRESH_INTERVAL:
		_refresh_accum = 0.0
		_refresh_all(false)


# ============================================================================
# 界面构建
# ============================================================================

func _ensure_built() -> void:
	if _built:
		return
	layer = 20
	_init_styles()

	_root = Control.new()
	_root.name = "PrototypeHUDRoot"
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(_root)

	_margin = MarginContainer.new()
	_margin.name = "Margin"
	_margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_margin.add_theme_constant_override("margin_left", 10)
	_margin.add_theme_constant_override("margin_right", 10)
	_margin.add_theme_constant_override("margin_top", 10)
	_margin.add_theme_constant_override("margin_bottom", 10)
	_root.add_child(_margin)

	_layout = VBoxContainer.new()
	_layout.name = "Layout"
	_layout.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_layout.add_theme_constant_override("separation", 8)
	_margin.add_child(_layout)

	_build_top_bar()
	_build_mid_row()
	_build_hint()

	_built = true


func _build_top_bar() -> void:
	_top_panel = PanelContainer.new()
	_top_panel.name = "TopBar"
	_top_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_top_panel.add_theme_stylebox_override("panel", _style_panel_top)
	_layout.add_child(_top_panel)

	var row := HBoxContainer.new()
	row.name = "TopRow"
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_theme_constant_override("separation", 14)
	row.alignment = BoxContainer.ALIGNMENT_BEGIN
	_top_panel.add_child(row)

	# 第 N 天 · 白班/夜班
	_day_label = _make_label("第 1 天 · 夜班", 20, COL_DAY)
	_day_label.name = "DayLabel"
	row.add_child(_day_label)

	# 阶段进度条
	var phase_box := VBoxContainer.new()
	phase_box.name = "PhaseBox"
	phase_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	phase_box.add_theme_constant_override("separation", 2)
	phase_box.custom_minimum_size = Vector2(170, 0)
	phase_box.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_child(phase_box)

	_phase_bar = ProgressBar.new()
	_phase_bar.name = "PhaseProgress"
	_phase_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_phase_bar.custom_minimum_size = Vector2(170, 10)
	_phase_bar.min_value = 0.0
	_phase_bar.max_value = 1.0
	_phase_bar.step = 0.001
	_phase_bar.value = 0.0
	_phase_bar.show_percentage = false
	_phase_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_phase_bar.add_theme_stylebox_override("background", _style_bar_bg)
	_phase_bar.add_theme_stylebox_override("fill", _style_bar_fill)
	phase_box.add_child(_phase_bar)

	_phase_caption = _make_label("夜班进度 0%", 11, COL_DIM)
	_phase_caption.name = "PhaseCaption"
	phase_box.add_child(_phase_caption)

	row.add_child(_make_divider())

	# 现金
	_cash_label = _make_label("现金 —", 17, COL_GOLD)
	_cash_label.name = "CashLabel"
	_cash_label.tooltip_text = "当前现金（S9 Economy）"
	row.add_child(_cash_label)

	# 工人数
	_workers_label = _make_label("工人 —", 16, COL_TEXT)
	_workers_label.name = "WorkersLabel"
	_workers_label.tooltip_text = "工人总数（S6 Workforce）"
	row.add_child(_workers_label)

	row.add_child(_make_divider())

	# 当前楼层
	_floor_label = _make_label("当前楼层 1F", 16, COL_CYAN)
	_floor_label.name = "FloorLabel"
	row.add_child(_floor_label)

	# 弹性空白，把速度按钮推到右侧
	var spacer := Control.new()
	spacer.name = "TopSpacer"
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(spacer)

	# 速度按钮：⏸ 暂停 / 1x / 2x / 4x
	_speed_hbox = HBoxContainer.new()
	_speed_hbox.name = "SpeedButtons"
	_speed_hbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_speed_hbox.add_theme_constant_override("separation", 6)
	_speed_hbox.alignment = BoxContainer.ALIGNMENT_END
	row.add_child(_speed_hbox)

	var speed_group := ButtonGroup.new()
	speed_group.allow_unpress = false
	_speed_buttons.clear()
	for opt in SPEED_OPTIONS:
		var value: int = int(opt["value"])
		var btn := Button.new()
		btn.name = "Speed_%d" % value
		btn.text = String(opt["text"])
		btn.tooltip_text = String(opt["tip"])
		btn.toggle_mode = true
		btn.button_group = speed_group
		btn.focus_mode = Control.FOCUS_NONE
		btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		btn.custom_minimum_size = Vector2(float(opt["min_w"]), 34)
		_style_button(btn, _style_btn_pressed_speed, COL_ACTIVE_SPEED_FONT)
		btn.pressed.connect(_on_speed_pressed.bind(value))
		_speed_hbox.add_child(btn)
		_speed_buttons[value] = btn


func _build_mid_row() -> void:
	_mid_row = HBoxContainer.new()
	_mid_row.name = "MidRow"
	_mid_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_mid_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mid_row.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_mid_row.add_theme_constant_override("separation", 8)
	_layout.add_child(_mid_row)

	# ---- 左侧：楼层切换 ----
	_floor_panel = PanelContainer.new()
	_floor_panel.name = "FloorPanel"
	_floor_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_floor_panel.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_floor_panel.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	_floor_panel.add_theme_stylebox_override("panel", _style_panel_side)
	_mid_row.add_child(_floor_panel)

	var floor_box := VBoxContainer.new()
	floor_box.name = "FloorBox"
	floor_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	floor_box.add_theme_constant_override("separation", 6)
	_floor_panel.add_child(floor_box)

	_floor_title = _make_label("楼层", 12, COL_DIM)
	_floor_title.name = "FloorTitle"
	floor_box.add_child(_floor_title)

	_floor_buttons = HBoxContainer.new()
	_floor_buttons.name = "FloorButtons"
	_floor_buttons.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_floor_buttons.add_theme_constant_override("separation", 6)
	floor_box.add_child(_floor_buttons)

	# ---- 中间弹性留白（不拦截鼠标）----
	var mid_spacer := Control.new()
	mid_spacer.name = "MidSpacer"
	mid_spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mid_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mid_row.add_child(mid_spacer)

	# ---- 右侧：日终结算摘要 ----
	_settlement_panel = PanelContainer.new()
	_settlement_panel.name = "SettlementPanel"
	_settlement_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_settlement_panel.custom_minimum_size = Vector2(236, 0)
	_settlement_panel.size_flags_horizontal = Control.SIZE_SHRINK_END
	_settlement_panel.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	_settlement_panel.add_theme_stylebox_override("panel", _style_panel_settle)
	_mid_row.add_child(_settlement_panel)

	var settle_box := VBoxContainer.new()
	settle_box.name = "SettlementBox"
	settle_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	settle_box.add_theme_constant_override("separation", 6)
	_settlement_panel.add_child(settle_box)

	_settle_title = _make_label("日终结算", 14, COL_GOLD)
	_settle_title.name = "SettlementTitle"
	settle_box.add_child(_settle_title)

	var sep := ColorRect.new()
	sep.name = "SettlementSep"
	sep.color = Color(1.0, 1.0, 1.0, 0.12)
	sep.custom_minimum_size = Vector2(0, 1)
	sep.mouse_filter = Control.MOUSE_FILTER_IGNORE
	settle_box.add_child(sep)

	_settle_body = VBoxContainer.new()
	_settle_body.name = "SettlementBody"
	_settle_body.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_settle_body.add_theme_constant_override("separation", 4)
	settle_box.add_child(_settle_body)


func _build_hint() -> void:
	var bottom_row := HBoxContainer.new()
	bottom_row.name = "BottomRow"
	bottom_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_layout.add_child(bottom_row)

	_hint_panel = PanelContainer.new()
	_hint_panel.name = "HintPanel"
	_hint_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hint_panel.add_theme_stylebox_override("panel", _style_panel_hint)
	bottom_row.add_child(_hint_panel)

	_hint_label = _make_label(HINT_TEXT, 13, COL_DIM)
	_hint_label.name = "HintLabel"
	_hint_panel.add_child(_hint_label)


func _make_label(text: String, font_size: int = 14, color: Color = COL_TEXT) -> Label:
	var l := Label.new()
	l.text = text
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_color_override("font_color", color)
	return l


func _make_divider() -> ColorRect:
	var c := ColorRect.new()
	c.color = Color(1.0, 1.0, 1.0, 0.14)
	c.custom_minimum_size = Vector2(1, 24)
	c.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return c


func _style_button(btn: Button, active_style: StyleBoxFlat, active_font: Color) -> void:
	btn.add_theme_stylebox_override("normal", _style_btn_normal)
	btn.add_theme_stylebox_override("hover", _style_btn_hover)
	btn.add_theme_stylebox_override("pressed", active_style)
	btn.add_theme_stylebox_override("hover_pressed", active_style)
	btn.add_theme_stylebox_override("disabled", _style_btn_disabled)
	btn.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	btn.add_theme_color_override("font_color", COL_TEXT)
	btn.add_theme_color_override("font_hover_color", Color(1.0, 1.0, 1.0, 1.0))
	btn.add_theme_color_override("font_focus_color", COL_TEXT)
	btn.add_theme_color_override("font_pressed_color", active_font)
	btn.add_theme_color_override("font_hover_pressed_color", active_font)
	btn.add_theme_color_override("font_disabled_color", Color(0.55, 0.58, 0.64, 0.85))
	btn.add_theme_font_size_override("font_size", 15)


# ============================================================================
# 样式初始化（程序化 StyleBoxFlat）
# ============================================================================

func _init_styles() -> void:
	if _style_panel_top != null:
		return

	# 顶部信息条：深色面板 + 琥珀底边
	_style_panel_top = _make_panel_style(
		Color(0.07, 0.08, 0.11, 0.90), Color(1.0, 0.80, 0.45, 0.30), 10, 14, 8)
	_style_panel_top.border_width_bottom = 2
	_style_panel_top.shadow_color = Color(0.0, 0.0, 0.0, 0.28)
	_style_panel_top.shadow_size = 4
	_style_panel_top.shadow_offset = Vector2(0, 2)

	# 侧边面板（楼层）
	_style_panel_side = _make_panel_style(
		Color(0.06, 0.07, 0.10, 0.88), Color(1.0, 1.0, 1.0, 0.10), 10, 10, 8)
	_style_panel_side.shadow_color = Color(0.0, 0.0, 0.0, 0.22)
	_style_panel_side.shadow_size = 3
	_style_panel_side.shadow_offset = Vector2(0, 2)

	# 日终结算面板
	_style_panel_settle = _make_panel_style(
		Color(0.07, 0.085, 0.12, 0.92), Color(1.0, 0.78, 0.36, 0.38), 10, 12, 10)
	_style_panel_settle.shadow_color = Color(0.0, 0.0, 0.0, 0.28)
	_style_panel_settle.shadow_size = 4
	_style_panel_settle.shadow_offset = Vector2(0, 2)

	# 底部操作提示胶囊
	_style_panel_hint = _make_panel_style(
		Color(0.05, 0.06, 0.08, 0.62), Color(1.0, 1.0, 1.0, 0.07), 8, 10, 5)

	# 按钮
	_style_btn_normal = _make_panel_style(
		Color(0.15, 0.17, 0.23, 0.96), Color(1.0, 1.0, 1.0, 0.12), 7, 12, 6)
	_style_btn_hover = _make_panel_style(
		Color(0.23, 0.27, 0.36, 1.0), Color(1.0, 1.0, 1.0, 0.32), 7, 12, 6)
	_style_btn_pressed_speed = _make_panel_style(
		Color(1.0, 0.72, 0.28, 1.0), Color(1.0, 0.92, 0.68, 1.0), 7, 12, 6)
	_style_btn_pressed_floor = _make_panel_style(
		Color(0.35, 0.78, 0.92, 1.0), Color(0.78, 0.95, 1.0, 1.0), 7, 12, 6)
	_style_btn_disabled = _make_panel_style(
		Color(0.12, 0.13, 0.16, 0.70), Color(1.0, 1.0, 1.0, 0.06), 7, 12, 6)

	# 进度条
	_style_bar_bg = _make_panel_style(
		Color(0.15, 0.17, 0.22, 1.0), Color(1.0, 1.0, 1.0, 0.08), 5, 0, 0)
	_style_bar_fill = _make_panel_style(
		Color(0.42, 0.62, 1.0, 1.0), Color(0.42, 0.62, 1.0, 0.0), 5, 0, 0)
	_style_bar_fill.border_width_left = 0
	_style_bar_fill.border_width_top = 0
	_style_bar_fill.border_width_right = 0
	_style_bar_fill.border_width_bottom = 0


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
# 刷新入口
# ============================================================================

func _refresh_all(force_settlement: bool = false) -> void:
	if not _built:
		return
	var st: Dictionary = _collect_state()
	_apply_top_bar(st)
	_refresh_speed_buttons(bool(st["can_speed"]), int(st["speed"]))
	_refresh_floor_buttons(bool(st["can_switch_floor"]), int(st["floor_count"]), int(st["floor_current"]))
	_refresh_settlement(force_settlement)


## 采集当前所有显示数据；任何系统缺失 / 方法缺失 / 返回类型异常都回退默认值。
func _collect_state() -> Dictionary:
	var st: Dictionary = {
		"day": 1,
		"phase": Protocol.PHASE_NIGHT,
		"progress": 0.0,
		"cash": null,
		"workers": null,
		"floor_count": 1,
		"floor_current": 0,
		"speed": 1,
		"can_speed": false,
		"can_switch_floor": false,
	}

	# ---- S10：天数 / 阶段 / 进度 ----
	var s10 = _get_system(S10_ID)
	if s10 != null:
		var d: int = _call_int(s10, "get_day", -1)
		if d > 0:
			st["day"] = d
		if s10.has_method("get_phase"):
			var p: int = _call_int(s10, "get_phase", -1)
			if p == Protocol.PHASE_DAY or p == Protocol.PHASE_NIGHT:
				st["phase"] = p
		elif s10.has_method("get_phase_name"):
			var pn: String = _call_string(s10, "get_phase_name", "")
			if pn == "day":
				st["phase"] = Protocol.PHASE_DAY
			elif pn == "night":
				st["phase"] = Protocol.PHASE_NIGHT
		if s10.has_method("get_phase_progress"):
			st["progress"] = clampf(_call_float(s10, "get_phase_progress", 0.0), 0.0, 1.0)

	# ---- S9：现金（以及 S10 缺失时的天数回退）----
	var s9 = _get_system(S9_ID)
	if s9 != null:
		if s9.has_method("get_cash"):
			st["cash"] = _call_int(s9, "get_cash", 0)
		if int(st["day"]) <= 1 and s9.has_method("get_day"):
			var d9: int = _call_int(s9, "get_day", -1)
			if d9 > 0:
				st["day"] = d9

	# ---- S6：工人数 ----
	var s6 = _get_system(S6_ID)
	if s6 != null and s6.has_method("get_total_workers"):
		st["workers"] = _call_int(s6, "get_total_workers", 0)

	# ---- 楼层（view 优先，S1 回退）----
	var floor_count: int = _read_floor_count()
	st["floor_count"] = floor_count
	st["floor_current"] = _read_current_floor(floor_count)
	st["can_switch_floor"] = _alive(_view) and _view.has_method("set_floor")

	# ---- 时钟速度 ----
	if _alive(_clock):
		st["can_speed"] = _clock.has_method("set_speed")
		var sp = _clock.get("speed")
		if sp is int or sp is float:
			st["speed"] = int(sp)

	return st


# ============================================================================
# 顶部信息条
# ============================================================================

func _apply_top_bar(st: Dictionary) -> void:
	var phase: int = int(st["phase"])
	var is_day: bool = phase == Protocol.PHASE_DAY
	var phase_cn: String = "白班" if is_day else "夜班"
	var day_num: int = int(st["day"])

	_day_label.text = "第 %d 天 · %s" % [day_num, phase_cn]
	var day_col: Color = COL_DAY if is_day else COL_NIGHT
	if _day_label.get_theme_color("font_color") != day_col:
		_day_label.add_theme_color_override("font_color", day_col)

	var progress: float = clampf(float(st["progress"]), 0.0, 1.0)
	_phase_bar.value = progress
	_phase_caption.text = "%s进度 %d%%" % [phase_cn, int(round(progress * 100.0))]

	_active_fill_color = COL_DAY if is_day else COL_NIGHT
	if _active_fill_color != _active_fill_color_applied:
		_active_fill_color_applied = _active_fill_color
		_style_bar_fill.bg_color = _active_fill_color

	# 现金
	if st["cash"] == null:
		_cash_label.text = "现金 —"
		_cash_label.add_theme_color_override("font_color", COL_DIM)
	else:
		var cash_val: int = int(st["cash"])
		_cash_label.text = "现金 %d" % cash_val
		_cash_label.add_theme_color_override("font_color", COL_RED if cash_val < 0 else COL_GOLD)

	# 工人数
	if st["workers"] == null:
		_workers_label.text = "工人 —"
	else:
		_workers_label.text = "工人 %d" % int(st["workers"])

	# 当前楼层
	_floor_label.text = "当前楼层 %dF" % (int(st["floor_current"]) + 1)


func _refresh_speed_buttons(can_speed: bool, speed: int) -> void:
	for key in _speed_buttons.keys():
		var btn: Button = _speed_buttons[key]
		if btn == null or not is_instance_valid(btn):
			continue
		btn.disabled = not can_speed
		btn.set_pressed_no_signal(can_speed and int(key) == speed)


# ============================================================================
# 楼层按钮
# ============================================================================

func _refresh_floor_buttons(can_switch: bool, count: int, current: int) -> void:
	if count != _floor_built_count or can_switch != _floor_built_can_switch:
		_rebuild_floor_buttons(count, can_switch)
	for i in range(_floor_button_list.size()):
		var btn: Button = _floor_button_list[i]
		if btn == null or not is_instance_valid(btn):
			continue
		btn.set_pressed_no_signal(i == current)


func _rebuild_floor_buttons(count: int, can_switch: bool) -> void:
	_clear_children(_floor_buttons)
	_floor_button_list.clear()
	_floor_group = ButtonGroup.new()
	_floor_group.allow_unpress = false

	for i in range(count):
		var btn := Button.new()
		btn.name = "Floor_%d" % (i + 1)
		btn.text = "%dF" % (i + 1)
		btn.tooltip_text = ("切换到 %dF" % (i + 1)) if can_switch else ("%dF（当前视图不支持切层）" % (i + 1))
		btn.toggle_mode = true
		btn.button_group = _floor_group
		btn.focus_mode = Control.FOCUS_NONE
		btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND if can_switch else Control.CURSOR_ARROW
		btn.custom_minimum_size = Vector2(50, 34)
		btn.disabled = not can_switch
		_style_button(btn, _style_btn_pressed_floor, COL_ACTIVE_FLOOR_FONT)
		btn.pressed.connect(_on_floor_button_pressed.bind(i))
		_floor_buttons.add_child(btn)
		_floor_button_list.append(btn)

	_floor_built_count = count
	_floor_built_can_switch = can_switch


# ============================================================================
# 日终结算摘要
# ============================================================================

func _refresh_settlement(force: bool) -> void:
	var report: Dictionary = _read_report()
	if report.is_empty():
		if not force and _settlement_sig == "__placeholder__":
			return
		_settlement_sig = "__placeholder__"
		_show_settlement_placeholder()
		return

	var sig: String = str(report)
	if not force and sig == _settlement_sig:
		return
	_settlement_sig = sig
	_rebuild_settlement(report)


func _read_report() -> Dictionary:
	var s9 = _get_system(S9_ID)
	if s9 != null and s9.has_method("get_last_report"):
		var r = s9.call("get_last_report")
		if r is Dictionary and not (r as Dictionary).is_empty():
			return r
	if not _fallback_report.is_empty():
		return _fallback_report
	return {}


func _show_settlement_placeholder() -> void:
	_clear_children(_settle_body)
	_settle_title.text = "日终结算"
	var l := _make_label("暂无结算记录\n白班结束后在此显示摘要", 12, COL_DIM)
	l.name = "SettlementPlaceholder"
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.custom_minimum_size = Vector2(212, 0)
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_settle_body.add_child(l)


func _rebuild_settlement(report: Dictionary) -> void:
	_clear_children(_settle_body)
	_settle_title.text = "日终结算"

	# ---- 读取字段（全部容错：缺失 / 类型异常显示 — 或省略）----
	var day_v = _report_num(report, ["day"])
	var revenue_v = _report_num(report, ["revenue"])
	var cost_v = _report_num(report, ["cost_total"])
	if cost_v == null:
		cost_v = _sum_cost_dict(report.get("costs", null))
	var recycle_v = _report_num(report, ["recycle_income"])
	var net_v = _report_num(report, ["net_profit"])
	if net_v == null and revenue_v != null and cost_v != null:
		var rec_for_net: int = int(recycle_v) if recycle_v != null else 0
		net_v = int(revenue_v) + rec_for_net - int(cost_v)
	var cash_v = _report_num(report, ["cash", "cash_balance"])
	var lost_v = _report_num(report, ["lost_total"])
	var discount_v = _report_num(report, ["discount_loss"])

	# 日期
	if day_v != null:
		_add_settle_row("日期", "第 %d 天" % int(day_v), COL_TEXT)
	else:
		_add_settle_row("日期", "—", COL_DIM)

	# 营业额
	if revenue_v != null:
		var rev: int = int(revenue_v)
		_add_settle_row("营业额", _fmt_signed(rev), COL_GREEN if rev > 0 else COL_TEXT)
	else:
		_add_settle_row("营业额", "—", COL_DIM)

	# 成本
	if cost_v != null:
		_add_settle_row("成本", _fmt_cost(int(cost_v)), COL_TEXT)
	else:
		_add_settle_row("成本", "—", COL_DIM)

	# 净利润
	if net_v != null:
		var net: int = int(net_v)
		_add_settle_row("净利润", _fmt_signed(net), COL_GREEN if net >= 0 else COL_RED)
	else:
		_add_settle_row("净利润", "—", COL_DIM)

	# 现金
	if cash_v != null:
		var cash_n: int = int(cash_v)
		_add_settle_row("现金", "%d" % cash_n, COL_GOLD if cash_n >= 0 else COL_RED)
	else:
		_add_settle_row("现金", "—", COL_DIM)

	# 可选补充项（为 0 或缺失时不显示，保持面板紧凑）
	if recycle_v != null and int(recycle_v) != 0:
		_add_settle_row("回收收入", _fmt_signed(int(recycle_v)), COL_CYAN)
	if lost_v != null and int(lost_v) > 0:
		_add_settle_row("流失", "%d 件" % int(lost_v), COL_RED)
	if discount_v != null and int(discount_v) > 0:
		_add_settle_row("临期折价", "%d" % int(discount_v), COL_GOLD)

	# 提示（最多 3 条，自动换行）
	var tips = report.get("tips", null)
	if tips is Array and not (tips as Array).is_empty():
		var lines := PackedStringArray()
		for t in tips:
			if t == null:
				continue
			var s: String = String(t).strip_edges()
			if s == "":
				continue
			lines.append(s)
			if lines.size() >= 3:
				break
		if not lines.is_empty():
			var sep := ColorRect.new()
			sep.color = Color(1.0, 1.0, 1.0, 0.10)
			sep.custom_minimum_size = Vector2(0, 1)
			sep.mouse_filter = Control.MOUSE_FILTER_IGNORE
			_settle_body.add_child(sep)
			var tip_label := _make_label("提示：" + "；".join(lines), 12, COL_DIM)
			tip_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			tip_label.custom_minimum_size = Vector2(212, 0)
			tip_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			_settle_body.add_child(tip_label)


func _add_settle_row(key: String, value: String, value_color: Color = COL_TEXT) -> void:
	var row := HBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_theme_constant_override("separation", 12)
	var k := _make_label(key, 13, COL_DIM)
	k.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var v := _make_label(value, 13, value_color)
	v.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	row.add_child(k)
	row.add_child(v)
	_settle_body.add_child(row)


# ============================================================================
# 交互回调
# ============================================================================

func _on_speed_pressed(value: int) -> void:
	if _alive(_clock) and _clock.has_method("set_speed"):
		_clock.call("set_speed", value)
	_refresh_accum = 0.0
	_refresh_all(false)


func _on_floor_button_pressed(index: int) -> void:
	if _alive(_view) and _view.has_method("set_floor"):
		_view.call("set_floor", index)
	_refresh_accum = 0.0
	_refresh_all(false)


# ============================================================================
# 读取辅助（全部做 null / has_method / 类型防护）
# ============================================================================

func _alive(obj) -> bool:
	if obj == null:
		return false
	if obj is Object:
		return is_instance_valid(obj)
	return false


func _get_system(id: String):
	if not _alive(_world) or not _world.has_method("get_system"):
		return null
	var s = _world.get_system(id)
	if not _alive(s):
		return null
	return s


func _call_int(obj, method: String, fallback: int) -> int:
	if not _alive(obj) or not obj.has_method(method):
		return fallback
	var v = obj.call(method)
	if v is int:
		return int(v)
	if v is float:
		if is_nan(float(v)) or is_inf(float(v)):
			return fallback
		return int(round(float(v)))
	return fallback


func _call_float(obj, method: String, fallback: float) -> float:
	if not _alive(obj) or not obj.has_method(method):
		return fallback
	var v = obj.call(method)
	if v is int or v is float:
		var f: float = float(v)
		if is_nan(f) or is_inf(f):
			return fallback
		return f
	return fallback


func _call_string(obj, method: String, fallback: String) -> String:
	if not _alive(obj) or not obj.has_method(method):
		return fallback
	var v = obj.call(method)
	if v is String or v is StringName:
		return String(v)
	return fallback


func _read_floor_count() -> int:
	var count: int = 0
	if _alive(_view) and _view.has_method("get_floor_count"):
		var v = _view.call("get_floor_count")
		if (v is int or v is float) and int(v) > 0:
			count = int(v)
	if count <= 0:
		# view 未提供 / 为空壳时回退 S1 Grid
		var grid = _get_system(S1_ID)
		if grid != null and grid.has_method("get_floor_count"):
			var g = grid.call("get_floor_count")
			if (g is int or g is float) and int(g) > 0:
				count = int(g)
	if count <= 0:
		count = 1
	return clampi(count, 1, MAX_FLOORS)


func _read_current_floor(count: int) -> int:
	var cur: int = 0
	if _alive(_view) and _view.has_method("get_floor"):
		var v = _view.call("get_floor")
		if v is int or v is float:
			cur = int(v)
	return clampi(cur, 0, maxi(0, count - 1))


func _report_num(report: Dictionary, keys: Array):
	for k in keys:
		if not report.has(k):
			continue
		var v = report[k]
		if v is int:
			return int(v)
		if v is float:
			if is_nan(float(v)) or is_inf(float(v)):
				return null
			return int(round(float(v)))
		if v is String and String(v).is_valid_int():
			return int(String(v))
	return null


func _sum_cost_dict(raw):
	if not (raw is Dictionary):
		return null
	var total: int = 0
	var found: bool = false
	for k in (raw as Dictionary).keys():
		var v = raw[k]
		if v is int or v is float:
			total += int(round(float(v)))
			found = true
		elif v is String and String(v).is_valid_int():
			total += int(String(v))
			found = true
	return total if found else null


func _fmt_signed(v: int) -> String:
	if v > 0:
		return "+%d" % v
	return "%d" % v


func _fmt_cost(v: int) -> String:
	if v > 0:
		return "-%d" % v
	if v < 0:
		return "+%d" % absi(v)
	return "0"


func _clear_children(node: Node) -> void:
	if node == null or not is_instance_valid(node):
		return
	for c in node.get_children():
		node.remove_child(c)
		c.queue_free()
