extends SceneTree
## Engine flooding / hydrolock / bow wave / fire put out by water on the proving ground.
## Run: godot4 --rendering-driver opengl3 --path godot_project -s tests/test_engine_flood.gd (xvfb-run for headless)

var fails := 0
var main
var sim

func _initialize() -> void:
	call_deferred("_run")

func _wait(n: int) -> void:
	for _i in n:
		await process_frame

func ok(c: bool, m: String) -> void:
	print(("  [PASS] " if c else "  [FAIL] ") + m)
	if not c:
		fails += 1

func step(sec: float) -> void:
	for _i in int(sec * 60.0):
		sim.step_simulation(1.0 / 60.0)

func fs() -> Dictionary:
	return sim.get_flood_state_for(sim.get_active_vehicle_index())

func tel() -> Dictionary:
	return sim.get_telemetry_dict()

func start_engine() -> bool:
	sim.set_ignition_contact(true)
	sim.set_starter(true)
	for _i in 300:
		sim.step_simulation(1.0 / 60.0)
		if sim.is_engine_running():
			break
	sim.set_starter(false)
	return sim.is_engine_running()

func spawn(id: String) -> void:
	main._clear_all_vehicle_slots()
	for i in main.VEHICLE_CATALOG.size():
		if str(main.VEHICLE_CATALOG[i].get("id")) == id:
			main.selected_vehicle_idx = i
			main.selected_config_idx = 0
			main._load_initial_vehicle()
			break
	sim.set_water_level(false, 0.0)
	step(2.0)

func _run() -> void:
	main = (load("res://scenes/Main.tscn") as PackedScene).instantiate()
	root.add_child(main)
	await _wait(12)
	main.boot_splash.skip_immediately()
	main.hardware_notice.skip_immediately()
	main._set_app_state(main.AppState.PLAYING)
	await _wait(6)
	sim = main.sim_node
	main.set_process(false)
	main.set_physics_process(false)

	for vid in ["sever107", "kurogane_s86"]:
		print("== ", vid)
		spawn(vid)
		var f := fs()
		var ip: Vector3 = f.get("intake_pos", Vector3.ZERO)
		var ground: float = sim.get_vehicle_position().y
		print("  intake ", ip, " vehicle y ", ground, " snorkel ", f.get("snorkel"))
		ok(bool(f.get("has_intake", false)), "intake found")
		var floor_y: float = ip.y - 0.65

		# A. idle, water rises above the intake -> stall, no hydrolock; drain + crank -> starts again
		ok(start_engine(), "engine starts dry")
		sim.set_water_level(true, ip.y - 0.25)
		step(3.0)
		ok(sim.is_engine_running(), "runs with water 25 cm below the intake")
		sim.set_water_level(true, ip.y + 0.08)
		var ev := 0
		for _i in 240:
			sim.step_simulation(1.0 / 60.0)
			var e: int = sim.pop_flood_event()
			if e != 0:
				ev = e
		f = fs()
		print("  idle submerge: ev=", ev, " running=", sim.is_engine_running(), " water=", f.get("intake_water"), " hydro=", f.get("hydrolocked"))
		ok(ev == 1 and not sim.is_engine_running() and not bool(f.get("hydrolocked")), "idle: stalls, no hydrolock")
		ok(not start_engine(), "will not start with the intake under water")
		sim.set_water_level(true, floor_y)
		step(1.0)
		# crank until it catches
		sim.set_ignition_contact(true)
		sim.set_starter(true)
		var t_crank := 0.0
		while t_crank < 15.0 and not sim.is_engine_running():
			step(0.25)
			t_crank += 0.25
		sim.set_starter(false)
		print("  restarted after ", t_crank, " s of cranking")
		ok(sim.is_engine_running() and t_crank >= 1.5, "wet engine catches after cranking (%.1f s)" % t_crank)

		# B. high revs -> hydrolock
		sim.set_water_level(false, 0.0)
		step(1.0)
		if not sim.is_engine_running():
			start_engine()
		sim.set_parking_brake(false)
		for _k in 600:
			sim.set_throttle(1.0)
			sim.step_simulation(1.0 / 60.0)
			if float(tel().get("speed_kmh", 0.0)) > 30.0:
				break
		var t: Dictionary = tel()
		print("  rpm before ", t.get("rpm"))
		ip = fs().get("intake_pos", ip)
		sim.set_water_level(true, ip.y + 0.1)
		ev = 0
		for _i in 180:
			sim.step_simulation(1.0 / 60.0)
			var e2: int = sim.pop_flood_event()
			if e2 != 0:
				ev = e2
		sim.set_throttle(0.0)
		f = fs()
		ok(ev == 2 and bool(f.get("hydrolocked")) and not sim.is_engine_running(), "full throttle: hydrolock (ev=%d)" % ev)
		sim.set_water_level(true, floor_y)
		step(6.0)
		ok(not start_engine(), "hydrolocked engine does not start after drying")

	# C. bow wave: same depth, slow vs fast
	print("== dry acceleration check")
	spawn("sever107")
	start_engine()
	sim.set_parking_brake(false)
	sim.set_throttle(1.0)
	step(5.0)
	sim.set_throttle(0.0)
	print("  dry 5 s full throttle: ", tel().get("speed_kmh"), " km/h gear ", tel().get("gear"))
	print("== bow wave (sever107)")
	for speed_case in [["slow", 5.0], ["fast", 35.0]]:
		spawn("sever107")
		var ip2: Vector3 = fs().get("intake_pos", Vector3.ZERO)
		start_engine()
		sim.set_parking_brake(false)
		# get up to speed on dry ground, then the car hits a river 25 cm below its intake
		var target: float = float(speed_case[1])
		for _k in 900:
			var kmh: float = float(tel().get("speed_kmh", 0.0))
			if kmh >= target:
				break
			sim.set_throttle(0.25 if target < 10.0 else 1.0)
			sim.step_simulation(1.0 / 60.0)
		sim.set_throttle(0.15 if target < 10.0 else 0.6)
		var entry_kmh: float = float(tel().get("speed_kmh", 0.0))
		sim.set_water_level(true, ip2.y - 0.25)
		var ev3 := 0
		var max_w := 0.0
		var max_depth := -9.0
		var wet_frames := 0
		for _i in 240:
			sim.step_simulation(1.0 / 60.0)
			var dd: float = float(fs().get("intake_depth", -9.0))
			max_depth = maxf(max_depth, dd)
			if dd > 0.0:
				wet_frames += 1
			max_w = maxf(max_w, float(fs().get("intake_water", 0.0)))
			var e3: int = sim.pop_flood_event()
			if e3 != 0:
				ev3 = e3
		sim.set_throttle(0.0)
		print("  ", speed_case[0], ": entry ", snappedf(entry_kmh, 0.1), " km/h, max intake depth ", snappedf(max_depth, 0.01), " wet frames ", wet_frames, " peak water ", snappedf(max_w, 0.01), " ev=", ev3, " running=", sim.is_engine_running())
		if speed_case[0] == "slow":
			ok(ev3 == 0 and sim.is_engine_running(), "slow entry into a ford 25 cm below the intake: survives")
		else:
			ok(ev3 != 0 or max_w > 0.3, "fast entry into the same ford: bow wave splashes water into the intake")

	# D. fire put out by water
	print("== fire")
	spawn("sever107")
	start_engine()
	sim.ignite_active_vehicle()
	step(2.0)
	var fire0: float = float(tel().get("fire_intensity", 0.0))
	ok(fire0 > 0.05, "burning (%.2f)" % fire0)
	sim.set_water_level(true, sim.get_vehicle_position().y + 1.5)
	var ev4 := 0
	for _i in 300:
		sim.step_simulation(1.0 / 60.0)
		var e4: int = sim.pop_flood_event()
		if e4 == 3:
			ev4 = e4
	var fire1: float = float(tel().get("fire_intensity", 0.0))
	print("  fire after 5 s under water ", fire1, " ev=", ev4)
	ok(fire1 <= 0.001 and ev4 == 3, "fire out in water")

	# E. no water: nothing changes
	spawn("sever107")
	start_engine()
	sim.set_throttle(1.0)
	step(4.0)
	sim.set_throttle(0.0)
	var f5 := fs()
	ok(sim.is_engine_running() and float(f5.get("intake_water", 1.0)) == 0.0 and not bool(f5.get("flooded")), "dry map: no flooding")

	print("FLOOD fails=", fails)
	quit(1 if fails > 0 else 0)
