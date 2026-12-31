extends RefCounted
const BUNDLED_CONTENT := preload("res://scripts/main/BundledContent.gd")
## Content catalog discovery (built-in + user mods) and the map/vehicle selector (garage) UI:
## selector cards, preview cards, spec panel, garage filters, mods tab and About screen.
## Functions moved out of Main.gd verbatim; Main keeps thin forwarding stubs with the same names.
## All scene state still lives on Main and is accessed through `main`.

var main: Main


func _init(m: Main) -> void:
	main = m


func _discover_catalogs() -> void:
	main.VEHICLE_CATALOG.clear()
	main.TERRAIN_CATALOG.clear()
	BUNDLED_CONTENT.cleanup_legacy()

	var idx := main._read_json_dict("res://assets/catalog_index.json")

	var append_vehicle_manifest := func(mpath: String, vdir: String, fallback_id: String, is_user: bool) -> void:
		var m := main._read_json_dict(mpath)
		if m.is_empty():
			return
		# Some bundled models are licensed for official builds only and are not in the public
		# repository; skip the vehicle when they were not supplied at build time.
		var req_file := str(m.get("requires_file", ""))
		if not req_file.is_empty() and not (FileAccess.file_exists(vdir.path_join(req_file)) or ResourceLoader.exists(vdir.path_join(req_file))):
			print("[Catalog] %s skipped: %s not present (official builds only)" % [str(m.get("id", fallback_id)), req_file])
			return
		var extra_mats: Dictionary = m.get("extra_materials", {})
		var raw_configs: Array = m.get("configs", [])
		var configs_list: Array = []
		if raw_configs.is_empty():
			raw_configs = [m]
		for cfg in raw_configs:
			var prev_rel: String = str(cfg.get("preview", m.get("preview", "")))
			if prev_rel.is_empty() or not (FileAccess.file_exists(vdir.path_join(prev_rel)) or ResourceLoader.exists(vdir.path_join(prev_rel))):
				prev_rel = str(m.get("preview", ""))
			var dt_s: String = str(cfg.get("drivetrain", m.get("drivetrain", "2WD")))
			var cfg_cat_raw: String = str(cfg.get("category", m.get("category", ""))).to_lower()
			var cfg_cat: String = "vehicle"
			if cfg_cat_raw == "prop" or dt_s == "PROP":
				cfg_cat = "prop"
			elif cfg_cat_raw == "trailer" or dt_s == "TRAILER":
				cfg_cat = "trailer"
			var cfg_entry := {
				"id": str(cfg.get("id", m.get("id", "cfg"))),
				"label": str(cfg.get("name", m.get("name", "RoR Vehicle"))),
				"description": str(cfg.get("description", m.get("description", ""))),
				"description_ru": str(cfg.get("description_ru", m.get("description_ru", ""))),
				"category": cfg_cat,
				"dir": vdir,
				"path": vdir.path_join(str(cfg.get("truck_file", m.get("truck_file", "")))),
				"mesh_dir": vdir.path_join("meshes"),
				"tex_dir": vdir.path_join("textures"),
				"meshes": cfg.get("meshes", m.get("meshes", [])),
				"extra_materials": extra_mats,
				"submesh_material": str(cfg.get("submesh_material", m.get("submesh_material", ""))),
				"preview": vdir.path_join(prev_rel) if not prev_rel.is_empty() else "",
				"has_flexbodies": bool(cfg.get("has_flexbodies", m.get("has_flexbodies", false))),
				"engine_type": str(cfg.get("engine_type", m.get("engine_type", "Gasoline"))),
				"engine_type_ru": str(cfg.get("engine_type_ru", m.get("engine_type_ru", ""))),
				"drivetrain": dt_s,
				"torque_nm": float(cfg.get("torque_nm", m.get("torque_nm", 200.0))),
				"idle_rpm": int(cfg.get("idle_rpm", m.get("idle_rpm", 800))),
				"max_rpm": int(cfg.get("max_rpm", m.get("max_rpm", 5500))),
				"gears": int(cfg.get("gears", m.get("gears", 5))),
				"est_top_speed_kmh": int(cfg.get("est_top_speed_kmh", m.get("est_top_speed_kmh", 180))),
				"approx_mass_kg": int(cfg.get("approx_mass_kg", m.get("approx_mass_kg", 1500))),
				"node_count": int(cfg.get("node_count", m.get("node_count", 0))),
				"beam_count": int(cfg.get("beam_count", m.get("beam_count", 0))),
				"command_count": int(cfg.get("command_count", m.get("command_count", 0))),
				"sounds": cfg.get("sounds", m.get("sounds", {})),
				"cam_dist": float(cfg.get("cam_dist", m.get("cam_dist", 5.5))),
				"cam_height": float(cfg.get("cam_height", m.get("cam_height", 1.7))),
				"default_overlay": int(cfg.get("default_overlay", m.get("default_overlay", 2))),
				"compat": cfg.get("compat", {}) if cfg.get("compat", {}) is Dictionary else {},
				"ror_handling": bool(cfg.get("ror_handling", m.get("ror_handling", false))),
				"traffic": bool(cfg.get("traffic", m.get("traffic", true))),
				"beta": bool(cfg.get("beta", m.get("beta", false))),
				"beta_note": str(cfg.get("beta_note", m.get("beta_note", ""))),
				"beta_note_ru": str(cfg.get("beta_note_ru", m.get("beta_note_ru", ""))),
			}
			# RoR skins (.skin) usable by this config: matched by truck GUID like upstream SkinManager
			var all_skins: Array = m.get("skins", [])
			if not all_skins.is_empty():
				var cfg_guid := str(cfg.get("guid", ""))
				var cfg_skins := ModImporter.skins_for_guid(all_skins, cfg_guid)
				if not cfg_skins.is_empty():
					cfg_entry["skins"] = cfg_skins
			if not str(cfg.get("default_skin", "")).is_empty():
				cfg_entry["default_skin"] = str(cfg["default_skin"])
			# Cached RoR section-config names (vehicle.json of imported mods); otherwise resolved lazily.
			if cfg.get("section_configs") is Array:
				cfg_entry["section_configs"] = cfg.get("section_configs")
			configs_list.append(cfg_entry)
		var fam_prev: String = str(m.get("preview", ""))
		var fam_cat_raw: String = str(m.get("category", "")).to_lower()
		var fam_cat: String = str(configs_list[0].get("category", "vehicle"))
		if fam_cat_raw == "prop":
			fam_cat = "prop"
		elif fam_cat_raw == "trailer":
			fam_cat = "trailer"
		elif fam_cat_raw == "vehicle":
			fam_cat = "vehicle"
		var fam_label: String = str(m.get("name", "RoR Vehicle"))
		if Loc.is_ru() and not str(m.get("name_ru", "")).is_empty():
			fam_label = str(m["name_ru"])
		if is_user:
			# Auto-clean legacy '.zip.part' download names from older installs using modhub_meta title or first config name!
			if fam_label.to_lower().find(".part") != -1 or fam_label.to_lower().find(".zip") != -1 or fam_label.to_lower().begins_with("mod "):
				var hm_n := main._read_json_dict(vdir.path_join("modhub_meta.json"))
				var better_name := str(hm_n.get("title", "")).strip_edges()
				if better_name.is_empty() and not configs_list.is_empty():
					better_name = str(configs_list[0].get("label", "")).strip_edges()
				if not better_name.is_empty():
					fam_label = better_name
			# Prefer real curated ModHub cover (hub_cover.png), or upgrade old 384x256 white 3D stubs to crisp drawn placeholder!
			var hc_path := vdir.path_join("hub_cover.png")
			if FileAccess.file_exists(hc_path) and (fam_prev.is_empty() or fam_prev == "preview.png"):
				fam_prev = "hub_cover.png"
			elif not FileAccess.file_exists(hc_path) and FileAccess.file_exists(vdir.path_join("modhub_meta.json")) and main.mod_hub_client != null and DisplayServer.get_name() != "headless":
				var cap_id := str(m.get("id", fallback_id))
				if not main._fetching_mod_covers.has(cap_id):
					var hm_dict := main._read_json_dict(vdir.path_join("modhub_meta.json"))
					var hm_url := str(hm_dict.get("primary_image_url", hm_dict.get("thumbnail_url", "")))
					if not hm_url.is_empty():
						main._fetching_mod_covers[cap_id] = true
						var cap_dir := vdir
						main.mod_hub_client.fetch_image_async(hm_url, func(tex: Texture2D):
							if tex != null and tex.get_image() != null and not tex.get_image().is_empty():
								var himg := tex.get_image().duplicate()
								if himg.save_png(cap_dir.path_join("hub_cover.png")) == OK:
									main.texture_cache.erase(cap_dir.path_join("hub_cover.png"))
									main._save_mod_preview_image(himg, cap_dir, cap_id)
									reload_catalogs_live()
						)
			elif fam_prev == "preview.png" and not FileAccess.file_exists(hc_path):
				# Retroactively upgrade legacy 384x256 untextured white 3D stubs into the sleek 512x288 drawn Rixof placeholder!
				var p_full := vdir.path_join("preview.png")
				if FileAccess.file_exists(p_full) and int(m.get("preview_v", 0)) < 2:
					var old_img := Image.load_from_file(p_full)
					if old_img != null and old_img.get_width() == 384 and old_img.get_height() == 256:
						main._save_mod_preview_image(main._render_procedural_fallback_preview(fam_label, fam_cat), vdir, str(m.get("id", fallback_id)))
		main.VEHICLE_CATALOG.append({
			"id": str(m.get("id", fallback_id)),
			"label": fam_label,
			"category": fam_cat,
			"beta": bool(m.get("beta", false)),
			"beta_note": str(m.get("beta_note", "")),
			"beta_note_ru": str(m.get("beta_note_ru", "")),
			"is_user_mod": is_user,
			"dir": vdir,
			"preview": vdir.path_join(fam_prev) if not fam_prev.is_empty() else str(configs_list[0].get("preview", "")),
			"configs": configs_list,
		})

	var append_terrain_manifest := func(mpath: String, tdir: String, fallback_id: String, is_user: bool) -> void:
		var m := main._read_json_dict(mpath)
		if m.is_empty():
			return
		var prev_rel := str(m.get("preview", ""))
		if is_user and FileAccess.file_exists(tdir.path_join("hub_cover.png")):
			prev_rel = "hub_cover.png"
		var map_prev_abs := tdir.path_join(prev_rel) if not prev_rel.is_empty() else ""
		var base_sp: Array = m.get("start_pos", [256.0, 5.0, 256.0])
		if base_sp.size() < 3:
			base_sp = [256.0, 5.0, 256.0]
		var spawn_points_out: Array = []
		var raw_sps: Variant = m.get("spawn_points", [])
		if raw_sps is Array:
			for spi in range((raw_sps as Array).size()):
				var rsp: Variant = (raw_sps as Array)[spi]
				if not (rsp is Dictionary):
					continue
				var d_sp: Dictionary = rsp
				var p_arr: Array = d_sp.get("pos", base_sp)
				if p_arr.size() < 3:
					p_arr = base_sp
				var sp_prev_rel := str(d_sp.get("preview", "")).strip_edges()
				var sp_prev_abs := ""
				if not sp_prev_rel.is_empty():
					var cand_p := tdir.path_join(sp_prev_rel)
					if FileAccess.file_exists(cand_p) or ResourceLoader.exists(cand_p):
						sp_prev_abs = cand_p
				if sp_prev_abs.is_empty():
					sp_prev_abs = map_prev_abs
				spawn_points_out.append({
					"id": str(d_sp.get("id", "spawn_%d" % spi)),
					"name": str(d_sp.get("name", "Spawn %d" % (spi + 1))),
					"name_ru": str(d_sp.get("name_ru", "")),
					"description": str(d_sp.get("description", "")),
					"description_ru": str(d_sp.get("description_ru", "")),
					"pos": [float(p_arr[0]), float(p_arr[1]), float(p_arr[2])],
					"yaw": float(d_sp.get("yaw", 0.0)),
					"preview": sp_prev_abs,
					"default": bool(d_sp.get("default", spi == 0)),
				})
		if spawn_points_out.is_empty():
			spawn_points_out.append({
				"id": "default",
				"name": "Default Spawn",
				"name_ru": "Стартовая точка",
				"description": "Map default starting location",
				"description_ru": "Стандартная точка старта карты",
				"pos": [float(base_sp[0]), float(base_sp[1]), float(base_sp[2])],
				"yaw": 0.0,
				"preview": map_prev_abs,
				"default": true,
			})
		main.TERRAIN_CATALOG.append({
			"id": str(m.get("id", fallback_id)),
			"name": str(m.get("name", "RoR Terrain")),
			"name_ru": str(m.get("name_ru", "")),
			"author": str(m.get("author", "Rigs of Rods")),
			"description": str(m.get("description", "")),
			"description_ru": str(m.get("description_ru", "")),
			"type": str(m.get("type", "proving_ground")),
			"is_user_mod": is_user,
			"dir": tdir,
			"manifest": mpath,
			"world_size": m.get("world_size", [512.0, 1.0, 512.0]),
			"start_pos": base_sp,
			"spawn_points": spawn_points_out,
			"gravity": float(m.get("gravity", -9.807)),
			"has_water": bool(m.get("has_water", false)),
			"open_sea": bool(m.get("open_sea", false)),
			"water_line": float(m.get("water_line", 0.0)),
			"water_bottom_line": float(m.get("water_bottom_line", -9999.0)),
			"ambient_color": m.get("ambient_color", []),
			"sky_color": m.get("sky_color", []),
			"caelum_cfg": str(m.get("caelum_cfg", "")),
			"sandstorm_cubemap": str(m.get("sandstorm_cubemap", "")),
			"sight_range": float(m.get("sight_range", 2500.0)),
			"heightmap": tdir.path_join(str(m.get("heightmap", ""))) if not str(m.get("heightmap", "")).is_empty() else "",
			"heightmap_r16": tdir.path_join(str(m.get("heightmap_r16", ""))) if not str(m.get("heightmap_r16", "")).is_empty() else "",
			"heightmap_size": m.get("heightmap_size", [0, 0]),
			"ground_map": tdir.path_join(str(m.get("ground_map", ""))) if not str(m.get("ground_map", "")).is_empty() else "",
			"ground_map_size": m.get("ground_map_size", [0, 0]),
			"ground_palette": m.get("ground_palette", []),
			"mud": m.get("mud", null),
			"car_wash": m.get("car_wash", []),
			"lamps": m.get("lamps", []),
			"terrain_splat": m.get("terrain_splat", {}),
			"grass_layers": m.get("grass_layers", []),
			"map_bounds": m.get("map_bounds", []),
			"scripts": m.get("scripts", []),
			"preview": tdir.path_join(prev_rel) if not prev_rel.is_empty() else "",
			"materials": m.get("materials", {}),
			"objects": m.get("objects", []),
			"entities": m.get("entities", []),
		})

	for vref in idx.get("vehicles", []):
		append_vehicle_manifest.call(str(vref.get("manifest", "")), str(vref.get("dir", "")), str(vref.get("id", "vehicle")), false)

	for tref in idx.get("terrains", []):
		append_terrain_manifest.call(str(tref.get("manifest", "")), str(tref.get("dir", "")), str(tref.get("id", "terrain")), false)

	# Official content pack (converted at build time by .local_tools/build_official_content.gd)
	var off_idx := main._read_json_dict("res://assets/official/official_index.json")
	for vref in off_idx.get("vehicles", []):
		append_vehicle_manifest.call(str(vref.get("manifest", "")), str(vref.get("dir", "")), str(vref.get("id", "vehicle")), false)
	for tref in off_idx.get("terrains", []):
		append_terrain_manifest.call(str(tref.get("manifest", "")), str(tref.get("dir", "")), str(tref.get("id", "terrain")), false)

	# Also discover all user-imported mods (vehicles AND maps!) from user://mods/installed_mods.json (live without restart!)
	for umod in Main.MOD_IMPORTER_SCRIPT.load_installed_mods():
		var u_man: String = str(umod.get("manifest", ""))
		var u_dir: String = str(umod.get("dir", ""))
		var u_cat: String = str(umod.get("category", "")).to_lower()
		var is_map := (u_cat == "map") or u_man.ends_with("terrain.json") or (not u_dir.is_empty() and FileAccess.file_exists(u_dir.path_join("terrain.json")))
		if is_map:
			var t_man := u_man if not u_man.is_empty() and FileAccess.file_exists(u_man) else u_dir.path_join("terrain.json")
			if FileAccess.file_exists(t_man):
				append_terrain_manifest.call(t_man, u_dir, str(umod.get("id", "user_map")), true)
		elif not u_man.is_empty() and FileAccess.file_exists(u_man):
			append_vehicle_manifest.call(u_man, u_dir, str(umod.get("id", "user_mod")), true)

# ----------------------------------------------------------------------------
# BeamNG-Style Map & Vehicle Selectors + Full Specs Inspector
# ----------------------------------------------------------------------------
func _terrain_display_name(t: Dictionary) -> String:
	if Loc.is_ru():
		var nr := str(t.get("name_ru", "")).strip_edges()
		if not nr.is_empty():
			return nr
	return str(t.get("name", "Map"))

func _terrain_display_desc(t: Dictionary) -> String:
	if Loc.is_ru():
		var dr := str(t.get("description_ru", "")).strip_edges()
		if not dr.is_empty():
			return dr
	return str(t.get("description", ""))

func _spawn_display_name(sp: Dictionary) -> String:
	if Loc.is_ru():
		var nr := str(sp.get("name_ru", "")).strip_edges()
		if not nr.is_empty():
			return nr
	return str(sp.get("name", Loc.t("Spawn Point", "Точка спавна")))

func _spawn_display_desc(sp: Dictionary) -> String:
	if Loc.is_ru():
		var dr := str(sp.get("description_ru", "")).strip_edges()
		if not dr.is_empty():
			return dr
	return str(sp.get("description", ""))

func _build_selector_cards() -> void:
	# Style Map Selector header, grid & footer cleanly for both Mobile and PC!
	var map_hdr := main.map_selector_panel.get_node_or_null("VBox/Header/Heading") as Label
	if map_hdr != null:
		map_hdr.text = Loc.t("SELECT MAP", "ВЫБОР КАРТЫ")
		map_hdr.add_theme_font_override("font", RixofUI.ui_bold_font())
		map_hdr.add_theme_font_size_override("font_size", 24)
		map_hdr.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	if main.btn_map_back != null:
		main.btn_map_back.custom_minimum_size = Vector2(132, 44)
		main.btn_map_back.add_theme_font_override("font", RixofUI.ui_bold_font())
		main.btn_map_back.add_theme_font_size_override("font_size", 14)
		RixofUI.style_button(main.btn_map_back, RixofUI.COL_ASPHALT, RixofUI.COL_ASPHALT_HOVER, 12, 18, 10, false)
	if main.btn_map_load != null:
		main.btn_map_load.custom_minimum_size = Vector2(232, 52)
		main.btn_map_load.add_theme_font_override("font", RixofUI.ui_bold_font())
		main.btn_map_load.add_theme_font_size_override("font_size", 16)
		RixofUI.style_accent_button(main.btn_map_load, 14, 22, 12)
	var map_footer := main.map_selector_panel.get_node_or_null("VBox/Footer") as HBoxContainer
	if map_footer != null and main.btn_map_set_default == null:
		main.btn_map_set_default = Button.new()
		main.btn_map_set_default.name = "BtnMapSetDefault"
		main.btn_map_set_default.custom_minimum_size = Vector2(186, 52)
		main.btn_map_set_default.add_theme_font_override("font", RixofUI.ui_bold_font())
		main.btn_map_set_default.add_theme_font_size_override("font_size", 13)
		main.btn_map_set_default.visible = false
		RixofUI.style_button(main.btn_map_set_default, RixofUI.COL_ASPHALT, RixofUI.COL_ASPHALT_HOVER, 14, 16, 10, false)
		main.btn_map_set_default.pressed.connect(func(): _on_map_set_default_spawn())
		map_footer.add_child(main.btn_map_set_default)
		if main.btn_map_load != null:
			map_footer.move_child(main.btn_map_set_default, main.btn_map_load.get_index())
	if main.map_grid != null:
		main.map_grid.columns = 2
		main.map_grid.add_theme_constant_override("h_separation", 16)
		main.map_grid.add_theme_constant_override("v_separation", 16)
	if main.map_selected_info != null:
		main.map_selected_info.custom_minimum_size = Vector2(160, 48)
		main.map_selected_info.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		main.map_selected_info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		main.map_selected_info.clip_text = false
		main.map_selected_info.max_lines_visible = 2
		main.map_selected_info.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		main.map_selected_info.add_theme_font_size_override("font_size", 15)
		main.map_selected_info.add_theme_color_override("font_color", RixofUI.COL_TEXT)

	_rebuild_map_grid()
	_rebuild_vehicle_grid()
	_refresh_selector_highlights()


func _rebuild_map_grid() -> void:
	if main.map_grid == null:
		return
	for c in main.map_grid.get_children():
		main.map_grid.remove_child(c)
		c.queue_free()
	main.map_card_panels.clear()
	main.map_spawn_card_panels.clear()

	var map_scroll := main.map_selector_panel.get_node_or_null("VBox/Scroll") as ScrollContainer
	if map_scroll != null:
		map_scroll.scroll_vertical = 0

	var map_hdr := main.map_selector_panel.get_node_or_null("VBox/Header/Heading") as Label
	if not main.map_showing_spawns or main.TERRAIN_CATALOG.is_empty():
		if map_hdr != null:
			map_hdr.text = Loc.t("SELECT MAP", "ВЫБОР КАРТЫ")
		if main.btn_map_back != null:
			main.btn_map_back.text = Loc.t("BACK", "НАЗАД")
		if main.btn_map_set_default != null:
			main.btn_map_set_default.visible = false
		for i in range(main.TERRAIN_CATALOG.size()):
			var t: Dictionary = main.TERRAIN_CATALOG[i]
			var card := _create_map_hero_card(i, t)
			main.map_grid.add_child(card)
			main.map_card_panels.append(card)
	else:
		main.pending_terrain_idx = clampi(main.pending_terrain_idx, 0, main.TERRAIN_CATALOG.size() - 1)
		var t: Dictionary = main.TERRAIN_CATALOG[main.pending_terrain_idx]
		var sps: Array = t.get("spawn_points", [])
		main.pending_spawn_idx = clampi(main.pending_spawn_idx, 0, max(0, sps.size() - 1))
		if map_hdr != null:
			map_hdr.text = "%s  •  %s" % [_terrain_display_name(t).to_upper(), Loc.t("SPAWN POINTS", "ТОЧКИ СПАВНА")]
		if main.btn_map_back != null:
			main.btn_map_back.text = Loc.t("← MAPS", "← КАРТЫ")
		if main.btn_map_set_default != null:
			main.btn_map_set_default.visible = sps.size() > 1
		var def_idx: int = main._get_default_spawn_idx(t)
		for si in range(sps.size()):
			var sp: Dictionary = sps[si]
			var scard := _create_spawn_hero_card(si, sp, si == def_idx)
			main.map_grid.add_child(scard)
			main.map_spawn_card_panels.append(scard)


func _create_spawn_hero_card(s_idx: int, sp: Dictionary, is_default: bool) -> PanelContainer:
	var card := PanelContainer.new()
	card.custom_minimum_size = Vector2(0, 256)
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_ASPHALT, 18, 12, 12, 12, 12))

	var btn := Button.new()
	btn.focus_mode = Control.FOCUS_ALL
	btn.flat = true
	btn.add_theme_stylebox_override("focus", RixofUI.focus_frame())
	btn.set_anchors_preset(Control.PRESET_FULL_RECT)
	btn.pressed.connect(func():
		if main.using_gamepad_hud or main._ui_scroll_accum < 14.0:
			_on_spawn_card_selected(s_idx)
	)
	card.add_child(btn)

	var vb := VBoxContainer.new()
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_theme_constant_override("separation", 10)
	card.add_child(vb)

	var img_wrap := PanelContainer.new()
	img_wrap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	img_wrap.clip_children = CanvasItem.CLIP_CHILDREN_AND_DRAW
	img_wrap.custom_minimum_size = Vector2(0, 166)
	img_wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	img_wrap.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_GRAPHITE, 14, 0, 0, 0, 0))
	vb.add_child(img_wrap)

	var tex_rect := TextureRect.new()
	tex_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	tex_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	tex_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tex_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	var prev_path := str(sp.get("preview", ""))
	if not prev_path.is_empty():
		var tex: Texture2D = main._load_texture(prev_path)
		if tex != null:
			tex_rect.texture = tex
	img_wrap.add_child(tex_rect)

	var overlay := MarginContainer.new()
	overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	overlay.add_theme_constant_override("margin_left", 10)
	overlay.add_theme_constant_override("margin_right", 10)
	overlay.add_theme_constant_override("margin_top", 10)
	overlay.add_theme_constant_override("margin_bottom", 10)
	img_wrap.add_child(overlay)

	var badge_row := HBoxContainer.new()
	badge_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	badge_row.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	badge_row.add_theme_constant_override("separation", 8)
	overlay.add_child(badge_row)

	# Default badge (top-left, toggled live when user sets a new default!)
	var def_pill := PanelContainer.new()
	def_pill.name = "DefaultBadge"
	def_pill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	def_pill.visible = is_default
	def_pill.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.88), 9, 10, 10, 4, 4))
	var def_lbl := Label.new()
	def_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	def_lbl.text = Loc.t("★ DEFAULT", "★ ПО УМОЛЧАНИЮ")
	def_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	def_lbl.add_theme_font_size_override("font_size", 11)
	def_lbl.add_theme_color_override("font_color", RixofUI.accent_text())
	def_pill.add_child(def_lbl)
	badge_row.add_child(def_pill)
	card.set_meta("default_badge", def_pill)

	var sp_flex := Control.new()
	sp_flex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sp_flex.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	badge_row.add_child(sp_flex)

	var sel_pill := PanelContainer.new()
	sel_pill.name = "SelectedBadge"
	sel_pill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sel_pill.visible = false
	sel_pill.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_ACCENT, 9, 10, 10, 4, 4))
	var sel_lbl := Label.new()
	sel_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sel_lbl.text = Loc.t("✓ SELECTED", "✓ ВЫБРАНО")
	sel_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	sel_lbl.add_theme_font_size_override("font_size", 11)
	sel_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_DARK)
	sel_pill.add_child(sel_lbl)
	badge_row.add_child(sel_pill)
	card.set_meta("selected_badge", sel_pill)

	var text_vb := VBoxContainer.new()
	text_vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	text_vb.add_theme_constant_override("separation", 3)
	vb.add_child(text_vb)

	var title_lbl := Label.new()
	title_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title_lbl.text = _spawn_display_name(sp)
	title_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	title_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	title_lbl.add_theme_font_size_override("font_size", 18)
	title_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	text_vb.add_child(title_lbl)

	var sub_lbl := Label.new()
	sub_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var d_txt := _spawn_display_desc(sp)
	if d_txt.is_empty():
		var p_arr: Array = sp.get("pos", [0.0, 0.0, 0.0])
		d_txt = "X:%d  Z:%d" % [int(round(float(p_arr[0]))), int(round(float(p_arr[2])))]
	sub_lbl.text = d_txt
	sub_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	sub_lbl.add_theme_font_size_override("font_size", 13)
	sub_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	text_vb.add_child(sub_lbl)

	return card


func _create_map_hero_card(idx: int, t: Dictionary) -> PanelContainer:
	var card := PanelContainer.new()
	card.custom_minimum_size = Vector2(0, 266)
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_ASPHALT, 18, 12, 12, 12, 12))

	var btn := Button.new()
	btn.focus_mode = Control.FOCUS_ALL
	btn.flat = true
	btn.add_theme_stylebox_override("focus", RixofUI.focus_frame())
	btn.set_anchors_preset(Control.PRESET_FULL_RECT)
	btn.pressed.connect(func():
		if main.using_gamepad_hud or main._ui_scroll_accum < 14.0:
			_on_map_card_selected(idx)
	)
	card.add_child(btn)

	var vb := VBoxContainer.new()
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_theme_constant_override("separation", 10)
	card.add_child(vb)

	# Large 16:9-feel rounded hero preview frame with floating badges
	var img_wrap := PanelContainer.new()
	img_wrap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	img_wrap.clip_children = CanvasItem.CLIP_CHILDREN_AND_DRAW
	img_wrap.custom_minimum_size = Vector2(0, 174)
	img_wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	img_wrap.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_GRAPHITE, 14, 0, 0, 0, 0))
	vb.add_child(img_wrap)

	var tex_rect := TextureRect.new()
	tex_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	tex_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	tex_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tex_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	var prev_path := str(t.get("preview", ""))
	if not prev_path.is_empty():
		var tex: Texture2D = main._load_texture(prev_path)
		if tex != null:
			tex_rect.texture = tex
	img_wrap.add_child(tex_rect)

	# Floating top badges inside preview
	var overlay := MarginContainer.new()
	overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	overlay.add_theme_constant_override("margin_left", 10)
	overlay.add_theme_constant_override("margin_right", 10)
	overlay.add_theme_constant_override("margin_top", 10)
	overlay.add_theme_constant_override("margin_bottom", 10)
	img_wrap.add_child(overlay)

	var badge_row := HBoxContainer.new()
	badge_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	badge_row.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	badge_row.add_theme_constant_override("separation", 8)
	overlay.add_child(badge_row)

	# Map size badge (top-left)
	var ws_arr: Array = t.get("world_size", [512, 1, 512])
	var sz_pill := PanelContainer.new()
	sz_pill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sz_pill.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.86), 9, 10, 10, 4, 4))
	var sz_lbl := Label.new()
	sz_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sz_lbl.text = "%d×%d %s" % [int(ws_arr[0]), int(ws_arr[2]), Loc.t("m", "м")]
	sz_lbl.add_theme_font_override("font", RixofUI.mono_bold_font())
	sz_lbl.add_theme_font_size_override("font_size", 12)
	sz_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	sz_pill.add_child(sz_lbl)
	badge_row.add_child(sz_pill)

	var sp_count := (t.get("spawn_points", []) as Array).size()
	if sp_count > 1:
		var sp_pill := PanelContainer.new()
		sp_pill.mouse_filter = Control.MOUSE_FILTER_IGNORE
		sp_pill.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.86), 9, 10, 10, 4, 4))
		var sp_lbl := Label.new()
		sp_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		sp_lbl.text = (
			"%d %s" % [sp_count, Loc.ru_plural(sp_count, "ТОЧКА", "ТОЧКИ", "ТОЧЕК")]
			if Loc.is_ru() else
			"%d SPAWNS" % sp_count
		)
		sp_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
		sp_lbl.add_theme_font_size_override("font_size", 11)
		sp_lbl.add_theme_color_override("font_color", RixofUI.accent_text())
		sp_pill.add_child(sp_lbl)
		badge_row.add_child(sp_pill)

	if bool(t.get("is_user_mod", false)):
		var mod_pill := PanelContainer.new()
		mod_pill.mouse_filter = Control.MOUSE_FILTER_IGNORE
		mod_pill.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.86), 9, 10, 10, 4, 4))
		var mod_lbl := Label.new()
		mod_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		mod_lbl.text = Loc.t("MOD", "МОД")
		mod_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
		mod_lbl.add_theme_font_size_override("font_size", 11)
		mod_lbl.add_theme_color_override("font_color", RixofUI.accent_text())
		mod_pill.add_child(mod_lbl)
		badge_row.add_child(mod_pill)

	var sp := Control.new()
	sp.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	badge_row.add_child(sp)

	# Selected checkmark badge (top-right, toggled in _refresh_selector_highlights)
	var sel_pill := PanelContainer.new()
	sel_pill.name = "SelectedBadge"
	sel_pill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sel_pill.visible = false
	sel_pill.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_ACCENT, 9, 10, 10, 4, 4))
	var sel_lbl := Label.new()
	sel_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sel_lbl.text = Loc.t("✓ SELECTED", "✓ ВЫБРАНО")
	sel_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	sel_lbl.add_theme_font_size_override("font_size", 11)
	sel_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_DARK)
	sel_pill.add_child(sel_lbl)
	badge_row.add_child(sel_pill)
	card.set_meta("selected_badge", sel_pill)

	# Large, unmistakable map title + crisp metadata row
	var text_vb := VBoxContainer.new()
	text_vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	text_vb.add_theme_constant_override("separation", 3)
	vb.add_child(text_vb)

	var title_lbl := Label.new()
	title_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title_lbl.text = _terrain_display_name(t)
	title_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	title_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	title_lbl.add_theme_font_size_override("font_size", 19)
	title_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	text_vb.add_child(title_lbl)

	var author_lbl := str(t.get("author", "Rixof"))
	if Loc.is_ru() and author_lbl == "Rixof Team":
		author_lbl = "Команда Rixof"
	var tags: PackedStringArray = PackedStringArray([author_lbl])
	if str(t.get("type", "")) == "proving_ground":
		tags.append(Loc.t("Test Track & Crash Barrier", "Полигон и краш-тест"))
	else:
		var obj_n := (t.get("objects", []) as Array).size()
		if obj_n > 0:
			tags.append(Loc.t("%d objects", "%d объектов") % obj_n)
		if t.get("mud", null) != null:
			tags.append(Loc.t("Mud & Off-road", "Грязь и бездорожье"))
		elif bool(t.get("has_water", false)):
			tags.append(Loc.t("Water", "Водоёмы"))

	var sub_lbl := Label.new()
	sub_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sub_lbl.text = "  ·  ".join(tags)
	sub_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	sub_lbl.add_theme_font_size_override("font_size", 13)
	sub_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	text_vb.add_child(sub_lbl)

	return card

func _rebuild_vehicle_grid() -> void:
	for c in main.vehicle_grid.get_children():
		main.vehicle_grid.remove_child(c)
		c.queue_free()
	main.vehicle_card_panels.clear()

	if main.VEHICLE_CATALOG.is_empty():
		return

	if main.garage_category_filter == "saved":
		_rebuild_saved_grid()
		return
	if not main.garage_showing_configs:
		# BeamNG Step 1: Select Vehicle / Trailer / Prop Model (filtered by category tab!)
		main.vehicle_heading.text = Loc.t("VEHICLES  •  SELECT MODEL", "ТРАНСПОРТ  •  ВЫБОР МОДЕЛИ")
		main.btn_vehicle_back.text = Loc.t("CLOSE", "ЗАКРЫТЬ")
		main.specs_panel.visible = false
		if main.garage_filter_bar != null:
			main.garage_filter_bar.visible = true
		main.vehicle_grid.columns = 2
		main.garage_visible_vehicle_indices.clear()
		if main.garage_category_filter == "prop":
			_add_snowman_card()
		var mp_block_zip := main._is_mp_local_zip_blocked()
		var modhub_lookup := main._build_modhub_lookup() if mp_block_zip else {}
		for i in range(main.VEHICLE_CATALOG.size()):
			var fam: Dictionary = main.VEHICLE_CATALOG[i]
			var fcat := str(fam.get("category", "vehicle"))
			if main.garage_category_filter != "all" and fcat != main.garage_category_filter:
				continue
			main.garage_visible_vehicle_indices.append(i)
			var is_blocked := mp_block_zip and main._is_vehicle_family_local_zip(fam, modhub_lookup)
			var cfgs: Array = fam.get("configs", [])
			var dts: Array = []
			for cfg in cfgs:
				var dt := str(cfg.get("drivetrain", ""))
				if not dt.is_empty() and not dts.has(dt):
					dts.append(dt)
			var dt_joined := "/".join(dts) if not dts.is_empty() else "2WD"
			var sub := Loc.rf("Локальный ZIP  •  Недоступно в комнате") if is_blocked else (
				("%d КОНФИГ.  •  %s" % [cfgs.size(), dt_joined]) if Loc.is_ru()
				else ("%d CONFIG%s  •  %s" % [cfgs.size(), "S" if cfgs.size() != 1 else "", dt_joined])
			)
			var card := _create_preview_card(
				str(fam.get("label", "Vehicle")),
				sub,
				str(fam.get("preview", "")),
				Vector2(360, 200),
				136,
				func(): _on_vehicle_model_clicked(i),
				is_blocked,
				Loc.rf("ZIP ЗАПРЕЩЁН В КОМНАТЕ") if is_blocked else "",
				Loc.t("BETA", "БЕТА") if bool(fam.get("beta", false)) else ""
			)
			main.vehicle_grid.add_child(card)
			main.vehicle_card_panels.append(card)
		if main.garage_category_filter == "all":
			_add_snowman_card()
	elif main.garage_snowmen:
		_rebuild_snowman_grid()
	else:
		# BeamNG Step 2: Select Configuration + Live Specs Inspector
		main.pending_vehicle_idx = clampi(main.pending_vehicle_idx, 0, main.VEHICLE_CATALOG.size() - 1)
		var fam: Dictionary = main.VEHICLE_CATALOG[main.pending_vehicle_idx]
		var cfgs: Array = fam.get("configs", [])
		main.pending_config_idx = clampi(main.pending_config_idx, 0, max(0, cfgs.size() - 1))
		main.vehicle_heading.text = Loc.t("%s  •  %d CONFIGS", "%s  •  %d КОНФИГ.") % [str(fam.get("label", "VEHICLE")).to_upper(), cfgs.size()]
		main.btn_vehicle_back.text = Loc.t("MODELS", "МОДЕЛИ")
		main.specs_panel.visible = true
		if main.garage_filter_bar != null:
			main.garage_filter_bar.visible = false
		main.vehicle_grid.columns = 2
		main.garage_config_cards.clear()
		for ci in range(cfgs.size()):
			var v: Dictionary = cfgs[ci]
			var dt_v: String = str(v.get("drivetrain", "2WD"))
			var is_non_eng: bool = (dt_v == "TRAILER" or dt_v == "PROP")
			var dt_disp: String = ("ПРИЦЕП" if dt_v == "TRAILER" else ("ОБЪЕКТ" if dt_v == "PROP" else dt_v)) if Loc.is_ru() else dt_v
			var cfg_sub: String = (
				Loc.t("%s  |  %d kg", "%s  |  %d кг") % [dt_disp, int(v.get("approx_mass_kg", 500))]
			) if is_non_eng else (
				Loc.t("%s  |  %.0f Nm  |  %d-Spd", "%s  |  %.0f Н·м  |  %d-ст.") % [
					dt_disp,
					float(v.get("torque_nm", 200.0)),
					int(v.get("gears", 5)),
				]
			)
			# RoR section configs (e.g. "komatsu_Clean" / "komatsu_Dirty"): one sub-option card per variant
			var secs: PackedStringArray = main._get_section_configs(v)
			var variants: Array = [""]
			if secs.size() > 1:
				variants = Array(secs)
			for sec in variants:
				var sec_name := str(sec)
				var card_sub := cfg_sub
				if not sec_name.is_empty():
					card_sub = Loc.t("Variant: %s", "Вариант: %s") % section_display_name(sec_name) + "  |  " + cfg_sub
				var card := _create_preview_card(
					str(v.get("label", "Config")),
					card_sub,
					str(v.get("preview", "")),
					Vector2(230, 166),
					104,
					func(): _on_vehicle_config_selected(ci, sec_name),
					false,
					"",
					Loc.t("BETA", "БЕТА") if bool(v.get("beta", false)) else ""
				)
				card.set_meta("section_config", sec_name)
				main.vehicle_grid.add_child(card)
				main.vehicle_card_panels.append(card)
				main.garage_config_cards.append({"c_idx": ci, "section": sec_name})

func _create_preview_card(title: String, subtitle: String, preview_path: String, min_sz: Vector2, thumb_h: int, on_click: Callable, is_disabled: bool = false, disabled_badge: String = "", status_badge: String = "") -> PanelContainer:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.custom_minimum_size = min_sz
	card.mouse_filter = Control.MOUSE_FILTER_PASS
	card.set_meta("mp_disabled", is_disabled)

	var vbox := VBoxContainer.new()
	vbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vbox.add_theme_constant_override("separation", 5)
	card.add_child(vbox)

	var thumb_clip := PanelContainer.new()
	thumb_clip.custom_minimum_size = Vector2(0, thumb_h)
	thumb_clip.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	thumb_clip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	thumb_clip.clip_children = CanvasItem.CLIP_CHILDREN_AND_DRAW
	thumb_clip.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_GRAPHITE, 10, 0, 0, 0, 0))
	vbox.add_child(thumb_clip)

	var tex_rect := TextureRect.new()
	tex_rect.custom_minimum_size = Vector2(0, thumb_h)
	tex_rect.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tex_rect.size_flags_vertical = Control.SIZE_EXPAND_FILL
	tex_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tex_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	tex_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var tex := main._load_texture(preview_path)
	if tex != null:
		tex_rect.texture = tex
	else:
		var ph := ColorRect.new()
		ph.color = RixofUI.COL_GRAPHITE
		ph.set_anchors_preset(Control.PRESET_FULL_RECT)
		ph.mouse_filter = Control.MOUSE_FILTER_IGNORE
		tex_rect.add_child(ph)
	if is_disabled:
		tex_rect.modulate = Color(0.42, 0.44, 0.47, 0.58)
		var dim := ColorRect.new()
		dim.color = Color(0.06, 0.07, 0.09, 0.52)
		dim.set_anchors_preset(Control.PRESET_FULL_RECT)
		dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
		tex_rect.add_child(dim)
		if not disabled_badge.is_empty():
			var badge_wrap := CenterContainer.new()
			badge_wrap.set_anchors_preset(Control.PRESET_FULL_RECT)
			badge_wrap.mouse_filter = Control.MOUSE_FILTER_IGNORE
			var badge_panel := PanelContainer.new()
			badge_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
			RixofUI.style_panel(badge_panel, RixofUI.graphite(0.92), 10, 10, 4)
			var badge_lbl := Label.new()
			badge_lbl.text = disabled_badge
			badge_lbl.add_theme_font_size_override("font_size", 11)
			badge_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
			badge_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
			badge_panel.add_child(badge_lbl)
			badge_wrap.add_child(badge_panel)
			tex_rect.add_child(badge_wrap)
	thumb_clip.add_child(tex_rect)

	if not status_badge.is_empty() and not is_disabled:
		var st_overlay := MarginContainer.new()
		st_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
		st_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
		st_overlay.add_theme_constant_override("margin_left", 8)
		st_overlay.add_theme_constant_override("margin_right", 8)
		st_overlay.add_theme_constant_override("margin_top", 8)
		st_overlay.add_theme_constant_override("margin_bottom", 8)
		thumb_clip.add_child(st_overlay)

		var st_row := HBoxContainer.new()
		st_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
		st_row.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
		st_row.alignment = BoxContainer.ALIGNMENT_END
		st_overlay.add_child(st_row)

		var st_pill := PanelContainer.new()
		st_pill.name = "StatusBadge"
		st_pill.mouse_filter = Control.MOUSE_FILTER_IGNORE
		st_pill.add_theme_stylebox_override("panel", RixofUI.box(Color(0.96, 0.57, 0.08, 0.96), 8, 9, 9, 3, 3))
		var st_lbl := Label.new()
		st_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		st_lbl.text = status_badge
		st_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
		st_lbl.add_theme_font_size_override("font_size", 11)
		st_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_DARK)
		st_pill.add_child(st_lbl)
		st_row.add_child(st_pill)

	var lbl_title := Label.new()
	lbl_title.text = title
	lbl_title.custom_minimum_size = Vector2(10, 0)
	lbl_title.clip_text = true
	lbl_title.add_theme_font_size_override("font_size", 14)
	lbl_title.add_theme_color_override("font_color", Color(0.46, 0.49, 0.54, 0.85) if is_disabled else Color(0.96, 0.98, 1.0))
	lbl_title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	lbl_title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vbox.add_child(lbl_title)

	var lbl_sub := Label.new()
	lbl_sub.text = subtitle
	lbl_sub.custom_minimum_size = Vector2(10, 0)
	lbl_sub.clip_text = true
	lbl_sub.add_theme_font_size_override("font_size", 11)
	lbl_sub.add_theme_color_override("font_color", Color(0.38, 0.41, 0.46, 0.80) if is_disabled else Color(0.65, 0.72, 0.80))
	lbl_sub.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	lbl_sub.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vbox.add_child(lbl_sub)

	var click_btn := Button.new()
	click_btn.name = "CardClickBtn"
	click_btn.flat = true
	click_btn.add_theme_stylebox_override("focus", RixofUI.focus_frame())
	click_btn.disabled = is_disabled
	click_btn.mouse_filter = Control.MOUSE_FILTER_IGNORE if is_disabled else Control.MOUSE_FILTER_PASS
	click_btn.set_anchors_preset(Control.PRESET_FULL_RECT)
	click_btn.focus_mode = Control.FOCUS_NONE if is_disabled else Control.FOCUS_ALL
	if not is_disabled:
		click_btn.pressed.connect(func():
			if main.using_gamepad_hud or main._ui_scroll_accum < 14.0:
				on_click.call()
		)
	card.add_child(click_btn)
	return card

func _add_spec_row(key_text: String, val_text: String) -> void:
	var row := HBoxContainer.new()
	var k := Label.new()
	k.text = key_text
	k.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	k.add_theme_font_size_override("font_size", 12)
	k.add_theme_color_override("font_color", Color(0.60, 0.67, 0.76))
	var v := Label.new()
	v.text = val_text
	v.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	v.add_theme_font_size_override("font_size", 12)
	v.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0))
	row.add_child(k)
	row.add_child(v)
	main.specs_list.add_child(row)

func _refresh_vehicle_specs_panel() -> void:
	if main.VEHICLE_CATALOG.is_empty():
		return
	var v_cnt := main.player_vehicle_count()
	var in_mp_room := (main.mp_client != null and main.mp_client.in_room)
	var cur_blocked := main._is_vehicle_blocked_in_current_room(main.pending_vehicle_idx)
	main.vehicle_slot_count_label.text = Loc.t("ACTIVE VEHICLES: %d / %d", "АКТИВНЫЙ ТРАНСПОРТ: %d / %d") % [v_cnt, Main.MAX_VEHICLES]
	main.btn_vehicle_spawn_new.text = Loc.rf("1 АВТО В MP") if in_mp_room else (Loc.t("SPAWN NEW (%d/%d)", "ДОБАВИТЬ (%d/%d)") % [v_cnt, Main.MAX_VEHICLES])
	main.btn_vehicle_spawn_new.disabled = (v_cnt >= Main.MAX_VEHICLES) or in_mp_room or cur_blocked
	main.btn_vehicle_replace.text = Loc.rf("ZIP ЗАПРЕЩЁН") if cur_blocked else Loc.t("REPLACE", "ЗАМЕНИТЬ")
	main.btn_vehicle_replace.disabled = cur_blocked

	if main.garage_category_filter == "saved":
		_refresh_saved_details()
		return
	if not main.garage_showing_configs:
		return
	if main.garage_snowmen:
		_refresh_snowman_details()
		return

	var v := main._get_config_entry(main.pending_vehicle_idx, main.pending_config_idx)
	if v.is_empty():
		return
	main.specs_title.text = str(v.get("label", "Vehicle"))
	main.specs_preview.texture = main._load_texture(str(v.get("preview", "")))

	for c in main.specs_list.get_children():
		c.queue_free()

	if bool(v.get("beta", false)):
		var beta_box := PanelContainer.new()
		beta_box.name = "BetaNotice"
		beta_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
		beta_box.add_theme_stylebox_override("panel", RixofUI.box(Color(0.24, 0.16, 0.07, 1.0), 10, 10, 10, 7, 7))
		var beta_vb := VBoxContainer.new()
		beta_vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
		beta_vb.add_theme_constant_override("separation", 3)
		beta_box.add_child(beta_vb)
		var beta_hdr := Label.new()
		beta_hdr.mouse_filter = Control.MOUSE_FILTER_IGNORE
		beta_hdr.text = Loc.t("BETA MODEL", "БЕТА-МОДЕЛЬ")
		beta_hdr.add_theme_font_override("font", RixofUI.ui_bold_font())
		beta_hdr.add_theme_font_size_override("font_size", 12)
		beta_hdr.add_theme_color_override("font_color", Color(1.0, 0.68, 0.22, 1.0))
		beta_vb.add_child(beta_hdr)
		var beta_desc_txt := (
			str(v.get("beta_note_ru", "")).strip_edges()
			if Loc.is_ru() else
			str(v.get("beta_note", "")).strip_edges()
		)
		if beta_desc_txt.is_empty():
			beta_desc_txt = Loc.t(
				"Actively being refined — damage physics may be unstable.",
				"Активно дорабатывается — повреждения могут вести себя нестабильно."
			)
		var beta_desc := Label.new()
		beta_desc.mouse_filter = Control.MOUSE_FILTER_IGNORE
		beta_desc.text = beta_desc_txt
		beta_desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		beta_desc.add_theme_font_size_override("font_size", 11)
		beta_desc.add_theme_color_override("font_color", Color(0.92, 0.86, 0.76, 0.95))
		beta_vb.add_child(beta_desc)
		main.specs_list.add_child(beta_box)

	var dt_spec: String = str(v.get("drivetrain", "2WD"))
	var is_non_eng_spec: bool = (dt_spec == "TRAILER" or dt_spec == "PROP" or dt_spec == "FREEWHEEL")
	var dt_val_lbl: String = ("ПРИЦЕП" if dt_spec == "TRAILER" else ("ОБЪЕКТ" if dt_spec == "PROP" else ("БЕЗ ПРИВОДА" if dt_spec == "FREEWHEEL" else dt_spec))) if Loc.is_ru() else dt_spec
	_add_spec_row(
		Loc.t("TYPE", "ТИП") if is_non_eng_spec else Loc.t("DRIVETRAIN", "ПРИВОД"),
		dt_val_lbl
	)
	if not is_non_eng_spec:
		var eng_name := str(v.get("engine_type", "Gasoline"))
		if Loc.is_ru():
			var eng_ru := str(v.get("engine_type_ru", "")).strip_edges()
			if not eng_ru.is_empty():
				eng_name = eng_ru
			elif eng_name == "Electric":
				eng_name = "Электро"
			elif eng_name == "Diesel":
				eng_name = "Дизель"
			elif eng_name == "Gasoline":
				eng_name = "Бензин"
		_add_spec_row(
			Loc.t("ENGINE", "ДВИГАТЕЛЬ"),
			Loc.t("%s  |  %.0f Nm", "%s  |  %.0f Н·м") % [eng_name, float(v.get("torque_nm", 0.0))]
		)
		_add_spec_row(
			Loc.t("RPM RANGE", "ОБОРОТЫ"),
			Loc.t("%d - %d RPM", "%d - %d об/мин") % [int(v.get("idle_rpm", 800)), int(v.get("max_rpm", 5500))]
		)
		_add_spec_row(
			Loc.t("TRANSMISSION", "КПП"),
			Loc.t("%d-Speed Auto / Manual", "%d-ст. Автомат / Механика") % int(v.get("gears", 5))
		)
		_add_spec_row(
			Loc.t("TOP SPEED (EST.)", "МАКС. СКОРОСТЬ"),
			Loc.t("~%d km/h", "~%d км/ч") % int(v.get("est_top_speed_kmh", 180))
		)
	elif dt_spec == "TRAILER":
		_add_spec_row(Loc.t("COUPLING", "СЦЕПКА"), Loc.t("5th Wheel / Drawbar / Road-Train", "Седло / Дышло / Автопоезд"))
	else:
		_add_spec_row(Loc.t("PHYSICS", "ФИЗИКА"), Loc.t("Deformable Soft-Body Prop", "Деформируемый объект"))
	_add_spec_row(Loc.t("WEIGHT", "МАССА"), Loc.t("%d kg", "%d кг") % int(v.get("approx_mass_kg", 1000)))
	var cmd_cnt := int(v.get("command_count", 0))
	if cmd_cnt > 0:
		_add_spec_row(Loc.t("COMMANDS", "КОМАНДЫ"), Loc.t("%d Interactive Controls", "%d интеракт. элементов") % cmd_cnt)
	var struct_str := ("FlexBody" if bool(v.get("has_flexbodies", false)) else Loc.t("Node-Beam", "Узлы-балки"))
	if int(v.get("node_count", 0)) > 0:
		struct_str += Loc.t(" (%d n / %d b)", " (%d узл. / %d бал.)") % [int(v.get("node_count", 0)), int(v.get("beam_count", 0))]
	_add_spec_row(Loc.t("STRUCTURE", "СТРУКТУРА"), struct_str)
	var eff_sec := main._effective_section_config(v)
	if not eff_sec.is_empty():
		_add_spec_row(Loc.t("VARIANT", "ВАРИАНТ"), section_display_name(eff_sec))
	_add_compat_card(v)

## RoR section-config id -> readable sub-option name ("komatsu_Dirty" -> "komatsu Dirty").
static func section_display_name(sec: String) -> String:
	return sec.replace("_", " ").strip_edges()

## Compact compatibility card in the garage specs panel (imported mods only; built-in vehicles are curated).
func _add_compat_card(v: Dictionary) -> void:
	var rep: Dictionary = main._get_entry_compat(v)
	if rep.is_empty():
		return
	var sep := HSeparator.new()
	sep.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main.specs_list.add_child(sep)
	var title := str(v.get("label", ""))
	var card: Control = Main.COMPAT_REPORT_SCRIPT.build_card(rep, func(): main.open_compat_report(rep, title, true), true, "")
	main.specs_list.add_child(card)

func _refresh_selector_highlights() -> void:
	if not main.map_showing_spawns:
		for i in range(main.map_card_panels.size()):
			var sel := (i == main.pending_terrain_idx)
			var mcard: PanelContainer = main.map_card_panels[i]
			mcard.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_ASPHALT_HOVER if sel else RixofUI.COL_ASPHALT, 18, 12, 12, 12, 12))
			var sbadge: PanelContainer = mcard.get_meta("selected_badge", null)
			if sbadge != null:
				sbadge.visible = sel
				sbadge.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_ACCENT, 9, 10, 10, 4, 4))
		if not main.TERRAIN_CATALOG.is_empty():
			var t: Dictionary = main.TERRAIN_CATALOG[clampi(main.pending_terrain_idx, 0, main.TERRAIN_CATALOG.size() - 1)]
			main.map_selected_info.text = "%s — %s" % [_terrain_display_name(t), _terrain_display_desc(t)]
		if main.btn_map_load != null:
			main.btn_map_load.text = Loc.t("LOAD & DRIVE", "ЗАГРУЗИТЬ И ЕХАТЬ")
	else:
		if not main.TERRAIN_CATALOG.is_empty():
			var t: Dictionary = main.TERRAIN_CATALOG[clampi(main.pending_terrain_idx, 0, main.TERRAIN_CATALOG.size() - 1)]
			var sps: Array = t.get("spawn_points", [])
			var def_idx: int = main._get_default_spawn_idx(t)
			main.pending_spawn_idx = clampi(main.pending_spawn_idx, 0, max(0, sps.size() - 1))
			for i in range(main.map_spawn_card_panels.size()):
				var sel := (i == main.pending_spawn_idx)
				var scard: PanelContainer = main.map_spawn_card_panels[i]
				scard.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_ASPHALT_HOVER if sel else RixofUI.COL_ASPHALT, 18, 12, 12, 12, 12))
				RixofUI.set_left_indicator(scard, sel, RixofUI.COL_ACCENT, 4.0)
				var sbadge: PanelContainer = scard.get_meta("selected_badge", null)
				if sbadge != null:
					sbadge.visible = sel
					sbadge.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_ACCENT, 9, 10, 10, 4, 4))
				var dbadge: PanelContainer = scard.get_meta("default_badge", null)
				if dbadge != null:
					dbadge.visible = (i == def_idx)
			if not sps.is_empty():
				var cur_sp: Dictionary = sps[main.pending_spawn_idx]
				var sp_n := _spawn_display_name(cur_sp)
				var sp_d := _spawn_display_desc(cur_sp)
				main.map_selected_info.text = ("%s — %s" % [sp_n, sp_d]) if not sp_d.is_empty() else sp_n
			if main.btn_map_set_default != null:
				var is_already_def := (main.pending_spawn_idx == def_idx)
				main.btn_map_set_default.visible = sps.size() > 1
				main.btn_map_set_default.disabled = is_already_def
				main.btn_map_set_default.text = (
					Loc.t("★ DEFAULT", "★ ПО УМОЛЧАНИЮ")
					if is_already_def else
					Loc.t("☆ SET DEFAULT", "☆ ПО УМОЛЧАНИЮ")
				)
			if main.btn_map_load != null:
				var same_loaded := (main.pending_terrain_idx == main.loaded_terrain_idx) and (main.sim_node != null and main.sim_node.get_vehicle_count() > 0)
				main.btn_map_load.text = Loc.t("SPAWN HERE", "ПОЯВИТЬСЯ ЗДЕСЬ") if same_loaded else Loc.t("LOAD & DRIVE", "ЗАГРУЗИТЬ И ЕХАТЬ")

	for i in range(main.vehicle_card_panels.size()):
		var card: PanelContainer = main.vehicle_card_panels[i]
		if bool(card.get_meta("mp_disabled", false)):
			card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.72), 16, 12, 12, 10, 10))
			RixofUI.set_left_indicator(card, false)
			continue
		var sel := false
		if main.garage_category_filter == "saved":
			sel = str(card.get_meta("save_id", "")) == main.pending_save_id and not main.pending_save_id.is_empty()
		elif main.garage_showing_configs and main.garage_snowmen:
			sel = i == main.pending_snowman
		elif main.garage_showing_configs:
			if i < main.garage_config_cards.size():
				var gc: Dictionary = main.garage_config_cards[i]
				sel = int(gc["c_idx"]) == main.pending_config_idx
				if sel and not str(gc["section"]).is_empty():
					sel = str(gc["section"]) == main._effective_section_config(main._get_config_entry(main.pending_vehicle_idx, main.pending_config_idx))
			else:
				sel = (i == main.pending_config_idx)
		elif i < main.garage_visible_vehicle_indices.size():
			sel = (int(main.garage_visible_vehicle_indices[i]) == main.pending_vehicle_idx)
		card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_ASPHALT_HOVER if sel else RixofUI.COL_ASPHALT, 16, 12, 12, 10, 10))
		RixofUI.set_left_indicator(card, sel, RixofUI.COL_ACCENT, 4.0)
	_refresh_vehicle_specs_panel()

func _set_garage_category(cat: String) -> void:
	main.garage_category_filter = cat
	main.garage_showing_configs = false
	for k in main.garage_filter_btns.keys():
		var b: Button = main.garage_filter_btns[k]
		RixofUI.style_pill_tab(b, str(k) == cat, 12, 14, 7)
	_rebuild_vehicle_grid()
	_refresh_selector_highlights()

func reload_catalogs_live() -> void:
	var prev_loaded_id := ""
	if main.loaded_terrain_idx >= 0 and main.loaded_terrain_idx < main.TERRAIN_CATALOG.size():
		prev_loaded_id = str(main.TERRAIN_CATALOG[main.loaded_terrain_idx].get("id", ""))
	var prev_sel_id := ""
	if main.selected_terrain_idx >= 0 and main.selected_terrain_idx < main.TERRAIN_CATALOG.size():
		prev_sel_id = str(main.TERRAIN_CATALOG[main.selected_terrain_idx].get("id", ""))
	_discover_catalogs()
	if not prev_loaded_id.is_empty():
		var found_l := -1
		for i in range(main.TERRAIN_CATALOG.size()):
			if str(main.TERRAIN_CATALOG[i].get("id", "")) == prev_loaded_id:
				found_l = i
				break
		main.loaded_terrain_idx = found_l if found_l >= 0 else 0
	if not prev_sel_id.is_empty():
		var found_s := -1
		for i in range(main.TERRAIN_CATALOG.size()):
			if str(main.TERRAIN_CATALOG[i].get("id", "")) == prev_sel_id:
				found_s = i
				break
		main.selected_terrain_idx = found_s if found_s >= 0 else 0
	main.selected_terrain_idx = clampi(main.selected_terrain_idx, 0, max(0, main.TERRAIN_CATALOG.size() - 1))
	main.pending_terrain_idx = clampi(main.pending_terrain_idx, 0, max(0, main.TERRAIN_CATALOG.size() - 1))
	_build_selector_cards()
	_refresh_mods_ui()
	if main.mp_ui != null:
		main.mp_ui.set_terrains(main.TERRAIN_CATALOG)

func _build_garage_filters_and_mods_ui() -> void:
	var accent := Color(0.92, 0.40, 0.12, 0.96)
	var accent_h := Color(1.0, 0.49, 0.19, 1.0)
	var neutral := Color(0.16, 0.19, 0.25, 0.92)
	var neutral_h := Color(0.23, 0.28, 0.36, 0.98)

	# 1. Category filter tabs in Garage Step 1 (ALL | VEHICLES | TRAILERS | PROPS)
	var veh_vbox := main.vehicle_selector_panel.get_node_or_null("VBox") as VBoxContainer
	if veh_vbox != null:
		main.garage_filter_bar = HBoxContainer.new()
		main.garage_filter_bar.name = "CategoryFilterBar"
		main.garage_filter_bar.add_theme_constant_override("separation", 10)
		veh_vbox.add_child(main.garage_filter_bar)
		veh_vbox.move_child(main.garage_filter_bar, 1)
		for pair in [["all", "ALL"], ["vehicle", "CARS"], ["trailer", "TRAILERS"], ["prop", "PROPS"], ["saved", "MY BUILDS"]]:
			var cid: String = pair[0]
			var clbl: String = pair[1]
			var fb := Button.new()
			fb.text = clbl
			fb.custom_minimum_size = Vector2(116, 42)
			fb.add_theme_font_size_override("font_size", 14)
			fb.pressed.connect(func(): _set_garage_category(cid))
			main.garage_filter_bar.add_child(fb)
			main.garage_filter_btns[cid] = fb
		_set_garage_category("all")

	# 2. MODS button on Main Menu — frameless industrial sidebar item matching Garage & Settings!
	var menu_vbox := main.main_menu_panel.get_node_or_null("VBox") as VBoxContainer
	if menu_vbox != null:
		main.btn_menu_mods = Button.new()
		main.btn_menu_mods.name = "BtnMods"
		main.btn_menu_mods.text = "MODS"
		main.btn_menu_mods.custom_minimum_size = Vector2(0, 52)
		main.btn_menu_mods.add_theme_font_size_override("font_size", 18)
		RixofUI.style_sidebar_item(main.btn_menu_mods, false)
		main.btn_menu_mods.pressed.connect(func():
			main.return_state = Main.AppState.MENU
			_refresh_mods_ui()
			main._set_app_state(Main.AppState.MODS)
		)
		menu_vbox.add_child(main.btn_menu_mods)
		var gar_idx := main.btn_menu_garage.get_index()
		menu_vbox.move_child(main.btn_menu_mods, gar_idx + 1)

	# 3. Native Rixof MOD HUB (Catalog, Installed, Updates, Manual ZIP Import — no Dev Mode required!)
	main.mod_hub_client = Main.MOD_HUB_CLIENT_SCRIPT.new()
	main.mod_hub_client.name = "ModHubClient"
	main.mod_hub_client.set_base_url(main.modhub_api_url)
	main.add_child(main.mod_hub_client)

	main.mod_download_manager = Main.MOD_DL_MGR_SCRIPT.new()
	main.mod_download_manager.name = "ModDownloadManager"
	main.mod_download_manager.client = main.mod_hub_client
	main.mod_download_manager.sim_node = main.sim_node
	main.mod_download_manager.on_mod_installed_cb = func(res: Dictionary):
		var is_map := str(res.get("category", "")).to_lower() == "map"
		if bool(res.get("needs_preview", false)):
			var mdir: String = str(res.get("dir", ""))
			var mid: String = str(res.get("id", ""))
			var hurl: String = str(res.get("hub_cover_url", ""))
			if not mdir.is_empty():
				if not hurl.is_empty() and main.mod_hub_client != null and DisplayServer.get_name() != "headless":
					main.mod_hub_client.fetch_image_async(hurl, func(tex: Texture2D):
						if tex != null and tex.get_image() != null and not tex.get_image().is_empty():
							var himg := tex.get_image().duplicate()
							himg.save_png(mdir.path_join("hub_cover.png"))
							main._save_mod_preview_image(himg, mdir, mid)
							reload_catalogs_live()
						elif not is_map:
							main.generate_missing_mod_previews(mdir, mid)
					)
				elif not is_map:
					main.generate_missing_mod_previews(mdir, mid)
		reload_catalogs_live()
		if bool(res.get("quiet", false)):
			return
		main._show_import_compat_summary(res)
		if bool(res.get("is_local_zip", false)):
			var done_msg := (
				Loc.rf("Карта «%s» установлена!") % str(res.get("name", ""))
				if is_map else
				Loc.rf("Мод «%s» установлен!") % str(res.get("name", ""))
			)
			if main.mod_hub_ui != null:
				main.mod_hub_ui.set_import_progress(100.0, done_msg, false)
			main._show_hud_toast(done_msg)
	main.mod_download_manager.local_import_progress.connect(func(_tid: String, pct: float, txt: String):
		if main.mod_hub_ui != null:
			main.mod_hub_ui.set_import_progress(pct, txt, false)
	)
	main.mod_download_manager.mod_failed.connect(func(hid: String, err_msg: String):
		if hid.begins_with("local_zip_"):
			var fail_txt := Loc.rf("ОШИБКА: ") + err_msg
			if main.mod_hub_ui != null:
				main.mod_hub_ui.set_import_progress(0.0, fail_txt, true)
			main._show_hud_toast(fail_txt)
	)
	main.add_child(main.mod_download_manager)

	main.mod_hub_ui = Main.MOD_HUB_UI_SCRIPT.new()
	main.mod_hub_ui.setup(main.mod_hub_client, main.mod_download_manager, func() -> float: return main._ui_scroll_accum)
	main.mod_hub_ui.back_requested.connect(func(): main._set_app_state(main.return_state))
	main.mod_hub_ui.manual_import_requested.connect(main.start_background_zip_import)
	main.mod_hub_ui.delete_mod_requested.connect(main.delete_installed_mod_safely)
	main.mod_hub_ui.open_downloads_requested.connect(func(): main.mod_download_manager.toggle_drawer())
	main.mod_hub_ui.developer_mode_toggled.connect(main.set_developer_mode)
	main.mod_hub_ui.set_developer_mode(main.developer_mode)
	main.ui_layer.add_child(main.mod_hub_ui)

	# Mount global floating downloads indicator & drawer above all UI panels
	main.mod_download_manager.build_global_ui(main.ui_layer)

	# Keep existing field bindings so universal touch scrolling & scripts stay seamless
	main.mods_panel = main.mod_hub_ui
	main.mods_scroll = main.mod_hub_ui.main_scroll
	main.mods_dev_popup = main.mod_hub_ui.dev_popup
	main.btn_mods_dev_toggle = main.mod_hub_ui.btn_dev_toggle
	main.btn_mods_import_zip = main.mod_hub_ui.btn_import_zip
	main.mods_progress_box = main.mod_hub_ui.import_progress_box
	main.mods_progress_bar = main.mod_hub_ui.import_progress_bar
	main.mods_status_label = main.mod_hub_ui.import_status_lbl

	main._mod_importer = Main.MOD_IMPORTER_SCRIPT.new()
	main._mod_importer.progress_changed.connect(func(pct: float, txt: String):
		if main.mod_hub_ui != null:
			main.mod_hub_ui.set_import_progress(pct, txt, false)
	)
	_refresh_mods_ui()

func _refresh_mods_ui() -> void:
	if main.mod_hub_ui != null:
		main.mod_hub_ui.refresh_installed_view()

func _attach_beta_badge(btn: Button, badge_text: String = "BETA", right_margin: float = 12.0) -> void:
	if btn == null:
		return
	var pill := PanelContainer.new()
	pill.name = "BetaBadge"
	pill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	pill.set_anchors_preset(Control.PRESET_CENTER_RIGHT)
	pill.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	pill.grow_vertical = Control.GROW_DIRECTION_BOTH
	pill.offset_right = -right_margin
	pill.offset_left = -(right_margin + 44.0)
	pill.offset_top = -10.0
	pill.offset_bottom = 10.0
	# Compact rounded accent badge cleanly aligned inside button
	pill.add_theme_stylebox_override("panel", RixofUI.box(Color(RixofUI.COL_ACCENT.r, RixofUI.COL_ACCENT.g, RixofUI.COL_ACCENT.b, 0.22), 6, 7, 7, 1, 1))
	var lbl := Label.new()
	lbl.text = badge_text
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lbl.add_theme_font_size_override("font_size", 10)
	lbl.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
	RixofUI.apply_mono(lbl, true)
	pill.add_child(lbl)
	btn.add_child(pill)

func _build_about_ui() -> void:
	main.about_ui = Main.ABOUT_UI_SCRIPT.new()
	main.about_ui.back_requested.connect(func(): main._set_app_state(Main.AppState.MENU))
	main.ui_layer.add_child(main.about_ui)
	var menu_vbox := main.main_menu_panel.get_node_or_null("VBox") as VBoxContainer
	if menu_vbox != null:
		main.btn_menu_about = Button.new()
		main.btn_menu_about.name = "BtnAbout"
		main.btn_menu_about.text = "ABOUT"
		main.btn_menu_about.custom_minimum_size = Vector2(0, 52)
		main.btn_menu_about.add_theme_font_size_override("font_size", 18)
		RixofUI.style_sidebar_item(main.btn_menu_about, false)
		main.btn_menu_about.pressed.connect(func(): main._set_app_state(Main.AppState.ABOUT))
		menu_vbox.add_child(main.btn_menu_about)
		var exit_btn := menu_vbox.get_node_or_null("BtnExit")
		if exit_btn != null:
			menu_vbox.move_child(main.btn_menu_about, exit_btn.get_index())

# ------------------------------------------------------------------ MY BUILDS (garage saves)

func _rebuild_saved_grid() -> void:
	var gs = main.garage_saves
	main.vehicle_heading.text = Loc.t("MY BUILDS  |  %d", "МОИ СБОРКИ  |  %d") % gs.saves.size()
	main.btn_vehicle_back.text = Loc.t("CLOSE", "ЗАКРЫТЬ")
	if main.garage_filter_bar != null:
		main.garage_filter_bar.visible = true
	main.vehicle_grid.columns = 2
	main.specs_panel.visible = true
	if gs.get_save(main.pending_save_id).is_empty():
		main.pending_save_id = str(gs.saves[0]["id"]) if not gs.saves.is_empty() else ""
	# First card: save the car you are driving right now.
	if main.sim_node != null and main.sim_node.get_vehicle_count() > 0:
		var cur: Dictionary = gs.capture_active()
		var add := _create_preview_card(
			Loc.t("+ SAVE CURRENT VEHICLE", "+ СОХРАНИТЬ ТЕКУЩУЮ МАШИНУ"),
			str(cur.get("family", "")) + ("  |  " + str(cur.get("config", "")) if not str(cur.get("config", "")).is_empty() else ""),
			"", Vector2(360, 200), 136,
			func(): main.garage_save_current_prompt())
		add.name = "GarageSaveCurrentCard"
		var thumb: Control = add.get_child(0).get_child(0)
		var plus := Label.new()
		plus.text = "+"
		plus.set_anchors_preset(Control.PRESET_FULL_RECT)
		plus.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		plus.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		plus.add_theme_font_size_override("font_size", 64)
		plus.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
		plus.mouse_filter = Control.MOUSE_FILTER_IGNORE
		thumb.add_child(plus)
		add.set_meta("save_id", "")
		main.vehicle_grid.add_child(add)
		main.vehicle_card_panels.append(add)
	# Second card: add a build a friend sent (.rixbuild file).
	var imp := _create_preview_card(
		Loc.t("IMPORT A BUILD FILE", "ДОБАВИТЬ СБОРКУ ИЗ ФАЙЛА"),
		Loc.t(".rixbuild from a friend", "файл .rixbuild от друга"),
		"", Vector2(360, 200), 136,
		func(): gs.pick_import())
	imp.name = "GarageImportCard"
	var ithumb: Control = imp.get_child(0).get_child(0)
	var arrow := Label.new()
	arrow.text = "↓"
	arrow.set_anchors_preset(Control.PRESET_FULL_RECT)
	arrow.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	arrow.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	arrow.add_theme_font_size_override("font_size", 56)
	arrow.add_theme_color_override("font_color", Color(0.55, 0.75, 1.0))
	arrow.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ithumb.add_child(arrow)
	imp.set_meta("save_id", "")
	main.vehicle_grid.add_child(imp)
	main.vehicle_card_panels.append(imp)
	for sv in gs.saves:
		var sid := str(sv["id"])
		var missing: bool = gs.resolve(sv).is_empty()
		var card := _create_preview_card(
			str(sv.get("name", "")),
			str(sv.get("family", "")) + "  |  " + gs.card_subtitle(sv),
			str(sv.get("thumb", "")), Vector2(360, 200), 136, _select_save.bind(sid))
		card.set_meta("save_id", sid)
		if missing:
			card.modulate = Color(1, 1, 1, 0.55)
		main.vehicle_grid.add_child(card)
		main.vehicle_card_panels.append(card)
	if gs.saves.is_empty():
		var hint := Label.new()
		hint.text = Loc.t(
			"No builds yet. Tune a car in the configurator (paint, tyres, tuning) and press SAVE TO GARAGE, or use the card on the left.",
			"Сборок пока нет. Настройте машину в конфигураторе (покраска, шины, тюнинг) и нажмите «СОХРАНИТЬ В ГАРАЖ» — или карточку слева.")
		hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		hint.custom_minimum_size = Vector2(300, 0)
		hint.add_theme_font_size_override("font_size", 13)
		hint.add_theme_color_override("font_color", Color(0.65, 0.72, 0.80))
		main.vehicle_grid.add_child(hint)


# ---------------------------------------------------------------- snowmen: a prop that is not a vehicle (scripts/main/Snowmen.gd)

func _snowman_picture(kind: int) -> String:
	return "res://assets/ui/snowmen/%s.webp" % Snowmen.SHAPES.KINDS[kind].id


func _add_snowman_card() -> void:
	var in_room: bool = main.mp_client != null and main.mp_client.in_room
	var card := _create_preview_card(Loc.t("Snowman", "Снеговик"),
		Loc.t("%d kinds  |  FALLS APART, MELTS", "%d видов  |  РАЗВАЛИВАЕТСЯ, ТАЕТ") % Snowmen.SHAPES.KINDS.size(),
		"res://assets/ui/snowmen/all.webp", Vector2(360, 200), 136, _on_snowman_clicked, in_room, Loc.t("NOT IN MULTIPLAYER", "НЕ В МУЛЬТИПЛЕЕРЕ") if in_room else "")
	card.name = "SnowmanCard"
	main.garage_visible_vehicle_indices.append(-1)
	main.vehicle_grid.add_child(card)
	main.vehicle_card_panels.append(card)


func _on_snowman_clicked() -> void:
	main.garage_showing_configs = true
	main.garage_snowmen = true
	_rebuild_vehicle_grid()
	if main.using_gamepad_hud: main._focus_menu_entry.call_deferred()
	_refresh_selector_highlights()


func _rebuild_snowman_grid() -> void:
	var kinds: Array = Snowmen.SHAPES.KINDS
	main.vehicle_heading.text = Loc.t("SNOWMAN  |  %d KINDS", "СНЕГОВИК  |  %d ВИДОВ") % kinds.size()
	main.btn_vehicle_back.text = Loc.t("MODELS", "МОДЕЛИ")
	main.specs_panel.visible = true
	if main.garage_filter_bar != null:
		main.garage_filter_bar.visible = false
	main.vehicle_grid.columns = 2
	for i in kinds.size():
		var card := _create_preview_card(Snowmen.SHAPES.title(i), Snowmen.balls_text(i), _snowman_picture(i), Vector2(230, 166), 104, func() -> void:
			main.pending_snowman = i
			_refresh_selector_highlights()
			if main.using_gamepad_hud: main.btn_vehicle_spawn_new.grab_focus())
		main.vehicle_grid.add_child(card)
		main.vehicle_card_panels.append(card)


func _refresh_snowman_details() -> void:
	var kind: int = main.pending_snowman
	var own: int = main.snowmen.own_count()
	var in_room: bool = main.mp_client != null and main.mp_client.in_room
	main.btn_vehicle_spawn_new.text = Loc.t("BUILD (%d/%d)", "СЛЕПИТЬ (%d/%d)") % [own, Snowmen.own_limit()]
	main.btn_vehicle_spawn_new.disabled = in_room
	main.btn_vehicle_replace.text = Loc.t("REMOVE MINE", "УБРАТЬ СВОИХ")
	main.btn_vehicle_replace.disabled = own == 0
	main.specs_title.text = Snowmen.SHAPES.title(kind)
	main.specs_preview.texture = main._load_texture(_snowman_picture(kind))
	for c in main.specs_list.get_children():
		c.queue_free()
	_add_spec_row(Loc.t("TYPE", "ТИП"), Loc.t("PROP", "ОБЪЕКТ"))
	_add_spec_row(Loc.t("STRUCTURE", "СТРУКТУРА"), Snowmen.balls_text(kind))
	_add_spec_row(Loc.t("WEIGHT", "МАССА"), Loc.t("~%d kg", "~%d кг") % Snowmen.weight(kind))
	_add_spec_row(Loc.t("PHYSICS", "ФИЗИКА"), Loc.t("Falls apart into lumps", "Разваливается на комья"))
	_add_spec_row(Loc.t("IN WINTER", "ЗИМОЙ"), Loc.t("Stands", "Стоит"))
	_add_spec_row(Loc.t("IN SUMMER", "ЛЕТОМ"), Loc.t("Melts in about 2 minutes", "Тает примерно за 2 минуты"))


## The buttons under the snowmen. True: back to the game.
func use_snowman(build: bool) -> bool:
	if not build:
		main.snowmen.remove_own()
		main._show_hud_toast(Loc.t("Your snowmen are gone", "Твои снеговики убраны"))
		return true
	var here: Variant = main._pending_spawn_pos if main._pending_spawn_at_freecam else null
	if not main.snowmen.build_here(main.pending_snowman, here):
		main._show_hud_toast(Loc.t("No room for a snowman here", "Здесь нет места для снеговика"))
		return false
	main._pending_spawn_at_freecam = false
	main._show_hud_toast(Loc.t("The snowman is ready", "Снеговик готов") if main.winter_mode else Loc.t("The snowman is ready. It is melting already!", "Снеговик готов. И уже тает!"))
	return true


func _select_save(sid: String) -> void:
	main.pending_save_id = sid
	_refresh_selector_highlights()


func _refresh_saved_details() -> void:
	var gs = main.garage_saves
	for c in main.specs_list.get_children():
		c.queue_free()
	var sv: Dictionary = gs.get_save(main.pending_save_id)
	var missing: bool = sv.is_empty() or gs.resolve(sv).is_empty()
	var in_mp: bool = main.mp_client != null and main.mp_client.in_room
	main.btn_vehicle_replace.text = Loc.t("LOAD", "ЗАГРУЗИТЬ")
	main.btn_vehicle_replace.disabled = missing
	main.btn_vehicle_spawn_new.text = Loc.t("SPAWN AS NEW", "ДОБАВИТЬ НОВОЙ")
	main.btn_vehicle_spawn_new.disabled = missing or in_mp or main.player_vehicle_count() >= Main.MAX_VEHICLES
	if sv.is_empty():
		main.specs_title.text = Loc.t("MY BUILDS", "МОИ СБОРКИ")
		main.specs_preview.texture = null
		return
	main.specs_title.text = str(sv.get("name", ""))
	main.specs_preview.texture = main._load_texture(str(sv.get("thumb", "")))
	if missing:
		var warn := Label.new()
		warn.text = Loc.t("This vehicle / mod is not installed. Install it again to load the build.", "Эта машина / мод не установлены. Установите снова, чтобы загрузить сборку.")
		warn.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		warn.add_theme_font_size_override("font_size", 12)
		warn.add_theme_color_override("font_color", Color(1.0, 0.62, 0.40))
		main.specs_list.add_child(warn)
	for r in gs.detail_rows(sv):
		_add_spec_row(str(r[0]), str(r[1]))
	var sep := HSeparator.new()
	main.specs_list.add_child(sep)
	var name_edit := LineEdit.new()
	name_edit.name = "GarageSaveName"
	RixofUI.style_input(name_edit)
	name_edit.text = str(sv.get("name", ""))
	name_edit.max_length = 48
	name_edit.custom_minimum_size = Vector2(0, 36)
	name_edit.select_all_on_focus = true
	var sid := str(sv["id"])
	var do_rename := func(_t = null):
		if not gs.rename(sid, name_edit.text):
			main._show_hud_toast(Loc.t("Could not rename the build", "Не удалось переименовать сборку"))
			return
		name_edit.text = str(gs.get_save(sid).get("name", ""))
		main.specs_title.text = str(gs.get_save(sid).get("name", ""))
		name_edit.release_focus()
		_rebuild_vehicle_grid()
		_refresh_selector_highlights()
	name_edit.text_submitted.connect(do_rename)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	name_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(name_edit)
	var b_ren := _small_btn(Loc.t("RENAME", "ПЕРЕИМЕН."), "GarageRename")
	b_ren.pressed.connect(func(): do_rename.call())
	row.add_child(b_ren)
	main.specs_list.add_child(row)
	var row2 := HBoxContainer.new()
	row2.add_theme_constant_override("separation", 6)
	var b_over := _small_btn(Loc.t("OVERWRITE WITH CURRENT", "ПЕРЕЗАПИСАТЬ ТЕКУЩЕЙ"), "GarageOverwrite")
	b_over.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b_over.disabled = main.sim_node.get_vehicle_count() <= 0
	b_over.pressed.connect(func():
		if b_over.get_meta("armed", false):
			if gs.save_active(str(gs.get_save(sid).get("name", "")), sid).is_empty():
				main._show_hud_toast(Loc.t("Could not overwrite the build", "Не удалось перезаписать сборку"))
				return
			main._show_hud_toast(Loc.t("Build overwritten", "Сборка перезаписана"), 1.6)
			_rebuild_vehicle_grid()
			_refresh_selector_highlights()
		else:
			b_over.set_meta("armed", true)
			b_over.text = Loc.t("TAP AGAIN TO OVERWRITE", "НАЖМИТЕ ЕЩЁ РАЗ")
	)
	row2.add_child(b_over)
	var b_del := _small_btn(Loc.t("DELETE", "УДАЛИТЬ"), "GarageDelete")
	b_del.add_theme_color_override("font_color", Color(1.0, 0.55, 0.50))
	b_del.pressed.connect(func():
		if b_del.get_meta("armed", false):
			if not gs.delete(sid):
				main._show_hud_toast(Loc.t("Could not delete the build", "Не удалось удалить сборку"))
				return
			main.pending_save_id = ""
			_rebuild_vehicle_grid()
			_refresh_selector_highlights()
		else:
			b_del.set_meta("armed", true)
			b_del.text = Loc.t("SURE?", "ТОЧНО?")
	)
	row2.add_child(b_del)
	main.specs_list.add_child(row2)
	var b_share := _small_btn(Loc.t("SHARE: SAVE AS FILE", "ПОДЕЛИТЬСЯ: СОХРАНИТЬ ФАЙЛ"), "GarageShare")
	b_share.pressed.connect(func(): gs.pick_export(sid))
	main.specs_list.add_child(b_share)


func _small_btn(t: String, nm: String) -> Button:
	var b := Button.new()
	b.name = nm
	b.text = t
	b.custom_minimum_size = Vector2(0, 36)
	b.add_theme_font_size_override("font_size", 12)
	main._style_button(b, Color(0.16, 0.19, 0.25, 0.95), Color(0.23, 0.28, 0.36, 1.0), 6, 8, 4)
	return b


func _on_map_card_selected(idx: int) -> void:
	main.pending_terrain_idx = clampi(idx, 0, max(0, main.TERRAIN_CATALOG.size() - 1))
	var t: Dictionary = main.TERRAIN_CATALOG[main.pending_terrain_idx] if not main.TERRAIN_CATALOG.is_empty() else {}
	main.pending_spawn_idx = main._get_default_spawn_idx(t)
	main.map_showing_spawns = true
	_rebuild_map_grid()
	if main.using_gamepad_hud:
		main._focus_menu_entry.call_deferred()
	_refresh_selector_highlights()


func _on_spawn_card_selected(s_idx: int) -> void:
	main.pending_spawn_idx = s_idx
	_refresh_selector_highlights()
	if main.using_gamepad_hud and main.btn_map_load != null:
		main.btn_map_load.grab_focus()


func _on_map_set_default_spawn() -> void:
	if main.TERRAIN_CATALOG.is_empty():
		return
	var t: Dictionary = main.TERRAIN_CATALOG[clampi(main.pending_terrain_idx, 0, main.TERRAIN_CATALOG.size() - 1)]
	var sps: Array = t.get("spawn_points", [])
	if sps.is_empty():
		return
	var sp: Dictionary = sps[clampi(main.pending_spawn_idx, 0, sps.size() - 1)]
	var tid := str(t.get("id", ""))
	var sid := str(sp.get("id", "default"))
	if not tid.is_empty() and not sid.is_empty():
		main.map_default_spawns[tid] = sid
		main._save_persistent_settings()
		_refresh_selector_highlights()
		main._show_hud_toast(
			Loc.t("Default spawn: %s", "По умолчанию: %s") % _spawn_display_name(sp),
			1.6
		)

func _on_vehicle_model_clicked(v_idx: int) -> void:
	if main._is_vehicle_blocked_in_current_room(v_idx):
		main._show_hud_toast(Loc.rf("Локальные ZIP-моды запрещены в этой комнате"))
		return
	main.pending_vehicle_idx = v_idx
	main.pending_config_idx = main.selected_config_idx if (v_idx == main.selected_vehicle_idx) else 0
	main.garage_showing_configs = true
	main.garage_snowmen = false
	_rebuild_vehicle_grid()
	if main.using_gamepad_hud: main._focus_menu_entry.call_deferred()
	_refresh_selector_highlights()

func _on_vehicle_config_selected(c_idx: int, section: String = "") -> void:
	main.pending_config_idx = c_idx
	if not section.is_empty():
		var sec_entry := main._get_config_entry(main.pending_vehicle_idx, c_idx)
		var secs: PackedStringArray = main._get_section_configs(sec_entry)
		# Choosing the first declared variant stores "" (= truck default) so mod updates keep working
		main._set_section_config_choice(sec_entry, "" if (not secs.is_empty() and str(secs[0]) == section) else section)
	_refresh_selector_highlights()
	if main.using_gamepad_hud: main.btn_vehicle_replace.grab_focus()
