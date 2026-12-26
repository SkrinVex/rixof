extends SceneTree
## Regression suite for:
## 1. Free Camera & Replay Free Camera flying under Lugovoe yard canopies (must not snap onto canopy roofs).
## 2. Exiting a vehicle parked under a canopy / near an obstacle (driver spawns on ground in free space, not on roof).
## 3. Driving BMW E36 (kurogane_e36_street) in deep snow (must not emit bare-rim/scrape sparks with healthy tyres).

var failures := 0
var main
var sim


func _initialize() -> void:
	_run.call_deferred()


func check(ok: bool, label: String) -> void:
	print("  [PASS] " if ok else "  [FAIL] ", label)
	if not ok:
		failures += 1


func _run() -> void:
	main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(main)
	while not main._startup_ready:
		await process_frame
	main.boot_splash.skip_immediately()
	main.hardware_notice.skip_immediately()
	main.set_process(false)
	main.set_physics_process(false)
	main._set_app_state(main.AppState.PLAYING)
	sim = main.sim_node

	for i in main.TERRAIN_CATALOG.size():
		if str(main.TERRAIN_CATALOG[i].get("id", "")) == "map_lugovoe":
			main.selected_terrain_idx = i
			break
	for i in main.VEHICLE_CATALOG.size():
		for j in main.VEHICLE_CATALOG[i].configs.size():
			if str(main.VEHICLE_CATALOG[i].configs[j].path).ends_with("/kurogane_e36_street.truck"):
				main.selected_vehicle_idx = i
				main.selected_config_idx = j
				break

	await main._load_selected_terrain()
	for _k in 3:
		await process_frame
	main._load_initial_vehicle()
	for _k in 4:
		await process_frame

	_test_freecam_under_canopies()
	_test_vehicle_exit_under_canopy()
	await _test_e36_deep_snow_no_sparks()

	print("============================================================")
	print("canopy_and_snow_sparks: %d failures" % failures)
	print("============================================================")
	main.queue_free()
	await process_frame
	quit(1 if failures > 0 else 0)


func _test_freecam_under_canopies() -> void:
	print("\n--- 1. Free Camera & Bounded Surface Queries Under Lugovoe Canopies ---")
	var canopies := [
		["lughouse1", Vector2(727.09, 587.16)],
		["lughouse2", Vector2(836.91, 704.84)],
		["lughouse4", Vector2(780.59, 667.09)],
		["lughouse5", Vector2(284.91, 497.59)],
		["lughouse8", Vector2(358.91, 635.09)],
		["lughouse9", Vector2(246.09, 657.91)],
		["lughouselast", Vector2(415.09, 794.16)],
	]
	main._enter_freecam()
	for entry in canopies:
		var cname: String = entry[0]
		var xz: Vector2 = entry[1]
		var terr_y: float = float(sim.get_terrain_height_at(xz.x, xz.y))
		var roof_y: float = float(sim.get_surface_height_at(xz.x, xz.y))
		var under_y: float = float(sim.get_surface_height_at(xz.x, xz.y, terr_y + 1.5))
		check(roof_y > terr_y + 2.5, "%s canopy roof exists above ground (terr=%.2f roof=%.2f)" % [cname, terr_y, roof_y])
		check(absf(under_y - terr_y) < 0.25, "%s bounded surface query ignores overhead roof (under=%.2f terr=%.2f)" % [cname, under_y, terr_y])

		var target_y := terr_y + 1.45
		main.freecam_pos = Vector3(xz.x, target_y, xz.y)
		main._step_freecam(0.016)
		check(absf(main.freecam_pos.y - target_y) < 0.05, "%s Free Cam flies freely underneath canopy (y=%.2f expected=%.2f)" % [cname, main.freecam_pos.y, target_y])

	# Ground clamp still protects against going underground
	var test_xz := Vector2(780.59, 667.09)
	var terr_y4: float = float(sim.get_terrain_height_at(test_xz.x, test_xz.y))
	main.freecam_pos = Vector3(test_xz.x, terr_y4 - 2.0, test_xz.y)
	main._step_freecam(0.016)
	check(absf(main.freecam_pos.y - (terr_y4 + 0.35)) < 0.05, "Free Cam still clamps above terrain (y=%.2f)" % main.freecam_pos.y)
	main._exit_freecam()

	# Replay Free Cam under canopy
	if main.replay != null:
		main.replay.free = true
		main.replay.view = {}
		main.camera.global_position = Vector3(test_xz.x, terr_y4 + 1.4, test_xz.y)
		main.replay._place_camera()
		check(absf(main.camera.global_position.y - (terr_y4 + 1.4)) < 0.05, "Replay Free Cam stays underneath canopy (y=%.2f)" % main.camera.global_position.y)
		main.replay.free = false


func _test_vehicle_exit_under_canopy() -> void:
	print("\n--- 2. Exiting Vehicle Under Canopy ---")
	var cx := 780.59
	var cz := 667.09
	var terr_y: float = float(sim.get_terrain_height_at(cx, cz))
	var roof_y: float = float(sim.get_surface_height_at(cx, cz))

	# Teleporting under canopy must keep car under canopy (not snap onto roof)
	sim.teleport_active_vehicle(Vector3(cx, terr_y + 0.15, cz - 0.35), 0.0, true)
	sim.set_parking_brake(true)
	sim.set_throttle(0.0)
	sim.step_exact_substeps(400)
	var vpos: Vector3 = sim.get_vehicle_position()
	check(vpos.y < roof_y - 1.5, "Vehicle parked underneath canopy (car_y=%.2f roof=%.2f)" % [vpos.y, roof_y])

	# Cockpit exit under canopy (exit_pt stays directly under the canopy roof footprint)
	main.camera_mode = main.View.COCKPIT
	main.enter_walk_mode()
	check(main.walk_pos.y < roof_y - 1.5 and absf(main.walk_pos.y - terr_y) < 0.45,
		"Cockpit exit spawns driver on ground under canopy (walk_y=%.2f terr=%.2f roof=%.2f)" % [main.walk_pos.y, terr_y, roof_y])
	var horiz_dist := Vector2(main.walk_pos.x - vpos.x, main.walk_pos.z - vpos.z).length()
	check(horiz_dist >= 1.1 and horiz_dist <= 3.5, "Driver spawns cleanly beside vehicle (dist=%.2f m)" % horiz_dist)

	# Step walker 30 frames to confirm driver remains grounded underneath canopy
	for _i in 30:
		var wres: Dictionary = sim.step_walker(main.walk_pos, main.walk_vel, Vector3.ZERO, false, 0.016)
		main.walk_pos = wres.get("pos", main.walk_pos)
		main.walk_vel = wres.get("vel", main.walk_vel)
		main.walk_grounded = bool(wres.get("grounded", true))
	check(main.walk_grounded and main.walk_pos.y < roof_y - 1.5,
		"Driver stays grounded under canopy after stepping walker (walk_y=%.2f grounded=%s)" % [main.walk_pos.y, str(main.walk_grounded)])
	main.exit_walk_mode()

	# Orbit exit under canopy (also test opposite offset so left side is right under roof)
	sim.teleport_active_vehicle(Vector3(cx, terr_y + 0.15, cz - 0.55), 0.0, true)
	sim.step_exact_substeps(300)
	main.camera_mode = main.View.ORBIT
	main.enter_walk_mode()
	check(main.walk_pos.y < roof_y - 1.5 and absf(main.walk_pos.y - terr_y) < 0.45,
		"Orbit exit spawns driver on ground under canopy (walk_y=%.2f terr=%.2f roof=%.2f)" % [main.walk_pos.y, terr_y, roof_y])
	main.exit_walk_mode()

	# Parked close to the house wall on the driver's left (lughouse4 house wall sits on +Z side around z=669.5..670)
	# Verify exit position never places the driver on any roof and stays on the ground near the vehicle.
	sim.teleport_active_vehicle(Vector3(cx, terr_y + 0.15, cz + 0.85), 0.0, true)
	sim.step_exact_substeps(300)
	var vpos_tight: Vector3 = sim.get_vehicle_position()
	main.camera_mode = main.View.ORBIT
	main.enter_walk_mode()
	check(main.walk_pos.y < roof_y - 1.5 and absf(main.walk_pos.y - terr_y) < 0.45,
		"Tight-side exit stays on ground (walk_y=%.2f car_y=%.2f)" % [main.walk_pos.y, vpos_tight.y])
	main.exit_walk_mode()


func _test_e36_deep_snow_no_sparks() -> void:
	print("\n--- 3. BMW E36 Driving in Deep Snow (Zero Sparks) ---")
	main.set_winter_mode(true)
	main.set_snow_depth_level(3)
	for _k in 3:
		await process_frame

	var sx := 745.0
	var sz := 625.0
	var sterr: float = float(sim.get_terrain_height_at(sx, sz))
	sim.teleport_active_vehicle(Vector3(sx, sterr + 0.55, sz), 0.0, true)
	sim.set_parking_brake(false)
	sim.set_engine_running(true)
	sim.set_gearbox_mode(0)
	sim.step_exact_substeps(500)
	sim.drain_spark_events()

	var total_sparks := 0
	var max_kmh := 0.0
	for _i in 240:
		sim.set_throttle(0.90)
		sim.set_brake(0.0)
		sim.step_exact_substeps(40)
		max_kmh = maxf(max_kmh, float(sim.get_speed_kmh()))
		total_sparks += sim.drain_spark_events().size()

	check(max_kmh > 25.0, "BMW E36 accelerates through deep snow (max_kmh=%.1f)" % max_kmh)
	check(total_sparks == 0, "Zero sparks emitted while driving BMW E36 in deep snow (sparks=%d)" % total_sparks)
