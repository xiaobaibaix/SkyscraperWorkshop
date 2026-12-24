extends SceneTree
## 生成商场平面预览场景（设计稿）：src/scenes/mall_map_preview.tscn。
##
## 数据来自 res://src/data/mall_map.json：
##   - units：以 8×8 房间单元（res://src/prefabs/room_unit.tscn，平地板 + 4 根承重柱）为粒度的楼体布局（'#' 为地板单元）；
##   - rooms：已购买的房间区域——相邻的若干地板单元组成的矩形 rect [ux, uy, uw, uh] + 门洞 doors；
##     墙体沿该区域“最外圈承重柱”的柱心连线拼出（柱间距 4 格，用分单元墙体预制体 mall_wall_1/2/4 + mall_door）：
##     例如 2×2 个相邻地板单元 → 最外圈柱线围成 12×12 的房间（每边 3 个 4 格跨间），门洞所在跨间用 1/2 格墙片补齐。
## 未购买的单元只有一块 8×8 平地板 + 4 根承重柱。
## 生成的 .tscn 是静态场景：在编辑器里直接打开即可看效果，运行时带正俯视相机 + 拖拽平移/滚轮缩放。
## 重新生成：
##   godot --headless --path . --script res://tools/gen_map_preview.gd
## 可选参数：`-- --out=res://some/path.tscn` 改输出路径。
## 注意：最终 .tscn 可在编辑器里手工微调；本脚本只用于整体重建。

const DATA_PATH := "res://src/data/mall_map.json"
const OUT_PATH := "res://src/scenes/mall_map_preview.tscn"
const PREVIEW_SCRIPT := "res://src/view/mall_map_preview.gd"
const PREFAB_ROOM_UNIT := "res://src/prefabs/room_unit.tscn"
const PREFAB_WALL := "res://src/prefabs/mall_wall_%d.tscn"
const PREFAB_DOOR := "res://src/prefabs/mall_door.tscn"

## 正俯视正交相机的高度与默认可见高度（世界单位）；高度只影响裁剪/阴影，不影响正交投影大小。
const CAM_HEIGHT := 28.0
const CAM_SIZE_MIN := 10.0
const CAM_SIZE_MAX := 80.0
const CAM_MARGIN := 6.0

## 与 prototype_view.tscn 一致的白班天光/太阳参数。
const DAY_BG := Color(0.76, 0.87, 0.94)
const DAY_AMB := Color(1.0, 0.95, 0.88)
const DAY_AMB_E := 0.95
const DAY_SUN := Color(1.0, 0.93, 0.80)
const DAY_SUN_E := 1.25

## 数据 / 名称里的门朝向 → 内部边代号。
const SIDE_CODE := {"north": "N", "south": "S", "west": "W", "east": "E"}

var _out_path := OUT_PATH

func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--out="):
			_out_path = a.substr(6).strip_edges()
	var raw := FileAccess.get_file_as_string(DATA_PATH)
	var doc = JSON.parse_string(raw)
	if not (doc is Dictionary):
		push_error("[gen_map_preview] 无法解析 %s" % DATA_PATH)
		quit(1)
		return
	var room_scene = load(PREFAB_ROOM_UNIT)
	if not (room_scene is PackedScene):
		push_error("[gen_map_preview] 房间单元预制体缺失: %s" % PREFAB_ROOM_UNIT)
		quit(1)
		return
	var wall_scenes := {}
	for n in [1, 2, 4]:
		var ws = load(PREFAB_WALL % n)
		if not (ws is PackedScene):
			push_error("[gen_map_preview] 墙体预制体缺失: %s" % (PREFAB_WALL % n))
			quit(1)
			return
		wall_scenes[n] = ws
	var door_scene = load(PREFAB_DOOR)
	if not (door_scene is PackedScene):
		push_error("[gen_map_preview] 门框预制体缺失: %s" % PREFAB_DOOR)
		quit(1)
		return
	var root := _build(doc, room_scene, wall_scenes, door_scene)
	_save(root)
	quit(0)

func _build(doc: Dictionary, room_scene: PackedScene, wall_scenes: Dictionary, door_scene: PackedScene) -> Node3D:
	var room_size := int(doc.get("room_size", 8))
	var rows_raw = doc.get("units", [])
	var rows: Array = []
	if rows_raw is Array:
		for r in rows_raw:
			rows.append(String(r))
	var units_h := rows.size()
	var units_w := 0
	for r in rows:
		units_w = maxi(units_w, String(r).length())
	if room_size <= 0 or units_w <= 0 or units_h <= 0:
		push_error("[gen_map_preview] units 布局不合法: %dx%d room_size=%d" % [units_w, units_h, room_size])
		return Node3D.new()
	var w := units_w * room_size
	var h := units_h * room_size

	var root := Node3D.new()
	root.name = "MallMapPreview"
	if ResourceLoader.exists(PREVIEW_SCRIPT):
		root.set_script(load(PREVIEW_SCRIPT))
	root.set_meta("map_w", w)
	root.set_meta("map_h", h)
	root.set_meta("room_size", room_size)
	root.set_meta("source_data", DATA_PATH)

	# ---- 正俯视相机（朝向固定，不可旋转） ----
	var cam := Camera3D.new()
	cam.name = "OrthoCamera"
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.size = _fit_cam_size(w, h)
	cam.near = 0.1
	cam.far = 200.0
	cam.current = true
	var top_down := Basis(Vector3(1, 0, 0), Vector3(0, 0, -1), Vector3(0, 1, 0))
	cam.transform = Transform3D(top_down, Vector3(0.0, CAM_HEIGHT, 0.0))
	root.add_child(cam)

	# ---- 太阳 + 环境（白班） ----
	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.rotation_degrees = Vector3(-52.0, -38.0, 0.0)
	sun.light_color = DAY_SUN
	sun.light_energy = DAY_SUN_E
	sun.shadow_enabled = true
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	sun.directional_shadow_max_distance = 90.0
	sun.shadow_opacity = 0.5
	root.add_child(sun)

	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = DAY_BG
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = DAY_AMB
	env.ambient_light_energy = DAY_AMB_E
	env.ambient_light_sky_contribution = 0.0
	var we := WorldEnvironment.new()
	we.name = "WorldEnvironment"
	we.environment = env
	root.add_child(we)

	# ---- 地板单元：每个 '#' 实例化一个 8×8 房间单元预制体（平地板 + 4 根承重柱） ----
	var map := Node3D.new()
	map.name = "Map"
	root.add_child(map)
	var rooms_root := Node3D.new()
	rooms_root.name = "Rooms"
	map.add_child(rooms_root)

	var unit_count := 0
	for uy in units_h:
		for ux in units_w:
			if not _unit_present(rows, units_w, units_h, ux, uy):
				continue
			var unit_cell := Vector2i(ux, uy)
			var rn := room_scene.instantiate() as Node3D
			rn.name = "Room_%d_%d" % [ux, uy]
			rn.position = Vector3(
				float(ux * room_size) - float(w) / 2.0 + float(room_size) / 2.0,
				0.0,
				float(uy * room_size) - float(h) / 2.0 + float(room_size) / 2.0)
			rn.set_meta("unit", unit_cell)
			rooms_root.add_child(rn)
			unit_count += 1

	# ---- 已购买房间的墙体/门框：沿房间区域最外圈承重柱的柱心连线围合 ----
	# 区域 [ux, uy, uw, uh] 的最外圈柱线：x0 = ux*8 + 2 - W/2，x1 = (ux+uw)*8 - 2 - W/2（z 同理）。
	# 相邻柱间距 4 格，每条边由 (2*units - 1) 个 4 格跨间组成；门洞所在跨间拆成 1/2 格墙片 + 门框。
	var room_walls_root := Node3D.new()
	room_walls_root.name = "RoomWalls"
	map.add_child(room_walls_root)
	var room_doors_root := Node3D.new()
	room_doors_root.name = "RoomDoors"
	map.add_child(room_doors_root)
	var room_wall_count := 0
	var room_door_count := 0
	var room_count := 0
	var rooms_raw = doc.get("rooms", [])
	if rooms_raw is Array:
		for rm in rooms_raw:
			if not (rm is Dictionary):
				continue
			var rd: Dictionary = rm
			var room_id := String(rd.get("id", "room%d" % room_count))
			var rect: Array = rd.get("rect", [])
			if rect.size() != 4:
				push_error("[gen_map_preview] room %s rect 不合法" % room_id)
				continue
			var ux0 := int(rect[0])
			var uy0 := int(rect[1])
			var uw := int(rect[2])
			var uh := int(rect[3])
			if uw <= 0 or uh <= 0:
				continue
			var region_ok := true
			for yy in range(uy0, uy0 + uh):
				for xx in range(ux0, ux0 + uw):
					if not _unit_present(rows, units_w, units_h, xx, yy):
						region_ok = false
			if not region_ok:
				push_error("[gen_map_preview] room %s 超出楼体范围" % room_id)
				continue
			var x0 := float(ux0 * room_size + 2) - float(w) / 2.0
			var x1 := float((ux0 + uw) * room_size - 2) - float(w) / 2.0
			var z0 := float(uy0 * room_size + 2) - float(h) / 2.0
			var z1 := float((uy0 + uh) * room_size - 2) - float(h) / 2.0
			var span_x := int(round(x1 - x0))
			var span_z := int(round(z1 - z0))
			var side_len := {"N": span_x, "S": span_x, "W": span_z, "E": span_z}
			var fill := {}
			for sn in ["N", "S", "W", "E"]:
				var arr: Array = []
				arr.resize(int(side_len[sn]))
				arr.fill(true)
				fill[sn] = arr
			var valid_doors: Array = []
			var doors: Array = rd.get("doors", [])
			for d in doors:
				if not (d is Dictionary):
					continue
				var dd: Dictionary = d
				var dside_name := String(dd.get("side", ""))
				var dside := String(SIDE_CODE.get(dside_name, ""))
				var doff := int(dd.get("offset", 0))
				var dwid := int(dd.get("width", 1))
				if dside == "" or not side_len.has(dside) or dwid <= 0 or doff < 0 or doff + dwid > int(side_len[dside]):
					push_error("[gen_map_preview] room %s 门洞不合法: %s" % [room_id, str(dd)])
					continue
				for k in dwid:
					fill[dside][doff + k] = false
				valid_doors.append([dside, doff, dwid])
			var piece_index := 0
			for sn in ["N", "S", "W", "E"]:
				var arr: Array = fill[sn]
				var bays := int(arr.size()) / 4
				for b in bays:
					var base := b * 4
					var i := 0
					while i < 4:
						if not bool(arr[base + i]):
							i += 1
							continue
						var run_start := base + i
						var run_len := 0
						while i < 4 and bool(arr[base + i]):
							run_len += 1
							i += 1
						# 连续墙段拆成 4 / 2 / 1 格墙片（4 格片两端落在承重柱上）
						var pos_cells := run_start
						var remaining := run_len
						while remaining > 0:
							var piece_len := 1
							if remaining >= 4:
								piece_len = 4
							elif remaining >= 2:
								piece_len = 2
							var mid := float(pos_cells) + float(piece_len) * 0.5
							var pos := Vector3.ZERO
							var rot_y := 0.0
							match sn:
								"N":
									pos = Vector3(x0 + mid, 0.0, z0)
								"S":
									pos = Vector3(x0 + mid, 0.0, z1)
								"W":
									pos = Vector3(x0, 0.0, z0 + mid)
									rot_y = PI / 2.0
								"E":
									pos = Vector3(x1, 0.0, z0 + mid)
									rot_y = PI / 2.0
							var wp = (wall_scenes[piece_len] as PackedScene).instantiate() as Node3D
							wp.name = "Wall_%s_%s_%d" % [room_id, sn, piece_index]
							wp.position = pos
							wp.rotation = Vector3(0.0, rot_y, 0.0)
							room_walls_root.add_child(wp)
							room_wall_count += 1
							piece_index += 1
							pos_cells += piece_len
							remaining -= piece_len
			for vd in valid_doors:
				var dside := String(vd[0])
				var doff := int(vd[1])
				var dwid := int(vd[2])
				for k in dwid:
					var along := float(doff + k) + 0.5
					var pos := Vector3.ZERO
					var rot_y := 0.0
					match dside:
						"N":
							pos = Vector3(x0 + along, 0.0, z0)
						"S":
							pos = Vector3(x0 + along, 0.0, z1)
						"W":
							pos = Vector3(x0, 0.0, z0 + along)
							rot_y = PI / 2.0
						"E":
							pos = Vector3(x1, 0.0, z0 + along)
							rot_y = PI / 2.0
					var dr := door_scene.instantiate() as Node3D
					dr.name = "Door_%s_%s_%d" % [room_id, dside, k]
					dr.position = pos
					dr.rotation = Vector3(0.0, rot_y, 0.0)
					room_doors_root.add_child(dr)
					room_door_count += 1
			room_count += 1

	# ---- 最外层围墙：楼体轮廓外圈（相邻地板单元缺失的边）围一圈 4 格墙，高与承重柱齐平 ----
	# 每个单元边长 8 格 = 两块 4 格墙；相邻单元若也在楼内则这一面不设外墙。
	var outer_root := Node3D.new()
	outer_root.name = "OuterWalls"
	map.add_child(outer_root)
	var outer_count := 0
	var side_len := float(room_size)
	var outer_wall_scene: PackedScene = wall_scenes[4]
	for uy in units_h:
		for ux in units_w:
			if not _unit_present(rows, units_w, units_h, ux, uy):
				continue
			var cx := float(ux * room_size) - float(w) / 2.0 + side_len / 2.0
			var cz := float(uy * room_size) - float(h) / 2.0 + side_len / 2.0
			var sides := [
				["N", Vector2i(0, -1)],
				["S", Vector2i(0, 1)],
				["W", Vector2i(-1, 0)],
				["E", Vector2i(1, 0)],
			]
			for sd in sides:
				var side := String(sd[0])
				var nb: Vector2i = Vector2i(ux, uy) + (sd[1] as Vector2i)
				if _unit_present(rows, units_w, units_h, nb.x, nb.y):
					continue
				for half in 2:
					var offset: float = -2.0 + 4.0 * float(half)
					var pos := Vector3.ZERO
					var rot_y := 0.0
					match side:
						"N":
							pos = Vector3(cx + offset, 0.0, cz - side_len / 2.0)
						"S":
							pos = Vector3(cx + offset, 0.0, cz + side_len / 2.0)
						"W":
							pos = Vector3(cx - side_len / 2.0, 0.0, cz + offset)
							rot_y = PI / 2.0
						"E":
							pos = Vector3(cx + side_len / 2.0, 0.0, cz + offset)
							rot_y = PI / 2.0
					var ow = outer_wall_scene.instantiate() as Node3D
					ow.name = "OuterWall_%s_%d_%d_%s" % [side, ux, uy, "A" if half == 0 else "B"]
					ow.position = pos
					ow.rotation = Vector3(0.0, rot_y, 0.0)
					outer_root.add_child(ow)
					outer_count += 1

	print("[gen_map_preview] map %dx%d cells (%dx%d room units): floor_units=%d rooms=%d room_walls=%d room_doors=%d outer_walls=%d" % [w, h, units_w, units_h, unit_count, room_count, room_wall_count, room_door_count, outer_count])
	return root

## 某个房间单元坐标是否在楼体内（'#'）。
func _unit_present(rows: Array, units_w: int, units_h: int, ux: int, uy: int) -> bool:
	if ux < 0 or uy < 0 or ux >= units_w or uy >= units_h:
		return false
	var row := String(rows[uy])
	return ux < row.length() and row[ux] == "#"

## 让正交相机默认可见范围完整容纳楼体（按常见的 16:10 游戏窗口估算，留出边距）。
func _fit_cam_size(w: int, h: int) -> float:
	var aspect := 1.6
	var need_h := float(h) + CAM_MARGIN
	var need_w := (float(w) + CAM_MARGIN) / aspect
	return clampf(maxf(need_h, need_w), CAM_SIZE_MIN, CAM_SIZE_MAX)

func _save(root: Node) -> void:
	_own(root, root)
	var ps := PackedScene.new()
	var err: int = ps.pack(root)
	if err != OK:
		push_error("[gen_map_preview] pack failed (%d)" % err)
		root.free()
		return
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_out_path.get_base_dir()))
	err = ResourceSaver.save(ps, _out_path)
	print("[gen_map_preview] %s -> %s" % [_out_path, "ok" if err == OK else "ERR %d" % err])
	root.free()

func _own(node: Node, owner: Node) -> void:
	for c in node.get_children():
		c.owner = owner
		if c != owner and c.scene_file_path != "":
			continue
		_own(c, owner)
