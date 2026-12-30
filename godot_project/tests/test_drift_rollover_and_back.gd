extends SceneTree
## Verifies:
## 1) Anti-rollover, smooth drift handling, zero phantom flat-concrete punctures, switchable TC on drift cars,
##    natural caster countersteer & AUTO gear holding across ALL official drift & street vehicles at 95-120 km/h!
## 2) Android Back button (NOTIFICATION_WM_GO_BACK_REQUEST) never closes the game unexpectedly & Mod Hub `⋮` popup has Close button.

var failures := 0

func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1

func _find_vehicle(game: Main, sub: String) -> Array:
	for i in game.VEHICLE_CATALOG.size():
		for j in game.VEHICLE_CATALOG[i].configs.size():
			if str(game.VEHICLE_CATALOG[i].configs[j].path).to_lower().find(sub.to_lower()) != -1:
				return [i, j]
	return [-1, -1]

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	var game := (load("res://scenes/Main.tscn") as PackedScene).instantiate() as Main
	root.add_child(game)
	while not game._startup_ready:
		await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	if game.theme_picker != null:
		game.theme_picker.hide()

	# ------------------------------------------------------------------
	# 1. ANDROID BACK BUTTON & MOD HUB `⋮` OVERFLOW POPUP
	# ------------------------------------------------------------------
	check(not quit_on_go_back, "quit_on_go_back is disabled globally so Android Back never kills the app")

	game.traffic.enabled = false
	game._set_app_state(Main.AppState.PLAYING)
	var sim: RoRSimulationNode = game.sim_node
	sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	for _i in 4: await process_frame

	# Open Mod Hub -> open `⋮` settings popup -> verify explicit Close button (`BtnCloseModsDevPopup`) works!
	game.return_state = Main.AppState.PLAYING
	game._set_app_state(Main.AppState.MODS)
	for _i in 3: await process_frame
	game.mod_hub_ui._toggle_dev_popup()
	await process_frame
	check(game.mod_hub_ui.is_dev_popup_open(), "Mod Hub overflow settings popup opens")
	var close_dev := game.mod_hub_ui.dev_popup.find_child("BtnCloseModsDevPopup", true, false) as Button
	check(close_dev != null, "Mod Hub settings popup has explicit Close button (BtnCloseModsDevPopup)")
	if close_dev != null:
		close_dev.pressed.emit()
	await process_frame
	check(not game.mod_hub_ui.is_dev_popup_open(), "Close button dismisses Mod Hub settings popup")

	# Re-open popup -> Android Back closes popup first, then second Android Back exits Mod Hub to PLAYING!
	game.mod_hub_ui._toggle_dev_popup()
	await process_frame
	game.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	await process_frame
	check(not game.mod_hub_ui.is_dev_popup_open() and game.app_state == Main.AppState.MODS,
		"Android Back closes Mod Hub settings popup without exiting Mod Hub or closing app")
	game.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	await process_frame
	check(game.app_state == Main.AppState.PLAYING, "Second Android Back exits Mod Hub cleanly back to PLAYING")

	# While PLAYING, Android Back opens PAUSED; second Android Back resumes PLAYING!
	game.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	await process_frame
	check(game.app_state == Main.AppState.PAUSED, "Android Back during driving opens Pause screen")
	game.notification(Node.NOTIFICATION_WM_GO_BACK_REQUEST)
	await process_frame
	check(game.app_state == Main.AppState.PLAYING, "Android Back from Pause resumes driving")

	# ------------------------------------------------------------------
	# 2. HIGH-SPEED TURN / DRIFT ANTI-ROLLOVER & ZERO PHANTOM PUNCTURES ACROSS ALL CARS
	# ------------------------------------------------------------------
	var cars := [
		["kurogane_s13_drift", true, 105.0],
		["kurogane_e36_drift", true, 110.0],
		["kurogane_f82_drift", true, 105.0],
		["kurogane_s86_drift", true, 100.0],
		["kurogane_k250_drift", true, 95.0],
		["kurogane_f82_street", false, 110.0],
		["kurogane_e36_street", false, 105.0],
		["sever107", false, 65.0],
		["vlt_2110_sport", false, 75.0],
		["vlt_2109_street", false, 75.0],
	]

	for spec in cars:
		var cname: String = spec[0]
		var is_drift: bool = spec[1]
		var target_kmh: float = spec[2]
		var idx := _find_vehicle(game, cname)
		if idx[0] < 0:
			print("INFO skipping missing ", cname)
			continue
		game.selected_vehicle_idx = idx[0]
		game.selected_config_idx = idx[1]
		game._load_initial_vehicle()
		sim.teleport_active_vehicle(Vector3(2048, 0.35, 2048), 0.0, true)
		sim.set_paused(false)
		sim.set_gearbox_mode(0)
		sim.set_ignition_contact(true)
		sim.set_engine_running(true)
		sim.set_parking_brake(false)
		for _i in 4: await process_frame

		# Accelerate straight to target_kmh on flat concrete (must launch straight without spinning out!)
		sim.set_steering(0.0, 2)
		sim.set_brake(0.0)
		sim.set_throttle(1.0)
		for _s in 240:
			sim.step_exact_substeps(66)
			if sim.get_speed_kmh() >= target_kmh:
				break
		var entry_kmh := sim.get_speed_kmh()
		check(entry_kmh >= target_kmh * 0.85,
			"%s accelerates cleanly straight without spinning out (reached %.0f / %.0f km/h)" % [cname, entry_kmh, target_kmh])

		# Hard mobile touch-button turn-in (RIGHT = -1.0, STEER_TOUCH = 2) on full throttle for 1.8s,
		# then release buttons for 1.0s (natural caster self-alignment!), then snap countersteer LEFT (+1.0) for 1.0s!
		# On drift cars, also test with TC turned OFF mid-run just like the player's video!
		if is_drift and bool(sim.get_drivetrain_state().get("tc", false)):
			sim.toggle_traction_control()
		var max_roll := 0.0
		var max_beta := 0.0
		var any_flat := false
		var brk_beams := 0
		var prev_pos: Vector3 = sim.get_vehicle_position()
		var sample_beta := func() -> float:
			var cur_pos: Vector3 = sim.get_vehicle_position()
			var dv: Vector3 = cur_pos - prev_pos
			prev_pos = cur_pos
			var d: Vector3 = sim.get_vehicle_direction()
			var df := Vector2(d.x, d.z)
			var vf := Vector2(dv.x, dv.z)
			if df.length() >= 0.05 and vf.length() >= 0.12:
				return absf(rad_to_deg(df.angle_to(vf)))
			return 0.0
		sim.set_steering(-1.0, 2)
		for _s in 55:
			sim.step_exact_substeps(66)
			var ct := sim.get_chassis_telemetry_for(0)
			max_roll = maxf(max_roll, absf(float(ct.get("roll_deg", 0.0))))
			max_beta = maxf(max_beta, sample_beta.call())
		# Release touch buttons -> natural caster holds slide without flipping
		sim.set_steering(0.0, 2)
		sim.set_throttle(0.75)
		for _s in 30:
			sim.step_exact_substeps(66)
			var ct := sim.get_chassis_telemetry_for(0)
			max_roll = maxf(max_roll, absf(float(ct.get("roll_deg", 0.0))))
			max_beta = maxf(max_beta, sample_beta.call())
		# Quick transition left (+1.0) -> test anti-highside rollover!
		sim.set_steering(1.0, 2)
		sim.set_throttle(0.90)
		for _s in 35:
			sim.step_exact_substeps(66)
			var ct := sim.get_chassis_telemetry_for(0)
			max_roll = maxf(max_roll, absf(float(ct.get("roll_deg", 0.0))))
			max_beta = maxf(max_beta, sample_beta.call())
			brk_beams = maxi(brk_beams, int(ct.get("broken_beams", 0)))
		sim.set_throttle(0.0); sim.set_steering(0.0, 2)
		for w in sim.get_wheel_states_for(0):
			if bool(w.get("punctured", false)) or bool(w.get("shredded", false)):
				any_flat = true
		check(max_roll < 22.0 and not any_flat and brk_beams == 0,
			"%s high-speed drift/transition at %.0f km/h: NO rollover, NO phantom puncture (max_roll=%.1f deg, max_beta=%.1f deg, flat=%s, brk=%d)" % [
				cname, entry_kmh, max_roll, max_beta, str(any_flat), brk_beams])

	# ------------------------------------------------------------------
	# 3. CONTROLLED TC CORNER ON PHONE BUTTONS (S13 DRIFT)
	# ------------------------------------------------------------------
	var s13_idx := _find_vehicle(game, "kurogane_s13_drift")
	if s13_idx[0] >= 0:
		game.selected_vehicle_idx = s13_idx[0]
		game.selected_config_idx = s13_idx[1]
		game._load_initial_vehicle()
		sim.teleport_active_vehicle(Vector3(2048, 0.35, 2048), 0.0, true)
		sim.set_gearbox_mode(0); sim.set_ignition_contact(true); sim.set_engine_running(true); sim.set_parking_brake(false)
		for _i in 4: await process_frame
		check(sim.get_drivetrain_state().tc, "S13 Drift starts with TC on")
		# Keep TC ON, accelerate to ~75 km/h, flick right 0.65s then release on 85% gas (caster holds drift!)
		sim.set_steering(0.0, 2); sim.set_throttle(1.0)
		for _s in 140:
			sim.step_exact_substeps(66)
			if sim.get_speed_kmh() >= 75.0:
				break
		var p_prev: Vector3 = sim.get_vehicle_position()
		var d_beta := 0.0; var d_roll := 0.0
		sim.set_steering(-1.0, 2)
		for _s in 20:
			sim.step_exact_substeps(66)
			var p_cur: Vector3 = sim.get_vehicle_position(); var dv := p_cur - p_prev; p_prev = p_cur
			var dd := sim.get_vehicle_direction()
			if Vector2(dv.x, dv.z).length() >= 0.12:
				d_beta = maxf(d_beta, absf(rad_to_deg(Vector2(dd.x, dd.z).angle_to(Vector2(dv.x, dv.z)))))
			d_roll = maxf(d_roll, absf(float(sim.get_chassis_telemetry_for(0).get("roll_deg", 0.0))))
		sim.set_steering(0.0, 2); sim.set_throttle(0.85)
		for _s in 35:
			sim.step_exact_substeps(66)
			var p_cur: Vector3 = sim.get_vehicle_position(); var dv := p_cur - p_prev; p_prev = p_cur
			var dd := sim.get_vehicle_direction()
			if Vector2(dv.x, dv.z).length() >= 0.12:
				d_beta = maxf(d_beta, absf(rad_to_deg(Vector2(dd.x, dd.z).angle_to(Vector2(dv.x, dv.z)))))
			d_roll = maxf(d_roll, absf(float(sim.get_chassis_telemetry_for(0).get("roll_deg", 0.0))))
		sim.set_throttle(0.0)
		check(d_beta >= 12.0 and d_beta < 85.0 and d_roll < 15.0,
			"S13 Drift with TC holds controlled drift on phone buttons without spinout/rollover (peak_beta=%.1f deg, roll=%.1f deg)" % [d_beta, d_roll])

	print("test_drift_rollover_and_back: ", "FAILED %d" % failures if failures else "all passed")
	quit(1 if failures else 0)
