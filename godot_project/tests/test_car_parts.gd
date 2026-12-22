extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. Zones and exchangeable parts of the .truck: parser, live swaps, doors, wheels, liveries, saves.
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func _run() -> void:
	if OS.get_environment("RIXOF_TEST_PROFILE") != "1" or FileAccess.file_exists(Main.SETTINGS_CFG_PATH):
		push_error("Use an isolated, empty profile")
		quit(1)
		return
	var game: Main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	game.set_process(false)
	var sim := game.sim_node
	check(sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0])), "Load flat test pad")
	for i in game.VEHICLE_CATALOG.size():
		for j in game.VEHICLE_CATALOG[i].configs.size():
			if str(game.VEHICLE_CATALOG[i].configs[j].path).ends_with("kurogane_s13_street.truck"):
				game.selected_vehicle_idx = i
				game.selected_config_idx = j
	game._load_initial_vehicle()
	game._set_app_state(Main.AppState.PLAYING)
	sim.set_paused(false)
	sim.step_exact_substeps(1000)
	game._update_all_vehicle_visuals()
	var parts = game.car_parts
	var ui: ConfiguratorUI = game.configurator_ui

	var spec: Array = parts.parse(";rixof_slot a, Wing, Крыло\n;rixof_part a, none, , , -\n;rixof_part a, big, Big, Большое, w.mesh , wheel:r.mesh, tex:m=t.png\n;rixof_part zz, x, X, X, q.mesh\n;rixof_slot empty, E, E\n; comment")
	check(spec.size() == 1 and spec[0].parts.size() == 2 and spec[0].parts[1].meshes == ["w.mesh"] and spec[0].parts[1].wheel == "r.mesh" and spec[0].parts[1].tex == {"m": "t.png"}, "Slot lines are read, broken ones skipped")
	check(parts.chosen(spec[0], {}).id == "none" and parts.chosen(spec[0], {"parts": {"a": "gone"}}).id == "none" and parts.chosen(spec[0], {"parts": 5}).id == "none", "Unknown choices fall back to stock")

	var slot: Dictionary = game.vehicle_slots[0]
	var shown := func(stem: String) -> bool:
		for mi: MeshInstance3D in game.vehicle_slots[0].flex_instances:
			if mi.name == "Flex_kurogane_s13_" + stem:
				return mi.visible
		push_error("no mesh " + stem)
		return false
	for spec_: Dictionary in parts.slots_of(0):
		for p: Dictionary in spec_.parts:
			for m: String in p.meshes:
				if not slot.flex_instances.any(func(mi: MeshInstance3D) -> bool: return mi.get_meta("mesh_stem") == m.get_basename()):
					check(false, "Missing mesh %s of %s/%s" % [m, spec_.id, p.id])
			for f: String in p.tex.values():
				check(ResourceLoader.exists(str(slot.entry.tex_dir).path_join(f)), "Livery file %s" % f)
	check(shown.call("hood__primary") and not shown.call("hood_race__primary") and not shown.call("spoiler_gt__carbon"), "Stock car shows stock parts only")

	game.open_configurator()
	ui.select_tab(5)
	check(ui._tab_buttons[5].visible and ui._styling_box.is_visible_in_tree(), "STYLING tab opens")
	check(not ui._all_parts.has("Flex_kurogane_s13_hood_race__primary"), "Remove list has no parts that are not fitted")
	(ui.find_child("Slot_hood", true, false) as Button).pressed.emit()
	(ui.find_child("Part_hood_race", true, false) as Button).pressed.emit()
	game._update_all_vehicle_visuals()
	check(shown.call("hood_race__primary") and not shown.call("hood__primary"), "Hood is swapped on the live car")
	ui.fit_part("spoiler", "gt")
	check(shown.call("spoiler_gt__carbon") and shown.call("hood_race__primary"), "Second slot keeps the first")

	# Fitted panels open with their zone.
	var tip := func(stem: String) -> float:
		game._update_all_vehicle_visuals()
		for mi: MeshInstance3D in game.vehicle_slots[0].flex_instances:
			if mi.name == "Flex_kurogane_s13_" + stem:
				var box: AABB = mi.global_transform * mi.mesh.get_aabb()
				return box.end.y
		return 0.0
	var y0: float = tip.call("spoiler_gt__carbon")
	sim.toggle_command_pair(7, 8)
	sim.step_exact_substeps(6000)
	var y1: float = tip.call("spoiler_gt__carbon")
	check(y1 > y0 + 0.15, "Spoiler rises with the boot lid (%.2f m)" % (y1 - y0))
	sim.toggle_command_pair(7, 8)
	sim.step_exact_substeps(6000)

	var rim: MeshInstance3D = slot.rim_instances[0]
	var stock_mesh := rim.mesh
	ui.fit_part("wheels", "mesh")
	check(rim.mesh != stock_mesh and slot.rim_instances[3].mesh == rim.mesh, "Wheels change on every hub")
	var size: Vector3 = rim.mesh.get_aabb().size
	check(absf(size.y - 0.479) < 0.01 and size.x < 0.23, "New wheel fits the tyre")
	ui._set_rim_color(Color(0.7, 0.1, 0.1, 1))
	check((rim.material_override as ShaderMaterial).get_shader_parameter("paint_tint") == Color(0.7, 0.1, 0.1, 1), "Rim colour is applied")

	var paint: ShaderMaterial = slot.mats["kurogane_s13_primary"]
	var stock_tex = paint.get_shader_parameter("albedo_tex")
	ui.fit_part("livery", "sakura")
	check(paint.get_shader_parameter("albedo_tex") != stock_tex and paint.get_shader_parameter("paint_by_alpha") == 1.0, "Livery is applied")

	# Garage build: everything returns, also after a rebuild of the vehicle.
	var build: Dictionary = JSON.parse_string(JSON.stringify(game.garage_saves.capture_active()))
	ui.find_child("BtnStockParts", true, false).pressed.emit()
	check(shown.call("hood__primary") and not shown.call("spoiler_gt__carbon") and paint.get_shader_parameter("albedo_tex") == stock_tex, "Back to stock")
	check(game._replace_active_vehicle(game.selected_vehicle_idx, game.selected_config_idx), "Vehicle respawns")
	check(shown.call("hood__primary"), "Fresh vehicle is stock")
	game.garage_saves.apply_to_active(build)
	slot = game.vehicle_slots[0]
	check(shown.call("hood_race__primary") and shown.call("spoiler_gt__carbon") and str(slot.fitted_wheel) == "kurogane_s13_wheel_mesh.mesh"
		and slot.mats["kurogane_s13_primary"].get_shader_parameter("albedo_tex").resource_path.contains("sakura"), "Saved build restores parts, wheels and livery")
	game.apply_vehicle_custom_for(0, {"parts": {"hood": "nonsense", "wheels": 7}, "rim_color": ["x", 1, 2, 3]})
	check(shown.call("hood__primary"), "Broken data from the network is harmless")

	# The drift version leaves the factory with its own kit.
	for j in game.VEHICLE_CATALOG[game.selected_vehicle_idx].configs.size():
		if str(game.VEHICLE_CATALOG[game.selected_vehicle_idx].configs[j].path).ends_with("s13_drift.truck"):
			game._replace_active_vehicle(game.selected_vehicle_idx, j)
	check(shown.call("spoiler_mid__primary") and shown.call("front_bumper_aero__primary") and not shown.call("front_bumper__primary"), "Drift version comes with its kit")
	game.apply_vehicle_custom_for(0, {"parts": {"spoiler": "none"}})
	check(not shown.call("spoiler_mid__primary") and shown.call("front_bumper_aero__primary"), "Factory parts can be removed")

	# A vehicle without the lines has no tab.
	for i in game.VEHICLE_CATALOG.size():
		if str(game.VEHICLE_CATALOG[i].configs[0].path).contains("kurogane_k250"):
			game._replace_active_vehicle(i, 0)
	game.open_configurator()
	check(not ui._tab_buttons[5].visible and ui.active_tab != 5, "Vehicles without slots have no STYLING tab")
	quit(1 if failures else 0)
