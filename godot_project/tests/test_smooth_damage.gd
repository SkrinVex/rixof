extends SceneTree
## Cars with a crash structure (;rixof_smooth_body): they stand and drive undamaged, the hood and the boot open,
## a frontal crash folds the nose, leaves the cabin alone and does not throw the car back, no triangle of the body tears, repair brings it all back.
var main
var sim
var fails := 0
const CABIN := [4, 5, 8, 9, 24, 25, 28, 29]      # floor and belt line of the common skeleton
const CABIN_FURGON := [12, 13, 14, 15, 16, 17, 20, 21, 22, 23]                # behind the front doors
const CABIN_K250 := [8, 9, 20, 21, 36, 37, 38, 39, 49, 50, 51, 52]

func _initialize() -> void: _run.call_deferred()

func check(ok: bool, what: String) -> void:
	print("  PASS: " if ok else "  FAIL: ", what)
	if not ok: fails += 1

func nodes() -> PackedVector3Array: return PackedVector3Array(sim.get_grabbable_nodes_for(0))

## The largest change of a distance between the given nodes, m.
func change(a: PackedVector3Array, b: PackedVector3Array, ids: Array) -> float:
	var worst := 0.0
	for i: int in ids:
		for j: int in ids:
			worst = maxf(worst, absf(a[i].distance_to(a[j]) - b[i].distance_to(b[j])))
	return worst

func hold(key: int, substeps: int) -> void:
	for i in substeps / 40:
		sim.set_command_key(key, 1.0)
		sim.step_exact_substeps(40)
	sim.set_command_key(key, 0.0)
	sim.step_exact_substeps(1000)

func body() -> Array:
	for mi in main.vehicle_slots[sim.get_active_vehicle_index()].flex_instances:
		if is_instance_valid(mi) and mi.mesh != null and (str(mi.name).contains("svcarbody") or str(mi.name).contains("_carbody_primary") or str(mi.name).contains("_carbody__primary") or str(mi.name).contains("k250_body_paint") or str(mi.name).contains("vt_body") or str(mi.name).contains("mtz_body") or str(mi.name).contains("n9_body__primary") or str(mi.name).contains("t10_body__primary")): return mi.mesh.surface_get_arrays(0)
	return []

## Vertices of the lamps and the glass: they may move, but not change their shape.
func hard() -> Dictionary:
	var out := {}
	for mi in main.vehicle_slots[sim.get_active_vehicle_index()].flex_instances:
		if not is_instance_valid(mi) or mi.mesh == null: continue
		for word: String in ["mtz_lamps", "mtz_glass", "svhead", "svtail", "svwindows", "lampcovers", "taillight_lens", "windows", "cab_glass", "headlight_lens", "vt_buckets", "lamp_glass", "headlight_reflector",
				"n9_body__headlight", "n9_body__tail", "n9_windshield", "t10_body__headlight", "t10_body__brake", "t10_windshield", "t10_body_glass"]:
			if str(mi.name).contains(word): out[str(mi.name)] = mi.mesh.surface_get_arrays(0)
	return out

func stretched(a: Dictionary, b: Dictionary) -> float:
	var worst := 0.0
	for k: String in a:
		if not b.has(k): continue
		var p: PackedVector3Array = a[k][Mesh.ARRAY_VERTEX]
		var q: PackedVector3Array = b[k][Mesh.ARRAY_VERTEX]
		var idx: PackedInt32Array = a[k][Mesh.ARRAY_INDEX]
		for i in range(0, idx.size() - 1, 3):
			worst = maxf(worst, absf(p[idx[i]].distance_to(p[idx[i + 1]]) - q[idx[i]].distance_to(q[idx[i + 1]])))
	return worst

func _run() -> void:
	var only := " ".join(OS.get_cmdline_user_args())          # -- k250 : only the files with this in their names
	main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(main)
	while not main._startup_ready: await process_frame
	main.boot_splash.skip_immediately()
	main.hardware_notice.skip_immediately()
	main._set_app_state(main.AppState.PLAYING)
	main.set_process(false)
	main.set_physics_process(false)
	sim = main.sim_node
	var cars := 0
	var completed := 0
	for i in main.VEHICLE_CATALOG.size():
		for j in main.VEHICLE_CATALOG[i].configs.size():
			var path := str(main.VEHICLE_CATALOG[i].configs[j].path)
			if not FileAccess.get_file_as_string(path).contains(";rixof_smooth_body") or (only != "" and not path.contains(only)): continue
			# licensed meshes are not in the public repository
			if path.contains("k250") and not FileAccess.file_exists("res://assets/vehicles/kurogane_k250/meshes/kurogane_k250_body_paint.rormesh"): continue
			cars += 1
			main.selected_vehicle_idx = i
			main.selected_config_idx = j
			await main._load_selected_terrain()                 # the walls of the car before are gone
			if await car(path.get_file()):
				completed += 1
	check(cars > 0 and completed == cars, "completed %d of %d vehicles with a crash structure" % [completed, cars])
	print("SMOOTH DAMAGE: %d cars, %d failures" % [cars, fails])
	quit(1 if fails else 0)

func car(title: String) -> bool:
	main._load_initial_vehicle()
	sim.step_exact_substeps(3000)
	main._update_all_vehicle_visuals()
	await process_frame
	var rest := nodes()
	var skin := body()
	var panes := hard()
	check(sim.get_broken_beam_count() == 0, "%s stands, %.0f kg, deformed %d" % [title, sim.get_total_mass_kg(), sim.get_deformed_beam_count()])
	var parts := [["hood", 94, 24, 1, 2], ["boot", 114, 32, 3, 4]]
	if title.begins_with("kurogane"):
		parts = [["hood", 99, 20, 1, 2], ["left door", 104, 18, 3, 4], ["right door", 109, 19, 5, 6], ["hatch", 114, 12, 7, 8]]          # against the foot of its strut
	if title.begins_with("vlt_"):
		parts = [["hood", 99, 20, 1, 2], ["left door", 104, 18, 3, 4], ["right door", 109, 19, 5, 6], ["boot", 114, 12, 7, 8],
			["left rear door", 131, 30, 9, 10], ["right rear door", 135, 31, 11, 12]]
	var cabin := CABIN
	if title.begins_with("kurogane_k250"):
		cabin = CABIN_K250
		parts = [["hood", 108, 28, 1, 2], ["left door", 115, 20, 3, 4], ["right door", 121, 21, 5, 6], ["tailgate", 127, 42, 7, 8]]
	var nose := [0, 4]                                      # their distance is the length of the nose
	var tractor := title == "mtz80.truck"
	if tractor:
		cabin = [19, 20, 21, 22, 23, 24, 25, 26]
		nose = [3, 7]
		parts = [["left door", 54, 52, 11, 12], ["right door", 59, 57, 13, 14]]
	if title.begins_with("field_"):
		cabin = CABIN_FURGON
		nose = [97, 12]
		parts = [["left door", 105, 12, 1, 2], ["right door", 110, 13, 3, 4], ["cargo door", 115, 25, 5, 6], ["left rear door", 120, 37, 7, 8], ["right rear door", 125, 36, 9, 10]]
	for c: Array in parts:
		var before := rest[c[1]].distance_to(rest[c[2]])
		var open := 0.0
		var key := 0
		for k: int in [c[3], c[4]]:                        # which key opens depends on the car
			hold(k, 8000)
			var n := nodes()
			if absf(n[c[1]].distance_to(n[c[2]]) - before) > open:
				open = absf(n[c[1]].distance_to(n[c[2]]) - before)
				key = k
			if key == k and open > 0.1: break
		hold(c[4] if key == c[3] else c[3], 9000)
		var shut := nodes()
		var left := absf(shut[c[1]].distance_to(shut[c[2]]) - before)
		check(open > 0.1 and left < 0.03, "%s: the %s opens by %.2f m and shuts to %.3f m" % [title, c[0], open, left])
	check(sim.get_broken_beam_count() == 0, "%s: nothing broke while opening" % title)
	# the same by hand, one press: a door stays open by itself and bends nothing (one hidden brace of a lid may settle)
	for c: Array in parts:
		main._load_initial_vehicle()
		sim.step_exact_substeps(4000)
		var bent: int = sim.get_deformed_beam_count()
		var was: float = nodes()[c[1]].distance_to(nodes()[c[2]])
		sim.toggle_command_pair(c[3], c[4])
		sim.step_exact_substeps(8000)
		var wide := absf(nodes()[c[1]].distance_to(nodes()[c[2]]) - was)
		check(wide > 0.3 and sim.get_deformed_beam_count() - bent <= 1, "%s: the %s stays open by %.2f m, %d beams bent" % [title, c[0], wide, sim.get_deformed_beam_count() - bent])
		# through the lite physics and back (the hoods, tailgates and doors of the other cars never stood that)
		if not title.begins_with("field_"): continue
		bent = sim.get_deformed_beam_count()
		for i in 60: sim.step_simulation(1.0 / 60)
		var still := absf(nodes()[c[1]].distance_to(nodes()[c[2]]) - was)
		check(absf(still - wide) < 0.1 and sim.get_deformed_beam_count() - bent <= 1 and sim.get_broken_beam_count() == 0, "%s: the %s is open after the lite physics too, %.2f m, %d beams bent, %d broken" % [title, c[0], still, sim.get_deformed_beam_count() - bent, sim.get_broken_beam_count()])

	# drive, then into a wall
	main._load_initial_vehicle()
	sim.step_exact_substeps(2000)
	rest = nodes()
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	sim.set_gearbox_mode(0)
	sim.set_throttle(1.0)
	var t := 0
	# Use a working speed for the tractor. Its front tyres
	# project beyond the grille, so they hit the wall before the hood.
	var target := 25 if tractor else 50
	while absf(sim.get_speed_kmh()) < target and t < 900:
		sim.step_exact_substeps(40)
		t += 1
	check(t < 900 and change(rest, nodes(), cabin) < 0.02 and sim.get_broken_beam_count() == 0, "%s drives: %d km/h in %.1f s" % [title, target, t * 0.02])
	var d: Vector3 = sim.get_vehicle_direction()
	var at: Vector3 = sim.get_vehicle_position() + d * 4.0
	at.y = sim.get_terrain_height_at(at.x, at.z)
	sim.add_terrain_collision_box(at, Vector3(0, rad_to_deg(atan2(d.x, d.z)), 0), Vector3(-3, -1, 0), Vector3(3, 2, 1), Vector3.ZERO, false, false, Vector3.ONE, "concrete")
	sim.set_throttle(0.0)
	var off := 0.0                                        # speed away from the wall, km/h
	var was: Vector3 = sim.get_vehicle_position()
	for i in 75:
		sim.step_exact_substeps(40)
		var pos: Vector3 = sim.get_vehicle_position()
		off = maxf(off, -(pos - was).dot(d) / 0.02 * 3.6)
		was = pos
	check(off < 11.0, "%s: comes off the wall at %.1f km/h" % [title, off])
	main._update_all_vehicle_visuals()
	await process_frame
	var hit := nodes()
	var crush := rest[nose[0]].distance_to(rest[nose[1]]) - hit[nose[0]].distance_to(hit[nose[1]])
	if tractor:
		var speed_after: float = absf(sim.get_vehicle_velocity().dot(d)) * 3.6
		check(speed_after < 11.0 and absf(crush) < 0.1, "%s: front wheels arrest the impact, %.1f km/h, hood change %.3f m" % [title, speed_after, crush])
	else:
		check(crush > 0.1 and crush < 0.7, "%s: the nose gave way by %.2f m" % [title, crush])
	check(change(rest, hit, cabin) < 0.05, "%s: the cabin changed by %.3f m" % [title, change(rest, hit, cabin)])
	var now := body()
	check(now[Mesh.ARRAY_INDEX].size() == skin[Mesh.ARRAY_INDEX].size(), "%s: no triangle of the body is torn" % title)
	var bent := stretched(panes, hard())
	check(panes.size() > 0 and bent < 0.002, "%s: %d lamps and panes keep their shape within %.4f m" % [title, panes.size(), bent])
	sim.reset_vehicle()
	sim.step_exact_substeps(3000)
	main._update_all_vehicle_visuals()
	await process_frame
	var all := range(48)
	check(sim.get_broken_beam_count() == 0 and change(rest, nodes(), all) < 0.03, "%s: repaired, the body is back within %.3f m" % [title, change(rest, nodes(), all)])
	return true
