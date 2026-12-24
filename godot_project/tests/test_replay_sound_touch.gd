extends SceneTree
## Launch with an isolated user directory. Assert against the actual audio mixer, not just playing flags.
var failures := 0
var game: Main
var visual := DisplayServer.get_name() != "headless"
var folder := OS.get_environment("D")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func _initialize() -> void:
	call_deferred("_run")


func touch(index: int, pos: Vector2, down: bool, canceled := false) -> void:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.position = pos
	event.pressed = down
	event.canceled = canceled
	root.push_input(event, true)


func drag(index: int, pos: Vector2, movement: Vector2) -> void:
	var event := InputEventScreenDrag.new()
	event.index = index
	event.position = pos + movement
	event.relative = movement
	root.push_input(event, true)


func shot(name: String) -> void:
	if visual and not folder.is_empty():
		await RenderingServer.frame_post_draw
		root.get_texture().get_image().save_png(folder.path_join(name + ".png"))


func meter(bus: String) -> AudioEffectCapture:
	var effect := AudioEffectCapture.new()
	effect.buffer_length = 1.0
	AudioServer.add_bus_effect(AudioServer.get_bus_index(bus), effect)
	return effect


func peak(effect: AudioEffectCapture) -> float:
	var result := 0.0
	for sample in effect.get_buffer(effect.get_frames_available()):
		result = maxf(result, sample.length())
	return result


func _run() -> void:
	game = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	var store = game.world_saves
	if not store.slots().is_empty():
		push_error("Use an isolated profile")
		quit(1)
		return
	Loc.set_lang("ru")
	game.language_code = "ru"
	Loc.apply_tree(game)
	game._load_selected_terrain()
	game._load_initial_vehicle()
	game._set_app_state(Main.AppState.PLAYING)
	game.set_process(false)
	var replay = game.replay
	var sim := game.sim_node
	sim.set_physics_detail(1)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	sim.set_throttle(0.7)
	for i in 150:
		sim.step_simulation(1.0 / 30)
		if i == 15:
			replay.record_sound(&"horn", 0)
		if i == 43:
			replay.record_sound(&"horn", 0, 0)
		if i == 67:
			replay.record_sound(&"puncture", 0)
		if i == 85:
			replay.record_blast(sim.get_vehicle_position(), false)
		if i == 120:
			sim.set_engine_running(false)
	game._update_all_vehicle_visuals()
	await process_frame
	if visual:
		await RenderingServer.frame_post_draw
	game._set_app_state(Main.AppState.PAUSED)
	var saved := sim.capture_world(1)
	# The audio driver mixes on a separate thread. Scene time can advance before
	# even one audio buffer has been rendered on a slow GPU or a headless run.
	var engine := meter("VehEngine")
	var fx := meter("VehEffects")
	var master := meter("Master")
	replay.open()
	replay.tick(0.3)
	OS.delay_msec(180)
	var level := peak(engine)
	var output := peak(master)
	print("Mixer peaks ", level, " / ", output)
	check(level > 0.0001 and output > 0.0001, "Recorded engine audible through Master despite live engine being off")
	check(game.vehicle_audio._is_paused and sim.is_paused(), "Live sound and physics remain paused")
	var pitch: float = replay.audio._engine_players[0].player.pitch_scale
	replay._change_speed()
	replay.tick(0.02)
	check(replay.audio._engine_players[0].player.pitch_scale < pitch, "Slow motion reduces pitch")
	replay.seek(0.8)
	replay.toggle()
	replay.tick(0.02)
	check(replay.audio._horn_active, "Resume inside held horn")
	replay.seek(2.15)
	replay.toggle()
	replay.tick(0.3)
	check(not replay.audio._horn_active and replay.audio._puncture_player.playing, "Release horn and play tyre puncture")
	replay.seek(1.5)
	OS.delay_msec(100)
	engine.clear_buffer()
	OS.delay_msec(120)
	check(peak(engine) < 0.00001, "Scrubbing silences mixer")
	var at: float = replay._blasts[0].time - replay._clip_start
	replay.seek(at + 0.02)
	check(not is_instance_valid(replay.audio._explosion_player) or not replay.audio._explosion_player.playing, "Seeking across a blast is silent")
	replay.seek(at - 0.03)
	fx.clear_buffer()
	replay.toggle()
	replay.tick(0.13)
	OS.delay_msec(140)
	var blast_peak := peak(fx)
	print("Blast meter ", blast_peak, " stream ", replay.audio._explosion_player.playing, " pos ", replay.audio._explosion_player.get_playback_position(), " time ", at, " -> ", replay.cursor)
	check(is_instance_valid(replay.audio._explosion_player) and replay.audio._explosion_player.playing and blast_peak > 0.001, "Blast heard on crossing the event")
	replay.seek(replay.duration - 0.2)
	replay.toggle()
	replay.tick(0.06)
	check(not replay.audio._explosion_player.playing and replay.audio._engine_players.all(func(v): return not v.player.playing), "Stopped motor and no stale explosion")
	replay.seek(1.6)
	var look := root.get_visible_rect().size * Vector2(0.64, 0.46)
	touch(1, look, true)
	touch(1, look, false)
	await process_frame      # the bars are laid out
	await process_frame
	for pressed in [true, false]:
		var click := InputEventMouseButton.new()
		click.position = replay.free_button.get_global_rect().get_center()
		click.button_index = MOUSE_BUTTON_LEFT
		click.pressed = pressed
		root.push_input(click, true)
	await process_frame
	await process_frame
	var flight = replay.flight
	check(flight.visible and replay.free and replay.hint.text.find("WASD") < 0, "Touch switches to free flight with mobile instructions")
	await shot("free")
	var base: Vector2 = flight.stick.get_global_rect().get_center()
	var rise: Vector2 = flight.up.get_global_rect().get_center()
	var fall: Vector2 = flight.down.get_global_rect().get_center()
	var origin := game.camera.global_position
	var orientation := game.camera.global_basis
	touch(0, base, true)
	drag(0, base, Vector2(0, -85))
	touch(1, look, true)
	drag(1, look, Vector2(90, -45))
	touch(2, rise, true)
	replay.tick(0.25)
	check(not game.camera.global_basis.is_equal_approx(orientation) and origin.distance_to(game.camera.global_position) > 1 and game.camera.global_position.y > origin.y, "Three fingers fly, look and ascend together while paused")
	await shot("flying")
	touch(0, look, false)
	touch(1, look, false)
	touch(2, rise, false, true)
	check(flight.direction() == Vector3.ZERO, "Canceled and outside releases stop all motion")
	replay.toggle_ui()
	replay.toggle()
	touch(0, base, true)
	drag(0, base, Vector2(80, 0))
	touch(1, fall, true)
	origin = game.camera.global_position
	replay.tick(0.1)
	check(replay.ui_hidden and not flight.visible and game.camera.global_position.y < origin.y and game.camera.global_position.distance_to(origin) > 0.5, "Hidden controls still work during playback")
	await shot("hidden")
	game._clear_all_touch_inputs()
	check(flight.direction() == Vector3.ZERO and replay._fingers.is_empty(), "Focus loss clears touches")
	touch(0, base, false)
	touch(1, fall, false)
	game._notification(Main.NOTIFICATION_WM_GO_BACK_REQUEST)
	check(replay.active and flight.visible, "System back restores controls")
	replay.orbit_button.pressed.emit()
	check(not flight.visible and not replay.free, "No flight overlay in orbit")
	await shot("orbit")
	game._notification(Main.NOTIFICATION_APPLICATION_PAUSED)
	check(not replay.playing, "Backgrounding pauses replay sound and playback")
	store.autosave()
	var auto_slot: Dictionary = store.inspect_world(store.AUTO)
	check(auto_slot.ok and auto_slot.save.physics == saved, "Background autosave during replay preserves the live scene")
	game._notification(Main.NOTIFICATION_WM_GO_BACK_REQUEST)
	check(not replay.active and saved == sim.capture_world(1), "System back exits without changing live state")
	OS.delay_msec(100)
	engine.clear_buffer()
	fx.clear_buffer()
	OS.delay_msec(120)
	var end_engine := peak(engine)
	var end_fx := peak(fx)
	print("End mixer ", end_engine, " / ", end_fx)
	check(end_engine < 0.00001 and end_fx < 0.00001, "Exit silences replay audio")
	for bus in ["Master", "VehEffects", "VehEngine"]:
		var idx := AudioServer.get_bus_index(bus)
		AudioServer.remove_bus_effect(idx, AudioServer.get_bus_effect_count(idx) - 1)
	game.set_process(true)
	check(await store.load_world(store.AUTO), "Reload autosave made during playback")
	check(not replay.active and sim.get_replay_info().frames < 2 and not game.vehicle_audio._is_paused, "Load clears previous replay and re-enables live audio")
	DirAccess.remove_absolute(store._path(store.AUTO))
	game.queue_free()
	await process_frame
	print("Replay sound/touch failures ", failures)
	quit(1 if failures else 0)
