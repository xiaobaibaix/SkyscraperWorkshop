extends "res://src/sim/system_base.gd"
## 测试用探针系统：验证命令分发、事件、确定性、存档。

var _world
var value: int = 0

func module_id() -> String:
	return "probe"

func setup(world) -> void:
	_world = world

func step(_tick: int) -> void:
	value += _world.rng.for_system("probe").randi() % 100

func handle_command(type: StringName, _payload: Dictionary) -> bool:
	if type == &"probe_ping":
		_world.events.emit(&"probe_pong", {"ok": true})
		return true
	return false

func to_dict() -> Dictionary:
	return {"value": value}

func from_dict(d: Dictionary) -> bool:
	if not d.has("value"):
		return false
	value = int(d["value"])
	return true
