extends Control
class_name PhotoWatermarkOverlay

# Renders a crisp GPU-antialiased cinematic frame + official RIXOF splash wordmark
# (italic motorsport typography, orange 'X' accent, and triple kinetic orange underline bars)
# alongside the Rixof app icon for Photo Mode captures.

var _icon_tex: Texture2D = null

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_icon_tex = load("res://icon.png")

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

func _draw_splash_wordmark(origin_tl: Vector2, scale_f: float) -> Vector2:
	# Exact geometric motorsport wordmark from BootSplashOverlay.gd (RIXOF + triple orange underlines)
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

	var ox := origin_tl.x + sl * 0.65
	var oy := origin_tl.y

	var col_main := Color(0.97, 0.98, 1.0, 0.98)
	var col_shadow := Color(0.02, 0.03, 0.05, 0.72)
	var col_accent := Color(0.94, 0.36, 0.10, 0.98)

	# Triple kinetic orange underline bars below the wordmark (signature BootSplashOverlay look!)
	var slash_y := oy + lh + 18.0 * scale_f
	var slash_x := ox - 20.0 * scale_f
	_skew_quad(slash_x, slash_y, total_w * 0.68, 11.0 * scale_f, sl, col_accent)
	_skew_quad(slash_x + total_w * 0.71, slash_y, total_w * 0.16, 11.0 * scale_f, sl, Color(0.94, 0.36, 0.10, 0.62))
	_skew_quad(slash_x + total_w * 0.90, slash_y, total_w * 0.09, 11.0 * scale_f, sl, Color(0.94, 0.36, 0.10, 0.34))

	for pass_idx in range(2):
		var c := col_shadow if pass_idx == 0 else col_main
		var dx := (5.0 * scale_f) if pass_idx == 0 else 0.0
		var dy := (6.0 * scale_f) if pass_idx == 0 else 0.0
		var x := ox + dx
		var y := oy + dy

		# R
		_skew_poly([Vector2(0, 0), Vector2(th, 0), Vector2(th, lh), Vector2(0, lh)], x, y, sl, c)
		_skew_poly([Vector2(0, 0), Vector2(w_r - 12.0 * scale_f, 0), Vector2(w_r, 12.0 * scale_f), Vector2(w_r, lh * 0.52), Vector2(w_r - 12.0 * scale_f, lh * 0.52 + 10.0 * scale_f), Vector2(0, lh * 0.52 + 10.0 * scale_f), Vector2(0, lh * 0.52 - th + 10.0 * scale_f), Vector2(w_r - th, lh * 0.52 - th + 10.0 * scale_f), Vector2(w_r - th, th), Vector2(0, th)], x, y, sl, c)
		_skew_poly([Vector2(w_r * 0.44, lh * 0.52), Vector2(w_r * 0.44 + th * 1.15, lh * 0.52), Vector2(w_r + 4.0 * scale_f, lh), Vector2(w_r - th * 1.15 + 4.0 * scale_f, lh)], x, y, sl, c)
		x += w_r + gap

		# I
		_skew_poly([Vector2(0, 0), Vector2(w_i, 0), Vector2(w_i, lh), Vector2(0, lh)], x, y, sl, c)
		x += w_i + gap

		# X (signature orange diagonal stroke!)
		_skew_poly([Vector2(0, 0), Vector2(th * 1.25, 0), Vector2(w_x, lh), Vector2(w_x - th * 1.25, lh)], x, y, sl, c)
		var x_col := col_accent if pass_idx == 1 else c
		_skew_poly([Vector2(w_x - th * 1.25, 0), Vector2(w_x, 0), Vector2(th * 1.25, lh), Vector2(0, lh)], x, y, sl, x_col)
		x += w_x + gap

		# O
		var ch := 18.0 * scale_f
		_skew_poly([Vector2(ch, 0), Vector2(w_o - ch, 0), Vector2(w_o, ch), Vector2(w_o - th, ch + 4.0 * scale_f), Vector2(w_o - ch, th), Vector2(ch, th), Vector2(th, ch + 4.0 * scale_f), Vector2(0, ch)], x, y, sl, c)
		_skew_poly([Vector2(0, lh - ch), Vector2(th, lh - ch - 4.0 * scale_f), Vector2(ch, lh - th), Vector2(w_o - ch, lh - th), Vector2(w_o - th, lh - ch - 4.0 * scale_f), Vector2(w_o, lh - ch), Vector2(w_o - ch, lh), Vector2(ch, lh)], x, y, sl, c)
		_skew_poly([Vector2(0, ch), Vector2(th, ch), Vector2(th, lh - ch), Vector2(0, lh - ch)], x, y, sl, c)
		_skew_poly([Vector2(w_o - th, ch), Vector2(w_o, ch), Vector2(w_o, lh - ch), Vector2(w_o - th, lh - ch)], x, y, sl, c)
		x += w_o + gap

		# F
		_skew_poly([Vector2(0, 0), Vector2(th, 0), Vector2(th, lh), Vector2(0, lh)], x, y, sl, c)
		_skew_poly([Vector2(0, 0), Vector2(w_f, 0), Vector2(w_f - 6.0 * scale_f, th), Vector2(0, th)], x, y, sl, c)
		_skew_poly([Vector2(0, lh * 0.44), Vector2(w_f * 0.80, lh * 0.44), Vector2(w_f * 0.80 - 6.0 * scale_f, lh * 0.44 + th), Vector2(0, lh * 0.44 + th)], x, y, sl, c)

	return Vector2(total_w + sl, lh + 32.0 * scale_f)

func _draw() -> void:
	var sz := size
	if sz.x < 64.0 or sz.y < 64.0:
		return

	# Clean bottom-right corner watermark: Rixof app icon + exact BootSplashOverlay RIXOF wordmark
	# (no outer white border frame — positioned neatly right in the bottom-right corner!)
	var wm_scale := clampf(sz.y / 3000.0, 0.16, 0.36)
	var wm_w := (552.0 + 24.0) * wm_scale
	var wm_h := 168.0 * wm_scale
	var icon_sz := wm_h * 0.94
	var pad_x := 14.0
	var pad_y := 10.0
	var gap_icon := 12.0
	var badge_w := pad_x * 2.0 + icon_sz + gap_icon + wm_w
	var badge_h := pad_y * 2.0 + wm_h

	var edge_margin := maxf(14.0, minf(sz.x, sz.y) * 0.022)
	var bx := sz.x - edge_margin - badge_w
	var by := sz.y - edge_margin - badge_h
	var badge_rect := Rect2(Vector2(bx, by), Vector2(badge_w, badge_h))

	# Clean translucent carbon pill backing so splash logo pops cleanly on both bright snow/concrete and dark shadows
	draw_rect(badge_rect, Color(0.045, 0.055, 0.080, 0.78), true)
	draw_rect(badge_rect, Color(0.96, 0.97, 1.0, 0.18), false, 1.0)
	draw_rect(Rect2(Vector2(bx, by), Vector2(3.5, badge_h)), Color(0.94, 0.36, 0.10, 0.96), true)

	if _icon_tex != null:
		var ir := Rect2(Vector2(bx + pad_x, by + (badge_h - icon_sz) * 0.5), Vector2(icon_sz, icon_sz))
		draw_texture_rect(_icon_tex, ir, false)

	var wm_origin := Vector2(bx + pad_x + icon_sz + gap_icon, by + pad_y + 1.0)
	_draw_splash_wordmark(wm_origin, wm_scale)
