extends SceneTree

# Map import regression suite: multi-page .otc stitching, page placement/orientation, per-page splat
# layers, coordinate shift of objects, procedural + legacy roads, trees and asset packs.
# Run: godot4 --headless --path godot_project -s tests/test_map_import.gd

const ModImporterScript := preload("res://scripts/ModImporter.gd")

var passed: int = 0
var failed: int = 0

func check(cond: bool, msg: String) -> void:
	if cond:
		passed += 1
		print("  [PASS] ", msg)
	else:
		failed += 1
		printerr("  [FAIL] ", msg)

func _initialize() -> void:
	call_deferred("_run_all")

const PAGE_N := 33
const S := 200.0
const WY := 100.0
# Base height per page (x, z); each page also rises by 100 units per raw row so orientation is testable.
const PAGE_BASE := {"0_0": 10000, "1_0": 20000, "0_1": 30000, "1_1": 40000}

func _raw_page(px: int, pz: int) -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(PAGE_N * PAGE_N * 2)
	var base: int = PAGE_BASE["%d_%d" % [px, pz]]
	for r in range(PAGE_N):
		for c in range(PAGE_N):
			b.encode_u16((r * PAGE_N + c) * 2, base + r * 100)
	return b

func _png(color: Color, sz: int = 8) -> PackedByteArray:
	var img := Image.create(sz, sz, false, Image.FORMAT_RGBA8)
	img.fill(color)
	return img.save_png_to_buffer()

func _tree_rormesh() -> PackedByteArray:
	var v := PackedVector3Array([Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(0, 3, 0)])
	var n := PackedVector3Array([Vector3.BACK, Vector3.BACK, Vector3.BACK])
	var uv := PackedVector2Array([Vector2.ZERO, Vector2.RIGHT, Vector2.UP])
	return ModImporterScript._pack_rormesh_v1("tree_mat", v, n, uv, PackedInt32Array([0, 1, 2]))

func _write_zip(path: String, files: Dictionary) -> void:
	var zp := ZIPPacker.new()
	zp.open(path)
	for k in files.keys():
		zp.start_file(str(k))
		var d = files[k]
		zp.write_file(d if d is PackedByteArray else str(d).to_utf8_buffer())
		zp.close_file()
	zp.close()

func _h_at(hm: PackedByteArray, w: int, h: int, lx: float, lz: float, wx: float, wz: float) -> float:
	var ix := clampi(int(round(lx / wx * float(w - 1))), 0, w - 1)
	var iz := clampi(int(round(lz / wz * float(h - 1))), 0, h - 1)
	return float(hm.decode_u16((iz * w + ix) * 2))

func _run_all() -> void:
	print("=== Rixof Map Import Suite ===")
	var tmp := "user://test_map_import"
	DirAccess.make_dir_recursive_absolute(tmp)

	# --- asset pack providing the tree mesh and the rock texture ---
	var ap_zip := tmp.path_join("testpack.assetpack.zip")
	_write_zip(ap_zip, {
		"testpack.assetpack": "assetpack_name Test pack\n",
		"tree.rormesh": _tree_rormesh(),
		"rock.png": _png(Color(0.5, 0.5, 0.5)),
	})
	var imp = ModImporterScript.new()
	var ap_res: Dictionary = imp.import_zip(ProjectSettings.globalize_path(ap_zip), null)
	check(bool(ap_res.get("ok", false)) and str(ap_res.get("category", "")) == "assetpack", "Asset pack archive is recognised and installed")

	# --- 2x2-page map ---
	var files := {
		"multi.terrn2": "[General]\nName = Multi Page Test\nGeometryConfig = multi.otc\nStartPosition = 100, 60, -100\n\n[Objects]\nmulti.tobj=\n\n[Scripts]\nmulti.as=\n\n[AssetPacks]\ntestpack.assetpack=\n",
		"multi.otc": "WorldSizeX=%d\nWorldSizeZ=%d\nWorldSizeY=%d\nPageSize=%d\nPagesX=1\nPagesZ=1\n" % [int(S), int(S), int(WY), PAGE_N],
		"base.png": _png(Color(0.2, 0.6, 0.2)),
		"blend.png": _png(Color(1, 0, 0)),
		"dens.png": _png(Color(1, 1, 1)),
		"multi.tobj": "\n".join(PackedStringArray([
			"trees 0, 360, 1, 1, 2, 60, 200, tree.rormesh none dens.png 50",
			"begin_procedural_roads",
			"smoothing_num_splits 2",
			"100, 60, -150, 0, 0, 0, 10, 1.4, 0.2, flat",
			"100, 60, -100, 0, 0, 0, 10, 1.4, 0.2, flat",
			"100, 60, -50, 0, 0, 0, 10, 1.4, 0.2, flat",
			"end_procedural_roads",
			"50, 60, 50, 0, 0, 0, road",
			"60, 60, 50, 0, 0, 0, road",
			"end",
		])),
	}
	for px in range(2):
		for pz in range(2):
			files["hm_%d_%d.raw" % [px, pz]] = _raw_page(px, pz)
			var page := "hm_%d_%d.raw\n1\n10, base.png, base.png\n" % [px, pz]
			if px == 1 and pz == 1:
				page = "hm_1_1.raw\n2\n10, base.png, base.png\n5, rock.png, rock.png, blend.png, R, 1.0\n"
			files["multi-page-%d-%d.otc" % [px, pz]] = page
	var map_zip := tmp.path_join("multi_page_test.zip")
	_write_zip(map_zip, files)
	var res: Dictionary = imp.import_zip(ProjectSettings.globalize_path(map_zip), null)
	check(bool(res.get("ok", false)), "Multi-page map imports (%s)" % str(res.get("error", "ok")))
	check((res.get("missing_assetpacks", ["x"]) as Array).is_empty(), "Referenced asset pack was found")
	var mdir := str(res.get("dir", ""))
	var man: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(mdir.path_join("terrain.json"))) if not mdir.is_empty() else {}
	check(not man.is_empty(), "terrain.json written")

	var ws: Array = man.get("world_size", [])
	check(ws.size() == 3 and is_equal_approx(float(ws[0]), 2.0 * S) and is_equal_approx(float(ws[2]), 2.0 * S), "Stitched world size covers all 4 pages (%s)" % str(ws))
	var hs: Array = man.get("heightmap_size", [])
	check(hs.size() == 2 and int(hs[0]) == 2 * (PAGE_N - 1) + 1 and int(hs[1]) == 2 * (PAGE_N - 1) + 1, "Stitched heightmap grid is 65x65 (%s)" % str(hs))
	var sp: Array = man.get("start_pos", [])
	check(sp.size() == 3 and is_equal_approx(float(sp[0]), 100.0) and is_equal_approx(float(sp[2]), 100.0), "Start position shifted with the terrain (%s)" % str(sp))
	var mb: Array = man.get("map_bounds", [])
	check(mb.size() == 4 and is_equal_approx(float(mb[1]), S) and is_equal_approx(float(mb[3]), 2.0 * S), "Original map bounds recorded for density maps (%s)" % str(mb))

	# Page placement: Ogre slot (x, z) sits at +x*S, -z*S; after the shift page z=1 is the low-Z half.
	var hm := FileAccess.get_file_as_bytes(mdir.path_join("heightmap.r16"))
	var gw := int(hs[0]) if hs.size() == 2 else 0
	var gh := int(hs[1]) if hs.size() == 2 else 0
	var ww := float(ws[0]) if ws.size() == 3 else 1.0
	var wz := float(ws[2]) if ws.size() == 3 else 1.0
	var mid := 16.0 * 100.0  # row 16 of a page
	check(absf(_h_at(hm, gw, gh, 100, 100, ww, wz) - (30000.0 + mid)) < 150.0, "Page 0-1 lands at low X / low Z")
	check(absf(_h_at(hm, gw, gh, 300, 100, ww, wz) - (40000.0 + mid)) < 150.0, "Page 1-1 lands at high X / low Z")
	check(absf(_h_at(hm, gw, gh, 100, 300, ww, wz) - (10000.0 + mid)) < 150.0, "Page 0-0 lands at low X / high Z")
	check(absf(_h_at(hm, gw, gh, 300, 300, ww, wz) - (20000.0 + mid)) < 150.0, "Page 1-0 lands at high X / high Z")
	check(_h_at(hm, gw, gh, 100, 210, ww, wz) < _h_at(hm, gw, gh, 100, 390, ww, wz), "Raw row 0 is the page's minimum Z")

	# Splat: page 1-1 has a rock layer; its mask quadrant must be set and the others empty.
	var splat: Dictionary = man.get("terrain_splat", {})
	var layers: Array = splat.get("layers", [])
	check(layers.size() == 2, "Layer union across pages has base + rock (%d)" % layers.size())
	var mimg := Image.load_from_file(mdir.path_join("textures").path_join(str(splat.get("mask_0", "")))) if not str(splat.get("mask_0", "")).is_empty() else null
	if mimg != null:
		var mw := mimg.get_width()
		var mh := mimg.get_height()
		check(mimg.get_pixel(mw * 3 / 4, mh / 4).r > 0.9, "Rock blend painted on page 1-1 quadrant")
		check(mimg.get_pixel(mw / 4, mh * 3 / 4).r < 0.05 and mimg.get_pixel(mw * 3 / 4, mh * 3 / 4).r < 0.05, "Other pages have no rock blend")
	else:
		check(false, "mask_0 written")

	# Objects: roads and trees.
	var objs: Array = man.get("objects", [])
	var roads := 0
	var road_cols_ok := true
	var trees: Array = []
	for o in objs:
		var od: Dictionary = o
		var nm := str(od.get("name", ""))
		if nm.begins_with("ProceduralRoad_"):
			roads += 1
			for c in od.get("collision_meshes", []):
				road_cols_ok = road_cols_ok and FileAccess.file_exists(mdir.path_join("meshes").path_join(str((c as Dictionary).get("file", ""))))
		elif nm.begins_with("TreePaged_"):
			trees.append(od)
	check(roads == 2, "Procedural road block and legacy 'road' strip both produce meshes (%d)" % roads)
	check(road_cols_ok, "Road collision meshes are written per ground model")
	var rbytes := FileAccess.get_file_as_bytes(mdir.path_join("meshes/proc_road_0.rormesh"))
	var road_ok := rbytes.size() > 20
	if road_ok:
		var ml := rbytes.decode_u32(8)
		var vc := rbytes.decode_u32(12 + ml)
		var minz := 1e9
		var maxz := -1e9
		for vi in range(vc):
			var z := rbytes.decode_float(12 + ml + 8 + vi * 32 + 8)
			minz = minf(minz, z)
			maxz = maxf(maxz, z)
		road_ok = absf(minz - 50.0) < 8.0 and absf(maxz - 150.0) < 8.0
		check(vc > 3 * 8 * 3, "Smoothing adds intermediate road blocks (%d verts)" % vc)
	check(road_ok, "Road geometry is shifted into stitched terrain space")
	check(trees.size() == 16, "Grid trees: one per 50 m cell over the original 200x200 m (%d)" % trees.size())
	var trees_in := true
	for t in trees:
		var p: Array = (t as Dictionary)["pos"]
		trees_in = trees_in and float(p[2]) >= S and float(p[2]) <= 2.0 * S and float(p[0]) >= 0.0 and float(p[0]) <= S
	check(trees_in, "Trees stay inside the original map rectangle after the shift")
	check((man.get("scripts", []) as Array).size() == 1, "Map scripts are listed for the in-game notice")

	# Chunk builder: non-square stitched grids give proportionally more chunks along the long axis.
	var sim = ClassDB.instantiate("RoRSimulationNode")
	if sim != null:
		root.add_child(sim)
		var raw := PackedByteArray()
		raw.resize(513 * 257 * 2)
		sim.load_custom_terrain_r16(400.0, 50.0, 200.0, Vector3(10, 5, 10), -9.81, 513, 257, raw)
		var chunks: Array = sim.build_terrain_chunks(8)
		check(chunks.size() == 16 * 8, "Non-square terrain: 16x8 chunks (%d)" % chunks.size())
		var maxx := 0.0
		for c in chunks:
			maxx = maxf(maxx, ((c as Dictionary)["position"] as Vector3).x)
		check(absf(maxx - 387.5) < 0.01, "Chunks span the full long axis (%.2f)" % maxx)
		sim.queue_free()
	else:
		check(false, "RoRSimulationNode available")

	# Clean up everything this suite installed.
	if not str(res.get("id", "")).is_empty():
		ModImporterScript.delete_installed_mod(str(res["id"]))
	DirAccess.remove_absolute(ModImporterScript.MODS_ASSETPACKS_DIR.path_join("testpack.assetpack.zip"))
	ModImporterScript._remove_dir_recursive(tmp)

	print("RESULT: %d PASSED, %d FAILED" % [passed, failed])
	quit(1 if failed > 0 else 0)
