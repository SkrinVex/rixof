extends Control

# Bold cinematic automotive / node-beam physics startup splash for RIXOF (by SkrinVex)
# Custom-drawn large geometric motorsport vector wordmark + chassis truss lines + animated sweep.
# Tap anywhere or press any key/gamepad button to skip immediately.

signal finished()

var _elapsed: float = 0.0
var _done: bool = false
const FADE_IN_S := 0.45
const HOLD_S := 1.25
const FADE_OUT_S := 0.45
const TOTAL_S := FADE_IN_S + HOLD_S + FADE_OUT_S

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	if DisplayServer.get_name() == "headless":
		_finish_now()

func skip_immediately() -> void:
	_finish_now()

func _finish_now() -> void:
	if _done:
		return
	_done = true
	visible = false
	finished.emit()

func _input(event: InputEvent) -> void:
	if _done or not visible:
		return
	if event is InputEventScreenTouch and (event as InputEventScreenTouch).pressed:
		_finish_now()
	elif event is InputEventMouseButton and (event as InputEventMouseButton).pressed:
		_finish_now()
	elif event is InputEventKey and (event as InputEventKey).pressed:
		_finish_now()
	elif event is InputEventJoypadButton and (event as InputEventJoypadButton).pressed:
		_finish_now()

func _process(delta: float) -> void:
	if _done:
		return
	_elapsed += minf(delta, 0.05)
	if _elapsed >= TOTAL_S:
		_finish_now()
		return
	queue_redraw()

# Helper to draw an italicized (slanted) parallelogram rectangle for crisp motorsport typography
func _skew_quad(x: float, y: float, w: float, h: float, slant: float, col: Color) -> void:
	var dx0 := -slant * (y / 140.0)
	var dx1 := -slant * ((y + h) / 140.0)
	var pts := PackedVector2Array([
		Vector2(x + dx0, y),
		Vector2(x + w + dx0, y),
		Vector2(x + w + dx1, y + h),
		Vector2(x + dx1, y + h),
	])
	draw_colored_polygon(pts, col)

func _skew_poly(raw_pts: Array, ox: float, oy: float, slant: float, col: Color) -> void:
	var pts := PackedVector2Array()
	pts.resize(raw_pts.size())
	for i in range(raw_pts.size()):
		var p: Vector2 = raw_pts[i]
		var sx := ox + p.x - slant * (p.y / 140.0)
		pts[i] = Vector2(sx, oy + p.y)
	draw_colored_polygon(pts, col)

func _draw_rixof_wordmark(center: Vector2, scale_f: float, alpha: float, sweep_t: float) -> void:
	# Total logical dimensions: ~620 x 136 scaled by scale_f
	var lh := 136.0 * scale_f
	var th := 28.0 * scale_f # bold stroke thickness
	var sl := 24.0 * scale_f # motorsport forward italic slant
	var gap := 24.0 * scale_f

	var w_r := 104.0 * scale_f
	var w_i := 32.0 * scale_f
	var w_x := 112.0 * scale_f
	var w_o := 112.0 * scale_f
	var w_f := 96.0 * scale_f
	var total_w := w_r + w_i + w_x + w_o + w_f + gap * 4.0

	var ox := center.x - total_w * 0.5 + sl * 0.5
	var oy := center.y - lh * 0.5 - 16.0 * scale_f

	var col_main := Color(0.96, 0.97, 0.99, alpha)
	var col_shadow := Color(0.02, 0.03, 0.05, 0.65 * alpha)
	var col_accent := Color(0.94, 0.36, 0.10, 0.96 * alpha)

	# Bold kinetic motorsport slash bars flanking behind the wordmark
	var slash_y := oy + lh + 18.0 * scale_f
	_skew_quad(ox - 26.0 * scale_f, slash_y, total_w * 0.68, 9.0 * scale_f, sl, col_accent)
	_skew_quad(ox - 26.0 * scale_f + total_w * 0.71, slash_y, total_w * 0.16, 9.0 * scale_f, sl, Color(0.94, 0.36, 0.10, 0.55 * alpha))
	_skew_quad(ox - 26.0 * scale_f + total_w * 0.90, slash_y, total_w * 0.08, 9.0 * scale_f, sl, Color(0.94, 0.36, 0.10, 0.28 * alpha))

	# Draw shadow pass slightly offset, then crisp white foreground pass
	for pass_idx in range(2):
		var c := col_shadow if pass_idx == 0 else col_main
		var dx := (5.0 * scale_f) if pass_idx == 0 else 0.0
		var dy := (6.0 * scale_f) if pass_idx == 0 else 0.0
		var x := ox + dx
		var y := oy + dy

		# === R ===
		_skew_poly([Vector2(0, 0), Vector2(th, 0), Vector2(th, lh), Vector2(0, lh)], x, y, sl, c)
		_skew_poly([Vector2(0, 0), Vector2(w_r - 12.0 * scale_f, 0), Vector2(w_r, 12.0 * scale_f), Vector2(w_r, lh * 0.52), Vector2(w_r - 12.0 * scale_f, lh * 0.52 + 10.0 * scale_f), Vector2(0, lh * 0.52 + 10.0 * scale_f), Vector2(0, lh * 0.52 - th + 10.0 * scale_f), Vector2(w_r - th, lh * 0.52 - th + 10.0 * scale_f), Vector2(w_r - th, th), Vector2(0, th)], x, y, sl, c)
		# R diagonal leg
		_skew_poly([Vector2(w_r * 0.44, lh * 0.52), Vector2(w_r * 0.44 + th * 1.15, lh * 0.52), Vector2(w_r + 4.0 * scale_f, lh), Vector2(w_r - th * 1.15 + 4.0 * scale_f, lh)], x, y, sl, c)
		x += w_r + gap

		# === I ===
		_skew_poly([Vector2(0, 0), Vector2(w_i, 0), Vector2(w_i, lh), Vector2(0, lh)], x, y, sl, c)
		x += w_i + gap

		# === X (bold racing cross with orange accent notch on pass 1!) ===
		_skew_poly([Vector2(0, 0), Vector2(th * 1.25, 0), Vector2(w_x, lh), Vector2(w_x - th * 1.25, lh)], x, y, sl, c)
		var x_col := col_accent if pass_idx == 1 else c
		_skew_poly([Vector2(w_x - th * 1.25, 0), Vector2(w_x, 0), Vector2(th * 1.25, lh), Vector2(0, lh)], x, y, sl, x_col)
		x += w_x + gap

		# === O (chamfered octagonal racing ring) ===
		var ch := 18.0 * scale_f
		# Top bar
		_skew_poly([Vector2(ch, 0), Vector2(w_o - ch, 0), Vector2(w_o, ch), Vector2(w_o - th, ch + 4.0 * scale_f), Vector2(w_o - ch, th), Vector2(ch, th), Vector2(th, ch + 4.0 * scale_f), Vector2(0, ch)], x, y, sl, c)
		# Bottom bar
		_skew_poly([Vector2(0, lh - ch), Vector2(th, lh - ch - 4.0 * scale_f), Vector2(ch, lh - th), Vector2(w_o - ch, lh - th), Vector2(w_o - th, lh - ch - 4.0 * scale_f), Vector2(w_o, lh - ch), Vector2(w_o - ch, lh), Vector2(ch, lh)], x, y, sl, c)
		# Left & Right uprights
		_skew_poly([Vector2(0, ch), Vector2(th, ch), Vector2(th, lh - ch), Vector2(0, lh - ch)], x, y, sl, c)
		_skew_poly([Vector2(w_o - th, ch), Vector2(w_o, ch), Vector2(w_o, lh - ch), Vector2(w_o - th, lh - ch)], x, y, sl, c)
		x += w_o + gap

		# === F ===
		_skew_poly([Vector2(0, 0), Vector2(th, 0), Vector2(th, lh), Vector2(0, lh)], x, y, sl, c)
		_skew_poly([Vector2(0, 0), Vector2(w_f, 0), Vector2(w_f - 6.0 * scale_f, th), Vector2(0, th)], x, y, sl, c)
		_skew_poly([Vector2(0, lh * 0.44), Vector2(w_f * 0.80, lh * 0.44), Vector2(w_f * 0.80 - 6.0 * scale_f, lh * 0.44 + th), Vector2(0, lh * 0.44 + th)], x, y, sl, c)

	# Subtle animated light sheen sweeping diagonally across logo
	if sweep_t > 0.0 and sweep_t < 1.0:
		var sx := lerpf(ox - 120.0 * scale_f, ox + total_w + 120.0 * scale_f, sweep_t)
		var sheen_a := sin(sweep_t * PI) * 0.22 * alpha
		_skew_quad(sx, oy - 10.0 * scale_f, 44.0 * scale_f, lh + 20.0 * scale_f, sl * 1.4, Color(1.0, 0.96, 0.92, sheen_a))

func _draw() -> void:
	var sz := size
	var c := sz * 0.5

	var bg_alpha := 1.0
	var content_alpha := 1.0
	var zoom_scale := 1.0

	if _elapsed < FADE_IN_S:
		var t := smoothstep(0.0, 1.0, clampf(_elapsed / FADE_IN_S, 0.0, 1.0))
		content_alpha = t
		zoom_scale = lerpf(0.92, 1.0, t)
	elif _elapsed > FADE_IN_S + HOLD_S:
		var t := smoothstep(0.0, 1.0, clampf((_elapsed - FADE_IN_S - HOLD_S) / FADE_OUT_S, 0.0, 1.0))
		var out := 1.0 - t
		bg_alpha = out
		content_alpha = out
		zoom_scale = lerpf(1.0, 1.04, t)

	# Full-bleed dark carbon studio backdrop
	draw_rect(Rect2(Vector2.ZERO, sz), Color(0.045, 0.055, 0.072, bg_alpha), true)

	# Subtle technical node-beam chassis truss wireframe background (authentic automotive physics vibe!)
	var grid_col := Color(0.24, 0.30, 0.40, 0.14 * bg_alpha)
	var node_col := Color(0.92, 0.40, 0.14, 0.24 * bg_alpha)
	var step_x := sz.x / 10.0
	var step_y := sz.y / 6.0
	for gx in range(1, 10):
		var px := float(gx) * step_x
		draw_line(Vector2(px, 0.0), Vector2(px, sz.y), grid_col, 1.0, true)
	for gy in range(1, 6):
		var py := float(gy) * step_y
		draw_line(Vector2(0.0, py), Vector2(sz.x, py), grid_col, 1.0, true)
	# Diagonal structural cross-braces & glowing beam nodes around center chassis silhouette
	var brace_pts := [
		Vector2(step_x * 1.0, step_y * 4.0), Vector2(step_x * 2.0, step_y * 2.0),
		Vector2(step_x * 2.0, step_y * 2.0), Vector2(step_x * 4.0, step_y * 1.0),
		Vector2(step_x * 6.0, step_y * 1.0), Vector2(step_x * 8.0, step_y * 2.0),
		Vector2(step_x * 8.0, step_y * 2.0), Vector2(step_x * 9.0, step_y * 4.0),
		Vector2(step_x * 1.0, step_y * 4.0), Vector2(step_x * 3.0, step_y * 5.0),
		Vector2(step_x * 7.0, step_y * 5.0), Vector2(step_x * 9.0, step_y * 4.0),
		Vector2(step_x * 2.0, step_y * 2.0), Vector2(step_x * 3.0, step_y * 5.0),
		Vector2(step_x * 8.0, step_y * 2.0), Vector2(step_x * 7.0, step_y * 5.0),
	]
	for bi in range(0, brace_pts.size(), 2):
		var a: Vector2 = brace_pts[bi]
		var b: Vector2 = brace_pts[bi + 1]
		draw_line(a, b, Color(0.32, 0.40, 0.52, 0.22 * bg_alpha), 1.5, true)
		draw_circle(a, 3.2, node_col)
		draw_circle(b, 3.2, node_col)

	# Bold responsive wordmark scale
	var base_scale := clampf(minf(sz.x / 1180.0, sz.y / 660.0), 0.55, 1.35) * zoom_scale
	var sweep_t := clampf((_elapsed - 0.35) / 0.85, 0.0, 1.0)
	_draw_rixof_wordmark(c, base_scale, content_alpha, sweep_t)

	# Clean bold developer credit below the kinetic bar
	var font := ThemeDB.fallback_font
	if font != null:
		var dev_txt := "B Y   S K R I N V E X"
		var dev_sz := int(round(22.0 * base_scale))
		var d_size := font.get_string_size(dev_txt, HORIZONTAL_ALIGNMENT_CENTER, -1, dev_sz)
		draw_string(
			font,
			Vector2(c.x - d_size.x * 0.5, c.y + 114.0 * base_scale),
			dev_txt,
			HORIZONTAL_ALIGNMENT_LEFT,
			-1,
			dev_sz,
			Color(0.84, 0.88, 0.94, 0.92 * content_alpha)
		)
