extends "res://src/sim/system_base.gd"
## S3 VerticalBelt — 垂直传送带（提升带），连接上下相邻两层同坐标格（待 Wave 1b 实现）

const MODULE_ID := "S3_vertical_belt"

func module_id() -> String:
	return MODULE_ID
