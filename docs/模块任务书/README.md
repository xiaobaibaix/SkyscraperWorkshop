# 模块任务书（Wave 1 / Wave 2）

每个模拟模块 = 一位子 agent = 一个目录 + 一个测试文件。开工前先读：
- [技术架构与模块划分.md](../技术架构与模块划分.md)（全局架构、并行纪律）
- [游戏设计方案-v1.md](../游戏设计方案-v1.md)（玩法规则）
- `src/core/`、`src/sim/system_base.gd`、`src/sim/world.gd`（已冻结的契约，只读，不可改）

## 公共规则

- **只改自己拥有的文件**：本模块的 `src/sim/<目录>/*.gd`（由你新建）+ `src/tests/test_<module>.gd`。不得修改 `src/core/`、`src/sim/world.gd`、`project.godot`、`src/data/`、其他模块目录或别人的测试。
- 模块脚本 `extends "res://src/sim/system_base.gd"`，实现 `module_id / setup / step / handle_command / to_dict / from_dict`。
- 模块间只通过 `world.get_system("Sx_...")` 调对方的公开方法、`world.events.emit` 发事件、`world.queue_command` 收命令；不直接读写对方内部数据。
- 随机数只用 `world.rng.for_system("<module_id>")`；时间只用 `tick` 参数与 `data.get_balance()` 里的秒数 × 10 tick/秒。
- 所有 `to_dict()` 结果必须能被 `from_dict()` 原样还原（测试覆盖往返）。
- 测试命令（必须全绿才算交付）：
  `"/c/Program Files (x86)/Steam/steamapps/common/Godot Engine/godot.windows.opt.tools.64.exe" --headless --path . --script res://src/tests/run_tests.gd`

## 模块索引

| 波次 | 模块 | 文件 |
|---|---|---|
| Wave 1a | S1 GridLayout | [S1_grid.md](S1_grid.md) |
| Wave 1b | S2 ItemLogistics | [S2_belt.md](S2_belt.md) |
| Wave 1b | S3 VerticalBelt | [S3_vertical_belt.md](S3_vertical_belt.md) |
| Wave 1a | S4 Production | [S4_production.md](S4_production.md) |
| Wave 1a | S5 FreshnessRecycling | [S5_recycle.md](S5_recycle.md) |
| Wave 1a | S6 Workforce | [S6_workforce.md](S6_workforce.md) |
| Wave 1b | S7 Retail | [S7_retail.md](S7_retail.md) |
| Wave 1b | S8 CustomerFlow | [S8_customer.md](S8_customer.md) |
| Wave 1a | S9 Economy | [S9_economy.md](S9_economy.md) |
| Wave 1a | S10 DayCycle | [S10_day_cycle.md](S10_day_cycle.md) |
