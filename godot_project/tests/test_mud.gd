extends SceneTree
# Soft mud: wheels sink and leave ruts, deep mud stops a road car, a walker wades, winter freezes it, ruts can be saved.

const K250 := "res://assets/vehicles/kurogane_k250/kurogane_k250_offroad.truck"
const STREET := "res://assets/vehicles/kurogane_e36/kurogane_e36_street.truck"
var failures := 0


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func world(truck: String, depth: float) -> RoRSimulationNode:
	var s := RoRSimulationNode.new()
	var cfg := func(n: String) -> String: return FileAccess.get_file_as_string("res://assets/config/%s.cfg" % n)
	s.init_world(cfg.call("ground_models"), cfg.call("torque_models"), cfg.call("inertia_models"))
	s.load_custom_terrain(1024, 1, 1024, Vector3(512, 0, 512), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	s.load_vehicle_from_text(FileAccess.get_file_as_string(truck), truck)
	s.set_parking_brake(false)
	s.set_engine_running(true)
	s.set_gearbox_mode(0)
	s.step_exact_substeps(2000)
	if depth > 0.0:
		var mid := s.get_vehicle_position() + s.get_vehicle_direction() * 32.0
		s.set_mud(PackedFloat32Array([mid.x, mid.z, 24, 24, depth, depth]))
	return s


## Metres in that time from a standing start.
func run(s: RoRSimulationNode, seconds: float) -> float:
	var from := s.get_vehicle_position()
	for i in int(seconds * 50.0):
		s.set_throttle(1.0)
		s.step_exact_substeps(40)
	return from.distance_to(s.get_vehicle_position())


func walk(s: RoRSimulationNode, from: Vector3) -> float:
	var pos := from
	var vel := Vector3.ZERO
	for i in 60:
		var r: Dictionary = s.step_walker(pos, vel, Vector3(0, 0, 3.0), false, 1.0 / 30.0)
		pos = r.pos
		vel = r.vel
	return Vector2(pos.x - from.x, pos.z - from.z).length()


func _initialize() -> void:
	Loc.set_lang("en")
	var road := world(STREET, 0.0)
	var free := run(road, 9.0)
	var shallow := world(STREET, 0.12)
	var some := run(shallow, 9.0)
	var deep := world(STREET, 0.5)
	var stuck := run(deep, 9.0)
	print("street car in 9 s: road %.0f m, 0.12 m of mud %.0f m, 0.5 m %.0f m" % [free, some, stuck])
	check(some < free * 0.9 and some > 25.0, "shallow mud slows a road car")
	check(stuck < 25.0 and stuck < some * 0.6, "deep mud stops it")
	var at := deep.get_vehicle_position()
	check(MudField._in_mud(deep.get_wheel_mud_for(0)), "its wheels are in it")

	var truck := world(K250, 0.25)
	var mid := truck.get_vehicle_position() + truck.get_vehicle_direction() * 32.0
	var before := truck.get_mud_height_at(mid.x, mid.z)
	check(before > 0.2, "the mud lies on the ground")
	var revision: int = truck.get_mud_revision()
	run(truck, 12.0)
	check(truck.get_mud_revision() != revision, "wheels leave ruts")
	var ruts: PackedByteArray = truck.capture_mud()
	check(ruts.size() > 100 and truck.validate_mud(ruts), "ruts can be saved")
	run(truck, 2.0)
	truck.set_paused(true)
	check(truck.restore_mud(ruts) and truck.capture_mud() == ruts, "and loaded")

	var beside := at + Vector3(4.0, 0.0, 4.0)
	beside.y = 0.0
	var wade := walk(deep, beside)
	var stroll := walk(road, beside)
	print("on foot in 2 s: road %.1f m, mud %.1f m" % [stroll, wade])
	check(wade < stroll * 0.6 and wade > 0.3, "a walker wades slowly")

	var frozen := world(STREET, 0.5)
	frozen.set_winter_mode(true)
	var hard := run(frozen, 9.0)
	print("frozen: %.0f m" % hard)
	check(hard > stuck * 1.5, "in winter it is hard")

	var tips := MudField.advice({"tc": true, "switch_tc": true, "switch_drive": true, "four_wd": false, "has_low_range": true, "ratio": 1.0,
		"switch_wheels": true, "wheel_modes": PackedStringArray(["Open", "Open"])})
	check(["4WD", "lock", "low range", "TC"].all(func(w: String) -> bool: return w in tips), "advice names all that is left to try")
	check(not "TC" in MudField.advice({"tc": false, "switch_tc": true}) and MudField.advice({}).contains("Rock"), "and nothing else")
	for s: RoRSimulationNode in [road, shallow, deep, truck, frozen]:
		s.free()
	print("ALL PASSED" if failures == 0 else "%d FAILED" % failures)
	quit(failures)
