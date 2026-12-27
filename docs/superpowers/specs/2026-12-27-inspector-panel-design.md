# 建筑选中与通用属性栏设计（2026-12-27）

## 目标

在 `belt_preview` 中左键点击建筑即可选中，并在右侧显示属性栏；属性栏必须能复用于所有建筑类型，
并且后续新增未知属性元素时不需要为每种建筑单独写面板。

## 非目标

- 本批不做属性编辑（输入框/开关/下拉等控件先预留类型名，后续再补）。
- 不改 `sim/` 任何模拟逻辑，属性栏只读现有查询接口。

## 方案

- **A. 每种建筑一个面板脚本**：灵活但每加一种建筑都要写界面，重复大。
- **B. 数据驱动模型 + 通用渲染器（采用）**：建筑类型只产出纯数据模型（字典），
  通用面板按字段类型实例化预制体控件渲染；未知字段类型自动降级为文本。
- **C. 每种建筑一个 `.tscn` 面板**：美术好改，但扩展与复用成本高。

## 数据模型

`src/view/tile_inspector.gd` 的 `build(world, floor, cell)` 返回：

```gdscript
{
  "title": "微型农田",
  "subtitle": "1F · (18,2) · 朝东",
  "sections": [
    {"title": "运行状态", "fields": [
      {"type": "status",   "label": "状态", "value": "运行中", "tone": "ok"},
      {"type": "progress", "label": "进度", "value": 0.65, "text": "2.6s / 4.0s"},
      {"type": "text",     "label": "工人", "value": "1 名"},
    ]},
    {"title": "库存", "fields": [
      {"type": "items", "label": "原料", "items": [{"id": "wheat_seed", "name": "麦种", "count": 2}]},
    ]},
  ],
  "actions": [
    {"id": "rotate", "label": "旋转"},
    {"id": "demolish", "label": "拆除", "tone": "danger"},
  ],
}
```

字段类型（本批只读）：

| type | 说明 | 控件预制体 |
|------|------|-----------|
| `text` | label + 值（`tone` 可选） | `field_text.tscn` |
| `status` | 彩色状态胶囊（tone: ok/warn/bad/off/info） | `field_status.tscn` |
| `progress` | 进度条 + 文本 | `field_progress.tscn` |
| `items` | 物品数量芯片列表 | `field_items.tscn` |
| `chips` | 文本标签列表 | `field_chips.tscn` |
| `note` | 小字说明（可换行） | `field_note.tscn` |

预留可编辑类型：`number` / `toggle` / `select` / `button`（暂不注册，自动降级 `text`）。
未知 `type` 一律按 `text` 渲染，不报错。

## 面板

- `src/ui/inspector_panel.gd` + `src/prefabs/ui/inspector_panel.tscn`（CanvasLayer 21，右上角）。
- 结构：标题 + 副标题 + 关闭 ✕、分区字段列表（ScrollContainer，最高约 460px）、底部动作按钮。
- 字段/分区头/动作按钮都是 `src/prefabs/ui/inspector/*.tscn` 预制体，面板只负责组装。
- 刷新：`update_model(model)`。结构签名（标题 + 分区标题 + 字段 type/label + 动作 id/label）不变时
  只原地调用各字段的 `set_field(field)` 更新数值（进度条不闪烁）；签名变化才重建节点。
- 信号：`action_requested(action_id)`、`closed`。

## 选中交互（belt_preview）

- 无工具时左键点击建筑 → 选中整座建筑（多格取锚点，高亮整个 footprint）；点空地取消；Esc/0 取消。
- 选中工具自动取消选中；切层、切换视角、进入第一人称调试时取消选中。
- 选中的建筑被拆除/不存在时自动关闭面板。
- 高亮：`src/prefabs/logistics/select_highlight.tscn`，每格一个，金色半透明。
- 选中期间约每 0.1s 重建模型刷新数值。
- 动作：`rotate` → `grid.rotate` + 重建该物体视觉 + 刷新；`demolish` → `demolish_at` + 关闭面板。

## 验证

- `src/tests/test_inspector.gd`：模型（机器/农田/店铺/传送带/空）、面板渲染与未知类型降级、
  结构不变原地刷新、动作信号、选中/取消/多格/拆除关闭/旋转。
- 截图 `docs/preview/ui_inspector_*.png` 人工核对。
