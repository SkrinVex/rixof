extends SceneTree

var _passed := 0
var _failed := 0

func check(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
		print("  [PASS] " + msg)
	else:
		_failed += 1
		printerr("  [FAIL] " + msg)

func _initialize() -> void:
	call_deferred("_run")

func _find_vid(main: Node, id: String) -> int:
	for i in range(main.VEHICLE_CATALOG.size()):
		if str(main.VEHICLE_CATALOG[i].get("id", "")) == id:
			return i
	return -1

func _measure_wheel_turn_sign(main: Node, vid: int, mesh_sub: String) -> float:
	main._replace_active_vehicle(vid, 0)
	var sim: RoRSimulationNode = main.sim_node
	sim.set_paused(false)
	sim.set_steering(0.0, 1)
	sim.step_exact_substeps(200)
	main._update_all_vehicle_visuals()
	var slot: Dictionary = main.vehicle_slots[0]
	var prop_mi: MeshInstance3D = null
	for mi: MeshInstance3D in slot.get("prop_instances", []):
		if str(mi.name).to_lower().find(mesh_sub.to_lower()) != -1 or str(mi.get_meta("mesh_name", "")).to_lower().find(mesh_sub.to_lower()) != -1:
			prop_mi = mi
			break
	if prop_mi == null:
		return 0.0
	var b0: Basis = prop_mi.global_transform.basis.orthonormalized()
	var fwd: Vector3 = sim.get_vehicle_direction().normalized()
	var up: Vector3 = sim.get_vehicle_up().normalized()
	var rt: Vector3 = fwd.cross(up).normalized()
	# Steer RIGHT (-1.0)
	sim.set_steering(-1.0, 1)
	sim.step_exact_substeps(600)
	main._update_all_vehicle_visuals()
	var b1: Basis = prop_mi.global_transform.basis.orthonormalized()
	# Compute world-space rotation axis from delta quaternion (b1 * b0^-1)
	var dq: Quaternion = (b1 * b0.inverse()).get_rotation_quaternion().normalized()
	if dq.w < 0.0:
		dq = -dq
	var axis := Vector3(dq.x, dq.y, dq.z)
	if axis.length() < 1e-4:
		return 0.0
	# When driver looks FORWARD (+fwd) at the steering wheel and turns RIGHT (clockwise),
	# by right-hand rule the rotation vector points along +fwd (dot(axis, fwd) > 0)!
	return axis.normalized().dot(fwd)

func _run() -> void:
	print("=== Steering Wheel Direction & EV S+ Battery Overheating Test ===")
	var main := (load("res://scenes/Main.tscn") as PackedScene).instantiate() as Main
	root.add_child(main)
	while not main._startup_ready:
		await process_frame
	if main.boot_splash != null: main.boot_splash.skip_immediately()
	if main.hardware_notice != null: main.hardware_notice.skip_immediately()
	if main.theme_picker != null: main.theme_picker.hide()
	main.traffic.enabled = false
	main._set_app_state(Main.AppState.PLAYING)
	var sim: RoRSimulationNode = main.sim_node
	sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	for _i in 4: await process_frame

	# 1. Verify Z-130 and Kolos 80 steering wheel rotation sign matches VLT 2110!
	var vid_2110 := _find_vid(main, "vlt_2110")
	var vid_z130 := _find_vid(main, "z130")
	var vid_mtz  := _find_vid(main, "kolos80")
	var s_2110 := _measure_wheel_turn_sign(main, vid_2110, "steeringwheel")
	var s_z130 := _measure_wheel_turn_sign(main, vid_z130, "zwheel")
	var s_mtz  := _measure_wheel_turn_sign(main, vid_mtz,  "mtz_steer")
	print("  Wheel turn dot(axis, fwd) on RIGHT steer: VLT2110=%+.3f, Z130=%+.3f, Kolos80=%+.3f" % [s_2110, s_z130, s_mtz])
	check(absf(s_2110) > 0.3, "VLT 2110 reference steering wheel rotates cleanly (dot=%+.3f)" % s_2110)
	check(s_z130 * s_2110 > 0.0 and absf(s_z130) > 0.25, "Z-130 steering wheel rotates SAME direction as VLT 2110 (dot=%+.3f)" % s_z130)
	check(s_mtz  * s_2110 > 0.0 and absf(s_mtz)  > 0.25, "Kolos 80 steering wheel rotates SAME direction as VLT 2110 (dot=%+.3f)" % s_mtz)

	# 2. Verify Impulse 12E EV Battery Overheating (Stock safe vs Unlocked S+ top speed overheats!)
	var vid_ev := _find_vid(main, "impulse12e")
	check(vid_ev >= 0, "Impulse 12E found in catalog (idx=%d)" % vid_ev)
	if vid_ev >= 0:
		# 2a. Stock (LOCKED) mode: 45s pinned full throttle MUST stay safely below overheat (< 58 C)
		main._replace_active_vehicle(vid_ev, 0)
		sim.teleport_active_vehicle(Vector3(2048, 0.2, 2048), 0.0, true)
		sim.set_vehicle_handling({"ev_unlock": false})
		sim.set_paused(false)
		sim.set_ignition_contact(true)
		sim.set_engine_running(true)
		sim.set_parking_brake(false)
		sim.set_steering(0.0, 2); sim.set_brake(0.0); sim.set_throttle(1.0)
		for _s in 90: # 90 * 1000 substeps = 45.0s!
			sim.step_exact_substeps(1000)
		var td_stock: Dictionary = sim.get_telemetry_dict()
		var t_stock := float(td_stock.get("battery_temp_c", 0.0))
		check(t_stock > 24.0 and t_stock < 58.0 and not bool(td_stock.get("battery_overheat", true)) and not bool(td_stock.get("battery_thermal_cutoff", true)),
			"Impulse 12E LOCKED (stock) stays safe after 45s full throttle (T=%.1fC, overheat=%s)" % [t_stock, str(td_stock.get("battery_overheat"))])

		# 2b. UNLOCKED (S+) mode: sustained top-speed run heats pack -> overheat warning (ev=5) -> smoke (>=82C) -> BMS cutoff (ev=6)
		main._replace_active_vehicle(vid_ev, 0)
		sim.teleport_active_vehicle(Vector3(2048, 0.2, 2048), 0.0, true)
		sim.set_vehicle_handling({"ev_unlock": true})
		sim.set_paused(false)
		sim.set_ignition_contact(true)
		sim.set_engine_running(true)
		sim.set_parking_brake(false)
		sim.set_steering(0.0, 2); sim.set_brake(0.0); sim.set_throttle(1.0)
		var saw_ev5 := false
		var saw_smoke := false
		var saw_ev6 := false
		var t_ev5 := -1.0
		var t_ev6 := -1.0
		var max_spd := 0.0
		var max_temp := 0.0
		for s in 240: # up to 120s
			sim.step_exact_substeps(1000)
			var ev: int = sim.pop_battery_event()
			if ev == 5: saw_ev5 = true; t_ev5 = (s + 1) * 0.5
			elif ev == 6: saw_ev6 = true; t_ev6 = (s + 1) * 0.5
			var td: Dictionary = sim.get_telemetry_dict()
			max_spd = maxf(max_spd, float(sim.get_speed_kmh()))
			max_temp = maxf(max_temp, float(td.get("battery_temp_c", 0.0)))
			var stm: Dictionary = sim.get_radiator_steam_for(0)
			if bool(stm.get("active", false)):
				saw_smoke = true
			if saw_ev6 and bool(td.get("battery_thermal_cutoff", false)):
				break
		check(max_spd >= 62.0, "Impulse 12E UNLOCKED reaches high speed (peak=%.1f km/h)" % max_spd)
		check(saw_ev5, "Impulse 12E UNLOCKED emits overheat warning event 5 at >=72C (t=%.1fs, peak=%.1fC)" % [t_ev5, max_temp])
		check(saw_smoke, "Impulse 12E UNLOCKED emits deck battery smoke at >=82C")
		check(saw_ev6 and bool(sim.get_telemetry_dict().get("battery_thermal_cutoff", false)),
			"Impulse 12E UNLOCKED trips BMS thermal cutoff (event 6) at >=96C (t=%.1fs, peak=%.1fC)" % [t_ev6, max_temp])

		# 2c. Stop and let pack cool back below 70C -> BMS cutoff clears automatically (event 7)!
		sim.set_throttle(0.0); sim.set_brake(1.0)
		var saw_ev7 := false
		for _s in 120: # up to 60s cooling
			sim.step_exact_substeps(1000)
			if sim.pop_battery_event() == 7:
				saw_ev7 = true
				break
		var td_cool: Dictionary = sim.get_telemetry_dict()
		check(saw_ev7 and not bool(td_cool.get("battery_thermal_cutoff", true)),
			"Impulse 12E cools below 70C and restores power automatically (T=%.1fC, ev7=%s)" % [float(td_cool.get("battery_temp_c", 0.0)), str(saw_ev7)])

		# 2d. Fault trigger + Cool button
		check(sim.trigger_vehicle_fault("battery_overheat") and bool(sim.get_telemetry_dict().get("battery_thermal_cutoff", false)),
			"Faults trigger 'battery_overheat' trips BMS cutoff immediately")
		sim.cool_engine_to_ambient()
		check(not bool(sim.get_telemetry_dict().get("battery_thermal_cutoff", true)) and float(sim.get_telemetry_dict().get("battery_temp_c", 99.0)) < 30.0,
			"cool_engine_to_ambient() resets overheated EV battery back to ambient")

	print("\n=== RESULT: %d PASSED, %d FAILED ===" % [_passed, _failed])
	quit(0 if _failed == 0 else 1)
