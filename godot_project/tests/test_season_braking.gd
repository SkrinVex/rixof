extends SceneTree

func cfg(file: String) -> String:
	return FileAccess.get_file_as_string("res://assets/config/" + file + ".cfg")

func _initialize():
	var failed := false
	for lite in [0,1]:
		var dry := 0.0
		for winter in [false,true]:
			var sim = ClassDB.instantiate("RoRSimulationNode")
			sim.init_world(cfg("ground_models"), cfg("torque_models"), cfg("inertia_models"))
			sim.load_thermal_config(cfg("engine_thermal"))
			sim.load_custom_terrain(4096,1,4096,Vector3(2048,0,2048),-9.81,2,2,PackedFloat32Array([0,0,0,0]))
			sim.set_winter_mode(winter)
			var path := "res://assets/vehicles/kurogane_k250/kurogane_k250_stock.truck"
			if not sim.load_vehicle_from_text(FileAccess.get_file_as_string(path),path):
				quit(1)
				return
			sim.set_gearbox_mode(0)
			sim.set_physics_detail(lite)
			sim.set_parking_brake(true)
			sim.step_exact_substeps(2000)
			sim.set_engine_running(true)
			sim.set_parking_brake(false)
			for i in 900:
				sim.set_throttle(1.0)
				sim.set_brake(0.0)
				sim.step_simulation(1.0/60)
				if sim.get_speed_kmh() >= 55:
					break
			var v0: float = sim.get_speed_kmh()
			var snapshot: PackedByteArray = sim.capture_world(1)
			var specs := [{"text": FileAccess.get_file_as_string(path), "path": path, "section": ""}]
			var peak := v0
			var p: Vector3 = sim.get_vehicle_position()
			var t: Dictionary = sim.get_chassis_telemetry_for(0)
			for i in 720:
				sim.set_throttle(0.0)
				sim.set_brake(1.0)
				sim.step_simulation(1.0/60)
				peak = maxf(peak,sim.get_speed_kmh())
				if sim.get_speed_kmh() <= 2:
					break
			print("lite=%d winter=%s map=%s wheel=%s v0=%.3f peak=%.3f end=%.3f d=%.3f" % [lite,str(winter),sim.get_ground_model_name_at(p.x,p.z),t.wheels[0].get("ground_model","?"),v0,peak,sim.get_speed_kmh(),p.distance_to(sim.get_vehicle_position())])
			var distance := p.distance_to(Vector3(sim.get_vehicle_position()))
			var surface := "packed_snow" if winter else "asphalt"
			if v0 < 55.0 or sim.get_speed_kmh() > 2.0 or peak > v0 + (0.05 if lite else 0.6) \
					or distance < 8.0 or distance > 30.0 or (winter and distance <= dry + 1.0) \
					or sim.get_ground_model_name_at(p.x, p.z) != surface or t.wheels[0].ground_model != surface:
				failed = true
			if not winter:
				dry = distance
			if not sim.restore_world(snapshot, specs) or absf(v0 - sim.get_speed_kmh()) > 0.1:
				printerr("Could not resume a moving vehicle")
				failed = true
			sim.step_simulation(1.0 / 60)
			if absf(v0 - sim.get_speed_kmh()) > 2.0:
				printerr("Speed changed on resume")
				failed = true
			sim.free()
	quit(1 if failed else 0)
