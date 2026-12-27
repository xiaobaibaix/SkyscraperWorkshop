extends Node3D
## 传送带演示场景脚本（场景：src/scenes/belt_preview.tscn；布局数据：src/data/belt_demo.json）。
##
## 在新商场楼体（子节点 MallMap = mall_map_preview.tscn 的实例，负责相机与楼层切换）里，
## 用现有模拟系统（S1 Grid + S2 Belt + S3 VerticalBelt + S4 Production）跑一条跨层传送带闭环，并按模拟状态
## 实例化 logistics/ 下的预制体（belt / splitter / merger / vertical_belt_tall / vertical_belt_hole / item /
## machine / source / farm）。单层水平带、跨层上行/下行垂直带、分流器、合流器、进货口、机器、2×2 微型农田都走同一套模拟与预制体。
## 1F 左上角（x=16..19, y=0..8）是真实食物流水线：进货口出麦种 → 传送带 → 2×2 农田 → 磨粉机 → 和面机 → 面包炉 → 面包店。
##
## 坐标：与 mall_map.json 相同，cell (x, y) → 世界 (x - w/2 + 0.5, floor * story_height, y - h/2 + 0.5)；
## 楼层号 0 起（0 = 1F），尺寸与层高取自 mall_map.json（80×48、10 层、层高 1.68）。
##
## 垂直带的摆放约定（与模拟一致：格 (F, cell) 的 VERT_UP 连接 F 与 F+1，VERT_DOWN 连接 F 与 F-1）：
##   - 竖井下格（vertical_belt_tall）：传送带方格底板 + 中央方形传送柱（高 1.56，柱顶方形色块 上绿/下蓝）；
##   - 竖井上格 / 对应格（vertical_belt_hole）：传送带方格底板 + 中央正方形开口（方框 + 深色方孔 + 方向色方块）；
##   - VERT_UP 画在 F 层（下格）与 F+1 层同格（上格）；VERT_DOWN 画在 F-1 层同格（下格）与 F 层（上格）。
##   - 对应格只能放同向垂直带（可继续叠成多层竖井）；物品从出口格出来交给出口层相邻的传送带/机器/货架。
##
## 操作（相机/楼层键由 MallMap 脚本处理）：F 鸟瞰/楼层俯视，Q/E 切层，滚轮缩放，拖拽平移/环绕；
## 建造（本脚本，楼层俯视下）：1 传送带  2 分流器  3 合流器  4 垂直带  6 跨带  5/X 拆除  R 旋转（垂直带切换上/下）
##   7 步行街地板  8 店铺（面包店；T 切换店铺类型：面包店→蛋糕店→甜品屋→吐司小铺）  9 楼梯间  L 电梯
##   进货口(J) / 农田(U, 2×2 多格机器) / 磨粉机(I) / 和面机(O) / 面包炉(Y) / 蛋糕炉(M)：走 S4 真实生产（进货口出麦种，1 币/颗）
##   跨带可用 [ / ]（或 - / =）调整跨越格数 1..12（跨过几条带都行，桥下每格都能走平面带）
##   0/Esc 取消选中（工具或建筑）；无工具时左键单击建筑 = 选中并显示右侧属性栏（旋转/拆除），点空地取消选中；
##   选中工具后鼠标悬停显示绿/红预览，左键单击放置（按下后移动 ≤ 6px 算点击，拖拽仍是平移相机）；
##   选中步行街地板（7）时支持按住左键连续拖拽铺设：按下即开始铺，拖动时沿路径补间逐格放置（不会平移相机）；
##   选中拆除（5/X）时同样支持按住左键拖拽连续拆除（沿路径补间，遇到建筑即拆，不会平移相机）；
##   墙体/门/柱（Z 墙体1格 / C 墙体2格 / B 墙体4格 / H 门 / K 承重柱）：用商场既有预制体（mall_wall_1/2/4、mall_door、mall_column），
##   锚点为左上角格，R 旋转墙贴在哪条格边（北/南 = 横墙，东/西 = 竖墙），墙体/门按长度占 1/2/4 格；
##   界面：底部工具栏（src/prefabs/ui/preview_toolbar.tscn）提供全部工具按钮（标注快捷键），点击与键盘等价；
##   左上状态面板显示当前工具/方向/楼层/视角，动作行有旋转、切换店铺、调试自由视角（V）、鸟瞰/俯视（F）、切层（Q/E）、暂停；
##   调试自由视角（V）：独立透视相机，WASD 沿视线移动、Q/E 升降、Shift 加速、右键拖拽转向、滚轮调速，用于检查楼梯与上层楼面衔接；
##   楼梯间（9）可用 R 旋转低处朝向（北/东/南/西）：北/南朝向为 2×3 footprint，东/西朝向为 3×2 footprint；
##   店铺为多格建筑（不同店铺面积/形状不同：面包店 3×2、吐司小铺 2×3、蛋糕店 3×3 L 形、甜品屋 4×2），
##   所有临街格正前方必须是步行街地板才能放置；旋转时新朝向的临街格也必须是步行街（旧 footprint 内的格自动补成步行街）；
##   楼梯间为 2×3 / 3×2 建筑，放置后会把上一层同 footprint 的楼板去掉（开口）；电梯为 2×3 / 3×2 竖井，
##   一次放置贯穿所有楼层（每层同位置生成井道预制体，拆任意一层整条竖井一起拆除）；两者都可用 R 旋转切换 2×3 ↔ 3×2。
##   在鸟瞰下按数字键选工具会自动切到楼层俯视。空格 暂停/继续模拟。
## 命令行可加 `--street-demo`：在 1F 大厅南侧额外搭一条示例步行街（步行街地板 + 两排店铺 + 传送带进货 + 楼梯间/电梯），
##   默认关闭（不影响演示布局与测试）。
## 默认 NPC 路线：belt_demo.json 的 npc_route 矩形列表会在开场自动铺成 1F 步行街地板（左右纵向主廊、两翼横向步行街、
##   中部横向连廊与南侧中央通道，接主大门）；可在数据文件里调整矩形，之后仍可用 7 号工具继续铺设/拆除。
## 可建区域：当前预览不施加建造范围限制（reset_layout 不传 buildable 掩码），每层 80×48 网格内所有格都可建造，
##   包括初始大厅之外 / 退台切掉的位置（S1 仍保留可建掩码接口，后续需要时再按地图房间或地板单元启用）。
## 命令行：`-- --shot=<path> --view=floor --floor=N`（沿用 MallMap 的截图参数，渲染若干帧后退出）。

const Protocol = preload("res://src/core/protocol.gd")
const SimWorld = preload("res://src/sim/world.gd")
const PrefabBase = preload("res://src/prefabs/base/prefab_base.gd")

const MALL_MAP_PATH := "res://src/data/mall_map.json"
const DEMO_PATH := "res://src/data/belt_demo.json"

const PREFAB_BELT: PackedScene = preload("res://src/prefabs/logistics/belt.tscn")
const PREFAB_SPLITTER: PackedScene = preload("res://src/prefabs/logistics/splitter.tscn")
const PREFAB_MERGER: PackedScene = preload("res://src/prefabs/logistics/merger.tscn")
const PREFAB_BRIDGE_RAMP_UP: PackedScene = preload("res://src/prefabs/logistics/bridge_ramp_up.tscn")
const PREFAB_BRIDGE_SPAN: PackedScene = preload("res://src/prefabs/logistics/bridge_span.tscn")
const PREFAB_BRIDGE_RAMP_DOWN: PackedScene = preload("res://src/prefabs/logistics/bridge_ramp_down.tscn")
const PREFAB_VERTICAL_BELT_TALL: PackedScene = preload("res://src/prefabs/logistics/vertical_belt_tall.tscn")
const PREFAB_VERTICAL_BELT_HOLE: PackedScene = preload("res://src/prefabs/logistics/vertical_belt_hole.tscn")
const PREFAB_ITEM: PackedScene = preload("res://src/prefabs/logistics/item.tscn")
const PREFAB_MACHINE: PackedScene = preload("res://src/prefabs/logistics/machine.tscn")
const PREFAB_SOURCE: PackedScene = preload("res://src/prefabs/logistics/source.tscn")
const PREFAB_FARM: PackedScene = preload("res://src/prefabs/logistics/farm.tscn")
const PREFAB_HOVER_DEMOLISH: PackedScene = preload("res://src/prefabs/logistics/hover_demolish.tscn")
const PREFAB_SELECT_HIGHLIGHT: PackedScene = preload("res://src/prefabs/logistics/select_highlight.tscn")
const TileInspector = preload("res://src/view/tile_inspector.gd")
const PREFAB_NPC_WALKWAY: PackedScene = preload("res://src/prefabs/retail/npc_walkway.tscn")
const PREFAB_SHOP: PackedScene = preload("res://src/prefabs/retail/shop.tscn")
const PREFAB_SHOP_TOAST: PackedScene = preload("res://src/prefabs/retail/shop_toast.tscn")
const PREFAB_SHOP_CAKE: PackedScene = preload("res://src/prefabs/retail/shop_cake.tscn")
const PREFAB_SHOP_DESSERT: PackedScene = preload("res://src/prefabs/retail/shop_dessert.tscn")
const PREFAB_STAIRS: PackedScene = preload("res://src/prefabs/retail/stairs.tscn")
const PREFAB_STAIRS_OPENING: PackedScene = preload("res://src/prefabs/retail/stairs_opening.tscn")
const PREFAB_STAIRS_DOUBLE: PackedScene = preload("res://src/prefabs/retail/stairs_double.tscn")
const PREFAB_STAIRS_DOUBLE_OPENING: PackedScene = preload("res://src/prefabs/retail/stairs_double_opening.tscn")
const FLOOR_HOLES_MAT: ShaderMaterial = preload("res://src/prefabs/mall/floor_with_holes.tres")
const PREFAB_ELEVATOR_SHAFT: PackedScene = preload("res://src/prefabs/retail/elevator_shaft.tscn")
const PREFAB_ELEVATOR_CAR: PackedScene = preload("res://src/prefabs/retail/elevator_car.tscn")
const PREFAB_ELEVATOR_MACHINE_ROOM: PackedScene = preload("res://src/prefabs/retail/elevator_machine_room.tscn")
const PREFAB_ENTRANCE: PackedScene = preload("res://src/prefabs/retail/entrance.tscn")
const PREFAB_EXIT: PackedScene = preload("res://src/prefabs/retail/exit.tscn")
const PREFAB_AI_NPC: PackedScene = preload("res://src/prefabs/retail/ai_npc.tscn")
const ROOF_LEVEL_COLOR := Color(0.25, 0.27, 0.34, 1.0)
const PREFAB_MALL_WALL_1: PackedScene = preload("res://src/prefabs/mall/mall_wall_1.tscn")
const PREFAB_MALL_WALL_2: PackedScene = preload("res://src/prefabs/mall/mall_wall_2.tscn")
const PREFAB_MALL_WALL_4: PackedScene = preload("res://src/prefabs/mall/mall_wall_4.tscn")
const PREFAB_MALL_DOOR: PackedScene = preload("res://src/prefabs/mall/mall_door.tscn")
const PREFAB_MALL_COLUMN: PackedScene = preload("res://src/prefabs/mall/mall_column.tscn")
const PREFAB_DEBUG_WALKER: PackedScene = preload("res://src/prefabs/retail/debug_walker.tscn")

## 左键按下到抬起移动不超过这么多像素才算「单击放置」，否则算拖拽平移相机。
const CLICK_DRAG_TOLERANCE := 6.0
## 快捷键可选工具（1-6 / X）：kind=-1 为拆除。
const TOOLS := {
	"belt": {"name": "传送带", "kind": Protocol.TILE_BELT, "dir": Protocol.DIR_EAST},
	"splitter": {"name": "分流器", "kind": Protocol.TILE_SPLITTER, "dir": Protocol.DIR_EAST},
	"merger": {"name": "合流器", "kind": Protocol.TILE_MERGER, "dir": Protocol.DIR_EAST},
	"vertical_belt": {"name": "垂直带", "kind": Protocol.TILE_VERTICAL_BELT, "dir": Protocol.VERT_UP},
	"bridge_belt": {"name": "跨带", "kind": Protocol.TILE_BRIDGE_BELT, "dir": Protocol.DIR_EAST},
	"npc_floor": {"name": "步行街地板", "kind": Protocol.TILE_NPC_FLOOR, "dir": Protocol.DIR_NONE},
	"source": {"name": "进货口", "kind": Protocol.TILE_SOURCE, "dir": Protocol.DIR_EAST},
	"farm": {"name": "农田", "kind": Protocol.TILE_MACHINE, "dir": Protocol.DIR_EAST, "machine": "farm"},
	"mill": {"name": "磨粉机", "kind": Protocol.TILE_MACHINE, "dir": Protocol.DIR_EAST, "machine": "mill"},
	"kneader": {"name": "和面机", "kind": Protocol.TILE_MACHINE, "dir": Protocol.DIR_EAST, "machine": "kneader"},
	"bread_oven": {"name": "面包炉", "kind": Protocol.TILE_MACHINE, "dir": Protocol.DIR_EAST, "machine": "bread_oven"},
	"cake_oven": {"name": "蛋糕炉", "kind": Protocol.TILE_MACHINE, "dir": Protocol.DIR_EAST, "machine": "cake_oven"},
	"shop_bakery": {"name": "面包店", "kind": Protocol.TILE_SHOP, "dir": Protocol.DIR_EAST, "shop": "bakery"},
	"shop_cake": {"name": "蛋糕店", "kind": Protocol.TILE_SHOP, "dir": Protocol.DIR_EAST, "shop": "cake_shop"},
	"shop_dessert": {"name": "甜品屋", "kind": Protocol.TILE_SHOP, "dir": Protocol.DIR_EAST, "shop": "dessert_shop"},
	"shop_toast": {"name": "吐司小铺", "kind": Protocol.TILE_SHOP, "dir": Protocol.DIR_EAST, "shop": "toast_shop"},
	"stairs": {"name": "楼梯间", "kind": Protocol.TILE_STAIRS, "dir": Protocol.DIR_NORTH},
	"stairs_double": {"name": "双跑楼梯", "kind": Protocol.TILE_STAIRS_DOUBLE, "dir": Protocol.DIR_NORTH},
	"elevator": {"name": "电梯", "kind": Protocol.TILE_ELEVATOR, "dir": Protocol.DIR_NORTH},
	"wall": {"name": "墙体 1格", "kind": Protocol.TILE_WALL, "dir": Protocol.DIR_NORTH},
	"wall_2": {"name": "墙体 2格", "kind": Protocol.TILE_WALL_2, "dir": Protocol.DIR_NORTH},
	"wall_4": {"name": "墙体 4格", "kind": Protocol.TILE_WALL_4, "dir": Protocol.DIR_NORTH},
	"door": {"name": "门", "kind": Protocol.TILE_DOOR, "dir": Protocol.DIR_NORTH},
	"column": {"name": "承重柱", "kind": Protocol.TILE_COLUMN, "dir": Protocol.DIR_NONE},
	"demolish": {"name": "拆除", "kind": -1, "dir": Protocol.DIR_NONE},
}
## 店铺工具循环顺序（按 T 切换）。
const SHOP_TOOL_ORDER := ["shop_bakery", "shop_cake", "shop_dessert", "shop_toast"]
## 工具栏分类（每个分类一个页签，只显示该分类的工具按钮；按快捷键选到别的分类的工具时自动切到对应页签）。
const TOOL_CATEGORIES := [
	{"id": "logistics", "name": "物流", "tools": ["belt", "splitter", "merger", "vertical_belt", "bridge_belt"]},
	{"id": "production", "name": "生产", "tools": ["source", "farm", "mill", "kneader", "bread_oven", "cake_oven"]},
	{"id": "retail", "name": "零售", "tools": ["npc_floor", "shop_bakery", "shop_cake", "shop_dessert", "shop_toast"]},
	{"id": "traffic", "name": "交通", "tools": ["stairs", "stairs_double", "elevator"]},
	{"id": "building", "name": "建筑", "tools": ["wall", "wall_2", "wall_4", "door", "column"]},
	{"id": "other", "name": "其他", "tools": ["demolish"]},
]
## 工具栏 UI 里的工具顺序（按分类顺序展开）与每个按钮上标注的快捷键。
const TOOL_UI_ORDER := ["belt", "splitter", "merger", "vertical_belt", "bridge_belt", "source", "farm", "mill", "kneader", "bread_oven", "cake_oven", "npc_floor", "shop_bakery", "shop_cake", "shop_dessert", "shop_toast", "stairs", "stairs_double", "elevator", "wall", "wall_2", "wall_4", "door", "column", "demolish"]
const TOOL_HOTKEYS := {
	"belt": "1",
	"splitter": "2",
	"merger": "3",
	"vertical_belt": "4",
	"bridge_belt": "6",
	"npc_floor": "7",
	"source": "J",
	"farm": "U",
	"mill": "I",
	"kneader": "O",
	"bread_oven": "Y",
	"cake_oven": "M",
	"shop_bakery": "8",
	"shop_cake": "T",
	"shop_dessert": "T",
	"shop_toast": "T",
	"stairs": "9",
	"stairs_double": "N",
	"elevator": "L",
	"wall": "Z",
	"wall_2": "C",
	"wall_4": "B",
	"door": "H",
	"column": "K",
	"demolish": "5 / X",
}
## select_tool 的别名（方便快捷键/脚本使用直观名称）。
const TOOL_ALIASES := {
	"walkway": "npc_floor",
	"seed_source": "source",
	"mini_farm": "farm",
	"农田": "farm",
	"npc_walkway": "npc_floor",
	"pedestrian_floor": "npc_floor",
	"npc_floor_tile": "npc_floor",
	"shop": "shop_bakery",
	"bakery": "shop_bakery",
	"bread_shop": "shop_bakery",
	"cake_shop": "shop_cake",
	"shop_cake": "shop_cake",
	"dessert": "shop_dessert",
	"dessert_shop": "shop_dessert",
	"pastry_shop": "shop_dessert",
	"toast": "shop_toast",
	"toast_shop": "shop_toast",
	"stair": "stairs",
	"stairwell": "stairs",
	"double_stairs": "stairs_double",
	"double_stair": "stairs_double",
	"stair_double": "stairs_double",
	"switchback_stairs": "stairs_double",
	"lift": "elevator",
	"elevators": "elevator",
	"wall_1": "wall",
	"wall1": "wall",
	"wall2": "wall_2",
	"wall4": "wall_4",
	"doorway": "door",
	"pillar": "column",
	"pillars": "column",
}

const TICKS_PER_SECOND := 10.0
## 每帧最多补跑多少 tick（掉帧时避免雪崩）。
const MAX_TICKS_PER_FRAME := 4
## 开场预热 tick 数：场景一打开闭环上就已有物品在流动（约 12 秒，物品正好走到分流器/2F 一带）。
const WARMUP_TICKS := 120
const MAX_ITEMS := 256
## 电梯轿厢上下行速度（层/秒）；2.4 层/秒 ≈ 4 m/s，跨一层约 0.42 秒。
const ELEVATOR_CAR_FLOORS_PER_SECOND := 2.4
## AI NPC 渲染对象池上限（所有 NPC 共用同一个 ai_npc 预制体）。
const MAX_VISIBLE_AI_NPCS := 64
## 垂直带物品沿立柱的显示高度（相对该格所在楼层的楼面）：从带面顶（0.36）上方起，上行由下到上、下行由上到下。
const VERT_ITEM_BOTTOM := 0.46
const VERT_ITEM_RISE := 1.0
## 平带物品显示高度（带面顶 0.36 + 箭头/物品中心；传送带自带架子，带面架高 0.36）。
const BELT_ITEM_Y := 0.56
## 跨带（平层跨带）：带面两端接地面平带（0.36），跨过 span 格时抬高到 0.90；
## 物品从锚点格后沿到落地格前沿跨 (span + 2) 格（上坡 1 格 + 平跨 span 格 + 下坡 1 格）。
const BRIDGE_DECK_LOW := 0.36
const BRIDGE_DECK_HIGH := 0.90
## 跨带最多跨越格数（与 S1 GridLayout.MAX_BRIDGE_SPAN 一致）。
const MAX_BRIDGE_SPAN := 12
## 物品中心高出带面的距离（0.56 - 0.36）。
const ITEM_ABOVE_DECK := 0.20
## 物品配色按类型（与原型一致）。
const ITEM_COLORS := {
	"wheat_seed": Color(0.74, 0.86, 0.42),
	"wheat": Color(0.90, 0.77, 0.29),
	"flour": Color(0.95, 0.94, 0.90),
	"dough": Color(0.90, 0.81, 0.64),
	"bread": Color(0.79, 0.48, 0.21),
	"cake": Color(0.94, 0.48, 0.63),
	"recyclable": Color(0.60, 0.63, 0.66),
	"scrap": Color(0.29, 0.31, 0.35),
}
const ITEM_DEFAULT_COLOR := Color(0.85, 0.87, 0.90)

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
	"npc_floor": Protocol.TILE_NPC_FLOOR,
	"shop": Protocol.TILE_SHOP,
	"stairs": Protocol.TILE_STAIRS,
	"stairs_double": Protocol.TILE_STAIRS_DOUBLE,
	"elevator": Protocol.TILE_ELEVATOR,
	"entrance": Protocol.TILE_ENTRANCE,
	"exit": Protocol.TILE_EXIT,
	"source": Protocol.TILE_SOURCE,
	"machine": Protocol.TILE_MACHINE,
	"farm": Protocol.TILE_MACHINE,
	"mill": Protocol.TILE_MACHINE,
	"kneader": Protocol.TILE_MACHINE,
	"bread_oven": Protocol.TILE_MACHINE,
	"cake_oven": Protocol.TILE_MACHINE,
}

var _world = null
var _grid = null
var _belt = null
var _vertical = null
var _mall: Node = null
var _belt_root: Node3D = null
var _item_root: Node3D = null
## 电梯轿厢根节点（挂在 BeltPreview 根下，不随楼层隐藏；每个电梯井只有一个轿厢，上下移动）。
var _elevator_cars_root: Node3D = null
## 电梯锚点 Vector2i -> {node, base_pos, dir, floor_y, target_floor}
var _elevator_cars: Dictionary = {}
var _floor_roots: Array[Node3D] = []
## 行为树 AI NPC 渲染对象池（挂在 BeltPreview 根下，不混进楼层节点）。
var _ai_npc_root: Node3D = null
var _ai_npc_nodes: Array[Node3D] = []
var _ai_npc_visible: int = 0
var _ai_npc_facing: Dictionary = {}
## AI NPC 渲染朝向目标（按 sim 目标位置差计算，每帧平滑转向）。
var _ai_npc_yaw: Dictionary = {}
## 商场楼体每层 Room 单元的 Floor 网格（用于给楼梯间开口所在的上一层楼板套挖洞材质）。
var _floor_meshes: Dictionary = {}
## 每层挖洞 ShaderMaterial（按层复用）与替换前的原始材质 [[mesh, orig_mat], ...]。
var _floor_hole_mats: Dictionary = {}
var _floor_hole_orig: Dictionary = {}
var _w: int = 0
var _h: int = 0
var _floors: int = 0
var _story: float = 1.68
var _room_size: int = 8
## 每层的地板单元平面（Array[String]，按 floor_tiers inset 收进后），供调试小人判定楼板可站立区域。
var _floor_rows: Array = []
## 屋顶层（_floor_roots 的第 _floors 个节点，y = _floors * story，即屋面板顶面）被挖洞的格子集合。
var _walk_roof_holes: Dictionary = {}
var _tiles: Array = []
var _feeds: Array = []
var _item_nodes: Array[MeshInstance3D] = []
var _item_mats: Dictionary = {}
var _item_mat_default: StandardMaterial3D = null
var _item_visible: int = 0
var _tick_acc: float = 0.0
var _paused: bool = false
var _built: bool = false
var _place_failures: int = 0

# ---- 建造交互（快捷键选工具 + 悬停预览 + 左键点击放置/拆除） ----
var _current_tool: String = ""
var _tool_dir: int = Protocol.DIR_EAST
## 跨带工具当前跨越格数（1..MAX_BRIDGE_SPAN）；[ / ]（或 - / =）调整。
var _bridge_span: int = 1
var _mouse_pos: Vector2 = Vector2.ZERO
## 是否收到过鼠标事件（收到前不按 (0,0) 做悬停拾取）。
var _mouse_seen: bool = false
var _press_pos: Vector2 = Vector2.ZERO
var _press_active: bool = false
## 步行街地板连续拖拽铺设状态：按住左键时沿经过的格子逐格放置。
var _painting: bool = false
var _paint_last_cell: Vector2i = Vector2i(-1, -1)
## 拆除连续拖拽状态：按住左键沿路径拆除遇到的建筑。
var _demolishing: bool = false
var _demolish_last_cell: Vector2i = Vector2i(-1, -1)
var _hover_root: Node3D = null
var _hover_node: Node3D = null
var _hover_sig: String = ""
var _hover_cell: Vector2i = Vector2i(-1, -1)
var _hover_valid: bool = false
var _hover_mats: Dictionary = {}
var _last_view_floor: int = -1
var _last_view_mode: String = ""
## 选中建筑（属性栏）：锚点格 + 所在楼层；-1 表示未选中。
var _sel_floor: int = -1
var _sel_cell: Vector2i = Vector2i(-1, -1)
var _sel_root: Node3D = null
var _sel_nodes: Array = []
## 属性栏刷新节流累计时间（秒）。
var _inspect_accum: float = 0.0
const INSPECT_REFRESH_INTERVAL := 0.1
## 第一人称调试（漫游）：预制体实例 + 模式状态。
var _walker: Node3D = null
var _walk_mode: bool = false
var _walk_prev_view: String = "floor"

func _ready() -> void:
	_mall = get_node_or_null("MallMap")
	_build()
	_setup_walker()
	var tb := get_node_or_null("Toolbar")
	if tb != null and tb.has_method("setup"):
		tb.call("setup", self)
	var insp := get_node_or_null("Inspector")
	if insp != null:
		if insp.has_method("setup"):
			insp.call("setup", self)
		if insp.has_signal("action_requested") and not insp.is_connected("action_requested", _on_inspector_action):
			insp.connect("action_requested", _on_inspector_action)
		if insp.has_signal("closed") and not insp.is_connected("closed", clear_selection):
			insp.connect("closed", clear_selection)
	if _has_user_arg("--walk") and _built:
		set_walk_mode(true)
		_apply_walk_cli_args()

## 供测试/外部使用：构建是否成功。
func is_built() -> bool:
	return _built

func get_world():
	return _world

func get_grid():
	return _grid

func get_belt():
	return _belt

func get_vertical():
	return _vertical

## 调试小人节点（预制体 retail/debug_walker.tscn 的实例）。
func get_debug_walker() -> Node3D:
	return _walker

func is_walk_mode() -> bool:
	return _walk_mode

## 调试小人 / 碰撞世界需要的地图信息（网格、楼层、层高、地板单元平面）。
func get_walk_info() -> Dictionary:
	# 屋顶层（index = _floors）沿用顶层地板单元平面，供第一人称调试走到楼顶。
	var rows_out: Array = _floor_rows.duplicate()
	var levels: int = maxi(_floors, _floor_roots.size())
	while rows_out.size() < levels and not rows_out.is_empty():
		rows_out.append(rows_out[rows_out.size() - 1])
	return {
		"grid": _grid,
		"w": _w,
		"h": _h,
		"floors": _floors,
		"walk_levels": levels,
		"story": _story,
		"room_size": _room_size,
		"floor_rows": rows_out,
	}

## 调试小人用：某层某格楼板是否被挖洞（普通楼层查 grid openings；屋顶层查楼梯/电梯井在屋面板上的洞口）。
func is_walk_floor_opening(floor_i: int, cell: Vector2i) -> bool:
	if floor_i < _floors:
		return _grid != null and _grid.is_stairwell_opening(floor_i, cell)
	if floor_i == _floors:
		return _walk_roof_holes.has(cell)
	return false

func get_walker_floor() -> int:
	if _walker != null and is_instance_valid(_walker) and _walker.has_method("get_current_floor"):
		return int(_walker.call("get_current_floor"))
	return 0

func get_walker_status() -> String:
	if _walker != null and is_instance_valid(_walker) and _walker.has_method("get_status_text"):
		return String(_walker.call("get_status_text"))
	return "第一人称调试"

## 购买 NPC（S11_npc）：入队命令并立即推进 1 tick 生效；默认类型 shopper（会员顾客）。
func buy_npc(type: String = "shopper") -> bool:
	if not _built or _world == null:
		return false
	var s11 = _world.get_system("S11_npc")
	if s11 == null:
		return false
	var before := 0
	if s11.has_method("get_owned_count"):
		before = int(s11.call("get_owned_count"))
	_world.queue_command(Protocol.CMD_BUY_NPC, {"type": type})
	_step_sim()
	var after := before
	if s11.has_method("get_owned_count"):
		after = int(s11.call("get_owned_count"))
	var ok := after > before
	if ok:
		var next_cost := 0
		if s11.has_method("get_buy_cost"):
			next_cost = int(s11.call("get_buy_cost", type))
		print("[belt_preview] 购买 NPC：%s（拥有 %d，下次 %d 金）" % [type, after, next_cost])
	else:
		print("[belt_preview] 购买 NPC 失败：%s" % type)
	_update_items()
	_update_ai_npcs(0.0)
	_refresh_toolbar()
	return ok

func get_npc_owned_count(type: String = "shopper") -> int:
	if _world == null:
		return 0
	var s11 = _world.get_system("S11_npc")
	if s11 == null or not s11.has_method("get_owned_count"):
		return 0
	return int(s11.call("get_owned_count", type))

func get_npc_status_text() -> String:
	if _world == null:
		return "顾客 NPC：—"
	var s11 = _world.get_system("S11_npc")
	if s11 == null or not s11.has_method("get_owned_count"):
		return "顾客 NPC：—"
	var owned := int(s11.call("get_owned_count"))
	var cost := 0
	if s11.has_method("get_buy_cost"):
		cost = int(s11.call("get_buy_cost", "shopper"))
	var upkeep := 0
	if s11.has_method("get_total_upkeep"):
		upkeep = int(s11.call("get_total_upkeep"))
	return "顾客 NPC：%d 个  下次购买 %d 金  日薪 %d/天  [P] 购买" % [owned, cost, upkeep]

func toggle_walk_mode() -> void:
	if _walk_mode:
		set_walk_mode(false)
	else:
		set_walk_mode(true)

## 进入/退出第一人称调试模式：进入时切到第一人称眼睛高度相机，退出时回到进入前的视角并跳到所在楼层。
func set_walk_mode(on: bool) -> void:
	if on == _walk_mode:
		return
	if _walker == null or not is_instance_valid(_walker):
		return
	if on:
		if not _built:
			return
		if _current_tool != "":
			select_tool("")
		clear_selection()
		_end_paint()
		_end_demolish()
		_clear_hover()
		_mouse_seen = false
		_walk_prev_view = "floor"
		if _mall != null and is_instance_valid(_mall) and _mall.has_method("get_view_mode"):
			var vm := String(_mall.call("get_view_mode"))
			if vm != "walk":
				_walk_prev_view = vm
		_walk_mode = true
		if _walker.has_method("set_active"):
			_walker.call("set_active", true)
		if _mall != null and is_instance_valid(_mall):
			if _mall.has_method("set_walk_camera") and _walker.has_method("get_camera"):
				_mall.call("set_walk_camera", _walker.call("get_camera"))
			if _mall.has_method("set_view_mode"):
				_mall.call("set_view_mode", "walk")
		print("[belt_preview] 进入第一人称调试模式：WASD 移动 Shift 奔跑 鼠标拖拽转视角 滚轮缩放视野 电梯旁 Q/E 下楼/上楼 G 退出")
		_refresh_toolbar()
	else:
		_walk_mode = false
		if _walker.has_method("set_active"):
			_walker.call("set_active", false)
		if _mall != null and is_instance_valid(_mall):
			if _mall.has_method("set_floor_index") and _walker.has_method("get_current_floor"):
				_mall.call("set_floor_index", int(_walker.call("get_current_floor")))
			if _mall.has_method("set_view_mode"):
				var back := _walk_prev_view if _walk_prev_view != "" and _walk_prev_view != "walk" else "floor"
				_mall.call("set_view_mode", back)
		_last_view_mode = ""
		_last_view_floor = -1
		print("[belt_preview] 退出第一人称调试模式")
		_refresh_toolbar()

func _refresh_toolbar() -> void:
	var tb := get_node_or_null("Toolbar")
	if tb != null and tb.has_method("refresh"):
		tb.call("refresh")

func _setup_walker() -> void:
	if _walker != null and is_instance_valid(_walker):
		remove_child(_walker)
		_walker.queue_free()
	_walker = PREFAB_DEBUG_WALKER.instantiate() as Node3D
	if _walker == null:
		return
	_walker.name = "DebugWalker"
	add_child(_walker)
	if _walker.has_method("setup"):
		_walker.call("setup", self)
	if _walker.has_method("set_active"):
		_walker.call("set_active", false)

## 命令行（截图/调试）：--walk-cell=x,y[,floor] --walk-yaw=度 --walk-pitch=度 --walk-fov=度。
func _apply_walk_cli_args() -> void:
	if _walker == null or not is_instance_valid(_walker):
		return
	var cell := Vector2i(-1, -1)
	var fl := 0
	var yaw_deg := NAN
	var pitch_deg := NAN
	var fov_deg := -1.0
	for a in OS.get_cmdline_user_args():
		var arg := String(a)
		if arg.begins_with("--walk-cell="):
			var parts: PackedStringArray = arg.substr(12).split(",", false)
			if parts.size() >= 2 and parts[0].strip_edges().is_valid_int() and parts[1].strip_edges().is_valid_int():
				cell = Vector2i(parts[0].strip_edges().to_int(), parts[1].strip_edges().to_int())
				if parts.size() >= 3 and parts[2].strip_edges().is_valid_int():
					fl = parts[2].strip_edges().to_int()
		elif arg.begins_with("--walk-yaw="):
			var yv := arg.substr(11).strip_edges()
			if yv.is_valid_float():
				yaw_deg = yv.to_float()
		elif arg.begins_with("--walk-pitch="):
			var pv := arg.substr(13).strip_edges()
			if pv.is_valid_float():
				pitch_deg = pv.to_float()
		elif arg.begins_with("--walk-fov="):
			var fv := arg.substr(11).strip_edges()
			if fv.is_valid_float():
				fov_deg = fv.to_float()
	if cell.x >= 0 and _walker.has_method("teleport_to_cell"):
		_walker.call("teleport_to_cell", cell, fl)
	if (not is_nan(yaw_deg) or not is_nan(pitch_deg) or fov_deg > 0.0) and _walker.has_method("set_camera_look"):
		var yaw_rad := deg_to_rad(yaw_deg) if not is_nan(yaw_deg) else 0.0
		var pitch_rad := deg_to_rad(pitch_deg) if not is_nan(pitch_deg) else NAN
		_walker.call("set_camera_look", yaw_rad, pitch_rad, fov_deg)

func get_tile_count() -> int:
	return _tiles.size()

func get_place_failure_count() -> int:
	return _place_failures

func get_belt_root() -> Node3D:
	return _belt_root

func get_visible_item_count() -> int:
	return _item_visible

func is_paused() -> bool:
	return _paused

func set_paused(paused: bool) -> void:
	_paused = paused

# ============================================================================
# 建造交互：快捷键选工具 → 悬停预览 → 左键单击放置 / 拆除
# ============================================================================

## 选中工具（"belt" / "splitter" / "merger" / "vertical_belt" / "demolish"；"" 取消）。
## 鸟瞰下选中工具会自动切到楼层俯视（鸟瞰不能拾取格子）。
func select_tool(tool_id: String) -> void:
	var resolved := _resolve_tool_id(tool_id)
	if tool_id != "" and resolved == "":
		return
	if _walk_mode and resolved != "":
		set_walk_mode(false)
	_current_tool = resolved
	_end_paint()
	_end_demolish()
	if resolved != "":
		clear_selection()
		_tool_dir = int((TOOLS[resolved] as Dictionary).get("dir", Protocol.DIR_EAST))
		_bridge_span = 1
		if _mall != null and is_instance_valid(_mall) and _mall.has_method("get_view_mode") and _mall.has_method("set_view_mode"):
			if String(_mall.call("get_view_mode")) != "floor":
				_mall.call("set_view_mode", "floor")
		print("[belt_preview] 选中工具：%s（%s）；左键单击放置  R 旋转  Esc 取消" % [get_tool_name(), get_tool_dir_name()])
	else:
		print("[belt_preview] 取消选中工具")
	_clear_hover()
	_update_hover_from_mouse()

## 把工具 id 或别名解析为 TOOLS 的规范 id；空串返回 ""，未知返回 ""。
func _resolve_tool_id(tool_id: String) -> String:
	if tool_id == "":
		return ""
	if TOOLS.has(tool_id):
		return tool_id
	if TOOL_ALIASES.has(tool_id):
		return String(TOOL_ALIASES[tool_id])
	return ""

## 当前店铺类型 id（非店铺工具返回 ""）。
func _current_shop_id() -> String:
	if _current_tool == "" or not TOOLS.has(_current_tool):
		return ""
	var t: Dictionary = TOOLS[_current_tool]
	if int(t.get("kind", -1)) != Protocol.TILE_SHOP:
		return ""
	return String(t.get("shop", "bakery"))

## 当前机器类型 id（非机器工具返回 ""）。
func _current_machine_id() -> String:
	if _current_tool == "" or not TOOLS.has(_current_tool):
		return ""
	var t: Dictionary = TOOLS[_current_tool]
	if int(t.get("kind", -1)) != Protocol.TILE_MACHINE:
		return ""
	return String(t.get("machine", ""))

## 按 T 切换店铺类型（未选店铺时先选中面包店）；保持当前朝向，刷新悬停预览。
func cycle_shop_type() -> void:
	var idx := SHOP_TOOL_ORDER.find(_current_tool)
	if idx < 0:
		select_tool(SHOP_TOOL_ORDER[0])
		return
	var next_id: String = SHOP_TOOL_ORDER[(idx + 1) % SHOP_TOOL_ORDER.size()]
	_current_tool = next_id
	print("[belt_preview] 店铺类型：%s" % get_tool_name())
	_clear_hover()
	_update_hover_from_mouse()

func get_tool_id() -> String:
	return _current_tool

## 工具栏 UI 用：按 TOOL_UI_ORDER 返回全部工具（含显示名、快捷键与所属分类 id）。
func get_tools_for_ui() -> Array:
	var out: Array = []
	for id in TOOL_UI_ORDER:
		if not TOOLS.has(id):
			continue
		var t: Dictionary = TOOLS[id]
		out.append({
			"id": id,
			"name": String(t.get("name", id)),
			"hotkey": String(TOOL_HOTKEYS.get(id, "")),
			"kind": int(t.get("kind", -1)),
			"shop": String(t.get("shop", "")),
			"category": _tool_category_of(String(id)),
		})
	return out

## 工具栏 UI 用：按顺序返回分类列表 [{id, name, tools}]。
func get_tool_categories_for_ui() -> Array:
	var out: Array = []
	for c in TOOL_CATEGORIES:
		if not (c is Dictionary):
			continue
		var cd: Dictionary = c
		out.append({
			"id": String(cd.get("id", "")),
			"name": String(cd.get("name", "")),
			"tools": (cd.get("tools", []) as Array).duplicate(),
		})
	return out

## 工具所属分类 id（未知工具返回第一个分类）。
func _tool_category_of(tool_id: String) -> String:
	for c in TOOL_CATEGORIES:
		if not (c is Dictionary):
			continue
		var tools_arr = (c as Dictionary).get("tools", [])
		if tools_arr is Array and (tools_arr as Array).has(tool_id):
			return String((c as Dictionary).get("id", ""))
	if TOOL_CATEGORIES.is_empty():
		return ""
	return String((TOOL_CATEGORIES[0] as Dictionary).get("id", ""))

## 屏幕坐标是否落在工具栏 / 属性栏 UI 上（_input 先于 GUI 执行，鼠标事件需要先避开 UI 面板）。
func _is_mouse_over_ui(pos: Vector2) -> bool:
	var tb := get_node_or_null("Toolbar")
	if tb != null and tb.has_method("contains_screen_point"):
		if bool(tb.call("contains_screen_point", pos)):
			return true
	var insp := get_node_or_null("Inspector")
	if insp != null and insp.has_method("contains_screen_point"):
		if bool(insp.call("contains_screen_point", pos)):
			return true
	return false

func get_tool_name() -> String:
	if _current_tool == "" or not TOOLS.has(_current_tool):
		return ""
	return String((TOOLS[_current_tool] as Dictionary).get("name", ""))

func get_tool_dir() -> int:
	return _tool_dir

func get_tool_dir_name() -> String:
	if _current_tool == "":
		return "—"
	var tk: int = int((TOOLS[_current_tool] as Dictionary).get("kind", -1))
	if tk == Protocol.TILE_VERTICAL_BELT:
		return "下" if _tool_dir == Protocol.VERT_DOWN else "上"
	if tk == Protocol.TILE_WALL or tk == Protocol.TILE_WALL_2 or tk == Protocol.TILE_WALL_4 or tk == Protocol.TILE_DOOR:
		match _tool_dir:
			Protocol.DIR_NORTH:
				return "北边（横墙）"
			Protocol.DIR_EAST:
				return "东边（竖墙）"
			Protocol.DIR_SOUTH:
				return "南边（横墙）"
			Protocol.DIR_WEST:
				return "西边（竖墙）"
		return "—"
	if tk == Protocol.TILE_STAIRS or tk == Protocol.TILE_ELEVATOR or tk == Protocol.TILE_STAIRS_DOUBLE:
		var arrow := "—"
		match _tool_dir:
			Protocol.DIR_NORTH:
				arrow = "↑"
			Protocol.DIR_EAST:
				arrow = "→"
			Protocol.DIR_SOUTH:
				arrow = "↓"
			Protocol.DIR_WEST:
				arrow = "←"
		var shape := "2×3" if (_tool_dir < 0 or _tool_dir % 2 == 0) else "3×2"
		if tk == Protocol.TILE_STAIRS_DOUBLE:
			shape = "4×3" if (_tool_dir < 0 or _tool_dir % 2 == 0) else "3×4"
		return arrow + " " + shape
	match _tool_dir:
		Protocol.DIR_NORTH:
			return "↑"
		Protocol.DIR_EAST:
			return "→"
		Protocol.DIR_SOUTH:
			return "↓"
		Protocol.DIR_WEST:
			return "←"
	return "—"

## 跨带工具当前跨越格数（1..MAX_BRIDGE_SPAN）。
func get_bridge_span() -> int:
	return _bridge_span

## 设置跨带跨越格数（夹到 1..MAX_BRIDGE_SPAN）；跨带工具选中时刷新悬停预览。
func set_bridge_span(n: int) -> void:
	var clamped: int = clampi(n, 1, MAX_BRIDGE_SPAN)
	if clamped == _bridge_span:
		return
	_bridge_span = clamped
	print("[belt_preview] 跨带跨越格数：%d" % _bridge_span)
	_update_hover_from_mouse()

func _tool_meta(kind: int) -> Dictionary:
	if kind == Protocol.TILE_BRIDGE_BELT:
		return {"span": _bridge_span}
	if kind == Protocol.TILE_SHOP:
		return {"shop": _current_shop_id()}
	if kind == Protocol.TILE_MACHINE:
		return {"machine": _current_machine_id()}
	return {}

## 旋转当前工具方向：2D 方向顺时针转 90°；垂直带在上行/下行之间切换；拆除不旋转。
func rotate_tool() -> void:
	if _current_tool == "":
		return
	var kind: int = int((TOOLS[_current_tool] as Dictionary).get("kind", -1))
	if kind == Protocol.TILE_VERTICAL_BELT:
		_tool_dir = Protocol.VERT_DOWN if _tool_dir == Protocol.VERT_UP else Protocol.VERT_UP
	elif kind >= 0 and _tool_dir >= Protocol.DIR_NORTH and _tool_dir <= Protocol.DIR_WEST:
		_tool_dir = (_tool_dir + 1) % 4
	else:
		return
	print("[belt_preview] 方向：%s" % get_tool_dir_name())
	_update_hover_from_mouse()

## 最近一次悬停的格子；无悬停返回 (-1, -1)。
func get_hover_cell() -> Vector2i:
	return _hover_cell

## 悬停格当前是否可以放置（绿=可放 / 红=不可放）。
func is_hover_valid() -> bool:
	return _hover_valid

## 当前工具在目标格放置（floor<0 用当前俯视楼层）。预检 can_place → 入队命令 → 立即推进 1 tick 生效 → 生成预制体。
func place_at(cell: Vector2i, floor: int = -1) -> bool:
	if not _built or _grid == null or _current_tool == "" or _current_tool == "demolish":
		return false
	var kind: int = int((TOOLS[_current_tool] as Dictionary).get("kind", -1))
	if kind < 0:
		return false
	var f: int = floor if floor >= 0 else _current_floor()
	if f < 0 or f >= _floors:
		return false
	var meta := _tool_meta(kind)
	var chk = _grid.can_place(f, cell, kind, _tool_dir, meta)
	if not (chk is Dictionary) or not bool((chk as Dictionary).get("ok", false)):
		return false
	_world.queue_command(Protocol.CMD_PLACE_TILE, {
		"floor": f,
		"cell": cell,
		"kind": kind,
		"dir": _tool_dir,
		"meta": meta,
	})
	_step_sim()
	if int(_grid.get_kind(f, cell)) != kind:
		# 被 S1 拒绝（例如现金不足）
		return false
	var t := {"floor": f, "cell": cell, "kind": kind, "dir": _tool_dir}
	if kind == Protocol.TILE_BRIDGE_BELT:
		t["span"] = _bridge_span
	elif kind == Protocol.TILE_SHOP:
		t["shop"] = _current_shop_id()
	elif kind == Protocol.TILE_MACHINE:
		t["machine"] = _current_machine_id()
	_tiles.append(t)
	_spawn_tile_visual(t)
	if kind == Protocol.TILE_STAIRS or kind == Protocol.TILE_STAIRS_DOUBLE or kind == Protocol.TILE_ELEVATOR:
		_refresh_stair_openings()
	_update_items()
	return true

## 拆除目标格（floor<0 用当前俯视楼层）：非空格才拆。入队命令 → 推进 1 tick → 移除预制体。
func demolish_at(cell: Vector2i, floor: int = -1) -> bool:
	if not _built or _grid == null:
		return false
	var f: int = floor if floor >= 0 else _current_floor()
	if f < 0 or f >= _floors:
		return false
	if int(_grid.get_kind(f, cell)) == Protocol.TILE_EMPTY:
		return false
	# 多格物体（货架 / 跨带）点任意一格都按锚点格找预制体与布局记录（拆除后 get_anchor 会失效，先取）
	var anchor: Vector2i = cell
	if _grid.has_method("get_anchor"):
		var a = _grid.get_anchor(f, cell)
		if a is Vector2i:
			anchor = a
	var sel_match: bool = has_selection() and _sel_floor == f and _sel_cell == anchor
	_world.queue_command(Protocol.CMD_REMOVE_TILE, {"floor": f, "cell": cell})
	_step_sim()
	if int(_grid.get_kind(f, cell)) != Protocol.TILE_EMPTY:
		return false
	var removed_kind: int = int(_grid.get_kind(f, cell))
	var entry: Dictionary = {}
	for i in range(_tiles.size() - 1, -1, -1):
		var ti: Dictionary = _tiles[i]
		var hit_entry: bool = int(ti["floor"]) == f and ti["cell"] == anchor
		if not hit_entry and removed_kind == Protocol.TILE_ELEVATOR:
			# 电梯竖井贯穿所有楼层：无论从哪一层拆，逻辑记录都在放置时那一层
			hit_entry = int(ti.get("kind", -1)) == Protocol.TILE_ELEVATOR and ti["cell"] == anchor
		if hit_entry:
			entry = ti
			_tiles.remove_at(i)
			break
	if not entry.is_empty() and int(entry["kind"]) == Protocol.TILE_BRIDGE_BELT:
		_remove_bridge_visual(f, anchor, int(entry["dir"]), int(entry.get("span", 1)))
	else:
		_remove_tile_visual(f, anchor)
	if not entry.is_empty() and (int(entry["kind"]) == Protocol.TILE_STAIRS or int(entry["kind"]) == Protocol.TILE_STAIRS_DOUBLE or int(entry["kind"]) == Protocol.TILE_ELEVATOR):
		_refresh_stair_openings()
	if sel_match:
		clear_selection()
	_update_items()
	return true

func _current_floor() -> int:
	if _mall != null and is_instance_valid(_mall) and _mall.has_method("get_floor_index"):
		return clampi(int(_mall.call("get_floor_index")), 0, maxi(0, _floors - 1))
	return 0

# ============================================================================
# 选中建筑 + 属性栏（Inspector 节点 = src/prefabs/ui/inspector_panel.tscn）
# ============================================================================

func has_selection() -> bool:
	return _sel_floor >= 0

func get_selected_cell() -> Vector2i:
	return _sel_cell

func get_selected_floor() -> int:
	return _sel_floor

func get_inspector():
	return get_node_or_null("Inspector")

## 选中某格上的建筑（多格建筑自动归到锚点格）；空格 / 无效坐标取消选中并返回 false。
func select_at(cell: Vector2i, floor: int = -1) -> bool:
	if not _built or _grid == null:
		return false
	var f: int = floor if floor >= 0 else _current_floor()
	if f < 0 or f >= _floors or not _grid.in_bounds(f, cell):
		return false
	if int(_grid.get_kind(f, cell)) == Protocol.TILE_EMPTY:
		clear_selection()
		return false
	var anchor: Vector2i = cell
	if _grid.has_method("get_anchor"):
		var a = _grid.get_anchor(f, cell)
		if a is Vector2i:
			anchor = a
	_sel_floor = f
	_sel_cell = anchor
	_inspect_accum = 0.0
	_rebuild_selection_highlight()
	_refresh_inspector(true)
	return true

## 取消选中并关闭属性栏。
func clear_selection() -> void:
	var had: bool = has_selection()
	_sel_floor = -1
	_sel_cell = Vector2i(-1, -1)
	_inspect_accum = 0.0
	_clear_selection_highlight()
	var insp := get_node_or_null("Inspector")
	if insp != null and insp.has_method("clear"):
		insp.call("clear")
	if had:
		pass

func get_selection_highlight_count() -> int:
	var n := 0
	for node in _sel_nodes:
		if node != null and is_instance_valid(node):
			n += 1
	return n

func _clear_selection_highlight() -> void:
	for node in _sel_nodes:
		if node != null and is_instance_valid(node):
			var parent: Node = (node as Node).get_parent()
			if parent != null:
				parent.remove_child(node as Node)
			(node as Node).queue_free()
	_sel_nodes.clear()

## 为选中建筑的每个占用格生成一个金色高亮框（select_highlight.tscn）。
func _rebuild_selection_highlight() -> void:
	_clear_selection_highlight()
	if not has_selection() or _grid == null:
		return
	if _sel_root == null or not is_instance_valid(_sel_root):
		_sel_root = Node3D.new()
		_sel_root.name = "SelectionHighlight"
		add_child(_sel_root)
	var cells: Array = []
	if _grid.has_method("get_cells"):
		var raw = _grid.get_cells(_sel_floor, _sel_cell)
		if raw is Array:
			cells = raw
	if cells.is_empty():
		cells = [_sel_cell]
	for c in cells:
		var node := PREFAB_SELECT_HIGHLIGHT.instantiate() as Node3D
		if node == null:
			continue
		var lp := _cell_local(c as Vector2i)
		node.position = Vector3(lp.x, float(_sel_floor) * _story, lp.z)
		_sel_root.add_child(node)
		_sel_nodes.append(node)

## 按当前选中建筑重建属性模型并推给属性栏；建筑已不存在则取消选中。
func _refresh_inspector(force: bool = false) -> void:
	if not has_selection():
		return
	if _grid == null or int(_grid.get_kind(_sel_floor, _sel_cell)) == Protocol.TILE_EMPTY:
		clear_selection()
		return
	var insp := get_node_or_null("Inspector")
	if insp == null or not insp.has_method("update_model"):
		return
	var model: Dictionary = TileInspector.build(_world, _sel_floor, _sel_cell)
	if model.is_empty():
		clear_selection()
		return
	insp.call("update_model", model)

## 旋转当前选中的建筑（S1 grid.rotate 校验/执行）：成功后刷新预制体朝向、高亮与属性栏。
func rotate_selected() -> bool:
	if not has_selection() or _grid == null or not _grid.has_method("rotate"):
		return false
	var f: int = _sel_floor
	var anchor: Vector2i = _sel_cell
	var kind: int = int(_grid.get_kind(f, anchor))
	if kind == Protocol.TILE_EMPTY:
		clear_selection()
		return false
	if not bool(_grid.rotate(f, anchor)):
		_refresh_inspector(true)
		return false
	_step_sim()
	_apply_rotated_visual(f, anchor, kind)
	_refresh_stair_openings()
	_rebuild_selection_highlight()
	_refresh_inspector(true)
	return true

## 旋转成功后重建该物体的预制体：移除旧视觉 → 按新 dir 重新生成；店铺旋转若腾出步行街格一并补上视觉。
func _apply_rotated_visual(floor_i: int, anchor: Vector2i, kind: int) -> void:
	var idx := _tile_entry_at(floor_i, anchor)
	if idx < 0 and kind == Protocol.TILE_ELEVATOR:
		for i in range(_tiles.size() - 1, -1, -1):
			var ti: Dictionary = _tiles[i]
			if int(ti.get("kind", -1)) == Protocol.TILE_ELEVATOR and ti.get("cell", Vector2i(-1, -1)) == anchor:
				idx = i
				break
	if idx < 0:
		return
	var t: Dictionary = _tiles[idx]
	var old_dir := int(t.get("dir", 0))
	var new_dir: int = int(_grid.get_dir(floor_i, anchor))
	if kind == Protocol.TILE_BRIDGE_BELT:
		_remove_bridge_visual(floor_i, anchor, old_dir, int(t.get("span", 1)))
	else:
		_remove_tile_visual(floor_i, anchor)
	t["dir"] = new_dir
	_spawn_tile_visual(t)
	if kind == Protocol.TILE_SHOP:
		_sync_missing_walkway_tiles(floor_i)

## 店铺旋转后旧 footprint 里被补成步行街的格子在 _tiles 中没有记录，这里补记录与视觉。
func _sync_missing_walkway_tiles(floor_i: int) -> void:
	if _grid == null or floor_i < 0 or floor_i >= _floors:
		return
	var have: Dictionary = {}
	for t in _tiles:
		if int(t.get("floor", -1)) == floor_i:
			have[t.get("cell", Vector2i(-1, -1))] = true
	for y in _h:
		for x in _w:
			var c := Vector2i(x, y)
			if have.has(c):
				continue
			if int(_grid.get_kind(floor_i, c)) != Protocol.TILE_NPC_FLOOR:
				continue
			var nt := {"floor": floor_i, "cell": c, "kind": Protocol.TILE_NPC_FLOOR, "dir": Protocol.DIR_NONE}
			_tiles.append(nt)
			_spawn_tile_visual(nt)

func _on_inspector_action(action_id: String) -> void:
	match action_id:
		"rotate":
			rotate_selected()
		"demolish":
			if has_selection():
				var f: int = _sel_floor
				var c: Vector2i = _sel_cell
				if demolish_at(c, f):
					print("[belt_preview] 拆除 %dF (%d,%d)" % [f + 1, c.x, c.y])
				clear_selection()

## 移除某格（该层）的预制体节点；垂直带的立柱/开口名字带该格所在楼层号，一并处理。
##   - 本层：平带/分流器/合流器、上行立柱（VerticalBeltUp_）、下行开口（VerticalBeltHole_）；
##   - 下一层：下行立柱（VerticalBeltDown_）；上一层：上行带的开口（VerticalBeltHole_，同名不同层）。
func _remove_tile_visual(floor_i: int, cell: Vector2i) -> void:
	var f := floor_i + 1
	var suffix := "%d_%d_%d" % [f, cell.x, cell.y]
	if floor_i >= 0 and floor_i < _floor_roots.size():
		var fr: Node3D = _floor_roots[floor_i]
		for prefix in ["Belt_", "Splitter_", "Merger_", "VerticalBeltUp_", "VerticalBeltHole_", "NpcFloor_", "Shop_", "Source_", "Machine_", "Farm_", "Stairs_", "StairsDouble_", "Wall_", "Wall2_", "Wall4_", "Door_", "Column_", "Entrance_", "Exit_"]:
			var n := fr.get_node_or_null(prefix + suffix)
			if n != null:
				fr.remove_child(n)
				n.queue_free()
	# 电梯竖井贯穿所有楼层：任意一层拆除都要移除每层的井道预制体
	for fi_e in _floor_roots.size():
		var fr_e: Node3D = _floor_roots[fi_e]
		var en := fr_e.get_node_or_null("Elevator_%d_%d_%d" % [fi_e + 1, cell.x, cell.y])
		if en != null:
			fr_e.remove_child(en)
			en.queue_free()
	# 楼顶电梯机房（每个井道一个）：随竖井一起移除
	if _floor_roots.size() > _floors:
		var roof_fr: Node3D = _floor_roots[_floors]
		var mr := roof_fr.get_node_or_null("ElevatorMachine_%d_%d" % [cell.x, cell.y])
		if mr != null:
			roof_fr.remove_child(mr)
			mr.queue_free()
	# 电梯轿厢（每个井道一个）：随竖井一起移除
	var car_name := "ElevatorCar_%d_%d" % [cell.x, cell.y]
	if _elevator_cars_root != null and is_instance_valid(_elevator_cars_root):
		var ecar := _elevator_cars_root.get_node_or_null(car_name)
		if ecar != null:
			_elevator_cars_root.remove_child(ecar)
			ecar.queue_free()
	_elevator_cars.erase(cell)
	if floor_i - 1 >= 0 and floor_i - 1 < _floor_roots.size():
		var fr_down: Node3D = _floor_roots[floor_i - 1]
		var dn := fr_down.get_node_or_null("VerticalBeltDown_" + suffix)
		if dn != null:
			fr_down.remove_child(dn)
			dn.queue_free()
	if floor_i + 1 >= 0 and floor_i + 1 < _floor_roots.size():
		var fr_up: Node3D = _floor_roots[floor_i + 1]
		var hole_up := fr_up.get_node_or_null("VerticalBeltHole_" + suffix)
		if hole_up != null:
			fr_up.remove_child(hole_up)
			hole_up.queue_free()
		var opening_up := fr_up.get_node_or_null("StairsOpening_" + suffix)
		if opening_up != null:
			fr_up.remove_child(opening_up)
			opening_up.queue_free()

## 刷新楼梯间在上一层的楼板开口视觉：每个楼梯间锚点在其上一层同坐标放 2×3 开口预制体；
## 若上一层同 footprint 已全部被续接的楼梯间占据，则不显示开口（楼梯预制体本身盖住）。
func _refresh_stair_openings() -> void:
	if _grid == null or _floor_roots.is_empty():
		return
	var wanted: Dictionary = {}
	for t in _tiles:
		var tk_st := int(t.get("kind", -1))
		if tk_st != Protocol.TILE_STAIRS and tk_st != Protocol.TILE_STAIRS_DOUBLE:
			continue
		var f: int = int(t["floor"])
		var anchor: Vector2i = t["cell"]
		if f + 1 < 0 or f + 1 >= _floor_roots.size():
			continue
		var cells: Array = []
		if _grid.has_method("get_cells"):
			var raw = _grid.get_cells(f, anchor)
			if raw is Array:
				cells = raw
		var covered := not cells.is_empty()
		if covered:
			for c in cells:
				var uk_st := int(_grid.get_kind(f + 1, c))
				if uk_st != Protocol.TILE_STAIRS and uk_st != Protocol.TILE_STAIRS_DOUBLE:
					covered = false
					break
		if covered:
			continue
		var nm := "StairsOpening_%d_%d_%d" % [f + 1, anchor.x, anchor.y]
		var sdir := _stairs_dir(f, anchor, int(t.get("dir", 0)))
		wanted[nm] = [f + 1, anchor, sdir, tk_st]
	for fi in _floor_roots.size():
		var fr := _floor_roots[fi]
		var kids := fr.get_children()
		for ch in kids:
			var cnm := String(ch.name)
			if not cnm.begins_with("StairsOpening_"):
				continue
			if not wanted.has(cnm) or int((wanted[cnm] as Array)[0]) != fi:
				fr.remove_child(ch)
				ch.queue_free()
	for nm in wanted.keys():
		var info: Array = wanted[nm]
		var fa: int = int(info[0])
		var anchor2: Vector2i = info[1]
		var sdir2: int = int(info[2])
		var skind2: int = int(info[3]) if info.size() > 3 else Protocol.TILE_STAIRS
		var fr2 := _floor_roots[fa]
		if fr2.get_node_or_null(String(nm)) != null:
			continue
		var op_prefab: PackedScene = PREFAB_STAIRS_DOUBLE_OPENING if skind2 == Protocol.TILE_STAIRS_DOUBLE else PREFAB_STAIRS_OPENING
		var node := op_prefab.instantiate() as Node3D
		if node == null:
			continue
		node.name = String(nm)
		if skind2 == Protocol.TILE_STAIRS_DOUBLE:
			_stairs_double_visual_transform(node, _cell_local(anchor2), sdir2)
		else:
			_stairs_visual_transform(node, _cell_local(anchor2), sdir2)
		fr2.add_child(node)
	_refresh_floor_holes()

## 收集 mall_map_preview 每层 Rooms 下各 Room 单元的 Floor 网格（8×8 楼板），供楼梯间开口挖洞使用。
func _collect_floor_meshes() -> void:
	_floor_meshes.clear()
	if _mall == null or not is_instance_valid(_mall):
		return
	var floors_root := _mall.get_node_or_null("Map/Floors")
	if floors_root == null:
		return
	for fi in _floors:
		var fnode := floors_root.get_node_or_null("Floor_%d" % (fi + 1))
		if fnode == null:
			continue
		var rooms := fnode.get_node_or_null("Rooms")
		if rooms == null:
			continue
		var meshes: Array = []
		for room in rooms.get_children():
			var fm := room.get_node_or_null("Floor") as MeshInstance3D
			if fm != null:
				meshes.append(fm)
		if not meshes.is_empty():
			_floor_meshes[fi] = meshes
	# 屋顶层（index = _floors）：顶层 Floor_N/Roof 下的 roof_unit 屋面板，也可被楼梯/电梯井挖洞
	if _floors > 0:
		var top_node := floors_root.get_node_or_null("Floor_%d" % _floors)
		if top_node != null:
			var roof_root := top_node.get_node_or_null("Roof")
			if roof_root != null:
				var rmeshes: Array = []
				for rc in roof_root.get_children():
					var rm := rc.get_node_or_null("Roof") as MeshInstance3D
					if rm != null:
						rmeshes.append(rm)
				if not rmeshes.is_empty():
					_floor_meshes[_floors] = rmeshes

## 按当前楼梯间位置刷新每层楼板洞口：把上一层对应 2×3 / 3×2 区域的世界 XZ 矩形写入 floor_with_holes 材质，
## 让楼板片元被丢弃（真正透出下一层的楼梯/地面）；没有洞口的楼层恢复原始地板材质。
func _refresh_floor_holes() -> void:
	if _grid == null:
		return
	var holes_by_floor: Dictionary = {}
	_walk_roof_holes.clear()
	for t in _tiles:
		var hk_st := int(t.get("kind", -1))
		var anchor: Vector2i = t["cell"]
		var f: int = int(t["floor"])
		if hk_st == Protocol.TILE_ELEVATOR:
			# 电梯井：贯穿所有楼层并延伸穿出屋顶，2F 及以上楼板 + 屋面板同 footprint 全部去掉（1F 保留楼板作井底）
			var ecells: Array = []
			if _grid.has_method("get_cells"):
				var eraw = _grid.get_cells(f, anchor)
				if eraw is Array:
					ecells = eraw
			if ecells.is_empty():
				continue
			var erect := _cells_hole_rect(ecells)
			for above_e in range(1, _floor_roots.size()):
				if not holes_by_floor.has(above_e):
					holes_by_floor[above_e] = []
				(holes_by_floor[above_e] as Array).append(erect)
			if _floor_roots.size() > _floors:
				for ec in ecells:
					_walk_roof_holes[ec] = true
			continue
		if hk_st != Protocol.TILE_STAIRS and hk_st != Protocol.TILE_STAIRS_DOUBLE:
			continue
		var above := f + 1
		if above < 0 or above >= _floor_roots.size():
			continue
		var cells: Array = []
		if _grid.has_method("get_cells"):
			var raw = _grid.get_cells(f, anchor)
			if raw is Array:
				cells = raw
		if cells.is_empty():
			continue
		var rect := _cells_hole_rect(cells)
		if not holes_by_floor.has(above):
			holes_by_floor[above] = []
		(holes_by_floor[above] as Array).append(rect)
		if above == _floors:
			for sc in cells:
				_walk_roof_holes[sc] = true
	for fi in _floor_roots.size():
		var meshes: Array = _floor_meshes.get(fi, [])
		if meshes.is_empty():
			continue
		var holes: Array = holes_by_floor.get(fi, [])
		if holes.is_empty():
			if _floor_hole_orig.has(fi):
				for e in _floor_hole_orig[fi]:
					var om: MeshInstance3D = e[0]
					if is_instance_valid(om):
						om.material_override = e[1]
				_floor_hole_orig.erase(fi)
			continue
		var mat: ShaderMaterial = null
		if _floor_hole_mats.has(fi):
			mat = _floor_hole_mats[fi]
		else:
			mat = FLOOR_HOLES_MAT.duplicate() as ShaderMaterial
			if fi == _floors:
				# 屋顶层沿用屋顶板配色，而不是深色室内楼板色
				mat.set_shader_parameter("base_color", ROOF_LEVEL_COLOR)
			_floor_hole_mats[fi] = mat
		var count: int = mini(holes.size(), 16)
		var packed := PackedVector4Array()
		for i in count:
			packed.append(holes[i])
		mat.set_shader_parameter("hole_count", count)
		mat.set_shader_parameter("holes", packed)
		if not _floor_hole_orig.has(fi):
			var orig_list: Array = []
			for m in meshes:
				var mm: MeshInstance3D = m
				orig_list.append([mm, mm.material_override])
				mm.material_override = mat
			_floor_hole_orig[fi] = orig_list
		else:
			for e2 in _floor_hole_orig[fi]:
				var mm2: MeshInstance3D = e2[0]
				if is_instance_valid(mm2):
					mm2.material_override = mat

## 一组格子在世界 XZ 平面的外接矩形（供楼板挖洞 shader 使用：x0, z0, x1, z1）。
func _cells_hole_rect(cells: Array) -> Vector4:
	var minx := 1.0e9
	var maxx := -1.0e9
	var miny := 1.0e9
	var maxy := -1.0e9
	for c in cells:
		var cv: Vector2i = c
		minx = minf(minx, float(cv.x))
		maxx = maxf(maxx, float(cv.x))
		miny = minf(miny, float(cv.y))
		maxy = maxf(maxy, float(cv.y))
	# 格子 (x,y) 中心 = (x - w/2 + 0.5, y - h/2 + 0.5)，每格边长 1 → 矩形边界如下
	return Vector4(
		minx - float(_w) * 0.5,
		miny - float(_h) * 0.5,
		maxx + 1.0 - float(_w) * 0.5,
		maxy + 1.0 - float(_h) * 0.5
	)

# ---- 悬停预览（绿=可放 / 红=不可放；拆除只在有格子的位置显示红色方块） ----

func _ensure_hover_root() -> void:
	if _hover_root != null and is_instance_valid(_hover_root):
		return
	_hover_root = Node3D.new()
	_hover_root.name = "HoverPreview"
	add_child(_hover_root)

func _hover_mat(valid: bool, accent: bool) -> StandardMaterial3D:
	var key := "%s:%s" % [valid, accent]
	if _hover_mats.has(key):
		return _hover_mats[key]
	var col: Color = Color(0.22, 0.95, 0.42) if valid else Color(1.0, 0.24, 0.22)
	col.a = 0.94 if accent else 0.52
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.render_priority = 1
	_hover_mats[key] = m
	return m

func _clear_hover() -> void:
	if _hover_node != null and is_instance_valid(_hover_node):
		var parent := _hover_node.get_parent()
		if parent != null:
			parent.remove_child(_hover_node)
		_hover_node.queue_free()
	_hover_node = null
	_hover_sig = ""
	_hover_cell = Vector2i(-1, -1)
	_hover_valid = false

## 屏幕坐标 → 当前俯视楼层上的格子（只在楼层俯视下有效；鸟瞰/越界返回 (-1, -1)）。
func _pick_cell(screen_pos: Vector2) -> Vector2i:
	if _mall == null or not is_instance_valid(_mall) or not _mall.has_method("get_view_mode"):
		return Vector2i(-1, -1)
	if String(_mall.call("get_view_mode")) != "floor":
		return Vector2i(-1, -1)
	var vp := get_viewport()
	if vp == null:
		return Vector2i(-1, -1)
	var cam := vp.get_camera_3d()
	if cam == null:
		return Vector2i(-1, -1)
	var f := _current_floor()
	var plane := Plane(Vector3.UP, float(f) * _story)
	var origin: Vector3 = cam.project_ray_origin(screen_pos)
	var normal: Vector3 = cam.project_ray_normal(screen_pos)
	var hit = plane.intersects_ray(origin, normal)
	if not (hit is Vector3):
		return Vector2i(-1, -1)
	var p: Vector3 = hit
	var cx := int(round(p.x + float(_w) / 2.0 - 0.5))
	var cy := int(round(p.z + float(_h) / 2.0 - 0.5))
	if cx < 0 or cx >= _w or cy < 0 or cy >= _h:
		return Vector2i(-1, -1)
	return Vector2i(cx, cy)

func _update_hover_from_mouse() -> void:
	if not _built or _current_tool == "" or not _mouse_seen:
		_clear_hover()
		return
	_set_hover(_pick_cell(_mouse_pos))

## 设置悬停格并按 (楼层, 格, 工具, 方向, 是否可放) 的签名重建预览节点（签名不变则不动）。
func _set_hover(cell: Vector2i) -> void:
	if not _built or _current_tool == "" or _grid == null or cell.x < 0 or cell.y < 0 or cell.x >= _w or cell.y >= _h:
		_clear_hover()
		return
	var f := _current_floor()
	var kind: int = int((TOOLS[_current_tool] as Dictionary).get("kind", -1))
	var dir: int = _tool_dir
	var valid := false
	var meta := _tool_meta(kind)
	if kind < 0:
		valid = int(_grid.get_kind(f, cell)) != Protocol.TILE_EMPTY
	else:
		var chk = _grid.can_place(f, cell, kind, dir, meta)
		valid = chk is Dictionary and bool((chk as Dictionary).get("ok", false))
	var sig := "%d:%d:%d:%s:%d:%d:%d:%s:%s" % [f, cell.x, cell.y, _current_tool, dir, 1 if valid else 0, _bridge_span if kind == Protocol.TILE_BRIDGE_BELT else 0, _current_shop_id() if kind == Protocol.TILE_SHOP else "", _current_machine_id() if kind == Protocol.TILE_MACHINE else ""]
	_hover_cell = cell
	_hover_valid = valid
	if sig == _hover_sig:
		return
	_clear_hover()
	_hover_cell = cell
	_hover_valid = valid
	_hover_sig = sig
	if kind < 0 and not valid:
		return
	var node := _make_hover_node(kind, dir, valid)
	if node == null:
		return
	node.name = "Hover_" + _current_tool
	var local := _cell_local(cell)
	node.position = Vector3(local.x, float(f) * _story, local.z)
	if kind == Protocol.TILE_STAIRS or kind == Protocol.TILE_ELEVATOR:
		_stairs_visual_transform(node, node.position, dir)
	elif kind == Protocol.TILE_STAIRS_DOUBLE:
		_stairs_double_visual_transform(node, node.position, dir)
	elif _is_wall_like_kind(kind):
		_wall_visual_transform(node, node.position, kind, dir)
	_ensure_hover_root()
	_hover_root.add_child(node)
	_hover_node = node

## 跨带悬停预览：按跨越格数拼出整条跨带（上坡 1 格 + 平跨 span 格 + 下坡 1 格），每块套绿/红高亮材质。
func _make_bridge_hover_node(dir: int, span: int, valid: bool) -> Node3D:
	var root := Node3D.new()
	var dv: Vector2i = Protocol.DIR_VECTORS[dir] if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST else Vector2i(1, 0)
	var yaw := _bridge_yaw(dir)
	var pieces: Array = [[PREFAB_BRIDGE_RAMP_UP, 0]]
	for i in range(1, span + 1):
		pieces.append([PREFAB_BRIDGE_SPAN, i])
	pieces.append([PREFAB_BRIDGE_RAMP_DOWN, span + 1])
	for p in pieces:
		var packed: PackedScene = p[0]
		var off: int = int(p[1])
		var piece := packed.instantiate() as Node3D
		if piece == null:
			continue
		piece.position = Vector3(float(dv.x * off), 0.0, float(dv.y * off))
		piece.rotation.y = yaw
		if piece.has_method("apply_hover_materials"):
			piece.call("apply_hover_materials", _hover_mat(valid, false), _hover_mat(valid, true))
		root.add_child(piece)
	return root

## 悬停预览节点：实例化真正的预制体（与放置后外观一致），套绿/红高亮材质。
func _make_hover_node(kind: int, dir: int, valid: bool) -> Node3D:
	var node: Node3D = null
	if kind < 0:
		node = PREFAB_HOVER_DEMOLISH.instantiate() as Node3D
	elif kind == Protocol.TILE_BELT:
		node = PREFAB_BELT.instantiate() as Node3D
	elif kind == Protocol.TILE_SPLITTER:
		node = PREFAB_SPLITTER.instantiate() as Node3D
	elif kind == Protocol.TILE_MERGER:
		node = PREFAB_MERGER.instantiate() as Node3D
	elif kind == Protocol.TILE_VERTICAL_BELT:
		if dir == Protocol.VERT_DOWN:
			node = PREFAB_VERTICAL_BELT_HOLE.instantiate() as Node3D
		else:
			node = PREFAB_VERTICAL_BELT_TALL.instantiate() as Node3D
	elif kind == Protocol.TILE_BRIDGE_BELT:
		return _make_bridge_hover_node(dir, _bridge_span, valid)
	elif kind == Protocol.TILE_NPC_FLOOR:
		node = PREFAB_NPC_WALKWAY.instantiate() as Node3D
	elif kind == Protocol.TILE_SHOP:
		node = _shop_prefab(_current_shop_id()).instantiate() as Node3D
		if node != null:
			if node.has_method("configure"):
				node.call("configure", _current_shop_id())
			if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST:
				node.rotation.y = _bridge_yaw(dir)
	elif kind == Protocol.TILE_SOURCE:
		node = PREFAB_SOURCE.instantiate() as Node3D
	elif kind == Protocol.TILE_MACHINE:
		var hmid := _current_machine_id()
		if hmid == "farm":
			node = PREFAB_FARM.instantiate() as Node3D
		else:
			node = PREFAB_MACHINE.instantiate() as Node3D
			if node != null and hmid != "" and node.has_method("configure"):
				node.call("configure", hmid)
		if node != null and dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST:
			node.rotation.y = _bridge_yaw(dir)
	elif kind == Protocol.TILE_STAIRS:
		node = PREFAB_STAIRS.instantiate() as Node3D
	elif kind == Protocol.TILE_STAIRS_DOUBLE:
		node = PREFAB_STAIRS_DOUBLE.instantiate() as Node3D
	elif kind == Protocol.TILE_ELEVATOR:
		node = PREFAB_ELEVATOR_SHAFT.instantiate() as Node3D
		if node != null:
			var hcar := PREFAB_ELEVATOR_CAR.instantiate() as Node3D
			if hcar != null:
				hcar.name = "Car"
				node.add_child(hcar)
	elif kind == Protocol.TILE_WALL:
		node = PREFAB_MALL_WALL_1.instantiate() as Node3D
	elif kind == Protocol.TILE_WALL_2:
		node = PREFAB_MALL_WALL_2.instantiate() as Node3D
	elif kind == Protocol.TILE_WALL_4:
		node = PREFAB_MALL_WALL_4.instantiate() as Node3D
	elif kind == Protocol.TILE_DOOR:
		node = PREFAB_MALL_DOOR.instantiate() as Node3D
	elif kind == Protocol.TILE_COLUMN:
		node = PREFAB_MALL_COLUMN.instantiate() as Node3D
	if node == null:
		return null
	if kind == Protocol.TILE_VERTICAL_BELT and node.has_method("configure"):
		node.call("configure", dir)
	elif kind != Protocol.TILE_SHOP and kind >= 0 and node.has_method("set_arrow_dir"):
		node.call("set_arrow_dir", dir)
	if node.has_method("apply_hover_materials"):
		node.call("apply_hover_materials", _hover_mat(valid, false), _hover_mat(valid, true))
	return node

# ============================================================================
# 构建：模拟世界 + 预制体实例化
# ============================================================================

func _build() -> void:
	_built = false
	_place_failures = 0
	var map_doc = _read_json(MALL_MAP_PATH)
	var demo_doc = _read_json(DEMO_PATH)
	if not (map_doc is Dictionary) or not (demo_doc is Dictionary):
		push_warning("[belt_preview] 地图或演示数据缺失/格式错误")
		return
	var map_d: Dictionary = map_doc
	var demo_d: Dictionary = demo_doc

	# ---- 商场尺寸：与 mall_map.json / gen_map_preview.gd 一致 ----
	var room_size := int(map_d.get("room_size", 8))
	var units: Array = map_d.get("units", [])
	var units_h: int = units.size()
	var units_w := 0
	for r in units:
		units_w = maxi(units_w, String(r).length())
	_w = units_w * room_size
	_h = units_h * room_size
	_story = float(map_d.get("story_height", 1.68))
	_floors = 0
	var tiers = map_d.get("floor_tiers", [])
	if tiers is Array and not tiers.is_empty():
		for t in tiers:
			if t is Dictionary:
				_floors += maxi(1, int((t as Dictionary).get("floors", 1)))
	if _floors <= 0:
		_floors = 1
	_room_size = room_size
	_build_floor_rows(units, units_w, units_h, tiers)
	if _w <= 0 or _h <= 0:
		push_warning("[belt_preview] 商场尺寸非法")
		return

	# ---- 模拟世界：S1 楼层网格重建为商场尺寸（80×48 × 10 层），再通过命令放置演示布局 ----
	_world = SimWorld.new(int(demo_d.get("seed", 1)))
	if not _world.setup("res://src/data"):
		push_warning("[belt_preview] SimWorld setup 失败")
		return
	_grid = _world.get_system("S1_grid")
	_belt = _world.get_system("S2_belt")
	_vertical = _world.get_system("S3_vertical_belt")
	var econ = _world.get_system("S9_economy")
	if econ != null and econ.has_method("add_cash"):
		econ.add_cash(100000)
	# 预览场景默认从白班开始（顾客/NPC 可立即光顾；主流程的昼夜仍由 S10 正常推进）
	var day_sys = _world.get_system("S10_day_cycle")
	if day_sys != null and day_sys.has_method("from_dict"):
		day_sys.from_dict({"day": 1, "phase": Protocol.PHASE_DAY, "phase_tick": 0, "day_ticks": 6000, "night_ticks": 6000, "tick_rate": 10})
	# 预览场景的顾客/NPC 统一由 S12_ai_npc 行为树控制；关闭 S8 旧版按需求自动生成普通顾客
	var s8_old = _world.get_system("S8_customer")
	if s8_old != null and s8_old.has_method("set_auto_spawn"):
		s8_old.call("set_auto_spawn", false)
	var s12_ai = _world.get_system("S12_ai_npc")
	if s12_ai != null and s12_ai.has_method("set_ambient_enabled"):
		s12_ai.call("set_ambient_enabled", true)
	# ---- 楼层网格重建：当前不施加建造范围限制（不传 buildable 掩码，整层 80×48 格都可建）----
	var sizes: Array = []
	for fi in _floors:
		sizes.append(Vector2i(_w, _h))
	if _grid == null or not _grid.reset_layout(sizes):
		push_warning("[belt_preview] 楼层网格重建失败")
		return

	_tiles.clear()
	# 先铺默认 NPC 步行街路线（放在店铺之前，店铺放置校验才能看到临街的步行街地板）；
	# 演示数据里放在步行街格上的入口/出口单格建筑不覆盖成步行街地板。
	var pre_skip: Dictionary = {}
	for t0 in demo_d.get("tiles", []):
		if not (t0 is Dictionary):
			continue
		var k0 := String((t0 as Dictionary).get("kind", ""))
		if k0 != "entrance" and k0 != "exit":
			continue
		var c0 = (t0 as Dictionary).get("cell", null)
		if c0 is Array and (c0 as Array).size() >= 2:
			pre_skip[Vector3i(int((t0 as Dictionary).get("floor", 0)), int(c0[0]), int(c0[1]))] = true
	_queue_default_npc_route(demo_d, pre_skip)
	for t in demo_d.get("tiles", []):
		if not (t is Dictionary):
			continue
		var td: Dictionary = t
		var cell_raw = td.get("cell", null)
		if not (cell_raw is Array) or (cell_raw as Array).size() < 2:
			continue
		var kind: int = int(KIND_NAMES.get(String(td.get("kind", "")), -1))
		if kind < 0:
			push_warning("[belt_preview] 未知格子: %s" % str(td))
			continue
		var dir: int = Protocol.DIR_NONE
		if kind == Protocol.TILE_STAIRS or kind == Protocol.TILE_STAIRS_DOUBLE or kind == Protocol.TILE_ELEVATOR:
			# 楼梯间 / 双跑楼梯间 / 电梯支持旋转朝向；JSON 未写 dir 时按默认 dir 0
			if td.has("dir"):
				var sdir_val: int = int(DIR_NAMES.get(String(td.get("dir", "")), -1))
				if sdir_val >= Protocol.DIR_NORTH and sdir_val <= Protocol.DIR_WEST:
					dir = sdir_val
		elif kind != Protocol.TILE_NPC_FLOOR:
			dir = int(DIR_NAMES.get(String(td.get("dir", "")), -1))
			if dir < 0:
				push_warning("[belt_preview] 未知方向: %s" % str(td))
				continue
		var entry := {
			"floor": int(td.get("floor", 0)),
			"cell": Vector2i(int(cell_raw[0]), int(cell_raw[1])),
			"kind": kind,
			"dir": dir,
		}
		var tile_meta := {}
		if kind == Protocol.TILE_BRIDGE_BELT:
			var sp_demo: int = clampi(int(td.get("span", 1)), 1, MAX_BRIDGE_SPAN)
			entry["span"] = sp_demo
			tile_meta = {"span": sp_demo}
		elif kind == Protocol.TILE_SHOP:
			var sid_demo := String(td.get("shop", "bakery"))
			entry["shop"] = sid_demo
			tile_meta = {"shop": sid_demo}
		elif kind == Protocol.TILE_MACHINE:
			var mid_demo := String(td.get("machine", ""))
			if mid_demo == "":
				var kname_demo := String(td.get("kind", ""))
				if kname_demo == "farm" or kname_demo == "mill" or kname_demo == "kneader" or kname_demo == "bread_oven" or kname_demo == "cake_oven":
					mid_demo = kname_demo
			if mid_demo == "":
				push_warning("[belt_preview] 机器格子缺少 machine 字段: %s" % str(td))
				continue
			entry["machine"] = mid_demo
			tile_meta = {"machine": mid_demo}
		_tiles.append(entry)
		_world.queue_command(Protocol.CMD_PLACE_TILE, {
			"floor": entry["floor"],
			"cell": entry["cell"],
			"kind": kind,
			"dir": dir,
			"meta": tile_meta,
		})
	# 可选示例步行街（--street-demo）：默认关闭，不影响普通演示布局与测试。
	if _has_user_arg("--street-demo"):
		_street_demo_tiles()
	_world.step()
	_world.drain_events()
	for t in _tiles:
		if int(_grid.get_kind(int(t["floor"]), t["cell"])) != int(t["kind"]):
			_place_failures += 1
			push_warning("[belt_preview] 放置失败: floor=%d cell=%s kind=%d dir=%d" % [int(t["floor"]), str(t["cell"]), int(t["kind"]), int(t["dir"])])

	# ---- 注入点（演示用：定期在带头生成物品）----
	_feeds.clear()
	for f in demo_d.get("feeds", []):
		if not (f is Dictionary):
			continue
		var fd: Dictionary = f
		var cell_raw2 = fd.get("cell", null)
		var items_arr = fd.get("items", [])
		if not (cell_raw2 is Array) or (cell_raw2 as Array).size() < 2 or not (items_arr is Array) or (items_arr as Array).is_empty():
			continue
		_feeds.append({
			"floor": int(fd.get("floor", 0)),
			"cell": Vector2i(int(cell_raw2[0]), int(cell_raw2[1])),
			"items": items_arr,
			"interval": maxi(1, int(fd.get("interval_ticks", 10))),
			"count": 0,
		})
	if _has_user_arg("--street-demo"):
		_street_demo_feeds()

	# ---- 视觉层：每层一个节点（y = floor * story_height），按布局实例化预制体 ----
	_build_visuals()
	# 预热：先空跑一段模拟（含注入），打开场景时闭环上已有物品在流动
	for _warm in WARMUP_TICKS:
		_step_sim()
	_update_items()
	_built = true
	print("[belt_preview] 传送带演示：%d 层 %dx%d 格，%d 个格子（放置失败 %d），%d 个注入点；F=鸟瞰/俯视 V=自由视角 Q/E=切层 空格=暂停 | 建造：1 传送带 2 分流器 3 合流器 4 垂直带 6 跨带([ / ] 调跨越格数) 7 步行街地板 J 进货口 U 农田 I 磨粉机 O 和面机 Y 面包炉 M 蛋糕炉 8 店铺(T 切换类型) 9 楼梯间 N 双跑楼梯 L 电梯(2×3竖井) Z 墙体1 C 墙体2 B 墙体4 H 门 K 柱 5/X 拆除 R 旋转 0/Esc 取消，G 第一人称调试 P 购买NPC，左键单击放置（也可点底部工具栏按钮）；无工具时左键单击建筑查看属性栏" % [_floors, _w, _h, _tiles.size(), _place_failures, _feeds.size()])

func _build_visuals() -> void:
	if _belt_root != null and is_instance_valid(_belt_root):
		remove_child(_belt_root)
		_belt_root.queue_free()
	_belt_root = Node3D.new()
	_belt_root.name = "BeltLayer"
	add_child(_belt_root)
	# 物品对象池单独挂在根下（不混进 BeltLayer 的楼层节点里）
	if _item_root != null and is_instance_valid(_item_root):
		remove_child(_item_root)
		_item_root.queue_free()
	_item_root = Node3D.new()
	_item_root.name = "ItemPool"
	add_child(_item_root)
	# 电梯轿厢根节点：挂在 BeltPreview 根下（不混进楼层节点，不随小人模式的楼层隐藏而消失）
	if _elevator_cars_root != null and is_instance_valid(_elevator_cars_root):
		remove_child(_elevator_cars_root)
		_elevator_cars_root.queue_free()
	_elevator_cars_root = Node3D.new()
	_elevator_cars_root.name = "ElevatorCars"
	add_child(_elevator_cars_root)
	_elevator_cars.clear()
	# AI NPC 渲染根（所有 NPC 共用 ai_npc 预制体）
	if _ai_npc_root != null and is_instance_valid(_ai_npc_root):
		remove_child(_ai_npc_root)
		_ai_npc_root.queue_free()
	_ai_npc_root = Node3D.new()
	_ai_npc_root.name = "AiNpcs"
	add_child(_ai_npc_root)
	_ai_npc_nodes.clear()
	_ai_npc_visible = 0
	_ai_npc_facing.clear()
	_ai_npc_yaw.clear()
	_item_nodes.clear()
	_item_visible = 0
	_floor_roots.clear()
	# 0.._floors-1 = 各楼层；额外一个 index=_floors 的屋顶层（y = _floors * story = 屋面板顶面），
	# 放楼顶楼梯开口框、电梯井顶部机房等屋顶层物体。
	for fi in _floors + 1:
		var fr := Node3D.new()
		fr.name = "Floor_%d" % (fi + 1)
		fr.position = Vector3(0.0, float(fi) * _story, 0.0)
		_belt_root.add_child(fr)
		_floor_roots.append(fr)
	_collect_floor_meshes()
	for t in _tiles:
		_spawn_tile_visual(t)
	_refresh_stair_openings()
	_item_mat_default = PrefabBase.shared_mat(ITEM_DEFAULT_COLOR, 0.20)
	for k in ITEM_COLORS.keys():
		_item_mats[k] = PrefabBase.shared_mat(ITEM_COLORS[k], 0.24)

func _spawn_tile_visual(t: Dictionary) -> void:
	var floor_i: int = int(t["floor"])
	var cell: Vector2i = t["cell"]
	var kind: int = int(t["kind"])
	var dir: int = int(t["dir"])
	if floor_i < 0 or floor_i >= _floor_roots.size():
		return
	var local_pos := _cell_local(cell)
	match kind:
		Protocol.TILE_BELT:
			_spawn_arrow(PREFAB_BELT, floor_i, local_pos, dir, "Belt_%d_%d_%d" % [floor_i + 1, cell.x, cell.y])
		Protocol.TILE_SPLITTER:
			_spawn_arrow(PREFAB_SPLITTER, floor_i, local_pos, dir, "Splitter_%d_%d_%d" % [floor_i + 1, cell.x, cell.y])
		Protocol.TILE_MERGER:
			_spawn_arrow(PREFAB_MERGER, floor_i, local_pos, dir, "Merger_%d_%d_%d" % [floor_i + 1, cell.x, cell.y])
		Protocol.TILE_BRIDGE_BELT:
			_spawn_bridge_visual(floor_i, cell, dir, int(t.get("span", 1)))
		Protocol.TILE_NPC_FLOOR:
			_spawn_plain(PREFAB_NPC_WALKWAY, floor_i, local_pos, "NpcFloor_%d_%d_%d" % [floor_i + 1, cell.x, cell.y])
		Protocol.TILE_SHOP:
			var sid := String(t.get("shop", ""))
			if sid == "":
				sid = _grid_shop_id(floor_i, cell)
			_spawn_shop(floor_i, cell, local_pos, dir, sid)
		Protocol.TILE_SOURCE:
			_spawn_arrow(PREFAB_SOURCE, floor_i, local_pos, dir, "Source_%d_%d_%d" % [floor_i + 1, cell.x, cell.y])
		Protocol.TILE_MACHINE:
			var mid_t := String(t.get("machine", ""))
			if mid_t == "":
				mid_t = _grid_machine_id(floor_i, cell)
			if mid_t == "farm":
				_spawn_farm(floor_i, cell, local_pos, dir)
			else:
				_spawn_machine(floor_i, cell, local_pos, dir, mid_t)
		Protocol.TILE_STAIRS:
			var sdir := _stairs_dir(floor_i, cell, dir)
			_spawn_stairs(floor_i, cell, local_pos, sdir)
		Protocol.TILE_STAIRS_DOUBLE:
			var sd_dir := _stairs_dir(floor_i, cell, dir)
			_spawn_stairs_double(floor_i, cell, local_pos, sd_dir)
		Protocol.TILE_ELEVATOR:
			_spawn_elevator_shaft(cell, dir, floor_i)
		Protocol.TILE_ENTRANCE:
			_spawn_plain(PREFAB_ENTRANCE, floor_i, local_pos, "Entrance_%d_%d_%d" % [floor_i + 1, cell.x, cell.y])
		Protocol.TILE_EXIT:
			_spawn_plain(PREFAB_EXIT, floor_i, local_pos, "Exit_%d_%d_%d" % [floor_i + 1, cell.x, cell.y])
		Protocol.TILE_WALL, Protocol.TILE_WALL_2, Protocol.TILE_WALL_4, Protocol.TILE_DOOR, Protocol.TILE_COLUMN:
			_spawn_wall(floor_i, cell, local_pos, kind, dir)
		Protocol.TILE_VERTICAL_BELT:
			if dir == Protocol.VERT_DOWN:
				# 下行段：竖井下格（传送带方格 + 方形立柱）画在下一层同坐标（F-1 层），本层（上格）画正方形开口。
				if floor_i - 1 >= 0:
					_spawn_vertical_part(PREFAB_VERTICAL_BELT_TALL, floor_i - 1, local_pos, Protocol.VERT_DOWN, "VerticalBeltDown_%d_%d_%d" % [floor_i + 1, cell.x, cell.y])
				_spawn_vertical_part(PREFAB_VERTICAL_BELT_HOLE, floor_i, local_pos, Protocol.VERT_DOWN, "VerticalBeltHole_%d_%d_%d" % [floor_i + 1, cell.x, cell.y])
			else:
				# 上行段：竖井下格（传送带方格 + 方形立柱）画在本层，上一层同坐标（对应格）画正方形开口。
				_spawn_vertical_part(PREFAB_VERTICAL_BELT_TALL, floor_i, local_pos, Protocol.VERT_UP, "VerticalBeltUp_%d_%d_%d" % [floor_i + 1, cell.x, cell.y])
				if floor_i + 1 < _floor_roots.size():
					_spawn_vertical_part(PREFAB_VERTICAL_BELT_HOLE, floor_i + 1, local_pos, Protocol.VERT_UP, "VerticalBeltHole_%d_%d_%d" % [floor_i + 1, cell.x, cell.y])

## 跨带视觉：锚点格放上坡段（BridgeUp_）、跨越的每一格放平跨段（BridgeSpan_）、落地格放下坡段（BridgeDown_）。
func _spawn_bridge_visual(floor_i: int, anchor: Vector2i, dir: int, span: int) -> void:
	if floor_i < 0 or floor_i >= _floor_roots.size():
		return
	var dv: Vector2i = Protocol.DIR_VECTORS[dir] if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST else Vector2i(1, 0)
	var yaw := _bridge_yaw(dir)
	var fr: Node3D = _floor_roots[floor_i]
	var fnum := floor_i + 1
	var sp: int = clampi(span, 1, MAX_BRIDGE_SPAN)
	var up_cell: Vector2i = anchor
	var up := PREFAB_BRIDGE_RAMP_UP.instantiate() as Node3D
	if up != null:
		up.name = "BridgeUp_%d_%d_%d" % [fnum, up_cell.x, up_cell.y]
		up.position = _cell_local(up_cell)
		up.rotation.y = yaw
		fr.add_child(up)
	for i in range(1, sp + 1):
		var sc: Vector2i = anchor + dv * i
		var seg := PREFAB_BRIDGE_SPAN.instantiate() as Node3D
		if seg != null:
			seg.name = "BridgeSpan_%d_%d_%d" % [fnum, sc.x, sc.y]
			seg.position = _cell_local(sc)
			seg.rotation.y = yaw
			fr.add_child(seg)
	var lc: Vector2i = anchor + dv * (sp + 1)
	var down := PREFAB_BRIDGE_RAMP_DOWN.instantiate() as Node3D
	if down != null:
		down.name = "BridgeDown_%d_%d_%d" % [fnum, lc.x, lc.y]
		down.position = _cell_local(lc)
		down.rotation.y = yaw
		fr.add_child(down)

func _remove_bridge_visual(floor_i: int, anchor: Vector2i, dir: int, span: int) -> void:
	if floor_i < 0 or floor_i >= _floor_roots.size():
		return
	var dv: Vector2i = Protocol.DIR_VECTORS[dir] if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST else Vector2i(1, 0)
	var fr: Node3D = _floor_roots[floor_i]
	var fnum := floor_i + 1
	var sp: int = clampi(span, 1, MAX_BRIDGE_SPAN)
	var names: Array = ["BridgeUp_%d_%d_%d" % [fnum, anchor.x, anchor.y]]
	for i in range(1, sp + 1):
		var sc: Vector2i = anchor + dv * i
		names.append("BridgeSpan_%d_%d_%d" % [fnum, sc.x, sc.y])
	var lc: Vector2i = anchor + dv * (sp + 1)
	names.append("BridgeDown_%d_%d_%d" % [fnum, lc.x, lc.y])
	for nm in names:
		var n := fr.get_node_or_null(String(nm))
		if n != null:
			fr.remove_child(n)
			n.queue_free()

## 垂直带的一个部件（竖井下格 tall / 上格 hole）挂到指定楼层节点上，并按方向配色（上行绿 / 下行蓝）。
func _spawn_vertical_part(packed: PackedScene, floor_i: int, local_pos: Vector3, dir: int, node_name: String) -> void:
	if floor_i < 0 or floor_i >= _floor_roots.size():
		return
	var node := packed.instantiate() as Node3D
	if node == null:
		return
	node.name = node_name
	node.position = local_pos
	if node.has_method("configure"):
		node.call("configure", dir)
	_floor_roots[floor_i].add_child(node)

func _spawn_arrow(packed: PackedScene, floor_i: int, local_pos: Vector3, dir: int, node_name: String) -> void:
	var node := packed.instantiate() as Node3D
	if node == null:
		return
	node.name = node_name
	node.position = local_pos
	if node.has_method("set_arrow_dir"):
		node.call("set_arrow_dir", dir)
	_floor_roots[floor_i].add_child(node)

## 无方向预制体（步行街地板 / 楼梯间 / 电梯）：直接挂到对应楼层节点。
func _spawn_plain(packed: PackedScene, floor_i: int, local_pos: Vector3, node_name: String) -> void:
	if floor_i < 0 or floor_i >= _floor_roots.size():
		return
	var node := packed.instantiate() as Node3D
	if node == null:
		return
	node.name = node_name
	node.position = local_pos
	_floor_roots[floor_i].add_child(node)

## 楼梯间方向：优先读 S1（楼梯间旋转后会更新 dir），否则用传入值；非法值按 0（2×3）。
func _stairs_dir(floor_i: int, cell: Vector2i, fallback: int) -> int:
	if _grid != null and _grid.has_method("get_dir"):
		var gd = _grid.get_dir(floor_i, cell)
		if gd is int or gd is float:
			var d := int(gd)
			if d >= 0 and d <= 3:
				return d
	if fallback >= 0 and fallback <= 3:
		return fallback
	return 0

## 楼梯间 / 开口预制体都是 2×3 几何（锚点在左上角格中心；本地低处朝 -Z、高处朝 +Z、宽 2 格沿 +X）：
## dir 表示「低处朝向」，四种朝向都映射到同一个以锚点为左上角的包围盒，且与网格 footprint 完全对齐：
##   - 北 (0)：yaw 0°，2×3（x 0..1, z 0..2）
##   - 东 (1)：yaw -90° + X 偏移 2，3×2（x 0..2, z 0..1）
##   - 南 (2)：yaw 180° + (X 1, Z 2) 偏移，2×3（x 0..1, z 0..2）
##   - 西 (3)：yaw +90° + Z 偏移 1，3×2（x 0..2, z 0..1）
func _stairs_visual_transform(node: Node3D, anchor_local: Vector3, dir: int) -> void:
	var d := dir
	if d < 0 or d > 3:
		d = 0
	match d:
		Protocol.DIR_EAST:
			node.position = anchor_local + Vector3(2.0, 0.0, 0.0)
			node.rotation.y = -PI * 0.5
		Protocol.DIR_SOUTH:
			node.position = anchor_local + Vector3(1.0, 0.0, 2.0)
			node.rotation.y = PI
		Protocol.DIR_WEST:
			node.position = anchor_local + Vector3(0.0, 0.0, 1.0)
			node.rotation.y = PI * 0.5
		_:
			node.position = anchor_local
			node.rotation.y = 0.0

func _spawn_stairs(floor_i: int, cell: Vector2i, local_pos: Vector3, dir: int) -> void:
	if floor_i < 0 or floor_i >= _floor_roots.size():
		return
	var node := PREFAB_STAIRS.instantiate() as Node3D
	if node == null:
		return
	node.name = "Stairs_%d_%d_%d" % [floor_i + 1, cell.x, cell.y]
	_stairs_visual_transform(node, local_pos, dir)
	_floor_roots[floor_i].add_child(node)

## 双跑楼梯间视觉变换（预制体本地 footprint 4 宽 × 3 深：x∈[-0.5,3.5], z∈[-0.5,2.5]，锚点在左上角格中心）：
##   - 北 (0)：yaw 0，pos=锚点 → 4 宽×3 深；
##   - 东 (1)：yaw -90°，pos=锚点+(2,0,0) → 3 宽×4 深；
##   - 南 (2)：yaw 180°，pos=锚点+(3,0,2) → 4 宽×3 深；
##   - 西 (3)：yaw +90°，pos=锚点+(0,0,3) → 3 宽×4 深。
func _stairs_double_visual_transform(node: Node3D, anchor_pos: Vector3, dir: int) -> void:
	var d := dir
	if d < 0 or d > 3:
		d = 0
	match d:
		Protocol.DIR_EAST:
			node.position = anchor_pos + Vector3(2.0, 0.0, 0.0)
			node.rotation.y = -PI * 0.5
		Protocol.DIR_SOUTH:
			node.position = anchor_pos + Vector3(3.0, 0.0, 2.0)
			node.rotation.y = PI
		Protocol.DIR_WEST:
			node.position = anchor_pos + Vector3(0.0, 0.0, 3.0)
			node.rotation.y = PI * 0.5
		_:
			node.position = anchor_pos
			node.rotation.y = 0.0

func _spawn_stairs_double(floor_i: int, cell: Vector2i, local_pos: Vector3, dir: int) -> void:
	if floor_i < 0 or floor_i >= _floor_roots.size():
		return
	var node := PREFAB_STAIRS_DOUBLE.instantiate() as Node3D
	if node == null:
		return
	node.name = "StairsDouble_%d_%d_%d" % [floor_i + 1, cell.x, cell.y]
	_stairs_double_visual_transform(node, local_pos, dir)
	_floor_roots[floor_i].add_child(node)

## 电梯竖井：贯穿所有楼层，每层同锚点 / 朝向生成一个 2×3 / 3×2 井道预制体（锚点为左上角格，视觉变换与楼梯间一致）。
## 电梯井：每层放一段井道预制体（Elevator_%d_%d_%d），整个竖井只在 ElevatorCars 下生成一个轿厢
## （ElevatorCar_x_y，可上下移动）；start_floor 是轿厢初始停靠层。
func _spawn_elevator_shaft(cell: Vector2i, dir: int, start_floor: int = 0) -> void:
	for fi in _floor_roots.size():
		if fi == _floors:
			# 屋顶层：电梯井顶部接一个吊索机房小房间（替代普通井道段）
			var mr := PREFAB_ELEVATOR_MACHINE_ROOM.instantiate() as Node3D
			if mr != null:
				mr.name = "ElevatorMachine_%d_%d" % [cell.x, cell.y]
				_stairs_visual_transform(mr, _cell_local(cell), dir)
				_floor_roots[fi].add_child(mr)
			continue
		var node := PREFAB_ELEVATOR_SHAFT.instantiate() as Node3D
		if node == null:
			continue
		node.name = "Elevator_%d_%d_%d" % [fi + 1, cell.x, cell.y]
		_stairs_visual_transform(node, _cell_local(cell), dir)
		_floor_roots[fi].add_child(node)
	if _elevator_cars_root == null or not is_instance_valid(_elevator_cars_root):
		return
	var car_name := "ElevatorCar_%d_%d" % [cell.x, cell.y]
	var old_car := _elevator_cars_root.get_node_or_null(car_name)
	if old_car != null:
		_elevator_cars_root.remove_child(old_car)
		old_car.queue_free()
	var car := PREFAB_ELEVATOR_CAR.instantiate() as Node3D
	if car == null:
		return
	car.name = car_name
	_stairs_visual_transform(car, _cell_local(cell), dir)
	var base_pos := car.position
	var f0 := clampi(start_floor, 0, maxi(0, _floors - 1))
	car.position = base_pos + Vector3(0.0, float(f0) * _story, 0.0)
	car.set_meta("floor", f0)
	_elevator_cars_root.add_child(car)
	_elevator_cars[cell] = {
		"node": car,
		"base_pos": base_pos,
		"dir": dir,
		"floor_y": float(f0),
		"target_floor": f0,
	}

## 请求某个电梯井的轿厢移动到目标层（调试小人乘电梯时调用；轿厢会沿竖井平滑升降）。
func request_elevator_car_move(anchor: Vector2i, target_floor: int) -> bool:
	if not _elevator_cars.has(anchor):
		return false
	var info: Dictionary = _elevator_cars[anchor]
	info["target_floor"] = clampi(target_floor, 0, maxi(0, _floors - 1))
	return true

func get_elevator_car(anchor: Vector2i) -> Node3D:
	if not _elevator_cars.has(anchor):
		return null
	var n = (_elevator_cars[anchor] as Dictionary).get("node", null)
	return n as Node3D if n != null and is_instance_valid(n) else null

func get_elevator_car_target_floor(anchor: Vector2i) -> int:
	if not _elevator_cars.has(anchor):
		return -1
	return int((_elevator_cars[anchor] as Dictionary).get("target_floor", 0))

func get_elevator_car_count() -> int:
	return _elevator_cars.size()

## 每帧推进所有电梯轿厢向目标层移动（层/秒）。
func _update_elevator_cars(delta: float) -> void:
	if _elevator_cars.is_empty():
		return
	for anchor in _elevator_cars.keys():
		var info: Dictionary = _elevator_cars[anchor]
		var node: Node3D = info.get("node", null)
		if node == null or not is_instance_valid(node):
			continue
		var cur_y: float = float(info.get("floor_y", 0.0))
		var target_y: float = float(int(info.get("target_floor", 0)))
		if absf(cur_y - target_y) > 0.0001:
			var step := ELEVATOR_CAR_FLOORS_PER_SECOND * delta
			if cur_y < target_y:
				cur_y = minf(target_y, cur_y + step)
			else:
				cur_y = maxf(target_y, cur_y - step)
			info["floor_y"] = cur_y
			var base_pos: Vector3 = info.get("base_pos", Vector3.ZERO)
			node.position = base_pos + Vector3(0.0, cur_y * _story, 0.0)
			node.set_meta("floor", clampi(int(round(cur_y)), 0, maxi(0, _floors - 1)))

## 墙体 / 门 / 承重柱工具格子判定。
func _is_wall_like_kind(kind: int) -> bool:
	return kind == Protocol.TILE_WALL or kind == Protocol.TILE_WALL_2 or kind == Protocol.TILE_WALL_4 or kind == Protocol.TILE_DOOR or kind == Protocol.TILE_COLUMN

## 墙体 / 门长度（格）：1 / 2 / 4；门 1；承重柱 1。
func _wall_length(kind: int) -> int:
	match kind:
		Protocol.TILE_WALL_2:
			return 2
		Protocol.TILE_WALL_4:
			return 4
	return 1

func _wall_prefab(kind: int) -> PackedScene:
	match kind:
		Protocol.TILE_WALL_2:
			return PREFAB_MALL_WALL_2
		Protocol.TILE_WALL_4:
			return PREFAB_MALL_WALL_4
		Protocol.TILE_DOOR:
			return PREFAB_MALL_DOOR
		Protocol.TILE_COLUMN:
			return PREFAB_MALL_COLUMN
	return PREFAB_MALL_WALL_1

func _wall_node_prefix(kind: int) -> String:
	match kind:
		Protocol.TILE_WALL_2:
			return "Wall2"
		Protocol.TILE_WALL_4:
			return "Wall4"
		Protocol.TILE_DOOR:
			return "Door"
		Protocol.TILE_COLUMN:
			return "Column"
	return "Wall"

## 墙体 / 门 / 柱视觉变换（anchor_pos 为锚点格中心的世界/楼层局部坐标，含楼层 y）：
## 预制体本地沿 +X 延伸、厚度沿 Z（原点在墙中心）。dir 表示贴哪条格边：
##   - N/S：横墙（长 L 沿 X），中心 = 锚点 + ((L-1)/2, 0, ∓0.5)，yaw 0；
##   - E/W：竖墙（长 L 沿 Z），中心 = 锚点 + (±0.5, 0, (L-1)/2)，yaw +90°；
##   - 承重柱：1×1 居中，无旋转。
func _wall_visual_transform(node: Node3D, anchor_pos: Vector3, kind: int, dir: int) -> void:
	if kind == Protocol.TILE_COLUMN:
		node.position = anchor_pos
		node.rotation.y = 0.0
		return
	var length := _wall_length(kind)
	var half_span := float(length - 1) * 0.5
	match dir:
		Protocol.DIR_EAST:
			node.position = anchor_pos + Vector3(0.5, 0.0, half_span)
			node.rotation.y = PI * 0.5
		Protocol.DIR_WEST:
			node.position = anchor_pos + Vector3(-0.5, 0.0, half_span)
			node.rotation.y = PI * 0.5
		Protocol.DIR_SOUTH:
			node.position = anchor_pos + Vector3(half_span, 0.0, 0.5)
			node.rotation.y = 0.0
		_:
			node.position = anchor_pos + Vector3(half_span, 0.0, -0.5)
			node.rotation.y = 0.0

func _spawn_wall(floor_i: int, cell: Vector2i, local_pos: Vector3, kind: int, dir: int) -> void:
	if floor_i < 0 or floor_i >= _floor_roots.size():
		return
	var node := _wall_prefab(kind).instantiate() as Node3D
	if node == null:
		return
	node.name = "%s_%d_%d_%d" % [_wall_node_prefix(kind), floor_i + 1, cell.x, cell.y]
	_wall_visual_transform(node, local_pos, kind, dir)
	_floor_roots[floor_i].add_child(node)

## 店铺预制体：按店铺类型 configure（配色 / 陈列商品），根节点绕 Y 旋转到 dir 朝向（本地 +X = 店门方向）。
func _shop_prefab(shop_id: String) -> PackedScene:
	match shop_id:
		"toast_shop":
			return PREFAB_SHOP_TOAST
		"cake_shop":
			return PREFAB_SHOP_CAKE
		"dessert_shop":
			return PREFAB_SHOP_DESSERT
	return PREFAB_SHOP

## 机器预制体：按机器 id 配色（machine_prefab.configure），本地 +X 为出料方向 → 按 dir 绕 Y 旋转。
func _spawn_machine(floor_i: int, cell: Vector2i, local_pos: Vector3, dir: int, mid: String) -> void:
	if floor_i < 0 or floor_i >= _floor_roots.size():
		return
	var node := PREFAB_MACHINE.instantiate() as Node3D
	if node == null:
		return
	node.name = "Machine_%d_%d_%d" % [floor_i + 1, cell.x, cell.y]
	node.position = local_pos
	if mid != "" and node.has_method("configure"):
		node.call("configure", mid)
	if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST:
		node.rotation.y = _bridge_yaw(dir)
	_floor_roots[floor_i].add_child(node)

## 微型农田预制体（2×2，本地 +X = 正面出料口）：放在锚点格中心，按 dir 绕 Y 旋转。
func _spawn_farm(floor_i: int, cell: Vector2i, local_pos: Vector3, dir: int) -> void:
	if floor_i < 0 or floor_i >= _floor_roots.size():
		return
	var node := PREFAB_FARM.instantiate() as Node3D
	if node == null:
		return
	node.name = "Farm_%d_%d_%d" % [floor_i + 1, cell.x, cell.y]
	node.position = local_pos
	if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST:
		node.rotation.y = _bridge_yaw(dir)
	_floor_roots[floor_i].add_child(node)

## 从 S1 读取某格机器类型（重建视觉时 t 里没带 machine 的情况）。
func _grid_machine_id(floor_i: int, cell: Vector2i) -> String:
	if _grid != null and _grid.has_method("get_machine_id"):
		var mid = _grid.get_machine_id(floor_i, cell)
		if mid is String and String(mid) != "":
			return String(mid)
	return ""

func _spawn_shop(floor_i: int, cell: Vector2i, local_pos: Vector3, dir: int, shop_id: String) -> void:
	if floor_i < 0 or floor_i >= _floor_roots.size():
		return
	var node := _shop_prefab(shop_id).instantiate() as Node3D
	if node == null:
		return
	node.name = "Shop_%d_%d_%d" % [floor_i + 1, cell.x, cell.y]
	node.position = local_pos
	if shop_id != "" and node.has_method("configure"):
		node.call("configure", shop_id)
	if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST:
		node.rotation.y = _bridge_yaw(dir)
	_floor_roots[floor_i].add_child(node)

## 从 S1 读取某格店铺类型（用于重建视觉时 t 里没带 shop 的情况）。
func _grid_shop_id(floor_i: int, cell: Vector2i) -> String:
	if _grid != null:
		if _grid.has_method("get_shop_id"):
			var sid = _grid.get_shop_id(floor_i, cell)
			if sid is String and String(sid) != "":
				return String(sid)
		if _grid.has_method("get_meta"):
			var m = _grid.get_meta(floor_i, cell)
			if m is Dictionary:
				for key in ["shop", "shop_id", "machine", "machine_id", "id", "type"]:
					if (m as Dictionary).has(key) and (m as Dictionary)[key] != null:
						var s := String((m as Dictionary)[key])
						if s != "":
							return s
	return "bakery"

## 跨带预制体本地 +X 为行进方向（朝东）：按 2D 方向绕 Y 旋转根节点（北 0 → +90°，东 1 → 0°，南 2 → -90°，西 3 → 180°）。
func _bridge_yaw(dir: int) -> float:
	if dir < Protocol.DIR_NORTH or dir > Protocol.DIR_WEST:
		return 0.0
	return float(1 - dir) * PI * 0.5

## 格中心在本层的局部坐标（世界坐标 = 该层节点位置 + 本坐标）。
func _cell_local(cell: Vector2i) -> Vector3:
	return Vector3(float(cell.x) - float(_w) / 2.0 + 0.5, 0.0, float(cell.y) - float(_h) / 2.0 + 0.5)

# ============================================================================
# 每帧：推进模拟 + 刷新物品
# ============================================================================

func _process(delta: float) -> void:
	if not _built or _world == null:
		return
	_update_elevator_cars(delta)
	# 楼层 / 视角变化时刷新悬停预览（拾取平面随楼层改变，鸟瞰下无悬停）
	if _mall != null and is_instance_valid(_mall) and _mall.has_method("get_view_mode") and _mall.has_method("get_floor_index"):
		var vm := String(_mall.call("get_view_mode"))
		var fi := int(_mall.call("get_floor_index"))
		if vm != _last_view_mode or fi != _last_view_floor:
			_last_view_mode = vm
			_last_view_floor = fi
			_end_paint()
			_end_demolish()
			_clear_hover()
			clear_selection()
	# 相机每帧都可能被拖拽平移 / 滚轮缩放 / WASD 移动：悬停预览按当前相机重新拾取，始终对准光标下的格子
	# （否则相机动过之后预览会停在旧格子上，看起来是绿的、点下去却落在另一个格子上放不了）
	if not _walk_mode and _current_tool != "" and _mouse_seen:
		_update_hover_from_mouse()
	var stepped := false
	if not _paused:
		_tick_acc += delta * TICKS_PER_SECOND
		var steps := 0
		while _tick_acc >= 1.0 and steps < MAX_TICKS_PER_FRAME:
			_step_sim()
			_tick_acc -= 1.0
			steps += 1
			stepped = true
		if _tick_acc >= 1.0:
			_tick_acc = 0.0
	if stepped:
		_update_items()
	_update_ai_npcs(delta)
	# 选中建筑：被拆掉 / 失效则自动关闭属性栏；否则按节流间隔刷新模型
	if has_selection():
		if _grid == null or _sel_floor < 0 or _sel_floor >= _floors or not _grid.in_bounds(_sel_floor, _sel_cell) or int(_grid.get_kind(_sel_floor, _sel_cell)) == Protocol.TILE_EMPTY:
			clear_selection()
		else:
			_inspect_accum += delta
			if _inspect_accum >= INSPECT_REFRESH_INTERVAL:
				_inspect_accum = 0.0
				_refresh_inspector()

func _step_sim() -> void:
	_world.step()
	_world.drain_events()
	_feed(int(_world.tick))

## 演示注入：每 interval tick 在注入点（带格）生成一个物品；带满则丢弃本次生成。
func _feed(tick: int) -> void:
	if _belt == null:
		return
	for f in _feeds:
		var fd: Dictionary = f
		var interval: int = int(fd["interval"])
		if tick % interval != 0:
			continue
		var items_arr: Array = fd["items"]
		var idx: int = int(fd["count"]) % items_arr.size()
		fd["count"] = int(fd["count"]) + 1
		var id: int = int(_belt.create_item(String(items_arr[idx]), tick))
		if id <= 0:
			continue
		if not bool(_belt.try_accept(int(fd["floor"]), fd["cell"], id)):
			_belt.destroy_item(id)

func _ensure_item_pool() -> void:
	if not _item_nodes.is_empty():
		return
	for _i in MAX_ITEMS:
		var mi := PREFAB_ITEM.instantiate() as MeshInstance3D
		if mi == null:
			break
		mi.material_override = _item_mat_default
		mi.visible = false
		_item_root.add_child(mi)
		_item_nodes.append(mi)

func _update_items() -> void:
	if _belt == null or _grid == null or _item_root == null:
		return
	if _item_nodes.is_empty():
		_ensure_item_pool()
	var raw = _belt.iter_ids()
	var count := 0
	for i in _raw_size(raw):
		if count >= _item_nodes.size():
			break
		var id: int = int(raw[i])
		var d = _belt.get_item(id)
		if not (d is Dictionary) or (d as Dictionary).is_empty():
			continue
		var dd: Dictionary = d
		var floor_raw = dd.get("floor", -1)
		if not (floor_raw is int or floor_raw is float):
			continue
		var floor_i := int(floor_raw)
		if floor_i < 0 or floor_i >= _floors:
			continue
		var cell_raw = dd.get("cell", null)
		if not (cell_raw is Vector2i):
			continue
		var pos: Vector3 = _item_world_pos(floor_i, cell_raw, dd)
		if not pos.is_finite():
			continue
		var node: MeshInstance3D = _item_nodes[count]
		node.position = pos
		node.visible = true
		node.material_override = _item_mats.get(String(dd.get("type", "")), _item_mat_default)
		count += 1
	for j in range(count, _item_visible):
		if j < _item_nodes.size():
			_item_nodes[j].visible = false
	_item_visible = count

func _ensure_ai_npc_pool() -> void:
	if _ai_npc_nodes.is_empty() and _ai_npc_root != null and is_instance_valid(_ai_npc_root):
		for _i in MAX_VISIBLE_AI_NPCS:
			var n := PREFAB_AI_NPC.instantiate() as Node3D
			if n == null:
				break
			n.visible = false
			_ai_npc_root.add_child(n)
			_ai_npc_nodes.append(n)

## 渲染 S12_ai_npc 行为树 AI NPC（购买 NPC 与自动环境 NPC 使用同一预制体）。
## 模拟以 10Hz tick 推进，渲染每帧用指数平滑插值到最新 tick 位置，避免 10Hz 一卡一卡的步进感。
func _update_ai_npcs(delta: float = 0.0) -> void:
	if _world == null:
		return
	var s12 = _world.get_system("S12_ai_npc")
	if s12 == null or not s12.has_method("get_npc_positions"):
		for i in range(0, _ai_npc_visible):
			if i < _ai_npc_nodes.size():
				_ai_npc_nodes[i].visible = false
		_ai_npc_visible = 0
		return
	var raw = s12.get_npc_positions()
	if not (raw is Array):
		return
	_ensure_ai_npc_pool()
	var count := 0
	var follow_k := 1.0 if delta <= 0.0 else (1.0 - exp(-18.0 * delta))
	var turn_k := 1.0 if delta <= 0.0 else clampf(delta * 14.0, 0.0, 1.0)
	for e in raw:
		if not (e is Dictionary):
			continue
		if count >= _ai_npc_nodes.size():
			break
		var d: Dictionary = e
		var f0 := float(int(d.get("floor", 0)))
		var f1 := float(int(d.get("to_floor", int(d.get("floor", 0)))))
		var pm := clampf(float(int(d.get("pos_milli", 0))) / 1000.0, 0.0, 1.0)
		var px := float(d.get("x", 0.0)) - float(_w) * 0.5 + 0.5
		var pz := float(d.get("y", 0.0)) - float(_h) * 0.5 + 0.5
		var py := lerpf(f0, f1, pm) * _story
		var target_pos := Vector3(px, py, pz)
		var node: Node3D = _ai_npc_nodes[count]
		count += 1
		var idv := int(d.get("id", 0))
		var prev_id := int(node.get_meta("ai_npc_id", -1))
		var was_visible := node.visible
		# 朝向目标：站在店门口挑选时面向店铺；行走时按模拟位置差计算，再每帧平滑转向
		if d.has("facing_yaw"):
			_ai_npc_yaw[idv] = float(d["facing_yaw"])
		else:
			var prev = _ai_npc_facing.get(idv, null)
			if prev is Vector3:
				var sdx := px - (prev as Vector3).x
				var sdz := pz - (prev as Vector3).z
				if sdx * sdx + sdz * sdz > 0.0004:
					_ai_npc_yaw[idv] = atan2(-sdx, -sdz)
		_ai_npc_facing[idv] = Vector3(px, py, pz)
		# 位置：同一 NPC 连续帧用指数平滑；新复用节点/首次出现直接对齐
		if delta <= 0.0 or prev_id != idv or not was_visible:
			node.position = target_pos
		else:
			node.position = node.position.lerp(target_pos, follow_k)
		node.set_meta("ai_npc_id", idv)
		node.visible = true
		if _ai_npc_yaw.has(idv):
			var want_yaw: float = float(_ai_npc_yaw[idv])
			node.rotation.y = want_yaw if delta <= 0.0 else lerp_angle(node.rotation.y, want_yaw, turn_k)
	for i in range(count, _ai_npc_visible):
		if i < _ai_npc_nodes.size():
			_ai_npc_nodes[i].visible = false
	_ai_npc_visible = count
	if _ai_npc_facing.size() > 2000:
		_ai_npc_facing.clear()
		_ai_npc_yaw.clear()

func _raw_size(raw) -> int:
	if raw is PackedInt32Array:
		return (raw as PackedInt32Array).size()
	if raw is Array:
		return (raw as Array).size()
	return 0

## 跨带跨越格数（优先问 S1：meta.span，默认 1）。
func _tile_bridge_span(floor_i: int, cell: Vector2i) -> int:
	if _grid != null and _grid.has_method("get_bridge_span"):
		var sp = _grid.get_bridge_span(floor_i, cell)
		if sp is int or sp is float:
			var n := int(sp)
			if n >= 1:
				return n
	return 1

## 物品世界坐标：按所在格类型/方向与 pos_milli（0..999）计算。
func _item_world_pos(floor_i: int, cell: Vector2i, d: Dictionary) -> Vector3:
	var local := _cell_local(cell)
	var base := Vector3(local.x, float(floor_i) * _story, local.z)
	var t: float = clampf(float(d.get("pos_milli", 0)) / 1000.0, 0.0, 1.0)
	var kind: int = int(_grid.get_kind(floor_i, cell))
	var dir: int = int(_grid.get_dir(floor_i, cell))
	if kind == Protocol.TILE_VERTICAL_BELT:
		if dir == Protocol.VERT_DOWN:
			# 下行段在本层楼面下方（F-1 层的竖井空间）：pos 0 在 F 楼面，pos 1000 在 F-1 楼面。
			return base + Vector3(0.0, -_story + VERT_ITEM_BOTTOM + VERT_ITEM_RISE - t * VERT_ITEM_RISE, 0.0)
		return base + Vector3(0.0, VERT_ITEM_BOTTOM + t * VERT_ITEM_RISE, 0.0)
	if kind == Protocol.TILE_BRIDGE_BELT:
		# 跨带：pos 0 在锚点格后沿（along = -0.5 格），pos 999 在落地格前沿（along = span + 1.5 格），
		# 中间抬高跨过 span 格（along ∈ [0.5, span + 0.5] 为平跨顶面 0.90）。
		if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST:
			var bdv: Vector2i = Protocol.DIR_VECTORS[dir]
			var sp: float = float(_tile_bridge_span(floor_i, cell))
			var along: float = -0.5 + t * (sp + 2.0)
			var top: float = BRIDGE_DECK_HIGH
			var rise: float = BRIDGE_DECK_HIGH - BRIDGE_DECK_LOW
			if along <= 0.5:
				top = BRIDGE_DECK_LOW + (along + 0.5) * rise
			elif along >= sp + 0.5:
				top = BRIDGE_DECK_HIGH - (along - (sp + 0.5)) * rise
			return base + Vector3(float(bdv.x) * along, top + ITEM_ABOVE_DECK, float(bdv.y) * along)
		return base + Vector3(0.0, BELT_ITEM_Y, 0.0)
	if kind == Protocol.TILE_BELT or kind == Protocol.TILE_SPLITTER or kind == Protocol.TILE_MERGER:
		if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST:
			var dv: Vector2i = Protocol.DIR_VECTORS[dir]
			var off: float = t - 0.5
			return base + Vector3(float(dv.x) * off, BELT_ITEM_Y, float(dv.y) * off)
	return base + Vector3(0.0, BELT_ITEM_Y, 0.0)

## 输入用 _input（先于 MallMap 的 _unhandled_input）：
## - 键：1-6 / X 选工具，R 旋转，[ / ]（或 - / =）调跨带跨越格数，0/Esc 取消（工具或选中建筑），空格暂停——这些标记为已处理；
## - 鼠标：左键按下→抬起移动 ≤ CLICK_DRAG_TOLERANCE 像素算「单击放置/拆除」；
##   选中步行街地板时左键按下即进入连续铺设，拖动沿路径补间铺格，按下/拖动/抬起都标记为已处理，不让 MallMap 平移相机；
##   其它工具不消费鼠标事件，MallMap 照常收到按下/抬起做平移、环绕。
func _input(event: InputEvent) -> void:
	if not _built:
		return
	if _walk_mode:
		_handle_walk_input(event)
		return
	if event is InputEventKey:
		var ke: InputEventKey = event
		if not ke.pressed or ke.echo:
			return
		match ke.keycode:
			KEY_1:
				select_tool("belt")
				_mark_handled()
			KEY_2:
				select_tool("splitter")
				_mark_handled()
			KEY_3:
				select_tool("merger")
				_mark_handled()
			KEY_4:
				select_tool("vertical_belt")
				_mark_handled()
			KEY_6:
				select_tool("bridge_belt")
				_mark_handled()
			KEY_7:
				select_tool("npc_floor")
				_mark_handled()
			KEY_8:
				select_tool("shop_bakery")
				_mark_handled()
			KEY_9:
				select_tool("stairs")
				_mark_handled()
			KEY_L:
				select_tool("elevator")
				_mark_handled()
			KEY_N:
				select_tool("stairs_double")
				_mark_handled()
			KEY_J:
				select_tool("source")
				_mark_handled()
			KEY_U:
				select_tool("farm")
				_mark_handled()
			KEY_I:
				select_tool("mill")
				_mark_handled()
			KEY_O:
				select_tool("kneader")
				_mark_handled()
			KEY_Y:
				select_tool("bread_oven")
				_mark_handled()
			KEY_M:
				select_tool("cake_oven")
				_mark_handled()
			KEY_Z:
				select_tool("wall")
				_mark_handled()
			KEY_C:
				select_tool("wall_2")
				_mark_handled()
			KEY_B:
				select_tool("wall_4")
				_mark_handled()
			KEY_H:
				select_tool("door")
				_mark_handled()
			KEY_K:
				select_tool("column")
				_mark_handled()
			KEY_G:
				toggle_walk_mode()
				_mark_handled()
			KEY_P:
				buy_npc("shopper")
				_mark_handled()
			KEY_T:
				cycle_shop_type()
				_mark_handled()
			KEY_BRACKETLEFT, KEY_MINUS:
				if _current_tool == "bridge_belt":
					set_bridge_span(_bridge_span - 1)
					_mark_handled()
			KEY_BRACKETRIGHT, KEY_EQUAL:
				if _current_tool == "bridge_belt":
					set_bridge_span(_bridge_span + 1)
					_mark_handled()
			KEY_5, KEY_X:
				select_tool("demolish")
				_mark_handled()
			KEY_R:
				rotate_tool()
				_mark_handled()
			KEY_0, KEY_ESCAPE:
				if _current_tool != "":
					select_tool("")
					_mark_handled()
				elif has_selection():
					clear_selection()
					_mark_handled()
			KEY_SPACE:
				_paused = not _paused
				print("[belt_preview] %s" % ("暂停" if _paused else "继续"))
				_mark_handled()
	elif event is InputEventMouseMotion:
		_mouse_seen = true
		_mouse_pos = (event as InputEventMouseMotion).position
		if _is_mouse_over_ui(_mouse_pos):
			if _painting:
				_end_paint()
			if _demolishing:
				_end_demolish()
			_press_active = false
			_clear_hover()
			return
		if _painting:
			_paint_to_screen(_mouse_pos)
			_mark_handled()
		elif _demolishing:
			_demolish_to_screen(_mouse_pos)
			_mark_handled()
		else:
			_update_hover_from_mouse()
	elif event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		_mouse_seen = true
		if mb.button_index != MOUSE_BUTTON_LEFT:
			return
		if _is_mouse_over_ui(mb.position):
			_press_active = false
			if mb.pressed:
				if _painting:
					_end_paint()
				if _demolishing:
					_end_demolish()
			return
		if mb.pressed:
			if _begin_paint_from_screen(mb.position):
				_mark_handled()
			elif _begin_demolish_from_screen(mb.position):
				_mark_handled()
			else:
				_press_active = true
				_press_pos = mb.position
		elif _painting:
			# 连续铺设结束：本次按下已经在按下时落笔，不再触发单击逻辑
			_press_active = false
			_mouse_pos = mb.position
			_end_paint()
			_update_hover_from_mouse()
			_mark_handled()
		elif _demolishing:
			# 连续拆除结束：按下/拖动时已经处理过，不再触发单击逻辑
			_press_active = false
			_mouse_pos = mb.position
			_end_demolish()
			_update_hover_from_mouse()
			_mark_handled()
		elif _press_active:
			_press_active = false
			_mouse_pos = mb.position
			if mb.position.distance_to(_press_pos) <= CLICK_DRAG_TOLERANCE:
				_on_left_click(mb.position)
			_update_hover_from_mouse()

## 开始连续铺设（屏幕坐标）：仅当当前工具是步行街地板且落在当前楼层网格内时返回 true。
func _begin_paint_from_screen(screen_pos: Vector2) -> bool:
	if not _built or _current_tool != "npc_floor":
		return false
	var cell := _pick_cell(screen_pos)
	if cell.x < 0:
		return false
	_mouse_pos = screen_pos
	return _begin_paint_cell(cell)

## 开始连续铺设（格子坐标）：落笔格立即放置，记录起点供后续拖拽补间。仅步行街地板工具可用。
func _begin_paint_cell(cell: Vector2i) -> bool:
	if not _built or _grid == null or _current_tool != "npc_floor":
		return false
	if cell.x < 0 or cell.y < 0 or cell.x >= _w or cell.y >= _h:
		return false
	_painting = true
	_press_active = false
	_paint_last_cell = cell
	if int(_grid.get_kind(_current_floor(), cell)) == Protocol.TILE_EMPTY:
		if place_at(cell):
			print("[belt_preview] 连续铺设 %s %dF (%d,%d)" % [get_tool_name(), _current_floor() + 1, cell.x, cell.y])
	_update_hover_from_mouse()
	return true

## 结束连续铺设（松开左键 / 切换工具 / 切换楼层视角 / 失去焦点）。
func _end_paint() -> void:
	_painting = false
	_paint_last_cell = Vector2i(-1, -1)

## 拖拽到屏幕坐标：拾取当前楼层格子并补间铺设。
func _paint_to_screen(screen_pos: Vector2) -> void:
	if not _painting:
		return
	var cell := _pick_cell(screen_pos)
	if cell.x < 0:
		return
	_paint_to_cell(cell)

## 拖拽到格子坐标：沿起点到目标格的直线（Bresenham）逐格补间放置步行街地板，跳过已占用格。
func _paint_to_cell(cell: Vector2i) -> void:
	if not _painting or _grid == null or _current_tool != "npc_floor":
		return
	if cell.x < 0 or cell.y < 0 or cell.x >= _w or cell.y >= _h:
		return
	if cell != _paint_last_cell:
		var f := _current_floor()
		for c in _grid_line_cells(_paint_last_cell, cell):
			if c.x < 0 or c.y < 0 or c.x >= _w or c.y >= _h:
				continue
			if c == _paint_last_cell:
				continue
			if int(_grid.get_kind(f, c)) != Protocol.TILE_EMPTY:
				continue
			place_at(c, f)
		_paint_last_cell = cell
	_update_hover_from_mouse()

## 两格之间的 Bresenham 直线格列表（含两端），用于快速拖拽时补齐中间格、避免漏格。
func _grid_line_cells(from_cell: Vector2i, to_cell: Vector2i) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var x0 := from_cell.x
	var y0 := from_cell.y
	var x1 := to_cell.x
	var y1 := to_cell.y
	var dx := absi(x1 - x0)
	var sx := 1 if x0 < x1 else -1
	var dy := -absi(y1 - y0)
	var sy := 1 if y0 < y1 else -1
	var err := dx + dy
	while true:
		out.append(Vector2i(x0, y0))
		if x0 == x1 and y0 == y1:
			break
		var e2 := 2 * err
		if e2 >= dy:
			err += dy
			x0 += sx
		if e2 <= dx:
			err += dx
			y0 += sy
	return out

## 开始连续拆除（屏幕坐标）：仅当当前工具是拆除且落在当前楼层网格内时返回 true。
func _begin_demolish_from_screen(screen_pos: Vector2) -> bool:
	if not _built or _current_tool != "demolish":
		return false
	var cell := _pick_cell(screen_pos)
	if cell.x < 0:
		return false
	_mouse_pos = screen_pos
	return _begin_demolish_cell(cell)

## 开始连续拆除（格子坐标）：按下格若有建筑立即拆除，拖动时继续拆路径上的建筑。仅拆除工具可用。
func _begin_demolish_cell(cell: Vector2i) -> bool:
	if not _built or _grid == null or _current_tool != "demolish":
		return false
	if cell.x < 0 or cell.y < 0 or cell.x >= _w or cell.y >= _h:
		return false
	_demolishing = true
	_press_active = false
	_demolish_last_cell = cell
	var f := _current_floor()
	if int(_grid.get_kind(f, cell)) != Protocol.TILE_EMPTY:
		if demolish_at(cell, f):
			print("[belt_preview] 拆除 %dF (%d,%d)" % [f + 1, cell.x, cell.y])
	_update_hover_from_mouse()
	return true

## 结束连续拆除（松开左键 / 切换工具 / 切换楼层视角 / 失去焦点）。
func _end_demolish() -> void:
	_demolishing = false
	_demolish_last_cell = Vector2i(-1, -1)

## 拖拽拆除到屏幕坐标：拾取当前楼层格子并补间拆除。
func _demolish_to_screen(screen_pos: Vector2) -> void:
	if not _demolishing:
		return
	var cell := _pick_cell(screen_pos)
	if cell.x < 0:
		return
	_demolish_to_cell(cell)

## 拖拽拆除到格子坐标：沿起点到目标格的直线逐格检查，遇到非空格就拆除（多格建筑拆任意格即拆整座）。
func _demolish_to_cell(cell: Vector2i) -> void:
	if not _demolishing or _grid == null or _current_tool != "demolish":
		return
	if cell.x < 0 or cell.y < 0 or cell.x >= _w or cell.y >= _h:
		return
	if cell != _demolish_last_cell:
		var f := _current_floor()
		for c in _grid_line_cells(_demolish_last_cell, cell):
			if c == _demolish_last_cell:
				continue
			if c.x < 0 or c.y < 0 or c.x >= _w or c.y >= _h:
				continue
			if int(_grid.get_kind(f, c)) == Protocol.TILE_EMPTY:
				continue
			if demolish_at(c, f):
				print("[belt_preview] 拆除 %dF (%d,%d)" % [f + 1, c.x, c.y])
		_demolish_last_cell = cell
	_update_hover_from_mouse()

func _on_left_click(screen_pos: Vector2) -> void:
	var cell := _pick_cell(screen_pos)
	if _current_tool == "":
		# 无工具时左键：点建筑 = 选中并显示属性栏；点空地 = 取消选中
		if cell.x < 0:
			return
		if int(_grid.get_kind(_current_floor(), cell)) == Protocol.TILE_EMPTY:
			clear_selection()
		else:
			select_at(cell, _current_floor())
		return
	if cell.x < 0:
		return
	if _current_tool == "demolish":
		if demolish_at(cell):
			print("[belt_preview] 拆除 %dF (%d,%d)" % [_current_floor() + 1, cell.x, cell.y])
	else:
		if place_at(cell):
			print("[belt_preview] 放置 %s %dF (%d,%d) %s" % [get_tool_name(), _current_floor() + 1, cell.x, cell.y, get_tool_dir_name()])
		else:
			var kind: int = int((TOOLS[_current_tool] as Dictionary).get("kind", -1))
			var chk = _grid.can_place(_current_floor(), cell, kind, _tool_dir, _tool_meta(kind))
			var why := String(chk.get("reason", "unknown")) if chk is Dictionary else "unknown"
			print("[belt_preview] 无法放置 %s %dF (%d,%d)：%s" % [get_tool_name(), _current_floor() + 1, cell.x, cell.y, why])

func _mark_handled() -> void:
	var vp := get_viewport()
	if vp != null:
		vp.set_input_as_handled()

# ============================================================================
# 默认 NPC 步行街路线（belt_demo.json 的 npc_route）
# ============================================================================

func _tile_entry_at(floor_i: int, cell: Vector2i) -> int:
	for i in range(_tiles.size() - 1, -1, -1):
		var t: Dictionary = _tiles[i]
		if int(t.get("floor", -1)) == floor_i and t.get("cell", Vector2i(-1, -1)) == cell:
			return i
	return -1

## 按 npc_route 的矩形列表在对应楼层铺 TILE_NPC_FLOOR（矩形重叠处去重），入队并记入 _tiles。
func _queue_default_npc_route(demo_d: Dictionary, skip_cells: Dictionary = {}) -> void:
	var route = demo_d.get("npc_route", [])
	if not (route is Array):
		return
	var seen: Dictionary = {}
	for r in route:
		if not (r is Dictionary):
			continue
		var rd: Dictionary = r
		var fl := int(rd.get("floor", 0))
		var rect = rd.get("rect", null)
		if not (rect is Array) or (rect as Array).size() < 4:
			continue
		var rx := int(rect[0])
		var ry := int(rect[1])
		var rw := int(rect[2])
		var rh := int(rect[3])
		if rw <= 0 or rh <= 0:
			continue
		for y in range(ry, ry + rh):
			for x in range(rx, rx + rw):
				if x < 0 or y < 0 or x >= _w or y >= _h:
					continue
				var key := Vector3i(fl, x, y)
				if seen.has(key):
					continue
				seen[key] = true
				var cell := Vector2i(x, y)
				# 已由演示数据放了入口/出口等单格建筑的格子不再覆盖成步行街地板
				if skip_cells.has(key) or _tile_entry_at(fl, cell) >= 0:
					continue
				_tiles.append({"floor": fl, "cell": cell, "kind": Protocol.TILE_NPC_FLOOR, "dir": Protocol.DIR_NONE})
				_world.queue_command(Protocol.CMD_PLACE_TILE, {
					"floor": fl,
					"cell": cell,
					"kind": Protocol.TILE_NPC_FLOOR,
					"dir": Protocol.DIR_NONE,
					"meta": {},
				})

# ============================================================================
# 可选示例步行街（--street-demo）：1F 大厅南侧 y=19..23，一条步行街 + 两排店铺 + 传送带进货 + 楼梯间/电梯
# ============================================================================

func _has_user_arg(flag: String) -> bool:
	for a in OS.get_cmdline_user_args():
		if String(a) == flag:
			return true
	return false

## 把示例步行街的格子入队并记入 _tiles（与普通演示格同一套放置/视觉流程）。
## 步行街 y=21, x=30..52；北排店铺朝南（锚点 y=20，footprint 向北/西展开），南排店铺朝北（锚点 y=22，向南/东展开）；
## 店后各一条进货传送带指向店铺；x=47..48 放 2×3 楼梯间（上一层自动去掉 2×3 楼板），x=50 放电梯。
func _street_demo_tiles() -> void:
	for x in range(30, 53):
		if x == 47 or x == 48 or x == 51 or x == 52:
			continue
		_queue_street_tile(0, Vector2i(x, 21), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE, {}, {})
	# 北排：[店铺锚点 x, 店铺类型, 进货带 x, 进货带 y]（朝南）
	var north_shops := [
		[31, "toast_shop", 31, 18],
		[34, "bakery", 34, 18],
		[37, "cake_shop", 36, 19],
		[41, "dessert_shop", 40, 18],
		[45, "bakery", 45, 18],
	]
	for e in north_shops:
		var ax := int(e[0])
		var sid := String(e[1])
		_queue_street_tile(0, Vector2i(ax, 20), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": sid}, {"shop": sid})
		_queue_street_tile(0, Vector2i(int(e[2]), int(e[3])), Protocol.TILE_BELT, Protocol.DIR_SOUTH, {}, {})
	# 南排：[店铺锚点 x, 店铺类型, 进货带 x, 进货带 y]（朝北）
	var south_shops := [
		[31, "toast_shop", 31, 24],
		[33, "bakery", 34, 24],
		[36, "cake_shop", 37, 23],
		[39, "dessert_shop", 40, 24],
		[43, "bakery", 44, 24],
	]
	for e in south_shops:
		var ax2 := int(e[0])
		var sid2 := String(e[1])
		_queue_street_tile(0, Vector2i(ax2, 22), Protocol.TILE_SHOP, Protocol.DIR_NORTH, {"shop": sid2}, {"shop": sid2})
		_queue_street_tile(0, Vector2i(int(e[2]), int(e[3])), Protocol.TILE_BELT, Protocol.DIR_NORTH, {}, {})
	# 楼梯间 2×3（锚点 (47,20) → 覆盖 x=47..48, y=20..22）与 2×3 电梯竖井（锚点 (50,27) → 覆盖 x=50..51, y=27..29，贯穿所有楼层；
	# 避开默认初始布局里 x=51..53, y=18..25 的两个电梯 + 双跑楼梯间）
	_queue_street_tile(0, Vector2i(47, 20), Protocol.TILE_STAIRS, Protocol.DIR_NONE, {}, {})
	_queue_street_tile(0, Vector2i(50, 27), Protocol.TILE_ELEVATOR, Protocol.DIR_NONE, {}, {})
	# 2F：1F 楼梯间自动去掉 (47..48, 20..22) 楼板；楼梯顶部平台落在第 22 行（z=2.19..2.47），
	# 所以在平台两侧 (46,22)/(49,22) 铺步行街地板接住，并向下连到 (46,21)/(49,21)；
	# 电梯竖井 2F 格子在 (50..51,27..29)，经 (49,27) 向北接回 (49,21)。
	_queue_street_tile(1, Vector2i(46, 22), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE, {}, {})
	_queue_street_tile(1, Vector2i(49, 22), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE, {}, {})
	_queue_street_tile(1, Vector2i(46, 21), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE, {}, {})
	_queue_street_tile(1, Vector2i(49, 21), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE, {}, {})
	_queue_street_tile(1, Vector2i(49, 23), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE, {}, {})
	_queue_street_tile(1, Vector2i(49, 24), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE, {}, {})
	_queue_street_tile(1, Vector2i(49, 25), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE, {}, {})
	_queue_street_tile(1, Vector2i(49, 26), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE, {}, {})
	_queue_street_tile(1, Vector2i(49, 27), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE, {}, {})

func _queue_street_tile(floor_i: int, cell: Vector2i, kind: int, dir: int, meta: Dictionary, extra: Dictionary) -> void:
	var entry := {"floor": floor_i, "cell": cell, "kind": kind, "dir": dir}
	for k in extra.keys():
		entry[k] = extra[k]
	_tiles.append(entry)
	_world.queue_command(Protocol.CMD_PLACE_TILE, {
		"floor": floor_i,
		"cell": cell,
		"kind": kind,
		"dir": dir,
		"meta": meta,
	})

## 示例步行街的进货注入点：每条店后传送带按店铺可售品类进货。
func _street_demo_feeds() -> void:
	var defs := [
		# [x, y, items, interval]
		[31, 18, ["bread"], 14], [34, 18, ["bread"], 12], [36, 19, ["cake"], 14],
		[40, 18, ["bread", "cake"], 10], [45, 18, ["bread"], 12],
		[31, 24, ["bread"], 14], [34, 24, ["bread"], 12], [37, 23, ["cake"], 14],
		[40, 24, ["bread", "cake"], 10], [44, 24, ["bread"], 12],
	]
	for d in defs:
		_feeds.append({
			"floor": 0,
			"cell": Vector2i(int(d[0]), int(d[1])),
			"items": d[2],
			"interval": int(d[3]),
			"count": 0,
		})

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_WM_WINDOW_FOCUS_OUT:
		_end_paint()
		_end_demolish()
		_press_active = false
		if _walker != null and is_instance_valid(_walker) and _walker.has_method("cancel_input"):
			_walker.call("cancel_input")

## 第一人称调试模式下的输入：G 退出；鼠标事件转给小人（转视角/FOV 缩放）；键盘事件转给小人（Q/E 电梯）并吞掉建造快捷键。
func _handle_walk_input(event: InputEvent) -> void:
	if event is InputEventKey:
		var ke: InputEventKey = event
		if ke.pressed and not ke.echo and ke.keycode == KEY_G:
			set_walk_mode(false)
			_mark_handled()
			return
		if _walker != null and is_instance_valid(_walker) and _walker.has_method("handle_key_event"):
			_walker.call("handle_key_event", ke)
		_refresh_toolbar()
		_mark_handled()
		return
	if event is InputEventMouseMotion:
		var mm: InputEventMouseMotion = event
		_mouse_seen = true
		_mouse_pos = mm.position
		if _is_mouse_over_ui(_mouse_pos):
			return
		if _walker != null and is_instance_valid(_walker) and _walker.has_method("handle_input_event"):
			_walker.call("handle_input_event", mm)
		_mark_handled()
		return
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		_mouse_seen = true
		_mouse_pos = mb.position
		if _is_mouse_over_ui(mb.position):
			return
		if _walker != null and is_instance_valid(_walker) and _walker.has_method("handle_input_event"):
			_walker.call("handle_input_event", mb)
		_mark_handled()
		return

func _read_json(path: String):
	if not FileAccess.file_exists(path):
		return null
	return JSON.parse_string(FileAccess.get_file_as_string(path))

## 按 mall_map.json 的 units + floor_tiers 生成每层地板单元平面（与 tools/gen_map_preview.gd 的收进规则一致）。
func _build_floor_rows(units: Array, units_w: int, units_h: int, tiers) -> void:
	_floor_rows.clear()
	if tiers is Array and not tiers.is_empty():
		for t in tiers:
			if not (t is Dictionary):
				continue
			var cnt := maxi(1, int((t as Dictionary).get("floors", 1)))
			var inset := maxi(0, int((t as Dictionary).get("inset", 0)))
			var rows := _inset_unit_rows(units, units_w, units_h, inset)
			for _k in cnt:
				_floor_rows.append(rows)
	else:
		for _k in maxi(1, _floors):
			_floor_rows.append(units.duplicate())
	while _floor_rows.size() < _floors:
		_floor_rows.append(units.duplicate())

func _inset_unit_rows(units: Array, units_w: int, units_h: int, inset: int) -> Array:
	var out: Array = []
	for uy in units_h:
		var src := String(units[uy]) if uy < units.size() else ""
		var line := ""
		for ux in units_w:
			var ch := "."
			if ux >= inset and ux < units_w - inset and uy >= inset and uy < units_h - inset:
				if ux < src.length() and src[ux] == "#":
					ch = "#"
			line += ch
		out.append(line)
	return out
