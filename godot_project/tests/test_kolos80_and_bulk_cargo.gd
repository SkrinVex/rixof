extends SceneTree
## Automated verification for Kolos 80 & SV-420 official vehicle pack + Sand & Gravel BulkCargo dumping.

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
	await _wait_frames(4)

	# 1. Verify official catalog entry for Kolos 80 & SV-420
	var kolos_idx := -1
	var kolos_entry: Dictionary = {}
	for vi in range(game.VEHICLE_CATALOG.size()):
		var v: Dictionary = game.VEHICLE_CATALOG[vi]
		if str(v.get("id", "")) == "kolos80":
			kolos_idx = vi
			kolos_entry = v
			break
	_check(kolos_idx >= 0, "Official catalog includes kolos80 pack (idx=%d)" % kolos_idx)
	var configs: Array = kolos_entry.get("configs", [])
	_check(configs.size() == 13, "Kolos 80 pack has all 13 configs (tractor + 5 SV-420 tippers + 7 loads), got %d" % configs.size())
	var card_name := str(kolos_entry.get("label", ""))
	_check((card_name.find("Kolos 80") != -1 or card_name.find("Колос 80") != -1) and card_name.to_lower().find("mtz") == -1 and card_name.to_lower().find("belarus") == -1,
		"Card display name cleanly renamed (%s)" % card_name)

	var ci_tractor := -1
	var ci_sand := -1
	var ci_gravel := -1
	var ci_debris := -1
	var bad_brand := false
	for ci in range(configs.size()):
		var c: Dictionary = configs[ci]
		var cn := str(c.get("label", ""))
		if cn.to_lower().find("mtz") != -1 or cn.to_lower().find("belarus") != -1:
			bad_brand = true
		var tf := str(c.get("path", "")).get_file().to_lower()
		if tf == "mtz80.truck":
			ci_tractor = ci
		elif tf == "sv420s.trailer":
			ci_sand = ci
		elif tf == "sv420g.trailer":
			ci_gravel = ci
		elif tf == "sv420d.trailer":
			ci_debris = ci
	_check(not bad_brand, "Zero MTZ/Belarus trademarks remain in config display names")
	_check(ci_tractor >= 0 and ci_sand >= 0 and ci_gravel >= 0 and ci_debris >= 0,
		"Found tractor (%d), Sand tipper (%d), Gravel tipper (%d), and Loose Debris tipper (%d)" % [ci_tractor, ci_sand, ci_gravel, ci_debris])

	# 2. Spawn Kolos 80 tractor and verify 2000 Hz driving stability
	var ok_t: bool = game._replace_active_vehicle(kolos_idx, ci_tractor)
	await _wait_frames(5)
	_check(ok_t and sim.get_vehicle_count() == 1, "Kolos 80 tractor spawned cleanly")
	var p0: Vector3 = sim.get_vehicle_position_for(0)
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	for _i in range(90):
		sim.set_throttle(1.0)
		sim.step_exact_substeps(40)
		game.tire_effects.update_effects(sim, 0.02)
	var p1: Vector3 = sim.get_vehicle_position_for(0)
	var moved := p0.distance_to(p1)
	_check(moved > 1.0 and is_finite(p1.y) and absf(p1.y) < 10.0, "Kolos 80 tractor drives smoothly at 2000 Hz (moved=%.2fm)" % moved)
	var exh_cnt: int = game.tire_effects.get_active_exhaust_count()
	_check(exh_cnt >= 3, "Kolos 80 diesel rolls thick black exhaust plumes (active_exhaust_puffs=%d)" % exh_cnt)

	# 3. Spawn SV-420 | Sand 4.2 t trailer & test bulk cargo dumping!
	var ok_s: bool = game._spawn_additional_vehicle(kolos_idx, ci_sand, true)
	await _wait_frames(5)
	var sand_ai: int = sim.get_vehicle_count() - 1
	sim.set_active_vehicle(sand_ai)
	await _wait_frames(3)
	_check(ok_s and absf(game.bulk_cargo.get_fill_for(sand_ai) - 1.0) < 0.01, "SV-420 Sand starts 100 pct loaded (fill=%.2f)" % game.bulk_cargo.get_fill_for(sand_ai))

	# Open Rear_tailgate (command 6) and raise Tipper_bed (command 8)
	for _i in range(320):
		sim.set_command_key(6, 1.0)
		sim.set_command_key(8, 1.0)
		sim.step_exact_substeps(40)
		game.bulk_cargo.tick(0.02)
	sim.set_command_key(6, 0.0)
	sim.set_command_key(8, 0.0)
	for _i in range(90):
		game.bulk_cargo.tick(0.02)
	var fill_after: float = game.bulk_cargo.get_fill_for(sand_ai)
	var piles: int = game.bulk_cargo.get_pile_count()
	var vol: float = game.bulk_cargo.get_total_dumped_volume()
	_check(fill_after < 0.85, "Tipping SV-420 Sand with open tailgate drains cargo cleanly (fill=%.2f)" % fill_after)
	_check(piles >= 1 and vol > 0.05, "Pouring sand builds persistent 3D ground mound (piles=%d, vol=%.2f)" % [piles, vol])

	# Reset refills bed cleanly
	game.bulk_cargo.refill_actor(sand_ai)
	_check(absf(game.bulk_cargo.get_fill_for(sand_ai) - 1.0) < 0.01, "Resetting SV-420 Sand refills cargo bed to 100%")

	# 4. Spawn SV-420 | Gravel 4.5 t and verify bulk gravel registration
	var ok_g: bool = game._spawn_additional_vehicle(kolos_idx, ci_gravel, true)
	await _wait_frames(5)
	var gravel_ai: int = sim.get_vehicle_count() - 1
	_check(ok_g and absf(game.bulk_cargo.get_fill_for(gravel_ai) - 1.0) < 0.01, "SV-420 Gravel spawns 100 pct loaded (fill=%.2f)" % game.bulk_cargo.get_fill_for(gravel_ai))

	print("KOLOS 80 & BULK CARGO TEST: checks=%d failures=%d" % [_checks, _fails])
	sim.set_paused(true)
	quit(0 if _fails == 0 else 1)
