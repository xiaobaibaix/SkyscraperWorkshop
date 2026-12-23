extends RefCounted
## 测试基类：极简断言（不依赖 GUT 等框架）。

var failures: Array[String] = []
var current_test: String = ""

func ok(cond: bool, msg: String = "") -> void:
	if not cond:
		failures.append("expected truthy: " + msg)

func not_ok(cond: bool, msg: String = "") -> void:
	if cond:
		failures.append("expected falsy: " + msg)

func eq(actual, expected, msg: String = "") -> void:
	if actual != expected:
		failures.append("%s expected <%s> got <%s>" % [msg, str(expected), str(actual)])

func ne(actual, unexpected, msg: String = "") -> void:
	if actual == unexpected:
		failures.append("%s expected != <%s>" % [msg, str(unexpected)])

func fail(msg: String) -> void:
	failures.append(msg)
