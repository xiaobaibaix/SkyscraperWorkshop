extends RefCounted
## 命令队列：UI/View 只入队，SimWorld 在每个 tick 开始统一派发。

var _items: Array[Dictionary] = []

func push(type: StringName, payload: Dictionary = {}) -> void:
	_items.append({"type": type, "payload": payload})

func drain() -> Array[Dictionary]:
	var out := _items
	_items = []
	return out

func pending_count() -> int:
	return _items.size()
