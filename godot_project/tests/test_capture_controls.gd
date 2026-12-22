extends SceneTree

var failures := 0
var game: Main

func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func _initialize() -> void:
	call_deferred("_run")


func key(code: Key, down := true) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	event.pressed = down
	game._input(event)


func pad(code: JoyButton, down := true) -> void:
	var event := InputEventJoypadButton.new()
	event.button_index = code
	event.pressed = down
	game._input(event)


func _run() -> void:
	game = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	Loc.set_lang("ru")
	game.language_code = "ru"
	Loc.apply_tree(game)
	game.winter_mode = true
	game.snow_depth_level = 2
	game._load_selected_terrain()
	game._load_initial_vehicle()
	game._set_app_state(Main.AppState.PLAYING)
	var sim := game.sim_node
	game._on_radial_action("clean_hud")
	check(game.hud_root.is_visible_in_tree() and game.hud_root.modulate.a == 0, "Transparent live controls")
	var radial := game.hud_root.get_node("TopBar/ActionPill/HBox/BtnRadial") as Button
	await process_frame
	var click := InputEventMouseButton.new()
	click.position = radial.get_global_rect().get_center()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	root.push_input(click, true)
	click.pressed = false
	root.push_input(click, true)
	check(game.radial_menu.visible, "Invisible radial button still opens wheel")
	if DisplayServer.get_name() != "headless":
		await RenderingServer.frame_post_draw
		root.get_texture().get_image().save_png(OS.get_environment("D") + "/radial.png")
	game._toggle_radial_menu(false)
	key(KEY_F2)
	check(not game.clean_hud and game.hud_root.modulate.a == 1, "Restore HUD")
	sim.set_physics_detail(1 if "--lite" in OS.get_cmdline_user_args() else 0)
	sim.set_parking_brake(false)
	sim.set_engine_running(true)
	sim.set_throttle(1)
	var pos: Vector3 = sim.get_vehicle_position()
	print("snow start ", sim.get_snow_revision(), " ", pos, " ", sim.get_snow_base_info())
	var blast_time := 0.0
	for i in 180:
		sim.step_simulation(1.0 / 30)
		if i == 90:
			blast_time = sim.get_replay_info().clock
			var loc: Vector3 = sim.get_vehicle_position()
			game.tire_effects.spawn_explosion_burst(loc)
			game._spawn_explosion_fx(loc, true)
	game._set_app_state(Main.AppState.PAUSED)
	var viewer = game.replay
	viewer.open()
	viewer.seek(0)
	print("snow end ", sim.get_snow_revision(), " ", sim.get_vehicle_position(), " ", sim.get_replay_info())
	var first: Image = sim.get_snow_window(pos.x - 32, pos.z - 32, 256, pos.y, 0)
	var last: Image = sim.get_snow_window(pos.x - 32, pos.z - 32, 256, pos.y)
	check(first != null and last != null and first.get_data() != last.get_data(), "Snow before and after driving differs")
	check(not game.active_blasts[0].node.visible, "Live explosion hidden")
	var at: float = blast_time - viewer._clip_start + 0.16
	viewer.seek(at)
	var event: Dictionary = viewer._blasts[0]
	check(event.flash.node.visible and event.particles.visible, "Recorded fireball and particles")
	var scale: Vector3 = event.flash.node.scale
	var flame: Vector3 = event.particles._flames[0].pos
	viewer.seek(0)
	check(not event.flash.node.visible and not event.particles.visible, "No blast before impact")
	viewer.seek(at)
	check(event.flash.node.scale.is_equal_approx(scale) and flame.is_equal_approx(event.particles._flames[0].pos), "Seeking reproduces particle paths")
	viewer.close()
	check(game.active_blasts[0].node.visible and last.get_data() == sim.get_snow_window(pos.x - 32, pos.z - 32, 256, pos.y).get_data(), "Restore live snow and flash")
	game._set_app_state(Main.AppState.PLAYING)
	var args := OS.get_cmdline_user_args()
	if not args.is_empty():
		var file := args[0]
		check(sim.replace_active_vehicle(FileAccess.get_file_as_string(file), file.get_file()), "Load excavator")
		game.commands_view_list = false
		key(KEY_F5)
		var binds = game.command_bindings
		check(game.commands_panel.visible and binds.buttons.size() >= 4, "Open commands")
		print("Commands ", binds.buttons.size(), " first ", binds.buttons[0].button.text, " ", binds.buttons[2].button.text)
		if DisplayServer.get_name() != "headless":
			await process_frame
			await RenderingServer.frame_post_draw
			root.get_texture().get_image().save_png(OS.get_environment("D") + "/bind.png")
		key(KEY_1)
		key(KEY_3)
		check(game._mech_hold_keys.size() == 2, "Two commands on keyboard")
		key(KEY_1, false)
		check(game._mech_hold_keys.size() == 1, "Release independently")
		key(KEY_3, false)
		pad(JOY_BUTTON_LEFT_SHOULDER)
		pad(JOY_BUTTON_DPAD_UP)
		pad(JOY_BUTTON_Y)
		check(game._mech_hold_keys.size() == 2 and binds.buttons[0].badge.text == "LB+↑", "Two commands on gamepad")
		pad(JOY_BUTTON_LEFT_SHOULDER, false)
		check(game._mech_hold_keys.is_empty(), "Release modifier")
		key(KEY_0)
		check(binds.page == 1, "Next command page")
		key(KEY_9)
		key(KEY_1)
		key(KEY_F5)
		check(game._mech_hold_keys.is_empty(), "Closing panel releases all keys")
	game.queue_free()
	await process_frame
	print("Capture failures ", failures)
	quit(1 if failures else 0)
