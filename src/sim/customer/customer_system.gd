extends "res://src/sim/system_base.gd"
## S8 CustomerFlow — 顾客通道/扶梯/出入口图、流场缓存、顾客生成/沿路购买/离开（待 Wave 1b 实现）

const MODULE_ID := "S8_customer"

func module_id() -> String:
	return MODULE_ID
