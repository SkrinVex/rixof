extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. What the wheels throw up stays outside: the body stops it, mud lies only on what is open to
## the outside (core/BodyShell.h), parts that are not fitted cover nothing, and the shaders know where the cabin is.
var failures := 0
var main: Node
var sim: RoRSimulationNode


func _initialize() -> void:
	_run.call_deferred()


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func pick(car: String) -> Dictionary:
	for i in main.VEHICLE_CATALOG.size():
		for j in main.VEHICLE_CATALOG[i].configs.size():
			if str(main.VEHICLE_CATALOG[i].configs[j].path).ends_with("/%s.truck" % car):
				main.selected_vehicle_idx = i
				main.selected_config_idx = j
	main._load_initial_vehicle()
	main._update_all_vehicle_visuals()
	return main.vehicle_slots[sim.get_active_vehicle_index()]


## Share of the vertices of those parts whose front is shut in, from what the shader gets.
func shut(slot: Dictionary, stem: String) -> float:
	var n := 0
	var all := 0
	for mi: MeshInstance3D in slot.flex_instances:
		if not stem in str(mi.get_meta("mesh_stem", "")).to_lower() or not mi.visible or mi.mesh == null:
			continue
		var custom: Variant = mi.mesh.surface_get_arrays(0)[Mesh.ARRAY_CUSTOM0]
		if custom is PackedByteArray:
			for k in range(0, custom.size(), 4):
				n += int(custom[k] > 217)
				all += 1
	return float(n) / all if all > 0 else -1.0


func _run() -> void:
	main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(main)
	while not main._startup_ready:
		await process_frame
	main.boot_splash.skip_immediately()
	main.hardware_notice.skip_immediately()
	await main._load_selected_terrain()
	main.set_process(false)
	main.set_physics_process(false)
	sim = main.sim_node
	for car: Array in [["kurogane_e36_street", "carbody__primary", "interior_interior"], ["kurogane_k250_stock", "body_paint", ""], ["field_1", "", ""], ["sever107", "", ""]]:
		var slot := pick(car[0])
		var ai := sim.get_active_vehicle_index()
		var cabin := sim.get_cabin_for(ai)
		var back: Transform3D = cabin.to_car.affine_inverse()
		var eye := Vector3((cabin.lo.x + cabin.hi.x) * 0.5, cabin.hi.y - 0.35, 0.3)
		var reach := func(q: Vector3, n: Vector3) -> float: return sim.get_reach_for(ai, PackedVector3Array([back * q]), PackedVector3Array([back.basis * n]))[0]
		var mid := Vector3(eye.x, float(cabin.floor) + 0.55, 0.0)
		var open := 0.0
		for n: Vector3 in [Vector3.UP, Vector3.LEFT, Vector3.RIGHT, Vector3.FORWARD, Vector3.BACK, Vector3.DOWN]:
			open = maxf(open, reach.call(mid, n))
		check(open < 0.05, "%s: the cabin is shut in (%.2f)" % [car[0], open])
		check(reach.call(Vector3(eye.x, float(cabin.hi.y) + 0.4, 0.0), Vector3.UP) > 0.95, "%s: above the roof it is open" % car[0])
		# Water from below the floor, straight up at 5 m/s, and beside the car.
		var under := back * Vector3(eye.x, float(cabin.floor) - 0.12, 0.25)
		var beside := back * Vector3(eye.x, float(cabin.floor) - 0.12, float(cabin.hi.z) + 0.45)
		var up := back.basis.y * 5.0
		var lives := sim.stop_at_vehicles(PackedFloat32Array([0.0, under.x, under.y, under.z, up.x, up.y, up.z, 0.8, 0.45, -21.8, 0.0, beside.x, beside.y, beside.z, up.x, up.y, up.z, 0.8, 0.45, -21.8]))
		check(lives.size() == 2 and lives[0] < 0.09, "%s: the floor stops the water (after %.3f s)" % [car[0], lives[0]])
		check(lives[1] > 0.79, "%s: beside the car it flies on" % car[0])
		if car[1] != "":
			check(shut(slot, car[1]) >= 0.0 and shut(slot, car[1]) < 0.25, "%s: the paint is open to the outside (%.0f%% shut)" % [car[0], 100.0 * shut(slot, car[1])])
		if car[2] != "":
			check(shut(slot, car[2]) > 0.75, "%s: seats and floor are not (%.0f%% shut)" % [car[0], 100.0 * shut(slot, car[2])])
	# Silvia has several spoilers in one place: only the fitted one counts.
	var s13 := pick("kurogane_s13_street")
	var at := sim.get_active_vehicle_index()
	var custom: Dictionary = s13.custom.duplicate(true)
	for spec: Dictionary in main.car_parts._slots(s13):
		for part: Dictionary in spec.parts:
			if part.meshes.any(func(m: String) -> bool: return "spoiler_lip__primary" in m):
				custom["parts"] = custom.get("parts", {}).duplicate()
				custom.parts[spec.id] = part.id
	main._vehicle_visuals.apply_vehicle_custom_for(at, custom)
	main._update_all_vehicle_visuals()
	var fitted := shut(s13, "spoiler_lip__primary")
	sim.build_shell_for(at, PackedInt32Array())
	main._update_all_vehicle_visuals()
	var buried := shut(s13, "spoiler_lip__primary")
	check(fitted >= 0.0 and fitted < buried - 0.05, "a fitted spoiler is not covered by the ones that are not (%.0f%% shut instead of %.0f%%)" % [100.0 * fitted, 100.0 * buried])
	main._dirt.survey(at, s13)
	main._update_all_vehicle_visuals()
	var again := shut(s13, "spoiler_lip__primary")
	check(absf(again - fitted) < 0.03, "and again when the parts are changed (%.1f%%, %.1f%%)" % [100.0 * again, 100.0 * fitted])
	# The shaders of all that flies about have the cabin; a wheel in water throws pieces that end at the body.
	for mat: ShaderMaterial in [main.tire_effects.spray.material_override, main.tire_effects._particle_insts[0].material_override, main.tire_effects._clod_inst.material_override]:
		check("viewed_cabin.gdshaderinc" in mat.shader.code, "%s keeps out of the cabin" % mat.shader.resource_path.get_file())
	var spray: WaterSpray = main.tire_effects.spray
	spray.set_quality(3)
	var cabin := sim.get_cabin_for(at)
	var to_world: Transform3D = cabin.to_car.affine_inverse()
	spray.flush(sim)
	for k in 40:
		spray.add(WaterSpray.DROPS, to_world * Vector3(0.2, float(cabin.floor) - 0.1, 0.4 - 0.02 * k), Vector3(0.0, 4.0, 0.0), 0.7, 0.1, 0.4, Color.WHITE)
		spray.add(WaterSpray.MIST, to_world * Vector3(0.2, float(cabin.floor) - 0.1, 0.4 - 0.02 * k), Vector3(0.0, 1.0, 0.0), 0.7, 0.1, 0.4, Color.WHITE)
	var got := spray.flush(sim)
	var longest := 0.0
	var mist := 1.0
	for i in range(0, got.size(), WaterSpray.SIZE):
		if int(got[i + 10]) == WaterSpray.DROPS:
			longest = maxf(longest, got[i + 7])
		else:
			mist = minf(mist, got[i + 7])
	check(got.size() == 80 * WaterSpray.SIZE and longest < 0.12 and is_equal_approx(mist, 0.7), "drops end at the floor (%.3f s), mist drifts on" % longest)
	print("Dry cabin failures ", failures)
	quit(1 if failures > 0 else 0)
