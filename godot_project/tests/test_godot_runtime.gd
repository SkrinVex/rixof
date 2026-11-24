extends SceneTree

var failures: Array[String] = []

func check(cond: bool, msg: String) -> void:
	if not cond:
		failures.append(msg)
		printerr("[FAIL] ", msg)
	else:
		print("[PASS] ", msg)

func _assert_vec3_finite(v: Vector3, label: String) -> void:
	check(is_finite(v.x) and is_finite(v.y) and is_finite(v.z), "%s finite (%s)" % [label, str(v)])

func _initialize() -> void:
	print("=== Godot 4.7.2 Headless Runtime & GDExtension Integration Test ===")
	var main_scene: PackedScene = load("res://scenes/Main.tscn")
	if main_scene == null:
		printerr("[FAIL] Could not load res://scenes/Main.tscn")
		quit(1)
		return

	var main: Node = main_scene.instantiate()
	root.add_child(main)

	# Allow _ready() and layout to settle
	await process_frame
	await process_frame

	var sim_node: Node = main.get_node_or_null("RoRSimulationNode")
	check(sim_node != null, "RoRSimulationNode present in Main scene")
	if sim_node == null:
		quit(1)
		return

	check(sim_node.get_class() == "RoRSimulationNode", "GDExtension class bound: RoRSimulationNode")
	check(main.main_menu_panel.visible, "Initial MainMenuPanel visible")
	check(not main.hud_root.visible, "Initial HUDRoot hidden")
	check(main.hud_root.offset_left >= 32.0 and main.hud_root.offset_top >= 16.0, "HUD safe-area margins applied (L=%.0f T=%.0f R=%.0f B=%.0f)" % [
		main.hud_root.offset_left, main.hud_root.offset_top, main.hud_root.offset_right, main.hud_root.offset_bottom
	])
	check(main.obstacles_root.get_child_count() >= 6, "Proving ground obstacle boxes built (%d)" % main.obstacles_root.get_child_count())
	check(main.terrain_mesh_inst.mesh != null and main.terrain_mesh_inst.mesh.get_surface_count() > 0, "Terrain ArrayMesh built")

	# Transition MENU -> SETTINGS -> BACK -> PLAYING via actual UI signals
	main.get_node("UILayer/MainMenuPanel/VBox/BtnSettings").emit_signal("pressed")
	await process_frame
	check(main.settings_panel.visible and not main.main_menu_panel.visible, "Settings button opens SettingsPanel")

	main.settings_back_btn.emit_signal("pressed")
	await process_frame
	check(main.main_menu_panel.visible, "Settings Back returns to MainMenuPanel")

	main.get_node("UILayer/MainMenuPanel/VBox/BtnPlay").emit_signal("pressed")
	await process_frame
	check(main.hud_root.visible and not main.main_menu_panel.visible, "Play button enters PLAYING state")
	check(not sim_node.is_paused(), "Simulation unpaused in PLAYING state")

	# Test all 4 vehicles (0: Honda Accord FlexBody, 1: DAF Semi, 2: Agora S Bus, 3: 4x4 Buggy)
	for v_idx in range(main.VEHICLE_CATALOG.size()):
		main.selected_vehicle_idx = v_idx
		main._load_selected_vehicle()
		sim_node.step_exact_substeps(1000) # 0.5s settle
		main._update_all_vehicle_visuals()

		var t0: Dictionary = sim_node.get_telemetry_dict()
		var v_name: String = str(t0.get("name", ""))
		var n_count: int = int(t0.get("nodes", 0))
		var b_count: int = int(t0.get("beams", 0))
		var w_count: int = int(t0.get("wheels", 0))
		var mass_kg: float = float(t0.get("mass_kg", 0.0))
		print("Vehicle[%d]: %s | nodes=%d beams=%d wheels=%d mass=%.1fkg contacts=%d flex=%s" % [
			v_idx, v_name, n_count, b_count, w_count, mass_kg, int(t0.get("contacts", 0)), str(sim_node.has_flexbodies())
		])

		check(n_count > 20, "Vehicle[%d] node count > 20 (%d)" % [v_idx, n_count])
		check(b_count > 80, "Vehicle[%d] beam count > 80 (%d)" % [v_idx, b_count])
		check(w_count >= 4, "Vehicle[%d] wheel count >= 4 (%d)" % [v_idx, w_count])
		check(mass_kg > 500.0, "Vehicle[%d] mass > 500 kg (%.1f)" % [v_idx, mass_kg])
		check(int(t0.get("contacts", 0)) > 0, "Vehicle[%d] settled on terrain with contacts" % v_idx)

		if sim_node.has_flexbodies():
			check(main.flex_instances.size() >= 10, "Vehicle[%d] FlexBody MeshInstances created (%d)" % [v_idx, main.flex_instances.size()])
			check(main.tire_instances.size() == 4 and main.rim_instances.size() == 4, "Vehicle[%d] 4 soft-body tires + 4 spinning rims created" % v_idx)
			check(main.prop_instances.size() >= 1, "Vehicle[%d] steering wheel prop created (%d)" % [v_idx, main.prop_instances.size()])
			check(main.flex_instances[0].mesh != null and main.flex_instances[0].mesh.get_surface_count() > 0, "Vehicle[%d] primary FlexBody ArrayMesh populated" % v_idx)
			var accord_tex: Texture2D = main._load_texture("res://assets/vehicles/accord/textures/accord.png")
			check(accord_tex != null and accord_tex.get_width() == 1024, "Vehicle[%d] Accord texture loaded via ResourceLoader (%s)" % [v_idx, str(accord_tex)])
			var fpv: Dictionary = sim_node.get_first_person_camera()
			check(bool(fpv.get("valid", false)), "Vehicle[%d] first-person driver cinecam valid" % v_idx)
			_assert_vec3_finite(fpv.get("pos", Vector3.ZERO), "Vehicle[%d] fpv pos" % v_idx)
			var hl_xforms: Array = sim_node.get_headlight_transforms()
			check(hl_xforms.size() == 2, "Vehicle[%d] 2 pop-up headlight node anchors ready (%d)" % [v_idx, hl_xforms.size()])
			main.btn_lights.emit_signal("pressed")
			main._update_popup_headlights(0.0)
			check(main.headlights_on and main.headlight_pivots[0].visible, "Pop-up headlights toggle opens headlight housings")
			main.btn_lights.emit_signal("pressed")
			main._update_popup_headlights(0.0)
			check(not main.headlights_on and not main.headlight_pivots[0].visible, "Pop-up headlights toggle closes headlight housings")
		else:
			check(main.body_mesh_inst.mesh != null and main.body_mesh_inst.mesh.get_surface_count() > 0, "Vehicle[%d] deformable body mesh populated" % v_idx)
			check(main.wheel_mesh_inst.mesh != null and main.wheel_mesh_inst.mesh.get_surface_count() > 0, "Vehicle[%d] soft-body wheel mesh populated" % v_idx)
			check(main.beam_mesh_inst.mesh != null and main.beam_mesh_inst.mesh.get_surface_count() > 0, "Vehicle[%d] beam skeleton mesh populated" % v_idx)

		var start_pos: Vector3 = sim_node.get_vehicle_position()
		_assert_vec3_finite(start_pos, "Vehicle[%d] start_pos" % v_idx)

		# Drive forward with full throttle + gentle steer
		sim_node.set_reverse(false)
		sim_node.set_parking_brake(false)
		sim_node.set_brake(0.0)
		sim_node.set_throttle(1.0)
		sim_node.set_steering(0.25)

		for _f in range(120): # 2.0s @ 60Hz (4000 substeps)
			sim_node.step_simulation(1.0 / 60.0)
		main._update_all_vehicle_visuals()

		var t1: Dictionary = sim_node.get_telemetry_dict()
		var end_pos: Vector3 = sim_node.get_vehicle_position()
		var moved: float = end_pos.distance_to(start_pos)
		var speed_kmh: float = float(t1.get("speed_kmh", 0.0))
		var rpm: float = float(t1.get("rpm", 0.0))
		print("  After 2.0s throttle: speed=%.2f km/h rpm=%.0f gear=%s moved=%.2fm physics_ms=%.3f" % [
			speed_kmh, rpm, str(t1.get("gear_str", "")), moved, float(t1.get("physics_ms", 0.0))
		])
		_assert_vec3_finite(end_pos, "Vehicle[%d] end_pos" % v_idx)
		check(moved > 0.8 and speed_kmh > 3.0, "Vehicle[%d] accelerated smoothly (%.2fm, %.2f km/h)" % [v_idx, moved, speed_kmh])
		check(rpm > 700.0, "Vehicle[%d] engine RPM active (%.0f)" % [v_idx, rpm])

		# Reset check
		sim_node.reset_vehicle()
		sim_node.step_exact_substeps(200)
		var reset_pos: Vector3 = sim_node.get_vehicle_position()
		check(reset_pos.distance_to(start_pos) < 1.0, "Vehicle[%d] reset returns near start" % v_idx)

		# For Honda Accord (index 0), also verify real barrier crash soft-body deformation
		if v_idx == 0:
			sim_node.set_steering(0.0)
			sim_node.set_throttle(1.0)
			for _cf in range(360): # up to 6.0s straight into barrier
				sim_node.step_simulation(1.0 / 60.0)
				if int(sim_node.get_telemetry_dict().get("deformed_beams", 0)) > 150:
					for _settle in range(15):
						sim_node.step_simulation(1.0 / 60.0)
					break
			main._update_all_vehicle_visuals()
			var tc: Dictionary = sim_node.get_telemetry_dict()
			var def_b := int(tc.get("deformed_beams", 0))
			var brk_b := int(tc.get("broken_beams", 0))
			print("  Accord barrier crash: deformed=%d broken=%d pos=%s" % [def_b, brk_b, str(sim_node.get_vehicle_position())])
			_assert_vec3_finite(sim_node.get_vehicle_position(), "Accord post-crash pos")
			check(def_b > 100, "Accord barrier crash produces real soft-body deformation (%d deformed, %d broken)" % [def_b, brk_b])

	# Test UI toggles (Camera, Pause, Beam overlay)
	main.cam_btn.emit_signal("pressed")
	check(main.camera_mode == 1, "Camera button cycles mode")
	main.btn_gearbox_mode.emit_signal("pressed")
	check(sim_node.get_gearbox_mode() == 2, "Gearbox toggle switches to MANUAL (2)")
	var prev_overlay: int = sim_node.get_beam_overlay_mode()
	main.btn_beam_mode.emit_signal("pressed")
	check(sim_node.get_beam_overlay_mode() == (prev_overlay + 1) % 3, "Beam overlay toggle cycles mode")

	main.pause_btn.emit_signal("pressed")
	await process_frame
	check(main.pause_panel.visible and sim_node.is_paused(), "Pause button pauses simulation")

	main.get_node("UILayer/PausePanel/VBox/BtnResume").emit_signal("pressed")
	await process_frame
	check(not main.pause_panel.visible and not sim_node.is_paused(), "Resume unpauses simulation")

	if failures.is_empty():
		print("=== ALL GODOT RUNTIME CHECKS PASSED ===")
		quit(0)
	else:
		printerr("=== GODOT RUNTIME CHECKS FAILED (%d) ===" % failures.size())
		quit(1)
