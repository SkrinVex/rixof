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

## The suite drives the real settings UI; the player's own settings file is put back afterwards.
const USER_SETTINGS := "user://rixof_settings.cfg"
var _user_settings_bytes := PackedByteArray()
var _user_settings_existed := false

func _initialize() -> void:
	_user_settings_existed = FileAccess.file_exists(USER_SETTINGS)
	if _user_settings_existed:
		_user_settings_bytes = FileAccess.get_file_as_bytes(USER_SETTINGS)
	call_deferred("_run_all")

func _restore_user_settings() -> void:
	if _user_settings_existed:
		var f := FileAccess.open(USER_SETTINGS, FileAccess.WRITE)
		if f != null:
			f.store_buffer(_user_settings_bytes)
	elif FileAccess.file_exists(USER_SETTINGS):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(USER_SETTINGS))

func _check_steering(main: Node) -> void:
	var sim: Node = main.sim_node
	var kb_fast_was: bool = main.kb_steer_fast
	main.kb_steer_fast = false   # the rate checks below are the classic RoR keyboard response
	check(is_equal_approx(main._apply_steering_input(false, false, 0.4, 0.6), 0.6),
		"Mobile and gamepad axes use the strongest input in each direction")
	check(is_equal_approx(main._apply_steering_input(false, true, -0.3, 0.0), 0.7),
		"Opposing button and analog inputs subtract")
	check(main._apply_steering_input(true, true, -0.5, 0.2) == 0.0,
		"Opposing buttons cancel even with a stick held")
	sim.set_steering_sensitivity(1.0)
	main._apply_steering_input(false, true, 0.0, 1.0)
	sim.step_exact_substeps(100)
	var key: float = sim.get_chassis_telemetry_for(0).steer_input
	check(key > 0.09 and key <= 0.101, "Button wins a tie with a full analog axis")
	main._apply_steering_input(false, false, 0.0, 1.0)
	sim.step_exact_substeps(100)
	var stick: float = sim.get_chassis_telemetry_for(0).steer_input
	check(stick > key + 0.16 and stick < 0.31, "Full stick switches to proportional steering in motion")
	main._apply_steering_input(false, false, -0.25, 0.0)
	sim.step_exact_substeps(1200)
	var wheel: float = sim.get_chassis_telemetry_for(0).steer_input
	check(wheel >= -0.25 and wheel < -0.24, "Mobile axis tracks a partial command without overshoot")
	sim.set_steering(0.0)
	sim.step_exact_substeps(600)
	check(sim.get_chassis_telemetry_for(0).steer_input == 0.0, "One-argument neutral returns to center")
	var old_mode: int = main.steering_mode
	main.steering_mode = 2
	main._sim_tilt_override = 1.0
	main._gather_driving_inputs(0.1)
	sim.step_exact_substeps(100)
	var tilt: float = sim.get_chassis_telemetry_for(0).steer_input
	check(tilt > 0.16 and tilt < 0.20, "Full phone tilt reaches the analog solver")
	main._sim_tilt_override = -99.0
	main._tilt_steer_smooth = 0.0
	main.steering_mode = 1
	var wheel_ui: Control = main.touch_steering_wheel
	wheel_ui.active = true
	wheel_ui.steer_value = -1.0
	main._gather_driving_inputs(1.0 / 60.0)
	sim.step_exact_substeps(100)
	var counter: float = sim.get_chassis_telemetry_for(0).steer_input
	check(counter < 0.0 and counter > -0.05, "Touch wheel can countersteer from full tilt")
	wheel_ui.release_touch()
	main._gather_driving_inputs(0.2)
	sim.step_exact_substeps(200)
	check(sim.get_chassis_telemetry_for(0).steer_input == 0.0, "Released touch wheel centers the steering")
	# PC keyboard FAST mode (mobile response) vs classic RoR, same 100 substeps from centre.
	main._apply_steering_input(false, false, 0.0, 0.0)
	sim.step_exact_substeps(3000)
	main.kb_steer_fast = true
	main._apply_steering_input(false, true, 0.0, 0.0)
	sim.step_exact_substeps(100)
	var key_fast: float = sim.get_chassis_telemetry_for(0).steer_input
	check(key_fast > key * 1.4, "PC keyboard FAST steering turns quicker than classic RoR (%.3f vs %.3f)" % [key_fast, key])
	main._apply_steering_input(false, false, 0.0, 0.0)
	sim.step_exact_substeps(3000)
	main.steering_mode = old_mode
	sim.set_steering_sensitivity(main.steering_sensitivity)
	main.kb_steer_fast = kb_fast_was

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
	var original_pos := panel.global_position
	var sim: Node = main.sim_node
	var detail: int = sim.get_physics_detail()
	sim.teleport_active_vehicle(sim.get_vehicle_position() + Vector3(0, 0, 12), 0.0, false)
	main._update_all_vehicle_visuals()
	check(panel.global_position.is_equal_approx(original_pos), "Hidden panels skip visual updates")
	main.set_xray_mode(0)
	check(not panel.visible, "Exiting skeleton mode preserves configurator selection")
	main.apply_vehicle_custom_for(0, {"hidden_parts": []})
	main._update_all_vehicle_visuals()
	check(panel.visible and panel.global_position.distance_to(original_pos) > 5.0,
		"Revealed panels follow the current vehicle pose immediately")
	check(sim.get_physics_detail() == detail, "Visual LOD leaves physics detail untouched")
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
	check(main._gpu_relief, "30 FPS profile reduces effects at the resolution floor")
	for i in 80: main._sample_dynamic_resolution(0.1, 29.0)
	check(is_equal_approx(root.scaling_3d_scale, 0.40), "Hysteresis avoids repeated render buffer changes")
	check(main._gpu_relief, "30 FPS profile keeps effects stable near target")
	for i in 100: main._sample_dynamic_resolution(0.1, 13.0)
	check(not main._gpu_relief, "Headroom restores effects")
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
	# The start-up splash (and the hardware notice after it) run on real time and would
	# still cover the screen here, eating the simulated taps of the touch tests.
	main.boot_splash.skip_immediately()
	main.hardware_notice.skip_immediately()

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
	# Official content pack (build-time converted, absent in public checkouts) is listed after the defaults.
	var off_idx: Dictionary = main._read_json_dict("res://assets/official/official_index.json")
	var off_v := (off_idx.get("vehicles", []) as Array).size()
	var off_t := (off_idx.get("terrains", []) as Array).size()
	var exp_v := (5 if k250_present else 4) + off_v
	check(main.VEHICLE_CATALOG.size() == exp_v, "Default vehicle catalog count == %d (found %d)" % [exp_v, main.VEHICLE_CATALOG.size()])
	# Caldera Island is in official builds only, like the K-250.
	var exp_t := (2 if FileAccess.file_exists("res://assets/terrains/caldera_island/terrain.json") else 1) + off_t
	check(main.TERRAIN_CATALOG.size() == exp_t, "Default terrain catalog count == %d (found %d)" % [exp_t, main.TERRAIN_CATALOG.size()])
	for fam in main.VEHICLE_CATALOG:
		if off_v > 0 and str(fam.get("dir", "")).begins_with("res://assets/official/"):
			check(not bool(fam.get("is_user_mod", true)) and not (fam.get("configs", []) as Array).is_empty(), "Official pack entry %s is built-in with configs" % str(fam.get("id", "")))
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

	_check_steering(main)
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
	# Keep to the lane like a driver: hands off, the car wanders a few metres in 100 m and passes the wall.
	var lane_z: float = sim.get_vehicle_position().z
	var last_z := lane_z
	for _k in range(600):
		sim.step_simulation(1.0 / 60.0)
		var car_z: float = sim.get_vehicle_position().z
		sim.set_steering(clampf((car_z - lane_z) * 0.04 + (car_z - last_z) * 3.6, -0.3, 0.3))
		last_z = car_z
		peak_spd = maxf(peak_spd, sim.get_speed_kmh())
		if sim.get_vehicle_position().x < 412.2:
			hit_wall = true
			sim.set_throttle(0.0)
			sim.set_steering(0.0)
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
		check((sim.get_prop_infos_for(0) as Array).size() == 9, "K-250 config %d has 9 interior props (instrument panel, 4 needles, wheel, brake, gas, shifter)" % ci)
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
			var sh_p: Node3D = p_insts[-1] if p_insts.size() >= 4 else null      # the shifter is the last prop
			var pos_d := sh_p.global_position if sh_p != null else Vector3.ZERO
			sim.set_parking_brake(true)
			for _pi in range(240):      # the driver's hand moves by the length of the last real frame, which varies
				sim.step_simulation(0.016)
				main._update_all_vehicle_visuals()
				if _pi >= 30 and sh_p != null and pos_d.distance_to(sh_p.global_position) > 0.035:
					break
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
	# A car with a soft nose bounces off, turns and leans on the box again: let that settle first.
	for _wi in range(300):
		sim.step_simulation(0.016)
		min_x_box = minf(min_x_box, sim.get_vehicle_position().x)
	# Keep full throttle for another second. A solid box must hold the vehicle in place;
	# a slow vehicle that merely ran out of time would keep moving towards it.
	var hold_x0: float = sim.get_vehicle_position().x
	for _hi in range(60):
		sim.step_simulation(0.016)
		min_x_box = minf(min_x_box, sim.get_vehicle_position().x)
	var hold_dx := absf(sim.get_vehicle_position().x - hold_x0)
	var hold_kmh := float(sim.get_telemetry_dict().get("speed_kmh", 0.0))
	var box_blocked := hold_dx < 0.9 and hold_kmh < 6.0
	sim.set_throttle(0.0)
	check(min_x_box < 124.0, "Vehicle passed cleanly through virtual collision box at x=128 (reached x=%.2fm)" % min_x_box)
	check(peak_kmh_box > 20.0 and box_blocked and min_x_box > 106.5 and min_x_box < 114.0, "Vehicle impacted native rotated solid beginbox cleanly (x=%.2fm peak=%.1fkm/h hit=%s held_dx=%.2fm held=%.1fkm/h)" % [min_x_box, peak_kmh_box, str(box_hit), hold_dx, hold_kmh])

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
	_test_turbo_soundscript_modulation()
	_test_camera_mode_visibility(main)
	_test_particle_templates(main)
	await _test_lamp_signature(main, sim)
	await _test_loading_screen(main)
	await _test_winter_mode(main)
	await _test_radio(main)
	await _test_garage_saves(main)
	await _test_missions(main)
	await _test_traffic(main)
	await _test_survey_map(main, sim)
	await _test_compat_mechanisms_sections(main, sim)
	await _test_touch_scrolling(main)
	await _test_paint_and_skins(main)

	print("\n============================================================")
	print("RESULT: %d PASSED, %d FAILED" % [passed, failed])
	print("============================================================")
	_restore_user_settings()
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

func _test_turbo_soundscript_modulation() -> void:
	# default_turbo-style soundscript: gain = 1.852E-12 * v^2 (square term must survive parsing),
	# pitch = v / ref with the upstream pitchgain cutoff below ref/5.
	var VA = load("res://scripts/VehicleAudio.gd")
	check(is_equal_approx(float("1.852E-12"), 1.852e-12), "Soundscript factors parse scientific notation (1.852E-12)")
	var cfg := {"pitch_source": "turbo_rpm", "gain_source": "turbo_rpm", "pitch_factors": [0.0, 1.0], "gain_factors": [0.0, 0.0, 1.852e-12]}
	var hi: Dictionary = VA.turbo_modulation(cfg, 200000.0, 400000.0)
	check(not hi.is_empty() and is_equal_approx(float(hi["pitch"]), 2.0) and absf(float(hi["gain"]) - 0.2963) < 0.001, "Turbo soundscript modulation follows upstream (pitch=v/ref, gain=sq*v^2)")
	var lo: Dictionary = VA.turbo_modulation(cfg, 200000.0, 30000.0)
	check(not lo.is_empty() and float(lo["gain"]) == 0.0, "Turbo sound is cut below ref_pitch/5 (pitchgain cutoff)")
	check(VA.turbo_modulation({"pitch_source": "engine_rpm"}, 1000.0, 5000.0).is_empty(), "Non-turbo soundscripts fall back to the heuristic turbo loop")

func _test_camera_mode_visibility(main: Node) -> void:
	# prop_camera_mode / flexbody_camera_mode semantics (upstream CAMERA_MODE_*)
	var ok: bool = main.ror_camera_mode_visible(-2, false, 0) and main.ror_camera_mode_visible(-2, true, 1) \
		and not main.ror_camera_mode_visible(-3, false, 0) and not main.ror_camera_mode_visible(-3, true, 0) \
		and main.ror_camera_mode_visible(-1, false, 0) and not main.ror_camera_mode_visible(-1, true, 0) \
		and main.ror_camera_mode_visible(1, true, 1) and not main.ror_camera_mode_visible(1, true, 0) \
		and not main.ror_camera_mode_visible(0, false, 0)
	check(ok, "prop/flexbody camera modes: -3 hidden, -2 always, -1 exterior only, N only in cinecam N")

func _test_particle_templates(main: Node) -> void:
	# Built-in RoR templates load from res://assets/particles; mod scripts parse the same way.
	var dust := OgreParticleTemplates.get_template("tracks/Dust")
	var em: Dictionary = (dust.get("emitters", [{}]) as Array)[0] if not dust.is_empty() else {}
	check(not dust.is_empty() and is_equal_approx(float(dust["width"]), 0.6) and is_equal_approx(float(em.get("rate", 0)), 20.0)
		and is_equal_approx(float(em.get("angle_deg", 0)), 85.0) and is_equal_approx(float(dust["fade"].a), -0.08)
		and (dust["force"] as Vector3).is_equal_approx(Vector3(0.2, 0.1, 0.1)), "Built-in tracks/Dust particle template parsed (size, rate, cone, fader, force)")
	var n := OgreParticleTemplates.register_text("particle_system mod/Exhaust\n{\n material Mod/SootMat\n particle_width 0.4\n particle_height 0.4\n emitter Point\n {\n  emission_rate 30\n  direction 0 0 1\n  velocity_min 2\n  velocity_max 4\n  time_to_live 1.5\n  colour 0.1 0.1 0.1 0.8 // dark soot\n }\n affector Scaler\n {\n  rate 0.5\n }\n}\n")
	var mt := OgreParticleTemplates.get_template("mod/Exhaust")
	check(n == 1 and not mt.is_empty() and is_equal_approx(float(mt["scaler"]), 0.5)
		and is_equal_approx(float((mt["emitters"] as Array)[0]["ttl_max"]), 1.5), "Mod particle_system scripts register by name")
	# Puffs are spawned through the shared smoke pool
	var fx = main.tire_effects if "tire_effects" in main else null
	if fx != null:
		var before: int = fx._puffs.size()
		fx._spawn_custom_puff({"pos": Vector3(0, 1, 0), "dir": Vector3.UP, "active": true}, mt, (mt["emitters"] as Array)[0], 200)
		var p: Dictionary = fx._puffs.back()
		check(fx._puffs.size() == before + 1 and is_equal_approx(float(p["max_age"]), 1.5) and float(p["alpha"]) > 0.7, "Custom particle puff spawned with template lifetime/colour")
		fx._puffs.pop_back()

func _test_lamp_signature(main: Node, sim: Node) -> void:
	# Lamp emitter uploads are gated by the core flare-intensity signature: dark -> 0, lit -> non-zero and changes.
	var idx: int = sim.get_active_vehicle_index()
	var was_paused: bool = sim.is_paused()
	sim.set_paused(false)
	sim.set_ignition_contact(true)
	sim.set_headlight_mode(0)
	sim.set_fog_lights(false)
	_step(sim, 0.5)
	await _wait(1)
	var sig_dark: int = sim.get_lamp_signature_for(idx)
	sim.set_headlight_mode(1)
	_step(sim, 0.5)
	await _wait(1)
	var sig_low: int = sim.get_lamp_signature_for(idx)
	sim.set_headlight_mode(2)
	_step(sim, 0.5)
	await _wait(1)
	var sig_high: int = sim.get_lamp_signature_for(idx)
	var emitters: Array = sim.get_lamp_emitters_for(idx)
	check(sig_low != 0 and sig_high != 0 and sig_low != sig_high, "Lamp signature reacts to headlight mode (low=%d high=%d)" % [sig_low, sig_high])
	check(not emitters.is_empty(), "Lit headlights produce lamp emitters (%d)" % emitters.size())
	sim.set_headlight_mode(0)
	_step(sim, 0.5)
	await _wait(1)
	check(sim.get_lamp_signature_for(idx) == sig_dark, "Lamp signature returns to its dark value after switching lights off")
	sim.set_paused(was_paused)

func _test_loading_screen(main: Node) -> void:
	print("\n--- SUITE: Map loading screen ---")
	var prev_state = main.app_state
	main._set_app_state(main.AppState.MAP_SELECT)
	main.pending_terrain_idx = main.loaded_terrain_idx
	main.loaded_terrain_idx = -1   # force a real reload through the selector button
	main.btn_map_load.emit_signal("pressed")
	var shown: bool = main.loading_async and main.loading_screen != null and main.loading_screen.visible
	check(shown, "Load & Play shows the loading screen right away (button does not freeze)")
	var frames := 0
	var t0 := Time.get_ticks_msec()
	while main.loading_async and Time.get_ticks_msec() - t0 < 60000:
		await process_frame
		frames += 1
	check(not main.loading_async and frames >= 2, "Loading screen keeps redrawing while the map loads (%d frames)" % frames)
	check(main.app_state == main.AppState.PLAYING and main.sim_node.get_vehicle_count() > 0 and not main.loading_screen.visible,
		"After loading: playing, vehicle spawned, loading screen gone")
	check(not main.sim_node.is_paused(), "Physics is running again after loading")
	main.btn_map_load.emit_signal("pressed")
	check(not main.loading_async, "Same map + vehicle present: Load & Play skips the loading screen")
	main._set_app_state(prev_state)

func _test_garage_saves(main: Node) -> void:
	print("\n--- SUITE: Garage saves (MY BUILDS) ---")
	var gs = main.garage_saves
	var sim: Node = main.sim_node
	var file_bak := FileAccess.get_file_as_bytes(gs.FILE) if FileAccess.file_exists(gs.FILE) else PackedByteArray()
	var had_file := FileAccess.file_exists(gs.FILE)
	var saves_bak: Array = gs.saves.duplicate(true)
	gs.saves.clear()
	check(gs != null and sim.get_vehicle_count() > 0, "Garage: saves store ready with a vehicle to save")
	var ai: int = sim.get_active_vehicle_index()
	var cust: Dictionary = main.vehicle_slots[ai].get("custom", {}).duplicate(true)
	cust["paint"] = [0.11, 0.36, 0.88, 1.0]
	cust["finish"] = 1
	main.apply_vehicle_custom_for(ai, cust)
	sim.set_vehicle_tuning(1.3, 1.1, 0.8, 0.04)
	sim.set_tyre_pressure(28.0)
	var gear := int(sim.get_tyre_info().get("gear", 0))
	if gear == 1:
		sim.set_tyre_kind(2)
	var id: String = main.garage_save_current_prompt()
	check(not id.is_empty() and gs.saves.size() == 1, "Garage: current vehicle saved")
	var sv: Dictionary = gs.get_save(id)
	check(absf(float(sv["tuning"]["power"]) - 1.3) < 0.01 and absf(float(sv["tuning"]["psi"]) - 28.0) < 0.6, "Garage: tuning captured (power %.2f, %.1f psi)" % [float(sv["tuning"]["power"]), float(sv["tuning"]["psi"])])
	check(int(sv["custom"].get("finish", -1)) == 1 and absf(float(sv["custom"]["paint"][2]) - 0.88) < 0.01, "Garage: paint + finish captured")
	check(not gs.resolve(sv).is_empty(), "Garage: save resolves to an installed vehicle")
	# Reset the car, then load the build back.
	sim.set_vehicle_tuning(1.0, 1.0, 1.0, 0.0)
	sim.set_tyre_pressure(34.0)
	check(gs.load_save(id, false), "Garage: build loads (vehicle replaced)")
	await _wait(2)
	var tune: Dictionary = sim.get_vehicle_tuning()
	check(absf(float(tune["power_mul"]) - 1.3) < 0.01 and absf(float(tune["ride_height_m"]) - 0.04) < 0.005 and absf(sim.get_tyre_pressure() - 28.0) < 0.6, "Garage: tuning restored after load")
	var ai2: int = sim.get_active_vehicle_index()
	check(int(main.vehicle_slots[ai2].get("custom", {}).get("finish", -1)) == 1, "Garage: paint restored after load")
	if gear == 1:
		check(int(sim.get_tyre_info().get("kind", 0)) == 2, "Garage: studded tyres restored after load")
	# UI: MY BUILDS tab.
	main._set_app_state(main.AppState.VEHICLE_SELECT)
	await _wait(2)
	check(main.garage_filter_btns.has("saved"), "Garage: MY BUILDS tab exists")
	main._garage_ui._set_garage_category("saved")
	await _wait(2)
	var cards := 0
	for c in main.vehicle_grid.get_children():
		if str(c.get_meta("save_id", "")) == id:
			cards += 1
	check(cards == 1 and main.vehicle_grid.find_child("GarageSaveCurrentCard", false, false) != null, "Garage: build card + 'save current' card shown")
	check(main.pending_save_id == id and main.specs_list.find_child("GarageDelete", true, false) != null, "Garage: details panel with actions for the selected build")
	check(main.specs_list.get_child_count() >= 10, "Garage: details list all build info (%d rows)" % main.specs_list.get_child_count())
	gs.rename(id, "Синяя ракета")
	check(str(gs.get_save(id)["name"]) == "Синяя ракета", "Garage: rename")
	gs.load_all()
	check(gs.saves.size() == 1 and str(gs.saves[0]["name"]) == "Синяя ракета", "Garage: saves persist on disk")
	# Sharing: .rixbuild file out, back in as a new build (no local paths inside).
	check(main.specs_list.find_child("GarageShare", true, false) != null and main.vehicle_grid.find_child("GarageImportCard", false, false) != null, "Garage: share button + import card shown")
	var share_path := "user://_test_share.rixbuild"
	check(gs.export_file(id, "user://_test_share"), "Share: build exported to a .rixbuild file")
	var share_txt := FileAccess.get_file_as_string(share_path)
	var share_json: Variant = JSON.parse_string(share_txt)
	check(share_json is Dictionary and str(share_json.get("format", "")) == "rixof-build" and share_txt.find("user://") == -1 and share_txt.find("res://") == -1,
		"Share: file is rixof-build JSON without local paths")
	var imp_id: String = gs.import_file(share_path)
	var imp: Dictionary = gs.get_save(imp_id)
	check(not imp_id.is_empty() and imp_id != id and str(imp.get("name", "")) == "Синяя ракета" and absf(float(imp["tuning"]["power"]) - 1.3) < 0.01
		and int(imp["custom"].get("finish", -1)) == 1, "Share: imported build keeps name, tuning and paint")
	check(gs.resolve(imp) == gs.resolve(gs.get_save(id)), "Share: imported build finds the same vehicle by mod id + config file")
	var bad: Dictionary = gs.parse_share_text("{\"format\": \"something-else\"}")
	check(bad.has("error"), "Share: foreign files are rejected")
	var crazy: Dictionary = gs.parse_share_text(JSON.stringify({"format": "rixof-build", "version": 1, "vehicle": {"family": "X"}, "tuning": {"power": 99.0, "psi": -5}}))
	check(float(crazy["tuning"]["power"]) <= 2.5 and float(crazy["tuning"]["psi"]) >= 20.0, "Share: tuning from a file is clamped to the slider ranges")
	gs.delete(imp_id)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(share_path))
	gs.delete(id)
	check(gs.saves.is_empty(), "Garage: delete")
	main._garage_ui._set_garage_category("all")
	main._set_app_state(main.AppState.PLAYING)
	sim.set_vehicle_tuning(1.0, 1.0, 1.0, 0.0)
	sim.set_tyre_pressure(34.0)
	if gear == 1:
		sim.set_tyre_kind(0)
	# Put the player's own saves back.
	if had_file:
		var f := FileAccess.open(gs.FILE, FileAccess.WRITE)
		f.store_buffer(file_bak)
		f.close()
	elif FileAccess.file_exists(gs.FILE):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(gs.FILE))
	gs.saves = saves_bak
	DirAccess.remove_absolute(ProjectSettings.globalize_path(gs.THUMB_DIR))   # only if left empty
	await _wait(2)

## AI traffic on an in-memory loop route (nothing is written to user://traffic).
func _test_traffic(main: Node) -> void:
	print("\n--- SUITE: Traffic ---")
	var sim: Node = main.sim_node
	var tr: Node = main.traffic
	var was := [tr.enabled, tr.source, tr.collisions, tr._routes]
	var rng_state: int = tr._rng.state
	tr._rng.seed = 154
	var p0: Vector3 = sim.get_vehicle_position()
	var pts: Array = []
	for i in 48:
		var a := TAU * float(i) / 48.0
		var q := p0 + Vector3(cos(a) * 60.0, 0, sin(a) * 60.0)
		pts.append([q.x, sim.get_surface_height_at(q.x, q.z), q.z, 12.0])
	tr.enabled = true
	tr.source = tr.SRC_MINE
	tr.collisions = tr.COL_NEAR
	tr._routes = [{"name": "t", "enabled": true, "two_way": true, "loop": true, "points": pts}]
	tr._rebuild_network()
	var n0: int = sim.get_vehicle_count()
	tr._spawn_one(true)
	tr._spawn_one(true)
	check(tr.car_count() == 2 and sim.get_vehicle_count() == n0 + 2, "Traffic: two kinematic cars spawned on a recorded loop")
	check(main.player_vehicle_count() == n0 and sim.is_actor_networked(n0), "Traffic: not counted / not drivable by the player")
	check(main.vehicle_slots.size() == sim.get_vehicle_count(), "Traffic: visual slots aligned with actors")
	var c0: Dictionary = tr._cars[0]
	var u0 := float(c0["u"])
	for i in 60:
		tr.tick(1.0 / 30.0)
	check(float(c0["u"]) > u0 + 5.0 or int(c0["e"]) >= 0 and float(c0["v"]) > 2.0, "Traffic: cars drive along the route")
	var tp: Vector3 = sim.get_vehicle_position_for(int(c0["actor"]))
	check(absf(tp.y - float(sim.get_surface_height_at(tp.x, tp.z))) < 2.5, "Traffic: car follows the ground")
	var roads: Array = sim.traffic_scan_roads(p0, 200.0, 4.0, false)
	check(roads is Array, "Traffic: auto road scan runs (%d roads)" % roads.size())
	# Simplified model: merged per material, built in the background, swapped in for a rigidly moved car.
	tr.debug_force_proxy = true
	var ai0 := int(c0["actor"])
	var slot0: Dictionary = main.vehicle_slots[ai0]
	var guard := 0
	while not bool(c0.get("proxy", false)) and guard < 300:
		guard += 1
		await _wait(1)
	var px: MeshInstance3D = slot0.get("proxy", null)
	var parts: Array = slot0.get("proxy_parts", [])
	var hidden_ok := not parts.is_empty()
	for p in parts:
		hidden_ok = hidden_ok and not (p as MeshInstance3D).visible
	check(bool(c0["frozen"]) and is_instance_valid(px) and px.visible and hidden_ok, "Traffic: far car shows its simplified model (%d parts hidden)" % parts.size())
	var surf := 0
	for p in parts:
		surf += (p as MeshInstance3D).mesh.get_surface_count()
	check(is_instance_valid(px) and px.mesh.get_surface_count() < surf, "Traffic: simplified model merges %d surfaces into %d" % [surf, px.mesh.get_surface_count() if is_instance_valid(px) else -1])
	# Headlights at night
	var hours_was: float = main.time_hours
	main.set_time_hours(23.0, false)
	await _wait(40)
	check(int(sim.get_light_state_for(ai0).get("headlight_mode", 0)) == 1, "Traffic: headlights on at night")
	var hl_was: bool = tr.headlights
	tr.headlights = false
	tr._update_headlights()
	check(int(sim.get_light_state_for(ai0).get("headlight_mode", 1)) == 0, "Traffic: headlights setting OFF keeps them off at night")
	tr.headlights = hl_was
	main.set_time_hours(13.0, false)
	await _wait(40)
	check(int(sim.get_light_state_for(ai0).get("headlight_mode", 1)) == 0, "Traffic: headlights off by day")
	main.set_time_hours(hours_was, false)
	# Keep the collision target under the falling car. A moving target can
	# leave the drop zone before contact, depending on frame timing.
	c0["v"] = 0.0
	c0["drv"] = 0.0
	# A hit still wakes the car: full model back, soft body.
	var cp: Vector3 = sim.get_vehicle_position_for(ai0)
	sim.teleport_active_vehicle(cp + Vector3(0, 2.2, 0), 0.0, false)
	guard = 0
	# Use simulated seconds, independent of headless frame rate. Update the
	# collision zone before dropping and consume the real native wake event.
	tr.tick(1.0 / 60.0)
	check(not c0.ghost, "Traffic: drop target is inside the collision zone")
	while int(c0["state"]) != tr.STATE_WRECK and guard < 120:
		guard += 1
		sim.step_simulation(1.0 / 60.0)
		tr.tick(1.0 / 60.0)
	await _wait(3)
	var shown := not parts.is_empty()
	for p in parts:
		shown = shown and (p as MeshInstance3D).visible
	check(int(c0["state"]) == tr.STATE_WRECK and not bool(c0["frozen"]) and not bool(c0.get("proxy", false)) and shown and not px.visible, "Traffic: hit car wakes and gets its full model back")
	tr.debug_force_proxy = false
	sim.teleport_active_vehicle(p0 + Vector3(0, 0.5, 0), 0.0, true)
	tr.clear_cars()
	check(sim.get_vehicle_count() == n0 and main.vehicle_slots.size() == n0, "Traffic: cleared without touching player cars")
	tr.enabled = was[0]
	tr.source = was[1]
	tr.collisions = was[2]
	tr._routes = was[3]
	tr._rng.state = rng_state
	tr._rebuild_network()


func _test_missions(main: Node) -> void:
	print("\n--- SUITE: Missions (AngelScript) ---")
	var sim: Node = main.sim_node
	var mm: Node = main.missions
	var prog_file := "user://missions_progress.json"
	var prog_bak := FileAccess.get_file_as_bytes(prog_file) if FileAccess.file_exists(prog_file) else PackedByteArray()
	var prog_had := FileAccess.file_exists(prog_file)
	check(ClassDB.class_exists("RoRScriptEngine"), "Scripting: RoRScriptEngine class registered by the GDExtension")
	var e = ClassDB.instantiate("RoRScriptEngine")
	check(e.compile("t", "int f(int a) { int s = 0; for (int i = 0; i < a; i++) s += i; return s; }") and int(e.call_function("f", [5])) == 10, "Scripting: compile + call with int args")
	e.compile("loop", "void f() { while (true) {} }")
	var t0 := Time.get_ticks_msec()
	e.set_budget_ms(30)
	e.call_function("f", [])
	check(Time.get_ticks_msec() - t0 < 1000 and str(e.get_last_error()).contains("aborted"), "Scripting: endless loop is aborted, game keeps running")
	check(not e.compile("bad", "void f() { nope(); }") and str(e.get_last_error()).contains("nope"), "Scripting: compile errors are reported")
	mm.mode_enabled = false
	check(not main.missions_mode and not mm.hud.visible and mm.checkpoints.is_empty(), "Missions: free roam has no mission HUD or markers")
	main.missions_mode = true
	mm.on_map_loaded(true)
	await _wait(2)
	check(mm.catalog.size() >= 5 and mm.board.visible, "Missions: board opens with the built-in missions (%d)" % mm.catalog.size())
	var all_ok := true
	for m in mm.catalog:
		if str(m["source"]) != "builtin":
			continue
		var ok: bool = mm.start(m)
		all_ok = all_ok and ok and mm.running
		mm.abort(false)
	check(all_ok, "Missions: every built-in mission compiles and starts")
	var sprint: Dictionary = {}
	for m in mm.catalog:
		if str(m["key"]) == "builtin:sprint":
			sprint = m
	check(mm.start(sprint) and mm.checkpoints.size() >= 3 and mm.hud.visible and not main.mission_map_points.is_empty(), "Missions: sprint lays out a route with checkpoints, HUD and minimap pins")
	await _wait(200)
	var guard := 0
	while not mm.finished and guard < 20:
		guard += 1
		var tg: Variant = mm.next_target()
		if tg == null:
			break
		sim.teleport_active_vehicle(tg + Vector3(0, 0.5, 0), 0.0, false)
		await _wait(6)
	check(mm.finished and mm.result_panel.visible and mm.checkpoints.is_empty(), "Missions: driving through all checkpoints finishes the sprint")
	check(float(mm.progress.get("builtin:sprint", {}).get("best", -1.0)) > 0.0, "Missions: best time recorded")
	mm.abort(false)
	main.missions_mode = false
	mm.on_map_loaded(false)
	check(not mm.board.visible and main.mission_map_points.is_empty(), "Missions: back to free roam clears everything")
	if prog_had:
		var f := FileAccess.open(prog_file, FileAccess.WRITE)
		f.store_buffer(prog_bak)
		f.close()
	elif FileAccess.file_exists(prog_file):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(prog_file))
	mm._load_progress()
	await _wait(2)

func _test_radio(main: Node) -> void:
	print("\n--- SUITE: Sound mix ---")
	var eng_was: float = main.mix_engine_volume
	var fx_was: float = main.mix_effects_volume
	var eb := AudioServer.get_bus_index("VehEngine")
	var fb := AudioServer.get_bus_index("VehEffects")
	check(eb >= 0 and fb >= 0 and AudioServer.get_bus_send(eb) == "VehicleExterior", "Mix: engine / effects buses feed the cabin-acoustics bus")
	var eng_on_bus := 0
	for ep in main.vehicle_audio._engine_players:
		if ep["player"] != null and (ep["player"] as AudioStreamPlayer).bus == "VehEngine":
			eng_on_bus += 1
	check(eng_on_bus > 0 and eng_on_bus == main.vehicle_audio._engine_players.filter(func(e): return e["player"] != null).size(), "Mix: every engine layer plays on the engine bus (%d)" % eng_on_bus)
	check(main.mix_sliders.has("engine") and main.mix_sliders.has("effects") and main.mix_sliders.has("radio"), "Mix: Settings -> Audio has engine / effects / radio sliders")
	main.set_mix_volume("engine", 0.5, false)
	check(absf(AudioServer.get_bus_volume_db(eb) - linear_to_db(0.5)) < 0.1 and absf(float(main.mix_sliders["engine"].value) - 50.0) < 0.6, "Mix: engine at 50%% lowers its bus (%.1f dB)" % AudioServer.get_bus_volume_db(eb))
	main.set_mix_volume("effects", 0.0, false)
	check(AudioServer.is_bus_mute(fb), "Mix: effects at 0% mutes them")
	main.set_mix_volume("engine", eng_was, false)
	main.set_mix_volume("effects", fx_was, false)

	print("\n--- SUITE: Car radio ---")
	var radio: Node = main.radio
	check(radio != null and AudioServer.get_bus_index("Radio") >= 0, "Radio: player + Radio bus created")
	var dir := OS.get_user_data_dir().path_join("_radio_test")
	DirAccess.make_dir_recursive_absolute(dir.path_join("sub"))
	for nm in ["b_song.wav", "sub/a_song.wav", "c_song.wav"]:
		var w := AudioStreamWAV.new()
		w.format = AudioStreamWAV.FORMAT_16_BITS
		w.mix_rate = 22050
		var pcm := PackedByteArray()
		pcm.resize(22050 * 2 * 3)   # 3 s
		for i in range(0, pcm.size(), 2):
			pcm.encode_s16(i, int(sin(float(i) * 0.05) * 8000.0))
		w.data = pcm
		w.save_to_wav(dir.path_join(nm))
	FileAccess.open(dir.path_join("notes.txt"), FileAccess.WRITE).store_string("x")
	radio._on_folder_picked(dir)
	check(radio.tracks.size() == 3, "Radio: folder scan finds 3 wav songs (sub-folder too, txt skipped) — got %d" % radio.tracks.size())
	check(radio.current_title() != "", "Radio: a song is selected after picking a folder")
	await _wait_seconds(0.6)
	radio.feed(0.1, Vector3.ZERO, true, 0.0)
	await _wait(2)
	check(radio._player.stream != null and radio.is_playing(), "Radio: song loaded off-thread and playing")
	check(radio.length() > 2.5, "Radio: length known (%.1f s)" % radio.length())
	radio.seek(1.5)
	check(absf(radio.play_pos() - 1.5) < 0.4, "Radio: seek works")
	# Resume: the song and the spot survive a restart (settings saved, loaded fresh).
	var rcfg := ConfigFile.new()
	radio.save_cfg(rcfg)
	var r2 = load("res://scripts/main/RadioPlayer.gd").new()
	r2.load_cfg(rcfg)
	r2.tracks = radio.tracks.duplicate(true)
	r2._find_resume_track()
	check(r2.index == radio.index and absf(float(r2._resume_pos) - 1.5) < 0.5, "Radio: song and position remembered for the next start (%d, %.1f s)" % [r2.index, float(r2._resume_pos)])
	r2.free()
	radio.set_volume_out(0.3)
	radio.feed(0.1, Vector3.ZERO, false, 0.0)
	var vol_out_db: float = radio._player.volume_db
	radio.feed(0.1, Vector3.ZERO, true, 0.0)
	check(absf(radio.current_volume() - radio.volume) < 0.001 and vol_out_db < radio._player.volume_db - 3.0, "Radio: separate volume outside the car")
	radio.set_volume_out(radio.volume)
	var first: int = radio.index
	radio.next()
	check(radio.index != first, "Radio: next track")
	radio.prev()
	check(radio.index == first, "Radio: previous track")
	radio.cycle_repeat()
	check(radio.repeat == radio.Repeat.ONE, "Radio: repeat cycles ALL -> ONE")
	for i in 30:
		radio.feed(0.1, Vector3.ZERO, false, 0.0)
	check(radio._lpf.cutoff_hz < 1500.0, "Radio: muffled outside with doors closed (%.0f Hz)" % radio._lpf.cutoff_hz)
	for i in 30:
		radio.feed(0.1, Vector3.ZERO, false, 1.0)
	check(radio._lpf.cutoff_hz > 7000.0, "Radio: clearer with a door open (%.0f Hz)" % radio._lpf.cutoff_hz)
	for i in 30:
		radio.feed(0.1, Vector3.ZERO, true, 0.0)
	check(radio._lpf.cutoff_hz > 15000.0, "Radio: full sound inside the cabin")
	main.toggle_radio_panel()
	await _wait(2)
	check(main.radio_panel != null and main.radio_panel.visible and main.radio_panel.find_child("RadioList", true, false) != null, "Radio: panel opens from the radial action")
	var rlist: Control = main.radio_panel.find_child("RadioList", true, false)
	check(main.radio_panel.compact and not rlist.visible and main.radio_panel.find_child("RadioSeek", true, false).visible, "Radio: opens compact (song, seek, transport; no list)")
	main.radio_panel.set_compact(false)
	check(rlist.visible, "Radio: EXPAND shows the track list and source buttons")
	main.radio_panel.set_compact(true)
	check(main.quick_radio_btn != null and main.quick_radio_btn.get_parent() == main.quick_slowmo_btn.get_parent(), "Radio: FM quick button in the top bar")
	main.toggle_radio_panel()
	radio.clear_library()
	check(not radio.has_tracks() and not radio.is_playing(), "Radio: clearing the library stops it")
	for nm in ["b_song.wav", "sub/a_song.wav", "c_song.wav", "notes.txt"]:
		DirAccess.remove_absolute(dir.path_join(nm))
	DirAccess.remove_absolute(dir.path_join("sub"))
	DirAccess.remove_absolute(dir)

func _test_winter_mode(main: Node) -> void:
	print("\n--- SUITE: Winter mode ---")
	var sim: Node = main.sim_node
	var prev_on: bool = main.winter_mode
	var prev_fall: int = main.snowfall_level
	if prev_on:
		main.set_winter_mode(false)
	var p: Vector3 = sim.get_vehicle_position()
	var gm_summer: String = sim.get_ground_model_name_at(p.x, p.z)
	var tm = main.terrain_mesh_inst.material_override if main.terrain_mesh_inst != null else null
	var summer_shader: Shader = tm.shader if tm is ShaderMaterial else null
	main.set_snowfall_level(1)
	main.set_winter_mode(true)
	var gm_winter: String = sim.get_ground_model_name_at(p.x, p.z)
	check(sim.is_winter_mode(), "Winter on: physics winter mode enabled")
	check(gm_winter in ["snow", "packed_snow", "ice"], "Winter on: ground under the car is snow (%s -> %s)" % [gm_summer, gm_winter])
	check(tm is ShaderMaterial and tm.shader.code.contains("snow_mask"), "Winter on: terrain uses the snow shader variant")
	check(main._winter._swaps.size() > 0, "Winter on: map objects got snow materials (%d swaps)" % main._winter._swaps.size())
	main.weather.arrive()
	await process_frame
	check(main.weather.snow() > 0.0 and main.weather.fx._snow.visible and not main.weather.fx._rain.visible, "Winter on: it snows")
	var cfg := ConfigFile.new()
	check(cfg.load(main.SETTINGS_CFG_PATH) == OK and bool(cfg.get_value("graphics", "winter_mode", false)), "Winter on is saved in settings")
	# Deep snow: physics field + rut surface follow the SUGROBY level; NONE removes both.
	var prev_depth: int = main.snow_depth_level
	main.set_snow_depth_level(3)
	check(sim.get_snow_base_info().size() >= 7 and main._winter.deep_active(), "Deep snow on: snow field built for the map")
	for _f in 6:
		await process_frame
	var surf = main.get_node_or_null("SnowSurface")
	check(surf is MeshInstance3D and surf.visible, "Deep snow on: rut surface follows the car")
	main.set_snow_depth_level(0)
	await process_frame
	check(sim.get_snow_base_info().is_empty() and not main._winter.deep_active(), "Snow depth NONE: no deep snow")
	main.set_snow_depth_level(prev_depth)
	var gfx: Node = main.tab_graphics
	check(gfx != null and gfx.get_node_or_null("BtnWinter") != null and gfx.get_node_or_null("BtnWeather") != null and gfx.get_node_or_null("BtnSnowDepth") != null,
		"Graphics settings have WINTER / WEATHER / SNOW DEPTH")
	main.set_snowfall_level(0)
	main.weather.arrive()
	await process_frame
	check(not main.weather.fx._snow.visible, "Snowfall OFF: nothing falls")
	main.set_winter_mode(false)
	await process_frame
	check(not sim.is_winter_mode() and sim.get_ground_model_name_at(p.x, p.z) == gm_summer, "Winter off: ground model restored (%s)" % gm_summer)
	check(tm is ShaderMaterial and tm.shader == summer_shader, "Winter off: terrain shader restored")
	check(main._winter._swaps.size() == 0, "Winter off: all object materials restored")
	# The SEASON row in the map selector: chosen there, applied on LOAD & DRIVE, Back changes nothing.
	var picker = main.season_picker
	check(picker != null and main.map_selector_panel.is_ancestor_of(picker), "Map selector has the SEASON row")
	var prev_state = main.app_state
	main.pending_terrain_idx = main.loaded_terrain_idx
	main._set_app_state(main.AppState.MAP_SELECT)
	picker.get_node("BtnSeasonWinter").emit_signal("pressed")
	check(picker.get_node("BtnWeather").visible and picker.get_node("BtnSnowDepth").visible and not main._winter.applied, "Picking WINTER shows WEATHER and SNOW DEPTH, nothing applied before loading")
	main._set_app_state(main.AppState.MENU)
	main._set_app_state(main.AppState.MAP_SELECT)
	check(not picker.winter, "Reopening the selector without loading resets the choice to the current season")
	picker.get_node("BtnSeasonWinter").emit_signal("pressed")
	main.btn_map_load.emit_signal("pressed")
	check(main.winter_mode and main._winter.applied and sim.is_winter_mode(), "LOAD & DRIVE with WINTER (same map) turns winter on")
	main._set_app_state(main.AppState.MAP_SELECT)
	check(picker.winter and picker.get_node("BtnSeasonWinter").text != "", "Selector shows the current season (winter)")
	picker.get_node("BtnSeasonSummer").emit_signal("pressed")
	main.btn_map_load.emit_signal("pressed")
	check(not main.winter_mode and not main._winter.applied and main._winter._swaps.size() == 0, "LOAD & DRIVE with SUMMER turns winter off again")
	var ss = main.get_node_or_null("SnowSurface")
	check(sim.get_snow_base_info().is_empty() and (ss == null or ss.is_queued_for_deletion()), "Summer: no deep snow left")
	main._set_app_state(prev_state)
	# Tyres in the configurator (TUNING): wheeled car gets STANDARD / WINTER / STUDDED.
	var ti: Dictionary = sim.get_tyre_info()
	check(int(ti.get("gear", -1)) == 1 and int(ti.get("kind", -1)) == 0, "Car: wheels, standard tyres by default")
	main.open_configurator()
	await process_frame
	var b_stud = main.configurator_ui.find_child("BtnTyre2", true, false)
	check(b_stud is Button, "Configurator offers studded tyres")
	if b_stud is Button:
		b_stud.emit_signal("pressed")
	check(int(sim.get_tyre_info().get("kind", -1)) == 2, "Studded tyres applied to the car")
	sim.set_tyre_kind(0)
	if main.has_method("close_configurator"):
		main.close_configurator()
	else:
		main.configurator_ui.visible = false
	main.set_snowfall_level(prev_fall)
	if prev_on:
		main.set_winter_mode(true)

func _test_survey_map(main: Node, sim: Node) -> void:
	var r: Rect2 = sim.get_terrain_world_rect()
	check(r.size.x > 16.0 and r.size.y > 16.0, "Terrain world rect is sane (%s)" % str(r))
	var img: Image = sim.render_minimap_image(128)
	check(img != null and img.get_width() == 128 and img.get_height() == 128, "Minimap image renders at the requested size")
	if img != null:
		# Relief must not be a flat fill: sample a grid and require some variety.
		var seen := {}
		for y in range(0, 128, 16):
			for x in range(0, 128, 16):
				seen[img.get_pixel(x, y).to_html(false)] = true
		var hs: Array[float] = []
		for k in range(9):
			hs.append(float(sim.get_terrain_height_at(r.position.x + r.size.x * (0.1 + 0.1 * k), r.position.y + r.size.y * (0.9 - 0.1 * k))))
		var relief: float = hs.max() - hs.min()
		var c0: Color = img.get_pixel(64, 64)
		check(c0.get_luminance() > 0.05, "Minimap image is not black (centre %s)" % c0.to_html(false))
		if relief > 2.0:
			check(seen.size() > 3, "Hilly terrain gives a shaded minimap (%d distinct samples)" % seen.size())
	var uv := SurveyMap.world_to_uv(Vector3(r.position.x + r.size.x * 0.25, 0, r.position.y + r.size.y * 0.75), r)
	check(uv.distance_to(Vector2(0.25, 0.75)) < 1e-4, "Survey map world->uv mapping (north = -Z up)")
	var idx: int = sim.get_active_vehicle_index()
	var d: Vector3 = sim.get_vehicle_direction_for(idx)
	check(absf(d.length() - 1.0) < 0.05 and d.is_equal_approx(sim.get_vehicle_direction()), "Per-actor direction matches the active vehicle direction")
	var pref_before: int = main.survey_map_pref
	var zoom_before: int = main.survey_map_small_zoom
	check(main.survey_map != null and main.survey_map.mode == pref_before, "Corner map follows the saved preference after terrain load (pref=%d)" % pref_before)
	main._set_survey_map_mode(SurveyMap.Mode.OFF, false)
	check(main.survey_map_pref == 0, "Turning the map off is remembered")
	var sm: SurveyMap = main.survey_map
	check(sm != null and sm.map_texture != null and not sm.visible, "Survey map exists with a texture after terrain load")
	main._cycle_survey_map()
	await _wait(2)
	check(sm.mode == SurveyMap.Mode.SMALL and sm.visible and sm.is_point_in_small_map(sm._small_rect.get_center()), "U cycles map to the corner view")
	# ---- interactive map (touch-first) ----
	sm.markers_file = "user://test_survey_markers.cfg"
	DirAccess.remove_absolute(ProjectSettings.globalize_path(sm.markers_file))
	sm.load_markers()
	var hud_was_visible: bool = main.hud_root.visible
	main.hud_root.visible = true
	_sm_off = sm.global_position
	var r0: int = sm.small_range_idx
	check(main._survey_map_input(_touch(sm.button_rect("s_zoom_in").get_center(), true)) and sm.small_range_idx == r0 - 1 and sm.mode == SurveyMap.Mode.SMALL, "Corner map + button zooms in without opening the overview")
	main._survey_map_input(_touch(sm.button_rect("s_zoom_out").get_center(), true))
	check(sm.small_range_idx == r0, "Corner map - button zooms back out")
	check(main._survey_map_input(_touch(sm._small_rect.get_center() - Vector2(20, 20), true)) and sm.mode == SurveyMap.Mode.BIG, "Tapping the corner map opens the overview")
	check(not main._survey_map_input(_touch(Vector2(5, 5), false, 7)), "A finger that started before the overview (pedal/wheel) is released to the game")
	var range0: float = sm.big_range
	main._survey_map_input(_touch(sm.button_rect("zoom_in").get_center(), true))
	check(sm.big_range < range0 * 0.7, "Overview + button zooms in (%.0f -> %.0f m)" % [range0, sm.big_range])
	# Pinch out with two fingers zooms in further, keeping the midpoint's world spot
	var mid: Vector2 = sm._big_rect.get_center()
	var w_mid: Vector3 = sm.big_screen_to_world(mid)
	var range1: float = sm.big_range
	main._survey_map_input(_touch(mid - Vector2(60, 0), true, 0))
	main._survey_map_input(_touch(mid + Vector2(60, 0), true, 1))
	main._survey_map_input(_drag(mid - Vector2(120, 0), 0))
	main._survey_map_input(_drag(mid + Vector2(120, 0), 1))
	main._survey_map_input(_touch(mid - Vector2(120, 0), false, 0))
	main._survey_map_input(_touch(mid + Vector2(120, 0), false, 1))
	var w_mid2: Vector3 = sm.big_screen_to_world(mid)
	check(sm.big_range < range1 * 0.7 and Vector2(w_mid.x - w_mid2.x, w_mid.z - w_mid2.z).length() < range1 * 0.02, "Pinch zooms around the fingers (%.0f -> %.0f m)" % [range1, sm.big_range])
	check(sm.mode == SurveyMap.Mode.BIG and sm.popup_kind() == "", "Pinch neither closes the map nor opens a popup")
	# Drag pans: the world point under the finger follows it
	var p0: Vector2 = mid + Vector2(-50, 30)
	var w0: Vector3 = sm.big_screen_to_world(p0)
	main._survey_map_input(_touch(p0, true, 2))
	main._survey_map_input(_drag(p0 + Vector2(80, -40), 2))
	main._survey_map_input(_touch(p0 + Vector2(80, -40), false, 2))
	var w1: Vector3 = sm.big_screen_to_world(p0 + Vector2(80, -40))
	check(Vector2(w0.x - w1.x, w0.z - w1.z).length() < sm.big_range * 0.01, "Dragging pans the map under the finger")
	# Long press -> popup -> place marker
	sm.center_on_player()
	var spot: Vector2 = mid + Vector2(-90, 40)
	var spot_w: Vector3 = sm.big_screen_to_world(spot)
	main._survey_map_input(_touch(spot, true, 3))
	await _wait_seconds(0.7)
	check(sm.popup_kind() == "point", "Long press opens the teleport / marker popup")
	main._survey_map_input(_touch(spot, false, 3))
	main._survey_map_input(_touch(sm.popup_button_rect("mark").get_center(), true, 4))
	check(sm.markers.size() == 1 and Vector2(sm.markers[0]["pos"].x - spot_w.x, sm.markers[0]["pos"].z - spot_w.z).length() < 1.0, "PLACE MARKER stores a marker at the pressed spot")
	var saved := ConfigFile.new()
	saved.load(sm.markers_file)
	check((saved.get_value("markers", sm.terrain_id, []) as Array).size() == 1, "Markers are saved per map (%s)" % sm.terrain_id)
	sm.markers.clear()
	sm.load_markers()
	check(sm.markers.size() == 1, "Markers load back from disk")
	# Tap marker -> teleport there
	var mpos: Vector2 = sm.big_world_to_screen(sm.markers[0]["pos"])
	main._survey_map_input(_touch(mpos, true, 5))
	main._survey_map_input(_touch(mpos, false, 5))
	check(sm.popup_kind() == "marker", "Tapping a marker opens its popup")
	var was_paused: bool = sim.is_paused()
	sim.set_paused(false)
	main._survey_map_input(_touch(sm.popup_button_rect("teleport").get_center(), true, 6))
	_step(sim, 0.3)
	await _wait(1)
	var vp: Vector3 = sim.get_vehicle_position()
	check(Vector2(vp.x - spot_w.x, vp.z - spot_w.z).length() < 6.0, "TELEPORT HERE moves the car to the marker (%.1f m off)" % Vector2(vp.x - spot_w.x, vp.z - spot_w.z).length())
	check(sm.mode == SurveyMap.Mode.SMALL, "Teleport closes the overview back to the corner view")
	sim.set_paused(was_paused)
	# Delete the marker
	main._set_survey_map_mode(SurveyMap.Mode.BIG, false)
	sm.center_on_player()
	sm.open_marker_popup(0)
	main._survey_map_input(_touch(sm.popup_button_rect("delete").get_center(), true, 8))
	check(sm.markers.is_empty(), "DELETE MARKER removes it")
	# Close button and wrap-around
	main._survey_map_input(_touch(sm.button_rect("close").get_center(), true, 9))
	check(sm.mode == SurveyMap.Mode.SMALL, "Close button returns to the corner view")
	check(not main._survey_map_input(_touch(Vector2(5, 5), true)), "Taps outside the corner map pass through to the game")
	main._cycle_survey_map()
	main._cycle_survey_map()
	check(sm.mode == SurveyMap.Mode.OFF and not sm.visible, "Map cycle wraps back to off")
	main.hud_root.visible = false
	main._set_survey_map_mode(SurveyMap.Mode.SMALL, false)
	check(not main._survey_map_input(_touch(sm._small_rect.get_center(), true)) and sm.mode == SurveyMap.Mode.SMALL, "Map ignores taps while the HUD is hidden (menus)")
	main._set_survey_map_mode(SurveyMap.Mode.OFF, false)
	main.hud_root.visible = hud_was_visible
	DirAccess.remove_absolute(ProjectSettings.globalize_path(sm.markers_file))
	# Radial WORLD -> MAP is a show/hide switch; hidden map holds no picture and does not process
	main.hud_root.visible = true
	main._set_survey_map_mode(SurveyMap.Mode.SMALL, false)
	main._on_radial_action("survey_map")
	check(sm.mode == SurveyMap.Mode.OFF and main.survey_map_pref == 0 and not sm.is_processing(), "Radial MAP hides the map (remembered, no per-frame work)")
	var map_item: Dictionary = {}
	for it in main.radial_menu.world_items:
		if str(it["id"]) == "survey_map":
			map_item = it
	check(str(map_item.get("label", "")) == "SHOW MAP", "Radial item now reads SHOW MAP")
	main._rebuild_survey_map()
	check(sm.map_texture == null and sm.mode == SurveyMap.Mode.OFF, "Hidden map is not rendered on terrain load")
	main._on_radial_action("survey_map")
	check(sm.mode == SurveyMap.Mode.SMALL and main.survey_map_pref == 1 and sm.map_texture != null and str(map_item.get("label", "")) == "HIDE MAP", "Radial MAP shows it again (picture built on demand)")
	# A panel drawn over the corner map owns taps there (e.g. the commands panel close button)
	var cp: Control = main.commands_panel
	var cp_was: bool = cp.visible
	var cp_rect := Rect2(cp.global_position, cp.size)
	cp.visible = true
	var over := Rect2(sm._small_rect.position + sm.global_position, sm._small_rect.size)
	cp.global_position = over.position - Vector2(10, 10)
	cp.size = over.size + Vector2(20, 20)
	check(not main._survey_map_input(_touch(sm._small_rect.get_center(), true)) and sm.mode == SurveyMap.Mode.SMALL, "Tap on a panel above the corner map goes to the panel, not the map")
	cp.visible = cp_was
	cp.global_position = cp_rect.position
	cp.size = cp_rect.size
	# HUD layout slot (move / resize like the other HUD items)
	var had_layout: bool = main.hud_custom_layout.has("map")
	var saved_layout = main.hud_custom_layout.get("map", {}).duplicate() if had_layout else {}
	var area: Rect2 = main.hud_root.get_global_rect()
	main._set_hud_item_from_global_pos("map", area.position + Vector2(40, area.size.y * 0.4))
	sm._layout()
	var slot_r: Rect2 = main.survey_map_slot.get_global_rect()
	check(sm._small_rect.position.distance_to(slot_r.position - sm.global_position) < 1.0 and slot_r.position.x < area.size.x * 0.3, "Layout editor can move the mini-map (now at %s)" % str(slot_r.position))
	var map_w0: float = sm._small_rect.size.x
	main._set_hud_item_scale("map", 1.5)
	sm._layout()
	check(sm._small_rect.size.x > map_w0 * 1.3, "Layout editor can resize the mini-map (%.0f -> %.0f px)" % [map_w0, sm._small_rect.size.x])
	var moved_hit: bool = main._survey_map_input(_touch(sm._small_rect.get_center(), true))
	check(moved_hit and sm.mode == SurveyMap.Mode.BIG, "Tap on the moved mini-map still opens the overview")
	main._set_survey_map_mode(SurveyMap.Mode.SMALL, false)
	var ed := HudLayoutEditor.new()
	ed.setup(main)
	check("map" in ed._active_item_ids(), "HUD layout editor lists the mini-map")
	main.survey_map_pref = 0
	check("map" in ed._active_item_ids() and not ed._is_shown("map"), "HUD layout editor keeps a hidden mini-map as an empty frame")
	ed._set_shown("map", true)
	check(ed._is_shown("map") and int(main.survey_map_pref) != 0, "HUD layout editor can bring the mini-map back")
	main.survey_map_pref = 1
	ed.free()
	if had_layout:
		main.hud_custom_layout["map"] = saved_layout
	else:
		main.hud_custom_layout.erase("map")
	main._apply_all_hud_item_layouts()
	# Phone with a notch: the HUD area is inset (~128 px on the left like a real 20:9 device).
	var saved_off := [main.hud_root.offset_left, main.hud_root.offset_right, main.hud_root.offset_top, main.hud_root.offset_bottom]
	main.hud_root.offset_left = 128.0
	main.hud_root.offset_right = -24.0
	await _wait(2)
	main._apply_all_hud_item_layouts()
	main._set_survey_map_mode(SurveyMap.Mode.SMALL, false)
	_sm_off = sm.global_position
	var vpr: Rect2 = main.get_viewport().get_visible_rect()
	var hud_r: Rect2 = main.hud_root.get_global_rect()
	var small_g := Rect2(sm._small_rect.position + sm.global_position, sm._small_rect.size)
	check(hud_r.encloses(small_g) and vpr.encloses(small_g), "Notched phone: corner map stays inside the safe HUD area (%s in %s)" % [str(small_g), str(hud_r)])
	check(main._survey_map_input(_touch(sm._small_rect.get_center() - Vector2(20, 20), true)) and sm.mode == SurveyMap.Mode.BIG, "Notched phone: tapping the corner map opens the overview")
	var big_g := Rect2(sm._big_rect.position + sm.global_position, sm._big_rect.size)
	check(hud_r.encloses(big_g), "Notched phone: overview panel stays inside the safe HUD area (%s in %s)" % [str(big_g), str(hud_r)])
	var close_g: Rect2 = Rect2(sm.button_rect("close").position + sm.global_position, sm.button_rect("close").size)
	check(vpr.encloses(close_g), "Notched phone: overview close button is on screen")
	main._survey_map_input(_touch(sm.button_rect("close").get_center(), true, 11))
	check(sm.mode == SurveyMap.Mode.SMALL, "Notched phone: close button works")
	main.hud_root.offset_left = saved_off[0]
	main.hud_root.offset_right = saved_off[1]
	main.hud_root.offset_top = saved_off[2]
	main.hud_root.offset_bottom = saved_off[3]
	await _wait(2)
	main._apply_all_hud_item_layouts()
	_sm_off = Vector2.ZERO
	main.hud_root.visible = hud_was_visible
	# Leave the player's real settings as they were
	main._set_survey_map_mode(pref_before, false)
	sm.small_range_idx = zoom_before
	main.survey_map_small_zoom = zoom_before
	main._save_persistent_settings()
	main._set_survey_map_mode(SurveyMap.Mode.OFF, false)
	main.survey_map_pref = pref_before
	main._save_persistent_settings()

var _sm_off := Vector2.ZERO  # SurveyMap global offset: tests give map-local points, events are screen space

func _touch(pos: Vector2, pressed: bool, index: int = 0) -> InputEventScreenTouch:
	var e := InputEventScreenTouch.new()
	e.position = pos + _sm_off
	e.pressed = pressed
	e.index = index
	return e

func _drag(pos: Vector2, index: int) -> InputEventScreenDrag:
	var e := InputEventScreenDrag.new()
	e.position = pos + _sm_off
	e.index = index
	return e

func _wait_seconds(t: float) -> void:
	# Wall-clock wait that still guarantees a few processed frames after the deadline
	# (software GL can run this scene at ~1 fps).
	var end := Time.get_ticks_msec() + int(t * 1000.0)
	while Time.get_ticks_msec() < end:
		await process_frame
	await process_frame
	await process_frame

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


# -----------------------------------------------------------------------------
# Compatibility report card, adaptive mechanism menu, RoR section configs
# -----------------------------------------------------------------------------
const TEST_MODS_DIR := "/home/komari/projects/rixof/test-mods/hub"
const MECH_TEST_TRUCKS := {
	"terex-rt-130 (crane)": "terex-rt-130/Terex-RT-130.truck",
	"komatsu-pc450 (excavator)": "komatsu-pc450lc8-grapple-poli/Komatsu-PC450LC-8-grapple.truck",
	"reachstacker-hrs-50": "reachstacker-hrs-50/6r49UID_reachstacker.truck",
	"komatsu-gd655 (grader)": "komatsu-gd655/komatsu-GD655.truck",
}

## Minimal commands / commands2 / rotators / rotators2 reader producing get_vehicle_commands()-like entries
## (description from the truck file, one entry per key pair) so the classifier is tested on real mod wording
## independently of the native library.
func _read_truck_commands(text: String) -> Array:
	var out: Array = []
	var by_pair: Dictionary = {}
	var section := ""
	for raw in text.split("\n"):
		var ln := raw.strip_edges()
		if ln.is_empty() or ln.begins_with(";") or ln.begins_with("//"):
			continue
		var toks := ln.replace(",", " ").replace("\t", " ").split(" ", false)
		if toks.size() == 1 and not toks[0].is_valid_float():
			section = toks[0].to_lower()
			continue
		if not toks[0].is_valid_int():
			if not (toks[0].begins_with("set_") or toks[0].begins_with("add_")):
				section = toks[0].to_lower()
			continue
		var ki := -1
		var di := -1
		var opt_i := -1
		var kind := "command"
		match section:
			"commands2":
				ki = 6; opt_i = 8; di = 9
			"commands":
				ki = 5; opt_i = 7; di = 8
			"rotators", "rotators2":
				ki = 11; kind = "rotator"
			_:
				continue
		if toks.size() <= ki + 1:
			continue
		var sk := int(toks[ki])
		var lk := int(toks[ki + 1])
		var desc := ""
		if kind == "rotator":
			for ti in range(toks.size() - 1, ki + 1, -1):
				var tk := str(toks[ti])
				if not tk.is_valid_float() and not tk.to_lower() in ["true", "false", "smooth"]:
					desc = tk
					break
		elif di < toks.size() and not str(toks[di]).is_valid_float():
			desc = str(toks[di])
		var opts := str(toks[opt_i]) if opt_i >= 0 and opt_i < toks.size() else ""
		var pid := "%d_%d" % [mini(sk, lk), maxi(sk, lk)]
		if by_pair.has(pid):
			var prev: Dictionary = by_pair[pid]
			if str(prev["description"]).is_empty() and not desc.is_empty():
				prev["description"] = desc
				prev["label"] = desc.replace("_", " ").capitalize()
			continue
		var e := {"short_key": sk, "long_key": lk, "description": desc, "label": desc.replace("_", " ").capitalize(),
			"is_1press": opts.find("p") != -1 or opts.find("o") != -1, "kind": kind, "progress": 0.0, "moving": 0}
		by_pair[pid] = e
		out.append(e)
	return out

func _layout_roles(layout: Dictionary) -> Dictionary:
	var roles: Dictionary = {}
	for e in layout.get("entries", []):
		roles[str(e["cls"]["role"])] = true
	return roles

func _test_compat_mechanisms_sections(main: Node, sim: Node) -> void:
	print("\n--- SUITE: Compatibility report / mechanism menu / section configs ---")
	var CR = main.COMPAT_REPORT_SCRIPT
	var ML = main.MECH_LAYOUT_SCRIPT
	var prev_lang := Loc.lang

	# 1. Russian plurals
	check(Loc.ru_plural(1, "секция", "секции", "секций") == "секция" and Loc.ru_plural(2, "секция", "секции", "секций") == "секции"
		and Loc.ru_plural(5, "секция", "секции", "секций") == "секций" and Loc.ru_plural(11, "секция", "секции", "секций") == "секций"
		and Loc.ru_plural(21, "секция", "секции", "секций") == "секция" and Loc.ru_plural(24, "секция", "секции", "секций") == "секции"
		and Loc.ru_plural(112, "секция", "секции", "секций") == "секций" and Loc.ru_plural(0, "секция", "секции", "секций") == "секций",
		"Russian plural forms: 1/2/5/11/21/24/112/0")
	check(Loc.ru_count(1, "секция", "секции", "секций") == "одна секция" and Loc.ru_count(2, "секция", "секции", "секций") == "две секции"
		and Loc.ru_count(5, "секция", "секции", "секций") == "пять секций" and Loc.ru_count(21, "секция", "секции", "секций") == "21 секция",
		"ru_count spells small numbers: одна секция / две секции / пять секций / 21 секция")
	check(CR.skipped_sections_text(1, true) == "Пропущена одна секция" and CR.skipped_sections_text(2, true) == "Пропущены две секции"
		and CR.skipped_sections_text(5, true) == "Пропущено пять секций" and CR.skipped_sections_text(2, false) == "2 sections skipped"
		and CR.skipped_sections_text(1, false) == "1 section skipped",
		"Skipped-sections line agrees verb and noun with the count (RU + EN)")

	# 2. Command classifier on real mod wording (truck files) + printed layouts for review
	if DirAccess.dir_exists_absolute(TEST_MODS_DIR):
		var layouts: Dictionary = {}
		for nm in MECH_TEST_TRUCKS.keys():
			var tpath: String = TEST_MODS_DIR.path_join(MECH_TEST_TRUCKS[nm])
			var cmds := _read_truck_commands(FileAccess.get_file_as_string(tpath))
			var lay: Dictionary = ML.build_layout(cmds, true)
			layouts[nm] = lay
			print("  [layout] %s (%d command pairs from truck file):\n%s" % [nm, cmds.size(), ML.layout_to_text(lay)])
		var r_terex := _layout_roles(layouts["terex-rt-130 (crane)"])
		check(str(layouts["terex-rt-130 (crane)"]["vehicle_type"]) == "crane" and r_terex.has("boom") and r_terex.has("winch")
			and r_terex.has("telescope") and r_terex.has("slew") and r_terex.has("outriggers") and not r_terex.has("other"),
			"Terex RT-130: crane with boom / hook winch / telescope / slew / outriggers, nothing unclassified")
		var t_rows: Array = layouts["terex-rt-130 (crane)"]["groups"][0]["rows"]
		check(t_rows.size() >= 3 and str(t_rows[0][0]["text"]) == "Поднять стрелу" and str(t_rows[1][0]["text"]) == "Поворот ←"
			and str(t_rows[1][1]["text"]) == "Поворот →" and str(t_rows[2][0]["text"]) == "Опустить стрелу",
			"Crane layout starts with the boom / slew cross")
		var hook_up_key := -1
		for row in t_rows:
			for cell in row:
				if str(cell.get("text", "")) == "Лебёдка ↑":
					hook_up_key = int(cell["key"])
		check(hook_up_key == 5, "Winch ↑ drives the rope-shortening key (hook_up_down 5/6 -> 5)")
		var r_kom := _layout_roles(layouts["komatsu-pc450 (excavator)"])
		check(str(layouts["komatsu-pc450 (excavator)"]["vehicle_type"]) == "excavator" and r_kom.has("boom") and r_kom.has("arm")
			and r_kom.has("grab") and r_kom.has("slew") and r_kom.has("tracks"),
			"Komatsu PC450: excavator with boom / arm (second_boom) / grapple / slew / tracks")
		var r_rs := _layout_roles(layouts["reachstacker-hrs-50"])
		check(str(layouts["reachstacker-hrs-50"]["vehicle_type"]) == "loader" and r_rs.has("boom") and r_rs.has("telescope") and r_rs.has("spreader"),
			"Reachstacker: loader with boom / telescopic boom_in/out / spreader")
		var r_gd := _layout_roles(layouts["komatsu-gd655 (grader)"])
		check(str(layouts["komatsu-gd655 (grader)"]["vehicle_type"]) == "grader" and r_gd.has("blade") and r_gd.has("ripper"),
			"Komatsu GD655: grader with moldboard / blade / ripper")
		var caps: Dictionary = {}
		var dup := false
		for e in layouts["komatsu-gd655 (grader)"]["entries"]:
			var cap := str(e["texts"]["pos"])
			if str(e["cls"]["role"]) != "other" and caps.has(cap):
				dup = true
			caps[cap] = true
		check(not dup, "Grader: two blade side-shift commands keep distinguishable captions")
	else:
		print("  [SKIP] test mods directory not found: ", TEST_MODS_DIR)
	var motion_cls: Dictionary = ML.classify({"description": "left_cylinder", "label": "Left Cylinder", "motion": "vertical", "short_key": 1, "long_key": 2})
	check(str(motion_cls["role"]) == "motion" and str(motion_cls["aspect"]) == "vertical" and str(motion_cls["source"]) == "motion",
		"Unknown wording falls back to the native motion hint")
	var ru_cls: Dictionary = ML.classify({"description": "стрела_вверх_вниз", "short_key": 1, "long_key": 2})
	var ru_cls2: Dictionary = ML.classify({"description": "лебёдка", "short_key": 3, "long_key": 4})
	var ru_cls3: Dictionary = ML.classify({"description": "tipper_bed", "short_key": 5, "long_key": 6})
	check(str(ru_cls["role"]) == "boom" and str(ru_cls2["role"]) == "winch" and str(ru_cls3["role"]) == "tilt", "Russian / tipper wording classified (стрела, лебёдка, tipper bed)")
	var doors_only: Dictionary = ML.build_layout([{"description": "door_left", "short_key": 1, "long_key": 2, "is_1press": true}, {"description": "hood", "short_key": 3, "long_key": 4, "is_1press": true}], true)
	check(not bool(doors_only["has_mechanisms"]) and str(doors_only["vehicle_type"]) == "generic", "Doors / hood only: no mechanism panel auto-open")

	# 3. Report card from a fake native report + persistence round trip
	var fake := {
		"name": "ETK I-Series", "configs": PackedStringArray(["base"]), "active_config": "base",
		"sections": [
			{"keyword": "nodes", "count": 312, "status": "supported", "note": ""},
			{"keyword": "flexbodies", "count": 40, "status": "supported", "note": ""},
			{"keyword": "animators", "count": 4, "status": "partial", "note": "only rotation modes"},
			{"keyword": "scripts", "count": 1, "status": "skipped", "note": "AngelScript"},
			{"keyword": "guisettings", "count": 1, "status": "skipped", "note": ""},
		],
		"categories": [
			{"id": "geometry", "status": "ok", "details": ""}, {"id": "physics", "status": "ok", "details": "312 nodes"},
			{"id": "engine", "status": "ok", "details": ""}, {"id": "suspension", "status": "ok", "details": ""},
			{"id": "materials", "status": "ok", "details": ""}, {"id": "interior", "status": "ok", "details": ""},
			{"id": "animations", "status": "partial", "details": "4 animators, rotation only"},
			{"id": "aero", "status": "none", "details": ""}, {"id": "marine", "status": "none", "details": ""},
		],
		"skipped_count": 2, "partial_count": 1, "stats": {"nodes": 312, "beams": 1200, "wheels": 4},
	}
	var card_txt: String = CR.card_text(fake, true)
	print("  [card]\n", card_txt)
	check(card_txt == "ETK I-Series\n✓ Геометрия  ✓ Физика (узлы и балки)  ✓ Двигатель  ✓ Подвеска  ✓ Материалы  ✓ Салон\n⚠ Частичная поддержка анимаций\n⚠ Пропущены две секции",
		"Summary card text matches the spec (✓ categories, partial animations, two skipped sections; 'none' hidden)")
	var stored: Dictionary = CR.compact_report(fake)
	var reparsed: Variant = JSON.parse_string(JSON.stringify(stored))
	check(reparsed is Dictionary and CR.card_text(reparsed, true) == card_txt and int((reparsed as Dictionary).get("v", 0)) == CR.REPORT_VERSION,
		"Compact report survives the vehicle.json round trip")
	Loc.set_lang("ru")
	var card_ui: Control = CR.build_card(fake, func(): pass, false, "ETK I-Series")
	root.add_child(card_ui)
	await process_frame
	check(card_ui.find_child("BtnCompatDetails", true, false) != null and (card_ui.find_child("BtnCompatDetails", true, false) as Button).text == "Показать подробный отчёт",
		"Card has a localized [Показать подробный отчёт] button")
	card_ui.queue_free()

	main._set_app_state(main.AppState.VEHICLE_SELECT)
	await _wait(2)
	main.open_compat_report(fake, "ETK I-Series")
	await _wait(2)
	var ov: Control = main.compat_overlay
	check(ov != null and ov.visible and main._menu_scope() == ov, "Compatibility popup opens as a modal menu scope (gamepad navigable)")
	var det_btn := ov.find_child("BtnCompatDetails", true, false) as Button
	check(det_btn != null, "Popup shows the summary card with the details button")
	if det_btn != null:
		det_btn.pressed.emit()
	await _wait(2)
	var table := ov.find_child("CompatSectionTable", true, false) as GridContainer
	check(ov.showing_details and table != null and table.get_child_count() == 3 + 5 * 3, "Detailed report lists every section keyword (keyword / count / status)")
	var osc: ScrollContainer = ov.get_active_scroll()
	check(osc != null and main._find_scroll_container_at(osc.get_global_rect().get_center()) == osc, "Detailed report is touch-scrollable via the universal scroller")
	var vp_sz: Vector2 = main.get_viewport().get_visible_rect().size
	var panel_r: Rect2 = (ov.find_child("CompatPanel", true, false) as Control).get_global_rect()
	check(panel_r.position.x >= 0.0 and panel_r.end.x <= vp_sz.x + 0.5 and panel_r.end.y <= vp_sz.y + 0.5, "Report panel fits inside the screen (safe area)")
	main._menu_back(main._menu_scope())
	await process_frame
	check(ov.visible and not ov.showing_details, "Back (B / Esc) from details returns to the summary")
	main._menu_back(main._menu_scope())
	await process_frame
	check(not ov.visible and main._menu_scope() != ov, "Back again closes the popup")

	# 4. Section configs: fallback parser, importer cache, garage sub-option cards, persistence
	var kom_path := TEST_MODS_DIR.path_join("komatsu-pc450lc8-grapple-poli/Komatsu-PC450LC-8-grapple.truck")
	if FileAccess.file_exists(kom_path):
		var kom_text := FileAccess.get_file_as_string(kom_path)
		check(ModImporter.parse_section_configs(kom_text) == PackedStringArray(["komatsu_Dirty", "komatsu_Clean"]), "sectionconfig names parsed in file order")
		var tdir := "user://test_compat_mod"
		DirAccess.make_dir_recursive_absolute(tdir)
		var tf := FileAccess.open(tdir.path_join("k.truck"), FileAccess.WRITE)
		tf.store_string(kom_text)
		tf.close()
		var mf := FileAccess.open(tdir.path_join("vehicle.json"), FileAccess.WRITE)
		mf.store_string(JSON.stringify({"id": "test_compat_mod", "name": "Komatsu", "truck_file": "k.truck", "configs": [{"id": "k", "name": "Komatsu", "truck_file": "k.truck"}]}))
		mf.close()
		var summ: Dictionary = ModImporter.analyze_installed_vehicle_mod(tdir, sim)
		var man: Variant = JSON.parse_string(FileAccess.get_file_as_string(tdir.path_join("vehicle.json")))
		var man_cfg: Dictionary = (man as Dictionary)["configs"][0] if man is Dictionary else {}
		check((summ.get("reports", []) as Array).size() == 1 and (man_cfg.get("section_configs", []) as Array).size() == 2,
			"Importer caches section configs (and the native report when available) in vehicle.json")
		if sim.has_method("analyze_vehicle_text"):
			check(not (man_cfg.get("compat", {}) as Dictionary).is_empty(), "Native compatibility report cached in vehicle.json")
		DirAccess.remove_absolute(tdir.path_join("k.truck"))
		DirAccess.remove_absolute(tdir.path_join("vehicle.json"))
		DirAccess.remove_absolute(tdir)

	var fam0: Dictionary = main.VEHICLE_CATALOG[0]
	var cfgs0: Array = fam0.get("configs", [])
	var e0: Dictionary = cfgs0[0]
	var had_secs: Variant = e0.get("section_configs", null)
	e0["section_configs"] = ["kurogane_clean", "kurogane_dirty"]
	main.section_config_choice.erase(str(e0.get("path", "")))
	main.pending_vehicle_idx = 0
	main.pending_config_idx = 0
	main.garage_showing_configs = true
	main._rebuild_vehicle_grid()
	main._refresh_selector_highlights()
	check(main.vehicle_card_panels.size() == cfgs0.size() + 1 and main.garage_config_cards.size() == cfgs0.size() + 1
		and str(main.garage_config_cards[1]["section"]) == "kurogane_dirty" and int(main.garage_config_cards[2]["c_idx"]) == 1,
		"Config with 2 section configs shows 2 sub-option cards; other configs keep one card")
	var sel_col := func(i: int) -> Color:
		return ((main.vehicle_card_panels[i] as PanelContainer).get_theme_stylebox("panel") as StyleBoxFlat).bg_color
	check(sel_col.call(0) == RixofUI.COL_ASPHALT_HOVER and sel_col.call(1) != RixofUI.COL_ASPHALT_HOVER, "Default (first) variant highlighted initially")
	main._on_vehicle_config_selected(0, "kurogane_dirty")
	check(str(main.section_config_choice.get(str(e0["path"]), "")) == "kurogane_dirty" and main._effective_section_config(e0) == "kurogane_dirty"
		and sel_col.call(1) == RixofUI.COL_ASPHALT_HOVER and sel_col.call(0) != RixofUI.COL_ASPHALT_HOVER,
		"Selecting the second variant card stores the choice and moves the highlight")
	var variant_row := false
	for row in main.specs_list.get_children():
		for l in row.find_children("*", "Label", true, false):
			if (l as Label).text == "kurogane dirty":
				variant_row = true
	check(variant_row, "Specs panel shows the chosen variant")
	var cfgf := ConfigFile.new()
	cfgf.load(main.SETTINGS_CFG_PATH)
	var saved_choice: Variant = cfgf.get_value("garage", "section_configs", {})
	check(saved_choice is Dictionary and str((saved_choice as Dictionary).get(str(e0["path"]), "")) == "kurogane_dirty", "Section-config choice persisted in settings")
	check(main._apply_pending_section_config(e0) == "kurogane_dirty" and main._apply_pending_section_config(e0, "") == "", "Pending section config resolved for local / remote loads")
	main._on_vehicle_config_selected(0, "kurogane_clean")
	check(not main.section_config_choice.has(str(e0["path"])) and main._effective_section_config(e0) == "kurogane_clean", "Picking the first variant stores the truck default")
	if had_secs == null:
		e0.erase("section_configs")
	else:
		e0["section_configs"] = had_secs
	main.garage_showing_configs = false
	main._rebuild_vehicle_grid()
	main._save_persistent_settings()

	# 5. Grouped mechanism panel: multi-touch hold buttons, gamepad, toggles
	main._set_app_state(main.AppState.PLAYING)
	await _wait(2)
	var crane_cmds: Array = []
	if DirAccess.dir_exists_absolute(TEST_MODS_DIR):
		crane_cmds = _read_truck_commands(FileAccess.get_file_as_string(TEST_MODS_DIR.path_join(MECH_TEST_TRUCKS["terex-rt-130 (crane)"])))
	if not crane_cmds.is_empty():
		main.commands_panel.visible = true
		main._rebuild_commands_panel()
		main._sandbox_panels._release_all_mech_holds()
		for c in main.commands_list.get_children():
			c.free()
		main.mech_widgets.clear()
		main.command_row_widgets.clear()
		main._sandbox_panels._build_mechanism_layout(ML.build_layout(crane_cmds, true, "Terex RT 130"), crane_cmds)
		await _wait(3)
		var holds: Array = []
		var toggles := 0
		for w in main.mech_widgets:
			if str(w["kind"]) == "hold":
				holds.append(w)
			else:
				toggles += 1
		var title_lbl := main.commands_panel.get_node("VBox/Header/TitleLabel") as Label
		check(title_lbl.text == "АВТОКРАН" and holds.size() == 10 and toggles == 2, "Crane panel: title, 10 hold buttons, 2 toggles (%s, %d, %d)" % [title_lbl.text, holds.size(), toggles])
		var vp := main.get_viewport()
		var b_a: Button = holds[0]["btn"]
		var b_b: Button = holds[6]["btn"]
		main.commands_scroll.ensure_control_visible(b_b)
		await _wait(2)
		var t0 := InputEventScreenTouch.new()
		t0.index = 0; t0.position = b_a.get_global_rect().get_center(); t0.pressed = true
		vp.push_input(t0, true)
		var m0 := InputEventMouseButton.new()
		m0.device = InputEvent.DEVICE_ID_EMULATION; m0.button_index = MOUSE_BUTTON_LEFT; m0.position = t0.position; m0.global_position = t0.position; m0.pressed = true
		vp.push_input(m0, true)
		var t1 := InputEventScreenTouch.new()
		t1.index = 1; t1.position = b_b.get_global_rect().get_center(); t1.pressed = true
		vp.push_input(t1, true)
		await process_frame
		check(main._mech_hold_keys.is_empty(), "Hold buttons wait a short moment (swipe window) before starting the mechanism")
		await create_timer(0.2).timeout
		check(main._mech_hold_keys.size() == 2 and int(main._mech_hold_keys.get(0, -1)) == int(holds[0]["key"]) and int(main._mech_hold_keys.get(1, -1)) == int(holds[6]["key"]),
			"Two fingers hold two mechanisms at once (keys %s)" % str(main._mech_hold_keys))
		check(bool(holds[0]["held"]) and bool(holds[6]["held"]), "Held buttons are highlighted")
		var t0u := t0.duplicate() as InputEventScreenTouch
		t0u.pressed = false
		vp.push_input(t0u, true)
		var m0u := m0.duplicate() as InputEventMouseButton
		m0u.pressed = false
		vp.push_input(m0u, true)
		await process_frame
		check(main._mech_hold_keys.size() == 1 and main._mech_hold_keys.has(1), "Releasing one finger keeps the other mechanism moving")
		var t1u := t1.duplicate() as InputEventScreenTouch
		t1u.pressed = false
		vp.push_input(t1u, true)
		await process_frame
		check(main._mech_hold_keys.is_empty(), "All mechanism keys released")
		check(main._ui_scroll_target == null or main._ui_scroll_target != main.commands_scroll, "Holding a mechanism button does not start panel scrolling")
		b_a.grab_focus()
		var acc := InputEventAction.new()
		acc.action = &"ui_accept"; acc.pressed = true
		vp.push_input(acc, true)
		await process_frame
		check(int(main._mech_hold_keys.get(-1, -99)) == int(holds[0]["key"]), "Gamepad A holds the focused mechanism button")
		var acc_u := acc.duplicate() as InputEventAction
		acc_u.pressed = false
		vp.push_input(acc_u, true)
		await process_frame
		check(main._mech_hold_keys.is_empty(), "Gamepad A release stops the mechanism")
		main._mech_hold_keys[5] = 3
		main.commands_panel.visible = false
		check(main._mech_hold_keys.is_empty(), "Closing the panel releases held mechanism keys")
		main.commands_panel.visible = true
		await _wait(2)
		await _test_touch_mechanism_panel(main, holds)
		main._rebuild_commands_panel()
	main.commands_panel.visible = false

	# 6. Native analyzer on the real Terex crane (only once agent A's API is in the GDExtension)
	var terex_path := TEST_MODS_DIR.path_join(MECH_TEST_TRUCKS["terex-rt-130 (crane)"])
	if sim.has_method("analyze_vehicle_text") and FileAccess.file_exists(terex_path):
		var rep: Variant = sim.analyze_vehicle_text(FileAccess.get_file_as_string(terex_path), terex_path, "")
		check(rep is Dictionary and not (rep as Dictionary).is_empty(), "Native analyze_vehicle_text returns a report for the Terex crane")
		if rep is Dictionary:
			var ids: Array = []
			for c in (rep as Dictionary).get("categories", []):
				ids.append(str(c.get("id", "")))
			check(ids.has("geometry") and ids.has("physics") and ids.has("mechanisms"), "Native report has geometry / physics / mechanisms categories")
			check(int(((rep as Dictionary).get("stats", {}) as Dictionary).get("commands", 0)) >= 5, "Native report counts the crane commands")
			print("  [native card]\n", CR.card_text(rep, true))
	else:
		print("  [PENDING] native analyze_vehicle_text not in this GDExtension build yet - real-report test skipped")
	Loc.set_lang(prev_lang)


# ---------------------------------------------------------------------------------------------------------
# Touch gestures (TouchScroll.gd): swipe scrolls, tap presses, horizontal slider drag, hold buttons
# ---------------------------------------------------------------------------------------------------------
func _push_touch(vp: Viewport, idx: int, pos: Vector2, pressed: bool) -> void:
	# Android order: the emulated mouse click of the first finger is dispatched before the touch itself
	if idx == 0:
		var m := InputEventMouseButton.new()
		m.device = InputEvent.DEVICE_ID_EMULATION
		m.button_index = MOUSE_BUTTON_LEFT
		m.position = pos; m.global_position = pos; m.pressed = pressed
		m.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
		vp.push_input(m, true)
	var t := InputEventScreenTouch.new()
	t.index = idx; t.position = pos; t.pressed = pressed
	vp.push_input(t, true)

func _push_drag(vp: Viewport, idx: int, pos: Vector2, rel: Vector2) -> void:
	if idx == 0:
		var mm := InputEventMouseMotion.new()
		mm.device = InputEvent.DEVICE_ID_EMULATION
		mm.position = pos; mm.global_position = pos; mm.relative = rel
		mm.button_mask = MOUSE_BUTTON_MASK_LEFT
		vp.push_input(mm, true)
	var d := InputEventScreenDrag.new()
	d.index = idx; d.position = pos; d.relative = rel
	vp.push_input(d, true)

func _swipe(vp: Viewport, from: Vector2, step: Vector2, n: int, idx: int = 0) -> Vector2:
	_push_touch(vp, idx, from, true)
	var p := from
	for _i in range(n):
		p += step
		_push_drag(vp, idx, p, step)
	_push_touch(vp, idx, p, false)
	return p

func _ensure_overflow(sc: ScrollContainer) -> void:
	var content: Control = null
	for ch in sc.get_children():
		if ch is Control and not (ch is ScrollBar):
			content = ch
	if content != null and content.get_node_or_null("TouchTestSpacer") == null:
		var sp := Control.new()
		sp.name = "TouchTestSpacer"
		sp.custom_minimum_size = Vector2(10, 900)
		sp.mouse_filter = Control.MOUSE_FILTER_IGNORE
		content.add_child(sp)

func _remove_spacer(sc: ScrollContainer) -> void:
	for sp in sc.find_children("TouchTestSpacer", "", true, false):
		sp.free()

## Swipe up starting on `btn`: the list scrolls, the button never fires and focus does not move; then a tap fires it.
func _check_swipe_and_tap(main: Node, sc: ScrollContainer, btn: BaseButton, what: String) -> void:
	var vp := main.get_viewport()
	_ensure_overflow(sc)
	await _wait(2)
	sc.scroll_vertical = 0
	await _wait(1)
	if btn.get_global_rect().end.y > sc.get_global_rect().end.y:
		sc.ensure_control_visible(btn)
		await _wait(1)
	var fired := [0]
	var cb := func(): fired[0] += 1
	btn.pressed.connect(cb)
	var focus0 := vp.gui_get_focus_owner()
	var sv0 := sc.scroll_vertical
	var start := btn.get_global_rect().get_center()
	check(main.touch_scroll.scroll_container_at(start) == sc, "%s: list under the finger is managed by TouchScroll" % what)
	_swipe(vp, start, Vector2(1, -13), 9)
	await process_frame
	check(sc.scroll_vertical > sv0 + 60 and fired[0] == 0 and vp.gui_get_focus_owner() == focus0,
		"%s: swipe starting on a button scrolls (%d -> %d), no press, focus unchanged" % [what, sv0, sc.scroll_vertical])
	_swipe(vp, start, Vector2(-1, 13), 9) # back down
	await process_frame
	var p := btn.get_global_rect().get_center()
	_push_touch(vp, 0, p, true)
	_push_drag(vp, 0, p + Vector2(4, 3), Vector2(4, 3)) # finger jitter below the slop
	_push_touch(vp, 0, p + Vector2(4, 3), false)
	await process_frame
	check(fired[0] == 1, "%s: tap (small jitter) still presses the button" % what)
	if is_instance_valid(btn):
		btn.pressed.disconnect(cb)
	_remove_spacer(sc)

func _test_touch_scrolling(main: Node) -> void:
	print("\n--- SUITE: Touch scrolling (swipe / tap / slider / inertia) ---")
	var vp := main.get_viewport()
	var ts: Node = main.touch_scroll
	# The preceding test closed the commands panel with a fling in flight.
	# Let TouchScroll see that the target is no longer visible.
	await _wait(2)
	check(ts != null and not ts.is_processing(), "TouchScroll gesture layer present and idle (no per-frame cost)")
	# 1. Tuning / customization menu
	main._set_app_state(main.AppState.PLAYING)
	await _wait(2)
	main.open_configurator()
	await _wait(2)
	var cu: Control = main.configurator_ui
	if cu != null and cu.visible:
		var sc: ScrollContainer = cu.find_children("*", "ScrollContainer", true, false)[0]
		cu.select_tab(1 if cu._supports_paint else 3)
		await _wait(2)
		var target_btn: Button = null
		for b in cu.find_children("*", "Button", true, false):
			if (b as Button).is_visible_in_tree() and sc.is_ancestor_of(b):
				target_btn = b
				break
		await _check_swipe_and_tap(main, sc, target_btn, "Tuning menu")
		# horizontal drag on a slider changes its value without scrolling
		var sl: HSlider = cu._tune_power_sl if not cu._supports_paint else cu._paint_r_slider
		_ensure_overflow(sc)
		await _wait(2)
		sc.scroll_vertical = 0
		await _wait(1)
		sl.set_value_no_signal(sl.min_value)
		var sv0 := sc.scroll_vertical
		var sp := sl.get_global_rect().position + Vector2(8, sl.size.y * 0.5)
		_swipe(vp, sp, Vector2(18, 2), 8)
		await process_frame
		check(sl.value > sl.min_value and sc.scroll_vertical == sv0, "Tuning menu: horizontal drag on a slider moves it (%.0f), list does not scroll" % sl.value)
		# vertical swipe starting on the slider scrolls instead
		var v_before := sl.value
		_swipe(vp, sl.get_global_rect().get_center(), Vector2(0, -14), 8)
		await process_frame
		check(sc.scroll_vertical > sv0 + 50 and is_equal_approx(sl.value, v_before), "Tuning menu: vertical swipe on a slider row scrolls and leaves the value alone")
		# inertia
		sc.scroll_vertical = 0
		ts.fling(sc, 1600.0)
		check(ts.is_processing(), "Fling enables processing")
		for _i in range(40):
			ts.step_flings(1.0 / 60.0)
		check(sc.scroll_vertical > 150, "Fling keeps scrolling with inertia after release (%d px)" % sc.scroll_vertical)
		for _i in range(400):
			ts.step_flings(1.0 / 60.0)
		await _wait(2)
		check(not ts.is_flinging() and not ts.is_processing(), "Fling decays and processing stops when idle")
		# real mouse drag (PC): drag scrolls, click presses
		var tb: Button = null
		for b in cu.find_children("*", "Button", true, false):
			if (b as Button).is_visible_in_tree() and sc.is_ancestor_of(b) and b.get_global_rect().get_center().y < sc.get_global_rect().end.y - 40.0:
				tb = b
				break
		sc.scroll_vertical = 0
		await _wait(1)
		var mfired := [0]
		var mcb := func(): mfired[0] += 1
		tb.pressed.connect(mcb)
		var c0 := tb.get_global_rect().get_center()
		var m := InputEventMouseButton.new()
		m.button_index = MOUSE_BUTTON_LEFT; m.position = c0; m.global_position = c0; m.pressed = true
		vp.push_input(m, true)
		var mm := InputEventMouseMotion.new()
		mm.position = c0 + Vector2(0, -60); mm.relative = Vector2(0, -60); mm.button_mask = MOUSE_BUTTON_MASK_LEFT
		vp.push_input(mm, true)
		var mu := m.duplicate() as InputEventMouseButton
		mu.pressed = false; mu.position = mm.position
		vp.push_input(mu, true)
		await process_frame
		check(sc.scroll_vertical > 30 and mfired[0] == 0, "Mouse drag scrolls the tuning menu without clicking")
		tb.pressed.disconnect(mcb)
		_remove_spacer(sc)
		main.close_configurator()
	else:
		check(false, "Tuning menu opens for the touch test")
	# 2. Settings
	main._set_app_state(main.AppState.SETTINGS)
	await _wait(3)
	var ssc: ScrollContainer = null
	for c in [main._tab_gameplay_scroll, main._tab_graphics_scroll, main._tab_audio_scroll, main._tab_camera_scroll, main.tab_controls]:
		if c != null and (c as ScrollContainer).is_visible_in_tree():
			ssc = c
			break
	var sbtn: Button = null
	if ssc != null:
		for b in ssc.find_children("*", "Button", true, false):
			if (b as Button).is_visible_in_tree() and not (b as Button).disabled and not (b is OptionButton):
				sbtn = b
				break
	if ssc != null and sbtn != null:
		await _check_swipe_and_tap(main, ssc, sbtn, "Settings")
	else:
		check(false, "Settings tab with a button found for the touch test")
	# 3. Garage (vehicle cards)
	main._set_app_state(main.AppState.VEHICLE_SELECT)
	await _wait(3)
	var gsc: ScrollContainer = main.vehicle_scroll
	var gbtn: BaseButton = null
	for b in gsc.find_children("*", "BaseButton", true, false):
		if (b as BaseButton).is_visible_in_tree() and not (b as BaseButton).disabled:
			gbtn = b
			break
	if gbtn != null:
		await _check_swipe_and_tap(main, gsc, gbtn, "Garage")
	else:
		var card: Control = null
		for c in main.vehicle_card_panels:
			if (c as Control).is_visible_in_tree():
				card = c
				break
		_ensure_overflow(gsc)
		await _wait(2)
		gsc.scroll_vertical = 0
		var g0 := gsc.scroll_vertical
		_swipe(vp, card.get_global_rect().get_center(), Vector2(0, -14), 8)
		await process_frame
		check(gsc.scroll_vertical > g0 + 50, "Garage: swipe on a vehicle card scrolls the list")
		_remove_spacer(gsc)
	main._set_app_state(main.AppState.PLAYING)
	await _wait(2)

func _wait_for_hold(main: Node, key: int) -> void:
	# Production uses monotonic milliseconds. Simulated frame delta can run
	# ahead of the actual touch timer in a headless run.
	var deadline := Time.get_ticks_msec() + 500
	# A software-rendered frame can outlast the deadline by itself, so also give
	# the game a few frames to process the touch.
	var frames := 0
	while int(main._mech_hold_keys.get(0, -1)) != key and (Time.get_ticks_msec() < deadline or frames < 6):
		frames += 1
		await process_frame
	print("  hold wait: %d frames, %d ms" % [frames, Time.get_ticks_msec() - deadline + 500])


func _test_touch_mechanism_panel(main: Node, holds: Array) -> void:
	var vp := main.get_viewport()
	var sc: ScrollContainer = main.commands_scroll
	_ensure_overflow(sc)
	await _wait(2)
	sc.scroll_vertical = 0
	await _wait(1)
	var b: Button = holds[0]["btn"]
	var key := int(holds[0]["key"])
	var c := b.get_global_rect().get_center()
	# quick vertical swipe starting on a hold button -> scroll, mechanism never starts
	var sv0 := sc.scroll_vertical
	_push_touch(vp, 0, c, true)
	var p := c
	for _i in range(8):
		p += Vector2(0, -14)
		_push_drag(vp, 0, p, Vector2(0, -14))
	check(main._mech_hold_keys.is_empty(), "Swipe on a hold button never starts the mechanism")
	_push_touch(vp, 0, p, false)
	await process_frame
	check(sc.scroll_vertical > sv0 + 50 and main._mech_hold_keys.is_empty(), "Commands panel: quick swipe from a hold button scrolls (%d -> %d)" % [sv0, sc.scroll_vertical])
	main.touch_scroll.stop_flings()
	sc.scroll_vertical = 0
	await _wait(2)
	c = b.get_global_rect().get_center()
	# hold without moving -> key held until release
	_push_touch(vp, 0, c, true)
	await _wait_for_hold(main, key)
	check(int(main._mech_hold_keys.get(0, -1)) == key, "Hold without moving starts the mechanism after the short delay")
	_push_drag(vp, 0, c + Vector2(3, 4), Vector2(3, 4))
	await process_frame
	check(int(main._mech_hold_keys.get(0, -1)) == key, "Small finger jitter keeps the mechanism held")
	_push_touch(vp, 0, c + Vector2(3, 4), false)
	await process_frame
	check(main._mech_hold_keys.is_empty(), "Lifting the finger releases the mechanism")
	# hold, then the gesture turns into a scroll -> mechanism released first
	_push_touch(vp, 0, c, true)
	await _wait_for_hold(main, key)
	var held_ok := int(main._mech_hold_keys.get(0, -1)) == key
	p = c
	for _i in range(6):
		p += Vector2(0, -12)
		_push_drag(vp, 0, p, Vector2(0, -12))
	await process_frame
	check(held_ok and main._mech_hold_keys.is_empty() and sc.scroll_vertical > 10, "Held mechanism is released when the gesture turns into a scroll (scroll=%d)" % sc.scroll_vertical)
	_push_touch(vp, 0, p, false)
	await process_frame
	check(main._mech_hold_keys.is_empty() and not bool(holds[0]["held"]), "No mechanism stays held after the scroll ends")
	_remove_spacer(sc)
	main._sandbox_panels._release_all_mech_holds()


# ---------------------------------------------------------------------------------------------------------
# Paint: colour-mask maths, Kurogane dedicated paint unchanged, RoR skins, ETK / F-250 / Dodge mask paint
# ---------------------------------------------------------------------------------------------------------
func _test_paint_and_skins(main: Node) -> void:
	print("\n--- SUITE: Paint (colour mask) & RoR skins ---")
	var SS = main.SHADER_SOURCES
	var body := Color(0.75, 0.68, 0.60) # cream ETK-like body (sRGB)
	var src: Vector4 = SS.mask_src_for(body)
	var tol: Vector4 = SS.mask_tol_for(body)
	check(SS.mask_weight(body, src, tol) > 0.95 and SS.mask_weight(body.darkened(0.3), src, tol) > 0.9, "Mask selects the body colour and its shaded variants")
	check(SS.mask_weight(Color(0.05, 0.05, 0.05), src, tol) < 0.05 and SS.mask_weight(Color(0.9, 0.5, 0.1), src, tol) < 0.4 and SS.mask_weight(Color(0.2, 0.3, 0.8), src, tol) < 0.01,
		"Mask ignores black trim, amber lamps and blue glass")
	var red := Color(0.45, 0.05, 0.05)
	var rs: Vector4 = SS.mask_src_for(red)
	var rt: Vector4 = SS.mask_tol_for(red)
	check(rs.w < 0.5 and SS.mask_weight(Color(0.30, 0.03, 0.03), rs, rt) > 0.9 and SS.mask_weight(Color(0.1, 0.3, 0.1), rs, rt) < 0.01, "Saturated body: hue mask follows the body hue only")
	var white_src: Vector4 = SS.mask_src_for(Color(0.92, 0.92, 0.93))
	check(white_src.w > 0.5 and SS.mask_weight(Color(0.85, 0.85, 0.86), white_src) > 0.9 and SS.mask_weight(Color(0.15, 0.15, 0.15), white_src) < 0.01, "White body: neutral luma band mask")
	var paint := Color(0.86, 0.12, 0.14, 1.0)
	var lit: Color = SS.mask_recolor(body, paint, src, tol)
	var shaded: Color = SS.mask_recolor(body.darkened(0.4), paint, src, tol)
	check(lit.r > lit.g * 3.0 and shaded.r < lit.r * 0.8 and shaded.r > lit.r * 0.4, "Recolour is luminance preserving (shading kept: lit %.2f / shaded %.2f)" % [lit.r, shaded.r])
	check(SS.mask_recolor(body, Color(paint.r, paint.g, paint.b, 0.0), src, tol) == body, "Mask paint off (strength 0) leaves texels untouched")
	var code: String = main.FLEX_STANDARD_SHADER_CODE
	check(code.find("uniform vec4 mask_paint") != -1 and code.find("if (mask_paint.a > 0.001)") != -1 and code.count("texture(") == code.replace("mask_", "").count("texture("), "Flex shader has the mask paint path (uniform-gated, no extra texture fetch)")

	# RoR .skin parser (upstream SkinFileFormat semantics)
	var sk: Array = ModImporter.parse_skin_text("// c\nBlue (Box Dodge Ram)\n{\n\treplaceMaterial   = BoxDodgeCummins, BoxDodgeCumminsBlue\n\tdescription = Blue, from collision\n\tGUID = DB30C00B-021f\n\tpreview = blue.png\n}\nK-700 Red\n{\n replaceTexture = k700.png, k700_red.png\n authorName = A, B\n")
	check(sk.size() == 2 and str(sk[0]["name"]) == "Blue (Box Dodge Ram)" and str((sk[0]["replace_materials"] as Dictionary).get("BoxDodgeCummins", "")) == "BoxDodgeCumminsBlue"
		and str(sk[0]["guid"]) == "db30c00b-021f" and str(sk[0]["preview"]) == "blue.png" and str(sk[1]["author"]) == "A"
		and str((sk[1]["replace_textures"] as Dictionary).get("k700.png", "")) == "k700_red.png", "Skin parser: names, replaceMaterial / replaceTexture, GUID, preview, unclosed block")
	check(ModImporter.skins_for_guid([{"name": "a", "guid": "x"}, {"name": "b", "guid": "y"}], "X").size() == 1, "Skins are matched to the truck GUID")
	var meta: Dictionary = ModImporter._parse_truck_meta("T\nguid ABC-1\ndefault_skin Blue_Skin\nend\n", "t.truck")
	check(str(meta.get("guid", "")) == "abc-1" and str(meta.get("default_skin", "")) == "Blue Skin", "Truck GUID and default_skin parsed (underscores -> spaces like upstream)")

	# Kurogane: dedicated paint material path unchanged
	main._set_app_state(main.AppState.PLAYING)
	await _wait(2)
	var ai: int = main.sim_node.get_active_vehicle_index()
	var info: Dictionary = main.vehicle_paint_info(ai)
	var slot: Dictionary = main.vehicle_slots[ai]
	check(str(info["mode"]) == "material" and not slot.has("mask_paint"), "Kurogane keeps its dedicated paint material (mode %s)" % str(info["mode"]))
	main.apply_vehicle_custom_for(ai, {"paint": [0.86, 0.12, 0.14, 1.0], "finish": 1})
	var pm: ShaderMaterial = (slot["paintable_mats"] as Array)[0]
	check((pm.get_shader_parameter("paint_tint") as Color).is_equal_approx(Color(0.86, 0.12, 0.14, 1.0)) and is_equal_approx(float(pm.get_shader_parameter("paint_metallic_add")), 0.24)
		and not slot.has("mask_paint") and (pm.get_shader_parameter("mask_paint") == null or (pm.get_shader_parameter("mask_paint") as Color).a == 0.0), "Kurogane paint sets paint_tint as before; mask paint stays off")
	main.apply_vehicle_custom_for(ai, {"paint": [1.0, 1.0, 1.0, 0.0], "finish": 0})
	# Tuning menu: PAINT tab stays visible and explains when paint is unavailable
	var cu: Control = main.configurator_ui
	main.open_configurator()
	await _wait(1)
	cu.open_for_vehicle({"vehicle_name": "Test", "configs": [], "parts": [], "custom": {}, "tuning": {}, "drivetrain": {}, "supports_paint": false, "paint_mode": "none", "paint_reason": "no_body_material"})
	cu.select_tab(1)
	check(cu._tab_buttons[1].visible and cu._pages[1].visible and cu._paint_note.visible and not cu._paint_controls.visible and cu._paint_note.text.length() > 20,
		"Unsupported paint: PAINT tab shows an explanation instead of hiding")
	main.open_configurator()
	await _wait(1)
	check(cu._paint_controls.visible and not cu._paint_note.visible, "Kurogane: paint controls visible, no warning")
	main.close_configurator()

	# Imported RoR mods (local test mods only): ETK I-Series / F-250 / Dodge
	var zips := {"test_paint_etk": "/home/komari/projects/rixof/test-mods/etk-2400.zip",
		"test_paint_f250": "/home/komari/projects/rixof/test-mods/2014-ford-f-250-super-duty-single-cab.zip",
		"test_paint_dodge": "/home/komari/projects/rixof/test-mods/box-dodge-cummins-12v.zip"}
	var imp := ModImporter.new()
	var any := false
	for id in zips:
		if FileAccess.file_exists(str(zips[id])):
			var r: Dictionary = imp.import_zip_with_options(str(zips[id]), main.sim_node, {"target_mod_id": id})
			any = any or bool(r.get("ok", false))
	if not any:
		print("  [SKIP] local RoR test mods not present")
		return
	main._discover_catalogs()
	var results := {}
	for id in zips:
		var vi := -1
		for i in range(main.VEHICLE_CATALOG.size()):
			if str((main.VEHICLE_CATALOG[i].get("configs", [{}]) as Array)[0].get("dir", "")).ends_with(id):
				vi = i
		if vi < 0:
			continue
		main._replace_active_vehicle(vi, 0)
		await _wait(2)
		main.sim_node.step_exact_substeps(50)
		main._update_all_vehicle_visuals()
		await _wait(1)
		var a2: int = main.sim_node.get_active_vehicle_index()
		var inf: Dictionary = main.vehicle_paint_info(a2)
		var sl2: Dictionary = main.vehicle_slots[a2]
		var mp: Dictionary = sl2.get("mask_paint", {})
		var mats_off: bool = true
		for m in mp.get("mats", []):
			var mpv: Variant = (m as ShaderMaterial).get_shader_parameter("mask_paint")
			mats_off = mats_off and (mpv == null or (mpv as Color).a == 0.0)
		main.apply_vehicle_custom_for(a2, {"paint": [0.86, 0.12, 0.14, 1.0], "finish": 0})
		var set_ok: bool = not mp.is_empty() and ((mp["mats"] as Array)[0] as ShaderMaterial).get_shader_parameter("mask_paint") == Color(0.86, 0.12, 0.14, 1.0)
		results[id] = {"mode": str(inf["mode"]), "skins": (inf["skins"] as Array).size(), "off": mats_off, "set": set_ok, "mat": str(inf.get("mask_material", ""))}
		print("  [paint] %s: mode=%s mask_material=%s skins=%d body=%s" % [id, inf["mode"], inf.get("mask_material", ""), (inf["skins"] as Array).size(), str(mp.get("body_color", ""))])
		if (inf["skins"] as Array).size() > 0:
			var sname := str(inf["skins"][0]["name"])
			main.apply_vehicle_custom_for(a2, {"skin": sname})
			await _wait(1)
			var ns: Dictionary = main.vehicle_slots[a2]
			results[id]["skin_ok"] = str(ns.get("active_skin", "")) == sname and (ns["custom"]["paint"] as Array)[3] == 1.0
			main.apply_vehicle_custom_for(a2, {"skin": ""})
		main.apply_vehicle_custom_for(a2, {"paint": [1.0, 1.0, 1.0, 0.0], "finish": 0})
	if results.has("test_paint_etk"):
		var e: Dictionary = results["test_paint_etk"]
		check(str(e["mode"]) == "mask" and str(e["mat"]) == "etki" and bool(e["off"]) and bool(e["set"]), "ETK I-Series (single atlas 'etki'): colour-mask paint available, off by default, uniforms set")
	if results.has("test_paint_f250"):
		var f: Dictionary = results["test_paint_f250"]
		check(str(f["mode"]) == "mask" and bool(f["set"]), "F-250: colour-mask paint on its body atlas")
	if results.has("test_paint_dodge"):
		var d: Dictionary = results["test_paint_dodge"]
		check(int(d["skins"]) == 1 and bool(d.get("skin_ok", false)), "Box Dodge: RoR skin listed by GUID and applied (paint kept)")
		check(str(d["mode"]) == "mask" and bool(d["set"]), "Box Dodge (.material body): colour-mask paint through a flex-shader copy")
	for id in zips:
		ModImporter.delete_installed_mod(id)
	main._discover_catalogs()
	main.selected_vehicle_idx = 0
	main._replace_active_vehicle(0, 0)
	await _wait(2)
