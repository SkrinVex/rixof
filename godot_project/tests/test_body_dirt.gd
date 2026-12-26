extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. Mud and snow stick to a car where they reach it, a reset and a repair take
## them off, water washes the mud away, and only a dirty car carries the material that shows it.
const K250 := "res://assets/vehicles/kurogane_k250/kurogane_k250_offroad.truck"
var failures := 0


func _initialize() -> void:
	_run.call_deferred()


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func fresh(level := 0.0) -> RoRSimulationNode:
	var s := RoRSimulationNode.new()
	var cfg := func(n: String) -> String: return FileAccess.get_file_as_string("res://assets/config/%s.cfg" % n)
	s.init_world(cfg.call("ground_models"), cfg.call("torque_models"), cfg.call("inertia_models"))
	s.load_custom_terrain(1024, 1, 1024, Vector3(512, 0, 512), -9.81, 2, 2, PackedFloat32Array([level, level, level, level]))
	return s


func car(s: RoRSimulationNode) -> void:
	s.load_vehicle_from_text(FileAccess.get_file_as_string(K250), K250)
	s.set_parking_brake(false)
	s.set_engine_running(true)
	s.set_gearbox_mode(0)
	s.step_exact_substeps(2000)


func drive(s: RoRSimulationNode, seconds: float, throttle := 1.0) -> void:
	for i in int(seconds * 50.0):
		s.set_throttle(throttle)
		s.set_brake(1.0 if throttle <= 0.0 else 0.0)
		s.step_exact_substeps(40)


## Mean amounts 0..1: mud, snow; low: only the lower third, high: only the top quarter of the box.
func amounts(s: RoRSimulationNode, from := 0.0, to := 1.0) -> Vector2:
	var d := s.get_dirt_for(0)
	if d.is_empty():
		return Vector2.ZERO
	var size: Vector3i = d.size
	var cells: PackedByteArray = d.cells
	var sum := Vector2.ZERO
	var n := 0
	for z in size.z:
		for y in range(int(from * size.y), int(to * size.y)):
			for x in size.x:
				var i := ((z * size.y + y) * size.x + x) * 2
				sum += Vector2(cells[i], cells[i + 1])
				n += 1
	return sum / (255.0 * maxi(n, 1))


func bog(s: RoRSimulationNode, depth: float) -> void:
	var mid := s.get_vehicle_position() + s.get_vehicle_direction() * 26.0
	s.set_mud(PackedFloat32Array([mid.x, mid.z, 20, 20, depth, depth]))


func _run() -> void:
	var s := fresh()
	car(s)
	drive(s, 2.0)
	check(s.get_dirt_revision_for(0) == 0 and s.get_dirt_for(0).is_empty(), "on dry ground the car stays clean")
	s.reset_vehicle()
	s.step_exact_substeps(2000)
	bog(s, 0.25)
	drive(s, 5.0)
	var low := amounts(s, 0.0, 0.35)
	var high := amounts(s, 0.75, 1.0)
	print("mud below %.2f, at the roof %.2f" % [low.x, high.x])
	check(low.x > 0.35, "driving through mud makes it dirty")
	check(high.x < low.x * 0.6, "the roof gets less than the sills")
	check(low.y == 0.0, "mud is not snow")
	var wheels: PackedByteArray = s.get_dirt_for(0).wheels
	check(wheels.size() == s.get_wheel_count_for(0) * 2 and wheels[0] > 60, "the wheels are dirty")
	var t := s.get_dirt_pose_for(0)
	var p := t * s.get_vehicle_position()
	var ahead := t * (s.get_vehicle_position() + s.get_vehicle_direction())
	check(absf(p.x - 0.5) < 0.2 and absf(p.z - 0.5) < 0.15 and absf(ahead.x - p.x) > 0.1 and absf(ahead.z - p.z) < 0.03, "the box lies on the car, its x along it")
	var was := amounts(s).x
	s.set_mud(PackedFloat32Array())
	drive(s, 6.0, 0.4)
	check(amounts(s).x > was * 0.8, "out of the mud it stays on")

	# A beach: 35 cm of water, there and out again.
	s.set_water_level(true, 0.35)
	drive(s, 6.0, 0.35)
	var washed := amounts(s)
	print("mud %.3f before the water, %.3f after 6 s in it" % [was, washed.x])
	check(washed.x < was * 0.12, "water washes the mud off")
	drive(s, 5.0, 0.35)
	check(amounts(s) == Vector2.ZERO and not s.get_dirt_for(0).get("wet", PackedByteArray()).is_empty(), "and leaves the car clean and wet")
	s.set_water_level(false, 0.0)

	s.reset_vehicle()
	s.step_exact_substeps(1000)
	bog(s, 0.25)
	drive(s, 3.5)
	check(amounts(s).x > 0.03, "it gets dirty again")
	s.reset_vehicle()
	check(s.get_dirt_revision_for(0) == 0, "a reset cleans it")
	drive(s, 3.5)
	check(amounts(s).x > 0.03, "and again")
	s.set_headlight_mode(1)
	var worn: Dictionary = s.get_dirt_for(0)
	var dim: float = s.get_headlight_beams_for(0).clarity[0]
	var saved: PackedByteArray = s.capture_world(1)
	var other := fresh()
	check(other.restore_world(saved, [{"text": FileAccess.get_file_as_string(K250), "path": K250, "section": ""}]), "the world is saved and loaded")
	var again: Dictionary = other.get_dirt_for(0)
	check(again.get("cells") == worn.cells and again.get("wheels") == worn.wheels, "with the mud on the car")
	check(dim < 0.9 and absf(other.get_headlight_beams_for(0).clarity[0] - dim) < 0.01, "and its dim headlights")
	other.free()
	for i in 2000:
		if not s.repair_active_vehicle_step(0.05):
			break
	check(s.get_dirt_revision_for(0) == 0, "a repair cleans it")
	s.free()

	s = fresh()
	s.set_winter_mode(true)
	s.set_snow_depth(0.4)
	car(s)
	drive(s, 6.0)
	var white := amounts(s)
	print("snow %.3f, in the lower third %.3f" % [white.y, amounts(s, 0.0, 0.35).y])
	check(amounts(s, 0.0, 0.35).y > 0.12 and white.x == 0.0, "driving through drifts snow sticks to it")
	s.set_snow_depth(0.0)
	s.set_winter_mode(false)
	drive(s, 5.0, 0.3)
	check(amounts(s).y < 0.01, "in summer it melts")
	s.free()
	await _looks()
	print("ALL PASSED" if failures == 0 else "FAILED: %d" % failures)
	quit(failures)


func _looks() -> void:
	var game: Main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	while not game._startup_ready:
		await process_frame
	game.set_process(false)
	game.set_physics_process(false)
	for i in game.VEHICLE_CATALOG.size():
		for j in game.VEHICLE_CATALOG[i].configs.size():
			if game.VEHICLE_CATALOG[i].configs[j].path == K250:
				game.selected_vehicle_idx = i
				game.selected_config_idx = j
	game._set_app_state(game.AppState.PLAYING)
	await game._load_selected_terrain()
	game._load_initial_vehicle()
	var s := game.sim_node
	s.set_parking_brake(false)
	s.set_engine_running(true)
	s.set_gearbox_mode(0)
	s.step_exact_substeps(2000)
	game._update_all_vehicle_visuals()
	var slot: Dictionary = game.vehicle_slots[0]
	var covered := func() -> int: return slot.flex_instances.filter(func(mi: MeshInstance3D) -> bool: return mi.material_overlay != null).size()
	check(covered.call() == 0 and not slot.has("dirt"), "a clean car has no second material")
	var at := s.get_vehicle_position()
	var mid := at + s.get_vehicle_direction() * 26.0
	var ground := s.get_terrain_height_at(mid.x, mid.z)
	s.set_mud(PackedFloat32Array([mid.x, mid.z, 20, 20, ground + 0.25, 0.25]))
	drive(s, 4.0)

	game._update_all_vehicle_visuals()
	print("%d of %d meshes covered" % [covered.call(), slot.flex_instances.size()])
	check(covered.call() > 5 and slot.dirt.tex.get_depth() == slot.dirt.size.z, "a dirty one shows it")
	var inside := 0
	for mi: MeshInstance3D in slot.flex_instances + slot.prop_instances:
		var stem := str(mi.get_meta("mesh_stem", "")).to_lower()
		if mi.material_overlay != null and ("seat" in stem or "steer" in stem or "dash" in stem or "interior" in stem):
			inside += 1
	check(inside == 0, "seats and dash stay clean")
	check(slot.tire_instances[0].material_overlay != null or slot.flex_instances.any(func(mi: MeshInstance3D) -> bool: return int(mi.get_meta("wheel_idx", -1)) == 0 and mi.material_overlay != null), "wheels show it")
	s.reset_vehicle()
	game._update_all_vehicle_visuals()
	check(covered.call() == 0 and not slot.has("dirt"), "after a reset it is off")
	game.queue_free()
	await process_frame
