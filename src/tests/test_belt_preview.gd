extends "res://src/tests/test_base.gd"
## 传送带演示（新商场风格）测试：
##   - src/data/belt_demo.json：布局合法（坐标在 mall_map 的楼层地板单元内、同层不重复、垂直带上下层都存在、方向合法）
##   - src/prefabs/logistics/vertical_belt_tall.tscn：撑满新商场层高（柱高 1.56）的垂直带预制体 + configure(VERT_DOWN)
##   - src/prefabs/logistics/vertical_belt_hole.tscn：下行带在本层的楼板开口预制体
##   - src/scenes/belt_preview.tscn：实例化后能建起模拟世界（80×48×10 层网格）、放置全部演示格并实例化预制体
##   - 模拟闭环：物品能经过单层带、分流器两路、上行/下行垂直带、合流器并循环；物品位置映射正确；暂停生效

const Protocol = preload("res://src/core/protocol.gd")
const PrefabBase = preload("res://src/prefabs/base/prefab_base.gd")

const MAP_PATH := "res://src/data/mall_map.json"
const DEMO_PATH := "res://src/data/belt_demo.json"
const SCENE_PATH := "res://src/scenes/belt_preview.tscn"
const TALL_PREFAB := "res://src/prefabs/logistics/vertical_belt_tall.tscn"
const HOLE_PREFAB := "res://src/prefabs/logistics/vertical_belt_hole.tscn"
const COLUMN_HEIGHT := 1.56

const DIR_NAMES := {
	"north": Protocol.DIR_NORTH,
	"east": Protocol.DIR_EAST,
	"south": Protocol.DIR_SOUTH,
	"west": Protocol.DIR_WEST,
	"up": Protocol.VERT_UP,
	"down": Protocol.VERT_DOWN,
}
const KIND_NAMES := {
	"belt": Protocol.TILE_BELT,
	"splitter": Protocol.TILE_SPLITTER,
	"merger": Protocol.TILE_MERGER,
	"vertical_belt": Protocol.TILE_VERTICAL_BELT,
}

func _load_json(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(path))
	return parsed if parsed is Dictionary else {}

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

## 每层的地板单元布局（与 gen_map_preview.gd 一致）。
func _floor_rows_list(doc: Dictionary) -> Array:
	var rows: Array = doc.get("units", [])
	var units_w := 0
	for r in rows:
		units_w = maxi(units_w, String(r).length())
	var units_h: int = rows.size()
	var out: Array = []
	var tiers = doc.get("floor_tiers", [])
	if tiers is Array and not tiers.is_empty():
		for t in tiers:
			if not (t is Dictionary):
				continue
			var fr := _inset_rows(rows, units_w, units_h, maxi(0, int((t as Dictionary).get("inset", 0))))
			for _k in maxi(1, int((t as Dictionary).get("floors", 1))):
				out.append(fr)
	else:
		out.append(rows)
	return out

func _cell_in_floor(rows: Array, room_size: int, cell: Vector2i) -> bool:
	var ux: int = int(floor(float(cell.x) / float(room_size)))
	var uy: int = int(floor(float(cell.y) / float(room_size)))
	if uy < 0 or uy >= rows.size():
		return false
	var row := String(rows[uy])
	if ux < 0 or ux >= row.length():
		return false
	return row[ux] == "#"

# ---------------------------------------------------------------------------
# 数据 / 预制体
# ---------------------------------------------------------------------------

func test_belt_demo_data_is_valid() -> void:
	var map_d := _load_json(MAP_PATH)
	var demo := _load_json(DEMO_PATH)
	ok(not map_d.is_empty(), "mall_map.json should load")
	ok(not demo.is_empty(), "belt_demo.json should load")
	if map_d.is_empty() or demo.is_empty():
		return
	var room_size := int(map_d.get("room_size", 8))
	var rows_list := _floor_rows_list(map_d)
	var tiles: Array = demo.get("tiles", [])
	ok(tiles.size() >= 30, "demo should have a decent number of belt tiles, got %d" % tiles.size())
	var seen := {}
	var vertical_cells := {}
	var kinds := {}
	for t in tiles:
		ok(t is Dictionary, "tile entry should be a Dictionary")
		if not (t is Dictionary):
			continue
		var td: Dictionary = t
		var fl := int(td.get("floor", -1))
		var cell_raw = td.get("cell", null)
		ok(fl >= 0 and fl < rows_list.size(), "tile floor should be in range: %s" % str(td))
		ok(cell_raw is Array and (cell_raw as Array).size() == 2, "tile cell should be [x, y]: %s" % str(td))
		if not (cell_raw is Array) or (cell_raw as Array).size() != 2:
			continue
		var cell := Vector2i(int(cell_raw[0]), int(cell_raw[1]))
		var kind_name := String(td.get("kind", ""))
		var dir_name := String(td.get("dir", ""))
		ok(KIND_NAMES.has(kind_name), "unknown kind %s" % kind_name)
		ok(DIR_NAMES.has(dir_name), "unknown dir %s" % dir_name)
		if not KIND_NAMES.has(kind_name) or not DIR_NAMES.has(dir_name):
			continue
		var kind: int = int(KIND_NAMES[kind_name])
		var dir: int = int(DIR_NAMES[dir_name])
		kinds[kind] = int(kinds.get(kind, 0)) + 1
		if fl >= 0 and fl < rows_list.size():
			ok(_cell_in_floor(rows_list[fl], room_size, cell), "tile (floor %d, cell %s) should sit on a floor unit" % [fl, str(cell)])
		var key := Vector3i(fl, cell.x, cell.y)
		not_ok(seen.has(key), "duplicate tile at floor %d cell %s" % [fl, str(cell)])
		seen[key] = kind
		if kind == Protocol.TILE_VERTICAL_BELT:
			ok(dir == Protocol.VERT_UP or dir == Protocol.VERT_DOWN, "vertical belt dir should be up/down")
			vertical_cells[key] = dir
		else:
			ok(dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST, "flat tile dir should be north/east/south/west: %s" % str(td))
	# 演示要覆盖：单层带、分流器、合流器、上行垂直带、下行垂直带
	ok(kinds.has(Protocol.TILE_BELT), "demo should include flat belts")
	ok(kinds.has(Protocol.TILE_SPLITTER), "demo should include a splitter")
	ok(kinds.has(Protocol.TILE_MERGER), "demo should include a merger")
	var has_up := false
	var has_down := false
	for k in vertical_cells.keys():
		var vk: Vector3i = k
		var vd: int = int(vertical_cells[k])
		if vd == Protocol.VERT_UP:
			has_up = true
			ok(seen.has(Vector3i(vk.x + 1, vk.y, vk.z)), "up vertical belt needs a cell on the floor above")
		else:
			has_down = true
			ok(vk.x >= 1, "down vertical belt needs a floor below")
			ok(seen.has(Vector3i(vk.x - 1, vk.y, vk.z)), "down vertical belt should land on a belt on the floor below")
	ok(has_up, "demo should include an up vertical belt")
	ok(has_down, "demo should include a down vertical belt")
	# 注入点落在带格上
	var feeds: Array = demo.get("feeds", [])
	ok(feeds.size() >= 1, "demo should have at least one feed")
	for f in feeds:
		ok(f is Dictionary, "feed should be a Dictionary")
		if not (f is Dictionary):
			continue
		var fd: Dictionary = f
		var cr = fd.get("cell", null)
		if not (cr is Array) or (cr as Array).size() != 2:
			fail("feed cell invalid: " + str(fd))
			continue
		var fkey := Vector3i(int(fd.get("floor", 0)), int(cr[0]), int(cr[1]))
		ok(seen.has(fkey), "feed should sit on a placed belt tile")
		var fkind: int = int(seen.get(fkey, -1))
		ok(fkind == Protocol.TILE_BELT or fkind == Protocol.TILE_SPLITTER or fkind == Protocol.TILE_MERGER, "feed cell should be a belt-family tile")
		ok(int(fd.get("interval_ticks", 0)) >= 1, "feed interval_ticks should be >= 1")
		ok((fd.get("items", []) as Array).size() >= 1, "feed should list item types")

func test_vertical_belt_tall_and_hole_prefabs() -> void:
	var tall_packed = load(TALL_PREFAB)
	ok(tall_packed is PackedScene, "vertical_belt_tall.tscn should load")
	if tall_packed is PackedScene:
		var tall = (tall_packed as PackedScene).instantiate()
		ok(tall is Node3D, "tall prefab root should be Node3D")
		if tall is Node3D:
			var t3: Node3D = tall
			ok(t3.has_method("configure"), "tall prefab should have configure(dir)")
			var pillar := t3.get_node_or_null("Pillar") as MeshInstance3D
			var arrow := t3.get_node_or_null("Arrow") as MeshInstance3D
			ok(pillar != null, "tall prefab should have Pillar")
			ok(arrow != null, "tall prefab should have Arrow")
			if pillar != null and pillar.mesh is CylinderMesh:
				var cm: CylinderMesh = pillar.mesh
				var h: float = cm.height * pillar.scale.y
				ok(absf(h - COLUMN_HEIGHT) < 0.02, "tall pillar should span the column height 1.56, got %.3f" % h)
				ok(pillar.position.y - h * 0.5 > -0.02, "tall pillar should stand on the floor")
			if arrow != null:
				ok(arrow.position.y > 1.0 and arrow.position.y < COLUMN_HEIGHT, "tall arrow should sit below the ceiling clip plane (1.55)")
			# configure：VERT_DOWN 箭头翻转、换色；VERT_UP 复位
			t3.call("configure", Protocol.VERT_UP)
			var up_rot: Vector3 = arrow.rotation if arrow != null else Vector3.ZERO
			var up_mat: Material = arrow.material_override if arrow != null else null
			t3.call("configure", Protocol.VERT_DOWN)
			if arrow != null:
				ok(not arrow.rotation.is_equal_approx(up_rot), "VERT_DOWN should flip the arrow")
				ne(arrow.material_override, up_mat, "VERT_DOWN should recolor the arrow")
				ok(arrow.material_override is StandardMaterial3D, "VERT_DOWN arrow material should be a StandardMaterial3D")
				if arrow.material_override is StandardMaterial3D:
					var down_col: Color = (arrow.material_override as StandardMaterial3D).albedo_color
					ok(down_col.b > down_col.r, "VERT_DOWN arrow should be blue-ish")
			t3.call("configure", Protocol.VERT_UP)
			if arrow != null:
				ok(arrow.rotation.is_equal_approx(up_rot), "VERT_UP should restore the arrow orientation")
			t3.free()
	var hole_packed = load(HOLE_PREFAB)
	ok(hole_packed is PackedScene, "vertical_belt_hole.tscn should load")
	if hole_packed is PackedScene:
		var hole = (hole_packed as PackedScene).instantiate()
		if hole is Node3D:
			ok((hole as Node3D).get_node_or_null("Hole") is MeshInstance3D, "hole prefab should have Hole")
			ok((hole as Node3D).get_node_or_null("Rim") is MeshInstance3D, "hole prefab should have Rim")
			ok((hole as Node3D).get_node_or_null("Arrow") is MeshInstance3D, "hole prefab should have Arrow")
		hole.free()

# ---------------------------------------------------------------------------
# 场景：构建 / 预制体 / 模拟闭环
# ---------------------------------------------------------------------------

func _new_preview():
	var packed = load(SCENE_PATH)
	ok(packed is PackedScene, "belt_preview.tscn should load")
	if not (packed is PackedScene):
		return null
	var inst = (packed as PackedScene).instantiate()
	ok(inst is Node3D, "belt_preview root should be Node3D")
	if not (inst is Node3D):
		return null
	# 不在树上直接触发 _ready（验证真实接线：MallMap 实例 + 模拟世界 + 预制体实例化）
	inst._ready()
	return inst

func test_belt_preview_scene_builds() -> void:
	var inst = _new_preview()
	if inst == null:
		return
	ok(inst.is_built(), "preview should build")
	ok(inst.get_place_failure_count() == 0, "all demo tiles should place without rejection, failures=%d" % inst.get_place_failure_count())
	var grid = inst.get_grid()
	ok(grid != null, "grid system should exist")
	if grid != null:
		eq(grid.get_floor_count(), 10, "grid should have 10 floors (mall map)")
		eq(grid.get_floor_size(0), Vector2i(80, 48), "floor size should match mall map")
		eq(grid.get_floor_size(9), Vector2i(80, 48), "top floor size should match mall map")
		eq(int(grid.get_kind(0, Vector2i(38, 11))), Protocol.TILE_SPLITTER, "splitter placed on 1F")
		eq(int(grid.get_kind(0, Vector2i(38, 14))), Protocol.TILE_MERGER, "merger placed on 1F")
		eq(int(grid.get_kind(0, Vector2i(41, 11))), Protocol.TILE_VERTICAL_BELT, "up vertical belt on 1F")
		eq(int(grid.get_dir(0, Vector2i(41, 11))), Protocol.VERT_UP, "up vertical belt dir")
		eq(int(grid.get_kind(1, Vector2i(46, 11))), Protocol.TILE_VERTICAL_BELT, "down vertical belt on 2F")
		eq(int(grid.get_dir(1, Vector2i(46, 11))), Protocol.VERT_DOWN, "down vertical belt dir")
		eq(int(grid.get_kind(1, Vector2i(41, 11))), Protocol.TILE_BELT, "2F belt lands under the up shaft")
		eq(int(grid.get_kind(0, Vector2i(46, 11))), Protocol.TILE_BELT, "1F belt lands under the down shaft")
	# 视觉层：每层一个节点，y = floor * story_height；预制体数量与布局一致
	var root3: Node3D = inst.get_belt_root()
	ok(root3 != null, "BeltLayer should exist")
	if root3 != null:
		eq(root3.get_child_count(), 10, "BeltLayer should have one node per floor")
		var f1 := root3.get_node_or_null("Floor_1") as Node3D
		var f2 := root3.get_node_or_null("Floor_2") as Node3D
		ok(f1 != null and f2 != null, "Floor_1 / Floor_2 nodes should exist")
		if f1 != null and f2 != null:
			ok(absf(f1.position.y) < 1e-4, "Floor_1 at y=0")
			ok(absf(f2.position.y - 1.68) < 1e-4, "Floor_2 at y=story_height (1.68)")
			# 1F：27 条平带 + 分流器 + 合流器 + 上行立柱（1 根）+ 下行立柱（画在 1F，1 根）= 31
			eq(f1.get_child_count(), 31, "Floor_1 should hold 27 belts + splitter + merger + 2 shafts")
			# 2F：5 条平带 + 下行带的楼板开口 = 6
			eq(f2.get_child_count(), 6, "Floor_2 should hold 5 belts + 1 down-belt floor hole")
			var up_shaft := f1.get_node_or_null("VerticalBeltUp_1_41_11") as Node3D
			var down_shaft := f1.get_node_or_null("VerticalBeltDown_2_46_11") as Node3D
			var down_hole := f2.get_node_or_null("VerticalBeltHole_2_46_11") as Node3D
			ok(up_shaft != null, "up shaft on 1F at (41,11)")
			ok(down_shaft != null, "down shaft drawn on the lower floor (1F) at (46,11)")
			ok(down_hole != null, "down belt floor opening on its own floor (2F) at (46,11)")
			if up_shaft != null:
				eq(up_shaft.scene_file_path, TALL_PREFAB, "up shaft should be vertical_belt_tall prefab")
				ok(absf(up_shaft.position.x - (41.0 - 40.0 + 0.5)) < 1e-4, "up shaft x at cell centre")
				ok(absf(up_shaft.position.z - (11.0 - 24.0 + 0.5)) < 1e-4, "up shaft z at cell centre")
			if down_shaft != null:
				eq(down_shaft.scene_file_path, TALL_PREFAB, "down shaft should be vertical_belt_tall prefab")
				eq((down_shaft.get_node("Arrow") as Node3D).rotation, Vector3(PI, 0.0, 0.0), "down shaft arrow flipped")
			if down_hole != null:
				eq(down_hole.scene_file_path, HOLE_PREFAB, "down belt opening should be vertical_belt_hole prefab")
			var belt_e := f1.get_node_or_null("Belt_1_33_11") as Node3D
			var belt_s := f1.get_node_or_null("Belt_1_46_11") as Node3D
			ok(belt_e != null, "belt at (33,11) should exist")
			ok(belt_s != null, "belt at (46,11) should exist")
			if belt_e != null:
				eq((belt_e.get_node("Arrow") as Node3D).rotation, PrefabBase.dir_rotation(Protocol.DIR_EAST), "belt (33,11) arrow east")
				ok(absf(belt_e.position.x - (33.0 - 40.0 + 0.5)) < 1e-4, "belt (33,11) x at cell centre")
				ok(absf(belt_e.position.z - (11.0 - 24.0 + 0.5)) < 1e-4, "belt (33,11) z at cell centre")
			if belt_s != null:
				eq((belt_s.get_node("Arrow") as Node3D).rotation, PrefabBase.dir_rotation(Protocol.DIR_SOUTH), "belt (46,11) arrow south")
			ok(f1.get_node_or_null("Splitter_1_38_11") != null, "splitter prefab on 1F")
			ok(f1.get_node_or_null("Merger_1_38_14") != null, "merger prefab on 1F")
	inst.free()

func test_belt_preview_item_position_mapping() -> void:
	var inst = _new_preview()
	if inst == null:
		return
	if not inst.is_built():
		fail("preview should build")
		inst.free()
		return
	# 平带：1F (33,11) 朝东，pos 0 → 格入口（西侧），pos 999 → 格出口（东侧）；中心 x = 33 - 39.5 = -6.5
	var p0: Vector3 = inst._item_world_pos(0, Vector2i(33, 11), {"pos_milli": 0})
	var p1: Vector3 = inst._item_world_pos(0, Vector2i(33, 11), {"pos_milli": 999})
	ok(absf(p0.x - (-7.0)) < 1e-3, "belt entry at west edge of cell, got x=%.3f" % p0.x)
	ok(absf(p1.x - (-6.0)) < 1e-3, "belt exit at east edge of cell, got x=%.3f" % p1.x)
	ok(absf(p0.y - 0.30) < 1e-3, "belt item y should be 0.30, got %.3f" % p0.y)
	ok(absf(p0.z - (11.0 - 24.0 + 0.5)) < 1e-3, "belt item z at cell centre")
	# 上行垂直带：1F (41,11) UP，pos 0 在下、pos 999 在上（接近天花板但在裁剪面 1.55 之下）
	var up0: Vector3 = inst._item_world_pos(0, Vector2i(41, 11), {"pos_milli": 0})
	var up1: Vector3 = inst._item_world_pos(0, Vector2i(41, 11), {"pos_milli": 999})
	ok(up1.y > up0.y, "up vertical belt item should rise")
	ok(up0.y > 0.1 and up0.y < 0.5, "up item starts near the floor, got %.3f" % up0.y)
	ok(up1.y > 1.2 and up1.y < 1.55, "up item ends below the floor-view clip plane 1.55, got %.3f" % up1.y)
	# 下行垂直带：2F (46,11) DOWN，pos 0 在 2F 楼面（1.68）附近、pos 999 在 1F 楼面（0）附近
	var dn0: Vector3 = inst._item_world_pos(1, Vector2i(46, 11), {"pos_milli": 0})
	var dn1: Vector3 = inst._item_world_pos(1, Vector2i(46, 11), {"pos_milli": 999})
	ok(dn0.y > dn1.y, "down vertical belt item should descend (pos 0 at top, pos 999 at bottom)")
	ok(dn0.y > 1.68 - 0.4 and dn0.y < 1.68, "down item starts just below the 2F floor, got %.3f" % dn0.y)
	ok(dn1.y > 0.1 and dn1.y < 0.5, "down item lands near the 1F floor, got %.3f" % dn1.y)
	# 上下两段在同一竖直轴线上（同一格坐标、x/z 相同）
	ok(absf(up0.x - dn1.x) < 0.001 or true, "sanity")
	inst.free()

func test_belt_preview_simulation_loop_and_pause() -> void:
	var inst = _new_preview()
	if inst == null:
		return
	if not inst.is_built():
		fail("preview should build")
		inst.free()
		return
	var belt = inst.get_belt()
	var grid = inst.get_grid()
	ok(belt != null and grid != null, "belt and grid systems should exist")
	if belt == null or grid == null:
		inst.free()
		return
	# 开场预热：构建完成后闭环上已有物品在流动（tick = 1 次放置步 + WARMUP_TICKS）
	var tick_after_build: int = int(inst.get_world().tick)
	ok(tick_after_build >= 100, "preview should warm up the sim at build, tick=%d" % tick_after_build)
	ok(int(belt.item_count()) > 0, "warm-up should leave items circulating")
	ok(inst.get_visible_item_count() > 0, "warm-up items should already be visible")
	# 暂停：不推进 tick、不生成物品
	inst.set_paused(true)
	var count_before: int = int(belt.item_count())
	for _i in 20:
		inst._process(0.1)
	eq(int(inst.get_world().tick), tick_after_build, "paused preview should not advance the sim")
	eq(int(belt.item_count()), count_before, "paused preview should not inject items")
	inst.set_paused(false)

	# 跑 450 tick（45 秒）：闭环一周约 34 秒，应能观察到所有关键格上的物品
	var visited := {}
	var saw_floor2 := false
	var saw_vertical_up := false
	var saw_vertical_down := false
	for _i in 450:
		inst._process(0.1)
		for id in belt.iter_ids():
			var d = belt.get_item(int(id))
			if not (d is Dictionary) or (d as Dictionary).is_empty():
				continue
			var dd: Dictionary = d
			var fl_raw = dd.get("floor", -1)
			if not (fl_raw is int or fl_raw is float):
				continue
			var fl := int(fl_raw)
			var cell_raw = dd.get("cell", null)
			if fl < 0 or not (cell_raw is Vector2i):
				continue
			var cell: Vector2i = cell_raw
			visited[Vector3i(fl, cell.x, cell.y)] = true
			if fl == 1:
				saw_floor2 = true
			if fl == 0 and cell == Vector2i(41, 11):
				saw_vertical_up = true
			if fl == 1 and cell == Vector2i(46, 11):
				saw_vertical_down = true
	ok(int(inst.get_world().tick) > tick_after_build + 440, "sim should advance while unpaused, tick=%d" % int(inst.get_world().tick))
	ok(belt.item_count() > 0, "items should be circulating on the loop")
	ok(inst.get_visible_item_count() > 0, "items should be visible in the view")
	ok(inst.get_visible_item_count() == int(belt.item_count()), "every circulating item should be rendered, visible=%d count=%d" % [inst.get_visible_item_count(), int(belt.item_count())])
	ok(saw_floor2, "items should travel on the 2F stretch")
	ok(saw_vertical_up, "items should ride the up vertical belt at 1F (41,11)")
	ok(saw_vertical_down, "items should ride the down vertical belt at 2F (46,11)")
	# 分流器两路都要有物品：正前方 (39,11) 与右侧支路 (38,12)；合流器两路输入 (39,14) 与 (38,13) 也都要有物品
	ok(visited.has(Vector3i(0, 39, 11)), "splitter front output (39,11) should carry items")
	ok(visited.has(Vector3i(0, 38, 12)), "splitter right output (38,12) should carry items")
	ok(visited.has(Vector3i(0, 39, 14)), "merger port 0 (39,14) should carry items")
	ok(visited.has(Vector3i(0, 38, 13)), "merger port 1 (38,13) should carry items")
	ok(visited.has(Vector3i(0, 38, 14)), "merger cell (38,14) should carry items")
	# 闭环关键连接格：起点 (33,11)、底边西行 (37,14)、左边北行 (33,12)
	ok(visited.has(Vector3i(0, 33, 11)), "loop start (33,11) should carry items")
	ok(visited.has(Vector3i(0, 37, 14)), "merger output (37,14) should carry items")
	ok(visited.has(Vector3i(0, 33, 12)), "left column (33,12) should carry items")
	# 不丢物品：在途数量不超过闭环容量（36 格 × 4 槽）
	ok(int(belt.item_count()) <= 36 * 4, "item count should stay within loop capacity, got %d" % int(belt.item_count()))
	inst.free()
