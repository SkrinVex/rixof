extends RefCounted
## Local, read-only viewer for the local scene. Keep the world in PAUSED:
## the player always resumes at the live instant, even after seeking backwards.

const Glyph := preload("res://scripts/RixofGlyph.gd")
const Flight := preload("res://scripts/main/ReplayFlight.gd")
var flight: Flight
var _quit_on_back := true
const ReplayAudio := preload("res://scripts/main/ReplayAudio.gd")
var audio: ReplayAudio
const SPEEDS := [1.0, 0.5, 0.25, 0.1]
var main: Main
var enabled := true
const LENGTHS := Vector2i(15, 300) # seconds
var length := 15:
	set(value):
		length = clampi(value, LENGTHS.x, LENGTHS.y)
		main.sim_node.set_replay_length(length)
var active := false
var playing := false
var free := false
var capturing := false
var speed_index := 0
var duration := 0.0
var cursor := 0.0
var layer: Control
var entry: Button
var record: Button
var timeline: HSlider
var play_button: Button
var speed_button: Button
var orbit_button: Button
var views_button: Button
var view := {}      # a view of Cameras.views() instead of orbit and free camera; stays chosen while its person is away
var cockpit := {}   # the cabin camera of the followed vehicle at this moment
var _people: Array = []
var _start_look := Vector2.ZERO
var _start_ids := [] # cockpit_index, _dummy_cam_id
var free_button: Button
var hide_button: Button
var focus_button: Button
var ui_hidden := false
var _mouse_mode := Input.MOUSE_MODE_VISIBLE
var _tap_origin := Vector2.ZERO
var _tap_pending := false
var _blasts: Array[Dictionary] = []
var effects: ReplayEffects                  # smoke, dust, skid marks...; written while driving
var _effects_view: Node3D = null            # and drawn again here
var _drawn_from := Transform3D.IDENTITY     # the camera they face
var _sounds: Array[Dictionary] = []
var _clip_start := 0.0
var _generation := -1
var _focus := -1
var _shown := PackedInt32Array()
var _slot_visibility: Array[bool] = []
var clock: Label
var telemetry: Label
var hint: Label
var _center := Vector3.ZERO
var _rotation := Vector2.ZERO
var _distance := 7.0
var _start_camera := Transform3D.IDENTITY
var _start_fov := 70.0
var _start_mode: Main.View
var _start_hour := 0.0
var _hidden: Array[Node3D] = []
var _fingers := {}
var _notice_time := 0.0
var _sample_time := 0.05


func _init(owner: Main) -> void:
	main = owner
	effects = ReplayEffects.new(owner)


func length_text() -> String:
	@warning_ignore("integer_division")
	return Loc.t("%d s", "%d с") % length if length < 60 else Loc.t("%d:%02d min", "%d:%02d мин") % [length / 60, length % 60]


func _stamp(t: float) -> String:
	return "%05.2f" % t if duration < 60.0 else "%d:%04.1f" % [int(t / 60.0), fmod(t, 60.0)]


func _online() -> bool:
	return main.mp_client != null and main.mp_client.in_room


func setup() -> void:
	main.tire_effects.log = effects
	var menu := main.pause_panel.get_node("VBox") as VBoxContainer
	var row := HBoxContainer.new()
	row.name = "InstantReplay"
	menu.add_child(row)
	menu.move_child(row, menu.get_node("BtnResume").get_index() + 1)
	entry = _button(row, "", open)
	entry.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	entry.add_theme_font_size_override("font_size", 15)
	entry.custom_minimum_size.y = 50
	Glyph.attach(entry, "replay")
	row.add_theme_constant_override("separation", 8)
	record = Button.new()
	record.toggle_mode = true
	record.custom_minimum_size.x = 158
	record.add_theme_font_size_override("font_size", 14)
	record.alignment = HORIZONTAL_ALIGNMENT_RIGHT
	RixofUI.style_button(record)
	Glyph.attach(record, "record", RixofUI.COL_ACCENT, 10)
	record.toggled.connect(_toggle_recording)
	row.add_child(record)
	refresh()


func state_changed() -> void:
	if main.app_state == Main.AppState.MENU or _online():
		main.sim_node.set_replay_recording(false)
	elif main.app_state == Main.AppState.PLAYING:
		main.sim_node.set_replay_recording(enabled)
	if main.app_state == Main.AppState.PAUSED:
		refresh()


func _toggle_recording(on: bool) -> void:
	enabled = on
	main.sim_node.set_replay_recording(enabled and not _online())
	if not enabled:
		_blasts.clear()
		_sounds.clear()
	main._save_persistent_settings()
	refresh()


func refresh() -> void:
	if entry == null or main.app_state != Main.AppState.PAUSED:
		return
	entry.get_parent().visible = not _online()
	record.text = Loc.t("RECORD  ON", "ЗАПИСЬ  ВКЛ") if enabled else Loc.t("RECORD  OFF", "ЗАПИСЬ  ВЫКЛ")
	record.tooltip_text = Loc.t("Keeps the last %s in RAM (Settings, Gameplay). Turning off clears the clip.",
		"Хранит последние %s в памяти (Настройки, Игра). Отключение стирает повтор.") % length_text()
	record.set_pressed_no_signal(enabled)
	record.get_node("Glyph").queue_redraw()
	var info: Dictionary = main.sim_node.get_replay_info()
	entry.disabled = not enabled or info.frames < 2
	entry.text = Loc.t("REPLAY", "ПОВТОР")
	if not entry.disabled:
		entry.text += Loc.t("  ·  %.1f s", "  ·  %.1f с") % info.duration
	elif enabled:
		entry.text += Loc.t("  ·  NO DATA", "  ·  НЕТ ДАННЫХ")


func _button(parent: Control, text: String, action: Callable, accent := false) -> Button:
	var btn := Button.new()
	btn.text = text
	btn.custom_minimum_size = Vector2(58, 46)
	btn.add_theme_font_size_override("font_size", 16)
	if accent:
		RixofUI.style_accent_button(btn, 12)
	else:
		RixofUI.style_button(btn, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 12)
	btn.pressed.connect(action)
	parent.add_child(btn)
	return btn


func _label(parent: Control, color: Color, font_size := 16) -> Label:
	var lbl := Label.new()
	RixofUI.apply_mono(lbl, true)
	lbl.add_theme_color_override("font_color", color)
	lbl.add_theme_font_size_override("font_size", font_size)
	parent.add_child(lbl)
	return lbl


func _bar(top: bool) -> VBoxContainer:
	var panel := PanelContainer.new()
	layer.add_child(panel)
	panel.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE if top else Control.PRESET_BOTTOM_WIDE)
	panel.grow_vertical = Control.GROW_DIRECTION_END if top else Control.GROW_DIRECTION_BEGIN
	panel.offset_left = 48
	panel.offset_right = -48
	panel.offset_top = 18 if top else -18
	panel.offset_bottom = panel.offset_top
	RixofUI.style_panel(panel, RixofUI.graphite(0.94), 18, 16, 10)
	var box := VBoxContainer.new()
	panel.add_child(box)
	return box


func _build() -> void:
	layer = Control.new()
	layer.name = "ReplayViewer"
	layer.theme = RixofUI.get_theme()
	main.pause_panel.get_parent().add_child(layer)
	layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	layer.gui_input.connect(_camera_input)
	flight = Flight.new()
	flight.setup(layer)
	var header := HBoxContainer.new()
	header.add_theme_constant_override("separation", 14)
	_bar(true).add_child(header)
	_label(header, RixofUI.COL_ACCENT, 19).text = Loc.t("REPLAY", "ПОВТОР")
	telemetry = _label(header, Color.WHITE)
	telemetry.clip_text = true
	telemetry.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	telemetry.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	focus_button = _button(header, "", _next_vehicle)
	focus_button.tooltip_text = Loc.t("Follow next vehicle (V)", "Следующая машина (V)")
	hide_button = _button(header, Loc.t("HIDE UI", "СКРЫТЬ"), toggle_ui)
	hide_button.tooltip_text = Loc.t("Double tap, click or press H", "Вернуть панели — двойное касание, клик или H")
	_button(header, Loc.t("PHOTO", "ФОТО"), _photo)
	_button(header, Loc.t("EXIT", "ВЫЙТИ"), close)
	var footer := _bar(false)
	timeline = HSlider.new()
	RixofUI.style_slider(timeline)
	timeline.step = 0.001
	timeline.custom_minimum_size.y = 36
	timeline.value_changed.connect(seek)
	timeline.drag_started.connect(_pause)
	footer.add_child(timeline)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	footer.add_child(row)
	_button(row, Loc.t("−1 s", "−1 с"), func(): seek(cursor - 1.0))
	play_button = _button(row, "", toggle, true)
	play_button.custom_minimum_size.x = 115
	_button(row, Loc.t("+1 s", "+1 с"), func(): seek(cursor + 1.0))
	speed_button = _button(row, "1×", _change_speed)
	speed_button.custom_minimum_size.x = 84
	clock = _label(row, Color.WHITE, 18)
	clock.custom_minimum_size.x = 162
	clock.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint = _label(row, Color("b4c3d5"), 13)
	hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hint.clip_text = true
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var cameras := HBoxContainer.new()
	cameras.add_theme_constant_override("separation", 3)
	row.add_child(cameras)
	orbit_button = _button(cameras, Loc.t("ORBIT", "ОРБИТА"), _select_camera.bind(false))
	free_button = _button(cameras, Loc.t("FREE CAMERA", "СВОБОДНАЯ"), _select_camera.bind(true))
	views_button = _button(cameras, "", _open_views)
	for btn in [orbit_button, free_button, views_button]:
		btn.custom_minimum_size.x = 116


func _hide(node: Node3D) -> void:
	if is_instance_valid(node) and node.visible:
		_hidden.append(node)
		node.hide()


func _event_time() -> float:
	if not enabled or active or _online():
		return -1.0
	var info: Dictionary = main.sim_node.get_replay_info()
	if not info.enabled:
		return -1.0
	if _generation != info.generation:
		_blasts.clear()
		_sounds.clear()
		_generation = info.generation
	return info.clock


func record_sound(kind: StringName, actor: int, value := 1.0, position := Vector3.ZERO) -> void:
	if actor < 0 or actor >= main.vehicle_slots.size():
		return
	var time := _event_time()
	if time < 0:
		return
	# A slot can be reindexed after deleting another vehicle. Keep only the visual ID.
	while _sounds.size() >= 128 * length / LENGTHS.x:
		_sounds.pop_front()
	_sounds.append({"time": time, "kind": kind, "value": value,
		"position": position, "id": main.vehicle_slots[actor].root.get_instance_id()})


func record_blast(pos: Vector3, burst: bool) -> void:
	var time := _event_time()
	if time < 0:
		return
	while not _blasts.is_empty() and (_blasts.size() >= 48 or time - _blasts[0].time > length + 3.0):
		_blasts.pop_front()
	_blasts.append({"time": time, "pos": pos, "state": main.tire_effects.burst_state() if burst else {},
		"age": -1.0, "flash": {}, "particles": null})


func _render_blasts(previous: float) -> void:
	for blast in _blasts:
		var age: float = _clip_start + cursor - blast.time
		if playing and previous <= blast.time - _clip_start and blast.time - _clip_start < cursor:
			audio.blast(SPEEDS[speed_index])
		var show_flash := age >= 0 and age < 0.48
		if show_flash and blast.flash.is_empty():
			blast.flash = main._make_blast(blast.pos)
		if not blast.flash.is_empty():
			blast.flash.node.visible = show_flash
			if show_flash:
				main._pose_blast(blast.flash, age / 0.48)
		if blast.state.is_empty():
			continue
		if age < 0 or age > 3.0:
			if blast.particles != null:
				blast.particles.hide()
			blast.age = -1.0
			continue
		if blast.particles == null:
			blast.particles = preload("res://scripts/TireEffects.gd").new()
			main.effects_root.add_child(blast.particles)
			blast.particles.set_smoke_quality(main.tire_effects.smoke_quality)
		blast.particles.show()
		blast.particles.seek_burst(blast.state, age, blast.age)
		blast.age = age


func _close_blasts() -> void:
	for blast in _blasts:
		if not blast.flash.is_empty():
			blast.flash.node.queue_free()
			blast.flash = {}
		if blast.particles != null:
			blast.particles.queue_free()
			blast.particles = null
		blast.age = -1.0


func open() -> void:
	if active or _online() or not enabled or main.app_state != Main.AppState.PAUSED:
		return
	var info: Dictionary = main.sim_node.get_replay_info()
	var index: int = main.sim_node.get_active_vehicle_index()
	if info.frames < 2 or index < 0 or index >= main.vehicle_slots.size():
		return
	active = true
	_quit_on_back = main.get_tree().quit_on_go_back
	main.get_tree().quit_on_go_back = false
	audio = ReplayAudio.new()
	audio.setup(main)
	free = false
	view = {}
	duration = info.duration
	_clip_start = info.clock - duration
	if info.generation != _generation:
		_blasts.clear()
		_sounds.clear()
	audio.bind_events(_sounds, _clip_start)
	for blast in main.active_blasts:
		_hide(blast.node)
	_sample_time = 1.0 / info.rate
	speed_index = 0
	_notice_time = 0
	_start_camera = main.camera.global_transform
	_start_fov = main.camera.fov
	_start_mode = main.camera_mode
	_start_hour = main.time_hours
	_start_look = Vector2(main.cam_orbit_yaw, main.cam_orbit_pitch)
	_start_ids = [main.cockpit_index, main._dummy_cam_id]
	main.camera_mode = Main.View.ORBIT
	main.camera.fov = 60.0
	_focus = index
	_center = main.sim_node.get_vehicle_position()
	for slot in main.vehicle_slots:
		_slot_visibility.append(slot.root.visible)
	if main.traffic != null:
		main.traffic.begin_replay()
	main._update_vehicle_lod_visibility()
	main.pause_panel.hide()
	main.get_viewport().gui_release_focus()
	_hide(main.tire_effects)
	main.map_places.hush()
	_effects_view = preload("res://scripts/TireEffects.gd").new()
	main.effects_root.add_child(_effects_view)
	_effects_view.set_skid_quality(main.tire_effects.skid_quality)
	_effects_view.set_smoke_quality(main.tire_effects.smoke_quality)
	_effects_view.set_tracks_lifetime_idx(main.tire_effects.tracks_lifetime_idx)
	_build()
	timeline.max_value = duration
	_distance = clampf(_start_camera.origin.distance_to(main.sim_node.get_vehicle_position()), 5.5, 25.0)
	_rotation = Vector2(-0.25, _start_camera.basis.get_euler().y)
	_camera_labels()
	_set_playing(true)
	_render(0.0)


func close() -> void:
	if not active:
		return
	if ui_hidden:
		toggle_ui()
	active = false
	main.get_tree().quit_on_go_back = _quit_on_back
	reset_input()
	audio.finish()
	audio = null
	playing = false
	layer.hide()
	layer.queue_free()
	for node in _hidden:
		if is_instance_valid(node):
			node.show()
	_hidden.clear()
	_close_blasts()
	_effects_view.queue_free()
	_effects_view = null
	main.sim_node.end_replay_view()
	_show_hour(_start_hour)
	main._winter.restore_live_snow()
	main._mud.restore_live()
	main.weather.restore_live()
	main._glass.restore_live()
	main.occupants.settle()
	main.cameras.close()
	main.camera_mode = _start_mode
	main.cam_orbit_yaw = _start_look.x
	main.cam_orbit_pitch = _start_look.y
	main.cockpit_index = _start_ids[0]
	main._dummy_cam_id = _start_ids[1]
	main.camera.fov = _start_fov
	main.camera.global_transform = _start_camera
	main._update_vehicle_lod_visibility()
	main._update_all_vehicle_visuals()
	main._update_tether_and_grab_visuals()
	if main.traffic != null:
		main.traffic.end_replay()
	for i in mini(_slot_visibility.size(), main.vehicle_slots.size()):
		main.vehicle_slots[i].root.visible = _slot_visibility[i]
	_slot_visibility.clear()
	main.pause_panel.show()
	refresh()
	if main.using_gamepad_hud:
		entry.grab_focus()


func rate() -> float:
	return SPEEDS[speed_index] if playing else 0.0


func _set_playing(on: bool) -> void:
	playing = on
	if not on:
		audio.silence()
	play_button.text = Loc.t("PAUSE", "ПАУЗА") if on else Loc.t("PLAY", "ПУСК")


func _pause() -> void:
	_set_playing(false)


func toggle() -> void:
	if not playing and cursor >= duration:
		_render(0.0)
	_set_playing(not playing)


func seek(seconds: float) -> void:
	_pause()
	_render(clampf(seconds, 0.0, duration))


func toggle_ui() -> void:
	ui_hidden = not ui_hidden
	_tap_pending = false
	main.get_viewport().gui_release_focus()
	for panel in layer.get_children():
		panel.visible = not ui_hidden
	flight.visible = free and flight.available and not ui_hidden
	if ui_hidden:
		_mouse_mode = Input.mouse_mode
		Input.mouse_mode = Input.MOUSE_MODE_HIDDEN
	else:
		Input.mouse_mode = _mouse_mode


func back() -> void:
	if ui_hidden:
		toggle_ui()
	else:
		close()


func reset_input() -> void:
	_tap_pending = false
	_fingers.clear()
	if is_instance_valid(flight):
		flight.reset()


func _next_vehicle() -> void:
	if _shown.is_empty():
		return
	reset_input()
	_focus = _shown[(_shown.find(_focus) + 1) % _shown.size()]
	free = false
	_set_view({})
	_camera_labels()
	_render(cursor)


func _render(seconds: float, elapsed := 0.0) -> void:
	var frame: Dictionary = main.sim_node.render_replay(seconds, main.vehicle_slots, _focus, int(view.get("index", 0)))
	if frame.is_empty():
		close()
		return
	if elapsed <= 0.0:
		main.occupants.settle()
	var previous := cursor if elapsed > 0 else seconds
	cursor = seconds
	_shown = frame.visible
	for i in main.vehicle_slots.size():
		main.vehicle_slots[i].root.visible = _shown.has(i)
	for i: int in frame.suspension:
		SuspensionVisuals.update_for_slot(main.sim_node, i,
				main.vehicle_slots[i].suspension_visuals, frame.suspension[i])
	_people = frame.dummies
	cockpit = frame.get("cockpit", {})
	_apply_view()
	main._update_all_dummy_visuals(frame.dummies)
	main._sync_lod_to_view()
	main._update_tether_and_grab_visuals(frame)
	main.cabin_items.show_replay(frame)
	focus_button.visible = _shown.size() > 1
	if not _shown.is_empty():
		_center = frame.center
		focus_button.text = Loc.t("CAR %d/%d", "АВТО %d/%d") % [_shown.find(frame.focus) + 1, _shown.size()]
	_place_camera()
	main._winter._update_deep(0.06, seconds, main.camera.global_position if free else _center)
	main._mud.update(0.06, seconds)
	if playing:
		audio.play_frame(frame, previous, cursor, elapsed, SPEEDS[speed_index])
	_render_blasts(previous)
	_effects_view.play(effects, _clip_start + cursor, main.sim_node)
	_render_lights(frame, elapsed)
	timeline.set_value_no_signal(seconds)
	clock.text = "%s / %s" % [_stamp(cursor), _stamp(duration)]
	if _shown.is_empty():
		telemetry.text = ""
		return
	telemetry.text = Loc.t("%.0f km/h   ·   GAS %d%%   BRAKE %d%%   ·   SLIP %+.1f°   ·   BROKEN %d",
		"%.0f км/ч   ·   ГАЗ %d%%   ТОРМОЗ %d%%   ·   ЗАНОС %+.1f°   ·   ОБРЫВЫ %d") % [
		frame.speed, roundi(frame.throttle * 100), roundi(frame.brake * 100), 0.0 if absf(frame.slip) < 0.05 else frame.slip, frame.broken]
	if frame.handbrake:
		telemetry.text += Loc.t("   [P]", "   [Р]")


## The lamps, beams, beacons and instruments of that moment and the dirt on the cars. The simulation answers for the shown
## moment until end_replay_view(), so all of it is drawn by the same code as in the game.
func _render_lights(frame: Dictionary, elapsed: float) -> void:
	_show_hour(effects.hour_at(_clip_start + cursor))
	_show_weather(elapsed)
	for i in _shown:
		main._update_vehicle_lamp_emission_for(i, main.vehicle_slots[i])
	main.wipers.update()
	main.stalks.update()
	main.snowmen.show_all()
	main._dirt.update()
	main._glass.update()
	main.weather.fx.follow_cabin()
	main._update_road_headlights()
	main._update_other_headlights()
	main.siren.show_replay(_clip_start + cursor)
	GaugePanel.show_replay(main, frame)
	DashScreen.show_replay(main, frame)
	if main.dash_viewport.render_target_update_mode != SubViewport.UPDATE_DISABLED:
		var lamps: Dictionary = main.sim_node.get_light_state_for(_focus)
		main.dash_gauges.set_indicators(frame.handbrake, lamps.get("blinker_mode", 0) if lamps.get("blinker_phase", false) else 0,
			lamps.get("headlight_mode", 0), lamps.get("fog_lights", false), lamps.get("beacons", false))
		main.dash_gauges.set_values(frame.speed, frame.rpm, "R" if frame.gear < 0 else "N" if frame.gear == 0 else str(frame.gear))


func _show_hour(hour: float) -> void:
	if absf(hour - main.time_hours) > 0.004:
		main.show_time(hour)


func _show_weather(delta: float) -> void:
	main.weather.show(effects.weather_at(_clip_start + cursor), delta)


func _change_speed() -> void:
	speed_index = (speed_index + 1) % SPEEDS.size()
	speed_button.text = "1×" if speed_index == 0 else str(SPEEDS[speed_index]) + "×"


func _change_camera() -> void:
	_select_camera(not free)


func _select_camera(use_free: bool) -> void:
	reset_input()
	free = use_free
	_set_view({})
	_camera_labels()
	_place_camera()


func _camera_labels() -> void:
	flight.visible = free and flight.available and not ui_hidden
	views_button.text = str(view.title).to_upper() if not view.is_empty() else Loc.t("CAMERAS", "КАМЕРЫ")
	views_button.tooltip_text = Loc.t("Cabin, people and dashcam (Shift+C)", "Салон, люди и видеорегистратор (Shift+C)")
	views_button.clip_text = true
	for btn: Button in [orbit_button, free_button, views_button]:
		if btn == (views_button if not view.is_empty() else free_button if free else orbit_button):
			RixofUI.style_accent_button(btn)
		else:
			RixofUI.style_button(btn, RixofUI.COL_ASPHALT_HOVER, Color("373f4a"))
	if not view.is_empty():
		hint.text = Loc.t("Drag to look around", "Свайп — осмотреться")
	elif free:
		hint.text = Loc.t("Stick to fly · Drag to look", "Стик — полёт · Свайп — обзор") if flight.available else Loc.t("WASD to fly · Q/E for height", "WASD — полёт · Q/E — высота")
	else:
		hint.text = Loc.t("Drag to orbit · Pinch to zoom", "Свайп — обзор · Щипок — зум") if flight.available else Loc.t("Wheel to zoom · C, Shift+C", "Колесо — зум · C, Shift+C")


func _open_views() -> void:
	var rows := []
	for v: Dictionary in main.cameras.views(_focus, _people):
		if v.mode == Main.View.ORBIT:
			rows.append({"text": v.title, "on": view.is_empty() and not free, "do": _select_camera.bind(false)})
		else:
			rows.append({"text": v.title, "on": v == view, "do": _select_view.bind(v)})
	rows.append({"text": Loc.t("Free camera", "Свободная камера"), "on": free, "do": _select_camera.bind(true)})
	main.cameras.pick(views_button, Loc.t("CAMERA", "КАМЕРА"), rows, layer)


func _select_view(v: Dictionary) -> void:
	reset_input()
	free = false
	if v.mode == Main.View.COCKPIT and v.index == 0 and v.eyes != main.occupants.driver_eyes:
		main.cameras.set_driver_eyes(v.eyes)
	_set_view(v)
	main.cam_orbit_yaw = 0.0
	main.cam_orbit_pitch = main.cameras.start_pitch(v.mode)
	_camera_labels()
	_render(cursor)


func _set_view(v: Dictionary) -> void:
	var inside := not view.is_empty()
	view = v
	_apply_view()
	if inside and v.is_empty():
		main.camera.near = 0.15
		main.camera.fov = 60.0
		main._sync_lod_to_view()
		main._update_all_dummy_visuals(_people)


func _apply_view() -> void:
	main.camera_mode = view.get("mode", Main.View.ORBIT)
	main.cockpit_index = view.get("index", 0)
	main._dummy_cam_id = view.get("id", -1)
	if main.camera_mode == Main.View.DUMMY and _person().is_empty():
		main.camera_mode = Main.View.ORBIT


func _person() -> Dictionary:
	for st: Dictionary in _people:
		if int(st.id) == view.get("id", -1):
			return st
	return {}


## False while there is nothing to look through: the person has not been seated yet, the vehicle is gone.
func _place_view() -> bool:
	if view.is_empty() or not _shown.has(_focus):
		return false
	match int(view.mode):
		Main.View.DUMMY:
			var st := _person()
			if not st.is_empty():
				main._place_dummy_camera(st, _center, st.get("head_fwd", Vector3.FORWARD))
				return true
		Main.View.COCKPIT:
			if not cockpit.is_empty():
				main._place_cockpit_camera(cockpit, _center, cockpit.get("forward", Vector3.FORWARD))
				return true
		Main.View.ITEM:
			return main._place_item_camera()
	return false


func _place_camera() -> void:
	if _place_view():
		return
	if not view.is_empty():
		main.camera.near = 0.15
		main.camera.fov = 60.0
	var basis := Basis.from_euler(Vector3(_rotation.x, _rotation.y, 0.0))
	var pos := main.camera.global_position if free else _center + basis.z * _distance
	pos.y = maxf(pos.y, main.sim_node.get_terrain_height_at(pos.x, pos.z) + 0.3)
	main.camera.global_transform = Transform3D(basis, pos)


func _zoom(amount: float) -> void:
	if not view.is_empty():
		return
	if free:
		main.camera.global_position -= main.camera.global_basis.z * amount
	else:
		_distance = clampf(_distance * exp(-amount * 0.15), 1.2, 70.0)


func _camera_input(event: InputEvent) -> void:
	if event.device == InputEvent.DEVICE_ID_EMULATION:
		return
	# Double tap on touch screens, single click with a mouse. Camera drags, pinch gestures and the
	# release that hid the controls must never reveal them while filming.
	if ui_hidden:
		if event is InputEventScreenTouch or (event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT):
			if event.pressed:
				_tap_pending = _fingers.is_empty() and (event is InputEventMouseButton or event.double_tap)
				_tap_origin = event.position
			else:
				if _tap_pending and not event.canceled and event.position.distance_to(_tap_origin) < 10:
					toggle_ui()
				_tap_pending = false
		elif event is InputEventScreenDrag or event is InputEventMouseMotion:
			if event.position.distance_to(_tap_origin) >= 3:
				_tap_pending = false
	var drag := Vector2.ZERO
	if event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP: _zoom(1.0)
		if event.button_index == MOUSE_BUTTON_WHEEL_DOWN: _zoom(-1.0)
	elif event is InputEventMouseMotion and event.button_mask & MOUSE_BUTTON_MASK_LEFT:
		drag = event.relative
	elif event is InputEventScreenTouch:
		if event.pressed: _fingers[event.index] = event.position
		else: _fingers.erase(event.index)
	elif event is InputEventScreenDrag and _fingers.has(event.index):
		if _fingers.size() == 1:
			drag = event.relative
		elif _fingers.size() == 2:
			var other: Vector2 = _fingers.values()[1] if _fingers.keys()[0] == event.index else _fingers.values()[0]
			_zoom((event.position.distance_to(other) - other.distance_to(_fingers[event.index])) * 0.035)
			if free:
				main.camera.global_position += main.camera.global_basis * Vector3(-event.relative.x, event.relative.y, 0) * 0.01
		_fingers[event.index] = event.position
	if view.is_empty():
		_rotation.y -= drag.x * 0.005
		_rotation.x = clampf(_rotation.x - drag.y * 0.005, -1.5, 1.5)
	elif drag != Vector2.ZERO:
		main._apply_camera_drag(drag)
	_place_camera()


func handle_input(event: InputEvent) -> bool:
	if capturing:
		return true
	if event is InputEventScreenTouch or event is InputEventScreenDrag:
		if not flight.available:
			flight.available = true
			_camera_labels()
		if free and flight.handle_touch(event):
			_tap_pending = false
			return true
	if event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_ESCAPE, KEY_BACK: back()
			KEY_F6: close()
			KEY_H: toggle_ui()
			KEY_V: _next_vehicle()
			KEY_SPACE: toggle()
			KEY_LEFT: seek(cursor - (_sample_time if event.shift_pressed else 1.0))
			KEY_RIGHT: seek(cursor + (_sample_time if event.shift_pressed else 1.0))
			KEY_C:
				if event.shift_pressed:
					_open_views()
				else:
					_change_camera()
			KEY_TAB: _change_speed()
			KEY_HOME: seek(0)
			KEY_END: seek(duration)
			_: return false
		return true
	if event is InputEventJoypadButton and event.pressed:
		match event.button_index:
			JOY_BUTTON_B, JOY_BUTTON_START: back()
			JOY_BUTTON_LEFT_SHOULDER: toggle_ui()
			JOY_BUTTON_RIGHT_SHOULDER: _next_vehicle()
			JOY_BUTTON_A: toggle()
			JOY_BUTTON_X: _change_speed()
			JOY_BUTTON_Y: _change_camera()
			JOY_BUTTON_DPAD_LEFT: seek(cursor - 1)
			JOY_BUTTON_DPAD_RIGHT: seek(cursor + 1)
			_: return false
		return true
	return false


func tick(delta: float) -> void:
	if capturing:
		return
	if _notice_time > 0:
		_notice_time -= delta
		if _notice_time <= 0:
			_camera_labels()
	if playing:
		_render(minf(duration, cursor + delta * SPEEDS[speed_index]), delta)
		if active and cursor >= duration:
			_pause()
	elif active:
		_show_weather(delta)
	if not active:
		return
	var pad := main._get_gamepad_device_id()
	if pad >= 0:
		var look := Vector2(
			Input.get_joy_axis(pad, JOY_AXIS_RIGHT_X), Input.get_joy_axis(pad, JOY_AXIS_RIGHT_Y))
		if look.length() > main.gamepad_deadzone:
			if view.is_empty():
				_rotation.y -= look.x * 2.4 * delta
				_rotation.x = clampf(_rotation.x - look.y * 2.4 * delta, -1.5, 1.5)
			else:
				main._apply_camera_drag(look * delta * 380.0)
			_place_camera()
		if not free:
			var zoom := Input.get_joy_axis(pad, JOY_AXIS_LEFT_Y)
			if absf(zoom) > main.gamepad_deadzone:
				_zoom(-zoom * delta * 8.0)
				_place_camera()
	if free:
		main._winter._update_deep(delta, cursor, main.camera.global_position)
		main._mud.update(delta, cursor)
		var dir := Vector3(int(Input.is_key_pressed(KEY_D)) - int(Input.is_key_pressed(KEY_A)),
			int(Input.is_key_pressed(KEY_E)) - int(Input.is_key_pressed(KEY_Q)),
			int(Input.is_key_pressed(KEY_S)) - int(Input.is_key_pressed(KEY_W)))
		if pad >= 0:
			var stick := Vector3(Input.get_joy_axis(pad, JOY_AXIS_LEFT_X),
				Input.get_joy_axis(pad, JOY_AXIS_TRIGGER_RIGHT) - Input.get_joy_axis(pad, JOY_AXIS_TRIGGER_LEFT),
				Input.get_joy_axis(pad, JOY_AXIS_LEFT_Y))
			if stick.length() > main.gamepad_deadzone:
				dir += stick
		dir += flight.direction()
		if dir != Vector3.ZERO:
			var move := main.camera.global_basis * Vector3(dir.x, 0, dir.z) + Vector3.UP * dir.y
			main.camera.global_position += move.limit_length() * delta * (18 if Input.is_key_pressed(KEY_SHIFT) else 6)
			_place_camera()
	main._update_mirrors(delta)
	main._update_dynamic_reflections(delta)
	main._update_terrain_chunk_lod()
	# Smoke and sparks face the camera, also when it moves around a still picture.
	if not playing and main.camera.global_transform != _drawn_from:
		_effects_view.play(effects, _clip_start + cursor, main.sim_node)
		_drawn_from = main.camera.global_transform


func _photo(override_path := "") -> void:
	if capturing:
		return
	capturing = true
	reset_input()
	_pause()
	layer.hide()
	var path := await main.capture_photo(override_path)
	capturing = false
	if not active:
		return
	main._photo_flash_timer = 0
	if main.photo_flash_rect != null:
		main.photo_flash_rect.hide()
	layer.show()
	hint.text = Loc.t("Photo saved", "Фото сохранено") if not path.is_empty() else Loc.t("Save failed", "Ошибка сохранения")
	_notice_time = 2.5
