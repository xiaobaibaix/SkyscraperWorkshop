# S3 VerticalBelt — 垂直传送带（提升带）

**目录/文件（你拥有）**：`src/sim/logistics/vertical_belt_system.gd`、`src/tests/test_vertical_belt.gd`

**依赖**：S1 查询格子；S2 `ItemPool` 的 `create_item` / `get_item` / `transform_item` 等（`world.get_system("S2_belt")`）；下游投递与 S2 相同的 `try_accept` 约定。

**职责**：
- 垂直传送带是传送带家族的一种类型（类似《幸福工厂》的提升带），**不是独立货梯**。
- 每个 `TILE_VERTICAL_BELT` 格连接 `(floor, cell)` 与 `(floor+1, cell)` 或 `(floor, cell)` 与 `(floor-1, cell)`，方向 `VERT_UP(0) / VERT_DOWN(1)`（`protocol.gd`）；同坐标逐层叠放即形成多层竖井。
- 每段容量（v1：4 个槽位，可后续升级），速度 v1：2 格/秒（200 毫格/tick，定点）；有入口与出口接口，**回压规则与平面带一致**。
- 接口：`try_accept(floor, cell, item_id) -> bool`、`has_space(floor, cell) -> bool`、`get_slot_count(floor, cell) -> int`；物品沿竖井连续移动，到达目标层出口后交给对面同坐标的接收方：优先垂直带继续同向，其次平面传送带/机器/货架/回收设施（沿用 S2 的投递规则）。
- 俯视表现需要的查询：`get_vertical_items(floor, cell) -> Dictionary`（在途数量与方向，给 V3/V4 用）。

**事件**：`EVT_ITEM_MOVED{item, floor, cell, vertical_dir, pos_milli}`（仅跨层/交接时）。

**测试要点**（`src/tests/test_vertical_belt.gd`）：
- 单层时不能通过 `can_place`（由 S1 校验，本模块测试 `try_accept` 在不存在的上层返回 false）
- 两层之间上行/下行搬运正确、速度与容量正确
- 三层连续竖井：上行物品能一直送到顶楼
- 出口被堵 → 回压到入口，不丢物品
- `to_dict/from_dict` 往返一致（在途物品完整恢复）
