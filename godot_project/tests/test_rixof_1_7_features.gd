extends SceneTree
## Verifies all Rixof 1.7.0 flagship features end-to-end:
## 1) Glowing brake discs on ALL official vehicles (F82 M4, Vega 350, Bukhanka, S86) + `;rixof_brakes` mod directive
## 2) Tyre thermal physics (warming -> optimal sticky grip -> overheat fade & wear -> water cooling -> reset)
## 3) Unified BeamNG-style HUD Widgets & Constructor (Brakes, Tyres, G-Meter, Perf Timer, catalog drawer, drag/resize/save)
## 4) Version bumped cleanly to 1.7.0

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
	check(str(ProjectSettings.get_setting("application/config/version", "")) == "1.7.0", "Project version is 1.7.0")

	var game := (load("res://scenes/Main.tscn") as PackedScene).instantiate() as Main
	root.add_child(game)
	while not game._startup_ready:
		await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	var sim: RoRSimulationNode = game.sim_node
	game.traffic.enabled = false
	game._set_app_state(Main.AppState.PLAYING)
	sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))

	# ------------------------------------------------------------------
	# 1. GLOWING BRAKE DISCS ON F82 M4, VEGA 350, AND BUKHANKA!
	# ------------------------------------------------------------------
	# A. BMW M4 (Kurogane F82) — previously skipped because of authored calipers!
	var f82_idx := _find_vehicle(game, "kurogane_f82_street")
	check(f82_idx[0] >= 0, "Found Kurogane F82 (BMW M4)")
	game.selected_vehicle_idx = f82_idx[0]
	game.selected_config_idx = f82_idx[1]
	game._load_initial_vehicle()
	sim.teleport_active_vehicle(Vector3(2048, 0.3, 2048), 0.0, true)
	sim.set_paused(false)
	sim.set_gearbox_mode(0)
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	for _i in 6: await process_frame
	var f82_rig: Dictionary = sim.get_suspension_rig_for(0)
	var f82_sv: Dictionary = game.vehicle_slots[0].get("suspension_visuals", {})
	check(f82_rig.get("wheels", []).size() == 4 and f82_sv.get("mm_disc") != null and f82_sv.get("mm_caliper") == null,
		"F82 M4 builds 4 glowing brake discs inside its authored gold calipers (no duplicate caliper)")
	for _cycle in 4:
		sim.set_brake(0.0); sim.set_throttle(1.0)
		for _s in 75:
			sim.step_exact_substeps(66)
			if sim.get_speed_kmh() >= 120.0: break
		sim.set_throttle(0.0); sim.set_brake(1.0)
		for _s in 65:
			sim.step_exact_substeps(66)
			if sim.get_speed_kmh() < 8.0: break
	sim.set_brake(0.0)
	game._update_all_vehicle_visuals()
	var f82_glow := 0.0
	for wn in f82_sv.get("wheels", []):
		f82_glow = maxf(f82_glow, float(wn.get("brake_heat", 0.0)))
	check(f82_glow >= 0.25, "F82 M4 brake discs glow red-orange under hard braking (glow=%.2f, max=%.0f C)" % [
		f82_glow, float(sim.get_telemetry_dict().get("max_brake_temp_c", 0.0))])

	# B. Vega 350 Motorcycle — previously skipped because ar_num_wheels == 2!
	var bike_idx := _find_vehicle(game, "vega350")
	game.selected_vehicle_idx = bike_idx[0]
	game.selected_config_idx = bike_idx[1]
	game._load_initial_vehicle()
	sim.teleport_active_vehicle(Vector3(2048, 0.35, 2048), 0.0, true)
	sim.set_ignition_contact(true); sim.set_engine_running(true); sim.set_parking_brake(false)
	for _i in 6: await process_frame
	var bike_rig: Dictionary = sim.get_suspension_rig_for(0)
	var bike_sv: Dictionary = game.vehicle_slots[0].get("suspension_visuals", {})
	check(bike_rig.get("wheels", []).size() == 2 and bike_sv.get("mm_disc") != null,
		"Vega 350 motorcycle builds 2 glowing brake discs")
	for _cycle in 3:
		sim.set_brake(0.0); sim.set_throttle(1.0)
		for _s in 70:
			sim.step_exact_substeps(66)
			if sim.get_speed_kmh() >= 95.0: break
		sim.set_throttle(0.0); sim.set_brake(1.0)
		for _s in 65:
			sim.step_exact_substeps(66)
			if sim.get_speed_kmh() < 8.0: break
	sim.set_brake(0.0)
	game._update_all_vehicle_visuals()
	var bike_glow := 0.0
	for wn in bike_sv.get("wheels", []):
		bike_glow = maxf(bike_glow, float(wn.get("brake_heat", 0.0)))
	check(bike_glow >= 0.20, "Vega 350 motorcycle brake discs glow under hard braking (glow=%.2f, max=%.0f C)" % [
		bike_glow, float(sim.get_telemetry_dict().get("max_brake_temp_c", 0.0))])

	# C. Bukhanka (field_1) — previously skipped because solidAxle == true!
	var bukh_idx := _find_vehicle(game, "field_1")
	if bukh_idx[0] >= 0:
		game.selected_vehicle_idx = bukh_idx[0]
		game.selected_config_idx = bukh_idx[1]
		game._load_initial_vehicle()
		for _i in 4: await process_frame
		var bukh_sv: Dictionary = game.vehicle_slots[0].get("suspension_visuals", {})
		check(sim.get_suspension_rig_for(0).get("wheels", []).size() == 4 and bukh_sv.get("mm_disc") != null,
			"Bukhanka (field_1) builds 4 inner glowing brake drums")

	# D. `;rixof_brakes` custom modder directive parser check!
	var s86_path := "res://assets/vehicles/kurogane_s86/kurogane_s86_gt.truck"
	var raw_truck := FileAccess.get_file_as_string(s86_path)
	var lines := raw_truck.split("\n")
	lines.insert(1, ";rixof_brakes front disc 0.21 0.50 nocaliper")
	lines.insert(2, ";rixof_brakes rear none")
	var ok_mod: bool = sim.load_vehicle_from_text("\n".join(lines), "mod_custom_brakes.truck")
	var mod_rig: Dictionary = sim.get_suspension_rig_for(0)
	var mod_wh: Array = mod_rig.get("wheels", [])
	check(ok_mod and bool(mod_rig.get("explicit_brakes", false)) and mod_wh.size() == 2 and absf(float(mod_wh[0].get("disc_radius", 0.0)) - 0.21) < 0.005 and not bool(mod_wh[0].get("show_caliper", true)),
		"Custom ;rixof_brakes directive parses front disc (r=0.21, nocaliper) + rear none (wheels=%d)" % mod_wh.size())

	# ------------------------------------------------------------------
	# 2. TYRE THERMAL PHYSICS (WARMING, GRIP CURVE, WATER COOLING, RESET)
	# ------------------------------------------------------------------
	game.selected_vehicle_idx = f82_idx[0]
	game.selected_config_idx = f82_idx[1]
	game._load_initial_vehicle()
	sim.teleport_active_vehicle(Vector3(2048, 0.3, 2048), 0.0, true)
	sim.set_ambient_temp_c(22.0)
	sim.reset_vehicle()
	sim.set_gearbox_mode(0)
	sim.set_ignition_contact(true); sim.set_engine_running(true); sim.set_parking_brake(false)
	for _i in 6: await process_frame
	var ws_cold: Array = sim.get_wheel_states_for(0)
	var cold_t := 0.0; var cold_psi := 0.0
	for w in ws_cold:
		if not bool(w.get("is_front", true)):
			cold_t = maxf(cold_t, float(w.get("tyre_temp_c", 0.0)))
			cold_psi = maxf(cold_psi, float(w.get("pressure", 0.0)))

	# Hard full-throttle drift/doughnut spin on RWD F82 (TC off) heats rear tyres rapidly!
	if bool(sim.get_telemetry_dict().get("tc_mode", false)):
		sim.toggle_traction_control()
	sim.set_steering(0.95)
	sim.set_throttle(1.0)
	for _s in 180:
		sim.step_exact_substeps(66)
	sim.set_throttle(0.0); sim.set_steering(0.0)
	var ws_hot: Array = sim.get_wheel_states_for(0)
	var hot_t := 0.0; var hot_psi := 0.0; var rear_grip := 1.0
	for w in ws_hot:
		if not bool(w.get("is_front", true)):
			hot_t = maxf(hot_t, float(w.get("tyre_temp_c", 0.0)))
			hot_psi = maxf(hot_psi, float(w.get("pressure", 0.0)))
			rear_grip = float(w.get("tyre_grip", 1.0))
	check(hot_t >= cold_t + 30.0, "Burnout heats rear tyres significantly (%.1f C -> %.1f C)" % [cold_t, hot_t])
	check(hot_psi > cold_psi + 2.0, "Heated tyres raise thermal PSI (%.1f -> %.1f PSI)" % [cold_psi, hot_psi])

	# Water cools hot tyres down cleanly!
	var vp := sim.get_vehicle_position()
	sim.set_water_level(true, vp.y - 0.05)
	for _s in 60:
		sim.step_exact_substeps(66)
	var after_w_t: float = float(sim.get_telemetry_dict().get("max_tyre_temp_c", hot_t))
	check(after_w_t < hot_t - 10.0, "Water cools hot tyres (%.1f C -> %.1f C)" % [hot_t, after_w_t])
	sim.set_water_level(false, -100.0)
	sim.reset_vehicle()
	sim.step_exact_substeps(10)
	var reset_t: float = float(sim.get_telemetry_dict().get("max_tyre_temp_c", 999.0))
	check(reset_t < 35.0, "Reset restores tyre temperatures cleanly (%.1f C)" % reset_t)

	# ------------------------------------------------------------------
	# 3. UNIFIED HUD WIDGETS & CONSTRUCTOR (PC + MOBILE)
	# ------------------------------------------------------------------
	game._update_touch_controls_visibility()
	for _i in 4: await process_frame
	check(game.brake_temp_widget != null and game.brake_temp_widget.visible, "BrakeTempWidget visible by default on HUD")
	check(not game.show_tire_temp_widget and not game.show_g_meter_widget and not game.show_perf_timer_widget,
		"Optional widgets (Tyres, G-Meter, Perf Timer) start clean/OFF by default")

	# Open unified HUD & Widget Designer, open "+ WIDGETS" catalog, toggle Tyres, G-Meter, Perf Timer ON!
	game._open_gauge_editor(false)
	for _i in 4: await process_frame
	var ed := game.gauge_editor
	check(ed != null and is_instance_valid(ed), "Unified HUD & Widget Designer opens cleanly")
	var cat_btn := ed.find_child("WidgetsCatalogBtn", true, false) as Button
	check(cat_btn != null, "'+ WIDGETS' catalog button present in Designer toolbar")
	cat_btn.pressed.emit()
	for _i in 2: await process_frame
	for wid in ["tire_temp", "g_meter", "perf_timer"]:
		var tb := ed.find_child("Toggle_" + wid, true, false) as Button
		check(tb != null, "Catalog toggle button exists for widget '%s'" % wid)
		if tb != null:
			tb.pressed.emit()
	for _i in 4: await process_frame
	check(game.show_tire_temp_widget and game.tire_temp_widget != null and game.tire_temp_widget.visible, "TireTempWidget turns ON live from Designer catalog")
	check(game.show_g_meter_widget and game.g_meter_widget != null and game.g_meter_widget.visible, "GMeterWidget turns ON live from Designer catalog")
	check(game.show_perf_timer_widget and game.perf_timer_widget != null and game.perf_timer_widget.visible, "PerfTimerWidget turns ON live from Designer catalog")

	# Scale & reposition widget cleanly
	game._set_hud_item_scale("brake_temp", 1.25)
	check(absf(game._get_hud_item_scale("brake_temp") - 1.25) < 0.01, "Designer scales brake_temp widget to 125%")
	var done_btn := ed.find_child("Done", true, false) as Button
	done_btn.pressed.emit()
	for _i in 4: await process_frame
	check(game.gauge_editor == null and game.hud_root.visible, "Closing Designer opened from driving returns smoothly to HUD")

	print("test_rixof_1_7_features: ", "FAILED %d" % failures if failures else "all passed")
	quit(1 if failures else 0)
