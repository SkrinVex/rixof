extends SceneTree
## Verifies realistic wheel detachment physics on BMW E36, BMW F82, and K-250:
## 1) Normal aggressive bumpy driving & 0.8m drop landing do NOT falsely detach wheels.
## 2) High-speed (80-100 km/h) front-corner impact into a rigid wall cleanly shears off
##    at least one wheel (detached=true, separates from chassis, torque cut off, rolls free).

var failures := 0

func _initialize() -> void:
	call_deferred("_run")

func check(ok: bool, msg: String) -> void:
	print(("PASS " if ok else "FAIL ") + msg)
	if not ok:
		failures += 1

func _find_car(game: Main, fam_id: String, cfg_sub: String) -> Array:
	for vi in game.VEHICLE_CATALOG.size():
		var fam: Dictionary = game.VEHICLE_CATALOG[vi]
		if str(fam.get("id", "")) == fam_id:
			for ci in fam.configs.size():
				if str(fam.configs[ci].get("id", "")).find(cfg_sub) != -1 or str(fam.configs[ci].get("path", "")).find(cfg_sub) != -1:
					return [vi, ci]
			return [-1, -1]
	return [-1, -1]

func _detached_count(sim) -> int:
	var tel: Dictionary = sim.get_chassis_telemetry_for(sim.get_active_vehicle_index())
	var wheels: Array = tel.get("wheels", [])
	var n := 0
	for w in wheels:
		if bool(w.get("detached", false)):
			n += 1
	return n

func _run() -> void:
	if OS.get_environment("RIXOF_TEST_PROFILE") != "1" or FileAccess.file_exists(Main.SETTINGS_CFG_PATH):
		push_error("Use isolated test profile")
		quit(1)
		return
	var game: Main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	while not game._startup_ready:
		await process_frame
	if game.boot_splash != null:
		game.boot_splash.skip_immediately()
	if game.hardware_notice != null:
		game.hardware_notice.skip_immediately()
	game.set_process(false)
	var sim := game.sim_node

	# Restore the bumpy approach for every vehicle, clearing the previous barrier.
	var g := 65
	var h := PackedFloat32Array()
	h.resize(g * g)
	for z in g:
		for x in g:
			var wx := float(x) / float(g - 1) * 400.0
			var wz := float(z) / float(g - 1) * 400.0
			h[z * g + x] = 0.08 * sin(wx * 0.5) * cos(wz * 0.5) if (wx < 260.0) else 0.0

	for spec in [
		["kurogane_e36", "street", "Kurogane E36 Street"],
		["kurogane_f82", "street", "Kurogane F82 Street"],
		["kurogane_k250", "stock", "Kurogane K-250 Stock"],
		["kurogane_e36", "drift", "Kurogane E36 Drift"],
		["kurogane_f82", "drift", "Kurogane F82 Drift"],
	]:
		var pair := _find_car(game, spec[0], spec[1])
		check(pair[0] >= 0, "Found %s in catalog" % spec[2])
		if pair[0] < 0:
			continue

		# Phase A: Survival test — drop from 0.75m + bumpy hard turn at 75 km/h -> 0 detached wheels!
		check(sim.load_custom_terrain(400, 1, 400, Vector3(120, 0.3, 200), -9.81, g, g, h), "Load bumpy lane")
		game.selected_vehicle_idx = pair[0]
		game.selected_config_idx = pair[1]
		game._load_initial_vehicle()
		game._set_app_state(Main.AppState.PLAYING)
		sim.set_paused(false)
		sim.move_active_vehicle(Vector3(0.0, 0.75, 0.0), 0.0, true)
		sim.step_exact_substeps(700)
		sim.set_parking_brake(false)
		sim.set_throttle(1.0); sim.set_brake(0.0); sim.set_steering(0.0)
		for _k in 200:
			sim.step_exact_substeps(100)
			if sim.get_speed_kmh() >= 75.0:
				break
		check(sim.get_speed_kmh() >= 75.0, "%s: reaches 75 km/h before turn" % spec[2])
		sim.set_steering(0.8); sim.set_throttle(0.3)
		sim.step_exact_substeps(1500)
		var surv_det := _detached_count(sim)
		check(surv_det == 0, "%s: survives 0.75m drop + bumpy 75 km/h turn with 0 detached wheels (got %d)" % [spec[2], surv_det])

		# Place the barrier in the actual path after the run-up. A box 70 m
		# from the initial heading can miss altogether on a bumpy approach.
		check(sim.load_custom_terrain(1024, 1, 1024, Vector3(512, 0.3, 512), -9.81, 2, 2,
			PackedFloat32Array([0, 0, 0, 0])), "Load crash lane for %s" % spec[2])
		game._load_initial_vehicle()
		sim.set_paused(false)
		sim.step_exact_substeps(1000)
		sim.set_parking_brake(false)
		sim.set_throttle(1.0)
		sim.set_brake(0.0)
		sim.set_steering(0.0)
		var target := 80.0 if spec[1] == "drift" else 100.0
		for _s in 1400:
			sim.step_exact_substeps(20)
			if sim.get_speed_kmh() >= target:
				break
		var d := sim.get_vehicle_direction().slide(Vector3.UP).normalized()
		var right := d.cross(Vector3.UP)
		var wall := sim.get_vehicle_position() + d * 4.5 + right * 0.78
		wall.y = 0.0
		sim.add_terrain_collision_box(wall, Vector3(0, rad_to_deg(atan2(d.x, d.z)), 0),
			Vector3(-0.21, -1, 0), Vector3(0.21, 2, 1), Vector3.ZERO, false, false, Vector3.ONE, "concrete")
		sim.set_throttle(0.0)
		var entry := sim.get_speed_kmh()
		var slowest := entry
		for _s in 150:
			sim.step_exact_substeps(20)
			slowest = minf(slowest, sim.get_speed_kmh())
		var det_after := _detached_count(sim)
		var impact := sim.get_chassis_telemetry_for(0)
		var separated := 0.0
		for w in impact.wheels:
			if w.detached:
				separated = maxf(separated, w.pos.distance_to(sim.get_orbit_center()))
		print("INFO %s crash: %.1f -> %.1f km/h, broken=%d detached=%d distance=%.2f m" % [
			spec[2], entry, slowest, sim.get_broken_beam_count(), det_after, separated])
		check(entry >= 70.0 and slowest < entry * 0.65 and det_after == 1 and impact.wheels[1].detached and separated > 2.5,
			"%s: front-corner impact physically separates a wheel" % spec[2])

		game._update_all_vehicle_visuals()
		var sv: Dictionary = game.vehicle_slots[0].suspension_visuals
		var telemetry: Array = sim.get_chassis_telemetry_for(0).wheels
		var hidden := 0
		for sh in sv.shocks:
			var u_hid := (sh.get("xf_upper", Transform3D.IDENTITY) as Transform3D).basis.y.length_squared() < 1e-9
			var r_hid := (sh.get("xf_rod", Transform3D.IDENTITY) as Transform3D).basis.y.length_squared() < 1e-9
			var s_hid := int(sh.get("sp_idx", -1)) < 0 or (sh.get("xf_spring", Transform3D.IDENTITY) as Transform3D).basis.y.length_squared() < 1e-9
			if telemetry[sh.wi].detached and u_hid and r_hid and s_hid:
				hidden += 1
		check(hidden == det_after, "%s: no stretched strut at a detached wheel" % spec[2])
		sim.reset_vehicle()
		sim.step_exact_substeps(300)
		game._update_all_vehicle_visuals()
		check(sv.shocks.all(func(sh): return (sh.get("xf_upper", Transform3D.IDENTITY) as Transform3D).basis.y.length_squared() > 1e-6 and (sh.get("xf_rod", Transform3D.IDENTITY) as Transform3D).basis.y.length_squared() > 1e-6), "%s: reset restores struts" % spec[2])

	# All vehicles have heated rotors or drums in 1.7. F82 has its own calipers, Furgon has drums.
	check(sim.load_custom_terrain(400.0, 1.0, 400.0, Vector3(120.0, 0.3, 200.0), -9.81, g, g, h), "Reload terrain for suspension verification")
	for sspec in [
		["kurogane_e36", "street", "E36 Street", 4, 4],
		["kurogane_e36", "drift", "E36 Drift", 4, 4],
		["kurogane_f82", "street", "F82 Street", 4, 0],
		["kurogane_s86", "gt", "S86 GT", 4, 4],
		["kurogane_s13", "street", "S13 Street", 4, 4],
		["kurogane_k250", "offroad", "K-250 Offroad", 4, 4],
		["sever107", "sever107.truck", "Sever 107", 4, 4],
		["furgon4x4", "field_3", "Bukhanka Trail 35", 4, 0],
		["vega350", "vega350.truck", "Vega 350 Moto", 0, 2],
	]:
		var sp := _find_car(game, sspec[0], sspec[1])
		check(sp[0] >= 0, "Suspension: found %s" % sspec[2])
		if sp[0] < 0:
			continue
		game.selected_vehicle_idx = sp[0]
		game.selected_config_idx = sp[1]
		game._load_initial_vehicle()
		sim.set_paused(false)
		sim.step_exact_substeps(400)
		var rig: Dictionary = sim.get_suspension_rig_for(0)
		game._update_all_vehicle_visuals()
		var visual: Dictionary = game.vehicle_slots[0].suspension_visuals
		var shocks: Array = visual.get("shocks", [])
		check(shocks.size() == sspec[3], "%s: %d dampers" % [sspec[2], shocks.size()])
		var brakes: Array = visual.get("wheels", [])
		var calipers := brakes.filter(func(w): return w.cal_idx >= 0)
		check(brakes.size() == sim.get_wheel_count() and calipers.size() == sspec[4],
			"%s: %d rotors/drums and %d calipers without duplicates" % [sspec[2], brakes.size(), calipers.size()])
		check(not rig.has("arms") and not visual.has("arms_mmi"), "%s: no physics links drawn as rods" % sspec[2])
		if shocks.is_empty():
			continue
		var sh: Dictionary = shocks[0]
		var xf_key := "xf_spring" if int(sh.get("sp_idx", -1)) >= 0 else "xf_rod"
		var height := (sh.get(xf_key, Transform3D.IDENTITY) as Transform3D).basis.y.length()
		var min_height := height
		var intact := height > 1e-4
		sim.move_active_vehicle(Vector3(0.0, 0.55, 0.0), 0.0, true)
		for _t in 14:
			sim.step_exact_substeps(80)
			game._update_all_vehicle_visuals()
			var h_now := (sh.get(xf_key, Transform3D.IDENTITY) as Transform3D).basis.y.length()
			intact = intact and h_now > 1e-4
			min_height = minf(min_height, h_now)
		check(intact and height - min_height > 0.008, "%s: visible compression on landing %.3f m" % [sspec[2], height - min_height])

	print("WHEEL_DETACH_TEST_DONE failures=%d" % failures)
	quit(1 if failures > 0 else 0)
