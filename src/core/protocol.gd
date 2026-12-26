extends RefCounted
## 冻结契约：命令 / 事件名、枚举常量。
## 规则：Wave 0 之后只能由主 agent 修改本文件。

# ---- 昼夜阶段 ----
const PHASE_NIGHT := 0
const PHASE_DAY := 1
const PHASE_NAMES := ["night", "day"]

# ---- 格子类型（TileKind）----
const TILE_EMPTY := 0
const TILE_BELT := 1
const TILE_VERTICAL_BELT := 2
const TILE_MACHINE := 3
const TILE_SHELF := 4
const TILE_SOURCE := 5
const TILE_SPLITTER := 6
const TILE_MERGER := 7
const TILE_RECYCLE_SCRAP := 8
const TILE_RECYCLE_CASH := 9
const TILE_WALKWAY := 10
const TILE_ENTRANCE := 11
const TILE_EXIT := 12
const TILE_ESCALATOR := 13
const TILE_CHECKOUT := 14
const TILE_AUTO_CHECKOUT := 15
## 平层跨带（高架跨带）：锚点格是上坡段，跨越前方 1 格（下面可走另一条传送带），再前方 1 格是下坡落地段；
## 占用锚点格与落地格两格（同一 occupant），中间被跨越的格保持可放平面带。
const TILE_BRIDGE_BELT := 16
## NPC 步行街地板（专门供顾客 / NPC 行走的动线地板；店铺必须朝它开门，两侧布置形成步行街）。
const TILE_NPC_FLOOR := 17
## 商场店铺（1×1，朝 dir 方向临步行街开门；后方 / 任意相邻传送带可送入商品，店内按店铺类型收购与库存）。
const TILE_SHOP := 18
## 楼梯间（NPC 竖向交通，连接上下相邻楼层同坐标的可走格）。
const TILE_STAIRS := 19
## 电梯（NPC 竖向交通；同坐标有电梯的楼层之间可快速往返，相邻楼层可走格也可上下）。
const TILE_ELEVATOR := 20
## 商场墙体（mall_wall_1/2/4 预制体，按长度占 1/2/4 格；dir 表示墙贴在哪一侧的格边上：
## 北/南 = 沿 X 的横墙贴 footprint 北/南边，东/西 = 沿 Z 的竖墙贴 footprint 东/西边）。
const TILE_WALL := 21
const TILE_WALL_2 := 22
const TILE_WALL_4 := 23
## 门（mall_door 预制体，1 格宽，位置/朝向规则同 1 格墙体）。
const TILE_DOOR := 24
## 承重柱（mall_column 预制体，1×1，无方向）。
const TILE_COLUMN := 25
## 双跑（折返）楼梯间（retail/stairs_double.tscn）：4×3 / 3×4 预制体，内含两条错开并排的梯段与 1.56 高围挡墙；
## 行为与楼梯间一致（连接上下相邻楼层同 footprint 可走格，上一层去掉同 footprint 楼板）。
const TILE_STAIRS_DOUBLE := 26

const TILE_KIND_NAMES := {
	TILE_EMPTY: "empty",
	TILE_BELT: "belt",
	TILE_VERTICAL_BELT: "vertical_belt",
	TILE_MACHINE: "machine",
	TILE_SHELF: "shelf",
	TILE_SOURCE: "source",
	TILE_SPLITTER: "splitter",
	TILE_MERGER: "merger",
	TILE_RECYCLE_SCRAP: "recycle_scrap",
	TILE_RECYCLE_CASH: "recycle_cash",
	TILE_WALKWAY: "walkway",
	TILE_ENTRANCE: "entrance",
	TILE_EXIT: "exit",
	TILE_ESCALATOR: "escalator",
	TILE_CHECKOUT: "checkout",
	TILE_AUTO_CHECKOUT: "auto_checkout",
	TILE_BRIDGE_BELT: "bridge_belt",
	TILE_NPC_FLOOR: "npc_floor",
	TILE_SHOP: "shop",
	TILE_STAIRS: "stairs",
	TILE_ELEVATOR: "elevator",
	TILE_WALL: "wall",
	TILE_WALL_2: "wall_2",
	TILE_WALL_4: "wall_4",
	TILE_DOOR: "door",
	TILE_COLUMN: "column",
	TILE_STAIRS_DOUBLE: "stairs_double",
}

# ---- 方向（2D 网格）----
const DIR_NONE := -1
const DIR_NORTH := 0
const DIR_EAST := 1
const DIR_SOUTH := 2
const DIR_WEST := 3
const DIR_VECTORS := [Vector2i(0, -1), Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0)]

# 垂直传送带方向
const VERT_UP := 0
const VERT_DOWN := 1

# ---- 实体类型（EntityKind，用于 EntityId 高 4 位）----
const ENTITY_ITEM := 1
const ENTITY_MACHINE := 2
const ENTITY_SHELF := 3
const ENTITY_CUSTOMER := 4
const ENTITY_WORKER := 5

# ---- 命令（UI/View -> Sim）----
const CMD_PLACE_TILE := &"place_tile"
const CMD_REMOVE_TILE := &"remove_tile"
const CMD_ROTATE_TILE := &"rotate_tile"
const CMD_SET_PRICE := &"set_price"
const CMD_HIRE_WORKER := &"hire_worker"
const CMD_FIRE_WORKER := &"fire_worker"
const CMD_SET_STAFFING := &"set_staffing"
const CMD_SET_MARKETING := &"set_marketing"
const CMD_SET_SPEED := &"set_speed"
const CMD_TOGGLE_SOURCE := &"toggle_source"
const CMD_ADD_FLOOR := &"add_floor"
const CMD_EXPAND_FLOOR := &"expand_floor"
const CMD_ACK_SETTLEMENT := &"ack_settlement"
const CMD_SET_PROMO := &"set_promo"
const CMD_BUY_NPC := &"buy_npc"
const CMD_REMOVE_NPC := &"remove_npc"

# ---- 事件（Sim -> View/UI）----
const EVT_TILE_PLACED := &"tile_placed"
const EVT_TILE_REMOVED := &"tile_removed"
const EVT_ITEM_MOVED := &"item_moved"
const EVT_ITEM_PRODUCED := &"item_produced"
const EVT_ITEM_EXPIRED := &"item_expired"
const EVT_ITEM_RECYCLED := &"item_recycled"
const EVT_MACHINE_STATE := &"machine_state"
const EVT_SALE_MADE := &"sale_made"
const EVT_CUSTOMER_SPAWNED := &"customer_spawned"
const EVT_CUSTOMER_LEFT := &"customer_left"
const EVT_PHASE_CHANGED := &"phase_changed"
const EVT_DAY_SETTLED := &"day_settled"
const EVT_FLOOR_ADDED := &"floor_added"
const EVT_FLOOR_EXPANDED := &"floor_expanded"
const EVT_COMMAND_REJECTED := &"command_rejected"
const EVT_NPC_BOUGHT := &"npc_bought"
const EVT_NPC_REMOVED := &"npc_removed"
const EVT_NPC_VISIT := &"npc_visit"

# ---- 固定系统执行顺序（S 编号即模块编号）----
const SYSTEM_ORDER := ["S10_day_cycle", "S6_workforce", "S4_production", "S3_vertical_belt", "S2_belt", "S7_retail", "S8_customer", "S5_recycle", "S9_economy", "S12_ai_npc", "S11_npc", "S1_grid"]
# 说明：S1 Grid 的 step 只做延迟脏集合结算，放在末尾；命令应用阶段在全部 system 的 handle_command 中按序解析。
