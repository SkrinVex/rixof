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
	Loc.set_lang("ru")
	game.language_code = "ru"
	Loc.apply_tree(game)
	game.winter_mode = true
	game.snow_depth_level = 2
	game._load_selected_terrain()
	game._load_initial_vehicle()
	game._set_app_state(Main.AppState.PLAYING)
	var store = game.world_saves
	var sim := game.sim_node
	var visual := DisplayServer.get_name() != "headless"
	var folder := OS.get_environment("D")
	var original: Array = store.slots()
	if original.any(func(rec): return rec.id in [store.QUICK, store.AUTO]):
		push_error("Run the exchange test with an isolated user directory")
		quit(1)
		return
	sim.set_physics_detail(1)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	sim.set_throttle(0.8)
	for i in 70:
		sim.step_simulation(1.0 / 30)
	game._update_all_vehicle_visuals()
	if visual:
		await process_frame
		await RenderingServer.frame_post_draw
	var snow := sim.capture_snow()
	check(snow.size() > 8 and sim.validate_snow(snow), "Snapshot contains packing")
	check(not sim.validate_snow(snow.slice(0, snow.size() - 1)), "Truncated snow rejected")
	var key := InputEventKey.new()
	key.keycode = KEY_F8
	key.pressed = true
	game._input(key)
	check(store.inspect_world(store.QUICK).ok, "F8 creates a quick slot")
	var id: String = store.save_world("Зимняя смена")
	check(not id.is_empty(), "Manual slot")
	var before := FileAccess.get_file_as_bytes(store._path(id))
	store.autosave()
	check(store.inspect_world(store.AUTO).ok and before == FileAccess.get_file_as_bytes(store._path(id)), "Autosave has its own slot")
	game._set_app_state(Main.AppState.PAUSED)
	var clone: String = store.rename_world(id, "Запасная копия", true)
	check(not clone.is_empty() and clone != id, "Duplicate")
	check(store.rename_world(clone, "Дорога") == clone, "Rename")
	check(store.save_world("Тестовая площадка", id) == id and before != FileAccess.get_file_as_bytes(store._path(id)), "Overwrite in place")
	var path := "user://exchange.rixworld"
	check(store.export_file(clone, path), "Export .rixworld")
	var shared: String = store.import_file(path)
	check(not shared.is_empty() and shared != clone and store.inspect_world(shared).save.title == "Дорога", "Import creates a separate slot")
	var broken := FileAccess.get_file_as_bytes(path)
	broken[-5] ^= 1
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(broken)
	f.close()
	check(store.import_file(path).is_empty(), "Damaged exchange rejected")
	var save: Dictionary = store.inspect_world(shared).save
	var header: Dictionary = save.duplicate(true)
	for k in ["preview", "snow_data", "snow_raw", "preview_bytes", "snow_bytes", "physics", "camera", "map", "traffic"]:
		header.erase(k)
	header.format = 1
	header.vehicles[0].erase("package")
	var text := JSON.stringify(header).to_utf8_buffer()
	f = FileAccess.open(path, FileAccess.WRITE)
	f.store_32(text.size())
	f.store_buffer(text)
	f.store_buffer(store._digest(text, save.physics))
	f.store_buffer(save.physics)
	f.close()
	var legacy: String = store.import_file(path)
	check(not legacy.is_empty() and store.inspect_world(legacy).ok, "Original v1 header and physics supported")
	DirAccess.remove_absolute(path)
	var foreign: Dictionary = save.duplicate(true)
	foreign.vehicles[0].package = {"id": "zip_01", "name": "Custom loader", "archive": "loader.zip", "source": "zip", "version": "2", "sha256": "a".repeat(64)}
	foreign.map = {"id": "hub_42", "name": "Custom quarry", "source": "modhub", "hub_id": "42", "version": "3", "sha256": "b".repeat(64)}
	var missing: String = store._write(foreign)
	var report: Dictionary = store.inspect_world(missing)
	check(not report.ok and "loader.zip" in report.report and "Custom quarry" in report.report and "Mod Hub" in report.report, "Report lists every missing ZIP and Hub map")
	var content = store.Content.new(game)
	var pack: Dictionary = foreign.vehicles[0].package
	var local := pack.duplicate()
	local.id = "zip_02"
	check(content._match(pack, local) == "ok", "Renaming a ZIP does not break lookup")
	local.id = pack.id
	local.sha256 = "c".repeat(64)
	check(content._match(pack, local) == "changed", "Same name but different archive is not accepted")
	# Model a second player with a renamed ZIP and a different installation directory.
	var config: Dictionary = foreign.vehicles[0].duplicate(true)
	var file_name: String = config.path.get_file()
	var local_dir := "user://renamed_zip_fixture"
	var local_path := local_dir.path_join(file_name)
	DirAccess.make_dir_recursive_absolute(local_dir)
	var bytes := FileAccess.get_file_as_bytes(config.path)
	f = FileAccess.open(local_path, FileAccess.WRITE)
	f.store_buffer(bytes)
	f.close()
	config.path = "user://author/" + file_name
	content.installed[local_dir] = {"id": "zip_02", "source": "manual", "name": "Moved", "archive": "renamed.zip", "sha256": pack.sha256}
	game.VEHICLE_CATALOG.append({"id": "zip_02", "label": "Moved", "dir": local_dir,
		"is_user_mod": true, "configs": [{"path": local_path}]})
	var moved: Dictionary = content.resolve(config)
	check(moved.state == "ok" and moved.path == local_path, "Resolve same ZIP under a different local path")
	f = FileAccess.open(local_path, FileAccess.WRITE)
	f.store_string("changed")
	f.close()
	check(content.resolve(config).state == "changed", "Detect modified config despite archived digest")
	game.VEHICLE_CATALOG.pop_back()
	DirAccess.remove_absolute(local_path)
	DirAccess.remove_absolute(local_dir)
	store.open(true)
	await process_frame
	await process_frame
	print("World dialog ", store.dialog.panel.size, " position ", store.dialog.panel.global_position, " rows ", store.rows.size, " scroll ", store.rows.get_parent().size)
	check(store.dialog.panel.size.y >= 350 and store.dialog.panel.global_position.y + store.dialog.panel.size.y <= root.get_visible_rect().size.y, "World list fits viewport")
	store._confirm(missing, "Чужой мир", false)
	var ask := game.active_modal
	check(ask.get_ok_button().disabled, "Incomplete world cannot replace the scene")
	if visual:
		check(save.preview.size() == store.PREVIEW_BYTES, "Preview stored")
		await process_frame
		await RenderingServer.frame_post_draw
		if folder != "":
			root.get_texture().get_image().save_png(folder + "/missing.png")
	ask.hide()
	if visual:
		await process_frame
		await RenderingServer.frame_post_draw
		if folder != "":
			root.get_texture().get_image().save_png(folder + "/worlds.png")
	store.dialog.hide()
	sim.set_snow_depth(0.0)
	check(await store.load_world(shared), "Load imported world")
	check(sim.capture_snow() == snow, "Snow packing restored byte-for-byte")
	game._set_app_state(Main.AppState.PAUSED)
	await store.quick_load()
	check(game.app_state == Main.AppState.PLAYING and sim.capture_snow() == snow, "Quick load restores world")
	for slot in [id, clone, shared, legacy, missing, store.QUICK, store.AUTO]:
		if not slot.is_empty():
			DirAccess.remove_absolute(store._path(slot))
	game.queue_free()
	await process_frame
	print("Exchange failures ", failures)
	quit(1 if failures else 0)
