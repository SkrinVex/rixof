extends Control

# Analog Vertical Touch-Slide Clutch Pedal (pure vector, zero letter "C", zero colored borders)
# Slide thumb vertically: top (~18%+) = 100% depressed (disengaged), sliding down smoothly modulates
# through the bite point (35%-65%) down to 0% released (engaged). Lifting thumb smoothly engages clutch.

var clutch_value: float = 0.0
var _display_value: float = 0.0
var _touch_active: bool = false

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE

func compute_value_from_global_y(global_y: float) -> float:
	var r := get_global_rect()
	if r.size.y <= 1.0:
		return 1.0
	# Map bottom edge (1.0) -> 0.0 clutch, top 18% -> 1.0 full clutch for effortless quick-shifts
	var norm_y := (global_y - r.position.y) / r.size.y
	var v := 1.0 - clampf((norm_y - 0.16) / 0.78, 0.0, 1.0)
	return clampf(v, 0.0, 1.0)

func set_clutch_level(val: float, is_active: bool = false) -> void:
	clutch_value = clampf(val, 0.0, 1.0)
	_touch_active = is_active
	if absf(_display_value - clutch_value) > 0.004:
		_display_value = clutch_value
		queue_redraw()
	elif is_active != _touch_active:
		queue_redraw()

func _process(delta: float) -> void:
	if absf(_display_value - clutch_value) > 0.002:
		_display_value = lerpf(_display_value, clutch_value, clampf(delta * 26.0, 0.0, 1.0))
		queue_redraw()

func _draw() -> void:
	var sz := size
	if sz.x < 8.0 or sz.y < 8.0:
		return

	var pad := 10.0
	var inner_w := sz.x - pad * 2.0
	var inner_h := sz.y - pad * 2.0

	# Live analog travel fill rising smoothly from bottom (industrial amber accent!)
	if _display_value > 0.01:
		var fill_h := inner_h * _display_value
		var fill_y := sz.y - pad - fill_h
		var fill_a := 0.44 if _display_value < 0.35 else (0.62 if _display_value <= 0.68 else 0.74)
		var fill_col := Color(RixofUI.COL_ACCENT.r, RixofUI.COL_ACCENT.g, RixofUI.COL_ACCENT.b, fill_a)
		draw_rect(Rect2(pad, fill_y, inner_w, fill_h), fill_col, true)

	# Subtle bite-point reference ticks on left/right edges (~50% travel)
	var bite_y := sz.y - pad - inner_h * 0.50
	var bite_col := Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.38)
	draw_rect(Rect2(pad, bite_y - 1.0, 10.0, 2.0), bite_col, true)
	draw_rect(Rect2(sz.x - pad - 10.0, bite_y - 1.0, 10.0, 2.0), bite_col, true)

	# Clean horizontal pedal grip ribs
	var rib_w := minf(68.0, inner_w * 0.66)
	var rib_x := (sz.x - rib_w) * 0.5
	var rib_h := 5.0
	var rib_count := 4
	var span_h := inner_h * 0.56
	var start_y := (sz.y - span_h) * 0.5
	for i in range(rib_count):
		var ry := start_y + (float(i) / float(rib_count - 1)) * (span_h - rib_h)
		var norm_from_bottom := 1.0 - (ry / sz.y)
		var lit := _display_value >= norm_from_bottom
		var rib_col := Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.94) if lit else Color(RixofUI.COL_TEXT_MUTED.r, RixofUI.COL_TEXT_MUTED.g, RixofUI.COL_TEXT_MUTED.b, 0.58)
		draw_rect(Rect2(rib_x, ry, rib_w, rib_h), rib_col, true)

	# Subtle thumb-position indicator line when actively sliding
	if _display_value > 0.02:
		var line_y := sz.y - pad - inner_h * _display_value
		draw_rect(Rect2(pad + 4.0, line_y - 1.25, sz.x - pad * 2.0 - 8.0, 2.5), RixofUI.COL_ACCENT, true)
