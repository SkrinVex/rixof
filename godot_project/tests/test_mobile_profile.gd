extends SceneTree

var failures := 0

func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1

## How much of the snow in the air is drawn now
func _flakes(game: Main) -> float:
	game.weather.fx.tick(0.0, 0.0)
	return game.weather.fx._snow.material_override.get_shader_parameter("amount")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var game: Main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	game._set_app_state(Main.AppState.PAUSED)
	game.gfx_preset = 1
	game.winter_mode = true
	game.snow_depth_level = 1
	game.snowfall_level = 2
	game._load_selected_terrain()
	game._load_initial_vehicle()
	var sim := game.sim_node
	sim.set_paused(false)
	check(sim.get_telemetry_dict().physics_hz == 2000, "Physics runs at 2000 Hz")
	game.shadow_quality = 1
	game.tire_smoke_quality = 2
	game.dynamic_target_fps = 30
	game.render_scale_idx = 0
	game._apply_graphics_settings()
	var winter = game._winter
	var flakes := _flakes(game)
	for i in 80:
		game._sample_dynamic_resolution(0.1, 55.0)
	check(game._gpu_relief and not game.sun_light.shadow_enabled and game.tire_effects.smoke_quality == 1 and is_equal_approx(_flakes(game) * 2.0, flakes), "Effects reduced at sustained overload")
	for i in 100:
		game._sample_dynamic_resolution(0.1, 12.0)
	check(not game._gpu_relief and game.sun_light.shadow_enabled and game.tire_effects.smoke_quality == 2 and is_equal_approx(_flakes(game), flakes), "User effects restored")
	game.profiler_overlay_enabled = true
	game.traffic.enabled = true
	game.traffic.density = 6
	game.traffic.on_map_loaded()
	game._set_app_state(Main.AppState.PLAYING)
	for i in 100:
		await process_frame
	print("Traffic ", game.traffic.car_count(), ", grid ", winter._win_n)
	print(game.profiler_label.text)
	check("2000 Hz" in game.profiler_label.text and "Wait" in game.profiler_label.text, "Profiler displays actual physics rate and wait")
	if winter.deep_active():
		check(winter.grid_ms > 0 and winter.upload_ms >= 0, "Snow CPU timings")
	game.queue_free()
	await process_frame
	quit(1 if failures else 0)
