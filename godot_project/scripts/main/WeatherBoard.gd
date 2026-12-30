extends VBoxContainer
## The weather at a glance: a card per kind of weather, sliders to mix one's own, the wind as a compass, season, time and ground.
## Everything applies at once. Shown in the panel beside the game (WeatherPanel.gd) and as a window over the menus.

const CARDS := 5                 # in a row
const SEND := {"rain": ["RAIN", "ДОЖДЬ"], "snow": ["SNOW", "СНЕГ"], "fog": ["FOG", "ТУМАН"], "clouds": ["CLOUDS", "ОБЛАКА"], "thunder": ["THUNDER", "ГРОЗА"], "wind": ["WIND", "ВЕТЕР"]}
const COL_RAIN := Color(0.42, 0.72, 1.0)
const COL_CLOUD := Color(0.80, 0.85, 0.92)

var main: Main
var weather: Weather
var wide := false
var _cards := {}
var _rows := {}
var _btns := {}
var _compass: Compass
var _hour: HSlider
var _hour_text: Label
var _temp: HSlider
var _temp_text: Label
var _state: Label
var _host_lock_lbl: Label
var _syncing := false


func setup(game: Main, two_columns: bool) -> void:
	main = game
	weather = game.weather
	wide = two_columns
	name = "WeatherBoard"
	add_theme_constant_override("separation", 10 if wide else 6)
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var left: Control = self
	var right: Control = self
	if wide:
		var columns := HBoxContainer.new()
		columns.add_theme_constant_override("separation", 26)
		add_child(columns)
		left = VBoxContainer.new()
		right = VBoxContainer.new()
		for c: Control in [left, right]:
			c.add_theme_constant_override("separation", 10)
			c.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			columns.add_child(c)

	var grid := GridContainer.new()
	grid.name = "Cards"
	grid.columns = CARDS
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 6)
	_host_lock_lbl = _label(Loc.t("Weather & time are controlled by the room host", "Погодой и временем управляет хост комнаты"), 12, RixofUI.accent_text())
	_host_lock_lbl.name = "HostLockNote"
	_host_lock_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_host_lock_lbl.visible = false
	left.add_child(_host_lock_lbl)
	left.add_child(grid)
	for p: Dictionary in Weather.PRESETS:
		var b := Button.new()
		b.name = "Card_" + str(p.id)
		b.custom_minimum_size = Vector2(0, 78 if wide else 70)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.focus_mode = Control.FOCUS_ALL if wide else Control.FOCUS_NONE
		b.tooltip_text = Loc.t(p.en, p.ru).capitalize()
		b.pressed.connect(func() -> void: weather.preset(p.id))
		var icon := Icon.new()
		icon.kind = p.id
		icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
		b.add_child(icon)
		icon.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		icon.offset_bottom = -20
		var l := _label(Loc.t(p.en, p.ru), 10, RixofUI.COL_TEXT)
		l.name = "Text"
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		l.clip_text = true
		l.mouse_filter = Control.MOUSE_FILTER_IGNORE
		b.add_child(l)
		l.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
		l.offset_top = -21
		l.offset_bottom = -5
		grid.add_child(b)
		_cards[p.id] = b

	for key: String in ["rain", "snow", "fog", "clouds", "thunder"]:
		right.add_child(_slider(key, 0.0, 1.0, 0.05))

	# Wind: how hard and where to
	var wind := HBoxContainer.new()
	wind.add_theme_constant_override("separation", 10)
	right.add_child(wind)
	wind.add_child(_slider("wind", 0.0, 1.0, 0.05))
	_compass = Compass.new()
	_compass.name = "Compass"
	_compass.main = main
	_compass.custom_minimum_size = Vector2(58, 58) if wide else Vector2(50, 50)
	_compass.tooltip_text = Loc.t("Where the wind blows, seen from the camera. Drag the arrow.", "Куда дует ветер, если смотреть от камеры. Поверните стрелку.")
	wind.add_child(_compass)

	# Air temperature (-35 .. +35 C): drives realistic winter cold starts & exhaust condensation
	var temp_row := HBoxContainer.new()
	temp_row.name = "Row_temp"
	temp_row.add_theme_constant_override("separation", 10)
	temp_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.add_child(temp_row)
	temp_row.add_child(_caption(Loc.t("AIR TEMP", "ВОЗДУХ")))
	_temp = _bar(Weather.MIN_TEMP_C, Weather.MAX_TEMP_C, 1.0)
	_temp.name = "AirTemp"
	_temp.value_changed.connect(func(v: float) -> void:
		if not _syncing:
			weather.set_temp_c(v)
			_update_temp_label(v))
	temp_row.add_child(_temp)
	_temp_text = _value()
	temp_row.add_child(_temp_text)

	var time := HBoxContainer.new()
	time.add_theme_constant_override("separation", 10)
	left.add_child(time)
	time.add_child(_caption(Loc.t("TIME", "ВРЕМЯ")))
	_hour = _bar(0.0, 23.75, 0.25)
	_hour.name = "Hour"
	_hour.value_changed.connect(func(v: float) -> void:
		if not _syncing:
			if main.is_mp_guest_time_locked():
				refresh()
				return
			main.set_time_hours(v, false)
			_hour_text.text = main.LIGHTING.format_clock(main.time_hours))
	_hour.drag_ended.connect(func(_c: bool) -> void:
		if not main.is_mp_guest_time_locked():
			main.set_time_hours(_hour.value, true, true, false))
	time.add_child(_hour)
	_hour_text = _value()
	time.add_child(_hour_text)

	var season := HBoxContainer.new()
	season.add_theme_constant_override("separation", 6)
	left.add_child(season)
	season.add_child(_button("Summer", func() -> void: main.set_winter_mode(false)))
	season.add_child(_button("Winter", func() -> void: main.set_winter_mode(true)))
	season.add_child(_button("Changing", func() -> void: weather.set_changing(not weather.changing)))

	var ground := HBoxContainer.new()
	ground.add_theme_constant_override("separation", 6)
	left.add_child(ground)
	ground.add_child(_button("Soak", func() -> void: weather.soak(true)))
	ground.add_child(_button("Dry", func() -> void: weather.soak(false)))
	_state = _label("", 12, RixofUI.COL_TEXT_MUTED)
	_state.name = "State"
	_state.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_state.custom_minimum_size = Vector2(200, 34)
	left.add_child(_state)
	weather.changed.connect(refresh)
	refresh()


func _process(_delta: float) -> void:
	if is_visible_in_tree() and Engine.get_process_frames() % 20 == 0:
		_show_state()


func refresh() -> void:
	_syncing = true
	var locked := main.is_mp_guest_time_locked()
	if _host_lock_lbl != null:
		_host_lock_lbl.visible = locked
	var at := weather.preset_id()
	for id: String in _cards:
		var on: bool = id == at
		var b: Button = _cards[id]
		b.disabled = locked
		if on:
			RixofUI.style_accent_button(b, 12, 6, 6)
		else:
			RixofUI.style_button(b, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 6, 6)
		(b.get_node("Text") as Label).add_theme_color_override("font_color", RixofUI.COL_TEXT_DARK if on else RixofUI.COL_TEXT)
		for ch in b.get_children():
			if ch is Icon:
				ch.lit = on
				ch.queue_redraw()
	for key: String in _rows:
		_rows[key].bar.value = _asked(key)
		_rows[key].bar.editable = not locked
		_rows[key].text.text = _reading(key)
	_compass.heading = weather.goal.heading
	_compass.strength = weather.goal.wind
	_compass.queue_redraw()
	_hour.value = main.time_hours
	_hour.editable = not locked
	_hour_text.text = main.LIGHTING.format_clock(main.time_hours)
	if _temp != null:
		_temp.value = weather.temp_c
		_temp.editable = not locked
		_update_temp_label(weather.temp_c)
	_btns.Summer.text = Loc.t("SUMMER", "ЛЕТО")
	_btns.Winter.text = Loc.t("WINTER", "ЗИМА")
	_btns.Changing.text = Loc.t("CHANGES BY ITSELF", "МЕНЯЕТСЯ САМА")
	_btns.Soak.text = Loc.t("ICE NOW", "СРАЗУ ЛЁД") if main.winter_mode else Loc.t("WET NOW", "СРАЗУ МОКРО")
	_btns.Dry.text = Loc.t("NO ICE", "УБРАТЬ ЛЁД") if main.winter_mode else Loc.t("DRY NOW", "СРАЗУ СУХО")
	for pair: Array in [["Summer", not main.winter_mode], ["Winter", main.winter_mode], ["Changing", weather.changing], ["Soak", false], ["Dry", false]]:
		_btns[pair[0]].disabled = locked
		if pair[1]:
			RixofUI.style_accent_button(_btns[pair[0]], 12, 10, 6)
		else:
			RixofUI.style_button(_btns[pair[0]], RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 10, 6)
	_syncing = false
	_show_state()


## What the slider stands at. The winter's snow is kept for the next winter, in summer there is none.
func _asked(key: String) -> float:
	return 0.0 if key == "snow" and not main.winter_mode else float(weather.goal[key])


func _reading(key: String) -> String:
	var v := _asked(key)
	if key == "wind":
		return "%d %s" % [roundi(v * Weather.MAX_WIND), Loc.t("m/s", "м/с")]
	return "%d%%" % roundi(v * 100.0) if v > 0.0 else Loc.t("no", "нет")


func _update_temp_label(v: float) -> void:
	if _temp_text == null:
		return
	var iv := roundi(v)
	_temp_text.text = ("%+d°C" % iv) if iv != 0 else "0°C"
	var col := Color(0.56, 0.84, 1.0) if iv <= -5 else (Color(0.74, 0.90, 1.0) if iv <= 0 else (Color(1.0, 0.72, 0.42) if iv >= 25 else RixofUI.COL_TEXT_MUTED))
	_temp_text.add_theme_color_override("font_color", col)


## What the road is like now and what to expect of it.
func _show_state() -> void:
	var t := ""
	if main.winter_mode:
		t = Loc.t("Snow on the ground.", "На земле снег.")
		if weather.ice > 0.03:
			t = Loc.t("Ice in patches: %d%%. Rain on snow freezes, new snow covers it.", "Местами лёд: %d%%. Дождь по снегу замерзает, новый снег его засыпает.") % roundi(weather.ice * 100.0)
		elif weather.now.rain > 0.0:
			t = Loc.t("The rain is freezing on the road.", "Дождь замерзает на дороге.")
	elif weather.wet > 0.02:
		t = Loc.t("The road is wet: %d%%, puddles: %d%%.", "Дорога мокрая: %d%%, лужи: %d%%.") % [roundi(weather.wet * 100.0), roundi(weather.puddles * 100.0)]
		if weather.now.rain > 0.0:
			t += " " + Loc.t("The rain washes the mud off the cars.", "Дождь смывает грязь с машин.")
	else:
		t = Loc.t("The road is dry.", "Дорога сухая.")
	var tc := roundi(weather.now_temp_c)
	if tc <= -15:
		t += " " + Loc.t("Severe frost (%d°C): heavy cold start.", "Сильный мороз (%d°C): тяжёлый холодный запуск.") % tc
	elif tc <= 0:
		t += " " + Loc.t("Freezing (%d°C): cold start takes longer.", "Мороз (%d°C): холодный запуск дольше обычного.") % tc
	if _state.text != t:
		_state.text = t


# -------------------------------------------------------------------------------------------------------- pieces

func _slider(key: String, lo: float, hi: float, step: float) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.name = "Row_" + key
	row.add_theme_constant_override("separation", 10)
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(_caption(Loc.t(SEND[key][0], SEND[key][1])))
	var bar := _bar(lo, hi, step)
	bar.name = "Bar"
	bar.value_changed.connect(func(v: float) -> void:
		if not _syncing:
			weather.ask(key, v))
	row.add_child(bar)
	var text := _value()
	row.add_child(text)
	_rows[key] = {"bar": bar, "text": text}
	return row


func _bar(lo: float, hi: float, step: float) -> HSlider:
	var s := HSlider.new()
	s.min_value = lo
	s.max_value = hi
	s.step = step
	s.custom_minimum_size = Vector2(0, 34 if wide else 29)
	s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	s.focus_mode = Control.FOCUS_ALL if wide else Control.FOCUS_NONE
	s.add_theme_stylebox_override("slider", RixofUI.box(Color(1, 1, 1, 0.13), 2, 0, 0, 3, 3))
	s.add_theme_stylebox_override("grabber_area", RixofUI.box(RixofUI.COL_ACCENT, 2, 0, 0, 3, 3))
	s.add_theme_stylebox_override("grabber_area_highlight", RixofUI.box(RixofUI.COL_ACCENT_HOVER, 2, 0, 0, 3, 3))
	return s


func _caption(t: String) -> Label:
	var l := _label(t, 12, RixofUI.COL_TEXT)
	l.custom_minimum_size.x = 66
	return l


func _value() -> Label:
	var l := _label("", 12, RixofUI.COL_TEXT_MUTED)
	l.custom_minimum_size.x = 52
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	RixofUI.apply_mono(l)
	return l


func _label(t: String, fs: int, col: Color) -> Label:
	var l := Label.new()
	l.text = t
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.add_theme_font_size_override("font_size", fs)
	l.add_theme_color_override("font_color", col)
	return l


func _button(id: String, done: Callable) -> Button:
	var b := Button.new()
	b.name = id
	b.custom_minimum_size = Vector2(0, 38 if wide else 35)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.clip_text = true
	b.focus_mode = Control.FOCUS_ALL if wide else Control.FOCUS_NONE
	b.add_theme_font_size_override("font_size", 12)
	b.pressed.connect(func() -> void:
		done.call()
		refresh())
	_btns[id] = b
	return b


## The arrow points where the wind blows, as the camera sees it: up = away from the viewer.
class Compass extends Control:
	var main: Main
	var heading := 0.0
	var strength := 0.0
	var _view := INF

	func _camera_turn() -> float:
		if main == null or main.camera == null:
			return 0.0
		var f: Vector3 = -main.camera.global_basis.z
		return atan2(f.z, f.x)

	func _process(_d: float) -> void:
		var v := _camera_turn()
		if is_visible_in_tree() and absf(angle_difference(v, _view)) > 0.02:
			_view = v
			queue_redraw()

	func _gui_input(e: InputEvent) -> void:
		if main != null and main.is_mp_guest_time_locked():
			return
		if e is InputEventMouseButton and e.button_index == MOUSE_BUTTON_LEFT and e.pressed or e is InputEventMouseMotion and e.button_mask & MOUSE_BUTTON_MASK_LEFT:
			var d: Vector2 = e.position - size * 0.5
			if d.length() > 4.0:
				main.weather.ask("heading", d.angle() + PI * 0.5 + _camera_turn())
			accept_event()

	func _draw() -> void:
		var c := size * 0.5
		var r := minf(c.x, c.y) - 2.0
		draw_circle(c, r, RixofUI.COL_ASPHALT, true, -1.0, true)
		draw_arc(c, r, 0.0, TAU, 40, Color(1, 1, 1, 0.22), 1.5, true)
		for k in 8:
			var a := k * TAU / 8.0
			draw_line(c + Vector2.from_angle(a) * (r - (6.0 if k % 2 == 0 else 3.5)), c + Vector2.from_angle(a) * (r - 1.0), Color(1, 1, 1, 0.35), 1.5, true)
		var way := Vector2.from_angle(heading - _camera_turn() - PI * 0.5)
		var side := way.orthogonal()
		var ink := RixofUI.COL_ACCENT if strength > 0.0 else RixofUI.COL_TEXT_MUTED
		draw_line(c - way * r * 0.55, c + way * r * 0.30, ink, 3.0, true)
		draw_colored_polygon(PackedVector2Array([c + way * r * 0.78, c + way * r * 0.18 + side * r * 0.30, c + way * r * 0.18 - side * r * 0.30]), ink)


## One kind of weather, drawn.
class Icon extends Control:
	var kind := ""
	var lit := false

	func _cloud(c: Vector2, s: float, ink: Color) -> void:
		for k: Array in [[-0.62, 0.10, 0.40], [-0.08, -0.22, 0.56], [0.55, 0.06, 0.44]]:
			draw_circle(c + Vector2(k[0], k[1]) * s, k[2] * s, ink, true, -1.0, true)
		draw_rect(Rect2(c + Vector2(-0.66, 0.10) * s, Vector2(1.26, 0.40) * s), ink)

	func _sun(c: Vector2, r: float, ink: Color) -> void:
		draw_circle(c, r, ink, true, -1.0, true)
		for k in 8:
			var a := Vector2.from_angle(k * TAU / 8.0)
			draw_line(c + a * r * 1.4, c + a * r * 1.95, ink, 2.2, true)

	func _flake(c: Vector2, r: float, ink: Color) -> void:
		for k in 3:
			var a := Vector2.from_angle(k * PI / 3.0 + 0.5)
			draw_line(c - a * r, c + a * r, ink, 1.5, true)

	func _draw() -> void:
		var c := size * 0.5 + Vector2(0, 2)
		var dark := RixofUI.COL_TEXT_DARK
		var cloud := dark if lit else COL_CLOUD
		var grey := dark if lit else Color(0.56, 0.61, 0.69)
		var sun := dark if lit else RixofUI.COL_ACCENT
		var rain := dark if lit else COL_RAIN
		var white := dark if lit else Color(0.95, 0.97, 1.0)
		match kind:
			"clear":
				_sun(c, 10.0, sun)
			"cloudy":
				_sun(c + Vector2(7, -7), 7.0, sun)
				_cloud(c + Vector2(-3, 4), 15.0, cloud)
			"overcast":
				_cloud(c + Vector2(7, -5), 12.0, grey)
				_cloud(c + Vector2(-3, 3), 16.0, cloud)
			"fog":
				_cloud(c + Vector2(0, -7), 14.0, cloud)
				for k in 3:
					var w: float = [19.0, 15.0, 11.0][k]
					draw_line(c + Vector2(-w, 6 + 5 * k), c + Vector2(w, 6 + 5 * k), grey, 2.2, true)
			"drizzle", "rain", "downpour":
				_cloud(c + Vector2(0, -7), 15.0, grey if kind == "downpour" else cloud)
				var n: int = {"drizzle": 3, "rain": 4, "downpour": 6}[kind]
				var long: float = {"drizzle": 4.0, "rain": 8.0, "downpour": 11.0}[kind]
				for k in n:
					var at := c + Vector2(-10.0 + 20.0 * k / (n - 1), 5.0 + 3.0 * (k % 2))
					draw_line(at, at + Vector2(-0.35, 1.0) * long, rain, 2.0, true)
			"storm":
				_cloud(c + Vector2(0, -7), 16.0, grey)
				draw_colored_polygon(PackedVector2Array([c + Vector2(3, 1), c + Vector2(-6, 11), c + Vector2(-1, 11), c + Vector2(-4, 20), c + Vector2(7, 8), c + Vector2(1.5, 8)]), sun)
				for x: float in [-12.0, 10.0]:
					draw_line(c + Vector2(x, 5), c + Vector2(x - 3, 13), rain, 2.0, true)
			"snowfall":
				_cloud(c + Vector2(0, -7), 15.0, cloud)
				for k: Vector2 in [Vector2(-10, 8), Vector2(0, 14), Vector2(10, 8)]:
					_flake(c + k, 4.0, white)
			"blizzard":
				for k in 3:
					var y := -10.0 + 9.0 * k
					var w: float = [13.0, 18.0, 10.0][k]
					draw_polyline(PackedVector2Array([c + Vector2(-18, y), c + Vector2(-6, y - 2), c + Vector2(4, y + 1.5), c + Vector2(w, y)]), cloud, 2.2, true)
				for k: Vector2 in [Vector2(-12, 16), Vector2(0, 17), Vector2(12, 14), Vector2(16, -13), Vector2(17, 4)]:
					_flake(c + k, 3.4, white)
