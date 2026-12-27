extends "res://src/sim/system_base.gd"
## S1 GridLayout — 楼层、网格、放置合法性、布局命令、存档。
##
## 数据（floors: Array，每层一个 Dictionary）：
##   {w, h, kind: PackedByteArray, dir: PackedByteArray, occupant: PackedInt32Array, meta: Dictionary, expansions: int, buildable: PackedByteArray}
## 格子在线性索引 idx = y * w + x 上存储。
## - kind:  Protocol.TILE_*（0 = 空）
## - dir:   2D 方向 0..3 / 垂直带 VERT_UP(0) 或 VERT_DOWN(1)；无方向格存 0，get_dir 返回 DIR_NONE
## - occupant: 每次放置分配的唯一正整数 ID（0 = 空）；货架 1×2 的两个格共享同一个 occupant
## - meta: 以锚点格线性索引为键的 Dictionary；货架的 meta 存放在锚点格，占用第二格通过 get_meta 也能取到
## - buildable: 每格 1 = 可建、0 = 不可建（默认全 1 = 整层可建）。按地图地板单元设置（reset_layout 第二参数 /
##   set_buildable_mask）；不可建格 can_place 返回 reason "not_buildable"，货架第二格与垂直带相邻层同格也须可建。
## - 垂直带对应格：UP 的上格 / DOWN 的下格是竖井穿过本层的位置（is_vertical_belt_only_cell），只能放同向垂直带；
##   放其它建筑（或反向垂直带）返回 reason "vertical_belt_only"。
##
## 货架（TILE_SHELF，1×2）：锚点 = 放置时传入的 cell，第二格 = cell + DIR_VECTORS[dir]（前格）。
## 多格机器（TILE_MACHINE，machines.json 带 footprint，如 2×2 微型农田 farm）：与店铺同一套 footprint/锚点约定
##   （锚点 = 正面一排的一角，局部 [side, depth]：side 沿朝向右手方向、depth 沿朝向反方向；dir 为朝向），
##   放置要求整块 footprint 可建且为空，旋转绕锚点顺时针 90° 并重新校验新 footprint，拆除任意一格整块拆除。
##   无 footprint 的机器仍为 1×1 单格。
## 跨带（TILE_BRIDGE_BELT，平层跨带）：锚点 = 放置时传入的 cell（上坡段），meta {"span": N} 指定跨越 N 格（默认 1，
##   1..MAX_BRIDGE_SPAN）；跨越段 = cell + DIR_VECTORS[dir] * 1..N，落地格 = cell + DIR_VECTORS[dir] * (N+1)（下坡段），
##   锚点与落地格两格同一 occupant；被跨越的格保持可放平面带（传送带 / 分流器 / 合流器），只能放平面带家族（is_under_bridge）。
## 步行街与商铺 / NPC 竖向交通：
##   - TILE_NPC_FLOOR：NPC 步行街地板，无方向，可单独铺设；
##   - TILE_SHOP：多格店铺（machines.json category=="shop" 的 footprint 定义形状），锚点 = 放置时传入的 cell
##     （店面最前排的一角），dir 为店面朝向；footprint 用局部坐标 [side, depth] 表示：side 沿朝向的右手方向、
##     depth 沿朝向的反方向（depth 0 是紧邻步行街的前排）。所有「临街」格（depth 方向前方不在 footprint 内的格）
##     的前方 1 格必须是 NPC 步行街地板（can_place reason "needs_walkway"）；meta {"shop": "<shop_id>"} 指定店铺类型
##     （未知返回 "unknown_shop"）；旋转时整店绕锚点旋转并重新校验新 footprint 与临街面；
##   - TILE_STAIRS：2×3 楼梯间，dir 为朝向（dir 偶数 = 2 宽×3 深，dir 奇数 = 3 宽×2 深；锚点始终是左上角格；
##     传 DIR_NONE 时按 0 处理）；要求至少有一个相邻楼层（floor±1）的同 footprint 全部可建（否则 "no_adjacent_floor"）；
##     放置后会把上一层同 footprint 的楼板去掉（openings 掩码 = 1，is_stairwell_opening 查询；上层若有非楼梯建筑则拒绝
##     "occupied_above"）；openings 格不能放其它建筑（reason "stairwell_opening"），但允许放楼梯间续接竖井；
##     旋转（_rotate_checked）会切换 2×3 ↔ 3×2 并重新校验本层与上层，同时更新上一层 openings；拆除楼梯间时清除上一层对应 openings；
##   - TILE_ELEVATOR：2×3 / 3×2 电梯竖井（dir 与楼梯间一致：偶数 2 宽×3 深，奇数 3 宽×2 深；DIR_NONE 按 0 处理），
##     一次放置贯穿所有楼层：每层同 footprint 同 occupant 都写成 TILE_ELEVATOR；要求至少 2 层（否则 "no_adjacent_floor"），
##     所有楼层的 footprint 都必须可建且为空（否则返回对应原因）；拆除/旋转任意一层都会同步作用于全部楼层。
##     供 S8 顾客流场做竖向连接与电梯井快线。
##   - TILE_STAIRS_DOUBLE：双跑（折返）楼梯间，4×3（dir 偶数）/ 3×4（dir 奇数），锚点左上角；规则与楼梯间一致：
##     连接上下相邻楼层同 footprint 可走格，放置后去掉上一层同 footprint 楼板（openings），允许在开口上续接楼梯类建筑。
## 墙体 / 门 / 承重柱（mall_wall_1/2/4、mall_door、mall_column 预制体）：
##   - TILE_WALL / TILE_WALL_2 / TILE_WALL_4 / TILE_DOOR：锚点为左上角格；dir 表示墙贴哪条格边：
##     N/S = 沿 X 的横墙（footprint 长 L×1，贴 footprint 北/南边），E/W = 沿 Z 的竖墙（footprint 1×L，贴东/西边）；
##     占用 footprint 全部 L 格（同 occupant），旋转绕锚点切换 N→E→S→W 并重新校验；
##   - TILE_COLUMN：1×1 承重柱，无方向。
## 事件约定：
##   EVT_TILE_PLACED   每次放置/旋转发一次，cell 为锚点格
##   EVT_TILE_REMOVED  每个被释放的格各发一次（货架两格都发）
##
## 费用：放置设备/动线格、加层、扩面积在校验通过后通过 S9_economy.spend(cost) 扣款；
## S9 不存在或没有 spend 方法时视为不扣款成功。拆除不返还。

const Protocol = preload("res://src/core/protocol.gd")

const MODULE_ID := "S1_grid"
const DEFAULT_FLOOR_W := 12
const DEFAULT_FLOOR_H := 8
const EXPAND_BORDER := 2
const SAVE_VERSION := 1
## 跨带最多跨越多少格（meta.span 的范围 1..MAX_BRIDGE_SPAN）。
const MAX_BRIDGE_SPAN := 12
## 楼梯间固定 2×3 footprint（相对锚点格的格偏移：宽 2（x）× 深 3（y））。
const STAIRS_FOOTPRINT: Array[Vector2i] = [
	Vector2i(0, 0), Vector2i(1, 0),
	Vector2i(0, 1), Vector2i(1, 1),
	Vector2i(0, 2), Vector2i(1, 2),
]
## 楼梯间旋转 90° 后的 3×2 footprint（宽 3 × 深 2）。
const STAIRS_FOOTPRINT_3X2: Array[Vector2i] = [
	Vector2i(0, 0), Vector2i(1, 0), Vector2i(2, 0),
	Vector2i(0, 1), Vector2i(1, 1), Vector2i(2, 1),
]
## 双跑楼梯间固定 4×3 footprint（dir 偶数：4 宽 × 3 深）与旋转 90° 后的 3×4 footprint（dir 奇数）。
const STAIRS_DOUBLE_FOOTPRINT_4X3: Array[Vector2i] = [
	Vector2i(0, 0), Vector2i(1, 0), Vector2i(2, 0), Vector2i(3, 0),
	Vector2i(0, 1), Vector2i(1, 1), Vector2i(2, 1), Vector2i(3, 1),
	Vector2i(0, 2), Vector2i(1, 2), Vector2i(2, 2), Vector2i(3, 2),
]
const STAIRS_DOUBLE_FOOTPRINT_3X4: Array[Vector2i] = [
	Vector2i(0, 0), Vector2i(1, 0), Vector2i(2, 0),
	Vector2i(0, 1), Vector2i(1, 1), Vector2i(2, 1),
	Vector2i(0, 2), Vector2i(1, 2), Vector2i(2, 2),
	Vector2i(0, 3), Vector2i(1, 3), Vector2i(2, 3),
]
## 店铺 footprint 缺失时的兜底（单格）。
const DEFAULT_SHOP_FOOTPRINT: Array[Vector2i] = [Vector2i(0, 0)]
## 查找店铺锚点时的最大搜索半径（格）。
const MAX_SHOP_EXTENT := 4

var floors: Array = []
var _world = null
var _next_occupant: int = 1
var _dirty_floors: Dictionary = {}
## 布局版本号：任何格子变化（放置/拆除/旋转/扩层/重置/读档）都会递增，供其它系统 O(1) 判断布局是否变化。
var _layout_version: int = 0

func module_id() -> String:
	return MODULE_ID

func setup(world) -> void:
	_world = world
	floors.clear()
	_dirty_floors.clear()
	_next_occupant = 1
	var bal := _balance()
	var w := int(bal.get("starting_floor_w", DEFAULT_FLOOR_W))
	var h := int(bal.get("starting_floor_h", DEFAULT_FLOOR_H))
	if w <= 0:
		w = DEFAULT_FLOOR_W
	if h <= 0:
		h = DEFAULT_FLOOR_H
	floors.append(_make_floor(w, h))

## S1 的 step：只清算延迟脏集合（布局变更已通过事件即时通知）。
func step(_tick: int) -> void:
	_dirty_floors.clear()

# ---------------------------------------------------------------------------
# 公开查询
# ---------------------------------------------------------------------------

func get_floor_count() -> int:
	_ensure_init()
	return floors.size()

func get_floor_size(floor: int) -> Vector2i:
	_ensure_init()
	if not _valid_floor(floor):
		return Vector2i.ZERO
	var f: Dictionary = floors[floor]
	return Vector2i(int(f["w"]), int(f["h"]))

func in_bounds(floor: int, cell: Vector2i) -> bool:
	_ensure_init()
	if not _valid_floor(floor):
		return false
	var f: Dictionary = floors[floor]
	var w := int(f["w"])
	var h := int(f["h"])
	return cell.x >= 0 and cell.y >= 0 and cell.x < w and cell.y < h

## 该格是否位于可建区域内（越界/非法楼层返回 false）。
func is_buildable(floor: int, cell: Vector2i) -> bool:
	_ensure_init()
	if not in_bounds(floor, cell):
		return false
	var f: Dictionary = floors[floor]
	var mask: PackedByteArray = f["buildable"]
	return int(mask[_index(floor, cell)]) != 0

## 设置某层的可建区域掩码（长度必须为 w*h；非 0 = 可建，0 = 不可建）。
## 传 null 或空数组 = 恢复整层可建。非法输入返回 false 且不改动现有掩码。
func set_buildable_mask(floor: int, mask) -> bool:
	_ensure_init()
	if not _valid_floor(floor):
		return false
	var f: Dictionary = floors[floor]
	var parsed = _parse_mask(mask, int(f["w"]) * int(f["h"]))
	if parsed == null:
		return false
	f["buildable"] = parsed
	return true

## 取某层可建掩码的副本（长度 w*h；非法楼层返回空数组）。
func get_buildable_mask(floor: int) -> PackedByteArray:
	_ensure_init()
	if not _valid_floor(floor):
		return PackedByteArray()
	var mask: PackedByteArray = floors[floor]["buildable"]
	return mask.duplicate()

## 该格楼板是否已被下层楼梯间去掉（楼梯间开口 / 楼板洞）。越界/非法楼层返回 false。
func is_stairwell_opening(floor: int, cell: Vector2i) -> bool:
	_ensure_init()
	if not in_bounds(floor, cell):
		return false
	var f: Dictionary = floors[floor]
	var op: PackedByteArray = f.get("openings", PackedByteArray())
	if op.is_empty():
		return false
	return int(op[_index(floor, cell)]) != 0

## is_stairwell_opening 的别名（语义更直观：楼板已去掉）。
func is_floor_opening(floor: int, cell: Vector2i) -> bool:
	return is_stairwell_opening(floor, cell)

## is_stairwell_opening 的别名：该格楼板已被下层楼梯间去掉。
func is_floor_removed(floor: int, cell: Vector2i) -> bool:
	return is_stairwell_opening(floor, cell)

## 某店铺锚点格对应的全部占用格（世界坐标；非法/非店铺返回空数组）。cell 可传任意店铺占用格。
func get_shop_cells(floor: int, cell: Vector2i) -> Array[Vector2i]:
	if not in_bounds(floor, cell):
		return []
	if get_kind(floor, cell) != Protocol.TILE_SHOP:
		return []
	var anchor := get_anchor(floor, cell)
	var sid := _shop_id_from_meta(_stored_meta(floor, anchor))
	var d := get_dir(floor, anchor)
	return _shop_cells_at(anchor, d, sid)

## 某楼梯间锚点格对应的全部占用格（2×3 世界坐标；非法/非楼梯返回空数组）。cell 可传任意占用格。
func get_stairs_cells(floor: int, cell: Vector2i) -> Array[Vector2i]:
	if not in_bounds(floor, cell):
		return []
	if get_kind(floor, cell) != Protocol.TILE_STAIRS:
		return []
	var anchor := get_anchor(floor, cell)
	var d := get_dir(floor, anchor)
	if d < 0 or d > 3:
		d = 0
	return _stairs_cells_at(anchor, d)

## 该格是否是垂直带的「对应格」：下层有上行垂直带（UP 的上格），或上层有下行垂直带（DOWN 的下格）。
## 对应格是竖井穿过本层的位置，只能放垂直带（同向续接竖井），不能放其它建筑。
## 某双跑楼梯间锚点格对应的全部占用格（4×3 / 3×4 世界坐标；非法/非双跑楼梯返回空数组）。cell 可传任意占用格。
func get_stairs_double_cells(floor: int, cell: Vector2i) -> Array[Vector2i]:
	if not in_bounds(floor, cell):
		return []
	if get_kind(floor, cell) != Protocol.TILE_STAIRS_DOUBLE:
		return []
	var anchor := get_anchor(floor, cell)
	var d := get_dir(floor, anchor)
	if d < 0 or d > 3:
		d = Protocol.DIR_NORTH
	return _stairs_double_cells_at(anchor, d)

## 某电梯锚点格对应的全部占用格（2×3 / 3×2 世界坐标；非法/非电梯返回空数组）。cell 可传任意占用格。
func get_elevator_cells(floor: int, cell: Vector2i) -> Array[Vector2i]:
	if not in_bounds(floor, cell):
		return []
	if get_kind(floor, cell) != Protocol.TILE_ELEVATOR:
		return []
	var anchor := get_anchor(floor, cell)
	var d := get_dir(floor, anchor)
	if d < 0 or d > 3:
		d = Protocol.DIR_NORTH
	return _stairs_cells_at(anchor, d)

func is_vertical_belt_only_cell(floor: int, cell: Vector2i) -> bool:
	_ensure_init()
	if not in_bounds(floor, cell):
		return false
	if _valid_floor(floor - 1):
		if get_kind(floor - 1, cell) == Protocol.TILE_VERTICAL_BELT and get_dir(floor - 1, cell) == Protocol.VERT_UP:
			return true
	if _valid_floor(floor + 1):
		if get_kind(floor + 1, cell) == Protocol.TILE_VERTICAL_BELT and get_dir(floor + 1, cell) == Protocol.VERT_DOWN:
			return true
	return false

## 跨带跨越格数（从 meta 解析，默认 1；非法返回 -1）。
func _bridge_span_from_meta(meta: Dictionary) -> int:
	var raw = meta.get("span", 1)
	if raw is bool:
		return -1
	if not (raw is int or raw is float):
		return -1
	var n := int(raw)
	if float(raw) != float(n):
		return -1
	if n < 1 or n > MAX_BRIDGE_SPAN:
		return -1
	return n

## 跨带锚点格的跨越格数（1..MAX_BRIDGE_SPAN）；非跨带格返回 0。传入落地格也行（按锚点取）。
func get_bridge_span(floor: int, cell: Vector2i) -> int:
	_ensure_init()
	if not in_bounds(floor, cell):
		return 0
	if get_kind(floor, cell) != Protocol.TILE_BRIDGE_BELT:
		return 0
	var anchor := get_anchor(floor, cell)
	var n := _bridge_span_from_meta(_stored_meta(floor, anchor))
	return n if n >= 1 else 1

## 店铺类型 id（仅 TILE_SHOP 格；无 meta / 非店铺返回 ""）。
func get_shop_id(floor: int, cell: Vector2i) -> String:
	_ensure_init()
	if not in_bounds(floor, cell):
		return ""
	if get_kind(floor, cell) != Protocol.TILE_SHOP:
		return ""
	var anchor := get_anchor(floor, cell)
	return _shop_id_from_meta(_stored_meta(floor, anchor))

## 机器类型 id（仅 TILE_MACHINE 格；cell 可传任意占用格；无 meta / 非机器返回 ""）。
func get_machine_id(floor: int, cell: Vector2i) -> String:
	_ensure_init()
	if not in_bounds(floor, cell):
		return ""
	if get_kind(floor, cell) != Protocol.TILE_MACHINE:
		return ""
	var anchor := get_anchor(floor, cell)
	return _machine_id_from_meta(_stored_meta(floor, anchor))

## 该格是否位于某条跨带的跨越段下方（跨带锚点在 cell - DIR_VECTORS[d] * dist，方向 d，且 dist <= span）。
## 被跨越的格只能放平面带家族（传送带 / 分流器 / 合流器），不能放其它建筑。
func is_under_bridge(floor: int, cell: Vector2i) -> bool:
	_ensure_init()
	if not in_bounds(floor, cell):
		return false
	for d in 4:
		var dv: Vector2i = Protocol.DIR_VECTORS[d]
		for dist in range(1, MAX_BRIDGE_SPAN + 1):
			var a: Vector2i = cell - dv * dist
			if not in_bounds(floor, a):
				break
			if get_kind(floor, a) != Protocol.TILE_BRIDGE_BELT or get_dir(floor, a) != d:
				continue
			if get_anchor(floor, a) != a:
				continue  # 落地格不是锚点
			var sp := _bridge_span_from_meta(_stored_meta(floor, a))
			if sp < 1:
				sp = 1
			if dist <= sp:
				return true
	return false

## 垂直带方向约束：返回 "" 表示可放/可转，否则返回拒绝原因 "vertical_belt_only"。
## - 对应格（UP 的上格 / DOWN 的下格）只能是空格或同向垂直带（不能压着其它建筑，也不能反向）；
## - 本格若已是下层上行带 / 上层下行带的对应格，方向必须与竖井一致。
func _vertical_belt_conflict(floor: int, cell: Vector2i, dir: int) -> String:
	var adj := floor + (1 if dir == Protocol.VERT_UP else -1)
	var adj_kind := get_kind(adj, cell)
	if adj_kind != Protocol.TILE_EMPTY:
		if adj_kind != Protocol.TILE_VERTICAL_BELT or get_dir(adj, cell) != dir:
			return "vertical_belt_only"
	if _valid_floor(floor - 1):
		if get_kind(floor - 1, cell) == Protocol.TILE_VERTICAL_BELT and get_dir(floor - 1, cell) == Protocol.VERT_UP and dir != Protocol.VERT_UP:
			return "vertical_belt_only"
	if _valid_floor(floor + 1):
		if get_kind(floor + 1, cell) == Protocol.TILE_VERTICAL_BELT and get_dir(floor + 1, cell) == Protocol.VERT_DOWN and dir != Protocol.VERT_DOWN:
			return "vertical_belt_only"
	return ""

func get_kind(floor: int, cell: Vector2i) -> int:
	if not in_bounds(floor, cell):
		return Protocol.TILE_EMPTY
	var f: Dictionary = floors[floor]
	return int(f["kind"][_index(floor, cell)])

func get_dir(floor: int, cell: Vector2i) -> int:
	if not in_bounds(floor, cell):
		return Protocol.DIR_NONE
	var k := get_kind(floor, cell)
	if not _kind_has_dir(k):
		return Protocol.DIR_NONE
	var f: Dictionary = floors[floor]
	var d := int(f["dir"][_index(floor, cell)])
	# 旧存档 / 旧布局里无方向楼梯间 / 旧 1×1 电梯可能存了 255（DIR_NONE 写入 PackedByteArray）：按默认朝向 0 处理
	if (k == Protocol.TILE_STAIRS or k == Protocol.TILE_STAIRS_DOUBLE or k == Protocol.TILE_ELEVATOR) and d > 3:
		return Protocol.DIR_NORTH
	return d

func get_occupant(floor: int, cell: Vector2i) -> int:
	if not in_bounds(floor, cell):
		return 0
	var f: Dictionary = floors[floor]
	return int(f["occupant"][_index(floor, cell)])

## 注意：本方法在语义上就是 get_meta(floor: int, cell: Vector2i) -> Dictionary。
## GDScript 的 Object 自带原生 get_meta(StringName, Variant)，无法同名重载不同签名；
## 这里用与之兼容的宽签名 + warning_ignore 实现脚本覆写，调用 get_meta(floor, cell) 会进入本方法。
@warning_ignore("native_method_override")
func get_meta(key: Variant, default: Variant = null) -> Dictionary:
	if not (key is int or key is float):
		return {}
	var cell_raw = _to_cell(default)
	if cell_raw == null:
		return {}
	return _get_meta_impl(int(key), cell_raw)

func _get_meta_impl(floor: int, cell: Vector2i) -> Dictionary:
	if not in_bounds(floor, cell):
		return {}
	if get_kind(floor, cell) == Protocol.TILE_EMPTY:
		return {}
	var anchor := get_anchor(floor, cell)
	return _stored_meta(floor, anchor).duplicate(true)

## 锚点格（货架 / 跨带 / 多格店铺 / 2×3 楼梯间；其它格子与空格返回 cell 本身）。
func get_anchor(floor: int, cell: Vector2i) -> Vector2i:
	if not in_bounds(floor, cell):
		return cell
	var k := get_kind(floor, cell)
	if k == Protocol.TILE_SHELF:
		var d := get_dir(floor, cell)
		if d < 0 or d > 3:
			return cell
		var prev: Vector2i = cell - Protocol.DIR_VECTORS[d]
		if in_bounds(floor, prev) and get_kind(floor, prev) == Protocol.TILE_SHELF \
				and get_dir(floor, prev) == d and get_occupant(floor, prev) == get_occupant(floor, cell):
			return prev
		return cell
	if k == Protocol.TILE_BRIDGE_BELT:
		var d2 := get_dir(floor, cell)
		if d2 < 0 or d2 > 3:
			return cell
		var occ := get_occupant(floor, cell)
		var dv: Vector2i = Protocol.DIR_VECTORS[d2]
		for dist in range(1, MAX_BRIDGE_SPAN + 2):
			var a: Vector2i = cell - dv * dist
			if not in_bounds(floor, a):
				break
			if get_kind(floor, a) == Protocol.TILE_BRIDGE_BELT and get_dir(floor, a) == d2 and get_occupant(floor, a) == occ:
				var sp := _bridge_span_from_meta(_stored_meta(floor, a))
				if sp < 1:
					sp = 1
				if dist == sp + 1:
					return a
		return cell
	if k == Protocol.TILE_SHOP:
		var sd := get_dir(floor, cell)
		if sd < 0 or sd > 3:
			return cell
		var socc := get_occupant(floor, cell)
		if socc <= 0:
			return cell
		for dx in range(-MAX_SHOP_EXTENT, MAX_SHOP_EXTENT + 1):
			for dy in range(-MAX_SHOP_EXTENT, MAX_SHOP_EXTENT + 1):
				var a2: Vector2i = cell + Vector2i(dx, dy)
				if not in_bounds(floor, a2):
					continue
				if get_kind(floor, a2) != Protocol.TILE_SHOP:
					continue
				if get_dir(floor, a2) != sd or get_occupant(floor, a2) != socc:
					continue
				var sid := _shop_id_from_meta(_stored_meta(floor, a2))
				if sid == "":
					continue
				var scells := _shop_cells_at(a2, sd, sid)
				if scells.has(cell):
					return a2
		return cell
	if k == Protocol.TILE_MACHINE:
		# 多格机器（如 2×2 农田）：锚点 = 同 occupant / 同 dir 的某格，其 footprint 包含 cell
		var mocc0 := get_occupant(floor, cell)
		if mocc0 <= 0:
			return cell
		var mdir0 := get_dir(floor, cell)
		if mdir0 < 0 or mdir0 > 3:
			return cell
		for dx in range(-MAX_SHOP_EXTENT, MAX_SHOP_EXTENT + 1):
			for dy in range(-MAX_SHOP_EXTENT, MAX_SHOP_EXTENT + 1):
				var ma: Vector2i = cell + Vector2i(dx, dy)
				if not in_bounds(floor, ma):
					continue
				if get_kind(floor, ma) != Protocol.TILE_MACHINE:
					continue
				if get_dir(floor, ma) != mdir0 or get_occupant(floor, ma) != mocc0:
					continue
				var mid0 := _machine_id_from_meta(_stored_meta(floor, ma))
				if mid0 == "":
					continue
				var mcs := _machine_cells_at(ma, mdir0, mid0)
				if mcs.size() > 1 and mcs.has(cell):
					return ma
		return cell
	if k == Protocol.TILE_STAIRS_DOUBLE:
		var docc := get_occupant(floor, cell)
		if docc <= 0:
			return cell
		var ddir := get_dir(floor, cell)
		var doffs: Array[Vector2i] = STAIRS_DOUBLE_FOOTPRINT_3X4 if (ddir >= 0 and ddir % 2 == 1) else STAIRS_DOUBLE_FOOTPRINT_4X3
		for off in doffs:
			var da: Vector2i = cell - off
			if not in_bounds(floor, da):
				continue
			if get_kind(floor, da) != k or get_occupant(floor, da) != docc:
				continue
			var dleft: Vector2i = da + Vector2i(-1, 0)
			if in_bounds(floor, dleft) and get_kind(floor, dleft) == k and get_occupant(floor, dleft) == docc:
				continue
			var dup: Vector2i = da + Vector2i(0, -1)
			if in_bounds(floor, dup) and get_kind(floor, dup) == k and get_occupant(floor, dup) == docc:
				continue
			return da
		return cell
	if k == Protocol.TILE_STAIRS or k == Protocol.TILE_ELEVATOR:
		var tocc := get_occupant(floor, cell)
		if tocc <= 0:
			return cell
		var tdir := get_dir(floor, cell)
		var toffs: Array[Vector2i] = STAIRS_FOOTPRINT_3X2 if (tdir >= 0 and tdir % 2 == 1) else STAIRS_FOOTPRINT
		for off in toffs:
			var ta: Vector2i = cell - off
			if not in_bounds(floor, ta):
				continue
			if get_kind(floor, ta) != k or get_occupant(floor, ta) != tocc:
				continue
			# 锚点是 2×3 / 3×2 的左上角：左侧与上侧没有同 occupant 的同种格
			var left: Vector2i = ta + Vector2i(-1, 0)
			if in_bounds(floor, left) and get_kind(floor, left) == k and get_occupant(floor, left) == tocc:
				continue
			var up: Vector2i = ta + Vector2i(0, -1)
			if in_bounds(floor, up) and get_kind(floor, up) == k and get_occupant(floor, up) == tocc:
				continue
			return ta
		return cell
	if _is_wall_or_door(k):
		var wocc := get_occupant(floor, cell)
		if wocc <= 0:
			return cell
		var wdir := get_dir(floor, cell)
		if wdir < 0 or wdir > 3:
			wdir = Protocol.DIR_NORTH
		var wstep := Vector2i(1, 0) if (wdir == Protocol.DIR_NORTH or wdir == Protocol.DIR_SOUTH) else Vector2i(0, 1)
		var wa := cell
		while true:
			var wp: Vector2i = wa - wstep
			if not in_bounds(floor, wp):
				break
			if get_kind(floor, wp) != k or get_occupant(floor, wp) != wocc or get_dir(floor, wp) != wdir:
				break
			wa = wp
		return wa
	return cell

## 该格所属放置对象占用的全部格（货架两格、跨带两段、多格店铺、2×3 楼梯间、多格墙体；其它一格）。
func get_cells(floor: int, cell: Vector2i) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	if not in_bounds(floor, cell):
		return out
	var k := get_kind(floor, cell)
	if k == Protocol.TILE_EMPTY:
		return out
	if k == Protocol.TILE_SHOP:
		var s_anchor := get_anchor(floor, cell)
		var s_occ := get_occupant(floor, cell)
		var s_dir := get_dir(floor, s_anchor)
		var s_sid := _shop_id_from_meta(_stored_meta(floor, s_anchor))
		for c in _shop_cells_at(s_anchor, s_dir, s_sid):
			if in_bounds(floor, c) and get_kind(floor, c) == Protocol.TILE_SHOP and get_occupant(floor, c) == s_occ:
				out.append(c)
		if out.is_empty():
			out.append(cell)
		return out
	if k == Protocol.TILE_MACHINE:
		# 多格机器（footprint 多于一格）：返回整块占用格；单格机器走下方通用路径
		var m_anchor := get_anchor(floor, cell)
		var m_occ := get_occupant(floor, cell)
		var m_dir := get_dir(floor, m_anchor)
		var m_mid := _machine_id_from_meta(_stored_meta(floor, m_anchor))
		var m_cells := _machine_cells_at(m_anchor, m_dir, m_mid)
		if m_cells.size() > 1:
			for c in m_cells:
				if in_bounds(floor, c) and get_kind(floor, c) == Protocol.TILE_MACHINE and get_occupant(floor, c) == m_occ:
					out.append(c)
			if out.is_empty():
				out.append(cell)
			return out
	if k == Protocol.TILE_STAIRS_DOUBLE:
		var d_anchor := get_anchor(floor, cell)
		var d_occ := get_occupant(floor, cell)
		var d_dir := get_dir(floor, d_anchor)
		if d_dir < 0 or d_dir > 3:
			d_dir = 0
		for c in _stairs_double_cells_at(d_anchor, d_dir):
			if in_bounds(floor, c) and get_kind(floor, c) == k and get_occupant(floor, c) == d_occ:
				out.append(c)
		if out.is_empty():
			out.append(cell)
		return out
	if k == Protocol.TILE_STAIRS or k == Protocol.TILE_ELEVATOR:
		var t_anchor := get_anchor(floor, cell)
		var t_occ := get_occupant(floor, cell)
		var t_dir := get_dir(floor, t_anchor)
		if t_dir < 0 or t_dir > 3:
			t_dir = 0
		for c in _stairs_cells_at(t_anchor, t_dir):
			if in_bounds(floor, c) and get_kind(floor, c) == k and get_occupant(floor, c) == t_occ:
				out.append(c)
		if out.is_empty():
			out.append(cell)
		return out
	if _is_wall_or_door(k):
		var w_anchor := get_anchor(floor, cell)
		var w_occ := get_occupant(floor, cell)
		var w_dir := get_dir(floor, w_anchor)
		if w_dir < 0 or w_dir > 3:
			w_dir = Protocol.DIR_NORTH
		for c in _wall_cells_at(w_anchor, w_dir, _wall_length(k)):
			if in_bounds(floor, c) and get_kind(floor, c) == k and get_occupant(floor, c) == w_occ:
				out.append(c)
		if out.is_empty():
			out.append(cell)
		return out
	var anchor := get_anchor(floor, cell)
	out.append(anchor)
	if k == Protocol.TILE_SHELF:
		var d := get_dir(floor, anchor)
		if d >= 0 and d <= 3:
			var second: Vector2i = anchor + Protocol.DIR_VECTORS[d]
			if in_bounds(floor, second) and get_kind(floor, second) == Protocol.TILE_SHELF \
					and get_occupant(floor, second) == get_occupant(floor, anchor):
				out.append(second)
	elif k == Protocol.TILE_BRIDGE_BELT:
		var d2 := get_dir(floor, anchor)
		if d2 >= 0 and d2 <= 3:
			var sp := _bridge_span_from_meta(_stored_meta(floor, anchor))
			if sp < 1:
				sp = 1
			var landing: Vector2i = anchor + Protocol.DIR_VECTORS[d2] * (sp + 1)
			if in_bounds(floor, landing) and get_kind(floor, landing) == Protocol.TILE_BRIDGE_BELT \
					and get_occupant(floor, landing) == get_occupant(floor, anchor):
				out.append(landing)
	return out

func is_floor_dirty(floor: int) -> bool:
	return _dirty_floors.has(floor)

## 布局版本号（单调递增；布局有任何变化即变）。
func get_layout_version() -> int:
	return _layout_version

## 某层格子类型数组的副本（长度 w*h，行优先 idx = y*w + x；非法楼层返回空数组）。
## 供其它系统批量读取整层布局，避免逐格调用 get_kind。
func get_floor_kinds(floor: int) -> PackedByteArray:
	_ensure_init()
	if not _valid_floor(floor):
		return PackedByteArray()
	var f: Dictionary = floors[floor]
	var kind_p: PackedByteArray = f["kind"]
	return kind_p.duplicate()

## 某层楼板开口（楼梯间/电梯井挖洞）掩码的副本（长度 w*h；无开口/非法楼层返回空数组）。
func get_floor_openings(floor: int) -> PackedByteArray:
	_ensure_init()
	if not _valid_floor(floor):
		return PackedByteArray()
	var f: Dictionary = floors[floor]
	var op: PackedByteArray = f.get("openings", PackedByteArray())
	if op.size() != int(f["w"]) * int(f["h"]):
		return PackedByteArray()
	return op.duplicate()

## 取出并清空自上次调用以来的脏楼层列表（升序）。
func consume_dirty_floors() -> Array[int]:
	var out: Array[int] = []
	for k in _dirty_floors.keys():
		out.append(int(k))
	out.sort()
	_dirty_floors.clear()
	return out

# ---------------------------------------------------------------------------
# 费用查询
# ---------------------------------------------------------------------------

func get_add_floor_cost() -> int:
	_ensure_init()
	var costs = _balance().get("floor_unlock_costs", [])
	if not (costs is Array) or costs.is_empty():
		return 0
	var i := floors.size() - 1  # 当前 n 层 → 解锁第 n+1 层取 costs[n-1]
	if i < costs.size():
		return int(costs[i])
	var extra: int = i - costs.size() + 1
	return int(round(float(costs[costs.size() - 1]) * pow(2.0, float(extra))))

func get_expand_cost(floor: int) -> int:
	_ensure_init()
	if not _valid_floor(floor):
		return -1
	var bal := _balance()
	var base := float(bal.get("expand_cost_base", 300))
	var growth := float(bal.get("expand_cost_growth", 0.5))
	var n := int(floors[floor].get("expansions", 0))
	return int(round(base * pow(1.0 + growth, n)))

## 计算放置某格需要花费的金额（不扣款）。未知机器等非法组合返回 0，由 can_place 拒绝。
func get_tile_cost(kind: int, meta: Dictionary = {}) -> int:
	return _tile_cost(kind, meta)

# ---------------------------------------------------------------------------
# 放置合法性
# ---------------------------------------------------------------------------

func can_place(floor: int, cell: Vector2i, kind: int, dir: int, meta: Dictionary = {}) -> Dictionary:
	_ensure_init()
	if not _valid_floor(floor):
		return {"ok": false, "reason": "invalid_floor"}
	if not _is_valid_tile_kind(kind):
		return {"ok": false, "reason": "invalid_kind"}
	if _needs_2d_dir(kind):
		if dir < Protocol.DIR_NORTH or dir > Protocol.DIR_WEST:
			return {"ok": false, "reason": "invalid_direction"}
	elif kind == Protocol.TILE_VERTICAL_BELT:
		if dir != Protocol.VERT_UP and dir != Protocol.VERT_DOWN:
			return {"ok": false, "reason": "invalid_direction"}
	elif kind == Protocol.TILE_STAIRS or kind == Protocol.TILE_ELEVATOR or kind == Protocol.TILE_STAIRS_DOUBLE:
		if dir != Protocol.DIR_NONE and (dir < Protocol.DIR_NORTH or dir > Protocol.DIR_WEST):
			return {"ok": false, "reason": "invalid_direction"}
	if not in_bounds(floor, cell):
		return {"ok": false, "reason": "out_of_bounds"}
	# 只能在可建区域（地图上的地板单元）内建造。
	if not is_buildable(floor, cell):
		return {"ok": false, "reason": "not_buildable"}
	# 动线格与物流格不能混放：所有非空格（无论哪类）都占用该格。
	if get_kind(floor, cell) != Protocol.TILE_EMPTY:
		return {"ok": false, "reason": "occupied"}
	# 垂直带的对应格（竖井穿过本层的位置）只能放垂直带。
	if kind != Protocol.TILE_VERTICAL_BELT and is_vertical_belt_only_cell(floor, cell):
		return {"ok": false, "reason": "vertical_belt_only"}
	# 跨带跨越段下方只能放平面带家族（传送带 / 分流器 / 合流器）。
	if kind != Protocol.TILE_BELT and kind != Protocol.TILE_SPLITTER and kind != Protocol.TILE_MERGER and is_under_bridge(floor, cell):
		return {"ok": false, "reason": "blocked"}
	# 下层楼梯间已去掉本格楼板（开口）时，只能续接楼梯类建筑。
	if kind != Protocol.TILE_STAIRS and kind != Protocol.TILE_STAIRS_DOUBLE and is_stairwell_opening(floor, cell):
		return {"ok": false, "reason": "stairwell_opening"}

	if kind == Protocol.TILE_SHELF:
		var second: Vector2i = cell + Protocol.DIR_VECTORS[dir]
		if not in_bounds(floor, second):
			return {"ok": false, "reason": "out_of_bounds"}
		if not is_buildable(floor, second):
			return {"ok": false, "reason": "not_buildable"}
		if get_kind(floor, second) != Protocol.TILE_EMPTY:
			return {"ok": false, "reason": "occupied"}
		if is_vertical_belt_only_cell(floor, second):
			return {"ok": false, "reason": "vertical_belt_only"}
		if is_under_bridge(floor, second):
			return {"ok": false, "reason": "blocked"}
		if is_stairwell_opening(floor, second):
			return {"ok": false, "reason": "stairwell_opening"}
	elif kind == Protocol.TILE_BRIDGE_BELT:
		var span_n := _bridge_span_from_meta(meta)
		if span_n < 1:
			return {"ok": false, "reason": "invalid_span"}
		var dv: Vector2i = Protocol.DIR_VECTORS[dir]
		var landing: Vector2i = cell + dv * (span_n + 1)
		if not in_bounds(floor, landing):
			return {"ok": false, "reason": "out_of_bounds"}
		if not is_buildable(floor, landing):
			return {"ok": false, "reason": "not_buildable"}
		if get_kind(floor, landing) != Protocol.TILE_EMPTY:
			return {"ok": false, "reason": "occupied"}
		if is_vertical_belt_only_cell(floor, landing) or is_under_bridge(floor, landing):
			return {"ok": false, "reason": "blocked"}
		if is_stairwell_opening(floor, landing):
			return {"ok": false, "reason": "stairwell_opening"}
		# 跨越段（1..span 格）：只能是空、或平面带家族（另一条带从桥下穿过）；竖井对应格 / 另一条跨带下方都不能叠
		for i in range(1, span_n + 1):
			var sc: Vector2i = cell + dv * i
			if not in_bounds(floor, sc):
				return {"ok": false, "reason": "out_of_bounds"}
			if not is_buildable(floor, sc):
				return {"ok": false, "reason": "not_buildable"}
			if is_under_bridge(floor, sc):
				return {"ok": false, "reason": "blocked"}
			if is_stairwell_opening(floor, sc):
				return {"ok": false, "reason": "stairwell_opening"}
			var sk := get_kind(floor, sc)
			if sk != Protocol.TILE_EMPTY and sk != Protocol.TILE_BELT \
					and sk != Protocol.TILE_SPLITTER and sk != Protocol.TILE_MERGER:
				return {"ok": false, "reason": "blocked"}
			if sk == Protocol.TILE_EMPTY and is_vertical_belt_only_cell(floor, sc):
				return {"ok": false, "reason": "blocked"}
	elif kind == Protocol.TILE_VERTICAL_BELT:
		var adj := floor + (1 if dir == Protocol.VERT_UP else -1)
		if not _valid_floor(adj):
			return {"ok": false, "reason": "no_adjacent_floor"}
		if not in_bounds(adj, cell):
			return {"ok": false, "reason": "no_adjacent_floor"}
		if not is_buildable(adj, cell):
			return {"ok": false, "reason": "not_buildable"}
		if is_stairwell_opening(adj, cell):
			return {"ok": false, "reason": "stairwell_opening"}
		var vc := _vertical_belt_conflict(floor, cell, dir)
		if vc != "":
			return {"ok": false, "reason": vc}
	elif kind == Protocol.TILE_SHOP:
		var sid := _shop_id_from_meta(meta)
		if not _is_shop_id(sid):
			return {"ok": false, "reason": "unknown_shop"}
		var scells := _shop_cells_at(cell, dir, sid)
		var swhy := _check_footprint_cells(floor, scells, kind)
		if swhy != "":
			return {"ok": false, "reason": swhy}
		# 所有临街格（footprint 前排）的正前方都必须是 NPC 步行街地板
		for fc in _shop_frontage_at(cell, dir, sid):
			if not in_bounds(floor, fc) or get_kind(floor, fc) != Protocol.TILE_NPC_FLOOR:
				return {"ok": false, "reason": "needs_walkway"}
	elif kind == Protocol.TILE_STAIRS or kind == Protocol.TILE_STAIRS_DOUBLE:
		# 2×3 / 3×2 楼梯间 或 4×3 / 3×4 双跑楼梯间：本层 footprint 全部可放；至少一个相邻楼层可承接；
		# 上层若存在则需能去掉楼板且没有非楼梯类建筑
		var t_dir: int = dir if (dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST) else Protocol.DIR_NORTH
		var tcells := _stairs_cells_for_kind(kind, cell, t_dir)
		var twhy := _check_footprint_cells(floor, tcells, kind)
		if twhy != "":
			return {"ok": false, "reason": twhy}
		var has_adj := false
		for df in [-1, 1]:
			var af: int = floor + int(df)
			if _valid_floor(af) and _cells_all_buildable(af, tcells):
				has_adj = true
				break
		if not has_adj:
			return {"ok": false, "reason": "no_adjacent_floor"}
		if _valid_floor(floor + 1):
			if not _cells_all_in_bounds(floor + 1, tcells):
				return {"ok": false, "reason": "out_of_bounds"}
			if not _cells_all_buildable(floor + 1, tcells):
				return {"ok": false, "reason": "not_buildable"}
			for uc in tcells:
				var uk := get_kind(floor + 1, uc)
				if uk != Protocol.TILE_EMPTY and uk != Protocol.TILE_STAIRS and uk != Protocol.TILE_STAIRS_DOUBLE:
					return {"ok": false, "reason": "occupied_above"}
	elif kind == Protocol.TILE_ELEVATOR:
		# 2×3 / 3×2 电梯竖井：贯穿所有楼层（每层同 footprint 同 occupant）；至少需要 2 层，所有楼层 footprint 都必须可放
		if floors.size() < 2:
			return {"ok": false, "reason": "no_adjacent_floor"}
		var e_dir: int = dir if (dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST) else Protocol.DIR_NORTH
		var ecells := _stairs_cells_at(cell, e_dir)
		for fi in floors.size():
			var ewhy := _check_footprint_cells(fi, ecells, kind)
			if ewhy != "":
				return {"ok": false, "reason": ewhy}
	elif _is_wall_or_door(kind):
		# 墙体 / 门：沿墙方向占 L 格，整条 footprint 都需可放
		var wcells := _wall_cells_at(cell, dir, _wall_length(kind))
		var wwhy := _check_footprint_cells(floor, wcells, kind)
		if wwhy != "":
			return {"ok": false, "reason": wwhy}
	elif kind == Protocol.TILE_MACHINE:
		var mid := _machine_id_from_meta(meta)
		if mid == "" or mid == "shelf":
			return {"ok": false, "reason": "unknown_machine"}
		if _data() != null and _data().get_machine(mid).is_empty():
			return {"ok": false, "reason": "unknown_machine"}
		# 多格机器（machines.json 带 footprint，如 2×2 微型农田）：整块 footprint 都需可放
		var mcells := _machine_cells_at(cell, dir, mid)
		if mcells.size() > 1:
			var mwhy := _check_footprint_cells(floor, mcells, kind)
			if mwhy != "":
				return {"ok": false, "reason": mwhy}
	return {"ok": true, "reason": ""}

# ---------------------------------------------------------------------------
# 布局修改
# ---------------------------------------------------------------------------

func place(floor: int, cell: Vector2i, kind: int, dir: int = Protocol.DIR_NONE, meta: Dictionary = {}) -> bool:
	var reason := _place_checked(floor, cell, kind, dir, meta)
	if reason == "":
		return true
	if reason == "no_cash":
		_emit_rejected(Protocol.CMD_PLACE_TILE, reason)
	return false

func remove(floor: int, cell: Vector2i) -> bool:
	return _remove_checked(floor, cell) == ""

func rotate(floor: int, cell: Vector2i) -> bool:
	return _rotate_checked(floor, cell) == ""

func add_floor() -> bool:
	var reason := _add_floor_checked()
	if reason == "":
		return true
	if reason == "no_cash":
		_emit_rejected(Protocol.CMD_ADD_FLOOR, reason)
	return false

func expand_floor(floor: int) -> bool:
	var reason := _expand_floor_checked(floor)
	if reason == "":
		return true
	if reason == "no_cash":
		_emit_rejected(Protocol.CMD_EXPAND_FLOOR, reason)
	return false

## 以给定尺寸重建全部楼层（清空所有楼层内容与占用者；用于载入地图布局/演示场景，不扣费）。
## floor_sizes: Array，下标即楼层号（0 = 1F），每项为 Vector2i(w, h) 或 [w, h]。
## buildable_masks: 可选，与 floor_sizes 等长；每项为该层的可建掩码（见 set_buildable_mask，null/空 = 整层可建）。
## 尺寸/掩码非法或列表为空时返回 false 且不改动现有楼层。成功返回 true。
func reset_layout(floor_sizes: Array, buildable_masks: Array = []) -> bool:
	if floor_sizes.is_empty():
		return false
	if not buildable_masks.is_empty() and buildable_masks.size() != floor_sizes.size():
		return false
	var parsed: Array = []
	for i in floor_sizes.size():
		var s = floor_sizes[i]
		var w := 0
		var h := 0
		if s is Vector2i:
			w = (s as Vector2i).x
			h = (s as Vector2i).y
		elif s is Vector2:
			w = int((s as Vector2).x)
			h = int((s as Vector2).y)
		elif s is Array and (s as Array).size() >= 2:
			w = int(s[0])
			h = int(s[1])
		if w <= 0 or h <= 0 or w * h > 65536:
			return false
		var nf := _make_floor(w, h)
		if not buildable_masks.is_empty():
			var parsed_mask = _parse_mask(buildable_masks[i], w * h)
			if parsed_mask == null:
				return false
			nf["buildable"] = parsed_mask
		parsed.append(nf)
	floors = parsed
	_dirty_floors.clear()
	_layout_version += 1
	_next_occupant = 1
	return true

# ---------------------------------------------------------------------------
# 命令处理
# ---------------------------------------------------------------------------

func handle_command(type: StringName, payload: Dictionary) -> bool:
	if type == Protocol.CMD_PLACE_TILE:
		var p_floor := int(payload.get("floor", 0))
		var p_cell = _to_cell(payload.get("cell", null))
		if p_cell == null:
			_emit_rejected(type, "invalid_cell")
			return true
		var p_kind := int(payload.get("kind", -1))
		var p_dir := int(payload.get("dir", Protocol.DIR_NONE))
		var p_meta_raw = payload.get("meta", {})
		var p_meta: Dictionary = p_meta_raw if p_meta_raw is Dictionary else {}
		var p_reason := _place_checked(p_floor, p_cell, p_kind, p_dir, p_meta)
		if p_reason != "":
			_emit_rejected(type, p_reason)
		return true
	if type == Protocol.CMD_REMOVE_TILE:
		var r_floor := int(payload.get("floor", 0))
		var r_cell = _to_cell(payload.get("cell", null))
		if r_cell == null:
			_emit_rejected(type, "invalid_cell")
			return true
		var r_reason := _remove_checked(r_floor, r_cell)
		if r_reason != "":
			_emit_rejected(type, r_reason)
		return true
	if type == Protocol.CMD_ROTATE_TILE:
		var t_floor := int(payload.get("floor", 0))
		var t_cell = _to_cell(payload.get("cell", null))
		if t_cell == null:
			_emit_rejected(type, "invalid_cell")
			return true
		var t_reason := _rotate_checked(t_floor, t_cell)
		if t_reason != "":
			_emit_rejected(type, t_reason)
		return true
	if type == Protocol.CMD_ADD_FLOOR:
		var a_reason := _add_floor_checked()
		if a_reason != "":
			_emit_rejected(type, a_reason)
		return true
	if type == Protocol.CMD_EXPAND_FLOOR:
		var e_reason := _expand_floor_checked(int(payload.get("floor", 0)))
		if e_reason != "":
			_emit_rejected(type, e_reason)
		return true
	return false

# ---------------------------------------------------------------------------
# 存档
# ---------------------------------------------------------------------------

func to_dict() -> Dictionary:
	_ensure_init()
	var out_floors: Array = []
	for f_var in floors:
		var f: Dictionary = f_var
		var w := int(f["w"])
		var h := int(f["h"])
		var n := w * h
		var kind_arr: Array = []
		kind_arr.resize(n)
		var dir_arr: Array = []
		dir_arr.resize(n)
		var occ_arr: Array = []
		occ_arr.resize(n)
		var kind_p: PackedByteArray = f["kind"]
		var dir_p: PackedByteArray = f["dir"]
		var occ_p: PackedInt32Array = f["occupant"]
		for i in n:
			kind_arr[i] = int(kind_p[i])
			dir_arr[i] = int(dir_p[i])
			occ_arr[i] = int(occ_p[i])
		var meta_out: Dictionary = {}
		var meta_in: Dictionary = f["meta"]
		for key in meta_in.keys():
			var val = meta_in[key]
			if val is Dictionary and not (val as Dictionary).is_empty():
				meta_out[str(int(key))] = (val as Dictionary).duplicate(true)
		var mask_p: PackedByteArray = f["buildable"]
		var all_buildable := true
		for i in n:
			if mask_p[i] == 0:
				all_buildable = false
				break
		var floor_out := {
			"w": w,
			"h": h,
			"kind": kind_arr,
			"dir": dir_arr,
			"occupant": occ_arr,
			"meta": meta_out,
			"expansions": int(f.get("expansions", 0)),
		}
		# 整层可建（默认）时不写 buildable，保持旧存档格式不变
		if not all_buildable:
			var mask_arr: Array = []
			mask_arr.resize(n)
			for i in n:
				mask_arr[i] = int(mask_p[i])
			floor_out["buildable"] = mask_arr
		# 没有楼梯间开口时不写 openings，保持旧存档格式不变
		var open_p: PackedByteArray = f.get("openings", PackedByteArray())
		if open_p.size() == n:
			var any_open := false
			for i in n:
				if open_p[i] != 0:
					any_open = true
					break
			if any_open:
				var open_arr: Array = []
				open_arr.resize(n)
				for i in n:
					open_arr[i] = int(open_p[i])
				floor_out["openings"] = open_arr
		out_floors.append(floor_out)
	return {
		"version": SAVE_VERSION,
		"next_occupant": _next_occupant,
		"floors": out_floors,
	}

func from_dict(d: Dictionary) -> bool:
	if not (d is Dictionary) or not d.has("floors") or not (d["floors"] is Array):
		return false
	var raw_floors: Array = d["floors"]
	if raw_floors.is_empty():
		return false
	var parsed_floors: Array = []
	var max_occ := 0
	for fd_var in raw_floors:
		if not (fd_var is Dictionary):
			return false
		var fd: Dictionary = fd_var
		for req in ["w", "h", "kind", "dir", "occupant"]:
			if not fd.has(req):
				return false
		var w := int(fd["w"])
		var h := int(fd["h"])
		if w <= 0 or h <= 0:
			return false
		var n := w * h
		var kind_list = _to_int_list(fd["kind"])
		var dir_list = _to_int_list(fd["dir"])
		var occ_list = _to_int_list(fd["occupant"])
		if kind_list == null or dir_list == null or occ_list == null:
			return false
		if (kind_list as Array).size() != n or (dir_list as Array).size() != n or (occ_list as Array).size() != n:
			return false
		var kind_p := PackedByteArray()
		kind_p.resize(n)
		var dir_p := PackedByteArray()
		dir_p.resize(n)
		var occ_p := PackedInt32Array()
		occ_p.resize(n)
		for i in n:
			var kv := int(kind_list[i])
			var dv := int(dir_list[i])
			var ov := int(occ_list[i])
			if kv < 0 or kv > 255 or dv < 0 or dv > 255 or ov < 0:
				return false
			kind_p[i] = kv
			dir_p[i] = dv
			occ_p[i] = ov
			if ov > max_occ:
				max_occ = ov
		var meta_out: Dictionary = {}
		var meta_raw = fd.get("meta", {})
		if not (meta_raw is Dictionary):
			return false
		for key in (meta_raw as Dictionary).keys():
			var idx := -1
			if key is int or key is float:
				idx = int(key)
			elif key is String:
				var ks: String = key
				if not ks.is_valid_int():
					return false
				idx = ks.to_int()
			else:
				return false
			if idx < 0 or idx >= n:
				return false
			var mv = (meta_raw as Dictionary)[key]
			if not (mv is Dictionary):
				return false
			meta_out[idx] = (mv as Dictionary).duplicate(true)
		var exp := int(fd.get("expansions", 0))
		if exp < 0:
			return false
		var mask_out := PackedByteArray()
		mask_out.resize(n)
		mask_out.fill(1)
		if fd.has("buildable"):
			var b_list = _to_int_list(fd["buildable"])
			if b_list == null or (b_list as Array).size() != n:
				return false
			for i in n:
				var bv := int(b_list[i])
				if bv < 0 or bv > 255:
					return false
				mask_out[i] = bv
		var open_out := PackedByteArray()
		open_out.resize(n)
		if fd.has("openings"):
			var o_list = _to_int_list(fd["openings"])
			if o_list == null or (o_list as Array).size() != n:
				return false
			for i in n:
				var ov := int(o_list[i])
				if ov != 0 and ov != 1:
					return false
				open_out[i] = ov
		parsed_floors.append({
			"w": w,
			"h": h,
			"kind": kind_p,
			"dir": dir_p,
			"occupant": occ_p,
			"meta": meta_out,
			"expansions": exp,
			"buildable": mask_out,
			"openings": open_out,
		})
	var next_occ := int(d.get("next_occupant", max_occ + 1))
	if next_occ <= max_occ:
		next_occ = max_occ + 1
	# 全部校验通过后才替换状态
	floors = parsed_floors
	_next_occupant = next_occ
	_dirty_floors.clear()
	_layout_version += 1
	return true

# ---------------------------------------------------------------------------
# 内部：放置 / 拆除 / 旋转 / 加层 / 扩面积（返回 "" 表示成功，否则为拒绝原因）
# ---------------------------------------------------------------------------

func _place_checked(floor: int, cell: Vector2i, kind: int, dir: int, meta: Dictionary) -> String:
	_ensure_init()
	var chk := can_place(floor, cell, kind, dir, meta)
	if not bool(chk.get("ok", false)):
		return String(chk.get("reason", "invalid"))
	var cost := _tile_cost(kind, meta)
	if not _spend(cost):
		return "no_cash"
	_apply_place(floor, cell, kind, dir, meta)
	return ""

func _apply_place(floor: int, cell: Vector2i, kind: int, dir: int, meta: Dictionary) -> void:
	var f: Dictionary = floors[floor]
	var w := int(f["w"])
	var kind_p: PackedByteArray = f["kind"]
	var dir_p: PackedByteArray = f["dir"]
	var occ_p: PackedInt32Array = f["occupant"]
	var meta_dict: Dictionary = f["meta"]
	var stored_dir := _normalize_dir(kind, dir)
	var occ := _next_occupant
	_next_occupant += 1
	var cells: Array[Vector2i] = [cell]
	if kind == Protocol.TILE_SHELF:
		cells.append(cell + Protocol.DIR_VECTORS[stored_dir])
	elif kind == Protocol.TILE_BRIDGE_BELT:
		var sp := _bridge_span_from_meta(meta)
		if sp < 1:
			sp = 1
		cells.append(cell + Protocol.DIR_VECTORS[stored_dir] * (sp + 1))
	elif kind == Protocol.TILE_SHOP:
		cells = _shop_cells_at(cell, stored_dir, _shop_id_from_meta(meta))
	elif kind == Protocol.TILE_MACHINE:
		var mid_ap := _machine_id_from_meta(meta)
		if mid_ap != "":
			cells = _machine_cells_at(cell, stored_dir, mid_ap)
	elif kind == Protocol.TILE_STAIRS or kind == Protocol.TILE_STAIRS_DOUBLE:
		cells = _stairs_cells_for_kind(kind, cell, stored_dir)
	elif _is_wall_or_door(kind):
		cells = _wall_cells_at(cell, stored_dir, _wall_length(kind))
	elif kind == Protocol.TILE_ELEVATOR:
		cells = _stairs_cells_at(cell, stored_dir)
	for c in cells:
		var i := c.y * w + c.x
		kind_p[i] = kind
		dir_p[i] = stored_dir
		occ_p[i] = occ
	f["kind"] = kind_p
	f["dir"] = dir_p
	f["occupant"] = occ_p
	if not meta.is_empty():
		meta_dict[_index(floor, cell)] = meta.duplicate(true)
	_mark_dirty(floor)
	# 楼梯间 / 双跑楼梯间放置后去掉上一层对应 footprint 的楼板（openings 掩码）
	if (kind == Protocol.TILE_STAIRS or kind == Protocol.TILE_STAIRS_DOUBLE) and _valid_floor(floor + 1):
		_set_openings(floor + 1, cells, 1)
		_mark_dirty(floor + 1)
	# 电梯竖井：贯穿所有楼层，同 footprint / dir / occupant 写入每一层
	if kind == Protocol.TILE_ELEVATOR:
		for fi in floors.size():
			if fi == floor:
				continue
			var ef: Dictionary = floors[fi]
			var ew := int(ef["w"])
			var ek: PackedByteArray = ef["kind"]
			var ed: PackedByteArray = ef["dir"]
			var eo: PackedInt32Array = ef["occupant"]
			for ec in cells:
				var ei: int = ec.y * ew + ec.x
				ek[ei] = kind
				ed[ei] = stored_dir
				eo[ei] = occ
			ef["kind"] = ek
			ef["dir"] = ed
			ef["occupant"] = eo
			_mark_dirty(fi)
		# 电梯井贯穿所有楼层：2F 及以上同 footprint 的楼板去掉（openings），形成连续井道；
		# 1F 楼板保留作为井底（轿厢停在 1F 时踩在楼面上）。
		for fi_o in floors.size():
			if fi_o <= 0:
				continue
			_set_openings(fi_o, cells, 1)
			_mark_dirty(fi_o)
	_emit(Protocol.EVT_TILE_PLACED, {
		"floor": floor,
		"cell": cell,
		"kind": kind,
		"dir": stored_dir,
		"meta": meta.duplicate(true),
	})

func _remove_checked(floor: int, cell: Vector2i) -> String:
	_ensure_init()
	if not _valid_floor(floor):
		return "invalid_floor"
	if not in_bounds(floor, cell):
		return "out_of_bounds"
	var k := get_kind(floor, cell)
	if k == Protocol.TILE_EMPTY:
		return "empty"
	var cells := get_cells(floor, cell)
	if k == Protocol.TILE_ELEVATOR:
		# 电梯竖井：拆任意一层都清除所有楼层的同 occupant 电梯格
		var e_occ := get_occupant(floor, cell)
		for fi in floors.size():
			var ef: Dictionary = floors[fi]
			var ew := int(ef["w"])
			var ek: PackedByteArray = ef["kind"]
			var ed: PackedByteArray = ef["dir"]
			var eo: PackedInt32Array = ef["occupant"]
			var removed_here: Array[Vector2i] = []
			for ec in cells:
				if in_bounds(fi, ec):
					var ei: int = ec.y * ew + ec.x
					if ek[ei] == Protocol.TILE_ELEVATOR and eo[ei] == e_occ:
						ek[ei] = Protocol.TILE_EMPTY
						ed[ei] = 0
						eo[ei] = 0
						removed_here.append(ec)
			ef["kind"] = ek
			ef["dir"] = ed
			ef["occupant"] = eo
			if not removed_here.is_empty():
				# 拆除电梯井：2F 及以上对应 footprint 的楼板恢复
				if fi >= 1:
					_set_openings(fi, removed_here, 0)
				_mark_dirty(fi)
				for rc in removed_here:
					_emit(Protocol.EVT_TILE_REMOVED, {"floor": fi, "cell": rc, "kind": k})
		return ""
	var anchor := cells[0]
	var f: Dictionary = floors[floor]
	var w := int(f["w"])
	var kind_p: PackedByteArray = f["kind"]
	var dir_p: PackedByteArray = f["dir"]
	var occ_p: PackedInt32Array = f["occupant"]
	var meta_dict: Dictionary = f["meta"]
	for c in cells:
		var i := c.y * w + c.x
		kind_p[i] = Protocol.TILE_EMPTY
		dir_p[i] = 0
		occ_p[i] = 0
	f["kind"] = kind_p
	f["dir"] = dir_p
	f["occupant"] = occ_p
	meta_dict.erase(anchor.y * w + anchor.x)
	_mark_dirty(floor)
	# 拆除楼梯间 / 双跑楼梯间时恢复上一层对应 footprint 的楼板
	if (k == Protocol.TILE_STAIRS or k == Protocol.TILE_STAIRS_DOUBLE) and _valid_floor(floor + 1):
		_set_openings(floor + 1, cells, 0)
		_mark_dirty(floor + 1)
	for c in cells:
		_emit(Protocol.EVT_TILE_REMOVED, {"floor": floor, "cell": c, "kind": k})
	return ""

func _rotate_checked(floor: int, cell: Vector2i) -> String:
	_ensure_init()
	if not _valid_floor(floor):
		return "invalid_floor"
	if not in_bounds(floor, cell):
		return "out_of_bounds"
	var k := get_kind(floor, cell)
	if k == Protocol.TILE_EMPTY:
		return "empty"
	if not _is_rotatable(k):
		return "not_rotatable"
	var f: Dictionary = floors[floor]
	var w := int(f["w"])
	var dir_p: PackedByteArray = f["dir"]
	if k == Protocol.TILE_VERTICAL_BELT:
		var cur := int(dir_p[cell.y * w + cell.x])
		var nd := Protocol.VERT_DOWN if cur == Protocol.VERT_UP else Protocol.VERT_UP
		var adj := floor + (1 if nd == Protocol.VERT_UP else -1)
		if not _valid_floor(adj) or not in_bounds(adj, cell):
			return "no_adjacent_floor"
		var vc := _vertical_belt_conflict(floor, cell, nd)
		if vc != "":
			return vc
		dir_p[cell.y * w + cell.x] = nd
		f["dir"] = dir_p
		_mark_dirty(floor)
		var anchor := get_anchor(floor, cell)
		_emit(Protocol.EVT_TILE_PLACED, {
			"floor": floor,
			"cell": anchor,
			"kind": k,
			"dir": nd,
			"meta": _stored_meta(floor, anchor).duplicate(true),
		})
		return ""
	if k == Protocol.TILE_SHOP:
		# 多格店铺：整店绕锚点顺时针转 90°，重新校验新 footprint 与全部临街格
		var s_anchor := get_anchor(floor, cell)
		var s_dir := get_dir(floor, s_anchor)
		if s_dir < 0 or s_dir > 3:
			s_dir = Protocol.DIR_NORTH
		var s_nd := (s_dir + 1) % 4
		var s_sid := _shop_id_from_meta(_stored_meta(floor, s_anchor))
		var s_occ := get_occupant(floor, s_anchor)
		var s_old := _shop_cells_at(s_anchor, s_dir, s_sid)
		var s_new := _shop_cells_at(s_anchor, s_nd, s_sid)
		var s_why := _check_footprint_cells(floor, s_new, k, s_occ)
		if s_why != "":
			return s_why
		var s_kind_p: PackedByteArray = f["kind"]
		var s_occ_p: PackedInt32Array = f["occupant"]
		# 新朝向的临街格必须是步行街地板；如果该格正好属于旧 footprint（旋转后会被腾空），
		# 旋转完成后把它自动补成步行街地板，这样大店铺原地旋转 90° 也能保持临街可达。
		var frontage_to_walkway: Array[Vector2i] = []
		for fc in _shop_frontage_at(s_anchor, s_nd, s_sid):
			if not in_bounds(floor, fc):
				return "needs_walkway"
			var fk := get_kind(floor, fc)
			if fk == Protocol.TILE_NPC_FLOOR:
				continue
			if fk == Protocol.TILE_SHOP and get_occupant(floor, fc) == s_occ:
				frontage_to_walkway.append(fc)
				continue
			return "needs_walkway"
		for oc in s_old:
			if in_bounds(floor, oc):
				var oi: int = oc.y * w + oc.x
				if s_kind_p[oi] == Protocol.TILE_SHOP and s_occ_p[oi] == s_occ:
					s_kind_p[oi] = Protocol.TILE_EMPTY
					dir_p[oi] = 0
					s_occ_p[oi] = 0
		for nc in s_new:
			var ni: int = nc.y * w + nc.x
			s_kind_p[ni] = Protocol.TILE_SHOP
			dir_p[ni] = s_nd
			s_occ_p[ni] = s_occ
		for fc2 in frontage_to_walkway:
			if in_bounds(floor, fc2):
				var fi2: int = fc2.y * w + fc2.x
				if s_kind_p[fi2] == Protocol.TILE_EMPTY:
					s_kind_p[fi2] = Protocol.TILE_NPC_FLOOR
					dir_p[fi2] = Protocol.DIR_NONE
					s_occ_p[fi2] = 0
		f["kind"] = s_kind_p
		f["dir"] = dir_p
		f["occupant"] = s_occ_p
		_mark_dirty(floor)
		_emit(Protocol.EVT_TILE_PLACED, {
			"floor": floor,
			"cell": s_anchor,
			"kind": k,
			"dir": s_nd,
			"meta": _stored_meta(floor, s_anchor).duplicate(true),
		})
		return ""
	if k == Protocol.TILE_ELEVATOR:
		# 电梯竖井旋转：2×3 ↔ 3×2，绕锚点切换，并同步所有楼层的 footprint
		var e_anchor := get_anchor(floor, cell)
		var e_cur := get_dir(floor, e_anchor)
		if e_cur < 0 or e_cur > 3:
			e_cur = Protocol.DIR_NORTH
		var e_nd := (e_cur + 1) % 4
		var e_occ := get_occupant(floor, e_anchor)
		var e_old := _stairs_cells_at(e_anchor, e_cur)
		var e_new := _stairs_cells_at(e_anchor, e_nd)
		for efi in floors.size():
			var ewhy := _check_footprint_cells(efi, e_new, k, e_occ)
			if ewhy != "":
				return ewhy
		for efi2 in floors.size():
			var ef2: Dictionary = floors[efi2]
			var ew2 := int(ef2["w"])
			var ek2: PackedByteArray = ef2["kind"]
			var ed2: PackedByteArray = ef2["dir"]
			var eo2: PackedInt32Array = ef2["occupant"]
			for oc in e_old:
				if in_bounds(efi2, oc):
					var oi2: int = oc.y * ew2 + oc.x
					if ek2[oi2] == k and eo2[oi2] == e_occ:
						ek2[oi2] = Protocol.TILE_EMPTY
						ed2[oi2] = 0
						eo2[oi2] = 0
			for nc in e_new:
				var ni2: int = nc.y * ew2 + nc.x
				ek2[ni2] = k
				ed2[ni2] = e_nd
				eo2[ni2] = e_occ
			ef2["kind"] = ek2
			ef2["dir"] = ed2
			ef2["occupant"] = eo2
			if efi2 >= 1:
				# 电梯井旋转后同步 2F 及以上的楼板洞口
				_set_openings(efi2, e_old, 0)
				_set_openings(efi2, e_new, 1)
			_mark_dirty(efi2)
		_emit(Protocol.EVT_TILE_PLACED, {
			"floor": floor,
			"cell": e_anchor,
			"kind": k,
			"dir": e_nd,
			"meta": _stored_meta(floor, e_anchor).duplicate(true),
		})
		return ""
	if k == Protocol.TILE_STAIRS or k == Protocol.TILE_STAIRS_DOUBLE:
		# 楼梯间 / 双跑楼梯间旋转：绕锚点（左上角）顺时针切 90° 并更新上一层 openings
		var t_anchor := get_anchor(floor, cell)
		var t_cur := get_dir(floor, t_anchor)
		if t_cur < 0 or t_cur > 3:
			t_cur = Protocol.DIR_NORTH
		var t_nd := (t_cur + 1) % 4
		var t_occ := get_occupant(floor, t_anchor)
		var t_old := _stairs_cells_for_kind(k, t_anchor, t_cur)
		var t_new := _stairs_cells_for_kind(k, t_anchor, t_nd)
		var t_why := _check_footprint_cells(floor, t_new, k, t_occ)
		if t_why != "":
			return t_why
		var t_has_adj := false
		for df in [-1, 1]:
			var taf: int = floor + int(df)
			if _valid_floor(taf) and _cells_all_buildable(taf, t_new):
				t_has_adj = true
				break
		if not t_has_adj:
			return "no_adjacent_floor"
		if _valid_floor(floor + 1):
			if not _cells_all_in_bounds(floor + 1, t_new):
				return "out_of_bounds"
			if not _cells_all_buildable(floor + 1, t_new):
				return "not_buildable"
			for uc in t_new:
				var uk := get_kind(floor + 1, uc)
				if uk != Protocol.TILE_EMPTY and uk != Protocol.TILE_STAIRS and uk != Protocol.TILE_STAIRS_DOUBLE:
					return "occupied_above"
		var t_kind_p: PackedByteArray = f["kind"]
		var t_occ_p: PackedInt32Array = f["occupant"]
		for oc in t_old:
			if in_bounds(floor, oc):
				var oi: int = oc.y * w + oc.x
				if t_kind_p[oi] == k and t_occ_p[oi] == t_occ:
					t_kind_p[oi] = Protocol.TILE_EMPTY
					dir_p[oi] = 0
					t_occ_p[oi] = 0
		for nc in t_new:
			var ni: int = nc.y * w + nc.x
			t_kind_p[ni] = k
			dir_p[ni] = t_nd
			t_occ_p[ni] = t_occ
		f["kind"] = t_kind_p
		f["dir"] = dir_p
		f["occupant"] = t_occ_p
		_mark_dirty(floor)
		if _valid_floor(floor + 1):
			_set_openings(floor + 1, t_old, 0)
			_set_openings(floor + 1, t_new, 1)
			_mark_dirty(floor + 1)
		_emit(Protocol.EVT_TILE_PLACED, {
			"floor": floor,
			"cell": t_anchor,
			"kind": k,
			"dir": t_nd,
			"meta": _stored_meta(floor, t_anchor).duplicate(true),
		})
		return ""
	if _is_wall_or_door(k):
		# 墙体 / 门旋转：绕锚点切换 N→E→S→W（横墙 ↔ 竖墙），重新校验新 footprint
		var w_anchor := get_anchor(floor, cell)
		var w_cur := get_dir(floor, w_anchor)
		if w_cur < 0 or w_cur > 3:
			w_cur = Protocol.DIR_NORTH
		var w_nd := (w_cur + 1) % 4
		var w_occ := get_occupant(floor, w_anchor)
		var w_len := _wall_length(k)
		var w_old := _wall_cells_at(w_anchor, w_cur, w_len)
		var w_new := _wall_cells_at(w_anchor, w_nd, w_len)
		var w_why := _check_footprint_cells(floor, w_new, k, w_occ)
		if w_why != "":
			return w_why
		var w_kind_p: PackedByteArray = f["kind"]
		var w_occ_p: PackedInt32Array = f["occupant"]
		for oc in w_old:
			if in_bounds(floor, oc):
				var oi2: int = oc.y * w + oc.x
				if w_kind_p[oi2] == k and w_occ_p[oi2] == w_occ:
					w_kind_p[oi2] = Protocol.TILE_EMPTY
					dir_p[oi2] = 0
					w_occ_p[oi2] = 0
		for nc in w_new:
			var ni2: int = nc.y * w + nc.x
			w_kind_p[ni2] = k
			dir_p[ni2] = w_nd
			w_occ_p[ni2] = w_occ
		f["kind"] = w_kind_p
		f["dir"] = dir_p
		f["occupant"] = w_occ_p
		_mark_dirty(floor)
		_emit(Protocol.EVT_TILE_PLACED, {
			"floor": floor,
			"cell": w_anchor,
			"kind": k,
			"dir": w_nd,
			"meta": _stored_meta(floor, w_anchor).duplicate(true),
		})
		return ""
	if k == Protocol.TILE_MACHINE:
		# 多格机器旋转：绕锚点顺时针转 90°，重新校验新 footprint（旧 footprint 内自己的格可复用）；单格机器走下方通用旋转
		var m_anchor := get_anchor(floor, cell)
		var m_cur := get_dir(floor, m_anchor)
		if m_cur < 0 or m_cur > 3:
			m_cur = Protocol.DIR_NORTH
		var m_mid := _machine_id_from_meta(_stored_meta(floor, m_anchor))
		if _machine_footprint(m_mid).size() > 1:
			var m_nd := (m_cur + 1) % 4
			var m_occ := get_occupant(floor, m_anchor)
			var m_old := _machine_cells_at(m_anchor, m_cur, m_mid)
			var m_new := _machine_cells_at(m_anchor, m_nd, m_mid)
			var m_why := _check_footprint_cells(floor, m_new, k, m_occ)
			if m_why != "":
				return m_why
			var mk_p: PackedByteArray = f["kind"]
			var mo_p: PackedInt32Array = f["occupant"]
			for oc in m_old:
				if in_bounds(floor, oc):
					var oi: int = oc.y * w + oc.x
					if mk_p[oi] == k and mo_p[oi] == m_occ:
						mk_p[oi] = Protocol.TILE_EMPTY
						dir_p[oi] = 0
						mo_p[oi] = 0
			for nc in m_new:
				var ni: int = nc.y * w + nc.x
				mk_p[ni] = k
				dir_p[ni] = m_nd
				mo_p[ni] = m_occ
			f["kind"] = mk_p
			f["dir"] = dir_p
			f["occupant"] = mo_p
			_mark_dirty(floor)
			_emit(Protocol.EVT_TILE_PLACED, {
				"floor": floor,
				"cell": m_anchor,
				"kind": k,
				"dir": m_nd,
				"meta": _stored_meta(floor, m_anchor).duplicate(true),
			})
			return ""
	var cur2d := get_dir(floor, cell)
	if cur2d < 0:
		cur2d = Protocol.DIR_NORTH
	var nd2d := (cur2d + 1) % 4
	if k == Protocol.TILE_BRIDGE_BELT:
		var b_anchor := get_anchor(floor, cell)
		var b_cur := get_dir(floor, b_anchor)
		if b_cur < Protocol.DIR_NORTH or b_cur > Protocol.DIR_WEST:
			b_cur = Protocol.DIR_NORTH
		var b_span_n := _bridge_span_from_meta(_stored_meta(floor, b_anchor))
		if b_span_n < 1:
			b_span_n = 1
		var b_nd := (b_cur + 1) % 4
		var b_dv: Vector2i = Protocol.DIR_VECTORS[b_nd]
		var b_landing: Vector2i = b_anchor + b_dv * (b_span_n + 1)
		if not in_bounds(floor, b_landing):
			return "out_of_bounds"
		if not is_buildable(floor, b_landing):
			return "not_buildable"
		if get_kind(floor, b_landing) != Protocol.TILE_EMPTY:
			return "occupied"
		if is_vertical_belt_only_cell(floor, b_landing) or is_under_bridge(floor, b_landing):
			return "blocked"
		for i in range(1, b_span_n + 1):
			var b_sc: Vector2i = b_anchor + b_dv * i
			if not in_bounds(floor, b_sc):
				return "out_of_bounds"
			if not is_buildable(floor, b_sc):
				return "not_buildable"
			if is_under_bridge(floor, b_sc):
				return "blocked"
			var b_sk := get_kind(floor, b_sc)
			if b_sk != Protocol.TILE_EMPTY and b_sk != Protocol.TILE_BELT \
					and b_sk != Protocol.TILE_SPLITTER and b_sk != Protocol.TILE_MERGER:
				return "blocked"
			if b_sk == Protocol.TILE_EMPTY and is_vertical_belt_only_cell(floor, b_sc):
				return "blocked"
		var b_old_landing: Vector2i = b_anchor + Protocol.DIR_VECTORS[b_cur] * (b_span_n + 1)
		var b_kind_p: PackedByteArray = f["kind"]
		var b_occ_p: PackedInt32Array = f["occupant"]
		var b_occ := int(b_occ_p[b_anchor.y * w + b_anchor.x])
		for c in [b_anchor, b_old_landing]:
			if in_bounds(floor, c):
				var ci: int = c.y * w + c.x
				if b_kind_p[ci] == Protocol.TILE_BRIDGE_BELT and b_occ_p[ci] == b_occ:
					b_kind_p[ci] = Protocol.TILE_EMPTY
					dir_p[ci] = 0
					b_occ_p[ci] = 0
		for c in [b_anchor, b_landing]:
			var ni: int = c.y * w + c.x
			b_kind_p[ni] = Protocol.TILE_BRIDGE_BELT
			dir_p[ni] = b_nd
			b_occ_p[ni] = b_occ
		f["kind"] = b_kind_p
		f["dir"] = dir_p
		f["occupant"] = b_occ_p
		_mark_dirty(floor)
		_emit(Protocol.EVT_TILE_PLACED, {
			"floor": floor,
			"cell": b_anchor,
			"kind": k,
			"dir": b_nd,
			"meta": _stored_meta(floor, b_anchor).duplicate(true),
		})
		return ""
	if k == Protocol.TILE_SHELF:
		var anchor := get_anchor(floor, cell)
		var new_second: Vector2i = anchor + Protocol.DIR_VECTORS[nd2d]
		if not in_bounds(floor, new_second):
			return "out_of_bounds"
		if get_kind(floor, new_second) != Protocol.TILE_EMPTY:
			return "occupied"
		if is_vertical_belt_only_cell(floor, new_second):
			return "vertical_belt_only"
		var old_second: Vector2i = anchor + Protocol.DIR_VECTORS[cur2d]
		var kind_p: PackedByteArray = f["kind"]
		var occ_p: PackedInt32Array = f["occupant"]
		var occ := int(occ_p[anchor.y * w + anchor.x])
		# 清除旧两格
		var ai := anchor.y * w + anchor.x
		kind_p[ai] = Protocol.TILE_EMPTY
		dir_p[ai] = 0
		occ_p[ai] = 0
		if in_bounds(floor, old_second):
			var oi := old_second.y * w + old_second.x
			if kind_p[oi] == Protocol.TILE_SHELF and occ_p[oi] == occ:
				kind_p[oi] = Protocol.TILE_EMPTY
				dir_p[oi] = 0
				occ_p[oi] = 0
		# 写入新两格
		kind_p[ai] = Protocol.TILE_SHELF
		dir_p[ai] = nd2d
		occ_p[ai] = occ
		var ni := new_second.y * w + new_second.x
		kind_p[ni] = Protocol.TILE_SHELF
		dir_p[ni] = nd2d
		occ_p[ni] = occ
		f["kind"] = kind_p
		f["dir"] = dir_p
		f["occupant"] = occ_p
		_mark_dirty(floor)
		_emit(Protocol.EVT_TILE_PLACED, {
			"floor": floor,
			"cell": anchor,
			"kind": k,
			"dir": nd2d,
			"meta": _stored_meta(floor, anchor).duplicate(true),
		})
		return ""
	dir_p[cell.y * w + cell.x] = nd2d
	f["dir"] = dir_p
	_mark_dirty(floor)
	_emit(Protocol.EVT_TILE_PLACED, {
		"floor": floor,
		"cell": cell,
		"kind": k,
		"dir": nd2d,
		"meta": _stored_meta(floor, cell).duplicate(true),
	})
	return ""

func _add_floor_checked() -> String:
	_ensure_init()
	var cost := get_add_floor_cost()
	if not _spend(cost):
		return "no_cash"
	var base: Dictionary = floors[0]
	var nf := _make_floor(int(base["w"]), int(base["h"]))
	var base_mask: PackedByteArray = base["buildable"]
	nf["buildable"] = base_mask.duplicate()
	floors.append(nf)
	var idx := floors.size() - 1
	_mark_dirty(idx)
	_emit(Protocol.EVT_FLOOR_ADDED, {"floor": idx})
	return ""

func _expand_floor_checked(floor: int) -> String:
	_ensure_init()
	if not _valid_floor(floor):
		return "invalid_floor"
	var cost := get_expand_cost(floor)
	if not _spend(cost):
		return "no_cash"
	var old: Dictionary = floors[floor]
	var ow := int(old["w"])
	var oh := int(old["h"])
	var nw := ow + EXPAND_BORDER * 2
	var nh := oh + EXPAND_BORDER * 2
	var nf := _make_floor(nw, nh)
	var okind: PackedByteArray = old["kind"]
	var odir: PackedByteArray = old["dir"]
	var oocc: PackedInt32Array = old["occupant"]
	var nkind: PackedByteArray = nf["kind"]
	var ndir: PackedByteArray = nf["dir"]
	var nocc: PackedInt32Array = nf["occupant"]
	for y in oh:
		for x in ow:
			var oi := y * ow + x
			var ni := (y + EXPAND_BORDER) * nw + (x + EXPAND_BORDER)
			nkind[ni] = okind[oi]
			ndir[ni] = odir[oi]
			nocc[ni] = oocc[oi]
	var nmeta: Dictionary = nf["meta"]
	var ometa: Dictionary = old["meta"]
	for key in ometa.keys():
		var oi2 := int(key)
		@warning_ignore("integer_division")
		var ox := oi2 % ow
		@warning_ignore("integer_division")
		var oy := oi2 / ow
		nmeta[(oy + EXPAND_BORDER) * nw + (ox + EXPAND_BORDER)] = ometa[key]
	nf["kind"] = nkind
	nf["dir"] = ndir
	nf["occupant"] = nocc
	nf["meta"] = nmeta
	# 可建掩码：整层可建的楼层扩出的新边仍整层可建；已限定可建区域的楼层新边（未规划单元）不可建
	var old_mask: PackedByteArray = old["buildable"]
	var old_all := true
	for v in old_mask:
		if v == 0:
			old_all = false
			break
	var nmask := PackedByteArray()
	nmask.resize(nw * nh)
	nmask.fill(1 if old_all else 0)
	if not old_all:
		for y in oh:
			for x in ow:
				nmask[(y + EXPAND_BORDER) * nw + (x + EXPAND_BORDER)] = old_mask[y * ow + x]
	nf["buildable"] = nmask
	# 楼梯间开口掩码随楼层内容一起平移，新边为 0
	var old_open: PackedByteArray = old.get("openings", PackedByteArray())
	var nopen := PackedByteArray()
	nopen.resize(nw * nh)
	if old_open.size() == ow * oh:
		for y in oh:
			for x in ow:
				nopen[(y + EXPAND_BORDER) * nw + (x + EXPAND_BORDER)] = old_open[y * ow + x]
	nf["openings"] = nopen
	nf["expansions"] = int(old.get("expansions", 0)) + 1
	floors[floor] = nf
	_mark_dirty(floor)
	_emit(Protocol.EVT_FLOOR_EXPANDED, {"floor": floor, "w": nw, "h": nh})
	return ""

# ---------------------------------------------------------------------------
# 内部工具
# ---------------------------------------------------------------------------

func _ensure_init() -> void:
	if floors.is_empty():
		var bal := _balance()
		var w := int(bal.get("starting_floor_w", DEFAULT_FLOOR_W))
		var h := int(bal.get("starting_floor_h", DEFAULT_FLOOR_H))
		if w <= 0:
			w = DEFAULT_FLOOR_W
		if h <= 0:
			h = DEFAULT_FLOOR_H
		floors.append(_make_floor(w, h))

func _make_floor(w: int, h: int) -> Dictionary:
	var n := w * h
	var k := PackedByteArray()
	k.resize(n)
	var d := PackedByteArray()
	d.resize(n)
	var o := PackedInt32Array()
	o.resize(n)
	var b := PackedByteArray()
	b.resize(n)
	b.fill(1)
	var op := PackedByteArray()
	op.resize(n)
	return {
		"w": w,
		"h": h,
		"kind": k,
		"dir": d,
		"occupant": o,
		"meta": {},
		"expansions": 0,
		"buildable": b,
		"openings": op,
	}

## 解析可建掩码：null / 空数组 = 整层可建；PackedByteArray / Array（int/bool/float 0|1）长度必须为 n。
## 合法返回 PackedByteArray，非法返回 null。
func _parse_mask(mask, n: int):
	var all_one := PackedByteArray()
	all_one.resize(n)
	all_one.fill(1)
	if mask == null:
		return all_one
	if mask is PackedByteArray:
		var pb: PackedByteArray = mask
		if pb.is_empty():
			return all_one
		if pb.size() != n:
			return null
		return pb.duplicate()
	if mask is Array or mask is PackedInt32Array or mask is PackedInt64Array:
		if mask.size() == 0:
			return all_one
		if mask.size() != n:
			return null
		var out := PackedByteArray()
		out.resize(n)
		for i in n:
			var e = mask[i]
			if e is bool:
				out[i] = 1 if e else 0
			elif e is int or e is float:
				var iv := int(e)
				if iv != 0 and iv != 1:
					return null
				out[i] = iv
			else:
				return null
		return out
	return null

func _valid_floor(floor: int) -> bool:
	return floor >= 0 and floor < floors.size()

func _index(floor: int, cell: Vector2i) -> int:
	var f: Dictionary = floors[floor]
	return cell.y * int(f["w"]) + cell.x

func _stored_meta(floor: int, anchor: Vector2i) -> Dictionary:
	if not in_bounds(floor, anchor):
		return {}
	var f: Dictionary = floors[floor]
	var meta_dict: Dictionary = f["meta"]
	var idx := anchor.y * int(f["w"]) + anchor.x
	var m = meta_dict.get(idx, null)
	if m is Dictionary:
		return m
	return {}

func _mark_dirty(floor: int) -> void:
	_dirty_floors[floor] = true
	_layout_version += 1

func _balance() -> Dictionary:
	var data = _data()
	if data == null:
		return {}
	var b = data.get_balance()
	return b if b is Dictionary else {}

func _data():
	if _world == null:
		return null
	var d = _world.data
	return d

func _tile_cost(kind: int, meta: Dictionary) -> int:
	var data = _data()
	if data == null:
		return 0
	match kind:
		Protocol.TILE_MACHINE:
			var mid := _machine_id_from_meta(meta)
			if mid == "" or mid == "shelf":
				return 0
			var m: Dictionary = data.get_machine(mid)
			return int(m.get("cost", 0))
		Protocol.TILE_SHELF:
			return int(data.get_machine("shelf").get("cost", 0))
		Protocol.TILE_SOURCE:
			return int(data.get_machine("source").get("cost", 0))
		Protocol.TILE_SPLITTER:
			return int(data.get_machine("splitter").get("cost", 0))
		Protocol.TILE_MERGER:
			return int(data.get_machine("merger").get("cost", 0))
		Protocol.TILE_BRIDGE_BELT:
			return int(data.get_machine("bridge_belt").get("cost", 0))
		Protocol.TILE_SHOP:
			var sid := _shop_id_from_meta(meta)
			if sid == "":
				return 0
			return int(data.get_machine(sid).get("cost", 0))
		Protocol.TILE_RECYCLE_SCRAP:
			return int(data.get_machine("scrap_recycler").get("cost", 0))
		Protocol.TILE_RECYCLE_CASH:
			return int(data.get_machine("cash_recycler").get("cost", 0))
		Protocol.TILE_WALKWAY, Protocol.TILE_ENTRANCE, Protocol.TILE_EXIT, \
				Protocol.TILE_ESCALATOR, Protocol.TILE_CHECKOUT, Protocol.TILE_AUTO_CHECKOUT, \
				Protocol.TILE_NPC_FLOOR, Protocol.TILE_STAIRS, Protocol.TILE_ELEVATOR, Protocol.TILE_STAIRS_DOUBLE, \
				Protocol.TILE_WALL, Protocol.TILE_WALL_2, Protocol.TILE_WALL_4, \
				Protocol.TILE_DOOR, Protocol.TILE_COLUMN:
			var rt_name := String(Protocol.TILE_KIND_NAMES.get(kind, ""))
			if rt_name == "":
				return 0
			return int(data.get_route_tile(rt_name).get("cost", 0))
	return 0

func _spend(cost: int) -> bool:
	if cost <= 0:
		return true
	if _world == null:
		return true
	var econ = _world.get_system("S9_economy")
	if econ == null:
		return true
	if not econ.has_method("spend"):
		return true
	var result = econ.spend(cost)
	if result == null:
		return true
	return bool(result)

func _machine_id_from_meta(meta: Dictionary) -> String:
	if meta == null or meta.is_empty():
		return ""
	for key in ["machine", "machine_id", "machine_type", "id", "type"]:
		if meta.has(key) and meta[key] != null:
			var s := String(meta[key])
			if s != "":
				return s
	return ""

func _shop_id_from_meta(meta: Dictionary) -> String:
	if meta == null or meta.is_empty():
		return ""
	for key in ["shop", "shop_id", "machine", "machine_id", "id", "type"]:
		if meta.has(key) and meta[key] != null:
			var s := String(meta[key])
			if s != "":
				return s
	return ""

func _is_shop_id(id: String) -> bool:
	if id == "":
		return false
	var data = _data()
	if data == null:
		return true
	var m = data.get_machine(id)
	if not (m is Dictionary) or (m as Dictionary).is_empty():
		return false
	return String((m as Dictionary).get("category", "")) == "shop"

## 设置/清除某层若干格的楼梯间开口标记（1 = 楼板已去掉）。
func _set_openings(floor: int, cells: Array[Vector2i], value: int) -> void:
	if not _valid_floor(floor):
		return
	var f: Dictionary = floors[floor]
	var w := int(f["w"])
	var h := int(f["h"])
	var op: PackedByteArray = f.get("openings", PackedByteArray())
	if op.size() != w * h:
		op = PackedByteArray()
		op.resize(w * h)
	for c in cells:
		if c.x < 0 or c.y < 0 or c.x >= w or c.y >= h:
			continue
		op[c.y * w + c.x] = 1 if value != 0 else 0
	f["openings"] = op

## 店铺 footprint（局部坐标 [side, depth]，排序后 (0,0) 一定在首位；缺失/非法时退回单格）。
func _shop_footprint(shop_id: String) -> Array:
	var out: Array = []
	var data = _data()
	if data != null:
		var m = data.get_machine(shop_id)
		if m is Dictionary and not (m as Dictionary).is_empty():
			var raw = (m as Dictionary).get("footprint", null)
			if raw is Array:
				var seen: Dictionary = {}
				for e in raw:
					if not (e is Array) or (e as Array).size() < 2:
						continue
					var ex := int(e[0])
					var ey := int(e[1])
					if ex < 0 or ey < 0:
						continue
					var p := Vector2i(ex, ey)
					if seen.has(p):
						continue
					seen[p] = true
					out.append(p)
	if out.is_empty():
		return DEFAULT_SHOP_FOOTPRINT.duplicate()
	if not out.has(Vector2i(0, 0)):
		out.push_front(Vector2i(0, 0))
	out.sort_custom(_cell_xy_less)
	return out

func _cell_xy_less(a: Vector2i, b: Vector2i) -> bool:
	if a.y != b.y:
		return a.y < b.y
	return a.x < b.x

## 局部 footprint（side 沿朝向右手方向、depth 沿朝向反方向）→ 世界格坐标。
func _footprint_world(anchor: Vector2i, dir: int, local_cells: Array) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	if dir < Protocol.DIR_NORTH or dir > Protocol.DIR_WEST:
		return out
	var fwd: Vector2i = Protocol.DIR_VECTORS[dir]
	var right: Vector2i = Protocol.DIR_VECTORS[(dir + 1) % 4]
	var back: Vector2i = -fwd
	for p in local_cells:
		var pv: Vector2i = p
		out.append(anchor + right * pv.x + back * pv.y)
	return out

func _shop_cells_at(anchor: Vector2i, dir: int, shop_id: String) -> Array[Vector2i]:
	return _footprint_world(anchor, dir, _shop_footprint(shop_id))

## 机器 footprint（局部坐标 [side, depth]，与店铺同一套映射；缺失/非法时返回单格 [Vector2i(0,0)]）。
func _machine_footprint(machine_id: String) -> Array:
	var out: Array = []
	var data = _data()
	if data != null:
		var m = data.get_machine(machine_id)
		if m is Dictionary and not (m as Dictionary).is_empty():
			var raw = (m as Dictionary).get("footprint", null)
			if raw is Array:
				var seen: Dictionary = {}
				for e in raw:
					if not (e is Array) or (e as Array).size() < 2:
						continue
					var ex := int(e[0])
					var ey := int(e[1])
					if ex < 0 or ey < 0:
						continue
					var p := Vector2i(ex, ey)
					if seen.has(p):
						continue
					seen[p] = true
					out.append(p)
	if out.is_empty():
		return DEFAULT_SHOP_FOOTPRINT.duplicate()
	if not out.has(Vector2i(0, 0)):
		out.push_front(Vector2i(0, 0))
	out.sort_custom(_cell_xy_less)
	return out

func _machine_cells_at(anchor: Vector2i, dir: int, machine_id: String) -> Array[Vector2i]:
	var fp := _machine_footprint(machine_id)
	if fp.size() <= 1:
		var single: Array[Vector2i] = [anchor]
		return single
	return _footprint_world(anchor, dir, fp)

## 店铺所有临街格（footprint 中前方没有相邻 footprint 格的格，其正前方一格）。
func _shop_frontage_at(anchor: Vector2i, dir: int, shop_id: String) -> Array[Vector2i]:
	var fp := _shop_footprint(shop_id)
	var member: Dictionary = {}
	for p in fp:
		member[p] = true
	var front_local: Array = []
	var seen: Dictionary = {}
	for p in fp:
		var pv: Vector2i = p
		var q := Vector2i(pv.x, pv.y - 1)
		if member.has(q) or seen.has(q):
			continue
		seen[q] = true
		front_local.append(q)
	return _footprint_world(anchor, dir, front_local)

## 墙体类格子（墙 1/2/4 格 + 门）——占用 footprint 的线性多格对象；承重柱不在此列（1×1 无方向）。
func _is_wall_or_door(kind: int) -> bool:
	return kind == Protocol.TILE_WALL or kind == Protocol.TILE_WALL_2 or kind == Protocol.TILE_WALL_4 or kind == Protocol.TILE_DOOR

## 墙体 / 门的格数长度（1 / 2 / 4 / 门 1）。
func _wall_length(kind: int) -> int:
	match kind:
		Protocol.TILE_WALL_2:
			return 2
		Protocol.TILE_WALL_4:
			return 4
	return 1

## 墙体 / 门占用格：dir N/S 为沿 +X 的横墙（长 L×1），dir E/W 为沿 +Z 的竖墙（1×L）；锚点为左上角格。
func _wall_cells_at(anchor: Vector2i, dir: int, length: int) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var n: int = maxi(1, length)
	if dir == Protocol.DIR_EAST or dir == Protocol.DIR_WEST:
		for i in n:
			out.append(anchor + Vector2i(0, i))
	else:
		for i in n:
			out.append(anchor + Vector2i(i, 0))
	return out

func _stairs_cells_at(anchor: Vector2i, dir: int = 0) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var offs: Array[Vector2i] = STAIRS_FOOTPRINT_3X2 if (dir >= 0 and dir % 2 == 1) else STAIRS_FOOTPRINT
	for off in offs:
		out.append(anchor + off)
	return out

## 双跑楼梯间占用格：dir 偶数 = 4 宽 × 3 深；dir 奇数 = 3 宽 × 4 深；锚点为左上角格。
func _stairs_double_cells_at(anchor: Vector2i, dir: int = 0) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var offs: Array[Vector2i] = STAIRS_DOUBLE_FOOTPRINT_3X4 if (dir >= 0 and dir % 2 == 1) else STAIRS_DOUBLE_FOOTPRINT_4X3
	for off in offs:
		out.append(anchor + off)
	return out

## 按楼梯种类取 footprint：普通楼梯间 2×3/3×2，双跑楼梯间 4×3/3×4。
func _stairs_cells_for_kind(kind: int, anchor: Vector2i, dir: int = 0) -> Array[Vector2i]:
	if kind == Protocol.TILE_STAIRS_DOUBLE:
		return _stairs_double_cells_at(anchor, dir)
	return _stairs_cells_at(anchor, dir)

## 多格放置的逐格校验：越界 / 不可建 / 已占用（ignore_occ 同 occupant 的旧格可忽略，用于旋转）/
## 垂直带对应格 / 跨带下方 / 楼梯间开口（楼梯类自身除外）。返回 "" 表示通过。
func _check_footprint_cells(floor: int, cells: Array[Vector2i], kind: int, ignore_occ: int = 0) -> String:
	for c in cells:
		if not in_bounds(floor, c):
			return "out_of_bounds"
		if not is_buildable(floor, c):
			return "not_buildable"
		var same_ignored := ignore_occ > 0 and get_occupant(floor, c) == ignore_occ and get_kind(floor, c) != Protocol.TILE_EMPTY
		if not same_ignored and get_kind(floor, c) != Protocol.TILE_EMPTY:
			return "occupied"
		if kind != Protocol.TILE_VERTICAL_BELT and is_vertical_belt_only_cell(floor, c):
			return "vertical_belt_only"
		if kind != Protocol.TILE_BELT and kind != Protocol.TILE_SPLITTER and kind != Protocol.TILE_MERGER and is_under_bridge(floor, c):
			return "blocked"
		# 电梯井旋转时，旧 footprint 的开口格属于自己（same_ignored），允许继续占用；其它情况开口格只允许续接楼梯。
		var own_elevator_opening: bool = kind == Protocol.TILE_ELEVATOR and same_ignored
		if kind != Protocol.TILE_STAIRS and kind != Protocol.TILE_STAIRS_DOUBLE and not own_elevator_opening and is_stairwell_opening(floor, c):
			return "stairwell_opening"
	return ""

func _cells_all_in_bounds(floor: int, cells: Array[Vector2i]) -> bool:
	if not _valid_floor(floor):
		return false
	for c in cells:
		if not in_bounds(floor, c):
			return false
	return true

func _cells_all_buildable(floor: int, cells: Array[Vector2i]) -> bool:
	if not _valid_floor(floor):
		return false
	for c in cells:
		if not in_bounds(floor, c) or not is_buildable(floor, c):
			return false
	return true

func _is_valid_tile_kind(kind: int) -> bool:
	return kind >= Protocol.TILE_BELT and kind <= Protocol.TILE_STAIRS_DOUBLE

func _needs_2d_dir(kind: int) -> bool:
	match kind:
		Protocol.TILE_BELT, Protocol.TILE_MACHINE, Protocol.TILE_SHELF, Protocol.TILE_SOURCE, \
				Protocol.TILE_SPLITTER, Protocol.TILE_MERGER, Protocol.TILE_RECYCLE_SCRAP, \
				Protocol.TILE_RECYCLE_CASH, Protocol.TILE_BRIDGE_BELT, Protocol.TILE_SHOP, \
				Protocol.TILE_WALL, Protocol.TILE_WALL_2, Protocol.TILE_WALL_4, Protocol.TILE_DOOR:
			return true
	return false

func _kind_has_dir(kind: int) -> bool:
	return _needs_2d_dir(kind) or kind == Protocol.TILE_VERTICAL_BELT or kind == Protocol.TILE_STAIRS or kind == Protocol.TILE_STAIRS_DOUBLE or kind == Protocol.TILE_ELEVATOR

func _is_rotatable(kind: int) -> bool:
	return _kind_has_dir(kind)

func _normalize_dir(kind: int, dir: int) -> int:
	if kind == Protocol.TILE_STAIRS or kind == Protocol.TILE_STAIRS_DOUBLE or kind == Protocol.TILE_ELEVATOR:
		if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST:
			return dir
		return Protocol.DIR_NORTH
	if _kind_has_dir(kind):
		return dir
	return Protocol.DIR_NONE

func _to_cell(v):
	if v is Vector2i:
		return v
	if v is Vector2:
		return Vector2i(int(round(v.x)), int(round(v.y)))
	if v is Array and (v as Array).size() >= 2:
		return Vector2i(int(v[0]), int(v[1]))
	if v is PackedInt32Array and (v as PackedInt32Array).size() >= 2:
		return Vector2i(int(v[0]), int(v[1]))
	if v is Dictionary and (v as Dictionary).has("x") and (v as Dictionary).has("y"):
		return Vector2i(int(v["x"]), int(v["y"]))
	return null

func _to_int_list(v):
	if v is Array:
		var out: Array = []
		out.resize((v as Array).size())
		for i in (v as Array).size():
			var e = v[i]
			if e is int or e is float or e is bool:
				out[i] = int(e)
			else:
				return null
		return out
	if v is PackedByteArray:
		var out2: Array = []
		out2.resize((v as PackedByteArray).size())
		for i in (v as PackedByteArray).size():
			out2[i] = int(v[i])
		return out2
	if v is PackedInt32Array:
		var out3: Array = []
		out3.resize((v as PackedInt32Array).size())
		for i in (v as PackedInt32Array).size():
			out3[i] = int(v[i])
		return out3
	if v is PackedInt64Array:
		var out4: Array = []
		out4.resize((v as PackedInt64Array).size())
		for i in (v as PackedInt64Array).size():
			out4[i] = int(v[i])
		return out4
	return null

func _emit(type: StringName, payload: Dictionary) -> void:
	if _world != null and _world.events != null:
		_world.events.emit(type, payload)

func _emit_rejected(type: StringName, reason: String) -> void:
	_emit(Protocol.EVT_COMMAND_REJECTED, {"type": type, "reason": reason})
