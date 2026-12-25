extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. The driver in the running game: sits still under hard braking; a wall tears
## the hands off the wheel and throws the head, and the view from the cabin with it; in a car that rolls over they are tossed
## about; afterwards they hold the wheel again.
const CARS := ["kurogane_s86_gt", "kurogane_f82_street"]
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
	for st: Dictionary in game._dummy_cached_states:
		if st.seat_slot == 0 and st.actor_idx == 0:
			return st
	return {}


func key(code: Key, down: bool) -> void:
	var e := InputEventKey.new()
	e.keycode = code
	e.physical_keycode = code
	e.pressed = down
	Input.parse_input_event(e)


## Up to that speed on an empty plain, in the driver's own view.
func start(kmh: float) -> Vector3:
	game._load_initial_vehicle()
	sim.teleport_active_vehicle(Vector3(2048, 0.3, 2048), 0.0, true)
	game.camera_mode = Main.View.COCKPIT
	game.cockpit_index = 0
	game._update_vehicle_lod_visibility()
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	for i in 40:
		await process_frame
	var dir := sim.get_vehicle_direction()
	dir = (dir - Vector3.UP * dir.y).normalized()
	key(KEY_W, true)
	for i in 900:
		await process_frame
		if sim.get_speed_kmh() > kmh:
			break
	key(KEY_W, false)
	return dir


## Where hand, head and view are in the car.
func pose() -> Dictionary:
	var st := driver()
	var rig: OccupantRig = game._dummy_rigs.get(int(st.get("id", -1)))
	var inv := (st.frame as Transform3D).affine_inverse()
	var bone := func(n: String) -> Vector3: return inv * (rig._skel.global_transform * rig._skel.get_bone_global_pose(rig._bone[n])).origin
	return {"left": bone.call("hand.L"), "right": bone.call("hand.R"), "head": bone.call("head"), "eye": inv * game.camera.global_position}


## The farthest each of them gets from `rest` in that time, how loose the hands are, how far the view leans. `held`: the calmer
## hand, the other one may be on the gear lever.
func watch(rest: Dictionary, seconds: float, each := Callable()) -> Dictionary:
	var most := {"left": 0.0, "right": 0.0, "head": 0.0, "eye": 0.0, "off": 0.0, "tilt": 0.0, "out": false}
	for i in roundi(seconds * 30.0):
		if each.is_valid():
			each.call(i)
		await process_frame
		var st := driver()
		if st.is_empty():
			most.out = true
			break
		var now := pose()
		for k: String in ["left", "right", "head", "eye"]:
			most[k] = maxf(most[k], (now[k] as Vector3).distance_to(rest[k]))
		most.off = maxf(most.off, maxf(st.hands_off.x, st.hands_off.y))
		most.tilt = maxf(most.tilt, (game.occupants._tilt as Vector2).length())
		most.out = most.out or bool(st.ejected)
	most.hand = maxf(most.left, most.right)
	most.held = minf(most.left, most.right)
	return most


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
	for car: String in CARS:
		for i in game.VEHICLE_CATALOG.size():
			for j in game.VEHICLE_CATALOG[i].configs.size():
				if str(game.VEHICLE_CATALOG[i].configs[j].path).ends_with("/%s.truck" % car):
					game.selected_vehicle_idx = i
					game.selected_config_idx = j
		var flat := func() -> void: sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
		flat.call()
		await start(60.0)
		var rest := pose()
		key(KEY_S, true)
		var seen: Dictionary = await watch(rest, 1.8)
		key(KEY_S, false)
		check(seen.off == 0.0 and seen.held < 0.12, "%s, hard braking: holds the wheel (hand %.0f cm, head %.0f cm)" % [car, seen.held * 100.0, seen.head * 100.0])

		var dir: Vector3 = await start(45.0)
		rest = pose()
		var wall := sim.get_vehicle_position() + dir * 7.0
		wall.y = 0.0
		sim.add_terrain_collision_box(wall, Vector3(0, rad_to_deg(atan2(dir.x, dir.z)), 0), Vector3(-6, -1, -0.5), Vector3(6, 2, 0.5), Vector3.ZERO, false, false, Vector3.ONE, "concrete")
		seen = await watch(rest, 1.6)
		check(seen.off > 0.7 and seen.hand > 0.12, "%s, a wall at 45 km/h: hands torn off (%.0f cm)" % [car, seen.hand * 100.0])
		check(seen.head > 0.12, "%s: the head flies %.0f cm" % [car, seen.head * 100.0])
		check(seen.eye > 0.06 and seen.eye < 0.6, "%s: and the view with it, %.0f cm" % [car, seen.eye * 100.0])
		check(not seen.out, "%s: the belt holds" % car)
		await watch(rest, 4.5)
		var after := pose()
		check(maxf(driver().hands_off.x, driver().hands_off.y) < 0.05 and (after.head as Vector3).distance_to(rest.head) < 0.15, "%s: sits and holds the wheel again (head %.0f cm)" % [car, (after.head as Vector3).distance_to(rest.head) * 100.0])

		flat.call()
		dir = await start(40.0)
		rest = pose()
		var pos := sim.get_vehicle_position()
		var right := dir.cross(Vector3.UP)
		var nodes: PackedVector3Array = PackedVector3Array(Array(sim.get_grabbable_nodes_for(0)))
		var pull := 0
		var far := -INF
		for k in nodes.size():
			var side := -(nodes[k] - pos).dot(right) - absf((nodes[k] - pos).dot(dir)) * 0.3
			if side > far:
				far = side
				pull = k
		var roll := func(i: int) -> void:
			if i < 26:
				sim.set_node_grab(0, pull, sim.get_vehicle_position() + dir * 0.6 + Vector3.UP * (2.2 + i * 0.06) + right * (i * 0.09 - 0.8), 7.0)
			elif i == 26:
				sim.clear_node_grab()
		seen = await watch(rest, 3.0, roll)
		check(seen.off > 0.3 and seen.head > 0.08, "%s rolls over: tossed about, head %.0f cm, hand %.0f cm" % [car, seen.head * 100.0, seen.hand * 100.0])
		check(seen.tilt > 0.05 or seen.eye > 0.08, "%s: the view too (%.0f cm, %.0f deg)" % [car, seen.eye * 100.0, rad_to_deg(seen.tilt)])
		check(not seen.out, "%s: nobody falls out of a closed car" % car)
	print("test_driver_thrown: ", "FAILED %d" % failures if failures else "all passed")
	quit(1 if failures else 0)
