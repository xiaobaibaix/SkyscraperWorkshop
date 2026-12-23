extends "res://src/sim/system_base.gd"
## S10 DayCycle — 昼夜周期（默认 600s 白班 + 600s 夜班）、天数、时段事件（待 Wave 1a 实现）

const MODULE_ID := "S10_day_cycle"

func module_id() -> String:
	return MODULE_ID
