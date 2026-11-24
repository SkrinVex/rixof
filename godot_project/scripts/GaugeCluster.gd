extends Control
class_name GaugeCluster

var speed_kmh: float = 0.0
var rpm: float = 800.0
var max_rpm: float = 7000.0
var redline_rpm: float = 5500.0
var max_speed: float = 200.0
var gear_str: String = "1"

var _display_speed: float = 0.0
var _display_rpm: float = 800.0

func set_values(new_speed_kmh: float, new_rpm: float, new_gear: String) -> void:
	speed_kmh = maxf(0.0, new_speed_kmh)
	rpm = maxf(0.0, new_rpm)
	gear_str = new_gear

func _process(delta: float) -> void:
	var a := clampf(delta * 14.0, 0.0, 1.0)
	_display_speed = lerpf(_display_speed, speed_kmh, a)
	_display_rpm = lerpf(_display_rpm, rpm, a)
	queue_redraw()

func _draw_dial(
	center: Vector2,
	radius: float,
	val: float,
	max_val: float,
	major_step: float,
	minor_step: float,
	label_div: float,
	redline_start: float,
	center_big_text: String,
	center_sub_text: String,
	accent_col: Color
) -> void:
	var start_ang := deg_to_rad(135.0)
	var sweep := deg_to_rad(270.0)
	var end_ang := start_ang + sweep

	# Translucent dark face & crisp bezel
	draw_circle(center, radius, Color(0.06, 0.07, 0.09, 0.86))
	draw_arc(center, radius, 0.0, TAU, 48, Color(0.28, 0.32, 0.38, 0.90), 2.0, true)
	draw_arc(center, radius - 3.5, start_ang, end_ang, 40, Color(0.18, 0.21, 0.26, 0.75), 3.0, true)

	# Redline arc if applicable
	if redline_start > 0.0 and redline_start < max_val:
		var r0 := start_ang + (redline_start / max_val) * sweep
		draw_arc(center, radius - 4.5, r0, end_ang, 16, Color(0.86, 0.20, 0.20, 0.92), 4.5, true)

	var font := ThemeDB.fallback_font
	# Minor ticks
	var v := 0.0
	while v <= max_val + 0.001:
		var frac := v / max_val
		var ang := start_ang + frac * sweep
		var dir := Vector2(cos(ang), sin(ang))
		var is_major := absf(fmod(v + 0.001, major_step)) < 0.01
		var is_red := (redline_start > 0.0 and v >= redline_start - 0.01)
		var tick_col := Color(0.92, 0.24, 0.22, 0.95) if is_red else (Color(0.88, 0.91, 0.95, 0.92) if is_major else Color(0.48, 0.53, 0.60, 0.7))
		var inner_r := radius - (11.0 if is_major else 7.0)
		draw_line(center + dir * inner_r, center + dir * (radius - 2.5), tick_col, 2.0 if is_major else 1.2, true)

		if is_major and font != null:
			var txt := str(int(round(v / label_div)))
			var fsize := 10
			var tsize := font.get_string_size(txt, HORIZONTAL_ALIGNMENT_CENTER, -1, fsize)
			var lpos := center + dir * (radius - 19.5) + Vector2(-tsize.x * 0.5, tsize.y * 0.32)
			draw_string(font, lpos, txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize, tick_col)
		v += minor_step

	# Digital readout / Gear at lower dial section
	if font != null:
		var big_size := 16
		var bsz := font.get_string_size(center_big_text, HORIZONTAL_ALIGNMENT_CENTER, -1, big_size)
		draw_string(font, center + Vector2(-bsz.x * 0.5, radius * 0.50), center_big_text, HORIZONTAL_ALIGNMENT_LEFT, -1, big_size, Color(0.95, 0.97, 1.0, 0.96))

		var sub_size := 9
		var ssz := font.get_string_size(center_sub_text, HORIZONTAL_ALIGNMENT_CENTER, -1, sub_size)
		draw_string(font, center + Vector2(-ssz.x * 0.5, radius * 0.72), center_sub_text, HORIZONTAL_ALIGNMENT_LEFT, -1, sub_size, Color(0.60, 0.66, 0.74, 0.90))

	# Needle
	var clamped_frac := clampf(val / max_val, 0.0, 1.02)
	var n_ang := start_ang + clamped_frac * sweep
	var n_dir := Vector2(cos(n_ang), sin(n_ang))
	var n_tail := center - n_dir * (radius * 0.18)
	var n_tip := center + n_dir * (radius - 12.0)
	draw_line(n_tail, n_tip, accent_col, 2.6, true)
	draw_circle(center, 5.5, Color(0.18, 0.21, 0.26, 1.0))
	draw_circle(center, 2.6, accent_col)

func _draw() -> void:
	var h := size.y
	var w := size.x
	var cy := h * 0.52

	# Left dial: Tachometer (0..7 x1000 RPM) + Gear
	var tacho_r := minf(h * 0.44, w * 0.21)
	var tacho_c := Vector2(w * 0.26, cy)
	_draw_dial(
		tacho_c, tacho_r,
		_display_rpm, max_rpm,
		1000.0, 500.0, 1000.0, redline_rpm,
		gear_str, "x1000 RPM",
		Color(0.95, 0.26, 0.20, 1.0)
	)

	# Right dial: Speedometer (0..200 km/h) + digital km/h
	var speedo_r := minf(h * 0.47, w * 0.23)
	var speedo_c := Vector2(w * 0.73, cy)
	_draw_dial(
		speedo_c, speedo_r,
		_display_speed, max_speed,
		20.0, 10.0, 1.0, -1.0,
		str(int(round(_display_speed))), "km/h",
		Color(0.96, 0.30, 0.20, 1.0)
	)
