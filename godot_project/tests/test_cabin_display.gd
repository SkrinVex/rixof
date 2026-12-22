extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. Dash display: install, drag, saves, live values, replay, removal.
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func _run() -> void:
	if OS.get_environment("RIXOF_TEST_PROFILE") != "1" or FileAccess.file_exists(Main.SETTINGS_CFG_PATH):
		push_error("Use an isolated, empty profile")
		quit(1)
		return
	var game: Main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	game.set_process(false)
	var sim := game.sim_node
	check(sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0])), "Load flat test pad")
	for i in game.VEHICLE_CATALOG.size():
		for j in game.VEHICLE_CATALOG[i].configs.size():
			if str(game.VEHICLE_CATALOG[i].configs[j].path).ends_with("kurogane_k250_drift.truck"):
				game.selected_vehicle_idx = i
				game.selected_config_idx = j
	game._load_initial_vehicle()
	game._set_app_state(Main.AppState.PLAYING)
	sim.set_paused(false)
	sim.step_exact_substeps(1000)
	game._update_all_vehicle_visuals()
	var items = game.cabin_items
	var ui: ConfiguratorUI = game.configurator_ui
	check(items.display_config().is_empty() and items.available(), "Nothing installed by default")

	var view: int = game.camera_mode
	game.open_configurator()
	ui.select_tab(4)
	check(game.camera_mode == Main.View.COCKPIT, "INTERIOR opens the driver's view")
	ui._display_btn.pressed.emit()
	var slot: Dictionary = game.vehicle_slots[sim.get_active_vehicle_index()]
	var node: CabinDisplay = slot.get("cabin_display")
	var cfg: Dictionary = items.display_config()
	check(node != null and node.visible and cfg.y < -0.06 and cfg.z > -1.0 and not is_equal_approx(cfg.y, -0.2), "Display stands on the dash")
	game._update_camera(0.0)
	var at: Vector2 = game.camera.unproject_position(node.pivot.global_transform * Vector3(0, CabinDisplay.BASE, 0))
	var foot: Vector2 = game.camera.unproject_position(node.global_position)
	check(not items.press(at + Vector2(400, 0), 3) and items.press(at, 3), "Only a press on the display grabs it")
	check(not items.drag(at, 4) and items.drag(at + Vector2(50, 0), 3), "Other fingers do not move it")
	game._update_camera(0.0)
	var moved: float = game.camera.unproject_position(node.global_position).x - foot.x
	check(absf(moved - 50) < 12 and items.release(3), "Display follows the finger (%.0f px)" % moved)
	ui._display_rows.size.slider.value = 150
	ui._display_colors[3].pressed.emit()
	cfg = items.display_config()
	check(cfg.size == 1.5 and cfg.color == 3, "Size and colour reach the display")
	game.close_configurator()
	check(game.camera_mode == view, "Closing returns to the previous view")

	# Stays on the dash while the car moves.
	var local := func() -> Vector3:
		game._update_all_vehicle_visuals()
		var eye: Transform3D = sim.get_cabin_mount_for(0, Vector3.ZERO).transform
		return eye.affine_inverse() * node.global_position
	var before: Vector3 = local.call()
	var start := sim.get_vehicle_position()
	sim.set_replay_recording(true)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	sim.set_throttle(1.0)
	var worst := 0.0
	for i in 240:
		sim.set_steering(1.0 if i > 120 else 0.0, 1)
		sim.step_simulation(1.0 / 60)
		worst = maxf(worst, before.distance_to(local.call()))
	check(start.distance_to(sim.get_vehicle_position()) > 10 and worst < 0.03, "Stays on the dash while driving (%.1f mm)" % (worst * 1000))
	items.tick()
	check(node._shown[0] == roundi(absf(sim.get_speed_kmh())) and node._shown[4], "Shows the live speed (%d)" % node._shown[0])

	# Saves.
	var build: Dictionary = game.garage_saves.capture_active() if "garage_saves" in game else {}
	check(build.is_empty() or build.custom.cabin.display.color == 3, "Garage builds carry the display")
	var back: Dictionary = items.clean(JSON.parse_string(JSON.stringify(slot.custom.cabin)))
	check(is_equal_approx(back.display.x, cfg.x) and back.display.color == 3, "Survives JSON")
	check(items.clean({"display": {"x": INF, "size": 900, "color": "x"}}).display.size == 2.0 and items.clean([]).is_empty(), "Bad data is cleaned")
	check(game._replace_active_vehicle(game.selected_vehicle_idx, game.selected_config_idx), "Respawn the vehicle")
	check(items.display_config().get("color") == 3 and game.vehicle_slots[0].has("cabin_display"), "The vehicle remembers its display")

	items.set_display({})
	check(not game.vehicle_slots[0].has("cabin_display") and items.display_config().is_empty(), "Remove the display")
	game._replace_active_vehicle(game.selected_vehicle_idx, game.selected_config_idx)
	check(items.display_config().is_empty(), "Removal is remembered")
	print("Cabin failures ", failures)
	game.queue_free()
	await process_frame
	quit(1 if failures else 0)
