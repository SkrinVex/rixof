extends SceneTree
## Cars and posts must stop a car: nobody drives through the side of another car or through a pole.
## Full physics: the rammer never gets its centre past the struck car's, both are bent, the struck car is pushed.
## Lite: the struck car takes its share of the impulse instead of standing like a concrete block.
##     godot4 --headless --path godot_project -s res://tests/test_car_to_car.gd

const V := "res://assets/vehicles/"
const S86 := V + "kurogane_s86/kurogane_s86_gt.truck"
const K250 := V + "kurogane_k250/kurogane_k250_stock.truck"
const S13 := V + "kurogane_s13/kurogane_s13_street.truck"
const E36 := V + "kurogane_e36/kurogane_e36_street.truck"
var s: Node
var failures := 0


func check(ok: bool, what: String) -> void:
	print(("  ok    " if ok else "  FAIL  ") + what)
	if not ok:
		failures += 1


func cfg(n: String) -> String:
	return FileAccess.get_file_as_string("res://assets/config/%s.cfg" % n)


func go(lite: bool) -> void:
	if lite: s.step_simulation(1.0 / 60.0)
	else: s.step_exact_substeps(33)


## A car at speed on a flat plain
func rush(car: String, kmh: float, lite: bool) -> Vector3:
	if s: s.free()
	s = ClassDB.instantiate("RoRSimulationNode")
	s.init_world(cfg("ground_models"), cfg("torque_models"), cfg("inertia_models"))
	s.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	s.load_vehicle_from_text(FileAccess.get_file_as_string(car), car)
	s.set_physics_detail(1 if lite else 0)
	s.set_engine_running(true)
	s.set_ignition_contact(true)
	s.set_parking_brake(true)
	for i in 60: go(lite)
	s.set_parking_brake(false)
	s.set_gearbox_mode(0)
	for i in 3000:
		if s.get_speed_kmh() >= kmh: break
		s.set_throttle(1.0)
		go(lite)
	s.set_throttle(0.0)
	check(s.get_speed_kmh() >= kmh - 1.0, "reaches %d km/h" % kmh)
	var d: Vector3 = s.get_vehicle_direction()
	d.y = 0
	return d.normalized()


func ram(a: String, b: String, kmh: float, lite: bool) -> void:
	print("%s into the side of %s, %d km/h%s" % [a.get_file(), b.get_file(), kmh, ", lite" if lite else ""])
	var d := rush(a, kmh, lite)
	var at: Vector3 = s.get_vehicle_position() + d * (12.0 + kmh / 3.6 * 0.35)
	at.y = 0
	s.spawn_additional_vehicle_at(FileAccess.get_file_as_string(b), b, at, atan2(-d.z, d.x) + PI / 2)
	s.set_active_vehicle(0)
	var b0: Vector3 = s.get_vehicle_position_for(1)
	var deepest := -INF
	var hit := -1
	for i in 150:
		go(lite)
		var rel: float = (s.get_vehicle_position_for(0) - s.get_vehicle_position_for(1)).dot(d)
		if hit < 0 and rel > -3.0: hit = i
		if hit < 0 or i < hit + 30: deepest = maxf(deepest, rel)
	var pushed: float = (s.get_vehicle_position_for(1) - b0).dot(d)
	check(deepest < -0.4, "does not go through (centres %.1f m apart at the closest)" % -deepest)
	check(pushed > kmh * 0.03, "the struck car is pushed away (%.1f m)" % pushed)
	if not lite:
		var bent_a: int = s.get_deformed_beam_count()
		s.set_active_vehicle(1)
		check(bent_a > 10 and s.get_deformed_beam_count() > 10, "both are bent (%d and %d beams)" % [bent_a, s.get_deformed_beam_count()])


func pole(a: String, kmh: float, off: float, lite: bool) -> void:
	print("%s into a 28 cm pole, %d km/h, %.2f m off centre%s" % [a.get_file(), kmh, off, ", lite" if lite else ""])
	var d := rush(a, kmh, lite)
	var at: Vector3 = s.get_vehicle_position() + d * 10.0 + d.cross(Vector3.UP) * off
	at.y = 0
	s.add_terrain_collision_box(at, Vector3(0, rad_to_deg(atan2(d.x, d.z)), 0), Vector3(-0.14, -1, -0.14), Vector3(0.14, 4, 0.14),
		Vector3.ZERO, false, false, Vector3.ONE, "concrete")
	var deepest := -INF
	for i in 40:
		go(lite)
		var rel: Vector3 = s.get_vehicle_position() - at
		if absf(rel.dot(d.cross(Vector3.UP))) < 0.9: # beyond that the car swings round the pole, not through it
			deepest = maxf(deepest, rel.dot(d))
	check(deepest < -0.4, "stops at the pole (centre %.1f m before it)" % -deepest)


func _initialize() -> void:
	for lite in [false, true]:
		for v in [60.0, 100.0]:
			ram(K250, S86, v, lite)
			ram(S86, K250, v, lite)
		ram(S13, S13, 140.0, lite)
		for off in [0.0, 0.35]:
			pole(S86, 100.0, off, lite)
			pole(K250, 150.0, off, lite)
			pole(E36, 150.0, off, lite)
	print("car to car: failures=%d" % failures)
	quit(1 if failures else 0)
