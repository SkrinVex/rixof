extends RefCounted

## Native matte HUD widgets following RixofUI's zero-border design language:
## - Matte opaque graphite surfaces (ZERO 1px card/badge/wheel outlines — matching GaugeCluster).
## - Manrope UI labels + NotoSansMono telemetry figures.
## - Auto-adapts to 2-wheel motorcycles and 4+ wheel cars; hash-gated redraws (0 idle cost).


class WidgetBase extends Control:
	static func draw_card_bg(c: CanvasItem, sz: Vector2, alpha: float = 0.90) -> void:
		c.draw_style_box(RixofUI.cached_box(RixofUI.graphite(alpha), 16, 0, 0, 0, 0), Rect2(Vector2.ZERO, sz))

	static func draw_matte_rect(c: CanvasItem, r: Rect2, fill: Color, radius: int = 5) -> void:
		c.draw_style_box(RixofUI.cached_box(fill, radius, 0, 0, 0, 0), r)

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
	var _line_dmg: float = 0.0
	var _line_pressure: float = 1.0
	var _hash: int = -1

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func update_wheels(wheels: Array, line_dmg: float = 0.0, line_pressure: float = 1.0) -> void:
		var h := wheels.size() * 131 + int(round(line_dmg * 20.0)) * 7 + int(round(line_pressure * 50.0)) * 13
		for w in wheels:
			h = h * 31 + int(round(float(w.get("brake_temp_c", 22.0)) * 0.5))
			h = h * 31 + int(round(float(w.get("brake_fade", 1.0)) * 20.0))
			h = h * 31 + int(round(float(w.get("brake_steam", 0.0)) * 10.0))
			h = h * 31 + int(round(float(w.get("disc_warp", 0.0)) * 20.0))
			h = h * 31 + (2 if bool(w.get("disc_cracked", false)) else 0)
			h = h * 31 + int(round(float(w.get("brake_circuit_pressure", 1.0)) * 20.0))
			h = h * 31 + (1 if bool(w.get("detached", false)) else 0)
		_wheels = wheels
		_line_dmg = line_dmg
		_line_pressure = line_pressure
		if h != _hash:
			_hash = h
			queue_redraw()

	func _brake_fill(tc: float) -> Color:
		var cool := RixofUI.card(0.98)
		var warm := Color(0.92, 0.62, 0.14, 1.0)
		var hot := Color(0.96, 0.34, 0.12, 1.0)
		var glow := Color(0.94, 0.20, 0.18, 1.0)
		if tc < 150.0:
			return cool
		if tc < 320.0:
			return cool.lerp(warm, (tc - 150.0) / 170.0)
		if tc < 500.0:
			return warm.lerp(hot, (tc - 320.0) / 180.0)
		return hot.lerp(glow, clampf((tc - 500.0) / 220.0, 0.0, 1.0))

	func _brake_text_col(tc: float) -> Color:
		if tc < 180.0:
			return RixofUI.COL_TEXT_MUTED
		if tc < 360.0:
			return RixofUI.COL_TEXT.lerp(RixofUI.COL_ACCENT, (tc - 180.0) / 180.0)
		if tc < 520.0:
			return RixofUI.COL_ACCENT.lerp(Color(1.0, 0.38, 0.16), (tc - 360.0) / 160.0)
		return Color(1.0, 0.32, 0.24)

	func _draw() -> void:
		var ui_f := RixofUI.ui_font()
		var mono_b := RixofUI.mono_bold_font()
		draw_card_bg(self, size, 0.90)

		# Clean typographic header (no boxed pill badge!)
		draw_string(ui_f, Vector2(11, 18), Loc.t("Brakes", "Тормоза"), HORIZONTAL_ALIGNMENT_LEFT, size.x - 54, 10, RixofUI.COL_TEXT_MUTED)

		var min_fade := 1.0
		var max_steam := 0.0
		var max_warp := 0.0
		var any_crack := false
		for w in _wheels:
			if not bool(w.get("detached", false)):
				min_fade = minf(min_fade, float(w.get("brake_fade", 1.0)))
				max_steam = maxf(max_steam, float(w.get("brake_steam", 0.0)))
				max_warp = maxf(max_warp, float(w.get("disc_warp", 0.0)))
				if bool(w.get("disc_cracked", false)):
					any_crack = true

		if _line_dmg > 0.12:
			var l_txt := Loc.t("Fail 0%", "Отказ 0%") if _line_pressure <= 0.04 else ("%s %d%%" % [Loc.t("Circ", "Конт"), roundi(_line_pressure * 100.0)])
			draw_string(ui_f, Vector2(size.x - 66, 18), l_txt, HORIZONTAL_ALIGNMENT_RIGHT, 55, 9, RixofUI.COL_RED)
		elif any_crack:
			draw_string(ui_f, Vector2(size.x - 62, 18), Loc.t("Crack", "Тресн."), HORIZONTAL_ALIGNMENT_RIGHT, 51, 9, RixofUI.COL_RED)
		elif max_warp >= 0.25:
			draw_string(ui_f, Vector2(size.x - 62, 18), Loc.t("Warp", "Деф."), HORIZONTAL_ALIGNMENT_RIGHT, 51, 9, Color(0.86, 0.56, 1.0))
		elif max_steam >= 0.15:
			draw_string(ui_f, Vector2(size.x - 48, 18), Loc.t("Steam", "Пар"), HORIZONTAL_ALIGNMENT_RIGHT, 37, 10, Color(0.52, 0.84, 1.0))
		elif min_fade < 0.96:
			draw_string(mono_b, Vector2(size.x - 48, 18), "-%d%%" % roundi((1.0 - min_fade) * 100.0), HORIZONTAL_ALIGNMENT_RIGHT, 37, 10, RixofUI.COL_RED)

		var ordered := sort_wheels(_wheels)
		if ordered.is_empty():
			ordered = [
				{"brake_temp_c": 42.0, "is_front": true, "is_right": false},
				{"brake_temp_c": 44.0, "is_front": true, "is_right": true},
				{"brake_temp_c": 34.0, "is_front": false, "is_right": false},
				{"brake_temp_c": 35.0, "is_front": false, "is_right": true},
			]

		var cx := size.x * 0.5
		var top_y := 28.0
		var bot_y := size.y - 10.0
		var track := Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.09)

		if ordered.size() == 2:
			# Motorcycle 2-wheel matte rotor schematic
			var ys := [top_y + 22.0, bot_y - 22.0]
			draw_line(Vector2(cx - 20.0, ys[0]), Vector2(cx - 20.0, ys[1]), track, 2.0, true)
			var lbls := [Loc.t("F", "П"), Loc.t("R", "З")]
			for i in 2:
				var w: Dictionary = ordered[i]
				var tc := float(w.get("brake_temp_c", 22.0))
				var fill := _brake_fill(tc)
				var tcol := _brake_text_col(tc)
				var cpos := Vector2(cx - 20.0, ys[i])
				draw_circle(cpos, 12.5, RixofUI.asphalt(0.95))
				draw_arc(cpos, 9.2, 0.0, TAU, 24, fill, 3.8, true)
				draw_circle(cpos, 4.4, RixofUI.graphite(1.0))
				draw_string(ui_f, Vector2(10.0, ys[i] + 3.5), lbls[i], HORIZONTAL_ALIGNMENT_LEFT, 16, 9, RixofUI.COL_TEXT_MUTED)
				draw_string(mono_b, Vector2(cx + 1.0, ys[i] + 4.5), "%d°" % roundi(tc), HORIZONTAL_ALIGNMENT_LEFT, 48, 12, tcol)
			return

		# 4-wheel solid matte chassis blocks (zero borders!)
		var f_y := top_y + 20.0
		var r_y := bot_y - 26.0
		draw_line(Vector2(cx - 22, f_y), Vector2(cx + 22, f_y), track, 2.0, true)
		draw_line(Vector2(cx - 22, r_y), Vector2(cx + 22, r_y), track, 2.0, true)
		draw_line(Vector2(cx, f_y), Vector2(cx, r_y), track, 2.0, true)

		var pos4 := [
			Vector2(cx - 28.0, f_y),
			Vector2(cx + 28.0, f_y),
			Vector2(cx - 28.0, r_y),
			Vector2(cx + 28.0, r_y),
		]
		for i in mini(4, ordered.size()):
			var w: Dictionary = ordered[i]
			var det := bool(w.get("detached", false))
			var tc := float(w.get("brake_temp_c", 22.0))
			var wrp := float(w.get("disc_warp", 0.0))
			var crk := bool(w.get("disc_cracked", false))
			var cp := float(w.get("brake_circuit_pressure", 1.0))
			var p: Vector2 = pos4[i]
			var rect := Rect2(p.x - 9.0, p.y - 13.0, 18.0, 26.0)
			var fill := Color(RixofUI.COL_ASPHALT.r, RixofUI.COL_ASPHALT.g, RixofUI.COL_ASPHALT.b, 0.45) if det else _brake_fill(tc)
			if not det and wrp >= 0.25 and tc < 320.0:
				fill = fill.lerp(Color(0.42, 0.34, 0.72, 1.0), clampf(wrp * 0.75, 0.0, 0.75))
			draw_matte_rect(self, rect, fill, 5)
			if not det and crk:
				draw_line(rect.position + Vector2(3, 4), rect.end - Vector2(3, 4), RixofUI.COL_RED, 2.0, true)
				draw_line(Vector2(rect.end.x - 3, rect.position.y + 4), Vector2(rect.position.x + 3, rect.end.y - 4), RixofUI.COL_RED, 2.0, true)
			elif not det and cp <= 0.05:
				draw_circle(p, 3.0, RixofUI.COL_RED)
			var txt := "—" if det else (Loc.t("CRK", "ТРС") if crk else ("%d°" % roundi(tc)))
			var tcol := RixofUI.COL_TEXT_MUTED if det else (RixofUI.COL_RED if (crk or cp <= 0.05) else _brake_text_col(tc))
			draw_string(mono_b, Vector2(p.x - 22.0, p.y + 24.0), txt, HORIZONTAL_ALIGNMENT_CENTER, 44, 10, tcol)
		if _line_dmg > 0.12:
			var bw := size.x - 22.0
			draw_rect(Rect2(11.0, size.y - 6.0, bw, 2.5), Color(1.0, 1.0, 1.0, 0.10), true)
			draw_rect(Rect2(11.0, size.y - 6.0, maxf(2.0, bw * clampf(_line_pressure, 0.0, 1.0)), 2.5), RixofUI.COL_RED, true)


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

	func _tyre_fill(tc: float, flat: bool) -> Color:
		if flat:
			return Color(0.56, 0.14, 0.14, 1.0)
		var cold := Color(0.18, 0.30, 0.42, 1.0)
		var opt := Color(0.15, 0.40, 0.27, 1.0)
		var hot := Color(0.68, 0.38, 0.08, 1.0)
		var over := Color(0.76, 0.18, 0.16, 1.0)
		if tc < 30.0:
			return cold.lerp(opt, clampf((tc + 15.0) / 45.0, 0.0, 1.0))
		if tc < 95.0:
			return opt
		if tc < 135.0:
			return opt.lerp(hot, (tc - 95.0) / 40.0)
		return hot.lerp(over, clampf((tc - 135.0) / 35.0, 0.0, 1.0))

	func _tyre_accent(tc: float, flat: bool) -> Color:
		if flat:
			return RixofUI.COL_RED
		if tc < 30.0:
			return Color(0.46, 0.78, 1.0)
		if tc < 95.0:
			return Color(0.36, 0.86, 0.56)
		if tc < 135.0:
			return RixofUI.COL_ACCENT
		return Color(1.0, 0.32, 0.26)

	func _draw() -> void:
		var ui_f := RixofUI.ui_font()
		var mono := RixofUI.mono_font()
		var mono_b := RixofUI.mono_bold_font()
		draw_card_bg(self, size, 0.90)

		draw_string(ui_f, Vector2(11, 18), Loc.t("Tyres", "Шины"), HORIZONTAL_ALIGNMENT_LEFT, size.x - 68, 10, RixofUI.COL_TEXT_MUTED)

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
		if any_flat:
			draw_string(ui_f, Vector2(size.x - 58, 18), Loc.t("Flat", "Прокол"), HORIZONTAL_ALIGNMENT_RIGHT, 47, 10, RixofUI.COL_RED)
		else:
			var g_col := RixofUI.COL_TEXT_MUTED if avg_grip >= 0.94 else (RixofUI.COL_ACCENT if avg_grip >= 0.82 else RixofUI.COL_RED)
			draw_string(ui_f, Vector2(size.x - 84, 18), Loc.t("Grip", "Держ."), HORIZONTAL_ALIGNMENT_RIGHT, 44, 9, Color(RixofUI.COL_TEXT_MUTED.r, RixofUI.COL_TEXT_MUTED.g, RixofUI.COL_TEXT_MUTED.b, 0.78))
			draw_string(mono_b, Vector2(size.x - 42, 18), "%d%%" % roundi(avg_grip * 100.0), HORIZONTAL_ALIGNMENT_RIGHT, 31, 9, g_col)

		var ordered := sort_wheels(_wheels)
		if ordered.is_empty():
			ordered = [
				{"tyre_temp_c": 58.0, "pressure": 35.0, "tyre_wear": 0.0, "is_front": true, "is_right": false},
				{"tyre_temp_c": 60.0, "pressure": 35.0, "tyre_wear": 0.0, "is_front": true, "is_right": true},
				{"tyre_temp_c": 64.0, "pressure": 36.0, "tyre_wear": 0.0, "is_front": false, "is_right": false},
				{"tyre_temp_c": 65.0, "pressure": 36.0, "tyre_wear": 0.0, "is_front": false, "is_right": true},
			]

		var cx := size.x * 0.5
		var top_y := 28.0
		var bot_y := size.y - 10.0
		var track := Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.09)

		if ordered.size() == 2:
			var ys := [top_y + 22.0, bot_y - 22.0]
			draw_line(Vector2(cx - 22.0, ys[0]), Vector2(cx - 22.0, ys[1]), track, 2.0, true)
			for i in 2:
				var w: Dictionary = ordered[i]
				var flat := bool(w.get("punctured", false)) or bool(w.get("shredded", false))
				var tc := float(w.get("tyre_temp_c", 28.0))
				var psi := float(w.get("pressure", 34.0))
				var r := Rect2(cx - 30.0, ys[i] - 13.0, 16.0, 26.0)
				draw_matte_rect(self, r, _tyre_fill(tc, flat), 5)
				draw_string(mono_b, Vector2(cx - 6.0, ys[i] - 1.0), "%d°" % roundi(tc), HORIZONTAL_ALIGNMENT_LEFT, 52, 11, _tyre_accent(tc, flat))
				draw_string(mono, Vector2(cx - 6.0, ys[i] + 10.5), (Loc.t("Flat", "Прокол") if flat else "%d psi" % roundi(psi)), HORIZONTAL_ALIGNMENT_LEFT, 56, 8, RixofUI.COL_RED if flat else RixofUI.COL_TEXT_MUTED)
			return

		var f_y := top_y + 21.0
		var r_y := bot_y - 27.0
		draw_line(Vector2(cx - 24, f_y), Vector2(cx + 24, f_y), track, 2.0, true)
		draw_line(Vector2(cx - 24, r_y), Vector2(cx + 24, r_y), track, 2.0, true)
		draw_line(Vector2(cx, f_y), Vector2(cx, r_y), track, 2.0, true)
		draw_string(ui_f, Vector2(cx - 16.0, (f_y + r_y) * 0.5 + 3.0), "PSI", HORIZONTAL_ALIGNMENT_CENTER, 32, 8, Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.72))

		var ui_b := RixofUI.ui_bold_font()
		if _wheels.size() == 6:
			# 6-wheel dual rear axle (e.g. Z-130 Flatbed): 2 front tyres + twin dual inner/outer tyres per rear side!
			var fronts: Array = []
			var rears_l: Array = []
			var rears_r: Array = []
			for w in _wheels:
				if bool(w.get("is_front", false)):
					fronts.append(w)
				elif bool(w.get("is_right", false)):
					rears_r.append(w)
				else:
					rears_l.append(w)
			fronts.sort_custom(func(a, b): return float(a.get("lateral", -1.0 if not bool(a.get("is_right", false)) else 1.0)) < float(b.get("lateral", -1.0 if not bool(b.get("is_right", false)) else 1.0)))
			rears_l.sort_custom(func(a, b): return float(a.get("lateral", 0.0)) < float(b.get("lateral", 0.0)))
			rears_r.sort_custom(func(a, b): return float(a.get("lateral", 0.0)) < float(b.get("lateral", 0.0)))
			# Draw 2 front tyres
			var f_pos := [Vector2(cx - 32.0, f_y), Vector2(cx + 32.0, f_y)]
			for fi in mini(2, fronts.size()):
				var w: Dictionary = fronts[fi]
				var det := bool(w.get("detached", false))
				var flat := bool(w.get("punctured", false)) or bool(w.get("shredded", false))
				var tc := float(w.get("tyre_temp_c", 28.0))
				var psi := float(w.get("pressure", 34.0))
				var p: Vector2 = f_pos[fi]
				var r := Rect2(p.x - 13.0, p.y - 13.0, 26.0, 26.0)
				draw_matte_rect(self, r, Color(RixofUI.COL_ASPHALT.r, RixofUI.COL_ASPHALT.g, RixofUI.COL_ASPHALT.b, 0.45) if det else _tyre_fill(tc, flat), 6)
				draw_string(mono_b, Vector2(p.x - 22.0, p.y + 3.5), "—" if det else ("%d°" % roundi(tc)), HORIZONTAL_ALIGNMENT_CENTER, 44, 9, RixofUI.COL_TEXT if not det else RixofUI.COL_TEXT_MUTED)
				if not det:
					draw_string(ui_b if flat else mono, Vector2(p.x - 22.0, p.y + 22.5), Loc.t("FLAT", "ПРОК") if flat else "%d" % roundi(psi), HORIZONTAL_ALIGNMENT_CENTER, 44, 8, RixofUI.COL_RED if flat else RixofUI.COL_TEXT_MUTED)
			# Draw 4 rear dual tyres (2 left, 2 right)
			var r_slots := [
				[rears_l[0] if rears_l.size() > 0 else {}, Vector2(cx - 44.0, r_y)],
				[rears_l[1] if rears_l.size() > 1 else {}, Vector2(cx - 21.0, r_y)],
				[rears_r[0] if rears_r.size() > 0 else {}, Vector2(cx + 21.0, r_y)],
				[rears_r[1] if rears_r.size() > 1 else {}, Vector2(cx + 44.0, r_y)],
			]
			for rs in r_slots:
				var w: Dictionary = rs[0]
				if w.is_empty(): continue
				var det := bool(w.get("detached", false))
				var flat := bool(w.get("punctured", false)) or bool(w.get("shredded", false))
				var tc := float(w.get("tyre_temp_c", 28.0))
				var psi := float(w.get("pressure", 34.0))
				var p: Vector2 = rs[1]
				var r := Rect2(p.x - 10.0, p.y - 13.0, 20.0, 26.0)
				draw_matte_rect(self, r, Color(RixofUI.COL_ASPHALT.r, RixofUI.COL_ASPHALT.g, RixofUI.COL_ASPHALT.b, 0.45) if det else _tyre_fill(tc, flat), 5)
				draw_string(mono_b, Vector2(p.x - 16.0, p.y + 3.5), "—" if det else ("%d°" % roundi(tc)), HORIZONTAL_ALIGNMENT_CENTER, 32, 8, RixofUI.COL_TEXT if not det else RixofUI.COL_TEXT_MUTED)
				if not det:
					draw_string(ui_b if flat else mono, Vector2(p.x - 16.0, p.y + 22.5), Loc.t("FLT", "ПРК") if flat else "%d" % roundi(psi), HORIZONTAL_ALIGNMENT_CENTER, 32, 7, RixofUI.COL_RED if flat else RixofUI.COL_TEXT_MUTED)
			return

		var pos4 := [
			Vector2(cx - 32.0, f_y),
			Vector2(cx + 32.0, f_y),
			Vector2(cx - 32.0, r_y),
			Vector2(cx + 32.0, r_y),
		]
		for i in mini(4, ordered.size()):
			var w: Dictionary = ordered[i]
			var det := bool(w.get("detached", false))
			var flat := bool(w.get("punctured", false)) or bool(w.get("shredded", false))
			var tc := float(w.get("tyre_temp_c", 28.0))
			var psi := float(w.get("pressure", 34.0))
			var wear := clampf(float(w.get("tyre_wear", 0.0)), 0.0, 1.0)
			var p: Vector2 = pos4[i]
			var r := Rect2(p.x - 13.0, p.y - 13.0, 26.0, 26.0)
			var fill := Color(RixofUI.COL_ASPHALT.r, RixofUI.COL_ASPHALT.g, RixofUI.COL_ASPHALT.b, 0.45) if det else _tyre_fill(tc, flat)
			draw_matte_rect(self, r, fill, 6)
			if wear >= 0.18 and not det and not flat:
				draw_rect(Rect2(r.position.x + 3.0, r.end.y - 4.0, r.size.x - 6.0, 2.0), Color(0.0, 0.0, 0.0, 0.38), true)
				draw_rect(Rect2(r.position.x + 3.0, r.end.y - 4.0, (r.size.x - 6.0) * wear, 2.0), Color(1.0, 0.34, 0.24, 0.94), true)
			var t_str := "—" if det else ("%d°" % roundi(tc))
			var t_fs := 8 if (not det and roundi(tc) >= 100) else 9
			draw_string(mono_b, Vector2(p.x - 22.0, p.y + 3.5), t_str, HORIZONTAL_ALIGNMENT_CENTER, 44, t_fs, RixofUI.COL_TEXT if not det else RixofUI.COL_TEXT_MUTED)
			if not det:
				if flat:
					draw_string(ui_b, Vector2(p.x - 24.0, p.y + 22.5), Loc.t("FLAT", "ПРОК"), HORIZONTAL_ALIGNMENT_CENTER, 48, 8, RixofUI.COL_RED)
				else:
					draw_string(mono, Vector2(p.x - 22.0, p.y + 22.5), "%d" % roundi(psi), HORIZONTAL_ALIGNMENT_CENTER, 44, 8, RixofUI.COL_TEXT_MUTED)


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
		if event is InputEventMouseButton and event.device == InputEvent.DEVICE_ID_EMULATION:
			return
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
		var ui_f := RixofUI.ui_font()
		var mono := RixofUI.mono_font()
		var mono_b := RixofUI.mono_bold_font()
		draw_card_bg(self, size, 0.90)

		draw_string(ui_f, Vector2(11, 18), Loc.t("G-Force", "G-метр"), HORIZONTAL_ALIGNMENT_LEFT, size.x - 54, 10, RixofUI.COL_TEXT_MUTED)
		draw_string(mono_b, Vector2(size.x - 50, 18), "%.1fG" % _peak_g, HORIZONTAL_ALIGNMENT_RIGHT, 39, 10, RixofUI.COL_ACCENT)

		var radius := minf(size.x - 20.0, size.y - 44.0) * 0.48
		var center := Vector2(size.x * 0.5, 24.0 + radius + 3.0)
		var guide := Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.10)
		var axis := Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.08)

		# Matte recessed dial (zero outer border!)
		draw_circle(center, radius, RixofUI.asphalt(0.95))
		draw_arc(center, radius * 0.667, 0.0, TAU, 28, guide, 1.0, true)
		draw_arc(center, radius * 0.333, 0.0, TAU, 20, guide, 1.0, true)
		draw_line(center - Vector2(radius - 3.0, 0), center + Vector2(radius - 3.0, 0), axis, 1.0, true)
		draw_line(center - Vector2(0, radius - 3.0), center + Vector2(0, radius - 3.0), axis, 1.0, true)

		var scale_r := radius / 1.5
		for i in range(1, _trail.size()):
			var p0 := center + Vector2(_trail[i - 1].x, -_trail[i - 1].y).limit_length(1.5) * scale_r
			var p1 := center + Vector2(_trail[i].x, -_trail[i].y).limit_length(1.5) * scale_r
			var ta := float(i) / float(_trail.size()) * 0.45
			draw_line(p0, p1, Color(RixofUI.COL_ACCENT.r, RixofUI.COL_ACCENT.g, RixofUI.COL_ACCENT.b, ta), 2.0, true)

		var dot_pos := center + Vector2(_g_lat, -_g_long).limit_length(1.5) * scale_r
		var mag := sqrt(_g_lat * _g_lat + _g_long * _g_long)
		var dot_col := RixofUI.COL_RED if mag >= 1.25 else RixofUI.COL_ACCENT
		draw_circle(dot_pos, 3.8, dot_col)

		draw_string(mono, Vector2(10, size.y - 8), "%+.1f" % _g_lat, HORIZONTAL_ALIGNMENT_LEFT, 48, 9, RixofUI.COL_TEXT_MUTED)
		draw_string(mono, Vector2(size.x - 58, size.y - 8), "%+.1f" % _g_long, HORIZONTAL_ALIGNMENT_RIGHT, 48, 9, RixofUI.COL_TEXT_MUTED)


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
		if event is InputEventMouseButton and event.device == InputEvent.DEVICE_ID_EMULATION:
			return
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
		var ui_f := RixofUI.ui_font()
		var mono_b := RixofUI.mono_bold_font()
		draw_card_bg(self, size, 0.90)

		draw_string(ui_f, Vector2(11, 18), Loc.t("Timer", "Замер"), HORIZONTAL_ALIGNMENT_LEFT, size.x - 56, 10, RixofUI.COL_TEXT_MUTED)
		if _running or _braking_run or _armed:
			var dot_col := RixofUI.COL_ACCENT if _running else (RixofUI.COL_RED if _braking_run else Color(0.42, 0.84, 0.56))
			var st_txt := Loc.t("Run", "Идёт") if _running else (Loc.t("Brake", "Торм.") if _braking_run else Loc.t("Ready", "Готов"))
			draw_circle(Vector2(size.x - 13.0, 14.5), 3.0, dot_col)
			draw_string(ui_f, Vector2(size.x - 68.0, 18), st_txt, HORIZONTAL_ALIGNMENT_RIGHT, 48, 9, RixofUI.COL_TEXT_MUTED)

		var u_s := Loc.t("s", "с")
		var u_m := Loc.t("m", "м")
		var u_k := Loc.t("km/h", "км/ч")
		var rows := [
			["0–60", ("%.2f %s" % [_t_0_60, u_s]) if _t_0_60 > 0.0 else "—", _t_0_60 > 0.0],
			["0–100", ("%.2f %s" % [_t_0_100, u_s]) if _t_0_100 > 0.0 else "—", _t_0_100 > 0.0],
			["100–0", ("%.1f %s" % [_last_100_0_m, u_m]) if _last_100_0_m > 0.0 else "—", _last_100_0_m > 0.0],
			[Loc.t("Max", "Макс."), "%d %s" % [roundi(_max_kmh), u_k], _max_kmh >= 1.0],
		]
		var y := 36.0
		for i in rows.size():
			var row: Array = rows[i]
			if i == 3:
				draw_line(Vector2(11, y - 12.0), Vector2(size.x - 11, y - 12.0), Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.07), 1.0)
				y += 3.0
			draw_string(ui_f, Vector2(11, y), row[0], HORIZONTAL_ALIGNMENT_LEFT, 52, 10, RixofUI.COL_TEXT_MUTED)
			var val_col := RixofUI.COL_ACCENT if (i == 1 and bool(row[2])) else (RixofUI.COL_TEXT if bool(row[2]) else RixofUI.COL_TEXT_MUTED)
			draw_string(mono_b, Vector2(size.x - 86, y), row[1], HORIZONTAL_ALIGNMENT_RIGHT, 75, 10, val_col)
			y += 18.0


# ==============================================================================
# 5. DRIVETRAIN, CLUTCH & BRAKE HYDRAULICS WIDGET ("drivetrain")
# ==============================================================================
class DrivetrainWidget extends WidgetBase:
	var _clutch_temp: float = 28.0
	var _clutch_grip: float = 1.0
	var _clutch_wear: float = 0.0
	var _clutch_wet: float = 0.0
	var _clutch_slip: float = 0.0
	var _brake_press: float = 1.0
	var _brake_dmg: float = 0.0
	var _engine_temp: float = 82.0
	var _ambient_temp: float = 22.0
	var _oil_level: float = 1.0
	var _oil_low: bool = false
	var _cold_oil: float = 0.0
	var _runaway: bool = false
	var _has_ice: bool = true
	var _has_bat: bool = true
	var _has_hyd: bool = true
	var _bat_charge: float = 1.0
	var _bat_temp: float = 22.0
	var _bat_cutoff: bool = false
	var _bat_dead: bool = false
	var _hash: int = -1

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func update_drivetrain(t: Dictionary) -> void:
		var ct := float(t.get("clutch_temp_c", 28.0))
		var cg := float(t.get("clutch_grip", 1.0))
		var cw := float(t.get("clutch_wear", 0.0))
		var cwet := float(t.get("clutch_wet", 0.0))
		var csl := float(t.get("clutch_slip", 0.0))
		var bp := float(t.get("brake_line_pressure", 1.0))
		var bd := float(t.get("brake_line_damage", 0.0))
		var et := float(t.get("engine_temp_c", 82.0))
		var at := float(t.get("ambient_temp_c", 22.0))
		var ol := float(t.get("oil_level", 1.0))
		var olow := bool(t.get("oil_pressure_low", false))
		var coil := float(t.get("cold_oil_viscosity", 0.0))
		var run := bool(t.get("diesel_runaway", false))
		var hice := bool(t.get("has_ice_engine", true))
		var hbat := bool(t.get("has_battery", true))
		var hhyd := bool(t.get("has_hydraulic_brakes", true))
		var bc := float(t.get("battery_charge", 1.0))
		var btmp := float(t.get("battery_temp_c", at))
		var bcut := bool(t.get("battery_thermal_cutoff", false))
		var bdead := bool(t.get("battery_dead", false))
		var h := int(round(ct * 0.5)) * 997 + int(round(cg * 50.0)) * 131 + int(round(cw * 20.0)) * 31
		h = h * 17 + int(round(cwet * 10.0)) * 7 + int(round(csl * 10.0)) * 3 + int(round(bp * 50.0)) * 11 + int(round(bd * 10.0)) * 5 + int(round(et * 0.5)) + int(round(at))
		h = h * 31 + int(round(ol * 40.0)) * 13 + (1 if olow else 0) * 7 + int(round(coil * 10.0)) * 3 + (1 if run else 0) * 29
		h = h * 19 + (1 if hice else 0) * 3 + (1 if hbat else 0) * 5 + (1 if hhyd else 0) * 7 + int(round(bc * 50.0)) + int(round(btmp)) * 13 + (1 if bcut else 0) * 53 + (1 if bdead else 0) * 41
		_clutch_temp = ct
		_clutch_grip = cg
		_clutch_wear = cw
		_clutch_wet = cwet
		_clutch_slip = csl
		_brake_press = bp
		_brake_dmg = bd
		_engine_temp = et
		_ambient_temp = at
		_oil_level = ol
		_oil_low = olow
		_cold_oil = coil
		_runaway = run
		_has_ice = hice
		_has_bat = hbat
		_has_hyd = hhyd
		_bat_charge = bc
		_bat_temp = btmp
		_bat_cutoff = bcut
		_bat_dead = bdead
		if h != _hash:
			_hash = h
			queue_redraw()

	func _draw() -> void:
		var ui_f := RixofUI.ui_font()
		var mono_b := RixofUI.mono_bold_font()
		draw_card_bg(self, size, 0.90)

		var title_s := Loc.t("Drivetrain", "Трансмиссия") if _has_ice else (Loc.t("EV Power", "Электропривод") if _has_bat else Loc.t("Chassis", "Шасси"))
		draw_string(ui_f, Vector2(11, 18), title_s, HORIZONTAL_ALIGNMENT_LEFT, size.x - 56, 10, RixofUI.COL_TEXT_MUTED)
		var st_txt := ""
		var st_col := RixofUI.COL_ACCENT
		if _has_ice and _runaway:
			st_txt = Loc.t("RUNAWAY!", "РАЗНОС!")
			st_col = RixofUI.COL_RED
		elif _has_bat and _bat_dead:
			st_txt = Loc.t("DEAD", "0V!")
			st_col = RixofUI.COL_RED
		elif (not _has_ice) and _has_bat and _bat_cutoff:
			st_txt = Loc.t("BMS CUT", "BMS!")
			st_col = RixofUI.COL_RED
		elif (not _has_ice) and _has_bat and _bat_temp >= 72.0:
			st_txt = Loc.t("HOT", "Перегрев")
			st_col = RixofUI.COL_RED if _bat_temp >= 88.0 else RixofUI.COL_ACCENT
		elif _has_ice and _oil_low:
			st_txt = Loc.t("LOW OIL", "МАСЛО!")
			st_col = RixofUI.COL_RED
		elif _has_ice and _clutch_temp >= 255.0:
			st_txt = Loc.t("Hot", "Перегрев")
			st_col = RixofUI.COL_RED if _clutch_temp >= 330.0 else RixofUI.COL_ACCENT
		elif _has_ice and _cold_oil >= 0.45:
			st_txt = Loc.t("Cold oil", "Густ. м.")
			st_col = Color(0.46, 0.78, 1.0)
		elif _has_ice and _clutch_wet >= 0.25:
			st_txt = Loc.t("Wet", "Мокр.")
			st_col = Color(0.46, 0.78, 1.0)
		elif _has_ice and _clutch_slip >= 0.35:
			st_txt = Loc.t("Slip", "Букс")
			st_col = RixofUI.COL_ACCENT
		elif _has_ice and _clutch_wear >= 0.25:
			st_txt = Loc.t("Worn", "Износ")
			st_col = RixofUI.COL_ACCENT
		if not st_txt.is_empty():
			draw_string(ui_f, Vector2(size.x - 66, 18), st_txt, HORIZONTAL_ALIGNMENT_RIGHT, 55, 9, st_col)

		var track := Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.11)
		var bw := size.x - 22.0

		if not _has_ice:
			if _has_bat:
				var bf := 0.0 if _bat_dead else clampf(_bat_charge, 0.0, 1.0)
				var bcol := RixofUI.COL_RED if (_bat_dead or bf < 0.18) else (RixofUI.COL_ACCENT if bf < 0.38 else RixofUI.COL_TEXT)
				draw_string(ui_f, Vector2(11, 36), Loc.t("Battery", "Батарея"), HORIZONTAL_ALIGNMENT_LEFT, 74, 10, RixofUI.COL_TEXT_MUTED)
				draw_string(mono_b, Vector2(size.x - 64, 36), Loc.t("DEAD", "0%") if _bat_dead else ("%d%%" % roundi(bf * 100.0)), HORIZONTAL_ALIGNMENT_RIGHT, 53, 9, bcol)
				draw_rect(Rect2(11, 41, bw, 3.5), track, true)
				if bf > 0.01:
					draw_rect(Rect2(11, 41, maxf(2.0, bw * bf), 3.5), bcol, true)
			else:
				draw_string(ui_f, Vector2(11, 42), Loc.t("Engineless", "Без привода"), HORIZONTAL_ALIGNMENT_LEFT, bw, 10, RixofUI.COL_TEXT_MUTED)
			if _has_bat:
				var bt_frac := clampf((_bat_temp - maxf(_ambient_temp, 0.0)) / 80.0, 0.06, 1.0)
				var bt_col := Color(0.46, 0.78, 1.0) if _bat_temp < 8.0 else (
					RixofUI.COL_RED if (_bat_cutoff or _bat_temp >= 88.0) else (RixofUI.COL_ACCENT if _bat_temp >= 72.0 else RixofUI.COL_TEXT)
				)
				draw_string(ui_f, Vector2(11, 63), Loc.t("Batt temp", "Темп. АКБ"), HORIZONTAL_ALIGNMENT_LEFT, 86, 10, RixofUI.COL_TEXT_MUTED)
				draw_string(mono_b, Vector2(size.x - 52, 63), "%d°C" % roundi(_bat_temp), HORIZONTAL_ALIGNMENT_RIGHT, 41, 9, bt_col)
				draw_rect(Rect2(11, 68, bw, 3.5), track, true)
				draw_rect(Rect2(11, 68, maxf(2.0, bw * bt_frac), 3.5), bt_col, true)
			elif _has_hyd:
				var b_col2 := RixofUI.COL_RED if (_brake_dmg > 0.12 or _brake_press < 0.55) else (RixofUI.COL_ACCENT if _brake_press < 0.85 else RixofUI.COL_TEXT)
				draw_string(ui_f, Vector2(11, 63), Loc.t("Brake line", "Контур торм."), HORIZONTAL_ALIGNMENT_LEFT, 86, 10, RixofUI.COL_TEXT_MUTED)
				draw_string(mono_b, Vector2(size.x - 52, 63), "%d%%" % roundi(_brake_press * 100.0), HORIZONTAL_ALIGNMENT_RIGHT, 41, 9, b_col2)
				draw_rect(Rect2(11, 68, bw, 3.5), track, true)
				draw_rect(Rect2(11, 68, maxf(2.0, bw * clampf(_brake_press, 0.0, 1.0)), 3.5), b_col2, true)
			draw_line(Vector2(11, 82), Vector2(size.x - 11, 82), Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.07), 1.0)
			draw_string(ui_f, Vector2(11, 99), Loc.t("Air temp", "Воздух"), HORIZONTAL_ALIGNMENT_LEFT, 78, 9, RixofUI.COL_TEXT_MUTED)
			var a_col0 := Color(0.46, 0.78, 1.0) if _ambient_temp <= 0.0 else RixofUI.COL_TEXT_MUTED
			draw_string(mono_b, Vector2(size.x - 52, 99), "%+d°C" % roundi(_ambient_temp), HORIZONTAL_ALIGNMENT_RIGHT, 41, 9, a_col0)
			return

		# 1. Clutch temp & grip bar
		var c_frac := clampf((_clutch_temp - maxf(_ambient_temp, 0.0)) / 360.0, 0.04, 1.0)
		var c_col := Color(0.46, 0.78, 1.0) if _clutch_temp < 15.0 else (
			RixofUI.COL_RED if _clutch_temp >= 320.0 else (RixofUI.COL_ACCENT if _clutch_temp >= 210.0 else RixofUI.COL_TEXT)
		)
		draw_string(ui_f, Vector2(11, 36), Loc.t("Clutch", "Сцепление"), HORIZONTAL_ALIGNMENT_LEFT, 74, 10, RixofUI.COL_TEXT_MUTED)
		draw_string(mono_b, Vector2(size.x - 74, 36), "%d°  %d%%" % [roundi(_clutch_temp), roundi(_clutch_grip * 100.0)], HORIZONTAL_ALIGNMENT_RIGHT, 63, 9, c_col)
		draw_rect(Rect2(11, 41, bw, 3.5), track, true)
		draw_rect(Rect2(11, 41, maxf(2.0, bw * c_frac), 3.5), c_col, true)

		# 2. Brake hydraulic line pressure bar
		var b_col := RixofUI.COL_RED if (_brake_dmg > 0.12 or _brake_press < 0.55) else (RixofUI.COL_ACCENT if _brake_press < 0.85 else RixofUI.COL_TEXT)
		draw_string(ui_f, Vector2(11, 63), Loc.t("Brake line", "Контур торм."), HORIZONTAL_ALIGNMENT_LEFT, 86, 10, RixofUI.COL_TEXT_MUTED)
		draw_string(mono_b, Vector2(size.x - 52, 63), "%d%%" % roundi(_brake_press * 100.0), HORIZONTAL_ALIGNMENT_RIGHT, 41, 9, b_col)
		draw_rect(Rect2(11, 68, bw, 3.5), track, true)
		draw_rect(Rect2(11, 68, maxf(2.0, bw * clampf(_brake_press, 0.0, 1.0)), 3.5), b_col, true)

		# 3. Engine block, oil & outdoor air temperature readout (sandbox thermal context!)
		draw_line(Vector2(11, 82), Vector2(size.x - 11, 82), Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.07), 1.0)
		if _oil_low or _runaway or _oil_level < 0.94:
			var o_col := RixofUI.COL_RED if (_oil_low or _runaway) else RixofUI.COL_ACCENT
			draw_string(ui_f, Vector2(11, 99), Loc.t("Oil / Eng", "Масло / ДВС"), HORIZONTAL_ALIGNMENT_LEFT, 74, 9, RixofUI.COL_TEXT_MUTED)
			draw_string(mono_b, Vector2(size.x - 82, 99), "%d%%" % roundi(_oil_level * 100.0), HORIZONTAL_ALIGNMENT_RIGHT, 36, 9, o_col)
			var e_col2 := RixofUI.COL_RED if _engine_temp >= 112.0 else (Color(0.46, 0.78, 1.0) if _engine_temp < 55.0 else RixofUI.COL_TEXT)
			draw_string(mono_b, Vector2(size.x - 45, 99), "%d°" % roundi(_engine_temp), HORIZONTAL_ALIGNMENT_RIGHT, 34, 9, e_col2)
		else:
			draw_string(ui_f, Vector2(11, 99), Loc.t("Engine / Air", "ДВС / Воздух"), HORIZONTAL_ALIGNMENT_LEFT, 78, 9, RixofUI.COL_TEXT_MUTED)
			var a_col := Color(0.46, 0.78, 1.0) if _ambient_temp <= 0.0 else RixofUI.COL_TEXT_MUTED
			var e_col := RixofUI.COL_RED if _engine_temp >= 112.0 else (Color(0.46, 0.78, 1.0) if _engine_temp < 55.0 else RixofUI.COL_TEXT)
			draw_string(mono_b, Vector2(size.x - 76, 99), "%d°" % roundi(_engine_temp), HORIZONTAL_ALIGNMENT_RIGHT, 34, 9, e_col)
			draw_string(mono_b, Vector2(size.x - 42, 99), "%+d°" % roundi(_ambient_temp), HORIZONTAL_ALIGNMENT_RIGHT, 31, 9, a_col)
