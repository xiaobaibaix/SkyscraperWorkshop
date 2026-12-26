@tool
extends "res://src/prefabs/base/prefab_base.gd"
## 机器预制体（machine.tscn）：Body / Top / Chimney 三个网格，按 machine_id 着色。
## 编辑器里改 machine_id 即可预览对应机器的配色；运行时调用 configure(mid)。

const MACHINE_COLORS := {
	"mill": Color(0.55, 0.36, 0.17),
	"kneader": Color(0.24, 0.44, 0.77),
	"bread_oven": Color(0.88, 0.50, 0.18),
	"cake_oven": Color(0.88, 0.44, 0.65),
	"scrap_recycler": Color(0.48, 0.51, 0.56),
	"cash_recycler": Color(0.62, 0.60, 0.52),
}
const MACHINE_DEFAULT_COLOR := Color(0.60, 0.62, 0.66)

@export var machine_id: String = "mill":
	set(v):
		machine_id = v
		if is_node_ready():
			_apply_machine_colors()

func _ready() -> void:
	_apply_machine_colors()

func configure(mid: String) -> void:
	machine_id = mid
	_apply_machine_colors()

func _apply_machine_colors() -> void:
	if not is_node_ready():
		return
	var col: Color = MACHINE_COLORS.get(machine_id, MACHINE_DEFAULT_COLOR)
	set_node_color("Body", col, 0.0)
	set_node_color("Top", col.lightened(0.22), 0.0)
	set_node_color("Chimney", col.lightened(0.1), 0.0)
