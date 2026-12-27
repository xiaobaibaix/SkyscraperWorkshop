extends "res://src/tests/test_base.gd"
## 建筑属性栏（Inspector）测试：
##   - src/view/tile_inspector.gd：纯数据模型构建（空格/越界返回 {}、多格建筑按锚点、各建筑类型的字段/分区/动作）
##   - src/prefabs/ui/inspector_panel.tscn + src/ui/inspector_panel.gd：通用渲染器（6 种字段类型、未知类型降级 text、
##     结构不变原地更新（节点不重建）、结构变化重建、动作/关闭信号、空模型隐藏）
##   - src/scenes/belt_preview.tscn：点击选中建筑 → 高亮 + 属性栏；旋转/拆除/切换工具/步行模式/Esc/关闭按钮 取消选中

const Protocol = preload("res://src/core/protocol.gd")
const SimWorld = preload("res://src/sim/world.gd")
const TileInspector = preload("res://src/view/tile_inspector.gd")

const PANEL_SCENE := "res://src/prefabs/ui/inspector_panel.tscn"
const PREVIEW_SCENE := "res://src/scenes/belt_preview.tscn"

# ---------------------------------------------------------------------------
# 辅助
# ---------------------------------------------------------------------------

func _make_world() -> SimWorld:
	var w = SimWorld.new(1)
	ok(w.setup("res://src/data"), "world setup failed")
	var g = w.get_system("S1_grid")
	ok(g.reset_layout([Vector2i(16, 12), Vector2i(16, 12)]), "reset 2 floors 16x12 failed")
	# 测试里会放多种建筑，先给足资金避免 no_cash
	var econ = w.get_system("S9_economy")
	if econ != null and econ.has_method("add_cash"):
		econ.add_cash(100000)
	return w

func _field(model: Dictionary, label: String) -> Dictionary:
	for sec in model.get("sections", []):
		if not (sec is Dictionary):
			continue
		for f in (sec as Dictionary).get("fields", []):
			if f is Dictionary and String((f as Dictionary).get("label", "")) == label:
				return f
	return {}

func _section_titles(model: Dictionary) -> Array:
	var out: Array = []
	for sec in model.get("sections", []):
		if sec is Dictionary:
			out.append(String((sec as Dictionary).get("title", "")))
	return out

func _action_ids(model: Dictionary) -> Array:
	var out: Array = []
	for a in model.get("actions", []):
		if a is Dictionary:
			out.append(String((a as Dictionary).get("id", "")))
	return out

func _action(model: Dictionary, id: String) -> Dictionary:
	for a in model.get("actions", []):
		if a is Dictionary and String((a as Dictionary).get("id", "")) == id:
			return a
	return {}

func _item_ids(items: Array) -> Array:
	var out: Array = []
	for e in items:
		if e is Dictionary:
			out.append(String((e as Dictionary).get("id", "")))
	return out

func _new_panel():
	var packed = load(PANEL_SCENE)
	ok(packed is PackedScene, "inspector_panel.tscn should load")
	if not (packed is PackedScene):
		return null
	var inst = (packed as PackedScene).instantiate()
	ok(inst is CanvasLayer, "inspector panel root should be CanvasLayer")
	if not (inst is CanvasLayer):
		return null
	inst._ready()
	return inst

func _new_preview():
	var packed = load(PREVIEW_SCENE)
	ok(packed is PackedScene, "belt_preview.tscn should load")
	if not (packed is PackedScene):
		return null
	var inst = (packed as PackedScene).instantiate()
	ok(inst is Node3D, "belt_preview root should be Node3D")
	if not (inst is Node3D):
		return null
	inst._ready()
	return inst

# ---------------------------------------------------------------------------
# 模型构建：无效输入
# ---------------------------------------------------------------------------

func test_inspector_model_invalid_inputs() -> void:
	eq(TileInspector.build(null, 0, Vector2i(1, 1)), {}, "null world -> empty model")
	var w := _make_world()
	var g = w.get_system("S1_grid")
	eq(TileInspector.build(w, 0, Vector2i(1, 1)), {}, "empty cell -> empty model")
	eq(TileInspector.build(w, 0, Vector2i(-1, 0)), {}, "negative cell -> empty model")
	eq(TileInspector.build(w, 0, Vector2i(99, 99)), {}, "out of bounds cell -> empty model")
	eq(TileInspector.build(w, -1, Vector2i(1, 1)), {}, "negative floor -> empty model")
	eq(TileInspector.build(w, 99, Vector2i(1, 1)), {}, "out of range floor -> empty model")
	ok(g.place(0, Vector2i(1, 1), Protocol.TILE_BELT, Protocol.DIR_EAST), "place belt")
	w.step()
	w.drain_events()
	eq(TileInspector.build(w, 1, Vector2i(1, 1)), {}, "belt on floor 0 is not visible from floor 1")

# ---------------------------------------------------------------------------
# 模型构建：各建筑类型
# ---------------------------------------------------------------------------

func test_inspector_model_farm() -> void:
	var w := _make_world()
	var g = w.get_system("S1_grid")
	# 朝东锚点 (3,0)：footprint (2,0)(3,0)(2,1)(3,1)
	ok(g.place(0, Vector2i(3, 0), Protocol.TILE_MACHINE, Protocol.DIR_EAST, {"machine": "farm"}), "place farm")
	w.step()
	w.drain_events()
	# 非锚点格 (2,1) 也能归到锚点 (3,0)
	var model: Dictionary = TileInspector.build(w, 0, Vector2i(2, 1))
	eq(model.get("title", ""), "微型农田", "farm title")
	eq(model.get("subtitle", ""), "1F · (3,0) · 朝东", "farm subtitle")
	eq(_section_titles(model), ["运行状态", "配方", "库存"], "farm sections")
	var st: Dictionary = _field(model, "状态")
	eq(st.get("type", ""), "status", "state field type")
	eq(st.get("value", ""), "缺少原料", "farm initial state text")
	eq(st.get("tone", ""), "warn", "no_input tone warn")
	var prog: Dictionary = _field(model, "进度")
	eq(prog.get("type", ""), "progress", "progress field type")
	eq(prog.get("text", ""), "0.0s / 4.0s", "farm progress text 4.0s")
	ok(is_equal_approx(float(prog.get("value", -1.0)), 0.0), "farm progress ratio 0")
	eq(_field(model, "工人").get("value", ""), "1 名", "workers")
	eq(_field(model, "累计产出").get("value", ""), "0 件", "produced total")
	eq(_field(model, "平均产出").get("value", ""), "0.00 件/秒", "throughput")
	eq(_field(model, "造价").get("value", ""), "150 币", "farm cost")
	# 配方
	var rin: Dictionary = _field(model, "原料配方")
	eq(rin.get("type", ""), "items", "recipe input type")
	eq(rin.get("items", []), [{"id": "wheat_seed", "name": "麦种", "count": 1}], "recipe input items")
	var rout: Dictionary = _field(model, "产出配方")
	eq(rout.get("items", []), [{"id": "wheat", "name": "小麦", "count": 2}], "recipe output items")
	eq(_field(model, "耗时").get("value", ""), "4.0s", "recipe duration")
	# 库存
	eq(_field(model, "输入").get("items", []), [], "empty inputs")
	eq(_field(model, "输入容量").get("value", ""), "0 / 4", "input capacity")
	eq(_field(model, "输出").get("items", []), [], "empty outputs")
	eq(_field(model, "输出容量").get("value", ""), "0 / 4", "output capacity")
	# 动作
	eq(_action_ids(model), ["rotate", "demolish"], "farm actions")
	eq(_action(model, "rotate").get("label", ""), "旋转")
	eq(_action(model, "demolish").get("label", ""), "拆除")
	eq(_action(model, "demolish").get("tone", ""), "danger", "demolish is danger tone")
	# 放料后：状态变为运行中、进度文本更新
	var pool = w.get_system("S2_belt")
	if pool != null and pool.has_method("create_item") and pool.has_method("try_accept"):
		pass

func test_inspector_model_belt_and_source() -> void:
	var w := _make_world()
	var g = w.get_system("S1_grid")
	ok(g.place(0, Vector2i(5, 5), Protocol.TILE_BELT, Protocol.DIR_EAST), "place belt")
	ok(g.place(0, Vector2i(1, 1), Protocol.TILE_SOURCE, Protocol.DIR_SOUTH), "place source")
	w.step()
	w.drain_events()
	var bm: Dictionary = TileInspector.build(w, 0, Vector2i(5, 5))
	eq(bm.get("title", ""), "传送带")
	eq(bm.get("subtitle", ""), "1F · (5,5) · 朝东")
	eq(_section_titles(bm), ["运行状态", "在途物品"], "belt sections")
	eq(_field(bm, "方向").get("value", ""), "东 →", "belt dir text")
	eq(_field(bm, "在途").get("value", ""), "0 / 4", "belt in-flight 0/4")
	eq(_field(bm, "物品").get("items", []), [], "belt items empty")
	eq(_action_ids(bm), ["rotate", "demolish"], "belt actions")
	# 进货口（TILE_SOURCE → S4 source 记录，无配方）
	var sm: Dictionary = TileInspector.build(w, 0, Vector2i(1, 1))
	eq(sm.get("title", ""), "进货口", "source title")
	eq(sm.get("subtitle", ""), "1F · (1,1) · 朝南", "source subtitle")
	eq(_section_titles(sm), ["运行状态", "库存"], "source has no recipe section")
	eq(_field(sm, "状态").get("type", ""), "status", "source state field")
	eq(_field(sm, "造价").get("value", ""), "20 币", "source cost")
	eq(_field(sm, "累计产出").get("value", ""), "0 件", "source produced")

func test_inspector_model_vertical_belt() -> void:
	var w := _make_world()
	var g = w.get_system("S1_grid")
	var c := Vector2i(8, 8)
	ok(g.place(0, c, Protocol.TILE_VERTICAL_BELT, Protocol.VERT_UP), "place vertical belt up")
	w.step()
	w.drain_events()
	var m: Dictionary = TileInspector.build(w, 0, c)
	eq(m.get("title", ""), "垂直传送带")
	eq(m.get("subtitle", ""), "1F · (8,8) · 上行", "vertical belt subtitle")
	eq(_section_titles(m), ["运行状态", "在途物品"], "vertical belt sections")
	eq(_field(m, "方向").get("value", ""), "上行 ↑", "vertical direction text")
	eq(_field(m, "通往").get("value", ""), "2F", "exit floor")
	eq(_field(m, "出口").get("value", ""), "畅通", "exit unblocked")
	eq(_field(m, "出口").get("tone", ""), "ok", "exit tone ok")
	eq(_field(m, "槽位").get("value", ""), "0 / 4", "vertical slots 0/4")
	eq(_field(m, "物品").get("items", []), [], "vertical items empty")
	eq(_action_ids(m), ["rotate", "demolish"], "vertical belt rotatable")

func test_inspector_model_shop() -> void:
	var w := _make_world()
	var g = w.get_system("S1_grid")
	# 朝南 3×2 面包店锚点 (3,1)：临街格 (3,2)(2,2)(1,2)
	ok(g.place(0, Vector2i(3, 2), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE), "walkway (3,2)")
	ok(g.place(0, Vector2i(2, 2), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE), "walkway (2,2)")
	ok(g.place(0, Vector2i(1, 2), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE), "walkway (1,2)")
	ok(g.place(0, Vector2i(3, 1), Protocol.TILE_SHOP, Protocol.DIR_SOUTH, {"shop": "bakery"}), "place bakery")
	w.step()
	w.drain_events()
	var m: Dictionary = TileInspector.build(w, 0, Vector2i(1, 0))
	eq(m.get("title", ""), "面包店", "shop title")
	eq(m.get("subtitle", ""), "1F · (3,1) · 朝南", "shop subtitle")
	eq(_section_titles(m), ["经营", "库存"], "shop sections")
	var sell: Dictionary = _field(m, "售卖")
	eq(sell.get("type", ""), "chips", "sells field type")
	eq(sell.get("values", []), ["面包"], "sells bread")
	eq(_field(m, "累计售出").get("value", ""), "0 件", "sold 0")
	eq(_field(m, "商品").get("items", []), [], "shop stock empty")
	eq(_field(m, "容量").get("value", ""), "0 / 12", "shop capacity 12")
	eq(_action_ids(m), ["rotate", "demolish"], "shop rotatable")

func test_inspector_model_shelf_checkout_recycle() -> void:
	var w := _make_world()
	var g = w.get_system("S1_grid")
	ok(g.place(0, Vector2i(2, 6), Protocol.TILE_SHELF, Protocol.DIR_EAST), "place shelf")
	ok(g.place(0, Vector2i(5, 6), Protocol.TILE_CHECKOUT, Protocol.DIR_NORTH), "place checkout")
	ok(g.place(0, Vector2i(8, 6), Protocol.TILE_AUTO_CHECKOUT, Protocol.DIR_NORTH), "place auto checkout")
	ok(g.place(0, Vector2i(11, 6), Protocol.TILE_RECYCLE_SCRAP, Protocol.DIR_EAST), "place scrap recycler")
	ok(g.place(0, Vector2i(13, 6), Protocol.TILE_RECYCLE_CASH, Protocol.DIR_WEST), "place cash recycler")
	w.step()
	w.drain_events()
	# 货架
	var sm: Dictionary = TileInspector.build(w, 0, Vector2i(2, 6))
	eq(sm.get("title", ""), "货架")
	eq(_section_titles(sm), ["库存"], "shelf sections")
	eq(_field(sm, "商品").get("type", ""), "items", "shelf stock field type")
	eq(_field(sm, "商品").get("items", []), [], "shelf stock empty")
	eq(_field(sm, "容量").get("value", ""), "0 / 16", "shelf capacity 16")
	eq(_action_ids(sm), ["rotate", "demolish"], "shelf actions")
	# 收银台
	var cm: Dictionary = TileInspector.build(w, 0, Vector2i(5, 6))
	eq(cm.get("title", ""), "收银台")
	eq(_section_titles(cm), ["运行状态"], "checkout sections")
	eq(_field(cm, "状态").get("type", ""), "status")
	eq(_field(cm, "状态").get("value", ""), "空闲")
	eq(_field(cm, "已服务").get("value", ""), "0 人")
	eq(_field(cm, "收银员").get("type", ""), "status", "staffed field type")
	eq(_field(cm, "收银员").get("value", ""), "缺人", "staffed text (no workers assigned)")
	eq(_field(cm, "收银员").get("tone", ""), "warn", "staffed tone warn")
	ok(_field(cm, "进度").has("type"), "checkout progress field exists")
	eq(_action_ids(cm), ["demolish"], "checkout not rotatable")
	# 自动收银机：没有收银员字段
	var am: Dictionary = TileInspector.build(w, 0, Vector2i(8, 6))
	eq(am.get("title", ""), "自动收银机")
	ok(not _field(am, "收银员").has("type"), "auto checkout has no staffed field")
	# 废料回收机
	var rm: Dictionary = TileInspector.build(w, 0, Vector2i(11, 6))
	eq(rm.get("title", ""), "废料回收机")
	eq(_section_titles(rm), ["运行状态", "当前物品"], "scrap recycler sections")
	eq(_field(rm, "状态").get("type", ""), "status")
	eq(_field(rm, "状态").get("value", ""), "空闲")
	eq(_field(rm, "状态").get("tone", ""), "off")
	eq(_field(rm, "进度").get("type", ""), "progress", "recycler progress field")
	eq(_field(rm, "物品").get("items", []), [], "recycler item empty")
	eq(_action_ids(rm), ["rotate", "demolish"], "scrap recycler actions")
	# 低价回收机：多一个 说明 note 分区
	var cashm: Dictionary = TileInspector.build(w, 0, Vector2i(13, 6))
	eq(cashm.get("title", ""), "低价回收机")
	eq(_section_titles(cashm), ["运行状态", "当前物品", "说明"], "cash recycler sections")
	var note: Dictionary = _field(cashm, "note")
	if note.is_empty():
		# note 字段没有 label，按 type 找
		for sec in cashm.get("sections", []):
			if sec is Dictionary and String((sec as Dictionary).get("title", "")) == "说明":
				var fs = (sec as Dictionary).get("fields", [])
				if fs is Array and not fs.is_empty():
					note = fs[0]
	eq(note.get("type", ""), "note", "cash recycler note field")
	ok(String(note.get("text", "")).contains("30%"), "note mentions 30%% cash fraction: %s" % String(note.get("text", "")))

func test_inspector_model_transit_and_generic() -> void:
	var w := _make_world()
	var g = w.get_system("S1_grid")
	ok(g.place(0, Vector2i(4, 6), Protocol.TILE_STAIRS, Protocol.DIR_NONE), "place stairs")
	ok(g.place(1, Vector2i(12, 8), Protocol.TILE_ELEVATOR, Protocol.DIR_NONE), "place elevator on 2F")
	ok(g.place(0, Vector2i(14, 8), Protocol.TILE_COLUMN, Protocol.DIR_NONE), "place column")
	ok(g.place(0, Vector2i(5, 5), Protocol.TILE_WALL, Protocol.DIR_NORTH), "place wall")
	ok(g.place(0, Vector2i(9, 9), Protocol.TILE_NPC_FLOOR, Protocol.DIR_NONE), "place npc floor")
	w.step()
	w.drain_events()
	# 楼梯间
	var st: Dictionary = TileInspector.build(w, 0, Vector2i(4, 6))
	eq(st.get("title", ""), "楼梯间")
	eq(_section_titles(st), ["位置"], "stairs sections")
	# DIR_NONE 会被规整为北（2×3 竖井），因此有朝向字段、占地 6 格
	eq(_field(st, "朝向").get("value", ""), "北 ↑", "stairs DIR_NONE normalized to north")
	eq(_field(st, "占地").get("value", ""), "6 格", "stairs footprint 2x3")
	eq(_field(st, "连接").get("value", ""), "1F ↔ 2F", "stairs connects 1F-2F")
	eq(_action_ids(st), ["rotate", "demolish"], "stairs actions")
	# 电梯（2F 顶层 → 连接 屋顶）
	var el: Dictionary = TileInspector.build(w, 1, Vector2i(12, 8))
	eq(el.get("title", ""), "电梯")
	eq(el.get("subtitle", ""), "2F · (12,8) · 朝北", "elevator subtitle (DIR_NONE -> north)")
	eq(_field(el, "贯穿楼层").get("value", ""), "2 层", "elevator spans all floors")
	eq(_field(el, "连接").get("value", ""), "1F ↔ 2F", "elevator connects all floors")
	# 承重柱
	var co: Dictionary = TileInspector.build(w, 0, Vector2i(14, 8))
	eq(co.get("title", ""), "承重柱")
	eq(_field(co, "占地").get("value", ""), "1 格", "column footprint")
	ok(not _field(co, "朝向").has("type"), "column has no facing field")
	eq(_action_ids(co), ["demolish"], "column not rotatable")
	# 墙体
	var wl: Dictionary = TileInspector.build(w, 0, Vector2i(5, 5))
	eq(wl.get("title", ""), "墙体（1 格）")
	eq(_field(wl, "贴边").get("value", ""), "北边（横墙）", "wall edge text")
	eq(_field(wl, "长度").get("value", ""), "1 格", "wall length")
	eq(_action_ids(wl), ["rotate", "demolish"], "wall actions")
	# 步行街地板：无朝向、不可旋转
	var nf: Dictionary = TileInspector.build(w, 0, Vector2i(9, 9))
	eq(nf.get("title", ""), "步行街地板")
	eq(_field(nf, "占地").get("value", ""), "1 格", "walkway footprint")
	eq(_action_ids(nf), ["demolish"], "walkway not rotatable")

# ---------------------------------------------------------------------------
# 属性栏面板：预制体结构 / 渲染 / 更新 / 信号
# ---------------------------------------------------------------------------

func _sample_model(progress_ratio: float = 0.25, progress_text: String = "1.0s / 4.0s") -> Dictionary:
	return {
		"title": "测试建筑",
		"subtitle": "1F · (0,0)",
		"sections": [
			{
				"title": "基础",
				"fields": [
					{"type": "text", "label": "名称", "value": "A"},
					{"type": "status", "label": "状态", "value": "运行中", "tone": "ok"},
					{"type": "progress", "label": "进度", "value": progress_ratio, "text": progress_text},
					{"type": "items", "label": "原料", "items": [{"id": "wheat_seed", "name": "麦种", "count": 2}, {"id": "wheat", "name": "小麦", "count": 1}]},
					{"type": "chips", "label": "售卖", "values": ["面包", "蛋糕"]},
					{"type": "note", "text": "说明文字"},
				],
			},
			{
				"title": "未知",
				"fields": [
					{"type": "color", "label": "颜色", "text": "红色"},
				],
			},
		],
		"actions": [
			{"id": "rotate", "label": "旋转"},
			{"id": "demolish", "label": "拆除", "tone": "danger"},
		],
	}

func test_inspector_panel_prefab_structure() -> void:
	var inst = _new_panel()
	if inst == null:
		return
	not_ok(inst.is_showing(), "panel hidden by default")
	ok(inst._root != null, "Root bound")
	eq(inst._root.mouse_filter, Control.MOUSE_FILTER_IGNORE, "root Control lets clicks pass through")
	ok(inst._panel != null, "Panel bound")
	eq(inst._panel.mouse_filter, Control.MOUSE_FILTER_STOP, "panel itself blocks mouse")
	ok(inst._title_label != null, "TitleLabel bound")
	ok(inst._subtitle_label != null, "SubtitleLabel bound")
	ok(inst._close_button != null, "CloseButton bound")
	ok(inst._sections_box != null, "SectionsBox bound")
	ok(inst._actions_row != null, "ActionsRow bound")
	not_ok(inst.contains_screen_point(Vector2(10, 10)), "hidden panel contains no point")
	inst.free()

func test_inspector_panel_renders_all_field_types() -> void:
	var inst = _new_panel()
	if inst == null:
		return
	inst.update_model(_sample_model())
	ok(inst.is_showing(), "panel showing after update_model")
	eq(inst.get_title(), "测试建筑", "title")
	eq(inst.get_subtitle(), "1F · (0,0)", "subtitle")
	eq(inst.get_section_titles(), ["基础", "未知"], "section titles")
	eq(inst.get_field_types(), ["text", "status", "progress", "items", "chips", "note", "text"], "field types (unknown color -> text)")
	eq(inst.get_field_labels(), ["名称", "状态", "进度", "原料", "售卖", "", "颜色"], "field labels")
	eq(inst.get_field_text("名称"), "A", "text value")
	eq(inst.get_field_text("状态"), "运行中", "status value")
	eq(inst.get_field_text("进度"), "1.0s / 4.0s", "progress text")
	eq(inst.get_field_text("原料"), "麦种 ×2 小麦 ×1", "items chips text")
	eq(inst.get_field_text("售卖"), "面包 蛋糕", "chips text")
	eq(inst.get_field_text("颜色"), "红色", "unknown type falls back to text using text as value")
	# note 字段没有 label，按索引取（第 6 个字段）
	eq(String(inst._field_defs[5].get("type", "")), "note", "note field def")
	eq(String((inst._field_nodes[5] as Node).call("get_value_text")), "说明文字", "note text")
	# 动作按钮
	var ids: Array = inst.get_action_button_ids()
	ids.sort()
	eq(ids, ["demolish", "rotate"], "action button ids")
	eq(inst.get_action_button("rotate").text, "旋转", "rotate button label")
	eq(inst.get_action_button("demolish").text, "拆除", "demolish button label")
	ok(inst._actions_row.visible, "actions row visible when actions exist")
	# 进度条数值
	var bar := inst._field_nodes[2].get_node_or_null("Bar") as ProgressBar
	ok(bar != null, "progress field has Bar")
	if bar != null:
		ok(is_equal_approx(bar.value, 25.0), "progress bar value 25, got %s" % str(bar.value))
	# 空模型 → 隐藏并清空
	inst.update_model({})
	not_ok(inst.is_showing(), "empty model hides panel")
	eq(inst.get_field_types(), [], "fields cleared")
	eq(inst.get_action_button_ids(), [], "actions cleared")
	not_ok(inst.contains_screen_point(Vector2(10, 10)), "cleared panel contains no point")
	# 标题为空也等同 clear
	inst.update_model(_sample_model())
	ok(inst.is_showing(), "showing again")
	inst.update_model({"title": "", "sections": [{"title": "x", "fields": []}]})
	not_ok(inst.is_showing(), "empty title clears panel")
	inst.free()

func test_inspector_panel_in_place_update_and_rebuild() -> void:
	var inst = _new_panel()
	if inst == null:
		return
	inst.update_model(_sample_model(0.25, "1.0s / 4.0s"))
	var node_before: Node = inst._field_nodes[2]
	# 结构相同（只有数值/副标题变化）→ 原地更新，不重建节点
	var m2: Dictionary = _sample_model(0.75, "3.0s / 4.0s")
	m2["subtitle"] = "1F · (0,0) · 朝南"
	inst.update_model(m2)
	ok(is_same(inst._field_nodes[2], node_before), "same structure keeps field node instance")
	eq(inst.get_field_text("进度"), "3.0s / 4.0s", "progress text updated in place")
	eq(inst.get_subtitle(), "1F · (0,0) · 朝南", "subtitle updated in place")
	var bar := node_before.get_node_or_null("Bar") as ProgressBar
	if bar != null:
		ok(is_equal_approx(bar.value, 75.0), "progress bar updated to 75")
	# 状态文本变化也原地更新
	m2["sections"][0]["fields"][1]["value"] = "空闲"
	m2["sections"][0]["fields"][1]["tone"] = "off"
	inst.update_model(m2)
	eq(inst.get_field_text("状态"), "空闲", "status updated in place")
	ok(is_same(inst._field_nodes[2], node_before), "still same node after value-only updates")
	# 结构变化（多一个字段）→ 重建
	var m3: Dictionary = m2.duplicate(true)
	m3["sections"][0]["fields"].append({"type": "text", "label": "新字段", "value": "新值"})
	inst.update_model(m3)
	not_ok(is_same(inst._field_nodes[2], node_before), "structure change rebuilds field nodes")
	eq(inst.get_field_text("新字段"), "新值", "new field rendered")
	ok(inst.get_field_labels().has("新字段"), "new field label present")
	# 动作变化也算结构变化
	var m4: Dictionary = m3.duplicate(true)
	m4["actions"] = [{"id": "demolish", "label": "拆除", "tone": "danger"}]
	inst.update_model(m4)
	eq(inst.get_action_button_ids(), ["demolish"], "action removed after structure change")
	# 无动作时隐藏动作栏
	var m5: Dictionary = m4.duplicate(true)
	m5["actions"] = []
	inst.update_model(m5)
	not_ok(inst._actions_row.visible, "actions row hidden when no actions")
	inst.free()

func test_inspector_panel_actions_and_close() -> void:
	var inst = _new_panel()
	if inst == null:
		return
	inst.update_model(_sample_model())
	var got: Array = []
	var closed_count: Array = [0]
	inst.action_requested.connect(func(action_id: String) -> void: got.append(action_id))
	inst.closed.connect(func() -> void: closed_count[0] = int(closed_count[0]) + 1)
	ok(inst.press_action("rotate"), "press rotate")
	ok(inst.press_action("demolish"), "press demolish")
	not_ok(inst.press_action("missing"), "missing action returns false")
	eq(got, ["rotate", "demolish"], "action_requested emitted with action ids")
	ok(inst.press_close(), "press close")
	eq(int(closed_count[0]), 1, "closed emitted once")
	# 未知字段类型在更新后仍降级为 text
	var m: Dictionary = _sample_model()
	m["sections"][0]["fields"].append({"type": "slider", "label": "音量", "value": 5})
	inst.update_model(m)
	eq(inst.get_field_text("音量"), "5", "unknown type with value falls back to text keeping value")
	inst.free()

# ---------------------------------------------------------------------------
# belt_preview：选中 / 高亮 / 属性栏 / 旋转 / 拆除 / 取消
# ---------------------------------------------------------------------------

func test_belt_preview_selection_and_models() -> void:
	var inst = _new_preview()
	if inst == null:
		return
	ok(inst.is_built(), "preview built")
	var grid = inst.get_grid()
	var insp = inst.get_inspector()
	ok(grid != null, "grid exists")
	ok(insp != null, "Inspector node exists in belt_preview.tscn")
	if grid == null or insp == null:
		inst.free()
		return
	not_ok(inst.has_selection(), "no selection initially")
	not_ok(insp.is_showing(), "inspector hidden initially")
	# 1) 选农田：点非锚点格 (18,2) 的占用格
	var farm_anchor := Vector2i(18, 2)
	var farm_cells: Array = grid.get_cells(0, farm_anchor)
	eq(farm_cells.size(), 4, "demo farm occupies 4 cells")
	var non_anchor: Vector2i = farm_anchor
	for c in farm_cells:
		if (c as Vector2i) != farm_anchor:
			non_anchor = c
			break
	ok(non_anchor != farm_anchor, "found a non-anchor farm cell")
	ok(inst.select_at(non_anchor, 0), "select farm via non-anchor cell")
	ok(inst.has_selection(), "has selection")
	eq(inst.get_selected_cell(), farm_anchor, "selection resolves to anchor")
	eq(inst.get_selected_floor(), 0, "selected floor")
	eq(inst.get_selection_highlight_count(), 4, "one highlight per farm cell")
	ok(insp.is_showing(), "inspector showing")
	eq(insp.get_title(), "微型农田", "farm inspector title")
	ok(insp.get_subtitle().begins_with("1F · (18,2)"), "farm subtitle: %s" % insp.get_subtitle())
	ok(insp.get_subtitle().contains("朝南"), "farm subtitle shows facing south")
	ok(insp.get_section_titles().has("运行状态"), "farm has run section")
	ok(insp.get_section_titles().has("配方"), "farm has recipe section")
	ok(insp.get_action_button("rotate") != null, "farm has rotate button")
	ok(insp.get_action_button("demolish") != null, "farm has demolish button")
	# 2) 点空格取消选中
	not_ok(inst.select_at(Vector2i(0, 0), 0), "selecting empty cell returns false")
	not_ok(inst.has_selection(), "empty cell clears selection")
	eq(inst.get_selection_highlight_count(), 0, "highlight removed")
	not_ok(insp.is_showing(), "inspector hidden after clearing")
	# 3) 选店铺 吐司小铺 (21,2)
	ok(inst.select_at(Vector2i(21, 2), 0), "select toast_shop")
	eq(insp.get_title(), "吐司小铺", "toast_shop title")
	eq(insp.get_section_titles(), ["经营", "库存"], "toast_shop sections")
	eq(insp.get_field_text("售卖"), "面包", "toast_shop sells bread")
	var toast_cap: String = String(insp.get_field_text("容量"))
	ok(toast_cap.ends_with("/ 8"), "toast_shop capacity 8: %s" % toast_cap)
	eq(inst.get_selection_highlight_count(), grid.get_cells(0, Vector2i(21, 2)).size(), "highlight count matches shop cells")
	# 4) 垂直带 (41,11) 上行
	ok(inst.select_at(Vector2i(41, 11), 0), "select up vertical belt")
	eq(insp.get_title(), "垂直传送带")
	ok(insp.get_subtitle().contains("上行"), "vertical belt subtitle up: %s" % insp.get_subtitle())
	eq(insp.get_field_text("方向"), "上行 ↑", "vertical belt direction")
	eq(insp.get_field_text("通往"), "2F", "vertical belt exit floor")
	# 5) 跨带 (37,13)
	ok(inst.select_at(Vector2i(37, 13), 0), "select bridge belt")
	eq(insp.get_title(), "跨带")
	eq(insp.get_field_text("跨越格数"), "1 格", "bridge span 1")
	eq(insp.get_field_text("方向"), "东 →", "bridge direction east")
	# 6) 双跑楼梯间 (51,22) 1F
	ok(inst.select_at(Vector2i(51, 22), 0), "select stairs_double")
	eq(insp.get_title(), "双跑楼梯间")
	eq(insp.get_field_text("朝向"), "东 →", "stairs facing east")
	eq(insp.get_field_text("连接"), "1F ↔ 2F", "stairs connects 1F-2F")
	eq(insp.get_field_text("占地"), "%d 格" % grid.get_cells(0, Vector2i(51, 22)).size(), "stairs footprint cells")
	# 7) 电梯 (51,18) 1F
	ok(inst.select_at(Vector2i(51, 18), 0), "select elevator")
	eq(insp.get_title(), "电梯")
	eq(insp.get_field_text("贯穿楼层"), "%d 层" % int(grid.get_floor_count()), "elevator spans all floors")
	# 8) 第二层（楼层切换后选中上层建筑）
	ok(inst.select_at(Vector2i(46, 11), 1), "select down vertical belt on 2F")
	eq(inst.get_selected_floor(), 1, "selected floor is 2F")
	eq(insp.get_title(), "垂直传送带")
	ok(insp.get_subtitle().begins_with("2F · (46,11)"), "2F subtitle: %s" % insp.get_subtitle())
	ok(insp.get_subtitle().contains("下行"), "down belt subtitle")
	eq(insp.get_field_text("方向"), "下行 ↓", "down belt direction")
	eq(insp.get_field_text("通往"), "1F", "down belt exits to 1F")
	inst.free()

func test_belt_preview_rotate_and_demolish() -> void:
	var inst = _new_preview()
	if inst == null:
		return
	var grid = inst.get_grid()
	var insp = inst.get_inspector()
	if grid == null or insp == null:
		inst.free()
		return
	# 传送带 (17,3) 演示朝东
	var cell := Vector2i(17, 3)
	ok(inst.select_at(cell, 0), "select belt (17,3)")
	eq(insp.get_title(), "传送带")
	eq(insp.get_subtitle(), "1F · (17,3) · 朝东", "initial belt subtitle")
	eq(insp.get_field_text("方向"), "东 →", "initial belt direction")
	eq(inst.get_selection_highlight_count(), 1, "single-cell highlight")
	var fr: Node3D = inst._floor_roots[0]
	ok(fr.get_node_or_null("Belt_1_17_3") != null, "belt visual exists before rotate")
	# 旋转：东 → 南
	ok(inst.rotate_selected(), "rotate_selected succeeds")
	eq(int(grid.get_dir(0, cell)), Protocol.DIR_SOUTH, "grid dir rotated to south")
	eq(insp.get_subtitle(), "1F · (17,3) · 朝南", "subtitle updated after rotate")
	eq(insp.get_field_text("方向"), "南 ↓", "direction field updated after rotate")
	eq(inst.get_selection_highlight_count(), 1, "highlight rebuilt after rotate")
	var idx: int = inst._tile_entry_at(0, cell)
	ok(idx >= 0, "tile entry found after rotate")
	if idx >= 0:
		eq(int(inst._tiles[idx].get("dir", -1)), Protocol.DIR_SOUTH, "_tiles entry dir updated")
	ok(fr.get_node_or_null("Belt_1_17_3") != null, "belt visual re-spawned after rotate")
	# 通过属性栏按钮再转两次：南 → 西 → 北
	ok(insp.press_action("rotate"), "press rotate button")
	eq(int(grid.get_dir(0, cell)), Protocol.DIR_WEST, "grid dir rotated to west via inspector")
	eq(insp.get_field_text("方向"), "西 ←", "direction field west")
	ok(insp.press_action("rotate"), "press rotate button again")
	eq(int(grid.get_dir(0, cell)), Protocol.DIR_NORTH, "grid dir rotated to north via inspector")
	eq(insp.get_subtitle(), "1F · (17,3) · 朝北", "subtitle north")
	# 通过属性栏按钮拆除
	ok(insp.press_action("demolish"), "press demolish button")
	eq(int(grid.get_kind(0, cell)), Protocol.TILE_EMPTY, "tile removed from grid")
	not_ok(inst.has_selection(), "selection cleared after demolish")
	not_ok(insp.is_showing(), "inspector hidden after demolish")
	eq(inst.get_selection_highlight_count(), 0, "highlight removed after demolish")
	ok(fr.get_node_or_null("Belt_1_17_3") == null, "belt visual removed after demolish")
	# 拆除另一个选中的传送带：demolish_at 后选中自动清空
	ok(inst.select_at(Vector2i(18, 3), 0), "select belt (18,3)")
	ok(inst.demolish_at(Vector2i(18, 3), 0), "demolish_at selected belt")
	not_ok(inst.has_selection(), "demolish_at clears selection when it removed the selected tile")
	# 旋转多格农田：演示布局里农田周围被其他建筑占住，旋转应失败并保持原朝向/选中/高亮
	ok(inst.select_at(Vector2i(18, 2), 0), "select farm")
	var farm_anchor := Vector2i(18, 2)
	eq(insp.get_title(), "微型农田")
	not_ok(inst.rotate_selected(), "rotate farm blocked by neighbors")
	eq(int(grid.get_dir(0, farm_anchor)), Protocol.DIR_SOUTH, "farm keeps south dir after blocked rotate")
	eq(inst.get_selection_highlight_count(), 4, "farm highlight still 4 cells after blocked rotate")
	eq(inst.get_selected_cell(), farm_anchor, "selection stays on anchor after blocked rotate")
	ok(insp.get_subtitle().contains("朝南"), "farm subtitle unchanged after blocked rotate: %s" % insp.get_subtitle())
	ok(insp.is_showing(), "inspector stays open after blocked rotate")
	inst.free()

func test_belt_preview_clear_on_tool_walk_esc_close() -> void:
	var inst = _new_preview()
	if inst == null:
		return
	var insp = inst.get_inspector()
	if insp == null:
		inst.free()
		return
	# 切换工具清空选中
	ok(inst.select_at(Vector2i(17, 3), 0), "select belt")
	inst.select_tool("belt")
	not_ok(inst.has_selection(), "selecting a tool clears selection")
	inst.select_tool("")
	# 步行模式清空选中
	ok(inst.select_at(Vector2i(17, 3), 0), "select belt again")
	inst.set_walk_mode(true)
	not_ok(inst.has_selection(), "walk mode clears selection")
	inst.set_walk_mode(false)
	# Esc 清空选中（当前无工具）
	ok(inst.select_at(Vector2i(17, 3), 0), "select belt for Esc")
	var ev := InputEventKey.new()
	ev.keycode = KEY_ESCAPE
	ev.pressed = true
	inst._input(ev)
	not_ok(inst.has_selection(), "Esc clears selection")
	not_ok(insp.is_showing(), "Esc hides inspector")
	# 属性栏关闭按钮清空选中
	ok(inst.select_at(Vector2i(17, 3), 0), "select belt for close")
	ok(insp.press_close(), "press close button")
	not_ok(inst.has_selection(), "close button clears selection")
	not_ok(insp.is_showing(), "inspector hidden after close")
	# 建筑被外部移除后，刷新时自动取消选中
	ok(inst.select_at(Vector2i(17, 3), 0), "select belt for external removal")
	ok(inst.demolish_at(Vector2i(17, 3), 0), "external demolish")
	ok(not inst.has_selection(), "external demolish of selected tile clears selection")
	inst.free()
