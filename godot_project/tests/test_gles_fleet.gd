extends SceneTree

var failures := 0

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
	game._set_app_state(Main.AppState.PAUSED)
	check(RenderingServer.get_current_rendering_method() == "gl_compatibility", "OpenGL compatibility renderer")
	var mods := []
	for path in OS.get_cmdline_user_args():
		var id := "test_fleet_" + str(mods.size())
		var result := ModImporter.new().import_zip_with_options(path, game.sim_node, {"target_mod_id": id})
		check(result.get("ok", false), "Import " + path.get_file())
		if result.get("ok", false):
			mods.append(id)
	if not mods.is_empty():
		game._discover_catalogs()
	var fleet := []
	for filename in ["kurogane_s86_gt.truck", "sever107tow.truck", "sever107.truck"]:
		var idx := find_vehicle(game, filename)
		if idx.x >= 0:
			fleet.append(idx)
	if fleet.is_empty():
		fleet.append(Vector2i.ZERO)
	for id in mods:
		var found := false
		for i in game.VEHICLE_CATALOG.size():
			var configs: Array = game.VEHICLE_CATALOG[i].configs
			if not configs.is_empty() and str(configs[0].get("dir", "")).ends_with(id):
				fleet.append(Vector2i(i, 0))
				found = true
				break
		check(found, "Catalog " + id)
	game.selected_vehicle_idx = fleet[0].x
	game.selected_config_idx = fleet[0].y
	game._load_initial_vehicle()
	await process_frame
	await process_frame
	var baseline := count_meshes(game)
	for cycle in 2:
		for i in range(1, 10):
			var idx: Vector2i = fleet[i % fleet.size()]
			check(game._spawn_additional_vehicle(idx.x, idx.y), "Spawn %d" % i)
		await process_frame
		await process_frame
		check(count_meshes(game) >= 256, "Detailed fleet")
		for i in game.vehicle_slots.size():
			var slot: Dictionary = game.vehicle_slots[i]
			var info := game.vehicle_paint_info(i)
			var path := str(slot.entry.path).get_file().to_lower()
			if "etk" in path or "boxdodge" in path:
				check(info.mode != "none", "Mod paint available " + path)
			if info.mode == "none":
				continue
			game.apply_vehicle_custom_for(i, {"paint": [0.86, 0.12, 0.14, 1.0], "finish": 0})
			if info.mode == "mask":
				for mat in slot.mask_paint.mats:
					check(mat.get_shader_parameter("mask_paint") == Color(0.86, 0.12, 0.14, 1.0), "Mask tint " + path)
		for i in 4:
			var idx: Vector2i = fleet[i % fleet.size()]
			check(game._replace_active_vehicle(idx.x, idx.y), "Replace %d" % i)
			await process_frame
		for i in range(9, 0, -1):
			game.sim_node.set_active_vehicle(i)
			check(game._remove_active_vehicle(), "Remove %d" % i)
		await process_frame
		await process_frame
		check(count_meshes(game) == baseline, "No leftover meshes after cycle %d" % cycle)
	check(not "instance uniform" in game.flex_std_shader.code and not "instance uniform" in game.flex_std_low.code, "No per-instance blocks on GLES")
	for id in mods:
		ModImporter.delete_installed_mod(id)
	game.queue_free()
	await process_frame
	quit(1 if failures else 0)


func count_meshes(game: Main) -> int:
	var n := game.vehicles_root.find_children("*", "MeshInstance3D", true, false).size()
	print("Vehicles ", game.vehicle_slots.size(), " meshes ", n, " buffer bytes ", RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_BUFFER_MEM_USED))
	return n
