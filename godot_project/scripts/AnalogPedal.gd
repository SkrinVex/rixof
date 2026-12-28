extends Control

# Matte Rounded Analog Touch-Slide Pedal (Velora ergonomics + Rixof Amber travel accent).
# Slide thumb vertically from bottom (0%) to top (100%) to modulate throttle or brake proportionally.

var pedal_value: float = 0.0
var _display_value: float = 0.0
var _touch_active: bool = false
var rib_count: int = 5
var _travel_style := StyleBoxFlat.new()

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_travel_style.bg_color = RixofUI.COL_ACCENT
	_travel_style.corner_detail = 12
	_travel_style.anti_aliasing = true

func compute_value_from_global_y(global_y: float) -> float:
	var r := get_global_rect()
	if r.size.y <= 1.0:
		return 1.0
	var norm_y := (global_y - r.position.y) / r.size.y
	var v := 1.0 - clampf((norm_y - 0.12) / 0.80, 0.0, 1.0)
	return clampf(v, 0.0, 1.0)

func set_level(val: float, is_active: bool = false) -> void:
	pedal_value = clampf(val, 0.0, 1.0)
	var active_changed := (is_active != _touch_active)
	_touch_active = is_active
	if absf(_display_value - pedal_value) > 0.004 or active_changed:
		_display_value = pedal_value
		queue_redraw()

func _process(delta: float) -> void:
	if absf(_display_value - pedal_value) > 0.002:
		_display_value = lerpf(_display_value, pedal_value, clampf(delta * 26.0, 0.0, 1.0))
		queue_redraw()

func _draw() -> void:
	var sz := size
	if sz.x < 8.0 or sz.y < 8.0:
		return

	var pad := 4.0
	var inner_w := sz.x - pad * 2.0
	var inner_h := sz.y - pad * 2.0

	# Rounded matte amber travel fill rising smoothly from bottom
	if _display_value > 0.01:
		var fill_h := inner_h * _display_value
		var fill_y := sz.y - pad - fill_h
		var bottom_r := mini(18, int(fill_h * 0.5))
		var top_r := mini(bottom_r, maxi(4, roundi(18.0 - fill_y)))
		_travel_style.bg_color = RixofUI.COL_ACCENT
		_travel_style.set_corner_radius_all(bottom_r)
		_travel_style.corner_radius_top_left = top_r
		_travel_style.corner_radius_top_right = top_r
		draw_style_box(_travel_style, Rect2(pad, fill_y, inner_w, fill_h))

	# Graduated vertical analog scale rail & ticks so analog mode is obvious at a glance
	var rail_x := sz.x - pad - 8.0
	var rail_top := pad + 10.0
	var rail_bot := sz.y - pad - 10.0
	var rail_h := maxf(8.0, rail_bot - rail_top)
	draw_rect(Rect2(rail_x, rail_top, 2.0, rail_h), Color(RixofUI.COL_TEXT_MUTED.r, RixofUI.COL_TEXT_MUTED.g, RixofUI.COL_TEXT_MUTED.b, 0.36), true)
	for frac in [0.0, 0.25, 0.50, 0.75, 1.0]:
		var ty := rail_bot - rail_h * float(frac)
		var is_mid := absf(float(frac) - 0.50) < 0.02
		var tw := 8.0 if is_mid else 5.0
		var lit_t := _display_value >= float(frac) - 0.01 and _display_value > 0.02
		var tc := RixofUI.COL_GRAPHITE if lit_t else Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.48 if is_mid else 0.36)
		draw_rect(Rect2(rail_x - tw + 2.0, ty - 1.0, tw, 2.0), tc, true)

	# Clean horizontal pedal grip ribs
	var rib_w := minf(58.0, inner_w * 0.58)
	var rib_x := (sz.x - rib_w) * 0.5 - 4.0
	var rib_h := 4.5
	var count := maxi(2, rib_count)
	var span_h := inner_h * 0.60
	var start_y := (sz.y - span_h) * 0.5
	for i in range(count):
		var ry := start_y + (float(i) / float(count - 1)) * (span_h - rib_h)
		var norm_from_bottom := 1.0 - (ry / sz.y)
		var lit := _display_value >= norm_from_bottom
		var rib_col := RixofUI.COL_GRAPHITE if lit else Color(RixofUI.COL_TEXT_MUTED.r, RixofUI.COL_TEXT_MUTED.g, RixofUI.COL_TEXT_MUTED.b, 0.72)
		draw_rect(Rect2(rib_x, ry, rib_w, rib_h), rib_col, true)

	# Crisp live thumb-position indicator line
	if _display_value > 0.02:
		var line_y := sz.y - pad - inner_h * _display_value
		draw_rect(Rect2(pad + 6.0, line_y - 1.25, inner_w - 12.0, 2.5), Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.90), true)
