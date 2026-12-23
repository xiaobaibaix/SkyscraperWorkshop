# S2 ItemLogistics — 物品池与平面传送带

**目录/文件（你拥有）**：`src/sim/logistics/belt_system.gd`（可拆分 `item_pool.gd` 等同目录文件）、`src/tests/test_belt.gd`

**依赖**：`world.get_system("S1_grid")` 查询布局；`world.get_system("S4_production").try_accept_input(floor, cell, item_id)`、`S7_retail.try_accept(floor, cell, item_id)`、`S5_recycle.try_accept(...)` 作为传送带下游投递入口（对方未实现时判空跳过）。

**职责**：
1. **ItemPool**（SoA / 并行数组，实体 ID 用 `src/core/ids.gd` 的 `ENTITY_ITEM`）：
   - `create_item(type: String, born_tick: int) -> int`
   - `destroy_item(id: int) -> bool`
   - `has_item(id) -> bool`、`get_item(id) -> Dictionary`（至少含 `type, born_tick, floor, cell, pos_milli`）
   - `item_count() -> int`
   - `transform_item(id, new_type) -> bool`（供 S5 过期转待回收物用）
   - `iter_ids() -> PackedInt32Array`（只读遍历用）
2. **平面传送带**：每格 4 个槽位；速度基础 1.0 格/秒（10 tick/秒 → 100 毫格/tick，用整数定点 `pos_milli` 0..999）；支持拐弯；**回压**：下游无空位则上游顶停；分流器 `TILE_SPLITTER`（1 进 2 出轮询）与合流器 `TILE_MERGER`（2 进 1 出轮询）。
3. 对外接口：`try_accept(from_floor, from_cell, item_id) -> bool`（从相邻格/机器出口塞进来）、`has_space(floor, cell) -> bool`。物品到达格尾时按方向交给下一格（传送带 / 分流器 / 合流器 / 垂直带 / 机器入口 / 货架 / 回收设施 / 货源不接），都不接则停住。
4. **只处理 `TILE_BELT / TILE_SPLITTER / TILE_MERGER` 上的物品**；`TILE_VERTICAL_BELT` 由 S3 管。

**命令**：无专有命令（布局变更由 S1 的 `EVT_TILE_PLACED/REMOVED` 通知本模块更新槽位）。

**事件**：`EVT_ITEM_MOVED{item, from_floor, from_cell, to_floor, to_cell, pos_milli}`（可只在跨格时发）。

**性能纪律**：只遍历「活跃格」（有物品或上 tick 有变动的传送带格）；数组预分配；tick 内不新建 Dictionary 大对象；按链下游→上游顺序推进，保证每个物品每 tick 最多前进一次。

**测试要点**（`src/tests/test_belt.gd`）：
- 一条直线传送带：物品逐格移动、速度与节拍正确
- 拐弯传送带按方向走
- 下游停机时回压（槽满、物品不丢失、不重叠）
- 分流器轮询、合流器交替
- 物品数据 `to_dict/from_dict` 往返一致；destroy 后 ID 不复用冲突
