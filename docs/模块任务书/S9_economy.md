# S9 Economy — 需求、定价、财务与结算

**目录/文件（你拥有）**：`src/sim/economy/economy_system.gd`、`src/tests/test_economy.gd`

**依赖**：`world.data.get_balance()`、`ItemPool`/S4 等通过调用方传入金额；S10 在日终调用 `finalize_day(day)`；S6/S7/S8 调用本模块记账接口。

**职责与数据**：
- `cash`（初始 `balance.starting_cash` = 150，可负）
- 当天天数 `day`（由 S10 同步或本模块监听 `EVT_PHASE_CHANGED`；以 S10 提供 `get_day()` 为准）
- 每个商品的 `price_mult`（默认 1.0，范围 `price_min_mult..price_max_mult`）
- 当天营销投入 `marketing_budget`（0..`marketing_max`）
- 促销日：`day % promo_every_days == 0` 时，玩家可选 1 个促销商品（默认无）→ 该商品需求 × `promo_multiplier`，售价上限为基础价 × 0.9
- 需求板：`get_demand_board() -> Dictionary`（每商品：`{base, expected, variance}`，expected = round(基础需求 × 1.06^(day-1))）；真实需求用 `world.rng.for_system("S9_economy")` 的 `0.9–1.1` 系数并缓存：`get_effective_demand(item_type) -> float`（含价格弹性 `p(m)` 与促销/营销系数）
- 价格弹性（设计文档 5.2）：`m > 1: p = max(0.4, 1 - 0.8*(m-1))`；`m <= 1: p = 1 + 0.5*(1-m)`
- 营销：每 1 币 → 真实需求总量 +0.6%（边际递减可用线性近似，先实现线性；汇总在 `get_effective_demand` 的全局倍率 `1 + marketing_budget * marketing_rate`）
- **记账 API**：
  - `spend(amount: int) -> bool`（现金不足返回 false 不扣；允许 force 参数用于工资）、`add_cash(amount)`
  - `record_sale(item_type: String, amount: int) -> void`
  - `record_lost_sale(reason: String, item_type: String) -> void`
  - `record_cost(category: String, amount: int) -> void`
  - `credit_recycle(amount: int) -> void`
  - `get_price(item_type: String) -> int`（基础价 × 价格倍率 × 促销上限，四舍五入）
  - `get_cash() -> int`、`get_price_mult(item_type) -> float`
- **日终结算**：`finalize_day(day: int) -> Dictionary`：生成报告（营业额、售出明细、临期折价损失、缺货流失/收银不足/无路线流失、过期回收、成本原料/工资/营销、净利润、现金余额、诊断提示文本——提示先留空数组）；发出 `EVT_DAY_SETTLED{report}`；清空当日流水与营销预算。报告保存到 `get_last_report()`。

**命令**：`CMD_SET_PRICE{item, mult}`、`CMD_SET_MARKETING{amount}`、`CMD_SET_PROMO{item}`（空字符串取消促销；非促销日拒绝）。其余未知返回 false。

**测试要点**（`src/tests/test_economy.gd`）：
- 初始现金 150；spend 成功/不足失败；工资允许透支
- 价格倍率上下限与弹性公式数值（m=1.2 → p=0.84；m=0.8 → p=1.1）
- 需求随天数增长、促销日 ×1.8 且价格上限 0.9
- 销售/流失/成本入账与 `finalize_day` 报告数值正确、日终清账
- `to_dict/from_dict` 往返一致
