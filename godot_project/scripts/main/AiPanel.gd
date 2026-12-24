extends PanelContainer
## Orders for the player's other cars (radial menu: VEHICLE - AI): which car, what it does, whom it minds,
## how fast, how close, in what manner. Everything applies at once.

const Mode := preload("res://scripts/main/VehicleAI.gd").Mode
const WIDTH := 400.0
const COL_ON := Color(0.95, 0.55, 0.12, 1.0)
const COL_ON_HI := Color(1.0, 0.62, 0.2, 1.0)
const COL_OFF := Color(0.16, 0.19, 0.25, 0.95)
const COL_OFF_HI := Color(0.23, 0.28, 0.36, 1.0)

var main: Main
var brain: Node
var _car := 0                   # uid of the chosen car
var _scroll: ScrollContainer
var _list: VBoxContainer
var _status: Label
var _speed_label: Label
var _dist_label: Label
var _shown := ""


func setup(game: Main, ai: Node) -> void:
	main = game
	brain = ai
	name = "AiPanel"
	visible = false
	anchor_left = 1.0
	anchor_right = 1.0
	offset_top = 66.0
	offset_bottom = 66.0
	custom_minimum_size.x = WIDTH
	main._style_panel(self, Color(0.07, 0.09, 0.13, 0.95), Color(0.24, 0.30, 0.38, 0.72), 12, 12, 10, 1)
	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	add_child(_scroll)
	_list = VBoxContainer.new()
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_theme_constant_override("separation", 7)
	_scroll.add_child(_list)


func open() -> void:
	visible = true
	refresh()


func _process(_delta: float) -> void:
	if not visible or Engine.get_process_frames() % 15 != 0:
		return
	if _signature() != _shown:
		refresh()
	elif _status != null and _chosen() >= 0:
		_status.text = brain.status(_chosen())


## Changes when cars come and go, the player changes seats, or an order is given elsewhere.
func _signature() -> String:
	var parts := PackedStringArray([str(main.sim_node.get_active_vehicle_index()), str(_car)])
	for i: int in brain.own_cars():
		var o: Dictionary = brain.order(i)
		parts.append("%d:%d:%d" % [brain.uid(i), o.get("mode", 0), o.get("target", 0)])
	var i := _chosen()
	if i >= 0 and int(brain.order(i).get("mode", 0)) == Mode.TOW:
		parts.append(str(_roped(i)))
	return "|".join(parts)


func _chosen() -> int:
	for i: int in brain.own_cars():
		if brain.uid(i) == _car:
			return i
	return -1


func _roped(i: int) -> bool:
	return not brain.rope_between(i, brain._target_of(i, brain.order(i))).is_empty()


static func car_name(main: Main, i: int) -> String:
	var entry: Dictionary = main.vehicle_slots[i].get("entry", {})
	var path := str(entry.get("path", "?"))
	var text := path.get_file().get_basename()
	for family: Dictionary in main.VEHICLE_CATALOG:
		for config: Dictionary in family.get("configs", []):
			if str(config.get("path", "")) == path:
				var make := str(family.get("label", text))
				var kind := str(config.get("label", ""))
				text = kind if kind.get_slice(" ", 0) == make.get_slice(" ", 0) else "%s  %s" % [make, kind]
	return "%d. %s" % [i + 1, text]


func refresh() -> void:
	for ch in _list.get_children():
		_list.remove_child(ch)
		ch.queue_free()
	_status = null
	var cars: PackedInt32Array = brain.own_cars()
	var active: int = main.sim_node.get_active_vehicle_index()

	var head := HBoxContainer.new()
	_list.add_child(head)
	var title := _label(Loc.t("CARS DRIVEN BY AI", "МАШИНЫ ПОД УПРАВЛЕНИЕМ ИИ"), 15, Color(0.95, 0.97, 1.0))
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(title)
	var close := _button("X", Vector2(32, 28))
	close.name = "AiClose"
	close.pressed.connect(func(): visible = false)
	head.add_child(close)

	if main.mp_client != null and main.mp_client.in_room:
		_list.add_child(_hint(Loc.t("Not available in multiplayer.", "В мультиплеере недоступно.")))
		_finish()
		return
	if cars.size() < 2:
		_list.add_child(_hint(Loc.t("Add a second car first: GARAGE, pick a car, ADD. Then give it an order here.",
			"Сначала добавьте вторую машину: ГАРАЖ, выберите машину, ДОБАВИТЬ. Потом дайте ей приказ здесь.")))
		_finish()
		return
	if _chosen() < 0 or _chosen() == active and brain.order(active).is_empty() and main.camera_mode != Main.View.FREE:
		for i in cars:
			if i != active:
				_car = brain.uid(i)
				break

	_list.add_child(_caption(Loc.t("CAR", "МАШИНА")))
	for i in cars:
		var b := _button(car_name(main, i) + (Loc.t("  (you)", "  (вы)") if i == active else ""), Vector2(0, 34))
		b.name = "AiCar%d" % i
		b.clip_text = true
		var id: int = brain.uid(i)
		_tint(b, id == _car)
		b.pressed.connect(func():
			_car = id
			refresh())
		_list.add_child(b)
	var me := _chosen()
	var o: Dictionary = brain.order(me)
	var mode := int(o.get("mode", Mode.OFF))

	_list.add_child(_caption(Loc.t("ORDER", "ПРИКАЗ")))
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 6)
	_list.add_child(grid)
	for it: Array in [[Mode.FOLLOW, Loc.t("FOLLOW", "СЛЕДОВАТЬ")], [Mode.CHASE, Loc.t("CHASE", "ПОГОНЯ")],
			[Mode.FLEE, Loc.t("FLEE", "УБЕГАТЬ")], [Mode.TOW, Loc.t("ON THE ROPE", "НА ТРОСЕ")]]:
		var b := _button(it[1], Vector2(0, 40))
		b.name = "AiMode%d" % it[0]
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_tint(b, mode == it[0])
		b.pressed.connect(func():
			brain.give(_chosen(), it[0], int(brain.order(_chosen()).get("target", 0)))
			refresh())
		grid.add_child(b)
	var halt := _button(Loc.t("STOP", "СТОЯТЬ"), Vector2(0, 36))
	halt.name = "AiStop"
	_tint(halt, mode == Mode.OFF)
	halt.pressed.connect(func():
		brain.stop(_chosen())
		refresh())
	_list.add_child(halt)
	_status = _hint(brain.status(me))
	_status.add_theme_color_override("font_color", Color(0.85, 0.89, 0.95))
	_list.add_child(_status)
	if mode != Mode.OFF:
		_settings(me, o, mode, cars)
	_finish()


func _settings(me: int, o: Dictionary, mode: int, cars: PackedInt32Array) -> void:
	_list.add_child(_hint({
		Mode.FOLLOW: Loc.t("Drives along your track and keeps its distance.", "Едет по вашему следу и держит дистанцию."),
		Mode.CHASE: Loc.t("Catches up and cuts corners. With a distance of 0 it rams.", "Догоняет и срезает углы. При дистанции 0 таранит."),
		Mode.FLEE: Loc.t("Runs away over open ground and roads, and waits when you fall behind.", "Убегает по дорогам и открытым местам и ждёт, если вы отстали."),
		Mode.TOW: Loc.t("Hook the rope and drive: it steers along your track and keeps the rope from going slack.",
			"Зацепите трос и езжайте: машина рулит по вашему следу и не даёт тросу провиснуть."),
	}[mode]))
	if mode == Mode.TOW:
		var on := _roped(me)
		var rope := _button(Loc.t("UNHOOK THE ROPE", "ОТЦЕПИТЬ ТРОС") if on else Loc.t("HOOK THE ROPE", "ЗАЦЕПИТЬ ТРОС"), Vector2(0, 40))
		rope.name = "AiRope"
		_tint(rope, on)
		rope.pressed.connect(_toggle_rope)
		_list.add_child(rope)
		var help := _button(Loc.t("HELPS WITH ITS ENGINE: ", "ПОМОГАЕТ ДВИГАТЕЛЕМ: ") + (Loc.t("YES", "ДА") if o.help else Loc.t("NO", "НЕТ")), Vector2(0, 36))
		help.name = "AiHelp"
		_tint(help, o.help)
		help.pressed.connect(func():
			brain.set_option(_chosen(), "help", not bool(brain.order(_chosen()).help))
			refresh())
		_list.add_child(help)

	if mode != Mode.TOW or bool(o.help):
		_speed_label = _caption("")
		_list.add_child(_speed_label)
		var top := 60.0 if mode == Mode.TOW else 200.0
		_list.add_child(_slider("AiSpeed", 5, top, 5, float(o.speed), func(v: float):
			_speed_label.text = Loc.t("TOP SPEED: %d km/h", "СКОРОСТЬ ДО: %d км/ч") % int(v)
			brain.set_option(_chosen(), "speed", v)))
	if mode != Mode.TOW:
		_dist_label = _caption("")
		_list.add_child(_dist_label)
		_list.add_child(_slider("AiDist", 0 if mode == Mode.CHASE else 2 if mode == Mode.FOLLOW else 5, 100, 1, float(o.dist), func(v: float):
			_dist_label.text = _dist_text(mode, int(v))
			brain.set_option(_chosen(), "dist", v)))
		_list.add_child(_caption(Loc.t("DRIVING", "МАНЕРА ЕЗДЫ")))
		var names := [Loc.t("CALM", "СПОКОЙНО"), Loc.t("NORMAL", "ОБЫЧНО"), Loc.t("SHARP", "РЕЗКО")]
		_list.add_child(_row(names, int(o.manner), "AiManner", func(k: int): brain.set_option(_chosen(), "manner", k)))

	if cars.size() > 2:
		_list.add_child(_caption(Loc.t("WHOM", "ЗА КЕМ") if mode != Mode.FLEE else Loc.t("FROM WHOM", "ОТ КОГО")))
		var pick := OptionButton.new()
		pick.name = "AiTarget"
		pick.focus_mode = Control.FOCUS_NONE
		pick.custom_minimum_size.y = 36
		pick.fit_to_longest_item = false
		pick.clip_text = true
		pick.add_item(Loc.t("The car I drive", "Машина, в которой я"))
		pick.set_item_metadata(0, 0)
		for i in cars:
			if i != me:
				pick.add_item(car_name(main, i))
				pick.set_item_metadata(pick.item_count - 1, brain.uid(i))
				if brain.uid(i) == int(o.target):
					pick.select(pick.item_count - 1)
		pick.item_selected.connect(func(k: int):
			brain.set_option(_chosen(), "target", pick.get_item_metadata(k)))
		_list.add_child(pick)


func _dist_text(mode: int, v: int) -> String:
	if mode == Mode.FLEE:
		return Loc.t("STAYS WITHIN: %d m", "ОТРЫВ НЕ БОЛЬШЕ: %d м") % v
	if v == 0:
		return Loc.t("DISTANCE: 0 (RAMS)", "ДИСТАНЦИЯ: 0 (ТАРАН)")
	return Loc.t("DISTANCE: %d m", "ДИСТАНЦИЯ: %d м") % v


## The game's quick rope takes the nearest vehicle, so it is undone if that is not the chosen one.
func _toggle_rope() -> void:
	var me := _chosen()
	var sim: RoRSimulationNode = main.sim_node
	if me < 0:
		return
	var old := {}
	if _roped(me):
		old = brain.rope_between(me, brain._target_of(me, brain.order(me)))
		sim.remove_tether(int(old.id))
	else:
		var before := {}
		for r: Dictionary in sim.get_active_tethers():
			before[int(r.id)] = true
		var had := before.size()
		sim.toggle_quick_tow_rope()
		if not _roped(me):
			for r: Dictionary in sim.get_active_tethers():
				if not before.has(int(r.id)):
					sim.remove_tether(int(r.id))
			main._show_hud_toast(Loc.t("The old rope is off. Press again.", "Старый трос снят. Нажмите ещё раз.") if had > 0 else
				Loc.t("Come closer: this car must be the nearest one", "Подъедьте ближе: эта машина должна быть ближайшей"))
	refresh()


func _finish() -> void:
	_shown = _signature()
	_fit.call_deferred()


func _fit() -> void:
	var tall := _list.get_combined_minimum_size().y
	_scroll.custom_minimum_size = Vector2(WIDTH - 24.0, minf(tall, maxf(200.0, get_viewport_rect().size.y - 190.0)))
	reset_size()
	offset_right = main.vehicle_panel.offset_right
	offset_left = offset_right - WIDTH


# ------------------------------------------------------------------------------- pieces

func _row(names: Array, chosen: int, id: String, done: Callable) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	for k in names.size():
		var b := _button(names[k], Vector2(0, 36))
		b.name = "%s%d" % [id, k]
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_tint(b, k == chosen)
		b.pressed.connect(func():
			done.call(k)
			refresh())
		row.add_child(b)
	return row


func _slider(id: String, lo: float, hi: float, step: float, value: float, done: Callable) -> HSlider:
	var s := HSlider.new()
	s.name = id
	s.min_value = lo
	s.max_value = hi
	s.step = step
	s.custom_minimum_size = Vector2(0, 28)
	s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	s.focus_mode = Control.FOCUS_NONE
	s.value = value
	s.value_changed.connect(done)
	done.call(s.value)
	return s


func _tint(b: Button, on: bool) -> void:
	main._style_button(b, COL_ON if on else COL_OFF, COL_ON_HI if on else COL_OFF_HI, 6, 4, 2)


func _caption(t: String) -> Label:
	return _label(t, 12, Color(0.70, 0.76, 0.84))


func _hint(t: String) -> Label:
	var l := _label(t, 12, Color(0.62, 0.68, 0.76))
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.custom_minimum_size.x = WIDTH - 40.0
	return l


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
	main._style_button(b, COL_OFF, COL_OFF_HI, 6, 4, 2)
	b.focus_mode = Control.FOCUS_NONE
	return b
