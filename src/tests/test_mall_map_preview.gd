extends "res://src/tests/test_base.gd"
## 商场平面预览（设计稿）测试：
##   - src/data/mall_map.json：以 8×8 地板单元为粒度的楼体布局、已购买房间区域 rooms（相邻地板单元矩形 + 门洞）合法
##   - src/prefabs/mall/room_unit.tscn：8×8 平地板 + 4 根承重柱（室内柱网交点 (±2, ±2)），不含墙体
##   - src/prefabs/mall/room_unit_bare.tscn：无柱地板变体（只有 8×8 平地板，用于露天/露台位置）
##   - src/prefabs/mall/roof_unit.tscn：屋顶板单元（8×8 平板，盖住顶层形成楼顶）
##   - src/prefabs/mall_wall_1/2/4：分单元墙体，与承重柱等高
##   - src/scenes/mall_map_preview.tscn：10 层堆叠；每层地板单元 + 外围墙；1F 另有房间墙体/门框（2F+ 只有外墙 + 承重柱）

const DATA_PATH := "res://src/data/mall_map.json"
const SCENE_PATH := "res://src/scenes/mall_map_preview.tscn"
const PREFABS := ["mall/mall_column", "mall/mall_wall_1", "mall/mall_wall_2", "mall/mall_wall_4", "mall/mall_door", "mall/mall_gate", "mall/room_unit", "mall/room_unit_bare", "mall/roof_unit", "terrain/terrain_ground", "terrain/terrain_plaza", "terrain/terrain_road_h", "terrain/terrain_road_v", "terrain/terrain_tree", "terrain/terrain_sidewalk", "terrain/terrain_crosswalk"]
const SIDE_CODE := {"north": "N", "south": "S", "west": "W", "east": "E"}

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

## 与 tools/gen_map_preview.gd 一致：按分段收进量把 base units 限制在外接矩形内缩 inset 个单元后的区域。
func _inset_rows(rows: Array, units_w: int, units_h: int, inset: int) -> Array:
	var out: Array = []
	for uy in units_h:
		var src := String(rows[uy]) if uy < rows.size() else ""
		var line := ""
		for ux in units_w:
			var ch := "."
			if ux >= inset and ux < units_w - inset and uy >= inset and uy < units_h - inset:
				if ux < src.length() and src[ux] == "#":
					ch = "#"
			line += ch
		out.append(line)
	return out

## 每层的平面布局（base units 按各分段 inset 收进后复制 floors 份）+ 每层的 inset。
func _floor_layouts(doc: Dictionary, rows: Array, units_w: int, units_h: int) -> Array:
	var out: Array = []
	var tiers = doc.get("floor_tiers", [])
	if tiers is Array and not tiers.is_empty():
		for t in tiers:
			if not (t is Dictionary):
				continue
			var td: Dictionary = t
			var cnt := int(td.get("floors", 1))
			var inset := maxi(0, int(td.get("inset", 0)))
			var fr := _inset_rows(rows, units_w, units_h, inset)
			for k in cnt:
				out.append({"inset": inset, "rows": fr})
	else:
		for k in maxi(1, int(doc.get("floors", 1))):
			out.append({"inset": 0, "rows": rows})
	return out

func _exposed_sides(rows: Array, units_w: int, units_h: int) -> int:
	var n := 0
	for uy in units_h:
		var row_u := String(rows[uy])
		for ux in units_w:
			if ux >= row_u.length() or row_u[ux] != "#":
				continue
			for d in [Vector2i(0, -1), Vector2i(0, 1), Vector2i(-1, 0), Vector2i(1, 0)]:
				var nx: int = ux + d.x
				var ny: int = uy + d.y
				var present: bool = nx >= 0 and ny >= 0 and nx < units_w and ny < units_h and nx < String(rows[ny]).length() and String(rows[ny])[nx] == "#"
				if not present:
					n += 1
	return n

func _has_unit(rows: Array, ux: int, uy: int) -> bool:
	if uy < 0 or uy >= rows.size():
		return false
	var row := String(rows[uy])
	return ux >= 0 and ux < row.length() and row[ux] == "#"

## 露台内圈墙期望片数：露天单元（本层有、上一层没有）与相邻被覆盖单元（上一层也有）之间的共享边数 × 2
## （每段 8 格边两块 4 格墙片）；相邻也是露台不隔墙，邻格是楼外由外围墙负责。
func _expected_terrace_walls(rows: Array, next_rows: Array, units_w: int, units_h: int) -> int:
	var edges := 0
	for uy in units_h:
		for ux in units_w:
			if not _has_unit(rows, ux, uy) or _has_unit(next_rows, ux, uy):
				continue
			for d in [Vector2i(0, -1), Vector2i(0, 1), Vector2i(-1, 0), Vector2i(1, 0)]:
				var nx: int = ux + d.x
				var ny: int = uy + d.y
				if _has_unit(rows, nx, ny) and _has_unit(next_rows, nx, ny):
					edges += 1
	return edges * 2

func test_mall_map_data_is_valid() -> void:
	var doc := _load_doc()
	ok(not doc.is_empty(), "mall_map.json should parse")
	if doc.is_empty():
		return
	eq(int(doc.get("room_size", 0)), 8, "floor unit should be 8x8 cells")
	ok(float(doc.get("story_height", 0.0)) > 1.5, "story height should fit column/wall height (1.56): %s" % str(doc.get("story_height", 0.0)))
	var rows: Array = doc.get("units", [])
	ok(rows.size() >= 3, "units layout should have several rows")
	var units_w := 0
	for r in rows:
		units_w = maxi(units_w, String(r).length())
	ok(units_w >= 6 and rows.size() >= 4, "mall layout should be a large floor, at least 6x4 floor units: %dx%d" % [units_w, rows.size()])
	for r in rows:
		eq(String(r).length(), units_w, "every units row should have the same width")
	var units := _count_units(rows)
	ok(units >= 24, "mall should consist of at least 24 floor units, got %d" % units)

	# floor_tiers：退台分段 [{floors, inset}]——上层逐段收进（inset 递增），总层数 >= 10，且每段收进后仍有地板单元
	var tiers: Array = doc.get("floor_tiers", [])
	ok(tiers.size() >= 2, "should define multiple floor tiers for setbacks")
	var floors_total := 0
	var prev_inset := -1
	var has_setback := false
	for t in tiers:
		ok(t is Dictionary, "floor tier should be a Dictionary")
		if not (t is Dictionary):
			continue
		var td: Dictionary = t
		var cnt := int(td.get("floors", 0))
		var inset := int(td.get("inset", -1))
		ok(cnt >= 1, "tier floors should be >= 1")
		ok(inset >= 0 and inset >= prev_inset, "tier insets should be non-negative and non-decreasing (upper tiers step in): %d after %d" % [inset, prev_inset])
		if inset > 0:
			has_setback = true
		prev_inset = inset
		floors_total += cnt
		var tier_rows := _inset_rows(rows, units_w, rows.size(), inset)
		ok(_count_units(tier_rows) > 0, "tier inset %d should leave a non-empty floor layout" % inset)
	ok(floors_total >= 10, "should stack at least 10 floors, got %d" % floors_total)
	ok(has_setback, "upper tiers should step in (inset > 0) for a setback building")

	# rooms：已购买房间 = 相邻的若干地板单元组成的矩形 rect [ux, uy, uw, uh] + 门洞 doors；
	# 墙体沿该区域最外圈承重柱的柱心连线围合，每条边的长度 = 4 * (2 * 单元数 - 1) 格。
	var rooms: Array = doc.get("rooms", [])
	ok(rooms.size() >= 1, "should have initial purchased room(s)")
	var seen := {}
	for rm in rooms:
		ok(rm is Dictionary, "room entry should be a Dictionary")
		if not (rm is Dictionary):
			continue
		var rd: Dictionary = rm
		var rect: Array = rd.get("rect", [])
		eq(rect.size(), 4, "room rect should be [ux, uy, uw, uh]")
		if rect.size() != 4:
			continue
		var ux0 := int(rect[0])
		var uy0 := int(rect[1])
		var uw := int(rect[2])
		var uh := int(rect[3])
		ok(uw > 0 and uh > 0, "room unit-rect should be positive")
		for yy in range(uy0, uy0 + uh):
			for xx in range(ux0, ux0 + uw):
				ok(xx >= 0 and xx < units_w and yy >= 0 and yy < rows.size(), "room unit should be in bounds (%d,%d)" % [xx, yy])
				if yy >= 0 and yy < rows.size() and xx >= 0 and xx < String(rows[yy]).length():
					eq(String(rows[yy])[xx], "#", "room unit should exist in units layout (%d,%d)" % [xx, yy])
				var key := Vector2i(xx, yy)
				not_ok(seen.has(key), "room regions should not overlap at %s" % str(key))
				seen[key] = true
		var span_x := 4 * (2 * uw - 1)
		var span_z := 4 * (2 * uh - 1)
		for door in rd.get("doors", []):
			ok(door is Dictionary, "door should be a Dictionary")
			if not (door is Dictionary):
				continue
			var dd: Dictionary = door
			var side := String(dd.get("side", ""))
			ok(SIDE_CODE.has(side), "door side should be valid: " + side)
			var span_len := span_x if side in ["north", "south"] else span_z
			var off := int(dd.get("offset", -1))
			var wid := int(dd.get("width", 0))
			ok(off >= 0 and wid >= 1 and off + wid <= span_len, "door should fit on the outer column line (%s offset=%d width=%d span=%d)" % [side, off, wid, span_len])

func test_mall_prefabs_exist() -> void:
	for n in PREFABS:
		var p := "res://src/prefabs/%s.tscn" % n
		ok(ResourceLoader.exists(p), "missing prefab: " + p)
		var packed = load(p) if ResourceLoader.exists(p) else null
		ok(packed is PackedScene, p + " should load as PackedScene")

func test_room_unit_prefab_is_flat_room_with_four_columns() -> void:
	var cmap: Dictionary = load("res://src/prefabs/mall/room_unit_prefab.gd").get_script_constant_map()
	eq(int(cmap.get("COLUMN_SPACING", 0)), 4, "column spacing should be 4 cells (one mall_wall_4 piece)")
	var packed = load("res://src/prefabs/mall/room_unit.tscn")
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
		var extra_meshes := 0
		for c in room.get_children():
			if c is MeshInstance3D and String(c.name) != "Floor":
				extra_meshes += 1
		eq(extra_meshes, 0, "room unit should not have extra meshes besides Floor")

	# 2) 4 根承重柱：位于室内格点 (2,2)/(6,2)/(2,6)/(6,6)，相对单元中心即 (±2, ±2)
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

	# 3) 房间单元本身只有地板 + 柱子；墙体是独立预制体，按房间区域（相邻单元）另拼
	ok(room.get_node_or_null("Walls") == null, "room unit prefab should not bake in walls")
	ok(room.get_child_count() == 2, "room unit should only contain Floor and Columns, got %d children" % room.get_child_count())
	room.free()

func test_room_unit_bare_prefab_has_floor_without_columns() -> void:
	var packed = load("res://src/prefabs/mall/room_unit_bare.tscn")
	ok(packed is PackedScene, "room_unit_bare.tscn should load")
	if not (packed is PackedScene):
		return
	var room = (packed as PackedScene).instantiate()
	eq(int(room.get_meta("room_size", 0)), 8, "bare floor unit should be 8x8 cells")
	var floor_mi := room.get_node_or_null("Floor") as MeshInstance3D
	ok(floor_mi != null, "bare floor unit should have a Floor mesh")
	if floor_mi != null:
		var box := floor_mi.mesh as BoxMesh
		ok(box != null, "bare Floor should use a BoxMesh")
		if box != null:
			ok(is_equal_approx(box.size.x, 8.0) and is_equal_approx(box.size.z, 8.0), "bare Floor should span 8x8 cells: " + str(box.size))
			ok(absf(floor_mi.position.y + box.size.y * 0.5) < 1e-4, "bare Floor top surface should be at y=0")
	ok(room.get_node_or_null("Columns") == null, "bare floor unit should not have load-bearing columns")
	eq(room.get_child_count(), 1, "bare floor unit should only contain the Floor mesh")

func test_roof_unit_prefab_is_flat_slab() -> void:
	var packed = load("res://src/prefabs/mall/roof_unit.tscn")
	ok(packed is PackedScene, "roof_unit.tscn should load")
	if not (packed is PackedScene):
		return
	var rf = (packed as PackedScene).instantiate()
	eq(int(rf.get_meta("room_size", 0)), 8, "roof unit should be 8x8 cells")
	var rm := rf.get_node_or_null("Roof") as MeshInstance3D
	ok(rm != null, "roof unit should have a Roof mesh")
	if rm != null:
		var box := rm.mesh as BoxMesh
		ok(box != null, "roof should use a BoxMesh")
		if box != null:
			ok(is_equal_approx(box.size.x, 8.0) and is_equal_approx(box.size.z, 8.0), "roof slab should span 8x8 cells: " + str(box.size))
			ok(absf(box.size.y - 0.12) < 1e-4, "roof slab thickness should be 0.12: %f" % box.size.y)
			ok(absf(rm.position.y + box.size.y * 0.5) < 1e-4, "roof slab top surface should be at local y=0")
	ok(rf.get_node_or_null("Columns") == null, "roof unit should not have columns")
	eq(rf.get_child_count(), 1, "roof unit should only contain the roof slab")

func test_terrain_prefabs_structure() -> void:
	# 草地基底 150×110，顶面 -0.30
	var gp = load("res://src/prefabs/terrain/terrain_ground.tscn")
	ok(gp is PackedScene, "terrain_ground.tscn should load")
	if gp is PackedScene:
		var g = (gp as PackedScene).instantiate()
		var gb := g.get_node_or_null("Body") as MeshInstance3D
		ok(gb != null and gb.mesh is BoxMesh, "terrain ground should have a Body BoxMesh")
		if gb != null and gb.mesh is BoxMesh:
			var gs := (gb.mesh as BoxMesh).size
			ok(is_equal_approx(gs.x, 150.0) and is_equal_approx(gs.z, 110.0), "ground slab should be 150x110: " + str(gs))
			ok(absf(gb.position.y + gs.y * 0.5 - (-0.30)) < 1e-3, "ground top should be at y=-0.30")
		g.free()
	# 广场 104×72，顶面 -0.06
	var pp = load("res://src/prefabs/terrain/terrain_plaza.tscn")
	ok(pp is PackedScene, "terrain_plaza.tscn should load")
	if pp is PackedScene:
		var pz = (pp as PackedScene).instantiate()
		var pb := pz.get_node_or_null("Body") as MeshInstance3D
		ok(pb != null and pb.mesh is BoxMesh, "plaza should have a Body BoxMesh")
		if pb != null and pb.mesh is BoxMesh:
			var ps := (pb.mesh as BoxMesh).size
			ok(is_equal_approx(ps.x, 104.0) and is_equal_approx(ps.z, 72.0), "plaza slab should be 104x72: " + str(ps))
			ok(absf(pb.position.y + ps.y * 0.5 - (-0.06)) < 1e-3, "plaza top should be at y=-0.06")
		pz.free()
	# 道路：横向 120×8，纵向 8×72，带中间虚线
	for rd in [["terrain/terrain_road_h.tscn", 120.0, 8.0], ["terrain/terrain_road_v.tscn", 8.0, 72.0]]:
		var rp = load("res://src/prefabs/%s" % String(rd[0]))
		ok(rp is PackedScene, String(rd[0]) + " should load")
		if rp is PackedScene:
			var rr = (rp as PackedScene).instantiate()
			var rb := rr.get_node_or_null("Body") as MeshInstance3D
			ok(rb != null and rb.mesh is BoxMesh, "road should have a Body BoxMesh")
			if rb != null and rb.mesh is BoxMesh:
				var rs := (rb.mesh as BoxMesh).size
				ok(is_equal_approx(rs.x, float(rd[1])) and is_equal_approx(rs.z, float(rd[2])), "road slab size mismatch: " + str(rs))
			var dashes := 0
			for c in rr.get_children():
				if String(c.name).begins_with("Dash_"):
					dashes += 1
			ok(dashes >= 8, "road should carry center dashes, got %d" % dashes)
			rr.free()
	# 树：Trunk + FoliageLow + FoliageHigh
	var tp = load("res://src/prefabs/terrain/terrain_tree.tscn")
	ok(tp is PackedScene, "terrain_tree.tscn should load")
	if tp is PackedScene:
		var tr = (tp as PackedScene).instantiate()
		ok(tr.get_node_or_null("Trunk") is MeshInstance3D, "tree should have a Trunk mesh")
		ok(tr.get_node_or_null("FoliageLow") is MeshInstance3D, "tree should have lower foliage")
		ok(tr.get_node_or_null("FoliageHigh") is MeshInstance3D, "tree should have upper foliage")
		tr.free()

func test_gate_and_sidewalk_prefabs() -> void:
	# 大门：墙体变体，长 8 格、高 1.56（与柱/墙等高），有门柱 / 门楣 / 雨棚 / 招牌 / 玻璃门
	var gp = load("res://src/prefabs/mall/mall_gate.tscn")
	ok(gp is PackedScene, "mall_gate.tscn should load")
	if gp is PackedScene:
		var gate = (gp as PackedScene).instantiate()
		eq(int(gate.get_meta("length_cells", 0)), 8, "gate should be 8 cells wide (two 4-cell wall bays)")
		var top: float = _prefab_top_y(gate)
		ok(absf(top - 1.56) < 0.02, "gate should be as tall as columns/walls (1.56): %.3f" % top)
		for part in ["Pylon_L", "Pylon_R", "Lintel", "Sign", "Canopy", "Glass"]:
			ok(gate.get_node_or_null(part) is MeshInstance3D, "gate should contain " + part)
		gate.free()
	# 人行道：8×12 平板，顶面 -0.02（广场 -0.06 之上），带路缘石
	var sp = load("res://src/prefabs/terrain/terrain_sidewalk.tscn")
	ok(sp is PackedScene, "terrain_sidewalk.tscn should load")
	if sp is PackedScene:
		var sw = (sp as PackedScene).instantiate()
		var sb := sw.get_node_or_null("Body") as MeshInstance3D
		ok(sb != null and sb.mesh is BoxMesh, "sidewalk should have a Body BoxMesh")
		if sb != null and sb.mesh is BoxMesh:
			var ss := (sb.mesh as BoxMesh).size
			ok(is_equal_approx(ss.x, 8.0) and is_equal_approx(ss.z, 12.0), "sidewalk should be 8x12: " + str(ss))
			ok(absf(sb.position.y + ss.y * 0.5 - (-0.02)) < 1e-3, "sidewalk top should be at y=-0.02")
		ok(sw.get_node_or_null("Curb_L") != null and sw.get_node_or_null("Curb_R") != null, "sidewalk should have curbs")
		sw.free()
	# 斑马线：6 条白条
	var cp = load("res://src/prefabs/terrain/terrain_crosswalk.tscn")
	ok(cp is PackedScene, "terrain_crosswalk.tscn should load")
	if cp is PackedScene:
		var cw = (cp as PackedScene).instantiate()
		var stripes := 0
		for c in cw.get_children():
			if String(c.name).begins_with("Stripe_"):
				stripes += 1
		eq(stripes, 6, "crosswalk should have 6 stripes")
		cw.free()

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
	var col_packed = load("res://src/prefabs/mall/mall_column.tscn")
	ok(col_packed is PackedScene, "mall_column.tscn should load")
	if not (col_packed is PackedScene):
		return
	var col = (col_packed as PackedScene).instantiate()
	var col_top: float = _prefab_top_y(col)
	ok(col_top > 1.0, "column should have a real height: %f" % col_top)
	col.free()
	for cells in [1, 2, 4]:
		var path := "res://src/prefabs/mall/mall_wall_%d.tscn" % cells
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
	var story_height := float(doc.get("story_height", 1.68))
	var rows: Array = doc.get("units", [])
	var units_h := rows.size()
	var units_w := 0
	for r in rows:
		units_w = maxi(units_w, String(r).length())
	var w := units_w * room_size
	var h := units_h * room_size
	var layouts := _floor_layouts(doc, rows, units_w, units_h)
	var floors_count := layouts.size()

	# 大门（墙体变体）：按数据统计每层因大门替换掉的外围墙片数（每 4 格 1 片）
	var gates_by_floor_removed: Dictionary = {}
	var gates_list: Array = doc.get("gates", [])
	for gt in gates_list:
		if gt is Dictionary:
			var gd: Dictionary = gt
			var gf := int(gd.get("floor", 0))
			var removed := int(round(float(gd.get("width", 8)) / 4.0))
			gates_by_floor_removed[gf] = int(gates_by_floor_removed.get(gf, 0)) + removed

	# 由数据推期望：每个房间区域的最外圈柱线 + 墙片数 / 门框数（只算 1F）
	var expected_wall_count := 0
	var expected_door_count := 0
	var room_defs: Array = []
	var rooms_raw: Array = doc.get("rooms", [])
	for rm in rooms_raw:
		var rd: Dictionary = rm
		var rect: Array = rd.get("rect", [0, 0, 0, 0])
		var ux0 := int(rect[0])
		var uy0 := int(rect[1])
		var uw := int(rect[2])
		var uh := int(rect[3])
		var x0 := float(ux0 * room_size + 2) - float(w) / 2.0
		var x1 := float((ux0 + uw) * room_size - 2) - float(w) / 2.0
		var z0 := float(uy0 * room_size + 2) - float(h) / 2.0
		var z1 := float((uy0 + uh) * room_size - 2) - float(h) / 2.0
		var side_len := {"N": int(round(x1 - x0)), "S": int(round(x1 - x0)), "W": int(round(z1 - z0)), "E": int(round(z1 - z0))}
		var fill := {}
		for sn in ["N", "S", "W", "E"]:
			var arr: Array = []
			arr.resize(int(side_len[sn]))
			arr.fill(true)
			fill[sn] = arr
		for door in rd.get("doors", []):
			var dd: Dictionary = door
			var code := String(SIDE_CODE.get(String(dd.get("side", "")), ""))
			if code == "":
				continue
			var off := int(dd.get("offset", 0))
			var wid := int(dd.get("width", 1))
			for k in wid:
				if off + k >= 0 and off + k < fill[code].size():
					fill[code][off + k] = false
			expected_door_count += wid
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
					var run_len := 0
					while i < 4 and bool(arr[base + i]):
						run_len += 1
						i += 1
					var rem := run_len
					while rem > 0:
						var pl := 4 if rem >= 4 else (2 if rem >= 2 else 1)
						expected_wall_count += 1
						rem -= pl
		room_defs.append({"id": String(rd.get("id", "")), "x0": x0, "x1": x1, "z0": z0, "z1": z1})

	var packed = load(SCENE_PATH)
	ok(packed is PackedScene, "mall_map_preview.tscn should load")
	if not (packed is PackedScene):
		return
	var inst = (packed as PackedScene).instantiate()
	ok(inst is Node3D, "preview root should be Node3D")
	eq(int(inst.get_meta("map_w", 0)), w, "preview meta map_w")
	eq(int(inst.get_meta("map_h", 0)), h, "preview meta map_h")
	eq(int(inst.get_meta("room_size", 0)), room_size, "preview meta room_size")
	eq(int(inst.get_meta("floors", 0)), floors_count, "preview meta floors")
	ok(absf(float(inst.get_meta("story_height", 0.0)) - story_height) < 1e-4, "preview meta story_height")

	# 相机：透视鸟瞰（斜俯视、无滚转），能看见堆叠的整栋楼
	var cam := inst.get_node_or_null("OverviewCamera") as Camera3D
	ok(cam != null, "preview should contain OverviewCamera")
	if cam != null:
		eq(cam.projection, Camera3D.PROJECTION_PERSPECTIVE, "overview camera should be perspective")
		ok(cam.fov > 10.0 and cam.fov < 120.0, "overview camera should have a usable fov: %f" % cam.fov)
		ok(cam.current, "preview camera should be current")
		var fwd := -cam.transform.basis.z
		ok(fwd.y < -0.2, "overview camera should look downward: " + str(fwd))
		ok(absf(cam.transform.basis.x.y) < 1e-3, "overview camera should have no roll (right axis horizontal)")
		ok(inst.get_meta("overview_pivot", null) is Vector3, "preview should expose overview_pivot for dolly zoom")

	# 楼层俯视相机：透视正俯视；初始取景 1F，near 切在 1F 柱/墙顶略上（1.56 顶盖完整露出，2F 楼板顶面被裁掉），far 只覆盖 1F 楼板与墙柱
	var fcam := inst.get_node_or_null("FloorCamera") as Camera3D
	ok(fcam != null, "preview should contain FloorCamera for single-floor top-down view")
	if fcam != null:
		eq(fcam.projection, Camera3D.PROJECTION_PERSPECTIVE, "floor camera should be perspective")
		ok(fcam.fov > 10.0 and fcam.fov < 120.0, "floor camera should have a usable fov: %f" % fcam.fov)
		ok((-fcam.transform.basis.z).is_equal_approx(Vector3.DOWN), "floor camera should look straight down")
		ok(fcam.transform.basis.is_equal_approx(Basis(Vector3(1, 0, 0), Vector3(0, 0, -1), Vector3(0, 1, 0))), "floor camera should be locked top-down")
		var cut_y: float = fcam.position.y - fcam.near
		ok(cut_y >= 1.56 and cut_y <= 1.58, "floor camera near plane should cut just above floor 1 column/wall top so caps are not clipped (%.3f)" % cut_y)
		var bottom_y: float = fcam.position.y - fcam.far
		# 远裁剪面放得很远：下面楼层的外墙不被裁掉（透视下可见的立面保留，体现高度感）
		ok(fcam.far - fcam.near >= 100.0, "floor camera far plane should be far below so lower floors' exterior walls stay visible: %.1f" % (fcam.far - fcam.near))
		ok(bottom_y < -100.0, "floor camera far plane world height should be far below the building: %.1f" % bottom_y)
		# 初始高度应能让整层楼（使用 CAM_ASPECT 估算的宽高比）完整进入画面
		var vis_h: float = 2.0 * fcam.position.y * tan(deg_to_rad(fcam.fov * 0.5))
		ok(vis_h >= float(h), "floor camera visible height should cover the floor depth: %.1f >= %d" % [vis_h, h])
		ok(vis_h * 1.6 >= float(w), "floor camera visible width should cover the floor width: %.1f >= %d" % [vis_h * 1.6, w])

	var floors_root := inst.get_node_or_null("Map/Floors")
	ok(floors_root != null, "preview should contain Map/Floors")
	if floors_root == null:
		inst.free()
		return
	eq(floors_root.get_child_count(), floors_count, "Floors should contain one node per floor")

	for fi in floors_count:
		var floor_node := floors_root.get_node_or_null("Floor_%d" % (fi + 1)) as Node3D
		ok(floor_node != null, "missing Floor_%d" % (fi + 1))
		if floor_node == null:
			continue
		var expect_y := float(fi) * story_height
		ok(absf(floor_node.position.y - expect_y) < 1e-4, "Floor_%d should be stacked at y=%.3f, got %.3f" % [fi + 1, expect_y, floor_node.position.y])
		ok(absf(floor_node.position.x) < 1e-4 and absf(floor_node.position.z) < 1e-4, "Floor_%d should sit straight above the floor below" % (fi + 1))
		eq(int(floor_node.get_meta("floor", -1)), fi, "Floor_%d meta floor" % (fi + 1))
		var layout: Dictionary = layouts[fi]
		var floor_rows: Array = layout["rows"]
		var floor_units := _count_units(floor_rows)
		eq(int(floor_node.get_meta("inset", -1)), int(layout["inset"]), "Floor_%d meta inset" % (fi + 1))

		# 大门（墙体变体）：只挂在数据指定的楼层（1F 南翼主入口）
		var gate_names: Array = []
		for gt in gates_list:
			if gt is Dictionary and int((gt as Dictionary).get("floor", -1)) == fi:
				gate_names.append(String((gt as Dictionary).get("id", "gate")))
		for gn_name in gate_names:
			var gnode := floor_node.get_node_or_null("Gate_%s" % gn_name) as Node3D
			ok(gnode != null, "Floor_%d should contain Gate_%s" % [fi + 1, gn_name])
			if gnode != null:
				ok(gnode.scene_file_path.ends_with("mall_gate.tscn"), "gate should be a mall_gate.tscn instance")
		if gate_names.is_empty():
			for c in floor_node.get_children():
				ok(not String(c.name).begins_with("Gate_"), "Floor_%d should not contain gate nodes" % (fi + 1))

		# 顶层楼顶：只有最后一层有 Roof 节点，盖住顶层平面，板底落在柱/墙顶（1.56）、板顶 +0.12
		var roof_node := floor_node.get_node_or_null("Roof")
		if fi == floors_count - 1:
			ok(roof_node != null, "top floor should have a Roof node")
			if roof_node != null:
				eq(roof_node.get_child_count(), floor_units, "Roof should cover every top-floor unit")
				for rc in roof_node.get_children():
					ok(rc.scene_file_path.ends_with("roof_unit.tscn"), "roof slab should be a roof_unit.tscn instance")
					var rn3 := rc as Node3D
					var rmesh := rn3.get_node_or_null("Roof") as MeshInstance3D
					var thick := 0.12
					if rmesh != null and rmesh.mesh is BoxMesh:
						thick = (rmesh.mesh as BoxMesh).size.y
					ok(absf((rn3.position.y - thick) - 1.56) < 1e-3, "roof slab bottom should sit on top-floor column/wall top (1.56): %.3f" % (rn3.position.y - thick))
		else:
			ok(roof_node == null, "Floor_%d should not have a Roof node (only the top floor is roofed)" % (fi + 1))

		# 每层：地板单元（平地板 + 4 根承重柱），数量 = 该层收进后平面的 '#' 单元数
		var rooms_root := floor_node.get_node_or_null("Rooms")
		ok(rooms_root != null, "Floor_%d should contain Rooms" % (fi + 1))
		if rooms_root != null:
			eq(rooms_root.get_child_count(), floor_units, "Floor_%d Rooms should contain one floor unit per '#' floor unit" % (fi + 1))
			# 上方没有楼层覆盖的露天单元 → 无柱地板变体；其余（含顶层）→ 地板 + 4 根承重柱
			var next_rows = layouts[fi + 1]["rows"] if fi + 1 < floors_count else null
			var expected_bare := 0
			for uy in units_h:
				for ux in units_w:
					var here: bool = ux < String(floor_rows[uy]).length() and String(floor_rows[uy])[ux] == "#"
					if not here:
						continue
					var covered := true
					if next_rows != null:
						var nr: Array = next_rows
						covered = uy < nr.size() and ux < String(nr[uy]).length() and String(nr[uy])[ux] == "#"
					if not covered:
						expected_bare += 1
			var got_bare := 0
			var got_columns := 0
			for c in rooms_root.get_children():
				var rn := c as Node3D
				var is_bare := rn.scene_file_path.ends_with("room_unit_bare.tscn")
				var is_room := rn.scene_file_path.ends_with("room_unit.tscn")
				ok(is_bare or is_room, "floor unit should be a room_unit.tscn or room_unit_bare.tscn instance")
				ok(rn.get_node_or_null("Walls") == null, "floor unit instances should not carry their own walls")
				if is_bare:
					got_bare += 1
					ok(rn.get_node_or_null("Columns") == null, "Floor_%d bare unit should have no columns" % (fi + 1))
				else:
					got_columns += 1
					ok(rn.get_node_or_null("Columns") != null, "Floor_%d covered unit should keep its columns" % (fi + 1))
				var unit_meta = rn.get_meta("unit", null)
				ok(unit_meta is Vector2i, "floor unit should carry its unit coordinate meta")
				if unit_meta is Vector2i:
					var unit: Vector2i = unit_meta
					ok(unit.y >= 0 and unit.y < floor_rows.size() and unit.x >= 0 and unit.x < String(floor_rows[unit.y]).length() and String(floor_rows[unit.y])[unit.x] == "#", "Floor_%d unit %s should exist in the tier layout" % [fi + 1, str(unit)])
					if next_rows != null and unit.y >= 0 and unit.y < units_h and unit.x >= 0 and unit.x < units_w:
						var nr2: Array = next_rows
						var cov2: bool = unit.y < nr2.size() and unit.x < String(nr2[unit.y]).length() and String(nr2[unit.y])[unit.x] == "#"
						eq(is_bare, not cov2, "Floor_%d unit %s should use bare floor iff not covered by the floor above" % [fi + 1, str(unit)])
					var expected_pos := Vector3(
						float(unit.x * room_size) - float(w) / 2.0 + float(room_size) / 2.0,
						0.0,
						float(unit.y * room_size) - float(h) / 2.0 + float(room_size) / 2.0)
					ok(rn.position.is_equal_approx(expected_pos), "floor unit position should match its grid cell: " + str(unit))
			eq(got_bare, expected_bare, "Floor_%d open-air (bare floor) unit count" % (fi + 1))
			eq(got_columns, floor_units - expected_bare, "Floor_%d column-bearing unit count" % (fi + 1))

		# 每层：外围墙（沿该层自己的收进平面轮廓外圈，每段暴露边两块 mall_wall_4）
		var outer := floor_node.get_node_or_null("OuterWalls")
		ok(outer != null, "Floor_%d should contain OuterWalls" % (fi + 1))
		if outer != null:
			var floor_exposed := _exposed_sides(floor_rows, units_w, units_h)
			var removed_by_gate := int(gates_by_floor_removed.get(fi, 0))
			eq(outer.get_child_count(), floor_exposed * 2 - removed_by_gate, "Floor_%d OuterWalls should use two 4-cell wall pieces per exposed unit side, minus gate spans" % (fi + 1))
			for c in outer.get_children():
				ok(c.scene_file_path.ends_with("mall_wall_4.tscn"), "outer wall should be an instance of mall_wall_4.tscn")
				var own := c as Node3D
				var wp: Vector3 = own.position
				var along_x_outer: bool = absf(sin(own.rotation.y)) < 0.01
				if along_x_outer:
					var fz: float = fposmod(wp.z + float(h) / 2.0 + float(room_size) * 0.5, float(room_size)) - float(room_size) * 0.5
					ok(absf(fz) < 1e-3, "horizontal outer wall should sit on a unit boundary line: z=%.3f" % wp.z)
				else:
					var fx: float = fposmod(wp.x + float(w) / 2.0 + float(room_size) * 0.5, float(room_size)) - float(room_size) * 0.5
					ok(absf(fx) < 1e-3, "vertical outer wall should sit on a unit boundary line: x=%.3f" % wp.x)

		# 露台内圈墙：露天单元与相邻被覆盖单元之间的共享边（接在上一层外围墙正下方），把露台围住
		var terrace := floor_node.get_node_or_null("TerraceWalls")
		var next_rows_t = layouts[fi + 1]["rows"] if fi + 1 < floors_count else null
		if next_rows_t == null:
			ok(terrace == null or terrace.get_child_count() == 0, "Floor_%d (top floor) should have no TerraceWalls" % (fi + 1))
		else:
			var expected_terrace := _expected_terrace_walls(floor_rows, next_rows_t, units_w, units_h)
			ok(terrace != null, "Floor_%d should contain TerraceWalls" % (fi + 1))
			if terrace != null:
				eq(terrace.get_child_count(), expected_terrace, "Floor_%d TerraceWalls should use two 4-cell wall pieces per terrace/covered unit boundary" % (fi + 1))
				for c in terrace.get_children():
					ok(c.scene_file_path.ends_with("mall_wall_4.tscn"), "terrace wall should be an instance of mall_wall_4.tscn")
					var tw := c as Node3D
					var tp: Vector3 = tw.position
					ok(absf(tp.y) < 1e-3, "terrace wall should sit on this floor's level (y=0)")
					var along_x_t: bool = absf(sin(tw.rotation.y)) < 0.01
					if along_x_t:
						var fz2: float = fposmod(tp.z + float(h) / 2.0 + float(room_size) * 0.5, float(room_size)) - float(room_size) * 0.5
						ok(absf(fz2) < 1e-3, "horizontal terrace wall should sit on a unit boundary line: z=%.3f" % tp.z)
					else:
						var fx2: float = fposmod(tp.x + float(w) / 2.0 + float(room_size) * 0.5, float(room_size)) - float(room_size) * 0.5
						ok(absf(fx2) < 1e-3, "vertical terrace wall should sit on a unit boundary line: x=%.3f" % tp.x)
					# 与上一层外围墙同线同向：露台内圈墙正好在上层外围墙正下方
					if fi + 1 < floors_count:
						var upper_node := inst.get_node_or_null("Map/Floors/Floor_%d/OuterWalls" % (fi + 2))
						if upper_node != null:
							var matched := false
							for uc in upper_node.get_children():
								var uw := uc as Node3D
								if uw.position.distance_to(tp) < 1e-3 and absf(wrapf(uw.rotation.y - tw.rotation.y, -PI, PI)) < 1e-3:
									matched = true
									break
							ok(matched, "terrace wall should sit directly below an upper-floor outer wall at %s" % str(tp))

		if fi > 0:
			# 2F 及以上：除外围墙外里面只有承重柱——没有房间墙体/门框
			ok(floor_node.get_node_or_null("RoomWalls") == null, "Floor_%d should have no RoomWalls (upper floors: outer walls + columns only)" % (fi + 1))
			ok(floor_node.get_node_or_null("RoomDoors") == null, "Floor_%d should have no RoomDoors" % (fi + 1))
			continue

		# 1F：已购买房间的墙体与门框（沿区域最外圈承重柱柱心连线）
		var room_walls := floor_node.get_node_or_null("RoomWalls")
		var room_doors := floor_node.get_node_or_null("RoomDoors")
		ok(room_walls != null, "Floor_1 should contain RoomWalls")
		ok(room_doors != null, "Floor_1 should contain RoomDoors")
		var all_door_rects: Array = []
		if room_doors != null:
			eq(room_doors.get_child_count(), expected_door_count, "RoomDoors should have one door frame per door cell")
			for c in room_doors.get_children():
				ok(c.scene_file_path.ends_with("mall_door.tscn"), "room door should be a mall_door.tscn instance")
				var dn := c as Node3D
				var dp: Vector3 = dn.position
				var on_room_line := false
				for rd in room_defs:
					var x0: float = rd["x0"]
					var x1: float = rd["x1"]
					var z0: float = rd["z0"]
					var z1: float = rd["z1"]
					var on_x_line: bool = (absf(dp.x - x0) < 1e-3 or absf(dp.x - x1) < 1e-3) and dp.z >= z0 - 1e-3 and dp.z <= z1 + 1e-3
					var on_z_line: bool = (absf(dp.z - z0) < 1e-3 or absf(dp.z - z1) < 1e-3) and dp.x >= x0 - 1e-3 and dp.x <= x1 + 1e-3
					if on_x_line or on_z_line:
						on_room_line = true
						break
				ok(on_room_line, "door frame should sit on a room's outer column line: " + str(dp))
				all_door_rects.append(Rect2(dp.x - 0.5, dp.z - 0.5, 1.0, 1.0))
		if room_walls != null:
			eq(room_walls.get_child_count(), expected_wall_count, "RoomWalls should match the piece decomposition of the room regions")
			for c in room_walls.get_children():
				ok(c.scene_file_path.contains("mall_wall_"), "room wall should be a mall_wall_*.tscn instance")
				var wn := c as Node3D
				var length := float(int(wn.get_meta("length_cells", 0)))
				ok(length == 1.0 or length == 2.0 or length == 4.0, "wall piece length should be 1/2/4 cells, got %s" % str(length))
				var rd_use: Dictionary = {}
				for rd in room_defs:
					if String(wn.name).begins_with("Wall_%s_" % String(rd["id"])):
						rd_use = rd
						break
				if rd_use.is_empty() and not room_defs.is_empty():
					rd_use = room_defs[0]
				if rd_use.is_empty():
					continue
				var x0: float = rd_use["x0"]
				var x1: float = rd_use["x1"]
				var z0: float = rd_use["z0"]
				var z1: float = rd_use["z1"]
				var center := Vector2(wn.position.x, wn.position.z)
				var along_x: bool = absf(sin(wn.rotation.y)) < 0.01
				if along_x:
					ok((absf(center.y - z0) < 1e-3 or absf(center.y - z1) < 1e-3) and center.x >= x0 - 1e-3 and center.x <= x1 + 1e-3, "horizontal room wall should lie on the region's north/south outer column line: " + str(wn.position))
				else:
					ok((absf(center.x - x0) < 1e-3 or absf(center.x - x1) < 1e-3) and center.y >= z0 - 1e-3 and center.y <= z1 + 1e-3, "vertical room wall should lie on the region's west/east outer column line: " + str(wn.position))
				var dir := Vector2(1.0, 0.0) if along_x else Vector2(0.0, 1.0)
				for sg in [-1.0, 1.0]:
					var end_pt: Vector2 = center + dir * (length * 0.5 * float(sg))
					var on_column := false
					if along_x:
						var fx2: float = end_pt.x - x0
						var ix := int(round(fx2 / 4.0))
						on_column = absf(fx2 - float(ix) * 4.0) < 1e-3 and ix >= 0 and x0 + float(ix) * 4.0 <= x1 + 1e-3
					else:
						var fz2: float = end_pt.y - z0
						var iz := int(round(fz2 / 4.0))
						on_column = absf(fz2 - float(iz) * 4.0) < 1e-3 and iz >= 0 and z0 + float(iz) * 4.0 <= z1 + 1e-3
					var on_door := false
					for dr in all_door_rects:
						var rect: Rect2 = dr
						var on_x_edge: bool = (absf(end_pt.x - rect.position.x) < 1e-3 or absf(end_pt.x - rect.end.x) < 1e-3) and end_pt.y >= rect.position.y - 1e-3 and end_pt.y <= rect.end.y + 1e-3
						var on_z_edge: bool = (absf(end_pt.y - rect.position.y) < 1e-3 or absf(end_pt.y - rect.end.y) < 1e-3) and end_pt.x >= rect.position.x - 1e-3 and end_pt.x <= rect.end.x + 1e-3
						if on_x_edge or on_z_edge:
							on_door = true
							break
					ok(on_column or on_door, "room wall end must land on an outer-ring column or a door frame, got %s (wall %s)" % [str(end_pt), String(wn.name)])
	# 室外环境 / 地形：草地 + 广场 + 环路 + 行道树
	var terrain := inst.get_node_or_null("Terrain")
	ok(terrain != null, "preview should contain a Terrain node")
	if terrain != null:
		var tground := terrain.get_node_or_null("Ground")
		ok(tground != null and tground.scene_file_path.ends_with("terrain_ground.tscn"), "Terrain/Ground should be terrain_ground.tscn")
		var tplaza := terrain.get_node_or_null("Plaza")
		ok(tplaza != null and tplaza.scene_file_path.ends_with("terrain_plaza.tscn"), "Terrain/Plaza should be terrain_plaza.tscn")
		var troads := terrain.get_node_or_null("Roads")
		ok(troads != null and troads.get_child_count() == 4, "Terrain/Roads should hold 4 road strips")
		if troads != null:
			for rn in ["Road_N", "Road_S", "Road_W", "Road_E"]:
				var rnode := troads.get_node_or_null(rn) as Node3D
				ok(rnode != null, "missing " + rn)
				if rnode != null:
					var want_path := "terrain_road_h.tscn" if rn in ["Road_N", "Road_S"] else "terrain_road_v.tscn"
					ok(rnode.scene_file_path.ends_with(want_path), rn + " should use " + want_path)
					var want_pos := Vector3.ZERO
					match rn:
						"Road_N": want_pos = Vector3(0, 0, -40)
						"Road_S": want_pos = Vector3(0, 0, 40)
						"Road_W": want_pos = Vector3(-56, 0, 0)
						"Road_E": want_pos = Vector3(56, 0, 0)
					ok(rnode.position.is_equal_approx(want_pos), rn + " position mismatch: " + str(rnode.position))
		var tside := terrain.get_node_or_null("Sidewalk")
		ok(tside != null and tside.scene_file_path.ends_with("terrain_sidewalk.tscn"), "Terrain/Sidewalk should be terrain_sidewalk.tscn")
		if tside != null:
			ok((tside as Node3D).position.is_equal_approx(Vector3(0, 0, 30)), "sidewalk should lead from the gate (z=24) to the road (z=36)")
		var tcross := terrain.get_node_or_null("Crosswalk")
		ok(tcross != null and tcross.scene_file_path.ends_with("terrain_crosswalk.tscn"), "Terrain/Crosswalk should be terrain_crosswalk.tscn")
		# 副门（东/西/北东段/北西段）同样各有门口人行道 + 对应斑马线
		for sw in ["Sidewalk_East", "Sidewalk_West", "Sidewalk_North", "Sidewalk_NorthWest"]:
			var swn := terrain.get_node_or_null(sw)
			ok(swn != null and swn.scene_file_path.ends_with("terrain_sidewalk.tscn"), "Terrain/%s should be terrain_sidewalk.tscn" % sw)
		for cw in ["Crosswalk_East", "Crosswalk_West", "Crosswalk_North", "Crosswalk_NorthWest"]:
			var cwn := terrain.get_node_or_null(cw)
			ok(cwn != null and cwn.scene_file_path.ends_with("terrain_crosswalk.tscn"), "Terrain/%s should be terrain_crosswalk.tscn" % cw)
		# 东/西人行道旋转 90° 沿 X 铺 12m（x 40..52 / -52..-40），北侧两条沿 Z 铺 12m（z -36..-24）
		var se := terrain.get_node_or_null("Sidewalk_East") as Node3D
		if se != null:
			var e_local_x := se.transform.basis.x
			ok(absf(e_local_x.z) > 0.9 or absf(se.rotation.y) > 1.0, "east sidewalk rotated to run along X")
			ok(absf(se.position.x - 46.0) < 0.01 and absf(se.position.z) < 0.01, "east sidewalk centered between gate x=40 and road edge x=52")
		var sn := terrain.get_node_or_null("Sidewalk_North") as Node3D
		if sn != null:
			ok(absf(sn.position.x - 16.0) < 0.01 and absf(sn.position.z + 30.0) < 0.01, "north sidewalk centered between gate z=-24 and road edge z=-36")
		if tcross != null:
			ok((tcross as Node3D).position.is_equal_approx(Vector3(0, 0, 40)), "crosswalk should sit on the south road")
		var ttrees := terrain.get_node_or_null("Trees")
		ok(ttrees != null, "Terrain should contain Trees")
		if ttrees != null:
			ok(ttrees.get_child_count() >= 30, "Terrain should have a good number of trees, got %d" % ttrees.get_child_count())
			for tc in ttrees.get_children():
				ok(tc.scene_file_path.ends_with("terrain_tree.tscn"), "tree should be a terrain_tree.tscn instance")
				var tpos: Vector3 = (tc as Node3D).position
				var on_plaza: bool = absf(tpos.x) <= 52.0 and absf(tpos.y - (-0.06)) < 1e-3
				var on_ground: bool = absf(tpos.y - (-0.30)) < 1e-3
				ok(on_plaza or on_ground, "tree should stand on the plaza (-0.06) or ground (-0.30): " + str(tpos))
	inst.free()
