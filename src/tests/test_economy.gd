extends "res://src/tests/test_base.gd"
## S9 Economy 单元测试

const Protocol = preload("res://src/core/protocol.gd")
const SimWorld = preload("res://src/sim/world.gd")

## 测试用假 S10：提供 get_day() 以验证「以 S10 为准」。
class FakeDayCycle:
	extends "res://src/sim/system_base.gd"
	var day: int = 1
	func module_id() -> String:
		return "S10_day_cycle"
	func get_day() -> int:
		return day

## 测试用无 get_day() 的 S10 桩：模拟 S10 尚未实现查询接口时的 fallback。
class NoDayStub:
	extends "res://src/sim/system_base.gd"
	func module_id() -> String:
		return "S10_day_cycle"

func _make_world(p_seed: int = 1):
	var w = SimWorld.new(p_seed)
	ok(w.setup("res://src/data"), "world setup failed")
	return w

func _eco(w):
	return w.get_system("S9_economy")

## 把当前天数设为 d：优先通过真实 S10 的公开存档接口（get_day 以 S10 为准），否则用 S9 fallback。
func _set_day(w, d: int) -> void:
	var s10 = w.get_system("S10_day_cycle")
	if s10 != null and s10.has_method("get_day") and s10.has_method("from_dict"):
		s10.from_dict({"day": d, "phase": Protocol.PHASE_NIGHT, "phase_tick": 0})
	else:
		_eco(w).set_day(d)

func _approx(a: float, b: float, eps: float = 1e-6) -> bool:
	return abs(a - b) <= eps

func _has_event(events: Array[Dictionary], type: StringName) -> bool:
	for e in events:
		if e["type"] == type:
			return true
	return false

func _find_event(events: Array[Dictionary], type: StringName) -> Dictionary:
	for e in events:
		if e["type"] == type:
			return e
	return {}

# ---------------------------------------------------------------------------
# 初始现金 / spend / 工资透支
# ---------------------------------------------------------------------------

func test_initial_cash_and_spend() -> void:
	var w = _make_world(1)
	var e = _eco(w)
	eq(e.module_id(), "S9_economy")
	eq(e.get_cash(), 150, "initial cash")
	eq(e.get_day(), 1, "initial fallback day")

	ok(e.spend(40), "spend within cash succeeds")
	eq(e.get_cash(), 110)
	not_ok(e.spend(200), "spend over cash fails")
	eq(e.get_cash(), 110, "failed spend does not deduct")
	not_ok(e.spend(111), "spend one over cash fails")
	ok(e.spend(110), "spend exact cash succeeds")
	eq(e.get_cash(), 0)
	not_ok(e.spend(1), "spend with zero cash fails")
	eq(e.get_cash(), 0)
	ok(e.spend(500, true), "force spend allows overdraft (wages)")
	eq(e.get_cash(), -500)
	e.add_cash(100)
	eq(e.get_cash(), -400)
	# 非正数金额：成功且不扣
	ok(e.spend(0), "spend 0 ok")
	ok(e.spend(-5), "spend negative ok")
	eq(e.get_cash(), -400)
	# 现金为负时普通扣款失败，force 仍可
	not_ok(e.spend(1), "negative cash rejects normal spend")
	ok(e.spend(5, true, "wages"), "force spend with category")
	eq(e.get_cash(), -405)
	eq(int(e.get_daily_ledger()["costs"].get("wages", 0)), 5, "spend with category records cost")

# ---------------------------------------------------------------------------
# 价格倍率上下限与弹性公式
# ---------------------------------------------------------------------------

func test_price_mult_bounds_and_elasticity() -> void:
	var w = _make_world(1)
	var e = _eco(w)
	# 弹性公式数值
	ok(_approx(e.get_price_elasticity(1.0), 1.0), "m=1 -> p=1")
	ok(_approx(e.get_price_elasticity(1.2), 0.84), "m=1.2 -> p=0.84")
	ok(_approx(e.get_price_elasticity(0.8), 1.1), "m=0.8 -> p=1.1")
	ok(_approx(e.get_price_elasticity(1.3), 0.76), "m=1.3 -> p=0.76")
	ok(_approx(e.get_price_elasticity(1.5), 0.6), "m=1.5 -> p=0.6")
	ok(_approx(e.get_price_elasticity(2.0), 0.4), "m=2.0 -> p floor 0.4")
	ok(_approx(e.get_price_elasticity(0.7), 1.15), "m=0.7 -> p=1.15")

	# 默认倍率 1.0，基础价
	ok(_approx(e.get_price_mult("bread"), 1.0), "default bread mult")
	eq(e.get_price("bread"), 8)
	eq(e.get_price("cake"), 22)

	# 命令上限钳制：1.3
	w.queue_command(Protocol.CMD_SET_PRICE, {"item": "bread", "mult": 2.0})
	w.step()
	ok(_approx(e.get_price_mult("bread"), 1.3), "price mult clamped to max 1.3")
	eq(e.get_price("bread"), 10, "8 * 1.3 = 10.4 -> 10")
	var evs: Array[Dictionary] = w.drain_events()
	not_ok(_has_event(evs, Protocol.EVT_COMMAND_REJECTED), "valid set_price not rejected")

	# 命令下限钳制：0.7
	w.queue_command(Protocol.CMD_SET_PRICE, {"item": "bread", "mult": 0.2})
	w.step()
	w.drain_events()
	ok(_approx(e.get_price_mult("bread"), 0.7), "price mult clamped to min 0.7")
	eq(e.get_price("bread"), 6, "8 * 0.7 = 5.6 -> 6")

	# 中间值正常保存并作用于需求
	w.queue_command(Protocol.CMD_SET_PRICE, {"item": "cake", "mult": 1.2})
	w.step()
	w.drain_events()
	ok(_approx(e.get_price_mult("cake"), 1.2))
	eq(e.get_price("cake"), 26, "22 * 1.2 = 26.4 -> 26")
	var real_cake: float = e.get_real_demand("cake")
	ok(_approx(e.get_effective_demand("cake"), real_cake * 0.84), "m=1.2 applies p=0.84")

	w.queue_command(Protocol.CMD_SET_PRICE, {"item": "cake", "mult": 0.8})
	w.step()
	w.drain_events()
	ok(_approx(e.get_effective_demand("cake"), real_cake * 1.1), "m=0.8 applies p=1.1")

	# 未知商品拒绝
	w.queue_command(Protocol.CMD_SET_PRICE, {"item": "unicorn", "mult": 1.0})
	w.step()
	evs = w.drain_events()
	ok(_has_event(evs, Protocol.EVT_COMMAND_REJECTED), "unknown item price rejected")
	ok(_approx(e.get_price_mult("unicorn"), 1.0), "unknown item mult unchanged")

	# 未知命令交回 world
	not_ok(e.handle_command(&"not_a_real_command", {}), "unknown command returns false")
	eq(e.get_price("wheat"), 0, "non-priced item price 0")

# ---------------------------------------------------------------------------
# 需求板：天数增长与浮动区间
# ---------------------------------------------------------------------------

func test_demand_board_growth_and_variance() -> void:
	var w = _make_world(1)
	var e = _eco(w)
	var board: Dictionary = e.get_demand_board()
	eq(board.size(), 2)
	eq(int(board["bread"]["base"]), 12)
	eq(int(board["bread"]["expected"]), 12, "day1 bread expected")
	eq(int(board["bread"]["variance"]), 2, "day1 bread variance")
	eq(int(board["cake"]["base"]), 4)
	eq(int(board["cake"]["expected"]), 4, "day1 cake expected")
	eq(int(board["cake"]["variance"]), 1, "day1 cake variance")

	_set_day(w, 5)
	board = e.get_demand_board()
	eq(int(board["bread"]["expected"]), 15, "day5 bread: 12*1.06^4=15.15 -> 15")
	eq(int(board["cake"]["expected"]), 5, "day5 cake: 4*1.06^4=5.05 -> 5")
	eq(int(board["bread"]["variance"]), 2)
	eq(int(board["cake"]["variance"]), 1)

	_set_day(w, 10)
	board = e.get_demand_board()
	eq(int(board["bread"]["expected"]), 20, "day10 bread: 12*1.06^9=20.27 -> 20")
	eq(int(board["cake"]["expected"]), 7, "day10 cake: 4*1.06^9=6.76 -> 7")

	# 有效需求位于 expected × [0.9, 1.1] 内，且当天缓存不变
	var eff_bread: float = e.get_effective_demand("bread")
	ok(eff_bread >= 20.0 * 0.9 - 1e-6 and eff_bread <= 20.0 * 1.1 + 1e-6, "effective in 0.9..1.1 range")
	ok(_approx(e.get_effective_demand("bread"), eff_bread), "real demand cached within day")
	var eff_cake: float = e.get_effective_demand("cake")
	ok(eff_cake >= 7.0 * 0.9 - 1e-6 and eff_cake <= 7.0 * 1.1 + 1e-6, "cake effective range")
	eq(e.get_effective_demand("wheat"), 0.0, "non-demand item effective 0")

	# 换天缓存失效并按新预计值重算
	_set_day(w, 11)
	var eff_next: float = e.get_effective_demand("bread")
	ok(eff_next >= 21.0 * 0.9 - 1e-6 and eff_next <= 21.0 * 1.1 + 1e-6, "cache reset on new day")
	ok(not _approx(eff_next, eff_bread), "new day draws new real demand")

	# 同种子确定性
	var w1 = _make_world(42)
	var w2 = _make_world(42)
	var e1 = _eco(w1)
	var e2 = _eco(w2)
	_set_day(w1, 3)
	_set_day(w2, 3)
	ok(_approx(e1.get_effective_demand("bread"), e2.get_effective_demand("bread")), "same seed same demand")
	ok(_approx(e1.get_effective_demand("cake"), e2.get_effective_demand("cake")), "same seed same cake demand")
	eq(str(w1.to_dict()), str(w2.to_dict()), "same seed same state")

# ---------------------------------------------------------------------------
# 促销日
# ---------------------------------------------------------------------------

func test_promo_day_effects_and_price_cap() -> void:
	var w = _make_world(7)
	var e = _eco(w)
	ok(not e.is_promo_day(), "day 1 not promo")
	ok(not e.is_promo_day(4), "day 4 not promo")
	ok(e.is_promo_day(5), "day 5 promo")
	ok(e.is_promo_day(10), "day 10 promo")

	# 非促销日拒绝促销命令
	w.queue_command(Protocol.CMD_SET_PROMO, {"item": "cake"})
	w.step()
	var evs: Array[Dictionary] = w.drain_events()
	var rej: Dictionary = _find_event(evs, Protocol.EVT_COMMAND_REJECTED)
	ok(not rej.is_empty(), "promo on non-promo day rejected")
	if not rej.is_empty():
		eq(String(rej["payload"].get("reason", "")), "not_promo_day")
	eq(e.get_promo_item(), "", "promo unchanged after reject")

	# 第 5 天：设置促销
	_set_day(w, 5)
	ok(e.is_promo_day(), "day 5 is promo day")
	var real_cake: float = e.get_effective_demand("cake")
	var real_bread: float = e.get_effective_demand("bread")
	w.queue_command(Protocol.CMD_SET_PROMO, {"item": "cake"})
	w.step()
	evs = w.drain_events()
	not_ok(_has_event(evs, Protocol.EVT_COMMAND_REJECTED), "valid promo accepted")
	eq(e.get_promo_item(), "cake")
	ok(_approx(e.get_effective_demand("cake"), real_cake * 1.8), "promo demand x1.8")
	ok(_approx(e.get_effective_demand("bread"), real_bread), "other item unaffected")

	# 促销价上限 0.9
	eq(e.get_price_mult("cake"), 1.0)
	eq(e.get_price("cake"), 20, "22 * 0.9 = 19.8 -> 20")
	w.queue_command(Protocol.CMD_SET_PRICE, {"item": "cake", "mult": 1.3})
	w.step()
	w.drain_events()
	ok(_approx(e.get_price_mult("cake"), 1.3), "mult stored above cap")
	eq(e.get_price("cake"), 20, "promo cap holds price at 0.9*base")
	w.queue_command(Protocol.CMD_SET_PRICE, {"item": "cake", "mult": 0.7})
	w.step()
	w.drain_events()
	eq(e.get_price("cake"), 15, "mult below cap: 22*0.7=15.4 -> 15")
	# 非促销商品不受上限影响
	w.queue_command(Protocol.CMD_SET_PRICE, {"item": "bread", "mult": 1.3})
	w.step()
	w.drain_events()
	eq(e.get_price("bread"), 10, "non-promo bread 8*1.3=10.4 -> 10")

	# 空字符串取消促销
	w.queue_command(Protocol.CMD_SET_PROMO, {"item": ""})
	w.step()
	w.drain_events()
	eq(e.get_promo_item(), "", "empty promo clears")
	eq(e.get_price("cake"), 15, "price uses mult only after clear")
	w.queue_command(Protocol.CMD_SET_PRICE, {"item": "cake", "mult": 1.0})
	w.step()
	w.drain_events()
	ok(_approx(e.get_effective_demand("cake"), real_cake), "demand back to normal after clear")

	# 促销日可选未知/非商品被拒
	w.queue_command(Protocol.CMD_SET_PROMO, {"item": "wheat"})
	w.step()
	evs = w.drain_events()
	ok(_has_event(evs, Protocol.EVT_COMMAND_REJECTED), "non-product promo rejected")
	eq(e.get_promo_item(), "")

	# 日终后促销清空
	w.queue_command(Protocol.CMD_SET_PROMO, {"item": "bread"})
	w.step()
	w.drain_events()
	eq(e.get_promo_item(), "bread")
	eq(e.get_price("bread"), 7, "bread promo price 8*0.9=7.2 -> 7")
	e.finalize_day(5)
	eq(e.get_promo_item(), "", "promo cleared at day end")
	eq(e.get_price("bread"), 10, "promo price cap removed after clear")
	_set_day(w, 6)
	eq(e.get_day(), 6, "day follows S10")
	ok(not e.is_promo_day(), "day 6 not promo")
	eq(e.get_price("bread"), 10, "promo price cap removed next day")

# ---------------------------------------------------------------------------
# 营销
# ---------------------------------------------------------------------------

func test_marketing_budget_and_factor() -> void:
	var w = _make_world(3)
	var e = _eco(w)
	var base_eff: float = e.get_effective_demand("bread")
	ok(_approx(e.get_marketing_factor(), 1.0), "initial marketing factor 1")

	w.queue_command(Protocol.CMD_SET_MARKETING, {"amount": 10})
	w.step()
	w.drain_events()
	eq(e.get_marketing_budget(), 10)
	ok(_approx(e.get_marketing_factor(), 1.06), "10 coins -> +6%")
	ok(_approx(e.get_effective_demand("bread"), base_eff * 1.06), "marketing applied to effective demand")
	ok(_approx(e.get_effective_demand("cake"), e.get_real_demand("cake") * 1.06), "marketing global for cake")

	# 钳制到 0..marketing_max
	w.queue_command(Protocol.CMD_SET_MARKETING, {"amount": 999})
	w.step()
	w.drain_events()
	eq(e.get_marketing_budget(), 50, "clamped to marketing_max 50")
	ok(_approx(e.get_marketing_factor(), 1.3), "50 coins -> +30%")
	w.queue_command(Protocol.CMD_SET_MARKETING, {"amount": -5})
	w.step()
	w.drain_events()
	eq(e.get_marketing_budget(), 0, "negative clamped to 0")
	ok(_approx(e.get_effective_demand("bread"), base_eff), "marketing 0 restores demand")

	# 日终扣营销费并记为成本
	w.queue_command(Protocol.CMD_SET_MARKETING, {"amount": 12})
	w.step()
	w.drain_events()
	var cash_before: int = e.get_cash()
	var report: Dictionary = e.finalize_day(1)
	eq(int(report["costs"]["marketing"]), 12, "marketing cost recorded")
	eq(int(report["cost_total"]), 12, "cost total includes marketing")
	eq(int(report["net_profit"]), -12, "net profit negative marketing")
	eq(e.get_cash(), cash_before - 12, "marketing charged at settlement")
	eq(int(report["cash"]), cash_before - 12)
	eq(e.get_marketing_budget(), 0, "marketing budget cleared at day end")
	ok(_approx(e.get_marketing_factor(), 1.0), "factor back to 1")

# ---------------------------------------------------------------------------
# 记账与日终结算
# ---------------------------------------------------------------------------

func test_ledger_and_finalize_day() -> void:
	var w = _make_world(11)
	var e = _eco(w)
	# 销售：面包 2 个 + 蛋糕 1 个临期半价（22 -> 11，折价损失 11）
	e.record_sale("bread", 8)
	e.record_sale("bread", 8)
	e.record_sale("cake", 11, 11)
	eq(e.get_cash(), 177, "sales credited to cash immediately")
	# 回收折现
	e.credit_recycle(3)
	eq(e.get_cash(), 180, "recycle credited to cash")
	# 成本：原料 7，工资 20（允许透支）
	ok(e.spend(7, false, "ingredients"), "ingredient spend")
	e.record_cost("wages", 20)
	ok(e.spend(20, true), "wage spend with force")
	eq(e.get_cash(), 153)
	# 流失
	e.record_lost_sale("out_of_stock", "bread")
	e.record_lost_sale("out_of_stock", "bread")
	e.record_lost_sale("checkout_full", "cake")
	e.record_lost_sale("no_route", "bread")
	# 营销 10（日终扣）
	w.queue_command(Protocol.CMD_SET_MARKETING, {"amount": 10})
	w.step()
	var evs: Array[Dictionary] = w.drain_events()
	not_ok(_has_event(evs, Protocol.EVT_COMMAND_REJECTED), "marketing cmd ok")

	var report: Dictionary = e.finalize_day(1)
	eq(int(report["day"]), 1)
	eq(int(report["revenue"]), 27, "revenue")
	eq(int(report["sold"]["bread"]), 2, "sold bread")
	eq(int(report["sold"]["cake"]), 1, "sold cake")
	eq(int(report["sales_by_item"]["bread"]), 16)
	eq(int(report["sales_by_item"]["cake"]), 11)
	eq(int(report["discount_loss"]), 11, "discount loss")
	eq(int(report["lost_sales"]["out_of_stock"]["bread"]), 2)
	eq(int(report["lost_sales"]["checkout_full"]["cake"]), 1)
	eq(int(report["lost_sales"]["no_route"]["bread"]), 1)
	eq(int(report["lost_by_reason"]["out_of_stock"]), 2)
	eq(int(report["lost_by_reason"]["checkout_full"]), 1)
	eq(int(report["lost_by_reason"]["no_route"]), 1)
	eq(int(report["lost_total"]), 4)
	eq(int(report["recycle_income"]), 3)
	eq(int(report["costs"]["ingredients"]), 7)
	eq(int(report["costs"]["wages"]), 20)
	eq(int(report["costs"]["marketing"]), 10)
	eq(int(report["cost_total"]), 37)
	eq(int(report["net_profit"]), -7, "27 + 3 - 37 = -7")
	eq(int(report["cash"]), 143, "cash after marketing: 153 - 10 = 143")
	eq(int(report["cash_balance"]), 143)
	eq(e.get_cash(), 143)
	ok(report["tips"] is Array, "tips is array")
	ok((report["tips"] as Array).is_empty(), "tips initially empty")

	# EVT_DAY_SETTLED 带 report
	evs = w.drain_events()
	var settled: Dictionary = _find_event(evs, Protocol.EVT_DAY_SETTLED)
	ok(not settled.is_empty(), "EVT_DAY_SETTLED emitted")
	if not settled.is_empty():
		ok(settled["payload"].has("report"), "payload has report")
		eq(int(settled["payload"]["report"]["net_profit"]), -7)
		eq(int(settled["payload"]["report"]["cash"]), 143)

	# get_last_report 保存并可独立修改
	var last: Dictionary = e.get_last_report()
	eq(int(last["revenue"]), 27)
	last["revenue"] = 999
	eq(int(e.get_last_report()["revenue"]), 27, "get_last_report returns copy")

	# 日终清账：新一天流水归零
	var r2: Dictionary = e.finalize_day(2)
	eq(int(r2["day"]), 2)
	eq(int(r2["revenue"]), 0)
	eq((r2["sold"] as Dictionary).size(), 0)
	eq(int(r2["lost_total"]), 0)
	eq(int(r2["discount_loss"]), 0)
	eq(int(r2["recycle_income"]), 0)
	eq(int(r2["costs"]["ingredients"]), 0)
	eq(int(r2["costs"]["wages"]), 0)
	eq(int(r2["costs"]["marketing"]), 0)
	eq(int(r2["cost_total"]), 0)
	eq(int(r2["net_profit"]), 0)
	eq(int(r2["cash"]), 143, "cash carries over")
	w.drain_events()

	# 同一天重复结算幂等
	var r2_again: Dictionary = e.finalize_day(2)
	eq(int(r2_again["cash"]), 143)
	ok(not _has_event(w.drain_events(), Protocol.EVT_DAY_SETTLED), "idempotent finalize emits no event")

func test_cost_category_aliases_and_negative_cash() -> void:
	var w = _make_world(5)
	var e = _eco(w)
	e.record_cost("raw", 4)      # -> ingredients
	e.record_cost("ingredients", 2)
	e.record_cost("salary", 9)   # -> wages
	e.record_cost("ad", 3)       # -> marketing
	e.add_cash(-200)
	eq(e.get_cash(), -50, "cash can be negative")
	var report: Dictionary = e.finalize_day(1)
	eq(int(report["costs"]["ingredients"]), 6)
	eq(int(report["costs"]["wages"]), 9)
	eq(int(report["costs"]["marketing"]), 3)
	eq(int(report["cost_total"]), 18)
	eq(int(report["net_profit"]), -18)
	eq(int(report["cash"]), -50)
	w.drain_events()

# ---------------------------------------------------------------------------
# to_dict / from_dict
# ---------------------------------------------------------------------------

func test_save_roundtrip() -> void:
	var w1 = _make_world(21)
	var e1 = _eco(w1)
	w1.queue_command(Protocol.CMD_SET_PRICE, {"item": "bread", "mult": 1.15})
	w1.step()
	w1.drain_events()
	_set_day(w1, 5)
	w1.queue_command(Protocol.CMD_SET_MARKETING, {"amount": 8})
	w1.queue_command(Protocol.CMD_SET_PROMO, {"item": "cake"})
	w1.step()
	w1.drain_events()
	e1.record_sale("cake", 15)
	e1.record_lost_sale("out_of_stock", "bread")
	e1.record_cost("ingredients", 5)
	e1.credit_recycle(2)
	e1.spend(4, true)
	var eff_before: float = e1.get_effective_demand("bread")
	var eff_cake_before: float = e1.get_effective_demand("cake")

	var snap: Dictionary = e1.to_dict()
	var w2 = _make_world(999)
	var e2 = _eco(w2)
	ok(e2.from_dict(snap), "from_dict live state")
	_set_day(w2, 5)  # 真实存读档中 S10 先于 S9 还原（SYSTEM_ORDER）
	eq(str(e2.to_dict()), str(snap), "live state roundtrip identical")
	eq(e2.get_cash(), e1.get_cash())
	eq(e2.get_day(), 5, "day restored")
	ok(_approx(e2.get_price_mult("bread"), 1.15))
	eq(e2.get_price("cake"), 20, "promo price cap restored")
	eq(e2.get_promo_item(), "cake")
	eq(e2.get_marketing_budget(), 8)
	ok(_approx(e2.get_effective_demand("bread"), eff_before), "cached real demand restored (bread)")
	ok(_approx(e2.get_effective_demand("cake"), eff_cake_before), "cached real demand restored (cake)")
	eq(str(e2.get_demand_board()), str(e1.get_demand_board()))

	# 结算后（含 last_report）往返
	var rep1: Dictionary = e1.finalize_day(5)
	var rep2: Dictionary = e2.finalize_day(5)
	eq(str(rep2), str(rep1), "same report after restore")
	var snap2: Dictionary = e1.to_dict()
	var w3 = _make_world(1234)
	var e3 = _eco(w3)
	ok(e3.from_dict(snap2), "from_dict after settlement")
	_set_day(w3, 6)
	eq(str(e3.to_dict()), str(snap2), "settled state roundtrip identical")
	eq(int(e3.get_last_report()["net_profit"]), int(rep1["net_profit"]))
	eq(int(e3.get_last_report()["cash"]), int(rep1["cash"]))
	eq(e3.get_day(), 6, "day after finalize restored")

	# 失败输入不得留下半截状态
	var cash_before: int = e3.get_cash()
	ok(e3.from_dict({}), "empty dict is a no-op")
	eq(e3.get_cash(), cash_before, "state unchanged after empty load")
	not_ok(e3.from_dict({"gold": 1}), "dict without cash rejected")
	not_ok(e3.from_dict({"cash": "abc"}), "bad cash type rejected")
	eq(e3.get_cash(), cash_before)
	not_ok(e3.from_dict({"cash": 10, "price_mults": "bad"}), "bad price_mults rejected")
	eq(e3.get_cash(), cash_before, "atomic: cash not committed on partial failure")
	not_ok(e3.from_dict({"cash": 10, "fallback_day": 0}), "bad day rejected")
	eq(e3.get_cash(), cash_before)

# ---------------------------------------------------------------------------
# 天数来源：S10 优先 / fallback 与 EVT_PHASE_CHANGED 同步
# ---------------------------------------------------------------------------

func test_s10_day_precedence_and_fallback() -> void:
	var w = _make_world(2)
	var e = _eco(w)
	# 覆盖为无 get_day() 的 S10 桩：模拟 S10 尚未实现查询接口 → 用 fallback
	w.add_system(NoDayStub.new())
	eq(e.get_day(), 1, "fallback day default 1 without S10.get_day")
	# 模拟 EVT_PHASE_CHANGED 转发
	e.notify_phase_changed({"day": 5, "phase": Protocol.PHASE_DAY, "prev_phase": Protocol.PHASE_NIGHT})
	eq(e.get_day(), 5, "phase_changed updates fallback day")
	ok(e.is_promo_day(), "day 5 promo after notify")
	e.finalize_day(5)
	eq(e.get_day(), 6, "finalize advances fallback from 5 to 6")
	w.drain_events()

	# 注入提供 get_day() 的 S10：以 S10 为准
	var fake = FakeDayCycle.new()
	fake.day = 10
	w.add_system(fake)  # 覆盖 _by_id["S10_day_cycle"]
	ok(w.get_system("S10_day_cycle") == fake, "fake S10 registered")
	eq(e.get_day(), 10, "S10 get_day takes precedence")
	ok(e.is_promo_day(), "S10 day 10 is promo day")
	var eff10: float = e.get_effective_demand("bread")
	ok(eff10 >= 20.0 * 0.9 - 1e-6 and eff10 <= 20.0 * 1.1 + 1e-6, "demand follows S10 day 10")
	e.notify_phase_changed({"day": 3})
	eq(e.get_day(), 10, "notify ignored while S10 provides day")
	# S10 天数变化后，step 使需求缓存失效
	fake.day = 11
	w.step()
	var eff11: float = e.get_effective_demand("bread")
	ok(eff11 >= 21.0 * 0.9 - 1e-6 and eff11 <= 21.0 * 1.1 + 1e-6, "cache invalidated when S10 day changes")
	w.drain_events()
