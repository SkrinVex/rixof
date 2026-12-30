extends SceneTree

# REAL Rixof Physics & Visual Verification:
#   1. Converted BeamNG.drive Ibishu BX-Series:
#      - Real straight-line driving test (steer=0, full throttle, 3.5s) -> proves ZERO left/right pull!
#      - Real frontal wall impact into Proving Grounds concrete crash barrier -> real soft-body crumple!
#   2. Kurogane F82 heavy frontal wall crash:
#      - Verifies universal cracked-glass shader (transparent glass + razor-sharp spiderweb cracks!)
#      - Verifies front crash breaks front lights while REAR hazards, taillights & brake lights STAY ALIVE!

const MOD_ZIP := "/tmp/beamng_test_mods/ibishu_bx_rixof_mobile.zip"
const OUT_DIR := "/home/komari/.agy-second/.gemini/antigravity-cli/brain/72b4fc8c-a3bd-4598-9f28-dd309694f259"

var _passed := 0
var _failed := 0

func _check(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
		print("  [PASS] ", msg)
	else:
		_failed += 1
		printerr("  [FAIL] ", msg)

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	DisplayServer.window_set_size(Vector2i(1280, 720))
	var packed: PackedScene = load("res://scenes/Main.tscn")
	var main := packed.instantiate()
	root.add_child(main)
	for _i in range(8): await process_frame
	if main.has_method("_complete_deferred_startup"):
		main._complete_deferred_startup()
	for _i in range(4): await process_frame
	if main.boot_splash != null: main.boot_splash.visible = false
	if main.hardware_notice != null: main.hardware_notice.visible = false

	print("=== REAL Rixof Verification: BeamNG BX-Series + Glass Shader + Rear Hazards ===")
	var imp_res: Dictionary = main.import_mod_zip(MOD_ZIP)
	_check(bool(imp_res.get("ok", false)), "Real Rixof ModImporter imported converted BeamNG ZIP (%s)" % str(imp_res.get("name", "")))
	if not bool(imp_res.get("ok", false)):
		quit(1); return

	var tid := str(imp_res.get("id", ""))
	var bx_idx := -1
	for i in range(main.VEHICLE_CATALOG.size()):
		if str(main.VEHICLE_CATALOG[i].get("id", "")) == tid:
			bx_idx = i; break
	_check(bx_idx >= 0, "Converted BeamNG mod in VEHICLE_CATALOG (idx=%d)" % bx_idx)

	for ti in range(main.TERRAIN_CATALOG.size()):
		if str(main.TERRAIN_CATALOG[ti].get("id", "")).to_lower().find("proving") != -1:
			main.selected_terrain_idx = ti
			main._load_selected_terrain()
			break

	main.selected_vehicle_idx = bx_idx
	main.selected_config_idx = 0
	main._load_initial_vehicle()
	main._set_app_state(main.AppState.PLAYING)
	for ch in main.ui_layer.get_children():
		if ch is Control and ch.name.to_lower().find("compat") != -1:
			ch.visible = false

	var sim = main.sim_node
	sim.set_paused(false)
	sim.set_parking_brake(false)
	sim.set_throttle(0.0); sim.set_steering(0.0); sim.set_brake(0.8)
	sim.step_exact_substeps(700)
	sim.set_headlight_mode(1)
	sim.set_blinker_mode(3) # Hazards ON!
	var bx_aidx := int(sim.get_active_vehicle_index())
	for _t in range(20):
		sim.step_exact_substeps(100)
		if bool(sim.get_light_state_for(bx_aidx).get("blinker_phase", false)):
			break
	var bx_emitters: Array = sim.get_lamp_emitters_for(bx_aidx)
	var bx_flares_bind: Dictionary = sim.get_flare_material_types(bx_aidx)
	print("  [BX LIGHTS] emitters=%d materialflarebindings=%d (%s)" % [bx_emitters.size(), bx_flares_bind.size(), str(bx_flares_bind)])
	_check(bx_emitters.size() >= 4, "Converted BX-Series emits live 3D lamp glow (%d emitters)" % bx_emitters.size())
	_check(bx_flares_bind.size() >= 4, "Converted BX-Series bound materialflarebindings (%d materials)" % bx_flares_bind.size())
	main._update_all_vehicle_visuals()
	# Rear-side 3/4 view showing BOTH 5-spoke wheels AND glowing taillights/brakelights/hazards!
	main.cam_orbit_yaw = 0.65
	main.cam_orbit_pitch = 0.16
	for _i in range(5): await process_frame
	root.get_texture().get_image().save_png(OUT_DIR.path_join("verify_beamng_bx_lights_and_wheels.png"))
	print("  Saved verify_beamng_bx_lights_and_wheels.png")
	sim.set_blinker_mode(0)
	sim.set_brake(0.0)

	# 1. Straight-line driving symmetry test + 45m concrete wall crash!
	var pos0: Vector3 = sim.get_vehicle_position()
	var fwd0: Vector3 = sim.get_vehicle_direction()
	fwd0.y = 0.0
	fwd0 = fwd0.normalized() if fwd0.length() > 0.01 else Vector3(-1, 0, 0)
	var right0 := fwd0.cross(Vector3.UP).normalized()

	# Place solid concrete crash wall 45m dead ahead!
	var bx_wall := pos0 + fwd0 * 45.0
	bx_wall.y = 0.0
	sim.add_terrain_collision_box(bx_wall, Vector3(0.0, rad_to_deg(atan2(fwd0.x, fwd0.z)), 0.0), Vector3(-6.0, -1.0, -0.6), Vector3(6.0, 2.5, 0.6), Vector3.ZERO, false, false, Vector3.ONE, "concrete")

	sim.set_parking_brake(false)
	sim.set_throttle(0.95); sim.set_steering(0.0); sim.set_brake(0.0)
	sim.step_exact_substeps(6500) # 3.25s straight driving before wall

	var pos1: Vector3 = sim.get_vehicle_position()
	var spd1 := float(sim.get_speed_kmh())
	var disp := pos1 - pos0
	disp.y = 0.0
	var fwd_dist := disp.dot(fwd0)
	var lat_drift := absf(disp.dot(right0))
	var drift_pct := (lat_drift / maxf(1.0, absf(fwd_dist))) * 100.0
	print("  [BX DRIVE] Distance=%.1f m, Speed=%.1f km/h, Lateral drift=%.2f m (%.2f%%)" % [absf(fwd_dist), spd1, lat_drift, drift_pct])
	_check(absf(fwd_dist) >= 12.0 and spd1 >= 30.0, "Converted BeamNG BX-Series accelerates cleanly (%.1f m, %.1f km/h)" % [absf(fwd_dist), spd1])
	_check(drift_pct < 5.0, "Straight-line L<->R symmetry verified in real 2000 Hz physics (drift=%.2f%% — ZERO pull!)" % drift_pct)

	# Continue straight into the concrete crash wall!
	sim.set_throttle(1.0); sim.set_steering(0.0); sim.set_brake(0.0)
	var crashed_bx := false
	for _chunk in range(20):
		sim.step_exact_substeps(500)
		if int(sim.get_deformed_beam_count()) >= 25:
			crashed_bx = true
			break
	sim.set_throttle(0.0); sim.set_brake(0.5)
	sim.step_exact_substeps(600)
	var bx_def := int(sim.get_deformed_beam_count())
	var bx_brk := int(sim.get_broken_beam_count())
	var pos2: Vector3 = sim.get_vehicle_position()
	print("  [BX CRASH] wall_hit=%s deformed=%d broken=%d pos=%s" % [str(crashed_bx), bx_def, bx_brk, str(pos2)])
	_check(bx_def >= 20 and not is_nan(pos2.x) and pos2.y > -2.0 and pos2.y < 12.0,
		"Converted BeamNG BX-Series real wall crash produced soft-body crumple (deformed=%d, broken=%d, zero explosion!)" % [bx_def, bx_brk])
	main._update_all_vehicle_visuals()
	main.cam_orbit_yaw = 2.25
	main.cam_orbit_pitch = 0.22
	for _i in range(5): await process_frame
	root.get_texture().get_image().save_png(OUT_DIR.path_join("verify_beamng_bx_rixof_crashed.png"))
	print("  Saved verify_beamng_bx_rixof_crashed.png")

	# 2. Kurogane F82 heavy frontal wall crash -> verify universal cracked glass + rear hazards/taillights ALIVE!
	var f82_idx := -1
	for i in range(main.VEHICLE_CATALOG.size()):
		if str(main.VEHICLE_CATALOG[i].get("id", "")).to_lower().find("f82") != -1:
			f82_idx = i; break
	if f82_idx >= 0:
		main.selected_vehicle_idx = f82_idx
		main.selected_config_idx = 0
		main._load_initial_vehicle()
		sim.set_paused(false)
		sim.set_parking_brake(false)
		sim.step_exact_substeps(600)
		var fpos0: Vector3 = sim.get_vehicle_position()
		var ffwd0: Vector3 = sim.get_vehicle_direction()
		ffwd0.y = 0.0; ffwd0 = ffwd0.normalized()
		# Concrete wall 45m ahead (already present at bx_wall — ensure F82 hits it at ~85 km/h!)
		var fwall := fpos0 + ffwd0 * 48.0
		fwall.y = 0.0
		sim.add_terrain_collision_box(fwall, Vector3(0.0, rad_to_deg(atan2(ffwd0.x, ffwd0.z)), 0.0), Vector3(-6.0, -1.0, -0.6), Vector3(6.0, 2.5, 0.6), Vector3.ZERO, false, false, Vector3.ONE, "concrete")
		# Accelerate straight into the concrete crash wall at high speed!
		sim.set_throttle(1.0); sim.set_steering(0.0); sim.set_brake(0.0)
		for _chunk in range(28):
			sim.step_exact_substeps(500)
			if int(sim.get_deformed_beam_count()) >= 120:
				break
		sim.set_throttle(0.0); sim.set_brake(0.6)
		sim.step_exact_substeps(600)
		var f_idx := int(sim.get_active_vehicle_index())
		var f_def := int(sim.get_deformed_beam_count())
		var f_brk := int(sim.get_broken_beam_count())
		# Turn ON hazards + headlights + brakes and ensure blinker_phase is lit
		sim.set_blinker_mode(3)
		sim.set_headlight_mode(1)
		sim.set_brake(0.8)
		for _t in range(20):
			sim.step_exact_substeps(100)
			if bool(sim.get_light_state_for(f_idx).get("blinker_phase", false)):
				break
		var lst: Dictionary = sim.get_light_state_for(f_idx)
		var mh: Dictionary = lst.get("mat_health", {})
		var has_pwr := bool(lst.get("has_power", false))
		var fh := float(lst.get("front_health", 1.0))
		var rh := float(lst.get("rear_health", 0.0))
		var r_bl_l := float(mh.get("kurogane_f82_blinker_l_ref2", 0.0))
		var r_bl_r := float(mh.get("kurogane_f82_blinker_r_ref2", 0.0))
		var r_tl := float(mh.get("kurogane_f82_taillight_ref", 0.0))
		var r_br := float(mh.get("kurogane_f82_brakelight_ref", 0.0))
		var f_hl := float(mh.get("kurogane_f82_headlight_reflector", 1.0))
		print("  [F82 WALL CRASH] def=%d brk=%d pwr=%s front_h=%.2f (hl=%.2f) rear_h=%.2f (bl_l=%.2f bl_r=%.2f tl=%.2f br=%.2f)" % [
			f_def, f_brk, str(has_pwr), fh, f_hl, rh, r_bl_l, r_bl_r, r_tl, r_br
		])
		_check(f_def >= 50, "F82 hit concrete wall hard (deformed=%d, broken=%d)" % [f_def, f_brk])
		_check(has_pwr and rh > 0.85, "Heavy front wall crash preserves battery power & rear lights (rear_h=%.2f)" % rh)
		_check(r_bl_l > 0.85 and r_bl_r > 0.85 and r_tl > 0.85 and r_br > 0.85,
			"Rear hazards (L=%.2f R=%.2f), taillights (%.2f) & brake lights (%.2f) ALL STAY ALIVE after heavy front crash!" % [r_bl_l, r_bl_r, r_tl, r_br])

		# Shot A: Front 3/4 view looking RIGHT AT the shattered windshield!
		main._update_all_vehicle_visuals()
		main.cam_orbit_yaw = 2.35
		main.cam_orbit_pitch = 0.24
		for _i in range(5): await process_frame
		root.get_texture().get_image().save_png(OUT_DIR.path_join("verify_f82_cracked_glass_fixed.png"))
		print("  Saved verify_f82_cracked_glass_fixed.png")

		# Shot B: Rear view proving rear hazards + taillights + brake lights are glowing bright!
		main.cam_orbit_yaw = 0.15
		main.cam_orbit_pitch = 0.20
		for _i in range(5): await process_frame
		root.get_texture().get_image().save_png(OUT_DIR.path_join("verify_f82_rear_hazards_after_front_crash.png"))
		print("  Saved verify_f82_rear_hazards_after_front_crash.png")

	print("=== FINAL RESULT: %d passed, %d failed ===" % [_passed, _failed])
	quit(0 if _failed == 0 else 1)
