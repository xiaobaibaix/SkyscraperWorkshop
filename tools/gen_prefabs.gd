extends SceneTree
## 一次性生成 src/prefabs/<分类>/*.tscn 的构建脚本（不是运行时逻辑）。
## 分类目录：base/（公共脚本）、floor/（楼板地砖）、logistics/（物流生产）、retail/（经营设施）、mall/（商场楼体）、terrain/（室外环境）。
##
## 生成后的 .tscn 才是预制体的唯一来源：可直接在 Godot 编辑器里改节点、网格、材质。
## 只有在需要整体重建这批基础预制体时才手动运行：
##   godot --headless --path . --script res://tools/gen_prefabs.gd
## 只重建部分场景时用 `-- --only=floor_base,prototype_view`（逗号分隔，按输出文件名不带扩展名匹配），
## 避免改动其它预制体里随机生成的节点 unique_id。

const OUT_DIR := "res://src/prefabs/"
const PREFAB_BASE := "res://src/prefabs/base/prefab_base.gd"
const MACHINE_PREFAB := "res://src/prefabs/logistics/machine_prefab.gd"
const VERTICAL_BELT_PREFAB := "res://src/prefabs/logistics/vertical_belt_prefab.gd"
const ROOM_UNIT_PREFAB := "res://src/prefabs/mall/room_unit_prefab.gd"
const SHOP_PREFAB := "res://src/prefabs/retail/shop_prefab.gd"
const DEBUG_WALKER_SCRIPT := "res://src/view/debug_walker.gd"

const COL_SLAB := Color(0.09, 0.105, 0.14)
const COL_TILE_EMPTY := Color(0.16, 0.18, 0.23)
const COL_BELT := Color(0.36, 0.44, 0.56)
const COL_SPLITTER := Color(0.29, 0.50, 0.55)
const COL_MERGER := Color(0.42, 0.43, 0.67)
const COL_BELT_ARROW := Color(0.88, 0.93, 1.0)
const COL_VERT_PILLAR := Color(0.17, 0.62, 0.42)
const COL_VERT_UP := Color(0.50, 0.93, 0.65)
const COL_VERT_DOWN := Color(0.43, 0.74, 0.93)
const COL_HOLE_DARK := Color(0.04, 0.05, 0.07)
const COL_HOLE_RIM := Color(0.42, 0.45, 0.52)
## 传送带自带架子（belt / splitter / merger 共用）：带面（0.68 见方）架高到 BELT_DECK_TOP；
## 四周一圈比带面略宽的底架（四条角腿落到地面 + 四根横梁围成框），俯视时带面外沿露出一圈深色架子、斜视时能看到支腿。
const BELT_DECK_TOP := 0.36
const BELT_DECK_THICK := 0.10
const BELT_DECK_SIZE := 0.68
const BELT_FRAME_SIZE := 0.08
const BELT_FRAME_OFFSET := 0.38
## 新商场层高（与 mall_map.json 的 story_height 一致）：柱/墙高 1.56 + 楼板厚 0.12。
const MALL_COLUMN_HEIGHT := 1.56
const COL_SOURCE := Color(0.25, 0.68, 0.36)
const COL_SOURCE_ARROW := Color(0.68, 0.96, 0.76)
const COL_RECYCLE_SCRAP := Color(0.48, 0.51, 0.56)
const COL_RECYCLE_CASH := Color(0.62, 0.60, 0.52)
const COL_SHELF := Color(0.48, 0.30, 0.15)
const COL_SHELF_TOP := Color(0.66, 0.47, 0.28)
const COL_WALK_PAD := Color(0.80, 0.83, 0.87)
const COL_ENTRANCE := Color(0.27, 0.72, 0.42)
const COL_EXIT := Color(0.82, 0.32, 0.28)
const COL_ESC := Color(0.57, 0.40, 0.78)
const COL_CHECKOUT := Color(0.24, 0.74, 0.80)
const COL_CHECKOUT_TOP := Color(0.84, 0.97, 0.98)
const COL_AUTO := Color(0.17, 0.62, 0.62)
const COL_AUTO_TOP := Color(0.74, 0.95, 0.93)
const COL_MACHINE_MILL := Color(0.55, 0.36, 0.17)
const ITEM_DEFAULT_COLOR := Color(0.85, 0.87, 0.90)
const CUSTOMER_DEFAULT_COLOR := Color(0.44, 0.83, 1.0)
const STATE_DEFAULT_COLOR := Color(0.60, 0.62, 0.66)
const COL_BAR_BG := Color(0.06, 0.07, 0.09)
const SHELF_STOCK_DEFAULT_COLOR := Color(0.93, 0.72, 0.30)
# NPC 步行街 / 店铺 / 楼梯间 / 电梯配色
const COL_NPC_FLOOR := Color(0.72, 0.69, 0.62)
const COL_NPC_FLOOR_RUNNER := Color(0.82, 0.74, 0.56)
const COL_NPC_FLOOR_EDGE := Color(0.46, 0.43, 0.38)
const COL_NPC_FLOOR_ACCENT := Color(0.95, 0.80, 0.36)
const COL_SHOP_FLOOR := Color(0.36, 0.34, 0.32)
const COL_SHOP_BODY := Color(0.60, 0.37, 0.20)
const COL_SHOP_ACCENT := Color(0.96, 0.64, 0.28)
const COL_SHOP_DARK := Color(0.16, 0.15, 0.16)
const COL_BREAD := Color(0.79, 0.48, 0.21)
const COL_CAKE := Color(0.94, 0.48, 0.63)
const COL_STAIRS_FRAME := Color(0.34, 0.37, 0.44)
const COL_STAIRS_STEP := Color(0.72, 0.75, 0.80)
const COL_STAIRS_STEP_ALT := Color(0.58, 0.62, 0.70)
const COL_STAIRS_ACCENT := Color(0.95, 0.78, 0.34)
const COL_ELEVATOR_FRAME := Color(0.30, 0.33, 0.40)
const COL_ELEVATOR_BODY := Color(0.24, 0.62, 0.68)
const COL_ELEVATOR_ACCENT := Color(0.74, 0.95, 0.93)
const COL_ELEVATOR_DARK := Color(0.14, 0.16, 0.20)
# 调试小人配色（醒目橙色工装 + 白色头盔 + 青色护目镜）
const COL_DEBUG_ORANGE := Color(1.0, 0.48, 0.12)
const COL_DEBUG_DARK := Color(0.13, 0.15, 0.21)
const COL_DEBUG_HELMET := Color(0.95, 0.96, 0.98)
const COL_DEBUG_VISOR := Color(0.30, 0.92, 1.0)
const COL_DEBUG_PACK := Color(0.22, 0.78, 0.48)
const COL_DEBUG_ACCENT := Color(1.0, 0.86, 0.25)

# ---- 商场楼体部件配色 ----
const COL_ROOM_FLOOR := Color(0.18, 0.20, 0.26)
const COL_ROOF := Color(0.25, 0.27, 0.34)
# 室外环境 / 地形配色
const COL_TERRAIN_GROUND := Color(0.42, 0.55, 0.36)
const COL_TERRAIN_PLAZA := Color(0.64, 0.64, 0.67)
const COL_TERRAIN_ROAD := Color(0.20, 0.21, 0.24)
const COL_TERRAIN_ROAD_DASH := Color(0.88, 0.86, 0.78)
const COL_TREE_TRUNK := Color(0.36, 0.26, 0.18)
const COL_TREE_LOW := Color(0.24, 0.48, 0.26)
const COL_TREE_HIGH := Color(0.33, 0.59, 0.32)
# 大门 / 人行道配色
const COL_GATE_ACCENT := Color(0.78, 0.34, 0.26)
const COL_GATE_ACCENT_LIGHT := Color(0.90, 0.58, 0.48)
const COL_GATE_GLASS := Color(0.56, 0.78, 0.86)
const COL_GATE_FRAME := Color(0.30, 0.25, 0.22)
const COL_SIDEWALK := Color(0.80, 0.79, 0.76)
const COL_SIDEWALK_CURB := Color(0.58, 0.58, 0.60)
const COL_COLUMN_BASE := Color(0.46, 0.49, 0.56)
const COL_COLUMN_SHAFT := Color(0.66, 0.69, 0.75)
const COL_COLUMN_CAP := Color(0.86, 0.88, 0.92)
const COL_WALL_BODY := Color(0.80, 0.77, 0.70)
const COL_WALL_TOP := Color(0.94, 0.92, 0.87)
const COL_DOOR_FRAME := Color(0.42, 0.31, 0.20)
const COL_DOOR_MAT := Color(0.74, 0.55, 0.28)

var _mats: Dictionary = {}
var _only: PackedStringArray = PackedStringArray()

func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			_only = a.substr(7).split(",", false)
	_gen_slab()
	_gen_tile_base()
	_gen_belt("logistics/belt.tscn", "Belt", COL_BELT)
	_gen_belt("logistics/splitter.tscn", "Splitter", COL_SPLITTER)
	_gen_belt("logistics/merger.tscn", "Merger", COL_MERGER)
	_gen_vertical_belt()
	_gen_vertical_belt_tall()
	_gen_vertical_belt_hole()
	_gen_bridge_ramp_up()
	_gen_bridge_span()
	_gen_bridge_ramp_down()
	_gen_machine()
	_gen_source()
	_gen_farm()
	_gen_shelf()
	_gen_recycle("logistics/recycle_scrap.tscn", "RecycleScrap", COL_RECYCLE_SCRAP, Color(0.24, 0.26, 0.30))
	_gen_recycle("logistics/recycle_cash.tscn", "RecycleCash", COL_RECYCLE_CASH, Color(0.96, 0.84, 0.35))
	_gen_gate("retail/entrance.tscn", "Entrance", COL_ENTRANCE)
	_gen_gate("retail/exit.tscn", "Exit", COL_EXIT)
	_gen_escalator()
	_gen_checkout()
	_gen_auto_checkout()
	_gen_walkway_pad()
	_gen_npc_walkway()
	_gen_shop()
	_gen_stairs()
	_gen_stairs_opening()
	_gen_stairs_double()
	_gen_stairs_double_opening()
	_gen_elevator_shaft()
	_gen_elevator_car()
	_gen_elevator_machine_room()
	_gen_hover_demolish()
	_gen_select_highlight()
	_gen_item()
	_gen_customer()
	_gen_debug_walker()
	_gen_ai_npc()
	_gen_machine_bar()
	_gen_stock_block()
	_gen_mall_column()
	_gen_mall_wall(1)
	_gen_mall_wall(2)
	_gen_mall_wall(4)
	_gen_mall_door()
	_gen_room_unit()
	_gen_room_unit_bare()
	_gen_roof_unit()
	_gen_terrain_ground()
	_gen_terrain_plaza()
	_gen_terrain_road_h()
	_gen_terrain_road_v()
	_gen_terrain_tree()
	_gen_mall_gate()
	_gen_terrain_sidewalk()
	_gen_terrain_crosswalk()
	_gen_floor_base()
	_gen_prototype_view()
	print("[gen_prefabs] done")
	quit()

# ---------------------------------------------------------------------------
# 场景生成
# ---------------------------------------------------------------------------

func _gen_slab() -> void:
	var r := _root("Slab")
	_box(r, "Body", Vector3.ZERO, Vector3.ONE, COL_SLAB)
	_save(r, "floor/slab.tscn")

func _gen_tile_base() -> void:
	var r := _root("TileBase")
	_box(r, "Body", Vector3.ZERO, Vector3(0.94, 0.1, 0.94), COL_TILE_EMPTY)
	_save(r, "floor/tile_base.tscn")

# ---- 商场楼体部件（地图预览 / 后续正式楼体）----------------------------------
# 承重柱：底座 + 柱身 + 柱帽，总高 1.56，顶面为 0.34 见方的柱帽。
func _gen_mall_column() -> void:
	var r := _root("MallColumn")
	r.set_meta("kind", "column")
	_box(r, "Base", Vector3(0.0, 0.04, 0.0), Vector3(0.46, 0.08, 0.46), COL_COLUMN_BASE)
	_box(r, "Body", Vector3(0.0, 0.78, 0.0), Vector3(0.32, 1.40, 0.32), COL_COLUMN_SHAFT)
	_box(r, "Top", Vector3(0.0, 1.51, 0.0), Vector3(0.42, 0.10, 0.42), COL_COLUMN_CAP)
	_save(r, "mall/mall_column.tscn")

# 墙体高度与承重柱一致（柱顶 y=1.56）。
const WALL_HEIGHT := 1.56
const WALL_TOP_THICKNESS := 0.10
const WALL_THICKNESS := 0.14

# 分单元墙体：mall_wall_1 / mall_wall_2 / mall_wall_4，沿 X 方向长 1 / 2 / 4 格（1 格 = 1.0 世界单位），
# 厚 0.14，高 1.56（与承重柱等高）。4 格墙 = 柱网间距（柱子间距 4 格），两端正好接在相邻两根承重柱上；
# 2 格墙 = 柱子到房间外边界（或柱网半跨）的距离；1 格墙用于补齐短段 / 门边。竖直墙由实例旋转 90°。
func _gen_mall_wall(length_cells: int) -> void:
	var r := _root("MallWall%d" % length_cells)
	r.set_meta("kind", "wall")
	r.set_meta("length_cells", length_cells)
	var length := float(length_cells)
	var body_h: float = WALL_HEIGHT - WALL_TOP_THICKNESS
	_box(r, "Body", Vector3(0.0, body_h * 0.5, 0.0), Vector3(length, body_h, WALL_THICKNESS), COL_WALL_BODY)
	_box(r, "Top", Vector3(0.0, WALL_HEIGHT - WALL_TOP_THICKNESS * 0.5, 0.0), Vector3(length, WALL_TOP_THICKNESS, 0.20), COL_WALL_TOP)
	_save(r, "mall/mall_wall_%d.tscn" % length_cells)

# 门框：跨一格门洞（沿 X 长 1.0），两侧门柱 + 门楣 + 门槛垫。
func _gen_mall_door() -> void:
	var r := _root("MallDoor")
	r.set_meta("kind", "door")
	_box(r, "LeftPost", Vector3(-0.44, 0.48, 0.0), Vector3(0.12, 0.96, 0.18), COL_DOOR_FRAME)
	_box(r, "RightPost", Vector3(0.44, 0.48, 0.0), Vector3(0.12, 0.96, 0.18), COL_DOOR_FRAME)
	_box(r, "Lintel", Vector3(0.0, 0.92, 0.0), Vector3(1.0, 0.12, 0.18), COL_DOOR_FRAME.lightened(0.12))
	_box(r, "Mat", Vector3(0.0, 0.035, 0.0), Vector3(0.66, 0.03, 0.30), COL_DOOR_MAT)
	_save(r, "mall/mall_door.tscn")

# 房间单元（room_unit.tscn）：8×8 格单房间。
# 一整块 8.0×8.0 平地板（顶面 y=0，相邻房间共面无缝、无凸起）+ 4 根承重柱（室内柱网交点 (±2, ±2)）
# 墙体不在单元里：由分单元墙体预制体按房间区域的最外圈承重柱另行摆放。
func _gen_room_unit() -> void:
	var r := _root("RoomUnit", ROOM_UNIT_PREFAB)
	r.set_meta("room_size", 8)
	_box(r, "Floor", Vector3(0.0, -0.06, 0.0), Vector3(8.0, 0.12, 8.0), COL_ROOM_FLOOR)

	# 4 根承重柱：格子交点 (2,2)/(6,2)/(2,6)/(6,6) 相对房间中心即 (±2, ±2)。
	var cols := Node3D.new()
	cols.name = "Columns"
	r.add_child(cols)
	var col_scene: PackedScene = load("res://src/prefabs/mall/mall_column.tscn")
	var col_defs := [
		["Column_NW", Vector3(-2.0, 0.0, -2.0)],
		["Column_NE", Vector3(2.0, 0.0, -2.0)],
		["Column_SW", Vector3(-2.0, 0.0, 2.0)],
		["Column_SE", Vector3(2.0, 0.0, 2.0)],
	]
	for cd in col_defs:
		var c = col_scene.instantiate()
		c.name = cd[0]
		c.position = cd[1]
		cols.add_child(c)

	# 房间单元本身只有平地板 + 4 根承重柱；墙体是独立的分单元预制体（mall_wall_1/2/4 + mall_door），
	# 由布局在已购买房间“最外圈的承重柱”之间沿柱心连线拼出房间（例如 2×2 个地板单元 → 12×12 外墙圈）。
	_save(r, "mall/room_unit.tscn")

# 无柱地板单元变体（room_unit_bare.tscn）：只有一整块 8×8 平地板，没有承重柱。
# 用于露天/露台位置（下层被收进后露出来的屋面，上方没有楼层覆盖）。
func _gen_room_unit_bare() -> void:
	var r := _root("RoomUnitBare")
	r.set_meta("room_size", 8)
	r.set_meta("kind", "bare_floor")
	_box(r, "Floor", Vector3(0.0, -0.06, 0.0), Vector3(8.0, 0.12, 8.0), COL_ROOM_FLOOR)
	_save(r, "mall/room_unit_bare.tscn")

# 屋顶板单元（roof_unit.tscn）：顶层楼顶的一整块 8×8 平板（厚 0.12，顶面在本节点 y=0），
# 实例放到顶层柱/墙顶（基地+1.56）处即成为顶楼楼顶，盖住整个顶层平面。
func _gen_roof_unit() -> void:
	var r := _root("RoofUnit")
	r.set_meta("room_size", 8)
	r.set_meta("kind", "roof")
	_box(r, "Roof", Vector3(0.0, -0.06, 0.0), Vector3(8.0, 0.12, 8.0), COL_ROOF)
	_save(r, "mall/roof_unit.tscn")

# ---- 室外环境 / 地形（mall_map_preview 楼体四周的场地） ------------------------
# 草地基底：150×110 大平板，顶面 y = -0.30（低于楼体地面 0）。
func _gen_terrain_ground() -> void:
	var r := _root("TerrainGround")
	r.set_meta("kind", "terrain")
	_box(r, "Body", Vector3(0.0, -0.45, 0.0), Vector3(150.0, 0.30, 110.0), COL_TERRAIN_GROUND)
	_save(r, "terrain/terrain_ground.tscn")

# 楼前广场 / 铺装：104×72 混凝土板，顶面 y = -0.06（比楼体地面略低）。
func _gen_terrain_plaza() -> void:
	var r := _root("TerrainPlaza")
	r.set_meta("kind", "terrain")
	_box(r, "Body", Vector3(0.0, -0.18, 0.0), Vector3(104.0, 0.24, 72.0), COL_TERRAIN_PLAZA)
	_save(r, "terrain/terrain_plaza.tscn")

# 横向道路（东西向）：120×8 沥青路面 + 中间虚线，顶面 y = -0.08。
func _gen_terrain_road_h() -> void:
	var r := _root("TerrainRoadH")
	r.set_meta("kind", "terrain")
	_box(r, "Body", Vector3(0.0, -0.11, 0.0), Vector3(120.0, 0.06, 8.0), COL_TERRAIN_ROAD)
	var i := 0
	for x in range(-52, 53, 8):
		_box(r, "Dash_%d" % i, Vector3(float(x), -0.075, 0.0), Vector3(3.6, 0.02, 0.26), COL_TERRAIN_ROAD_DASH)
		i += 1
	_save(r, "terrain/terrain_road_h.tscn")

# 纵向道路（南北向）：8×72 沥青路面 + 中间虚线，顶面 y = -0.08。
func _gen_terrain_road_v() -> void:
	var r := _root("TerrainRoadV")
	r.set_meta("kind", "terrain")
	_box(r, "Body", Vector3(0.0, -0.11, 0.0), Vector3(8.0, 0.06, 72.0), COL_TERRAIN_ROAD)
	var i := 0
	for z in range(-32, 33, 8):
		_box(r, "Dash_%d" % i, Vector3(0.0, -0.075, float(z)), Vector3(0.26, 0.02, 3.6), COL_TERRAIN_ROAD_DASH)
		i += 1
	_save(r, "terrain/terrain_road_v.tscn")

# 行道树：树干 + 两层锥形树冠，总高约 2.6；实例放在地面/广场顶面上。
func _gen_terrain_tree() -> void:
	var r := _root("TerrainTree")
	r.set_meta("kind", "terrain")
	_box(r, "Trunk", Vector3(0.0, 0.45, 0.0), Vector3(0.22, 0.90, 0.22), COL_TREE_TRUNK)
	var low := _cone(r, "FoliageLow", Vector3(0.0, 1.35, 0.0), COL_TREE_LOW)
	low.scale = Vector3(4.6, 4.0, 4.6)
	var high := _cone(r, "FoliageHigh", Vector3(0.0, 2.10, 0.0), COL_TREE_HIGH)
	high.scale = Vector3(3.4, 3.2, 3.4)
	_save(r, "terrain/terrain_tree.tscn")

# ---- 大门 / 人行道（1F 南翼主入口） ------------------------------------------------
# 主大门（mall_gate.tscn）：墙体变体，长 8 格（= 两片 4 格墙）、高 1.56（与承重柱/墙等高）。
# 两端为门柱，上方为门楣 + 门头招牌带，前方（+Z 外侧）挑出雨棚；门洞内为一排玻璃门 + 竖框。
func _gen_mall_gate() -> void:
	var r := _root("MallGate")
	r.set_meta("kind", "gate")
	r.set_meta("length_cells", 8)
	# 两端门柱（比普通墙略厚）
	_box(r, "Pylon_L", Vector3(-3.5, 0.78, 0.0), Vector3(1.0, 1.56, 0.36), COL_WALL_BODY)
	_box(r, "Pylon_R", Vector3(3.5, 0.78, 0.0), Vector3(1.0, 1.56, 0.36), COL_WALL_BODY)
	_box(r, "Pylon_L_Top", Vector3(-3.5, 1.53, 0.0), Vector3(1.0, 0.06, 0.42), COL_WALL_TOP)
	_box(r, "Pylon_R_Top", Vector3(3.5, 1.53, 0.0), Vector3(1.0, 0.06, 0.42), COL_WALL_TOP)
	# 门楣（横跨整个 8 格）+ 顶压条
	_box(r, "Lintel", Vector3(0.0, 1.41, 0.0), Vector3(8.0, 0.30, 0.34), COL_WALL_BODY)
	_box(r, "Lintel_Top", Vector3(0.0, 1.53, 0.0), Vector3(8.0, 0.06, 0.40), COL_WALL_TOP)
	# 门头招牌带（朝外 +Z）
	_box(r, "Sign", Vector3(0.0, 1.40, 0.20), Vector3(4.8, 0.24, 0.10), COL_GATE_ACCENT)
	_box(r, "Sign_Trim", Vector3(0.0, 1.50, 0.20), Vector3(4.8, 0.04, 0.12), COL_GATE_ACCENT_LIGHT)
	# 入口雨棚（向门外 +Z 挑出）
	_box(r, "Canopy", Vector3(0.0, 1.20, 0.78), Vector3(6.6, 0.10, 1.36), COL_GATE_ACCENT)
	_box(r, "Canopy_Edge", Vector3(0.0, 1.21, 1.44), Vector3(6.6, 0.14, 0.12), COL_GATE_ACCENT_LIGHT)
	# 玻璃门与竖框（门洞 6 格宽，夹在两根门柱之间）
	_box(r, "Glass", Vector3(0.0, 0.55, 0.02), Vector3(6.0, 1.10, 0.10), COL_GATE_GLASS)
	for i in 5:
		_box(r, "Mullion_%d" % i, Vector3(-2.0 + float(i), 0.55, 0.05), Vector3(0.08, 1.12, 0.16), COL_GATE_FRAME)
	_box(r, "Transom", Vector3(0.0, 1.06, 0.05), Vector3(6.0, 0.07, 0.16), COL_GATE_FRAME)
	_save(r, "mall/mall_gate.tscn")

# 人行道（terrain_sidewalk.tscn）：8 格宽 × 12 格长，从大门一直铺到南侧路边，两侧带路缘石。
func _gen_terrain_sidewalk() -> void:
	var r := _root("TerrainSidewalk")
	r.set_meta("kind", "terrain")
	_box(r, "Body", Vector3(0.0, -0.05, 0.0), Vector3(8.0, 0.06, 12.0), COL_SIDEWALK)
	_box(r, "Curb_L", Vector3(-3.875, -0.03, 0.0), Vector3(0.25, 0.08, 12.0), COL_SIDEWALK_CURB)
	_box(r, "Curb_R", Vector3(3.875, -0.03, 0.0), Vector3(0.25, 0.08, 12.0), COL_SIDEWALK_CURB)
	var i := 0
	for z in [-4.5, -1.5, 1.5, 4.5]:
		_box(r, "Joint_%d" % i, Vector3(0.0, -0.02, float(z)), Vector3(7.5, 0.01, 0.06), COL_SIDEWALK_CURB)
		i += 1
	_save(r, "terrain/terrain_sidewalk.tscn")

# 人行横道（terrain_crosswalk.tscn）：跨 8 格宽马路的斑马线（6 条白条）。
func _gen_terrain_crosswalk() -> void:
	var r := _root("TerrainCrosswalk")
	r.set_meta("kind", "terrain")
	for i in 6:
		_box(r, "Stripe_%d" % i, Vector3(0.0, -0.07, -3.0 + float(i) * 1.2), Vector3(5.4, 0.02, 0.55), COL_TERRAIN_ROAD_DASH)
	_save(r, "terrain/terrain_crosswalk.tscn")

## 给传送带家族预制体加「自带架子」：带面（Body，0.68 见方）+ 四条角腿 + 四根横梁围成比带面略宽的底架。
## 俯视时带面外沿露出一圈深色架子、斜视时能看到支腿，看起来是架起来的立体传送带。返回带面顶高。
func _add_belt_stand(r: Node3D, body_color: Color) -> float:
	var deck_bottom: float = BELT_DECK_TOP - BELT_DECK_THICK
	var frame_col: Color = body_color.darkened(0.30)
	var fs: float = BELT_FRAME_SIZE
	var fo: float = BELT_FRAME_OFFSET
	var leg_h: float = deck_bottom
	_box(r, "Body", Vector3(0.0, deck_bottom + BELT_DECK_THICK * 0.5, 0.0), Vector3(BELT_DECK_SIZE, BELT_DECK_THICK, BELT_DECK_SIZE), body_color)
	_box(r, "Leg_FL", Vector3(-fo, leg_h * 0.5, fo), Vector3(fs, leg_h, fs), frame_col)
	_box(r, "Leg_FR", Vector3(fo, leg_h * 0.5, fo), Vector3(fs, leg_h, fs), frame_col)
	_box(r, "Leg_BL", Vector3(-fo, leg_h * 0.5, -fo), Vector3(fs, leg_h, fs), frame_col)
	_box(r, "Leg_BR", Vector3(fo, leg_h * 0.5, -fo), Vector3(fs, leg_h, fs), frame_col)
	var rail_y: float = deck_bottom - 0.06
	var rail_h: float = 0.06
	var rail_len: float = fo * 2.0 + fs
	_box(r, "Rail_S", Vector3(0.0, rail_y, fo), Vector3(rail_len, rail_h, fs), frame_col)
	_box(r, "Rail_N", Vector3(0.0, rail_y, -fo), Vector3(rail_len, rail_h, fs), frame_col)
	_box(r, "Rail_E", Vector3(fo, rail_y, 0.0), Vector3(fs, rail_h, rail_len), frame_col)
	_box(r, "Rail_W", Vector3(-fo, rail_y, 0.0), Vector3(fs, rail_h, rail_len), frame_col)
	return BELT_DECK_TOP

func _gen_belt(file_name: String, root_name: String, body_color: Color) -> void:
	# 传送带自带架子（带面 + 支腿 + 横梁），方向箭头放在带面上。
	var r := _root(root_name)
	var deck_top: float = _add_belt_stand(r, body_color)
	_cone(r, "Arrow", Vector3(0.0, deck_top + 0.14, 0.0), COL_BELT_ARROW)
	_save(r, file_name)

func _gen_vertical_belt() -> void:
	var r := _root("VerticalBelt", VERTICAL_BELT_PREFAB)
	_cylinder(r, "Pillar", Vector3(0.0, 0.48, 0.0), Vector3(1.0, 0.96, 1.0), COL_VERT_PILLAR, 0.18)
	_cone(r, "Arrow", Vector3(0.0, 1.13, 0.0), COL_VERT_UP, 0.35)
	_save(r, "logistics/vertical_belt.tscn")

func _gen_vertical_belt_tall() -> void:
	# 新商场层高的垂直带（竖井下格）：自带架子的传送带方格 + 中央方形传送柱（从带面撑到上一层楼板底 1.56）
	# + 柱顶方形方向色块（Accent：上行绿 / 下行蓝，由 vertical_belt_prefab.gd 的 configure 切换；不用三角箭头）。
	var r := _root("VerticalBeltTall", VERTICAL_BELT_PREFAB)
	var deck_top: float = _add_belt_stand(r, COL_BELT)
	var pillar_h: float = MALL_COLUMN_HEIGHT - deck_top
	_box(r, "Pillar", Vector3(0.0, deck_top + pillar_h * 0.5, 0.0), Vector3(0.36, pillar_h, 0.36), COL_VERT_PILLAR, 0.18)
	_box(r, "Accent", Vector3(0.0, MALL_COLUMN_HEIGHT - 0.05, 0.0), Vector3(0.44, 0.06, 0.44), COL_VERT_UP, 0.35)
	_save(r, "logistics/vertical_belt_tall.tscn")

func _gen_vertical_belt_hole() -> void:
	# 垂直带在另一层的对应格（竖井上格）：自带架子的传送带方格 + 带面上的中央正方形开口
	# （浅色方框 + 深色方孔 + 方形方向色块 Accent），不用三角箭头。上行带画在它上一层，下行带画在它自己这一层。
	var r := _root("VerticalBeltHole", VERTICAL_BELT_PREFAB)
	var deck_top: float = _add_belt_stand(r, COL_BELT)
	_box(r, "Rim", Vector3(0.0, deck_top + 0.006, 0.0), Vector3(0.56, 0.012, 0.56), COL_HOLE_RIM)
	_box(r, "Hole", Vector3(0.0, deck_top + 0.012, 0.0), Vector3(0.42, 0.012, 0.42), COL_HOLE_DARK)
	_box(r, "Accent", Vector3(0.0, deck_top + 0.018, 0.0), Vector3(0.22, 0.012, 0.22), COL_VERT_UP, 0.35)
	_save(r, "logistics/vertical_belt_hole.tscn")

## 平层跨带（三块 1×1 预制体拼成，本地 +X 为行进方向，视图按 dir 旋转根节点并沿方向逐格拼接）：
##   - bridge_ramp_up.tscn：锚点格，上坡段（带面 0.36 → 0.90）+ 高端一对支撑柱；
##   - bridge_span.tscn：被跨越的每一格，平跨段（带面 0.90）+ 两侧护栏 + 方向箭头（下面可走另一条平面带）；
##   - bridge_ramp_down.tscn：落地格，下坡段（0.90 → 0.36）+ 高端一对支撑柱。
## 跨越格数 span 由 S1 的 meta 决定（默认 1）：上坡 1 格 + 平跨 span 格 + 下坡 1 格。
const BRIDGE_HIGH := 0.90
const BRIDGE_DECK_THICK := 0.08
const BRIDGE_WIDTH := 0.60

func _bridge_ramp_parts(r: Node3D, up: bool) -> void:
	var low: float = BELT_DECK_TOP
	var high: float = BRIDGE_HIGH
	var thick: float = BRIDGE_DECK_THICK
	var frame_col: Color = COL_BELT.darkened(0.30)
	var rise: float = high - low
	var run: float = 1.0
	var ramp_len: float = sqrt(run * run + rise * rise)
	var ang: float = atan2(rise, run)
	var sn: float = sin(ang)
	var cs: float = cos(ang)
	var mid_y: float = (low + high) * 0.5
	if up:
		# 上坡：(-0.5, low) → (0.5, high)
		_box(r, "Ramp", Vector3(sn * thick * 0.5, mid_y - cs * thick * 0.5, 0.0), Vector3(ramp_len, thick, BRIDGE_WIDTH), COL_BELT, 0.0, Vector3(0.0, 0.0, ang))
	else:
		# 下坡：(0.5, low) → (-0.5, high)（本地 +X 仍是行进方向）
		_box(r, "Ramp", Vector3(-sn * thick * 0.5, mid_y - cs * thick * 0.5, 0.0), Vector3(ramp_len, thick, BRIDGE_WIDTH), COL_BELT, 0.0, Vector3(0.0, 0.0, -ang))
	# 高端的一对支撑柱（落在格边界上，避开桥下平面带），柱顶到平跨底面
	var post_h: float = high - 0.10
	var px: float = 0.5 if up else -0.5
	for pz in [-0.31, 0.31]:
		var pname := "Post_%s" % ("N" if float(pz) < 0.0 else "S")
		_box(r, pname, Vector3(px, post_h * 0.5, float(pz)), Vector3(0.06, post_h, 0.06), frame_col)

func _gen_bridge_ramp_up() -> void:
	var r := _root("BridgeRampUp")
	_bridge_ramp_parts(r, true)
	_save(r, "logistics/bridge_ramp_up.tscn")

func _gen_bridge_ramp_down() -> void:
	var r := _root("BridgeRampDown")
	_bridge_ramp_parts(r, false)
	_save(r, "logistics/bridge_ramp_down.tscn")

func _gen_bridge_span() -> void:
	var r := _root("BridgeSpan")
	var high: float = BRIDGE_HIGH
	var frame_col: Color = COL_BELT.darkened(0.30)
	_box(r, "Deck", Vector3(0.0, high - 0.05, 0.0), Vector3(1.0, 0.10, BRIDGE_WIDTH), COL_BELT)
	_box(r, "Rail_N", Vector3(0.0, high - 0.14, -0.30), Vector3(1.0, 0.05, 0.05), frame_col)
	_box(r, "Rail_S", Vector3(0.0, high - 0.14, 0.30), Vector3(1.0, 0.05, 0.05), frame_col)
	# 方向箭头：放在平跨顶面，指向 +X（本地默认朝东）
	var arrow := _cone(r, "Arrow", Vector3(0.0, high + 0.14, 0.0), COL_BELT_ARROW)
	arrow.rotation = Vector3(0.0, 0.0, -PI / 2.0)
	_save(r, "logistics/bridge_span.tscn")

func _gen_machine() -> void:
	var r := _root("Machine", MACHINE_PREFAB)
	var col: Color = COL_MACHINE_MILL
	_box(r, "Body", Vector3(0.0, 0.33, 0.0), Vector3(0.78, 0.66, 0.78), col)
	_box(r, "Top", Vector3(0.0, 0.72, 0.0), Vector3(0.5, 0.12, 0.5), col.lightened(0.22))
	_cylinder(r, "Chimney", Vector3(0.24, 0.9, -0.2), Vector3(0.5, 0.24, 0.5), col.lightened(0.1))
	_save(r, "logistics/machine.tscn")

func _gen_source() -> void:
	var r := _root("Source")
	_box(r, "Body", Vector3(0.0, 0.29, 0.0), Vector3(0.76, 0.58, 0.76), COL_SOURCE)
	_box(r, "Top", Vector3(0.0, 0.62, 0.0), Vector3(0.46, 0.08, 0.46), COL_SOURCE.lightened(0.2))
	_cone(r, "Arrow", Vector3(0.0, 0.84, 0.0), COL_SOURCE_ARROW, 0.25)
	_save(r, "logistics/source.tscn")

# 微型农田（logistics/farm.tscn）：2×2 室内水培植物工厂（本地 +X = 正面出料口，-X = 背面种子料斗）。
# 4 格种植槽（每格一个木框种植槽 + 土 + 3 行麦苗）+ 顶部补光灯带 + 背面种子料斗 + 正面出料口；总高约 1.2。
const COL_FARM_FLOOR := Color(0.22, 0.27, 0.23)
const COL_FARM_BED := Color(0.36, 0.42, 0.36)
const COL_FARM_SOIL := Color(0.30, 0.20, 0.12)
const COL_FARM_SPROUT := Color(0.46, 0.74, 0.30)
const COL_FARM_LIGHT := Color(1.0, 0.93, 0.80)
const COL_FARM_FRAME := Color(0.25, 0.28, 0.32)
const COL_FARM_HOPPER := Color(0.20, 0.45, 0.28)
const COL_FARM_HOPPER_TOP := Color(0.55, 0.85, 0.50)
const COL_FARM_CHUTE := Color(0.92, 0.66, 0.25)
const COL_FARM_CHUTE_LIP := Color(1.0, 0.82, 0.46)

func _gen_farm() -> void:
	var r := _root("Farm")
	r.set_meta("kind", "machine")
	r.set_meta("machine_id", "farm")
	var cells: Array = [Vector2(0.0, 0.0), Vector2(0.0, 1.0), Vector2(-1.0, 0.0), Vector2(-1.0, 1.0)]
	var bi := 0
	for c in cells:
		var cx: float = c.x
		var cz: float = c.y
		var suf := "" if bi == 0 else "_%d" % bi
		# 地板格
		_box(r, "Base" + suf, Vector3(cx, 0.025, cz), Vector3(0.96, 0.05, 0.96), COL_FARM_FLOOR)
		# 种植槽：外框 + 土
		_box(r, "BedFrame" + suf, Vector3(cx, 0.09, cz), Vector3(0.86, 0.12, 0.86), COL_FARM_BED)
		_box(r, "Soil" + suf, Vector3(cx, 0.16, cz), Vector3(0.76, 0.06, 0.76), COL_FARM_SOIL)
		# 麦苗：3 行
		for row in 3:
			var ox := -0.22 + 0.22 * float(row)
			_box(r, "Sprout_%d_%d" % [bi, row], Vector3(cx + ox, 0.30, cz), Vector3(0.09, 0.22, 0.66), COL_FARM_SPROUT.lightened(0.06 * float(row % 2)))
		bi += 1
	# 顶部补光灯架：4 根角柱 + 2 根横梁 + 2 条发光灯带
	var post_h := 1.14
	var corners: Array = [Vector2(-1.42, -0.42), Vector2(-1.42, 1.42), Vector2(0.42, -0.42), Vector2(0.42, 1.42)]
	var pi_i := 0
	for pc in corners:
		_box(r, "FramePost_%d" % pi_i, Vector3(pc.x, post_h * 0.5, pc.y), Vector3(0.06, post_h, 0.06), COL_FARM_FRAME)
		pi_i += 1
	_box(r, "FrameBeam_0", Vector3(-1.42, post_h, 0.5), Vector3(0.06, 0.05, 1.90), COL_FARM_FRAME)
	_box(r, "FrameBeam_1", Vector3(0.42, post_h, 0.5), Vector3(0.06, 0.05, 1.90), COL_FARM_FRAME)
	_box(r, "GrowLight_0", Vector3(0.0, post_h - 0.07, 0.5), Vector3(0.10, 0.05, 0.90), COL_FARM_LIGHT, 0.9)
	_box(r, "GrowLight_1", Vector3(-1.0, post_h - 0.07, 0.5), Vector3(0.10, 0.05, 0.90), COL_FARM_LIGHT, 0.9)
	# 背面种子料斗（-X 边）
	_box(r, "SeedHopper", Vector3(-1.44, 0.22, 0.5), Vector3(0.14, 0.36, 0.60), COL_FARM_HOPPER)
	_box(r, "AccentHopper", Vector3(-1.44, 0.42, 0.5), Vector3(0.17, 0.06, 0.64), COL_FARM_HOPPER_TOP, 0.08)
	# 正面出料口（+X 边）
	_box(r, "AccentChute", Vector3(0.44, 0.20, 0.5), Vector3(0.14, 0.30, 0.56), COL_FARM_CHUTE)
	_box(r, "ChuteLip", Vector3(0.50, 0.35, 0.5), Vector3(0.10, 0.05, 0.60), COL_FARM_CHUTE_LIP, 0.08)
	_save(r, "logistics/farm.tscn")

func _gen_shelf() -> void:
	var r := _root("Shelf")
	_box(r, "Body", Vector3(0.0, 0.27, 0.0), Vector3(1.86, 0.5, 0.76), COL_SHELF)
	_box(r, "Top", Vector3(0.0, 0.56, 0.0), Vector3(1.86, 0.08, 0.86), COL_SHELF_TOP)
	_box(r, "PostA", Vector3(-0.5, 0.36, 0.0), Vector3(0.1, 0.72, 0.1), COL_SHELF_TOP)
	_box(r, "PostB", Vector3(0.5, 0.36, 0.0), Vector3(0.1, 0.72, 0.1), COL_SHELF_TOP)
	_save(r, "logistics/shelf.tscn")

func _gen_recycle(file_name: String, root_name: String, col: Color, tag_col: Color) -> void:
	var r := _root(root_name)
	_box(r, "Body", Vector3(0.0, 0.28, 0.0), Vector3(0.74, 0.56, 0.74), col)
	_box(r, "Top", Vector3(0.0, 0.62, 0.0), Vector3(0.44, 0.12, 0.44), col.lightened(0.24))
	_box(r, "Tag", Vector3(0.0, 0.72, 0.0), Vector3(0.2, 0.08, 0.2), tag_col, 0.25)
	_cone(r, "Arrow", Vector3(0.0, 0.9, 0.0), col.lightened(0.3), 0.2)
	_save(r, file_name)

func _gen_gate(file_name: String, root_name: String, col: Color) -> void:
	var r := _root(root_name)
	_box(r, "Body", Vector3(0.0, 0.03, 0.0), Vector3(0.84, 0.06, 0.84), col.lightened(0.14))
	_box(r, "AccentL", Vector3(-0.34, 0.25, 0.0), Vector3(0.1, 0.5, 0.62), col)
	_box(r, "AccentR", Vector3(0.34, 0.25, 0.0), Vector3(0.1, 0.5, 0.62), col)
	_box(r, "AccentTop", Vector3(0.0, 0.52, 0.0), Vector3(0.78, 0.08, 0.14), col.lightened(0.18))
	_save(r, file_name)

func _gen_escalator() -> void:
	var r := _root("Escalator")
	_box(r, "Body", Vector3(0.0, 0.2, 0.0), Vector3(0.66, 0.12, 0.98), COL_ESC, 0.0, Vector3(deg_to_rad(-20.0), 0.0, 0.0))
	_box(r, "AccentL", Vector3(-0.38, 0.28, 0.0), Vector3(0.08, 0.36, 1.0), COL_ESC.lightened(0.24))
	_box(r, "AccentR", Vector3(0.38, 0.28, 0.0), Vector3(0.08, 0.36, 1.0), COL_ESC.lightened(0.24))
	_save(r, "retail/escalator.tscn")

func _gen_checkout() -> void:
	var r := _root("Checkout")
	_box(r, "Body", Vector3(0.0, 0.25, 0.0), Vector3(0.82, 0.5, 0.62), COL_CHECKOUT)
	_box(r, "Accent", Vector3(0.2, 0.6, 0.0), Vector3(0.26, 0.2, 0.28), COL_CHECKOUT_TOP, 0.25)
	_box(r, "AccentScreen", Vector3(0.2, 0.74, 0.0), Vector3(0.18, 0.1, 0.06), COL_CHECKOUT_TOP.lightened(0.2), 0.4)
	_save(r, "retail/checkout.tscn")

func _gen_auto_checkout() -> void:
	var r := _root("AutoCheckout")
	_box(r, "Body", Vector3(0.0, 0.31, 0.0), Vector3(0.72, 0.62, 0.72), COL_AUTO)
	_box(r, "Accent", Vector3(0.0, 0.68, -0.08), Vector3(0.44, 0.12, 0.36), COL_AUTO_TOP)
	_box(r, "AccentScreen", Vector3(0.0, 0.78, -0.14), Vector3(0.3, 0.16, 0.08), COL_AUTO_TOP.lightened(0.1), 0.3, Vector3(deg_to_rad(-14.0), 0.0, 0.0))
	_save(r, "retail/auto_checkout.tscn")

func _gen_walkway_pad() -> void:
	var r := _root("WalkwayPad")
	_box(r, "Body", Vector3(0.0, 0.02, 0.0), Vector3(0.82, 0.04, 0.82), COL_WALK_PAD)
	_save(r, "logistics/walkway_pad.tscn")

# ---- NPC 步行街地板 / 商场店铺 / 楼梯间 / 电梯 -------------------------------
# 步行街地板（retail/npc_walkway.tscn）：1×1 的薄地板砖（顶面 y≈0.05），浅色石面 + 中间一条深色导引带 +
# 两侧收边，专门表示顾客 / NPC 行走的区域；店铺摆在它两侧形成商业步行街。
func _gen_npc_walkway() -> void:
	var r := _root("NpcWalkway")
	r.set_meta("kind", "npc_floor")
	_box(r, "Body", Vector3(0.0, 0.02, 0.0), Vector3(0.94, 0.04, 0.94), COL_NPC_FLOOR)
	_box(r, "Runner", Vector3(0.0, 0.043, 0.0), Vector3(0.42, 0.008, 0.94), COL_NPC_FLOOR_RUNNER)
	_box(r, "Edge_N", Vector3(0.0, 0.043, -0.43), Vector3(0.94, 0.008, 0.05), COL_NPC_FLOOR_EDGE)
	_box(r, "Edge_S", Vector3(0.0, 0.043, 0.43), Vector3(0.94, 0.008, 0.05), COL_NPC_FLOOR_EDGE)
	_box(r, "Accent", Vector3(0.0, 0.05, 0.0), Vector3(0.18, 0.008, 0.18), COL_NPC_FLOOR_ACCENT)
	_save(r, "retail/npc_walkway.tscn")

# 商场店铺（4 种面积 / 形状，预制体文件名与 footprint 一一对应）：
#   - retail/shop.tscn          面包店 bakery      2×2 方块（4 格）
#   - retail/shop_toast.tscn    吐司小铺 toast_shop 1×2 窄长条（2 格）
#   - retail/shop_cake.tscn     蛋糕店 cake_shop    L 形（4 格，2 宽 3 深缺两角）
#   - retail/shop_dessert.tscn  甜品屋 dessert_shop 3×2 大店（6 格）
# 本地 +X 为店面正门（朝步行街），+Z 为朝向的右手方向；footprint 局部坐标 [side, depth]：
# 格子中心 = (-depth, 0, side)，depth 0 是紧邻步行街的前排，depth 越大越靠后（-X）。
# 生成规则：每格铺一块地板（Base*），footprint 外沿非临街边立墙（Body*），临街边放柜台（AccentCounter*）、
# 遮阳棚（AccentAwning*）、店招（AccentSign*）和商品陈列（Product_Bread* / Product_Cake*），
# 后侧外墙放一个进货口（InputPort）。配色 / 商品显隐由 shop_prefab.gd 的 configure(shop_id) 控制。
func _gen_shop() -> void:
	var defs: Array = [
		{"file": "retail/shop.tscn", "root": "Shop", "shop_id": "bakery",
			"fp": [[0, 0], [1, 0], [2, 0], [0, 1], [1, 1], [2, 1]]},
		{"file": "retail/shop_toast.tscn", "root": "ShopToast", "shop_id": "toast_shop",
			"fp": [[0, 0], [1, 0], [0, 1], [1, 1], [0, 2], [1, 2]]},
		{"file": "retail/shop_cake.tscn", "root": "ShopCake", "shop_id": "cake_shop",
			"fp": [[0, 0], [1, 0], [2, 0], [0, 1], [1, 1], [2, 1], [0, 2]]},
		{"file": "retail/shop_dessert.tscn", "root": "ShopDessert", "shop_id": "dessert_shop",
			"fp": [[0, 0], [1, 0], [2, 0], [3, 0], [0, 1], [1, 1], [2, 1], [3, 1]]},
	]
	for d in defs:
		_gen_shop_prefab(String(d["root"]), String(d["file"]), String(d["shop_id"]), d["fp"])

func _gen_shop_prefab(root_name: String, file_name: String, shop_id: String, fp_raw: Array) -> void:
	var r := _root(root_name, SHOP_PREFAB)
	r.set_meta("kind", "shop")
	r.set_meta("shop_id", shop_id)
	r.set("shop_id", shop_id)
	var fp: Array = []
	var member: Dictionary = {}
	for e in fp_raw:
		var p := Vector2i(int(e[0]), int(e[1]))
		fp.append(p)
		member[p] = true
	# 1) 每格地板
	var base_i := 0
	for p in fp:
		var pv: Vector2i = p
		var bname := "Base" if base_i == 0 else "Base_%d" % base_i
		_box(r, bname, Vector3(-float(pv.y), 0.025, float(pv.x)), Vector3(0.96, 0.05, 0.96), COL_SHOP_FLOOR)
		base_i += 1
	# 2) 外沿墙体（非临街边）；临街边记入 fronts
	var wall_i := 0
	var fronts: Array = []
	for p in fp:
		var pv2: Vector2i = p
		var cx := -float(pv2.y)
		var cz := float(pv2.x)
		# 后墙（depth+1 不在 footprint）
		if not member.has(Vector2i(pv2.x, pv2.y + 1)):
			var wname := "Body" if wall_i == 0 else "Body_%d" % wall_i
			_box(r, wname, Vector3(cx - 0.45, 0.78, cz), Vector3(0.10, 1.56, 0.92), COL_SHOP_BODY)
			wall_i += 1
		# 右侧墙（side+1 不在 footprint）
		if not member.has(Vector2i(pv2.x + 1, pv2.y)):
			var rname := "Body" if wall_i == 0 else "Body_%d" % wall_i
			_box(r, rname, Vector3(cx, 0.78, cz + 0.45), Vector3(0.92, 1.56, 0.10), COL_SHOP_BODY)
			wall_i += 1
		# 左侧墙（side-1 不在 footprint）
		if not member.has(Vector2i(pv2.x - 1, pv2.y)):
			var lname := "Body" if wall_i == 0 else "Body_%d" % wall_i
			_box(r, lname, Vector3(cx, 0.78, cz - 0.45), Vector3(0.92, 1.56, 0.10), COL_SHOP_BODY)
			wall_i += 1
		# 临街格（前方 depth-1 不在 footprint）
		if not member.has(Vector2i(pv2.x, pv2.y - 1)):
			fronts.append(pv2)
	fronts.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
		if a.y != b.y:
			return a.y < b.y
		return a.x < b.x
	)
	# 3) 临街柜台 / 遮阳棚 / 店招 / 商品陈列
	var fi := 0
	for p in fronts:
		var pv3: Vector2i = p
		var fx := -float(pv3.y)
		var fz := float(pv3.x)
		var suf := "" if fi == 0 else "_%d" % fi
		_box(r, "AccentCounter" + suf, Vector3(fx + 0.16, 0.20, fz), Vector3(0.30, 0.40, 0.68), COL_SHOP_ACCENT.darkened(0.12))
		_box(r, "CounterTop" + suf, Vector3(fx + 0.16, 0.405, fz), Vector3(0.36, 0.03, 0.72), COL_SHOP_ACCENT.lightened(0.16))
		_box(r, "DisplayTray" + suf, Vector3(fx + 0.12, 0.43, fz), Vector3(0.32, 0.02, 0.60), COL_SHOP_ACCENT.darkened(0.22))
		# 临街门头：柜台以上（y 1.08..1.56）补齐到天花板/上一层楼板底（1.56），与两侧墙体同高
		_box(r, "FrontHeader" + suf, Vector3(fx + 0.43, 1.32, fz), Vector3(0.12, 0.48, 0.92), COL_SHOP_BODY)
		_box(r, "AccentAwning" + suf, Vector3(fx + 0.40, 0.98, fz), Vector3(0.18, 0.14, 0.90), COL_SHOP_ACCENT, 0.06)
		_box(r, "AccentSign" + suf, Vector3(fx + 0.50, 1.32, fz), Vector3(0.04, 0.22, 0.72), COL_SHOP_ACCENT.lightened(0.18), 0.12)
		_box(r, "Product_Bread" + suf, Vector3(fx + 0.12, 0.48, fz + 0.18), Vector3(0.16, 0.10, 0.16), COL_BREAD)
		_box(r, "Product_Cake" + suf, Vector3(fx + 0.12, 0.49, fz - 0.18), Vector3(0.16, 0.12, 0.16), COL_CAKE)
		fi += 1
	# 4) 后侧一个进货口（选最靠后、side 居中的格子）
	var backs: Array = []
	for p in fp:
		var pv4: Vector2i = p
		if not member.has(Vector2i(pv4.x, pv4.y + 1)):
			backs.append(pv4)
	backs.sort_custom(func(a: Vector2i, b: Vector2i) -> bool:
		if a.y != b.y:
			return a.y > b.y
		return a.x < b.x
	)
	if not backs.is_empty():
		var max_depth: int = (backs[0] as Vector2i).y
		var deepest: Array = []
		for b in backs:
			if (b as Vector2i).y == max_depth:
				deepest.append(b)
		var pick: Vector2i = deepest[deepest.size() / 2]
		_box(r, "InputPort", Vector3(-float(pick.y) - 0.44, 0.18, float(pick.x)), Vector3(0.10, 0.30, 0.36), COL_SHOP_DARK)
	_save(r, file_name)

# 楼梯间（retail/stairs.tscn）：2×3 楼梯建筑（锚点为左上角格，footprint 向 +X 宽 2 格、向 +Z 深 3 格），
# 11 级台阶从 -Z 向 +Z 升高 + 顶部平台（顶面与上一层楼面齐平 = 层高 1.68）+ 两侧扶手墙。
# 上层楼板在楼梯 footprint 处被挖空（见 stairs_opening.tscn），平台正好补在洞口里与 2F 楼面无缝衔接。
const STAIRS_STEPS := 11
const STAIRS_STORY_HEIGHT := 1.68
func _gen_stairs() -> void:
	var r := _root("Stairs")
	r.set_meta("kind", "stairs")
	r.set_meta("footprint", "2x3")
	# footprint 范围：x ∈ [-0.5, 1.5]（宽 2），z ∈ [-0.5, 2.5]（深 3）；中心 (0.5, 1.0)
	# 台阶：11 级，每级深 0.24、升高 0.14（11×0.14 = 1.54），z 从 -0.45 到 2.19；
	# 顶部平台：z 2.19..2.47，顶面 y = 1.68（= 上一层楼面，楼板厚 0.12 的顶面），厚度 0.14。
	# 11 级台阶 + 顶部平台共 12 次升高：每级 1.68 / 12 = 0.14，第 11 级顶面 1.54，平台顶面 1.68。
	var rise := STAIRS_STORY_HEIGHT / float(STAIRS_STEPS + 1)  # 0.14
	var step_depth := 0.24
	var z0 := -0.45
	for i in STAIRS_STEPS:
		var z := z0 + step_depth * (float(i) + 0.5)
		var top := rise * float(i + 1)
		var y := top - rise * 0.5
		var col: Color = COL_STAIRS_STEP if i % 2 == 0 else COL_STAIRS_STEP_ALT
		_box(r, "Step_%d" % i, Vector3(0.5, y, z), Vector3(1.78, rise, step_depth), col)
	var landing_z0 := z0 + step_depth * float(STAIRS_STEPS)  # 2.19
	var landing_z1 := 2.47
	var landing_h := 0.14
	var landing_top := STAIRS_STORY_HEIGHT
	_box(r, "Landing", Vector3(0.5, landing_top - landing_h * 0.5, (landing_z0 + landing_z1) * 0.5), Vector3(1.78, landing_h, landing_z1 - landing_z0), COL_STAIRS_STEP.lightened(0.12))
	# 底座改成沿四周的细边框（不铺满整个 2×3 footprint）：叠到上一层时不会把下层楼梯井的楼板洞口盖住。
	_box(r, "Base_N", Vector3(0.5, 0.025, -0.44), Vector3(1.88, 0.05, 0.12), COL_STAIRS_FRAME)
	_box(r, "Base_S", Vector3(0.5, 0.025, 2.32), Vector3(1.88, 0.05, 0.12), COL_STAIRS_FRAME)
	_box(r, "Base_W", Vector3(-0.38, 0.025, 0.94), Vector3(0.12, 0.05, 2.64), COL_STAIRS_FRAME)
	_box(r, "Base_E", Vector3(1.38, 0.025, 0.94), Vector3(0.12, 0.05, 2.64), COL_STAIRS_FRAME)
	# 楼板厚度封边（y -0.12..0）：叠到上一层时，本层楼梯间正好位于下层楼梯挖出的楼板洞口里；
	# 楼板被 shader 挖洞后切口没有侧面，这圈挡板封住 0.12m 厚楼板边缘，避免从下层楼梯井看到一圈缝隙。
	_box(r, "Skirt_W", Vector3(-0.45, -0.06, 1.0), Vector3(0.10, 0.12, 3.0), COL_STAIRS_FRAME)
	_box(r, "Skirt_E", Vector3(1.45, -0.06, 1.0), Vector3(0.10, 0.12, 3.0), COL_STAIRS_FRAME)
	_box(r, "Skirt_N", Vector3(0.5, -0.06, -0.45), Vector3(2.0, 0.12, 0.10), COL_STAIRS_FRAME)
	_box(r, "Skirt_S", Vector3(0.5, -0.06, 2.45), Vector3(2.0, 0.12, 0.10), COL_STAIRS_FRAME)
	# 扶手墙：顶面高出 2F 楼面 0.30（1.98），底边贴地。
	_box(r, "Rail_L", Vector3(-0.47, 1.015, 1.0), Vector3(0.06, 1.93, 2.88), COL_STAIRS_FRAME.lightened(0.12))
	_box(r, "Rail_R", Vector3(1.47, 1.015, 1.0), Vector3(0.06, 1.93, 2.88), COL_STAIRS_FRAME.lightened(0.12))
	_save(r, "retail/stairs.tscn")

# 楼梯间在上一层的楼板开口（retail/stairs_opening.tscn）：只保留 2×3 洞口四周的细边框 + 北侧警示条 / 栏杆，
# 洞口内部不放任何遮挡网格——上层楼板由 belt_preview 的 floor_with_holes 材质真正挖空，可以透视看到下一层。
func _gen_stairs_opening() -> void:
	var r := _root("StairsOpening")
	r.set_meta("kind", "stairs_opening")
	r.set_meta("footprint", "2x3")
	# footprint 范围：x ∈ [-0.5, 1.5]（宽 2），z ∈ [-0.5, 2.5]（深 3）；中心 (0.5, 1.0)
	_box(r, "Rim_W", Vector3(-0.45, 0.025, 1.0), Vector3(0.10, 0.05, 2.94), COL_STAIRS_FRAME.lightened(0.08))
	_box(r, "Rim_E", Vector3(1.45, 0.025, 1.0), Vector3(0.10, 0.05, 2.94), COL_STAIRS_FRAME.lightened(0.08))
	_box(r, "Rim_N", Vector3(0.5, 0.025, -0.45), Vector3(1.80, 0.05, 0.10), COL_STAIRS_FRAME.lightened(0.08))
	_box(r, "Rim_S", Vector3(0.5, 0.025, 2.45), Vector3(1.80, 0.05, 0.10), COL_STAIRS_FRAME.lightened(0.08))
	_box(r, "AccentStrip", Vector3(0.5, 0.06, -0.42), Vector3(1.70, 0.02, 0.08), COL_STAIRS_ACCENT, 0.12)
	_box(r, "Rail_N", Vector3(0.5, 0.11, -0.44), Vector3(1.86, 0.14, 0.06), COL_STAIRS_FRAME.lightened(0.18))
	# 洞口侧边挡板（Skirt_*）：楼板 0.12 厚被挖洞后切口没有侧面，从下层楼梯井斜看会露出一圈 12cm 缝隙；
	# 在洞口四边加高 0.12（y -0.12..0）的封边条，把楼板厚度方向的缺口封住（上接本层开口框、下接下层扶手墙/门楣）。
	_box(r, "Skirt_W", Vector3(-0.45, -0.06, 1.0), Vector3(0.10, 0.12, 3.0), COL_STAIRS_FRAME)
	_box(r, "Skirt_E", Vector3(1.45, -0.06, 1.0), Vector3(0.10, 0.12, 3.0), COL_STAIRS_FRAME)
	_box(r, "Skirt_N", Vector3(0.5, -0.06, -0.45), Vector3(2.0, 0.12, 0.10), COL_STAIRS_FRAME)
	_box(r, "Skirt_S", Vector3(0.5, -0.06, 2.45), Vector3(2.0, 0.12, 0.10), COL_STAIRS_FRAME)
	_save(r, "retail/stairs_opening.tscn")

# 双跑（折返）楼梯间（retail/stairs_double.tscn）：4×3 建筑（锚点左上角格，footprint x∈[-0.5,3.5], z∈[-0.5,2.5]），
# 一个预制体里含两条错开并排的梯段：左跑从本地 -Z（前沿）升到 0.84 到后部中间平台，右跑从中间平台折返升到 1.68
# 回到前沿右侧顶部平台（与上一层楼面齐平）；四周与中间有 1.56 高墙体围挡（与商场墙同色），前沿留出入口/出口门洞 + 门楣。
# dir 与楼梯间一致：偶数 dir = 4 宽×3 深，奇数 dir = 3 宽×4 深；本地 -Z 为入口/出口朝外的一侧。
const STAIRS_DOUBLE_STEPS := 6
func _gen_stairs_double() -> void:
	var r := _root("StairsDouble")
	r.set_meta("kind", "stairs_double")
	r.set_meta("footprint", "4x3")
	# footprint：x ∈ [-0.5, 3.5]（宽 4），z ∈ [-0.5, 2.5]（深 3）；中心 (1.5, 1.0)
	var rise := STAIRS_STORY_HEIGHT * 0.5 / float(STAIRS_DOUBLE_STEPS)  # 每跑 0.84 / 6 = 0.14
	var step_depth := 0.30
	var z0 := -0.45
	var half_top := STAIRS_STORY_HEIGHT * 0.5  # 0.84
	var run_w := 1.76
	var run_l_x := 0.53
	var run_r_x := 2.47
	# 左跑：从 -Z 前沿往 +Z 后部升到中间平台（0.84）
	for i in STAIRS_DOUBLE_STEPS:
		var z := z0 + step_depth * (float(i) + 0.5)
		var top := rise * float(i + 1)
		var col: Color = COL_STAIRS_STEP if i % 2 == 0 else COL_STAIRS_STEP_ALT
		_box(r, "StepA_%d" % i, Vector3(run_l_x, top - rise * 0.5, z), Vector3(run_w, rise, step_depth), col)
	# 后部中间平台（横跨两跑，顶面 0.84），z 1.35..2.45
	_box(r, "Landing_Mid", Vector3(1.5, half_top - 0.07, 1.90), Vector3(3.76, 0.14, 1.10), COL_STAIRS_STEP.lightened(0.08))
	# 右跑：从后部中间平台折返向 -Z 前沿升到上一层（0.84 → 1.68）
	for j in STAIRS_DOUBLE_STEPS - 1:
		var z2 := 1.20 - float(j) * step_depth
		var top2 := half_top + rise * float(j + 1)
		var col2: Color = COL_STAIRS_STEP if j % 2 == 0 else COL_STAIRS_STEP_ALT
		_box(r, "StepB_%d" % j, Vector3(run_r_x, top2 - rise * 0.5, z2), Vector3(run_w, rise, step_depth), col2)
	# 顶部平台：前沿右侧，顶面 1.68（与上一层楼面齐平），z -0.45..-0.15
	_box(r, "Landing_Top", Vector3(run_r_x, STAIRS_STORY_HEIGHT - 0.07, -0.30), Vector3(run_w, 0.14, step_depth), COL_STAIRS_STEP.lightened(0.12))
	# 底座改成沿四周的细边框（不铺满整个 4×3 footprint）：叠到上一层时不会把下层楼梯井的楼板洞口盖住
	# （之前整块 3.94×2.94 底板铺在上一层，会把洞口封成“天花板”）。
	_box(r, "Base_N", Vector3(1.5, 0.025, -0.44), Vector3(3.76, 0.05, 0.12), COL_STAIRS_FRAME)
	_box(r, "Base_S", Vector3(1.5, 0.025, 2.32), Vector3(3.76, 0.05, 0.12), COL_STAIRS_FRAME)
	_box(r, "Base_W", Vector3(-0.32, 0.025, 0.94), Vector3(0.12, 0.05, 2.64), COL_STAIRS_FRAME)
	_box(r, "Base_E", Vector3(3.32, 0.025, 0.94), Vector3(0.12, 0.05, 2.64), COL_STAIRS_FRAME)
	# 楼板厚度封边（y -0.12..0）：叠到上一层时本层楼梯间正好落在下层楼梯的楼板洞口里，封住被挖洞楼板缺失的切口侧面。
	_box(r, "Skirt_W", Vector3(-0.44, -0.06, 1.0), Vector3(0.12, 0.12, 3.0), COL_STAIRS_FRAME)
	_box(r, "Skirt_E", Vector3(3.44, -0.06, 1.0), Vector3(0.12, 0.12, 3.0), COL_STAIRS_FRAME)
	_box(r, "Skirt_N", Vector3(1.5, -0.06, -0.44), Vector3(4.0, 0.12, 0.12), COL_STAIRS_FRAME)
	_box(r, "Skirt_S", Vector3(1.5, -0.06, 2.44), Vector3(4.0, 0.12, 0.12), COL_STAIRS_FRAME)
	# 入口/顶部平台前沿的警示条
	_box(r, "AccentEntry", Vector3(run_l_x, 0.062, -0.42), Vector3(1.66, 0.02, 0.08), COL_STAIRS_ACCENT, 0.12)
	_box(r, "AccentTopEdge", Vector3(run_r_x, STAIRS_STORY_HEIGHT + 0.01, -0.42), Vector3(1.66, 0.02, 0.08), COL_STAIRS_ACCENT, 0.12)
	# 围挡墙体（与商场墙同高 1.56）：西 / 东 / 南（后）三面 + 中间隔墙（分隔两跑，一直到前沿）+ 前沿门洞上方门楣
	var wh_body := 1.46
	var wh_top := 0.10
	_box(r, "Wall_W", Vector3(-0.44, wh_body * 0.5, 1.0), Vector3(0.12, wh_body, 2.94), COL_WALL_BODY)
	_box(r, "Wall_W_Top", Vector3(-0.44, 1.51, 1.0), Vector3(0.18, wh_top, 2.94), COL_WALL_TOP)
	_box(r, "Wall_E", Vector3(3.44, wh_body * 0.5, 1.0), Vector3(0.12, wh_body, 2.94), COL_WALL_BODY)
	_box(r, "Wall_E_Top", Vector3(3.44, 1.51, 1.0), Vector3(0.18, wh_top, 2.94), COL_WALL_TOP)
	_box(r, "Wall_S", Vector3(1.5, wh_body * 0.5, 2.44), Vector3(3.94, wh_body, 0.12), COL_WALL_BODY)
	_box(r, "Wall_S_Top", Vector3(1.5, 1.51, 2.44), Vector3(3.94, wh_top, 0.18), COL_WALL_TOP)
	_box(r, "Divider", Vector3(1.5, wh_body * 0.5, 0.455), Vector3(0.12, wh_body, 1.79), COL_WALL_BODY)
	_box(r, "Divider_Top", Vector3(1.5, 1.51, 0.455), Vector3(0.18, wh_top, 1.79), COL_WALL_TOP)
	_box(r, "Lintel_L", Vector3(run_l_x, 1.44, -0.44), Vector3(1.82, 0.24, 0.12), COL_WALL_BODY)
	_box(r, "Lintel_L_Top", Vector3(run_l_x, 1.53, -0.44), Vector3(1.82, 0.06, 0.18), COL_WALL_TOP)
	_box(r, "Lintel_R", Vector3(run_r_x, 1.44, -0.44), Vector3(1.82, 0.24, 0.12), COL_WALL_BODY)
	_box(r, "Lintel_R_Top", Vector3(run_r_x, 1.53, -0.44), Vector3(1.82, 0.06, 0.18), COL_WALL_TOP)
	_save(r, "retail/stairs_double.tscn")

# 双跑楼梯间在上一层的楼板开口（retail/stairs_double_opening.tscn）：4×3 洞口四周细边框 + 北侧警示条 / 栏杆（无遮挡网格）。
func _gen_stairs_double_opening() -> void:
	var r := _root("StairsDoubleOpening")
	r.set_meta("kind", "stairs_double_opening")
	r.set_meta("footprint", "4x3")
	_box(r, "Rim_W", Vector3(-0.45, 0.025, 1.0), Vector3(0.10, 0.05, 2.94), COL_STAIRS_FRAME.lightened(0.08))
	_box(r, "Rim_E", Vector3(3.45, 0.025, 1.0), Vector3(0.10, 0.05, 2.94), COL_STAIRS_FRAME.lightened(0.08))
	_box(r, "Rim_N", Vector3(1.5, 0.025, -0.45), Vector3(3.80, 0.05, 0.10), COL_STAIRS_FRAME.lightened(0.08))
	_box(r, "Rim_S", Vector3(1.5, 0.025, 2.45), Vector3(3.80, 0.05, 0.10), COL_STAIRS_FRAME.lightened(0.08))
	_box(r, "AccentStrip", Vector3(1.5, 0.06, -0.42), Vector3(3.70, 0.02, 0.08), COL_STAIRS_ACCENT, 0.12)
	_box(r, "Rail_N", Vector3(1.5, 0.11, -0.44), Vector3(3.86, 0.14, 0.06), COL_STAIRS_FRAME.lightened(0.18))
	# 洞口侧边挡板（Skirt_*）：封住 0.12 厚楼板挖洞后缺失的侧面（y -0.12..0），避免从下层楼梯井看到一圈缝隙。
	_box(r, "Skirt_W", Vector3(-0.44, -0.06, 1.0), Vector3(0.12, 0.12, 3.0), COL_STAIRS_FRAME)
	_box(r, "Skirt_E", Vector3(3.44, -0.06, 1.0), Vector3(0.12, 0.12, 3.0), COL_STAIRS_FRAME)
	_box(r, "Skirt_N", Vector3(1.5, -0.06, -0.44), Vector3(4.0, 0.12, 0.12), COL_STAIRS_FRAME)
	_box(r, "Skirt_S", Vector3(1.5, -0.06, 2.44), Vector3(4.0, 0.12, 0.12), COL_STAIRS_FRAME)
	_save(r, "retail/stairs_double_opening.tscn")

# 电梯井（retail/elevator_shaft.tscn）：2×3 竖井每层的一段（锚点左上角格，footprint x∈[-0.5,1.5], z∈[-0.5,2.5]）。
# 井道三面壁（西/东/南）+ 四角柱 + 北侧门楣，高 1.56 与商场墙柱齐平；底座只留四周细边框（不铺满洞口，
# 2F 及以上楼板在井道 footprint 处挖洞形成连续竖井）；Skirt_* 封住 0.12 厚楼板挖洞后的切口侧面。
# 电梯轿厢是单独的预制体 retail/elevator_car.tscn（每个井道只有一个，由 belt_preview 控制上下移动）。
func _gen_elevator_shaft() -> void:
	var r := _root("ElevatorShaft")
	r.set_meta("kind", "elevator_shaft")
	r.set_meta("footprint", "2x3")
	# footprint 范围：x ∈ [-0.5, 1.5]（宽 2），z ∈ [-0.5, 2.5]（深 3）；中心 (0.5, 1.0)
	var wall_col := COL_ELEVATOR_FRAME.darkened(0.12)
	# 井道三面壁（西/东/南）+ 四角柱，高度 1.56 与商场墙柱齐平 → 每层同位置叠起来就是竖贯全楼的井道
	_box(r, "Wall_W", Vector3(-0.46, 0.78, 1.0), Vector3(0.08, 1.56, 2.80), wall_col)
	_box(r, "Wall_E", Vector3(1.46, 0.78, 1.0), Vector3(0.08, 1.56, 2.80), wall_col)
	_box(r, "Wall_S", Vector3(0.5, 0.78, 2.46), Vector3(1.84, 1.56, 0.08), wall_col)
	for sx in [-1.0, 1.0]:
		for sz in [-1.0, 1.0]:
			var nm := "Post_%s%s" % ["N" if sz < 0.0 else "S", "W" if sx < 0.0 else "E"]
			_box(r, nm, Vector3(0.5 + sx * 0.94, 0.78, 1.0 + sz * 1.44), Vector3(0.12, 1.56, 0.12), COL_ELEVATOR_FRAME.lightened(0.12))
	# 北侧（本地 -Z）门洞上方门楣，顶到墙顶 1.56（与上一层井道/楼板底无缝衔接）
	_box(r, "Lintel_N", Vector3(0.5, 1.44, -0.44), Vector3(1.52, 0.24, 0.12), COL_ELEVATOR_FRAME.lightened(0.12))
	# 底座只留四周细边框（不铺满 2×3 footprint，避免上层井道封住楼板洞口）
	_box(r, "Base_N", Vector3(0.5, 0.025, -0.44), Vector3(1.84, 0.05, 0.12), COL_ELEVATOR_DARK)
	_box(r, "Base_S", Vector3(0.5, 0.025, 2.32), Vector3(1.84, 0.05, 0.12), COL_ELEVATOR_DARK)
	_box(r, "Base_W", Vector3(-0.36, 0.025, 0.94), Vector3(0.12, 0.05, 2.64), COL_ELEVATOR_DARK)
	_box(r, "Base_E", Vector3(1.36, 0.025, 0.94), Vector3(0.12, 0.05, 2.64), COL_ELEVATOR_DARK)
	# 楼板厚度封边（y -0.12..0）：封住被挖洞楼板缺失的切口侧面
	_box(r, "Skirt_W", Vector3(-0.44, -0.06, 1.0), Vector3(0.12, 0.12, 3.0), COL_ELEVATOR_FRAME.darkened(0.12))
	_box(r, "Skirt_E", Vector3(1.44, -0.06, 1.0), Vector3(0.12, 0.12, 3.0), COL_ELEVATOR_FRAME.darkened(0.12))
	_box(r, "Skirt_N", Vector3(0.5, -0.06, -0.44), Vector3(2.0, 0.12, 0.12), COL_ELEVATOR_FRAME.darkened(0.12))
	_box(r, "Skirt_S", Vector3(0.5, -0.06, 2.44), Vector3(2.0, 0.12, 0.12), COL_ELEVATOR_FRAME.darkened(0.12))
	_save(r, "retail/elevator_shaft.tscn")

# 电梯轿厢（retail/elevator_car.tscn）：单个轿厢（青色箱体 + 顶盖 + 顶部指示灯 + 北侧发光双开门 + 门缝）。
# 坐标与竖井一致（本地 footprint x∈[-0.5,1.5], z∈[-0.5,2.5]），由 belt_preview 每个井道只生成一个并上下移动。
func _gen_elevator_car() -> void:
	var r := _root("ElevatorCar")
	r.set_meta("kind", "elevator_car")
	r.set_meta("footprint", "2x3")
	_box(r, "Body", Vector3(0.5, 0.58, 1.0), Vector3(1.24, 1.12, 2.12), COL_ELEVATOR_BODY)
	_box(r, "AccentTop", Vector3(0.5, 1.17, 1.0), Vector3(1.36, 0.06, 2.24), COL_ELEVATOR_ACCENT, 0.10)
	_box(r, "AccentLamp", Vector3(0.5, 1.25, 1.0), Vector3(0.30, 0.08, 0.30), COL_ELEVATOR_ACCENT.lightened(0.2), 0.30)
	# 北侧（本地 -Z）双开门：发光门板 + 中缝
	_box(r, "AccentDoorN", Vector3(0.5, 0.62, -0.44), Vector3(1.20, 1.16, 0.06), COL_ELEVATOR_ACCENT, 0.08)
	_box(r, "DoorSeam", Vector3(0.5, 0.62, -0.475), Vector3(0.04, 1.16, 0.02), COL_ELEVATOR_DARK)
	_save(r, "retail/elevator_car.tscn")

# 电梯机房（retail/elevator_machine_room.tscn）：楼顶电梯井顶部的吊索机房小房间，2×3 footprint（与电梯井一致，随电梯朝向旋转）。
# 整块地面板封住屋顶洞口（顶面 0.05）；三面墙 + 前侧门洞/门楣（门楣底 0.90，第一人称小人可进入），墙高 1.30；
# 顶部屋面板 1.30..1.40；房间内有曳引机、曳引轮/绳鼓、控制柜；Skirt_* 封住 0.12 屋顶板厚度切口。
func _gen_elevator_machine_room() -> void:
	var r := _root("ElevatorMachineRoom")
	r.set_meta("kind", "elevator_machine_room")
	r.set_meta("footprint", "2x3")
	# footprint 范围：x ∈ [-0.5, 1.5]（宽 2），z ∈ [-0.5, 2.5]（深 3）
	_box(r, "Floor", Vector3(0.5, 0.025, 1.0), Vector3(1.94, 0.05, 2.94), COL_ELEVATOR_DARK)
	var wall_col := COL_WALL_BODY
	# 三面墙（西/东/南）+ 四角柱，高 1.30（屋顶小房间，比商场层高低）
	_box(r, "Wall_W", Vector3(-0.46, 0.70, 1.0), Vector3(0.08, 1.30, 2.80), wall_col)
	_box(r, "Wall_E", Vector3(1.46, 0.70, 1.0), Vector3(0.08, 1.30, 2.80), wall_col)
	_box(r, "Wall_S", Vector3(0.5, 0.70, 2.46), Vector3(1.84, 1.30, 0.08), wall_col)
	for sx in [-1.0, 1.0]:
		for sz in [-1.0, 1.0]:
			var nm := "Post_%s%s" % ["N" if sz < 0.0 else "S", "W" if sx < 0.0 else "E"]
			_box(r, nm, Vector3(0.5 + sx * 0.94, 0.70, 1.0 + sz * 1.44), Vector3(0.12, 1.30, 0.12), COL_WALL_TOP)
	# 前侧（本地 -Z）门楣：底 0.90（第一人称小人可穿过门洞）+ 顶部屋面板
	_box(r, "Lintel_N", Vector3(0.5, 1.10, -0.44), Vector3(1.52, 0.40, 0.12), wall_col)
	_box(r, "Roof", Vector3(0.5, 1.35, 1.0), Vector3(2.0, 0.10, 3.0), COL_ELEVATOR_FRAME.lightened(0.05))
	# 内部吊索设备：曳引机（青色机座）+ 曳引轮/绳鼓（黄色横置圆柱）+ 控制柜
	_box(r, "HoistMotor", Vector3(0.5, 0.28, 1.75), Vector3(0.70, 0.46, 0.55), COL_ELEVATOR_BODY)
	_box(r, "MotorTop", Vector3(0.5, 0.54, 1.75), Vector3(0.50, 0.08, 0.40), COL_ELEVATOR_ACCENT, 0.10)
	var drum := _cylinder(r, "HoistDrum", Vector3(0.5, 0.50, 2.05), Vector3(0.85, 0.42, 0.85), COL_STAIRS_ACCENT, 0.10)
	drum.rotation = Vector3(PI * 0.5, 0.0, 0.0)
	_box(r, "ControlBox", Vector3(-0.15, 0.75, 1.25), Vector3(0.18, 0.55, 0.40), COL_ELEVATOR_DARK)
	_box(r, "ControlLight", Vector3(-0.045, 0.92, 1.25), Vector3(0.02, 0.08, 0.12), COL_ELEVATOR_ACCENT, 0.5)
	# 楼板厚度封边（y -0.12..0）：封住屋顶板挖洞后的切口侧面
	_box(r, "Skirt_W", Vector3(-0.44, -0.06, 1.0), Vector3(0.12, 0.12, 3.0), COL_ELEVATOR_FRAME.darkened(0.12))
	_box(r, "Skirt_E", Vector3(1.44, -0.06, 1.0), Vector3(0.12, 0.12, 3.0), COL_ELEVATOR_FRAME.darkened(0.12))
	_box(r, "Skirt_N", Vector3(0.5, -0.06, -0.44), Vector3(2.0, 0.12, 0.12), COL_ELEVATOR_FRAME.darkened(0.12))
	_box(r, "Skirt_S", Vector3(0.5, -0.06, 2.44), Vector3(2.0, 0.12, 0.12), COL_ELEVATOR_FRAME.darkened(0.12))
	_save(r, "retail/elevator_machine_room.tscn")

# 行为树 AI NPC 外观（retail/ai_npc.tscn）：唯一的 NPC 顾客外观；根节点原点在脚底，面向本地 -Z；橙黄色系。
func _gen_ai_npc() -> void:
	var r := _root("AiNpc")
	r.set_meta("kind", "ai_npc")
	var c_orange := Color(1.0, 0.52, 0.12)
	var c_hat_blue := Color(0.08, 0.50, 0.98)
	var c_dark := Color(0.16, 0.17, 0.22)
	# 头部用冷白色、帽子用亮蓝色，和米黄色步行街地板明显区分开
	var c_head := Color(0.94, 0.97, 1.0)
	_box(r, "Leg_L", Vector3(-0.07, 0.08, 0.0), Vector3(0.09, 0.16, 0.10), c_dark)
	_box(r, "Leg_R", Vector3(0.07, 0.08, 0.0), Vector3(0.09, 0.16, 0.10), c_dark)
	_box(r, "Body", Vector3(0.0, 0.29, 0.0), Vector3(0.26, 0.26, 0.18), c_orange)
	_box(r, "Belt", Vector3(0.0, 0.19, 0.0), Vector3(0.27, 0.035, 0.19), c_dark)
	_box(r, "Head", Vector3(0.0, 0.51, 0.0), Vector3(0.20, 0.18, 0.18), c_head)
	_box(r, "Eye_L", Vector3(-0.045, 0.525, -0.095), Vector3(0.035, 0.04, 0.02), c_dark)
	_box(r, "Eye_R", Vector3(0.045, 0.525, -0.095), Vector3(0.035, 0.04, 0.02), c_dark)
	_box(r, "Hat", Vector3(0.0, 0.625, 0.0), Vector3(0.26, 0.06, 0.24), c_hat_blue, 0.16)
	_box(r, "HatBrim", Vector3(0.0, 0.60, -0.13), Vector3(0.24, 0.025, 0.08), c_hat_blue.darkened(0.22))
	_box(r, "Bag", Vector3(0.17, 0.28, 0.04), Vector3(0.09, 0.18, 0.14), Color(0.30, 0.62, 0.42))
	_save(r, "retail/ai_npc.tscn")

# 调试小人（retail/debug_walker.tscn）：第一人称调试预制体（进入模式时模型隐藏，镜头放在眼睛高度）。
# 根节点挂 src/view/debug_walker.gd；子节点 Model 是分件角色网格（可保留作第三人称/预览），WalkCamera 为相机（top_level）。
# 尺寸：脚底 y=0，头顶约 0.79，天线顶约 0.87；碰撞圆柱由脚本参数给出（半径 0.17、高 0.82）。
func _gen_debug_walker() -> void:
	var r := _root("DebugWalker", DEBUG_WALKER_SCRIPT)
	r.set_meta("kind", "debug_walker")
	r.set_meta("height", 0.82)
	var model := Node3D.new()
	model.name = "Model"
	r.add_child(model)
	# 腿（枢轴在髋部，网格向下挂）
	var leg_l := Node3D.new()
	leg_l.name = "Leg_L"
	leg_l.position = Vector3(-0.10, 0.26, 0.0)
	model.add_child(leg_l)
	_box(leg_l, "Mesh", Vector3(0.0, -0.13, 0.0), Vector3(0.14, 0.26, 0.16), COL_DEBUG_DARK)
	_box(leg_l, "Boot", Vector3(0.0, -0.235, -0.03), Vector3(0.15, 0.05, 0.21), COL_DEBUG_ACCENT)
	var leg_r := Node3D.new()
	leg_r.name = "Leg_R"
	leg_r.position = Vector3(0.10, 0.26, 0.0)
	model.add_child(leg_r)
	_box(leg_r, "Mesh", Vector3(0.0, -0.13, 0.0), Vector3(0.14, 0.26, 0.16), COL_DEBUG_DARK)
	_box(leg_r, "Boot", Vector3(0.0, -0.235, -0.03), Vector3(0.15, 0.05, 0.21), COL_DEBUG_ACCENT)
	# 躯干 + 反光条 + 腰带 + 背包
	_box(model, "Torso", Vector3(0.0, 0.39, 0.0), Vector3(0.36, 0.26, 0.24), COL_DEBUG_ORANGE)
	_box(model, "VestStripe", Vector3(0.0, 0.43, 0.0), Vector3(0.37, 0.055, 0.25), COL_DEBUG_ACCENT, 0.12)
	_box(model, "Belt", Vector3(0.0, 0.285, 0.0), Vector3(0.375, 0.035, 0.255), COL_DEBUG_DARK)
	_box(model, "Backpack", Vector3(0.0, 0.40, 0.17), Vector3(0.24, 0.22, 0.12), COL_DEBUG_PACK)
	_box(model, "PackLight", Vector3(0.0, 0.475, 0.232), Vector3(0.12, 0.04, 0.02), COL_DEBUG_VISOR, 0.5)
	# 手臂（枢轴在肩部）
	var arm_l := Node3D.new()
	arm_l.name = "Arm_L"
	arm_l.position = Vector3(-0.23, 0.49, 0.0)
	model.add_child(arm_l)
	_box(arm_l, "Mesh", Vector3(0.0, -0.12, 0.0), Vector3(0.10, 0.24, 0.12), COL_DEBUG_ORANGE.darkened(0.12))
	_box(arm_l, "Hand", Vector3(0.0, -0.25, 0.0), Vector3(0.11, 0.06, 0.13), COL_DEBUG_HELMET)
	var arm_r := Node3D.new()
	arm_r.name = "Arm_R"
	arm_r.position = Vector3(0.23, 0.49, 0.0)
	model.add_child(arm_r)
	_box(arm_r, "Mesh", Vector3(0.0, -0.12, 0.0), Vector3(0.10, 0.24, 0.12), COL_DEBUG_ORANGE.darkened(0.12))
	_box(arm_r, "Hand", Vector3(0.0, -0.25, 0.0), Vector3(0.11, 0.06, 0.13), COL_DEBUG_HELMET)
	# 头 + 护目镜 + 安全帽 + 头灯 + 天线（正面朝本地 -Z）
	_box(model, "Head", Vector3(0.0, 0.63, 0.0), Vector3(0.28, 0.20, 0.24), COL_DEBUG_HELMET)
	_box(model, "Visor", Vector3(0.0, 0.64, -0.125), Vector3(0.20, 0.07, 0.03), COL_DEBUG_VISOR, 0.7)
	_box(model, "Helmet", Vector3(0.0, 0.755, 0.0), Vector3(0.32, 0.07, 0.29), COL_DEBUG_ACCENT)
	_box(model, "HelmetLamp", Vector3(0.0, 0.755, -0.15), Vector3(0.09, 0.045, 0.03), COL_DEBUG_VISOR, 0.8)
	_box(model, "Antenna", Vector3(0.11, 0.80, 0.05), Vector3(0.025, 0.07, 0.025), COL_DEBUG_DARK)
	_box(model, "AntennaTip", Vector3(0.11, 0.85, 0.05), Vector3(0.045, 0.045, 0.045), COL_DEBUG_VISOR, 0.9)
	# 第一人称调试相机（脚本直接设置世界变换，top_level 使其不受角色/父节点变换影响）
	var cam := Camera3D.new()
	cam.name = "WalkCamera"
	cam.fov = 70.0
	cam.near = 0.05
	cam.far = 800.0
	cam.current = false
	cam.top_level = true
	r.add_child(cam)
	_save(r, "retail/debug_walker.tscn")

func _gen_hover_demolish() -> void:
	var r := _root("HoverDemolish")
	var col: Color = Color(1.0, 0.24, 0.22)
	_box(r, "Body", Vector3(0.0, 0.42, 0.0), Vector3(0.92, 0.84, 0.92), col)
	_box(r, "Accent", Vector3(0.0, 0.87, 0.0), Vector3(0.92, 0.06, 0.92), col.lightened(0.45))
	_save(r, "logistics/hover_demolish.tscn")

## 选中建筑的高亮框（每格一个）：半透明金色薄板 + 顶部亮边，贴地显示，不投影。
func _gen_select_highlight() -> void:
	var r := _root("SelectHighlight")
	var col: Color = Color(1.0, 0.80, 0.30, 0.55)
	_box(r, "Body", Vector3(0.0, 0.04, 0.0), Vector3(0.94, 0.06, 0.94), col)
	_box(r, "Accent", Vector3(0.0, 0.08, 0.0), Vector3(0.94, 0.03, 0.94), Color(1.0, 0.88, 0.45, 0.85))
	_save(r, "logistics/select_highlight.tscn")

func _gen_item() -> void:
	var mi := MeshInstance3D.new()
	mi.name = "Item"
	var mesh := BoxMesh.new()
	mesh.size = Vector3(0.2, 0.16, 0.2)
	mi.mesh = mesh
	mi.material_override = _mat(ITEM_DEFAULT_COLOR, 0.20)
	_save(mi, "logistics/item.tscn")

func _gen_customer() -> void:
	var mi := MeshInstance3D.new()
	mi.name = "Customer"
	var mesh := SphereMesh.new()
	mesh.radius = 0.2
	mesh.height = 0.42
	mesh.radial_segments = 16
	mesh.rings = 8
	mi.mesh = mesh
	mi.material_override = _mat(CUSTOMER_DEFAULT_COLOR, 0.30)
	_save(mi, "retail/customer.tscn")

func _gen_machine_bar() -> void:
	var r := _root("MachineBar", "")
	_box(r, "Bg", Vector3.ZERO, Vector3(0.62, 0.055, 0.10), COL_BAR_BG)
	_box(r, "Fill", Vector3.ZERO, Vector3(1.0, 0.07, 0.14), STATE_DEFAULT_COLOR, 1.0)
	_save(r, "logistics/machine_bar.tscn")

func _gen_stock_block() -> void:
	var mi := MeshInstance3D.new()
	mi.name = "StockBlock"
	var mesh := BoxMesh.new()
	mesh.size = Vector3(0.24, 0.15, 0.24)
	mi.mesh = mesh
	mi.material_override = _mat(SHELF_STOCK_DEFAULT_COLOR, 0.25)
	_save(mi, "logistics/stock_block.tscn")

## 初始楼层底座（res://src/prefabs/floor/floor_base.tscn）：楼板 + 初始楼层的整片地砖（每格一块 tile_base 预制体），
## 预先摆在静态层里，在编辑器里直接能看到地板和初始大楼大小；运行时尺寸一致就直接复用，不再运行时生成。
## 尺寸与 balance.json 的 starting_floor_w / starting_floor_h 保持一致（改平衡数值后重新生成即可）。
func _gen_floor_base() -> void:
	var size := _starting_floor_size()
	var w: int = size.x
	var h: int = size.y
	var root := Node3D.new()
	root.name = "FloorBase"
	root.set_meta("floor", 0)
	root.set_meta("grid_w", w)
	root.set_meta("grid_h", h)

	var slab_scene = load("res://src/prefabs/floor/slab.tscn")
	var slab = slab_scene.instantiate() as Node3D
	slab.name = "Slab"
	slab.position = Vector3(0.0, -0.17, 0.0)
	slab.scale = Vector3(float(w) + 0.5, 0.12, float(h) + 0.5)
	root.add_child(slab)

	var tile_scene = load("res://src/prefabs/floor/tile_base.tscn")
	var tiles := Node3D.new()
	tiles.name = "Tiles"
	root.add_child(tiles)
	for y in h:
		for x in w:
			var t = tile_scene.instantiate() as Node3D
			t.name = "Tile_%d_%d" % [x, y]
			t.position = Vector3(float(x) - float(w) / 2.0 + 0.5, -0.05, float(y) - float(h) / 2.0 + 0.5)
			tiles.add_child(t)
	_save(root, "floor/floor_base.tscn")

func _starting_floor_size() -> Vector2i:
	var w := 12
	var h := 8
	var f := FileAccess.open("res://src/data/balance.json", FileAccess.READ)
	if f != null:
		var data = JSON.parse_string(f.get_as_text())
		if data is Dictionary:
			var bal = (data as Dictionary).get("balance", data)
			if bal is Dictionary:
				w = int(bal.get("starting_floor_w", w))
				h = int(bal.get("starting_floor_h", h))
	if w <= 0:
		w = 12
	if h <= 0:
		h = 8
	return Vector2i(w, h)

## 3D 视图场景骨架（src/view/prototype_view.tscn）：相机、太阳、环境、预建地板、静态/动态根节点都摆在场景里，
## 编辑器打开 main.tscn 即可看到灯光下的整层地板；prototype_view.gd 运行时优先复用这些节点。
func _gen_prototype_view() -> void:
	var root := Node3D.new()
	root.name = "PrototypeView"
	var view_script = load("res://src/view/prototype_view.gd")
	root.set_script(view_script)
	var cm: Dictionary = view_script.get_script_constant_map() if view_script != null else {}

	# 相机：透视正俯视，与 prototype_view.gd 的 CAM_HEIGHT_DEFAULT / CAM_FOV / CAM_BASIS_TOP_DOWN 保持一致。
	var cam_height: float = cm.get("CAM_HEIGHT_DEFAULT", 16.0)
	var cam_fov: float = cm.get("CAM_FOV", 50.0)
	var cam_b: Basis = cm.get("CAM_BASIS_TOP_DOWN", Basis(Vector3(1, 0, 0), Vector3(0, 0, -1), Vector3(0, 1, 0)))
	var cam := Camera3D.new()
	cam.name = "TopDownCamera"
	cam.projection = Camera3D.PROJECTION_PERSPECTIVE
	cam.fov = cam_fov
	cam.near = 0.1
	cam.far = 200.0
	cam.current = true
	cam.transform = Transform3D(cam_b.orthonormalized(), Vector3(0.0, cam_height, 0.0))
	root.add_child(cam)

	# 平行光：场景里预建为白班（DAY）参数，方便编辑器里直接看到受光效果；
	# 运行时会按 S10 昼夜阶段在 DAY / NIGHT 两组参数之间平滑过渡（数值见 prototype_view.gd）。
	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.rotation_degrees = Vector3(-52.0, -38.0, 0.0)
	sun.light_color = cm.get("DAY_SUN", Color(1.0, 0.93, 0.80))
	sun.light_energy = float(cm.get("DAY_SUN_E", 1.25))
	sun.shadow_enabled = true
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	sun.directional_shadow_max_distance = 60.0
	sun.shadow_opacity = 0.5
	root.add_child(sun)

	# 环境：背景色 + 颜色环境光（同样预建为白班参数）。
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = cm.get("DAY_BG", Color(0.76, 0.87, 0.94))
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = cm.get("DAY_AMB", Color(1.0, 0.95, 0.88))
	env.ambient_light_energy = float(cm.get("DAY_AMB_E", 0.95))
	env.ambient_light_sky_contribution = 0.0
	env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	var we := WorldEnvironment.new()
	we.name = "WorldEnvironment"
	we.environment = env
	root.add_child(we)

	# 根节点：静态几何体（内含预建的初始楼层底座 FloorBase）/ 悬停预览 / 动态实体对象池。
	var static_root := Node3D.new()
	static_root.name = "StaticFloor"
	root.add_child(static_root)
	var floor_scene = load("res://src/prefabs/floor/floor_base.tscn")
	if floor_scene is PackedScene:
		var fb = (floor_scene as PackedScene).instantiate()
		fb.name = "FloorBase"
		static_root.add_child(fb)
	var hover := Node3D.new()
	hover.name = "HoverPreview"
	hover.visible = false
	root.add_child(hover)
	var dyn := Node3D.new()
	dyn.name = "DynamicEntities"
	root.add_child(dyn)
	for pool_name in ["ItemPool", "CustomerPool", "MachineBarPool", "ShelfStockPool"]:
		var pool := Node3D.new()
		pool.name = pool_name
		dyn.add_child(pool)

	_save_to(root, "res://src/view/prototype_view.tscn")

# ---------------------------------------------------------------------------
# 构造辅助
# ---------------------------------------------------------------------------

func _mat(color: Color, emission: float = 0.0) -> StandardMaterial3D:
	var key := "%d:%d" % [color.to_rgba32(), int(round(emission * 100.0))]
	if _mats.has(key):
		return _mats[key]
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = 0.82
	m.metallic = 0.0
	if emission > 0.0:
		m.emission_enabled = true
		m.emission = color
		m.emission_energy_multiplier = emission
	_mats[key] = m
	return m

func _root(node_name: String, script_path: String = PREFAB_BASE) -> Node3D:
	var root := Node3D.new()
	root.name = node_name
	if script_path != "":
		root.set_script(load(script_path))
	return root

func _box(parent: Node3D, node_name: String, pos: Vector3, size: Vector3, color: Color, emission: float = 0.0, rot: Vector3 = Vector3.ZERO) -> MeshInstance3D:
	var mesh := BoxMesh.new()
	mesh.size = size
	var mi := MeshInstance3D.new()
	mi.name = node_name
	mi.mesh = mesh
	mi.material_override = _mat(color, emission)
	mi.position = pos
	mi.rotation = rot
	parent.add_child(mi)
	return mi

func _cone(parent: Node3D, node_name: String, pos: Vector3, color: Color, emission: float = 0.0) -> MeshInstance3D:
	var mesh := CylinderMesh.new()
	mesh.top_radius = 0.0
	mesh.bottom_radius = 0.14
	mesh.height = 0.28
	mesh.radial_segments = 12
	mesh.rings = 1
	var mi := MeshInstance3D.new()
	mi.name = node_name
	mi.mesh = mesh
	mi.material_override = _mat(color, emission)
	mi.position = pos
	parent.add_child(mi)
	return mi

func _cylinder(parent: Node3D, node_name: String, pos: Vector3, scale_v: Vector3, color: Color, emission: float = 0.0) -> MeshInstance3D:
	var mesh := CylinderMesh.new()
	mesh.top_radius = 0.14
	mesh.bottom_radius = 0.17
	mesh.height = 1.0
	mesh.radial_segments = 12
	mesh.rings = 1
	var mi := MeshInstance3D.new()
	mi.name = node_name
	mi.mesh = mesh
	mi.material_override = _mat(color, emission)
	mi.position = pos
	mi.scale = scale_v
	parent.add_child(mi)
	return mi

func _disc(parent: Node3D, node_name: String, pos: Vector3, radius: float, height: float, color: Color, emission: float = 0.0) -> MeshInstance3D:
	var mesh := CylinderMesh.new()
	mesh.top_radius = radius
	mesh.bottom_radius = radius
	mesh.height = height
	mesh.radial_segments = 24
	mesh.rings = 1
	var mi := MeshInstance3D.new()
	mi.name = node_name
	mi.mesh = mesh
	mi.material_override = _mat(color, emission)
	mi.position = pos
	parent.add_child(mi)
	return mi

func _save(root: Node, file_name: String) -> void:
	_save_to(root, OUT_DIR + file_name)

func _save_to(root: Node, path: String) -> void:
	if not _only.is_empty() and not _only.has(path.get_file().get_basename()):
		root.free()
		return
	_own(root, root)
	var ps := PackedScene.new()
	var err: int = ps.pack(root)
	if err != OK:
		push_error("[gen_prefabs] pack failed (%d): %s" % [err, path])
		root.free()
		return
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	err = ResourceSaver.save(ps, path)
	print("[gen_prefabs] %s -> %s" % [path, "ok" if err == OK else "ERR %d" % err])
	root.free()

func _own(node: Node, owner: Node) -> void:
	for c in node.get_children():
		c.owner = owner
		# 实例化的子场景（slab / tile_base 等）整体保存为一个实例节点，不改写其内部节点的归属。
		if c != owner and c.scene_file_path != "":
			continue
		_own(c, owner)
