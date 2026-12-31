extends RefCounted
## Mod import / deletion / preview rendering and multiplayer room integration
## (remote vehicle spawn/replace/remove, local-zip blocking, MP lobby UI).
## Functions moved out of Main.gd verbatim; Main keeps thin forwarding stubs with the same names.
## All scene state still lives on Main and is accessed through `main`.

var main: Main
var _map_request := 0   # number of the latest map asked for by a room


func _init(m: Main) -> void:
	main = m


func _build_multiplayer_ui() -> void:
	# Add MULTIPLAYER button to Main Menu right below PLAY (frameless sidebar item + solid BETA plate)
	var menu_vbox := main.main_menu_panel.get_node_or_null("VBox") as VBoxContainer
	if menu_vbox != null:
		main.btn_menu_multiplayer = Button.new()
		main.btn_menu_multiplayer.name = "BtnMultiplayer"
		main.btn_menu_multiplayer.text = "MULTIPLAYER"
		main.btn_menu_multiplayer.custom_minimum_size = Vector2(0, 52)
		main.btn_menu_multiplayer.add_theme_font_size_override("font_size", 18)
		RixofUI.style_sidebar_item(main.btn_menu_multiplayer, false)
		main.btn_menu_multiplayer.pressed.connect(func():
			main.return_state = Main.AppState.MENU
			main._set_app_state(Main.AppState.MULTIPLAYER)
		)
		menu_vbox.add_child(main.btn_menu_multiplayer)
		var play_btn := menu_vbox.get_node_or_null("BtnPlay")
		if play_btn != null:
			menu_vbox.move_child(main.btn_menu_multiplayer, play_btn.get_index() + 1)

	main.mp_client = Main.MULTIPLAYER_CLIENT_SCRIPT.new()
	main.mp_client.name = "MultiplayerClient"
	main.mp_client.set_server_url(main.mp_server_url)
	main.mp_client.set_nickname(main.mp_nickname)
	main.mp_client.setup({
		"sim_node": main.sim_node,
		"mod_hub_client": main.mod_hub_client,
		"mod_dl_mgr": main.mod_download_manager,
		"vehicles_root": main.vehicles_root,
		"camera": main.camera,
		"get_catalog_fn": func() -> Array: return main.VEHICLE_CATALOG,
		"get_local_vehicle_info_fn": main._mp_get_local_vehicle_info,
		"spawn_remote_vehicle_fn": main._mp_spawn_remote_vehicle,
		"skin_fn": main.occupants.skin,
		"replace_remote_vehicle_fn": main._mp_replace_remote_vehicle,
		"remove_remote_vehicle_fn": main._mp_remove_remote_vehicle,
		"apply_remote_vehicle_custom_fn": main.apply_vehicle_custom_for,
		"on_remote_reset_fn": func(actor_idx: int):
			if main.bulk_cargo != null:
				main.bulk_cargo.refill_actor(actor_idx),
		"reload_catalogs_fn": main.reload_catalogs_live,
		"show_toast_fn": main._show_hud_toast,
		"is_loading_fn": func() -> bool: return main.loading_async,
		"get_local_time_fn": func() -> Dictionary: return {"time_hours": main.time_hours, "time_flow": main.time_flow_enabled},
		"get_local_weather_fn": func() -> Dictionary: return main.weather.pack_mp_state(),
	})
	main.mp_client.room_entered.connect(main._on_mp_room_entered)
	main.mp_client.room_left.connect(main._on_mp_room_left)
	main.mp_client.map_changed.connect(main._on_mp_map_changed)
	main.mp_client.room_time_changed.connect(main._on_mp_room_time_changed)
	main.mp_client.room_weather_changed.connect(main._on_mp_room_weather_changed)
	main.mp_client.peers_changed.connect(func(_p: Dictionary, _r: Dictionary): main._refresh_settings_labels())
	main.mp_client.set_vehicle_audio(main.vehicle_audio)
	main.add_child(main.mp_client)

	main.mp_ui = Main.MULTIPLAYER_UI_SCRIPT.new()
	main.mp_ui.setup(main.mp_client, main.TERRAIN_CATALOG, main._load_texture)
	main.mp_ui.set_nickname_configured(main.mp_nickname_set)
	main.mp_ui.back_requested.connect(func(): main._set_app_state(main.return_state))
	main.mp_ui.nickname_changed.connect(func(n: String, explicit_save: bool):
		var v: Dictionary = Main.MULTIPLAYER_CLIENT_SCRIPT.validate_nickname(n)
		if bool(v["ok"]):
			main.mp_nickname = str(v["clean"])
			if explicit_save:
				main.mp_nickname_set = true
			main._save_persistent_settings()
	)
	main.ui_layer.add_child(main.mp_ui)
	main.mp_ui.build_ingame_hud(main.hud_root)

func _enforce_mp_neutral_borders(node: Node) -> void:
	# Unify MultiplayerUI onto the borderless rounded matte RixofUI palette
	if node == null:
		return
	if node is PanelContainer:
		var pc := node as PanelContainer
		if pc.name == "MultiplayerBetaBadge":
			pc.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.accent(0.20), 8, 8, 8, 2, 2))
			for ch in pc.get_children():
				if ch is Label:
					(ch as Label).add_theme_color_override("font_color", RixofUI.COL_ACCENT)
					RixofUI.apply_mono(ch as Control, true)
		else:
			var sb := pc.get_theme_stylebox("panel")
			if sb is StyleBoxFlat:
				var f := sb as StyleBoxFlat
				var lum := f.bg_color.r * 0.299 + f.bg_color.g * 0.587 + f.bg_color.b * 0.114
				var use_bg := RixofUI.card(0.96) if lum >= 0.105 else RixofUI.graphite(clampf(f.bg_color.a, 0.90, 0.97))
				var rad := 16 if f.corner_radius_top_left <= 4 else clampi(f.corner_radius_top_left, 8, 22)
				pc.add_theme_stylebox_override("panel", RixofUI.box(use_bg, rad, int(f.content_margin_left), int(f.content_margin_right), int(f.content_margin_top), int(f.content_margin_bottom)))
	elif node is LineEdit:
		RixofUI.style_input(node as LineEdit)
	elif node is Button:
		var btn := node as Button
		var sb := btn.get_theme_stylebox("normal")
		if sb is StyleBoxFlat:
			var bg := (sb as StyleBoxFlat).bg_color
			main._style_button(btn, bg, RixofUI.COL_ASPHALT_HOVER, 12, int((sb as StyleBoxFlat).content_margin_left), int((sb as StyleBoxFlat).content_margin_top))
	elif node is Label and (node.name.to_lower().find("ping") != -1 or (node as Label).text.find("ms") != -1):
		RixofUI.apply_mono(node as Control, true)
	for ch in node.get_children():
		_enforce_mp_neutral_borders(ch)

func _is_mp_local_zip_blocked() -> bool:
	return main.mp_client != null and main.mp_client.in_room and not bool(main.mp_client.current_room.get("allow_local_mods", true))

func _build_modhub_lookup() -> Dictionary:
	var lookup := {}
	for rec in Main.MOD_IMPORTER_SCRIPT.load_installed_mods():
		if rec is Dictionary and str(rec.get("source", "")) == "modhub" and not str(rec.get("hub_id", "")).is_empty():
			var d := str(rec.get("dir", ""))
			var mid := str(rec.get("id", ""))
			if not d.is_empty():
				lookup[d] = true
			if not mid.is_empty():
				lookup[mid] = true
	return lookup

func _is_vehicle_family_local_zip(fam: Dictionary, modhub_lookup: Dictionary = {}) -> bool:
	if not bool(fam.get("is_user_mod", false)):
		return false
	var ed := str(fam.get("dir", ""))
	var fid := str(fam.get("id", ""))
	if not modhub_lookup.is_empty():
		return not (modhub_lookup.has(ed) or modhub_lookup.has(fid))
	var lookup := _build_modhub_lookup()
	return not (lookup.has(ed) or lookup.has(fid))

func _is_vehicle_blocked_in_current_room(v_idx: int, modhub_lookup: Dictionary = {}) -> bool:
	if not _is_mp_local_zip_blocked():
		return false
	if v_idx < 0 or v_idx >= main.VEHICLE_CATALOG.size():
		return false
	return _is_vehicle_family_local_zip(main.VEHICLE_CATALOG[v_idx], modhub_lookup)

func _mp_get_local_vehicle_info() -> Dictionary:
	if main.VEHICLE_CATALOG.is_empty():
		return {}
	var v_idx := clampi(main.selected_vehicle_idx, 0, main.VEHICLE_CATALOG.size() - 1)
	var fam: Dictionary = main.VEHICLE_CATALOG[v_idx]
	var entry := main._get_config_entry(v_idx, main.selected_config_idx)
	var a_idx := main.sim_node.get_active_vehicle_index()
	if a_idx >= 0 and a_idx < main.vehicle_slots.size():
		var slot_entry: Dictionary = main.vehicle_slots[a_idx].get("entry", {})
		if not slot_entry.is_empty():
			entry = slot_entry
			var ed := str(slot_entry.get("dir", ""))
			for f in main.VEHICLE_CATALOG:
				if str(f.get("dir", "")) == ed:
					fam = f
					break
	var sec := ""
	if a_idx >= 0 and main.sim_node.has_method("get_active_section_config"):
		sec = str(main.sim_node.get_active_section_config(a_idx))
	elif not entry.is_empty():
		sec = main._effective_section_config(entry)
	return {"fam": fam, "entry": entry, "section_config": sec}

func _resolve_room_spawn_entry(map_idx: int, spawn_id: String) -> Dictionary:
	if map_idx < 0 or map_idx >= main.TERRAIN_CATALOG.size():
		return {}
	var t_entry: Dictionary = main.TERRAIN_CATALOG[map_idx]
	var sps: Array = t_entry.get("spawn_points", [])
	if sps.is_empty():
		return main._get_active_spawn_point(t_entry, 0)
	if not spawn_id.is_empty():
		for sp in sps:
			if sp is Dictionary and str((sp as Dictionary).get("id", "")) == spawn_id:
				return sp
	return main._get_active_spawn_point(t_entry, main._get_default_spawn_idx(t_entry))

func _load_mp_map_async(map_idx: int, spawn_id: String, toast_msg: String) -> void:
	# Whoever leaves and joins again at once is still loading the previous room: two maps must never load together, and only
	# the last request counts.
	_map_request += 1
	var request := _map_request
	var wait_t0 := Time.get_ticks_msec()
	while main.loading_async and Time.get_ticks_msec() - wait_t0 < 120000:
		await main.get_tree().process_frame
	if request != _map_request or main.mp_client == null or not (main.mp_client.in_room or main.mp_client._is_reconnecting):
		return
	main.selected_terrain_idx = map_idx
	main.pending_terrain_idx = map_idx
	var sp_entry := _resolve_room_spawn_entry(map_idx, spawn_id)
	var sp_arr: Array = sp_entry.get("pos", [0.0, 0.5, 0.0])
	var sp_pos := Vector3(float(sp_arr[0]), float(sp_arr[1]), float(sp_arr[2])) if sp_arr.size() >= 3 else Vector3.ZERO
	var sp_yaw := deg_to_rad(float(sp_entry.get("yaw", 0.0)))
	main.selected_spawn_id = str(sp_entry.get("id", "default"))

	# Silence audio & pause physics immediately while LoadingScreen covers the screen!
	main.sim_node.set_paused(true)
	if main.vehicle_audio != null:
		main.vehicle_audio.set_paused(true)
	if main.mp_ui != null:
		main.mp_ui.visible = false
	main._begin_loading(map_idx)
	main._loading_last_yield_us = 0
	await main._loading_step(0.04, Loc.t("Loading map", "Загрузка карты"))
	await main._load_selected_terrain()
	if main.mp_client != null and main.mp_client.in_room and not main.mp_client.is_host:
		if main.mp_client.room_time_hours >= 0.0:
			main.time_flow_enabled = main.mp_client.room_time_flow
			main._time_flow_accum = 0.0
			main.show_time(main.mp_client.room_time_hours)
		if not main.mp_client.room_weather.is_empty():
			main.weather.apply_mp_state(main.mp_client.room_weather, true)
		main._refresh_settings_labels()

	await main._loading_step(0.86, Loc.t("Preparing vehicle", "Подготовка транспорта"))
	var entry := main._get_config_entry(main.selected_vehicle_idx, main.selected_config_idx)
	if not entry.is_empty():
		var truck_text := main._read_asset_text(entry["path"])
		if not truck_text.is_empty():
			if main.traffic != null:
				main.traffic.clear_cars()
			main._clear_all_vehicle_slots()
			main._apply_pending_section_config(entry)
			if main.sim_node.load_vehicle_from_text(truck_text, entry["path"], Vector3.ZERO):
				main.overlay_mode = int(entry.get("default_overlay", 2))
				main.vehicle_slots.append(main._build_visual_slot(0, entry))
				main._sync_active_vehicle_settings()

	# Spawn existing room peers FIRST so our safe-spawn finder sees every occupied spot!
	await main._loading_step(0.92, Loc.t("Syncing players", "Синхронизация игроков"))
	var prev_loading := main.loading_async
	main.loading_async = false
	if main.mp_client != null and main.mp_client.in_room:
		main.mp_client.spawn_existing_room_peers()
	main.loading_async = prev_loading

	# Find a guaranteed collision-free, ground-flush position around the room's chosen spawn point
	var safe_pos := sp_pos
	var safe_yaw := sp_yaw
	if main.mp_client != null and main.mp_client.in_room:
		var safe: Dictionary = main.mp_client.find_safe_spawn_pose(sp_pos, sp_yaw, 0)
		safe_pos = safe.get("pos", sp_pos)
		safe_yaw = float(safe.get("yaw", sp_yaw))
	elif main.sim_node.has_method("get_surface_height_at"):
		var gy: float = float(main.sim_node.get_surface_height_at(sp_pos.x, sp_pos.z, sp_pos.y + 3.0))
		if is_finite(gy):
			safe_pos.y = gy
	if main.sim_node.has_method("set_vehicle_spawn_point"):
		main.sim_node.set_vehicle_spawn_point(safe_pos, safe_yaw)
	if main.sim_node.get_vehicle_count() > 0:
		main.sim_node.teleport_active_vehicle(safe_pos, safe_yaw, true)
		await main._loading_step(0.96, Loc.t("Settling physics", "Расчёт физики"))
		main.sim_node.step_exact_substeps(400)
		main._update_all_vehicle_visuals()

	if main.mp_client != null and main.mp_client.in_room:
		main.mp_client.announce_local_vehicle(main.sim_node.get_vehicle_position(), safe_yaw)

	await main._loading_step(1.0, Loc.t("Ready", "Готово"))
	var t0 := Time.get_ticks_msec()
	while main.loading_screen != null and main.loading_screen.shown_fraction() < 0.999 and Time.get_ticks_msec() - t0 < 500:
		await main.get_tree().process_frame
	main.loading_async = false
	if main.loading_screen != null:
		main.loading_screen.finish()

	var fwd := main.sim_node.get_vehicle_direction()
	if Vector2(fwd.x, fwd.z).length_squared() > 0.04:
		main.orbit_heading = atan2(-fwd.x, -fwd.z)
	main.smoothed_cam_target = main.sim_node.get_orbit_center()
	main.orbit_velocity = Vector3.ZERO
	main.cam_orbit_yaw = 0.0
	main.cam_orbit_pitch = 0.22
	main.garage_showing_configs = false
	main._rebuild_vehicle_grid()
	main._refresh_selector_highlights()
	main._set_app_state(Main.AppState.PLAYING)
	if not toast_msg.is_empty():
		main._show_hud_toast(toast_msg)

func _on_mp_room_entered(room: Dictionary, _my_peer_id: int, _peers: Array) -> void:
	if main.occupants != null:
		main.occupants.reset_mp_sync()
	# Snapshot single-player clock & weather before syncing to host so leaving restores player's preferences
	if main.mp_client != null and not main.mp_client.is_host:
		if not main._mp_saved_time_valid:
			main._mp_saved_time_valid = true
			main._mp_saved_time_hours = main.time_hours
			main._mp_saved_time_flow = main.time_flow_enabled
		if not main._mp_saved_weather_valid:
			main._mp_saved_weather_valid = true
			main._mp_saved_weather = main.weather.to_save()
			main._mp_saved_winter = main.winter_mode
			main._mp_saved_snow_depth = main.snow_depth_level
	main._refresh_settings_labels()
	# Find requested map in TERRAIN_CATALOG
	var target_map_id := str(room.get("map_id", ""))
	var map_idx := -1
	for i in range(main.TERRAIN_CATALOG.size()):
		if str(main.TERRAIN_CATALOG[i].get("id", "")) == target_map_id:
			map_idx = i
			break
	if map_idx < 0:
		var mname := str(room.get("map_name", target_map_id))
		main.mp_client.leave_room(Loc.rf("Карта «%s» не установлена.") % mname)
		return
	if main.mp_client.rejoined and main.loaded_terrain_idx == map_idx and main.sim_node.get_vehicle_count() > 0:
		# Only the connection was lost: go on from the same place.
		main.mp_client.announce_local_vehicle(main.sim_node.get_vehicle_position(), 0.0)
		main.mp_client.spawn_existing_room_peers()
		return

	# If room disallows local ZIP mods and current car is a manual local ZIP, switch to built-in vehicle 0
	if not bool(room.get("allow_local_mods", true)):
		var info := _mp_get_local_vehicle_info()
		var fam: Dictionary = info.get("fam", {})
		if _is_vehicle_family_local_zip(fam):
			for vi in range(main.VEHICLE_CATALOG.size()):
				if not bool(main.VEHICLE_CATALOG[vi].get("is_user_mod", false)):
					main.selected_vehicle_idx = vi
					main.selected_config_idx = 0
					break
			main._show_hud_toast(Loc.rf("В комнате запрещены локальные ZIP-моды — выбрана базовая машина"))

	var sp_id := str(room.get("spawn_id", ""))
	var lan_tag := (" • LAN " + str(room.get("lan_addr", ""))) if bool(room.get("is_lan", false)) else ""
	var toast := Loc.rf("Комната: %s [%s]%s") % [str(room.get("name", "")), str(room.get("code", "")), lan_tag]
	_load_mp_map_async(map_idx, sp_id, toast)

func _on_mp_room_left(reason: String) -> void:
	if main._mp_saved_time_valid:
		main._mp_saved_time_valid = false
		main.time_flow_enabled = main._mp_saved_time_flow
		main._time_flow_accum = 0.0
		main.show_time(main._mp_saved_time_hours)
	if main._mp_saved_weather_valid:
		main._mp_saved_weather_valid = false
		main._apply_mp_winter_mode(main._mp_saved_winter, main._mp_saved_snow_depth)
		main.weather.from_save(main._mp_saved_weather)
		main.weather.arrive()
		main.weather.changed.emit()
	main._refresh_settings_labels()
	main.garage_showing_configs = false
	main._rebuild_vehicle_grid()
	main._refresh_selector_highlights()
	if not reason.is_empty():
		main._show_hud_toast(reason)

func _on_mp_room_time_changed(hours: float, flow: bool, by: String, announce: bool) -> void:
	if main.mp_client != null and main.mp_client.is_host:
		return
	if not main._mp_saved_time_valid:
		main._mp_saved_time_valid = true
		main._mp_saved_time_hours = main.time_hours
		main._mp_saved_time_flow = main.time_flow_enabled
	main.time_flow_enabled = flow
	main._time_flow_accum = 0.0
	main.show_time(hours)
	main._refresh_settings_labels()
	if main.weather_panel != null and main.weather_panel.visible and is_instance_valid(main.weather_panel.board):
		main.weather_panel.board.refresh()
	if announce and not main.loading_async:
		var clk := Main.LIGHTING.format_clock(main.time_hours)
		var host_lbl := by if not by.is_empty() else Loc.t("Host", "Хост")
		main._show_hud_toast(Loc.t("Time of day (%s): %s", "Время суток (%s): %s") % [host_lbl, clk])

func _on_mp_room_weather_changed(w: Dictionary, by: String, announce: bool, snap_now: bool) -> void:
	if main.mp_client != null and main.mp_client.is_host:
		return
	if not main._mp_saved_weather_valid:
		main._mp_saved_weather_valid = true
		main._mp_saved_weather = main.weather.to_save()
		main._mp_saved_winter = main.winter_mode
		main._mp_saved_snow_depth = main.snow_depth_level
	main.weather.apply_mp_state(w, snap_now)
	main._refresh_settings_labels()
	if announce and not main.loading_async:
		var host_lbl := by if not by.is_empty() else Loc.t("Host", "Хост")
		var wtitle := main.weather.title()
		if main.winter_mode:
			wtitle += " • " + Loc.t("WINTER", "ЗИМА")
		main._show_hud_toast(Loc.t("Weather (%s): %s", "Погода (%s): %s") % [host_lbl, wtitle])

func _on_mp_map_changed(map_id: String, map_name: String, by: String) -> void:
	var map_idx := -1
	for i in range(main.TERRAIN_CATALOG.size()):
		if str(main.TERRAIN_CATALOG[i].get("id", "")) == map_id:
			map_idx = i
			break
	if map_idx < 0:
		main.mp_client.leave_room(Loc.rf("Карта «%s» не установлена.") % (map_name if not map_name.is_empty() else map_id))
		return
	var sp_id := str(main.mp_client.current_room.get("spawn_id", "")) if main.mp_client != null else ""
	_load_mp_map_async(map_idx, sp_id, Loc.rf("Карта изменена (%s): %s") % [by, map_name])

func _mp_spawn_remote_vehicle(entry: Dictionary, spawn_pos: Vector3, spawn_yaw: float) -> int:
	if main.loading_async:
		return -1
	if main.traffic != null:
		main.traffic.clear_cars()   # no traffic in multiplayer
	if entry.is_empty() or main.player_vehicle_count() >= Main.MAX_VEHICLES:
		return -1
	var truck_text := main._read_asset_text(entry["path"])
	if truck_text.is_empty():
		return -1
	var sp := spawn_pos
	if sp.length_squared() < 0.01:
		sp = main.sim_node.get_vehicle_position() + Vector3(6.0, 0.0, 0.0)
	if main.sim_node.has_method("get_surface_height_at"):
		var gy: float = float(main.sim_node.get_surface_height_at(sp.x, sp.z, sp.y + 3.0))
		if is_finite(gy) and sp.y <= gy + 1.8:
			sp.y = gy
	# Remote vehicles use the sender's section config ("" = default for peers on older builds)
	main._apply_pending_section_config(entry, str(entry.get("_section_config", "")))
	var new_idx: int = main.sim_node.spawn_remote_vehicle_at(truck_text, entry["path"], sp, spawn_yaw)
	if new_idx < 0:
		return -1
	var slot := main._build_visual_slot(new_idx, entry)
	if new_idx < main.vehicle_slots.size():
		main.vehicle_slots[new_idx] = slot
	else:
		main.vehicle_slots.append(slot)
	main._update_all_vehicle_visuals()
	return new_idx

func _mp_replace_remote_vehicle(actor_idx: int, entry: Dictionary) -> bool:
	if main.loading_async:
		return false
	if entry.is_empty() or actor_idx < 0 or actor_idx >= main.sim_node.get_vehicle_count():
		return false
	if not main.sim_node.is_actor_networked(actor_idx):
		return false
	var truck_text := main._read_asset_text(entry["path"])
	if truck_text.is_empty():
		return false
	main._apply_pending_section_config(entry, str(entry.get("_section_config", "")))
	if not main.sim_node.replace_vehicle_at_from_text(actor_idx, truck_text, entry["path"]):
		return false
	if actor_idx < main.vehicle_slots.size():
		var old_slot: Dictionary = main.vehicle_slots[actor_idx]
		if main._dirt != null:
			main._dirt.clean(old_slot)
		if main._glass != null:
			main._glass._off(old_slot)
		var old_r: Node3D = old_slot.get("root", null)
		if is_instance_valid(old_r):
			old_r.queue_free()
		main.vehicle_slots[actor_idx] = main._build_visual_slot(actor_idx, entry)
	main._update_all_vehicle_visuals()
	return true

func _mp_remove_remote_vehicle(actor_idx: int) -> bool:
	if main.loading_async:
		return false
	if actor_idx < 0 or actor_idx >= main.sim_node.get_vehicle_count():
		return false
	if not main.sim_node.is_actor_networked(actor_idx):
		return false
	if main._grab_active:
		if main._grab_actor_idx == actor_idx:
			main._end_node_grab()
		elif main._grab_actor_idx > actor_idx:
			main._grab_actor_idx -= 1
	if main._last_radio_load_actor == actor_idx:
		main._last_radio_load_actor = -1
	elif main._last_radio_load_actor > actor_idx:
		main._last_radio_load_actor -= 1
	if not main.sim_node.remove_vehicle_at(actor_idx):
		return false
	if main.bulk_cargo != null:
		main.bulk_cargo.on_actor_removed(actor_idx)
	if actor_idx < main.vehicle_slots.size():
		var old_slot: Dictionary = main.vehicle_slots[actor_idx]
		if main._dirt != null:
			main._dirt.clean(old_slot)
		if main._glass != null:
			main._glass._off(old_slot)
		var old_r: Node3D = old_slot.get("root", null)
		if is_instance_valid(old_r):
			old_r.visible = false
			old_r.queue_free()
		main.vehicle_slots.remove_at(actor_idx)
	if main.traffic != null:
		main.traffic.reindex()
	main._update_all_vehicle_visuals()
	return true

func delete_installed_mod_safely(local_mod_id: String) -> bool:
	if local_mod_id.is_empty():
		return false
	# Ensure deleting a mod currently spawned in the 3D world never leaves dangling slots or crashes!
	var used_indices: Array[int] = []
	for si in range(main.vehicle_slots.size()):
		var ent: Dictionary = main.vehicle_slots[si].get("entry", {})
		var eid := str(ent.get("id", ""))
		var mdir := str(ent.get("mesh_dir", ""))
		if eid == local_mod_id or mdir.find("/" + local_mod_id + "/") != -1:
			used_indices.append(si)
	if not used_indices.is_empty():
		var fallback_idx := 0
		for vi in range(main.VEHICLE_CATALOG.size()):
			var v: Dictionary = main.VEHICLE_CATALOG[vi]
			if not bool(v.get("is_user_mod", false)):
				fallback_idx = vi
				break
		if main.vehicle_slots.size() == 1:
			main._replace_active_vehicle(fallback_idx, 0)
		else:
			used_indices.reverse()
			main._prepare_vehicle_change()
			for slot_i in used_indices:
				if main.vehicle_slots.size() > 1:
					main.sim_node.set_active_vehicle(slot_i)
					main._remove_active_vehicle()
				else:
					main._replace_active_vehicle(fallback_idx, 0)

	var deleting_active_map := false
	if main.loaded_terrain_idx >= 0 and main.loaded_terrain_idx < main.TERRAIN_CATALOG.size():
		var cur_t: Dictionary = main.TERRAIN_CATALOG[main.loaded_terrain_idx]
		if str(cur_t.get("id", "")) == local_mod_id or str(cur_t.get("dir", "")).find("/" + local_mod_id) != -1:
			deleting_active_map = true

	var ok := Main.MOD_IMPORTER_SCRIPT.delete_installed_mod(local_mod_id)
	main.reload_catalogs_live()
	if deleting_active_map and not main.TERRAIN_CATALOG.is_empty():
		main.selected_terrain_idx = 0
		main.pending_terrain_idx = 0
		main._load_selected_terrain()
		main._load_initial_vehicle()
		if main.sim_node.get_vehicle_count() > 0:
			main.sim_node.step_exact_substeps(300)
			main._update_all_vehicle_visuals()
	return ok

func _on_import_zip_pressed() -> void:
	DisplayServer.file_dialog_show(
		"Select Rixof / RoR Mod Archive (.zip)",
		"",
		"",
		false,
		DisplayServer.FILE_DIALOG_MODE_OPEN_FILE,
		PackedStringArray(["*.zip ; Rixof / RoR Mod Archive"]),
		func(status: bool, selected_paths: PackedStringArray, _filter_idx: int):
			if status and not selected_paths.is_empty():
				import_mod_zip(selected_paths[0])
	)

func start_background_zip_import(zip_path: String) -> String:
	if zip_path.strip_edges().is_empty():
		return ""
	if main.mod_download_manager == null:
		import_mod_zip(zip_path)
		return ""
	var task_id := main.mod_download_manager.enqueue_local_zip(zip_path)
	var zname := str((main.mod_download_manager.get_task_state(task_id)).get("title", zip_path.get_file()))
	var start_msg := Loc.rf("Установка «%s» запущена в фоне...") % zname
	if main.mod_hub_ui != null:
		main.mod_hub_ui.set_import_progress(4.0, start_msg, false)
	if main.app_state == Main.AppState.MODS and main.return_state == Main.AppState.PLAYING:
		main._set_app_state(Main.AppState.PLAYING)
	main._show_hud_toast(start_msg)
	return task_id

func import_mod_zip(zip_path: String) -> Dictionary:
	if main._mod_importer == null:
		main._mod_importer = Main.MOD_IMPORTER_SCRIPT.new()
	var res: Dictionary = main._mod_importer.import_zip(zip_path, main.sim_node)
	if bool(res.get("ok", false)):
		var is_map := str(res.get("category", "")).to_lower() == "map"
		if not is_map and bool(res.get("needs_preview", false)):
			var mdir: String = str(res.get("dir", ""))
			var mid: String = str(res.get("id", ""))
			if not mdir.is_empty():
				generate_missing_mod_previews(mdir, mid)
		if not is_map and str(res.get("category", "")) != "assetpack":
			res["compat_summary"] = Main.MOD_IMPORTER_SCRIPT.analyze_installed_vehicle_mod(str(res.get("dir", "")), main.sim_node)
		main.reload_catalogs_live()
		main._show_import_compat_summary(res)
		var missing_packs: Array = res.get("missing_assetpacks", []) if res.get("missing_assetpacks", []) is Array else []
		if main.mod_hub_ui != null:
			if str(res.get("category", "")) == "assetpack":
				main.mod_hub_ui.set_import_progress(100.0, Loc.rf("Пакет ресурсов '%s' установлен. Карты, которым он нужен, импортируйте после него.") % str(res.get("name", "")), false)
			elif is_map and not missing_packs.is_empty():
				main.mod_hub_ui.set_import_progress(100.0, Loc.rf("Карта '%s' установлена, но не найдены пакеты ресурсов: %s. Установите их и импортируйте карту заново.") % [str(res.get("name", "")), ", ".join(PackedStringArray(missing_packs))], true)
			elif is_map:
				main.mod_hub_ui.set_import_progress(100.0, Loc.rf("Карта '%s' установлена (%d объектов) — доступна в выборе карты без перезапуска!") % [str(res.get("name", "")), int(res.get("objects", 0))], false)
			else:
				main.mod_hub_ui.set_import_progress(100.0, Loc.rf("Установлено '%s' (%d конф.) — доступно в гараже без перезапуска!") % [str(res.get("name", "")), int(res.get("configs", 1))], false)
	else:
		if main.mod_hub_ui != null:
			main.mod_hub_ui.set_import_progress(0.0, Loc.rf("ОШИБКА: ") + str(res.get("error", Loc.rf("Некорректный архив модификации"))), true)
	return res

func _save_mod_preview_image(img: Image, dst_dir: String, mod_id: String) -> void:
	if img == null or img.is_empty():
		return
	var prev_path := dst_dir.path_join("preview.png")
	if img.save_png(prev_path) != OK:
		return
	main.texture_cache.erase(prev_path)
	var mpath := dst_dir.path_join("terrain.json") if FileAccess.file_exists(dst_dir.path_join("terrain.json")) else dst_dir.path_join("vehicle.json")
	var mdict := main._read_json_dict(mpath)
	if not mdict.is_empty():
		mdict["preview_v"] = 2
		if str(mdict.get("preview", "")).is_empty():
			mdict["preview"] = "preview.png"
		var cfgs: Array = mdict.get("configs", [])
		for c in cfgs:
			if c is Dictionary and str(c.get("preview", "")).is_empty():
				c["preview"] = "preview.png"
		var fa := FileAccess.open(mpath, FileAccess.WRITE)
		if fa != null:
			fa.store_string(JSON.stringify(mdict, "\t"))
			fa.close()
	var mods := Main.MOD_IMPORTER_SCRIPT.load_installed_mods()
	for m in mods:
		if m is Dictionary and str(m.get("id", "")) == mod_id:
			m["preview"] = prev_path
	Main.MOD_IMPORTER_SCRIPT.save_installed_mods(mods)

func _render_procedural_fallback_preview(_title_hint: String, category: String = "vehicle") -> Image:
	# Clean 16:9 dark-graphite Rixof studio cover placeholder (zero stretched/white 3D stub models!)
	var w := 512
	var h := 288
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	var cat := category.to_lower()

	# 1. Dark-graphite studio backdrop + subtle blueprint grid + warm soft center spotlight + bottom accent bar
	for y in range(h):
		var ty := float(y) / float(h)
		var base := Color(0.085, 0.105, 0.145).lerp(Color(0.115, 0.140, 0.190), ty)
		var is_grid_y := (y % 28 == 0)
		for x in range(w):
			var dx := (float(x) / float(w) - 0.5) * 2.0
			var dy := (float(y) / float(h) - 0.52) * 2.0
			var r2 := dx * dx * 0.65 + dy * dy * 1.15
			var vig := clampf(1.0 - r2 * 0.30, 0.68, 1.0)
			var c := Color(base.r * vig, base.g * vig, base.b * vig, 1.0)
			if is_grid_y or (x % 28 == 0):
				c = c.lerp(Color(0.20, 0.25, 0.33, 1.0), 0.16)
			# Subtle floor reflection line beneath silhouette
			if y >= 214 and y <= 216 and absf(dx) < 0.72:
				var fl := (1.0 - absf(dx) / 0.72) * 0.35
				c = c.lerp(Color(0.95, 0.46, 0.16, 1.0), fl)
			if y >= h - 5:
				c = Color(0.92, 0.42, 0.14, 1.0)
			img.set_pixel(x, y, c)

	var blend_px := func(px: int, py: int, col: Color, a: float) -> void:
		if px < 0 or px >= w or py < 0 or py >= h or a <= 0.001:
			return
		var dst := img.get_pixel(px, py)
		img.set_pixel(px, py, dst.lerp(col, clampf(a, 0.0, 1.0)))

	var fill_rrect := func(x0: float, y0: float, x1: float, y1: float, rad: float, col: Color, alpha: float = 1.0) -> void:
		var cx := 0.5 * (x0 + x1)
		var cy := 0.5 * (y0 + y1)
		var hx := 0.5 * (x1 - x0) - rad
		var hy := 0.5 * (y1 - y0) - rad
		for py in range(maxi(0, int(y0) - 2), mini(h, int(y1) + 3)):
			for px in range(maxi(0, int(x0) - 2), mini(w, int(x1) + 3)):
				var qx := absf(float(px) - cx) - hx
				var qy := absf(float(py) - cy) - hy
				var d := Vector2(maxf(qx, 0.0), maxf(qy, 0.0)).length() + minf(maxf(qx, qy), 0.0) - rad
				if d < 1.0:
					blend_px.call(px, py, col, clampf(1.0 - d, 0.0, 1.0) * alpha)

	var fill_circle := func(cx: float, cy: float, rad: float, col: Color, alpha: float = 1.0) -> void:
		for py in range(maxi(0, int(cy - rad) - 2), mini(h, int(cy + rad) + 3)):
			for px in range(maxi(0, int(cx - rad) - 2), mini(w, int(cx + rad) + 3)):
				var d := Vector2(float(px) - cx, float(py) - cy).length() - rad
				if d < 1.0:
					blend_px.call(px, py, col, clampf(1.0 - d, 0.0, 1.0) * alpha)

	var sil_body := Color(0.24, 0.29, 0.38, 1.0)
	var sil_hi := Color(0.32, 0.38, 0.49, 1.0)
	var sil_glass := Color(0.11, 0.14, 0.19, 1.0)
	var sil_tire := Color(0.07, 0.08, 0.10, 1.0)
	var sil_rim := Color(0.56, 0.62, 0.72, 1.0)
	var sil_accent := Color(0.95, 0.46, 0.16, 1.0)

	if cat == "trailer":
		# Crisp box semi-trailer silhouette
		fill_rrect.call(98.0, 96.0, 414.0, 184.0, 8.0, sil_body)
		fill_rrect.call(106.0, 104.0, 406.0, 114.0, 4.0, sil_hi, 0.45)
		# Subtle vertical container ribs
		for rx in range(132, 400, 34):
			fill_rrect.call(float(rx), 112.0, float(rx) + 4.0, 174.0, 1.5, sil_glass, 0.35)
		# Chassis beam + landing gear
		fill_rrect.call(108.0, 184.0, 404.0, 194.0, 3.0, Color(0.16, 0.20, 0.27))
		fill_rrect.call(148.0, 192.0, 160.0, 212.0, 2.0, sil_hi, 0.85)
		fill_rrect.call(402.0, 168.0, 414.0, 178.0, 2.0, sil_accent)
		for wx in [318.0, 372.0]:
			fill_circle.call(wx, 194.0, 22.0, sil_tire)
			fill_circle.call(wx, 194.0, 11.5, sil_rim)
			fill_circle.call(wx, 194.0, 4.5, sil_tire)
	elif cat == "prop":
		# Crisp industrial crate / cargo prop silhouette
		fill_rrect.call(166.0, 92.0, 346.0, 206.0, 10.0, sil_body)
		fill_rrect.call(180.0, 106.0, 332.0, 192.0, 6.0, sil_glass, 0.55)
		for rx in range(196, 326, 28):
			fill_rrect.call(float(rx), 114.0, float(rx) + 10.0, 184.0, 3.0, sil_hi, 0.65)
		# Orange industrial hazard corner stripes
		fill_rrect.call(172.0, 98.0, 208.0, 108.0, 3.0, sil_accent)
		fill_rrect.call(304.0, 190.0, 340.0, 200.0, 3.0, sil_accent)
	else:
		# Sleek modern car/vehicle side silhouette (clean anti-aliased geometry)
		# Lower body
		fill_rrect.call(98.0, 146.0, 414.0, 194.0, 12.0, sil_body)
		# Upper beltline highlight
		fill_rrect.call(106.0, 150.0, 404.0, 159.0, 4.0, sil_hi, 0.45)
		# Sloped greenhouse / cabin roof (trapezoid with smooth edges)
		for py in range(104, 152):
			var t := float(py - 104) / 48.0
			var lx := lerpf(192.0, 144.0, t)
			var rx := lerpf(324.0, 368.0, t)
			for px in range(int(lx) - 1, int(rx) + 2):
				var a := minf(clampf(float(px) - lx + 0.5, 0.0, 1.0), clampf(rx - float(px) + 0.5, 0.0, 1.0))
				blend_px.call(px, py, sil_body, a)
		# Dark side window cutouts (front + rear glass)
		for py in range(114, 145):
			var t := float(py - 114) / 31.0
			var lx := lerpf(198.0, 162.0, t)
			var rx := lerpf(318.0, 348.0, t)
			for px in range(int(lx), int(rx) + 1):
				if absf(float(px) - 256.0) > 4.5: # B-pillar
					blend_px.call(px, py, sil_glass, 0.92)
		# Orange headlight + taillight accents
		fill_rrect.call(396.0, 156.0, 413.0, 168.0, 3.0, Color(0.96, 0.88, 0.68), 0.92)
		fill_rrect.call(99.0, 156.0, 114.0, 168.0, 3.0, sil_accent, 0.96)
		# Wheel wells & alloy wheels
		for wx in [168.0, 344.0]:
			fill_circle.call(wx, 192.0, 29.0, Color(0.08, 0.10, 0.14))
			fill_circle.call(wx, 192.0, 24.0, sil_tire)
			fill_circle.call(wx, 192.0, 13.0, sil_rim)
			fill_circle.call(wx, 192.0, 5.0, sil_tire)
	return img

func generate_missing_mod_previews(mod_dir: String, mod_id: String) -> void:
	if mod_dir.is_empty():
		return
	var mdict := main._read_json_dict(mod_dir.path_join("vehicle.json"))
	if mdict.is_empty():
		return
	# Always generate our clean drawn 16:9 Rixof studio cover placeholder instead of untextured white 3D meshes!
	var cat := str(mdict.get("category", "vehicle"))
	_save_mod_preview_image(_render_procedural_fallback_preview(str(mdict.get("name", "Mod")), cat), mod_dir, mod_id)

func _render_3d_mod_preview_async(mod_dir: String, mod_id: String, mdict: Dictionary) -> void:
	var vp := SubViewport.new()
	vp.size = Vector2i(384, 256)
	vp.own_world_3d = true
	vp.transparent_bg = false
	vp.render_target_update_mode = SubViewport.UPDATE_ONCE
	vp.msaa_3d = Viewport.MSAA_2X

	var env_node := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.11, 0.14, 0.19, 1.0)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.75, 0.80, 0.88, 1.0)
	env.ambient_light_energy = 0.85
	env_node.environment = env
	vp.add_child(env_node)

	var key_light := DirectionalLight3D.new()
	key_light.rotation_degrees = Vector3(-36.0, 38.0, 0.0)
	key_light.light_energy = 1.35
	vp.add_child(key_light)

	var fill_light := DirectionalLight3D.new()
	fill_light.rotation_degrees = Vector3(-18.0, -135.0, 0.0)
	fill_light.light_energy = 0.55
	fill_light.light_color = Color(0.78, 0.86, 1.0)
	vp.add_child(fill_light)

	var model_root := Node3D.new()
	vp.add_child(model_root)

	var mesh_dir := mod_dir.path_join("meshes")
	var tex_dir := mod_dir.path_join("textures")
	var extra_mats: Dictionary = mdict.get("extra_materials", {})
	var mat_cache: Dictionary = {}
	for em_name in extra_mats.keys():
		var em: Dictionary = extra_mats[em_name]
		var std := StandardMaterial3D.new()
		std.cull_mode = BaseMaterial3D.CULL_DISABLED
		var alb := str(em.get("albedo", ""))
		if not alb.is_empty():
			var tx := main._load_texture(tex_dir.path_join(alb))
			if tx != null:
				std.albedo_texture = tx
		if em.has("diffuse") and em["diffuse"] is Array and (em["diffuse"] as Array).size() >= 4:
			var dv: Array = em["diffuse"]
			std.albedo_color = Color(float(dv[0]), float(dv[1]), float(dv[2]), float(dv[3]))
		if bool(em.get("alpha_blend", false)):
			std.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		std.roughness = 0.42
		std.metallic = 0.22
		mat_cache[str(em_name).to_lower()] = std

	# Also parse managedmaterials from primary .truck/.car/.load so 3D fallback preview renders WITH real textures (never white)!
	var primary_truck_f := str(mdict.get("truck_file", ""))
	if not primary_truck_f.is_empty() and FileAccess.file_exists(mod_dir.path_join(primary_truck_f)):
		var in_mm := false
		for raw_ln in FileAccess.get_file_as_string(mod_dir.path_join(primary_truck_f)).split("\n"):
			var s := raw_ln.strip_edges()
			if s.is_empty() or s.begins_with(";"):
				continue
			if s.to_lower() == "managedmaterials":
				in_mm = true
				continue
			if in_mm:
				var toks := s.replace("\t", " ").split(" ", false)
				if toks.size() == 1 and not s.begins_with("set_"):
					in_mm = false
					continue
				if toks.size() >= 3:
					var mm_name := toks[0].to_lower()
					if not mat_cache.has(mm_name):
						var tx := main._resolve_tex_png(tex_dir, toks[2])
						if tx != null:
							var std := StandardMaterial3D.new()
							std.cull_mode = BaseMaterial3D.CULL_DISABLED
							std.albedo_texture = tx
							std.roughness = 0.40
							std.metallic = 0.20
							if toks[1].to_lower().find("transparent") != -1:
								std.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
							mat_cache[mm_name] = std

	var meshes_arr: Array = mdict.get("meshes", [])
	if meshes_arr.is_empty():
		var cfgs: Array = mdict.get("configs", [])
		if not cfgs.is_empty() and cfgs[0] is Dictionary:
			meshes_arr = (cfgs[0] as Dictionary).get("meshes", [])

	var combined_aabb := AABB()
	var has_aabb := false
	var added_meshes := 0
	for mname in meshes_arr:
		if added_meshes >= 16:
			break
		var stem := str(mname).get_basename()
		var rpath := mesh_dir.path_join(stem + ".rormesh")
		if not FileAccess.file_exists(rpath):
			continue
		var minfo: Dictionary = main.sim_node.build_static_rormesh_info(ModImporter.read_bytes(rpath))
		var am: ArrayMesh = minfo.get("mesh", null)
		if am == null or am.get_surface_count() == 0:
			continue
		var smats: PackedStringArray = minfo.get("materials", PackedStringArray())
		for si in range(am.get_surface_count()):
			var smn := smats[si].to_lower() if si < smats.size() else ""
			if mat_cache.has(smn):
				am.surface_set_material(si, mat_cache[smn])
		var mi := MeshInstance3D.new()
		mi.mesh = am
		model_root.add_child(mi)
		var ab := am.get_aabb()
		if ab.size.length_squared() > 1e-4:
			combined_aabb = ab if not has_aabb else combined_aabb.merge(ab)
			has_aabb = true
		added_meshes += 1

	if not has_aabb:
		vp.queue_free()
		_save_mod_preview_image(_render_procedural_fallback_preview(str(mdict.get("name", "Mod"))), mod_dir, mod_id)
		main.reload_catalogs_live()
		return

	var center := combined_aabb.get_center()
	var radius := maxf(0.8, combined_aabb.size.length() * 0.52)
	var cam := Camera3D.new()
	cam.fov = 38.0
	cam.near = 0.05
	cam.far = maxf(100.0, radius * 14.0)
	var cam_dir := Vector3(0.76, 0.34, 0.72).normalized()
	var cam_pos := center + cam_dir * (radius * 2.55)
	vp.add_child(cam)
	main.add_child(vp)
	cam.look_at_from_position(cam_pos, center, Vector3.UP)

	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	if is_instance_valid(vp) and vp.get_texture() != null:
		var shot := vp.get_texture().get_image()
		if shot != null and not shot.is_empty():
			_save_mod_preview_image(shot, mod_dir, mod_id)
	if is_instance_valid(vp):
		vp.queue_free()
	main.reload_catalogs_live()
