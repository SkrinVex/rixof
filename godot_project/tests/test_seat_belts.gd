extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1 and --fixed-fps 30. Seat belts on and off (round menu DRIVE, people
## panel): with the belt the driver stays in the seat; without it hard braking leaves him sitting, a wall at town speed
## throws him into the wheel and he stays there senseless, a fast one throws him out of the car. Every person has a switch
## of the own in the panel, kept with the crew and in saved worlds.
const CAR := "kurogane_s86_gt"
var failures := 0
var game: Main
var sim: RoRSimulationNode


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func driver(slot := 0) -> Dictionary:
	for st: Dictionary in sim.get_dummy_states():
		if st.seat_slot == slot and st.actor_idx == 0:
			return st
	return {}


func button(path: String) -> Button:
	return game._dummy_seat_box.get_node_or_null(path) as Button


## Driver, passenger: 1 has the belt on, 0 has not.
func worn() -> Array:
	return [int(driver().get("belted", false)), int(driver(1).get("belted", false))]


func frames(n: int) -> void:
	for i in n:
		await process_frame


## A switch for each person: panel, round menu, the next car of the kind, saved worlds, a crash.
func each_his_own() -> void:
	var occ: RefCounted = game.occupants
	await start(5.0, true)
	game._ensure_dummies_panel()
	game.dummies_panel.show()
	game._refresh_dummies_panel()
	check(button("Seat_0/BtnBelt") != null and button("Seat_1/BtnBelt") == null, "A belt button for who is inside, none on an empty seat")
	button("Seat_1/BtnSeat").pressed.emit()
	await frames(5)
	check(worn() == [1, 1] and occ.belt_state(0) == 1, "The passenger gets in and buckles up")
	button("Seat_1/BtnBelt").pressed.emit()
	await frames(5)
	check(worn() == [1, 0] and occ.belt_state(0) == 2, "Only the passenger takes the belt off")
	check(game._dummy_mode_btn.text == Loc.t("SEAT BELTS: NOT EVERYBODY", "РЕМНИ: НЕ У ВСЕХ"), "The switch for everybody says so")
	game.radial_menu.set_belt_state(occ.belt_state(0))
	check(game.radial_menu.drive_items.any(func(it: Dictionary) -> bool: return it.label == "BELTS: SOME"), "And the round menu")

	var saved: Variant = JSON.parse_string(JSON.stringify(occ.crew_to_save(0)))
	var kept := ConfigFile.new()
	occ.save_cfg(kept)
	occ.remembered = {}
	occ.load_cfg(kept)
	game._load_initial_vehicle()
	await frames(10)
	check(worn() == [1, 0], "The next car of the kind: the same again")
	game._dummy_mode_btn.pressed.emit()
	await frames(5)
	check(worn() == [1, 1] and occ.belt_state(0) == 1, "The switch for everybody buckles up the rest")
	game._dummy_mode_btn.pressed.emit()
	await frames(5)
	check(worn() == [0, 0] and occ.belt_state(0) == 0, "And takes the belts off everybody")
	button("Seat_0/BtnBelt").pressed.emit()
	await frames(5)
	check(worn() == [1, 0], "Then only the driver buckles up")
	button("Seat_0/BtnBelt").pressed.emit()
	occ.crew_from_save(0, saved)
	check(occ.belt_on(0, 0) and not occ.belt_on(0, 1), "A saved world keeps who wears the belt")
	occ.crew_from_save(0, {"skins": {}, "stay": false})
	check(not occ.belt_on(0, 0) and not occ.belt_on(0, 1), "A world saved before: one switch for all")

	for who in 2:      # one with the belt, the other without
		occ.toggle_belts(0)
		if occ.belt_state(0) != 1:
			occ.toggle_belts(0)
		game._update_all_dummy_visuals()
		occ.toggle_belt_of(0, 1 - who)
		await crash(90.0, true, false)
		check(not driver(who).ejected and driver(1 - who).ejected, "A wall at 90 km/h: %s in the belt stays, the other one flies out" % ["the driver", "the passenger"][who])

		if who == 0:
			await check_resting_arms()


## Check the displayed skeleton, since a flipped elbow can leave the wrist target unchanged.
func arm_pose() -> Array[Transform3D]:
	var st := driver()
	var rig: OccupantRig = game._dummy_rigs[st.id]
	var local := (st.frame as Transform3D).affine_inverse() * rig._skel.global_transform
	var poses: Array[Transform3D] = []
	for bone: String in ["forearm.L", "hand.L", "forearm.R", "hand.R"]:
		poses.append((local * rig._skel.get_bone_global_pose(rig._bone[bone])).orthonormalized())
	return poses


func check_resting_arms() -> void:
	sim.set_parking_brake(true)
	await frames(120)
	check(driver().ragdoll_in_cabin and driver().belted, "driver slumped in the belt")
	var rest := arm_pose()
	var drift := 0.0
	var twist := 0.0
	for i in 180:
		await process_frame
		var now := arm_pose()
		for j in rest.size():
			drift = maxf(drift, rest[j].origin.distance_to(now[j].origin))
			twist = maxf(twist, rest[j].basis.get_rotation_quaternion().angle_to(now[j].basis.get_rotation_quaternion()))
	check(drift < 0.01 and twist < 0.08, "six seconds at rest, arm drift %.1f mm, rotation %.1f deg" % [drift * 1000, rad_to_deg(twist)])
	sim.bounce_vehicle(3.0)
	var moved := 0.0
	for i in 24:
		await process_frame
		var now := arm_pose()
		for j in rest.size():
			moved = maxf(moved, rest[j].origin.distance_to(now[j].origin))
	check(moved > 0.025, "new motion wakes the resting arms")


func key(code: Key, down: bool) -> void:
	var e := InputEventKey.new()
	e.keycode = code
	e.physical_keycode = code
	e.pressed = down
	Input.parse_input_event(e)


func start(kmh: float, belts: bool, everybody := true) -> Vector3:
	sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	game._load_initial_vehicle()
	sim.teleport_active_vehicle(Vector3(2048, 0.3, 2048), 0.0, true)
	if everybody and game.occupants.belt_on(0, 0) != belts:
		game._toggle_seat_belts(0)
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	for i in 40:
		await process_frame
	var dir := sim.get_vehicle_direction()
	dir = (dir - Vector3.UP * dir.y).normalized()
	key(KEY_W, true)
	for i in 1200:
		await process_frame
		if sim.get_speed_kmh() > kmh:
			break
	key(KEY_W, false)
	return dir


## Into a concrete wall at that speed; what became of the driver two seconds later.
func crash(kmh: float, belts: bool, everybody := true) -> Dictionary:
	var dir: Vector3 = await start(kmh, belts, everybody)
	var wall := sim.get_vehicle_position() + dir * 7.0
	wall.y = 0.0
	sim.add_terrain_collision_box(wall, Vector3(0, rad_to_deg(atan2(dir.x, dir.z)), 0), Vector3(-6, -1, -0.5), Vector3(6, 2, 0.5), Vector3.ZERO, false, false, Vector3.ONE, "concrete")
	for i in 60:
		await process_frame
	var st := driver()
	print("  %d km/h belts %s: hit %.1f, limp %s, out %s" % [kmh, belts, st.get("hardest_hit", 0.0), st.get("ragdoll_in_cabin"), st.get("ejected")])
	return st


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
	for i in game.VEHICLE_CATALOG.size():
		for j in game.VEHICLE_CATALOG[i].configs.size():
			if str(game.VEHICLE_CATALOG[i].configs[j].path).ends_with("/%s.truck" % CAR):
				game.selected_vehicle_idx = i
				game.selected_config_idx = j

	await start(5.0, true)
	check(game.occupants.belt_state(0) == 1 and driver().get("belted", false), "Buckled up by default, the round menu shows it")
	game._toggle_seat_belts(0)
	for i in 3:
		await process_frame
	check(game.occupants.belt_state(0) == 0 and not driver().get("belted", true), "One press takes the belt off")
	game._toggle_seat_belts(0)

	await start(60.0, false)
	key(KEY_S, true)
	for i in 55:
		await process_frame
	key(KEY_S, false)
	var st := driver()
	check(not st.ragdoll_in_cabin and not st.ejected, "No belt, hard braking from 60: still sits")

	st = await crash(15.0, false)
	check(not st.ragdoll_in_cabin and not st.ejected, "No belt, a wall at 15 km/h: a jolt, he sits")
	st = await crash(45.0, false)
	check(st.ragdoll_in_cabin and not st.ejected, "No belt, a wall at 45 km/h: thrown into the wheel, stays inside")
	st = await crash(45.0, true)
	check(not st.ragdoll_in_cabin and not st.ejected, "Belt, a wall at 45 km/h: held in the seat")
	st = await crash(90.0, false)
	check(st.ejected, "No belt, a wall at 90 km/h: out through the windscreen")
	await each_his_own()
	game._reset_active_vehicle() if game.has_method("_reset_active_vehicle") else null
	print("test_seat_belts: ", "FAILED %d" % failures if failures else "all passed")
	quit(1 if failures else 0)
