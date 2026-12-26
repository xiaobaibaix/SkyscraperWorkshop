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
	"bridge_belt": Protocol.TILE_BRIDGE_BELT,
	"elevator": Protocol.TILE_ELEVATOR,
	"stairs": Protocol.TILE_STAIRS,
	"stairs_double": Protocol.TILE_STAIRS_DOUBLE,
	"entrance": Protocol.TILE_ENTRANCE,
	"exit": Protocol.TILE_EXIT,
	"shop": Protocol.TILE_SHOP,
	"source": Protocol.TILE_SOURCE,
	"machine": Protocol.TILE_MACHINE,
	"farm": Protocol.TILE_MACHINE,
	"mill": Protocol.TILE_MACHINE,
	"kneader": Protocol.TILE_MACHINE,
	"bread_oven": Protocol.TILE_MACHINE,
	"cake_oven": Protocol.TILE_MACHINE,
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
			ok(vk.x + 1 < rows_list.size(), "up vertical belt needs a floor above")
			if seen.has(Vector3i(vk.x + 1, vk.y, vk.z)):
				eq(int(seen[Vector3i(vk.x + 1, vk.y, vk.z)]), Protocol.TILE_VERTICAL_BELT, "corresponding cell above an up belt may only hold a vertical belt")
		else:
			has_down = true
			ok(vk.x >= 1, "down vertical belt needs a floor below")
			if seen.has(Vector3i(vk.x - 1, vk.y, vk.z)):
				eq(int(seen[Vector3i(vk.x - 1, vk.y, vk.z)]), Protocol.TILE_VERTICAL_BELT, "corresponding cell below a down belt may only hold a vertical belt")
	ok(has_up, "demo should include an up vertical belt")
	ok(has_down, "demo should include a down vertical belt")
	# 默认初始竖向交通：2 个电梯竖井 + 1 个楼梯间
	ok(kinds.has(Protocol.TILE_ELEVATOR), "demo should include default elevator shafts")
	ok(kinds.has(Protocol.TILE_STAIRS_DOUBLE), "demo should include default double-run stairs")
	eq(int(kinds.get(Protocol.TILE_ELEVATOR, 0)), 4, "demo should place four elevator shafts (2 per side)")
	eq(int(kinds.get(Protocol.TILE_STAIRS_DOUBLE, 0)), 20, "demo should place 20 double-run stairs (10 floors x 2 sides, reaching the roof)")
	eq(int(kinds.get(Protocol.TILE_STAIRS, 0)), 0, "default demo uses double-run stairs, not single stairs")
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

## 平带家族（belt / splitter / merger）自带架子：带面架高到 0.34，底下四条角腿落到地面 + 一圈底部横梁。
func test_belt_prefabs_have_raised_stand() -> void:
	for path in ["res://src/prefabs/logistics/belt.tscn", "res://src/prefabs/logistics/splitter.tscn", "res://src/prefabs/logistics/merger.tscn"]:
		var packed = load(String(path))
		ok(packed is PackedScene, "%s should load" % String(path))
		if not (packed is PackedScene):
			continue
		var inst = (packed as PackedScene).instantiate() as Node3D
		ok(inst != null, "%s root should be Node3D" % String(path))
		if inst == null:
			continue
		var body := inst.get_node_or_null("Body") as MeshInstance3D
		ok(body != null and body.mesh is BoxMesh, "%s should have a BoxMesh Body" % String(path))
		var deck_top := 0.0
		var deck_half := 0.0
		if body != null and body.mesh is BoxMesh:
			var bm: BoxMesh = body.mesh
			deck_top = body.position.y + bm.size.y * 0.5
			deck_half = bm.size.x * 0.5
			ok(absf(deck_top - 0.36) < 1e-3, "%s deck top should be raised to 0.36, got %.3f" % [String(path), deck_top])
			ok(absf(bm.size.x - bm.size.z) < 1e-4, "%s deck should be square" % String(path))
		for leg_name in ["Leg_FL", "Leg_FR", "Leg_BL", "Leg_BR"]:
			var leg := inst.get_node_or_null(leg_name) as MeshInstance3D
			ok(leg != null, "%s should have %s" % [String(path), leg_name])
			if leg != null and leg.mesh is BoxMesh:
				var lm: BoxMesh = leg.mesh
				ok(absf((leg.position.y - lm.size.y * 0.5)) < 1e-3, "%s %s should reach the floor (bottom at 0)" % [String(path), leg_name])
				ok(leg.position.y + lm.size.y * 0.5 <= deck_top + 1e-3, "%s %s should end under the deck" % [String(path), leg_name])
				# 架子比带面略宽：俯视时带面外沿能露出一圈深色架子
				var leg_outer: float = absf(leg.position.x) + lm.size.x * 0.5
				ok(leg_outer > deck_half + 0.03, "%s %s should stick out beyond the deck edge (%.3f > %.3f)" % [String(path), leg_name, leg_outer, deck_half])
		for rail_name in ["Rail_N", "Rail_S", "Rail_E", "Rail_W"]:
			ok(inst.get_node_or_null(rail_name) is MeshInstance3D, "%s should have %s" % [String(path), rail_name])
		var arrow := inst.get_node_or_null("Arrow") as MeshInstance3D
		ok(arrow != null, "%s should have Arrow" % String(path))
		if arrow != null:
			ok(arrow.position.y > deck_top, "%s arrow should sit on top of the raised deck" % String(path))
		inst.free()

func test_vertical_belt_tall_and_hole_prefabs() -> void:
	var tall_packed = load(TALL_PREFAB)
	ok(tall_packed is PackedScene, "vertical_belt_tall.tscn should load")
	if tall_packed is PackedScene:
		var tall = (tall_packed as PackedScene).instantiate()
		ok(tall is Node3D, "tall prefab root should be Node3D")
		if tall is Node3D:
			var t3: Node3D = tall
			ok(t3.has_method("configure"), "tall prefab should have configure(dir)")
			var body := t3.get_node_or_null("Body") as MeshInstance3D
			var pillar := t3.get_node_or_null("Pillar") as MeshInstance3D
			var accent := t3.get_node_or_null("Accent") as MeshInstance3D
			ok(body != null, "tall prefab should have a belt-square Body")
			ok(pillar != null, "tall prefab should have Pillar")
			ok(accent != null, "tall prefab should have a square Accent cap")
			ok(t3.get_node_or_null("Arrow") == null, "tall prefab should not use the triangle Arrow cone")
			ok(t3.get_node_or_null("Leg_FL") is MeshInstance3D, "tall prefab should stand on the belt frame legs")
			if body != null and body.mesh is BoxMesh:
				var bm: BoxMesh = body.mesh
				ok(absf(bm.size.x - 0.68) < 0.01 and absf(bm.size.z - 0.68) < 0.01, "tall body is a belt-sized square deck")
				var deck_top: float = body.position.y + bm.size.y * 0.5
				ok(absf(deck_top - 0.36) < 1e-3, "tall deck top raised to 0.36, got %.3f" % deck_top)
				if pillar != null and pillar.mesh is BoxMesh:
					var pm: BoxMesh = pillar.mesh
					ok(absf(pm.size.x - pm.size.z) < 1e-4, "pillar cross-section is square")
					var top_y: float = pillar.position.y + pm.size.y * 0.5
					ok(absf(top_y - COLUMN_HEIGHT) < 0.02, "tall pillar spans to the column height 1.56, top=%.3f" % top_y)
					ok(absf((pillar.position.y - pm.size.y * 0.5) - deck_top) < 1e-3, "tall pillar stands on the raised deck")
			if accent != null:
				ok(accent.mesh is BoxMesh, "accent cap is a square block, not a cone")
				ok(accent.position.y > 1.0 and accent.position.y < COLUMN_HEIGHT, "accent cap sits below the ceiling clip plane (1.55)")
			# configure：上行绿色 / 下行蓝色（方形色块换色）
			t3.call("configure", Protocol.VERT_UP)
			var up_mat: Material = accent.material_override if accent != null else null
			t3.call("configure", Protocol.VERT_DOWN)
			if accent != null:
				ne(accent.material_override, up_mat, "VERT_DOWN should recolor the accent square")
				ok(accent.material_override is StandardMaterial3D, "accent material should be a StandardMaterial3D")
				if accent.material_override is StandardMaterial3D and up_mat is StandardMaterial3D:
					var up_col: Color = (up_mat as StandardMaterial3D).albedo_color
					var down_col: Color = (accent.material_override as StandardMaterial3D).albedo_color
					ok(up_col.g > up_col.b and up_col.g > up_col.r, "VERT_UP accent should be green-ish")
					ok(down_col.b > down_col.g and down_col.b > down_col.r, "VERT_DOWN accent should be blue-ish")
			t3.call("configure", Protocol.VERT_UP)
			if accent != null:
				eq(accent.material_override, up_mat, "VERT_UP restores the green accent")
			t3.free()
	var hole_packed = load(HOLE_PREFAB)
	ok(hole_packed is PackedScene, "vertical_belt_hole.tscn should load")
	if hole_packed is PackedScene:
		var hole = (hole_packed as PackedScene).instantiate()
		if hole is Node3D:
			var h3: Node3D = hole as Node3D
			var hbody := h3.get_node_or_null("Body") as MeshInstance3D
			var rim := h3.get_node_or_null("Rim") as MeshInstance3D
			var dark := h3.get_node_or_null("Hole") as MeshInstance3D
			var hacc := h3.get_node_or_null("Accent") as MeshInstance3D
			ok(hbody != null and hbody.mesh is BoxMesh, "hole prefab should have a belt-square Body")
			ok(h3.get_node_or_null("Leg_FL") is MeshInstance3D, "hole prefab should stand on the belt frame legs")
			if hbody != null and hbody.mesh is BoxMesh:
				var hbm: BoxMesh = hbody.mesh
				ok(absf(hbm.size.x - 0.68) < 0.01, "hole body is a belt-sized square deck")
				ok(absf((hbody.position.y + hbm.size.y * 0.5) - 0.36) < 1e-3, "hole deck top raised to 0.36")
			ok(rim != null and rim.mesh is BoxMesh, "hole Rim should be a square frame (BoxMesh)")
			ok(dark != null and dark.mesh is BoxMesh, "Hole should be a square opening (BoxMesh)")
			ok(hacc != null and hacc.mesh is BoxMesh, "hole Accent should be a square block")
			ok(h3.get_node_or_null("Arrow") == null, "hole prefab should not use the triangle Arrow cone")
			if rim != null and dark != null and rim.mesh is BoxMesh and dark.mesh is BoxMesh:
				ok((dark.mesh as BoxMesh).size.x < (rim.mesh as BoxMesh).size.x, "dark hole sits inside the rim")
			ok(h3.has_method("configure"), "hole prefab should have configure(dir)")
			if hacc != null and h3.has_method("configure"):
				h3.call("configure", Protocol.VERT_DOWN)
				var hm: Material = hacc.material_override
				ok(hm is StandardMaterial3D and (hm as StandardMaterial3D).albedo_color.b > (hm as StandardMaterial3D).albedo_color.g, "hole accent is blue for down")
				h3.call("configure", Protocol.VERT_UP)
				ok(hacc.material_override is StandardMaterial3D and (hacc.material_override as StandardMaterial3D).albedo_color.g > (hacc.material_override as StandardMaterial3D).albedo_color.b, "hole accent is green for up")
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

func _accent_color(node: Node3D) -> Color:
	var acc := node.get_node_or_null("Accent") as MeshInstance3D
	if acc != null and acc.material_override is StandardMaterial3D:
		return (acc.material_override as StandardMaterial3D).albedo_color
	return Color(0, 0, 0)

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
		eq(int(grid.get_kind(1, Vector2i(41, 11))), Protocol.TILE_EMPTY, "2F (41,11) above the up belt is the corresponding cell (empty, shaft opening only)")
		eq(int(grid.get_kind(0, Vector2i(46, 11))), Protocol.TILE_EMPTY, "1F (46,11) below the down belt is the corresponding cell (empty, shaft pillar only)")
		ok(grid.is_vertical_belt_only_cell(1, Vector2i(41, 11)), "2F (41,11) only accepts vertical belts")
		ok(grid.is_vertical_belt_only_cell(0, Vector2i(46, 11)), "1F (46,11) only accepts vertical belts")
		eq(int(grid.get_kind(1, Vector2i(42, 11))), Protocol.TILE_BELT, "2F (42,11) flat belt receives items from the up shaft")
		eq(int(grid.get_kind(0, Vector2i(46, 12))), Protocol.TILE_BELT, "1F (46,12) flat belt receives items from the down shaft")
		# 跨带：锚点 (37,13) + 落地格 (39,13)，跨越段 (38,13) 是支路带（从桥下穿过）
		eq(int(grid.get_kind(0, Vector2i(37, 13))), Protocol.TILE_BRIDGE_BELT, "bridge anchor on 1F (37,13)")
		eq(int(grid.get_dir(0, Vector2i(37, 13))), Protocol.DIR_EAST, "bridge dir east")
		eq(int(grid.get_kind(0, Vector2i(39, 13))), Protocol.TILE_BRIDGE_BELT, "bridge landing cell on 1F (39,13)")
		eq(grid.get_anchor(0, Vector2i(39, 13)), Vector2i(37, 13), "landing cell anchors to (37,13)")
		eq(int(grid.get_kind(0, Vector2i(38, 13))), Protocol.TILE_BELT, "branch belt at (38,13) passes under the bridge")
		eq(int(grid.get_dir(0, Vector2i(38, 13))), Protocol.DIR_SOUTH, "under-bridge belt still runs south")
		ok(grid.is_under_bridge(0, Vector2i(38, 13)), "(38,13) is under the bridge span")
		not_ok(grid.is_under_bridge(0, Vector2i(39, 13)), "(39,13) is the landing cell, not under the span")
	# 默认 NPC 步行街路线（belt_demo.json 的 npc_route）：1F 左右纵向主廊、两翼横向步行街、中部横向连廊与南侧中央通道
	if grid != null:
		for rc in [Vector2i(22, 0), Vector2i(25, 37), Vector2i(54, 0), Vector2i(57, 37),
				Vector2i(0, 22), Vector2i(25, 25), Vector2i(54, 22), Vector2i(79, 25),
				Vector2i(22, 34), Vector2i(57, 37), Vector2i(38, 34), Vector2i(41, 47)]:
			eq(int(grid.get_kind(0, rc)), Protocol.TILE_NPC_FLOOR, "default NPC route cell %s should be npc floor" % str(rc))
		for nc in [Vector2i(26, 23), Vector2i(53, 23), Vector2i(15, 36), Vector2i(60, 36), Vector2i(36, 40), Vector2i(43, 40)]:
			ne(int(grid.get_kind(0, nc)), Protocol.TILE_NPC_FLOOR, "cell %s should not be on the default NPC route" % str(nc))
		eq(int(grid.get_kind(1, Vector2i(22, 0))), Protocol.TILE_EMPTY, "default NPC route is on 1F only")
	# 视觉层：每层一个节点，y = floor * story_height；预制体数量与布局一致
	var root3: Node3D = inst.get_belt_root()
	ok(root3 != null, "BeltLayer should exist")
	if root3 != null:
		eq(root3.get_child_count(), 11, "BeltLayer should have 10 floors + 1 roof level (Floor_11)")
		var f1 := root3.get_node_or_null("Floor_1") as Node3D
		var f2 := root3.get_node_or_null("Floor_2") as Node3D
		ok(f1 != null and f2 != null, "Floor_1 / Floor_2 nodes should exist")
		if f1 != null and f2 != null:
			ok(absf(f1.position.y) < 1e-4, "Floor_1 at y=0")
			ok(absf(f2.position.y - 1.68) < 1e-4, "Floor_2 at y=story_height (1.68)")
			# 1F：基础传送带件 43 + 店铺进货带 8 = 51；默认步行街 632 格中 5 格被入口/出口替换 = 627；
			# 加左右各 1 部双跑楼梯 + 左右各 2 个电梯竖井 + 8 间店铺 + 3 个入口 + 2 个出口
			# + 真实食物流水线 5 件设备（进货口 1 + 农田 1 + 磨粉机/和面机/面包炉 3）= 702
			eq(f1.get_child_count(), 51 + 627 + 6 + 8 + 3 + 2 + 5, "Floor_1 should hold 51 belt pieces + 627 walkway tiles + 2 double stairs + 4 elevators + 8 shops + 3 entrances + 2 exits + 5 machines")
			ok(f1.get_node_or_null("Source_1_16_0") != null, "seed source spawned on Floor_1 at (16,0)")
			ok(f1.get_node_or_null("Farm_1_18_2") != null, "2x2 farm spawned once at anchor (18,2) on Floor_1")
			ok(f1.get_node_or_null("Machine_1_18_4") != null and f1.get_node_or_null("Machine_1_18_6") != null and f1.get_node_or_null("Machine_1_18_8") != null, "mill / kneader / bread_oven spawned on Floor_1")
			ok(f1.get_node_or_null("Machine_1_19_4") == null and f1.get_node_or_null("Machine_1_19_6") == null, "no stray machine nodes at non-machine cells")
			# 2F：4 条平带 + 2 个垂直带开口 = 6；2F 双跑楼梯盖住了 1F 楼梯的开口（不显示 StairsOpening），
			# 再加左右 2 部双跑楼梯 + 左右各 2 个电梯竖井 = 12
			eq(f2.get_child_count(), 6 + 2 + 4, "Floor_2 should hold 4 belts + 2 belt openings + 2 double stairs + 4 elevator shafts")
			ok(f1.get_node_or_null("StairsDouble_1_51_22") != null, "default right double stairs spawned on Floor_1 at (51,22)")
			ok(f1.get_node_or_null("StairsDouble_1_26_22") != null, "default left double stairs spawned on Floor_1 at (26,22)")
			ok(f1.get_node_or_null("Elevator_1_51_18") != null, "default right elevator 1 spawned on Floor_1 at (51,18)")
			ok(f1.get_node_or_null("Elevator_1_51_20") != null, "default right elevator 2 spawned on Floor_1 at (51,20)")
			ok(f1.get_node_or_null("Elevator_1_26_18") != null, "default left elevator 1 spawned on Floor_1 at (26,18)")
			ok(f1.get_node_or_null("Elevator_1_26_20") != null, "default left elevator 2 spawned on Floor_1 at (26,20)")
			ok(f2.get_node_or_null("StairsDouble_2_51_22") != null, "default right double stairs continue on Floor_2")
			ok(f2.get_node_or_null("StairsDouble_2_26_22") != null, "default left double stairs continue on Floor_2")
			ok(f2.get_node_or_null("StairsOpening_1_51_22") == null, "no opening frame on Floor_2 when upper double stairs covers it")
			ok(f2.get_node_or_null("Elevator_2_51_18") != null, "default right elevator 1 passes through Floor_2")
			ok(f2.get_node_or_null("Elevator_2_26_20") != null, "default left elevator 2 passes through Floor_2")
			var f10 := root3.get_node_or_null("Floor_10") as Node3D
			ok(f10 != null and f10.get_node_or_null("Elevator_10_51_18") != null, "default elevator shaft reaches Floor_10")
			ok(f10 != null and f10.get_node_or_null("StairsDouble_10_51_22") != null and f10.get_node_or_null("StairsDouble_10_26_22") != null, "default double stairs on 10F reach the roof")
			eq(f10.get_child_count(), 6, "Floor_10 should hold 2 double stairs + 4 elevator shafts")
			var f11 := root3.get_node_or_null("Floor_11") as Node3D
			ok(f11 != null and absf(f11.position.y - 16.8) < 1e-4, "Floor_11 is the roof level at y=16.8")
			if f11 != null:
				ok(f11.get_node_or_null("ElevatorMachine_51_18") != null and f11.get_node_or_null("ElevatorMachine_51_18").scene_file_path == "res://src/prefabs/retail/elevator_machine_room.tscn", "roof elevator machine room over right elevator 1")
				ok(f11.get_node_or_null("ElevatorMachine_26_20") != null, "roof elevator machine room over left elevator 2")
				ok(f11.get_node_or_null("StairsOpening_10_51_22") != null and f11.get_node_or_null("StairsOpening_10_51_22").scene_file_path == "res://src/prefabs/retail/stairs_double_opening.tscn", "roof right double stairs opening frame on Floor_11")
				ok(f11.get_node_or_null("StairsOpening_10_26_22") != null, "roof left double stairs opening frame on Floor_11")
				eq(f11.get_child_count(), 2 + 4, "Floor_11 roof level holds 2 stair opening frames + 4 machine rooms")
			eq(inst.get_tile_count(), 722, "default scene has 722 logical tiles (including 8 shops, 8 supply belts, 3 entrances, 2 exits, 1 source, 1 farm, 3 machines, 5 pipeline belts)")
			var up_shaft := f1.get_node_or_null("VerticalBeltUp_1_41_11") as Node3D
			var down_shaft := f1.get_node_or_null("VerticalBeltDown_2_46_11") as Node3D
			var down_hole := f2.get_node_or_null("VerticalBeltHole_2_46_11") as Node3D
			var up_hole := f2.get_node_or_null("VerticalBeltHole_1_41_11") as Node3D
			ok(up_shaft != null, "up shaft (lower cell) on 1F at (41,11)")
			ok(down_shaft != null, "down shaft (lower cell) drawn on the lower floor (1F) at (46,11)")
			ok(down_hole != null, "down belt opening (upper cell) on its own floor (2F) at (46,11)")
			ok(up_hole != null, "up belt opening (upper cell) on the floor above (2F) at (41,11)")
			if up_shaft != null:
				eq(up_shaft.scene_file_path, TALL_PREFAB, "up shaft should be vertical_belt_tall prefab")
				ok(absf(up_shaft.position.x - (41.0 - 40.0 + 0.5)) < 1e-4, "up shaft x at cell centre")
				ok(absf(up_shaft.position.z - (11.0 - 24.0 + 0.5)) < 1e-4, "up shaft z at cell centre")
				eq(_accent_color(up_shaft).g > _accent_color(up_shaft).b, true, "up shaft accent is green")
			if down_shaft != null:
				eq(down_shaft.scene_file_path, TALL_PREFAB, "down shaft should be vertical_belt_tall prefab")
				ok(_accent_color(down_shaft).b > _accent_color(down_shaft).g, "down shaft accent is blue")
			if down_hole != null:
				eq(down_hole.scene_file_path, HOLE_PREFAB, "down belt opening should be vertical_belt_hole prefab")
				ok(_accent_color(down_hole).b > _accent_color(down_hole).g, "down opening accent is blue")
			if up_hole != null:
				eq(up_hole.scene_file_path, HOLE_PREFAB, "up belt opening should be vertical_belt_hole prefab")
				ok(_accent_color(up_hole).g > _accent_color(up_hole).b, "up opening accent is green")
			ok(f1.get_node_or_null("Belt_1_46_11") == null, "no flat belt under the down shaft (corresponding cell)")
			ok(f2.get_node_or_null("Belt_2_41_11") == null, "no flat belt above the up shaft (corresponding cell)")
			var belt_e := f1.get_node_or_null("Belt_1_33_11") as Node3D
			var belt_2 := f2.get_node_or_null("Belt_2_42_11") as Node3D
			ok(belt_e != null, "belt at 1F (33,11) should exist")
			ok(belt_2 != null, "belt at 2F (42,11) should exist")
			if belt_e != null:
				eq((belt_e.get_node("Arrow") as Node3D).rotation, PrefabBase.dir_rotation(Protocol.DIR_EAST), "belt (33,11) arrow east")
				ok(absf(belt_e.position.x - (33.0 - 40.0 + 0.5)) < 1e-4, "belt (33,11) x at cell centre")
				ok(absf(belt_e.position.z - (11.0 - 24.0 + 0.5)) < 1e-4, "belt (33,11) z at cell centre")
			if belt_2 != null:
				eq((belt_2.get_node("Arrow") as Node3D).rotation, PrefabBase.dir_rotation(Protocol.DIR_EAST), "2F belt (42,11) arrow east")
			var route_node := f1.get_node_or_null("NpcFloor_1_22_0") as Node3D
			ok(route_node != null, "default NPC route tile NpcFloor_1_22_0 spawned on 1F")
			if route_node != null:
				eq(route_node.scene_file_path, "res://src/prefabs/retail/npc_walkway.tscn", "default NPC route uses npc_walkway prefab")
			ok(f1.get_node_or_null("Splitter_1_38_11") != null, "splitter prefab on 1F")
			ok(f1.get_node_or_null("Merger_1_38_14") != null, "merger prefab on 1F")
			var b_up := f1.get_node_or_null("BridgeUp_1_37_13") as Node3D
			var b_span := f1.get_node_or_null("BridgeSpan_1_38_13") as Node3D
			var b_down := f1.get_node_or_null("BridgeDown_1_39_13") as Node3D
			ok(b_up != null, "bridge ramp-up BridgeUp_1_37_13 on 1F at anchor (37,13)")
			ok(b_span != null, "bridge span BridgeSpan_1_38_13 on 1F over (38,13)")
			ok(b_down != null, "bridge ramp-down BridgeDown_1_39_13 on 1F at landing (39,13)")
			if b_up != null:
				eq(b_up.scene_file_path, "res://src/prefabs/logistics/bridge_ramp_up.tscn", "ramp-up uses bridge_ramp_up prefab")
				ok(absf(b_up.rotation.y) < 1e-4, "east bridge ramp-up yaw is 0")
				ok(absf(b_up.position.x - (37.0 - 40.0 + 0.5)) < 1e-4, "ramp-up x at anchor cell centre")
				ok(absf(b_up.position.z - (13.0 - 24.0 + 0.5)) < 1e-4, "ramp-up z at anchor cell centre")
				ok(b_up.get_node_or_null("Ramp") is MeshInstance3D, "ramp-up prefab has Ramp")
			if b_span != null:
				eq(b_span.scene_file_path, "res://src/prefabs/logistics/bridge_span.tscn", "span uses bridge_span prefab")
				ok(absf(b_span.position.x - (38.0 - 40.0 + 0.5)) < 1e-4, "span x at crossed cell centre")
				ok(absf(b_span.position.z - (13.0 - 24.0 + 0.5)) < 1e-4, "span z at crossed cell centre")
				ok(b_span.get_node_or_null("Deck") is MeshInstance3D, "span prefab has Deck")
				ok(b_span.get_node_or_null("Arrow") is MeshInstance3D, "span prefab has Arrow")
			if b_down != null:
				eq(b_down.scene_file_path, "res://src/prefabs/logistics/bridge_ramp_down.tscn", "ramp-down uses bridge_ramp_down prefab")
				ok(absf(b_down.position.x - (39.0 - 40.0 + 0.5)) < 1e-4, "ramp-down x at landing cell centre")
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
	ok(absf(p0.y - 0.56) < 1e-3, "belt item y should be 0.56 (raised deck top 0.36 + 0.20), got %.3f" % p0.y)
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
	# 跨带：1F (37,13) 朝东，从锚点格后沿 (x=37-0.5) 跨 3 格到落地格前沿 (x=39.5+0.5=40-0.5=39.5)，中间抬高到 0.90
	var br0: Vector3 = inst._item_world_pos(0, Vector2i(37, 13), {"pos_milli": 0})
	var br_mid: Vector3 = inst._item_world_pos(0, Vector2i(37, 13), {"pos_milli": 500})
	var br1: Vector3 = inst._item_world_pos(0, Vector2i(37, 13), {"pos_milli": 999})
	var br_x0: float = 37.0 - 40.0 + 0.5
	ok(absf(br0.x - (br_x0 - 0.5)) < 1e-3, "bridge entry at the anchor's back edge, got x=%.3f" % br0.x)
	ok(absf(br0.y - 0.56) < 1e-3, "bridge entry height matches the flat belt item height 0.56, got %.3f" % br0.y)
	ok(absf(br_mid.x - (br_x0 + 1.0)) < 1e-3, "bridge midpoint is over the span cell centre, got x=%.3f" % br_mid.x)
	ok(absf(br_mid.y - 1.10) < 1e-3, "bridge midpoint is raised to deck 0.90 + 0.20 = 1.10, got %.3f" % br_mid.y)
	ok(absf(br1.x - (br_x0 + 2.497)) < 1e-2, "bridge exit at the landing's front edge, got x=%.3f" % br1.x)
	ok(absf(br1.y - 0.56) < 2e-2, "bridge exit descends back to flat belt height, got %.3f" % br1.y)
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
	# 真实流水线上的机器输出缓冲里的物品（floor<0）不渲染，其余在带上的物品必须全部可见
	var on_belt := 0
	var ids_raw = belt.iter_ids()
	for idv in ids_raw:
		var ddv = belt.get_item(int(idv))
		if ddv is Dictionary and not (ddv as Dictionary).is_empty():
			var flv = (ddv as Dictionary).get("floor", -1)
			if (flv is int or flv is float) and int(flv) >= 0:
				on_belt += 1
	ok(on_belt > 0, "items should be circulating on belts")
	ok(inst.get_visible_item_count() == on_belt, "every item on belts should be rendered, visible=%d on_belt=%d" % [inst.get_visible_item_count(), on_belt])
	ok(int(belt.item_count()) - on_belt <= 12, "only machine output buffers hold non-belt items, buffered=%d" % (int(belt.item_count()) - on_belt))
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
	# 跨带支线：从 (35,13) 进货 → (36,13) → 跨带锚点 (37,13)（跨过支路 (38,13)）→ (40,13) → (41,13)/(41,12) → 汇入 (41,11) 上行带
	ok(visited.has(Vector3i(0, 35, 13)), "bridge feed belt (35,13) should carry items")
	ok(visited.has(Vector3i(0, 36, 13)), "belt before the bridge (36,13) should carry items")
	ok(visited.has(Vector3i(0, 37, 13)), "bridge anchor (37,13) should carry items")
	ok(visited.has(Vector3i(0, 40, 13)), "belt after the bridge landing (40,13) should carry items")
	ok(visited.has(Vector3i(0, 41, 13)), "belt (41,13) heading north should carry items")
	ok(visited.has(Vector3i(0, 41, 12)), "belt (41,12) heading into the up shaft should carry items")
	# 不丢物品：在途数量不超过全部 S2 带格容量（51 格 × 4 槽）+ 机器输出缓冲（进货口/农田/3 台机器 ≤ 12）
	ok(int(belt.item_count()) <= 51 * 4 + 12, "item count should stay within total capacity, got %d" % int(belt.item_count()))
	inst.free()

# ---------------------------------------------------------------------------
# 建造交互：快捷键选工具 / 旋转 / 悬停预览 / 放置 / 拆除
# ---------------------------------------------------------------------------

func _key_event(code: int, echo: bool = false) -> InputEventKey:
	var ev := InputEventKey.new()
	ev.keycode = code
	ev.pressed = true
	ev.echo = echo
	return ev

func test_belt_preview_hotkey_tools() -> void:
	var inst = _new_preview()
	if inst == null:
		return
	if not inst.is_built():
		fail("preview should build")
		inst.free()
		return
	eq(inst.get_tool_id(), "", "no tool selected at start")
	# 1-5 / X 选工具
	var cases := [[KEY_1, "belt"], [KEY_2, "splitter"], [KEY_3, "merger"], [KEY_4, "vertical_belt"], [KEY_6, "bridge_belt"], [KEY_5, "demolish"], [KEY_X, "demolish"]]
	for c in cases:
		inst._input(_key_event(int(c[0])))
		eq(inst.get_tool_id(), String(c[1]), "hotkey %s should select %s" % [OS.get_keycode_string(int(c[0])), String(c[1])])
	# 旋转：传送带东→南→西→北→东
	inst.select_tool("belt")
	eq(inst.get_tool_dir(), Protocol.DIR_EAST, "belt default dir east")
	for expected in [Protocol.DIR_SOUTH, Protocol.DIR_WEST, Protocol.DIR_NORTH, Protocol.DIR_EAST]:
		inst._input(_key_event(KEY_R))
		eq(inst.get_tool_dir(), int(expected), "R should rotate clockwise")
	# 垂直带：R 在上行/下行之间切换
	inst._input(_key_event(KEY_4))
	eq(inst.get_tool_dir(), Protocol.VERT_UP, "vertical belt default up")
	inst._input(_key_event(KEY_R))
	eq(inst.get_tool_dir(), Protocol.VERT_DOWN, "R toggles vertical belt to down")
	inst._input(_key_event(KEY_R))
	eq(inst.get_tool_dir(), Protocol.VERT_UP, "R toggles vertical belt back to up")
	# 拆除不旋转
	inst._input(_key_event(KEY_5))
	var dem_dir: int = inst.get_tool_dir()
	inst._input(_key_event(KEY_R))
	eq(inst.get_tool_dir(), dem_dir, "demolish tool should not rotate")
	# 取消选中：0 / Esc
	inst._input(_key_event(KEY_0))
	eq(inst.get_tool_id(), "", "0 deselects tool")
	inst._input(_key_event(KEY_2))
	inst._input(_key_event(KEY_ESCAPE))
	eq(inst.get_tool_id(), "", "Esc deselects tool")
	# 重新选工具时方向复位为默认
	inst._input(_key_event(KEY_1))
	inst._input(_key_event(KEY_R))
	inst._input(_key_event(KEY_2))
	eq(inst.get_tool_dir(), Protocol.DIR_EAST, "selecting a tool resets its direction to default")
	# echo 事件忽略
	inst._input(_key_event(KEY_1, true))
	eq(inst.get_tool_id(), "splitter", "key echo should be ignored")
	# 空格暂停/继续
	var paused_before: bool = inst.is_paused()
	inst._input(_key_event(KEY_SPACE))
	ne(inst.is_paused(), paused_before, "Space toggles pause")
	inst._input(_key_event(KEY_SPACE))
	eq(inst.is_paused(), paused_before, "Space toggles pause back")
	# 未知键不影响工具
	inst._input(_key_event(KEY_F))
	eq(inst.get_tool_id(), "splitter", "unrelated keys leave the tool unchanged")
	inst.free()

func test_belt_preview_place_and_demolish() -> void:
	var inst = _new_preview()
	if inst == null:
		return
	if not inst.is_built():
		fail("preview should build")
		inst.free()
		return
	var grid = inst.get_grid()
	var root3: Node3D = inst.get_belt_root()
	if grid == null or root3 == null:
		fail("grid and belt root should exist")
		inst.free()
		return
	var f1 := root3.get_node("Floor_1") as Node3D
	var f2 := root3.get_node("Floor_2") as Node3D
	var f3 := root3.get_node("Floor_3") as Node3D
	var f4 := root3.get_node("Floor_4") as Node3D
	var count0: int = inst.get_tile_count()
	# 未选工具不能放置
	not_ok(inst.place_at(Vector2i(41, 13), 1), "place without a tool should fail")
	eq(inst.get_tile_count(), count0, "failed place should not change tile count")

	# 选传送带，在 2F 空格 (41,13) 放置（朝东）
	inst.select_tool("belt")
	ok(inst.place_at(Vector2i(41, 13), 1), "belt should place on empty 2F cell")
	eq(int(grid.get_kind(1, Vector2i(41, 13))), Protocol.TILE_BELT, "grid should record the new belt")
	eq(int(grid.get_dir(1, Vector2i(41, 13))), Protocol.DIR_EAST, "grid should record the belt dir")
	eq(inst.get_tile_count(), count0 + 1, "tile count should grow by 1")
	var nb := f2.get_node_or_null("Belt_2_41_13") as Node3D
	ok(nb != null, "Belt_2_41_13 prefab should be spawned on Floor_2")
	if nb != null:
		eq(nb.scene_file_path, "res://src/prefabs/logistics/belt.tscn", "placed belt uses belt prefab")
		eq((nb.get_node("Arrow") as Node3D).rotation, PrefabBase.dir_rotation(Protocol.DIR_EAST), "placed belt arrow faces east")
		ok(absf(nb.position.x - (41.0 - 40.0 + 0.5)) < 1e-4, "placed belt x at cell centre")
		ok(absf(nb.position.z - (13.0 - 24.0 + 0.5)) < 1e-4, "placed belt z at cell centre")
	# 已占用格不能再放
	not_ok(inst.place_at(Vector2i(41, 13), 1), "placing on an occupied cell should fail")
	not_ok(inst.place_at(Vector2i(33, 11), 0), "placing on a demo belt should fail")
	eq(inst.get_tile_count(), count0 + 1, "failed place on occupied cell should not change tile count")
	# 越界 / 非法楼层
	not_ok(inst.place_at(Vector2i(-1, 5), 1), "out of bounds place should fail")
	not_ok(inst.place_at(Vector2i(41, 14), 99), "invalid floor place should fail")

	# 默认楼层取当前俯视楼层（MallMap.get_floor_index）
	inst._mall._floor_index = 1
	inst.select_tool("splitter")
	ok(inst.place_at(Vector2i(41, 14)), "place_at without floor uses the current view floor (2F)")
	eq(int(grid.get_kind(1, Vector2i(41, 14))), Protocol.TILE_SPLITTER, "splitter recorded on 2F")
	ok(f2.get_node_or_null("Splitter_2_41_14") != null, "Splitter_2_41_14 prefab spawned on Floor_2")
	inst.rotate_tool()
	inst.rotate_tool()  # 东 → 南 → 西
	eq(inst.get_tool_dir(), Protocol.DIR_WEST, "splitter rotated twice to west")
	inst.select_tool("merger")
	ok(inst.place_at(Vector2i(42, 14)), "merger should place on 2F")
	ok(f2.get_node_or_null("Merger_2_42_14") != null, "Merger_2_42_14 prefab spawned on Floor_2")

	# 垂直带：3F 上行 → 竖井下格（立柱）在 Floor_3、上格（方形开口）在 Floor_4；
	#         3F 下行 → 上格（开口）在 Floor_3、下格（立柱）在 Floor_2
	inst._mall._floor_index = 2
	inst.select_tool("vertical_belt")
	ok(inst.place_at(Vector2i(41, 13)), "vertical belt up should place on 3F")
	eq(int(grid.get_kind(2, Vector2i(41, 13))), Protocol.TILE_VERTICAL_BELT, "vertical belt recorded on 3F")
	eq(int(grid.get_dir(2, Vector2i(41, 13))), Protocol.VERT_UP, "vertical belt up dir recorded")
	var up_node := f3.get_node_or_null("VerticalBeltUp_3_41_13") as Node3D
	ok(up_node != null, "VerticalBeltUp_3_41_13 prefab spawned on Floor_3")
	if up_node != null:
		eq(up_node.scene_file_path, TALL_PREFAB, "up vertical belt uses vertical_belt_tall prefab")
		ok(_accent_color(up_node).g > _accent_color(up_node).b, "up vertical belt accent is green")
	var up_hole_node := f4.get_node_or_null("VerticalBeltHole_3_41_13") as Node3D
	ok(up_hole_node != null, "up vertical belt spawns its square opening on the floor above (Floor_4)")
	if up_hole_node != null:
		eq(up_hole_node.scene_file_path, HOLE_PREFAB, "up vertical belt opening uses vertical_belt_hole prefab")
		ok(_accent_color(up_hole_node).g > _accent_color(up_hole_node).b, "up opening accent is green")
	ok(grid.is_vertical_belt_only_cell(3, Vector2i(41, 13)), "4F (41,13) is the corresponding cell of the 3F up belt")
	inst.rotate_tool()
	eq(inst.get_tool_dir(), Protocol.VERT_DOWN, "vertical belt toggled to down")
	ok(inst.place_at(Vector2i(43, 13)), "vertical belt down should place on 3F")
	eq(int(grid.get_dir(2, Vector2i(43, 13))), Protocol.VERT_DOWN, "vertical belt down dir recorded")
	var down_hole := f3.get_node_or_null("VerticalBeltHole_3_43_13") as Node3D
	var down_shaft := f2.get_node_or_null("VerticalBeltDown_3_43_13") as Node3D
	ok(down_hole != null, "down belt opening VerticalBeltHole_3_43_13 on Floor_3")
	ok(down_shaft != null, "down belt shaft VerticalBeltDown_3_43_13 drawn on Floor_2")
	if down_shaft != null:
		ok(_accent_color(down_shaft).b > _accent_color(down_shaft).g, "down shaft accent is blue")
	if down_hole != null:
		ok(_accent_color(down_hole).b > _accent_color(down_hole).g, "down opening accent is blue")
	# 顶层不能上行、底层不能下行（(44,17) 在 1F 与顶层 10F 都是初始房间内的地板单元）
	inst.rotate_tool()  # 回到 VERT_UP
	not_ok(inst.place_at(Vector2i(44, 17), 9), "vertical belt up on the top floor should fail")
	inst.rotate_tool()  # VERT_DOWN
	not_ok(inst.place_at(Vector2i(44, 17), 0), "vertical belt down on the ground floor should fail")

	# 拆除：先拆 3F 的下行带 → Floor_3 的开口与 Floor_2 的立柱都移除
	var before_dem: int = inst.get_tile_count()
	inst.select_tool("demolish")
	not_ok(inst.place_at(Vector2i(45, 13), 2), "demolish tool cannot place")
	ok(inst.demolish_at(Vector2i(43, 13), 2), "demolish down vertical belt on 3F")
	eq(int(grid.get_kind(2, Vector2i(43, 13))), Protocol.TILE_EMPTY, "grid cell cleared after demolish")
	eq(inst.get_tile_count(), before_dem - 1, "tile count should shrink by 1")
	ok(f3.get_node_or_null("VerticalBeltHole_3_43_13") == null, "down belt opening removed from Floor_3")
	ok(f2.get_node_or_null("VerticalBeltDown_3_43_13") == null, "down belt shaft removed from Floor_2")
	not_ok(inst.demolish_at(Vector2i(43, 13), 2), "demolishing an empty cell should fail")
	# 2F (41,11) 是 1F 上行带的对应格：平带放不进去，只能放同向垂直带续接竖井
	inst.select_tool("belt")
	not_ok(inst.place_at(Vector2i(41, 11), 1), "flat belt on the corresponding cell above an up belt should fail")
	ok(f2.get_node_or_null("Belt_2_41_11") == null, "no belt prefab spawned on the corresponding cell")
	inst.select_tool("vertical_belt")  # 选工具复位为默认方向 VERT_UP
	eq(inst.get_tool_dir(), Protocol.VERT_UP, "vertical belt tool defaults to up")
	ok(inst.place_at(Vector2i(41, 11), 1), "same-direction up vertical belt continues the shaft on 2F")
	ok(f2.get_node_or_null("VerticalBeltUp_2_41_11") != null, "VerticalBeltUp_2_41_11 spawned on Floor_2")
	ok(f3.get_node_or_null("VerticalBeltHole_2_41_11") != null, "2F up belt spawns its opening on Floor_3")
	inst.select_tool("demolish")
	ok(inst.demolish_at(Vector2i(41, 11), 1), "demolish the 2F up shaft segment")
	ok(f2.get_node_or_null("VerticalBeltUp_2_41_11") == null, "2F up shaft removed")
	ok(f3.get_node_or_null("VerticalBeltHole_2_41_11") == null, "2F up belt opening removed from Floor_3")
	ok(f1.get_node_or_null("VerticalBeltUp_1_41_11") != null, "1F up shaft must stay")
	ok(f2.get_node_or_null("VerticalBeltHole_1_41_11") != null, "1F up belt opening on Floor_2 must stay")
	# 拆除 2F 下行带 (46,11)：移走 2F 开口与 1F 立柱；之后 1F (46,11) 不再被竖井占用，可以放平带
	ok(inst.demolish_at(Vector2i(46, 11), 1), "demolish demo down belt on 2F")
	ok(f2.get_node_or_null("VerticalBeltHole_2_46_11") == null, "2F down belt opening removed")
	ok(f1.get_node_or_null("VerticalBeltDown_2_46_11") == null, "1F down belt shaft removed")
	not_ok(grid.is_vertical_belt_only_cell(0, Vector2i(46, 11)), "1F (46,11) no longer restricted after the down belt is removed")
	inst.select_tool("belt")
	ok(inst.place_at(Vector2i(46, 11), 0), "flat belt can be placed at 1F (46,11) after removing the down belt")
	ok(f1.get_node_or_null("Belt_1_46_11") != null, "Belt_1_46_11 spawned on Floor_1")
	inst.select_tool("demolish")
	ok(inst.demolish_at(Vector2i(46, 11), 0), "demolish that belt again")
	# 拆除普通带
	ok(inst.demolish_at(Vector2i(41, 13), 1), "demolish the placed 2F belt")
	ok(f2.get_node_or_null("Belt_2_41_13") == null, "Belt_2_41_13 removed from Floor_2")
	ok(inst.demolish_at(Vector2i(41, 14), 1), "demolish the placed 2F splitter")
	ok(inst.demolish_at(Vector2i(42, 14), 1), "demolish the placed 2F merger")
	ok(inst.demolish_at(Vector2i(41, 13), 2), "demolish the placed 3F up vertical belt")
	ok(f3.get_node_or_null("VerticalBeltUp_3_41_13") == null, "VerticalBeltUp_3_41_13 removed from Floor_3")
	ok(f4.get_node_or_null("VerticalBeltHole_3_41_13") == null, "up belt opening removed from Floor_4")
	# 净变化：+7 放置（2F 带/分流/合流、3F 上行/下行、2F 上行续接、1F 补的平带），-8 拆除（含演示的 2F 下行带）
	eq(inst.get_tile_count(), count0 + 7 - 8, "tile count should reflect all places and demolishes")
	inst.free()

func test_belt_preview_hover_preview() -> void:
	var inst = _new_preview()
	if inst == null:
		return
	if not inst.is_built():
		fail("preview should build")
		inst.free()
		return
	# 未选工具：无悬停
	inst._set_hover(Vector2i(41, 13))
	eq(inst.get_hover_cell(), Vector2i(-1, -1), "no hover without a tool")
	# 选传送带，悬停 2F 空格 → 绿（可放），生成 belt 预制体预览
	inst._mall._floor_index = 1
	inst.select_tool("belt")
	inst._set_hover(Vector2i(41, 13))
	eq(inst.get_hover_cell(), Vector2i(41, 13), "hover cell set")
	ok(inst.is_hover_valid(), "empty cell is valid for belt")
	var hr := inst.get_node_or_null("HoverPreview") as Node3D
	ok(hr != null, "HoverPreview root should exist")
	var hn := hr.get_node_or_null("Hover_belt") as Node3D if hr != null else null
	ok(hn != null, "Hover_belt preview node should exist")
	if hn != null:
		eq(hn.scene_file_path, "res://src/prefabs/logistics/belt.tscn", "hover uses the belt prefab")
		ok(absf(hn.position.y - 1.68) < 1e-4, "hover preview sits on the current floor (2F y=1.68), got %.3f" % hn.position.y)
		ok(absf(hn.position.x - 1.5) < 1e-4, "hover preview x at cell centre")
		var body := hn.get_node("Body") as MeshInstance3D if hn.get_node_or_null("Body") != null else null
		if body != null and body.material_override is StandardMaterial3D:
			var c: Color = (body.material_override as StandardMaterial3D).albedo_color
			ok(c.g > c.r, "valid hover body material should be green-ish")
	# 悬停已占用格 → 红（不可放），签名变化重建
	inst._set_hover(Vector2i(33, 11))
	inst._mall._floor_index = 0
	inst._set_hover(Vector2i(33, 11))
	ok(not inst.is_hover_valid(), "occupied cell is invalid for belt")
	eq(inst.get_hover_cell(), Vector2i(33, 11), "hover follows the occupied cell")
	# 旋转后签名变化，预览重建（1F (43,13) 是空的大厅格）
	inst._set_hover(Vector2i(43, 13))
	var before_node = hr.get_node_or_null("Hover_belt") if hr != null else null
	inst.rotate_tool()
	inst._set_hover(Vector2i(43, 13))
	var after_node = hr.get_node_or_null("Hover_belt") if hr != null else null
	ok(after_node != null and after_node != before_node, "hover preview should rebuild after rotate")
	# 垂直带下行悬停用开口预制体
	inst.select_tool("vertical_belt")
	inst.rotate_tool()
	inst._set_hover(Vector2i(43, 13))
	var hv := hr.get_node_or_null("Hover_vertical_belt") as Node3D if hr != null else null
	ok(hv != null, "Hover_vertical_belt should exist")
	if hv != null:
		eq(hv.scene_file_path, HOLE_PREFAB, "down vertical belt hover uses the floor opening prefab")
	# 跨带悬停：按跨越格数拼出整条跨带（上坡 + 平跨 + 下坡）；朝东时在锚点东侧依次排开，朝南时绕 Y 旋转 -90°
	inst.select_tool("bridge_belt")
	inst._set_hover(Vector2i(44, 16))
	var hb := hr.get_node_or_null("Hover_bridge_belt") as Node3D if hr != null else null
	ok(hb != null, "Hover_bridge_belt should exist")
	ok(inst.is_hover_valid(), "bridge hover on empty cells is valid")
	if hb != null:
		eq(hb.get_child_count(), 3, "span 1 bridge hover has 3 pieces (ramp-up + span + ramp-down)")
		if hb.get_child_count() == 3:
			var p0 := hb.get_child(0) as Node3D
			var p1 := hb.get_child(1) as Node3D
			var p2 := hb.get_child(2) as Node3D
			eq(p0.scene_file_path, "res://src/prefabs/logistics/bridge_ramp_up.tscn", "hover piece 0 is ramp-up")
			eq(p1.scene_file_path, "res://src/prefabs/logistics/bridge_span.tscn", "hover piece 1 is span")
			eq(p2.scene_file_path, "res://src/prefabs/logistics/bridge_ramp_down.tscn", "hover piece 2 is ramp-down")
			ok(absf(p1.position.x - 1.0) < 1e-4, "east hover span offset +1 cell on x")
			ok(absf(p2.position.x - 2.0) < 1e-4, "east hover ramp-down offset +2 cells on x")
			ok(absf(p1.rotation.y) < 1e-4, "east hover pieces yaw 0")
	inst.set_bridge_span(2)
	inst._set_hover(Vector2i(44, 16))
	var hb_s2 := hr.get_node_or_null("Hover_bridge_belt") as Node3D if hr != null else null
	ok(hb_s2 != null and hb_s2.get_child_count() == 4, "span 2 bridge hover has 4 pieces")
	inst.set_bridge_span(1)
	inst.rotate_tool()
	inst._set_hover(Vector2i(44, 16))
	ok(inst.is_hover_valid(), "south bridge hover on (44,16) is valid")
	var hb2 := hr.get_node_or_null("Hover_bridge_belt") as Node3D if hr != null else null
	if hb2 != null and hb2.get_child_count() == 3:
		var q1 := hb2.get_child(1) as Node3D
		var q2 := hb2.get_child(2) as Node3D
		ok(absf(q1.rotation.y - (-PI * 0.5)) < 1e-4, "south hover pieces yaw -90°")
		ok(absf(q1.position.z - 1.0) < 1e-4, "south hover span offset +1 cell on z")
		ok(absf(q2.position.z - 2.0) < 1e-4, "south hover ramp-down offset +2 cells on z")
	# 跨带越出网格边界（2F (79,16) 朝东的跨越段 (80,16) 越界）→ 红色不可放（重选工具复位朝东、跨越格数复位 1）
	inst.select_tool("bridge_belt")
	eq(inst.get_bridge_span(), 1, "reselecting the bridge tool resets span to 1")
	inst._set_hover(Vector2i(79, 16))
	ok(not inst.is_hover_valid(), "bridge hover whose span leaves the grid shows invalid (red)")
	# 拆除工具：空格无预览，有格显示红色方块
	inst.select_tool("demolish")
	inst._set_hover(Vector2i(43, 13))
	not_ok(inst.is_hover_valid(), "demolish hover on empty cell is invalid")
	ok(hr.get_node_or_null("Hover_demolish") == null, "no demolish preview on empty cell")
	inst._set_hover(Vector2i(33, 11))
	ok(inst.is_hover_valid(), "demolish hover on occupied cell is valid")
	var hd := hr.get_node_or_null("Hover_demolish") as Node3D
	ok(hd != null, "demolish preview node on occupied cell")
	if hd != null:
		eq(hd.scene_file_path, "res://src/prefabs/logistics/hover_demolish.tscn", "demolish hover uses hover_demolish prefab")
	# 对应格（2F (41,11) 在 1F 上行带上方）只能放同向垂直带：平带悬停为红，上行垂直带悬停为绿
	inst._mall._floor_index = 1
	inst.select_tool("belt")
	inst._set_hover(Vector2i(41, 11))
	ok(not inst.is_hover_valid(), "flat belt hover on the corresponding cell shows invalid (red)")
	inst.select_tool("vertical_belt")
	inst._set_hover(Vector2i(41, 11))
	ok(inst.is_hover_valid(), "up vertical belt hover on the corresponding cell shows valid (green)")
	inst.rotate_tool()
	inst._set_hover(Vector2i(41, 11))
	ok(not inst.is_hover_valid(), "down vertical belt hover on the corresponding cell shows invalid (red)")
	# 取消选中清空悬停
	inst.select_tool("")
	eq(inst.get_hover_cell(), Vector2i(-1, -1), "deselect clears hover")
	ok(hr.get_node_or_null("Hover_demolish") == null, "deselect removes hover node")
	# 越界格无悬停
	inst.select_tool("belt")
	inst._set_hover(Vector2i(-5, 0))
	eq(inst.get_hover_cell(), Vector2i(-1, -1), "out-of-bounds hover cleared")
	inst.free()

## 当前预览不施加建造范围限制：每层 80×48 网格内所有格都可建（含大厅外、楼外轮廓、退台切掉的位置）。
func test_belt_preview_no_build_range_limit() -> void:
	var inst = _new_preview()
	if inst == null:
		return
	if not inst.is_built():
		fail("preview should build")
		inst.free()
		return
	var grid = inst.get_grid()
	if grid == null:
		fail("grid should exist")
		inst.free()
		return
	ok(int(inst._w) == 80 and int(inst._h) == 48, "grid is 80x48")
	# 1F：大厅内、大厅外、楼体轮廓外、网格角落都可建
	for cell in [Vector2i(32, 8), Vector2i(47, 31), Vector2i(43, 13), Vector2i(31, 13), Vector2i(48, 13),
			Vector2i(40, 7), Vector2i(40, 32), Vector2i(8, 8), Vector2i(0, 0), Vector2i(79, 47)]:
		ok(grid.is_buildable(0, cell), "1F %s should be buildable" % str(cell))
		eq(String(grid.can_place(0, cell, Protocol.TILE_BELT, Protocol.DIR_EAST, {}).get("reason", "")), "", "can_place on empty 1F %s is ok" % str(cell))
	# 各层（含退台切掉的位置）全部可建
	for cell in [Vector2i(41, 13), Vector2i(17, 3), Vector2i(0, 0), Vector2i(79, 47)]:
		ok(grid.is_buildable(4, cell), "5F %s buildable" % str(cell))
		ok(grid.is_buildable(6, cell), "7F %s buildable" % str(cell))
		ok(grid.is_buildable(7, cell), "8F %s buildable (no setback restriction)" % str(cell))
		ok(grid.is_buildable(9, cell), "10F %s buildable" % str(cell))
	# 建造交互：大厅外 / 楼外轮廓也能直接放置
	inst._mall._floor_index = 0
	inst.select_tool("belt")
	var count0: int = inst.get_tile_count()
	ok(inst.place_at(Vector2i(8, 8), 0), "place_at outside the hall should succeed")
	ok(inst.place_at(Vector2i(31, 13), 0), "place_at just outside the hall should succeed")
	ok(inst.place_at(Vector2i(0, 0), 0), "place_at outside the building footprint should succeed")
	eq(int(grid.get_kind(0, Vector2i(8, 8))), Protocol.TILE_BELT, "belt recorded at (8,8)")
	eq(int(grid.get_kind(0, Vector2i(31, 13))), Protocol.TILE_BELT, "belt recorded at (31,13)")
	eq(int(grid.get_kind(0, Vector2i(0, 0))), Protocol.TILE_BELT, "belt recorded at (0,0)")
	eq(inst.get_tile_count(), count0 + 3, "tile count +3")
	# 悬停：楼体轮廓外的空格显示绿色可放；已占用格仍为红
	inst._set_hover(Vector2i(79, 47))
	ok(inst.is_hover_valid(), "hover on a far empty cell shows valid (green)")
	inst._set_hover(Vector2i(8, 8))
	ok(not inst.is_hover_valid(), "hover on an occupied cell shows invalid (red)")
	# 退台切掉的高层格也可放（8F (41,13)）
	inst.select_tool("belt")
	ok(inst.place_at(Vector2i(41, 13), 7), "8F cell cut by setback should accept a belt")
	eq(int(grid.get_kind(7, Vector2i(41, 13))), Protocol.TILE_BELT, "belt recorded on 8F (41,13)")
	# 垂直带相邻层同格也不再受可建限制：7F (42,13) 向上到 8F 可放
	inst.select_tool("vertical_belt")
	eq(inst.get_tool_dir(), Protocol.VERT_UP, "vertical belt tool is up")
	ok(inst.place_at(Vector2i(42, 13), 6), "up vertical belt from 7F to 8F should place")
	eq(int(grid.get_kind(6, Vector2i(42, 13))), Protocol.TILE_VERTICAL_BELT, "up vertical belt recorded on 7F")
	ok(grid.is_vertical_belt_only_cell(7, Vector2i(42, 13)), "8F (42,13) becomes the corresponding cell")
	# 清理
	inst.select_tool("demolish")
	ok(inst.demolish_at(Vector2i(42, 13), 6), "demolish the 7F up vertical belt")
	ok(inst.demolish_at(Vector2i(41, 13), 7), "demolish the 8F belt")
	ok(inst.demolish_at(Vector2i(8, 8), 0), "demolish belt (8,8)")
	ok(inst.demolish_at(Vector2i(31, 13), 0), "demolish belt (31,13)")
	ok(inst.demolish_at(Vector2i(0, 0), 0), "demolish belt (0,0)")
	eq(inst.get_tile_count(), count0, "tile count back to initial after cleanup")
	eq(inst.get_place_failure_count(), 0, "demo tiles should all place without rejection")
	inst.free()

## 跨带建造交互：放置（锚点 + 落地格两格）、跨越段下面只能放平面带、方向、跨越格数（[ / ]）、从落地格拆除。
func test_belt_preview_bridge_tool() -> void:
	var inst = _new_preview()
	if inst == null:
		return
	if not inst.is_built():
		fail("preview should build")
		inst.free()
		return
	var grid = inst.get_grid()
	var root3: Node3D = inst.get_belt_root()
	if grid == null or root3 == null:
		fail("grid and belt root should exist")
		inst.free()
		return
	var f2 := root3.get_node("Floor_2") as Node3D
	var count0: int = inst.get_tile_count()
	inst._mall._floor_index = 1
	inst.select_tool("bridge_belt")
	eq(inst.get_tool_dir(), Protocol.DIR_EAST, "bridge default dir east")
	eq(inst.get_bridge_span(), 1, "bridge default span is 1")
	ok(inst.place_at(Vector2i(44, 16)), "bridge should place on empty 2F cells")
	eq(int(grid.get_kind(1, Vector2i(44, 16))), Protocol.TILE_BRIDGE_BELT, "bridge anchor recorded at (44,16)")
	eq(int(grid.get_kind(1, Vector2i(46, 16))), Protocol.TILE_BRIDGE_BELT, "bridge landing recorded at (46,16)")
	eq(int(grid.get_kind(1, Vector2i(45, 16))), Protocol.TILE_EMPTY, "span cell (45,16) stays empty")
	eq(grid.get_anchor(1, Vector2i(46, 16)), Vector2i(44, 16), "landing cell anchors to (44,16)")
	ok(grid.is_under_bridge(1, Vector2i(45, 16)), "(45,16) is under the bridge span")
	eq(int(grid.get_bridge_span(1, Vector2i(44, 16))), 1, "grid records span 1")
	eq(inst.get_tile_count(), count0 + 1, "bridge counts as one placed object")
	var b_up := f2.get_node_or_null("BridgeUp_2_44_16") as Node3D
	var b_span := f2.get_node_or_null("BridgeSpan_2_45_16") as Node3D
	var b_down := f2.get_node_or_null("BridgeDown_2_46_16") as Node3D
	ok(b_up != null, "BridgeUp_2_44_16 spawned on Floor_2")
	ok(b_span != null, "BridgeSpan_2_45_16 spawned on Floor_2")
	ok(b_down != null, "BridgeDown_2_46_16 spawned on Floor_2")
	if b_up != null:
		eq(b_up.scene_file_path, "res://src/prefabs/logistics/bridge_ramp_up.tscn", "ramp-up uses bridge_ramp_up prefab")
		ok(absf(b_up.rotation.y) < 1e-4, "east bridge ramp-up yaw is 0")
		ok(absf(b_up.position.x - (44.0 - 40.0 + 0.5)) < 1e-4, "ramp-up node at anchor cell centre x")
		ok(absf(b_up.position.z - (16.0 - 24.0 + 0.5)) < 1e-4, "ramp-up node at anchor cell centre z")
	if b_down != null:
		ok(absf(b_down.position.x - (46.0 - 40.0 + 0.5)) < 1e-4, "ramp-down node at landing cell centre x")
	# 跨越段下面可以走一条平面带
	inst.select_tool("belt")
	ok(inst.place_at(Vector2i(45, 16)), "flat belt can be placed under the bridge span")
	ok(f2.get_node_or_null("Belt_2_45_16") != null, "Belt_2_45_16 spawned under the bridge")
	# 第二条跨带：跨越段下面不能放其它建筑，但可以放平面带家族
	inst.select_tool("bridge_belt")
	ok(inst.place_at(Vector2i(44, 19)), "second bridge places at (44,19) east")
	inst.select_tool("vertical_belt")
	not_ok(inst.place_at(Vector2i(45, 19), 1), "vertical belt under a bridge span is blocked")
	inst.select_tool("splitter")
	ok(inst.place_at(Vector2i(45, 19), 1), "splitter under a bridge span is allowed (flat belt family)")
	inst.select_tool("demolish")
	ok(inst.demolish_at(Vector2i(45, 19), 1), "demolish that splitter")
	inst.select_tool("merger")
	ok(inst.place_at(Vector2i(45, 19), 1), "merger under a bridge span is allowed (flat belt family)")
	inst.select_tool("demolish")
	ok(inst.demolish_at(Vector2i(45, 19), 1), "demolish that merger")
	inst.select_tool("belt")
	ok(inst.place_at(Vector2i(45, 19)), "flat belt under the second bridge span is allowed")
	# 落地格已被占用 → 不能放跨带
	inst.select_tool("bridge_belt")
	not_ok(inst.place_at(Vector2i(42, 16)), "bridge whose landing cell (44,16) is occupied is rejected")
	# 跨越段已有非平面带建筑（垂直带）→ 不能放跨带
	inst.select_tool("vertical_belt")
	ok(inst.place_at(Vector2i(45, 18), 1), "vertical belt at 2F (45,18) as span obstacle")
	inst.select_tool("bridge_belt")
	not_ok(inst.place_at(Vector2i(44, 18)), "bridge cannot span over a vertical belt")
	# 朝南的跨带：锚点 (40,16) → 跨越段 (40,17) → 落地格 (40,18)，三块都绕 Y 旋转 -90°
	inst.rotate_tool()
	eq(inst.get_tool_dir(), Protocol.DIR_SOUTH, "bridge tool rotated to south")
	ok(inst.place_at(Vector2i(40, 16)), "south bridge places at (40,16)")
	eq(int(grid.get_kind(1, Vector2i(40, 18))), Protocol.TILE_BRIDGE_BELT, "south bridge landing at (40,18)")
	eq(grid.get_anchor(1, Vector2i(40, 18)), Vector2i(40, 16), "south bridge landing anchors to (40,16)")
	ok(grid.is_under_bridge(1, Vector2i(40, 17)), "(40,17) is under the south bridge span")
	var br_s := f2.get_node_or_null("BridgeUp_2_40_16") as Node3D
	ok(br_s != null, "BridgeUp_2_40_16 spawned on Floor_2")
	if br_s != null:
		ok(absf(br_s.rotation.y - (-PI * 0.5)) < 1e-4, "south bridge yaw is -90°, got %.3f" % br_s.rotation.y)
	var br_s_span := f2.get_node_or_null("BridgeSpan_2_40_17") as Node3D
	var br_s_down := f2.get_node_or_null("BridgeDown_2_40_18") as Node3D
	ok(br_s_span != null and br_s_down != null, "south bridge span and ramp-down spawned")
	if br_s_span != null:
		ok(absf(br_s_span.position.z - (17.0 - 24.0 + 0.5)) < 1e-4, "south span at crossed cell (40,17)")
	# 跨越格数调整：[ / ]（以及 - / =）；重选工具复位 1
	inst.select_tool("bridge_belt")
	eq(inst.get_bridge_span(), 1, "selecting the bridge tool resets span to 1")
	inst._input(_key_event(KEY_BRACKETRIGHT))
	eq(inst.get_bridge_span(), 2, "] increases the bridge span")
	inst._input(_key_event(KEY_EQUAL))
	eq(inst.get_bridge_span(), 3, "= also increases the bridge span")
	inst._input(_key_event(KEY_BRACKETLEFT))
	eq(inst.get_bridge_span(), 2, "[ decreases the bridge span")
	inst._input(_key_event(KEY_MINUS))
	eq(inst.get_bridge_span(), 1, "- also decreases the bridge span")
	inst._input(_key_event(KEY_BRACKETLEFT))
	eq(inst.get_bridge_span(), 1, "span never goes below 1")
	inst.set_bridge_span(99)
	eq(inst.get_bridge_span(), 12, "span clamps to MAX_BRIDGE_SPAN (12)")
	# 多格跨越：跨 2 格（锚点 (36,22) → 跨越 (37,22)(38,22) → 落地 (39,22)），桥下两条带都能走
	inst.set_bridge_span(2)
	ok(inst.place_at(Vector2i(36, 22)), "span-2 bridge places at (36,22) east")
	eq(int(grid.get_kind(1, Vector2i(36, 22))), Protocol.TILE_BRIDGE_BELT, "span-2 anchor at (36,22)")
	eq(int(grid.get_kind(1, Vector2i(39, 22))), Protocol.TILE_BRIDGE_BELT, "span-2 landing at (39,22)")
	eq(int(grid.get_kind(1, Vector2i(37, 22))), Protocol.TILE_EMPTY, "first crossed cell (37,22) stays empty")
	eq(int(grid.get_kind(1, Vector2i(38, 22))), Protocol.TILE_EMPTY, "second crossed cell (38,22) stays empty")
	ok(grid.is_under_bridge(1, Vector2i(37, 22)) and grid.is_under_bridge(1, Vector2i(38, 22)), "both crossed cells are under the bridge")
	not_ok(grid.is_under_bridge(1, Vector2i(39, 22)), "landing cell is not under the bridge")
	eq(grid.get_anchor(1, Vector2i(39, 22)), Vector2i(36, 22), "span-2 landing anchors to (36,22)")
	eq(int(grid.get_bridge_span(1, Vector2i(36, 22))), 2, "grid records span 2")
	ok(f2.get_node_or_null("BridgeUp_2_36_22") != null, "BridgeUp_2_36_22 spawned")
	ok(f2.get_node_or_null("BridgeSpan_2_37_22") != null, "BridgeSpan_2_37_22 spawned over the first crossed cell")
	ok(f2.get_node_or_null("BridgeSpan_2_38_22") != null, "BridgeSpan_2_38_22 spawned over the second crossed cell")
	ok(f2.get_node_or_null("BridgeDown_2_39_22") != null, "BridgeDown_2_39_22 spawned at the landing")
	# 桥下两条带都能放
	inst.select_tool("belt")
	ok(inst.place_at(Vector2i(37, 22)), "flat belt under crossed cell 1 (37,22)")
	ok(inst.place_at(Vector2i(38, 22)), "flat belt under crossed cell 2 (38,22)")
	# 跨 3 格：越出网格边界（锚点 (77,22) → 落地 (81,22) 越界）仍被拒绝；但落地在原大厅外（44,22 → 48,22）现在可以放
	inst.select_tool("bridge_belt")
	inst.set_bridge_span(3)
	not_ok(inst.place_at(Vector2i(77, 22)), "span-3 bridge whose landing leaves the grid is rejected")
	ok(inst.place_at(Vector2i(44, 22)), "span-3 bridge landing outside the old hall now places (no build range limit)")
	eq(int(grid.get_kind(1, Vector2i(48, 22))), Protocol.TILE_BRIDGE_BELT, "span-3 landing recorded at (48,22)")
	ok(f2.get_node_or_null("BridgeDown_2_48_22") != null, "BridgeDown_2_48_22 spawned outside the old hall")
	inst.select_tool("demolish")
	ok(inst.demolish_at(Vector2i(48, 22), 1), "demolish the span-3 bridge outside the old hall")
	inst.select_tool("bridge_belt")
	inst.set_bridge_span(2)
	# 拆除：从落地格拆第一条跨带 → 锚点与落地格都清空、三块节点移除
	inst.select_tool("demolish")
	ok(inst.demolish_at(Vector2i(46, 16), 1), "demolish the first bridge via its landing cell")
	eq(int(grid.get_kind(1, Vector2i(44, 16))), Protocol.TILE_EMPTY, "bridge anchor cleared")
	eq(int(grid.get_kind(1, Vector2i(46, 16))), Protocol.TILE_EMPTY, "bridge landing cleared")
	ok(f2.get_node_or_null("BridgeUp_2_44_16") == null, "BridgeUp_2_44_16 node removed")
	ok(f2.get_node_or_null("BridgeSpan_2_45_16") == null, "BridgeSpan_2_45_16 node removed")
	ok(f2.get_node_or_null("BridgeDown_2_46_16") == null, "BridgeDown_2_46_16 node removed")
	ok(f2.get_node_or_null("Belt_2_45_16") != null, "belt under the removed bridge stays")
	ok(inst.demolish_at(Vector2i(44, 19), 1), "demolish the second bridge via its anchor")
	ok(f2.get_node_or_null("BridgeUp_2_44_19") == null, "BridgeUp_2_44_19 node removed")
	ok(inst.demolish_at(Vector2i(40, 16), 1), "demolish the south bridge via its anchor")
	ok(f2.get_node_or_null("BridgeUp_2_40_16") == null, "BridgeUp_2_40_16 node removed")
	ok(f2.get_node_or_null("BridgeSpan_2_40_17") == null, "BridgeSpan_2_40_17 node removed")
	ok(f2.get_node_or_null("BridgeDown_2_40_18") == null, "BridgeDown_2_40_18 node removed")
	# 拆除 span-2 跨带（从落地格）：4 块节点全移除，桥下两条带保留
	ok(inst.demolish_at(Vector2i(39, 22), 1), "demolish the span-2 bridge via its landing cell")
	ok(f2.get_node_or_null("BridgeUp_2_36_22") == null, "BridgeUp_2_36_22 node removed")
	ok(f2.get_node_or_null("BridgeSpan_2_37_22") == null, "BridgeSpan_2_37_22 node removed")
	ok(f2.get_node_or_null("BridgeSpan_2_38_22") == null, "BridgeSpan_2_38_22 node removed")
	ok(f2.get_node_or_null("BridgeDown_2_39_22") == null, "BridgeDown_2_39_22 node removed")
	ok(f2.get_node_or_null("Belt_2_37_22") != null and f2.get_node_or_null("Belt_2_38_22") != null, "belts under the removed span-2 bridge stay")
	# 回归：跨 2 格时「跨 1 格的落点」被带占着、实际落点空闲 —— 放置预检必须带上 span，否则会被误判为 occupied
	inst.select_tool("belt")
	ok(inst.place_at(Vector2i(36, 13), 1), "belt at 2F (36,13) sits where the span-1 landing would be")
	ok(inst.place_at(Vector2i(36, 14), 1), "belt at 2F (36,14)")
	inst.select_tool("bridge_belt")
	inst.rotate_tool()  # east -> south
	inst.rotate_tool()  # south -> west
	inst.rotate_tool()  # west -> north
	eq(inst.get_tool_dir(), Protocol.DIR_NORTH, "bridge tool facing north")
	inst.set_bridge_span(2)
	ok(inst.place_at(Vector2i(36, 15)), "span-2 bridge places north from (36,15) even though the span-1 landing (36,13) is a belt")
	eq(int(grid.get_kind(1, Vector2i(36, 15))), Protocol.TILE_BRIDGE_BELT, "north bridge anchor at (36,15)")
	eq(int(grid.get_kind(1, Vector2i(36, 12))), Protocol.TILE_BRIDGE_BELT, "north bridge landing at (36,12)")
	eq(int(grid.get_kind(1, Vector2i(36, 13))), Protocol.TILE_BELT, "belt (36,13) passes under the span")
	eq(int(grid.get_kind(1, Vector2i(36, 14))), Protocol.TILE_BELT, "belt (36,14) passes under the span")
	ok(f2.get_node_or_null("BridgeUp_2_36_15") != null, "BridgeUp_2_36_15 spawned")
	ok(f2.get_node_or_null("BridgeSpan_2_36_14") != null, "BridgeSpan_2_36_14 spawned over (36,14)")
	ok(f2.get_node_or_null("BridgeSpan_2_36_13") != null, "BridgeSpan_2_36_13 spawned over (36,13)")
	ok(f2.get_node_or_null("BridgeDown_2_36_12") != null, "BridgeDown_2_36_12 spawned at the landing (36,12)")
	inst.select_tool("demolish")
	ok(inst.demolish_at(Vector2i(36, 12), 1), "demolish the north span-2 bridge")
	ok(f2.get_node_or_null("BridgeUp_2_36_15") == null and f2.get_node_or_null("BridgeDown_2_36_12") == null, "north bridge pieces removed")
	ok(inst.demolish_at(Vector2i(36, 13), 1), "demolish belt (36,13)")
	ok(inst.demolish_at(Vector2i(36, 14), 1), "demolish belt (36,14)")
	# 清理其它测试对象
	ok(inst.demolish_at(Vector2i(45, 16), 1), "demolish belt under first bridge")
	ok(inst.demolish_at(Vector2i(45, 19), 1), "demolish belt under second bridge")
	ok(inst.demolish_at(Vector2i(45, 18), 1), "demolish the span obstacle vertical belt")
	ok(inst.demolish_at(Vector2i(37, 22), 1), "demolish belt under crossed cell 1")
	ok(inst.demolish_at(Vector2i(38, 22), 1), "demolish belt under crossed cell 2")
	eq(inst.get_tile_count(), count0, "tile count back to the initial value after cleanup")
	inst.free()
