extends SceneTree

var failures := 0

func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var game: Main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	var sim := game.sim_node
	var viewer = game.replay
	var visual := DisplayServer.get_name() != "headless"
	var original: bool = viewer.enabled
	var file_exists := FileAccess.file_exists(Main.SETTINGS_CFG_PATH)
	var backup := FileAccess.get_file_as_bytes(Main.SETTINGS_CFG_PATH) if file_exists else PackedByteArray()
	game.survey_map_pref = 0
	Loc.set_lang("ru")
	game.language_code = "ru"
	Loc.apply_tree(game)
	viewer.enabled = true
	for i in game.VEHICLE_CATALOG.size():
		var configs: Array = game.VEHICLE_CATALOG[i].configs
		for j in configs.size():
			if str(configs[j].path).ends_with("kurogane_s86_gt.truck"):
				game.selected_vehicle_idx = i
				game.selected_config_idx = j
	game._load_selected_terrain()
	for lite in [1, 0]:
		game._load_initial_vehicle()
		game._set_app_state(Main.AppState.PLAYING)
		sim.set_physics_detail(lite)
		sim.set_gearbox_mode(0)
		sim.set_engine_running(true)
		sim.set_parking_brake(false)
		sim.set_throttle(0.7)
		var frames := 540 if lite else 150
		for i in frames:
			if lite:
				sim.step_simulation_async(1.0 / 30)
			else:
				sim.step_simulation(1.0 / 30)
		game._update_all_vehicle_visuals()
		game._set_app_state(Main.AppState.PAUSED)
		var info: Dictionary = sim.get_replay_info()
		print("lite=", lite, " ", info)
		check(info.frames > 80 and info.frames <= 303 and info.bytes <= 8 * 1024 * 1024, "Bounded history")
		check(absf(info.duration - (15.0 if lite else 5.0)) < 0.06, "Simulation time and ring rollover")
		var before: PackedByteArray = sim.capture_world(1)
		if visual and OS.get_environment("D") != "":
			await RenderingServer.frame_post_draw
			root.get_texture().get_image().save_png(OS.get_environment("D") + "/pause.png")
		var camera := game.camera.global_transform
		viewer.entry.pressed.emit()
		check(viewer.active and not game.pause_panel.visible and sim.is_paused(), "Open from pause")
		if not viewer.active:
			quit(1)
			return
		viewer.seek(0)
		var first: Vector3 = viewer._center
		var mesh: MeshInstance3D = game.vehicle_slots[0].flex_instances[0]
		var first_mesh := mesh.global_position
		viewer.seek(viewer.duration)
		print("Travel ", first.distance_to(viewer._center), " mesh ", first_mesh.distance_to(mesh.global_position))
		check(first.distance_to(viewer._center) > 0.2 and first_mesh.distance_to(mesh.global_position) > 0.2, "Scrubbing moves actual mesh")
		check(before == sim.capture_world(1), "Seek leaves live world byte-identical")
		var driver: Dictionary = game._dummy_cached_states[0] if game._dummy_cached_states.size() == 1 else {}
		# With the long run the car ends up in a wall at 90 km/h, that knocks him out.
		var grip := "" if driver.get("hands_off", Vector2.ZERO) == Vector2.ONE else "wheel"
		check(driver.get("seat_slot") == 0 and driver.has("frame") and driver.has("steer") and (grip == "wheel" or lite)
			and game.occupants._hands[int(driver.id)].source == {"L": grip, "R": grip}, "The driver holds the wheel in the replay")
		viewer.toggle()
		check(viewer.playing and viewer.cursor == 0.0, "Restart from end")
		viewer._change_speed()
		viewer.tick(0.2)
		check(absf(viewer.cursor - 0.1) < 0.001, "Half speed")
		viewer._change_speed()
		viewer._change_speed()
		var start: float = viewer.cursor
		viewer.tick(0.5)
		check(is_equal_approx(viewer.cursor - start, 0.05), "One tenth speed")
		viewer._change_camera()
		var still := game.camera.global_position
		viewer.seek(viewer.duration - 1.0)
		check(game.camera.global_position.is_equal_approx(still), "Free camera stays put")
		viewer._change_camera()
		viewer.seek(1.02)
		await process_frame
		if visual and OS.get_environment("D") != "":
			await RenderingServer.frame_post_draw
			root.get_texture().get_image().save_png(OS.get_environment("D") + "/replay%d.png" % lite)
			if lite:
				await viewer._photo(OS.get_environment("D") + "/photo.png")
				check(FileAccess.file_exists(OS.get_environment("D") + "/photo.png") and viewer.layer.visible, "Clean replay photo")
		var mouse := Input.mouse_mode
		viewer.toggle()
		viewer.hide_button.pressed.emit()
		viewer.tick(0.1)
		check(viewer.ui_hidden and not viewer.timeline.is_visible_in_tree() and not viewer.hide_button.is_visible_in_tree()
			and viewer.playing and viewer.cursor > 1.02, "Hide both panels during playback")
		if visual and lite and OS.get_environment("D") != "":
			await RenderingServer.frame_post_draw
			root.get_texture().get_image().save_png(OS.get_environment("D") + "/clean.png")
		var touch := InputEventScreenTouch.new()
		touch.pressed = true
		touch.position = Vector2(220, 220)
		root.push_input(touch, true)
		var drag := InputEventScreenDrag.new()
		drag.position = Vector2(295, 220)
		drag.relative = Vector2(75, 0)
		var angle: float = viewer._rotation.y
		root.push_input(drag, true)
		touch.pressed = false
		root.push_input(touch, true)
		check(viewer.ui_hidden and viewer._rotation.y != angle, "Rotate without revealing controls")
		touch.pressed = true
		root.push_input(touch, true)
		touch.pressed = false
		root.push_input(touch, true)
		check(viewer.ui_hidden, "Single tap stays clean")
		touch.double_tap = true
		touch.pressed = true
		root.push_input(touch, true)
		touch.pressed = false
		root.push_input(touch, true)
		check(not viewer.ui_hidden and viewer.timeline.is_visible_in_tree() and viewer.playing, "Double tap restores controls")
		var hide := InputEventKey.new()
		hide.pressed = true
		hide.keycode = KEY_H
		game._input(hide)
		viewer.tick(200.0)
		check(viewer.ui_hidden and not viewer.playing, "Last frame stays clean")
		hide.keycode = KEY_ESCAPE
		game._input(hide)
		check(viewer.active and not viewer.ui_hidden, "First Escape restores controls")
		viewer.toggle_ui()
		viewer.close()
		check(Input.mouse_mode == mouse, "Closing while hidden restores cursor")
		check(game.pause_panel.visible and game.camera.global_transform.is_equal_approx(camera), "Restore camera and menu")
		check(before == sim.capture_world(1), "Exit leaves physics byte-identical")
		game._set_app_state(Main.AppState.PLAYING)
		sim.step_simulation(0.05)
		check(before != sim.capture_world(1), "Live physics resumes")
		sim.reset_vehicle()
		check(sim.get_replay_info().frames == 0, "Reset clears stale frames")
	game.occupants.set_driver_enabled(false)      # only the dummy added below
	for i in 12:
		sim.step_simulation(0.033)
	var key := InputEventKey.new()
	key.pressed = true
	key.keycode = KEY_F6
	game._input(key)
	check(viewer.active, "F6 opens replay")
	key.keycode = KEY_ESCAPE
	game._input(key)
	check(not viewer.active and game.app_state == Main.AppState.PAUSED, "Escape returns to pause")
	game._set_app_state(Main.AppState.PLAYING)
	check(game._spawn_additional_vehicle(game.selected_vehicle_idx, game.selected_config_idx), "Second vehicle")
	check(sim.get_replay_info().frames > 1, "Adding a car preserves scene history")
	check(sim.spawn_dummy(0, 0, true) >= 0, "Add dummy")
	game.occupants.note_manual_driver(int(sim.get_dummy_states()[0].id))
	check(sim.add_vehicle_tether(0, 0, 1, 0, -1.0, 1) >= 0, "Link both vehicles")
	for i in 12:
		sim.step_simulation(0.033)
	sim.set_active_vehicle(0)
	check(sim.get_replay_info().actors == 2, "Switch preserves both cars")
	game._set_app_state(Main.AppState.PAUSED)
	var saved := sim.capture_world(2)
	viewer.open()
	viewer.seek(0)
	check(game.vehicle_slots[0].root.visible and not game.vehicle_slots[1].root.visible, "Hide second car before spawn")
	check(game._dummy_rigs.is_empty() and (game._cable_mesh_inst == null or not game._cable_mesh_inst.visible), "No future dummy or cable")
	viewer.seek(viewer.duration)
	check(viewer._shown.size() == 2 and game.vehicle_slots[1].root.visible, "Both cars after spawn")
	check(game._dummy_rigs.size() == 1 and game._cable_mesh_inst != null and game._cable_mesh_inst.visible, "Recorded dummy and cable")
	var old_center: Vector3 = viewer._center
	if visual and OS.get_environment("D") != "":
		await RenderingServer.frame_post_draw
		root.get_texture().get_image().save_png(OS.get_environment("D") + "/scene.png")
	viewer.focus_button.pressed.emit()
	check(viewer._focus == 1 and old_center.distance_to(viewer._center) > 1.0 and sim.get_active_vehicle_index() == 0, "Follow a different vehicle without switching driver")
	viewer.seek(0)
	viewer.close()
	check(saved == sim.capture_world(2) and game.vehicle_slots[1].root.visible, "Closing restores both vehicles")
	check(game._remove_active_vehicle(), "Delete first vehicle")
	viewer.open()
	viewer.seek(0)
	check(viewer.active and viewer._shown.size() == 1 and viewer._center.distance_to(old_center) > 1.0, "Survivor keeps its own history after reindexing")
	check(game._dummy_rigs.is_empty() and not game._cable_mesh_inst.visible, "No orphan attachments")
	viewer.close()
	game._load_initial_vehicle()
	game.traffic.enabled = true
	game.traffic.density = 4
	game.traffic.debug_force_proxy = true
	game.traffic.on_map_loaded()
	game._set_app_state(Main.AppState.PLAYING)
	sim.set_physics_detail(1)
	for i in 90:
		game.traffic.tick(1.0 / 30)
		sim.step_simulation(1.0 / 30)
		if i < 6 or i % 10 == 0:
			game._update_all_vehicle_visuals()
	game._set_app_state(Main.AppState.PAUSED)
	var count: int = game.traffic.car_count()
	print("Traffic ", count, " ", sim.get_replay_info())
	check(count > 0 and sim.get_replay_info().actors == count + 1, "All traffic recorded")
	if count > 0:
		var ai: int = game.traffic._cars[0].actor
		var slot: Dictionary = game.vehicle_slots[ai]
		var frozen: bool = slot.traffic_frozen
		saved = sim.capture_world(1)
		viewer.open()
		viewer.seek(0.5)
		check(frozen and not slot.traffic_frozen and slot.root.transform.is_equal_approx(Transform3D.IDENTITY), "Release traffic proxy while replaying")
		# Traffic is random and one car of it may stand: any of them has to move.
		var meshes: Array = game.traffic._cars.map(func(c: Dictionary) -> MeshInstance3D: return game.vehicle_slots[c.actor].flex_instances[0])
		var starts: Array = meshes.map(func(m: MeshInstance3D) -> Vector3: return m.global_position)
		viewer.seek(viewer.duration)
		check(viewer._shown.size() == count + 1 and range(meshes.size()).any(func(i: int) -> bool: return starts[i].distance_to(meshes[i].global_position) > 0.1), "Traffic moves on the same timeline")
		viewer.seek(0.5)
		viewer._next_vehicle()
		viewer.toggle()
		viewer.tick(0.08)
		check(viewer.audio.focus == viewer._focus and viewer._focus != 0 and viewer.audio._engine_players.any(func(e): return e.player.playing), "Following traffic plays its virtual gearbox")
		# Traffic is randomized and the next car can be beyond hearing distance.
		# Keep following this car, but place the free camera beside a second one.
		var other: int = game.traffic._cars[1].actor if count > 1 else ai
		if count == 1:
			viewer._next_vehicle()
		var second: Dictionary = sim.render_replay(viewer.cursor, game.vehicle_slots, other)
		viewer._change_camera()
		game.camera.global_position = second.center + Vector3(0, 3, 0)
		viewer.tick(0.03)
		await physics_frame
		await process_frame
		var voices: Array = viewer.audio.nearby._voices
		print("Nearby ", other, " ", voices.map(func(v): return [v.actor, v.eng[0].playing, v.eng[1].playing]))
		check(voices.any(func(v): return v.actor == other and (v.eng[0].playing or v.eng[1].playing)), "Nearby cars have spatial engine voices")
		viewer.seek(0.4)
		check(voices.all(func(v): return not v.eng[0].playing and not v.eng[1].playing), "Seek mutes nearby engines")
		viewer.close()
		check(saved == sim.capture_world(1) and slot.traffic_frozen == frozen, "Restore traffic LOD and player state")
	game.traffic.clear_cars()
	game._set_app_state(Main.AppState.PAUSED)
	viewer.record.button_pressed = false
	game._set_app_state(Main.AppState.PLAYING)
	for i in 10:
		sim.step_simulation(0.033)
	check(sim.get_replay_info().bytes == 0, "Recording off frees ring")
	var slider: HSlider = game.tab_gameplay.get_node("ReplayLength/Slider")
	check(slider.min_value == 15 and slider.max_value == 300, "Length from 15 s to 5 min in settings")
	slider.value = 90
	check(sim.get_replay_info().length == 90.0 and game.tab_gameplay.get_node("ReplayLength/Value").text == "1:30 мин", "Slider reaches the recorder")
	viewer.length = 15
	game._load_persistent_settings()
	check(viewer.length == 90, "Length survives reload")
	game._set_app_state(Main.AppState.PAUSED)
	viewer.record.button_pressed = original
	game.queue_free()
	await process_frame
	if file_exists:
		var file := FileAccess.open(Main.SETTINGS_CFG_PATH, FileAccess.WRITE)
		file.store_buffer(backup)
		file.close()
	else:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(Main.SETTINGS_CFG_PATH))
	print("Replay failures ", failures)
	quit(1 if failures else 0)
