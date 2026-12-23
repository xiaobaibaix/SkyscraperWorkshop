extends RefCounted
## ItemPool — 全部在途/在库物品的唯一致密存储（S2 所有）。
##
## 结构：SoA（并行数组）+ 空闲槽栈（带代数 generation 防 ID 复用冲突）。
## 实体 ID 用 `Ids.make(ENTITY_ITEM, slot, gen)`；destroy 后同一槽位下次分配代数 +1，
## 因此旧 ID 永不与新物品混淆。
##
## 热路径字段（belt 每 tick 读写）保存在 Packed 数组里：
##   _type / _born / _floor / _cx / _cy / _pos / _moved_tick / _gen / _alive。
## `get_item(id)` 返回该槽位**活的字典记录**（type, born_tick, floor, cell, pos_milli，
## 以及可选的 discount/其它外部写入字段），与现有 S3/S4/S5/S7 的调用约定一致：
## 它们会直接改写返回字典里的 floor/cell/pos_milli 或 discount，写入持久有效。
## 本模块内对物品位置/类型的修改同时同步 SoA 数组和字典记录。
##
## 字典键约定：{"type": String, "born_tick": int, "floor": int, "cell": Vector2i, "pos_milli": int}
##   floor = -1 / cell = Vector2i.ZERO 表示物品尚未放到任何格子上（例如机器输出缓冲里）。

const Protocol = preload("res://src/core/protocol.gd")
const Ids = preload("res://src/core/ids.gd")

const INITIAL_SLOTS := 256
const SAVE_VERSION := 1
const POS_MILLI_MIN := 0
const POS_MILLI_MAX := 999

# ---- SoA 热字段 ----
var _type: Array[String] = []
var _born: PackedInt32Array = PackedInt32Array()
var _floor: PackedInt32Array = PackedInt32Array()
var _cx: PackedInt32Array = PackedInt32Array()
var _cy: PackedInt32Array = PackedInt32Array()
var _pos: PackedInt32Array = PackedInt32Array()
var _moved_tick: PackedInt32Array = PackedInt32Array()
var _gen: PackedInt32Array = PackedInt32Array()
var _alive: PackedByteArray = PackedByteArray()

# ---- 对外活字典（与 SoA 同步；外部对字典的写入立即生效）----
var _dicts: Array[Dictionary] = []

var _free: Array[int] = []
var _slot_count: int = 0
var _count: int = 0

func _init() -> void:
	_init_arrays(INITIAL_SLOTS)
	_build_free_list(0, INITIAL_SLOTS)

# ============================================================
# 公开接口（任务书约定）
# ============================================================

## 创建物品，返回实体 ID；物品初始不在任何格子上（floor=-1）。
## 可选 floor/cell 参数只是便于测试/调用方直接指定初始位置，默认 -1 / ZERO。
func create_item(type: String, born_tick: int, floor: int = -1, cell: Vector2i = Vector2i.ZERO) -> int:
	var slot := _alloc_slot()
	_type[slot] = type
	_born[slot] = born_tick
	_floor[slot] = floor
	_cx[slot] = cell.x
	_cy[slot] = cell.y
	_pos[slot] = 0
	_moved_tick[slot] = -1
	_alive[slot] = 1
	_dicts[slot] = {
		"type": type,
		"born_tick": born_tick,
		"floor": floor,
		"cell": cell,
		"pos_milli": 0,
	}
	_count += 1
	return Ids.make(Protocol.ENTITY_ITEM, slot, _gen[slot])

## 销毁物品（释放槽位并把代数 +1，防止旧 ID 被复用混淆）。
func destroy_item(id: int) -> bool:
	var idx := _slot_of(id)
	if idx < 0:
		return false
	_alive[idx] = 0
	_type[idx] = ""
	_born[idx] = 0
	_floor[idx] = -1
	_cx[idx] = 0
	_cy[idx] = 0
	_pos[idx] = 0
	_moved_tick[idx] = -1
	_dicts[idx] = {}
	_gen[idx] = (_gen[idx] + 1) & Ids.GEN_MASK
	_free.append(idx)
	_count -= 1
	return true

func has_item(id: int) -> bool:
	return _slot_of(id) >= 0

## 返回物品的活字典记录（无效/已销毁返回 {}）。
## 字典字段至少含 type, born_tick, floor, cell, pos_milli；调用方可直接修改
## floor/cell/pos_milli（S3 写回位置）或 discount（S5 临期标记）。
func get_item(id: int) -> Dictionary:
	var idx := _slot_of(id)
	if idx < 0:
		return {}
	return _dicts[idx]

func item_count() -> int:
	return _count

## 转换物品类型（同一 ID，供 S5 过期转 "recyclable"、废料回收转 "scrap"）。
func transform_item(id: int, new_type: String) -> bool:
	var idx := _slot_of(id)
	if idx < 0:
		return false
	_type[idx] = new_type
	var rec: Dictionary = _dicts[idx]
	rec["type"] = new_type
	return true

## 只读遍历用：返回当前所有存活物品 ID（按槽位升序，确定性）。
func iter_ids() -> PackedInt32Array:
	var out := PackedInt32Array()
	out.resize(_count)
	var n := 0
	for i in _slot_count:
		if _alive[i] != 0:
			out[n] = Ids.make(Protocol.ENTITY_ITEM, i, _gen[i])
			n += 1
	return out

# ============================================================
# 附加查询 / 写入辅助（供 S2 热路径与测试用）
# ============================================================

func get_type(id: int) -> String:
	var idx := _slot_of(id)
	if idx < 0:
		return ""
	return _type[idx]

func get_born_tick(id: int) -> int:
	var idx := _slot_of(id)
	if idx < 0:
		return 0
	return _born[idx]

func get_floor(id: int) -> int:
	var idx := _slot_of(id)
	if idx < 0:
		return -1
	return int(_dicts[idx].get("floor", _floor[idx]))

func get_cell(id: int) -> Vector2i:
	var idx := _slot_of(id)
	if idx < 0:
		return Vector2i.ZERO
	var v = _dicts[idx].get("cell", null)
	if v is Vector2i:
		return v
	return Vector2i(_cx[idx], _cy[idx])

func get_pos_milli(id: int) -> int:
	var idx := _slot_of(id)
	if idx < 0:
		return 0
	return int(_dicts[idx].get("pos_milli", _pos[idx]))

## 设置物品所在格与格内定点位置（同步 SoA 与活字典）。
func set_position(id: int, floor: int, cell: Vector2i, pos_milli: int) -> bool:
	var idx := _slot_of(id)
	if idx < 0:
		return false
	_floor[idx] = floor
	_cx[idx] = cell.x
	_cy[idx] = cell.y
	_pos[idx] = pos_milli
	var rec: Dictionary = _dicts[idx]
	rec["floor"] = floor
	rec["cell"] = cell
	rec["pos_milli"] = pos_milli
	return true

func set_pos_milli(id: int, pos_milli: int) -> bool:
	var idx := _slot_of(id)
	if idx < 0:
		return false
	_pos[idx] = pos_milli
	_dicts[idx]["pos_milli"] = pos_milli
	return true

## 热路径：物品在所属格内前进到 pos_milli，并记录本 tick 已移动。
func advance_in_cell(id: int, pos_milli: int, tick: int) -> void:
	var idx := _slot_of(id)
	if idx < 0:
		return
	_pos[idx] = pos_milli
	_moved_tick[idx] = tick
	_dicts[idx]["pos_milli"] = pos_milli

## 热路径：物品被放入 (floor, cell) 的 pos_milli 位置（移动标记设为 moved_tick）。
func place_in_cell(id: int, floor: int, cell: Vector2i, pos_milli: int, moved_tick: int) -> void:
	var idx := _slot_of(id)
	if idx < 0:
		return
	_floor[idx] = floor
	_cx[idx] = cell.x
	_cy[idx] = cell.y
	_pos[idx] = pos_milli
	_moved_tick[idx] = moved_tick
	var rec: Dictionary = _dicts[idx]
	rec["floor"] = floor
	rec["cell"] = cell
	rec["pos_milli"] = pos_milli

func get_moved_tick(id: int) -> int:
	var idx := _slot_of(id)
	if idx < 0:
		return -1
	return _moved_tick[idx]

func set_moved_tick(id: int, tick: int) -> bool:
	var idx := _slot_of(id)
	if idx < 0:
		return false
	_moved_tick[idx] = tick
	return true

func set_discount(id: int, on: bool) -> bool:
	var idx := _slot_of(id)
	if idx < 0:
		return false
	_dicts[idx]["discount"] = on
	return true

func get_discount(id: int) -> bool:
	var idx := _slot_of(id)
	if idx < 0:
		return false
	return bool((_dicts[idx] as Dictionary).get("discount", false))

func clear() -> void:
	_init_arrays(INITIAL_SLOTS)
	_build_free_list(0, INITIAL_SLOTS)

# ============================================================
# 存档
# ============================================================

func to_dict() -> Dictionary:
	var gens: Array = []
	gens.resize(_slot_count)
	for i in _slot_count:
		gens[i] = int(_gen[i])
	var items: Array = []
	for i in _slot_count:
		if _alive[i] == 0:
			continue
		var rec: Dictionary = _dicts[i]
		var cell_v = rec.get("cell", Vector2i(_cx[i], _cy[i]))
		var cx := _cx[i]
		var cy := _cy[i]
		if cell_v is Vector2i:
			cx = cell_v.x
			cy = cell_v.y
		var entry := {
			"id": Ids.make(Protocol.ENTITY_ITEM, i, _gen[i]),
			"type": String(rec.get("type", _type[i])),
			"born_tick": int(rec.get("born_tick", _born[i])),
			"floor": int(rec.get("floor", _floor[i])),
			"x": cx,
			"y": cy,
			"pos_milli": int(rec.get("pos_milli", _pos[i])),
		}
		if rec.has("discount"):
			entry["discount"] = bool(rec["discount"])
		items.append(entry)
	return {
		"version": SAVE_VERSION,
		"slot_count": _slot_count,
		"gens": gens,
		"items": items,
	}

## 读档：先完整校验并构造新数组，全部通过后一次性替换；失败返回 false 且不改动现有状态。
func from_dict(d: Dictionary) -> bool:
	if not (d is Dictionary):
		return false
	if not d.has("items") or not (d["items"] is Array):
		return false
	var raw_items: Array = d["items"]
	var raw_gens = d.get("gens", null)
	var declared := int(d.get("slot_count", 0))
	if raw_gens != null:
		if not (raw_gens is Array):
			return false
		var gens_arr: Array = raw_gens
		if declared <= 0:
			declared = gens_arr.size()
		elif gens_arr.size() != declared:
			return false
	if declared < 0:
		return false
	# 第一遍：校验所有条目
	var parsed: Array = []
	var seen_slots: Dictionary = {}
	var max_idx := -1
	for e in raw_items:
		if not (e is Dictionary):
			return false
		var ed: Dictionary = e
		if not ed.has("id") or not ed.has("type"):
			return false
		var id_v = ed["id"]
		if not (id_v is int or id_v is float):
			return false
		var id := int(id_v)
		if Ids.kind_of(id) != Protocol.ENTITY_ITEM:
			return false
		var idx := Ids.index_of(id)
		if idx < 0 or seen_slots.has(idx):
			return false
		seen_slots[idx] = true
		if idx > max_idx:
			max_idx = idx
		var pos_v := int(ed.get("pos_milli", 0))
		if pos_v < POS_MILLI_MIN or pos_v > POS_MILLI_MAX:
			return false
		var cx := int(ed.get("x", 0))
		var cy := int(ed.get("y", 0))
		if ed.has("cell"):
			var cv = ed["cell"]
			if cv is Vector2i:
				cx = cv.x
				cy = cv.y
			elif cv is Array and (cv as Array).size() >= 2:
				cx = int(cv[0])
				cy = int(cv[1])
			else:
				return false
		var fl_v = ed.get("floor", -1)
		if not (fl_v is int or fl_v is float):
			return false
		var born_v = ed.get("born_tick", 0)
		if not (born_v is int or born_v is float):
			return false
		if not (ed["type"] is String):
			return false
		parsed.append({
			"idx": idx,
			"gen": Ids.gen_of(id),
			"type": String(ed["type"]),
			"born": int(born_v),
			"floor": int(fl_v),
			"x": cx,
			"y": cy,
			"pos": pos_v,
			"discount": bool(ed.get("discount", false)),
			"has_discount": ed.has("discount"),
		})
	var cap := declared
	if cap < max_idx + 1:
		if raw_gens != null:
			return false  # 存档声明的槽位范围覆盖不了物品 ID → 非法
		cap = max_idx + 1
	if cap < 1:
		cap = 1
	# 第二遍：构造全新数组
	var n_alive := PackedByteArray()
	n_alive.resize(cap)
	var n_gen := PackedInt32Array()
	n_gen.resize(cap)
	var n_moved := PackedInt32Array()
	n_moved.resize(cap)
	var n_type: Array[String] = []
	n_type.resize(cap)
	var n_born := PackedInt32Array()
	n_born.resize(cap)
	var n_floor := PackedInt32Array()
	n_floor.resize(cap)
	var n_cx := PackedInt32Array()
	n_cx.resize(cap)
	var n_cy := PackedInt32Array()
	n_cy.resize(cap)
	var n_pos := PackedInt32Array()
	n_pos.resize(cap)
	var n_dicts: Array[Dictionary] = []
	n_dicts.resize(cap)
	for i in cap:
		n_alive[i] = 0
		n_gen[i] = 0
		n_moved[i] = -1
		n_type[i] = ""
		n_born[i] = 0
		n_floor[i] = -1
		n_cx[i] = 0
		n_cy[i] = 0
		n_pos[i] = 0
		n_dicts[i] = {}
	if raw_gens != null:
		var gens_arr2: Array = raw_gens
		for i in gens_arr2.size():
			n_gen[i] = int(gens_arr2[i]) & Ids.GEN_MASK
	for p in parsed:
		var idx2: int = int(p["idx"])
		var gen2: int = int(p["gen"])
		if raw_gens != null:
			if n_gen[idx2] != gen2:
				return false
		else:
			n_gen[idx2] = gen2
		n_alive[idx2] = 1
		n_type[idx2] = String(p["type"])
		n_born[idx2] = int(p["born"])
		n_floor[idx2] = int(p["floor"])
		n_cx[idx2] = int(p["x"])
		n_cy[idx2] = int(p["y"])
		n_pos[idx2] = int(p["pos"])
		var rec := {
			"type": String(p["type"]),
			"born_tick": int(p["born"]),
			"floor": int(p["floor"]),
			"cell": Vector2i(int(p["x"]), int(p["y"])),
			"pos_milli": int(p["pos"]),
		}
		if bool(p["has_discount"]):
			rec["discount"] = bool(p["discount"])
		n_dicts[idx2] = rec
	var n_free: Array[int] = []
	for i in cap:
		if n_alive[i] == 0:
			n_free.append(i)
	# 提交
	_type = n_type
	_born = n_born
	_floor = n_floor
	_cx = n_cx
	_cy = n_cy
	_pos = n_pos
	_moved_tick = n_moved
	_gen = n_gen
	_alive = n_alive
	_dicts = n_dicts
	_free = n_free
	_slot_count = cap
	_count = parsed.size()
	return true

# ============================================================
# 内部
# ============================================================

func _slot_of(id: int) -> int:
	if id <= 0:
		return -1
	if Ids.kind_of(id) != Protocol.ENTITY_ITEM:
		return -1
	var idx := Ids.index_of(id)
	if idx < 0 or idx >= _slot_count:
		return -1
	if _alive[idx] == 0:
		return -1
	if Ids.gen_of(id) != _gen[idx]:
		return -1
	return idx

func _init_arrays(cap: int) -> void:
	_slot_count = cap
	_count = 0
	_type = []
	_type.resize(cap)
	_born = PackedInt32Array()
	_born.resize(cap)
	_floor = PackedInt32Array()
	_floor.resize(cap)
	_cx = PackedInt32Array()
	_cx.resize(cap)
	_cy = PackedInt32Array()
	_cy.resize(cap)
	_pos = PackedInt32Array()
	_pos.resize(cap)
	_moved_tick = PackedInt32Array()
	_moved_tick.resize(cap)
	_gen = PackedInt32Array()
	_gen.resize(cap)
	_alive = PackedByteArray()
	_alive.resize(cap)
	_dicts = []
	_dicts.resize(cap)
	_free = []
	for i in cap:
		_type[i] = ""
		_born[i] = 0
		_floor[i] = -1
		_cx[i] = 0
		_cy[i] = 0
		_pos[i] = 0
		_moved_tick[i] = -1
		_gen[i] = 0
		_alive[i] = 0
		_dicts[i] = {}

## 让 _free 栈顶先弹出 start（即按升序分配）。
func _build_free_list(start: int, cap: int) -> void:
	_free.clear()
	for i in range(cap - 1, start - 1, -1):
		_free.append(i)

func _alloc_slot() -> int:
	if not _free.is_empty():
		return _free.pop_back()
	var old := _slot_count
	var new_cap := old * 2
	if new_cap < 1:
		new_cap = 1
	_type.resize(new_cap)
	_born.resize(new_cap)
	_floor.resize(new_cap)
	_cx.resize(new_cap)
	_cy.resize(new_cap)
	_pos.resize(new_cap)
	_moved_tick.resize(new_cap)
	_gen.resize(new_cap)
	_alive.resize(new_cap)
	_dicts.resize(new_cap)
	for i in range(old, new_cap):
		_type[i] = ""
		_born[i] = 0
		_floor[i] = -1
		_cx[i] = 0
		_cy[i] = 0
		_pos[i] = 0
		_moved_tick[i] = -1
		_gen[i] = 0
		_alive[i] = 0
		_dicts[i] = {}
	_slot_count = new_cap
	# 新槽位按升序分配：start=old，栈顶应是 old
	for i in range(new_cap - 1, old - 1, -1):
		_free.append(i)
	return _free.pop_back()
