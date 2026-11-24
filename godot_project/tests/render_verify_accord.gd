extends SceneTree

const OUT_DIR := "/home/agy2/.gemini/antigravity-cli/brain/82490037-3f8e-4b8f-b6de-c574db1b977c/scratch"

func _capture(filename: String) -> void:
	await process_frame
	await process_frame
	var img: Image = root.get_texture().get_image()
	if img == null:
		printerr("[RENDER] Null viewport image for ", filename)
		return
	var full_path := OUT_DIR.path_join(filename)
	var err := img.save_png(full_path)
	print("[RENDER] Saved %s (%dx%d) err=%d" % [full_path, img.get_width(), img.get_height(), err])

func _initialize() -> void:
	print("=== Visual Render Verification: 1988 Honda Accord + HUD + Crash Deformation ===")
	DirAccess.make_dir_recursive_absolute(OUT_DIR)

	var main_scene: PackedScene = load("res://scenes/Main.tscn")
	var main: Node = main_scene.instantiate()
	root.add_child(main)

	await process_frame
	await process_frame

	var sim_node = main.sim_node
	print("[INFO] Loaded vehicle: %s | has_flex=%s | flex=%d tires=%d rims=%d props=%d" % [
		sim_node.get_vehicle_name(),
		str(sim_node.has_flexbodies()),
		main.flex_instances.size(),
		main.tire_instances.size(),
		main.rim_instances.size(),
		main.prop_instances.size()
	])

	# Shot 1: Main Menu over Honda Accord
	main.cam_orbit_yaw = 2.45
	main.cam_orbit_pitch = 0.22
	main.cam_orbit_dist = 4.9
	main._update_camera(1.0)
	await _capture("04_accord_menu.png")

	# Shot 2: Clean 3/4 front beauty view of intact Accord WITH POP-UP HEADLIGHTS OPEN & GLOWING
	main._set_app_state(main.AppState.PLAYING)
	main.hud_root.visible = false
	main.headlights_on = true
	main._refresh_settings_labels()
	main._update_popup_headlights(0.0)
	main.cam_orbit_yaw = 2.48
	main.cam_orbit_pitch = 0.18
	main.cam_orbit_dist = 4.2
	main._update_camera(1.0)
	await _capture("01_accord_intact_3q.png")

	# Shot 5: First-person interior cockpit camera (steering straight + gauges + ergonomic pedals + pop-ups visible)
	main.hud_root.visible = true
	main.camera_mode = 1
	main.cam_orbit_yaw = 0.0
	main.cam_orbit_pitch = 0.06
	main._refresh_settings_labels()
	main._update_all_vehicle_visuals()
	main._update_popup_headlights(0.0)
	main._update_camera(1.0)
	await _capture("05_accord_fpv_straight.png")

	# Shot 6: First-person interior cockpit camera with steering turned right (verify steering wheel rotates!)
	main.active_touches[-98] = "right"
	sim_node.set_steering(1.0)
	for _st in range(25):
		sim_node.set_steering(1.0)
		sim_node.step_simulation(1.0 / 60.0)
	main._update_all_vehicle_visuals()
	main._update_popup_headlights(0.0)
	main._update_camera(1.0)
	await _capture("06_accord_fpv_steer_right.png")
	main.active_touches.erase(-98)
	sim_node.set_steering(0.0)
	for _st2 in range(30):
		sim_node.set_steering(0.0)
		sim_node.step_simulation(1.0 / 60.0)
	main.camera_mode = 0
	main._refresh_settings_labels()

	# Shot 3: Playing HUD + Analog Speedometer/Tachometer + Margins while driving fast toward barrier
	main.hud_root.visible = true
	main.cam_orbit_yaw = 0.12
	main.cam_orbit_pitch = 0.24
	main.cam_orbit_dist = 5.2
	main.active_touches[-99] = "gas" # Keep virtual gas pedal held across render frames
	sim_node.set_reverse(false)
	sim_node.set_parking_brake(false)
	sim_node.set_brake(0.0)
	sim_node.set_steering(0.0)
	sim_node.set_throttle(1.0)

	# Drive 1.8s forward so Speedometer & Tachometer needles are visibly active
	for _i in range(108):
		sim_node.step_simulation(1.0 / 60.0)
	main._update_all_vehicle_visuals()
	main._update_popup_headlights(0.0)
	main._update_camera(1.0)
	var td: Dictionary = sim_node.get_telemetry_dict()
	main.gauge_cluster._display_speed = float(td.get("speed_kmh", 0.0))
	main.gauge_cluster._display_rpm = float(td.get("rpm", 800.0))
	main.gauge_cluster.set_values(float(td.get("speed_kmh", 0.0)), float(td.get("rpm", 800.0)), str(td.get("gear_str", "1")))
	await _capture("02_accord_hud_margins.png")

	# Continue driving straight into concrete crash barrier at lx = -36m
	sim_node.set_throttle(1.0)
	sim_node.set_steering(0.0)
	var max_speed := 0.0
	var crashed := false
	for step_i in range(360): # up to 6s more
		sim_node.set_throttle(1.0)
		sim_node.step_simulation(1.0 / 60.0)
		var t: Dictionary = sim_node.get_telemetry_dict()
		var spd := float(t.get("speed_kmh", 0.0))
		if spd > max_speed:
			max_speed = spd
		var def_b := int(t.get("deformed_beams", 0))
		if def_b > 150:
			# Let impact settle for 0.35s after initial crunch
			sim_node.set_throttle(0.0)
			main.active_touches.erase(-99)
			for _s in range(21):
				sim_node.step_simulation(1.0 / 60.0)
			crashed = true
			break

	main._update_all_vehicle_visuals()
	var t_end: Dictionary = sim_node.get_telemetry_dict()
	print("[CRASH] crashed=%s max_speed=%.1f km/h end_speed=%.1f km/h deformed=%d broken=%d pos=%s" % [
		str(crashed),
		max_speed,
		float(t_end.get("speed_kmh", 0.0)),
		int(t_end.get("deformed_beams", 0)),
		int(t_end.get("broken_beams", 0)),
		str(sim_node.get_vehicle_position())
	])

	# Shot 4: Clear side-front 3/4 view beside the concrete barrier showing full crumpled front end
	main.cam_orbit_yaw = 1.62
	main.cam_orbit_pitch = 0.28
	main.cam_orbit_dist = 4.5
	main._update_camera(1.0)
	await _capture("03_accord_crashed_3q.png")

	quit(0)
