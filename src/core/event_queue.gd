extends RefCounted
## 事件队列：Sim 内只追加，由 SimBridge 每帧 drain 后派发给 view/ui。

const MAX_PENDING := 4096

var _items: Array[Dictionary] = []
var dropped: int = 0

func emit(type: StringName, payload: Dictionary = {}) -> void:
	if _items.size() >= MAX_PENDING:
		# 上限保护：丢最旧的，防止 view 未消费时无限增长
		_items.pop_front()
		dropped += 1
	_items.append({"type": type, "payload": payload})

func drain() -> Array[Dictionary]:
	var out := _items
	_items = []
	return out

func pending_count() -> int:
	return _items.size()
