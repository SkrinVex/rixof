extends RefCounted
## Only the local catalogue can supply a file path for loading. Archive hashes
## identify the same package even if one player renamed the ZIP before import.

var main: Main
var installed := {}


func _init(owner: Main) -> void:
	main = owner
	for rec in Main.MOD_IMPORTER_SCRIPT.load_installed_mods():
		if rec is Dictionary and not str(rec.get("dir", "")).is_empty():
			installed[str(rec.dir).trim_suffix("/")] = rec


func package(entry: Dictionary) -> Dictionary:
	var name := str(entry.get("label", entry.get("name", entry.get("id", ""))))
	var result := {"name": name, "id": str(entry.get("id", "")), "source": "game"}
	if entry.get("is_user_mod", false):
		var rec: Dictionary = installed.get(str(entry.get("dir", "")).trim_suffix("/"), {})
		result.merge({"name": str(rec.get("name", name)), "version": str(rec.get("version", "")),
			"source": "modhub" if rec.get("source") == "modhub" else "zip",
			"hub_id": str(rec.get("hub_id", "")), "sha256": str(rec.get("sha256", "")),
			"archive": str(rec.get("archive", "")).get_file()}, true)
	return result


func vehicle_package(path: String) -> Dictionary:
	for family in main.VEHICLE_CATALOG:
		for cfg in family.configs:
			if cfg.path == path:
				return package(family)
	return {}


static func _valid_package(p: Variant) -> bool:
	if not p is Dictionary:
		return false
	for k in ["name", "id", "source", "version", "hub_id", "sha256", "archive"]:
		if not p.get(k, "") is String or str(p.get(k, "")).length() > 512:
			return false
	return p.is_empty() or p.get("source") in ["game", "zip", "modhub"]


static func _number(n: Variant) -> bool:
	return (n is float or n is int) and is_finite(n)


static func valid(save: Dictionary) -> bool:
	if (save.get("format") != 1 and save.get("format") != 2) or not save.get("terrain") is String or not save.get("vehicles") is Array:
		return false
	if not save.get("title") is String or save.title.length() > 256 or not save.get("date", "") is String:
		return false
	if save.vehicles.is_empty() or save.vehicles.size() > Main.MAX_VEHICLES or not _valid_package(save.get("map", {})):
		return false
	if not save.get("winter") is bool or not save.get("flow") is bool:
		return false
	for k in ["snow", "fall", "hour"]:
		if not _number(save.get(k)):
			return false
	if not save.get("traffic", {}) is Dictionary or not save.get("camera", {}) is Dictionary:
		return false
	for v in save.get("traffic", {}).values() + save.get("camera", {}).values():
		if not v is bool and not _number(v):
			return false
	for v in save.vehicles:
		if not v is Dictionary or not v.get("custom") is Dictionary or not v.get("path") is String:
			return false
		if not v.get("sha") is String or v.sha.length() != 64 or not v.get("section", "") is String:
			return false
		if not _valid_package(v.get("package", {})):
			return false
		var c: Dictionary = v.custom
		if not c.get("paint") is Array or not c.get("hidden_parts") is Array or not c.get("skin", "") is String:
			return false
		if c.paint.size() != 4 or c.hidden_parts.size() > 8192:
			return false
		for n in c.paint + [c.get("panel_mask", 0), c.get("finish", 0)]:
			if not _number(n):
				return false
		for hp in c.hidden_parts:
			if not hp is String and not _number(hp):
				return false
	return true


static func _match(need: Dictionary, local: Dictionary) -> String:
	if need.is_empty():
		return "ok"
	var sha := str(need.get("sha256", ""))
	if not sha.is_empty() and sha == local.get("sha256"):
		return "ok"
	var hub := str(need.get("hub_id", ""))
	if need.get("id") != local.id and (hub.is_empty() or hub != local.get("hub_id")):
		return "missing"
	if not sha.is_empty() or need.source == "game" and local.source != "game":
		return "changed"
	if need.get("version", "") != local.get("version", ""):
		return "changed"
	return "ok"


func find_map(save: Dictionary) -> Dictionary:
	var need: Dictionary = save.get("map", {})
	var status := "missing"
	for i in main.TERRAIN_CATALOG.size():
		var entry: Dictionary = main.TERRAIN_CATALOG[i]
		if need.is_empty() and entry.id != save.terrain:
			continue
		var match_state := _match(need, package(entry))
		if match_state == "ok":
			return {"state": "ok", "index": i}
		if match_state == "changed":
			status = "changed"
	return {"state": status, "index": -1}


func resolve(saved: Dictionary) -> Dictionary:
	var need: Dictionary = saved.get("package", {})
	var state := "missing"
	for i in main.VEHICLE_CATALOG.size():
		var family: Dictionary = main.VEHICLE_CATALOG[i]
		var status := _match(need, package(family))
		if status != "ok":
			if status == "changed":
				state = "changed"
			continue
		for j in family.configs.size():
			var entry: Dictionary = family.configs[j]
			if entry.path != saved.path and (need.is_empty() or str(entry.path).get_file() != saved.path.get_file()):
				continue
			var text := main._read_asset_text(entry.path)
			if text.is_empty() or text.sha256_text() != saved.sha:
				state = "changed"
				continue
			entry = entry.duplicate()
			entry.active_skin = str(saved.custom.get("skin", entry.get("default_skin", "")))
			return {"state": "ok", "path": entry.path, "text": text, "section": str(saved.get("section", "")),
					"entry": entry, "family": i, "config": j}
	return {"state": state}


static func describe(p: Dictionary, fallback: String, status: String) -> Dictionary:
	var name := str(p.get("name", fallback)).replace("\n", " ").left(90)
	var detail := ""
	if p.get("source") == "modhub":
		detail = "Mod Hub · " + str(p.get("hub_id", "")).left(80)
	elif p.get("source") == "zip":
		detail = "ZIP · " + str(p.get("archive", "")).get_file().left(90)
	elif p.get("source") == "game":
		detail = Loc.t("Built in", "В игре")
	if not str(p.get("version", "")).is_empty():
		detail += "  v" + str(p.version).left(24)
	if not str(p.get("sha256", "")).is_empty():
		detail += "  SHA-256 " + str(p.sha256).left(12)
	var flag := Loc.t("Ready", "Доступно")
	if status == "changed":
		flag = Loc.t("Different version", "Другая версия")
	elif status != "ok":
		flag = Loc.t("Missing", "Отсутствует")
	return {"title": name, "status": flag, "ready": status == "ok", "detail": detail}
