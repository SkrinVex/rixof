extends SceneTree
## Regression & visual verification suite for:
##   1. Kurogane F82 instrument cluster mesh integrity (zero missing wedge / interior vertex cutout)
##   2. Modular `;rixof_dash_screen` custom digital dashboard system (parser, UV auto-fit, live telemetry, EV unlock, battery kill/jumpstart, all 4 presets)
##   3. Impulse 12E handlebar OLED display across all 3 trims (Yard, Courier, Night Shift)
##   4. Upgraded 1024x512 2:1 legacy `renderdash` DashViewport
##
## Set env RIXOF_DASH_SHOTS_DIR=<dir> under xvfb-run --rendering-driver opengl3 to also capture verification PNGs.

var _passed := 0
var _failed := 0

func _check(cond: bool, label: String) -> void:
	if cond:
		_passed += 1
		print("  [PASS] ", label)
	else:
		_failed += 1
		printerr("  [FAIL] ", label)

func _initialize() -> void:
	call_deferred("_run")

func _wait_frames(n: int) -> void:
	for _i in range(n):
		await process_frame

func _snap(shots_dir: String, fname: String) -> void:
	if shots_dir.is_empty():
		return
	await RenderingServer.frame_post_draw
	var img := root.get_viewport().get_texture().get_image()
	img.save_png(shots_dir.path_join(fname))
	print("  [SNAP] ", shots_dir.path_join(fname), " (", img.get_width(), "x", img.get_height(), ")")

func _check_f82_cluster_geometry() -> void:
	print("=== 1. Checking Kurogane F82 cluster mesh geometry ===")
	var data: PackedByteArray = ModImporter.read_bytes("res://assets/vehicles/kurogane_f82/meshes/kurogane_f82_cluster.rormesh")
	_check(data.size() > 100 and data.slice(0, 4).get_string_from_ascii() == "RORM", "F82 cluster rormesh readable")
	var sc := data.decode_u32(4)
	var off := 8
	if sc == 3:
		sc = data.decode_u32(8)
		off = 12
	var ml := data.decode_u32(off); off += 4
	off += ml
	var vc := data.decode_u32(off)
	var ic := data.decode_u32(off + 4)
	off += 8
	var verts: Array[Vector3] = []
	var uvs: Array[Vector2] = []
	for i in range(vc):
		verts.append(Vector3(data.decode_float(off), data.decode_float(off + 4), data.decode_float(off + 8)))
		uvs.append(Vector2(data.decode_float(off + 24), data.decode_float(off + 28)))
		off += 32
	var inds: PackedInt32Array = PackedInt32Array()
	for i in range(ic):
		inds.append(data.decode_u32(off + i * 4))

	# Base face triangles use UV.y < 0.5 (upper half of gauge_panel texture)
	var base_tris: Array = []
	for t in range(0, inds.size(), 3):
		var i0 := inds[t]; var i1 := inds[t + 1]; var i2 := inds[t + 2]
		if uvs[i0].y < 0.5 and uvs[i1].y < 0.5 and uvs[i2].y < 0.5:
			base_tris.append([verts[i0], verts[i1], verts[i2], uvs[i0], uvs[i1], uvs[i2]])
	_check(base_tris.size() == 8, "F82 cluster base polygon has exactly 8 clean boundary fan triangles (got %d)" % base_tris.size())

	# Check point-in-triangle coverage across the upper-right tachometer region where the hole previously existed!
	# In UV space (upper half y in [0..0.5], x in [0..1]): top-right above tach is around (u=0.62, v=0.14) and (u=0.70, v=0.12)
	var probes := [
		Vector2(0.50, 0.25), # center
		Vector2(0.55, 0.14), # formerly missing wedge inner
		Vector2(0.64, 0.13), # formerly missing wedge above tach 4-5
		Vector2(0.72, 0.14), # upper right of tachometer
		Vector2(0.32, 0.14), # upper left of speedometer
	]
	for pt: Vector2 in probes:
		var covered := false
		for tri in base_tris:
			if Geometry2D.point_is_inside_triangle(pt, tri[3], tri[4], tri[5]):
				covered = true
				break
		_check(covered, "F82 cluster covers UV probe (%.2f, %.2f)" % [pt.x, pt.y])

func _check_dash_screen_parser() -> void:
	print("=== 2. Checking DashScreen parser ===")
	var sample := """Test Vehicle
;rixof_dash_screen imRenderDash preset=scooter max_speed=45 accent=#38d9ff
;rixof_dash_screen auxScreen preset=sport accent=#ff5500 bg=#050608 max_rpm=9000 redline=7500 units=mph rotate=90 flip_x=1 uv=0.1,0.2,0.9,0.8
;rixof_dash_screen evDash ev
;rixof_dash_screen miniPod compact
"""
	var parsed := DashScreen.parse(sample)
	_check(parsed.size() == 4, "Parsed 4 ;rixof_dash_screen directives (got %d)" % parsed.size())
	_check(parsed[0].material == "imRenderDash" and parsed[0].preset == 0 and not parsed[0].has_uv, "Scooter preset parsed cleanly")
	_check(parsed[1].material == "auxScreen" and parsed[1].preset == 1 and parsed[1].units == "mph" and parsed[1].rotate == 1 and parsed[1].flip_x and parsed[1].has_uv, "Sport preset with custom UV/transform parsed")
	_check(parsed[2].preset == 2 and parsed[3].preset == 3, "Shorthand EV and compact presets parsed")

func _spawn_by_id(main: Node, veh_id: String, cfg_idx: int) -> bool:
	for i in range(main.VEHICLE_CATALOG.size()):
		if str(main.VEHICLE_CATALOG[i].get("id", "")) == veh_id:
			main.selected_vehicle_idx = i
			main.selected_config_idx = cfg_idx
			main._load_initial_vehicle()
			return true
	return false

func _capture_presets_showcase(shots_dir: String) -> void:
	if shots_dir.is_empty():
		return
	var vp := SubViewport.new()
	vp.size = Vector2i(1280, 720)
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(vp)

	var cam := Camera3D.new()
	cam.position = Vector3(0, 0, 2.35)
	cam.fov = 38.0
	vp.add_child(cam)

	var bg_mi := MeshInstance3D.new()
	var bg_q := QuadMesh.new()
	bg_q.size = Vector2(10, 6)
	bg_mi.mesh = bg_q
	bg_mi.position = Vector3(0, 0, -0.2)
	var bg_m := StandardMaterial3D.new()
	bg_m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	bg_m.albedo_color = Color(0.055, 0.065, 0.085)
	bg_mi.material_override = bg_m
	vp.add_child(bg_mi)

	var specs := [
		{"name": "SCOOTER (Impulse 12E)", "preset": 0, "accent": Color("38d9ff"), "pos": Vector3(-0.78, 0.36, 0), "sz": Vector2(0.68, 0.68), "spd": 38, "gear": DashScreen.SEG_D, "mode": 0, "pwr": 0.72, "batt": 0.84, "lamps": DashScreen.LAMP_LOW, "ev": true},
		{"name": "SPORT / MOTO", "preset": 1, "accent": Color("ff9d28"), "pos": Vector3(0.55, 0.36, 0), "sz": Vector2(1.18, 0.62), "spd": 148, "gear": DashScreen.SEG_DIGITS[4], "mode": 0, "pwr": 0.82, "batt": 0.90, "lamps": DashScreen.LAMP_HIGH | DashScreen.LAMP_RIGHT, "ev": false},
		{"name": "EV / MODERN", "preset": 2, "accent": Color("2ef2d6"), "pos": Vector3(-0.55, -0.38, 0), "sz": Vector2(1.18, 0.62), "spd": 76, "gear": DashScreen.SEG_D, "mode": 1, "pwr": 0.60, "batt": 0.67, "lamps": DashScreen.LAMP_LOW | DashScreen.LAMP_LEFT, "ev": true},
		{"name": "COMPACT POD", "preset": 3, "accent": Color("a6f740"), "pos": Vector3(0.76, -0.38, 0), "sz": Vector2(0.86, 0.56), "spd": 54, "gear": DashScreen.SEG_DIGITS[3], "mode": 0, "pwr": 0.50, "batt": 0.58, "lamps": 0, "ev": false},
	]
	for sp: Dictionary in specs:
		var q := QuadMesh.new()
		q.size = sp.sz
		var mi := MeshInstance3D.new()
		mi.mesh = q
		mi.position = sp.pos
		var sm := DashScreen.material({"preset": sp.preset, "accent": sp.accent})
		var se := DashScreen._encode_speed(sp.spd)
		var pe := DashScreen._encode_pct(roundi(sp.batt * 100.0))
		sm.set_shader_parameter("digits_a", Vector4i(se[0], se[1], se[2], sp.gear))
		sm.set_shader_parameter("digits_b", Vector4i(se[3], pe[0], pe[1], pe[2]))
		sm.set_shader_parameter("meters", Vector4(sp.pwr, sp.batt, 0.45, 0.72))
		sm.set_shader_parameter("power_bright", 1.0)
		sm.set_shader_parameter("lamps", sp.lamps)
		sm.set_shader_parameter("mode_id", sp.mode)
		sm.set_shader_parameter("is_ev", sp.ev)
		mi.material_override = sm
		vp.add_child(mi)
	await _wait_frames(2)
	await RenderingServer.frame_post_draw
	var img := vp.get_texture().get_image()
	img.save_png(shots_dir.path_join("dash_presets_showcase.png"))
	print("  [SNAP] ", shots_dir.path_join("dash_presets_showcase.png"), " (", img.get_width(), "x", img.get_height(), ")")
	vp.queue_free()

func _run() -> void:
	var shots_dir := OS.get_environment("RIXOF_DASH_SHOTS_DIR")
	_check_f82_cluster_geometry()
	_check_dash_screen_parser()

	print("=== 3. Booting Main scene & verifying legacy DashViewport + live vehicles ===")
	var main: Node = load("res://scenes/Main.tscn").instantiate()
	root.add_child(main)
	await _wait_frames(3)
	if main.get("boot_splash") != null:
		main.boot_splash.visible = false
	if main.get("hardware_notice") != null:
		main.hardware_notice.visible = false
	if main.get("theme_picker") != null:
		main.theme_picker.visible = false
	main._set_app_state(main.AppState.PLAYING)
	if not shots_dir.is_empty():
		main._apply_graphics_preset(0)
	main.sim_node.set_paused(false)
	await _wait_frames(2)

	_check(main.dash_viewport.size == Vector2i(1024, 512), "Legacy DashViewport upgraded to 1024x512 (2:1 RoR renderdash aspect)")
	_check(main.dash_gauges.scale.is_equal_approx(Vector2.ONE), "Legacy DashGauges renders at native 1:1 scale (no 0.5x squish)")

	# Spawn Kurogane F82 Street
	_check(_spawn_by_id(main, "kurogane_f82", 0), "Spawned Kurogane F82 Street")
	for _s in range(20):
		main.sim_node.step_simulation(1.0 / 60.0)
	main.camera_mode = main.View.COCKPIT
	main._update_vehicle_lod_visibility()
	if main.sim_node.has_method("set_headlight_mode"):
		main.sim_node.set_headlight_mode(1)
	await _wait_frames(2)
	await _snap(shots_dir, "f82_after_cockpit.png")

	if not shots_dir.is_empty():
		# Close-up directly in front of the F82 instrument cluster (exact angle of user's screenshot #2!)
		var cluster_pos := Vector3.ZERO
		var found_cl := false
		for mi: MeshInstance3D in main.vehicle_slots[0].get("prop_instances", []):
			if is_instance_valid(mi) and mi.material_override != null and mi.material_override.has_meta("gauge_panel") and mi.mesh != null:
				cluster_pos = mi.global_transform * mi.mesh.get_aabb().get_center()
				found_cl = true
				break
		var cam_xf: Transform3D = main.camera.global_transform
		var tmp_cam := Camera3D.new()
		tmp_cam.near = 0.02
		tmp_cam.fov = 34.0
		root.add_child(tmp_cam)
		if found_cl:
			var back_dir: Vector3 = cam_xf.basis.z.normalized()
			tmp_cam.global_position = cluster_pos + back_dir * 0.34 + Vector3(0.0, 0.02, 0.0)
			tmp_cam.look_at(cluster_pos, Vector3.UP)
		else:
			tmp_cam.global_transform = Transform3D(cam_xf.basis, cam_xf.origin + (-cam_xf.basis.z) * 0.42 + cam_xf.basis.y * (-0.075))
		var was_ui: bool = main.ui_layer.visible
		main.ui_layer.visible = false
		tmp_cam.current = true
		await _wait_frames(2)
		await _snap(shots_dir, "f82_after_cluster_close.png")
		main.camera.current = true
		main.ui_layer.visible = was_ui
		tmp_cam.queue_free()

	# Spawn Impulse 12E trims and verify live DashScreen integration
	for cfg_i in range(3):
		_check(_spawn_by_id(main, "impulse12e", cfg_i), "Spawned Impulse 12E trim %d" % cfg_i)
		await _wait_frames(1)
		var slot: Dictionary = main.vehicle_slots[0]
		var screens := DashScreen.of(slot)
		_check(screens.size() == 1, "Impulse 12E trim %d has 1 active DashScreen" % cfg_i)
		_check(not bool(slot.get("has_dashboard", true)), "Impulse 12E trim %d skips legacy DashViewport (zero SubViewport overhead)" % cfg_i)
		if screens.size() == 1:
			var sm: ShaderMaterial = screens[0]
			var uvr: Vector4 = sm.get_shader_parameter("uv_rect")
			_check(absf(uvr.x - 0.305762) < 0.002 and absf(uvr.y - 0.755078) < 0.002 and absf(uvr.z - 0.030469) < 0.002 and absf(uvr.w - 0.039062) < 0.002,
				"Impulse 12E trim %d auto-fitted imRenderDash UV rect: %s" % [cfg_i, str(uvr)])

	# Detailed live telemetry checks on Impulse 12E Yard (trim 0)
	_spawn_by_id(main, "impulse12e", 0)
	await _wait_frames(1)
	var imp_slot: Dictionary = main.vehicle_slots[0]
	var imp_sm: ShaderMaterial = DashScreen.of(imp_slot)[0]

	# Turn on headlights, accelerate smoothly to ~20-35 km/h
	main.sim_node.set_paused(false)
	if main.sim_node.has_method("set_headlight_mode"):
		main.sim_node.set_headlight_mode(1)
	if main.sim_node.is_parking_brake_on():
		main.sim_node.toggle_parking_brake()
	for _s in range(120):
		main.sim_node.set_throttle(0.85)
		main.sim_node.set_brake(0.0)
		main.sim_node.step_simulation(1.0 / 60.0)
	DashScreen.tick(main, 1.0 / 60.0)
	var spd_now := absf(float(main.sim_node.get_speed_kmh()))
	_check(spd_now > 8.0, "Impulse 12E accelerated to %.1f km/h" % spd_now)
	var da: Vector4i = imp_sm.get_shader_parameter("digits_a")
	var db: Vector4i = imp_sm.get_shader_parameter("digits_b")
	var lbits: int = int(imp_sm.get_shader_parameter("lamps"))
	var pb_on: float = float(imp_sm.get_shader_parameter("power_bright"))
	_check(pb_on > 0.85, "Impulse 12E screen powered on (bright=%.2f)" % pb_on)
	_check((lbits & DashScreen.LAMP_LOW) != 0, "Headlight icon active on scooter OLED")
	_check(db.x >= 1 and (da.z != DashScreen.SEG_DIGITS[0] or db.x >= 2), "Live digital speed updated on scooter OLED (len=%d)" % db.x)

	main.camera_mode = main.View.COCKPIT
	main._update_vehicle_lod_visibility()
	main.sim_node.set_paused(true)
	DashScreen.tick(main, 1.0 / 60.0)
	await _wait_frames(2)

	if not shots_dir.is_empty():
		var flex_pos := Vector3.ZERO
		for mi: MeshInstance3D in imp_slot.get("flex_instances", []):
			if is_instance_valid(mi) and mi.material_override == imp_sm and mi.mesh != null:
				flex_pos = mi.global_transform * mi.mesh.get_aabb().get_center()
				break
		var veh_fwd: Vector3 = main.sim_node.get_vehicle_direction().normalized()
		# Rider FPV looking slightly down at handlebar + mirror + hands + OLED (exact angle of user's screenshots 3 & 4!)
		var fpv_cam := Camera3D.new()
		fpv_cam.near = 0.02
		fpv_cam.fov = 72.0
		root.add_child(fpv_cam)
		fpv_cam.global_position = main.camera.global_position
		fpv_cam.look_at(flex_pos + veh_fwd * 0.14, Vector3.UP)
		fpv_cam.current = true
		await _wait_frames(2)
		await _snap(shots_dir, "impulse_after_fpv_moving.png")
		fpv_cam.queue_free()

		var tmp_cam2 := Camera3D.new()
		tmp_cam2.near = 0.01
		tmp_cam2.fov = 34.0
		root.add_child(tmp_cam2)
		tmp_cam2.global_position = flex_pos - veh_fwd * 0.05 + Vector3(0.0, 0.145, 0.0)
		tmp_cam2.look_at(flex_pos, veh_fwd)
		var was_ui2: bool = main.ui_layer.visible
		main.ui_layer.visible = false
		tmp_cam2.current = true
		await _wait_frames(2)
		await _snap(shots_dir, "impulse_after_screen_close.png")

		# Also capture EV controller unlocked (S+ mode) + high beam close-up!
		main.sim_node.set_vehicle_handling({"ev_unlock": true})
		if main.sim_node.has_method("set_headlight_mode"):
			main.sim_node.set_headlight_mode(2)
		DashScreen.tick(main, 1.0 / 60.0)
		await _wait_frames(2)
		await _snap(shots_dir, "impulse_after_unlocked_sport.png")

		main.camera.current = true
		main.ui_layer.visible = was_ui2
		tmp_cam2.queue_free()

	# Test EV controller unlock -> mode_id switches to 1 (S+)
	main.sim_node.set_paused(false)
	main.sim_node.set_vehicle_handling({"ev_unlock": true})
	DashScreen.tick(main, 1.0 / 60.0)
	_check(int(imp_sm.get_shader_parameter("mode_id")) == 1, "EV controller unlock switches scooter OLED badge to S+ (mode_id=1)")

	# Test killing battery -> screen powers OFF cleanly, jump-starting -> powers back ON
	main.sim_node.set_throttle(0.0)
	if main.sim_node.has_method("trigger_vehicle_fault"):
		main.sim_node.trigger_vehicle_fault("battery_dead")
		main.sim_node.step_simulation(1.0 / 60.0)
		DashScreen.tick(main, 1.0 / 60.0)
		_check(float(imp_sm.get_shader_parameter("power_bright")) < 0.01, "Dead battery turns scooter OLED completely off")
		main.sim_node.trigger_vehicle_fault("battery_jump")
		main.sim_node.step_simulation(1.0 / 60.0)
		DashScreen.tick(main, 1.0 / 60.0)
		_check(float(imp_sm.get_shader_parameter("power_bright")) > 0.5, "Jump-start restores scooter OLED power")

	# Test Configurator Interior DashScreen selector (style, accent, units, stock restore & persistence)
	print("=== 4. Testing Configurator DashScreen selector on Impulse 12E ===")
	main.open_configurator()
	main.configurator_ui.select_tab(4) # INTERIOR / САЛОН
	await _wait_frames(2)
	_check(main.configurator_ui.visible, "Configurator opened cleanly")
	var ds_sec: Node = main.configurator_ui.find_child("DashScreenSection", true, false)
	_check(ds_sec != null and (ds_sec as Control).visible, "DashScreen selector card visible in Configurator -> Interior on Impulse 12E")
	# Switch to SPORT preset + amber accent + MPH via Configurator buttons
	var btn_sport: Button = main.configurator_ui.find_child("BtnDashPreset_1", true, false)
	var btn_col1: Button = main.configurator_ui.find_child("BtnDashColor_1", true, false)
	var btn_mph: Button = main.configurator_ui.find_child("BtnDashUnit_mph", true, false)
	_check(btn_sport != null and btn_col1 != null and btn_mph != null, "Preset, color and unit buttons present in Configurator")
	if btn_sport != null and btn_col1 != null and btn_mph != null:
		btn_sport.pressed.emit()
		btn_col1.pressed.emit()
		btn_mph.pressed.emit()
		await _wait_frames(2)
		_check(int(imp_sm.get_shader_parameter("preset")) == 1, "Configurator switched Impulse 12E screen live to SPORT preset (1)")
		var xfm: Vector4 = imp_sm.get_shader_parameter("xform")
		_check(xfm.w > 0.5, "Configurator switched Impulse 12E screen live to MPH units")
		var saved_ds: Dictionary = main.cabin_items.dash_screen_config()
		_check(int(saved_ds.get("preset", -1)) == 1 and str(saved_ds.get("units", "")) == "mph", "DashScreen override persisted in CabinItems")
		await _snap(shots_dir, "impulse_configurator_dash_picker.png")
		# Reset back to Stock
		var btn_stock_p: Button = main.configurator_ui.find_child("BtnDashPreset_-1", true, false)
		var btn_stock_c: Button = main.configurator_ui.find_child("BtnDashColorStock", true, false)
		var btn_stock_u: Button = main.configurator_ui.find_child("BtnDashUnit_stock", true, false)
		btn_stock_p.pressed.emit()
		btn_stock_c.pressed.emit()
		btn_stock_u.pressed.emit()
		await _wait_frames(1)
		_check(int(imp_sm.get_shader_parameter("preset")) == 0 and main.cabin_items.dash_screen_config().is_empty(),
			"Resetting to Stock restores Impulse 12E scooter preset & clears override")
	main.configurator_ui.visible = false

	await _capture_presets_showcase(shots_dir)

	print("=== RESULT: %d passed, %d failed ===" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)
