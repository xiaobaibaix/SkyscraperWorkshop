extends SceneTree
## 无头测试运行器：
## godot --headless --path . --script res://src/tests/run_tests.gd
## 自动发现 tests/test_*.gd，每个实例运行所有 test_* 方法。

func _initialize() -> void:
	var total := 0
	var failed_tests := 0
	var files: Array[String] = []
	var dir := DirAccess.open("res://src/tests")
	if dir == null:
		printerr("无法打开 res://src/tests")
		quit(2)
		return
	for f in dir.get_files():
		if f.begins_with("test_") and f.ends_with(".gd") and f != "test_base.gd":
			files.append(f)
	files.sort()
	for f in files:
		var path := "res://src/tests/" + f
		var script = load(path)
		if script == null:
			printerr("加载失败: " + path)
			failed_tests += 1
			total += 1
			continue
		var inst = script.new()
		for m in inst.get_method_list():
			var method_name: String = m["name"]
			if not method_name.begins_with("test_"):
				continue
			total += 1
			inst.failures.clear()
			inst.current_test = method_name
			inst.call(method_name)
			if inst.failures.is_empty():
				print("PASS  %s :: %s" % [f, method_name])
			else:
				failed_tests += 1
				print("FAIL  %s :: %s" % [f, method_name])
				for msg in inst.failures:
					print("        - " + msg)
	print("SUMMARY: %d tests, %d passed, %d failed" % [total, total - failed_tests, failed_tests])
	quit(1 if failed_tests > 0 else 0)
