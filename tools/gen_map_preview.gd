extends SceneTree
## 生成商场平面预览场景（设计稿）：src/scenes/mall_map_preview.tscn。
##
## 数据来自 res://src/data/mall_map.json：
##   - units：以 8×8 房间单元（res://src/prefabs/mall/room_unit.tscn，平地板 + 4 根承重柱）为粒度的楼体布局（'#' 为地板单元）；
##   - rooms：已购买的初始房间区域（仅 1F）——相邻地板单元组成的矩形 rect [ux, uy, uw, uh] + 门洞 doors；
##     墙体沿区域“最外圈承重柱”柱心连线拼出（mall_wall_1/2/4 + mall_door）；
##   - floor_tiers：楼层分段 [{floors, inset}]——每段楼层数 + 该段平面相对 base units 的外接矩形向内收进的单元圈数
##     （inset 0 = 完整平面；inset 1 = 四周各收 1 个单元 = 下一圈；inset 2 = 再收一圈……），形成退台/阶梯式楼体；
##   - story_height：层高（默认 1.68 = 柱/墙高 1.56 + 楼板厚 0.12）。
## 楼体从 1F 逐层往上堆：1F 有外围墙 + 承重柱 + 已购买房间墙体；2F 及以上只有外围墙 + 承重柱（平地板 + 4 柱/单元），
## 每层按其所在分段收进后的平面布置（下层被收进的部分露出露台：无柱地板 + 露台内圈墙 + 该层外围墙）。
## 预览相机为正交鸟瞰（斜俯视），可右键/中键平移、滚轮缩放；命令行 `-- --shot=<path>` 自动截图。
## 重新生成：
##   godot --headless --path . --script res://tools/gen_map_preview.gd
## 可选参数：`-- --out=res://some/path.tscn` 改输出路径。

const DATA_PATH := "res://src/data/mall_map.json"
const OUT_PATH := "res://src/scenes/mall_map_preview.tscn"
const PREVIEW_SCRIPT := "res://src/view/mall_map_preview.gd"
const PREFAB_ROOM_UNIT := "res://src/prefabs/mall/room_unit.tscn"
const PREFAB_ROOM_UNIT_BARE := "res://src/prefabs/mall/room_unit_bare.tscn"
const PREFAB_ROOF_UNIT := "res://src/prefabs/mall/roof_unit.tscn"
const PREFAB_TERRAIN_GROUND := "res://src/prefabs/terrain/terrain_ground.tscn"
const PREFAB_TERRAIN_PLAZA := "res://src/prefabs/terrain/terrain_plaza.tscn"
const PREFAB_TERRAIN_ROAD_H := "res://src/prefabs/terrain/terrain_road_h.tscn"
const PREFAB_TERRAIN_ROAD_V := "res://src/prefabs/terrain/terrain_road_v.tscn"
const PREFAB_TERRAIN_TREE := "res://src/prefabs/terrain/terrain_tree.tscn"
const PREFAB_TERRAIN_SIDEWALK := "res://src/prefabs/terrain/terrain_sidewalk.tscn"
const PREFAB_TERRAIN_CROSSWALK := "res://src/prefabs/terrain/terrain_crosswalk.tscn"
const PREFAB_MALL_GATE := "res://src/prefabs/mall/mall_gate.tscn"

## 室外场地尺寸（与 terrain_*.tscn 预制体一致）：草地基底、铺装广场、环路位置与地面高度。
const TERRAIN_GROUND_W := 150.0
const TERRAIN_GROUND_D := 110.0
const TERRAIN_GROUND_TOP := -0.30
const TERRAIN_PLAZA_TOP := -0.06
const TERRAIN_ROAD_OFFSET_X := 56.0
const TERRAIN_ROAD_OFFSET_Z := 40.0
const PREFAB_WALL := "res://src/prefabs/mall/mall_wall_%d.tscn"
const PREFAB_DOOR := "res://src/prefabs/mall/mall_door.tscn"

## 柱 / 墙高度（与预制体一致，用于相机取景）。
const COLUMN_HEIGHT := 1.56
## 楼板 / 屋顶板厚度（顶层楼顶放在柱/墙顶之上，底面与柱顶齐平）。
const ROOF_THICKNESS := 0.12
## 楼层俯视相机：透视投影（垂直视场角 FLOOR_CAM_FOV），近裁剪面切在本层柱/墙顶略下一点（上一层楼板底面之下），
## 把上面楼层裁掉；远裁剪面放得很远（near + FAR_EXTEND），让高层俯视时能透过透视看到下面楼层的外墙，有高度感。
const FLOOR_CAM_FOV := 50.0
const CLIP_EPS := 0.01
## 楼层俯视相机远裁剪面在 near 之外再延伸的距离：放得很远，保留下面楼层的外墙以体现建筑高度。
const FAR_EXTEND := 300.0
## 透视鸟瞰相机相对楼体的观察方向（从南偏东上方看）与垂直视场角。
const CAM_DIR := Vector3(0.45, 0.62, 1.0)
const OVERVIEW_FOV := 45.0
const CAM_NEAR := 0.1
const CAM_FAR := 500.0
const CAM_ASPECT := 1.6
const CAM_FIT_MARGIN := 1.06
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
	var bare_scene = load(PREFAB_ROOM_UNIT_BARE)
	if not (bare_scene is PackedScene):
		push_error("[gen_map_preview] 无柱地板单元预制体缺失: %s" % PREFAB_ROOM_UNIT_BARE)
		quit(1)
		return
	var roof_scene = load(PREFAB_ROOF_UNIT)
	if not (roof_scene is PackedScene):
		push_error("[gen_map_preview] 屋顶板预制体缺失: %s" % PREFAB_ROOF_UNIT)
		quit(1)
		return
	var terrain_scenes := {}
	for tdef in [["ground", PREFAB_TERRAIN_GROUND], ["plaza", PREFAB_TERRAIN_PLAZA], ["road_h", PREFAB_TERRAIN_ROAD_H], ["road_v", PREFAB_TERRAIN_ROAD_V], ["tree", PREFAB_TERRAIN_TREE], ["sidewalk", PREFAB_TERRAIN_SIDEWALK], ["crosswalk", PREFAB_TERRAIN_CROSSWALK], ["gate", PREFAB_MALL_GATE]]:
		var ts = load(String(tdef[1]))
		if not (ts is PackedScene):
			push_error("[gen_map_preview] 地形预制体缺失: %s" % String(tdef[1]))
			quit(1)
			return
		terrain_scenes[String(tdef[0])] = ts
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
	var root := _build(doc, room_scene, bare_scene, roof_scene, terrain_scenes, wall_scenes, door_scene)
	_save(root)
	quit(0)

func _build(doc: Dictionary, room_scene: PackedScene, bare_scene: PackedScene, roof_scene: PackedScene, terrain_scenes: Dictionary, wall_scenes: Dictionary, door_scene: PackedScene) -> Node3D:
	var room_size := int(doc.get("room_size", 8))
	var story_height := float(doc.get("story_height", 1.68))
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

	# 楼层分段（退台）：[{floors, inset}]；兼容旧的单段写法（顶层 floors / inset 0）。
	var tiers: Array = []
	var tiers_raw = doc.get("floor_tiers", [])
	if tiers_raw is Array and not tiers_raw.is_empty():
		for t in tiers_raw:
			if t is Dictionary:
				var td: Dictionary = t
				var cnt := int(td.get("floors", 1))
				if cnt > 0:
					tiers.append({"floors": cnt, "inset": maxi(0, int(td.get("inset", 0)))})
	if tiers.is_empty():
		tiers.append({"floors": maxi(1, int(doc.get("floors", 1))), "inset": 0})
	var floors_count := 0
	for t in tiers:
		floors_count += int(t["floors"])

	var root := Node3D.new()
	root.name = "MallMapPreview"
	if ResourceLoader.exists(PREVIEW_SCRIPT):
		root.set_script(load(PREVIEW_SCRIPT))
	root.set_meta("map_w", w)
	root.set_meta("map_h", h)
	root.set_meta("room_size", room_size)
	root.set_meta("floors", floors_count)
	root.set_meta("story_height", story_height)
	root.set_meta("source_data", DATA_PATH)

	# ---- 正交鸟瞰相机（朝向固定不旋转；自动取景把整栋楼放进画面） ----
	_add_overview_camera(root, w, h, floors_count, story_height)
	# ---- 楼层俯视相机：正俯视；运行时用 near/far 近裁剪面切出单层（见 mall_map_preview.gd） ----
	_add_floor_camera(root, w, h)

	# ---- 太阳 + 环境（白班） ----
	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.rotation_degrees = Vector3(-52.0, -38.0, 0.0)
	sun.light_color = DAY_SUN
	sun.light_energy = DAY_SUN_E
	sun.shadow_enabled = true
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	sun.directional_shadow_max_distance = 120.0 + float(floors_count) * story_height * 4.0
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

	# ---- 楼层：1F 在最下，逐层往上堆叠（层高 = 柱/墙高 + 楼板厚） ----
	var map := Node3D.new()
	map.name = "Map"
	root.add_child(map)
	var floors_root := Node3D.new()
	floors_root.name = "Floors"
	map.add_child(floors_root)

	# 大门（墙体变体，仅指定层）：数据给出 层号 + 所在边 + 世界坐标中心/宽度；外墙在该跨度内不再放普通墙片，改放大门预制体
	var gates: Array = []
	var gates_raw = doc.get("gates", [])
	if gates_raw is Array:
		for gt in gates_raw:
			if gt is Dictionary:
				var gd: Dictionary = gt
				var gc: Array = gd.get("center", [])
				if gc.size() == 2:
					var gside := String(gd.get("side", "south")).to_lower()
					gates.append({
						"id": String(gd.get("id", "gate%d" % gates.size())),
						"floor": int(gd.get("floor", 0)),
						"code": String(SIDE_CODE.get(gside, "S")),
						"x": float(gc[0]),
						"z": float(gc[1]),
						"width": float(gd.get("width", 8)),
					})

	# 每层平面（按分段展开）；用于判断某层某单元上方是否有楼层覆盖（无覆盖=露天，用无柱地板单元）
	var floor_rows_list: Array = []
	var floor_insets: Array = []
	for t in tiers:
		var ti_inset := int(t["inset"])
		var ti_rows := _inset_rows(rows, units_w, units_h, ti_inset)
		for k in int(t["floors"]):
			if floor_rows_list.size() >= floors_count:
				break
			floor_rows_list.append(ti_rows)
			floor_insets.append(ti_inset)

	var total_units := 0
	var total_bare := 0
	var total_outer := 0
	var total_terrace := 0
	var total_room_walls := 0
	var total_room_doors := 0
	var total_gates := 0
	var top_floor_node: Node3D = null
	for fi in floors_count:
		var tier_rows: Array = floor_rows_list[fi]
		var tier_inset := int(floor_insets[fi])
		var next_rows = floor_rows_list[fi + 1] if fi + 1 < floors_count else null
		var floor_node := Node3D.new()
		floor_node.name = "Floor_%d" % (fi + 1)
		floor_node.position = Vector3(0.0, float(fi) * story_height, 0.0)
		floor_node.set_meta("floor", fi)
		floor_node.set_meta("inset", tier_inset)
		floors_root.add_child(floor_node)
		top_floor_node = floor_node

		# 地板单元：上方有楼层覆盖 → 地板 + 4 根承重柱（room_unit）；露天（上方无覆盖）→ 无柱地板变体（room_unit_bare）
		var uc := _add_floor_units(floor_node, room_scene, bare_scene, tier_rows, next_rows, units_w, units_h, room_size, w, h)
		total_units += int(uc.get("total", 0))
		total_bare += int(uc.get("bare", 0))
		# 该层的大门（墙体变体）：占用的外圈跨度内跳过普通墙片
		var floor_gates: Array = []
		for gt in gates:
			if int(gt["floor"]) == fi:
				floor_gates.append(gt)
		# 外围墙：沿该层自己的平面轮廓外圈（每段暴露单元边 8 格 = 两块 4 格墙）
		total_outer += _add_outer_walls(floor_node, tier_rows, units_w, units_h, room_size, w, h, wall_scenes[4] as PackedScene, floor_gates)
		# 露台内圈墙：露天（无柱地板）单元与相邻被上层覆盖（有柱）单元之间的边界补墙，把露台围住、填上上层楼板下方的空档
		if next_rows != null:
			total_terrace += _add_terrace_walls(floor_node, tier_rows, next_rows, units_w, units_h, room_size, w, h, wall_scenes[4] as PackedScene)
		# 大门实例（挂在楼层节点下）
		if not floor_gates.is_empty():
			var gate_scene: PackedScene = terrain_scenes["gate"]
			for gt in floor_gates:
				var gd2: Dictionary = gt
				var gn := gate_scene.instantiate() as Node3D
				gn.name = "Gate_%s" % String(gd2["id"])
				var gcode := String(gd2["code"])
				var grot := 0.0
				if gcode == "N":
					grot = PI
				elif gcode == "E":
					grot = PI / 2.0
				elif gcode == "W":
					grot = -PI / 2.0
				gn.position = Vector3(float(gd2["x"]), 0.0, float(gd2["z"]))
				gn.rotation = Vector3(0.0, grot, 0.0)
				floor_node.add_child(gn)
				total_gates += 1
		# 已购买房间的墙体/门框：只在 1F；2F 及以上除外围墙外里面只有承重柱
		if fi == 0:
			var rc := _add_room_walls(floor_node, doc, rows, units_w, units_h, room_size, w, h, wall_scenes, door_scene)
			total_room_walls += int(rc.get("walls", 0))
			total_room_doors += int(rc.get("doors", 0))

	# ---- 顶楼楼顶：盖住顶层（最后一层）平面的一整块屋面板，底面落在顶层柱/墙顶（1.56）上、顶面 +0.12 ----
	# 挂在顶层 Floor_N 节点下（局部 y = COLUMN_HEIGHT + ROOF_THICKNESS）；楼层俯视顶层的 near 切面在 1.57，
	# 会把屋顶裁掉，不影响看顶层内部；鸟瞰时则是完整的楼顶。
	var roof_count := 0
	if top_floor_node != null:
		var top_rows: Array = floor_rows_list[floors_count - 1]
		var roof_root := Node3D.new()
		roof_root.name = "Roof"
		top_floor_node.add_child(roof_root)
		for uy in units_h:
			for ux in units_w:
				if not _unit_present(top_rows, units_w, units_h, ux, uy):
					continue
				var rf := roof_scene.instantiate() as Node3D
				rf.name = "Roof_%d_%d" % [ux, uy]
				rf.position = Vector3(
					float(ux * room_size) - float(w) / 2.0 + float(room_size) / 2.0,
					COLUMN_HEIGHT + ROOF_THICKNESS,
					float(uy * room_size) - float(h) / 2.0 + float(room_size) / 2.0)
				rf.set_meta("unit", Vector2i(ux, uy))
				roof_root.add_child(rf)
				roof_count += 1

	# ---- 室外环境 / 地形：草地基底 + 铺装广场 + 环路 + 行道树，衬托楼体 ----
	var tree_count := _add_terrain(root, terrain_scenes)

	var tier_desc := ""
	for t in tiers:
		tier_desc += ("%s" % ("x%d@inset%d" % [int(t["floors"]), int(t["inset"])]))
	print("[gen_map_preview] map %dx%d cells (%dx%d floor units) x %d floors [%s], story=%.2f: floor_units=%d (open_air_bare=%d) outer_walls=%d terrace_walls=%d room_walls=%d room_doors=%d roof_units=%d gates=%d trees=%d" % [w, h, units_w, units_h, floors_count, tier_desc, story_height, total_units, total_bare, total_outer, total_terrace, total_room_walls, total_room_doors, roof_count, total_gates, tree_count])
	return root

## 室外环境：草地基底、铺装广场、环路（南北横向 + 东西纵向）和行道树，全部实例化 terrain_*.tscn 预制体。
func _add_terrain(root: Node3D, scenes: Dictionary) -> int:
	var terrain := Node3D.new()
	terrain.name = "Terrain"
	root.add_child(terrain)
	var ground = (scenes["ground"] as PackedScene).instantiate() as Node3D
	ground.name = "Ground"
	terrain.add_child(ground)
	var plaza = (scenes["plaza"] as PackedScene).instantiate() as Node3D
	plaza.name = "Plaza"
	terrain.add_child(plaza)
	var roads := Node3D.new()
	roads.name = "Roads"
	terrain.add_child(roads)
	for rd in [
		["Road_N", "road_h", Vector3(0.0, 0.0, -TERRAIN_ROAD_OFFSET_Z)],
		["Road_S", "road_h", Vector3(0.0, 0.0, TERRAIN_ROAD_OFFSET_Z)],
		["Road_W", "road_v", Vector3(-TERRAIN_ROAD_OFFSET_X, 0.0, 0.0)],
		["Road_E", "road_v", Vector3(TERRAIN_ROAD_OFFSET_X, 0.0, 0.0)],
	]:
		var rnode := (scenes[String(rd[1])] as PackedScene).instantiate() as Node3D
		rnode.name = String(rd[0])
		rnode.position = rd[2]
		roads.add_child(rnode)
	# 大门人行道（8 格宽 ×12 深，从门口铺到路边）+ 马路上对应的斑马线：
	# 南侧主大门；东/西/北（东段/西段）四个副门同样各接一条人行道 + 斑马线。
	var walks := [
		["Sidewalk", Vector3(0.0, 0.0, 30.0), 0.0],
		["Sidewalk_East", Vector3(46.0, 0.0, 0.0), PI * 0.5],
		["Sidewalk_West", Vector3(-46.0, 0.0, 0.0), PI * 0.5],
		["Sidewalk_North", Vector3(16.0, 0.0, -30.0), 0.0],
		["Sidewalk_NorthWest", Vector3(-16.0, 0.0, -30.0), 0.0],
	]
	for wd in walks:
		var sidewalk := (scenes["sidewalk"] as PackedScene).instantiate() as Node3D
		sidewalk.name = String(wd[0])
		sidewalk.position = wd[1]
		sidewalk.rotation.y = float(wd[2])
		terrain.add_child(sidewalk)
	var crosswalks := [
		["Crosswalk", Vector3(0.0, 0.0, 40.0), 0.0],
		["Crosswalk_East", Vector3(56.0, 0.0, 0.0), PI * 0.5],
		["Crosswalk_West", Vector3(-56.0, 0.0, 0.0), PI * 0.5],
		["Crosswalk_North", Vector3(16.0, 0.0, -40.0), 0.0],
		["Crosswalk_NorthWest", Vector3(-16.0, 0.0, -40.0), 0.0],
	]
	for cd in crosswalks:
		var crosswalk := (scenes["crosswalk"] as PackedScene).instantiate() as Node3D
		crosswalk.name = String(cd[0])
		crosswalk.position = cd[1]
		crosswalk.rotation.y = float(cd[2])
		terrain.add_child(crosswalk)
	var trees_root := Node3D.new()
	trees_root.name = "Trees"
	terrain.add_child(trees_root)
	var tree_scene: PackedScene = scenes["tree"]
	var spots: Array = []
	# 广场四周行道树（站在广场顶面 -0.06）
	for tz in [-30.0, -18.0, -6.0, 6.0, 18.0, 30.0]:
		spots.append(Vector3(-46.0, TERRAIN_PLAZA_TOP, tz))
		spots.append(Vector3(46.0, TERRAIN_PLAZA_TOP, tz))
	for tx in [-30.0, -18.0, -6.0, 6.0, 18.0, 30.0]:
		spots.append(Vector3(tx, TERRAIN_PLAZA_TOP, -30.0))
		spots.append(Vector3(tx, TERRAIN_PLAZA_TOP, 30.0))
	# 环路外侧草地上的树（站在草地顶面 -0.30）
	for tx in [-66.0, -52.0, 52.0, 66.0]:
		spots.append(Vector3(tx, TERRAIN_GROUND_TOP, -50.0))
		spots.append(Vector3(tx, TERRAIN_GROUND_TOP, 50.0))
	for tz in [-30.0, -15.0, 0.0, 15.0, 30.0]:
		spots.append(Vector3(-68.0, TERRAIN_GROUND_TOP, tz))
		spots.append(Vector3(68.0, TERRAIN_GROUND_TOP, tz))
	var idx := 0
	for sp in spots:
		var tr := tree_scene.instantiate() as Node3D
		tr.name = "Tree_%02d" % idx
		tr.position = sp
		trees_root.add_child(tr)
		idx += 1
	return idx

## 按分段收进量生成某层的单元平面：把 base units 限制在外接矩形内缩 inset 个单元后的区域内，
## 区域外的格一律为 '.'（例如 inset 1 = 四周各收 1 个 8×8 单元 = 下一圈）。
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

## 透视鸟瞰相机：从南偏东上方看向整栋楼（透视投影）；按包围盒 8 个角点计算最小距离，
## 保证整栋楼完整进入视锥画面，并把注视中心点写进场景 meta overview_pivot（供缩放时沿视线推拉）。
func _add_overview_camera(root: Node3D, w: int, h: int, floors_count: int, story_height: float) -> void:
	var building_top := float(floors_count - 1) * story_height + COLUMN_HEIGHT + ROOF_THICKNESS
	var target := Vector3(0.0, building_top * 0.5, 0.0)
	var dir := CAM_DIR.normalized()
	var look_basis := Basis.looking_at(-dir, Vector3.UP)
	var ty := tan(deg_to_rad(OVERVIEW_FOV * 0.5))
	var tx := ty * CAM_ASPECT
	var need_d := 10.0
	var bx := maxf(float(w) / 2.0 + 2.0, TERRAIN_GROUND_W / 2.0 + 3.0)
	var bz := maxf(float(h) / 2.0 + 2.0, TERRAIN_GROUND_D / 2.0 + 3.0)
	for cx in [-bx, bx]:
		for cy in [-1.0, building_top + 2.0]:
			for cz in [-bz, bz]:
				var v: Vector3 = Vector3(cx, cy, cz) - target
				var lx: float = absf(look_basis.x.dot(v))
				var ly: float = absf(look_basis.y.dot(v))
				var lz: float = look_basis.z.dot(v)  # 沿相机后方（指向相机）的分量
				# 该角点在相机前方深度 d = D - lz 处，需要 |x| <= d * tx（加边距）、|y| <= d * ty
				need_d = maxf(need_d, lz + maxf(lx / tx, ly / ty) * CAM_FIT_MARGIN)
	var cam_pos := target + dir * need_d
	var cam := Camera3D.new()
	cam.name = "OverviewCamera"
	cam.projection = Camera3D.PROJECTION_PERSPECTIVE
	cam.fov = OVERVIEW_FOV
	cam.near = CAM_NEAR
	cam.far = CAM_FAR
	cam.current = true
	cam.transform = Transform3D(look_basis, cam_pos)
	root.add_child(cam)
	root.set_meta("overview_pivot", target)

## 楼层俯视相机：透视正俯视（朝向固定），初始取景 1F。相机高度由视场角反推出能完整看到楼层的距离；
## near 放在 1F 柱/墙顶略上（1.56 顶盖完整露出，上一层的楼板顶面在 1.68 被裁掉）；far 放得很远，下层外墙在可见的透视角度下仍能看到。
## 预览脚本切层/缩放时升降相机高度，并按层底高度同步更新 near/far（裁剪面始终钉在目标层屋顶）。
func _add_floor_camera(root: Node3D, w: int, h: int) -> void:
	var cam := Camera3D.new()
	cam.name = "FloorCamera"
	cam.projection = Camera3D.PROJECTION_PERSPECTIVE
	cam.fov = FLOOR_CAM_FOV
	var visible_h := maxf(float(h) + CAM_MARGIN, (float(w) + CAM_MARGIN) / CAM_ASPECT)
	var cam_height := visible_h / (2.0 * tan(deg_to_rad(FLOOR_CAM_FOV * 0.5)))
	var top_down := Basis(Vector3(1, 0, 0), Vector3(0, 0, -1), Vector3(0, 1, 0))
	var base_y := 0.0
	var cut_y := base_y + COLUMN_HEIGHT + CLIP_EPS
	var cam_y := base_y + cam_height
	cam.transform = Transform3D(top_down, Vector3(0.0, cam_y, 0.0))
	cam.near = cam_y - cut_y
	cam.far = cam.near + FAR_EXTEND
	cam.current = false
	root.add_child(cam)

## 布置某层的地板单元：next_rows 为 null（顶层）或该单元在上一层平面里也存在 → 地板 + 4 根承重柱（room_unit）；
## 否则该单元上方露天（露台/屋面）→ 无柱地板变体（room_unit_bare）。
func _add_floor_units(parent: Node3D, room_scene: PackedScene, bare_scene: PackedScene, rows: Array, next_rows, units_w: int, units_h: int, room_size: int, w: int, h: int) -> Dictionary:
	var rooms_root := Node3D.new()
	rooms_root.name = "Rooms"
	parent.add_child(rooms_root)
	var count := 0
	var bare := 0
	for uy in units_h:
		for ux in units_w:
			if not _unit_present(rows, units_w, units_h, ux, uy):
				continue
			var is_open := false
			if next_rows != null:
				var nr: Array = next_rows
				is_open = not _unit_present(nr, units_w, units_h, ux, uy)
			var rn: Node3D
			if is_open:
				rn = bare_scene.instantiate() as Node3D
				rn.name = "Bare_%d_%d" % [ux, uy]
				rn.set_meta("open_air", true)
				bare += 1
			else:
				rn = room_scene.instantiate() as Node3D
				rn.name = "Room_%d_%d" % [ux, uy]
			rn.position = Vector3(
				float(ux * room_size) - float(w) / 2.0 + float(room_size) / 2.0,
				0.0,
				float(uy * room_size) - float(h) / 2.0 + float(room_size) / 2.0)
			rn.set_meta("unit", Vector2i(ux, uy))
			rooms_root.add_child(rn)
			count += 1
	return {"total": count, "bare": bare}

func _add_outer_walls(parent: Node3D, rows: Array, units_w: int, units_h: int, room_size: int, w: int, h: int, wall_scene: PackedScene, gates: Array = []) -> int:
	var outer_root := Node3D.new()
	outer_root.name = "OuterWalls"
	parent.add_child(outer_root)
	var count := 0
	var side_len := float(room_size)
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
					if _pos_in_gate(pos, side, gates):
						continue
					var ow = wall_scene.instantiate() as Node3D
					ow.name = "OuterWall_%s_%d_%d_%s" % [side, ux, uy, "A" if half == 0 else "B"]
					ow.position = pos
					ow.rotation = Vector3(0.0, rot_y, 0.0)
					outer_root.add_child(ow)
					count += 1
	return count

## 露台内圈墙：露天单元（本层有、上一层没有 = 无柱地板）与相邻的被覆盖单元（上一层也有 = 有柱）之间，
## 沿共享单元边补两块 4 格墙片（mall_wall_4），高度/位置在本层楼面；正好接在上一层外围墙的正下方，
## 把露台与楼层内部隔开、填上上层楼板下方的空档。露台外圈由该层自己的外围墙（OuterWalls）围合；
## 相邻单元也是露台时不隔墙（露台连成一片），邻格是楼外时由外围墙负责。
func _add_terrace_walls(parent: Node3D, rows: Array, next_rows: Array, units_w: int, units_h: int, room_size: int, w: int, h: int, wall_scene: PackedScene) -> int:
	var terrace_root := Node3D.new()
	terrace_root.name = "TerraceWalls"
	parent.add_child(terrace_root)
	var count := 0
	var side_len := float(room_size)
	var sides := [
		["N", Vector2i(0, -1)],
		["S", Vector2i(0, 1)],
		["W", Vector2i(-1, 0)],
		["E", Vector2i(1, 0)],
	]
	for uy in units_h:
		for ux in units_w:
			if not _unit_present(rows, units_w, units_h, ux, uy):
				continue
			if _unit_present(next_rows, units_w, units_h, ux, uy):
				continue  # 被上一层覆盖（有柱单元），不是露台
			var cx := float(ux * room_size) - float(w) / 2.0 + side_len / 2.0
			var cz := float(uy * room_size) - float(h) / 2.0 + side_len / 2.0
			for sd in sides:
				var side := String(sd[0])
				var nb: Vector2i = Vector2i(ux, uy) + (sd[1] as Vector2i)
				if not _unit_present(rows, units_w, units_h, nb.x, nb.y):
					continue  # 楼外：该层外围墙已经围住
				if not _unit_present(next_rows, units_w, units_h, nb.x, nb.y):
					continue  # 相邻也是露台：露台连成一片，不隔墙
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
					var tw := wall_scene.instantiate() as Node3D
					tw.name = "TerraceWall_%s_%d_%d_%s" % [side, ux, uy, "A" if half == 0 else "B"]
					tw.position = pos
					tw.rotation = Vector3(0.0, rot_y, 0.0)
					terrace_root.add_child(tw)
					count += 1
	return count

## 外圈墙片中心是否落在大门跨度内（同一条边线上且沿边方向距大门中心不超过半宽）。
func _pos_in_gate(pos: Vector3, side: String, gates: Array) -> bool:
	for gt in gates:
		var gd: Dictionary = gt
		if String(gd["code"]) != side:
			continue
		var half_w: float = float(gd["width"]) * 0.5
		if side == "N" or side == "S":
			if absf(pos.z - float(gd["z"])) < 1e-3 and absf(pos.x - float(gd["x"])) <= half_w - 0.01:
				return true
		else:
			if absf(pos.x - float(gd["x"])) < 1e-3 and absf(pos.z - float(gd["z"])) <= half_w - 0.01:
				return true
	return false

## 已购买房间的墙体/门框：沿房间区域最外圈承重柱的柱心连线围合（4 格片柱到柱，门洞跨间用 1/2 格片补齐）。
func _add_room_walls(parent: Node3D, doc: Dictionary, rows: Array, units_w: int, units_h: int, room_size: int, w: int, h: int, wall_scenes: Dictionary, door_scene: PackedScene) -> Dictionary:
	var room_walls_root := Node3D.new()
	room_walls_root.name = "RoomWalls"
	parent.add_child(room_walls_root)
	var room_doors_root := Node3D.new()
	room_doors_root.name = "RoomDoors"
	parent.add_child(room_doors_root)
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
	return {"walls": room_wall_count, "doors": room_door_count, "rooms": room_count}

## 某个房间单元坐标是否在楼体内（'#'）。
func _unit_present(rows: Array, units_w: int, units_h: int, ux: int, uy: int) -> bool:
	if ux < 0 or uy < 0 or ux >= units_w or uy >= units_h:
		return false
	var row := String(rows[uy])
	return ux < row.length() and row[ux] == "#"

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
