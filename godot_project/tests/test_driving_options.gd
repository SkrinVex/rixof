extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. Tyre model, driving aids, gearbox modes and the brake that engages reverse.
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func _run() -> void:
	if OS.get_environment("RIXOF_TEST_PROFILE") != "1" or FileAccess.file_exists(Main.SETTINGS_CFG_PATH):
		push_error("Use an isolated, empty profile")
		quit(1)
		return
	var game: Main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	game.set_process(false)
	var sim := game.sim_node
	check(sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0])), "Load flat test pad")
	for i in game.VEHICLE_CATALOG.size():
		var configs: Array = game.VEHICLE_CATALOG[i].configs
		for j in configs.size():
			if str(configs[j].path).ends_with("kurogane_s13_street.truck"):
				game.selected_vehicle_idx = i
				game.selected_config_idx = j
	game._load_initial_vehicle()
	game._set_app_state(Main.AppState.PLAYING)
	Loc.set_lang("ru")

	check(sim.get_actor_ror_tyres(0) and not game.brake_reverses and game.gearbox_mode == 0, "Rigs of Rods tyres, other options off by default")

	check(sim.get_drivetrain_state().tc and not sim.get_drivetrain_state().switch_abs, "Aids come from the truck file, NOTOGGLE is kept")
	game._on_radial_action("drive_abs")
	check(sim.get_drivetrain_state().abs, "Fixed ABS can't be switched")
	game.open_configurator()
	game.configurator_ui.select_tab(3)
	await process_frame
	var tc: Button = game.configurator_ui._drivetrain_box.find_child("BtnAid_tc", true, false)
	check(tc != null and tc.text == "TC: ВКЛ" and not tc.disabled, "TC switch in the configurator")
	tc.pressed.emit()
	check(not sim.get_drivetrain_state().tc, "TC switched off")
	if DisplayServer.get_name() != "headless":
		await create_timer(0.5).timeout
		root.get_texture().get_image().save_png("user://aids.png")
	game.close_configurator()

	# Power slide on the gas alone: it opens, stays open and closes with the pedal
	sim.set_paused(false)
	# from three speeds: one slide more or less by 5 degrees comes out of a tiny difference at the start
	var opened := 0.0
	var held := 0.0
	var widest := 0.0
	for speed: float in [55.0, 60.0, 65.0]:
		sim.reset_vehicle()
		sim.set_parking_brake(true)
		sim.step_exact_substeps(2000)
		sim.set_engine_running(true)
		sim.set_parking_brake(false)
		for i in 3000:
			sim.set_throttle(1.0 if sim.get_speed_kmh() > 25.0 else 0.5)
			sim.step_exact_substeps(20)
			if sim.get_speed_kmh() >= speed:
				break
		check(sim.get_speed_kmh() >= speed, "Reaches %d km/h" % speed)
		game._apply_steering_input(true, false, 0, 0, true)
		sim.step_exact_substeps(3000)
		game._apply_steering_input(false, false, 0, 0, true)
		sim.step_exact_substeps(2000)
		var early: float = absf(sim.get_chassis_telemetry_for(0).slip_angle_deg)
		sim.step_exact_substeps(4000)
		var late: float = absf(sim.get_chassis_telemetry_for(0).slip_angle_deg)
		opened += early / 3.0
		held += late / 3.0
		widest = maxf(widest, maxf(early, late))
		sim.set_throttle(0.0)
	check(opened > 17.0 and held > 15.0 and widest < 70.0, "Slide holds on the gas (%d, %d, at most %d)" % [opened, held, widest])
	sim.set_throttle(0)
	sim.step_exact_substeps(8000)
	check(absf(sim.get_chassis_telemetry_for(0).slip_angle_deg) < 10.0, "Lifting closes it")

	# Brake engages reverse
	sim.set_brake(1)
	sim.step_exact_substeps(12000)
	game._apply_pedals(0, 1)
	check(sim.get_current_gear() >= 0, "The brake is only a brake by default")
	game.btn_brake_reverses.pressed.emit()
	game._apply_pedals(0, 1)
	for i in 100:
		game._apply_pedals(0, 1)
		sim.step_exact_substeps(100)
	check(sim.get_current_gear() < 0 and game.is_reverse_engaged and sim.get_speed_kmh() > 5.0, "Held brake drives backwards")
	for i in 400:
		game._apply_pedals(1, 0)
		sim.step_exact_substeps(100)
		if sim.get_current_gear() > 0 and sim.get_speed_kmh() > 10.0:
			break
	check(sim.get_current_gear() > 0 and not game.is_reverse_engaged, "Gas stops the car and drives forwards")

	# Gearbox modes
	game.btn_gearbox_mode.pressed.emit()
	check(game.gearbox_mode == 1 and sim.get_gearbox_mode() == 1 and game.btn_gearbox_mode.text == "КОРОБКА: ПОЛУАВТОМАТ", "Semi-automatic between automatic and manual")
	var gear: int = sim.get_current_gear()
	sim.shift_up()
	for i in 100:
		sim.set_throttle(0.6)
		sim.step_exact_substeps(100)
	check(sim.get_current_gear() == gear + 1 and sim.is_engine_running(), "Shifts without the clutch and keeps the gear")
	game.pc_show_touch_hud = true
	game._update_touch_controls_visibility()
	check(game.manual_gears_box.visible and not game.btn_clutch.visible and not game.btn_reverse.visible, "Shift buttons without a clutch pedal")
	var cfg := ConfigFile.new()
	cfg.load(Main.SETTINGS_CFG_PATH)
	check(cfg.get_value("controls", "gearbox_mode") == 1 and cfg.get_value("controls", "brake_reverses"), "Saved")
	check(game._spawn_additional_vehicle(game.selected_vehicle_idx, game.selected_config_idx) and sim.get_actor_ror_tyres(1), "Every vehicle has Rigs of Rods tyres")
	game.radial_menu.set_drivetrain_state(sim.get_drivetrain_state())
	game.radial_menu.visible = true
	game.radial_menu.open_page("drivetrain")
	if DisplayServer.get_name() != "headless":
		await create_timer(0.5).timeout
		root.get_texture().get_image().save_png("user://radial.png")
	print("RESULT failures=", failures)
	quit(failures)
