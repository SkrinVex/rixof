extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. Covers settings, live HUD and vehicle handoff.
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
	var row := game.tab_gameplay.get_node("DriftAngles") as HBoxContainer
	check(game.drift_assist_mode == 0 and not row.visible, "Drift mode is opt-in")
	game.btn_drift_assist.pressed.emit()
	check(sim.get_drift_assist() == 3 and row.visible, "One press enables drift mode")
	check((row.get_child(3) as Button).button_pressed, "35 degree default")
	var preset := row.get_child(1) as Button
	preset.button_pressed = true
	preset.pressed.emit()
	game.drift_angle = 35
	game.drift_assist_mode = 0
	game._load_persistent_settings()
	check(game.drift_angle == 25 and game.drift_assist_mode == 3, "Mode and target survive reload")
	check(sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0])), "Load flat test pad")
	for i in game.VEHICLE_CATALOG.size():
		var configs: Array = game.VEHICLE_CATALOG[i].configs
		for j in configs.size():
			if str(configs[j].path).ends_with("kurogane_s86_drift.truck"):
				game.selected_vehicle_idx = i
				game.selected_config_idx = j
	game._load_initial_vehicle()
	game._set_app_state(Main.AppState.PLAYING)
	sim.set_paused(false)
	sim.set_parking_brake(true)
	sim.step_exact_substeps(2000)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	sim.set_brake(0)
	sim.set_throttle(1)
	for i in 2000:
		if sim.get_speed_kmh() >= 80.0:
			break
		sim.step_exact_substeps(20)
	check(sim.get_speed_kmh() >= 80.0, "Launch without turning")
	game._apply_steering_input(true, false, 0, 0, true)
	sim.step_exact_substeps(5200)
	var t: Dictionary = sim.get_telemetry_dict()
	check(absf(float(t.get("drift_target_deg", 0)) - 25.0) < 0.1, "Selected angle reaches native controller")
	check(absf(float(t.get("slip_angle_deg", 0)) - 25.0) < 5.0, "Hold the angle while steering")
	game._damage_poll_counter = 5
	game._process(1.0 / 60)
	check(game.telemetry_label.text.contains("°"), "Live angle appears in HUD")
	game._apply_steering_input(false, false, 0, 0)
	sim.step_exact_substeps(5000)
	check(absf(sim.get_telemetry_dict().slip_angle_deg) < 6.0 and sim.get_telemetry_dict().drift_target_deg == 0, "Centred steering straightens up on full throttle")
	check(game._spawn_additional_vehicle(0, 0), "Spawn second vehicle")
	check(sim.get_chassis_telemetry_for(0).drift_assist == 0 and sim.get_chassis_telemetry_for(0).drift_target_deg == 0, "Parked vehicle releases assist")
	check(sim.get_chassis_telemetry_for(1).drift_assist == 3 and sim.get_chassis_telemetry_for(1).drift_target_deg == 0, "New driver starts without a stale slide")
	game.btn_drift_assist.pressed.emit()
	check(sim.get_drift_assist() == 0 and not row.visible, "Disable drift mode")
	game.queue_free()
	await process_frame
	print("Drift failures ", failures)
	quit(1 if failures else 0)
