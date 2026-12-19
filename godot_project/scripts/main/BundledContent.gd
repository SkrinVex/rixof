extends RefCounted
## The official content pack ships converted inside the game (res://assets/official, see
## .local_tools/build_official_content.gd). Test builds of 1.5.2 installed the same content as mods
## on first launch; those copies are removed once so nothing shows up twice.

const STATE_PATH := "user://mods/bundled_state.json"
const STAGE_DIR := "user://mods_inbox/_bundled"
const OLD_MOD_IDS := ["user_sever107", "user_vega350", "user_severpm810", "user_rixofprops", "map_harunaridge", "map_lugovoe"]

## Returns true when something was removed (the catalog then needs a reload).
static func cleanup_legacy() -> bool:
	if not FileAccess.file_exists(STATE_PATH):
		return false
	var removed := false
	var installed: Array = ModImporter.load_installed_mods()
	for m in installed:
		var id := str(m.get("id", ""))
		if OLD_MOD_IDS.has(id) and str(m.get("hub_id", "")).is_empty():
			removed = ModImporter.delete_installed_mod(id) or removed
	DirAccess.remove_absolute(STATE_PATH)
	var d := DirAccess.open(STAGE_DIR)
	if d != null:
		for f in d.get_files():
			DirAccess.remove_absolute(STAGE_DIR.path_join(f))
		DirAccess.remove_absolute(STAGE_DIR)
	return removed
