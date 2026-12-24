extends "res://src/tests/test_base.gd"
## 商场平面预览（设计稿）测试：
##   - src/data/mall_map.json：地图尺寸、楼体轮廓、已购买房间与门洞数据合法
##   - src/prefabs/mall_*.tscn：承重柱 / 墙壁 / 门框 / 地板预制体存在
##   - src/scenes/mall_map_preview.tscn：正俯视相机、地板格数、柱网、墙与门框数量

const DATA_PATH := "res://src/data/mall_map.json"
const SCENE_PATH := "res://src/scenes/mall_map_preview.tscn"
const PREFABS := ["mall_floor_plain", "mall_floor_room", "mall_column", "mall_wall", "mall_door"]

func _load_doc() -> Dictionary:
	if not FileAccess.file_exists(DATA_PATH):
		return {}
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(DATA_PATH))
	return parsed if parsed is Dictionary else {}

func test_mall_map_data_is_valid() -> void:
	var doc := _load_doc()
	ok(not doc.is_empty(), "mall_map.json should parse")
	if doc.is_empty():
		return
	var w := int(doc.get("w", 0))
	var h := int(doc.get("h", 0))
	ok(w >= 24 and h >= 16, "map should be much larger than the old 12x8 floor: %dx%d" % [w, h])
	var rows: Array = doc.get("footprint", [])
	eq(rows.size(), h, "footprint row count should match h")
	var inside := 0
	for r in rows:
		var s := String(r)
		eq(s.length(), w, "footprint row width should match w")
		for ch in s:
			if ch == "#":
				inside += 1
	ok(inside > 400, "footprint should cover a large mall floor: %d cells" % inside)
	ok(int(doc.get("column_step", 0)) >= 1, "column_step should be set")

func test_mall_map_rooms_inside_footprint_and_not_overlapping() -> void:
	var doc := _load_doc()
	ok(not doc.is_empty(), "mall_map.json should parse")
	if doc.is_empty():
		return
	var w := int(doc.get("w", 0))
	var h := int(doc.get("h", 0))
	var rows: Array = doc.get("footprint", [])
	var rooms: Array = doc.get("rooms", [])
	ok(rooms.size() >= 4, "should have several purchased rooms")
	var seen := {}
	for room in rooms:
		var r: Dictionary = room
		var rect: Array = r.get("rect", [])
		eq(rect.size(), 4, "room rect should have 4 values")
		if rect.size() != 4:
			continue
		var x0 := int(rect[0])
		var y0 := int(rect[1])
		var rw := int(rect[2])
		var rh := int(rect[3])
		ok(rw > 0 and rh > 0, "room size should be positive")
		for y in range(y0, y0 + rh):
			for x in range(x0, x0 + rw):
				ok(x >= 0 and x < w and y >= 0 and y < h, "room cell should be in bounds (%d,%d)" % [x, y])
				if y >= 0 and y < rows.size() and x >= 0 and x < String(rows[y]).length():
					eq(String(rows[y])[x], "#", "room cell should be inside footprint (%d,%d)" % [x, y])
				var key := Vector2i(x, y)
				not_ok(seen.has(key), "rooms should not overlap at %s" % str(key))
				seen[key] = true
		for door in r.get("doors", []):
			var d: Dictionary = door
			var side := String(d.get("side", ""))
			ok(side in ["north", "south", "east", "west"], "door side should be valid: " + side)
			var span_len := rw if side in ["north", "south"] else rh
			var off := int(d.get("offset", -1))
			var wid := int(d.get("width", 0))
			ok(off >= 0 and wid >= 1 and off + wid <= span_len, "door should fit on its wall (%s offset=%d width=%d span=%d)" % [side, off, wid, span_len])

func test_mall_prefabs_exist() -> void:
	for n in PREFABS:
		var p := "res://src/prefabs/%s.tscn" % n
		ok(ResourceLoader.exists(p), "missing prefab: " + p)
		var packed = load(p) if ResourceLoader.exists(p) else null
		ok(packed is PackedScene, p + " should load as PackedScene")

func test_mall_map_preview_scene_structure() -> void:
	var doc := _load_doc()
	ok(not doc.is_empty(), "mall_map.json should parse")
	if doc.is_empty():
		return
	var w := int(doc.get("w", 0))
	var h := int(doc.get("h", 0))
	var rows: Array = doc.get("footprint", [])
	var cells := 0
	for r in rows:
		for ch in String(r):
			if ch == "#":
				cells += 1
	var room_cells := 0
	var door_slots := 0
	var rooms: Array = doc.get("rooms", [])
	for room in rooms:
		var rr: Dictionary = room
		var rect: Array = rr.get("rect", [0, 0, 0, 0])
		room_cells += int(rect[2]) * int(rect[3])
		for door in rr.get("doors", []):
			door_slots += int((door as Dictionary).get("width", 1))

	var packed = load(SCENE_PATH)
	ok(packed is PackedScene, "mall_map_preview.tscn should load")
	if not (packed is PackedScene):
		return
	var inst = (packed as PackedScene).instantiate()
	ok(inst is Node3D, "preview root should be Node3D")
	var cam := inst.get_node_or_null("OrthoCamera") as Camera3D
	ok(cam != null, "preview should contain OrthoCamera")
	if cam != null:
		eq(cam.projection, Camera3D.PROJECTION_ORTHOGONAL, "preview camera should be orthographic")
		ok((-cam.transform.basis.z).is_equal_approx(Vector3.DOWN), "preview camera should look straight down")
		ok(cam.transform.basis.is_equal_approx(Basis(Vector3(1, 0, 0), Vector3(0, 0, -1), Vector3(0, 1, 0))), "preview camera should be locked top-down")
	var map := inst.get_node_or_null("Map")
	ok(map != null, "preview should contain Map node")
	if map != null:
		var fl := map.get_node_or_null("Floor")
		var cols := map.get_node_or_null("Columns")
		var walls := map.get_node_or_null("Walls")
		var doors := map.get_node_or_null("Doors")
		ok(fl != null and cols != null and walls != null and doors != null, "Map should contain Floor/Columns/Walls/Doors")
		if fl != null:
			eq(fl.get_child_count(), cells, "Floor should have one tile per footprint cell")
			var room_tiles := 0
			var plain_tiles := 0
			for c in fl.get_children():
				if String(c.name).begins_with("Floor_"):
					if c.scene_file_path.ends_with("mall_floor_room.tscn"):
						room_tiles += 1
					elif c.scene_file_path.ends_with("mall_floor_plain.tscn"):
						plain_tiles += 1
			eq(room_tiles, room_cells, "room floor tiles should match purchased room cells")
			eq(plain_tiles, cells - room_cells, "plain floor tiles should match unpurchased cells")
		if cols != null:
			ok(cols.get_child_count() > 0, "Columns should be placed")
			var step := maxi(1, int(doc.get("column_step", 2)))
			var bad := 0
			for c in cols.get_children():
				var p: Vector3 = (c as Node3D).position
				var gi := int(round(p.x + float(w) / 2.0))
				var gj := int(round(p.z + float(h) / 2.0))
				if posmod(gi, step) != 0 or posmod(gj, step) != 0:
					bad += 1
			eq(bad, 0, "columns should sit on the column grid (every column_step cells)")
		if walls != null:
			ok(walls.get_child_count() > 0, "Walls should be placed around purchased rooms")
		if doors != null:
			eq(doors.get_child_count(), door_slots, "Doors should have one frame per door cell")
	inst.free()
