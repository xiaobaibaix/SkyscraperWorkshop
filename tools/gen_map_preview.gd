extends SceneTree
## 生成商场平面预览场景（设计稿）：src/scenes/mall_map_preview.tscn。
##
## 数据来自 res://src/data/mall_map.json（楼体轮廓 footprint + 已购买房间 rooms）；
## 可见物体全部实例化 res://src/prefabs/mall_*.tscn（地板 / 承重柱 / 墙壁 / 门框）。
## 生成的 .tscn 是静态场景：在编辑器里直接打开即可看效果，运行时带正俯视相机 + 拖拽平移/滚轮缩放。
## 重新生成：
##   godot --headless --path . --script res://tools/gen_map_preview.gd
## 可选参数：`-- --out=res://some/path.tscn` 改输出路径。
## 注意：最终 .tscn 可在编辑器里手工微调；本脚本只用于整体重建。

const DATA_PATH := "res://src/data/mall_map.json"
const OUT_PATH := "res://src/scenes/mall_map_preview.tscn"
const PREVIEW_SCRIPT := "res://src/view/mall_map_preview.gd"

const PREFAB_FLOOR_PLAIN := "res://src/prefabs/mall_floor_plain.tscn"
const PREFAB_FLOOR_ROOM := "res://src/prefabs/mall_floor_room.tscn"
const PREFAB_COLUMN := "res://src/prefabs/mall_column.tscn"
const PREFAB_WALL := "res://src/prefabs/mall_wall.tscn"
const PREFAB_DOOR := "res://src/prefabs/mall_door.tscn"

## 正俯视正交相机的高度与默认可见高度（世界单位）；高度只影响裁剪/阴影，不影响正交投影大小。
const CAM_HEIGHT := 22.0
const CAM_SIZE_DEFAULT := 27.0
const CAM_SIZE_MIN := 8.0
const CAM_SIZE_MAX := 60.0
const CAM_MARGIN := 4.0

## 与 prototype_view.tscn 一致的白班天光/太阳参数。
const DAY_BG := Color(0.76, 0.87, 0.94)
const DAY_AMB := Color(1.0, 0.95, 0.88)
const DAY_AMB_E := 0.95
const DAY_SUN := Color(1.0, 0.93, 0.80)
const DAY_SUN_E := 1.25

var _out_path := OUT_PATH
var _prefabs: Dictionary = {}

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
	_prefabs = {
		"plain": load(PREFAB_FLOOR_PLAIN),
		"room": load(PREFAB_FLOOR_ROOM),
		"column": load(PREFAB_COLUMN),
		"wall": load(PREFAB_WALL),
		"door": load(PREFAB_DOOR),
	}
	for k in _prefabs.keys():
		if not (_prefabs[k] is PackedScene):
			push_error("[gen_map_preview] 预制体缺失: %s" % str(k))
			quit(1)
			return
	var root := _build(doc)
	_save(root)
	quit(0)

func _build(doc: Dictionary) -> Node3D:
	var w := int(doc.get("w", 0))
	var h := int(doc.get("h", 0))
	var rows_raw = doc.get("footprint", [])
	var rows: Array = []
	if rows_raw is Array:
		for r in rows_raw:
			rows.append(String(r))
	if w <= 0 or h <= 0 or rows.size() != h:
		push_error("[gen_map_preview] footprint 尺寸不合法: w=%d h=%d rows=%d" % [w, h, rows.size()])
		h = mini(h, rows.size())

	var root := Node3D.new()
	root.name = "MallMapPreview"
	if ResourceLoader.exists(PREVIEW_SCRIPT):
		root.set_script(load(PREVIEW_SCRIPT))
	root.set_meta("map_w", w)
	root.set_meta("map_h", h)
	root.set_meta("source_data", DATA_PATH)

	# ---- 已购买房间：格子归属 + 门洞边 ----
	var rooms: Array = doc.get("rooms", [])
	var room_of: Dictionary = {}        # Vector2i -> room index
	var door_edges: Dictionary = {}     # "x,y,DIR" -> true
	for ri in rooms.size():
		var room: Dictionary = rooms[ri]
		var rect: Array = room.get("rect", [0, 0, 0, 0])
		var x0 := int(rect[0])
		var y0 := int(rect[1])
		var rw := int(rect[2])
		var rh := int(rect[3])
		for yy in range(y0, y0 + rh):
			for xx in range(x0, x0 + rw):
				if _inside(rows, w, h, xx, yy):
					room_of[Vector2i(xx, yy)] = ri
		var doors: Array = room.get("doors", [])
		for d in doors:
			var dd: Dictionary = d
			var side := String(dd.get("side", ""))
			var off := int(dd.get("offset", 0))
			var wid := int(dd.get("width", 1))
			for k in wid:
				match side:
					"north":
						door_edges["%d,%d,0" % [x0 + off + k, y0]] = true
					"east":
						door_edges["%d,%d,1" % [x0 + rw - 1, y0 + off + k]] = true
					"south":
						door_edges["%d,%d,2" % [x0 + off + k, y0 + rh - 1]] = true
					"west":
						door_edges["%d,%d,3" % [x0, y0 + off + k]] = true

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
	sun.directional_shadow_max_distance = 80.0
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

	var map := Node3D.new()
	map.name = "Map"
	root.add_child(map)

	# ---- 地板：楼体轮廓内每格一块（已购买房间用房间地砖，其余用未购买地坪） ----
	var floor_root := Node3D.new()
	floor_root.name = "Floor"
	map.add_child(floor_root)
	var floor_count := 0
	for y in h:
		for x in w:
			if not _inside(rows, w, h, x, y):
				continue
			var key := "room" if room_of.has(Vector2i(x, y)) else "plain"
			var t := _instance(key, "Floor_%d_%d" % [x, y])
			t.position = Vector3(float(x) - float(w) / 2.0 + 0.5, 0.0, float(y) - float(h) / 2.0 + 0.5)
			floor_root.add_child(t)
			floor_count += 1

	# ---- 承重柱：按 column_step 在格点（格子交点）上布置，轮廓内均布 ----
	var col_root := Node3D.new()
	col_root.name = "Columns"
	map.add_child(col_root)
	var step := maxi(1, int(doc.get("column_step", 2)))
	var col_count := 0
	for j in range(0, h + 1, step):
		for i in range(0, w + 1, step):
			if not _lattice_in_footprint(rows, w, h, i, j):
				continue
			var c := _instance("column", "Col_%d_%d" % [i, j])
			c.position = Vector3(float(i) - float(w) / 2.0, 0.0, float(j) - float(h) / 2.0)
			col_root.add_child(c)
			col_count += 1

	# ---- 墙壁：已购买房间四周的墙（门洞处留空，由门框预制体补上） ----
	var wall_root := Node3D.new()
	wall_root.name = "Walls"
	map.add_child(wall_root)
	var wall_count := 0
	for ri in rooms.size():
		var room: Dictionary = rooms[ri]
		var rect: Array = room.get("rect", [0, 0, 0, 0])
		var x0 := int(rect[0])
		var y0 := int(rect[1])
		var rw := int(rect[2])
		var rh := int(rect[3])
		for yy in range(y0, y0 + rh):
			for xx in range(x0, x0 + rw):
				# 北 / 南：沿 X 的墙；西 / 东：沿 Z 的墙（绕 Y 旋转 90°）。
				if not (xx >= x0 and xx < x0 + rw and yy - 1 >= y0 and yy - 1 < y0 + rh):
					if not door_edges.has("%d,%d,0" % [xx, yy]):
						if _add_wall(wall_root, "Wall_%d_%d_N" % [xx, yy], Vector3(float(xx) - float(w) / 2.0 + 0.5, 0.0, float(yy) - float(h) / 2.0), 0.0):
							wall_count += 1
				if not (xx >= x0 and xx < x0 + rw and yy + 1 >= y0 and yy + 1 < y0 + rh):
					if not door_edges.has("%d,%d,2" % [xx, yy]):
						if _add_wall(wall_root, "Wall_%d_%d_S" % [xx, yy], Vector3(float(xx) - float(w) / 2.0 + 0.5, 0.0, float(yy + 1) - float(h) / 2.0), 0.0):
							wall_count += 1
				if not (xx - 1 >= x0 and xx - 1 < x0 + rw and yy >= y0 and yy < y0 + rh):
					if not door_edges.has("%d,%d,3" % [xx, yy]):
						if _add_wall(wall_root, "Wall_%d_%d_W" % [xx, yy], Vector3(float(xx) - float(w) / 2.0, 0.0, float(yy) - float(h) / 2.0 + 0.5), PI / 2.0):
							wall_count += 1
				if not (xx + 1 >= x0 and xx + 1 < x0 + rw and yy >= y0 and yy < y0 + rh):
					if not door_edges.has("%d,%d,1" % [xx, yy]):
						if _add_wall(wall_root, "Wall_%d_%d_E" % [xx, yy], Vector3(float(xx + 1) - float(w) / 2.0, 0.0, float(yy) - float(h) / 2.0 + 0.5), PI / 2.0):
							wall_count += 1

	# ---- 门框：每个门洞格一个（沿墙方向放一个门框预制体） ----
	var door_root := Node3D.new()
	door_root.name = "Doors"
	map.add_child(door_root)
	var door_count := 0
	for ri in rooms.size():
		var room: Dictionary = rooms[ri]
		var rect: Array = room.get("rect", [0, 0, 0, 0])
		var x0 := int(rect[0])
		var y0 := int(rect[1])
		var rw := int(rect[2])
		var rh := int(rect[3])
		var room_id := String(room.get("id", "room%d" % ri))
		var doors: Array = room.get("doors", [])
		for d in doors:
			var dd: Dictionary = d
			var side := String(dd.get("side", ""))
			var off := int(dd.get("offset", 0))
			var wid := int(dd.get("width", 1))
			for k in wid:
				var pos := Vector3.ZERO
				var rot_y := 0.0
				match side:
					"north":
						pos = Vector3(float(x0 + off + k) - float(w) / 2.0 + 0.5, 0.0, float(y0) - float(h) / 2.0)
					"south":
						pos = Vector3(float(x0 + off + k) - float(w) / 2.0 + 0.5, 0.0, float(y0 + rh) - float(h) / 2.0)
					"west":
						pos = Vector3(float(x0) - float(w) / 2.0, 0.0, float(y0 + off + k) - float(h) / 2.0 + 0.5)
						rot_y = PI / 2.0
					"east":
						pos = Vector3(float(x0 + rw) - float(w) / 2.0, 0.0, float(y0 + off + k) - float(h) / 2.0 + 0.5)
						rot_y = PI / 2.0
					_:
						continue
				var dr := _instance("door", "Door_%s_%s_%d" % [room_id, side, k])
				dr.position = pos
				dr.rotation = Vector3(0.0, rot_y, 0.0)
				door_root.add_child(dr)
				door_count += 1

	print("[gen_map_preview] map %dx%d: floor=%d columns=%d walls=%d doors=%d rooms=%d" % [w, h, floor_count, col_count, wall_count, door_count, rooms.size()])
	return root

func _add_wall(parent: Node3D, node_name: String, pos: Vector3, rot_y: float) -> bool:
	var wn := _instance("wall", node_name)
	wn.position = pos
	wn.rotation = Vector3(0.0, rot_y, 0.0)
	parent.add_child(wn)
	return true

func _instance(key: String, node_name: String) -> Node3D:
	var packed: PackedScene = _prefabs[key]
	var inst = packed.instantiate()
	var n := inst as Node3D
	n.name = node_name
	return n

func _inside(rows: Array, w: int, h: int, x: int, y: int) -> bool:
	if x < 0 or y < 0 or x >= w or y >= h:
		return false
	if y >= rows.size():
		return false
	var row := String(rows[y])
	return x < row.length() and row[x] == "#"

## 格点 (i, j)（格子交点，0..w / 0..h）是否落在楼体轮廓内：相邻四格任一楼内即可。
func _lattice_in_footprint(rows: Array, w: int, h: int, i: int, j: int) -> bool:
	for d in [Vector2i(-1, -1), Vector2i(0, -1), Vector2i(-1, 0), Vector2i(0, 0)]:
		if _inside(rows, w, h, i + d.x, j + d.y):
			return true
	return false

## 让正交相机默认可见范围完整容纳楼体轮廓（1152×648 视口，宽高比 16:9）。
func _fit_cam_size(w: int, h: int) -> float:
	var aspect := 1152.0 / 648.0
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
