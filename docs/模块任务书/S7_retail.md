# S7 Retail — 货架与收银

**目录/文件（你拥有）**：`src/sim/retail/retail_system.gd`、`src/tests/test_retail.gd`

**依赖**：S1 布局事件/查询；S2 `ItemPool`（`get_item/destroy_item`）；S9 `economy.get_price(item_type) / record_sale(...) / record_lost_sale(...)`；`src/data/machines.json` 的 shelf（capacity 16）与 `route_tiles.json` 的 checkout / auto_checkout。

**职责**：
- **货架**（`TILE_SHELF`，占 1×2，布局由 S1 通知）：每货架按物品类型计库存（总容量 16，或单类容量 16——采用**总容量 16**，可放多品类）；`try_accept(floor, cell, item_id) -> bool`：从传送带接收成品（`kind == "product"`）；满则拒收（回压）。
- 查询：`get_shelf_stock(floor, cell) -> Dictionary{item_type: count}`、`get_shelf_total(floor, cell) -> int`、`get_shelf_types(floor, cell) -> Array`、`has_stock(floor, cell, item_type) -> bool`。
- 售卖接口（由 S8 调用）：`try_sell(floor, cell, item_type) -> Dictionary`：成功返回 `{ok: true, price: 实收金额, discount: bool}` 并从货架扣 1 个物品（销毁 ItemPool 物品），记录到 Economy（`economy.record_sale(item_type, amount)`）；无货返回 `{ok:false, reason:"out_of_stock"}`。临期折扣由 S8 通过 `S5.is_near_expiry` 传入或本模块查物品出生时间后按 5 折计算。
- **收银**（`TILE_CHECKOUT` 收银台、`TILE_AUTO_CHECKOUT` 自动收银机，布局由 S1 通知）：
  - 收银台：使用时需要 1 名店员岗位；服务时间 3.0s/单；本模块提供 `request_checkout(floor, cell) -> bool`（服务中返回 false → 顾客排队/等待）。
  - 自动收银机：15 单/分钟（服务 4.0s/单），不占人。
  - 每 tick 推进收银服务计时，完成后在下一 tick 可接新单。
- 员工数来自 S6：`get_cashier_count()`；白班才有收银服务（S10 phase == DAY）。

**命令**：无专有命令（布局由 S1 事件通知）。

**测试要点**（`src/tests/test_retail.gd`）：
- 货架容量 16 满则拒收；接收成品、拒绝中间品/原料
- `try_sell` 扣库存并记账正确、缺货返回失败、临期 5 折
- 收银台服务中被占、3s 后可接新单；自动收银机 15 单/分钟
- 收银员不足时超出服务能力（由 S8 处理流失，本模块只做单点状态）
- `to_dict/from_dict` 往返一致（库存与收银进行中状态）
