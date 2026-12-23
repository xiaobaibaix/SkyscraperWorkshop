extends RefCounted
## 固定 10 tick/s 的模拟时钟。speed: 0=暂停, 1/2/4=倍速。
## advance(delta) 返回本帧应执行的 tick 数；余数累积，保证倍速下结果只取决于 tick 序列。

const TICK_RATE := 10.0

var speed: int = 1
var _accum: float = 0.0

func set_speed(p_speed: int) -> void:
	speed = maxi(0, p_speed)

func advance(delta: float) -> int:
	if speed <= 0 or delta <= 0.0:
		return 0
	_accum += delta * float(speed)
	var ticks := int(floor(_accum * TICK_RATE + 1e-9))
	if ticks > 0:
		_accum -= float(ticks) / TICK_RATE
	if _accum < 0.0:
		_accum = 0.0
	return ticks
