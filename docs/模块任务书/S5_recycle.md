# S5 FreshnessRecycling — 保质期与回收

**目录/文件（你拥有）**：`src/sim/recycle/recycle_system.gd`、`src/tests/test_recycle.gd`

**依赖**：S2 `ItemPool`（`iter_ids`, `get_item`, `transform_item`, `destroy_item`）；`world.data`（`get_item` 查 `shelf_life_h`；`get_balance` 的昼夜秒数换算 tick）。

**职责**：
1. **保质期**：每 tick 检查所有物品年龄（`age = tick - born_tick`，1 个完整昼夜 = `day_seconds + night_seconds` 秒 = 12 游戏小时 → 换算 `shelf_life_h` 为 tick）。当年龄超过保质期：
   - 物品类型变为 `"recyclable"`（调用 `ItemPool.transform_item`），发 `EVT_ITEM_EXPIRED{item, from_type}`；**物品仍留在原地占位**（传送带/货架），不会自动消失。
   - 临期标记：剩余保质期 < 6 游戏小时时，在物品上记录 `discount = true`（或提供 `is_near_expiry(item_id) -> bool` 查询给 S7 定价用）。
2. **回收设施**：拥有 `TILE_RECYCLE_SCRAP` 与 `TILE_RECYCLE_CASH` 格（布局由 S1 通知）。
   - `try_accept(floor, cell, item_id) -> bool`：只接受 `type == "recyclable"`；每格 1 个槽位（处理中占位）。
   - `TILE_RECYCLE_SCRAP`：2.0s 把待回收物变为 `scrap` 物品（同 item id 改类型），推给前方相邻传送带/容器。
   - `TILE_RECYCLE_CASH`：2.0s 销毁待回收物，按该物品原成本的 `cash_fraction`（`recipes.json` 的 `cash_from_recyclable`，默认 0.3）调用 `S9_economy.credit_recycle(amount)` 折现；发 `EVT_ITEM_RECYCLED{item, mode: "cash", amount}`。
   - 设施出口被堵/满 → 停止接收（回压）。
- 接口：`get_recycled_stats() -> Dictionary`（供结算归因）。

**测试要点**（`src/tests/test_recycle.gd`）：
- 到期物品变 recyclable 且仍在原处；未到期不变
- 临期阈值标记（6h）
- 废料回收机把 recyclable 变 scrap；非 recyclable 拒收
- 低价回收机销毁并调用 Economy 入账该金额
- 回收机堵塞时回压
- `to_dict/from_dict` 往返一致
