extends VBoxContainer
## 属性栏字段：进度条（上行 label + 文本，下行 ProgressBar 0..100）。
## 模型字段：{"type": "progress", "label": "...", "value": 0.65, "text": "2.6s / 4.0s", "tone": "ok"}。

const InspectorTheme = preload("res://src/ui/inspector/inspector_theme.gd")

func set_field(field: Dictionary) -> void:
	var l := get_node_or_null("TopRow/Label") as Label
	var v := get_node_or_null("TopRow/Value") as Label
	var bar := get_node_or_null("Bar") as ProgressBar
	if l != null:
		l.text = str(field.get("label", ""))
	var ratio := clampf(float(field.get("value", 0.0)), 0.0, 1.0)
	if v != null:
		var txt := str(field.get("text", ""))
		if txt == "":
			txt = "%d%%" % int(round(ratio * 100.0))
		v.text = txt
		var tone := str(field.get("tone", ""))
		if tone != "":
			v.add_theme_color_override("font_color", InspectorTheme.tone_color(tone))
	if bar != null:
		bar.value = ratio * 100.0

func get_value_text() -> String:
	var v := get_node_or_null("TopRow/Value") as Label
	return v.text if v != null else ""
