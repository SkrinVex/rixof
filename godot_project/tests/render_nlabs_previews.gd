extends SceneTree

# Real 3D N-Labs Preview Renderer for Rixof Mod Hub
# Renders crisp 1280x720 3/4 front hero + 3/4 rear + FPV cockpit gallery shots of any RoR .zip vehicle mod
# spawned on the actual N-Labs 0.5 map (shared upstream RoR materials/textures/meshes, studio-aligned sun,
# tight contact shadows, MSAA 4x, live FPV mirrors & gauges, zero HUD).
#
# Usage:
#   RENDER_ZIPS="/path/mod1.zip:/path/mod2.zip" RENDER_OUT_DIR="/path/out" \
#   LIBGL_ALWAYS_SOFTWARE=1 xvfb-run -a -s "-screen 0 1280x720x24" \
#     /usr/local/bin/godot4 --rendering-driver opengl3 --path /path/to/godot_project \
#     --script res://tests/render_nlabs_previews.gd

func _initialize() -> void:
	call_deferred("_run")

func _pump(frames: int) -> void:
	for _i in range(frames):
		await process_frame

func _find_nlabs_idx(main: Node) -> int:
	for i in range(main.TERRAIN_CATALOG.size()):
		var t: Dictionary = main.TERRAIN_CATALOG[i]
		var s := (str(t.get("id", "")) + " " + str(t.get("name", ""))).to_lower()
		if s.find("n-labs") != -1 or s.find("nlabs") != -1:
			return i
	return 0

func _find_vehicle_idx(main: Node, vid: String) -> int:
	for i in range(main.VEHICLE_CATALOG.size()):
		if str(main.VEHICLE_CATALOG[i].get("id", "")) == vid:
			return i
	return -1

func _compute_vehicle_world_aabb(sim_node: Object, slot: Dictionary) -> AABB:
	var vpos: Vector3 = sim_node.get_vehicle_position()
	var out := AABB()
	var has := false
	if sim_node.has_method("get_node_positions"):
		var pts: PackedVector3Array = sim_node.get_node_positions()
		for pt in pts:
			if pt.is_finite() and pt.distance_to(vpos) < 25.0:
				if not has:
					out = AABB(pt, Vector3.ZERO)
					has = true
				else:
					out = out.expand(pt)
	var root_n: Node3D = slot.get("root", null)
	if root_n != null and is_instance_valid(root_n):
		var stack: Array = [root_n]
		while not stack.is_empty():
			var cur: Node = stack.pop_back()
			if cur is MeshInstance3D:
				var mi := cur as MeshInstance3D
				if mi.visible and mi.mesh != null:
					var ab := mi.mesh.get_aabb()
					if ab.size.length_squared() > 1e-4 and ab.size.length() < 35.0:
						var xf := mi.global_transform
						var mc := xf * ab.get_center()
						if mc.distance_to(vpos) < 16.0:
							for corner_i in range(8):
								var pt := xf * ab.get_endpoint(corner_i)
								if not has:
									out = AABB(pt, Vector3.ZERO)
									has = true
								else:
									out = out.expand(pt)
			for ch in cur.get_children():
				stack.append(ch)
	if not has:
		return AABB(vpos - Vector3(2, 0.5, 2), Vector3(4, 2, 4))
	return out

func _slugify(s: String) -> String:
	var out := ""
	for i in range(s.length()):
		var ch := s[i].to_lower()
		if (ch >= "a" and ch <= "z") or (ch >= "0" and ch <= "9"):
			out += ch
		elif not out.is_empty() and not out.ends_with("_"):
			out += "_"
	return out.trim_suffix("_")

func _configure_studio_lighting(main: Node, radius: float) -> void:
	# Enable crisp MSAA 4x and high-resolution soft shadows without OpenGL3 peter-panning
	var vp := root.get_viewport()
	if vp != null:
		vp.msaa_3d = Viewport.MSAA_4X
	RenderingServer.directional_shadow_atlas_set_size(4096, false)
	RenderingServer.directional_soft_shadow_filter_set_quality(RenderingServer.SHADOW_QUALITY_SOFT_HIGH)

	var sun: DirectionalLight3D = main.sun_light if main.get("sun_light") != null else null
	if sun != null and is_instance_valid(sun):
		sun.shadow_enabled = true
		sun.shadow_bias = 0.055
		sun.shadow_normal_bias = 0.65
		sun.shadow_blur = 1.2
		sun.directional_shadow_max_distance = clampf(radius * 5.2, 22.0, 48.0)
		sun.directional_shadow_blend_splits = true
		sun.light_energy = 1.08
		sun.light_color = Color(1.0, 0.985, 0.955)

	var we: WorldEnvironment = main.world_env if main.get("world_env") != null else null
	if we != null and is_instance_valid(we) and we.environment != null:
		var env := we.environment
		env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
		env.tonemap_exposure = 0.92
		env.tonemap_white = 8.0
		env.ambient_light_energy = 0.46
		env.glow_enabled = false
		env.adjustment_enabled = false

func _aim_sun_for_shot(main: Node, cam_dir_from_target: Vector3) -> void:
	# Place key sunlight ~36 deg off the camera-to-target axis and ~38 deg elevated
	# so both hero (3/4 front) and rear (3/4 rear) shots are cleanly front-lit with crisp 3D shading!
	var sun: DirectionalLight3D = main.sun_light if main.get("sun_light") != null else null
	if sun == null or not is_instance_valid(sun):
		return
	var horiz := Vector3(cam_dir_from_target.x, 0.0, cam_dir_from_target.z)
	if horiz.length_squared() < 1e-4:
		horiz = Vector3(0.7, 0.0, 0.7)
	horiz = horiz.normalized()
	var key_horiz := horiz.rotated(Vector3.UP, deg_to_rad(32.0))
	var light_from := (key_horiz * cos(deg_to_rad(38.0)) + Vector3.UP * sin(deg_to_rad(38.0))).normalized()
	var origin_ref := Vector3.ZERO
	sun.look_at_from_position(origin_ref + light_from * 20.0, origin_ref, Vector3.UP)

func _enable_exterior_wheel_shadows(slot: Dictionary) -> void:
	for k in ["tire_instances", "rim_instances"]:
		for item in slot.get(k, []):
			var mi: MeshInstance3D = item if item is MeshInstance3D else (item.get("mi", null) if item is Dictionary else null)
			if mi != null and is_instance_valid(mi):
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON

func _run() -> void:
	var zips_env := OS.get_environment("RENDER_ZIPS").strip_edges()
	var out_dir := OS.get_environment("RENDER_OUT_DIR").strip_edges()
	if zips_env.is_empty() or out_dir.is_empty():
		push_error("RENDER_ZIPS and RENDER_OUT_DIR env vars are required")
		quit(1)
		return
	DirAccess.make_dir_recursive_absolute(out_dir)

	var main_scene: PackedScene = load("res://scenes/Main.tscn")
	var main := main_scene.instantiate()
	root.add_child(main)
	await _pump(8)

	# Hide boot splash, FPS/HUD overlays so screenshots are 100% pure 3D N-Labs vehicle photos
	if main.boot_splash != null:
		main.boot_splash.visible = false
	main.show_fps_counter = false
	main.show_vehicle_name = false
	main.profiler_overlay_enabled = false
	main._set_app_state(main.AppState.PLAYING)
	var nlabs_idx := _find_nlabs_idx(main)
	if main.loaded_terrain_idx != nlabs_idx:
		main.selected_terrain_idx = nlabs_idx
		main._load_selected_terrain()
	await _pump(6)

	var ui_layer := main.get_node_or_null("UILayer") as CanvasLayer
	if ui_layer != null:
		ui_layer.visible = false

	# Dedicated studio render camera
	var render_cam := Camera3D.new()
	render_cam.fov = 38.0
	render_cam.near = 0.08
	render_cam.far = 2500.0
	main.add_child(render_cam)
	render_cam.current = true

	var zip_list := zips_env.split(":", false)
	var manifest_out: Array = []

	for zp_raw in zip_list:
		var zp := zp_raw.strip_edges()
		if zp.is_empty() or not FileAccess.file_exists(zp):
			print("[SKIP] Missing ZIP: ", zp)
			continue
		print("[RENDER] Importing: ", zp)
		# Clear per-mod texture cache so re-rendering a mod never serves stale textures
		if main.get("texture_cache") is Dictionary:
			(main.texture_cache as Dictionary).clear()
		var res: Dictionary = main.import_mod_zip(zp)
		if not bool(res.get("ok", false)):
			print("[ERR] Import failed for ", zp, ": ", res.get("error", ""))
			continue
		var vid := str(res.get("id", ""))
		var vname := str(res.get("name", vid))
		var vidx := _find_vehicle_idx(main, vid)
		if vidx < 0:
			print("[ERR] Imported mod not found in VEHICLE_CATALOG: ", vid)
			continue

		var stem := _slugify(zp.get_file().get_basename())
		var mod_out_dir := out_dir.path_join(stem)
		DirAccess.make_dir_recursive_absolute(mod_out_dir)

		var cfgs: Array = main.VEHICLE_CATALOG[vidx].get("configs", [])
		var cfg_count := maxi(1, cfgs.size())
		var rendered_files: Array[String] = []

		var max_cfgs := mini(cfg_count, 4)
		for ci in range(max_cfgs):
			var spawned: bool = main._replace_active_vehicle(vidx, ci)
			if not spawned:
				print("[WARN] Could not spawn config ", ci, " of ", vname)
				continue
			# Teleport onto a clean, open, sunlit N-Labs spot
			var cur_pos: Vector3 = main.sim_node.get_vehicle_position()
			var photo_spot := Vector3(cur_pos.x - 42.0, cur_pos.y + 0.12, cur_pos.z + 36.0)
			main.sim_node.teleport_active_vehicle(photo_spot, deg_to_rad(-145.0), false)
			main.sim_node.set_paused(false)
			main.sim_node.step_exact_substeps(500)
			main.sim_node.set_paused(true)
			main._update_all_vehicle_visuals()
			await _pump(4)

			var a_idx: int = main.sim_node.get_active_vehicle_index()
			if a_idx < 0 or a_idx >= main.vehicle_slots.size():
				continue
			var slot: Dictionary = main.vehicle_slots[a_idx]
			_enable_exterior_wheel_shadows(slot)
			var aabb := _compute_vehicle_world_aabb(main.sim_node, slot)
			var center := aabb.get_center()
			var target := Vector3(center.x, aabb.position.y + aabb.size.y * 0.43, center.z)
			var horiz_ext := Vector2(aabb.size.x, aabb.size.z).length() * 0.5
			var radius := maxf(1.2, maxf(horiz_ext, aabb.size.y * 0.65))

			_configure_studio_lighting(main, radius)
			# Force-refresh dynamic reflection probe at the new photo spot
			if main.get("_car_reflection_probe") != null and is_instance_valid(main._car_reflection_probe):
				main._car_reflection_probe.global_position = target + Vector3(0, 1.0, 0)
				main._probe_force_refresh = true
				main._update_dynamic_reflections(0.1)
				await _pump(2)

			var nose := Vector3(0, 0, -1)
			var vf: Vector3 = main.sim_node.get_vehicle_direction()
			if vf.length_squared() > 0.01:
				nose = Vector3(vf.x, 0.0, vf.z).normalized()
			var right := nose.cross(Vector3.UP).normalized()

			var fov_rad := deg_to_rad(render_cam.fov)
			var dist := (radius / sin(fov_rad * 0.5)) * 0.88
			dist = clampf(dist, 3.8, 48.0)

			var angles := [
				{"suffix": ("hero" if ci == 0 else ("cfg_%d" % ci)), "dir": (nose * 0.78 + right * 0.62 + Vector3.UP * 0.22).normalized()},
			]
			if ci == 0:
				angles.append({"suffix": "rear", "dir": (-nose * 0.76 - right * 0.64 + Vector3.UP * 0.25).normalized()})

			for ang in angles:
				var ang_dir: Vector3 = ang["dir"]
				_aim_sun_for_shot(main, ang_dir)
				var cpos: Vector3 = target + ang_dir * dist
				cpos.y = maxf(cpos.y, aabb.position.y + 0.85)
				render_cam.fov = 38.0
				render_cam.current = true
				render_cam.look_at_from_position(cpos, target, Vector3.UP)
				await _pump(4)
				var img := root.get_viewport().get_texture().get_image()
				if img != null and not img.is_empty():
					var out_path := mod_out_dir.path_join("%s_%s.jpg" % [stem, str(ang["suffix"])])
					img.save_jpg(out_path, 0.92)
					rendered_files.append(out_path)
					print("[SAVED] ", out_path, " (", img.get_width(), "x", img.get_height(), ")")

			# First-Person Cockpit Camera (FPV) shot with live mirrors, cabin gauges & hidden seat-0 driver dummy!
			if ci == 0 and main.sim_node.has_method("get_first_person_camera"):
				var fpv: Dictionary = main.sim_node.get_first_person_camera()
				if bool(fpv.get("valid", false)):
					var eye_pos: Vector3 = fpv.get("pos", Vector3.ZERO)
					var fpv_fwd: Vector3 = Vector3(fpv.get("forward", nose)).normalized()
					var fpv_up: Vector3 = Vector3(fpv.get("up", Vector3.UP)).normalized()
					if eye_pos.is_finite() and fpv_fwd.length_squared() > 0.01:
						if fpv_up.length_squared() < 0.01:
							fpv_up = Vector3.UP
						var fpv_right := fpv_fwd.cross(fpv_up).normalized()
						if fpv_right.length_squared() > 0.01:
							fpv_up = fpv_right.cross(fpv_fwd).normalized()
						main.camera_mode = main.View.COCKPIT
						if main.has_method("_update_vehicle_lod_visibility"):
							main._update_vehicle_lod_visibility()
						if main.get("dash_viewport") != null and is_instance_valid(main.dash_viewport):
							main.dash_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
						_aim_sun_for_shot(main, (nose * 0.65 + right * 0.55 + Vector3.UP * 0.5).normalized())
						render_cam.fov = 62.0
						render_cam.current = true
						render_cam.look_at_from_position(eye_pos, eye_pos + fpv_fwd * 10.0, fpv_up)
						if main.has_method("_update_mirrors"):
							main._update_mirrors(0.1)
						await _pump(5)
						var fpv_img := root.get_viewport().get_texture().get_image()
						if fpv_img != null and not fpv_img.is_empty():
							var fpv_path := mod_out_dir.path_join("%s_fpv.jpg" % stem)
							fpv_img.save_jpg(fpv_path, 0.92)
							rendered_files.append(fpv_path)
							print("[SAVED] ", fpv_path, " (", fpv_img.get_width(), "x", fpv_img.get_height(), ")")
						main.camera_mode = main.View.ORBIT
						if main.has_method("_update_vehicle_lod_visibility"):
							main._update_vehicle_lod_visibility()
						render_cam.fov = 38.0

		manifest_out.append({
			"zip": zp,
			"name": vname,
			"slug": stem,
			"files": rendered_files,
		})

		main.delete_installed_mod_safely(vid)
		await _pump(2)

	var mfile := FileAccess.open(out_dir.path_join("manifest.json"), FileAccess.WRITE)
	if mfile != null:
		mfile.store_string(JSON.stringify(manifest_out, "\t"))
		mfile.close()

	print("=== N-LABS 3D PREVIEW RENDER COMPLETE (", manifest_out.size(), " mods) ===")
	main.queue_free()
	await _pump(3)
	quit(0)
