extends SceneTree
## Street cars keep to their lane on a flat road at full and at part throttle with nobody steering.
var failures := 0


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func cfg(n: String) -> String:
	return FileAccess.get_file_as_string("res://assets/config/%s.cfg" % n)


func _initialize() -> void:
	for car in ["s86/kurogane_s86_gt", "s13/kurogane_s13_street", "e36/kurogane_e36_street", "f82/kurogane_f82_street", "k250/kurogane_k250_stock"]:
		var path := "res://assets/vehicles/kurogane_%s.truck" % car
		if not FileAccess.file_exists(path):
			continue
		for gas in [1.0, 0.7]:
			var s = ClassDB.instantiate("RoRSimulationNode")
			s.init_world(cfg("ground_models"), cfg("torque_models"), cfg("inertia_models"))
			s.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
			s.load_vehicle_from_text(FileAccess.get_file_as_string(path), path)
			s.set_parking_brake(true)
			s.set_engine_running(true)
			s.step_exact_substeps(2000)
			s.set_parking_brake(false)
			var from: Vector3 = s.get_vehicle_position()
			var ahead: Vector3 = -s.get_cabin_mount_for(0, Vector3.ZERO).transform.basis.z
			var right := Vector3(-ahead.z, 0, ahead.x).normalized()
			s.set_throttle(gas)
			var side := 0.0
			for i in 100:
				s.step_exact_substeps(200)
				side = maxf(side, absf((s.get_vehicle_position() - from).dot(right)))
			check(side < 12.0 and s.get_speed_kmh() > 60.0, "%s gas %.1f: %.1f m aside at %d km/h" % [car.get_file(), gas, side, s.get_speed_kmh()])
			s.free()
	print("STRAIGHT LINE: %d failures" % failures)
	quit(1 if failures else 0)
