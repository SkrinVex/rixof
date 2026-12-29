extends SceneTree
## Automated tests for Dynamic First-Person Camera ("Классическая" vs "Динамическая").
## Verifies:
##  1. Unit physics of DynamicCockpitCam (accel/brake G-force head shift & pitch, cornering look-to-apex,
##     drift slip-angle gaze, vertical bump spring clamp, speed FOV, manual look fade, pause freeze, teleport reset).
##  2. Settings UI segmented selector (FpvCameraStyle: Classic / Dynamic) in Camera tab, default Classic,
##     switching & ConfigFile persistence.
##  3. Live runtime integration in BOTH "Камера салона" (driver_eyes=false) and "Глазами водителя" (driver_eyes=true).
##  4. Driver fall / ejection handoff (fallen_driver + fall_share) remains 100% intact in Dynamic mode!

const DynamicCockpitCam := preload("res://scripts/main/DynamicCockpitCam.gd")

var _checks := 0
var _fails := 0

func _check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("[PASS] %s" % msg)
	else:
		_fails += 1
		printerr("[FAIL] %s" % msg)

func _wait_frames(n: int) -> void:
	for _i in range(n):
		await process_frame

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	# =========================================================================
	# PART 1: Pure unit verification of DynamicCockpitCam kinematics & bounds
	# =========================================================================
	var dyn := DynamicCockpitCam.new()
	var fwd := Vector3(0.0, 0.0, -1.0)
	var up := Vector3.UP
	var right := fwd.cross(up).normalized() # (1, 0, 0)

	# 1a. Hard forward acceleration -> head pulls BACK (z < 0), chin lifts (pitch < 0), FOV widens at speed
	var pos := Vector3.ZERO
	var v_fwd := 0.0
	for _i in range(30):
		v_fwd += 10.0 * 0.016 # 10 m/s^2 (~1G launch)
		pos += fwd * (v_fwd * 0.016)
		dyn.update(0, pos, fwd, right, up, 0.016, 0.0, 1.0, false)
	_check(dyn.pos_offset.z < -0.015, "Hard launch pulls head back inside cabin (z=%.4f)" % dyn.pos_offset.z)
	_check(dyn.pitch_offset < -0.01, "Hard launch lifts chin slightly (pitch=%.4f)" % dyn.pitch_offset)
	_check(dyn.pos_offset.z >= DynamicCockpitCam.MAX_POS_Z_BACK - 0.001, "Head pullback clamped safely inside headrest (z=%.4f)" % dyn.pos_offset.z)

	# High-speed cruise (45 m/s = 162 km/h) -> speed-sensitive FOV increases smoothly
	for _i in range(50):
		pos += fwd * (45.0 * 0.016)
		dyn.update(0, pos, fwd, right, up, 0.016, 0.0, 1.0, false)
	_check(dyn.fov_delta > 3.5 and dyn.fov_delta <= DynamicCockpitCam.MAX_SPEED_FOV, "Highway speed (162 km/h) widens cockpit FOV smoothly (+%.2f deg)" % dyn.fov_delta)

	# 1b. Hard braking -> head shifts FORWARD (z > 0), nose dips (pitch > 0)
	var v_brk := 35.0
	for _i in range(25):
		v_brk = maxf(0.0, v_brk - 12.0 * 0.016)
		pos += fwd * (v_brk * 0.016)
		dyn.update(0, pos, fwd, right, up, 0.016, 0.0, 1.0, false)
	_check(dyn.pos_offset.z > 0.015, "Hard braking shifts head forward (z=%.4f)" % dyn.pos_offset.z)
	_check(dyn.pitch_offset > 0.01, "Hard braking pitches view slightly downward (pitch=%.4f)" % dyn.pitch_offset)
	_check(dyn.pos_offset.z <= DynamicCockpitCam.MAX_POS_Z_FWD + 0.001, "Head forward shift clamped safely away from windshield (z=%.4f)" % dyn.pos_offset.z)

	# 1c. Left cornering + drift slip -> look-to-apex turns gaze, lateral G shifts head
	dyn.reset()
	var yaw_car := 0.0
	pos = Vector3.ZERO
	for _i in range(35):
		yaw_car += 0.9 * 0.016 # turning LEFT (+yaw around +Y)
		var cfwd := Vector3(-sin(yaw_car), 0.0, -cos(yaw_car)).normalized()
		var cright := cfwd.cross(up).normalized()
		pos += cfwd * (22.0 * 0.016)
		dyn.update(0, pos, cfwd, cright, up, 0.016, 0.0, 1.0, false)
	_check(dyn.yaw_offset > 0.08, "Left cornering turns gaze into apex (yaw=+%.3f rad)" % dyn.yaw_offset)
	_check(absf(dyn.pos_offset.x) > 0.012 and absf(dyn.pos_offset.x) <= DynamicCockpitCam.MAX_POS_X + 0.001, "Cornering applies clamped lateral G head sway (x=%.4f)" % dyn.pos_offset.x)
	_check(absf(dyn.roll_offset) > 0.015 and absf(dyn.roll_offset) <= DynamicCockpitCam.MAX_LOOK_ROLL + 0.001, "Cornering applies subtle head roll (roll=%.4f rad)" % dyn.roll_offset)

	# 1d. Drift slip-angle look: car nose straight, sliding RIGHT (+right) -> eyes look RIGHT (yaw < 0)
	dyn.reset()
	pos = Vector3.ZERO
	for _i in range(35):
		pos += (fwd * 18.0 + right * 9.0) * 0.016
		dyn.update(0, pos, fwd, right, up, 0.016, 0.0, 1.0, false)
	_check(dyn.yaw_offset < -0.12, "Rightward drift slip turns eyes toward velocity vector (yaw=%.3f rad)" % dyn.yaw_offset)

	# 1e. Manual look-around fades look-to-apex smoothly so player look/lean-out is never fought
	var yaw_before_manual := dyn.yaw_offset
	for _i in range(35):
		pos += (fwd * 18.0 + right * 9.0) * 0.016
		dyn.update(0, pos, fwd, right, up, 0.016, 1.4, 1.0, false)
	_check(absf(dyn.yaw_offset) < absf(yaw_before_manual) * 0.15, "Manual look-around fades dynamic look-to-apex (%.3f -> %.3f)" % [yaw_before_manual, dyn.yaw_offset])

	# 1f. Vertical bump impulse + pause freeze + teleport reset
	dyn.reset()
	pos = Vector3.ZERO
	dyn.update(0, pos, fwd, right, up, 0.016, 0.0, 1.0, false)
	pos += Vector3(0.0, 0.08, 0.0) # sharp curb kick upward
	dyn.update(0, pos, fwd, right, up, 0.016, 0.0, 1.0, false)
	pos += Vector3(0.0, 0.04, 0.0)
	dyn.update(0, pos, fwd, right, up, 0.016, 0.0, 1.0, false)
	_check(dyn.pos_offset.y >= DynamicCockpitCam.MAX_POS_Y_DN - 0.001 and dyn.pos_offset.y <= DynamicCockpitCam.MAX_POS_Y_UP + 0.001, "Vertical curb jolt clamped within roof/seat bounds (y=%.4f)" % dyn.pos_offset.y)
	var saved_off := dyn.pos_offset
	dyn.update(0, pos, fwd, right, up, 0.0, 0.0, 1.0, false) # paused
	_check(dyn.pos_offset.is_equal_approx(saved_off), "Paused physics (sim_dt=0) freezes dynamic camera pose cleanly")
	dyn.update(0, pos + Vector3(50.0, 0.0, 0.0), fwd, right, up, 0.016, 0.0, 1.0, false) # teleport
	_check(dyn.pos_offset.length() < 0.001 and absf(dyn.yaw_offset) < 0.001, "Teleport / vehicle reset clears dynamic camera cleanly without spikes")

	# 1g. High-speed straight-line cruise (250 km/h = 69.44 m/s) with severe mobile frame-time jitter
	# (20..65 FPS, mismatched async prev_dt vs render_dt): ZERO forward/back surge, ZERO pitch twitch!
	dyn.reset()
	pos = Vector3.ZERO
	var v_cruise := fwd * 69.44
	var sim_clk := 0.0
	var jitter_dts := [0.045, 0.028, 0.052, 0.031, 0.047, 0.022, 0.049, 0.034]
	var prev_phys := 0.033
	var max_abs_z := 0.0
	var max_abs_pitch := 0.0
	var fov_jitter := 0.0
	var fov_nonmono := false
	var prev_fov := -1.0
	for i in range(64):
		var render_dt: float = jitter_dts[i % jitter_dts.size()]
		# Async physics moves pos by PREVIOUS frame's clamped dt (<= 0.05s), NOT render_dt!
		var actual_phys := minf(prev_phys, 0.05)
		pos += v_cruise * actual_phys
		sim_clk += actual_phys
		prev_phys = render_dt
		dyn.update(0, pos, fwd, right, up, render_dt, 0.0, 1.0, false, v_cruise, actual_phys, sim_clk)
		if prev_fov >= 0.0 and dyn.fov_delta < prev_fov - 1e-4:
			fov_nonmono = true
		if i >= 12:
			max_abs_z = maxf(max_abs_z, absf(dyn.pos_offset.z))
			max_abs_pitch = maxf(max_abs_pitch, absf(dyn.pitch_offset))
		if i >= 40 and prev_fov >= 0.0:
			fov_jitter = maxf(fov_jitter, absf(dyn.fov_delta - prev_fov))
		prev_fov = dyn.fov_delta
	_check(max_abs_z < 0.0005, "250 km/h straight cruise with 20-45 FPS async jitter has zero fore/aft surge (max_z=%.6fm)" % max_abs_z)
	_check(max_abs_pitch < 0.0005, "250 km/h straight cruise with async jitter has zero pitch twitch (max_pitch=%.6f rad)" % max_abs_pitch)
	_check((not fov_nonmono) and fov_jitter < 0.01, "250 km/h straight cruise FOV is monotonic and rock steady (nonmono=%s, max_dfov=%.5f deg)" % [str(fov_nonmono), fov_jitter])

	# =========================================================================
	# PART 2: Full Main scene + Settings UI + Persistence + Driver Eyes & Fall
	# =========================================================================
	var scene: PackedScene = load("res://scenes/Main.tscn")
	var game := scene.instantiate()
	root.add_child(game)
	await _wait_frames(8)
	if game.boot_splash != null and game.boot_splash.has_method("skip_immediately"):
		game.boot_splash.skip_immediately()
	if game.hardware_notice != null and game.hardware_notice.has_method("skip_immediately"):
		game.hardware_notice.skip_immediately()
	await _wait_frames(4)

	var sim = game.sim_node
	sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))
	sim.set_terrain_ground_map(2, 2, PackedByteArray([0, 0, 0, 0]), PackedStringArray(["asphalt"]))
	game._load_initial_vehicle()
	game._set_app_state(Main.AppState.PLAYING)
	sim.set_paused(false)
	await _wait_frames(6)

	# 2a. Default is Classic (false) and Settings UI row exists in Camera tab
	_check(game.camera_dynamic_fpv == false, "Default first-person camera style is Classic (camera_dynamic_fpv=false)")
	var fpv_row: Node = game.tab_camera.get_node_or_null("FpvCameraStyle") if game.tab_camera != null else null
	_check(fpv_row != null, "Settings -> Camera contains FpvCameraStyle segmented row")
	_check(game._fpv_cam_style_buttons.size() == 2, "FpvCameraStyle has 2 segmented buttons (Classic & Dynamic)")
	_check(game._fpv_cam_style_hint != null and game._fpv_cam_style_hint.visible, "FpvCamStyleHint is visible inside Camera settings tab")

	# 2b. Pressing Dynamic button enables dynamic FPV and saves to ConfigFile
	if game._fpv_cam_style_buttons.size() == 2:
		game._fpv_cam_style_buttons[1].emit_signal("pressed")
	await _wait_frames(2)
	_check(game.camera_dynamic_fpv == true, "Clicking Dynamic button enables camera_dynamic_fpv")
	var cfg := ConfigFile.new()
	var err := cfg.load(Main.SETTINGS_CFG_PATH)
	_check(err == OK and bool(cfg.get_value("camera", "dynamic_fpv", false)) == true, "camera/dynamic_fpv persists in settings ConfigFile")

	# 2c. Live driving in "Глазами водителя" (driver_eyes=true, View.COCKPIT, cockpit_index=0)
	game.occupants.driver_enabled = true
	game.cameras.set_driver_eyes(true)
	game.cameras.select({"mode": Main.View.COCKPIT, "index": 0, "eyes": true})
	await _wait_frames(4)
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	sim.set_throttle(1.0)
	sim.set_steering(0.45)
	var saw_dyn_motion := false
	var peak_yaw := 0.0
	var peak_pos := 0.0
	var peak_fov := 0.0
	for f in range(120):
		sim.set_throttle(1.0)
		sim.set_steering(0.0 if f < 55 else 0.75)
		sim.step_exact_substeps(35)
		await process_frame
		peak_yaw = maxf(peak_yaw, absf(game.dynamic_cockpit_cam.yaw_offset))
		peak_pos = maxf(peak_pos, game.dynamic_cockpit_cam.pos_offset.length())
		peak_fov = maxf(peak_fov, game.dynamic_cockpit_cam.fov_delta)
		if peak_yaw > 0.03 and peak_pos > 0.012:
			saw_dyn_motion = true
	_check(saw_dyn_motion, "Dynamic Eyes camera responds live during acceleration & cornering (peak_yaw=%.3f, peak_pos=%.4f, peak_fov=+%.2f)" % [peak_yaw, peak_pos, peak_fov])

	# 2d. Switch back to Classic -> camera FOV returns cleanly to base camera_fov_cockpit
	game.set_dynamic_fpv_camera(false)
	await _wait_frames(3)
	_check(absf(game.camera.fov - clampf(game.camera_fov_cockpit, 50.0, 115.0)) < 0.05, "Classic mode uses exact static cockpit FOV (%.2f)" % game.camera.fov)

	# 2e. Dynamic mode + unbuckled driver ejection / fall handoff stays 100% intact!
	game.set_dynamic_fpv_camera(true)
	await _wait_frames(3)
	var fpv_dict: Dictionary = sim.get_first_person_camera(0)
	var vpos: Vector3 = sim.get_vehicle_position()
	var vdir: Vector3 = sim.get_vehicle_direction().normalized()
	# Simulate an ejected driver head 3m away to verify fallen_driver handoff works identically in Dynamic mode
	var orig_states: Array = game._dummy_cached_states.duplicate(true)
	var fake_head := vpos + Vector3(0.0, 2.2, 3.0)
	var fake_nodes := PackedVector3Array()
	for _k in range(12):
		fake_nodes.append(fake_head)
	var fake_fallen := [{
		"id": 999,
		"actor_idx": game.view_actor(),
		"seat_slot": 0,
		"ejected": true,
		"ragdoll_in_cabin": false,
		"head_pos": fake_head,
		"head_fwd": Vector3(0.0, -0.3, 1.0).normalized(),
		"head_up": Vector3.UP,
		"nodes": fake_nodes,
	}]
	game.set_process(false)
	game._dummy_cached_states = fake_fallen
	for _k in range(25):
		await process_frame
		game._place_cockpit_camera(fpv_dict, vpos, vdir)
	game.set_process(true)
	var dist_to_ejected_head: float = game.camera.global_position.distance_to(fake_head)
	_check(dist_to_ejected_head < 0.35, "Dynamic Eyes seamlessly hands off to fallen/ejected driver head (dist=%.3fm)" % dist_to_ejected_head)
	game._dummy_cached_states = orig_states

	# Restore clean default
	game.set_dynamic_fpv_camera(false)
	print("DYNAMIC FPV CAMERA TEST: checks=%d failures=%d" % [_checks, _fails])
	sim.set_paused(true)
	quit(0 if _fails == 0 else 1)
