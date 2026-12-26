extends "res://src/tests/test_base.gd"
## S1 GridLayout 单元测试。

const Protocol = preload("res://src/core/protocol.gd")
const SimWorld = preload("res://src/sim/world.gd")

class StubEconomy extends "res://src/sim/system_base.gd":
	var cash: int = 100000
	var spent: Array[int] = []

	func module_id() -> String:
		return "S9_economy"

	func spend(amount: int) -> bool:
		if amount <= 0:
			return true
		if amount > cash:
			return false
		cash -= amount
		spent.append(amount)
		return true

	func get_cash() -> int:
		return cash

class StubNoSpendEconomy extends "res://src/sim/system_base.gd":
	func module_id() -> String:
		return "S9_economy"

## cash < 0：注入无 spend 的 S9 桩（测试不扣款路径，且不依赖其它模块实现）；
## cash >= 0：注入带现金的记账桩。
func _make_world(cash: int = -1) -> SimWorld:
	var w = SimWorld.new(1)
	ok(w.setup("res://src/data"), "world setup failed")
	if cash >= 0:
		var econ := StubEconomy.new()
		econ.cash = cash
		w.add_system(econ)
	else:
		w.add_system(StubNoSpendEconomy.new())
	return w

func _grid(w: SimWorld):
	return w.get_system("S1_grid")

func _econ(w: SimWorld) -> StubEconomy:
	return w.get_system("S9_economy")

func _events_of(evs: Array[Dictionary], type: StringName) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e in evs:
		if e["type"] == type:
			out.append(e)
	return out

func _first_event(evs: Array[Dictionary], type: StringName) -> Dictionary:
	for e in evs:
		if e["type"] == type:
			return e
	return {}

# ---------------------------------------------------------------------------

func test_initial_floor_state() -> void:
	var w := _make_world()
	var g = _grid(w)
	eq(g.module_id(), "S1_grid")
	eq(g.get_floor_count(), 1)
	eq(g.get_floor_size(0), Vector2i(12, 8))
	eq(g.get_floor_size(-1), Vector2i.ZERO)
	eq(g.get_floor_size(1), Vector2i.ZERO)
	ok(g.in_bounds(0, Vector2i(0, 0)))
	ok(g.in_bounds(0, Vector2i(11, 7)))
	not_ok(g.in_bounds(0, Vector2i(12, 0)))
	not_ok(g.in_bounds(0, Vector2i(0, 8)))
	not_ok(g.in_bounds(0, Vector2i(-1, 0)))
	not_ok(g.in_bounds(1, Vector2i(0, 0)))
	eq(g.get_kind(0, Vector2i(0, 0)), Protocol.TILE_EMPTY)
	eq(g.get_dir(0, Vector2i(0, 0)), Protocol.DIR_NONE)
	eq(g.get_occupant(0, Vector2i(0, 0)), 0)
	eq(g.get_meta(0, Vector2i(0, 0)), {})
	# 初始层数据字段齐全
	var f: Dictionary = g.floors[0]
	ok(f.has("w") and f.has("h") and f.has("kind") and f.has("dir") and f.has("occupant") and f.has("meta"))
	eq(int(f["w"]), 12)
	eq(int(f["h"]), 8)
	eq(f["kind"].size(), 96)
	eq(f["occupant"].size(), 96)

func test_place_remove_and_events() -> void:
	var w := _make_world()
	var g = _grid(w)
	w.drain_events()
	var c := Vector2i(3, 4)
	ok(g.place(0, c, Protocol.TILE_BELT, Protocol.DIR_EAST), "place belt")
	eq(g.get_kind(0, c), Protocol.TILE_BELT)
	eq(g.get_dir(0, c), Protocol.DIR_EAST)
	var occ: int = g.get_occupant(0, c)
	ok(occ > 0, "occupant must be non-zero")
	var evs: Array[Dictionary] = w.drain_events()
	var placed := _events_of(evs, Protocol.EVT_TILE_PLACED)
	eq(placed.size(), 1)
	eq(placed[0]["payload"]["floor"], 0)
	eq(placed[0]["payload"]["cell"], c)
	eq(placed[0]["payload"]["kind"], Protocol.TILE_BELT)
	eq(placed[0]["payload"]["dir"], Protocol.DIR_EAST)
	eq(placed[0]["payload"]["meta"], {})

	# 占用拒绝
	var chk: Dictionary = g.can_place(0, c, Protocol.TILE_BELT, Protocol.DIR_NORTH)
	eq(chk["ok"], false)
	eq(chk["reason"], "occupied")
	not_ok(g.place(0, c, Protocol.TILE_WALKWAY, Protocol.DIR_NONE))
	eq(w.drain_events().size(), 0, "direct failed place emits no rejection")

	# 拆除
	ok(g.remove(0, c))
	eq(g.get_kind(0, c), Protocol.TILE_EMPTY)
	eq(g.get_dir(0, c), Protocol.DIR_NONE)
	eq(g.get_occupant(0, c), 0)
	evs = w.drain_events()
	var removed := _events_of(evs, Protocol.EVT_TILE_REMOVED)
	eq(removed.size(), 1)
	eq(removed[0]["payload"]["floor"], 0)
	eq(removed[0]["payload"]["cell"], c)
	eq(removed[0]["payload"]["kind"], Protocol.TILE_BELT)
	not_ok(g.remove(0, c), "cannot remove empty")
	not_ok(g.rotate(0, c), "cannot rotate empty")

	# 旋转循环（1×1 传送带）
	ok(g.place(0, c, Protocol.TILE_BELT, Protocol.DIR_NORTH))
	w.drain_events()
	ok(g.rotate(0, c))
	eq(g.get_dir(0, c), Protocol.DIR_EAST)
	ok(g.rotate(0, c))
	eq(g.get_dir(0, c), Protocol.DIR_SOUTH)
	ok(g.rotate(0, c))
	eq(g.get_dir(0, c), Protocol.DIR_WEST)
	ok(g.rotate(0, c))
	eq(g.get_dir(0, c), Protocol.DIR_NORTH)
	evs = w.drain_events()
	eq(_events_of(evs, Protocol.EVT_TILE_PLACED).size(), 4, "rotate notifies via TilePlaced")
	# 新放置的对象获得新 occupant
	var occ_a: int = g.get_occupant(0, Vector2i(1, 1))
	ok(g.place(0, Vector2i(1, 1), Protocol.TILE_BELT, Protocol.DIR_EAST))
	ne(g.get_occupant(0, Vector2i(1, 1)), occ_a)
	eq(occ_a, 0)

func test_out_of_bounds_and_invalid_kinds() -> void:
	var w := _make_world()
	var g = _grid(w)
	eq(g.can_place(-1, Vector2i(0, 0), Protocol.TILE_BELT, Protocol.DIR_EAST)["reason"], "invalid_floor")
	eq(g.can_place(1, Vector2i(0, 0), Protocol.TILE_BELT, Protocol.DIR_EAST)["reason"], "invalid_floor")
	eq(g.can_place(0, Vector2i(12, 0), Protocol.TILE_BELT, Protocol.DIR_EAST)["reason"], "out_of_bounds")
	eq(g.can_place(0, Vector2i(0, 8), Protocol.TILE_BELT, Protocol.DIR_EAST)["reason"], "out_of_bounds")
	eq(g.can_place(0, Vector2i(-1, 0), Protocol.TILE_BELT, Protocol.DIR_EAST)["reason"], "out_of_bounds")
	eq(g.can_place(0, Vector2i(0, 0), Protocol.TILE_EMPTY, Protocol.DIR_NORTH)["reason"], "invalid_kind")
	eq(g.can_place(0, Vector2i(0, 0), 999, Protocol.DIR_NORTH)["reason"], "invalid_kind")
	eq(g.can_place(0, Vector2i(0, 0), Protocol.TILE_BELT, Protocol.DIR_NONE)["reason"], "invalid_direction")
	eq(g.can_place(0, Vector2i(0, 0), Protocol.TILE_BELT, 4)["reason"], "invalid_direction")
	not_ok(g.place(0, Vector2i(12, 0), Protocol.TILE_BELT, Protocol.DIR_EAST))
	not_ok(g.place(0, Vector2i(0, 0), Protocol.TILE_EMPTY, Protocol.DIR_NORTH))
	# 机器必须给出有效机器 id
	eq(g.can_place(0, Vector2i(0, 0), Protocol.TILE_MACHINE, Protocol.DIR_NORTH, {})["reason"], "unknown_machine")
	eq(g.can_place(0, Vector2i(0, 0), Protocol.TILE_MACHINE, Protocol.DIR_NORTH, {"machine": "nope"})["reason"], "unknown_machine")
	eq(g.can_place(0, Vector2i(0, 0), Protocol.TILE_MACHINE, Protocol.DIR_NORTH, {"machine": "shelf"})["reason"], "unknown_machine")
	ok(g.can_place(0, Vector2i(0, 0), Protocol.TILE_MACHINE, Protocol.DIR_NORTH, {"machine": "mill"})["ok"])

func test_shelf_one_by_two() -> void:
	var w := _make_world(10000)
	var g = _grid(w)
	w.drain_events()
	var a := Vector2i(2, 2)
	var meta := {"tag": "shelf_a", "capacity": 16}
	ok(g.place(0, a, Protocol.TILE_SHELF, Protocol.DIR_EAST, meta), "place shelf")
	var second := Vector2i(3, 2)
	eq(g.get_kind(0, a), Protocol.TILE_SHELF)
	eq(g.get_kind(0, second), Protocol.TILE_SHELF)
	eq(g.get_dir(0, a), Protocol.DIR_EAST)
	eq(g.get_dir(0, second), Protocol.DIR_EAST)
	var occ: int = g.get_occupant(0, a)
	ok(occ > 0)
	eq(g.get_occupant(0, second), occ, "shelf cells share occupant")
	eq(g.get_meta(0, a), meta)
	eq(g.get_meta(0, second), meta, "meta accessible from second cell")
	eq(g.get_anchor(0, a), a)
	eq(g.get_anchor(0, second), a)
	eq(g.get_cells(0, second).size(), 2)
	eq(g.get_cells(0, second)[0], a)
	eq(g.get_cells(0, second)[1], second)
	eq(g.get_kind(0, Vector2i(2, 3)), Protocol.TILE_EMPTY)
	# 放置事件只有一条，cell 为锚点
	var evs: Array[Dictionary] = w.drain_events()
	var placed := _events_of(evs, Protocol.EVT_TILE_PLACED)
	eq(placed.size(), 1)
	eq(placed[0]["payload"]["cell"], a)
	eq(placed[0]["payload"]["meta"], meta)
	# 占用校验：两格都不能再放
	eq(g.can_place(0, second, Protocol.TILE_BELT, Protocol.DIR_EAST)["reason"], "occupied")
	eq(g.can_place(0, second, Protocol.TILE_SHELF, Protocol.DIR_EAST)["reason"], "occupied")
	# 货架第二格越界
	eq(g.can_place(0, Vector2i(11, 0), Protocol.TILE_SHELF, Protocol.DIR_EAST)["reason"], "out_of_bounds")
	eq(g.can_place(0, Vector2i(2, 7), Protocol.TILE_SHELF, Protocol.DIR_SOUTH)["reason"], "out_of_bounds")
	not_ok(g.place(0, Vector2i(11, 0), Protocol.TILE_SHELF, Protocol.DIR_EAST))

	# 旋转：EAST -> SOUTH，旧第二格清空，meta 保留
	w.drain_events()
	ok(g.rotate(0, a), "rotate shelf")
	eq(g.get_dir(0, a), Protocol.DIR_SOUTH)
	eq(g.get_dir(0, Vector2i(2, 3)), Protocol.DIR_SOUTH)
	eq(g.get_kind(0, Vector2i(2, 3)), Protocol.TILE_SHELF)
	eq(g.get_kind(0, second), Protocol.TILE_EMPTY)
	eq(g.get_occupant(0, second), 0)
	eq(g.get_occupant(0, Vector2i(2, 3)), occ)
	eq(g.get_meta(0, Vector2i(2, 3)), meta)
	eq(g.get_meta(0, a), meta)
	evs = w.drain_events()
	placed = _events_of(evs, Protocol.EVT_TILE_PLACED)
	eq(placed.size(), 1)
	eq(placed[0]["payload"]["cell"], a)
	eq(placed[0]["payload"]["dir"], Protocol.DIR_SOUTH)
	eq(placed[0]["payload"]["meta"], meta)

	# 通过第二格旋转：SOUTH -> WEST，锚点不变（第二格变为 (1,2)）
	ok(g.rotate(0, Vector2i(2, 3)))
	eq(g.get_dir(0, a), Protocol.DIR_WEST)
	eq(g.get_kind(0, Vector2i(1, 2)), Protocol.TILE_SHELF)
	eq(g.get_kind(0, Vector2i(2, 3)), Protocol.TILE_EMPTY)
	eq(g.get_anchor(0, Vector2i(1, 2)), a)

	# 旋转目标被占用时拒绝，状态不变
	ok(g.place(0, Vector2i(2, 1), Protocol.TILE_BELT, Protocol.DIR_EAST))
	not_ok(g.rotate(0, a), "blocked rotation must fail")
	eq(g.get_dir(0, a), Protocol.DIR_WEST)
	eq(g.get_kind(0, Vector2i(1, 2)), Protocol.TILE_SHELF)
	ok(g.remove(0, Vector2i(2, 1)))

	# 从第二格拆除：两格都释放，各发一条 TileRemoved
	w.drain_events()
	ok(g.remove(0, Vector2i(1, 2)))
	eq(g.get_kind(0, a), Protocol.TILE_EMPTY)
	eq(g.get_kind(0, Vector2i(1, 2)), Protocol.TILE_EMPTY)
	eq(g.get_occupant(0, a), 0)
	eq(g.get_meta(0, a), {})
	evs = w.drain_events()
	var removed := _events_of(evs, Protocol.EVT_TILE_REMOVED)
	eq(removed.size(), 2)
	var removed_cells: Array = [removed[0]["payload"]["cell"], removed[1]["payload"]["cell"]]
	ok(removed_cells.has(a), "anchor removal event")
	ok(removed_cells.has(Vector2i(1, 2)), "second cell removal event")

func test_vertical_belt_requires_adjacent_floor() -> void:
	var w := _make_world()
	var g = _grid(w)
	var c := Vector2i(5, 5)
	# 单层时上下都不存在
	var chk: Dictionary = g.can_place(0, c, Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP)
	eq(chk["ok"], false)
	eq(chk["reason"], "no_adjacent_floor")
	eq(g.can_place(0, c, Protocol.TILE_VERTICAL_BELT, Protocol.VERT_DOWN)["reason"], "no_adjacent_floor")
	not_ok(g.place(0, c, Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP))
	# 非法方向（垂直带只接受 0/1）
	eq(g.can_place(0, c, Protocol.TILE_VERTICAL_BELT, 2)["reason"], "invalid_direction")
	eq(g.can_place(0, c, Protocol.TILE_VERTICAL_BELT, Protocol.DIR_NONE)["reason"], "invalid_direction")

	# 加层后：0F 可向上（到 1F），不可向下；1F 可向下，不可向上
	ok(g.add_floor())
	eq(g.get_floor_count(), 2)
	eq(g.can_place(0, c, Protocol.TILE_VERTICAL_BELT, Protocol.VERT_DOWN)["reason"], "no_adjacent_floor")
	ok(g.can_place(0, c, Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP)["ok"])
	ok(g.place(0, c, Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP))
	eq(g.get_kind(0, c), Protocol.TILE_VERTICAL_BELT)
	eq(g.get_dir(0, c), Protocol.VERT_UP)
	# 另一列 c2：1F 可向下（通向 0F 空格），不可向上
	var c2 := Vector2i(6, 5)
	ok(g.can_place(1, c2, Protocol.TILE_VERTICAL_BELT, Protocol.VERT_DOWN)["ok"])
	eq(g.can_place(1, c2, Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP)["reason"], "no_adjacent_floor")
	ok(g.place(1, c2, Protocol.TILE_VERTICAL_BELT, Protocol.VERT_DOWN))
	eq(g.get_dir(1, c2), Protocol.VERT_DOWN)
	# 旋转：0F c 切到 DOWN 缺下层 -> 失败且方向不变；1F c2 切到 UP 缺上层 -> 失败
	not_ok(g.rotate(0, c), "no lower floor")
	eq(g.get_dir(0, c), Protocol.VERT_UP)
	not_ok(g.rotate(1, c2), "no upper floor")
	eq(g.get_dir(1, c2), Protocol.VERT_DOWN)
	# 加到 3 层后 1F c2 可切到 UP（0F c2 为空 → 可放；再切回 DOWN 也合法）
	ok(g.add_floor())
	eq(g.get_floor_count(), 3)
	ok(g.rotate(1, c2))
	eq(g.get_dir(1, c2), Protocol.VERT_UP)
	ok(g.rotate(1, c2))
	eq(g.get_dir(1, c2), Protocol.VERT_DOWN)

func test_vertical_belt_corresponding_cell_only_vertical() -> void:
	var w := _make_world(100000)
	var g = _grid(w)
	ok(g.add_floor())
	ok(g.add_floor())
	var c := Vector2i(3, 3)
	# 0F c 放上行带：对应格 = 1F c（竖井上格）
	ok(g.place(0, c, Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP))
	ok(g.is_vertical_belt_only_cell(1, c), "cell above an up belt is a vertical-belt-only cell")
	not_ok(g.is_vertical_belt_only_cell(2, c), "two floors above is not restricted")
	not_ok(g.is_vertical_belt_only_cell(0, c), "the belt's own cell is not a corresponding cell")
	# 对应格只能放垂直带：平带/分流器/合流器/货架都被拒
	for k in [Protocol.TILE_BELT, Protocol.TILE_SPLITTER, Protocol.TILE_MERGER, Protocol.TILE_SHELF]:
		var chk: Dictionary = g.can_place(1, c, int(k), Protocol.DIR_EAST, {})
		not_ok(bool(chk.get("ok", true)), "kind %d rejected on the corresponding cell" % int(k))
		eq(String(chk.get("reason", "")), "vertical_belt_only", "reason for kind %d" % int(k))
	not_ok(g.place(1, c, Protocol.TILE_BELT, Protocol.DIR_EAST), "flat belt cannot be placed above an up belt")
	eq(g.get_kind(1, c), Protocol.TILE_EMPTY, "corresponding cell stays empty")
	# 货架第二格落在对应格也不行；第二格不在对应格则正常
	var sh: Dictionary = g.can_place(1, Vector2i(2, 3), Protocol.TILE_SHELF, Protocol.DIR_EAST, {})
	not_ok(bool(sh.get("ok", true)), "shelf whose second cell is the corresponding cell is rejected")
	eq(String(sh.get("reason", "")), "vertical_belt_only", "shelf second-cell reason")
	ok(g.place(1, Vector2i(1, 3), Protocol.TILE_SHELF, Protocol.DIR_EAST), "shelf fully outside the corresponding cell is ok")
	# 反向垂直带（1F DOWN 朝向 0F）与下方上行带冲突
	var rev: Dictionary = g.can_place(1, c, Protocol.TILE_VERTICAL_BELT, Protocol.VERT_DOWN)
	not_ok(bool(rev.get("ok", true)), "opposite-direction vertical belt in the same shaft is rejected")
	eq(String(rev.get("reason", "")), "vertical_belt_only", "opposite direction reason")
	# 同向垂直带可以续接竖井
	ok(g.place(1, c, Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP), "same-direction vertical belt continues the shaft")
	ok(g.is_vertical_belt_only_cell(2, c), "cell above the 1F up belt is the new corresponding cell")
	not_ok(g.place(2, c, Protocol.TILE_BELT, Protocol.DIR_EAST), "flat belt still rejected on the shaft top cell")
	eq(String(g.can_place(2, c, Protocol.TILE_VERTICAL_BELT, Protocol.VERT_DOWN, {}).get("reason", "")), "vertical_belt_only", "down belt on top of an up shaft rejected")
	# 1F c 是上行带对应格：旋转成 DOWN 被拒，方向不变
	not_ok(g.rotate(1, c), "rotating the upper segment to DOWN conflicts with the lower UP segment")
	eq(g.get_dir(1, c), Protocol.VERT_UP, "dir unchanged after rejected rotate")
	# 下行带的对应格在下一层：2F (5,5) DOWN → 1F (5,5) 只能放同向垂直带
	ok(g.place(2, Vector2i(5, 5), Protocol.TILE_VERTICAL_BELT, Protocol.VERT_DOWN), "place down belt on 2F")
	ok(g.is_vertical_belt_only_cell(1, Vector2i(5, 5)), "cell below a down belt is a vertical-belt-only cell")
	ok(g.place(1, Vector2i(4, 5), Protocol.TILE_SHELF, Protocol.DIR_NORTH), "shelf at 1F (4,5) facing north occupies (4,5)+(4,4)")
	not_ok(g.rotate(1, Vector2i(4, 5)), "rotating shelf so its second cell lands on the corresponding cell (5,5) is rejected")
	eq(g.get_dir(1, Vector2i(4, 5)), Protocol.DIR_NORTH, "shelf dir unchanged after rejected rotate")
	eq(String(g.can_place(1, Vector2i(5, 5), Protocol.TILE_BELT, Protocol.DIR_EAST, {}).get("reason", "")), "vertical_belt_only", "flat belt rejected below a down belt")
	eq(String(g.can_place(1, Vector2i(5, 5), Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP, {}).get("reason", "")), "vertical_belt_only", "opposite direction rejected below a down belt")
	ok(g.place(1, Vector2i(5, 5), Protocol.TILE_VERTICAL_BELT, Protocol.VERT_DOWN), "same-direction down belt continues the shaft downward")
	ok(g.is_vertical_belt_only_cell(0, Vector2i(5, 5)), "0F (5,5) becomes the corresponding cell of the down shaft")
	not_ok(g.place(0, Vector2i(5, 5), Protocol.TILE_BELT, Protocol.DIR_EAST), "flat belt rejected at the bottom corresponding cell")
	# 垂直带不能落在已有平带的下方/上方：1F DOWN 的对应格 0F (6,6) 已有平带 → 拒绝
	ok(g.place(0, Vector2i(6, 6), Protocol.TILE_BELT, Protocol.DIR_EAST), "place flat belt at 0F (6,6)")
	eq(String(g.can_place(1, Vector2i(6, 6), Protocol.TILE_VERTICAL_BELT, Protocol.VERT_DOWN, {}).get("reason", "")), "vertical_belt_only", "down belt cannot land on a flat belt below")
	eq(String(g.can_place(0, Vector2i(6, 6), Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP, {}).get("reason", "")), "occupied", "occupied cell still reports occupied")
	# 拆除竖井中段后对应格解除限制：拆掉 2F/1F (5,5) 的下行带后，0F (5,5) 可以放平带
	ok(g.remove(2, Vector2i(5, 5)), "remove 2F down segment")
	ok(g.is_vertical_belt_only_cell(1, Vector2i(5, 5)) == false, "1F (5,5) no longer restricted once the 2F down belt is gone")
	ok(g.remove(1, Vector2i(5, 5)), "remove 1F down segment")
	not_ok(g.is_vertical_belt_only_cell(0, Vector2i(5, 5)), "0F (5,5) restriction lifted after the down shaft is removed")
	ok(g.place(0, Vector2i(5, 5), Protocol.TILE_BELT, Protocol.DIR_EAST), "flat belt allowed again at 0F (5,5)")

func test_direction_and_tile_rules() -> void:
	var w := _make_world(10000)
	var g = _grid(w)
	# 动线格无方向，不可旋转
	var wc := Vector2i(0, 0)
	ok(g.place(0, wc, Protocol.TILE_WALKWAY, Protocol.DIR_NONE))
	eq(g.get_kind(0, wc), Protocol.TILE_WALKWAY)
	eq(g.get_dir(0, wc), Protocol.DIR_NONE)
	not_ok(g.rotate(0, wc), "walkway not rotatable")
	# 同格不能混放物流格（占用）
	eq(g.can_place(0, wc, Protocol.TILE_BELT, Protocol.DIR_EAST)["reason"], "occupied")
	# 入口/出口/扶梯/收银台 可放
	ok(g.place(0, Vector2i(1, 0), Protocol.TILE_ENTRANCE, Protocol.DIR_NONE))
	ok(g.place(0, Vector2i(2, 0), Protocol.TILE_EXIT, Protocol.DIR_NONE))
	ok(g.place(0, Vector2i(3, 0), Protocol.TILE_ESCALATOR, Protocol.DIR_NONE))
	ok(g.place(0, Vector2i(4, 0), Protocol.TILE_CHECKOUT, Protocol.DIR_NONE))
	ok(g.place(0, Vector2i(5, 0), Protocol.TILE_AUTO_CHECKOUT, Protocol.DIR_NONE))
	for x in range(1, 6):
		eq(g.get_dir(0, Vector2i(x, 0)), Protocol.DIR_NONE)
		not_ok(g.rotate(0, Vector2i(x, 0)))

	# 机器与 meta
	var mc := Vector2i(2, 2)
	var mmeta := {"machine": "mill", "note": "m1"}
	ok(g.place(0, mc, Protocol.TILE_MACHINE, Protocol.DIR_SOUTH, mmeta))
	eq(g.get_kind(0, mc), Protocol.TILE_MACHINE)
	eq(g.get_dir(0, mc), Protocol.DIR_SOUTH)
	eq(g.get_meta(0, mc), mmeta)
	# get_meta 返回副本，外部修改不影响内部
	var mm: Dictionary = g.get_meta(0, mc)
	mm["note"] = "hacked"
	eq(g.get_meta(0, mc)["note"], "m1")
	# 货源（无 meta 也可放）
	ok(g.place(0, Vector2i(3, 2), Protocol.TILE_SOURCE, Protocol.DIR_WEST, {"goods": "wheat"}))
	eq(g.get_dir(0, Vector2i(3, 2)), Protocol.DIR_WEST)
	eq(g.get_meta(0, Vector2i(3, 2)), {"goods": "wheat"})
	# 分流/合流
	ok(g.place(0, Vector2i(4, 2), Protocol.TILE_SPLITTER, Protocol.DIR_EAST))
	ok(g.place(0, Vector2i(5, 2), Protocol.TILE_MERGER, Protocol.DIR_EAST))
	ok(g.rotate(0, Vector2i(4, 2)))
	eq(g.get_dir(0, Vector2i(4, 2)), Protocol.DIR_SOUTH)
	# 回收设施
	ok(g.place(0, Vector2i(6, 2), Protocol.TILE_RECYCLE_SCRAP, Protocol.DIR_NORTH))
	ok(g.place(0, Vector2i(7, 2), Protocol.TILE_RECYCLE_CASH, Protocol.DIR_NORTH))

func test_add_floor_cost_and_state() -> void:
	var w := _make_world(10000)
	var g = _grid(w)
	var econ := _econ(w)
	w.drain_events()
	eq(g.get_add_floor_cost(), 500)
	ok(g.add_floor(), "add 2F")
	eq(g.get_floor_count(), 2)
	eq(econ.cash, 9500)
	eq(econ.spent, [500])
	eq(g.get_floor_size(1), Vector2i(12, 8))
	ok(g.in_bounds(1, Vector2i(11, 7)))
	ok(g.in_bounds(1, Vector2i(0, 0)))
	eq(g.get_kind(1, Vector2i(0, 0)), Protocol.TILE_EMPTY)
	# 新层与 1F 独立
	ok(g.place(1, Vector2i(1, 1), Protocol.TILE_BELT, Protocol.DIR_EAST))
	eq(g.get_kind(1, Vector2i(1, 1)), Protocol.TILE_BELT)
	eq(g.get_kind(0, Vector2i(1, 1)), Protocol.TILE_EMPTY)
	var evs: Array[Dictionary] = w.drain_events()
	var added := _events_of(evs, Protocol.EVT_FLOOR_ADDED)
	eq(added.size(), 1)
	eq(added[0]["payload"]["floor"], 1)

	eq(g.get_add_floor_cost(), 1500)
	ok(g.add_floor())
	eq(econ.cash, 8000)
	eq(g.get_add_floor_cost(), 4000)
	ok(g.add_floor())
	eq(econ.cash, 4000)
	eq(g.get_floor_count(), 4)
	eq(econ.spent, [500, 1500, 4000])

func test_add_floor_no_cash_and_no_economy() -> void:
	# 钱不够：拒绝且不改变状态
	var w := _make_world(499)
	var g = _grid(w)
	var econ := _econ(w)
	w.drain_events()
	not_ok(g.add_floor(), "insufficient cash")
	eq(g.get_floor_count(), 1)
	eq(econ.cash, 499)
	eq(econ.spent.size(), 0)
	var evs: Array[Dictionary] = w.drain_events()
	var rejected := _events_of(evs, Protocol.EVT_COMMAND_REJECTED)
	eq(rejected.size(), 1)
	eq(rejected[0]["payload"]["type"], Protocol.CMD_ADD_FLOOR)
	eq(rejected[0]["payload"]["reason"], "no_cash")

	# S9 不存在/未实现（无 spend 方法）：视为不扣款成功
	var w2 := _make_world()
	w2.add_system(StubNoSpendEconomy.new())
	var g2 = _grid(w2)
	ok(g2.add_floor(), "no economy should still allow add_floor")
	eq(g2.get_floor_count(), 2)

func test_expand_floor_cost_and_state() -> void:
	var w := _make_world(10000)
	var g = _grid(w)
	var econ := _econ(w)
	var mc := Vector2i(0, 0)
	ok(g.place(0, mc, Protocol.TILE_MACHINE, Protocol.DIR_NORTH, {"machine": "mill"}))
	var mill_occ: int = g.get_occupant(0, mc)
	var sa := Vector2i(4, 4)
	ok(g.place(0, sa, Protocol.TILE_SHELF, Protocol.DIR_EAST, {"tag": "s"}))
	var bc := Vector2i(11, 7)
	ok(g.place(0, bc, Protocol.TILE_BELT, Protocol.DIR_WEST))
	# mill 60 + shelf 40 + belt 0 = 100
	eq(econ.cash, 9900)
	w.drain_events()

	eq(g.get_expand_cost(0), 300)
	ok(g.expand_floor(0), "first expand")
	eq(g.get_floor_size(0), Vector2i(16, 12))
	eq(econ.cash, 9600)
	eq(econ.spent[econ.spent.size() - 1], 300)
	# 旧格整体平移 (+2,+2)，旧坐标清空
	eq(g.get_kind(0, Vector2i(0, 0)), Protocol.TILE_EMPTY)
	var m2 := Vector2i(2, 2)
	eq(g.get_kind(0, m2), Protocol.TILE_MACHINE)
	eq(g.get_dir(0, m2), Protocol.DIR_NORTH)
	eq(g.get_occupant(0, m2), mill_occ)
	eq(g.get_meta(0, m2), {"machine": "mill"})
	eq(g.get_kind(0, Vector2i(6, 6)), Protocol.TILE_SHELF)
	eq(g.get_kind(0, Vector2i(7, 6)), Protocol.TILE_SHELF)
	eq(g.get_meta(0, Vector2i(7, 6)), {"tag": "s"})
	eq(g.get_kind(0, Vector2i(13, 9)), Protocol.TILE_BELT)
	eq(g.get_dir(0, Vector2i(13, 9)), Protocol.DIR_WEST)
	# 新边界可用
	ok(g.in_bounds(0, Vector2i(15, 11)))
	ok(g.place(0, Vector2i(15, 11), Protocol.TILE_BELT, Protocol.DIR_EAST))
	eq(g.get_kind(0, Vector2i(15, 11)), Protocol.TILE_BELT)
	var evs: Array[Dictionary] = w.drain_events()
	var expanded := _events_of(evs, Protocol.EVT_FLOOR_EXPANDED)
	eq(expanded.size(), 1)
	eq(expanded[0]["payload"]["floor"], 0)
	eq(expanded[0]["payload"]["w"], 16)
	eq(expanded[0]["payload"]["h"], 12)

	# 第二档：300 * 1.5 = 450
	eq(g.get_expand_cost(0), 450)
	var cash_before: int = econ.cash
	ok(g.expand_floor(0), "second expand")
	eq(g.get_floor_size(0), Vector2i(20, 16))
	eq(econ.cash, cash_before - 450)
	eq(g.get_kind(0, Vector2i(4, 4)), Protocol.TILE_MACHINE)
	eq(g.get_meta(0, Vector2i(9, 8)), {"tag": "s"})
	eq(g.get_kind(0, Vector2i(15, 11)), Protocol.TILE_BELT)
	eq(g.get_kind(0, Vector2i(17, 13)), Protocol.TILE_BELT)

	# 无效楼层
	var cash2: int = econ.cash
	not_ok(g.expand_floor(3))
	not_ok(g.expand_floor(-1))
	eq(econ.cash, cash2)
	# 扩面积不影响其它层
	ok(g.add_floor())
	eq(g.get_floor_size(1), Vector2i(20, 16), "new floor matches base floor 0 size")

func test_expand_floor_no_cash() -> void:
	var w := _make_world(299)
	var g = _grid(w)
	var econ := _econ(w)
	w.drain_events()
	not_ok(g.expand_floor(0))
	eq(g.get_floor_size(0), Vector2i(12, 8))
	eq(econ.cash, 299)
	eq(econ.spent.size(), 0)
	var rejected := _events_of(w.drain_events(), Protocol.EVT_COMMAND_REJECTED)
	eq(rejected.size(), 1)
	eq(rejected[0]["payload"]["type"], Protocol.CMD_EXPAND_FLOOR)
	eq(rejected[0]["payload"]["reason"], "no_cash")
	# 无效楼层通过命令拒绝（原因 invalid_floor）
	w.queue_command(Protocol.CMD_EXPAND_FLOOR, {"floor": 2})
	w.step()
	rejected = _events_of(w.drain_events(), Protocol.EVT_COMMAND_REJECTED)
	eq(rejected.size(), 1)
	eq(rejected[0]["payload"]["reason"], "invalid_floor")
	# 直接调用无效楼层返回 false 且状态不变
	not_ok(g.expand_floor(2))
	eq(g.get_floor_size(0), Vector2i(12, 8))

func test_tile_costs_and_no_refund() -> void:
	var w := _make_world(1000)
	var g = _grid(w)
	var econ := _econ(w)
	w.drain_events()
	# 平面带免费
	ok(g.place(0, Vector2i(0, 0), Protocol.TILE_BELT, Protocol.DIR_EAST))
	eq(econ.cash, 1000)
	eq(econ.spent.size(), 0)
	# 动线格价格来自 route_tiles.json
	ok(g.place(0, Vector2i(1, 0), Protocol.TILE_WALKWAY, Protocol.DIR_NONE))
	ok(g.place(0, Vector2i(2, 0), Protocol.TILE_ENTRANCE, Protocol.DIR_NONE))
	ok(g.place(0, Vector2i(3, 0), Protocol.TILE_EXIT, Protocol.DIR_NONE))
	ok(g.place(0, Vector2i(4, 0), Protocol.TILE_ESCALATOR, Protocol.DIR_NONE))
	ok(g.place(0, Vector2i(5, 0), Protocol.TILE_CHECKOUT, Protocol.DIR_NONE))
	ok(g.place(0, Vector2i(6, 0), Protocol.TILE_AUTO_CHECKOUT, Protocol.DIR_NONE))
	# 2 + 30 + 30 + 80 + 60 + 120 = 322
	eq(econ.cash, 1000 - 322)
	# 设备价格来自 machines.json
	ok(g.place(0, Vector2i(0, 1), Protocol.TILE_SOURCE, Protocol.DIR_EAST))  # 20
	ok(g.place(0, Vector2i(1, 1), Protocol.TILE_MACHINE, Protocol.DIR_EAST, {"machine": "mill"}))  # 60
	ok(g.place(0, Vector2i(2, 1), Protocol.TILE_MACHINE, Protocol.DIR_EAST, {"machine": "bread_oven"}))  # 120
	ok(g.place(0, Vector2i(3, 1), Protocol.TILE_SHELF, Protocol.DIR_EAST))  # 40
	ok(g.place(0, Vector2i(5, 1), Protocol.TILE_SPLITTER, Protocol.DIR_EAST))  # 15
	ok(g.place(0, Vector2i(6, 1), Protocol.TILE_MERGER, Protocol.DIR_EAST))  # 15
	ok(g.place(0, Vector2i(7, 1), Protocol.TILE_RECYCLE_SCRAP, Protocol.DIR_EAST))  # 80
	ok(g.place(0, Vector2i(8, 1), Protocol.TILE_RECYCLE_CASH, Protocol.DIR_EAST))  # 60
	# 20+60+120+40+15+15+80+60 = 410
	eq(econ.cash, 1000 - 322 - 410)

	# 校验失败/钱不够时不扣款
	var cash_before: int = econ.cash
	not_ok(g.place(0, Vector2i(0, 0), Protocol.TILE_MACHINE, Protocol.DIR_EAST, {"machine": "cake_oven"}))
	eq(econ.cash, cash_before, "occupied failure must not spend")
	# 拆除不返还
	ok(g.remove(0, Vector2i(2, 1)))
	eq(econ.cash, cash_before, "remove must not refund")
	# can_place 不扣款
	var chk: Dictionary = g.can_place(0, Vector2i(10, 5), Protocol.TILE_MACHINE, Protocol.DIR_EAST, {"machine": "cake_oven"})
	ok(chk["ok"])
	eq(econ.cash, cash_before)

	# 钱不够：拒绝放置并发出 CommandRejected{reason: "no_cash"}
	econ.cash = 10
	w.drain_events()
	not_ok(g.place(0, Vector2i(10, 5), Protocol.TILE_MACHINE, Protocol.DIR_EAST, {"machine": "cake_oven"}))
	eq(g.get_kind(0, Vector2i(10, 5)), Protocol.TILE_EMPTY)
	eq(econ.cash, 10)
	var rejected := _events_of(w.drain_events(), Protocol.EVT_COMMAND_REJECTED)
	eq(rejected.size(), 1)
	eq(rejected[0]["payload"]["reason"], "no_cash")

func test_commands_emit_events_and_rejections() -> void:
	var w := _make_world(1000)
	var g = _grid(w)
	var econ := _econ(w)
	w.drain_events()

	# 放置成功（cell 可用 Vector2i / 数组 / 字典）
	w.queue_command(Protocol.CMD_PLACE_TILE, {"floor": 0, "cell": Vector2i(1, 1), "kind": Protocol.TILE_BELT, "dir": Protocol.DIR_SOUTH, "meta": {}})
	# 同格再放 -> 拒绝 occupied
	w.queue_command(Protocol.CMD_PLACE_TILE, {"floor": 0, "cell": [1, 1], "kind": Protocol.TILE_BELT, "dir": Protocol.DIR_SOUTH})
	# 数组坐标放置 walkway（扣 2）
	w.queue_command(Protocol.CMD_PLACE_TILE, {"floor": 0, "cell": {"x": 9, "y": 6}, "kind": Protocol.TILE_WALKWAY, "meta": {}})
	w.step()
	var evs: Array[Dictionary] = w.drain_events()
	var placed := _events_of(evs, Protocol.EVT_TILE_PLACED)
	eq(placed.size(), 2)
	eq(placed[0]["payload"]["cell"], Vector2i(1, 1))
	eq(placed[0]["payload"]["dir"], Protocol.DIR_SOUTH)
	eq(placed[1]["payload"]["cell"], Vector2i(9, 6))
	eq(placed[1]["payload"]["kind"], Protocol.TILE_WALKWAY)
	eq(placed[1]["payload"]["dir"], Protocol.DIR_NONE)
	var rejected := _events_of(evs, Protocol.EVT_COMMAND_REJECTED)
	eq(rejected.size(), 1)
	eq(rejected[0]["payload"]["type"], Protocol.CMD_PLACE_TILE)
	eq(rejected[0]["payload"]["reason"], "occupied")
	eq(econ.cash, 998)

	# 旋转命令
	w.queue_command(Protocol.CMD_ROTATE_TILE, {"floor": 0, "cell": Vector2i(1, 1)})
	w.step()
	eq(g.get_dir(0, Vector2i(1, 1)), Protocol.DIR_WEST)
	evs = w.drain_events()
	placed = _events_of(evs, Protocol.EVT_TILE_PLACED)
	eq(placed.size(), 1)
	eq(placed[0]["payload"]["dir"], Protocol.DIR_WEST)
	# 旋转空格 -> 拒绝 empty
	w.queue_command(Protocol.CMD_ROTATE_TILE, {"floor": 0, "cell": Vector2i(0, 0)})
	w.step()
	rejected = _events_of(w.drain_events(), Protocol.EVT_COMMAND_REJECTED)
	eq(rejected.size(), 1)
	eq(rejected[0]["payload"]["type"], Protocol.CMD_ROTATE_TILE)
	eq(rejected[0]["payload"]["reason"], "empty")
	# 旋转动线格 -> 拒绝 not_rotatable
	w.queue_command(Protocol.CMD_ROTATE_TILE, {"floor": 0, "cell": Vector2i(9, 6)})
	w.step()
	rejected = _events_of(w.drain_events(), Protocol.EVT_COMMAND_REJECTED)
	eq(rejected.size(), 1)
	eq(rejected[0]["payload"]["reason"], "not_rotatable")

	# 拆除命令
	w.queue_command(Protocol.CMD_REMOVE_TILE, {"floor": 0, "cell": Vector2i(1, 1)})
	w.step()
	eq(g.get_kind(0, Vector2i(1, 1)), Protocol.TILE_EMPTY)
	evs = w.drain_events()
	var removed := _events_of(evs, Protocol.EVT_TILE_REMOVED)
	eq(removed.size(), 1)
	eq(removed[0]["payload"]["cell"], Vector2i(1, 1))
	not_ok(_events_of(evs, Protocol.EVT_COMMAND_REJECTED).size() > 0)
	# 拆除空格 -> 拒绝 empty
	w.queue_command(Protocol.CMD_REMOVE_TILE, {"floor": 0, "cell": Vector2i(1, 1)})
	w.step()
	rejected = _events_of(w.drain_events(), Protocol.EVT_COMMAND_REJECTED)
	eq(rejected.size(), 1)
	eq(rejected[0]["payload"]["type"], Protocol.CMD_REMOVE_TILE)
	eq(rejected[0]["payload"]["reason"], "empty")

	# 加层命令（500）
	w.queue_command(Protocol.CMD_ADD_FLOOR)
	w.step()
	eq(g.get_floor_count(), 2)
	eq(econ.cash, 498)
	evs = w.drain_events()
	eq(_events_of(evs, Protocol.EVT_FLOOR_ADDED).size(), 1)
	eq(_events_of(evs, Protocol.EVT_COMMAND_REJECTED).size(), 0)

	# 扩面积命令（300）-> 钱不够（498-300=198 够；先扩一次再扩第二次应拒绝）
	w.queue_command(Protocol.CMD_EXPAND_FLOOR, {"floor": 0})
	w.step()
	eq(g.get_floor_size(0), Vector2i(16, 12))
	eq(econ.cash, 198)
	evs = w.drain_events()
	eq(_events_of(evs, Protocol.EVT_FLOOR_EXPANDED).size(), 1)
	# 第二次扩面积需要 450 > 198 -> no_cash
	w.queue_command(Protocol.CMD_EXPAND_FLOOR, {"floor": 0})
	w.step()
	eq(g.get_floor_size(0), Vector2i(16, 12))
	eq(econ.cash, 198)
	rejected = _events_of(w.drain_events(), Protocol.EVT_COMMAND_REJECTED)
	eq(rejected.size(), 1)
	eq(rejected[0]["payload"]["type"], Protocol.CMD_EXPAND_FLOOR)
	eq(rejected[0]["payload"]["reason"], "no_cash")
	# 再加层需要 1500 > 198 -> no_cash
	w.queue_command(Protocol.CMD_ADD_FLOOR)
	w.step()
	eq(g.get_floor_count(), 2)
	eq(econ.cash, 198)
	rejected = _events_of(w.drain_events(), Protocol.EVT_COMMAND_REJECTED)
	eq(rejected.size(), 1)
	eq(rejected[0]["payload"]["type"], Protocol.CMD_ADD_FLOOR)
	eq(rejected[0]["payload"]["reason"], "no_cash")
	# 无效层扩面积 -> invalid_floor
	w.queue_command(Protocol.CMD_EXPAND_FLOOR, {"floor": 5})
	w.step()
	rejected = _events_of(w.drain_events(), Protocol.EVT_COMMAND_REJECTED)
	eq(rejected.size(), 1)
	eq(rejected[0]["payload"]["reason"], "invalid_floor")

func test_save_roundtrip() -> void:
	var w := _make_world(100000)
	var g = _grid(w)
	ok(g.place(0, Vector2i(1, 1), Protocol.TILE_MACHINE, Protocol.DIR_EAST, {"machine": "mill", "note": "m1"}))
	ok(g.place(0, Vector2i(3, 2), Protocol.TILE_SHELF, Protocol.DIR_SOUTH, {"tag": "s1"}))
	ok(g.place(0, Vector2i(4, 4), Protocol.TILE_BELT, Protocol.DIR_WEST))
	ok(g.add_floor())
	ok(g.place(0, Vector2i(5, 5), Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP))
	ok(g.place(1, Vector2i(8, 5), Protocol.TILE_VERTICAL_BELT, Protocol.VERT_DOWN))
	ok(g.place(1, Vector2i(0, 0), Protocol.TILE_ENTRANCE, Protocol.DIR_NONE))
	ok(g.remove(0, Vector2i(4, 4)))
	ok(g.expand_floor(0))  # 1F 16x12，2F 仍 12x8

	var snap: Dictionary = g.to_dict()
	var json_text := JSON.stringify(snap)
	var parsed = JSON.parse_string(json_text)
	ok(parsed is Dictionary, "to_dict must be JSON serializable")

	var w2 := _make_world()
	var g2 = _grid(w2)
	ok(g2.from_dict(parsed), "from_dict(JSON parsed) should succeed")
	eq(JSON.stringify(g2.to_dict()), json_text, "roundtrip to_dict must match")
	eq(g2.get_floor_count(), 2)
	eq(g2.get_floor_size(0), Vector2i(16, 12))
	eq(g2.get_floor_size(1), Vector2i(12, 8))
	eq(g2.get_kind(0, Vector2i(3, 3)), Protocol.TILE_MACHINE)
	eq(g2.get_dir(0, Vector2i(3, 3)), Protocol.DIR_EAST)
	eq(g2.get_meta(0, Vector2i(3, 3)), {"machine": "mill", "note": "m1"})
	eq(g2.get_occupant(0, Vector2i(3, 3)), g.get_occupant(0, Vector2i(3, 3)))
	eq(g2.get_kind(0, Vector2i(5, 4)), Protocol.TILE_SHELF)
	eq(g2.get_kind(0, Vector2i(5, 5)), Protocol.TILE_SHELF)
	eq(g2.get_dir(0, Vector2i(5, 5)), Protocol.DIR_SOUTH)
	eq(g2.get_meta(0, Vector2i(5, 5)), {"tag": "s1"})
	eq(g2.get_anchor(0, Vector2i(5, 5)), Vector2i(5, 4))
	eq(g2.get_kind(0, Vector2i(7, 7)), Protocol.TILE_VERTICAL_BELT)
	eq(g2.get_dir(0, Vector2i(7, 7)), Protocol.VERT_UP)
	eq(g2.get_kind(0, Vector2i(6, 6)), Protocol.TILE_EMPTY)
	eq(g2.get_kind(1, Vector2i(8, 5)), Protocol.TILE_VERTICAL_BELT)
	eq(g2.get_dir(1, Vector2i(8, 5)), Protocol.VERT_DOWN)
	eq(g2.get_kind(1, Vector2i(0, 0)), Protocol.TILE_ENTRANCE)
	eq(g2.get_meta(1, Vector2i(0, 0)), {})
	eq(g2.get_expand_cost(0), 450, "expansions counter restored")

	# 读档后继续操作：占用者 ID 不与已恢复对象冲突
	ok(g2.place(0, Vector2i(6, 6), Protocol.TILE_BELT, Protocol.DIR_EAST))
	ne(g2.get_occupant(0, Vector2i(6, 6)), g2.get_occupant(0, Vector2i(3, 3)))
	ok(g2.remove(0, Vector2i(5, 5)))
	eq(g2.get_kind(0, Vector2i(5, 4)), Protocol.TILE_EMPTY)

func test_from_dict_invalid_keeps_state() -> void:
	var w := _make_world(10000)
	var g = _grid(w)
	ok(g.place(0, Vector2i(1, 1), Protocol.TILE_MACHINE, Protocol.DIR_EAST, {"machine": "mill"}))
	ok(g.place(0, Vector2i(3, 2), Protocol.TILE_SHELF, Protocol.DIR_SOUTH, {"tag": "s"}))
	var before := JSON.stringify(g.to_dict())

	not_ok(g.from_dict({}), "missing floors")
	not_ok(g.from_dict({"floors": []}), "empty floors")
	not_ok(g.from_dict({"floors": [{"w": 0, "h": 2, "kind": [], "dir": [], "occupant": []}]}), "zero size")
	not_ok(g.from_dict({"floors": [{"w": 2, "h": 2, "kind": [0, 0, 0], "dir": [0, 0, 0], "occupant": [0, 0, 0]}]}), "array size mismatch")
	not_ok(g.from_dict({"floors": [{"w": 2, "h": 2, "kind": [0, 0, 0, 0], "dir": [0, 0, 0, 0], "occupant": [0, 0, 0, 0], "meta": {"bad": "x"}}]}), "bad meta value")
	not_ok(g.from_dict({"floors": [{"w": 2, "h": 2, "kind": [0, 0, 0, 0], "dir": [0, 0, 0, 0], "occupant": [0, 0, 0, 0], "meta": {"99": {}}}]}), "meta key out of range")
	not_ok(g.from_dict({"floors": [{"w": 2, "h": 2, "kind": [0, 0, 0, 0], "dir": [0, 0, 0, 0], "occupant": [0, 0, 0, 0]}, {"w": 2, "h": 2, "kind": [0, 0], "dir": [0, 0, 0, 0], "occupant": [0, 0, 0, 0]}]}), "second floor invalid")
	eq(JSON.stringify(g.to_dict()), before, "invalid from_dict must not mutate state")
	eq(g.get_floor_count(), 1)
	eq(g.get_kind(0, Vector2i(1, 1)), Protocol.TILE_MACHINE)
	eq(g.get_meta(0, Vector2i(3, 2)), {"tag": "s"})

func test_reset_layout_rebuilds_floors() -> void:
	var w := _make_world(1000)
	var g = _grid(w)
	ok(g.place(0, Vector2i(1, 1), Protocol.TILE_BELT, Protocol.DIR_EAST))
	var sizes: Array = []
	for i in 10:
		sizes.append(Vector2i(80, 48))
	ok(g.reset_layout(sizes), "reset_layout accepts Vector2i sizes")
	eq(g.get_floor_count(), 10, "10 floors after reset")
	eq(g.get_floor_size(0), Vector2i(80, 48), "floor 0 size")
	eq(g.get_floor_size(9), Vector2i(80, 48), "floor 9 size")
	eq(g.get_kind(0, Vector2i(1, 1)), Protocol.TILE_EMPTY, "old tiles cleared")
	# 新尺寸上可以正常放置（含跨层垂直带）
	ok(g.place(0, Vector2i(70, 40), Protocol.TILE_BELT, Protocol.DIR_EAST), "place belt on new layout")
	ok(g.place(0, Vector2i(71, 40), Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP), "vertical belt up on new layout")
	ok(g.place(1, Vector2i(72, 40), Protocol.TILE_BELT, Protocol.DIR_EAST), "belt on 2F new layout")
	eq(String(g.can_place(1, Vector2i(71, 40), Protocol.TILE_BELT, Protocol.DIR_EAST, {}).get("reason", "")), "vertical_belt_only", "2F cell above the up belt only accepts vertical belts")
	ok(g.place(8, Vector2i(71, 40), Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP), "vertical belt on top-1 floor")
	not_ok(g.place(9, Vector2i(71, 40), Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP), "top floor cannot go up")
	# 非法输入不改动现有状态
	var before := JSON.stringify(g.to_dict())
	not_ok(g.reset_layout([]), "empty list rejected")
	not_ok(g.reset_layout([Vector2i(0, 4)]), "zero width rejected")
	not_ok(g.reset_layout([Vector2i(4, 4), Vector2i(-1, 4)]), "negative size rejected")
	eq(JSON.stringify(g.to_dict()), before, "invalid reset_layout keeps state")
	# 也接受 [w, h] 数组形式
	ok(g.reset_layout([[4, 3], [6, 5]]), "reset_layout accepts [w, h] arrays")
	eq(g.get_floor_count(), 2)
	eq(g.get_floor_size(0), Vector2i(4, 3))
	eq(g.get_floor_size(1), Vector2i(6, 5))

func test_buildable_mask_restricts_placement() -> void:
	var w := _make_world(100000)
	var g = _grid(w)
	# 默认整层可建
	ok(g.is_buildable(0, Vector2i(0, 0)), "default floor is fully buildable")
	not_ok(g.is_buildable(0, Vector2i(-1, 0)), "out of bounds is not buildable")
	not_ok(g.is_buildable(5, Vector2i(0, 0)), "invalid floor is not buildable")
	# 12×8：只让 x in [2,9] 且 y in [1,6] 可建
	var mask := PackedByteArray()
	mask.resize(12 * 8)
	for y in 8:
		for x in 12:
			if x >= 2 and x <= 9 and y >= 1 and y <= 6:
				mask[y * 12 + x] = 1
	ok(g.set_buildable_mask(0, mask), "set_buildable_mask accepts PackedByteArray")
	ok(g.is_buildable(0, Vector2i(2, 1)), "masked-in cell is buildable")
	not_ok(g.is_buildable(0, Vector2i(0, 0)), "masked-out cell is not buildable")
	not_ok(g.is_buildable(0, Vector2i(10, 4)), "masked-out cell (10,4) is not buildable")
	# 放置被拒：reason = not_buildable
	var chk: Dictionary = g.can_place(0, Vector2i(0, 0), Protocol.TILE_BELT, Protocol.DIR_EAST, {})
	not_ok(bool(chk.get("ok", true)), "can_place on non-buildable cell fails")
	eq(String(chk.get("reason", "")), "not_buildable", "reason should be not_buildable")
	not_ok(g.place(0, Vector2i(0, 0), Protocol.TILE_BELT, Protocol.DIR_EAST), "place on non-buildable cell fails")
	ok(g.place(0, Vector2i(2, 1), Protocol.TILE_BELT, Protocol.DIR_EAST), "place on buildable cell succeeds")
	# 货架第二格也须可建：锚点 (9,3) 朝东 → 第二格 (10,3) 不可建
	not_ok(g.place(0, Vector2i(9, 3), Protocol.TILE_SHELF, Protocol.DIR_EAST), "shelf second cell must be buildable")
	eq(String(g.can_place(0, Vector2i(9, 3), Protocol.TILE_SHELF, Protocol.DIR_EAST, {}).get("reason", "")), "not_buildable", "shelf second-cell reason")
	ok(g.place(0, Vector2i(8, 3), Protocol.TILE_SHELF, Protocol.DIR_EAST), "shelf fully inside buildable area succeeds")
	# 非法掩码不改动现有掩码
	not_ok(g.set_buildable_mask(0, PackedByteArray([1, 0])), "wrong-size mask rejected")
	not_ok(g.set_buildable_mask(0, [1, 2, 1]), "mask values must be 0/1")
	not_ok(g.set_buildable_mask(3, mask), "invalid floor rejected")
	not_ok(g.is_buildable(0, Vector2i(0, 0)), "mask unchanged after rejected set")
	ok(g.set_buildable_mask(0, []), "empty mask resets to fully buildable")
	ok(g.is_buildable(0, Vector2i(0, 0)), "reset mask makes everything buildable again")
	# reset_layout 第二参数：每层掩码 + 垂直带相邻层同格须可建
	var all_one := PackedByteArray()
	all_one.resize(4 * 4)
	all_one.fill(1)
	var lower_only := PackedByteArray()
	lower_only.resize(4 * 4)
	lower_only[1 * 4 + 1] = 1  # 2F 只有 (1,1) 可建
	ok(g.reset_layout([Vector2i(4, 4), Vector2i(4, 4)], [all_one, lower_only]), "reset_layout accepts masks")
	ok(g.is_buildable(0, Vector2i(1, 1)), "floor 0 all buildable (1,1)")
	ok(g.is_buildable(0, Vector2i(0, 0)), "floor 0 all buildable (0,0)")
	not_ok(g.is_buildable(1, Vector2i(0, 0)), "floor 1 mask applied")
	eq(String(g.can_place(0, Vector2i(2, 2), Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP, {}).get("reason", "")), "not_buildable", "up vertical belt needs buildable cell on floor above")
	ok(bool(g.can_place(0, Vector2i(1, 1), Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP, {}).get("ok", false)), "up vertical belt between two buildable cells is ok")
	eq(String(g.can_place(1, Vector2i(2, 2), Protocol.TILE_VERTICAL_BELT, Protocol.VERT_DOWN, {}).get("reason", "")), "not_buildable", "down vertical belt on non-buildable floor cell fails")
	# 掩码非法时 reset_layout 拒绝且不改动状态
	var before := JSON.stringify(g.to_dict())
	not_ok(g.reset_layout([Vector2i(4, 4), Vector2i(4, 4)], [all_one]), "mask list length mismatch rejected")
	not_ok(g.reset_layout([Vector2i(4, 4), Vector2i(4, 4)], [all_one, PackedByteArray([1, 0])]), "mask size mismatch rejected")
	not_ok(g.reset_layout([Vector2i(4, 4), Vector2i(4, 4)], [all_one, [1, 2, 1]]), "mask bad values rejected")
	eq(JSON.stringify(g.to_dict()), before, "invalid reset_layout keeps state")
	# 存档往返保留掩码；整层可建的楼层不写 buildable 字段
	var snap: Dictionary = g.to_dict()
	var fl: Array = snap["floors"]
	ok(not (fl[0] as Dictionary).has("buildable"), "fully buildable floor omits buildable in save")
	ok((fl[1] as Dictionary).has("buildable"), "masked floor saves buildable")
	var parsed = JSON.parse_string(JSON.stringify(snap))
	var w2 := _make_world(1000)
	var g2 = _grid(w2)
	ok(g2.from_dict(parsed), "from_dict with buildable mask succeeds")
	ok(g2.is_buildable(1, Vector2i(1, 1)), "restored mask keeps (1,1) buildable")
	not_ok(g2.is_buildable(1, Vector2i(0, 0)), "restored mask keeps (0,0) non-buildable")
	eq(JSON.stringify(g2.to_dict()), JSON.stringify(snap), "roundtrip with masks matches")
	not_ok(g2.from_dict({"floors": [{"w": 2, "h": 2, "kind": [0, 0, 0, 0], "dir": [0, 0, 0, 0], "occupant": [0, 0, 0, 0], "buildable": [1, 0]}]}), "bad buildable size rejected")
	# 扩层：整层可建的楼层扩边后新边仍可建
	var w3 := _make_world(100000)
	var g3 = _grid(w3)
	ok(g3.expand_floor(0), "expand default floor")
	ok(g3.is_buildable(0, Vector2i(0, 0)), "expanded border of unmasked floor is buildable")
	# 已限定可建区域的楼层扩边后新边不可建，原掩码平移到中心
	var w4 := _make_world(100000)
	var g4 = _grid(w4)
	var m4 := PackedByteArray()
	m4.resize(12 * 8)
	m4[1 * 12 + 1] = 1
	ok(g4.set_buildable_mask(0, m4), "set mask before expand")
	ok(g4.expand_floor(0), "expand masked floor")
	ok(g4.is_buildable(0, Vector2i(2 + 1, 2 + 1)), "old (1,1) shifted to (3,3) and stays buildable")
	not_ok(g4.is_buildable(0, Vector2i(0, 0)), "new border cell is not buildable on masked floor")
	# 加层：新层复制 1F 的掩码
	ok(g4.add_floor(), "add floor copies base mask")
	ok(g4.is_buildable(1, Vector2i(3, 3)), "new floor inherits base mask (buildable cell)")
	not_ok(g4.is_buildable(1, Vector2i(0, 0)), "new floor inherits base mask (non-buildable cell)")

func test_bridge_belt_rules() -> void:
	var w := _make_world(100000)
	var g = _grid(w)
	eq(int(g.get_tile_cost(Protocol.TILE_BRIDGE_BELT)), 15, "bridge belt cost from machines.json")
	# ---- 基本放置：锚点 (2,2) 朝东 → 跨越段 (3,2)、落地格 (4,2) ----
	ok(g.can_place(0, Vector2i(2, 2), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST, {})["ok"], "bridge can be placed on empty cells")
	ok(g.place(0, Vector2i(2, 2), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST))
	eq(g.get_kind(0, Vector2i(2, 2)), Protocol.TILE_BRIDGE_BELT, "anchor cell holds the bridge")
	eq(g.get_kind(0, Vector2i(4, 2)), Protocol.TILE_BRIDGE_BELT, "landing cell holds the bridge")
	eq(g.get_kind(0, Vector2i(3, 2)), Protocol.TILE_EMPTY, "span cell stays empty")
	eq(g.get_dir(0, Vector2i(2, 2)), Protocol.DIR_EAST, "anchor dir east")
	eq(g.get_dir(0, Vector2i(4, 2)), Protocol.DIR_EAST, "landing dir east")
	eq(g.get_anchor(0, Vector2i(4, 2)), Vector2i(2, 2), "landing anchors to the ramp-up cell")
	eq(g.get_anchor(0, Vector2i(2, 2)), Vector2i(2, 2), "anchor is its own anchor")
	eq(g.get_occupant(0, Vector2i(2, 2)), g.get_occupant(0, Vector2i(4, 2)), "anchor and landing share an occupant")
	eq(g.get_cells(0, Vector2i(4, 2)), [Vector2i(2, 2), Vector2i(4, 2)] as Array[Vector2i], "get_cells returns anchor + landing")
	ok(g.is_under_bridge(0, Vector2i(3, 2)), "span cell is under a bridge")
	not_ok(g.is_under_bridge(0, Vector2i(2, 2)), "anchor cell is not under the bridge")
	not_ok(g.is_under_bridge(0, Vector2i(4, 2)), "landing cell is not under the bridge")
	not_ok(g.is_under_bridge(0, Vector2i(3, 3)), "cell beside the span is not under the bridge")
	# 存档往返：两格 + occupant 都能恢复
	var snap: Dictionary = g.to_dict()
	var w_rt := _make_world(1000)
	var g_rt = _grid(w_rt)
	ok(g_rt.from_dict(JSON.parse_string(JSON.stringify(snap))), "from_dict restores bridge cells")
	eq(g_rt.get_kind(0, Vector2i(4, 2)), Protocol.TILE_BRIDGE_BELT, "restored landing cell")
	eq(g_rt.get_anchor(0, Vector2i(4, 2)), Vector2i(2, 2), "restored landing anchor")
	# ---- 跨越段下面：可放平面带家族，不可放其它建筑 ----
	ok(g.place(0, Vector2i(3, 2), Protocol.TILE_BELT, Protocol.DIR_SOUTH), "flat belt can pass under the bridge span")
	eq(g.get_kind(0, Vector2i(3, 2)), Protocol.TILE_BELT, "under-bridge belt recorded")
	ok(g.place(0, Vector2i(7, 7), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST), "second bridge at (7,7) east spans (8,7), lands (9,7)")
	eq(String(g.can_place(0, Vector2i(8, 7), Protocol.TILE_WALKWAY, Protocol.DIR_NONE, {}).get("reason", "")), "blocked", "walkway under a bridge span is blocked")
	eq(String(g.can_place(0, Vector2i(8, 7), Protocol.TILE_RECYCLE_CASH, Protocol.DIR_EAST, {}).get("reason", "")), "blocked", "recycle facility under a bridge span is blocked")
	eq(String(g.can_place(0, Vector2i(8, 7), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST, {}).get("reason", "")), "blocked", "another bridge under a bridge span is blocked")
	ok(g.place(0, Vector2i(8, 7), Protocol.TILE_SPLITTER, Protocol.DIR_EAST), "splitter under a bridge span is allowed")
	ok(g.place(0, Vector2i(10, 6), Protocol.TILE_MERGER, Protocol.DIR_EAST), "control merger at (10,6)")
	ok(g.place(0, Vector2i(9, 4), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST), "third bridge at (9,4) east spans (10,4), lands (11,4)")
	ok(g.place(0, Vector2i(10, 5), Protocol.TILE_BELT, Protocol.DIR_SOUTH), "control belt at (10,5)")
	eq(String(g.can_place(0, Vector2i(10, 5), Protocol.TILE_MERGER, Protocol.DIR_EAST, {}).get("reason", "")), "occupied", "occupied cell reports occupied first")
	ok(g.remove(0, Vector2i(10, 5)), "clear control belt (10,5)")
	ok(g.place(0, Vector2i(10, 5), Protocol.TILE_MERGER, Protocol.DIR_EAST), "merger can be placed under a bridge span")
	# ---- 货架第二格落在跨越段下面 → blocked ----
	eq(String(g.can_place(0, Vector2i(10, 3), Protocol.TILE_SHELF, Protocol.DIR_SOUTH, {}).get("reason", "")), "blocked", "shelf whose second cell (10,4) is under a bridge span is blocked")
	ok(g.place(0, Vector2i(10, 1), Protocol.TILE_SHELF, Protocol.DIR_SOUTH), "shelf away from the span is fine (occupies (10,1)+(10,2))")
	# ---- 跨带放置的边界 / 占用校验 ----
	ok(g.place(0, Vector2i(6, 5), Protocol.TILE_WALKWAY, Protocol.DIR_NONE), "walkway at (6,5)")
	eq(String(g.can_place(0, Vector2i(4, 5), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST, {}).get("reason", "")), "occupied", "bridge whose landing cell (6,5) is occupied is rejected")
	ok(g.place(0, Vector2i(5, 4), Protocol.TILE_WALKWAY, Protocol.DIR_NONE), "walkway at (5,4)")
	eq(String(g.can_place(0, Vector2i(4, 4), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST, {}).get("reason", "")), "blocked", "bridge whose span cell (5,4) holds a walkway is rejected")
	eq(String(g.can_place(0, Vector2i(10, 2), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST, {}).get("reason", "")), "occupied", "bridge at (10,2) east: landing (12,2) out of bounds")
	eq(String(g.can_place(0, Vector2i(11, 2), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST, {}).get("reason", "")), "out_of_bounds", "bridge at (11,2) east: span out of bounds")
	eq(String(g.can_place(0, Vector2i(0, 0), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_NORTH, {}).get("reason", "")), "out_of_bounds", "bridge at (0,0) north: span out of bounds")
	eq(String(g.can_place(0, Vector2i(2, 2), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST, {}).get("reason", "")), "occupied", "bridge anchor already occupied")
	# ---- 与垂直带的互动：不能跨在垂直带上；不能占垂直带的对应格 ----
	ok(g.add_floor(), "add 2F")
	ok(g.place(0, Vector2i(2, 6), Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP), "vertical belt at 0F (2,6)")
	eq(String(g.can_place(0, Vector2i(1, 6), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST, {}).get("reason", "")), "blocked", "bridge cannot span over a vertical belt")
	ok(g.place(0, Vector2i(5, 1), Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP), "vertical belt at 0F (5,1)")
	eq(String(g.can_place(1, Vector2i(5, 1), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST, {}).get("reason", "")), "vertical_belt_only", "bridge anchor cannot sit on a vertical-belt corresponding cell")
	eq(String(g.can_place(1, Vector2i(3, 1), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST, {}).get("reason", "")), "blocked", "bridge landing cannot sit on a vertical-belt corresponding cell")
	# ---- 旋转：东 → 南（锚点不动，旧落地格清空，新落地格生效） ----
	ok(g.rotate(0, Vector2i(2, 2)), "rotate bridge (2,2) east -> south")
	eq(g.get_kind(0, Vector2i(4, 2)), Protocol.TILE_EMPTY, "old landing (4,2) cleared on rotate")
	eq(g.get_kind(0, Vector2i(2, 4)), Protocol.TILE_BRIDGE_BELT, "new landing (2,4) holds the bridge")
	eq(g.get_kind(0, Vector2i(2, 3)), Protocol.TILE_EMPTY, "new span (2,3) stays empty")
	eq(g.get_dir(0, Vector2i(2, 2)), Protocol.DIR_SOUTH, "rotated dir south")
	eq(g.get_anchor(0, Vector2i(2, 4)), Vector2i(2, 2), "new landing anchors to (2,2)")
	ok(g.is_under_bridge(0, Vector2i(2, 3)), "new span (2,3) is under the bridge")
	not_ok(g.is_under_bridge(0, Vector2i(3, 2)), "old span (3,2) is no longer under the bridge")
	# 从落地格旋转同样生效：南 → 西（新跨越段 (1,2)、新落地格 (0,2)）
	ok(g.rotate(0, Vector2i(2, 4)), "rotate via the landing cell: south -> west")
	eq(g.get_kind(0, Vector2i(2, 4)), Protocol.TILE_EMPTY, "old landing (2,4) cleared")
	eq(g.get_kind(0, Vector2i(0, 2)), Protocol.TILE_BRIDGE_BELT, "new landing (0,2) holds the bridge")
	eq(g.get_dir(0, Vector2i(0, 2)), Protocol.DIR_WEST, "rotated dir west")
	# 旋转受阻：新跨越段越界 / 被占
	not_ok(g.rotate(0, Vector2i(7, 7)), "rotating bridge (7,7) east -> south: new span (7,8) out of bounds")
	eq(g.get_dir(0, Vector2i(7, 7)), Protocol.DIR_EAST, "dir unchanged after rejected rotate")
	ok(g.place(0, Vector2i(9, 5), Protocol.TILE_WALKWAY, Protocol.DIR_NONE), "walkway at (9,5)")
	not_ok(g.rotate(0, Vector2i(9, 4)), "rotating bridge (9,4) east -> south: new span (9,5) blocked by walkway")
	eq(g.get_dir(0, Vector2i(9, 4)), Protocol.DIR_EAST, "dir stays east")
	# ---- 拆除：从落地格或锚点格都能拆掉整条跨带（两格各发一次 EVT_TILE_REMOVED） ----
	w.drain_events()
	ok(g.remove(0, Vector2i(0, 2)), "remove bridge via its landing cell (0,2)")
	eq(g.get_kind(0, Vector2i(0, 2)), Protocol.TILE_EMPTY, "landing cleared")
	eq(g.get_kind(0, Vector2i(2, 2)), Protocol.TILE_EMPTY, "anchor cleared")
	var evs: Array = w.drain_events()
	var removed_cells: Array = []
	for e in _events_of(evs, Protocol.EVT_TILE_REMOVED):
		if int(e["payload"].get("floor", -1)) == 0:
			removed_cells.append(e["payload"]["cell"])
	ok(removed_cells.has(Vector2i(2, 2)) and removed_cells.has(Vector2i(0, 2)), "removal emits events for anchor and landing")
	ok(g.remove(0, Vector2i(9, 4)), "remove bridge via its anchor cell (9,4)")
	eq(g.get_kind(0, Vector2i(11, 4)), Protocol.TILE_EMPTY, "landing (11,4) cleared with the anchor")
	ok(g.place(0, Vector2i(9, 4), Protocol.TILE_BELT, Protocol.DIR_EAST), "cell (9,4) free again after removing the bridge")

func test_bridge_belt_multi_span() -> void:
	var w := _make_world(100000)
	var g = _grid(w)
	# 跨 2 格：锚点 (1,2) 朝东 → 跨越 (2,2)(3,2) → 落地 (4,2)
	ok(g.place(0, Vector2i(1, 2), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST, {"span": 2}), "span-2 bridge places")
	eq(g.get_kind(0, Vector2i(1, 2)), Protocol.TILE_BRIDGE_BELT, "span-2 anchor")
	eq(g.get_kind(0, Vector2i(4, 2)), Protocol.TILE_BRIDGE_BELT, "span-2 landing at anchor + 3")
	eq(g.get_kind(0, Vector2i(2, 2)), Protocol.TILE_EMPTY, "crossed cell 1 stays empty")
	eq(g.get_kind(0, Vector2i(3, 2)), Protocol.TILE_EMPTY, "crossed cell 2 stays empty")
	eq(g.get_kind(0, Vector2i(5, 2)), Protocol.TILE_EMPTY, "cell after the landing is untouched")
	eq(g.get_bridge_span(0, Vector2i(1, 2)), 2, "span recorded on the anchor")
	eq(g.get_bridge_span(0, Vector2i(4, 2)), 2, "span readable from the landing cell too")
	eq(g.get_bridge_span(0, Vector2i(5, 2)), 0, "non-bridge cell has span 0")
	eq(g.get_anchor(0, Vector2i(4, 2)), Vector2i(1, 2), "landing anchors to (1,2)")
	eq(g.get_cells(0, Vector2i(4, 2)), [Vector2i(1, 2), Vector2i(4, 2)] as Array[Vector2i], "get_cells returns anchor + landing")
	ok(g.is_under_bridge(0, Vector2i(2, 2)), "(2,2) is under the bridge")
	ok(g.is_under_bridge(0, Vector2i(3, 2)), "(3,2) is under the bridge")
	not_ok(g.is_under_bridge(0, Vector2i(4, 2)), "landing cell is not under the bridge")
	not_ok(g.is_under_bridge(0, Vector2i(5, 2)), "cell after the landing is not under the bridge")
	# 两格跨越段下面都能走平面带；非平面带建筑被拒
	ok(g.place(0, Vector2i(2, 2), Protocol.TILE_BELT, Protocol.DIR_SOUTH), "belt under crossed cell 1")
	ok(g.place(0, Vector2i(3, 2), Protocol.TILE_BELT, Protocol.DIR_SOUTH), "belt under crossed cell 2")
	# 跨越段任意一格已有非平面带建筑 → blocked；落点被占 → occupied
	ok(g.place(0, Vector2i(6, 5), Protocol.TILE_WALKWAY, Protocol.DIR_NONE), "walkway at (6,5)")
	eq(String(g.can_place(0, Vector2i(4, 5), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST, {"span": 2}).get("reason", "")), "blocked", "span-2 bridge blocked by walkway at its second crossed cell (6,5)")
	eq(String(g.can_place(0, Vector2i(4, 5), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST, {"span": 1}).get("reason", "")), "occupied", "span-1 bridge at (4,5): landing (6,5) is occupied")
	# 非法 span
	eq(String(g.can_place(0, Vector2i(8, 6), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST, {"span": 0}).get("reason", "")), "invalid_span", "span 0 rejected")
	eq(String(g.can_place(0, Vector2i(8, 6), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST, {"span": 13}).get("reason", "")), "invalid_span", "span above MAX_BRIDGE_SPAN rejected")
	eq(String(g.can_place(0, Vector2i(8, 6), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST, {"span": "2"}).get("reason", "")), "invalid_span", "non-numeric span rejected")
	eq(String(g.can_place(0, Vector2i(8, 6), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST, {"span": 1.5}).get("reason", "")), "invalid_span", "fractional span rejected")
	# 越过边界 / 越过可建区域
	eq(String(g.can_place(0, Vector2i(10, 6), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST, {"span": 2}).get("reason", "")), "out_of_bounds", "span-2 landing out of bounds")
	# 与另一条跨带冲突：A 在 (8,6) 朝东 span 1（跨 (9,6)，落地 (10,6)）
	ok(g.place(0, Vector2i(8, 6), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST), "bridge A at (8,6) span 1")
	ok(g.is_under_bridge(0, Vector2i(9, 6)), "(9,6) is under bridge A")
	eq(String(g.can_place(0, Vector2i(9, 6), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST, {"span": 1}).get("reason", "")), "blocked", "a bridge anchor cannot sit under another bridge span")
	eq(String(g.can_place(0, Vector2i(6, 6), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST, {"span": 2}).get("reason", "")), "blocked", "span-2 bridge cannot cross over another bridge (anchor (8,6) / span (9,6))")
	ok(g.place(0, Vector2i(7, 7), Protocol.TILE_BRIDGE_BELT, Protocol.DIR_EAST, {"span": 3}), "span-3 bridge at (7,7) east: crosses (8,7)(9,7)(10,7), lands (11,7)")
	eq(g.get_kind(0, Vector2i(11, 7)), Protocol.TILE_BRIDGE_BELT, "span-3 landing at (11,7)")
	ok(g.is_under_bridge(0, Vector2i(10, 7)), "(10,7) is under the span-3 bridge")
	not_ok(g.is_under_bridge(0, Vector2i(11, 7)), "(11,7) landing is not under the bridge")
	# 旋转 span-2 跨带：东 → 南（新跨越 (1,3)(1,4)、新落地 (1,5)），span 保持不变
	ok(g.rotate(0, Vector2i(1, 2)), "rotate span-2 bridge east -> south")
	eq(g.get_kind(0, Vector2i(4, 2)), Protocol.TILE_EMPTY, "old landing (4,2) cleared")
	eq(g.get_kind(0, Vector2i(1, 5)), Protocol.TILE_BRIDGE_BELT, "new landing (1,5) holds the bridge")
	eq(g.get_bridge_span(0, Vector2i(1, 2)), 2, "span kept after rotate")
	eq(g.get_anchor(0, Vector2i(1, 5)), Vector2i(1, 2), "new landing anchors to (1,2)")
	ok(g.is_under_bridge(0, Vector2i(1, 3)) and g.is_under_bridge(0, Vector2i(1, 4)), "new crossed cells are under the bridge")
	not_ok(g.is_under_bridge(0, Vector2i(3, 2)), "old crossed cell (3,2) is no longer under the bridge")
	# 从落地格拆除 span-2 跨带：锚点与落地格都清空
	ok(g.remove(0, Vector2i(1, 5)), "remove span-2 bridge via landing cell")
	eq(g.get_kind(0, Vector2i(1, 2)), Protocol.TILE_EMPTY, "anchor cleared")
	eq(g.get_kind(0, Vector2i(1, 5)), Protocol.TILE_EMPTY, "landing cleared")
	# 存档往返保留 span
	var snap: Dictionary = g.to_dict()
	var w_rt := _make_world(1000)
	var g_rt = _grid(w_rt)
	ok(g_rt.from_dict(JSON.parse_string(JSON.stringify(snap))), "from_dict restores multi-span bridge")
	eq(g_rt.get_bridge_span(0, Vector2i(7, 7)), 3, "restored span-3 bridge keeps span 3")
	eq(g_rt.get_anchor(0, Vector2i(11, 7)), Vector2i(7, 7), "restored span-3 landing anchors to (7,7)")
