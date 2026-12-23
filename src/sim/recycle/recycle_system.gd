extends "res://src/sim/system_base.gd"
## S5 FreshnessRecycling — 保质期、临期折扣、过期→待回收物、废料/低价回收（待 Wave 1a 实现）

const MODULE_ID := "S5_recycle"

func module_id() -> String:
	return MODULE_ID
