extends "res://src/sim/system_base.gd"
## S4 Production — 机器、进货口、配方执行、输入/输出缓冲、工人系数缩放。
##
## 所有权：TILE_MACHINE（machines.json 中 category == "craft" 的加工设备）与 TILE_SOURCE（进货口）。
## 配方：只执行 recipes.json 中 kind == "craft" 的配方；recycle* 归 S5。
## 布局：通过监听 world.events 中的 EVT_TILE_PLACED / EVT_TILE_REMOVED 维护机器。
## 物品：通过 S2_belt 的 ItemPool（create_item / get_item / destroy_item），S2 未实现时判空跳过。
## 输出：完成配方后物品进入输出缓冲（容量 2），随后推给前方相邻格（S2 / S3 / S7 的 try_accept，依次尝试）。

const Protocol = preload("res://src/core/protocol.gd")
const Ids = preload("res://src/core/ids.gd")

const MODULE_ID := "S4_production"
const IN_CAP := 4
const OUT_CAP := 2
const SOURCE_ITEM := "wheat_seed"
const SOURCE_COST := 1
const PROGRESS_SCALE := 1000
const DELIVERY_ORDER := ["S2_belt", "S3_vertical_belt", "S7_retail"]

const STATE_IDLE := "idle"
const STATE_RUNNING := "running"
const STATE_BLOCKED_OUTPUT := "blocked_output"
const STATE_NO_INPUT := "no_input"
const STATE_NO_WORKER := "no_worker"

const INVALID_CELL := Vector2i(-999999, -999999)

var _world = null
var _machines: Array = []            # Array[Dictionary]，插入顺序稳定
var _by_cell: Dictionary = {}        # Vector3i(floor, x, y) -> record（与 _machines 共享引用）
var _floor_factors: Dictionary = {}  # int floor -> float
var _next_index: int = 1
var _last_event = null               # world.events 队列中已处理到的最后一个事件（引用）

func module_id() -> String:
	return MODULE_ID

func setup(world) -> void:
	_world = world
	_machines = []
	_by_cell = {}
	_floor_factors = {}
	_next_index = 1
	_peek_last_event()

# ============================================================
# 对外接口
# ============================================================

## 只接受配方所需且缓冲未满（且输出未堵塞）的物品。成功后物品从 ItemPool 销毁并进入输入缓冲。
func try_accept_input(floor: int, cell: Vector2i, item_id: int) -> bool:
	var rec = _by_cell.get(_key(floor, cell))
	if rec == null:
		return false
	if rec["category"] != "craft":
		return false
	# 多格机器（如 2×2 农田）只有背面入口格收料；正面出口格 / 侧面不收
	if not (rec["input_cells"] as Array).has(cell):
		return false
	if int(rec["input_count"]) >= int(rec["in_cap"]):
		return false
	if _output_blocked(rec):
		return false
	var pool = _get_pool()
	if pool == null or not pool.has_method("get_item"):
		return false
	var item = pool.get_item(item_id)
	if not (item is Dictionary):
		return false
	var itype := String(item.get("type", ""))
	if itype == "" or not rec["recipe_inputs"].has(itype):
		return false
	if pool.has_method("destroy_item"):
		var destroyed = pool.destroy_item(item_id)
		if destroyed != null and not bool(destroyed):
			return false
	rec["inputs"][itype] = int(rec["inputs"].get(itype, 0)) + 1
	rec["input_count"] = int(rec["input_count"]) + 1
	return true

## 查询某格机器状态；无机器返回 {}。
func get_machine_state(floor: int, cell: Vector2i) -> Dictionary:
	var rec = _by_cell.get(_key(floor, cell))
	if rec == null:
		return {}
	var out_counts := {}
	for e in rec["outputs"]:
		var t := String(e["type"])
		out_counts[t] = int(out_counts.get(t, 0)) + 1
	var inputs_copy := {}
	for k in rec["inputs"].keys():
		inputs_copy[String(k)] = int(rec["inputs"][k])
	var out_types: Array = []
	var out_items: Array = []
	for e in rec["outputs"]:
		out_types.append(String(e["type"]))
		out_items.append(int(e["item"]))
	var req := int(rec["required"])
	var prog := int(rec["progress"])
	return {
		"id": int(rec["id"]),
		"machine": String(rec["type"]),
		"category": String(rec["category"]),
		"floor": int(rec["floor"]),
		"cell": rec["cell"],
		"dir": int(rec["dir"]),
		"state": String(rec["state"]),
		"recipe": String(rec["recipe_id"]),
		"progress": prog,
		"required": req,
		"progress_ratio": (float(prog) / float(req)) if req > 0 else 0.0,
		"inputs": inputs_copy,
		"input_count": int(rec["input_count"]),
		"input_cap": int(rec["in_cap"]),
		"outputs": out_counts,
		"output_types": out_types,
		"output_items": out_items,
		"output_count": rec["outputs"].size(),
		"output_cap": int(rec["out_cap"]),
		"cells": (rec["cells"] as Array).duplicate(),
		"speed_factor": _machine_factor(rec),
		"rate": float(rec["rate"]),
		"enabled": bool(rec["enabled"]),
		"running": bool(rec["running"]),
		"workers": int(rec["workers"]),
		"produced_total": int(rec["produced_total"]),
		"life_ticks": int(rec["life_ticks"]),
		"throughput": get_throughput(floor, cell),
	}

func has_machine(floor: int, cell: Vector2i) -> bool:
	return _by_cell.has(_key(floor, cell))

## 该层设备需要工人数（供 S6 计算速度系数）。
func get_floor_demand(floor: int) -> int:
	var total := 0
	for rec in _machines:
		if int(rec["floor"]) == floor and rec["category"] == "craft":
			total += int(rec["workers"])
	return total

## S6 每 tick 调用；factor ∈ [0,1]，加工进度按 factor 缩放；0 时工人机器不推进。
func set_floor_speed_factor(floor: int, factor: float) -> void:
	var f := clampf(factor, 0.0, 1.0)
	var old := float(_floor_factors.get(floor, 1.0))
	_floor_factors[floor] = f
	if is_equal_approx(old, f):
		return
	if _world == null:
		return
	for rec in _machines:
		if int(rec["floor"]) == floor and rec["category"] == "craft":
			_refresh_state(rec)

func get_floor_speed_factor(floor: int) -> float:
	return float(_floor_factors.get(floor, 1.0))

## 平均产出速率（件/秒，自放置以来的吞吐，供结算归因）。
func get_throughput(floor: int, cell: Vector2i) -> float:
	var rec = _by_cell.get(_key(floor, cell))
	if rec == null:
		return 0.0
	var life := int(rec["life_ticks"])
	if life <= 0:
		return 0.0
	return float(rec["produced_total"]) * float(_tick_rate()) / float(life)

# ============================================================
# 主循环
# ============================================================

func step(_tick: int) -> void:
	if _world == null:
		return
	_listen_events()
	for rec in _machines:
		rec["life_ticks"] = int(rec["life_ticks"]) + 1
		if rec["category"] == "source":
			_tick_source(rec)
		else:
			_tick_craft(rec)
		_flush_output(rec)
		_refresh_state(rec)

func handle_command(type: StringName, payload: Dictionary) -> bool:
	if type == Protocol.CMD_TOGGLE_SOURCE:
		if not payload.has("floor") or not payload.has("cell"):
			return false
		var floor := int(payload["floor"])
		var cell := _to_cell(payload["cell"])
		if cell == INVALID_CELL:
			return false
		var rec = _by_cell.get(_key(floor, cell))
		if rec == null or rec["category"] != "source":
			return false
		if payload.has("enabled"):
			rec["enabled"] = bool(payload["enabled"])
		else:
			rec["enabled"] = not bool(rec["enabled"])
		_refresh_state(rec)
		return true
	return false

# ============================================================
# 事件监听（布局变更）
# ============================================================

func _peek_last_event() -> void:
	_last_event = null
	if _world == null or _world.events == null:
		return
	var items = _world.events.get("_items")
	if items is Array and items.size() > 0:
		_last_event = items[items.size() - 1]

func _listen_events() -> void:
	if _world == null or _world.events == null:
		return
	var items = _world.events.get("_items")
	if not (items is Array) or items.is_empty():
		return
	var start := 0
	if _last_event != null:
		var found := false
		for i in range(items.size() - 1, -1, -1):
			if is_same(items[i], _last_event):
				start = i + 1
				found = true
				break
		if not found:
			start = 0
	for i in range(start, items.size()):
		var e = items[i]
		if e is Dictionary:
			_handle_world_event(e)
	if items.size() > 0:
		_last_event = items[items.size() - 1]

func _handle_world_event(e: Dictionary) -> void:
	var t = e.get("type", &"")
	if t == Protocol.EVT_TILE_PLACED:
		var p = e.get("payload", {})
		if p is Dictionary:
			_on_tile_placed(p)
	elif t == Protocol.EVT_TILE_REMOVED:
		var p2 = e.get("payload", {})
		if p2 is Dictionary:
			_on_tile_removed(p2)

func _on_tile_placed(p: Dictionary) -> void:
	if not p.has("floor") or not p.has("cell"):
		return
	var floor := int(p["floor"])
	var cell := _to_cell(p["cell"])
	if cell == INVALID_CELL:
		return
	var kind := int(p.get("kind", -1))
	var dir := _norm_dir(int(p.get("dir", Protocol.DIR_NORTH)))
	var key := _key(floor, cell)
	if kind == Protocol.TILE_SOURCE:
		if _by_cell.has(key):
			var ex = _by_cell[key]
			if ex["category"] == "source":
				_update_machine_placement(ex, dir)
			else:
				_remove_record(ex)
				_add_machine("source", floor, cell, dir)
		else:
			_add_machine("source", floor, cell, dir)
		return
	if kind == Protocol.TILE_MACHINE:
		var mtype := _machine_type_from(p)
		if mtype == "":
			return
		if _by_cell.has(key):
			var ex2 = _by_cell[key]
			if ex2["type"] == mtype:
				_update_machine_placement(ex2, dir)
				return
			_remove_record(ex2)
		_add_machine(mtype, floor, cell, dir)

func _on_tile_removed(p: Dictionary) -> void:
	if not p.has("floor") or not p.has("cell"):
		return
	var floor := int(p["floor"])
	var cell := _to_cell(p["cell"])
	if cell == INVALID_CELL:
		return
	var key := _key(floor, cell)
	if _by_cell.has(key):
		_remove_record(_by_cell[key])

func _add_machine(mtype: String, floor: int, cell: Vector2i, dir: int) -> Dictionary:
	var id := Ids.make(Protocol.ENTITY_MACHINE, _next_index, 0)
	var rec := _make_record(id, mtype, floor, cell, dir)
	if rec.is_empty():
		return {}
	_next_index += 1
	rec["state"] = _compute_state(rec)
	rec["rate"] = _machine_rate(rec)
	_machines.append(rec)
	for c in rec["cells"]:
		_by_cell[_key(floor, c)] = rec
	_emit_state(rec)
	return rec

func _remove_record(rec: Dictionary) -> void:
	var floor := int(rec["floor"])
	for c in rec["cells"]:
		var key := _key(floor, c)
		if _by_cell.get(key) == rec:
			_by_cell.erase(key)
	var own_key := _key(floor, rec["cell"])
	if _by_cell.get(own_key) == rec:
		_by_cell.erase(own_key)
	_machines.erase(rec)

## 旋转 / 改朝向后刷新记录的方向、占用格与进出料口，并同步 _by_cell 别名。
func _update_machine_placement(rec: Dictionary, dir: int) -> void:
	var floor := int(rec["floor"])
	for c in rec["cells"]:
		var key := _key(floor, c)
		if _by_cell.get(key) == rec:
			_by_cell.erase(key)
	rec["dir"] = _norm_dir(dir)
	_apply_cells_and_ports(rec)
	for c2 in rec["cells"]:
		_by_cell[_key(floor, c2)] = rec

func _machine_type_from(p: Dictionary) -> String:
	var meta = p.get("meta", {})
	if meta is Dictionary:
		for k in ["machine", "machine_id", "machine_type", "type", "id"]:
			if meta.has(k) and String(meta[k]) != "":
				return String(meta[k])
	for k in ["machine", "machine_id", "machine_type"]:
		if p.has(k) and String(p[k]) != "":
			return String(p[k])
	return ""

# ============================================================
# 机器记录
# ============================================================

func _make_record(id: int, mtype: String, floor: int, cell: Vector2i, dir: int) -> Dictionary:
	if _world == null or _world.data == null:
		return {}
	var def: Dictionary = _world.data.get_machine(mtype)
	if def.is_empty() and mtype != "source":
		return {}
	var rec := {
		"id": id, "type": mtype, "floor": floor, "cell": cell, "dir": _norm_dir(dir),
		"category": "craft",
		"recipe_id": "", "recipe_inputs": {}, "recipe_outputs": {}, "in_total": 0, "out_total": 0,
		"required": 0, "workers": 0,
		"inputs": {}, "input_count": 0,
		"outputs": [], "running": false, "progress": 0,
		"enabled": true, "stalled": false,
		"produced_total": 0, "life_ticks": 0,
		"state": "", "rate": 1.0,
		"cells": [cell], "input_cells": [cell], "output_cells": [],
		"in_cap": IN_CAP, "out_cap": OUT_CAP, "out_rr": 0,
	}
	if mtype == "source" or String(def.get("category", "")) == "source":
		rec["category"] = "source"
		rec["recipe_outputs"] = {SOURCE_ITEM: 1}
		rec["out_total"] = 1
		rec["required"] = _tick_rate() * PROGRESS_SCALE
		rec["workers"] = 0
		_apply_cells_and_ports(rec)
		return rec
	# 仅接受 craft 类加工设备；零售/回收/物流归其他模块
	var cat := String(def.get("category", "craft"))
	if cat == "retail" or cat == "recycle" or cat == "logistics":
		return {}
	var rid := String(def.get("recipe", ""))
	if rid == "":
		return {}
	var recipe: Dictionary = _world.data.get_recipe(rid)
	if recipe.is_empty():
		return {}
	if String(recipe.get("kind", "craft")) != "craft":
		return {}
	var rin := {}
	var raw_in = recipe.get("inputs", {})
	if raw_in is Dictionary:
		for k in raw_in.keys():
			var n := int(raw_in[k])
			if n > 0:
				rin[String(k)] = n
	var rout := {}
	var raw_out = recipe.get("outputs", {})
	if raw_out is Dictionary:
		for k in raw_out.keys():
			var n2 := int(raw_out[k])
			if n2 > 0:
				rout[String(k)] = n2
	var duration := float(recipe.get("duration", 0.0))
	if duration <= 0.0 or rin.is_empty() or rout.is_empty():
		return {}
	rec["recipe_id"] = rid
	rec["recipe_inputs"] = rin
	rec["recipe_outputs"] = rout
	rec["in_total"] = _sum_dict(rin)
	rec["out_total"] = _sum_dict(rout)
	rec["required"] = int(round(duration * float(_tick_rate()) * float(PROGRESS_SCALE)))
	rec["workers"] = int(def.get("workers", 1))
	rec["in_cap"] = maxi(1, int(def.get("in_cap", IN_CAP)))
	rec["out_cap"] = maxi(1, int(def.get("out_cap", OUT_CAP)))
	_apply_cells_and_ports(rec)
	return rec

## 按机器定义 footprint 与朝向计算占用格（单格机器 = [cell]）、入口格（背面一排）与出口目标格（正面一排前方）。
func _apply_cells_and_ports(rec: Dictionary) -> void:
	var cell: Vector2i = rec["cell"]
	var dir := _norm_dir(int(rec["dir"]))
	var cells := _machine_cells(String(rec["type"]), cell, dir)
	rec["cells"] = cells
	var fwd: Vector2i = Protocol.DIR_VECTORS[dir]
	var in_cells: Array[Vector2i] = []
	var out_cells: Array[Vector2i] = []
	for c in cells:
		if not cells.has(c - fwd):
			in_cells.append(c)
		if not cells.has(c + fwd):
			out_cells.append(c + fwd)
	if in_cells.is_empty():
		in_cells.append(cell)
	if out_cells.is_empty():
		out_cells.append(cell + fwd)
	rec["input_cells"] = in_cells
	rec["output_cells"] = out_cells

func _machine_footprint(mtype: String) -> Array:
	var out: Array = []
	if _world != null and _world.data != null:
		var def: Dictionary = _world.data.get_machine(mtype)
		var raw = def.get("footprint", null)
		if raw is Array:
			for e in raw:
				if not (e is Array) or (e as Array).size() < 2:
					continue
				var ex := int(e[0])
				var ey := int(e[1])
				if ex < 0 or ey < 0:
					continue
				var p := Vector2i(ex, ey)
				if not out.has(p):
					out.append(p)
	if out.is_empty():
		out.append(Vector2i(0, 0))
	return out

## 机器占用格：局部 footprint [side, depth]（与 S1 店铺/多格机器同一套映射）→ 世界格。
func _machine_cells(mtype: String, cell: Vector2i, dir: int) -> Array[Vector2i]:
	var fp := _machine_footprint(mtype)
	var out: Array[Vector2i] = []
	if fp.size() <= 1:
		out.append(cell)
		return out
	var d := _norm_dir(dir)
	var fwd: Vector2i = Protocol.DIR_VECTORS[d]
	var right: Vector2i = Protocol.DIR_VECTORS[(d + 1) % 4]
	var back: Vector2i = -fwd
	for p in fp:
		var pv: Vector2i = p
		out.append(cell + right * pv.x + back * pv.y)
	return out

# ============================================================
# 每 tick 逻辑
# ============================================================

func _tick_craft(rec: Dictionary) -> void:
	if int(rec["workers"]) > 0 and _get_factor(int(rec["floor"])) <= 0.0:
		return
	if not rec["running"]:
		if not _can_start(rec):
			return
		rec["running"] = true
		rec["progress"] = 0
	var factor := _machine_factor(rec)
	var gain := int(round(factor * float(PROGRESS_SCALE)))
	rec["progress"] = int(rec["progress"]) + gain
	if int(rec["progress"]) >= int(rec["required"]):
		_complete_craft(rec)

func _tick_source(rec: Dictionary) -> void:
	if not rec["enabled"]:
		return
	if rec["outputs"].size() >= int(rec["out_cap"]):
		return
	var interval := int(rec["required"])
	if int(rec["progress"]) < interval:
		rec["progress"] = int(rec["progress"]) + PROGRESS_SCALE
	if int(rec["progress"]) >= interval:
		if _spend(SOURCE_COST):
			rec["stalled"] = false
			rec["progress"] = int(rec["progress"]) - interval
			_produce_outputs(rec)
		else:
			rec["stalled"] = true
			rec["progress"] = interval

func _can_start(rec: Dictionary) -> bool:
	if _output_blocked(rec):
		return false
	return _has_enough_inputs(rec)

func _has_enough_inputs(rec: Dictionary) -> bool:
	var reqs: Dictionary = rec["recipe_inputs"]
	if reqs.is_empty():
		return false
	var ins: Dictionary = rec["inputs"]
	for t in reqs.keys():
		if int(ins.get(t, 0)) < int(reqs[t]):
			return false
	return true

func _output_blocked(rec: Dictionary) -> bool:
	return rec["outputs"].size() + int(rec["out_total"]) > int(rec["out_cap"])

func _complete_craft(rec: Dictionary) -> void:
	var reqs: Dictionary = rec["recipe_inputs"]
	var ins: Dictionary = rec["inputs"]
	for t in reqs.keys():
		var need := int(reqs[t])
		var left := int(ins.get(t, 0)) - need
		if left > 0:
			ins[t] = left
		else:
			ins.erase(t)
	rec["input_count"] = maxi(0, int(rec["input_count"]) - int(rec["in_total"]))
	rec["running"] = false
	rec["progress"] = 0
	_produce_outputs(rec)

func _produce_outputs(rec: Dictionary) -> void:
	var outs: Dictionary = rec["recipe_outputs"]
	for t in outs.keys():
		var qty := int(outs[t])
		for _i in qty:
			var item_id := _create_item(String(t))
			rec["outputs"].append({"type": String(t), "item": item_id})
			rec["produced_total"] = int(rec["produced_total"]) + 1
			_world.events.emit(Protocol.EVT_ITEM_PRODUCED, {
				"item": item_id,
				"item_type": String(t),
				"floor": int(rec["floor"]),
				"cell": rec["cell"],
				"machine": String(rec["type"]),
			})

func _flush_output(rec: Dictionary) -> void:
	var outs: Array = rec["outputs"]
	if outs.is_empty():
		return
	var targets: Array = rec["output_cells"]
	if targets.is_empty():
		return
	var floor := int(rec["floor"])
	var n := targets.size()
	while not outs.is_empty():
		var entry: Dictionary = outs[0]
		var item_id := int(entry.get("item", -1))
		if item_id < 0:
			item_id = _create_item(String(entry.get("type", "")))
			if item_id < 0:
				break
			entry["item"] = item_id
		# 多出口（如农田正面两格）轮转尝试，避免只走第一路
		var delivered := false
		var start := int(rec.get("out_rr", 0)) % n
		for i in n:
			var idx := (start + i) % n
			var tc: Vector2i = targets[idx]
			if _deliver(floor, tc, item_id):
				rec["out_rr"] = (idx + 1) % n
				delivered = true
				break
		if not delivered:
			break
		outs.pop_front()

func _deliver(floor: int, cell: Vector2i, item_id: int) -> bool:
	if _world == null:
		return false
	for mid in DELIVERY_ORDER:
		var s = _world.get_system(mid)
		if s == null or not s.has_method("try_accept"):
			continue
		var r = s.try_accept(floor, cell, item_id)
		if r != null and bool(r):
			return true
	return false

func _spend(amount: int) -> bool:
	if _world == null:
		return true
	var eco = _world.get_system("S9_economy")
	if eco == null or not eco.has_method("spend"):
		return true
	var r = eco.spend(amount)
	if r == null:
		return true
	return bool(r)

func _create_item(itype: String) -> int:
	var pool = _get_pool()
	if pool == null or not pool.has_method("create_item"):
		return -1
	var now_tick: int = int(_world.tick) if _world != null else 0
	var id = pool.create_item(itype, now_tick)
	if id == null:
		return -1
	return int(id)

# ============================================================
# 状态计算与事件
# ============================================================

func _get_factor(floor: int) -> float:
	return float(_floor_factors.get(floor, 1.0))

func _machine_factor(rec: Dictionary) -> float:
	if int(rec["workers"]) <= 0:
		return 1.0
	return _get_factor(int(rec["floor"]))

func _machine_rate(rec: Dictionary) -> float:
	if rec["category"] == "source":
		return 1.0
	return _machine_factor(rec)

func _compute_state(rec: Dictionary) -> String:
	if rec["category"] == "source":
		if not rec["enabled"]:
			return STATE_IDLE
		if rec["stalled"]:
			return STATE_IDLE
		if rec["outputs"].size() >= int(rec["out_cap"]):
			return STATE_BLOCKED_OUTPUT
		return STATE_RUNNING
	if int(rec["workers"]) > 0 and _get_factor(int(rec["floor"])) <= 0.0:
		return STATE_NO_WORKER
	if rec["running"]:
		return STATE_RUNNING
	if _output_blocked(rec):
		return STATE_BLOCKED_OUTPUT
	if _has_enough_inputs(rec):
		return STATE_IDLE
	return STATE_NO_INPUT

func _refresh_state(rec: Dictionary) -> void:
	var st := _compute_state(rec)
	var rt := _machine_rate(rec)
	var changed := false
	if st != String(rec["state"]):
		rec["state"] = st
		changed = true
	if not is_equal_approx(float(rec["rate"]), rt):
		rec["rate"] = rt
		changed = true
	if changed and _world != null:
		_emit_state(rec)

func _emit_state(rec: Dictionary) -> void:
	if _world == null:
		return
	_world.events.emit(Protocol.EVT_MACHINE_STATE, {
		"floor": int(rec["floor"]),
		"cell": rec["cell"],
		"machine": String(rec["type"]),
		"state": String(rec["state"]),
		"rate": float(rec["rate"]),
		"machine_entity": int(rec["id"]),
	})

# ============================================================
# 存档
# ============================================================

func to_dict() -> Dictionary:
	var machines_out: Array = []
	for rec in _machines:
		var outs: Array = []
		for e in rec["outputs"]:
			outs.append({"type": String(e["type"]), "item": int(e["item"])})
		var ins := {}
		for k in rec["inputs"].keys():
			ins[String(k)] = int(rec["inputs"][k])
		var c: Vector2i = rec["cell"]
		machines_out.append({
			"id": int(rec["id"]),
			"type": String(rec["type"]),
			"floor": int(rec["floor"]),
			"x": c.x,
			"y": c.y,
			"dir": int(rec["dir"]),
			"inputs": ins,
			"input_count": int(rec["input_count"]),
			"outputs": outs,
			"running": bool(rec["running"]),
			"progress": int(rec["progress"]),
			"enabled": bool(rec["enabled"]),
			"stalled": bool(rec["stalled"]),
			"produced_total": int(rec["produced_total"]),
			"life_ticks": int(rec["life_ticks"]),
			"state": String(rec["state"]),
			"rate": float(rec["rate"]),
		})
	var factors: Array = []
	var fkeys := _floor_factors.keys()
	fkeys.sort()
	for f in fkeys:
		factors.append({"floor": int(f), "factor": float(_floor_factors[f])})
	return {
		"version": 1,
		"next_index": _next_index,
		"floor_factors": factors,
		"machines": machines_out,
	}

func from_dict(d: Dictionary) -> bool:
	if not (d is Dictionary):
		return false
	if not d.has("machines") or not (d["machines"] is Array):
		return false
	if not d.has("next_index"):
		return false
	if _world == null:
		return false
	var new_factors: Dictionary = {}
	if d.has("floor_factors"):
		var fl = d["floor_factors"]
		if fl is Array:
			for fe in fl:
				if not (fe is Dictionary) or not fe.has("floor") or not fe.has("factor"):
					return false
				new_factors[int(fe["floor"])] = clampf(float(fe["factor"]), 0.0, 1.0)
		elif fl is Dictionary:
			for k in fl.keys():
				new_factors[int(k)] = clampf(float(fl[k]), 0.0, 1.0)
		else:
			return false
	var new_machines: Array = []
	var new_by_cell: Dictionary = {}
	for me in d["machines"]:
		if not (me is Dictionary):
			return false
		for req_key in ["type", "floor", "x", "y"]:
			if not me.has(req_key):
				return false
		var rec := _make_record(
			int(me.get("id", 0)),
			String(me["type"]),
			int(me["floor"]),
			Vector2i(int(me["x"]), int(me["y"])),
			_norm_dir(int(me.get("dir", Protocol.DIR_NORTH)))
		)
		if rec.is_empty():
			return false
		var key := _key(int(rec["floor"]), rec["cell"])
		if new_by_cell.has(key):
			return false
		for mc in rec["cells"]:
			new_by_cell[_key(int(rec["floor"]), mc)] = rec
		rec["id"] = int(me.get("id", rec["id"]))
		var saved_inputs: Dictionary = {}
		var in_src = me.get("inputs", {})
		if in_src is Dictionary:
			for k in in_src.keys():
				var v := int(in_src[k])
				if v > 0:
					saved_inputs[String(k)] = v
		rec["inputs"] = saved_inputs
		rec["input_count"] = int(me.get("input_count", _sum_dict(saved_inputs)))
		var saved_outputs: Array = []
		var out_src = me.get("outputs", [])
		if not (out_src is Array):
			return false
		for oe in out_src:
			if not (oe is Dictionary):
				return false
			saved_outputs.append({"type": String(oe.get("type", "")), "item": int(oe.get("item", -1))})
		rec["outputs"] = saved_outputs
		rec["running"] = bool(me.get("running", false))
		rec["progress"] = int(me.get("progress", 0))
		rec["enabled"] = bool(me.get("enabled", true))
		rec["stalled"] = bool(me.get("stalled", false))
		rec["produced_total"] = int(me.get("produced_total", 0))
		rec["life_ticks"] = int(me.get("life_ticks", 0))
		var st := String(me.get("state", STATE_IDLE))
		rec["state"] = st if st != "" else STATE_IDLE
		rec["rate"] = float(me.get("rate", _machine_rate(rec)))
		if int(rec["input_count"]) > int(rec["in_cap"]) or saved_outputs.size() > int(rec["out_cap"]):
			return false
		new_machines.append(rec)
	_machines = new_machines
	_by_cell = new_by_cell
	_floor_factors = new_factors
	var next_idx := int(d["next_index"])
	_next_index = next_idx if next_idx >= 1 else 1
	_peek_last_event()
	return true

# ============================================================
# 工具
# ============================================================

func _get_pool():
	if _world == null:
		return null
	return _world.get_system("S2_belt")

func _tick_rate() -> int:
	if _world != null and _world.data != null:
		var bal: Dictionary = _world.data.get_balance()
		var tr := int(bal.get("tick_rate", 10))
		if tr > 0:
			return tr
	return 10

func _key(floor: int, cell: Vector2i) -> Vector3i:
	return Vector3i(floor, cell.x, cell.y)

func _norm_dir(d: int) -> int:
	if d >= Protocol.DIR_NORTH and d <= Protocol.DIR_WEST:
		return d
	return Protocol.DIR_NORTH

func _to_cell(v) -> Vector2i:
	if v is Vector2i:
		return v
	if v is Vector2:
		return Vector2i(int(v.x), int(v.y))
	if v is Array and v.size() >= 2:
		return Vector2i(int(v[0]), int(v[1]))
	return INVALID_CELL

func _sum_dict(d: Dictionary) -> int:
	var total := 0
	for k in d.keys():
		total += int(d[k])
	return total
