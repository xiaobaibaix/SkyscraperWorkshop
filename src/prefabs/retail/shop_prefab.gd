@tool
extends "res://src/prefabs/base/prefab_base.gd"
## 商场店铺预制体（res://src/prefabs/retail/shop.tscn）。
##
## 本地 +X 为店面正门方向（朝向步行街），-X 为后侧进货口（传送带可从任意方向送入，视觉上进货口在后侧）。
## 通过 shop_id 切换店铺类型配色与柜台陈列的商品（面包 / 蛋糕）：bakery / toast_shop 卖面包，
## cake_shop 卖蛋糕，dessert_shop 同时卖面包和蛋糕。编辑器里改 shop_id 即可预览，运行时调用 configure(shop_id)。

const SHOP_STYLES := {
	"bakery": {
		"body": Color(0.60, 0.37, 0.20),
		"accent": Color(0.96, 0.64, 0.28),
		"sells": ["bread"],
	},
	"toast_shop": {
		"body": Color(0.68, 0.53, 0.30),
		"accent": Color(0.98, 0.84, 0.44),
		"sells": ["bread"],
	},
	"cake_shop": {
		"body": Color(0.70, 0.34, 0.48),
		"accent": Color(0.97, 0.64, 0.78),
		"sells": ["cake"],
	},
	"dessert_shop": {
		"body": Color(0.34, 0.45, 0.68),
		"accent": Color(0.62, 0.85, 0.96),
		"sells": ["bread", "cake"],
	},
}
const DEFAULT_STYLE := {
	"body": Color(0.46, 0.48, 0.56),
	"accent": Color(0.84, 0.86, 0.92),
	"sells": ["bread"],
}

@export var shop_id: String = "bakery":
	set(v):
		shop_id = v
		_apply_shop()

func _ready() -> void:
	_apply_shop()

func configure(sid: String) -> void:
	shop_id = sid
	_apply_shop()

func _apply_shop() -> void:
	var style: Dictionary = SHOP_STYLES.get(shop_id, DEFAULT_STYLE)
	var body: Color = style.get("body", Color(0.46, 0.48, 0.56))
	var accent: Color = style.get("accent", Color(0.84, 0.86, 0.92))
	set_node_color("Body", body, 0.0)
	set_node_color("SideWall_N", body.darkened(0.08), 0.0)
	set_node_color("SideWall_S", body.darkened(0.08), 0.0)
	set_node_color("AccentCounter", accent.darkened(0.12), 0.0)
	set_node_color("AccentAwning", accent, 0.06)
	set_node_color("AccentSign", accent.lightened(0.18), 0.12)
	var sells: Array = style.get("sells", [])
	var bread := get_node_or_null("Product_Bread") as Node3D
	if bread != null:
		bread.visible = sells.has("bread")
	var cake := get_node_or_null("Product_Cake") as Node3D
	if cake != null:
		cake.visible = sells.has("cake")
