extends SceneTree
## Automated verification of Ambient Air Temperature (-35..+35 C) & Realistic Cold Start physics (FULL + LITE).
const TRUCK := "res://assets/official/vehicles/sever107/sever107.truck"
const FALLBACK_TRUCK := "res://assets/vehicles/accord/accord.truck"
const START := Vector3(2048, 0, 2048)

var sim: RoRSimulationNode
var failures := 0

func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1

func cfg(file: String) -> String:
	return FileAccess.get_file_as_string("res://assets/config/%s.cfg" % file)

func vehicle_path() -> String:
	return TRUCK if FileAccess.file_exists(TRUCK) else FALLBACK_TRUCK

func fresh(temp_c: float, lite: bool) -> void:
	if sim != null:
		sim.free()
	sim = RoRSimulationNode.new()
	sim.init_world(config("ground_models"), config("torque_models"), config("inertia_models"))
	sim.load_custom_terrain(4096, 1, 4096, START, -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	sim.set_ambient_temp_c(temp_c)
	var path := vehicle_path()
	sim.load_vehicle_from_text(FileAccess.get_file_as_string(path), path)
	sim.set_physics_detail(1 if lite else 0)
	sim.set_parking_brake(true)
	step(0.2, lite)

func config(file: String) -> String:
	return FileAccess.get_file_as_string("res://assets/config/%s.cfg" % file)

func step(seconds: float, lite: bool) -> void:
	var n := int(round(seconds * 60.0))
	for i in range(n):
		sim.step_simulation(1.0 / 60.0)

func run_suite(lite: bool) -> void:
	var tag := "LITE" if lite else "FULL"
	# 1. Warm start (+22 C): instant normal start, cold_factor == 0
	fresh(22.0, lite)
	sim.stop_engine_keep_power()
	step(0.4, lite)
	var td_warm := sim.get_telemetry_dict()
	check(absf(float(td_warm.get("ambient_temp_c", 0.0)) - 22.0) < 0.5, "%s warm ambient = 22C" % tag)
	check(float(td_warm.get("cold_factor", 1.0)) < 0.02, "%s warm cold_factor == 0" % tag)
	sim.set_starter(true)
	var warm_t := 0.0
	while not sim.is_engine_running() and warm_t < 4.0:
		step(0.05, lite)
		warm_t += 0.05
	check(sim.is_engine_running() and warm_t < 1.2, "%s warm start catches fast (%.2fs)" % [tag, warm_t])

	# 2. Freezing cold start (-25 C): slow cranking, coughs, exhaust crank vapor, longer catch, fast idle, warm-up
	fresh(-25.0, lite)
	sim.cool_engine_to_ambient()
	step(0.1, lite)
	var td0 := sim.get_telemetry_dict()
	check(float(td0.get("engine_temp_c", 99.0)) <= -24.0, "%s cold-soaked block temp %.1fC" % [tag, float(td0.get("engine_temp_c", 99.0))])
	check(float(td0.get("cold_factor", 0.0)) > 0.70, "%s cold_factor at -25C = %.2f" % [tag, float(td0.get("cold_factor", 0.0))])
	var idle_base := float(td0.get("idle_rpm", 800.0))

	sim.set_starter(true)
	var cold_t := 0.0
	var max_crank_rpm := 0.0
	var peak_cough := 0.0
	var saw_crank_exhaust := false
	var saw_ev_start := false
	var saw_ev_caught := false
	while not sim.is_engine_running() and cold_t < 12.0:
		step(0.05, lite)
		cold_t += 0.05
		var td := sim.get_telemetry_dict()
		if not bool(td.get("engine_running", false)):
			max_crank_rpm = maxf(max_crank_rpm, float(td.get("rpm", 0.0)))
			peak_cough = maxf(peak_cough, float(td.get("crank_cough", 0.0)))
			for em in sim.get_exhaust_emitters_for(0):
				if bool(em.get("cranking", false)):
					saw_crank_exhaust = true
		var ev := sim.pop_cold_start_event()
		if ev == 1:
			saw_ev_start = true
		elif ev == 2:
			# Starter thermal pause -> retry 2nd attempt!
			sim.set_starter(true)
		elif ev == 3:
			saw_ev_caught = true
	check(sim.is_engine_running() and cold_t > 2.0, "%s -25C cold start catches after heavy cranking (%.2fs)" % [tag, cold_t])
	check(max_crank_rpm > 60.0 and max_crank_rpm < idle_base * 0.75, "%s -25C cranking RPM slow & laboured (%.0f vs idle %.0f)" % [tag, max_crank_rpm, idle_base])
	check(peak_cough > 0.15, "%s -25C cylinder compression coughs occurred (peak %.2f)" % [tag, peak_cough])
	check(saw_crank_exhaust, "%s -25C exhaust emits cold-crank vapor" % tag)
	check(saw_ev_start and saw_ev_caught, "%s -25C cold-start HUD events fired (start=%s caught=%s)" % [tag, saw_ev_start, saw_ev_caught])

	# 3. Post-start fast idle + block warming up
	step(2.5, lite)
	var td_run := sim.get_telemetry_dict()
	var run_rpm := float(td_run.get("rpm", 0.0))
	var warm_block := float(td_run.get("engine_temp_c", -25.0))
	check(run_rpm > idle_base * 1.05, "%s -25C fast-idle choke RPM elevated (%.0f > %.0f)" % [tag, run_rpm, idle_base])
	check(warm_block > -24.0, "%s block warms up while running (-25C -> %.1fC)" % [tag, warm_block])

	# 4. Light throttle assist speeds up -25C catch
	fresh(-25.0, lite)
	sim.cool_engine_to_ambient()
	step(0.1, lite)
	sim.set_throttle(0.28)
	sim.set_starter(true)
	var assist_t := 0.0
	while not sim.is_engine_running() and assist_t < 10.0:
		step(0.05, lite)
		assist_t += 0.05
		if not sim.is_starter_active() and not sim.is_engine_running():
			sim.set_starter(true)
	check(sim.is_engine_running() and assist_t < cold_t, "%s light throttle speeds up -25C catch (%.2fs < %.2fs)" % [tag, assist_t, cold_t])

	# 5. Deep frost (-35 C): starter auto-pauses on 1st try (event 2), then catches cleanly on 2nd try!
	if not lite:
		fresh(-35.0, false)
		sim.cool_engine_to_ambient()
		step(0.1, false)
		sim.set_starter(true)
		var saw_fail := false
		var t35 := 0.0
		while not sim.is_engine_running() and t35 < 14.0:
			step(0.05, false)
			t35 += 0.05
			var ev := sim.pop_cold_start_event()
			if ev == 2:
				saw_fail = true
				sim.set_starter(true)
		check(saw_fail and sim.is_engine_running(), "FULL -35C deep frost fails 1st attempt then catches on 2nd (%.2fs)" % t35)

func _initialize() -> void:
	run_suite(false)
	run_suite(true)
	if sim != null:
		sim.free()
	print("failures: ", failures)
	quit(1 if failures > 0 else 0)
