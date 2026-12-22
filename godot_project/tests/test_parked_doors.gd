extends SceneTree
## Optional mod regression. Use a disposable profile with RIXOF_TEST_PROFILE=1.
## Pass Furgon III v3 and Toyota 8FD ZIPs after --, or preinstall both in the test profile.
var game: Main
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func find_vehicle(filename: String) -> Vector2i:
	for i in game.VEHICLE_CATALOG.size():
		var configs: Array = game.VEHICLE_CATALOG[i].configs
		for j in configs.size():
			if str(configs[j].path).get_file().to_lower() == filename.to_lower():
				return Vector2i(i, j)
	return Vector2i(-1, -1)


func press_handle(part_id: String) -> bool:
	game._update_walk_interactive_handles()
	for button in game._walk_handle_buttons:
		if button.is_visible_in_tree() and button.get_meta("actor_idx") == 1 and button.get_meta("part_id") == part_id:
			for down in [true, false]:
				var click := InputEventMouseButton.new()
				click.button_index = MOUSE_BUTTON_LEFT
				click.pressed = down
				click.position = button.get_global_rect().get_center()
				root.push_input(click, true)
			return true
	return false


func _run() -> void:
	if OS.get_environment("RIXOF_TEST_PROFILE") != "1":
		push_error("Use an isolated test profile")
		quit(1)
		return
	game = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	var sim := game.sim_node
	var args := OS.get_cmdline_user_args()
	for path in args:
		if path.get_extension().to_lower() == "zip":
			var result := ModImporter.new().import_zip(path, sim)
			check(result.get("ok", false), "Import " + path.get_file())
	game._discover_catalogs()
	var van := find_vehicle("field_1.truck")
	var fork := find_vehicle("Toyota-8FD.truck")
	var cargo := find_vehicle("z_pallet.load")
	if mini(van.x, mini(fork.x, cargo.x)) < 0:
		push_error("Requires the Furgon III and Toyota 8FD mods")
		quit(1)
		return
	game._load_selected_terrain()
	game.selected_vehicle_idx = fork.x
	game.selected_config_idx = fork.y
	game._load_initial_vehicle()
	game._set_app_state(Main.AppState.PLAYING)
	game.set_process(false)
	game.async_physics = false
	sim.set_physics_detail(0)
	sim.set_parking_brake(true)
	sim.set_engine_running(false)
	check(game._spawn_additional_vehicle(van.x, van.y), "Spawn van")
	sim.set_parking_brake(true)
	sim.set_engine_running(false)
	var nodes := sim.get_grabbable_nodes_for(1)
	check(game._spawn_additional_vehicle(cargo.x, cargo.y), "Spawn field cases")
	# Place the bottom of the pallet just above the floor inside the cargo bay.
	var dest := (nodes[64] + nodes[65]) * 0.5 + Vector3.UP * 0.28
	var pallet := sim.get_grabbable_nodes_for(2)
	sim.move_active_vehicle(dest - (pallet[0] + pallet[2]) * 0.5, 0)
	game._switch_next_vehicle()
	for i in 180:
		sim.step_simulation(1.0 / 60)
	check(sim.get_active_vehicle_index() == 0, "Forklift selected")
	game.enter_walk_mode()
	game.walk_pos = sim.get_vehicle_position_for(1) + Vector3(3.35, -0.98, 0.0)
	game.walk_yaw = PI / 2
	game._step_walk_mode(0.016)
	check(game._walk_nearest_car_idx == 1, "Enter the van instead of its cargo")
	var parts := sim.get_interactive_parts_for(1)
	check(parts[0].pos.distance_to(parts[1].pos) > 1.4, "Cab doors have separate handles")
	game._update_all_vehicle_visuals()
	game.camera.global_position = game.walk_pos + Vector3.UP * 1.65
	game.camera.look_at((parts[3].pos + parts[4].pos) * 0.5)
	await process_frame
	check(press_handle("cmd_3") and press_handle("cmd_4"), "Click both rear handles on foot")
	var infos := sim.get_flexbody_infos_for(1)
	var mesh_idx := -1
	for i in infos.size():
		if "rear_left_door" in str(infos[i].mesh).to_lower():
			mesh_idx = i
	check(mesh_idx >= 0, "Rear door mesh present")
	var mesh: MeshInstance3D = game.vehicle_slots[1].flex_instances[mesh_idx]
	var last := mesh.global_transform
	var changes := 0
	for i in 200:
		game._process(1.0 / 60)
		if i < 60 and mesh.global_transform != last:
			changes += 1
		last = mesh.global_transform
	check(changes >= 55, "Moving door refreshed on %d of 60 frames" % changes)
	nodes = sim.get_grabbable_nodes_for(1)
	var gap := nodes[120].distance_to(nodes[125])
	check(gap > 1.0, "Rear doors physically open")
	game.walk_btn_enter.pressed.emit()
	check(sim.get_active_vehicle_index() == 1, "Walk button enters van")
	for i in 100:
		game._process(1.0 / 60)
	nodes = sim.get_grabbable_nodes_for(1)
	check(absf(gap - nodes[120].distance_to(nodes[125])) < 0.12, "Entry keeps both leaves open")
	for i in [3, 4]:
		check(sim.get_vehicle_commands()[i].progress > 0.95, "Driver sees open rear door %d" % i)
	check(sim.get_broken_beam_count() == 0, "No damage from opening and switching")

	# Unload before the physics transition so a loose pallet cannot push the doors.
	game._switch_next_vehicle()
	check(sim.get_active_vehicle_index() == 2 and game._remove_active_vehicle(), "Remove pallet")
	if sim.get_active_vehicle_index() != 0:
		game._switch_next_vehicle()
	sim.set_physics_detail(1)
	check(sim.get_telemetry_dict().full_required, "Forklift still requires full physics")
	check(sim.get_active_vehicle_index() == 0 and game._replace_active_vehicle(0, 0), "Replace forklift")
	for i in 45:
		sim.step_simulation(1.0 / 60)
	check(not sim.get_telemetry_dict().full_required and sim.get_physics_detail() == 1, "Lite physics available")
	nodes = sim.get_grabbable_nodes_for(1)
	check(nodes[120].distance_to(nodes[125]) > 1.0, "Switching to Lite preserves the opening")
	game._vehicle_visuals._rebuild_slot_with_skin(1, "", game.vehicle_slots[1].custom)
	for i in 45:
		sim.step_simulation(1.0 / 60)
	nodes = sim.get_grabbable_nodes_for(1)
	check(nodes[120].distance_to(nodes[125]) > 1.0, "Rebuilding visuals preserves open doors")
	game._switch_next_vehicle()
	check(sim.get_active_vehicle_index() == 1, "Switch back to van")
	sim.set_physics_detail(0)
	for i in 90:
		sim.step_simulation(1.0 / 60)
	nodes = sim.get_grabbable_nodes_for(1)
	check(absf(gap - nodes[120].distance_to(nodes[125])) < 0.12, "Return to full physics keeps both doors open")
	for i in [3, 4]:
		check(sim.get_vehicle_commands()[i].progress > 0.95, "Actuator %d stays open" % i)
	check(sim.get_broken_beam_count() == 0, "No beams torn on return to full physics")

	sim.set_physics_detail(1)
	for i in 12:
		sim.step_simulation(1.0 / 60)
	for i in [3, 4]:
		check(sim.toggle_interactive_part(1, "cmd_" + str(i)), "Close door %d" % i)
	for i in 7:
		sim.step_simulation(1.0 / 60)
	sim.set_physics_detail(0)
	for i in 200:
		sim.step_simulation(1.0 / 60)
	nodes = sim.get_grabbable_nodes_for(1)
	for i in [3, 4]:
		check(sim.get_vehicle_commands()[i].progress < 0.05, "Actuator %d closes" % i)
	check(nodes[120].distance_to(nodes[125]) < 0.15 and sim.get_broken_beam_count() == 0, "Both doors close without damage")
	game.queue_free()
	await process_frame
	print("Door failures ", failures)
	quit(1 if failures else 0)
