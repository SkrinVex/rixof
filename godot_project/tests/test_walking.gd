extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. The player out of the car, other players on foot, what travels between them.
## With RIXOF_MP_URL=http://host:port of a server also two real clients in one room.
var failures := 0
var game: Main
var sim: RoRSimulationNode
var mp
var _clock := 0


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func at(rig: Node3D, bone: String) -> Vector3:
	return rig._skel.global_transform * rig._skel.get_bone_global_pose(rig._bone[bone]).origin


func driver(ai: int) -> bool:
	return sim.get_dummy_states().any(func(st: Dictionary) -> bool: return st.actor_idx == ai and st.seat_slot == 0)


func load_car(file: String) -> void:
	for i in game.VEHICLE_CATALOG.size():
		for j in game.VEHICLE_CATALOG[i].configs.size():
			if str(game.VEHICLE_CATALOG[i].configs[j].path).ends_with("/" + file):
				game.selected_vehicle_idx = i
				game.selected_config_idx = j
	game._load_initial_vehicle()
	frame()


func frame() -> void:
	sim.step_exact_substeps(33)
	game._update_all_vehicle_visuals()


func say(msg: Dictionary) -> void:
	mp._handle_text_packet(JSON.stringify(msg))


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
	mp = game.mp_client
	sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	game._set_app_state(Main.AppState.PLAYING)
	sim.set_paused(false)
	load_car("kurogane_s86_gt.truck")
	_own()
	_look()
	_others()
	if OS.get_environment("RIXOF_MP_URL") != "":
		await _live()
	print("walking: %d failures" % failures)
	game.queue_free()
	await process_frame
	quit(1 if failures else 0)


func _own() -> void:
	check(driver(0), "A driver sits in the car")
	game.enter_walk_mode()
	game._step_walk_mode(0.016)
	frame()
	var foot = game.on_foot
	check(not driver(0) and foot.body != null and foot.body.visible, "He got out and stands beside it")
	check(foot.body.skin_id == "voditel", "In the skin of the driver")
	check(foot.third, "Seen from behind after the outside view")
	var g := float(sim.get_surface_height_at(game.walk_pos.x, game.walk_pos.z))
	for i in 60:
		game._step_walk_mode(0.016)
		game._update_camera(0.016)
	check(absf(at(foot.body, "foot.L").y - g - 0.095) < 0.03 and absf(at(foot.body, "foot.R").y - g - 0.095) < 0.03, "Standing on both feet")
	check(at(foot.body, "head").y - g > 1.45, "Upright")

	# Away from the car, straight ahead.
	game.walk_yaw += PI
	var from: Vector3 = game.walk_pos
	var ankles := [INF, -INF]
	var slide := 0.0
	var planted := 0
	var prev := Vector3.INF
	Input.parse_input_event(_key(KEY_W, true))
	Input.flush_buffered_events()
	for i in 150:
		game._step_walk_mode(1.0 / 60.0)
		game._update_camera(1.0 / 60.0)      # a figure far from the camera is not posed
		var a := at(foot.body, "foot.L")
		if i > 40:
			ankles = [minf(ankles[0], a.y - g), maxf(ankles[1], a.y - g)]
			if prev != Vector3.INF and a.y - g < 0.1:
				slide += a.distance_to(prev) * 60.0
				planted += 1
			prev = a
	var gone: float = from.distance_to(game.walk_pos)
	check(gone > 5.0 and gone < 7.0, "Walks %.1f m in 2.5 s" % gone)
	check(ankles[0] > 0.08 and ankles[1] > 0.17 and ankles[1] < 0.35, "Feet rise and fall, never through the ground: %s" % [ankles])
	check(planted > 15 and slide / planted < 0.2, "A planted foot stays, %.2f m/s" % (slide / maxi(planted, 1)))
	Input.parse_input_event(_key(KEY_W, false))
	Input.flush_buffered_events()

	# Jump
	game._walk_jump_queued = true
	var high := 0.0
	for i in 100:
		game._step_walk_mode(1.0 / 60.0)
		game._update_camera(1.0 / 60.0)      # a figure far from the camera is not posed
		high = maxf(high, minf(at(foot.body, "foot.L").y, at(foot.body, "foot.R").y) - g)
	check(high > 0.25, "Both feet leave the ground in a jump: %.2f" % high)
	check(minf(at(foot.body, "foot.L").y, at(foot.body, "foot.R").y) - g < 0.13, "And land: %.3f %.3f %s" % [at(foot.body, "foot.L").y - g, at(foot.body, "foot.R").y - g, foot.body._air_time])

	# Views
	for i in 90:
		game._update_camera(0.016)
	var behind: Vector3 = game.camera.global_position - foot.eye()
	check(behind.length() > 2.5 and behind.dot(-game.camera.global_basis.z) < 0.0 and foot.body._head_visible, "The camera is behind, %.1f m" % behind.length())
	game.walk_pitch = 1.2      # looks up: the camera would be under the ground
	for i in 60:
		game._update_camera(0.016)
	check(game.camera.global_position.y > g + 0.05, "The ground stops the camera")
	game._cycle_camera()
	game._step_walk_mode(0.016)
	game._update_camera(0.016)
	check(not foot.third and game.camera.global_position.distance_to(foot.eye()) < 0.05 and not foot.body._head_visible, "The camera button changes to the eyes")
	game._cycle_camera()

	# Another skin on foot does not put a driver into the car
	game._sandbox_panels._on_skin_chosen(0, "ment")
	game._step_walk_mode(0.016)
	frame()
	check(foot.body.skin_id == "ment" and not driver(0), "The skin changes on foot")
	game._sandbox_panels._on_skin_chosen(0, "crash_dummy")
	game._step_walk_mode(0.016)
	check(foot.body.skin_id == "crash_dummy" and foot.body.has_model(), "The crash dummy walks too")
	game._sandbox_panels._on_skin_chosen(0, "ment")
	game.exit_walk_mode()
	frame()
	check(foot.body == null and driver(0), "Back in the car: the figure is gone, the driver is there")
	game.camera_mode = Main.View.COCKPIT
	game.enter_walk_mode()
	check(not foot.third, "From the cabin one gets out in first person")
	game.exit_walk_mode()
	check(game.camera_mode == Main.View.COCKPIT, "And returns to the cabin")
	game.camera_mode = Main.View.ORBIT


func _key(code: Key, down: bool) -> InputEventKey:
	var e := InputEventKey.new()
	e.keycode = code
	e.physical_keycode = code
	e.pressed = down
	return e


## Diagram and map of the interface editor
func _look() -> void:
	game.show_damage_diagram = false
	game._save_persistent_settings()
	var cfg := ConfigFile.new()
	cfg.load(Main.SETTINGS_CFG_PATH)
	check(cfg.get_value("hud", "show_damage_diagram", true) == false, "The hidden damage diagram is remembered")
	game.show_damage_diagram = true


func _others() -> void:
	mp.in_room = true
	mp.my_peer_id = 1
	say({"type": "peer_joined", "peer": {"peer_id": 2, "nickname": "Second"}})
	var fam: Dictionary = game.VEHICLE_CATALOG[game.selected_vehicle_idx]
	var p := game.sim_node.get_vehicle_position()
	say({"type": "vehicle_spawned", "peer_id": 2, "vehicle": {"stream_id": 1, "source": "builtin", "vehicle_id": fam.id,
		"config_id": game._get_config_entry(game.selected_vehicle_idx, game.selected_config_idx).id, "spawn_pos": [p.x + 6, p.y, p.z], "spawn_yaw": 0.0}})
	say({"type": "vehicle_custom", "peer_id": 2, "custom": {"driver": "ded_kepka", "paint": [1, 0, 0, 1]}})
	game.camera.global_position = p + Vector3(3, 2, 0)
	frame()
	var ai: int = mp.remote_peers[2].actor_idx
	check(ai > 0 and driver(ai), "The other player sits in his car")
	check(game.vehicle_slots[ai].custom.get("paint") == [1.0, 0.0, 0.0, 1.0], "In his colour")
	var walk := {"on_foot": true, "pos": [p.x + 6, 0, p.z + 3], "yaw": 0.0, "vel": [0, 0, -2], "grounded": true, "skin": "ded_kepka"}
	say({"type": "player_walk", "peer_id": 2, "walk": walk})
	frame()
	var av = mp.remote_peers[2].avatar
	check(av != null and av.visible and av.skin_id == "ded_kepka" and av.has_model(), "He gets out in his skin")
	check(not driver(ai), "Nobody left at his wheel")
	var z0: float = av.global_position.z
	for i in 60:
		if i % 3 == 0:
			walk.pos[2] -= 0.1
			say({"type": "player_walk", "peer_id": 2, "walk": walk})
		av._process(1.0 / 60.0)
	check(av.global_position.z < z0 - 1.6 and av._speed > 1.6, "He walks: %.1f m" % (z0 - av.global_position.z))
	walk.skin = "usatiy"
	say({"type": "player_walk", "peer_id": 2, "walk": walk})
	av = mp.remote_peers[2].avatar
	check(av.skin_id == "usatiy", "He changes the skin on foot")
	walk.erase("skin")
	say({"type": "player_walk", "peer_id": 2, "walk": walk})
	check(mp.remote_peers[2].avatar.skin_id == "ded_kepka", "An older version: the skin from the wheel")
	walk.skin = "../../nothing"
	say({"type": "player_walk", "peer_id": 2, "walk": walk})
	check(mp.remote_peers[2].avatar.skin_id == "crash_dummy", "An unknown skin is a dummy")
	walk.on_foot = false
	say({"type": "player_walk", "peer_id": 2, "walk": walk})
	frame()
	check(not mp.remote_peers[2].avatar.visible and driver(ai), "He is back at the wheel")
	say({"type": "peer_left", "peer_id": 2, "nickname": "Second"})
	frame()
	check(sim.get_vehicle_count() == 1 and mp.remote_peers.is_empty(), "He left with his car")
	mp.in_room = false


func _live() -> void:
	var url := OS.get_environment("RIXOF_MP_URL")
	var other = load("res://scripts/MultiplayerClient.gd").new()      # the second player: only his connection
	root.add_child(other)
	other.set_process(false)
	other.server_url = url
	other.nickname = "Second"
	mp.server_url = url
	mp.nickname = "First"
	load_car("kurogane_s86_gt.truck")
	mp.create_room({"name": "Test", "map_id": str(game.TERRAIN_CATALOG[game.loaded_terrain_idx].get("id", "")) if game.loaded_terrain_idx >= 0 else "", "is_private": true})
	await _until(func() -> bool: return mp.in_room, other)
	check(mp.in_room, "Room on the server")
	other.join_room(str(mp.current_room.code))
	await _until(func() -> bool: return other.in_room, other)
	check(other.in_room and other.remote_peers.has(mp.my_peer_id), "The second one is in")
	mp.announce_local_vehicle(sim.get_vehicle_position(), 0.0)
	game.occupants._sent = ""
	frame()
	game.enter_walk_mode()
	for i in 30:
		game._step_walk_mode(0.016)
		await _until(func() -> bool: return false, other, 2)
	var me: Dictionary = other.remote_peers[mp.my_peer_id]
	check(not me.vehicle.is_empty() and me.custom.get("driver") == "ment", "Car and driver arrive: %s" % [me.custom])
	check(me.walk.get("on_foot") == true and me.walk.get("skin") == "ment", "The walk and the skin arrive: %s" % [me.walk])
	game.exit_walk_mode()
	await _until(func() -> bool: return other.remote_peers[mp.my_peer_id].walk.get("on_foot") == false, other)
	check(other.remote_peers[mp.my_peer_id].walk.get("on_foot") == false, "And getting in")
	other.leave_room("")
	mp.leave_room("")


func _until(done: Callable, other: Node, frames := 300) -> void:
	_clock = maxi(_clock, Time.get_ticks_msec() - 500)
	for i in frames:
		if done.call():
			return
		var now := Time.get_ticks_msec()
		mp.tick((now - _clock) * 0.001)      # real time: pings go by it
		other.tick((now - _clock) * 0.001)
		_clock = now
		OS.delay_msec(5)
		await process_frame
