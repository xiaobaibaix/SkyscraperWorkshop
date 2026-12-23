# S8 CustomerFlow — 顾客动线与顾客

**目录/文件（你拥有）**：`src/sim/customer/customer_system.gd`（可拆分 `route_graph.gd`）、`src/tests/test_customer.gd`

**依赖**：S1 布局查询/事件；S7 `try_sell / get_shelf_* / request_checkout`；S9 `get_effective_demand(item_type) / record_lost_sale(reason, item_type)`；S10 `get_phase()`。

**职责**：
1. **动线图**：节点 = 可走格子（`TILE_WALKWAY / ENTRANCE / EXIT / ESCALATOR / CHECKOUT / AUTO_CHECKOUT`）；边 = 4 邻接；`TILE_ESCALATOR` 连接上下相邻层同坐标格（可走，对应 "扶梯/客梯"）。布局变异时（S1 事件）标脏，下次 step 懒重算。
   - 连通性校验：`validate_layout() -> Array[String]`（入口 → 至少一个货架 → 出口，否则列出问题），供放置预览与 UI 提示。
   - 以出口（无出口时以入口）为目标的 BFS **流场**：`next_dir(floor, cell) -> int`（O(1) 查询）。
2. **顾客生成**：只在 DAY 阶段生成；总到达率 = 当天有效需求之和 / 白班秒数；时间均匀到达 + 使用 `world.rng.for_system("S8_customer")` 的微小随机间隔；每个顾客随机抽取 1 个想买的商品（按当天各商品有效需求比例），生成在入口格。
3. **行进与购买**：每 tick 按速度（v1：2 格/秒）沿流场向出口前进；经过/停在紧邻货架且该货架有他想要的商品时，尝试 `S7.try_sell` → 成功则记录已买（每人限购 1 件），否则继续；到收银台/自动收银机时若附近有（简化：在收银格上）调用 `request_checkout`，被占则等待（最多 8 秒，超时离场并 `record_lost_sale("checkout_full", item_type)`）；到出口离场。没买到货到达出口 → `record_lost_sale("out_of_stock", item_type)`（如果动线从未经过该商品货架 → `record_lost_sale("no_route", item_type)`）。
4. **顾客实体**：轻量结构数组 `{id, floor, cell, pos_milli, want_type, state, bought, wait_ticks}`；提供 `get_customer_positions() -> Array` 给表现层。

**事件**：`EVT_CUSTOMER_SPAWNED{id, want_type}`、`EVT_CUSTOMER_LEFT{id, bought, reason}`。

**测试要点**（`src/tests/test_customer.gd`）：
- 简单直通道 + 入口/出口/货架：顾客生成→经过货架买到→出口离场；`record_sale` 被调用
- 无货架在动线上 → no_route 流失；货架无货 → out_of_stock 流失
- 收银台排队超过 8s → checkout_full 流失
- 多楼层扶梯连通时顾客能上楼买货再下楼离开
- 断开的通道不生成/立即离场不崩溃（validate_layout 报错）
- 夜班不生成顾客；`to_dict/from_dict` 往返一致
