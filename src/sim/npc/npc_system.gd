extends "res://src/sim/system_base.gd"
## S11 NpcRoster — 购买 NPC（会员顾客）名册、每日光顾调度与日薪维护费。
##
## 数据：src/data/npcs.json（经 DataRegistry.get_all_npcs 读取；缺失时回退内置 shopper 定义）。
## 购买的 NPC 进入 _owned 名册；白班期间按 visits_per_day 向 S8_customer 请求生成带 npc_id 的顾客，
## 顾客照常逛店/购买/收银/离开；离开事件带回 npc_id 后清除 visiting 标记。
##
## 命令：
##   CMD_BUY_NPC    {type?: "shopper"}  校验上限/现金 → S9.spend(cost, false, "npc") → 入册 → EVT_NPC_BOUGHT
##   CMD_REMOVE_NPC {id: int}           退回一半购价（S9.add_cash）→ 移出名册 → EVT_NPC_REMOVED
## 日终：监听 EVT_DAY_SETTLED → 扣 upkeep_per_day × 拥有数（S9.spend(..., true, "npc_upkeep")）。
## 白班：step 中按间隔选择 owned 中 visits_left>0 且未在光顾的 NPC，调用
##       S8_customer.request_spawn_for_npc(npc_id, "")；购买时若当前是白班会立即安排一次光顾（默认购买即可看到效果）。
##
## 纯数据模拟模块：不接触 Node / 时间 / 输入；随机数只用 world.rng.for_system("S11_npc")。

const Protocol = preload("res://src/core/protocol.gd")

const MODULE_ID := "S11_npc"
const S8_ID := "S8_customer"
const S9_ID := "S9_economy"
const S10_ID := "S10_day_cycle"

const DEFAULT_TYPE := "shopper"
const DEFAULT_NPC := {
	"id": "shopper",
	"name": "会员顾客",
	"category": "customer",
	"cost": 60,
	"cost_growth": 10,
	"upkeep_per_day": 2,
	"visits_per_day": 2,
	"max_owned": 12,
	"prefab": "res://src/prefabs/retail/npc_shopper.tscn",
}
const JITTER_MIN := 0.85
const JITTER_MAX := 1.15
const RETRY_TICKS := 10
const SAVE_VERSION := 1

var _world = null
var _npcs: Dictionary = {}
var _catalog_order: Array[String] = []

# ---- 持久状态 ----
var _owned: Array[Dictionary] = []
var _next_id: int = 1
var _last_day: int = -1
var _last_phase: int = -1
var _spawn_timer: float = -1.0
var _visit_cursor: int = 0
var _upkeep_paid_total: int = 0
var _upkeep_days_settled: int = 0

# ---- 事件扫描游标（与 S6 相同模式）----
var _events_ref = null
var _event_cursor: int = 0

func module_id() -> String:
	return MODULE_ID

# ============================================================================
# 生命周期
# ============================================================================

func setup(world) -> void:
	_world = world
	_load_catalog()
	_owned.clear()
	_next_id = 1
	_last_day = -1
	_last_phase = -1
	_spawn_timer = -1.0
	_visit_cursor = 0
	_upkeep_paid_total = 0
	_upkeep_days_settled = 0
	_mark_events_seen()

func step(_tick: int) -> void:
	if _world == null:
		return
	_poll_events()
	var phase := _current_phase()
	var day := _current_day()
	if _last_phase == -1:
		_last_phase = phase
		_last_day = day
		if phase == Protocol.PHASE_DAY:
			_reset_daily_visits(day)
	elif phase != _last_phase or day != _last_day:
		if phase == Protocol.PHASE_DAY:
			_reset_daily_visits(day)
		_last_phase = phase
		_last_day = day
	if phase == Protocol.PHASE_DAY:
		_update_visits()
	else:
		_spawn_timer = -1.0

func handle_command(type: StringName, payload: Dictionary) -> bool:
	match type:
		Protocol.CMD_BUY_NPC:
			return _handle_buy(payload)
		Protocol.CMD_REMOVE_NPC:
			return _handle_remove(payload)
	return false

# ============================================================================
# 查询 API
# ============================================================================

func get_npc_def(type: String) -> Dictionary:
	return (_npcs.get(type, {}) as Dictionary).duplicate(true)

## 目录（含每种当前拥有数/下次购买价，供 UI 使用）。
func get_catalog() -> Array:
	var out: Array = []
	for tid in _catalog_order:
		if not _npcs.has(tid):
			continue
		var d: Dictionary = _npcs[tid]
		out.append({
			"id": tid,
			"name": String(d.get("name", tid)),
			"category": String(d.get("category", "customer")),
			"cost": get_buy_cost(tid),
			"base_cost": int(d.get("cost", 0)),
			"upkeep_per_day": int(d.get("upkeep_per_day", 0)),
			"visits_per_day": int(d.get("visits_per_day", 1)),
			"max_owned": int(d.get("max_owned", 0)),
			"owned": get_owned_count(tid),
			"prefab": String(d.get("prefab", "")),
		})
	return out

func get_owned_npcs() -> Array:
	return _owned.duplicate(true)

func get_owned_count(type: String = "") -> int:
	if type == "":
		return _owned.size()
	var n := 0
	for rec in _owned:
		if String(rec.get("type", "")) == type:
			n += 1
	return n

## 下一次购买某类型 NPC 的价格（基础价 + 每拥有 1 个加 growth）。
func get_buy_cost(type: String = DEFAULT_TYPE) -> int:
	if not _npcs.has(type):
		return -1
	var d: Dictionary = _npcs[type]
	var base := maxi(0, int(d.get("cost", 0)))
	var growth := maxi(0, int(d.get("cost_growth", 0)))
	return base + growth * get_owned_count(type)

func get_total_upkeep() -> int:
	var total := 0
	for rec in _owned:
		var d: Dictionary = _npcs.get(String(rec.get("type", "")), {})
		total += maxi(0, int(d.get("upkeep_per_day", 0)))
	return total

func get_upkeep_paid_total() -> int:
	return _upkeep_paid_total

func get_upkeep_days_settled() -> int:
	return _upkeep_days_settled

## 当前正在光顾（已请求 S8 生成且尚未离开）的 NPC 数。
func get_visiting_count() -> int:
	var n := 0
	for rec in _owned:
		if bool(rec.get("visiting", false)):
			n += 1
	return n

# ============================================================================
# 命令
# ============================================================================

func _handle_buy(payload: Dictionary) -> bool:
	var type := String(payload.get("type", DEFAULT_TYPE))
	if type == "":
		type = DEFAULT_TYPE
	if not _npcs.has(type):
		_reject(Protocol.CMD_BUY_NPC, "unknown_npc", payload)
		return true
	var def: Dictionary = _npcs[type]
	var max_owned := maxi(0, int(def.get("max_owned", 0)))
	if max_owned > 0 and get_owned_count(type) >= max_owned:
		_reject(Protocol.CMD_BUY_NPC, "max_owned", payload)
		return true
	var cost := get_buy_cost(type)
	var econ = _get_system(S9_ID)
	if econ != null and econ.has_method("spend"):
		var paid = econ.spend(cost, false, "npc")
		if not bool(paid):
			_reject(Protocol.CMD_BUY_NPC, "no_cash", payload)
			return true
	var rec := {
		"id": _next_id,
		"type": type,
		"paid": cost,
		"visits_left": maxi(0, int(def.get("visits_per_day", 1))),
		"visiting": false,
		"purchased_day": _current_day(),
	}
	_next_id += 1
	_owned.append(rec)
	_emit(Protocol.EVT_NPC_BOUGHT, {"id": int(rec["id"]), "type": type, "cost": cost})
	# 白班期间购买成功后立即安排一次光顾（默认购买即可看到 NPC 出现）；夜晚则等白天再光顾。
	if _current_phase() == Protocol.PHASE_DAY:
		if _try_spawn_visit(rec):
			rec["visits_left"] = maxi(0, int(rec["visits_left"]) - 1)
	return true

func _handle_remove(payload: Dictionary) -> bool:
	if not payload.has("id"):
		return false
	var raw_id = payload.get("id")
	if not _is_num(raw_id):
		return false
	var id := int(raw_id)
	for i in range(_owned.size() - 1, -1, -1):
		var rec: Dictionary = _owned[i]
		if int(rec.get("id", -1)) != id:
			continue
		var refund := int(int(rec.get("paid", 0)) * 0.5)
		_owned.remove_at(i)
		if refund > 0:
			var econ = _get_system(S9_ID)
			if econ != null and econ.has_method("add_cash"):
				econ.add_cash(refund)
		_emit(Protocol.EVT_NPC_REMOVED, {"id": id, "type": String(rec.get("type", "")), "refund": refund})
		return true
	_reject(Protocol.CMD_REMOVE_NPC, "not_found", payload)
	return true

# ============================================================================
# 光顾调度
# ============================================================================

func _reset_daily_visits(day_arg: int = -1) -> void:
	for rec in _owned:
		# 当天刚买、已经立即安排过一次光顾的 NPC 不在首次初始化时重置剩余次数
		if day_arg > 0 and int(rec.get("purchased_day", -1)) == day_arg:
			continue
		var d: Dictionary = _npcs.get(String(rec.get("type", "")), {})
		rec["visits_left"] = maxi(0, int(d.get("visits_per_day", 1)))
	_spawn_timer = -1.0

func _update_visits() -> void:
	if _owned.is_empty():
		return
	var total_left := 0
	var total_planned := 0
	for rec in _owned:
		total_left += int(rec.get("visits_left", 0))
		var d: Dictionary = _npcs.get(String(rec.get("type", "")), {})
		total_planned += maxi(0, int(d.get("visits_per_day", 1)))
	if total_left <= 0 or total_planned <= 0:
		return
	var day_ticks := _day_ticks()
	var interval := float(day_ticks) / float(total_planned)
	if _spawn_timer < 0.0:
		_spawn_timer = interval * _rng().randf_range(JITTER_MIN, JITTER_MAX)
		return
	_spawn_timer -= 1.0
	if _spawn_timer > 0.0:
		return
	var count := _owned.size()
	for attempt in count:
		var idx := (_visit_cursor + attempt) % count
		var rec: Dictionary = _owned[idx]
		if int(rec.get("visits_left", 0)) <= 0 or bool(rec.get("visiting", false)):
			continue
		if _try_spawn_visit(rec):
			rec["visits_left"] = maxi(0, int(rec["visits_left"]) - 1)
			_visit_cursor = (idx + 1) % count
			_spawn_timer = interval * _rng().randf_range(JITTER_MIN, JITTER_MAX)
		else:
			_spawn_timer = float(RETRY_TICKS)
		return
	_spawn_timer = float(RETRY_TICKS)

func _try_spawn_visit(rec: Dictionary) -> bool:
	if bool(rec.get("visiting", false)):
		return false
	var ok := false
	# 优先交给 S12 行为树 AI NPC 控制；没有 S12 时退回 S8 普通顾客生成接口
	var s12 = _get_system("S12_ai_npc")
	if s12 != null and s12.has_method("request_spawn_visit"):
		ok = bool(s12.request_spawn_visit(int(rec.get("id", 0))))
	else:
		var s8 = _get_system(S8_ID)
		if s8 != null and s8.has_method("request_spawn_for_npc"):
			ok = bool(s8.request_spawn_for_npc(int(rec.get("id", 0)), ""))
	if not ok:
		return false
	rec["visiting"] = true
	_emit(Protocol.EVT_NPC_VISIT, {"npc_id": int(rec.get("id", 0)), "type": String(rec.get("type", ""))})
	return true

# ============================================================================
# 事件扫描：顾客离开 / 日终维护费
# ============================================================================

func _mark_events_seen() -> void:
	_events_ref = null
	_event_cursor = 0
	if _world == null:
		return
	var q = _world.get("events")
	if q == null:
		return
	var items = q.get("_items")
	if items is Array:
		_events_ref = items
		_event_cursor = items.size()

func _poll_events() -> void:
	if _world == null:
		return
	var q = _world.get("events")
	if q == null:
		return
	var items = q.get("_items")
	if not (items is Array):
		return
	if not is_same(items, _events_ref):
		_events_ref = items
		_event_cursor = 0
	elif _event_cursor > items.size():
		_event_cursor = 0
	while _event_cursor < items.size():
		var ev = items[_event_cursor]
		_event_cursor += 1
		if not (ev is Dictionary):
			continue
		var et = ev.get("type", null)
		var payload = ev.get("payload", {})
		if et == Protocol.EVT_CUSTOMER_LEFT and payload is Dictionary:
			var nid = (payload as Dictionary).get("npc_id", 0)
			if _is_num(nid) and int(nid) > 0:
				_on_npc_customer_left(int(nid))
		elif et == Protocol.EVT_DAY_SETTLED:
			_on_day_settled()

func _on_npc_customer_left(npc_id: int) -> void:
	for rec in _owned:
		if int(rec.get("id", -1)) == npc_id:
			rec["visiting"] = false
			return

func _on_day_settled() -> void:
	var bill := get_total_upkeep()
	if bill <= 0:
		return
	var econ = _get_system(S9_ID)
	if econ != null and econ.has_method("spend"):
		econ.spend(bill, true, "npc_upkeep")
	_upkeep_paid_total += bill
	_upkeep_days_settled += 1

# ============================================================================
# 存档
# ============================================================================

func to_dict() -> Dictionary:
	var arr: Array = []
	for rec in _owned:
		arr.append({
			"id": int(rec.get("id", 0)),
			"type": String(rec.get("type", "")),
			"paid": int(rec.get("paid", 0)),
			"visits_left": int(rec.get("visits_left", 0)),
			"visiting": bool(rec.get("visiting", false)),
			"purchased_day": int(rec.get("purchased_day", 1)),
		})
	return {
		"version": SAVE_VERSION,
		"next_id": _next_id,
		"owned": arr,
		"last_day": _last_day,
		"last_phase": _last_phase,
		"spawn_timer": _spawn_timer,
		"visit_cursor": _visit_cursor,
		"upkeep_paid_total": _upkeep_paid_total,
		"upkeep_days_settled": _upkeep_days_settled,
	}

func from_dict(d: Dictionary) -> bool:
	if not (d is Dictionary):
		return false
	if d.is_empty():
		return true
	if not d.has("owned") or not (d["owned"] is Array):
		return false
	var new_owned: Array[Dictionary] = []
	var seen: Dictionary = {}
	var max_id := 0
	for item in d["owned"]:
		if not (item is Dictionary):
			return false
		var it: Dictionary = item
		for req in ["id", "type"]:
			if not it.has(req):
				return false
		if not _is_num(it["id"]):
			return false
		var nid := int(it["id"])
		if nid <= 0 or seen.has(nid):
			return false
		seen[nid] = true
		if nid > max_id:
			max_id = nid
		var type := String(it["type"])
		if not _npcs.has(type):
			return false
		var paid := int(it.get("paid", 0))
		var visits_left := int(it.get("visits_left", 0))
		var visiting := bool(it.get("visiting", false))
		var purchased_day := int(it.get("purchased_day", 1))
		if paid < 0 or visits_left < 0 or purchased_day < 1:
			return false
		new_owned.append({
			"id": nid,
			"type": type,
			"paid": paid,
			"visits_left": visits_left,
			"visiting": visiting,
			"purchased_day": purchased_day,
		})
	var new_next := max_id + 1
	if d.has("next_id"):
		if not _is_num(d["next_id"]):
			return false
		new_next = maxi(new_next, int(d["next_id"]))
	# 全部校验通过后一次性提交
	_owned = new_owned
	_next_id = new_next
	_last_day = int(d.get("last_day", -1))
	_last_phase = int(d.get("last_phase", -1))
	_spawn_timer = float(d.get("spawn_timer", -1.0))
	_visit_cursor = int(d.get("visit_cursor", 0))
	_upkeep_paid_total = int(d.get("upkeep_paid_total", 0))
	_upkeep_days_settled = int(d.get("upkeep_days_settled", 0))
	_mark_events_seen()
	return true

# ============================================================================
# 内部工具
# ============================================================================

func _load_catalog() -> void:
	_npcs.clear()
	_catalog_order.clear()
	var raw = null
	if _world != null:
		var data = _world.get("data")
		if data != null and data.has_method("get_all_npcs"):
			raw = data.get_all_npcs()
	if raw is Dictionary and not (raw as Dictionary).is_empty():
		for k in (raw as Dictionary).keys():
			var e = raw[k]
			if not (e is Dictionary):
				continue
			var id := String((e as Dictionary).get("id", k))
			if id == "":
				continue
			_npcs[id] = _normalize_def(e, id)
			_catalog_order.append(id)
	if _npcs.is_empty():
		_npcs[DEFAULT_TYPE] = DEFAULT_NPC.duplicate(true)
		_catalog_order.append(DEFAULT_TYPE)
	_catalog_order.sort()

func _normalize_def(e: Dictionary, id: String) -> Dictionary:
	return {
		"id": id,
		"name": String(e.get("name", id)),
		"category": String(e.get("category", "customer")),
		"cost": maxi(0, int(e.get("cost", 0))),
		"cost_growth": maxi(0, int(e.get("cost_growth", 10))),
		"upkeep_per_day": maxi(0, int(e.get("upkeep_per_day", 0))),
		"visits_per_day": maxi(1, int(e.get("visits_per_day", 1))),
		"max_owned": maxi(0, int(e.get("max_owned", 12))),
		"prefab": String(e.get("prefab", "")),
	}

func _current_phase() -> int:
	var s10 = _get_system(S10_ID)
	if s10 != null and s10.has_method("get_phase"):
		var p = s10.get_phase()
		if _is_num(p):
			return int(p)
	return Protocol.PHASE_NIGHT

func _current_day() -> int:
	var s10 = _get_system(S10_ID)
	if s10 != null and s10.has_method("get_day"):
		var d = s10.get_day()
		if _is_num(d):
			return maxi(1, int(d))
	return 1

func _day_ticks() -> int:
	var s10 = _get_system(S10_ID)
	if s10 != null and s10.has_method("get_phase_ticks_total"):
		var t = s10.get_phase_ticks_total()
		if _is_num(t) and int(t) > 0:
			return int(t)
	return 6000

func _get_system(id: String):
	if _world == null or not _world.has_method("get_system"):
		return null
	return _world.get_system(id)

func _rng() -> RandomNumberGenerator:
	if _world != null and _world.get("rng") != null and _world.rng.has_method("for_system"):
		return _world.rng.for_system(MODULE_ID)
	return RandomNumberGenerator.new()

func _emit(type: StringName, payload: Dictionary) -> void:
	if _world == null:
		return
	var q = _world.get("events")
	if q != null and q.has_method("emit"):
		q.emit(type, payload)

func _reject(type: StringName, reason: String, payload: Dictionary) -> void:
	_emit(Protocol.EVT_COMMAND_REJECTED, {"type": type, "reason": reason, "payload": payload})

func _is_num(v) -> bool:
	return v is int or v is float
