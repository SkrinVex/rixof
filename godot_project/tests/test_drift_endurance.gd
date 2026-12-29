extends SceneTree
## RIXOF_TEST_PROFILE=1 XDG_DATA_HOME=$(mktemp -d) godot4 --headless --fixed-fps 50 --path godot_project -s tests/test_drift_endurance.gd
## One render frame per 40 full 0.5 ms substeps. Exercise the actual driver, seat and final camera transform.

var game: Main
var sim: RoRSimulationNode
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func select_car(car: String) -> bool:
	for i in game.VEHICLE_CATALOG.size():
		var configs: Array = game.VEHICLE_CATALOG[i].configs
		for j in configs.size():
			if str(configs[j].path).ends_with("/kurogane_%s_drift.truck" % car):
				game.selected_vehicle_idx = i
				game.selected_config_idx = j
				return true
	return false


func load_driver() -> void:
	game._load_initial_vehicle()
	game._set_app_state(Main.AppState.PLAYING)
	game.set_dynamic_fpv_camera(true)
	game.cameras.set_driver_eyes(true)
	game.cameras.select({"mode": Main.View.COCKPIT, "index": 0, "eyes": true})
	sim.set_paused(false)
	sim.set_gearbox_mode(0)
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	sim.set_brake(0.0)


func step() -> void:
	sim.step_exact_substeps(40)
	game._update_all_dummy_visuals()
	game._update_camera(0.02)


func drive(car: String, tc: bool, rough: bool) -> void:
	var label := "%s TC=%s rough=%s" % [car, tc, rough]
	var n := 513 if rough else 2
	var heights := PackedFloat32Array()
	heights.resize(n * n)
	if rough:
		for z in n:
			for x in n:
				heights[z * n + x] = 0.055 * sin(x * 0.65) * cos(z * 0.87) + (0.075 if x % 21 == 0 else 0.0)
	check(sim.load_custom_terrain(256, 1, 256, Vector3(128, 0.3, 128), -9.81, n, n, heights), label + " terrain")
	sim.set_terrain_ground_map(2, 2, PackedByteArray([0, 0, 0, 0]), PackedStringArray(["asphalt"]))
	load_driver()
	if sim.get_drivetrain_state().tc != tc:
		sim.toggle_traction_control()
	check(sim.get_drivetrain_state().tc == tc and sim.get_wheel_count() == 4, label + " drivetrain")
	var prev_dir := sim.get_vehicle_direction()
	var yaw_sum := 0.0
	var slide_frames := 0
	var peak_yaw := 0.0
	var tracking := 0
	var peak_temp := 0.0
	var peak_roll := 0.0
	var detached := false
	var broken := 0
	var prev_eye := Vector3.ZERO
	var prev_step := Vector3.ZERO
	var prev_basis := Basis.IDENTITY
	var prev_turn := Vector3.ZERO
	var worst_eye := 0.0
	var worst_turn := 0.0
	var rms_eye := 0.0
	var rms_turn := 0.0
	var seated := true
	for f in range(-25, 800):
		if f == 0:
			sim.set_throttle(1.0)
			sim.set_steering(-1.0, 2)
		if f >= 500 and f % 50 == 0:
			sim.set_steering(1.0 if f % 100 == 0 else -1.0, 2)
		step()
		var tel := sim.get_chassis_telemetry_for(0)
		var info := sim.get_telemetry_dict()
		peak_temp = maxf(peak_temp, info.clutch_temp_c)
		peak_roll = maxf(peak_roll, absf(tel.roll_deg))
		broken = maxi(broken, tel.broken_beams)
		for w in tel.wheels:
			detached = detached or w.detached
		var dir := sim.get_vehicle_direction()
		if f >= 0 and f < 500:
			yaw_sum += prev_dir.signed_angle_to(dir, Vector3.UP)
			if absf(tel.slip_angle_deg) >= 12.0 and tel.speed_kmh > 8.0:
				slide_frames += 1
				if tel.slip_angle_deg * game.dynamic_cockpit_cam.yaw_offset < 0:
					tracking += 1
			peak_yaw = maxf(peak_yaw, absf(game.dynamic_cockpit_cam.yaw_offset))
		prev_dir = dir
		var fpv := sim.get_first_person_camera(0)
		var frame := Basis.looking_at(fpv.forward, fpv.up)
		# Live dynamic FPV uses the cabin anchor. The raw seat node can
		# oscillate independently of the view during a sustained slide.
		var eye: Vector3 = frame.inverse() * (game.camera.global_position - fpv.anchor_pos)
		var movement := eye - prev_eye
		var turn := (prev_basis.inverse() * game.camera.global_basis).get_euler()
		if f >= 100 and f < 500:
			seated = seated and not game._dummy_rigs.is_empty() and game.occupants.fallen_driver(game._dummy_cached_states, 0).is_empty()
			var angular_change := rad_to_deg(turn.distance_to(prev_turn))
			var shake := movement.distance_to(prev_step) * 1000.0
			worst_turn = maxf(worst_turn, angular_change)
			worst_eye = maxf(worst_eye, shake)
			rms_turn += angular_change * angular_change
			rms_eye += shake * shake
		prev_basis = game.camera.global_basis
		prev_turn = turn
		prev_eye = eye
		prev_step = movement
	print("INFO %s turns=%.2f slide=%.2fs yaw=%.1f roll=%.1f temperature=%.1f broken=%d detached=%s" % [
		label, yaw_sum / TAU, slide_frames * 0.02, rad_to_deg(peak_yaw), peak_roll, peak_temp, broken, detached])
	# Second differences of the final view at 50 Hz distinguish a steady turn
	# from jitter. Measure translation relative to the moving seat in mm.
	var angle_rms := sqrt(rms_turn / 400.0)
	var eye_rms := sqrt(rms_eye / 400.0)
	print("INFO %s angle RMS/max=%.3f/%.3f deg, eye RMS/max=%.3f/%.3f mm" % [
		label, angle_rms, worst_turn, eye_rms, worst_eye])
	check(absf(yaw_sum) >= TAU and slide_frames >= 50, label + " full donuts with sustained sideslip")
	check(not detached and broken == 0 and peak_roll < 25.0, label + " wheels and suspension intact")
	check(peak_temp < 220.0, label + " no clutch fade")
	check(seated and tracking > slide_frames * 0.6 and peak_yaw > deg_to_rad(25), label + " driver eyes track slide")
	check(angle_rms < 0.16 and eye_rms < 0.7 and worst_turn < 0.8 and worst_eye < 2.0, label + " stable view")


func crash_with_driver(car: String, thrown: bool) -> void:
	var label := car + (" ejected" if thrown else " limp in seat")
	check(sim.load_custom_terrain(1024, 1, 1024, Vector3(512, 0.3, 512), -9.81, 2, 2,
		PackedFloat32Array([0, 0, 0, 0])), label + " lane")
	load_driver()
	sim.step_exact_substeps(1000)
	game._update_all_dummy_visuals()
	var drivers := game._dummy_cached_states.filter(func(st): return st.actor_idx == 0 and st.seat_slot == 0)
	if drivers.size() != 1:
		check(false, label + " missing driver")
		return
	var id := int(drivers[0].id)
	sim.set_dummy_stay_in_cabin(id, not thrown)
	sim.set_throttle(1.0)
	for i in 700:
		step()
		if sim.get_speed_kmh() >= 122.0:
			break
	var d := sim.get_vehicle_direction().slide(Vector3.UP).normalized()
	var wall := sim.get_vehicle_position() + d * 5.0
	wall.y = 0.0
	sim.add_terrain_collision_box(wall, Vector3(0, rad_to_deg(atan2(d.x, d.z)), 0),
		Vector3(-6, -1, 0), Vector3(6, 2.5, 1), Vector3.ZERO, false, false, Vector3.ONE, "concrete")
	sim.set_throttle(0.0)
	var intermediate := false
	for i in 100:
		step()
		intermediate = intermediate or (game.occupants._fall > 0 and game.occupants._fall < 1)
	var st := game.occupants.fallen_driver(game._dummy_cached_states, 0)
	check(not st.is_empty() and st.ejected == thrown and intermediate, label + " smooth handoff")
	if not st.is_empty():
		var dist := game.camera.global_position.distance_to(game._dummy_rigs[id].eye_position())
		var alignment := (-game.camera.global_basis.z).dot(st.head_fwd.normalized())
		check(dist < 0.15 and alignment > 0.95, label + " follows head, error %.3f m" % dist)
	sim.reset_vehicle()
	step()
	check(game.occupants._fall == 0.0, label + " returns to seat on reset")


func _run() -> void:
	if OS.get_environment("RIXOF_TEST_PROFILE") != "1" or FileAccess.file_exists(Main.SETTINGS_CFG_PATH):
		push_error("Use an isolated test profile")
		quit(1)
		return
	game = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	while not game._startup_ready:
		await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	game.set_process(false)
	game.traffic.enabled = false
	sim = game.sim_node
	await process_frame
	for car in ["f82", "e36"]:
		if not select_car(car):
			check(false, car + " missing")
			continue
		for rough in [false, true]:
			for tc in [true, false]:
				drive(car, tc, rough)
				await process_frame
		for thrown in [true, false]:
			crash_with_driver(car, thrown)
			await process_frame
	print("DRIFT ENDURANCE failures=%d" % failures)
	quit(1 if failures else 0)
