extends SceneTree
## Two-wheelers (`;rixof_bike`): stand, go straight, lean into the turn, brake, reverse, fall and get up. No scene needed.
## `-- path.truck` tests another motorcycle; `-- lite` only the LITE physics.
const TRUCK := "res://assets/official/vehicles/vega350/vega350.truck"
const START := Vector3(2048, 0, 2048)
var sim: RoRSimulationNode
var lite := false
var truck := TRUCK
var failures := 0


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", "LITE " if lite else "FULL ", label)
	if not ok:
		failures += 1


func config(file: String) -> String:
	return FileAccess.get_file_as_string("res://assets/config/%s.cfg" % file)


func fresh() -> void:
	if sim != null:
		sim.free()
	sim = RoRSimulationNode.new()
	sim.init_world(config("ground_models"), config("torque_models"), config("inertia_models"))
	sim.load_custom_terrain(4096, 1, 4096, START, -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	sim.load_vehicle_from_text(FileAccess.get_file_as_string(truck), TRUCK)
	sim.set_physics_detail(1 if lite else 0)
	sim.set_parking_brake(true)
	sim.set_engine_running(true)
	sim.set_ignition_contact(true)
	step(1.0)
	sim.set_parking_brake(false)
	sim.set_gearbox_mode(0)


func step(seconds: float) -> void:
	if lite:
		for i in int(round(seconds * 60)):
			sim.step_simulation(1.0 / 60)
	else:
		sim.step_exact_substeps(int(round(seconds * 2000)))


## Degrees to the right.
func lean() -> float:
	var right := sim.get_vehicle_direction().cross(Vector3.UP).normalized()
	return rad_to_deg(atan2(sim.get_vehicle_up().dot(right), sim.get_vehicle_up().y))


func ride(seconds: float, kmh: float, steer: float) -> Dictionary:
	var out := {"worst": 0.0, "turned": 0.0, "last": 0.0}
	var before: Vector3 = sim.get_vehicle_direction()
	for i in int(seconds / 0.02):
		sim.set_steering(steer)
		sim.set_throttle(clampf((kmh - sim.get_speed_kmh()) * 0.15 + 0.15, 0, 1))
		step(0.02)
		var now: Vector3 = sim.get_vehicle_direction()
		out.turned += rad_to_deg(Vector2(before.x, before.z).angle_to(Vector2(now.x, now.z)))
		before = now
		out.worst = maxf(out.worst, absf(lean()))
	out.last = lean()
	return out


func reach(kmh: float) -> void:
	fresh()
	for i in 60:
		if sim.get_speed_kmh() >= kmh:
			return
		ride(0.5, kmh + 3, 0.0)


func _initialize() -> void:
	var only_lite := false
	for a in OS.get_cmdline_user_args():
		if a == "lite":
			only_lite = true
		else:
			truck = a
	if not FileAccess.file_exists(truck):
		print("SKIP: no motorcycle in this checkout")
		quit(0)
		return
	for l in ([true] if only_lite else [false, true]):
		lite = l
		run()
		if truck == TRUCK:
			riders()
	sim.free()
	print("failures: ", failures)
	quit(1 if failures else 0)


func run() -> void:
	fresh()
	step(5.0)
	check(absf(lean()) < 3.0 and absf(sim.get_speed_kmh()) < 1.0, "stands (%.1f deg)" % lean())
	var r := ride(8.0, 200, 0.0)
	check(r.worst < 6.0 and absf(r.turned) < 5.0, "goes straight under full throttle (%.1f deg, turned %.1f)" % [r.worst, r.turned])
	check(sim.get_speed_kmh() > 35.0, "picks up speed (%.0f km/h in 8 s)" % sim.get_speed_kmh())

	for v: float in [30.0, 50.0, 70.0, 90.0]:
		for steer: float in [1.0, -1.0, 0.5]:
			reach(v)
			r = ride(3.0, v, steer)
			var deepest: float = r.last * signf(steer)
			var label := "%d km/h, steering %.1f: leans %.0f deg into the turn, turned %.0f" % [v, steer, deepest, r.turned]
			check(deepest > (8.0 if steer == 0.5 else 15.0) and r.worst < 60.0 and r.turned * steer > 3.0, label)
			r = ride(2.5, v, 0.0)
			check(absf(r.last) < 25.0 and r.worst < 60.0, "   comes back up (%.0f deg)" % r.last)
	# High-speed (110 km/h) turning on BOTH terrain and mesh road slab, plus rapid L->R chicane:
	# pressing LEFT must always lean & turn LEFT (never invert to RIGHT).
	for on_mesh: bool in [false, true]:
		for steer: float in [-1.0, 1.0]:
			fresh()
			if on_mesh:
				sim.add_terrain_collision_box(Vector3(START.x, 0.0, START.z), Vector3.ZERO, Vector3(-1500, -1.0, -1500), Vector3(1500, 0.08, 1500), Vector3.ZERO, false, false, Vector3.ONE, "asphalt")
			for i in 120:
				if sim.get_speed_kmh() >= 108.0:
					break
				ride(0.2, 115.0, 0.0)
			r = ride(2.5, 110.0, steer)
			var hs_deepest: float = r.last * signf(steer)
			var surf := "mesh" if on_mesh else "terrain"
			check(hs_deepest > (20.0 if lite else 28.0) and r.worst < 60.0 and r.turned * steer > 18.0, "110 km/h (%s), steer %.1f: leans %.0f deg, turned %.0f" % [surf, steer, hs_deepest, r.turned])
			var r_rev := ride(2.0, 110.0, -steer)
			check(r_rev.last * signf(-steer) > (18.0 if lite else 24.0) and r_rev.turned * (-steer) > (4.5 if lite else 10.0), "   110 km/h (%s) chicane reversal: leans %.0f deg, turned %.0f" % [surf, r_rev.last * signf(-steer), r_rev.turned])
	reach(50.0)
	r = ride(2.0, 50, 1.0)
	check(r.worst > (25.0 if lite else 35.0), "deep lean at 50 km/h (%.0f deg)" % r.worst)

	# A long turn: the tail must not begin to wag and spoil the lean.
	for v: float in [15.0, 25.0, 40.0, 70.0]:
		reach(v)
		ride(2.0, v, 1.0)
		var least := 90.0
		var turned := 0.0
		for i in 8:
			turned += ride(0.5, v, 1.0).turned
			least = minf(least, lean())
		check(least > (20.0 if v < 20.0 or lite else 28.0) and turned > (60.0 if v > 60.0 else 110.0) * (0.8 if lite else 1.0), "%d km/h, held turn: never less than %.0f deg, turned %.0f in 4 s" % [v, least, turned])

	reach(60.0)
	sim.set_throttle(0.0)
	sim.set_brake(1.0)
	var worst := 0.0
	var t := 0.0
	while sim.get_speed_kmh() > 1.0 and t < 12.0:
		step(0.05)
		t += 0.05
		worst = maxf(worst, absf(lean()))
	step(2.0)
	check(worst < 12.0 and t < 6.0 and absf(lean()) < 5.0, "full braking from 60: stops upright in %.1f s (%.0f deg)" % [t, worst])

	reach(45.0)
	ride(1.0, 45, 0.6)
	sim.set_throttle(0.0)
	sim.set_brake(0.5)
	worst = 0.0
	for i in 80:
		step(0.05)
		worst = maxf(worst, absf(lean()))
	check(worst < 60.0 and absf(lean()) < 9.0, "braking in a turn (worst %.0f, then %.0f deg at %.0f km/h)" % [worst, lean(), sim.get_speed_kmh()])

	fresh()
	sim.set_reverse(true)
	r = ride(3.0, 6, 0.0)
	check(r.worst < 10.0, "reverse (%.0f deg)" % r.worst)

	# A kerb 12 cm high, straight across.
	fresh()
	var ahead: Vector3 = sim.get_vehicle_direction()
	var at: Vector3 = sim.get_vehicle_position() + ahead * 45.0
	sim.add_terrain_collision_box(Vector3(at.x, 0, at.z), Vector3.ZERO, Vector3(-2, 0, -10), Vector3(2, 0.12, 10), Vector3.ZERO, false, false, Vector3.ONE, "concrete")
	r = ride(8.0, 35, 0.0)
	check(r.worst < 45.0 and absf(r.last) < 8.0 and sim.get_speed_kmh() > 25.0, "over a kerb at 35 km/h (worst %.0f, then %.0f deg)" % [r.worst, r.last])

	# Into the end of a wall: the bike falls, then the rider picks it up and rides away.
	fresh()
	at = sim.get_vehicle_position() + ahead * 60.0
	var side := ahead.cross(Vector3.UP)
	at += side * 0.5
	sim.add_terrain_collision_box(Vector3(at.x, 0, at.z), Vector3.ZERO, Vector3(-0.35, 0, -0.35), Vector3(0.35, 0.8, 0.35), Vector3.ZERO, false, false, Vector3.ONE, "concrete")
	r = ride(7.0, 60, 0.0)
	check(sim.get_vehicle_position().distance_to(at) < 25.0 or r.worst > 30.0, "hits the wall (%.0f deg)" % r.worst)
	sim.set_throttle(0.0)
	sim.set_steering(0.0)
	step(4.0)
	var lying := lean()
	sim.set_brake(0.0)
	r = ride(6.0, 15, 0.5)
	print("     after the crash: worst %.0f, lay at %.0f, then %.0f deg, %.0f km/h, broken %d" % [r.worst, lying, r.last, sim.get_speed_kmh(), sim.get_broken_beam_count()])
	check(absf(r.last) < 35.0, "upright again after a crash")
	sim.reset_vehicle()
	step(1.0)
	check(absf(lean()) < 4.0, "stands after a reset")


## Use the default global belt preference. An open saddle must override it for both seats.
func riders() -> void:
	fresh()
	check(sim.spawn_dummy(0, 0) >= 0 and sim.spawn_dummy(0, 1) >= 0, "two riders seated")
	ride(5.0, 45, 0.0)
	sim.set_throttle(0.0)
	sim.set_brake(1.0)
	for i in 150:
		step(0.02)
	for st: Dictionary in sim.get_dummy_states():
		check(not st.belted and not st.has_cabin and not st.ejected, "%s stays on under braking" % st.seat_label)
	fresh()
	sim.spawn_dummy(0, 0)
	sim.spawn_dummy(0, 1)
	var wall := sim.get_vehicle_position() + sim.get_vehicle_direction() * 38.0
	wall.y = 0.0
	sim.add_terrain_collision_box(wall, Vector3.ZERO, Vector3(-1.5, -1, -6), Vector3(1.5, 0.72, 6), Vector3.ZERO, false, false, Vector3.ONE, "concrete")
	sim.set_throttle(1.0)
	var peak := 0.0
	for i in 480:
		step(0.02)
		peak = maxf(peak, sim.get_speed_kmh())
		if sim.get_dummy_states()[0].ejected:
			break
	check(peak > 35.0, "no early ejection (%.0f km/h)" % peak)
	sim.set_throttle(0.0)
	for i in 135:
		step(0.02)
	for st: Dictionary in sim.get_dummy_states():
		var pelvis: Vector3 = st.nodes[0]
		check(st.ejected and not st.ragdoll_in_cabin and pelvis.distance_to(sim.get_vehicle_position()) > 1.0, "%s leaves the saddle" % st.seat_label)
		check(pelvis.is_finite() and pelvis.y >= 0.10, "%s stays above the ground" % st.seat_label)
	sim.reset_vehicle()
	step(0.02)
	check(sim.get_dummy_states().size() == 2 and sim.get_dummy_states().all(func(st): return not st.ejected), "reset seats both riders again")
