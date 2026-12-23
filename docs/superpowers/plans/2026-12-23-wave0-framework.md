# Wave 0 框架地基实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 建立《摩天工坊》的 Wave 0 地基：可无头测试的 `core` 基础设施、冻结的命令/事件/ID/数据契约、固定顺序的 `SimWorld` 门面、10 个模拟模块空壳、JSON 样例数据与测试运行器。

**Architecture:** 纯 GDScript（Godot 4.8）。`src/sim/` 无 Node、无 Input、确定性 10Hz tick；`src/core/` 提供时钟、RNG、命令/事件队列、ID、协议常量、数据注册；`src/tests/` 用 SceneTree 脚本在 `--headless` 下跑全部 `src/tests/test_*.gd`。并行子 agent 只拥有各自模块目录与测试文件。

**Tech Stack:** Godot 4.8、GDScript、JSON 配置、headless CI 命令 `godot --headless --path . --script res://src/tests/run_tests.gd`

**Spec:** [docs/技术架构与模块划分.md](../../技术架构与模块划分.md)、[docs/游戏设计方案-v1.md](../../游戏设计方案-v1.md)

## Global Constraints

- Godot 4.8，GDScript；模拟层是 `RefCounted`，禁止引用 Node / Input / SceneTree / `OS.get_ticks_msec()`。
- 固定步长 10 tick/秒；1x/2x/4x 只改变每秒执行 tick 数，不改结果。
- 目录即所有权：子 agent 只改自己模块目录 + 自己的 `src/tests/<module>_test.gd`；不得改 `src/core/`、`src/sim/world.gd`、`project.godot`、`src/data/`、其他模块目录。
- 跨模块只通过命令（Command）、事件（Event）、只读查询（Query）与实体 ID。
- 每个模块实现 `setup / step / handle_command / to_dict / from_dict`，并交付无头测试。
- 先 `git init` 可选；本计划不自动提交（用户未要求 commit）。

## Review Focus

- 1x 与 4x 下同 seed 运行 N tick 结果必须一致（时钟只决定每秒跑几个 tick）。
- 未知命令类型 / 缺字段载荷必须返回 false 并产生 `CommandRejected` 事件，不能静默吞掉或崩。
- 模块 `from_dict` 必须能还原 `to_dict` 的结果（存档往返）。
- JSON 缺字段/未知 id 时 DataRegistry 要给出明确错误而不是空值。
- 事件队列在 tick 内可累积、由 view 读取后清空；未被读取不得无限增长（上限保护）。

---

### Task 1: `src/core/` 基础设施

**Files:**
- Create: `src/core/protocol.gd`, `src/core/ids.gd`, `src/core/rng.gd`, `src/core/command_queue.gd`, `src/core/event_queue.gd`, `src/core/sim_clock.gd`, `src/core/data_registry.gd`
- Test: `src/tests/test_core.gd`

**Interfaces (Produces):**
- `Protocol.Phase` 常量 `NIGHT=0, DAY=1`；`Protocol.TileKind`、`Protocol.EntityKind`、`Protocol.Cmd`、`Protocol.Evt` 常量
- `Ids.make(kind:int, index:int, gen:int=0) -> int`、`Ids.kind_of(id:int) -> int`、`Ids.index_of(id:int) -> int`、`Ids.gen_of(id:int) -> int`
- `Rng.new(world_seed:int)`、`Rng.for_system(name:String) -> RandomNumberGenerator`（派生独立流，可复现）
- `CommandQueue.push(type:StringName, payload:Dictionary) -> void`、`drain() -> Array[Dictionary]`
- `EventQueue.emit(type:StringName, payload:Dictionary) -> void`、`drain() -> Array[Dictionary]`、`pending_count() -> int`
- `SimClock`：`speed`（0 暂停 / 1 / 2 / 4）、`advance(delta:float) -> int`（返回本次应执行的 tick 数，余数累积）
- `DataRegistry.load_all(root:String="res://src/data") -> bool`、`get_item(id)`、`get_machine(id)`、`get_recipe(id)`、`get_route_tile(id)`、`get_balance()`、`errors: Array[String]`

- [ ] 写 `src/tests/test_core.gd`（IDs 编解码往返、RNG 同种子同结果/不同系统流不同、CommandQueue/EventQueue 出入、SimClock 1x/4x/暂停、DataRegistry 加载）
- [ ] 跑测试确认失败（文件不存在）
- [ ] 实现上述 7 个 core 文件
- [ ] 跑测试确认通过

### Task 2: `src/data/` 样例配置

**Files:** `src/data/items.json`, `src/data/recipes.json`, `src/data/machines.json`, `src/data/route_tiles.json`, `src/data/balance.json`；Test: `src/tests/test_data.gd`

- 按设计文档第 4 节录物品（wheat/flour/dough/bread/cake/recyclable/scrap）、配方、设备（source/mill/kneader/bread_oven/cake_oven/shelf/scrap_recycler/cash_recycler/splitter/merger）、动线格（walkway/entrance/exit/escalator/checkout/auto_checkout）、balance（day_seconds=600 等）
- 测试：DataRegistry 加载全部 json、关键 id 存在、引用完整（配方引用的物品/机器存在）

### Task 3: `src/sim/` 系统基类、10 个模块空壳、SimWorld 门面

**Files:** `src/sim/system_base.gd`, `src/sim/world.gd`, 10 个 system stub：
`src/sim/grid/grid_system.gd` (S1)、`src/sim/logistics/belt_system.gd` (S2)、`src/sim/logistics/vertical_belt_system.gd` (S3)、`src/sim/production/production_system.gd` (S4)、`src/sim/recycle/recycle_system.gd` (S5)、`src/sim/workforce/workforce_system.gd` (S6)、`src/sim/retail/retail_system.gd` (S7)、`src/sim/customer/customer_system.gd` (S8)、`src/sim/economy/economy_system.gd` (S9)、`src/sim/schedule/day_cycle_system.gd` (S10)

**Interfaces (Produces):** `SystemBase` 方法 `module_id() -> String`、`setup(world)`、`step(tick:int)`、`handle_command(type:StringName, payload:Dictionary) -> bool`、`to_dict() -> Dictionary`、`from_dict(d:Dictionary) -> bool`；`SimWorld.new(seed:int=1)`、`setup()`、`queue_command(type:StringName, payload:Dictionary)`、`step()`、`drain_events() -> Array[Dictionary]`、`get_system(module_id:String)`、`to_dict()/from_dict()`。

- `SimWorld.step()`：tick 开始统一派发命令（每个 system 按序尝试，无人认领→`CommandRejected`），再按固定顺序调用 system.step，再派发事件；固定顺序：S10→S6→S4→S3→S2→S7→S8→S5→S9（对应架构 3.2）。
- 测试 `src/tests/test_world.gd`：system 注册顺序、命令分发与拒绝、事件队列、两次同 seed 世界跑 100 tick 状态摘要一致、存档往返。

### Task 4: 测试运行器

**Files:** `src/tests/test_base.gd`, `src/tests/run_tests.gd`

- `TestBase` 提供 `eq/ne/ok/not_ok`，记录失败信息；runner 扫描 `res://src/tests/test_*.gd`，实例化后调用所有 `test_*` 方法，打印 PASS/FAIL 汇总，失败时 `quit(1)`。
- 命令：`"/c/Program Files (x86)/Steam/steamapps/common/Godot Engine/godot.windows.opt.tools.64.exe" --headless --path . --script res://src/tests/run_tests.gd`

### Task 5: 验收

- 跑全量测试全绿；确认 `src/sim/` 不引用 Node/Input/SceneTree；冻结契约并在 `docs/模块任务书/` 输出 10 个模拟模块的子 agent 任务书。
