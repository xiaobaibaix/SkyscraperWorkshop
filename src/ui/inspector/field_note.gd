extends Label
## 属性栏字段：小字说明（可换行，暗色）。
## 模型字段：{"type": "note", "text": "..."}（也接受 value）。

func set_field(field: Dictionary) -> void:
	text = str(field.get("text", field.get("value", "")))

func get_value_text() -> String:
	return text
