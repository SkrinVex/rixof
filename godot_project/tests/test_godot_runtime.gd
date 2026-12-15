extends SceneTree

var passed: int = 0
var failed: int = 0

func check(cond: bool, msg: String) -> void:
	if cond:
		passed += 1
		print("  [PASS] ", msg)
	else:
		failed += 1
		printerr("  [FAIL] ", msg)

func _step(sim: Node, sec: float, dt: float = 1.0 / 60.0) -> void:
	var n := int(round(sec / dt))
	for _i in range(n):
		sim.step_simulation(dt)

func _wait(n: int) -> void:
	for _i in range(n):
		await process_frame

func _initialize() -> void:
	call_deferred("_run_all")

func _check_vehicle_graphics(main: Node) -> void:
	var slot: Dictionary = main.vehicle_slots[0]
	var body: ShaderMaterial = slot.mats["kurogane_s86_primary"]
	var glass: ShaderMaterial = slot.mats["kurogane_s86_windows_glass"]
	var lens: ShaderMaterial = slot.mats["kurogane_s86_headlight_lens"]
	var albedo: Texture2D = body.get_shader_parameter("albedo_tex")
	var damage: Texture2D = glass.get_shader_parameter("damage_tex")
	var panel: MeshInstance3D = slot.flex_instances[0]
	var trim: StandardMaterial3D = slot.mats.kurogane_s86_interiorplastic
	var rims: Array = slot.rim_instances
	var reference: Mesh = main.sim_node.get_wheel_rim_infos_for(0)[0].static_mesh
	check(rims.size() == 4 and rims.all(func(r): return r.mesh == rims[0].mesh)
		and rims[0].mesh.surface_get_arrays(0)[Mesh.ARRAY_INDEX] == reference.surface_get_arrays(0)[Mesh.ARRAY_INDEX],
		"Rims share one mesh and preserve full-resolution indices")
	check(panel.extra_cull_margin < 0.1 and panel.custom_aabb.has_volume()
		and rims.all(func(r): return r.extra_cull_margin < 0.1), "Live panel bounds and tight rim culling")
	var old_camera: int = main.camera_mode
	var old_preset: int = main.gfx_preset
	main.camera_mode = main.View.ORBIT
	for preset in [2, 3, 1, 0, 2]:
		panel.visible = false
		main._apply_graphics_preset(preset)
		var low := int(preset) <= 1
		check(trim.specular_mode == (BaseMaterial3D.SPECULAR_DISABLED if low else BaseMaterial3D.SPECULAR_SCHLICK_GGX)
			and trim.texture_filter == (BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS if low else BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC)
			and is_equal_approx(rims[0].lod_bias, 0.30 if preset == 0 else (0.50 if low else 1.0)),
			"Preset %d applies and restores matte trim and wheel LOD" % preset)
		check(glass.render_priority == 0 and lens.render_priority == 0
			and (body.render_priority < trim.render_priority if low else body.render_priority == 0 and trim.render_priority == 0),
			"Preset %d keeps glass order and prioritizes opaque panels on low" % preset)
		check(panel.visible and panel.mesh != null, "Preset %d restores a stale hidden body panel" % preset)
		check(body.shader == (main.flex_std_low if low else main.flex_std_shader)
			and glass.shader == (main.flex_panes_low if low else main.flex_glass_shader)
			and lens.shader == (main.flex_glass_low if low else main.flex_glass_shader),
			"Preset %d selects paint, paired windows and two-sided lens shaders" % preset)
		check(albedo != null and damage != null and body.get_shader_parameter("albedo_tex") == albedo
			and glass.get_shader_parameter("damage_tex") == damage, "Preset %d keeps paint and damage textures" % preset)
	main.apply_vehicle_custom_for(0, {"hidden_parts": [str(panel.name)]})
	main.set_xray_mode(2)
	main._apply_graphics_preset(1)
	check(slot.flex_instances.all(func(mi): return not mi.visible), "Low preset respects skeleton-only mode")
	main.set_xray_mode(0)
	check(not panel.visible, "Exiting skeleton mode preserves configurator selection")
	main.apply_vehicle_custom_for(0, {"hidden_parts": []})
	panel.set_meta("ror_shred_hidden", true)
	main._apply_graphics_preset(0)
	check(not panel.visible, "Preset change preserves shredded part visibility")
	panel.remove_meta("ror_shred_hidden")
	main.camera_mode = main.View.COCKPIT
	main._update_vehicle_lod_visibility()
	check(trim.render_priority < body.render_priority, "Cockpit renders dashboard before exterior")
	check(panel.visible and main._active_videocams.is_empty() and main.dash_viewport.render_target_update_mode == SubViewport.UPDATE_DISABLED,
		"S86 cockpit without renderdash or mirrors skips all auxiliary viewports")
	check(main._uses_dashboard_texture(slot.mats["renderdash"]) and not main._uses_dashboard_texture(body),
		"Dashboard detection uses the bound texture")
	slot.has_dashboard = true
	main._update_vehicle_lod_visibility()
	check(main.dash_viewport.render_target_update_mode == SubViewport.UPDATE_ALWAYS, "Cockpit with renderdash keeps gauges live")
	slot.has_dashboard = false
	main.camera_mode = old_camera
	main._apply_graphics_preset(old_preset)

func _check_dynamic_resolution(main: Node) -> void:
	var target: int = main.dynamic_target_fps
	var limit: int = main.frame_limit
	var old_scale: int = main.render_scale_idx
	main.render_scale_idx = 0
	main._reset_dynamic_resolution()
	main.frame_limit = 60
	main.dynamic_target_fps = 0
	for i in 40: main._sample_dynamic_resolution(0.1, 57.0)
	check(is_equal_approx(root.scaling_3d_scale, 0.5), "Disabled adaptive scale stays fixed")
	main.dynamic_target_fps = 30
	main._sample_dynamic_resolution(1.0, 1000.0)
	for i in 30: main._sample_dynamic_resolution(0.1, 0.0)
	check(is_equal_approx(root.scaling_3d_scale, 0.5), "No resize on a hitch or missing GPU timing")
	for i in 15: main._sample_dynamic_resolution(0.1, 57.0)
	check(is_equal_approx(root.scaling_3d_scale, 0.45), "Sustained overload lowers 3D scale by one step")
	for i in 80: main._sample_dynamic_resolution(0.1, 57.0)
	check(is_equal_approx(root.scaling_3d_scale, 0.40), "Very low never goes below 40 percent")
	for i in 80: main._sample_dynamic_resolution(0.1, 29.0)
	check(is_equal_approx(root.scaling_3d_scale, 0.40), "Hysteresis avoids repeated render buffer changes")
	for i in 100: main._sample_dynamic_resolution(0.1, 13.0)
	check(is_equal_approx(root.scaling_3d_scale, 0.50), "Sustained GPU headroom restores user scale")
	main.dynamic_target_fps = 60
	main.frame_limit = 30
	for i in 60: main._sample_dynamic_resolution(0.1, 25.0)
	check(is_equal_approx(root.scaling_3d_scale, 0.50), "Adaptive target respects FPS cap")
	main.frame_limit = 60
	main.render_scale_idx = 4
	main._reset_dynamic_resolution()
	for i in 90: main._sample_dynamic_resolution(0.1, 25.0)
	check(is_equal_approx(root.scaling_3d_scale, 0.80), "60 FPS target limits drop to 20 percentage points")
	main.render_scale_idx = old_scale
	main.dynamic_target_fps = target
	main.frame_limit = limit
	main._reset_dynamic_resolution()

func _run_all() -> void:
	print("=== Rixof Headless Runtime Integration Suite ===")
	var scene := load("res://scenes/Main.tscn") as PackedScene
	check(scene != null, "Loaded Main.tscn")
	var main := scene.instantiate()
	root.add_child(main)
	await _wait(12)

	main._set_app_state(main.AppState.PLAYING)
	await _wait(6)
	var sim: Node = main.sim_node
	check(sim != null, "RoRSimulationNode GDExtension instantiated cleanly")

	# -------------------------------------------------------------------------
	# SUITE 1: Default Asset Catalog
	# -------------------------------------------------------------------------
	print("\n--- SUITE 1: Asset Catalog ---")
	# K-250 body meshes are licensed for official builds only (private assets repo); public checkouts ship without them.
	var k250_present := FileAccess.file_exists("res://assets/vehicles/kurogane_k250/meshes/kurogane_k250_body_paint.rormesh")
	check(main.VEHICLE_CATALOG.size() == (2 if k250_present else 1), "Default vehicle catalog count == %d (found %d)" % [2 if k250_present else 1, main.VEHICLE_CATALOG.size()])
	check(main.TERRAIN_CATALOG.size() == 1, "Default terrain catalog count == 1 (found %d)" % main.TERRAIN_CATALOG.size())
	var v0: Dictionary = main.VEHICLE_CATALOG[0]
	var v1: Dictionary = main.VEHICLE_CATALOG[1] if k250_present else {}
	var t0: Dictionary = main.TERRAIN_CATALOG[0]
	check(str(v0.get("id", "")) == "kurogane_s86", "Default vehicle is kurogane_s86")
	check((v0.get("configs", []) as Array).size() == 3, "Kurogane S86 exposes 3 configs (GT, Drift, Rally AWD)")
	if k250_present:
		check(str(v1.get("id", "")) == "kurogane_k250", "Second bundled vehicle is kurogane_k250")
		check((v1.get("configs", []) as Array).size() == 3, "Kurogane K-250 exposes 3 configs (Stock 4x4, Off-Road 4x4, Street Drift)")
	else:
		check(main.VEHICLE_CATALOG.all(func(v): return str(v.get("id", "")) != "kurogane_k250"), "Public checkout: K-250 hidden without its licensed meshes")
	check(str(t0.get("id", "")) == "rixof_proving_grounds", "Default terrain is rixof_proving_grounds")
	check(FileAccess.file_exists("res://assets/vehicles/kurogane_s86/LICENSE.txt"), "Kurogane S86 LICENSE.txt present")
	check(FileAccess.file_exists("res://assets/vehicles/kurogane_s86/preview.png"), "Kurogane S86 preview.png present")
	check(FileAccess.file_exists("res://assets/vehicles/kurogane_k250/LICENSE.txt"), "Kurogane K-250 LICENSE.txt present")
	check(FileAccess.file_exists("res://assets/vehicles/kurogane_k250/preview.png"), "Kurogane K-250 preview.png present")
	check(FileAccess.file_exists("res://assets/terrains/rixof_proving_grounds/preview.png"), "Rixof Proving Grounds preview.png present")
	check(FileAccess.file_exists("res://scenes/RixofProvingGrounds.tscn"), "RixofProvingGrounds.tscn scene present")
	check(main.hardware_notice != null, "HardwareNoticeOverlay wired in Main.tscn")

	# -------------------------------------------------------------------------
	# SUITE 2: All 3 Kurogane S86 Configs (GT, Drift, Rally AWD) 2000 Hz Settle
	# -------------------------------------------------------------------------
	print("\n--- SUITE 2: Kurogane S86 GT / Drift / Rally AWD ---")
	var ride_heights: Array[float] = []
	for ci in [0, 1, 2]:
		check(main._replace_active_vehicle(0, ci), "Loaded Kurogane S86 config %d" % ci)
		_step(sim, 1.4)
		var ct: Dictionary = sim.get_chassis_telemetry_for(0)
		var mass_kg: float = float(ct.get("mass_kg", 0.0))
		var ride_mm: float = float(ct.get("ride_height_m", 0.0)) * 1000.0
		var def_b: int = int(ct.get("deformed_beams", -1))
		var brk_b: int = int(ct.get("broken_beams", -1))
		ride_heights.append(ride_mm)
		check(mass_kg > 950.0 and mass_kg < 1300.0, "Config %d realistic curb weight (%.1f kg)" % [ci, mass_kg])
		check(def_b == 0 and brk_b == 0, "Config %d settles cleanly at 2000Hz (def=%d brk=%d)" % [ci, def_b, brk_b])
		check((ct.get("wheels", []) as Array).size() == 4, "Config %d has 4 wheels" % ci)
		check(sim.has_flexbodies_for(0), "Config %d has FlexBody meshes loaded" % ci)
		check((sim.get_prop_infos_for(0) as Array).size() >= 1, "Config %d has rotating steering wheel prop" % ci)
		check((sim.get_videocameras_for(0) as Array).size() == 2, "Config %d has 2 live 3D side mirrors (videocamera)" % ci)
	check(ride_heights[2] > ride_heights[0] + 8.0, "Rally AWD sits higher than GT (%.1fmm vs %.1fmm)" % [ride_heights[2], ride_heights[0]])
	check(ride_heights[1] < ride_heights[0], "Drift Spec sits lower than GT (%.1fmm vs %.1fmm)" % [ride_heights[1], ride_heights[0]])

	# Restore GT for remaining tests
	main._replace_active_vehicle(0, 0)
	_step(sim, 1.0)

	# -------------------------------------------------------------------------
	# SUITE 3: X-Ray Skeleton & Live Chassis Telemetry Debugger
	# -------------------------------------------------------------------------
	print("\n--- SUITE 3: X-Ray Skeleton & Live Chassis Telemetry ---")
	main.set_xray_mode(0)
	check(main.get_xray_mode() == 0 and not main.xray_telemetry_panel.visible, "X-Ray OFF hides telemetry panel")
	main.set_xray_mode(1)
	main._update_xray_telemetry_hud()
	check(main.get_xray_mode() == 1 and main.xray_telemetry_panel.visible, "X-Ray Mode 1 enables see-through skeleton & live telemetry panel")
	check(main.xray_telemetry_label.text.find("MASS:") != -1 and main.xray_telemetry_label.text.find("BEAMS:") != -1, "Telemetry panel displays live mass & beam metrics")
	var slot0: Dictionary = main.vehicle_slots[0]
	var beam_mi0: MeshInstance3D = slot0["beam_mesh_inst"]
	check(beam_mi0.visible and beam_mi0.material_override == main.xray_beam_mat and main.xray_beam_mat.no_depth_test, "X-Ray Mode 1 renders beams with no_depth_test xray material")
	main.set_xray_mode(2)
	var all_flex_hidden := true
	for fi in slot0["flex_instances"]:
		if fi is MeshInstance3D and (fi as MeshInstance3D).visible:
			all_flex_hidden = false
	check(main.get_xray_mode() == 2 and all_flex_hidden and beam_mi0.visible, "X-Ray Mode 2 (Skeleton Only) hides body skin while keeping glowing skeleton")
	main.set_xray_mode(0)
	var any_flex_visible := false
	for fi in slot0["flex_instances"]:
		if fi is MeshInstance3D and (fi as MeshInstance3D).visible:
			any_flex_visible = true
	check(any_flex_visible and not main.xray_telemetry_panel.visible, "Restoring X-Ray OFF brings body meshes back cleanly")

	_check_vehicle_graphics(main)
	_check_dynamic_resolution(main)

	# -------------------------------------------------------------------------
	# SUITE 4: Rixof Proving Grounds Fuel Station & 8-Surface Traction Pads
	# -------------------------------------------------------------------------
	print("\n--- SUITE 4: Rixof Proving Grounds Surfaces & Fuel Station ---")
	check(main._gas_station_positions.size() >= 1, "Working Rixof Fuel Station auto-registered from rixof_fuelpump material")
	sim.teleport_active_vehicle(Vector3(552.0, 1.0, 539.2), 0.0, true)
	_step(sim, 1.0)
	main._update_gas_station_proximity()
	check(main._at_gas_station and main._gas_prompt_panel != null and main._gas_prompt_panel.visible, "Driving to Rixof Fuel Station triggers live Refuel prompt")

	for pad in [["ice", 433.0, 668.0], ["mud", 450.5, 668.0], ["gravel", 363.0, 668.0], ["sand", 380.5, 668.0], ["snow", 468.0, 668.0], ["ice", 235.0, 655.0]]:
		sim.teleport_active_vehicle(Vector3(float(pad[1]), 0.45, float(pad[2])), 0.0, true)
		_step(sim, 1.4)
		var ctg: Dictionary = sim.get_chassis_telemetry_for(0)
		check(str(ctg.get("active_ground_model", "")) == str(pad[0]), "Traction pad detects authentic ground_model '%s' (got '%s')" % [pad[0], str(ctg.get("active_ground_model", ""))])

	# -------------------------------------------------------------------------
	# SUITE 5: High-Speed Crash Wall Deformation, Cruise, LITE Mode & Repair
	# -------------------------------------------------------------------------
	print("\n--- SUITE 5: Driving, 95+ km/h Crash Wall Impact & Repair ---")
	sim.reset_vehicle()
	_step(sim, 0.6)
	sim.set_throttle(1.0)
	var peak_spd := 0.0
	var hit_wall := false
	for _k in range(600):
		sim.step_simulation(1.0 / 60.0)
		peak_spd = maxf(peak_spd, sim.get_speed_kmh())
		if sim.get_vehicle_position().x < 412.2:
			hit_wall = true
			sim.set_throttle(0.0)
			_step(sim, 0.85)
			break
	var ct_c: Dictionary = sim.get_chassis_telemetry_for(0)
	check(hit_wall and peak_spd > 80.0, "Reached %.1f km/h and impacted Concrete Crash Wall" % peak_spd)
	check(int(ct_c.get("deformed_beams", 0)) >= 40, "Frontal crash crumpled front structure (def=%d brk=%d)" % [int(ct_c.get("deformed_beams", 0)), int(ct_c.get("broken_beams", 0))])

	# Live in-place repair heals broken beams cleanly
	for _r in range(40):
		sim.repair_active_vehicle_step(0.05)
	check(sim.get_broken_beam_count() == 0, "Live In-Place Repair healed all broken beams")

	# Cruise control + LITE 120 Hz mode
	sim.reset_vehicle()
	_step(sim, 0.5)
	sim.set_cruise_control(true, 45.0)
	_step(sim, 2.0)
	check(sim.get_speed_kmh() > 15.0, "Cruise Control accelerates Kurogane S86 cleanly (%.1f km/h)" % sim.get_speed_kmh())
	sim.set_cruise_control(false, 0.0)
	sim.set_physics_detail(1)
	_step(sim, 0.5)
	check(sim.is_rigid_chassis_active(), "LITE 120 Hz physics mode activates cleanly")
	sim.set_physics_detail(0)

	# -------------------------------------------------------------------------
	# SUITE 6: Walk Mode Tight Shell, FPV Door Triggers & Open-2-Doors Drive
	# -------------------------------------------------------------------------
	print("\n--- SUITE 6: Walk Mode, FPV Doors & Open-2-Doors Stability ---")
	sim.reset_vehicle()
	_step(sim, 0.8)
	var iparts: Array = sim.get_interactive_parts_for(0)
	check(iparts.size() == 4, "Deduplicated interactive panels count == 4 (Hood, L Door, R Door, Hatch; got %d)" % iparts.size())

	# Open both doors and verify 0 broken beams when driving
	for p in iparts:
		if str(p.get("label", "")).to_lower().find("door") != -1:
			sim.toggle_interactive_part(0, str(p.get("id")))
	_step(sim, 2.0)
	sim.set_throttle(0.6)
	_step(sim, 2.0)
	sim.set_throttle(0.0)
	check(sim.get_broken_beam_count() == 0, "Driving with BOTH doors open produces ZERO broken beams (brk=%d)" % sim.get_broken_beam_count())

	# Walk mode tight geometry collision check
	sim.reset_vehicle()
	_step(sim, 0.6)
	main.enter_walk_mode()
	await _wait(4)
	check(main.is_walking, "Entered Walk Mode cleanly")
	var vpos: Vector3 = sim.get_vehicle_position()
	var wres: Dictionary = sim.step_walker(vpos + Vector3(0.0, 0.0, 1.35), Vector3.ZERO, Vector3(0.0, 0.0, -1.0), false, 0.05)
	check(wres.has("pos"), "Walk Mode tight real-geometry step_walker returns valid position")
	main.exit_walk_mode()
	await _wait(4)

	# First-Person (View.COCKPIT) interactive door triggers (turn driver head toward right door!)
	main.camera_mode = main.View.COCKPIT
	main.cockpit_index = 0
	main.cam_orbit_yaw = -1.10
	main.cam_orbit_pitch = -0.08
	main._update_camera(0.016)
	await _wait(2)
	main._update_walk_interactive_handles()
	var fpv_vis := 0
	for hb in main._walk_handle_buttons:
		if is_instance_valid(hb) and hb.visible:
			fpv_vis += 1
	check(fpv_vis >= 1, "FPV (View.COCKPIT) exposes interactive 3D door triggers when looking at door (%d visible)" % fpv_vis)

	# -------------------------------------------------------------------------
	# SUITE 7: Free Camera Clean HUD & Mobile HUD Layout Editor
	# -------------------------------------------------------------------------
	print("\n--- SUITE 7: Free Camera Clean HUD & Mobile HUD Layout Editor ---")
	sim.teleport_active_vehicle(Vector3(552.0, 1.0, 539.2), 0.0, true)
	_step(sim, 0.6)
	main.camera_mode = main.View.ORBIT
	main._update_gas_station_proximity()
	check(main._gas_prompt_panel.visible, "Gas prompt visible in Orbit near Fuel Station")
	main._enter_freecam()
	await _wait(2)
	main._update_gas_station_proximity()
	main._update_touch_controls_visibility()
	main._update_gauge_cluster_visibility()
	main._update_walk_interactive_handles()
	main._update_status_pill_display()
	check(not main._gas_prompt_panel.visible, "Free Camera cleanly hides Gas Station prompt")
	check(not main.gauge_cluster.visible, "Free Camera cleanly hides Gauge Cluster")
	check(not main.damage_diagram.is_visible_in_tree(), "Free Camera cleanly hides Damage Diagram")
	main._exit_freecam()
	await _wait(2)

	# -------------------------------------------------------------------------
	# SUITE 8: Dummies, Tyres, Localization & Upstream RoR ModImporter Compat
	# -------------------------------------------------------------------------
	print("\n--- SUITE 8: Dummies, Tyres, Localization & Upstream ModImporter ---")
	sim.reset_vehicle()
	_step(sim, 0.6)
	var seats: Array = sim.get_vehicle_seats_for(0)
	check(seats.size() >= 2, "Kurogane S86 auto-detects multi-seat cabin (%d seats)" % seats.size())
	var did: int = sim.spawn_dummy(0, 0, true)
	check(did >= 0 and (sim.get_dummy_states() as Array).size() == 1, "Spawned Hybrid III crash-test dummy in driver seat")
	sim.clear_dummies_for(0)

	# Tyre puncture -> shred -> repair
	check(sim.puncture_wheel(0) and sim.shred_wheel(0), "Tyre puncture & shred works cleanly")
	sim.repair_tyres()
	var ws: Array = sim.get_wheel_states()
	check(not bool(ws[0].get("punctured", true)) and not bool(ws[0].get("shredded", true)), "Tyre repair restores wheel cleanly")

	# Upstream RoR shared assets & ModImporter .material parser
	const ModImp = preload("res://scripts/ModImporter.gd")
	var sh_cat: Dictionary = ModImp.get_ror_shared_catalog()
	var sh_mats: Dictionary = sh_cat.get("materials", {})
	check(sh_mats.size() >= 200, "Upstream ror_shared provides >= 200 RoR materials (%d loaded)" % sh_mats.size())
	check(not ModImp.find_shared_rormesh_path("dashboard.mesh").is_empty(), "Upstream ror_shared resolves shared prop meshes (dashboard.mesh)")

	# Bidirectional localization check
	var prev_lang: String = Loc.lang
	Loc.lang = "ru"
	var ru_str: String = Loc.tr_text("FUEL STATION")
	Loc.lang = "en"
	var en_str: String = Loc.tr_text("FUEL STATION")
	Loc.lang = prev_lang
	check(ru_str != en_str and not ru_str.is_empty(), "Bidirectional RU/EN localization working ('%s' / '%s')" % [ru_str, en_str])

	# -------------------------------------------------------------------------
	# SUITE 9: Kurogane K-250 King Cab (3 Configs, Animated Props & Triggers)
	# -------------------------------------------------------------------------
	print("\n--- SUITE 9: Kurogane K-250 King Cab ---")
	if not k250_present:
		print("  (skipped: K-250 meshes are not in public checkouts)")
	for ci in ([0, 1, 2] if k250_present else []):
		check(main._replace_active_vehicle(1, ci), "Loaded Kurogane K-250 config %d" % ci)
		_step(sim, 1.4)
		var ctk: Dictionary = sim.get_chassis_telemetry_for(0)
		var kmass: float = float(ctk.get("mass_kg", 0.0))
		var kdef: int = int(ctk.get("deformed_beams", -1))
		var kbrk: int = int(ctk.get("broken_beams", -1))
		check(kmass > 1500.0 and kmass < 2600.0, "K-250 config %d realistic pickup mass (%.1f kg)" % [ci, kmass])
		check(kdef == 0 and kbrk == 0, "K-250 config %d settles cleanly at 2000Hz (def=%d brk=%d)" % [ci, kdef, kbrk])
		check((sim.get_prop_infos_for(0) as Array).size() == 8, "K-250 config %d has 8 animated interior props (wheel, brake, gas, shifter, 4 dash needles)" % ci)
		check((sim.get_interactive_parts_for(0) as Array).size() == 4, "K-250 config %d exposes 4 interactive panels (Hood, L/R Doors, Tailgate)" % ci)
		check((sim.get_videocameras_for(0) as Array).size() == 2, "K-250 config %d has 2 live 3D side mirrors" % ci)
		# Verify non-inverted steering (RIGHT = -1.0 turns right: dir.z > 0.15, FL/FR steer < -5 deg) and zero slalom rollover!
		sim.set_throttle(0.45)
		sim.set_steering(-1.0)
		_step(sim, 1.4)
		var kdir: Vector3 = sim.get_vehicle_direction()
		var kw: Array = sim.get_chassis_telemetry_for(0).get("wheels", [])
		var kfl: float = float(kw[0].get("steer_deg", 0.0)) if kw.size() >= 2 else 0.0
		check(kdir.z > 0.12 and kfl < -5.0, "K-250 config %d non-inverted steering RIGHT (dirZ=%+.2f FL=%.1fdeg)" % [ci, kdir.z, kfl])
		sim.set_steering(1.0)
		_step(sim, 1.4)
		sim.set_throttle(0.0)
		sim.set_steering(0.0)
		var ctk2: Dictionary = sim.get_chassis_telemetry_for(0)
		check(absf(float(ctk2.get("roll_deg", 90.0))) < 30.0 and int(ctk2.get("broken_beams", 1)) == 0, "K-250 config %d stable hard turn (roll=%.1fdeg brk=%d)" % [ci, absf(float(ctk2.get("roll_deg", 0.0))), int(ctk2.get("broken_beams", 0))])
		if ci == 0:
			# Verify pressing P (parking brake at standstill) slides cabin shifter lever forward into P slot
			sim.reset_vehicle()
			sim.set_parking_brake(false)
			for _pi in range(25):
				sim.step_simulation(0.016)
				main._update_all_vehicle_visuals()
			var p_insts: Array = (main.vehicle_slots[0] as Dictionary).get("prop_instances", [])
			var sh_p: Node3D = p_insts[3] if p_insts.size() >= 4 else null
			var pos_d := sh_p.global_position if sh_p != null else Vector3.ZERO
			sim.set_parking_brake(true)
			for _pi in range(30):
				sim.step_simulation(0.016)
				main._update_all_vehicle_visuals()
			var pos_p := sh_p.global_position if sh_p != null else Vector3.ZERO
			sim.set_parking_brake(false)
			check(sh_p != null and pos_d.distance_to(pos_p) > 0.035, "K-250 cabin shifter slides smoothly into P slot when Parking Brake engaged (delta=%.3fm)" % pos_d.distance_to(pos_p))

			# Verify AUTO gearbox hard braking to full stop NEVER stalls the engine!
			sim.set_gearbox_mode(0)
			sim.set_parking_brake(false)
			sim.set_brake(0.0)
			sim.set_throttle(1.0)
			_step(sim, 2.2)
			sim.set_throttle(0.0)
			sim.set_brake(1.0)
			var auto_min_rpm := 99999.0
			var auto_stalled := false
			for _bi in range(180):
				sim.step_simulation(0.016)
				auto_min_rpm = minf(auto_min_rpm, float(sim.get_engine_rpm()))
				if not sim.is_engine_running():
					auto_stalled = true
			sim.set_brake(0.0)
			check(not auto_stalled and sim.is_engine_running() and auto_min_rpm > 500.0, "AUTO gearbox hard braking to 0 km/h never stalls engine (min_rpm=%.0f running=%s)" % [auto_min_rpm, str(sim.is_engine_running())])

			# Verify K-250 tailgate clean 2-state toggle (closed -> open -> closed, 0 bumper impact damage)
			sim.reset_vehicle()
			sim.set_parking_brake(true)
			_step(sim, 0.5)
			var tg_id := ""
			var tg_init_open := true
			for ip in (sim.get_interactive_parts_for(0) as Array):
				var ipd := ip as Dictionary
				if str(ipd.get("label", "")).to_lower().find("tailgate") != -1:
					tg_id = str(ipd.get("id", ""))
					tg_init_open = bool(ipd.get("is_open", true))
			sim.toggle_interactive_part(0, tg_id)
			_step(sim, 2.0)
			var tg_open1 := false
			for ip in (sim.get_interactive_parts_for(0) as Array):
				if str((ip as Dictionary).get("id", "")) == tg_id:
					tg_open1 = bool((ip as Dictionary).get("is_open", false))
			sim.toggle_interactive_part(0, tg_id)
			_step(sim, 2.0)
			var tg_open2 := true
			for ip in (sim.get_interactive_parts_for(0) as Array):
				if str((ip as Dictionary).get("id", "")) == tg_id:
					tg_open2 = bool((ip as Dictionary).get("is_open", true))
			sim.set_parking_brake(false)
			check(not tg_init_open and tg_open1 and not tg_open2 and int(sim.get_deformed_beam_count()) == 0 and int(sim.get_broken_beam_count()) == 0, "K-250 tailgate 2-state toggle cleanly opens/closes without bumper collision (init=%s c1=%s c2=%s def=%d)" % [str(tg_init_open), str(tg_open1), str(tg_open2), int(sim.get_deformed_beam_count())])

	# -------------------------------------------------------------------------
	# SUITE 10: RoR 1:1 Map Parity (Heightmap, ODef, CollisionBox, Materials)
	# -------------------------------------------------------------------------
	print("\n--- SUITE 10: RoR 1:1 Map Parity (Heightmap, ODef, CollisionBox, Materials) ---")
	var odef_sample := """LOD
my_gate.mesh
1.0, 1.0, 1.0
nocast
setMeshMaterial custom_gate_mat
beginbox
boxcoords -2, 2, 0, 5, -8, 8
virtual
event spawnzone avatar
endbox
beginbox
boxcoords -1, 1, 0, 3, -4, 4
rotate 0, 30, 0
endbox
end
"""
	var od_parsed: Dictionary = ModImp._parse_odef_text(odef_sample)
	check(str(od_parsed.get("visual_mesh", "")) == "my_gate.mesh", "ODef LOD header parsed visual_mesh cleanly")
	check(not bool(od_parsed.get("cast_shadows", true)), "ODef nocast flag disables shadows")
	check(str(od_parsed.get("mat_override", "")) == "custom_gate_mat", "ODef setMeshMaterial preserved")
	var od_cboxes: Array = od_parsed.get("collision_boxes", [])
	check(od_cboxes.size() == 1 and bool((od_cboxes[0] as Dictionary).get("rotating", false)), "ODef skips virtual trigger box and preserves rotated solid beginbox")

	var mat_sample := """material ror_test_mat
{
	technique
	{
		pass
		{
			diffuse 0.8 0.7 0.6 1.0
			specular 0.5 0.5 0.5 48.0
			alpha_rejection greater 100
			texture_unit
			{
				texture road.png
				scale 2.0 4.0
				scroll_anim 0.1 -0.2
			}
		}
	}
}
"""
	var mat_parsed: Dictionary = ModImp.parse_ogre_material_text(mat_sample)
	var mt: Dictionary = mat_parsed.get("ror_test_mat", {})
	check(mt.get("specular") is Array and (mt.get("specular") as Array).size() >= 4, "Ogre material parser preserves specular + shininess")
	check(mt.get("uv_scroll") is Array and absf(float((mt.get("uv_scroll") as Array)[0]) - 0.1) < 0.001, "Ogre material parser preserves scroll_anim")
	check(mt.get("uv_scale") is Array and absf(float((mt.get("uv_scale") as Array)[1]) - 4.0) < 0.001, "Ogre material parser preserves uv_scale")
	check(absf(float(mt.get("alpha_threshold", 0.0)) - (100.0 / 255.0)) < 0.01, "Ogre material parser preserves exact alpha_rejection threshold")

	# Verify exact 0.000mm visual-vs-physics triangle-diagonal parity on a steep 513x513 custom heightmap
	var hm_n := 513
	var hm_raw := PackedByteArray()
	hm_raw.resize(hm_n * hm_n * 2)
	for iz in range(hm_n):
		for ix in range(hm_n):
			var u := float(ix) / float(hm_n - 1)
			var v := float(iz) / float(hm_n - 1)
			var h01 := clampf(0.2 + 0.5 * sin(u * PI * 3.0) * cos(v * PI * 2.0) + 0.3 * u, 0.0, 1.0)
			hm_raw.encode_u16((iz * hm_n + ix) * 2, clampi(int(round(h01 * 65535.0)), 0, 65535))
	check(sim.load_custom_terrain_r16(1024.0, 180.0, 1024.0, Vector3(256.0, 60.0, 256.0), -9.81, hm_n, hm_n, hm_raw), "Loaded 513x513 16-bit custom terrain")
	var chunks513: Array = sim.build_terrain_chunks(8)
	var max_v_err := 0.0
	var checked_v := 0
	for cinfo in chunks513:
		var am513: ArrayMesh = cinfo.get("mesh", null)
		var cpos513: Vector3 = cinfo.get("position", Vector3.ZERO)
		if am513 != null:
			var arr513 := am513.surface_get_arrays(0)
			if arr513.size() > Mesh.ARRAY_VERTEX and arr513[Mesh.ARRAY_VERTEX] is PackedVector3Array:
				var vs513: PackedVector3Array = arr513[Mesh.ARRAY_VERTEX]
				for vi in range(0, vs513.size(), 29):
					var wp513: Vector3 = cpos513 + vs513[vi]
					var phy_h := float(sim.get_terrain_height_at(wp513.x, wp513.z))
					max_v_err = maxf(max_v_err, absf(wp513.y - phy_h))
					checked_v += 1
	check(checked_v > 500 and max_v_err < 0.002, "513x513 Visual-vs-Physics heightmap parity < 2mm (max_err=%.4fm across %d verts)" % [max_v_err, checked_v])

	# Verify native add_terrain_collision_box (solid rotated box stops vehicle cleanly, virtual box does NOT!)
	var flat_hm := PackedFloat32Array()
	flat_hm.resize(33 * 33)
	flat_hm.fill(0.0)
	sim.load_custom_terrain(256.0, 10.0, 256.0, Vector3(128.0, 0.5, 128.0), -9.81, 33, 33, flat_hm)
	# Virtual trigger right at x=128 (in front of car facing -X) -> car MUST pass straight through!
	sim.add_terrain_collision_box(Vector3(128.0, 0.0, 128.0), Vector3.ZERO, Vector3(-1.0, -0.5, -6.0), Vector3(1.0, 4.0, 6.0), Vector3.ZERO, false, true, Vector3.ONE, "concrete")
	# Solid rotated box at x=106 -> car MUST impact & stop cleanly around x=108..112!
	sim.add_terrain_collision_box(Vector3(106.0, 0.0, 128.0), Vector3.ZERO, Vector3(-1.2, -0.5, -6.0), Vector3(1.2, 4.0, 6.0), Vector3(0.0, 25.0, 0.0), true, false, Vector3.ONE, "concrete")
	sim.teleport_active_vehicle(Vector3(140.0, 0.15, 128.0), 0.0, true)
	sim.set_reverse(false)
	sim.set_parking_brake(false)
	sim.set_brake(0.0)
	_step(sim, 0.5)
	var def0 := int(sim.get_telemetry_dict().get("deformed_beams", 0))
	sim.set_throttle(1.0)
	var min_x_box := 140.0
	var peak_kmh_box := 0.0
	var box_hit := false
	for _bi in range(320):
		sim.step_simulation(0.016)
		var bvp: Vector3 = sim.get_vehicle_position()
		min_x_box = minf(min_x_box, bvp.x)
		var btd: Dictionary = sim.get_telemetry_dict()
		peak_kmh_box = maxf(peak_kmh_box, float(btd.get("speed_kmh", 0.0)))
		if int(btd.get("deformed_beams", 0)) > def0 + 2 or int(btd.get("broken_beams", 0)) > 0:
			box_hit = true
			break
	sim.set_throttle(0.0)
	check(min_x_box < 124.0, "Vehicle passed cleanly through virtual collision box at x=128 (reached x=%.2fm)" % min_x_box)
	check((box_hit or peak_kmh_box > 35.0) and min_x_box > 106.5 and min_x_box < 114.0, "Vehicle impacted native rotated solid beginbox cleanly (x=%.2fm peak=%.1fkm/h hit=%s)" % [min_x_box, peak_kmh_box, str(box_hit)])

	# Verify ModHub UI cleanup (no Scan Inbox button, non-blocking background ZIP import API present)
	check(main.mod_hub_ui != null and main.mod_hub_ui.find_child("BtnScanInbox", true, false) == null, "ModHubUI has no redundant Scan Inbox button")
	check(main.mod_download_manager != null and main.mod_download_manager.has_method("enqueue_local_zip"), "ModDownloadManager supports non-blocking background local ZIP import")
	# Verify automatic mobile terrain chunking works even on flat arenas (1024x1024 flat -> 64 frustum-culled chunks)
	sim.load_custom_terrain(1024.0, 0.0, 1024.0, Vector3(512.0, 1.0, 512.0), -9.81, 33, 33, flat_hm)
	check((sim.build_terrain_chunks(8) as Array).size() == 64, "Flat 1024x1024 custom terrain auto-splits into 64 frustum-culled mobile chunks")
	# Verify FreeCam right button bar stays completely inside viewport bounds (never clipped below bottom edge!)
	var fc_pad_chk: Control = main.get("fc_right_pad")
	check(fc_pad_chk != null and fc_pad_chk.offset_bottom <= -24.0 and (fc_pad_chk.offset_bottom - fc_pad_chk.offset_top) >= 330.0, "FreeCam right button pad sits cleanly above bottom screen edge")
	# Verify legacy RoR DXT1 DDS with truncated mipmap tail (e.g. CM_0.5 defaultnouvs.dds) decodes cleanly!
	var dds_buf := PackedByteArray()
	dds_buf.resize(128 + 32) # 8x8 DXT1 mip0 = 32 bytes, claiming 4 mipmaps (truncated tail!)
	dds_buf.encode_u32(0, 0x20534444) # "DDS "
	dds_buf.encode_u32(4, 124)
	dds_buf.encode_u32(12, 8) # height
	dds_buf.encode_u32(16, 8) # width
	dds_buf.encode_u32(28, 4) # dwMipMapCount = 4 (truncated!)
	dds_buf.encode_u32(80, 0x4) # DDPF_FOURCC
	dds_buf[84] = 68; dds_buf[85] = 88; dds_buf[86] = 84; dds_buf[87] = 49 # "DXT1"
	var dds_img: Image = ModImporter._decode_image_bytes(dds_buf, "defaultnouvs.dds")
	check(dds_img != null and dds_img.get_width() == 8 and dds_img.get_height() == 8, "Legacy RoR DXT1 DDS with truncated mipmap tail decodes cleanly")

	# Manual gearbox: one tap on the touch HUD gear button must shift exactly ONE gear, even though Godot also
	# synthesizes an emulated mouse click from the same touch (tester report: N->2, 2->4).
	await _test_touch_gear_single_shift(main, sim)
	await _test_about_and_licenses(main)
	await _test_time_of_day(main)
	_test_wav_loop_bounds()

	print("\n============================================================")
	print("RESULT: %d PASSED, %d FAILED" % [passed, failed])
	print("============================================================")
	quit(0 if failed == 0 else 1)

func _tap_like_android(vp: Viewport, pos: Vector2, sim: Node = null) -> void:
	if sim != null:
		sim.set_clutch(1.0) # hardcore manual: clutch pedal fully pressed while tapping
	# Exact event sequence Android delivers for one finger tap with emulate_mouse_from_touch=true
	var t_down := InputEventScreenTouch.new()
	t_down.index = 0; t_down.position = pos; t_down.pressed = true
	vp.push_input(t_down, true)
	var m_down := InputEventMouseButton.new()
	m_down.device = InputEvent.DEVICE_ID_EMULATION
	m_down.button_index = MOUSE_BUTTON_LEFT; m_down.position = pos; m_down.global_position = pos; m_down.pressed = true
	vp.push_input(m_down, true)
	var t_up := InputEventScreenTouch.new()
	t_up.index = 0; t_up.position = pos; t_up.pressed = false
	vp.push_input(t_up, true)
	var m_up := m_down.duplicate() as InputEventMouseButton
	m_up.pressed = false
	vp.push_input(m_up, true)
	await process_frame

func _test_wav_loop_bounds() -> void:
	# Godot mixes loops through loop_end inclusive: loop_end == frames reads past the sample buffer
	# (native SIGSEGV in the Android AudioTrack thread). Looped WAVs must end on the last frame.
	var VA = load("res://scripts/VehicleAudio.gd")
	var ok := true
	for spec in [[1000, false, AudioStreamWAV.FORMAT_16_BITS], [118392, false, AudioStreamWAV.FORMAT_16_BITS], [4410, true, AudioStreamWAV.FORMAT_16_BITS], [777, false, AudioStreamWAV.FORMAT_8_BITS]]:
		var frames: int = spec[0]
		var w := AudioStreamWAV.new()
		w.format = spec[2]
		w.stereo = spec[1]
		w.mix_rate = 22050
		var bps := (2 if spec[2] == AudioStreamWAV.FORMAT_16_BITS else 1) * (2 if spec[1] else 1)
		var d := PackedByteArray(); d.resize(frames * bps); w.data = d
		if VA.wav_safe_loop_end(w) != frames - 1:
			ok = false
	check(ok, "Looped WAV loop_end stays inside the sample data (frames - 1)")

func _test_time_of_day(main: Node) -> void:
	var L = main.LIGHTING
	check(L.phase(L.tod_weights(13.0)) == 0 and L.phase(L.tod_weights(19.0)) == 1 and L.phase(L.tod_weights(23.0)) == 2 and L.phase(L.tod_weights(3.0)) == 2, "Clock hours map to day / sunset / night")
	var prev_h: float = main.time_hours
	var env: Environment = main.world_env.environment
	main.set_time_hours(13.0)
	var day_sun: float = main.sun_light.light_energy
	var day_dir: Vector3 = main.sun_light.global_transform.basis.z
	main.set_time_hours(17.0)
	var noon_amb: float = env.ambient_light_energy
	check(main.time_of_day == 0 and main.sun_light.global_transform.basis.z.y < day_dir.y, "Afternoon sun is lower than at 13:00")
	main.set_time_hours(23.0)
	check(main.time_of_day == 2 and main.sun_light.light_energy < day_sun * 0.5 and env.ambient_light_energy < noon_amb, "Night is darker than day")
	main.set_time_of_day(1)
	check(is_equal_approx(main.time_hours, 19.0) and main.time_of_day == 1, "Legacy SUNSET mode maps to 19:00")
	check(env.tonemap_mode == (Environment.TONE_MAPPER_LINEAR if main.gfx_preset == 0 else Environment.TONE_MAPPER_AGX), "AgX tonemapper outside the lowest preset")
	main.set_time_hours(prev_h)
	await _wait(1)

func _test_about_and_licenses(main: Node) -> void:
	main._set_app_state(main.AppState.MENU)
	var about_btn: Button = main.btn_menu_about
	check(about_btn != null and about_btn.get_parent() == main.main_menu_panel.get_node("VBox"), "Main menu has an ABOUT entry")
	about_btn.pressed.emit()
	await _wait(2)
	var ui: Control = main.about_ui
	check(main.app_state == main.AppState.ABOUT and ui.visible and not main.main_menu_panel.visible, "ABOUT opens as its own screen")
	check(ui.find_child("BtnGitHub", true, false) != null and (ui.find_child("BtnGitHub", true, false) as Button).icon != null, "About page has a GitHub link with icon")
	ui.switch_tab("licenses")
	await _wait(1)
	var lic_text := ""
	for l in ui.licenses_scroll.find_children("*", "Label", true, false):
		lic_text += (l as Label).text + "\n"
	check(lic_text.find("GNU General Public License v3.0") != -1 and lic_text.find("Creative Commons Attribution 4.0") != -1
		and lic_text.find("SIL Open Font License 1.1") != -1 and lic_text.find("FreeType") != -1, "Licenses page lists GPL, CC BY, OFL and Godot third-party components")
	var gpl_ok := FileAccess.file_exists("res://assets/LICENSE_CONTENT.txt") and FileAccess.get_file_as_string("res://assets/LICENSE_CONTENT.txt").find("GNU GENERAL PUBLIC LICENSE") != -1
	check(gpl_ok, "Full GPL text is bundled for the Licenses page")
	main._menu_back(main._menu_scope())
	await _wait(1)
	check(main.app_state == main.AppState.MENU and not ui.visible, "Back from ABOUT returns to the main menu")

func _test_touch_gear_single_shift(main: Node, sim: Node) -> void:
	main._set_app_state(main.AppState.PLAYING)
	main.gearbox_mode = 2
	sim.set_gearbox_mode(2)
	var box: Control = main.manual_gears_box
	var c: CanvasItem = box
	while c != null:
		c.visible = true
		c = c.get_parent() as CanvasItem
	await _wait(3)
	var btn_up: Button = main.btn_gear_up
	var btn_dn: Button = main.btn_gear_down
	var vp := main.get_viewport()
	# Start from Neutral regardless of where earlier suites left the gearbox
	sim.set_clutch(1.0)
	for _k in range(12):
		if sim.get_current_gear() <= 0:
			break
		sim.shift_down()
	if sim.get_current_gear() < 0:
		sim.shift_up()
	var g0: int = sim.get_current_gear()
	await _tap_like_android(vp, btn_up.get_global_rect().get_center(), sim)
	var g1: int = sim.get_current_gear()
	await _tap_like_android(vp, btn_up.get_global_rect().get_center(), sim)
	var g2: int = sim.get_current_gear()
	await _tap_like_android(vp, btn_dn.get_global_rect().get_center(), sim)
	var g3: int = sim.get_current_gear()
	check(g1 == g0 + 1 and g2 == g0 + 2 and g3 == g0 + 1,
		"Touch gear buttons shift exactly one gear per tap (%d -> %d -> %d -> %d)" % [g0, g1, g2, g3])
	# Real desktop mouse click (device 0) must still work through Button.pressed
	var m := InputEventMouseButton.new()
	m.button_index = MOUSE_BUTTON_LEFT; m.position = btn_up.get_global_rect().get_center(); m.global_position = m.position
	m.pressed = true; sim.set_clutch(1.0); vp.push_input(m, true)
	var mu := m.duplicate() as InputEventMouseButton
	mu.pressed = false; vp.push_input(mu, true)
	await process_frame
	check(sim.get_current_gear() == g3 + 1, "Desktop mouse click on gear button still shifts once (%d -> %d)" % [g3, sim.get_current_gear()])
