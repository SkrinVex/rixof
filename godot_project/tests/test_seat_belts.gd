extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1 and --fixed-fps 30. Seat belts on and off (round menu DRIVE, people
## panel): with the belt the driver stays in the seat; without it hard braking leaves him sitting, a wall at town speed
## throws him into the wheel and he stays there senseless, a fast one throws him out of the car.
const CAR := "kurogane_s86_gt"
var failures := 0
var game: Main
var sim: RoRSimulationNode


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func driver() -> Dictionary:
	for st: Dictionary in sim.get_dummy_states():
		if st.seat_slot == 0 and st.actor_idx == 0:
			return st
	return {}


func key(code: Key, down: bool) -> void:
	var e := InputEventKey.new()
	e.keycode = code
	e.physical_keycode = code
	e.pressed = down
	Input.parse_input_event(e)


func start(kmh: float, belts: bool) -> Vector3:
	sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	game._load_initial_vehicle()
	sim.teleport_active_vehicle(Vector3(2048, 0.3, 2048), 0.0, true)
	if game.occupants.stays(0) != belts:
		game._toggle_seat_belts(0)
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	for i in 40:
		await process_frame
	var dir := sim.get_vehicle_direction()
	dir = (dir - Vector3.UP * dir.y).normalized()
	key(KEY_W, true)
	for i in 1200:
		await process_frame
		if sim.get_speed_kmh() > kmh:
			break
	key(KEY_W, false)
	return dir


## Into a concrete wall at that speed; what became of the driver two seconds later.
func crash(kmh: float, belts: bool) -> Dictionary:
	var dir: Vector3 = await start(kmh, belts)
	var wall := sim.get_vehicle_position() + dir * 7.0
	wall.y = 0.0
	sim.add_terrain_collision_box(wall, Vector3(0, rad_to_deg(atan2(dir.x, dir.z)), 0), Vector3(-6, -1, -0.5), Vector3(6, 2, 0.5), Vector3.ZERO, false, false, Vector3.ONE, "concrete")
	for i in 60:
		await process_frame
	var st := driver()
	print("  %d km/h belts %s: hit %.1f, limp %s, out %s" % [kmh, belts, st.get("hardest_hit", 0.0), st.get("ragdoll_in_cabin"), st.get("ejected")])
	return st


func _run() -> void:
	game = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	while not game._startup_ready:
		await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	sim = game.sim_node
	game.traffic.enabled = false
	game._set_app_state(Main.AppState.PLAYING)
	for i in game.VEHICLE_CATALOG.size():
		for j in game.VEHICLE_CATALOG[i].configs.size():
			if str(game.VEHICLE_CATALOG[i].configs[j].path).ends_with("/%s.truck" % CAR):
				game.selected_vehicle_idx = i
				game.selected_config_idx = j

	await start(5.0, true)
	check(game.occupants.belt_state(0) == 1 and driver().get("belted", false), "Buckled up by default, the round menu shows it")
	game._toggle_seat_belts(0)
	for i in 3:
		await process_frame
	check(game.occupants.belt_state(0) == 0 and not driver().get("belted", true), "One press takes the belt off")
	game._toggle_seat_belts(0)

	await start(60.0, false)
	key(KEY_S, true)
	for i in 55:
		await process_frame
	key(KEY_S, false)
	var st := driver()
	check(not st.ragdoll_in_cabin and not st.ejected, "No belt, hard braking from 60: still sits")

	st = await crash(15.0, false)
	check(not st.ragdoll_in_cabin and not st.ejected, "No belt, a wall at 15 km/h: a jolt, he sits")
	st = await crash(45.0, false)
	check(st.ragdoll_in_cabin and not st.ejected, "No belt, a wall at 45 km/h: thrown into the wheel, stays inside")
	st = await crash(45.0, true)
	check(not st.ragdoll_in_cabin and not st.ejected, "Belt, a wall at 45 km/h: held in the seat")
	st = await crash(90.0, false)
	check(st.ejected, "No belt, a wall at 90 km/h: out through the windscreen")
	game._reset_active_vehicle() if game.has_method("_reset_active_vehicle") else null
	print("test_seat_belts: ", "FAILED %d" % failures if failures else "all passed")
	quit(1 if failures else 0)
