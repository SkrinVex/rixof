extends RefCounted
## Content shipped inside the game as RoR-format zips (res://assets/bundled_mods).
## On first launch each one is installed through the normal mod importer, quietly and in
## the background. A record in user://mods/bundled_state.json keeps it from being
## reinstalled (also after the player deletes it). Bump VERSION of an item to reinstall.

const DIR := "res://assets/bundled_mods"
const STATE_PATH := "user://mods/bundled_state.json"
const STAGE_DIR := "user://mods_inbox/_bundled"
const ITEMS := {"Sever107": 2, "HarunaRidge": 1, "Lugovoe": 2, "Vega350": 1, "SeverPM810": 1, "RixofProps": 1}
## Names shown in the mods list for packs with several configurations (else the zip name would show).
const NAMES := {"Sever107": "Север 107", "SeverPM810": "Прицеп Север ПМ-810", "RixofProps": "Грузы и рампа"}

static func run(main: Node) -> void:
	var dl = main.mod_download_manager
	if dl == null:
		return
	# Editor / test runs use the real user folder: only exported builds install by default.
	if not OS.has_feature("template") and OS.get_environment("RIXOF_BUNDLED_FORCE") != "1":
		return
	var state := _load_state()
	var todo: Array = []
	for item in ITEMS.keys():
		if int(state.get(item, 0)) >= int(ITEMS[item]):
			continue
		if not FileAccess.file_exists(DIR.path_join(item + ".zip")):
			continue
		todo.append(item)
	if todo.is_empty():
		return
	DirAccess.make_dir_recursive_absolute(STAGE_DIR)
	var pending := {}
	dl.mod_installed.connect(func(hid: String, _id: String, _res: Dictionary):
		if pending.has(hid):
			var it: String = pending[hid]
			pending.erase(hid)
			var st := _load_state()
			st[it] = int(ITEMS[it])
			_save_state(st)
			if NAMES.has(it):
				var mods: Array = ModImporter.load_installed_mods()
				for m in mods:
					if str(m.get("id", "")) == str(_id):
						m["name"] = NAMES[it]
				ModImporter.save_installed_mods(mods)
				main.call_deferred("reload_catalogs_live")
			DirAccess.remove_absolute(STAGE_DIR.path_join(it + ".zip"))
	)
	dl.mod_failed.connect(func(hid: String, _err: String):
		if pending.has(hid):
			DirAccess.remove_absolute(STAGE_DIR.path_join(str(pending[hid]) + ".zip"))
			pending.erase(hid)
	)
	# Copy out of the package off the main thread (APK assets are not plain files).
	WorkerThreadPool.add_task(func():
		for it in todo:
			var dst := STAGE_DIR.path_join(str(it) + ".zip")
			if _copy(DIR.path_join(str(it) + ".zip"), dst):
				(func(): pending[dl.enqueue_local_zip(ProjectSettings.globalize_path(dst), true)] = it).call_deferred()
	)

static func _copy(src: String, dst: String) -> bool:
	var fi := FileAccess.open(src, FileAccess.READ)
	if fi == null:
		return false
	var fo := FileAccess.open(dst, FileAccess.WRITE)
	if fo == null:
		return false
	while fi.get_position() < fi.get_length():
		fo.store_buffer(fi.get_buffer(1 << 20))
	fo.close()
	return true

static func _load_state() -> Dictionary:
	if not FileAccess.file_exists(STATE_PATH):
		return {}
	var v: Variant = JSON.parse_string(FileAccess.get_file_as_string(STATE_PATH))
	return v if v is Dictionary else {}

static func _save_state(st: Dictionary) -> void:
	DirAccess.make_dir_recursive_absolute(STATE_PATH.get_base_dir())
	var f := FileAccess.open(STATE_PATH, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(st, "\t"))
