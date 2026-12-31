extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. Helmets, pads and other gear of the people: the catalogue, every thing on
## every character, what it saves them from in the same crash, the menus, settings, saved worlds and other players.
const GEAR := preload("res://scripts/main/PeopleGear.gd")
const SHAPES := preload("res://scripts/main/GearShapes.gd")
const ALL := ["helmet_full", "collar", "armor", "elbows", "gloves", "knees", "color:blue"]
const ZONES := ["head", "neck", "chest", "pelvis", "arm_l", "arm_r", "leg_l", "leg_r"]
var failures := 0
var game: Main
var sim: RoRSimulationNode
var occ


func _initialize() -> void:
	_run.call_deferred()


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


func plain() -> void:
	sim.sync_step()
	sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))


func load_car(file: String) -> void:
	pick(file)
	plain()
	game._load_initial_vehicle()
	sim.set_paused(false)
	settle()


func settle(substeps := 100) -> void:
	sim.step_exact_substeps(substeps)
	game.camera.global_position = sim.get_vehicle_position() + Vector3(2, 1, 0)      # people far away are not drawn
	game._update_all_vehicle_visuals()
	game._update_all_dummy_visuals()


func person(slot := 0, ai := 0) -> Dictionary:
	for st: Dictionary in sim.get_dummy_states():
		if st.actor_idx == ai and st.seat_slot == slot:
			return st
	return {}


func rig(slot := 0, ai := 0) -> OccupantRig:
	return game._dummy_rigs.get(int(person(slot, ai).get("id", -1)))


func worn_on(r: Node) -> Array:
	var seen := {}
	for n: MeshInstance3D in r._gear_nodes:
		seen[n.get_meta("thing")] = true
	return seen.keys()


## A crash, dressed like this: dropped, or into a wall.
func crash(file: String, gear: Array, belts: bool, wall_kmh := 0.0) -> Dictionary:
	load_car(file)
	occ.set_gear(0, 0, gear)
	if occ.belt_on(0, 0) != belts:
		occ.toggle_belts(0)
	sim.teleport_active_vehicle(Vector3(2048, 0.4 if wall_kmh > 0.0 else 7.0, 2048), 0.3, true)
	game._update_all_dummy_visuals()
	game._update_all_dummy_visuals()
	if wall_kmh > 0.0:
		sim.set_ignition_contact(true)
		sim.set_engine_running(true)
		sim.set_parking_brake(false)
		settle(400)
		sim.set_throttle(1.0)
		for i in 220:
			sim.step_exact_substeps(100)
			if sim.get_speed_kmh() > wall_kmh:
				break
		var dir := sim.get_vehicle_direction().slide(Vector3.UP).normalized()
		var at := sim.get_vehicle_position() + dir * 5.0
		at.y = 0.0
		sim.add_terrain_collision_box(at, Vector3(0, rad_to_deg(atan2(dir.x, dir.z)), 0), Vector3(-6, -1, -0.5), Vector3(6, 2, 0.5), Vector3.ZERO, false, false, Vector3.ONE, "concrete")
	for i in 30:
		sim.step_exact_substeps(200)
	game._update_all_dummy_visuals()
	return person()


func total(injury: Dictionary) -> float:
	var sum := 0.0
	for z: String in ZONES:
		sum += float(injury.get(z, 0.0))
	return sum


func same(a: Dictionary, b: Dictionary) -> bool:
	return ZONES.all(func(z: String) -> bool: return absf(float(a.get(z, -1.0)) - float(b.get(z, -2.0))) < 0.0001)


func brief(injury: Dictionary) -> String:
	return " ".join(ZONES.map(func(z: String) -> String: return "%s %d" % [z, roundi(float(injury.get(z, 0.0)) * 100.0)]))


func check_catalogue() -> void:
	check(GEAR.clean(null) == [] and GEAR.clean({"a": 1}) == [] and GEAR.clean(["color:blue"]) == [] and GEAR.clean([1, "nonsense", null]) == [], "Rubbish is no gear")
	check(GEAR.clean(["knees", "helmet_bike", "color:blue", "bucket", "x"]) == ["bucket", "knees", "color:blue"], "One thing for each place, in the order of places")
	check(GEAR.clean(["knees", "color:nothing"]) == ["knees", "color:red"], "An unknown colour is the usual one")
	check(GEAR.toggled(["knees", "color:blue"], "elbows") == ["elbows", "knees", "color:blue"] and GEAR.toggled(["elbows", "knees", "color:blue"], "elbows") == ["knees", "color:blue"], "On and off")
	check(GEAR.toggled(["helmet_bike", "color:red"], "helmet_full") == ["helmet_full", "color:red"] and GEAR.toggled(["bucket", "color:red"], "bucket") == [], "One hat instead of the other, the last thing off")
	check(GEAR.painted(["knees", "color:red"], "pink") == ["knees", "color:pink"], "Another colour")
	var strong := true
	var pictures := true
	for item: String in GEAR.ITEMS:
		var of: Dictionary = GEAR.ITEMS[item]
		strong = strong and GEAR.PLACES.has(of.place) and (GEAR.guard([item]).key != 0) == of.has("blow") and of.get("blow", {}).keys().all(func(k: String) -> bool: return GEAR.NODES.has(k)) and of.get("jolt", {}).keys().all(func(k: String) -> bool: return GEAR.ZONES.has(k))
		pictures = pictures and ResourceLoader.exists("res://assets/characters/gear/%s.png" % item)
	check(strong, "Every thing has a place, and a key when it protects")
	check(pictures, "Every thing has a picture")
	check(GEAR.guard([]).key == 0 and GEAR.guard(["knees", "color:red"]).key == GEAR.guard(["knees", "color:blue"]).key and GEAR.guard(["knees"]).key != GEAR.guard(["elbows"]).key, "The colour does not protect")
	var both: Dictionary = GEAR.blows(["helmet_full", "collar"])
	check(is_equal_approx(both.neck, 1.0 - 0.7 * 0.5) and is_equal_approx(both.head, 0.8), "A neck brace under a helmet adds up")
	for one: Dictionary in GEAR.SETS:
		check(GEAR.things(GEAR.clean(one.gear)).size() == one.gear.size(), "Set " + one.id)


func check_shapes() -> void:
	var worst := 0.0
	for s: Dictionary in occ._skins:
		var r: OccupantRig = occ._make_rig(s)
		root.add_child(r)
		var bad := []
		for item: String in GEAR.ITEMS:
			var t := Time.get_ticks_usec()
			r.wear([item], GEAR.COLORS.blue)
			worst = maxf(worst, (Time.get_ticks_usec() - t) / 1000.0)
			if worn_on(r) != [item]:
				bad.append(item)
			for n: MeshInstance3D in r._gear_nodes:
				var box := n.mesh.get_aabb()
				if not box.position.is_finite() or not box.size.is_finite() or box.size.length() < 0.05 or box.size.length() > 2.6:
					bad.append([item, box])
		r.wear([], Color.RED)
		check(bad.is_empty() and r._gear_nodes.is_empty(), "%s: everything fits %s" % [s.id, bad])
		if r.head_mesh != null:
			check(r.head_mesh.mesh == r._own_head, s.id + " gets the own hair and cap back")
		r.free()
	print("  slowest thing: %.0f ms" % worst)


func check_crashes() -> void:
	# Whoever flies off a scooter never lands twice in the same way, so each fall is compared with itself without the gear.
	var scooter := "impulse1.truck"
	var bare := crash(scooter, [], true, 18.0)
	check(bare.ejected and total(bare.injury) > 0.8 and bare.wears == 0 and not bare.has("injury_bare"), "Off the scooter at 18 km/h, nothing on: " + brief(bare.injury))
	var pads := crash(scooter, ["helmet_bike", "elbows", "gloves", "knees"], true, 18.0)
	var was: Dictionary = pads.injury_bare
	check(pads.ejected and total(was) > 0.8, "What it would be without the pads: " + brief(was))
	check(pads.injury.head < was.head * 0.75 and total(pads.injury) < total(was) * 0.95, "Bicycle helmet and pads: " + brief(pads.injury))
	check(is_equal_approx(pads.injury.chest, was.chest) and is_equal_approx(pads.injury.pelvis, was.pelvis), "They do nothing for the chest and the pelvis")
	var all := crash(scooter, ALL, true, 18.0)
	was = all.injury_bare
	check(all.injury.head < was.head * 0.5 and all.injury.chest < was.chest * 0.7 and all.injury.neck < was.neck * 0.7, "Everything on: %s instead of %s" % [brief(all.injury), brief(was)])
	check(total(all.injury) > 0.05, "But nobody is made of iron")
	var hat := crash(scooter, ["santa", "shades"], true, 18.0)
	check(hat.wears == 0 and total(hat.injury) > 0.8, "A hat of Santa is only for looks")

	var car := "kurogane_f82_street.truck"
	var belted := crash(car, [], true, 62.0)
	var helmet := crash(car, ["helmet_full"], true, 62.0)
	print("  wall, belted: ", brief(belted.injury), " | helmet: ", brief(helmet.injury))
	check(belted.belted and total(belted.injury) > 0.2 and helmet.nodes == belted.nodes and same(helmet.injury_bare, belted.injury), "The same wall in a car with the belt on")
	check(helmet.injury.chest == belted.injury.chest and helmet.injury.pelvis == belted.injury.pelvis, "A helmet does nothing for the chest in the belt")
	var brace := crash(car, ["collar"], true, 62.0)
	check(brace.injury.neck < belted.injury.neck * 0.8 and is_equal_approx(brace.injury.head, belted.injury.head), "A neck brace saves the neck: %d instead of %d" % [roundi(brace.injury.neck * 100), roundi(belted.injury.neck * 100)])


func check_menus() -> void:
	load_car("kurogane_f82_street.truck")
	occ.set_gear(0, 0, [])
	game.radial_menu.open_page("cat_people")
	check(game.radial_menu.people_items.any(func(i: Dictionary) -> bool: return i.id == "gear") and game.radial_menu.has_icon_for("gear"), "The gear is in the round menu")
	game._on_radial_action("gear")
	var picker = game.skin_picker
	check(game.dummies_panel.visible and picker.visible and picker.page == "gear" and picker.slot == 0, "It opens the gear of the driver")
	(picker.things.things.helmet_bike as Button).pressed.emit()
	(picker.things.things.knees as Button).pressed.emit()
	(picker.things.colors.green as Button).pressed.emit()
	settle(20)
	check(occ.gear_of(0, 0) == ["helmet_bike", "knees", "color:green"] and worn_on(rig()) == ["helmet_bike", "knees"], "Pressed, worn and seen")
	check(person().wears == GEAR.guard(["helmet_bike", "knees"]).key, "And it protects")
	check(picker.shield.values.head.text == "−48%" and picker.shield.values.chest.text == "—", "The numbers beside the model")
	check(worn_on(picker.view._rig) == ["helmet_bike", "knees"], "The model wears it too")
	(picker.things.things.helmet_bike as Button).pressed.emit()
	settle(20)
	check(worn_on(rig()) == ["knees"], "A second press takes it off")
	(picker.things.sets.biker as Button).pressed.emit()
	settle(20)
	check(occ.gear_of(0, 0) == ["helmet_full", "armor", "gloves", "knees", "color:green"], "A ready set keeps the colour")

	for slot in [1, 2]:
		game._sandbox_panels._seat_person(0, slot)
	settle(20)
	check(worn_on(rig(1)).is_empty(), "A passenger has nothing on")
	picker._btn_all.pressed.emit()
	settle(20)
	check([0, 1, 2].all(func(s: int) -> bool: return worn_on(rig(s)).size() == 4), "Same for all")
	(game._dummy_seat_box.get_node("Seat_1/BtnGear") as Button).pressed.emit()
	check(picker.slot == 1 and picker.page == "gear", "The helmet beside a passenger opens the gear of the passenger")
	picker._btn_random.pressed.emit()
	settle(20)
	check(worn_on(rig(1)).is_empty() and person(1).wears == 0 and worn_on(rig(2)).size() == 4, "All off, for the passenger only")
	(picker._tabs.skin as Button).pressed.emit()
	check(picker.page == "skin" and picker._skins.visible and not picker.things.visible, "Skins are on the other page")
	(picker._grid.get_node("Skin_usatiy") as Button).pressed.emit()
	(picker._tabs.gear as Button).pressed.emit()
	(picker.things.things.bucket as Button).pressed.emit()
	settle(20)
	check(rig(1).skin_id == "usatiy" and worn_on(rig(1)) == ["bucket"], "Another skin and a bucket")
	game.dummies_panel.visible = false

	# First person: no helmet in front of the eyes, its shadow stays
	var r := rig()
	var on_head := r._gear_nodes.filter(func(n: Node) -> bool: return n.get_meta("head"))
	var free := func() -> bool: return on_head.all(func(n: MeshInstance3D) -> bool: return not n.visible or n.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY)
	check(not on_head.is_empty() and not free.call(), "The helmet is seen from outside")
	r.set_head_visible(false)
	check(free.call(), "And not from inside")
	r.set_head_visible(true)
	check(not free.call(), "And from outside again")

	# On foot
	game.enter_walk_mode()
	game.on_foot.tick(0.02)
	check(worn_on(game.on_foot.body) == ["helmet_full", "armor", "gloves", "knees"], "On foot in the same gear")
	occ.set_gear(0, 0, ["ushanka"])
	game.on_foot.tick(0.02)
	check(worn_on(game.on_foot.body) == ["ushanka"], "Changed where they stand")
	game.exit_walk_mode(0)
	settle(20)


func check_report() -> void:
	game.dummies_panel.visible = false
	game.show_dummy_injury_panel = true
	game._sync_dummy_injury_panel()
	var st := crash("impulse1.truck", ALL, true, 18.0)
	var panel = game.dummy_injury_panel
	panel.visible = true
	panel.set_occupants(sim.get_dummy_states(), 0)
	if not panel.is_report_open():
		panel._toggle_report()
	var texts := []
	for l: Label in panel._report_body.find_children("*", "Label", true, false):
		if not l.is_queued_for_deletion():
			texts.append(l.text)
	var all := "\n".join(texts)
	check("BODY ARMOUR" in all and "KNEE PADS" in all and "Without the gear:" in all, "The report names the gear and what it saved")
	print("  ", all.replace("\n", " | "))
	st.erase("injury_bare")
	st.wears = 0
	panel.set_occupants([st], 0)
	await process_frame
	check(panel._report_body.find_children("Saved", "Label", true, false).is_empty(), "Nothing of it without gear")
	panel.close_report()


## The character of the player, made in the main menu.
func check_editor() -> void:
	load_car("kurogane_f82_street.truck")
	occ.set_skin(0, 0, "ment")
	occ.set_gear(0, 0, ["bucket"])
	occ.set_gear(0, 1, ["cone"])
	game._set_app_state(Main.AppState.MENU)
	var ed = game.character_editor
	var bar: Control = game.main_menu_panel.get_node("VBox")
	check(ed.menu_button.is_visible_in_tree() and bar.get_combined_minimum_size().y <= 720 - 52, "The button is in the main menu, and everything fits in (%d)" % bar.get_combined_minimum_size().y)
	ed.menu_button.pressed.emit()
	await process_frame
	check(ed.is_open() and ed.skin == "ment" and ed.gear == ["bucket", "color:red"], "It shows the driver as they are")
	check(ed.view._rig is WalkerRig and worn_on(ed.view._rig) == ["bucket"], "Standing")
	for i in 3:
		ed.view._process(0.05)
	var y0: float = ed.view.yaw
	check(y0 != 0.5, "Turns by itself")
	var drag := func(from: Vector2, by: Vector2) -> void:
		var e := InputEventMouseButton.new()
		e.button_index = MOUSE_BUTTON_LEFT
		e.pressed = true
		e.position = from
		ed.view.gui_input.emit(e)
		ed.view._gui_input(e)
		for i in 10:
			var m := InputEventMouseMotion.new()
			m.relative = by / 10.0
			ed.view._gui_input(m)
		e = e.duplicate()
		e.pressed = false
		ed.view._gui_input(e)
	drag.call(Vector2(100, 100), Vector2(TAU / 0.012, 0))
	check(absf(angle_difference(ed.view.yaw, y0)) < 0.01, "All the way round")
	drag.call(Vector2(100, 100), Vector2(PI / 0.012, 400))
	ed.view._process(1.0)
	check(absf(absf(angle_difference(ed.view.yaw, y0)) - PI) < 0.01 and ed.view.pitch == ed.view.PITCH.y and ed.view.idle_turn == INF, "To the back and from above; it stays where it was left")
	var finger := func(i: int, at: Vector2, down: Variant, by := Vector2.ZERO) -> void:
		var e: InputEvent = InputEventScreenDrag.new() if down == null else InputEventScreenTouch.new()
		e.index = i
		e.position = at
		if down == null: e.relative = by
		else: e.pressed = down
		ed.view._gui_input(e)
	var yaw: float = ed.view.yaw
	finger.call(0, Vector2(100, 100), true)
	finger.call(0, Vector2(150, 100), null, Vector2(50, 0))
	check(absf(angle_difference(yaw, ed.view.yaw) - 0.6) < 0.01, "One finger turns")
	yaw = ed.view.yaw
	finger.call(1, Vector2(250, 100), true)
	finger.call(1, Vector2(400, 100), null, Vector2(150, 0))
	check(ed.view.yaw == yaw and ed.view.closer > 0.4, "Two fingers bring closer (%.2f)" % ed.view.closer)
	finger.call(0, Vector2(100, 100), true)      # both were lifted outside
	finger.call(0, Vector2(120, 100), null, Vector2(20, 0))
	check(ed.view.yaw != yaw, "And one finger turns again")
	finger.call(0, Vector2(120, 100), false)
	for id: String in ["walk", "sit", "stand"]:
		ed._poses[id].pressed.emit()
		for i in 5:
			ed.view._process(0.05)
		check(ed.view.pose == id and worn_on(ed.view._rig) == ["bucket"] and (ed.view._rig is WalkerRig) == (id != "sit"), "Pose " + id)
	var far: float = ed.view._cam.position.length()
	ed._near[2].pressed.emit()
	for i in 30:
		ed.view._process(0.05)
	check(ed.view._cam.position.distance_to(Vector3(0, 1.63, 0)) < far * 0.5, "Closer to the face")

	(ed.skins.grid.get_node("Skin_usatiy") as Button).pressed.emit()
	ed.show_page("gear")
	(ed.things.sets.scooter as Button).pressed.emit()
	(ed.things.colors.yellow as Button).pressed.emit()
	check(worn_on(ed.view._rig).size() == 4 and ed.view._rig.skin_id == "usatiy", "Dressed in the editor")
	ed.dialog.dismiss()
	await process_frame
	await process_frame
	check(not ed.is_open() and not is_instance_valid(ed.view), "Closed")
	settle(20)
	var mine := ["helmet_bike", "elbows", "gloves", "knees", "color:yellow"]
	check(rig().skin_id == "usatiy" and occ.gear_of(0, 0) == mine and occ.gear_of(0, 1) == ["cone", "color:red"], "The driver at once, the passenger keeps the own things")
	game._set_app_state(Main.AppState.PLAYING)
	for file: String in ["impulse1.truck", "kurogane_s86_gt.truck"]:
		load_car(file)
		check(occ.gear_of(0, 0) == mine and rig().skin_id == "usatiy" and worn_on(rig()).size() == 4, "The same person in " + file)
	occ.set_gear(0, 0, [])
	load_car("impulse1.truck")
	check(occ.gear_of(0, 0) == mine, "Undressed in one vehicle only")
	ed.open()
	ed._surprise()
	check(occ.skin_of(0, 0) == ed.skin and ed.skin != "usatiy" and occ.gear_of(0, 0) == ed.gear, "At random")
	(ed.dialog.find_child("BtnOff", true, false) as Button).pressed.emit()
	check(occ.gear_of(0, 0) == [] and occ.driver_gear == [], "All off")
	ed.dialog.dismiss()
	await process_frame


func check_kept() -> void:
	occ.remembered = {}
	load_car("kurogane_f82_street.truck")
	occ.set_gear(0, 0, ["helmet_open", "gloves", "color:white"])
	occ.set_gear(0, 2, ["cone"])
	var saved: Variant = JSON.parse_string(JSON.stringify(occ.crew_to_save(0)))
	occ.set_gear(0, 0, [])
	occ.set_gear(0, 2, [])
	occ.crew_from_save(0, saved)
	check(occ.gear_of(0, 0) == ["helmet_open", "gloves", "color:white"] and occ.gear_of(0, 2) == ["cone", "color:red"] and occ.gear_of(0, 1) == [], "A saved world keeps the gear")
	occ.crew_from_save(0, {"skins": {}})
	check(occ.gear_of(0, 0) == [], "A world saved before has none")
	occ.crew_from_save(0, {"skins": {}, "gear": {"0": "helmet", "x": ["cone"], "1": ["cone", 5, "cone"]}})
	check(occ.gear_of(0, 0) == [] and occ.gear_of(0, 1) == ["cone", "color:red"], "A damaged file does no harm")
	occ.set_gear(0, 0, ["helmet_tank", "color:black"])
	var cfg := ConfigFile.new()
	occ.save_cfg(cfg)
	var text := cfg.encode_to_text()
	occ.remembered = {}
	cfg = ConfigFile.new()
	cfg.parse(text)
	occ.load_cfg(cfg)
	load_car("kurogane_f82_street.truck")
	check(occ.gear_of(0, 0) == ["helmet_tank", "color:black"] and worn_on(rig()) == ["helmet_tank"], "The next car of this kind starts with it, also after a restart")
	load_car("impulse1.truck")
	check(occ.gear_of(0, 0) != ["helmet_tank", "color:black"], "Another kind has a set of its own")


func check_players() -> void:
	load_car("kurogane_f82_street.truck")
	occ.set_gear(0, 0, ["helmet_bike", "color:pink"])
	var mc: MultiplayerClient = game.mp_client
	mc.in_room = true
	mc.my_peer_id = 1
	mc.current_room = {"players": 1}
	game._update_all_dummy_visuals()
	check(mc.driver_gear == ["helmet_bike", "color:pink"], "The gear goes to the other players")
	var say := func(msg: Dictionary) -> void: mc._handle_text_packet(JSON.stringify(msg))
	var fam: Dictionary = game.VEHICLE_CATALOG[game.selected_vehicle_idx]
	var cfg: Dictionary = fam["configs"][game.selected_config_idx]
	var at := sim.get_vehicle_position()
	say.call({"type": "peer_joined", "players": 2, "peer": {"peer_id": 2, "nickname": "Peer2"}})
	say.call({"type": "vehicle_spawned", "peer_id": 2, "nickname": "Peer2", "vehicle": {
		"stream_id": 1, "source": "builtin", "vehicle_id": str(fam.get("id", "")), "config_id": str(cfg.get("id", "")),
		"config_file": str(cfg["path"]).get_file(), "display_name": "Car", "category": "vehicle", "spawn_pos": [at.x + 4.0, 0.5, at.z], "spawn_yaw": 0.0}})
	var ai := int(mc.remote_peers[2].actor_idx)
	say.call({"type": "vehicle_custom", "peer_id": 2, "custom": {"driver": "ment", "gear": ["helmet_full", "gloves", "color:blue"]}})
	settle(20)
	settle(20)
	check(rig(0, ai) != null and worn_on(rig(0, ai)) == ["helmet_full", "gloves"], "Another player's driver is seen in it")
	say.call({"type": "vehicle_custom", "peer_id": 2, "custom": {"driver": "ment", "gear": []}})
	settle(20)
	check(worn_on(rig(0, ai)).is_empty(), "And without it")
	say.call({"type": "vehicle_custom", "peer_id": 2, "custom": {"driver": "ment"}})
	say.call({"type": "vehicle_custom", "peer_id": 2, "custom": {"driver": "ment", "gear": "helmet"}})
	settle(20)
	check(worn_on(rig(0, ai)).is_empty(), "An older version or rubbish: nothing on")
	say.call({"type": "player_walk", "peer_id": 2, "walk": {"on_foot": true, "pos": [at.x + 2.0, 0.0, at.z], "yaw": 0.0, "vel": [0, 0, 0], "grounded": true, "skin": "ment"}})
	say.call({"type": "vehicle_custom", "peer_id": 2, "custom": {"driver": "", "gear": ["santa", "vest"]}})
	var av: Node3D = mc.remote_peers[2].get("avatar")
	check(is_instance_valid(av) and worn_on(av) == ["santa", "vest"], "Another player on foot changes clothes")
	mc.in_room = false


func _run() -> void:
	Loc.set_lang("en")
	game = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	while not game._startup_ready:
		await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	Loc.set_lang("en")
	game.language_code = "en"
	game.traffic.enabled = false
	game._set_app_state(Main.AppState.PLAYING)
	game.set_process(false)
	game.set_physics_process(false)
	sim = game.sim_node
	occ = game.occupants
	check_catalogue()
	check_shapes()
	check_crashes()
	check_menus()
	await check_report()
	await check_editor()
	check_kept()
	check_players()
	print("test_people_gear: ", "FAILED: %d" % failures if failures else "all passed")
	quit(1 if failures else 0)
