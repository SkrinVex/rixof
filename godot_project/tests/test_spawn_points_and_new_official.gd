extends SceneTree

# Verifies:
# 1. BeamNG-style 2-step Map Selector (Step 1 Maps -> Step 2 Spawn Points -> Set Default -> Load & Drive)
# 2. All 6 official maps define >= 4 valid spawn_points with existing preview files
# 3. ModImporter .terrn2 custom directives (;rixof_spawn, ;rixof_spawn_ru, ;rixof_spawn_default)
# 4. New official vehicles VLT 2109 (3 configs) & Z-130 Flatbed load cleanly, settle at 2000Hz, and wipe > 70% of windscreen

var _passed := 0
var _failed := 0

func check(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
		print("  [PASS] " + msg)
	else:
		_failed += 1
		printerr("  [FAIL] " + msg)

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	print("=== Rixof Spawn Points + VLT 2109 + Z-130 Verification Suite ===")
	var packed: PackedScene = load("res://scenes/Main.tscn")
	var main: Node = packed.instantiate()
	root.add_child(main)
	for _i in range(6):
		await process_frame
	if main.boot_splash != null:
		main.boot_splash.queue_free()
	if main.hardware_notice != null:
		main.hardware_notice.queue_free()

	# 1. Verify all 6 official maps expose >= 4 spawn points with real preview images
	check(main.TERRAIN_CATALOG.size() >= 6, "At least 6 official terrains discovered (%d)" % main.TERRAIN_CATALOG.size())
	for t in main.TERRAIN_CATALOG:
		var tid := str(t.get("id", ""))
		var sps: Array = t.get("spawn_points", [])
		check(sps.size() >= 4, "Map '%s' has >= 4 spawn points (found %d)" % [tid, sps.size()])
		var all_have_prev := true
		for sp in sps:
			var p := str(sp.get("preview", ""))
			if p.is_empty() or not (FileAccess.file_exists(p) or ResourceLoader.exists(p)):
				all_have_prev = false
		check(all_have_prev, "Map '%s' spawn points all resolve valid preview images" % tid)

	# 2. Verify 2-step Map Selector UI transitions & persistent default spawn
	main._set_app_state(Main.AppState.MAP_SELECT)
	check(not main.map_showing_spawns, "Opening MAP_SELECT starts on Step 1 (Map Grid)")
	check(main.map_card_panels.size() == main.TERRAIN_CATALOG.size(), "Step 1 renders all map cards (%d)" % main.map_card_panels.size())
	main._garage_ui._on_map_card_selected(0) # Proving Grounds
	check(main.map_showing_spawns, "Clicking a map card opens Step 2 (Spawn Points)")
	check(main.map_spawn_card_panels.size() == 5, "Step 2 renders all 5 Proving Grounds spawn cards")
	main._garage_ui._on_spawn_card_selected(1) # jump_ramps
	main._garage_ui._on_map_set_default_spawn()
	check(str(main.map_default_spawns.get("rixof_proving_grounds", "")) == "jump_ramps", "Set Default persists 'jump_ramps' for rixof_proving_grounds")
	check(main._get_default_spawn_idx(main.TERRAIN_CATALOG[0]) == 1, "_get_default_spawn_idx resolves saved user default (1)")
	# Restore default back to main_pad so we don't leave test state behind
	main._garage_ui._on_spawn_card_selected(0)
	main._garage_ui._on_map_set_default_spawn()
	# Spawn at jump_ramps via Load & Drive!
	main._garage_ui._on_spawn_card_selected(1)
	await main._load_map_and_play()
	var sp_pos: Vector3 = main.sim_node.get_vehicle_position()
	check(sp_pos.distance_to(Vector3(428.0, 0.45, 455.0)) < 2.5, "Load & Drive placed vehicle at 'jump_ramps' (%.1f, %.2f, %.1f)" % [sp_pos.x, sp_pos.y, sp_pos.z])
	check(main.selected_spawn_id == "jump_ramps", "selected_spawn_id tracks active spawn ('jump_ramps')")
	# Verify Back in Step 2 returns to Step 1 (not main menu!)
	main._set_app_state(Main.AppState.MAP_SELECT)
	main._garage_ui._on_map_card_selected(1)
	check(main.map_showing_spawns, "Entered Caldera Island Step 2")
	main.btn_map_back.emit_signal("pressed")
	check(not main.map_showing_spawns and main.app_state == Main.AppState.MAP_SELECT, "Back from Step 2 returns cleanly to Step 1 Map Grid")

	# 3. Verify ModImporter .terrn2 ;rixof_spawn directives end-to-end
	var tmp_zip := "/tmp/test_rixof_spawn_map.zip"
	var zp := ZIPPacker.new()
	if zp.open(tmp_zip) == OK:
		zp.start_file("test_spawns.terrn2")
		zp.write_file((
			"[General]\nName=Directive Test Map\nGeometryConfig=test.otc\nStartPosition=100, 5, 100\nGravity=-9.81\n" +
			";rixof_spawn harbour | 120 6 140 | 45 | Harbour Dock | spawn_harbour.png | Coastal dock\n" +
			";rixof_spawn_ru harbour | Порт | Прибрежный причал\n" +
			";rixof_spawn hill | 320 22 280 | -90 | Hilltop | | Scenic ridge\n" +
			";rixof_spawn_ru hill | Вершина | Смотровая точка\n" +
			";rixof_spawn_default hill\n"
		).to_utf8_buffer())
		zp.close_file()
		zp.start_file("test.otc")
		zp.write_file("WorldSizeX=512\nWorldSizeZ=512\nWorldSizeY=64\n".to_utf8_buffer())
		zp.close_file()
		var tiny_img := Image.create(8, 8, false, Image.FORMAT_RGB8)
		tiny_img.fill(Color(0.2, 0.4, 0.7))
		zp.start_file("spawn_harbour.png")
		zp.write_file(tiny_img.save_png_to_buffer())
		zp.close_file()
		zp.close()
	var imp = load("res://scripts/ModImporter.gd").new()
	var imp_res: Dictionary = imp.import_zip(tmp_zip, main.sim_node)
	check(bool(imp_res.get("ok", false)), "ModImporter imported .terrn2 map with ;rixof_spawn directives")
	if bool(imp_res.get("ok", false)):
		var man_path := str(imp_res.get("dir", "")).path_join("terrain.json")
		var man: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(man_path))
		var msps: Array = man.get("spawn_points", [])
		check(msps.size() == 2, "Parsed 2 ;rixof_spawn entries into terrain.json (found %d)" % msps.size())
		if msps.size() == 2:
			check(str(msps[0].get("id")) == "harbour" and str(msps[0].get("name_ru")) == "Порт" and absf(float(msps[0].get("yaw", 0.0)) - 45.0) < 0.01,
				"First ;rixof_spawn parsed id, yaw=45, RU localization")
			check(FileAccess.file_exists(str(imp_res.get("dir", "")).path_join("spawn_harbour.png")),
				"Extracted custom spawn_harbour.png preview image from .terrn2 ZIP")
			check(bool(msps[1].get("default", false)) and not bool(msps[0].get("default", false)),
				";rixof_spawn_default correctly marked 'hill' as default")
		ModImporter.delete_installed_mod(str(imp_res.get("id", "")))
	DirAccess.remove_absolute(tmp_zip)

	# 4. Verify official VLT 2109 (3 configs) & Z-130 Flatbed physics + wipers
	var v_idx := -1; var z_idx := -1
	for vi in range(main.VEHICLE_CATALOG.size()):
		var vid := str(main.VEHICLE_CATALOG[vi].get("id", ""))
		if vid == "vlt_2109": v_idx = vi
		elif vid == "z130": z_idx = vi
	check(v_idx >= 0, "Official VLT 2109 registered in VEHICLE_CATALOG (idx=%d)" % v_idx)
	check(z_idx >= 0, "Official Z-130 Flatbed registered in VEHICLE_CATALOG (idx=%d)" % z_idx)

	if v_idx >= 0:
		var v_cfgs: Array = main.VEHICLE_CATALOG[v_idx].get("configs", [])
		check(v_cfgs.size() == 3, "VLT 2109 exposes 3 configs (Classic, Street, Tow)")
		for ci in range(v_cfgs.size()):
			var ok_v: bool = main._replace_active_vehicle(v_idx, ci)
			main.sim_node.step_exact_substeps(400)
			var td: Dictionary = main.sim_node.get_telemetry_dict()
			check(ok_v and int(td.get("broken_beams", 1)) == 0, "VLT 2109 config %d settles cleanly (broken=%d)" % [ci, int(td.get("broken_beams", -1))])
		var wi_v: Dictionary = main.sim_node.get_windscreen_info_for(0)
		check(float(wi_v.get("coverage", 0.0)) >= 0.70, "VLT 2109 wipers clear >= 70%% of windscreen (%.1f%%)" % (float(wi_v.get("coverage", 0.0)) * 100.0))
		var rw_v: Dictionary = wi_v.get("rear", {})
		check(not rw_v.is_empty() and (rw_v.get("wipers", []) as Array).size() == 1, "VLT 2109 configures 1 rear windscreen wiper")
		check(float(rw_v.get("coverage", 0.0)) >= 0.35, "VLT 2109 rear wiper covers >= 35%% of rear glass (%.1f%%)" % (float(rw_v.get("coverage", 0.0)) * 100.0))
		check(main.sim_node.get_rear_wiper_poses_for(0).size() >= 10, "VLT 2109 exposes live 3D rear wiper poses")
		var rimg_v: Image = main.sim_node.get_rear_windscreen_image_for(0)
		check(rimg_v != null and rimg_v.get_width() > 0, "VLT 2109 exposes rear windscreen rain/mud map (%dx%d)" % [rimg_v.get_width() if rimg_v != null else 0, rimg_v.get_height() if rimg_v != null else 0])

	# 5. Verify Kurogane S86 rear wiper
	var ok_s86: bool = main._replace_active_vehicle(0, 0)
	main.sim_node.step_exact_substeps(200)
	var wi_s86: Dictionary = main.sim_node.get_windscreen_info_for(0)
	var rw_s86: Dictionary = wi_s86.get("rear", {})
	check(ok_s86 and not rw_s86.is_empty() and (rw_s86.get("wipers", []) as Array).size() == 1, "Kurogane S86 configures 1 rear windscreen wiper")
	check(float(rw_s86.get("coverage", 0.0)) >= 0.35, "Kurogane S86 rear wiper covers >= 35%% of rear glass (%.1f%%)" % (float(rw_s86.get("coverage", 0.0)) * 100.0))
	check(main.sim_node.get_rear_wiper_poses_for(0).size() >= 10, "Kurogane S86 exposes live 3D rear wiper poses")

	if z_idx >= 0:
		var ok_z: bool = main._replace_active_vehicle(z_idx, 0)
		main.sim_node.step_exact_substeps(400)
		var td_z: Dictionary = main.sim_node.get_telemetry_dict()
		check(ok_z and int(td_z.get("broken_beams", 1)) == 0, "Z-130 Flatbed settles cleanly at 2000Hz (broken=%d)" % int(td_z.get("broken_beams", -1)))
		var wi_z: Dictionary = main.sim_node.get_windscreen_info_for(0)
		check(float(wi_z.get("coverage", 0.0)) >= 0.72, "Z-130 Flatbed wipers clear >= 72%% of windscreen (%.1f%%)" % (float(wi_z.get("coverage", 0.0)) * 100.0))
		check((wi_z.get("wipers", []) as Array).size() == 2, "Z-130 Flatbed has 2 active parallel wipers")
		# 6-wheel independent per-wheel tyre pressure control
		main.sim_node.set_tyre_pressure(68.0)
		main.sim_node.set_wheel_tyre_pressure(3, 28.0)
		main.sim_node.set_wheel_tyre_pressure(5, 41.0)
		var wp_info: Array = main.sim_node.get_wheel_pressure_info()
		check(wp_info.size() == 6, "Z-130 get_wheel_pressure_info() exposes all 6 wheels (found %d)" % wp_info.size())
		if wp_info.size() == 6:
			check(absf(float(wp_info[2].get("psi", 0.0)) - 68.0) < 0.2 and absf(float(wp_info[3].get("psi", 0.0)) - 28.0) < 0.2 and absf(float(wp_info[5].get("psi", 0.0)) - 41.0) < 0.2,
				"Z-130 independent per-wheel pressure keeps wheel 2=68 PSI while wheel 3=28 PSI and wheel 5=41 PSI")
		var w_states: Array = main.sim_node.get_wheel_states()
		check(w_states.size() == 6 and (w_states[0] as Dictionary).has("lateral"), "Z-130 get_wheel_states() exposes lateral offset for 6-wheel dual-rear HUD layout")

	print("\n=== RESULT: %d PASSED, %d FAILED ===" % [_passed, _failed])
	quit(0 if _failed == 0 else 1)
