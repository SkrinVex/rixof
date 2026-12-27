extends SceneTree
# The replay shows what was there to see: lamps, beams, hazards, dirt, smoke, skid marks, the hour. And dirt on the lamps
# takes light away until a reset.

var failures := 0
var game: Main
var sim: RoRSimulationNode


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func _initialize() -> void:
	_run.call_deferred()


## Where the box of the dirt is. Not its origin: that is far away and shows the tiniest turn.
func _pose() -> Array:
	var t := sim.get_dirt_pose_for(0)
	return [t.basis.x, t.basis.y, t.basis.z, t * sim.get_vehicle_position_for(0)]


func _look() -> Dictionary:
	var look := {"light": sim.get_light_state_for(0), "beams": sim.get_headlight_beams_for(0), "dirt": sim.get_dirt_revision_for(0), "pose": _pose(),
		"dash": sim.get_dash_lamps_for(0), "emitters": sim.get_lamp_emitters_for(0), "mirrors": sim.get_videocameras_for(0), "hour": game.time_hours,
		"spots": game._headlight_spots.map(func(l: SpotLight3D) -> Array: return [l.light_energy, l.spot_range, l.global_transform] if l.visible else [])}
	if look.dirt == 0:
		look.erase("pose")
	return look


func _same(a: Variant, b: Variant, slack := 0.03) -> bool:
	if a is Dictionary:
		return a.size() == b.size() and a.keys().all(func(k: Variant) -> bool: return b.has(k) and _same(a[k], b[k], slack))
	if a is Array or a is PackedFloat32Array:
		return a.size() == b.size() and range(a.size()).all(func(i: int) -> bool: return _same(a[i], b[i], slack))
	if a is Transform3D:
		return a.origin.distance_to(b.origin) < slack and _same(a.basis.x, b.basis.x, slack) and _same(a.basis.y, b.basis.y, slack) and _same(a.basis.z, b.basis.z, slack)
	if a is Vector3:
		return a.distance_to(b) < slack
	if a is float:
		return absf(a - b) <= maxf(slack, 0.02 * absf(a))
	return a == b


func _suspension() -> PackedVector3Array:
	var result := PackedVector3Array()
	var visuals: Dictionary = game.vehicle_slots[0].suspension_visuals
	var root_pos: Vector3 = (visuals.root as Node3D).global_position
	for wheel in visuals.wheels:
		result.append(root_pos + (wheel.get("xf_caliper", Transform3D.IDENTITY) as Transform3D).origin)
	for shock in visuals.shocks:
		result.append(root_pos + (shock.get("xf_upper", Transform3D.IDENTITY) as Transform3D).origin)
	return result


func _drive(seconds: float, moments: Array) -> void:
	for i in roundi(seconds * 30.0):
		sim.set_throttle(1.0)
		sim.step_simulation(1.0 / 30.0)
		game._update_all_vehicle_visuals()
		game.tire_effects.update_effects(sim, 1.0 / 30.0)
		game._mud.update(1.0 / 30.0)
		game._update_road_headlights()
		if i % 24 == 23:
			var look := _look()
			look.at = sim.get_replay_info().clock
			look.suspension = _suspension()
			look.puffs = game.tire_effects._puffs.size()
			look.clods = game.tire_effects._clods.size()
			moments.append(look)


func _run() -> void:
	game = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	while not game._startup_ready:
		await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	sim = game.sim_node
	for i in game.VEHICLE_CATALOG.size():
		for j in game.VEHICLE_CATALOG[i].configs.size():
			if str(game.VEHICLE_CATALOG[i].configs[j].path).ends_with("kurogane_f82_street.truck"):
				game.selected_vehicle_idx = i
				game.selected_config_idx = j
	await game._load_selected_terrain()
	game._load_initial_vehicle()
	game.light_dynamic_headlights = true
	game._set_app_state(Main.AppState.PLAYING)
	game.replay.enabled = true
	game.replay.state_changed()
	game.set_process(false)
	game.set_physics_process(false)
	game.show_time(21.5)
	sim.set_parking_brake(false)
	sim.set_engine_running(true)
	sim.set_gearbox_mode(0)
	sim.set_headlight_mode(1)
	sim.set_blinker_mode(3)
	sim.toggle_traction_control()
	game.tire_effects.set_smoke_quality(2)
	sim.step_exact_substeps(2000)
	var ahead: Vector3 = sim.get_vehicle_position() + sim.get_vehicle_direction() * 30.0
	sim.set_mud(PackedFloat32Array([ahead.x, ahead.z, 22, 22, 0.25, 0.25]))
	game._mud._build()

	var moments := []
	await _drive(3.2, moments)
	game.show_time(22.5)
	sim.set_headlight_mode(2)
	await _drive(4.0, moments)

	var clean: Dictionary = moments[0]
	var dirty: Dictionary = moments[-1]
	print("clarity ", clean.beams.clarity, " -> ", dirty.beams.clarity, "; rear ", clean.light.rear_health, " -> ", dirty.light.rear_health)
	check(clean.dirt == 0 and _same(clean.beams.clarity[0], 1.0, 0.001), "Clean lamps give all their light")
	check(dirty.dirt != 0 and dirty.beams.clarity[0] < 0.75 and dirty.beams.clarity[0] >= 0.2, "Mud on the headlights takes light away, not all of it")
	check(dirty.light.rear_health < 0.9 and dirty.light.rear_health > 0.3, "Mud on the tail lamps too")
	sim.set_headlight_mode(1)
	game._update_road_headlights()
	check(game._headlight_spots[0].light_energy < 0.9 * clean.spots[0][0] and game._headlight_spots[0].spot_range < 0.95 * clean.spots[0][1], "The beam is weaker and shorter")

	# Now everything looks different.
	sim.set_headlights(false)
	sim.set_blinker_mode(0)
	sim.step_simulation(1.0 / 30.0)
	game.show_time(12.0)
	game._update_all_vehicle_visuals()
	game._update_road_headlights()
	var live := _look()
	var world: PackedByteArray = sim.capture_world(1)
	game._set_app_state(Main.AppState.PAUSED)
	var replay = game.replay
	replay.open()
	replay._pause()
	check(replay.active, "The replay opens")
	var wrong := {}
	var late := 0
	var blinks := 0
	var phases := {}
	var max_error := 0.0
	for look: Dictionary in moments:
		replay.seek(look.at - replay._clip_start)
		var shown := _look()
		var suspension := _suspension()
		for i in suspension.size():
			max_error = maxf(max_error, suspension[i].distance_to(look.suspension[i]))
		phases[look.light.blinker_phase] = true
		# There are twenty samples a second: a picture of the dirt that came with the last step may be shown one sample later.
		if shown.dirt == look.dirt - 1:
			late += 1
			for part: String in ["dirt", "light", "beams", "spots", "emitters"]:
				shown.erase(part)
		# So may a blinker that switched since the last sample; but the next sample must have it.
		elif shown.light.blinker_phase != look.light.blinker_phase:
			replay.seek(look.at - replay._clip_start + 1.0 / sim.get_replay_info().rate)
			if _look().light.blinker_phase == look.light.blinker_phase:
				blinks += 1
				for part: String in ["light", "dash", "emitters"]:
					shown.erase(part)
			replay.seek(look.at - replay._clip_start)
		for part: String in shown:
			if not _same(look[part], shown[part]):
				wrong[part] = [look[part], shown[part]]
		var view: Node3D = replay._effects_view
		if absi(view._puffs.size() - look.puffs) > 4 + look.puffs / 8:
			wrong["puffs"] = [look.puffs, view._puffs.size()]
		if absi(view._clods.size() - look.clods) > 4 + look.clods / 8:
			wrong["clods"] = [look.clods, view._clods.size()]
	for part: String in wrong:
		print("  ", part, " ", str(wrong[part]).left(600))
	check(wrong.is_empty() and late <= 2 and blinks <= 1, "%d moments look the same in the replay" % moments.size())
	check(not moments[0].suspension.is_empty() and max_error < 0.25, "Replay calipers and shocks follow the recorded car, max error %.3f m" % max_error)
	check(phases.size() == 2, "Hazards blink in it")
	print("puffs ", moments.map(func(m: Dictionary) -> int: return m.puffs), " clods ", moments.map(func(m: Dictionary) -> int: return m.clods))
	check(moments.any(func(m: Dictionary) -> bool: return m.clods > 5), "Mud was thrown up")
	check(game.vehicle_slots[0].has("dirt"), "The dirt is drawn")
	replay.seek(moments[0].at - replay._clip_start)
	check(not game.vehicle_slots[0].has("dirt"), "Before the bog the car is clean again")
	replay.close()
	game._update_road_headlights()
	check(world == sim.capture_world(1), "The world is as it was")
	var after := _look()
	for part: String in live:
		if not _same(live[part], after[part], 0.0005):
			check(false, "After the replay the present is back: %s %s" % [part, str([live[part], after[part]]).left(400)])
	game._set_app_state(Main.AppState.PLAYING)
	sim.set_headlight_mode(1)
	sim.reset_vehicle()
	sim.step_exact_substeps(200)
	check(sim.get_dirt_revision_for(0) == 0 and _same(sim.get_headlight_beams_for(0).clarity[0], 1.0, 0.001), "A reset cleans the lamps")
	print("ALL PASSED" if failures == 0 else "%d FAILED" % failures)
	quit(failures)
