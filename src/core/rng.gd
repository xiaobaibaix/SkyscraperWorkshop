extends RefCounted
## 确定性随机：由世界种子派生「每系统独立流」，避免模块间共享随机数导致顺序耦合。

var world_seed: int = 0
var _streams: Dictionary = {}

func _init(p_world_seed: int = 1) -> void:
	world_seed = p_world_seed

func for_system(system_name: String) -> RandomNumberGenerator:
	if _streams.has(system_name):
		return _streams[system_name]
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("%d:%s" % [world_seed, system_name])
	_streams[system_name] = rng
	return rng
