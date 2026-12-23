extends SceneTree
## GPU cost benchmark for the low graphics presets.
## Loads Main, a terrain map with trees, sets a preset, then measures the frame at fixed views
## with a list of A/B toggles. Run windowed (software rasterizers work: llvmpipe / lavapipe):
##   xvfb-run -a -s "-screen 0 1920x1080x24" godot4 [--rendering-driver opengl3] --resolution 1920x1005 \
##     --path . -s tests/bench_gpu.gd -- map=/path/map.zip preset=0 frames=40 toggles=base,no_sky shots=/out/dir
## Args (after --): map=<zip to import if no terrain id matches mapid> mapid=<substring of the terrain id>
##   preset=<0..3> frames=<N> warm=<N> views=open,forest,cockpit toggles=<comma list> shots=<dir> tag=<prefix>
## Output: one "BENCH <toggle> <view> gpu=.. cpu=.. wall=.. dc=.. prims=.." line per measurement.

var main
var vp_rid: RID
var args := {}
var _undo: Array[Callable] = []

func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		var kv := a.split("=", true, 1)
		args[kv[0]] = kv[1] if kv.size() > 1 else "1"
	call_deferred("_run")

func _arg(k: String, d: String) -> String:
	return str(args.get(k, d))

func _run() -> void:
	main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(main)
	while not main._startup_ready:
		await process_frame
	main.boot_splash.skip_immediately()
	main.hardware_notice.skip_immediately()
	var map_id := _arg("mapid", "pinecrest")
	var idx := _find_terrain(map_id)
	if idx < 0 and args.has("map"):
		main.import_mod_zip(_arg("map", ""))
		idx = _find_terrain(map_id)
	if idx < 0:
		printerr("BENCH: no terrain matching ", map_id)
		quit(1)
		return
	main.mech_panel_auto_open = false
	# mobile=1: batch the map like a phone does (the batching is chosen while the map loads).
	main._apply_graphics_preset(1 if args.has("mobile") else int(_arg("preset", "0")))
	main.dynamic_target_fps = 0
	main.selected_terrain_idx = idx
	main._load_selected_terrain()
	if args.has("mobile"):
		main._apply_graphics_preset(int(_arg("preset", "0")))
	main._load_initial_vehicle()
	main.sim_node.step_exact_substeps(700)
	main._update_all_vehicle_visuals()
	main._set_app_state(main.AppState.PLAYING)
	main.physics_frozen = true
	main.sim_node.set_paused(true)
	main.frame_limit = 0
	main._apply_frame_limit()
	Engine.max_fps = 0
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	if args.has("scale"):
		root.scaling_3d_scale = float(_arg("scale", "0.5"))
	vp_rid = root.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(vp_rid, true)
	await _frames(10)
	print("BENCH info: renderer=", RenderingServer.get_current_rendering_method(), " adapter=", RenderingServer.get_video_adapter_name(),
		" win=", DisplayServer.window_get_size(), " scale3d=", root.scaling_3d_scale, " preset=", main.gfx_preset)
	_print_scene_stats()
	var views := _arg("views", "open,forest,cockpit").split(",")
	var toggles := _arg("toggles", "base").split(",")
	var shots := _arg("shots", "")
	if not shots.is_empty():
		DirAccess.make_dir_recursive_absolute(shots)
	var frames := int(_arg("frames", "40"))
	var warm := int(_arg("warm", "8"))
	for t in toggles:
		_apply_toggle(t)
		for v in views:
			_set_view(v)
			await _frames(warm)
			var r := await _measure(frames)
			print("BENCH %-14s %-8s gpu=%6.2f cpu=%6.2f wall=%6.2f dc=%4d prims=%7d" % [t, v, r.gpu, r.cpu, r.wall, r.dc, r.prims])
			if not shots.is_empty():
				await _frames(2)
				await RenderingServer.frame_post_draw
				root.get_texture().get_image().save_png(shots.path_join("%s%s_%s.png" % [_arg("tag", ""), v, t]))
		_revert()
	quit()

func _find_terrain(sub: String) -> int:
	for i in main.TERRAIN_CATALOG.size():
		if str(main.TERRAIN_CATALOG[i].get("id", "")).to_lower().find(sub) != -1:
			return i
	return -1

func _frames(n: int) -> void:
	for _i in n:
		await process_frame

func _measure(n: int) -> Dictionary:
	# Lower-quartile frame times: the software rasterizer shares the CPU with everything else on the machine.
	var gpu: Array[float] = []
	var cpu: Array[float] = []
	var wall: Array[float] = []
	var dc := 0
	var prims := 0
	var t0 := Time.get_ticks_usec()
	for _i in n:
		await process_frame
		var t1 := Time.get_ticks_usec()
		wall.append(float(t1 - t0) * 0.001)
		t0 = t1
		gpu.append(RenderingServer.viewport_get_measured_render_time_gpu(vp_rid))
		cpu.append(RenderingServer.viewport_get_measured_render_time_cpu(vp_rid) + RenderingServer.get_frame_setup_time_cpu())
		dc = maxi(dc, RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME))
		prims = maxi(prims, RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME))
	return {"gpu": _median(gpu), "cpu": _median(cpu), "wall": _median(wall), "dc": dc, "prims": prims}

## Lower quartile: robust against other load on the machine slowing single frames down.
func _median(a: Array[float]) -> float:
	a.sort()
	return a[a.size() / 4] if not a.is_empty() else 0.0

## Fixed camera views on the Pinecrest map (other maps: views relative to the spawned vehicle).
func _set_view(v: String) -> void:
	var c: Vector3 = main.sim_node.get_orbit_center()
	match v:
		"open":
			main.camera_mode = main.View.ORBIT
			main.cam_orbit_yaw = float(_arg("open_yaw", "0.0"))
			main.cam_orbit_pitch = 0.16
			main.cam_orbit_dist = 9.0
		"forest":
			main.camera_mode = main.View.FREE
			var p := _arg("forest_pos", "")
			if p.is_empty():
				var fp := _forest_point()
				main.freecam_pos = fp[0]
				main.freecam_yaw = fp[1]
			else:
				var a := p.split(":")
				main.freecam_pos = Vector3(float(a[0]), float(a[1]), float(a[2]))
				main.freecam_yaw = float(a[3])
			main.freecam_pitch = -0.05
		"cockpit":
			main.camera_mode = main.View.COCKPIT
			main.cam_orbit_yaw = 0.0
		"village":
			main.camera_mode = main.View.FREE
			var vp := _village_point()
			if args.has("village_pos"):
				var a := _arg("village_pos", "").split(":")
				vp = [Vector3(float(a[0]), float(a[1]), float(a[2])), float(a[3])]
			main.freecam_pos = vp[0]
			main.freecam_yaw = vp[1]
			main.freecam_pitch = -0.08
		"sky":
			main.camera_mode = main.View.ORBIT
			main.cam_orbit_yaw = float(_arg("open_yaw", "0.0"))
			main.cam_orbit_pitch = -0.6
	main._update_vehicle_lod_visibility()

var _village_cache: Array = []
## Camera 150 m from the heaviest non-tree object cluster (vertices per 60 m cell), looking at it.
func _village_point() -> Array:
	if not _village_cache.is_empty():
		return _village_cache
	var cell := {}
	for ch in main.terrain_objects_root.get_children():
		if _is_tree(ch) or not (ch is GeometryInstance3D):
			continue
		var mesh: Mesh = null
		var xfs: Array = []
		if ch is MeshInstance3D:
			mesh = (ch as MeshInstance3D).mesh
			xfs = [(ch as Node3D).global_transform]
		elif ch is MultiMeshInstance3D:
			var mm := (ch as MultiMeshInstance3D).multimesh
			mesh = mm.mesh
			for i in mm.instance_count:
				xfs.append((ch as Node3D).global_transform * mm.get_instance_transform(i))
		if mesh == null:
			continue
		var verts := 0
		for si in mesh.get_surface_count():
			var il := (mesh as ArrayMesh).surface_get_array_index_len(si) if mesh is ArrayMesh else 0
			verts += (il if il > 0 else mesh.surface_get_array_len(si)) / 3
		for xf in xfs:
			var c: Vector3 = (xf as Transform3D) * mesh.get_aabb().get_center()
			var k := Vector2i(int(floor(c.x / 60.0)), int(floor(c.z / 60.0)))
			cell[k] = int(cell.get(k, 0)) + verts / xfs.size() if ch is MeshInstance3D else int(cell.get(k, 0)) + verts
	var best := Vector3.ZERO
	var best_n := -1
	for k in cell.keys():
		if int(cell[k]) > best_n:
			best_n = int(cell[k])
			best = Vector3((k.x + 0.5) * 60.0, 0.0, (k.y + 0.5) * 60.0)
	var cam := best + Vector3(-106.0, 0.0, -106.0)
	cam.y = float(main.sim_node.get_surface_height_at(cam.x, cam.z)) + 3.0
	var d := best - cam
	_village_cache = [cam, atan2(-d.x, -d.z)]
	print("BENCH village: heaviest 60m cell %d tris at %s, cam %s" % [best_n, best, cam])
	return _village_cache

var _forest_cache: Array = []
## Camera at the edge of the densest tree cluster, looking into it.
func _forest_point() -> Array:
	if not _forest_cache.is_empty():
		return _forest_cache
	var pts: Array[Vector3] = []
	for ch in main.terrain_objects_root.get_children():
		if ch is MultiMeshInstance3D and str(ch.name).to_lower().find("tree") != -1:
			var mm: MultiMesh = (ch as MultiMeshInstance3D).multimesh
			for i in mm.instance_count:
				pts.append((ch as Node3D).global_transform * mm.get_instance_transform(i).origin)
		elif ch is MeshInstance3D and str(ch.name).to_lower().find("tree") != -1:
			pts.append((ch as Node3D).global_position)
	var best := Vector3.ZERO
	var best_n := -1
	var cell := {}
	for p in pts:
		var k := Vector2i(int(p.x / 40.0), int(p.z / 40.0))
		cell[k] = int(cell.get(k, 0)) + 1
	for k in cell.keys():
		if int(cell[k]) > best_n:
			best_n = int(cell[k])
			best = Vector3((k.x + 0.5) * 40.0, 0.0, (k.y + 0.5) * 40.0)
	var cam := best + Vector3(-30.0, 0.0, -30.0)
	cam.y = float(main.sim_node.get_surface_height_at(cam.x, cam.z)) + 2.2
	var d := best - cam
	_forest_cache = [cam, atan2(-d.x, -d.z)]
	print("BENCH forest: %d trees, densest 40m cell %d at %s, cam %s" % [pts.size(), best_n, best, cam])
	return _forest_cache

func _print_scene_stats() -> void:
	var counts := {"omni": 0, "spot": 0, "mm": 0, "mi": 0, "tree_inst": 0}
	var stack: Array[Node] = [main]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is OmniLight3D and (n as OmniLight3D).visible:
			counts.omni += 1
		elif n is SpotLight3D and (n as SpotLight3D).visible:
			counts.spot += 1
		elif n is MultiMeshInstance3D:
			counts.mm += 1
			if str(n.name).to_lower().find("tree") != -1:
				counts.tree_inst += (n as MultiMeshInstance3D).multimesh.instance_count
		elif n is MeshInstance3D:
			counts.mi += 1
		for c in n.get_children():
			stack.push_back(c)
	print("BENCH stats: ", counts)

func _env() -> Environment:
	return main.world_env.environment

## Set a property and remember how to restore it.
func _sv(obj: Object, prop: String, val) -> void:
	var old = obj.get(prop)
	_undo.append(func(): obj.set(prop, old))
	obj.set(prop, val)

func _revert() -> void:
	for i in range(_undo.size() - 1, -1, -1):
		_undo[i].call()
	_undo.clear()

func _each_geom(root_n: Node, cb: Callable) -> void:
	var stack: Array[Node] = [root_n]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is GeometryInstance3D:
			cb.call(n)
		for c in n.get_children():
			stack.push_back(c)

func _is_tree(n: Node) -> bool:
	var s := str(n.name).to_lower()
	return s.find("tree") != -1

func _apply_toggle(spec: String) -> void:
	for t in spec.split("+"):
		_apply_one(t)

func _tex_name(mi: MeshInstance3D) -> String:
	var m := mi.material_override if mi.material_override != null else mi.get_active_material(0)
	return str(m.get_meta("ror_name", "")) + "|" + (str(main.texture_cache.find_key((m as StandardMaterial3D).albedo_texture)).get_file() if m is StandardMaterial3D and (m as StandardMaterial3D).albedo_texture != null else "") if m != null else ""

func _apply_one(t: String) -> void:
	var env := _env()
	if t.begins_with("notex:"): # hide everything drawn with a texture whose name contains the text
		for ch in main.terrain_objects_root.get_children():
			if ch is MeshInstance3D and _tex_name(ch).contains(t.trim_prefix("notex:")):
				_sv(ch, "visible", false)
		return
	match t:
		"base":
			pass
		"no_sky":
			_sv(env, "background_mode", Environment.BG_COLOR)
			_sv(env, "background_color", Color(0.5, 0.65, 0.85))
		"cull_back":
			for m in main._terrain_textured_mats:
				_sv(m, "cull_mode", BaseMaterial3D.CULL_BACK)
		"no_fog":
			_sv(env, "fog_enabled", false)
		"tonemap_linear":
			_sv(env, "tonemap_mode", Environment.TONE_MAPPER_LINEAR)
		"tonemap_agx":
			_sv(env, "tonemap_mode", Environment.TONE_MAPPER_AGX)
		"no_adjust":
			_sv(env, "adjustment_enabled", false)
		"no_fxaa":
			_sv(root, "screen_space_aa", Viewport.SCREEN_SPACE_AA_DISABLED)
		"no_deband":
			_sv(root, "use_debanding", false)
		"scale25":
			_sv(root, "scaling_3d_scale", 0.25)
		"scale100":
			_sv(root, "scaling_3d_scale", 1.0)
		"no_hud":
			_sv(main.ui_layer, "visible", false)
		"no_terrain":
			_sv(main.terrain_chunks_root, "visible", false)
			_sv(main.terrain_mesh_inst, "visible", false)
		"terrain_unlit":
			var m := StandardMaterial3D.new()
			m.albedo_color = Color(0.35, 0.45, 0.25)
			m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			for ch in main.terrain_chunks_root.get_children():
				_sv(ch, "material_override", m)
		"terrain_simple":
			var m := StandardMaterial3D.new()
			m.albedo_color = Color(0.35, 0.45, 0.25)
			m.diffuse_mode = BaseMaterial3D.DIFFUSE_LAMBERT
			m.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
			for ch in main.terrain_chunks_root.get_children():
				_sv(ch, "material_override", m)
		"terrain_lo":
			for rec in main._terrain_chunk_records:
				_sv(rec["node"], "mesh", rec["mesh_lo"])
		"no_objects":
			_sv(main.terrain_objects_root, "visible", false)
		"no_trees":
			for ch in main.terrain_objects_root.get_children():
				if _is_tree(ch):
					_sv(ch, "visible", false)
		"trees_opaque":
			for ch in main.terrain_objects_root.get_children():
				if _is_tree(ch) and ch is GeometryInstance3D:
					var gi := ch as GeometryInstance3D
					var mm := (gi as MultiMeshInstance3D).multimesh.mesh if gi is MultiMeshInstance3D else (gi as MeshInstance3D).mesh
					for si in mm.get_surface_count():
						var sm = mm.surface_get_material(si)
						if sm is StandardMaterial3D:
							_sv(sm, "transparency", BaseMaterial3D.TRANSPARENCY_DISABLED)
		"trees_unshaded":
			for ch in main.terrain_objects_root.get_children():
				if _is_tree(ch) and ch is GeometryInstance3D:
					var gi := ch as GeometryInstance3D
					var mm := (gi as MultiMeshInstance3D).multimesh.mesh if gi is MultiMeshInstance3D else (gi as MeshInstance3D).mesh
					for si in mm.get_surface_count():
						var sm = mm.surface_get_material(si)
						if sm is StandardMaterial3D:
							_sv(sm, "shading_mode", BaseMaterial3D.SHADING_MODE_UNSHADED)
		"no_water":
			if main.water_mesh_inst != null and is_instance_valid(main.water_mesh_inst):
				_sv(main.water_mesh_inst, "visible", false)
		"no_vehicle":
			_sv(main.vehicles_root, "visible", false)
		"vehicle_simple":
			var m := StandardMaterial3D.new()
			m.albedo_color = Color(0.6, 0.1, 0.1)
			_each_geom(main.vehicles_root, func(g): _sv(g, "material_override", m))
		"no_lights":
			var stack: Array[Node] = [main]
			while not stack.is_empty():
				var n: Node = stack.pop_back()
				if n is OmniLight3D or n is SpotLight3D:
					_sv(n, "visible", false)
				for c in n.get_children():
					stack.push_back(c)
		"lod2":
			_sv(root, "mesh_lod_threshold", 2.0)
		"lod4":
			_sv(root, "mesh_lod_threshold", 4.0)
		"no_lod":
			_sv(root, "mesh_lod_threshold", 0.0)
		"no_shadows":
			_sv(main.sun_light, "shadow_enabled", false)
		"sh_hard", "sh_vlow", "sh_low", "sh_medium":
			_undo.append(func(): main._gfx_settings.apply_sun_shadows())
			RenderingServer.directional_soft_shadow_filter_set_quality({"sh_hard": RenderingServer.SHADOW_QUALITY_HARD, "sh_vlow": RenderingServer.SHADOW_QUALITY_SOFT_VERY_LOW,
				"sh_low": RenderingServer.SHADOW_QUALITY_SOFT_LOW, "sh_medium": RenderingServer.SHADOW_QUALITY_SOFT_MEDIUM}[t])
		"sh_noblend":
			_sv(main.sun_light, "directional_shadow_blend_splits", false)
		"sh_2split":
			_sv(main.sun_light, "directional_shadow_mode", DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS)
		"sh_2048":
			_undo.append(func(): main._gfx_settings.apply_sun_shadows())
			RenderingServer.directional_shadow_atlas_set_size(2048, false)
		"no_probe":
			_sv(main, "reflections_quality", 0)
		"no_mirrors":
			_sv(main, "mirrors_quality", 0)
			main._set_mirrors_paused()
		"no_sun":
			_sv(main.sun_light, "visible", false)
		"amb_sky":
			_sv(env, "ambient_light_source", Environment.AMBIENT_SOURCE_SKY)
			_sv(env, "reflected_light_source", Environment.REFLECTION_SOURCE_SKY)
		"sky_rad32":
			_sv(env.sky, "radiance_size", Sky.RADIANCE_SIZE_32)
		"sky_static":
			_sv(env.sky, "process_mode", Sky.PROCESS_MODE_INCREMENTAL)
		"nothing3d":
			_sv(main.terrain_chunks_root, "visible", false)
			_sv(main.terrain_objects_root, "visible", false)
			_sv(main.vehicles_root, "visible", false)
			_sv(env, "background_mode", Environment.BG_COLOR)
		"aniso0":
			_sv(root, "anisotropic_filtering_level", Viewport.ANISOTROPY_DISABLED)
		"veh_prio0":
			for slot in main.vehicle_slots:
				for sm in slot.get("shader_mats", []):
					_sv(sm, "render_priority", 0)
		"aniso8":
			_sv(root, "anisotropic_filtering_level", Viewport.ANISOTROPY_8X)
		"terrain_full":
			var tm := main.terrain_mesh_inst.material_override as ShaderMaterial
			if tm != null and tm.has_meta("shader_full"):
				_sv(tm, "shader", tm.get_meta("shader_full"))
		"aniso2":
			_sv(root, "anisotropic_filtering_level", Viewport.ANISOTROPY_2X)
		"trees_on":
			for ch in main.terrain_objects_root.get_children():
				if ch.has_meta("is_minor_decor"):
					_sv(ch, "visible", true)
		"msaa2":
			_sv(root, "msaa_3d", Viewport.MSAA_2X)
		_:
			printerr("BENCH unknown toggle ", t)
