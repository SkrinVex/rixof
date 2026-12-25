extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. Views from the cabin (list, long press, eyes, passengers, dashcam,
## replay), the hand on the gear lever, tailpipes of exchangeable exhausts, open doors, parts in the zip of a mod.
const CarPartsScript := preload("res://scripts/main/CarParts.gd")
var failures := 0
var game: Main
var sim: RoRSimulationNode


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func load_car(file: String) -> void:
	var found := false
	for i in game.VEHICLE_CATALOG.size():
		for j in game.VEHICLE_CATALOG[i].configs.size():
			if str(game.VEHICLE_CATALOG[i].configs[j].path).ends_with("/" + file):
				game.selected_vehicle_idx = i
				game.selected_config_idx = j
				found = true
	check(found, "In the catalogue: " + file)
	game._load_initial_vehicle()
	settle(1000)


func settle(substeps := 200) -> void:
	sim.step_exact_substeps(substeps)
	game.camera.global_position = sim.get_vehicle_position() + Vector3(2, 1, 0)
	game._update_all_vehicle_visuals()


func person(slot := 0) -> Dictionary:
	for st: Dictionary in sim.get_dummy_states():
		if st.actor_idx == sim.get_active_vehicle_index() and st.seat_slot == slot:
			return st
	return {}


func hands() -> OccupantHands:
	return game.occupants._hands.get(int(person().get("id", -1)))


## Lets the driver work for n frames; true if the hand has been on the lever and is back on the wheel.
func shifted(n := 110) -> bool:
	var h := hands()
	var side: String = h._gl.get("side", "R")
	var on := false
	for i in n:
		settle(33)
		on = on or h.source[side] == "gear" and h._take[side] >= 1.0
	return on and h.source[side] == "wheel"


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
	game.occupants.fixed_dt = 1.0 / 60.0
	check(sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0])), "Load flat test pad")
	game._set_app_state(Main.AppState.PLAYING)
	sim.set_paused(false)
	gears()
	exhausts()
	await cameras()
	doors()
	hits()
	fallen()
	mod_archive()
	print("FAILED %d" % failures if failures else "ALL PASSED")
	quit(1 if failures else 0)


func gears() -> void:
	for file: String in ["kurogane_s86_gt.truck", "kurogane_s13_drift.truck", "kurogane_e36_street.truck", "kurogane_f82_street.truck", "kurogane_k250_stock.truck", "field_1.truck", "sever107.truck"]:
		load_car(file)
		for i in 60:
			settle(33)
		var h := hands()
		check(h != null and h.has_gear_lever(), file + ": has a gear lever")
		if h == null or not h.has_gear_lever():
			continue
		sim.set_gearbox_mode(0)
		sim.set_reverse(true)
		check(shifted(), file + ": reverse is engaged by hand")
		sim.set_reverse(false)
		check(shifted(), file + ": and drive")
		sim.set_gearbox_mode(1)
		sim.shift_up()
		check(shifted(), file + ": the hand shifts up, gear %d" % sim.get_current_gear())
		sim.set_gearbox_mode(0)
	load_car("vega350.truck")
	check(hands() == null or not hands().has_gear_lever(), "A motorcycle has none")


func exhausts() -> void:
	load_car("kurogane_s13_drift.truck")
	var slot: Dictionary = game.vehicle_slots[0]
	for case: Array in [["stock", 2], ["cannon", 1], ["twin", 2], ["center", 1]]:
		game._vehicle_visuals.apply_vehicle_custom_for(0, {"parts": {"exhaust": case[0]}})
		check(game.car_parts.exhausts(slot).size() == case[1], "Exhaust %s: %d places of smoke" % case)
	for car: Array in [["field_1.truck", Vector3(2.335, 0.413, -0.615)], ["kurogane_k250_stock.truck", Vector3(2.165, 0.415, -0.755)], ["kurogane_s86_gt.truck", Vector3(2.045, 0.246, 0.468)]]:
		load_car(car[0])
		check(game.car_parts.exhausts(game.vehicle_slots[0]) == PackedVector3Array([car[1]]), "%s: smoke at the end of the pipe" % car[0])
	check(CarPartsScript.points(["1 2 3", " 4 5 6"]) == PackedVector3Array([Vector3(1, 2, 3), Vector3(4, 5, 6)]), "Points are read")





func cameras() -> void:
	load_car("kurogane_e36_street.truck")
	for z: Dictionary in sim.get_vehicle_seats_for(0):
		if int(z.slot) > 0:
			sim.spawn_dummy(0, int(z.slot), true)
	settle()
	game._update_all_dummy_visuals()
	var cams = game.cameras
	var eyes := func(v: Dictionary) -> bool: return v.get("eyes", false)
	check(cams.live_views().filter(func(v: Dictionary) -> bool: return v.mode == Main.View.DUMMY).size() == sim.get_dummy_states().size() - 1 and cams.live_views().filter(eyes).size() == 1, "Everybody on board is in the list once")
	check(not cams.live_views().any(func(v: Dictionary) -> bool: return v.mode == Main.View.ITEM), "No dashcam until it is installed")
	check(cams.eyes_of(int(person().id)).mode == Main.View.COCKPIT, "The driver's button in the list of people gives the same view")
	var start: int = game.camera_mode
	var seen := {}
	for i in 12:
		game._cycle_camera()
		seen[[game.camera_mode, game.cockpit_index, game._dummy_cam_id if game.camera_mode == Main.View.DUMMY else 0]] = true
	check(seen.size() == cams.live_views().size() - 1, "Taps go round %d views" % seen.size())

	# Eyes of the driver: in the list and saved
	cams.select(cams.live_views().filter(eyes)[0])
	game._update_camera(0.0)
	var head: Vector3 = game._dummy_rigs[int(person().id)].eye_position()
	check(game.occupants.driver_eyes and game.camera.global_position.distance_to(head) < 0.2, "The driver's eyes, off by %.2f m" % game.camera.global_position.distance_to(head))
	var cfg := ConfigFile.new()
	cfg.load(Main.SETTINGS_CFG_PATH)
	check(cfg.get_value("gameplay", "driver_eyes", false), "The choice is saved")

	# Braking must not throw the camera about
	var local := func() -> Vector3:
		settle(33)
		game._update_camera(1.0 / 60.0)
		return (person().frame as Transform3D).affine_inverse() * game.camera.global_position
	for i in 150:
		sim.set_throttle(1.0)
		settle(33)
	sim.set_throttle(0.0)
	var at: Vector3 = local.call()
	var far := 0.0
	var jump := 0.0
	for i in 90:
		sim.set_brake(1.0)
		var now: Vector3 = local.call()
		jump = maxf(jump, now.distance_to(at))
		far = maxf(far, absf(now.x - at.x) + absf(now.y - at.y))
		at = now
	sim.set_brake(0.0)
	check(jump < 0.015, "Braking: the view moves %.1f mm in a frame at most" % (jump * 1000))

	# The list and the long press
	cams.open_list()
	await process_frame
	check(cams.is_open(), "The list opens")
	cams.close()
	root.disable_3d = true # a slow frame would count as holding
	var taps := [0, 0]
	var btn := Button.new()
	game.hud_root.add_child(btn)
	game.hud_root.visible = true
	cams.tap_or_hold(btn, func() -> void: taps[0] += 1, func() -> void: taps[1] += 1)
	for wait: float in [0.05, 0.7]:
		var was: Array = taps.duplicate()
		for i in 3:
			await process_frame
		btn.toggle_mode = true # is_pressed() without a mouse
		btn.set_pressed_no_signal(true)
		btn.button_down.emit()
		await create_timer(wait).timeout
		btn.set_pressed_no_signal(false)
		btn.pressed.emit()
		check(taps[0] - was[0] == int(wait < 0.4) and taps[1] - was[1] == int(wait > 0.4), "Held %.2f s: %s %s" % [wait, "tap" if wait < 0.4 else "list", taps])
	btn.queue_free()
	root.disable_3d = false

	# Dashcam
	var items = game.cabin_items
	for place: String in ["road", "driver", "behind"]:
		var c: Dictionary = items.camera_preset(place)
		items.set_camera(c, false)
		cams.select({"mode": Main.View.ITEM})
		game._update_all_vehicle_visuals()
		game._update_camera(0.0)
		var ahead := -game.camera.global_basis.z.dot(sim.get_vehicle_direction().normalized())
		var inside: Vector3 = (person().frame as Transform3D).affine_inverse() * game.camera.global_position
		check(inside.length() < 2.5 and (ahead < 0.0 if place == "driver" else ahead > 0.9), "Dashcam '%s' looks the right way (%.2f)" % [place, ahead])
	check(cams.live_views().any(func(v: Dictionary) -> bool: return v.mode == Main.View.ITEM), "The dashcam is in the list")
	items.set_display(items.default_config(), false)
	check(absf(items.camera_preset("road").x - items.display_config().x) > 0.15, "The dashcam does not look into the display")
	items.set_display({}, false)

	# Replay: the same views
	for i in 60:
		sim.step_simulation(0.033)
	game._set_app_state(Main.AppState.PAUSED)
	await process_frame
	game.replay.open()
	game.replay.seek(game.replay.duration * 0.5)
	var list: Array = cams.views(game.replay._focus, game.replay._people)
	check(list.filter(func(v: Dictionary) -> bool: return v.mode == Main.View.DUMMY).size() == sim.get_dummy_states().size() - 1 and list.any(eyes), "Replay offers the same people")
	var middle: Vector3 = game.replay._center
	for v: Dictionary in list:
		if v.mode != Main.View.ORBIT:
			game.replay._select_view(v)
			game.replay.seek(game.replay.duration * 0.5)
			check(game.camera.global_position.distance_to(middle) < 3.0, "Replay, %s: inside the car (%.1f m)" % [v.title, game.camera.global_position.distance_to(middle)])
	game.replay.close()
	items.set_camera({}, false)
	check(not cams.live_views().any(func(v: Dictionary) -> bool: return v.mode == Main.View.ITEM), "Removed from the list with the dashcam")
	game._set_app_state(Main.AppState.PLAYING)
	cams.select({"mode": start} if start == Main.View.ORBIT else cams.live_views()[0])


## Turned over onto the open side: the driver stays in with the doors shut and falls out with them open.
## How the car lands is chance, so it is thrown three ways: shut has to hold every time, open has to let go at least once.
func doors() -> void:
	for open: bool in [false, true]:
		var out := false
		var awake := true
		for lift: float in [2.0, 2.4, 2.6]:
			load_car("kurogane_e36_street.truck")
			if open:
				for p: Dictionary in sim.get_interactive_parts_for(0):
					if "door" in (str(p.id) + str(p.label)).to_lower():
						sim.toggle_interactive_part(0, p.id)
				settle(1500)
			var pos: Vector3 = sim.get_vehicle_position()
			var right := sim.get_vehicle_direction().normalized().cross(Vector3.UP)
			var nodes: Array = sim.get_grabbable_nodes_for(0)
			var best := 0
			var reach := -INF
			for k in nodes.size():
				var p: Vector3 = nodes[k].pos if nodes[k] is Dictionary else nodes[k]
				var side := -(p - pos).dot(right) - absf((p - pos).dot(sim.get_vehicle_direction())) * 0.3
				if side > reach:
					reach = side
					best = int(nodes[k].index) if nodes[k] is Dictionary else k
			for i in 400:
				var t := i / 60.0 * 2.4
				if i < 70:
					sim.set_node_grab(0, best, pos - right * reach * cos(t) + Vector3(0, lift * sin(minf(t, PI / 2)) + 0.5, 0), 7.0)
				elif i == 70:
					sim.clear_node_grab()
				settle(33)
				out = out or person().get("ejected", false)
				awake = awake and not person().ragdoll_in_cabin
		check(out == open, "Rolled over with the doors %s: the driver is %s" % ["open" if open else "shut", "out" if out else "in"])
		if not open:
			check(awake and hands().source.L == "wheel", "Rolled over with the doors shut: he hangs in the belt and holds on")


## Takes the car to this speed and puts a wall in its way.
func into_wall(kmh: float) -> void:
	var dir := sim.get_vehicle_direction().normalized()
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	sim.set_gearbox_mode(0)
	var was := sim.get_vehicle_position()
	var v := 0.0
	for i in 1500:
		sim.set_throttle(clampf((kmh / 3.6 - v) * 0.8 + 0.12, 0.0, 1.0))
		settle(33)
		var at := sim.get_vehicle_position()
		v = (at - was).dot(dir) / 0.0165
		was = at
		if v > kmh / 3.6 * 0.98:
			break
	sim.set_throttle(0.0)
	sim.add_terrain_collision_box(was + dir * (4.0 + v * 0.3), Vector3(0, rad_to_deg(atan2(dir.x, dir.z)), 0), Vector3(-6, -1, -0.5), Vector3(6, 2, 0.5), Vector3.ZERO, false, false, Vector3.ONE, "concrete")


## A knock throws the driver into the belt and he sits up again; he is senseless only after a crash nobody walks away from,
## and stays in his seat even then.
func hits() -> void:
	for kmh: float in [15.0, 45.0, 95.0]:
		load_car("kurogane_f82_street.truck")
		sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
		settle(300)
		var seen := func(node: int) -> Vector3: return (person().frame as Transform3D).affine_inverse() * (person().nodes[node] as Vector3)
		var hips: Vector3 = seen.call(0)
		var head: Vector3 = seen.call(3)
		into_wall(kmh)
		var far := 0.0
		var hips_far := 0.0
		for i in 420:
			settle(33)
			far = maxf(far, head.distance_to(seen.call(3)))
			hips_far = maxf(hips_far, hips.distance_to(seen.call(0)))
		var st := person()
		var out := kmh > 90.0
		check(st.hardest_hit > kmh / 3.6 * 0.6 and st.ragdoll_in_cabin == out and not st.ejected, "A wall at %.0f km/h: the driver is %s (hit %.1f)" % [kmh, "senseless" if st.ragdoll_in_cabin else "awake", st.hardest_hit])
		check(far > (0.05 if kmh < 20.0 else 0.2) and far < 0.55, "The hit throws his head forward, %.2f m" % far)
		check(hips_far < 0.1, "The belt holds him in the seat: %.2f m" % hips_far)
		if not out:
			check(head.distance_to(seen.call(3)) < 0.03 and st.daze < 0.05 and hands().source.L == "wheel", "Then he sits up straight again, hands on the wheel (%.3f m)" % head.distance_to(seen.call(3)))


## The eyes of the driver go with him when he hangs limp or flies out; the cabin camera stays, and so does the seat after a reset.
func fallen() -> void:
	for thrown: bool in [false, true]:
		load_car("kurogane_s86_gt.truck")
		var id := int(person().id)
		var cams = game.cameras
		cams.select({"mode": Main.View.COCKPIT, "index": 0, "eyes": true})
		sim.set_dummy_stay_in_cabin(id, not thrown)
		var dir := sim.get_vehicle_direction().normalized()
		var wall: Vector3 = sim.get_vehicle_position() + dir * 170.0      # a lighter hit leaves one without a belt in the car as well
		sim.add_terrain_collision_box(wall, Vector3(0, rad_to_deg(atan2(dir.x, dir.z)), 0), Vector3(-6, -1, -0.5), Vector3(6, 2, 0.5), Vector3.ZERO, false, false, Vector3.ONE, "concrete")
		sim.set_ignition_contact(true)
		sim.set_engine_running(true)
		sim.set_parking_brake(false)
		sim.set_gearbox_mode(0)
		for i in 1000:
			sim.set_throttle(1.0)
			settle(33)
			if person().ejected or person().ragdoll_in_cabin:
				break
		sim.set_throttle(0.0)
		for i in 90:
			settle(33)
			game._update_camera(1.0 / 60.0)
		for i in 60:       # the headless frames are too short for the way from the seat
			game.occupants._fall = 1.0
			game._update_camera(1.0 / 60.0)
		var st := person()
		var what := "thrown out" if thrown else "limp"
		var eye: Vector3 = game._dummy_rigs[id].eye_position()
		check(st.ejected == thrown and (thrown or st.ragdoll_in_cabin), "The driver is " + what)
		check(game.camera.global_position.distance_to(eye) < 0.15, "Driver %s: the view is at the eyes (%.2f m)" % [what, game.camera.global_position.distance_to(eye)])
		check((-game.camera.global_basis.z).dot((st.head_fwd as Vector3).normalized()) > 0.95, "Driver %s: and looks where the head does" % what)
		check(not game._dummy_rigs[id]._head_visible and game._in_cabin_view() == not thrown, "Driver %s: own head hidden, cabin %s" % [what, not thrown])
		cams.select({"mode": Main.View.COCKPIT, "index": 0, "eyes": false})
		game._update_camera(1.0 / 60.0)
		check(game.camera.global_position.distance_to(sim.get_first_person_camera(0).pos) < 0.1, "Driver %s: the cabin camera stays" % what)


## Rims and liveries are named only in the lines of the parts; the importer has to take them from the zip as well.
func mod_archive() -> void:
	var dir := "res://assets/vehicles/kurogane_s13/"
	var text := FileAccess.get_file_as_string(dir + "kurogane_s13_street.truck")
	var importer = load("res://scripts/ModImporter.gd").new()
	var meta: Dictionary = importer._parse_truck_meta(text, "kurogane_s13_street.truck")
	var flat := JSON.stringify(meta)
	for part: String in ["wheel:", "tex:"]:
		var missing := []
		for line: String in text.split("\n"):
			if not line.begins_with(";rixof_part"):
				continue
			for item: String in line.split(","):
				item = item.strip_edges()
				if item.begins_with(part):
					var file := item.get_slice("=", 1) if part == "tex:" else item.substr(6)
					if not flat.to_lower().contains(file.get_basename().to_lower()):
						missing.append(file)
		check(missing.is_empty(), "Import keeps every file of '%s' %s" % [part, missing])
