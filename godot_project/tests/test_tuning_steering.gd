extends SceneTree

func cfg(file: String) -> String:
	return FileAccess.get_file_as_string("res://assets/config/" + file + ".cfg")


func _initialize() -> void:
	var failed := false
	for lite in [0, 1]:
		var last_peak := 0.0
		var last_state := 1.0
		for scale in [0.7, 1.0, 1.2]:
			var sim = ClassDB.instantiate("RoRSimulationNode")
			sim.init_world(cfg("ground_models"), cfg("torque_models"), cfg("inertia_models"))
			sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
			var path := "res://assets/vehicles/kurogane_s86/kurogane_s86_gt.truck"
			if not sim.load_vehicle_from_text(FileAccess.get_file_as_string(path), path):
				sim.free()
				quit(1)
				return
			sim.set_physics_detail(lite)
			sim.set_vehicle_handling({"steering_lock": scale, "steering_return": scale})
			sim.set_parking_brake(true)
			for i in 60:
				sim.step_simulation(1.0 / 60)
			sim.set_steering(1.0, 2)
			for i in 60:
				sim.step_simulation(1.0 / 60)
			var values: Dictionary = sim.get_chassis_telemetry_for(0)
			var peak := 0.0
			for w in values.wheels:
				peak = maxf(peak, absf(w.steer_deg))
			sim.set_steering(0.0, 2)
			for i in 10:
				sim.step_simulation(1.0 / 60)
			var state := absf(sim.get_chassis_telemetry_for(0).steer_input)
			print("lite=%d scale=%.2f max_angle=%.3f remaining=%.3f" % [lite, scale, peak, state])
			if not is_finite(peak) or not is_finite(state) or peak <= last_peak + 1 or state >= last_state - 0.02:
				failed = true
			last_peak = peak
			last_state = state
			sim.free()
	quit(1 if failed else 0)
