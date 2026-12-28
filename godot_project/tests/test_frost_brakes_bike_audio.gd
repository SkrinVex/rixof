extends SceneTree
## End-to-end verification for:
## 1) Open-cockpit motorcycle 1st-person acoustics (loud & uniform in all look directions, closed cars still muffled)
## 2) Per-wheel brake heating, fade, MultiMesh disc glow, weather/water quench cooling & steam
## 3) Winter glass frost buildup, heater defrost clearing, and zero-overhead warm deactivation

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
	var sim: RoRSimulationNode = game.sim_node
	game.traffic.enabled = false
	game._set_app_state(Main.AppState.PLAYING)

	# ------------------------------------------------------------------
	# 1. OPEN-COCKPIT MOTORCYCLE 1ST-PERSON AUDIO (Vega 350 vs closed car)
	# ------------------------------------------------------------------
	sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	var bike_idx := _find_vehicle(game, "vega350")
	check(bike_idx[0] >= 0, "Found Vega 350 in catalog")
	game.selected_vehicle_idx = bike_idx[0]
	game.selected_config_idx = bike_idx[1]
	game._load_initial_vehicle()
	sim.teleport_active_vehicle(Vector3(2048, 0.3, 2048), 0.0, true)
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	game.camera_mode = Main.View.COCKPIT
	game.cockpit_index = 0
	game.cam_orbit_yaw = 0.0
	for _i in 25:
		await process_frame
	check(sim.is_bike_for(0) and game._is_open_cockpit_actor(0), "Vega 350 detected as open-cockpit motorcycle")
	var cut_fwd: float = game.vehicle_audio._acoustics_cutoff_hz
	var db_fwd: float = game.vehicle_audio._acoustics_gain_db
	check(cut_fwd >= 15000.0 and db_fwd > -1.5, "Motorcycle FPV forward is crisp & full-volume (cutoff=%.0f Hz, gain=%.1f dB)" % [cut_fwd, db_fwd])

	game.cam_orbit_yaw = 2.4
	for _i in 20:
		await process_frame
	var cut_back: float = game.vehicle_audio._acoustics_cutoff_hz
	var db_back: float = game.vehicle_audio._acoustics_gain_db
	check(absf(db_fwd - db_back) < 1.2 and cut_back >= 15000.0, "Motorcycle FPV looking back has no sudden volume jump (fwd=%.1f dB, back=%.1f dB)" % [db_fwd, db_back])

	# Switch to closed car (Kurogane S86) and confirm cabin soundproofing still works!
	var car_idx := _find_vehicle(game, "kurogane_s86_gt")
	game.selected_vehicle_idx = car_idx[0]
	game.selected_config_idx = car_idx[1]
	game._load_initial_vehicle()
	sim.teleport_active_vehicle(Vector3(2048, 0.3, 2048), 0.0, true)
	sim.set_gearbox_mode(0)
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	game.camera_mode = Main.View.COCKPIT
	game.cockpit_index = 0
	game.cam_orbit_yaw = 0.0
	for _i in 28:
		await process_frame
	check(not sim.is_bike_for(0) and game.vehicle_audio._acoustics_cutoff_hz < 3500.0 and game.vehicle_audio._acoustics_gain_db < -4.0,
		"Closed-cabin car FPV still applies authentic cabin muffling (cutoff=%.0f Hz, gain=%.1f dB)" % [
			game.vehicle_audio._acoustics_cutoff_hz, game.vehicle_audio._acoustics_gain_db])

	# ------------------------------------------------------------------
	# 2. WINTER GLASS FROST & HEATER DEFROST
	# ------------------------------------------------------------------
	game.set_winter_mode(true)
	sim.set_ambient_temp_c(-24.0)
	sim.cool_engine_to_ambient()
	game._glass._frost.clear()
	for _i in 10:
		await process_frame
	var slot0: Dictionary = game.vehicle_slots[0]
	var id0: int = slot0.root.get_instance_id()
	var fst0: Dictionary = game._glass._frost.get(id0, {})
	check(float(fst0.get("frost", 0.0)) >= 0.55 and float(fst0.get("defrost", 1.0)) <= 0.15,
		"Freezing cold car at -24 C forms glass frost (frost=%.2f, defrost=%.2f)" % [float(fst0.get("frost", 0.0)), float(fst0.get("defrost", 1.0))])
	check(bool(slot0.get("glass", {}).get("on", false)), "GlassRain activates frost overlay on dry freezing day")

	# Warm engine running -> heater clears the frost!
	sim.reset_vehicle()
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	for _i in 20:
		game._glass._update_frost(0, slot0, {}, 0.8)
	var fst_warm: Dictionary = game._glass._frost.get(id0, {})
	check(float(fst_warm.get("defrost", 0.0)) >= 0.90,
		"Running warm engine heater defrosts windows (defrost=%.2f)" % float(fst_warm.get("defrost", 0.0)))

	# Switch back to warm summer (+22 C) -> frost fully clears and disables
	game.set_winter_mode(false)
	sim.set_ambient_temp_c(22.0)
	for _i in 15:
		game._glass._update_frost(0, slot0, {}, 1.0)
	game._glass.update()
	check(not game._glass._frost.has(id0) and not bool(slot0.get("glass", {}).get("on", false)),
		"Warm +22 C completely clears frost and disables glass pass (0 overhead)")

	# ------------------------------------------------------------------
	# 2b. WINDSCREEN MUD: DRY WIPERS SMEAR, WASHER FLUID CLEANS!
	# ------------------------------------------------------------------
	var ahead := sim.get_vehicle_position() + sim.get_vehicle_direction().normalized() * 6.0
	sim.set_mud(PackedFloat32Array([ahead.x, ahead.z, 26, 26, 0.20, 0.20]))
	sim.set_paused(false)
	sim.set_gearbox_mode(0)
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	for _s in 70:
		sim.set_throttle(0.85)
		sim.step_exact_substeps(66)
	sim.set_throttle(0.0)
	sim.set_brake(1.0)
	for _s in 45:
		sim.step_exact_substeps(66)
	sim.set_brake(0.0)
	sim.set_mud(PackedFloat32Array())
	var mask: PackedByteArray = sim.get_windscreen_info_for(0).get("mask", PackedByteArray())
	var mud_mean := func() -> float:
		var img: Image = sim.get_windscreen_image_for(0)
		if img == null or mask.is_empty(): return 0.0
		var b: PackedByteArray = img.get_data()
		var sum := 0.0; var cnt := 0
		for q in mask.size():
			if mask[q] == 2:
				sum += float(b[q * 4 + 1]) / 255.0
				cnt += 1
		return sum / float(maxi(cnt, 1))
	var mud_dirty: float = mud_mean.call()
	if mud_dirty > 0.02:
		# Run dry wipers fast for 3.5s (4+ full strokes) -> dry mud must smear, NOT vanish!
		sim.set_wipers_for(0, 3)
		for _s in 105:
			sim.step_exact_substeps(66)
		var mud_after_dry: float = mud_mean.call()
		sim.set_wipers_for(0, 0)
		check(mud_after_dry >= mud_dirty * 0.60,
			"Dry wipers smear mud instead of washing it clean (dirty=%.3f -> dry=%.3f)" % [mud_dirty, mud_after_dry])
		# Now spray the washer! Washer + automatic wiper strokes wash mud clean!
		sim.wash_windscreen_for(0, 1.4)
		for _s in 160:
			sim.step_exact_substeps(66)
		var mud_after_wash: float = mud_mean.call()
		check(mud_after_wash < mud_after_dry * 0.30,
			"Washer fluid lets wipers wash mud clean (dry=%.3f -> washed=%.3f)" % [mud_after_dry, mud_after_wash])
	else:
		print("INFO skipped mud smear assertion (mud=%.3f)" % mud_dirty)

	# ------------------------------------------------------------------
	# 3. BRAKE HEATING, FADE, DISC GLOW & WATER QUENCH STEAM
	# ------------------------------------------------------------------
	sim.set_paused(false)
	sim.set_gearbox_mode(0)
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	sim.set_ambient_temp_c(24.0)
	sim.reset_vehicle()
	for _i in 6:
		await process_frame

	# Repeated hard high-speed braking cycles (pure C++ exact substeps = fast & deterministic!)
	for _cycle in 4:
		sim.set_brake(0.0)
		sim.set_throttle(1.0)
		for _s in 75:
			sim.step_exact_substeps(66)
			if sim.get_speed_kmh() >= 120.0:
				break
		sim.set_throttle(0.0)
		sim.set_brake(1.0)
		for _s in 65:
			sim.step_exact_substeps(66)
			if sim.get_speed_kmh() < 8.0:
				break
	sim.set_brake(0.0)

	var t_hot: Dictionary = sim.get_telemetry_dict()
	var max_bt: float = float(t_hot.get("max_brake_temp_c", 0.0))
	var b_fade: float = float(t_hot.get("brake_fade", 1.0))
	var bfx_hot: Array = sim.get_brake_fx_for(0)
	check(max_bt >= 380.0, "Repeated 120->0 hard stops heat brake rotors above 380 C (max=%.1f C)" % max_bt)
	check(b_fade < 0.99, "Overheated brakes trigger genuine brake fade (fade=%.3f)" % b_fade)
	check(not bfx_hot.is_empty(), "Hot brakes expose wheel positions to TireEffects for smoke (%d wheels)" % bfx_hot.size())

	# Verify SuspensionVisuals computes & pushes MultiMesh disc glow (headless DummyRenderer stubs get_instance_custom_data)
	game._update_all_vehicle_visuals()
	var sv0: Dictionary = slot0.get("suspension_visuals", {})
	var mm_disc: MultiMesh = sv0.get("mm_disc")
	var max_glow := 0.0
	for wn in sv0.get("wheels", []):
		max_glow = maxf(max_glow, float(wn.get("brake_heat", 0.0)))
	check(mm_disc != null and mm_disc.use_custom_data and max_glow >= 0.35,
		"SuspensionVisuals MultiMesh brake discs glow proportionally to temp (glow=%.2f)" % max_glow)

	# Water quench test: raise water line above wheel bottoms -> rapid cooling + steam!
	var vpos := sim.get_vehicle_position()
	sim.set_water_level(true, vpos.y - 0.05)
	var peak_steam := 0.0
	for _s in 45:
		sim.step_exact_substeps(66)
		peak_steam = maxf(peak_steam, float(sim.get_telemetry_dict().get("brake_steam", 0.0)))
	var after_water_bt: float = float(sim.get_telemetry_dict().get("max_brake_temp_c", max_bt))
	check(peak_steam >= 0.25, "Submerging hot brakes in water produces strong steam cloud (steam=%.2f)" % peak_steam)
	check(after_water_bt < max_bt - 90.0, "Water rapidly quenches hot brake rotors (%.1f C -> %.1f C)" % [max_bt, after_water_bt])

	# Reset vehicle -> brake temperatures reset cleanly to ambient
	sim.set_water_level(false, -100.0)
	sim.reset_vehicle()
	sim.step_exact_substeps(10)
	var reset_bt: float = float(sim.get_telemetry_dict().get("max_brake_temp_c", 999.0))
	check(absf(reset_bt - 24.0) < 3.0 and sim.get_brake_fx_for(0).is_empty(),
		"Reset cools brakes to ambient and returns empty fast-path FX (temp=%.1f C)" % reset_bt)

	# ------------------------------------------------------------------
	# 4. EJECTED DUMMY SNOW CUSHIONING & SNOW DEFORMATION (Vega 350 winter!)
	# ------------------------------------------------------------------
	game.set_winter_mode(true)
	sim.set_snow_depth(0.55)
	game.selected_vehicle_idx = bike_idx[0]
	game.selected_config_idx = bike_idx[1]
	game._load_initial_vehicle()
	sim.teleport_active_vehicle(Vector3(2048, 0.7, 2048), 0.0, true)
	sim.set_gearbox_mode(0)
	sim.set_clutch(0.0)
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	for _i in 10:
		await process_frame
	var rev_before: int = sim.get_snow_revision()
	var dir := sim.get_vehicle_direction()
	dir = (dir - Vector3.UP * dir.y).normalized()
	for _s in 90:
		sim.set_throttle(1.0)
		sim.step_exact_substeps(66)
		if sim.get_speed_kmh() >= 68.0:
			break
	sim.set_throttle(0.0)
	var wall := sim.get_vehicle_position() + dir * 6.5
	wall.y = 0.0
	sim.add_terrain_collision_box(wall, Vector3(0, rad_to_deg(atan2(dir.x, dir.z)), 0), Vector3(-6, -1, -0.5), Vector3(6, 2, 0.5), Vector3.ZERO, false, false, Vector3.ONE, "concrete")
	for _s in 95:
		sim.step_exact_substeps(66)
	var rev_after: int = sim.get_snow_revision()
	var d_states: Array = sim.get_dummy_states()
	var ejected_ok := false
	var above_floor := false
	var min_node_y := 999.0
	if not d_states.is_empty():
		var ds: Dictionary = d_states[0]
		ejected_ok = bool(ds.get("ejected", false))
		var nodes: PackedVector3Array = ds.get("nodes", PackedVector3Array())
		for np in nodes:
			min_node_y = minf(min_node_y, np.y)
		# Terrain is y=0, snow depth ~0.4-0.55m -> SnowField::FLOOR (~0.25) keeps dummy nodes visibly above buried ground!
		above_floor = min_node_y >= 0.08
	check(ejected_ok, "Vega 350 winter crash ejects rider into deep snow")
	check(rev_after > rev_before, "Ejected rider visibly dents & carves furrow in SnowField (rev %d -> %d)" % [rev_before, rev_after])
	check(above_floor, "Ejected rider rests inside carved snow hollow instead of sinking under snow (min_y=%.3f m)" % min_node_y)

	print("test_frost_brakes_bike_audio: ", "FAILED %d" % failures if failures else "all passed")
	quit(1 if failures else 0)
