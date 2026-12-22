extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. Covers the per-vehicle switch, key-only driving, live HUD and what is remembered.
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
	check(game.tab_gameplay.find_child("*Drift*", true, false) == null, "No drift options in settings")
	check(sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0])), "Load flat test pad")
	for i in game.VEHICLE_CATALOG.size():
		var configs: Array = game.VEHICLE_CATALOG[i].configs
		for j in configs.size():
			if str(configs[j].path).ends_with("kurogane_s86_gt.truck"):
				game.selected_vehicle_idx = i
				game.selected_config_idx = j
	game._load_initial_vehicle()
	game._set_app_state(Main.AppState.PLAYING)
	check(not game.drift_mode.is_on() and game.drift_mode.available(), "Drift mode is opt-in")
	for c in game.VEHICLE_CATALOG.reduce(func(a, f): return a + f.configs, []):
		if str(c.path).contains("kurogane_s13"):
			check(bool(c.drift_mode) == str(c.path).contains("_drift"), "Only the S13 Drift starts in drift mode")
	game.open_configurator()
	game.configurator_ui.select_tab(3)
	var button: Button = game.configurator_ui._drift_btn
	check(button.is_visible_in_tree() and not button.disabled, "Switch in the configurator")
	button.pressed.emit()
	check(sim.get_drift_mode_for(0) and button.text.ends_with(Loc.t("ON", "ВКЛ")), "One press turns the car into a drift car")
	await process_frame
	if DisplayServer.get_name() != "headless":
		await create_timer(0.5).timeout
		root.get_texture().get_image().save_png("user://drift_tab.png")
	game.close_configurator()
	sim.set_paused(false)
	sim.set_parking_brake(true)
	sim.step_exact_substeps(2000)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	sim.set_brake(0)
	sim.set_throttle(1)
	for i in 2000:
		if sim.get_speed_kmh() >= 55.0:
			break
		sim.step_exact_substeps(20)
	check(sim.get_speed_kmh() >= 55.0 and absf(sim.get_telemetry_dict().slip_angle_deg) < 5.0, "Full throttle launch stays straight")
	game._apply_steering_input(true, false, 0, 0, true)
	sim.step_exact_substeps(3000)
	var t: Dictionary = sim.get_telemetry_dict()
	check(float(t.slip_angle_deg) > 20.0 and float(t.slip_angle_deg) < 60.0, "Held key slides the car (%d)" % t.slip_angle_deg)
	game._damage_poll_counter = 5
	game._process(1.0 / 60)
	check(game.telemetry_label.text.contains("°"), "Live angle appears in HUD")
	sim.set_throttle(1) # the HUD tick above reads the released pedals
	game._apply_steering_input(false, true, 0, 0, true)
	sim.step_exact_substeps(4000)
	check(float(sim.get_telemetry_dict().slip_angle_deg) < -15.0, "Opposite key transfers the slide (%d)" % sim.get_telemetry_dict().slip_angle_deg)
	game._apply_steering_input(false, false, 0, 0)
	sim.step_exact_substeps(4000)
	var on_gas: float = sim.get_telemetry_dict().slip_angle_deg
	check(on_gas < -18.0 and on_gas > -60.0, "The gas alone keeps the slide open (%d)" % on_gas)
	var steer := 0.0
	for w in sim.get_chassis_telemetry_for(0).wheels:
		steer = maxf(steer, absf(float(w.get("steer_deg", 0.0))))
	check(steer < 4.0, "Nothing steers for the player (%.1f)" % steer)
	sim.set_throttle(0)
	sim.step_exact_substeps(6000)
	check(absf(sim.get_telemetry_dict().slip_angle_deg) < 10.0, "Lifting closes it (%d)" % sim.get_telemetry_dict().slip_angle_deg)
	var catalog_idx: int = game.selected_vehicle_idx
	var config_idx: int = game.selected_config_idx
	check(game._spawn_additional_vehicle(catalog_idx, (config_idx + 1) % 3), "Spawn another configuration")
	check(sim.get_drift_mode_for(0) and not sim.get_drift_mode_for(1), "The other car stays stock")
	check(game._spawn_additional_vehicle(catalog_idx, config_idx), "Spawn the same car again")
	check(sim.get_drift_mode_for(2), "The mode is remembered for this car")
	game._on_radial_action("drift_mode")
	check(not sim.get_drift_mode_for(2) and sim.get_drift_mode_for(0), "Radial menu switches only the active car")
	check(not sim.get_telemetry_dict().has("slip_angle_deg"), "Stock car sends no drift angle")
	game.apply_vehicle_custom_for(2, {"drift": true})
	check(sim.get_drift_mode_for(2), "Garage builds and world saves carry the mode")
	game.queue_free()
	await process_frame
	print("Drift failures ", failures)
	quit(1 if failures else 0)
