extends RefCounted
## 原型演示布局（不注册 class_name，调用方 preload 后调用 DemoBuilder.build(world)）。
##
## 通过命令通道（world.queue_command(Protocol.CMD_PLACE_TILE, ...)）在 1F（12×8）布置：
##   一条面包生产线：进货口(麦种) (0,7) → 传送带 (0,6) → 2×2 微型农田（锚点 (0,4) 朝北，占 (0,4)(1,4)(0,5)(1,5)）
##   → 传送带 (0,3)(1,3)(1,2)(1,1) → 磨粉机 (2,1) → 传送带 (3,1) → 和面机 (4,1) → 传送带 (5,1)
##   → 面包炉 (6,1) → 传送带 (7,1)(7,2) → 货架（锚点 (8,2)，占 (8,2)(9,2)）
##   一条顾客动线：入口 (4,3) → 通道 (5,3)..(9,3) → 收银台 (10,3) → 出口 (11,3)
## 另外设置 1 名收银员，并把昼夜时长调短以便原型快速观察到顾客。
##
## 所有权：仅本文件。不得改动 sim / core / data 的其他内容。

const Protocol = preload("res://src/core/protocol.gd")

const DEMO_FLOOR := 0
## 原型演示资金：正式开局为 150 币，不足以一次铺完演示布局；这里注入 3000 币便于跑通全链路（非正式平衡数值）。
const DEMO_CASH := 3000
## 原型演示节奏：白班 15s（150 tick）、夜班 30s（300 tick）；正式 600s + 600s 由 balance.json 控制。
const DEMO_DAY_TICKS := 150
const DEMO_NIGHT_TICKS := 300

## 构建演示世界。返回 {"placed": [...], "failed": [...], "rejected": [...]}。
## - placed:   [{"cell": Vector2i, "kind": int}, ...]
## - failed:   [{"cell": Vector2i, "kind": int, "reason": String}, ...]
## - rejected: 本阶段收到的全部 EVT_COMMAND_REJECTED 摘要 [{"type": String, "reason": String}, ...]
static func build(world) -> Dictionary:
	var placed: Array = []
	var failed: Array = []
	var rejected: Array = []
	if world == null:
		return {"placed": placed, "failed": failed, "rejected": rejected}

	# 原型演示资金（仅演示用，注释说明）。
	var economy = _safe_get_system(world, "S9_economy")
	if economy != null and economy.has_method("add_cash"):
		economy.add_cash(DEMO_CASH)

	var grid = _safe_get_system(world, "S1_grid")
	var layout: Array = _layout()

	# 1) 通过命令通道放置全部格子（floor 0）。
	for e in layout:
		world.queue_command(Protocol.CMD_PLACE_TILE, {
			"floor": DEMO_FLOOR,
			"cell": e["cell"],
			"kind": e["kind"],
			"dir": e["dir"],
			"meta": e["meta"],
		})
	# 2) 店员配置：1 名收银员（由 S6 Workforce 处理）。
	world.queue_command(Protocol.CMD_SET_STAFFING, {"cashiers": 1})

	# 3) 调一次 step 让上述命令统一生效。
	world.step()

	# 4) 取出并消费本阶段事件：收集拒绝原因（其它事件如 tile_placed 由各系统在 step 内自行监听）。
	var place_rejects: Array = []
	var rejects_by_type: Dictionary = {}
	var events = world.drain_events() if world.has_method("drain_events") else []
	if events is Array:
		for ev in events:
			if not (ev is Dictionary):
				continue
			if ev.get("type", &"") != Protocol.EVT_COMMAND_REJECTED:
				continue
			var payload = ev.get("payload", {})
			var t := ""
			var reason := ""
			if payload is Dictionary:
				t = String(payload.get("type", ""))
				reason = String(payload.get("reason", ""))
			rejected.append({"type": t, "reason": reason})
			if not rejects_by_type.has(t):
				rejects_by_type[t] = []
			rejects_by_type[t].append(reason)
			if t == String(Protocol.CMD_PLACE_TILE):
				place_rejects.append(reason)

	# 5) 逐条核对网格实际状态：成功的记入 placed，失败的尽量附上拒绝原因（不回滚已放置的格）。
	#    每条失败放置恰好产生一条 place_tile 拒绝事件，且事件顺序与命令顺序一致，因此可以按失败序号对应。
	var reject_idx := 0
	for e in layout:
		var cell: Vector2i = e["cell"]
		var kind: int = e["kind"]
		var dir: int = e["dir"]
		if _is_placed(grid, DEMO_FLOOR, cell, kind, dir):
			placed.append({"cell": cell, "kind": kind})
		else:
			var reason := "not_placed"
			if reject_idx < place_rejects.size():
				reason = String(place_rejects[reject_idx])
			reject_idx += 1
			failed.append({"cell": cell, "kind": kind, "reason": reason})

	# 6) 原型昼夜节奏（仅演示：缩短昼夜以快速看到顾客；真实数值由 balance.json 控制）。
	var daycycle = _safe_get_system(world, "S10_day_cycle")
	if daycycle != null and daycycle.has_method("configure"):
		daycycle.configure(DEMO_DAY_TICKS, DEMO_NIGHT_TICKS)

	return {"placed": placed, "failed": failed, "rejected": rejected}

## 演示布局定义（顺序即命令顺序）：
## 农田朝北锚点 (0,4)：footprint (0,4)(1,4)(0,5)(1,5)；背面入口 (0,5)(1,5) 由 (0,6) 传送带送入麦种；
## 正面出口送到 (0,3)(1,3)，再沿 (1,3)(1,2)(1,1) 向北、向东送入磨粉机。
static func _layout() -> Array:
	return [
		# ---- 生产线（种子 → 农田 → 磨粉 → 和面 → 面包炉 → 货架）----
		{"cell": Vector2i(0, 7), "kind": Protocol.TILE_SOURCE, "dir": Protocol.DIR_NORTH, "meta": {}},
		{"cell": Vector2i(0, 6), "kind": Protocol.TILE_BELT, "dir": Protocol.DIR_NORTH, "meta": {}},
		{"cell": Vector2i(0, 4), "kind": Protocol.TILE_MACHINE, "dir": Protocol.DIR_NORTH, "meta": {"machine": "farm"}},
		{"cell": Vector2i(0, 3), "kind": Protocol.TILE_BELT, "dir": Protocol.DIR_EAST, "meta": {}},
		{"cell": Vector2i(1, 3), "kind": Protocol.TILE_BELT, "dir": Protocol.DIR_NORTH, "meta": {}},
		{"cell": Vector2i(1, 2), "kind": Protocol.TILE_BELT, "dir": Protocol.DIR_NORTH, "meta": {}},
		{"cell": Vector2i(1, 1), "kind": Protocol.TILE_BELT, "dir": Protocol.DIR_EAST, "meta": {}},
		{"cell": Vector2i(2, 1), "kind": Protocol.TILE_MACHINE, "dir": Protocol.DIR_EAST, "meta": {"machine": "mill"}},
		{"cell": Vector2i(3, 1), "kind": Protocol.TILE_BELT, "dir": Protocol.DIR_EAST, "meta": {}},
		{"cell": Vector2i(4, 1), "kind": Protocol.TILE_MACHINE, "dir": Protocol.DIR_EAST, "meta": {"machine": "kneader"}},
		{"cell": Vector2i(5, 1), "kind": Protocol.TILE_BELT, "dir": Protocol.DIR_EAST, "meta": {}},
		{"cell": Vector2i(6, 1), "kind": Protocol.TILE_MACHINE, "dir": Protocol.DIR_EAST, "meta": {"machine": "bread_oven"}},
		{"cell": Vector2i(7, 1), "kind": Protocol.TILE_BELT, "dir": Protocol.DIR_SOUTH, "meta": {}},
		{"cell": Vector2i(7, 2), "kind": Protocol.TILE_BELT, "dir": Protocol.DIR_EAST, "meta": {}},
		{"cell": Vector2i(8, 2), "kind": Protocol.TILE_SHELF, "dir": Protocol.DIR_EAST, "meta": {}},
		# ---- 顾客动线 ----
		{"cell": Vector2i(4, 3), "kind": Protocol.TILE_ENTRANCE, "dir": Protocol.DIR_NONE, "meta": {}},
		{"cell": Vector2i(5, 3), "kind": Protocol.TILE_WALKWAY, "dir": Protocol.DIR_NONE, "meta": {}},
		{"cell": Vector2i(6, 3), "kind": Protocol.TILE_WALKWAY, "dir": Protocol.DIR_NONE, "meta": {}},
		{"cell": Vector2i(7, 3), "kind": Protocol.TILE_WALKWAY, "dir": Protocol.DIR_NONE, "meta": {}},
		{"cell": Vector2i(8, 3), "kind": Protocol.TILE_WALKWAY, "dir": Protocol.DIR_NONE, "meta": {}},
		{"cell": Vector2i(9, 3), "kind": Protocol.TILE_WALKWAY, "dir": Protocol.DIR_NONE, "meta": {}},
		{"cell": Vector2i(10, 3), "kind": Protocol.TILE_CHECKOUT, "dir": Protocol.DIR_NONE, "meta": {}},
		{"cell": Vector2i(11, 3), "kind": Protocol.TILE_EXIT, "dir": Protocol.DIR_NONE, "meta": {}},
	]

## 判定某条放置是否真的落在网格上（货架还需检查第二格）。
static func _is_placed(grid, floor: int, cell: Vector2i, kind: int, dir: int) -> bool:
	if grid == null or not grid.has_method("get_kind"):
		return false
	if int(grid.get_kind(floor, cell)) != kind:
		return false
	if kind == Protocol.TILE_SHELF:
		if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST:
			var second: Vector2i = cell + Protocol.DIR_VECTORS[dir]
			if int(grid.get_kind(floor, second)) != kind:
				return false
	return true

static func _safe_get_system(world, id: String):
	if world == null or not world.has_method("get_system"):
		return null
	return world.get_system(id)
