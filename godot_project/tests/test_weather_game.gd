extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. The weather window and what it does to ground, grip and dirt; the windscreens of
## all official cars: blades clean what they reach and nothing else; the washer; the lever and the driver's hand; buttons and
## keys; the replay and saved worlds show the same weather and the same glass.
const W := 128
const H := 64
const CARS := ["kurogane_f82_street", "kurogane_e36_street", "kurogane_s13_street", "kurogane_s86_gt", "kurogane_k250_offroad"]
const PRIVATE_CARS := ["sever107", "field_1"]       # not in every checkout

var failures := 0
var game: Main
var sim: RoRSimulationNode


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func has_car(file: String) -> bool:
	return game.VEHICLE_CATALOG.any(func(e: Dictionary) -> bool:
		return e.configs.any(func(c: Dictionary) -> bool: return str(c.path).ends_with("/%s.truck" % file)))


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


## The world goes on by that much; every frame everything is drawn as in the game.
func run(seconds: float, draw := true) -> void:
	for i in roundi(seconds * 30.0):
		sim.step_simulation(1.0 / 30.0)
		game.weather.tick(1.0 / 30.0)
		if draw:
			game.camera.global_position = sim.get_vehicle_position() + Vector3(2, 1, 0)
			game._update_all_vehicle_visuals()
			game.tire_effects.update_effects(sim, 1.0 / 30.0)


## Mean of one channel (0 drops, 1 mud, 2 snow, 3 film) where the mask says 1 (glass no blade reaches) and 2 (glass they do).
func glass(channel: int) -> Vector2:
	var mask: PackedByteArray = sim.get_windscreen_info_for(0).mask
	var img: Image = sim.get_windscreen_image_for(0)
	var d := img.get_data()
	var sum := [0.0, 0.0, 0.0]
	var n := [0, 0, 0]
	for i in W * H:
		sum[mask[i]] += d[i * 4 + channel] / 255.0
		n[mask[i]] += 1
	return Vector2(sum[1] / maxi(n[1], 1), sum[2] / maxi(n[2], 1))


func key(code: Key, shift := false) -> void:
	var e := InputEventKey.new()
	e.keycode = code
	e.physical_keycode = code
	e.pressed = true
	e.shift_pressed = shift
	game._input(e)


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
	game.occupants.fixed_dt = 1.0 / 30.0
	load_car(CARS[0])
	game._set_app_state(Main.AppState.PLAYING)
	sky()
	ground()
	for car in (CARS + PRIVATE_CARS if OS.get_environment("QUICK").is_empty() else []):
		if has_car(car):
			windscreen(car)
		else:
			print("SKIP ", car)
	load_car(CARS[0])
	controls()
	lever()
	await saves()
	await replay()
	washing()
	print("ALL PASSED" if failures == 0 else "%d FAILED" % failures)
	quit(1 if failures else 0)


func sky() -> void:
	var w: Weather = game.weather
	check(w.calm() and w.preset_id() == "clear", "It starts with a clear sky")
	run(0.2)
	check(not w.any() and w.fx.root == null, "which costs nothing: no drops, no clouds")
	w.preset("rain")
	check(w.preset_id() == "rain" and w.now.rain == 0.0, "Rain was asked for and has not come yet")
	run(3.0)
	var soon: float = w.now.rain
	run(9.0)
	check(soon > 0.1 and soon < 0.5 and is_equal_approx(w.now.rain, 0.6) and w.now.clouds > 0.5, "it comes little by little, with clouds")
	check(w.fx._rain.visible and w.fx._splash.visible and not w.fx._snow.visible, "Drops fall and splash")
	check(w.wet > 0.2 and w.puddles > 0.0 and w.puddles < w.wet, "The ground gets wet, then puddles stand on it")
	var clock := w.clock
	var wet := w.wet
	game._set_app_state(Main.AppState.PAUSED)
	w.tick(0.5)
	check(w.clock == clock and w.wet == wet, "In a pause nothing goes on")
	game._set_app_state(Main.AppState.PLAYING)
	w.ask("rain", 0.33)
	check(w.preset_id() == "" and w.goal.clouds >= 0.55, "A slider makes a mixture of one's own, and no rain out of the blue")
	w.ask("clouds", 0.4)
	check(w.goal.rain == 0.0, "Without clouds no rain")
	var saved := w.to_save()
	w.preset("fog")
	w.from_save(JSON.parse_string(JSON.stringify(saved)))
	check(absf(w.goal.clouds - 0.4) < 0.001 and w.goal.fog < 0.2 and absf(w.wet - saved.wet) < 0.001, "The weather is saved")
	w.from_save({"goal": {"rain": INF, "fog": "x", "wind": 9}, "wet": -3})
	check(w.goal.rain <= 1.0 and w.goal.wind == 1.0 and w.wet == 0.0, "A broken save does no harm")
	w.from_save(null)
	w.preset("snowfall")
	check(game.winter_mode and w.goal.snow > 0.0, "Snowfall brings the winter with it")
	var board := preload("res://scripts/main/WeatherBoard.gd").new()
	board.setup(game, true)
	root.add_child(board)
	var winter: float = board._rows.snow.bar.value
	game.set_winter_mode(false)
	board.refresh()
	check(winter > 0.0 and board._rows.snow.bar.value == 0.0 and w.goal.snow > 0.0, "The window shows no snow in summer and keeps it for the winter")
	board.free()
	var card: Button = game.map_card_panels[0].get_node("CardClickBtn")
	check(not (card.get_theme_stylebox("focus") as StyleBoxFlat).draw_center, "The focus that comes back from the window does not cover the map's card")
	w.preset("clear")
	w.arrive()


## Grip and what the physics know of it
func ground() -> void:
	var w: Weather = game.weather
	var dry := brake_from(60.0)
	w.preset("downpour")
	w.arrive()
	w.soak(true)
	var wet := brake_from(60.0)
	w.preset("clear")
	w.arrive()
	w.soak(false)
	var again := brake_from(60.0)
	print("braking from 60 km/h: dry %.1f m, wet %.1f m, dry again %.1f m" % [dry, wet, again])
	check(wet > dry * 1.12 and wet < dry * 2.2, "On a wet road the way to stop is longer")
	check(absf(again - dry) < 0.6, "and as before when it is dry again")
	w.wet = 1.0
	game.set_winter_mode(true)
	check(w.ice > 0.4 and w.wet == 0.0, "What was wet freezes in winter")
	w.preset("rain")
	w.arrive()
	w.ice = 0.0
	run(20.0, false)
	check(w.ice > 0.1 and w.wet == 0.0, "Rain in winter turns to ice")
	game.set_winter_mode(false)
	check(w.ice == 0.0 and w.wet > 0.0, "and thaws in summer")
	w.preset("clear")
	w.soak(false)
	w.arrive()


func brake_from(kmh: float) -> float:
	sim.reset_vehicle()
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	sim.set_gearbox_mode(0)
	for i in 600:
		sim.set_throttle(1.0)
		run(1.0 / 30.0, false)
		if sim.get_speed_kmh() > kmh:
			break
	var from := sim.get_vehicle_position()
	sim.set_throttle(0.0)
	for i in 400:
		sim.set_brake(1.0)
		run(1.0 / 30.0, false)
		if sim.get_speed_kmh() < 1.0:
			break
	sim.set_brake(0.0)
	return from.distance_to(sim.get_vehicle_position())


## Per wiper: hub, normal, eight places along the blade seen from the hub, eight normals. Compared with the first moment.
var _built: Array = []


func keeps_shape(i: int) -> bool:
	var p := sim.get_wiper_poses_for(0)
	var ok := not p.is_empty()
	if i == 0:
		_built.clear()
	for k in p.size() / 18:
		var o := k * 18 + 2
		var now := [((p[o + 3] + p[o + 4]) * 0.5).length()]
		for n in 7:
			now.append(p[o + n].distance_to(p[o + n + 1]))
		if i == 0:
			_built.append(now)
		for n in now.size():
			ok = ok and absf(now[n] - _built[k][n]) < (0.035 if n == 0 else 0.006)
	return ok


func windscreen(car: String) -> void:
	load_car(car)
	var info: Dictionary = sim.get_windscreen_info_for(0)
	if info.is_empty():
		check(false, car + ": has a windscreen")
		return
	check(info.wipers.size() >= 1 and info.washer and info.coverage > 0.40 and info.coverage < 0.98, "%s: %d wipers reach %d%% of the glass, with a washer" % [car, info.wipers.size(), roundi(info.coverage * 100.0)])
	var s: Dictionary = game.wipers.state(0)
	check(not s.marked and s.side == 0.0, car + ": clean and dry")
	game.weather.preset("rain")
	game.weather.arrive()
	run(8.0)
	var wet := glass(0)
	check(wet.x > 0.15 and wet.y > 0.15, "%s: rain lies on all of it (%.2f, %.2f)" % [car, wet.x, wet.y])
	check(game.wipers.state(0).side > 0.1, car + ": and on the other windows")
	sim.set_wipers_for(0, 3)
	var stiff := true
	for i in 120:
		run(1.0 / 30.0)
		stiff = stiff and keeps_shape(i)
	check(stiff, car + ": arms and blades keep their length all the way")
	var wiped := glass(0)
	check(wiped.y < wet.y * 0.45 and wiped.x > wet.x * 0.8, "%s: the blades clean what they reach (%.2f) and nothing else (%.2f)" % [car, wiped.y, wiped.x])
	sim.set_wipers_for(0, 0)
	run(2.5)
	s = game.wipers.state(0)
	check(not s.moving and s.phase == 0.0, car + ": switched off they go back to their place")
	game.weather.preset("clear")
	game.weather.arrive()
	sim.wash_windscreen_for(0, 1.5)
	var most := 0.0
	var fluid := Vector2.ZERO
	var stroked := false
	for i in 60:
		run(1.0 / 30.0)
		s = game.wipers.state(0)
		most = maxf(most, s.spray)
		stroked = stroked or s.moving
		fluid = fluid.max(glass(3))
	check(most > 0.8 and stroked and fluid.y > 0.02, car + ": the washer sprays and the wipers follow")
	run(8.0)
	s = game.wipers.state(0)
	check(s.spray == 0.0 and not s.moving and s.mode == 0, car + ": and stop by themselves")
	var levers: Array = game.vehicle_slots[0].get("stalks", {}).get("levers", [])
	check(levers.size() >= 1 and levers[0].what == "wipers" and levers[0].node.visible, car + ": a lever for them behind the steering wheel")


func controls() -> void:
	var mode := func() -> int: return game.wipers.state(0).mode
	var seen := []
	for i in 4:
		key(KEY_I)
		run(0.05)
		seen.append(mode.call())
	check(seen == [1, 2, 3, 0], "The key I goes through pauses, slow, fast, off")
	key(KEY_I, true)
	run(0.3)
	check(mode.call() == 0 and game.wipers.state(0).spray > 0.0, "Shift+I washes")
	run(9.0)
	game._on_radial_action("wipers")
	run(0.05)
	check(mode.call() == 1, "The radial menu switches them")
	game.btn_wipers.pressed.emit()
	run(0.05)
	check(mode.call() == 2, "and the button in the bar of the lights")
	game.switch_wipers(0)
	sim.set_engine_running(false)
	sim.set_ignition_contact(false)
	key(KEY_I)
	run(0.05)
	check(mode.call() == 0, "Without ignition they stay off")
	sim.set_ignition_contact(true)


func lever() -> void:
	var l: Dictionary = game.vehicle_slots[0].stalks.levers[0]
	run(1.0)
	var rest: Vector2 = l.now
	var hands: OccupantHands = game.occupants._hands.values()[0]
	sim.set_wipers_for(0, 2)
	run(0.1)
	check(l.now == rest, "The lever waits for the hand of the driver")
	var on := false
	var touched := false
	for i in 30:
		run(1.0 / 30.0)
		on = on or hands.source[l.side] == "stalk"
		touched = touched or hands.on_stalk()
	check(on and touched and l.now != rest, "who takes it from the wheel and moves it")
	run(1.0)
	check(hands.source[l.side] == "wheel", "and has the wheel again")
	sim.set_wipers_for(0, 0)
	run(1.5)
	check(l.now == rest, "Off again it is back")


func saves() -> void:
	game.weather.preset("rain")
	game.weather.arrive()
	run(5.0)
	sim.set_wipers_for(0, 1)
	run(1.2)
	var wet := glass(0)
	var id := game.world_saves.save_world("Rain")
	check(not id.is_empty(), "A world is saved in the rain")
	game.weather.preset("clear")
	game.weather.arrive()
	sim.set_wipers_for(0, 0)
	game._load_initial_vehicle()
	var ok: bool = await game.world_saves.load_world(id)
	game.set_process(false)
	check(ok and game.weather.preset_id() == "rain" and is_equal_approx(game.weather.now.rain, 0.6), "It rains when it is opened again")
	var now := glass(0)
	check(game.wipers.state(0).get("mode") == 1, "The wipers are on")
	check(now.distance_to(wet) < 0.12, "The same drops lie on the glass (%.2f %.2f, were %.2f %.2f)" % [now.x, now.y, wet.x, wet.y])
	sim.set_wipers_for(0, 0)


func moment() -> Dictionary:
	var s: Dictionary = game.wipers.state(0)
	return {"at": sim.get_replay_info().clock, "note": game.weather.note(), "glass": glass(0), "phase": s.phase, "mode": s.mode, "side": s.side}


func replay() -> void:
	load_car(CARS[0])
	game._set_app_state(Main.AppState.PLAYING)
	game.replay._toggle_recording(true)
	game.weather.preset("clear")
	game.weather.arrive()
	game.weather.soak(false)
	run(1.5)
	game.weather.preset("storm")
	var list := [moment()]
	for i in 5:
		run(0.4)
		if i == 2:
			sim.set_wipers_for(0, 2)
		run(0.9)
		list.append(moment())
	var live: Dictionary = list[-1]
	game._set_app_state(Main.AppState.PAUSED)
	game.replay.open()
	check(game.replay.active, "The replay opens")
	var good := [true, true, true]
	for m: Dictionary in [list[4], list[1], list[3], list[0], list[2]]:
		game.replay.seek(m.at - game.replay._clip_start)
		var now := moment()
		for k in 10:        # rain ... ice
			good[0] = good[0] and absf(now.note[k] - m.note[k]) < 0.03
		good[0] = good[0] and (absf(now.note[10] - m.note[10]) < 0.12 or m.note[Weather.ANY] == 0.0)
		good[1] = good[1] and absf(now.phase - m.phase) < 0.08 and now.mode == m.mode
		good[2] = good[2] and now.glass.distance_to(m.glass) < 0.06 and absf(now.side - m.side) < 0.05
		if not good.all(func(g: bool) -> bool: return g):
			print("was ", m, "\nnow ", now)
	check(good[0], "It shows the weather of every moment")
	check(good[1], "the wipers where they were")
	check(good[2], "the drops that lay on the glass")
	game.replay.close()
	var after := moment()
	check(after.note == live.note and after.mode == live.mode, "Closed, it is the present weather again")
	game._set_app_state(Main.AppState.PLAYING)
	sim.set_wipers_for(0, 0)


## Rain takes the mud off within some minutes. Lite physics, or the test would take as long as the rain.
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
		run(1.0 / 30.0, false)
	sim.set_throttle(0.0)
	sim.set_mud(PackedFloat32Array())
	sim.set_parking_brake(true)
	game.set_physics_mode(1)
	run(3.0, false)
	var most := mud()
	run(30.0, false)
	check(mud() > most * 0.97, "Dry, the mud stays on the car (%.3f)" % most)
	game.weather.preset("rain")
	game.weather.arrive()
	run(60.0, false)
	var minute := mud()
	run(240.0, false)
	var five := mud()
	print("mud %.3f, after a minute of rain %.3f, after five %.3f" % [most, minute, five])
	check(minute < most * 0.93 and minute > most * 0.5, "A minute of rain takes a little of it")
	check(five < most * 0.45, "five minutes take most")
	game.set_physics_mode(0)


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
