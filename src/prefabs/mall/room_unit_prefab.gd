extends "res://src/prefabs/base/prefab_base.gd"
## 房间单元预制体（res://src/prefabs/mall/room_unit.tscn）。
##
## 一个 8×8 格的地板单元：一整块平地板 + 4 根承重柱（室内柱网交点 (2,2)/(6,2)/(2,6)/(6,6)，
## 即相对房间中心 (±2, ±2)，相邻柱相距 4 格）。
## 墙体不放在单元里：已购买的房间由若干地板单元拼成区域，再用分单元墙体预制体
## （mall_wall_1 / mall_wall_2 / mall_wall_4，与承重柱等高 1.56）沿该区域最外圈承重柱的
## 柱心连线围合（例如 2×2 个单元 → 12×12 的房间外墙圈）。

const ROOM_SIZE := 8
## 柱网间距（格）：相邻两根承重柱的柱心距 = 4 格，也是 mall_wall_4 的长度。
const COLUMN_SPACING := 4
## 4 根承重柱相对单元中心的偏移（世界坐标 x/z，1 格 = 1 世界单位）。
const COLUMN_OFFSETS: Array[Vector2i] = [Vector2i(-2, -2), Vector2i(2, -2), Vector2i(-2, 2), Vector2i(2, 2)]
