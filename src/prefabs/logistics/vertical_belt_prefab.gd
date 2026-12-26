extends "res://src/prefabs/base/prefab_base.gd"
## 垂直传送带预制体（vertical_belt / vertical_belt_tall / vertical_belt_hole）：
## 绿色立柱 + 方向色块；旧版 vertical_belt.tscn 用箭头锥体 Arrow，新版 tall/hole 用方形色块 Accent。
## configure(dir) 按 Protocol.VERT_UP / VERT_DOWN 切换方向：上行绿色、下行蓝色（Arrow 同时翻转朝向）。

const COL_VERT_UP := Color(0.50, 0.93, 0.65)
const COL_VERT_DOWN := Color(0.43, 0.74, 0.93)

func configure(dir: int) -> void:
	var down := dir == Protocol.VERT_DOWN
	var arrow := get_node_or_null("Arrow") as MeshInstance3D
	if arrow != null:
		if down:
			arrow.rotation = Vector3(PI, 0.0, 0.0)
			arrow.material_override = shared_mat(COL_VERT_DOWN, 0.35)
		else:
			arrow.rotation = Vector3.ZERO
			arrow.material_override = shared_mat(COL_VERT_UP, 0.35)
	# 方形方向色块（柱顶盖 / 孔心方块）：上行绿色、下行蓝色
	var accent := get_node_or_null("Accent") as MeshInstance3D
	if accent != null:
		accent.material_override = shared_mat(COL_VERT_DOWN if down else COL_VERT_UP, 0.35)
