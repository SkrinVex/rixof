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
const MODS_INDEX_PATH := "user://mods/installed_mods.json"

const MAX_ZIP_FILES := 4000
const MAX_ZIP_DEPTH := 12
const MAX_SINGLE_ENTRY_BYTES := 128 * 1024 * 1024
const BLOCKED_EXEC_EXTS := {
	"exe": true, "dll": true, "so": true, "dylib": true,
	"bat": true, "cmd": true, "com": true, "msi": true,
	"ps1": true, "vbs": true, "vbe": true, "jse": true,
	"wsf": true, "scr": true, "pif": true, "sh": true,
	"bash": true, "apk": true, "dex": true, "jar": true,
	"elf": true, "hta": true, "cpl": true, "reg": true,
}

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
	# Synthesize rich offline card from vehicle.json for manually imported ZIPs
	var vpath := str(mod_record.get("manifest", mdir.path_join("vehicle.json")))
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

# Legacy 2D DXT files can end partway through the last 4x4 block.
# Decode the complete blocks with Godot, then trim their padding.
static func _decode_partial_dds_blocks(bytes: PackedByteArray) -> Image:
	if bytes.size() < 128 or bytes.decode_u32(0) != 0x20534444 or bytes.decode_u32(4) != 124:
		return null
	if bytes.decode_u32(28) > 1 or bytes.decode_u32(112) != 0:
		return null
	var width := bytes.decode_u32(16)
	var height := bytes.decode_u32(12)
	if width == 0 or height == 0 or width > Image.MAX_WIDTH or height > Image.MAX_HEIGHT or (width % 4 == 0 and height % 4 == 0):
		return null
	var format: Image.Format
	match bytes.slice(84, 88).get_string_from_ascii():
		"DXT1": format = Image.FORMAT_DXT1
		"DXT3": format = Image.FORMAT_DXT3
		"DXT5": format = Image.FORMAT_DXT5
		_: return null
	var padded_width := (width + 3) & ~3
	var padded_height := (height + 3) & ~3
	var block_bytes := 8 if format == Image.FORMAT_DXT1 else 16
	var payload_size := (padded_width >> 2) * (padded_height >> 2) * block_bytes
	if bytes.size() - 128 != payload_size:
		return null
	var img := Image.create_from_data(padded_width, padded_height, false, format, bytes.slice(128))
	if img == null or img.decompress() != OK:
		return null
	return img.get_region(Rect2i(0, 0, width, height))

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
		var partial := _decode_partial_dds_blocks(bytes)
		if partial != null:
			return partial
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
					scripts[cur]["pitch_factors"] = [float(toks[1]), float(toks[2])]
				elif k == "gain_factors" and toks.size() >= 3:
					scripts[cur]["gain_factors"] = [float(toks[1]), float(toks[2])]
				elif k == "sound" and toks.size() >= 3:
					var rp := 0.0 if toks[1].to_lower() == "unpitched" else float(toks[1])
					(scripts[cur]["sounds"] as Array).append({"ref_pitch": rp, "file": toks[2]})
				elif k == "start_sound" and toks.size() >= 3:
					var rp := 0.0 if toks[1].to_lower() == "unpitched" else float(toks[1])
					scripts[cur]["start_sound"] = {"ref_pitch": rp, "file": toks[2]}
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
	var powered_wheels := 0
	var transfer_layout := ""
	var dry_mass := 0.0
	var load_mass := 0.0
	var min_rpm := 800.0
	var max_rpm := 5500.0
	var idle_rpm := 800.0
	var torque := 0.0
	var diff_ratio := 3.5
	var top_gear := 1.0
	var gears := 0
	var engine_type := "Gasoline"
	var has_flex := false
	var node_count := 0
	var beam_count := 0
	var cmd_pairs: Dictionary = {}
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
		if section_names.has(first_tok):
			sec = first_tok
			if sec != "transfercase" or ftoks.size() == 1:
				continue
			line = " ".join(ftoks.slice(1))
		if first_tok.begins_with("set_"):
			continue
		var parts := _split_comma_or_ws(line)
		if sec == "transfercase" and parts.size() >= 2 and parts[0].is_valid_int() and parts[1].is_valid_int():
			var two_wd := parts.size() < 3 or int(parts[2]) != 0
			if int(parts[0]) > 0 and int(parts[1]) != int(parts[0]):
				if int(parts[1]) > 0:
					transfer_layout = "2WD / 4WD" if two_wd else "4WD"
				elif two_wd:
					transfer_layout = "2WD"
		if sec in ["wheels", "wheels2", "meshwheels", "meshwheels2", "flexbodywheels"]:
			var wheel := _split_ws(line.replace(",", " ").replace(":", " ").replace("|", " "))
			var drive_field := 7 if sec == "wheels" else 8
			if wheel.size() >= 12 and wheel[0].is_valid_float() and int(wheel[drive_field]) in [1, 2]:
				powered_wheels += 1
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
			if parts[1].to_lower().begins_with("t"):
				engine_type = "Diesel"
			if parts.size() >= 7:
				var v7 := float(parts[6])
				var v8 := float(parts[7]) if parts.size() >= 8 else 0.0
				idle_rpm = maxf(v7, v8) if (v7 > 0.0 and v8 > 0.0) else v7
		elif (sec == "nodes" or sec == "nodes2") and parts.size() >= 4:
			node_count += 1
			var nx := float(parts[1]); var ny := float(parts[2]); var nz := float(parts[3])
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
	var is_trailer := low_fn.ends_with(".trailer") or (not is_load and not is_machine and torque <= 0.0 and gears == 0)
	var drivetrain := "HEAVY" if is_machine else "2WD"
	if not transfer_layout.is_empty():
		drivetrain = transfer_layout
	elif not is_machine and powered_wheels >= 4:
		drivetrain = "%dWD" % powered_wheels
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
	else:
		if is_machine and engine_type == "Gasoline":
			engine_type = "Diesel"
		var total_ratio := maxf(0.5, diff_ratio * top_gear)
		est_top = clampi(int(round(((max_rpm / 60.0) / total_ratio) * (2.0 * PI * 0.34) * 3.6)), 25 if is_machine else 60, 320)

	var bbox_len := maxf(max_x - min_x, max_z - min_z) if node_count > 0 else 4.5
	var bbox_h := (max_y - min_y) if node_count > 0 else 1.6
	var est_mass := int(round(maxf(150.0, dry_mass + load_mass)))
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
	var has_rormesh := false
	var has_vehicle_json := false
	var vehicle_json_entry := ""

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

	if truck_entries.is_empty() and terrn_entries.is_empty() and not has_vehicle_json:
		zr.close()
		cleanup_fn.call()
		return {"ok": false, "error": "Not a Rixof / Rigs of Rods mod (no .truck, .car, .machine, .trailer, .load, .fixed, or .terrn2 found)."}

	if not terrn_entries.is_empty() and truck_entries.is_empty():
		zr.close()
		cleanup_fn.call()
		return {"ok": false, "error": "Map .zip detected — use a vehicle / machine / trailer / prop .zip (or pre-packed Rixof map)."}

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
	var rec := {
		"id": mod_id,
		"name": mod_name,
		"category": category,
		"configs": config_count,
		"dir": dir_path,
		"manifest": dir_path.path_join("vehicle.json"),
		"preview": dir_path.path_join(preview_rel) if not preview_rel.is_empty() else "",
		"installed_at": int(Time.get_unix_time_from_system()),
	}
	for k in extra.keys():
		rec[k] = extra[k]
	updated.append(rec)
	save_installed_mods(updated)
