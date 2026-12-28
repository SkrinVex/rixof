extends SceneTree
const TrafficSimplify := preload("res://scripts/main/TrafficSimplify.gd")
## Comprehensive test + benchmark for Simplified Traffic Mode:
## 1. Surgical truck simplifier audit (flexbodies/props stripped, 100% physics nodes/beams preserved).
## 2. Settings UI & TrafficPanel sync + density limit (12 Full -> 24 Simplified) + persistence.
## 3. Dense 20-car Simplified Traffic spawn + close-range highway proxy & wheel spin + frame time benchmark.
## 4. Real high-speed crash into a Simplified Traffic car -> wakes full soft-body, detaches proxy, deforms beams!

var checks := 0
var failures := 0

func check(ok: bool, msg: String) -> void:
	checks += 1
	if ok:
		print("[PASS] ", msg)
	else:
		failures += 1
		print("[FAIL] ", msg)

func _wait_frames(n: int) -> void:
	for _i in range(n):
		await process_frame

func _initialize() -> void:
	call_deferred("_run")

func _count_section_items(txt: String, target_sec: String) -> int:
	var sec := ""
	var cnt := 0
	for l in txt.split("\n"):
		var s := l.strip_edges()
		if s.is_empty() or s.begins_with(";"):
			continue
		var tok := s.get_slice(" ", 0).get_slice("\t", 0).get_slice(",", 0).to_lower()
		if tok in ["nodes", "beams", "flexbodies", "props", "shocks", "shocks2", "shocks3", "hydros", "meshwheels2", "meshwheels", "submesh", "cab", "axles", "flares", "flares2", "cameras", "cinecam", "end", "managedmaterials", "engine", "engoption", "brakes", "globals"]:
			sec = tok
			continue
		if sec == target_sec:
			if target_sec in ["nodes", "beams"]:
				if s[0].is_valid_int():
					cnt += 1
			elif target_sec in ["flexbodies", "props"]:
				if s.to_lower().find(".mesh") != -1:
					cnt += 1
	return cnt

func _run() -> void:
	# 1. Truck Simplifier Audit across official cars
	for rel in [
		"res://assets/vehicles/kurogane_f82/kurogane_f82_street.truck",
		"res://assets/vehicles/kurogane_e36/kurogane_e36_street.truck",
		"res://assets/vehicles/kurogane_s13/kurogane_s13_street.truck",
		"res://assets/vehicles/kurogane_s86/kurogane_s86_gt.truck",
		"res://assets/vehicles/kurogane_k250/kurogane_k250_stock.truck",
	]:
		var full_txt := FileAccess.get_file_as_string(rel)
		var simp_txt := TrafficSimplify.simplify_truck_text(full_txt)
		var n_full := _count_section_items(full_txt, "nodes")
		var n_simp := _count_section_items(simp_txt, "nodes")
		var b_full := _count_section_items(full_txt, "beams")
		var b_simp := _count_section_items(simp_txt, "beams")
		var f_full := _count_section_items(full_txt, "flexbodies")
		var f_simp := _count_section_items(simp_txt, "flexbodies")
		var p_full := _count_section_items(full_txt, "props")
		var p_simp := _count_section_items(simp_txt, "props")
		check(n_full == n_simp and b_full == b_simp, "%s keeps 100%% physics skeleton (nodes=%d, beams=%d)" % [rel.get_file(), n_simp, b_simp])
		check(f_simp < f_full and f_simp >= 10, "%s strips interior flexbodies (%d -> %d)" % [rel.get_file(), f_full, f_simp])
		check(p_simp == 0 and p_full > 0, "%s strips all cockpit props (%d -> %d)" % [rel.get_file(), p_full, p_simp])

	# 2. Boot Main scene on flat highway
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
	await _wait_frames(5)

	# Reset to clean Full traffic baseline before testing Settings toggle (in case previous run persisted simplified=true)
	game.traffic.set_simplified(false)
	await _wait_frames(2)

	# Verify SettingsUI button & TrafficPanel sync
	check(game.btn_simplified_traffic != null, "Settings UI creates BtnSimplifiedTraffic in Gameplay tab")
	check(game.traffic.max_cars() == 12, "Default Full traffic caps density at 12 cars")
	game.btn_simplified_traffic.pressed.emit()
	await _wait_frames(2)
	check(game.traffic.simplified == true, "Clicking Settings BtnSimplifiedTraffic enables simplified traffic")
	check(game.traffic.max_cars() == 24, "Simplified traffic unlocks density cap to 24 cars")
	if game.traffic_panel != null:
		game.traffic_panel.refresh()
		check(int(game.traffic_panel._sl_density.max_value) == 24, "TrafficPanel density slider max updates to 24")

	# Inject a straight 1200m 2-way highway route right past the player
	var pts := PackedVector3Array()
	for k in range(25):
		pts.append(Vector3(1600.0 + float(k) * 40.0, 0.0, 2048.0))
	var cum := PackedFloat32Array()
	var vmax := PackedFloat32Array()
	for k in range(pts.size()):
		cum.append(float(k) * 40.0)
		vmax.append(30.0)
	game.traffic._edges = [{
		"pts": pts, "cum": cum, "len": 960.0, "vmax": vmax,
		"a": 0, "b": 1, "two_way": true, "lane": 3.8, "src": "rec", "route": "Autobahn"
	}]
	game.traffic._node_pos = [pts[0], pts[pts.size() - 1]]
	game.traffic._node_edges = [[[0, 0]], [[0, 1]]]

	# 3. Spawn 20 Simplified Traffic cars simultaneously alongside player car (21 total actors!)
	game.traffic.enabled = true
	game.traffic.source = game.traffic.SRC_MINE
	game.traffic.density = 20
	game.traffic.collisions = game.traffic.COL_NEAR
	game.traffic.zone_radius = 120.0
	game.traffic.speed_kmh = 90.0
	var spawned := 0
	for _i in range(24):
		if game.traffic._spawn_one(true):
			spawned += 1
		if spawned >= 20:
			break
	check(spawned == 20, "Spawned 20 simultaneous Simplified Traffic cars (total world actors=%d)" % sim.get_vehicle_count())

	# Step frames with brief real-time pacing so WorkerThreadPool finishes building LOD proxies for all visible cars
	for _f in range(60):
		game.traffic.tick(0.016)
		await process_frame
		OS.delay_msec(15)
		var v_now := 0
		var p_now := 0
		for c in game.traffic._cars:
			var r: Node3D = game.vehicle_slots[int(c["actor"])].get("root", null)
			if is_instance_valid(r) and r.visible:
				v_now += 1
				if bool(c.get("proxy", false)):
					p_now += 1
		if v_now > 0 and p_now == v_now:
			break

	var simp_slots := 0
	var frozen_cnt := 0
	var visible_cnt := 0
	var proxy_cnt := 0
	var tinted_glass_cnt := 0
	var no_susp_cnt := 0
	for c in game.traffic._cars:
		var ai := int(c["actor"])
		var sl: Dictionary = game.vehicle_slots[ai]
		var r: Node3D = sl.get("root", null)
		if bool(sl.get("traffic_simplified", false)):
			simp_slots += 1
		if bool(c.get("frozen", false)):
			frozen_cnt += 1
		if is_instance_valid(r) and r.visible:
			visible_cnt += 1
		if bool(c.get("proxy", false)):
			proxy_cnt += 1
		if (sl.get("suspension_visuals", {}) as Dictionary).is_empty():
			no_susp_cnt += 1
		for mi in sl.get("flex_instances", []):
			if is_instance_valid(mi):
				var m: Material = (mi as MeshInstance3D).material_override
				if m is StandardMaterial3D and (m as StandardMaterial3D).transparency == BaseMaterial3D.TRANSPARENCY_DISABLED and (m as StandardMaterial3D).albedo_color.v < 0.08:
					tinted_glass_cnt += 1
					break
	check(simp_slots == 20, "All 20 traffic slots tagged traffic_simplified (%d/20)" % simp_slots)
	check(no_susp_cnt == 20, "All 20 simplified cars skip 3D suspension visuals (%d/20)" % no_susp_cnt)
	check(tinted_glass_cnt >= 16, "Simplified traffic cars apply opaque dark-tinted glass (%d/20)" % tinted_glass_cnt)
	check(frozen_cnt == 20 and proxy_cnt >= visible_cnt - 1 and visible_cnt > 0, "Highway simplified cars run frozen on merged TrafficProxy (frozen=%d/20, proxy=%d/%d visible)" % [frozen_cnt, proxy_cnt, visible_cnt])

	# Benchmark 60 ticks of 20 Simplified Traffic cars
	var t0 := Time.get_ticks_usec()
	for _f in range(60):
		sim.step_exact_substeps(33)
		game.traffic.tick(0.016)
	var simp_ms := float(Time.get_ticks_usec() - t0) / 60000.0
	print("[BENCH] 20 Simplified Traffic cars + player avg step+traffic tick = %.2f ms/frame" % simp_ms)
	check(simp_ms < 25.0, "20 Simplified Traffic cars stay super fast (%.2f ms/frame < 25 ms)" % simp_ms)

	# 4. Real high-speed crash into a Simplified Traffic car -> verify full soft-body wake & beam deformation!
	var victim: Dictionary = game.traffic._cars[0]
	var vai := int(victim["actor"])
	var ppos: Vector3 = sim.get_vehicle_position_for(0)
	var pfwd: Vector3 = sim.get_vehicle_direction_for(0)
	pfwd.y = 0.0
	pfwd = pfwd.normalized()
	# Place victim directly 12m ahead of player, stationary in collision zone, and ram it at full throttle!
	var vpos := ppos + pfwd * 12.0
	var vyaw := atan2(pfwd.x, pfwd.z)
	victim["x"] = vpos.x
	victim["z"] = vpos.z
	victim["y"] = vpos.y
	victim["yaw"] = vyaw
	victim["v"] = 0.0
	victim["ghost"] = false
	sim.traffic_set_ghost(vai, false)
	sim.traffic_drive_batch(PackedFloat32Array([float(vai), vpos.x, vpos.z, vyaw, 0.0, 0.0, vpos.y]), 0.016)
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	sim.set_throttle(1.0)
	var woke := false
	var woke_steps := 0
	for _step in range(260):
		if not woke:
			# Keep victim parked in player's lane until impact so _drive doesn't drive it away
			sim.traffic_drive_batch(PackedFloat32Array([float(vai), vpos.x, vpos.z, vyaw, 0.0, 0.0, vpos.y]), 0.016)
		sim.step_exact_substeps(33)
		game.traffic._handle_wakes()
		game.traffic._update_visual_lod(game.camera, 0.016)
		if int(victim["state"]) == game.traffic.STATE_WRECK:
			woke = true
			woke_steps += 1
			if woke_steps >= 25:
				break
	var v_kin := bool(sim.is_traffic_kinematic(vai))
	var v_proxy := bool(victim.get("proxy", false))
	check(woke and not v_kin, "High-speed collision wakes Simplified Traffic car into real soft-body (woke=%s, kin=%s)" % [str(woke), str(v_kin)])
	check(not v_proxy, "Woken Simplified Traffic car detaches proxy for live deformable exterior flexbodies")
	var player_dmg := int(sim.get_telemetry_dict().get("deformed_beams", 0)) + int(sim.get_telemetry_dict().get("broken_beams", 0))
	check(player_dmg > 0, "Crash produces real soft-body beam deformation (player_dmg=%d)" % player_dmg)

	print("SIMPLIFIED TRAFFIC TEST: checks=%d failures=%d" % [checks, failures])
	quit(1 if failures > 0 else 0)
