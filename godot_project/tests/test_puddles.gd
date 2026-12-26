extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. Water that stands on the ground splashes the car that drives through it: puddles
## of the rain, hollows in the mud, a ford. Drops on body and glass, the higher the faster; brown water leaves dirt; it dries;
## the replay and saved worlds show it.
const E36 := "res://assets/vehicles/kurogane_e36/kurogane_e36_street.truck"
var failures := 0
var game: Main


func _initialize() -> void:
	_run.call_deferred()


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


## Level ground with a car on it, the wheels in water wherever there are puddles.
func fresh(ground: String) -> RoRSimulationNode:
	var s := RoRSimulationNode.new()
	var cfg := func(n: String) -> String: return FileAccess.get_file_as_string("res://assets/config/%s.cfg" % n)
	s.init_world(cfg.call("ground_models"), cfg.call("torque_models"), cfg.call("inertia_models"))
	s.load_custom_terrain(1024, 1, 1024, Vector3(200, 0, 512), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	s.set_terrain_ground_map(2, 2, PackedByteArray([0, 0, 0, 0]), PackedStringArray([ground]))
	var noise := Image.create_empty(256, 256, false, Image.FORMAT_L8)
	noise.fill(Color.WHITE)
	s.set_weather_noise(noise)
	s.load_vehicle_from_text(FileAccess.get_file_as_string(E36), E36)
	s.set_parking_brake(false)
	s.set_engine_running(true)
	s.set_gearbox_mode(0)
	s.step_exact_substeps(1500)
	return s


func puddles(s: RoRSimulationNode, amount: float) -> void:
	s.set_weather(0.0, 0.0, amount, amount, 0.0, Vector3.ZERO)


func drive(s: RoRSimulationNode, seconds: float, kmh: float) -> void:
	for i in roundi(seconds * 50.0):
		var v := s.get_speed_kmh()
		s.set_throttle(clampf((kmh - v) * 0.2 + 0.1, 0.0, 1.0) if kmh > 0.0 else 0.0)
		s.set_brake(clampf((v - kmh - 3.0) * 0.2, 0.0, 1.0) if kmh > 0.0 else 1.0)
		s.step_exact_substeps(40)


## On the sides of the car: x = drops, y = mud, 0..1, between two heights of the box.
func sides(s: RoRSimulationNode, from: float, to: float) -> Vector2:
	var d := s.get_dirt_for(0)
	if d.is_empty():
		return Vector2.ZERO
	var size: Vector3i = d.size
	var sum := Vector2.ZERO
	var n := 0
	for z: int in [0, 1, size.z - 2, size.z - 1]:
		for y in range(int(from * size.y), int(to * size.y)):
			for x in size.x:
				var i := (z * size.y + y) * size.x + x
				sum += Vector2(0.0 if d.wet.is_empty() else d.wet[i], d.cells[2 * i])
				n += 1
	return sum / (255.0 * n)


func _run() -> void:
	var s := fresh("asphalt")
	drive(s, 5.0, 50.0)
	check(s.get_dirt_revision_for(0) == 0, "On a dry road the car stays dry")
	puddles(s, 1.0)
	drive(s, 0.3, 50.0)
	puddles(s, 0.0)
	drive(s, 0.4, 50.0)
	var short := sides(s, 0.0, 0.5)
	check(short.x > 0.15, "A puddle of some metres is enough to splash it (%.2f)" % short.x)
	puddles(s, 1.0)
	drive(s, 2.0, 50.0)
	var low := sides(s, 0.0, 0.5)
	var high := sides(s, 0.66, 1.0)
	print("asphalt, 50 km/h: drops below %.2f, above %.2f, mud %.2f" % [low.x, high.x, low.y])
	check(low.x > 0.5 and high.x > 0.1 and high.x < low.x, "At speed the water goes up to the windows")
	check(low.y < 0.10, "Water on asphalt is nearly clean")
	var worn := s.get_dirt_for(0)
	var other := fresh("asphalt")
	check(other.restore_world(s.capture_world(1), [{"text": FileAccess.get_file_as_string(E36), "path": E36, "section": ""}]), "The world is saved and loaded")
	check(other.get_dirt_for(0).get("wet") == worn.wet, "with the drops on the car")
	other.free()
	puddles(s, 0.0)
	drive(s, 10.0, 60.0)
	var later := sides(s, 0.0, 0.5)
	check(later.x < low.x - 0.1 and later.x > 0.2, "They dry slowly (%.2f after 10 s)" % later.x)
	s.reset_vehicle()
	check(s.get_dirt_revision_for(0) == 0, "A reset dries the car")
	s.step_exact_substeps(500)
	puddles(s, 1.0)
	drive(s, 3.0, 0.0)
	check(s.get_dirt_revision_for(0) == 0, "Whoever stands in a puddle stays dry")
	drive(s, 6.0, 12.0)
	var slow := sides(s, 0.0, 0.5)
	check(slow.x > 0.03 and slow.x < low.x * 0.6 and sides(s, 0.66, 1.0).x < 0.03, "At walking pace only the sills get wet (%.2f)" % slow.x)
	s.reset_vehicle()
	s.set_winter_mode(true)
	drive(s, 4.0, 40.0)
	check(s.get_dirt_revision_for(0) == 0 or s.get_dirt_for(0).wet.is_empty(), "In winter there are no puddles")
	s.free()

	s = fresh("dirt_road")
	puddles(s, 1.0)
	drive(s, 6.0, 50.0)
	low = sides(s, 0.0, 0.5)
	print("dirt road: drops %.2f, mud %.2f" % [low.x, low.y])
	check(low.x > 0.5 and low.y > 0.12 and low.y < 0.46, "The brown water of a dirt road leaves dirt, but no crust")
	s.free()

	# A hollow in the mud, with and without water.
	var dirt := []
	for water: float in [-1e9, 0.16]:
		s = fresh("dirt_road")
		var ahead := s.get_vehicle_position() + s.get_vehicle_direction() * 30.0
		var depth := PackedByteArray()
		depth.resize(41 * 41)
		depth.fill(255)
		s.set_mud_map(ahead.x - 5.0, ahead.z - 5.0, 0.25, 41, 41, depth, 0.05, water)
		drive(s, 5.0, 40.0)
		dirt.append([sides(s, 0.0, 0.5), sides(s, 0.5, 1.0)])
		s.free()
	print("mud without water ", dirt[0], ", with water ", dirt[1])
	check(dirt[0][0].x == 0.0 and dirt[1][0].x > 0.2, "Water in a hollow of the mud splashes")
	check(dirt[1][0].y > dirt[0][0].y and dirt[1][1].y > dirt[0][1].y, "and carries the mud further")

	s = fresh("sand")
	s.set_water_level(true, 0.25)
	drive(s, 4.0, 25.0)
	s.set_water_level(false, 0.0)
	low = sides(s, 0.0, 0.5)
	check(low.x > 0.3 and low.y == 0.0, "A ford leaves the car wet and clean (%.2f)" % low.x)
	s.free()
	await _glass()
	print("ALL PASSED" if failures == 0 else "FAILED: %d" % failures)
	quit(1 if failures else 0)


## Mean amount of drops on the windscreen.
func drops() -> float:
	var d := game.sim_node.get_windscreen_image_for(0).get_data()
	var sum := 0.0
	for i in d.size() / 4:
		sum += d[4 * i]
	return sum * 4.0 / d.size() / 255.0


func moment() -> Dictionary:
	return {"at": game.sim_node.get_replay_info().clock, "drops": drops(), "side": game.wipers.state(0).side, "dirt": game.sim_node.get_dirt_revision_for(0)}


func run(seconds: float, kmh: float) -> void:
	var s := game.sim_node
	for i in roundi(seconds * 30.0):
		var v := s.get_speed_kmh()
		s.set_throttle(clampf((kmh - v) * 0.2 + 0.1, 0.0, 1.0))
		s.step_simulation(1.0 / 30.0)
		game._update_all_vehicle_visuals()


func _glass() -> void:
	game = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	while not game._startup_ready:
		await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	game.set_process(false)
	game.set_physics_process(false)
	for i in game.VEHICLE_CATALOG.size():
		for j in game.VEHICLE_CATALOG[i].configs.size():
			if game.VEHICLE_CATALOG[i].configs[j].path == E36:
				game.selected_vehicle_idx = i
				game.selected_config_idx = j
	await game._load_selected_terrain()
	game._load_initial_vehicle()
	game._set_app_state(Main.AppState.PLAYING)
	game.replay._toggle_recording(true)
	var s := game.sim_node
	s.set_parking_brake(false)
	s.set_engine_running(true)
	s.set_gearbox_mode(0)
	run(4.0, 60.0)
	var list := [moment()]
	check(drops() == 0.0 and list[0].side == 0.0 and not game.vehicle_slots[0].has("dirt"), "Dry glass, dry paint")
	puddles(s, 1.0)
	run(0.5, 60.0)
	list.append(moment())
	puddles(s, 0.0)
	run(1.0, 60.0)
	list.append(moment())
	print("windscreen %.2f, side windows %.2f" % [list[2].drops, list[2].side])
	check(list[2].drops > 0.03 and list[2].side > 0.1, "The splash lands on the windows")
	var slot: Dictionary = game.vehicle_slots[0]
	check(slot.has("dirt") and slot.dirt.body.get_shader_parameter("has_wet") and slot.dirt.wet.get_depth() == slot.dirt.size.z, "and drops are drawn on the paint")
	s.set_wipers_for(0, 3)
	run(2.0, 60.0)
	list.append(moment())
	check(list[3].drops < list[2].drops * 0.75, "The wipers take them off (%.2f)" % list[3].drops)
	game._set_app_state(Main.AppState.PAUSED)
	game.replay.open()
	for k: int in [2, 0, 3, 1]:
		game.replay.seek(list[k].at - game.replay._clip_start)
		var now := moment()
		check(absf(now.drops - list[k].drops) < 0.04 and absf(now.side - list[k].side) < 0.05 and (list[k].dirt == 0) == (now.dirt == 0) and absi(now.dirt - list[k].dirt) <= 1,
			"The replay shows moment %d: %s, was %s" % [k, now, list[k]])
	game.replay.close()
	game.queue_free()
	await process_frame
