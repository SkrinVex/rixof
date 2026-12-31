extends SceneTree

var failures := 0

## The wheelie button lives in the vehicle slot, the physics does not report it.
func _stock_handling(sim) -> bool:
	var stock := ConfiguratorUI.clean_handling({})
	stock.erase("ev_wheelie")
	return sim.get_vehicle_tuning().handling == stock


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func find_vehicle(game: Main, filename: String) -> Vector2i:
	for i in game.VEHICLE_CATALOG.size():
		var configs: Array = game.VEHICLE_CATALOG[i].configs
		for j in configs.size():
			if str(configs[j].path).get_file() == filename:
				return Vector2i(i, j)
	return Vector2i(-1, -1)


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var game: Main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	var store = game.world_saves
	var sim: Node = game.sim_node
	game._set_app_state(Main.AppState.PAUSED)
	store.pause_button.pressed.emit()
	check(store.is_open() and is_instance_valid(store.title_edit), "Pause opens save dialog")
	store.dialog.hide()
	var car := find_vehicle(game, "sever107tow.truck")
	var trailer := find_vehicle(game, "m01.trailer")
	var cargo := find_vehicle(game, "p01.load")
	var official := car.x >= 0 and trailer.x >= 0 and cargo.x >= 0
	if not official:
		print("Optional official pack unavailable. Testing base fleet.")
		car = Vector2i.ZERO
		trailer = Vector2i.ZERO
		cargo = Vector2i.ZERO
	game.selected_vehicle_idx = car.x
	game.selected_config_idx = car.y
	game.winter_mode = true
	game.snow_depth_level = 1
	game.snowfall_level = 2
	game._load_selected_terrain()
	game._load_initial_vehicle()
	game.set_time_hours(21.75, false)
	game.time_flow_enabled = true
	var map_id := game._current_terrain_id()
	sim.set_parking_brake(true)
	sim.set_vehicle_tuning(1.25, 1.1, 1.0, 0)
	var setup := {"front_grip": 1.1, "rear_grip": 0.85, "steering_lock": 1.15,
		"steering_return": 1.5, "brake_front": 0.65, "final_drive": 1.2}
	var ui := game.configurator_ui as ConfiguratorUI
	for key in setup:
		ui._handling_rows[key].slider.value = setup[key] * 100
	var garage = game.garage_saves
	var build: Dictionary = garage.capture_active()
	var parsed: Dictionary = garage.parse_share_text(garage.to_share_text(build))
	for key in setup:
		check(is_equal_approx(parsed.tuning.handling[key], setup[key]), "Slider to shared build " + key)
	build.tuning.erase("handling")
	garage.apply_to_active(garage.parse_share_text(garage.to_share_text(build)))
	check(_stock_handling(sim), "Legacy builds restore stock handling")
	garage.apply_to_active(parsed)
	check(is_equal_approx(sim.get_vehicle_tuning().handling.rear_grip, 0.85), "Apply shared setup")
	check(sim.get_telemetry_dict().physics_hz == 2000, "Full rate in telemetry")
	game.apply_vehicle_custom_for(0, {"paint": [0.2, 0.3, 0.7, 1.0], "finish": 1})
	check(game._spawn_additional_vehicle(trailer.x, trailer.y), "Spawn trailer")
	check(_stock_handling(sim), "Additional vehicle keeps stock handling")
	if official:
		var hitch := {}
		var pin := {}
		for c in sim.get_coupler_infos():
			if c.actor_idx == 0 and c.is_hook:
				hitch = c
			if c.actor_idx == 1 and c.is_pin:
				pin = c
		if not hitch.is_empty() and not pin.is_empty():
			sim.move_active_vehicle(hitch.pos - pin.pos, 0)
			sim.toggle_coupler(0, hitch.coupler_idx)
		check(sim.get_coupler_infos().any(func(c): return c.locked_actor == 1), "Hitch locked")
	check(game._spawn_additional_vehicle(cargo.x, cargo.y), "Spawn cargo")
	check(sim.add_vehicle_tether(1, 0, 2, 0, -1.0, 1) > 0, "Cargo tied")
	sim.set_active_vehicle(0)
	sim.set_engine_running(false)
	var dummy: int = sim.spawn_dummy(0, 0, true)
	check(dummy > 0, "Driver seated")
	var positions := []
	for i in 3:
		positions.append(sim.get_vehicle_position_for(i))
	var tuning: Dictionary = sim.get_vehicle_tuning()
	var id: String = store.save_world("Тест / 1")
	check(not id.is_empty(), "Save slot " + store.last_error)
	if id.is_empty():
		quit(1)
		return
	var path: String = store._path(id)
	var bytes := FileAccess.get_file_as_bytes(path)
	check(store.slots().any(func(s): return s.id == id and s.title == "Тест / 1"), "Slot listed by name")
	game.winter_mode = false
	game.time_flow_enabled = false
	game.selected_terrain_idx = (game.selected_terrain_idx + 1) % game.TERRAIN_CATALOG.size()
	game._load_selected_terrain()
	game._load_initial_vehicle()
	var before: Vector3 = sim.get_vehicle_position()
	var altered := bytes.duplicate()
	altered[-1] ^= 1
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(altered)
	f.close()
	check(not await store.load_world(id) and sim.get_vehicle_count() == 1 and sim.get_vehicle_position() == before, "Corruption preserves live world")
	f = FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(bytes)
	f.close()
	var catalog := game.VEHICLE_CATALOG.duplicate()
	game.VEHICLE_CATALOG.clear()
	check(not await store.load_world(id) and sim.get_vehicle_count() == 1, "Missing content preserves live world")
	game.VEHICLE_CATALOG.assign(catalog)
	game._set_app_state(Main.AppState.MENU)
	store.menu_button.pressed.emit()
	check(store.is_open(), "Main menu opens worlds")
	store._confirm(id, "Тест / 1", false)
	var ask := game.active_modal
	ask.accept()
	var frames := 0
	while store.restoring and frames < 600:
		await process_frame
		frames += 1
	var ok: bool = not store.is_open() and not store.restoring and game.app_state == Main.AppState.PLAYING
	check(ok, "Load via confirmation " + store.last_error)
	if ok:
		check(game._current_terrain_id() == map_id and game.winter_mode and game.snow_depth_level == 1 and game.snowfall_level == 2, "Map and winter")
		check(game.time_flow_enabled and is_equal_approx(game.time_hours, 21.75), "Clock")
		check(sim.get_active_vehicle_index() == 0 and sim.get_vehicle_count() == 3 and game.vehicle_slots.size() == 3, "Active vehicle and visuals")
		for i in 3:
			check(positions[i].distance_to(sim.get_vehicle_position_for(i)) < 0.001, "Position %d" % i)
		check(sim.get_vehicle_tuning() == tuning and game.vehicle_slots[0].custom.finish == 1, "Tuning and paint")
		check(not sim.is_engine_running() and sim.is_parking_brake_on(), "Engine and parking brake")
		check(sim.get_dummy_states().size() == 1, "Driver restored")
		check(sim.get_active_tethers().size() == 1, "Tie restored")
		if official:
			check(sim.get_coupler_infos().any(func(c): return c.locked_actor == 1), "Hitch restored")
		sim.step_exact_substeps(100)
		check(sim.get_vehicle_position().is_finite(), "Physics resumes")
		game._set_app_state(Main.AppState.PAUSED)
		store.open(true)
		store._confirm(id, "Тест / 1", true)
		var remove := game.active_modal
		remove.accept()
		check(not FileAccess.file_exists(path), "Delete via confirmation")
		store.dialog.hide()
		# The sandbox cap excludes the additional slots reserved for AI traffic.
		for i in range(3, 10):
			game._pending_spawn_at_freecam = true
			game._pending_spawn_pos = positions[0] + Vector3(6 * i, 0, 0)
			check(game._spawn_additional_vehicle(cargo.x, cargo.y), "Add object %d" % (i + 1))
		check(game.player_vehicle_count() == 10 and not game._spawn_additional_vehicle(car.x, car.y), "Reject 11th player vehicle")
		var full_id: String = store.save_world("Full sandbox")
		check(not full_id.is_empty() and await store.load_world(full_id) and game.player_vehicle_count() == 10, "Round-trip ten objects")
		if not full_id.is_empty():
			DirAccess.remove_absolute(store._path(full_id))
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)
	game.queue_free()
	await process_frame
	print("World snapshot failures: ", failures)
	quit(1 if failures else 0)
