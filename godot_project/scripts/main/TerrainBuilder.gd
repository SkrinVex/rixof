extends RefCounted
## Terrain loading: heightmap/chunks, splat materials, water, grass, placed objects, gas stations.
## Functions moved out of Main.gd verbatim; Main keeps thin forwarding stubs with the same names.
## All scene state still lives on Main and is accessed through `main`.

var main: Main


func _init(m: Main) -> void:
	main = m


func _build_obstacles() -> void:
	for c in main.obstacles_root.get_children():
		c.queue_free()
	var obs_mat := StandardMaterial3D.new()
	obs_mat.albedo_color = Color(0.54, 0.56, 0.59)
	obs_mat.roughness = 0.88

	for b in main.sim_node.get_obstacle_boxes():
		var mi := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = b["size"]
		mi.mesh = bm
		mi.position = b["center"]
		mi.material_override = obs_mat
		main.obstacles_root.add_child(mi)

## Map objects get automatic LOD levels (meshoptimizer via ImporterMesh, like Godot's importer does
## for .glb/.obj): a village 300 m away is drawn with a fraction of its triangles, chosen by
## on-screen error (viewport mesh_lod_threshold, ~1 px) so nearby buildings look the same.
## Placement registers each mesh user (_want_lods); _finish_lods() simplifies every distinct mesh
## once, on all cores, then swaps the LOD'd meshes in.
const LOD_MIN_TRIS := 200
var _lod_users: Dictionary = {}   # mesh instance id -> [mesh, [GeometryInstance3D...]]

func _want_lods(m: Mesh, user: GeometryInstance3D) -> Mesh:
	if m is ArrayMesh:
		var key := m.get_instance_id()
		if not _lod_users.has(key):
			_lod_users[key] = [m, []]
		(_lod_users[key][1] as Array).append(user)
	return m

func _lod_source(am: ArrayMesh) -> ImporterMesh:
	if am.get_surface_count() == 0 or am.get_blend_shape_count() > 0:
		return null
	var tris := 0
	for si in am.get_surface_count():
		if am.surface_get_primitive_type(si) != Mesh.PRIMITIVE_TRIANGLES or am.surface_get_array_index_len(si) <= 0:
			return null
		tris += am.surface_get_array_index_len(si) / 3
	if tris < LOD_MIN_TRIS:
		return null
	var im := ImporterMesh.new()
	for si in am.get_surface_count():
		im.add_surface(Mesh.PRIMITIVE_TRIANGLES, am.surface_get_arrays(si), [], {}, am.surface_get_material(si), am.surface_get_name(si))
	return im

func _finish_lods() -> void:
	var t0 := Time.get_ticks_usec()
	var jobs: Array = []   # [ImporterMesh, source mesh, users]
	for key in _lod_users:
		var rec: Array = _lod_users[key]
		var im := _lod_source(rec[0])
		if im != null:
			jobs.append([im, rec[0], rec[1]])
	_lod_users.clear()
	if jobs.is_empty():
		return
	var gen := func(i: int) -> void:
		(jobs[i][0] as ImporterMesh).generate_lods(25.0, 60.0, [])
	var task := WorkerThreadPool.add_group_task(gen, jobs.size(), -1, true, "map object LODs")
	# Loading screen: keep it animating while the workers run.
	while main.loading_async and not WorkerThreadPool.is_group_task_completed(task):
		await main._loading_step(0.74, Loc.t("Optimizing distant objects", "Оптимизация дальних объектов"))
	WorkerThreadPool.wait_for_group_task_completion(task)
	var done := 0
	for j in jobs:
		var src: ArrayMesh = j[1]
		var lm: ArrayMesh = (j[0] as ImporterMesh).get_mesh()
		if lm == null or lm.get_surface_count() != src.get_surface_count():
			continue
		lm.custom_aabb = src.custom_aabb
		done += 1
		for u in j[2]:
			if not is_instance_valid(u):
				continue
			if u is MultiMeshInstance3D:
				(u as MultiMeshInstance3D).multimesh.mesh = lm
			elif u is MeshInstance3D:
				(u as MeshInstance3D).mesh = lm
	print("[Terrain] object LODs: %d meshes, %.0f ms" % [done, (Time.get_ticks_usec() - t0) / 1000.0])

func _clear_terrain_objects() -> void:
	main._terrain_uv_scroll_mats.clear()
	main._terrain_textured_mats.clear()
	for c in main.terrain_objects_root.get_children():
		main.terrain_objects_root.remove_child(c)
		c.queue_free()
	main._terrain_chunk_records.clear()
	main._prof_hi_chunks = 0
	if main.terrain_chunks_root != null:
		for c in main.terrain_chunks_root.get_children():
			main.terrain_chunks_root.remove_child(c)
			c.queue_free()
	if main.water_mesh_inst != null and is_instance_valid(main.water_mesh_inst):
		if main.water_mesh_inst.get_parent() != null:
			main.water_mesh_inst.get_parent().remove_child(main.water_mesh_inst)
		main.water_mesh_inst.queue_free()
		main.water_mesh_inst = null
	_clear_gas_stations()

func _clear_gas_stations() -> void:
	main._gas_station_positions.clear()
	main._at_gas_station = false
	if main._gas_prompt_panel != null and is_instance_valid(main._gas_prompt_panel):
		main._gas_prompt_panel.visible = false

func _extract_local_fuel_pump_positions(am: ArrayMesh, smats: PackedStringArray) -> Array[Vector3]:
	var pumps: Array[Vector3] = []
	if am == null:
		return pumps
	var clusters: Array = [] # [{sum: Vector3, cnt: int}]
	for si in range(am.get_surface_count()):
		var sm_low := (smats[si] if si < smats.size() else "").to_lower()
		if sm_low.find("bombadegasolinera") == -1 and sm_low.find("gaspump") == -1 and sm_low.find("fuelpump") == -1 and sm_low.find("dispenser") == -1:
			continue
		var arr := am.surface_get_arrays(si)
		if arr.is_empty() or not (arr[Mesh.ARRAY_VERTEX] is PackedVector3Array):
			continue
		var vs: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		# Sample vertices cleanly to cluster each physical pump island (~8m cluster radius)
		var step := maxi(1, vs.size() / 2400)
		var vi := 0
		while vi < vs.size():
			var v: Vector3 = vs[vi]
			var merged := false
			for c in clusters:
				var ctr: Vector3 = c["sum"] / float(c["cnt"])
				if Vector2(v.x - ctr.x, v.z - ctr.z).length() < 8.0:
					c["sum"] += v
					c["cnt"] += 1
					merged = true
					break
			if not merged:
				clusters.append({"sum": v, "cnt": 1})
			vi += step
	for c in clusters:
		pumps.append(c["sum"] / float(c["cnt"]))
	return pumps

func _ensure_gas_prompt_ui() -> void:
	if main._gas_prompt_panel != null or main.hud_root == null:
		return
	main._gas_prompt_panel = PanelContainer.new()
	main._gas_prompt_panel.name = "GasStationPrompt"
	main._gas_prompt_panel.visible = false
	main._gas_prompt_panel.anchor_left = 0.5
	main._gas_prompt_panel.anchor_right = 0.5
	main._gas_prompt_panel.anchor_top = 1.0
	main._gas_prompt_panel.anchor_bottom = 1.0
	main._gas_prompt_panel.offset_left = -205.0
	main._gas_prompt_panel.offset_right = 205.0
	main._gas_prompt_panel.offset_top = -232.0
	main._gas_prompt_panel.offset_bottom = -178.0
	main._style_panel(main._gas_prompt_panel, RixofUI.graphite(0.95), Color.TRANSPARENT, 18, 16, 10, 0)
	main.hud_root.add_child(main._gas_prompt_panel)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 12)
	hb.alignment = BoxContainer.ALIGNMENT_CENTER
	main._gas_prompt_panel.add_child(hb)

	main._gas_prompt_lbl = Label.new()
	main._gas_prompt_lbl.text = "FUEL STATION • 100%"
	main._gas_prompt_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	main._gas_prompt_lbl.add_theme_font_size_override("font_size", 14)
	main._gas_prompt_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	hb.add_child(main._gas_prompt_lbl)

	var btn_ref := Button.new()
	btn_ref.name = "BtnGasStationRefuel"
	btn_ref.text = "REFUEL 100% [G]"
	btn_ref.focus_mode = Control.FOCUS_NONE
	btn_ref.custom_minimum_size = Vector2(148, 38)
	btn_ref.add_theme_font_size_override("font_size", 13)
	RixofUI.style_accent_button(btn_ref, 12, 14, 6)
	btn_ref.pressed.connect(func(): main._refuel_active_vehicle(1.0))
	hb.add_child(btn_ref)
	Loc.apply_tree(main._gas_prompt_panel)

func _make_ror_object_basis(rot_deg: Vector3, mode_standard: bool) -> Basis:
	var qx := Quaternion(Vector3.RIGHT, deg_to_rad(rot_deg.x))
	var qy := Quaternion(Vector3.UP, deg_to_rad(rot_deg.y))
	var qz := Quaternion(Vector3.BACK, deg_to_rad(rot_deg.z))
	var q := qx * qy * qz
	if not mode_standard:
		q = q * Quaternion(Vector3.RIGHT, deg_to_rad(-90.0))
	return Basis(q.normalized())

## Untextured opaque materials differ only in colour: batches carry the colour in their vertices and share
## one material. Returns that shared material, or null when the look can't be expressed this way.
func _flat_batch_material(src: Material, cache: Dictionary) -> StandardMaterial3D:
	var m := src as StandardMaterial3D
	if (m == null or m.albedo_texture != null or m.detail_enabled or m.emission_enabled
			or m.vertex_color_use_as_albedo or m.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED
			or m.blend_mode != BaseMaterial3D.BLEND_MODE_MIX or m.albedo_color.a < 0.99):
		return null
	var look: String = main._winter.name_look(str(m.get_meta("ror_name", "")))
	var key := [m.cull_mode, m.shading_mode, m.diffuse_mode, m.specular_mode, m.roughness, m.metallic, m.metallic_specular, look]
	if not cache.has(key):
		var f := m.duplicate() as StandardMaterial3D
		f.albedo_color = Color.WHITE
		f.vertex_color_use_as_albedo = true
		f.vertex_color_is_srgb = true
		f.set_meta("flat_batch", true)
		cache[key] = f
	return cache[key]

## The words in a material name that change how _load_selected_terrain() builds it.
func _name_look(mname: String) -> String:
	var low := mname.to_lower()
	var out := ""
	for w in ["ice", "mud", "water", "agua", "glass", "vidrio", "ventana", "cristal"]:
		if low.contains(w):
			out += w
	return out

func _load_selected_terrain() -> void:
	if main.TERRAIN_CATALOG.is_empty():
		return
	main.selected_terrain_idx = clampi(main.selected_terrain_idx, 0, main.TERRAIN_CATALOG.size() - 1)
	main.pending_terrain_idx = main.selected_terrain_idx
	main.loaded_terrain_idx = main.selected_terrain_idx
	var t_entry: Dictionary = main.TERRAIN_CATALOG[main.selected_terrain_idx]
	_clear_terrain_objects()
	main._apply_terrain_atmosphere(t_entry)
	if main.tire_effects != null:
		main.tire_effects.clear_all()
	if main.vehicle_audio != null and main.vehicle_audio.has_method("reset_world_damage_baseline"):
		main.vehicle_audio.reset_world_damage_baseline()

	var t_type: String = str(t_entry.get("type", "proving_ground"))
	if t_type == "proving_ground":
		main.sim_node.load_proving_ground()
		main.terrain_mesh_inst.visible = true
		main.terrain_mesh_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var pg_mat := StandardMaterial3D.new()
		pg_mat.vertex_color_use_as_albedo = true
		pg_mat.roughness = 0.98
		pg_mat.metallic = 0.0
		pg_mat.metallic_specular = 0.0
		pg_mat.diffuse_mode = BaseMaterial3D.DIFFUSE_LAMBERT
		pg_mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
		main.terrain_mesh_inst.material_override = pg_mat
		main.terrain_mesh_inst.mesh = main.sim_node.build_terrain_mesh()
		_build_obstacles()
		main._mud.load_map(null, "")
		main.map_places.load_map({})
		main.snowmen.load_map({})
		return

	# Generic RoR .terrn2 map loader (zero hardcode! Supports 16-bit .r16 heightmaps, splat shaders & per-pixel ground_models!)
	await main._loading_step(0.06, Loc.t("Loading terrain", "Загрузка рельефа"))
	var ws: Array = t_entry.get("world_size", [512.0, 1.0, 512.0])
	var sp_entry: Dictionary = main._get_active_spawn_point(t_entry, main.pending_spawn_idx if main.map_showing_spawns else -1)
	var sp: Array = sp_entry.get("pos", t_entry.get("start_pos", [256.0, 5.0, 256.0]))
	main.selected_spawn_id = str(sp_entry.get("id", "default"))
	var grav := float(t_entry.get("gravity", -9.807))

	var r16_path: String = str(t_entry.get("heightmap_r16", ""))
	var hm_sz: Array = t_entry.get("heightmap_size", [0, 0])
	if not r16_path.is_empty() and FileAccess.file_exists(r16_path) and hm_sz.size() >= 2 and int(hm_sz[0]) > 1:
		var raw16 := FileAccess.get_file_as_bytes(r16_path)
		main.sim_node.load_custom_terrain_r16(
			float(ws[0]), float(ws[1]), float(ws[2]),
			Vector3(float(sp[0]), float(sp[1]), float(sp[2])),
			grav, int(hm_sz[0]), int(hm_sz[1]), raw16
		)
	else:
		var hm_w := 0
		var hm_h := 0
		var hm_floats := PackedFloat32Array()
		var hm_path: String = str(t_entry.get("heightmap", ""))
		if not hm_path.is_empty() and FileAccess.file_exists(hm_path):
			var hm_bytes := FileAccess.get_file_as_bytes(hm_path)
			var hm_img := Image.new()
			if hm_img.load_png_from_buffer(hm_bytes) == OK:
				hm_w = hm_img.get_width()
				hm_h = hm_img.get_height()
				hm_floats.resize(hm_w * hm_h)
				for iz in range(hm_h):
					for ix in range(hm_w):
						hm_floats[iz * hm_w + ix] = hm_img.get_pixel(ix, iz).r

		main.sim_node.load_custom_terrain(
			float(ws[0]), float(ws[1]), float(ws[2]),
			Vector3(float(sp[0]), float(sp[1]), float(sp[2])),
			grav, hm_w, hm_h, hm_floats
		)

	await main._loading_step(0.16, Loc.t("Surface materials", "Покрытия поверхности"))
	# Load per-pixel RoR ground material map (sand / gravel / rock / dirt / grass / mud) if provided
	var gm_path: String = str(t_entry.get("ground_map", ""))
	var gm_sz: Array = t_entry.get("ground_map_size", [0, 0])
	var gm_pal_arr: Array = t_entry.get("ground_palette", [])
	if not gm_path.is_empty() and FileAccess.file_exists(gm_path) and gm_sz.size() >= 2 and not gm_pal_arr.is_empty():
		var gm_bytes := FileAccess.get_file_as_bytes(gm_path)
		var pal := PackedStringArray()
		for p in gm_pal_arr:
			pal.append(str(p))
		main.sim_node.set_terrain_ground_map(int(gm_sz[0]), int(gm_sz[1]), gm_bytes, pal)

	var tdir: String = str(t_entry.get("dir", ""))
	main._mud.load_map(t_entry.get("mud"), tdir)
	main.map_places.load_map(t_entry)
	main.snowmen.load_map(t_entry)
	var mesh_dir := tdir.path_join("meshes")
	var tex_dir := tdir.path_join("textures")

	await main._loading_step(0.22, Loc.t("Terrain textures", "Текстуры местности"))
	# Apply multi-layer Terrain Splat Shader (1:1 Ogre 8-layer sequential OR legacy 3-layer RGB mask)
	var splat_cfg: Dictionary = t_entry.get("terrain_splat", {})
	var is_ogre_multi_splat := (str(splat_cfg.get("mode", "")) == "ogre_multi")
	if is_ogre_multi_splat and splat_cfg.get("layers", []) is Array and not (splat_cfg.get("layers", []) as Array).is_empty():
		var sh8 := Shader.new()
		sh8.code = Main.TERRAIN_SPLAT_8_SHADER_CODE
		var smat8 := ShaderMaterial.new()
		smat8.set_meta("winter_capable", true)
		smat8.shader = sh8
		# Low presets swap in the variant that only samples visible layers (GraphicsSettings); uniforms stay on the material.
		var sh8_low := Shader.new()
		sh8_low.code = "#define TERRAIN_LOW\n" + Main.TERRAIN_SPLAT_8_SHADER_CODE
		smat8.set_meta("shader_full", sh8)
		smat8.set_meta("shader_low", sh8_low)
		smat8.set_shader_parameter("world_size", Vector2(float(ws[0]), float(ws[2])))
		var layers_arr: Array = splat_cfg.get("layers", [])
		var lcount := mini(8, layers_arr.size())
		smat8.set_shader_parameter("layer_count", lcount)
		var ts := [8.0, 8.0, 8.0, 8.0, 8.0, 8.0, 8.0, 8.0]
		var lods := [7.0, 7.0, 7.0, 7.0, 7.0, 7.0, 7.0, 7.0]
		for li in range(lcount):
			var ld: Dictionary = layers_arr[li]
			ts[li] = maxf(0.5, float(ld.get("tile_m", 8.0)))
			var ltex := main._load_texture(tex_dir.path_join(str(ld.get("albedo", ""))))
			if ltex != null:
				smat8.set_shader_parameter("layer_%d" % li, ltex)
				lods[li] = log(float(maxi(1, ltex.get_width())) / float(ts[li])) / log(2.0)
		smat8.set_shader_parameter("tile_sizes_0", Vector4(ts[0], ts[1], ts[2], ts[3]))
		smat8.set_shader_parameter("tile_sizes_1", Vector4(ts[4], ts[5], ts[6], ts[7]))
		smat8.set_shader_parameter("layer_lod_0", Vector4(lods[0], lods[1], lods[2], lods[3]))
		smat8.set_shader_parameter("layer_lod_1", Vector4(lods[4], lods[5], lods[6], lods[7]))
		var m0_name := str(splat_cfg.get("mask_0", ""))
		if not m0_name.is_empty():
			var m0_tex := main._load_texture(tex_dir.path_join(m0_name))
			if m0_tex != null:
				smat8.set_shader_parameter("mask_0", m0_tex)
				smat8.set_shader_parameter("has_mask_0", true)
		var m1_name := str(splat_cfg.get("mask_1", ""))
		if not m1_name.is_empty():
			var m1_tex := main._load_texture(tex_dir.path_join(m1_name))
			if m1_tex != null:
				smat8.set_shader_parameter("mask_1", m1_tex)
				smat8.set_shader_parameter("has_mask_1", true)
		var macro_name8 := str(splat_cfg.get("macro", ""))
		if not macro_name8.is_empty():
			var mac_tex8 := main._load_texture(tex_dir.path_join(macro_name8))
			if mac_tex8 != null:
				smat8.set_shader_parameter("macro_tex", mac_tex8)
				smat8.set_shader_parameter("has_macro", true)
		main.terrain_mesh_inst.material_override = smat8
	elif not splat_cfg.is_empty() and splat_cfg.has("mask"):
		var sh := Shader.new()
		sh.code = Main.TERRAIN_SPLAT_SHADER_CODE
		var smat := ShaderMaterial.new()
		smat.set_meta("winter_capable", true)
		smat.shader = sh
		var sh_low := Shader.new()
		sh_low.code = "#define TERRAIN_LOW\n" + Main.TERRAIN_SPLAT_SHADER_CODE
		smat.set_meta("shader_full", sh)
		smat.set_meta("shader_low", sh_low)
		smat.set_shader_parameter("world_size", Vector2(float(ws[0]), float(ws[2])))
		smat.set_shader_parameter("desert_tint", bool(splat_cfg.get("desert_tint", true)))
		smat.set_shader_parameter("tile_sizes", Vector3(
			float(splat_cfg.get("tile_r", 8.0)),
			float(splat_cfg.get("tile_g", 8.0)),
			float(splat_cfg.get("tile_b", 8.0))
		))
		var m_tex := main._load_texture(tex_dir.path_join(str(splat_cfg.get("mask", ""))))
		var lr_tex := main._load_texture(tex_dir.path_join(str(splat_cfg.get("layer_r", ""))))
		var lg_tex := main._load_texture(tex_dir.path_join(str(splat_cfg.get("layer_g", ""))))
		var lb_tex := main._load_texture(tex_dir.path_join(str(splat_cfg.get("layer_b", ""))))
		if m_tex != null: smat.set_shader_parameter("mask_tex", m_tex)
		if lr_tex != null: smat.set_shader_parameter("layer_r", lr_tex)
		if lg_tex != null: smat.set_shader_parameter("layer_g", lg_tex)
		if lb_tex != null: smat.set_shader_parameter("layer_b", lb_tex)
		var macro_name := str(splat_cfg.get("macro", ""))
		if not macro_name.is_empty():
			var mac_tex := main._load_texture(tex_dir.path_join(macro_name))
			if mac_tex != null:
				smat.set_shader_parameter("macro_tex", mac_tex)
				smat.set_shader_parameter("has_macro", true)
		main.terrain_mesh_inst.material_override = smat
	else:
		var flat_mat := StandardMaterial3D.new()
		flat_mat.vertex_color_use_as_albedo = true
		flat_mat.roughness = 0.98
		flat_mat.metallic = 0.0
		flat_mat.metallic_specular = 0.0
		flat_mat.diffuse_mode = BaseMaterial3D.DIFFUSE_LAMBERT
		flat_mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
		main.terrain_mesh_inst.material_override = flat_mat

	var t_mats: Dictionary = {}
	var raw_mats: Dictionary = t_entry.get("materials", {})
	var same_mats: Dictionary = {}
	for mname in raw_mats.keys():
		var mdef: Dictionary = raw_mats[mname]
		# Maps often repeat one material under many names (every road segment its own): share it, so the
		# batches below merge and the renderer changes state less. Name-dependent looks stay apart.
		var share_key := "%s|%s|%s" % [mdef, _name_look(str(mname)), main._winter.name_look(str(mname))]
		if same_mats.has(share_key):
			t_mats[str(mname)] = same_mats[share_key]
			continue
		var std := StandardMaterial3D.new()
		same_mats[share_key] = std
		std.set_meta("ror_name", str(mname))
		var is_invis := bool(mdef.get("invisible", false))
		var is_alpha := bool(mdef.get("alpha_cutout", false))
		var is_blend := bool(mdef.get("alpha_blend", false))
		var is_add := bool(mdef.get("additive", false))
		var is_unshaded := bool(mdef.get("unshaded", false))
		var no_dw := bool(mdef.get("depth_write_off", false))
		std.cull_mode = BaseMaterial3D.CULL_DISABLED if (bool(mdef.get("double_sided", false)) or is_alpha or is_blend or is_add) else BaseMaterial3D.CULL_BACK
		if is_invis:
			std.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			std.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
			std.albedo_color = Color(0.0, 0.0, 0.0, 0.0)
			t_mats[str(mname)] = std
			continue
		if is_add:
			std.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
			std.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
			std.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		elif is_blend:
			std.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			if no_dw:
				std.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
		elif is_alpha:
			std.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
			std.alpha_scissor_threshold = clampf(float(mdef.get("alpha_threshold", 0.45)), 0.05, 0.95)
		if is_unshaded:
			std.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		var alb_file: String = str(mdef.get("albedo", ""))
		var ao_file: String = str(mdef.get("ao", ""))
		var low_mname: String = str(mname).to_lower()
		var is_glossy_env: bool = (low_mname.find("ice") != -1 or low_mname.find("mud") != -1 or low_mname.find("water") != -1 or low_mname.find("agua") != -1 or low_mname.find("glass") != -1 or low_mname.find("vidrio") != -1 or low_mname.find("ventana") != -1 or low_mname.find("cristal") != -1)
		var spec_arr: Variant = mdef.get("specular", null)
		var has_ogre_spec := false
		if spec_arr is Array and (spec_arr as Array).size() >= 3:
			var sp_max := maxf(float(spec_arr[0]), maxf(float(spec_arr[1]), float(spec_arr[2])))
			if sp_max > 0.12:
				has_ogre_spec = true
				var shininess := float(spec_arr[3]) if (spec_arr as Array).size() >= 4 else 24.0
				std.roughness = clampf(1.0 - (shininess / 128.0) * 0.72, 0.22, 0.88)
				std.metallic = 0.04
				std.metallic_specular = clampf(sp_max * 0.45, 0.12, 0.55)
				std.diffuse_mode = BaseMaterial3D.DIFFUSE_LAMBERT
				std.specular_mode = BaseMaterial3D.SPECULAR_SCHLICK_GGX
		if is_glossy_env:
			std.roughness = 0.22
			std.metallic = 0.10
			std.metallic_specular = 0.65
		elif not has_ogre_spec:
			# Roads, asphalt, sidewalks, grass, concrete & buildings stay naturally matte (crisp Lambert, zero mirror shine!)
			std.roughness = 0.95
			std.metallic = 0.0
			std.metallic_specular = 0.0
			std.diffuse_mode = BaseMaterial3D.DIFFUSE_LAMBERT
			std.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
		if not alb_file.is_empty():
			var tex := main._load_texture(tex_dir.path_join(alb_file))
			if tex != null:
				std.albedo_texture = tex
				# Anisotropic filtering on ALL terrain/road/building textures eliminates distance shimmer & grainy surfaces!
				# (VERY LOW / LOW switch it off again in GraphicsSettings: it is expensive on weak iGPUs.)
				std.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
				main._terrain_textured_mats.append(std)
				# Opaque RGB/L8 textures have NO alpha channel: strip bogus RoR alpha_blend/alpha_cutout so solid meshes keep early-Z!
				if (is_blend or is_alpha) and not is_add and tex is ImageTexture:
					var ti := (tex as ImageTexture).get_image()
					if ti != null and ti.get_format() in [Image.FORMAT_RGB8, Image.FORMAT_L8, Image.FORMAT_RG8, Image.FORMAT_ETC2_RGB8]:
						std.transparency = BaseMaterial3D.TRANSPARENCY_DISABLED
						std.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_OPAQUE_ONLY
						if not bool(mdef.get("double_sided", false)):
							std.cull_mode = BaseMaterial3D.CULL_BACK
		# Apply Ogre diffuse tint even when albedo_texture is present (Ogre multiplies diffuse * texture!)
		if mdef.has("diffuse") and mdef["diffuse"] is Array and (mdef["diffuse"] as Array).size() >= 3:
			var df: Array = mdef["diffuse"]
			var da := float(df[3]) if df.size() >= 4 else 1.0
			var dcol := Color(float(df[0]), float(df[1]), float(df[2]), da)
			if std.albedo_texture == null or not dcol.is_equal_approx(Color(1.0, 1.0, 1.0, 1.0)):
				std.albedo_color = dcol
		if mdef.has("uv_scale") and mdef["uv_scale"] is Array and (mdef["uv_scale"] as Array).size() >= 2:
			var uvs: Array = mdef["uv_scale"]
			var sx := float(uvs[0])
			var sy := float(uvs[1])
			if absf(sx) > 1e-4 and absf(sy) > 1e-4:
				# Ogre `scale sx sy` divides UVs by (sx, sy)
				std.uv1_scale = Vector3(1.0 / sx, 1.0 / sy, 1.0)
		if mdef.has("uv_scroll") and mdef["uv_scroll"] is Array and (mdef["uv_scroll"] as Array).size() >= 2:
			var uvsc: Array = mdef["uv_scroll"]
			var su := float(uvsc[0])
			var sv := float(uvsc[1])
			if absf(su) > 1e-5 or absf(sv) > 1e-5:
				main._terrain_uv_scroll_mats.append({"mat": std, "u": su, "v": sv})
				std.set_meta("uv_scroll", true)
		if not ao_file.is_empty():
			var ao_tex := main._load_texture(tex_dir.path_join(ao_file))
			if ao_tex != null:
				# Authentic RoR 2-UV modulation: UV0 = tiled diffuse, UV1 (DETAIL_UV_2) = baked AO
				std.detail_enabled = true
				std.detail_blend_mode = BaseMaterial3D.BLEND_MODE_MUL
				std.detail_uv_layer = BaseMaterial3D.DETAIL_UV_2
				std.detail_albedo = ao_tex
				if not is_glossy_env and not has_ogre_spec:
					std.roughness = 0.95
		if low_mname.find("ice") != -1:
			std.roughness = 0.08
			std.metallic = 0.06
			std.metallic_specular = 0.85
			std.albedo_color = Color(0.86, 0.95, 1.0)
		elif low_mname.find("mud") != -1:
			std.roughness = 0.28
			std.metallic = 0.0
			std.metallic_specular = 0.55
		elif not is_ogre_multi_splat and not splat_cfg.is_empty() and bool(splat_cfg.get("desert_tint", false)):
			std.albedo_color = Color(0.84, 0.80, 0.76)
		# Light and shade baked into the vertices of the mesh.
		if bool(mdef.get("vertex_colors", false)):
			std.vertex_color_use_as_albedo = true
			std.vertex_color_is_srgb = true
			std.set_meta("baked_light", true)
		if bool(mdef.get("one_sided", false)):          # leaves that are there twice, back to back
			std.cull_mode = BaseMaterial3D.CULL_BACK
		# A picture that lies on the ground: earth, concrete, tracks. Drawn over it before all else that is see-through.
		if bool(mdef.get("ground_decal", false)):
			std.set_meta("ground_decal", true)
			std.render_priority = -10
			std.cull_mode = BaseMaterial3D.CULL_BACK
		if mdef.has("emissive") and mdef["emissive"] is Array and (mdef["emissive"] as Array).size() >= 3:
			var ef: Array = mdef["emissive"]
			if float(ef[0]) + float(ef[1]) + float(ef[2]) > 0.05:
				std.emission_enabled = true
				std.emission = Color(float(ef[0]), float(ef[1]), float(ef[2]))
				std.emission_energy_multiplier = 0.85
		t_mats[str(mname)] = std

	var mesh_bytes_cache: Dictionary = {}
	var static_mesh_cache: Dictionary = {}
	_lod_users.clear()
	var static_mesh_multi: Dictionary = {}
	var static_fuel_pumps_local: Dictionary = {}
	var fallback_terrain_mat := StandardMaterial3D.new()
	fallback_terrain_mat.albedo_color = Color(0.55, 0.48, 0.40)
	fallback_terrain_mat.roughness = 0.96
	fallback_terrain_mat.metallic = 0.0
	fallback_terrain_mat.metallic_specular = 0.0
	fallback_terrain_mat.diffuse_mode = BaseMaterial3D.DIFFUSE_LAMBERT
	fallback_terrain_mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED

	var resolve_tmat := func(m_str: String) -> Material:
		if t_mats.has(m_str):
			return t_mats[m_str]
		var ml := m_str.to_lower()
		for k in t_mats.keys():
			if str(k).to_lower() == ml:
				return t_mats[k]
		return fallback_terrain_mat

	var total_objs: int = (t_entry.get("objects", []) as Array).size()
	var is_mobile_opt: bool = (OS.get_name() == "Android" or OS.get_name() == "iOS" or main.gfx_preset <= 1)
	var use_multimesh_batching: bool = (total_objs > 16 or is_mobile_opt)
	# Spatial-chunked MultiMesh buckets: key -> {mesh, mat, is_multi, cast_shadow, vis_end, name, transforms: Array[Transform3D]}
	var mm_buckets: Dictionary = {}
	const CHUNK_SIZE := 1000.0

	await main._loading_step(0.30, Loc.t("Placing objects", "Расстановка объектов"))
	var obj_i := 0
	for obj in t_entry.get("objects", []):
		obj_i += 1
		if main._loading_due():
			await main._loading_step(0.30 + 0.34 * float(obj_i) / float(maxi(1, total_objs)))
		var p_arr: Array = obj.get("pos", [0.0, 0.0, 0.0])
		var r_arr: Array = obj.get("rot", [0.0, 0.0, 0.0])
		var s_arr: Array = obj.get("scale", [1.0, 1.0, 1.0])
		var pos := Vector3(float(p_arr[0]), float(p_arr[1]), float(p_arr[2]))
		var rot_deg := Vector3(float(r_arr[0]), float(r_arr[1]), float(r_arr[2]))
		var scl := Vector3(float(s_arr[0]), float(s_arr[1]), float(s_arr[2]))
		var mode_std := bool(obj.get("mode_standard", false))

		var vis_file: String = str(obj.get("visual_mesh", ""))
		if not vis_file.is_empty():
			if not static_mesh_cache.has(vis_file):
				var vp := mesh_dir.path_join(vis_file)
				if FileAccess.file_exists(vp):
					var vb := ModImporter.read_bytes(vp)
					mesh_bytes_cache[vis_file] = vb
					var minfo: Dictionary = main.sim_node.build_static_rormesh_info(vb)
					var built_m: ArrayMesh = minfo.get("mesh", null)
					var smats: PackedStringArray = minfo.get("materials", PackedStringArray())
					var is_multi := (built_m != null and built_m.get_surface_count() > 1)
					if built_m != null and built_m.get_surface_count() >= 1:
						for si in range(built_m.get_surface_count()):
							var sm_name := smats[si] if si < smats.size() else ""
							if is_multi or not sm_name.is_empty():
								built_m.surface_set_material(si, resolve_tmat.call(sm_name))
					static_mesh_cache[vis_file] = built_m
					static_mesh_multi[vis_file] = is_multi
					var local_pumps := _extract_local_fuel_pump_positions(built_m, smats)
					if not local_pumps.is_empty():
						static_fuel_pumps_local[vis_file] = local_pumps
			var am: Mesh = static_mesh_cache.get(vis_file, null)
			var am_is_multi: bool = bool(static_mesh_multi.get(vis_file, false))
			if am != null:
				var obj_name: String = str(obj.get("name", "Obj"))
				var low_obj: String = obj_name.to_lower()
				var mat_name: String = str(obj.get("material", ""))
				var has_embedded_mat := (am.get_surface_count() >= 1 and am.surface_get_material(0) != null)
				var mat_res: Material = null if (am_is_multi or (mat_name.is_empty() and has_embedded_mat)) else resolve_tmat.call(mat_name)
				var basis := _make_ror_object_basis(rot_deg, mode_std).scaled_local(scl)
				var xform := Transform3D(basis, pos)

				# Register authentic map-authored fuel pump trigger zones directly on the real pump geometry!
				if static_fuel_pumps_local.has(vis_file):
					for lp in static_fuel_pumps_local[vis_file]:
						main._gas_station_positions.append(xform * (lp as Vector3))
				elif low_obj == "rockcrawlshop":
					# Wild West authored gas-pump awning on the side of RockCrawlShop
					main._gas_station_positions.append(xform * Vector3(-2.5, -6.0, 1.2))

				var cast_sh := bool(obj.get("cast_shadows", true))
				if (
					not cast_sh or
					low_obj.find("floor") != -1 or low_obj.find("ice") != -1 or
					low_obj.find("road") != -1 or low_obj.find("grass") != -1 or
					low_obj.find("scenery") != -1 or low_obj.find("braking") != -1 or
					low_obj.find("flat") != -1 or low_obj.find("testtrack") != -1 or
					low_obj.find("hrline") != -1
				):
					cast_sh = false
				elif total_objs > 100:
					# On large open-world maps, cast shadows ONLY for major opaque landmarks (buildings, bridges, arches, ramps)
					# Never cast alpha-scissor shadows from hundreds of trees/bushes on mobile GPUs!
					var is_major_landmark: bool = (
						low_obj.find("bbq") != -1 or low_obj.find("shack") != -1 or
						low_obj.find("shop") != -1 or
						low_obj.find("bridge") != -1 or low_obj.find("arch") != -1 or
						low_obj.find("bigobstacle") != -1 or low_obj.find("building") != -1 or
						low_obj.find("house") != -1 or low_obj.find("tower") != -1 or
						low_obj.find("ramp") != -1 or low_obj.find("edificio") != -1 or
						low_obj.find("aeropuerto") != -1 or low_obj.find("estadio") != -1 or
						low_obj.find("puente") != -1 or low_obj.find("distribuidor") != -1 or
						low_obj.find("plaza") != -1 or low_obj.find("prision") != -1
					)
					cast_sh = is_major_landmark

				var vis_end: float = 0.0
				var is_minor_decor: bool = false
				var is_tree: bool = false
				if total_objs > 100:
					if (
						low_obj.find("bush") != -1 or low_obj.find("cactus") != -1 or low_obj.find("grass") != -1 or
						low_obj.find("sign") != -1 or low_obj.find("tire") != -1 or low_obj.find("shrub") != -1 or
						low_obj.find("weed") != -1 or low_obj.find("flower") != -1 or
						low_obj.find("luminaria") != -1 or low_obj.find("poste") != -1 or low_obj.find("letrero") != -1 or
						low_obj.find("semaforo") != -1 or low_obj.find("banca") != -1 or low_obj.find("astabandera") != -1 or
						low_obj.find("basura") != -1 or low_obj.find("parabus") != -1 or low_obj.find("mapa") != -1
					):
						vis_end = 120.0 if (low_obj.find("bush") != -1 or low_obj.find("cactus") != -1 or low_obj.find("shrub") != -1) else 145.0
						is_minor_decor = true
					elif (
						low_obj.find("tree") != -1 or low_obj.find("arbol") != -1 or low_obj.find("bosque") != -1 or
						low_obj.find("pine") != -1 or low_obj.find("spruce") != -1 or low_obj.find("conifer") != -1 or
						low_obj.find("palm") != -1 or low_obj.find("birch") != -1 or low_obj.find("foliage") != -1 or
						low_obj.find("pino") != -1 or low_obj.find("arbusto") != -1
					):
						vis_end = 195.0
						is_minor_decor = true
						is_tree = true
					else:
						# Roads, highways, intersections, bridges, buildings & city blocks NEVER distance-cull by origin
						# (prevents giant road/highway meshes from disappearing while driving on them; camera.far + fog clips cleanly!)
						vis_end = 0.0

				if use_multimesh_batching:
					# Tight 200m chunks for minor decor/streetlights/traffic lights (8x better culling, zero 1000m AABB popout!)
					# Trees get smaller cells still: a MultiMesh is culled as a whole, so the cell size is how far
					# past their visibility range the trees keep being drawn.
					var c_sz: float = (110.0 if is_tree else 200.0) if is_minor_decor else 420.0
					var cx: int = int(floorf(pos.x / c_sz))
					var cz: int = int(floorf(pos.z / c_sz))
					var bkey: String = "%s|%s|%d|%d|%d|%d" % [vis_file, mat_name, 1 if cast_sh else 0, 1 if is_minor_decor else 0, cx, cz]
					if not mm_buckets.has(bkey):
						mm_buckets[bkey] = {
							"mesh": am,
							"mat": mat_res,
							"cast_shadow": cast_sh,
							"vis_end": vis_end,
							"is_minor_decor": is_minor_decor,
							"name": obj_name,
							"transforms": [],
						}
					(mm_buckets[bkey]["transforms"] as Array).append(xform)
				else:
					var mi := MeshInstance3D.new()
					mi.name = obj_name
					mi.mesh = _want_lods(am, mi)
					if mat_res != null:
						mi.material_override = mat_res
					mi.transform = xform
					mi.set_meta("base_cast_shadow", cast_sh)
					if not cast_sh:
						mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
					var arad := am.get_aabb().size.length() * 0.5
					mi.set_meta("aabb_radius", arad)
					if vis_end > 0.0 and arad < 180.0:
						mi.set_meta("base_vis_end", vis_end)
						mi.visibility_range_end = arad + vis_end
					if is_minor_decor:
						mi.set_meta("is_minor_decor", true)
						mi.layers = 4
					main.terrain_objects_root.add_child(mi)

		for cm in obj.get("collision_meshes", []):
			var cfile: String = str(cm.get("file", ""))
			var gm_name: String = str(cm.get("ground_model", "concrete"))
			if cfile.is_empty():
				continue
			var cb: PackedByteArray
			if mesh_bytes_cache.has(cfile):
				cb = mesh_bytes_cache[cfile]
			else:
				var cp := mesh_dir.path_join(cfile)
				if FileAccess.file_exists(cp):
					cb = ModImporter.read_bytes(cp)
					mesh_bytes_cache[cfile] = cb
			if not cb.is_empty():
				main.sim_node.add_terrain_collision_mesh(cb, pos, rot_deg, scl, mode_std, gm_name)

		for cbox in obj.get("collision_boxes", []):
			if not (cbox is Dictionary):
				continue
			var lo_a: Array = cbox.get("lo", [])
			var hi_a: Array = cbox.get("hi", [])
			var brot_a: Array = cbox.get("rot", [0.0, 0.0, 0.0])
			if lo_a.size() >= 3 and hi_a.size() >= 3:
				var lo_v := Vector3(float(lo_a[0]), float(lo_a[1]), float(lo_a[2]))
				var hi_v := Vector3(float(hi_a[0]), float(hi_a[1]), float(hi_a[2]))
				var brot_v := Vector3(float(brot_a[0]), float(brot_a[1]), float(brot_a[2])) if brot_a.size() >= 3 else Vector3.ZERO
				var is_rot := bool(cbox.get("rotating", false))
				var gm_b := str(cbox.get("ground_model", "concrete"))
				main.sim_node.add_terrain_collision_box(pos, rot_deg, lo_v, hi_v, brot_v, is_rot, false, scl, gm_b)

	await main._loading_step(0.65, Loc.t("Merging buildings", "Объединение зданий"))
	if use_multimesh_batching:
		# C++ batching of ALL non-decor static architecture by material and map cell (triangle level, so even
		# giant single-mesh arenas split into frustum-culled cells). Decor is never split (traffic light poles keep
		# their panels) and roads/buildings get no visibility range, so they never vanish.
		# The cell size follows the material's triangle count: heavy ones (foliage, dense roads) get small cells,
		# which cull and simplify better; light ones (signs, doors) get big cells, which cost fewer draw calls.
		const HEAVY_CELL := 160.0
		const LIGHT_CELL := 480.0
		const LIGHT_MAX_TRIS := 3000
		var mat_tris: Dictionary = {}
		var super_entries: Array = []
		var mat_id_to_res: Dictionary = {}
		var flat_mats: Dictionary = {}
		for bkey in mm_buckets.keys():
			var b: Dictionary = mm_buckets[bkey]
			var xforms: Array = b["transforms"]
			var cnt: int = xforms.size()
			var b_mesh: Mesh = b["mesh"]
			var b_mat: Material = b["mat"]
			var b_sh: bool = bool(b["cast_shadow"])
			var b_vis: float = float(b["vis_end"])
			var b_decor: bool = bool(b.get("is_minor_decor", false))
			var mesh_rad: float = b_mesh.get_aabb().size.length() * 0.5
			var is_giant_mesh: bool = (mesh_rad > 90.0)
			var is_giant_forest: bool = (b_decor and cnt <= 2 and mesh_rad > 180.0)
			var merge_lowpoly_static: bool = false
			if not b_decor and cnt > 2 and cnt <= 64 and b_mesh is ArrayMesh and (total_objs > 100 or is_mobile_opt):
				var am_chk := b_mesh as ArrayMesh
				var tot_v := 0
				for si_c in range(am_chk.get_surface_count()):
					var arr_c := am_chk.surface_get_arrays(si_c)
					if arr_c.size() > Mesh.ARRAY_VERTEX and arr_c[Mesh.ARRAY_VERTEX] is PackedVector3Array:
						tot_v += (arr_c[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
				if tot_v > 0 and tot_v * cnt <= 24000:
					merge_lowpoly_static = true
			# A few objects of many surfaces each (a whole village in 50 meshes) are as many draw calls as a city.
			var is_many_surfaces: bool = not splat_cfg.is_empty() and b_mesh.get_surface_count() >= 4
			if ((cnt <= 2 and not b_decor and (total_objs > 100 or is_giant_mesh or is_many_surfaces or is_mobile_opt)) or merge_lowpoly_static or is_giant_forest) and b_mesh is ArrayMesh:
				var am_src := b_mesh as ArrayMesh
				var sc := am_src.get_surface_count()
				for ti in range(cnt):
					var xf: Transform3D = xforms[ti]
					for si in range(sc):
						var smat: Material = b_mat if b_mat != null else am_src.surface_get_material(si)
						if smat == null:
							smat = fallback_terrain_mat
						var entry := {"mesh": am_src, "surf": si, "xform": xf, "cast_shadow": b_sh}
						var flat := _flat_batch_material(smat, flat_mats)
						if flat != null:
							entry["color"] = (smat as StandardMaterial3D).albedo_color
							smat = flat
						elif smat.has_meta("baked_light"):
							entry["vertex_colors"] = true
						var mid := smat.get_instance_id()
						mat_id_to_res[mid] = smat
						entry["mat_id"] = mid
						mat_tris[mid] = int(mat_tris.get(mid, 0)) + am_src.surface_get_array_index_len(si) / 3
						super_entries.append(entry)
			elif cnt == 1:
				var mi := MeshInstance3D.new()
				mi.name = str(b["name"])
				mi.mesh = _want_lods(b_mesh, mi)
				if b_mat != null:
					mi.material_override = b_mat
				mi.transform = xforms[0]
				mi.set_meta("base_cast_shadow", b_sh)
				if not b_sh:
					mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				mi.set_meta("aabb_radius", mesh_rad)
				if b_vis > 0.0 and mesh_rad < 180.0:
					mi.set_meta("base_vis_end", b_vis)
					mi.visibility_range_end = mesh_rad + b_vis
				if b_decor:
					mi.set_meta("is_minor_decor", true)
					mi.layers = 4
				main.terrain_objects_root.add_child(mi)
			else:
				var mmi := MultiMeshInstance3D.new()
				mmi.name = "Batch_" + str(b["name"])
				var mm := MultiMesh.new()
				mm.transform_format = MultiMesh.TRANSFORM_3D
				mm.mesh = _want_lods(b_mesh, mmi)
				mm.instance_count = cnt
				var base_aabb: AABB = b_mesh.get_aabb()
				var mm_aabb := AABB()
				for ti in range(cnt):
					var xf_i: Transform3D = xforms[ti]
					mm.set_instance_transform(ti, xf_i)
					var inst_aabb: AABB = xf_i * base_aabb
					mm_aabb = inst_aabb if ti == 0 else mm_aabb.merge(inst_aabb)
				mmi.multimesh = mm
				mmi.custom_aabb = mm_aabb
				if b_mat != null:
					mmi.material_override = b_mat
				mmi.set_meta("base_cast_shadow", b_sh)
				if not b_sh:
					mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				var mm_rad: float = mm_aabb.size.length() * 0.5
				mmi.set_meta("aabb_radius", mm_rad)
				if b_vis > 0.0 and mm_rad < 220.0:
					mmi.set_meta("base_vis_end", b_vis)
					mmi.visibility_range_end = mm_rad + b_vis
				if b_decor:
					mmi.set_meta("is_minor_decor", true)
					mmi.layers = 4
				main.terrain_objects_root.add_child(mmi)

		# Materialize C++ triangle-level spatial Super-Batches (tight frustum-culled cells, unlimited vis_range!)
		if not super_entries.is_empty():
			var is_light := func(e: Dictionary) -> bool: return int(mat_tris[e["mat_id"]]) < LIGHT_MAX_TRIS
			var built_batches: Array = main.sim_node.build_spatial_super_batches(super_entries.filter(is_light), LIGHT_CELL)
			built_batches.append_array(main.sim_node.build_spatial_super_batches(super_entries.filter(func(e): return not is_light.call(e)), HEAVY_CELL))
			var sg_idx := 0
			for item in built_batches:
				if not (item is Dictionary):
					continue
				var merged_mesh: Mesh = item.get("mesh", null)
				if merged_mesh == null or merged_mesh.get_surface_count() <= 0:
					continue
				var smi := MeshInstance3D.new()
				smi.name = "SuperBatch_%d" % sg_idx
				sg_idx += 1
				smi.mesh = _want_lods(merged_mesh, smi)
				var mid: int = int(item.get("mat_id", 0))
				smi.material_override = mat_id_to_res.get(mid, fallback_terrain_mat)
				smi.position = item.get("cell_origin", Vector3.ZERO)
				var b_sh: bool = bool(item.get("cast_shadow", false))
				smi.set_meta("base_cast_shadow", b_sh)
				if not b_sh:
					smi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				smi.set_meta("aabb_radius", merged_mesh.get_aabb().size.length() * 0.5)
				main.terrain_objects_root.add_child(smi)

	await _finish_lods()
	await main._loading_step(0.80, Loc.t("Terrain mesh", "Сетка рельефа"))

	# Split heightmap & flat arenas into frustum-culled chunks aligned 1:1 with physics heightmap vertices!
	# Skip base terrain chunks ONLY on flat arenas that have no splat terrain and provide their own CMFloor mesh.
	var cm_floor_node := main.terrain_objects_root.get_node_or_null("CMFloor") if main.terrain_objects_root != null else null
	var has_cm_floor := splat_cfg.is_empty() and cm_floor_node != null and not cm_floor_node.is_queued_for_deletion()
	var hm_w_chk: int = int(hm_sz[0]) if (hm_sz is Array and hm_sz.size() >= 1) else 0
	var chunk_grid_div: int = 16 if hm_w_chk >= 1025 else 8
	var terrain_chunks: Array = [] if has_cm_floor else main.sim_node.build_terrain_chunks(chunk_grid_div)
	if not terrain_chunks.is_empty() and main.terrain_chunks_root != null:
		main.terrain_mesh_inst.visible = false
		main.terrain_mesh_inst.mesh = null
		var shared_tmat: Material = main.terrain_mesh_inst.material_override
		for ci in range(terrain_chunks.size()):
			var cinfo: Dictionary = terrain_chunks[ci]
			var m_hi: Mesh = cinfo["mesh"]
			var m_lo: Mesh = cinfo.get("mesh_lod", m_hi)
			var cpos: Vector3 = cinfo["position"]
			var cmi := MeshInstance3D.new()
			cmi.name = "TerrainChunk_%02d" % ci
			cmi.mesh = m_lo
			cmi.position = cpos
			cmi.material_override = shared_tmat
			cmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			main._terrain_chunk_radius = float(cinfo.get("chunk_radius", 360.0))
			main.terrain_chunks_root.add_child(cmi)
			main._terrain_chunk_records.append({
				"node": cmi,
				"mesh_hi": m_hi,
				"mesh_lo": m_lo,
				"center": cpos,
				"is_hi": false,
			})
		main._update_terrain_chunk_lod(true)
	else:
		main.terrain_mesh_inst.visible = not has_cm_floor
		main.terrain_mesh_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if not has_cm_floor:
			main.terrain_mesh_inst.mesh = main.sim_node.build_terrain_mesh()
		else:
			main.terrain_mesh_inst.mesh = null

	# Authentic Rigs of Rods Water Surface + Buoyancy/Drag Physics (from .terrn2 Water=1 & WaterLine)
	var has_w: bool = bool(t_entry.get("has_water", false))
	var water_y: float = float(t_entry.get("water_line", 0.0))
	main.sim_node.set_water_level(has_w, water_y)
	if has_w:
		_build_terrain_water_surface(float(ws[0]), float(ws[2]), water_y)

	await main._loading_step(0.86, Loc.t("Grass", "Трава"))
	# Authentic Rigs of Rods Paged Grass Layers (from .tobj grass / grass2 directives)
	var grass_layers_arr: Array = t_entry.get("grass_layers", [])
	if not grass_layers_arr.is_empty():
		_build_terrain_grass_layers(t_entry, float(ws[0]), float(ws[2]), has_w, water_y)

	# Register any map-authored gas/fuel event entities into interactive refuel stations!
	for ent in t_entry.get("entities", []):
		if ent is Dictionary:
			var ekind := str(ent.get("kind", "")).to_lower()
			var ev_s := str(ent.get("event", "")).to_lower()
			var en_s := str(ent.get("name", "")).to_lower()
			if ekind == "event" and (ev_s.find("gas") != -1 or ev_s.find("fuel") != -1 or en_s.find("gas") != -1 or en_s.find("pemex") != -1):
				var ep: Array = ent.get("pos", [])
				if ep.size() >= 3:
					main._gas_station_positions.append(Vector3(float(ep[0]), float(ep[1]), float(ep[2])))

	# Clear any proving-ground debug obstacle boxes (terrn2 maps provide their own visual meshes!)
	for oc in main.obstacles_root.get_children():
		oc.queue_free()
	main._apply_graphics_settings()
	# Map AngelScript (races, missions, triggers) is not executed; say so instead of failing silently.
	var map_scripts: Array = t_entry.get("scripts", []) if t_entry.get("scripts", []) is Array else []
	if not map_scripts.is_empty():
		main._show_hud_toast(Loc.tr_text("MAP SCRIPTS ARE NOT SUPPORTED YET"), 4.5)

func _build_terrain_water_surface(world_x: float, world_z: float, water_y: float) -> void:
	if main.water_mesh_inst != null and is_instance_valid(main.water_mesh_inst):
		main.water_mesh_inst.queue_free()
	main.water_mesh_inst = MeshInstance3D.new()
	main.water_mesh_inst.name = "WaterSurface"
	var pm := PlaneMesh.new()
	var span_x := world_x + 2400.0
	var span_z := world_z + 2400.0
	pm.size = Vector2(span_x, span_z)
	pm.subdivide_width = 64
	pm.subdivide_depth = 64
	main.water_mesh_inst.mesh = pm
	main.water_mesh_inst.position = Vector3(world_x * 0.5, water_y, world_z * 0.5)
	main.water_mesh_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var wsh := Shader.new()
	wsh.code = Main.WATER_SHADER_CODE
	var wmat := ShaderMaterial.new()
	wmat.shader = wsh
	var wsh_low := Shader.new()
	wsh_low.code = "#define WATER_LOW\n" + Main.WATER_SHADER_CODE
	wmat.set_meta("shader_full", wsh)
	wmat.set_meta("shader_low", wsh_low)
	main.water_mesh_inst.material_override = wmat
	main.add_child(main.water_mesh_inst)
	main._sync_water_shader_atmosphere()

func _make_grass_tuft_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var add_quad := func(cx: float, cz: float, ax: float, az: float, h_scale: float) -> void:
		var v0 := Vector3(cx - ax, 0.0, cz - az)
		var v1 := Vector3(cx + ax, 0.0, cz + az)
		var v2 := Vector3(cx + ax, h_scale, cz + az)
		var v3 := Vector3(cx - ax, h_scale, cz - az)
		st.set_normal(Vector3.UP); st.set_uv(Vector2(0.0, 1.0)); st.add_vertex(v0)
		st.set_normal(Vector3.UP); st.set_uv(Vector2(1.0, 1.0)); st.add_vertex(v1)
		st.set_normal(Vector3.UP); st.set_uv(Vector2(1.0, 0.0)); st.add_vertex(v2)
		st.set_normal(Vector3.UP); st.set_uv(Vector2(0.0, 1.0)); st.add_vertex(v0)
		st.set_normal(Vector3.UP); st.set_uv(Vector2(1.0, 0.0)); st.add_vertex(v2)
		st.set_normal(Vector3.UP); st.set_uv(Vector2(0.0, 0.0)); st.add_vertex(v3)
	# Lush 3-tuft crossed-blade cluster per MultiMesh instance (3x meadow fullness at zero extra draw calls!)
	add_quad.call(0.0, 0.0, 0.55, 0.0, 1.0)
	add_quad.call(0.0, 0.0, 0.0, 0.55, 1.0)
	add_quad.call(0.42, 0.28, 0.42, 0.22, 0.85)
	add_quad.call(0.42, 0.28, -0.22, 0.42, 0.85)
	add_quad.call(-0.38, -0.32, 0.40, -0.26, 0.90)
	add_quad.call(-0.38, -0.32, 0.26, 0.40, 0.90)
	return st.commit()

func _build_terrain_grass_layers(t_entry: Dictionary, world_x: float, world_z: float, has_w: bool, water_y: float) -> void:
	if main.terrain_objects_root == null or main.sim_node == null:
		return
	var layers: Array = t_entry.get("grass_layers", [])
	if layers.is_empty():
		return
	var tex_dir: String = str(t_entry.get("dir", "")).path_join("textures")
	# Grass density/colour maps cover the original RoR map rectangle, which on stitched
	# multi-page terrains is only part of the terrain (see ModImporter "map_bounds").
	var bx0 := 0.0
	var bz0 := 0.0
	var bx1 := world_x
	var bz1 := world_z
	var mb: Array = t_entry.get("map_bounds", []) if t_entry.get("map_bounds", []) is Array else []
	if mb.size() >= 4 and float(mb[2]) > float(mb[0]) and float(mb[3]) > float(mb[1]):
		bx0 = float(mb[0])
		bz0 = float(mb[1])
		bx1 = float(mb[2])
		bz1 = float(mb[3])
	var tuft_mesh := _make_grass_tuft_mesh()
	var grass_sh := Shader.new()
	grass_sh.code = Main.GRASS_TUFT_SHADER_CODE

	for li in range(layers.size()):
		var gl: Dictionary = layers[li]
		var gtex_file := str(gl.get("texture", ""))
		if gtex_file.is_empty():
			continue
		var gtex := main._load_texture(tex_dir.path_join(gtex_file))
		if gtex == null:
			continue
		var g_range := clampf(float(gl.get("range", 80.0)), 25.0, 220.0)
		var g_sway_s := float(gl.get("sway_speed", 0.4))
		var g_sway_l := float(gl.get("sway_length", 0.1))
		var g_dens := clampf(float(gl.get("density", 0.6)), 0.05, 5.0)
		var min_x := maxf(0.18, float(gl.get("min_x", 0.5)))
		var min_y := maxf(0.18, float(gl.get("min_y", 0.4)))
		var max_x := maxf(min_x, float(gl.get("max_x", 1.1)))
		var max_y := maxf(min_y, float(gl.get("max_y", 0.9)))
		var min_h := float(gl.get("min_h", -9999.0))
		var max_h := float(gl.get("max_h", 9999.0))

		var dimg: Image = null
		var dmap_f := str(gl.get("density_map", ""))
		if not dmap_f.is_empty() and FileAccess.file_exists(tex_dir.path_join(dmap_f)):
			dimg = Image.load_from_file(tex_dir.path_join(dmap_f))
		var cimg: Image = null
		var cmap_f := str(gl.get("color_map", ""))
		if not cmap_f.is_empty() and FileAccess.file_exists(tex_dir.path_join(cmap_f)):
			cimg = Image.load_from_file(tex_dir.path_join(cmap_f))

		var gmat := ShaderMaterial.new()
		gmat.shader = grass_sh
		gmat.set_shader_parameter("grass_tex", gtex)
		gmat.set_shader_parameter("sway_speed", g_sway_s)
		gmat.set_shader_parameter("sway_length", g_sway_l)
		gmat.set_shader_parameter("fade_dist", g_range)

		# Deterministic spatial-chunked MultiMesh scatter (100m cells, capped for smooth 60-90 FPS on mobile!)
		var area_m2 := maxf(1.0, (bx1 - bx0) * (bz1 - bz0))
		var max_tufts := 20000
		var desired := mini(max_tufts, int(round(clampf(area_m2 * 0.014 * g_dens, 800.0, float(max_tufts)))))
		var grid_n := clampi(int(round(sqrt(float(desired)))), 28, 142)
		var cell_sz := 110.0
		var chunk_xforms: Dictionary = {}
		var chunk_colors: Dictionary = {}

		for gz in range(grid_n):
			for gx in range(grid_n):
				var h1 := float(((gx * 73856093 ^ gz * 19349663 ^ (li + 1) * 83492791) & 0xFFFF)) / 65535.0
				var h2 := float(((gx * 2971215073 ^ gz * 4806199 ^ (li + 7) * 15485863) & 0xFFFF)) / 65535.0
				var h3 := float(((gx * 1299709 ^ gz * 49979687 ^ (li + 13) * 32452843) & 0xFFFF)) / 65535.0
				var u := clampf((float(gx) + 0.15 + h1 * 0.70) / float(grid_n), 0.001, 0.999)
				var v := clampf((float(gz) + 0.15 + h2 * 0.70) / float(grid_n), 0.001, 0.999)
				if dimg != null:
					var dp := dimg.get_pixel(mini(dimg.get_width() - 1, int(u * float(dimg.get_width()))), mini(dimg.get_height() - 1, int(v * float(dimg.get_height()))))
					var dval := maxf(dp.r, maxf(dp.g, dp.b))
					if dval < 0.14 or h3 > dval:
						continue
				var wx := lerpf(bx0, bx1, u)
				var wz := lerpf(bz0, bz1, v)
				if wx < 0.0 or wz < 0.0 or wx > world_x or wz > world_z:
					continue
				var wy := float(main.sim_node.get_terrain_height_at(wx, wz))
				if wy < min_h or wy > max_h:
					continue
				if has_w and wy < water_y + 0.15:
					continue
				var sx := lerpf(min_x, max_x, h1)
				var sy := lerpf(min_y, max_y, h2)
				var yaw := h3 * TAU
				var basis := Basis(Vector3.UP, yaw).scaled(Vector3(sx, sy, sx))
				var xf := Transform3D(basis, Vector3(wx, wy - 0.04, wz))
				var tint := Color(1.0, 1.0, 1.0, 1.0)
				if cimg != null:
					tint = cimg.get_pixel(mini(cimg.get_width() - 1, int(u * float(cimg.get_width()))), mini(cimg.get_height() - 1, int(v * float(cimg.get_height()))))
					tint.a = 1.0
				var ck := "%d_%d" % [int(floorf(wx / cell_sz)), int(floorf(wz / cell_sz))]
				if not chunk_xforms.has(ck):
					chunk_xforms[ck] = []
					chunk_colors[ck] = []
				(chunk_xforms[ck] as Array).append(xf)
				(chunk_colors[ck] as Array).append(tint)

		for ck in chunk_xforms.keys():
			var xfs: Array = chunk_xforms[ck]
			var cols: Array = chunk_colors[ck]
			var cnt := xfs.size()
			if cnt <= 0:
				continue
			var mmi := MultiMeshInstance3D.new()
			mmi.name = "GrassL%d_%s" % [li, str(ck)]
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_colors = true
			mm.mesh = tuft_mesh
			mm.instance_count = cnt
			var min_p := Vector3(1e9, 1e9, 1e9)
			var max_p := Vector3(-1e9, -1e9, -1e9)
			for i in range(cnt):
				var xf_i: Transform3D = xfs[i]
				mm.set_instance_transform(i, xf_i)
				mm.set_instance_color(i, cols[i] as Color)
				min_p = min_p.min(xf_i.origin)
				max_p = max_p.max(xf_i.origin + Vector3(0.0, max_y, 0.0))
			mmi.multimesh = mm
			mmi.custom_aabb = AABB(min_p - Vector3(max_x, 0.2, max_x), (max_p - min_p) + Vector3(max_x * 2.0, 0.4, max_x * 2.0))
			mmi.material_override = gmat
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			var arad := mmi.custom_aabb.size.length() * 0.5
			mmi.set_meta("aabb_radius", arad)
			mmi.set_meta("base_vis_end", g_range)
			mmi.visibility_range_end = arad + g_range
			mmi.set_meta("is_minor_decor", true)
			mmi.set_meta("is_grass", true)
			mmi.layers = 16  # grass: seen by the main camera and mirrors, not by the survey-map capture
			main.terrain_objects_root.add_child(mmi)
