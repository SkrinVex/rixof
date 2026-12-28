extends SceneTree
## Verifies per-zone dummy biomechanics, stylized DummyInjuryPanel HUD widget,
## Settings ON/OFF toggle (same as DamageDiagram), report expansion, and clean reset.

const DummyInjuryPanelScript := preload("res://scripts/DummyInjuryPanel.gd")

var failures := 0

func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	var game = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	while not game._startup_ready:
		await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	if game.theme_picker != null:
		game.theme_picker.hide()
	var sim: RoRSimulationNode = game.sim_node
	game.traffic.enabled = false
	game._set_app_state(Main.AppState.PLAYING)
	for i in game.VEHICLE_CATALOG.size():
		for j in game.VEHICLE_CATALOG[i].configs.size():
			if str(game.VEHICLE_CATALOG[i].configs[j].path).ends_with("/kurogane_s86_gt.truck"):
				game.selected_vehicle_idx = i
				game.selected_config_idx = j

	sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	game._load_initial_vehicle()
	sim.teleport_active_vehicle(Vector3(2048, 0.3, 2048), 0.0, true)
	sim.set_gearbox_mode(0)
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	for _i in 15:
		await process_frame

	check(game.dummy_injury_panel != null and not game.show_dummy_injury_panel and not game.dummy_injury_panel.visible, "DummyInjuryPanel hidden by default (enabled via + WIDGETS)")
	check(game.settings_panel.find_child("BtnShowDummyInjury", true, false) == null, "Duplicate Settings button BtnShowDummyInjury removed (controlled via HUD Widgets catalog)")

	# Toggle ON, OFF, and back ON via unified HUD & Widget Designer "+ WIDGETS" catalog
	game._open_gauge_editor(false)
	for _i in 3: await process_frame
	var ed: Control = game.gauge_editor
	var cat_btn := ed.find_child("WidgetsCatalogBtn", true, false) as Button
	if cat_btn != null:
		cat_btn.pressed.emit()
	for _i in 2: await process_frame
	var tb := ed.find_child("Toggle_dummy_injury", true, false) as Button
	check(tb != null, "Widget catalog toggle Toggle_dummy_injury exists")
	if tb != null:
		tb.pressed.emit()
	for _i in 2: await process_frame
	check(game.show_dummy_injury_panel and game.dummy_injury_panel.visible, "Widget catalog turns DummyInjuryPanel ON")
	tb = ed.find_child("Toggle_dummy_injury", true, false) as Button
	if tb != null:
		tb.pressed.emit()
	for _i in 2: await process_frame
	check(not game.show_dummy_injury_panel and not game.dummy_injury_panel.visible, "Widget catalog turns DummyInjuryPanel OFF")
	tb = ed.find_child("Toggle_dummy_injury", true, false) as Button
	if tb != null:
		tb.pressed.emit()
	for _i in 2: await process_frame
	check(game.show_dummy_injury_panel and game.dummy_injury_panel.visible, "Widget catalog turns DummyInjuryPanel back ON")
	var done_btn := ed.find_child("Done", true, false) as Button
	if done_btn != null:
		done_btn.pressed.emit()
	for _i in 3: await process_frame

	# Healthy initial state: all 8 zones zero
	var st0: Dictionary = sim.get_dummy_states()[0]
	var inj0: Dictionary = st0.get("injury", {})
	var max0 := 0.0
	for k in DummyInjuryPanelScript.ZONES:
		max0 = maxf(max0, float(inj0.get(k, -1.0)))
	check(inj0.size() == 8 and max0 < 0.01, "Initial seated dummy has 8 healthy zones (max=%.3f)" % max0)

	# Unbelt and crash into concrete wall at ~75 km/h (using real KEY_W input just like gameplay!)
	if game.occupants.belt_on(0, 0):
		game._toggle_seat_belts(0)
	var dir := sim.get_vehicle_direction()
	dir = (dir - Vector3.UP * dir.y).normalized()
	var ev_dn := InputEventKey.new()
	ev_dn.keycode = KEY_W; ev_dn.physical_keycode = KEY_W; ev_dn.pressed = true
	Input.parse_input_event(ev_dn)
	for _i in 300:
		await process_frame
		if sim.get_speed_kmh() >= 75.0:
			break
	var ev_up := InputEventKey.new()
	ev_up.keycode = KEY_W; ev_up.physical_keycode = KEY_W; ev_up.pressed = false
	Input.parse_input_event(ev_up)
	var hit_kmh := sim.get_speed_kmh()
	var wall := sim.get_vehicle_position() + dir * 7.0
	wall.y = 0.0
	sim.add_terrain_collision_box(wall, Vector3(0, rad_to_deg(atan2(dir.x, dir.z)), 0), Vector3(-6, -1, -0.5), Vector3(6, 2, 0.5), Vector3.ZERO, false, false, Vector3.ONE, "concrete")
	for _i in 65:
		await process_frame

	var st1: Dictionary = sim.get_dummy_states()[0]
	var inj1: Dictionary = st1.get("injury", {})
	var max1 := 0.0
	for k in DummyInjuryPanelScript.ZONES:
		max1 = maxf(max1, float(inj1.get(k, 0.0)))
	check(max1 >= 0.30, "75 km/h crash (v=%.0f) produces real per-zone trauma (max=%.2f, head=%.2f, chest=%.2f, neck=%.2f, causes=%d)" % [
		hit_kmh, max1, float(inj1.get("head", 0.0)), float(inj1.get("chest", 0.0)), float(inj1.get("neck", 0.0)), int(st1.get("injury_causes", 0))
	])
	check(int(st1.get("injury_causes", 0)) != 0, "Crash records physical injury causes bitmask")

	# Exact event sequence Android delivers for one finger tap with emulate_mouse_from_touch=true
	var tap_pt: Vector2 = game.dummy_injury_panel.get_global_rect().get_center()
	var t_ev := InputEventScreenTouch.new()
	t_ev.index = 0; t_ev.pressed = true; t_ev.position = tap_pt
	root.push_input(t_ev, true)
	var emu_ev := InputEventMouseButton.new()
	emu_ev.device = InputEvent.DEVICE_ID_EMULATION; emu_ev.button_index = MOUSE_BUTTON_LEFT; emu_ev.pressed = true
	emu_ev.position = tap_pt; emu_ev.global_position = tap_pt
	root.push_input(emu_ev, true)
	var t_up := InputEventScreenTouch.new()
	t_up.index = 0; t_up.pressed = false; t_up.position = tap_pt
	root.push_input(t_up, true)
	var emu_up := emu_ev.duplicate() as InputEventMouseButton
	emu_up.pressed = false
	root.push_input(emu_up, true)
	await process_frame
	check(game.dummy_injury_panel.is_report_open(), "Android tap (+ emulated mouse click) opens injury report card reliably without double-closing")
	# Tapping again after debounce closes it cleanly
	game.dummy_injury_panel._last_tap_ms = -1000
	root.push_input(t_ev, true)
	root.push_input(emu_ev, true)
	root.push_input(t_up, true)
	root.push_input(emu_up, true)
	await process_frame
	check(not game.dummy_injury_panel.is_report_open(), "Second Android tap closes report card cleanly")
	# Real PC desktop mouse click via Viewport GUI routing also opens report card cleanly!
	game.dummy_injury_panel._last_tap_ms = -1000
	var pc_ev := InputEventMouseButton.new()
	pc_ev.device = 0; pc_ev.button_index = MOUSE_BUTTON_LEFT; pc_ev.pressed = true
	pc_ev.position = tap_pt; pc_ev.global_position = tap_pt
	root.push_input(pc_ev, true)
	await process_frame
	check(game.dummy_injury_panel.is_report_open(), "PC desktop left-click opens injury report card cleanly")
	game.dummy_injury_panel.close_report()

	# Reset vehicle -> all 8 injury zones reset to 0.0
	sim.reset_vehicle()
	for _i in 10:
		await process_frame
	var st2: Dictionary = sim.get_dummy_states()[0]
	var inj2: Dictionary = st2.get("injury", {})
	var max2 := 0.0
	for k in DummyInjuryPanelScript.ZONES:
		max2 = maxf(max2, float(inj2.get(k, 0.0)))
	check(max2 < 0.01 and int(st2.get("injury_causes", 0)) == 0, "Vehicle reset clears all dummy injuries (max=%.3f)" % max2)

	print("test_dummy_injury_panel: ", "FAILED %d" % failures if failures else "all passed")
	quit(1 if failures else 0)
