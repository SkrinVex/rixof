extends SceneTree
## Verifies that all 3 Bukhanka (Furgon III 4x4) configs survive aggressive high-speed cornering
## and braking over bumpy road undulations without front wheel knuckle/spindle collapse or inversion,
## while preserving her plush soft suspension (~1.75–1.85 Hz).

var failures := 0

func _initialize() -> void:
	call_deferred("_run")

func check(ok: bool, msg: String) -> void:
	print(("PASS " if ok else "FAIL ") + msg)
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
	if game.boot_splash != null:
		game.boot_splash.skip_immediately()
	if game.hardware_notice != null:
		game.hardware_notice.skip_immediately()
	game.set_process(false)
	var sim := game.sim_node

	# Realistic undulating bumpy road (16cm waves that previously collapsed Expedition & Trail 35 to >83°!)
	var g := 65
	var h := PackedFloat32Array()
	h.resize(g * g)
	for z in g:
		for x in g:
			var wx := float(x) / float(g - 1) * 400.0
			var wz := float(z) / float(g - 1) * 400.0
			h[z * g + x] = 0.16 * sin(wx * 0.65) * cos(wz * 0.65)
	check(sim.load_custom_terrain(400.0, 1.0, 400.0, Vector3(200.0, 0.5, 200.0), -9.81, g, g, h), "Load bumpy test terrain")

	var configs_tested := 0
	for i in game.VEHICLE_CATALOG.size():
		var fam: Dictionary = game.VEHICLE_CATALOG[i]
		if str(fam.get("id", "")) != "furgon4x4":
			continue
		for j in fam.configs.size():
			var cfg: Dictionary = fam.configs[j]
			if not str(cfg.get("path", "")).ends_with(".truck"):
				continue
			var cname := str(cfg.get("label", cfg.get("path", "")))
			configs_tested += 1
			game.selected_vehicle_idx = i
			game.selected_config_idx = j
			game._load_initial_vehicle()
			game._set_app_state(Main.AppState.PLAYING)
			sim.set_paused(false)
			sim.step_exact_substeps(400)
			game._update_all_vehicle_visuals()

			var susp0: Dictionary = sim.get_vehicle_suspension()
			var front_hz := float((susp0.get("front", {}) as Dictionary).get("frequency_hz", 0.0))
			var def0 := int(sim.get_deformed_beam_count())

			sim.set_parking_brake(false)
			sim.set_throttle(1.0)
			sim.set_brake(0.0)
			sim.set_steering(0.0)
			for k in 280:
				sim.step_exact_substeps(100)
				if sim.get_speed_kmh() >= 85.0:
					break
			var spd_kmh: float = sim.get_speed_kmh()

			var max_camber_deg := 0.0
			var max_lr_diff := 0.0
			for ph in [[1.0, 26, 0.9], [-1.0, 26, 0.9], [1.0, 20, 0.0], [0.0, 20, 0.6]]:
				sim.set_steering(float(ph[0]))
				sim.set_throttle(0.0 if float(ph[2]) > 0.0 else 1.0)
				sim.set_brake(float(ph[2]))
				for s in int(ph[1]):
					sim.step_exact_substeps(100)
					game._update_all_vehicle_visuals()
					var rims: Array = game.vehicle_slots[0].rim_instances
					var up := sim.get_vehicle_up().normalized()
					for w in mini(2, rims.size()):
						var ax := (rims[w] as Node3D).global_basis.x.normalized()
						max_camber_deg = maxf(max_camber_deg, rad_to_deg(asin(clampf(absf(ax.dot(up)), 0.0, 1.0))))
					if rims.size() >= 2:
						var a0 := (rims[0] as Node3D).global_basis.x.normalized()
						var a1 := (rims[1] as Node3D).global_basis.x.normalized()
						max_lr_diff = maxf(max_lr_diff, rad_to_deg(acos(clampf(absf(a0.dot(a1)), 0.0, 1.0))))

			sim.set_steering(0.0)
			sim.set_throttle(0.0)
			sim.set_brake(1.0)
			sim.step_exact_substeps(1000)
			game._update_all_vehicle_visuals()
			var rims_e: Array = game.vehicle_slots[0].rim_instances
			var end_diff := rad_to_deg(acos(clampf(absf((rims_e[0] as Node3D).global_basis.x.normalized().dot((rims_e[1] as Node3D).global_basis.x.normalized())), 0.0, 1.0)))

			var def_delta := int(sim.get_deformed_beam_count()) - def0
			var broken := int(sim.get_broken_beam_count())
			print("INFO %s: entry=%.1f km/h, front_hz=%.2f, max_camber=%.1f°, max_LR_diff=%.1f°, end_LR_diff=%.1f°, deformed=%d, broken=%d" % [
				cname, spd_kmh, front_hz, max_camber_deg, max_lr_diff, end_diff, def_delta, broken])
			check(spd_kmh >= 75.0, "%s: reached high cornering speed (%.1f km/h)" % [cname, spd_kmh])
			check(def_delta == 0, "%s: zero deformed beams on bumpy high-speed cornering (%d)" % [cname, def_delta])
			check(broken == 0, "%s: zero broken beams (%d)" % [cname, broken])
			check(max_camber_deg < 40.0, "%s: front wheels never fold under axle (max=%.1f°)" % [cname, max_camber_deg])
			check(end_diff < 8.0, "%s: front wheels return straight & aligned (end_diff=%.1f°)" % [cname, end_diff])
			check(front_hz >= 1.4 and front_hz <= 2.2, "%s: plush suspension preserved (%.2f Hz)" % [cname, front_hz])

	check(configs_tested == 3, "Tested all 3 Bukhanka configs (%d)" % configs_tested)
	print("BUKHANKA_TEST_DONE failures=%d" % failures)
	quit(1 if failures > 0 else 0)
