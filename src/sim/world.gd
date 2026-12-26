extends RefCounted
## SimWorld：模拟内核门面。
## 负责：命令队列派发、固定顺序执行各 System、事件队列、只读查询入口、存档汇总。
## 契约：本文件由主 agent 拥有；子系统只实现 SystemBase 接口，不直接互相调用。

const Protocol = preload("res://src/core/protocol.gd")
const Rng = preload("res://src/core/rng.gd")
const CommandQueue = preload("res://src/core/command_queue.gd")
const EventQueue = preload("res://src/core/event_queue.gd")
const DataRegistry = preload("res://src/core/data_registry.gd")

const SYSTEM_SCRIPTS := {
	"S10_day_cycle": preload("res://src/sim/schedule/day_cycle_system.gd"),
	"S6_workforce": preload("res://src/sim/workforce/workforce_system.gd"),
	"S4_production": preload("res://src/sim/production/production_system.gd"),
	"S3_vertical_belt": preload("res://src/sim/logistics/vertical_belt_system.gd"),
	"S2_belt": preload("res://src/sim/logistics/belt_system.gd"),
	"S7_retail": preload("res://src/sim/retail/retail_system.gd"),
	"S8_customer": preload("res://src/sim/customer/customer_system.gd"),
	"S5_recycle": preload("res://src/sim/recycle/recycle_system.gd"),
	"S9_economy": preload("res://src/sim/economy/economy_system.gd"),
	"S11_npc": preload("res://src/sim/npc/npc_system.gd"),
	"S12_ai_npc": preload("res://src/sim/ai/ai_npc_system.gd"),
	"S1_grid": preload("res://src/sim/grid/grid_system.gd"),
}

var world_seed: int = 1
var tick: int = 0
var rng
var data
var commands
var events
var systems: Array = []
var _by_id: Dictionary = {}
var _ready: bool = false

func _init(p_seed: int = 1) -> void:
	world_seed = p_seed
	rng = Rng.new(world_seed)
	commands = CommandQueue.new()
	events = EventQueue.new()
	data = DataRegistry.new()

## 初始化数据与全部默认系统，并调用各 system.setup(self)。返回数据加载是否成功。
func setup(data_root: String = "res://src/data") -> bool:
	var ok: bool = data.load_all(data_root)
	if systems.is_empty():
		for module_id in Protocol.SYSTEM_ORDER:
			if not SYSTEM_SCRIPTS.has(module_id):
				events.emit(Protocol.EVT_COMMAND_REJECTED, {"type": &"<boot>", "reason": "missing script for " + module_id})
				ok = false
				continue
			add_system(SYSTEM_SCRIPTS[module_id].new())
	for s in systems:
		s.setup(self)
	_ready = true
	return ok

## 供测试或扩展注册自有系统（按调用顺序参与 step；命令分发也按此顺序尝试）。
func add_system(system) -> void:
	systems.append(system)
	_by_id[system.module_id()] = system

func get_system(module_id: String):
	return _by_id.get(module_id, null)

func is_ready() -> bool:
	return _ready

## UI/View 入队命令；下一个 step 开始时统一应用。
func queue_command(type: StringName, payload: Dictionary = {}) -> void:
	commands.push(type, payload)

## 执行一个模拟 tick：应用命令 → 依序 step → tick 计数 +1。
func step() -> void:
	var pending: Array[Dictionary] = commands.drain()
	for cmd in pending:
		_dispatch_command(cmd["type"], cmd["payload"])
	for s in systems:
		s.step(tick)
	tick += 1

## 取出并清空本 tick 累积的事件，供 SimBridge 派发。
func drain_events() -> Array[Dictionary]:
	return events.drain()

func _dispatch_command(type: StringName, payload: Dictionary) -> bool:
	for s in systems:
		if s.handle_command(type, payload):
			return true
	events.emit(Protocol.EVT_COMMAND_REJECTED, {"type": type, "reason": "unhandled_command", "payload": payload})
	return false

## 汇总存档：仅聚合各系统 to_dict()，不含渲染信息。
func to_dict() -> Dictionary:
	var sys_state := {}
	for s in systems:
		sys_state[s.module_id()] = s.to_dict()
	return {
		"version": 1,
		"world_seed": world_seed,
		"tick": tick,
		"systems": sys_state,
	}

func from_dict(d: Dictionary) -> bool:
	if not d.has("systems") or not (d["systems"] is Dictionary):
		return false
	world_seed = int(d.get("world_seed", world_seed))
	tick = int(d.get("tick", 0))
	rng = Rng.new(world_seed)
	var sys_state: Dictionary = d["systems"]
	for s in systems:
		var mid: String = s.module_id()
		if sys_state.has(mid):
			if not s.from_dict(sys_state[mid]):
				return false
	return true
