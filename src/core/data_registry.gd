extends RefCounted
## 数据注册表：加载并校验 data/*.json。保存错时记录在 errors 中并返回 false。

const FILES := {
	"items": "items.json",
	"recipes": "recipes.json",
	"machines": "machines.json",
	"route_tiles": "route_tiles.json",
	"balance": "balance.json",
	"npcs": "npcs.json",
	"ai_npc_bt": "ai_npc_bt.json",
}

var errors: Array[String] = []
var _items: Dictionary = {}
var _recipes: Dictionary = {}
var _machines: Dictionary = {}
var _route_tiles: Dictionary = {}
var _balance: Dictionary = {}
var _npcs: Dictionary = {}
var _ai_npc_bt: Dictionary = {}
var _loaded: bool = false

func load_all(root: String = "res://src/data") -> bool:
	errors.clear()
	_loaded = false
	_items.clear()
	_recipes.clear()
	_machines.clear()
	_route_tiles.clear()
	_balance.clear()
	_npcs.clear()
	_ai_npc_bt.clear()
	var ok := true
	var raw := {}
	for key in FILES.keys():
		var path := root.path_join(FILES[key])
		var parsed = _read_json(path)
		if parsed == null:
			ok = false
			continue
		raw[key] = parsed
	if raw.has("items"):
		if not _index_list(raw["items"], "items", _items, ["id", "name", "kind"]):
			ok = false
	if raw.has("machines"):
		if not _index_list(raw["machines"], "machines", _machines, ["id", "name", "cost"]):
			ok = false
	if raw.has("recipes"):
		if not _index_list(raw["recipes"], "recipes", _recipes, ["id", "inputs", "outputs", "duration"]):
			ok = false
	if raw.has("route_tiles"):
		if not _index_list(raw["route_tiles"], "route_tiles", _route_tiles, ["id", "cost"]):
			ok = false
	if raw.has("npcs"):
		if not _index_list(raw["npcs"], "npcs", _npcs, ["id", "name", "cost"]):
			ok = false
	if raw.has("ai_npc_bt"):
		if raw["ai_npc_bt"] is Dictionary:
			_ai_npc_bt = (raw["ai_npc_bt"] as Dictionary).duplicate(true)
		else:
			errors.append("ai_npc_bt.json 结构错误")
			ok = false
	if raw.has("balance"):
		var bal_doc = raw["balance"]
		if bal_doc is Dictionary and bal_doc.has("balance") and bal_doc["balance"] is Dictionary:
			_balance = bal_doc["balance"]
		elif bal_doc is Dictionary:
			_balance = bal_doc
		else:
			errors.append("balance.json 结构错误")
			ok = false
		for required in ["day_seconds", "night_seconds", "starting_cash", "starting_workers"]:
			if not _balance.has(required):
				errors.append("balance.json 缺少字段: %s" % required)
				ok = false
	if ok:
		_validate_refs()
		if not errors.is_empty():
			ok = false
	_loaded = ok
	return ok

func is_loaded() -> bool:
	return _loaded

func get_item(id: String) -> Dictionary:
	return _items.get(id, {})

func has_item(id: String) -> bool:
	return _items.has(id)

func get_recipe(id: String) -> Dictionary:
	return _recipes.get(id, {})

func get_machine(id: String) -> Dictionary:
	return _machines.get(id, {})

func get_route_tile(id: String) -> Dictionary:
	return _route_tiles.get(id, {})

func get_balance() -> Dictionary:
	return _balance

func get_all_items() -> Dictionary:
	return _items

func get_all_machines() -> Dictionary:
	return _machines

func get_npc(id: String) -> Dictionary:
	return _npcs.get(id, {})

func get_all_npcs() -> Dictionary:
	return _npcs

func get_ai_npc_bt() -> Dictionary:
	return _ai_npc_bt

func _read_json(path: String):
	if not FileAccess.file_exists(path):
		errors.append("文件不存在: %s" % path)
		return null
	var text := FileAccess.get_file_as_string(path)
	var parsed = JSON.parse_string(text)
	if parsed == null:
		errors.append("JSON 解析失败: %s" % path)
		return null
	return parsed

func _index_list(parsed, file_key: String, target: Dictionary, required: Array) -> bool:
	var ok := true
	var list = parsed.get(file_key, null) if parsed is Dictionary else parsed
	if not (list is Array):
		errors.append("%s.json 顶层缺少数组 '%s'" % [file_key, file_key])
		return false
	for entry in list:
		if not (entry is Dictionary) or not entry.has("id"):
			errors.append("%s.json 存在缺少 id 的条目" % file_key)
			ok = false
			continue
		for field in required:
			if not entry.has(field):
				errors.append("%s.json 条目 %s 缺少字段 %s" % [file_key, entry["id"], field])
				ok = false
		var id: String = String(entry["id"])
		if target.has(id):
			errors.append("%s.json 重复 id: %s" % [file_key, id])
			ok = false
			continue
		target[id] = entry
	return ok

func _validate_refs() -> void:
	for rid in _recipes.keys():
		var recipe: Dictionary = _recipes[rid]
		var machine_id := String(recipe.get("machine", ""))
		if not _machines.has(machine_id) and recipe.get("kind", "craft") == "craft":
			errors.append("recipe %s 引用了不存在的机器 %s" % [rid, machine_id])
		for item_id in recipe.get("inputs", {}).keys():
			if not _items.has(item_id):
				errors.append("recipe %s 输入引用了不存在的物品 %s" % [rid, item_id])
		for item_id in recipe.get("outputs", {}).keys():
			if not _items.has(item_id):
				errors.append("recipe %s 输出引用了不存在的物品 %s" % [rid, item_id])
		if float(recipe.get("duration", 0.0)) <= 0.0:
			errors.append("recipe %s 的 duration 必须 > 0" % rid)
	for mid in _machines.keys():
		var machine: Dictionary = _machines[mid]
		var recipe_id := String(machine.get("recipe", ""))
		if recipe_id != "" and not _recipes.has(recipe_id):
			errors.append("machine %s 引用了不存在的配方 %s" % [mid, recipe_id])
