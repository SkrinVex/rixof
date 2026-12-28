extends SceneTree

# Comprehensive regression test for:
# 1. Sever 107 pause tire-vs-rim alignment (async physics + pause)
# 2. Time-of-day freeze during physics_frozen AND move_vehicle_mode
# 3. Cement pallet / bag prop stacking geometry (ZERO interpenetration!)
# 4. Dual-circuit brakes (50% single circuit, 0% total failure, handbrake snap)
# 5. Brake disc warping & cracking (physics + shader custom data)
# 6. Live battery system (low dim lights, dead no-crank/no-lights, jump-start)
# 7. Radial Menu -> Physics -> Faults drawer + Repair All

var failures: int = 0
var checks: int = 0

func check(cond: bool, msg: String) -> void:
	checks += 1
	if cond:
		print("[PASS] ", msg)
	else:
		failures += 1
		print("[FAIL] ", msg)

func _find_entry(game: Main, family_id: String, cfg_substr: String = "") -> Array:
	for vi in range(game.VEHICLE_CATALOG.size()):
		var fam: Dictionary = game.VEHICLE_CATALOG[vi]
		if str(fam.get("id", "")) == family_id:
			var cfgs: Array = fam.get("configs", [])
			if cfg_substr.is_empty():
				return [vi, 0]
			for ci in range(cfgs.size()):
				var hay := (str(cfgs[ci].get("id", "")) + " " + str(cfgs[ci].get("path", "")) + " " + str(cfgs[ci].get("label", ""))).to_lower()
				if hay.find(cfg_substr.to_lower()) != -1:
					return [vi, ci]
			return [vi, 0]
	return [-1, -1]

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	var scene := load("res://scenes/Main.tscn") as PackedScene
	var game := scene.instantiate() as Main
	root.add_child(game)
	while not game._startup_ready:
		await process_frame
	if game.boot_splash != null:
		game.boot_splash.skip_immediately()
	if game.hardware_notice != null:
		game.hardware_notice.skip_immediately()
	for _i in range(6):
		await process_frame
	game._set_app_state(Main.AppState.PLAYING)
	for _i in range(4):
		await process_frame

	# ------------------------------------------------------------------
	# 1. Sever 107: Tire-vs-Rim alignment when pausing mid-drive!
	# ------------------------------------------------------------------
	var sev_pair := _find_entry(game, "sever107")
	check(sev_pair[0] >= 0, "Catalog has sever107")
	game._replace_active_vehicle(sev_pair[0], sev_pair[1])
	for _i in range(6):
		await process_frame
	game.sim_node.set_parking_brake(false)
	game.sim_node.set_brake(0.0)
	game.sim_node.set_throttle(1.0)
	for _i in range(180):
		game.sim_node.step_simulation(0.016)
		game._update_all_vehicle_visuals()
		if game.sim_node.get_speed_kmh() >= 26.0:
			break
	var spd_before_pause: float = game.sim_node.get_speed_kmh()
	check(spd_before_pause >= 22.0, "Sever 107 accelerated to %.1f km/h before pause" % spd_before_pause)
	# Simulate async 1-frame lead right before pause!
	game.sim_node.step_simulation_async(0.033)
	game._toggle_physics_freeze()
	check(game.physics_frozen, "Physics frozen via pause toggle")
	for _i in range(4):
		game._update_all_vehicle_visuals()
		await process_frame
	var slot0: Dictionary = game.vehicle_slots[0]
	var tires: Array = slot0.get("tire_instances", [])
	var rims: Array = slot0.get("rim_instances", [])
	check(tires.size() == 4 and rims.size() == 4, "Sever 107 has 4 tire + 4 rim visual instances")
	var max_offset := 0.0
	for wi in range(mini(tires.size(), rims.size())):
		var tmi := tires[wi] as MeshInstance3D
		var rmi := rims[wi] as MeshInstance3D
		if tmi != null and rmi != null and tmi.mesh != null:
			# update_dynamic_mesh uploads live vertex buffer to RenderingServer and refits custom_aabb within 0.08m of live geometry!
			var tire_center := tmi.global_transform * tmi.get_custom_aabb().get_center()
			var rim_center := rmi.global_position
			max_offset = maxf(max_offset, tire_center.distance_to(rim_center))
	check(max_offset < 0.085, "Paused Sever 107 tires stay locked to rims (max AABB offset=%.4fm < 0.085m)" % max_offset)

	# ------------------------------------------------------------------
	# 2. Time-of-day freeze on physics_frozen AND move_vehicle_mode!
	# ------------------------------------------------------------------
	game.time_flow_enabled = true
	var h0 := game.time_hours
	check(game.world_rate() == 0.0, "world_rate() is 0.0 when physics_frozen")
	for _i in range(8):
		game._process_time_flow(0.5 * game.world_rate())
	check(absf(game.time_hours - h0) < 1e-6, "Time-of-day does NOT advance while physics_frozen")
	game._toggle_physics_freeze()
	game.move_vehicle_mode = true
	check(game.world_rate() == 0.0, "world_rate() is 0.0 during move_vehicle_mode (Lift/Place)")
	game.move_vehicle_mode = false
	check(game.world_rate() > 0.0, "world_rate() resumes > 0 when unpaused")
	game.time_flow_enabled = false

	# ------------------------------------------------------------------
	# 3. Radial Menu -> Physics -> Faults Drawer + Dual-Circuit Brakes + Disc Warp + Battery!
	# ------------------------------------------------------------------
	check(game.radial_menu.has_icon_for("faults"), "RadialMenu has vector icon for faults")
	var found_faults := false
	for it in game.radial_menu.physics_items:
		if str(it.get("id", "")) == "faults":
			found_faults = true
			break
	check(found_faults, "faults item is present in RadialMenu physics_items tab")

	game._on_radial_action("faults")
	await process_frame
	check(game.faults_panel != null and game.faults_panel.visible, "Faults drawer opens from Radial Menu -> Physics")

	# 3a. Single circuit failure (50% braking left)
	game.sim_node.reset_vehicle()
	game.sim_node.trigger_vehicle_fault("brake_circuit_a")
	var t_c1: Dictionary = game.sim_node.get_telemetry_dict()
	check(float(t_c1.get("brake_circuit_pressure_a", 1.0)) <= 0.01 and float(t_c1.get("brake_circuit_pressure_b", 0.0)) >= 0.99,
		"Single circuit fault empties Circuit A (%.2f) while Circuit B stays intact (%.2f)" % [float(t_c1.get("brake_circuit_pressure_a", -1.0)), float(t_c1.get("brake_circuit_pressure_b", -1.0))])

	# 3b. Total brake failure (0% foot brake!) -> car rolls with foot brake pressed, mechanical handbrake still stops it!
	game.sim_node.reset_vehicle()
	game.sim_node.set_parking_brake(false)
	game.sim_node.set_brake(0.0)
	game.sim_node.set_throttle(1.0)
	for _i in range(110):
		game.sim_node.step_simulation(0.016)
		if game.sim_node.get_speed_kmh() >= 52.0:
			break
	game.sim_node.set_throttle(0.0)
	var v_start: float = game.sim_node.get_speed_kmh()
	game.sim_node.trigger_vehicle_fault("brake_total_fail")
	var t_c0: Dictionary = game.sim_node.get_telemetry_dict()
	check(float(t_c0.get("brake_line_pressure", 1.0)) <= 0.005,
		"Total brake failure drops foot-brake hydraulic pressure all the way to 0%% (got %.3f)" % float(t_c0.get("brake_line_pressure", 1.0)))
	game.sim_node.set_brake(1.0)
	for _i in range(60):
		game.sim_node.step_simulation(0.016)
	var v_after_foot: float = game.sim_node.get_speed_kmh()
	check(v_after_foot > v_start * 0.68, "With 0%% hydraulic pressure, 100%% foot brake does NOT stop car (%.1f -> %.1f km/h)" % [v_start, v_after_foot])
	# Mechanical handbrake still stops it!
	game.sim_node.set_parking_brake(true)
	for _i in range(85):
		game.sim_node.step_simulation(0.016)
	var v_after_hb: float = game.sim_node.get_speed_kmh()
	check(v_after_hb < v_after_foot * 0.45, "Mechanical handbrake still brakes during 0%% hydraulic failure (%.1f -> %.1f km/h)" % [v_after_foot, v_after_hb])
	game.sim_node.set_parking_brake(false)
	game.sim_node.set_brake(0.0)

	# 3c. Brake Disc Warping & Cracking (physics + SuspensionVisuals live arrays)
	game.sim_node.trigger_vehicle_fault("repair_all")
	game.sim_node.trigger_vehicle_fault("brake_warp_discs")
	var t_warp: Dictionary = game.sim_node.get_telemetry_dict()
	var live_w: Dictionary = game.sim_node.get_suspension_live_for(0, PackedInt32Array(), PackedInt32Array())
	var dw_arr: PackedFloat32Array = live_w.get("disc_warp", PackedFloat32Array())
	check(float(t_warp.get("max_disc_warp", 0.0)) >= 0.85 and dw_arr.size() >= 4 and dw_arr[0] >= 0.85,
		"Warped brake discs report warp >= 0.85 to telemetry & shader (%.2f)" % float(t_warp.get("max_disc_warp", 0.0)))
	game.sim_node.trigger_vehicle_fault("brake_crack_discs")
	var t_crk: Dictionary = game.sim_node.get_telemetry_dict()
	var live_c: Dictionary = game.sim_node.get_suspension_live_for(0, PackedInt32Array(), PackedInt32Array())
	var dc_arr: PackedByteArray = live_c.get("disc_cracked", PackedByteArray())
	check(bool(t_crk.get("any_disc_cracked", false)) and dc_arr.size() >= 4 and dc_arr[0] == 1,
		"Cracked brake discs flag telemetry & visual shader")

	# 3d. Live Battery: Low dim -> Dead no lights & no starter -> Jump-Start restores!
	game.sim_node.trigger_vehicle_fault("repair_all")
	game.sim_node.set_engine_running(false)
	game.sim_node.set_ignition_contact(true)
	game.sim_node.set_headlights(true)
	game.sim_node.step_simulation(0.05)
	game.sim_node.trigger_vehicle_fault("battery_low")
	game.sim_node.step_simulation(0.05)
	var t_blow: Dictionary = game.sim_node.get_telemetry_dict()
	check(float(t_blow.get("battery_voltage", 12.6)) < 11.4 and float(t_blow.get("battery_voltage_scale", 1.0)) < 0.82,
		"Low battery drops voltage (%.1fV) and dims headlights (scale=%.2f)" % [float(t_blow.get("battery_voltage", 0.0)), float(t_blow.get("battery_voltage_scale", 1.0))])
	game.sim_node.trigger_vehicle_fault("battery_dead")
	game.sim_node.set_starter(true)
	game.sim_node.step_simulation(0.05)
	var t_bdead: Dictionary = game.sim_node.get_telemetry_dict()
	var lst_dead: Dictionary = game.sim_node.get_light_state_for(0)
	check(bool(t_bdead.get("battery_dead", false)) and float(t_bdead.get("battery_voltage", 12.0)) <= 0.1,
		"Dead battery reports dead=true and 0.0V (%.1fV)" % float(t_bdead.get("battery_voltage", 0.0)))
	check(not bool(lst_dead.get("has_power", true)) and not bool(t_bdead.get("starter_active", true)),
		"Dead battery kills lights (has_power=%s) and blocks starter (starter=%s)" % [str(lst_dead.get("has_power")), str(t_bdead.get("starter_active"))])
	game.sim_node.trigger_vehicle_fault("battery_jump")
	game.sim_node.step_simulation(0.05)
	var t_bjump: Dictionary = game.sim_node.get_telemetry_dict()
	var lst_jump: Dictionary = game.sim_node.get_light_state_for(0)
	check(not bool(t_bjump.get("battery_dead", true)) and bool(lst_jump.get("has_power", false)),
		"Jump-start restores battery and light power cleanly")

	# 3e. Repair All restores every system!
	game.sim_node.trigger_vehicle_fault("repair_all")
	var t_rep: Dictionary = game.sim_node.get_telemetry_dict()
	check(float(t_rep.get("brake_line_pressure", 0.0)) > 0.99 and float(t_rep.get("max_disc_warp", 1.0)) < 0.01 and not bool(t_rep.get("any_disc_cracked", true)) and not bool(t_rep.get("battery_dead", true)),
		"Repair All restores brakes, discs, and battery cleanly")
	game.faults_panel.visible = false

	# ------------------------------------------------------------------
	# 4. Cement Bag Pallet Prop Stacking (ZERO interpenetration!)
	# ------------------------------------------------------------------
	var p05_pair := _find_entry(game, "rixof_props", "p05")
	var p03_pair := _find_entry(game, "rixof_props", "p03")
	check(p05_pair[0] >= 0 and p03_pair[0] >= 0, "Catalog has p05 (Cement x6+pallet) and p03 (Cement M500)")

	# Spawn lower p05 pallet beside the car, then upper p05 pallet stacked cleanly on top (0.634m tall)
	var base_pos := game.sim_node.get_vehicle_position() + Vector3(8.0, 0.0, 0.0)
	base_pos.y = game.sim_node.get_terrain_height_at(base_pos.x, base_pos.z) + 0.05
	game._pending_spawn_at_freecam = true
	game._pending_spawn_pos = base_pos
	game._pending_spawn_yaw = 0.0
	game._spawn_additional_vehicle(p05_pair[0], p05_pair[1], true)
	var idx_bot := game.player_vehicle_count() - 1
	for _i in range(35):
		game.sim_node.step_simulation(0.016)
	var bot_nodes := game.sim_node.get_grabbable_nodes_for(idx_bot)
	var bot_top_y := -1e9
	for p in bot_nodes:
		bot_top_y = maxf(bot_top_y, p.y)

	# Spawn second p05 pallet slightly offset + rotated 18 deg above lower pallet to stress-test edge/face collisions!
	game._pending_spawn_at_freecam = true
	game._pending_spawn_pos = Vector3(base_pos.x + 0.14, bot_top_y + 0.06, base_pos.z + 0.08)
	game._pending_spawn_yaw = deg_to_rad(18.0)
	game._spawn_additional_vehicle(p05_pair[0], p05_pair[1], true)
	var idx_top := game.player_vehicle_count() - 1
	for _i in range(130):
		game.sim_node.step_simulation(0.016)

	var bot_nodes2 := game.sim_node.get_grabbable_nodes_for(idx_bot)
	var top_nodes2 := game.sim_node.get_grabbable_nodes_for(idx_top)
	var bot_max_y := -1e9
	var top_min_y := 1e9
	for p in bot_nodes2:
		bot_max_y = maxf(bot_max_y, p.y)
	for p in top_nodes2:
		top_min_y = minf(top_min_y, p.y)
	var overlap_p05 := bot_max_y - top_min_y
	check(overlap_p05 < 0.06, "Stacked Cement x6 pallets (offset + rotated 18 deg) do NOT interpenetrate (bot_top=%.3fm, top_bot=%.3fm, overlap=%.3fm)" % [bot_max_y, top_min_y, overlap_p05])

	# Also test stacking individual Cement M500 bags (p03.load, only 16.6cm tall!) on top of the upper pallet!
	game._pending_spawn_at_freecam = true
	var top_max_y := -1e9
	for p in top_nodes2:
		top_max_y = maxf(top_max_y, p.y)
	game._pending_spawn_pos = Vector3(base_pos.x + 0.12, top_max_y + 0.05, base_pos.z + 0.06)
	game._pending_spawn_yaw = deg_to_rad(35.0)
	game._spawn_additional_vehicle(p03_pair[0], p03_pair[1], true)
	var idx_bag := game.player_vehicle_count() - 1
	for _i in range(110):
		game.sim_node.step_simulation(0.016)
	var bag_nodes := game.sim_node.get_grabbable_nodes_for(idx_bag)
	var bag_min_y := 1e9
	for p in bag_nodes:
		bag_min_y = minf(bag_min_y, p.y)
	var top_nodes3 := game.sim_node.get_grabbable_nodes_for(idx_top)
	var top_max_y3 := -1e9
	for p in top_nodes3:
		top_max_y3 = maxf(top_max_y3, p.y)
	var overlap_bag := top_max_y3 - bag_min_y
	check(overlap_bag < 0.05, "Cement M500 bag rests solidly on top of stacked Cement x6 pallet (overlap=%.3fm)" % overlap_bag)

	print("==============================================")
	print("FAULTS / BRAKES / BATTERY / PROPS TEST: checks=%d failures=%d" % [checks, failures])
	print("==============================================")
	quit(0 if failures == 0 else 1)
