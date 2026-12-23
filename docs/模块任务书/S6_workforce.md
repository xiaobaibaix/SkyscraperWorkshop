# S6 Workforce — 工人与工资

**目录/文件（你拥有）**：`src/sim/workforce/workforce_system.gd`、`src/tests/test_workforce.gd`

**依赖**：`world.data.get_balance()`；`S10_day_cycle.get_phase()`；`S4_production.get_floor_demand(floor)` 与 `set_floor_speed_factor(floor, factor)`；`S9_economy`（扣招聘费/发工资：`spend(amount) -> bool`、`record_cost(category, amount)`）。

**职责与数据**：
- `total_workers`（初始 `balance.starting_workers` = 4）
- `hire_cost_current`（初始 80，每招 1 人上涨 `hire_cost_growth` = 10）
- `cashier_count`（白班收银员人数）
- `floor_weights: Dictionary {floor: int}`（各层工厂人手权重/人数，按比例归一化；默认给 1 层分配全部）
- 工资：每人每天 `worker_wage_per_day` = 5；在**每天结束**（监听 `EVT_PHASE_CHANGED` 到 NIGHT 或 DAY 结束的约定——以 S10 抛出的 `EVT_DAY_SETTLED` 为准）调用 `economy.record_cost("wages", total_workers * 5)` 并 `economy.spend(...)`（允许透支记录为负，不阻止）。

**每 tick 计算速度系数**：
- 白班（DAY）：工厂可用人手 = `total_workers - cashier_count`
- 夜班（NIGHT）：收银停业，店员全部回厂，工厂可用人手 = `total_workers`
- 按 `floor_weights` 比例分配到各层；每层 `factor = clamp(assigned / max(1, S4.get_floor_demand(floor)), 0, 1)`；调用 `S4.set_floor_speed_factor(floor, factor)`。
- 没有设备的楼层系数为 1（无需求）。

**对外接口**：`get_total_workers() -> int`、`get_cashier_count() -> int`、`get_assignable_cashiers() -> int`、`get_hire_cost() -> int`、`get_wage_bill() -> int`、`get_floor_factor(floor) -> float`、`get_floor_assignment(floor) -> int`。
**命令**：`CMD_HIRE_WORKER{n}`（n 默认 1，需付招聘费）、`CMD_FIRE_WORKER{n}`、`CMD_SET_STAFFING{floor:int, weight:int}`、`{cashiers:int}`（负载字段可同时包含）。

**测试要点**（`src/tests/test_workforce.gd`）：
- 初始 4 人、招聘费递增、招聘扣钱、解雇减少人数但不退招聘费
- 白班/夜班可用工厂人手不同（夜班多出 cashier 数）
- 按楼层权重分配与 factor 计算（不足 1、恰好 1、超员截断为 1）
- 每日工资结算入账
- `to_dict/from_dict` 往返一致
