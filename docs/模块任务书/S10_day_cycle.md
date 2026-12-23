# S10 DayCycle — 昼夜周期

**目录/文件（你拥有）**：`src/sim/schedule/day_cycle_system.gd`、`src/tests/test_day_cycle.gd`

**依赖**：`world.data.get_balance()`（`day_seconds` 600、`night_seconds` 600）；S9 Economy 的 `finalize_day(day) -> Dictionary`；事件常量 `Protocol.EVT_PHASE_CHANGED / EVT_DAY_SETTLED`。

**职责与数据**：
- 顺序：**NIGHT（夜班，600s）→ DAY（白班，600s）→ 日终结算 → 下一天 NIGHT**。开局：`day = 1`，`phase = NIGHT`，`phase_tick = 0`。
- 1s = 10 tick（`tick_rate`）；`phase_ticks = seconds * tick_rate`。
- 每 tick：`phase_tick += 1`；到达阶段时长 → 切换阶段并 `world.events.emit(EVT_PHASE_CHANGED, {day, phase, prev_phase})`；DAY 结束时调用 `S9.finalize_day(day)`（它自己发 `EVT_DAY_SETTLED`）、`day += 1`、回到 NIGHT。
- 速度/暂停属于渲染层的 `SimClock`，不在本模块；本模块始终按 tick 推进。
- 查询 API：`get_phase() -> int`（`Protocol.PHASE_NIGHT / PHASE_DAY`）、`get_phase_name() -> String`、`get_day() -> int`、`get_phase_ticks_total() -> int`、`get_phase_tick() -> int`、`get_phase_progress() -> float`（0..1）。
- 命令：无专有命令（可忽略）。

**事件**：`EVT_PHASE_CHANGED{day, phase, prev_phase}`；日终由 S9 发出 `EVT_DAY_SETTLED`。

**测试要点**（`src/tests/test_day_cycle.gd`）：
- 开局 day=1 phase=NIGHT；600s=6000 tick 后切 DAY，再 6000 tick 后回 NIGHT 且 day=2
- 每次阶段切换恰好发一次 `EVT_PHASE_CHANGED`；日终调用 `finalize_day(1)`
- 进度函数 0 到接近 1
- 使用可注入的短时长（通过 `world.data` 或构造参数）测试快速推进——设计 `setup` 时读取 balance，测试可临时创建带客户 balance 的 DataRegistry 或调用内部 `configure(day_ticks, night_ticks)` 公开方法（加上：`configure(day_ticks:int, night_ticks:int) -> void` 供测试与调试）
- `to_dict/from_dict` 往返一致
