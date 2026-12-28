extends RefCounted

## Stylized minimalist BeamNG-inspired HUD widgets matching RixofUI & DamageDiagram.
## All widgets share RixofUI theme tokens, auto-adapt to 2-wheel motorcycles and 4+ wheel cars,
## gate redraws via lightweight state hashes (0 CPU cost when idle), and integrate seamlessly
## with the unified HudLayoutEditor (drag, resize, show/hide, safe-area clamping).


class WidgetBase extends Control:
	static func draw_card_bg(c: CanvasItem, sz: Vector2, alpha: float = 0.78) -> void:
		var sb := StyleBoxFlat.new()
		sb.bg_color = RixofUI.graphite(alpha)
		sb.border_color = Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.10)
		sb.set_border_width_all(1)
		sb.set_corner_radius_all(12)
		c.draw_style_box(sb, Rect2(Vector2.ZERO, sz))

	static func draw_pill(c: CanvasItem, r: Rect2, fill: Color, border: Color, radius: float = 5.0) -> void:
		var sb := StyleBoxFlat.new()
		sb.bg_color = fill
		sb.border_color = border
		sb.set_border_width_all(1 if border.a > 0.01 else 0)
		sb.set_corner_radius_all(int(round(radius)))
		c.draw_style_box(sb, r)

	static func sort_wheels(wheels: Array) -> Array:
		if wheels.size() == 2:
			var f: Dictionary = wheels[0]
			var r: Dictionary = wheels[1]
			if not bool(f.get("is_front", true)) and bool(r.get("is_front", false)):
				return [r, f]
			return [f, r]
		if wheels.size() == 4:
			var fl := {}; var fr := {}; var rl := {}; var rr := {}
			var fallback: Array = []
			for w in wheels:
				var is_f := bool(w.get("is_front", false))
				var is_r := bool(w.get("is_right", false))
				if is_f and not is_r and fl.is_empty(): fl = w
				elif is_f and is_r and fr.is_empty(): fr = w
				elif not is_f and not is_r and rl.is_empty(): rl = w
				elif not is_f and is_r and rr.is_empty(): rr = w
				else: fallback.append(w)
			var res := [fl, fr, rl, rr]
			var fi := 0
			for k in 4:
				if res[k].is_empty() and fi < fallback.size():
					res[k] = fallback[fi]
					fi += 1
			return res
		return wheels.slice(0, mini(6, wheels.size()))


# ==============================================================================
# 1. BRAKE TEMPERATURE & FADE WIDGET ("brake_temp")
# ==============================================================================
class BrakeTempWidget extends WidgetBase:
	var _wheels: Array = []
	var _hash: int = -1

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func update_wheels(wheels: Array) -> void:
		var h := wheels.size() * 131
		for w in wheels:
			h = h * 31 + int(round(float(w.get("brake_temp_c", 22.0)) * 0.5))
			h = h * 31 + int(round(float(w.get("brake_fade", 1.0)) * 20.0))
			h = h * 31 + int(round(float(w.get("brake_steam", 0.0)) * 10.0))
			h = h * 31 + (1 if bool(w.get("detached", false)) else 0)
		_wheels = wheels
		if h != _hash:
			_hash = h
			queue_redraw()

	func _temp_color(tc: float) -> Color:
		if tc < 160.0:
			return Color(0.58, 0.66, 0.76, 0.92)
		if tc < 320.0:
			return Color(0.58, 0.66, 0.76).lerp(Color(1.0, 0.76, 0.22), (tc - 160.0) / 160.0)
		if tc < 500.0:
			return Color(1.0, 0.76, 0.22).lerp(Color(1.0, 0.42, 0.10), (tc - 320.0) / 180.0)
		return Color(1.0, 0.42, 0.10).lerp(Color(1.0, 0.18, 0.16), clampf((tc - 500.0) / 220.0, 0.0, 1.0))

	func _draw() -> void:
		var font := ThemeDB.fallback_font
		var mono := RixofUI.mono_font() if RixofUI.mono_font() != null else font
		draw_card_bg(self, size, 0.78)

		# Header row
		var title := Loc.t("BRAKES", "ТОРМОЗА")
		draw_string(font, Vector2(9, 16), title, HORIZONTAL_ALIGNMENT_LEFT, size.x - 18, 9, RixofUI.COL_TEXT_MUTED)

		var min_fade := 1.0
		var max_steam := 0.0
		var max_t := 22.0
		for w in _wheels:
			if not bool(w.get("detached", false)):
				min_fade = minf(min_fade, float(w.get("brake_fade", 1.0)))
				max_steam = maxf(max_steam, float(w.get("brake_steam", 0.0)))
				max_t = maxf(max_t, float(w.get("brake_temp_c", 22.0)))

		var badge_txt := ""
		var badge_col := Color(0.46, 0.88, 0.56)
		if max_steam >= 0.15:
			badge_txt = Loc.t("STEAM", "ПАР")
			badge_col = Color(0.56, 0.88, 1.0)
		elif min_fade < 0.96:
			badge_txt = "-%d%%" % roundi((1.0 - min_fade) * 100.0)
			badge_col = Color(0.98, 0.30, 0.24)
		elif max_t >= 260.0:
			badge_txt = Loc.t("HOT", "ГОР.")
			badge_col = Color(1.0, 0.56, 0.16)
		if not badge_txt.is_empty():
			var pr := Rect2(size.x - 42, 5, 35, 14)
			draw_pill(self, pr, Color(badge_col.r * 0.22, badge_col.g * 0.22, badge_col.b * 0.22, 0.88), Color(badge_col.r, badge_col.g, badge_col.b, 0.65), 4.0)
			draw_string(font, Vector2(pr.position.x, pr.position.y + 10.5), badge_txt, HORIZONTAL_ALIGNMENT_CENTER, pr.size.x, 8, badge_col)

		var ordered := sort_wheels(_wheels)
		if ordered.is_empty():
			# Preview placeholder in HUD designer when no vehicle loaded yet
			ordered = [
				{"brake_temp_c": 42.0, "is_front": true, "is_right": false},
				{"brake_temp_c": 44.0, "is_front": true, "is_right": true},
				{"brake_temp_c": 34.0, "is_front": false, "is_right": false},
				{"brake_temp_c": 35.0, "is_front": false, "is_right": true},
			]

		var cx := size.x * 0.5
		var top_y := 26.0
		var bot_y := size.y - 10.0
		var mid_y := (top_y + bot_y) * 0.5
		var subtle := Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.16)

		if ordered.size() == 2:
			# Motorcycle 2-wheel centered schematic
			draw_line(Vector2(cx, top_y + 16), Vector2(cx, bot_y - 16), subtle, 2.0, true)
			var ys := [top_y + 20.0, bot_y - 20.0]
			var lbls := [Loc.t("F", "П"), Loc.t("R", "З")]
			for i in 2:
				var w: Dictionary = ordered[i]
				var tc := float(w.get("brake_temp_c", 22.0))
				var col := _temp_color(tc)
				var heat := clampf((tc - 180.0) / 480.0, 0.0, 1.0)
				var cpos := Vector2(cx - 18.0, ys[i])
				draw_circle(cpos, 11.5, Color(col.r, col.g, col.b, 0.18 + heat * 0.42))
				draw_arc(cpos, 11.5, 0.0, TAU, 24, col, 2.2, true)
				draw_circle(cpos, 4.2, RixofUI.graphite(0.95))
				draw_string(mono, Vector2(cx + 2.0, ys[i] + 4.0), "%d°" % roundi(tc), HORIZONTAL_ALIGNMENT_LEFT, 48, 11, col)
				draw_string(font, Vector2(10.0, ys[i] + 3.5), lbls[i], HORIZONTAL_ALIGNMENT_LEFT, 16, 9, RixofUI.COL_TEXT_MUTED)
			return

		# 4-wheel (or multi-wheel) chassis schematic
		var f_y := top_y + 24.0
		var r_y := bot_y - 24.0
		draw_line(Vector2(cx - 24, f_y), Vector2(cx + 24, f_y), subtle, 1.5, true)
		draw_line(Vector2(cx - 24, r_y), Vector2(cx + 24, r_y), subtle, 1.5, true)
		draw_line(Vector2(cx, f_y), Vector2(cx, r_y), subtle, 1.5, true)
		# Mini nose indicator chevron
		draw_line(Vector2(cx - 5, top_y + 7), Vector2(cx, top_y + 3), subtle, 1.3, true)
		draw_line(Vector2(cx + 5, top_y + 7), Vector2(cx, top_y + 3), subtle, 1.3, true)

		var pos4 := [
			Vector2(cx - 29.0, f_y),
			Vector2(cx + 29.0, f_y),
			Vector2(cx - 29.0, r_y),
			Vector2(cx + 29.0, r_y),
		]
		for i in mini(4, ordered.size()):
			var w: Dictionary = ordered[i]
			var det := bool(w.get("detached", false))
			var tc := float(w.get("brake_temp_c", 22.0))
			var col := Color(0.45, 0.48, 0.54, 0.35) if det else _temp_color(tc)
			var heat := 0.0 if det else clampf((tc - 180.0) / 480.0, 0.0, 1.0)
			var p: Vector2 = pos4[i]
			var rect := Rect2(p.x - 10.0, p.y - 14.0, 20.0, 28.0)
			draw_pill(self, rect, Color(col.r, col.g, col.b, 0.16 + heat * 0.48), col, 5.0)
			# Inner thermal glow core
			if heat > 0.08:
				var core := Rect2(p.x - 6.0, p.y - 9.0, 12.0, 18.0)
				draw_pill(self, core, Color(col.r, col.g, col.b, heat * 0.55), Color.TRANSPARENT, 3.0)
			var txt := "—" if det else ("%d°" % roundi(tc))
			draw_string(mono, Vector2(p.x - 21.0, p.y + 24.5), txt, HORIZONTAL_ALIGNMENT_CENTER, 42, 10, col)


# ==============================================================================
# 2. TYRE TEMPERATURE, PRESSURE & GRIP WIDGET ("tire_temp")
# ==============================================================================
class TyreTempWidget extends WidgetBase:
	var _wheels: Array = []
	var _hash: int = -1

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func update_wheels(wheels: Array) -> void:
		var h := wheels.size() * 173
		for w in wheels:
			h = h * 31 + int(round(float(w.get("tyre_temp_c", 28.0))))
			h = h * 31 + int(round(float(w.get("pressure", 34.0))))
			h = h * 31 + int(round(float(w.get("tyre_wear", 0.0)) * 20.0))
			h = h * 31 + (1 if bool(w.get("punctured", false)) else 0) + (2 if bool(w.get("shredded", false)) else 0) + (4 if bool(w.get("detached", false)) else 0)
		_wheels = wheels
		if h != _hash:
			_hash = h
			queue_redraw()

	func _tyre_color(tc: float, flat: bool) -> Color:
		if flat:
			return Color(0.96, 0.24, 0.22)
		if tc < 30.0:
			return Color(0.38, 0.74, 1.0).lerp(Color(0.34, 0.86, 0.66), clampf((tc + 15.0) / 45.0, 0.0, 1.0))
		if tc < 95.0:
			return Color(0.34, 0.88, 0.54) # Optimal operating window!
		if tc < 135.0:
			return Color(0.34, 0.88, 0.54).lerp(Color(1.0, 0.60, 0.14), (tc - 95.0) / 40.0)
		return Color(1.0, 0.60, 0.14).lerp(Color(0.98, 0.22, 0.20), clampf((tc - 135.0) / 35.0, 0.0, 1.0))

	func _draw() -> void:
		var font := ThemeDB.fallback_font
		var mono := RixofUI.mono_font() if RixofUI.mono_font() != null else font
		draw_card_bg(self, size, 0.78)

		draw_string(font, Vector2(9, 16), Loc.t("TYRES", "ШИНЫ"), HORIZONTAL_ALIGNMENT_LEFT, size.x - 18, 9, RixofUI.COL_TEXT_MUTED)

		var any_flat := false
		var avg_grip := 0.0
		var cnt := 0
		for w in _wheels:
			if bool(w.get("punctured", false)) or bool(w.get("shredded", false)):
				any_flat = true
			if not bool(w.get("detached", false)):
				avg_grip += float(w.get("tyre_grip", 1.0))
				cnt += 1
		avg_grip = avg_grip / float(cnt) if cnt > 0 else 1.0
		var b_txt := Loc.t("FLAT", "ПРОК.") if any_flat else ("%d%%" % roundi(avg_grip * 100.0))
		var b_col := Color(0.98, 0.28, 0.24) if any_flat else (Color(0.34, 0.88, 0.54) if avg_grip >= 0.99 else (Color(0.44, 0.76, 1.0) if avg_grip >= 0.88 else Color(1.0, 0.56, 0.16)))
		var pr := Rect2(size.x - 42, 5, 35, 14)
		draw_pill(self, pr, Color(b_col.r * 0.22, b_col.g * 0.22, b_col.b * 0.22, 0.88), Color(b_col.r, b_col.g, b_col.b, 0.60), 4.0)
		draw_string(mono, Vector2(pr.position.x, pr.position.y + 10.5), b_txt, HORIZONTAL_ALIGNMENT_CENTER, pr.size.x, 8, b_col)

		var ordered := sort_wheels(_wheels)
		if ordered.is_empty():
			ordered = [
				{"tyre_temp_c": 58.0, "pressure": 35.0, "tyre_wear": 0.0, "is_front": true, "is_right": false},
				{"tyre_temp_c": 60.0, "pressure": 35.0, "tyre_wear": 0.0, "is_front": true, "is_right": true},
				{"tyre_temp_c": 64.0, "pressure": 36.0, "tyre_wear": 0.0, "is_front": false, "is_right": false},
				{"tyre_temp_c": 65.0, "pressure": 36.0, "tyre_wear": 0.0, "is_front": false, "is_right": true},
			]

		var cx := size.x * 0.5
		var top_y := 26.0
		var bot_y := size.y - 10.0
		var subtle := Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.16)

		if ordered.size() == 2:
			draw_line(Vector2(cx, top_y + 16), Vector2(cx, bot_y - 16), subtle, 2.0, true)
			var ys := [top_y + 22.0, bot_y - 22.0]
			for i in 2:
				var w: Dictionary = ordered[i]
				var flat := bool(w.get("punctured", false)) or bool(w.get("shredded", false))
				var tc := float(w.get("tyre_temp_c", 28.0))
				var psi := float(w.get("pressure", 34.0))
				var col := _tyre_color(tc, flat)
				var r := Rect2(cx - 26.0, ys[i] - 13.0, 16.0, 26.0)
				draw_pill(self, r, Color(col.r, col.g, col.b, 0.28), col, 5.0)
				draw_string(mono, Vector2(cx - 4.0, ys[i] - 1.0), "%d°" % roundi(tc), HORIZONTAL_ALIGNMENT_LEFT, 50, 10, col)
				draw_string(mono, Vector2(cx - 4.0, ys[i] + 10.5), ("FLAT" if flat else "%d PSI" % roundi(psi)), HORIZONTAL_ALIGNMENT_LEFT, 54, 8, RixofUI.COL_TEXT_MUTED)
			return

		var f_y := top_y + 24.0
		var r_y := bot_y - 28.0
		draw_line(Vector2(cx - 24, f_y), Vector2(cx + 24, f_y), subtle, 1.5, true)
		draw_line(Vector2(cx - 24, r_y), Vector2(cx + 24, r_y), subtle, 1.5, true)
		draw_line(Vector2(cx, f_y), Vector2(cx, r_y), subtle, 1.5, true)

		var pos4 := [
			Vector2(cx - 31.0, f_y),
			Vector2(cx + 31.0, f_y),
			Vector2(cx - 31.0, r_y),
			Vector2(cx + 31.0, r_y),
		]
		for i in mini(4, ordered.size()):
			var w: Dictionary = ordered[i]
			var det := bool(w.get("detached", false))
			var flat := bool(w.get("punctured", false)) or bool(w.get("shredded", false))
			var tc := float(w.get("tyre_temp_c", 28.0))
			var psi := float(w.get("pressure", 34.0))
			var wear := clampf(float(w.get("tyre_wear", 0.0)), 0.0, 1.0)
			var col := Color(0.45, 0.48, 0.54, 0.35) if det else _tyre_color(tc, flat)
			var p: Vector2 = pos4[i]
			var r := Rect2(p.x - 13.0, p.y - 14.0, 26.0, 28.0)
			draw_pill(self, r, Color(col.r, col.g, col.b, 0.24), col, 5.0)
			if wear > 0.04 and not det and not flat:
				var fill_h := r.size.y * wear
				draw_rect(Rect2(r.position.x + 2, r.position.y + r.size.y - fill_h, r.size.x - 4, fill_h), Color(0.98, 0.22, 0.20, 0.45), true)
			var t_str := "—" if det else ("%d°" % roundi(tc))
			var t_fs := 8 if (not det and roundi(tc) >= 100) else 9
			draw_string(mono, Vector2(p.x - 22.0, p.y + 3.5), t_str, HORIZONTAL_ALIGNMENT_CENTER, 44, t_fs, Color(1, 1, 1, 0.94) if not det else col)
			var p_str := "" if det else ("FLAT" if flat else "%d" % roundi(psi))
			draw_string(mono, Vector2(p.x - 22.0, p.y + 23.0), p_str, HORIZONTAL_ALIGNMENT_CENTER, 44, 8, RixofUI.COL_TEXT_MUTED if not flat else col)


# ==============================================================================
# 3. G-FORCE METER WIDGET ("g_meter")
# ==============================================================================
class GMeterWidget extends WidgetBase:
	var _g_lat: float = 0.0
	var _g_long: float = 0.0
	var _peak_g: float = 0.0
	var _trail: Array[Vector2] = []
	var _hash: int = -1

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_STOP
		mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND

	func _gui_input(event: InputEvent) -> void:
		if (event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT) or (event is InputEventScreenTouch and event.pressed):
			reset_peak()
			accept_event()

	func reset_peak() -> void:
		_peak_g = 0.0
		_trail.clear()
		_hash = -1
		queue_redraw()

	func update_g(g_lat: float, g_long: float, dt: float) -> void:
		var a := clampf(dt * 12.0, 0.12, 1.0)
		_g_lat = lerpf(_g_lat, clampf(g_lat, -3.0, 3.0), a)
		_g_long = lerpf(_g_long, clampf(g_long, -3.0, 3.0), a)
		var mag := sqrt(_g_lat * _g_lat + _g_long * _g_long)
		if mag > _peak_g:
			_peak_g = minf(mag, 9.9)
		var h := int(round(_g_lat * 25.0)) * 997 + int(round(_g_long * 25.0)) * 31 + int(round(_peak_g * 20.0))
		if h != _hash:
			_hash = h
			_trail.append(Vector2(_g_lat, _g_long))
			if _trail.size() > 10:
				_trail.pop_front()
			queue_redraw()

	func _draw() -> void:
		var font := ThemeDB.fallback_font
		var mono := RixofUI.mono_font() if RixofUI.mono_font() != null else font
		draw_card_bg(self, size, 0.78)
		draw_string(font, Vector2(9, 16), Loc.t("G-FORCE", "G-МЕТР"), HORIZONTAL_ALIGNMENT_LEFT, size.x - 18, 9, RixofUI.COL_TEXT_MUTED)
		draw_string(mono, Vector2(size.x - 48, 16), "%.1fG" % _peak_g, HORIZONTAL_ALIGNMENT_RIGHT, 40, 9, RixofUI.COL_ACCENT)

		var radius := minf(size.x, size.y - 34.0) * 0.40
		var center := Vector2(size.x * 0.5, 22.0 + radius + 5.0)
		var ring_col := Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.16)
		var axis_col := Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.12)
		draw_circle(center, radius, Color(0.05, 0.06, 0.08, 0.55))
		draw_arc(center, radius, 0.0, TAU, 36, ring_col, 1.2, true)
		draw_arc(center, radius * 0.667, 0.0, TAU, 28, ring_col, 1.0, true)
		draw_arc(center, radius * 0.333, 0.0, TAU, 20, ring_col, 1.0, true)
		draw_line(center - Vector2(radius, 0), center + Vector2(radius, 0), axis_col, 1.0, true)
		draw_line(center - Vector2(0, radius), center + Vector2(0, radius), axis_col, 1.0, true)

		# Map 1.5G to full circle radius
		var scale_r := radius / 1.5
		for i in range(1, _trail.size()):
			var p0 := center + Vector2(_trail[i - 1].x, -_trail[i - 1].y).limit_length(1.5) * scale_r
			var p1 := center + Vector2(_trail[i].x, -_trail[i].y).limit_length(1.5) * scale_r
			var ta := float(i) / float(_trail.size()) * 0.55
			draw_line(p0, p1, Color(RixofUI.COL_ACCENT.r, RixofUI.COL_ACCENT.g, RixofUI.COL_ACCENT.b, ta), 2.0, true)

		var dot_pos := center + Vector2(_g_lat, -_g_long).limit_length(1.5) * scale_r
		var mag := sqrt(_g_lat * _g_lat + _g_long * _g_long)
		var dot_col := Color(0.98, 0.28, 0.24) if mag >= 1.25 else RixofUI.COL_ACCENT
		draw_circle(dot_pos, 5.2, Color(dot_col.r, dot_col.g, dot_col.b, 0.32))
		draw_circle(dot_pos, 3.4, dot_col)

		draw_string(mono, Vector2(8, size.y - 7), "X %+.1f" % _g_lat, HORIZONTAL_ALIGNMENT_LEFT, 52, 9, RixofUI.COL_TEXT_MUTED)
		draw_string(mono, Vector2(size.x - 58, size.y - 7), "Y %+.1f" % _g_long, HORIZONTAL_ALIGNMENT_RIGHT, 50, 9, RixofUI.COL_TEXT_MUTED)


# ==============================================================================
# 4. PERFORMANCE / DRAG & BRAKE TIMER WIDGET ("perf_timer")
# ==============================================================================
class PerfTimerWidget extends WidgetBase:
	var _armed: bool = true
	var _running: bool = false
	var _elapsed: float = 0.0
	var _t_0_60: float = -1.0
	var _t_0_100: float = -1.0
	var _max_kmh: float = 0.0
	var _braking_run: bool = false
	var _brake_dist_m: float = 0.0
	var _last_100_0_m: float = -1.0
	var _hash: int = -1

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_STOP
		mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND

	func _gui_input(event: InputEvent) -> void:
		if (event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT) or (event is InputEventScreenTouch and event.pressed):
			reset_run()
			accept_event()

	func reset_run() -> void:
		_armed = true
		_running = false
		_elapsed = 0.0
		_t_0_60 = -1.0
		_t_0_100 = -1.0
		_max_kmh = 0.0
		_braking_run = false
		_brake_dist_m = 0.0
		_last_100_0_m = -1.0
		_hash = -1
		queue_redraw()

	func update_perf(speed_kmh: float, brake: float, dt: float) -> void:
		if dt <= 0.0:
			return
		if speed_kmh > _max_kmh:
			_max_kmh = speed_kmh
		if speed_kmh < 1.8:
			_armed = true
			if _running and _elapsed > 0.35:
				_running = false
			if _braking_run:
				_last_100_0_m = _brake_dist_m
				_braking_run = false
		elif _armed and not _running and speed_kmh >= 2.2:
			_running = true
			_armed = false
			_elapsed = 0.0
			_t_0_60 = -1.0
			_t_0_100 = -1.0
		if _running:
			_elapsed += dt
			if _t_0_60 < 0.0 and speed_kmh >= 60.0:
				_t_0_60 = _elapsed
			if _t_0_100 < 0.0 and speed_kmh >= 100.0:
				_t_0_100 = _elapsed
				_running = false
		# Braking distance measurement from >= 98 km/h down to stop under braking!
		if not _braking_run and speed_kmh >= 98.0 and brake > 0.35:
			_braking_run = true
			_brake_dist_m = 0.0
		elif _braking_run:
			if brake < 0.15 and speed_kmh > 10.0:
				_braking_run = false
			else:
				_brake_dist_m += (speed_kmh / 3.6) * dt

		var h := int(round(_t_0_60 * 10.0)) * 997 + int(round(_t_0_100 * 10.0)) * 131 + int(round(_last_100_0_m * 10.0)) * 31 + int(round(_max_kmh)) + (1 if _running else 0) * 7 + (2 if _braking_run else 0) * 11
		if h != _hash:
			_hash = h
			queue_redraw()

	func _draw() -> void:
		var font := ThemeDB.fallback_font
		var mono := RixofUI.mono_font() if RixofUI.mono_font() != null else font
		draw_card_bg(self, size, 0.78)
		draw_string(font, Vector2(9, 16), Loc.t("TIMER", "ЗАМЕР"), HORIZONTAL_ALIGNMENT_LEFT, size.x - 56, 9, RixofUI.COL_TEXT_MUTED)
		var st_txt := Loc.t("RUN", "СТАРТ") if _running else (Loc.t("BRK", "ТОРМ.") if _braking_run else (Loc.t("RDY", "ГОТОВ") if _armed else Loc.t("DONE", "ОК")))
		var st_col := RixofUI.COL_ACCENT if _running else (Color(1.0, 0.45, 0.18) if _braking_run else Color(0.46, 0.88, 0.56))
		var pr := Rect2(size.x - 46, 5, 39, 14)
		draw_pill(self, pr, Color(st_col.r * 0.22, st_col.g * 0.22, st_col.b * 0.22, 0.88), Color(st_col.r, st_col.g, st_col.b, 0.62), 4.0)
		draw_string(font, Vector2(pr.position.x, pr.position.y + 10.5), st_txt, HORIZONTAL_ALIGNMENT_CENTER, pr.size.x, 8, st_col)

		var rows := [
			["0–60", ("%.2fs" % _t_0_60) if _t_0_60 > 0.0 else "—"],
			["0–100", ("%.2fs" % _t_0_100) if _t_0_100 > 0.0 else "—"],
			["100–0", ("%.1fm" % _last_100_0_m) if _last_100_0_m > 0.0 else "—"],
			["MAX", "%d km/h" % roundi(_max_kmh)],
		]
		var y := 34.0
		for row in rows:
			draw_string(font, Vector2(10, y), row[0], HORIZONTAL_ALIGNMENT_LEFT, 54, 10, RixofUI.COL_TEXT_MUTED)
			draw_string(mono, Vector2(size.x - 76, y), row[1], HORIZONTAL_ALIGNMENT_RIGHT, 66, 10, RixofUI.COL_TEXT)
			y += 18.0
