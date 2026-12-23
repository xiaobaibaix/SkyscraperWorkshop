# S4 Production — 机器与配方

**目录/文件（你拥有）**：`src/sim/production/production_system.gd`、`src/tests/test_production.gd`

**依赖**：S1 布局事件/查询；`world.data`（`get_machine`, `get_recipe`, `get_balance`）；S2 的 `ItemPool`（`world.get_system("S2_belt")` 的 `create_item/get_item/destroy_item`）。

**职责**：
- 管理所有 `TILE_MACHINE` 格（含 `TILE_SOURCE` 进货口？——**是**，进货口也归本模块：按 1 件/秒消耗现金换小麦，由 S9 `economy.spend(1)` 扣款，余额不足则停）。
- 机器类型来自 `src/data/machines.json`（`mill/kneader/bread_oven/cake_oven/...`）；配方来自 `src/data/recipes.json`（`kind == "craft"` 的才归本模块，`recycle*` 归 S5）。
- 机器状态：`idle / running / blocked_output / no_input / no_worker`，`progress`（tick 或毫秒整数），输入缓冲 4、输出缓冲 2。
- 对外接口：
  - `try_accept_input(floor: int, cell: Vector2i, item_id: int) -> bool`：只接受配方所需且缓冲未满
  - `get_machine_state(floor, cell) -> Dictionary`
  - `get_floor_demand(floor) -> int`（该层设备需要工人数，供 S6 算速度系数）
  - `set_floor_speed_factor(floor: int, factor: float)`（S6 每 tick 调用；factor∈[0,1]，加工进度按 factor 缩放；0 时不推进）
  - `get_throughput(floor, cell) -> float`（可选统计，给结算归因）
- 每完成一次配方：从输入缓冲扣料、产出进输出缓冲（满则 blocked_output），输出由本模块尝试推给前方相邻格（传送带 `S2.try_accept` / 垂直带 `S3.try_accept` / 货架 `S7.try_accept`）。物品 ID 用 ItemPool 创建。

**事件**：`EVT_MACHINE_STATE{floor, cell, machine, state, rate}`（状态或速度系数变化时发）、`EVT_ITEM_PRODUCED{item, item_type, floor, cell, machine}`。

**时序**：S4 的 `step` 在 S2 之前执行（见 `Protocol.SYSTEM_ORDER`），输出推给传送带时传送带在本 tick 稍后处理。

**测试要点**（`src/tests/test_production.gd`）：
- 单台磨粉机：喂小麦 → 2.0s（20 tick）后产出面粉；输入不足时不空转产出
- 工人系数 0.5 → 耗时翻倍；0 → 不推进
- 输出缓冲满 → blocked_output，不再吃料；下游恢复后继续
- 蛋糕炉一次吃 2 面团
- 进货口按速率出小麦并触发扣款调用
- `to_dict/from_dict` 往返一致（含进行中进度与缓冲）
