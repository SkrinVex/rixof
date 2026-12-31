extends RefCounted
class_name ModImporter

# Universal On-Device Rixof / Rigs of Rods .zip Mod Importer (Android + Desktop, zero Python!)
# Validates archives, converts Ogre binary .mesh -> .rormesh via native C++ GDExtension,
# converts DDS/PNG/JPG/TGA textures, parses .material & .soundscript, extracts multi-config
# vehicles / trailers / props / terrains into user://mods/, and supports live hot-reload.

signal progress_changed(percent: float, step_text: String)

const MODS_ROOT := "user://mods"
const MODS_VEHICLES_DIR := "user://mods/vehicles"
const MODS_TERRAINS_DIR := "user://mods/terrains"
const MODS_ASSETPACKS_DIR := "user://mods/assetpacks"
const ASSETPACK_PREFIX := "assetpack://"
const MODS_INDEX_PATH := "user://mods/installed_mods.json"
const COMPAT_REPORT_SCRIPT := preload("res://scripts/CompatReport.gd")

const MAX_ZIP_FILES := 4000
const MAX_ZIP_DEPTH := 12
const MAX_SINGLE_ENTRY_BYTES := 128 * 1024 * 1024
const TREE_DETAIL_FACTOR := 0.5 # upstream paged-geometry detail factor (RoR "50%" vegetation)
const TREE_BUDGET_DESKTOP := 12000
const TREE_BUDGET_MOBILE := 3500
const BLOCKED_EXEC_EXTS := {
	"exe": true, "dll": true, "so": true, "dylib": true,
	"bat": true, "cmd": true, "com": true, "msi": true,
	"ps1": true, "vbs": true, "vbe": true, "jse": true,
	"wsf": true, "scr": true, "pif": true, "sh": true,
	"bash": true, "apk": true, "dex": true, "jar": true,
	"elf": true, "hta": true, "cpl": true, "reg": true,
}

## Reads a whole file. Files stored with Godot compression (FileAccess.open_compressed, "GCPF"
## header; the official content pack keeps its meshes this way) are returned decompressed.
static func read_bytes(path: String) -> PackedByteArray:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return PackedByteArray()
	var magic := f.get_buffer(4)
	f.close()
	if magic.get_string_from_ascii() == "GCPF":
		var fc := FileAccess.open_compressed(path, FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
		if fc != null:
			return fc.get_buffer(fc.get_length())
	return FileAccess.get_file_as_bytes(path)

static func compute_file_sha256(file_path: String) -> String:
	var fa := FileAccess.open(file_path, FileAccess.READ)
	if fa == null:
		return ""
	var ctx := HashingContext.new()
	if ctx.start(HashingContext.HASH_SHA256) != OK:
		fa.close()
		return ""
	const CHUNK := 262144
	while not fa.eof_reached():
		var buf := fa.get_buffer(CHUNK)
		if buf.is_empty():
			break
		ctx.update(buf)
	fa.close()
	return ctx.finish().hex_encode()

static func validate_zip_security(zr: ZIPReader) -> Dictionary:
	var files := zr.get_files()
	if files.size() > MAX_ZIP_FILES:
		return {"ok": false, "error": "Archive rejected: too many files (%d > %d)." % [files.size(), MAX_ZIP_FILES]}
	for raw in files:
		var name := str(raw)
		if name.is_empty() or name.length() > 512:
			return {"ok": false, "error": "Archive rejected: invalid filename."}
		var unix := name.replace("\\", "/")
		if unix.begins_with("/") or unix.begins_with("~"):
			return {"ok": false, "error": "Archive rejected: unsafe absolute path detected."}
		if unix.length() >= 2 and unix[1] == ":":
			return {"ok": false, "error": "Archive rejected: unsafe drive path detected."}
		var segs := unix.split("/", false)
		var depth := 0
		for seg in segs:
			if seg == "..":
				return {"ok": false, "error": "Archive rejected: unsafe path traversal (..) detected."}
			if seg != ".":
				depth += 1
		if depth > MAX_ZIP_DEPTH:
			return {"ok": false, "error": "Archive rejected: directory nesting too deep (%d > %d)." % [depth, MAX_ZIP_DEPTH]}
		if not unix.ends_with("/"):
			var ext := unix.get_extension().to_lower()
			if BLOCKED_EXEC_EXTS.has(ext):
				return {"ok": false, "error": "Archive rejected: forbidden executable file (.%s)." % ext}
	return {"ok": true, "file_count": files.size()}

static func find_installed_by_hub_id(hub_id: String) -> Dictionary:
	if hub_id.is_empty():
		return {}
	for m in load_installed_mods():
		if str(m.get("hub_id", "")) == hub_id:
			return m
	return {}

static func load_mod_offline_meta(mod_record: Dictionary) -> Dictionary:
	var mdir := str(mod_record.get("dir", ""))
	var meta_path := mdir.path_join("modhub_meta.json")
	if not mdir.is_empty() and FileAccess.file_exists(meta_path):
		var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(meta_path))
		if parsed is Dictionary:
			var stored_path := str(parsed.get("local_preview", ""))
			if not FileAccess.file_exists(stored_path):
				parsed["local_preview"] = str(mod_record.get("preview", ""))
			return parsed
	# Synthesize rich offline card from terrain.json or vehicle.json for manually imported ZIPs
	var is_map_mod := (str(mod_record.get("category", "")).to_lower() == "map") or FileAccess.file_exists(mdir.path_join("terrain.json"))
	var vpath := str(mod_record.get("manifest", mdir.path_join("terrain.json" if is_map_mod else "vehicle.json")))
	var vdict: Dictionary = {}
	if FileAccess.file_exists(vpath):
		var pv: Variant = JSON.parse_string(FileAccess.get_file_as_string(vpath))
		if pv is Dictionary:
			vdict = pv
	var resolve_local_prev := func(raw_p: String) -> String:
		var s := raw_p.strip_edges()
		if s.is_empty():
			return ""
		if s.begins_with("user://") or s.begins_with("res://") or s.begins_with("/"):
			return s
		return mdir.path_join(s)

	if is_map_mod:
		var resolved_mprev: String = resolve_local_prev.call(str(mod_record.get("preview", "")))
		if resolved_mprev.is_empty() or not FileAccess.file_exists(resolved_mprev):
			resolved_mprev = resolve_local_prev.call(str(vdict.get("preview", "")))
		if (resolved_mprev.is_empty() or not FileAccess.file_exists(resolved_mprev)) and not mdir.is_empty():
			for cand in ["hub_cover.png", "preview.png"]:
				var fp := mdir.path_join(cand)
				if FileAccess.file_exists(fp):
					resolved_mprev = fp
					break
		var ws_m: Array = vdict.get("world_size", [512, 1, 512])
		var objs_m: Array = vdict.get("objects", [])
		return {
			"id": str(mod_record.get("hub_id", mod_record.get("id", ""))),
			"local_mod_id": str(mod_record.get("id", "")),
			"title": str(mod_record.get("name", vdict.get("name", "Map"))),
			"short_description": str(mod_record.get("short_description", "%dx%d m • %d objects" % [int(ws_m[0]), int(ws_m[2]), objs_m.size()])),
			"description": str(mod_record.get("description", vdict.get("description", "Установленная локальная карта."))),
			"category_slug": str(mod_record.get("category_slug", "maps")),
			"category_name": str(mod_record.get("category_name", "КАРТЫ")),
			"version": str(mod_record.get("version", "1.0.0")),
			"publisher": str(mod_record.get("publisher", "")),
			"original_author": str(mod_record.get("original_author", vdict.get("author", ""))),
			"license_name": str(mod_record.get("license_name", "")),
			"license_notes": str(mod_record.get("license_notes", "")),
			"archive_size": int(mod_record.get("archive_size", 0)),
			"archive_sha256": str(mod_record.get("sha256", "")),
			"local_preview": resolved_mprev,
			"tech_specs": {
				"world_size_x": int(ws_m[0]),
				"world_size_y": int(ws_m[1]),
				"world_size_z": int(ws_m[2]),
				"object_count": objs_m.size(),
				"has_water": bool(vdict.get("has_water", false)),
			},
			"configurations": [],
		}

	var cfgs_out: Array = []
	for c in vdict.get("configs", []):
		if c is Dictionary:
			cfgs_out.append({
				"name": str(c.get("name", "")),
				"truck_file": str(c.get("truck_file", "")),
				"mass_kg": int(c.get("approx_mass_kg", 0)),
				"engine_type": str(c.get("engine_type", "")),
				"drivetrain": str(c.get("drivetrain", "")),
				"torque_nm": float(c.get("torque_nm", 0.0)),
				"gears": int(c.get("gears", 0)),
				"node_count": int(c.get("node_count", 0)),
				"beam_count": int(c.get("beam_count", 0)),
				"command_count": int(c.get("command_count", 0)),
				"local_preview": resolve_local_prev.call(str(c.get("preview", ""))),
			})
	var resolved_prev: String = resolve_local_prev.call(str(mod_record.get("preview", "")))
	if resolved_prev.is_empty() or not FileAccess.file_exists(resolved_prev):
		resolved_prev = resolve_local_prev.call(str(vdict.get("preview", "")))
	if (resolved_prev.is_empty() or not FileAccess.file_exists(resolved_prev)) and not mdir.is_empty():
		var fallback_prev := mdir.path_join("preview.png")
		if FileAccess.file_exists(fallback_prev):
			resolved_prev = fallback_prev
	return {
		"id": str(mod_record.get("hub_id", mod_record.get("id", ""))),
		"local_mod_id": str(mod_record.get("id", "")),
		"title": str(mod_record.get("name", vdict.get("name", "Mod"))),
		"short_description": str(mod_record.get("short_description", "")),
		"description": str(mod_record.get("description", "Установленная локальная модификация.")),
		"category_slug": str(mod_record.get("category_slug", mod_record.get("category", "other"))),
		"category_name": str(mod_record.get("category_name", str(mod_record.get("category", "vehicle")).to_upper())),
		"version": str(mod_record.get("version", "1.0.0")),
		"publisher": str(mod_record.get("publisher", "")),
		"original_author": str(mod_record.get("original_author", "")),
		"license_name": str(mod_record.get("license_name", "")),
		"license_notes": str(mod_record.get("license_notes", "")),
		"archive_size": int(mod_record.get("archive_size", 0)),
		"archive_sha256": str(mod_record.get("sha256", "")),
		"local_preview": resolved_prev,
		"tech_specs": {
			"total_mass_kg": int(vdict.get("approx_mass_kg", 0)),
			"engine_type": str(vdict.get("engine_type", "")),
			"drivetrain": str(vdict.get("drivetrain", "")),
			"torque_nm": float(vdict.get("torque_nm", 0.0)),
			"gears": int(vdict.get("gears", 0)),
			"est_top_speed_kmh": int(vdict.get("est_top_speed_kmh", 0)),
			"node_count": int(vdict.get("node_count", 0)),
			"beam_count": int(vdict.get("beam_count", 0)),
			"command_count": int(vdict.get("command_count", 0)),
		},
		"configurations": cfgs_out,
	}

## RoR `sectionconfig <version> <name> [<name>...]` names in file order (GDScript fallback for
## sim_node.get_section_configs when the native analyzer is not available).
static func parse_section_configs(truck_text: String) -> PackedStringArray:
	var out := PackedStringArray()
	for raw in truck_text.split("\n"):
		var ln := raw.strip_edges()
		if ln.length() < 14 or not ln.substr(0, 13).to_lower() == "sectionconfig":
			continue
		var sc := ln.find(";")
		if sc != -1:
			ln = ln.substr(0, sc)
		var toks := ln.replace(",", " ").replace("\t", " ").replace("\r", " ").split(" ", false)
		for ti in range(2, toks.size()):
			var nm := str(toks[ti]).strip_edges()
			if not nm.is_empty() and not out.has(nm):
				out.append(nm)
	return out

## Section-config names of a truck text, native parser first.
static func section_configs_for_text(truck_text: String, sim_node: Object) -> PackedStringArray:
	if sim_node != null and sim_node.has_method("get_section_configs"):
		var res: Variant = sim_node.get_section_configs(truck_text)
		if res is PackedStringArray or res is Array:
			return PackedStringArray(res)
	return parse_section_configs(truck_text)

## MAIN THREAD ONLY (RoRSimulationNode is not thread-safe; import workers must not call it for this).
## Runs the native compatibility analyzer for every vehicle config of an installed mod and caches a
## compact report ("compat") plus the RoR section-config names ("section_configs") in vehicle.json,
## so nothing is recomputed on later launches. Returns {"name", "reports": [{"label","truck_file","compat","section_configs"}], "analyzed"}.
static func analyze_installed_vehicle_mod(mod_dir: String, sim_node: Object, force: bool = false) -> Dictionary:
	var man_path := mod_dir.path_join("vehicle.json")
	if mod_dir.is_empty() or not FileAccess.file_exists(man_path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(man_path))
	if not (parsed is Dictionary):
		return {}
	var man: Dictionary = parsed
	var can_analyze := sim_node != null and sim_node.has_method("analyze_vehicle_text")
	var native_sections := sim_node != null and sim_node.has_method("get_section_configs")
	var changed := false
	var reports: Array = []
	var cfgs: Array = man.get("configs", [])
	if cfgs.is_empty():
		cfgs = [man]
	for cfg in cfgs:
		if not (cfg is Dictionary):
			continue
		var tf := str(cfg.get("truck_file", man.get("truck_file", "")))
		if tf.is_empty():
			continue
		var tpath := mod_dir.path_join(tf)
		var text := FileAccess.get_file_as_string(tpath)
		if text.is_empty():
			continue
		if force or not cfg.has("section_configs") or (native_sections and not bool(cfg.get("section_configs_native", false))):
			cfg["section_configs"] = Array(section_configs_for_text(text, sim_node))
			cfg["section_configs_native"] = native_sections
			changed = true
		var have: Dictionary = cfg.get("compat", {}) if cfg.get("compat", {}) is Dictionary else {}
		if can_analyze and (force or int(have.get("v", 0)) < COMPAT_REPORT_SCRIPT.REPORT_VERSION):
			var rep: Variant = sim_node.analyze_vehicle_text(text, tpath, "")
			if rep is Dictionary and not (rep as Dictionary).is_empty():
				cfg["compat"] = COMPAT_REPORT_SCRIPT.compact_report(rep)
				changed = true
				if bool(man.get("is_user_mod", false)): # packs with their own vehicle.json keep the numbers of their author
					apply_physics_numbers(man, cfg, rep)
		reports.append({
			"label": str(cfg.get("name", man.get("name", ""))),
			"truck_file": tf,
			"compat": cfg.get("compat", {}),
			"section_configs": cfg.get("section_configs", []),
		})
	if changed:
		var fa := FileAccess.open(man_path, FileAccess.WRITE)
		if fa != null:
			fa.store_string(JSON.stringify(man, "\t"))
			fa.close()
	return {"name": str(man.get("name", "")), "reports": reports, "analyzed": can_analyze, "changed": changed}

## Mass and top speed on the garage card as the physics has them: nodes, wheels, load and minimum node masses,
## gearing, torque and drag included. `rep` is what analyze_vehicle_text returned.
static func apply_physics_numbers(man: Dictionary, cfg: Dictionary, rep: Dictionary) -> void:
	var numbers := {"approx_mass_kg": int(round(float(rep.get("mass_kg", 0.0)))), "est_top_speed_kmh": int(round(float(rep.get("top_speed_kmh", 0.0))))}
	for key: String in numbers:
		if numbers[key] < 1:
			continue
		cfg[key] = numbers[key]
		if str(cfg.get("truck_file", "")) == str(man.get("truck_file", "")):
			man[key] = numbers[key]

static func ensure_mod_dirs() -> void:
	DirAccess.make_dir_recursive_absolute(MODS_VEHICLES_DIR)
	DirAccess.make_dir_recursive_absolute(MODS_TERRAINS_DIR)
	DirAccess.make_dir_recursive_absolute("user://mods_inbox")

static func load_installed_mods() -> Array:
	if not FileAccess.file_exists(MODS_INDEX_PATH):
		return []
	var txt := FileAccess.get_file_as_string(MODS_INDEX_PATH)
	if txt.is_empty():
		return []
	var parsed: Variant = JSON.parse_string(txt)
	if parsed is Array:
		return parsed
	return []

static func save_installed_mods(mods: Array) -> void:
	ensure_mod_dirs()
	var fa := FileAccess.open(MODS_INDEX_PATH, FileAccess.WRITE)
	if fa != null:
		fa.store_string(JSON.stringify(mods, "\t"))
		fa.close()

static func delete_installed_mod(mod_id: String) -> bool:
	var mods := load_installed_mods()
	var removed := false
	var kept: Array = []
	for m in mods:
		if str(m.get("id", "")) == mod_id:
			var mdir := str(m.get("dir", ""))
			if not mdir.is_empty() and mdir.begins_with("user://mods/"):
				_remove_dir_recursive(mdir)
			removed = true
		else:
			kept.append(m)
	if removed:
		save_installed_mods(kept)
	return removed

static func _remove_dir_recursive(path: String) -> void:
	var da := DirAccess.open(path)
	if da == null:
		return
	da.list_dir_begin()
	var name := da.get_next()
	while not name.is_empty():
		if name != "." and name != "..":
			var full := path.path_join(name)
			if da.current_is_dir():
				_remove_dir_recursive(full)
			else:
				DirAccess.remove_absolute(full)
		name = da.get_next()
	da.list_dir_end()
	DirAccess.remove_absolute(path)

static func _sanitize_id(raw: String) -> String:
	var s := raw.to_lower().strip_edges()
	var out := ""
	for i in range(s.length()):
		var ch := s[i]
		if (ch >= "a" and ch <= "z") or (ch >= "0" and ch <= "9") or ch == "_":
			out += ch
		elif ch == "-" or ch == " " or ch == ".":
			if not out.ends_with("_"):
				out += "_"
	out = out.strip_edges()
	if out.is_empty():
		out = "mod_" + str(Time.get_unix_time_from_system())
	return out

static func _find_zip_entry_ci(entry_map: Dictionary, target_name: String) -> String:
	if target_name.is_empty():
		return ""
	var low := target_name.get_file().to_lower()
	if entry_map.has(low):
		return str(entry_map[low])
	var norm := low.replace("_", "").replace("-", "").replace(" ", "")
	for k in entry_map.keys():
		var kn := str(k).replace("_", "").replace("-", "").replace(" ", "")
		if kn == norm:
			return str(entry_map[k])
	return ""

static func _split_ws(s: String) -> PackedStringArray:
	return s.replace("\t", " ").replace("\r", " ").split(" ", false)

static func _split_comma_or_ws(s: String, min_fields: int = 0) -> PackedStringArray:
	var parts := s.split(",")
	for i in range(parts.size()):
		parts[i] = parts[i].strip_edges()
	if min_fields > 0 and parts.size() < min_fields:
		var flat := s.replace(",", " ").replace("\t", " ").replace("\r", " ").split(" ", false)
		if flat.size() >= min_fields:
			return flat
	return parts

static func _is_zip_magic(hdr: PackedByteArray) -> bool:
	if hdr.size() < 4:
		return false
	if hdr[0] != 0x50 or hdr[1] != 0x4B: # 'P' 'K'
		return false
	return (
		(hdr[2] == 0x03 and hdr[3] == 0x04) or
		(hdr[2] == 0x05 and hdr[3] == 0x06) or
		(hdr[2] == 0x07 and hdr[3] == 0x08)
	)

static func _extract_clean_zip_stem(zip_path: String) -> String:
	var decoded := zip_path.uri_decode()
	var tail := decoded.get_file()
	var colon := tail.rfind(":")
	if colon != -1:
		tail = tail.substr(colon + 1)
	tail = tail.get_file().strip_edges()
	if tail.to_lower().ends_with(".zip"):
		tail = tail.substr(0, tail.length() - 4)
	tail = tail.strip_edges()
	if tail.is_empty():
		return ""
	# Detect opaque Android SAF document IDs (e.g. "1000012345", "msf:12345", "document:42")
	var low := tail.to_lower()
	var all_digits := true
	for i in range(low.length()):
		var ch := low[i]
		if ch < "0" or ch > "9":
			all_digits = false
			break
	if all_digits or low.begins_with("msf") or low.begins_with("document") or low.begins_with("raw_"):
		return ""
	return tail

static func _stage_archive_to_local(src_path: String) -> Dictionary:
	var fa := FileAccess.open(src_path, FileAccess.READ)
	if fa == null:
		return {"ok": false, "error": "Cannot open selected archive (file missing or storage permission denied)."}
	var total_len := fa.get_length()
	if total_len < 22:
		fa.close()
		return {"ok": false, "error": "Invalid format: selected file is empty or not a valid .zip archive."}
	var hdr := fa.get_buffer(4)
	if not _is_zip_magic(hdr):
		fa.close()
		return {"ok": false, "error": "Invalid format: selected file is not a valid .zip archive (missing PK zip header)."}

	# On desktop local files, try direct ZIPReader open without copying first.
	if not src_path.begins_with("content://"):
		fa.close()
		var test_zr := ZIPReader.new()
		if test_zr.open(src_path) == OK:
			test_zr.close()
			return {"ok": true, "open_path": src_path, "cleanup_path": ""}
		fa = FileAccess.open(src_path, FileAccess.READ)
		if fa == null:
			return {"ok": false, "error": "Cannot re-open archive for staging."}

	# Android SAF content:// URIs (and virtual paths) require staging to a local seekable file for ZIPReader.
	fa.seek(0)
	var staging_path := "user://mods_inbox/_staging_import_%d.zip" % Time.get_ticks_msec()
	var out_fa := FileAccess.open(staging_path, FileAccess.WRITE)
	if out_fa == null:
		fa.close()
		return {"ok": false, "error": "Failed to create temporary staging file in app storage."}
	const CHUNK_BYTES := 262144
	while not fa.eof_reached():
		var buf := fa.get_buffer(CHUNK_BYTES)
		if buf.is_empty():
			break
		out_fa.store_buffer(buf)
	out_fa.close()
	fa.close()
	return {"ok": true, "open_path": staging_path, "cleanup_path": staging_path}

# Fallback decoder for legacy RoR/Ogre 2D DDS files with truncated mipmap tails (e.g. missing 2x2/1x1
# mips, common in Paint.NET / legacy NVIDIA DDS exports) or non-multiple-of-4 dimensions.
# Extracts mip 0 directly and lets Godot generate clean mipmaps on load.
static func _decode_dds_mip0_fallback(bytes: PackedByteArray) -> Image:
	if bytes.size() < 128 or bytes.decode_u32(0) != 0x20534444 or bytes.decode_u32(4) != 124:
		return null
	var width := bytes.decode_u32(16)
	var height := bytes.decode_u32(12)
	if width == 0 or height == 0 or width > Image.MAX_WIDTH or height > Image.MAX_HEIGHT:
		return null
	var pf_flags := bytes.decode_u32(80)
	var format := Image.FORMAT_MAX
	var padded_width := width
	var padded_height := height
	var payload_size := 0
	if (pf_flags & 0x4) != 0: # DDPF_FOURCC
		match bytes.slice(84, 88).get_string_from_ascii():
			"DXT1": format = Image.FORMAT_DXT1
			"DXT3": format = Image.FORMAT_DXT3
			"DXT5": format = Image.FORMAT_DXT5
			"ATI1", "BC4U": format = Image.FORMAT_RGTC_R
			"ATI2", "BC5U": format = Image.FORMAT_RGTC_RG
			_: return null
		padded_width = (width + 3) & ~3
		padded_height = (height + 3) & ~3
		var block_bytes := 8 if (format == Image.FORMAT_DXT1 or format == Image.FORMAT_RGTC_R) else 16
		payload_size = (padded_width >> 2) * (padded_height >> 2) * block_bytes
	else:
		return null
	if payload_size <= 0 or bytes.size() < 128 + payload_size:
		return null
	var img := Image.create_from_data(padded_width, padded_height, false, format, bytes.slice(128, 128 + payload_size))
	if img == null or img.decompress() != OK:
		return null
	if padded_width != width or padded_height != height:
		return img.get_region(Rect2i(0, 0, width, height))
	return img

static func _decode_image_bytes(bytes: PackedByteArray, filename: String) -> Image:
	if bytes.is_empty():
		return null
	var img := Image.new()
	var ext := filename.get_extension().to_lower()
	var err := ERR_FILE_UNRECOGNIZED
	if ext == "png":
		err = img.load_png_from_buffer(bytes)
	elif ext == "jpg" or ext == "jpeg":
		err = img.load_jpg_from_buffer(bytes)
	elif ext == "dds":
		# Try mip-0 decoder first for legacy RoR DDS files with non-4x4 sizes or truncated mipmap chains
		if bytes.size() >= 128 and bytes.decode_u32(0) == 0x20534444:
			var mip0 := _decode_dds_mip0_fallback(bytes)
			if mip0 != null:
				return mip0
		err = img.load_dds_from_buffer(bytes)
		if err == OK and img.is_compressed():
			img.decompress()
	elif ext == "tga":
		err = img.load_tga_from_buffer(bytes)
	elif ext == "bmp":
		err = img.load_bmp_from_buffer(bytes)
	elif ext == "webp":
		err = img.load_webp_from_buffer(bytes)
	if err != OK or img.is_empty():
		return null
	return img

static func _save_hub_cover(opts: Dictionary, dst_dir: String) -> String:
	var bytes: PackedByteArray = opts.get("cover_image_bytes", PackedByteArray())
	if bytes.size() < 12:
		return ""
	var format := "png"
	if bytes[0] == 0xff and bytes[1] == 0xd8:
		format = "jpg"
	elif bytes.slice(8, 12).get_string_from_ascii() == "WEBP":
		format = "webp"
	var img := _decode_image_bytes(bytes, "cover." + format)
	if _save_resized_png(img, dst_dir.path_join("hub_cover.png"), 640):
		return "hub_cover.png"
	return ""

static func _save_resized_png(img: Image, dst_path: String, max_dim: int = 1024) -> bool:
	if img == null or img.is_empty():
		return false
	if img.is_compressed():
		img.decompress()
	var w := img.get_width()
	var h := img.get_height()
	if max_dim > 0 and (w > max_dim or h > max_dim):
		var scale := float(max_dim) / float(maxi(w, h))
		img.resize(maxi(1, int(round(w * scale))), maxi(1, int(round(h * scale))), Image.INTERPOLATE_BILINEAR)
	return img.save_png(dst_path) == OK

static func _write_bytes(path: String, data: PackedByteArray) -> bool:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var fa := FileAccess.open(path, FileAccess.WRITE)
	if fa == null:
		return false
	fa.store_buffer(data)
	fa.close()
	return true

const ROR_SHARED_DIR := "res://assets/ror_shared"
const ROR_SHARED_MANIFEST := "res://assets/ror_shared/ror_materials.json"
static var _ror_shared_cache: Dictionary = {}
static var _ror_shared_loaded: bool = false

static func get_ror_shared_catalog() -> Dictionary:
	if _ror_shared_loaded:
		return _ror_shared_cache
	_ror_shared_loaded = true
	if FileAccess.file_exists(ROR_SHARED_MANIFEST):
		var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(ROR_SHARED_MANIFEST))
		if parsed is Dictionary:
			_ror_shared_cache = parsed
	return _ror_shared_cache

static func find_shared_rormesh_path(mesh_name: String) -> String:
	var stem := mesh_name.get_file().get_basename()
	if stem.is_empty():
		return ""
	var direct := ROR_SHARED_DIR.path_join("meshes").path_join(stem + ".rormesh")
	if FileAccess.file_exists(direct):
		return direct
	var cat := get_ror_shared_catalog()
	var mmap: Dictionary = cat.get("meshes", {})
	var rel := str(mmap.get(mesh_name.get_file().to_lower(), mmap.get(stem.to_lower() + ".mesh", "")))
	if not rel.is_empty():
		var full := ROR_SHARED_DIR.path_join(rel)
		if FileAccess.file_exists(full):
			return full
	return ""

static func find_shared_texture_path(tex_name: String) -> String:
	var fname := tex_name.get_file()
	if fname.is_empty():
		return ""
	var stem := fname.get_basename()
	var cat := get_ror_shared_catalog()
	var tmap: Dictionary = cat.get("textures", {})
	var rel := str(tmap.get(fname.to_lower(), tmap.get(stem.to_lower(), "")))
	if not rel.is_empty():
		var full := ROR_SHARED_DIR.path_join(rel)
		if FileAccess.file_exists(full):
			return full
	var direct := ROR_SHARED_DIR.path_join("textures").path_join(stem + ".png")
	if FileAccess.file_exists(direct):
		return direct
	return ""

static func _flush_ogre_tu(mats: Dictionary, cur_mat: String, pass_count: int, tu: Dictionary) -> void:
	if cur_mat.is_empty() or not mats.has(cur_mat):
		return
	var mi: Dictionary = mats[cur_mat]
	var tu_tex := str(tu.get("tex", ""))
	var tu_anim: Array = tu.get("anim", [])
	var tu_is_env := bool(tu.get("is_env", false))
	var tu_is_renderdash := bool(tu.get("is_renderdash", false))
	var tu_manual_rgb: Variant = tu.get("manual_rgb", null)
	var tu_manual_alpha := float(tu.get("manual_alpha", -1.0))

	if tu_is_env:
		mi["env_chrome"] = true
	elif tu_is_renderdash:
		mi["is_renderdash"] = true
	elif pass_count <= 1:
		if not tu_anim.is_empty() and (mi["anim_textures"] as Array).is_empty():
			mi["anim_textures"] = tu_anim.duplicate()
		elif not tu_tex.is_empty():
			var tl := tu_tex.to_lower()
			if tl.find("normal") != -1 or tl.find("_nm.") != -1 or tl.find("_n.") != -1:
				if str(mi.get("normal_tex", "")).is_empty():
					mi["normal_tex"] = tu_tex
			elif tl.find("spec") != -1 and not (mi["textures"] as Array).is_empty():
				if str(mi.get("specular_tex", "")).is_empty():
					mi["specular_tex"] = tu_tex
			elif not tl.begins_with("none.") and tl.find("envmap") == -1 and tl.find("fresnel") == -1 and tl.find("reflect") == -1:
				var arr: Array = mi["textures"]
				if not arr.has(tu_tex):
					arr.append(tu_tex)
		if tu_manual_rgb is Array and (mi["textures"] as Array).is_empty() and (mi["anim_textures"] as Array).is_empty():
			var rgb: Array = tu_manual_rgb
			var a_val: float = tu_manual_alpha if tu_manual_alpha >= 0.0 else (float(rgb[3]) if rgb.size() >= 4 else 1.0)
			if a_val <= 0.005 and float(rgb[0]) <= 0.005 and float(rgb[1]) <= 0.005 and float(rgb[2]) <= 0.005:
				mi["invisible"] = true
			else:
				mi["diffuse"] = [float(rgb[0]), float(rgb[1]), float(rgb[2]), a_val]
				if a_val < 0.98:
					mi["alpha_blend"] = true
		elif tu_manual_alpha >= 0.0 and tu_manual_alpha <= 0.005 and (mi["textures"] as Array).is_empty():
			mi["invisible"] = true
	elif pass_count > 1:
		# Secondary pass: only capture emissive/specular texture without corrupting Pass 0 albedo!
		if not tu_tex.is_empty():
			var tl := tu_tex.to_lower()
			if tl.find("spec") != -1 and str(mi.get("specular_tex", "")).is_empty():
				mi["specular_tex"] = tu_tex
			elif (tl.find("emiss") != -1 or tl.find("glow") != -1 or tl.find("light") != -1) and str(mi.get("emissive_tex", "")).is_empty():
				mi["emissive_tex"] = tu_tex

static func parse_ogre_material_text(text: String, mats: Dictionary = {}) -> Dictionary:
	var cur_mat := ""
	var brace_depth := 0
	var tech_count := 0
	var skip_tech_depth := -1
	var pass_count := 0
	var pass_depth := -1
	var in_tu := false
	var tu_depth := -1
	var tu: Dictionary = {}

	for raw in text.split("\n"):
		var line := raw.strip_edges()
		if line.is_empty() or line.begins_with("//") or line.begins_with("import "):
			continue
		var cpos := line.find("//")
		if cpos != -1:
			line = line.substr(0, cpos).strip_edges()
			if line.is_empty():
				continue
		var toks := _split_ws(line)
		if toks.is_empty():
			continue
		var head_low := toks[0].to_lower()
		var is_mat_hdr := false
		var hdr_start_idx := 0
		if cur_mat.is_empty():
			if head_low == "material":
				is_mat_hdr = true
				hdr_start_idx = toks[0].length()
			elif head_low == "abstract" and toks.size() >= 3 and toks[1].to_lower() == "material":
				is_mat_hdr = true
				var mp_idx := line.to_lower().find("material")
				hdr_start_idx = mp_idx + 8
		if is_mat_hdr:
			var rest := line.substr(hdr_start_idx).strip_edges()
			var parent_mat := ""
			var col_pos := rest.find(":")
			if col_pos != -1:
				parent_mat = rest.substr(col_pos + 1).strip_edges()
				if parent_mat.ends_with("{"):
					parent_mat = parent_mat.substr(0, parent_mat.length() - 1).strip_edges()
					brace_depth = 1
				else:
					brace_depth = 0
				parent_mat = parent_mat.trim_prefix("\"").trim_suffix("\"")
				rest = rest.substr(0, col_pos).strip_edges()
			elif rest.ends_with("{"):
				rest = rest.substr(0, rest.length() - 1).strip_edges()
				brace_depth = 1
			else:
				brace_depth = 0
			cur_mat = rest.trim_prefix("\"").trim_suffix("\"")
			tech_count = 0
			skip_tech_depth = -1
			pass_count = 0
			pass_depth = -1
			in_tu = false
			tu_depth = -1
			tu.clear()
			if not mats.has(cur_mat):
				mats[cur_mat] = {
					"parent": parent_mat,
					"textures": [],
					"anim_textures": [],
					"specular_tex": "",
					"emissive_tex": "",
					"normal_tex": "",
					"damage_tex": "",
					"diffuse": null,
					"double_sided": false,
					"alpha_cutout": false,
					"alpha_threshold": 0.45,
					"alpha_blend": false,
					"additive": false,
					"unshaded": false,
					"depth_write": true,
					"env_chrome": false,
					"invisible": false,
					"is_renderdash": false,
				}
			elif not parent_mat.is_empty() and str(mats[cur_mat].get("parent", "")).is_empty():
				mats[cur_mat]["parent"] = parent_mat
			continue

		if cur_mat.is_empty():
			continue

		var prev_depth := brace_depth
		var opens := line.count("{")
		var closes := line.count("}")
		brace_depth += opens - closes
		var low := line.to_lower()

		# Technique scope tracking: only evaluate first primary visual technique
		# (Do NOT skip `technique BaseTechnique: Shadows/managed/...` — only skip HydraxDepth/shadow_caster techniques!)
		if head_low == "technique":
			var tech_hdr := low.split(":")[0]
			var is_aux_tech := (tech_hdr.find("hydrax") != -1 or tech_hdr.find("depth") != -1 or tech_hdr.find("caster") != -1)
			if is_aux_tech or tech_count >= 1:
				skip_tech_depth = prev_depth
			else:
				tech_count += 1
				pass_count = 0
			continue
		if skip_tech_depth != -1:
			if brace_depth <= skip_tech_depth and closes > 0:
				skip_tech_depth = -1
			if brace_depth <= 0 and closes > 0:
				cur_mat = ""
				brace_depth = 0
			continue

		# Pass scope tracking
		if head_low == "pass":
			pass_count += 1
			pass_depth = prev_depth
			continue

		# Texture unit scope tracking
		if head_low == "texture_unit":
			in_tu = true
			tu_depth = prev_depth
			tu = {
				"tex": "",
				"anim": [],
				"is_env": false,
				"is_renderdash": false,
				"manual_rgb": null,
				"manual_alpha": -1.0,
			}
			continue

		# Material-level set_texture_alias (can appear outside technique/pass)
		if head_low == "set_texture_alias" and toks.size() >= 3:
			var ak := toks[1].to_lower()
			var tx := toks[2].trim_prefix("\"").trim_suffix("\"")
			if not tx.is_empty() and tx != "-":
				if ak.find("spec") != -1 or ak.find("reflect") != -1:
					mats[cur_mat]["specular_tex"] = tx
				elif ak.find("emiss") != -1 or ak.find("glow") != -1:
					mats[cur_mat]["emissive_tex"] = tx
				elif ak.find("norm") != -1 or ak.find("bump") != -1:
					mats[cur_mat]["normal_tex"] = tx
				elif ak.find("damag") != -1 or ak.find("dmg") != -1:
					mats[cur_mat]["damage_tex"] = tx
				elif ak.find("diffuse") != -1 or ak.find("dif") != -1 or ak == "albedo" or ak == "base" or ak == "main" or ak == "0" or ak == "tex" or ak == "color":
					var arr: Array = mats[cur_mat]["textures"]
					if not arr.has(tx):
						arr.insert(0, tx)

		if in_tu:
			if head_low == "env_map" or head_low == "cubic_texture":
				tu["is_env"] = true
			elif head_low == "anim_texture" and toks.size() >= 3:
				var t1 := toks[1].trim_prefix("\"").trim_suffix("\"")
				var t2 := toks[2].trim_prefix("\"").trim_suffix("\"")
				if not t2.is_valid_int() and t2.find(".") != -1:
					var frames: Array = []
					for ti in range(1, toks.size()):
						var ft := toks[ti].trim_prefix("\"").trim_suffix("\"")
						if ft.is_valid_float() and ft.find(".") != -1 and not ft.to_lower().ends_with(".png") and not ft.to_lower().ends_with(".dds") and not ft.to_lower().ends_with(".jpg") and not ft.to_lower().ends_with(".tga"):
							break
						if ft.find(".") != -1:
							frames.append(ft)
					tu["anim"] = frames if frames.size() >= 2 else [t1, t2]
				else:
					var st := t1.get_basename()
					var ex := t1.get_extension()
					var cnt := clampi(int(t2), 2, 16)
					var frames: Array = []
					for fi in range(cnt):
						frames.append("%s_%d.%s" % [st, fi, ex])
					tu["anim"] = frames
			elif head_low == "texture" and toks.size() >= 2:
				var tx := toks[1].trim_prefix("\"").trim_suffix("\"")
				var tl := tx.to_lower()
				if tl == "dashtexture" or tl == "renderdash" or tl == "dashtex":
					tu["is_renderdash"] = true
				elif not tx.is_empty():
					tu["tex"] = tx
			elif head_low == "scroll_anim" and toks.size() >= 3 and toks[1].is_valid_float() and toks[2].is_valid_float():
				mats[cur_mat]["uv_scroll"] = [float(toks[1]), float(toks[2])]
			elif head_low == "scale" and toks.size() >= 3 and toks[1].is_valid_float() and toks[2].is_valid_float():
				mats[cur_mat]["uv_scale"] = [float(toks[1]), float(toks[2])]
			elif head_low == "colour_op_ex" and low.find("src_manual") != -1:
				var nums: Array = []
				for ti in range(1, toks.size()):
					if toks[ti].is_valid_float():
						nums.append(float(toks[ti]))
				if nums.size() >= 3:
					tu["manual_rgb"] = nums
			elif head_low == "alpha_op_ex" and low.find("src_manual") != -1:
				for ti in range(toks.size() - 1, 0, -1):
					if toks[ti].is_valid_float():
						tu["manual_alpha"] = float(toks[ti])
						break
			if brace_depth <= tu_depth and closes > 0:
				_flush_ogre_tu(mats, cur_mat, pass_count, tu)
				in_tu = false
				tu_depth = -1
				tu.clear()
		else:
			if pass_count <= 1:
				if head_low in ["diffuse", "emissive", "self_illumination"] and toks.size() >= 4 and toks[1].is_valid_float():
					var key_out := "emissive" if head_low == "self_illumination" else head_low
					var dv := [float(toks[1]), float(toks[2]), float(toks[3]), float(toks[4]) if toks.size() >= 5 else 1.0]
					mats[cur_mat][key_out] = dv
				elif head_low == "specular" and toks.size() >= 4 and toks[1].is_valid_float():
					var sr := float(toks[1]); var sg := float(toks[2]); var sb := float(toks[3])
					var shin := float(toks[toks.size() - 1]) if (toks.size() >= 5 and toks[toks.size() - 1].is_valid_float()) else 16.0
					mats[cur_mat]["specular"] = [sr, sg, sb, shin]
				elif (head_low == "cull_hardware" or head_low == "cull_software") and toks.size() >= 2 and toks[1].to_lower() == "none":
					mats[cur_mat]["double_sided"] = true
				elif head_low == "lighting" and toks.size() >= 2 and toks[1].to_lower() == "off":
					mats[cur_mat]["unshaded"] = true
				elif head_low == "depth_write" and toks.size() >= 2 and toks[1].to_lower() == "off":
					mats[cur_mat]["depth_write"] = false
				elif head_low == "alpha_rejection" and toks.size() >= 3:
					var cmp_tok := toks[1].to_lower()
					var thr_val := int(float(toks[2]))
					if not (cmp_tok == "greater" and thr_val <= 0):
						mats[cur_mat]["alpha_cutout"] = true
						mats[cur_mat]["alpha_threshold"] = clampf(float(thr_val) / 255.0, 0.05, 0.90)
				elif (head_low == "colour_write" or head_low == "color_write") and toks.size() >= 2 and toks[1].to_lower() == "off":
					mats[cur_mat]["invisible"] = true
				elif head_low == "scene_blend" and toks.size() >= 2:
					var sb1 := toks[1].to_lower()
					var sb2 := toks[2].to_lower() if toks.size() >= 3 else ""
					if sb1 == "zero" and sb2 == "one":
						mats[cur_mat]["invisible"] = true
					elif sb1 == "alpha_blend" or (sb1 == "src_alpha" and sb2 == "one_minus_src_alpha"):
						mats[cur_mat]["alpha_blend"] = true
					elif sb1 == "add" or (sb1 == "one" and sb2 == "one") or (sb1 == "src_alpha" and sb2 == "one"):
						mats[cur_mat]["additive"] = true
			else:
				if head_low in ["emissive", "self_illumination"] and toks.size() >= 4 and toks[1].is_valid_float():
					var dv := [float(toks[1]), float(toks[2]), float(toks[3]), float(toks[4]) if toks.size() >= 5 else 1.0]
					if dv[0] + dv[1] + dv[2] > 0.02 and not mats[cur_mat].has("emissive"):
						mats[cur_mat]["emissive"] = dv

		if pass_depth != -1 and brace_depth <= pass_depth and closes > 0:
			pass_depth = -1

		if brace_depth <= 0 and closes > 0:
			if in_tu:
				_flush_ogre_tu(mats, cur_mat, pass_count, tu)
				in_tu = false
				tu.clear()
			var ml := cur_mat.to_lower()
			if bool(mats[cur_mat]["alpha_cutout"]) and bool(mats[cur_mat]["alpha_blend"]):
				if ml.find("glass") == -1 and ml.find("window") == -1 and ml.find("invis") == -1 and ml.find("trans") == -1:
					mats[cur_mat]["alpha_blend"] = false
			if pass_count > 1 and mats[cur_mat]["diffuse"] is Array:
				var dd: Array = mats[cur_mat]["diffuse"]
				if float(dd[0]) <= 0.01 and float(dd[1]) <= 0.01 and float(dd[2]) <= 0.01:
					mats[cur_mat]["diffuse"] = null
			cur_mat = ""
			brace_depth = 0
			tech_count = 0
			skip_tech_depth = -1
			pass_count = 0
			pass_depth = -1
	return mats

static func resolve_material_inheritance(mats: Dictionary, shared_mats: Dictionary = {}) -> void:
	var mats_ci: Dictionary = {}
	for mk in mats.keys():
		mats_ci[str(mk).to_lower()] = mk
	var shared_ci: Dictionary = {}
	for smk in shared_mats.keys():
		shared_ci[str(smk).to_lower()] = smk
	for _pass in range(4):
		for mk in mats.keys():
			var mi: Dictionary = mats[mk]
			var pname := str(mi.get("parent", ""))
			if pname.is_empty():
				continue
			var pi: Variant = null
			var pkey: String = str(mats_ci.get(pname.to_lower(), ""))
			if not pkey.is_empty() and mats.has(pkey):
				pi = mats[pkey]
			else:
				var spkey: String = str(shared_ci.get(pname.to_lower(), ""))
				if not spkey.is_empty() and shared_mats.has(spkey):
					pi = shared_mats[spkey]
			if not (pi is Dictionary):
				continue
			var pd: Dictionary = pi
			var p_tex: Array = pd.get("textures", [])
			if (mi["textures"] as Array).is_empty() and not p_tex.is_empty():
				mi["textures"] = p_tex.duplicate()
			elif (mi["textures"] as Array).is_empty() and not str(pd.get("albedo", "")).is_empty():
				mi["textures"] = [str(pd.get("albedo", ""))]
			var p_anim: Array = pd.get("anim_textures", [])
			if (mi["anim_textures"] as Array).is_empty() and not p_anim.is_empty():
				mi["anim_textures"] = p_anim.duplicate()
			if mi.get("diffuse") == null and pd.get("diffuse") != null:
				mi["diffuse"] = pd["diffuse"]
			if bool(pd.get("double_sided", false)):
				mi["double_sided"] = true
			if pd.has("emissive") and not mi.has("emissive"):
				mi["emissive"] = pd["emissive"]
			if bool(pd.get("alpha_cutout", false)):
				mi["alpha_cutout"] = true
				if pd.has("alpha_threshold"):
					mi["alpha_threshold"] = float(pd["alpha_threshold"])
			if bool(pd.get("alpha_blend", false)) and not bool(mi.get("alpha_cutout", false)):
				mi["alpha_blend"] = true
			if bool(pd.get("additive", false)):
				mi["additive"] = true
			if bool(pd.get("unshaded", false)):
				mi["unshaded"] = true
			if bool(pd.get("env_chrome", false)):
				mi["env_chrome"] = true
			if bool(pd.get("invisible", false)):
				mi["invisible"] = true
			if bool(pd.get("is_renderdash", false)):
				mi["is_renderdash"] = true
			if str(mi.get("specular_tex", "")).is_empty() and not str(pd.get("specular_tex", "")).is_empty():
				mi["specular_tex"] = str(pd["specular_tex"])
			if str(mi.get("emissive_tex", "")).is_empty() and not str(pd.get("emissive_tex", "")).is_empty():
				mi["emissive_tex"] = str(pd["emissive_tex"])
			if str(mi.get("normal_tex", "")).is_empty() and not str(pd.get("normal_tex", "")).is_empty():
				mi["normal_tex"] = str(pd["normal_tex"])

static func _parse_materials_from_zip(zr: ZIPReader, mat_entries: Array) -> Dictionary:
	var mats: Dictionary = {}
	for mp in mat_entries:
		var text := zr.read_file(str(mp)).get_string_from_utf8()
		parse_ogre_material_text(text, mats)
	var shared_cat := get_ror_shared_catalog()
	var shared_mats: Dictionary = shared_cat.get("materials", {})
	resolve_material_inheritance(mats, shared_mats)
	return mats

static func _parse_soundscripts_from_zip(zr: ZIPReader, ss_entries: Array) -> Dictionary:
	var scripts: Dictionary = {}
	for sp in ss_entries:
		var text := zr.read_file(str(sp)).get_string_from_utf8()
		var cur := ""
		var brace := 0
		for raw in text.split("\n"):
			var line := raw.strip_edges()
			if line.is_empty() or line.begins_with("//") or line.begins_with(";"):
				continue
			var cpos := line.find("//")
			if cpos != -1:
				line = line.substr(0, cpos).strip_edges()
			if line.is_empty():
				continue
			if cur.is_empty():
				if line == "{":
					continue
				var htoks := _split_ws(line)
				if htoks.is_empty():
					continue
				var nm := htoks[0].trim_suffix("{")
				cur = nm.to_lower()
				scripts[cur] = {
					"name": nm,
					"trigger_source": "",
					"pitch_source": "",
					"pitch_factors": [0.0, 1.0],
					"gain_source": "",
					"gain_factors": [0.2, 0.3],
					"sounds": [],
					"start_sound": null,
				}
				brace = line.count("{") - line.count("}")
				continue
			brace += line.count("{") - line.count("}")
			if line == "{" or line == "}":
				if brace <= 0 and line.find("}") != -1:
					cur = ""
				continue
			var toks := _split_ws(line)
			if toks.size() >= 2:
				var k := toks[0].to_lower()
				if k == "trigger_source": scripts[cur]["trigger_source"] = toks[1].to_lower()
				elif k == "pitch_source": scripts[cur]["pitch_source"] = toks[1].to_lower()
				elif k == "gain_source": scripts[cur]["gain_source"] = toks[1].to_lower()
				elif k == "pitch_factors" and toks.size() >= 3:
					# offset, multiplier [, square] (upstream SoundScriptTemplate::setParameter)
					scripts[cur]["pitch_factors"] = [float(toks[1]), float(toks[2])] + ([float(toks[3])] if toks.size() >= 4 else [])
				elif k == "gain_factors" and toks.size() >= 3:
					scripts[cur]["gain_factors"] = [float(toks[1]), float(toks[2])] + ([float(toks[3])] if toks.size() >= 4 else [])
				elif k == "sound" and toks.size() >= 3:
					var rp := 0.0 if toks[1].to_lower() == "unpitched" else float(toks[1])
					(scripts[cur]["sounds"] as Array).append({"ref_pitch": rp, "file": toks[2]})
				elif k == "start_sound" and toks.size() >= 3:
					var rp := 0.0 if toks[1].to_lower() == "unpitched" else float(toks[1])
					scripts[cur]["start_sound"] = {"ref_pitch": rp, "file": toks[2]}
				elif k == "in_step":
					scripts[cur]["in_step"] = toks[1].to_lower() in ["1", "true", "yes"]
			if brace <= 0 and line.find("}") != -1:
				cur = ""
	return scripts

static func _parse_truck_meta(truck_text: String, filename: String) -> Dictionary:
	var lines := truck_text.split("\n")
	var title := filename.get_basename()
	for raw in lines:
		var s := raw.strip_edges()
		if not s.is_empty() and not s.begins_with(";"):
			title = s
			break
	var sec := ""
	var meshes: Array = []
	var textures: Array = []
	var band_mats: Array = []
	var sound_sources: Array = []
	var submesh_material := ""
	var node_pos := {}          # node name -> position, to tell dual tyres from two axles
	var driven_places := {}     # places on the axles with a driven wheel; dual tyres share one
	var transfer_layout := ""
	var dry_mass := 0.0
	var node_mass := 0.0
	var wheel_mass := 0.0
	var load_mass := 0.0
	var min_rpm := 800.0
	var max_rpm := 5500.0
	var idle_rpm := 800.0
	var torque := 0.0
	var diff_ratio := 3.5
	var top_gear := 1.0
	var gears := 0
	var engine_type := "Gasoline"
	var wheel_radius := 0.0
	var speedo_max := 0.0
	var has_flex := false
	var node_count := 0
	var beam_count := 0
	var cmd_pairs: Dictionary = {}
	var truck_guid := ""
	var default_skin := ""
	var min_x := 1e9; var max_x := -1e9
	var min_y := 1e9; var max_y := -1e9
	var min_z := 1e9; var max_z := -1e9
	var section_names := {
		"globals": true, "engine": true, "engoption": true, "engturbo": true, "torquecurve": true,
		"brakes": true, "managedmaterials": true, "flexbodies": true, "props": true,
		"meshwheels": true, "meshwheels2": true, "flexbodywheels": true, "wheels": true, "wheels2": true,
		"nodes": true, "nodes2": true, "beams": true, "shocks": true, "shocks2": true, "shocks3": true,
		"hydros": true, "axles": true, "transfercase": true, "interaxles": true, "cameras": true, "cinecam": true, "flares": true, "flares2": true,
		"submesh": true, "cab": true, "texcoords": true, "commands": true, "commands2": true,
		"rotators": true, "rotators2": true,
		"slidenodes": true, "hooks": true, "ropables": true, "fixes": true, "contacters": true,
		"soundsources": true, "soundsources2": true, "end": true,
	}
	for raw in lines:
		var line := raw.strip_edges()
		if line.begins_with(";rixof_part "):      # rims and liveries stand nowhere else in the file
			for item in line.split(","):
				item = item.strip_edges()
				if item.begins_with("wheel:") and not meshes.has(item.substr(6).strip_edges()):
					meshes.append(item.substr(6).strip_edges())
				elif item.begins_with("tex:") and "=" in item and not textures.has(item.get_slice("=", 1).strip_edges()):
					textures.append(item.get_slice("=", 1).strip_edges())
			continue
		if line.is_empty() or line.begins_with(";") or line.begins_with("//"):
			continue
		var semi := line.find(";")
		if semi != -1:
			line = line.substr(0, semi).strip_edges()
		if line.is_empty():
			continue
		var ftoks := _split_ws(line.replace(",", " "))
		if ftoks.is_empty():
			continue
		var first_tok := ftoks[0].to_lower()
		if first_tok == "guid" and ftoks.size() >= 2:
			truck_guid = ftoks[1].strip_edges().to_lower()
			continue
		if first_tok == "default_skin" and ftoks.size() >= 2:
			default_skin = ftoks[1].replace("_", " ") # upstream Parser::ParseDirectiveDefaultSkin
			continue
		if first_tok == "speedomax" and ftoks.size() >= 2 and ftoks[1].is_valid_float():
			speedo_max = maxf(0.0, float(ftoks[1]))
			continue
		if section_names.has(first_tok):
			sec = first_tok
			if sec != "transfercase" or ftoks.size() == 1:
				continue
			line = " ".join(ftoks.slice(1))
		if first_tok.begins_with("set_"):
			continue
		var parts := _split_comma_or_ws(line)
		if sec == "transfercase" and parts.size() >= 2 and parts[0].is_valid_int() and parts[1].is_valid_int():
			sec = ""      # one line: what follows may be a section this reader does not know
			var two_wd := parts.size() < 3 or int(parts[2]) != 0
			if int(parts[0]) > 0 and int(parts[1]) != int(parts[0]):
				if int(parts[1]) > 0:
					transfer_layout = "2WD / 4WD" if two_wd else "4WD"
				elif two_wd:
					transfer_layout = "2WD"
		if sec in ["wheels", "wheels2", "meshwheels", "meshwheels2", "flexbodywheels"]:
			var wheel := _split_ws(line.replace(",", " ").replace(":", " ").replace("|", " "))
			var drive_field := 7 if sec == "wheels" else 8
			var mass_field := drive_field + 2
			if wheel.size() > 0 and wheel[0].is_valid_float():
				var wr := float(wheel[0])
				if wr > 0.05 and wr < 2.5:
					wheel_radius = maxf(wheel_radius, wr)
			if wheel.size() > mass_field and wheel[0].is_valid_float() and wheel[mass_field].is_valid_float():
				wheel_mass += maxf(0.0, float(wheel[mass_field]))
			if wheel.size() >= 12 and wheel[0].is_valid_float() and int(wheel[drive_field]) in [1, 2]:
				var hub: Vector3 = node_pos.get(wheel[drive_field - 4], Vector3(driven_places.size(), 0, 1)) # an unknown node counts as a place
				driven_places["%d %d" % [roundi(hub.x / 0.4), signi(roundi(hub.z * 10.0))]] = true
		if sec == "globals" and parts.size() >= 2:
			dry_mass = float(parts[0])
			load_mass = float(parts[1])
			if parts.size() >= 3 and not parts[2].is_empty():
				submesh_material = parts[2].strip_edges()
			sec = ""
		elif sec == "engine" and parts.size() >= 7:
			min_rpm = float(parts[0])
			max_rpm = float(parts[1])
			torque = float(parts[2])
			diff_ratio = maxf(0.5, float(parts[3]))
			var gcnt := 0
			for gi in range(6, parts.size()):
				var gv := float(parts[gi])
				if gv <= 0.0:
					break
				top_gear = gv
				gcnt += 1
			gears = gcnt
		elif sec == "engoption" and parts.size() >= 2:
			var et := parts[1].to_lower()
			if et.begins_with("t"):
				engine_type = "Diesel"
			elif et.begins_with("e"):
				engine_type = "Electric"
			if parts.size() >= 7:
				var v7 := float(parts[6])
				var v8 := float(parts[7]) if parts.size() >= 8 else 0.0
				idle_rpm = maxf(v7, v8) if (v7 > 0.0 and v8 > 0.0) else v7
		elif (sec == "nodes" or sec == "nodes2") and parts.size() >= 4:
			node_count += 1
			# Props often assign the entire payload via "l <kg>" on each node.
			if parts.size() >= 5:
				var options := _split_ws(" ".join(parts.slice(4)))
				if options.size() >= 2 and "l" in options[0] and options[1].is_valid_float():
					node_mass += maxf(0.0, float(options[1]))
			var nx := float(parts[1]); var ny := float(parts[2]); var nz := float(parts[3])
			node_pos[parts[0]] = Vector3(nx, ny, nz)
			min_x = minf(min_x, nx); max_x = maxf(max_x, nx)
			min_y = minf(min_y, ny); max_y = maxf(max_y, ny)
			min_z = minf(min_z, nz); max_z = maxf(max_z, nz)
		elif sec == "beams" and parts.size() >= 2:
			beam_count += 1
		elif (sec == "commands" or sec == "commands2") and parts.size() >= 7:
			var off := 4 if sec == "commands2" else 3
			if parts.size() > off + 3:
				var ks := int(float(parts[off + 2]))
				var kl := int(float(parts[off + 3]))
				if ks > 0 and kl > 0:
					cmd_pairs["%d_%d" % [mini(ks, kl), maxi(ks, kl)]] = true
		elif (sec == "rotators" or sec == "rotators2") and parts.size() >= 13:
			var k1 := int(float(parts[11]))
			var k2 := int(float(parts[12]))
			if k1 > 0 and k2 > 0:
				cmd_pairs["%d_%d" % [mini(k1, k2), maxi(k1, k2)]] = true
		elif sec == "soundsources" and parts.size() >= 2:
			var ss_nm := parts[1].strip_edges()
			if not ss_nm.is_empty() and not sound_sources.has(ss_nm):
				sound_sources.append(ss_nm)
		elif sec == "soundsources2" and parts.size() >= 2:
			# RoR soundsources2 format: node_idx, mode (-2=all, -1=ext, 1=int), soundscript_name
			var ss_nm := parts[2].strip_edges() if parts.size() >= 3 else parts[1].strip_edges()
			if not ss_nm.is_empty() and not sound_sources.has(ss_nm):
				sound_sources.append(ss_nm)
		elif sec == "managedmaterials":
			var toks := _split_ws(line)
			for ti in range(2, toks.size()):
				var tx := toks[ti]
				if tx != "-" and tx.find(".") != -1 and not textures.has(tx):
					textures.append(tx)
		elif sec == "flexbodies":
			if first_tok == "forset":
				continue
			var fb_parts := _split_comma_or_ws(line, 10)
			if fb_parts.size() >= 10:
				var mtoks := _split_ws(fb_parts[9])
				if not mtoks.is_empty():
					var m := mtoks[0]
					if m.to_lower().ends_with(".mesh") and not meshes.has(m):
						meshes.append(m)
						has_flex = true
		elif sec == "props":
			if first_tok == "add_animation":
				continue
			var p_parts := _split_comma_or_ws(line, 10)
			if p_parts.size() >= 10:
				for pi in range(9, p_parts.size()):
					for t in _split_ws(p_parts[pi]):
						if t.to_lower().ends_with(".mesh") and not meshes.has(t):
							meshes.append(t)
		elif sec in ["meshwheels", "meshwheels2", "flexbodywheels"]:
			var fields := _split_ws(line.replace(",", " ").replace(":", " ").replace("|", " "))
			var flex_wheel := sec == "flexbodywheels"
			var mesh_index := 16 if flex_wheel else 14
			for i in range(mesh_index, mini(fields.size(), mesh_index + (2 if flex_wheel else 1))):
				if fields[i].to_lower().ends_with(".mesh") and not meshes.has(fields[i]):
					meshes.append(fields[i])
					if flex_wheel:
						has_flex = true
			if not flex_wheel and fields.size() > 15 and not band_mats.has(fields[15]):
				band_mats.append(fields[15])

	var low_fn := filename.to_lower()
	var is_load := low_fn.ends_with(".load") or low_fn.ends_with(".fixed")
	var is_machine := low_fn.ends_with(".machine")
	var is_freewheel := is_machine and torque <= 0.0 and gears == 0
	var is_trailer := low_fn.ends_with(".trailer") or (not is_load and not is_machine and torque <= 0.0 and gears == 0)
	var drivetrain := "FREEWHEEL" if is_freewheel else ("HEAVY" if is_machine else "2WD")
	if not transfer_layout.is_empty():
		drivetrain = transfer_layout
	elif not is_machine and driven_places.size() >= 4:
		drivetrain = "%dWD" % driven_places.size()
	var category := "vehicle"
	var est_top := 160
	if is_load:
		drivetrain = "FIXED" if low_fn.ends_with(".fixed") else "PROP"
		engine_type = "Prop / Load"
		category = "prop"
		est_top = 0
	elif is_trailer:
		drivetrain = "TRAILER"
		engine_type = "Trailer"
		category = "trailer"
		est_top = 0
	elif is_freewheel:
		drivetrain = "FREEWHEEL"
		engine_type = "None"
		category = "vehicle"
		est_top = 0
	else:
		if is_machine and engine_type == "Gasoline":
			engine_type = "Diesel"
		var total_ratio := maxf(0.5, diff_ratio * top_gear)
		var eff_r := wheel_radius if (wheel_radius > 0.05 and wheel_radius < 1.6) else 0.34
		var raw_top := int(round(((max_rpm / 60.0) / total_ratio) * (2.0 * PI * eff_r) * 3.6))
		if speedo_max > 0.0 and raw_top > int(speedo_max * 1.15) and engine_type == "Electric":
			raw_top = int(round(speedo_max))
		est_top = clampi(raw_top, 15, 320)

	var bbox_len := maxf(max_x - min_x, max_z - min_z) if node_count > 0 else 4.5
	var bbox_h := (max_y - min_y) if node_count > 0 else 1.6
	# First guess from the text; analyze_installed_vehicle_mod puts the numbers of the physics in its place.
	var est_mass := int(round(maxf(1.0, dry_mass + load_mass + node_mass + wheel_mass)))
	return {
		"name": title,
		"category": category,
		"drivetrain": drivetrain,
		"engine_type": engine_type,
		"torque_nm": snappedf(torque, 0.1),
		"idle_rpm": int(round(idle_rpm)),
		"max_rpm": int(round(max_rpm)),
		"gears": gears,
		"est_top_speed_kmh": est_top,
		"approx_mass_kg": est_mass,
		"node_count": node_count,
		"beam_count": beam_count,
		"command_count": cmd_pairs.size(),
		"has_flexbodies": has_flex,
		"submesh_material": submesh_material,
		"meshes": meshes,
		"textures": textures,
		"band_mats": band_mats,
		"sound_sources": sound_sources,
		"cam_dist": snappedf(maxf(4.2, bbox_len * 1.18 + 1.2) if bbox_len > 3.5 else 4.2, 0.01),
		"cam_height": snappedf(maxf(1.25, bbox_h * 0.72) if bbox_h > 1.5 else 1.25, 0.01),
		"guid": truck_guid,
		"default_skin": default_skin,
	}

func import_zip(zip_path: String, sim_node: Object) -> Dictionary:
	return import_zip_with_options(zip_path, sim_node, {})

func import_zip_with_options(zip_path: String, sim_node: Object, opts: Dictionary = {}) -> Dictionary:
	ensure_mod_dirs()
	progress_changed.emit(5.0, "Validating archive...")
	if zip_path.is_empty():
		return {"ok": false, "error": "No archive selected."}

	# Validate actual ZIP magic bytes (PK\x03\x04) and stage Android SAF content:// URIs locally!
	var staged := _stage_archive_to_local(zip_path)
	if not bool(staged.get("ok", false)):
		return staged
	var open_path: String = str(staged.get("open_path", zip_path))
	var cleanup_path: String = str(staged.get("cleanup_path", ""))
	var cleanup_fn := func() -> void:
		if not cleanup_path.is_empty() and FileAccess.file_exists(cleanup_path):
			DirAccess.remove_absolute(cleanup_path)

	# Optional SHA-256 verification before reading archive
	var expected_sha := str(opts.get("expected_sha256", "")).strip_edges().to_lower()
	var actual_sha := compute_file_sha256(open_path)
	if not expected_sha.is_empty() and actual_sha != expected_sha:
		cleanup_fn.call()
		return {"ok": false, "error": "Archive integrity check failed (SHA-256 mismatch)."}

	var zr := ZIPReader.new()
	if zr.open(open_path) != OK:
		cleanup_fn.call()
		return {"ok": false, "error": "Corrupted or unreadable .zip archive."}

	# Client-side ZIP security checks (ZIP Slip, depth, file limit, forbidden executables)
	var sec := validate_zip_security(zr)
	if not bool(sec.get("ok", false)):
		zr.close()
		cleanup_fn.call()
		return sec

	var files := zr.get_files()
	var entry_map: Dictionary = {}
	var truck_entries: Array = []
	var terrn_entries: Array = []
	var mat_entries: Array = []
	var ss_entries: Array = []
	var particle_entries: Array = []
	var skin_entries: Array = []
	var has_rormesh := false
	var has_vehicle_json := false
	var vehicle_json_entry := ""
	var has_terrain_json := false
	var terrain_json_entry := ""
	var assetpack_entry := ""

	for f in files:
		var fs := str(f)
		if fs.ends_with("/") or fs.begins_with("__MACOSX") or fs.find("/__MACOSX") != -1:
			continue
		var fname := fs.get_file()
		var fl := fname.to_lower()
		entry_map[fl] = fs
		if fl == "vehicle.json":
			has_vehicle_json = true
			vehicle_json_entry = fs
		elif fl == "terrain.json":
			has_terrain_json = true
			terrain_json_entry = fs
		elif fl.ends_with(".rormesh"):
			has_rormesh = true
		elif (
			fl.ends_with(".truck") or fl.ends_with(".car") or fl.ends_with(".machine") or
			fl.ends_with(".trailer") or fl.ends_with(".load") or fl.ends_with(".fixed")
		):
			truck_entries.append(fs)
		elif fl.ends_with(".terrn2"):
			terrn_entries.append(fs)
		elif fl.ends_with(".material"):
			mat_entries.append(fs)
		elif fl.ends_with(".soundscript"):
			ss_entries.append(fs)
		elif fl.ends_with(".particle"):
			particle_entries.append(fs)
		elif fl.ends_with(".skin"):
			skin_entries.append(fs)
		elif fl.ends_with(".assetpack") and assetpack_entry.is_empty():
			assetpack_entry = fs

	if truck_entries.is_empty() and terrn_entries.is_empty() and not has_vehicle_json and not has_terrain_json and not assetpack_entry.is_empty():
		zr.close()
		var ap_res := _install_assetpack(open_path, assetpack_entry)
		cleanup_fn.call()
		return ap_res

	if truck_entries.is_empty() and terrn_entries.is_empty() and not has_vehicle_json and not has_terrain_json and not skin_entries.is_empty():
		var sk_res := _install_skin_pack(zr, skin_entries, entry_map)
		zr.close()
		cleanup_fn.call()
		return sk_res

	if truck_entries.is_empty() and terrn_entries.is_empty() and not has_vehicle_json and not has_terrain_json:
		zr.close()
		cleanup_fn.call()
		return {"ok": false, "error": "Not a Rixof / Rigs of Rods mod (no .truck, .car, .machine, .trailer, .load, .fixed, .terrn2, or terrain.json found)."}

	if not terrn_entries.is_empty() or has_terrain_json:
		return _import_terrain_zip(
			zr, files, entry_map, terrn_entries, mat_entries,
			has_terrain_json, terrain_json_entry, has_rormesh,
			zip_path, actual_sha, sim_node, opts, cleanup_fn
		)

	progress_changed.emit(15.0, "Preparing mod folder...")
	# Prioritize primary drivable vehicles (.truck/.car/.machine) before trailers & .load attachments
	truck_entries.sort_custom(func(a: Variant, b: Variant) -> bool:
		var sa := str(a).to_lower()
		var sb := str(b).to_lower()
		var rank := func(s: String) -> int:
			if s.ends_with(".truck") or s.ends_with(".car") or s.ends_with(".machine"):
				return 0
			if s.ends_with(".trailer"):
				return 1
			return 2
		var ra: int = rank.call(sa)
		var rb: int = rank.call(sb)
		return (ra < rb) if ra != rb else (sa < sb)
	)
	var zip_stem := _extract_clean_zip_stem(zip_path)
	if zip_stem.is_empty():
		if not truck_entries.is_empty():
			zip_stem = str(truck_entries[0]).get_file().get_basename()
		elif not vehicle_json_entry.is_empty():
			var vj_parent := vehicle_json_entry.get_base_dir().get_file()
			zip_stem = vj_parent if not vj_parent.is_empty() else "rixof_mod"
		else:
			zip_stem = "ror_mod"
	var mod_id := str(opts.get("target_mod_id", "")).strip_edges()
	if mod_id.is_empty():
		var hub_id_opt := str(opts.get("hub_id", "")).strip_edges()
		if not hub_id_opt.is_empty():
			mod_id = "hub_" + _sanitize_id(hub_id_opt)
		else:
			mod_id = "user_" + _sanitize_id(zip_stem)

	# Atomic safe install/update: build into a staging directory first so existing working version
	# is NEVER destroyed if parsing/extraction of the new version fails!
	var final_dir := MODS_VEHICLES_DIR.path_join(mod_id)
	var dst_dir := final_dir + "_staging_%d" % Time.get_ticks_msec()
	_remove_dir_recursive(dst_dir)
	DirAccess.make_dir_recursive_absolute(dst_dir.path_join("meshes"))
	DirAccess.make_dir_recursive_absolute(dst_dir.path_join("textures"))
	DirAccess.make_dir_recursive_absolute(dst_dir.path_join("sounds"))

	var commit_staging := func() -> bool:
		var bak_dir := final_dir + "_bak_%d" % Time.get_ticks_msec()
		var had_old := DirAccess.dir_exists_absolute(final_dir)
		if had_old:
			if DirAccess.rename_absolute(final_dir, bak_dir) != OK:
				_remove_dir_recursive(dst_dir)
				return false
		if DirAccess.rename_absolute(dst_dir, final_dir) != OK:
			if had_old:
				DirAccess.rename_absolute(bak_dir, final_dir)
			_remove_dir_recursive(dst_dir)
			return false
		if had_old:
			_remove_dir_recursive(bak_dir)
		return true

	var persist_hub_meta := func(target_dir: String, preview_rel: String) -> void:
		var hub_meta: Variant = opts.get("hub_meta", null)
		if hub_meta is Dictionary and not (hub_meta as Dictionary).is_empty():
			var copy_meta: Dictionary = (hub_meta as Dictionary).duplicate(true)
			copy_meta["local_mod_id"] = mod_id
			copy_meta["archive_sha256"] = actual_sha
			if not preview_rel.is_empty():
				copy_meta["local_preview"] = final_dir.path_join(preview_rel)
			var mfa := FileAccess.open(target_dir.path_join("modhub_meta.json"), FileAccess.WRITE)
			if mfa != null:
				mfa.store_string(JSON.stringify(copy_meta, "\t"))
				mfa.close()

	# Fast path: pre-converted Rixof mod pack containing vehicle.json + .rormesh
	if has_vehicle_json and has_rormesh:
		progress_changed.emit(45.0, "Extracting Rixof mod package...")
		var root_prefix := ""
		if vehicle_json_entry.find("/") != -1:
			root_prefix = vehicle_json_entry.get_base_dir() + "/"
		for f in files:
			var fs := str(f)
			if fs.ends_with("/") or fs.begins_with("__MACOSX") or fs.find("/__MACOSX") != -1:
				continue
			var rel := fs
			if not root_prefix.is_empty() and rel.begins_with(root_prefix):
				rel = rel.substr(root_prefix.length())
			if rel.is_empty():
				continue
			_write_bytes(dst_dir.path_join(rel), zr.read_file(fs))
		zr.close()
		cleanup_fn.call()
		var manifest_txt := FileAccess.get_file_as_string(dst_dir.path_join("vehicle.json"))
		var parsed: Variant = JSON.parse_string(manifest_txt)
		if not (parsed is Dictionary):
			_remove_dir_recursive(dst_dir)
			return {"ok": false, "error": "Invalid vehicle.json inside package."}
		var mdict: Dictionary = parsed
		mdict["id"] = mod_id
		var cover := str(mdict.get("preview", ""))
		if cover.is_empty() or not FileAccess.file_exists(dst_dir.path_join(cover)):
			cover = _save_hub_cover(opts, dst_dir)
			if not cover.is_empty():
				mdict["preview"] = cover
		var fa := FileAccess.open(dst_dir.path_join("vehicle.json"), FileAccess.WRITE)
		fa.store_string(JSON.stringify(mdict, "\t"))
		fa.close()
		persist_hub_meta.call(dst_dir, str(mdict.get("preview", "")))
		if not commit_staging.call():
			return {"ok": false, "error": "Failed to finalize mod directory."}
		var extra_reg: Dictionary = {
			"hub_id": str(opts.get("hub_id", "")),
			"version": str(opts.get("version", "1.0.0")),
			"archive": zip_stem.get_file() + ".zip",
			"sha256": actual_sha,
			"source": "modhub" if not str(opts.get("hub_id", "")).is_empty() else "manual",
		}
		_register_installed_mod(mod_id, str(mdict.get("name", zip_stem)), str(mdict.get("category", "vehicle")), (mdict.get("configs", []) as Array).size(), final_dir, str(mdict.get("preview", "")), extra_reg)
		progress_changed.emit(100.0, "Mod installed!")
		return {"ok": true, "id": mod_id, "name": str(mdict.get("name", zip_stem)), "configs": (mdict.get("configs", []) as Array).size(), "dir": final_dir, "sha256": actual_sha}

	# Universal Raw RoR .zip Conversion Pipeline (on-device C++ Ogre mesh + texture + material + audio!)
	progress_changed.emit(22.0, "Parsing materials & soundscripts...")
	var raw_mats := _parse_materials_from_zip(zr, mat_entries)
	var raw_mats_ci: Dictionary = {}
	for rmk in raw_mats.keys():
		raw_mats_ci[str(rmk).to_lower()] = str(rmk)
	var raw_ss := _parse_soundscripts_from_zip(zr, ss_entries)
	# Ogre particle templates for the truck 'particles' section (read at runtime by OgreParticleTemplates)
	if not particle_entries.is_empty():
		DirAccess.make_dir_recursive_absolute(dst_dir.path_join("particles"))
		for pe in particle_entries:
			_write_bytes(dst_dir.path_join("particles").path_join(str(pe).get_file()), zr.read_file(str(pe)))
	var extra_mats_out: Dictionary = {}
	var conv_meshes: Dictionary = {}
	var conv_tex: Dictionary = {}
	var copied_snd: Dictionary = {}

	var ensure_tex := func(tname: String) -> String:
		if tname.is_empty():
			return ""
		var key := tname.get_file().to_lower()
		var out_png := tname.get_file().get_basename() + ".png"
		if conv_tex.has(key):
			return str(conv_tex[key])
		var zent := _find_zip_entry_ci(entry_map, tname)
		if zent.is_empty():
			# Fallback to bundled upstream RoR shared texture (referenced without bundling in ZIP)
			var shared_p := find_shared_texture_path(tname)
			if not shared_p.is_empty():
				conv_tex[key] = shared_p
				return shared_p
			return ""
		var img := _decode_image_bytes(zr.read_file(zent), zent)
		if img == null:
			return ""
		if _save_resized_png(img, dst_dir.path_join("textures").path_join(out_png), 2048):
			conv_tex[key] = out_png
			return out_png
		return ""

	var ensure_sound := func(wname: String) -> String:
		if wname.is_empty():
			return ""
		var key := wname.get_file().to_lower()
		if copied_snd.has(key):
			return str(copied_snd[key])
		var zent := _find_zip_entry_ci(entry_map, wname)
		if zent.is_empty():
			return ""
		var out_f := zent.get_file()
		if _write_bytes(dst_dir.path_join("sounds").path_join(out_f), zr.read_file(zent)):
			copied_snd[key] = out_f
			return out_f
		return ""

	var register_extra_mat := func(mat_n: String) -> void:
		if mat_n.is_empty():
			return
		var resolved_key := mat_n
		if not raw_mats.has(resolved_key):
			resolved_key = str(raw_mats_ci.get(mat_n.to_lower(), ""))
		if resolved_key.is_empty() or not raw_mats.has(resolved_key) or extra_mats_out.has(resolved_key):
			return
		var mi: Dictionary = raw_mats[resolved_key]
		var tlist: Array = []
		for tx in mi.get("textures", []):
			var p: String = ensure_tex.call(str(tx))
			if not p.is_empty():
				tlist.append(p)
		var alist: Array = []
		for ax in mi.get("anim_textures", []):
			var p: String = ensure_tex.call(str(ax))
			if not p.is_empty():
				alist.append(p)
		var spec_p: String = ensure_tex.call(str(mi.get("specular_tex", "")))
		if spec_p.is_empty() and alist.is_empty() and tlist.size() >= 2:
			spec_p = tlist[1]
		var em_tex_p: String = ensure_tex.call(str(mi.get("emissive_tex", "")))
		var norm_p: String = ensure_tex.call(str(mi.get("normal_tex", "")))
		var em := {
			"albedo": alist[0] if alist.size() >= 1 else (tlist[0] if tlist.size() >= 1 else ""),
			"specular": spec_p,
			"double_sided": bool(mi.get("double_sided", false)),
		}
		if alist.size() >= 2:
			em["albedo_on"] = alist[1]
		if not em_tex_p.is_empty():
			em["emissive_tex"] = em_tex_p
		if not norm_p.is_empty():
			em["normal"] = norm_p
		if mi.has("emissive"):
			em["emissive"] = mi["emissive"]
		if mi.get("diffuse") != null:
			em["diffuse"] = mi["diffuse"]
		if bool(mi.get("alpha_cutout", false)):
			em["alpha_cutout"] = true
			if mi.has("alpha_threshold"):
				em["alpha_threshold"] = float(mi["alpha_threshold"])
		if bool(mi.get("alpha_blend", false)) and not bool(mi.get("alpha_cutout", false)):
			em["alpha_blend"] = true
		if bool(mi.get("additive", false)):
			em["additive"] = true
		if bool(mi.get("unshaded", false)):
			em["unshaded"] = true
		if not bool(mi.get("depth_write", true)):
			em["depth_write"] = false
		if bool(mi.get("env_chrome", false)):
			em["env_chrome"] = true
		if bool(mi.get("is_renderdash", false)):
			em["is_renderdash"] = true
		if bool(mi.get("invisible", false)):
			em["invisible"] = true
		extra_mats_out[resolved_key] = em

	# Register all parsed Ogre .material entries once upfront (converts referenced textures once)
	for rmk in raw_mats.keys():
		register_extra_mat.call(str(rmk))

	var configs_out: Array = []
	var first_preview := ""
	var total_cfgs := maxi(1, truck_entries.size())

	for ci in range(truck_entries.size()):
		var t_entry := str(truck_entries[ci])
		var t_fname := t_entry.get_file()
		var t_stem := t_fname.get_basename()
		var pct := 25.0 + 62.0 * (float(ci) / float(total_cfgs))
		progress_changed.emit(pct, "Converting %s (%d/%d)..." % [t_fname, ci + 1, total_cfgs])

		var t_bytes := zr.read_file(t_entry)
		_write_bytes(dst_dir.path_join(t_fname), t_bytes)
		var meta := _parse_truck_meta(t_bytes.get_string_from_utf8(), t_fname)

		var cfg_meshes: Array = []
		for mname in meta["meshes"]:
			var ms := str(mname)
			var mkey := ms.to_lower()
			var zent := _find_zip_entry_ci(entry_map, ms)
			if not zent.is_empty():
				if not conv_meshes.has(mkey):
					var raw_m := zr.read_file(zent)
					var ror_bytes: PackedByteArray = sim_node.convert_ogre_mesh_bytes(raw_m, true)
					if not ror_bytes.is_empty():
						_write_bytes(dst_dir.path_join("meshes").path_join(ms.get_basename() + ".rormesh"), ror_bytes)
						conv_meshes[mkey] = true
				if conv_meshes.has(mkey):
					cfg_meshes.append(ms)
			elif not find_shared_rormesh_path(ms).is_empty():
				# Vehicle prop references a standard upstream RoR shared mesh (e.g. dashboard.mesh, seat.mesh, beacon.mesh)!
				cfg_meshes.append(ms)

		for bm in meta.get("band_mats", []):
			register_extra_mat.call(str(bm))
		var sm_mat := str(meta.get("submesh_material", ""))
		if not sm_mat.is_empty():
			register_extra_mat.call(sm_mat)
		for tx in meta.get("textures", []):
			ensure_tex.call(str(tx))

		# Resolve soundscripts
		var cfg_sounds: Dictionary = {}
		var eng_scripts: Array = []
		for ss_ref in meta.get("sound_sources", []):
			var ss_key := str(ss_ref).to_lower()
			if not raw_ss.has(ss_key):
				continue
			var ss: Dictionary = raw_ss[ss_key]
			var trig := str(ss.get("trigger_source", ""))
			var psrc := str(ss.get("pitch_source", ""))
			var layers: Array = []
			for sitem in ss.get("sounds", []):
				var wf: String = ensure_sound.call(str(sitem.get("file", "")))
				if not wf.is_empty():
					layers.append({"ref_pitch": float(sitem.get("ref_pitch", 0.0)), "file": wf, "is_silence": wf.to_lower().find("silence") != -1})
			var start_s: Variant = null
			if ss.get("start_sound") is Dictionary:
				var wf: String = ensure_sound.call(str((ss["start_sound"] as Dictionary).get("file", "")))
				if not wf.is_empty():
					start_s = {"ref_pitch": float((ss["start_sound"] as Dictionary).get("ref_pitch", 0.0)), "file": wf}
			if layers.is_empty() and start_s == null:
				continue
			var role := trig
			if trig == "always_on":
				if psrc.find("air") != -1:
					role = "wind"
				elif psrc.find("turbo") != -1:
					role = "turbo"
				else:
					role = "rollin"
			elif trig == "screetch":
				role = "skid"
			elif trig == "turbo" or trig == "turbo_bov" or psrc.find("turbo") != -1:
				role = "turbo"
			elif trig == "air_purge" or trig == "parking_brake" or ss_key.find("airbrake") != -1 or ss_key.find("air_purge") != -1 or ss_key.find("pbrake") != -1:
				role = "airbrake"
			elif trig == "brake":
				role = "skid" if (ss_key.find("squeal") != -1) else "airbrake"
			elif trig == "reverse_beep" or trig == "reverse_gear" or ss_key.find("reverse") != -1 or ss_key.find("beep") != -1:
				role = "reverse_beep"
			elif trig == "hydraulics" or trig == "pump" or trig.begins_with("command") or ss_key.find("hydro") != -1 or ss_key.find("pump") != -1:
				role = "hydraulics"
			elif ss_key.find("siren") != -1 or ss_key.find("police") != -1:
				role = "siren"
			elif trig == "horn" or ss_key.find("horn") != -1:
				role = "horn"
			var eo := {
				"name": str(ss.get("name", ss_ref)),
				"pitch_source": psrc,
				"pitch_factors": ss.get("pitch_factors", [0.0, 1.0]),
				"gain_source": str(ss.get("gain_source", "")),
				"gain_factors": ss.get("gain_factors", [0.2, 0.3]),
				"sounds": layers,
				"start_sound": start_s,
			}
			if bool(ss.get("in_step", false)):
				eo["in_step"] = true
			if role == "engine":
				eng_scripts.append(eo)
				if not cfg_sounds.has("engine"):
					cfg_sounds["engine"] = eo
			else:
				cfg_sounds[role] = eo
		if not eng_scripts.is_empty():
			cfg_sounds["engine_scripts"] = eng_scripts

		# Per-config preview image (supports official RoR '<file.truck>-mini.png' AND '<stem>-mini/.mini/_mini' across PNG/JPG/DDS/WebP!)
		var cfg_prev := ""
		var prev_exts := ["png", "jpg", "jpeg", "dds", "webp"]
		var prev_cands: Array[String] = []
		for pext in prev_exts:
			prev_cands.append(t_fname + "-mini." + pext)
			prev_cands.append(t_fname + ".mini." + pext)
			prev_cands.append(t_stem + "-mini." + pext)
			prev_cands.append(t_stem + ".mini." + pext)
			prev_cands.append(t_stem + "_mini." + pext)
			prev_cands.append(t_stem + "-preview." + pext)
			prev_cands.append(t_stem + "_preview." + pext)
		for pcand in prev_cands:
			var zent := _find_zip_entry_ci(entry_map, pcand)
			if not zent.is_empty():
				var pimg := _decode_image_bytes(zr.read_file(zent), zent)
				if pimg != null:
					var pout := t_stem + "-mini.png"
					if _save_resized_png(pimg, dst_dir.path_join(pout), 512):
						cfg_prev = pout
						if first_preview.is_empty():
							_save_resized_png(pimg, dst_dir.path_join("preview.png"), 512)
							first_preview = "preview.png"
						break

		configs_out.append({
			"id": _sanitize_id(t_stem),
			"name": str(meta["name"]),
			"category": str(meta["category"]),
			"truck_file": t_fname,
			"preview": cfg_prev,
			"has_flexbodies": bool(meta["has_flexbodies"]),
			"submesh_material": sm_mat,
			"meshes": cfg_meshes,
			"engine_type": str(meta["engine_type"]),
			"drivetrain": str(meta["drivetrain"]),
			"torque_nm": float(meta["torque_nm"]),
			"idle_rpm": int(meta["idle_rpm"]),
			"max_rpm": int(meta["max_rpm"]),
			"gears": int(meta["gears"]),
			"est_top_speed_kmh": int(meta["est_top_speed_kmh"]),
			"approx_mass_kg": int(meta["approx_mass_kg"]),
			"node_count": int(meta["node_count"]),
			"beam_count": int(meta["beam_count"]),
			"command_count": int(meta["command_count"]),
			"sounds": cfg_sounds,
			"cam_dist": float(meta["cam_dist"]),
			"cam_height": float(meta["cam_height"]),
			"default_overlay": 2,
			"guid": str(meta.get("guid", "")),
			"default_skin": str(meta.get("default_skin", "")),
		})

	if first_preview.is_empty():
		for base in ["preview", "cover", "thumbnail", "thumb", "icon", "mini", zip_stem + "-mini", zip_stem + ".mini"]:
			for ext in ["png", "jpg", "jpeg", "dds", "webp"]:
				var entry := _find_zip_entry_ci(entry_map, base + "." + ext)
				if not entry.is_empty() and _save_resized_png(_decode_image_bytes(zr.read_file(entry), entry), dst_dir.path_join("preview.png"), 512):
					first_preview = "preview.png"
					break
			if not first_preview.is_empty():
				break
	# Broad archive scan for any RoR '-mini' / '.mini' / 'preview' / 'cover' / 'thumb' / 'screenshot' cover image!
	if first_preview.is_empty():
		var img_exts := {"png": true, "jpg": true, "jpeg": true, "dds": true, "webp": true}
		for ek in entry_map.keys():
			var fn_low: String = str(ek).get_file().to_lower()
			var fext: String = fn_low.get_extension()
			if not img_exts.has(fext):
				continue
			var looks_cover: bool = (
				fn_low.find("-mini.") != -1 or fn_low.find(".mini.") != -1 or fn_low.find("_mini.") != -1 or
				fn_low.find("preview") != -1 or fn_low.find("cover") != -1 or
				fn_low.find("thumb") != -1 or fn_low.find("screenshot") != -1
			)
			var looks_tex_map: bool = (
				fn_low.find("normal") != -1 or fn_low.find("_nm.") != -1 or fn_low.find("spec") != -1 or
				fn_low.find("bump") != -1 or fn_low.find("damage") != -1 or fn_low.find("light") != -1 or
				fn_low.find("glass") != -1 or fn_low.find("wheel") != -1 or fn_low.find("tire") != -1 or
				fn_low.find("dash") != -1 or fn_low.find("interior") != -1
			)
			if looks_cover and not looks_tex_map:
				var zpath: String = str(entry_map[ek])
				if _save_resized_png(_decode_image_bytes(zr.read_file(zpath), zpath), dst_dir.path_join("preview.png"), 512):
					first_preview = "preview.png"
					break
	# RoR SkinZip (.skin) definitions shipped inside the vehicle archive
	var skins_out: Array = []
	if not skin_entries.is_empty():
		progress_changed.emit(90.0, "Importing skins...")
		skins_out = _import_skin_defs(zr, skin_entries, entry_map, ensure_tex, dst_dir)
	zr.close()
	cleanup_fn.call()

	if configs_out.is_empty():
		_remove_dir_recursive(dst_dir)
		return {"ok": false, "error": "Failed to parse any valid vehicle/trailer/prop configs from archive."}

	for c in configs_out:
		if str(c["preview"]).is_empty() and not first_preview.is_empty():
			c["preview"] = first_preview

	progress_changed.emit(92.0, "Writing manifest & registering mod...")
	var primary: Dictionary = configs_out[0]
	var hub_meta_early: Dictionary = opts.get("hub_meta", {}) if opts.get("hub_meta") is Dictionary else {}
	var fam_name := str(hub_meta_early.get("title", "")).strip_edges()
	if fam_name.is_empty():
		var clean_stem := zip_stem.replace(".zip.part", "").replace(".part", "").replace(".zip", "").replace("_", " ").replace("-", " ").strip_edges()
		if configs_out.size() == 1 or clean_stem.is_empty() or clean_stem.to_lower().begins_with("mod "):
			fam_name = str(primary["name"])
		else:
			fam_name = clean_stem
	var veh_cnt := 0
	var prop_cnt := 0
	var trl_cnt := 0
	for c in configs_out:
		var cc := str(c["category"])
		if cc == "vehicle": veh_cnt += 1
		elif cc == "prop": prop_cnt += 1
		elif cc == "trailer": trl_cnt += 1
	var fam_cat := "vehicle" if veh_cnt > 0 else ("trailer" if trl_cnt > 0 else "prop")

	var manifest := {
		"id": mod_id,
		"name": fam_name,
		"category": fam_cat,
		"is_user_mod": true,
		"truck_file": primary["truck_file"],
		"preview": first_preview,
		"has_flexbodies": primary["has_flexbodies"],
		"submesh_material": primary["submesh_material"],
		"meshes": primary["meshes"],
		"engine_type": primary["engine_type"],
		"drivetrain": primary["drivetrain"],
		"torque_nm": primary["torque_nm"],
		"idle_rpm": primary["idle_rpm"],
		"max_rpm": primary["max_rpm"],
		"gears": primary["gears"],
		"est_top_speed_kmh": primary["est_top_speed_kmh"],
		"approx_mass_kg": primary["approx_mass_kg"],
		"node_count": primary["node_count"],
		"beam_count": primary["beam_count"],
		"command_count": primary["command_count"],
		"cam_dist": primary["cam_dist"],
		"cam_height": primary["cam_height"],
		"default_overlay": 2,
		"extra_materials": extra_mats_out,
		"configs": configs_out,
	}
	if not skins_out.is_empty():
		manifest["skins"] = skins_out
	var saved_hub_cover := _save_hub_cover(opts, dst_dir)
	if first_preview.is_empty() and not saved_hub_cover.is_empty():
		first_preview = saved_hub_cover
		manifest["preview"] = first_preview
		for config in configs_out:
			if str(config["preview"]).is_empty():
				config["preview"] = first_preview
	elif not saved_hub_cover.is_empty():
		# ModHub mods with a curated repository cover: keep hub_cover.png for clean garage card & empty configs!
		manifest["hub_cover"] = saved_hub_cover
		for config in configs_out:
			if str(config["preview"]).is_empty():
				config["preview"] = saved_hub_cover
	var fa := FileAccess.open(dst_dir.path_join("vehicle.json"), FileAccess.WRITE)
	if fa == null:
		_remove_dir_recursive(dst_dir)
		return {"ok": false, "error": "Could not write vehicle.json to user storage."}
	fa.store_string(JSON.stringify(manifest, "\t"))
	fa.close()

	persist_hub_meta.call(dst_dir, first_preview)
	if not commit_staging.call():
		return {"ok": false, "error": "Failed to atomically swap updated mod directory (previous version preserved)."}

	var hub_meta_dict: Dictionary = opts.get("hub_meta", {}) if opts.get("hub_meta") is Dictionary else {}
	var display_name := str(hub_meta_dict.get("title", "")).strip_edges()
	if display_name.is_empty():
		display_name = fam_name
	var hub_cover_url := str(hub_meta_dict.get("primary_image_url", hub_meta_dict.get("thumbnail_url", "")))
	var extra_reg := {
		"hub_id": str(opts.get("hub_id", hub_meta_dict.get("id", ""))),
		"version": str(opts.get("version", hub_meta_dict.get("version", "1.0.0"))),
		"archive": zip_stem.get_file() + ".zip",
		"sha256": actual_sha,
		"source": "modhub" if not str(opts.get("hub_id", hub_meta_dict.get("id", ""))).is_empty() else "manual",
		"category_slug": str(hub_meta_dict.get("category_slug", fam_cat)),
		"category_name": str(hub_meta_dict.get("category_name", "")),
		"original_author": str(hub_meta_dict.get("original_author", "")),
		"publisher": str(hub_meta_dict.get("publisher", "")),
		"license_name": str(hub_meta_dict.get("license_name", "")),
		"archive_size": int(hub_meta_dict.get("archive_size", 0)),
		"short_description": str(hub_meta_dict.get("short_description", "")),
	}
	_register_installed_mod(mod_id, display_name, fam_cat, configs_out.size(), final_dir, first_preview, extra_reg)
	progress_changed.emit(100.0, "Installed '%s' (%d config%s)!" % [display_name, configs_out.size(), "s" if configs_out.size() != 1 else ""])
	return {
		"ok": true,
		"id": mod_id,
		"name": display_name,
		"category": fam_cat,
		"configs": configs_out.size(),
		"dir": final_dir,
		"sha256": actual_sha,
		"needs_preview": first_preview.is_empty(),
		"hub_cover_url": hub_cover_url,
	}

static func _register_installed_mod(mod_id: String, mod_name: String, category: String, config_count: int, dir_path: String, preview_rel: String, extra: Dictionary = {}) -> void:
	var mods := load_installed_mods()
	var updated: Array = []
	for m in mods:
		if str(m.get("id", "")) != mod_id:
			updated.append(m)
	var default_manifest := dir_path.path_join("terrain.json" if category == "map" else "vehicle.json")
	var rec := {
		"id": mod_id,
		"name": mod_name,
		"category": category,
		"configs": config_count,
		"dir": dir_path,
		"manifest": default_manifest,
		"preview": dir_path.path_join(preview_rel) if not preview_rel.is_empty() else "",
		"installed_at": int(Time.get_unix_time_from_system()),
	}
	for k in extra.keys():
		rec[k] = extra[k]
	updated.append(rec)
	save_installed_mods(updated)

static func _extract_rormesh_materials(data: PackedByteArray) -> Array[String]:
	var out: Array[String] = []
	if data.size() < 12:
		return out
	if data[0] != 0x52 or data[1] != 0x4F or data[2] != 0x52 or data[3] != 0x4D: # "RORM"
		return out
	var ver := data.decode_u32(4)
	if ver == 3:
		var sub_count := data.decode_u32(8)
		var off := 12
		for _si in range(sub_count):
			if off + 4 > data.size():
				break
			var mlen := data.decode_u32(off)
			off += 4
			if off + int(mlen) + 8 > data.size():
				break
			var mname := data.slice(off, off + int(mlen)).get_string_from_utf8()
			if not mname.is_empty():
				out.append(mname)
			off += int(mlen)
			var vc := data.decode_u32(off)
			var ic := data.decode_u32(off + 4)
			off += 8 + int(vc) * 32 + int(ic) * 4
	elif ver == 1 or ver == 2:
		var mlen := data.decode_u32(8)
		if 12 + int(mlen) <= data.size():
			var mname := data.slice(12, 12 + int(mlen)).get_string_from_utf8()
			if not mname.is_empty():
				out.append(mname)
	return out

static func _save_terrain_tex_png(img: Image, dst_path: String, max_dim: int = 512) -> bool:
	if img == null or img.is_empty():
		return false
	if img.is_compressed():
		img.decompress()
	var w := img.get_width()
	var h := img.get_height()
	if max_dim > 0 and (w > max_dim or h > max_dim):
		var scale := float(max_dim) / float(maxi(w, h))
		img.resize(maxi(1, int(round(w * scale))), maxi(1, int(round(h * scale))), Image.INTERPOLATE_BILINEAR)
	# Strip bogus all-zero or fully-opaque alpha (common in legacy DXT1/DXT5 terrain textures) so GPUs use early-Z!
	if img.detect_alpha() == Image.ALPHA_NONE:
		if img.get_format() != Image.FORMAT_RGB8:
			img.convert(Image.FORMAT_RGB8)
	else:
		# Check for bogus all-zero alpha channel while RGB has image data
		var step_x := maxi(1, img.get_width() / 16)
		var step_y := maxi(1, img.get_height() / 16)
		var max_a := 0.0
		var max_rgb := 0.0
		for py in range(0, img.get_height(), step_y):
			for px in range(0, img.get_width(), step_x):
				var c := img.get_pixel(px, py)
				if c.a > max_a: max_a = c.a
				var m := maxf(c.r, maxf(c.g, c.b))
				if m > max_rgb: max_rgb = m
		if max_a < 0.02 and max_rgb > 0.04:
			img.convert(Image.FORMAT_RGB8)
	return img.save_png(dst_path) == OK

static func _guess_ground_model_from_tex(tex_name: String) -> String:
	var low := tex_name.to_lower()
	if low.find("sand") != -1: return "sand"
	if low.find("cracked") != -1 or low.find("gravel") != -1 or low.find("trail") != -1: return "gravel"
	if low.find("dirt") != -1 or low.find("earth") != -1 or low.find("soil") != -1: return "dirt"
	if low.find("grass") != -1 or low.find("moss") != -1 or low.find("meadow") != -1 or low.find("turf") != -1 or low.find("forest") != -1 or low.find("leaf") != -1 or low.find("leaves") != -1 or low.find("pasto") != -1: return "grass"
	if low.find("mud") != -1: return "mud"
	if low.find("asphalt") != -1 or low.find("road") != -1 or low.find("calle") != -1: return "asphalt"
	if low.find("ice") != -1 or low.find("snow") != -1: return "ice"
	if low.find("cobble") != -1 or low.find("stone") != -1 or low.find("rock") != -1: return "rock"
	return "concrete"

static func _build_box_rormesh(x0: float, x1: float, y0: float, y1: float, z0: float, z1: float, mat_name: String = "box_col") -> PackedByteArray:
	var xmin := minf(x0, x1); var xmax := maxf(x0, x1)
	var ymin := minf(y0, y1); var ymax := maxf(y0, y1)
	var zmin := minf(z0, z1); var zmax := maxf(z0, z1)
	var faces := [
		[Vector3(xmax, ymin, zmin), Vector3(xmax, ymax, zmin), Vector3(xmax, ymax, zmax), Vector3(xmax, ymin, zmax), Vector3(1, 0, 0)],
		[Vector3(xmin, ymin, zmax), Vector3(xmin, ymax, zmax), Vector3(xmin, ymax, zmin), Vector3(xmin, ymin, zmin), Vector3(-1, 0, 0)],
		[Vector3(xmin, ymax, zmin), Vector3(xmin, ymax, zmax), Vector3(xmax, ymax, zmax), Vector3(xmax, ymax, zmin), Vector3(0, 1, 0)],
		[Vector3(xmin, ymin, zmax), Vector3(xmin, ymin, zmin), Vector3(xmax, ymin, zmin), Vector3(xmax, ymin, zmax), Vector3(0, -1, 0)],
		[Vector3(xmin, ymin, zmax), Vector3(xmax, ymin, zmax), Vector3(xmax, ymax, zmax), Vector3(xmin, ymax, zmax), Vector3(0, 0, 1)],
		[Vector3(xmax, ymin, zmin), Vector3(xmin, ymin, zmin), Vector3(xmin, ymax, zmin), Vector3(xmax, ymax, zmin), Vector3(0, 0, -1)],
	]
	var mb := mat_name.to_utf8_buffer()
	var total := 12 + mb.size() + 8 + 24 * 32 + 36 * 4
	var buf := PackedByteArray()
	buf.resize(total)
	buf[0] = 0x52; buf[1] = 0x4F; buf[2] = 0x52; buf[3] = 0x4D
	buf.encode_u32(4, 1)
	buf.encode_u32(8, mb.size())
	for bi in range(mb.size()):
		buf[12 + bi] = mb[bi]
	var off := 12 + mb.size()
	buf.encode_u32(off, 24)
	buf.encode_u32(off + 4, 36)
	off += 8
	var idx_off := off + 24 * 32
	for fi in range(6):
		var f: Array = faces[fi]
		var n: Vector3 = f[4]
		var uvs := [Vector2(0, 0), Vector2(0, 1), Vector2(1, 1), Vector2(1, 0)]
		for vi in range(4):
			var p: Vector3 = f[vi]
			var uv: Vector2 = uvs[vi]
			var vo := off + (fi * 4 + vi) * 32
			buf.encode_float(vo + 0, p.x); buf.encode_float(vo + 4, p.y); buf.encode_float(vo + 8, p.z)
			buf.encode_float(vo + 12, n.x); buf.encode_float(vo + 16, n.y); buf.encode_float(vo + 20, n.z)
			buf.encode_float(vo + 24, uv.x); buf.encode_float(vo + 28, uv.y)
		var base := fi * 4
		var io := idx_off + fi * 24
		buf.encode_u32(io + 0, base); buf.encode_u32(io + 4, base + 1); buf.encode_u32(io + 8, base + 2)
		buf.encode_u32(io + 12, base); buf.encode_u32(io + 16, base + 2); buf.encode_u32(io + 20, base + 3)
	return buf

static func _parse_odef_text(text: String) -> Dictionary:
	# Exact upstream ODefFileFormat.cpp parser (LOD header, end terminator, virtual boxes, rotate/boxrot, nocast, setMeshMaterial, usefriction!)
	var non_empty: Array[String] = []
	for raw in text.split("\n"):
		var s := raw.strip_edges()
		if s.is_empty() or s.begins_with("//") or s.begins_with(";"):
			continue
		non_empty.append(s)
	if non_empty.is_empty():
		return {}
	var start_idx := 0
	if non_empty[0] == "LOD" and non_empty.size() >= 2:
		start_idx = 1
	var visual_mesh := non_empty[start_idx]
	var scale := [1.0, 1.0, 1.0]
	var body_start := start_idx + 1
	if non_empty.size() > start_idx + 1:
		var sp := _split_comma_or_ws(non_empty[start_idx + 1], 3)
		if sp.size() >= 3 and sp[0].is_valid_float():
			scale = [float(sp[0]), float(sp[1]), float(sp[2])]
			body_start = start_idx + 2
	var mode_standard := false
	var cast_shadows := true
	var mat_override := ""
	var is_ror_spawner := false
	var events: Array = []
	var col_meshes: Array = []
	var col_boxes: Array = []
	var in_mesh := false
	var cur_col_mesh := ""
	var cur_col_gm := "concrete"
	var cur_col_virt := false
	var in_box := false
	var cur_box_coords: Array = []
	var cur_box_gm := "concrete"
	var cur_box_rot := [0.0, 0.0, 0.0]
	var cur_box_rotating := false
	var cur_box_virt := false

	for li in range(body_start, non_empty.size()):
		var line := non_empty[li]
		var low := line.to_lower()
		if low == "end":
			break
		if low == "standard":
			mode_standard = true
		elif low == "nocast":
			cast_shadows = false
		elif low.begins_with("setmeshmaterial ") and line.length() > 16:
			mat_override = line.substr(16).strip_edges()
		elif low.begins_with("event "):
			var ev := line.substr(6).strip_edges()
			events.append(ev)
			if low.find("spawnzone") != -1 or low.find("shoptruck") != -1 or low.find("shop") != -1:
				is_ror_spawner = true
		elif low == "virtual":
			if in_box:
				cur_box_virt = true
			elif in_mesh:
				cur_col_virt = true
		elif low == "beginmesh":
			in_mesh = true
			cur_col_mesh = ""
			cur_col_gm = "concrete"
			cur_col_virt = false
		elif low == "endmesh":
			if in_mesh and not cur_col_virt and not cur_col_mesh.is_empty():
				col_meshes.append({"mesh": cur_col_mesh, "ground_model": cur_col_gm})
			in_mesh = false
		elif in_mesh and low.begins_with("mesh "):
			cur_col_mesh = line.substr(5).strip_edges()
		elif in_mesh and (low.begins_with("stdfriction ") or low.begins_with("usefriction ")):
			cur_col_gm = line.substr(12).strip_edges().to_lower()
		elif low == "beginbox":
			in_box = true
			cur_box_coords = []
			cur_box_gm = "concrete"
			cur_box_rot = [0.0, 0.0, 0.0]
			cur_box_rotating = false
			cur_box_virt = false
		elif low == "endbox":
			# CRITICAL: Virtual boxes (triggers, repair bays, checkpoints, camera zones) are NEVER solid obstacles!
			if in_box and not cur_box_virt and cur_box_coords.size() >= 6:
				col_boxes.append({
					"coords": cur_box_coords,
					"rot": cur_box_rot,
					"rotating": cur_box_rotating,
					"ground_model": cur_box_gm,
				})
			in_box = false
		elif in_box and low.begins_with("boxcoords"):
			var bp := _split_comma_or_ws(line.substr(9).strip_edges(), 6)
			if bp.size() >= 6:
				cur_box_coords = [float(bp[0]), float(bp[1]), float(bp[2]), float(bp[3]), float(bp[4]), float(bp[5])]
		elif in_box and low.begins_with("rotate"):
			var rp := _split_comma_or_ws(line.substr(6).strip_edges(), 3)
			if rp.size() >= 3 and rp[0].is_valid_float():
				cur_box_rot = [float(rp[0]), float(rp[1]), float(rp[2])]
				cur_box_rotating = true
		elif in_box and (low.begins_with("stdfriction ") or low.begins_with("usefriction ")):
			cur_box_gm = line.substr(12).strip_edges().to_lower()

	return {
		"visual_mesh": visual_mesh,
		"scale": scale,
		"mode_standard": mode_standard,
		"cast_shadows": cast_shadows,
		"mat_override": mat_override,
		"is_ror_spawner": is_ror_spawner,
		"events": events,
		"collision_meshes": col_meshes,
		"collision_boxes": col_boxes,
	}

func _import_terrain_zip(
	zr: ZIPReader,
	files: PackedStringArray,
	entry_map: Dictionary,
	terrn_entries: Array,
	mat_entries: Array,
	has_terrain_json: bool,
	terrain_json_entry: String,
	has_rormesh: bool,
	zip_path: String,
	actual_sha: String,
	sim_node: Object,
	opts: Dictionary,
	cleanup_fn: Callable
) -> Dictionary:
	# Reads from the map archive or, for "assetpack://<n>|<entry>" paths, from an attached asset pack.
	var zsrc := ArchiveSource.new()
	zsrc.main = zr
	progress_changed.emit(12.0, "Preparing map folder...")
	var zip_stem := _extract_clean_zip_stem(zip_path)
	if zip_stem.is_empty():
		if not terrn_entries.is_empty():
			zip_stem = str(terrn_entries[0]).get_file().get_basename()
		elif not terrain_json_entry.is_empty():
			var pdir := terrain_json_entry.get_base_dir().get_file()
			zip_stem = pdir if not pdir.is_empty() else "rixof_map"
		else:
			zip_stem = "ror_map"

	var mod_id := str(opts.get("target_mod_id", "")).strip_edges()
	if mod_id.is_empty():
		var hub_id_opt := str(opts.get("hub_id", "")).strip_edges()
		if not hub_id_opt.is_empty():
			mod_id = "hub_" + _sanitize_id(hub_id_opt)
		else:
			mod_id = "map_" + _sanitize_id(zip_stem)

	var final_dir := MODS_TERRAINS_DIR.path_join(mod_id)
	var dst_dir := final_dir + "_staging_%d" % Time.get_ticks_msec()
	_remove_dir_recursive(dst_dir)
	DirAccess.make_dir_recursive_absolute(dst_dir.path_join("meshes"))
	DirAccess.make_dir_recursive_absolute(dst_dir.path_join("textures"))

	var commit_staging := func() -> bool:
		var bak_dir := final_dir + "_bak_%d" % Time.get_ticks_msec()
		var had_old := DirAccess.dir_exists_absolute(final_dir)
		if had_old:
			if DirAccess.rename_absolute(final_dir, bak_dir) != OK:
				_remove_dir_recursive(dst_dir)
				return false
		if DirAccess.rename_absolute(dst_dir, final_dir) != OK:
			if had_old:
				DirAccess.rename_absolute(bak_dir, final_dir)
			_remove_dir_recursive(dst_dir)
			return false
		if had_old:
			_remove_dir_recursive(bak_dir)
		return true

	var persist_hub_meta := func(target_dir: String, preview_rel: String) -> void:
		var hub_meta: Variant = opts.get("hub_meta", null)
		if hub_meta is Dictionary and not (hub_meta as Dictionary).is_empty():
			var copy_meta: Dictionary = (hub_meta as Dictionary).duplicate(true)
			copy_meta["local_mod_id"] = mod_id
			copy_meta["archive_sha256"] = actual_sha
			if not preview_rel.is_empty():
				copy_meta["local_preview"] = final_dir.path_join(preview_rel)
			var mfa := FileAccess.open(target_dir.path_join("modhub_meta.json"), FileAccess.WRITE)
			if mfa != null:
				mfa.store_string(JSON.stringify(copy_meta, "\t"))
				mfa.close()

	# Fast path: pre-converted Rixof map pack (terrain.json + .rormesh)
	if has_terrain_json and has_rormesh:
		progress_changed.emit(45.0, "Extracting Rixof map package...")
		var root_prefix := ""
		if terrain_json_entry.find("/") != -1:
			root_prefix = terrain_json_entry.get_base_dir() + "/"
		for f in files:
			var fs := str(f)
			if fs.ends_with("/") or fs.begins_with("__MACOSX") or fs.find("/__MACOSX") != -1:
				continue
			var rel := fs
			if not root_prefix.is_empty() and rel.begins_with(root_prefix):
				rel = rel.substr(root_prefix.length())
			if rel.is_empty():
				continue
			_write_bytes(dst_dir.path_join(rel), zsrc.read_file(fs))
		zr.close()
		cleanup_fn.call()
		var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(dst_dir.path_join("terrain.json")))
		if not (parsed is Dictionary):
			_remove_dir_recursive(dst_dir)
			return {"ok": false, "error": "Invalid terrain.json inside map package."}
		var tdict: Dictionary = parsed
		tdict["id"] = mod_id
		var cover := str(tdict.get("preview", ""))
		var saved_hub_cover := _save_hub_cover(opts, dst_dir)
		if (cover.is_empty() or not FileAccess.file_exists(dst_dir.path_join(cover))) and not saved_hub_cover.is_empty():
			cover = saved_hub_cover
			tdict["preview"] = cover
		var tfa := FileAccess.open(dst_dir.path_join("terrain.json"), FileAccess.WRITE)
		if tfa != null:
			tfa.store_string(JSON.stringify(tdict, "\t"))
			tfa.close()
		persist_hub_meta.call(dst_dir, cover)
		if not commit_staging.call():
			return {"ok": false, "error": "Failed to finalize map directory."}
		var hub_meta_f: Dictionary = opts.get("hub_meta", {}) if opts.get("hub_meta") is Dictionary else {}
		var dname := str(hub_meta_f.get("title", tdict.get("name", zip_stem))).strip_edges()
		var extra_reg := {
			"hub_id": str(opts.get("hub_id", hub_meta_f.get("id", ""))),
			"version": str(opts.get("version", hub_meta_f.get("version", "1.0.0"))),
			"archive": zip_stem.get_file() + ".zip",
			"sha256": actual_sha,
			"source": "modhub" if not str(opts.get("hub_id", hub_meta_f.get("id", ""))).is_empty() else "manual",
			"category_slug": "maps",
			"category_name": "Карты",
			"manifest": final_dir.path_join("terrain.json"),
			"original_author": str(hub_meta_f.get("original_author", tdict.get("author", ""))),
		}
		_register_installed_mod(mod_id, dname, "map", 1, final_dir, cover, extra_reg)
		progress_changed.emit(100.0, "Map installed!")
		return {"ok": true, "id": mod_id, "name": dname, "category": "map", "configs": 1, "dir": final_dir, "sha256": actual_sha, "needs_preview": cover.is_empty()}

	# Universal Raw RoR .terrn2 Map Conversion Pipeline (Android + Desktop, zero Python!)
	progress_changed.emit(18.0, "Parsing terrain definition (.terrn2)...")
	terrn_entries.sort()
	var terrn_entry := str(terrn_entries[0])
	var terrn_txt := zsrc.read_file(terrn_entry).get_string_from_utf8()

	var map_name := terrn_entry.get_file().get_basename()
	var author := ""
	var geom_cfg := ""
	var traction_cfg := ""
	var start_pos := [256.0, 5.0, 256.0]
	var gravity := -9.81
	var has_water := false
	var water_line := 0.0
	var water_bottom_line := -20.0
	var ambient_color: Array = []
	var sky_color: Array = []
	var caelum_cfg := ""
	var sandstorm_cubemap := ""
	var sight_range := 4500.0
	var tobj_files: Array[String] = []
	var script_files: Array[String] = []
	var assetpack_files: Array[String] = []
	var rixof_spawns: Array = [] # Custom ;rixof_spawn directives in .terrn2!
	var rixof_spawns_ru: Dictionary = {} # id -> {name_ru, description_ru}
	var rixof_spawn_default_id := ""
	var section := ""

	for raw_l in terrn_txt.split("\n"):
		var line := raw_l.strip_edges()
		if line.is_empty():
			continue
		if line.to_lower().begins_with(";rixof_spawn_default "):
			rixof_spawn_default_id = line.substr(21).strip_edges()
			continue
		elif line.to_lower().begins_with(";rixof_spawn_ru "):
			var parts_ru := line.substr(16).split("|")
			if parts_ru.size() >= 2:
				var sid_ru := parts_ru[0].strip_edges()
				if not sid_ru.is_empty():
					rixof_spawns_ru[sid_ru] = {
						"name_ru": parts_ru[1].strip_edges(),
						"description_ru": parts_ru[2].strip_edges() if parts_ru.size() >= 3 else "",
					}
			continue
		elif line.to_lower().begins_with(";rixof_spawn "):
			# Syntax: ;rixof_spawn <id> | <x> <y> <z> | [yaw_deg] | <name> | [preview_rel] | [description]
			var parts_sp := line.substr(13).split("|")
			if parts_sp.size() >= 3:
				var sid := parts_sp[0].strip_edges()
				var coords := _split_comma_or_ws(parts_sp[1].strip_edges(), 3)
				if not sid.is_empty() and coords.size() >= 3 and coords[0].is_valid_float():
					var yaw_deg := 0.0
					var name_idx := 2
					if parts_sp.size() >= 4 and parts_sp[2].strip_edges().is_valid_float():
						yaw_deg = float(parts_sp[2].strip_edges())
						name_idx = 3
					var sp_name := parts_sp[name_idx].strip_edges() if parts_sp.size() > name_idx else sid
					var sp_prev := parts_sp[name_idx + 1].strip_edges() if parts_sp.size() > name_idx + 1 else ""
					var sp_desc := parts_sp[name_idx + 2].strip_edges() if parts_sp.size() > name_idx + 2 else ""
					rixof_spawns.append({
						"id": sid,
						"pos": [float(coords[0]), float(coords[1]), float(coords[2])],
						"yaw": yaw_deg,
						"name": sp_name,
						"preview": sp_prev,
						"description": sp_desc,
					})
			continue
		if line.begins_with("//") or line.begins_with(";") or line.begins_with("#"):
			continue
		if line.begins_with("[") and line.ends_with("]"):
			section = line.substr(1, line.length() - 2).strip_edges().to_lower()
			continue
		var eq := line.find("=")
		if eq != -1:
			var k := line.substr(0, eq).strip_edges()
			var v := line.substr(eq + 1).strip_edges()
			var kl := k.to_lower()
			if section == "general":
				if kl == "name" and not v.is_empty():
					map_name = v
				elif kl == "geometryconfig":
					geom_cfg = v
				elif kl == "tractionmap":
					traction_cfg = v
				elif kl == "startposition":
					var sp := _split_comma_or_ws(v, 3)
					if sp.size() >= 3:
						start_pos = [float(sp[0]), float(sp[1]), float(sp[2])]
				elif kl == "gravity" and v.is_valid_float():
					gravity = float(v)
				elif kl == "water":
					has_water = (v.to_lower() in ["1", "true", "yes"])
				elif kl == "waterline" and v.is_valid_float():
					water_line = float(v)
				elif kl == "waterbottomline" and v.is_valid_float():
					water_bottom_line = float(v)
				elif kl == "ambientcolor":
					var ac := _split_comma_or_ws(v, 3)
					if ac.size() >= 3 and ac[0].is_valid_float():
						ambient_color = [float(ac[0]), float(ac[1]), float(ac[2])]
				elif kl == "skycolor":
					var sc := _split_comma_or_ws(v, 3)
					if sc.size() >= 3 and sc[0].is_valid_float():
						sky_color = [float(sc[0]), float(sc[1]), float(sc[2])]
				elif kl == "caelumconfigfile":
					caelum_cfg = v
				elif kl == "sandstormcubemap":
					sandstorm_cubemap = v
				elif kl == "sightrange" and v.is_valid_float():
					sight_range = float(v)
			elif section == "authors":
				if author.is_empty() and not v.is_empty():
					author = v
			elif section == "objects":
				if kl.ends_with(".tobj"):
					tobj_files.append(k)
			elif section == "scripts":
				if not k.is_empty():
					script_files.append(k)
			elif section == "assetpacks":
				if not k.is_empty():
					assetpack_files.append(k)
		elif section == "objects" and line.to_lower().ends_with(".tobj"):
			tobj_files.append(line)
		elif section == "assetpacks":
			assetpack_files.append(line)

	# [AssetPacks]: shared meshes/textures/materials shipped as separate *.assetpack zips
	# (CacheSystem::LoadAssetPack). Files inside the map archive take priority.
	var missing_assetpacks: Array = []
	for apn in assetpack_files:
		var ap_zip := _installed_assetpack_path(apn)
		var apr := ZIPReader.new()
		if ap_zip.is_empty() or apr.open(ap_zip) != OK:
			missing_assetpacks.append(apn)
			continue
		var ap_idx := zsrc.packs.size()
		zsrc.packs.append(apr)
		for apf in apr.get_files():
			var apfs := str(apf)
			if apfs.ends_with("/") or apfs.find("__MACOSX") != -1:
				continue
			var apfl := apfs.get_file().to_lower()
			var ap_key := "%s%d|%s" % [ASSETPACK_PREFIX, ap_idx, apfs]
			if not entry_map.has(apfl):
				entry_map[apfl] = ap_key
				if apfl.ends_with(".material"):
					mat_entries.append(ap_key)

	# Parse master .otc exactly like upstream OTCParser::LoadMasterConfig (separators "\t:="), then every
	# page X=0..PagesX, Z=0..PagesZ with its own heightmap, raw size/bpp, flips and layer stack.
	# Multi-page terrains are stitched into one grid; nothing outside page 0-0 is dropped.
	var orig_wx := 1024.0
	var world_y := 50.0
	var orig_wz := 1024.0
	var is_flat := false
	var page_size := 1025
	var pages_x := 0
	var pages_z := 0
	var otc_pages: Array = []
	var is_mobile_import := (OS.get_name() == "Android" or OS.get_name() == "iOS")
	var map_tex_max := 512 if is_mobile_import else 1024
	if not geom_cfg.is_empty():
		var otc_entry := _find_zip_entry_ci(entry_map, geom_cfg)
		if not otc_entry.is_empty():
			var kv := _otc_parse_kv(zsrc.read_file(otc_entry).get_string_from_utf8())
			orig_wx = maxf(16.0, _otc_num(kv, "worldsizex", 1024.0))
			world_y = maxf(0.0, _otc_num(kv, "worldsizey", 50.0))
			orig_wz = maxf(16.0, _otc_num(kv, "worldsizez", 1024.0))
			is_flat = _otc_bool(kv, "flat", false)
			page_size = clampi(int(_otc_num(kv, "pagesize", 1025.0)), 3, 4097)
			pages_x = clampi(int(_otc_num(kv, "pagesx", 0.0)), 0, 15)
			pages_z = clampi(int(_otc_num(kv, "pagesz", 0.0)), 0, 15)
			var page_fmt := str(kv.get("pagefileformat", geom_cfg.get_file().get_basename() + "-page-{X}-{Z}.otc"))
			for opx in range(pages_x + 1):
				for opz in range(pages_z + 1):
					var hk := "heightmap.%d.%d" % [opx, opz]
					var pg := {
						"x": opx, "z": opz,
						"heightmap": str(kv.get("heightmapimage.%d.%d" % [opx, opz], "")),
						"raw_size": int(_otc_num(kv, hk + ".raw.size", 1025.0)),
						"raw_bpp": int(_otc_num(kv, hk + ".raw.bpp", 2.0)),
						"flip_x": _otc_bool(kv, hk + ".flipx", false),
						"flip_y": _otc_bool(kv, hk + ".flipy", false),
						"layers": [],
					}
					var pfile := page_fmt.replace("{X}", str(opx)).replace("{Z}", str(opz)).replace("{x}", str(opx)).replace("{z}", str(opz))
					var pent := _find_zip_entry_ci(entry_map, pfile)
					if not pent.is_empty():
						var pc := _otc_parse_page(zsrc.read_file(pent).get_string_from_utf8())
						if not str(pc["heightmap"]).is_empty():
							pg["heightmap"] = pc["heightmap"]
						pg["layers"] = pc["layers"]
					otc_pages.append(pg)
	if is_flat:
		world_y = 0.0

	# Ogre TerrainGroup (ALIGN_X_Z) slot layout: page (x,z) is centred at origin + (x*S, 0, -z*S),
	# with S = max(WorldSizeX, WorldSizeZ) and origin = (WorldSizeX/2, 0, WorldSizeZ/2).
	# Everything is shifted so the stitched terrain spans [0, W] x [0, D] like single-page maps.
	var npx := pages_x + 1
	var npz := pages_z + 1
	var page_world := maxf(orig_wx, orig_wz)
	var world_x := page_world * float(npx)
	var world_z := page_world * float(npz)
	var shift_x := orig_wx * 0.5 - page_world * 0.5
	var shift_z := orig_wz * 0.5 - page_world * 0.5 - float(pages_z) * page_world
	var to_local := func(x: float, z: float) -> Vector2:
		return Vector2(x - shift_x, z - shift_z)

	progress_changed.emit(26.0, "Processing full-precision 16-bit heightmap & terrain layers...")
	# Per-page segment count: native PageSize when it fits, otherwise the largest power of two that keeps
	# the short axis <= 1024 cells (visual chunks stay 1:1 with physics) and the long axis within budget.
	var heightmap_rel := ""
	var heightmap_r16_rel := ""
	var heightmap_size := [0, 0]
	var hm_w := 0
	var hm_h := 0
	var hm_samples := PackedInt32Array()
	var page_segs := page_size - 1
	var seg_lim := mini(1024 / mini(npx, npz), (1024 if is_mobile_import else 2048) / maxi(npx, npz))
	if page_segs > seg_lim:
		page_segs = 1
		while page_segs * 2 <= seg_lim:
			page_segs *= 2
	if not is_flat:
		var any_hm := false
		hm_w = npx * page_segs + 1
		hm_h = npz * page_segs + 1
		hm_samples.resize(hm_w * hm_h)
		hm_samples.fill(0)
		for pg in otc_pages:
			var hfile := str(pg["heightmap"])
			if hfile.is_empty():
				continue
			var hm_entry := _find_zip_entry_ci(entry_map, hfile)
			if hm_entry.is_empty():
				continue
			var ps := _otc_load_page_heights(zsrc.read_file(hm_entry), hm_entry, int(pg["raw_size"]), int(pg["raw_bpp"]), bool(pg["flip_x"]), bool(pg["flip_y"]), page_segs + 1)
			if ps.is_empty():
				continue
			any_hm = true
			var col0 := int(pg["x"]) * page_segs
			var row0 := (pages_z - int(pg["z"])) * page_segs
			for iz in range(page_segs + 1):
				var dst_row := (row0 + iz) * hm_w + col0
				var src_row := iz * (page_segs + 1)
				for ix in range(page_segs + 1):
					hm_samples[dst_row + ix] = ps[src_row + ix]
		if any_hm:
			var out_bytes := PackedByteArray()
			out_bytes.resize(hm_w * hm_h * 2)
			for ii in range(hm_w * hm_h):
				out_bytes.encode_u16(ii * 2, hm_samples[ii])
			_write_bytes(dst_dir.path_join("heightmap.r16"), out_bytes)
			heightmap_r16_rel = "heightmap.r16"
			heightmap_size = [hm_w, hm_h]
		else:
			hm_w = 0
			hm_h = 0
			hm_samples = PackedInt32Array()

	# Splatting & ground map: Ogre sequential layer stack per page, stitched into shared RGBA masks.
	var terrain_splat_out: Dictionary = {}
	var ground_map_rel := ""
	var ground_map_size := [0, 0]
	var ground_palette: Array = []
	var tex_dst := dst_dir.path_join("textures")
	var mesh_dst := dst_dir.path_join("meshes")

	# Global layer list (max 8, Ogre's limit for this shader): layer 0 is page 0-0's base layer,
	# the rest are unique diffuse textures in page order. Shadow-named layers become a macro/AO map.
	var g_layers: Array = []
	var g_index: Dictionary = {}
	var has_blend := false
	var has_shadow := false
	for pg in otc_pages:
		var pls: Array = pg["layers"]
		for li in range(pls.size()):
			var ld: Dictionary = pls[li]
			if li > 0 and _otc_is_shadow_layer(ld):
				has_shadow = true
				continue
			var dkey := str(ld.get("diffuse", "")).to_lower()
			if li > 0:
				has_blend = true
			if not g_index.has(dkey) and g_layers.size() < 8:
				g_index[dkey] = g_layers.size()
				g_layers.append(ld)

	var mask_sz := 512 if is_mobile_import else 1024
	var mp := mini(mask_sz, (1024 if is_mobile_import else 2048) / maxi(npx, npz))
	var mask_w := mp * npx
	var mask_h := mp * npz
	if not g_layers.is_empty():
		var exported_layers: Array = []
		for li in range(g_layers.size()):
			var ld: Dictionary = g_layers[li]
			var dent := _find_zip_entry_ci(entry_map, str(ld.get("diffuse", "")))
			var out_t := "terrain_layer_%d.png" % li
			var saved_diff := false
			if not dent.is_empty():
				saved_diff = _save_terrain_tex_png(_decode_image_bytes(zsrc.read_file(dent), dent), tex_dst.path_join(out_t), map_tex_max)
			var norm_f := str(ld.get("normal", ""))
			var out_n := ""
			if not norm_f.is_empty() and norm_f.to_lower() != str(ld.get("diffuse", "")).to_lower():
				var nent := _find_zip_entry_ci(entry_map, norm_f)
				if not nent.is_empty():
					var cand_n := "terrain_norm_%d.png" % li
					if _save_terrain_tex_png(_decode_image_bytes(zsrc.read_file(nent), nent), tex_dst.path_join(cand_n), 512):
						out_n = cand_n
			exported_layers.append({
				"albedo": out_t if saved_diff else "",
				"normal": out_n,
				"tile_m": maxf(0.5, float(ld.get("tile_m", 8.0))),
				"gm": _guess_ground_model_from_tex(str(ld.get("diffuse", ""))),
			})

		var blend_cache: Dictionary = {}
		var get_blend_rgba := func(bfile: String) -> PackedByteArray:
			var bk := bfile.to_lower()
			if blend_cache.has(bk):
				return blend_cache[bk]
			var out := PackedByteArray()
			var bent := _find_zip_entry_ci(entry_map, bfile) if not bfile.is_empty() else ""
			if not bent.is_empty():
				var bi := _decode_image_bytes(zsrc.read_file(bent), bent)
				if bi != null and not bi.is_empty():
					if bi.is_compressed():
						bi.decompress()
					bi.convert(Image.FORMAT_RGBA8)
					if bi.get_width() != mp or bi.get_height() != mp:
						bi.resize(mp, mp, Image.INTERPOLATE_BILINEAR)
					out = bi.get_data()
			blend_cache[bk] = out
			return out

		var num_blend := exported_layers.size() - 1
		var mask0_rel := ""
		var mask1_rel := ""
		var macro_rel := ""
		var m0 := PackedByteArray()
		var m1 := PackedByteArray()
		var mac := PackedByteArray()
		if num_blend > 0 or has_blend:
			m0.resize(mask_w * mask_h * 4)
			m0.fill(0)
			if num_blend > 4:
				m1.resize(mask_w * mask_h * 4)
				m1.fill(0)
				for ai in range(mask_w * mask_h):
					m1[ai * 4 + 3] = 255
		if has_shadow:
			mac.resize(mask_w * mask_h * 3)
			mac.fill(255)
		const CH_OFF := {"R": 0, "G": 1, "B": 2, "A": 3}
		for pg in otc_pages:
			var pls: Array = pg["layers"]
			if pls.is_empty():
				continue
			var col0 := int(pg["x"]) * mp
			var row0 := (pages_z - int(pg["z"])) * mp
			for li in range(pls.size()):
				var ld: Dictionary = pls[li]
				var ch := int(CH_OFF.get(str(ld.get("channel", "R")), 0))
				var alpha_m := clampf(float(ld.get("alpha", 1.0)), 0.0, 1.0)
				if li > 0 and _otc_is_shadow_layer(ld):
					var sdata: PackedByteArray = get_blend_rgba.call(str(ld.get("blendmap", "")))
					if sdata.is_empty() or mac.is_empty():
						continue
					for y in range(mp):
						var srow := y * mp * 4
						var drow := ((row0 + y) * mask_w + col0) * 3
						for x in range(mp):
							var v := 1.0 - float(sdata[srow + x * 4 + ch]) / 255.0 * alpha_m
							var lum := int(round(clampf(v * 0.40 + 0.60, 0.0, 1.0) * 255.0))
							mac[drow + x * 3] = lum
							mac[drow + x * 3 + 1] = lum
							mac[drow + x * 3 + 2] = lum
					continue
				var gi := int(g_index.get(str(ld.get("diffuse", "")).to_lower(), -1))
				if gi <= 0 or m0.is_empty():
					continue  # page uses the global base layer here, or the layer did not fit in 8
				var buf_is_1 := gi > 4
				if buf_is_1 and m1.is_empty():
					continue
				var off := (gi - 1) % 4
				var bdata := PackedByteArray()
				if li > 0:
					bdata = get_blend_rgba.call(str(ld.get("blendmap", "")))
					if bdata.is_empty():
						continue
				for y in range(mp):
					var srow := y * mp * 4
					var drow := ((row0 + y) * mask_w + col0) * 4
					for x in range(mp):
						# A page whose own base differs from the global base gets that layer at full weight.
						var bv := 255 if bdata.is_empty() else int(round(float(bdata[srow + x * 4 + ch]) * alpha_m))
						if buf_is_1:
							m1[drow + x * 4 + off] = bv
						else:
							m0[drow + x * 4 + off] = bv
		if not m0.is_empty():
			Image.create_from_data(mask_w, mask_h, false, Image.FORMAT_RGBA8, m0).save_png(tex_dst.path_join("terrain_mask_0.png"))
			mask0_rel = "terrain_mask_0.png"
			if not m1.is_empty():
				Image.create_from_data(mask_w, mask_h, false, Image.FORMAT_RGBA8, m1).save_png(tex_dst.path_join("terrain_mask_1.png"))
				mask1_rel = "terrain_mask_1.png"

			# Ground-model map follows the dominant layer of the Ogre sequential blend (256 px per page).
			var gp := mini(256, 1024 / maxi(npx, npz))
			var gm_w := gp * npx
			var gm_h := gp * npz
			var pal: Array = []
			var pal_idx: Dictionary = {}
			var layer_gm_ids: Array[int] = []
			for li in range(exported_layers.size()):
				var gmn := str((exported_layers[li] as Dictionary).get("gm", "gravel"))
				if not pal_idx.has(gmn):
					pal_idx[gmn] = pal.size()
					pal.append(gmn)
				layer_gm_ids.append(int(pal_idx[gmn]))
			var gm_bytes := PackedByteArray()
			gm_bytes.resize(gm_w * gm_h)
			var cur_weights: Array[float] = []
			for gy in range(gm_h):
				var sy := clampi(int(float(gy) * float(mask_h) / float(gm_h)), 0, mask_h - 1)
				for gx in range(gm_w):
					var sx := clampi(int(float(gx) * float(mask_w) / float(gm_w)), 0, mask_w - 1)
					var si := (sy * mask_w + sx) * 4
					cur_weights.clear()
					cur_weights.append(1.0)
					for bi_i in range(num_blend):
						var bw := float(m0[si + bi_i] if bi_i < 4 else m1[si + bi_i - 4]) / 255.0
						for prev_i in range(cur_weights.size()):
							cur_weights[prev_i] *= (1.0 - bw)
						cur_weights.append(bw)
					var w_best := -1.0
					var gm_best := layer_gm_ids[0]
					for li in range(cur_weights.size()):
						if cur_weights[li] > w_best:
							w_best = cur_weights[li]
							gm_best = layer_gm_ids[li]
					gm_bytes[gy * gm_w + gx] = gm_best
			_write_bytes(dst_dir.path_join("groundmap.raw"), gm_bytes)
			ground_map_rel = "groundmap.raw"
			ground_map_size = [gm_w, gm_h]
			ground_palette = pal
		if not mac.is_empty():
			Image.create_from_data(mask_w, mask_h, false, Image.FORMAT_RGB8, mac).save_png(tex_dst.path_join("terrain_macro.png"))
			macro_rel = "terrain_macro.png"

		var clean_layers: Array = []
		for ld in exported_layers:
			clean_layers.append({
				"albedo": str((ld as Dictionary)["albedo"]),
				"normal": str((ld as Dictionary)["normal"]),
				"tile_m": float((ld as Dictionary)["tile_m"]),
			})
		if not str(clean_layers[0]["albedo"]).is_empty() or not mask0_rel.is_empty():
			terrain_splat_out = {
				"mode": "ogre_multi",
				"mask_0": mask0_rel,
				"mask_1": mask1_rel,
				"layers": clean_layers,
				"desert_tint": false,
			}
			if not macro_rel.is_empty():
				terrain_splat_out["macro"] = macro_rel

	# Optional TractionMap (landuse.cfg). Upstream maps its texture over the original
	# [0, WorldSizeX] x [0, WorldSizeZ] area; cells outside it use the default ground model.
	if not traction_cfg.is_empty():
		var lcent := _find_zip_entry_ci(entry_map, traction_cfg)
		if not lcent.is_empty():
			var tmap_img := ""
			var default_gm := "gravel"
			var color_to_gm: Dictionary = {}
			for raw_l in zsrc.read_file(lcent).get_string_from_utf8().split("\n"):
				var line := raw_l.strip_edges()
				if line.is_empty() or line.begins_with("#") or line.begins_with(";") or line.find("=") == -1:
					continue
				var eq := line.find("=")
				var k := line.substr(0, eq).strip_edges().to_lower()
				var v := line.substr(eq + 1).strip_edges()
				if k == "texture": tmap_img = v
				elif k == "defaultuse": default_gm = v.to_lower()
				elif k.begins_with("0x") and k.length() >= 8:
					var hx := k.substr(k.length() - 6)
					color_to_gm[hx.to_lower()] = v.to_lower()
			if not tmap_img.is_empty() and not color_to_gm.is_empty():
				var tient := _find_zip_entry_ci(entry_map, tmap_img)
				if not tient.is_empty():
					var timg := _decode_image_bytes(zsrc.read_file(tient), tient)
					if timg != null and not timg.is_empty():
						if timg.is_compressed():
							timg.decompress()
						var gp := mini(256, 1024 / maxi(npx, npz))
						var gm_w := gp * npx
						var gm_h := gp * npz
						var tw := timg.get_width()
						var th := timg.get_height()
						var pal: Array = [default_gm]
						var pal_idx: Dictionary = {default_gm: 0}
						for gmn in color_to_gm.values():
							if not pal_idx.has(gmn):
								pal_idx[gmn] = pal.size()
								pal.append(gmn)
						var gm_bytes := PackedByteArray()
						gm_bytes.resize(gm_w * gm_h)
						for gy in range(gm_h):
							var oz := (float(gy) + 0.5) / float(gm_h) * world_z + shift_z
							for gx in range(gm_w):
								var ox := (float(gx) + 0.5) / float(gm_w) * world_x + shift_x
								var gm_i := 0
								if ox >= 0.0 and oz >= 0.0 and ox < orig_wx and oz < orig_wz:
									var c := timg.get_pixel(clampi(int(ox / orig_wx * float(tw)), 0, tw - 1), clampi(int(oz / orig_wz * float(th)), 0, th - 1))
									var hx := "%02x%02x%02x" % [c.r8, c.g8, c.b8]
									gm_i = int(pal_idx.get(str(color_to_gm.get(hx, default_gm)), 0))
								gm_bytes[gy * gm_w + gx] = gm_i
						_write_bytes(dst_dir.path_join("groundmap.raw"), gm_bytes)
						ground_map_rel = "groundmap.raw"
						ground_map_size = [gm_w, gm_h]
						ground_palette = pal

	# Parse all .material files + resolve against RoR shared materials catalog!
	progress_changed.emit(36.0, "Parsing map materials...")
	var raw_mats: Dictionary = {}
	for mat_e in mat_entries:
		parse_ogre_material_text(zsrc.read_file(str(mat_e)).get_string_from_utf8(), raw_mats)
	var shared_cat := get_ror_shared_catalog()
	var shared_mats: Dictionary = shared_cat.get("materials", {})
	var shared_mats_ci: Dictionary = {}
	for smk in shared_mats.keys():
		shared_mats_ci[str(smk).to_lower()] = str(smk)
	resolve_material_inheritance(raw_mats, shared_mats)
	var raw_mats_ci: Dictionary = {}
	for rmk in raw_mats.keys():
		raw_mats_ci[str(rmk).to_lower()] = str(rmk)

	var materials_out: Dictionary = {}
	var conv_textures: Dictionary = {}
	var conv_meshes: Dictionary = {}

	var resolve_and_save_tex := func(tname: String, max_d: int = 1024) -> String:
		if tname.is_empty():
			return ""
		var tkey := tname.get_file().to_lower()
		if conv_textures.has(tkey):
			return str(conv_textures[tkey])
		var zent := _find_zip_entry_ci(entry_map, tname)
		if not zent.is_empty():
			var tout := zent.get_file().get_basename() + ".png"
			if _save_terrain_tex_png(_decode_image_bytes(zsrc.read_file(zent), zent), tex_dst.path_join(tout), max_d):
				conv_textures[tkey] = tout
				return tout
		# Fallback to bundled res://assets/ror_shared/textures/
		var shared_tex_dir := "res://assets/ror_shared/textures"
		var cands: Array[String] = [tname.get_file(), tname.get_file().get_basename() + ".png", tname.get_file().get_basename() + ".jpg"]
		for cand in cands:
			var sp := shared_tex_dir.path_join(cand)
			if FileAccess.file_exists(sp):
				var sb := FileAccess.get_file_as_bytes(sp)
				var tout: String = cand.get_basename() + ".png"
				if _save_terrain_tex_png(_decode_image_bytes(sb, cand), tex_dst.path_join(tout), max_d):
					conv_textures[tkey] = tout
					return tout
		return ""

	var register_terrain_mat := func(mat_name: String) -> void:
		if mat_name.is_empty() or materials_out.has(mat_name):
			return
		var m_info: Dictionary = {}
		if raw_mats.has(mat_name):
			m_info = raw_mats[mat_name]
		elif raw_mats_ci.has(mat_name.to_lower()):
			m_info = raw_mats[raw_mats_ci[mat_name.to_lower()]]
		elif shared_mats.has(mat_name):
			m_info = shared_mats[mat_name]
		elif shared_mats_ci.has(mat_name.to_lower()):
			m_info = shared_mats[shared_mats_ci[mat_name.to_lower()]]
		var tex_list: Array[String] = []
		var raw_texs: Array = m_info.get("textures", [])
		if raw_texs.is_empty() and not str(m_info.get("albedo", "")).is_empty():
			raw_texs = [str(m_info.get("albedo", ""))]
		var albedo_saved := ""
		var ao_candidate := ""
		for ti in range(raw_texs.size()):
			var tname := str(raw_texs[ti])
			var saved_t: String = resolve_and_save_tex.call(tname, map_tex_max)
			if saved_t.is_empty():
				continue
			tex_list.append(saved_t)
			if ti == 0:
				albedo_saved = saved_t
			elif ao_candidate.is_empty():
				var t2l := saved_t.to_lower()
				if t2l.find("ao") != -1 or t2l.find("lightmap") != -1 or t2l.find("shadow") != -1 or t2l.find("occ") != -1 or t2l.find("_lm") != -1:
					ao_candidate = saved_t
		if albedo_saved.is_empty() and not tex_list.is_empty() and tex_list[0] != ao_candidate:
			albedo_saved = tex_list[0]
		if albedo_saved.is_empty() and mat_name.find("/") != -1:
			var segs := mat_name.split("/")
			for si in range(segs.size() - 1, -1, -1):
				var seg := segs[si]
				if seg.find(".") != -1:
					var saved_t: String = resolve_and_save_tex.call(seg, map_tex_max)
					if not saved_t.is_empty():
						albedo_saved = saved_t
						break
		var ml_n := mat_name.to_lower()
		var is_twoside := bool(m_info.get("double_sided", false)) or (ml_n.find("twoside") != -1)
		var is_cutout := bool(m_info.get("alpha_cutout", false)) or ml_n.begins_with("alpha/")
		var is_blend := bool(m_info.get("alpha_blend", false))
		if is_cutout and is_blend and ml_n.find("shadow") == -1 and ml_n.find("water") == -1 and ml_n.find("glass") == -1 and ml_n.find("chain") == -1:
			is_blend = false
		var mat_entry: Dictionary = {
			"albedo": albedo_saved,
			"ao": ao_candidate,
			"double_sided": is_twoside,
			"alpha_cutout": is_cutout,
			"alpha_threshold": float(m_info.get("alpha_threshold", 0.45)),
			"alpha_blend": is_blend,
			"additive": bool(m_info.get("additive", false)),
			"unshaded": bool(m_info.get("unshaded", false)),
			"invisible": bool(m_info.get("invisible", false)),
			"depth_write_off": not bool(m_info.get("depth_write", true)),
		}
		if m_info.get("diffuse") is Array:
			mat_entry["diffuse"] = m_info["diffuse"]
		elif str(mat_entry["albedo"]).is_empty():
			if ml_n.find("concreto") != -1 or ml_n.find("concrete") != -1:
				mat_entry["diffuse"] = [0.58, 0.58, 0.57, 1.0]
			elif ml_n.find("cromo") != -1 or ml_n.find("chrome") != -1 or ml_n.find("metal") != -1:
				mat_entry["diffuse"] = [0.68, 0.70, 0.73, 1.0]
			elif ml_n.find("parabus") != -1:
				mat_entry["diffuse"] = [0.42, 0.46, 0.50, 1.0]
			elif ml_n.find("blue") != -1 or ml_n.find("azul") != -1:
				mat_entry["diffuse"] = [0.30, 0.44, 0.62, 1.0]
			else:
				mat_entry["diffuse"] = [0.55, 0.55, 0.55, 1.0]
		if m_info.get("specular") is Array:
			mat_entry["specular"] = m_info["specular"]
		if m_info.get("emissive") is Array:
			mat_entry["emissive"] = m_info["emissive"]
		if m_info.get("uv_scroll") is Array:
			mat_entry["uv_scroll"] = m_info["uv_scroll"]
		if m_info.get("uv_scale") is Array:
			mat_entry["uv_scale"] = m_info["uv_scale"]
		materials_out[mat_name] = mat_entry

	var ensure_terrain_mesh := func(mesh_name: String) -> Dictionary:
		var mkey := mesh_name.get_file().to_lower()
		if conv_meshes.has(mkey):
			return conv_meshes[mkey]
		var zent := _find_zip_entry_ci(entry_map, mesh_name)
		var raw_mb := PackedByteArray()
		var stem := mesh_name.get_file().get_basename()
		var is_already_rormesh := false
		if not zent.is_empty():
			stem = zent.get_file().get_basename()
			raw_mb = zsrc.read_file(zent)
			is_already_rormesh = zent.to_lower().ends_with(".rormesh")
		else:
			# Fallback to res://assets/ror_shared/meshes/
			var sp_rm := "res://assets/ror_shared/meshes/" + stem + ".rormesh"
			var sp_og := "res://assets/ror_shared/meshes/" + mesh_name.get_file()
			if FileAccess.file_exists(sp_rm):
				raw_mb = FileAccess.get_file_as_bytes(sp_rm)
				is_already_rormesh = true
			elif FileAccess.file_exists(sp_og):
				raw_mb = FileAccess.get_file_as_bytes(sp_og)
		if raw_mb.is_empty():
			conv_meshes[mkey] = {}
			return {}
		var out_file := stem + ".rormesh"
		var rormesh_bytes: PackedByteArray
		if is_already_rormesh:
			rormesh_bytes = raw_mb
		else:
			if sim_node == null or not sim_node.has_method("convert_ogre_mesh_bytes"):
				conv_meshes[mkey] = {}
				return {}
			rormesh_bytes = sim_node.convert_ogre_mesh_bytes(raw_mb, true)
			# Optional LOD optimization for ultra-high-instance streetlights/bus stops when materials match
			var low_s := stem.to_lower()
			if not rormesh_bytes.is_empty() and (low_s.find("luminaria") != -1 or low_s.find("parabus") != -1):
				var clod_ent := _find_zip_entry_ci(entry_map, stem + "_clod_50.mesh")
				if not clod_ent.is_empty():
					var clod_rm: PackedByteArray = sim_node.convert_ogre_mesh_bytes(zsrc.read_file(clod_ent), true)
					if not clod_rm.is_empty():
						var orig_ms := _extract_rormesh_materials(rormesh_bytes)
						var clod_ms := _extract_rormesh_materials(clod_rm)
						var om_set: Dictionary = {}
						for mn in orig_ms: om_set[mn.to_lower()] = true
						var cm_set: Dictionary = {}
						for mn in clod_ms: cm_set[mn.to_lower()] = true
						if om_set.size() == cm_set.size() and om_set.has_all(cm_set.keys()):
							rormesh_bytes = clod_rm
		if rormesh_bytes.is_empty():
			conv_meshes[mkey] = {}
			return {}
		_write_bytes(mesh_dst.path_join(out_file), rormesh_bytes)
		var sub_mats := _extract_rormesh_materials(rormesh_bytes)
		for sm in sub_mats:
			register_terrain_mat.call(sm)
		var res := {"file": out_file, "material": sub_mats[0] if not sub_mats.is_empty() else ""}
		conv_meshes[mkey] = res
		return res

	# Parse .tobj files (objects, trees, grass/grass2, procedural roads, rot_yxz, map entities!)
	progress_changed.emit(48.0, "Converting map objects, roads, vegetation & collisions...")
	var objects_out: Array = []
	var entities_out: Array = []
	var grass_layers_out: Array = []
	var odef_cache: Dictionary = {}
	var grass_counter := 0
	var trees_placed := 0
	var tree_set_counter := 0
	const SKIP_GARAGE_KW := ["hangar", "load-spawner", "spawner", "checkpoint", "shoproad"]

	var sample_hm_y := func(wx: float, wz: float) -> float:
		if hm_w < 2 or hm_h < 2 or hm_samples.is_empty() or world_y <= 0.0:
			return 0.0
		var u := clampf(wx / maxf(1.0, world_x), 0.0, 1.0) * float(hm_w - 1)
		var v := clampf(wz / maxf(1.0, world_z), 0.0, 1.0) * float(hm_h - 1)
		var x0 := clampi(int(floor(u)), 0, hm_w - 1)
		var z0 := clampi(int(floor(v)), 0, hm_h - 1)
		var x1 := mini(x0 + 1, hm_w - 1)
		var z1 := mini(z0 + 1, hm_h - 1)
		var fx := u - float(x0)
		var fz := v - float(z0)
		var h00 := float(hm_samples[z0 * hm_w + x0])
		var h10 := float(hm_samples[z0 * hm_w + x1])
		var h01 := float(hm_samples[z1 * hm_w + x0])
		var h11 := float(hm_samples[z1 * hm_w + x1])
		var h := (h00 + fx * (h10 - h00) + fz * (h11 - h10)) if (fx >= fz) else (h00 + fx * (h11 - h01) + fz * (h01 - h00))
		return (h / 65535.0) * world_y

	var road_state := {"n": 0}
	var ensure_road_mat := func(custom_mat: String) -> String:
		if not custom_mat.is_empty():
			register_terrain_mat.call(custom_mat)
			if materials_out.has(custom_mat):
				return custom_mat
		var rmat_name := "road_procedural"
		if not materials_out.has(rmat_name):
			var road_tex: String = resolve_and_save_tex.call("road.dds", 1024)
			if road_tex.is_empty():
				road_tex = resolve_and_save_tex.call("road.png", 1024)
			if road_tex.is_empty():
				road_tex = resolve_and_save_tex.call("tracks/road", 1024)
			materials_out[rmat_name] = {
				"albedo": road_tex,
				"ao": "",
				"double_sided": false,
				"alpha_cutout": false,
				"alpha_blend": false,
				"depth_write_off": false,
				"diffuse": [1.0, 1.0, 1.0, 1.0] if not road_tex.is_empty() else [0.24, 0.25, 0.27, 1.0],
			}
		return rmat_name
	# ProceduralManager::addObject -> one visual mesh + one collision mesh per ground model.
	var emit_road := func(points: Array, splits: int, custom_mat: String, custom_gm: String, col_enabled: bool) -> void:
		if points.size() < 2:
			return
		var rmat: String = ensure_road_mat.call(custom_mat)
		var built := _build_procedural_road(points, splits, sample_hm_y, rmat, custom_gm, col_enabled)
		if built.is_empty():
			return
		var rn := int(road_state["n"])
		var road_file := "proc_road_%d.rormesh" % rn
		_write_bytes(mesh_dst.path_join(road_file), built["visual"])
		var cols: Array = []
		for gm in (built["collision"] as Dictionary).keys():
			var cfile := "proc_road_%d_%s.rormesh" % [rn, str(gm).validate_filename()]
			_write_bytes(mesh_dst.path_join(cfile), (built["collision"] as Dictionary)[gm])
			cols.append({"file": cfile, "ground_model": str(gm)})
		objects_out.append({
			"name": "ProceduralRoad_%d" % rn,
			"pos": [0.0, 0.0, 0.0],
			"rot": [0.0, 0.0, 0.0],
			"scale": [1.0, 1.0, 1.0],
			"mode_standard": true,
			"cast_shadows": false,
			"visual_mesh": road_file,
			"material": rmat,
			"collision_meshes": cols,
			"collision_boxes": [],
		})
		road_state["n"] = rn + 1
	const LEGACY_ROAD_ODEFS := ["road", "roadborderleft", "roadborderright", "roadborderboth", "roadbridgenopillar", "roadbridge"]

	for ti in range(tobj_files.size()):
		var tobj_ent := _find_zip_entry_ci(entry_map, tobj_files[ti])
		if tobj_ent.is_empty():
			continue
		var tlines := zsrc.read_file(tobj_ent).get_string_from_utf8().split("\n")
		var in_proc_road := false
		var proc_pts: Array = []
		var proc_splits := 0
		var proc_col := true
		var proc_mat := ""
		var proc_gm := ""
		# Legacy "road*" objects are converted into procedural strips (TObjParser::ProcessRoadObject).
		var road2_pts: Array = []
		var road2_blocks := 0
		var road2_last_pos := Vector3.ZERO
		var road2_last_rot := Vector3.ZERO
		var rot_yxz := false
		var make_road2_point := func(opos: Vector3, orot: Vector3, odef_l: String, yxz: bool) -> Dictionary:
			var lp: Vector2 = to_local.call(opos.x, opos.z)
			return {
				"pos": Vector3(lp.x, opos.y, lp.y),
				"rot": _tobj_rotation(orot.x, orot.y, orot.z, yxz),
				"type": "flat" if odef_l == "road" else "auto",
				"pillar": 0 if odef_l == "roadbridgenopillar" else 1,
				"width": 8.0, "bwidth": 1.4, "bheight": 0.2,
			}
		var total_lines := maxi(1, tlines.size())
		for li in range(tlines.size()):
			if li % 120 == 0:
				var frac := (float(ti) + float(li) / float(total_lines)) / float(maxi(1, tobj_files.size()))
				progress_changed.emit(48.0 + frac * 38.0, "Converting map geometry (%d%%)..." % int(round(frac * 100.0)))
			var line := tlines[li].strip_edges()
			if line.is_empty() or line.begins_with("//") or line.begins_with(";"):
				continue
			var low_l := line.to_lower()
			if low_l == "end":
				break
			if low_l.begins_with("rot_yxz"):
				rot_yxz = true
				continue
			if low_l.begins_with("begin_procedural_roads"):
				in_proc_road = true
				proc_pts = []
				proc_splits = 0
				proc_col = true
				proc_mat = ""
				proc_gm = ""
				road2_pts = []  # upstream discards an unfinished legacy strip here
				continue
			if low_l.begins_with("end_procedural_roads"):
				if in_proc_road:
					emit_road.call(proc_pts, proc_splits, proc_mat, proc_gm, proc_col)
				in_proc_road = false
				proc_pts = []
				continue
			if in_proc_road:
				var dtoks := _split_ws(line)
				var dkey := dtoks[0].to_lower() if dtoks.size() >= 1 else ""
				if dkey == "smoothing_num_splits":
					proc_splits = clampi(int(dtoks[1]), 0, 32) if (dtoks.size() >= 2 and dtoks[1].is_valid_int()) else 0
					continue
				if dkey == "collision_enabled":
					var cv := dtoks[1].to_lower() if dtoks.size() >= 2 else ""
					proc_col = cv.begins_with("true") or cv.begins_with("yes") or cv.begins_with("1") or cv.begins_with("on")
					continue
				if dkey == "custom_material":
					proc_mat = dtoks[1] if dtoks.size() >= 2 else ""
					continue
				if dkey == "custom_groundmodel":
					proc_gm = dtoks[1].to_lower() if dtoks.size() >= 2 else ""
					continue
				var rp := line.split(",")
				if rp.size() >= 6 and rp[0].strip_edges().is_valid_float():
					var fv: Array[float] = []
					for k in range(9):
						fv.append(float(rp[k].strip_edges()) if (k < rp.size() and rp[k].strip_edges().is_valid_float()) else 0.0)
					var rname := ""
					if rp.size() >= 10:
						var nt := _split_ws(rp[9].strip_edges())
						rname = nt[0] if nt.size() >= 1 else ""
					var tp: Array = _road_type_from_name(rname)
					var lp2: Vector2 = to_local.call(fv[0], fv[2])
					proc_pts.append({
						"pos": Vector3(lp2.x, fv[1], lp2.y),
						"rot": _tobj_rotation(fv[3], fv[4], fv[5], rot_yxz),
						"type": tp[0],
						"pillar": tp[1],
						"width": fv[6],
						"bwidth": fv[7],
						"bheight": fv[8],
					})
				continue
			# RoR paged grass directive: grass / grass2 (exact upstream TObjFileFormat.cpp!)
			if low_l.begins_with("grass ") or low_l.begins_with("grass2 "):
				var is_g2 := low_l.begins_with("grass2 ")
				var gbody := line.substr(7 if is_g2 else 6).strip_edges()
				var gparts := gbody.split(",")
				var need_commas := 13 if is_g2 else 12
				if gparts.size() >= need_commas:
					var g_range := clampf(float(gparts[0].strip_edges()), 20.0, 260.0)
					var g_sway_spd := float(gparts[1].strip_edges())
					var g_sway_len := float(gparts[2].strip_edges())
					var g_density := clampf(float(gparts[4].strip_edges()), 0.05, 5.0)
					var g_min_x := maxf(0.15, float(gparts[5].strip_edges()))
					var g_min_y := maxf(0.15, float(gparts[6].strip_edges()))
					var g_max_x := maxf(g_min_x, float(gparts[7].strip_edges()))
					var g_max_y := maxf(g_min_y, float(gparts[8].strip_edges()))
					var g_min_h := float(gparts[10].strip_edges())
					var g_max_h := float(gparts[11].strip_edges())
					var tail_idx := 12
					var gtoks := _split_ws(gparts[tail_idx].strip_edges())
					if is_g2 and gtoks.size() >= 1 and gtoks[0].is_valid_int() and gparts.size() > 13:
						gtoks = _split_ws(gparts[13].strip_edges())
					elif is_g2 and gtoks.size() >= 2 and gtoks[0].is_valid_int():
						gtoks = gtoks.slice(1)
					var g_mat := gtoks[0] if gtoks.size() >= 1 else ""
					var g_cmap := gtoks[1] if gtoks.size() >= 2 else "none"
					var g_dmap := gtoks[2] if gtoks.size() >= 3 else "none"
					register_terrain_mat.call(g_mat)
					var g_tex := ""
					if materials_out.has(g_mat):
						g_tex = str((materials_out[g_mat] as Dictionary).get("albedo", ""))
					if g_tex.is_empty():
						g_tex = resolve_and_save_tex.call(g_mat, 512)
					var saved_cmap := ""
					if g_cmap.to_lower() != "none" and not g_cmap.is_empty():
						saved_cmap = resolve_and_save_tex.call(g_cmap, 512)
					var saved_dmap := ""
					if g_dmap.to_lower() != "none" and not g_dmap.is_empty():
						saved_dmap = resolve_and_save_tex.call(g_dmap, 512)
					if not g_tex.is_empty():
						grass_layers_out.append({
							"id": grass_counter,
							"range": g_range,
							"sway_speed": g_sway_spd,
							"sway_length": g_sway_len,
							"density": g_density,
							"min_x": g_min_x, "min_y": g_min_y,
							"max_x": g_max_x, "max_y": g_max_y,
							"min_h": g_min_h, "max_h": g_max_h,
							"texture": g_tex,
							"color_map": saved_cmap,
							"density_map": saved_dmap,
						})
						grass_counter += 1
				continue

			# RoR paged trees, placed like upstream TerrainObjectManager::ProcessTree:
			# trees yawFrom, yawTo, scaleFrom, scaleTo, highDensity, minDist, maxDist, mesh colormap densitymap [gridspacing] [collmesh]
			# gridspacing > 0: one tree per cell where density >= 0.8; otherwise highDensity*density*detail random trees
			# per gridsize cell (10 m, or -gridspacing). Density map (red channel) spans the original map bounds.
			if low_l.begins_with("trees "):
				var tparts := line.substr(6).split(",")
				if tparts.size() >= 8:
					var yaw_from := float(tparts[0].strip_edges())
					var yaw_to := float(tparts[1].strip_edges())
					var sc_from := float(tparts[2].strip_edges())
					var sc_to := float(tparts[3].strip_edges())
					var high_d := float(tparts[4].strip_edges())
					var rtoks := _split_ws(tparts[7].strip_edges())
					var t_mesh_name := rtoks[0] if rtoks.size() >= 1 else ""
					var t_dens_name := rtoks[2] if rtoks.size() >= 3 else ""
					var t_grid := float(rtoks[3]) if (rtoks.size() >= 4 and rtoks[3].is_valid_float()) else 0.0
					var t_col_name := rtoks[4] if rtoks.size() >= 5 else ""
					var t_vis: Dictionary = ensure_terrain_mesh.call(t_mesh_name) if not t_mesh_name.is_empty() else {}
					var t_col: Dictionary = ensure_terrain_mesh.call(t_col_name) if (not t_col_name.is_empty() and t_col_name.to_lower() != "none") else {}
					var td_ent := _find_zip_entry_ci(entry_map, t_dens_name) if not t_dens_name.is_empty() else ""
					var dimg: Image = _decode_image_bytes(zsrc.read_file(td_ent), td_ent) if (not t_vis.is_empty() and not td_ent.is_empty()) else null
					if dimg != null and not dimg.is_empty():
						if dimg.is_compressed():
							dimg.decompress()
						dimg.convert(Image.FORMAT_RGBA8)
						var dw := dimg.get_width()
						var dh := dimg.get_height()
						var dd := dimg.get_data()
						var rng := RandomNumberGenerator.new()
						rng.seed = hash("%s|%d|%d" % [tobj_files[ti], li, tree_set_counter])
						tree_set_counter += 1
						var cands: Array = []  # [x, z, yaw, scale] in original map coordinates
						if t_grid > 0.0:
							var gx := 0.0
							while gx < orig_wx:
								var gz := 0.0
								var xi := clampi(int(float(dw) * gx / orig_wx), 0, dw - 1)
								while gz < orig_wz:
									var zi := clampi(int(float(dh) * gz / orig_wz), 0, dh - 1)
									if float(dd[(zi * dw + xi) * 4]) / 255.0 >= 0.8:
										cands.append([gx + t_grid * 0.5, gz + t_grid * 0.5, rng.randf_range(yaw_from, yaw_to), rng.randf_range(sc_from, sc_to)])
									gz += t_grid
								gx += t_grid
						else:
							var gsz := -t_grid if t_grid < 0.0 else 10.0
							gsz = maxf(gsz, 1.0)
							var gx := 0.0
							while gx < orig_wx:
								var xi := clampi(int(float(dw) * gx / orig_wx), 0, dw - 1)
								var gz := 0.0
								while gz < orig_wz:
									var zi := clampi(int(float(dh) * gz / orig_wz), 0, dh - 1)
									var hd := rng.randf_range(0.0, -high_d) if high_d < 0.0 else high_d
									var n_place := int(hd * float(dd[(zi * dw + xi) * 4]) / 255.0 * TREE_DETAIL_FACTOR)
									for _k in range(n_place):
										cands.append([rng.randf_range(gx, gx + gsz), rng.randf_range(gz, gz + gsz), rng.randf_range(yaw_from, yaw_to), rng.randf_range(sc_from, sc_to)])
									gz += gsz
								gx += gsz
						# Over budget: thin out evenly over the whole map instead of dropping whole regions.
						var budget := maxi(0, (TREE_BUDGET_MOBILE if is_mobile_import else TREE_BUDGET_DESKTOP) - trees_placed)
						var stride := float(cands.size()) / float(budget) if (budget > 0 and cands.size() > budget) else 1.0
						var col_arr: Array = []
						if not t_col.is_empty():
							col_arr.append({"file": str(t_col["file"]), "ground_model": "concrete"})
						var fi := 0.0
						while budget > 0 and int(fi) < cands.size():
							var c: Array = cands[int(fi)]
							fi += stride
							var lp3: Vector2 = to_local.call(float(c[0]), float(c[1]))
							var wy: float = sample_hm_y.call(lp3.x, lp3.y)
							var sc := float(c[3])
							objects_out.append({
								"name": "TreePaged_%d" % trees_placed,
								"pos": [snappedf(lp3.x, 0.01), snappedf(wy, 0.01), snappedf(lp3.y, 0.01)],
								"rot": [0.0, snappedf(float(c[2]), 0.1), 0.0],
								"scale": [snappedf(sc, 0.01), snappedf(sc, 0.01), snappedf(sc, 0.01)],
								"mode_standard": true,
								"cast_shadows": false,
								"visual_mesh": str(t_vis["file"]),
								"material": str(t_vis["material"]),
								"collision_meshes": col_arr,
								"collision_boxes": [],
							})
							trees_placed += 1
							budget -= 1
				continue

			var parts := line.split(",")
			if parts.size() < 7:
				continue
			var p0s := parts[0].strip_edges()
			if not p0s.is_valid_float():
				continue
			var px := float(p0s); var py := float(parts[1].strip_edges()); var pz := float(parts[2].strip_edges())
			var rx := float(parts[3].strip_edges()); var ry := float(parts[4].strip_edges()); var rz := float(parts[5].strip_edges())
			var tail0 := _split_ws(parts[6].strip_edges())
			var odef0 := tail0[0].to_lower() if tail0.size() >= 1 else ""
			if odef0 in LEGACY_ROAD_ODEFS:
				var opos := Vector3(px, py, pz)
				var orot := Vector3(rx, ry, rz)
				if opos.distance_to(road2_last_pos) > 20.0:
					# break the road: close the previous strip 10 m ahead of its last block
					if road2_blocks > 0:
						var endp := road2_last_pos + _tobj_rotation(road2_last_rot.x, road2_last_rot.y, road2_last_rot.z, rot_yxz) * Vector3(10.0, 0.0, 0.9)
						road2_pts.append(make_road2_point.call(endp, road2_last_rot, odef0, rot_yxz))
						emit_road.call(road2_pts, 0, "", "", true)
						road2_pts = []
					road2_blocks += 1
				road2_pts.append(make_road2_point.call(opos, orot, odef0, rot_yxz))
				road2_last_pos = opos
				road2_last_rot = orot
				continue
			var lxz: Vector2 = to_local.call(px, pz)
			px = lxz.x
			pz = lxz.y
			if rot_yxz:
				# Convert RoR rot_yxz (Ry * Rx * Rz) to canonical XYZ Euler (qx * qy * qz) matching _make_ror_object_basis 1:1
				var q_yxz := Quaternion(Vector3.UP, deg_to_rad(ry)) * Quaternion(Vector3.RIGHT, deg_to_rad(rx)) * Quaternion(Vector3.BACK, deg_to_rad(rz))
				var e_xyz := Basis(q_yxz).get_euler(EULER_ORDER_XYZ)
				rx = rad_to_deg(e_xyz.x); ry = rad_to_deg(e_xyz.y); rz = rad_to_deg(e_xyz.z)
			var tail_toks := _split_ws(parts[6].strip_edges())
			if tail_toks.is_empty():
				continue
			var head_tok := tail_toks[0].to_lower()
			var obj_type_tok := ""
			if tail_toks.size() >= 3:
				obj_type_tok = tail_toks[2].to_lower()
			elif parts.size() >= 9:
				obj_type_tok = parts[8].strip_edges().to_lower()
			# Record map entities (embedded trucks/machines/loads/fixed/boats) so engine handles them gracefully!
			if head_tok in ["truck", "truck2", "load", "machine", "fixed", "boat", "airplane"] and tail_toks.size() >= 2:
				entities_out.append({
					"kind": head_tok,
					"file": tail_toks[1],
					"pos": [px, py, pz],
					"rot": [rx, ry, rz],
				})
				continue

			var odef_name := tail_toks[0]
			var low_name := odef_name.to_lower()
			if not odef_cache.has(low_name):
				var oent := _find_zip_entry_ci(entry_map, odef_name + ".odef")
				if oent.is_empty():
					odef_cache[low_name] = {}
				else:
					odef_cache[low_name] = _parse_odef_text(zsrc.read_file(oent).get_string_from_utf8())
			var odef: Dictionary = odef_cache[low_name]
			if odef.is_empty():
				continue
			if bool(odef.get("is_ror_spawner", false)):
				entities_out.append({"kind": "spawnzone", "name": odef_name, "pos": [px, py, pz], "rot": [rx, ry, rz]})
				# Only skip purely virtual spawner markers (visual_mesh == "none"); real hangars/garages/shops MUST still render!
				if str(odef.get("visual_mesh", "none")).to_lower() == "none":
					continue
			for ev in odef.get("events", []):
				var evl := str(ev).to_lower()
				if evl.find("gas") != -1 or evl.find("fuel") != -1 or evl.find("repair") != -1 or evl.find("shop") != -1:
					entities_out.append({"kind": "event", "event": str(ev), "name": odef_name, "pos": [px, py, pz]})

			var vis_info: Dictionary = {}
			var vis_mname := str(odef.get("visual_mesh", "none"))
			if vis_mname.to_lower() != "none":
				vis_info = ensure_terrain_mesh.call(vis_mname)
			var mat_ovr := str(odef.get("mat_override", ""))
			if not mat_ovr.is_empty():
				register_terrain_mat.call(mat_ovr)
			var col_list: Array = []
			for cm in odef.get("collision_meshes", []):
				var cmd := cm as Dictionary
				var cinfo: Dictionary = ensure_terrain_mesh.call(str(cmd.get("mesh", "")))
				if not cinfo.is_empty():
					var gm := str(cmd.get("ground_model", "concrete"))
					col_list.append({"file": str(cinfo["file"]), "ground_model": gm})
			# Native RoR collision_boxes (NO bogus -90 deg pitch, preserves exact boxrot & ground_model, skips virtual triggers!)
			var cbox_list: Array = []
			for cb in odef.get("collision_boxes", []):
				var cbd := cb as Dictionary
				var bc: Array = cbd.get("coords", [])
				if bc.size() >= 6:
					cbox_list.append({
						"lo": [minf(float(bc[0]), float(bc[1])), minf(float(bc[2]), float(bc[3])), minf(float(bc[4]), float(bc[5]))],
						"hi": [maxf(float(bc[0]), float(bc[1])), maxf(float(bc[2]), float(bc[3])), maxf(float(bc[4]), float(bc[5]))],
						"rot": cbd.get("rot", [0.0, 0.0, 0.0]),
						"rotating": bool(cbd.get("rotating", false)),
						"ground_model": str(cbd.get("ground_model", "concrete")),
					})

			if not vis_info.is_empty() or not col_list.is_empty() or not cbox_list.is_empty():
				var base_obj := {
					"name": odef_name,
					"pos": [px, py, pz],
					"rot": [rx, ry, rz],
					"scale": odef.get("scale", [1.0, 1.0, 1.0]),
					"mode_standard": bool(odef.get("mode_standard", false)),
					"cast_shadows": bool(odef.get("cast_shadows", true)),
					"visual_mesh": str(vis_info.get("file", "")),
					"material": mat_ovr if not mat_ovr.is_empty() else str(vis_info.get("material", "")),
					"collision_meshes": col_list,
					"collision_boxes": cbox_list,
				}
				if obj_type_tok == "grid":
					# Exact upstream TerrainObjectManager::LoadTerrainObject type=="grid" (10x10 50m tiles)
					for gx in range(0, 500, 50):
						for gz in range(0, 500, 50):
							var gobj := base_obj.duplicate(true)
							gobj["pos"] = [px + float(gx), py, pz + float(gz)]
							objects_out.append(gobj)
				else:
					objects_out.append(base_obj)
		if road2_blocks > 0 and not road2_pts.is_empty():
			var endp2 := road2_last_pos + _tobj_rotation(road2_last_rot.x, road2_last_rot.y, road2_last_rot.z, rot_yxz) * Vector3(10.0, 0.0, 0.9)
			road2_pts.append(make_road2_point.call(endp2, road2_last_rot, "road", rot_yxz))
			emit_road.call(road2_pts, 0, "", "", true)

	# Extract map preview image (prefer *-mini.png / *-mini.dds / preview.* / hub_cover.png)
	progress_changed.emit(90.0, "Saving map preview & manifest...")
	var preview_rel := ""
	var t_stem := terrn_entry.get_file().get_basename()
	var prev_cands: Array[String] = [
		t_stem + "-mini.png", t_stem + "-mini.dds", t_stem + "-mini.jpg",
		t_stem + ".mini.png", t_stem + "_mini.png",
		"preview.png", "preview.jpg", "cover.png", "cover.jpg",
	]
	for pc in prev_cands:
		var zent := _find_zip_entry_ci(entry_map, pc)
		if not zent.is_empty():
			if _save_resized_png(_decode_image_bytes(zsrc.read_file(zent), zent), dst_dir.path_join("preview.png"), 640):
				preview_rel = "preview.png"
				break
	if preview_rel.is_empty():
		for ek in entry_map.keys():
			var fl := str(ek)
			if (fl.ends_with("-mini.png") or fl.ends_with("-mini.dds") or fl.ends_with("-mini.jpg") or fl.ends_with("-mini.jpeg")):
				var zp := str(entry_map[ek])
				if _save_resized_png(_decode_image_bytes(zsrc.read_file(zp), zp), dst_dir.path_join("preview.png"), 640):
					preview_rel = "preview.png"
					break
	var spawn_points_out: Array = []
	if not rixof_spawns.is_empty():
		for spi in range(rixof_spawns.size()):
			var rsp: Dictionary = rixof_spawns[spi]
			var rsid := str(rsp.get("id", "spawn_%d" % spi))
			var rpos: Array = rsp.get("pos", start_pos)
			var rprev_req := str(rsp.get("preview", "")).strip_edges()
			var rprev_saved := ""
			if not rprev_req.is_empty():
				var zmatch := str(entry_map.get(rprev_req.to_lower(), entry_map.get(rprev_req.get_file().to_lower(), "")))
				if not zmatch.is_empty():
					var pbytes := zsrc.read_file(zmatch)
					if not pbytes.is_empty():
						rprev_saved = zmatch.get_file()
						var pf := FileAccess.open(dst_dir.path_join(rprev_saved), FileAccess.WRITE)
						if pf != null:
							pf.store_buffer(pbytes)
							pf.close()
			var ru_meta: Dictionary = rixof_spawns_ru.get(rsid, {})
			var is_def := (rsid == rixof_spawn_default_id) if not rixof_spawn_default_id.is_empty() else (spi == 0)
			spawn_points_out.append({
				"id": rsid,
				"name": str(rsp.get("name", rsid)),
				"name_ru": str(ru_meta.get("name_ru", "")),
				"description": str(rsp.get("description", "")),
				"description_ru": str(ru_meta.get("description_ru", "")),
				"pos": [float(rpos[0]) - shift_x, float(rpos[1]), float(rpos[2]) - shift_z],
				"yaw": float(rsp.get("yaw", 0.0)),
				"preview": rprev_saved,
				"default": is_def,
			})
	zr.close()
	for apr_c in zsrc.packs:
		(apr_c as ZIPReader).close()
	cleanup_fn.call()

	var saved_hub_cover := _save_hub_cover(opts, dst_dir)
	if not saved_hub_cover.is_empty():
		preview_rel = saved_hub_cover

	var hub_meta_dict: Dictionary = opts.get("hub_meta", {}) if opts.get("hub_meta") is Dictionary else {}
	var display_name := str(hub_meta_dict.get("title", "")).strip_edges()
	if display_name.is_empty():
		display_name = map_name

	var manifest := {
		"id": mod_id,
		"name": display_name,
		"author": author if not author.is_empty() else str(hub_meta_dict.get("original_author", "Rigs of Rods")),
		"description": str(hub_meta_dict.get("short_description", "%dx%d m • %d objects" % [int(world_x), int(world_z), objects_out.size()])),
		"type": "terrn2",
		"is_user_mod": true,
		"world_size": [world_x, world_y, world_z],
		"start_pos": [float(start_pos[0]) - shift_x, float(start_pos[1]), float(start_pos[2]) - shift_z],
		"spawn_points": spawn_points_out,
		# Original (single-page) RoR bounds inside the stitched terrain: density/colour maps of
		# grass and trees span exactly this rectangle upstream.
		"map_bounds": [-shift_x, -shift_z, orig_wx - shift_x, orig_wz - shift_z],
		"terrain_pages": [npx, npz],
		"gravity": gravity,
		"has_water": has_water,
		"water_line": water_line,
		"water_bottom_line": water_bottom_line,
		"ambient_color": ambient_color,
		"sky_color": sky_color,
		"caelum_cfg": caelum_cfg,
		"sandstorm_cubemap": sandstorm_cubemap,
		"sight_range": sight_range,
		"heightmap": heightmap_rel,
		"heightmap_r16": heightmap_r16_rel,
		"heightmap_size": heightmap_size,
		"ground_map": ground_map_rel,
		"ground_map_size": ground_map_size,
		"ground_palette": ground_palette,
		"terrain_splat": terrain_splat_out,
		"grass_layers": grass_layers_out,
		"preview": preview_rel,
		"materials": materials_out,
		"objects": objects_out,
		"entities": entities_out,
		"scripts": script_files,
		"assetpacks": assetpack_files,
		"missing_assetpacks": missing_assetpacks,
	}
	var fa := FileAccess.open(dst_dir.path_join("terrain.json"), FileAccess.WRITE)
	if fa == null:
		_remove_dir_recursive(dst_dir)
		return {"ok": false, "error": "Could not write terrain.json to user storage."}
	fa.store_string(JSON.stringify(manifest, "\t"))
	fa.close()

	persist_hub_meta.call(dst_dir, preview_rel)
	if not commit_staging.call():
		return {"ok": false, "error": "Failed to finalize map directory."}

	var extra_reg := {
		"hub_id": str(opts.get("hub_id", hub_meta_dict.get("id", ""))),
		"version": str(opts.get("version", hub_meta_dict.get("version", "1.0.0"))),
		"archive": zip_stem.get_file() + ".zip",
		"sha256": actual_sha,
		"source": "modhub" if not str(opts.get("hub_id", hub_meta_dict.get("id", ""))).is_empty() else "manual",
		"category_slug": "maps",
		"category_name": str(hub_meta_dict.get("category_name", "Карты")),
		"manifest": final_dir.path_join("terrain.json"),
		"original_author": str(manifest["author"]),
		"publisher": str(hub_meta_dict.get("publisher", "")),
		"license_name": str(hub_meta_dict.get("license_name", "")),
		"archive_size": int(hub_meta_dict.get("archive_size", 0)),
		"short_description": str(manifest["description"]),
	}
	_register_installed_mod(mod_id, display_name, "map", 1, final_dir, preview_rel, extra_reg)
	progress_changed.emit(100.0, "Map '%s' installed (%d objects)!" % [display_name, objects_out.size()])
	return {
		"ok": true,
		"id": mod_id,
		"name": display_name,
		"category": "map",
		"configs": 1,
		"objects": objects_out.size(),
		"missing_assetpacks": missing_assetpacks,
		"dir": final_dir,
		"sha256": actual_sha,
		"needs_preview": preview_rel.is_empty(),
	}

# Map archive plus attached asset packs ("assetpack://<index>|<entry>" paths).
class ArchiveSource:
	extends RefCounted
	var main: ZIPReader
	var packs: Array = []
	func read_file(path: String) -> PackedByteArray:
		if path.begins_with(ASSETPACK_PREFIX):
			var rest := path.substr(ASSETPACK_PREFIX.length())
			var bar := rest.find("|")
			var pi := int(rest.substr(0, bar)) if bar > 0 else -1
			if pi >= 0 and pi < packs.size():
				return (packs[pi] as ZIPReader).read_file(rest.substr(bar + 1))
			return PackedByteArray()
		return main.read_file(path)

# Asset packs (*.assetpack inside a zip) are stored as-is and attached to maps that list them
# under [AssetPacks] in their .terrn2, like upstream CacheSystem::LoadAssetPack.
static func _assetpack_key(name: String) -> String:
	var k := name.strip_edges().get_file().to_lower()
	if k.ends_with(".zip"):
		k = k.get_basename()
	if not k.ends_with(".assetpack"):
		k += ".assetpack"
	return k

static func _installed_assetpack_path(name: String) -> String:
	var p := MODS_ASSETPACKS_DIR.path_join(_assetpack_key(name) + ".zip")
	return p if FileAccess.file_exists(p) else ""

func _install_assetpack(archive_path: String, descriptor_entry: String) -> Dictionary:
	DirAccess.make_dir_recursive_absolute(MODS_ASSETPACKS_DIR)
	var key := _assetpack_key(descriptor_entry)
	var dst := MODS_ASSETPACKS_DIR.path_join(key + ".zip")
	progress_changed.emit(60.0, "Installing asset pack...")
	if DirAccess.copy_absolute(archive_path, dst) != OK:
		return {"ok": false, "error": "Could not store asset pack."}
	progress_changed.emit(100.0, "Asset pack installed")
	return {"ok": true, "id": key, "name": key.get_basename(), "category": "assetpack", "configs": 0, "dir": MODS_ASSETPACKS_DIR, "needs_preview": false}

# ---------------------------------------------------------------------------------------------
# Ogre Terrain Config (.otc) helpers, mirroring upstream source/main/resources/otc_fileformat.
# ---------------------------------------------------------------------------------------------

# Ogre::ConfigFile with separators "\t:=": key ends at the first separator, keys compared lowercase.
static func _otc_parse_kv(text: String) -> Dictionary:
	var out: Dictionary = {}
	for raw_l in text.replace("\r", "").split("\n"):
		var line := raw_l.strip_edges()
		if line.is_empty() or line.begins_with("#") or line.begins_with("//") or line.begins_with(";") or line.begins_with("["):
			continue
		var cut := -1
		for sep in ["=", ":", "\t"]:
			var p := line.find(sep)
			if p > 0 and (cut == -1 or p < cut):
				cut = p
		if cut <= 0:
			continue
		var k := line.substr(0, cut).strip_edges().to_lower()
		var v := line.substr(cut + 1).strip_edges()
		while not v.is_empty() and (v[0] == "=" or v[0] == ":" or v[0] == "\t"):
			v = v.substr(1).strip_edges()
		if not out.has(k):
			out[k] = v
	return out

static func _otc_num(kv: Dictionary, key: String, def: float) -> float:
	var v := str(kv.get(key, ""))
	return float(v) if v.is_valid_float() else def

static func _otc_bool(kv: Dictionary, key: String, def: bool) -> bool:
	if not kv.has(key):
		return def
	return str(kv[key]).to_lower() in ["1", "true", "yes", "on"]

# OTCParser::LoadPageConfig: line 0 = heightmap (blank for flat maps), line 1 = layer count,
# then "worldSize, diffuse, normal, blendmap, channel, alpha" per layer. Layer 0 is the base layer.
static func _otc_parse_page(text: String) -> Dictionary:
	var plines: Array[String] = []
	for raw_l in text.replace("\r", "").split("\n"):
		var s := raw_l.strip_edges()
		if s.is_empty() or s.begins_with(";") or s.begins_with("/"):
			continue
		plines.append(s)
	var heightmap := ""
	var layer_start := 0
	if not plines.is_empty():
		if plines[0].is_valid_int():
			layer_start = 1  # blank heightmap line (Flat=1) was skipped above
		else:
			heightmap = plines[0]
			layer_start = 2 if (plines.size() >= 2 and plines[1].is_valid_int()) else 1
	var layers: Array = []
	for li in range(layer_start, plines.size()):
		var sparts: Array[String] = []
		for ctok in plines[li].split(","):
			sparts.append(ctok.strip_edges())
		if sparts.size() < 2:
			sparts.assign(_split_comma_or_ws(plines[li], 2))
		if sparts.is_empty() or not sparts[0].is_valid_float():
			continue
		var tile_m := float(sparts[0])
		if tile_m <= 0.01:
			tile_m = 8.0
		var ch := sparts[4].to_upper().substr(0, 1) if (sparts.size() > 4 and not sparts[4].is_empty()) else "R"
		if not ch in ["R", "G", "B", "A"]:
			ch = "R"
		layers.append({
			"tile_m": tile_m,
			"diffuse": sparts[1] if sparts.size() > 1 else "",
			"normal": sparts[2] if sparts.size() > 2 else "",
			"blendmap": sparts[3] if sparts.size() > 3 else "",
			"channel": ch,
			"alpha": clampf(float(sparts[5]), 0.0, 1.0) if (sparts.size() > 5 and sparts[5].is_valid_float()) else 1.0,
		})
	return {"heightmap": heightmap, "layers": layers}

static func _otc_is_shadow_layer(ld: Dictionary) -> bool:
	return str(ld.get("diffuse", "")).to_lower().find("shadow") != -1 or str(ld.get("blendmap", "")).to_lower().find("shadow") != -1

# Loads one page heightmap like TerrainGeometryManager::LoadHeightmap (raw L8/L16 or image, flipX/flipY)
# and resamples it to out_n x out_n, as Ogre does when the image size differs from PageSize.
# Row 0 of the result is the page's minimum world Z.
static func _otc_load_page_heights(hbytes: PackedByteArray, entry: String, raw_size: int, raw_bpp: int, flip_x: bool, flip_y: bool, out_n: int) -> PackedInt32Array:
	var side := 0
	var src := PackedInt32Array()
	var hl := entry.to_lower()
	if hl.ends_with(".raw") or hl.ends_with(".r16"):
		var bpp := 1 if raw_bpp == 1 else 2
		var n_samp := hbytes.size() / bpp
		side = raw_size if (raw_size > 1 and raw_size * raw_size <= n_samp) else int(floor(sqrt(float(n_samp))))
		if side < 2:
			return PackedInt32Array()
		src.resize(side * side)
		if bpp == 2:
			for ii in range(side * side):
				src[ii] = hbytes.decode_u16(ii * 2)
		else:
			for ii in range(side * side):
				src[ii] = int(hbytes[ii]) * 257
	else:
		var img := _decode_image_bytes(hbytes, entry)
		if img == null or img.is_empty():
			return PackedInt32Array()
		if img.is_compressed():
			img.decompress()
		side = maxi(img.get_width(), img.get_height())
		if img.get_width() != side or img.get_height() != side:
			img.resize(side, side, Image.INTERPOLATE_BILINEAR)
		if img.get_format() != Image.FORMAT_RH and img.get_format() != Image.FORMAT_RF:
			img.convert(Image.FORMAT_RF)
		src.resize(side * side)
		for iz in range(side):
			for ix in range(side):
				src[iz * side + ix] = clampi(int(round(img.get_pixel(ix, iz).r * 65535.0)), 0, 65535)
	# Ogre::Image::flipAroundX flips rows, flipAroundY flips columns.
	if flip_x or flip_y:
		var flipped := PackedInt32Array()
		flipped.resize(side * side)
		for iz in range(side):
			var sz := (side - 1 - iz) if flip_x else iz
			for ix in range(side):
				var sx := (side - 1 - ix) if flip_y else ix
				flipped[iz * side + ix] = src[sz * side + sx]
		src = flipped
	if side == out_n:
		return src
	var out := PackedInt32Array()
	out.resize(out_n * out_n)
	var scale := float(side - 1) / float(out_n - 1)
	for iz in range(out_n):
		var fz := float(iz) * scale
		var z0 := clampi(int(floor(fz)), 0, side - 1)
		var z1 := mini(z0 + 1, side - 1)
		var tz := fz - float(z0)
		for ix in range(out_n):
			var fx := float(ix) * scale
			var x0 := clampi(int(floor(fx)), 0, side - 1)
			var x1 := mini(x0 + 1, side - 1)
			var tx := fx - float(x0)
			var top := lerpf(float(src[z0 * side + x0]), float(src[z0 * side + x1]), tx)
			var bot := lerpf(float(src[z1 * side + x0]), float(src[z1 * side + x1]), tx)
			out[iz * out_n + ix] = clampi(int(round(lerpf(top, bot, tz))), 0, 65535)
	return out

# ---------------------------------------------------------------------------------------------
# Procedural roads: port of upstream terrain/ProceduralManager.cpp + terrain/ProceduralRoad.cpp.
# Points: {pos: Vector3 (map-local), rot: Quaternion, type: String, pillar: int, width, bwidth, bheight}.
# ---------------------------------------------------------------------------------------------

enum RoadFit { NONE, ROAD, ROADS1, ROADS2, ROADS3, ROADS4, CONCRETEWALL, CONCRETEWALLI, CONCRETETOP, CONCRETEUNDER, BRICKWALL }

# TObjParser::CalcRotation
static func _tobj_rotation(rx: float, ry: float, rz: float, rot_yxz: bool) -> Quaternion:
	var qx := Quaternion(Vector3.RIGHT, deg_to_rad(rx))
	var qy := Quaternion(Vector3.UP, deg_to_rad(ry))
	var qz := Quaternion(Vector3.BACK, deg_to_rad(rz))
	return (qy * qx * qz) if rot_yxz else (qx * qy * qz)

static func _road_type_from_name(n: String) -> Array:
	# Returns [type, pillartype] like TObjParser::ProcessProceduralLine.
	match n.to_lower():
		"flat": return ["flat", 0]
		"left": return ["left", 0]
		"right": return ["right", 0]
		"both": return ["both", 0]
		"bridge": return ["bridge", 1]
		"monorail": return ["monorail", 2]
		"monorail2": return ["monorail", 0]
		"bridge_no_pillars": return ["bridge", 0]
	return ["auto", 1]

# Ogre::SimpleSpline with auto tangents (Catmull-Rom), non-closed.
static func _spline_interp(pts: Array, tans: Array, i: int, t: float) -> Vector3:
	var p1: Vector3 = pts[i]
	if i + 1 >= pts.size() or t <= 0.0:
		return p1
	var p2: Vector3 = pts[i + 1]
	if t >= 1.0:
		return p2
	var t2 := t * t
	var t3 := t2 * t
	return p1 * (2.0 * t3 - 3.0 * t2 + 1.0) + p2 * (-2.0 * t3 + 3.0 * t2) + (tans[i] as Vector3) * (t3 - 2.0 * t2 + t) + (tans[i + 1] as Vector3) * (t3 - t2)

static func _build_procedural_road(points: Array, smoothing_splits: int, height_fn: Callable, mat_name: String, custom_gm: String, collision: bool) -> Dictionary:
	if points.size() < 2:
		return {}
	# ProceduralManager::rebuildObjectMesh: expand into blocks (optionally spline-smoothed).
	var blocks: Array = []
	if smoothing_splits > 0:
		var sp: Array = []
		for p in points:
			sp.append((p as Dictionary)["pos"])
		var tans: Array = []
		var last := sp.size() - 1
		for i in range(sp.size()):
			if i == 0:
				tans.append(((sp[1] as Vector3) - (sp[0] as Vector3)) * 0.5)
			elif i == last:
				tans.append(((sp[last] as Vector3) - (sp[last - 1] as Vector3)) * 0.5)
			else:
				tans.append(((sp[i + 1] as Vector3) - (sp[i - 1] as Vector3)) * 0.5)
		var nseg := smoothing_splits + 1
		for ip in range(points.size()):
			var pp: Dictionary = points[ip]
			for iseg in range(1, nseg + 1):
				if ip == 0:
					blocks.append(pp.duplicate())
					continue
				var prog := float(iseg) / float(nseg)
				var prev: Dictionary = points[ip - 1]
				var qa: Quaternion = prev["rot"]
				var qb: Quaternion = pp["rot"]
				var qn := Quaternion(qa.x + prog * (qb.x - qa.x), qa.y + prog * (qb.y - qa.y), qa.z + prog * (qb.z - qa.z), qa.w + prog * (qb.w - qa.w))
				qn = qn.normalized() if qn.length_squared() > 1e-12 else qb
				var b := pp.duplicate()
				b["pos"] = _spline_interp(sp, tans, ip - 1, prog)
				b["rot"] = qn
				b["width"] = lerpf(float(prev["width"]), float(pp["width"]), prog)
				b["bwidth"] = lerpf(float(prev["bwidth"]), float(pp["bwidth"]), prog)
				b["bheight"] = lerpf(float(prev["bheight"]), float(pp["bheight"]), prog)
				blocks.append(b)
	else:
		for p in points:
			blocks.append((p as Dictionary).duplicate())

	# Plain Arrays: lambdas capture Packed*Array by value, so appends inside them would be lost.
	var verts: Array = []
	var norms: Array = []
	var uvs: Array = []
	var idx: Array = []
	var col: Dictionary = {}  # ground model -> Array of triangle corners

	var base_of := func(p: Vector3) -> Vector3:
		var y: float = float(height_fn.call(p.x, p.z)) - 0.01
		if y > p.y:
			y = p.y - 0.01
		return Vector3(p.x, y, p.z)

	var tex_fit := func(ps: Array, fit: int, pos: Vector3, lastpos: Vector3) -> Array:
		var out: Array = [Vector2.ZERO, Vector2.ZERO, Vector2.ZERO, Vector2.ZERO]
		if fit == RoadFit.NONE:
			return out
		var wall := fit == RoadFit.BRICKWALL or fit == RoadFit.CONCRETEWALL or fit == RoadFit.CONCRETEWALLI
		var r1 := pos
		var r2 := lastpos
		var qs: Array = ps.duplicate()
		if not wall:
			for i in range(4):
				var q: Vector3 = qs[i]
				q.y = 0.0
				qs[i] = q
			r1.y = 0.0
			r2.y = 0.0
		var bx := r2 - r1
		bx = bx.normalized() if bx.length_squared() > 1e-12 else Vector3.RIGHT
		var by := Vector3.UP
		var bz := bx.cross(by)
		var basis := Basis(bx, by, bz)
		if absf(basis.determinant()) < 1e-6:
			return out
		var fwd := basis.inverse()
		var refz := 0.0
		for i in range(4):
			var trv: Vector3 = fwd * ((qs[i] as Vector3) - r1)
			match fit:
				RoadFit.BRICKWALL:
					out[i] = Vector2(trv.x / 10.0, minf(1.0, 0.746 - trv.y * 0.25 / 4.5))
				RoadFit.CONCRETEWALL:
					out[i] = Vector2(trv.x / 10.0, minf(1.0, 0.496 - (trv.y - 0.7) * 0.25 / 4.5))
				RoadFit.CONCRETEWALLI:
					out[i] = Vector2(trv.x / 10.0, minf(1.0, 0.496 + trv.y * 0.25 / 4.5))
				RoadFit.CONCRETETOP:
					if i == 0:
						refz = trv.z
					out[i] = Vector2(trv.x / 10.0, 0.621 + (trv.z - refz) * 0.25 / 4.5)
				_:
					var v1 := 0.072
					var v2 := 0.423
					if fit == RoadFit.ROADS1:
						v1 = 0.001
						v2 = 0.036
					elif fit == RoadFit.ROADS2:
						v1 = 0.036
						v2 = 0.072
					elif fit == RoadFit.ROADS3:
						v1 = 0.423
						v2 = 0.458
					elif fit == RoadFit.ROADS4:
						v1 = 0.458
						v2 = 0.493
					elif fit == RoadFit.CONCRETEUNDER:
						v1 = 0.496
						v2 = 0.745
					out[i] = Vector2(trv.x / 10.0, v1 if i < 2 else v2)
		return out

	var add_quad := func(p1: Vector3, p2: Vector3, p3: Vector3, p4: Vector3, fit: int, pos: Vector3, lastpos: Vector3, flip: bool = false) -> void:
		var tc: Array = tex_fit.call([p1, p2, p3, p4], fit, pos, lastpos)
		var n := (p3 - p1).cross(p4 - p2)
		n = n.normalized() if n.length_squared() > 1e-12 else Vector3.UP
		var b := verts.size()
		for i in range(4):
			norms.append(n)
			uvs.append(tc[i])
		verts.append(p1); verts.append(p2); verts.append(p3); verts.append(p4)
		var tri: Array = [0, 1, 3, 1, 2, 3] if flip else [0, 1, 2, 0, 2, 3]
		for t in tri:
			idx.append(b + int(t))
		if collision:
			var gm := custom_gm
			if gm.is_empty():
				gm = "asphalt" if fit in [RoadFit.ROAD, RoadFit.ROADS1, RoadFit.ROADS2, RoadFit.ROADS3, RoadFit.ROADS4] else "concrete"
			if not col.has(gm):
				col[gm] = []
			var arr: Array = col[gm]
			var qp: Array = [p1, p2, p3, p4]
			for t in tri:
				arr.append(qp[int(t)])

	var compute_points := func(pos: Vector3, rot: Quaternion, rtype: String, width: float, bwidth: float, bheight: float) -> Array:
		var hw := width / 2.0
		var pts: Array = []
		pts.resize(8)
		match rtype:
			"flat":
				pts[1] = pos + rot * Vector3(0, -bheight, bwidth + hw)
				pts[0] = base_of.call(pts[1])
				pts[2] = pos + rot * Vector3(0, -bheight / 4.0, bwidth / 3.0 + hw)
				pts[3] = pos + rot * Vector3(0, 0, hw)
				pts[4] = pos + rot * Vector3(0, 0, -hw)
				pts[5] = pos + rot * Vector3(0, -bheight / 4.0, -bwidth / 3.0 - hw)
				pts[6] = pos + rot * Vector3(0, -bheight, -bwidth - hw)
				pts[7] = base_of.call(pts[6])
			"both":
				pts[1] = pos + rot * Vector3(0, bheight, bwidth + hw)
				pts[0] = base_of.call(pts[1])
				pts[2] = pos + rot * Vector3(0, bheight, hw)
				pts[3] = pos + rot * Vector3(0, 0, hw)
				pts[4] = pos + rot * Vector3(0, 0, -hw)
				pts[5] = pos + rot * Vector3(0, bheight, -hw)
				pts[6] = pos + rot * Vector3(0, bheight, -bwidth - hw)
				pts[7] = base_of.call(pts[6])
			"left":
				pts[1] = pos + rot * Vector3(0, -bheight, bwidth + hw)
				pts[0] = base_of.call(pts[1])
				pts[2] = pos + rot * Vector3(0, -bheight / 4.0, bwidth / 3.0 + hw)
				pts[3] = pos + rot * Vector3(0, 0, hw)
				pts[4] = pos + rot * Vector3(0, 0, -hw)
				pts[5] = pos + rot * Vector3(0, bheight, -hw)
				pts[6] = pos + rot * Vector3(0, bheight, -bwidth - hw)
				pts[7] = base_of.call(pts[6])
			"right":
				pts[1] = pos + rot * Vector3(0, bheight, bwidth + hw)
				pts[0] = base_of.call(pts[1])
				pts[2] = pos + rot * Vector3(0, bheight, hw)
				pts[3] = pos + rot * Vector3(0, 0, hw)
				pts[4] = pos + rot * Vector3(0, 0, -hw)
				pts[5] = pos + rot * Vector3(0, -bheight / 4.0, -bwidth / 3.0 - hw)
				pts[6] = pos + rot * Vector3(0, -bheight, -bwidth - hw)
				pts[7] = base_of.call(pts[6])
			"bridge":
				pts[0] = pos + rot * Vector3(0, -0.4, bwidth + hw)
				pts[1] = pos + rot * Vector3(0, bheight, bwidth + hw)
				pts[2] = pos + rot * Vector3(0, bheight, hw)
				pts[3] = pos + rot * Vector3(0, 0, hw)
				pts[4] = pos + rot * Vector3(0, 0, -hw)
				pts[5] = pos + rot * Vector3(0, bheight, -hw)
				pts[6] = pos + rot * Vector3(0, bheight, -bwidth - hw)
				pts[7] = pos + rot * Vector3(0, -0.4, -bwidth - hw)
			_:  # monorail
				pts[0] = pos + rot * Vector3(0, -1.4, bwidth + hw)
				pts[1] = pos + rot * Vector3(0, bheight, bwidth + hw)
				pts[2] = pos + rot * Vector3(0, bheight, hw)
				pts[3] = pos + rot * Vector3(0, 0, hw)
				pts[4] = pos + rot * Vector3(0, 0, -hw)
				pts[5] = pos + rot * Vector3(0, bheight, -hw)
				pts[6] = pos + rot * Vector3(0, bheight, -bwidth - hw)
				pts[7] = pos + rot * Vector3(0, -1.4, -bwidth - hw)
		return pts

	# ProceduralRoad::addBlock
	var first := true
	var last_pos := Vector3.ZERO
	var last_rot := Quaternion.IDENTITY
	var last_type := "flat"
	var last_w := 10.0
	var last_bw := 1.4
	var last_bh := 0.2
	var pillar_counter := 0
	for bk in blocks:
		var bd: Dictionary = bk
		var pos: Vector3 = bd["pos"]
		var rot: Quaternion = bd["rot"]
		var rtype := str(bd["type"])
		var width := float(bd["width"])
		var bwidth := float(bd["bwidth"])
		var bheight := float(bd["bheight"])
		var pillartype := int(bd["pillar"])
		if rtype == "auto":
			width = 10.0
			bwidth = 1.4
			bheight = 0.2
			var lv := pos + rot * Vector3(0, 0, bwidth + width / 2.0)
			var rv := pos + rot * Vector3(0, 0, -bwidth - width / 2.0)
			var dl := lv.y - float(height_fn.call(lv.x, lv.z))
			var dr := rv.y - float(height_fn.call(rv.x, rv.z))
			var lim := bheight + 0.1
			if dl < lim and dr < lim: rtype = "flat"
			if dl < lim and dr >= lim and dr < 4.0: rtype = "left"
			if dl >= lim and dl < 4.0 and dr < lim: rtype = "right"
			if dl >= lim and dl < 4.0 and dr >= lim and dr < 4.0: rtype = "both"
			if rtype == "auto": rtype = "bridge"
			if rtype != "flat":
				width = 10.0
				bwidth = 0.4
				bheight = 0.5
		if not first:
			if rtype == "monorail":
				pos.y += 2.0
			var pts: Array = compute_points.call(pos, rot, rtype, width, bwidth, bheight)
			var lpts: Array = compute_points.call(last_pos, last_rot, last_type, last_w, last_bw, last_bh)
			add_quad.call(pts[4], lpts[4], lpts[3], pts[3], RoadFit.CONCRETETOP if rtype == "monorail" else RoadFit.ROAD, pos, last_pos)
			if rtype == "flat" and last_type == "flat":
				add_quad.call(pts[5], lpts[5], lpts[4], pts[4], RoadFit.ROADS3, pos, last_pos)
				add_quad.call(pts[3], lpts[3], lpts[2], pts[2], RoadFit.ROADS2, pos, last_pos)
				add_quad.call(pts[6], lpts[6], lpts[5], pts[5], RoadFit.ROADS4, pos, last_pos)
				add_quad.call(pts[2], lpts[2], lpts[1], pts[1], RoadFit.ROADS1, pos, last_pos)
			else:
				var fl := rtype == "flat" or rtype == "left"
				var fr := not (rtype == "flat" or rtype == "right")
				add_quad.call(pts[5], lpts[5], lpts[4], pts[4], RoadFit.CONCRETEWALLI, pos, last_pos, fl)
				add_quad.call(pts[3], lpts[3], lpts[2], pts[2], RoadFit.CONCRETEWALLI, pos, last_pos, fr)
				add_quad.call(pts[6], lpts[6], lpts[5], pts[5], RoadFit.CONCRETETOP, pos, last_pos, fl)
				add_quad.call(pts[2], lpts[2], lpts[1], pts[1], RoadFit.CONCRETETOP, pos, last_pos, fr)
			var elevated := rtype == "bridge" or last_type == "bridge" or rtype == "monorail" or last_type == "monorail"
			if elevated:
				add_quad.call(pts[1], lpts[1], lpts[0], pts[0], RoadFit.CONCRETEWALL, pos, last_pos)
				add_quad.call(lpts[6], pts[6], pts[7], lpts[7], RoadFit.CONCRETEWALL, pos, last_pos)
				add_quad.call(pts[0], lpts[0], lpts[7], pts[7], RoadFit.CONCRETEUNDER, pos, last_pos, true)
			else:
				add_quad.call(pts[1], lpts[1], lpts[0], pts[0], RoadFit.BRICKWALL, pos, last_pos)
				add_quad.call(lpts[6], pts[6], pts[7], lpts[7], RoadFit.BRICKWALL, pos, last_pos)
			if (rtype == "bridge" or rtype == "monorail") and pillartype > 0:
				var lv2 := pos + rot * Vector3(0, 0, bwidth + width / 2.0)
				var rv2 := pos + rot * Vector3(0, 0, -bwidth - width / 2.0)
				var l0: Vector3 = lpts[0]
				var l7: Vector3 = lpts[7]
				var p1v: Vector3 = pts[1]
				var p6v: Vector3 = pts[6]
				var span := (l0 + (p1v - l0) / 2.0) - (l7 + (p6v - l7) / 2.0)
				var middle := l0 - span * 0.5
				var h_l := float(height_fn.call(lv2.x, lv2.z))
				var h_r := float(height_fn.call(rv2.x, rv2.z))
				var h_m := float(height_fn.call(middle.x, middle.z))
				var built := true
				var side := 0.5
				if pos.y - h_m < 10.0:
					side = 0.8 if h_l >= h_r else 0.2
				pillar_counter += 1
				if pillartype == 2:
					side = 0.5
					if pillar_counter % 5 != 0:
						built = false
				middle = l0 - span * side
				var plen := middle.y - float(height_fn.call(middle.x, middle.z)) + 5.0
				var w2 := plen / 30.0
				if pillartype == 2 and plen > 20.0:
					built = false
				if w2 > 5.0:
					w2 = 5.0
				if pillartype == 2:
					w2 = 0.2
				if w2 >= 0.2 and built:
					var m := middle
					add_quad.call(m + Vector3(-w2, -plen, -w2), m + Vector3(-w2, 0, -w2), m + Vector3(w2, 0, -w2), m + Vector3(w2, -plen, -w2), RoadFit.CONCRETETOP, pos, last_pos)
					add_quad.call(m + Vector3(w2, -plen, w2), m + Vector3(w2, 0, w2), m + Vector3(-w2, 0, w2), m + Vector3(-w2, -plen, w2), RoadFit.CONCRETETOP, pos, last_pos)
					add_quad.call(m + Vector3(-w2, -plen, w2), m + Vector3(-w2, 0, w2), m + Vector3(-w2, 0, -w2), m + Vector3(-w2, -plen, -w2), RoadFit.CONCRETETOP, pos, last_pos)
					add_quad.call(m + Vector3(w2, -plen, -w2), m + Vector3(w2, 0, -w2), m + Vector3(w2, 0, w2), m + Vector3(w2, -plen, w2), RoadFit.CONCRETETOP, pos, last_pos)
		else:
			first = false
			var pts0: Array = compute_points.call(pos, rot, rtype, width, bwidth, bheight)
			add_quad.call(pts0[0], pts0[1], pts0[2], pts0[3], RoadFit.NONE, pos, pos)
			add_quad.call(pts0[0], pts0[3], pts0[4], pts0[7], RoadFit.NONE, pos, pos)
			add_quad.call(pts0[4], pts0[5], pts0[6], pts0[7], RoadFit.NONE, pos, pos)
		last_pos = pos
		last_rot = rot
		last_w = width
		last_bw = bwidth
		last_bh = bheight
		last_type = rtype

	if idx.is_empty():
		return {}
	var out := {"visual": _pack_rormesh_v1(mat_name, PackedVector3Array(verts), PackedVector3Array(norms), PackedVector2Array(uvs), PackedInt32Array(idx)), "collision": {}}
	for gm in col.keys():
		var cv := PackedVector3Array(col[gm])
		var cn := PackedVector3Array()
		var cu := PackedVector2Array()
		var ci := PackedInt32Array()
		cn.resize(cv.size())
		cu.resize(cv.size())
		ci.resize(cv.size())
		for i in range(cv.size()):
			ci[i] = i
			cn[i] = Vector3.UP
		(out["collision"] as Dictionary)[gm] = _pack_rormesh_v1(mat_name, cv, cn, cu, ci)
	return out

static func _pack_rormesh_v1(mat_name: String, verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, idx: PackedInt32Array) -> PackedByteArray:
	var mb := mat_name.to_utf8_buffer()
	var vc := verts.size()
	var ic := idx.size()
	var buf := PackedByteArray()
	buf.resize(12 + mb.size() + 8 + vc * 32 + ic * 4)
	buf[0] = 0x52; buf[1] = 0x4F; buf[2] = 0x52; buf[3] = 0x4D
	buf.encode_u32(4, 1)
	buf.encode_u32(8, mb.size())
	for bi in range(mb.size()):
		buf[12 + bi] = mb[bi]
	var off := 12 + mb.size()
	buf.encode_u32(off, vc)
	buf.encode_u32(off + 4, ic)
	off += 8
	for vi in range(vc):
		var vo := off + vi * 32
		var vp := verts[vi]
		var vn := norms[vi]
		var vuv := uvs[vi]
		buf.encode_float(vo + 0, vp.x); buf.encode_float(vo + 4, vp.y); buf.encode_float(vo + 8, vp.z)
		buf.encode_float(vo + 12, vn.x); buf.encode_float(vo + 16, vn.y); buf.encode_float(vo + 20, vn.z)
		buf.encode_float(vo + 24, vuv.x); buf.encode_float(vo + 28, vuv.y)
	var io := off + vc * 32
	for ii in range(ic):
		buf.encode_u32(io + ii * 4, idx[ii])
	return buf


# ---------------------------------------------------------------------------------------------------------
# RoR SkinZip support (port of source/main/resources/skin_fileformat/SkinFileFormat.cpp)
# ---------------------------------------------------------------------------------------------------------
static func _split_skin_params(line: String) -> PackedStringArray:
	var out := PackedStringArray()
	var cur := ""
	for ch in line:
		if ch == "\t" or ch == "=" or ch == "," or ch == ";" or ch == "\n":
			if not cur.is_empty():
				out.append(cur.strip_edges())
			cur = ""
		else:
			cur += ch
	if not cur.is_empty():
		out.append(cur.strip_edges())
	return out

## Parses a .skin file into [{name, description, author, guid, preview, replace_textures{old: new}, replace_materials{old: new}}].
static func parse_skin_text(text: String) -> Array:
	var result: Array = []
	var cur: Dictionary = {}
	var want_brace := false
	for raw in text.replace("\r", "").split("\n"):
		var line := raw.strip_edges()
		if line.is_empty() or line.begins_with("//"):
			continue
		if cur.is_empty():
			cur = {"name": line, "description": "", "author": "", "guid": "", "preview": "", "replace_textures": {}, "replace_materials": {}}
			want_brace = true
			continue
		if want_brace:
			want_brace = false
			if line.begins_with("{"):
				line = line.substr(1).strip_edges()
				if line.is_empty():
					continue
		if line == "}":
			result.append(cur)
			cur = {}
			continue
		var params := _split_skin_params(line)
		if params.is_empty():
			continue
		var attrib := params[0].to_lower()
		if attrib == "replacetexture" and params.size() == 3:
			(cur["replace_textures"] as Dictionary)[params[1]] = params[2]
		elif attrib == "replacematerial" and params.size() == 3:
			(cur["replace_materials"] as Dictionary)[params[1]] = params[2]
		elif attrib == "preview" and params.size() >= 2:
			cur["preview"] = params[1]
		elif attrib == "description" and params.size() >= 2:
			cur["description"] = params[1]
		elif attrib == "authorname" and params.size() >= 2:
			cur["author"] = params[1]
		elif attrib == "guid" and params.size() >= 2:
			cur["guid"] = params[1].strip_edges().to_lower()
		elif attrib == "name" and params.size() >= 2:
			cur["name"] = params[1].strip_edges()
	if not cur.is_empty():
		result.append(cur) # not closed with '}' - submit anyway (upstream behaviour)
	return result

## Converts the textures / previews referenced by the .skin files of an archive and returns the manifest
## records. `tex_fn` converts one archive texture into `textures/` and returns the stored file name.
static func _import_skin_defs(zr: ZIPReader, skin_entries: Array, entry_map: Dictionary, tex_fn: Callable, dst_dir: String) -> Array:
	var out: Array = []
	var seen: Dictionary = {}
	for se in skin_entries:
		for sk in parse_skin_text(zr.read_file(str(se)).get_string_from_utf8()):
			var skd: Dictionary = sk
			var key := str(skd["name"]).to_lower() + "|" + str(skd["guid"])
			if seen.has(key):
				continue
			seen[key] = true
			var rt: Dictionary = {}
			for old_t in (skd["replace_textures"] as Dictionary).keys():
				var new_png: String = tex_fn.call(str(skd["replace_textures"][old_t]))
				if not new_png.is_empty():
					rt[str(old_t).get_file().get_basename().to_lower()] = new_png
			var prev_rel := ""
			var prev_name := str(skd["preview"])
			if not prev_name.is_empty():
				var zent := _find_zip_entry_ci(entry_map, prev_name)
				if not zent.is_empty():
					var img := _decode_image_bytes(zr.read_file(zent), zent)
					if img != null:
						DirAccess.make_dir_recursive_absolute(dst_dir.path_join("skins"))
						var rel := "skins/%s.png" % _sanitize_id(str(skd["name"]))
						if _save_resized_png(img, dst_dir.path_join(rel), 256):
							prev_rel = rel
			if rt.is_empty() and (skd["replace_materials"] as Dictionary).is_empty():
				continue # nothing this port can apply
			out.append({
				"name": str(skd["name"]),
				"description": str(skd["description"]),
				"author": str(skd["author"]),
				"guid": str(skd["guid"]),
				"preview": prev_rel,
				"replace_textures": rt,
				"replace_materials": skd["replace_materials"],
			})
	return out

## Skins usable by one vehicle config (upstream matches the skin GUID with the truck GUID).
static func skins_for_guid(skins: Array, guid: String) -> Array:
	var g := guid.strip_edges().to_lower()
	var out: Array = []
	for s in skins:
		if s is Dictionary:
			var sg := str((s as Dictionary).get("guid", "")).to_lower()
			if (not g.is_empty() and sg == g) or sg.is_empty():
				out.append(s)
	return out

## A zip that only contains .skin files (+ textures): add the skins to every installed vehicle mod whose
## config GUID matches.
func _install_skin_pack(zr: ZIPReader, skin_entries: Array, entry_map: Dictionary) -> Dictionary:
	var guids: Dictionary = {}
	for se in skin_entries:
		for sk in parse_skin_text(zr.read_file(str(se)).get_string_from_utf8()):
			if not str(sk["guid"]).is_empty():
				guids[str(sk["guid"])] = true
	if guids.is_empty():
		return {"ok": false, "error": "Skin pack has no GUID - cannot tell which vehicle it belongs to."}
	var targets: Array = []
	for rec in load_installed_mods():
		var dir_p := str((rec as Dictionary).get("dir", ""))
		var man_p := dir_p.path_join("vehicle.json")
		if dir_p.is_empty() or not FileAccess.file_exists(man_p):
			continue
		var man: Variant = JSON.parse_string(FileAccess.get_file_as_string(man_p))
		if not man is Dictionary:
			continue
		for c in (man as Dictionary).get("configs", []):
			if c is Dictionary and guids.has(str((c as Dictionary).get("guid", "")).to_lower()):
				targets.append({"rec": rec, "dir": dir_p, "man": man})
				break
	if targets.is_empty():
		return {"ok": false, "error": "No installed vehicle matches this skin pack (install the vehicle first)."}
	var total := 0
	var first: Dictionary = targets[0]
	for t in targets:
		var dir_p: String = t["dir"]
		var conv: Dictionary = {}
		var tex_fn := func(tname: String) -> String:
			var key := tname.get_file().to_lower()
			if conv.has(key):
				return str(conv[key])
			var zent := _find_zip_entry_ci(entry_map, tname)
			if zent.is_empty():
				return ""
			var img := _decode_image_bytes(zr.read_file(zent), zent)
			var out_png := tname.get_file().get_basename() + ".png"
			if img != null and _save_resized_png(img, dir_p.path_join("textures").path_join(out_png), 2048):
				conv[key] = out_png
				return out_png
			return ""
		var new_skins := _import_skin_defs(zr, skin_entries, entry_map, tex_fn, dir_p)
		var man: Dictionary = t["man"]
		var existing: Array = man.get("skins", [])
		var names: Dictionary = {}
		for e in existing:
			names[str(e.get("name", "")).to_lower()] = true
		for ns in new_skins:
			if not names.has(str(ns["name"]).to_lower()):
				existing.append(ns)
				total += 1
		man["skins"] = existing
		var fa := FileAccess.open(dir_p.path_join("vehicle.json"), FileAccess.WRITE)
		if fa != null:
			fa.store_string(JSON.stringify(man, "\t"))
			fa.close()
	return {"ok": true, "id": str((first["rec"] as Dictionary).get("id", "")), "name": str((first["man"] as Dictionary).get("name", "")),
		"category": "vehicle", "configs": 0, "dir": str(first["dir"]), "skins_added": total}
