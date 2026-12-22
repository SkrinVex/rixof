extends SceneTree
## Use a fresh profile. Exercises input loss, drafts and interrupted disk writes.
var failures := 0
var game: Main


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func key(code: Key, down := true) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	event.pressed = down
	game._input(event)


func _run() -> void:
	game = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	var garage = game.garage_saves
	if FileAccess.file_exists(garage.FILE) or not game.world_saves.slots().is_empty() or OS.get_environment("RIXOF_TEST_PROFILE") != "1":
		push_error("Use an isolated profile with RIXOF_TEST_PROFILE=1")
		quit(1)
		return
	game._load_selected_terrain()
	game.selected_vehicle_idx = 0
	game.selected_config_idx = 0
	game._load_initial_vehicle()
	game._set_app_state(Main.AppState.PLAYING)
	game.set_process(false)
	var sim := game.sim_node
	sim.set_parking_brake(false)
	key(KEY_SPACE)
	key(KEY_H)
	game._live_repair_holding = true
	game._sandbox_panels._mech_press(6, 1)
	check(sim.is_parking_brake_on() and game._horn_key_held and game._mech_hold_keys.size() == 1, "Held controls acquired")
	game._notification(Main.NOTIFICATION_APPLICATION_FOCUS_OUT)
	check(not sim.is_parking_brake_on() and not game.keyboard_handbrake, "Focus loss releases momentary brake")
	check(not game._horn_key_held and not game.vehicle_audio._horn_active and not game._live_repair_holding, "Focus loss stops horn and repair")
	check(game._mech_hold_keys.is_empty(), "Focus loss stops touch mechanism")
	key(KEY_SPACE, false)
	key(KEY_H, false)
	game._sandbox_panels._mech_release(6)
	game.touch_steering_wheel.begin_touch(Vector2(50, 50))
	game._wheel_touch_id = 8
	game._gear_touch_ids[7] = true
	game._walk_jump_queued = true
	game._set_app_state(Main.AppState.PAUSED)
	check(not game.touch_steering_wheel.active and game._wheel_touch_id == -999 and game._gear_touch_ids.is_empty(), "Pause releases wheel and shifter")
	check(not game._walk_jump_queued, "Pause clears pending jump")
	game._set_app_state(Main.AppState.PLAYING)
	sim.set_parking_brake(true)
	key(KEY_SPACE)
	game._notification(Main.NOTIFICATION_APPLICATION_FOCUS_OUT)
	check(sim.is_parking_brake_on(), "Latched parking brake survives focus loss")
	key(KEY_SPACE, false)
	check(game._spawn_additional_vehicle(game.selected_vehicle_idx, game.selected_config_idx), "Second vehicle")
	sim.set_parking_brake(false)
	key(KEY_SPACE)
	game._switch_next_vehicle()
	sim.set_parking_brake(true)
	key(KEY_SPACE, false)
	check(sim.is_parking_brake_on(), "Late Space release does not change the new car")
	game._switch_next_vehicle()
	check(not sim.is_parking_brake_on(), "Previous car keeps its original brake setting")

	key(KEY_SPACE)
	var modal := game.show_modal("Test", Vector2(460, 200))
	key(KEY_SPACE, false)
	modal.dismiss()
	check(not sim.is_parking_brake_on() and not game.keyboard_handbrake, "Dialog cannot swallow the brake release")
	game._sandbox_panels._mech_press(7, 1)
	game._toggle_radial_menu(true)
	check(game._mech_hold_keys.is_empty(), "Radial menu releases the mechanism")
	game._toggle_radial_menu(false)

	# Use the stock S86 door in LITE, where the hinge animates independently of
	# commands2 beam lengths. The driver and walk controls must agree.
	sim.set_physics_detail(1)
	for i in 12:
		sim.step_simulation(1.0 / 60)
	game._update_all_vehicle_visuals()
	var parts := sim.get_interactive_parts_for(0)
	var left: Dictionary = {}
	for part in parts:
		if "left_door" in str(part.label).to_lower():
			left = part
			break
	check(not left.is_empty(), "Stock car has an interactive left door")
	if not left.is_empty():
		check(sim.toggle_interactive_part(0, left.id), "Walk handle opens an inactive LITE car")
		for i in 120:
			sim.step_simulation(1.0 / 60)
			game._update_all_vehicle_visuals()
		var index := int(str(left.id).trim_prefix("cmd_"))
		game.commands_view_list = true
		game.commands_panel.show()
		game._rebuild_commands_panel()
		var old_button: Button = game.command_row_widgets[index].btn
		game._switch_next_vehicle()
		old_button.pressed.emit()
		check(sim.get_interactive_parts_for(0)[index].is_open, "Previous vehicle's pending command cannot shut this door")
		game.commands_panel.hide()
		var handle := game._walk_handle_buttons[0]
		handle.set_meta("actor_idx", 1)
		handle.set_meta("part_id", left.id)
		handle.button_down.emit()
		handle.set_meta("actor_idx", 0)
		handle.pressed.emit()
		check(sim.get_interactive_parts_for(0)[index].is_open, "Recycled walk button cannot operate another vehicle")
		var command: Dictionary = sim.get_vehicle_commands()[index]
		check(command.progress > 0.95, "Driver panel shows the LITE door open")
		sim.toggle_command_pair(command.short_key, command.long_key)
		for i in 120:
			sim.step_simulation(1.0 / 60)
			game._update_all_vehicle_visuals()
		check(not sim.get_interactive_parts_for(0)[index].is_open and sim.get_vehicle_commands()[index].progress < 0.05, "Cab command closes the same LITE hinge")
		game._switch_next_vehicle()
	sim.set_physics_detail(0)

	var traffic = game.traffic
	game.toggle_traffic_panel()
	var panel = game.traffic_panel
	traffic.start_recording()
	for i in 5:
		sim.move_active_vehicle(Vector3(8, 0, 0), 0)
		traffic._record_tick()
	check(traffic.rec_length > 30, "Recorded a usable route")
	var last: Vector3 = traffic.rec_points.back()[0]
	sim.move_active_vehicle(Vector3(180, 0, 0), 0)
	traffic.tick(0.03)
	sim.move_active_vehicle(Vector3(8, 0, 0), 0)
	traffic.tick(0.03)
	check(not traffic.recording and panel.save_card.visible and traffic.rec_points.back()[0] == last, "Teleport keeps the previous segment without a fictitious road")
	if traffic.recording:
		panel._stop_recording()
	panel._save_name.grab_focus()
	key(KEY_F8)
	check(not FileAccess.file_exists(game.world_saves._path(game.world_saves.QUICK)), "Typing a route name blocks quick save")
	panel._save_name.release_focus()
	panel._save_name.text = "Колея"
	traffic.resume_recording()
	traffic.tick(0.03)
	check(not traffic.recording and panel._save_name.text == "Колея", "Resuming far away preserves the draft name")
	sim.move_active_vehicle(last - sim.get_vehicle_position(), 0)
	traffic.resume_recording()
	sim.move_active_vehicle(Vector3(8, 0, 0), 0)
	traffic.tick(0.03)
	check(traffic.recording and traffic.rec_length > 45 and traffic.rec_length < 50, "Resume from the end without counting the jump")
	panel._stop_recording()
	check(traffic.save_recording("Колея", true, false).is_empty(), "Route saved")
	var route: String = traffic.routes()[0].file
	check(DirAccess.make_dir_absolute(route + ".tmp") == OK, "Block route writes")
	traffic.set_route_enabled(0, false)
	traffic.set_route_two_way(0, false)
	check(traffic.routes()[0].enabled and traffic.routes()[0].two_way, "Failed route settings do not change traffic")
	DirAccess.remove_absolute(route + ".tmp")
	traffic.set_route_two_way(0, false)
	traffic._load_routes()
	check(not traffic.routes()[0].two_way, "Two-way flag survives reload")
	traffic.start_recording()
	for i in 5:
		sim.move_active_vehicle(Vector3(8, 0, 0), 0)
		traffic._record_tick()
	traffic.stop_recording()
	check(traffic.save_recording("Колея", true, false).is_empty() and traffic.routes()[1].file != route, "Same route name keeps both files")
	traffic.delete_route(0)
	check(not FileAccess.file_exists(route) and traffic.routes().size() == 1, "Only selected route removed")
	traffic.start_recording()
	panel._stop_recording()
	traffic.enabled = true
	traffic._request_scan(true)
	check(traffic.is_busy(), "Road scan started")
	traffic.set_include_tracks(true)
	while not WorkerThreadPool.is_task_completed(traffic._scan_task):
		await process_frame
	traffic._poll_scan()
	check(traffic.is_busy(), "New track setting triggers a fresh scan after the pending scan")
	traffic.on_map_unloading()
	check(not traffic.is_busy(), "Unload joins old map scan")
	check(traffic.rec_points.is_empty() and not panel.save_card.visible, "No route draft from another map")
	while traffic.is_busy():
		await process_frame
		traffic._poll_scan()
	traffic.enabled = false
	var id: String = garage.save_active("Before")
	check(not id.is_empty(), "Garage save")
	var img := Image.create_empty(8, 8, false, Image.FORMAT_RGB8)
	var thumb: String = garage._save_thumb(id, img)
	check(not thumb.is_empty() and garage._update_field(garage.get_save(id), "thumb", thumb), "Thumbnail saved")
	var build: Dictionary = garage.parse_share_text(garage.to_share_text(garage.get_save(id)))
	var original := FileAccess.get_file_as_bytes(garage.FILE)
	var blocked: String = garage.FILE + ".tmp"
	check(DirAccess.make_dir_absolute(blocked) == OK, "Block staging path")
	check(garage.save_active("After", id).is_empty(), "Failed overwrite does not report success")
	check(garage.add_imported(build).is_empty() and garage.saves.size() == 1 and DirAccess.get_files_at(garage.THUMB_DIR).size() == 1, "Failed import cleans up its own thumbnail")
	garage.rename(id, "Renamed")
	check(garage.get_save(id).get("name") == "Before", "Failed rename keeps old name")
	garage.delete(id)
	check(not garage.get_save(id).is_empty(), "Failed delete retains build")
	check(FileAccess.get_file_as_bytes(garage.FILE) == original, "Previous garage file intact")
	DirAccess.remove_absolute(blocked)
	garage.load_all()
	check(not garage.get_save(id).is_empty() and FileAccess.file_exists(thumb), "Previous build and thumbnail reload")
	check(garage.delete(id) and not FileAccess.file_exists(thumb), "Successful delete cleans up the thumbnail")
	game.queue_free()
	await process_frame
	print("Sandbox failures ", failures)
	quit(1 if failures else 0)
