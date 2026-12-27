extends RefCounted
## Local sandbox slots. Small JSON headers can be listed without reading vehicle physics.
## Only installed catalogue entries supply paths and vehicle definitions to the loader.

const Modal := preload("res://scripts/RixofModal.gd")
const Glyph := preload("res://scripts/RixofGlyph.gd")
const DIR := "user://worlds"
const FORMAT := 2
const Content := preload("res://scripts/main/WorldContent.gd")
const PREVIEW_BYTES := 256 * 144 * 3
const QUICK := "1"
const AUTO := "2"
var _preview := PackedByteArray()
var _can_save := false
const MAX_HEADER := 512 * 1024
const MAX_BYTES := 64 * 1024 * 1024
var main: Main
var last_error := ""
var restoring := false
var menu_button: Button
var pause_button: Button
var dialog: Modal
var rows: VBoxContainer
var message: Label
var title_edit: LineEdit


func _init(owner: Main) -> void:
	main = owner


func _available() -> bool:
	return main._startup_ready and not restoring and not main.loading_async and (main.mp_client == null or not main.mp_client.in_room)


func _digest(header: PackedByteArray, physics: PackedByteArray) -> PackedByteArray:
	var hash := HashingContext.new()
	hash.start(HashingContext.HASH_SHA256)
	hash.update(header)
	hash.update(physics)
	return hash.finish()


func _path(id: String) -> String:
	if id.is_empty() or id.length() > 32 or not id.is_valid_int() or not id.is_valid_filename():
		return ""
	return DIR.path_join(id + ".world")


# Only the preview is read when listing a slot. The digest covers all blocks.
func _read(file_name: String, full: bool) -> Dictionary:
	var f := FileAccess.open(file_name, FileAccess.READ)
	if not f or f.get_length() < 37 or f.get_length() > MAX_BYTES:
		return {}
	var n := f.get_32()
	if n < 2 or n > MAX_HEADER or n + 36 >= f.get_length():
		return {}
	var header := f.get_buffer(n)
	var result: Variant = JSON.parse_string(header.get_string_from_utf8())
	if not result is Dictionary or not Content.valid(result):
		return {}
	for key in ["preview_bytes", "snow_bytes", "snow_raw", "mud_bytes", "mud_raw"]:
		var size: Variant = result.get(key, 0)
		if not Content._number(size) or size < 0 or size > MAX_BYTES or int(size) != size:
			return {}
	var preview_len := int(result.get("preview_bytes", 0))
	var snow_len := int(result.get("snow_bytes", 0))
	var snow_raw := int(result.get("snow_raw", 0))
	var mud_len := int(result.get("mud_bytes", 0))
	var mud_raw := int(result.get("mud_raw", 0))
	if preview_len not in [0, PREVIEW_BYTES] or snow_raw > 32 * 1024 * 1024 or (snow_len == 0) != (snow_raw == 0):
		return {}
	if mud_raw > 32 * 1024 * 1024 or (mud_len == 0) != (mud_raw == 0):
		return {}
	if 36 + n + preview_len + snow_len + mud_len >= f.get_length():
		return {}
	# Never trust JSON fields pretending to be binary payloads.
	for k in ["preview", "snow_data", "mud_data", "physics", "id"]:
		result.erase(k)
	var expected := f.get_buffer(32)
	result.preview = f.get_buffer(preview_len)
	if full:
		var payload: PackedByteArray = result.preview.duplicate()
		payload.append_array(f.get_buffer(f.get_length() - f.get_position()))
		if expected != _digest(header, payload):
			return {}
		result.snow_data = payload.slice(preview_len, preview_len + snow_len)
		result.mud_data = payload.slice(preview_len + snow_len, preview_len + snow_len + mud_len)
		result.physics = payload.slice(preview_len + snow_len + mud_len)
	return result


func slots() -> Array:
	var result := []
	var dir := DirAccess.open(DIR)
	if dir:
		for file in dir.get_files():
			var id := file.get_basename()
			if file.get_extension() == "world" and not _path(id).is_empty():
				var info := _read(_path(id), false)
				info["id"] = id
				result.append(info)
	result.sort_custom(func(a, b): return str(a.get("date", "")) > str(b.get("date", "")))
	return result


func capture_preview() -> void:
	_preview.clear()
	if DisplayServer.get_name() == "headless" or not _available():
		return
	var img := main.get_viewport().get_texture().get_image()
	if img == null or img.is_empty():
		return
	# Leave more room below the crop for the speedometer than above it for the toolbar.
	var w := int(minf(img.get_width(), img.get_height() * 16.0 / 9.0) * 0.68)
	var h := int(w * 9.0 / 16.0)
	if h < 1:
		return
	img = img.get_region(Rect2i((img.get_width() - w) >> 1, int((img.get_height() - h) * 0.32), w, h))
	img.resize(256, 144, Image.INTERPOLATE_BILINEAR)
	img.convert(Image.FORMAT_RGB8)
	_preview = img.get_data()


func save_world(title: String, overwrite := "") -> String:
	last_error = Loc.t("Cannot save this scene.", "Не удалось сохранить сцену.")
	var count := main.player_vehicle_count()
	if not _available() or count < 1 or count > main.MAX_VEHICLES or count > main.vehicle_slots.size():
		return ""
	var terrain := main._current_terrain_id()
	if terrain.is_empty():
		return ""
	var content := Content.new(main)
	var vehicles := []
	for i in count:
		var slot: Dictionary = main.vehicle_slots[i]
		var path := str(slot.entry.path)
		var text := main._read_asset_text(path)
		if text.is_empty():
			last_error = Loc.t("Missing vehicle • ", "Нет файла техники • ") + path.get_file()
			return ""
		var custom: Dictionary = slot.custom.duplicate(true)
		custom.panel_mask = main.sim_node.get_panel_open_mask_for(i)
		vehicles.append({"path": path, "sha": text.sha256_text(), "custom": custom,
			"package": content.vehicle_package(path), "section": main.sim_node.get_active_section_config(i),
			"crew": main.occupants.crew_to_save(i)})
	var data: PackedByteArray = main.sim_node.capture_world(count)
	if data.is_empty():
		return ""
	var raw: PackedByteArray = main.sim_node.capture_snow()
	if raw.is_empty() and main._winter.deep_active():
		last_error = Loc.t("Snow tracks exceed the save limit.", "Объём колеи превышает лимит сохранения.")
		return ""
	var snow := raw.compress(FileAccess.COMPRESSION_ZSTD) if raw.size() > 8 else PackedByteArray()
	if raw.size() > 8 and snow.is_empty():
		return ""
	var ruts: PackedByteArray = main.sim_node.capture_mud()
	var mud := ruts.compress(FileAccess.COMPRESSION_ZSTD) if ruts.size() > 8 else PackedByteArray()
	if ruts.size() > 8 and mud.is_empty():
		return ""
	var date := Time.get_datetime_string_from_system(false, true)
	title = _title(title)
	if main.app_state == Main.AppState.PLAYING and not main.replay.active and overwrite != AUTO:
		capture_preview()
	var cfg := ConfigFile.new()
	var traffic := {}
	if main.traffic != null:
		main.traffic.save_cfg(cfg)
		for k in cfg.get_section_keys("traffic"):
			traffic[k] = cfg.get_value("traffic", k)
	return _write({"format": FORMAT, "title": title if not title.is_empty() else terrain + " · " + date,
		"date": date, "terrain": terrain, "map": content.package(main.TERRAIN_CATALOG[main.loaded_terrain_idx]),
		"vehicles": vehicles, "traffic": traffic,
		"camera": {"yaw": main.cam_orbit_yaw, "pitch": main.cam_orbit_pitch, "distance": main.cam_orbit_dist},
		"winter": main.winter_mode, "snow": main.snow_depth_level, "fall": main.snowfall_level, "weather": main.weather.to_save(),
		"hour": main.time_hours, "flow": main.time_flow_enabled, "snowmen": main.snowmen.capture(),
		"preview": _preview, "physics": data, "snow_data": snow, "snow_raw": raw.size() if not snow.is_empty() else 0,
		"mud_data": mud, "mud_raw": ruts.size() if not mud.is_empty() else 0}, overwrite)


func _title(value: String) -> String:
	return value.strip_edges().replace("\n", " ").replace("\r", " ").left(48)


func _write(save: Dictionary, overwrite := "") -> String:
	last_error = Loc.t("Could not write save. Check free space.", "Не удалось записать файл. Проверьте свободное место.")
	var meta := save.duplicate()
	for k in ["preview", "physics", "snow_data", "mud_data", "id"]:
		meta.erase(k)
	meta.preview_bytes = save.preview.size()
	meta.snow_bytes = save.snow_data.size()
	meta.mud_bytes = save.mud_data.size()
	var header := JSON.stringify(meta).to_utf8_buffer()
	var payload: PackedByteArray = save.preview.duplicate()
	payload.append_array(save.snow_data)
	payload.append_array(save.mud_data)
	payload.append_array(save.physics)
	if header.size() > MAX_HEADER or 36 + header.size() + payload.size() > MAX_BYTES:
		return ""
	if DirAccess.make_dir_recursive_absolute(DIR) != OK:
		return ""
	var key := int(Time.get_unix_time_from_system() * 1000)
	while FileAccess.file_exists(_path(str(key))):
		key += 1
	var id := str(key) if overwrite.is_empty() else overwrite
	var path := _path(id)
	if path.is_empty():
		return ""
	var tmp := path + ".tmp"
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if not f:
		return ""
	f.store_32(header.size())
	f.store_buffer(header)
	f.store_buffer(_digest(header, payload))
	f.store_buffer(payload)
	f.close()
	# Validate the replacement before touching the previous slot.
	if _read(tmp, true).is_empty() or DirAccess.rename_absolute(tmp, path) != OK:
		DirAccess.remove_absolute(tmp)
		return ""
	last_error = ""
	return id


func rename_world(id: String, title: String, duplicate := false) -> String:
	var save := _read(_path(id), true)
	title = _title(title)
	if save.is_empty() or title.is_empty():
		last_error = Loc.t("Check the name and file.", "Проверьте название и файл.")
		return ""
	save.title = title
	if duplicate:
		save.date = Time.get_datetime_string_from_system(false, true)
	return _write(save, "" if duplicate else id)


func quick_save() -> void:
	var id := save_world(Loc.t("Quick save", "Быстрое сохранение"), QUICK)
	var text := last_error if id.is_empty() else Loc.t("World saved", "Мир сохранён")
	if is_open():
		_refresh_list()
		message.text = text
	else:
		main._show_hud_toast(text)


func quick_load() -> void:
	if not FileAccess.file_exists(_path(QUICK)):
		var text := Loc.t("No quick save yet.", "Быстрого сохранения пока нет.")
		if is_open():
			message.text = text
		else:
			main._show_hud_toast(text)
		return
	if not await load_world(QUICK):
		if is_open():
			message.text = last_error
		else:
			main._show_hud_toast(last_error)


func autosave() -> void:
	if not _available() or main.app_state not in [Main.AppState.PLAYING, Main.AppState.PAUSED] or is_open():
		return
	if main.app_state == Main.AppState.PLAYING:
		capture_preview()
	if save_world(Loc.t("Android autosave", "Автосохранение Android"), AUTO).is_empty():
		push_warning(last_error)


func export_file(id: String, path: String) -> bool:
	last_error = Loc.t("Export failed.", "Ошибка экспорта.")
	if _path(id).is_empty() or _read(_path(id), true).is_empty() or path.is_empty():
		return false
	if not path.begins_with("content://") and path.get_extension().to_lower() != "rixworld":
		path += ".rixworld"
	var bytes := FileAccess.get_file_as_bytes(_path(id))
	var f := FileAccess.open(path, FileAccess.WRITE)
	if not f:
		return false
	var ok := f.store_buffer(bytes)
	f.close()
	if ok:
		last_error = ""
	return ok


func import_file(path: String) -> String:
	last_error = Loc.t("Damaged or incompatible world.", "Мир повреждён или несовместим.")
	var save := _read(path, true)
	if save.is_empty() or not _snow_valid(save):
		return ""
	return _write(save)


func _snow_valid(save: Dictionary) -> bool:
	if not save.mud_data.is_empty():
		var ruts: PackedByteArray = save.mud_data.decompress(int(save.mud_raw), FileAccess.COMPRESSION_ZSTD)
		if ruts.size() != save.mud_raw or not main.sim_node.validate_mud(ruts):
			return false
	if save.snow_data.is_empty():
		return true
	var bytes: PackedByteArray = save.snow_data.decompress(int(save.snow_raw), FileAccess.COMPRESSION_ZSTD)
	return save.winter and save.snow > 0 and bytes.size() == save.snow_raw and main.sim_node.validate_snow(bytes)


func _terrain_index(id: String) -> int:
	for i in main.TERRAIN_CATALOG.size():
		var entry: Dictionary = main.TERRAIN_CATALOG[i]
		if str(entry.get("id", "")) != id:
			continue
		var raw := str(entry.get("heightmap_r16", ""))
		var png := str(entry.get("heightmap", ""))
		if not raw.is_empty():
			var size: Array = entry.get("heightmap_size", [])
			var f := FileAccess.open(raw, FileAccess.READ)
			if not f or size.size() < 2 or f.get_length() < int(size[0]) * int(size[1]) * 2:
				return -1
		elif not png.is_empty():
			if not FileAccess.file_exists(png) or Image.new().load_png_from_buffer(FileAccess.get_file_as_bytes(png)) != OK:
				return -1
		return i
	return -1


func inspect_world(id: String) -> Dictionary:
	var save := _read(_path(id), true)
	var error := Loc.t("Damaged or incompatible save.", "Сохранение повреждено или несовместимо.")
	if save.is_empty() or not _snow_valid(save):
		return {"ok": false, "report": error}
	var content := Content.new(main)
	var m := content.find_map(save)
	var terrain := int(m.index)
	if terrain >= 0 and _terrain_index(str(main.TERRAIN_CATALOG[terrain].id)) < 0:
		terrain = -1
		m.state = "missing"
	var map_info := Content.describe(save.get("map", {}), save.terrain, m.state)
	map_info.title = Loc.t("Map", "Карта") + "   /   " + map_info.title
	var items := [map_info]
	var resolved := []
	var seen := {}
	var manual := false
	for v in save.vehicles:
		var spec := content.resolve(v)
		var pack: Dictionary = v.get("package", {})
		var filename: String = v.path.get_file()
		var item := Content.describe(pack, filename, spec.state)
		if not pack.is_empty():
			item.detail += "   ·   " + filename
		if item not in items:
			items.append(item)
		if spec.state == "ok":
			resolved.append(spec)
		elif pack.get("source") == "zip" or pack.is_empty():
			manual = true
	var ok: bool = terrain >= 0 and resolved.size() == save.vehicles.size()
	var hints := PackedStringArray()
	if not ok:
		if manual or save.get("map", {}).get("source") == "zip":
			hints.append(Loc.t("Ask the author for the original ZIP and import it in Mods. Worlds contain no mod archives.",
				"Попросите у автора исходный ZIP и установите через «Моды». Архивы модов в мир не входят."))
		hints.append(Loc.t("Install the indicated versions, then retry. The current world is unchanged.",
			"Установите указанные версии и повторите загрузку. Текущий мир сохранит своё состояние."))
	var lines := PackedStringArray()
	for item in items:
		lines.append("%s   %s   %s" % [item.status, item.title, item.detail])
	lines.append_array(hints)
	return {"ok": ok, "items": items, "hints": hints, "report": "\n".join(lines), "save": save, "terrain": terrain, "resolved": resolved}


func load_world(id: String) -> bool:
	last_error = Loc.t("Cannot load this world right now.", "Сейчас нельзя загрузить мир.")
	if not _available() or _path(id).is_empty() or main.replay.active:
		return false
	var check := inspect_world(id)
	if not check.ok:
		last_error = check.report
		return false
	var save: Dictionary = check.save
	var terrain: int = check.terrain
	var resolved: Array = check.resolved
	last_error = Loc.t("Damaged or incompatible save.", "Сохранение повреждено или несовместимо.")
	if main.traffic != null:
		main.traffic.discard_scan()
	if not main.sim_node.restore_world(save.physics, resolved):
		return false
	restoring = true
	if is_open():
		dialog.hide()
	if main.world_editor != null and main.world_editor.active:
		main.world_editor.close()
	main._begin_loading(terrain)
	main.sim_node.set_paused(true)

	# Native validation succeeded. Drop old traffic indices before unloading the map.
	if main.traffic != null:
		main.traffic.reindex()
	# The previous actor no longer exists. Keep the saved parking brake.
	main.keyboard_handbrake = false
	main._prepare_vehicle_change()
	main._pending_spawn_at_freecam = false
	main.move_vehicle_mode = false
	main.physics_frozen = false
	var active := main.sim_node.get_active_vehicle_index()
	if main.is_walking:
		main.exit_walk_mode(active)
	main._clear_all_vehicle_slots()
	main.selected_terrain_idx = terrain
	main.winter_mode = bool(save.winter)
	main.snow_depth_level = clampi(int(save.snow), 0, 3)
	main.weather.from_save(save.get("weather"))
	if not save.has("weather"):
		main.snowfall_level = clampi(int(save.fall), 0, 2)
	main.time_flow_enabled = bool(save.flow)
	main.set_time_hours(float(save.hour), false)
	main.physics_detail = main.sim_node.get_physics_detail()
	await main._loading_step(0.02, Loc.t("Restoring world", "Восстановление мира"))
	await main._load_selected_terrain()
	var snow_ok := true
	if not save.snow_data.is_empty():
		var raw: PackedByteArray = save.snow_data.decompress(int(save.snow_raw), FileAccess.COMPRESSION_ZSTD)
		snow_ok = main.sim_node.restore_snow(raw)
		main._winter.restore_live_snow()
	if not save.mud_data.is_empty() and main.sim_node.restore_mud(save.mud_data.decompress(int(save.mud_raw), FileAccess.COMPRESSION_ZSTD)):
		main._mud.restore_live()
	main.snowmen.restore(save.get("snowmen"))
	for i in resolved.size():
		await main._loading_step(0.9 + 0.08 * i / resolved.size(),
				Loc.t("Vehicle ", "Техника ") + "%d / %d" % [i + 1, resolved.size()])
		main.vehicle_slots.append(main._build_visual_slot(i, resolved[i].entry))
		main.occupants.crew_from_save(i, save.vehicles[i].get("crew"))
	for i in resolved.size():
		main.apply_vehicle_custom_for(i, save.vehicles[i].custom)
	main.selected_vehicle_idx = resolved[active].family
	main.selected_config_idx = resolved[active].config
	main.pending_vehicle_idx = main.selected_vehicle_idx
	main.pending_config_idx = main.selected_config_idx
	main.camera_mode = Main.View.ORBIT
	main.cam_orbit_yaw = 0.0
	main.cam_orbit_pitch = 0.22
	main._sync_active_vehicle_settings(false, true)
	var camera: Dictionary = save.get("camera", {})
	main.cam_orbit_yaw = wrapf(float(camera.get("yaw", 0.0)), -PI, PI)
	main.cam_orbit_pitch = clampf(float(camera.get("pitch", 0.22)), -1.5, 1.5)
	main.cam_orbit_dist = clampf(float(camera.get("distance", main.cam_orbit_dist)), Main.CAM_DIST_MIN, Main.CAM_DIST_MAX)
	main._update_all_vehicle_visuals()
	main.missions_mode = false
	if main.missions != null:
		main.missions.on_map_loaded(false)
	if main.traffic != null:
		if save.has("traffic") and not save.traffic.is_empty():
			var cfg := ConfigFile.new()
			main.traffic.save_cfg(cfg)
			for k in cfg.get_section_keys("traffic"):
				if save.traffic.has(k):
					cfg.set_value("traffic", k, save.traffic[k])
			main.traffic.load_cfg(cfg)
		main.traffic.on_map_loaded()
	main._update_all_dummy_visuals()
	main.loading_screen.finish()
	main.loading_async = false
	restoring = false
	main._set_app_state(Main.AppState.PLAYING)
	if not snow_ok:
		main._show_hud_toast(Loc.t("Snow grid changed. Tracks could not be restored.", "Сетка снега изменилась. Восстановить колею не удалось."))
	last_error = ""
	return true


func _button(parent: Control, text: String, action: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size.y = 46
	button.pressed.connect(action)
	parent.add_child(button)
	RixofUI.style_button(button)
	return button


func setup() -> void:
	var menu := main.main_menu_panel.get_node("VBox") as VBoxContainer
	var pause := main.pause_panel.get_node("VBox") as VBoxContainer
	menu.add_theme_constant_override("separation", 6)
	menu.get_node("MenuGap").custom_minimum_size.y = 12
	menu_button = _button(menu, "", open.bind(false))
	menu_button.name = "BtnWorlds"
	menu.move_child(menu_button, menu.get_node("BtnPlay").get_index() + 1)
	RixofUI.style_sidebar_item(menu_button, false)
	pause_button = _button(pause, "", open.bind(true))
	pause_button.name = "BtnWorlds"
	pause_button.custom_minimum_size.y = 50
	Glyph.attach(pause_button, "save")
	pause.move_child(pause_button, pause.get_node("BtnResume").get_index() + 1)
	refresh_labels()


func refresh_labels() -> void:
	if menu_button:
		menu_button.text = Loc.t("MY WORLDS", "МОИ МИРЫ")
		pause_button.text = Loc.t("SAVE / LOAD WORLD", "СОХРАНИТЬ / ЗАГРУЗИТЬ МИР")


func is_open() -> bool:
	return is_instance_valid(dialog) and dialog.visible


func _shortcut(text: String, action: Callable) -> void:
	var btn := _button(dialog.header, text, action)
	btn.add_theme_font_size_override("font_size", 15)
	dialog.header.move_child(btn, dialog.close_button.get_index())


func open(can_save: bool) -> void:
	if is_open():
		return
	dialog = main.show_modal(Loc.t("My worlds", "Мои миры"), Vector2(1072, 620))
	var from_pause := main.pause_panel.visible
	main.pause_panel.hide()
	dialog.dismissed.connect(func():
		if from_pause and not restoring and main.app_state == Main.AppState.PAUSED:
			main.pause_panel.show()
			pause_button.grab_focus())
	var box := dialog.body
	_can_save = can_save and _available()
	if _available():
		if _can_save:
			_shortcut(Loc.t("Quick save", "Быстро сохранить"), quick_save)
		_shortcut(Loc.t("Quick load", "Быстро загрузить"), quick_load)
		_shortcut(Loc.t("Import .rixworld", "Импорт .rixworld"), _pick_file.bind(""))
	if _can_save:
		var bar := HBoxContainer.new()
		bar.add_theme_constant_override("separation", 10)
		box.add_child(bar)
		title_edit = LineEdit.new()
		title_edit.placeholder_text = Loc.t("Name this world (optional)", "Название мира (необязательно)")
		title_edit.max_length = 48
		title_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		RixofUI.style_input(title_edit)
		bar.add_child(title_edit)
		title_edit.text_submitted.connect(func(_value): _save_pressed())
		var save := _button(bar, Loc.t("SAVE NEW", "СОХРАНИТЬ МИР"), _save_pressed)
		RixofUI.style_accent_button(save)
	message = Label.new()
	message.add_theme_font_size_override("font_size", 15)
	message.add_theme_color_override("font_color", Color("b4bdc9"))
	message.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	message.max_lines_visible = 3
	box.add_child(message)
	var scroll := Modal.scroll_area(box)
	rows = VBoxContainer.new()
	rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rows.add_theme_constant_override("separation", 10)
	scroll.add_child(rows)
	if _available():
		_refresh_list()
	else:
		message.text = Loc.t("Worlds are available in single player.", "Миры доступны в одиночной игре.")


func _save_pressed() -> void:
	var id := save_world(title_edit.text)
	if id.is_empty():
		message.text = last_error
		return
	title_edit.clear()
	_refresh_list()
	message.text = Loc.t("World saved.", "Мир сохранён.")


func _refresh_list() -> void:
	for child in rows.get_children():
		rows.remove_child(child)
		child.queue_free()
	message.text = Loc.t("Traffic respawns. Mission progress is excluded. Shared worlds require the same mods.",
		"Трафик создаётся заново. Прогресс заданий не сохраняется. Для чужого мира нужны те же моды.")
	for info in slots():
		var id: String = info.id
		var title := str(info.get("title", Loc.t("Damaged save", "Файл повреждён")))
		var card := PanelContainer.new()
		RixofUI.style_panel(card, RixofUI.card(0.96), 14, 14, 12)
		rows.add_child(card)
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 14)
		card.add_child(row)
		var thumb := TextureRect.new()
		thumb.custom_minimum_size = Vector2(176, 99)
		thumb.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		thumb.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
		if info.has("preview") and not info.preview.is_empty():
			thumb.texture = ImageTexture.create_from_image(Image.create_from_data(256, 144, false, Image.FORMAT_RGB8, info.preview))
		else:
			var empty := Label.new()
			empty.text = Loc.t("No preview", "Без превью")
			empty.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			empty.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
			empty.add_theme_stylebox_override("normal", RixofUI.box(RixofUI.COL_GRAPHITE, 10, 0, 0, 0, 0))
			empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			thumb.add_child(empty)
			empty.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		row.add_child(thumb)
		var body := VBoxContainer.new()
		body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(body)
		var label := Label.new()
		label.text = title
		label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		label.add_theme_font_size_override("font_size", 19)
		body.add_child(label)
		var details := Label.new()
		details.text = "%s   ·   %s   ·   ×%d" % [info.get("date", ""), info.get("map", {}).get("name", info.get("terrain", "")), info.get("vehicles", []).size()]
		if int(info.get("snow_bytes", 0)) > 0 or int(info.get("mud_bytes", 0)) > 0:
			details.text += Loc.t("   ·   Snow tracks", "   ·   Колея")
		details.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		details.modulate = Color("b4c3d5")
		details.add_theme_font_size_override("font_size", 14)
		body.add_child(details)
		var actions := HBoxContainer.new()
		actions.add_theme_constant_override("separation", 8)
		var load_btn: Button
		body.add_child(actions)
		if info.has("title"):
			load_btn = _button(actions, Loc.t("Load", "Загрузить"), _confirm.bind(id, title, false))
			RixofUI.style_accent_button(load_btn)
			if id not in [QUICK, AUTO]:
				if _can_save:
					_button(actions, Loc.t("Overwrite", "Перезаписать"), _edit.bind(id, title, "overwrite"))
				_button(actions, Loc.t("Rename", "Переименовать"), _edit.bind(id, title, "rename"))
			_button(actions, Loc.t("Duplicate", "Копия"), _edit.bind(id, title, "copy"))
			_button(actions, Loc.t("Export", "Экспорт"), _pick_file.bind(id))
		var remove := _button(actions, Loc.t("Delete", "Удалить"), _confirm.bind(id, title, true))
		for btn in actions.get_children():
			btn.custom_minimum_size.y = 42
			btn.add_theme_font_size_override("font_size", 15)
			if btn != load_btn:
				RixofUI.style_button(btn, RixofUI.COL_ASPHALT, RixofUI.COL_ASPHALT_HOVER, 12, 12, 7)
		for state in ["font_color", "font_focus_color", "font_hover_color"]:
			remove.add_theme_color_override(state, RixofUI.COL_RED_HOVER)
	var empty_list := rows.get_child_count() == 0
	dialog.panel.custom_minimum_size.y = 0 if empty_list else 620
	if empty_list:
		message.text = Loc.t("Save your first world or import a .rixworld file.", "Сохраните первый мир или импортируйте файл .rixworld.") if _can_save else Loc.t("Import a .rixworld file or save a world from the pause menu.", "Импортируйте файл .rixworld или сохраните мир в меню паузы.")


func _pick_file(id: String) -> void:
	var exporting := not id.is_empty()
	var title := Loc.t("Export world", "Экспорт мира") if exporting else Loc.t("Import world", "Импорт мира")
	var filename := ""
	if exporting:
		filename = str(_read(_path(id), false).get("title", "world")).validate_filename() + ".rixworld"
	var callback := func(ok: bool, paths: PackedStringArray, _filter: int):
		if ok and not paths.is_empty():
			_file_selected.call_deferred(id, paths[0])
	var mode := DisplayServer.FILE_DIALOG_MODE_SAVE_FILE if exporting else DisplayServer.FILE_DIALOG_MODE_OPEN_FILE
	var filters := PackedStringArray(["*.rixworld ; Rixof"])
	if DisplayServer.file_dialog_show(title, "", filename, false, mode, filters, callback) == OK:
		return
	var picker := FileDialog.new()
	picker.theme = RixofUI.get_theme().duplicate()
	picker.theme.set_stylebox("panel", "FileDialog", RixofUI.box(RixofUI.COL_GRAPHITE, 18, 18, 18, 16, 16))
	picker.borderless = true
	RixofUI.style_accent_button(picker.get_ok_button())
	RixofUI.style_button(picker.get_cancel_button())
	RixofUI.style_input(picker.get_line_edit())
	picker.access = FileDialog.ACCESS_FILESYSTEM
	picker.file_mode = FileDialog.FILE_MODE_SAVE_FILE if exporting else FileDialog.FILE_MODE_OPEN_FILE
	picker.title = title
	picker.filters = filters
	picker.current_file = filename
	dialog.add_child(picker)
	picker.file_selected.connect(func(path: String): _file_selected.call_deferred(id, path))
	picker.visibility_changed.connect(func():
		if not picker.visible:
			picker.queue_free())
	picker.popup_centered_clamped(Vector2i(800, 540), 0.9)


func _file_selected(id: String, path: String) -> void:
	if not is_open():
		return
	if not id.is_empty():
		message.text = Loc.t("World exported.", "Мир экспортирован.") if export_file(id, path) else last_error
		return
	var imported := import_file(path)
	if imported.is_empty():
		message.text = last_error
		return
	_refresh_list()
	_confirm(imported, _read(_path(imported), false).title, false)


func _label(parent: Control, text: String, size := 16, tint := RixofUI.COL_TEXT) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", tint)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(label)
	return label


func _edit(id: String, title: String, action: String) -> void:
	var overwrite := action == "overwrite"
	var copying := action == "copy"
	var caption := Loc.t("Duplicate world", "Создать копию мира") if copying else Loc.t("Rename world", "Переименовать мир")
	if overwrite:
		caption = Loc.t("Overwrite this world?", "Перезаписать мир?")
	var ask := main.show_modal(caption, Vector2(580, 216))
	var edit: LineEdit
	if overwrite:
		_label(ask.body, title, 19)
		_label(ask.body, Loc.t("The current scene will replace this save.", "Текущая сцена заменит это сохранение."), 16, Color("b4bdc9"))
	else:
		edit = LineEdit.new()
		edit.max_length = 48
		edit.text = (title.left(39) + Loc.t(" (copy)", " (копия)")) if copying else title
		edit.custom_minimum_size.y = 50
		RixofUI.style_input(edit)
		ask.body.add_child(edit)
		edit.text_submitted.connect(func(_value): ask.accept())
		edit.grab_focus()
		edit.select_all()
	ask.actions(Loc.t("Overwrite", "Перезаписать") if overwrite else Loc.t("Save", "Сохранить"), overwrite)
	ask.confirmed.connect(func():
		var slot := save_world(title, id) if overwrite else rename_world(id, edit.text, copying)
		if slot.is_empty():
			message.text = last_error
		else:
			_refresh_list())


func _show_contents(ask: Modal, result: Dictionary) -> void:
	var list := VBoxContainer.new()
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list.add_theme_constant_override("separation", 8)
	Modal.scroll_area(ask.body).add_child(list)
	for item in result.get("items", []):
		var card := PanelContainer.new()
		RixofUI.style_panel(card, RixofUI.COL_ASPHALT, 2, 16, 10)
		list.add_child(card)
		var tint := Color("71d8af") if item.ready else Color("ff938c")
		RixofUI.add_edge_accent(card, "left", tint, 3)
		var row := VBoxContainer.new()
		card.add_child(row)
		var info := HBoxContainer.new()
		row.add_child(info)
		_label(info, item.title, 17)
		var status := _label(info, item.status, 15, tint)
		status.autowrap_mode = TextServer.AUTOWRAP_OFF
		status.size_flags_horizontal = Control.SIZE_SHRINK_END
		if not item.detail.is_empty():
			_label(row, item.detail, 15, Color("b4bdc9"))
	for hint in result.get("hints", [result.report]):
		_label(list, hint, 16, Color("ffc477"))
	if result.ok:
		_label(ask.body, Loc.t("Unsaved changes will be lost.", "Несохранённые изменения будут потеряны."), 16, Color("ffc477"))
	ask.actions(Loc.t("Load", "Загрузить"), false, result.ok)


func _confirm(id: String, title: String, remove: bool) -> void:
	var ask: Modal
	if remove:
		ask = main.show_modal(Loc.t("Delete world?", "Удалить мир?"), Vector2(560, 216), "trash")
		_label(ask.body, title, 19)
		_label(ask.body, Loc.t("This cannot be undone.", "Это действие нельзя отменить."), 16, Color("b4bdc9"))
		ask.actions(Loc.t("Delete", "Удалить"), true)
	else:
		ask = main.show_modal(Loc.t("World contents", "Состав мира"), Vector2(890, 470))
		_label(ask.body, title, 19)
		_show_contents(ask, inspect_world(id))
	ask.confirmed.connect(func():
		if remove:
			if DirAccess.remove_absolute(_path(id)) == OK:
				_refresh_list()
			else:
				message.text = Loc.t("Could not delete save.", "Не удалось удалить сохранение.")
		elif not await load_world(id):
			message.text = last_error)
