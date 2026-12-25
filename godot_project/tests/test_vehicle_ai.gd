extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. The player's other cars driven by the game: follow, chase, flee,
## a towed car that steers behind the rope, and what happens when cars are switched, stopped and deleted.
const Mode := preload("res://scripts/main/VehicleAI.gd").Mode
const DT := 1.0 / 60.0
var failures := 0
var game: Main
var sim: RoRSimulationNode
var brain: Node


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func pick(file: String) -> bool:
	for i in game.VEHICLE_CATALOG.size():
		for j in game.VEHICLE_CATALOG[i].configs.size():
			if str(game.VEHICLE_CATALOG[i].configs[j].path).ends_with("/" + file):
				game.selected_vehicle_idx = i
				game.selected_config_idx = j
				return true
	return false


## Two cars on the pad: 0 is `other`, `gap` metres behind the player's car 1. Both look the same way.
func two_cars(mine: String, other: String, gap: float) -> void:
	check(pick(other), "In the catalogue: " + other)
	game._load_initial_vehicle()
	sim.step_exact_substeps(600)
	var s: Dictionary = sim.get_ai_sense_for(0)
	check(pick(mine), "In the catalogue: " + mine)
	game._pending_spawn_at_freecam = true
	var at: Vector3 = s.rear + s.dir * gap
	game._pending_spawn_pos = Vector3(at.x, 0, at.z)
	game._pending_spawn_yaw = atan2(s.dir.z, -s.dir.x)
	check(game._spawn_additional_vehicle(game.selected_vehicle_idx, game.selected_config_idx), "Second car")
	sim.step_exact_substeps(400)
	var a: Dictionary = sim.get_ai_sense_for(0)
	var b: Dictionary = sim.get_ai_sense_for(1)
	print("dirs ", a.dir, b.dir, " gap ", gap())
	check(a.dir.dot(b.dir) > 0.9 and sim.get_active_vehicle_index() == 1, "Player ahead, both the same way")
	brain._trails.clear()
	sim.set_parking_brake(false)


## The player's car holds a speed (km/h) and a wheel position.
func drive(seconds: float, kmh: float, steer: float, each := Callable()) -> void:
	for n in int(seconds / DT):
		var err: float = kmh - sim.get_speed_kmh()
		sim.set_throttle(clampf(err * 0.12, 0.0, 0.8))
		sim.set_brake(clampf(-err * 0.05 - 0.1, 0.0, 1.0) if kmh > 0.0 else 0.8)
		sim.set_steering(steer, 1)
		brain.tick(DT)
		sim.step_exact_substeps(33)
		if each.is_valid():
			each.call()


func gap() -> float:
	var a: Dictionary = sim.get_ai_sense_for(0)
	var b: Dictionary = sim.get_ai_sense_for(1)
	return a.rear.distance_to(b.rear) - a.nose - b.tail


## Distance from car 0 to the nearest point of the player's track.
func off_track(track: PackedVector3Array) -> float:
	var p: Vector3 = sim.get_ai_sense_for(0).rear
	var best := INF
	for q in track:
		best = minf(best, Vector2(p.x - q.x, p.z - q.z).length())
	return best


func _run() -> void:
	if OS.get_environment("RIXOF_TEST_PROFILE") != "1" or FileAccess.file_exists(Main.SETTINGS_CFG_PATH):
		push_error("Use an isolated, empty profile")
		quit(1)
		return
	game = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	game.set_process(false)
	sim = game.sim_node
	brain = game.vehicle_ai
	check(sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0])), "Load flat test pad")
	game._set_app_state(Main.AppState.PLAYING)
	sim.set_paused(false)
	follow()
	chase()
	flee()
	tow()
	await panel()
	print("failures: ", failures)
	quit(1 if failures else 0)


func follow() -> void:
	print("--- follow")
	two_cars("kurogane_s13_street.truck", "kurogane_e36_street.truck", 12.0)
	brain.give(0, Mode.FOLLOW)
	brain.set_option(0, "dist", 8.0)
	var track := PackedVector3Array()
	var worst := [0.0]
	var seen := func():
		track.append(sim.get_ai_sense_for(1).rear)
		worst[0] = maxf(worst[0], off_track(track))
	drive(8, 40, 0.0, seen)
	print("straight: gap %.1f speed %.1f/%.1f" % [gap(), sim.get_ai_sense_for(0).vel.length() * 3.6, sim.get_speed_kmh()])
	check(absf(gap() - 8.0) < 3.0, "Keeps the distance on a straight")
	worst[0] = 0.0
	drive(6, 35, 0.35, seen)
	drive(6, 35, -0.35, seen)
	print("turns: gap %.1f off %.2f speed %.1f status %s" % [gap(), worst[0], sim.get_ai_sense_for(0).vel.length() * 3.6, brain.status(0)])
	check(worst[0] < 1.5, "Stays on the player's track in turns")
	check(gap() < 16.0 and gap() > 3.0, "Keeps up in turns")
	drive(8, 0, 0.0, seen)
	print("stopped: gap %.1f speed %.2f" % [gap(), sim.get_ai_sense_for(0).vel.length()])
	check(gap() > 4.0 and gap() < 12.0 and sim.get_ai_sense_for(0).vel.length() < 0.4, "Stops behind the player")
	# The limit holds
	brain.set_option(0, "speed", 20.0)
	var top := [0.0]
	drive(8, 45, 0.0, func(): top[0] = maxf(top[0], sim.get_ai_sense_for(0).vel.length() * 3.6))
	print("limit: %.1f" % top[0])
	check(top[0] < 24.0 and top[0] > 15.0, "Not faster than the set speed")
	# Seats
	check(brain.driving(0), "The game drives it")
	game._update_all_vehicle_visuals()
	var seated := sim.get_dummy_states().filter(func(d: Dictionary) -> bool: return d.actor_idx == 0 and d.seat_slot == 0)
	check(seated.size() == 1, "Somebody sits at its wheel")
	game._switch_next_vehicle()
	check(sim.get_active_vehicle_index() == 0 and not brain.driving(0), "Hands off the car the player takes")
	var throttle: float = 0.0
	sim.set_throttle(0.3)
	brain.tick(DT)
	throttle = sim.get_ai_sense_for(0).throttle
	check(absf(throttle - 0.3) < 0.01, "The player's pedal is left alone")
	game._switch_next_vehicle()
	check(brain.driving(0), "The order goes on when the player leaves")
	brain.stop(0)
	drive(4, 0, 0.0)
	game._update_all_vehicle_visuals()
	var at_wheel := func() -> int: return sim.get_dummy_states().filter(func(d: Dictionary) -> bool: return d.actor_idx == 0 and d.seat_slot == 0).size()
	check(at_wheel.call() == 1, "The driver of this car stays: the player has been in it")
	game.occupants.crew(0).sits = false
	drive(1, 0, 0.0)
	game._update_all_vehicle_visuals()
	check(at_wheel.call() == 0, "Without him nobody is left when the order ends")
	check(brain.order(0).is_empty() and sim.get_ai_sense_for(0).vel.length() < 0.3, "Stop parks it")


func chase() -> void:
	print("--- chase")
	two_cars("kurogane_s13_street.truck", "kurogane_e36_street.truck", 40.0)
	brain.give(0, Mode.CHASE)
	brain.set_option(0, "dist", 0.0)
	var near := [INF]
	drive(14, 40, 0.15, func(): near[0] = minf(near[0], gap()))
	print("nearest %.2f, %s" % [near[0], brain.status(0)])
	check(near[0] < 0.8, "Catches up and rams")


func flee() -> void:
	print("--- flee")
	two_cars("kurogane_s13_street.truck", "kurogane_e36_street.truck", 10.0)
	brain.give(0, Mode.FLEE)
	brain.set_option(0, "dist", 30.0)
	var far := func() -> float: return sim.get_ai_sense_for(0).rear.distance_to(sim.get_ai_sense_for(1).rear)
	drive(15, 0, 0.0)
	print("away %.1f, %s" % [far.call(), brain.status(0)])
	check(far.call() > 22.0 and far.call() < 60.0, "Runs away and waits at the set distance")
	check(sim.get_ai_sense_for(0).vel.length() < 1.0, "Waits for the player")


func tow() -> void:
	print("--- tow")
	var results := []
	for mode: int in [Mode.OFF, Mode.TOW]:
		for help in ([false] if mode == Mode.OFF else [false, true]):
			two_cars("kurogane_k250_stock.truck", "field_1.truck", 11.0)
			var a: Dictionary = sim.get_ai_sense_for(0)
			var rope: int = sim.toggle_quick_tow_rope()
			check(rope > 0, "Rope")
			sim.ai_take(0, false)
			if mode != Mode.OFF:
				brain.give(0, mode)
				brain.set_option(0, "help", help)
			var track := PackedVector3Array()
			var worst := [0.0]
			var slack := [0.0]
			var seen := func():
				track.append(sim.get_ai_sense_for(1).rear)
				worst[0] = maxf(worst[0], off_track(track))
				var r: Dictionary = brain.rope_between(0, 1)
				if not r.is_empty():
					slack[0] = maxf(slack[0], 1.0 - r.mine.distance_to(r.other) / r.rest)
			drive(6, 15, 0.0, seen)
			worst[0] = 0.0
			drive(14, 15, 0.5, seen)
			var v0: float = sim.get_speed_kmh()
			drive(6, 0, 0.0, seen)
			print("mode %d help %s: off %.2f m, slack %.2f, speed %.1f, end gap %.2f, %s" % [mode, help, worst[0], slack[0], v0, gap(), brain.status(0)])
			results.append(worst[0])
			if mode == Mode.TOW:
				check(not brain.rope_between(0, 1).is_empty(), "The rope holds")
				check(gap() > 0.3, "Does not run into the player when he stops")
	check(results[1] < 1.5 and results[2] < 1.5, "The towed truck steers along the player's track")
	check(results[0] > results[1] * 2.0, "Without it the truck cuts across")


func panel() -> void:
	print("--- panel")
	game.radial_menu.action_selected.emit("vehicle_ai")
	await process_frame
	await process_frame
	var p: PanelContainer = game.ai_panel
	check(p != null and p.visible, "The menu opens the window")
	print("name: ", p.car_name(game, 0))
	(p.find_child("AiMode%d" % Mode.CHASE, true, false) as Button).pressed.emit()
	check(brain.order(0).get("mode", 0) == Mode.CHASE, "A press gives the order")
	(p.find_child("AiDist", true, false) as HSlider).value = 25
	(p.find_child("AiManner0", true, false) as Button).pressed.emit()
	check(brain.order(0).dist == 25.0 and brain.order(0).manner == 0 and brain.defaults[Mode.CHASE].dist == 25.0, "Settings apply and are remembered")
	(p.find_child("AiMode%d" % Mode.TOW, true, false) as Button).pressed.emit()
	check(p.find_child("AiRope", true, false) != null, "The tow order has a rope button")
	(p.find_child("AiStop", true, false) as Button).pressed.emit()
	check(brain.order(0).is_empty(), "Stop")
	# Deleting the player's car: the order stays with the other one, nothing dangles.
	brain.give(0, Mode.FOLLOW, brain.uid(1))
	check(game._remove_active_vehicle(), "Delete the followed car")
	brain.tick(DT)
	p.refresh()
	check(brain.own_cars().size() == 1 and brain._trails.is_empty(), "Alone: nobody to follow")
	check(game.radial_menu.has_icon_for("vehicle_ai"), "Menu icon")
