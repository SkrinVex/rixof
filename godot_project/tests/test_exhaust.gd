extends SceneTree
## RIXOF_TEST_PROFILE=1 XDG_DATA_HOME=$(mktemp -d) godot4 --headless --path godot_project -s tests/test_exhaust.gd
## Compare the source with the visible end of the pipe, not just the coordinates in the truck file.

var game: Main
var sim: RoRSimulationNode
var fx: Node3D
var failures := 0

func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func load_car(file: String) -> bool:
	for i in game.VEHICLE_CATALOG.size():
		var configs: Array = game.VEHICLE_CATALOG[i].configs
		for j in configs.size():
			if not str(configs[j].path).ends_with("/" + file):
				continue
			game.selected_vehicle_idx = i
			game.selected_config_idx = j
			game._load_initial_vehicle()
			sim.set_paused(false)
			sim.set_ignition_contact(true)
			sim.set_engine_running(true)
			sim.step_exact_substeps(1000)
			fx.clear_all()
			return true
	check(false, "Missing " + file)
	return false


# The dark insert inside the end of vt_frame is a pair of 12-sided rings.
# Locate these vertices using the frame rails independently of the exhaust data.
func pipe_center() -> Vector3:
	var n: PackedVector3Array = sim.get_suspension_live_for(0, PackedInt32Array([66, 70, 71]), PackedInt32Array()).pos
	var axis := (n[1] - n[0]).normalized()
	var side := (n[2] - n[1]).normalized()
	var near := n[1] + axis * 0.18 - side * 0.275 - side.cross(axis).normalized() * 0.077
	for mi: MeshInstance3D in game.vehicle_slots[0].flex_instances:
		if mi.get_meta("mesh_stem", "") != "vt_frame":
			continue
		var center := Vector3.ZERO
		var count := 0
		for q: Vector3 in mi.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]:
			var p := mi.global_transform * q
			if p.distance_squared_to(near) < 0.05 * 0.05:
				center += p - near
				count += 1
		if count == 48:
			return near + center / count
	return Vector3.INF


func check_van(file: String) -> void:
	if not load_car(file):
		return
	sim.set_parking_brake(false)
	sim.set_brake(0)
	sim.set_throttle(0)
	for speed in [0, 29, 72]:
		if speed > 0:
			sim.set_throttle(1)
		for i in 550:
			if sim.get_speed_kmh() >= speed:
				break
			sim.step_exact_substeps(34)
		var worst := 0.0
		var attached := true
		for frame in 8:
			sim.step_exact_substeps(34)
			game._update_all_vehicle_visuals()
			fx.update_effects(sim, 0.017)
			var pipes := sim.get_exhaust_emitters_for(0)
			if pipes.size() != 1:
				check(false, file + " one running engine and one outlet")
				return
			var em: Dictionary = pipes[0]
			worst = maxf(worst, pipe_center().distance_to(em.pos))
			var batch: MultiMesh = fx._particles[0]
			var start := batch.visible_instance_count - 3
			attached = attached and start >= 0 and start == fx.get_active_exhaust_count()
			# The dummy renderer stores counts, but returns an identity matrix for every instance.
			if DisplayServer.get_name() != "headless" and start >= 0:
				attached = attached and batch.get_instance_transform(start).origin.distance_to(em.pos) < 0.025
			if speed > 0:
				attached = attached and em.velocity.dot(sim.get_vehicle_direction()) > speed / 3.6 - 1.5
		print("INFO ", file, " speed ", sim.get_speed_kmh(), " outlet error ", worst)
		check(absf(sim.get_speed_kmh() - speed) < 7 and worst < 0.035, "%s at %d km/h follows the rendered pipe" % [file, speed])
		check(attached, "%s at %d km/h keeps flow between puffs" % [file, speed])


func check_faults(quality: int) -> void:
	if not load_car("field_1.truck"):
		return
	game._apply_graphics_preset(quality)
	var oil := sim.get_oil_level()
	check(sim.trigger_vehicle_fault("oil_burn"), "Oil burning enabled")
	for f in 100:
		sim.step_exact_substeps(34)
		fx.update_effects(sim, 0.017)
	var blue := 0
	var pale := 0
	for p in fx._puffs:
		if p.get("is_exhaust", false):
			var c: Color = p.col
			if c.b > c.g + 0.10 and c.g > c.r + 0.045:
				blue += 1
			else:
				pale += 1
	check(sim.get_oil_level() < oil and blue >= 6 and pale == 0, "Oil consumed and blue-grey smoke at idle, preset %d" % quality)
	check(sim.trigger_vehicle_fault("head_gasket"), "Head gasket fault enabled")
	fx.clear_all()
	for f in 20:
		sim.step_exact_substeps(34)
		fx.update_effects(sim, 0.017)
	check(fx.get_active_exhaust_count() > 0 and fx._puffs.any(func(p): return p.get("is_exhaust", false) and p.col.r > 0.90), "Coolant makes white steam")
	sim.trigger_vehicle_fault("repair_all")
	sim.step_exact_substeps(34)
	var em: Dictionary = sim.get_exhaust_emitters_for(0)[0]
	check(em.oil_burn == 0 and em.head_gasket == 0, "Repair clears both faults")
	fx.set_smoke_quality(0)
	fx.update_effects(sim, 0.017)
	check(fx.get_active_exhaust_count() == 0 and fx._particles[0].visible_instance_count == 0, "Smoke off also hides the tip")
	fx.set_smoke_quality(2)


func _run() -> void:
	if OS.get_environment("RIXOF_TEST_PROFILE") != "1" or FileAccess.file_exists(Main.SETTINGS_CFG_PATH):
		quit(1)
		return
	game = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	while not game._startup_ready:
		await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	game._set_app_state(Main.AppState.PLAYING)
	game.set_process(false)
	sim = game.sim_node
	fx = game.tire_effects
	game._apply_graphics_preset(2)
	sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0.2, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	sim.set_terrain_ground_map(2, 2, PackedByteArray([0, 0, 0, 0]), PackedStringArray(["asphalt"]))
	for file in ["field_1.truck", "field_2.truck", "field_3.truck"]:
		check_van(file)
	for q in [2, 3]:
		check_faults(q)
	for variant in ["street", "drift", "clubsport"]:
		if load_car("kurogane_f82_" + variant + ".truck"):
			check(sim.get_exhaust_emitters_for(0).size() == 4, "F82 %s has exactly four outlets" % variant)
	if load_car("mtz80.truck"):
		sim.set_throttle(1.0)
		sim.step_exact_substeps(400)
		fx.update_effects(sim, 0.1)
		check(fx._puffs.any(func(p): return p.get("is_exhaust", false) and p.col.r < 0.15 and p.col.b < 0.15), "Kolos 80 black soot")
		sim.set_engine_running(false)
		sim.set_ignition_contact(false)
		sim.step_exact_substeps(800)
		check(sim.get_exhaust_emitters_for(0).is_empty(), "No emissions with the engine off")
	print("EXHAUST failures=", failures)
	quit(1 if failures else 0)
