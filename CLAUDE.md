# 《摩天工坊》项目约定（Claude / 子 agent 共用）

## 场景物体一律用预制体场景（Prefab）

- **新增可见物体优先做成 `.tscn` 预制体**（机器、传送带、垂直带、货架、回收机、出入口、扶梯、收银台、悬停预览、场景装饰、UI 组件等），放在 `res://src/prefabs/` 下按分类建好的子目录里——`base/`（公共脚本）、`floor/`（楼板地砖）、`logistics/`（传送带/机器/货架/回收/物品等物流生产件）、`retail/`（出入口/扶梯/收银台/顾客等经营设施）、`mall/`（承重柱/墙体/门/大门/房间单元/屋顶等商场楼体）、`terrain/`（室外地面/道路/人行道/斑马线/行道树），代码里用 `preload("res://.../xxx.tscn").instantiate()` 实例化并复用。
- **不要在运行时用代码 `new()` 一堆 `MeshInstance3D` / `BoxMesh` / `StandardMaterial3D` 去拼物体外观**。颜色、尺寸、节点结构都在 `.tscn` / 资源里配置，方便后续替换真实美术资源或美术直接改场景。
- 只有数量极大、需要池化或合批的动态实体（如传送带上的物品、顾客、进度条实例）可以用对象池/共享网格，但它们的**外观模板仍应来自一个预制体或独立资源**，而不是在脚本里硬编码几何体。
- 现有 `src/view/prototype_view.gd` 中的程序化拼装是早期原型遗留，属于例外；后续重构时应逐步迁移为预制体。
- 新建预制体后跑 `godot --headless --path . -s src/tests/run_tests.gd` 确认全部测试通过。

## 其他约定

- 每完成一个独立功能/模块/修复，立刻 `git commit` 并 `git push`（远程 `git@github.com:xiaobaibaix/SkyscraperWorkshop.git`，分支 `main`）。
- 代码全部位于 `src/`：`core/`（基础设施）、`sim/`（纯模拟内核，无 Node，10Hz tick）、`view/`、`ui/`、`data/`、`tests/`、`scenes/`。
- `sim/` 禁止引用 `view/`、`ui/`、场景、`Input`、`get_tree()`；一切修改通过命令（Command），状态通过查询/事件读取。
