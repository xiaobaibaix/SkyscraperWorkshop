extends "res://src/tests/test_base.gd"

const DataRegistry = preload("res://src/core/data_registry.gd")

func test_load_all_ok() -> void:
	var reg := DataRegistry.new()
	ok(reg.load_all("res://src/data"), "load_all failed: " + str(reg.errors))
	eq(reg.errors.size(), 0)
	ok(reg.is_loaded())

func test_expected_entries() -> void:
	var reg := DataRegistry.new()
	reg.load_all("res://src/data")
	for item_id in ["wheat", "flour", "dough", "bread", "cake", "recyclable", "scrap"]:
		ok(reg.has_item(item_id), "missing item " + item_id)
	eq(reg.get_item("bread")["price"], 8)
	eq(reg.get_item("cake")["shelf_life_h"], 48)
	var cake_recipe: Dictionary = reg.get_recipe("cake")
	eq(cake_recipe["inputs"]["dough"], 2)
	eq(reg.get_machine("mill")["recipe"], "flour")
	eq(reg.get_route_tile("checkout")["service_seconds"], 3.0)
	var bal: Dictionary = reg.get_balance()
	eq(bal["day_seconds"], 600)
	eq(bal["night_seconds"], 600)
	eq(bal["starting_cash"], 150)
	eq(bal["starting_workers"], 4)

func test_missing_dir_reports_errors() -> void:
	var reg := DataRegistry.new()
	not_ok(reg.load_all("res://src/data_not_exists"))
	ok(reg.errors.size() > 0, "should record errors")
	not_ok(reg.is_loaded())
