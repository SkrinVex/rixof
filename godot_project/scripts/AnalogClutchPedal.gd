extends Control

# Analog Vertical Touch-Slide Clutch Pedal (pure vector, zero letter "C", matte industrial style)
# Slide thumb vertically: top (~18%+) = 100% depressed (disengaged), sliding down smoothly modulates
# through the bite point (35%-65%) down to 0% released (engaged). Lifting thumb smoothly engages clutch.

var clutch_value: float = 0.0
var _display_value: float = 0.0
var _touch_active: bool = false
var analog_enabled: bool = true
var _travel_style := StyleBoxFlat.new()

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_travel_style.bg_color = RixofUI.COL_ACCENT
	_travel_style.corner_detail = 12
	_travel_style.anti_aliasing = true

func compute_value_from_global_y(global_y: float) -> float:
	if not analog_enabled:
		return 1.0
	var r := get_global_rect()
	if r.size.y <= 1.0:
		return 1.0
	# Map bottom edge (1.0) -> 0.0 clutch, top 18% -> 1.0 full clutch for effortless quick-shifts
	var norm_y := (global_y - r.position.y) / r.size.y
	var v := 1.0 - clampf((norm_y - 0.16) / 0.78, 0.0, 1.0)
	return clampf(v, 0.0, 1.0)

func set_analog_enabled(on: bool) -> void:
	if analog_enabled != on:
		analog_enabled = on
		queue_redraw()

func set_clutch_level(val: float, is_active: bool = false) -> void:
	clutch_value = clampf(val, 0.0, 1.0)
	var active_changed := (is_active != _touch_active)
	_touch_active = is_active
	if absf(_display_value - clutch_value) > 0.004 or active_changed:
		_display_value = clutch_value
		queue_redraw()

func _process(delta: float) -> void:
	if absf(_display_value - clutch_value) > 0.002:
		_display_value = lerpf(_display_value, clutch_value, clampf(delta * 26.0, 0.0, 1.0))
		queue_redraw()

func _draw() -> void:
	var sz := size
	if sz.x < 8.0 or sz.y < 8.0:
		return

	var pad := 4.0
	var inner_w := sz.x - pad * 2.0
	var inner_h := sz.y - pad * 2.0

	# Rounded matte amber travel fill rising smoothly from bottom (only in analog mode; digital uses pad highlight)
	if analog_enabled and _display_value > 0.01:
		var fill_h := inner_h * _display_value
		var fill_y := sz.y - pad - fill_h
		var bottom_r := mini(18, int(fill_h * 0.5))
		var top_r := mini(bottom_r, maxi(4, roundi(18.0 - fill_y)))
		_travel_style.bg_color = RixofUI.COL_ACCENT
		_travel_style.set_corner_radius_all(bottom_r)
		_travel_style.corner_radius_top_left = top_r
		_travel_style.corner_radius_top_right = top_r
		draw_style_box(_travel_style, Rect2(pad, fill_y, inner_w, fill_h))

	# Graduated vertical analog scale rail & bite-point ticks so analog mode is unmistakable even at rest
	if analog_enabled:
		var rail_x := sz.x - pad - 8.0
		var rail_top := pad + 10.0
		var rail_bot := sz.y - pad - 10.0
		var rail_h := maxf(8.0, rail_bot - rail_top)
		draw_rect(Rect2(rail_x, rail_top, 2.0, rail_h), Color(RixofUI.COL_TEXT_MUTED.r, RixofUI.COL_TEXT_MUTED.g, RixofUI.COL_TEXT_MUTED.b, 0.36), true)
		for frac in [0.0, 0.25, 0.50, 0.75, 1.0]:
			var ty := rail_bot - rail_h * float(frac)
			var is_bite := absf(float(frac) - 0.50) < 0.02
			var tw := 9.0 if is_bite else 5.5
			var lit_t := _display_value >= float(frac) - 0.01 and _display_value > 0.02
			var tc := RixofUI.COL_GRAPHITE if lit_t else (Color(RixofUI.COL_ACCENT.r, RixofUI.COL_ACCENT.g, RixofUI.COL_ACCENT.b, 0.78) if is_bite else Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.42))
			draw_rect(Rect2(rail_x - tw + 2.0, ty - 1.0, tw, 2.0), tc, true)

	# Clean horizontal pedal grip ribs
	var rib_w := minf(62.0, inner_w * (0.58 if analog_enabled else 0.64))
	var rib_x := (sz.x - rib_w) * 0.5 - (4.0 if analog_enabled else 0.0)
	var rib_h := 4.5
	var rib_count := 4
	var span_h := inner_h * 0.56
	var start_y := (sz.y - span_h) * 0.5
	for i in range(rib_count):
		var ry := start_y + (float(i) / float(rib_count - 1)) * (span_h - rib_h)
		var norm_from_bottom := 1.0 - (ry / sz.y)
		var lit := (_display_value >= norm_from_bottom) if analog_enabled else (_display_value > 0.05)
		var rib_col := RixofUI.COL_GRAPHITE if lit else Color(RixofUI.COL_TEXT_MUTED.r, RixofUI.COL_TEXT_MUTED.g, RixofUI.COL_TEXT_MUTED.b, 0.68)
		draw_rect(Rect2(rib_x, ry, rib_w, rib_h), rib_col, true)

	# Crisp live thumb-position bar when sliding in analog mode
	if analog_enabled and _display_value > 0.02:
		var line_y := sz.y - pad - inner_h * _display_value
		draw_rect(Rect2(pad + 6.0, line_y - 1.25, inner_w - 12.0, 2.5), Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.90), true)
