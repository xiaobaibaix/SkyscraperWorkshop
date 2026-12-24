extends Node3D
## 原型主场景入口。
##
## 职责：
##   1. 创建 SimWorld（setup 数据与 10 个系统），调用 demo_builder 布置演示布局；
##   2. 创建 SimClock（默认 1x），创建 PrototypeView 并 setup(world)；
##   3. 创建原型 HUD（脚本由 UI 模块提供，可能出现较晚；使用 load() 延时加载并容忍缺失）；
##   4. 每帧推进时钟 → world.step() → drain_events → view.refresh() → hud.on_events(events)；
##   5. 命令行用户参数 `--shot=<path>`：约 120 帧后且 world.tick >= 60 时保存视口截图并退出。
##      可选 `--speed=<0|1|2|4>` 仅用于截图/演示时覆盖默认 1x 速度（不传则保持契约默认 1）。

const SimWorld = preload("res://src/sim/world.gd")
const SimClock = preload("res://src/core/sim_clock.gd")
const PrototypeView = preload("res://src/view/prototype_view.gd")
const DemoBuilder = preload("res://src/demo/demo_builder.gd")

const HUD_SCRIPT_PATH := "res://src/ui/prototype_hud.gd"
const VIEW_SCENE_PATH := "res://src/view/prototype_view.tscn"
const BUILD_CONTROLLER_SCRIPT := "res://src/view/build_controller.gd"
const BUILD_TOOLBAR_PATH := "res://src/ui/build_toolbar.gd"
const SHOT_MIN_FRAMES := 120
const SHOT_MIN_TICK := 60

var world = null
var clock = null
var view = null
var hud = null
var controller = null
var build_toolbar = null
var demo_result: Dictionary = {}

var _frame_count: int = 0
var _shot_path: String = ""
var _shot_taken: bool = false
var _speed_override: int = 1

func _ready() -> void:
	_parse_args()

	# 1) 模拟世界 + 演示布局。
	world = SimWorld.new(1)
	var data_ok: bool = world.setup("res://src/data")
	if not data_ok:
		push_warning("[main] SimWorld.setup reported incomplete data/system loading")
	demo_result = DemoBuilder.build(world)

	# 2) 模拟时钟（默认 1x；仅当显式传入 --speed=N 时覆盖）。
	clock = SimClock.new()
	clock.speed = _speed_override

	# 3) 3D 视图：优先使用 main.tscn 里摆好的 PrototypeView 预制体实例；没有时再实例化 / 新建。
	view = _obtain_view()
	if view.has_method("setup"):
		view.setup(world)

	# 4) HUD（可能尚未实现：容忍缺失，只记录日志）。
	_create_hud()

	# 4.5) 建造控制器 + 建造工具栏（工具栏脚本由并行模块提供，容忍缺失/失败）。
	_create_build_controller()

	var placed: Array = demo_result.get("placed", [])
	var failed: Array = demo_result.get("failed", [])
	var rejected: Array = demo_result.get("rejected", [])
	print("[main] ready: tick=%d floors=%d placed=%d failed=%d rejected=%d hud=%s controller=%s toolbar=%s shot=%s" % [
		int(world.tick),
		int(view.get_floor_count()) if view != null and view.has_method("get_floor_count") else 1,
		placed.size(), failed.size(), rejected.size(),
		"yes" if hud != null else "no",
		"yes" if controller != null else "no",
		"yes" if build_toolbar != null else "no",
		("yes:" + _shot_path) if _shot_path != "" else "no",
	])
	if not failed.is_empty():
		print("[main] demo layout failures: ", failed)
	if not rejected.is_empty():
		print("[main] demo command rejections: ", rejected)

func _process(delta: float) -> void:
	if world == null or clock == null:
		return
	_frame_count += 1

	# 推进模拟：固定 10Hz 时钟 → 本帧应执行的 tick 数。
	var ticks: int = int(clock.advance(delta))
	for _i in range(ticks):
		world.step()

	# 事件 → 视图 / HUD。
	var events: Array = world.drain_events()
	if view != null and is_instance_valid(view) and view.has_method("refresh"):
		view.refresh()
	if hud != null and is_instance_valid(hud) and hud.has_method("on_events"):
		hud.on_events(events)

	# 截图模式：约 120 帧后且至少 world.tick >= 60 时保存并退出。
	if _shot_path != "" and not _shot_taken and _frame_count >= SHOT_MIN_FRAMES and int(world.tick) >= SHOT_MIN_TICK:
		_take_screenshot()

func _obtain_view():
	var existing = get_node_or_null("PrototypeView")
	if existing != null:
		return existing
	var inst = null
	if ResourceLoader.exists(VIEW_SCENE_PATH):
		var packed = load(VIEW_SCENE_PATH)
		if packed is PackedScene:
			inst = (packed as PackedScene).instantiate()
	if inst == null:
		inst = PrototypeView.new()
	inst.name = "PrototypeView"
	add_child(inst)
	return inst

func _create_hud() -> void:
	if not ResourceLoader.exists(HUD_SCRIPT_PATH):
		print("[main] HUD script not found yet, running without HUD: ", HUD_SCRIPT_PATH)
		return
	var hud_script = load(HUD_SCRIPT_PATH)
	if hud_script == null:
		push_warning("[main] HUD script failed to load, running without HUD: " + HUD_SCRIPT_PATH)
		return
	var inst = hud_script.new()
	if inst == null:
		return
	if not (inst is Node):
		push_warning("[main] HUD script root is not a Node, running without HUD")
		if inst is RefCounted:
			inst = null
		return
	hud = inst
	hud.name = "PrototypeHUD"
	add_child(hud)
	if hud.has_method("setup"):
		hud.setup(world, clock, view)
	else:
		push_warning("[main] HUD has no setup(world, clock, view) method")

func _create_build_controller() -> void:
	if not ResourceLoader.exists(BUILD_CONTROLLER_SCRIPT):
		push_warning("[main] build controller script missing: " + BUILD_CONTROLLER_SCRIPT)
		return
	var script = load(BUILD_CONTROLLER_SCRIPT)
	if script == null:
		push_warning("[main] build controller script failed to load: " + BUILD_CONTROLLER_SCRIPT)
		return
	if script is Script and not (script as Script).can_instantiate():
		push_warning("[main] build controller script cannot be instantiated: " + BUILD_CONTROLLER_SCRIPT)
		return
	var inst = script.new()
	if inst == null:
		return
	if not (inst is Node):
		push_warning("[main] build controller root is not a Node")
		if inst is RefCounted:
			inst = null
		return
	controller = inst
	controller.name = "BuildController"
	add_child(controller)
	if controller.has_method("setup"):
		controller.setup(world, view)
	else:
		push_warning("[main] build controller has no setup(world, view) method")
		return
	_create_build_toolbar()

func _create_build_toolbar() -> void:
	if controller == null:
		return
	if not ResourceLoader.exists(BUILD_TOOLBAR_PATH):
		print("[main] build toolbar script not found yet, running without toolbar: ", BUILD_TOOLBAR_PATH)
		return
	var script = load(BUILD_TOOLBAR_PATH)
	if script == null:
		push_warning("[main] build toolbar script failed to load: " + BUILD_TOOLBAR_PATH)
		return
	if script is Script and not (script as Script).can_instantiate():
		push_warning("[main] build toolbar script cannot be instantiated: " + BUILD_TOOLBAR_PATH)
		return
	var inst = script.new()
	if inst == null:
		return
	if not (inst is Node):
		push_warning("[main] build toolbar root is not a Node")
		if inst is RefCounted:
			inst = null
		return
	build_toolbar = inst
	build_toolbar.name = "BuildToolbar"
	add_child(build_toolbar)
	if build_toolbar.has_method("setup"):
		build_toolbar.setup(controller)
	else:
		push_warning("[main] build toolbar has no setup(controller) method")

func _parse_args() -> void:
	var args: PackedStringArray = PackedStringArray()
	for a in OS.get_cmdline_user_args():
		args.append(a)
	for a in OS.get_cmdline_args():
		args.append(a)
	for a in args:
		if a.begins_with("--shot="):
			var p: String = a.substr(7).strip_edges()
			p = p.trim_prefix("\"").trim_suffix("\"")
			_shot_path = p
		elif a.begins_with("--speed="):
			var s: String = a.substr(8).strip_edges()
			if s.is_valid_int():
				_speed_override = maxi(0, s.to_int())

func _take_screenshot() -> void:
	_shot_taken = true
	var path: String = _shot_path
	if not (path.begins_with("res://") or path.begins_with("user://") or path.is_absolute_path()):
		path = "res://" + path
	var img: Image = null
	# 无头模式（Dummy 渲染器）没有可读的视口纹理，直接跳过，避免引擎报错噪音。
	if DisplayServer.get_name() != "headless":
		var vp := get_viewport()
		if vp != null:
			var tex := vp.get_texture()
			if tex != null:
				img = tex.get_image()
	if img != null and not img.is_empty():
		var dir_path: String = path.get_base_dir()
		if dir_path != "" and dir_path != "res://" and dir_path != "user://":
			var abs_dir: String = ProjectSettings.globalize_path(dir_path)
			if abs_dir != "":
				DirAccess.make_dir_recursive_absolute(abs_dir)
		var err: int = img.save_png(path)
		if err == OK:
			print("[main] screenshot saved: %s (%dx%d) at frame=%d tick=%d" % [path, img.get_width(), img.get_height(), _frame_count, int(world.tick)])
		else:
			print("[main] screenshot save failed (err=%d): %s" % [err, path])
	else:
		print("[main] screenshot skipped: no viewport image available (headless renderer?) at frame=%d tick=%d" % [_frame_count, int(world.tick)])
	if is_inside_tree():
		get_tree().quit()
