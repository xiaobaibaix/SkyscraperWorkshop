extends "res://src/tests/test_base.gd"

const Protocol = preload("res://src/core/protocol.gd")
const SimWorld = preload("res://src/sim/world.gd")
const ProbeSystem = preload("res://src/tests/_probe_system.gd")

func _has_event(events: Array[Dictionary], type: StringName) -> bool:
	for e in events:
		if e["type"] == type:
			return true
	return false

func test_setup_registers_fixed_order() -> void:
	var w = SimWorld.new(1)
	ok(w.setup("res://src/data"), "world setup failed")
	ok(w.is_ready())
	eq(w.systems.size(), 11)
	for i in Protocol.SYSTEM_ORDER.size():
		eq(w.systems[i].module_id(), Protocol.SYSTEM_ORDER[i], "order index %d" % i)
	eq(w.tick, 0)

func test_unhandled_command_rejected() -> void:
	var w = SimWorld.new(1)
	w.setup("res://src/data")
	w.queue_command(&"no_such_command", {"x": 1})
	w.step()
	var evs: Array[Dictionary] = w.drain_events()
	ok(_has_event(evs, Protocol.EVT_COMMAND_REJECTED), "should emit CommandRejected")
	eq(evs.size(), 1)
	eq(w.tick, 1)

func test_command_dispatch_and_events() -> void:
	var w = SimWorld.new(1)
	w.setup("res://src/data")
	var probe = ProbeSystem.new()
	w.add_system(probe)
	probe.setup(w)
	w.queue_command(&"probe_ping")
	w.step()
	var evs: Array[Dictionary] = w.drain_events()
	ok(_has_event(evs, &"probe_pong"), "handled command should emit event")
	not_ok(_has_event(evs, Protocol.EVT_COMMAND_REJECTED), "handled command must not be rejected")
	eq(w.drain_events().size(), 0, "drain clears queue")

func test_determinism_same_seed() -> void:
	var w1 = SimWorld.new(42)
	w1.setup("res://src/data")
	var p1 = ProbeSystem.new()
	w1.add_system(p1)
	p1.setup(w1)
	var w2 = SimWorld.new(42)
	w2.setup("res://src/data")
	var p2 = ProbeSystem.new()
	w2.add_system(p2)
	p2.setup(w2)
	for i in 100:
		w1.step()
		w2.step()
	eq(p1.value, p2.value)
	eq(str(w1.to_dict()), str(w2.to_dict()))
	eq(w1.tick, 100)
	ne(ProbeSystem.new().value, p1.value)

func test_save_roundtrip() -> void:
	var w = SimWorld.new(7)
	w.setup("res://src/data")
	var p = ProbeSystem.new()
	w.add_system(p)
	p.setup(w)
	for i in 30:
		w.step()
	var snapshot: Dictionary = w.to_dict()
	var w2 = SimWorld.new(999)
	w2.setup("res://src/data")
	var p2 = ProbeSystem.new()
	w2.add_system(p2)
	p2.setup(w2)
	ok(w2.from_dict(snapshot), "from_dict failed")
	eq(w2.tick, 30)
	eq(p2.value, p.value)
	not_ok(w2.from_dict({}), "missing systems should fail")
