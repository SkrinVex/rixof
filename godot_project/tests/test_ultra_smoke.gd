extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1.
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
	var fx = game.tire_effects
	game.tire_smoke_quality = 3
	game.btn_tire_smoke.pressed.emit()
	check(game.tire_smoke_quality == 4 and fx.smoke_quality == 4, "High cycles to Ultra")
	check(game.tab_graphics.get_node("UltraSmokeHint").visible, "Show Ultra description")
	game.tire_smoke_quality = 0
	game._load_persistent_settings()
	check(game.tire_smoke_quality == 4 and game.gfx_preset == 4, "Custom Ultra survives reload")
	game._set_gpu_relief(true)
	check(game.tire_smoke_quality == 4 and fx.smoke_quality == 3, "Temporary GPU relief")
	game._set_gpu_relief(false)
	check(fx.smoke_quality == 4, "Restore Ultra")
	for fps in [30, 60, 120]:
		fx.clear_all()
		for side in [-1, 1]:
			fx._road_sources.append({"pos": Vector3(0, 0, side), "vel": Vector3(20, 0, 0), "avg_slip": 16.0, "slip": 15.0, "speed_ms": 20.0})
		for frame in fps:
			fx._emit_road_smoke(1.0 / fps, 256)
		var left := 0
		var valid := true
		for puff in fx._puffs:
			left += int(puff.pos.z < 0)
			valid = valid and puff.size >= 0.75 and puff.size <= 1.01 and puff.grow >= 1.04 and puff.grow <= 1.57
			valid = valid and absf(puff.vel.x - 2.7) <= 0.551 and absf(puff.alpha - 0.68) < 0.001
		check(valid and absi(fx._puffs.size() - 116) <= 1 and absi(left - 58) <= 1, "Ultra at %d FPS, %d puffs, %d left" % [fps, fx._puffs.size(), left])
		for frame in fps * 3:
			fx._emit_road_smoke(1.0 / fps, 256)
		check(fx._puffs.size() == 256, "Shared pool stays bounded")
	fx.clear_all()
	var sim := game.sim_node
	sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	var path := "res://assets/vehicles/kurogane_s86/kurogane_s86_drift.truck"
	check(sim.load_vehicle_from_text(FileAccess.get_file_as_string(path), path), "Load drift car")
	sim.set_paused(false)
	sim.set_parking_brake(true)
	sim.step_exact_substeps(2000)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	sim.set_drift_mode_for(0, true)
	sim.set_throttle(1)
	for i in 1000:
		sim.step_exact_substeps(20)
		if sim.get_speed_kmh() > 65:
			break
	sim.set_steering(-1, Main.STEER_TOUCH)
	sim.step_exact_substeps(1200)
	sim.set_steering(0)
	sim.step_exact_substeps(1200)
	var wheel_mask := 0
	var aligned := true
	for i in 45:
		sim.step_simulation(1.0 / 60)
		for c in sim.get_wheel_contacts_for(0):
			wheel_mask |= 1 << c.wheel_idx
			aligned = aligned and (c.is_front == (c.wheel_idx < 2))
		fx.update_effects(sim, 1.0 / 60)
	check(wheel_mask == 15 and aligned, "Contact axle classification")
	check(fx.get_active_smoke_count() > 45, "Real asphalt drift produces dense smoke")
	for surface in ["snow", "sand", "ice"]:
		sim.set_terrain_ground_map(2, 2, PackedByteArray([0, 0, 0, 0]), PackedStringArray([surface]))
		fx.clear_all()
		sim.step_exact_substeps(100)
		for i in 12:
			sim.step_simulation(1.0 / 60)
			fx.update_effects(sim, 1.0 / 60)
		var dust := 0
		var smoke := 0
		for puff in fx._puffs:
			if puff.kind == 1: dust += 1
			elif not puff.get("is_exhaust", false): smoke += 1
		check(smoke == 0 and (dust == 0 if surface == "ice" else dust > 0), "%s dust=%d smoke=%d" % [surface, dust, smoke])
	game.btn_tire_smoke.pressed.emit()
	check(game.tire_smoke_quality == 0 and fx.smoke_quality == 0 and fx._puffs.is_empty(), "Ultra cycles to Off and clears particles")
	fx.spawn_explosion_burst(Vector3.ZERO)
	fx.seek_burst(fx.burst_state(), 0.1, -1.0)
	check(fx._particles[0].visible_instance_count == 14, "Explosion replay still fits the pool with tyre smoke off")
	game.queue_free()
	await process_frame
	print("Smoke failures ", failures)
	quit(1 if failures else 0)
