extends HBoxContainer
## 属性栏字段：物品数量列表（左 label，右芯片列表：物品名 ×数量）。
## 模型字段：{"type": "items", "label": "...", "items": [{"id": "...", "name": "麦种", "count": 2}]}。
## 空列表显示 "—"。

const PREFAB_CHIP: PackedScene = preload("res://src/prefabs/ui/inspector/item_chip.tscn")

func set_field(field: Dictionary) -> void:
	var l := get_node_or_null("Label") as Label
	if l != null:
		l.text = str(field.get("label", ""))
	var box := get_node_or_null("Items") as HFlowContainer
	if box == null:
		return
	for ch in box.get_children():
		box.remove_child(ch)
		ch.queue_free()
	var items = field.get("items", [])
	var count := 0
	if items is Array:
		for e in items:
			if not (e is Dictionary):
				continue
			var d: Dictionary = e
			var n := int(d.get("count", 0))
			if n <= 0:
				continue
			var chip := PREFAB_CHIP.instantiate() as Label
			if chip == null:
				continue
			chip.text = "%s ×%d" % [str(d.get("name", d.get("id", "?"))), n]
			box.add_child(chip)
			count += 1
	if count == 0:
		var none := PREFAB_CHIP.instantiate() as Label
		if none != null:
			none.text = "—"
			none.modulate = Color(1.0, 1.0, 1.0, 0.55)
			box.add_child(none)

func get_value_text() -> String:
	var box := get_node_or_null("Items") as HFlowContainer
	if box == null:
		return ""
	var parts: Array = []
	for ch in box.get_children():
		if ch is Label:
			parts.append((ch as Label).text)
	return " ".join(parts)
