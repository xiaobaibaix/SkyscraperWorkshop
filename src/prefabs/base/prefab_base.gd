extends Node3D
## 预制体场景（res://src/prefabs/*.tscn）基类。
##
## 约定：物体的外观（网格、尺寸、节点结构、基础材质）全部写在 .tscn 里，可在编辑器直接查看和修改；
## 本脚本只提供运行时需要的轻量操作：方向箭头旋转、单节点着色、悬停高亮材质覆盖。

const Protocol = preload("res://src/core/protocol.gd")

## 悬停预览中按节点名前缀区分「强调色」部件（箭头、顶盖、立柱 / 屏幕等）。
const ACCENT_PREFIXES := ["Arrow", "Top", "Accent"]

static var _mat_cache: Dictionary = {}

## 共享的 StandardMaterial3D（按颜色 + 自发光强度缓存）。
static func shared_mat(color: Color, emission: float = 0.0) -> StandardMaterial3D:
	var key := "%d:%d" % [color.to_rgba32(), int(round(emission * 100.0))]
	if _mat_cache.has(key):
		return _mat_cache[key]
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = 0.82
	m.metallic = 0.0
	if emission > 0.0:
		m.emission_enabled = true
		m.emission = color
		m.emission_energy_multiplier = emission
	_mat_cache[key] = m
	return m

## 2D 方向 → 锥体（默认指向 +Y）的欧拉旋转。
static func dir_rotation(dir: int) -> Vector3:
	match dir:
		Protocol.DIR_NORTH:
			return Vector3(-PI / 2.0, 0.0, 0.0)
		Protocol.DIR_EAST:
			return Vector3(0.0, 0.0, -PI / 2.0)
		Protocol.DIR_SOUTH:
			return Vector3(PI / 2.0, 0.0, 0.0)
		Protocol.DIR_WEST:
			return Vector3(0.0, 0.0, PI / 2.0)
	return Vector3.ZERO

## 旋转名为 Arrow 的子节点（若有）指向 2D 方向；dir 非法时隐藏箭头。
func set_arrow_dir(dir: int) -> void:
	var arrow := get_node_or_null("Arrow") as Node3D
	if arrow == null:
		return
	if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST:
		arrow.rotation = dir_rotation(dir)
		arrow.visible = true
	else:
		arrow.visible = false

## 给指定子节点（MeshInstance3D）套用共享材质（按颜色缓存）。
func set_node_color(node_name: String, color: Color, emission: float = 0.0) -> void:
	var mi := get_node_or_null(node_name) as MeshInstance3D
	if mi == null:
		return
	mi.material_override = shared_mat(color, emission)

## 悬停预览：用高亮材质覆盖本物体全部 MeshInstance3D（不投影）；Arrow/Top/Accent 部件用 accent_mat。
func apply_hover_materials(body_mat: Material, accent_mat: Material) -> void:
	_apply_hover_recursive(self, body_mat, accent_mat)

func _apply_hover_recursive(node: Node, body_mat: Material, accent_mat: Material) -> void:
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		mi.material_override = accent_mat if _is_accent_name(String(mi.name)) else body_mat
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	for c in node.get_children():
		_apply_hover_recursive(c, body_mat, accent_mat)

static func _is_accent_name(node_name: String) -> bool:
	for p in ACCENT_PREFIXES:
		if node_name.begins_with(p):
			return true
	return false
