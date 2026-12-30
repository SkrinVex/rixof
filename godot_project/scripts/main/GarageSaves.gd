extends RefCounted
## Garage saves: the player's tuned builds (vehicle + config + variant, paint / skin, removed
## parts, tyre type, tuning sliders) with a screenshot, kept in user://garage_saves.json.
## Works for any vehicle or mod: a build points at its config file path; when that mod is gone
## the save stays listed (marked missing) until the player deletes it.

const LocalJson := preload("res://scripts/main/LocalJson.gd")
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


func _write(updated: Array) -> bool:
	if not LocalJson.write(FILE, {"version": VERSION, "saves": updated}, "\t"):
		return false
	saves = updated
	return true


func _remove_thumb(path: String) -> void:
	if path.get_base_dir() != THUMB_DIR or path.get_extension() != "jpg":
		return
	main.texture_cache.erase(path)
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)


func _save_thumb(id: String, img: Image) -> String:
	DirAccess.make_dir_recursive_absolute(THUMB_DIR)
	var path := THUMB_DIR.path_join("%s_%d.jpg" % [id.validate_filename(), Time.get_ticks_usec()])
	if FileAccess.file_exists(path):
		return ""
	if img.save_jpg(path, 0.86) != OK:
		_remove_thumb(path)
		return ""
	return path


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
	# Shared builds come from another device: the same mod lives under another folder there,
	# so after the exact path try the mod id + config file, then the visible names.
	var fam_id := str(s.get("family_id", ""))
	var cfg_file := str(s.get("config_file", ""))
	var by_file: Array = []
	var fallback: Array = []
	for vi in main.VEHICLE_CATALOG.size():
		var fam: Dictionary = main.VEHICLE_CATALOG[vi]
		var cfgs: Array = fam.get("configs", [])
		for ci in cfgs.size():
			var cpath := str(cfgs[ci].get("path", ""))
			if cpath == path and not path.is_empty():
				return [vi, ci]
			if by_file.is_empty() and not cfg_file.is_empty() and cpath.get_file() == cfg_file \
					and (fam_id.is_empty() or str(fam.get("id", "")) == fam_id or str(fam.get("label", "")) == fam_label):
				by_file = [vi, ci]
			if fallback.is_empty() and str(fam.get("label", "")) == fam_label and str(cfgs[ci].get("label", "")) == cfg_label:
				fallback = [vi, ci]
	return by_file if not by_file.is_empty() else fallback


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
	var h_raw: Dictionary = (tune.get("handling", {}) as Dictionary).duplicate()
	h_raw["ev_wheelie"] = bool(slot.get("ev_wheelie", false))
	var custom: Dictionary = slot.get("custom", {}).duplicate(true)
	var tyre_info: Dictionary = sim.get_tyre_info() if sim.has_method("get_tyre_info") else {}
	custom["tyre_kind"] = int(tyre_info.get("kind", custom.get("tyre_kind", 0)))
	return {
		"family": str(fam.get("label", sim.get_vehicle_name())),
		"family_id": str(fam.get("id", "")),
		"config_file": str(entry.get("path", "")).get_file(),
		"config": str(entry.get("label", "")),
		"config_path": str(entry.get("path", "")),
		"section": main._effective_section_config(entry),
		"drivetrain": str(entry.get("drivetrain", "")),
		"custom": custom,
		"tuning": {
			"handling": ConfiguratorUI.clean_handling(h_raw),
			"power": float(tune.get("power_mul", 1.0)),
			"grip": float(tune.get("grip_mul", 1.0)),
			"susp": float(tune.get("susp_stiff_mul", 1.0)),
			"ride_h": float(tune.get("ride_height_m", 0.0)),
			"suspension": SuspensionPage.clean(tune.get("suspension", {})),
			"psi": float(sim.get_tyre_pressure()),
			"wheel_psi": _capture_wheel_psi(sim),
		},
	}


static func _capture_wheel_psi(sim: Node) -> Array:
	var out: Array = []
	if sim != null and sim.has_method("get_wheel_pressure_info"):
		for wd in sim.get_wheel_pressure_info():
			if wd is Dictionary:
				out.append(float((wd as Dictionary).get("psi", sim.get_tyre_pressure())))
	return out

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
	var updated := saves.duplicate()
	if old.is_empty():
		updated.insert(0, b)
	else:
		updated[updated.find(old)] = b
	if not _write(updated):
		return ""
	_capture_thumb(id)
	return id


func _update_field(s: Dictionary, field: String, value: String) -> bool:
	var updated := saves.duplicate()
	var index := updated.find(s)
	if index < 0:
		return false
	updated[index] = s.duplicate()
	updated[index][field] = value
	return _write(updated)


func rename(id: String, new_name: String) -> bool:
	var s := get_save(id)
	if s.is_empty() or new_name.strip_edges().is_empty():
		return false
	return _update_field(s, "name", new_name.strip_edges().left(48))


func delete(id: String) -> bool:
	var s := get_save(id)
	if s.is_empty():
		return false
	var updated := saves.duplicate()
	updated.erase(s)
	if not _write(updated):
		return false
	_remove_thumb(str(s.get("thumb", "")))
	return true


## Screenshot of the game view without the UI for the save card.
func _capture_thumb(id: String) -> void:
	if DisplayServer.get_name() == "headless":
		return
	var ui: CanvasLayer = main.get_node_or_null("UILayer")
	var was := ui.visible if ui != null else false
	if ui != null:
		ui.visible = false
	await RenderingServer.frame_post_draw
	if not is_instance_valid(main):      # the game was closed during this frame
		return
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
	var s := get_save(id)
	if s.is_empty():
		return
	var path := _save_thumb(id, img)
	if path.is_empty():
		return
	if not _update_field(s, "thumb", path):
		_remove_thumb(path)
		return
	_remove_thumb(str(s.get("thumb", "")))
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
		if not custom.has("cabin"): # saved before cabin accessories existed
			custom["cabin"] = main.vehicle_slots[ai].custom.get("cabin", {})
		if not custom.has("plates"): # and before number plates
			custom["plates"] = main.vehicle_slots[ai].custom.get("plates", {})
		main.apply_vehicle_custom_for(ai, custom)
		main.vehicle_slots[ai]["custom"] = custom
		if main.mp_client != null and main.mp_client.in_room:
			main.mp_client.send_vehicle_custom(custom)
	var t: Dictionary = s.get("tuning", {})
	sim.set_vehicle_tuning(float(t.get("power", 1.0)), float(t.get("grip", 1.0)), NAN, NAN)
	sim.set_vehicle_suspension(_suspension_of(t))
	var h_clean := ConfiguratorUI.clean_handling(t.get("handling", {}))
	sim.set_vehicle_handling(h_clean)
	if ai >= 0 and ai < main.vehicle_slots.size():
		main.vehicle_slots[ai]["ev_wheelie"] = bool(h_clean.get("ev_wheelie", false))
	main._refresh_wheelie_allowed()
	main._refresh_quick_air_btn()
	if t.has("psi"):
		sim.set_tyre_pressure(float(t["psi"]))
	if t.get("wheel_psi") is Array and sim.has_method("set_wheel_tyre_pressure"):
		var wps: Array = t["wheel_psi"]
		for wi in range(wps.size()):
			sim.set_wheel_tyre_pressure(wi, float(wps[wi]))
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
	var fitted: Dictionary = cu.parts if cu.get("parts") is Dictionary else {}
	fitted = fitted.duplicate()
	for slot_id in fitted.keys():
		if str(fitted[slot_id]) in ["stock", "none"]:
			fitted.erase(slot_id)
	if not fitted.is_empty():
		rows.append([Loc.t("FITTED PARTS", "УСТАНОВЛЕНО ДЕТАЛЕЙ"), str(fitted.size())])
	var ds_ov := DashScreen.clean_override((cu.get("cabin", {}) as Dictionary).get("dash_screen", {})) if cu.get("cabin") is Dictionary else {}
	if not ds_ov.is_empty():
		var ds_parts: Array[String] = []
		if ds_ov.has("preset"):
			var p_i := int(ds_ov["preset"])
			for ch: Array in DashScreen.PRESET_CHOICES:
				if int(ch[0]) == p_i:
					ds_parts.append(Loc.t(str(ch[1]), str(ch[2])))
					break
		if ds_ov.has("accent"):
			ds_parts.append(str(ds_ov["accent"]).to_upper())
		if ds_ov.has("units"):
			ds_parts.append(str(ds_ov["units"]).to_upper())
		if not ds_parts.is_empty():
			rows.append([Loc.t("DISPLAY", "ДИСПЛЕЙ"), " · ".join(ds_parts)])
	var t: Dictionary = s.get("tuning", {})
	rows.append([Loc.t("TYRES", "ШИНЫ"), "%s  |  %d PSI" % [tyre_name(int(cu.get("tyre_kind", 0))), int(round(float(t.get("psi", 34.0))))]])
	rows.append([Loc.t("ENGINE POWER", "МОЩНОСТЬ"), "%d%%" % int(round(float(t.get("power", 1.0)) * 100.0))])
	rows.append([Loc.t("TYRE GRIP", "СЦЕПЛЕНИЕ"), "%d%%" % int(round(float(t.get("grip", 1.0)) * 100.0))])
	var springs := _suspension_of(t)
	rows.append([Loc.t("SUSPENSION", "ПОДВЕСКА"), SuspensionPage.summary(springs)])
	rows.append([Loc.t("RIDE HEIGHT", "КЛИРЕНС"), SuspensionPage.height_text(springs)])
	var handling := ConfiguratorUI.clean_handling(t.get("handling", {}))
	for key in handling:
		if key == "ev_unlock":
			if bool(handling[key]):
				rows.append([Loc.t("EV CONTROLLER", "КОНТРОЛЛЕР EV"), Loc.t("Unlocked", "Разблокирован")])
			continue
		if key == "ev_wheelie":
			if bool(handling[key]):
				rows.append([Loc.t("EV WHEELIE", "ВИЛЛИ (EV)"), Loc.t("Enabled", "Вкл")])
			continue
		if not ConfiguratorUI.HANDLING.has(key):
			continue
		var spec: Array = ConfiguratorUI.HANDLING[key]
		var pct := roundi(float(handling[key]) * 100.0)
		if pct != spec[3]:
			var text := "%d / %d" % [pct, 100 - pct] if key == "brake_front" else "%d%%" % pct
			rows.append([Loc.tr_text(spec[0]).to_upper(), text])
	rows.append([Loc.t("SAVED", "СОХРАНЕНО"), date_text(int(s.get("updated", s.get("created", 0))))])
	return rows


# ------------------------------------------------------------------ sharing (.rixbuild files)
## A shared build is one small UTF-8 JSON file, readable and safe to send in any messenger:
##   {"format": "rixof-build", "version": 1, "name", "vehicle": {family, family_id, config,
##    config_file, section, drivetrain}, "custom": {paint, skin, parts, tyres...},
##    "tuning": {...}, "thumb_jpg": "<base64 jpg>"}
## No local paths go in, so it works on any phone or PC that has the same vehicle mod.

const SHARE_EXT := "rixbuild"
const SHARE_FORMAT := "rixof-build"
const SHARE_VERSION := 1
const SHARE_MAX_BYTES := 2 * 1024 * 1024


func to_share_text(s: Dictionary) -> String:
	var out := {
		"format": SHARE_FORMAT,
		"version": SHARE_VERSION,
		"game": "Rixof",
		"name": str(s.get("name", "")),
		"created": int(s.get("created", Time.get_unix_time_from_system())),
		"vehicle": {
			"family": str(s.get("family", "")),
			"family_id": str(s.get("family_id", "")),
			"config": str(s.get("config", "")),
			"config_file": str(s.get("config_file", str(s.get("config_path", "")).get_file())),
			"section": str(s.get("section", "")),
			"drivetrain": str(s.get("drivetrain", "")),
		},
		"custom": s.get("custom", {}),
		"tuning": s.get("tuning", {}),
	}
	var th := str(s.get("thumb", ""))
	if not th.is_empty() and FileAccess.file_exists(th):
		out["thumb_jpg"] = Marshalls.raw_to_base64(FileAccess.get_file_as_bytes(th))
	return JSON.stringify(out, "\t")


## Parses a shared build. Returns {} with `error` filled on a bad file.
func parse_share_text(text: String) -> Dictionary:
	var data: Variant = JSON.parse_string(text)
	if not (data is Dictionary) or str(data.get("format", "")) != SHARE_FORMAT:
		return {"error": Loc.t("Not a Rixof build file", "Это не файл сборки Rixof")}
	if int(data.get("version", 0)) > SHARE_VERSION:
		return {"error": Loc.t("The build was made in a newer game version — update Rixof", "Сборка сделана в более новой версии — обновите Rixof")}
	var v: Dictionary = data.get("vehicle", {}) if data.get("vehicle") is Dictionary else {}
	if str(v.get("family", "")).is_empty() and str(v.get("config_file", "")).is_empty():
		return {"error": Loc.t("The file has no vehicle in it", "В файле нет машины")}
	return {
		"name": str(data.get("name", "")).substr(0, 80),
		"family": str(v.get("family", "")),
		"family_id": str(v.get("family_id", "")),
		"config": str(v.get("config", "")),
		"config_file": str(v.get("config_file", "")).get_file(),
		"config_path": "",
		"section": str(v.get("section", "")),
		"drivetrain": str(v.get("drivetrain", "")),
		"custom": data.get("custom", {}) if data.get("custom") is Dictionary else {},
		"tuning": _clean_tuning(data.get("tuning", {}) if data.get("tuning") is Dictionary else {}),
		"thumb_b64": str(data.get("thumb_jpg", "")),
	}


## Builds saved before the suspension tab have only "susp" and "ride_h" (still written, for older versions of the game)
static func _suspension_of(t: Dictionary) -> Dictionary:
	return SuspensionPage.clean(t.get("suspension", {}), float(t.get("susp", 1.0)), float(t.get("ride_h", 0.0)))


static func _clean_tuning(t: Dictionary) -> Dictionary:
	# Values from a file someone sent: keep them inside what the tuning sliders allow.
	return {
		"handling": ConfiguratorUI.clean_handling(t.get("handling", {})),
		"power": clampf(float(t.get("power", 1.0)), 0.5, 2.5),
		"grip": clampf(float(t.get("grip", 1.0)), 0.6, 1.6),
		"susp": clampf(float(t.get("susp", 1.0)), 0.5, 2.0),
		"ride_h": clampf(float(t.get("ride_h", 0.0)), -0.12, 0.15),
		"suspension": _suspension_of(t),
		"psi": clampf(float(t.get("psi", 50.0)), 20.0, 75.0),
	}


## Adds a parsed shared build to MY BUILDS. Returns the new save id ("" on failure).
func add_imported(b: Dictionary) -> String:
	if saves.size() >= MAX_SAVES:
		return ""
	var id := "%d_%d" % [int(Time.get_unix_time_from_system()), randi() % 100000]
	var s := b.duplicate(true)
	s.erase("thumb_b64")
	s.erase("error")
	s["id"] = id
	if str(s.get("name", "")).strip_edges().is_empty():
		s["name"] = str(s.get("config", s.get("family", "Build")))
	s["created"] = int(Time.get_unix_time_from_system())
	s["updated"] = s["created"]
	s["imported"] = true
	s["thumb"] = ""
	var b64 := str(b.get("thumb_b64", ""))
	if not b64.is_empty():
		var raw := Marshalls.base64_to_raw(b64)
		var img := Image.new()
		if raw.size() > 0 and img.load_jpg_from_buffer(raw) == OK and img.get_width() <= 1024 and img.get_height() <= 1024:
			s["thumb"] = _save_thumb(id, img)
	var updated := saves.duplicate()
	updated.insert(0, s)
	if not _write(updated):
		_remove_thumb(s["thumb"])
		return ""
	return id


func import_file(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		main._show_hud_toast(Loc.t("Cannot open the file", "Не удалось открыть файл"), 2.0)
		return ""
	if f.get_length() > SHARE_MAX_BYTES:
		main._show_hud_toast(Loc.t("The file is too big for a build", "Файл слишком большой для сборки"), 2.0)
		return ""
	var b := parse_share_text(f.get_as_text())
	if b.has("error"):
		main._show_hud_toast(str(b["error"]), 2.4)
		return ""
	var id := add_imported(b)
	if id.is_empty():
		if saves.size() >= MAX_SAVES:
			main._show_hud_toast(Loc.t("Garage is full — delete some builds", "Гараж заполнен — удалите лишние сборки"), 2.4)
		else:
			main._show_hud_toast(Loc.t("Could not save the build", "Не удалось сохранить сборку"), 2.4)
		return ""
	if resolve(get_save(id)).is_empty():
		main._show_hud_toast(Loc.t("Build added. Install the vehicle mod: ", "Сборка добавлена. Установите мод машины: ") + str(b.get("family", "")), 3.0)
	else:
		main._show_hud_toast(Loc.t("Build added: ", "Сборка добавлена: ") + str(get_save(id).get("name", "")), 2.0)
	return id


func export_file(id: String, path: String) -> bool:
	var s := get_save(id)
	if s.is_empty():
		return false
	if not path.begins_with("content://") and path.get_extension().to_lower() != SHARE_EXT:
		path += "." + SHARE_EXT
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		main._show_hud_toast(Loc.t("Cannot write the file", "Не удалось записать файл"), 2.0)
		return false
	var ok := f.store_buffer(to_share_text(s).to_utf8_buffer())
	f.close()
	if not ok:
		main._show_hud_toast(Loc.t("Cannot write the file", "Не удалось записать файл"), 2.0)
		return false
	main._show_hud_toast(Loc.t("Build file saved — send it to a friend", "Файл сборки сохранён — отправьте его другу"), 2.4)
	return true


static func share_file_name(s: Dictionary) -> String:
	var n := str(s.get("name", "build")).validate_filename().replace(" ", "_")
	return (n if not n.is_empty() else "build") + "." + SHARE_EXT


func pick_export(id: String) -> void:
	var s := get_save(id)
	if s.is_empty():
		return
	DisplayServer.file_dialog_show(Loc.t("Save build file", "Сохранить файл сборки"), "", share_file_name(s), false,
		DisplayServer.FILE_DIALOG_MODE_SAVE_FILE, _share_filters(),
		func(ok: bool, paths: PackedStringArray, _f: int):
			if ok and not paths.is_empty():
				export_file.call_deferred(id, paths[0]))


func pick_import() -> void:
	DisplayServer.file_dialog_show(Loc.t("Open a build file", "Открыть файл сборки"), "", "", false,
		DisplayServer.FILE_DIALOG_MODE_OPEN_FILE, _share_filters(),
		func(ok: bool, paths: PackedStringArray, _f: int):
			if ok and not paths.is_empty():
				_import_picked.call_deferred(paths[0]))


func _import_picked(path: String) -> void:
	var id := import_file(path)
	if not id.is_empty():
		main.pending_save_id = id
		if main.has_method("_on_garage_saves_changed"):
			main._on_garage_saves_changed()


static func _share_filters() -> PackedStringArray:
	# Android maps filters to MIME types and has none for .rixbuild: show every file there.
	if OS.get_name() == "Android":
		return PackedStringArray()
	return PackedStringArray(["*.rixbuild ; " + Loc.t("Rixof build", "Сборка Rixof")])
