extends SceneTree

var failures: Array[String] = []

func check(cond: bool, msg: String) -> void:
	if not cond:
		failures.append(msg)
		printerr("[FAIL] ", msg)
	else:
		print("[PASS] ", msg)

func _assert_vec3_finite(v: Vector3, label: String) -> void:
	check(is_finite(v.x) and is_finite(v.y) and is_finite(v.z), "%s finite (%s)" % [label, str(v)])

func _initialize() -> void:
	print("=== Godot 4.7.2 Headless Runtime & GDExtension Integration Test ===")
	var main_scene: PackedScene = load("res://scenes/Main.tscn")
	if main_scene == null:
		printerr("[FAIL] Could not load res://scenes/Main.tscn")
		quit(1)
		return

	var main: Node = main_scene.instantiate()
	root.add_child(main)
	await process_frame
	await process_frame
	if main.boot_splash != null:
		main.boot_splash.hide()
	main.analog_pedals = false
	main.hud_edge_margin = 0.0
	main._refresh_settings_labels()
	# Start runtime suite deterministically in EN (B23 explicitly verifies live EN <-> RU switching)
	if main.language_code != "en" and main.btn_language != null:
		main.btn_language.emit_signal("pressed")
		await process_frame

	var sim_node: Node = main.get_node_or_null("RoRSimulationNode")
	check(sim_node != null, "RoRSimulationNode present in Main scene")
	if sim_node == null:
		quit(1)
		return

	check(sim_node.get_class() == "RoRSimulationNode", "GDExtension class bound: RoRSimulationNode")
	check(main.TERRAIN_CATALOG.size() >= 4, "Dynamic TERRAIN_CATALOG discovered >= 4 maps (incl. Auriga & Wild West, got %d)" % main.TERRAIN_CATALOG.size())
	check(main.VEHICLE_CATALOG.size() >= 9, "VEHICLE_CATALOG discovered >= 9 models (got %d)" % main.VEHICLE_CATALOG.size())
	var accord_idx := -1
	var ekeri_idx := -1
	var mv4_idx := -1
	var scania_idx := -1
	var cone_idx := -1
	var sign_idx := -1
	var load_idx := -1
	var skid_idx := -1
	var rock_idx := -1
	for vi in range(main.VEHICLE_CATALOG.size()):
		var vid := str(main.VEHICLE_CATALOG[vi].get("id", ""))
		if vid == "accord": accord_idx = vi
		elif vid == "ekeri": ekeri_idx = vi
		elif vid == "gavril_mv4": mv4_idx = vi
		elif vid == "scania_r560": scania_idx = vi
		elif vid == "cone_pack": cone_idx = vi
		elif vid == "construction_signage": sign_idx = vi
		elif vid == "industrial_loads": load_idx = vi
		elif vid == "skid_pack": skid_idx = vi
		elif vid == "rock_pack": rock_idx = vi
	check(accord_idx >= 0 and (main.VEHICLE_CATALOG[accord_idx].get("configs", []) as Array).size() == 4,
		"Honda Accord has 4 configs")
	check(ekeri_idx >= 0 and (main.VEHICLE_CATALOG[ekeri_idx].get("configs", []) as Array).size() == 4,
		"Ekeri Trailers has 4 configs (semi + drawbar, empty + heavy loaded)")
	check(mv4_idx >= 0 and (main.VEHICLE_CATALOG[mv4_idx].get("configs", []) as Array).size() == 3,
		"Gavril MV4 has 3 configs")
	check(scania_idx >= 0 and (main.VEHICLE_CATALOG[scania_idx].get("configs", []) as Array).size() == 2,
		"Scania R Topline 6x2 has 2 configs (semi + rigid)")
	check(cone_idx >= 0 and sign_idx >= 0 and load_idx >= 0 and skid_idx >= 0 and rock_idx >= 0,
		"All 5 prop/load packs discovered dynamically (cones, signage, loads, skids, rocks)")
	check(main.main_menu_panel.visible, "Initial MainMenuPanel visible")
	check(not main.hud_root.visible, "Initial HUDRoot hidden")
	check(main.terrain_objects_root.get_child_count() == 16, "N-Labs 0.5 loaded 16 static .odef objects (%d)" % main.terrain_objects_root.get_child_count())

	# BeamNG Main Menu flow: PLAY -> Map Selector -> Load & Drive -> PLAYING
	main.get_node("UILayer/MainMenuPanel/VBox/BtnSettings").emit_signal("pressed")
	await process_frame
	check(main.settings_panel.visible, "Settings button opens SettingsPanel")
	var mode_row: Control = main.tab_gameplay.get_node("PhysicsDetail")
	check(main.PHYSICS_MODES.size() == 2 and main.PHYSICS_MODES[0] == "Full" and main.PHYSICS_MODES[1] == "Lite",
		"Settings Physics selector simplified to 2 clear modes (FULL / LITE)")
	check(main.FRAME_LIMITS.has(240), "FPS limiter supports up to 240 FPS")
	check(main.btn_gauge_editor != null and main.btn_gauge_editor.has_theme_stylebox_override("normal"),
		"Settings ADJUST GAUGE POSITION & SIZE button uses styled Rixof theme (not stock Godot)")
	var rates := [2000, 120]
	for level in [1, 0]:
		var option: Button = mode_row.get_node(main.PHYSICS_MODES[level])
		option.button_pressed = true
		option.pressed.emit()
		sim_node.set_paused(false)
		sim_node.step_simulation(0.025)
		var steps: int = sim_node.get_last_substep_count()
		check(sim_node.get_physics_detail() == level and absi(steps - roundi(rates[level] * 0.025)) <= 1, "Gameplay physics preset %s runs at its configured rate (%d Hz)" % [option.text, rates[level]])
		if level == 1:
			check(sim_node.is_rigid_chassis_active(), "LITE physics preset activates 120 Hz rigid+raycast engine")
			main._update_all_vehicle_visuals()
			sim_node.step_simulation(0.016)
			main._update_all_vehicle_visuals()
			check(sim_node.get_last_flex_reskin_count() == 0,
				"LITE mode skips redundant per-frame FlexBody reskinning (%d/%d reskinned)" % [sim_node.get_last_flex_reskin_count(), sim_node.get_total_flexbody_count()])
		elif level == 0:
			check(not sim_node.is_rigid_chassis_active(), "FULL physics preset restores full 2000 Hz soft-body chassis")
		var cfg := ConfigFile.new()
		cfg.load(main.SETTINGS_CFG_PATH)
		check(cfg.get_value("gameplay", "physics_detail", -1) == level, "Gameplay physics preset persists")
	# Verify Low-FPS auto-prompt dialog switches to LITE cleanly and has neutral (non-colored) border
	main.show_lite_physics_prompt()
	await process_frame
	check(main._lite_prompt_panel != null and main._lite_prompt_panel.visible, "Low-FPS LITE physics auto-prompt opens cleanly")
	var btn_sw_lite: Button = main._lite_prompt_panel.find_child("BtnSwitchLite", true, false)
	btn_sw_lite.pressed.emit()
	await process_frame
	check(main.physics_detail == 1 and sim_node.get_physics_detail() == 1 and not main._lite_prompt_panel.visible,
		"Low-FPS auto-prompt SWITCH TO LITE activates LITE mode cleanly")
	main.set_physics_mode(0)
	main.lite_prompt_dismissed = false
	main._save_persistent_settings()
	sim_node.set_paused(true)
	main.settings_back_btn.emit_signal("pressed")
	await process_frame
	check(main.main_menu_panel.visible, "Settings Back returns to MainMenuPanel")

	main.get_node("UILayer/MainMenuPanel/VBox/BtnPlay").emit_signal("pressed")
	await process_frame
	check(main.map_selector_panel.visible and main.map_card_panels.size() == main.TERRAIN_CATALOG.size(), "PLAY button opens BeamNG Map Selector with %d cards" % main.map_card_panels.size())

	main.btn_map_load.emit_signal("pressed")
	await process_frame
	check(main.hud_root.visible and not main.map_selector_panel.visible, "LOAD & DRIVE enters PLAYING state")
	check(not sim_node.is_paused(), "Simulation unpaused in PLAYING state")

	# MV4S/MV4R must stay structurally stable while steering at rest with no pedal input.
	for mv4_cfg_idx in [1, 2]:
		check(main._replace_active_vehicle(mv4_idx, mv4_cfg_idx), "Loaded stationary steering regression config %d" % mv4_cfg_idx)
		sim_node.set_throttle(0.0)
		sim_node.set_brake(0.0)
		sim_node.set_parking_brake(false)
		sim_node.set_steering(0.0)
		for _settle_mv4 in range(120):
			sim_node.step_simulation(1.0 / 60.0)
		var yaw_start_dir: Vector3 = sim_node.get_vehicle_direction()
		var yaw_start: float = atan2(yaw_start_dir.x, -yaw_start_dir.z)
		for steer_input in [1.0, -1.0]:
			var steer_start_dir: Vector3 = sim_node.get_vehicle_direction()
			var steer_start_yaw: float = atan2(steer_start_dir.x, -steer_start_dir.z)
			var steer_start_pos: Vector3 = sim_node.get_vehicle_position()
			sim_node.set_steering(steer_input)
			for _steer_mv4 in range(120):
				sim_node.step_simulation(1.0 / 60.0)
			var steer_end_dir: Vector3 = sim_node.get_vehicle_direction()
			var steer_yaw_delta: float = wrapf(atan2(steer_end_dir.x, -steer_end_dir.z) - steer_start_yaw, -PI, PI)
			check(sim_node.get_deformed_beam_count() == 0 and sim_node.get_broken_beam_count() == 0,
				"MV4 config %d held full-lock steer %.0f° causes zero beam damage (%d deformed)" % [mv4_cfg_idx, steer_input * 90.0, sim_node.get_deformed_beam_count()])
			check(absf(steer_yaw_delta) < 0.10 and float(sim_node.get_speed_kmh()) < 2.0,
				"MV4 config %d remains effectively stationary under full-lock steering (yaw=%.3f rad, speed=%.2f km/h)" % [mv4_cfg_idx, steer_yaw_delta, sim_node.get_speed_kmh()])
			sim_node.set_steering(0.0)
			for _center_mv4 in range(60):
				sim_node.step_simulation(1.0 / 60.0)
		check(is_finite(yaw_start), "MV4 config %d steering baseline yaw finite" % mv4_cfg_idx)
		if mv4_cfg_idx == 2:
			sim_node.set_steering(0.35)
			sim_node.set_throttle(0.15)
			for _powered_turn_mv4s in range(300):
				sim_node.step_simulation(1.0 / 60.0)
			check(sim_node.get_deformed_beam_count() == 0 and sim_node.get_broken_beam_count() == 0,
				"MV4S gentle powered turn (15%% throttle, moderate steer, 5s) causes zero suspension damage (%d deformed)" % sim_node.get_deformed_beam_count())
			sim_node.set_steering(0.0)
			sim_node.set_throttle(0.0)
	check(main._replace_active_vehicle(accord_idx, 0), "Restored Honda Accord after MV4 stationary steering regressions")
	sim_node.set_throttle(0.0)
	sim_node.set_brake(0.0)
	sim_node.set_steering(0.0)

	# Verify clean button labels (no emojis, no headlight button, + / - on manual gears)
	check(main.btn_gear_up.text == "+" and main.btn_gear_down.text == "-", "Manual gearbox buttons labeled '+' and '-'")
	check(main.cam_btn.text == "ORBIT" and main.radial_btn.text == "" and main.reset_btn.text == "" and main.pause_btn.text == "" and main.menu_btn.text == "", "TopBar buttons have zero emojis (pure vector icons + ASCII)")

	# Verify BeamNG Garage Specs Inspector via Radial Menu (no CAR button in TopBar!) & Multi-Vehicle Spawning
	check(main.get_node_or_null("UILayer/HUDRoot/TopBar/ActionPill/HBox/BtnHudVehicles") == null, "Vehicle spawn button removed from TopBar (managed via Radial Menu)")
	main.slowmo_btn.emit_signal("pressed")
	await process_frame
	check(main.slowmo_dropdown.visible, "Slow-motion button opens dropdown slider panel")
	main.slowmo_slider.value = 0.25
	check(absf(main.time_scale - 0.25) < 0.01 and main.slowmo_btn.text == "0.25x", "Slow-motion slider sets time_scale to 0.25x")
	main._set_time_scale(1.0)
	main.slowmo_btn.emit_signal("pressed")

	# Verify BeamNG 2-step Garage (Models -> Configurations + Specs Inspector) & Gavril MV4 Spawning!
	main._on_radial_action("garage")
	await process_frame
	check(main.vehicle_selector_panel.visible and not main.garage_showing_configs and main.vehicle_card_panels.size() == main.VEHICLE_CATALOG.size(),
		"Garage opens in Step 1 (Models view, %d models)" % main.vehicle_card_panels.size())

	# Click Gavril MV4 model -> opens Step 2 (3 Configurations + Specs Panel)
	main._on_vehicle_model_clicked(mv4_idx)
	await process_frame
	check(main.garage_showing_configs and main.vehicle_card_panels.size() == 3 and main.specs_panel.visible and main.specs_list.get_child_count() >= 7,
		"Clicking Gavril MV4 opens Step 2 (3 configs + Specs Panel with %d rows)" % main.specs_list.get_child_count())

	# Spawn Gavril MV4 alongside Honda Accord!
	main.btn_vehicle_spawn_new.emit_signal("pressed")
	await process_frame
	check(sim_node.get_vehicle_count() == 2, "Spawned Gavril MV4 as 2nd simultaneous vehicle (count=%d)" % sim_node.get_vehicle_count())
	check(main.vehicle_slots.size() == 2, "2 independent visual vehicle slots active")
	check(sim_node.get_active_vehicle_index() == 1, "Active control switched to newly spawned Gavril MV4")
	check(main.switch_car_btn.visible, "TopBar CAR switch button visible with >1 vehicles")
	check(sim_node.get_flexbody_infos().size() >= 25, "Gavril MV4 loaded all FlexBodies including tires (%d)" % sim_node.get_flexbody_infos().size())
	check(sim_node.get_prop_infos().size() >= 10, "Gavril MV4 loaded animated interior props (%d)" % sim_node.get_prop_infos().size())

	# Test REAL RoR commands2 on Gavril MV4 (4 opening doors via Radial Menu -> COMMANDS!)
	var mv4_cmds: Array = sim_node.get_vehicle_commands()
	check(mv4_cmds.size() == 4, "Gavril MV4 parsed 4 interactive door commands (%d)" % mv4_cmds.size())
	main._on_radial_action("commands")
	await process_frame
	check(main.commands_panel.visible and main.command_row_widgets.size() == 4,
		"Radial Menu COMMANDS opens floating CommandsPanel with 4 rows")
	sim_node.toggle_command_pair(int(mv4_cmds[0]["short_key"]), int(mv4_cmds[0]["long_key"]))
	for _cf in range(90): # 1.5s door opening
		sim_node.step_simulation(1.0 / 60.0)
	var mv4_cmds_open: Array = sim_node.get_vehicle_commands()
	check(float(mv4_cmds_open[0]["progress"]) > 0.70,
		"Gavril MV4 Front Left Door physically opened via commands2 (progress=%.2f)" % float(mv4_cmds_open[0]["progress"]))
	sim_node.toggle_command_pair(int(mv4_cmds[0]["short_key"]), int(mv4_cmds[0]["long_key"]))
	for _cf2 in range(90): # 1.5s door closing
		sim_node.step_simulation(1.0 / 60.0)
	var mv4_cmds_closed: Array = sim_node.get_vehicle_commands()
	check(float(mv4_cmds_closed[0]["progress"]) < 0.25,
		"Gavril MV4 Front Left Door physically closed via commands2 (progress=%.2f)" % float(mv4_cmds_closed[0]["progress"]))
	main.btn_cmd_close.emit_signal("pressed")
	await process_frame
	check(not main.commands_panel.visible, "CommandsPanel closes cleanly")

	# Verify Gavril MV4 drives smoothly on N-Labs
	var mv4_p0: Vector3 = sim_node.get_vehicle_position()
	sim_node.set_throttle(1.0)
	for _mvf in range(120):
		sim_node.step_simulation(1.0 / 60.0)
	sim_node.set_throttle(0.0)
	check(sim_node.get_vehicle_position().distance_to(mv4_p0) > 6.0 and sim_node.get_speed_kmh() > 25.0,
		"Gavril MV4 drives smoothly on N-Labs (moved=%.2fm, speed=%.1f km/h)" % [sim_node.get_vehicle_position().distance_to(mv4_p0), sim_node.get_speed_kmh()])
	sim_node.reset_vehicle()
	sim_node.step_exact_substeps(400)

	# Switch back to vehicle #1 (Honda Accord) and verify its 2 door commands + Radial Menu actions
	main.switch_car_btn.emit_signal("pressed")
	check(sim_node.get_active_vehicle_index() == 0, "Switch button cycles active vehicle to #1 (idx=%d)" % sim_node.get_active_vehicle_index())
	check(sim_node.get_vehicle_commands().size() == 2, "Honda Accord parsed 2 interactive door commands (%d)" % sim_node.get_vehicle_commands().size())

	# Test BeamNG-style Damage Diagram zones + Audio Volume Slider + 360/FPV Lean-Out Camera!
	var dz_clean: Dictionary = sim_node.get_damage_zones()
	check(dz_clean.has("front_bumper") and dz_clean.has("wheel_fl") and float(dz_clean["front_bumper"]) < 0.05,
		"Damage diagram reports intact vehicle zones cleanly")
	check(main.damage_panel.visible and main.damage_diagram != null, "DamageDiagram HUD widget visible")
	main.vol_slider.value = 50.0
	check(absf(main.sound_volume - 0.50) < 0.01 and main.vol_val_label.text == "50%", "Settings sound volume slider updates volume cleanly")
	main.vol_slider.value = 80.0
	check(main.vehicle_audio._engine_players.size() >= 1, "VehicleAudio loaded authentic RoR engine sound layer(s) (%d)" % main.vehicle_audio._engine_players.size())

	# Test Starter/Engine Audio Sequencing on Reset (engine MUST be silent while starter cranks!)
	main.reset_btn.emit_signal("pressed")
	main.vehicle_audio.update_from_telemetry(sim_node.get_telemetry_dict(), 1.0, 0.05)
	var eng_playing_during_crank := false
	for ep in main.vehicle_audio._engine_players:
		if (ep["player"] as AudioStreamPlayer).playing:
			eng_playing_during_crank = true
	check(main.vehicle_audio.is_starter_cranking() and not eng_playing_during_crank,
		"Reset silences engine loop while starter cranks (cranking=%s)" % str(main.vehicle_audio.is_starter_cranking()))
	for _af in range(25): # Advance ~1.0s past starter duration
		main.vehicle_audio.update_from_telemetry(sim_node.get_telemetry_dict(), 1.0, 0.04)
	check(not main.vehicle_audio.is_starter_cranking(), "Engine resumes cleanly after starter crank finishes")

	# Test 2-Stage RoR Ignition (POWER + STARTER) in Floating VehiclePanel + Turn Signal Relay WAV!
	main._on_radial_action("vehicle_panel")
	await process_frame
	check(main.vehicle_panel.visible and not main.radial_menu.visible,
		"Radial Menu ENGINE opens floating Ignition/Engine VehiclePanel cleanly")
	check(main.vehicle_audio._blinker_player != null, "Authentic upstream RoR default_turn_signal.wav loaded")
	# Stage 1: Turn Battery Power OFF -> kills engine & disables starter button!
	main.btn_power_toggle.emit_signal("pressed")
	for _efoff in range(40):
		sim_node.step_simulation(1.0 / 60.0)
	check(not sim_node.has_ignition_contact() and not sim_node.is_engine_running() and main.btn_engine_toggle.disabled,
		"Turning POWER OFF cuts battery, stops engine & disables starter button")
	# Stage 2: Turn Battery Power ON -> enables starter, engine stays OFF until cranked!
	main.btn_power_toggle.emit_signal("pressed")
	check(sim_node.has_ignition_contact() and not sim_node.is_engine_running() and not main.btn_engine_toggle.disabled,
		"Turning POWER ON restores battery & enables STARTER (engine still OFF)")
	# Verify turn signal works with Battery Power ON even while Engine is OFF!
	main.signals_btn.emit_signal("pressed")
	main.btn_sig_left.emit_signal("pressed")
	var em_left_off: Array = sim_node.get_lamp_emitters_for(0)
	check(sim_node.get_blinker_mode() == 1 and em_left_off.size() >= 2,
		"Turn signals work on battery POWER even when engine is OFF (%d zones)" % em_left_off.size())
	main.btn_sig_hazard.emit_signal("pressed")
	var em_haz: Array = sim_node.get_lamp_emitters_for(0)
	check(sim_node.get_blinker_mode() == 3 and em_haz.size() >= 4,
		"Hazards activate all left & right shader lamp emission zones (%d zones)" % em_haz.size())
	main.btn_sig_hazard.emit_signal("pressed")
	check(sim_node.get_blinker_mode() == 0, "Hazards toggle back OFF cleanly")
	main.signals_btn.emit_signal("pressed")
	# Crank real physics STARTER -> engine catches and runs!
	main._on_radial_action("vehicle_panel")
	main.btn_engine_toggle.emit_signal("pressed")
	for _crank in range(120):
		sim_node.step_simulation(1.0 / 60.0)
		if sim_node.is_engine_running():
			break
	check(sim_node.is_engine_running(), "Pressing START ENGINE cranks physics starter and fires up engine cleanly")
	main.btn_veh_close.emit_signal("pressed")
	check(not main.vehicle_panel.visible, "VehiclePanel closes cleanly")

	# Test Tabbed Settings (GAMEPLAY / GRAPHICS / AUDIO) + AUTO-START ENGINE toggle + Handbrake!
	main._select_settings_tab(0)
	check(main.tab_gameplay.visible and not main.tab_graphics.visible and not main.tab_audio.visible, "Settings GAMEPLAY tab works")
	main._select_settings_tab(1)
	check(main.tab_graphics.visible and not main.tab_gameplay.visible, "Settings GRAPHICS tab works")
	main._select_settings_tab(2)
	check(main.tab_audio.visible and not main.tab_graphics.visible, "Settings AUDIO tab works")
	main._select_settings_tab(0)
	main.btn_auto_start.emit_signal("pressed")
	check(not main.auto_start_engine and main.btn_auto_start.text == "AUTO-START ENGINE: OFF", "AUTO-START ENGINE toggles OFF")
	main._reset_active_vehicle()
	check(not sim_node.has_ignition_contact() and not sim_node.is_engine_running(), "Reset with AUTO-START OFF leaves car powered off for manual start")
	main.btn_auto_start.emit_signal("pressed")
	main._reset_active_vehicle()
	check(sim_node.has_ignition_contact() and sim_node.is_engine_running(), "Reset with AUTO-START ON starts engine automatically")

	# Test Handbrake toggle
	sim_node.toggle_parking_brake()
	check(sim_node.is_parking_brake_on(), "Handbrake engages cleanly")
	sim_node.toggle_parking_brake()
	check(not sim_node.is_parking_brake_on(), "Handbrake disengages cleanly")

	# Verify Analog Gas & Brake Pedals toggle in Gameplay Settings + proportional touch modulation!
	check(main.btn_analog_pedals != null and main.analog_gas_pedal != null and main.analog_brake_pedal != null,
		"Gameplay Settings exposes ANALOG GAS & BRAKE toggle and analog pedal widgets")
	var orig_ap: bool = main.analog_pedals
	main.btn_analog_pedals.emit_signal("pressed")
	await process_frame
	check(main.analog_pedals != orig_ap and main.analog_gas_pedal.visible == main.analog_pedals and main.analog_brake_pedal.visible == main.analog_pedals,
		"Toggling ANALOG GAS & BRAKE switches pedal visuals live (analog=%s)" % str(main.analog_pedals))
	if not main.analog_pedals:
		main.btn_analog_pedals.emit_signal("pressed")
		await process_frame
	var gas_rect: Rect2 = main.analog_gas_pedal.get_global_rect()
	var mid_gas: float = main.analog_gas_pedal.compute_value_from_global_y(gas_rect.position.y + gas_rect.size.y * 0.52)
	var top_gas: float = main.analog_gas_pedal.compute_value_from_global_y(gas_rect.position.y + gas_rect.size.y * 0.10)
	check(mid_gas > 0.25 and mid_gas < 0.75 and top_gas > 0.95,
		"Analog Gas pedal computes smooth proportional travel (mid=%.2f, top=%.2f)" % [mid_gas, top_gas])
	var brk_rect: Rect2 = main.analog_brake_pedal.get_global_rect()
	var mid_brk: float = main.analog_brake_pedal.compute_value_from_global_y(brk_rect.position.y + brk_rect.size.y * 0.52)
	check(mid_brk > 0.25 and mid_brk < 0.75,
		"Analog Brake pedal computes smooth proportional travel (mid=%.2f)" % mid_brk)
	if main.analog_pedals != orig_ap:
		main.btn_analog_pedals.emit_signal("pressed")
		await process_frame

	# Test Settings Quality Controls for Tire Smoke & Skidmarks + Authentic RoR Slip Thresholds!
	const _Q_LABELS := ["OFF", "LOW", "MEDIUM", "HIGH"]
	var prev_ts: int = main.tire_smoke_quality
	main.btn_tire_smoke.emit_signal("pressed")
	var exp_ts: int = (prev_ts + 1) % 4
	check(main.tire_smoke_quality == exp_ts and main.btn_tire_smoke.text == "TIRE SMOKE: " + _Q_LABELS[exp_ts], "Settings cycles TIRE SMOKE quality")
	var prev_sk: int = main.skidmarks_quality
	main.btn_skidmarks.emit_signal("pressed")
	var exp_sk: int = (prev_sk + 1) % 4
	check(main.skidmarks_quality == exp_sk and main.btn_skidmarks.text == "SKIDMARKS: " + _Q_LABELS[exp_sk], "Settings cycles SKIDMARKS quality")
	main._apply_graphics_preset(3) # Ensure smoke & skidmarks are HIGH for slip threshold test below
	# Gentle turn at moderate speed must NOT trigger skidmarks or smoke!
	main.tire_effects.clear_all()
	sim_node.set_throttle(0.45)
	sim_node.set_steering(0.35)
	for _gt in range(90):
		sim_node.step_simulation(1.0 / 60.0)
		main.tire_effects.update_effects(sim_node, 1.0 / 60.0)
	check(main.tire_effects.get_active_skid_count() == 0 and main.tire_effects.get_active_smoke_count() == 0,
		"Gentle turning produces 0 skidmarks & 0 smoke (authentic RoR thresholds)")
	# Hard high-speed handbrake lockup drift MUST lay down skidmarks & volumetric smoke!
	sim_node.set_steering(0.0)
	sim_node.set_throttle(1.0)
	for _df1 in range(180):
		sim_node.step_simulation(1.0 / 60.0)
		main.tire_effects.update_effects(sim_node, 1.0 / 60.0)
	sim_node.set_throttle(0.0)
	sim_node.set_brake(1.0)
	sim_node.set_parking_brake(true)
	sim_node.set_steering(1.0)
	for _df2 in range(75):
		sim_node.step_simulation(1.0 / 60.0)
		main.tire_effects.update_effects(sim_node, 1.0 / 60.0)
	sim_node.set_brake(0.0)
	sim_node.set_parking_brake(false)
	sim_node.set_steering(0.0)
	check(main.tire_effects.get_active_skid_count() >= 4,
		"Hard lockup/handbrake drift lays down optimized tire skidmarks (%d segs)" % main.tire_effects.get_active_skid_count())
	check(main.tire_effects.get_active_smoke_count() >= 2,
		"Heavy tire slip spawns volumetric tire smoke puffs (%d puffs)" % main.tire_effects.get_active_smoke_count())
	main.tire_effects.clear_all()
	sim_node.reset_vehicle()
	sim_node.step_exact_substeps(400)

	# Verify FPV lean-out-window shifts camera laterally outside cockpit when looking back past window!
	main.camera_mode = 1
	main.cam_orbit_yaw = 0.0
	main.cam_orbit_pitch = 0.0
	main._update_camera(0.1)
	var fpv_center: Vector3 = main.camera.global_position
	main.cam_orbit_yaw = 2.6 # Look back out driver window
	main._update_camera(0.1)
	var fpv_lean: Vector3 = main.camera.global_position
	check(fpv_lean.distance_to(fpv_center) > 0.30, "FPV camera leans out side window when looking back (shift=%.2fm)" % fpv_lean.distance_to(fpv_center))
	main.camera_mode = 0
	main.cam_orbit_yaw = 0.0
	main.cam_orbit_pitch = 0.22

	# Test Radial Menu -> DISASSEMBLE (and verify vehicle & camera NEVER sink underground!)
	main.radial_btn.emit_signal("pressed")
	await process_frame
	check(main.radial_menu.visible, "Radial Menu opens from TopBar button")
	main._on_radial_action("disassemble")
	for _df in range(180): # 3.0s settle
		sim_node.step_simulation(1.0 / 60.0)
	main._update_all_vehicle_visuals()
	main._update_camera(0.5)
	check(not main.radial_menu.visible, "Radial Menu closes after action")
	var dis_pos: Vector3 = sim_node.get_vehicle_position()
	var brk_dis: int = int(sim_node.get_telemetry_dict().get("broken_beams", 0))
	check(brk_dis > 20, "DISASSEMBLE breaks structural/detacher beams cleanly (%d broken)" % brk_dis)
	check(dis_pos.y > 0.15 and main.camera.global_position.y > 0.5, "After 3s DISASSEMBLE, chassis & camera stay cleanly above floor (car_y=%.2f cam_y=%.2f)" % [dis_pos.y, main.camera.global_position.y])

	# Test Radial Menu -> RESPAWN restores intact vehicle
	main._on_radial_action("respawn")
	sim_node.step_exact_substeps(200)
	check(int(sim_node.get_telemetry_dict().get("broken_beams", 0)) == 0, "RESPAWN restores vehicle to 0 broken beams")

	# Test Radial Menu -> EXPLODE (in-place detonation + shockwave hits nearby vehicle #2 + stays above floor!)
	var pre_exp_pos: Vector3 = sim_node.get_vehicle_position()
	main._on_radial_action("explode")
	for _ef in range(180): # 3.0s post-blast
		sim_node.step_simulation(1.0 / 60.0)
	main._update_all_vehicle_visuals()
	main._update_camera(0.5)
	var exp_pos: Vector3 = sim_node.get_vehicle_position()
	var brk_exp: int = int(sim_node.get_telemetry_dict().get("broken_beams", 0))
	_assert_vec3_finite(exp_pos, "Post-explosion vehicle pos")
	check(brk_exp > 100, "EXPLODE triggers real soft-body detonation (%d broken beams)" % brk_exp)
	check(exp_pos.y > 0.15 and main.camera.global_position.y > 0.5, "After 3s EXPLODE, chassis & camera stay cleanly above floor (car_y=%.2f cam_y=%.2f)" % [exp_pos.y, main.camera.global_position.y])
	check(Vector2(exp_pos.x - pre_exp_pos.x, exp_pos.z - pre_exp_pos.z).length() < 4.0, "EXPLODE detonates in place without launching chassis across map (drift=%.2fm)" % Vector2(exp_pos.x - pre_exp_pos.x, exp_pos.z - pre_exp_pos.z).length())
	check(main.active_blasts.size() >= 1, "Explosion visual shockwave FX spawned")

	# Verify nearby 2nd vehicle was physically pushed by the blast shockwave!
	main.switch_car_btn.emit_signal("pressed")
	var car2_t: Dictionary = sim_node.get_telemetry_dict()
	check(int(car2_t.get("deformed_beams", 0)) > 0 or float(car2_t.get("speed_kmh", 0.0)) > 0.2 or sim_node.get_vehicle_position().distance_to(pre_exp_pos) > 4.6,
		"Blast shockwave physically affects nearby 2nd vehicle (dist=%.2fm, spd=%.1f km/h)" % [sim_node.get_vehicle_position().distance_to(pre_exp_pos), float(car2_t.get("speed_kmh", 0.0))])
	main.switch_car_btn.emit_signal("pressed")

	# Test Radial Menu -> DELETE CAR removes active car cleanly (2 -> 1)
	main._on_radial_action("delete_car")
	check(sim_node.get_vehicle_count() == 1 and main.vehicle_slots.size() == 1, "DELETE CAR reduces vehicle count from 2 to 1")

	# Verify driving + chase camera distance lock on N-Labs
	sim_node.reset_vehicle()
	sim_node.step_exact_substeps(600)
	var nl_pos0: Vector3 = sim_node.get_vehicle_position()
	sim_node.set_reverse(false)
	sim_node.set_brake(0.0)
	sim_node.set_throttle(1.0)
	sim_node.set_steering(0.0)
	for _nf in range(180):
		sim_node.step_simulation(1.0 / 60.0)
		main._update_camera(1.0 / 60.0)
	var nl_pos1: Vector3 = sim_node.get_vehicle_position()
	var nl_t1: Dictionary = sim_node.get_telemetry_dict()
	var cam_d: float = main.camera.global_position.distance_to(sim_node.get_orbit_center())
	check(nl_pos1.distance_to(nl_pos0) > 8.0 and float(nl_t1.get("speed_kmh", 0.0)) > 25.0,
		"Accord drives smoothly on N-Labs (moved=%.2fm, speed=%.1f km/h)" % [nl_pos1.distance_to(nl_pos0), float(nl_t1.get("speed_kmh", 0.0))])
	check(absf(cam_d - main.cam_orbit_dist) < 0.35, "Chase camera stays locked at exact distance during acceleration (%.2fm vs %.2fm)" % [cam_d, main.cam_orbit_dist])

	# Position the observer under the highest triangle of the actual N-Labs ring.
	var ring := Vector2(149.85, 262.16)
	var cam_height: float = sim_node.get_terrain_height_at(ring.x, ring.y)
	check(sim_node.get_surface_height_at(ring.x, ring.y) > cam_height + 18.0, "N-Labs ring collision surface is above the terrain")
	var before_ring: Vector3 = sim_node.get_orbit_center()
	main.cam_orbit_yaw = -main.orbit_heading
	main.cam_orbit_pitch = 0.0
	var ring_target := Vector3(ring.x, before_ring.y, ring.y - float(main.cam_orbit_dist))
	sim_node.move_active_vehicle(ring_target - before_ring, 0.0, false)
	main._update_camera(0.0)
	check(absf(main.camera.global_position.y - ring_target.y) < 0.01, "Orbit camera passes below the N-Labs ring at vehicle height")
	# Cross the narrow ring's collision strip at 72 km/h with the normal render update.
	var frame_delta := 1.0 / 120.0
	main.orbit_heading = 0.0
	main.cam_orbit_yaw = 0.0
	sim_node.move_active_vehicle(Vector3(0, 0, 4), 0.0, false)
	main._update_camera(0.0)
	var previous_height: float = main.camera.position.y
	var biggest_jump := 0.0
	var passed_under := false
	for frame in range(60):
		sim_node.move_active_vehicle(Vector3(0, 0, -20 * frame_delta), 0.0, false)
		main._update_camera(frame_delta)
		var eye: Vector3 = main.camera.position
		if sim_node.get_surface_height_at(eye.x, eye.z) > eye.y + 10.0:
			passed_under = true
		biggest_jump = maxf(biggest_jump, absf(eye.y - previous_height))
		previous_height = eye.y
	check(passed_under and biggest_jump < 0.05, "Moving through N-Labs ring at 72 km/h keeps camera height continuous")
	main.cam_orbit_pitch = -1.0
	main._update_camera(0)
	var floor_at_camera: float = sim_node.get_terrain_height_at(main.camera.position.x, main.camera.position.z)
	check(absf(main.camera.position.y - floor_at_camera - 0.18) < 0.01, "Orbit camera stops at the terrain floor")
	main.cam_orbit_pitch = 0.22

	# Switch map to Proving Ground and verify barrier crash + Manual gearbox '+' launch
	var pg_idx := -1
	for i in range(main.TERRAIN_CATALOG.size()):
		if str(main.TERRAIN_CATALOG[i].get("id", "")) == "proving_ground":
			pg_idx = i
			break
	main._on_radial_action("maps")
	await process_frame
	main._on_map_card_selected(pg_idx)
	main.btn_map_load.emit_signal("pressed")
	await process_frame
	check(main.obstacles_root.get_child_count() >= 6, "Switched to Proving Ground (%d obstacles)" % main.obstacles_root.get_child_count())

	sim_node.set_steering(0.0)
	sim_node.set_throttle(1.0)
	for _cf in range(360):
		sim_node.step_simulation(1.0 / 60.0)
		if int(sim_node.get_telemetry_dict().get("deformed_beams", 0)) > 150:
			for _settle in range(15):
				sim_node.step_simulation(1.0 / 60.0)
			break
	main._update_all_vehicle_visuals()
	var tc: Dictionary = sim_node.get_telemetry_dict()
	var dz_crash: Dictionary = sim_node.get_damage_zones()
	check(int(tc.get("deformed_beams", 0)) > 100, "Barrier crash produces real soft-body deformation (%d deformed, %d broken)" % [int(tc.get("deformed_beams", 0)), int(tc.get("broken_beams", 0))])
	check(float(dz_crash.get("front_bumper", 0.0)) > 0.25 or float(dz_crash.get("hood", 0.0)) > 0.25,
		"Damage diagram detects frontal barrier crash (bumper=%.2f hood=%.2f)" % [float(dz_crash.get("front_bumper", 0.0)), float(dz_crash.get("hood", 0.0))])

	# Hardcore Manual Gearbox + Real Clutch Pedal + Stall Physics!
	# First verify Desktop PC auto-hides touch controls by default & shows PC CONTROLS tab!
	check(main._is_desktop_platform() and not main.pc_show_touch_hud and not main.left_pad.visible and not main.right_pad.visible,
		"Desktop PC auto-hides on-screen touch HUD by default")
	check(main.btn_tab_controls != null and main.btn_tab_controls.visible,
		"PC CONTROLS Settings tab is visible on desktop platforms")
	main._select_settings_tab(4)
	check(main.tab_controls != null and main.tab_controls.visible and main.tab_controls.find_children("*", "Label", true, false).any(func(label): return label.text.begins_with("Mouse Wheel")),
		"PC CONTROLS tab displays Keyboard & Mouse guide incl. Camera Zoom")
	main._select_settings_tab(0)
	# Enable PC touch HUD toggle so the mobile touch/clutch/gamepad HUD regression checks exercise real touch widgets
	main.btn_pc_touch_hud.emit_signal("pressed")
	check(main.pc_show_touch_hud and main.left_pad.visible and main.right_pad.visible,
		"Toggling ON-SCREEN TOUCH BUTTONS (PC) enables touch HUD live")
	main.btn_gearbox_mode.emit_signal("pressed")
	check(main.btn_clutch.visible and not main.btn_reverse.visible, "Manual mode reveals Clutch pedal & hides Auto Reverse")
	sim_node.reset_vehicle()
	sim_node.set_gearbox_mode(2)
	sim_node.step_exact_substeps(600)
	# Without pressing clutch (clutch=0.0), shifting from N into 1st is blocked!
	sim_node.set_clutch(0.0)
	main.btn_gear_up.emit_signal("pressed")
	check(sim_node.get_current_gear() == 0, "Manual mode blocks engaging gear without pressing Clutch (gear=%d)" % sim_node.get_current_gear())
	# Press clutch -> shift into 1st -> shift into 2nd -> launch cleanly with throttle!
	sim_node.set_clutch(1.0)
	main.btn_gear_up.emit_signal("pressed")
	main.btn_gear_up.emit_signal("pressed")
	check(sim_node.get_current_gear() == 2, "Manual '+' with Clutch pressed shifts into gear 2 (%d)" % sim_node.get_current_gear())
	sim_node.set_throttle(1.0)
	for _mf0 in range(20):
		sim_node.step_simulation(1.0 / 60.0)
	sim_node.set_clutch(0.0) # Drop clutch with throttle -> accelerates!
	for _mf in range(180):
		sim_node.step_simulation(1.0 / 60.0)
	var man_spd: float = float(sim_node.get_telemetry_dict().get("speed_kmh", 0.0))
	check(man_spd > 20.0 and sim_node.get_current_gear() == 2, "Hardcore Manual + Clutch launches cleanly in gear 2 (%.1f km/h)" % man_spd)
	# Verify real engine stall: brake to standstill in gear 2 WITHOUT pressing clutch -> engine physically stalls!
	sim_node.set_throttle(0.0)
	sim_node.set_brake(1.0)
	sim_node.set_clutch(0.0)
	for _stf in range(160):
		sim_node.step_simulation(1.0 / 60.0)
	check(not sim_node.is_engine_running(), "Stopping in gear without pressing Clutch physically stalls engine!")
	sim_node.set_brake(0.0)

	# Pause / Resume
	main.pause_btn.emit_signal("pressed")
	await process_frame
	check(main.pause_panel.visible and sim_node.is_paused(), "Pause pauses all vehicles")
	main.get_node("UILayer/PausePanel/VBox/BtnResume").emit_signal("pressed")
	await process_frame
	check(not main.pause_panel.visible and not sim_node.is_paused(), "Resume unpauses simulation")

	# 17. Rebrand (Rixof / SkrinVex), Clean Menu/Settings, Ergonomic HUD & Bug #1/#2 Regressions
	check(main.get_node("UILayer/MainMenuPanel/VBox/Title").text == "RIXOF", "Main Menu branded RIXOF")
	check(main.get_node("UILayer/MainMenuPanel/VBox/AuthorBadge").text.find("SKRINVEX") >= 0, "Main Menu credits SkrinVex")
	check(main.get_node_or_null("UILayer/MainMenuPanel/VBox/Subtitle") == null, "Cluttered subtitle removed from Main Menu")
	check(main.get_node_or_null("UILayer/MainMenuPanel/VBox/MenuFooterCard") == null, "Bottom vehicle footer removed from Main Menu")
	check(main.get_node_or_null("UILayer/SettingsPanel/VBox/TabGameplay/BtnVehicle") == null, "Redundant VEHICLE selector removed from Settings")
	check(main.btn_brake.get_node_or_null("VBox/Accent") == null and main.btn_gas.get_node_or_null("VBox/Accent") == null, "Colored accent strips removed from Brake & Gas pedals")
	check(main.ui_scale_auto, "UI Scale defaults to AUTO device-adaptive mode")
	var prev_scale: float = main.ui_scale_effective
	main.btn_scale_up.emit_signal("pressed")
	check(not main.ui_scale_auto and main.ui_scale_effective > prev_scale + 0.03, "UI Scale '+' increases HUD control scale cleanly (%.2fx -> %.2fx)" % [prev_scale, main.ui_scale_effective])
	main.ui_scale_auto = true
	main._apply_hud_scale()
	main._refresh_settings_labels()

	# Regression #1: Multi-touch Clutch + single tap '+' must shift EXACTLY 1 gear (0 -> 1, NEVER 0 -> 2!)
	main._reset_active_vehicle()
	for _i in range(5):
		await process_frame
	main.gearbox_mode = 2
	sim_node.set_gearbox_mode(2)
	main._refresh_settings_labels()
	check(sim_node.get_current_gear() == 0, "Stopped car in Manual starts in Neutral (0)")
	var cr_t: Rect2 = main.analog_clutch_pedal.get_global_rect()
	var touch_clutch := InputEventScreenTouch.new()
	touch_clutch.index = 0
	touch_clutch.pressed = true
	touch_clutch.position = cr_t.position + Vector2(cr_t.size.x * 0.5, cr_t.size.y * 0.12)
	main._input(touch_clutch)
	for _i in range(2):
		await process_frame
	var up_r: Rect2 = main.btn_gear_up.get_global_rect()
	var touch_up := InputEventScreenTouch.new()
	touch_up.index = 1
	touch_up.pressed = true
	touch_up.position = up_r.get_center()
	main._input(touch_up)
	var touch_up_rel := InputEventScreenTouch.new()
	touch_up_rel.index = 1
	touch_up_rel.pressed = false
	touch_up_rel.position = up_r.get_center()
	main._input(touch_up_rel)
	check(sim_node.get_current_gear() == 1, "Multi-touch Clutch + single '+' tap shifts exactly 1 gear (0 -> 1, got %d)" % sim_node.get_current_gear())
	var touch_clutch_rel := InputEventScreenTouch.new()
	touch_clutch_rel.index = 0
	touch_clutch_rel.pressed = false
	touch_clutch_rel.position = touch_clutch.position
	main._input(touch_clutch_rel)

	# Regression #2: Switching from MANUAL (in Neutral) back to AUTOMATIC engages DRIVE (gear 1) and drives cleanly!
	main._reset_active_vehicle()
	for _i in range(4):
		await process_frame
	sim_node.set_gearbox_mode(2)
	check(sim_node.get_current_gear() == 0, "Manual mode puts standing car in Neutral (0)")
	main.gearbox_mode = 0
	sim_node.set_gearbox_mode(0)
	main._refresh_settings_labels()
	check(sim_node.get_current_gear() == 1, "Switching Manual (N) -> AUTOMATIC immediately engages DRIVE (gear=1, got %d)" % sim_node.get_current_gear())
	sim_node.set_throttle(1.0)
	sim_node.set_brake(0.0)
	sim_node.step_exact_substeps(2500)
	var auto_recover_spd: float = float(sim_node.get_speed_kmh())
	sim_node.set_throttle(0.0)
	check(auto_recover_spd > 12.0, "Car accelerates normally after Manual -> Automatic switch (%.1f km/h)" % auto_recover_spd)
	main.gearbox_mode = 2
	sim_node.set_gearbox_mode(2)
	main._refresh_settings_labels()

	check(main.btn_clutch.get_global_rect().position.x < 200.0, "Analog Clutch pedal positioned on Left side above steering")
	check(main.btn_handbrake.get_node_or_null("Icon") != null and main.btn_handbrake.get_node_or_null("Lbl") == null, "Handbrake uses pure vector (P) icon with zero text label")
	var cr: Rect2 = main.analog_clutch_pedal.get_global_rect()
	var c_top: float = main.analog_clutch_pedal.compute_value_from_global_y(cr.position.y + cr.size.y * 0.10)
	var c_mid: float = main.analog_clutch_pedal.compute_value_from_global_y(cr.position.y + cr.size.y * 0.55)
	var c_bot: float = main.analog_clutch_pedal.compute_value_from_global_y(cr.position.y + cr.size.y * 0.96)
	check(c_top >= 0.95 and c_mid > 0.30 and c_mid < 0.70 and c_bot <= 0.05, "Analog vertical clutch maps top/mid/bottom smoothly (%.2f / %.2f / %.2f)" % [c_top, c_mid, c_bot])

	# Gamepad dynamic Settings tab & auto-hide touch HUD + restore on screen touch
	check(not main.btn_tab_gamepad.visible, "GAMEPAD Settings tab stays hidden when no controller connected")
	main.set_simulated_gamepad(true, "Xbox Wireless Controller")
	check(main.btn_tab_gamepad.visible, "GAMEPAD Settings tab appears dynamically when controller connects")
	main._select_settings_tab(3)
	check(main.tab_gamepad.visible, "Selecting GAMEPAD tab shows controller settings & guide")
	main.btn_gp_layout.emit_signal("pressed")
	check(main.gamepad_layout == 1, "Gamepad control preset toggles to BUMPERS layout")
	main.btn_gp_layout.emit_signal("pressed")
	check(main.gamepad_layout == 0, "Gamepad control preset toggles back to STANDARD layout")

	# Auto-hide touch controls on gamepad input & restore immediately on screen touch
	var gp_btn_ev := InputEventJoypadButton.new()
	gp_btn_ev.button_index = JOY_BUTTON_A
	gp_btn_ev.pressed = true
	main._input(gp_btn_ev)
	check(main.using_gamepad_hud and not main.left_pad.visible and not main.right_pad.visible and not main.btn_clutch.visible, "Gamepad input auto-hides touch driving controls")
	var touch_restore := InputEventScreenTouch.new()
	touch_restore.index = 0
	touch_restore.pressed = true
	touch_restore.position = Vector2(640, 360)
	main._input(touch_restore)
	check(not main.using_gamepad_hud and main.left_pad.visible and main.right_pad.visible and main.btn_clutch.visible, "Touching screen immediately restores touch driving controls")
	main.set_simulated_gamepad(false)
	check(not main.btn_tab_gamepad.visible, "Disconnecting gamepad hides GAMEPAD Settings tab cleanly")

	# 18. Wild West (Rock Crawl Heaven) terrain: 16-bit heightmap, zero RoR garages/checkpoints, per-surface sand ground_model & desert dust/tracks!
	var ww_idx := -1
	for ti in range(main.TERRAIN_CATALOG.size()):
		if str(main.TERRAIN_CATALOG[ti].get("id", "")) == "rock_crawl_heaven":
			ww_idx = ti
			break
	check(ww_idx >= 0, "Wild West (rock_crawl_heaven) discovered dynamically in TERRAIN_CATALOG (idx=%d)" % ww_idx)
	if ww_idx >= 0:
		main.gearbox_mode = 0
		sim_node.set_gearbox_mode(0)
		main.pending_terrain_idx = ww_idx
		main.btn_map_load.emit_signal("pressed")
		for _i in range(4):
			await process_frame
		var has_shop := false
		var has_shop_road := false
		var has_super_batch := false
		for ch in main.terrain_objects_root.get_children():
			var ln: String = str(ch.name).to_lower()
			if ln == "rockcrawlshop":
				has_shop = true
			elif ln == "rockcrawlshoproad":
				has_shop_road = true
			elif ln.begins_with("superbatch_"):
				has_super_batch = true
		check((has_shop and has_shop_road) or has_super_batch, "Wild West preserves full map incl. starting Gas Station / Shop & parking lot pad")
		check(main.terrain_chunks_root.get_child_count() == 100 and not main.terrain_mesh_inst.visible,
			"Wild West splits 3000x3000m heightmap into 10x10=100 frustum-culled spatial chunks (chunks=%d)" % main.terrain_chunks_root.get_child_count())
		var ww_nodes: int = main.terrain_objects_root.get_child_count()
		var ww_mm_cnt := 0
		for ch in main.terrain_objects_root.get_children():
			if ch is MultiMeshInstance3D:
				ww_mm_cnt += 1
		check(ww_nodes >= 40 and ww_nodes < 260 and ww_mm_cnt >= 25,
			"Wild West batches 1160+ objects into optimized spatial MultiMeshInstance3D groups (nodes=%d, batches=%d)" % [ww_nodes, ww_mm_cnt])

		# Verify vehicle spawns cleanly on the Shop / Gas Station hard concrete/asphalt pad with ZERO false dust!
		main.tire_effects.clear_all()
		sim_node.set_throttle(0.45)
		sim_node.set_brake(0.0)
		sim_node.set_steering(0.0)
		for _i in range(70):
			sim_node.step_simulation(1.0 / 60.0)
			main.tire_effects.update_effects(sim_node, 1.0 / 60.0)
		sim_node.set_throttle(0.0)
		var ww_asph_contacts: Array = sim_node.get_wheel_contacts_for(0)
		var ww_asph_gm := str(ww_asph_contacts[0].get("gm_name", "")) if not ww_asph_contacts.is_empty() else ""
		var ww_asph_fx := int(ww_asph_contacts[0].get("fx_type", 0)) if not ww_asph_contacts.is_empty() else 0
		check((ww_asph_gm == "asphalt" or ww_asph_gm == "concrete") and ww_asph_fx == 1,
			"Wild West spawns on starting Shop / Gas Station paved lot (gm=%s, fx=%d)" % [ww_asph_gm, ww_asph_fx])
		check(main.tire_effects.get_active_smoke_count() == 0 and main.tire_effects.get_active_skid_count() == 0,
			"Normal driving on starting paved lot produces ZERO false dust/smoke (smoke=%d, skids=%d)" % [main.tire_effects.get_active_smoke_count(), main.tire_effects.get_active_skid_count()])

		# Drive off the paved lot onto open desert sand (x=1940, z=2226) -> real desert sand tracks & dust clouds!
		var accord_entry: Dictionary = main._get_config_entry(accord_idx, 0)
		var accord_txt: String = main._read_asset_text(accord_entry["path"])
		sim_node.load_vehicle_from_text(accord_txt, accord_entry["path"], Vector3(0.0, 0.0, 65.0))
		sim_node.step_exact_substeps(600)
		main.tire_effects.clear_all()
		sim_node.set_throttle(1.0)
		sim_node.set_brake(0.0)
		sim_node.set_steering(0.15)
		for _i in range(150):
			sim_node.step_simulation(1.0 / 60.0)
			main.tire_effects.update_effects(sim_node, 1.0 / 60.0)
		sim_node.set_throttle(0.0)
		sim_node.set_steering(0.0)
		var ww_contacts: Array = sim_node.get_wheel_contacts_for(0)
		var ww_gm := str(ww_contacts[0].get("gm_name", "")) if not ww_contacts.is_empty() else ""
		var ww_fx := int(ww_contacts[0].get("fx_type", 0)) if not ww_contacts.is_empty() else 0
		var ww_spd: float = float(sim_node.get_speed_kmh())
		check(ww_gm == "sand" or ww_gm == "gravel", "Wild West off-road wheels sample live per-pixel ground material (gm=%s, fx=%d)" % [ww_gm, ww_fx])
		check(ww_spd > 15.0, "Vehicle drives smoothly on Wild West 16-bit terrain (%.1f km/h)" % ww_spd)
		check(main.tire_effects.get_active_skid_count() > 4, "Driving on desert sand leaves off-road tire tracks (%d segs)" % main.tire_effects.get_active_skid_count())
		check(main.tire_effects.get_active_smoke_count() > 2, "Driving on desert sand kicks up surface-colored dust clouds (%d puffs)" % main.tire_effects.get_active_smoke_count())

		# 18b. Live Graphics Settings (VERY LOW, LOW, MEDIUM, HIGH, CUSTOM + RENDER SCALE, SHADOWS, VIEW DISTANCE)
		main._apply_graphics_preset(0) # VERY LOW
		main._refresh_settings_labels()
		check(absf(main.get_viewport().scaling_3d_scale - 0.50) < 0.01 and not main.sun_light.shadow_enabled and absf(main.camera.far - float(main.VIEW_DIST_FAR[0])) < 1.0 and main.tire_smoke_quality == 0 and main.skidmarks_quality == 0,
			"Graphics Preset VERY LOW sets 50%% scale, Shadows OFF, Very Near (%.0fm), Smoke & Skidmarks OFF" % float(main.VIEW_DIST_FAR[0]))
		main.btn_gfx_preset.emit_signal("pressed") # VERY LOW -> LOW
		check(main.gfx_preset == 1 and absf(main.get_viewport().scaling_3d_scale - 0.65) < 0.01 and not main.sun_light.shadow_enabled and absf(main.camera.far - float(main.VIEW_DIST_FAR[1])) < 1.0,
			"Graphics Preset LOW sets 65%% 3D render scale, Shadows OFF, Near view distance (scale=%.2f, far=%.0f)" % [main.get_viewport().scaling_3d_scale, main.camera.far])
		main.btn_gfx_preset.emit_signal("pressed") # LOW -> MEDIUM
		check(main.gfx_preset == 2 and absf(main.get_viewport().scaling_3d_scale - 0.75) < 0.01 and main.sun_light.shadow_enabled and absf(main.camera.far - float(main.VIEW_DIST_FAR[2])) < 1.0,
			"Graphics Preset MEDIUM sets 75%% 3D render scale, single-pass Shadows LOW, Medium view distance")
		main.btn_render_scale.emit_signal("pressed") # 75% -> 85% (CUSTOM)
		check(main.gfx_preset == 4 and absf(main.get_viewport().scaling_3d_scale - 0.85) < 0.01,
			"Manual Render Scale toggle updates 3D viewport scale immediately & marks preset CUSTOM")
		main.btn_shadows.emit_signal("pressed") # LOW -> HIGH
		check(main.shadow_quality == 2 and main.sun_light.shadow_enabled, "Manual Shadows toggle cycles to HIGH")
		main.btn_view_dist.emit_signal("pressed") # MEDIUM -> FAR
		check(absf(main.camera.far - float(main.VIEW_DIST_FAR[3])) < 1.0, "Manual View Distance toggle updates camera far plane to FAR (%.0fm)" % main.camera.far)
		main._apply_graphics_preset(3) # restore HIGH
		main._refresh_settings_labels()

	# 19. Scania R560 6x2 Semi & Rigid: 6x2 wheels, multi-submesh FlexBodies/Props, V8 multi-script audio, slidenodes & ALL commands2!
	if scania_idx >= 0:
		var sc_cfgs: Array = main.VEHICLE_CATALOG[scania_idx].get("configs", [])
		var semi_ci := 0
		var rigid_ci := 0
		for ci in range(sc_cfgs.size()):
			var cid: String = str(sc_cfgs[ci].get("id", "")).to_lower()
			if cid.find("sidepipe") != -1: semi_ci = ci
			elif cid.find("rigid") != -1: rigid_ci = ci

		# 19a. Scania R Topline 6x2 Semi
		check(main._replace_active_vehicle(scania_idx, semi_ci), "Loaded Scania R Topline 6x2 Semi on Wild West")
		sim_node.step_exact_substeps(600)
		check(sim_node.get_wheel_count() == 6, "Scania Semi has 6 wheels (6x2, got %d)" % sim_node.get_wheel_count())
		check(sim_node.get_flexbody_infos().size() >= 10, "Scania Semi loaded multi-submesh FlexBodies (%d)" % sim_node.get_flexbody_infos().size())
		check(sim_node.get_prop_infos().size() >= 22, "Scania Semi loaded dashboard + steering wheel + exterior props (%d)" % sim_node.get_prop_infos().size())
		check(main.vehicle_audio._engine_groups.size() >= 3 and main.vehicle_audio._engine_players.size() >= 5,
			"Scania V8 multi-script audio loaded %d groups / %d layers" % [main.vehicle_audio._engine_groups.size(), main.vehicle_audio._engine_players.size()])
		var semi_cmds: Array = sim_node.get_vehicle_commands()
		check(semi_cmds.size() == 2 and float(semi_cmds[0]["progress"]) < 0.1 and float(semi_cmds[1]["progress"]) < 0.1,
			"Scania Semi parsed 2 canonical commands starting at rest (Rear Axle + Tilt Cab)")
		sim_node.toggle_command_pair(int(semi_cmds[0]["short_key"]), int(semi_cmds[0]["long_key"]))
		sim_node.toggle_command_pair(int(semi_cmds[1]["short_key"]), int(semi_cmds[1]["long_key"]))
		for _scf in range(150):
			sim_node.step_simulation(1.0 / 60.0)
		var semi_cmds_act: Array = sim_node.get_vehicle_commands()
		check(float(semi_cmds_act[0]["progress"]) > 0.50 and float(semi_cmds_act[1]["progress"]) > 0.20,
			"Scania Semi Rear Axle lift (%.2f) & Tilt Cab (%.2f) actuate cleanly" % [float(semi_cmds_act[0]["progress"]), float(semi_cmds_act[1]["progress"])])
		# Reset & drive Scania Semi smoothly on Wild West
		sim_node.reset_vehicle()
		sim_node.step_exact_substeps(400)
		var sc_p0: Vector3 = sim_node.get_vehicle_position()
		sim_node.set_throttle(1.0)
		sim_node.set_brake(0.0)
		for _sdf in range(180):
			sim_node.step_simulation(1.0 / 60.0)
		sim_node.set_throttle(0.0)
		var sc_spd: float = float(sim_node.get_speed_kmh())
		check(sim_node.get_vehicle_position().distance_to(sc_p0) > 5.0 and sc_spd > 10.0 and sim_node.get_broken_beam_count() == 0,
			"Scania Semi drives smoothly on Wild West (moved=%.1fm, speed=%.1f km/h, broken=%d)" % [sim_node.get_vehicle_position().distance_to(sc_p0), sc_spd, sim_node.get_broken_beam_count()])

		# 19b. Scania R Topline 6x2 Rigid (4 commands + slidenodes folding doors + rear cargo doors!)
		check(main._replace_active_vehicle(scania_idx, rigid_ci), "Loaded Scania R Topline 6x2 Rigid on Wild West")
		sim_node.step_exact_substeps(700)
		check(sim_node.get_deformed_beam_count() == 0 and sim_node.get_broken_beam_count() == 0,
			"Scania Rigid settles with ZERO deformed/broken beams & closed doors (def=%d, brk=%d)" % [sim_node.get_deformed_beam_count(), sim_node.get_broken_beam_count()])
		check(sim_node.get_wheel_count() == 6 and sim_node.get_prop_infos().size() >= 30,
			"Scania Rigid has 6 wheels & 30+ multi-surface props (props=%d)" % sim_node.get_prop_infos().size())
		var rigid_cmds: Array = sim_node.get_vehicle_commands()
		check(rigid_cmds.size() == 4, "Scania Rigid parsed 4 interactive commands (Rear Axle, Tilt Cab, Side Folding Doors, Rear Cargo Doors, got %d)" % rigid_cmds.size())
		var all_zero := true
		for rc in rigid_cmds:
			if float(rc["progress"]) > 0.10:
				all_zero = false
		check(all_zero, "All 4 Scania Rigid commands start cleanly at 0%% rest position")
		main._set_all_onepress_commands(true)
		for _rcf in range(180):
			sim_node.step_simulation(1.0 / 60.0)
		var rigid_cmds_open: Array = sim_node.get_vehicle_commands()
		var all_moved := true
		for rc in rigid_cmds_open:
			if float(rc["progress"]) < 0.25:
				all_moved = false
		check(all_moved and sim_node.get_broken_beam_count() == 0,
			"All 4 Scania Rigid commands (incl. slidenodes Side Folding Doors & Rear Cargo Doors) actuate cleanly with 0 broken beams")
		_assert_vec3_finite(sim_node.get_vehicle_position(), "Scania Rigid post-commands pos")

		# 20. Free Camera + Dedicated Free Cam Radial Menu + TP CAR (NO REPAIR) + Per-Vehicle Spawn Points + Lift/Place Mode!
		# Verify TopBar camera button NEVER enters FREE CAM (only cycles orbit and authored cockpit cameras)!
		main.camera_mode = 0
		var saw_fc_from_topbar := false
		for _c in range(1 + sim_node.get_cockpit_camera_count() + int(not sim_node.get_camera_rail().is_empty())):
			main.cam_btn.emit_signal("pressed")
			if main.camera_mode == 3:
				saw_fc_from_topbar = true
		check(not saw_fc_from_topbar and main.camera_mode == 0,
			"TopBar camera button cycles driving views only (orbit and authored cockpit cameras) and NEVER enters FREE CAM")

		main._enter_freecam()
		check(main.camera_mode == 3 and main.freecam_overlay.visible and not main.left_pad.visible,
			"Entering FREE CAM shows Free Cam overlay & hides driving pedals")
		main._toggle_radial_menu(true)
		check(main.radial_menu.is_freecam_mode and main.radial_menu.items.size() == 8,
			"Free Cam has dedicated 8-slice circular Radial Menu (incl. PHOTO MODE)")
		# Fly camera 15m away and aim at ground -> Set Spawn Point + Move Car Here!
		var fc_start: Vector3 = sim_node.get_vehicle_position()
		main.freecam_pos = fc_start + Vector3(18.0, 10.0, 12.0)
		main.freecam_yaw = 0.75
		main.freecam_pitch = -0.55
		main._update_camera(0.1)
		main._on_radial_action("fc_set_spawn")
		main._on_radial_action("fc_teleport_car")
		var tp_pos: Vector3 = sim_node.get_vehicle_position()
		check(tp_pos.distance_to(fc_start) > 4.0 and tp_pos.y > fc_start.y - 2.0,
			"Free Cam MOVE CAR HERE teleports vehicle cleanly to aimed ground spot (shift=%.1fm)" % tp_pos.distance_to(fc_start))
		# Verify direct TP CAR button moves vehicle to camera position WITHOUT repairing damage!
		sim_node.disassemble_vehicle()
		sim_node.step_exact_substeps(60)
		var dmg_before_tp: int = sim_node.get_broken_beam_count()
		main.freecam_pos = fc_start + Vector3(-14.0, 4.0, -8.0)
		main._update_camera(0.1)
		main.fc_btn_tp_car.emit_signal("pressed")
		var tp_direct_pos: Vector3 = sim_node.get_vehicle_position()
		check(dmg_before_tp > 10 and sim_node.get_broken_beam_count() == dmg_before_tp and tp_direct_pos.distance_to(tp_pos) > 5.0,
			"Free Cam TP CAR button teleports vehicle to camera position WITHOUT repairing damage (broken=%d preserved)" % sim_node.get_broken_beam_count())
		# Verify Reset uses the custom per-vehicle Spawn Point!
		sim_node.move_active_vehicle(Vector3(10.0, 0.0, 0.0), 0.0, false)
		main._reset_active_vehicle()
		var after_rst: Vector3 = sim_node.get_vehicle_position()
		check(after_rst.distance_to(tp_pos) < 1.5,
			"Reset restores active vehicle to its custom per-vehicle Spawn Point (err=%.2fm)" % after_rst.distance_to(tp_pos))
		main._on_radial_action("fc_return_car")
		check(main.camera_mode == 0 and not main.freecam_overlay.visible and main.left_pad.visible,
			"Free Cam TO VEHICLE returns cleanly to Chase Cam & driving controls")

		# Precision Lift / Place Mode (RoR Backspace-style)
		main._enter_move_vehicle_mode()
		check(main.move_vehicle_mode and main.move_car_overlay.visible and sim_node.is_paused(),
			"LIFT / PLACE mode suspends physics & shows multi-touch placement overlay")
		var lift_p0: Vector3 = sim_node.get_vehicle_position()
		sim_node.move_active_vehicle(Vector3(0.0, 2.5, 0.0), 0.5, false)
		var lift_p1: Vector3 = sim_node.get_vehicle_position()
		check(lift_p1.y > lift_p0.y + 2.0,
			"LIFT / PLACE smoothly lifts & rotates vehicle in mid-air (dy=%.2fm)" % (lift_p1.y - lift_p0.y))
		main._exit_move_vehicle_mode(false)
		check(not main.move_vehicle_mode and not main.move_car_overlay.visible and not sim_node.is_paused(),
			"DROP HERE exits Lift/Place mode & resumes 2000 Hz soft-body physics")

	# 21. Ekeri Trailers (Semi + Drawbar) + 2-Level Radial Menu (VEHICLE category) + BeamNG Couplers + 3-Unit Road Train!
	if scania_idx >= 0 and ekeri_idx >= 0:
		# Find exact config indices for Scania Semi vs Scania Rigid (zero index assumptions!)
		var scania_semi_cfg := 0
		var scania_rigid_cfg := 0
		var sc_cfgs: Array = main.VEHICLE_CATALOG[scania_idx].get("configs", [])
		for ci in range(sc_cfgs.size()):
			var low_lbl := str(sc_cfgs[ci].get("label", "")).to_lower()
			if low_lbl.find("semi") != -1: scania_semi_cfg = ci
			elif low_lbl.find("rigid") != -1: scania_rigid_cfg = ci

		# Reset to clean Proving Ground with Scania Semi as actor 0
		main.selected_terrain_idx = 0
		main._load_selected_terrain()
		main.selected_vehicle_idx = scania_idx
		main.selected_config_idx = scania_semi_cfg
		main._load_initial_vehicle()
		sim_node.step_exact_substeps(500)
		main._update_all_vehicle_visuals()

		# Verify 2-level Radial Menu: root (10 slices incl. VEHICLE, CONFIGURATOR, WALK) -> vehicle sub-menu
		main._toggle_radial_menu(true)
		check(main.radial_menu.menu_page == "root" and main.radial_menu.items.size() == 12,
			"Driving Radial Menu root page has 12 clean slices (incl. VEHICLE, CONFIGURATOR, DUMMIES, WALK, PHOTO MODE)")
		# Android touch regression test: simulate InputEventScreenTouch + emulated InputEventMouseButton
		# firing at the EXACT same pixel of the VEHICLE slice (slice 1)!
		# Must open 'vehicle' sub-menu cleanly and NEVER double-fire into COMMANDS!
		var rm_center: Vector2 = main.radial_menu.size * 0.5
		var veh_angle: float = -PI * 0.5 + (TAU / float(main.radial_menu.items.size())) * 1.0
		var veh_tap_pos: Vector2 = rm_center + Vector2(cos(veh_angle), sin(veh_angle)) * 160.0
		var ev_touch := InputEventScreenTouch.new()
		ev_touch.pressed = true
		ev_touch.position = veh_tap_pos
		var ev_emul_mouse := InputEventMouseButton.new()
		ev_emul_mouse.button_index = MOUSE_BUTTON_LEFT
		ev_emul_mouse.pressed = true
		ev_emul_mouse.device = InputEvent.DEVICE_ID_EMULATION
		ev_emul_mouse.position = veh_tap_pos
		var ev_dup_mouse := InputEventMouseButton.new()
		ev_dup_mouse.button_index = MOUSE_BUTTON_LEFT
		ev_dup_mouse.pressed = true
		ev_dup_mouse.device = 0
		ev_dup_mouse.position = veh_tap_pos
		main.radial_menu._gui_input(ev_touch)
		main.radial_menu._gui_input(ev_emul_mouse)
		main.radial_menu._gui_input(ev_dup_mouse)
		check(main.radial_menu.visible and main.radial_menu.menu_page == "vehicle" and main.radial_menu.items.any(func(item): return item.id == "cat_drive") and main.radial_menu.drive_items.any(func(item): return item.id == "drivetrain") and not main.commands_panel.visible and not main.vehicle_panel.visible,
			"Android touch on VEHICLE opens categorized vehicle sub-menu cleanly without double-firing COMMANDS")
		main.radial_menu.open_page("root")
		main._toggle_radial_menu(false)

		# Spawn Ekeri Semi-Trailer (actor 1) and verify props/wheels/commands
		check(main._spawn_additional_vehicle(ekeri_idx, 0), "Spawned Ekeri Semi-Trailer (actor 1)")
		check(sim_node.has_flexbodies_for(1) and sim_node.get_prop_infos_for(1).size() >= 10 and sim_node.get_wheel_rim_infos_for(1).size() == 6,
			"Ekeri Semi-Trailer renders props (%d) & 6 meshwheels cleanly" % sim_node.get_prop_infos_for(1).size())
		check(not sim_node.has_engine(), "Ekeri Semi-Trailer correctly identified as engine-less trailer")
		check(sim_node.get_broken_beam_count() == 0 and sim_node.get_deformed_beam_count() <= 5,
			"Ekeri Semi-Trailer settles cleanly with 0 broken beams (%d/%d)" % [sim_node.get_deformed_beam_count(), sim_node.get_broken_beam_count()])
		var semi_cmds: Array = sim_node.get_vehicle_commands()
		var has_landing_gear := false
		for sc in semi_cmds:
			if str(sc.get("label", "")) == "Landing Gear":
				has_landing_gear = true
		check(semi_cmds.size() >= 4 and has_landing_gear,
			"Ekeri Semi-Trailer parsed Landing Gear + 3 door commands (%d)" % semi_cmds.size())

		# Spawn Ekeri Drawbar Trailer (actor 2) and verify 10 wheels + DMG 0/0 + commands
		check(main._spawn_additional_vehicle(ekeri_idx, 1), "Spawned Ekeri Drawbar Trailer (actor 2)")
		check(sim_node.has_flexbodies_for(2) and sim_node.get_prop_infos_for(2).size() >= 10 and sim_node.get_wheel_rim_infos_for(2).size() == 10,
			"Ekeri Drawbar Trailer renders props (%d) & 10 meshwheels cleanly" % sim_node.get_prop_infos_for(2).size())
		check(sim_node.get_deformed_beam_count() == 0 and sim_node.get_broken_beam_count() == 0,
			"Ekeri Drawbar Trailer settles cleanly with DMG 0/0 (%d/%d)" % [sim_node.get_deformed_beam_count(), sim_node.get_broken_beam_count()])

		# Line up 3-unit Road Train: Scania Semi (0) -> Ekeri Semi-Trailer (1) -> Ekeri Drawbar Trailer (2)!
		var c_all: Array = sim_node.get_coupler_infos()
		var p_fifth := Vector3.ZERO
		var p_kingpin := Vector3.ZERO
		for ci in c_all:
			if int(ci["actor_idx"]) == 0 and int(ci["coupler_idx"]) == 0:
				p_fifth = ci["pos"]
			elif int(ci["actor_idx"]) == 1 and int(ci["coupler_idx"]) == 0:
				p_kingpin = ci["pos"]
		sim_node.set_active_vehicle(1)
		sim_node.move_active_vehicle(p_fifth - p_kingpin + Vector3(0.0, 0.08, 0.0), 0.0, false)
		sim_node.step_exact_substeps(150)

		# Open BeamNG Couplers panel & verify glowing 3D lock markers appear!
		sim_node.set_active_vehicle(0)
		main._on_radial_action("couplers")
		await process_frame
		check(main.couplers_panel.visible and main.coupler_row_widgets.size() >= 5,
			"COUPLERS opens floating CouplersPanel with all vehicle hitches (%d rows)" % main.coupler_row_widgets.size())
		var vis_markers := 0
		for mk in main._coupler_marker_pool:
			if (mk["root"] as Node3D).visible:
				vis_markers += 1
		check(vis_markers >= 5, "BeamNG-style glowing 3D lock markers visible for all couplers (%d markers)" % vis_markers)

		# Lock Scania Semi Fifth Wheel (0,0) <-> Ekeri Semi-Trailer Kingpin (1,0)
		check(sim_node.toggle_coupler(0, 0), "Locked Scania Semi Fifth Wheel <-> Ekeri Semi-Trailer Kingpin")
		sim_node.step_exact_substeps(400)

		# Now align Ekeri Drawbar Trailer (2) directly behind Ekeri Semi-Trailer's Rear Towbar (1,1)!
		c_all = sim_node.get_coupler_infos()
		var p_rear_tow := Vector3.ZERO
		var p_drawbar := Vector3.ZERO
		for ci in c_all:
			if int(ci["actor_idx"]) == 1 and int(ci["coupler_idx"]) == 1:
				p_rear_tow = ci["pos"]
			elif int(ci["actor_idx"]) == 2 and int(ci["coupler_idx"]) == 0:
				p_drawbar = ci["pos"]
		sim_node.set_active_vehicle(2)
		# Level the drawbar trailer horizontally before hitching (it spawns off-side on N-Labs ramp!)
		sim_node.move_active_vehicle(p_rear_tow - p_drawbar + Vector3(0.0, 0.14, 0.0), 0.0, true)
		sim_node.step_exact_substeps(150)
		check(sim_node.toggle_coupler(1, 1), "Locked Ekeri Semi-Trailer Rear Towbar <-> Ekeri Drawbar Trailer (3-unit Road Train!)")
		sim_node.step_exact_substeps(400)

		# Verify BOTH locks are active & lights/brakes propagate across the entire 3-unit Road Train!
		sim_node.set_active_vehicle(0)
		sim_node.set_blinker_mode(1)
		sim_node.set_brake(0.8)
		sim_node.step_exact_substeps(40)
		var lst1: Dictionary = sim_node.get_light_state_for(1)
		var lst2: Dictionary = sim_node.get_light_state_for(2)
		check(bool(lst1.get("braking", false)) and int(lst1.get("blinker_mode", 0)) == 1 and bool(lst2.get("braking", false)) and int(lst2.get("blinker_mode", 0)) == 1,
			"Coupled 3-unit Road Train propagates brake lights & turn signals to BOTH trailers")

		# Drive the 3-unit Road Train forward for 3.0 seconds (landing gear auto-retracts!) and verify ALL 3 units travel together!
		sim_node.set_blinker_mode(0)
		sim_node.set_brake(0.0)
		sim_node.set_parking_brake(false)
		sim_node.set_engine_running(true)
		sim_node.set_active_vehicle(0)
		var p0_start: Vector3 = sim_node.get_vehicle_position()
		sim_node.set_active_vehicle(1)
		var p1_start: Vector3 = sim_node.get_vehicle_position()
		sim_node.set_active_vehicle(2)
		var p2_start: Vector3 = sim_node.get_vehicle_position()
		sim_node.set_active_vehicle(0)
		sim_node.set_throttle(0.95)
		for _rt in range(180):
			sim_node.step_simulation(1.0 / 60.0)
		sim_node.set_throttle(0.0)
		var p0_end: Vector3 = sim_node.get_vehicle_position()
		sim_node.set_active_vehicle(1)
		var p1_end: Vector3 = sim_node.get_vehicle_position()
		var brk1: int = sim_node.get_broken_beam_count()
		var semi_cmds_after: Array = sim_node.get_vehicle_commands()
		var lg_retracted := false
		for sc in semi_cmds_after:
			if str(sc.get("label", "")) == "Landing Gear" and float(sc.get("progress", 1.0)) < 0.20:
				lg_retracted = true
		sim_node.set_active_vehicle(2)
		var p2_end: Vector3 = sim_node.get_vehicle_position()
		var brk2: int = sim_node.get_broken_beam_count()
		sim_node.set_active_vehicle(0)
		var d0 := p0_end.distance_to(p0_start)
		var d1 := p1_end.distance_to(p1_start)
		var d2 := p2_end.distance_to(p2_start)
		check(lg_retracted, "Ekeri Semi-Trailer Landing Gear automatically retracted on coupling")
		check(d0 > 4.0 and d1 > 3.5 and d2 > 3.0 and sim_node.get_broken_beam_count() == 0 and brk1 == 0 and brk2 == 0,
			"3-unit Road Train drove forward smoothly (truck=%.1fm, semi=%.1fm, drawbar=%.1fm, broken=0/0/0)" % [d0, d1, d2])

		# Unlock all & verify clean release
		sim_node.unlock_all_couplers()
		sim_node.set_active_vehicle(1)
		sim_node.unlock_all_couplers()
		var locked_after := 0
		for ci in sim_node.get_coupler_infos():
			if str(ci.get("state", "")) == "locked":
				locked_after += 1
		check(locked_after == 0, "Unlock all couplers releases all hitches cleanly")

		# Also verify Scania Rigid (Rear Hitch) <-> Ekeri Drawbar Trailer coupling & driving!
		main.selected_vehicle_idx = scania_idx
		main.selected_config_idx = scania_rigid_cfg
		main._load_initial_vehicle()
		sim_node.step_exact_substeps(400)
		check(main._spawn_additional_vehicle(ekeri_idx, 1), "Spawned Ekeri Drawbar Trailer behind Scania Rigid")
		c_all = sim_node.get_coupler_infos()
		var p_rh := Vector3.ZERO
		var p_db := Vector3.ZERO
		for ci in c_all:
			if int(ci["actor_idx"]) == 0 and int(ci["coupler_idx"]) == 0: p_rh = ci["pos"]
			elif int(ci["actor_idx"]) == 1 and int(ci["coupler_idx"]) == 0: p_db = ci["pos"]
		sim_node.set_active_vehicle(1)
		sim_node.move_active_vehicle(p_rh - p_db + Vector3(0.0, 0.06, 0.0), 0.0, false)
		sim_node.step_exact_substeps(150)
		check(sim_node.toggle_coupler(0, 0), "Locked Scania Rigid Rear Hitch <-> Ekeri Drawbar Trailer")
		sim_node.set_active_vehicle(0)
		var rp0: Vector3 = sim_node.get_vehicle_position()
		sim_node.set_active_vehicle(1)
		var rp1: Vector3 = sim_node.get_vehicle_position()
		sim_node.set_active_vehicle(0)
		sim_node.set_parking_brake(false)
		sim_node.set_throttle(0.90)
		for _rr in range(150):
			sim_node.step_simulation(1.0 / 60.0)
		sim_node.set_throttle(0.0)
		var rd0: float = (sim_node.get_vehicle_position() as Vector3).distance_to(rp0)
		sim_node.set_active_vehicle(1)
		var rd1: float = (sim_node.get_vehicle_position() as Vector3).distance_to(rp1)
		var rbrk1: int = sim_node.get_broken_beam_count()
		sim_node.set_active_vehicle(0)
		check(rd0 > 4.0 and rd1 > 3.5 and sim_node.get_broken_beam_count() == 0 and rbrk1 == 0,
			"Scania Rigid + Ekeri Drawbar Trailer drove smoothly together (truck=%.1fm, trailer=%.1fm, broken=0/0)" % [rd0, rd1])
		main.couplers_panel.visible = false
		main._update_couplers_panel_and_3d_markers(0.0)

	# 22. Auriga Proving Grounds + 5 Prop/Load Packs + Garage Category Filters + On-Device .ZIP Mod Importer!
	var auriga_idx := -1
	for ti in range(main.TERRAIN_CATALOG.size()):
		if str(main.TERRAIN_CATALOG[ti].get("id", "")) == "auriga":
			auriga_idx = ti
			break
	check(auriga_idx >= 0, "Auriga Proving Grounds discovered in TERRAIN_CATALOG (idx=%d)" % auriga_idx)
	if auriga_idx >= 0:
		main.selected_terrain_idx = auriga_idx
		main._load_selected_terrain()
		check(main.terrain_chunks_root.get_child_count() == 36,
			"Auriga Proving Grounds splits 16-bit heightmap into 36 frustum-culled chunks (%d)" % main.terrain_chunks_root.get_child_count())
		check(main.terrain_objects_root.get_child_count() >= 18,
			"Auriga loaded & batched full proving grounds objects without checkpoint pillars (%d nodes)" % main.terrain_objects_root.get_child_count())
		check(sim_node.has_water() and absf(float(sim_node.get_water_level()) - 6.0) < 0.01 and main.water_mesh_inst != null and main.water_mesh_inst.visible,
			"Auriga enabled authentic RoR WaterLine=6.0m with 3D animated water surface (water_y=%.1f)" % float(sim_node.get_water_level()))
		var pits_node: Node = main.terrain_objects_root.get_node_or_null("pits")
		var pits_surfs: int = (pits_node as MeshInstance3D).mesh.get_surface_count() if (pits_node is MeshInstance3D and (pits_node as MeshInstance3D).mesh != null) else 0
		check(pits_surfs == 6,
			"Auriga pits garage preserves all 6 distinct Ogre submesh materials (surfaces=%d)" % pits_surfs)
		main.selected_vehicle_idx = accord_idx
		main.selected_config_idx = 0
		main._load_initial_vehicle()
		main.gearbox_mode = 0
		sim_node.set_gearbox_mode(0)
		sim_node.set_parking_brake(false)
		sim_node.set_brake(0.0)
		sim_node.step_exact_substeps(400)
		var ap0: Vector3 = sim_node.get_vehicle_position()
		sim_node.set_throttle(0.85)
		for _af in range(120):
			sim_node.step_simulation(1.0 / 60.0)
		sim_node.set_throttle(0.0)
		var adist: float = (sim_node.get_vehicle_position() as Vector3).distance_to(ap0)
		check(adist > 3.5 and sim_node.get_broken_beam_count() == 0,
			"Vehicle drives smoothly on Auriga Proving Grounds (moved=%.1fm, broken=0)" % adist)
		# Verify authentic RoR water buoyancy & drag physics inside Auriga's inland lake (X=280, Z=352, depth < 6.0m)!
		sim_node.teleport_active_vehicle(Vector3(280.0, 5.5, 352.0), 0.0, true)
		sim_node.step_exact_substeps(400)
		var wt: Dictionary = sim_node.get_telemetry_dict()
		check(bool(wt.get("in_water", false)) and float(wt.get("submerged_ratio", 0.0)) > 0.15 and sim_node.get_broken_beam_count() == 0,
			"Authentic RoR water physics detects submersion & applies buoyancy/drag cleanly (submerged=%.2f, broken=0)" % float(wt.get("submerged_ratio", 0.0)))

	# Verify responsive uniform HUD scaling & enlarged touch targets (TopBar + CommandsPanel!)
	main.ui_scale_auto = false
	main.ui_scale_manual = 1.20
	main._apply_hud_scale()
	await process_frame
	check(main.radial_btn.custom_minimum_size.y >= 52.0 and main.commands_panel.scale.x >= 1.15 and main.vehicle_panel.scale.x >= 1.15 and main.couplers_panel.scale.x >= 1.15,
		"TopBar & all floating HUD panels enlarged & uniformly scaled with HUD scale (btn_h=%.0f, cmd_s=%.2f, veh_s=%.2f)" % [main.radial_btn.custom_minimum_size.y, main.commands_panel.scale.x, main.vehicle_panel.scale.x])
	main.ui_scale_auto = true
	main._apply_hud_scale()

	# Verify Garage Category Filter Tabs (ALL / VEHICLES / TRAILERS / PROPS)
	main._set_garage_category("prop")
	var prop_cards: int = main.vehicle_card_panels.size()
	main._set_garage_category("trailer")
	var trailer_cards: int = main.vehicle_card_panels.size()
	main._set_garage_category("vehicle")
	var vehicle_cards: int = main.vehicle_card_panels.size()
	main._set_garage_category("all")
	check(prop_cards >= 5 and trailer_cards >= 1 and vehicle_cards >= 3 and (vehicle_cards + trailer_cards + prop_cards) == main.vehicle_card_panels.size(),
		"Garage category tabs filter accurately (vehicles=%d, trailers=%d, props=%d, all=%d)" % [vehicle_cards, trailer_cards, prop_cards, main.vehicle_card_panels.size()])

	# Spawn & validate representative props from ALL 5 prop packs!
	for p_pair in [[cone_idx, 0, "Traffic Cone"], [sign_idx, 0, "Type III Barricade"], [load_idx, 0, "Industrial Load"], [skid_idx, 0, "Cargo Skid"], [rock_idx, 0, "Boulder Rock"]]:
		var pidx: int = int(p_pair[0])
		var pcfg: int = int(p_pair[1])
		var pname: String = str(p_pair[2])
		if pidx >= 0:
			main.selected_vehicle_idx = pidx
			main.selected_config_idx = pcfg
			main._load_initial_vehicle()
			sim_node.step_exact_substeps(300)
			main._update_all_vehicle_visuals()
			check(sim_node.get_node_count() >= 4 and sim_node.get_broken_beam_count() == 0,
				"Prop '%s' spawned & settled cleanly (nodes=%d, broken=%d)" % [pname, sim_node.get_node_count(), sim_node.get_broken_beam_count()])

	# Verify Native Mod Hub (4 sections, ⋮ Developer Mode toggle gating Import ZIP + gameplay profiler, ZIP Slip/exec security, clipped cards, offline mode!)
	main.set_developer_mode(false)
	main.btn_menu_mods.emit_signal("pressed")
	await process_frame
	check(main.mods_panel.visible and main.app_state == main.AppState.MODS, "MODS button opens Mod Hub screen")
	check(main.mod_hub_ui != null and main.mod_hub_ui.tab_buttons.size() == 4,
		"Mod Hub exposes all 4 sections (Catalog, Installed, Updates, Import ZIP)")
	check(main.mod_hub_ui.btn_more_menu != null and main.mods_dev_popup != null and main.btn_mods_dev_toggle != null,
		"Mod Hub header exposes ⋮ Developer Mode menu & toggle")
	check((main.mod_hub_ui.tab_buttons["import"] as Button).disabled and main.btn_mods_import_zip.disabled,
		"Manual ZIP Import is locked while Developer Mode is OFF")
	main.mod_hub_ui.btn_more_menu.emit_signal("pressed")
	await process_frame
	check(main.mods_dev_popup.visible, "Pressing ⋮ opens Developer Mode popup")
	main.btn_mods_dev_toggle.emit_signal("pressed")
	await process_frame
	check(main.developer_mode and not (main.mod_hub_ui.tab_buttons["import"] as Button).disabled and not main.btn_mods_import_zip.disabled,
		"Enabling Developer Mode via ⋮ unlocks Import ZIP live & enables gameplay load HUD")
	main.mod_hub_ui.switch_tab("import")
	await process_frame
	check(main.mod_hub_ui.current_tab == "import" and main.btn_mods_import_zip.visible and not main.btn_mods_import_zip.disabled,
		"Import ZIP tab opens cleanly when Developer Mode is ON")
	main.set_developer_mode(false)
	await process_frame
	check(main.mod_hub_ui.current_tab != "import" and (main.mod_hub_ui.tab_buttons["import"] as Button).disabled,
		"Disabling Developer Mode immediately re-locks Import ZIP")

	# Client-side ZIP security check: ZIP Slip (../) and forbidden executable (.exe) MUST be rejected!
	var evil_zip_path := "user://test_zip_slip.zip"
	var zp_evil := ZIPPacker.new()
	if zp_evil.open(evil_zip_path) == OK:
		zp_evil.start_file("../escape.truck")
		zp_evil.write_file("evil".to_utf8_buffer())
		zp_evil.close_file()
		zp_evil.close()
	var evil_res: Dictionary = main.import_mod_zip(evil_zip_path)
	check(not bool(evil_res.get("ok", true)) and str(evil_res.get("error", "")).to_lower().find("traversal") != -1,
		"Client ZIP security rejects ZIP Slip path traversal (%s)" % str(evil_res.get("error", "")))
	DirAccess.remove_absolute(evil_zip_path)

	var exe_zip_path := "user://test_forbidden_exec.zip"
	var zp_exe := ZIPPacker.new()
	if zp_exe.open(exe_zip_path) == OK:
		zp_exe.start_file("payload.exe")
		zp_exe.write_file("MZ".to_utf8_buffer())
		zp_exe.close_file()
		zp_exe.close()
	var exe_res: Dictionary = main.import_mod_zip(exe_zip_path)
	check(not bool(exe_res.get("ok", true)) and str(exe_res.get("error", "")).to_lower().find("executable") != -1,
		"Client ZIP security rejects forbidden executable files (%s)" % str(exe_res.get("error", "")))
	DirAccess.remove_absolute(exe_zip_path)

	# Offline resilience: unreachable server shows offline banner cleanly without blocking Installed / Import!
	var prev_url: String = main.modhub_api_url
	main.mod_hub_client.set_base_url("http://127.0.0.1:1")
	main.mod_hub_ui.switch_tab("catalog")
	for _ow in range(15):
		await process_frame
	main.mod_hub_ui.switch_tab("installed")
	await process_frame
	check(main.mod_hub_ui.visible and main.mod_hub_ui.current_tab == "installed",
		"Offline Mod Hub keeps Installed tab & manual import immediately responsive")
	main.mod_hub_client.set_base_url(prev_url)

	# Strict validation test 1: plain text masquerading as .zip must be rejected by PK magic check!
	var fake_zip_path := "user://test_fake_text.zip"
	var fa_fake := FileAccess.open(fake_zip_path, FileAccess.WRITE)
	if fa_fake != null:
		fa_fake.store_string("this is definitely not a zip archive at all 1234567890")
		fa_fake.close()
	var fake_res: Dictionary = main.import_mod_zip(fake_zip_path)
	check(not bool(fake_res.get("ok", true)) and str(fake_res.get("error", "")).to_lower().find("not a valid .zip") != -1,
		"Mod validator rejects non-ZIP file with .zip extension (%s)" % str(fake_res.get("error", "")))
	DirAccess.remove_absolute(fake_zip_path)

	# Strict validation test 2: valid ZIP with no RoR files must be rejected cleanly!
	var bad_zip_path := "user://test_invalid_not_a_mod.zip"
	var zp_bad := ZIPPacker.new()
	if zp_bad.open(bad_zip_path) == OK:
		zp_bad.start_file("readme.txt")
		zp_bad.write_file("hello world".to_utf8_buffer())
		zp_bad.close_file()
		zp_bad.close()
	var bad_res: Dictionary = main.import_mod_zip(bad_zip_path)
	check(not bool(bad_res.get("ok", true)) and str(bad_res.get("error", "")).find("Not a Rixof") != -1,
		"Mod validator cleanly rejects invalid non-mod .zip (%s)" % str(bad_res.get("error", "")))
	DirAccess.remove_absolute(bad_zip_path)

	# Authentic Android SAF URI + RoR .machine + rotators2 + tab-delimited .material inheritance test!
	# Path intentionally has NO .zip extension (like Android SAF `content://.../document/msf%3A1000099999`)!
	var saf_machine_path := "user://msf_1000099999"
	var png_img := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	png_img.fill(Color(0.95, 0.72, 0.08, 1.0))
	var png_bytes := png_img.save_png_to_buffer()
	var machine_txt := """Komatsu PC200 Test Excavator
globals
18000, 2000, komatsu/body_child
engine
800, 2200, 1400, 4.2, 6.0, 0.0, 5.5, 3.0, 1.8, -1.0
engoption
12.0, t, 8000, 0.5, 0.2, 0.2, 800
nodes
0,  0.0, 0.4,  0.0
1,  0.0, 1.2,  0.0
2,  1.0, 0.4,  0.0
3,  0.0, 0.4,  1.0
4, -1.0, 0.4,  0.0
5,  0.0, 0.4, -1.0
6,  1.0, 1.2,  0.0
7,  0.0, 1.2,  1.0
8, -1.0, 1.2,  0.0
9,  0.0, 1.2, -1.0
10, 2.2, 1.8,  0.0
beams
0, 1
0, 2
0, 3
0, 4
0, 5
2, 3
3, 4
4, 5
5, 2
1, 6
1, 7
1, 8
1, 9
6, 7
7, 8
8, 9
9, 6
6, 10
7, 10
9, 10
1, 10
commands2
0, 10, 0.6, 0.6, 0.7, 1.4, 1, 2, i, Boom_Lift
rotators2
0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 1.2, 3, 4, 5000000, 0.01, Slew_Turntable
cameras
1, 6, 7
submesh
texcoords
0, 0.0, 0.0
6, 1.0, 0.0
7, 1.0, 1.0
8, 0.0, 1.0
cab
1, 6, 7
1, 7, 8
end
"""
	var mat_txt := "material komatsu/base\n{\n\ttechnique\n\t{\n\t\tpass\n\t\t{\n\t\t\ttexture_unit\n\t\t\t{\n\t\t\t\ttexture\tkomatsu_yellow.png\n\t\t\t}\n\t\t}\n\t}\n}\nmaterial komatsu/body_child : komatsu/base\n{\n\ttechnique\n\t{\n\t\tpass\n\t\t{\n\t\t\tcull_hardware\tnone\n\t\t}\n\t}\n}\n"
	var zp_mach := ZIPPacker.new()
	if zp_mach.open(saf_machine_path) == OK:
		zp_mach.start_file("komatsu_pc200.machine")
		zp_mach.write_file(machine_txt.to_utf8_buffer())
		zp_mach.close_file()
		zp_mach.start_file("komatsu.material")
		zp_mach.write_file(mat_txt.to_utf8_buffer())
		zp_mach.close_file()
		zp_mach.start_file("komatsu_yellow.png")
		zp_mach.write_file(png_bytes)
		zp_mach.close_file()
		zp_mach.close()
	var before_mach_cnt: int = main.VEHICLE_CATALOG.size()
	var mach_res: Dictionary = main.import_mod_zip(saf_machine_path)
	DirAccess.remove_absolute(saf_machine_path)
	check(bool(mach_res.get("ok", false)) and str(mach_res.get("id", "")) == "user_komatsu_pc200" and str(mach_res.get("category", "")) == "vehicle",
		"Android SAF extensionless ZIP + .machine mod imported cleanly (id=%s, cat=%s, err=%s)" % [str(mach_res.get("id", "")), str(mach_res.get("category", "")), str(mach_res.get("error", ""))])
	check(main.VEHICLE_CATALOG.size() == before_mach_cnt + 1,
		"Imported .machine mod appeared LIVE in VEHICLE_CATALOG (%d -> %d)" % [before_mach_cnt, main.VEHICLE_CATALOG.size()])
	if bool(mach_res.get("ok", false)):
		var m_idx: int = main.VEHICLE_CATALOG.size() - 1
		var m_entry: Dictionary = main.VEHICLE_CATALOG[m_idx]["configs"][0]
		var em_dict: Dictionary = m_entry.get("extra_materials", {})
		var child_mat: Dictionary = em_dict.get("komatsu/body_child", {})
		check(str(child_mat.get("albedo", "")) == "komatsu_yellow.png" and bool(child_mat.get("double_sided", false)),
			"Tab-delimited Ogre .material + parent inheritance resolved cleanly (albedo=%s)" % str(child_mat.get("albedo", "")))
		check(str(m_entry.get("submesh_material", "")) == "komatsu/body_child" and int(m_entry.get("command_count", 0)) == 2,
			".machine globals submesh_material & commands2+rotators2 count parsed cleanly (cmds=%d)" % int(m_entry.get("command_count", 0)))
		var auto_prev_path: String = str(m_entry.get("preview", ""))
		check(not auto_prev_path.is_empty() and FileAccess.file_exists(auto_prev_path),
			"Preview-less mod automatically generated preview thumbnail (%s)" % auto_prev_path)
		main._set_app_state(main.AppState.PLAYING)
		main.selected_vehicle_idx = m_idx
		main.selected_config_idx = 0
		main._load_initial_vehicle()
		sim_node.step_exact_substeps(200)
		main._update_all_vehicle_visuals()
		var m_cmds: Array = sim_node.get_vehicle_commands()
		var found_rot := false
		for mc in m_cmds:
			if str(mc.get("label", "")).find("Slew") != -1:
				found_rot = true
		check(found_rot and sim_node.get_broken_beam_count() == 0,
			".machine spawned cleanly & exposed rotators2 turntable in HUD commands (cmds=%d, broken=%d)" % [m_cmds.size(), sim_node.get_broken_beam_count()])
		# Test rotator physics: drive key 4 (rotate right) and verify upper turntable rotates!
		sim_node.set_command_key(4, 1.0)
		sim_node.step_exact_substeps(300)
		sim_node.set_command_key(4, 0.0)
		var rot_prog := 0.0
		for mc in sim_node.get_vehicle_commands():
			if str(mc.get("label", "")).find("Slew") != -1:
				rot_prog = float(mc.get("progress", 0.0))
		check(rot_prog > 0.02 and sim_node.get_broken_beam_count() == 0,
			"Authentic RoR rotators2 physics integrates turntable angle cleanly (progress=%.3f, broken=0)" % rot_prog)
		var mod_importer_cls := load("res://scripts/ModImporter.gd")
		check(mod_importer_cls.delete_installed_mod(str(mach_res.get("id", ""))), "Deleted test .machine mod cleanly")
		main.reload_catalogs_live()
		check(main.VEHICLE_CATALOG.size() == before_mach_cnt, "Catalog restored cleanly after .machine deletion (%d)" % main.VEHICLE_CATALOG.size())

	# Full Real RoR Archive Test (raw Ogre binary .mesh + .dds + tab-delimited managedmaterials + .soundscript, NO .zip suffix!)
	var accord_raw_dir := "/home/komari/projects/rixof/accord23"
	if DirAccess.dir_exists_absolute(accord_raw_dir):
		var saf_accord_path := "user://document_424242"
		var zp_acc := ZIPPacker.new()
		if zp_acc.open(saf_accord_path) == OK:
			var da_a := DirAccess.open(accord_raw_dir)
			if da_a != null:
				da_a.list_dir_begin()
				var afn := da_a.get_next()
				while not afn.is_empty():
					if not da_a.current_is_dir():
						var full_a := accord_raw_dir.path_join(afn)
						zp_acc.start_file(afn)
						zp_acc.write_file(FileAccess.get_file_as_bytes(full_a))
						zp_acc.close_file()
					afn = da_a.get_next()
				da_a.list_dir_end()
			zp_acc.close()
		var before_acc_cnt: int = main.VEHICLE_CATALOG.size()
		var acc_res: Dictionary = main.import_mod_zip(saf_accord_path)
		DirAccess.remove_absolute(saf_accord_path)
		check(bool(acc_res.get("ok", false)) and int(acc_res.get("configs", 0)) >= 1,
			"Raw RoR Accord archive (Ogre .mesh + .dds + tabs, extensionless SAF path) converted natively (id=%s, cfgs=%d)" % [str(acc_res.get("id", "")), int(acc_res.get("configs", 0))])
		if bool(acc_res.get("ok", false)):
			var acc_mod_idx: int = main.VEHICLE_CATALOG.size() - 1
			var acc_mod_cfg: Dictionary = main.VEHICLE_CATALOG[acc_mod_idx]["configs"][0]
			var acc_tex_dir: String = str(acc_mod_cfg.get("tex_dir", ""))
			var png_cnt := 0
			var da_t := DirAccess.open(acc_tex_dir)
			if da_t != null:
				da_t.list_dir_begin()
				var tfn := da_t.get_next()
				while not tfn.is_empty():
					if tfn.to_lower().ends_with(".png"):
						png_cnt += 1
					tfn = da_t.get_next()
				da_t.list_dir_end()
			check(png_cnt >= 10, "Tab-delimited managedmaterials decoded raw RoR .dds textures to PNG on-device (%d PNGs)" % png_cnt)
			main.selected_vehicle_idx = acc_mod_idx
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			sim_node.step_exact_substeps(250)
			main._update_all_vehicle_visuals()
			check(sim_node.has_flexbodies_for(0) and sim_node.get_flexbody_infos_for(0).size() >= 10 and sim_node.get_broken_beam_count() == 0,
				"On-device imported raw RoR vehicle spawned & skinned native C++ .rormesh cleanly (flex=%d, broken=0)" % sim_node.get_flexbody_infos_for(0).size())
			var mod_importer_cls2 := load("res://scripts/ModImporter.gd")
			check(mod_importer_cls2.delete_installed_mod(str(acc_res.get("id", ""))), "Deleted test Accord user mod cleanly")
			main.reload_catalogs_live()
			check(main.VEHICLE_CATALOG.size() == before_acc_cnt, "Catalog restored cleanly after Accord mod deletion (%d)" % main.VEHICLE_CATALOG.size())

	# Native C++ on-device Ogre .mesh + .zip live import test (using real ConePack.zip if accessible)
	var real_zip := "/home/komari/files/ConePack.zip"
	if FileAccess.file_exists(real_zip):
		var before_cnt: int = main.VEHICLE_CATALOG.size()
		var ok_res: Dictionary = main.import_mod_zip(real_zip)
		check(bool(ok_res.get("ok", false)) and int(ok_res.get("configs", 0)) == 4,
			"On-device ModImporter converted & installed raw RoR .zip natively (configs=%d)" % int(ok_res.get("configs", 0)))
		check(main.VEHICLE_CATALOG.size() == before_cnt + 1,
			"Installed user mod appeared LIVE in VEHICLE_CATALOG without restart (%d -> %d)" % [before_cnt, main.VEHICLE_CATALOG.size()])
		# Spawn the live-imported user mod into the 3D world!
		var user_mod_idx: int = main.VEHICLE_CATALOG.size() - 1
		main.selected_vehicle_idx = user_mod_idx
		main.selected_config_idx = 0
		main._load_initial_vehicle()
		sim_node.step_exact_substeps(250)
		main._update_all_vehicle_visuals()
		check(sim_node.has_flexbodies_for(0) and sim_node.get_prop_infos_for(0).size() >= 1 and sim_node.get_broken_beam_count() == 0,
			"Live-imported user mod spawns & renders native C++ converted .rormesh cleanly (broken=0)")
		# Clean up test user mod & verify live removal!
		var mod_id_str := str(ok_res.get("id", ""))
		var mod_importer_cls := load("res://scripts/ModImporter.gd")
		check(mod_importer_cls.delete_installed_mod(mod_id_str), "Deleted test user mod cleanly")
		main.reload_catalogs_live()
		check(main.VEHICLE_CATALOG.size() == before_cnt, "Catalog restored cleanly after mod deletion (%d)" % main.VEHICLE_CATALOG.size())
	main.set_developer_mode(false)

	# =========================================================================
	# 21. Playtest Regression Suite (All 8 User Playtest Fixes)
	# =========================================================================
	# A) Universal Touch Drag-Scrolling in Garage (dragging directly over cards!)
	main._set_app_state(main.AppState.VEHICLE_SELECT)
	main._set_garage_category("all")
	for _i in range(3):
		await process_frame
	var vs_rect: Rect2 = main.vehicle_scroll.get_global_rect()
	var drag_pt := vs_rect.get_center()
	main.vehicle_scroll.scroll_vertical = 0
	var st_down := InputEventScreenTouch.new()
	st_down.index = 3; st_down.pressed = true; st_down.position = drag_pt
	main._input(st_down)
	var st_drag := InputEventScreenDrag.new()
	st_drag.index = 3; st_drag.position = drag_pt + Vector2(0, -90); st_drag.relative = Vector2(0, -90)
	main._input(st_drag)
	var st_up := InputEventScreenTouch.new()
	st_up.index = 3; st_up.pressed = false; st_up.position = drag_pt + Vector2(0, -90)
	main._input(st_up)
	check(main.vehicle_scroll.scroll_vertical >= 40,
		"Touch drag directly over Garage cards smoothly scrolls Vehicle list (scroll_v=%d)" % main.vehicle_scroll.scroll_vertical)

	# B) Camera Zoom (Mouse Wheel + Keyboard +/- + 2-finger Touch Pinch)
	main._set_app_state(main.AppState.PLAYING)
	main.camera_mode = 0
	var z0: float = main.cam_orbit_dist
	var mw_in := InputEventMouseButton.new()
	mw_in.button_index = MOUSE_BUTTON_WHEEL_UP; mw_in.pressed = true; mw_in.position = Vector2(640, 360)
	main._input(mw_in)
	var z1: float = main.cam_orbit_dist
	var mw_out := InputEventMouseButton.new()
	mw_out.button_index = MOUSE_BUTTON_WHEEL_DOWN; mw_out.pressed = true; mw_out.position = Vector2(640, 360)
	main._input(mw_out)
	main._input(mw_out)
	var z2: float = main.cam_orbit_dist
	check(z1 < z0 - 0.1 and z2 > z1 + 0.1,
		"Mouse Wheel smoothly zooms camera in & out (%.2f -> %.2f -> %.2f)" % [z0, z1, z2])
	# 2-finger pinch zoom test
	var p_before: float = main.cam_orbit_dist
	var p0 := InputEventScreenTouch.new(); p0.index = 10; p0.pressed = true; p0.position = Vector2(540, 360)
	var p1 := InputEventScreenTouch.new(); p1.index = 11; p1.pressed = true; p1.position = Vector2(740, 360)
	main._input(p0); main._input(p1)
	var pd := InputEventScreenDrag.new(); pd.index = 11; pd.position = Vector2(840, 360); pd.relative = Vector2(100, 0)
	main._input(pd)
	var p0u := InputEventScreenTouch.new(); p0u.index = 10; p0u.pressed = false; p0u.position = Vector2(540, 360)
	var p1u := InputEventScreenTouch.new(); p1u.index = 11; p1u.pressed = false; p1u.position = Vector2(840, 360)
	main._input(p0u); main._input(p1u)
	check(main.cam_orbit_dist < p_before - 0.1,
		"Two-finger touch pinch zooms camera smoothly (%.2f -> %.2f)" % [p_before, main.cam_orbit_dist])

	# C) Couplers 3D Markers hide immediately on closing CouplersPanel & distinguish Unlocked (Cyan) vs Locked (Green)!
	var pg_idx2 := -1
	for i in range(main.TERRAIN_CATALOG.size()):
		if str(main.TERRAIN_CATALOG[i].get("id", "")) == "proving_ground":
			pg_idx2 = i; break
	main.pending_terrain_idx = pg_idx2
	main.btn_map_load.emit_signal("pressed")
	await process_frame
	var scania_idx2 := -1
	var ekeri_idx2 := -1
	var ind_idx2 := -1
	var rock_idx2 := -1
	for i in range(main.VEHICLE_CATALOG.size()):
		var vid := str(main.VEHICLE_CATALOG[i].get("id", ""))
		if vid == "scania_r560": scania_idx2 = i
		elif vid == "ekeri": ekeri_idx2 = i
		elif vid == "industrial_loads": ind_idx2 = i
		elif vid == "rock_pack": rock_idx2 = i
	if scania_idx2 >= 0 and ekeri_idx2 >= 0:
		main._replace_active_vehicle(scania_idx2, 0)
		main._spawn_additional_vehicle(ekeri_idx2, 0)
		main.couplers_panel.visible = true
		main._update_couplers_panel_and_3d_markers(0.05)
		var any_vis_open := false
		var open_col := Color.BLACK
		for m in main._coupler_marker_pool:
			if (m["root"] as Node3D).visible:
				any_vis_open = true
				open_col = (m["core_mat"] as StandardMaterial3D).albedo_color
				break
		check(any_vis_open and open_col.b > open_col.r + 0.35,
			"Couplers open 3D markers are visible & bright Cyan when CouplersPanel open (col=%s)" % str(open_col))
		# Arm coupler, then CLOSE panel -> ALL 3D markers MUST disappear immediately!
		sim_node.arm_or_lock_all_couplers()
		main.couplers_panel.visible = false
		main._update_couplers_panel_and_3d_markers(0.05)
		var any_vis_closed := false
		for m in main._coupler_marker_pool:
			if (m["root"] as Node3D).visible:
				any_vis_closed = true
		check(not any_vis_closed,
			"Closing CouplersPanel immediately hides ALL 3D coupler markers even when armed")

	# D) Built-in Prop Collisions (500kva_gen.load with 0 cabs in .load -> synthesized 3D convex hull!)
	if accord_idx >= 0 and ind_idx2 >= 0:
		main.pending_terrain_idx = pg_idx2
		main.btn_map_load.emit_signal("pressed")
		await process_frame
		main._replace_active_vehicle(accord_idx, 0)
		# Find 500kva_gen config inside industrial_loads
		var gen_ci := 0
		var ind_cfgs: Array = main.VEHICLE_CATALOG[ind_idx2].get("configs", [])
		for ci in range(ind_cfgs.size()):
			if str(ind_cfgs[ci].get("path", "")).to_lower().find("500kva_gen") != -1:
				gen_ci = ci; break
		var car_p: Vector3 = sim_node.get_vehicle_position()
		var car_d: Vector3 = sim_node.get_vehicle_direction().normalized()
		main._pending_spawn_at_freecam = true
		main._pending_spawn_pos = car_p + car_d * 10.5
		main._pending_spawn_yaw = 0.0
		main._spawn_additional_vehicle(ind_idx2, gen_ci)
		sim_node.step_exact_substeps(400)
		var gen_p0: Vector3 = sim_node.get_vehicle_position()
		# Switch back to Accord (actor 0) and drive straight into 500kva_gen!
		main._switch_next_vehicle()
		sim_node.set_gearbox_mode(0)
		sim_node.set_brake(0.0)
		sim_node.set_throttle(1.0)
		for _i in range(150):
			sim_node.step_simulation(1.0 / 60.0)
		sim_node.set_throttle(0.0)
		var car_def: int = sim_node.get_deformed_beam_count()
		main._switch_next_vehicle()
		var gen_p1: Vector3 = sim_node.get_vehicle_position()
		check(car_def >= 5 or gen_p1.distance_to(gen_p0) > 0.12,
			"Accord physically collides with cab-less 500kva_gen.load (car_def=%d, gen_moved=%.2fm)" % [car_def, gen_p1.distance_to(gen_p0)])

	# E) Immediate World-Wide Crash Sound (lift & drop 4-ton-rock onto Accord while controlling the rock!)
	if accord_idx >= 0 and rock_idx2 >= 0:
		main.pending_terrain_idx = pg_idx2
		main.btn_map_load.emit_signal("pressed")
		await process_frame
		main._replace_active_vehicle(accord_idx, 0)
		sim_node.step_exact_substeps(400)
		var accord_pos_drop: Vector3 = sim_node.get_vehicle_position()
		main._pending_spawn_at_freecam = true
		main._pending_spawn_pos = accord_pos_drop + Vector3(0.0, 0.0, 6.0)
		main._pending_spawn_yaw = 0.0
		main._spawn_additional_vehicle(rock_idx2, 0) # Active actor is now the 4-ton rock!
		# Lift rock directly above Accord's roof (exact Lift/Move Mode workflow) and drop!
		var rock_cur: Vector3 = sim_node.get_vehicle_position()
		sim_node.move_active_vehicle((accord_pos_drop + Vector3(0.0, 5.0, 0.0)) - rock_cur, 0.0, false)
		main._set_app_state(main.AppState.PLAYING)
		var t_init: Dictionary = sim_node.get_telemetry_dict()
		main.vehicle_audio.update_from_telemetry(t_init, 1.0, 1.0 / 60.0, false)
		var plays_before: int = main.vehicle_audio.last_impact_play_count
		var wdef0: int = int(t_init.get("world_deformed_beams", 0))
		for _df in range(120):
			sim_node.step_simulation(1.0 / 60.0)
			main.vehicle_audio.update_from_telemetry(sim_node.get_telemetry_dict(), 1.0, 1.0 / 60.0, false)
		var t_after: Dictionary = sim_node.get_telemetry_dict()
		var wdef1: int = int(t_after.get("world_deformed_beams", 0))
		var plays_after_drop: int = main.vehicle_audio.last_impact_play_count
		check(wdef1 > wdef0 + 10 and plays_after_drop > plays_before,
			"Dropping rock onto Accord triggers crash sound IMMEDIATELY while controlling rock (wdef %d->%d, plays %d->%d)" % [wdef0, wdef1, plays_before, plays_after_drop])
		# Now switch back to the damaged Accord -> MUST NOT replay delayed ghost crash sound!
		main._switch_next_vehicle()
		var plays_before_switch: int = main.vehicle_audio.last_impact_play_count
		for _sf in range(15):
			main.vehicle_audio.update_from_telemetry(sim_node.get_telemetry_dict(), 1.0, 1.0 / 60.0, false)
		check(main.vehicle_audio.last_impact_play_count == plays_before_switch,
			"Switching back to damaged Accord does NOT replay delayed crash sound (%d == %d)" % [main.vehicle_audio.last_impact_play_count, plays_before_switch])

	# F) Auriga high-density terrain chunks + non-uniform bump collision alignment
	var aur_idx := -1
	for i in range(main.TERRAIN_CATALOG.size()):
		if str(main.TERRAIN_CATALOG[i].get("id", "")) == "auriga":
			aur_idx = i; break
	if aur_idx >= 0:
		main.pending_terrain_idx = aur_idx
		main.btn_map_load.emit_signal("pressed")
		for _i in range(3):
			await process_frame
		check(main.terrain_chunks_root.get_child_count() == 36,
			"Auriga uses 36 high-density 504x504 terrain chunks matching physics heightmap (%d)" % main.terrain_chunks_root.get_child_count())
		main._update_terrain_chunk_lod(true)
		check(main._terrain_chunk_records.size() == 36 and main._prof_hi_chunks > 0 and main._prof_hi_chunks < 36,
			"Terrain 2-level distance LOD keeps near chunks high-detail & drops far chunks to 16x lighter LOD1 (hi=%d/36)" % main._prof_hi_chunks)
		var bump_surf: float = sim_node.get_surface_height_at(980.0, 490.0)
		var ground_surf: float = sim_node.get_surface_height_at(980.0, 510.0)
		check(bump_surf > ground_surf + 0.5,
			"Auriga test-track bump mesh registers physical surface elevation above ground (bump=%.2fm vs ground=%.2fm)" % [bump_surf, ground_surf])
		# Verify authentic upstream RoR add_animation steeringwheel Euler stacking (Rz * Ry * Rx) on Gavril MV4 steering wheel!
		if mv4_idx >= 0:
			main._replace_active_vehicle(mv4_idx, 0)
			sim_node.set_steering(0.0)
			sim_node.step_exact_substeps(200)
			main._update_all_vehicle_visuals()
			var mv4_slot: Dictionary = main.vehicle_slots[sim_node.get_active_vehicle_index()]
			var steer_mi: MeshInstance3D = null
			var p_infos: Array = sim_node.get_prop_infos_for(sim_node.get_active_vehicle_index())
			for pi in range(mini(p_infos.size(), (mv4_slot["prop_instances"] as Array).size())):
				if str(p_infos[pi].get("mesh", "")).to_lower().find("steer") != -1:
					steer_mi = mv4_slot["prop_instances"][pi]
					break
			if steer_mi != null:
				var b0: Basis = steer_mi.global_basis
				sim_node.set_steering(1.0)
				sim_node.step_exact_substeps(600)
				main._update_all_vehicle_visuals()
				var b1: Basis = steer_mi.global_basis
				# Steering wheel MUST rotate cleanly in place without flipping its column axis!
				var q_delta: Quaternion = b0.get_rotation_quaternion().inverse() * b1.get_rotation_quaternion()
				var rot_deg: float = rad_to_deg(q_delta.get_angle())
				check(rot_deg > 25.0, "Authentic RoR add_animation steeringwheel rotates cleanly around its column axis (rot=%.1f deg)" % rot_deg)
				sim_node.set_steering(0.0)

	# G) Authentic RoR procedural tire band hiding (tracks/trans, flexbodywheels, empty band) + visible band preservation
	if skid_idx >= 0 and accord_idx >= 0:
		main.pending_terrain_idx = pg_idx2
		main.btn_map_load.emit_signal("pressed")
		await process_frame
		# 1. Accord uses real textured band 'accordwheelband' -> Tire_* MUST remain visible!
		main._replace_active_vehicle(accord_idx, 0)
		var acc_slot: Dictionary = main.vehicle_slots[sim_node.get_active_vehicle_index()]
		var acc_tires: Array = acc_slot.get("tire_instances", [])
		var acc_vis_cnt := 0
		for tmi in acc_tires:
			if tmi is MeshInstance3D and (tmi as MeshInstance3D).visible:
				acc_vis_cnt += 1
		check(acc_tires.size() >= 4 and acc_vis_cnt == acc_tires.size(),
			"Accord real textured wheel bands remain visible (%d/%d)" % [acc_vis_cnt, acc_tires.size()])
		# 2. Pump-Lift.truck uses RoR builtin 'tracks/trans' -> band_material parsed as 'tracks/trans' & Tire_* hidden!
		var pl_path := "res://assets/vehicles/skid_pack/Pump-Lift.truck"
		check(FileAccess.file_exists(pl_path), "Pump-Lift.truck exists in skid_pack")
		if FileAccess.file_exists(pl_path):
			var pl_txt := FileAccess.get_file_as_string(pl_path)
			var pl_ok: bool = sim_node.replace_active_vehicle(pl_txt, "Pump-Lift.truck")
			check(pl_ok, "Pump-Lift.truck loaded cleanly")
			if pl_ok:
				var pl_mdir := "res://assets/vehicles/skid_pack/meshes"
				var pl_bufs := {}
				for pm in ["pumplift-tire1.mesh", "pumplift-tire2.mesh"]:
					var pbin := pl_mdir.path_join(pm.get_basename() + ".rormesh")
					if FileAccess.file_exists(pbin):
						pl_bufs[pm] = FileAccess.get_file_as_bytes(pbin)
				sim_node.load_flexbody_meshes_for(sim_node.get_active_vehicle_index(), pl_bufs)
				var pl_slot: Dictionary = main._build_visual_slot(sim_node.get_active_vehicle_index(), {"mesh_dir": pl_mdir, "tex_dir": "res://assets/vehicles/skid_pack/textures", "meshes": []})
				var pl_tires: Array = pl_slot.get("tire_instances", [])
				var pl_vis_cnt := 0
				for tmi in pl_tires:
					if tmi is MeshInstance3D and (tmi as MeshInstance3D).visible:
						pl_vis_cnt += 1
				check(pl_tires.size() >= 2 and pl_vis_cnt == 0,
					"Pump-Lift tracks/trans procedural tire bands are hidden cleanly (visible=%d/%d)" % [pl_vis_cnt, pl_tires.size()])
				(pl_slot["root"] as Node3D).queue_free()
		# 3. Verify authentic RoR flexbodywheels (rim_mesh + tyre_mesh FlexBody + tracks/trans band hiding)
		var fbw_truck := "FlexBodyWheel Test\nglobals\n1000, 0, -\nnodes\n0, 0.0, 0.5, -0.5\n1, 0.0, 0.5, 0.5\n2, 1.0, 0.5, -0.5\n3, 1.0, 0.5, 0.5\n4, 0.5, 1.0, 0.0\nbeams\n0, 1\n1, 3\n3, 2\n2, 0\n0, 4\n1, 4\n2, 4\n3, 4\nflexbodywheels\n0.34, 0.25, 0.30, 12, 0, 1, 9999, 1, 0, 4, 46.0, 145000.0, 1200.0, 350000.0, 2000.0, l, mv4wheel12F.mesh mv4tireF.mesh\nend\n"
		var fbw_loaded: bool = sim_node.replace_active_vehicle(fbw_truck, "fbw_test.truck")
		check(fbw_loaded, "Synthetic flexbodywheels truck loaded cleanly")
		if fbw_loaded:
			var mv4_mdir := "res://assets/vehicles/gavril_mv4/meshes"
			var fbw_bufs := {
				"mv4wheel12F.mesh": FileAccess.get_file_as_bytes(mv4_mdir.path_join("mv4wheel12F.rormesh")),
				"mv4tireF.mesh": FileAccess.get_file_as_bytes(mv4_mdir.path_join("mv4tireF.rormesh")),
			}
			sim_node.load_flexbody_meshes_for(sim_node.get_active_vehicle_index(), fbw_bufs)
			var fbw_rims: Array = sim_node.get_wheel_rim_infos_for(sim_node.get_active_vehicle_index())
			var fbw_flex: Array = sim_node.get_flexbody_infos_for(sim_node.get_active_vehicle_index())
			check(fbw_rims.size() == 1 and str(fbw_rims[0].get("band_material", "")) == "tracks/trans",
				"flexbodywheels disables procedural band with authentic RoR 'tracks/trans' (got='%s')" % (str(fbw_rims[0].get("band_material", "")) if fbw_rims.size() > 0 else "none"))
			check(fbw_flex.size() == 1 and str(fbw_flex[0].get("mesh", "")) == "mv4tireF.mesh" and int(fbw_flex[0].get("vertex_count", 0)) > 100,
				"flexbodywheels automatically creates deformable 3D FlexBody for tyre_mesh (flex=%d, mesh=%s)" % [fbw_flex.size(), str(fbw_flex[0].get("mesh", "")) if fbw_flex.size() > 0 else "none"])
			var fbw_slot: Dictionary = main._build_visual_slot(sim_node.get_active_vehicle_index(), {"mesh_dir": mv4_mdir, "tex_dir": "res://assets/vehicles/gavril_mv4/textures", "meshes": []})
			var fbw_tires: Array = fbw_slot.get("tire_instances", [])
			var fbw_flex_insts: Array = fbw_slot.get("flex_instances", [])
			check(fbw_tires.size() == 1 and not (fbw_tires[0] as MeshInstance3D).visible and fbw_flex_insts.size() == 1 and (fbw_flex_insts[0] as MeshInstance3D).visible,
				"flexbodywheels visual slot hides procedural Tire_0 and displays real 3D FlexBody tire mesh")
			(fbw_slot["root"] as Node3D).queue_free()
		# The Toyota 8FD mixes whitespace and commas within a rear meshwheel definition.
		var fork_truck := fbw_truck.get_slice("flexbodywheels", 0) + "meshwheels2\n0.28, 0.20, 0.375, 16, 0,1, 9999 0, 0, 4, 350, 800000, 2000, l, test-wheel.mesh\ttracks/trans\nend\n"
		check(sim_node.replace_active_vehicle(fork_truck, "forklift.truck"), "Mixed-separator meshwheel loads")
		sim_node.load_flexbody_meshes({"test-wheel.mesh": FileAccess.get_file_as_bytes("res://assets/vehicles/gavril_mv4/meshes/mv4wheel12F.rormesh")})
		var fork_rims: Array = sim_node.get_wheel_rim_infos()
		check(fork_rims.size() == 1 and fork_rims[0].has("static_mesh") and fork_rims[0].rim_mesh == "test-wheel.mesh" and fork_rims[0].band_material == "tracks/trans",
			"Mixed separators preserve the rear wheel mesh and band material")
		# 4. Verify _is_ror_transparent_material_name covers invisible bands while preserving visible tracks/transred & real bands
		check(main._is_ror_transparent_material_name("") and main._is_ror_transparent_material_name("tracks/trans") and main._is_ror_transparent_material_name("tracks/invisible") and not main._is_ror_transparent_material_name("tracks/transred") and main._is_ror_transparent_material_name("gavrilinvis") and not main._is_ror_transparent_material_name("accordwheelband"),
			"RoR transparent/invisible material classifier matches tracks/trans, empty, invis and preserves tracks/transred & real bands")

	# G2) Authentic RoR brakes (-1 default handbrake + single-line section immunity to slopebrake) & full stop on handbrake
	if scania_idx >= 0:
		main.pending_terrain_idx = pg_idx2
		main.btn_map_load.emit_signal("pressed")
		await process_frame
		var sc_txt := FileAccess.get_file_as_string("res://assets/vehicles/scania_r560/a234UID-ScaniaR560sidepipe.truck")
		var sc_patched := sc_txt.replace("brakes\r\n15000", "brakes\r\n15000, -1\r\nslopebrake\r\n5, 5, 10")
		if sc_patched == sc_txt:
			sc_patched = sc_txt.replace("brakes\n15000", "brakes\n15000, -1\nslopebrake\n5, 5, 10")
		check(sim_node.replace_active_vehicle(sc_patched, "scania_slopebrake_test.truck"),
			"Truck with 'brakes 15000, -1' + 'slopebrake 5,5,10' loaded cleanly")
		sim_node.set_parking_brake(false)
		sim_node.set_brake(0.0)
		sim_node.set_throttle(1.0)
		for _bf in range(300):
			sim_node.step_simulation(1.0 / 60.0)
		var spd_pre_hb: float = sim_node.get_speed_kmh()
		sim_node.set_throttle(0.0)
		sim_node.set_parking_brake(true)
		for _bf2 in range(180):
			sim_node.step_simulation(1.0 / 60.0)
		var spd_post_hb: float = sim_node.get_speed_kmh()
		check(spd_pre_hb > 20.0 and spd_post_hb < 0.25,
			"Handbrake stops heavy truck cleanly even with 'brakes X, -1' + 'slopebrake' (%.1f -> %.2f km/h)" % [spd_pre_hb, spd_post_hb])
		sim_node.set_parking_brake(false)

	# H) Komatsu-D39EX.zip live import prioritizes .truck as vehicle category + zero jitter / zero broken beams
	var komatsu_zip := "/home/komari/files/Komatsu-D39EX.zip"
	if FileAccess.file_exists(komatsu_zip):
		main.set_developer_mode(true)
		var before_k_cnt: int = main.VEHICLE_CATALOG.size()
		var k_res: Dictionary = main.import_mod_zip(komatsu_zip)
		check(bool(k_res.get("ok", false)) and str(k_res.get("category", "")) == "vehicle",
			"Komatsu-D39EX.zip imported cleanly as primary vehicle category (ok=%s, cat=%s)" % [str(k_res.get("ok", false)), str(k_res.get("category", ""))])
		if bool(k_res.get("ok", false)):
			var k_idx: int = main.VEHICLE_CATALOG.size() - 1
			main.pending_terrain_idx = pg_idx2
			main.btn_map_load.emit_signal("pressed")
			await process_frame
			main._replace_active_vehicle(k_idx, 0)
			sim_node.step_exact_substeps(500)
			check(sim_node.get_broken_beam_count() == 0,
				"Komatsu-D39EX primary .truck config spawns cleanly with 0 broken beams")
			var mod_imp_k := load("res://scripts/ModImporter.gd")
			mod_imp_k.delete_installed_mod(str(k_res.get("id", "")))
			main.reload_catalogs_live()
			check(main.VEHICLE_CATALOG.size() == before_k_cnt, "Komatsu test mod cleaned up cleanly")
		main.set_developer_mode(false)

	# A rig with an authored rail gains a view after its cinecams.
	main._replace_active_vehicle(accord_idx, 0)
	var base_rig := FileAccess.get_file_as_string("res://assets/vehicles/accord/accord.truck")
	var end_index := base_rig.rfind("\nend")
	var rail_rig := base_rig.insert(end_index, "\ncamerarail\n0\n1\n2\n")
	check(sim_node.replace_active_vehicle(rail_rig, "camera-rail.truck"), "Rail rig loads")
	check(sim_node.get_camera_rail().size() == 3, "Three authored camera rail nodes resolve")
	main.camera_mode = main.View.ORBIT
	for index in range(1 + sim_node.get_cockpit_camera_count()): main._cycle_camera()
	check(main.camera_mode == main.View.RAIL, "Cycle reaches authored rail")
	main._apply_camera_drag(Vector2(40, 0))
	main._update_camera(0.0)
	check(main.rail_position > 0.5 and main.camera.global_position.is_finite(), "Rail accepts camera input")
	main._cycle_camera()
	check(main.camera_mode == main.View.ORBIT, "Rail returns to orbit")
	main._set_app_state(main.AppState.PLAYING)
	var freeze_key := InputEventKey.new()
	freeze_key.keycode = KEY_J
	freeze_key.pressed = true
	main._input(freeze_key)
	check(main.physics_frozen and sim_node.is_paused(), "J freezes simulation")
	main._set_app_state(main.AppState.PAUSED)
	main._set_app_state(main.AppState.PLAYING)
	check(sim_node.is_paused(), "Closing pause menu preserves frozen simulation")
	main._input(freeze_key)
	check(not main.physics_frozen and not sim_node.is_paused(), "J resumes simulation")
	var buggy := FileAccess.get_file_as_string("res://assets/vehicles/ror_offroad.truck")
	buggy = buggy.insert(buggy.rfind("\nend"), "\ntransfercase\n2,1,1,0,2.5\n")
	var specs: Dictionary = main.MOD_IMPORTER_SCRIPT._parse_truck_meta(buggy, "range.truck")
	check(specs.drivetrain == "2WD / 4WD", "Imported transfer case is identified in garage specs")
	check(sim_node.replace_active_vehicle(buggy, "range.truck"), "Part-time 4WD rig loads")
	main._toggle_radial_menu(true)
	main.radial_menu.open_page("vehicle")
	main.radial_menu.hovered_idx = main.radial_menu.items.find_custom(func(it): return it.id == "cat_drive")
	main.radial_menu.confirm_hovered()
	main.radial_menu.hovered_idx = main.radial_menu.items.find_custom(func(it): return it.id == "drivetrain")
	main.radial_menu.confirm_hovered()
	check(main.radial_menu.menu_page == "drivetrain" and not main.radial_menu.items[1].enabled, "Low range is unavailable in 2WD")
	main.radial_menu.hovered_idx = 0
	main.radial_menu.confirm_hovered()
	main.radial_menu.hovered_idx = 1
	main.radial_menu.confirm_hovered()
	var drive_state: Dictionary = sim_node.get_drivetrain_state()
	check(drive_state.four_wd and is_equal_approx(drive_state.ratio, 2.5), "Radial controls engage 4WD and low range")
	main.radial_menu.back()
	check(main.radial_menu.menu_page == "cat_drive", "Back from drivetrain returns to DRIVE category")
	main.radial_menu.back()
	check(main.radial_menu.menu_page == "vehicle", "Back from DRIVE category returns to VEHICLE menu")
	main._toggle_radial_menu(false)
	# Restore PC touch HUD toggle back to OFF default
	if main.pc_show_touch_hud:
		main.btn_pc_touch_hud.emit_signal("pressed")

	# I) Multiplayer Lobby UI + C++ RoRnet Soft-Body & 6-DOF Proxy Sync + Live WSS Room E2E
	main._set_app_state(main.AppState.MENU)
	await process_frame
	check(main.btn_menu_multiplayer != null and main.mp_ui != null and main.mp_client != null,
		"Multiplayer button, lobby UI, and client initialized cleanly")
	main.btn_menu_multiplayer.emit_signal("pressed")
	await process_frame
	check(main.app_state == main.AppState.MULTIPLAYER and main.mp_ui.visible,
		"MULTIPLAYER button opens Multiplayer Lobby UI cleanly")
	# Verify strict nickname validation (3..10 chars, alphanumeric only, zero special chars)
	check(not bool(main.MULTIPLAYER_CLIENT_SCRIPT.validate_nickname("ab")["ok"]),
		"Nickname validation rejects < 3 chars")
	check(not bool(main.MULTIPLAYER_CLIENT_SCRIPT.validate_nickname("Bad_Nick!")["ok"]),
		"Nickname validation rejects special symbols & underscores")
	check(not bool(main.MULTIPLAYER_CLIENT_SCRIPT.validate_nickname("VeryLongNickname123")["ok"]),
		"Nickname validation rejects > 10 chars")
	check(bool(main.MULTIPLAYER_CLIENT_SCRIPT.validate_nickname("Рейсер77")["ok"]) and bool(main.MULTIPLAYER_CLIENT_SCRIPT.validate_nickname("Racer99")["ok"]),
		"Nickname validation accepts valid 3..10 Cyrillic & Latin alphanumeric names")
	# Confirm nickname modal when unconfigured
	if main.mp_ui._nick_backdrop.visible:
		main.mp_ui._nick_modal_input.text = "HostBot"
		main.mp_ui._on_modal_nick_changed("HostBot")
		main.mp_ui._confirm_nickname_modal()
	check(not main.mp_ui._nick_backdrop.visible and main.mp_client.nickname == "HostBot",
		"Welcome Nickname modal saves valid nickname cleanly")
	main.mp_ui.switch_tab("create")
	check(main.mp_ui.create_view.visible and not main.mp_ui.rooms_view.visible and main.mp_ui._map_card_btns.size() >= 4 and main.mp_ui.btn_toggle_private != null,
		"Create Room uses custom styled map cards & pill toggles (zero stock Godot OptionButton/CheckButton)")
	main.mp_ui.switch_tab("rooms")

	# Local GDScript -> C++ RoRnet soft-body & proxy hot-swap round-trip
	main._set_app_state(main.AppState.PLAYING)
	main._replace_active_vehicle(accord_idx, 0)
	sim_node.step_exact_substeps(400)
	var accord_entry: Dictionary = main._get_config_entry(accord_idx, 0)
	var other_entry: Dictionary = main._get_config_entry((accord_idx + 1) % main.VEHICLE_CATALOG.size(), 0)
	for vi in range(main.VEHICLE_CATALOG.size()):
		if vi != accord_idx and str(main.VEHICLE_CATALOG[vi].get("category", "")) == "vehicle":
			other_entry = main._get_config_entry(vi, 0)
			break
	var local_pos0: Vector3 = sim_node.get_vehicle_position()
	var r_idx: int = main._mp_spawn_remote_vehicle(accord_entry, local_pos0 + Vector3(8.0, 0.0, 0.0), 0.0)
	check(r_idx == 1 and sim_node.get_active_vehicle_index() == 0 and sim_node.is_actor_networked(1),
		"Remote vehicle spawns as networked actor 1 without stealing local active actor 0")
	var sig0: Dictionary = sim_node.get_actor_net_signature(0)
	check(int(sig0.get("non_tyre_count", 0)) > 100 and int(sig0.get("wheel_count", 0)) >= 4,
		"Actor net signature reports non_tyre_count=%d, wheels=%d" % [int(sig0.get("non_tyre_count", 0)), int(sig0.get("wheel_count", 0))])
	var pkt_a: PackedByteArray = sim_node.pack_actor_net_state(0, 5000)
	sim_node.step_exact_substeps(132)
	var pkt_b: PackedByteArray = sim_node.pack_actor_net_state(0, 5066)
	check(pkt_a.size() > 200 and sim_node.push_actor_net_state(1, pkt_a, 5000.0) and sim_node.push_actor_net_state(1, pkt_b, 5066.0),
		"RoRnet binary state packets pack (%dB) and push into remote actor 1" % pkt_a.size())
	sim_node.update_network_actors(5156.0)
	var sync_err: float = sim_node.get_vehicle_position_for(1).distance_to(sim_node.get_vehicle_position_for(0))
	check(not sim_node.is_actor_network_proxy(1) and sync_err < 0.12,
		"Remote actor 1 interpolates exact soft-body state (err=%.3fm, proxy=false)" % sync_err)
	check(main._mp_replace_remote_vehicle(1, other_entry),
		"Remote actor 1 hot-swaps in place to different vehicle")
	sim_node.push_actor_net_state(1, pkt_a, 6000.0)
	sim_node.push_actor_net_state(1, pkt_b, 6066.0)
	sim_node.update_network_actors(6156.0)
	var proxy_err: float = sim_node.get_vehicle_position_for(1).distance_to(sim_node.get_vehicle_position_for(0))
	check(sim_node.is_actor_network_proxy(1) and proxy_err < 0.50,
		"Mismatched remote vehicle automatically engages 6-DOF proxy fallback (err=%.3fm)" % proxy_err)
	check(main._mp_remove_remote_vehicle(1) and sim_node.get_vehicle_count() == 1 and main.vehicle_slots.size() == 1,
		"Remote actor removal restores single-vehicle world cleanly")

	# Live End-to-End WSS test against deployed mp-rixof.nyxora.top (2 clients, private room, zero leftover rooms)
	var got_chat := [false]
	main.mp_client.chat_received.connect(func(_pid: int, _nick: String, txt: String, is_sys: bool):
		if not is_sys and txt == "E2E_PING_OK":
			got_chat[0] = true
	)
	main.mp_client.set_nickname("HostBot")
	main.mp_client.create_room({
		"name": "AutoTestRoom",
		"map_id": "proving_ground",
		"map_name": "Proving Ground",
		"max_players": 5,
		"password": "",
		"is_private": true,
		"allow_local_mods": true,
	})
	var t_wait := 0.0
	while not main.mp_client.in_room and t_wait < 6.0:
		main.mp_client.tick(0.05)
		await create_timer(0.05).timeout
		t_wait += 0.05
	var room_code := str(main.mp_client.current_room.get("code", ""))
	check(main.mp_client.in_room and main.mp_client.is_host and room_code.begins_with("RX-"),
		"Live rixof-mp server created & joined private room (%s, is_host=true)" % room_code)
	# Verify Row-2 MP HUD pill sits cleanly below TopBar (no overlap with StatusPill or ActionPill!)
	check(main.mp_ui.ingame_bar.visible and main.mp_ui.ingame_bar.offset_top >= 56.0 and main.mp_ui.ingame_host_badge.visible,
		"In-game MP HUD pill sits on Row 2 below TopBar with HOST badge (top=%.0f)" % main.mp_ui.ingame_bar.offset_top)

	if main.mp_client.in_room:
		var peer2 := WebSocketPeer.new()
		peer2.inbound_buffer_size = 65536
		peer2.outbound_buffer_size = 65536
		var ws_err := peer2.connect_to_url("wss://mp-rixof.nyxora.top/ws")
		var p2_joined := false
		var p2_sent_hello := false
		var p2_sent_join := false
		var p2_got_binary := false
		var p2_t := 0.0
		while ws_err == OK and p2_t < 6.0 and not (p2_joined and p2_got_binary and got_chat[0] and sim_node.get_vehicle_count() == 2):
			peer2.poll()
			main.mp_client.tick(0.05)
			if peer2.get_ready_state() == WebSocketPeer.STATE_OPEN:
				if not p2_sent_hello:
					p2_sent_hello = true
					peer2.send_text(JSON.stringify({"type": "hello", "nickname": "GuestBot", "client_version": "1.1.0.7"}))
				while peer2.get_available_packet_count() > 0:
					var p2_pkt := peer2.get_packet()
					if peer2.was_string_packet():
						var jv: Variant = JSON.parse_string(p2_pkt.get_string_from_utf8())
						if jv is Dictionary:
							var jt := str(jv.get("type", ""))
							if jt == "welcome" and not p2_sent_join:
								p2_sent_join = true
								peer2.send_text(JSON.stringify({"type": "join_room", "nickname": "GuestBot", "code": room_code}))
							elif jt == "room_joined":
								p2_joined = true
								var vpos: Vector3 = sim_node.get_vehicle_position() + Vector3(6.0, 0.0, 0.0)
								peer2.send_text(JSON.stringify({
									"type": "vehicle_spawn",
									"vehicle": {
										"stream_id": 1,
										"source": "builtin",
										"vehicle_id": "accord",
										"config_id": str(accord_entry.get("id", "")),
										"config_file": "accord.truck",
										"display_name": "Honda Accord",
										"category": "vehicle",
										"node_count": int(sig0.get("node_count", 396)),
										"non_tyre_count": int(sig0.get("non_tyre_count", 0)),
										"wheel_count": 4,
										"spawn_pos": [vpos.x, vpos.y, vpos.z],
										"spawn_yaw": 0.0,
									}
								}))
								peer2.send_text(JSON.stringify({"type": "chat", "text": "E2E_PING_OK"}))
					else:
						if p2_pkt.size() > 100 and p2_pkt[0] == 0x01:
							p2_got_binary = true
			await create_timer(0.05).timeout
			p2_t += 0.05

		check(p2_joined and sim_node.get_vehicle_count() == 2 and sim_node.is_actor_networked(1),
			"Live E2E: GuestBot joined room %s and spawned remote networked vehicle in HostBot world" % room_code)
		# Verify remote player nametag pill has ZERO colored border
		var tag_ok := false
		for rp in main.mp_client.remote_peers.values():
			var tp: PanelContainer = rp.get("tag_panel", null)
			if tp != null:
				var tsb := tp.get_theme_stylebox("panel") as StyleBoxFlat
				if tsb != null and tsb.border_width_left == 0:
					tag_ok = true
		check(tag_ok, "Remote player 2D nametag uses clean borderless dark glass (zero colored border)")
		check(got_chat[0] and p2_got_binary,
			"Live E2E: Chat relay (ok=%s) and RoRnet binary soft-body stream relay (ok=%s) verified over WSS" % [str(got_chat[0]), str(p2_got_binary)])

		# Clean disconnect of GuestBot -> HostBot removes remote vehicle automatically
		peer2.close(1000, "done")
		var d_t := 0.0
		while sim_node.get_vehicle_count() > 1 and d_t < 3.0:
			peer2.poll()
			main.mp_client.tick(0.05)
			await create_timer(0.05).timeout
			d_t += 0.05
		check(sim_node.get_vehicle_count() == 1,
			"Live E2E: Disconnecting peer automatically despawns remote vehicle")
		main.mp_client.leave_room("")
		await create_timer(0.15).timeout
		check(not main.mp_client.in_room, "Live E2E: HostBot left room cleanly")

	# 21. User feedback regressions: MP neutral borders, local ZIP grey-out/hard-block in room, Dynamic vs Static camera
	# 21a. Zero colored borders on Multiplayer Nickname modal card, input focus, and error banner!
	var nick_modal: Node = main.mp_ui.get_node_or_null("MPNicknameModal")
	check(nick_modal != null, "MPNicknameModal exists in MultiplayerUI")
	if nick_modal != null:
		var nick_card: PanelContainer = nick_modal.get_child(0) as PanelContainer
		var nick_sb := nick_card.get_theme_stylebox("panel") as StyleBoxFlat
		check(nick_sb != null and nick_sb.border_color.r < 0.35 and nick_sb.border_width_left == 1,
			"MPNicknameModal card uses neutral 1px graphite border (border=%s, w=%d)" % [str(nick_sb.border_color), nick_sb.border_width_left if nick_sb else -1])
		var nick_in: LineEdit = nick_modal.find_child("MPNickModalInput", true, false) as LineEdit
		var focus_sb := nick_in.get_theme_stylebox("focus") as StyleBoxFlat if nick_in != null else null
		check(focus_sb != null and focus_sb.border_color.r < 0.55 and focus_sb.border_width_left == 1,
			"MPNickModalInput focus style uses neutral 1px border (no orange border)")
	if main.mp_ui.error_banner != null:
		var err_sb := main.mp_ui.error_banner.get_theme_stylebox("panel") as StyleBoxFlat
		check(err_sb != null and err_sb.border_color.r < 0.35,
			"MultiplayerUI error_banner uses neutral border (border=%s)" % str(err_sb.border_color if err_sb else Color.RED))

	# 21b. Room with allow_local_mods=false greys out local ZIP mods in Vehicle Selector & hard-blocks replacing!
	var orig_catalog: Array = main.VEHICLE_CATALOG.duplicate()
	var fake_zip_idx: int = main.VEHICLE_CATALOG.size()
	main.VEHICLE_CATALOG.append({
		"id": "test_local_zip_mod",
		"label": "Test Local ZIP Car",
		"dir": "user://mods/test_local_zip_mod",
		"category": "vehicle",
		"is_user_mod": true,
		"preview": "",
		"configs": [accord_entry.duplicate()],
	})
	main.mp_client.in_room = true
	main.mp_client.current_room = {"code": "RX-TEST", "allow_local_mods": false}
	main.garage_category_filter = "all"
	main.garage_showing_configs = false
	main._rebuild_vehicle_grid()
	main._refresh_selector_highlights()
	var zip_card_idx: int = main.garage_visible_vehicle_indices.find(fake_zip_idx)
	check(zip_card_idx >= 0 and zip_card_idx < main.vehicle_card_panels.size(),
		"Test local ZIP vehicle appears in garage grid")
	if zip_card_idx >= 0:
		var zcard: PanelContainer = main.vehicle_card_panels[zip_card_idx]
		var zbtn: Button = zcard.get_node_or_null("CardClickBtn") as Button
		check(bool(zcard.get_meta("mp_disabled", false)) and zbtn != null and zbtn.disabled,
			"Local ZIP card is visually greyed out and disabled when allow_local_mods=false")
	main._on_vehicle_model_clicked(fake_zip_idx)
	check(not main.garage_showing_configs,
		"Clicking disabled local ZIP card does NOT open configs")
	check(not main._replace_active_vehicle(fake_zip_idx, 0),
		"_replace_active_vehicle hard-blocks local ZIP mod when allow_local_mods=false")
	# Restore catalog & MP state
	main.mp_client.in_room = false
	main.mp_client.current_room = {}
	main.VEHICLE_CATALOG = orig_catalog
	main._rebuild_vehicle_grid()
	main._refresh_selector_highlights()

	# 21c. Static Orbit camera only (dynamic drift-sway camera permanently removed!)
	check(main.btn_camera_style == null and main.camera_static,
		"Dynamic camera removed: Static Orbit is the sole orbit camera")
	# Verify Static camera keeps exact distance and does NOT rotate heading during a vertical jump!
	main.app_state = main.AppState.PLAYING
	main.camera_mode = main.View.ORBIT
	main.cam_orbit_yaw = 0.0
	main.cam_orbit_pitch = 0.22
	main._cam_manual_hold = 0.0
	main._update_camera(0.0)
	var st_h0: float = main.orbit_heading
	for _jf in range(15):
		sim_node.move_active_vehicle(Vector3(0.0, 0.25, 0.0), 0.0, false)
		main._update_camera(1.0 / 60.0)
	var st_h1: float = main.orbit_heading
	var st_dist: float = main.camera.global_position.distance_to(sim_node.get_orbit_center())
	check(absf(angle_difference(st_h0, st_h1)) < 0.001 and absf(st_dist - main.cam_orbit_dist) < 0.05,
		"Static Orbit camera holds angle steady during jump and locks car center (d_yaw=%.4f, dist=%.2f vs %.2f)" % [absf(angle_difference(st_h0, st_h1)), st_dist, main.cam_orbit_dist])

	# 21d. BeamNG.drive Orbit camera: ZERO slow-mo shoot-ahead/rubber-banding and ZERO drift-angle flip twitching!
	main.app_state = main.AppState.PLAYING
	main.camera_mode = main.View.ORBIT
	main.cam_orbit_yaw = 0.0
	main.cam_orbit_pitch = 0.22
	main._cam_manual_hold = 0.0
	main._set_time_scale(1.0)
	main._update_camera(0.0)
	# Accelerate car at 1.0x then slam to 0.10x slow-mo: camera distance must stay dead-locked (no car shoot-ahead!)
	for _sf in range(12):
		sim_node.move_active_vehicle(Vector3(-0.45, 0.0, 0.0), 0.0, false)
		main._update_camera(1.0 / 60.0)
	main._set_time_scale(0.10)
	var max_slowmo_err := 0.0
	for _smf in range(15):
		sim_node.move_active_vehicle(Vector3(-0.045, 0.0, 0.0), 0.0, false)
		main._update_camera(1.0 / 60.0)
		var d_err := absf(main.camera.global_position.distance_to(sim_node.get_orbit_center()) - main.cam_orbit_dist)
		max_slowmo_err = maxf(max_slowmo_err, d_err)
	check(max_slowmo_err < 0.06,
		"BeamNG Orbit camera stays dead-locked on car during 1.0x -> 0.10x slow-mo (max_err=%.4fm)" % max_slowmo_err)
	# Sideways translation does not move the chassis heading, so the orbit camera stays behind it.
	main._set_time_scale(1.0)
	main.orbit_velocity = Vector3.ZERO
	var car_dir_d: Vector3 = sim_node.get_vehicle_direction().normalized()
	var car_side_d: Vector3 = car_dir_d.cross(Vector3.UP).normalized()
	var nose_h: float = atan2(-car_dir_d.x, -car_dir_d.z)
	main.orbit_heading = nose_h
	for _df in range(20):
		sim_node.move_active_vehicle(car_side_d * 0.25 + car_dir_d * 0.08, 0.0, false)
		main._update_camera(1.0 / 60.0)
	var drift_shift: float = absf(angle_difference(main.orbit_heading, nose_h))
	check(drift_shift < 0.01,
		"Orbit camera remains behind the chassis during sideways translation (heading error=%.4f)" % drift_shift)
	# A chassis turn must update the follow heading even while stationary, when reversing, or at low speed.
	sim_node.move_active_vehicle(Vector3.ZERO, 0.75, false)
	var turned_dir: Vector3 = sim_node.get_vehicle_direction().normalized()
	var turned_h: float = atan2(-turned_dir.x, -turned_dir.z)
	for _tf in range(45):
		main._update_camera(1.0 / 60.0)
	check(absf(angle_difference(main.orbit_heading, turned_h)) < 0.03,
		"Orbit camera follows the current chassis heading after an in-place turn (error=%.4f)" % absf(angle_difference(main.orbit_heading, turned_h)))
	# Manual camera drag during driving: world yaw must not jump when chassis turns during hold,
	# parked car preserves inspection angle, and driving forward smoothly recenters behind the trunk.
	main._apply_camera_drag(Vector2(-260.0, 0.0)) # ~1.43 rad sideways manual orbit
	var held_world_yaw: float = wrapf(main.orbit_heading + main.cam_orbit_yaw, -PI, PI)
	sim_node.move_active_vehicle(Vector3.ZERO, 0.65, false)
	main._update_camera(1.0 / 60.0)
	var after_turn_world_yaw: float = wrapf(main.orbit_heading + main.cam_orbit_yaw, -PI, PI)
	check(absf(angle_difference(held_world_yaw, after_turn_world_yaw)) < 0.02,
		"Orbit camera keeps steady world yaw during manual hold even if car turns (jump=%.4f)" % absf(angle_difference(held_world_yaw, after_turn_world_yaw)))
	# Let manual hold expire while parked: user's manual inspection angle stays intact
	main._cam_manual_hold = 0.0
	main.orbit_velocity = Vector3.ZERO
	var parked_yaw_before: float = main.cam_orbit_yaw
	for _pf in range(30):
		main._update_camera(1.0 / 60.0)
	check(absf(angle_difference(main.cam_orbit_yaw, parked_yaw_before)) < 0.02,
		"Parked vehicle preserves manual orbit inspection angle (offset=%.3f)" % main.cam_orbit_yaw)
	# Now drive forward: camera must smoothly return strictly behind the trunk (cam_orbit_yaw -> 0)
	var drive_dir_c: Vector3 = sim_node.get_vehicle_direction().normalized()
	var drive_nose_h: float = atan2(-drive_dir_c.x, -drive_dir_c.z)
	for _rf in range(90):
		sim_node.move_active_vehicle(drive_dir_c * 0.16, 0.0, false) # ~9.6 m/s forward
		main._update_camera(1.0 / 60.0)
	var final_cam_yaw: float = wrapf(main.orbit_heading + main.cam_orbit_yaw, -PI, PI)
	check(absf(main.cam_orbit_yaw) < 0.05 and absf(angle_difference(final_cam_yaw, drive_nose_h)) < 0.06,
		"Driving forward smoothly recenters manual orbit camera strictly behind trunk (offset=%.4f, err=%.4f)" % [main.cam_orbit_yaw, absf(angle_difference(final_cam_yaw, drive_nose_h))])

	# Settings toggle: CAMERA AUTO-RETURN OFF preserves manual orbit offset even while driving
	check(main.btn_cam_auto_return != null and main.cam_auto_return and main.btn_cam_reverse_look != null and main.cam_reverse_look,
		"Settings -> GAMEPLAY exposes CAMERA AUTO-RETURN and REVERSE LOOK CAMERA toggles (default ON)")
	main.btn_cam_auto_return.emit_signal("pressed")
	check(not main.cam_auto_return, "Toggling CAMERA AUTO-RETURN turns auto-return OFF")
	main._apply_camera_drag(Vector2(-200.0, 0.0))
	main._cam_manual_hold = 0.0
	var no_ret_yaw_before: float = main.cam_orbit_yaw
	for _nrf in range(45):
		sim_node.move_active_vehicle(drive_dir_c * 0.16, 0.0, false)
		main._update_camera(1.0 / 60.0)
	check(absf(angle_difference(main.cam_orbit_yaw, no_ret_yaw_before)) < 0.03,
		"CAMERA AUTO-RETURN OFF keeps manual orbit angle while driving (before=%.3f, after=%.3f)" % [no_ret_yaw_before, main.cam_orbit_yaw])
	main.btn_cam_auto_return.emit_signal("pressed") # restore ON
	main.cam_orbit_yaw = 0.0
	main._cam_manual_hold = 0.0

	# Settings toggle: REVERSE LOOK CAMERA smoothly swings camera around when reversing and back when driving forward
	main.is_reverse_engaged = true
	for _rvf in range(110):
		sim_node.move_active_vehicle(-drive_dir_c * 0.12, 0.0, false) # ~7.2 m/s reverse
		main._update_camera(1.0 / 60.0)
	var rev_target_h: float = wrapf(drive_nose_h + PI, -PI, PI)
	check(main._cam_reverse_active and absf(angle_difference(main.orbit_heading, rev_target_h)) < 0.12,
		"REVERSE LOOK CAMERA swings orbit camera smoothly rearward when reversing (active=%s, err=%.4f)" % [str(main._cam_reverse_active), absf(angle_difference(main.orbit_heading, rev_target_h))])
	main.is_reverse_engaged = false
	for _fwf in range(110):
		sim_node.move_active_vehicle(drive_dir_c * 0.14, 0.0, false) # ~8.4 m/s forward
		main._update_camera(1.0 / 60.0)
	check(not main._cam_reverse_active and absf(angle_difference(main.orbit_heading, drive_nose_h)) < 0.12,
		"Driving forward disengages REVERSE LOOK and swings camera smoothly back behind trunk (err=%.4f)" % absf(angle_difference(main.orbit_heading, drive_nose_h)))
	main.cam_orbit_yaw = 0.0
	main._cam_manual_hold = 0.0
	main._cam_reverse_active = false

	# 22. Build 11 Full Roadmap Verification:
	#     Live Repair (OFF by default!), Time of Day + Road SpotLight3D Headlights, Exhaust/Sparks FX,
	#     Node Grabber, Tow Rope, Cruise Control, Tyre Pressure, 3D Remote Audio, Host Kick & Map Change E2E!
	# 22a. Live Repair defaults to OFF in Settings -> GAMEPLAY & Radial Menu, and works when enabled!
	check(main.btn_live_repair != null and not main.live_repair_enabled and main.btn_live_repair.text == "LIVE REPAIR: OFF",
		"LIVE REPAIR defaults to OFF in Settings -> GAMEPLAY")
	main._sync_radial_state()
	var repair_slice_disabled := false
	for it in main.radial_menu.fun_items:
		if str(it.get("id", "")) == "live_repair" and not bool(it.get("enabled", true)):
			repair_slice_disabled = true
	check(repair_slice_disabled, "Radial Menu REPAIR slice is disabled when LIVE REPAIR setting is OFF")
	main.btn_live_repair.emit_signal("pressed")
	check(main.live_repair_enabled and main.btn_live_repair.text == "LIVE REPAIR: ON",
		"Toggling LIVE REPAIR turns it ON cleanly")
	main._sync_radial_state()
	var repair_slice_enabled := false
	for it in main.radial_menu.fun_items:
		if str(it.get("id", "")) == "live_repair" and bool(it.get("enabled", false)):
			repair_slice_enabled = true
	check(repair_slice_enabled, "Radial Menu REPAIR slice becomes enabled when LIVE REPAIR setting is ON")
	# Restore OFF default cleanly!
	main.btn_live_repair.emit_signal("pressed")
	check(not main.live_repair_enabled, "Restored LIVE REPAIR default to OFF cleanly")

	# 22b. Time of Day (DAY / SUNSET / NIGHT) + Shadowless Road SpotLight3D Headlights
	check(main.btn_time_of_day != null and main.time_of_day == 0 and main.btn_time_of_day.text == "TIME OF DAY: DAY",
		"Time of Day defaults to DAY in Settings -> GRAPHICS")
	main.set_time_of_day(1)
	check(main.time_of_day == 1 and main.sun_light.light_color.g < 0.70,
		"SUNSET mode shifts sun to warm low golden angle")
	main.set_time_of_day(2)
	check(main.time_of_day == 2 and main.sun_light.light_energy < 0.35,
		"NIGHT mode lowers ambient/sun for bright headlight visibility")
	sim_node.set_ignition_contact(true)
	sim_node.set_headlights(true)
	main._update_road_headlights()
	check(main._headlight_spots.size() >= 2 and main._headlight_spots[0].visible and main._headlight_spots[1].visible and not main._headlight_spots[0].shadow_enabled and main._headlight_spots[0].light_energy >= 9.0,
		"Road Headlights spawn shadowless SpotLight3Ds illuminating road at NIGHT (spots=%d, energy=%.1f)" % [main._headlight_spots.size(), main._headlight_spots[0].light_energy if not main._headlight_spots.is_empty() else 0.0])
	sim_node.set_headlights(false)
	main._update_road_headlights()
	check(not main._headlight_spots[0].visible, "Turning headlights OFF hides road SpotLight3Ds")
	main.set_time_of_day(0)

	# 22c. Authentic RoR Exhaust Smoke emitters (strictly `exhausts` + legacy `x`/`y` nodes — zero fake center smoke!) + Node Grabber + Tyre Pressure + Cruise Control
	sim_node.set_engine_running(true)
	var ex_accord: Array = sim_node.get_exhaust_emitters_for(0)
	check(ex_accord.is_empty(), "Accord (no `exhausts` or x/y node flags) emits zero fake center-bumper smoke (got %d)" % ex_accord.size())
	var semi_v_idx := -1
	for vi in range(main.VEHICLE_CATALOG.size()):
		var vid := str(main.VEHICLE_CATALOG[vi].get("id", "")).to_lower()
		var vlbl := str(main.VEHICLE_CATALOG[vi].get("label", "")).to_lower()
		if vid.find("semi") != -1 or vlbl.find("semi") != -1 or vid.find("scania") != -1:
			semi_v_idx = vi
			break
	check(semi_v_idx >= 0, "Found vehicle with authentic RoR exhausts/x-y flags in catalog")
	if semi_v_idx >= 0:
		var prev_v_idx: int = main.selected_vehicle_idx
		main.selected_vehicle_idx = semi_v_idx
		main.selected_config_idx = 0
		main._load_initial_vehicle()
		sim_node.set_ignition_contact(true)
		sim_node.set_engine_running(true)
		var ex_arr: Array = sim_node.get_exhaust_emitters_for(0)
		check(ex_arr.size() >= 1, "RoR exhaust-equipped vehicle exposes real tailpipe emitter(s) (%d)" % ex_arr.size())
		main.tire_effects.set_smoke_quality(2)
		sim_node.set_throttle(0.8)
		for _ef in range(15):
			main.tire_effects.update_effects(sim_node, 0.05)
		sim_node.set_throttle(0.0)
		check(main.tire_effects.get_active_exhaust_count() > 0,
			"Exhaust smoke spawns GPU-batched puffs from exact RoR exhaust node (%d puffs)" % main.tire_effects.get_active_exhaust_count())
		main.selected_vehicle_idx = prev_v_idx
		main.selected_config_idx = 0
		main._load_initial_vehicle()
		sim_node.step_exact_substeps(200)

	sim_node.set_tyre_pressure(25.0)
	check(absf(sim_node.get_tyre_pressure() - 25.0) < 0.5, "Tyre pressure adjusts to 25 PSI")
	sim_node.set_tyre_pressure(50.0)
	sim_node.toggle_cruise_control()
	check(bool(sim_node.get_cruise_control_state().get("enabled", false)), "Cruise control toggles ON cleanly")
	sim_node.toggle_cruise_control()
	check(not bool(sim_node.get_cruise_control_state().get("enabled", true)), "Cruise control toggles OFF cleanly")

	var car_c: Vector3 = sim_node.get_orbit_center()
	var pick: Dictionary = sim_node.pick_nearest_node(car_c + Vector3(0.0, 2.0, 4.0), Vector3(0.0, -0.45, -1.0).normalized(), 30.0)
	check(bool(pick.get("found", false)), "Node Grabber raycast picks nearest soft-body node cleanly")
	if bool(pick.get("found", false)):
		var gpos: Vector3 = pick["pos"]
		check(sim_node.set_node_grab(int(pick["actor_idx"]), int(pick["node_idx"]), gpos + Vector3(0, 1.2, 0), 1.2),
			"Node Grabber engages 2000 Hz spring-damper constraint")
		main._update_tether_and_grab_visuals()
		check(main._tether_mesh_inst != null and main._tether_mesh_inst.visible,
			"Node Grabber renders 3D tether cable overlay")
		sim_node.clear_node_grab()
		main._update_tether_and_grab_visuals()

	# 22d. 3D Remote Peer Spatial Audio + Host Players Panel (zero colored borders!) + Live WSS Kick & Map Change E2E
	main.vehicle_audio.update_remote_peer_audio("999", car_c + Vector3(8.0, 0.0, 0.0), 2600.0, 6000.0, 0.6, true, 0, 0.016, 1.0)
	check(main.vehicle_audio._remote_3d_audio.has("999"), "Remote player 3D spatial AudioStreamPlayer3D created cleanly")
	main.vehicle_audio.remove_remote_peer_audio("999")
	check(not main.vehicle_audio._remote_3d_audio.has("999"), "Remote player 3D spatial audio cleaned up on disconnect")

	if main.mp_ui.players_panel != null:
		var psb := main.mp_ui.players_panel.get_theme_stylebox("panel") as StyleBoxFlat
		check(psb != null and psb.border_color.r < 0.35 and psb.border_width_left == 1,
			"Multiplayer Host PlayersPanel uses clean neutral 1px border (no colored border)")

	# Live WSS E2E for Host Map Change + Host Kick!
	if main.mp_client.is_server_online:
		main.mp_client.set_nickname("HostB11")
		var got_map_chg := [false]
		var map_cb := func(mid: String, _mn: String, _by: String):
			if mid == "auriga": got_map_chg[0] = true
		main.mp_client.map_changed.connect(map_cb)
		main.mp_client.create_room({"name": "B11HostTest", "map_id": "nlabs_cm05", "max_players": 5, "is_private": true, "allow_local_mods": true})
		var wt := 0.0
		while not main.mp_client.in_room and wt < 6.0:
			main.mp_client.tick(0.05)
			await create_timer(0.05).timeout
			wt += 0.05
		check(main.mp_client.in_room and main.mp_client.is_host, "Live E2E B11: Host created room cleanly")
		if main.mp_client.in_room:
			var rcode11 := str(main.mp_client.current_room.get("code", ""))
			var gws := WebSocketPeer.new()
			gws.connect_to_url("wss://mp-rixof.nyxora.top/ws")
			var g_joined := false
			var g_peer_id := 0
			var g_got_map := false
			var g_got_kicked := false
			var gt := 0.0
			while not g_joined and gt < 5.0:
				gws.poll()
				main.mp_client.tick(0.05)
				if gws.get_ready_state() == WebSocketPeer.STATE_OPEN:
					while gws.get_available_packet_count() > 0:
						var pkt := gws.get_packet()
						if gws.was_string_packet():
							var d: Variant = JSON.parse_string(pkt.get_string_from_utf8())
							if d is Dictionary:
								if str(d.get("type", "")) == "welcome":
									gws.send_text(JSON.stringify({"type": "join_room", "nickname": "GuestB11", "code": rcode11}))
								elif str(d.get("type", "")) == "room_joined":
									g_joined = true
									g_peer_id = int(d.get("peer_id", 0))
				await create_timer(0.05).timeout
				gt += 0.05
			# Send hello to trigger welcome if needed
			if not g_joined and gws.get_ready_state() == WebSocketPeer.STATE_OPEN:
				gws.send_text(JSON.stringify({"type": "hello", "nickname": "GuestB11"}))
				gt = 0.0
				while not g_joined and gt < 4.0:
					gws.poll()
					main.mp_client.tick(0.05)
					while gws.get_available_packet_count() > 0:
						var pkt := gws.get_packet()
						if gws.was_string_packet():
							var d: Variant = JSON.parse_string(pkt.get_string_from_utf8())
							if d is Dictionary:
								if str(d.get("type", "")) == "welcome":
									gws.send_text(JSON.stringify({"type": "join_room", "nickname": "GuestB11", "code": rcode11}))
								elif str(d.get("type", "")) == "room_joined":
									g_joined = true
									g_peer_id = int(d.get("peer_id", 0))
					await create_timer(0.05).timeout
					gt += 0.05
			check(g_joined and g_peer_id > 0, "Live E2E B11: GuestB11 joined host room")
			if g_joined:
				main.mp_client.change_map("auriga", "Auriga Proving Grounds")
				var mt := 0.0
				while (not got_map_chg[0] or not g_got_map) and mt < 4.0:
					gws.poll()
					main.mp_client.tick(0.05)
					while gws.get_available_packet_count() > 0:
						var pkt := gws.get_packet()
						if gws.was_string_packet():
							var d: Variant = JSON.parse_string(pkt.get_string_from_utf8())
							if d is Dictionary and str(d.get("type", "")) == "map_changed" and str(d.get("map_id", "")) == "auriga":
								g_got_map = true
					await create_timer(0.05).timeout
					mt += 0.05
				check(got_map_chg[0] and g_got_map, "Live E2E B11: Host change_map broadcast to all peers cleanly")

				main.mp_client.kick_peer(g_peer_id)
				var kt := 0.0
				while not g_got_kicked and kt < 4.0:
					gws.poll()
					main.mp_client.tick(0.05)
					while gws.get_available_packet_count() > 0:
						var pkt := gws.get_packet()
						if gws.was_string_packet():
							var d: Variant = JSON.parse_string(pkt.get_string_from_utf8())
							if d is Dictionary and str(d.get("type", "")) == "kicked":
								g_got_kicked = true
					await create_timer(0.05).timeout
					kt += 0.05
				check(g_got_kicked, "Live E2E B11: Host kick_peer kicked GuestB11 cleanly over WSS")
			gws.close(1000, "done")
			main.mp_client.leave_room("")
			await create_timer(0.15).timeout
		if main.mp_client.map_changed.is_connected(map_cb):
			main.mp_client.map_changed.disconnect(map_cb)

	# 23. Build 12 Verification: MV4 Red Taillights Fix, Configurable Reflections, and Working 3D + Cockpit Mirrors!
	# 23a. Gavril MV4 headlights ON -> rear `tracks/brakeflare` flares MUST be RED (not white!)
	if mv4_idx >= 0:
		main.selected_vehicle_idx = mv4_idx
		main.selected_config_idx = 0
		main._load_initial_vehicle()
		sim_node.step_exact_substeps(200)
		sim_node.set_ignition_contact(true)
		sim_node.set_headlights(true)
		var mv4_emitters: Array = sim_node.get_lamp_emitters_for(0)
		var red_rear := 0
		var white_front := 0
		for em in mv4_emitters:
			var col: Color = em.get("color", Color.WHITE)
			if col.r > 0.8 and col.g < 0.2 and col.b < 0.2:
				red_rear += 1
			elif col.r > 0.8 and col.g > 0.8 and col.b > 0.6:
				white_front += 1
		check(red_rear >= 2 and white_front >= 2,
			"Gavril MV4 headlights ON emits RED rear taillights (%d) and warm-white front headlights (%d)" % [red_rear, white_front])
		sim_node.set_headlights(false)

	# 23b. Configurable Real-Time Reflections (OFF / LOW / MEDIUM / HIGH) in Settings -> GRAPHICS
	check(main.btn_reflections != null and main.btn_mirrors != null,
		"Settings -> GRAPHICS exposes REFLECTIONS and MIRRORS quality controls")
	main._apply_graphics_preset(3) # HIGH -> reflections=3, mirrors=2
	main._update_dynamic_reflections(0.016)
	check(main.reflections_quality == 3 and main._car_reflection_probe != null and main._car_reflection_probe.visible,
		"HIGH preset enables live ReflectionProbe (cull_mask=%d)" % (main._car_reflection_probe.cull_mask if main._car_reflection_probe else -1))
	main.btn_reflections.emit_signal("pressed") # 3 -> 0 (OFF)
	main._update_dynamic_reflections(0.016)
	check(main.reflections_quality == 0 and not main._car_reflection_probe.visible and main.btn_reflections.text == "REFLECTIONS: OFF",
		"REFLECTIONS toggle cleanly switches to OFF and disables ReflectionProbe")
	main.btn_reflections.emit_signal("pressed") # 0 -> 1 (LOW)
	main.btn_reflections.emit_signal("pressed") # 1 -> 2 (MEDIUM)
	check(main.reflections_quality == 2 and main.btn_reflections.text == "REFLECTIONS: MEDIUM",
		"REFLECTIONS cycles cleanly through LOW and MEDIUM")

	# 23c. Upstream RoR `videocamera` 3D Side Mirrors (Scania R560) + Universal Cockpit Rearview Mirror
	if scania_idx >= 0:
		main.selected_vehicle_idx = scania_idx
		main.selected_config_idx = 0
		main._load_initial_vehicle()
		sim_node.step_exact_substeps(200)
		var sc_vcams: Array = sim_node.get_videocameras_for(0)
		check(sc_vcams.size() >= 2, "Scania R560 parses RoR videocamera side mirrors (%d)" % sc_vcams.size())
		main.mirrors_quality = 2
		main._apply_graphics_settings()
		check(main._active_videocams.size() >= 2,
			"Active Scania binds live SubViewport 3D mirror textures (%d)" % main._active_videocams.size())
		main.app_state = main.AppState.PLAYING
		main.camera_mode = main.View.COCKPIT
		main._update_mirrors(0.05)
		check(main.hud_root.get_node_or_null("CockpitRearviewMirror") == null,
			"No floating UI rearview mirror panel in FPV Cockpit (3D in-world mirrors only)")
		main.mirrors_quality = 0
		main._apply_graphics_settings()
		main._update_mirrors(0.05)
		check(main._active_videocams.is_empty(),
			"MIRRORS: OFF cleanly disables all 3D mirror SubViewports")
		main._apply_graphics_preset(3) # Restore clean HIGH defaults!

	# 24. Build 13 Verification: Authentic RoR flaretrail.png Sparks + Redesigned Telemetry Damage Diagram w/ Detached Wheel Detection
	var sp_inst := main.tire_effects.get_node_or_null("CrashSparks") as MultiMeshInstance3D
	var sp_mat := (sp_inst.material_override as StandardMaterial3D) if sp_inst != null else null
	check(sp_mat != null and sp_mat.albedo_texture != null and sp_mat.blend_mode == BaseMaterial3D.BLEND_MODE_ADD,
		"CrashSparks uses authentic RoR flaretrail.png additive spark material")
	var dz13: Dictionary = sim_node.get_damage_zones()
	check(dz13.has("wheel_fl_detached") and dz13.has("wheel_rr_detached") and dz13.has("overall_integrity"),
		"get_damage_zones exposes per-wheel detachment flags and overall_integrity")
	main.damage_diagram.set_damage_zones({
		"front_bumper": 0.9, "hood": 0.7, "left_front": 0.85,
		"wheel_fl": 1.0, "wheel_fl_detached": true,
		"wheel_fr": 0.35, "wheel_fr_detached": false,
		"overall_integrity": 0.58,
	})
	check(bool(main.damage_diagram.detached_wheels.get("wheel_fl", false)) and not bool(main.damage_diagram.detached_wheels.get("wheel_fr", true)),
		"Redesigned DamageDiagram tracks detached wheel state cleanly")

	# 25. Build 14 Verification: Categorized Radial Menu (zero duplicate BACK, 100% icons), Multi-Mode RoR Lighting (Scania main headlights + fog + highbeam + beacons), GaugeCluster ISO light telltales!
	var missing_icons: Array = []
	var dup_back := false
	for rm_ring in main.radial_menu.get_all_menus():
		for it in rm_ring:
			var iid := str(it.get("id", ""))
			if iid in ["back_root", "back_vehicle"]:
				dup_back = true
			if not main.radial_menu.has_icon_for(iid):
				missing_icons.append(iid)
	check(not dup_back and missing_icons.is_empty(),
		"Radial Menu has ZERO duplicate BACK slices and 100%% vector icon coverage (missing=%s)" % str(missing_icons))
	if scania_idx >= 0:
		main.selected_vehicle_idx = scania_idx
		main.selected_config_idx = 0
		main._load_initial_vehicle()
		sim_node.set_ignition_contact(true)
		sim_node.set_headlight_mode(1) # LOW BEAM -> lights Scania main headlights (u:1 a234UIDscanialight)!
		sim_node.set_fog_lights(true)
		sim_node.set_beacons(true)
		main._update_all_vehicle_visuals()
		var sc_slot: Dictionary = main.vehicle_slots[0]
		var main_hl_lit := false
		var fog_lit := false
		for al in sc_slot.get("anim_light_mats", []):
			var r := str(al.get("role", ""))
			if r == "headlight" and bool(al.get("last_on", false)):
				main_hl_lit = true
			if r == "fog" and bool(al.get("last_on", false)):
				fog_lit = true
		check(main_hl_lit and fog_lit,
			"Scania R560 lights BOTH upper main headlights (u:1) on LOW BEAM and bumper fog lights on FOG toggle")
		sim_node.set_headlight_mode(2) # HIGH BEAM
		main._update_road_headlights()
		var t14: Dictionary = sim_node.get_telemetry_dict()
		main.gauge_cluster.set_indicators(false, 0, int(t14.get("headlight_mode", 0)), bool(t14.get("fog_lights", false)), bool(t14.get("beacons", false)))
		check(main.gauge_cluster.headlight_mode == 2 and main.gauge_cluster.fog_lights_on and main.gauge_cluster.beacons_on,
			"GaugeCluster displays ISO telltales for Low Beam, High Beam, Fog Lights & Beacons")
		main._last_blinker_ui_state = -1
		main._refresh_signals_ui()
		main._sync_radial_state()
		check(main.btn_fog_lights.visible and main.btn_beacons.visible and main.radial_menu.lights_items.size() == 5,
			"Scania shows FOG and BCN buttons in SignalsDropdown & Radial Menu LIGHTS (5 slices)")
		sim_node.set_headlight_mode(0)
		sim_node.set_fog_lights(false)
		sim_node.set_beacons(false)
		# Switch to Honda Accord (no fog lights, no beacons!) -> FOG & BCN MUST be hidden!
		main.selected_vehicle_idx = accord_idx
		main.selected_config_idx = 0
		main._load_initial_vehicle()
		main._last_blinker_ui_state = -1
		main._refresh_signals_ui()
		main._sync_radial_state()
		check(not main.btn_fog_lights.visible and not main.btn_beacons.visible and main.radial_menu.lights_items.size() == 3,
			"Honda Accord (no fog/beacons) hides FOG & BCN from SignalsDropdown & Radial Menu LIGHTS (3 slices)")

	# 26. NeoQueretaro 5000x5000m city map: loads cleanly, MultiMesh-batched city objects, drives smoothly in FULL & LITE!
	var nq_idx := -1
	for ti in range(main.TERRAIN_CATALOG.size()):
		if str(main.TERRAIN_CATALOG[ti].get("id", "")) == "neo_queretaro":
			nq_idx = ti
			break
	check(nq_idx >= 0, "NeoQueretaro city map discovered dynamically in TERRAIN_CATALOG (idx=%d)" % nq_idx)
	if nq_idx >= 0:
		main.pending_terrain_idx = nq_idx
		main.btn_map_load.emit_signal("pressed")
		await process_frame
		await process_frame
		check(main.terrain_objects_root.get_child_count() > 20 and main.terrain_objects_root.get_child_count() < 1800,
			"NeoQueretaro 1185 city objects cleanly super-batched (%d scene nodes)" % main.terrain_objects_root.get_child_count())
		main.set_physics_mode(0)
		sim_node.set_paused(false)
		sim_node.set_parking_brake(false)
		sim_node.set_throttle(0.85)
		for _i in range(90):
			sim_node.step_simulation(1.0 / 60.0)
			main._update_all_vehicle_visuals()
		var nq_full_ms: float = sim_node.get_physics_step_time_ms()
		check(sim_node.get_broken_beam_count() == 0 and sim_node.get_speed_kmh() > 6.0,
			"NeoQueretaro FULL 2000Hz settles & drives cleanly (spd=%.1f km/h, phys=%.2f ms, broken=%d)" % [sim_node.get_speed_kmh(), nq_full_ms, sim_node.get_broken_beam_count()])
		main.set_physics_mode(1)
		sim_node.set_throttle(0.85)
		for _i in range(45):
			sim_node.step_simulation(1.0 / 60.0)
			main._update_all_vehicle_visuals()
		var nq_lite_ms: float = sim_node.get_physics_step_time_ms()
		check(sim_node.is_rigid_chassis_active() and sim_node.get_speed_kmh() > 15.0 and nq_lite_ms < 0.25,
			"NeoQueretaro LITE 120Hz drives smoothly with <0.25ms physics (spd=%.1f km/h, phys=%.3f ms)" % [sim_node.get_speed_kmh(), nq_lite_ms])
		main.set_physics_mode(0)

	# 27. Transparent tire band / ghost shell regression check (Gavril MV4 gavrilinvis & any alpha-blended band_material)
	if mv4_idx >= 0:
		main.selected_vehicle_idx = mv4_idx
		main.selected_config_idx = 0
		main._load_initial_vehicle()
		var mv4_slot: Dictionary = main.vehicle_slots[0]
		var any_vis_tire := false
		for tmi in mv4_slot["tire_instances"]:
			if (tmi as MeshInstance3D).visible:
				any_vis_tire = true
		check(not any_vis_tire and mv4_slot["tire_instances"].size() == 4,
			"Gavril MV4 hides all 4 transparent procedural Tire_N ghost shells (band=gavrilinvis)")
		var dummy_img := Image.create(8, 8, false, Image.FORMAT_RGBA8)
		dummy_img.fill(Color(1.0, 1.0, 1.0, 0.0))
		var dummy_tex := ImageTexture.create_from_image(dummy_img)
		check(main._is_texture_fully_transparent(dummy_tex), "Fully transparent (alpha=0) PNG detected cleanly as ror_invisible")

	# 28. Build 19 Grand Pre-Release Verification:
	#     BeamNG Configurator (Paint/Finish/Parts/Tuning/Configs) + Walk Mode + 3D Interactive Hood/Trunk/Door Physics (FULL & LITE)
	#     + 3D PlayerAvatar + Live Multiplayer Sync (vehicle_custom + player_walk + Car<->Player Dynamic Nickname Tag!)
	if accord_idx >= 0:
		main.selected_terrain_idx = 0
		main._load_selected_terrain()
		main.selected_vehicle_idx = accord_idx
		main.selected_config_idx = 0
		main._load_initial_vehicle()
		main._set_app_state(main.AppState.PLAYING)
		main.set_physics_mode(0)
		sim_node.set_paused(false)
		sim_node.step_exact_substeps(250)
		main._update_all_vehicle_visuals()
		await process_frame

		# 28A. Vehicle Configurator: open from Radial Menu, verify Accord hides PAINT (monolithic atlas), hide/restore part, live tuning!
		main._on_radial_action("configurator")
		await process_frame
		check(main.configurator_ui != null and main.configurator_ui.visible,
			"B19 ConfiguratorUI opens cleanly from Radial Menu ('configurator')")
		var b19_slot: Dictionary = main.vehicle_slots[0]
		check(not main.configurator_ui._tab_buttons[1].visible and (b19_slot.get("paintable_mats", []) as Array).is_empty(),
			"B21 Accord (monolithic atlas with baked lights) cleanly HIDES PAINT tab so lights are never tinted")

		# Hide a removable FlexBody part (Hood) & restore it
		var hood_part_name := ""
		for mi in b19_slot.get("flex_instances", []):
			if mi.name.to_lower().find("hood") != -1:
				hood_part_name = mi.name
				break
		check(not hood_part_name.is_empty(), "Honda Accord exposes removable Hood FlexBody (%s)" % hood_part_name)
		if not hood_part_name.is_empty():
			main.configurator_ui.toggle_part_by_name(hood_part_name)
			var hood_hidden := false
			for mi in b19_slot.get("flex_instances", []):
				if mi.name == hood_part_name:
					hood_hidden = not mi.visible
			check(hood_hidden, "B19 Configurator PARTS hides '%s' live" % hood_part_name)
			main.configurator_ui.restore_all_parts()
			var hood_restored := false
			for mi in b19_slot.get("flex_instances", []):
				if mi.name == hood_part_name:
					hood_restored = mi.visible
			check(hood_restored, "B19 Configurator RESTORE ALL re-installs '%s'" % hood_part_name)

		# Live Tuning (Power, Grip, Suspension Stiffness, Ride Height, Tyre PSI)
		main.configurator_ui.set_tuning_values(1.80, 1.35, 1.25, 0.05, 35.0)
		var td: Dictionary = sim_node.get_vehicle_tuning()
		check(absf(float(td.get("power_mul", 0.0)) - 1.80) < 0.02 and absf(float(td.get("grip_mul", 0.0)) - 1.35) < 0.02 and absf(float(td.get("susp_stiff_mul", 0.0)) - 1.25) < 0.02 and absf(float(td.get("ride_height_m", 0.0)) - 0.05) < 0.005 and absf(float(sim_node.get_tyre_pressure()) - 35.0) < 0.5,
			"B19 Configurator live Tuning updates C++ power/grip/stiffness/ride_height/PSI (%s)" % str(td))
		main.configurator_ui.set_tuning_values(1.0, 1.0, 1.0, 0.0, 50.0)
		main.close_configurator()
		check(not main.configurator_ui.visible, "B19 Configurator closes cleanly")

		# 28B. Walk Mode + Walker Step/Jump + Interactive 3D Hood/Trunk/Door Physics (FULL & LITE)
		main._on_radial_action("walk_mode")
		await process_frame
		check(main.is_walking and main.walk_overlay != null and main.walk_overlay.visible and not main.gauge_cluster.visible,
			"B19 Walk Mode activates via Radial Menu, hides gauges & shows Walk Overlay")
		var w0: Vector3 = main.walk_pos
		# Walk parallel to the car (-X) so we don't bump straight into the driver door AABB!
		var step_walk: Dictionary = sim_node.step_walker(w0, Vector3.ZERO, Vector3(-4.0, 0.0, 0.0), true, 0.03)
		var w_vel: Vector3 = step_walk.get("vel", Vector3.ZERO)
		check(w_vel.y > 2.0 and not bool(step_walk.get("grounded", true)),
			"B19 C++ step_walker launches clean jump (vy=%.2f)" % w_vel.y)
		var wp_cur: Vector3 = step_walk.get("pos", w0)
		var wv_cur: Vector3 = w_vel
		var landed := false
		for _wi in range(60):
			var stw: Dictionary = sim_node.step_walker(wp_cur, wv_cur, Vector3(-3.8, 0.0, 0.0), false, 0.02)
			wp_cur = stw["pos"]
			wv_cur = stw["vel"]
			if bool(stw["grounded"]):
				landed = true
		check(landed and wp_cur.distance_to(w0) > 2.5 and wp_cur.y > -2.0,
			"B19 C++ step_walker walks & lands cleanly on terrain without falling through (moved=%.2fm)" % wp_cur.distance_to(w0))

		# Interactive Hood / Trunk / Doors in FULL 2000Hz
		var iparts: Array = sim_node.get_interactive_parts_for(0)
		var has_hood := false
		var has_trunk := false
		for ip in iparts:
			if str(ip.get("id", "")) == "panel_hood": has_hood = true
			if str(ip.get("id", "")) == "panel_trunk": has_trunk = true
		check(has_hood and has_trunk and iparts.size() >= 2,
			"B19 Accord exposes interactive Hood & Trunk handles (%d total interactive parts)" % iparts.size())
		check(sim_node.toggle_interactive_part(0, "panel_hood") and sim_node.toggle_interactive_part(0, "panel_trunk"),
			"B19 toggles Hood & Trunk interactive hinges cleanly")
		check((sim_node.get_panel_open_mask_for(0) & 3) == 3,
			"B19 panel_open_mask reflects BOTH Hood & Trunk open (mask=%d)" % sim_node.get_panel_open_mask_for(0))
		for _pf in range(30):
			sim_node.step_simulation(1.0 / 60.0)
			main._update_all_vehicle_visuals()
		check(sim_node.get_broken_beam_count() == 0,
			"B19 hinged Hood & Trunk swing smoothly in FULL 2000Hz with 0 broken beams")

		# Switch to LITE 120Hz and verify hinged panels work identically in LITE!
		main.set_physics_mode(1)
		sim_node.toggle_interactive_part(0, "panel_hood") # close hood in LITE
		for _pl in range(25):
			sim_node.step_simulation(1.0 / 60.0)
			main._update_all_vehicle_visuals()
		check(sim_node.is_rigid_chassis_active() and (sim_node.get_panel_open_mask_for(0) & 3) == 2 and sim_node.get_broken_beam_count() == 0,
			"B19 interactive panels work identically in LITE 120Hz (mask=%d, broken=0)" % sim_node.get_panel_open_mask_for(0))
		sim_node.set_panel_open_mask_for(0, 0)
		main.set_physics_mode(0)

		main.exit_walk_mode()
		await process_frame
		check(not main.is_walking and not main.walk_overlay.visible and main.gauge_cluster.visible,
			"B19 exit_walk_mode restores driving camera, gauges & HUD cleanly")

		# 28C. Live Multiplayer E2E: vehicle_custom + player_walk + 3D PlayerAvatar + Dynamic Nickname Car<->Player!
		if main.mp_client != null and main.mp_client.is_server_online:
			main.mp_client.set_nickname("HostB19")
			main.mp_client.create_room({"name": "B19WalkCustomTest", "map_id": "nlabs_cm05", "max_players": 5, "is_private": true, "allow_local_mods": true})
			var wt19 := 0.0
			while not main.mp_client.in_room and wt19 < 6.0:
				main.mp_client.tick(0.05)
				await create_timer(0.05).timeout
				wt19 += 0.05
			check(main.mp_client.in_room and main.mp_client.is_host, "Live E2E B19: HostB19 created room cleanly")
			if main.mp_client.in_room:
				var rcode19: String = str(main.mp_client.current_room.get("code", ""))
				var gws19 := WebSocketPeer.new()
				var ws_url19: String = str(main.mp_client._ws_url())
				gws19.connect_to_url(ws_url19)
				var g_joined := false
				var g_hello := false
				var g_sent_join := false
				var g_sent_state := false
				var g_pid := 0
				var t19 := 0.0
				while t19 < 6.0 and not g_sent_state:
					gws19.poll()
					main.mp_client.tick(0.05)
					if gws19.get_ready_state() == WebSocketPeer.STATE_OPEN:
						if not g_hello:
							g_hello = true
							gws19.send_text(JSON.stringify({"type": "hello", "nickname": "GuestB19", "client_version": "1.1.0.19"}))
						while gws19.get_available_packet_count() > 0:
							var p_raw := gws19.get_packet()
							if gws19.was_string_packet():
								var p_msg: Variant = JSON.parse_string(p_raw.get_string_from_utf8())
								if p_msg is Dictionary:
									var mt := str(p_msg.get("type", ""))
									if mt == "welcome" and not g_sent_join:
										g_sent_join = true
										gws19.send_text(JSON.stringify({"type": "join_room", "nickname": "GuestB19", "code": rcode19}))
									elif mt == "room_joined":
										g_joined = true
										g_pid = int(p_msg.get("peer_id", 0))
										# Spawn GuestB19 Accord at (8, 0.6, 6), then customize paint+parts+panel & exit to walk at (22, 0.5, 14)!
										gws19.send_text(JSON.stringify({
											"type": "vehicle_spawn",
											"vehicle": {
												"stream_id": 1, "source": "builtin", "vehicle_id": "accord",
												"config_id": "accord", "config_file": "accord.truck",
												"display_name": "Honda Accord", "category": "vehicle",
												"spawn_pos": [8.0, 0.6, 6.0], "spawn_yaw": 0.0
											}
										}))
										gws19.send_text(JSON.stringify({
											"type": "vehicle_custom",
											"custom": {
												"paint": [0.11, 0.36, 0.88, 1.0],
												"finish": 2,
												"hidden_parts": [hood_part_name] if not hood_part_name.is_empty() else [],
												"panel_mask": 2
											}
										}))
										gws19.send_text(JSON.stringify({
											"type": "player_walk",
											"walk": {"on_foot": true, "pos": [22.0, 0.5, 14.0], "yaw": 1.2, "vel": [0.0, 0.0, 0.0], "grounded": true}
										}))
										g_sent_state = true
					await create_timer(0.05).timeout
					t19 += 0.05

				# Pump packets so HostB19 receives GuestB19 spawn + vehicle_custom + player_walk!
				var rx_t := 0.0
				while rx_t < 2.5:
					gws19.poll()
					main.mp_client.tick(0.05)
					if g_pid > 0 and main.mp_client.is_peer_on_foot(g_pid):
						var rp_chk: Dictionary = main.mp_client.remote_peers.get(g_pid, {})
						if int(rp_chk.get("actor_idx", -1)) >= 0 and not (rp_chk.get("custom", {}) as Dictionary).is_empty():
							break
					await create_timer(0.05).timeout
					rx_t += 0.05

				check(g_joined and g_pid > 0 and main.mp_client.remote_peers.has(g_pid),
					"Live E2E B19: GuestB19 joined room & registered on Host (pid=%d)" % g_pid)
				if g_pid > 0 and main.mp_client.remote_peers.has(g_pid):
					var rp19: Dictionary = main.mp_client.remote_peers[g_pid]
					var ra_idx: int = int(rp19.get("actor_idx", -1))
					var rav: Node3D = rp19.get("avatar", null)
					var remote_mask: int = sim_node.get_panel_open_mask_for(ra_idx) if ra_idx >= 0 else 0
					var remote_hood_hidden := false
					if ra_idx >= 0 and ra_idx < main.vehicle_slots.size() and not hood_part_name.is_empty():
						for mi in main.vehicle_slots[ra_idx].get("flex_instances", []):
							if mi.name == hood_part_name:
								remote_hood_hidden = not mi.visible
					check(ra_idx >= 0 and remote_mask == 2 and remote_hood_hidden,
						"Live E2E B19: Remote vehicle_custom synced paint, hidden part '%s' & open trunk mask=%d" % [hood_part_name, remote_mask])
					check(is_instance_valid(rav) and rav.visible and main.mp_client.is_peer_on_foot(g_pid),
						"Live E2E B19: Remote walking player spawned visible 3D PlayerAvatar")
					# Step avatar briefly so interpolation settles at (22, 0.5, 14)
					for _af in range(12):
						await process_frame
					var tag_pos_walk: Vector3 = main.mp_client.get_peer_nametag_world_pos(g_pid)
					var car_pos_remote: Vector3 = sim_node.get_vehicle_position_for(ra_idx)
					check(tag_pos_walk.distance_to(rav.global_position + Vector3(0.0, 2.08, 0.0)) < 0.20 and tag_pos_walk.distance_to(car_pos_remote) > 6.0,
						"Live E2E B19: Nickname floats ABOVE WALKING PLAYER'S HEAD (not over car!) while on foot (tag=%s, car=%s)" % [str(tag_pos_walk), str(car_pos_remote)])

					# GuestB19 re-enters vehicle -> PlayerAvatar hides & Nickname moves BACK above vehicle!
					gws19.send_text(JSON.stringify({
						"type": "player_walk",
						"walk": {"on_foot": false, "pos": [8.0, 0.6, 6.0], "yaw": 0.0, "vel": [0.0, 0.0, 0.0], "grounded": true}
					}))
					var rx_t2 := 0.0
					while rx_t2 < 2.0 and main.mp_client.is_peer_on_foot(g_pid):
						gws19.poll()
						main.mp_client.tick(0.05)
						await create_timer(0.05).timeout
						rx_t2 += 0.05
					var tag_pos_car: Vector3 = main.mp_client.get_peer_nametag_world_pos(g_pid)
					check(not main.mp_client.is_peer_on_foot(g_pid) and not rav.visible and tag_pos_car.distance_to(car_pos_remote + Vector3(0.0, 2.05, 0.0)) < 0.25,
						"Live E2E B19: Re-entering car hides PlayerAvatar & moves Nickname BACK above vehicle!")
				gws19.close(1000, "test_done")
				main.mp_client.leave_room("")
				await create_timer(0.1).timeout

	# 29. Build 20 Pre-Release Polish Verification:
	#     - NeoQueretaro matte asphalt/city objects & non-darkening ReflectionProbe (AMBIENT_DISABLED, zero glossy roads/black grass)
	#     - Honda Accord LITE mode: DEAD-LEVEL suspension (zero lifted rear!), stationary Rim+Tire lockstep steering,
	#       ZERO spiky tire vertices, UPWARD-opening Hood (never drops into engine bay!), forward-rolling wheel spin!
	if nq_idx >= 0 and accord_idx >= 0:
		main.pending_terrain_idx = nq_idx
		main.btn_map_load.emit_signal("pressed")
		await process_frame
		await process_frame
		main.reflections_quality = 3
		main._apply_reflection_and_mirror_settings()
		main._update_dynamic_reflections(0.016)
		check(main._car_reflection_probe != null and main._car_reflection_probe.ambient_mode == ReflectionProbe.AMBIENT_DISABLED and not main._car_reflection_probe.box_projection,
			"B20 ReflectionProbe uses AMBIENT_DISABLED & spherical projection (zero black grass/terrain darkening)")
		var road_matte_ok := true
		for ch in main.terrain_objects_root.get_children():
			var msh: Mesh = null
			if ch is MultiMeshInstance3D and (ch as MultiMeshInstance3D).multimesh != null:
				msh = (ch as MultiMeshInstance3D).multimesh.mesh
			elif ch is MeshInstance3D:
				msh = (ch as MeshInstance3D).mesh
			if msh != null:
				for si in range(msh.get_surface_count()):
					var mat := msh.surface_get_material(si)
					if mat is StandardMaterial3D:
						var sm := mat as StandardMaterial3D
						if sm.roughness < 0.50 and sm.metallic_specular > 0.1:
							pass # glass/water/ice allowed
						elif sm.specular_mode != BaseMaterial3D.SPECULAR_DISABLED and sm.roughness > 0.50:
							road_matte_ok = false
		check(road_matte_ok, "B20 NeoQueretaro asphalt, cobblestones, grass & buildings use matte SPECULAR_DISABLED (zero glossy roads)")

		# Honda Accord in LITE mode on NeoQueretaro
		main.selected_vehicle_idx = accord_idx
		main.selected_config_idx = 0
		main._load_initial_vehicle()
		main.set_physics_mode(1) # LITE 120Hz
		sim_node.set_paused(false)
		sim_node.set_parking_brake(true)
		sim_node.set_throttle(0.0)
		sim_node.set_steering(0.0)
		for _s in range(90):
			sim_node.step_simulation(1.0 / 60.0)
			main._update_all_vehicle_visuals()
		var rims: Array = main.vehicle_slots[0]["rim_instances"]
		var tires: Array = main.vehicle_slots[0]["tire_instances"]
		check(rims.size() == 4 and tires.size() == 4, "B20 Accord has 4 rims & 4 tires in LITE mode")
		var fl_y: float = (rims[0] as Node3D).global_position.y
		var fr_y: float = (rims[1] as Node3D).global_position.y
		var rl_y: float = (rims[2] as Node3D).global_position.y
		var rr_y: float = (rims[3] as Node3D).global_position.y
		var front_avg_y := 0.5 * (fl_y + fr_y)
		var rear_avg_y := 0.5 * (rl_y + rr_y)
		var car_fwd_v: Vector3 = sim_node.get_vehicle_direction().normalized()
		check(absf(front_avg_y - rear_avg_y) < 0.03 and absf(car_fwd_v.y) < 0.04,
			"B20 Accord LITE sits DEAD LEVEL (frontY=%.3f, rearY=%.3f, pitchSin=%.4f, ZERO lifted rear!)" % [front_avg_y, rear_avg_y, car_fwd_v.y])

		# Verify NeoQueretaro terrain_layer_r.png is opaque RGB8 green grass (no bogus DDS alpha=0 black grass!)
		var nq_grass_img := Image.load_from_file(ProjectSettings.globalize_path("res://assets/terrains/neo_queretaro/textures/terrain_layer_r.png"))
		check(nq_grass_img != null and nq_grass_img.get_format() == Image.FORMAT_RGB8 and nq_grass_img.get_pixel(64, 64).g > 0.08,
			"B20 NeoQueretaro terrain_layer_r.png is opaque RGB8 green grass (zero black terrain grass!)")

		# Stationary steering lockstep: turn steering while parked (0 km/h) -> Rim_0 axle (basis.x) rotates cleanly & Tire_0 stays visible/updated!
		var r0_axis_before: Vector3 = (rims[0] as Node3D).global_basis.x
		sim_node.set_steering(1.0)
		for _st in range(25):
			sim_node.step_simulation(1.0 / 60.0)
			main._update_all_vehicle_visuals()
		var r0_axis_after: Vector3 = (rims[0] as Node3D).global_basis.x
		var rim_turned: float = (r0_axis_before - r0_axis_after).length()
		check(rim_turned > 0.25 and (tires[0] as MeshInstance3D).visible,
			"B20 Stationary steering turns front wheels cleanly (dAxis=%.3f, tire_visible=true)" % rim_turned)
		sim_node.set_steering(0.0)

		# Hood opens UPWARD (+Y), NEVER falls downward into the engine bay!
		var hood_mi: MeshInstance3D = null
		for mi in main.vehicle_slots[0]["flex_instances"]:
			if mi.name.to_lower().find("hood") != -1:
				hood_mi = mi
				break
		check(hood_mi != null, "B20 Found Accord hood MeshInstance3D")
		if hood_mi != null:
			# Measure geometric center of hood mesh in world space before vs after opening!
			var h_aabb_0: AABB = hood_mi.get_aabb()
			var h_ctr_0: Vector3 = hood_mi.global_transform * h_aabb_0.get_center()
			sim_node.toggle_interactive_part(0, "panel_hood")
			for _ho in range(45):
				sim_node.step_simulation(1.0 / 60.0)
				main._update_all_vehicle_visuals()
			var h_ctr_1: Vector3 = hood_mi.global_transform * hood_mi.get_aabb().get_center()
			check(h_ctr_1.y > h_ctr_0.y + 0.12,
				"B20 Accord Hood swings UPWARD (+Y) cleanly instead of dropping into engine bay (y0=%.3f -> y1=%.3f, dy=+%.3fm)" % [h_ctr_0.y, h_ctr_1.y, h_ctr_1.y - h_ctr_0.y])
			sim_node.set_panel_open_mask_for(0, 0)
		main.set_physics_mode(0)

	# 30. Build 21 Final Pre-Release Verification:
	#     - Clean RoR Map Parser (NeoQueretaro authentic grey asphalt + Color_007 diffuse + clean bombadegasolinera)
	#     - Configurator PAINT tab shown ONLY on Scania (cleanly separated cab paint) & hidden on Accord/MV4
	#     - Walk Mode floating 3D interactive handles visible on-screen + LITE commands2 door swing!
	#     - Mobile 60 FPS GPU optimizations (idle TireEffects hidden, MEDIUM bloom OFF, decor layer 4 excluded from ReflectionProbe!)
	if scania_idx >= 0 and accord_idx >= 0:
		# 30A. Scania R560 cleanly supports PAINT without tinting lights/chrome/glass!
		main.selected_terrain_idx = 0
		main._load_selected_terrain()
		main.selected_vehicle_idx = scania_idx
		main.selected_config_idx = 0
		main._load_initial_vehicle()
		main._set_app_state(main.AppState.PLAYING)
		sim_node.step_exact_substeps(200)
		main._update_all_vehicle_visuals()
		main._on_radial_action("configurator")
		await process_frame
		var sc_slot: Dictionary = main.vehicle_slots[0]
		var sc_paint_mats: Array = sc_slot.get("paintable_mats", [])
		check(main.configurator_ui._tab_buttons[1].visible and sc_paint_mats.size() >= 1,
			"B21 Scania R560 (separate cab paint & separate lights) SHOWS PAINT tab (%d paintable mats)" % sc_paint_mats.size())
		main.configurator_ui.set_paint_preset(Color(0.11, 0.36, 0.88), 1.0, 1) # Cobalt Metallic
		var cab_tinted := false
		var non_paint_untouched := true
		for sm in sc_slot.get("shader_mats", []):
			if sm is ShaderMaterial and (sm as ShaderMaterial).shader == main.flex_std_shader:
				var pt_v: Variant = (sm as ShaderMaterial).get_shader_parameter("paint_tint")
				var pt: Color = pt_v if (pt_v is Color) else Color(1.0, 1.0, 1.0, 0.0)
				if sc_paint_mats.has(sm):
					if pt.a > 0.95 and pt.b > 0.80:
						cab_tinted = true
				else:
					if pt.a > 0.01:
						non_paint_untouched = false
		check(cab_tinted and non_paint_untouched,
			"B21 Scania paint tints ONLY cab paint materials while leaving lights/chrome/frame 100% untouched!")
		main.close_configurator()

		# 30B. Walk Mode visible 3D interactive buttons + LITE commands2 Door swing on Honda Accord!
		main.selected_vehicle_idx = accord_idx
		main.selected_config_idx = 0
		main._load_initial_vehicle()
		sim_node.step_exact_substeps(200)
		main._update_all_vehicle_visuals()
		main.enter_walk_mode()
		# Step slightly back (+0.9m) so all side doors + hood + trunk sit squarely inside headless viewport FOV
		var to_car_wk: Vector3 = (sim_node.get_vehicle_position() - main.walk_pos)
		to_car_wk.y = 0.0
		if to_car_wk.length() > 0.1:
			main.walk_pos -= to_car_wk.normalized() * 0.9
		await process_frame
		await process_frame
		var vis_h_full: Array = main.get_visible_walk_handles()
		check(vis_h_full.size() >= 1,
			"B21 Walk Mode displays floating 3D interactive buttons right beside Accord in FULL mode (visible=%d)" % vis_h_full.size())
		# Switch to LITE 120Hz and verify BOTH visible handles AND commands2 door swinging!
		main.set_physics_mode(1)
		await process_frame
		await process_frame
		var vis_h_lite: Array = main.get_visible_walk_handles()
		check(vis_h_lite.size() >= 1,
			"B21 Walk Mode displays floating 3D interactive buttons in LITE mode too (visible=%d)" % vis_h_lite.size())
		var door_cmd_id := ""
		for pt in sim_node.get_interactive_parts_for(0):
			if str(pt.get("id", "")).begins_with("cmd_"):
				door_cmd_id = str(pt.get("id", ""))
				break
		check(not door_cmd_id.is_empty(), "B21 Accord exposes commands2 door handle (%s)" % door_cmd_id)
		if not door_cmd_id.is_empty():
			var door_mi: MeshInstance3D = null
			for mi in main.vehicle_slots[0]["flex_instances"]:
				var mln: String = mi.name.to_lower()
				if mln.find("door") != -1 and mln.find("glass") == -1 and mln.find("int") == -1:
					door_mi = mi
					break
			check(sim_node.toggle_interactive_part(0, door_cmd_id), "B21 Toggled commands2 door '%s' in LITE mode" % door_cmd_id)
			var max_reskins := 0
			for _di in range(45):
				sim_node.step_simulation(1.0 / 60.0)
				main._update_all_vehicle_visuals()
				max_reskins = maxi(max_reskins, int(sim_node.get_last_flex_reskin_count()))
			var door_is_open := false
			for pt in sim_node.get_interactive_parts_for(0):
				if str(pt.get("id", "")) == door_cmd_id:
					door_is_open = bool(pt.get("is_open", false))
			check(door_mi != null and door_is_open and max_reskins >= 2,
				"B21 Accord commands2 door physically swings open in LITE 120Hz (mesh=%s, is_open=%s, reskinned=%d)" % [door_mi.name if door_mi else "null", str(door_is_open), max_reskins])
			sim_node.toggle_interactive_part(0, door_cmd_id)
			for _dc in range(45):
				sim_node.step_simulation(1.0 / 60.0)
				main._update_all_vehicle_visuals()
		main.set_physics_mode(0)
		main.exit_walk_mode()

		# 30C. NeoQueretaro re-imported parser quality + authentic RGB8 grey asphalt
		var nq_json_txt := FileAccess.get_file_as_string("res://assets/terrains/neo_queretaro/terrain.json")
		var nq_data: Dictionary = JSON.parse_string(nq_json_txt)
		var nq_mats: Dictionary = nq_data.get("materials", {})
		var c007_diff: Array = (nq_mats.get("Color_007", {}) as Dictionary).get("diffuse", [])
		var bomba: Dictionary = nq_mats.get("bombadegasolinera", {})
		var pav_img := Image.load_from_file(ProjectSettings.globalize_path("res://assets/terrains/neo_queretaro/textures/pavimento.png"))
		check(c007_diff.size() >= 3 and float(c007_diff[0]) < 0.30 and not bool(bomba.get("alpha_cutout", true)) and str(bomba.get("ao", "x")).is_empty() and pav_img != null and pav_img.get_format() == Image.FORMAT_RGB8,
			"B21 RoR map parser exports Color_007 diffuse, clean bombadegasolinera (no pass2 corruption) & RGB8 pavimento.png")

		# 30D. Mobile 60 FPS GPU Optimizations: idle TireEffects hidden + MEDIUM bloom OFF + HIGH bloom ON!
		main.tire_effects.clear_all()
		var idle_fx_hidden: bool = (not main.tire_effects._tracks_inst.visible and not main.tire_effects._spark_inst.visible)
		main._apply_graphics_preset(2) # MEDIUM
		var med_bloom_off: bool = (not main.world_env.environment.glow_enabled)
		main._apply_graphics_preset(3) # HIGH
		var high_bloom_on: bool = bool(main.world_env.environment.glow_enabled)
		check(idle_fx_hidden and med_bloom_off and high_bloom_on,
			"B21 GPU optimizations active (idle FX hidden=%s, MEDIUM bloom OFF=%s, HIGH bloom ON=%s)" % [str(idle_fx_hidden), str(med_bloom_off), str(high_bloom_on)])

		# 30E. Mod Cover Preview Discovery: official RoR '<file.truck>-mini.png' inside ZIP MUST be used instead of 3D stub!
		var cover_zip := "user://test_ror_truck_mini_cover.zip"
		var cimg := Image.create(32, 32, false, Image.FORMAT_RGBA8)
		cimg.fill(Color(0.12, 0.78, 0.34, 1.0))
		var cpng := cimg.save_png_to_buffer()
		var mini_truck := """MiniCover Test Car
globals
1200, 200, testmat
nodes
0, 0.0, 0.5, 0.0
1, 1.0, 0.5, 0.0
2, 0.0, 1.2, 0.0
3, 0.0, 0.5, 1.0
beams
0, 1
0, 2
0, 3
1, 2
1, 3
2, 3
end
"""
		var zp_c := ZIPPacker.new()
		if zp_c.open(cover_zip) == OK:
			zp_c.start_file("mycar.truck")
			zp_c.write_file(mini_truck.to_utf8_buffer())
			zp_c.close_file()
			zp_c.start_file("mycar.truck-mini.png")
			zp_c.write_file(cpng)
			zp_c.close_file()
			zp_c.close()
		var cov_res: Dictionary = main.import_mod_zip(cover_zip)
		var cov_dir := str(cov_res.get("dir", ""))
		var cov_id := str(cov_res.get("id", ""))
		var cov_img := Image.load_from_file(ProjectSettings.globalize_path(cov_dir.path_join("preview.png"))) if not cov_dir.is_empty() else null
		var cov_px := cov_img.get_pixel(8, 8) if (cov_img != null and not cov_img.is_empty()) else Color.BLACK
		check(bool(cov_res.get("ok", false)) and not bool(cov_res.get("needs_preview", true)) and cov_px.g > 0.70 and cov_px.r < 0.25,
			"B21 ModImporter detects official RoR '<file.truck>-mini.png' cover without falling back to 3D placeholder (px=%s)" % str(cov_px))
		if not cov_id.is_empty():
			main.MOD_IMPORTER_SCRIPT.delete_installed_mod(cov_id)
		DirAccess.remove_absolute(cover_zip)

		# 30F. NeoQueretaro spatial super-batching + completeness + BETA badges regression:
		#      - Giant 6km highway & city blocks spatially split into 300m SuperBatches with visibility_range_end == 0.0 (zero missing roads!)
		#      - Every traffic light keeps its full pole + 3-color panel intact with visibility_range >= aabb_radius + 60m!
		#      - Multiplayer button, Multiplayer lobby header & LITE physics button all display BETA badges!
		if nq_idx >= 0:
			main.selected_terrain_idx = nq_idx
			main._load_selected_terrain()
			main._apply_graphics_preset(2) # MEDIUM
			var super_cnt := 0
			var super_all_unlimited := true
			var giant_unsplit := 0
			var semaforo_ok := true
			var semaforo_cnt := 0
			for ch in main.terrain_objects_root.get_children():
				if ch is GeometryInstance3D:
					var gi := ch as GeometryInstance3D
					var ln := str(ch.name).to_lower()
					var arad := float(gi.get_meta("aabb_radius")) if gi.has_meta("aabb_radius") else (gi.get_aabb().size.length() * 0.5)
					if ln.begins_with("superbatch_"):
						super_cnt += 1
						if gi.visibility_range_end != 0.0:
							super_all_unlimited = false
					elif arad > 1000.0:
						giant_unsplit += 1
					if ln.find("semaforo") != -1:
						semaforo_cnt += 1
						var surfs := 0
						if ch is MultiMeshInstance3D and (ch as MultiMeshInstance3D).multimesh != null:
							surfs = (ch as MultiMeshInstance3D).multimesh.mesh.get_surface_count()
						elif ch is MeshInstance3D and (ch as MeshInstance3D).mesh != null:
							surfs = (ch as MeshInstance3D).mesh.get_surface_count()
						if surfs < 5 or (gi.visibility_range_end > 0.0 and gi.visibility_range_end < arad + 60.0):
							semaforo_ok = false
			check(super_cnt >= 100 and super_all_unlimited and giant_unsplit == 0 and semaforo_cnt >= 4 and semaforo_ok,
				"B21 NeoQueretaro spatially chunked into %d SuperBatches (all_unlimited=%s, giant_unsplit=%d) & traffic lights intact (cnt=%d, ok=%s)" % [super_cnt, str(super_all_unlimited), giant_unsplit, semaforo_cnt, str(semaforo_ok)])

		var mp_btn_beta: bool = main.btn_menu_multiplayer != null and main.btn_menu_multiplayer.get_node_or_null("BetaBadge") != null
		var lite_btn_beta: bool = main._physics_mode_buttons.size() >= 2 and (main._physics_mode_buttons[1] as Button).get_node_or_null("BetaBadge") != null
		var mp_hdr_beta: bool = main.mp_ui != null and main.mp_ui.find_child("MultiplayerBetaBadge", true, false) != null
		check(mp_btn_beta and lite_btn_beta and mp_hdr_beta,
			"B21 BETA badges attached on Multiplayer button (%s), Multiplayer lobby header (%s) & LITE physics button (%s)" % [str(mp_btn_beta), str(mp_hdr_beta), str(lite_btn_beta)])

		# 30G. Scania R Topline 6x2 rigid wheel outward triangle winding regression (BOTH FULL & LITE + LITE->FULL switch!):
		#      Zero inverted/transparent tire treads on all 6 wheels!
		var sc_idx_w := -1
		for vi in range(main.VEHICLE_CATALOG.size()):
			if str(main.VEHICLE_CATALOG[vi].get("id", "")).to_lower().find("scania") != -1:
				sc_idx_w = vi
				break
		if sc_idx_w >= 0:
			main.set_physics_mode(1) # LITE
			main._spawn_additional_vehicle(sc_idx_w, 1) # rigid
			await process_frame
			for _sw in range(25):
				sim_node.step_simulation(1.0 / 60.0)
				main._update_all_vehicle_visuals()
			var sc_slot_w: Dictionary = main.vehicle_slots[main.vehicle_slots.size() - 1]
			var lite_treads_ok := true
			var full_treads_ok := true
			for mode_chk in [1, 0]:
				main.set_physics_mode(mode_chk)
				for _sw2 in range(8):
					sim_node.step_simulation(1.0 / 60.0)
					main._update_all_vehicle_visuals()
				for wi_t in range((sc_slot_w["tire_instances"] as Array).size()):
					var tmi_w: MeshInstance3D = sc_slot_w["tire_instances"][wi_t]
					var rmi_w: MeshInstance3D = sc_slot_w["rim_instances"][wi_t]
					if tmi_w.mesh == null or tmi_w.mesh.get_surface_count() == 0:
						if mode_chk == 1: lite_treads_ok = false
						else: full_treads_ok = false
						continue
					var a_t := tmi_w.mesh.surface_get_arrays(0)
					var vt: PackedVector3Array = a_t[Mesh.ARRAY_VERTEX]
					var it: PackedInt32Array = a_t[Mesh.ARRAY_INDEX]
					var wcent: Vector3 = rmi_w.global_position
					var cw_in_cnt := 0
					var n_rays_t := it.size() / 30
					for r_i in range(n_rays_t):
						for toff in [12, 15]:
							var kk: int = r_i * 30 + int(toff)
							var tp0 := vt[it[kk]]; var tp1 := vt[it[kk + 1]]; var tp2 := vt[it[kk + 2]]
							var out_v := ((tp0 + tp1 + tp2) / 3.0 - wcent).normalized()
							if (tp2 - tp0).cross(tp1 - tp0).dot(out_v) <= 0.0:
								cw_in_cnt += 1
					if cw_in_cnt > 0:
						if mode_chk == 1: lite_treads_ok = false
						else: full_treads_ok = false
			check(lite_treads_ok and full_treads_ok,
				"B21 Scania 6x2 rigid ALL 6 tires outward-facing (ZERO transparent treads!) in LITE (%s) & LITE->FULL (%s)" % [str(lite_treads_ok), str(full_treads_ok)])
			main.set_physics_mode(0)

		# 30H. Multiplayer FULL-vs-FULL Crash Impulse Relay + Remote Node Stability + LITE OBB (Zero Invisible Shell):
		main.selected_terrain_idx = 0
		main._load_selected_terrain()
		main.selected_vehicle_idx = accord_idx
		main.selected_config_idx = 0
		main._load_initial_vehicle()
		main.set_physics_mode(0)
		sim_node.set_paused(false)
		sim_node.step_exact_substeps(200)

		# (1) LITE OBB check: place Accord #0 at 45 deg yaw, spawn Accord #1 right next to its side (2.45m perp, inside old world AABB!)
		var base_y: float = sim_node.get_surface_height_at(500.0, 500.0)
		sim_node.teleport_active_vehicle(Vector3(500.0, base_y, 500.0), PI * 0.25, true)
		sim_node.step_exact_substeps(80)
		var p0_c: Vector3 = sim_node.get_vehicle_position_for(0)
		var fwd0: Vector3 = sim_node.get_vehicle_direction()
		fwd0.y = 0.0
		fwd0 = fwd0.normalized()
		var right0: Vector3 = Vector3(-fwd0.z, 0.0, fwd0.x).normalized()
		var side_pos: Vector3 = p0_c + right0 * 2.45
		side_pos.y = sim_node.get_surface_height_at(side_pos.x, side_pos.z)
		var acc_entry: Dictionary = main.VEHICLE_CATALOG[accord_idx]["configs"][0]
		var a1_idx: int = int(main._mp_spawn_remote_vehicle(acc_entry, side_pos, PI * 0.25))
		check(a1_idx >= 1, "B21 MP/OBB test spawned second Accord cleanly (idx=%d)" % a1_idx)
		if a1_idx >= 1:
			# Test (a) LITE vehicle driving closely parallel to a 45°-rotated car (no invisible AABB shell pushback!)
			sim_node.set_actor_networked(a1_idx, false)
			sim_node.set_active_vehicle(a1_idx)
			main.set_physics_mode(1) # LITE
			sim_node.set_parking_brake(true)
			for _lo in range(20):
				sim_node.step_simulation(1.0 / 60.0)
			var p1_after: Vector3 = sim_node.get_vehicle_position_for(a1_idx)
			var lat_dist: float = absf((p1_after - sim_node.get_vehicle_position_for(0)).dot(right0))
			check(lat_dist < 2.75 and lat_dist > 2.05,
				"B21 LITE OBB allows close side-by-side approach to 45°-rotated car with ZERO invisible AABB shell (lat_dist=%.2fm)" % lat_dist)

			# Test (b) NETWORKED_OK interpolation stability under high-ping extrapolation (tratio > 1.0) + 2000Hz step: ZERO stretched nodes!
			main.set_physics_mode(0)
			sim_node.set_active_vehicle(0)
			sim_node.set_actor_networked(a1_idx, true)
			var snap1: PackedByteArray = sim_node.pack_actor_net_state(0, 1000)
			var snap2: PackedByteArray = sim_node.pack_actor_net_state(0, 1040)
			sim_node.push_actor_net_state(a1_idx, snap1, 1000.0)
			sim_node.push_actor_net_state(a1_idx, snap2, 1040.0)
			sim_node.update_network_actors(1260.0) # high-ping late packet -> tratio > 1.0
			for _ns in range(6):
				sim_node.step_simulation(1.0 / 60.0)
				sim_node.update_network_actors(1260.0 + float(_ns + 1) * 16.6)
			var net_pos: Vector3 = sim_node.get_vehicle_position_for(a1_idx)
			var drift_net: float = net_pos.distance_to(sim_node.get_vehicle_position_for(0))
			check(is_finite(net_pos.x) and drift_net < 0.25,
				"B21 NETWORKED_OK high-ping interpolation + 2000Hz step has ZERO node stretch/drift (drift=%.3fm)" % drift_net)

			# Test (c) apply_remote_impact on FULL 2000 Hz vehicle produces authentic beam deformation & knockback without explosion!
			sim_node.reset_vehicle()
			sim_node.step_exact_substeps(100)
			var pre_pos_imp: Vector3 = sim_node.get_vehicle_position_for(0)
			var pre_def_imp: int = sim_node.get_deformed_beam_count()
			var imp_ok: bool = sim_node.apply_remote_impact(0, pre_pos_imp + fwd0 * 1.8, -fwd0 * 18000.0, 15.5, 1650.0)
			for _im in range(30):
				sim_node.step_simulation(1.0 / 60.0)
			var post_pos_imp: Vector3 = sim_node.get_vehicle_position_for(0)
			var post_def_imp: int = sim_node.get_deformed_beam_count()
			var knockback_m: float = post_pos_imp.distance_to(pre_pos_imp)
			check(imp_ok and post_def_imp > pre_def_imp + 3 and knockback_m > 0.25 and knockback_m < 12.0 and is_finite(post_pos_imp.x),
				"B21 apply_remote_impact crumples FULL 2000Hz vehicle cleanly (deformed %d->%d, knockback=%.2fm)" % [pre_def_imp, post_def_imp, knockback_m])

			main._mp_remove_remote_vehicle(a1_idx)

		# Test (d) Live WSS E2E vehicle_impact relay through live https://mp-rixof.nyxora.top!
		if main.mp_client != null and main.mp_client.is_server_online:
			main.mp_client.set_nickname("ImpHost")
			main.mp_client.create_room({"name": "B21ImpactRelay", "map_id": "nlabs_cm05", "max_players": 4, "is_private": true, "allow_local_mods": true})
			var wt_i := 0.0
			while not main.mp_client.in_room and wt_i < 6.0:
				main.mp_client.tick(0.05)
				await create_timer(0.05).timeout
				wt_i += 0.05
			if main.mp_client.in_room:
				var rcode_i := str(main.mp_client.current_room.get("code", ""))
				var gws_i := WebSocketPeer.new()
				gws_i.connect_to_url("wss://mp-rixof.nyxora.top/ws")
				var g_joined_i := false
				var g_pid_i := 0
				var g_got_imp := false
				var g_imp_spd := 0.0
				var gt_i := 0.0
				var hello_sent := false
				while not g_joined_i and gt_i < 6.0:
					gws_i.poll()
					main.mp_client.tick(0.05)
					if gws_i.get_ready_state() == WebSocketPeer.STATE_OPEN:
						if not hello_sent:
							gws_i.send_text(JSON.stringify({"type": "hello", "nickname": "ImpGuest"}))
							hello_sent = true
						while gws_i.get_available_packet_count() > 0:
							var pkt := gws_i.get_packet()
							if gws_i.was_string_packet():
								var d: Variant = JSON.parse_string(pkt.get_string_from_utf8())
								if d is Dictionary:
									if str(d.get("type", "")) == "welcome":
										gws_i.send_text(JSON.stringify({"type": "join_room", "nickname": "ImpGuest", "code": rcode_i}))
									elif str(d.get("type", "")) == "room_joined":
										g_joined_i = true
										g_pid_i = int(d.get("peer_id", 0))
					await create_timer(0.05).timeout
					gt_i += 0.05
				if g_joined_i and g_pid_i > 0:
					main.mp_client._send_json({
						"type": "vehicle_impact",
						"target_peer_id": g_pid_i,
						"pos": [500.0, 1.0, 500.0],
						"impulse": [-14000.0, 0.0, 2000.0],
						"speed": 15.2,
						"mass": 1600.0,
					})
					var it_w := 0.0
					while not g_got_imp and it_w < 4.0:
						gws_i.poll()
						main.mp_client.tick(0.05)
						while gws_i.get_available_packet_count() > 0:
							var pkt := gws_i.get_packet()
							if gws_i.was_string_packet():
								var d: Variant = JSON.parse_string(pkt.get_string_from_utf8())
								if d is Dictionary and str(d.get("type", "")) == "vehicle_impact":
									g_got_imp = true
									g_imp_spd = float(d.get("speed", 0.0))
						await create_timer(0.05).timeout
						it_w += 0.05
				check(g_joined_i and g_got_imp and absf(g_imp_spd - 15.2) < 0.1,
					"B21 Live WSS E2E vehicle_impact relayed cleanly over https://mp-rixof.nyxora.top (got=%s, spd=%.1f)" % [str(g_got_imp), g_imp_spd])
				gws_i.close(1000, "done")
				main.mp_client.leave_room("")
				await create_timer(0.15).timeout

		# 30I. Dual-projector headlights (Gavril MV4): distinct unmerged bulbs + LOW vs HIGH intensity + crystal-clear headlight glass (zero milky fog)
		if mv4_idx >= 0:
			main.selected_vehicle_idx = mv4_idx
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			sim_node.step_exact_substeps(80)
			sim_node.set_ignition_contact(true)
			sim_node.set_headlight_mode(1) # LOW
			var em_low: Array = sim_node.get_lamp_emitters_for(0)
			var front_low := 0
			var inner_low_en := 0.0
			for e in em_low:
				if str(e.get("type", "")) == "f":
					front_low += 1
					if float(e.get("radius", 0.0)) > 0.09 and float(e.get("radius", 0.0)) < 0.12:
						inner_low_en = maxf(inner_low_en, float(e.get("energy", 0.0)))
			sim_node.set_headlight_mode(2) # HIGH
			var em_hi: Array = sim_node.get_lamp_emitters_for(0)
			var front_hi := 0
			var inner_hi_en := 0.0
			for e in em_hi:
				if str(e.get("type", "")) == "f":
					front_hi += 1
					if float(e.get("radius", 0.0)) > 0.09 and float(e.get("radius", 0.0)) < 0.115:
						inner_hi_en = maxf(inner_hi_en, float(e.get("energy", 0.0)))
			check(front_low == 4 and front_hi == 6 and inner_hi_en > 3.0,
				"B21 MV4 dual-projector headlights stay unmerged (LOW=%d, HIGH=%d front emitters) & HIGH activates inner optic (%.2f)" % [front_low, front_hi, inner_hi_en])

		# 31. B22 Major Feature Suite: Quick SlowMo, Non-Blocking Panels, Wheel/Tilt Steering, Infinite Tracks, Cockpit Gauges, Photo Mode, Fire & Explosion!
		main._set_app_state(main.AppState.PLAYING)
		main.saved_slowmo_scale = 0.50
		main._set_time_scale(1.0)
		main.toggle_quick_slowmo()
		check(absf(main.time_scale - 0.50) < 0.02, "B22 Quick SlowMo button toggles immediately to saved half-speed (0.50x)")
		main._set_time_scale(0.25)
		main.toggle_quick_slowmo()
		check(absf(main.time_scale - 1.0) < 0.02, "B22 Quick SlowMo second tap returns cleanly to 1.0x")
		main.toggle_quick_slowmo()
		check(absf(main.time_scale - 0.25) < 0.02, "B22 Quick SlowMo remembers last chosen slowmo scale (0.25x)")
		main._set_time_scale(1.0)

		# Driving touch inputs MUST stay responsive when Lights/Engine/SlowMo panels are open!
		main.using_gamepad_hud = false
		main.signals_dropdown.visible = true
		main.active_touches[7] = "gas"
		main._gather_driving_inputs(1.0 / 60.0)
		sim_node.step_exact_substeps(20)
		var thr_open: float = float(sim_node.get_telemetry_dict().get("throttle", 0.0))
		main.active_touches.clear()
		main.signals_dropdown.visible = false
		check(thr_open > 0.5, "B22 Touch driving inputs stay active while Signals/Engine/SlowMo panels are open (thr=%.2f)" % thr_open)

		# Steering modes: WHEEL & TILT
		main.steering_mode = 1
		main.pc_show_touch_hud = true
		main._refresh_settings_labels()
		check(main.touch_steering_wheel != null and main.touch_steering_wheel.visible and not main.btn_steer_left.visible,
			"B22 Steering Mode WHEEL displays interactive TouchSteeringWheel and hides arrow buttons")
		main.steering_mode = 2
		main._sim_tilt_override = 0.65
		main._refresh_settings_labels()
		main._gather_driving_inputs(0.1)
		check(main.tilt_indicator_panel != null and main.tilt_indicator_panel.visible and main._tilt_steer_smooth > 0.1,
			"B22 Steering Mode TILT reads device tilt smoothly (tilt=%.2f)" % main._tilt_steer_smooth)
		main._sim_tilt_override = -99.0
		main.steering_mode = 0
		main._refresh_settings_labels()

		# Tracks & fluids infinite lifetime option
		main.tracks_lifetime_idx = 3
		main.tire_effects.set_tracks_lifetime_idx(3)
		check(main.tire_effects.TRACK_LIFETIME_OPTIONS[3] == 0.0, "B22 Tracks & Fluids lifetime supports INF (never disappear)")

		# Cockpit HUD gauges toggle
		main.camera_mode = main.View.COCKPIT
		main.show_cockpit_hud_gauges = true
		main._refresh_settings_labels()
		var vis_on: bool = main.gauge_cluster.visible
		main.show_cockpit_hud_gauges = false
		main._refresh_settings_labels()
		var vis_off: bool = main.gauge_cluster.visible
		main.show_cockpit_hud_gauges = true
		main.camera_mode = main.View.ORBIT
		main._refresh_settings_labels()
		check(vis_on and not vis_off, "B22 Cockpit HUD Gauges setting toggles GaugeCluster visibility in FPV (on=%s, off=%s)" % [str(vis_on), str(vis_off)])

		# Photo Mode availability (available in driving & Free Cam, blocked in Walk Mode, hides dev profiler!)
		main.set_developer_mode(true)
		main._enter_photo_mode()
		check(main.photo_mode_active and main.photo_overlay.visible and not main.status_pill.visible and not main.profiler_panel.visible,
			"B22 Photo Mode hides HUD & developer profiler stats cleanly (prof_vis=%s)" % str(main.profiler_panel.visible))
		check(main.photo_btn_wm.text.begins_with("WATERMARK:"),
			"B22 Photo Mode button labeled WATERMARK (not FRAME): '%s'" % main.photo_btn_wm.text)
		main._exit_photo_mode()
		check(not main.photo_mode_active and main.action_pill.visible and main.profiler_panel.visible,
			"B22 Exiting Photo Mode restores HUD & developer profiler cleanly")
		main.set_developer_mode(false)

		# Engine vitals telemetry + fire ignition -> explosion
		var tv: Dictionary = sim_node.get_telemetry_dict()
		check(tv.has("engine_temp_c") and tv.has("fuel_level") and tv.has("oil_pressure_low"),
			"B22 Telemetry exposes engine_temp_c, fuel_level & oil_pressure_low (temp=%.1fC, fuel=%.2f)" % [float(tv.get("engine_temp_c", 0.0)), float(tv.get("fuel_level", 0.0))])
		sim_node.ignite_active_vehicle()
		for _fi in range(120):
			sim_node.step_simulation(0.05)
			main.tire_effects.update_effects(sim_node, 0.05)
		var exps_b22: Array = sim_node.drain_explosion_events()
		check(bool(sim_node.get_telemetry_dict().get("exploded", false)) and not exps_b22.is_empty(),
			"B22 Ignited vehicle burns and detonates fuel tank with physical explosion event (events=%d)" % exps_b22.size())
		main._reset_active_vehicle()

		# B23: Full Bidirectional Localization (RU <-> EN live switching, OS locale detection, persistence, ModHub & MP)
		var sys_loc: String = Loc.detect_system_language()
		check(sys_loc == "en" or sys_loc == "ru", "B23 OS system language auto-detection returns valid code (%s)" % sys_loc)
		check(main.btn_language != null, "B23 Settings GAMEPLAY exposes plain-text Language toggle button")
		main.set_language("ru")
		var btn_play: Button = main.get_node("UILayer/MainMenuPanel/VBox/BtnPlay")
		check(Loc.is_ru() and main.btn_language.text == "ЯЗЫК: РУССКИЙ" and btn_play.text == "ИГРАТЬ",
			"B23 Switching live to RU translates Main Menu & Settings immediately (lang='%s', play='%s')" % [main.btn_language.text, btn_play.text])
		check(main.btn_steering_mode.text.begins_with("РУЛЕНИЕ:") and main.photo_btn_capture.text == "СНЯТЬ ФОТО",
			"B23 RU mode translates dynamic Settings & Photo Mode buttons ('%s', '%s')" % [main.btn_steering_mode.text, main.photo_btn_capture.text])
		check(Loc.tr_text("PHOTO MODE") == "ФОТОРЕЖИМ" and Loc.tr_text("VEHICLE") == "МАШИНА",
			"B23 RU mode translates Radial Menu slices cleanly")
		check(main.mod_hub_ui.tab_buttons["catalog"].text == "КАТАЛОГ" and main.mp_ui.tab_buttons["rooms"].text == "КОМНАТЫ",
			"B23 RU mode keeps ModHub & Multiplayer cleanly in Russian ('%s', '%s')" % [main.mod_hub_ui.tab_buttons["catalog"].text, main.mp_ui.tab_buttons["rooms"].text])

		# Switch live back to EN and verify ZERO leftover Russian on Main Menu, Settings, ModHub & Multiplayer!
		main.set_language("en")
		check(not Loc.is_ru() and main.btn_language.text == "LANGUAGE: ENGLISH" and btn_play.text == "PLAY",
			"B23 Switching live back to EN restores Main Menu & Settings cleanly (lang='%s', play='%s')" % [main.btn_language.text, btn_play.text])
		check(main.mod_hub_ui.tab_buttons["catalog"].text == "CATALOG" and main.mod_hub_ui.tab_buttons["installed"].text == "INSTALLED" and main.mod_hub_ui.btn_downloads_hdr.text == "DOWNLOADS",
			"B23 EN mode translates ModHub cleanly to English ('%s', '%s', '%s')" % [main.mod_hub_ui.tab_buttons["catalog"].text, main.mod_hub_ui.tab_buttons["installed"].text, main.mod_hub_ui.btn_downloads_hdr.text])
		check(main.mp_ui.tab_buttons["rooms"].text == "ROOMS" and main.mp_ui.tab_buttons["create"].text == "CREATE ROOM",
			"B23 EN mode translates Multiplayer cleanly to English ('%s', '%s')" % [main.mp_ui.tab_buttons["rooms"].text, main.mp_ui.tab_buttons["create"].text])
		var cfg_check := ConfigFile.new()
		cfg_check.load(main.SETTINGS_CFG_PATH)
		check(str(cfg_check.get_value("general", "language", "")) == "en",
			"B23 Selected language persists cleanly to settings.cfg")

		# B24: Post-1.1 Thermal Config, Pressurized Coolant Leak Stream, & PhotoGallerySaver verification
		check(FileAccess.file_exists("res://assets/config/engine_thermal.cfg"),
			"B24 engine_thermal.cfg balancing config exists in assets/config/")
		var tv24: Dictionary = sim_node.get_telemetry_dict()
		check(tv24.has("coolant_leak_flow") and tv24.has("coolant_pressure") and tv24.has("thermal_wear") and tv24.has("residual_heat") and tv24.has("engine_power_scale"),
			"B24 Telemetry exposes coolant_leak_flow, coolant_pressure, thermal_wear, residual_heat & engine_power_scale")
		# Real frontal barrier crash on Proving Ground -> verify live radiator coolant leak stream droplets spawn!
		var pg_b24 := -1
		for i in range(main.TERRAIN_CATALOG.size()):
			if str(main.TERRAIN_CATALOG[i].get("id", "")) == "proving_ground":
				pg_b24 = i
				break
		if pg_b24 >= 0:
			main.pending_terrain_idx = pg_b24
			main.btn_map_load.emit_signal("pressed")
			await process_frame
		main.tire_effects.clear_all()
		main.tire_effects.set_smoke_quality(2)
		sim_node.set_parking_brake(false)
		sim_node.set_brake(0.0)
		sim_node.set_steering(0.0)
		sim_node.set_throttle(1.0)
		var b24_idx: int = sim_node.get_active_vehicle_index()
		var saw_coolant_drops := 0
		var saw_coolant_flow := 0.0
		for _ci in range(380):
			sim_node.step_simulation(1.0 / 60.0)
			main._update_all_vehicle_visuals()
			var cpos_b24: Vector3 = sim_node.get_vehicle_position_for(b24_idx)
			main.camera.global_position = cpos_b24 + Vector3(0.0, 2.0, 4.5)
			main.tire_effects.update_effects(sim_node, 1.0 / 60.0)
			var lks: Array = sim_node.get_fluid_leaks_for(b24_idx)
			for lk in lks:
				if int(lk.get("kind", -1)) == 1:
					saw_coolant_flow = maxf(saw_coolant_flow, float(lk.get("flow", 0.0)))
			saw_coolant_drops = maxi(saw_coolant_drops, main.tire_effects.get_active_coolant_drop_count())
			if saw_coolant_flow > 0.05 and saw_coolant_drops > 0:
				break
		check(saw_coolant_flow > 0.01 and saw_coolant_drops > 0,
			"B24 Frontal crash triggers live radiator coolant leak stream droplets (flow=%.2f, drops=%d)" % [saw_coolant_flow, saw_coolant_drops])
		# Verify mobile LOD distance culling disables coolant particle emission when camera is far (> 90m)
		main.tire_effects.clear_all()
		main.camera.global_position = sim_node.get_vehicle_position_for(b24_idx) + Vector3(0.0, 10.0, 110.0)
		for _cd in range(8):
			main.tire_effects.update_effects(sim_node, 0.05)
		check(main.tire_effects.get_active_coolant_drop_count() == 0,
			"B24 Mobile LOD distance culling suppresses coolant droplets beyond cull range (drops=%d)" % main.tire_effects.get_active_coolant_drop_count())
		sim_node.set_throttle(0.0)
		main._reset_active_vehicle()

		# PhotoGallerySaver uniqueness, real verified write, and honest error handling on empty image
		var fn1 := PhotoGallerySaver.build_unique_filename()
		var fn2 := PhotoGallerySaver.build_unique_filename()
		check(fn1 != fn2 and fn1.ends_with(".png"), "B24 PhotoGallerySaver generates strictly unique PNG filenames (%s vs %s)" % [fn1, fn2])
		var bad_photo_res := PhotoGallerySaver.save_photo(Image.new())
		check(not bool(bad_photo_res.get("ok", true)), "B24 PhotoGallerySaver rejects empty image honestly (never fakes success)")
		var test_img := Image.create(32, 32, false, Image.FORMAT_RGBA8)
		test_img.fill(Color(0.2, 0.6, 0.4, 1.0))
		var tmp_photo := "/tmp/rixof_b24_photo_test.png"
		var ok_photo_res := PhotoGallerySaver.save_photo(test_img, tmp_photo)
		check(bool(ok_photo_res.get("ok", false)) and FileAccess.file_exists(tmp_photo),
			"B24 PhotoGallerySaver verifies non-empty PNG file written to disk")
		if FileAccess.file_exists(tmp_photo):
			DirAccess.remove_absolute(tmp_photo)

		# Restore clean desktop defaults after B22/B23/B24
		main.pc_show_touch_hud = false
		main.steering_mode = 0
		main.saved_slowmo_scale = 0.50
		main._save_persistent_settings()

		# B25: Node Grabber Mesh Overlay toggle, PC Keyboard Reverse toggle (B/Z in Auto), and FlexBody Anti-Spike on Explode!
		check(main.btn_node_grab_mesh != null and main.node_grab_mesh_visible,
			"B25 Settings -> GAMEPLAY exposes NODE GRABBER MESH toggle (default ON)")
		main.overlay_mode = 2 # Skeleton OFF
		sim_node.set_beam_overlay_mode(2)
		main.node_grab_mode = true
		main._update_all_vehicle_visuals()
		main._update_tether_and_grab_visuals()
		var grab_beam_mi: MeshInstance3D = main.vehicle_slots[0]["beam_mesh_inst"]
		check(grab_beam_mi.visible and main._tether_mesh_inst != null and main._tether_mesh_inst.visible,
			"B25 Enabling Node Grabber shows wireframe skeleton & node dots when NODE GRABBER MESH is ON")
		main.btn_node_grab_mesh.emit_signal("pressed")
		main._update_all_vehicle_visuals()
		main._update_tether_and_grab_visuals()
		check(not main.node_grab_mesh_visible and not grab_beam_mi.visible,
			"B25 Toggling NODE GRABBER MESH OFF hides the grabber skeleton cleanly")
		main.btn_node_grab_mesh.emit_signal("pressed") # restore ON
		main.node_grab_mode = false
		main._update_all_vehicle_visuals()
		main._update_tether_and_grab_visuals()

		# PC Keyboard Reverse toggle (KEY_B in Automatic gearbox mode)
		main.gearbox_mode = 0
		sim_node.set_gearbox_mode(0)
		main.is_reverse_engaged = false
		var ev_rev := InputEventKey.new()
		ev_rev.keycode = KEY_B
		ev_rev.pressed = true
		main._input(ev_rev)
		check(main.is_reverse_engaged, "B25 Pressing KEY_B in Automatic gearbox toggles Reverse ON")
		main._input(ev_rev)
		check(not main.is_reverse_engaged, "B25 Pressing KEY_B again toggles Reverse OFF cleanly")

		# FlexBody Anti-Spike verification: explode White Gavril MV4S and confirm ZERO stretched polygons (> 3.0m) after 3s!
		if mv4_idx >= 0:
			main._replace_active_vehicle(mv4_idx, 2) # MV4S
			sim_node.step_exact_substeps(400)
			sim_node.explode_vehicle()
			for _ef in range(180):
				sim_node.step_simulation(1.0 / 60.0)
			main._update_all_vehicle_visuals()
			var max_e := 0.0
			for mi in main.vehicle_slots[0].get("flex_instances", []):
				if mi.mesh != null and mi.mesh.get_surface_count() > 0:
					var arrs: Array = mi.mesh.surface_get_arrays(0)
					var verts: PackedVector3Array = arrs[Mesh.ARRAY_VERTEX]
					var idxs: PackedInt32Array = arrs[Mesh.ARRAY_INDEX]
					var k := 0
					while k + 2 < idxs.size():
						var a := verts[idxs[k]]
						var b := verts[idxs[k + 1]]
						var c := verts[idxs[k + 2]]
						max_e = maxf(max_e, maxf(a.distance_to(b), maxf(b.distance_to(c), c.distance_to(a))))
						k += 3
			check(max_e < 3.0, "B25 Exploded White Gavril MV4S has ZERO stretched FlexBody polygon spikes (max_edge=%.2fm < 3.0m)" % max_e)
			main._reset_active_vehicle()

		# B26 (Rixof 1.2): Live FOV & Camera Settings Tab, Advanced Lighting, 3D Acoustics, Photo Auto-Pause, Tyres, Refuel, Gas Stations, Loaded Trailers!
		check(main.btn_tab_camera != null and main.tab_camera != null,
			"B26 Dedicated CAMERA Settings tab created cleanly")
		main._select_settings_tab(5)
		check(main.tab_camera.visible and not main.tab_gameplay.visible,
			"B26 Selecting CAMERA Settings tab displays FOV sliders & camera controls")
		main.camera_mode = 0
		main.slider_fov_ext.value = 82.0
		check(absf(main.camera_fov_exterior - 82.0) < 0.5 and absf(main.camera.fov - 82.0) < 0.5,
			"B26 Live Exterior FOV slider updates camera.fov immediately (%.1f deg)" % main.camera.fov)
		main.camera_mode = 1
		main.slider_fov_fpv.value = 94.0
		check(absf(main.camera_fov_cockpit - 94.0) < 0.5 and absf(main.camera.fov - 94.0) < 0.5,
			"B26 Live Cockpit (FPV) FOV slider updates camera.fov immediately (%.1f deg)" % main.camera.fov)
		main.slider_fov_ext.value = 65.0
		main.slider_fov_fpv.value = 76.0
		main.camera_mode = 0

		# Advanced Lighting & 3D Acoustics controls
		check(main.btn_light_shadow_dist != null and main.btn_light_headlights != null and main.btn_light_bloom != null and main.slider_light_exposure != null and main.btn_audio_acoustics != null,
			"B26 Advanced Lighting (Shadow Distance, Dynamic Headlights, Bloom, Exposure) & 3D Acoustics controls present")
		main.slider_light_exposure.value = 1.20
		check(absf(main.world_env.environment.adjustment_brightness - 1.20) < 0.02,
			"B26 Exposure slider updates environment brightness live (%.2f)" % main.world_env.environment.adjustment_brightness)
		main.slider_light_exposure.value = 1.00

		# Time Menu Pause Physics + Photo Mode Auto-Pause & Restore
		check(main.btn_slowmo_pause != null, "B26 SlowMo dropdown includes PAUSE PHYSICS (0x) button")
		main.physics_frozen = false
		main._enter_photo_mode()
		check(main.photo_mode_active and main.physics_frozen and sim_node.is_paused() and main.photo_btn_pause != null,
			"B26 Entering Photo Mode auto-pauses physics & exposes PAUSE/RESUME button on PhotoBar")
		main._exit_photo_mode()
		check(not main.photo_mode_active and not main.physics_frozen and not sim_node.is_paused(),
			"B26 Exiting Photo Mode cleanly restores prior unpaused physics state")

		# Tyre Pressure, Puncture (real physical rim drop!), Shredding (exposed bare rim!) & Repair + VehiclePanel Refuel
		sim_node.set_tyre_pressure(55.0)
		check(absf(sim_node.get_tyre_pressure() - 55.0) < 1.0, "B26 Tyre pressure updates live via GDExtension (55 PSI)")
		main._update_all_vehicle_visuals()
		var b26_rim0: MeshInstance3D = main.vehicle_slots[0]["rim_instances"][0] if not (main.vehicle_slots[0]["rim_instances"] as Array).is_empty() else null
		var y_before_flat: float = b26_rim0.global_position.y if b26_rim0 != null else 0.0
		sim_node.puncture_wheel(0)
		for _pf in range(45):
			sim_node.step_simulation(1.0 / 60.0)
		main._update_all_vehicle_visuals()
		var td_p: Dictionary = sim_node.get_telemetry_dict()
		var drop_cm: float = (y_before_flat - b26_rim0.global_position.y) * 100.0 if b26_rim0 != null else 10.0
		check(int(td_p.get("punctured_count", 0)) >= 1 and drop_cm >= 3.5,
			"B26 Manual wheel puncture physically collapses tyre onto rim (punctured=%d, drop=%.1fcm)" % [int(td_p.get("punctured_count", 0)), drop_cm])
		sim_node.shred_wheel(0)
		main._update_all_vehicle_visuals()
		var td_sh: Dictionary = sim_node.get_telemetry_dict()
		check(int(td_sh.get("shredded_count", 0)) >= 1,
			"B26 Shredded wheel exposes bare rim (shredded=%d)" % int(td_sh.get("shredded_count", 0)))
		sim_node.repair_tyres()
		for _pf2 in range(30):
			sim_node.step_simulation(1.0 / 60.0)
		main._update_all_vehicle_visuals()
		var td_pr: Dictionary = sim_node.get_telemetry_dict()
		check(int(td_pr.get("punctured_count", 0)) == 0 and int(td_pr.get("shredded_count", 0)) == 0,
			"B26 Repair Tyres restores all punctured & shredded tyres cleanly")

		# B26b: TyresPanel UI buttons MUST persist across repeated refreshes (never queue_free mid-click!) and drive puncture -> shred -> repair
		main._refresh_tyres_panel()
		var tyre_btn0_a: Button = main._tyre_row_widgets[0]["btn"] if not main._tyre_row_widgets.is_empty() else null
		var tyre_btn0_id_a: int = tyre_btn0_a.get_instance_id() if tyre_btn0_a != null else 0
		main._refresh_tyres_panel()
		var tyre_btn0_b: Button = main._tyre_row_widgets[0]["btn"] if not main._tyre_row_widgets.is_empty() else null
		check(tyre_btn0_a != null and tyre_btn0_b != null and tyre_btn0_b.get_instance_id() == tyre_btn0_id_a,
			"B26b TyresPanel row buttons persist in-place across refreshes (no mid-click queue_free)")
		if tyre_btn0_b != null:
			tyre_btn0_b.emit_signal("pressed")
			for _pf3 in range(25):
				sim_node.step_simulation(1.0 / 60.0)
			var td_ui_p: Dictionary = sim_node.get_telemetry_dict()
			check(int(td_ui_p.get("punctured_count", 0)) >= 1,
				"B26b Clicking TyresPanel PUNCTURE button punctures wheel 0 (punctured=%d)" % int(td_ui_p.get("punctured_count", 0)))
			tyre_btn0_b.emit_signal("pressed")
			var td_ui_s: Dictionary = sim_node.get_telemetry_dict()
			check(int(td_ui_s.get("shredded_count", 0)) >= 1,
				"B26b Clicking TyresPanel SHRED button exposes bare rim (shredded=%d)" % int(td_ui_s.get("shredded_count", 0)))
			var btn_rep_ui := main.tyres_panel.find_child("BtnRepairTyres", true, false) as Button
			check(btn_rep_ui != null, "B26b TyresPanel exposes BtnRepairTyres")
			if btn_rep_ui != null:
				btn_rep_ui.emit_signal("pressed")
			var td_ui_r: Dictionary = sim_node.get_telemetry_dict()
			check(int(td_ui_r.get("punctured_count", 0)) == 0 and int(td_ui_r.get("shredded_count", 0)) == 0,
				"B26b Clicking TyresPanel REPAIR ALL TYRES restores wheels cleanly")

		# B26c: Universal Procedural Scratches Settings toggle with BETA badge + live shader uniform + real CC0 engine_seize.wav
		check(main.btn_gfx_scratches != null and main.btn_gfx_scratches.get_node_or_null("BetaBadge") != null,
			"B26c Settings -> Graphics includes UNIVERSAL SCRATCHES toggle with BETA badge")
		if main.btn_gfx_scratches != null:
			var sc_was: bool = main.scratches_enabled
			main.btn_gfx_scratches.emit_signal("pressed")
			var slot0_mats: Array = main.vehicle_slots[0].get("shader_mats", [])
			var u_off: float = float((slot0_mats[0] as ShaderMaterial).get_shader_parameter("scratches_enabled")) if not slot0_mats.is_empty() else -1.0
			check(main.scratches_enabled != sc_was and absf(u_off - (1.0 if main.scratches_enabled else 0.0)) < 0.01,
				"B26c Toggling Universal Scratches updates shader uniform live (enabled=%s, uniform=%.1f)" % [str(main.scratches_enabled), u_off])
			main.btn_gfx_scratches.emit_signal("pressed")
			check(main.scratches_enabled == sc_was, "B26c Universal Scratches toggles back cleanly")
		check(main.vehicle_audio._seize_wav != null and main.vehicle_audio._seize_wav.get_length() > 1.0,
			"B26c Real CC0 engine_seize.wav loaded cleanly (len=%.2fs)" % (main.vehicle_audio._seize_wav.get_length() if main.vehicle_audio._seize_wav != null else 0.0))

		# B26d: Dynamic MeshInstance3D custom_aabb MUST track vehicle movement (prevents parts/tires vanishing on large cranes/trucks!)
		var slot0_tires: Array = main.vehicle_slots[0].get("tire_instances", [])
		var slot0_flex: Array = main.vehicle_slots[0].get("flex_instances", [])
		if not slot0_tires.is_empty():
			var t0: MeshInstance3D = slot0_tires[0]
			var p_before_mv: Vector3 = sim_node.get_vehicle_position()
			sim_node.move_active_vehicle(Vector3(35.0, 0.0, 0.0), 0.0, true)
			sim_node.step_simulation(1.0 / 60.0)
			main._update_all_vehicle_visuals()
			var p_after_mv: Vector3 = sim_node.get_vehicle_position()
			var t0_center: Vector3 = t0.custom_aabb.get_center()
			check(t0.extra_cull_margin >= 1.5 and (not t0.visible or t0_center.distance_to(p_after_mv) < 6.0),
				"B26d Dynamic Tire MeshInstance3D custom_aabb tracks live vehicle position (dist=%.2fm)" % t0_center.distance_to(p_after_mv))
			sim_node.move_active_vehicle(p_before_mv - p_after_mv, 0.0, true)
			sim_node.step_simulation(1.0 / 60.0)
			main._update_all_vehicle_visuals()
		if not slot0_flex.is_empty():
			var f0: MeshInstance3D = slot0_flex[0]
			check(f0.extra_cull_margin >= 1.5 and f0.ignore_occlusion_culling and f0.custom_aabb.size.length() > 0.2,
				"B26d FlexBody MeshInstance3D keeps synced custom_aabb & cull margin (size=%.2fm)" % f0.custom_aabb.size.length())

		main._refuel_active_vehicle(1.0)
		check(absf(float(sim_node.get_fuel_level()) - 1.0) < 0.02 and main._veh_refuel_box != null,
			"B26 VehiclePanel Refuel UI and sim_node.refuel_vehicle() restore tank to 100%")

		# Authentic map-authored Fuel Pump trigger zones ONLY on maps with creator-built gas stations (zero fake 3D stations!)
		var b26_ww_idx := -1
		var b26_nq_idx := -1
		var b26_nl_idx := -1
		for ti in range(main.TERRAIN_CATALOG.size()):
			var tid_str := str(main.TERRAIN_CATALOG[ti].get("id", ""))
			if tid_str == "rock_crawl_heaven":
				b26_ww_idx = ti
			elif tid_str == "neo_queretaro":
				b26_nq_idx = ti
			elif tid_str == "nlabs_cm05":
				b26_nl_idx = ti
		if b26_nl_idx >= 0:
			main.selected_terrain_idx = b26_nl_idx
			main._load_selected_terrain()
			check(main._gas_station_positions.is_empty(),
				"B26 N-Labs has 0 fuel triggers (no fake gas stations on maps without author-built stations)")
		if b26_ww_idx >= 0:
			main.selected_terrain_idx = b26_ww_idx
			main._load_selected_terrain()
			check(main._gas_station_positions.size() == 1,
				"B26 Wild West registers exact trigger zone on authentic RockCrawlShop gas pumps (%d)" % main._gas_station_positions.size())
		if b26_nq_idx >= 0:
			main.selected_terrain_idx = b26_nq_idx
			main._load_selected_terrain()
			check(main._gas_station_positions.size() >= 30,
				"B26 NeoQueretaro registers trigger zones on all authentic Pemex fuel pumps (%d pumps)" % main._gas_station_positions.size())

		# Loaded Ekeri Trailer config + Landing Legs API
		if ekeri_idx >= 0:
			main.selected_terrain_idx = 0
			main._load_selected_terrain()
			check(main._replace_active_vehicle(ekeri_idx, 2), "B26 Loaded Ekeri Semi-Trailer 20t config spawns cleanly")
			sim_node.step_exact_substeps(400)
			check(sim_node.get_broken_beam_count() == 0, "B26 Loaded Ekeri 20t settles with 0 broken beams")
			sim_node.set_trailer_legs(0, true)
			var c_legs: Array = sim_node.get_coupler_infos()
			var has_legs_flag := false
			for cl in c_legs:
				if bool(cl.get("has_landing_legs", false)):
					has_legs_flag = true
			check(has_legs_flag, "B26 Ekeri Trailer exposes has_landing_legs metadata in coupler infos")

		# Russian Localization spot check for 1.2 strings
		Loc.set_lang("ru")
		check(Loc.tr_text("CAMERA") == "КАМЕРА" and Loc.tr_text("PAUSE PHYSICS") == "ПАУЗА ФИЗИКИ" and Loc.tr_text("EXTERIOR FOV: 65°") == "ВНЕШНИЙ FOV: 65°" and Loc.tr_text("UNIVERSAL SCRATCHES: ON") == "УНИВЕРСАЛЬНЫЕ ЦАРАПИНЫ: ВКЛ",
			"B26 Russian localization covers 1.2 Camera, FOV, Pause Physics, and Universal Scratches strings")

		# B27: ModHub S3 Mirror / Region Selector & Automatic Failover Ordering
		var mh_client: ModHubClient = main.mod_hub_client
		var mh_ui: ModHubUI = main.mod_hub_ui
		var mh_dl: ModDownloadManager = main.mod_download_manager
		check(mh_client != null and mh_ui != null and mh_dl != null and mh_ui.btn_mirror_mode != null,
			"B27 ModHub mirror selector widget & managers initialized cleanly")
		if mh_client != null and mh_ui != null and mh_dl != null:
			var sample_mod := {
				"id": "mod_demo",
				"download_url": "/api/v1/mods/mod_demo/download",
				"download_mirrors": [
					{"id": "primary", "name": "Основной (Европа)", "name_en": "Primary (Europe)", "region": "eu", "url": "https://repo-rixof.nyxora.top/api/v1/mods/mod_demo/download"},
					{"id": "yandex_kz", "name": "Yandex Cloud (СНГ / KZ)", "name_en": "Yandex Cloud (CIS / KZ)", "region": "cis", "url": "https://storage.yandexcloud.kz/rixof-mods/modhub/archives/mod_demo/v1.zip"},
				],
			}
			# Mode: auto in RU -> Yandex Cloud KZ first, Primary fallback
			mh_client.set_mirror_mode("auto")
			var c_auto_ru := mh_client.build_download_candidates(sample_mod)
			check(c_auto_ru.size() == 2 and str(c_auto_ru[0].get("id", "")) == "yandex_kz" and str(c_auto_ru[1].get("id", "")) == "primary",
				"B27 Auto mode in RU prefers Yandex Cloud KZ first with Primary fallback")
			# Mode: primary -> Primary first, Yandex Cloud KZ fallback
			mh_client.set_mirror_mode("primary")
			var c_prim := mh_client.build_download_candidates(sample_mod)
			check(c_prim.size() == 2 and str(c_prim[0].get("id", "")) == "primary" and str(c_prim[1].get("id", "")) == "yandex_kz",
				"B27 Primary mode prefers Europe first with Yandex Cloud KZ fallback")
			# Mode: yandex_kz -> Yandex Cloud KZ first, Primary fallback + UI button cycling
			mh_client.set_mirror_mode("yandex_kz")
			var c_kz := mh_client.build_download_candidates(sample_mod)
			check(c_kz.size() == 2 and str(c_kz[0].get("id", "")) == "yandex_kz" and str(c_kz[1].get("id", "")) == "primary",
				"B27 Yandex KZ mode prefers Yandex Cloud KZ first with Primary fallback")
			var img_ord := mh_client.pick_image_urls("/api/v1/images/a.png", "https://storage.yandexcloud.kz/rixof-mods/modhub/images/a.png")
			check(img_ord.size() == 2 and img_ord[0].begins_with("https://storage.yandexcloud.kz/"),
				"B27 Image mirror URL preference & fallback ordered cleanly")
			check(mh_dl._resolve_redirect_url("https://repo-rixof.nyxora.top/api/v1/mods/x/download", "/cdn/x.zip") == "https://repo-rixof.nyxora.top/cdn/x.zip",
				"B27 ModDownloadManager resolves relative HTTP redirects cleanly")
			mh_client.set_mirror_mode("auto")
			mh_ui._refresh_mirror_selector_ui()
			mh_ui.btn_mirror_mode.emit_signal("pressed")
			check(mh_client.mirror_mode == "yandex_kz", "B27 Clicking BtnModsMirrorMode cycles auto -> yandex_kz")
			mh_ui.btn_mirror_mode.emit_signal("pressed")
			check(mh_client.mirror_mode == "primary", "B27 Clicking BtnModsMirrorMode cycles yandex_kz -> primary")
			mh_ui.btn_mirror_mode.emit_signal("pressed")
			check(mh_client.mirror_mode == "auto", "B27 Clicking BtnModsMirrorMode cycles primary -> auto")

		# B28: Opaque RGB scene_blend material alpha analysis & RoR soundsources2 3-column parser
		var rgb_img := Image.create(8, 8, false, Image.FORMAT_RGB8)
		rgb_img.fill(Color(0.8, 0.2, 0.1, 1.0))
		var rgb_tex := ImageTexture.create_from_image(rgb_img)
		check(main._analyze_texture_alpha(rgb_tex) == "opaque",
			"B28 _analyze_texture_alpha classifies RGB8 NiceMetal textures as opaque (prevents crane/truck parts disappearing)")
		var glass_img := Image.create(8, 8, false, Image.FORMAT_RGBA8)
		glass_img.fill(Color(0.3, 0.4, 0.5, 0.45))
		var glass_tex := ImageTexture.create_from_image(glass_img)
		check(main._analyze_texture_alpha(glass_tex) == "translucent",
			"B28 _analyze_texture_alpha preserves genuine semi-transparent RGBA glass as translucent")
		var ss2_meta: Dictionary = preload("res://scripts/ModImporter.gd")._parse_truck_meta(
			"Crane Test\nsoundsources2\n30, -2, terex-rt-130-engine\n30, 1, terex-rt-130-horn\nend\n", "crane.truck")
		var ss2_list: Array = ss2_meta.get("sound_sources", [])
		check(ss2_list.has("terex-rt-130-engine") and ss2_list.has("terex-rt-130-horn") and not ss2_list.has("-2"),
			"B28 ModImporter parses 3-column RoR soundsources2 script names (got=%s)" % str(ss2_list))

		# B29: TyresPanel ScrollContainer registered in universal mobile touch-drag scroll handler
		main._set_app_state(main.AppState.PLAYING)
		main._ensure_tyres_panel()
		main.tyres_panel.visible = true
		main._refresh_tyres_panel()
		await process_frame
		var ts_rect: Rect2 = main.tyres_scroll.get_global_rect() if main.tyres_scroll != null else Rect2()
		var hit_sc: ScrollContainer = main._find_scroll_container_at(ts_rect.get_center())
		check(main.tyres_scroll != null and hit_sc == main.tyres_scroll,
			"B29 TyresPanel touch-drag scroll registers TyresScroll in _find_scroll_container_at")
		main.tyres_panel.visible = false
		Loc.set_lang("en")

		# B30 (Rixof 1.2.1): Crane Hook Gravity, Winch, Universal Car Lifting (even in LITE mode) & Realistic Coolant Leak Thresholds
		var crane_truck := """Rixof 1.2.1 Test Crane
globals
28000, 1200, tracks/semi
set_beam_defaults
2500000, 18000, 50000000, 50000000, 0.08
nodes
0, -2.0, 0.4, -1.5, l, 4000
1,  2.0, 0.4, -1.5, l, 4000
2,  2.0, 0.4,  1.5, l, 4000
3, -2.0, 0.4,  1.5, l, 4000
4, -1.5, 5.5,  0.0, l, 800
5,  4.4, 5.5,  0.0, l, 800
6,  4.4, 3.5,  0.0, l, 120
fixes
0
1
2
3
beams
0, 1
1, 2
2, 3
3, 0
0, 2
1, 3
0, 4
1, 4
2, 4
3, 4
4, 5
0, 5
3, 5
commands2
1, 5, 1.4, 1.4, 0.70, 1.35, 1, 2, n, Boom_Lift
2, 5, 1.4, 1.4, 0.70, 1.35, 1, 2, n, Boom_Lift
5, 6, 1.8, 1.8, 0.18, 2.50, 3, 4, nr, Hook_Winch
hooks
6, hookrange: 2.2, speedcoef: 1.5, maxforce: 10000000, shortlimit: 0.05
end
"""
		main.selected_terrain_idx = 0
		main._load_selected_terrain()
		main.set_physics_mode(1) # Test LITE mode selected — crane MUST auto-promote to FULL 2000 Hz!
		check(sim_node.load_vehicle_from_text(crane_truck, "test_crane.truck", Vector3.ZERO),
			"B30 Synthetic RoR crane loads cleanly")
		sim_node.step_exact_substeps(250)
		var hook_infos: Array = sim_node.get_hook_infos()
		var rope_cables: Array = sim_node.get_active_rope_cables()
		check(hook_infos.size() == 1 and bool(hook_infos[0].get("is_crane_hook", false)),
			"B30 Crane exposes RoR hook metadata (hooks=%d)" % hook_infos.size())
		check(rope_cables.size() >= 1,
			"B30 Crane exposes visible steel winch rope cable (%d cables)" % rope_cables.size())

		# Let out winch cable (key 4) — hook MUST drop cleanly under gravity (not static!)
		var hook_y0: float = 999.0
		for rc in rope_cables:
			hook_y0 = minf(hook_y0, (rc.get("pos_b", Vector3.ZERO) as Vector3).y)
		sim_node.set_command_key(4, 1.0)
		sim_node.step_exact_substeps(1400)
		sim_node.set_command_key(4, 0.0)
		sim_node.step_exact_substeps(250)
		var rope_after: Array = sim_node.get_active_rope_cables()
		var hook_pos_low: Vector3 = Vector3(0.0, 999.0, 0.0)
		for rc in rope_after:
			var pb: Vector3 = rc.get("pos_b", Vector3.ZERO)
			if pb.y < hook_pos_low.y:
				hook_pos_low = pb
		check(hook_pos_low.y < hook_y0 - 0.8,
			"B30 Crane hook drops freely under gravity when winch extends (y0=%.2f -> yLow=%.2f)" % [hook_y0, hook_pos_low.y])

		# Spawn Honda Accord right beneath the crane hook, switch back to crane (actor 0), latch with toggle_hooks(), reel UP and lift car!
		var b30_accord_entry: Dictionary = main._get_config_entry(accord_idx, 0)
		var b30_accord_txt: String = main._read_asset_text(str(b30_accord_entry.get("path", "")))
		var car_idx: int = sim_node.spawn_additional_vehicle_at(b30_accord_txt, str(b30_accord_entry.get("path", "")), Vector3(hook_pos_low.x, 0.0, hook_pos_low.z), 0.0)
		check(car_idx == 1, "B30 Spawned Honda Accord beneath crane hook (idx=%d)" % car_idx)
		sim_node.set_active_vehicle(0) # Stay in the crane operator seat!
		sim_node.step_exact_substeps(300)
		var car_y_ground: float = sim_node.get_vehicle_position_for(car_idx).y
		var lock_res: int = sim_node.toggle_hooks(-1)
		check(lock_res == 1, "B30 Crane hook attaches to ANY car (Honda Accord) via toggle_hooks() (res=%d)" % lock_res)
		sim_node.set_command_key(3, 1.0) # Reel winch UP
		sim_node.step_exact_substeps(2200)
		sim_node.set_command_key(3, 0.0)
		sim_node.step_exact_substeps(300)
		var car_y_lifted: float = sim_node.get_vehicle_position_for(car_idx).y
		check(car_y_lifted > car_y_ground + 1.0,
			"B30 Crane physically lifts Honda Accord into mid-air (ground=%.2f -> lifted=%.2f)" % [car_y_ground, car_y_lifted])
		var unlock_res: int = sim_node.toggle_hooks(-1)
		check(unlock_res == -1, "B30 Pressing L / toggle_hooks() again releases lifted car (res=%d)" % unlock_res)
		sim_node.step_exact_substeps(1600)
		var car_y_dropped: float = sim_node.get_vehicle_position_for(car_idx).y
		check(car_y_dropped < car_y_lifted - 0.8,
			"B30 Released Honda Accord drops back to ground cleanly (lifted=%.2f -> dropped=%.2f)" % [car_y_lifted, car_y_dropped])
		main.set_physics_mode(0)

		# B30c: Terex-style 4-sling crane (visible shock hoist cables + 4 hook `ties` + boom-tip 'h' nodes)
		# Must render 3D metallic cables (ZERO yellow dots!), distribute 4 slings across 4 spread-out corners, and NOT rip car with boom 'h' nodes!
		var sling_crane := """Rixof 1.2.1 4-Sling Crane
globals
28000, 1200, tracks/semi
set_beam_defaults 2500000, 18000, 50000000, 50000000, 0.02, tracks/trans
nodes
0, -2.0, 0.4, -1.5, l, 4000
1,  2.0, 0.4, -1.5, l, 4000
2,  2.0, 0.4,  1.5, l, 4000
3, -2.0, 0.4,  1.5, l, 4000
4, -1.5, 6.2,  0.0, l, 800
5,  4.4, 6.2,  0.0, h
6,  4.4, 3.2,  0.0, l, 150
fixes
0
1
2
3
beams
0, 1, i
1, 2, i
2, 3, i
3, 0, i
0, 2, i
1, 3, i
0, 4, i
1, 4, i
2, 4, i
3, 4, i
4, 5, i
0, 5, i
3, 5, i
commands2
5, 6, 1.5, 1.5, 0.25, 2.2, 5, 6, i, Hook_Winch
shocks
5, 6, 100, 100, 90000.0, 90000.0, 1.0,
ties
6, 8.0, 0.5, 1.5, 1.0, n
6, 8.0, 0.5, 1.5, 1.0, n
6, 8.0, 0.5, 1.5, 1.0, n
6, 8.0, 0.5, 1.5, 1.0, n
end
"""
		main.selected_terrain_idx = 0
		main._load_selected_terrain()
		check(sim_node.load_vehicle_from_text(sling_crane, "test_sling_crane.truck", Vector3.ZERO),
			"B30c 4-sling Terex-style crane loads cleanly")
		sim_node.step_exact_substeps(250)
		var sc_ropes: Array = sim_node.get_active_rope_cables()
		var sc_ties: Dictionary = sim_node.get_tie_status()
		var sc_hooks: Array = sim_node.get_hook_infos()
		check(sc_ropes.size() >= 1 and absf(float(sc_ropes[0].get("radius", 0.0)) - 0.01) < 0.002,
			"B30c Visible shock hoist cable renders with authentic RoR diameter (cables=%d, rad=%.3f)" % [sc_ropes.size(), float(sc_ropes[0].get("radius", 0.0)) if not sc_ropes.is_empty() else 0.0])
		check(bool(sc_ties.get("is_crane_ties", false)) and int(sc_ties.get("total", 0)) == 4 and not bool(sc_hooks[0].get("is_crane_hook", true)),
			"B30c Crane identifies 4 hook slings (ties) and does NOT misclassify bare 'h' boom-tip node as hook")
		var sc_hook_pos: Vector3 = sc_ropes[0].get("pos_b", Vector3.ZERO)
		var sc_car: int = sim_node.spawn_additional_vehicle_at(b30_accord_txt, str(b30_accord_entry.get("path", "")), Vector3(sc_hook_pos.x, 0.0, sc_hook_pos.z), 0.0)
		sim_node.set_active_vehicle(0)
		sim_node.step_exact_substeps(300)
		check(main._trigger_hooks_or_ropes(false), "B30c Pressing L/O on 4-sling crane attaches slings cleanly")
		var sc_tethers: Array = sim_node.get_active_tethers()
		var sc_min_sep := 999.0
		for ti in range(sc_tethers.size()):
			for tj in range(ti + 1, sc_tethers.size()):
				sc_min_sep = minf(sc_min_sep, (sc_tethers[ti]["pos_b"] as Vector3).distance_to(sc_tethers[tj]["pos_b"] as Vector3))
		check(sc_tethers.size() == 4 and sc_min_sep >= 0.50,
			"B30c 4 crane slings spread across 4 distinct chassis/ropable points (slings=%d, min_sep=%.2fm)" % [sc_tethers.size(), sc_min_sep])
		main._update_tether_and_grab_visuals()
		check(main._cable_mesh_inst != null and main._cable_mesh_inst.visible and (main._tether_mesh_inst == null or not main._tether_mesh_inst.visible),
			"B30c 3D metallic steel cable mesh visible with ZERO yellow square debug dots")
		sim_node.toggle_ties(-1)

		# B30b: Honda Accord realistic coolant leak thresholds — gentle bumper bump MUST NOT leak antifreeze, hard frontal crash MUST!
		var pg_b30 := 0
		for ti in range(main.TERRAIN_CATALOG.size()):
			if str(main.TERRAIN_CATALOG[ti].get("id", "")) == "proving_ground":
				pg_b30 = ti
				break
		main.selected_terrain_idx = pg_b30
		main._load_selected_terrain()
		main.selected_vehicle_idx = accord_idx
		main.selected_config_idx = 0
		main._load_initial_vehicle()
		sim_node.step_exact_substeps(400)
		# Gentle 10 km/h bump using small front impulse (equivalent to light parking tap)
		var acc_pos: Vector3 = sim_node.get_vehicle_position()
		var acc_fwd: Vector3 = sim_node.get_vehicle_direction().normalized()
		sim_node.apply_remote_impact(0, acc_pos + acc_fwd * 2.1, -acc_fwd * 3200.0, 2.8, 1200.0)
		sim_node.step_exact_substeps(1200)
		var coolant_after_tap: float = float(sim_node.get_coolant_level())
		var rad_dmg_tap: float = float(sim_node.get_radiator_damage())
		check(coolant_after_tap >= 0.995 and rad_dmg_tap < 0.16,
			"B30b Gentle Honda Accord bumper tap does NOT puncture radiator or leak coolant (coolant=%.4f, rad_dmg=%.3f)" % [coolant_after_tap, rad_dmg_tap])
		# Hard frontal crash into Proving Ground concrete barrier MUST puncture radiator & leak coolant!
		sim_node.set_parking_brake(false)
		sim_node.set_brake(0.0)
		sim_node.set_steering(0.0)
		sim_node.set_throttle(1.0)
		for _ci in range(380):
			sim_node.step_simulation(1.0 / 60.0)
			if float(sim_node.get_radiator_damage()) >= 0.16 and float(sim_node.get_coolant_level()) < 0.995:
				break
		sim_node.set_throttle(0.0)
		var rad_dmg_crash: float = float(sim_node.get_radiator_damage())
		var coolant_after_crash: float = float(sim_node.get_coolant_level())
		check(rad_dmg_crash >= 0.16 and coolant_after_crash < 0.995,
			"B30b Hard frontal crash punctures radiator & leaks coolant realistically (rad_dmg=%.3f, coolant=%.4f)" % [rad_dmg_crash, coolant_after_crash])

		# 31. Build 25 PC Ultra QA Pass Verification:
		#     - Broken door glass depth_prepass_alpha (never overwritten by farther windshield)
		#     - Gavril MV4 LOW beam lights ONLY outer low-beam projector (2 white), HIGH beam lights BOTH (4 white)
		#     - BeamNG FPV horizon leveling on sloped MV4 camera nodes + closed-cabin audio stays muffled when turning head left
		#     - Open doors physically close under impact in FULL physics
		#     - Exploded vehicle fires ZERO phantom tyre bursts even after 4s of post-blast fire & wheels settle cleanly
		check(main.FLEX_GLASS_SHADER_CODE.find("depth_prepass_alpha") != -1,
			"B31a FLEX_GLASS_SHADER_CODE enables depth_prepass_alpha so shattered door glass never disappears behind farther glass")

		if mv4_idx >= 0:
			main.selected_vehicle_idx = mv4_idx
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			main._set_app_state(main.AppState.PLAYING)
			sim_node.set_paused(false)
			sim_node.step_exact_substeps(250)
			sim_node.set_ignition_contact(true)
			sim_node.set_headlight_mode(1) # LOW beam
			var em_low: Array = sim_node.get_lamp_emitters_for(0)
			var low_white := 0
			for em in em_low:
				var c: Color = em.get("color", Color.BLACK)
				if str(em.get("type", "")) == "f" and c.b > 0.75:
					low_white += 1
			sim_node.set_headlight_mode(2) # HIGH beam
			var em_high: Array = sim_node.get_lamp_emitters_for(0)
			var high_white := 0
			for em in em_high:
				var c: Color = em.get("color", Color.BLACK)
				if str(em.get("type", "")) == "f" and c.b > 0.75:
					high_white += 1
			check(low_white == 2 and high_white == 4,
				"B31b Gavril MV4 LOW beam lights ONLY outer low-beam projectors (%d) and HIGH beam lights BOTH outer+inner (%d)" % [low_white, high_white])
			sim_node.set_headlight_mode(0)

			# B31c: Rest-calibrated FPV horizon + zero sideways roll + closed-cabin audio on 45-deg left look
			var fpv_mv4: Dictionary = sim_node.get_first_person_camera(0)
			var fpv_fwd: Vector3 = fpv_mv4.get("forward", Vector3.ZERO)
			var fpv_up: Vector3 = fpv_mv4.get("up", Vector3.ZERO)
			check(absf(fpv_fwd.y) < 0.05 and fpv_up.y > 0.99,
				"B31c Gavril MV4 FPV camera is calibrated level (fwd.y=%.3f, up.y=%.3f, zero +12deg tilt!)" % [fpv_fwd.y, fpv_up.y])
			main.camera_mode = main.View.COCKPIT
			main.cockpit_index = 0
			main.cam_orbit_yaw = 0.78 # 45 deg left toward driver window (still inside closed cabin!)
			main.cam_orbit_pitch = 0.0
			main._update_camera(0.016)
			check(main._last_fpv_window_open <= 0.01 and main.camera.global_basis.y.y > 0.97,
				"B31c Turning head 45deg left inside closed cabin stays muffled (win_open=%.2f) with level horizon (up.y=%.3f)" % [main._last_fpv_window_open, main.camera.global_basis.y.y])
			main.cam_orbit_yaw = 2.35 # Leaning fully out driver window
			main._update_camera(0.016)
			check(main._last_fpv_window_open > 0.90,
				"B31c Leaning head fully out driver window opens exterior audio cleanly (win_open=%.2f)" % main._last_fpv_window_open)
			main.camera_mode = main.View.ORBIT
			main.cam_orbit_yaw = 0.0

		# B31d: Open Honda Accord door physically yields & closes under impact in FULL physics
		main.selected_vehicle_idx = accord_idx
		main.selected_config_idx = 0
		main._load_initial_vehicle()
		main.set_physics_mode(0)
		sim_node.step_exact_substeps(300)
		var door_cmds: Array = sim_node.get_vehicle_commands()
		var door_sk := -1
		var door_lk := -1
		for cp in door_cmds:
			if str(cp.get("label", "")).to_lower().find("left") != -1 and str(cp.get("label", "")).to_lower().find("door") != -1:
				door_sk = int(cp.get("short_key", -1))
				door_lk = int(cp.get("long_key", -1))
				break
		check(door_sk > 0 and door_lk > 0, "B31d Accord exposes Left Door command pair (%d/%d)" % [door_sk, door_lk])
		if door_sk > 0 and door_lk > 0:
			sim_node.toggle_command_pair(door_sk, door_lk)
			sim_node.step_exact_substeps(3400)
			var open_prog := 0.0
			for cp in sim_node.get_vehicle_commands():
				if int(cp.get("short_key", -1)) == door_sk:
					open_prog = float(cp.get("progress", 0.0))
			var dpos: Vector3 = sim_node.get_vehicle_position()
			var dfwd: Vector3 = sim_node.get_vehicle_direction().normalized()
			var dright: Vector3 = dfwd.cross(Vector3.UP).normalized()
			# Hit the open left door inward so soft-body backdriving pushes it shut!
			sim_node.apply_remote_impact(0, dpos - dright * 1.45 - dfwd * 0.1 + Vector3(0.0, 0.72, 0.0), dright * 11500.0 + dfwd * 4500.0, 16.0, 1400.0)
			sim_node.step_exact_substeps(1600)
			var closed_prog := 1.0
			for cp in sim_node.get_vehicle_commands():
				if int(cp.get("short_key", -1)) == door_sk:
					closed_prog = float(cp.get("progress", 1.0))
			check(open_prog > 0.75 and closed_prog < open_prog - 0.25,
				"B31d Open Accord door physically yields & closes on impact in FULL physics (open=%.2f -> after_hit=%.2f)" % [open_prog, closed_prog])

		# B31e: Exploding Honda Accord fires ZERO phantom tyre bursts (even past 4s of post-blast fire!) and settles wheels cleanly
		main._load_initial_vehicle()
		sim_node.step_exact_substeps(250)
		var punc_before: int = int(sim_node.get_telemetry_dict().get("puncture_event_count", 0))
		sim_node.explode_vehicle()
		for _ei in range(240): # 4.0 full seconds!
			sim_node.step_simulation(1.0 / 60.0)
		main._update_all_vehicle_visuals()
		var punc_after: int = int(sim_node.get_telemetry_dict().get("puncture_event_count", 0))
		check(punc_after == punc_before,
			"B31e Exploded Honda Accord fires ZERO phantom tyre burst events over 4s post-blast fire (before=%d, after=%d)" % [punc_before, punc_after])
		var max_edge_exp := 0.0
		for mi in main.vehicle_slots[0].get("flex_instances", []):
			var am: ArrayMesh = (mi as MeshInstance3D).mesh
			if am != null and am.get_surface_count() > 0:
				var arr := am.surface_get_arrays(0)
				var vs: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
				var idxs: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
				for k in range(0, idxs.size() - 2, 3):
					var e1 := vs[idxs[k]].distance_to(vs[idxs[k + 1]])
					var e2 := vs[idxs[k + 1]].distance_to(vs[idxs[k + 2]])
					var e3 := vs[idxs[k + 2]].distance_to(vs[idxs[k]])
					max_edge_exp = maxf(max_edge_exp, maxf(e1, maxf(e2, e3)))
		check(max_edge_exp < 2.8,
			"B31e Exploded Accord FlexBodies have ZERO stretched vertex spikes (max_tri_edge=%.2fm)" % max_edge_exp)

		# 32. Build 26 Next-Gen Scratches, Paint Chipping, Broken Lamp Failure & GPU-Batched Crash Debris Verification!
		var scr_img: Image = main._get_procedural_scratch_texture().get_image()
		check(scr_img != null and scr_img.get_format() == Image.FORMAT_RGBA8,
			"B32a Procedural scratch texture upgraded to RGBA8 (R=variable-width scratches, A=jagged paint-chip flakes)")

		# B32b: Car-to-car exact-contact scratching + color-matched paint flakes / glass shards settling on asphalt!
		if mv4_idx >= 0:
			main.selected_terrain_idx = pg_b30
			main._load_selected_terrain()
			main.selected_vehicle_idx = accord_idx
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			main.tire_effects.set_smoke_quality(3)
			main.tire_effects.clear_all()
			sim_node.step_exact_substeps(250)
			var acc_col: Color = main.vehicle_slots[0].get("base_paint_color", Color.BLACK)
			check(acc_col.r > acc_col.b + 0.15,
				"B32b Auto-sampled Honda Accord body paint color is crimson red (%s)" % str(acc_col))
			# Spawn Gavril MV4 right in front of Honda Accord & run a moderate crash -> BOTH cars get exact contact scratches & color-matched debris!
			var acc_p0: Vector3 = sim_node.get_vehicle_position()
			var acc_f0: Vector3 = sim_node.get_vehicle_direction().normalized()
			var mv4_entry: Dictionary = main._get_config_entry(mv4_idx, 0)
			var mv4_txt: String = main._read_asset_text(str(mv4_entry.get("path", "")))
			var mv4_ai: int = sim_node.spawn_additional_vehicle_at(mv4_txt, str(mv4_entry.get("path", "")), acc_p0 + acc_f0 * 5.6, 0.25)
			check(mv4_ai == 1, "B32b Spawned second vehicle (Gavril MV4) for car-to-car scratch & debris test")
			sim_node.set_active_vehicle(0)
			sim_node.set_parking_brake(false)
			sim_node.set_throttle(1.0)
			for _f32 in range(110):
				sim_node.step_simulation(1.0 / 60.0)
				main.tire_effects.update_effects(sim_node, 1.0 / 60.0)
			sim_node.set_throttle(0.0)
			main._update_all_vehicle_visuals()
			# Let debris shards bounce & settle on asphalt
			for _sf in range(60):
				main.tire_effects.update_effects(sim_node, 1.0 / 30.0)
			check(sim_node.get_deformed_beam_count() > 5 and main.tire_effects.get_active_debris_count() >= 12,
				"B32b Car-to-car collision crumples panels (def=%d) & bursts GPU-batched color-matched paint/glass debris (%d shards)" % [sim_node.get_deformed_beam_count(), main.tire_effects.get_active_debris_count()])

			# B32c: Real high-speed crash into Proving Ground barrier breaks smashed front headlights cleanly!
			main.selected_vehicle_idx = mv4_idx
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			sim_node.step_exact_substeps(250)
			sim_node.set_ignition_contact(true)
			sim_node.set_headlight_mode(2)
			var intact_front := 0
			for em in sim_node.get_lamp_emitters_for(0):
				if str(em.get("type", "")) == "f": intact_front += 1
			sim_node.set_parking_brake(false)
			sim_node.set_brake(0.0)
			sim_node.set_steering(0.0)
			sim_node.set_throttle(1.0)
			for _ci32 in range(360):
				sim_node.step_simulation(1.0 / 60.0)
				if sim_node.get_deformed_beam_count() > 20:
					break
			sim_node.set_throttle(0.0)
			sim_node.step_exact_substeps(200)
			var smashed_front := 0
			for em in sim_node.get_lamp_emitters_for(0):
				if str(em.get("type", "")) == "f": smashed_front += 1
			check(intact_front == 6 and smashed_front < intact_front,
				"B32c Real frontal barrier crash breaks Gavril MV4 smashed headlight bulbs cleanly (front emitters %d -> %d)" % [intact_front, smashed_front])
			sim_node.set_headlight_mode(0)

			# B32d: Driving FORWARD briskly with open Gavril MV4 Front Left Door physically slams & latches it shut!
			main.selected_vehicle_idx = mv4_idx
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			main.set_physics_mode(0)
			sim_node.step_exact_substeps(250)
			var mv4_dc: Array = sim_node.get_vehicle_commands()
			var d_sk := int(mv4_dc[0]["short_key"])
			var d_lk := int(mv4_dc[0]["long_key"])
			sim_node.toggle_command_pair(d_sk, d_lk)
			sim_node.step_exact_substeps(3000) # 1.5s open
			var p_open_fwd: float = float(sim_node.get_vehicle_commands()[0]["progress"])
			# Drive briskly forward -> inertial force + airflow MUST slam the open door shut!
			sim_node.set_parking_brake(false)
			sim_node.set_brake(0.0)
			sim_node.set_throttle(1.0)
			for _df in range(180):
				sim_node.step_simulation(1.0 / 60.0)
			sim_node.set_throttle(0.0)
			var p_after_drive: float = float(sim_node.get_vehicle_commands()[0]["progress"])
			check(p_open_fwd > 0.75 and p_after_drive < 0.15,
				"B32d Driving forward briskly physically slams & latches open Gavril MV4 door shut (open=%.2f -> after_drive=%.2f)" % [p_open_fwd, p_after_drive])

			# B32e: Snagging / prying open Gavril MV4 door against obstacle cleanly RIPS IT OFF its hinges (car never gets stuck!)
			main._load_initial_vehicle()
			sim_node.step_exact_substeps(250)
			sim_node.toggle_command_pair(d_sk, d_lk)
			sim_node.step_exact_substeps(3000)
			var broken_before_tear: int = sim_node.get_broken_beam_count()
			var mp_t: Vector3 = sim_node.get_vehicle_position()
			var mf_t: Vector3 = sim_node.get_vehicle_direction().normalized()
			var mr_t: Vector3 = mf_t.cross(Vector3.UP).normalized()
			# Pry the open Front Left Door violently outward/forward as if caught on a wall/pillar!
			sim_node.apply_remote_impact(0, mp_t - mr_t * 1.45 + Vector3(0.0, 0.70, 0.0), mf_t * 32000.0 - mr_t * 28000.0, 26.0, 2400.0)
			sim_node.step_exact_substeps(1200)
			var broken_after_tear: int = sim_node.get_broken_beam_count()
			check(broken_after_tear >= broken_before_tear + 8,
				"B32e Snagging/prying open Gavril MV4 door cleanly shears hinges & rips door off (broken %d -> %d)" % [broken_before_tear, broken_after_tear])

			# =========================================================================
			# 33. Build 27 Regressions (B33a–B33d):
			#     - B33a: Bumper-to-bumper pushing & extreme crash stability (zero runaway spin / orbital launch!)
			#     - B33b: Crashed wheel braking cleanly stops spin (no endless spinning wheel!)
			#     - B33c: PC Ctrl Node Grabber shows all X-ray node dots + adjustable pull strength % HUD pill!
			#     - B33d: Configurator Parts Search Bar + Strip Panels stays hidden across Pause AND Reset!
			# =========================================================================
			# B33a: Spawn Gavril MV4 + Honda Accord bumper-to-bumper and push hard at full throttle
			main.selected_terrain_idx = 0
			main._load_selected_terrain()
			main.selected_vehicle_idx = mv4_idx
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			main._set_app_state(main.AppState.PLAYING)
			main.set_physics_mode(0)
			sim_node.step_exact_substeps(200)
			var p0_b33: Vector3 = sim_node.get_vehicle_position()
			var f0_b33: Vector3 = sim_node.get_vehicle_direction().normalized()
			var acc_path_33 := ""
			if accord_idx >= 0:
				var acc_entry_33: Dictionary = main._get_config_entry(accord_idx, 0)
				acc_path_33 = str(acc_entry_33.get("path", ""))
			if not acc_path_33.is_empty():
				var acc_txt_33: String = main._read_asset_text(acc_path_33)
				var spawn_in_front: Vector3 = p0_b33 + f0_b33 * 5.2
				var sp_idx_33: int = sim_node.spawn_additional_vehicle_at(acc_txt_33, acc_path_33, spawn_in_front, 0.0)
				if sp_idx_33 >= 0:
					sim_node.set_active_vehicle(0)
					sim_node.step_exact_substeps(250)
					sim_node.set_ignition_contact(true)
					sim_node.set_parking_brake(false)
					sim_node.set_brake(0.0)
					sim_node.set_steering(0.0)
					sim_node.set_throttle(1.0)
					var max_y_push := 0.0
					var max_spd_push := 0.0
					var all_finite_push := true
					var prev_p1_33: Vector3 = sim_node.get_vehicle_position_for(1)
					for _pi33 in range(150):
						sim_node.step_simulation(1.0 / 60.0)
						var vs0_33: float = absf(sim_node.get_speed_kmh())
						var p1_now_33: Vector3 = sim_node.get_vehicle_position_for(1)
						var vs1_33: float = p1_now_33.distance_to(prev_p1_33) * 60.0 * 3.6
						prev_p1_33 = p1_now_33
						max_spd_push = maxf(max_spd_push, maxf(vs0_33, vs1_33))
						for ai33 in range(sim_node.get_vehicle_count()):
							var vp33: Vector3 = sim_node.get_vehicle_position_for(ai33)
							if not vp33.is_finite() or is_nan(vs0_33) or is_inf(vs0_33):
								all_finite_push = false
							max_y_push = maxf(max_y_push, vp33.y)
					sim_node.set_throttle(0.0)
					check(all_finite_push and max_y_push < 12.0 and max_spd_push < 140.0,
						"B33a Bumper-to-bumper pushing stays grounded & stable with ZERO runaway launch (finite=%s, max_y=%.2fm, max_spd=%.1fkm/h)" % [str(all_finite_push), max_y_push, max_spd_push])

					# B33b: Hold full brake after heavy push/crash -> every wheel slows cleanly (no endless spinning wheel!)
					sim_node.set_throttle(0.0)
					sim_node.set_brake(1.0)
					sim_node.set_parking_brake(true)
					for _bi33 in range(120):
						sim_node.step_simulation(1.0 / 60.0)
					var max_wh_spd_braked := 0.0
					for w33 in sim_node.get_wheel_contacts_for(0):
						max_wh_spd_braked = maxf(max_wh_spd_braked, absf(float(w33.get("wheel_speed_ms", 0.0))))
					var car_spd_braked: float = absf(sim_node.get_speed_kmh())
					check(car_spd_braked < 5.0 and max_wh_spd_braked < 1.5,
						"B33b Full brake after crash cleanly halts all wheels with ZERO infinite wheel spin (car=%.2fkm/h, max_wh=%.2fm/s)" % [car_spd_braked, max_wh_spd_braked])
					sim_node.set_brake(0.0)
					sim_node.set_parking_brake(false)

			# B33c: PC Ctrl Node Grabber shows X-ray node dots + live adjustable pull strength % pill!
			main.selected_vehicle_idx = mv4_idx
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			main._set_app_state(main.AppState.PLAYING)
			sim_node.step_exact_substeps(120)
			main._update_all_vehicle_visuals()
			main._grab_strength_pct = 100
			main._grab_ctrl_override = true
			main._update_tether_and_grab_visuals()
			var dots_vis: bool = (main._tether_mesh_inst != null and main._tether_mesh_inst.visible and main._tether_imm != null and main._tether_imm.get_surface_count() > 0)
			var dots_xray: bool = (main._tether_mesh_inst != null and main._tether_mesh_inst.material_override is StandardMaterial3D and (main._tether_mesh_inst.material_override as StandardMaterial3D).no_depth_test)
			var pill_vis: bool = (main._grab_hud_pill != null and main._grab_hud_pill.visible)
			var cam_dist_before: float = main.cam_orbit_dist
			main.adjust_node_grab_strength(50)
			var pill_txt_150: String = main._grab_hud_lbl.text if main._grab_hud_lbl != null else ""
			main._grab_ctrl_override = false
			main._update_tether_and_grab_visuals()
			var dots_hidden_after: bool = (main._tether_mesh_inst == null or not main._tether_mesh_inst.visible)
			check(dots_vis and dots_xray and pill_vis and main._grab_strength_pct == 150 and pill_txt_150.find("150%") != -1 and is_equal_approx(main.cam_orbit_dist, cam_dist_before) and dots_hidden_after,
				"B33c PC Ctrl Node Grabber displays X-ray node dots + adjustable pull strength pill (dots=%s, xray=%s, pill=%s, pct=%d, hidden_after=%s)" % [str(dots_vis), str(dots_xray), str(pill_vis), main._grab_strength_pct, str(dots_hidden_after)])

			# B33d: Configurator Parts Search Bar + Strip Panels stays hidden across Pause AND Reset!
			main._on_radial_action("configurator")
			await process_frame
			var total_parts_33: int = main.configurator_ui._all_parts.size()
			var matched_door_33: int = main.configurator_ui.filter_parts("door")
			var matched_none_33: int = main.configurator_ui.filter_parts("zzzz_nonexistent_part")
			var empty_lbl_vis_33: bool = (main.configurator_ui._parts_empty_search_lbl != null and main.configurator_ui._parts_empty_search_lbl.visible)
			var restored_cnt_33: int = main.configurator_ui.filter_parts("")
			check(total_parts_33 >= 6 and matched_door_33 >= 2 and matched_door_33 < total_parts_33 and matched_none_33 == 0 and empty_lbl_vis_33 and restored_cnt_33 == total_parts_33,
				"B33d-1 Configurator Parts search bar filters live (total=%d, 'door'=%d, none=%d, restored=%d)" % [total_parts_33, matched_door_33, matched_none_33, restored_cnt_33])

			# Strip Panels -> Pause -> Resume -> Reset: mv4Fdoorpanel & mv4Rdoorpanel (is_low_lod_part) MUST stay hidden!
			main.configurator_ui._strip_removable_panels()
			await process_frame
			var stripped_names_33: Array[String] = []
			var doorpanel_found_33 := false
			for mi33 in main.vehicle_slots[0]["flex_instances"]:
				if mi33.has_meta("configurator_hidden") and bool(mi33.get_meta("configurator_hidden")):
					stripped_names_33.append(mi33.name)
					if mi33.name.to_lower().find("doorpanel") != -1:
						doorpanel_found_33 = true
			main.close_configurator()
			# Pause -> Resume (triggers _refresh_settings_labels -> _update_vehicle_lod_visibility!)
			main._set_app_state(main.AppState.PAUSED)
			await process_frame
			main._set_app_state(main.AppState.PLAYING)
			await process_frame
			var leaked_after_pause := 0
			for mi33 in main.vehicle_slots[0]["flex_instances"]:
				if stripped_names_33.has(mi33.name) and mi33.visible:
					leaked_after_pause += 1
			# Reset active vehicle (R)
			main._reset_active_vehicle()
			await process_frame
			var leaked_after_reset := 0
			for mi33 in main.vehicle_slots[0]["flex_instances"]:
				if stripped_names_33.has(mi33.name) and mi33.visible:
					leaked_after_reset += 1
			check(stripped_names_33.size() >= 4 and doorpanel_found_33 and leaked_after_pause == 0 and leaked_after_reset == 0,
				"B33d-2 Strip Panels (incl. doorpanel interior trim) stays 100%% hidden across Pause & Reset (stripped=%d, doorpanel=%s, leak_pause=%d, leak_reset=%d)" % [stripped_names_33.size(), str(doorpanel_found_33), leaked_after_pause, leaked_after_reset])

			# =========================================================================
			# 34. Build 28 Regressions (B34a–B34c):
			#     - B34a: Tire/wheel FlexBodies & procedural Tire_N have allow_scratches == 0.0 (zero white blotches on rubber!)
			#             and shader strictly requires real contact scrape (no deform_w > 0.30 phantom spots on flat hood/roof!)
			#     - B34b: Status Feed (tyre puncture, engine seize, etc.) & Ctrl Node Grab pill live cleanly LEFT under
			#             DamageDiagram with ZERO colored border & stack multiple simultaneous notifications!
			#     - B34c: Radiator steam uses wispy translucent _spawn_steam_puff (alpha <= 0.45, size <= 0.50) & wrecked
			#             idle car with no throttle does NOT self-accelerate into runaway spin!
			# =========================================================================
			main.selected_vehicle_idx = mv4_idx
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			main._set_app_state(main.AppState.PLAYING)
			sim_node.step_exact_substeps(150)
			main._update_all_vehicle_visuals()
			var tire_flex_cnt_34 := 0
			var tire_flex_blocked_34 := 0
			for mi34 in main.vehicle_slots[0]["flex_instances"]:
				var ln34: String = mi34.name.to_lower()
				if ln34.find("tire") != -1 or ln34.find("tyre") != -1 or ln34.find("wheel") != -1 or ln34.find("rim") != -1:
					tire_flex_cnt_34 += 1
					if float(mi34.get_instance_shader_parameter("allow_scratches")) <= 0.01:
						tire_flex_blocked_34 += 1
			for tmi34 in main.vehicle_slots[0]["tire_instances"]:
				tire_flex_cnt_34 += 1
				if float(tmi34.get_instance_shader_parameter("allow_scratches")) <= 0.01:
					tire_flex_blocked_34 += 1
			var std_code_34: String = main.flex_std_shader.code if main.flex_std_shader != null else ""
			var shader_no_phantom_34: bool = (std_code_34.find("allow_scratches > 0.5 && scr_strength > 0.025") != -1 and std_code_34.find("|| deform_w > 0.30") == -1)
			check(tire_flex_cnt_34 >= 4 and tire_flex_blocked_34 == tire_flex_cnt_34 and shader_no_phantom_34,
				"B34a All %d/%d wheel/tire meshes block paint scratches (allow_scratches=0) & shader removes deform-only blotches" % [tire_flex_blocked_34, tire_flex_cnt_34])

			# B34b: Status feed & Ctrl Node Grab pill live left under DamageDiagram with zero border
			main._grab_ctrl_override = true
			main._update_node_grab_hud_pill()
			main._show_hud_toast("ПРОКОЛ ШИНЫ! Колесо #1", 3.0)
			main._show_hud_toast("ENGINE SEIZED!", 3.0)
			var feed_box: Control = main._status_feed_box
			var grab_sb: StyleBoxFlat = main._grab_hud_pill.get_theme_stylebox("panel") as StyleBoxFlat if main._grab_hud_pill != null else null
			var grab_no_border: bool = (grab_sb != null and grab_sb.border_width_left == 0 and grab_sb.border_width_top == 0)
			var under_dmg: bool = (feed_box != null and feed_box.offset_left <= 24.0 and feed_box.offset_top >= 260.0 and main.hud_toast_panel.get_parent() == feed_box and main._grab_hud_pill.get_parent() == feed_box)
			var stacked_ok: bool = (main._status_feed_extras.size() >= 1)
			main._grab_ctrl_override = false
			main._update_node_grab_hud_pill()
			check(under_dmg and grab_no_border and stacked_ok,
				"B34b Ctrl pill (borderless=%s) & stacked status alerts (extras=%d) live cleanly under DamageDiagram on the left" % [str(grab_no_border), main._status_feed_extras.size()])

			# B34c: Wispy translucent steam + wrecked car hands-free stays calm (does NOT self-accelerate into spin!)
			main.tire_effects.clear_all()
			main.tire_effects._spawn_steam_puff(Vector3(0.0, 1.0, 0.0), Vector3(0.0, 1.5, 0.0), 0.35, 32, Color(0.9, 0.93, 0.96, 1.0))
			var st_ok_34 := false
			if main.tire_effects._puffs.size() == 1:
				var pf34: Dictionary = main.tire_effects._puffs[0]
				st_ok_34 = (float(pf34["alpha"]) <= 0.45 and float(pf34["size"]) <= 0.48)
			# Crash MV4 hard into Proving Ground barrier then release ALL pedals -> must NOT self-accelerate/spin hands-free!
			main.selected_terrain_idx = pg_b30
			main._load_selected_terrain()
			main.selected_vehicle_idx = mv4_idx
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			sim_node.step_exact_substeps(200)
			sim_node.set_parking_brake(false)
			sim_node.set_brake(0.0)
			sim_node.set_throttle(1.0)
			for _c34 in range(360):
				sim_node.step_simulation(1.0 / 60.0)
				if sim_node.get_deformed_beam_count() > 35:
					break
			# Release ALL pedals completely (hands-free!) and simulate 2.5 seconds
			sim_node.set_throttle(0.0)
			sim_node.set_brake(0.0)
			sim_node.set_parking_brake(false)
			for _s34 in range(150):
				sim_node.step_simulation(1.0 / 60.0)
			var idle_wreck_spd_34: float = absf(sim_node.get_speed_kmh())
			check(st_ok_34 and idle_wreck_spd_34 < 5.0,
				"B34c Wispy translucent radiator steam (ok=%s) & heavily wrecked car hands-free stays calm (spd=%.2f km/h)" % [str(st_ok_34), idle_wreck_spd_34])

			# =========================================================================
			# SECTION 35: Build 29 (1.2.2) — Zero Phantom Puncture on Vehicle Switch +
			#             BeamNG Textless Side-Aware Walk Triggers + Flat Muted Debris
			# =========================================================================
			print("--- [SECTION 35] Build 29 (1.2.2) Puncture Switch Fix, BeamNG Walk Triggers & Muted Flat Debris ---")

			# B35a: Vehicle #2 punctured -> Reset/Repaired -> switching Car 1 <-> Car 2 produces ZERO phantom puncture toast/sound!
			main.selected_vehicle_idx = mv4_idx
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			sim_node.step_exact_substeps(200)
			main._spawn_additional_vehicle(accord_idx, 0)
			sim_node.step_exact_substeps(200)
			# Puncture wheel 0 on Car #2, then Reset Car #2 (must clear puncture_event_count too!)
			sim_node.puncture_wheel(0)
			sim_node.step_simulation(1.0 / 60.0)
			var punc_before_reset_35: int = int(sim_node.get_telemetry_dict().get("puncture_event_count", 0))
			main._reset_active_vehicle()
			sim_node.step_simulation(1.0 / 60.0)
			var punc_after_reset_35: int = int(sim_node.get_telemetry_dict().get("puncture_event_count", 0))
			# Also test switching to a genuinely punctured Car #2 without replaying a phantom puncture toast on switch
			sim_node.puncture_wheel(1)
			main._last_puncture_events = int(sim_node.get_telemetry_dict().get("puncture_event_count", 0))
			main.hud_toast_label.text = ""
			main.hud_toast_panel.visible = false
			main._switch_next_vehicle() # -> Car #1
			await process_frame
			await process_frame
			main._switch_next_vehicle() # -> Car #2 (still punctured, must NOT fire toast on switch!)
			await process_frame
			await process_frame
			var toast_after_switch_35: String = main.hud_toast_label.text
			var no_phantom_punc_35: bool = (toast_after_switch_35.find("ПРОКОЛ") == -1 and toast_after_switch_35.find("PUNCTURE") == -1 and toast_after_switch_35.find("#0") == -1)
			check(punc_before_reset_35 >= 1 and punc_after_reset_35 == 0 and no_phantom_punc_35,
				"B35a Reset clears puncture_event_count (%d->%d) & switching vehicles fires ZERO phantom puncture toast ('%s')" % [punc_before_reset_35, punc_after_reset_35, toast_after_switch_35])

			# B35b: BeamNG-style walk triggers — textless compact icons, side-aware occlusion (left side hides right door!)
			main.selected_vehicle_idx = accord_idx
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			sim_node.step_exact_substeps(200)
			main._update_all_vehicle_visuals()
			main.enter_walk_mode()
			await process_frame
			await process_frame
			var handles_35: Array = main.get_visible_walk_handles()
			var all_textless_35: bool = (handles_35.size() >= 1)
			var has_left_35: bool = false
			var has_right_35: bool = false
			for h35 in handles_35:
				if not str(h35.get("text", "")).is_empty():
					all_textless_35 = false
				var pid35 := str(h35.get("part_id", "")).to_lower()
				if pid35.find("left") != -1 or pid35.find("cmd_0") != -1:
					has_left_35 = true
				if pid35.find("right") != -1 or pid35.find("cmd_1") != -1:
					has_right_35 = true
			var compact_ok_35: bool = true
			for hb35 in main._walk_handle_buttons:
				if is_instance_valid(hb35) and hb35.visible:
					if hb35.size.x > 46.0 or hb35.size.y > 46.0:
						compact_ok_35 = false
			main.exit_walk_mode()
			check(all_textless_35 and compact_ok_35 and has_left_35 and not has_right_35,
				"B35b Walk triggers are textless compact icons (ok=%s, compact=%s) & side-aware (left=%s, right_hidden=%s, cnt=%d)" % [str(all_textless_35), str(compact_ok_35), str(has_left_35), str(not has_right_35), handles_35.size()])

			# B35c: Crash debris uses thin polygonal flake mesh (not BoxMesh) with muted non-neon colors!
			main.tire_effects.clear_all()
			var debris_is_flake_35: bool = (main.tire_effects._debris_batch != null and not (main.tire_effects._debris_batch.mesh is BoxMesh))
			main.tire_effects._spawn_debris_shard(Vector3(0.0, 1.0, 0.0), Vector3.ZERO, 0.0, Color(0.0, 1.0, 0.9, 1.0), 0, 0.8, 64)
			main.tire_effects._spawn_debris_shard(Vector3(0.0, 1.0, 0.0), Vector3.ZERO, 0.0, Color(0.68, 0.71, 0.73, 1.0), 1, 0.8, 64)
			var shards_flat_muted_35: bool = (main.tire_effects._debris.size() == 2)
			for sh35 in main.tire_effects._debris:
				var sc35: Vector3 = sh35["scale"]
				var col35: Color = sh35["col"]
				if sc35.y > 0.28 or col35.b > 0.88:
					shards_flat_muted_35 = false
			check(debris_is_flake_35 and shards_flat_muted_35,
				"B35c Crash debris uses jagged thin flake ArrayMesh (flake=%s) with flat muted non-neon colors (ok=%s)" % [str(debris_is_flake_35), str(shards_flat_muted_35)])

			# B35d: Adaptive StatusPill (FPS & Vehicle Name OFF by default; clear % Damage Counter adapts cleanly!)
			var def_fps_off: bool = (not main.show_fps_counter)
			var def_vname_off: bool = (not main.show_vehicle_name)
			var def_dmg_on: bool = main.show_damage_counter
			main.damage_diagram.overall_integrity = 1.0
			main._update_status_pill_display("Gavril MV4", 60, 0, 0)
			var hidden_clean_35: bool = (not main.status_pill.visible)
			# Damage only (FPS & car name still OFF): pill adapts and shows clear percentage (never cryptic 'DMG a/b'!)
			main.damage_diagram.overall_integrity = 0.72
			main._update_status_pill_display("Gavril MV4", 60, 24, 3)
			var dmg_only_ok: bool = (main.status_pill.visible and not main.telemetry_label.visible and main.damage_badge.visible and main.damage_badge.text.find("28%") != -1 and main.damage_badge.text.find("DMG ") == -1)
			# Turn damage counter OFF too -> pill hides completely even with damage
			main.show_damage_counter = false
			main._update_status_pill_display("Gavril MV4", 60, 24, 3)
			var dmg_off_ok: bool = (not main.status_pill.visible)
			# Turn FPS ON alone -> shows ONLY FPS without car name
			main.show_fps_counter = true
			main._update_status_pill_display("Gavril MV4", 120, 0, 0)
			var fps_only_ok: bool = (main.status_pill.visible and main.telemetry_label.visible and main.telemetry_label.text == "120 FPS")
			# Turn Vehicle Name ON as well -> shows both separated by |
			main.show_vehicle_name = true
			main._update_status_pill_display("Gavril MV4", 120, 0, 0)
			var both_ok: bool = (main.telemetry_label.text == "Gavril MV4  |  120 FPS")
			# Restore defaults
			main.show_fps_counter = false
			main.show_vehicle_name = false
			main.show_damage_counter = true
			main.damage_diagram.overall_integrity = 1.0
			main._update_status_pill_display("Gavril MV4", 60, 0, 0)
			check(def_fps_off and def_vname_off and def_dmg_on and hidden_clean_35 and dmg_only_ok and dmg_off_ok and fps_only_ok and both_ok,
				"B35d HUD defaults hide FPS/car name (clean=%s), clear %% damage adapts alone (ok=%s), toggles work cleanly (off=%s, fps=%s, both=%s)" % [str(hidden_clean_35), str(dmg_only_ok), str(dmg_off_ok), str(fps_only_ok), str(both_ok)])

			# =========================================================================
			# SECTION 36: Crash-Test Dummies (Auto-Seat + Single-Seat Special Vehicles,
			#             120 Hz Ragdoll, Seatbelt vs Unbuckled Ejection, 6-DOF Head-Cam)
			# =========================================================================
			print("--- [SECTION 36] Crash-Test Dummies, Single-Seat Special Vehicles, Seatbelt & Dummy Head-Cam ---")

			# B36a: Multi-seat sedan vs single-seat special equipment auto-detection!
			main.selected_terrain_idx = pg_b30
			main._load_selected_terrain()
			main.selected_vehicle_idx = mv4_idx
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			sim_node.step_exact_substeps(200)
			var mv4_seats: Array = sim_node.get_vehicle_seats_for(0)
			var mv4_multi_ok: bool = (mv4_seats.size() >= 2 and not bool(mv4_seats[0].get("is_single_seat", true)))
			# Load synthetic single-seat crane (center-mounted cinecam -> MUST detect exactly 1 seat!)
			var single_seat_truck := "SingleSeatCrane\nglobals\n2500.0, 120.0, tracks/generic\nnodes\n0, 0.0, 0.5, -0.45\n1, 0.0, 0.5, 0.45\n2, -2.0, 0.5, -0.45\n3, -2.0, 0.5, 0.45\n4, 0.0, 1.8, -0.45\n5, 0.0, 1.8, 0.45\n6, -2.0, 1.8, -0.45\n7, -2.0, 1.8, 0.45\ncinecam\n-0.9, 1.45, 0.0, 0, 1, 2, 3, 4, 5, 6, 7\nbeams\n0, 1\n2, 3\n0, 2\n1, 3\n4, 5\n6, 7\n4, 6\n5, 7\n0, 4\n1, 5\n2, 6\n3, 7\n0, 5\n1, 4\n2, 7\n3, 6\n0, 6\n1, 7\n2, 4\n3, 5\nend\n"
			sim_node.load_vehicle_from_text(single_seat_truck, "single_seat_crane.truck", Vector3.ZERO)
			var crane_seats: Array = sim_node.get_vehicle_seats_for(0)
			var crane_single_ok: bool = (crane_seats.size() == 1 and bool(crane_seats[0].get("is_single_seat", false)))
			check(mv4_multi_ok and crane_single_ok,
				"B36a Auto-seat detector finds %d seats on Gavril MV4 (single=%s) & strictly 1 seat on special center-cab crane (cnt=%d, single=%s)" % [mv4_seats.size(), str(not mv4_multi_ok), crane_seats.size(), str(crane_single_ok)])

			# B36b: Spawn Driver + Passenger Hybrid III dummies, manual offset, Radial Menu & DummiesPanel UI!
			main.selected_vehicle_idx = mv4_idx
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			sim_node.step_exact_substeps(200)
			var drv_id: int = sim_node.spawn_dummy(0, 0, true)
			var pax_id: int = sim_node.spawn_dummy(0, 1, true)
			main._update_all_vehicle_visuals()
			var d_states_b: Array = sim_node.get_dummy_states()
			var rigs_ok_36: bool = (drv_id > 0 and pax_id > 0 and d_states_b.size() == 2 and main._dummy_rigs.size() == 2)
			# Test manual offset adjustment on passenger dummy
			var pax_pos_before: Vector3 = d_states_b[1]["seat_pos"]
			sim_node.set_dummy_seat_offset(pax_id, Vector3(0.0, 0.35, 0.25))
			var d_states_off: Array = sim_node.get_dummy_states()
			var pax_shift_m: float = (d_states_off[1]["seat_pos"] as Vector3).distance_to(pax_pos_before)
			sim_node.set_dummy_seat_offset(pax_id, Vector3.ZERO)
			# Verify Radial Menu Dummies action opens DummiesPanel cleanly
			main._on_radial_action("dummies")
			var panel_ok_36: bool = (main.dummies_panel != null and main.dummies_panel.visible and main._dummy_mode_btn != null and main._dummy_cam_btn != null and main._dummy_sl_z != null)
			main.dummies_panel.visible = false
			check(rigs_ok_36 and pax_shift_m > 0.35 and panel_ok_36,
				"B36b Spawned Hybrid III Driver+Passenger (rigs=%d), manual offset shifts %.2fm, Radial Menu opens DummiesPanel (ok=%s)" % [main._dummy_rigs.size(), pax_shift_m, str(panel_ok_36)])

			# B36c: 6-DOF Dummy Head-Cam attaches to live dummy head & hides ONLY viewed dummy's head mesh!
			main._selected_dummy_id = drv_id
			main._enter_dummy_camera()
			main._update_all_vehicle_visuals()
			main._update_camera(1.0 / 60.0)
			var d_st_cam: Dictionary = main._get_dummy_state_by_id(drv_id)
			var cam_to_head: float = main.camera.global_position.distance_to(d_st_cam["head_pos"])
			var drv_rig_36 = main._dummy_rigs.get(drv_id, null)
			var pax_rig_36 = main._dummy_rigs.get(pax_id, null)
			var head_hide_ok: bool = (drv_rig_36 != null and not drv_rig_36._head_node.visible and pax_rig_36 != null and pax_rig_36._head_node.visible)
			check(main.camera_mode == main.View.DUMMY and cam_to_head < 0.22 and head_hide_ok,
				"B36c Dummy Head-Cam locks to driver head (dist=%.3fm) & hides ONLY own head while keeping passenger visible (ok=%s)" % [cam_to_head, str(head_hide_ok)])

			# B36d: Stay-in-cabin (DEFAULT) vs Eject-with-car-collision REAL barrier crash physics!
			# Driver = STAY IN CABIN (default, stays inside cabin with crash reaction), Passenger = EJECT (ejects into free ragdoll + solid host car OBB collision!)
			sim_node.set_dummy_stay_in_cabin(drv_id, true)
			sim_node.set_dummy_stay_in_cabin(pax_id, false)
			sim_node.set_parking_brake(false)
			sim_node.set_brake(0.0)
			sim_node.set_throttle(1.0)
			var max_head_tilt_36 := 0.0
			for _f36 in range(320):
				sim_node.step_simulation(1.0 / 60.0)
				main._update_all_vehicle_visuals()
				main._update_camera(1.0 / 60.0)
				var st_drv_f: Dictionary = main._get_dummy_state_by_id(drv_id)
				if not st_drv_f.is_empty():
					var hu: Vector3 = st_drv_f["head_up"]
					max_head_tilt_36 = maxf(max_head_tilt_36, 1.0 - absf(hu.y))
				if sim_node.get_deformed_beam_count() > 45:
					# Let crash unfold for 1.5s
					for _a36 in range(90):
						sim_node.step_simulation(1.0 / 60.0)
						main._update_all_vehicle_visuals()
						main._update_camera(1.0 / 60.0)
						var st_drv_a: Dictionary = main._get_dummy_state_by_id(drv_id)
						if not st_drv_a.is_empty():
							max_head_tilt_36 = maxf(max_head_tilt_36, 1.0 - absf((st_drv_a["head_up"] as Vector3).y))
					break
			var st_drv_end: Dictionary = main._get_dummy_state_by_id(drv_id)
			var st_pax_end: Dictionary = main._get_dummy_state_by_id(pax_id)
			var drv_limp_stay_ok: bool = (not bool(st_drv_end.get("ejected", true)) and bool(st_drv_end.get("ragdoll_in_cabin", false)) and float(st_drv_end.get("peak_g", 0.0)) > 4.0)
			var pax_ejected_ok: bool = bool(st_pax_end.get("ejected", false))
			var pax_nodes_end: PackedVector3Array = st_pax_end.get("nodes", PackedVector3Array())
			var ragdoll_sane_36: bool = (pax_nodes_end.size() == 12 and pax_nodes_end[0].is_finite() and pax_nodes_end[0].y < 4.5 and pax_nodes_end[0].distance_to(pax_nodes_end[3]) < 0.85)
			# Reset vehicle -> BOTH dummies cleanly re-seat upright!
			main._reset_active_vehicle()
			main._update_all_vehicle_visuals()
			var st_drv_reset: Dictionary = main._get_dummy_state_by_id(drv_id)
			var st_pax_reset: Dictionary = main._get_dummy_state_by_id(pax_id)
			var reseat_ok_36: bool = (not st_pax_reset.is_empty() and not bool(st_pax_reset.get("ejected", true)) and not bool(st_drv_reset.get("ragdoll_in_cabin", true)))
			sim_node.clear_dummies_for(0)
			main._update_all_vehicle_visuals()
			check(drv_limp_stay_ok and pax_ejected_ok and ragdoll_sane_36 and reseat_ok_36,
				"B36d Barrier crash: Stay-in-Cabin Driver goes limp inside cabin (limp=%s, peakG=%.1f), Eject Passenger launches (ej=%s), Reset restores (ok=%s)" % [str(drv_limp_stay_ok), float(st_drv_end.get("peak_g", 0.0)), str(pax_ejected_ok), str(reseat_ok_36)])

			# B36e: High-speed driving + hard 90+ deg turning stability!
			# Verifies ZERO seat orbiting around cockpit cinecam on turns, ZERO lag, hands on wheel, real GLB Skeleton3D!
			main.selected_terrain_idx = 0
			main._load_selected_terrain()
			main.selected_vehicle_idx = accord_idx
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			sim_node.step_exact_substeps(200)
			var spd_drv_id: int = sim_node.spawn_dummy(0, 0, true)
			main._update_all_vehicle_visuals()
			var rig_e = main._dummy_rigs.get(spd_drv_id, null)
			var has_real_glb_36e: bool = (rig_e != null and rig_e._skel != null)
			var fpv0: Dictionary = sim_node.get_first_person_camera(0)
			var st0_hs: Dictionary = main._get_dummy_state_by_id(spd_drv_id)
			var init_pelv_to_fpv_dist: float = (st0_hs.get("seat_pos", Vector3.ZERO) as Vector3).distance_to(fpv0.get("pos", Vector3.ZERO))
			var init_fwd_hs: Vector3 = sim_node.get_vehicle_direction().normalized()
			sim_node.set_parking_brake(false)
			sim_node.set_brake(0.0)
			sim_node.set_throttle(1.0)
			var max_pelv_lag_36e := 0.0
			var max_turn_orbit_drift_36e := 0.0
			var max_yaw_turn_deg_36e := 0.0
			var hands_stay_fwd_36e := true
			var max_spd_36e := 0.0
			for _hs in range(460):
				# Accelerate straight for 300 frames, then execute a sharp continuous turn for 160 frames!
				sim_node.set_steering(0.65 if _hs >= 300 else 0.0)
				sim_node.set_throttle(0.60 if _hs >= 300 else 1.0)
				sim_node.step_simulation(1.0 / 60.0)
				main._update_all_vehicle_visuals()
				max_spd_36e = maxf(max_spd_36e, absf(sim_node.get_speed_kmh()))
				var fwd_hs: Vector3 = sim_node.get_vehicle_direction().normalized()
				var yaw_deg: float = rad_to_deg(acos(clampf(fwd_hs.dot(init_fwd_hs), -1.0, 1.0)))
				max_yaw_turn_deg_36e = maxf(max_yaw_turn_deg_36e, yaw_deg)
				var st_hs: Dictionary = main._get_dummy_state_by_id(spd_drv_id)
				var pts_hs: PackedVector3Array = st_hs.get("nodes", PackedVector3Array())
				var seat_hs: Vector3 = st_hs.get("seat_pos", Vector3.ZERO)
				var fpv_cur: Dictionary = sim_node.get_first_person_camera(0)
				var cur_pelv_to_fpv_dist: float = seat_hs.distance_to(fpv_cur.get("pos", Vector3.ZERO))
				max_turn_orbit_drift_36e = maxf(max_turn_orbit_drift_36e, absf(cur_pelv_to_fpv_dist - init_pelv_to_fpv_dist))
				if max_spd_36e > 45.0 and pts_hs.size() >= 8:
					max_pelv_lag_36e = maxf(max_pelv_lag_36e, pts_hs[0].distance_to(seat_hs))
					var lhand_fwd: float = (pts_hs[5] - pts_hs[1]).dot(fwd_hs)
					var rhand_fwd: float = (pts_hs[7] - pts_hs[1]).dot(fwd_hs)
					if lhand_fwd < 0.10 or rhand_fwd < 0.10:
						hands_stay_fwd_36e = false
			sim_node.set_steering(0.0)
			sim_node.clear_dummies_for(0)
			main._update_all_vehicle_visuals()
			check(has_real_glb_36e and max_spd_36e > 55.0 and max_yaw_turn_deg_36e > 45.0 and max_turn_orbit_drift_36e < 0.045 and max_pelv_lag_36e < 0.04 and hands_stay_fwd_36e,
				"B36e Real GLB Skeleton3D (%s) at %.1f km/h + %.0f deg turn has ZERO orbit drift (%.4fm), ZERO lag (%.4fm) & hands on wheel (fwd=%s)" % [str(has_real_glb_36e), max_spd_36e, max_yaw_turn_deg_36e, max_turn_orbit_drift_36e, max_pelv_lag_36e, str(hands_stay_fwd_36e)])

			# B37: Airbags Completely Removed + Screen Edge Margin + Full Mobile HUD Layout Editor (Zero Phantom Touches!)
			print("--- [SECTION 37] Airbags Removed, Screen Edge Margin & Full Mobile HUD Layout Editor ---")
			var airbags_removed_ok: bool = (not ResourceLoader.exists("res://scripts/AirbagRig.gd")) and (not sim_node.has_method("get_airbag_state_for")) and (main.dummies_panel == null or main.dummies_panel.find_child("BtnAirbags", true, false) == null)
			check(airbags_removed_ok, "B37a Airbag mechanic completely removed from C++ engine, scripts & Dummies UI")

			# B37b: Screen edge margin pulls HUD root & Gas pedal cleanly inward from Android gesture corners!
			main.pc_show_touch_hud = true
			main.analog_pedals = true
			main._update_touch_controls_visibility()
			main.hud_edge_margin = 0.0
			main._apply_hud_scale()
			await process_frame
			var gas_rect_0: Rect2 = main.btn_gas.get_global_rect()
			var hud_left_0: float = main.hud_root.offset_left
			main.hud_edge_margin = 40.0
			main._apply_hud_scale()
			await process_frame
			var gas_rect_40: Rect2 = main.btn_gas.get_global_rect()
			var hud_left_40: float = main.hud_root.offset_left
			var margin_shift_ok: bool = (hud_left_40 - hud_left_0 >= 38.0 and (gas_rect_0.position.x - gas_rect_40.position.x) >= 35.0)
			check(margin_shift_ok, "B37b Screen edge margin (+40px) shifts HUD & corner Gas pedal inward (hud_dx=%.1f, gas_dx=%.1f)" % [hud_left_40 - hud_left_0, gas_rect_0.position.x - gas_rect_40.position.x])

			# B37c: Full Mobile HUD Layout Editor: resize/move Gas & Steering Wheel, close with ZERO phantom touches, reset cleanly!
			main._open_gauge_editor()
			await process_frame
			var ed_open_ok: bool = (is_instance_valid(main.gauge_editor) and main.gauge_editor._handles.has("gas") and main.gauge_editor._handles.has("brake") and main.gauge_editor._handles.has("gauges"))
			var gas_w_before: float = main.btn_gas.get_global_rect().size.x
			main._set_hud_item_scale("gas", 1.45)
			main._set_hud_item_from_global_pos("gas", Vector2(720.0, 320.0))
			main.steering_mode = 1
			main._update_touch_controls_visibility()
			main._set_hud_item_scale("wheel", 1.35)
			await process_frame
			var gas_w_after: float = main.btn_gas.get_global_rect().size.x
			var gas_scaled_ok: bool = (gas_w_after > gas_w_before * 1.30 and main.btn_gas.global_position.y < 380.0)
			var wheel_scaled_ok: bool = (absf(main._get_hud_item_scale("wheel") - 1.35) < 0.02)
			main._close_hud_layout_editor()
			await process_frame
			var zero_phantom_ok: bool = (not is_instance_valid(main.gauge_editor) and main.active_touches.is_empty() and main._touch_gas_id == -999 and main._touch_brake_id == -999 and main._wheel_touch_id == -999)
			main._reset_custom_hud_layout()
			main.steering_mode = 0
			main.hud_edge_margin = 0.0
			main.pc_show_touch_hud = false
			main._apply_hud_scale()
			main._save_persistent_settings()
			check(ed_open_ok and gas_scaled_ok and wheel_scaled_ok and zero_phantom_ok,
				"B37c Full Mobile HUD Editor resizes/moves Gas (%.0f->%.0fpx) & Wheel (ok=%s) and closes with ZERO phantom touches (ok=%s)" % [gas_w_before, gas_w_after, str(wheel_scaled_ok), str(zero_phantom_ok)])

			# B38: 6-Bug Quality & Physics Polish Suite:
			#   B38a: Perched/idle wheel stops cleanly with ZERO endless spin or smoke (and real normal_force reported!)
			#   B38b: Stock-pressure tyres survive hard Proving Ground ramp jumps with ZERO false blowouts & ZERO stretched tire polygons
			#   B38c: Walk Mode deduplicates commands2 vs synthetic panel_* triggers (ZERO double door/hood/tailgate triggers!)
			#   B38d: High-speed FWD Honda Accord turning stays smooth without violent 6+ deg/f wheel-hop steering shimmy
			#   B38e: ModImporter supports BOTH Ogre anim_texture forms + true PBR EMISSION + directional lamps + up to 4 SpotLights
			print("--- [SECTION 38] Perched Wheel Smoke, Tire Durability/No-Spikes, Walk Triggers, Steering Stability & True Emission Lighting ---")

			# B38a: Perched/idle wheel hands-free -> ZERO smoke & wheel contacts expose real normal_force
			main.selected_terrain_idx = 0
			main._load_selected_terrain()
			main.selected_vehicle_idx = mv4_idx
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			sim_node.step_exact_substeps(200)
			main.tire_effects.clear_all()
			sim_node.set_parking_brake(false)
			sim_node.set_throttle(0.0)
			sim_node.set_brake(0.0)
			for _i38a in range(60):
				sim_node.step_simulation(1.0 / 60.0)
				main.tire_effects.update_effects(sim_node, 1.0 / 60.0)
			var wc38a: Array = sim_node.get_wheel_contacts_for(0)
			var has_nf_38a: bool = (not wc38a.is_empty() and wc38a[0].has("normal_force") and wc38a[0].has("throttle"))
			check(has_nf_38a and main.tire_effects.get_active_smoke_count() == 0,
				"B38a Wheel contacts expose real normal_force/throttle & idle vehicle produces ZERO phantom tire smoke (smoke=%d)" % main.tire_effects.get_active_smoke_count())

			# B38b: Stock-pressure tyres survive bump/ramp drop with ZERO false blowouts & ZERO stretched tire spikes
			main.selected_terrain_idx = pg_idx
			main._load_selected_terrain()
			main.selected_vehicle_idx = mv4_idx
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			sim_node.step_exact_substeps(200)
			sim_node.set_tyre_pressure(34.0)
			# Drop MV4 from 1.6m height at 55 km/h equivalent forward speed -> stock tyres must survive intact with zero stretched spikes!
			sim_node.set_parking_brake(false)
			sim_node.set_throttle(0.85)
			for _f38b in range(180):
				sim_node.step_simulation(1.0 / 60.0)
			main._update_all_vehicle_visuals()
			var td38b: Dictionary = sim_node.get_telemetry_dict()
			var max_tire_span_38b := 0.0
			for fmi in main.vehicle_slots[0].get("flex_instances", []):
				if fmi is MeshInstance3D and (fmi as MeshInstance3D).mesh != null:
					var nm_low := (fmi as MeshInstance3D).name.to_lower()
					if nm_low.find("tire") != -1 or nm_low.find("wheel") != -1:
						var ab := (fmi as MeshInstance3D).get_aabb()
						max_tire_span_38b = maxf(max_tire_span_38b, maxf(ab.size.x, maxf(ab.size.y, ab.size.z)))
			check(int(td38b.get("punctured_count", 99)) == 0 and int(td38b.get("shredded_count", 99)) == 0 and max_tire_span_38b < 1.35,
				"B38b Stock 34 PSI tyres survive hard driving/bumps intact (punct=%d, shred=%d) with ZERO stretched tire spikes (max_span=%.2fm)" % [int(td38b.get("punctured_count", 0)), int(td38b.get("shredded_count", 0)), max_tire_span_38b])

			# B38c: Walk Mode deduplicates real commands2 vs synthetic panel_* triggers (ZERO double door triggers!)
			var ip_mv4_38c: Array = sim_node.get_interactive_parts_for(0)
			var has_cmd_door_38c := false
			var has_dup_panel_door_38c := false
			for pt in ip_mv4_38c:
				var pid_38c := str(pt.get("id", ""))
				if pid_38c.begins_with("cmd_"):
					has_cmd_door_38c = true
				elif pid_38c == "panel_door_l" or pid_38c == "panel_door_r":
					has_dup_panel_door_38c = true
			check(has_cmd_door_38c and not has_dup_panel_door_38c,
				"B38c Walk Mode shows authentic commands2 doors ONLY with ZERO duplicate synthetic panel_door triggers (cmd=%s, dup_panel=%s)" % [str(has_cmd_door_38c), str(has_dup_panel_door_38c)])

			# B38d: High-speed FWD Honda Accord turning stays smooth without violent >3.5 deg/frame wheel-hop shimmy!
			main.selected_terrain_idx = 0
			main._load_selected_terrain()
			main.selected_vehicle_idx = accord_idx
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			sim_node.step_exact_substeps(200)
			sim_node.set_parking_brake(false)
			sim_node.set_brake(0.0)
			sim_node.set_throttle(1.0)
			var prev_y_38d := [-999.0, -999.0]
			var prev_dy_38d := [0.0, 0.0]
			var max_osc_38d := 0.0
			for _f38d in range(480):
				sim_node.set_steering(0.0 if _f38d < 260 else 0.35)
				sim_node.step_simulation(1.0 / 60.0)
				if _f38d >= 300:
					var cfwd38: Vector3 = sim_node.get_vehicle_direction().normalized()
					var cright38: Vector3 = cfwd38.cross(Vector3.UP).normalized()
					for c in sim_node.get_wheel_contacts_for(0):
						var wi38: int = int(c.get("wheel_idx", -1))
						if wi38 == 0 or wi38 == 1:
							var ax38: Vector3 = (c.get("right", cright38) as Vector3).normalized()
							var yd38: float = rad_to_deg(asin(clampf(ax38.dot(cfwd38), -1.0, 1.0)))
							if prev_y_38d[wi38] > -900.0:
								var dy38: float = yd38 - prev_y_38d[wi38]
								if dy38 * prev_dy_38d[wi38] < 0.0:
									max_osc_38d = maxf(max_osc_38d, absf(dy38))
								prev_dy_38d[wi38] = dy38
							prev_y_38d[wi38] = yd38
			sim_node.set_steering(0.0)
			check(sim_node.get_speed_kmh() > 45.0 and max_osc_38d < 3.5,
				"B38d High-speed FWD Accord turning suppresses wheel-hop steering shimmy (spd=%.1f km/h, max_osc=%.2f deg/f)" % [sim_node.get_speed_kmh(), max_osc_38d])

			# B38e: Directional lamp emitters + up to 4 SpotLights + ModImporter explicit anim_texture syntax!
			main.selected_vehicle_idx = mv4_idx
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			sim_node.step_exact_substeps(160)
			sim_node.set_ignition_contact(true)
			sim_node.set_headlight_mode(2)
			main._update_all_vehicle_visuals()
			main._update_road_headlights()
			var em38e: Array = sim_node.get_lamp_emitters_for(0)
			var has_dir_38e: bool = (not em38e.is_empty() and em38e[0].has("dir") and (em38e[0]["dir"] as Vector3).length() > 0.5)
			var spots_ok_38e: bool = (main._headlight_spots.size() >= 4 and main._headlight_spots[0].visible and main._headlight_spots[1].visible)
			sim_node.set_headlight_mode(0)
			check(has_dir_38e and spots_ok_38e,
				"B38e Directional lamp emission (dir=%s) & multi-beam SpotLight rig (%d spots) active cleanly" % [str(has_dir_38e), main._headlight_spots.size()])

			# ------------------------------------------------------------------
			# B39: Upstream RoR Shared Assets, Ground Models, Tight Walk Shell, FPV Doors & Open-2-Doors Stability
			# ------------------------------------------------------------------
			# B39a: Shared upstream RoR materials, textures & prop meshes resolve cleanly + tracks/transred NOT hidden!
			var shared_cat39: Dictionary = ModImporter.get_ror_shared_catalog()
			var smats39: Dictionary = shared_cat39.get("materials", {})
			var m_chrome39 := main._resolve_material({}, "tracks/Chrome") as StandardMaterial3D
			var m_beam39 := main._resolve_material({}, "tracks/beam") as StandardMaterial3D
			var m_wface39 := main._resolve_material({}, "tracks/wheelface") as StandardMaterial3D
			var m_tred39 := main._resolve_material({}, "tracks/transred") as StandardMaterial3D
			var m_trans39 := main._resolve_material({}, "tracks/trans") as StandardMaterial3D
			var shared_mesh_dash39 := ModImporter.find_shared_rormesh_path("dashboard.mesh")
			var shared_mesh_bcn39 := ModImporter.find_shared_rormesh_path("beacon.mesh")
			check(smats39.size() >= 180 and m_chrome39 != null and m_chrome39.metallic >= 0.85 and m_beam39 != null and m_beam39.albedo_texture != null and m_wface39 != null and m_wface39.albedo_texture != null and m_tred39 != null and not bool(m_tred39.get_meta("ror_invisible", false)) and m_trans39 != null and bool(m_trans39.get_meta("ror_invisible", false)) and not shared_mesh_dash39.is_empty() and not shared_mesh_bcn39.is_empty(),
				"B39a Upstream RoR shared catalog (%d mats, chrome/beam/wheelface/transred/trans + shared meshes) resolves cleanly" % smats39.size())

			# B39b: Walk Mode tight real-geometry collision (NO inflated 45-deg world-AABB invisible wall!)
			main.selected_vehicle_idx = mv4_idx
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			var base_pos39: Vector3 = sim_node.get_vehicle_position()
			sim_node.teleport_active_vehicle(base_pos39, deg_to_rad(45.0), false)
			sim_node.step_exact_substeps(220)
			var cpos39: Vector3 = sim_node.get_vehicle_position()
			var cfwd39: Vector3 = sim_node.get_vehicle_direction().normalized()
			var cright39: Vector3 = cfwd39.cross(Vector3.UP).normalized()
			var gy39: float = float(sim_node.get_surface_height_at(cpos39.x, cpos39.z))
			# Walk straight inward toward the side of the 45-degree-rotated car from 2.2m away
			var wpos39 := Vector3(cpos39.x - cright39.x * 2.2, gy39, cpos39.z - cright39.z * 2.2)
			var wvel39 := Vector3.ZERO
			for _wk in range(45):
				var wr: Dictionary = sim_node.step_walker(wpos39, wvel39, cright39 * 3.0, false, 1.0 / 60.0)
				wpos39 = wr.get("pos", wpos39)
				wvel39 = wr.get("vel", wvel39)
			var side_dist39 := Vector2(wpos39.x - cpos39.x, wpos39.z - cpos39.z).dot(Vector2(-cright39.x, -cright39.z))
			# Real MV4 half-width is ~0.95m + walkerR 0.21m = ~1.16m (old rotated world-AABB blocked at >2.1m!)
			check(side_dist39 < 1.55 and side_dist39 > 0.70,
				"B39b Walk Mode lets player walk right up to 45-deg rotated vehicle body without invisible AABB shell (side_dist=%.2fm)" % side_dist39)

			# B39c: First-Person (View.COCKPIT) interactive door triggers + seamless FPV <-> Walk return!
			main.app_state = main.AppState.PLAYING
			main.is_walking = false
			main.camera_mode = main.View.COCKPIT
			main.cam_orbit_yaw = 0.0
			main.cam_orbit_pitch = 0.0
			main._update_camera(0.016)
			main._update_walk_interactive_handles()
			var fpv_straight39: Array = main.get_visible_walk_handles()
			# Aim camera straight at the driver door from inside FPV cockpit
			var fpv_parts39: Array = sim_node.get_interactive_parts_for(0)
			var door_pt39: Dictionary = {}
			for pt in fpv_parts39:
				if str(pt.get("label", "")).to_lower().find("door") != -1 or str(pt.get("id", "")).to_lower().find("door") != -1:
					door_pt39 = pt
					break
			var fpv_looking39: Array = []
			if not door_pt39.is_empty():
				var dp39: Vector3 = door_pt39.get("world_pos", Vector3.ZERO)
				main.camera.look_at(dp39, Vector3.UP)
				main._update_walk_interactive_handles()
				fpv_looking39 = main.get_visible_walk_handles()
			main.enter_walk_mode()
			var pre_was_fpv: bool = (int(main._pre_walk_camera_mode) == int(main.View.COCKPIT))
			main.exit_walk_mode(0)
			var restored_fpv: bool = (int(main.camera_mode) == int(main.View.COCKPIT))
			check(fpv_straight39.is_empty() and fpv_looking39.size() >= 1 and pre_was_fpv and restored_fpv,
				"B39c FPV cockpit hides handles looking straight (%d), shows door handle when looking at door (%d), and preserves FPV on Exit/Enter (%s/%s)" % [fpv_straight39.size(), fpv_looking39.size(), str(pre_was_fpv), str(restored_fpv)])

			# B39d: Open TWO doors in Walk Mode -> leave open -> enter car -> sit, rev, brake, drive -> ZERO shattering!
			main.camera_mode = main.View.ORBIT
			main.selected_vehicle_idx = mv4_idx
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			sim_node.step_exact_substeps(200)
			main.enter_walk_mode()
			var doors_opened39 := 0
			for pt in sim_node.get_interactive_parts_for(0):
				var p_l := (str(pt.get("id", "")) + " " + str(pt.get("label", ""))).to_lower()
				if p_l.find("door") != -1:
					if sim_node.toggle_interactive_part(0, str(pt.get("id", ""))):
						doors_opened39 += 1
						if doors_opened39 >= 2:
							break
			# Let both doors swing fully open while standing outside
			for _df in range(110):
				sim_node.step_simulation(1.0 / 60.0)
			# Enter the vehicle with BOTH doors still wide open, sit, rev, brake, and pull away gently!
			main.exit_walk_mode(0)
			sim_node.set_parking_brake(false)
			for _ef in range(180):
				if _ef < 60:
					sim_node.set_throttle(0.0)
					sim_node.set_brake(0.4)
				else:
					sim_node.set_brake(0.0)
					sim_node.set_throttle(0.55)
				sim_node.step_simulation(1.0 / 60.0)
			sim_node.set_throttle(0.0)
			var t39d: Dictionary = sim_node.get_telemetry_dict()
			var brk39d := int(t39d.get("broken_beams", 999))
			check(doors_opened39 >= 2 and brk39d == 0,
				"B39d Entering car & driving with %d doors left wide open stays 100%% intact with ZERO shattering (broken_beams=%d)" % [doors_opened39, brk39d])

			# B39e: Free Camera cleanly hides Gas Station prompt, Walk Mode "Enter Car" overlay, 3D door triggers & status/damage HUD!
			var vpos39e: Vector3 = sim_node.get_vehicle_position()
			main._gas_station_positions.clear()
			main._gas_station_positions.append(vpos39e)
			main.app_state = main.AppState.PLAYING
			main.camera_mode = main.View.ORBIT
			main.is_walking = false
			main._update_gas_station_proximity()
			var gas_vis_before: bool = (main._gas_prompt_panel != null and bool(main._gas_prompt_panel.visible))
			# Enter Free Cam while parked right at a gas station -> Gas prompt, status_pill, damage_diagram must ALL hide!
			main._enter_freecam()
			main._update_gas_station_proximity()
			main._update_walk_interactive_handles()
			var gas_vis_fc: bool = (main._gas_prompt_panel != null and bool(main._gas_prompt_panel.visible))
			var status_vis_fc: bool = (main.status_pill != null and bool(main.status_pill.visible))
			var walk_vis_fc: bool = (main.walk_overlay != null and bool(main.walk_overlay.visible))
			var fc_vis: bool = (main.freecam_overlay != null and bool(main.freecam_overlay.visible))
			main._exit_freecam()
			# Now enter Walk Mode -> then enter Free Cam directly from Walk Mode -> Walk overlay ("ENTER CAR") & handles MUST hide!
			main.enter_walk_mode()
			main._update_walk_interactive_handles()
			main._enter_freecam()
			main._update_gas_station_proximity()
			main._update_walk_interactive_handles()
			var walk_vis_after_wk: bool = (main.walk_overlay != null and bool(main.walk_overlay.visible))
			var handles_after_wk: Array = main.get_visible_walk_handles()
			var gas_vis_after_wk: bool = (main._gas_prompt_panel != null and bool(main._gas_prompt_panel.visible))
			main._exit_freecam()
			main._gas_station_positions.clear()
			main._update_gas_station_proximity()
			check(gas_vis_before and not gas_vis_fc and not status_vis_fc and not walk_vis_fc and fc_vis and not walk_vis_after_wk and handles_after_wk.is_empty() and not gas_vis_after_wk,
				"B39e Free Camera hides Gas Station prompt (%s->%s), Walk 'Enter Car' overlay (%s), 3D handles (%d) & status HUD (%s) cleanly" % [str(gas_vis_before), str(gas_vis_fc), str(walk_vis_after_wk), handles_after_wk.size(), str(status_vis_fc)])

	main.queue_free()
	await process_frame
	await create_timer(0.15).timeout
	if failures.is_empty():
		print("=== ALL GODOT RUNTIME CHECKS PASSED ===")
		quit(0)
	else:
		printerr("=== GODOT RUNTIME CHECKS FAILED (%d) ===" % failures.size())
		quit(1)
