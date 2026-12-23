extends "res://src/tests/test_base.gd"

const Ids = preload("res://src/core/ids.gd")
const Rng = preload("res://src/core/rng.gd")
const CommandQueue = preload("res://src/core/command_queue.gd")
const EventQueue = preload("res://src/core/event_queue.gd")
const SimClock = preload("res://src/core/sim_clock.gd")

func test_ids_roundtrip() -> void:
	for combo in [[1, 0, 0], [5, 12345, 3], [15, 1048575, 255]]:
		var id: int = Ids.make(combo[0], combo[1], combo[2])
		eq(Ids.kind_of(id), combo[0], "kind")
		eq(Ids.index_of(id), combo[1], "index")
		eq(Ids.gen_of(id), combo[2], "gen")

func test_ids_distinct() -> void:
	ne(Ids.make(1, 0, 0), Ids.make(2, 0, 0))
	ne(Ids.make(1, 0, 0), Ids.make(1, 1, 0))
	ne(Ids.make(1, 0, 0), Ids.make(1, 0, 1))

func test_rng_deterministic() -> void:
	var a := Rng.new(42)
	var b := Rng.new(42)
	var sa := a.for_system("S2")
	var sb := b.for_system("S2")
	for i in 5:
		eq(sa.randi(), sb.randi(), "same seed & system")
	var other := Rng.new(43).for_system("S2")
	ne(Rng.new(42).for_system("S2").randi(), other.randi(), "different seed")
	var sys1 := Rng.new(42)
	ne(sys1.for_system("A").randi(), sys1.for_system("B").randi(), "independent streams")

func test_command_queue() -> void:
	var q := CommandQueue.new()
	q.push(&"a", {"x": 1})
	q.push(&"b")
	eq(q.pending_count(), 2)
	var items: Array[Dictionary] = q.drain()
	eq(items.size(), 2)
	eq(items[0]["type"], &"a")
	eq(items[0]["payload"]["x"], 1)
	eq(items[1]["payload"], {})
	eq(q.pending_count(), 0)

func test_event_queue_cap() -> void:
	var q := EventQueue.new()
	for i in EventQueue.MAX_PENDING + 5:
		q.emit(&"e", {"i": i})
	eq(q.pending_count(), EventQueue.MAX_PENDING)
	eq(q.dropped, 5)
	var items: Array[Dictionary] = q.drain()
	eq(items.size(), EventQueue.MAX_PENDING)
	eq(items[0]["payload"]["i"], 5, "oldest dropped")
	eq(q.pending_count(), 0)

func test_clock_speeds() -> void:
	var c := SimClock.new()
	var t := 0
	for i in 20:
		t += c.advance(0.05)
	eq(t, 10, "1x: 1s -> 10 ticks")
	c.set_speed(4)
	eq(c.advance(0.1), 4, "4x: 0.1s -> 4 ticks")
	c.set_speed(0)
	eq(c.advance(1.0), 0, "paused")
	c.set_speed(1)
	eq(c.advance(0.03), 0, "residual")
	eq(c.advance(0.07), 1, "residual completes tick")
