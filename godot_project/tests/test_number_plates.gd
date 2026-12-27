extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. Number plates: what may be written, the places on our cars, the menu tab,
## what is remembered, and plates that are knocked off, lie about, are picked up and come back with a repair.
const PlatesScript := preload("res://scripts/main/Plates.gd")
const CARS := ["kurogane_s86_gt", "kurogane_f82_street", "kurogane_e36_street", "kurogane_s13_street", "kurogane_s13_drift", "kurogane_k250_stock", "sever107", "sever107police", "sever107tow"]
var failures := 0
var game: Main
var sim: RoRSimulationNode
var home: Vector3
var lane := 0


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func load_car(file: String) -> bool:
	var found := false
	for i in game.VEHICLE_CATALOG.size():
		for j in game.VEHICLE_CATALOG[i].configs.size():
			if str(game.VEHICLE_CATALOG[i].configs[j].path).get_file() == file + ".truck":
				game.selected_vehicle_idx = i
				game.selected_config_idx = j
				found = true
	if found:
		game._load_initial_vehicle()
		settle(1000)
	return found


func settle(substeps := 33) -> void:
	sim.step_exact_substeps(substeps)
	game.camera.global_position = sim.get_vehicle_position() + Vector3(3, 1.5, 0)
	game._update_vehicle_lod_visibility()
	game._update_all_vehicle_visuals()


## As in the game: this is what a replay records.
func frame() -> void:
	sim.step_simulation(1.0 / 60.0)
	game.camera.global_position = sim.get_vehicle_position() + Vector3(3, 1.5, 0)
	game._update_vehicle_lod_visibility()
	game._update_all_vehicle_visuals()


func state(rear := false) -> Dictionary:
	return sim.get_plate_state_for(sim.get_active_vehicle_index(), rear)


func writing() -> void:
	for style: String in PlateFace.STYLES:
		var spec: Dictionary = PlateFace.STYLES[style]
		check(PlateFace.complete(style, "text", spec.sample[0]) and PlateFace.complete(style, "region", spec.sample[1]), "%s: the sample is a full number" % style)
		if style != "own":
			var good := true
			for i in 200:
				var r := PlateFace.random(style)
				good = good and PlateFace.complete(style, "text", r.text) and (style == "own" or PlateFace.complete(style, "region", r.region))
			check(good, "%s: random numbers follow the rule" % style)
	check(PlateFace.filter("ru", "text", "а 123 вс 77") == "A123BC", "Cyrillic letters, spaces and what is too much")
	check(PlateFace.filter("ru", "text", "Ж1Q23") == "" and PlateFace.filter("ru", "text", "12A") == "A", "Only the letters of the country, in their places")
	check(PlateFace.filter("kz", "text", "777skr") == "777SKR" and PlateFace.filter("kz", "region", "101") == "10", "Kazakhstan: 777 SKR 10")
	check(not PlateFace.complete("ru", "text", "A12") and not PlateFace.complete("ru", "region", "7"), "An unfinished number is not put on")
	check(PlateFace.filter("own", "text", "SkrinVex_2026_long") == "SkrinVex_202", "Own text ends where the plate does")
	check(PlatesScript.clean({"style": "zz"}).is_empty() and PlatesScript.clean("x").is_empty() and PlatesScript.clean({"style": "ru", "text": "1", "region": "77"}).is_empty(), "Nonsense from a file or the network is no plate")
	var c := PlatesScript.clean({"style": "own", "text": "A", "look": 99, "badge": "xx", "rear_up": 1e9, "front_tilt": NAN, "junk": [1]})
	check(not c.is_empty() and c.look < PlateFace.LOOKS.size() and c.badge in PlateFace.BADGES and c.rear_up <= 60.0 and is_finite(c.front_tilt) and not c.has("junk"), "Values out of range are brought back")
	c = PlatesScript.clean({"style": "kz", "text": "777SKR", "region": "10", "look": 1, "rear_up": 3.5, "flag": false})
	check(PlatesScript.clean(JSON.parse_string(JSON.stringify(c))) == c, "Reaches other players as it is")
	check(not c.rear_square and PlatesScript.clean(c.merged({"rear_square": true}, true)).rear_square and not PlatesScript.clean(c.merged({"rear_square": 1}, true)).rear_square, "Long unless square was picked")
	check(Array(PlateFace._halves("SkrinVex")) == ["Skrin", "Vex"] and Array(PlateFace._halves("AB-123-CD")) == ["AB", "123-CD"] and PlateFace._halves("RIXOF").size() == 1, "Own text breaks into two rows where it reads well")
	var spots := PlatesScript.parse("nodes\n;rixof_plate rear 2.2 0.683 0.008\n;rixof_plate front none\n;rixof_plate top 1 2 3\n")
	check(spots == {"rear": Vector3(2.2, 0.683, 0.008), "front": null}, "The place given in a truck file")
	check(PlatesScript._is_old("myCar_license-plate") and not PlatesScript._is_old("skid_plate"), "Plates the author modelled are recognised")


func on_cars() -> void:
	for car: String in CARS:
		if not load_car(car):
			continue        # the meshes of one car are not in the public repository
		game.apply_vehicle_custom_for(0, {"plates": {"style": "kz", "text": "777SKR", "region": "10"}})
		settle()
		var nodes: Dictionary = game.vehicle_slots[0].plate_nodes
		var d := sim.get_vehicle_direction()
		d.y = 0
		d = d.normalized()
		for end: String in ["front", "rear"]:
			var node: MeshInstance3D = nodes.get(end)
			check(node != null and node.mesh != null, "%s: %s plate stands" % [car, end])
			if node == null or node.mesh == null:
				continue
			var way := d if end == "front" else -d
			var a := node.mesh.surface_get_arrays(0)
			var n: Vector3 = node.global_basis * a[Mesh.ARRAY_NORMAL][13]
			var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
			var bow := v[13].distance_to((v[9] + v[17]) * 0.5)
			check(n.dot(way) > 0.8 and bow < 0.004 and absf(v[9].distance_to(v[17]) - 0.52) < 0.004, "%s: %s plate is flat and faces out (%.2f, bow %.1f mm)" % [car, end, n.dot(way), bow * 1000.0])
			# Nothing of the car may be in front of its middle or its ends.
			var skip := PackedInt32Array()
			for i in game.vehicle_slots[0].flex_instances.size():
				if game.vehicle_slots[0].flex_instances[i].get_meta("configurator_hidden", false):
					skip.append(i)
			var open := true
			for i: int in [9, 13, 17]:
				var p := node.global_transform * v[i]
				var hit := sim.raycast_flexbodies_for(0, p + way * 0.6, -way, 0.6, skip)
				open = open and float(hit.get("dist", 1.0)) > 0.6 - 0.004
			check(open, "%s: %s plate is not sunk into the body" % [car, end])


## The square ones on the same cars: their own size, flat, not sunk in.
func square() -> void:
	for car: String in CARS:
		if not load_car(car):
			continue
		game.apply_vehicle_custom_for(0, {"plates": {"style": "ru", "text": "A123BC", "region": "77", "rear_square": true, "front_square": true}})
		settle()
		for end: String in ["front", "rear"]:
			var node: MeshInstance3D = game.vehicle_slots[0].plate_nodes.get(end)
			if node == null or node.mesh == null:
				check(false, "%s: square %s plate stands" % [car, end])
				continue
			var v: PackedVector3Array = node.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
			var wide := v[9].distance_to(v[17])
			var high := v[4].distance_to(v[22])
			var bow := v[13].distance_to((v[9] + v[17]) * 0.5)
			var way: Vector3 = sim.get_vehicle_direction() * (1.0 if end == "front" else -1.0)
			var skip := PackedInt32Array()
			for i in game.vehicle_slots[0].flex_instances.size():
				if game.vehicle_slots[0].flex_instances[i].get_meta("configurator_hidden", false):
					skip.append(i)
			var clear := true
			for i: int in [0, 4, 8, 9, 13, 17, 18, 22, 26]:
				var p := node.global_transform * v[i]
				clear = clear and float(sim.raycast_flexbodies_for(0, p + way * 0.6, -way, 0.6, skip).get("dist", 1.0)) > 0.6 - 0.006
			check(absf(wide - 0.29) < 0.004 and absf(high - 0.17) < 0.004 and bow < 0.004 and clear, "%s: square %s plate, %.0f x %.0f mm, bow %.1f mm, clear %s" % [car, end, wide * 1000.0, high * 1000.0, bow * 1000.0, clear])


func tab() -> void:
	load_car("kurogane_f82_street")
	game.apply_vehicle_custom_for(0, {"plates": {}})
	game.cam_orbit_dist = 6.0
	game.open_configurator()
	var ui = game.configurator_ui
	ui.select_tab(7)
	var page: PlatesPage = ui.plates
	page.nickname = "SkrinVex"
	page.choose("kz")
	check(game.plates.config().get("style") == "kz" and game.cam_orbit_dist < 6.0, "A country puts plates on, the view comes closer")
	page._text.grab_focus()
	for c: String in "777SKR10":
		page.press_key(c)
	check(game.plates.config().text == "777SKR" and game.plates.config().region == "10", "Own keys: the number, then the region by itself")
	page._text.grab_focus()
	page.press_key("1")
	check(page._text.text == "1" and game.plates.config().text == "777SKR" and page._keys.visible, "A new number starts anew, the car keeps the old one until it is full")
	var keys := page._keys.get_children().filter(func(b): return b.visible).map(func(b): return b.text)
	check("2" in keys and not "A" in keys and "⌫" in keys, "Only what may come next is offered")
	page._text.release_focus()
	page._show()
	check(page._text.text == "777SKR" and not page._keys.visible, "Left unfinished: back to the number on the car")
	page.choose("own")
	check(game.plates.config().text == "SkrinVex", "Own text begins with the nickname")
	page.choose("kz")
	check(game.plates.config().text == "777SKR", "The number typed for a country is still there")
	page._change({"rear_up": 5.0, "front": false})
	settle()
	check(not game.vehicle_slots[0].plate_nodes.has("front") and game.vehicle_slots[0].plate_nodes.has("rear"), "One plate can be left off")
	page._change({"front": true})
	page.find_child("BtnPlateShape_rear", true, false).pressed.emit()
	settle()
	check(game.plates.config().rear_square and not game.plates.config().front_square and page._face.square, "The rear plate is square, the front one stays long, the preview follows")
	page.find_child("BtnPlateShape_rear", true, false).pressed.emit()
	check(not game.plates.config().rear_square, "And back to the long one")
	game.close_configurator()
	check(is_equal_approx(game.cam_orbit_dist, 6.0), "Closing the menu gives the view back")
	load_car("kurogane_e36_street")
	check(game.plates.config().get("text") == "777SKR" and game.plates.config().rear_up == 0.0, "Another car of ours gets the same number in its own place")
	load_car("kurogane_f82_street")
	check(game.plates.config().rear_up == 5.0, "And this car the place chosen for it")


func crash(kmh: float) -> void:
	load_car("kurogane_e36_street")
	lane += 1
	sim.teleport_active_vehicle(home + Vector3(0, 0.1, (lane - 3) * 14.0), 0.0, true)
	settle(1000)
	var d := sim.get_vehicle_direction()
	d.y = 0
	d = d.normalized()
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	sim.set_gearbox_mode(0)
	var t := 0
	while sim.get_speed_kmh() < kmh and t < 1400:
		sim.set_throttle(1.0)
		frame()
		t += 1
	var at := sim.get_vehicle_position() + d * 5.0
	at.y = sim.get_terrain_height_at(at.x, at.z)
	sim.add_terrain_collision_box(at, Vector3(0, rad_to_deg(atan2(d.x, d.z)), 0), Vector3(-3, -1, -0.5), Vector3(3, 2, 0.5), Vector3.ZERO, false, false, Vector3.ONE, "concrete")
	print("  reached %.0f km/h" % sim.get_speed_kmh())
	sim.set_throttle(0.0)
	for i in 480:
		frame()


func knocked_off() -> void:
	crash(20.0)
	check(not state().loose and not state(true).loose, "20 km/h: the plates hold")
	game.replay.enabled = true
	sim.set_replay_length(12.0)
	sim.set_replay_recording(true)
	crash(90.0)
	var st := state()
	check(st.loose and not state(true).loose, "90 km/h into a wall: the front plate is off, the rear one is not")
	if not st.loose:
		return
	var c: PackedVector3Array = st.corners
	var middle := (c[0] + c[2]) * 0.5
	check(st.resting and absf(middle.y - sim.get_surface_height_at(middle.x, middle.z)) < 0.1, "It lies on the ground (%.0f mm)" % ((middle.y - sim.get_surface_height_at(middle.x, middle.z)) * 1000.0))
	check(absf(c[0].distance_to(c[1]) - 0.52) < 0.005 and absf(c[1].distance_to(c[2]) - 0.112) < 0.005, "It is not stretched")
	var node: MeshInstance3D = game.vehicle_slots[0].plate_nodes.front
	check(node.global_position.distance_to(middle) < 0.01, "And is drawn there")
	replay(node)
	var from := c[1] + Vector3(0.8, 2.0, 0.5)
	var hit := sim.pick_nearest_node(from, (c[1] - from).normalized(), 45.0)
	var goal := c[1] + Vector3(0.3, 1.2, 0.0)
	check(hit.found and (hit.pos as Vector3).distance_to(c[1]) < 0.06 and sim.set_node_grab(hit.actor_idx, hit.node_idx, goal, 1.0), "The node grabber finds it")
	for i in 90:
		settle()
	check((sim.get_node_grab_info().node_pos as Vector3).distance_to(goal) < 0.2 and state().corners[1].y > c[1].y + 0.9, "It is lifted by a corner")
	sim.clear_node_grab()
	for i in 200:
		settle()
	check(state().resting and state().corners[1].y < c[1].y + 0.2, "Let go, it falls again")
	sim.teleport_active_vehicle(home, 0.0, true)
	settle()
	settle()
	check(not state().loose and node.global_position.distance_to(sim.get_vehicle_position()) < 3.5, "A repaired car has its plate back")


func replay(node: MeshInstance3D) -> void:
	var lies := node.global_position
	game._set_app_state(Main.AppState.PAUSED)
	var viewer = game.replay
	viewer.open()
	check(viewer.active and viewer.duration > 4.0, "A replay of the crash (%.1f s)" % viewer.duration)
	if not viewer.active:
		return
	viewer.seek(0.0)
	var on_car := node.global_position.distance_to(viewer._center)
	viewer.seek(viewer.duration)
	check(on_car < 3.5 and on_car > 1.0, "Replay: at first the plate is on the car (%.2f m)" % on_car)
	check(node.global_position.distance_to(lies) < 0.05, "Replay: at the end it lies where it lies")
	viewer.close()
	game._set_app_state(Main.AppState.PLAYING)
	sim.set_paused(false)
	settle()
	check(state().loose and node.global_position.distance_to(lies) < 0.05, "The replay changes nothing")


func world() -> void:
	load_car("kurogane_f82_street")
	var before: Dictionary = game.plates.config()
	var id: String = game.world_saves.save_world("Plates")
	game.apply_vehicle_custom_for(0, {"plates": {"style": "own", "text": "OTHER", "region": ""}})
	check(before.text == "777SKR" and game.plates.config().text == "OTHER" and await game.world_saves.load_world(id), "World with plates loads")
	settle()
	check(game.plates.config() == before and game.vehicle_slots[0].plate_nodes.rear.mesh != null, "With the plates it was saved with")


func motorcycle() -> void:
	if not load_car("vega350"):
		return
	var slot: Dictionary = game.vehicle_slots[0]
	check(not game.plates.has_front(slot) and game.plates.is_moto(slot), "vega350: rear-only motorcycle plate spot")
	game.apply_vehicle_custom_for(0, {"plates": {"style": "ru", "text": "A123BC", "region": "77", "front": false, "rear": true, "rear_square": true}})
	settle()
	var nodes: Dictionary = slot.plate_nodes
	check(not nodes.has("front") and nodes.has("rear") and nodes.rear.mesh != null, "vega350: rear moto plate stands, no front plate")
	if nodes.has("rear") and nodes.rear.mesh != null:
		var rnode: MeshInstance3D = nodes.rear
		var a: Array = rnode.mesh.surface_get_arrays(0)
		var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		var wide := v[9].distance_to(v[17])
		var high := v[4].distance_to(v[22])
		var bow := v[13].distance_to((v[9] + v[17]) * 0.5)
		var d := -sim.get_vehicle_direction()
		d.y = 0.0
		d = d.normalized()
		var n: Vector3 = rnode.global_basis * a[Mesh.ARRAY_NORMAL][13]
		check(n.dot(d) > 0.65 and bow < 0.005 and wide > 0.18 and wide < 0.23 and high > 0.10 and high < 0.16, "vega350: compact moto plate %.0f x %.0f mm faces rear (dot=%.2f)" % [wide * 1000.0, high * 1000.0, n.dot(d)])


func _run() -> void:
	game = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	while not game._startup_ready:
		await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	game._set_app_state(Main.AppState.PLAYING)
	game.set_process(false)
	game.set_physics_process(false)
	sim = game.sim_node
	writing()
	load_car(CARS[0])
	home = sim.get_vehicle_position()
	on_cars()
	square()
	motorcycle()
	tab()
	knocked_off()
	await world()
	print("ALL PASSED" if failures == 0 else "%d FAILED" % failures)
	quit(1 if failures else 0)
