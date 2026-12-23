extends RefCounted
## 所有模拟系统的基类（契约）。
## 模块只覆写需要的方法；不得在 sim/ 内引用 Node / Input / SceneTree / 真实时间。

func module_id() -> String:
	return ""

## world 尚未注册完时调用一次；此时 world.systems 已全部创建。
func setup(_world) -> void:
	pass

## 每个 tick 调用一次，顺序由 SimWorld 固定（见 Protocol.SYSTEM_ORDER）。
func step(_tick: int) -> void:
	pass

## 返回 true 表示已处理该命令；未处理返回 false（全部系统都 false 时 world 会发出 CommandRejected）。
func handle_command(_type: StringName, _payload: Dictionary) -> bool:
	return false

## 存档：返回可 JSON 序列化的状态字典。
func to_dict() -> Dictionary:
	return {}

## 读档：成功返回 true；失败不得留下半截状态。
func from_dict(_d: Dictionary) -> bool:
	return true
