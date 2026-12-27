extends HBoxContainer
## 属性栏字段：普通文本（左 label，右 value 两列）。
## 模型字段：{"type": "text", "label": "...", "value": "...", "tone": "ok|warn|bad|off|info"}（tone 可选）。

const InspectorTheme = preload("res://src/ui/inspector/inspector_theme.gd")

func set_field(field: Dictionary) -> void:
	var l := get_node_or_null("Label") as Label
	var v := get_node_or_null("Value") as Label
	if l != null:
		l.text = str(field.get("label", ""))
	if v != null:
		v.text = str(field.get("value", ""))
		v.add_theme_color_override("font_color", InspectorTheme.tone_color(str(field.get("tone", ""))))

func get_value_text() -> String:
	var v := get_node_or_null("Value") as Label
	return v.text if v != null else ""
