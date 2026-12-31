extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. Rain takes the mud off a car within some minutes; dry, it stays on.
var failures := 0
var game: Main
var sim: RoRSimulationNode


func _initialize() -> void:
	_run.call_deferred()


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func load_car(file: String) -> void:
	for i in game.VEHICLE_CATALOG.size():
		for j in game.VEHICLE_CATALOG[i].configs.size():
			if str(game.VEHICLE_CATALOG[i].configs[j].path).ends_with("/%s.truck" % file):
				game.selected_vehicle_idx = i
				game.selected_config_idx = j
	game._load_initial_vehicle()
	sim.set_ignition_contact(true)
	sim.set_parking_brake(true)
	run(0.5)


func run(seconds: float) -> void:
	for i in roundi(seconds * 30.0):
		sim.step_simulation(1.0 / 30.0)
		game.weather.tick(1.0 / 30.0)


func _run() -> void:
	game = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	while not game._startup_ready:
		await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	game.set_process(false)
	sim = game.sim_node
	for i in game.TERRAIN_CATALOG.size():
		if game.TERRAIN_CATALOG[i].id == "proving_ground":
			game.selected_terrain_idx = i
	await game._load_selected_terrain()
	game._set_app_state(Main.AppState.PLAYING)
	washing()
	print("ALL PASSED" if failures == 0 else "%d FAILED" % failures)
	quit(1 if failures else 0)


func washing() -> void:
	game.weather.preset("clear")
	game.weather.arrive()
	load_car("kurogane_k250_offroad")
	sim.set_parking_brake(false)
	sim.set_engine_running(true)
	sim.set_gearbox_mode(0)
	var mid := sim.get_vehicle_position() + sim.get_vehicle_direction() * 26.0
	sim.set_mud(PackedFloat32Array([mid.x, mid.z, 20, 20, 0.25, 0.25]))
	for i in 150:
		sim.set_throttle(1.0)
		run(1.0 / 30.0)
	sim.set_throttle(0.0)
	sim.set_mud(PackedFloat32Array())
	sim.set_parking_brake(true)
	run(3.0)
	var most := mud()
	run(30.0)
	check(mud() > most * 0.97, "Dry, the mud stays on the car (%.3f)" % most)
	game.weather.preset("rain")
	game.weather.arrive()
	run(60.0)
	var minute := mud()
	run(240.0)
	var five := mud()
	print("mud %.3f, after a minute of rain %.3f, after five %.3f" % [most, minute, five])
	check(minute < most * 0.93 and minute > most * 0.5, "A minute of rain takes a little of it")
	check(five < most * 0.45, "five minutes take most")


## Mean mud 0..1 on the sides of the car, between the sills and the windows.
func mud() -> float:
	var d := sim.get_dirt_for(0)
	if d.is_empty():
		return 0.0
	var size: Vector3i = d.size
	var cells: PackedByteArray = d.cells
	var sum := 0.0
	var n := 0
	for z: int in [1, 2, size.z - 3, size.z - 2]:
		for y in range(int(0.3 * size.y), int(0.7 * size.y)):
			for x in range(2, size.x - 2):
				sum += cells[((z * size.y + y) * size.x + x) * 2]
				n += 1
	return sum / (255.0 * n)
