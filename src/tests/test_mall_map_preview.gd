extends "res://src/tests/test_base.gd"
## 商场平面预览（设计稿）测试：
##   - src/data/mall_map.json：以 8×8 房间单元为粒度的楼体布局、已购买房间与门朝向数据合法
##   - src/prefabs/room_unit.tscn：8×8 单房间平地板 + 4 根承重柱（室内柱网交点 (±2, ±2)）+ 四周墙壁/门框（owned 控制显示）
##   - src/scenes/mall_map_preview.tscn：正俯视相机、房间单元数量/位置/owned/门朝向

const DATA_PATH := "res://src/data/mall_map.json"
const SCENE_PATH := "res://src/scenes/mall_map_preview.tscn"
const PREFABS := ["mall_column", "mall_wall_1", "mall_wall_2", "mall_wall_4", "mall_door", "room_unit"]
const DOOR_ROTATION_DEG := {"south": 0.0, "east": 90.0, "north": 180.0, "west": 270.0}

func _load_doc() -> Dictionary:
	if not FileAccess.file_exists(DATA_PATH):
		return {}
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(DATA_PATH))
	return parsed if parsed is Dictionary else {}

func _count_units(rows: Array) -> int:
	var n := 0
	for r in rows:
		for ch in String(r):
			if ch == "#":
				n += 1
	return n

func test_mall_map_data_is_valid() -> void:
	var doc := _load_doc()
	ok(not doc.is_empty(), "mall_map.json should parse")
	if doc.is_empty():
		return
	eq(int(doc.get("room_size", 0)), 8, "room unit should be 8x8 cells")
	var rows: Array = doc.get("units", [])
	ok(rows.size() >= 3, "units layout should have several rows")
	var units_w := 0
	for r in rows:
		units_w = maxi(units_w, String(r).length())
	ok(units_w >= 6 and rows.size() >= 4, "mall layout should be a large floor, at least 6x4 room units: %dx%d" % [units_w, rows.size()])
	for r in rows:
		eq(String(r).length(), units_w, "every units row should have the same width")
	var units := _count_units(rows)
	ok(units >= 24, "mall should consist of at least 24 room units, got %d" % units)

	# owned 列表：必须指向存在的房间单元、门朝向合法、不重复
	var seen := {}
	var owned: Array = doc.get("owned", [])
	for o in owned:
		ok(o is Dictionary, "owned entry should be a Dictionary")
		if not (o is Dictionary):
			continue
		var od: Dictionary = o
		var unit: Array = od.get("unit", [])
		eq(unit.size(), 2, "owned unit should be [ux, uy]")
		if unit.size() != 2:
			continue
		var ux := int(unit[0])
		var uy := int(unit[1])
		ok(ux >= 0 and ux < units_w and uy >= 0 and uy < rows.size(), "owned unit in bounds (%d,%d)" % [ux, uy])
		if uy >= 0 and uy < rows.size() and ux >= 0 and ux < String(rows[uy]).length():
			eq(String(rows[uy])[ux], "#", "owned unit should exist in units layout (%d,%d)" % [ux, uy])
		var key := Vector2i(ux, uy)
		not_ok(seen.has(key), "owned units should not repeat %s" % str(key))
		seen[key] = true
		ok(DOOR_ROTATION_DEG.has(String(od.get("door", ""))), "door side should be valid: " + String(od.get("door", "")))

func test_mall_prefabs_exist() -> void:
	for n in PREFABS:
		var p := "res://src/prefabs/%s.tscn" % n
		ok(ResourceLoader.exists(p), "missing prefab: " + p)
		var packed = load(p) if ResourceLoader.exists(p) else null
		ok(packed is PackedScene, p + " should load as PackedScene")

func test_room_unit_prefab_is_flat_room_with_four_columns() -> void:
	var packed = load("res://src/prefabs/room_unit.tscn")
	ok(packed is PackedScene, "room_unit.tscn should load")
	if not (packed is PackedScene):
		return
	var room = (packed as PackedScene).instantiate()
	eq(int(room.get_meta("room_size", 0)), 8, "room unit should be 8x8 cells")

	# 1) 平地板：一整块 8×8 网格、顶面位于 y=0 的平板（不是逐格凸起的地砖）
	var floor_mi := room.get_node_or_null("Floor") as MeshInstance3D
	ok(floor_mi != null, "room unit should have a single Floor mesh")
	if floor_mi != null:
		var box := floor_mi.mesh as BoxMesh
		ok(box != null, "Floor should use a BoxMesh")
		if box != null:
			ok(is_equal_approx(box.size.x, 8.0) and is_equal_approx(box.size.z, 8.0), "Floor should span 8x8 cells: " + str(box.size))
			ok(box.size.y <= 0.2, "Floor should be a thin flat plate, not raised tiles: " + str(box.size.y))
			var top_y: float = floor_mi.position.y + box.size.y * 0.5
			ok(absf(top_y) < 1e-4, "Floor top surface should be at y=0: " + str(top_y))
		var floor_meshes := 0
		for c in room.get_children():
			if c is MeshInstance3D and String(c.name) != "Floor":
				floor_meshes += 1
		eq(floor_meshes, 0, "room unit should not have extra raised tile meshes besides Floor")

	# 2) 4 根承重柱：位于房间内格点 (2,2)/(6,2)/(2,6)/(6,6)，相对房间中心即 (±2, ±2)
	var cols := room.get_node_or_null("Columns")
	ok(cols != null, "room unit should contain Columns node")
	if cols != null:
		eq(cols.get_child_count(), 4, "room unit should have exactly 4 load-bearing columns")
		var expected := {}
		for off in [Vector2i(-2, -2), Vector2i(2, -2), Vector2i(-2, 2), Vector2i(2, 2)]:
			expected[off] = true
		var found := {}
		for c in cols.get_children():
			var p: Vector3 = (c as Node3D).position
			var key := Vector2i(int(round(p.x)), int(round(p.z)))
			ok(expected.has(key), "column should sit on interior lattice point (±2, ±2), got " + str(key))
			ok(absf(p.x - round(p.x)) < 1e-4 and absf(p.z - round(p.z)) < 1e-4, "column should be on a grid intersection")
			ok(c.scene_file_path.ends_with("mall_column.tscn"), "column should be an instance of mall_column.tscn")
			found[key] = true
		eq(found.size(), 4, "four distinct column positions")

	# 3) 墙壁与门框：owned=false（未购买）时隐藏，只剩平地板 + 承重柱；owned=true 时显示
	var walls := room.get_node_or_null("Walls") as Node3D
	ok(walls != null, "room unit should contain Walls node")
	if walls != null:
		ok(not walls.visible, "unowned room should not show walls")
		var by_len := {1: 0, 2: 0, 4: 0}
		var door_count := 0
		for c in walls.get_children():
			if c.scene_file_path.ends_with("mall_wall_1.tscn"):
				by_len[1] += 1
			elif c.scene_file_path.ends_with("mall_wall_2.tscn"):
				by_len[2] += 1
			elif c.scene_file_path.ends_with("mall_wall_4.tscn"):
				by_len[4] += 1
			elif c.scene_file_path.ends_with("mall_door.tscn"):
				door_count += 1
		eq(by_len[4], 3, "4x4 house should use three 4-cell wall pieces (north, west, east)")
		eq(by_len[2], 0, "centered 2-cell door leaves no 2-cell wall piece on the south side")
		eq(by_len[1], 2, "south side should use two 1-cell wall pieces between columns and door frames")
		eq(door_count, 2, "room should have a 2-cell wide door opening (2 door frames)")

		# 墙体只能和承重柱接在一起：每段墙沿柱心连线，端点必须落在承重柱上（或接到门框），围成 4×4 房屋。
		var col_set := {}
		if cols != null:
			for cc in cols.get_children():
				var cp: Vector3 = (cc as Node3D).position
				col_set[Vector2(round(cp.x), round(cp.z))] = true
		eq(col_set.size(), 4, "should collect the 4 column positions")
		if col_set.size() == 4:
			var min_x := INF
			var max_x := -INF
			var min_z := INF
			var max_z := -INF
			for k in col_set.keys():
				min_x = minf(min_x, k.x)
				max_x = maxf(max_x, k.x)
				min_z = minf(min_z, k.y)
				max_z = maxf(max_z, k.y)
			ok(absf((max_x - min_x) - 4.0) < 1e-4 and absf((max_z - min_z) - 4.0) < 1e-4, "columns should bound a 4x4 house: %fx%f" % [max_x - min_x, max_z - min_z])
		var door_rects: Array = []
		for c in walls.get_children():
			if c.scene_file_path.ends_with("mall_door.tscn"):
				var dp: Vector3 = (c as Node3D).position
				door_rects.append(Rect2(dp.x - 0.5, dp.z - 0.5, 1.0, 1.0))
		for c in walls.get_children():
			if not String(c.scene_file_path).contains("mall_wall_"):
				continue
			var wn := c as Node3D
			var length := float(int(wn.get_meta("length_cells", 0)))
			ok(length > 0.0, "wall piece should record length_cells")
			var dir := Vector2(1.0, 0.0)
			if absf(absf(wn.rotation.y) - PI * 0.5) < 1e-3:
				dir = Vector2(0.0, 1.0)
			var center := Vector2(wn.position.x, wn.position.z)
			for sg in [-1.0, 1.0]:
				var end_pt: Vector2 = center + dir * (length * 0.5 * float(sg))
				var on_column: bool = col_set.has(Vector2(round(end_pt.x), round(end_pt.y)))
				var on_door := false
				for dr in door_rects:
					var rect: Rect2 = dr
					var on_x_edge: bool = (absf(end_pt.x - rect.position.x) < 1e-3 or absf(end_pt.x - rect.end.x) < 1e-3) and end_pt.y >= rect.position.y - 1e-3 and end_pt.y <= rect.end.y + 1e-3
					var on_z_edge: bool = (absf(end_pt.y - rect.position.y) < 1e-3 or absf(end_pt.y - rect.end.y) < 1e-3) and end_pt.x >= rect.position.x - 1e-3 and end_pt.x <= rect.end.x + 1e-3
					if on_x_edge or on_z_edge:
						on_door = true
						break
				ok(on_column or on_door, "wall end must land on a load-bearing column or door frame, got %s (wall %s)" % [str(end_pt), String(wn.name)])
		room.set("owned", true)
		ok(walls.visible, "owned room should show walls")
		room.set("owned", false)
		ok(not walls.visible, "setting owned=false should hide walls again")
	room.free()

## 预制体里所有直接子 MeshInstance3D（BoxMesh）的最高点 y。
func _prefab_top_y(root: Node) -> float:
	var top := -INF
	for c in root.get_children():
		if c is MeshInstance3D:
			var mi := c as MeshInstance3D
			if mi.mesh is BoxMesh:
				var s: Vector3 = (mi.mesh as BoxMesh).size * mi.scale
				top = maxf(top, mi.position.y + s.y * 0.5)
	return top

## 分单元墙体预制体：mall_wall_1 / 2 / 4 沿 X 分别长 1 / 2 / 4 格，高度与承重柱一致（等高可无缝衔接）。
func test_wall_prefabs_match_column_height_and_module_lengths() -> void:
	var col_packed = load("res://src/prefabs/mall_column.tscn")
	ok(col_packed is PackedScene, "mall_column.tscn should load")
	if not (col_packed is PackedScene):
		return
	var col = (col_packed as PackedScene).instantiate()
	var col_top: float = _prefab_top_y(col)
	ok(col_top > 1.0, "column should have a real height: %f" % col_top)
	col.free()
	for cells in [1, 2, 4]:
		var path := "res://src/prefabs/mall_wall_%d.tscn" % cells
		var packed = load(path)
		ok(packed is PackedScene, path + " should load")
		if not (packed is PackedScene):
			continue
		var w = (packed as PackedScene).instantiate()
		eq(int(w.get_meta("length_cells", 0)), cells, "mall_wall_%d should record length_cells" % cells)
		var top: float = _prefab_top_y(w)
		ok(absf(top - col_top) < 1e-4, "mall_wall_%d height (%.3f) should equal column height (%.3f)" % [cells, top, col_top])
		var body := w.get_node_or_null("Body") as MeshInstance3D
		ok(body != null and body.mesh is BoxMesh, "wall should have a Body BoxMesh")
		if body != null and body.mesh is BoxMesh:
			var bm := body.mesh as BoxMesh
			ok(absf(bm.size.x - float(cells)) < 1e-4, "mall_wall_%d length should be %d cells: %f" % [cells, cells, bm.size.x])
			ok(absf(bm.size.z - 0.14) < 1e-4, "wall thickness should be 0.14: %f" % bm.size.z)
		var top_cap := w.get_node_or_null("Top") as MeshInstance3D
		ok(top_cap != null and top_cap.mesh is BoxMesh, "wall should have a Top cap BoxMesh")
		if top_cap != null and top_cap.mesh is BoxMesh:
			var tm := top_cap.mesh as BoxMesh
			ok(absf(tm.size.x - float(cells)) < 1e-4, "mall_wall_%d top cap length should be %d cells: %f" % [cells, cells, tm.size.x])
		w.free()

func test_mall_map_preview_scene_structure() -> void:
	var doc := _load_doc()
	ok(not doc.is_empty(), "mall_map.json should parse")
	if doc.is_empty():
		return
	var room_size := int(doc.get("room_size", 8))
	var rows: Array = doc.get("units", [])
	var units_h := rows.size()
	var units_w := 0
	for r in rows:
		units_w = maxi(units_w, String(r).length())
	var w := units_w * room_size
	var h := units_h * room_size
	var units := _count_units(rows)
	var owned_map: Dictionary = {}
	for o in doc.get("owned", []):
		if o is Dictionary:
			var unit: Array = (o as Dictionary).get("unit", [0, 0])
			if unit.size() == 2:
				owned_map[Vector2i(int(unit[0]), int(unit[1]))] = String((o as Dictionary).get("door", "south"))

	var packed = load(SCENE_PATH)
	ok(packed is PackedScene, "mall_map_preview.tscn should load")
	if not (packed is PackedScene):
		return
	var inst = (packed as PackedScene).instantiate()
	ok(inst is Node3D, "preview root should be Node3D")
	eq(int(inst.get_meta("map_w", 0)), w, "preview meta map_w")
	eq(int(inst.get_meta("map_h", 0)), h, "preview meta map_h")
	eq(int(inst.get_meta("room_size", 0)), room_size, "preview meta room_size")

	var cam := inst.get_node_or_null("OrthoCamera") as Camera3D
	ok(cam != null, "preview should contain OrthoCamera")
	if cam != null:
		eq(cam.projection, Camera3D.PROJECTION_ORTHOGONAL, "preview camera should be orthographic")
		ok((-cam.transform.basis.z).is_equal_approx(Vector3.DOWN), "preview camera should look straight down")
		ok(cam.transform.basis.is_equal_approx(Basis(Vector3(1, 0, 0), Vector3(0, 0, -1), Vector3(0, 1, 0))), "preview camera should be locked top-down")

	var rooms_root := inst.get_node_or_null("Map/Rooms")
	ok(rooms_root != null, "preview should contain Map/Rooms")
	if rooms_root != null:
		eq(rooms_root.get_child_count(), units, "Rooms should contain one room unit per '#' unit")
		var owned_ok := 0
		var unowned_ok := 0
		for c in rooms_root.get_children():
			var rn := c as Node3D
			ok(rn.scene_file_path.ends_with("room_unit.tscn"), "room should be a room_unit.tscn instance")
			var unit_meta = rn.get_meta("unit", null)
			ok(unit_meta is Vector2i, "room should carry its unit coordinate meta")
			if not (unit_meta is Vector2i):
				continue
			var unit: Vector2i = unit_meta
			var expected_pos := Vector3(
				float(unit.x * room_size) - float(w) / 2.0 + float(room_size) / 2.0,
				0.0,
				float(unit.y * room_size) - float(h) / 2.0 + float(room_size) / 2.0)
			ok(rn.position.is_equal_approx(expected_pos), "room unit position should match its grid cell: " + str(unit))
			var walls := rn.get_node_or_null("Walls") as Node3D
			if owned_map.has(unit):
				ok(bool(rn.get("owned")), "owned room should have owned=true: " + str(unit))
				if walls != null:
					ok(walls.visible, "owned room should show walls: " + str(unit))
				var expected_deg := float(DOOR_ROTATION_DEG.get(String(owned_map[unit]), 0.0))
				var got_deg := rad_to_deg(rn.rotation.y)
				ok(absf(wrapf(got_deg - expected_deg, -180.0, 180.0)) < 0.01, "owned room door should face %s (rotation %.0f, got %.0f)" % [String(owned_map[unit]), expected_deg, got_deg])
				owned_ok += 1
			else:
				ok(not bool(rn.get("owned")), "unowned room should have owned=false: " + str(unit))
				if walls != null:
					ok(not walls.visible, "unowned room should hide walls: " + str(unit))
				unowned_ok += 1
		eq(owned_ok, owned_map.size(), "owned room count should match mall_map.json")
		eq(unowned_ok, units - owned_map.size(), "unowned room count should match mall_map.json")

	# 最外层围墙：楼体轮廓外圈每条暴露的单元边（8 格）放两块 4 格墙预制体，围着整个楼体外围
	var exposed_sides := 0
	for uy in units_h:
		var row_u := String(rows[uy])
		for ux in units_w:
			if ux >= row_u.length() or row_u[ux] != "#":
				continue
			for d in [Vector2i(0, -1), Vector2i(0, 1), Vector2i(-1, 0), Vector2i(1, 0)]:
				var nx: int = ux + d.x
				var ny: int = uy + d.y
				var nb_present: bool = nx >= 0 and ny >= 0 and nx < units_w and ny < units_h and nx < String(rows[ny]).length() and String(rows[ny])[nx] == "#"
				if not nb_present:
					exposed_sides += 1
	var outer := inst.get_node_or_null("Map/OuterWalls")
	ok(outer != null, "preview should contain Map/OuterWalls")
	if outer != null:
		eq(outer.get_child_count(), exposed_sides * 2, "OuterWalls should use two 4-cell wall pieces per exposed unit side")
		for c in outer.get_children():
			ok(c.scene_file_path.ends_with("mall_wall_4.tscn"), "outer wall should be an instance of mall_wall_4.tscn")
			var wn := c as Node3D
			var wp: Vector3 = wn.position
			var along_x: bool = absf(sin(wn.rotation.y)) < 0.01
			if along_x:
				var fz: float = fposmod(wp.z + float(h) / 2.0 + float(room_size) * 0.5, float(room_size)) - float(room_size) * 0.5
				ok(absf(fz) < 1e-3, "horizontal outer wall should sit on a unit boundary line: z=%.3f" % wp.z)
			else:
				var fx: float = fposmod(wp.x + float(w) / 2.0 + float(room_size) * 0.5, float(room_size)) - float(room_size) * 0.5
				ok(absf(fx) < 1e-3, "vertical outer wall should sit on a unit boundary line: x=%.3f" % wp.x)
	inst.free()
