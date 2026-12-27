extends RefCounted
## 建筑属性模型构建器（纯数据、无 Node、不修改任何状态）。
##
## TileInspector.build(world, floor, cell) 根据 S1 网格与各模拟系统的只读查询接口，
## 为任意格子上的建筑产出属性栏模型（结构见 docs/superpowers/specs/2026-12-27-inspector-panel-design.md）：
##   {
##     "title": "微型农田",
##     "subtitle": "1F · (18,2) · 朝东",
##     "sections": [ {"title": "运行状态", "fields": [ {"type": "status", "label": "状态", "value": "运行中", "tone": "ok"}, ... ]} ],
##     "actions": [ {"id": "rotate", "label": "旋转"}, {"id": "demolish", "label": "拆除", "tone": "danger"} ],
##   }
## 空格 / 无效坐标返回 {}。新增建筑类型时只需在这里加一个 _fill_xxx 分支，面板无需改动。

const Protocol = preload("res://src/core/protocol.gd")

const DIR_SHORT := {
	Protocol.DIR_NORTH: "北",
	Protocol.DIR_EAST: "东",
	Protocol.DIR_SOUTH: "南",
	Protocol.DIR_WEST: "西",
}
const DIR_ARROW := {
	Protocol.DIR_NORTH: "↑",
	Protocol.DIR_EAST: "→",
	Protocol.DIR_SOUTH: "↓",
	Protocol.DIR_WEST: "←",
}
const MACHINE_STATE_TEXT := {
	"idle": "空闲",
	"running": "运行中",
	"blocked_output": "出料堵塞",
	"no_input": "缺少原料",
	"no_worker": "缺少工人",
}
const MACHINE_STATE_TONE := {
	"idle": "off",
	"running": "ok",
	"blocked_output": "warn",
	"no_input": "warn",
	"no_worker": "warn",
}
const RECYCLE_STATE_TEXT := {
	0: "空闲",
	1: "处理中",
	2: "出料中",
}
const RECYCLE_STATE_TONE := {
	0: "off",
	1: "ok",
	2: "warn",
}
const TITLES := {
	Protocol.TILE_BELT: "传送带",
	Protocol.TILE_VERTICAL_BELT: "垂直传送带",
	Protocol.TILE_SHELF: "货架",
	Protocol.TILE_SOURCE: "进货口",
	Protocol.TILE_SPLITTER: "分流器",
	Protocol.TILE_MERGER: "合流器",
	Protocol.TILE_RECYCLE_SCRAP: "废料回收机",
	Protocol.TILE_RECYCLE_CASH: "低价回收机",
	Protocol.TILE_WALKWAY: "步行街地板",
	Protocol.TILE_NPC_FLOOR: "步行街地板",
	Protocol.TILE_ENTRANCE: "入口",
	Protocol.TILE_EXIT: "出口",
	Protocol.TILE_ESCALATOR: "自动扶梯",
	Protocol.TILE_CHECKOUT: "收银台",
	Protocol.TILE_AUTO_CHECKOUT: "自动收银机",
	Protocol.TILE_BRIDGE_BELT: "跨带",
	Protocol.TILE_STAIRS: "楼梯间",
	Protocol.TILE_STAIRS_DOUBLE: "双跑楼梯间",
	Protocol.TILE_ELEVATOR: "电梯",
	Protocol.TILE_WALL: "墙体（1 格）",
	Protocol.TILE_WALL_2: "墙体（2 格）",
	Protocol.TILE_WALL_4: "墙体（4 格）",
	Protocol.TILE_DOOR: "门",
	Protocol.TILE_COLUMN: "承重柱",
}

# ============================================================================
# 入口
# ============================================================================

## 构建某格（任意占用格，自动归到锚点）的属性模型；空格 / 无效返回 {}。
static func build(world, floor: int, cell: Vector2i) -> Dictionary:
	if world == null:
		return {}
	var grid = world.get_system("S1_grid")
	if grid == null or not grid.has_method("get_kind"):
		return {}
	if not grid.in_bounds(floor, cell):
		return {}
	var kind: int = int(grid.get_kind(floor, cell))
	if kind == Protocol.TILE_EMPTY:
		return {}
	var anchor: Vector2i = grid.get_anchor(floor, cell)
	var cells: Array = grid.get_cells(floor, cell)
	if cells.is_empty():
		cells.append(anchor)
	var dir: int = int(grid.get_dir(floor, anchor))
	var model := {
		"title": _title_for(world, grid, kind, floor, anchor),
		"subtitle": _subtitle_for(floor, anchor, kind, dir),
		"sections": [],
		"actions": _actions_for(kind),
	}
	match kind:
		Protocol.TILE_MACHINE, Protocol.TILE_SOURCE:
			_fill_machine(world, grid, model, floor, anchor, kind)
		Protocol.TILE_SHOP:
			_fill_shop(world, model, floor, anchor)
		Protocol.TILE_SHELF:
			_fill_shelf(world, model, floor, anchor)
		Protocol.TILE_BELT, Protocol.TILE_SPLITTER, Protocol.TILE_MERGER:
			_fill_belt(world, model, floor, anchor)
		Protocol.TILE_BRIDGE_BELT:
			_fill_bridge(world, grid, model, floor, anchor)
		Protocol.TILE_VERTICAL_BELT:
			_fill_vertical(world, model, floor, anchor)
		Protocol.TILE_STAIRS, Protocol.TILE_STAIRS_DOUBLE, Protocol.TILE_ELEVATOR:
			_fill_vertical_transit(world, grid, model, floor, kind, dir, cells)
		Protocol.TILE_RECYCLE_SCRAP, Protocol.TILE_RECYCLE_CASH:
			_fill_recycle(world, model, floor, anchor, kind)
		Protocol.TILE_CHECKOUT, Protocol.TILE_AUTO_CHECKOUT:
			_fill_checkout(world, model, floor, anchor)
		_:
			_fill_generic(model, kind, dir, cells)
	return model

# ============================================================================
# 各建筑类型填充
# ============================================================================

static func _fill_machine(world, grid, model: Dictionary, floor: int, anchor: Vector2i, kind: int) -> void:
	var prod = world.get_system("S4_production")
	var st: Dictionary = {}
	if prod != null and prod.has_method("get_machine_state"):
		var s = prod.get_machine_state(floor, anchor)
		if s is Dictionary:
			st = s
	var data = _data(world)
	var mid := "source" if kind == Protocol.TILE_SOURCE else ""
	if mid == "" and grid.has_method("get_machine_id"):
		mid = String(grid.get_machine_id(floor, anchor))
	var def: Dictionary = {}
	if data != null and data.has_method("get_machine") and mid != "":
		var d = data.get_machine(mid)
		if d is Dictionary:
			def = d
	var tick_rate := _tick_rate(world)
	# ---- 运行状态 ----
	var run_fields: Array = []
	var state := String(st.get("state", ""))
	var state_text := String(MACHINE_STATE_TEXT.get(state, state if state != "" else "未知"))
	run_fields.append(_f_status("状态", state_text, String(MACHINE_STATE_TONE.get(state, "off"))))
	var req := int(st.get("required", 0))
	var prog := int(st.get("progress", 0))
	if req > 0:
		run_fields.append(_f_progress("进度", float(prog) / float(req), "%.1fs / %.1fs" % [float(prog) / (tick_rate * 1000.0), float(req) / (tick_rate * 1000.0)]))
	var workers := int(st.get("workers", def.get("workers", 0)))
	if workers > 0:
		run_fields.append(_f_text("工人", "%d 名" % workers))
	run_fields.append(_f_text("累计产出", "%d 件" % int(st.get("produced_total", 0))))
	if prod != null and prod.has_method("get_throughput"):
		var tp := float(prod.get_throughput(floor, anchor))
		run_fields.append(_f_text("平均产出", "%.2f 件/秒" % tp))
	if def.has("cost"):
		run_fields.append(_f_text("造价", "%d 币" % int(def.get("cost", 0))))
	_sections_append(model, "运行状态", run_fields)
	# ---- 配方 ----
	var rid := String(st.get("recipe", def.get("recipe", "")))
	var recipe: Dictionary = {}
	if rid != "" and data != null and data.has_method("get_recipe"):
		var rd = data.get_recipe(rid)
		if rd is Dictionary:
			recipe = rd
	if not recipe.is_empty():
		var rf: Array = []
		var rin = recipe.get("inputs", {})
		if rin is Dictionary:
			rf.append(_f_items("原料配方", _count_dict_to_items(world, rin)))
		var rout = recipe.get("outputs", {})
		if rout is Dictionary:
			rf.append(_f_items("产出配方", _count_dict_to_items(world, rout)))
		rf.append(_f_text("耗时", "%.1fs" % float(recipe.get("duration", 0.0))))
		_sections_append(model, "配方", rf)
	# ---- 库存 ----
	var inv: Array = []
	var inputs = st.get("inputs", {})
	inv.append(_f_items("输入", _count_dict_to_items(world, inputs if inputs is Dictionary else {})))
	inv.append(_f_text("输入容量", "%d / %d" % [int(st.get("input_count", 0)), int(st.get("input_cap", 0))]))
	var outputs = st.get("outputs", {})
	inv.append(_f_items("输出", _count_dict_to_items(world, outputs if outputs is Dictionary else {})))
	inv.append(_f_text("输出容量", "%d / %d" % [int(st.get("output_count", 0)), int(st.get("output_cap", 0))]))
	_sections_append(model, "库存", inv)

static func _fill_shop(world, model: Dictionary, floor: int, anchor: Vector2i) -> void:
	var retail = world.get_system("S7_retail")
	var st: Dictionary = {}
	if retail != null and retail.has_method("get_shop_state"):
		var s = retail.get_shop_state(floor, anchor)
		if s is Dictionary:
			st = s
	var sell_fields: Array = []
	var raw_sells = st.get("sells", [])
	sell_fields.append(_f_chips("售卖", _item_names(world, raw_sells if raw_sells is Array else [])))
	sell_fields.append(_f_text("累计售出", "%d 件" % int(st.get("sold", 0))))
	_sections_append(model, "经营", sell_fields)
	var stock = st.get("stock", {})
	var inv: Array = [
		_f_items("商品", _count_dict_to_items(world, stock if stock is Dictionary else {})),
		_f_text("容量", "%d / %d" % [int(st.get("total", 0)), int(st.get("capacity", 0))]),
	]
	_sections_append(model, "库存", inv)

static func _fill_shelf(world, model: Dictionary, floor: int, anchor: Vector2i) -> void:
	var retail = world.get_system("S7_retail")
	var stock: Dictionary = {}
	var total := 0
	var cap := 0
	if retail != null:
		if retail.has_method("get_shelf_stock"):
			var s = retail.get_shelf_stock(floor, anchor)
			if s is Dictionary:
				stock = s
		if retail.has_method("get_shelf_total"):
			total = int(retail.get_shelf_total(floor, anchor))
		if retail.has_method("get_shelf_capacity"):
			cap = int(retail.get_shelf_capacity())
	var fields: Array = [
		_f_items("商品", _count_dict_to_items(world, stock)),
		_f_text("容量", "%d / %d" % [total, cap]),
	]
	_sections_append(model, "库存", fields)

static func _fill_belt(world, model: Dictionary, floor: int, anchor: Vector2i) -> void:
	var belt = world.get_system("S2_belt")
	var info: Dictionary = {}
	if belt != null and belt.has_method("get_cell_info"):
		var c = belt.get_cell_info(floor, anchor)
		if c is Dictionary:
			info = c
	var fields: Array = [
		_f_text("方向", _dir_text(int(info.get("dir", Protocol.DIR_NONE)))),
		_f_text("在途", "%d / %d" % [int(info.get("count", 0)), int(info.get("capacity", 0))]),
	]
	_sections_append(model, "运行状态", fields)
	var raw_items = info.get("items", [])
	var item_list := _items_from_item_ids(world, belt, raw_items if raw_items is Array else [])
	_sections_append(model, "在途物品", [_f_items("物品", item_list)])

static func _fill_bridge(world, grid, model: Dictionary, floor: int, anchor: Vector2i) -> void:
	var belt = world.get_system("S2_belt")
	var info: Dictionary = {}
	if belt != null and belt.has_method("get_cell_info"):
		var c = belt.get_cell_info(floor, anchor)
		if c is Dictionary:
			info = c
	var span := 1
	if grid.has_method("get_bridge_span"):
		span = int(grid.get_bridge_span(floor, anchor))
	var fields: Array = [
		_f_text("方向", _dir_text(int(info.get("dir", grid.get_dir(floor, anchor))))),
		_f_text("跨越格数", "%d 格" % span),
		_f_text("在途", "%d / %d" % [int(info.get("count", 0)), int(info.get("capacity", 0))]),
	]
	_sections_append(model, "运行状态", fields)
	var raw_items = info.get("items", [])
	var item_list := _items_from_item_ids(world, belt, raw_items if raw_items is Array else [])
	_sections_append(model, "在途物品", [_f_items("物品", item_list)])

static func _fill_vertical(world, model: Dictionary, floor: int, anchor: Vector2i) -> void:
	var vertical = world.get_system("S3_vertical_belt")
	var info: Dictionary = {}
	if vertical != null and vertical.has_method("get_vertical_items"):
		var v = vertical.get_vertical_items(floor, anchor)
		if v is Dictionary:
			info = v
	var vdir := int(info.get("vertical_dir", Protocol.VERT_UP))
	var exit_floor := int(info.get("exit_floor", floor + (1 if vdir == Protocol.VERT_UP else -1)))
	var blocked := bool(info.get("blocked", false))
	var fields: Array = [
		_f_text("方向", "上行 ↑" if vdir == Protocol.VERT_UP else "下行 ↓"),
		_f_text("通往", "%dF" % (exit_floor + 1)),
		_f_status("出口", "堵塞" if blocked else "畅通", "warn" if blocked else "ok"),
		_f_text("槽位", "%d / %d" % [int(info.get("count", 0)), int(info.get("capacity", 0))]),
	]
	_sections_append(model, "运行状态", fields)
	var ids: Array = []
	var raw_items = info.get("items", [])
	if raw_items is Array:
		for e in raw_items:
			if e is Dictionary:
				ids.append(int((e as Dictionary).get("item", 0)))
	var belt = world.get_system("S2_belt")
	var item_list := _items_from_item_ids(world, belt, ids)
	_sections_append(model, "在途物品", [_f_items("物品", item_list)])

static func _fill_vertical_transit(world, grid, model: Dictionary, floor: int, kind: int, dir: int, cells: Array) -> void:
	var fields: Array = []
	if dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST:
		fields.append(_f_text("朝向", _dir_text(dir)))
	fields.append(_f_text("占地", "%d 格" % cells.size()))
	var fc := int(grid.get_floor_count()) if grid.has_method("get_floor_count") else 0
	if kind == Protocol.TILE_ELEVATOR:
		fields.append(_f_text("贯穿楼层", "%d 层" % fc))
		fields.append(_f_text("连接", "1F ↔ %dF" % fc))
	elif floor + 1 < fc:
		fields.append(_f_text("连接", "%dF ↔ %dF" % [floor + 1, floor + 2]))
	else:
		fields.append(_f_text("连接", "%dF ↔ 屋顶" % (floor + 1)))
	_sections_append(model, "位置", fields)

static func _fill_recycle(world, model: Dictionary, floor: int, anchor: Vector2i, kind: int) -> void:
	var recycle = world.get_system("S5_recycle")
	var st: Dictionary = {}
	if recycle != null and recycle.has_method("get_facility_state"):
		var s = recycle.get_facility_state(floor, anchor)
		if s is Dictionary:
			st = s
	var state := int(st.get("state", 0))
	var fields: Array = [
		_f_status("状态", String(RECYCLE_STATE_TEXT.get(state, "空闲")), String(RECYCLE_STATE_TONE.get(state, "off"))),
	]
	var cfg: Dictionary = {}
	if recycle != null and recycle.has_method("get_time_config"):
		var c = recycle.get_time_config()
		if c is Dictionary:
			cfg = c
	var duration := int(cfg.get("scrap_duration_ticks" if kind == Protocol.TILE_RECYCLE_SCRAP else "cash_duration_ticks", 0))
	var prog := int(st.get("progress", 0))
	if duration > 0:
		fields.append(_f_progress("进度", float(prog) / float(duration), "%d / %d tick" % [prog, duration]))
	_sections_append(model, "运行状态", fields)
	var belt = world.get_system("S2_belt")
	var item_list := _items_from_item_ids(world, belt, [int(st.get("item", 0))])
	_sections_append(model, "当前物品", [_f_items("物品", item_list)])
	if kind == Protocol.TILE_RECYCLE_CASH:
		var frac := float(cfg.get("cash_fraction", 0.3))
		_sections_append(model, "说明", [_f_note("把待回收物折现：按原成本 × %.0f%% 入账。" % (frac * 100.0))])

static func _fill_checkout(world, model: Dictionary, floor: int, anchor: Vector2i) -> void:
	var retail = world.get_system("S7_retail")
	var st: Dictionary = {}
	if retail != null and retail.has_method("get_checkout_state"):
		var s = retail.get_checkout_state(floor, anchor)
		if s is Dictionary:
			st = s
	var busy := bool(st.get("busy", false))
	var fields: Array = [
		_f_status("状态", "收银中" if busy else "空闲", "ok" if busy else "off"),
	]
	var dur := int(st.get("duration", 0))
	var prog := int(st.get("progress", 0))
	if dur > 0:
		fields.append(_f_progress("进度", float(prog) / float(dur), "%d / %d" % [prog, dur]))
	fields.append(_f_text("已服务", "%d 人" % int(st.get("served", 0))))
	if int(st.get("kind", 0)) == Protocol.TILE_CHECKOUT:
		var usable := bool(st.get("usable", true))
		fields.append(_f_status("收银员", "在岗" if usable else "缺人", "ok" if usable else "warn"))
	_sections_append(model, "运行状态", fields)

static func _fill_generic(model: Dictionary, kind: int, dir: int, cells: Array) -> void:
	var fields: Array = []
	var is_wall := kind == Protocol.TILE_WALL or kind == Protocol.TILE_WALL_2 or kind == Protocol.TILE_WALL_4 or kind == Protocol.TILE_DOOR
	if is_wall:
		fields.append(_f_text("贴边", _wall_dir_text(dir)))
		fields.append(_f_text("长度", "%d 格" % cells.size()))
	elif _has_2d_dir(kind):
		fields.append(_f_text("朝向", _dir_text(dir)))
		fields.append(_f_text("占地", "%d 格" % cells.size()))
	else:
		fields.append(_f_text("占地", "%d 格" % cells.size()))
	_sections_append(model, "位置", fields)

# ============================================================================
# 标题 / 副标题 / 动作
# ============================================================================

static func _title_for(world, grid, kind: int, floor: int, anchor: Vector2i) -> String:
	var data = _data(world)
	match kind:
		Protocol.TILE_MACHINE:
			var mid := String(grid.get_machine_id(floor, anchor)) if grid.has_method("get_machine_id") else ""
			return _machine_name(data, mid, "机器")
		Protocol.TILE_SHOP:
			var sid := String(grid.get_shop_id(floor, anchor)) if grid.has_method("get_shop_id") else ""
			return _machine_name(data, sid, "店铺")
	if TITLES.has(kind):
		return String(TITLES[kind])
	return String(Protocol.TILE_KIND_NAMES.get(kind, "建筑"))

static func _machine_name(data, id: String, fallback: String) -> String:
	if data != null and data.has_method("get_machine") and id != "":
		var d = data.get_machine(id)
		if d is Dictionary and String((d as Dictionary).get("name", "")) != "":
			return String((d as Dictionary).get("name", ""))
	return fallback

static func _subtitle_for(floor: int, anchor: Vector2i, kind: int, dir: int) -> String:
	var base := "%dF · (%d,%d)" % [floor + 1, anchor.x, anchor.y]
	if kind == Protocol.TILE_VERTICAL_BELT:
		return base + " · " + ("上行" if dir == Protocol.VERT_UP else "下行")
	var dir_kind := _has_2d_dir(kind) or kind == Protocol.TILE_STAIRS or kind == Protocol.TILE_STAIRS_DOUBLE or kind == Protocol.TILE_ELEVATOR
	if dir_kind and dir >= Protocol.DIR_NORTH and dir <= Protocol.DIR_WEST:
		return base + " · 朝" + String(DIR_SHORT[dir])
	return base

static func _actions_for(kind: int) -> Array:
	var out: Array = []
	if _rotatable(kind):
		out.append({"id": "rotate", "label": "旋转"})
	out.append({"id": "demolish", "label": "拆除", "tone": "danger"})
	return out

static func _rotatable(kind: int) -> bool:
	if _has_2d_dir(kind):
		return true
	return kind == Protocol.TILE_VERTICAL_BELT or kind == Protocol.TILE_STAIRS \
			or kind == Protocol.TILE_STAIRS_DOUBLE or kind == Protocol.TILE_ELEVATOR

static func _has_2d_dir(kind: int) -> bool:
	match kind:
		Protocol.TILE_BELT, Protocol.TILE_MACHINE, Protocol.TILE_SHELF, Protocol.TILE_SOURCE, \
				Protocol.TILE_SPLITTER, Protocol.TILE_MERGER, Protocol.TILE_RECYCLE_SCRAP, \
				Protocol.TILE_RECYCLE_CASH, Protocol.TILE_BRIDGE_BELT, Protocol.TILE_SHOP, \
				Protocol.TILE_WALL, Protocol.TILE_WALL_2, Protocol.TILE_WALL_4, Protocol.TILE_DOOR:
			return true
	return false

# ============================================================================
# 字段 / 分区构造
# ============================================================================

static func _sections_append(model: Dictionary, title: String, fields: Array) -> void:
	var sections = model.get("sections", [])
	if sections is Array:
		(sections as Array).append({"title": title, "fields": fields})
		model["sections"] = sections

static func _f_text(label: String, value: String, tone: String = "") -> Dictionary:
	var f := {"type": "text", "label": label, "value": value}
	if tone != "":
		f["tone"] = tone
	return f

static func _f_status(label: String, value: String, tone: String) -> Dictionary:
	return {"type": "status", "label": label, "value": value, "tone": tone}

static func _f_progress(label: String, ratio: float, text: String) -> Dictionary:
	return {"type": "progress", "label": label, "value": clampf(ratio, 0.0, 1.0), "text": text}

static func _f_items(label: String, items: Array) -> Dictionary:
	return {"type": "items", "label": label, "items": items}

static func _f_chips(label: String, values: Array) -> Dictionary:
	return {"type": "chips", "label": label, "values": values}

static func _f_note(text: String) -> Dictionary:
	return {"type": "note", "text": text}

# ============================================================================
# 数据 / 文本辅助
# ============================================================================

static func _data(world):
	if world == null:
		return null
	return world.data

static func _tick_rate(world) -> float:
	var data = _data(world)
	if data != null and data.has_method("get_balance"):
		var bal = data.get_balance()
		if bal is Dictionary:
			var tr := int((bal as Dictionary).get("tick_rate", 10))
			if tr > 0:
				return float(tr)
	return 10.0

static func _item_name(world, id: String) -> String:
	var data = _data(world)
	if data != null and data.has_method("get_item"):
		var d = data.get_item(id)
		if d is Dictionary and String((d as Dictionary).get("name", "")) != "":
			return String((d as Dictionary).get("name", ""))
	return id

static func _item_names(world, ids: Array) -> Array:
	var out: Array = []
	for id in ids:
		out.append(_item_name(world, String(id)))
	return out

## {"wheat_seed": 2} → [{"id": "wheat_seed", "name": "麦种", "count": 2}]
static func _count_dict_to_items(world, counts: Dictionary) -> Array:
	var out: Array = []
	for k in counts.keys():
		var n := int(counts[k])
		if n > 0:
			var id := String(k)
			out.append({"id": id, "name": _item_name(world, id), "count": n})
	return out

## 物品实体 ID 列表（传送带 / 垂直带 / 回收机 / 物品池）→ 按类型汇总的物品芯片列表。
static func _items_from_item_ids(world, belt, ids: Array) -> Array:
	var counts := {}
	if belt != null and belt.has_method("get_item"):
		for iid in ids:
			var it = belt.get_item(int(iid))
			if it is Dictionary and not (it as Dictionary).is_empty():
				var t := String((it as Dictionary).get("type", ""))
				if t != "":
					counts[t] = int(counts.get(t, 0)) + 1
	return _count_dict_to_items(world, counts)

static func _dir_text(dir: int) -> String:
	if DIR_SHORT.has(dir):
		return "%s %s" % [String(DIR_SHORT[dir]), String(DIR_ARROW[dir])]
	return "—"

static func _wall_dir_text(dir: int) -> String:
	match dir:
		Protocol.DIR_NORTH:
			return "北边（横墙）"
		Protocol.DIR_EAST:
			return "东边（竖墙）"
		Protocol.DIR_SOUTH:
			return "南边（横墙）"
		Protocol.DIR_WEST:
			return "西边（竖墙）"
	return "—"
