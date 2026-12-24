@tool
extends "res://src/prefabs/prefab_base.gd"
## 房间单元预制体（res://src/prefabs/room_unit.tscn）。
##
## 一个 8×8 格的单房间：一整块平地板 + 4 根承重柱（室内柱网交点 (2,2)/(6,2)/(2,6)/(6,6)，
## 即相对房间中心 (±2, ±2)）。
## 墙体只能接在承重柱上：四根柱正好是 4×4 房屋的四个角，墙体沿柱心连线布置（柱到柱 4 格，
## mall_wall_4；柱到门框 1 格，mall_wall_1），两端都落在柱身 / 门框上，围成 4×4 的房屋；
## 南侧居中留 2 格门洞（两扇 mall_door）。墙体与承重柱等高（1.56）。
## owned = false（未购买）：只有平地板和承重柱；owned = true（已购买）：显示 4×4 房间的墙壁与门框。

const ROOM_SIZE := 8
## 4 根承重柱相对房间中心的偏移（世界坐标 x/z，格点间距 1）。
const COLUMN_OFFSETS: Array[Vector2i] = [Vector2i(-2, -2), Vector2i(2, -2), Vector2i(-2, 2), Vector2i(2, 2)]

@export var owned: bool = false:
	set(v):
		owned = v
		_apply_owned()

func _ready() -> void:
	_apply_owned()

## 按 owned 显示/隐藏墙壁与门框。
func _apply_owned() -> void:
	var walls := get_node_or_null("Walls")
	if walls != null:
		walls.visible = owned
