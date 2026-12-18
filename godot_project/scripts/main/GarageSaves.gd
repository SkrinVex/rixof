extends RefCounted
## Garage saves: the player's tuned builds (vehicle + config + variant, paint / skin, removed
## parts, tyre type, tuning sliders) with a screenshot, kept in user://garage_saves.json.
## Works for any vehicle or mod: a build points at its config file path; when that mod is gone
## the save stays listed (marked missing) until the player deletes it.

const FILE := "user://garage_saves.json"
const THUMB_DIR := "user://garage_saves"
const VERSION := 1
const MAX_SAVES := 200

var main: Node
var saves: Array = []   # newest first


func _init(m: Node) -> void:
	main = m
	load_all()


func load_all() -> void:
	saves.clear()
	if not FileAccess.file_exists(FILE):
		return
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(FILE))
	if data is Dictionary and data.get("saves") is Array:
		for s in data["saves"]:
			if s is Dictionary and not str(s.get("id", "")).is_empty():
				saves.append(s)


func _write() -> void:
	var f := FileAccess.open(FILE, FileAccess.WRITE)
	if f == null:
		push_warning("[Garage] cannot write " + FILE)
		return
	f.store_string(JSON.stringify({"version": VERSION, "saves": saves}, "\t"))
	f.close()


func get_save(id: String) -> Dictionary:
	for s in saves:
		if str(s["id"]) == id:
			return s
	return {}


## Catalog position of a save's vehicle: [v_idx, c_idx] or [] when the vehicle / mod is gone.
func resolve(s: Dictionary) -> Array:
	var path := str(s.get("config_path", ""))
	var fam_label := str(s.get("family", ""))
	var cfg_label := str(s.get("config", ""))
	var fallback: Array = []
	for vi in main.VEHICLE_CATALOG.size():
		var cfgs: Array = main.VEHICLE_CATALOG[vi].get("configs", [])
		for ci in cfgs.size():
			if str(cfgs[ci].get("path", "")) == path:
				return [vi, ci]
			if fallback.is_empty() and str(main.VEHICLE_CATALOG[vi].get("label", "")) == fam_label and str(cfgs[ci].get("label", "")) == cfg_label:
				fallback = [vi, ci]
	return fallback


## Everything the player changed on the active vehicle.
func capture_active() -> Dictionary:
	var sim: Node = main.sim_node
	var ai: int = sim.get_active_vehicle_index()
	if ai < 0 or ai >= main.vehicle_slots.size():
		return {}
	var slot: Dictionary = main.vehicle_slots[ai]
	var entry: Dictionary = slot.get("entry", {})
	var vi: int = main.selected_vehicle_idx
	var fam: Dictionary = main.VEHICLE_CATALOG[vi] if vi >= 0 and vi < main.VEHICLE_CATALOG.size() else {}
	var tune: Dictionary = sim.get_vehicle_tuning()
	var custom: Dictionary = slot.get("custom", {}).duplicate(true)
	var tyre_info: Dictionary = sim.get_tyre_info() if sim.has_method("get_tyre_info") else {}
	custom["tyre_kind"] = int(tyre_info.get("kind", custom.get("tyre_kind", 0)))
	return {
		"family": str(fam.get("label", sim.get_vehicle_name())),
		"config": str(entry.get("label", "")),
		"config_path": str(entry.get("path", "")),
		"section": main._effective_section_config(entry),
		"drivetrain": str(entry.get("drivetrain", "")),
		"custom": custom,
		"tuning": {
			"power": float(tune.get("power_mul", 1.0)),
			"grip": float(tune.get("grip_mul", 1.0)),
			"susp": float(tune.get("susp_stiff_mul", 1.0)),
			"ride_h": float(tune.get("ride_height_m", 0.0)),
			"psi": float(sim.get_tyre_pressure()),
		},
	}


func default_name() -> String:
	var b := capture_active()
	var base := str(b.get("config", ""))
	if base.is_empty():
		base = str(b.get("family", "Vehicle"))
	var n := 1
	for s in saves:
		if str(s.get("name", "")).begins_with(base):
			n += 1
	return base if n == 1 else "%s #%d" % [base, n]


## Saves the active vehicle as a new build (or over `overwrite_id`). Returns the save id.
func save_active(save_name: String, overwrite_id := "") -> String:
	var b := capture_active()
	if b.is_empty():
		return ""
	var id := overwrite_id
	var old := get_save(id) if not id.is_empty() else {}
	if old.is_empty():
		id = "%d_%d" % [int(Time.get_unix_time_from_system()), randi() % 100000]
		if saves.size() >= MAX_SAVES:
			return ""
	b["id"] = id
	b["name"] = save_name.strip_edges() if not save_name.strip_edges().is_empty() else default_name()
	b["created"] = int(old.get("created", Time.get_unix_time_from_system()))
	b["updated"] = int(Time.get_unix_time_from_system())
	b["thumb"] = str(old.get("thumb", ""))
	if old.is_empty():
		saves.insert(0, b)
	else:
		saves[saves.find(old)] = b
	_write()
	_capture_thumb(id)
	return id


func rename(id: String, new_name: String) -> void:
	var s := get_save(id)
	if s.is_empty() or new_name.strip_edges().is_empty():
		return
	s["name"] = new_name.strip_edges().left(48)
	_write()


func delete(id: String) -> void:
	var s := get_save(id)
	if s.is_empty():
		return
	var th := str(s.get("thumb", ""))
	if not th.is_empty() and FileAccess.file_exists(th):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(th))
	saves.erase(s)
	_write()


## Screenshot of the game view without the UI for the save card.
func _capture_thumb(id: String) -> void:
	if DisplayServer.get_name() == "headless":
		return
	var ui: CanvasLayer = main.get_node_or_null("UILayer")
	var was := ui.visible if ui != null else false
	if ui != null:
		ui.visible = false
	await RenderingServer.frame_post_draw
	var img: Image = main.get_viewport().get_texture().get_image()
	if ui != null:
		ui.visible = was
	if img == null or img.is_empty():
		return
	# Centre crop to 16:9 around the car and shrink to a card-sized picture.
	var w := img.get_width()
	var h := img.get_height()
	var cw := mini(w, int(h * 16.0 / 9.0))
	var ch := mini(h, int(cw * 9.0 / 16.0))
	img = img.get_region(Rect2i((w - cw) / 2, (h - ch) / 2, cw, ch))
	img.resize(384, 216, Image.INTERPOLATE_BILINEAR)
	DirAccess.make_dir_recursive_absolute(THUMB_DIR)
	var s := get_save(id)
	if s.is_empty():
		return
	var old := str(s.get("thumb", ""))
	if not old.is_empty():
		main.texture_cache.erase(old)
		if FileAccess.file_exists(old):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(old))
	var path := THUMB_DIR.path_join("%s_%d.jpg" % [id, Time.get_ticks_msec()])
	img.save_jpg(path, 0.86)
	s["thumb"] = path
	_write()
	if main.has_method("_on_garage_saves_changed"):
		main._on_garage_saves_changed()


## Loads a build: replaces the active vehicle (or spawns a new one) and applies the look + tuning.
func load_save(id: String, spawn_new := false) -> bool:
	var s := get_save(id)
	if s.is_empty():
		return false
	var at := resolve(s)
	if at.is_empty():
		main._show_hud_toast(Loc.t("This vehicle is not installed", "Эта машина не установлена"))
		return false
	var vi: int = at[0]
	var ci: int = at[1]
	var entry: Dictionary = main._get_config_entry(vi, ci)
	var secs: PackedStringArray = main._get_section_configs(entry)
	var sec := str(s.get("section", ""))
	if secs.size() > 1 and secs.has(sec):
		main._set_section_config_choice(entry, "" if str(secs[0]) == sec else sec)
	var ok: bool = main._spawn_additional_vehicle(vi, ci) if spawn_new else main._replace_active_vehicle(vi, ci)
	if not ok:
		return false
	apply_to_active(s)
	return true


func apply_to_active(s: Dictionary) -> void:
	var sim: Node = main.sim_node
	var ai: int = sim.get_active_vehicle_index()
	var custom: Dictionary = (s.get("custom", {}) as Dictionary).duplicate(true)
	if ai >= 0 and ai < main.vehicle_slots.size():
		main.apply_vehicle_custom_for(ai, custom)
		main.vehicle_slots[ai]["custom"] = custom
		if main.mp_client != null and main.mp_client.in_room:
			main.mp_client.send_vehicle_custom(custom)
	var t: Dictionary = s.get("tuning", {})
	sim.set_vehicle_tuning(float(t.get("power", 1.0)), float(t.get("grip", 1.0)), float(t.get("susp", 1.0)), float(t.get("ride_h", 0.0)))
	if t.has("psi"):
		sim.set_tyre_pressure(float(t["psi"]))
	if sim.has_method("set_tyre_kind"):
		sim.set_tyre_kind(int(custom.get("tyre_kind", 0)))
	main._show_hud_toast(Loc.t("Loaded: ", "Загружено: ") + str(s.get("name", "")), 1.8)


# --------------------------------------------------------------------- texts for the garage UI

static func tyre_name(kind: int) -> String:
	return [Loc.t("Standard", "Обычные"), Loc.t("Winter", "Зимние"), Loc.t("Studded", "Шипованные")][clampi(kind, 0, 2)]


static func finish_name(i: int) -> String:
	return [Loc.t("Gloss", "Глянец"), Loc.t("Metallic", "Металлик"), Loc.t("Matte", "Мат"), Loc.t("Chrome", "Хром")][clampi(i, 0, 3)]


static func date_text(unix: int) -> String:
	var d := Time.get_datetime_dict_from_unix_time(unix + int(Time.get_time_zone_from_system().get("bias", 0)) * 60)
	return "%02d.%02d.%d %02d:%02d" % [d["day"], d["month"], d["year"], d["hour"], d["minute"]]


## Short card subtitle: "Config  |  colour / skin  |  tyres".
func card_subtitle(s: Dictionary) -> String:
	var parts: Array = []
	var c := str(s.get("config", ""))
	if not c.is_empty():
		parts.append(c)
	var cu: Dictionary = s.get("custom", {})
	if not str(cu.get("skin", "")).is_empty():
		parts.append(Loc.t("skin", "скин"))
	elif cu.has("paint") and float((cu["paint"] as Array)[3] if (cu["paint"] as Array).size() > 3 else 1.0) > 0.01:
		parts.append(finish_name(int(cu.get("finish", 0))).to_lower())
	if int(cu.get("tyre_kind", 0)) != 0:
		parts.append(tyre_name(int(cu["tyre_kind"])).to_lower())
	return "  |  ".join(parts)


## Key/value rows for the details panel.
func detail_rows(s: Dictionary) -> Array:
	var rows: Array = []
	rows.append([Loc.t("VEHICLE", "МАШИНА"), str(s.get("family", ""))])
	rows.append([Loc.t("CONFIG", "КОНФИГУРАЦИЯ"), str(s.get("config", ""))])
	if not str(s.get("section", "")).is_empty():
		rows.append([Loc.t("VARIANT", "ВАРИАНТ"), str(s["section"]).replace("_", " ")])
	var cu: Dictionary = s.get("custom", {})
	if not str(cu.get("skin", "")).is_empty():
		rows.append([Loc.t("SKIN", "СКИН"), str(cu["skin"])])
	if cu.has("paint") and (cu["paint"] as Array).size() >= 3:
		var p: Array = cu["paint"]
		var strength := float(p[3]) if p.size() > 3 else 1.0
		if strength > 0.01:
			rows.append([Loc.t("PAINT", "ЦВЕТ"), "#%s  %s" % [Color(float(p[0]), float(p[1]), float(p[2])).to_html(false).to_upper(), finish_name(int(cu.get("finish", 0)))]])
		else:
			rows.append([Loc.t("PAINT", "ЦВЕТ"), Loc.t("Factory", "Заводской")])
	var hidden: Array = cu.get("hidden_parts", [])
	if not hidden.is_empty():
		rows.append([Loc.t("REMOVED PARTS", "СНЯТО ДЕТАЛЕЙ"), str(hidden.size())])
	var t: Dictionary = s.get("tuning", {})
	rows.append([Loc.t("TYRES", "ШИНЫ"), "%s  |  %d PSI" % [tyre_name(int(cu.get("tyre_kind", 0))), int(round(float(t.get("psi", 34.0))))]])
	rows.append([Loc.t("ENGINE POWER", "МОЩНОСТЬ"), "%d%%" % int(round(float(t.get("power", 1.0)) * 100.0))])
	rows.append([Loc.t("TYRE GRIP", "СЦЕПЛЕНИЕ"), "%d%%" % int(round(float(t.get("grip", 1.0)) * 100.0))])
	rows.append([Loc.t("SUSPENSION", "ПОДВЕСКА"), "%d%%" % int(round(float(t.get("susp", 1.0)) * 100.0))])
	rows.append([Loc.t("RIDE HEIGHT", "КЛИРЕНС"), "%+d mm" % int(round(float(t.get("ride_h", 0.0)) * 1000.0)) if not Loc.is_ru() else "%+d мм" % int(round(float(t.get("ride_h", 0.0)) * 1000.0))])
	rows.append([Loc.t("SAVED", "СОХРАНЕНО"), date_text(int(s.get("updated", s.get("created", 0))))])
	return rows
