extends "res://src/tests/test_base.gd"
## S10 DayCycle 测试：默认时长、短周期、事件、日终结算顺序、查询 API、存档往返、S9 缺失防护。

const Protocol = preload("res://src/core/protocol.gd")
const SimWorld = preload("res://src/sim/world.gd")
const EventQueue = preload("res://src/core/event_queue.gd")

class _EconomyStub:
	extends "res://src/sim/system_base.gd"
	var calls: Array[int] = []
	var seen_day_at_finalize: Array[int] = []
	var world_ref = null
	func module_id() -> String:
		return "S9_economy"
	func setup(world) -> void:
		world_ref = world
	func finalize_day(day: int) -> Dictionary:
		calls.append(day)
		if world_ref != null and world_ref.has_method("get_system"):
			var dc = world_ref.get_system("S10_day_cycle")
			if dc != null and dc.has_method("get_day"):
				seen_day_at_finalize.append(dc.get_day())
		if world_ref != null and world_ref.get("events") != null:
			world_ref.events.emit(Protocol.EVT_DAY_SETTLED, {"report": {"day": day}})
		return {"day": day}

class _NoFinalizeDayEconomy:
	extends "res://src/sim/system_base.gd"
	func module_id() -> String:
		return "S9_economy"

class _FakeData:
	var bal: Dictionary
	func _init(p_bal: Dictionary) -> void:
		bal = p_bal
	func get_balance() -> Dictionary:
		return bal

class _FakeWorld:
	var data
	var events
	var s9 = null
	func _init(balance: Dictionary, economy) -> void:
		data = _FakeData.new(balance)
		events = EventQueue.new()
		s9 = economy
	func get_system(id: String):
		if id == "S9_economy":
			return s9
		return null

func _make_world(with_stub: bool = true):
	var w = SimWorld.new(1)
	w.setup("res://src/data")
	var stub = null
	if with_stub:
		stub = _EconomyStub.new()
		w.add_system(stub)
		stub.setup(w)
	return [w, stub]

func _phase_events(events: Array[Dictionary]) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e in events:
		if e["type"] == Protocol.EVT_PHASE_CHANGED:
			out.append(e["payload"])
	return out

func _drain_phase_events(w) -> Array[Dictionary]:
	return _phase_events(w.drain_events())

func test_initial_state_and_default_durations() -> void:
	var pair = _make_world(false)
	var w = pair[0]
	var dc = w.get_system("S10_day_cycle")
	ok(dc != null, "S10_day_cycle should be registered")
	eq(dc.module_id(), "S10_day_cycle")
	eq(dc.get_day(), 1, "initial day")
	eq(dc.get_phase(), Protocol.PHASE_NIGHT, "initial phase")
	eq(dc.get_phase_name(), "night", "initial phase name")
	eq(dc.get_phase_tick(), 0, "initial phase_tick")
	eq(dc.get_phase_ticks_total(), 6000, "night 600s * 10 = 6000 ticks")
	eq(dc.get_phase_progress(), 0.0, "initial progress")

func test_default_6000_tick_phase_switch() -> void:
	var pair = _make_world(true)
	var w = pair[0]
	var stub = pair[1]
	var dc = w.get_system("S10_day_cycle")
	# 6000 tick：NIGHT → DAY
	for i in 6000:
		w.step()
	eq(dc.get_phase(), Protocol.PHASE_DAY, "after 6000 ticks should be DAY")
	eq(dc.get_phase_name(), "day")
	eq(dc.get_day(), 1, "day stays 1 during day phase")
	eq(dc.get_phase_tick(), 0, "phase_tick reset after switch")
	eq(dc.get_phase_ticks_total(), 6000, "day 600s * 10 = 6000 ticks")
	var evs := _drain_phase_events(w)
	eq(evs.size(), 1, "exactly one phase event on night->day")
	eq(evs[0]["day"], 1)
	eq(evs[0]["phase"], Protocol.PHASE_DAY)
	eq(evs[0]["prev_phase"], Protocol.PHASE_NIGHT)
	eq(stub.calls.size(), 0, "finalize_day not called yet")

	# 再 6000 tick：DAY → 日终 → NIGHT(day=2)
	for i in 6000:
		w.step()
	eq(dc.get_phase(), Protocol.PHASE_NIGHT, "after another 6000 ticks should be NIGHT")
	eq(dc.get_phase_name(), "night")
	eq(dc.get_day(), 2, "day incremented to 2")
	eq(dc.get_phase_tick(), 0)
	eq(dc.get_phase_ticks_total(), 6000, "night duration again")
	evs = _drain_phase_events(w)
	eq(evs.size(), 1, "exactly one phase event on day->night")
	eq(evs[0]["day"], 2, "event day is the new current day")
	eq(evs[0]["phase"], Protocol.PHASE_NIGHT)
	eq(evs[0]["prev_phase"], Protocol.PHASE_DAY)
	eq(stub.calls.size(), 1, "finalize_day called once")
	eq(stub.calls[0], 1, "finalize_day called with old day 1")
	eq(stub.seen_day_at_finalize[0], 1, "during finalize S10 day is still the settled day")
	eq(w.get_system("S10_day_cycle"), dc)

func test_short_cycle_events_and_order() -> void:
	var pair = _make_world(true)
	var w = pair[0]
	var stub = pair[1]
	var dc = w.get_system("S10_day_cycle")
	dc.configure(3, 2)  # day=3 ticks, night=2 ticks
	eq(dc.get_phase_ticks_total(), 2, "configured night ticks")

	# tick 1：NIGHT 进度 1/2，无事件
	w.step()
	eq(dc.get_phase(), Protocol.PHASE_NIGHT)
	eq(dc.get_phase_tick(), 1)
	eq(_drain_phase_events(w).size(), 0, "no event mid-phase")

	# tick 2：NIGHT 结束 → DAY（day=1）
	w.step()
	eq(dc.get_phase(), Protocol.PHASE_DAY)
	eq(dc.get_day(), 1)
	eq(dc.get_phase_tick(), 0)
	eq(dc.get_phase_ticks_total(), 3, "configured day ticks")
	var evs := _drain_phase_events(w)
	eq(evs.size(), 1)
	eq(evs[0]["day"], 1)
	eq(evs[0]["phase"], Protocol.PHASE_DAY)
	eq(evs[0]["prev_phase"], Protocol.PHASE_NIGHT)

	# tick 3、4：DAY 进行中
	w.step()
	w.step()
	eq(dc.get_phase(), Protocol.PHASE_DAY, "still DAY at 2/3")
	eq(dc.get_phase_tick(), 2)
	eq(_drain_phase_events(w).size(), 0)
	eq(stub.calls.size(), 0)

	# tick 5：DAY 结束 → 日终结算 → day=2 → NIGHT
	w.step()
	eq(dc.get_phase(), Protocol.PHASE_NIGHT)
	eq(dc.get_day(), 2)
	eq(dc.get_phase_tick(), 0)
	var raw: Array[Dictionary] = w.drain_events()
	eq(stub.calls.size(), 1, "finalize_day called once")
	eq(stub.calls[0], 1)
	var phase_evs := _phase_events(raw)
	eq(phase_evs.size(), 1, "exactly one phase event per switch")
	eq(phase_evs[0]["day"], 2, "event day is the new day after finalize")
	eq(phase_evs[0]["phase"], Protocol.PHASE_NIGHT)
	eq(phase_evs[0]["prev_phase"], Protocol.PHASE_DAY)
	# 顺序：finalize_day 内部先发 EVT_DAY_SETTLED，之后 S10 才发 EVT_PHASE_CHANGED
	var settled_idx := -1
	var changed_idx := -1
	for i in raw.size():
		if raw[i]["type"] == Protocol.EVT_DAY_SETTLED and settled_idx < 0:
			settled_idx = i
		if raw[i]["type"] == Protocol.EVT_PHASE_CHANGED and changed_idx < 0:
			changed_idx = i
	ok(settled_idx >= 0, "stub should emit EVT_DAY_SETTLED")
	ok(changed_idx >= 0, "S10 should emit EVT_PHASE_CHANGED")
	ok(settled_idx < changed_idx, "DAY_SETTLED emitted before PHASE_CHANGED(day->night)")

func test_multiple_days_finalize_sequence() -> void:
	var pair = _make_world(true)
	var w = pair[0]
	var stub = pair[1]
	var dc = w.get_system("S10_day_cycle")
	dc.configure(2, 1)  # 每 3 tick 一天
	for i in 9:  # 3 天
		w.step()
	eq(dc.get_day(), 4, "after 3 full days day is 4")
	eq(dc.get_phase(), Protocol.PHASE_NIGHT)
	eq(stub.calls.size(), 3)
	eq(stub.calls, [1, 2, 3], "finalize_day called with 1,2,3 in order")
	var evs := _drain_phase_events(w)
	eq(evs.size(), 6, "3 nights->day + 3 days->night")
	eq(evs[0]["phase"], Protocol.PHASE_DAY)
	eq(evs[0]["day"], 1)
	eq(evs[1]["phase"], Protocol.PHASE_NIGHT)
	eq(evs[1]["day"], 2)
	eq(evs[2]["phase"], Protocol.PHASE_DAY)
	eq(evs[2]["day"], 2)
	eq(evs[3]["day"], 3)
	eq(evs[4]["day"], 3)
	eq(evs[5]["day"], 4)

func test_progress_zero_to_near_one() -> void:
	var pair = _make_world(false)
	var w = pair[0]
	var dc = w.get_system("S10_day_cycle")
	dc.configure(4, 4)  # day=4 ticks, night=4 ticks
	eq(dc.get_phase_progress(), 0.0, "progress at start")
	w.step()
	ok(is_equal_approx(dc.get_phase_progress(), 0.25), "progress 1/4")
	w.step()
	w.step()
	ok(is_equal_approx(dc.get_phase_progress(), 0.75), "progress 3/4")
	w.step()
	# 第 4 tick：NIGHT 结束，进入 DAY，进度归零
	eq(dc.get_phase(), Protocol.PHASE_DAY)
	eq(dc.get_phase_progress(), 0.0, "progress resets on new phase")
	w.step()
	w.step()
	w.step()
	ok(is_equal_approx(dc.get_phase_progress(), 0.75), "progress 3/4 in DAY")
	w.step()
	# 第 4 tick：DAY 结束 → 下一天 NIGHT
	eq(dc.get_phase(), Protocol.PHASE_NIGHT)
	eq(dc.get_day(), 2)
	eq(dc.get_phase_progress(), 0.0)
	# 接近 1：一个阶段内最后一 tick 前往 progress 接近 1
	dc.configure(100, 100)
	for i in 99:
		w.step()
	eq(dc.get_phase_tick(), 99)
	ok(dc.get_phase_progress() > 0.98 and dc.get_phase_progress() < 1.0, "progress near 1 before switch")
	w.step()
	eq(dc.get_phase(), Protocol.PHASE_DAY, "switched exactly at total")
	eq(dc.get_phase_progress(), 0.0)

func test_commands_are_ignored() -> void:
	var pair = _make_world(false)
	var w = pair[0]
	var dc = w.get_system("S10_day_cycle")
	not_ok(dc.handle_command(Protocol.CMD_PLACE_TILE, {"floor": 0, "x": 0, "y": 0}), "S10 does not claim place_tile")
	not_ok(dc.handle_command(&"any_unknown", {}), "S10 ignores unknown commands")
	not_ok(dc.handle_command(Protocol.CMD_SET_PRICE, {"item": "bread", "mult": 1.0}), "S10 does not claim set_price")
	dc.configure(3, 3)
	w.queue_command(&"any_unknown", {"a": 1})
	w.step()
	eq(dc.get_phase_tick(), 1, "command tick still advances phase")
	var evs: Array[Dictionary] = w.drain_events()
	var rejected := false
	for e in evs:
		if e["type"] == Protocol.EVT_COMMAND_REJECTED:
			rejected = true
	ok(rejected, "unhandled command rejected by world")

func test_to_dict_from_dict_roundtrip() -> void:
	var pair = _make_world(true)
	var w = pair[0]
	var dc = w.get_system("S10_day_cycle")
	dc.configure(5, 3)
	for i in 10:  # 第 1 天完整(3+5=8) + 第 2 天 NIGHT 2 tick
		w.step()
	eq(dc.get_day(), 2)
	eq(dc.get_phase(), Protocol.PHASE_NIGHT)
	eq(dc.get_phase_tick(), 2)
	var snap: Dictionary = dc.to_dict()
	var pair2 = _make_world(true)
	var dc2 = pair2[0].get_system("S10_day_cycle")
	ok(dc2.from_dict(snap), "from_dict should succeed")
	eq(str(dc2.to_dict()), str(snap), "to_dict/from_dict roundtrip equal")
	eq(dc2.get_day(), 2)
	eq(dc2.get_phase(), Protocol.PHASE_NIGHT)
	eq(dc2.get_phase_tick(), 2)
	eq(dc2.get_phase_ticks_total(), 3, "configured durations persisted")
	# 读档后继续推进与原系统一致
	for i in 7:
		w.step()
		pair2[0].step()
	eq(dc2.get_day(), dc.get_day(), "day matches after continued stepping")
	eq(dc2.get_phase(), dc.get_phase(), "phase matches after continued stepping")
	eq(dc2.get_phase_tick(), dc.get_phase_tick(), "tick matches after continued stepping")
	# world 汇总存档往返
	var wsnap: Dictionary = w.to_dict()
	var pair3 = _make_world(true)
	ok(pair3[0].from_dict(wsnap), "world from_dict should succeed")
	var dc3 = pair3[0].get_system("S10_day_cycle")
	eq(str(dc3.to_dict()), str(dc.to_dict()), "world save roundtrip for S10")

func test_from_dict_invalid_leaves_state_unchanged() -> void:
	var pair = _make_world(false)
	var dc = pair[0].get_system("S10_day_cycle")
	dc.configure(6, 4)
	dc.step(0)
	var before: Dictionary = dc.to_dict()
	not_ok(dc.from_dict({}), "empty dict rejected")
	not_ok(dc.from_dict({"day": 2, "phase": 1}), "missing phase_tick rejected")
	not_ok(dc.from_dict({"day": 0, "phase": 0, "phase_tick": 0}), "day<1 rejected")
	not_ok(dc.from_dict({"day": 1, "phase": 99, "phase_tick": 0}), "bad phase rejected")
	not_ok(dc.from_dict({"day": 1, "phase": 0, "phase_tick": -1}), "negative tick rejected")
	not_ok(dc.from_dict({"day": 1, "phase": 0, "phase_tick": 999}), "tick beyond duration rejected")
	not_ok(dc.from_dict({"day": 1, "phase": 0, "phase_tick": 0, "night_ticks": 0}), "non-positive duration rejected")
	eq(str(dc.to_dict()), str(before), "state unchanged after failed from_dict")

func test_balance_duration_and_missing_s9_safe() -> void:
	# 1) S9 为 null：安全跳过，不崩溃
	var fake = _FakeWorld.new({"tick_rate": 10, "day_seconds": 2, "night_seconds": 1}, null)
	var dc = load("res://src/sim/schedule/day_cycle_system.gd").new()
	dc.setup(fake)
	eq(dc.get_phase_ticks_total(), 10, "night_seconds 1 * 10 = 10 ticks from balance")
	for i in 10:
		dc.step(i)
	eq(dc.get_phase(), Protocol.PHASE_DAY)
	eq(dc.get_phase_ticks_total(), 20, "day_seconds 2 * 10 = 20 ticks from balance")
	for i in 20:
		dc.step(i)
	eq(dc.get_phase(), Protocol.PHASE_NIGHT)
	eq(dc.get_day(), 2, "day increments even when S9 missing")
	eq(_phase_events(fake.events.drain()).size(), 2)

	# 2) S9 存在但未实现 finalize_day：安全跳过
	var nofin = _NoFinalizeDayEconomy.new()
	var fake2 = _FakeWorld.new({"tick_rate": 10, "day_seconds": 1, "night_seconds": 1}, nofin)
	var dc2 = load("res://src/sim/schedule/day_cycle_system.gd").new()
	dc2.setup(fake2)
	for i in 20:
		dc2.step(i)
	eq(dc2.get_day(), 2, "day increments when S9 lacks finalize_day")
	eq(dc2.get_phase_tick(), 0)
