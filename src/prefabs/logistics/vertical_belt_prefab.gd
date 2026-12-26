extends "res://src/prefabs/base/prefab_base.gd"
## 垂直传送带预制体（vertical_belt.tscn）：绿色立柱 + 上/下箭头。
## configure(dir) 按 Protocol.VERT_UP / VERT_DOWN 切换箭头朝向与配色。

const COL_VERT_UP := Color(0.50, 0.93, 0.65)
const COL_VERT_DOWN := Color(0.43, 0.74, 0.93)

func configure(dir: int) -> void:
	var arrow := get_node_or_null("Arrow") as MeshInstance3D
	if arrow == null:
		return
	if dir == Protocol.VERT_DOWN:
		arrow.rotation = Vector3(PI, 0.0, 0.0)
		arrow.material_override = shared_mat(COL_VERT_DOWN, 0.35)
	else:
		arrow.rotation = Vector3.ZERO
		arrow.material_override = shared_mat(COL_VERT_UP, 0.35)
