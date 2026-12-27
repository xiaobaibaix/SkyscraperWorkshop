extends HBoxContainer
## 属性栏字段：彩色状态胶囊（左 label，右圆角小标签）。
## 模型字段：{"type": "status", "label": "...", "value": "...", "tone": "ok|warn|bad|off|info"}。

const InspectorTheme = preload("res://src/ui/inspector/inspector_theme.gd")

func set_field(field: Dictionary) -> void:
	var l := get_node_or_null("Label") as Label
	var pill := get_node_or_null("Pill") as PanelContainer
	var pl := get_node_or_null("Pill/PillLabel") as Label
	if l != null:
		l.text = str(field.get("label", ""))
	var tone := str(field.get("tone", "info"))
	var col: Color = InspectorTheme.tone_color(tone)
	if pl != null:
		pl.text = str(field.get("value", ""))
		pl.add_theme_color_override("font_color", col)
	if pill != null:
		pill.add_theme_stylebox_override("panel", InspectorTheme.pill_style(Color(col.r, col.g, col.b, 0.18), Color(col.r, col.g, col.b, 0.55)))

func get_value_text() -> String:
	var pl := get_node_or_null("Pill/PillLabel") as Label
	return pl.text if pl != null else ""
