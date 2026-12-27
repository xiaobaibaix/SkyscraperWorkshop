extends HBoxContainer
## 属性栏字段：文本标签列表（左 label，右芯片列表）。
## 模型字段：{"type": "chips", "label": "...", "values": ["面包", "蛋糕"]}。空列表显示 "—"。

const PREFAB_CHIP: PackedScene = preload("res://src/prefabs/ui/inspector/item_chip.tscn")

func set_field(field: Dictionary) -> void:
	var l := get_node_or_null("Label") as Label
	if l != null:
		l.text = str(field.get("label", ""))
	var box := get_node_or_null("Chips") as HFlowContainer
	if box == null:
		return
	for ch in box.get_children():
		box.remove_child(ch)
		ch.queue_free()
	var vals = field.get("values", [])
	var count := 0
	if vals is Array:
		for e in vals:
			var s := str(e)
			if s == "":
				continue
			var chip := PREFAB_CHIP.instantiate() as Label
			if chip == null:
				continue
			chip.text = s
			box.add_child(chip)
			count += 1
	if count == 0:
		var none := PREFAB_CHIP.instantiate() as Label
		if none != null:
			none.text = "—"
			none.modulate = Color(1.0, 1.0, 1.0, 0.55)
			box.add_child(none)

func get_value_text() -> String:
	var box := get_node_or_null("Chips") as HFlowContainer
	if box == null:
		return ""
	var parts: Array = []
	for ch in box.get_children():
		if ch is Label:
			parts.append((ch as Label).text)
	return " ".join(parts)
