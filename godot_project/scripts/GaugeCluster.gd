extends Control
class_name GaugeCluster

# High-performance analog Tachometer + Speedometer + Engine Vitals HUD.
# Static dial faces (circles, bezels, ticks, 21 numeric labels, units) are baked ONCE
# into a cached SubViewport texture (1 single textured quad draw call!), while live
# needles, mini-bars & 4 dynamic readouts render on top with minimal GPU overhead.

var speed_kmh: float = 0.0
var rpm: float = 800.0
var max_rpm: float = 7000.0
var redline_rpm: float = 5500.0
var max_speed: float = 200.0
var gear_str: String = "1"
## true = minimalist matte digital capsule (Variant C + curved RPM arc from Variant B),
## false = detailed classic dual analog dials. Always forced false inside cabin DashViewport.
var minimal_mode: bool = true:
	set(v):
		if minimal_mode != v:
			minimal_mode = v
			_dirty = true
			queue_redraw()
var _is_cabin_dash: bool = false
var _min_box_style: StyleBoxFlat = null
var _min_gear_style: StyleBoxFlat = null

var _display_speed: float = 0.0
var _display_rpm: float = 800.0
var _display_temp: float = 82.0
var _display_fuel: float = 1.0
var _display_battery: float = 1.0
var _blink_t: float = 0.0
var _last_blink_on: bool = true
var _dirty: bool = true

var parking_brake := false
var signal_mode := 0
var headlight_mode := 0 # 0=OFF, 1=LOW BEAM, 2=HIGH BEAM
var fog_lights_on := false
var beacons_on := false

# Engine vitals (BeamNG-style compact integration inside gauge cluster!)
var has_ice_engine := true
var has_engine := true
var has_battery := true
var has_light_power := true
var engine_temp_c := 82.0
var fuel_level := 1.0
var battery_charge := 1.0
var battery_voltage := 12.6
var battery_dead := false
var oil_pressure_low := false
var engine_seized := false

# Cached static dial face (SubViewport rendered UPDATE_ONCE -> drawn as 1 single quad!)
var _cache_key: String = ""
var _static_vp: SubViewport = null
var _static_drawer: Control = null
var _use_vp_cache: bool = true
var _major_pts := PackedVector2Array()
var _major_cols := PackedColorArray()
var _minor_pts := PackedVector2Array()
var _minor_cols := PackedColorArray()
var _static_labels: Array = []
var _tacho_c := Vector2.ZERO
var _tacho_r := 0.0
var _speedo_c := Vector2.ZERO
var _speedo_r := 0.0
var _cy := 0.0

func _ready() -> void:
	# Do not nest a SubViewport inside DashViewport (cockpit render-to-texture already caches it)
	_is_cabin_dash = (get_viewport() is SubViewport)
	_use_vp_cache = not _is_cabin_dash

func set_values(new_speed_kmh: float, new_rpm: float, new_gear: String) -> void:
	var ns := maxf(0.0, new_speed_kmh)
	var nr := maxf(0.0, new_rpm)
	if absf(ns - speed_kmh) > 0.05 or absf(nr - rpm) > 2.0 or new_gear != gear_str:
		speed_kmh = ns
		rpm = nr
		gear_str = new_gear
		_dirty = true

func set_indicators(brake_on: bool, signals: int, hl_mode: int = 0, fog_on: bool = false, beacon_on: bool = false) -> void:
	if parking_brake != brake_on or signal_mode != signals or headlight_mode != hl_mode or fog_lights_on != fog_on or beacons_on != beacon_on:
		parking_brake = brake_on
		signal_mode = signals
		headlight_mode = hl_mode
		fog_lights_on = fog_on
		beacons_on = beacon_on
		_dirty = true

func set_engine_vitals(
	temp_c: float,
	fuel: float,
	oil_low: bool,
	seized: bool,
	is_ice: bool = true,
	batt_charge: float = 1.0,
	batt_voltage: float = 12.6,
	batt_dead: bool = false,
	has_eng: bool = true,
	has_batt: bool = true,
	light_power: bool = true
) -> void:
	var nt := clampf(temp_c, -40.0, 150.0)
	var nf := clampf(fuel, 0.0, 1.0)
	var nb := 0.0 if batt_dead else clampf(batt_charge, 0.0, 1.0)
	var nv := clampf(batt_voltage, 0.0, 16.0)
	if absf(nt - engine_temp_c) > 0.15 or absf(nf - fuel_level) > 0.002 or absf(nb - battery_charge) > 0.002 or absf(nv - battery_voltage) > 0.05 or battery_dead != batt_dead or oil_pressure_low != oil_low or engine_seized != seized or has_ice_engine != is_ice or has_engine != has_eng or has_battery != has_batt or has_light_power != light_power:
		engine_temp_c = nt
		fuel_level = nf
		battery_charge = nb
		battery_voltage = nv
		battery_dead = batt_dead
		oil_pressure_low = oil_low
		engine_seized = seized
		has_ice_engine = is_ice
		has_engine = has_eng
		has_battery = has_batt
		has_light_power = light_power
		_dirty = true

func _process(delta: float) -> void:
	if not is_visible_in_tree():
		return
	var vp := get_viewport()
	if vp is SubViewport and (vp as SubViewport).render_target_update_mode == SubViewport.UPDATE_DISABLED:
		return

	var a := clampf(delta * 14.0, 0.0, 1.0)
	var old_spd := _display_speed
	var old_rpm := _display_rpm
	var old_tmp := _display_temp
	var old_fl := _display_fuel
	var old_bt := _display_battery

	_display_speed = lerpf(_display_speed, speed_kmh, a)
	_display_rpm = lerpf(_display_rpm, rpm, a)
	_display_temp = lerpf(_display_temp, engine_temp_c, clampf(delta * 6.0, 0.0, 1.0))
	_display_fuel = lerpf(_display_fuel, fuel_level, clampf(delta * 6.0, 0.0, 1.0))
	_display_battery = lerpf(_display_battery, battery_charge, clampf(delta * 6.0, 0.0, 1.0))

	var need_blink := (has_ice_engine and (_display_temp >= 114.0 or _display_fuel < 0.09 or oil_pressure_low)) or (has_battery and (battery_dead or _display_battery < 0.16))
	if need_blink:
		_blink_t += delta
		var blink_now := fmod(_blink_t, 0.70) < 0.42
		if blink_now != _last_blink_on:
			_last_blink_on = blink_now
			_dirty = true
	else:
		_last_blink_on = true

	if _dirty or absf(_display_speed - old_spd) > 0.12 or absf(_display_rpm - old_rpm) > 8.0 or absf(_display_temp - old_tmp) > 0.15 or absf(_display_fuel - old_fl) > 0.003 or absf(_display_battery - old_bt) > 0.003:
		_dirty = false
		queue_redraw()

func _rebuild_static_cache() -> void:
	var h := size.y
	var w := size.x
	var key := "%.1f_%.1f_%d_%d_%d_%.0f_%.0f_%.0f_%s" % [w, h, 1 if has_ice_engine else 0, 1 if has_engine else 0, 1 if has_battery else 0, max_rpm, redline_rpm, max_speed, RixofUI.current_theme_id]
	if key == _cache_key:
		return
	_cache_key = key

	_cy = h * 0.47 if (has_ice_engine or has_battery) else h * 0.52
	_tacho_r = minf(h * 0.41, w * 0.21)
	_tacho_c = Vector2(w * 0.26, _cy)
	_speedo_r = minf(h * 0.43, w * 0.225)
	_speedo_c = Vector2(w * 0.73, _cy)

	_major_pts = PackedVector2Array()
	_major_cols = PackedColorArray()
	_minor_pts = PackedVector2Array()
	_minor_cols = PackedColorArray()
	_static_labels.clear()

	var font := RixofUI.mono_bold_font()
	_cache_dial_ticks(_tacho_c, _tacho_r, max_rpm, 1000.0, 500.0, 1000.0, redline_rpm, "x1000 RPM", font)
	_cache_dial_ticks(_speedo_c, _speedo_r, max_speed, 20.0, 10.0, 1.0, -1.0, "km/h", font)

	if _use_vp_cache and DisplayServer.get_name() != "headless":
		if _static_vp == null:
			_static_vp = SubViewport.new()
			_static_vp.name = "GaugeStaticCacheVP"
			_static_vp.transparent_bg = true
			_static_vp.disable_3d = true
			_static_vp.gui_disable_input = true
			_static_vp.render_target_clear_mode = SubViewport.CLEAR_MODE_ALWAYS
			_static_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
			_static_drawer = Control.new()
			_static_drawer.name = "StaticDialFace"
			_static_drawer.draw.connect(_on_draw_static_face)
			_static_vp.add_child(_static_drawer)
			add_child(_static_vp)
		var vp_sz := Vector2i(maxi(32, int(ceilf(w))), maxi(32, int(ceilf(h))))
		_static_vp.size = vp_sz
		_static_drawer.size = Vector2(vp_sz)
		_static_drawer.queue_redraw()
		_static_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
		call_deferred("queue_redraw")

func _cache_dial_ticks(
	center: Vector2,
	radius: float,
	max_val: float,
	major_step: float,
	minor_step: float,
	label_div: float,
	redline_start: float,
	sub_text: String,
	font: Font
) -> void:
	var start_ang := deg_to_rad(135.0)
	var sweep := deg_to_rad(270.0)
	var v := 0.0
	while v <= max_val + 0.001:
		var frac := v / max_val
		var ang := start_ang + frac * sweep
		var dir := Vector2(cos(ang), sin(ang))
		var is_major := absf(fmod(v + 0.001, major_step)) < 0.01
		var is_red := (redline_start > 0.0 and v >= redline_start - 0.01)
		var tick_col := Color(0.92, 0.24, 0.22, 0.95) if is_red else (Color(0.88, 0.91, 0.95, 0.92) if is_major else Color(0.48, 0.53, 0.60, 0.7))
		var inner_r := radius - (11.0 if is_major else 7.0)
		var p0 := center + dir * inner_r
		var p1 := center + dir * (radius - 2.5)
		if is_major:
			_major_pts.append(p0)
			_major_pts.append(p1)
			_major_cols.append(tick_col)
			if font != null:
				var txt := str(int(round(v / label_div)))
				var tick_fs := 8 if max_val >= 100.0 else 9
				var tsize := font.get_string_size(txt, HORIZONTAL_ALIGNMENT_CENTER, -1, tick_fs)
				var lpos := center + dir * (radius - 19.0) + Vector2(-tsize.x * 0.5, tsize.y * 0.32)
				_static_labels.append({"pos": lpos, "txt": txt, "col": tick_col, "size": tick_fs})
		else:
			_minor_pts.append(p0)
			_minor_pts.append(p1)
			_minor_cols.append(tick_col)
		v += minor_step

	if font != null:
		var ssz := font.get_string_size(sub_text, HORIZONTAL_ALIGNMENT_CENTER, -1, 9)
		_static_labels.append({
			"pos": center + Vector2(-ssz.x * 0.5, radius * 0.65),
			"txt": sub_text,
			"col": Color(0.60, 0.66, 0.74, 0.90),
			"size": 9
		})

func _draw_static_face_on(canvas: CanvasItem) -> void:
	var start_ang := deg_to_rad(135.0)
	var sweep := deg_to_rad(270.0)
	var end_ang := start_ang + sweep

	canvas.draw_circle(_tacho_c, _tacho_r, RixofUI.graphite(0.86))
	canvas.draw_circle(_speedo_c, _speedo_r, RixofUI.graphite(0.86))
	canvas.draw_arc(_tacho_c, _tacho_r - 3.5, start_ang, end_ang, 32, RixofUI.asphalt(0.85), 3.0, true)
	if redline_rpm > 0.0 and redline_rpm < max_rpm:
		var r0 := start_ang + (redline_rpm / max_rpm) * sweep
		canvas.draw_arc(_tacho_c, _tacho_r - 4.5, r0, end_ang, 12, RixofUI.COL_RED, 4.5, true)
	canvas.draw_arc(_speedo_c, _speedo_r - 3.5, start_ang, end_ang, 32, RixofUI.asphalt(0.85), 3.0, true)

	if _minor_pts.size() >= 2:
		canvas.draw_multiline_colors(_minor_pts, _minor_cols, 1.2, true)
	if _major_pts.size() >= 2:
		canvas.draw_multiline_colors(_major_pts, _major_cols, 2.0, true)

	var font := RixofUI.mono_bold_font()
	if font != null:
		for lbl in _static_labels:
			canvas.draw_string(font, lbl["pos"] as Vector2, str(lbl["txt"]), HORIZONTAL_ALIGNMENT_LEFT, -1, int(lbl["size"]), lbl["col"] as Color)

func _on_draw_static_face() -> void:
	if _static_drawer != null:
		_draw_static_face_on(_static_drawer)

func _draw_lamp_icon(center: Vector2, s: float, kind: String, col: Color) -> void:
	var lw := maxf(1.3, s * 0.19)
	if kind == "beacon":
		draw_arc(center + Vector2(0.0, s * 0.20), s * 0.48, PI, TAU, 10, col, lw, false)
		draw_line(center + Vector2(-s * 0.56, s * 0.26), center + Vector2(s * 0.56, s * 0.26), col, lw, false)
		draw_line(center + Vector2(0.0, -s * 0.55), center + Vector2(0.0, -s * 0.85), col, lw, false)
		draw_line(center + Vector2(-s * 0.55, -s * 0.35), center + Vector2(-s * 0.82, -s * 0.55), col, lw, false)
		draw_line(center + Vector2(s * 0.55, -s * 0.35), center + Vector2(s * 0.82, -s * 0.55), col, lw, false)
		return
	if kind == "oil":
		var can_pts := PackedVector2Array([
			center + Vector2(-s * 0.55, s * 0.28),
			center + Vector2(s * 0.32, s * 0.28),
			center + Vector2(s * 0.65, -s * 0.22),
			center + Vector2(s * 0.22, -s * 0.10),
			center + Vector2(-s * 0.45, -s * 0.10),
			center + Vector2(-s * 0.55, s * 0.28),
		])
		draw_polyline(can_pts, col, lw, false)
		draw_line(center + Vector2(-s * 0.50, 0.0), center + Vector2(-s * 0.82, -s * 0.18), col, lw, false)
		draw_circle(center + Vector2(s * 0.78, s * 0.18), maxf(1.4, s * 0.16), col)
		return
	if kind == "temp":
		draw_rect(Rect2(center.x - lw * 0.5, center.y - s * 0.65, lw, s * 1.0), col, true)
		draw_rect(Rect2(center.x - s * 0.24, center.y + s * 0.22, s * 0.48, s * 0.48), col, true)
		draw_rect(Rect2(center.x + s * 0.06, center.y - s * 0.48, s * 0.36, lw * 0.8), col, true)
		draw_rect(Rect2(center.x + s * 0.06, center.y - s * 0.18, s * 0.36, lw * 0.8), col, true)
		return
	if kind == "fuel":
		var bx := center.x - s * 0.42
		var by := center.y - s * 0.58
		var bw := s * 0.68
		var bh := s * 1.12
		draw_rect(Rect2(bx, by, bw, bh), col, true)
		draw_rect(Rect2(bx + lw * 0.7, by + s * 0.44, bw - lw * 1.4, bh - s * 0.54), Color(0.05, 0.06, 0.08, 0.92), true)
		draw_rect(Rect2(center.x + s * 0.28, center.y - s * 0.25, s * 0.30, lw * 0.85), col, true)
		draw_rect(Rect2(center.x + s * 0.50, center.y - s * 0.25, lw * 0.85, s * 0.65), col, true)
		return
	if kind == "batt":
		var bx := center.x - s * 0.66
		var by := center.y - s * 0.34
		var bw := s * 1.32
		var bh := s * 0.86
		var post_w := maxf(1.4, s * 0.24)
		var post_h := maxf(1.2, s * 0.22)
		# Top positive/negative posts
		draw_rect(Rect2(bx + bw * 0.16, by - post_h, post_w, post_h), col, true)
		draw_rect(Rect2(bx + bw * 0.84 - post_w, by - post_h, post_w, post_h), col, true)
		# Battery body outline
		draw_rect(Rect2(bx, by, bw, bh), col, false, maxf(1.1, lw * 0.85))
		# Minus on left, Plus on right
		var sym_y := by + bh * 0.52
		var bar_l := maxf(1.6, s * 0.28)
		var sw := maxf(1.0, lw * 0.72)
		draw_line(Vector2(center.x - s * 0.36 - bar_l * 0.5, sym_y), Vector2(center.x - s * 0.36 + bar_l * 0.5, sym_y), col, sw, false)
		draw_line(Vector2(center.x + s * 0.32 - bar_l * 0.5, sym_y), Vector2(center.x + s * 0.32 + bar_l * 0.5, sym_y), col, sw, false)
		draw_line(Vector2(center.x + s * 0.32, sym_y - bar_l * 0.5), Vector2(center.x + s * 0.32, sym_y + bar_l * 0.5), col, sw, false)
		return
	if kind == "seize":
		var pts := PackedVector2Array([
			center + Vector2(0.0, -s * 0.72),
			center + Vector2(s * 0.74, s * 0.56),
			center + Vector2(-s * 0.74, s * 0.56),
			center + Vector2(0.0, -s * 0.72),
		])
		draw_polyline(pts, col, lw, false)
		draw_line(center + Vector2(0.0, -s * 0.26), center + Vector2(0.0, s * 0.14), col, lw, false)
		draw_circle(center + Vector2(0.0, s * 0.36), maxf(1.2, s * 0.12), col)
		return

	var dome_c := center + Vector2(s * 0.16, 0.0)
	var r := s * 0.52
	draw_arc(dome_c, r, -PI * 0.5, PI * 0.5, 10, col, lw, false)
	draw_line(dome_c + Vector2(0.0, -r), dome_c + Vector2(0.0, r), col, lw, false)
	var dy_list := [-r * 0.65, 0.0, r * 0.65]
	var tilt := (s * 0.24) if (kind == "low" or kind == "fog") else 0.0
	for dy in dy_list:
		var p0 := dome_c + Vector2(-s * 0.22, dy)
		var p1 := dome_c + Vector2(-s * 0.86, dy + tilt)
		draw_line(p0, p1, col, lw, false)
	if kind == "fog":
		var fx := dome_c.x - s * 0.52
		var wave := PackedVector2Array([
			Vector2(fx - s * 0.08, center.y - r * 0.95),
			Vector2(fx + s * 0.10, center.y - r * 0.32),
			Vector2(fx - s * 0.10, center.y + r * 0.32),
			Vector2(fx + s * 0.08, center.y + r * 0.95),
		])
		draw_polyline(wave, col, lw, false)

static func _push_needle_quad(
	verts: PackedVector2Array,
	cols: PackedColorArray,
	idxs: PackedInt32Array,
	p0: Vector2,
	p1: Vector2,
	half_w: float,
	col: Color
) -> void:
	var d := (p1 - p0).normalized()
	var n := Vector2(-d.y, d.x) * half_w
	var b := verts.size()
	verts.append(p0 - n)
	verts.append(p1 - n)
	verts.append(p1 + n)
	verts.append(p0 + n)
	cols.append(col); cols.append(col); cols.append(col); cols.append(col)
	idxs.append(b); idxs.append(b + 1); idxs.append(b + 2)
	idxs.append(b); idxs.append(b + 2); idxs.append(b + 3)

static func _push_disc(
	verts: PackedVector2Array,
	cols: PackedColorArray,
	idxs: PackedInt32Array,
	c: Vector2,
	rad: float,
	segs: int,
	col: Color
) -> void:
	var b := verts.size()
	verts.append(c)
	cols.append(col)
	for i in range(segs + 1):
		var a := (float(i) / float(segs)) * TAU
		verts.append(c + Vector2(cos(a), sin(a)) * rad)
		cols.append(col)
	for i in range(segs):
		idxs.append(b)
		idxs.append(b + 1 + i)
		idxs.append(b + 2 + i)

func _draw_minimal() -> void:
	var w := size.x
	var h := size.y
	if _min_box_style == null or _min_box_style.get_meta("tid", "") != RixofUI.current_theme_id:
		_min_box_style = RixofUI.box(RixofUI.graphite(0.92), 20, 0, 0, 0, 0)
		_min_box_style.set_meta("tid", RixofUI.current_theme_id)
		_min_gear_style = RixofUI.box(Color(RixofUI.COL_ACCENT.r, RixofUI.COL_ACCENT.g, RixofUI.COL_ACCENT.b, 0.20), 10, 0, 0, 0, 0)

	# Compact matte capsule centered vertically near bottom of the GaugeCluster box (ZERO glass!)
	var cap_h := minf(h * 0.74, 88.0)
	var cap_w := minf(w, 296.0)
	var cap := Rect2((w - cap_w) * 0.5, h - cap_h, cap_w, cap_h)
	draw_style_box(_min_box_style, cap)

	# 1. Curved RPM arc along the top of the matte capsule (only for vehicles with a motor/engine)
	if has_engine:
		var rpm_frac := clampf(_display_rpm / maxf(1000.0, max_rpm), 0.0, 1.0)
		var red_frac := clampf(redline_rpm / maxf(1000.0, max_rpm), 0.65, 0.96)
		var arc_r := cap_w * 0.88
		var arc_c := Vector2(cap.get_center().x, cap.position.y + arc_r + 8.0)
		var half_span := 0.285
		var a_start := -PI * 0.5 - half_span
		var a_end := -PI * 0.5 + half_span
		var a_red := lerpf(a_start, a_end, red_frac)
		var a_cur := lerpf(a_start, a_end, rpm_frac)
		draw_arc(arc_c, arc_r, a_start, a_end, 28, Color(1.0, 1.0, 1.0, 0.13), 3.6, true)
		draw_arc(arc_c, arc_r, a_red, a_end, 10, Color(RixofUI.COL_RED.r, RixofUI.COL_RED.g, RixofUI.COL_RED.b, 0.42), 3.6, true)
		if rpm_frac > 0.01:
			var bar_col := RixofUI.COL_RED if rpm_frac >= red_frac else RixofUI.COL_ACCENT
			draw_arc(arc_c, arc_r, a_start, a_cur, maxi(6, int(28.0 * rpm_frac)), bar_col, 4.0, true)

	# 2. Left compact Fuel, Coolant Temp & Battery Charge bars (ICE: 3-row stack; EV: single Battery bar)
	var blink_on := _last_blink_on
	if has_ice_engine or has_battery:
		var bx := cap.position.x + 18.0
		var bw := 38.0
		var bh := 4.0
		var batt_frac := 0.0 if battery_dead else clampf(_display_battery, 0.0, 1.0)
		var batt_col := Color(0.96, 0.22, 0.18, 0.98 if (battery_dead or blink_on) else 0.42) if (battery_dead or batt_frac < 0.16) else (
			RixofUI.COL_ACCENT if batt_frac < 0.36 else Color(0.84, 0.90, 0.96, 0.90)
		)
		if has_ice_engine:
			var fy := cap.position.y + cap_h * 0.34
			var ty := cap.position.y + cap_h * 0.56
			var by := cap.position.y + cap_h * 0.78
			var low_fuel := _display_fuel < 0.16
			var fuel_col := Color(0.96, 0.24, 0.18, 0.98 if blink_on else 0.42) if _display_fuel < 0.09 else (
				RixofUI.COL_ACCENT if low_fuel else RixofUI.COL_TEXT
			)
			var temp_frac := clampf((_display_temp - 45.0) / 85.0, 0.0, 1.0)
			var temp_col := Color(0.32, 0.74, 1.0, 0.95) if _display_temp < 68.0 else (
				Color(0.96, 0.22, 0.18, 0.98 if blink_on else 0.42) if _display_temp >= 114.0 else (
					RixofUI.COL_ACCENT if _display_temp >= 108.0 else Color(0.84, 0.90, 0.96, 0.90)
				)
			)
			_draw_lamp_icon(Vector2(bx, fy), 5.6, "fuel", fuel_col)
			draw_rect(Rect2(bx + 12.0, fy - bh * 0.5, bw, bh), Color(1.0, 1.0, 1.0, 0.13), true)
			draw_rect(Rect2(bx + 12.0, fy - bh * 0.5, maxf(2.0, bw * clampf(_display_fuel, 0.0, 1.0)), bh), fuel_col, true)

			_draw_lamp_icon(Vector2(bx, ty), 5.6, "temp", temp_col)
			draw_rect(Rect2(bx + 12.0, ty - bh * 0.5, bw, bh), Color(1.0, 1.0, 1.0, 0.13), true)
			draw_rect(Rect2(bx + 12.0, ty - bh * 0.5, maxf(2.0, bw * temp_frac), bh), temp_col, true)

			if has_battery:
				_draw_lamp_icon(Vector2(bx, by), 5.6, "batt", batt_col)
				draw_rect(Rect2(bx + 12.0, by - bh * 0.5, bw, bh), Color(1.0, 1.0, 1.0, 0.13), true)
				if batt_frac > 0.01:
					draw_rect(Rect2(bx + 12.0, by - bh * 0.5, maxf(2.0, bw * batt_frac), bh), batt_col, true)
		else:
			# Electric vehicle (e.g., Impulse 12E): clean centered traction battery bar
			var by := cap.position.y + cap_h * 0.56
			_draw_lamp_icon(Vector2(bx, by), 6.0, "batt", batt_col)
			draw_rect(Rect2(bx + 12.0, by - bh * 0.5, bw, bh + 1.0), Color(1.0, 1.0, 1.0, 0.13), true)
			if batt_frac > 0.01:
				draw_rect(Rect2(bx + 12.0, by - bh * 0.5, maxf(2.0, bw * batt_frac), bh + 1.0), batt_col, true)

	# 3. Center tabular speed + unit
	var mono := RixofUI.mono_bold_font()
	var ui_f := RixofUI.ui_font()
	var spd_txt := str(int(round(_display_speed)))
	var spd_px := 34
	var spd_w := mono.get_string_size(spd_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, spd_px).x
	var mid_y := cap.position.y + cap_h * 0.64
	var cx := cap.get_center().x + (4.0 if has_engine else -6.0)
	draw_string(mono, Vector2(cx - spd_w + 18.0, mid_y), spd_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, spd_px, RixofUI.COL_TEXT)
	var unit_txt := Loc.t("km/h", "км/ч")
	draw_string(ui_f, Vector2(cx + 22.0, mid_y - 2.0), unit_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, RixofUI.COL_TEXT_MUTED)

	# 4. Right gear pill badge (only when vehicle has an engine/transmission)
	if has_engine:
		var gr := Rect2(cap.end.x - 52.0, cap.position.y + cap_h * 0.5 - 12.0, 38.0, 30.0)
		draw_style_box(_min_gear_style, gr)
		var g_font := RixofUI.ui_bold_font()
		var gw := g_font.get_string_size(gear_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 16).x
		var g_col := RixofUI.COL_RED if gear_str.begins_with("R") else RixofUI.COL_ACCENT
		draw_string(g_font, Vector2(gr.get_center().x - gw * 0.5, gr.get_center().y + 5.5), gear_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 16, g_col)

	# 5. Compact matte pill telltale strip above capsule (only drawn when signals/lamps/handbrake active — never raw floating triangles!)
	var lamps: Array = []
	if headlight_mode >= 1:
		lamps.append(["low", Color(0.24, 0.92, 0.44, 0.98)])
	if headlight_mode >= 2:
		lamps.append(["high", Color(0.22, 0.62, 1.0, 0.98)])
	if fog_lights_on:
		lamps.append(["fog", Color(1.0, 0.72, 0.14, 0.98)])
	if beacons_on:
		lamps.append(["beacon", RixofUI.COL_ACCENT])
	if has_ice_engine and oil_pressure_low:
		lamps.append(["oil", Color(0.98, 0.18, 0.16, 0.98 if blink_on else 0.45)])
	if has_battery and (battery_dead or _display_battery < 0.22):
		lamps.append(["batt", Color(0.98, 0.20, 0.16, 0.98 if (battery_dead or blink_on) else 0.45)])
	if has_ice_engine and (engine_seized or _display_temp >= 116.0):
		lamps.append(["seize", Color(1.0, 0.26, 0.16, 0.98 if (engine_seized or blink_on) else 0.45)])

	var has_l_sig := (signal_mode == 1 or signal_mode == 3)
	var has_r_sig := (signal_mode == 2 or signal_mode == 3)
	var entries: Array = []
	if has_l_sig:
		entries.append(["sig_l", Color(0.28, 0.92, 0.46, 0.98)])
	for lmp in lamps:
		entries.append(lmp)
	if parking_brake:
		entries.append(["pb", RixofUI.COL_RED])
	if has_r_sig:
		entries.append(["sig_r", Color(0.28, 0.92, 0.46, 0.98)])

	if not entries.is_empty():
		var strip_y := maxf(11.0, cap.position.y - 14.0)
		var step_x := 22.0
		var pill_w := clampf(float(entries.size()) * step_x + 16.0, 38.0, cap_w - 20.0)
		var pill_r := Rect2(cap.get_center().x - pill_w * 0.5, strip_y - 11.0, pill_w, 22.0)
		draw_style_box(RixofUI.cached_box(RixofUI.graphite(0.90), 11, 0, 0, 0, 0), pill_r)
		var sx := pill_r.get_center().x - step_x * 0.5 * float(entries.size() - 1)
		for i in range(entries.size()):
			var ex := sx + float(i) * step_x
			var kind := str(entries[i][0])
			var col: Color = entries[i][1] as Color
			if kind == "sig_l":
				draw_colored_polygon(PackedVector2Array([Vector2(ex - 5.0, strip_y), Vector2(ex + 3.0, strip_y - 4.5), Vector2(ex + 3.0, strip_y + 4.5)]), col)
			elif kind == "sig_r":
				draw_colored_polygon(PackedVector2Array([Vector2(ex + 5.0, strip_y), Vector2(ex - 3.0, strip_y - 4.5), Vector2(ex - 3.0, strip_y + 4.5)]), col)
			elif kind == "pb":
				draw_string(mono, Vector2(ex - 9.0, strip_y + 4.2), "(P)", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, col)
			else:
				_draw_lamp_icon(Vector2(ex, strip_y), 5.6, kind, col)


func _draw() -> void:
	if size.x < 16.0 or size.y < 16.0:
		return
	if minimal_mode and not _is_cabin_dash:
		_draw_minimal()
		return
	if _is_cabin_dash and not has_light_power:
		draw_rect(Rect2(Vector2.ZERO, size), Color(0.025, 0.028, 0.036, 1.0), true)
		return
	_rebuild_static_cache()

	var h := size.y
	var w := size.x
	var start_ang := deg_to_rad(135.0)
	var sweep := deg_to_rad(270.0)

	# 1. Static dial face (1 SINGLE textured quad when cached in SubViewport!)
	if _static_vp != null:
		draw_texture_rect(_static_vp.get_texture(), Rect2(Vector2.ZERO, size), false)
	else:
		_draw_static_face_on(self)

	# 2. Both moving needles + hub dots + turn arrows batched into 1 SINGLE GPU triangle draw call!
	var n_verts := PackedVector2Array()
	var n_cols := PackedColorArray()
	var n_idxs := PackedInt32Array()

	var t_ang := start_ang + clampf(_display_rpm / max_rpm, 0.0, 1.02) * sweep
	var t_dir := Vector2(cos(t_ang), sin(t_ang))
	_push_needle_quad(n_verts, n_cols, n_idxs, _tacho_c - t_dir * (_tacho_r * 0.18), _tacho_c + t_dir * (_tacho_r - 12.0), 1.4, RixofUI.COL_ACCENT)
	_push_disc(n_verts, n_cols, n_idxs, _tacho_c, 5.5, 12, RixofUI.COL_ASPHALT)
	_push_disc(n_verts, n_cols, n_idxs, _tacho_c, 2.6, 10, RixofUI.COL_ACCENT)

	var s_ang := start_ang + clampf(_display_speed / max_speed, 0.0, 1.02) * sweep
	var s_dir := Vector2(cos(s_ang), sin(s_ang))
	_push_needle_quad(n_verts, n_cols, n_idxs, _speedo_c - s_dir * (_speedo_r * 0.18), _speedo_c + s_dir * (_speedo_r - 12.0), 1.4, RixofUI.COL_ACCENT)
	_push_disc(n_verts, n_cols, n_idxs, _speedo_c, 5.5, 12, RixofUI.COL_ASPHALT)
	_push_disc(n_verts, n_cols, n_idxs, _speedo_c, 2.6, 10, RixofUI.COL_ACCENT)

	var lamp_y_sig := _cy - _tacho_r * 0.45
	for direction in [1, 2]:
		if signal_mode == direction or signal_mode == 3:
			var x := w * (0.26 if direction == 1 else 0.73)
			var k := -1.0 if direction == 1 else 1.0
			var tip := Vector2(x, lamp_y_sig)
			var d := h * 0.052
			var b := n_verts.size()
			n_verts.append(tip + Vector2(k * d, 0))
			n_verts.append(tip + Vector2(-k * d, -d))
			n_verts.append(tip + Vector2(-k * d, d))
			n_cols.append(Color.SPRING_GREEN); n_cols.append(Color.SPRING_GREEN); n_cols.append(Color.SPRING_GREEN)
			n_idxs.append(b); n_idxs.append(b + 1); n_idxs.append(b + 2)

	RenderingServer.canvas_item_add_triangle_array(get_canvas_item(), n_idxs, n_verts, n_cols)

	# 3. Bottom vitals row: Temp | Battery | Fuel (3 balanced matte mini-pills — HUD detailed & cabin DashViewport!)
	var bar_y := minf(h - 12.0, _cy + _tacho_r + 4.0)
	var bar_h := 5.5
	var slot_gap := 6.0
	var row_margin := 6.0
	var pill_w := maxf(68.0, (w - row_margin * 2.0 - slot_gap * 2.0) / 3.0)
	var t_pill := Rect2(row_margin, bar_y - 4.0, pill_w, bar_h + 8.0)
	var b_pill := Rect2(row_margin + pill_w + slot_gap, bar_y - 4.0, pill_w, bar_h + 8.0)
	var f_pill := Rect2(row_margin + (pill_w + slot_gap) * 2.0, bar_y - 4.0, pill_w, bar_h + 8.0)
	var track_off_x := 17.0
	var readout_w := 26.0
	var track_w := maxf(20.0, pill_w - track_off_x - readout_w - 4.0)
	if has_ice_engine:
		var blink_on := _last_blink_on
		var temp_frac := clampf((_display_temp - 45.0) / 85.0, 0.0, 1.0)
		var hot := _display_temp >= 108.0
		var temp_col := Color(0.32, 0.74, 1.0, 0.95) if _display_temp < 68.0 else (
			Color(0.96, 0.22, 0.18, 0.98 if blink_on else 0.42) if _display_temp >= 114.0 else (
				Color(1.0, 0.62, 0.16, 0.96) if hot else Color(0.84, 0.90, 0.96, 0.92)
			)
		)
		var batt_frac := 0.0 if battery_dead else clampf(_display_battery, 0.0, 1.0)
		var batt_col := Color(0.96, 0.22, 0.18, 0.98 if (battery_dead or blink_on) else 0.42) if (battery_dead or batt_frac < 0.16) else (
			Color(1.0, 0.68, 0.16, 0.96) if batt_frac < 0.36 else Color(0.86, 0.91, 0.96, 0.92)
		)
		var low_fuel := _display_fuel < 0.16
		var fuel_col := Color(0.96, 0.24, 0.18, 0.98 if blink_on else 0.42) if _display_fuel < 0.09 else (
			Color(1.0, 0.68, 0.16, 0.96) if low_fuel else Color(0.88, 0.92, 0.96, 0.92)
		)

		var t_track := Rect2(t_pill.position.x + track_off_x, bar_y, track_w, bar_h)
		var b_track := Rect2(b_pill.position.x + track_off_x, bar_y, track_w, bar_h)
		var f_track := Rect2(f_pill.position.x + track_off_x, bar_y, track_w, bar_h)
		draw_rect(t_pill, Color(0.05, 0.06, 0.08, 0.82), true)
		draw_rect(t_track, Color(0.16, 0.19, 0.24, 0.92), true)
		draw_rect(Rect2(t_track.position, Vector2(maxf(1.5, track_w * temp_frac), bar_h)), temp_col, true)
		draw_rect(b_pill, Color(0.05, 0.06, 0.08, 0.82), true)
		draw_rect(b_track, Color(0.16, 0.19, 0.24, 0.92), true)
		if batt_frac > 0.01:
			draw_rect(Rect2(b_track.position, Vector2(maxf(1.5, track_w * batt_frac), bar_h)), batt_col, true)
		draw_rect(f_pill, Color(0.05, 0.06, 0.08, 0.82), true)
		draw_rect(f_track, Color(0.16, 0.19, 0.24, 0.92), true)
		draw_rect(Rect2(f_track.position, Vector2(maxf(1.5, track_w * clampf(_display_fuel, 0.0, 1.0)), bar_h)), fuel_col, true)
		_draw_lamp_icon(Vector2(t_pill.position.x + 8.5, bar_y + bar_h * 0.5), 4.5, "temp", temp_col)
		_draw_lamp_icon(Vector2(b_pill.position.x + 8.5, bar_y + bar_h * 0.5), 4.5, "batt", batt_col)
		_draw_lamp_icon(Vector2(f_pill.position.x + 8.5, bar_y + bar_h * 0.5), 4.5, "fuel", fuel_col)

		# Warning lamps (only when active)
		var warn_lamps: Array = []
		if oil_pressure_low:
			warn_lamps.append(["oil", Color(0.98, 0.18, 0.16, 0.98 if blink_on else 0.45)])
		if has_battery and (battery_dead or _display_battery < 0.22):
			warn_lamps.append(["batt", Color(0.98, 0.20, 0.16, 0.98 if (battery_dead or blink_on) else 0.45)])
		if engine_seized or _display_temp >= 116.0:
			warn_lamps.append(["seize", Color(1.0, 0.26, 0.16, 0.98 if (engine_seized or blink_on) else 0.45)])
		if not warn_lamps.is_empty():
			var wy := _cy + _tacho_r * 0.56
			var ws := clampf(h * 0.060, 6.2, 9.5)
			var wsp := ws * 2.25
			var wsx := w * 0.495 - wsp * 0.5 * float(warn_lamps.size() - 1)
			for wi in range(warn_lamps.size()):
				var we: Array = warn_lamps[wi]
				var wp := Vector2(wsx + float(wi) * wsp, wy)
				draw_circle(wp, ws * 1.18, Color(0.08, 0.04, 0.04, 0.90))
				draw_arc(wp, ws * 1.18, 0.0, TAU, 16, (we[1] as Color) * Color(1, 1, 1, 0.65), 1.2, false)
				_draw_lamp_icon(wp, ws, str(we[0]), we[1] as Color)
	elif has_battery:
		# Electric vehicle: centered Battery pill + low/dead battery warning lamp
		var blink_on := _last_blink_on
		var batt_frac := 0.0 if battery_dead else clampf(_display_battery, 0.0, 1.0)
		var batt_col := Color(0.96, 0.22, 0.18, 0.98 if (battery_dead or blink_on) else 0.42) if (battery_dead or batt_frac < 0.16) else (
			Color(1.0, 0.68, 0.16, 0.96) if batt_frac < 0.36 else Color(0.86, 0.91, 0.96, 0.92)
		)
		var b_track := Rect2(b_pill.position.x + track_off_x, bar_y, track_w, bar_h)
		draw_rect(b_pill, Color(0.05, 0.06, 0.08, 0.82), true)
		draw_rect(b_track, Color(0.16, 0.19, 0.24, 0.92), true)
		if batt_frac > 0.01:
			draw_rect(Rect2(b_track.position, Vector2(maxf(1.5, track_w * batt_frac), bar_h)), batt_col, true)
		_draw_lamp_icon(Vector2(b_pill.position.x + 8.5, bar_y + bar_h * 0.5), 4.5, "batt", batt_col)
		if battery_dead or _display_battery < 0.22:
			var wy := _cy + _tacho_r * 0.56
			var ws := clampf(h * 0.060, 6.2, 9.5)
			var wp := Vector2(w * 0.495, wy)
			var wcol := Color(0.98, 0.20, 0.16, 0.98 if (battery_dead or blink_on) else 0.45)
			draw_circle(wp, ws * 1.18, Color(0.08, 0.04, 0.04, 0.90))
			draw_arc(wp, ws * 1.18, 0.0, TAU, 16, wcol * Color(1, 1, 1, 0.65), 1.2, false)
			_draw_lamp_icon(wp, ws, "batt", wcol)

	# 4. Active lighting telltales (only when lights are turned on)
	var icon_s := clampf(h * 0.054, 5.8, 9.0)
	var active_lamps: Array = []
	if headlight_mode >= 1:
		active_lamps.append(["low", Color(0.24, 0.92, 0.44, 0.98)])
	if headlight_mode >= 2:
		active_lamps.append(["high", Color(0.22, 0.62, 1.0, 0.98)])
	if fog_lights_on:
		active_lamps.append(["fog", Color(1.0, 0.72, 0.14, 0.98)])
	if beacons_on:
		active_lamps.append(["beacon", Color(1.0, 0.56, 0.10, 0.98)])
	if not active_lamps.is_empty():
		var lamp_y := maxf(icon_s * 1.30, _cy - _tacho_r * 0.86)
		var spacing := icon_s * 2.20
		var start_x := w * 0.495 - spacing * 0.5 * float(active_lamps.size() - 1)
		for li in range(active_lamps.size()):
			var entry: Array = active_lamps[li]
			var lp := Vector2(start_x + float(li) * spacing, lamp_y)
			draw_circle(lp, icon_s * 1.12, Color(0.05, 0.06, 0.08, 0.84))
			_draw_lamp_icon(lp, icon_s, str(entry[0]), entry[1] as Color)

	# 5. Dynamic tabular monospace text readouts ONLY (4 short strings!)
	var font := RixofUI.mono_bold_font()
	if font == null:
		return
	var gsz := font.get_string_size(gear_str, HORIZONTAL_ALIGNMENT_CENTER, -1, 15)
	draw_string(font, _tacho_c + Vector2(-gsz.x * 0.5, _tacho_r * 0.44), gear_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 15, RixofUI.COL_ACCENT)

	var spd_txt := str(int(round(_display_speed)))
	var ssz := font.get_string_size(spd_txt, HORIZONTAL_ALIGNMENT_CENTER, -1, 15)
	draw_string(font, _speedo_c + Vector2(-ssz.x * 0.5, _speedo_r * 0.44), spd_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 15, RixofUI.COL_TEXT)

	if parking_brake:
		var lamp_size := maxi(11, roundi(h * 0.12))
		draw_string(font, Vector2(w * 0.38, lamp_y_sig), "(P)", HORIZONTAL_ALIGNMENT_CENTER, w * 0.24, lamp_size, RixofUI.COL_RED)

	if has_ice_engine:
		var txt_col := RixofUI.COL_TEXT_MUTED
		var batt_txt_col := RixofUI.COL_RED if (battery_dead or _display_battery < 0.16) else (RixofUI.COL_ACCENT if _display_battery < 0.36 else txt_col)
		var batt_pct := 0 if battery_dead else int(round(_display_battery * 100.0))
		draw_string(font, Vector2(t_pill.end.x - readout_w - 2.0, bar_y + bar_h + 1.0), "%d°" % int(round(_display_temp)), HORIZONTAL_ALIGNMENT_RIGHT, readout_w, 8, txt_col)
		draw_string(font, Vector2(b_pill.end.x - readout_w - 2.0, bar_y + bar_h + 1.0), "%d%%" % batt_pct, HORIZONTAL_ALIGNMENT_RIGHT, readout_w, 8, batt_txt_col)
		draw_string(font, Vector2(f_pill.end.x - readout_w - 2.0, bar_y + bar_h + 1.0), "%d%%" % int(round(_display_fuel * 100.0)), HORIZONTAL_ALIGNMENT_RIGHT, readout_w, 8, txt_col)
	elif has_battery:
		var txt_col := RixofUI.COL_TEXT_MUTED
		var batt_txt_col := RixofUI.COL_RED if (battery_dead or _display_battery < 0.16) else (RixofUI.COL_ACCENT if _display_battery < 0.36 else txt_col)
		var batt_pct := 0 if battery_dead else int(round(_display_battery * 100.0))
		draw_string(font, Vector2(b_pill.end.x - readout_w - 2.0, bar_y + bar_h + 1.0), "%d%%" % batt_pct, HORIZONTAL_ALIGNMENT_RIGHT, readout_w, 8, batt_txt_col)
