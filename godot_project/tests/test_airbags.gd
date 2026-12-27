extends SceneTree
## Crash into the same flat barrier with the same seats, with and without the optional modules.
const F82 := "res://assets/vehicles/kurogane_f82/kurogane_f82_street.truck"
const S86 := "res://assets/vehicles/kurogane_s86/kurogane_s86_gt.truck"
const K250 := "res://assets/vehicles/kurogane_k250/kurogane_k250_stock.truck"
const E36 := "res://assets/vehicles/kurogane_e36/kurogane_e36_street.truck"
var failures := 0
var sim: RoRSimulationNode


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func fresh(path: String, text := "", lite := false) -> void:
	if sim != null:
		sim.free()
	sim = RoRSimulationNode.new()
	var cfg := func(n: String) -> String: return FileAccess.get_file_as_string("res://assets/config/%s.cfg" % n)
	sim.init_world(cfg.call("ground_models"), cfg.call("torque_models"), cfg.call("inertia_models"))
	sim.load_custom_terrain(512, 1, 512, Vector3(128, 0.12, 128), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	sim.load_vehicle_from_text(text if text else FileAccess.get_file_as_string(path), path)
	sim.set_physics_detail(1 if lite else 0)
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_gearbox_mode(0)
	sim.set_parking_brake(true)
	sim.spawn_dummy(0, 0, true)
	for i in 60:
		sim.step_simulation(1.0 / 60)
	sim.set_parking_brake(false)
	sim.set_brake(0)


func barrier(distance: float) -> void:
	var wall := sim.get_vehicle_position() + sim.get_vehicle_direction() * distance
	wall.y = 0.0
	sim.add_terrain_collision_box(wall, Vector3.ZERO, Vector3(-1, -1, -10), Vector3(1, 2, 10), Vector3.ZERO, false, false, Vector3.ONE, "concrete")


func crash(path: String, passenger: bool, enabled: bool, lite := false) -> float:
	var text := FileAccess.get_file_as_string(path)
	var label := path.get_file() + (" LITE" if lite else " FULL")
	fresh(path, text if enabled else text.get_slice("\nairbags\n", 0), lite)
	if passenger:
		sim.spawn_dummy(0, 1, true)
	var spec: Dictionary = sim.get_occupants_for(0)
	check(spec.airbags.size() == (2 if enabled else 0) and spec.airbag_errors.is_empty(), label + " module definitions")
	barrier(62.0 if path != K250 else 85.0)
	sim.set_replay_recording(true)
	sim.set_throttle(1.0)
	var peak := 0.0
	var impact := -1
	var closest := 10.0
	var live := 0
	var high := 0.0
	var play_at := 0.0
	var valid := true
	for i in 800:
		sim.step_simulation(1.0 / 60)
		var speed := sim.get_speed_kmh()
		peak = maxf(peak, speed)
		if impact < 0 and peak > 35 and speed < peak * 0.88:
			impact = i
			sim.set_throttle(0.0)
		var bags := sim.get_airbag_states()
		if not bags.is_empty():
			if impact < 0:
				valid = false
			live = bags.size()
			if bags[0].pressure > high:
				high = bags[0].pressure
				play_at = sim.get_replay_info().duration
			for b: Dictionary in bags:
				valid = valid and b.mount.is_finite() and b.age >= 0.0 and b.pressure >= 0.0 and b.pressure <= 1.0
		if impact < 0:
			continue
		var st: Dictionary = sim.get_dummy_states()[0]
		var head: Vector3 = st.frame.affine_inverse() * st.nodes[3]
		if i - impact < 10:
			closest = minf(closest, head.x)
		if i - impact > 84:
			break
	check(impact > 0 and valid, label + " frontal impact at %.1f km/h, closest head x %.3f" % [peak, closest])
	if not enabled:
		check(live == 0, "No modules without an airbags block")
		return closest
	check(live == (2 if passenger else 1) and high > 0.98, label + " occupied seats inflate")
	var spent := sim.get_airbag_states()
	check(not spent.is_empty() and spent[0].pressure == 0.0 and spent[0].age >= 1.0, label + " cloth remains after venting")
	if passenger and not lite:
		sim.set_paused(true)
		var saved := sim.capture_world(1)
		var slots := [{"flex_instances": [], "tire_instances": [], "rim_instances": [], "prop_instances": []}]
		sim.render_replay(0.0, slots, 0, 0)
		check(sim.get_airbag_states().is_empty(), "Rewind before impact")
		sim.render_replay(play_at + 0.02, slots, 0, 0)
		var shown := sim.get_airbag_states()
		check(shown.size() == 2 and shown[0].pressure > 0.6, "Replay the opening")
		sim.end_replay_view()
		check(sim.capture_world(1) == saved, "Playback leaves physics untouched")
		check(sim.restore_world(saved, [{"text": text, "path": path, "section": ""}]), "Restore crash snapshot")
		var restored := sim.get_airbag_states()
		check(restored.size() == 2 and restored[0].pressure == 0.0, "Saving preserves spent modules")
	sim.reset_vehicle()
	check(sim.get_airbag_states().is_empty(), label + " reset packs the bags again")
	return closest


func _initialize() -> void:
	var base := FileAccess.get_file_as_string(F82).get_slice("\nairbags\n", 0)
	var good := "bag driver -0.177 0.873 0.371 20 0.46 0.46 0.305\n"
	fresh(F82, base + "\nairbags\nthreshold nan\n" + good + good + "bag ghost 0 0 0 0 .4 .4 .2\nbag front 0 0 0 0 .4 .4 -1\nend\nairbags\nend\n")
	var cfg := sim.get_occupants_for(0)
	check(cfg.airbags.size() == 1 and cfg.airbag_errors.size() == 5 and cfg.seats.size() == 4, "Invalid lines and duplicate blocks are isolated")
	fresh(E36)
	check(sim.get_occupants_for(0).airbags.is_empty(), "Older car is not retrofitted")
	fresh(S86)
	sim.move_active_vehicle(Vector3(0, 0.85, 0), 0.0, true)
	for i in 90:
		sim.step_simulation(1.0 / 60)
	sim.set_throttle(1.0)
	for i in 500:
		sim.step_simulation(1.0 / 60)
		if sim.get_speed_kmh() >= 65.0:
			break
	var speed := sim.get_speed_kmh()
	sim.set_throttle(0.0)
	sim.set_brake(1.0)
	for i in 240:
		sim.step_simulation(1.0 / 60)
	check(speed >= 60 and sim.get_airbag_states().is_empty(), "Landing and emergency braking do not trigger airbags")
	var unprotected := crash(F82, true, false)
	var protected := crash(F82, true, true)
	check(protected > unprotected + 0.02, "The cushion reduces forward head travel by %.1f cm" % ((protected - unprotected) * 100.0))
	crash(S86, false, true)
	crash(K250, false, true, true)
	sim.free()
	print("Airbag failures ", failures)
	quit(1 if failures else 0)
