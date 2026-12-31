extends SceneTree

# Regression test covering:
# 1. Sever PM-810 (m01/m02/m03) high-speed stability (< 6 mm bounce @ 60+ km/h) + auto-retract Support_leg on coupling
# 2. Interactive Lava (sinking, tyre overheat/burst, ignition, rescue window before explosion, and full detonation)
# 3. Universal Motorcycle Wheelies on Vega 350 & Buran 650 Solo (lift, balance hold, clean touchdown)

var checks: int = 0
var failures: int = 0

func check(cond: bool, msg: String) -> void:
	checks += 1
	if cond:
		print("[PASS] ", msg)
	else:
		failures += 1
		print("[FAIL] ", msg)

func _initialize() -> void:
	_run.call_deferred()

func _make_sim() -> Node:
	var sim = ClassDB.instantiate("RoRSimulationNode")
	root.add_child(sim)
	var h := PackedFloat32Array([0.0, 0.0, 0.0, 0.0])
	sim.load_custom_terrain(4096.0, 100.0, 4096.0, Vector3(2000, 0.0, 2000), -9.81, 2, 2, h)
	return sim

func _test_pm810() -> void:
	print("=== [1/3] PM-810 Trailer Stability & Auto-Retract Support Leg ===")
	var car_txt := FileAccess.get_file_as_string("res://assets/official/vehicles/sever107/sever107tow.truck")
	for pair in [
		["m01", "res://assets/official/vehicles/sever_pm810/m01.trailer"],
		["m02", "res://assets/official/vehicles/sever_pm810/m02.trailer"],
		["m03", "res://assets/official/vehicles/sever_pm810/m03.trailer"],
	]:
		var sim = _make_sim()
		var tr_txt := FileAccess.get_file_as_string(pair[1])
		sim.set_vehicle_spawn_point(Vector3(2000, 0.3, 2000), 0.0)
		sim.load_vehicle_from_text(car_txt, "sever107tow.truck")
		var tr: int = sim.spawn_additional_vehicle_at(tr_txt, pair[1].get_file(), Vector3(2004.5, 0.3, 2000), 0.0)
		for _i in range(45): sim.step_simulation(1.0 / 60.0)
		sim.arm_or_lock_all_couplers()
		for _i in range(150): sim.step_simulation(1.0 / 60.0) # 2.5s for Support_leg to auto-retract
		var ci: Array = sim.get_coupler_infos()
		var legs_ext := true
		for info in ci:
			if int(info.get("actor_idx", -1)) == tr:
				legs_ext = bool(info.get("legs_extended", true))
				break
		check(not legs_ext, "PM-810 %s Support_leg auto-retracted on coupling" % pair[0])

		sim.set_active_vehicle(0)
		sim.set_throttle(1.0)
		for _i in range(480): sim.step_simulation(1.0 / 60.0)
		var ys := []
		for _i in range(120):
			sim.step_simulation(1.0 / 60.0)
			ys.append(sim.get_vehicle_position_for(tr).y)
		var dy_mm: float = (ys.max() - ys.min()) * 1000.0
		var spd: float = sim.get_speed_kmh()
		check(spd > 50.0 and dy_mm < 6.0, "PM-810 %s smooth at %.1f km/h (dy=%.2f mm < 6 mm)" % [pair[0], spd, dy_mm])
		sim.queue_free()
		await process_frame

func _test_lava() -> void:
	print("=== [2/3] Caldera Island Interactive Lava ===")
	# Build a simple flat lava sheet at y = 2.0 above terrain y = 0.0 using Caldera's actual lavariver.rormesh
	# AND test real Caldera Island lava coordinates!
	var sim = ClassDB.instantiate("RoRSimulationNode")
	root.add_child(sim)
	var h := PackedFloat32Array([0.0, 0.0, 0.0, 0.0])
	sim.load_custom_terrain(4096.0, 100.0, 4096.0, Vector3(1235.0, 0.0, 465.0), -9.81, 2, 2, h)
	var lava_bytes: PackedByteArray = load("res://scripts/ModImporter.gd").read_bytes("res://assets/terrains/caldera_island/meshes/lavariver.rormesh")
	check(lava_bytes.size() > 100, "Caldera lavariver.rormesh loaded (%d bytes)" % lava_bytes.size())
	# Place Caldera lava lake (y ~ 93.0) shifted down by -91.2 so lava surface is at y ~ 1.8m above flat bedrock y = 0.0
	sim.add_terrain_collision_mesh(lava_bytes, Vector3(0.0, -91.2, 0.0), Vector3.ZERO, Vector3.ONE, true, "lava")

	var car_txt := FileAccess.get_file_as_string("res://assets/official/vehicles/sever107/sever107.truck")
	# Test A: Stay in lava -> sink, warning toast, tyres burst, fire ignites, explodes around ~8-10s
	sim.set_vehicle_spawn_point(Vector3(1235.0, 2.3, 465.0), 0.0)
	sim.load_vehicle_from_text(car_txt, "sever107.truck")
	var got_warn := false
	var min_y := 999.0
	var burst_t := -1.0
	var fire_t := -1.0
	var explode_t := -1.0
	for step_i in range(720): # 12.0s
		sim.step_simulation(1.0 / 60.0)
		var t_sec := float(step_i + 1) / 60.0
		if sim.pop_flood_event() == 4:
			got_warn = true
		var py: float = sim.get_vehicle_position_for(0).y
		min_y = minf(min_y, py)
		var tel: Dictionary = sim.get_telemetry_dict()
		if fire_t < 0.0 and float(tel.get("fire_intensity", 0.0)) > 0.30:
			fire_t = t_sec
		if burst_t < 0.0:
			var ws: Array = sim.get_wheel_states_for(0)
			for w in ws:
				if bool(w.get("shredded", false)) or bool(w.get("punctured", false)):
					burst_t = t_sec
					break
		if explode_t < 0.0 and bool(tel.get("exploded", false)):
			explode_t = t_sec
			break
	check(got_warn, "Lava entry emits HUD warning event (flood_ev == 4)")
	check(min_y < 1.35, "Vehicle sinks deeply into molten lava (min_y=%.2f m < lava surface 1.80 m)" % min_y)
	check(burst_t > 0.5 and burst_t < 4.5, "Tyres overheat and burst in lava (burst_t=%.2fs)" % burst_t)
	check(fire_t > 0.5 and fire_t < 4.5, "Vehicle catches fire in lava (fire_t=%.2fs)" % fire_t)
	check(explode_t >= 5.5 and explode_t <= 11.5, "Vehicle explodes after rescue window in lava (explode_t=%.2fs)" % explode_t)

	# Test B: Rescue window — pull vehicle OUT of lava at t = 3.5s (burning, tyres popped) -> MUST NOT explode!
	sim.teleport_active_vehicle(Vector3(1235.0, 2.3, 465.0), 0.0, true)
	for _i in range(210): # 3.5s in lava
		sim.step_simulation(1.0 / 60.0)
	var tel_mid: Dictionary = sim.get_telemetry_dict()
	check(float(tel_mid.get("fire_intensity", 0.0)) > 0.25 and not bool(tel_mid.get("exploded", false)),
		"At 3.5s in lava vehicle is burning (%.2f) but has not exploded yet" % float(tel_mid.get("fire_intensity", 0.0)))
	# Pull out onto dry rock (200m away from lava)
	sim.teleport_active_vehicle(Vector3(1000.0, 0.5, 465.0), 0.0, false)
	for _i in range(480): # 8.0s after rescue
		sim.step_simulation(1.0 / 60.0)
	var tel_post: Dictionary = sim.get_telemetry_dict()
	check(not bool(tel_post.get("exploded", false)), "Rescued vehicle pulled out before explosion does NOT explode")
	sim.queue_free()
	await process_frame

func _test_bike_wheelie(label: String, path: String) -> void:
	var sim = _make_sim()
	var txt := FileAccess.get_file_as_string(path)
	sim.set_vehicle_spawn_point(Vector3(2000, 0.35, 2000), 0.0)
	sim.load_vehicle_from_text(txt, path.get_file())
	sim.set_active_vehicle(0)
	check(sim.is_bike_for(0), "%s recognized as ;rixof_bike" % label)
	for _i in range(45): sim.step_simulation(1.0 / 60.0)
	# Roll forward to ~25 km/h then pull wheelie!
	sim.set_throttle(0.85)
	for _i in range(75): sim.step_simulation(1.0 / 60.0)
	sim.set_bike_wheelie(1.0)
	sim.set_throttle(0.95)
	var max_pitch := -99.0
	var held_frames := 0
	var over_flipped := false
	for _i in range(180): # 3.0s wheelie hold
		sim.step_simulation(1.0 / 60.0)
		var p_deg: float = sim.get_bike_pitch_deg_for(0)
		max_pitch = maxf(max_pitch, p_deg)
		if p_deg >= 20.0 and p_deg <= 56.0:
			held_frames += 1
		if p_deg > 72.0:
			over_flipped = true
	check(max_pitch >= 24.0 and not over_flipped, "%s lifts clean wheelie (max_pitch=%.1f deg, over_flipped=%s)" % [label, max_pitch, str(over_flipped)])
	check(held_frames >= 60, "%s holds sustained balanced wheelie (%d frames >= 20 deg)" % [label, held_frames])
	# Release wheelie -> smooth landing!
	sim.set_bike_wheelie(0.0)
	sim.set_throttle(0.35)
	for _i in range(120): sim.step_simulation(1.0 / 60.0)
	var land_pitch: float = absf(sim.get_bike_pitch_deg_for(0))
	check(land_pitch < 10.0, "%s touches down cleanly after wheelie release (pitch=%.1f deg)" % [label, land_pitch])
	sim.queue_free()
	await process_frame

func _run() -> void:
	await _test_pm810()
	await _test_lava()
	print("=== [3/3] Universal Motorcycle Wheelies ===")
	await _test_bike_wheelie("Vega 350", "res://assets/official/vehicles/vega350/vega350.truck")
	await _test_bike_wheelie("Buran 650 Solo", "res://assets/official/vehicles/buran650/buran.truck")
	print("=============================================")
	print("SUMMARY: %d/%d checks passed (%d failed)" % [checks - failures, checks, failures])
	quit(0 if failures == 0 else 1)
