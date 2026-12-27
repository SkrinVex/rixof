extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. People in the game itself: the driver, his hands, the setting, skins,
## passengers, crashes, repair, teleport, replay and saves. The section parser is covered by test_occupants.gd.
const LEVER := "occupants\nseat driver driver 0.035, 0.405, -0.366, 19, 0, 0.92\n%s\nlever stick L 0.0, 0.6, -0.1, 0.0, 0.4, -0.1, 0,0,1, 20, 1, 2\nend\n"
var failures := 0
var game: Main
var sim: RoRSimulationNode
var occ


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func pick(file: String) -> void:
	for i in game.VEHICLE_CATALOG.size():
		for j in game.VEHICLE_CATALOG[i].configs.size():
			if str(game.VEHICLE_CATALOG[i].configs[j].path).ends_with("/" + file):
				game.selected_vehicle_idx = i
				game.selected_config_idx = j
				return
	check(false, "In the catalogue: " + file)


func load_car(file: String) -> void:
	pick(file)
	game._load_initial_vehicle()
	settle()


func settle(substeps := 200) -> void:
	sim.step_exact_substeps(substeps)
	game.camera.global_position = sim.get_vehicle_position() + Vector3(2, 1, 0)      # people far away are not drawn
	game._update_all_vehicle_visuals()


func person(slot: int) -> Dictionary:
	for st: Dictionary in sim.get_dummy_states():
		if st.actor_idx == sim.get_active_vehicle_index() and st.seat_slot == slot:
			return st
	return {}


func rig(slot: int) -> OccupantRig:
	return game._dummy_rigs.get(int(person(slot).get("id", -1)))


func hands() -> OccupantHands:
	return occ._hands.get(int(person(0).get("id", -1)))


## Distance from the hand bone to the place it was told to hold.
func off_grip(slot: int, side: String) -> float:
	var r := rig(slot)
	if not r.grips[side] is Transform3D:
		return INF
	return (r._skel.global_transform * r._skel.get_bone_global_pose(r._bone["hand." + side])).origin.distance_to(r.grips[side].origin)


## Turns the wheel for some frames; returns the worst things seen.
func steer(to: float, frames: int, out: Dictionary) -> void:
	for i in frames:
		sim.set_steering(to, 0)
		settle(33)
		var h := hands()
		out.angle = maxf(out.get("angle", 0.0), absf(h.angle))
		out.both = out.get("both", false) or (h.wheel.is_moving("L") and h.wheel.is_moving("R"))
		out.moves = out.get("moves", 0) + int(h.wheel.is_moving("L") or h.wheel.is_moving("R"))
		var driver := rig(0)
		for s: String in ["L", "R"]:
			if h.source[s] == "wheel":
				var arm := driver._skel.get_bone_global_pose(driver._bone["forearm." + s])
				var hand := driver._skel.get_bone_global_pose(driver._bone["hand." + s])
				out.bend = maxf(out.get("bend", 0.0), rad_to_deg(arm.basis.y.angle_to(hand.basis.y)))
				if h.wheel.is_moving(s) and h.wheel.curl(s) < 0.4:
					out[s] = true
			if off_grip(0, s) > out.get("off", 0.0):
				out.where = [s, sim.get_dummy_states()[0].steer, rig(0).twist]
			out.off = maxf(out.get("off", 0.0), off_grip(0, s))


func hold_lock(file: String, direction: float, seen: Dictionary) -> void:
	steer(direction, 65, seen)
	var w := hands().wheel
	var resting := {}
	steer(direction, 20, resting)
	check(absf(hands().angle) > 200.0 and resting.moves == 0 and absf(w.clock.L - w.home.L) < 0.4 and absf(w.clock.R - w.home.R) < 0.4,
			"%s: both hands settle during sustained lock at %.0f degrees, %s" % [file, hands().angle, w.clock])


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
	occ = game.occupants
	occ.fixed_dt = 1.0 / 60.0
	check(sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0])), "Load flat test pad")
	game._set_app_state(Main.AppState.PLAYING)
	sim.set_paused(false)

	# Every vehicle of ours: a driver who holds the wheel (or the handlebar) through the whole lock.
	for file: String in ["kurogane_s86_gt.truck", "kurogane_s86_drift.truck", "kurogane_s86_rally.truck", "kurogane_s13_street.truck", "kurogane_s13_drift.truck",
			"kurogane_e36_street.truck", "kurogane_e36_drift.truck", "kurogane_f82_street.truck", "kurogane_f82_drift.truck", "kurogane_k250_stock.truck", "kurogane_k250_drift.truck", "kurogane_k250_offroad.truck",
			"field_1.truck", "field_2.truck", "field_3.truck", "sever107.truck", "sever107police.truck", "sever107tow.truck", "vega350.truck"]:
		load_car(file)
		var info: Dictionary = occ.info(0)
		check(info.found and info.errors.is_empty() and info.wants_driver, file + ": the section is read without remarks")
		if person(0).is_empty():
			check(false, file + ": somebody drives")
			continue
		var seen := {}
		var sustained := file in ["kurogane_f82_street.truck", "kurogane_s86_gt.truck", "kurogane_k250_stock.truck", "kurogane_e36_street.truck"]
		steer(1.0, 40, seen)
		if sustained:
			hold_lock(file, 1.0, seen)
		steer(-1.0, 70, seen)
		if sustained:
			hold_lock(file, -1.0, seen)
		steer(0.0, 160, seen)
		if file == "vega350.truck":
			check(hands().source == {"L": "hold", "R": "hold"} and seen.off < 0.02, file + ": holds the handlebar, off by %.3f %s" % [seen.off, seen.get("where")])
		else:
			check(hands().source == {"L": "wheel", "R": "wheel"}, file + ": both hands on the wheel")
			if sustained:
				check(seen.get("L", false) and seen.get("R", false) and seen.bend < 40.0, "%s: both hands open to transfer, max wrist bend %.1f degrees" % [file, seen.bend])
			check(seen.angle > 200.0 and seen.moves > 0 and not seen.both and seen.off < 0.03, "%s: %d degrees, never lets go with both hands, off by %.3f %s" % [file, seen.angle, seen.off, seen.get("where")])
			check(absf(hands().angle) < 5.0 and absf(hands().wheel.clock.L - 9.25) < 0.1 and absf(hands().wheel.clock.R - 2.75) < 0.1, "%s: hands come home on a straight road, wheel %.1f, %s" % [file, hands().angle, hands().wheel.clock])
		var eye: Vector3 = occ.first_person_eye(sim.get_first_person_camera(0).pos, -game.sim_node.get_cabin_mount_for(0, Vector3.ZERO).transform.basis.z, Vector3.UP, game._dummy_rigs, 0)
		check(rig(0).eye_position().distance_to(eye) < 0.32, file + ": the driver camera is at the eyes, %.2f m" % rig(0).eye_position().distance_to(eye))

	load_car("kurogane_s86_gt.truck")
	var right_hand: Vector3 = (person(0).frame as Transform3D).affine_inverse() * (person(0).nodes[0] as Vector3)
	check(right_hand.z < -0.3, "Right-hand drive: the driver sits on the right")
	check(rig(0).skin_id == "voditel" and rig(0).is_human, "The driver is a person by default")

	# The setting
	occ.set_driver_enabled(false)
	check(person(0).is_empty() and game._dummy_rigs.is_empty(), "The setting removes the driver at once")
	game._save_persistent_settings()
	var cfg := ConfigFile.new()
	cfg.load(Main.SETTINGS_CFG_PATH)
	check(cfg.get_value("gameplay", "driver_in_cabin", true) == false, "The setting is saved")
	game._sandbox_panels._seat_person(0, 0)
	settle()
	check(not person(0).is_empty(), "A driver can still be seated by hand")
	occ.set_driver_enabled(true)
	settle(20)
	check(not person(0).is_empty(), "And back")

	# On foot
	game.enter_walk_mode()
	game._update_all_dummy_visuals()
	check(person(0).is_empty(), "Nobody at the wheel while the player walks")
	game.exit_walk_mode()
	game._update_all_dummy_visuals()
	check(not person(0).is_empty(), "The driver is back with the player")

	# First person
	game.camera_mode = Main.View.COCKPIT
	game._update_all_dummy_visuals()
	check(rig(0).head_mesh.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY or not rig(0).head_mesh.visible, "First person: no head, only its shadow")
	check(rig(0)._body_mesh.visible, "First person: the body is there")
	game.camera_mode = Main.View.ORBIT
	game._update_all_dummy_visuals()
	check(rig(0).head_mesh.visible and rig(0).head_mesh.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY, "Outside the head is back")

	# The panel
	game._ensure_dummies_panel()
	game.dummies_panel.visible = true
	game._refresh_dummies_panel()
	var rows: Array = game._dummy_seat_box.get_children()
	check(rows[0].name == "Seat_0" and rows.filter(func(r: Node) -> bool: return str(r.name).begins_with("Seat_")).size() == 4, "Driver first, then three passenger seats")
	for slot in [1, 2, 3]:
		(game._dummy_seat_box.get_node("Seat_%d/BtnSeat" % slot) as Button).pressed.emit()
	settle()
	check(sim.get_dummy_states().size() == 4, "Four people")
	check(rig(1).skin_id == "crash_dummy" and not rig(1).is_human, "Passengers are crash dummies by default")
	check(rig(1).grips.L is Transform3D or rig(1).grips.L == OccupantRig.KNEES, "Passengers keep hands on knees")
	(game._dummy_seat_box.get_node("Seat_1/BtnSkin") as Button).pressed.emit()
	check(game.skin_picker.visible and game.skin_picker.slot == 1, "The skin button opens the picker")
	var id_before: int = person(1).id
	(game.skin_picker._grid.get_node("Skin_usatiy") as Button).pressed.emit()
	await process_frame
	check(rig(1).skin_id == "usatiy" and person(1).id == id_before, "The skin changes without seating anew")
	game.skin_picker.chosen_for_all.emit("ment")
	await process_frame
	check([0, 1, 2, 3].all(func(s: int) -> bool: return rig(s).skin_id == "ment"), "Same for all")
	game.skin_picker.shuffled.emit()
	await process_frame
	var ids := {}
	for s in 4:
		ids[rig(s).skin_id] = true
	check(ids.size() == 4, "Random: everybody is different")
	occ.set_skin(0, 1, "deleted_skin")
	game._update_all_dummy_visuals()
	check(rig(1) != null and rig(1).skin_id == "crash_dummy", "A removed skin becomes the crash dummy")
	occ.set_skin(0, 0, "deleted_skin")
	game._update_all_dummy_visuals()
	check(rig(0).skin_id == "crash_dummy", "Also for the driver")
	check(hands().source == {"L": "wheel", "R": "wheel"} and off_grip(0, "L") < 0.03, "The crash dummy drives as well")
	occ.set_skin(0, 0, "ded_kepka")
	settle(20)
	(game._dummy_seat_box.get_node("Seat_0/BtnSeat") as Button).pressed.emit()
	settle(20)
	check(person(0).is_empty() and sim.get_dummy_states().size() == 3, "The driver can be sent away")
	(game._dummy_seat_box.get_node("Seat_0/BtnSeat") as Button).pressed.emit()
	settle(20)
	check(rig(0).skin_id == "ded_kepka", "And seated again")
	game.dummies_panel.visible = false
	check(not game.skin_picker.visible, "The picker closes with the panel")

	# Teleport and repair keep everybody
	sim.teleport_active_vehicle(Vector3(2100, 0, 2100), 1.0, true)
	settle()
	check(sim.get_dummy_states().size() == 4 and (person(2).nodes[0] as Vector3).distance_to(sim.get_vehicle_position()) < 3.0, "Teleport takes everybody along")
	game._sandbox_panels._seat_person(0, occ.CUSTOM_SLOT)
	settle(20)
	check(sim.get_dummy_states().size() == 5, "One more by hand")
	sim.remove_dummy(int(person(occ.CUSTOM_SLOT).id))

	# A crash: limp people do not hold the wheel; reset seats them again
	for st: Dictionary in sim.get_dummy_states():
		check(not st.ragdoll_in_cabin, "Seated: %s" % st.seat_label)
	sim.teleport_active_vehicle(Vector3(2048, 14, 2048), 0.0, true)
	for i in 240:      # the dummies feel the car frame by frame
		settle(33)
	var limp: Array = sim.get_dummy_states().filter(func(st: Dictionary) -> bool: return st.ragdoll_in_cabin or st.ejected)
	check(not limp.is_empty(), "A fall from 14 m knocks people out: %d, peak %.1f g, height %.1f" % [limp.size(), person(0).peak_g, sim.get_vehicle_position().y])
	for s in 4:
		var r := rig(s)
		var ok := true
		for i in r._skel.get_bone_count():
			ok = ok and r._skel.get_bone_global_pose(i).origin.is_finite()
		check(ok and r.visible, "The limp pose is sane, seat %d" % s)
	game._reset_active_vehicle() if game.has_method("_reset_active_vehicle") else sim.reset_vehicle()
	settle()
	check(sim.get_dummy_states().all(func(st: Dictionary) -> bool: return not st.ragdoll_in_cabin and not st.ejected), "Reset seats everybody again")
	check(hands().source.L == "wheel", "The driver is back at the wheel")

	# Tuning: a part may hide the wheel or bring another seat
	var props: Array = game.vehicle_slots[0].prop_instances
	var wheel: MeshInstance3D = props[occ.info(0).wheels[0].prop]
	wheel.set_meta("part_hidden", true)
	game._update_all_dummy_visuals()
	check(hands().source.L == "", "No wheel shown: hands go to the knees")
	wheel.set_meta("part_hidden", false)
	game._update_all_dummy_visuals()
	check(hands().source.L == "wheel", "The wheel is back, so are the hands")

	# A hand that changes its hold in a moving car starts where it was in the car, not where it was in the world
	var car: Transform3D = person(0).frame
	var before: Vector3 = car.affine_inverse() * rig(0).hand_position("L").origin
	hands().source.L = "lever"
	var ahead := Transform3D(car.basis, car.origin + car.basis * Vector3(-0.5, 0, 0))
	hands().update(0.0, ahead, game.occupants._shown_wheel(0, game.occupants.info(0)), 0.0, PackedFloat32Array(), person(0), rig(0))
	check((ahead.affine_inverse() * (rig(0).grips.L as Transform3D).origin).distance_to(before) < 0.01, "A hand does not jump when it leaves the wheel at speed")

	await crews()

	# Files without the section, without a wheel, with `driver off`; levers
	var text := FileAccess.get_file_as_string("res://assets/vehicles/kurogane_s86/kurogane_s86_gt.truck")
	text = text.left(text.find("\noccupants") + 1)
	for case: Array in [["", "wheel", 4], ["occupants\ndriver off\nseat a passenger 0.04, 0.4, 0.36, 20, 0, 0.92\nend\n", "none", 1], ["occupants\nseat a driver 0.04, 0.4, -0.36, 20, 0, 0.92\nhands knees\nend\n", "", 1]]:
		swap(text + "\n" + case[0])
		check(sim.get_vehicle_seats_for(0).size() == case[2], "%d seats" % case[2])
		check(person(0).is_empty() if case[1] == "none" else hands().source.L == case[1], "Hands: %s" % case[1])
	for wheel_line: String in ["wheel auto", ""]:
		swap(text + "\n" + LEVER % wheel_line)
		for i in 60:
			settle(33)
		check(hands().source == ({"L": "wheel", "R": "wheel"} if wheel_line != "" else {"L": "lever stick", "R": ""}), "Resting hands with '%s'" % wheel_line)
		var rest: Vector3 = (person(0).frame as Transform3D).affine_inverse() * rig(0).hand_position("L").origin
		for i in 30:
			sim.set_command_key(1, 1.0)
			settle(33)
		check(hands().source.L == "lever stick" and hands().source.R == ("wheel" if wheel_line != "" else ""), "A command takes the left hand to its lever")
		check(absf(hands()._levers.L[0].axes[0].v - 1.0) < 0.01 and ((person(0).frame as Transform3D).affine_inverse() * rig(0).hand_position("L").origin).distance_to(rest) > 0.03, "The lever and the hand move")
		sim.set_command_key(1, 0.0)
		for i in 120:
			settle(33)
		check(hands().source.L == ("wheel" if wheel_line != "" else "lever stick"), "After it the hand returns")
	print("FAILED %d" % failures if failures else "ALL PASSED")
	quit(1 if failures else 0)


func at(ai: int, slot: int) -> String:
	for st: Dictionary in sim.get_dummy_states():
		if st.actor_idx == ai and st.seat_slot == slot:
			return game._dummy_rigs[int(st.id)].skin_id
	return ""


## Two vehicles of the same kind and one of another: every one with people of its own, remembered for the next time.
func crews() -> void:
	occ.remembered.clear()
	load_car("kurogane_e36_street.truck")
	occ.set_skin(0, 0, "ment")
	game._refresh_dummies_panel()
	(game._dummy_seat_box.get_node("Seat_1/BtnSeat") as Button).pressed.emit()
	occ.set_skin(0, 1, "usatiy")
	settle()
	check(at(0, 0) == "ment" and at(0, 1) == "usatiy", "The first car: its driver and a passenger")
	pick("kurogane_f82_street.truck")
	check(game._spawn_additional_vehicle(game.selected_vehicle_idx, game.selected_config_idx) and sim.get_active_vehicle_index() == 1, "A second car")
	settle()
	occ.set_skin(1, 0, "ded_kepka")
	settle()
	check(at(0, 0) == "ment" and at(1, 0) == "ded_kepka", "Its driver is another one, and the first driver stays at his wheel")
	check(at(0, 1) == "usatiy" and at(1, 1) == "", "The passenger sits in the first car only")
	game._refresh_dummies_panel()
	check(game._dummy_car_box.visible and game._dummy_car_box.get_child_count() == 2, "The panel offers both cars")
	(game._dummy_car_box.get_node("Car0") as Button).pressed.emit()
	check(game._sandbox_panels.dummy_car() == 0 and sim.get_active_vehicle_index() == 1, "The other car is picked without getting in")
	(game._dummy_seat_box.get_node("Seat_2/BtnSkin") as Button).pressed.emit()
	(game.skin_picker._grid.get_node("Skin_ment") as Button).pressed.emit()
	await process_frame
	settle()
	check(at(0, 2) == "ment" and at(1, 2) == "", "A passenger seated from afar")
	(game._dummy_seat_box.get_node("Seat_0/BtnSeat") as Button).pressed.emit()
	settle()
	check(at(0, 0) == "" and at(1, 0) == "ded_kepka", "The driver of the other car can be sent away")
	(game._dummy_seat_box.get_node("Seat_0/BtnSeat") as Button).pressed.emit()
	settle()
	check(at(0, 0) == "ment", "And comes back to it")
	game._switch_next_vehicle()
	settle()
	check(sim.get_active_vehicle_index() == 0 and game._sandbox_panels.dummy_car() == 0 and at(0, 0) == "ment" and at(1, 0) == "ded_kepka", "Changing cars changes nobody")
	game.enter_walk_mode()
	settle()
	check(at(0, 0) == "" and at(1, 0) == "ded_kepka" and game.on_foot.skin_id() == "ment", "On foot: the driver got out of his car, the other one stays")
	game.exit_walk_mode(1)
	settle()
	check(at(0, 0) == "" and at(0, 1) == "usatiy" and at(1, 0) == "ded_kepka", "In the other car: its own driver; the car left on foot has none")
	game.exit_walk_mode()
	var kept := ConfigFile.new()
	occ.save_cfg(kept)
	occ.remembered = {}
	occ.load_cfg(kept)
	load_car("kurogane_e36_street.truck")
	check(at(0, 0) == "ment" and at(0, 1) == "usatiy" and at(0, 2) == "ment" and at(0, 3) == "", "The next car of that kind starts with the same people")
	pick("kurogane_e36_street.truck")
	game._spawn_additional_vehicle(game.selected_vehicle_idx, game.selected_config_idx)
	settle()
	occ.set_skin(1, 0, "usatiy")
	settle()
	check(at(0, 0) == "ment" and at(1, 0) == "usatiy" and at(1, 1) == "usatiy", "Two of the same kind have two drivers")
	var saved: Variant = JSON.parse_string(JSON.stringify([occ.crew_to_save(0), occ.crew_to_save(1)]))
	occ.remembered = {}
	for i in 2:
		game.vehicle_slots[i].erase("crew")
		occ.crew_from_save(i, saved[i])
	settle()
	check(at(0, 0) == "ment" and at(1, 0) == "usatiy" and at(0, 1) == "usatiy", "A saved world keeps them")
	kept.clear()
	kept.set_value("occupants", "passenger_skins", {"a.truck": {1: "ment"}})
	occ.load_cfg(kept)
	check(occ.remembered["a.truck"].skins[1] == "ment", "Skins of passengers from older settings")
	occ.remembered = {}
	occ.driver_skin = ""


## The same car with another text of the file, loaded the way the game does it.
func swap(text: String) -> void:
	DirAccess.make_dir_recursive_absolute("user://swap")
	var f := FileAccess.open("user://swap/kurogane_s86_gt.truck", FileAccess.WRITE)
	f.store_string(text)
	f.close()
	pick("kurogane_s86_gt.truck")
	var config: Dictionary = game.VEHICLE_CATALOG[game.selected_vehicle_idx].configs[game.selected_config_idx]
	var was: String = config.path
	config.path = "user://swap/kurogane_s86_gt.truck"
	game._load_initial_vehicle()
	config.path = was
	settle()
