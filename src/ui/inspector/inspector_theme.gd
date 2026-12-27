extends RefCounted
## 属性栏通用配色与 tone 映射（字段控件与面板共用，颜色与底部工具栏保持一致）。

const COL_TEXT := Color(0.94, 0.95, 0.98, 1.0)
const COL_DIM := Color(0.68, 0.72, 0.80, 1.0)
const COL_ACCENT := Color(1.0, 0.78, 0.36, 1.0)
const COL_CYAN := Color(0.62, 0.88, 1.0, 1.0)
const COL_PANEL_BG := Color(0.07, 0.08, 0.11, 0.92)
const COL_PANEL_BORDER := Color(1.0, 0.80, 0.45, 0.30)
const COL_ROW_BG := Color(0.12, 0.14, 0.19, 0.85)

const TONE_OK := Color(0.45, 0.92, 0.55, 1.0)
const TONE_WARN := Color(1.0, 0.78, 0.36, 1.0)
const TONE_BAD := Color(1.0, 0.42, 0.38, 1.0)
const TONE_OFF := Color(0.62, 0.66, 0.74, 1.0)
const TONE_INFO := Color(0.62, 0.88, 1.0, 1.0)

## tone 名称 → 前景色（未知 tone 返回正文色）。
static func tone_color(tone: String) -> Color:
	match tone:
		"ok":
			return TONE_OK
		"warn":
			return TONE_WARN
		"bad":
			return TONE_BAD
		"off":
			return TONE_OFF
		"info":
			return TONE_INFO
	return COL_TEXT

## 生成一个圆角底色样式（状态胶囊 / 按钮等）。
static func pill_style(bg: Color, border: Color, radius: int = 6, pad_h: int = 8, pad_v: int = 2) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(radius)
	sb.content_margin_left = float(pad_h)
	sb.content_margin_right = float(pad_h)
	sb.content_margin_top = float(pad_v)
	sb.content_margin_bottom = float(pad_v)
	return sb
