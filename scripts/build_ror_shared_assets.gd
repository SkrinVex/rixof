extends SceneTree

# Builds godot_project/assets/ror_shared/ from upstream Rigs of Rods resources/:
#   - ror_materials.json (all upstream tracks/*, managed/*, RoR/*, prop/wheel/flare materials)
#   - textures/*.png     (decoded DDS/PNG shared vehicle/wheel/prop/flare/decal textures)
#   - meshes/*.rormesh   (converted Ogre .mesh shared vehicle props)

const ModImporter = preload("res://scripts/ModImporter.gd")

var UPSTREAM_RES := ProjectSettings.globalize_path("res://..").path_join("resources")
var OUT_ROOT := ProjectSettings.globalize_path("res://assets/ror_shared")

const MATERIAL_FILES := [
	"managed_materials/managed_mats.material",
	"managed_materials/managed_mats_vehicles.material",
	"managed_materials/managed_mats_vehicles_transparent.material",
	"managed_materials/managed_submesh.material",
	"materials/ror.material",
	"materials/general.material",
	"materials/trafficlights.material",
	"particles/particles.material",
]

const SHARED_MESHES := [
	"dashboard.mesh",
	"dashboard-rh.mesh",
	"dashboard-small.mesh",
	"dirwheel.mesh",
	"leftmirror.mesh",
	"rightmirror.mesh",
	"seat.mesh",
	"beacon.mesh",
	"redbeacon.mesh",
	"lightbar.mesh",
	"beam.mesh",
	"nozzle.mesh",
	"spinprop.mesh",
	"arrow2.mesh",
	"airintake.mesh",
	"sphere.mesh",
	"simplesphere.mesh",
]

const EXTRA_CORE_TEXTURES := [
	"Chrome.dds",
	"RustySteel.dds",
	"unknown.dds",
	"tracks.png",
	"tracks.dds",
	"beam.png",
	"wheelface.dds",
	"wheelfaceb.dds",
	"wheelband1.dds",
	"wheelband2.dds",
	"ttwinwheelface.dds",
	"ttwinwheelband.dds",
	"dafrwheelface.dds",
	"daffwheelface.dds",
	"dafwheelband.dds",
	"dodgewheelface.dds",
	"dodgewheelband.dds",
	"tatrawheelface.dds",
	"tatrawheelband.dds",
	"an12wheelface.dds",
	"an12wheelband.dds",
	"dashboard.dds",
	"dirwheel.dds",
	"seat.dds",
	"mirror.dds",
	"mirrorlayer.dds",
	"beacon.dds",
	"redbeacon.dds",
	"lightbar.dds",
	"flare.dds",
	"brakeflare.dds",
	"aimflare.dds",
	"blinkflare.dds",
	"beaconflare.dds",
	"redbeaconflare.dds",
	"redflare.dds",
	"greenflare.dds",
	"brightredflare.dds",
	"brightblueflare.dds",
]

func _initialize() -> void:
	call_deferred("_run")

func _scan_dir_files(dir_path: String, out_map: Dictionary) -> void:
	var da := DirAccess.open(dir_path)
	if da == null:
		return
	da.list_dir_begin()
	var fn := da.get_next()
	while not fn.is_empty():
		if not da.current_is_dir():
			out_map[fn.to_lower()] = dir_path.path_join(fn)
		fn = da.get_next()
	da.list_dir_end()

func _run() -> void:
	DirAccess.make_dir_recursive_absolute(OUT_ROOT.path_join("textures"))
	DirAccess.make_dir_recursive_absolute(OUT_ROOT.path_join("meshes"))

	var src_tex_map: Dictionary = {}
	_scan_dir_files(UPSTREAM_RES.path_join("textures"), src_tex_map)
	_scan_dir_files(UPSTREAM_RES.path_join("managed_materials/texture"), src_tex_map)
	_scan_dir_files(UPSTREAM_RES.path_join("particles"), src_tex_map)

	var raw_mats: Dictionary = {}
	for rel_mf in MATERIAL_FILES:
		var full_mf := UPSTREAM_RES.path_join(rel_mf)
		if FileAccess.file_exists(full_mf):
			var txt := FileAccess.get_file_as_string(full_mf)
			ModImporter.parse_ogre_material_text(txt, raw_mats)
	ModImporter.resolve_material_inheritance(raw_mats, {})

	var tex_index: Dictionary = {}
	var conv_cache: Dictionary = {}
	var ensure_shared_tex := func(tname: String) -> String:
		var clean := tname.get_file().strip_edges()
		if clean.is_empty():
			return ""
		var low := clean.to_lower()
		var stem := clean.get_basename()
		var stem_low := stem.to_lower()
		if conv_cache.has(low):
			return str(conv_cache[low])
		var src_path := str(src_tex_map.get(low, ""))
		if src_path.is_empty():
			# Try matching by stem across extensions
			for ext in [".dds", ".png", ".jpg", ".tga"]:
				if src_tex_map.has(stem_low + ext):
					src_path = str(src_tex_map[stem_low + ext])
					break
		if src_path.is_empty() or not FileAccess.file_exists(src_path):
			return ""
		var bytes := FileAccess.get_file_as_bytes(src_path)
		var img := ModImporter._decode_image_bytes(bytes, src_path)
		if img == null or img.is_empty():
			return ""
		var out_rel := "textures/" + stem_low + ".png"
		var out_abs := OUT_ROOT.path_join(out_rel)
		if ModImporter._save_resized_png(img, out_abs, 1024):
			conv_cache[low] = out_rel
			tex_index[low] = out_rel
			tex_index[stem_low] = out_rel
			tex_index[stem_low + ".png"] = out_rel
			return out_rel
		return ""

	for extra_t in EXTRA_CORE_TEXTURES:
		ensure_shared_tex.call(extra_t)

	var mats_out: Dictionary = {}
	for mk in raw_mats.keys():
		var mi: Dictionary = raw_mats[mk]
		var tlist: Array = []
		for tx in mi.get("textures", []):
			var rp: String = ensure_shared_tex.call(str(tx))
			if not rp.is_empty():
				tlist.append(rp)
		var alist: Array = []
		for ax in mi.get("anim_textures", []):
			var rp: String = ensure_shared_tex.call(str(ax))
			if not rp.is_empty():
				alist.append(rp)
		var spec_p: String = ensure_shared_tex.call(str(mi.get("specular_tex", "")))
		var em_p: String = ensure_shared_tex.call(str(mi.get("emissive_tex", "")))
		var norm_p: String = ensure_shared_tex.call(str(mi.get("normal_tex", "")))
		var em := {
			"albedo": alist[0] if alist.size() >= 1 else (tlist[0] if tlist.size() >= 1 else ""),
			"double_sided": bool(mi.get("double_sided", false)),
		}
		if alist.size() >= 2:
			em["albedo_on"] = alist[1]
		if not spec_p.is_empty():
			em["specular"] = spec_p
		if not em_p.is_empty():
			em["emissive_tex"] = em_p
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
		mats_out[str(mk)] = em

	# Convert shared vehicle prop .mesh files using native C++ OgreMeshConverter
	var sim_node: Object = ClassDB.instantiate("RoRSimulationNode")
	var meshes_out: Dictionary = {}
	var mesh_ok := 0
	for mfn_raw in SHARED_MESHES:
		var mfn := str(mfn_raw)
		var src_m := UPSTREAM_RES.path_join("meshes").path_join(mfn)
		if not FileAccess.file_exists(src_m):
			continue
		var raw_m := FileAccess.get_file_as_bytes(src_m)
		var ror_bytes: PackedByteArray = sim_node.convert_ogre_mesh_bytes(raw_m, true)
		if not ror_bytes.is_empty():
			var stem := mfn.get_basename()
			var rel_m := "meshes/" + stem + ".rormesh"
			var out_fa := FileAccess.open(OUT_ROOT.path_join(rel_m), FileAccess.WRITE)
			if out_fa != null:
				out_fa.store_buffer(ror_bytes)
				out_fa.close()
				meshes_out[mfn.to_lower()] = rel_m
				mesh_ok += 1
	if sim_node != null:
		sim_node.free()

	var manifest := {
		"version": 1,
		"materials": mats_out,
		"textures": tex_index,
		"meshes": meshes_out,
	}
	var mfa := FileAccess.open(OUT_ROOT.path_join("ror_materials.json"), FileAccess.WRITE)
	mfa.store_string(JSON.stringify(manifest, "\t"))
	mfa.close()
	print("[ROR_SHARED] Built ", mats_out.size(), " materials, ", conv_cache.size(), " textures, ", mesh_ok, " meshes -> ", OUT_ROOT)
	quit(0)
