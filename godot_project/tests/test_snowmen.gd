extends SceneTree
# Snowmen: how they stand, break and melt (simulation alone), then the ones of a map, the garage, saves and the replay (the game).
const SHAPES := preload("res://scripts/main/SnowmanShapes.gd")
const START := Vector3(2048, 0, 2048)
var failures := 0
var sim: RoRSimulationNode


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	_physics()
	await _game()
	print("Snowmen failures ", failures)
	quit(1 if failures else 0)


func config(file: String) -> String:
	return FileAccess.get_file_as_string("res://assets/config/%s.cfg" % file)


func teach(to: RoRSimulationNode) -> void:
	var kinds := []
	var shapes := SHAPES.new()
	for i in SHAPES.KINDS.size():
		kinds.append({"balls": SHAPES.KINDS[i].radius.size(), "radius": SHAPES.KINDS[i].radius, "things": shapes.things(i)})
	to.set_snowman_kinds(kinds)


func wait(seconds: float) -> void:
	for i in ceili(seconds * 30.0):
		sim.step_simulation(1.0 / 30.0)


## Drives into a snowman. What was left after it.
func hit(kmh: float, kind := 0) -> Dictionary:
	sim.clear_snowmen()
	sim.teleport_active_vehicle(START, 0.0, true)
	sim.set_engine_running(true)
	sim.set_ignition_contact(true)
	sim.set_parking_brake(false)
	sim.set_gearbox_mode(0)
	sim.step_exact_substeps(1000)
	for i in 900:
		if sim.get_speed_kmh() >= kmh:
			break
		sim.set_throttle(clampf((kmh - sim.get_speed_kmh()) * 0.2 + 0.2, 0, 1))
		sim.step_exact_substeps(33)
	sim.set_throttle(0.0)
	var dir: Vector3 = sim.get_vehicle_direction()
	var at: Vector3 = sim.get_vehicle_position() + dir * (4.0 + kmh / 3.6 * 0.1)
	at.y = 0.0
	var id := sim.add_snowman(kind, at, atan2(-dir.x, -dir.z), 1.0, 5, 0)
	var was := sim.get_snowman(id)
	sim.take_snow_bursts()
	var speed: float = sim.get_speed_kmh()
	var broken: int = sim.get_broken_beam_count()
	var most := 0.0
	var high := 0.0
	var bursts := [0, 0, 0, 0]
	for i in 150:
		sim.step_exact_substeps(33)
		most = maxf(most, sim.get_snow_push(0))
		high = maxf(high, sim.get_snowman(id).height)
		for b: Dictionary in sim.take_snow_bursts():
			bursts[int(b.type)] += 1
	var s := sim.get_snowman(id)
	return {"pieces": s.pieces, "lost": 1.0 - s.snow / was.snow, "push": most, "high": high, "slower": speed - sim.get_speed_kmh(), "broken": sim.get_broken_beam_count() - broken, "bursts": bursts, "standing": s.untouched}


func _physics() -> void:
	sim = RoRSimulationNode.new()
	sim.init_world(config("ground_models"), config("torque_models"), config("inertia_models"))
	sim.load_custom_terrain(4096, 1, 4096, START, -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	sim.set_winter_mode(true)
	teach(sim)
	# Left alone
	for i in SHAPES.KINDS.size():
		sim.add_snowman(i, START + Vector3(3.0 * i - 15.0, 0, 20), 0.3 * i, 1.0, i, i)
	wait(20.0)
	var alone := true
	for i in SHAPES.KINDS.size():
		var s := sim.get_snowman(i + 1)
		alone = alone and s.untouched and not s.moving and s.melted == 0.0
	check(alone, "In the frost every kind stands for ever")
	var saved := sim.save_snowmen()
	sim.clear_snowmen()
	check(sim.restore_snowmen(saved) and sim.get_snowman_revisions().size() == 3 * SHAPES.KINDS.size(), "They come back from a save (%d bytes)" % saved.size())
	var bad := saved.duplicate()
	bad.resize(saved.size() / 2)
	check(not sim.restore_snowmen(bad) and sim.get_snowman_revisions().size() == 3 * SHAPES.KINDS.size(), "Half a save changes nothing")

	# In the way of a car
	var truck := "res://assets/vehicles/kurogane_e36/kurogane_e36_street.truck"
	sim.load_vehicle_from_text(FileAccess.get_file_as_string(truck), truck)
	sim.set_physics_detail(0)
	sim.clear_snowmen()
	var slow := hit(5.0)
	check(slow.pieces > 3 and slow.lost < 0.05, "At 5 km/h it tips over, hardly any snow is crushed: %s" % slow)
	var fast := hit(40.0)
	check(fast.pieces > 20 and fast.lost > 0.08 and fast.bursts[0] > 0 and fast.bursts[1] > 5, "At 40 km/h it bursts: %s" % fast)
	check(fast.high < 6.0 and fast.slower > 2.0 and fast.slower < 14.0 and fast.broken == 0, "The car gets slower and stays in one piece")
	check(fast.push > slow.push and fast.push < 46000.0, "The push has a limit")
	sim.clear_snowmen()
	sim.step_exact_substeps(33)
	check(sim.get_snow_push(0) == 0.0, "No snowman, no push")
	sim.teleport_active_vehicle(START, 0.0, true)
	sim.set_parking_brake(true)

	# Somebody on foot does not walk through it
	var id := sim.add_snowman(0, START + Vector3(0, 0, 30), 0.0, 1.0, 5, 0)
	var feet := START + Vector3(0, 0, 27)
	var pace := Vector3.ZERO
	var closest := INF
	for i in 90:
		var step: Dictionary = sim.step_walker(feet, pace, Vector3(0, 0, 1.6), false, 1.0 / 30.0)
		feet = step.pos
		pace = step.vel
		closest = minf(closest, feet.distance_to(START + Vector3(0, feet.y, 30)))
		sim.step_simulation(1.0 / 30.0)
	check(closest > 0.6 and sim.get_snowman(id).untouched, "Who walks goes round it: %.2f m from its middle" % closest)
	sim.clear_snowmen()
	id = sim.add_snowman(0, START + Vector3(0, 0, 30), 0.0, 1.0, 5, 0)
	sim.knock_snowman(id, sim.get_snowman(id).at + Vector3(0, 1.45, 0.2), Vector3(0, 6, -60))
	wait(3.0)
	var head := sim.get_snowman(id)
	check(not head.untouched and head.pieces > 1 and head.height < 1.4, "A blow takes the head off")
	wait(12.0)
	check(not sim.get_snowman(id).moving, "What fell comes to rest")

	# Summer
	sim.clear_snowmen()
	sim.set_winter_mode(false)
	sim.set_warmth(1.0)
	var melting := []
	id = sim.add_snowman(5, START + Vector3(0, 0, 30), 0.0, 1.0, 5, 0)
	for k in 8:
		wait(15.0)
		melting.append(sim.get_snowman(id).melted)
	var steady := true
	for k in 7:
		steady = steady and melting[k + 1] >= melting[k]
	check(steady and melting[1] > 0.1 and melting[1] < 0.75 and melting[7] > 0.95, "In summer it is gone in about two minutes: %s" % [melting])
	wait(200.0)
	check(sim.get_snowman(id).is_empty(), "Its puddle dries and its things go")
	sim.set_winter_mode(true)
	id = sim.add_snowman(5, START + Vector3(0, 0, 30), 0.0, 1.0, 5, 0)
	wait(30.0)
	check(sim.get_snowman(id).melted == 0.0, "In winter it does not melt")
	sim.free()


func _game() -> void:
	var game: Main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	while not game._startup_ready:
		await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	sim = game.sim_node
	var men := game.snowmen
	for i in game.TERRAIN_CATALOG.size():
		if str(game.TERRAIN_CATALOG[i].get("id", "")) == "rixof_proving_grounds":
			game.selected_terrain_idx = i
	game.winter_mode = false
	await game._load_selected_terrain()
	game._load_initial_vehicle()
	game._set_app_state(Main.AppState.PLAYING)
	for i in 40:
		await process_frame
	check(men._places.size() > 8 and sim.get_snowman_revisions().is_empty(), "No snowmen on the map in summer")
	game.set_winter_mode(true)
	for i in 80:
		await process_frame
	var count := sim.get_snowman_revisions().size() / 3
	check(count == men._places.size() and men._drawn.size() == count, "In winter all %d of them stand" % count)

	# The garage
	game.return_state = Main.AppState.PLAYING
	game._set_app_state(Main.AppState.VEHICLE_SELECT)
	game._garage_ui._set_garage_category("prop")
	var card: Node = game.vehicle_grid.get_node_or_null("SnowmanCard")
	check(card != null and card.get_index() == 0, "The garage has them among the props")
	(card.get_node("CardClickBtn") as Button).disabled = false
	game._garage_ui._on_snowman_clicked()
	check(game.vehicle_grid.get_child_count() == SHAPES.KINDS.size() and game.btn_vehicle_replace.disabled, "All kinds are on show")
	var pictures := true
	for i in SHAPES.KINDS.size():
		pictures = pictures and game._load_texture(game._garage_ui._snowman_picture(i)) != null
	check(pictures, "Every kind has its picture")
	var cars: int = sim.get_vehicle_count()
	game.pending_snowman = 3
	game._refresh_selector_highlights()
	game.btn_vehicle_spawn_new.pressed.emit()
	var own: Dictionary = sim.get_snowman(men._own[-1]) if men.own_count() == 1 else {}
	check(own.get("kind", -1) == 3 and sim.get_vehicle_count() == cars and game.app_state == Main.AppState.PLAYING, "One is built, no vehicle is added")
	var ahead: Vector3 = own.at - sim.get_vehicle_position()
	check(ahead.normalized().dot(sim.get_vehicle_direction()) > 0.9 and ahead.length() < 12.0, "It stands before the car")
	for i in Snowmen.own_limit() + 3:
		men.build(i % 11, Vector3(700, 0, 250 + 3 * i), 0.0)
	check(men.own_count() == Snowmen.own_limit(), "There is a limit, the oldest one goes")

	# Saves
	men.remove_own()
	men.build_here(5)
	var id: int = men._own[0]
	sim.knock_snowman(id, sim.get_snowman(id).at + Vector3(0, 0.5, 0.4), Vector3(0, 20, -330))
	for i in 60:
		await process_frame
	var before: Dictionary = sim.get_snowman(id)
	var slot: String = game.world_saves.save_world("Snowmen")
	men.remove_own()
	check(not slot.is_empty() and await game.world_saves.load_world(slot), "The world with them is saved and loaded %s" % game.world_saves.last_error)
	var after: Dictionary = sim.get_snowman(men._own[0]) if men.own_count() == 1 else {}
	check(before.pieces > 3 and after.get("pieces", 0) == before.pieces and absf(after.snow - before.snow) < 0.5, "The broken one lies there as it did: %d pieces" % before.pieces)
	check(sim.get_snowman_revisions().size() / 3 == count + 1, "So do those of the map")

	# The replay
	game.replay.enabled = true
	game.replay.state_changed()
	men.remove_own()
	men.build_here(0)
	id = men._own[0]
	for i in 40:
		await process_frame
	sim.knock_snowman(id, sim.get_snowman(id).at + Vector3(0, 0.5, 0.4), Vector3(0, 40, -400))
	var moments := {}
	for i in 60:
		await process_frame
		if i % 12 == 5:
			moments[sim.get_replay_info().clock] = _revision(id)
	game._set_app_state(Main.AppState.PAUSED)
	game.replay.open()
	game.replay._pause()
	var same := game.replay.active
	for t: float in moments:
		game.replay.seek(t - game.replay._clip_start)
		var shown := _revision(id)
		same = same and (shown == -1 or absi(shown - moments[t]) < 12)
		same = same and men._drawn.has(id)
	check(same and moments.size() == 5, "The replay shows it falling apart: %s" % [moments])
	game.replay.close()
	game._set_app_state(Main.AppState.PLAYING)
	await process_frame
	check(_revision(id) >= moments.values()[-1], "And then the present again")
	men.remove_own()
	await process_frame
	check(men._drawn.size() == sim.get_snowman_revisions().size() / 3, "Nothing is left of those that were taken away")
	game.queue_free()
	await process_frame


func _revision(id: int) -> int:
	var list: PackedInt32Array = sim.get_snowman_revisions()
	for i in range(0, list.size(), 3):
		if list[i] == id:
			return list[i + 1]
	return -2
