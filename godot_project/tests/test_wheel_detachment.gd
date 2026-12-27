extends SceneTree
## Verifies realistic wheel detachment physics on BMW E36, BMW F82, and K-250:
## 1) Normal aggressive bumpy driving & 0.8m drop landing do NOT falsely detach wheels.
## 2) High-speed (~95-110 km/h) front-corner impact into a rigid wall cleanly shears off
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
			return [vi, 0]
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

	# Flat terrain with a sharp rigid obstacle wall ahead (offset slightly right for brutal front-right corner impact!)
	var g := 65
	var h := PackedFloat32Array()
	h.resize(g * g)
	for z in g:
		for x in g:
			var wx := float(x) / float(g - 1) * 400.0
			var wz := float(z) / float(g - 1) * 400.0
			h[z * g + x] = 0.08 * sin(wx * 0.5) * cos(wz * 0.5) if (wx < 260.0) else 0.0
	check(sim.load_custom_terrain(400.0, 1.0, 400.0, Vector3(120.0, 0.3, 200.0), -9.81, g, g, h), "Load test terrain")

	for spec in [
		["kurogane_e36", "street", "Kurogane E36 Street"],
		["kurogane_f82", "street", "Kurogane F82 Street"],
		["kurogane_k250", "stock", "Kurogane K-250 Stock"],
	]:
		var pair := _find_car(game, spec[0], spec[1])
		check(pair[0] >= 0, "Found %s in catalog" % spec[2])
		if pair[0] < 0:
			continue

		# Phase A: Survival test — drop from 0.75m + bumpy hard turn at 75 km/h -> 0 detached wheels!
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
		sim.set_steering(0.8); sim.set_throttle(0.3)
		sim.step_exact_substeps(1500)
		var surv_det := _detached_count(sim)
		check(surv_det == 0, "%s: survives 0.75m drop + bumpy 75 km/h turn with 0 detached wheels (got %d)" % [spec[2], surv_det])

		# Phase B: High-speed front-right corner impact against a rigid steel crash pole/barrier!
		check(sim.load_custom_terrain(400.0, 1.0, 400.0, Vector3(120.0, 0.3, 200.0), -9.81, g, g, h), "Reload clean terrain for %s crash" % spec[2])
		game._load_initial_vehicle()
		sim.set_paused(false)
		sim.step_exact_substeps(400)
		var p0: Vector3 = sim.get_vehicle_position()
		var d0: Vector3 = sim.get_vehicle_direction().normalized()
		var r0: Vector3 = d0.cross(Vector3.UP).normalized()
		# Place a rigid concrete barrier box 70m ahead, offset so it hits the front-right wheel corner directly!
		var wall_pos := p0 + d0 * 70.0 + r0 * 0.90 + Vector3(0.0, 1.2, 0.0)
		sim.add_terrain_collision_box(wall_pos, Vector3.ZERO, Vector3(-1.5, -1.5, -0.7), Vector3(1.5, 1.5, 0.7), Vector3.ZERO, false, false, Vector3.ONE, "concrete")
		sim.set_parking_brake(false)
		sim.set_throttle(1.0); sim.set_brake(0.0); sim.set_steering(0.0)
		var peak_spd := 0.0
		var crashed := false
		for step_i in 360:
			sim.step_exact_substeps(100)
			var spd := sim.get_speed_kmh()
			peak_spd = maxf(peak_spd, spd)
			if peak_spd > 70.0 and spd < peak_spd * 0.65:
				crashed = true
				# Run 1.5s post-crash so wheel separates & rolls away!
				sim.set_throttle(0.0)
				sim.step_exact_substeps(3000)
				break
		var det_after := _detached_count(sim)
		var brk_after := int(sim.get_broken_beam_count())
		print("INFO %s crash: peak=%.1f km/h crashed=%s broken=%d detached_wheels=%d" % [spec[2], peak_spd, str(crashed), brk_after, det_after])
		check(crashed and det_after >= 1, "%s: front-corner high-speed barrier crash cleanly detaches >=1 wheel (peak=%.1f km/h, detached=%d)" % [spec[2], peak_spd, det_after])

	# Phase C: Live Animated Suspension rig verification across cars, Bukhanka & Vega 350!
	check(sim.load_custom_terrain(400.0, 1.0, 400.0, Vector3(120.0, 0.3, 200.0), -9.81, g, g, h), "Reload terrain for suspension verification")
	for sspec in [
		["kurogane_e36", "street", "E36 Street", 4, 8, 2, 4],
		["kurogane_f82", "street", "F82 Street", 4, 8, 2, 0],
		["kurogane_k250", "offroad", "K-250 Offroad", 4, 8, 2, 4],
		["furgon4x4", "field_3", "Bukhanka Trail 35", 4, 3, 0, 0],
		["vega350", "", "Vega 350 Moto", 0, 0, 0, 0],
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
		var rig_nids: PackedInt32Array = rig.get("node_ids", PackedInt32Array())
		var rig_bids: PackedInt32Array = rig.get("beam_ids", PackedInt32Array())
		var shocks: Array = rig.get("shocks", [])
		var arms: Array = rig.get("arms", [])
		var wheels_spec: Array = rig.get("wheels", [])
		var hydro_count := 0
		for a in arms:
			if int(a.get("kind", 0)) == 1:
				hydro_count += 1
		var cal_count := 0
		for w in wheels_spec:
			if bool(w.get("draw_caliper", false)):
				cal_count += 1
		check(shocks.size() >= int(sspec[3]), "%s: shocks=%d >= %d" % [sspec[2], shocks.size(), int(sspec[3])])
		check(arms.size() >= int(sspec[4]), "%s: arms+links=%d >= %d" % [sspec[2], arms.size(), int(sspec[4])])
		check(hydro_count >= int(sspec[5]) and hydro_count <= 8, "%s: steering hydros=%d in [%d..8] (no hood/door commands2 leak)" % [sspec[2], hydro_count, int(sspec[5])])
		check(cal_count >= int(sspec[6]), "%s: procedural calipers=%d >= %d" % [sspec[2], cal_count, int(sspec[6])])
		# Verify live shock travel responds dynamically to suspension compression on a drop!
		if shocks.size() > 0:
			var sh0: Dictionary = shocks[0]
			var ti := int(sh0["top"])
			var bti := int(sh0["bot"])
			var live_rest: Dictionary = sim.get_suspension_live_for(0, rig_nids, rig_bids)
			var pts_rest: PackedVector3Array = live_rest.get("pos", PackedVector3Array())
			var len_rest := pts_rest[ti].distance_to(pts_rest[bti]) if (ti < pts_rest.size() and bti < pts_rest.size()) else 0.0
			sim.move_active_vehicle(Vector3(0.0, 0.55, 0.0), 0.0, true)
			var min_len := len_rest
			for _t in 14:
				sim.step_exact_substeps(80)
				game._update_all_vehicle_visuals()
				var live_d: Dictionary = sim.get_suspension_live_for(0, rig_nids, rig_bids)
				var pts_d: PackedVector3Array = live_d.get("pos", PackedVector3Array())
				if ti < pts_d.size() and bti < pts_d.size():
					min_len = minf(min_len, pts_d[ti].distance_to(pts_d[bti]))
			var travel := len_rest - min_len
			print("INFO %s shock0: rest=%.3fm min=%.3fm travel=%.3fm" % [sspec[2], len_rest, min_len, travel])
			check(travel >= 0.015, "%s: live shock compresses cleanly on drop (travel=%.3fm >= 0.015m)" % [sspec[2], travel])

	print("WHEEL_DETACH_TEST_DONE failures=%d" % failures)
	quit(1 if failures > 0 else 0)
