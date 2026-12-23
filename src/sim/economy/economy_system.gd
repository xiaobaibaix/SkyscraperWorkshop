extends "res://src/sim/system_base.gd"
## S9 Economy — 需求板、定价、营销、促销日、流水台账与每日结算报告。
## 纯数据模拟模块：不接触 Node / 时间 / 输入；随机数只用 world.rng.for_system("S9_economy")。

const Protocol = preload("res://src/core/protocol.gd")

const MODULE_ID := "S9_economy"
## 促销商品售价上限：基础价 × 0.9
const PROMO_PRICE_CAP := 0.9
## 真实需求浮动范围（预计值 × U(0.9, 1.1)）
const REAL_DEMAND_MIN := 0.9
const REAL_DEMAND_MAX := 1.1
## 结算报告里始终列出的三类成本（其余分类按需追加）
const CANONICAL_COSTS := ["ingredients", "wages", "marketing"]
const DEFAULT_BASE_DEMAND := {"bread": 12, "cake": 4}

# ---- 可配置参数（来自 balance.json）----
var _base_demand: Dictionary = {"bread": 12, "cake": 4}
var _growth_per_day: float = 0.06
var _promo_every_days: int = 5
var _promo_multiplier: float = 1.8
var _marketing_max: int = 50
var _marketing_rate: float = 0.006
var _price_min_mult: float = 0.7
var _price_max_mult: float = 1.3

# ---- 持久状态 ----
var _world = null
var _local_rng := RandomNumberGenerator.new()
var cash: int = 150
var _fallback_day: int = 1
var _price_mults: Dictionary = {}
var _marketing_budget: int = 0
var _promo_item: String = ""

# 当日真实需求缓存（基础真实需求 = 预计值 × 浮动系数，不含价格弹性/促销/营销）
var _cache_day: int = -1
var _real_cache: Dictionary = {}

# 当日流水
var _day_revenue: int = 0
var _day_sold: Dictionary = {}
var _day_sales_amount: Dictionary = {}
var _day_discount_loss: int = 0
var _day_lost: Dictionary = {}
var _day_costs: Dictionary = {}
var _day_recycle_income: int = 0
var _day_recycle_count: int = 0

# 结算记录
var _last_finalized_day: int = -1
var _last_report: Dictionary = {}

# ---------------------------------------------------------------------------
# SystemBase 生命周期
# ---------------------------------------------------------------------------

func module_id() -> String:
	return MODULE_ID

func setup(world) -> void:
	_world = world
	var bal: Dictionary = {}
	if world != null and world.data != null:
		bal = world.data.get_balance()
	_apply_balance(bal)
	cash = int(bal.get("starting_cash", 150))
	_fallback_day = 1
	_price_mults.clear()
	_last_finalized_day = -1
	_last_report = {}
	_clear_day_flows()

func step(_tick: int) -> void:
	if _world == null:
		return
	# 同步 S10 天数；天数变化会使当日真实需求缓存失效
	var d := get_day()
	if _cache_day != -1 and _cache_day != d:
		_real_cache.clear()
		_cache_day = -1
	if _promo_item != "" and not is_promo_day():
		_promo_item = ""

func handle_command(type: StringName, payload: Dictionary) -> bool:
	match type:
		Protocol.CMD_SET_PRICE:
			return _cmd_set_price(payload)
		Protocol.CMD_SET_MARKETING:
			return _cmd_set_marketing(payload)
		Protocol.CMD_SET_PROMO:
			return _cmd_set_promo(payload)
	return false

func to_dict() -> Dictionary:
	return {
		"cash": cash,
		"fallback_day": _fallback_day,
		"price_mults": _price_mults.duplicate(true),
		"marketing_budget": _marketing_budget,
		"promo_item": _promo_item,
		"cache_day": _cache_day,
		"real_cache": _real_cache.duplicate(true),
		"day_revenue": _day_revenue,
		"day_sold": _day_sold.duplicate(true),
		"day_sales_amount": _day_sales_amount.duplicate(true),
		"day_discount_loss": _day_discount_loss,
		"day_lost": _day_lost.duplicate(true),
		"day_costs": _day_costs.duplicate(true),
		"day_recycle_income": _day_recycle_income,
		"day_recycle_count": _day_recycle_count,
		"last_finalized_day": _last_finalized_day,
		"last_report": _last_report.duplicate(true),
	}

func from_dict(d: Dictionary) -> bool:
	if d.is_empty():
		# 空状态视为无变更（兼容仅聚合到空字典的读档）
		return true
	if not d.has("cash"):
		return false
	var raw_cash = d["cash"]
	if not (raw_cash is int or raw_cash is float):
		return false
	var new_cash := int(raw_cash)
	var new_fallback := int(d.get("fallback_day", 1))
	if new_fallback < 1:
		return false
	var raw_pm = d.get("price_mults", {})
	if not (raw_pm is Dictionary):
		return false
	var new_price_mults := {}
	for k in raw_pm.keys():
		var v = raw_pm[k]
		if not (v is int or v is float):
			return false
		new_price_mults[String(k)] = clampf(float(v), _price_min_mult, _price_max_mult)
	var new_marketing := clampi(int(d.get("marketing_budget", 0)), 0, _marketing_max)
	var new_promo := String(d.get("promo_item", ""))
	var new_cache_day := int(d.get("cache_day", -1))
	var raw_cache = d.get("real_cache", {})
	if not (raw_cache is Dictionary):
		return false
	var new_real_cache := {}
	for k in raw_cache.keys():
		var v = raw_cache[k]
		if not (v is int or v is float):
			return false
		new_real_cache[String(k)] = float(v)
	var raw_sold = d.get("day_sold", {})
	var raw_amount = d.get("day_sales_amount", {})
	var raw_lost = d.get("day_lost", {})
	var raw_costs = d.get("day_costs", {})
	if not (raw_sold is Dictionary) or not (raw_amount is Dictionary) or not (raw_lost is Dictionary) or not (raw_costs is Dictionary):
		return false
	var new_sold := _as_int_dict(raw_sold)
	var new_amount := _as_int_dict(raw_amount)
	var new_lost := _as_nested_int_dict(raw_lost)
	var new_costs := _as_int_dict(raw_costs)
	var raw_last_report = d.get("last_report", {})
	if not (raw_last_report is Dictionary):
		return false
	var new_last_report := _restore_report(raw_last_report)

	# 校验通过后一次性提交
	cash = new_cash
	_fallback_day = new_fallback
	_price_mults = new_price_mults
	_marketing_budget = new_marketing
	_promo_item = new_promo
	_cache_day = new_cache_day
	_real_cache = new_real_cache
	_day_revenue = int(d.get("day_revenue", 0))
	_day_sold = new_sold
	_day_sales_amount = new_amount
	_day_discount_loss = int(d.get("day_discount_loss", 0))
	_day_lost = new_lost
	_day_costs = new_costs
	_day_recycle_income = int(d.get("day_recycle_income", 0))
	_day_recycle_count = int(d.get("day_recycle_count", 0))
	_last_finalized_day = int(d.get("last_finalized_day", -1))
	_last_report = new_last_report
	return true

# ---------------------------------------------------------------------------
# 天数 / 促销日
# ---------------------------------------------------------------------------

func _apply_balance(bal: Dictionary) -> void:
	_base_demand = {}
	var raw_bd = bal.get("base_demand", DEFAULT_BASE_DEMAND)
	if raw_bd is Dictionary:
		for k in raw_bd.keys():
			_base_demand[String(k)] = int(raw_bd[k])
	if _base_demand.is_empty():
		_base_demand = DEFAULT_BASE_DEMAND.duplicate()
	_growth_per_day = float(bal.get("demand_growth_per_day", 0.06))
	_promo_every_days = int(bal.get("promo_every_days", 5))
	if _promo_every_days <= 0:
		_promo_every_days = 5
	_promo_multiplier = float(bal.get("promo_multiplier", 1.8))
	_marketing_max = int(bal.get("marketing_max", 50))
	if _marketing_max < 0:
		_marketing_max = 0
	_marketing_rate = float(bal.get("marketing_rate", 0.006))
	_price_min_mult = float(bal.get("price_min_mult", 0.7))
	_price_max_mult = float(bal.get("price_max_mult", 1.3))
	if _price_max_mult < _price_min_mult:
		_price_max_mult = _price_min_mult

func _clear_day_flows() -> void:
	_day_revenue = 0
	_day_sold.clear()
	_day_sales_amount.clear()
	_day_discount_loss = 0
	_day_lost.clear()
	_day_costs.clear()
	_day_recycle_income = 0
	_day_recycle_count = 0
	_marketing_budget = 0
	_promo_item = ""
	_real_cache.clear()
	_cache_day = -1

func _probe_s10_day() -> int:
	if _world == null:
		return -1
	var s10 = _world.get_system("S10_day_cycle")
	if s10 == null or not s10.has_method("get_day"):
		return -1
	var raw = s10.get_day()
	var t := typeof(raw)
	if t == TYPE_INT or t == TYPE_FLOAT:
		var dd := int(raw)
		if dd > 0:
			return dd
	return -1

## 当前天数：优先 S10_day_cycle.get_day()，否则使用本模块维护的 fallback 天数。
func get_day() -> int:
	var d := _probe_s10_day()
	if d > 0:
		_fallback_day = d
		return d
	return _fallback_day

## 供测试/调试直接设置 fallback 天数（S10 可用时仍以 S10 为准）。
func set_day(day: int) -> void:
	if day < 1:
		return
	if day != _fallback_day:
		_fallback_day = day
		_real_cache.clear()
		_cache_day = -1
		if _promo_item != "" and not is_promo_day():
			_promo_item = ""

## S10 抛出 EVT_PHASE_CHANGED 时可由外部转发；无 S10.get_day() 时用它同步天数。
func notify_phase_changed(payload: Dictionary) -> void:
	if _probe_s10_day() > 0:
		return
	var dd := int(payload.get("day", 0))
	if dd > 0 and dd != _fallback_day:
		set_day(dd)

## 是否促销日（默认取当前天；day_arg > 0 时按该天判断）。
func is_promo_day(day_arg: int = -1) -> bool:
	var d := day_arg if day_arg > 0 else get_day()
	if _promo_every_days <= 0:
		return false
	return d > 0 and d % _promo_every_days == 0

func get_promo_item() -> String:
	return _promo_item

func get_promo_multiplier() -> float:
	return _promo_multiplier

func get_promo_every_days() -> int:
	return _promo_every_days

# ---------------------------------------------------------------------------
# 需求板 / 有效需求
# ---------------------------------------------------------------------------

func _expected_demand(item_type: String) -> int:
	if not _base_demand.has(item_type):
		return 0
	var base := float(_base_demand[item_type])
	var grown := base * pow(1.0 + _growth_per_day, float(get_day() - 1))
	return int(round(grown))

## 需求板：{item: {base, expected, variance}}。
## expected = round(基础需求 × 1.06^(day-1))；variance 为 0.9–1.1 浮动对应的显示区间（±10%，向上取整）。
func get_demand_board() -> Dictionary:
	var board := {}
	for item in _base_demand.keys():
		var key := String(item)
		var base := int(_base_demand[item])
		var expected := _expected_demand(key)
		var variance := int(ceil(float(expected) * 0.1))
		board[key] = {"base": base, "expected": expected, "variance": variance}
	return board

## 价格弹性 p(m)：m > 1: max(0.4, 1 - 0.8*(m-1))；m <= 1: 1 + 0.5*(1-m)。
func get_price_elasticity(m: float) -> float:
	if m > 1.0:
		return max(0.4, 1.0 - 0.8 * (m - 1.0))
	return 1.0 + 0.5 * (1.0 - m)

func _rng() -> RandomNumberGenerator:
	if _world != null and _world.rng != null:
		return _world.rng.for_system(MODULE_ID)
	return _local_rng

func _ensure_cache() -> void:
	var d := get_day()
	if _cache_day != d:
		_real_cache.clear()
		_cache_day = d

## 当日真实需求（缓存）：预计值 × world.rng.for_system("S9_economy") 的 U(0.9, 1.1)。
func _get_real_demand(item_type: String) -> float:
	if not _base_demand.has(item_type):
		return 0.0
	_ensure_cache()
	if _real_cache.has(item_type):
		return float(_real_cache[item_type])
	var expected := float(_expected_demand(item_type))
	var roll := _rng().randf_range(REAL_DEMAND_MIN, REAL_DEMAND_MAX)
	var v := expected * roll
	_real_cache[item_type] = v
	return v

## 有效需求 = 真实需求 × 价格弹性 p(m) × 促销系数 × 全局营销系数 (1 + budget × rate)。
func get_effective_demand(item_type: String) -> float:
	if not _base_demand.has(item_type):
		return 0.0
	var real := _get_real_demand(item_type)
	var p := get_price_elasticity(get_price_mult(item_type))
	var promo := 1.0
	if _promo_item == item_type and is_promo_day():
		promo = _promo_multiplier
	return real * p * promo * get_marketing_factor()

## 返回不含价格/促销/营销的当日真实需求（调试/测试用）。
func get_real_demand(item_type: String) -> float:
	return _get_real_demand(item_type)

# ---------------------------------------------------------------------------
# 定价 / 营销
# ---------------------------------------------------------------------------

func get_price_mult(item_type: String) -> float:
	if _price_mults.has(item_type):
		return float(_price_mults[item_type])
	return 1.0

## 售价（四舍五入）。促销商品售价上限为基础价 × 0.9。
func get_price(item_type: String) -> int:
	if _world == null or _world.data == null:
		return 0
	var item: Dictionary = _world.data.get_item(item_type)
	if item.is_empty():
		return 0
	var base := float(item.get("price", 0.0))
	if base <= 0.0:
		return 0
	var mult := get_price_mult(item_type)
	if _promo_item == item_type and is_promo_day():
		mult = min(mult, PROMO_PRICE_CAP)
	return int(round(base * mult))

func get_marketing_budget() -> int:
	return _marketing_budget

func get_marketing_max() -> int:
	return _marketing_max

func get_marketing_rate() -> float:
	return _marketing_rate

func get_marketing_factor() -> float:
	return 1.0 + float(_marketing_budget) * _marketing_rate

func _is_known_item(item_type: String) -> bool:
	if item_type == "":
		return false
	if _world != null and _world.data != null:
		return _world.data.has_item(item_type)
	return _base_demand.has(item_type)

func _reject(type: StringName, reason: String, payload: Dictionary) -> void:
	if _world != null and _world.events != null:
		_world.events.emit(Protocol.EVT_COMMAND_REJECTED, {"type": type, "reason": reason, "payload": payload})

func _cmd_set_price(payload: Dictionary) -> bool:
	var item := String(payload.get("item", ""))
	if not _is_known_item(item):
		_reject(Protocol.CMD_SET_PRICE, "unknown_item", payload)
		return true
	if not payload.has("mult"):
		_reject(Protocol.CMD_SET_PRICE, "missing_mult", payload)
		return true
	var raw = payload.get("mult", 1.0)
	if not (raw is int or raw is float):
		_reject(Protocol.CMD_SET_PRICE, "invalid_mult", payload)
		return true
	var mult := float(raw)
	if is_nan(mult) or is_inf(mult):
		_reject(Protocol.CMD_SET_PRICE, "invalid_mult", payload)
		return true
	_price_mults[item] = clampf(mult, _price_min_mult, _price_max_mult)
	return true

func _cmd_set_marketing(payload: Dictionary) -> bool:
	var raw = payload.get("amount", 0)
	var amount := 0
	if raw is int or raw is float:
		amount = int(round(float(raw)))
	_marketing_budget = clampi(amount, 0, _marketing_max)
	return true

func _cmd_set_promo(payload: Dictionary) -> bool:
	var item := String(payload.get("item", ""))
	if item == "":
		_promo_item = ""
		return true
	if not is_promo_day():
		_reject(Protocol.CMD_SET_PROMO, "not_promo_day", payload)
		return true
	if not _base_demand.has(item):
		_reject(Protocol.CMD_SET_PROMO, "not_promotable", payload)
		return true
	_promo_item = item
	return true

# ---------------------------------------------------------------------------
# 记账 API
# ---------------------------------------------------------------------------

## 扣款。现金不足返回 false 且不扣；force=true 允许透支（工资等）。
## category 非空且扣款成功时，同时记入当日成本。
func spend(amount: int, force: bool = false, category: String = "") -> bool:
	if amount <= 0:
		return true
	if not force and cash < amount:
		return false
	cash -= amount
	if category != "":
		record_cost(category, amount)
	return true

func add_cash(amount: int) -> void:
	cash += amount

## 记一笔销售：amount 为实收金额（立即入账现金）；discount_loss 为临期折价损失（仅统计）。
func record_sale(item_type: String, amount: int, discount_loss: int = 0) -> void:
	_day_revenue += amount
	_day_sold[item_type] = int(_day_sold.get(item_type, 0)) + 1
	_day_sales_amount[item_type] = int(_day_sales_amount.get(item_type, 0)) + amount
	if discount_loss > 0:
		_day_discount_loss += discount_loss
	cash += amount

func record_lost_sale(reason: String, item_type: String) -> void:
	var key := reason if reason != "" else "unknown"
	if not _day_lost.has(key):
		_day_lost[key] = {}
	var m: Dictionary = _day_lost[key]
	m[item_type] = int(m.get(item_type, 0)) + 1

func record_cost(category: String, amount: int) -> void:
	var cat := _normalize_category(category)
	_day_costs[cat] = int(_day_costs.get(cat, 0)) + amount

## 过期回收折现（低价回收机）：入账现金并记入当日回收收入。
func credit_recycle(amount: int, count: int = 1) -> void:
	if amount > 0:
		cash += amount
		_day_recycle_income += amount
	if count > 0:
		_day_recycle_count += count

## 临期折价损失（供不经过 record_sale 第三参数的调用方单独记账）。
func record_discount_loss(amount: int) -> void:
	if amount > 0:
		_day_discount_loss += amount

func get_cash() -> int:
	return cash

func get_revenue() -> int:
	return _day_revenue

func _normalize_category(category: String) -> String:
	var c := category.strip_edges().to_lower()
	match c:
		"raw", "ingredient", "ingredients", "material", "materials", "supply", "supplies":
			return "ingredients"
		"wage", "wages", "salary", "salaries", "labor", "labour":
			return "wages"
		"marketing", "market", "ad", "ads", "promo":
			return "marketing"
		"":
			return "other"
	return c

# ---------------------------------------------------------------------------
# 日终结算
# ---------------------------------------------------------------------------

## 生成当日结算报告、发出 EVT_DAY_SETTLED{report}、清空当日流水与营销预算。
func finalize_day(day: int) -> Dictionary:
	if day == _last_finalized_day and not _last_report.is_empty():
		# 同一天重复调用：幂等，直接返回上次报告，不重复扣费/发事件
		return _last_report.duplicate(true)

	# 营销费在日终结算扣除（约定投入视为已承诺，允许使现金为负）
	if _marketing_budget > 0:
		record_cost("marketing", _marketing_budget)
		spend(_marketing_budget, true)

	var costs := {}
	for cat in CANONICAL_COSTS:
		costs[cat] = int(_day_costs.get(cat, 0))
	for cat in _day_costs.keys():
		if not costs.has(cat):
			costs[cat] = int(_day_costs[cat])
	var cost_total := 0
	for cat in costs.keys():
		cost_total += int(costs[cat])

	var lost_by_reason := {}
	var lost_total := 0
	for reason in _day_lost.keys():
		var items: Dictionary = _day_lost[reason]
		var cnt := 0
		for it in items.keys():
			cnt += int(items[it])
		lost_by_reason[String(reason)] = cnt
		lost_total += cnt

	# 净利润 = 营业额（实收）+ 回收折现 − 成本合计；临期折价已在实收里体现，仅作提示项
	var net_profit := _day_revenue + _day_recycle_income - cost_total
	var report := {
		"day": day,
		"revenue": _day_revenue,
		"sold": _day_sold.duplicate(true),
		"sales_by_item": _day_sales_amount.duplicate(true),
		"discount_loss": _day_discount_loss,
		"lost_sales": _day_lost.duplicate(true),
		"lost_by_reason": lost_by_reason,
		"lost_total": lost_total,
		"recycle_income": _day_recycle_income,
		"recycle_count": _day_recycle_count,
		"costs": costs,
		"cost_total": cost_total,
		"net_profit": net_profit,
		"cash": cash,
		"cash_balance": cash,
		"tips": [],
	}
	_last_report = report.duplicate(true)
	_last_finalized_day = day
	if day + 1 > _fallback_day:
		_fallback_day = day + 1
	_clear_day_flows()
	if _world != null and _world.events != null:
		_world.events.emit(Protocol.EVT_DAY_SETTLED, {"report": report})
	return report

func get_last_report() -> Dictionary:
	return _last_report.duplicate(true)

## 当前未结算的当日流水快照（只读，供 UI 实时显示）。
func get_daily_ledger() -> Dictionary:
	return {
		"revenue": _day_revenue,
		"sold": _day_sold.duplicate(true),
		"sales_by_item": _day_sales_amount.duplicate(true),
		"discount_loss": _day_discount_loss,
		"lost_sales": _day_lost.duplicate(true),
		"costs": _day_costs.duplicate(true),
		"recycle_income": _day_recycle_income,
		"recycle_count": _day_recycle_count,
		"marketing_budget": _marketing_budget,
		"promo_item": _promo_item,
	}

# ---------------------------------------------------------------------------
# 存档辅助
# ---------------------------------------------------------------------------

func _as_int_dict(raw) -> Dictionary:
	var out := {}
	if raw is Dictionary:
		for k in raw.keys():
			out[String(k)] = int(raw[k])
	return out

func _as_nested_int_dict(raw) -> Dictionary:
	var out := {}
	if raw is Dictionary:
		for k in raw.keys():
			out[String(k)] = _as_int_dict(raw[k])
	return out

func _restore_report(raw: Dictionary) -> Dictionary:
	if raw.is_empty():
		return {}
	var r: Dictionary = raw.duplicate(true)
	for k in ["day", "revenue", "discount_loss", "lost_total", "recycle_income", "recycle_count", "cost_total", "net_profit", "cash", "cash_balance"]:
		if r.has(k):
			r[k] = int(r[k])
	if r.has("sold"):
		r["sold"] = _as_int_dict(r["sold"])
	if r.has("sales_by_item"):
		r["sales_by_item"] = _as_int_dict(r["sales_by_item"])
	if r.has("lost_sales"):
		r["lost_sales"] = _as_nested_int_dict(r["lost_sales"])
	if r.has("lost_by_reason"):
		r["lost_by_reason"] = _as_int_dict(r["lost_by_reason"])
	if r.has("costs"):
		r["costs"] = _as_int_dict(r["costs"])
	if r.has("tips"):
		var tips: Array = []
		if r["tips"] is Array:
			for t in r["tips"]:
				tips.append(String(t))
		r["tips"] = tips
	return r
