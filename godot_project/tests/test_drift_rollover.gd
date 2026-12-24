extends SceneTree
# A drift car thrown broadside on flat asphalt slides on its wheels; without its ;rixof_side_slide line it rolls over.

func cfg(n: String) -> String: return FileAccess.get_file_as_string("res://assets/config/%s.cfg" % n)

func _flick(text: String, path: String, speed: float) -> bool:
	var s = ClassDB.instantiate("RoRSimulationNode")
	s.init_world(cfg("ground_models"), cfg("torque_models"), cfg("inertia_models"))
	s.load_custom_terrain(8192, 1, 8192, Vector3(4096, 0, 4096), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	s.load_vehicle_from_text(text, path)
	s.set_parking_brake(false); s.set_engine_running(true); s.set_gearbox_mode(0); s.step_exact_substeps(3000)
	var d: Vector3 = s.get_vehicle_direction(); var t := 0; var over := false
	while s.get_speed_kmh() < speed and t < 2500:
		s.set_throttle(1.0); s.set_steering(clampf(d.signed_angle_to(s.get_vehicle_direction(), Vector3.UP) * 3.0, -1, 1), 1); s.step_exact_substeps(20); t += 1
	for i in 600:
		var at := i * 0.01
		s.set_steering(-1.0 if at >= 0.6 and at < 2.2 else 1.0, 2); s.set_throttle(0.0 if at < 0.6 else 1.0); s.step_exact_substeps(20)
		if (s.get_vehicle_up() as Vector3).y < 0.3: over = true; break
	s.free()
	return over

func _initialize() -> void:
	var bad := 0
	for c in [["e36", 80.0], ["k250", 80.0], ["s13", 100.0]]:
		var path := "res://assets/vehicles/kurogane_%s/kurogane_%s_drift.truck" % [c[0], c[0]]
		var text := FileAccess.get_file_as_string(path)
		if text.is_empty(): print("[SKIP] ", path); continue
		var line := RegEx.create_from_string("(?m)^;rixof_side_slide .*\\n").search(text)
		if line == null: bad += 1; print("[FAIL] no ;rixof_side_slide in ", path); continue
		var now := _flick(text, path, c[1]); var before := _flick(text.replace(line.get_string(), ""), path, c[1])
		print("%s %s at %.0f km/h: rolled %s, without the line %s" % ["[FAIL]" if now else "[ok]", c[0], c[1], now, before])
		if now: bad += 1
	print("ALL PASSED" if bad == 0 else "%d FAILED" % bad)
	quit(bad)
