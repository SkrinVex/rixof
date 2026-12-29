extends PanelContainer
## Traffic panel (top bar "ТРАФИК"): on / off, route source, density, speed, collisions, the
## player's recorded routes. Also owns the recording bar (top centre) and the "save route"
## card that appears when a recording is stopped.

var main: Node
var traffic: Node

var _btn_on: Button
var _lbl_status: Label
var _src_btns: Array[Button] = []
var _col_btns: Array[Button] = []
var _sl_density: HSlider
var _lbl_density: Label
var _sl_speed: HSlider
var _lbl_speed: Label
var _sl_zone: HSlider
var _lbl_zone: Label
var _zone_row: Control
var _btn_tracks: Button
var _btn_simplified: Button
var _btn_mods: Button
var _btn_lights: Button
var _routes_box: VBoxContainer
var _lbl_routes: Label
var _btn_record: Button
var _scroll: ScrollContainer

# Recording bar + save card (children of the HUD, not of this panel).
var rec_bar: PanelContainer
var _rec_lbl: Label
var save_card: PanelContainer
var _save_name: LineEdit
var _save_two_way: Button
var _save_loop: Button
var _save_err: Label
var _save_len: Label
var _two_way := true
var _loop := false
var _blink := 0.0

const COL_ON := Color(0.95, 0.55, 0.12, 1.0)   # accent (RixofUI maps it to the amber style)
const COL_ON_HI := Color(1.0, 0.62, 0.2, 1.0)
const COL_OFF := Color(0.16, 0.19, 0.25, 0.95)
const COL_OFF_HI := Color(0.23, 0.28, 0.36, 1.0)


func setup(m: Node, t: Node) -> void:
	main = m
	traffic = t
	name = "TrafficPanel"
	visible = false
	anchor_left = 1.0
	anchor_right = 1.0
	offset_right = -196.0
	offset_left = -196.0 - 400.0
	offset_top = 66.0
	offset_bottom = 66.0
	custom_minimum_size.x = 400.0
	RixofUI.style_panel(self, RixofUI.graphite(0.95), 18, 16, 14)

	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	add_child(_scroll)
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 7)
	_scroll.add_child(vb)

	var hdr := HBoxContainer.new()
	vb.add_child(hdr)
	var title := _label(Loc.t("TRAFFIC", "ТРАФИК"), 15, Color(0.95, 0.97, 1.0))
	hdr.add_child(title)
	hdr.add_child(_badge("BETA"))
	var sp := Control.new()
	sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hdr.add_child(sp)
	var bx := _button("X", Vector2(32, 28))
	bx.pressed.connect(func(): visible = false)
	hdr.add_child(bx)

	_btn_on = _button("", Vector2(0, 42))
	_btn_on.name = "TrafficToggle"
	_btn_on.pressed.connect(func():
		traffic.set_enabled(not traffic.enabled)
		refresh())
	vb.add_child(_btn_on)
	_lbl_status = _label("", 12, Color(0.75, 0.80, 0.88))
	_lbl_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	vb.add_child(_lbl_status)

	vb.add_child(_caption(Loc.t("ROUTES", "МАРШРУТЫ")))
	var src_row := HBoxContainer.new()
	src_row.add_theme_constant_override("separation", 6)
	vb.add_child(src_row)
	var src_names := [Loc.t("MINE", "МОИ"), Loc.t("AUTO", "АВТО"), Loc.t("BOTH", "ОБА")]
	for i in 3:
		var b := _button(src_names[i], Vector2(0, 36))
		b.name = "TrafficSrc%d" % i
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var k := i
		b.pressed.connect(func():
			traffic.set_source(k)
			refresh())
		src_row.add_child(b)
		_src_btns.append(b)
	var auto_hint := _label(Loc.t(
		"AUTO finds roads by their surface (asphalt, concrete). Beta: on some maps it misses roads or finds odd ones.",
		"АВТО ищет дороги по покрытию (асфальт, бетон). Бета: на некоторых картах может пропустить дорогу или найти лишнюю."), 11, Color(0.62, 0.68, 0.76))
	auto_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	auto_hint.custom_minimum_size.x = 360
	vb.add_child(auto_hint)
	_btn_tracks = _button("", Vector2(0, 32))
	_btn_tracks.name = "TrafficTracks"
	_btn_tracks.pressed.connect(func():
		traffic.set_include_tracks(not traffic.include_tracks)
		refresh())
	vb.add_child(_btn_tracks)

	_lbl_density = _caption("")
	vb.add_child(_lbl_density)
	_sl_density = _slider(1, traffic.max_cars(), 1)
	_sl_density.name = "TrafficDensity"
	_sl_density.value_changed.connect(func(v: float): _lbl_density.text = _density_text(int(v)))
	_sl_density.drag_ended.connect(func(_c: bool): traffic.set_density(int(_sl_density.value)))
	vb.add_child(_sl_density)

	_lbl_speed = _caption("")
	vb.add_child(_lbl_speed)
	_sl_speed = _slider(20, 130, 5)
	_sl_speed.name = "TrafficSpeed"
	_sl_speed.value_changed.connect(func(v: float): _lbl_speed.text = _speed_text(v))
	_sl_speed.drag_ended.connect(func(_c: bool): traffic.set_speed(_sl_speed.value))
	vb.add_child(_sl_speed)

	vb.add_child(_caption(Loc.t("COLLISIONS", "СТОЛКНОВЕНИЯ")))
	var col_row := HBoxContainer.new()
	col_row.add_theme_constant_override("separation", 6)
	vb.add_child(col_row)
	var col_names := [Loc.t("OFF", "ВЫКЛ"), Loc.t("NEAR ME", "РЯДОМ СО МНОЙ")]
	for i in 2:
		var b := _button(col_names[i], Vector2(0, 36))
		b.name = "TrafficCol%d" % i
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var k := i
		b.pressed.connect(func():
			traffic.set_collisions(k)
			refresh())
		col_row.add_child(b)
		_col_btns.append(b)
	var zb := VBoxContainer.new()
	_zone_row = zb
	vb.add_child(zb)
	_lbl_zone = _caption("")
	zb.add_child(_lbl_zone)
	_sl_zone = _slider(20, 200, 10)
	_sl_zone.name = "TrafficZone"
	_sl_zone.value_changed.connect(func(v: float): _lbl_zone.text = _zone_text(v))
	_sl_zone.drag_ended.connect(func(_c: bool): traffic.set_zone_radius(_sl_zone.value))
	zb.add_child(_sl_zone)
	var col_hint := _label(Loc.t(
		"Cars inside the zone can be hit and crash for real; outside it they pass through anything and cost nothing.",
		"В зоне машины можно задеть — авария будет настоящей; за зоной они проходят сквозь всё и ничего не стоят."), 11, Color(0.62, 0.68, 0.76))
	col_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	col_hint.custom_minimum_size.x = 360
	zb.add_child(col_hint)

	_btn_simplified = _button("", Vector2(0, 36))
	_btn_simplified.name = "TrafficSimplified"
	_btn_simplified.pressed.connect(func():
		traffic.set_simplified(not traffic.simplified)
		refresh())
	vb.add_child(_btn_simplified)
	var simp_hint := _label(Loc.t(
		"Official vehicles only. Strips interiors, tints windows, uses lightweight highway LODs and unlocks up to 24 cars. Full crash damage stays intact.",
		"Только для официальных автомобилей. Убирает салон, тонирует стёкла, включает лёгкие LOD-модели и открывает до 24 машин на трассе. Физика повреждений сохраняется."), 11, Color(0.62, 0.68, 0.76))
	simp_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	simp_hint.custom_minimum_size.x = 360
	vb.add_child(simp_hint)
	_btn_mods = _button("", Vector2(0, 32))
	_btn_mods.name = "TrafficMods"
	_btn_mods.pressed.connect(func():
		traffic.set_use_mods(not traffic.use_mods)
		refresh())
	vb.add_child(_btn_mods)
	_btn_lights = _button("", Vector2(0, 32))
	_btn_lights.name = "TrafficHeadlights"
	_btn_lights.pressed.connect(func():
		traffic.set_headlights(not traffic.headlights)
		refresh())
	vb.add_child(_btn_lights)
	var lights_hint := _label(Loc.t(
		"Lamps glow on every car; only the nearest 2 (phone) or 4 (PC) light up the road.",
		"Фары светятся у всех машин, а дорогу освещают только 2 ближайшие (телефон) или 4 (ПК)."), 11, Color(0.62, 0.68, 0.76))
	lights_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lights_hint.custom_minimum_size.x = 360
	vb.add_child(lights_hint)

	_lbl_routes = _caption("")
	vb.add_child(_lbl_routes)
	_btn_record = _button(Loc.t("● RECORD A ROUTE", "● ЗАПИСАТЬ МАРШРУТ"), Vector2(0, 40))
	_btn_record.name = "TrafficRecord"
	_btn_record.pressed.connect(func():
		if traffic.recording:
			_stop_recording()
		else:
			traffic.start_recording()
			visible = false)
	vb.add_child(_btn_record)
	var rec_hint := _label(Loc.t(
		"Drive the route, then press STOP. For two-way traffic drive along the middle of the road.",
		"Проедьте маршрут и нажмите СТОП. Для двустороннего движения езжайте по середине дороги."), 11, Color(0.62, 0.68, 0.76))
	rec_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rec_hint.custom_minimum_size.x = 360
	vb.add_child(rec_hint)
	_routes_box = VBoxContainer.new()
	_routes_box.add_theme_constant_override("separation", 5)
	vb.add_child(_routes_box)

	_build_rec_bar()
	_build_save_card()
	traffic.routes_changed.connect(refresh)
	traffic.recording_changed.connect(_on_recording_changed)
	traffic.recording_interrupted.connect(_show_recording_card.bind(true))


func open() -> void:
	visible = true
	refresh()
	_fit.call_deferred()


func _fit() -> void:
	var vp_h := get_viewport_rect().size.y
	var content_h: float = (_scroll.get_child(0) as Control).get_combined_minimum_size().y
	_scroll.custom_minimum_size = Vector2(376, minf(content_h, maxf(240.0, vp_h - 170.0)))
	reset_size()
	offset_right = -196.0
	offset_left = offset_right - custom_minimum_size.x


func refresh() -> void:
	if _btn_on == null:
		return
	_btn_on.text = Loc.t("TRAFFIC: ON", "ТРАФИК: ВКЛ") if traffic.enabled else Loc.t("TRAFFIC: OFF", "ТРАФИК: ВЫКЛ")
	_tint(_btn_on, traffic.enabled)
	for i in _src_btns.size():
		_tint(_src_btns[i], traffic.source == i)
	for i in _col_btns.size():
		_tint(_col_btns[i], traffic.collisions == i)
	_zone_row.visible = traffic.collisions == traffic.COL_NEAR
	_btn_tracks.visible = traffic.source != traffic.SRC_MINE
	_btn_tracks.text = Loc.t("AUTO: DIRT ROADS TOO: ", "АВТО: ГРУНТОВКИ ТОЖЕ: ") + (Loc.t("YES", "ДА") if traffic.include_tracks else Loc.t("NO", "НЕТ"))
	_tint(_btn_tracks, traffic.include_tracks)
	if _btn_simplified != null:
		_btn_simplified.text = Loc.t("SIMPLIFIED TRAFFIC: ", "УПРОЩЁННЫЙ ТРАФИК: ") + (Loc.t("ON", "ВКЛ") if traffic.simplified else Loc.t("OFF", "ВЫКЛ"))
		_tint(_btn_simplified, traffic.simplified)
	_btn_mods.disabled = traffic.simplified
	_btn_mods.text = (Loc.t("CARS FROM MODS: OFFICIAL ONLY", "МАШИНЫ ИЗ МОДОВ: ТОЛЬКО ОФИЦ.") if traffic.simplified
		else Loc.t("CARS FROM MODS: ", "МАШИНЫ ИЗ МОДОВ: ") + (Loc.t("YES", "ДА") if traffic.use_mods else Loc.t("NO", "НЕТ")))
	_tint(_btn_mods, traffic.use_mods and not traffic.simplified)
	_btn_lights.text = Loc.t("HEADLIGHTS AT NIGHT: ", "ФАРЫ В ТЕМНОТЕ: ") + (Loc.t("ON", "ВКЛ") if traffic.headlights else Loc.t("OFF", "ВЫКЛ"))
	_tint(_btn_lights, traffic.headlights)
	_sl_density.max_value = traffic.max_cars()
	_sl_density.set_value_no_signal(traffic.density)
	_lbl_density.text = _density_text(traffic.density)
	_sl_speed.set_value_no_signal(traffic.speed_kmh)
	_lbl_speed.text = _speed_text(traffic.speed_kmh)
	_sl_zone.set_value_no_signal(traffic.zone_radius)
	_lbl_zone.text = _zone_text(traffic.zone_radius)
	_btn_record.text = Loc.t("■ STOP RECORDING", "■ ОСТАНОВИТЬ ЗАПИСЬ") if traffic.recording else Loc.t("● RECORD A ROUTE", "● ЗАПИСАТЬ МАРШРУТ")
	_refresh_status()
	_refresh_routes()


func _refresh_status() -> void:
	var parts: Array = []
	if traffic.enabled:
		parts.append(Loc.t("Cars: %d", "Машин: %d") % traffic.car_count())
	if traffic.source != traffic.SRC_MINE:
		if traffic.is_busy():
			parts.append(Loc.t("searching for roads…", "поиск дорог…"))
		elif traffic.enabled:
			parts.append(Loc.t("auto roads: %d", "авто-дорог: %d") % traffic.auto_road_count())
	var st: String = traffic.status_text()
	if not st.is_empty():
		parts.append(st)
	_lbl_status.text = "  ·  ".join(parts)
	_lbl_status.visible = not parts.is_empty()


func _refresh_routes() -> void:
	for ch in _routes_box.get_children():
		ch.queue_free()
	var rs: Array = traffic.routes()
	_lbl_routes.text = Loc.t("MY ROUTES ON THIS MAP (%d)", "МОИ МАРШРУТЫ НА ЭТОЙ КАРТЕ (%d)") % rs.size()
	for i in rs.size():
		var r: Dictionary = rs[i]
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 5)
		_routes_box.add_child(row)
		var on := bool(r.get("enabled", true))
		var b_on := _button("✓" if on else "–", Vector2(36, 34))
		_tint(b_on, on)
		var k := i
		b_on.pressed.connect(func(): traffic.set_route_enabled(k, not on))
		row.add_child(b_on)
		var len_m := float(r.get("length", 0.0))
		var lbl := _label("%s  ·  %s%s" % [str(r.get("name", "?")), _fmt_len(len_m), Loc.t(", loop", ", кольцо") if bool(r.get("loop", false)) else ""], 13, Color(0.92, 0.94, 0.98) if on else Color(0.6, 0.64, 0.7))
		lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		lbl.clip_text = true
		row.add_child(lbl)
		var two := bool(r.get("two_way", true))
		var b_two := _button("⇄" if two else "→", Vector2(40, 34))
		b_two.tooltip_text = Loc.t("Two-way / one-way", "В обе стороны / в одну")
		b_two.pressed.connect(func(): traffic.set_route_two_way(k, not two))
		row.add_child(b_two)
		var b_del := _button("✕", Vector2(36, 34))
		b_del.pressed.connect(func(): _confirm_delete(k, str(r.get("name", ""))))
		row.add_child(b_del)
	if rs.is_empty():
		var l := _label(Loc.t("No routes yet.", "Маршрутов пока нет."), 12, Color(0.6, 0.64, 0.7))
		_routes_box.add_child(l)
	if visible:
		_fit.call_deferred()


func _confirm_delete(i: int, nm: String) -> void:
	var dlg = main.show_modal(Loc.t("Delete route?", "Удалить маршрут?"), Vector2(560, 216), "trash")
	var route := Label.new()
	route.text = nm
	route.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	route.add_theme_font_size_override("font_size", 19)
	dlg.body.add_child(route)
	dlg.actions(Loc.t("Delete", "Удалить"), true)
	dlg.confirmed.connect(traffic.delete_route.bind(i))


func _process(delta: float) -> void:
	if rec_bar != null and rec_bar.visible:
		_blink += delta
		_rec_lbl.text = "%s  %s" % ["●" if fmod(_blink, 1.0) < 0.6 else "○", Loc.t("RECORDING  ", "ЗАПИСЬ  ") + _fmt_len(traffic.rec_length)]
	if visible and Engine.get_process_frames() % 30 == 0:
		_refresh_status()


# ------------------------------------------------------------------------------- recording UI

func _build_rec_bar() -> void:
	rec_bar = PanelContainer.new()
	rec_bar.name = "TrafficRecBar"
	rec_bar.visible = false
	rec_bar.anchor_left = 0.5
	rec_bar.anchor_right = 0.5
	rec_bar.offset_top = 72.0
	rec_bar.grow_horizontal = Control.GROW_DIRECTION_BOTH
	main._style_panel(rec_bar, Color(0.10, 0.06, 0.07, 0.94), Color(0.85, 0.25, 0.25, 0.9), 10, 12, 8, 2)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 10)
	rec_bar.add_child(hb)
	_rec_lbl = _label("", 15, Color(1.0, 0.55, 0.52))
	_rec_lbl.custom_minimum_size.x = 190
	hb.add_child(_rec_lbl)
	var stop := _button(Loc.t("■ STOP", "■ СТОП"), Vector2(96, 38))
	stop.name = "TrafficRecStop"
	stop.pressed.connect(_stop_recording)
	hb.add_child(stop)
	main.hud_root.add_child(rec_bar)


func _build_save_card() -> void:
	save_card = PanelContainer.new()
	save_card.name = "TrafficSaveCard"
	save_card.visible = false
	save_card.set_anchors_preset(Control.PRESET_CENTER)
	save_card.grow_horizontal = Control.GROW_DIRECTION_BOTH
	save_card.grow_vertical = Control.GROW_DIRECTION_BOTH
	main._style_panel(save_card, Color(0.07, 0.09, 0.13, 0.97), Color(0.30, 0.38, 0.48, 0.85), 14, 16, 14, 1)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 9)
	vb.custom_minimum_size.x = 420
	save_card.add_child(vb)
	vb.add_child(_label(Loc.t("SAVE THE ROUTE", "СОХРАНИТЬ МАРШРУТ"), 17, Color(0.95, 0.97, 1.0)))
	_save_len = _label("", 13, Color(0.75, 0.80, 0.88))
	vb.add_child(_save_len)
	_save_name = LineEdit.new()
	RixofUI.style_input(_save_name)
	_save_name.name = "TrafficSaveName"
	_save_name.custom_minimum_size = Vector2(0, 40)
	_save_name.max_length = 40
	_save_name.placeholder_text = Loc.t("Route name", "Название маршрута")
	_save_name.add_theme_font_size_override("font_size", 15)
	vb.add_child(_save_name)
	_save_two_way = _button("", Vector2(0, 38))
	_save_two_way.name = "TrafficSaveTwoWay"
	_save_two_way.pressed.connect(func():
		_two_way = not _two_way
		_sync_save_card())
	vb.add_child(_save_two_way)
	_save_loop = _button("", Vector2(0, 38))
	_save_loop.name = "TrafficSaveLoop"
	_save_loop.pressed.connect(func():
		_loop = not _loop
		_sync_save_card())
	vb.add_child(_save_loop)
	_save_err = _label("", 12, Color(1.0, 0.55, 0.45))
	_save_err.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_save_err.visible = false
	vb.add_child(_save_err)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	vb.add_child(row)
	var b_save := _button(Loc.t("SAVE", "СОХРАНИТЬ"), Vector2(0, 44))
	b_save.name = "TrafficSaveOk"
	b_save.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	main._style_button(b_save, COL_ON, COL_ON_HI, 6, 4, 2)
	b_save.pressed.connect(_save)
	row.add_child(b_save)
	var b_more := _button(Loc.t("CONTINUE", "ДОПИСАТЬ"), Vector2(0, 44))
	b_more.name = "TrafficSaveContinue"
	b_more.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b_more.pressed.connect(func():
		save_card.visible = false
		traffic.resume_recording())
	row.add_child(b_more)
	var b_drop := _button(Loc.t("DISCARD", "УДАЛИТЬ"), Vector2(0, 44))
	b_drop.name = "TrafficSaveDiscard"
	b_drop.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b_drop.pressed.connect(func():
		save_card.visible = false
		traffic.cancel_recording())
	row.add_child(b_drop)
	main.hud_root.add_child(save_card)


func _stop_recording() -> void:
	traffic.stop_recording()
	_show_recording_card()


func _show_recording_card(interrupted := false) -> void:
	if _save_name.text.is_empty():
		_two_way = true
		_loop = traffic.recording_loop_possible()
		_save_name.text = Loc.t("Route %d", "Маршрут %d") % (traffic.routes().size() + 1)
	elif not traffic.recording_loop_possible():
		_loop = false
	_save_err.visible = interrupted
	if interrupted:
		_save_err.text = Loc.t("Recording stopped after a jump. Return to the last point to continue.",
			"После перемещения запись остановлена. Чтобы продолжить, вернитесь к концу маршрута.")
	_sync_save_card()
	visible = false
	save_card.visible = true
	save_card.move_to_front()
	save_card.reset_size()


func _sync_save_card() -> void:
	_save_len.text = Loc.t("Length: %s", "Длина: %s") % _fmt_len(traffic.rec_length)
	_save_two_way.text = Loc.t("TRAFFIC BOTH WAYS: ", "ДВИЖЕНИЕ В ОБЕ СТОРОНЫ: ") + (Loc.t("YES", "ДА") if _two_way else Loc.t("NO", "НЕТ"))
	_tint(_save_two_way, _two_way)
	var can_loop: bool = traffic.recording_loop_possible()
	_save_loop.disabled = not can_loop
	_save_loop.text = Loc.t("CLOSE INTO A LOOP: ", "ЗАМКНУТЬ В КОЛЬЦО: ") + ((Loc.t("YES", "ДА") if _loop else Loc.t("NO", "НЕТ")) if can_loop else Loc.t("end is far from start", "конец далеко от начала"))
	_tint(_save_loop, _loop and can_loop)


func _save() -> void:
	var err: String = traffic.save_recording(_save_name.text, _two_way, _loop)
	if not err.is_empty():
		_save_err.text = err
		_save_err.visible = true
		save_card.reset_size()
		return
	save_card.visible = false
	main._show_hud_toast(Loc.t("Route saved", "Маршрут сохранён") + (Loc.t(" — traffic will use it", " — трафик поедет по нему") if traffic.enabled else Loc.t(" — switch traffic on to use it", " — включите трафик")))
	refresh()


func _on_recording_changed() -> void:
	if traffic.rec_points.size() <= 1:
		_save_name.clear()
	if traffic.recording or traffic.rec_points.is_empty():
		save_card.visible = false
	rec_bar.visible = traffic.recording
	if rec_bar.visible:
		rec_bar.move_to_front()
		rec_bar.reset_size()
		rec_bar.offset_left = -rec_bar.size.x * 0.5
		rec_bar.offset_right = rec_bar.size.x * 0.5
	main._refresh_quick_traffic_btn()
	if visible:
		refresh()


# ------------------------------------------------------------------------------- helpers

func _density_text(n: int) -> String:
	return Loc.t("CARS: %d", "МАШИН: %d") % n


func _speed_text(v: float) -> String:
	return Loc.t("SPEED: %d km/h", "СКОРОСТЬ: %d км/ч") % int(round(v))


func _zone_text(v: float) -> String:
	return Loc.t("ZONE: %d m", "ЗОНА: %d м") % int(round(v))


static func _fmt_len(m: float) -> String:
	if m >= 1000.0:
		return Loc.t("%.1f km", "%.1f км") % (m / 1000.0)
	return Loc.t("%d m", "%d м") % int(round(m))


func _tint(b: Button, on: bool) -> void:
	RixofUI.style_pill_tab(b, on, 12, 10, 6)


func _badge(t: String) -> PanelContainer:
	var pill := PanelContainer.new()
	pill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	pill.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	pill.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_ACCENT, 8, 7, 7, 2, 2))
	var l := Label.new()
	l.text = t
	l.add_theme_font_size_override("font_size", 10)
	l.add_theme_color_override("font_color", RixofUI.COL_TEXT_DARK)
	RixofUI.apply_mono(l, true)
	pill.add_child(l)
	return pill


func _caption(t: String) -> Label:
	return _label(t, 12, RixofUI.COL_TEXT_MUTED)


func _slider(lo: float, hi: float, step: float) -> HSlider:
	var s := HSlider.new()
	s.min_value = lo
	s.max_value = hi
	s.step = step
	s.custom_minimum_size = Vector2(0, 28)
	s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	RixofUI.style_slider(s)
	return s


func _label(t: String, fs: int, col: Color) -> Label:
	var l := Label.new()
	l.text = t
	l.add_theme_font_size_override("font_size", fs)
	l.add_theme_color_override("font_color", col)
	return l


func _button(t: String, min_size: Vector2) -> Button:
	var b := Button.new()
	b.text = t
	b.custom_minimum_size = min_size
	b.add_theme_font_size_override("font_size", 14)
	RixofUI.style_button(b, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 10, 6)
	b.focus_mode = Control.FOCUS_NONE
	return b
