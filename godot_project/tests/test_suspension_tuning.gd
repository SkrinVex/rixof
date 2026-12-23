extends SceneTree
## Suspension setup: what the sliders promise is what the car does, on its own cars and any mod, FULL and LITE;
## then the tab of the configurator, saved builds and old saves.
##     RIXOF_TEST_PROFILE=1 godot4 --path godot_project -s res://tests/test_suspension_tuning.gd [-- more.truck ...]

const CARS := ["vehicles/kurogane_s86/kurogane_s86_gt.truck", "vehicles/kurogane_k250/kurogane_k250_stock.truck",
	"vehicles/kurogane_e36/kurogane_e36_street.truck", "vehicles/kurogane_f82/kurogane_f82_street.truck", "official/vehicles/furgon4x4/field_1.truck", "official/vehicles/sever107/sever107.truck"]
const GarageSaves := preload("res://scripts/main/GarageSaves.gd")
var failures := 0


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func _initialize() -> void:
	call_deferred("run")


func cfg(n: String) -> String:
	return FileAccess.get_file_as_string("res://assets/config/%s.cfg" % n)


func fresh(path: String, lite: bool) -> Node:
	var s := RoRSimulationNode.new()
	s.init_world(cfg("ground_models"), cfg("torque_models"), cfg("inertia_models"))
	s.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	s.load_vehicle_from_text(FileAccess.get_file_as_string(path), path)
	s.set_physics_detail(1 if lite else 0)
	s.set_parking_brake(true)
	settle(s, lite)
	return s


func settle(s: Node, lite: bool, seconds := 4.0) -> void:
	if lite:
		for i in int(seconds * 60): s.step_simulation(1.0 / 60.0)
	else:
		s.step_exact_substeps(int(seconds * 2000))


## Steady left turn: how much further the wheels of one side are pressed in than the other, mm on average
func lean(s: Node) -> float:
	s.reset_vehicle()
	s.set_engine_running(true)
	s.set_ignition_contact(true)
	settle(s, false, 1.0)
	s.set_parking_brake(false)
	s.set_gearbox_mode(0)
	var sum := 0.0
	var count := 0
	for i in 900:
		s.set_throttle(1.0 if s.get_speed_kmh() < 45.0 else 0.15)
		s.set_steering(0.35 if i > 500 else 0.0)
		s.step_exact_substeps(20)
		if i > 650:
			var travel: PackedFloat32Array = s.get_wheel_travel()
			for w in travel.size() / 4:
				sum += travel[w * 4 + 2] * signf(travel[w * 4 + 1]) * 1000.0
			count += maxi(1, travel.size() / 8)
	s.set_steering(0.0)
	s.set_throttle(0.0)
	return absf(sum) / maxi(1, count)


func physics(path: String) -> void:
	for lite in [false, true]:
		var tag := "%s%s: " % [path.get_file(), " LITE" if lite else ""]
		var s := fresh(path, lite)
		var y0: float = s.get_vehicle_position().y
		var info: Dictionary = s.get_vehicle_suspension()
		if int(info.front.corners) + int(info.rear.corners) == 0:
			print("     ", tag, "nothing to adjust")
			s.free()
			continue
		s.set_vehicle_suspension({"front_height": 0.05, "rear_height": 0.05})
		settle(s, lite)
		var up: float = s.get_vehicle_position().y - y0
		check(up > 0.034 and up < 0.065, tag + "+5 cm of height gives %+.1f cm" % (up * 100))
		s.reset_vehicle()
		settle(s, lite)
		check(absf(s.get_vehicle_position().y - y0 - up) < 0.012, tag + "still there after a reset (%+.1f cm)" % ((s.get_vehicle_position().y - y0) * 100))
		s.set_vehicle_suspension({"front_height": 0.0, "rear_height": 0.0, "front_spring": 1.7, "rear_spring": 1.7})
		settle(s, lite)
		check(absf(s.get_vehicle_position().y - y0) < 0.015, tag + "stiff springs keep the height (%+.1f cm)" % ((s.get_vehicle_position().y - y0) * 100))
		s.set_vehicle_suspension({"front_spring": 1.0, "rear_spring": 1.0})
		settle(s, lite)
		check(absf(s.get_vehicle_position().y - y0) < 0.008, tag + "stock again (%+.1f cm)" % ((s.get_vehicle_position().y - y0) * 100))
		if not lite:
			var stock := lean(s)
			s.set_vehicle_suspension({"front_antiroll": 1.5, "rear_antiroll": 1.5})
			var bar := lean(s)
			check(bar < stock * 0.92, tag + "anti-roll bars: %.1f mm of lean instead of %.1f" % [bar, stock])
		# The ends of every slider: the car stands, drives and stays whole
		for id: String in ["min", "max"]:
			var ends := {}
			for axle in SuspensionPage.AXLES:
				for key in SuspensionPage.KEYS:
					ends[axle + "_" + key] = SuspensionPage.KEYS[key][0 if id == "min" else 1] / SuspensionPage.KEYS[key][4]
			s.set_vehicle_suspension(ends)
			s.reset_vehicle()
			settle(s, lite)
			var a: float = s.get_vehicle_position().y
			settle(s, lite, 1.0)
			var bent: int = s.get_deformed_beam_count()
			check(absf(s.get_vehicle_position().y - a) < 0.004 and bent < 12, tag + "all sliders at %s: stands still, %d bent beams" % [id, bent])
		s.free()


func run() -> void:
	var cars := CARS.map(func(c: String) -> String: return "res://assets/" + c)
	cars.append_array(Array(OS.get_cmdline_user_args()))
	for c: String in cars:
		physics(c)

	# Old saves, presets, texts
	var old: Dictionary = GarageSaves._suspension_of({"susp": 0.8, "ride_h": 0.04})
	check(is_equal_approx(old.rear_spring, 0.8) and is_equal_approx(old.front_height, 0.04) and old.front_bump == 1.0, "Old builds: one stiffness and height for both axles")
	check(SuspensionPage.clean({"front_spring": 99.0, "rear_height": NAN, "front_bump": "x"}).front_spring == 2.0, "Values from outside stay inside the limits")
	for id: String in SuspensionPage.PRESETS:
		check(SuspensionPage.same(SuspensionPage.clean(SuspensionPage.preset(id)), SuspensionPage.preset(id)), "Preset %s is inside the limits" % id)

	var game: Main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	var sim := game.sim_node
	sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	game._load_initial_vehicle()
	game._set_app_state(Main.AppState.PLAYING)
	Loc.set_lang("ru")
	game.open_configurator()
	var ui: ConfiguratorUI = game.configurator_ui
	var page: SuspensionPage = ui.suspension
	ui.select_tab(6)
	await process_frame
	await process_frame
	check(page.is_visible_in_tree() and page._rows.size() == 5 and page.linked, "The tab opens with one block for both axles")
	page._rows["front_spring"].slider.value = 140.0
	var v: Dictionary = sim.get_vehicle_suspension()["values"]
	check(is_equal_approx(v.front_spring, 1.4) and is_equal_approx(v.rear_spring, 1.4), "Linked slider sets both axles")
	await shot("linked")
	page.apply_preset("drift")
	await process_frame
	check(not page.linked and page._rows.size() == 10, "A preset with different axles shows both")
	check(SuspensionPage.same(sim.get_vehicle_suspension()["values"], SuspensionPage.preset("drift")), "Preset reaches the car")
	ui._tune_power_sl.value = 150.0
	check(SuspensionPage.same(sim.get_vehicle_suspension()["values"], SuspensionPage.preset("drift")), "The tuning tab leaves the suspension alone")
	page.bounce_requested.emit()
	await shot("drift")
	var gs: RefCounted = game.garage_saves
	var build: Dictionary = gs.capture_active()
	check(SuspensionPage.same(build.tuning.suspension, SuspensionPage.preset("drift")), "Saved with the build")
	page.apply_preset("stock")
	gs.apply_to_active(build)
	check(SuspensionPage.same(sim.get_vehicle_suspension()["values"], SuspensionPage.preset("drift")), "Restored from the build")
	var rows: Array = gs.detail_rows(build)
	check(rows.any(func(r: Array) -> bool: return r[0] == "ПОДВЕСКА" and r[1] == "Дрифт"), "Garage card names the preset")
	print("RESULT failures=%d" % failures)
	quit(1 if failures else 0)


func shot(tag: String) -> void:
	if DisplayServer.get_name() == "headless":
		return
	await create_timer(0.25).timeout
	root.get_texture().get_image().save_png("/tmp/occ/susp_%s.png" % tag if DirAccess.dir_exists_absolute("/tmp/occ") else "user://susp_%s.png" % tag)
