extends "res://src/sim/system_base.gd"
## S12 AiNpc — 行为树驱动的 AI NPC：从入口生成到逛店/闲逛/收银/离开全程由行为树控制。
##
## 行为树（src/sim/ai/behavior_tree.gd）根节点为 Selector，按优先级：
##   1. 逛店 ShopFlow：shopping_left > 0 时挑选目标店铺并走过去购买
##      - 店铺评分依据环境：S7 店铺库存/容量/累计销量(sold)、S9 有效需求与售价、距离、随机偏好；
##        价格超过 NPC 心理价位（基础价 × price_tolerance）的店不选；已去过的店不重复选。
##   2. 闲逛 WanderFlow：shopping_left == 0 且随机得到的 wander_left > 0 时，随机挑一个可达可走格走过去。
##   3. 收银 CheckoutFlow：购物车非空且场内有收银设施时，走向收银格并请求 S7.request_checkout；
##      被占则等待，超时放弃收银直接离开。
##   4. 离开 LeaveFlow：逛完/耐心耗尽/无目标时，寻路到最近出口并销毁（发 EVT_CUSTOMER_LEFT）。
##   5. 兜底 Idle：无目标时把 leaving 置真，下一 tick 走离开。
##
## 生成：
##   - request_spawn_visit(npc_id) 供 S11_npc 购买的 NPC 光顾时调用（带 npc_id）；
##   - 白班也会按 S9 总需求自动生成环境 NPC（ambient，npc_id=0），可 set_ambient_enabled(false) 关闭。
## 路径：复用 S8_customer.find_path（BFS，含楼梯/电梯竖向边）与 get_spawn_points/get_exit_points。
## 纯模拟模块：不接触 Node / 时间 / 输入；随机数只用 world.rng.for_system("S12_ai_npc")。

const Protocol = preload("res://src/core/protocol.gd")
const BT = preload("res://src/sim/ai/behavior_tree.gd")

const MODULE_ID := "S12_ai_npc"
const S1_ID := "S1_grid"
const S7_ID := "S7_retail"
const S8_ID := "S8_customer"
const S9_ID := "S9_economy"
const S10_ID := "S10_day_cycle"

const SPEED_CELLS_PER_SEC := 2.0
const DEFAULT_TICK_RATE := 10
const MAX_NPCS := 64
const MAX_SPAWNS_PER_TICK := 4
const MAX_SHOPPING := 3
const CHECKOUT_WAIT_LIMIT := 80
## 到达店铺门口后站着挑选商品的时长（tick，10Hz）：1.4–3.0 秒
const BROWSE_TICKS_MIN := 14
const BROWSE_TICKS_MAX := 30
const JITTER_MIN := 0.85
const JITTER_MAX := 1.15
const AMBIENT_FIRST_MIN := 0.45
const AMBIENT_FIRST_MAX := 0.95
## 自动环境 NPC 生成速率倍率（相对“白班 tick 数 / 总需求”的基准间隔；balance.json 的
## npc_ambient_spawn_rate_mult 可覆盖，默认 24 倍 → 默认布局约每 1.3–1.8 秒一个，第一个约 0.7–1.5 秒）
const DEFAULT_AMBIENT_RATE_MULT := 24.0
const RETRY_TICKS := 5
const SAVE_VERSION := 1

var _world = null
var _npcs: Array[Dictionary] = []
var _next_id: int = 1
var _ambient_enabled: bool = false
var _spawn_timer: float = -1.0
var _last_day: int = -1
var _last_phase: int = -1
var _tick_rate: int = DEFAULT_TICK_RATE
var _ambient_rate_mult: float = DEFAULT_AMBIENT_RATE_MULT
var _root = null

func module_id() -> String:
	return MODULE_ID

# ============================================================================
# 生命周期
# ============================================================================

func setup(world) -> void:
	_world = world
	_npcs.clear()
	_next_id = 1
	_ambient_enabled = false
	_spawn_timer = -1.0
	_last_day = -1
	_last_phase = -1
	_tick_rate = DEFAULT_TICK_RATE
	_ambient_rate_mult = DEFAULT_AMBIENT_RATE_MULT
	if world != null:
		var data = world.get("data")
		if data != null and data.has_method("get_balance"):
			var bal = data.get_balance()
			if bal is Dictionary and not (bal as Dictionary).is_empty():
				_tick_rate = maxi(1, int((bal as Dictionary).get("tick_rate", DEFAULT_TICK_RATE)))
				var rm = (bal as Dictionary).get("npc_ambient_spawn_rate_mult", DEFAULT_AMBIENT_RATE_MULT)
				if rm is int or rm is float:
					_ambient_rate_mult = clampf(float(rm), 0.1, 200.0)
	_build_tree_from_data()

func step(_tick: int) -> void:
	if _world == null or _root == null:
		return
	var phase := _current_phase()
	var day := _current_day()
	if _last_phase == -1:
		_last_phase = phase
		_last_day = day
	elif phase != _last_phase or day != _last_day:
		if phase == Protocol.PHASE_DAY:
			_spawn_timer = -1.0
		_last_phase = phase
		_last_day = day
	if phase != Protocol.PHASE_DAY:
		if not _npcs.is_empty():
			_evict_all()
		_spawn_timer = -1.0
		return
	_update_ambient_spawn()
	for i in range(_npcs.size() - 1, -1, -1):
		var n: Dictionary = _npcs[i]
		if bool(n.get("_dead", false)):
			_npcs.remove_at(i)
			continue
		n["ticks_alive"] = int(n.get("ticks_alive", 0)) + 1
		_root.tick({"npc": n})
		if bool(n.get("_dead", false)):
			_npcs.remove_at(i)

func handle_command(_type: StringName, _payload: Dictionary) -> bool:
	return false

# ============================================================================
# 行为树
# ============================================================================

## 从 src/data/ai_npc_bt.json 读取行为树配置构建节点；缺失/非法时退回内置默认树。
func _build_tree_from_data() -> void:
	var cfg = null
	if _world != null:
		var data = _world.get("data")
		if data != null and data.has_method("get_ai_npc_bt"):
			cfg = data.get_ai_npc_bt()
	var built = _build_tree_from_config(cfg)
	if built != null:
		_root = built
		return
	_root = _build_default_tree()

func _build_tree_from_config(cfg) -> Variant:
	if not (cfg is Dictionary) or (cfg as Dictionary).is_empty():
		return null
	var root_cfg = (cfg as Dictionary).get("root", cfg)
	var node = _build_node_from_config(root_cfg)
	return node

func _build_node_from_config(node_cfg) -> Variant:
	if not (node_cfg is Dictionary):
		return null
	var d: Dictionary = node_cfg
	var type := String(d.get("type", "")).to_lower()
	var nm := String(d.get("name", ""))
	match type:
		"selector", "sequence", "inverter":
			var kids_cfg = d.get("children", [])
			if type == "inverter":
				var child_cfg = d.get("child", null)
				if child_cfg == null and kids_cfg is Array and (kids_cfg as Array).size() >= 1:
					child_cfg = (kids_cfg as Array)[0]
				var child_node = _build_node_from_config(child_cfg)
				if child_node == null:
					return null
				var inv = BT.Inverter.new(child_node)
				inv.node_name = nm
				return inv
			if not (kids_cfg is Array):
				return null
			var children: Array = []
			for kc in kids_cfg:
				var cn = _build_node_from_config(kc)
				if cn == null:
					return null
				children.append(cn)
			if type == "selector":
				var sel = BT.Selector.new(children)
				sel.node_name = nm
				return sel
			var seq = BT.Sequence.new(children)
			seq.node_name = nm
			return seq
		"condition":
			var cid := String(d.get("id", ""))
			if cid == "":
				return null
			var method := "_cond_" + cid
			if not has_method(method):
				push_warning("[S12_ai_npc] 行为树配置引用了未知条件: %s" % cid)
				return null
			var cond = BT.Condition.new(Callable(self, method))
			cond.node_name = ("%s [%s]" % [nm, cid]) if nm != "" else cid
			return cond
		"action":
			var aid := String(d.get("id", ""))
			if aid == "":
				return null
			var amethod := "_act_" + aid
			if not has_method(amethod):
				push_warning("[S12_ai_npc] 行为树配置引用了未知动作: %s" % aid)
				return null
			var act = BT.Action.new(Callable(self, amethod))
			act.node_name = ("%s [%s]" % [nm, aid]) if nm != "" else aid
			return act
	push_warning("[S12_ai_npc] 行为树配置未知节点类型: %s" % type)
	return null

## 行为树文本结构（调试/测试用）。
func get_behavior_tree_text() -> String:
	if _root == null:
		return ""
	return String(_root.describe())

## 内置默认行为树（ai_npc_bt.json 缺失/非法时的回退，结构与配置文件一致）。
func _build_default_tree():
	var shop_flow = BT.Sequence.new([
		BT.Condition.new(Callable(self, "_cond_wants_shop")),
		BT.Selector.new([
			BT.Sequence.new([
				BT.Condition.new(Callable(self, "_cond_has_shop_target")),
				BT.Action.new(Callable(self, "_act_move_to_shop")),
			]),
			BT.Sequence.new([
				BT.Action.new(Callable(self, "_act_pick_shop")),
				BT.Action.new(Callable(self, "_act_move_to_shop")),
			]),
		]),
	])
	var wander_flow = BT.Sequence.new([
		BT.Condition.new(Callable(self, "_cond_wants_wander")),
		BT.Selector.new([
			BT.Sequence.new([
				BT.Condition.new(Callable(self, "_cond_has_wander_target")),
				BT.Action.new(Callable(self, "_act_move_to_wander")),
			]),
			BT.Sequence.new([
				BT.Action.new(Callable(self, "_act_pick_wander")),
				BT.Action.new(Callable(self, "_act_move_to_wander")),
			]),
		]),
	])
	var checkout_flow = BT.Sequence.new([
		BT.Condition.new(Callable(self, "_cond_needs_checkout")),
		BT.Selector.new([
			BT.Sequence.new([
				BT.Condition.new(Callable(self, "_cond_has_checkout_target")),
				BT.Action.new(Callable(self, "_act_move_to_checkout")),
			]),
			BT.Sequence.new([
				BT.Action.new(Callable(self, "_act_ensure_checkout_target")),
				BT.Action.new(Callable(self, "_act_move_to_checkout")),
			]),
		]),
	])
	var leave_flow = BT.Sequence.new([
		BT.Condition.new(Callable(self, "_cond_should_leave")),
		BT.Action.new(Callable(self, "_act_leave")),
	])
	return BT.Selector.new([
		shop_flow,
		wander_flow,
		checkout_flow,
		leave_flow,
		BT.Action.new(Callable(self, "_act_idle")),
	])

# ---- 条件 ----

func _cond_wants_shop(ctx: Dictionary) -> bool:
	var n: Dictionary = ctx["npc"]
	if bool(n.get("leaving", false)):
		return false
	if int(n.get("ticks_alive", 0)) >= int(n.get("patience", 400)):
		return false
	return int(n.get("shopping_left", 0)) > 0

func _cond_wants_wander(ctx: Dictionary) -> bool:
	var n: Dictionary = ctx["npc"]
	if bool(n.get("leaving", false)):
		return false
	if int(n.get("ticks_alive", 0)) >= int(n.get("patience", 400)):
		return false
	if int(n.get("shopping_left", 0)) > 0:
		return false
	return int(n.get("wander_left", 0)) > 0

func _cond_has_shop_target(ctx: Dictionary) -> bool:
	var n: Dictionary = ctx["npc"]
	if String(n.get("target_kind", "")) != "shop":
		return false
	var s7 = _get_system(S7_ID)
	if s7 == null or not s7.has_method("get_shop_state"):
		return false
	var sf := int(n.get("target_shop_floor", -1))
	var sc: Vector2i = n.get("target_shop_cell", Vector2i(-1, -1))
	var st = s7.get_shop_state(sf, sc)
	if not (st is Dictionary) or (st as Dictionary).is_empty():
		_clear_target(n)
		return false
	var stock: Dictionary = (st as Dictionary).get("stock", {})
	var item := String(n.get("target_item", ""))
	if int(stock.get(item, 0)) <= 0:
		_clear_target(n)
		return false
	return true

func _cond_has_wander_target(ctx: Dictionary) -> bool:
	return String((ctx["npc"] as Dictionary).get("target_kind", "")) == "wander"

func _cond_needs_checkout(ctx: Dictionary) -> bool:
	var n: Dictionary = ctx["npc"]
	if bool(n.get("leaving", false)) or bool(n.get("checked_out", false)) or bool(n.get("skip_checkout", false)):
		return false
	if (n.get("cart", []) as Array).is_empty():
		return false
	var s7 = _get_system(S7_ID)
	if s7 == null or not s7.has_method("get_checkout_list"):
		return false
	return not (s7.get_checkout_list() as Array).is_empty()

func _cond_has_checkout_target(ctx: Dictionary) -> bool:
	return String((ctx["npc"] as Dictionary).get("target_kind", "")) == "checkout"

func _cond_should_leave(ctx: Dictionary) -> bool:
	var n: Dictionary = ctx["npc"]
	if bool(n.get("leaving", false)):
		return true
	if int(n.get("ticks_alive", 0)) >= int(n.get("patience", 400)):
		return true
	if int(n.get("shopping_left", 0)) <= 0 and int(n.get("wander_left", 0)) <= 0:
		if String(n.get("target_kind", "")) == "":
			return true
	return false

# ---- 逛店 ----

func _act_pick_shop(ctx: Dictionary) -> int:
	var n: Dictionary = ctx["npc"]
	var s7 = _get_system(S7_ID)
	var s8 = _get_system(S8_ID)
	var s9 = _get_system(S9_ID)
	if s7 == null or not s7.has_method("get_shop_list") or s8 == null or not s8.has_method("find_path"):
		n["shopping_left"] = 0
		return BT.FAILURE
	var shops: Array = s7.get_shop_list()
	var visited: Array = n.get("visited_shops", [])
	var wants: Array = n.get("want_types", [])
	var tol := float(n.get("price_tolerance", 1.2))
	var candidates: Array = []
	for sh in shops:
		if not (sh is Dictionary):
			continue
		var sd: Dictionary = sh
		var sf := int(sd.get("floor", 0))
		var sc: Vector2i = sd.get("cell", Vector2i.ZERO)
		var key := Vector3i(sf, sc.x, sc.y)
		if visited.has(key):
			continue
		var stock: Dictionary = sd.get("stock", {})
		if stock.is_empty():
			continue
		var best_item := ""
		var best_score := -1.0
		for item_key in stock.keys():
			var it := String(item_key)
			var cnt := int(stock[item_key])
			if cnt <= 0:
				continue
			var base_price := _base_price(it)
			var price := base_price
			if s9 != null and s9.has_method("get_price"):
				var pr = s9.get_price(it)
				if pr is int or pr is float:
					price = int(pr)
			if base_price > 0 and float(price) > float(base_price) * tol + 0.001:
				continue
			var demand := 1.0
			if s9 != null and s9.has_method("get_effective_demand"):
				var dv = s9.get_effective_demand(it)
				if dv is int or dv is float:
					demand = maxf(0.1, float(dv))
			var want_bonus := 1.6 if wants.has(it) else 0.7
			var price_factor := clampf(float(base_price) / float(maxi(1, price)), 0.3, 1.8)
			var cap := maxi(1, int(sd.get("capacity", 1)))
			var stock_factor := 0.5 + clampf(float(cnt) / float(cap), 0.0, 1.0) * 0.8
			var sold := int(sd.get("sold", 0))
			var popularity := 1.0 + minf(1.0, float(sold) / 20.0) * 0.4
			var dist := absi(sf - int(n["floor"])) * 12 + absi(sc.x - (n["cell"] as Vector2i).x) + absi(sc.y - (n["cell"] as Vector2i).y)
			var distance_factor := 1.0 / (1.0 + float(dist) * 0.02)
			var score := demand * want_bonus * price_factor * stock_factor * popularity * distance_factor * _rng().randf_range(0.7, 1.3)
			if score > best_score:
				best_score = score
				best_item = it
		if best_item == "":
			continue
		candidates.append({"shop": sd, "item": best_item, "score": best_score})
	candidates.sort_custom(Callable(self, "_candidate_score_desc"))
	for cand in candidates:
		var c: Dictionary = cand
		var sh2: Dictionary = c["shop"]
		var sf2 := int(sh2.get("floor", 0))
		var sc2: Vector2i = sh2.get("cell", Vector2i.ZERO)
		var approach := _pick_shop_approach(sf2, sc2, int(n["floor"]), n["cell"])
		if approach.x < 0:
			continue
		var path: Array = []
		if not (sf2 == int(n["floor"]) and approach == n["cell"]):
			path = s8.find_path(int(n["floor"]), n["cell"], sf2, approach)
			if path.is_empty():
				continue
		n["target_kind"] = "shop"
		n["target_shop_floor"] = sf2
		n["target_shop_cell"] = sc2
		n["target_item"] = String(c["item"])
		n["target_floor"] = sf2
		n["target_cell"] = approach
		n["path"] = path
		n["path_idx"] = 0
		n["pos_milli"] = 0
		n["to_floor"] = int(n["floor"])
		n["to_cell"] = n["cell"]
		n["path_broken"] = false
		n["browse_left"] = -1
		n["state"] = "shop"
		return BT.SUCCESS
	n["shopping_left"] = 0
	return BT.FAILURE

func _candidate_score_desc(a, b) -> bool:
	return float((a as Dictionary).get("score", 0.0)) > float((b as Dictionary).get("score", 0.0))

func _pick_shop_approach(shop_floor: int, shop_cell: Vector2i, npc_floor: int, npc_cell: Vector2i) -> Vector2i:
	var s8 = _get_system(S8_ID)
	if s8 == null or not s8.has_method("is_cell_walkable"):
		return Vector2i(-1, -1)
	var best := Vector2i(-1, -1)
	var best_d := 1.0e9
	for d in 4:
		var nb: Vector2i = shop_cell + Protocol.DIR_VECTORS[d]
		if not bool(s8.is_cell_walkable(shop_floor, nb)):
			continue
		var dist := absi(shop_floor - npc_floor) * 12 + absi(nb.x - npc_cell.x) + absi(nb.y - npc_cell.y)
		if float(dist) < best_d:
			best_d = float(dist)
			best = nb
	return best

func _act_move_to_shop(ctx: Dictionary) -> int:
	var n: Dictionary = ctx["npc"]
	if String(n.get("target_kind", "")) != "shop":
		return BT.FAILURE
	var at_target: bool = int(n["floor"]) == int(n["target_floor"]) and (n["cell"] as Vector2i) == (n["target_cell"] as Vector2i) and int(n.get("pos_milli", 0)) <= 0
	if not at_target:
		var arrived := _move_along_path(n, _step_milli())
		if bool(n.get("path_broken", false)):
			_clear_target(n)
			return BT.FAILURE
		if not arrived:
			return BT.RUNNING
		# 刚走到店铺门口：站定挑选商品（停留 BROWSE_TICKS_MIN..MAX 个 tick），不立刻购买
		n["to_floor"] = int(n["floor"])
		n["to_cell"] = n["cell"]
		n["pos_milli"] = 0
		n["browse_left"] = BROWSE_TICKS_MIN + _rng().randi_range(0, BROWSE_TICKS_MAX - BROWSE_TICKS_MIN)
		n["state"] = "browse"
		return BT.RUNNING
	# 已站在店门口：还没开始挑选（如读档/直接落点）则先开始计时
	if int(n.get("browse_left", -1)) < 0:
		n["browse_left"] = BROWSE_TICKS_MIN + _rng().randi_range(0, BROWSE_TICKS_MAX - BROWSE_TICKS_MIN)
		n["state"] = "browse"
		return BT.RUNNING
	if int(n.get("browse_left", 0)) > 0:
		n["browse_left"] = int(n["browse_left"]) - 1
		n["state"] = "browse"
		if int(n["browse_left"]) > 0:
			return BT.RUNNING
	return _finish_shop_visit(n)

func _finish_shop_visit(n: Dictionary) -> int:
	var sf := int(n.get("target_shop_floor", -1))
	var sc: Vector2i = n.get("target_shop_cell", Vector2i(-1, -1))
	var item := String(n.get("target_item", ""))
	var key := Vector3i(sf, sc.x, sc.y)
	var visited: Array = n.get("visited_shops", [])
	if not visited.has(key):
		visited.append(key)
	n["visited_shops"] = visited
	var s7 = _get_system(S7_ID)
	if s7 != null and s7.has_method("try_sell_shop") and item != "":
		var res = s7.try_sell_shop(sf, sc, item)
		if res is Dictionary and bool((res as Dictionary).get("ok", false)):
			var cart: Array = n.get("cart", [])
			cart.append(item)
			n["cart"] = cart
			n["checked_out"] = false
			n["bought_count"] = int(n.get("bought_count", 0)) + 1
	n["shopping_left"] = maxi(0, int(n.get("shopping_left", 0)) - 1)
	_clear_target(n)
	n["browse_left"] = -1
	n["state"] = "walk"
	return BT.SUCCESS

# ---- 闲逛 ----

func _act_pick_wander(ctx: Dictionary) -> int:
	var n: Dictionary = ctx["npc"]
	var s8 = _get_system(S8_ID)
	var s1 = _get_system(S1_ID)
	if s8 == null or not s8.has_method("find_path") or s1 == null or not s1.has_method("get_floor_size"):
		n["wander_left"] = 0
		return BT.FAILURE
	var f := int(n["floor"])
	var sz: Vector2i = s1.get_floor_size(f)
	if sz.x <= 0 or sz.y <= 0:
		n["wander_left"] = 0
		return BT.FAILURE
	var cell: Vector2i = n["cell"]
	for _try in 24:
		var nx := clampi(cell.x + _rng().randi_range(-14, 14), 0, sz.x - 1)
		var ny := clampi(cell.y + _rng().randi_range(-14, 14), 0, sz.y - 1)
		var target := Vector2i(nx, ny)
		if target == cell:
			continue
		if not bool(s8.is_cell_walkable(f, target)):
			continue
		var path: Array = s8.find_path(f, cell, f, target)
		if path.is_empty():
			continue
		n["target_kind"] = "wander"
		n["target_floor"] = f
		n["target_cell"] = target
		n["path"] = path
		n["path_idx"] = 0
		n["pos_milli"] = 0
		n["to_floor"] = f
		n["to_cell"] = cell
		n["path_broken"] = false
		n["state"] = "wander"
		return BT.SUCCESS
	n["wander_left"] = 0
	return BT.FAILURE

func _act_move_to_wander(ctx: Dictionary) -> int:
	var n: Dictionary = ctx["npc"]
	if String(n.get("target_kind", "")) != "wander":
		return BT.FAILURE
	var at_target: bool = int(n["floor"]) == int(n["target_floor"]) and (n["cell"] as Vector2i) == (n["target_cell"] as Vector2i) and int(n.get("pos_milli", 0)) <= 0
	if not at_target:
		var arrived := _move_along_path(n, _step_milli())
		if bool(n.get("path_broken", false)):
			_clear_target(n)
			n["wander_left"] = maxi(0, int(n.get("wander_left", 0)) - 1)
			return BT.FAILURE
		if not arrived:
			return BT.RUNNING
	n["wander_left"] = maxi(0, int(n.get("wander_left", 0)) - 1)
	_clear_target(n)
	n["state"] = "walk"
	return BT.SUCCESS

# ---- 收银 ----

func _act_ensure_checkout_target(ctx: Dictionary) -> int:
	var n: Dictionary = ctx["npc"]
	var s7 = _get_system(S7_ID)
	var s8 = _get_system(S8_ID)
	if s7 == null or not s7.has_method("get_checkout_list") or s8 == null or not s8.has_method("find_path"):
		n["skip_checkout"] = true
		return BT.FAILURE
	var list: Array = s7.get_checkout_list()
	var best: Dictionary = {}
	var best_d := 1.0e9
	for e in list:
		if not (e is Dictionary):
			continue
		var ed: Dictionary = e
		var ef := int(ed.get("floor", 0))
		var ec: Vector2i = ed.get("cell", Vector2i.ZERO)
		var dist := absi(ef - int(n["floor"])) * 12 + absi(ec.x - (n["cell"] as Vector2i).x) + absi(ec.y - (n["cell"] as Vector2i).y)
		if bool(ed.get("busy", false)):
			dist += 6
		if float(dist) < best_d:
			best_d = float(dist)
			best = {"floor": ef, "cell": ec}
	if best.is_empty():
		n["skip_checkout"] = true
		return BT.FAILURE
	var cf := int(best["floor"])
	var cc: Vector2i = best["cell"]
	var path: Array = []
	if not (cf == int(n["floor"]) and cc == n["cell"]):
		path = s8.find_path(int(n["floor"]), n["cell"], cf, cc)
		if path.is_empty():
			n["skip_checkout"] = true
			return BT.FAILURE
	n["target_kind"] = "checkout"
	n["target_floor"] = cf
	n["target_cell"] = cc
	n["path"] = path
	n["path_idx"] = 0
	n["pos_milli"] = 0
	n["to_floor"] = int(n["floor"])
	n["to_cell"] = n["cell"]
	n["path_broken"] = false
	n["state"] = "checkout"
	return BT.SUCCESS

func _act_move_to_checkout(ctx: Dictionary) -> int:
	var n: Dictionary = ctx["npc"]
	if String(n.get("target_kind", "")) != "checkout":
		return BT.FAILURE
	var at_target: bool = int(n["floor"]) == int(n["target_floor"]) and (n["cell"] as Vector2i) == (n["target_cell"] as Vector2i) and int(n.get("pos_milli", 0)) <= 0
	if not at_target:
		var arrived := _move_along_path(n, _step_milli())
		if bool(n.get("path_broken", false)):
			_clear_target(n)
			n["skip_checkout"] = true
			return BT.FAILURE
		if not arrived:
			return BT.RUNNING
	var s7 = _get_system(S7_ID)
	if s7 != null and s7.has_method("request_checkout"):
		if bool(s7.request_checkout(int(n["floor"]), n["cell"])):
			n["checked_out"] = true
			n["checkout_wait"] = 0
			_clear_target(n)
			n["state"] = "walk"
			return BT.SUCCESS
	n["checkout_wait"] = int(n.get("checkout_wait", 0)) + 1
	if int(n["checkout_wait"]) >= CHECKOUT_WAIT_LIMIT:
		n["leaving"] = true
		n["skip_checkout"] = true
		_clear_target(n)
		return BT.SUCCESS
	return BT.RUNNING

# ---- 离开 ----

func _act_leave(ctx: Dictionary) -> int:
	var n: Dictionary = ctx["npc"]
	if String(n.get("target_kind", "")) != "exit":
		if not _pick_exit_target(n):
			_despawn(n, "no_route")
			return BT.SUCCESS
	var at_exit: bool = int(n["floor"]) == int(n["target_floor"]) and (n["cell"] as Vector2i) == (n["target_cell"] as Vector2i) and int(n.get("pos_milli", 0)) <= 0
	if not at_exit:
		var arrived := _move_along_path(n, _step_milli())
		if bool(n.get("path_broken", false)):
			_clear_target(n)
			if not _pick_exit_target(n):
				_despawn(n, "no_route")
				return BT.SUCCESS
			return BT.RUNNING
		if not arrived:
			return BT.RUNNING
	_despawn(n, "bought" if not (n.get("cart", []) as Array).is_empty() else "no_route")
	return BT.SUCCESS

func _pick_exit_target(n: Dictionary) -> bool:
	var s8 = _get_system(S8_ID)
	if s8 == null or not s8.has_method("get_exit_points") or not s8.has_method("find_path"):
		return false
	var exits: Array = s8.get_exit_points()
	if exits.is_empty():
		return false
	var ranked: Array = []
	for e in exits:
		if not (e is Dictionary):
			continue
		var ed: Dictionary = e
		var ef := int(ed.get("floor", 0))
		var ec: Vector2i = ed.get("cell", Vector2i.ZERO)
		var dist := absi(ef - int(n["floor"])) * 12 + absi(ec.x - (n["cell"] as Vector2i).x) + absi(ec.y - (n["cell"] as Vector2i).y)
		ranked.append({"floor": ef, "cell": ec, "dist": dist})
	ranked.sort_custom(Callable(self, "_exit_dist_asc"))
	for e2 in ranked:
		var ed2: Dictionary = e2
		var ef2 := int(ed2["floor"])
		var ec2: Vector2i = ed2["cell"]
		var path: Array = []
		if not (ef2 == int(n["floor"]) and ec2 == n["cell"]):
			path = s8.find_path(int(n["floor"]), n["cell"], ef2, ec2)
			if path.is_empty():
				continue
		n["target_kind"] = "exit"
		n["target_floor"] = ef2
		n["target_cell"] = ec2
		n["path"] = path
		n["path_idx"] = 0
		n["pos_milli"] = 0
		n["to_floor"] = int(n["floor"])
		n["to_cell"] = n["cell"]
		n["path_broken"] = false
		n["state"] = "leave"
		return true
	return false

func _exit_dist_asc(a, b) -> bool:
	return int((a as Dictionary).get("dist", 0)) < int((b as Dictionary).get("dist", 0))

func _act_idle(ctx: Dictionary) -> int:
	var n: Dictionary = ctx["npc"]
	if int(n.get("shopping_left", 0)) <= 0 and int(n.get("wander_left", 0)) <= 0:
		n["leaving"] = true
		return BT.SUCCESS
	return BT.RUNNING

# ============================================================================
# 生成
# ============================================================================

## S11_npc 购买的 NPC 光顾时调用；成功生成一个带 npc_id 的 AI NPC。
func request_spawn_visit(npc_id: int) -> bool:
	if npc_id <= 0:
		return false
	var s8 = _get_system(S8_ID)
	if s8 == null or not s8.has_method("get_spawn_points"):
		return false
	var spawns: Array = s8.get_spawn_points()
	if spawns.is_empty():
		return false
	var sp: Dictionary = spawns[_rng().randi_range(0, spawns.size() - 1)]
	_spawn_npc(npc_id, int(sp.get("floor", 0)), sp.get("cell", Vector2i.ZERO), "")
	return true

func _update_ambient_spawn() -> void:
	if not _ambient_enabled:
		return
	if _npcs.size() >= MAX_NPCS:
		return
	var demands := _collect_demands()
	var total := 0.0
	for e in demands:
		total += float(e[1])
	if total <= 0.0:
		return
	var day_ticks := _day_ticks()
	var interval := float(day_ticks) / maxf(0.1, total * _ambient_rate_mult)
	if _spawn_timer < 0.0:
		_spawn_timer = interval * _rng().randf_range(AMBIENT_FIRST_MIN, AMBIENT_FIRST_MAX)
		return
	_spawn_timer -= 1.0
	if _spawn_timer > 0.0:
		return
	var spawned := 0
	while _spawn_timer <= 0.0 and spawned < MAX_SPAWNS_PER_TICK:
		if _npcs.size() >= MAX_NPCS:
			break
		if not _spawn_ambient_one(demands, total):
			_spawn_timer = float(RETRY_TICKS)
			break
		spawned += 1
		_spawn_timer += interval * _rng().randf_range(JITTER_MIN, JITTER_MAX)

func _spawn_ambient_one(demands: Array, total: float) -> bool:
	var s8 = _get_system(S8_ID)
	if s8 == null or not s8.has_method("get_spawn_points"):
		return false
	var spawns: Array = s8.get_spawn_points()
	if spawns.is_empty():
		return false
	var sp: Dictionary = spawns[_rng().randi_range(0, spawns.size() - 1)]
	var primary := _pick_demand_item(demands, total)
	_spawn_npc(0, int(sp.get("floor", 0)), sp.get("cell", Vector2i.ZERO), primary)
	return true

func _pick_demand_item(demands: Array, total: float) -> String:
	if demands.is_empty() or total <= 0.0:
		return "bread"
	var roll := _rng().randf() * total
	var acc := 0.0
	var want := String((demands[demands.size() - 1] as Array)[0])
	for e in demands:
		acc += float((e as Array)[1])
		if roll <= acc:
			want = String((e as Array)[0])
			break
	return want

func _spawn_npc(npc_id: int, floor_i: int, cell: Vector2i, preferred_item: String) -> Dictionary:
	var demands := _collect_demands()
	var total := 0.0
	for e in demands:
		total += float(e[1])
	var primary := preferred_item
	if primary == "":
		primary = _pick_demand_item(demands, total)
	var want_types: Array = [primary]
	for e in demands:
		var it := String((e as Array)[0])
		if it != primary and _rng().randf() < 0.35:
			want_types.append(it)
			break
	var shopping_left := 1 + _rng().randi_range(0, MAX_SHOPPING - 1)
	if want_types.size() >= 2:
		shopping_left = maxi(shopping_left, 2)
	var wander_left := 1 if _rng().randf() < 0.45 else 0
	var rec := {
		"id": _next_id,
		"npc_id": npc_id,
		"floor": floor_i,
		"cell": cell,
		"pos_milli": 0,
		"to_floor": floor_i,
		"to_cell": cell,
		"spawn_floor": floor_i,
		"spawn_cell": cell,
		"want_type": primary,
		"want_types": want_types,
		"shopping_left": shopping_left,
		"wander_left": wander_left,
		"price_tolerance": _rng().randf_range(0.85, 1.25),
		"patience": 360 + _rng().randi_range(0, 240),
		"ticks_alive": 0,
		"cart": [],
		"checked_out": false,
		"skip_checkout": false,
		"leaving": false,
		"target_kind": "",
		"target_floor": floor_i,
		"target_cell": cell,
		"target_shop_floor": floor_i,
		"target_shop_cell": cell,
		"target_item": "",
		"path": [],
		"path_idx": 0,
		"path_broken": false,
		"visited_shops": [],
		"checkout_wait": 0,
		"browse_left": -1,
		"state": "enter",
		"bought_count": 0,
		"_dead": false,
	}
	_next_id += 1
	_npcs.append(rec)
	_emit(Protocol.EVT_CUSTOMER_SPAWNED, {"id": int(rec["id"]), "npc_id": npc_id, "want_type": primary, "ai": true})
	return rec

func _evict_all() -> void:
	for n in _npcs:
		_emit(Protocol.EVT_CUSTOMER_LEFT, {
			"id": int(n.get("id", 0)),
			"npc_id": int(n.get("npc_id", 0)),
			"bought": not (n.get("cart", []) as Array).is_empty(),
			"reason": "night",
			"ai": true,
		})
	_npcs.clear()

func _despawn(n: Dictionary, reason: String) -> void:
	if bool(n.get("_dead", false)):
		return
	n["_dead"] = true
	_emit(Protocol.EVT_CUSTOMER_LEFT, {
		"id": int(n.get("id", 0)),
		"npc_id": int(n.get("npc_id", 0)),
		"bought": not (n.get("cart", []) as Array).is_empty(),
		"reason": reason,
		"ai": true,
	})

# ============================================================================
# 移动 / 工具
# ============================================================================

func _move_along_path(n: Dictionary, budget_milli: int) -> bool:
	var path: Array = n.get("path", [])
	var idx := int(n.get("path_idx", 0))
	var budget := budget_milli
	var s8 = _get_system(S8_ID)
	while budget > 0:
		if int(n.get("pos_milli", 0)) <= 0:
			if idx >= path.size():
				n["path_idx"] = idx
				n["pos_milli"] = 0
				return true
			var node: Dictionary = path[idx]
			var tf := int(node.get("floor", 0))
			var tc: Vector2i = node.get("cell", Vector2i.ZERO)
			if s8 != null and s8.has_method("is_cell_walkable") and not bool(s8.is_cell_walkable(tf, tc)):
				n["path_broken"] = true
				return false
			n["to_floor"] = tf
			n["to_cell"] = tc
			if int(n["floor"]) == tf and (n["cell"] as Vector2i) == tc:
				idx += 1
				n["path_idx"] = idx
				continue
		var pos := int(n.get("pos_milli", 0))
		var remain := 1000 - pos
		if budget < remain:
			n["pos_milli"] = pos + budget
			return false
		budget -= remain
		n["floor"] = int(n.get("to_floor", n["floor"]))
		n["cell"] = n.get("to_cell", n["cell"])
		n["pos_milli"] = 0
		idx += 1
		n["path_idx"] = idx
		n["path_broken"] = false
		if idx >= path.size():
			return true
	return false

func _clear_target(n: Dictionary) -> void:
	n["target_kind"] = ""
	n["target_item"] = ""
	n["path"] = []
	n["path_idx"] = 0
	n["path_broken"] = false

func _step_milli() -> int:
	return maxi(1, int(round(SPEED_CELLS_PER_SEC * 1000.0 / float(maxi(1, _tick_rate)))))

func _collect_demands() -> Array:
	var s9 = _get_system(S9_ID)
	var out: Array = []
	if s9 == null or not s9.has_method("get_effective_demand"):
		return out
	var items: Array = ["bread", "cake"]
	for it in items:
		var raw = s9.get_effective_demand(it)
		if raw is int or raw is float:
			var v := float(raw)
			if v > 0.0:
				out.append([it, v])
	return out

func _base_price(item_type: String) -> int:
	if _world == null:
		return 0
	var data = _world.get("data")
	if data != null and data.has_method("get_item"):
		var it = data.get_item(item_type)
		if it is Dictionary and not (it as Dictionary).is_empty():
			return int((it as Dictionary).get("price", 0))
	return 0

func _current_phase() -> int:
	var s10 = _get_system(S10_ID)
	if s10 != null and s10.has_method("get_phase"):
		var p = s10.get_phase()
		if p is int or p is float:
			return int(p)
	return Protocol.PHASE_NIGHT

func _current_day() -> int:
	var s10 = _get_system(S10_ID)
	if s10 != null and s10.has_method("get_day"):
		var d = s10.get_day()
		if d is int or d is float:
			return maxi(1, int(d))
	return 1

func _day_ticks() -> int:
	var s10 = _get_system(S10_ID)
	if s10 != null and s10.has_method("get_phase_ticks_total"):
		var t = s10.get_phase_ticks_total()
		if (t is int or t is float) and int(t) > 0:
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

# ============================================================================
# 公开查询 / 配置
# ============================================================================

func set_ambient_enabled(enabled: bool) -> void:
	_ambient_enabled = enabled
	if not enabled:
		_spawn_timer = -1.0

func is_ambient_enabled() -> bool:
	return _ambient_enabled

func get_ambient_rate_mult() -> float:
	return _ambient_rate_mult

func get_npc_count() -> int:
	return _npcs.size()

func get_npcs() -> Array:
	return _npcs.duplicate(true)

## 表现层用：每个 AI NPC 的当前位置与行为状态（格式与 S8.get_customer_positions 兼容 + npc_id/cart_count/state）。
func get_npc_positions() -> Array:
	var out: Array = []
	for n in _npcs:
		var cell: Vector2i = n["cell"]
		var tcell: Vector2i = n.get("to_cell", cell)
		var pm := clampf(float(int(n.get("pos_milli", 0))) / 1000.0, 0.0, 1.0)
		var fx := float(cell.x) + float(tcell.x - cell.x) * pm
		var fy := float(cell.y) + float(tcell.y - cell.y) * pm
		var facing_yaw = null
		if String(n.get("state", "")) == "browse" and String(n.get("target_kind", "")) == "shop":
			var tsc: Vector2i = n.get("target_shop_cell", cell)
			var fdx := float(tsc.x - cell.x)
			var fdz := float(tsc.y - cell.y)
			if fdx * fdx + fdz * fdz > 0.0001:
				facing_yaw = atan2(-fdx, -fdz)
		var entry := {
			"id": int(n.get("id", 0)),
			"npc_id": int(n.get("npc_id", 0)),
			"floor": int(n.get("floor", 0)),
			"to_floor": int(n.get("to_floor", n.get("floor", 0))),
			"cell": cell,
			"to_cell": tcell,
			"pos_milli": int(n.get("pos_milli", 0)),
			"x": fx,
			"y": fy,
			"pos": Vector2(fx, fy),
			"want_type": String(n.get("want_type", "")),
			"state": String(n.get("state", "")),
			"target_kind": String(n.get("target_kind", "")),
			"cart_count": (n.get("cart", []) as Array).size(),
			"checked_out": bool(n.get("checked_out", false)),
			"leaving": bool(n.get("leaving", false)),
		}
		if facing_yaw != null:
			entry["facing_yaw"] = float(facing_yaw)
		out.append(entry)
	return out

# ============================================================================
# 存档
# ============================================================================

func to_dict() -> Dictionary:
	var arr: Array = []
	for n in _npcs:
		var path_out: Array = []
		for step in n.get("path", []):
			var sd: Dictionary = step
			var sc: Vector2i = sd.get("cell", Vector2i.ZERO)
			path_out.append([int(sd.get("floor", 0)), sc.x, sc.y])
		var visited_out: Array = []
		for vk in n.get("visited_shops", []):
			var v: Vector3i = vk
			visited_out.append([v.x, v.y, v.z])
		var cart_out: Array = []
		for it in n.get("cart", []):
			cart_out.append(String(it))
		var wants_out: Array = []
		for w in n.get("want_types", []):
			wants_out.append(String(w))
		var c: Vector2i = n["cell"]
		var tc: Vector2i = n.get("to_cell", c)
		var tsc: Vector2i = n.get("target_shop_cell", c)
		arr.append({
			"id": int(n["id"]),
			"npc_id": int(n.get("npc_id", 0)),
			"floor": int(n["floor"]),
			"cell": [c.x, c.y],
			"pos_milli": int(n.get("pos_milli", 0)),
			"to_floor": int(n.get("to_floor", n["floor"])),
			"to_cell": [tc.x, tc.y],
			"spawn_floor": int(n.get("spawn_floor", 0)),
			"spawn_cell": [c.x, c.y],
			"want_type": String(n.get("want_type", "")),
			"want_types": wants_out,
			"shopping_left": int(n.get("shopping_left", 0)),
			"wander_left": int(n.get("wander_left", 0)),
			"price_tolerance": float(n.get("price_tolerance", 1.0)),
			"patience": int(n.get("patience", 400)),
			"ticks_alive": int(n.get("ticks_alive", 0)),
			"cart": cart_out,
			"checked_out": bool(n.get("checked_out", false)),
			"skip_checkout": bool(n.get("skip_checkout", false)),
			"leaving": bool(n.get("leaving", false)),
			"target_kind": String(n.get("target_kind", "")),
			"target_floor": int(n.get("target_floor", n["floor"])),
			"target_cell": [c.x, c.y],
			"target_shop_floor": int(n.get("target_shop_floor", n["floor"])),
			"target_shop_cell": [tsc.x, tsc.y],
			"target_item": String(n.get("target_item", "")),
			"path": path_out,
			"path_idx": int(n.get("path_idx", 0)),
			"visited_shops": visited_out,
			"checkout_wait": int(n.get("checkout_wait", 0)),
			"browse_left": int(n.get("browse_left", -1)),
			"state": String(n.get("state", "")),
			"bought_count": int(n.get("bought_count", 0)),
		})
	return {
		"version": SAVE_VERSION,
		"next_id": _next_id,
		"ambient_enabled": _ambient_enabled,
		"spawn_timer": _spawn_timer,
		"last_day": _last_day,
		"last_phase": _last_phase,
		"npcs": arr,
	}

func from_dict(d: Dictionary) -> bool:
	if not (d is Dictionary):
		return false
	if d.is_empty():
		return true
	if not d.has("npcs") or not (d["npcs"] is Array):
		return false
	var new_npcs: Array[Dictionary] = []
	var seen: Dictionary = {}
	var max_id := 0
	for item in d["npcs"]:
		if not (item is Dictionary):
			return false
		var it: Dictionary = item
		if not it.has("id") or not (it["id"] is int or it["id"] is float):
			return false
		var nid := int(it["id"])
		if nid <= 0 or seen.has(nid):
			return false
		seen[nid] = true
		if nid > max_id:
			max_id = nid
		var cell_raw = it.get("cell", null)
		if not (cell_raw is Array) or (cell_raw as Array).size() < 2:
			return false
		var cell := Vector2i(int(cell_raw[0]), int(cell_raw[1]))
		var tcell_raw = it.get("to_cell", cell_raw)
		var tcell := cell
		if tcell_raw is Array and (tcell_raw as Array).size() >= 2:
			tcell = Vector2i(int(tcell_raw[0]), int(tcell_raw[1]))
		var path: Array = []
		var raw_path = it.get("path", [])
		if raw_path is Array:
			for ps in raw_path:
				if ps is Array and (ps as Array).size() >= 3:
					path.append({"floor": int(ps[0]), "cell": Vector2i(int(ps[1]), int(ps[2]))})
		var visited: Array = []
		var raw_vis = it.get("visited_shops", [])
		if raw_vis is Array:
			for vs in raw_vis:
				if vs is Array and (vs as Array).size() >= 3:
					visited.append(Vector3i(int(vs[0]), int(vs[1]), int(vs[2])))
		var cart: Array = []
		for ci in it.get("cart", []):
			cart.append(String(ci))
		var wants: Array = []
		for wi in it.get("want_types", []):
			wants.append(String(wi))
		var tsc_raw = it.get("target_shop_cell", cell_raw)
		var tsc := cell
		if tsc_raw is Array and (tsc_raw as Array).size() >= 2:
			tsc = Vector2i(int(tsc_raw[0]), int(tsc_raw[1]))
		var tgt_raw = it.get("target_cell", cell_raw)
		var tgt := cell
		if tgt_raw is Array and (tgt_raw as Array).size() >= 2:
			tgt = Vector2i(int(tgt_raw[0]), int(tgt_raw[1]))
		new_npcs.append({
			"id": nid,
			"npc_id": int(it.get("npc_id", 0)),
			"floor": int(it.get("floor", 0)),
			"cell": cell,
			"pos_milli": int(it.get("pos_milli", 0)),
			"to_floor": int(it.get("to_floor", it.get("floor", 0))),
			"to_cell": tcell,
			"spawn_floor": int(it.get("spawn_floor", 0)),
			"spawn_cell": cell,
			"want_type": String(it.get("want_type", "")),
			"want_types": wants,
			"shopping_left": maxi(0, int(it.get("shopping_left", 0))),
			"wander_left": maxi(0, int(it.get("wander_left", 0))),
			"price_tolerance": float(it.get("price_tolerance", 1.0)),
			"patience": maxi(1, int(it.get("patience", 400))),
			"ticks_alive": maxi(0, int(it.get("ticks_alive", 0))),
			"cart": cart,
			"checked_out": bool(it.get("checked_out", false)),
			"skip_checkout": bool(it.get("skip_checkout", false)),
			"leaving": bool(it.get("leaving", false)),
			"target_kind": String(it.get("target_kind", "")),
			"target_floor": int(it.get("target_floor", it.get("floor", 0))),
			"target_cell": tgt,
			"target_shop_floor": int(it.get("target_shop_floor", it.get("floor", 0))),
			"target_shop_cell": tsc,
			"target_item": String(it.get("target_item", "")),
			"path": path,
			"path_idx": maxi(0, int(it.get("path_idx", 0))),
			"path_broken": false,
			"visited_shops": visited,
			"checkout_wait": maxi(0, int(it.get("checkout_wait", 0))),
			"browse_left": int(it.get("browse_left", -1)),
			"state": String(it.get("state", "")),
			"bought_count": maxi(0, int(it.get("bought_count", 0))),
			"_dead": false,
		})
	var new_next := max_id + 1
	if d.has("next_id") and (d["next_id"] is int or d["next_id"] is float):
		new_next = maxi(new_next, int(d["next_id"]))
	_npcs = new_npcs
	_next_id = new_next
	_ambient_enabled = bool(d.get("ambient_enabled", false))
	_spawn_timer = float(d.get("spawn_timer", -1.0))
	_last_day = int(d.get("last_day", -1))
	_last_phase = int(d.get("last_phase", -1))
	return true
