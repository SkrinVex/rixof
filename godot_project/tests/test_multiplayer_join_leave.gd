extends SceneTree
# Players who join, change cars or leave while the map is still loading: afterwards every player has exactly one car and
# nobody leaves a ghost behind.

var bad := 0

func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		bad += 1

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	var main: Node = load("res://scenes/Main.tscn").instantiate()
	root.add_child(main)
	while not main._startup_ready:
		await process_frame
	main.boot_splash.skip_immediately()
	main.hardware_notice.skip_immediately()
	main.traffic.enabled = false
	main.set_process(false)
	main.set_physics_process(false)
	var sim: RoRSimulationNode = main.sim_node
	sim.sync_step()
	sim.load_custom_terrain(1024, 1, 1024, Vector3(512, 0, 512), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	main._load_initial_vehicle()
	sim.set_paused(false)
	var mc: MultiplayerClient = main.mp_client
	mc.in_room = true
	mc.my_peer_id = 1
	mc.current_room = {"players": 1}
	var say := func(msg: Dictionary) -> void: mc._handle_text_packet(JSON.stringify(msg))
	var fam: Dictionary = main.VEHICLE_CATALOG[0]
	var cfg: Dictionary = fam["configs"][0]
	var arrive := func(pid: int) -> void:
		say.call({"type": "peer_joined", "players": pid, "peer": {"peer_id": pid, "nickname": "Peer%d" % pid}})
		say.call({"type": "vehicle_spawned", "peer_id": pid, "nickname": "Peer%d" % pid, "vehicle": {
			"stream_id": 1, "source": "builtin", "vehicle_id": str(fam.get("id", "")), "config_id": str(cfg.get("id", "")),
			"config_file": str(cfg["path"]).get_file(), "display_name": "Car", "category": "vehicle",
			"spawn_pos": [512.0 + 8.0 * pid, 0.5, 512.0], "spawn_yaw": 0.0}})
	var actor := func(pid: int) -> int: return int(mc.remote_peers[pid]["actor_idx"]) if mc.remote_peers.has(pid) else -1
	var tidy := func(cars: int) -> bool:
		return sim.get_vehicle_count() == cars and main.vehicle_slots.size() == cars and not sim.is_actor_networked(0)

	arrive.call(2)
	check(actor.call(2) == 1 and tidy.call(2), "a player who joins during play gets a car")

	main.loading_async = true
	arrive.call(3)
	check(actor.call(3) == -1 and tidy.call(2), "no car is added while the map loads")
	main.loading_async = false
	mc.match_cars_to_peers()
	check(actor.call(3) == 2 and tidy.call(3), "a player who joined during loading gets a car afterwards")

	main.loading_async = true
	say.call({"type": "peer_left", "peer_id": 2, "nickname": "Peer2", "players": 2})
	check(sim.get_vehicle_count() == 3, "no car is removed while the map loads")
	main.loading_async = false
	mc.match_cars_to_peers()
	check(tidy.call(2) and actor.call(3) == 1 and sim.is_actor_networked(1), "the car of a player who left during loading goes, the others keep theirs")
	mc.match_cars_to_peers()
	check(tidy.call(2) and actor.call(3) == 1, "matching again changes nothing")

	say.call({"type": "vehicle_removed", "peer_id": 3})
	mc.match_cars_to_peers()
	check(tidy.call(1) and actor.call(3) == -1, "a car its owner put away does not come back")

	# The car of the one who leaves was just touching ours: our wheels must forget it (the memory itself is checked in
	# test_integration_ror.cpp).
	arrive.call(4)
	sim.teleport_active_vehicle(sim.get_vehicle_position_for(actor.call(4)) + Vector3(0.6, 1.2, 0.4), 0.7, true)
	sim.step_exact_substeps(1200)
	say.call({"type": "peer_left", "peer_id": 4, "nickname": "Peer4", "players": 1})
	for i in 40:
		sim.step_exact_substeps(100)
		sim.get_wheel_contacts_for(0)
	check(tidy.call(1) and sim.get_vehicle_position_for(0).is_finite() and sim.get_wheel_contacts_for(0).size() > 0, "driving goes on after the car on top of which we stood has left")

	mc.in_room = false
	main._set_app_state(Main.AppState.PLAYING)
	main.enter_walk_mode()
	check(main.is_walking, "getting out of the car works")
	main.exit_walk_mode(0)

	print("ALL PASSED" if bad == 0 else "%d FAILED" % bad)
	quit(bad)
