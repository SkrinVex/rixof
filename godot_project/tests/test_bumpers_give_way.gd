extends SceneTree
## Cars whose bumpers have a shape of their own (crash_cage.py --front-bumper): a light hit dents the bumper first and the frame much less,
## the nose gives way evenly with speed, and the new nodes have not made the car heavier.
##   godot4 --headless --path godot_project -s tests/test_bumpers_give_way.gd [-- car.truck kg ...]
const CARS := {"kurogane_s13/kurogane_s13_street": 1287.7, "kurogane_e36/kurogane_e36_street": 1476.3, "kurogane_s86/kurogane_s86_gt": 1150.7, "kurogane_f82/kurogane_f82_street": 1615.3}   # kg without the crash skin
const FRAME := ["rail_L0", "rail_R0", "center_0"]
var s: Object
var fails := 0

func cfg(n: String) -> String: return FileAccess.get_file_as_string("res://assets/config/%s.cfg" % n)

func check(ok: bool, what: String) -> void:
	print("  PASS: " if ok else "  FAIL: ", what)
	if not ok: fails += 1

func start(path: String) -> void:
	if s: s.free()
	s = ClassDB.instantiate("RoRSimulationNode")
	s.init_world(cfg("ground_models"), cfg("torque_models"), cfg("inertia_models"))
	s.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	s.load_vehicle_from_text(FileAccess.get_file_as_string(path), path)
	s.set_physics_detail(0)
	s.step_exact_substeps(2000)

## Where a node is on the car: forward of the cabin, up, aside.
func on_car(p: PackedVector3Array, i: int) -> Vector3:
	var o := (p[4] + p[5] + p[8] + p[9]) / 4
	var x := (p[4] + p[5] - p[8] - p[9]).normalized()
	var z := (p[4] - p[5]).normalized()
	return Vector3((p[i] - o).dot(x), (p[i] - o).dot(z.cross(x)), (p[i] - o).dot(z))

## Drives at a wall (or a pole 30 cm wide) and says how far the given nodes went in, the furthest of each list, m.
func hit(path: String, kmh: float, pole: bool, lists: Array) -> Array:
	start(path)
	var before := PackedVector3Array(s.get_grabbable_nodes_for(0))
	s.set_ignition_contact(true)
	s.set_engine_running(true)
	s.set_parking_brake(false)
	s.set_gearbox_mode(0)
	for i in 900:
		if absf(s.get_speed_kmh()) >= kmh: break
		s.set_throttle(1.0)
		s.step_exact_substeps(20)
	var d: Vector3 = s.get_vehicle_direction()
	var at: Vector3 = s.get_vehicle_position() + d * 3.8
	at.y = s.get_terrain_height_at(at.x, at.z)
	var half := 0.15 if pole else 3.0
	s.add_terrain_collision_box(at, Vector3(0, rad_to_deg(atan2(d.x, d.z)), 0), Vector3(-half, -1, 0), Vector3(half, 2, 1), Vector3.ZERO, false, false, Vector3.ONE, "concrete")
	s.set_throttle(0.0)
	s.step_exact_substeps(3600)
	var after := PackedVector3Array(s.get_grabbable_nodes_for(0))
	return lists.map(func(l: Array) -> float: return l.map(func(i: int) -> float: return on_car(before, i).distance_to(on_car(after, i))).max())

func _initialize() -> void:
	var cars := {}
	var args := OS.get_cmdline_user_args()
	for i in range(0, args.size() - 1, 2): cars[args[i]] = float(args[i + 1])
	if cars.is_empty():
		for k: String in CARS: cars["res://assets/vehicles/%s.truck" % k] = CARS[k]
	for path: String in cars:
		var name := path.get_file()
		var bumper := []
		var frame := []
		for l in FileAccess.get_file_as_string(path).split("\n"):
			var q := l.split(";")
			if q.size() != 2 or not q[0].get_slice(",", 0).is_valid_int(): continue
			var tag := q[1].strip_edges().get_slice(" ", 0)
			if tag.begins_with("grid_f_") or tag.begins_with("fb_"): bumper.append(int(q[0].get_slice(",", 0)))
			if tag in FRAME: frame.append(int(q[0].get_slice(",", 0)))
		check(bumper.size() >= 18 and frame.size() == 3, "%s: %d nodes in the front bumper" % [name, bumper.size()])
		if bumper.is_empty() or frame.is_empty(): continue
		start(path)
		check(absf(s.get_total_mass_kg() - cars[path]) < 5.0, "%s weighs %.0f kg, without the skin %.0f" % [name, s.get_total_mass_kg(), cars[path]])
		var soft := hit(path, 5.0, true, [bumper, frame])
		check(soft[0] > 0.03 and soft[1] < 0.03 and s.get_broken_beam_count() == 0, "%s, a pole at 5 km/h: bumper in by %.2f m, frame by %.3f, %d beams broken" % [name, soft[0], soft[1], s.get_broken_beam_count()])
		soft = hit(path, 10.0, true, [bumper, frame])
		check(soft[0] > 1.5 * soft[1] and soft[1] < 0.08 and s.get_broken_beam_count() == 0, "%s, a pole at 10 km/h: bumper in by %.2f m, frame by %.3f, %d beams broken" % [name, soft[0], soft[1], s.get_broken_beam_count()])
		var last := 0.0
		var jump := 0.0
		var all := []
		for v: float in [40.0, 45.0, 50.0, 55.0, 60.0]:
			var deep: float = hit(path, v, false, [bumper, frame])[1]
			jump = maxf(jump, deep - last)
			last = deep
			all.append("%.2f" % deep)
		check(jump < 0.2 and last > 0.12, "%s, a wall at 40..60 km/h: the frame gives way by %s m" % [name, " ".join(all)])
	print("BUMPERS: %d failures" % fails)
	quit(1 if fails else 0)
