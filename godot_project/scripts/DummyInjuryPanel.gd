extends Control

## Stylized minimalist Euro NCAP crash-test dummy injury HUD widget.
## Matches DamageDiagram's sleek blueprint aesthetic right beside the car silhouette,
## and expands on tap into a clean comparison card for all occupants in the vehicle.

const GEAR := preload("res://scripts/main/PeopleGear.gd")
const COL_SAVED := Color(0.46, 0.88, 0.56)
const ZONES: Array[String] = ["head", "neck", "chest", "pelvis", "arm_l", "arm_r", "leg_l", "leg_r"]

var gear_fn: Callable                   # vehicle and seat -> what the person there wears
var _occupants: Array[Dictionary] = []
var _selected_idx: int = 0
var _last_hash: int = -1
var _report_panel: PanelContainer = null
var _report_body: VBoxContainer = null
var _report_title: Label = null
var _report_close_btn: Button = null
var _report_open: bool = false
var _report_parent: Control = null
var _last_tap_ms: int = -1000


func refresh_theme() -> void:
	queue_redraw()
	if _report_panel != null:
		_report_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.95), 16, 12, 12, 10, 10))
		if _report_title != null:
			_report_title.add_theme_color_override("font_color", RixofUI.COL_TEXT)
		if _report_close_btn != null:
			RixofUI.style_button(_report_close_btn, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 8, 4, 2)
		if _report_open:
			_rebuild_report()


class MiniBody extends Control:
	var injury: Dictionary = {}
	var draw_cb: Callable

	func _draw() -> void:
		if draw_cb.is_valid():
			draw_cb.call(self, Rect2(Vector2.ZERO, size), injury, false)


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND


func attach_report_host(parent: Control) -> void:
	_report_parent = parent


func is_report_open() -> bool:
	return _report_open and _report_panel != null and _report_panel.visible


func close_report() -> void:
	_report_open = false
	if _report_panel != null:
		_report_panel.visible = false


func set_occupants(states: Array, actor_idx: int) -> void:
	var mine: Array[Dictionary] = []
	for st in states:
		if st is Dictionary and int(st.get("actor_idx", -1)) == actor_idx:
			mine.append(st)
	mine.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a.get("seat_slot", 0)) < int(b.get("seat_slot", 0)))

	var h := mine.size() * 997 + _selected_idx * 17 + (1 if _report_open else 0)
	for st in mine:
		var inj: Dictionary = st.get("injury", {})
		for k in ZONES:
			h = h * 31 + int(round(clampf(float(inj.get(k, 0.0)), 0.0, 1.0) * 50.0))
		h = h * 31 + int(round(float(st.get("peak_g", 0.0))))
		h = h * 31 + (1 if bool(st.get("belted", false)) else 0) + (2 if bool(st.get("ejected", false)) else 0) + (4 if bool(st.get("airbag_cushioned", false)) else 0)
		h = h * 31 + int(st.get("injury_causes", 0))
		h = h * 31 + int(st.get("wears", 0))

	_occupants = mine
	if _occupants.is_empty():
		_selected_idx = 0
		if _report_open:
			close_report()
	else:
		_selected_idx = clampi(_selected_idx, 0, _occupants.size() - 1)

	if h != _last_hash:
		_last_hash = h
		queue_redraw()
		if _report_open:
			_rebuild_report()


func has_occupants() -> bool:
	return not _occupants.is_empty()


func handle_tap_global(global_pos: Vector2) -> void:
	var sx := maxf(0.01, scale.x)
	var sy := maxf(0.01, scale.y)
	var local_pos := (global_pos - global_position) / Vector2(sx, sy)
	handle_tap_local(local_pos)


func handle_tap_local(tap_pos: Vector2) -> void:
	if _occupants.is_empty():
		return
	var now_ms := Time.get_ticks_msec()
	if now_ms - _last_tap_ms < 180:
		return
	_last_tap_ms = now_ms
	# Bottom strip switches between occupants when >1 seated; body tap toggles the full crash report card!
	if _occupants.size() > 1 and tap_pos.y > size.y - 24.0:
		_selected_idx = (_selected_idx + 1) % _occupants.size()
		_last_hash = -1
		queue_redraw()
		if _report_open:
			_rebuild_report()
	else:
		_toggle_report()


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		# Mobile touches are handled directly via handle_tap_global on InputEventScreenTouch in Main._input;
		# ignore Godot's synthesized mouse click so one tap never double-toggles (open -> instant close).
		if event.device == InputEvent.DEVICE_ID_EMULATION:
			return
		if event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
			accept_event()
			handle_tap_local(event.position)
	elif event is InputEventScreenTouch and event.pressed:
		accept_event()
		handle_tap_local(event.position)


func _toggle_report() -> void:
	if _occupants.is_empty():
		close_report()
		return
	_report_open = not _report_open
	if _report_open:
		_ensure_report_panel()
		_rebuild_report()
		if _report_panel != null:
			_report_panel.visible = true
			_report_panel.move_to_front()
	elif _report_panel != null:
		_report_panel.visible = false


func _ensure_report_panel() -> void:
	if _report_panel != null:
		return
	var host: Control = _report_parent if _report_parent != null else (get_parent() as Control)
	if host == null:
		return
	_report_panel = PanelContainer.new()
	_report_panel.name = "DummyInjuryReportPanel"
	_report_panel.visible = false
	_report_panel.anchor_left = 0.0
	_report_panel.anchor_top = 0.0
	_report_panel.anchor_right = 0.0
	_report_panel.anchor_bottom = 0.0
	_report_panel.offset_left = 18.0
	_report_panel.offset_top = 258.0
	_report_panel.offset_right = 334.0
	_report_panel.offset_bottom = 520.0
	_report_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_report_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.95), 16, 12, 12, 10, 10))
	host.add_child(_report_panel)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 8)
	_report_panel.add_child(vb)

	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 8)
	vb.add_child(hdr)

	_report_title = Label.new()
	_report_title.text = Loc.t("OCCUPANT INJURIES", "ТРАВМЫ МАНЕКЕНОВ")
	_report_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_report_title.add_theme_font_size_override("font_size", 13)
	_report_title.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	hdr.add_child(_report_title)

	_report_close_btn = Button.new()
	_report_close_btn.text = "✕"
	_report_close_btn.custom_minimum_size = Vector2(36, 32)
	_report_close_btn.focus_mode = Control.FOCUS_NONE
	_report_close_btn.add_theme_font_size_override("font_size", 13)
	RixofUI.style_button(_report_close_btn, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 8, 6, 3)
	_report_close_btn.pressed.connect(close_report)
	hdr.add_child(_report_close_btn)

	var sep := HSeparator.new()
	vb.add_child(sep)

	var sc := ScrollContainer.new()
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sc.custom_minimum_size = Vector2(290, 140)
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	vb.add_child(sc)

	_report_body = VBoxContainer.new()
	_report_body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_report_body.add_theme_constant_override("separation", 10)
	sc.add_child(_report_body)


func _rebuild_report() -> void:
	if _report_body == null or _report_panel == null:
		return
	if _report_title != null:
		_report_title.text = Loc.t("OCCUPANT INJURIES", "ТРАВМЫ МАНЕКЕНОВ")
	_report_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.95), 16, 12, 12, 10, 10))
	for ch in _report_body.get_children():
		ch.queue_free()

	for st in _occupants:
		var card := PanelContainer.new()
		card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.82), 12, 10, 8, 10, 8))
		_report_body.add_child(card)

		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 10)
		card.add_child(row)

		var mini := MiniBody.new()
		mini.custom_minimum_size = Vector2(56, 102)
		mini.injury = st.get("injury", {})
		mini.draw_cb = Callable(self, "_draw_mini_body")
		row.add_child(mini)

		var info := VBoxContainer.new()
		info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		info.add_theme_constant_override("separation", 4)
		row.add_child(info)

		var inj: Dictionary = st.get("injury", {})
		var max_sev := _max_injury(inj)
		var st_info := _severity_meta(max_sev, bool(st.get("ejected", false)))

		var top_hb := HBoxContainer.new()
		top_hb.add_theme_constant_override("separation", 6)
		info.add_child(top_hb)

		var seat_lbl := Label.new()
		seat_lbl.text = _seat_name(st)
		seat_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		seat_lbl.add_theme_font_size_override("font_size", 12)
		seat_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
		top_hb.add_child(seat_lbl)

		var badge := Label.new()
		badge.text = st_info["label"]
		badge.add_theme_font_size_override("font_size", 11)
		badge.add_theme_color_override("font_color", st_info["color"])
		top_hb.add_child(badge)

		# Protection & G-load line
		var tags: Array[String] = []
		tags.append(Loc.t("BELT", "РЕМЕНЬ") if bool(st.get("belted", false)) else Loc.t("NO BELT", "БЕЗ РЕМНЯ"))
		if bool(st.get("airbag_cushioned", false)):
			tags.append(Loc.t("AIRBAG", "ПОДУШКА"))
		if bool(st.get("ejected", false)):
			tags.append(Loc.t("EJECTED", "ВЫЛЕТ"))
		var pk_g := maxf(float(st.get("peak_g", 0.0)), maxf(float(st.get("head_peak_g", 0.0)), float(st.get("chest_peak_g", 0.0))))
		if pk_g >= 5.0:
			tags.append("%dG" % roundi(pk_g))
		var worn: Array = GEAR.things(gear_fn.call(int(st.get("actor_idx", -1)), int(st.get("seat_slot", 0)))) if int(st.get("wears", 0)) != 0 and gear_fn.is_valid() else []
		for item: String in worn:
			if GEAR.ITEMS[item].has("blow"):
				tags.append(GEAR.title(item).to_upper())
		var meta_lbl := Label.new()
		meta_lbl.text = "  •  ".join(tags)
		meta_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		meta_lbl.add_theme_font_size_override("font_size", 10)
		meta_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		info.add_child(meta_lbl)

		# Top injured zones breakdown (up to 4 most severe zones)
		var ranked: Array[Array] = []
		for k in ZONES:
			var v := clampf(float(inj.get(k, 0.0)), 0.0, 1.0)
			if v >= 0.06:
				ranked.append([v, k])
		ranked.sort_custom(func(a: Array, b: Array) -> bool: return float(a[0]) > float(b[0]))
		# What the gear saved him from: the zones where the same blows do clearly more without it.
		var bare: Dictionary = st.get("injury_bare", {})
		var saved: Array[Array] = []
		for k in ZONES:
			var without := clampf(float(bare.get(k, 0.0)), 0.0, 1.0)
			var less := without - clampf(float(inj.get(k, 0.0)), 0.0, 1.0)
			if less >= 0.05:
				saved.append([less, k, without])
		saved.sort_custom(func(a: Array, b: Array) -> bool: return float(a[0]) > float(b[0]))
		if ranked.is_empty():
			var ok_lbl := Label.new()
			ok_lbl.text = Loc.t("No injuries detected", "Травм не зафиксировано")
			ok_lbl.add_theme_font_size_override("font_size", 11)
			ok_lbl.add_theme_color_override("font_color", Color(0.46, 0.88, 0.56))
			info.add_child(ok_lbl)
		else:
			for i in mini(4, ranked.size()):
				var v: float = float(ranked[i][0])
				var zk: String = str(ranked[i][1])
				var z_hb := HBoxContainer.new()
				z_hb.add_theme_constant_override("separation", 6)
				info.add_child(z_hb)
				var zl := Label.new()
				zl.text = "%s: %s" % [_zone_label(zk), _zone_diag(zk, v)]
				zl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				zl.add_theme_font_size_override("font_size", 10)
				zl.add_theme_color_override("font_color", _stroke_color(v, 0.95))
				z_hb.add_child(zl)
				var zp := Label.new()
				zp.text = "%d%%" % roundi(v * 100.0)
				zp.add_theme_font_size_override("font_size", 10)
				zp.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
				RixofUI.apply_mono(zp)
				z_hb.add_child(zp)

		if not saved.is_empty():
			var sl := Label.new()
			sl.name = "Saved"
			sl.text = Loc.t("Without the gear: ", "Без защиты было бы: ") + ", ".join(saved.slice(0, 3).map(func(z: Array) -> String:
				return "%s %d%%" % [_zone_label(z[1]).to_lower(), roundi(z[2] * 100.0)]))
			sl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			sl.add_theme_font_size_override("font_size", 10)
			sl.add_theme_color_override("font_color", COL_SAVED)
			info.add_child(sl)

		var causes := _format_causes(int(st.get("injury_causes", 0)))
		if not causes.is_empty():
			var cl := Label.new()
			cl.text = causes
			cl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			cl.add_theme_font_size_override("font_size", 10)
			cl.add_theme_color_override("font_color", Color(0.68, 0.74, 0.82))
			info.add_child(cl)

	# Auto-fit report panel height nicely for 1..3 occupants and clamp inside host HUD rect (respecting widget scale & safe-area!)
	var target_h := clampf(68.0 + float(_occupants.size()) * 164.0, 190.0, 440.0)
	var vp: Vector2 = _report_parent.size if (_report_parent != null and _report_parent.size.x > 64.0) else get_viewport_rect().size
	var panel_w := minf(316.0, maxf(240.0, vp.x - 24.0))
	var vis_size := size * scale
	var px := clampf(position.x, 8.0, maxf(8.0, vp.x - panel_w - 8.0))
	var py := position.y + vis_size.y + 8.0
	if py + target_h > vp.y - 12.0:
		py = clampf(position.y, 56.0, maxf(56.0, vp.y - target_h - 12.0))
		if position.x + vis_size.x + 12.0 + panel_w <= vp.x - 8.0:
			px = position.x + vis_size.x + 12.0
		elif position.x - 12.0 - panel_w >= 8.0:
			px = position.x - 12.0 - panel_w
	_report_panel.offset_left = px
	_report_panel.offset_top = py
	_report_panel.offset_right = px + panel_w
	_report_panel.offset_bottom = py + target_h


func _draw() -> void:
	var inj := {}
	var st := {}
	if not _occupants.is_empty():
		st = _occupants[clampi(_selected_idx, 0, _occupants.size() - 1)]
		inj = st.get("injury", {})

	var ui_f := RixofUI.ui_font()
	var ui_b := RixofUI.ui_bold_font()
	var mono_b := RixofUI.mono_bold_font()

	# Native matte RixofUI card (zero border — matching BrakeTempWidget, TyreTempWidget & GaugeCluster!)
	draw_style_box(RixofUI.cached_box(RixofUI.graphite(0.90), 16, 0, 0, 0, 0), Rect2(Vector2.ZERO, size))

	# Clean typographic header (left title, right semantic status — zero floating bottom pill!)
	var max_sev := _max_injury(inj)
	var meta := _severity_meta(max_sev, bool(st.get("ejected", false)))
	var pk_g := maxf(float(st.get("peak_g", 0.0)), maxf(float(st.get("head_peak_g", 0.0)), float(st.get("chest_peak_g", 0.0))))
	var status_txt: String = "OK" if max_sev < 0.08 else meta["short"]
	if pk_g >= 12.0 and max_sev >= 0.08:
		status_txt = "%dG" % roundi(pk_g)
	elif bool(st.get("airbag_cushioned", false)) and max_sev < 0.08:
		status_txt = "BAG"
	var status_col: Color = RixofUI.COL_TEXT_MUTED if max_sev < 0.08 else meta["color"]

	draw_string(ui_f, Vector2(11, 18), Loc.t("Dummy", "Манекен"), HORIZONTAL_ALIGNMENT_LEFT, size.x - 52, 10, RixofUI.COL_TEXT_MUTED)
	draw_string(mono_b if (pk_g >= 12.0 and max_sev >= 0.08) else ui_b, Vector2(size.x - 52, 18), status_txt, HORIZONTAL_ALIGNMENT_RIGHT, 41, 10, status_col)

	var top_pad := 25.0
	var bot_pad := 24.0 if _occupants.size() > 1 else 10.0
	var body_rect := Rect2(Vector2(10.0, top_pad), Vector2(size.x - 20.0, maxf(48.0, size.y - top_pad - bot_pad)))

	# Sleek minimalist anatomical silhouette inside the matte card
	draw_silhouette(self, body_rect, inj, true)

	# Compact matte seat switcher at bottom inside card when multiple occupants exist (zero borders!)
	if _occupants.size() > 1:
		var count := mini(_occupants.size(), 4)
		var pill_w := 18.0
		var gap := 4.0
		var total_w := float(count) * pill_w + float(count - 1) * gap
		var x0 := (size.x - total_w) * 0.5
		var y0 := size.y - 19.0
		for i in count:
			var occ: Dictionary = _occupants[i]
			var sel := (i == _selected_idx)
			var sev := _max_injury(occ.get("injury", {}))
			var bg := RixofUI.COL_ACCENT if sel else RixofUI.card(0.95)
			if not sel and sev >= 0.35:
				bg = _fill_color(sev)
			var r := Rect2(x0 + float(i) * (pill_w + gap), y0, pill_w, 13.0)
			draw_style_box(RixofUI.cached_box(bg, 4, 0, 0, 0, 0), r)
			var tag := _seat_short(occ, i)
			var tc := RixofUI.COL_TEXT_DARK if sel else RixofUI.COL_TEXT
			draw_string(ui_b, Vector2(r.position.x, r.position.y + 10.0), tag, HORIZONTAL_ALIGNMENT_CENTER, r.size.x, 8, tc)


func _draw_rounded_pill(r: Rect2, fill: Color, border: Color, radius: float) -> void:
	var sb := StyleBoxFlat.new()
	sb.bg_color = fill
	sb.border_color = border
	var bw := 1 if border.a > 0.01 else 0
	sb.set_border_width_all(bw)
	sb.set_corner_radius_all(int(round(radius)))
	draw_style_box(sb, r)


static func _fill_color(d: float) -> Color:
	if d < 0.06:
		return Color(0.06, 0.07, 0.09, 0.24)
	var yel := Color(1.0, 0.80, 0.20, 0.54)
	var org := Color(1.0, 0.48, 0.08, 0.74)
	var red := Color(0.94, 0.22, 0.20, 0.88)
	if d < 0.35:
		var t := (d - 0.06) / 0.29
		return Color(yel.r, yel.g, yel.b, lerpf(0.18, yel.a, t))
	if d < 0.68:
		return yel.lerp(org, (d - 0.35) / 0.33)
	return org.lerp(red, clampf((d - 0.68) / 0.32, 0.0, 1.0))


static func _stroke_color(d: float, base_alpha: float = 0.72) -> Color:
	var clean := Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, base_alpha)
	if d < 0.06:
		return clean
	var yel := Color(1.0, 0.84, 0.24, 0.94)
	var org := Color(1.0, 0.54, 0.12, 0.98)
	var red := Color(0.98, 0.26, 0.24, 1.0)
	if d < 0.35:
		return clean.lerp(yel, (d - 0.06) / 0.29)
	if d < 0.68:
		return yel.lerp(org, (d - 0.35) / 0.33)
	return org.lerp(red, clampf((d - 0.68) / 0.32, 0.0, 1.0))


static func _capsule_poly(a: Vector2, b: Vector2, r0: float, r1: float) -> PackedVector2Array:
	var d := b - a
	var l := maxf(0.001, d.length())
	var u := d / l
	var n := Vector2(-u.y, u.x)
	var pts := PackedVector2Array()
	const ARC := 6
	for i in ARC + 1:
		var ang := lerpf(-PI * 0.5, PI * 0.5, float(i) / float(ARC))
		pts.append(b + (u * cos(ang) + n * sin(ang)) * r1)
	for i in ARC + 1:
		var ang := lerpf(PI * 0.5, PI * 1.5, float(i) / float(ARC))
		pts.append(a + (u * cos(ang) + n * sin(ang)) * r0)
	return pts


static func _draw_zone_poly(c: CanvasItem, poly: PackedVector2Array, sev: float, lw: float) -> void:
	c.draw_colored_polygon(poly, _fill_color(sev))
	var closed := PackedVector2Array(poly)
	closed.append(poly[0])
	c.draw_polyline(closed, _stroke_color(sev, 0.74), lw, true)


func _draw_mini_body(c: CanvasItem, rect: Rect2, inj: Dictionary, detail: bool) -> void:
	draw_silhouette(c, rect, inj, detail)


static func draw_silhouette(c: CanvasItem, rect: Rect2, inj: Dictionary, detail: bool) -> void:
	var cx := rect.position.x + rect.size.x * 0.5
	var top := rect.position.y + 4.0
	var h := maxf(40.0, rect.size.y - 8.0)
	var s := minf(h, rect.size.x * 2.15)
	var lw := maxf(1.2, s * 0.0115)

	var p := func(nx: float, ny: float) -> Vector2:
		return Vector2(cx + nx * s * 0.44, top + ny * h)

	var v_head := clampf(float(inj.get("head", 0.0)), 0.0, 1.0)
	var v_neck := clampf(float(inj.get("neck", 0.0)), 0.0, 1.0)
	var v_chest := clampf(float(inj.get("chest", 0.0)), 0.0, 1.0)
	var v_pelvis := clampf(float(inj.get("pelvis", 0.0)), 0.0, 1.0)
	var v_arml := clampf(float(inj.get("arm_l", 0.0)), 0.0, 1.0)
	var v_armr := clampf(float(inj.get("arm_r", 0.0)), 0.0, 1.0)
	var v_legl := clampf(float(inj.get("leg_l", 0.0)), 0.0, 1.0)
	var v_legr := clampf(float(inj.get("leg_r", 0.0)), 0.0, 1.0)

	# Legs (anatomical thigh -> calf)
	_draw_zone_poly(c, _capsule_poly(p.call(-0.17, 0.56), p.call(-0.20, 0.94), s * 0.050, s * 0.032), v_legl, lw)
	_draw_zone_poly(c, _capsule_poly(p.call(0.17, 0.56), p.call(0.20, 0.94), s * 0.050, s * 0.032), v_legr, lw)

	# Arms (shoulder -> wrist, crisp anatomical clearance from torso)
	_draw_zone_poly(c, _capsule_poly(p.call(-0.37, 0.245), p.call(-0.48, 0.56), s * 0.036, s * 0.025), v_arml, lw)
	_draw_zone_poly(c, _capsule_poly(p.call(0.37, 0.245), p.call(0.48, 0.56), s * 0.036, s * 0.025), v_armr, lw)

	# Pelvis / hips
	var pelvis := PackedVector2Array([
		p.call(-0.22, 0.45), p.call(0.22, 0.45),
		p.call(0.26, 0.56), p.call(0.0, 0.60), p.call(-0.26, 0.56),
	])
	_draw_zone_poly(c, pelvis, v_pelvis, lw)

	# Chest / ribcage torso
	var chest := PackedVector2Array([
		p.call(-0.31, 0.21), p.call(0.31, 0.21),
		p.call(0.23, 0.45), p.call(-0.23, 0.45),
	])
	_draw_zone_poly(c, chest, v_chest, lw)

	# Neck
	var neck := PackedVector2Array([
		p.call(-0.08, 0.145), p.call(0.08, 0.145),
		p.call(0.10, 0.215), p.call(-0.10, 0.215),
	])
	_draw_zone_poly(c, neck, v_neck, lw)

	# Head
	var head_c: Vector2 = p.call(0.0, 0.075)
	var head_r: float = s * 0.076
	c.draw_circle(head_c, head_r, _fill_color(v_head))
	c.draw_arc(head_c, head_r, 0.0, TAU, 24, _stroke_color(v_head, 0.80), lw, true)

	# Minimalist spine & clavicle blueprint lines (like windshield seams on DamageDiagram!)
	if detail:
		var subtle := Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.24)
		c.draw_line(p.call(0.0, 0.23), p.call(0.0, 0.44), subtle, maxf(1.0, lw * 0.65), true)
		c.draw_line(p.call(-0.20, 0.26), p.call(0.20, 0.26), subtle, maxf(1.0, lw * 0.65), true)


static func _max_injury(inj: Dictionary) -> float:
	var m := 0.0
	for k in ZONES:
		m = maxf(m, clampf(float(inj.get(k, 0.0)), 0.0, 1.0))
	return m


static func _severity_meta(sev: float, ejected: bool) -> Dictionary:
	if sev >= 0.72 or (ejected and sev >= 0.55):
		return {"label": Loc.t("CRITICAL", "КРИТИЧНО"), "short": Loc.t("CRIT", "КРИТ"), "color": Color(0.98, 0.30, 0.26)}
	if sev >= 0.42:
		return {"label": Loc.t("FRACTURE", "ПЕРЕЛОМ"), "short": Loc.t("FRAC", "ПЕР."), "color": Color(1.0, 0.56, 0.16)}
	if sev >= 0.08:
		return {"label": Loc.t("BRUISED", "УШИБ"), "short": Loc.t("BRU", "УШИБ"), "color": Color(1.0, 0.84, 0.26)}
	return {"label": Loc.t("OK", "НОРМА"), "short": Loc.t("OK", "ОК"), "color": Color(0.46, 0.88, 0.56)}


static func _seat_short(st: Dictionary, idx: int) -> String:
	if bool(st.get("is_driver", false)) or int(st.get("seat_slot", idx)) == 0:
		return Loc.t("D", "В")
	if int(st.get("seat_slot", idx)) == 1:
		return Loc.t("P", "П")
	return str(idx + 1)


static func _seat_name(st: Dictionary) -> String:
	var lbl := str(st.get("seat_label", "")).strip_edges()
	var lo := lbl.to_lower()
	if lo == "driver" or bool(st.get("is_driver", false)):
		return Loc.t("Driver", "Водитель")
	if lo == "passenger":
		return Loc.t("Passenger", "Пассажир")
	if lo == "rear left":
		return Loc.t("Rear Left", "Задний лев.")
	if lo == "rear right":
		return Loc.t("Rear Right", "Задний прав.")
	if lo == "rear":
		return Loc.t("Rear", "Задний")
	return lbl if not lbl.is_empty() else Loc.t("Seat %d" % (int(st.get("seat_slot", 0)) + 1), "Место %d" % (int(st.get("seat_slot", 0)) + 1))


static func _zone_label(k: String) -> String:
	match k:
		"head": return Loc.t("Head", "Голова")
		"neck": return Loc.t("Neck", "Шея")
		"chest": return Loc.t("Chest", "Грудь")
		"pelvis": return Loc.t("Pelvis", "Таз")
		"arm_l": return Loc.t("L. Arm", "Л. рука")
		"arm_r": return Loc.t("R. Arm", "П. рука")
		"leg_l": return Loc.t("L. Leg", "Л. нога")
		"leg_r": return Loc.t("R. Leg", "П. нога")
	return k


static func _zone_diag(k: String, v: float) -> String:
	if k == "head":
		return Loc.t("TBI", "ЧМТ") if v >= 0.70 else (Loc.t("Concussion", "Сотрясение") if v >= 0.35 else Loc.t("Bruise", "Ушиб"))
	if k == "neck":
		return Loc.t("Fracture", "Перелом") if v >= 0.70 else (Loc.t("Whiplash", "Хлыст. травма") if v >= 0.35 else Loc.t("Strain", "Растяжение"))
	if k == "chest":
		return Loc.t("Rib fractures", "Перелом рёбер") if v >= 0.60 else (Loc.t("Contusion", "Сильный ушиб") if v >= 0.30 else Loc.t("Bruise", "Ушиб"))
	return Loc.t("Fracture", "Перелом") if v >= 0.55 else (Loc.t("Sprain", "Травма") if v >= 0.28 else Loc.t("Bruise", "Ушиб"))


static func _format_causes(mask: int) -> String:
	var out: Array[String] = []
	if mask & 1:
		out.append(Loc.t("Steering wheel", "Удар о руль"))
	if mask & 2:
		out.append(Loc.t("Airbag cushioned", "Смягчено подушкой"))
	if mask & 4:
		out.append(Loc.t("Seatbelt load", "Нагрузка ремнём"))
	if mask & 8:
		out.append(Loc.t("Cabin impact", "Удар о салон"))
	if mask & 16:
		out.append(Loc.t("Ejected", "Вылет из салона"))
	if mask & 32:
		out.append(Loc.t("Ground impact", "Удар о землю"))
	return " • ".join(out)
