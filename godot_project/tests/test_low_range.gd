extends SceneTree
# Low range of the official Furgon, Kolos 80 and ZIL-130: what is driven, what the menus and the gauges say, and that it pulls.
var failures := 0
var main: Node
var sim: RoRSimulationNode

func check(ok: bool, what: String) -> void:
	print(("[PASS] " if ok else "[FAIL] ") + what)
	failures += 0 if ok else 1

func _initialize() -> void:
	_run.call_deferred()

func take(file: String) -> Dictionary:
	for i in main.VEHICLE_CATALOG.size():
		for j in main.VEHICLE_CATALOG[i].configs.size():
			if str(main.VEHICLE_CATALOG[i].configs[j].path).ends_with("/" + file):
				main.selected_vehicle_idx = i
				main.selected_config_idx = j
				main._load_initial_vehicle()
				sim.teleport_active_vehicle(Vector3(2048, 0.6, 2048), 0.0, true)
				sim.set_paused(false)
				sim.set_gearbox_mode(0)
				sim.set_ignition_contact(true)
				sim.set_engine_running(true)
				sim.set_parking_brake(false)
				sim.step_exact_substeps(2000)
				main.radial_menu.set_drivetrain_state(sim.get_drivetrain_state())
				return main.VEHICLE_CATALOG[i].configs[j]
	return {}

func item(id: String) -> Dictionary:
	for it: Dictionary in main.radial_menu.drivetrain_items:
		if it.id == id: return it
	return {}

func speed_after(secs: float) -> float:
	sim.set_throttle(1.0)
	sim.step_exact_substeps(int(secs * 2000.0))
	sim.set_throttle(0.0)
	return sim.get_speed_kmh()

func _run() -> void:
	main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(main)
	while not main._startup_ready:
		await process_frame
	main.boot_splash.skip_immediately()
	main.hardware_notice.skip_immediately()
	main.traffic.enabled = false
	main._set_app_state(main.AppState.PLAYING)
	sim = main.sim_node
	sim.sync_step()
	sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	main.set_process(false)
	main.set_physics_process(false)

	for file: String in ["field_1.truck", "field_2.truck", "field_3.truck"]:
		var card := take(file)
		if card.is_empty():
			print("Optional official pack unavailable.")
			quit(0)
			return
		var st: Dictionary = sim.get_drivetrain_state()
		check(card.drivetrain == "2WD / 4WD" and st.four_wd and st.drive == "AWD" and st.switch_drive and st.switch_range, file + " starts in 4WD and can leave it")
		main._on_radial_action("drive_range")
		check(is_equal_approx(sim.get_drivetrain_state().ratio, 1.94), file + " low range ×1.94")
		main._on_radial_action("drive_mode")
		st = sim.get_drivetrain_state()
		check(not st.four_wd and st.drive == "RWD" and is_equal_approx(st.ratio, 1.0) and not st.switch_range, file + " 2WD: rear axle, high range only")

	var zil := take("z130.truck")
	var s: Dictionary = sim.get_drivetrain_state()
	check(zil.drivetrain == "2WD" and s.drive == "RWD" and s.wheel_modes.size() == 2 and Array(s.axle_modes) == ["Open"], "ZIL-130: twin rear wheels and an open differential, as before")
	check(not item("drive_mode").enabled and item("drive_range").enabled, "ZIL-130: no 4WD to choose, a range to choose")
	var high := speed_after(12.0)
	take("z130.truck")
	main._on_radial_action("drive_range")
	check(bool(sim.get_telemetry_dict().low_range) and item("drive_range").active and "2.08" in item("drive_range").label, "ZIL-130: the menu shows the low range: " + str(item("drive_range").label))
	var low := speed_after(12.0)
	check(high > 60.0 and low < high * 0.75, "ZIL-130 in low range is slower: %.0f against %.0f km/h" % [low, high])
	main.set_process(true)
	for _i in 12: await process_frame
	check(main.gauge_cluster.gear_str.length() == 2, "The gauges mark the gear: " + main.gauge_cluster.gear_str)
	main.set_process(false)
	main._on_radial_action("drive_range")
	check(not bool(sim.get_telemetry_dict().low_range), "ZIL-130 back in high range")

	var kolos := take("mtz80.truck")
	check(kolos.drivetrain == "2WD", "Kolos 80 is a 2WD tractor on its card")
	var ratios := []
	for _i in 3:
		main._on_radial_action("drive_range")
		ratios.append(snappedf(sim.get_drivetrain_state().ratio, 0.01))
	check(ratios == [1.32, 4.3, 1.0], "Kolos 80: reduction box, creeper, high range %s" % [ratios])
	main._on_radial_action("drive_range")
	main._on_radial_action("drive_range")
	sim.set_gearbox_mode(1)
	for _i in 9: sim.shift_down()
	while sim.get_current_gear() < 1: sim.shift_up()
	var crawl := speed_after(6.0)
	check(crawl > 1.0 and crawl < 3.0, "Kolos 80 creeps in first gear at %.1f km/h" % crawl)

	# The reader of mods: a section it does not know must not be taken for more transfer cases.
	var text := "T\nglobals\n1000, 0\nengine\n800, 2000, 300, 4, 3, 2, 1, -1\ntransfercase\n1, -1, 1, 1, 2\nexhausts\n32, 33, default\nend\n"
	check(load("res://scripts/ModImporter.gd")._parse_truck_meta(text, "t.truck").drivetrain == "2WD", "Reader: `transfercase` is one line")
	print("LOW RANGE: %d failures" % failures)
	quit(1 if failures else 0)
