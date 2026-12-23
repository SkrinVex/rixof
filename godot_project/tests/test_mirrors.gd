extends SceneTree
## Mirrors of our own cars: the camera sits at the glass and looks backwards, upright, slightly outwards;
## the picture covers the whole glass and nothing is drawn while nobody sits in the cabin.
var main
var fails := 0

func _initialize() -> void: _run.call_deferred()

func check(ok: bool, what: String) -> void:
	print("  PASS: " if ok else "  FAIL: ", what)
	if not ok: fails += 1

func _run() -> void:
	main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(main)
	while not main._startup_ready: await process_frame
	main.boot_splash.skip_immediately()
	main.hardware_notice.skip_immediately()
	main._apply_graphics_preset(3)
	main._set_app_state(main.AppState.PLAYING)
	main.set_process(false)
	var sim = main.sim_node
	var cars := 0
	for i in main.VEHICLE_CATALOG.size():
		for j in main.VEHICLE_CATALOG[i].configs.size():
			var path := str(main.VEHICLE_CATALOG[i].configs[j].path)
			if not path.contains("/kurogane_"): continue
			cars += 1
			main.selected_vehicle_idx = i
			main.selected_config_idx = j
			main._load_initial_vehicle()
			sim.step_exact_substeps(300)
			main._update_all_vehicle_visuals()
			var d: Vector3 = sim.get_vehicle_direction()
			var up: Vector3 = sim.get_vehicle_up()
			var right := d.cross(up).normalized()
			var vcs: Array = sim.get_videocameras_for(0)
			var ok: bool = main._active_videocams.size() == (3 if path.contains("_f82") else 2)
			var note := ""
			for r in main._active_videocams:
				var vc: Dictionary = vcs[r.idx]
				var inner := str(r.mat_name).ends_with("inner")
				var side := -1.0 if str(r.mat_name).ends_with("left") else 1.0
				if vc.forward.dot(-d) < 0.95 or vc.up.dot(up) < 0.95 or (vc.forward.dot(right) * side < 0.05 and not inner):
					note += " looks %s up %s;" % [vc.forward, vc.up]
				if r.orig_mats.is_empty():
					note += " no glass;"
					continue
				var mi: MeshInstance3D = r.orig_mats[0].mi
				if (mi.global_transform * mi.get_aabb()).grow(0.08).has_point(vc.pos) == false:
					note += " camera is not at the glass;"
				var lo := Vector2.ONE * 9.0
				var hi := -lo
				for uv: Vector2 in mi.mesh.surface_get_arrays(0)[Mesh.ARRAY_TEX_UV]:
					lo = lo.min(uv)
					hi = hi.max(uv)
				if hi.x - lo.x < 0.6 or hi.y - lo.y < 0.6:
					note += " glass shows only %s of the picture;" % (hi - lo)
				if r.vp.render_target_update_mode != SubViewport.UPDATE_DISABLED:
					note += " drawn without need;"
			check(ok and note.is_empty(), path.get_file() + note)
	check(cars >= 10, "%d cars of our own looked at" % cars)
	print("test_mirrors: ", "PASS" if fails == 0 else "FAIL")
	quit(1 if fails else 0)
