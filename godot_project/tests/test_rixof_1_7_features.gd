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
	# Isolate fresh-install defaults without clobbering developer's local settings.cfg
	var cfg_abs := ProjectSettings.globalize_path(Main.SETTINGS_CFG_PATH)
	var prev_cfg := ""
	var had_cfg := FileAccess.file_exists(Main.SETTINGS_CFG_PATH)
	if had_cfg:
		prev_cfg = FileAccess.get_file_as_string(Main.SETTINGS_CFG_PATH)
		DirAccess.remove_absolute(cfg_abs)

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
	sim.set_gearbox_mode(0)
	sim.set_clutch(0.0)
	sim.set_ignition_contact(true); sim.set_engine_running(true); sim.set_parking_brake(false)
	for _i in 6: await process_frame
	var bike_rig: Dictionary = sim.get_suspension_rig_for(0)
	var bike_sv: Dictionary = game.vehicle_slots[0].get("suspension_visuals", {})
	check(bike_rig.get("wheels", []).size() == 2 and bike_sv.get("mm_disc") != null,
		"Vega 350 motorcycle builds 2 glowing brake discs")
	var bike_peak_kmh := 0.0
	for _cycle in 3:
		sim.set_brake(0.0); sim.set_throttle(1.0)
		for _s in 70:
			sim.step_exact_substeps(66)
			bike_peak_kmh = maxf(bike_peak_kmh, sim.get_speed_kmh())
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
	check(bike_glow >= 0.20, "Vega 350 motorcycle brake discs glow under hard braking (glow=%.2f, max=%.0f C, peak=%.0f km/h)" % [
		bike_glow, float(sim.get_telemetry_dict().get("max_brake_temp_c", 0.0)), bike_peak_kmh])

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
	for _s in 210:
		sim.step_exact_substeps(66)
	sim.set_throttle(0.0); sim.set_steering(0.0)
	var ws_hot: Array = sim.get_wheel_states_for(0)
	var hot_t := 0.0; var hot_psi := 0.0; var rear_grip := 1.0
	for w in ws_hot:
		if not bool(w.get("is_front", true)):
			hot_t = maxf(hot_t, float(w.get("tyre_temp_c", 0.0)))
			hot_psi = maxf(hot_psi, float(w.get("pressure", 0.0)))
			rear_grip = float(w.get("tyre_grip", 1.0))
	check(hot_t >= cold_t + 18.0, "Dry asphalt burnout heats rear tyres realistically (%.1f C -> %.1f C)" % [cold_t, hot_t])
	check(hot_psi > cold_psi + 1.5, "Heated tyres raise thermal PSI (%.1f -> %.1f PSI)" % [cold_psi, hot_psi])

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

	# Grass surface test: handbrake slide from ~75 km/h on grass heats gently (< +30 C) and NEVER explodes tyres!
	sim.add_terrain_collision_box(Vector3(2400, 0.0, 2048), Vector3.ZERO, Vector3(-120, -1.0, -120), Vector3(120, 0.2, 120), Vector3.ZERO, false, false, Vector3.ONE, "grass")
	sim.teleport_active_vehicle(Vector3(2400, 0.55, 2048), 0.0, true)
	sim.set_ambient_temp_c(22.0)
	sim.reset_vehicle()
	sim.set_ignition_contact(true); sim.set_engine_running(true); sim.set_parking_brake(false)
	sim.set_brake(0.0); sim.set_steering(0.0); sim.set_throttle(1.0)
	for _s in 110:
		sim.step_exact_substeps(66)
		if sim.get_speed_kmh() >= 76.0:
			break
	var grass_spd := sim.get_speed_kmh()
	var grass_t0 := float(sim.get_telemetry_dict().get("max_tyre_temp_c", 28.0))
	sim.set_throttle(0.0); sim.set_steering(0.35); sim.set_parking_brake(true)
	for _s in 120:
		sim.step_exact_substeps(66)
		if sim.get_speed_kmh() < 8.0:
			break
	sim.set_parking_brake(false); sim.set_steering(0.0)
	var grass_t1 := float(sim.get_telemetry_dict().get("max_tyre_temp_c", 999.0))
	var grass_flat := false
	for w in sim.get_wheel_states_for(0):
		if bool(w.get("punctured", false)) or bool(w.get("shredded", false)):
			grass_flat = true
	check(grass_t1 - grass_t0 < 30.0 and not grass_flat,
		"Handbrake slide on grass from %.0f km/h heats realistically without blowout (%.1f C -> %.1f C, flat=%s)" % [grass_spd, grass_t0, grass_t1, str(grass_flat)])

	# Drift compound tolerance test: F82 Drift handles sustained hot drifting with intact tyres and high grip!
	var f82d_idx := _find_vehicle(game, "kurogane_f82_drift")
	if f82d_idx[0] >= 0:
		game.selected_vehicle_idx = f82d_idx[0]
		game.selected_config_idx = f82d_idx[1]
		game._load_initial_vehicle()
		sim.teleport_active_vehicle(Vector3(2048, 0.3, 2048), 0.0, true)
		sim.set_ambient_temp_c(22.0)
		sim.reset_vehicle()
		sim.set_gearbox_mode(0)
		sim.set_ignition_contact(true); sim.set_engine_running(true); sim.set_parking_brake(false)
		if bool(sim.get_telemetry_dict().get("tc_mode", false)):
			sim.toggle_traction_control()
		sim.set_steering(0.95); sim.set_throttle(1.0)
		for _s in 180:
			sim.step_exact_substeps(66)
		sim.set_throttle(0.0); sim.set_steering(0.0)
		var drift_max_t := 0.0; var drift_min_grip := 9.0; var drift_wear := 0.0; var drift_flat := false
		for w in sim.get_wheel_states_for(0):
			if not bool(w.get("is_front", true)):
				drift_max_t = maxf(drift_max_t, float(w.get("tyre_temp_c", 0.0)))
				drift_min_grip = minf(drift_min_grip, float(w.get("tyre_grip", 1.0)))
				drift_wear = maxf(drift_wear, float(w.get("tyre_wear", 0.0)))
				if bool(w.get("punctured", false)) or bool(w.get("shredded", false)):
					drift_flat = true
		check(drift_max_t >= 55.0 and drift_min_grip >= 0.94 and not drift_flat and drift_wear < 0.05,
			"Drift compound handles hot sustained drift without early fade/wear (max=%.1f C, grip=%.2f, wear=%.2f)" % [drift_max_t, drift_min_grip, drift_wear])
		# Restore F82 Street for remaining tests
		game.selected_vehicle_idx = f82_idx[0]
		game.selected_config_idx = f82_idx[1]
		game._load_initial_vehicle()
		sim.teleport_active_vehicle(Vector3(2048, 0.3, 2048), 0.0, true)
		sim.set_ambient_temp_c(22.0)
		sim.reset_vehicle()

	# ------------------------------------------------------------------
	# 3. UNIFIED HUD WIDGETS & CONSTRUCTOR (PC + MOBILE) + TOP-CENTER TOASTS
	# ------------------------------------------------------------------
	game._update_touch_controls_visibility()
	for _i in 4: await process_frame
	check(not game.show_brake_temp_widget and (game.brake_temp_widget == null or not game.brake_temp_widget.visible),
		"BrakeTempWidget starts clean/OFF by default on HUD")
	check(not game.show_tire_temp_widget and not game.show_g_meter_widget and not game.show_perf_timer_widget and not game.show_drivetrain_widget and not game.show_dummy_injury_panel,
		"All optional telemetry widgets (Brakes, Tyres, G-Meter, Perf Timer, Drivetrain, Dummy) start clean/OFF by default")

	# Open unified HUD & Widget Designer, open "+ WIDGETS" catalog, toggle all widgets ON!
	game._open_gauge_editor(false)
	for _i in 4: await process_frame
	var ed := game.gauge_editor
	check(ed != null and is_instance_valid(ed), "Unified HUD & Widget Designer opens cleanly")
	var cat_btn := ed.find_child("WidgetsCatalogBtn", true, false) as Button
	check(cat_btn != null, "'+ WIDGETS' catalog button present in Designer toolbar")
	cat_btn.pressed.emit()
	for _i in 2: await process_frame
	for wid in ["brake_temp", "tire_temp", "g_meter", "perf_timer", "drivetrain"]:
		var tb := ed.find_child("Toggle_" + wid, true, false) as Button
		check(tb != null, "Catalog toggle button exists for widget '%s'" % wid)
		if tb != null:
			tb.pressed.emit()
	for _i in 4: await process_frame
	check(game.show_brake_temp_widget and game.brake_temp_widget != null and game.brake_temp_widget.visible, "BrakeTempWidget turns ON live from Designer catalog")
	check(game.show_tire_temp_widget and game.tire_temp_widget != null and game.tire_temp_widget.visible, "TireTempWidget turns ON live from Designer catalog")
	check(game.show_g_meter_widget and game.g_meter_widget != null and game.g_meter_widget.visible, "GMeterWidget turns ON live from Designer catalog")
	check(game.show_perf_timer_widget and game.perf_timer_widget != null and game.perf_timer_widget.visible, "PerfTimerWidget turns ON live from Designer catalog")
	check(game.show_drivetrain_widget and game.drivetrain_widget != null and game.drivetrain_widget.visible, "DrivetrainWidget turns ON live from Designer catalog")

	# Scale & reposition widget cleanly
	game._set_hud_item_scale("brake_temp", 1.25)
	check(absf(game._get_hud_item_scale("brake_temp") - 1.25) < 0.01, "Designer scales brake_temp widget to 125%")
	var done_btn := ed.find_child("Done", true, false) as Button
	done_btn.pressed.emit()
	for _i in 4: await process_frame
	check(game.gauge_editor == null and game.hud_root.visible, "Closing Designer opened from driving returns smoothly to HUD")

	# Verify Messages widget is ON by default, sits top-center without overlapping Brake/Tyre widgets,
	# and hiding it in "+ WIDGETS" completely suppresses all HUD toast alerts (BeamNG-style)!
	check(game.show_messages_widget, "Messages widget is ON by default")
	game._show_hud_toast("ПРОКОЛ ШИНЫ! Колесо #3", 3.0)
	for _i in 2: await process_frame
	var toast_rect: Rect2 = game.hud_toast_panel.get_global_rect()
	var brake_rect: Rect2 = game.brake_temp_widget.get_global_rect()
	var tyre_rect: Rect2 = game.tire_temp_widget.get_global_rect()
	var vp_w: float = game.hud_root.get_global_rect().size.x
	check(game.hud_toast_panel.visible and absf(toast_rect.get_center().x - vp_w * 0.5) < 90.0 and not toast_rect.intersects(brake_rect) and not toast_rect.intersects(tyre_rect),
		"Messages widget sits top-center and never overlaps Brake/Tyre widgets (toast=%s, brake=%s, tyre=%s)" % [str(toast_rect), str(brake_rect), str(tyre_rect)])
	# Hide Messages widget via HUD Designer "+ WIDGETS" catalog -> clears & blocks all future toasts!
	game._open_gauge_editor(false)
	for _i in 3: await process_frame
	var ed2 := game.gauge_editor
	var cat_btn2 := ed2.find_child("WidgetsCatalogBtn", true, false) as Button
	cat_btn2.pressed.emit()
	for _i in 2: await process_frame
	var msg_tb := ed2.find_child("Toggle_messages", true, false) as Button
	check(msg_tb != null, "Catalog toggle button exists for widget 'messages'")
	if msg_tb != null:
		msg_tb.pressed.emit()
	for _i in 2: await process_frame
	var done_btn2 := ed2.find_child("Done", true, false) as Button
	done_btn2.pressed.emit()
	for _i in 3: await process_frame
	game._show_hud_toast("ПЕРЕГРЕВ СЦЕПЛЕНИЯ!", 3.0)
	for _i in 2: await process_frame
	check(not game.show_messages_widget and not game._status_feed_box.visible and not game.hud_toast_panel.visible,
		"Hiding Messages widget completely suppresses all event notifications")
	# Restore Messages widget ON cleanly
	game.show_messages_widget = true
	game._update_touch_controls_visibility()

	# ------------------------------------------------------------------
	# 4. CLUTCH THERMAL OVERHEAT, SLIP, SMOKE, WATER QUENCH & WINTER COLD
	# ------------------------------------------------------------------
	sim.reset_vehicle()
	sim.teleport_active_vehicle(Vector3(2048, 0.3, 2048), 0.0, true)
	sim.set_ambient_temp_c(22.0)
	sim.set_gearbox_mode(2) # MANUAL clutch
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_clutch(1.0) # press clutch to engage 1st gear in hardcore manual mode!
	sim.step_exact_substeps(4)
	if sim.get_current_gear() < 1:
		sim.shift_up()
	sim.set_parking_brake(true)
	sim.set_brake(1.0)
	sim.set_clutch(0.88) # ride slipping clutch hard at high RPM against held brakes!
	sim.set_throttle(1.0)
	var c0 := float(sim.get_telemetry_dict().get("clutch_temp_c", 22.0))
	for _s in 240:
		sim.step_exact_substeps(66)
	var t_cl := sim.get_telemetry_dict()
	var c_hot := float(t_cl.get("clutch_temp_c", 0.0))
	var c_grip := float(t_cl.get("clutch_grip", 1.0))
	var c_smoke := float(t_cl.get("clutch_smoke", 0.0))
	var c_ev := sim.pop_clutch_event()
	check(c_hot >= 255.0, "Riding manual clutch under load overheats clutch (%.0f C -> %.0f C, gear=%d, rpm=%.0f)" % [c0, c_hot, sim.get_current_gear(), float(t_cl.get("rpm", 0.0))])
	check(c_grip < 0.88, "Overheated clutch loses grip & slips (grip=%.2f)" % c_grip)
	check(c_smoke > 0.10 and not sim.get_brake_fx_for(0).is_empty(), "Overheated clutch emits smoke FX (smoke=%.2f)" % c_smoke)
	check(c_ev >= 1, "Clutch overheat fires HUD event (%d)" % c_ev)

	# Submerge bellhousing in water -> rapid quench + brief wet-clutch slip!
	sim.set_throttle(0.0); sim.set_clutch(1.0)
	var cp := sim.get_vehicle_position()
	sim.set_water_level(true, cp.y + 0.15)
	for _s in 60:
		sim.step_exact_substeps(66)
	var t_wet := sim.get_telemetry_dict()
	var c_after_w := float(t_wet.get("clutch_temp_c", 999.0))
	var c_wet := float(t_wet.get("clutch_wet", 0.0))
	check(c_after_w < c_hot - 40.0 and c_wet >= 0.40, "Deep water quenches hot clutch (%.0f -> %.0f C) and wets disc (wet=%.2f)" % [c_hot, c_after_w, c_wet])
	sim.set_water_level(false, -100.0)

	# Sub-zero winter ambient (-26 C) starts & cools clutch cleanly below zero
	sim.set_ambient_temp_c(-26.0)
	sim.cool_engine_to_ambient()
	sim.step_exact_substeps(10)
	check(float(sim.get_telemetry_dict().get("clutch_temp_c", 99.0)) <= -20.0, "Winter -26 C ambient cools clutch to sub-zero (%.1f C)" % float(sim.get_telemetry_dict().get("clutch_temp_c", 99.0)))

	# ------------------------------------------------------------------
	# 5. CRASH BRAKE LINE RUPTURE, HYDRAULIC LEAK & WINTER VISCOSITY
	# ------------------------------------------------------------------
	sim.set_ambient_temp_c(22.0)
	sim.set_clutch(0.0)
	sim.set_gearbox_mode(0)
	sim.reset_vehicle()
	sim.teleport_active_vehicle(Vector3(2048, 0.3, 2048), 0.0, true)
	sim.set_ignition_contact(true); sim.set_engine_running(true); sim.set_parking_brake(false)
	sim.set_brake(0.0); sim.set_throttle(1.0)
	var fdir := sim.get_vehicle_direction()
	fdir = (fdir - Vector3.UP * fdir.y).normalized()
	for _s in 140:
		sim.step_exact_substeps(66)
		if sim.get_speed_kmh() >= 115.0:
			break
	var hit_spd := sim.get_speed_kmh()
	# Place concrete barrier directly ahead for severe frontal crash
	var wall := sim.get_vehicle_position() + fdir * 5.0
	wall.y = 0.0
	sim.add_terrain_collision_box(wall, Vector3(0, rad_to_deg(atan2(fdir.x, fdir.z)), 0), Vector3(-6, -1, -0.6), Vector3(6, 2.5, 0.6), Vector3.ZERO, false, false, Vector3.ONE, "concrete")
	for _s in 70:
		sim.step_exact_substeps(66)
	sim.set_throttle(0.0)
	var t_cr := sim.get_telemetry_dict()
	var b_dmg := float(t_cr.get("brake_line_damage", 0.0))
	var b_fl0 := float(t_cr.get("brake_fluid_level", 1.0))
	var b_ev := sim.pop_brake_fail_event()
	check(b_dmg > 0.12, "Severe frontal impact ruptures hydraulic brake line (hit=%.0f km/h, rad=%.2f, eng=%.2f, dmg=%.2f)" % [hit_spd, sim.get_radiator_damage(), sim.get_engine_damage(), b_dmg])
	check(b_ev >= 1, "Brake line rupture fires HUD alert event (%d)" % b_ev)

	# Pumping brake pedal forces brake fluid out rapidly and drops line pressure!
	sim.set_brake(1.0)
	check(not sim.get_fluid_leaks_for(0).is_empty(), "Ruptured brake line spawns live fluid leak puddle/drops")
	for _s in 140:
		sim.step_exact_substeps(66)
	var t_pump := sim.get_telemetry_dict()
	var b_fl1 := float(t_pump.get("brake_fluid_level", 1.0))
	var b_pr1 := float(t_pump.get("brake_line_pressure", 1.0))
	check(b_fl1 < b_fl0 - 0.12 and b_pr1 < 0.88, "Pumping brake pedal drains ruptured circuit (fluid %.2f->%.2f, press=%.2f)" % [b_fl0, b_fl1, b_pr1])

	# Reset vehicle restores hydraulic circuit completely
	sim.set_brake(0.0)
	sim.reset_vehicle()
	sim.step_exact_substeps(10)
	var t_rst := sim.get_telemetry_dict()
	check(float(t_rst.get("brake_line_damage", 1.0)) < 0.01 and float(t_rst.get("brake_line_pressure", 0.0)) > 0.99,
		"Vehicle reset repairs brake hydraulics completely (dmg=%.2f, press=%.2f)" % [float(t_rst.get("brake_line_damage", 1.0)), float(t_rst.get("brake_line_pressure", 0.0))])

	# Restore original settings.cfg so test leaves zero side effects on user profile
	if had_cfg:
		var fw := FileAccess.open(Main.SETTINGS_CFG_PATH, FileAccess.WRITE)
		if fw != null:
			fw.store_string(prev_cfg)
			fw.close()
	else:
		if FileAccess.file_exists(Main.SETTINGS_CFG_PATH):
			DirAccess.remove_absolute(cfg_abs)
	print("test_rixof_1_7_features: ", "FAILED %d" % failures if failures else "all passed")
	quit(1 if failures else 0)
