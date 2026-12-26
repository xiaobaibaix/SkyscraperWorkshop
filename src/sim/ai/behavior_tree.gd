extends RefCounted
## 轻量行为树（纯数据，RefCounted，无 Node / SceneTree / 真实时间）。
##
## 节点返回状态：SUCCESS = 0 / FAILURE = 1 / RUNNING = 2（与内部数值一致）。
## 组合节点：
##   Selector  依次执行子节点，遇到第一个非 FAILURE（SUCCESS 或 RUNNING）即返回；全 FAILURE 返回 FAILURE。
##   Sequence  依次执行子节点，遇到第一个非 SUCCESS（FAILURE 或 RUNNING）即返回；全 SUCCESS 返回 SUCCESS。
##   Inverter  子节点 SUCCESS/FAILURE 互换，RUNNING 原样返回。
## 叶子节点：
##   Condition  调用 fn(ctx)；真返回 SUCCESS，假返回 FAILURE。
##   Action     调用 fn(ctx)；返回 int 状态（0/1/2），或 bool（true=SUCCESS, false=FAILURE）。
## 用法：
##   const BT = preload("res://src/sim/ai/behavior_tree.gd")
##   var root = BT.Selector.new([BT.Sequence.new([BT.Condition.new(...), BT.Action.new(...)])])
##   var status: int = root.tick({"npc": rec})

const SUCCESS := 0
const FAILURE := 1
const RUNNING := 2

class BTNode extends RefCounted:
	func tick(_ctx: Dictionary) -> int:
		return 1

class Selector extends BTNode:
	var children: Array = []
	func _init(p_children: Array = []) -> void:
		children = p_children
	func tick(ctx: Dictionary) -> int:
		for c in children:
			var r: int = int(c.tick(ctx))
			if r != 1:
				return r
		return 1

class Sequence extends BTNode:
	var children: Array = []
	func _init(p_children: Array = []) -> void:
		children = p_children
	func tick(ctx: Dictionary) -> int:
		for c in children:
			var r: int = int(c.tick(ctx))
			if r != 0:
				return r
		return 0

class Inverter extends BTNode:
	var child: BTNode = null
	func _init(p_child: BTNode = null) -> void:
		child = p_child
	func tick(ctx: Dictionary) -> int:
		if child == null:
			return 1
		var r: int = int(child.tick(ctx))
		if r == 0:
			return 1
		if r == 1:
			return 0
		return r

class Condition extends BTNode:
	var fn: Callable
	func _init(p_fn: Callable = Callable()) -> void:
		fn = p_fn
	func tick(ctx: Dictionary) -> int:
		if not fn.is_valid():
			return 1
		var res = fn.call(ctx)
		return 0 if bool(res) else 1

class Action extends BTNode:
	var fn: Callable
	func _init(p_fn: Callable = Callable()) -> void:
		fn = p_fn
	func tick(ctx: Dictionary) -> int:
		if not fn.is_valid():
			return 1
		var res = fn.call(ctx)
		if res is bool:
			return 0 if bool(res) else 1
		if res is int or res is float:
			return int(res)
		return 1
