extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. What belongs to the world stops with the physics and drags in slow motion:
## the sun, the music, snow, beacons and the clock of the shaders (water, grass, flames).
var failures := 0
var game: Main


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


## Hours the sun moves and seconds the shaders run in that many seconds, frame by frame as in the game.
func run(seconds: float) -> Array:
	var hour := game.time_hours
	var clock := game._world_clock
	game._time_flow_accum = 0.0
	for i in roundi(seconds * 20.0):
		game._process(0.05)
	return [fposmod(game.time_hours - hour, 24.0), game._world_clock - clock]


## The same with the real clock, which the mixer goes by.
func live(count: int) -> void:
	for i in count:
		game._process(0.016)
		await process_frame
		OS.delay_msec(12)


func music() -> float:
	return game.radio._player.get_playback_position()


func _run() -> void:
	if OS.get_environment("RIXOF_TEST_PROFILE") != "1":
		push_error("Use an isolated profile")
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
	game.time_flow_enabled = true
	game.set_time_hours(12.0, false)
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_8_BITS
	wav.mix_rate = 8000
	wav.data = PackedByteArray()
	var quiet := PackedByteArray()
	quiet.resize(8000 * 900)
	wav.data = quiet
	var radio = game.radio
	radio.tracks = [{"name": "Song", "path": "x"}]
	radio.index = 0
	radio._player.stream = wav
	radio._paused = false
	radio._player.play()

	var full := run(6.0)
	check(absf(full[0] - 0.05) < 0.01 and absf(full[1] - 6.0) < 0.01, "Normal speed: 3 minutes of the day in 6 seconds (%.3f h, %.2f s)" % full)
	await live(30)
	var before := music()
	await live(30)
	check(not radio._player.stream_paused and is_equal_approx(radio._player.pitch_scale, 1.0) and music() > before + 0.1, "The music plays")

	game._set_time_scale(0.25)
	var slow := run(24.0)
	check(absf(slow[0] - 0.05) < 0.01 and absf(slow[1] - 6.0) < 0.01, "A quarter of the speed: the same in 24 seconds (%.3f h, %.2f s)" % slow)
	await live(60)
	check(is_equal_approx(radio._player.pitch_scale, 0.25), "The music drags")

	game._toggle_physics_freeze()
	var still := run(5.0)
	check(still[0] == 0.0 and still[1] == 0.0 and game.world_rate() == 0.0, "Paused physics: the sun and the shaders stand still")
	await live(4)
	var at := music()
	await live(30)
	check(radio._player.stream_paused and is_equal_approx(music(), at) and at > 0.3, "The music stops (%.2f s)" % at)
	check(radio.is_playing(), "The radio itself stays on")
	radio.pause()
	check(is_equal_approx(radio.play_pos(), at), "Switched off meanwhile, it keeps the place in the song")
	radio.play()
	await live(4)
	check(radio._player.stream_paused, "Switched on meanwhile, it waits")
	game.set_time_hours(18.0, false)
	check(is_equal_approx(game.time_hours, 18.0), "The time can still be set by hand")

	game._toggle_physics_freeze()
	game._set_time_scale(1.0)
	await live(40)
	check(not radio._player.stream_paused and is_equal_approx(radio._player.pitch_scale, 1.0) and music() > at + 0.2, "Everything goes on")
	game._set_app_state(Main.AppState.PAUSED)
	check(run(5.0) == [0.0, 0.0], "The pause menu stops the world as well")
	print("ALL PASSED" if failures == 0 else "%d FAILED" % failures)
	quit(1 if failures else 0)
