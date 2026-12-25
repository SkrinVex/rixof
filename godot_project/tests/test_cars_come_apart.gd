extends SceneTree
## Two cars that crashed into each other come apart again: neither hooks into the other through a gap of its skin.
## The other car stands on its brakes, the first is pulled back as hard as it could drive. Crushed metal may still catch now and
## then, so what counts is how often. `-- path.truck [path.truck]` tests other vehicles.
##     godot4 --headless --path godot_project -s res://tests/test_cars_come_apart.gd
const F82 := "res://assets/vehicles/kurogane_f82/kurogane_f82_street.truck"
const SPEEDS := [80.0, 90.0, 100.0, 115.0]
const PULL := 0.08                      # of the hand that drags nodes: some 14 kN
var s: Node
var failures := 0


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func cfg(n: String) -> String:
	return FileAccess.get_file_as_string("res://assets/config/%s.cfg" % n)


## First and last point of a car along a line
func span(car: int, along: Vector3) -> Vector2:
	var out := Vector2(INF, -INF)
	for p: Vector3 in s.get_grabbable_nodes_for(car):
		out = Vector2(minf(out.x, p.dot(along)), maxf(out.y, p.dot(along)))
	return out


## [how deep the one was in the other at the worst, whether they are apart in the end]
func crash(a: String, b: String, kmh: float, turned: float) -> Array:
	if s: s.free()
	s = ClassDB.instantiate("RoRSimulationNode")
	s.init_world(cfg("ground_models"), cfg("torque_models"), cfg("inertia_models"))
	s.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	s.load_vehicle_from_text(FileAccess.get_file_as_string(a), a)
	s.set_physics_detail(0)
	s.set_engine_running(true)
	s.set_ignition_contact(true)
	s.set_gearbox_mode(0)
	s.set_parking_brake(false)
	s.step_exact_substeps(600)
	for i in 4000:
		if s.get_speed_kmh() >= kmh: break
		s.set_throttle(1.0)
		s.step_exact_substeps(20)
	var d: Vector3 = s.get_vehicle_direction()
	d.y = 0
	d = d.normalized()
	var at: Vector3 = s.get_vehicle_position() + d * (12.0 + kmh / 3.6 * 0.3)
	at.y = 0
	s.spawn_additional_vehicle_at(FileAccess.get_file_as_string(b), b, at, atan2(-d.z, d.x) + turned)
	s.set_active_vehicle(0)
	var deepest := 0.0
	for i in 150:
		s.set_throttle(0.0)
		s.step_exact_substeps(20)
		deepest = maxf(deepest, span(0, d).y - span(1, d).x)
	for i in 100:
		s.ai_drive(1, 0.0, 1.0, 0.0, 0)
		s.step_exact_substeps(20)
	var from: Vector3 = s.get_vehicle_position_for(0)
	for i in 200:
		s.ai_drive(1, 0.0, 1.0, 0.0, 0)
		s.set_node_grab(0, 10, from - d * 12.0 + Vector3.UP * 0.4, PULL)     # 10: the frame at the rear axle
		s.step_exact_substeps(20)
	return [deepest, span(0, d).y < span(1, d).x]


func _initialize() -> void:
	var cars := OS.get_cmdline_user_args()
	var a: String = cars[0] if cars.size() > 0 else F82
	var b: String = cars[1] if cars.size() > 1 else a
	for kind in [["head on", 0.0, 0.7], ["from behind", PI, 0.9], ["into the side", PI / 2, 1.2]]:
		var depths := []
		var apart := 0
		for v in SPEEDS:
			var r := crash(a, b, v, kind[1])
			depths.append(r[0])
			apart += int(r[1])
		check(apart >= SPEEDS.size() - 2, "%s, %d-%d km/h: apart again %d times of %d" % [kind[0], SPEEDS[0], SPEEDS[-1], apart, SPEEDS.size()])
		check(depths.max() < kind[2], "   not deeper in the other car than %.2f m" % depths.max())
	print("failures: ", failures)
	quit(1 if failures else 0)
