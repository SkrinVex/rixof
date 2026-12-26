extends Control

# Modern matte soft-body physics startup splash for RIXOF (by SkrinVex).
# Features:
#   - Official slanted geometric RIXOF wordmark (#F05C1A orange X slash + triple kinetic bars)
#   - Living animated 2D soft-body node-and-beam truss network floating softly in the background
#   - Smooth diagonal light sweep + minimal bottom amber progress bar + Manrope credit
# Tap anywhere or press any key/gamepad button to skip immediately.

signal finished()

var _elapsed: float = 0.0
var _done: bool = false
var _skipped_programmatically: bool = false
const FADE_IN_S := 0.45
const HOLD_S := 1.40
const FADE_OUT_S := 0.45
const TOTAL_S := FADE_IN_S + HOLD_S + FADE_OUT_S

# Normalized (0..1) node-beam truss constellation framing the wordmark
const TRUSS_NODES: Array = [
	# Left wing truss
	{"p": Vector2(0.06, 0.22), "amp": Vector2(12.0, 9.0), "f": 1.35, "ph": 0.2, "accent": false},
	{"p": Vector2(0.16, 0.14), "amp": Vector2(10.0, 12.0), "f": 1.15, "ph": 1.4, "accent": true},
	{"p": Vector2(0.24, 0.30), "amp": Vector2(14.0, 8.0), "f": 1.50, "ph": 2.5, "accent": false},
	{"p": Vector2(0.11, 0.48), "amp": Vector2(11.0, 14.0), "f": 1.25, "ph": 0.9, "accent": true},
	{"p": Vector2(0.05, 0.72), "amp": Vector2(13.0, 10.0), "f": 1.10, "ph": 3.1, "accent": false},
	{"p": Vector2(0.19, 0.68), "amp": Vector2(10.0, 13.0), "f": 1.40, "ph": 4.2, "accent": false},
	{"p": Vector2(0.28, 0.84), "amp": Vector2(12.0, 9.0), "f": 1.20, "ph": 1.8, "accent": true},
	{"p": Vector2(0.12, 0.88), "amp": Vector2(9.0, 11.0), "f": 1.30, "ph": 5.0, "accent": false},
	# Top & bottom subtle bridges
	{"p": Vector2(0.39, 0.12), "amp": Vector2(10.0, 8.0), "f": 1.05, "ph": 2.1, "accent": false},
	{"p": Vector2(0.61, 0.12), "amp": Vector2(10.0, 8.0), "f": 1.12, "ph": 3.7, "accent": false},
	{"p": Vector2(0.42, 0.89), "amp": Vector2(11.0, 7.0), "f": 1.18, "ph": 0.6, "accent": false},
	{"p": Vector2(0.58, 0.89), "amp": Vector2(11.0, 7.0), "f": 1.28, "ph": 4.5, "accent": false},
	# Right wing truss
	{"p": Vector2(0.84, 0.14), "amp": Vector2(10.0, 12.0), "f": 1.22, "ph": 0.7, "accent": true},
	{"p": Vector2(0.94, 0.24), "amp": Vector2(12.0, 9.0), "f": 1.38, "ph": 2.9, "accent": false},
	{"p": Vector2(0.76, 0.31), "amp": Vector2(13.0, 9.0), "f": 1.45, "ph": 1.1, "accent": false},
	{"p": Vector2(0.89, 0.50), "amp": Vector2(11.0, 13.0), "f": 1.18, "ph": 3.8, "accent": true},
	{"p": Vector2(0.81, 0.69), "amp": Vector2(10.0, 12.0), "f": 1.32, "ph": 5.2, "accent": false},
	{"p": Vector2(0.95, 0.74), "amp": Vector2(13.0, 10.0), "f": 1.14, "ph": 1.6, "accent": false},
	{"p": Vector2(0.72, 0.85), "amp": Vector2(12.0, 9.0), "f": 1.26, "ph": 4.0, "accent": true},
	{"p": Vector2(0.88, 0.89), "amp": Vector2(9.0, 11.0), "f": 1.08, "ph": 2.3, "accent": false},
]

const TRUSS_BEAMS: Array = [
	# Left triangulated structural truss
	[0, 1], [1, 2], [0, 2], [0, 3], [2, 3], [3, 5], [2, 5], [3, 4], [4, 5], [4, 7], [5, 7], [5, 6], [6, 7],
	# Top & bottom cross-members
	[1, 8], [2, 8], [8, 9], [9, 12], [9, 14],
	[6, 10], [10, 11], [11, 18],
	# Right triangulated structural truss
	[12, 13], [12, 14], [13, 14], [13, 15], [14, 15], [14, 16], [15, 16], [15, 17], [16, 17], [16, 18], [16, 19], [17, 19], [18, 19],
]

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	if DisplayServer.get_name() == "headless":
		_skipped_programmatically = true
		_finish_now()

func skip_immediately() -> void:
	_skipped_programmatically = true
	_finish_now()

func was_skipped_programmatically() -> bool:
	return _skipped_programmatically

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

	var ox := center.x - total_w * 0.5 + sl * 0.5
	var oy := center.y - lh * 0.5 - 24.0 * scale_f

	var col_main := Color(0.955, 0.965, 0.985, alpha)
	var col_shadow := Color(0.02, 0.025, 0.035, 0.58 * alpha)
	var col_accent := Color(0.9412, 0.3608, 0.1020, 0.98 * alpha) # #F05C1A official brand orange

	# Triple kinetic bars below wordmark
	var slash_y := oy + lh + 18.0 * scale_f
	_skew_quad(ox - 26.0 * scale_f, slash_y, total_w * 0.68, 9.0 * scale_f, sl, col_accent)
	_skew_quad(ox - 26.0 * scale_f + total_w * 0.71, slash_y, total_w * 0.16, 9.0 * scale_f, sl, Color(0.9412, 0.3608, 0.1020, 0.55 * alpha))
	_skew_quad(ox - 26.0 * scale_f + total_w * 0.90, slash_y, total_w * 0.08, 9.0 * scale_f, sl, Color(0.9412, 0.3608, 0.1020, 0.28 * alpha))

	for pass_idx in range(2):
		var c := col_shadow if pass_idx == 0 else col_main
		var dx := (4.0 * scale_f) if pass_idx == 0 else 0.0
		var dy := (5.0 * scale_f) if pass_idx == 0 else 0.0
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

		# X (orange forward slash)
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

	if sweep_t > 0.0 and sweep_t < 1.0:
		var sx := lerpf(ox - 120.0 * scale_f, ox + total_w + 120.0 * scale_f, sweep_t)
		var sheen_a := sin(sweep_t * PI) * 0.22 * alpha
		_skew_quad(sx, oy - 10.0 * scale_f, 44.0 * scale_f, lh + 20.0 * scale_f, sl * 1.4, Color(1.0, 0.96, 0.92, sheen_a))

func _draw_animated_truss(sz: Vector2, alpha: float) -> void:
	if alpha <= 0.005:
		return
	var sc := minf(sz.x / 1280.0, sz.y / 720.0)
	var t := _elapsed
	var draw_in := smoothstep(0.0, 1.0, clampf(t / 0.65, 0.0, 1.0))

	# Compute softly oscillating soft-body node positions
	var pts := PackedVector2Array()
	pts.resize(TRUSS_NODES.size())
	for i in TRUSS_NODES.size():
		var nd: Dictionary = TRUSS_NODES[i]
		var base_p: Vector2 = nd["p"] * sz
		var amp: Vector2 = nd["amp"] * sc
		var freq: float = float(nd["f"])
		var ph: float = float(nd["ph"])
		var dx := sin(t * freq * 1.7 + ph) * amp.x
		var dy := cos(t * freq * 1.3 + ph * 1.4) * amp.y
		# Gentle outward spring settle on fade-in
		var expand := lerpf(0.95, 1.0, draw_in)
		var settled := sz * 0.5 + (base_p - sz * 0.5) * expand + Vector2(dx, dy)
		pts[i] = settled

	# Structural beams with subtle living pulse along edges
	for bi in TRUSS_BEAMS.size():
		var pair: Array = TRUSS_BEAMS[bi]
		var a := pts[int(pair[0])]
		var b := pts[int(pair[1])]
		var pulse := 0.5 + 0.5 * sin(t * 2.1 + float(bi) * 0.55)
		var is_accent_beam: bool = bool(TRUSS_NODES[int(pair[0])]["accent"]) and bool(TRUSS_NODES[int(pair[1])]["accent"])
		var b_col := Color(0.94, 0.42, 0.14, (0.14 + 0.14 * pulse) * alpha * draw_in) if is_accent_beam else Color(0.55, 0.62, 0.72, (0.12 + 0.08 * pulse) * alpha * draw_in)
		draw_line(a, b, b_col, maxf(1.2, 1.5 * sc), true)

	# Glowing soft-body nodes
	for i in TRUSS_NODES.size():
		var nd: Dictionary = TRUSS_NODES[i]
		var p := pts[i]
		var pulse := 0.5 + 0.5 * sin(t * 2.6 + float(nd["ph"]) * 1.3)
		if bool(nd["accent"]):
			# Soft halo + crisp brand-orange core node
			draw_circle(p, (7.5 + 2.5 * pulse) * sc, Color(0.9412, 0.3608, 0.1020, (0.10 + 0.08 * pulse) * alpha * draw_in))
			draw_circle(p, 3.2 * sc, Color(1.0, 0.54, 0.12, (0.62 + 0.25 * pulse) * alpha * draw_in))
		else:
			draw_circle(p, 2.5 * sc, Color(0.76, 0.82, 0.90, (0.34 + 0.18 * pulse) * alpha * draw_in))

func _draw() -> void:
	var sz := size
	var c := sz * 0.5

	var bg_alpha := 1.0
	var content_alpha := 1.0
	var zoom_scale := 1.0

	if _elapsed < FADE_IN_S:
		var t := smoothstep(0.0, 1.0, clampf(_elapsed / FADE_IN_S, 0.0, 1.0))
		content_alpha = t
		zoom_scale = lerpf(0.94, 1.0, t)
	elif _elapsed > FADE_IN_S + HOLD_S:
		var t := smoothstep(0.0, 1.0, clampf((_elapsed - FADE_IN_S - HOLD_S) / FADE_OUT_S, 0.0, 1.0))
		var out := 1.0 - t
		bg_alpha = out
		content_alpha = out
		zoom_scale = lerpf(1.0, 1.03, t)

	# Clean matte obsidian studio backdrop
	draw_rect(Rect2(Vector2.ZERO, sz), Color(0.0667, 0.0745, 0.0902, bg_alpha), true)

	# Living animated soft-body node-and-beam truss network in background
	_draw_animated_truss(sz, bg_alpha)

	var base_scale := clampf(minf(sz.x / 1180.0, sz.y / 660.0), 0.55, 1.35) * zoom_scale
	var sweep_t := clampf((_elapsed - 0.32) / 0.88, 0.0, 1.0)
	_draw_rixof_wordmark(c, base_scale, content_alpha, sweep_t)

	# Crisp Manrope credit below the wordmark
	var font := RixofUI.ui_bold_font()
	if font != null:
		var dev_txt := "B Y   S K R I N V E X"
		var dev_sz := maxi(12, int(round(16.0 * base_scale)))
		var d_size := font.get_string_size(dev_txt, HORIZONTAL_ALIGNMENT_CENTER, -1, dev_sz)
		draw_string(
			font,
			Vector2(c.x - d_size.x * 0.5, c.y + 104.0 * base_scale),
			dev_txt,
			HORIZONTAL_ALIGNMENT_LEFT,
			-1,
			dev_sz,
			Color(0.62, 0.66, 0.72, 0.88 * content_alpha)
		)

	# Minimal rounded amber progress bar at the bottom
	var bar_w := clampf(sz.x * 0.20, 140.0, 260.0)
	var bar_h := maxf(3.0, 4.0 * base_scale)
	var bar_x := c.x - bar_w * 0.5
	var bar_y := sz.y - maxf(44.0, sz.y * 0.09)
	var prog := clampf(_elapsed / (FADE_IN_S + HOLD_S), 0.0, 1.0)
	prog = 1.0 - pow(1.0 - prog, 2.2)
	draw_style_box(RixofUI.box(Color(1.0, 1.0, 1.0, 0.10 * content_alpha), 4, 0, 0, 0, 0), Rect2(bar_x, bar_y, bar_w, bar_h))
	if prog > 0.01:
		draw_style_box(RixofUI.box(Color(1.0, 0.5843, 0.0, 0.94 * content_alpha), 4, 0, 0, 0, 0), Rect2(bar_x, bar_y, maxf(bar_h, bar_w * prog), bar_h))
