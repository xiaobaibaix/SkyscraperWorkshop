# S1 GridLayout — 楼层与网格

**目录/文件（你拥有）**：`src/sim/grid/grid_system.gd`（可拆分同目录子文件）、`src/tests/test_grid.gd`

**职责**：唯一拥有楼层尺寸、格子数组（TileKind / 方向 / 占用者）、放置合法性与布局命令；其他模块通过公开查询与事件得知布局。

**数据**：
- `floors: Array`：每层 `{w, h, kind: PackedByteArray, dir: PackedByteArray, occupant: PackedInt32Array, meta: Dictionary}`。初始 1 层，尺寸取 `balance.starting_floor_w/h`（12×8）。
- 格子类型常量用 `res://src/core/protocol.gd` 的 `TILE_*`。

**必须实现的公开方法**（供其他模块与测试调用）：
- `get_floor_count() -> int`、`get_floor_size(floor: int) -> Vector2i`
- `in_bounds(floor: int, cell: Vector2i) -> bool`
- `get_kind(floor: int, cell: Vector2i) -> int`、`get_dir(...) -> int`、`get_occupant(...) -> int`（无则 0）
- `get_meta(floor: int, cell: Vector2i) -> Dictionary`（如机器类型、货源金额）
- `can_place(floor: int, cell: Vector2i, kind: int, dir: int, meta: Dictionary = {}) -> Dictionary`：返回 `{ok: bool, reason: String}`；校验越界、占用、类型规则（货架 1×2 占两格、机器/货架需要朝向、垂直带需相邻上层/下层存在、动线格不可与物流格混放等）。
- `place(floor, cell, kind, dir, meta) -> bool`、`remove(floor, cell) -> bool`、`rotate(floor, cell) -> bool`
- `add_floor() -> bool`（费用取 `balance.floor_unlock_costs`）、`expand_floor(floor: int) -> bool`（向四周 +2，费用 `expand_cost_base` 递推）

**命令**：`CMD_PLACE_TILE{floor, cell, kind, dir, meta}`、`CMD_REMOVE_TILE{floor, cell}`、`CMD_ROTATE_TILE{floor, cell}`、`CMD_ADD_FLOOR{}`、`CMD_EXPAND_FLOOR{floor}`。成功返回 true；失败时通过 `world.events.emit(EVT_COMMAND_REJECTED, {...})` 带原因并返回 true（表示已处理但拒绝）或 false 交给通用拒绝——**统一选择：返回 true 并发 CommandRejected**。

**事件**：`EVT_TILE_PLACED{floor, cell, kind, dir, meta}`、`EVT_TILE_REMOVED{floor, cell, kind}`、`EVT_FLOOR_ADDED{floor}`、`EVT_FLOOR_EXPANDED{floor, w, h}`。
**扣款约定**：布局费用（设备 `machines.json.cost`、动线格 `route_tiles.json.cost`、加层/扩面积费用）由 S1 在校验通过后调用 `world.get_system("S9_economy").spend(cost)`；返回 false（钱不够）则拒绝放置并发 `EVT_COMMAND_REJECTED{type, reason: "no_cash"}`。拆除是否返还：v1 不返还。

**测试要点**（`src/tests/test_grid.gd`）：
- 初始 1 层 12×8；越界与占用拒绝
- 放/拆/旋转与占位（货架 1×2）
- 垂直带需上下层存在（1 层时不能放）
- 加层、扩面积费用与状态
- `to_dict/from_dict` 往返一致
