extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1 and --fixed-fps 30. The view from inside goes along at once when the car
## is reset or put somewhere else, however far: cabin camera, eyes of the driver, eyes of a passenger.
const START := Vector3(2048, 0.3, 2048)
var failures := 0
var game: Main
var sim: RoRSimulationNode


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func frames(n: int) -> void:
	for i in n:
		await process_frame


## Metres from the camera to the driver's place.
func away() -> float:
	return game.camera.global_position.distance_to(sim.get_first_person_camera(0).pos)


func _run() -> void:
	game = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	while not game._startup_ready:
		await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	sim = game.sim_node
	game.traffic.enabled = false
	game._set_app_state(Main.AppState.PLAYING)
	for i in game.VEHICLE_CATALOG.size():
		for j in game.VEHICLE_CATALOG[i].configs.size():
			if str(game.VEHICLE_CATALOG[i].configs[j].path).ends_with("/kurogane_e36_street.truck"):
				game.selected_vehicle_idx = i
				game.selected_config_idx = j
	sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	game._load_initial_vehicle()
	sim.teleport_active_vehicle(START, 0.0, true)
	sim.set_vehicle_spawn_point(START, 0.0)
	await frames(5)
	game.occupants.set_skin(0, 1, "usatiy")
	game._sandbox_panels._seat_person(0, 1)
	await frames(3)

	for view: String in ["cabin camera", "eyes of the driver", "eyes of the passenger"]:
		for far: float in [30.0, 120.0, 900.0]:
			game.camera_mode = Main.View.ORBIT
			sim.teleport_active_vehicle(START + Vector3(0, 0, far), 0.0, false)
			await frames(12)
			game.occupants.driver_eyes = view == "eyes of the driver"
			if view == "eyes of the passenger":
				game.cameras.select(game.cameras.eyes_of(game._sandbox_panels._person_at(0, 1)))
			else:
				game.cockpit_index = 0
				game.camera_mode = Main.View.COCKPIT
			await frames(12)
			var before := away()
			game._reset_active_vehicle()
			await frames(1)
			var first := away()
			await frames(40)
			var home := sim.get_vehicle_position().distance_to(START)
			print("  %s, %d m: before %.2f, first frame %.2f, later %.2f, car %.1f from the start" % [view, far, before, first, away(), home])
			check(before < 1.6 and home < 5.0 and first < 1.6 and away() < 1.6, "Reset from %d m away: %s" % [far, view])
	# The driver without a belt flies out, the view goes with him; the reset brings both back.
	game.occupants.driver_eyes = true
	game.occupants.toggle_belts(0)
	game.cockpit_index = 0
	game.camera_mode = Main.View.COCKPIT
	for i in 2:
		sim.teleport_active_vehicle(START + Vector3(0, 40, 900), 0.0, true)      # from 40 m onto the ground
		var out := {}
		for k in 200:
			await process_frame
			out = game.occupants.fallen_driver(sim.get_dummy_states(), 0)
			if out.get("ejected", false) or k > 150 and not out.is_empty():
				break
		await frames(20)
		var seen := game.camera.global_position.distance_to(out.get("head_pos", Vector3.INF)) if not out.is_empty() else INF
		game._reset_active_vehicle()
		await frames(1)
		print("  fallen %s, thrown out %s, camera %.1f m from where he fell; after the reset %.2f" % [not out.is_empty(), out.get("ejected", false), seen, away()])
		check(not out.is_empty() and away() < 1.6, "Reset after the driver fell")
		await frames(20)
		check(away() < 1.6, "And it stays with him")
	print("test_reset_view: ", "FAILED %d" % failures if failures else "all passed")
	quit(1 if failures else 0)
