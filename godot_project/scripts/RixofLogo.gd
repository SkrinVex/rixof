extends Control
class_name RixofLogo

## Official canonical RIXOF geometric slanted wordmark (shared with BootSplashOverlay & rixof-landing).
## Draws pure anti-aliased polygons scaled to fit the control's bounds.

@export var show_bars: bool = true
@export var left_aligned: bool = true

const COL_WHITE := Color(0.96, 0.97, 0.99, 1.0)
const COL_ORANGE := Color(0.94, 0.36, 0.10, 1.0) # Official #F05C1A brand slash


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE


func _skew_quad(x: float, y: float, w: float, h: float, slant: float, col: Color) -> void:
	var dx0 := -slant * (y / 140.0)
	var dx1 := -slant * ((y + h) / 140.0)
	draw_colored_polygon(PackedVector2Array([
		Vector2(x + dx0, y),
		Vector2(x + w + dx0, y),
		Vector2(x + w + dx1, y + h),
		Vector2(x + dx1, y + h),
	]), col)


func _skew_poly(raw_pts: Array, ox: float, oy: float, slant: float, col: Color) -> void:
	var pts := PackedVector2Array()
	pts.resize(raw_pts.size())
	for i in range(raw_pts.size()):
		var p: Vector2 = raw_pts[i]
		pts[i] = Vector2(ox + p.x - slant * (p.y / 140.0), oy + p.y)
	draw_colored_polygon(pts, col)


func _draw() -> void:
	if size.x < 24.0 or size.y < 12.0:
		return
	var logical_w := 580.0
	var logical_h := 166.0 if show_bars else 136.0
	var scale_f := minf(size.x / logical_w, size.y / logical_h)
	var lh := 136.0 * scale_f
	var th := 28.0 * scale_f
	var sl := 24.0 * scale_f
	var gap := 24.0 * scale_f

	var w_r := 104.0 * scale_f
	var w_i := 32.0 * scale_f
	var w_x := 112.0 * scale_f
	var w_o := 112.0 * scale_f
	var w_f := 96.0 * scale_f
	var total_w := w_r + w_i + w_x + w_o + w_f + gap * 4.0

	var oy := (size.y - logical_h * scale_f) * 0.5
	var ox := (sl * 0.95) if left_aligned else ((size.x - total_w) * 0.5 + sl * 0.5)

	if show_bars:
		var slash_y := oy + lh + 16.0 * scale_f
		var bar_x := ox + sl * (slash_y / 140.0) - sl * ((oy + lh) / 140.0) - 2.0 * scale_f
		_skew_quad(bar_x, slash_y, total_w * 0.68, 9.0 * scale_f, sl, COL_ORANGE)
		_skew_quad(bar_x + total_w * 0.71, slash_y, total_w * 0.16, 9.0 * scale_f, sl, Color(COL_ORANGE.r, COL_ORANGE.g, COL_ORANGE.b, 0.55))
		_skew_quad(bar_x + total_w * 0.90, slash_y, total_w * 0.08, 9.0 * scale_f, sl, Color(COL_ORANGE.r, COL_ORANGE.g, COL_ORANGE.b, 0.28))

	var x := ox
	var y := oy
	# R
	_skew_poly([Vector2(0, 0), Vector2(th, 0), Vector2(th, lh), Vector2(0, lh)], x, y, sl, COL_WHITE)
	_skew_poly([Vector2(0, 0), Vector2(w_r - 12.0 * scale_f, 0), Vector2(w_r, 12.0 * scale_f), Vector2(w_r, lh * 0.52), Vector2(w_r - 12.0 * scale_f, lh * 0.52 + 10.0 * scale_f), Vector2(0, lh * 0.52 + 10.0 * scale_f), Vector2(0, lh * 0.52 - th + 10.0 * scale_f), Vector2(w_r - th, lh * 0.52 - th + 10.0 * scale_f), Vector2(w_r - th, th), Vector2(0, th)], x, y, sl, COL_WHITE)
	_skew_poly([Vector2(w_r * 0.44, lh * 0.52), Vector2(w_r * 0.44 + th * 1.15, lh * 0.52), Vector2(w_r + 4.0 * scale_f, lh), Vector2(w_r - th * 1.15 + 4.0 * scale_f, lh)], x, y, sl, COL_WHITE)
	x += w_r + gap
	# I
	_skew_poly([Vector2(0, 0), Vector2(w_i, 0), Vector2(w_i, lh), Vector2(0, lh)], x, y, sl, COL_WHITE)
	x += w_i + gap
	# X
	_skew_poly([Vector2(0, 0), Vector2(th * 1.25, 0), Vector2(w_x, lh), Vector2(w_x - th * 1.25, lh)], x, y, sl, COL_WHITE)
	_skew_poly([Vector2(w_x - th * 1.25, 0), Vector2(w_x, 0), Vector2(th * 1.25, lh), Vector2(0, lh)], x, y, sl, COL_ORANGE)
	x += w_x + gap
	# O
	var ch := 18.0 * scale_f
	_skew_poly([Vector2(ch, 0), Vector2(w_o - ch, 0), Vector2(w_o, ch), Vector2(w_o - th, ch + 4.0 * scale_f), Vector2(w_o - ch, th), Vector2(ch, th), Vector2(th, ch + 4.0 * scale_f), Vector2(0, ch)], x, y, sl, COL_WHITE)
	_skew_poly([Vector2(0, lh - ch), Vector2(th, lh - ch - 4.0 * scale_f), Vector2(ch, lh - th), Vector2(w_o - ch, lh - th), Vector2(w_o - th, lh - ch - 4.0 * scale_f), Vector2(w_o, lh - ch), Vector2(w_o - ch, lh), Vector2(ch, lh)], x, y, sl, COL_WHITE)
	_skew_poly([Vector2(0, ch), Vector2(th, ch), Vector2(th, lh - ch), Vector2(0, lh - ch)], x, y, sl, COL_WHITE)
	_skew_poly([Vector2(w_o - th, ch), Vector2(w_o, ch), Vector2(w_o, lh - ch), Vector2(w_o - th, lh - ch)], x, y, sl, COL_WHITE)
	x += w_o + gap
	# F
	_skew_poly([Vector2(0, 0), Vector2(th, 0), Vector2(th, lh), Vector2(0, lh)], x, y, sl, COL_WHITE)
	_skew_poly([Vector2(0, 0), Vector2(w_f, 0), Vector2(w_f - 6.0 * scale_f, th), Vector2(0, th)], x, y, sl, COL_WHITE)
	_skew_poly([Vector2(0, lh * 0.44), Vector2(w_f * 0.80, lh * 0.44), Vector2(w_f * 0.80 - 6.0 * scale_f, lh * 0.44 + th), Vector2(0, lh * 0.44 + th)], x, y, sl, COL_WHITE)
