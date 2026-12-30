extends SceneTree

# Comprehensive Rixof Multiplayer Verification Suite:
# 1. C++ ROR1 vs ROR2 compact binary protocol (>= 70% bandwidth savings + pause flag + deformed shape retention)
# 2. Embedded LanMultiplayerServer + 2 real WebSocket MultiplayerClient instances (create, direct-IP join, spawn_id)
# 3. Pause status propagation (both peer_paused + vehicle_custom + nametag badge)
# 4. Walk mode remote avatar spawning & nametag position above head
# 5. Collision-free safe spawn/respawn (find_safe_spawn_pose avoids occupied spawn point!)
# 6. Host map + spawn point change propagation
# 7. Native RixofUI MultiplayerUI structure (zero BETA badges, 16:9 map covers, 3D spawn covers, LAN tab, no duplicate map grid in players_panel)

var _passed := 0
var _failed := 0

func check(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
		print("  [PASS] " + msg)
	else:
		_failed += 1
		printerr("  [FAIL] " + msg)

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	print("=== Rixof Multiplayer (LAN + ROR2 + UI + Safe Spawn + Walk + Pause) Suite ===")
	var packed: PackedScene = load("res://scenes/Main.tscn")
	var main: Node = packed.instantiate()
	root.add_child(main)
	for _i in range(6):
		await process_frame
	if main.boot_splash != null:
		main.boot_splash.queue_free()
	if main.hardware_notice != null:
		main.hardware_notice.queue_free()

	# 1. UI checks: zero BETA badges, visual map covers, spawn point covers, LAN tab, no duplicate host map switcher
	check(main.btn_menu_multiplayer != null and main.btn_menu_multiplayer.find_child("BetaBadge", true, false) == null,
		"Main Menu MULTIPLAYER button has no BETA badge")
	check(main.mp_ui != null and main.mp_ui.find_child("MultiplayerBetaBadge", true, false) == null,
		"MultiplayerUI header has no BETA badge")
	main.mp_ui.set_terrains(main.TERRAIN_CATALOG)
	main.mp_ui.switch_tab("create")
	check(main.mp_ui.create_subscreen == "form" and main.mp_ui.create_form_scroll.visible and not main.mp_ui.create_map_picker.visible and not main.mp_ui.create_spawn_picker.visible,
		"Create Room opens on compact Form sub-screen with Selected Map & Spawn summary card")
	check(main.mp_ui.find_child("MPSelectedMapCard", true, false) != null and main.mp_ui.find_child("BtnMPChooseMap", true, false) != null,
		"Create Room Form exposes Selected Map Summary Card + Choose Map button")
	main.mp_ui._set_create_subscreen("map")
	check(main.mp_ui.create_map_picker.visible and not main.mp_ui.create_form_scroll.visible and main.mp_ui.map_cards_grid.get_child_count() == main.TERRAIN_CATALOG.size(),
		"Step 1 Map Picker sub-screen renders %d visual map cover cards with search bar" % main.TERRAIN_CATALOG.size())
	main.mp_ui._map_search_input.text = "caldera"
	main.mp_ui._map_search_input.text_changed.emit("caldera")
	check(main.mp_ui.map_cards_grid.get_child_count() == 1,
		"Map Picker search bar filters maps cleanly ('caldera' -> %d match)" % main.mp_ui.map_cards_grid.get_child_count())
	main.mp_ui._map_search_input.text = ""
	main.mp_ui._map_search_input.text_changed.emit("")
	main.mp_ui._on_map_card_picked(0)
	check(main.mp_ui.create_subscreen == "spawn" and main.mp_ui.create_spawn_picker.visible and main.mp_ui.spawn_cards_grid.get_child_count() >= 4,
		"Step 2 Spawn Picker sub-screen renders visual spawn point cover cards (%d)" % main.mp_ui.spawn_cards_grid.get_child_count())
	main.mp_ui._on_spawn_card_picked(1)
	check(main.mp_ui.create_subscreen == "form" and main.mp_ui.create_form_scroll.visible and main.mp_ui.selected_spawn_idx == 1,
		"Picking a spawn point returns cleanly to Form sub-screen with spawn selected")
	check(main.mp_ui.find_child("MPLANIPInput", true, false) != null and main.mp_ui.find_child("BtnMPLANConnect", true, false) != null,
		"WI-FI / LAN tab exposes Direct IP input and Connect button")
	check(main.mp_ui.find_child("MPConnectingOverlay", true, false) != null,
		"Instant Connecting Overlay is wired into MultiplayerUI")
	check(main.mp_ui.players_panel != null and main.mp_ui.players_panel.find_child("host_maps_grid", true, false) == null,
		"In-game Players Panel has no duplicate host map switcher (uses Pause -> Maps)")

	# 2. C++ ROR1 vs ROR2 compact binary protocol + NF_PAUSED bit
	main._replace_active_vehicle(0, 0) # Kurogane S86
	main.sim_node.step_exact_substeps(200)
	var full_pkt: PackedByteArray = main.sim_node.pack_actor_net_state_ex(0, 1000, false, false)
	var compact_pkt: PackedByteArray = main.sim_node.pack_actor_net_state_ex(0, 1040, true, true)
	check(full_pkt.size() > 600 and compact_pkt.size() > 60 and compact_pkt.size() < 220,
		"ROR2 compact packet is vastly smaller than ROR1 (%d B vs %d B = %.0f%% saved)" % [compact_pkt.size(), full_pkt.size(), (1.0 - float(compact_pkt.size()) / float(maxi(1, full_pkt.size()))) * 100.0])

	# Spawn a remote actor to test ROR1 -> ROR2 round-trip + NF_PAUSED decoding
	var cfg0: Dictionary = main.VEHICLE_CATALOG[0]["configs"][0]
	var remote_idx: int = main._mp_spawn_remote_vehicle(cfg0, Vector3(525.0, 1.0, 512.0), 0.0)
	check(remote_idx > 0, "Spawned remote actor idx=%d for ROR1/ROR2 decode check" % remote_idx)
	if remote_idx > 0:
		var ok1: bool = main.sim_node.push_actor_net_state(remote_idx, full_pkt, 1000.0)
		var ok2: bool = main.sim_node.push_actor_net_state(remote_idx, compact_pkt, 1040.0)
		main.sim_node.update_network_actors(1080.0)
		check(ok1 and ok2 and not main.sim_node.is_actor_network_proxy(remote_idx),
			"Remote actor decodes ROR1 keyframe followed by ROR2 compact packet in full soft-body mode")
		check(main.sim_node.is_actor_net_paused(remote_idx),
			"Remote actor decodes NF_PAUSED bit from ROR2 binary state")
		main._mp_remove_remote_vehicle(remote_idx)

	# 3. Real end-to-end 2-client LAN multiplayer session (Host + Guest over local TCP/WebSocket!)
	var host_client: MultiplayerClient = main.mp_client
	host_client.set_nickname("HostOne")
	var guest_client := MultiplayerClient.new()
	guest_client.name = "GuestTestClient"
	guest_client.set_nickname("GuestTwo")
	guest_client.setup({
		"sim_node": main.sim_node,
		"vehicles_root": main.vehicles_root,
		"camera": main.camera,
		"nametag_layer": main.mp_ui.nametag_layer,
		"get_catalog_fn": func() -> Array: return main.VEHICLE_CATALOG,
		"skin_fn": main.occupants.skin,
	})
	root.add_child(guest_client)

	var host_entered := [false]
	var guest_entered := [false]
	var guest_map_changed := [""]
	var guest_tod_events: Array = []
	var guest_weather_events: Array = []
	host_client.room_entered.connect(func(_r, _id, _p): host_entered[0] = true)
	guest_client.room_entered.connect(func(_r, _id, _p): guest_entered[0] = true)
	guest_client.map_changed.connect(func(mid, _mn, _by): guest_map_changed[0] = mid)
	guest_client.room_time_changed.connect(func(h: float, f: bool, by: String, ann: bool):
		guest_tod_events.append({"hours": h, "flow": f, "by": by, "announce": ann})
	)
	guest_client.room_weather_changed.connect(func(w: Dictionary, by: String, ann: bool, snap: bool):
		guest_weather_events.append({"weather": w, "by": by, "announce": ann, "snap": snap})
	)

	# Disconnect Main's async scene reload during this pure protocol test so we can assert immediately
	if host_client.room_entered.is_connected(main._on_mp_room_entered):
		host_client.room_entered.disconnect(main._on_mp_room_entered)
	if host_client.map_changed.is_connected(main._on_mp_map_changed):
		host_client.map_changed.disconnect(main._on_mp_map_changed)

	# Set Host local clock to 22:30 + Time Flow ON and Weather to Storm before hosting room
	main.time_hours = 22.5
	main.time_flow_enabled = true
	main.weather.preset("storm")

	host_client.host_lan_room({
		"name": "WiFi Test Room",
		"map_id": "rixof_proving_grounds",
		"map_name": "Rixof Proving Grounds",
		"spawn_id": "jump_ramps",
		"spawn_name": "Трамплины",
		"max_players": 5,
		"password": "",
		"is_private": false,
		"allow_local_mods": true,
	})
	check(host_client.lan_server != null and host_client.lan_server.is_running,
		"LanMultiplayerServer started cleanly on port %d" % (host_client.lan_server.listen_port if host_client.lan_server != null else 0))

	for _i in range(40):
		host_client.tick(0.02)
		await process_frame
		if host_entered[0]:
			break
	check(host_entered[0] and host_client.in_room and host_client.is_host and host_client.is_lan_mode,
		"Host entered own LAN room (code=%s, spawn_id=%s)" % [str(host_client.current_room.get("code", "")), str(host_client.current_room.get("spawn_id", ""))])
	check(str(host_client.current_room.get("spawn_id", "")) == "jump_ramps",
		"Host LAN room preserved custom spawn_id='jump_ramps'")

	var port: int = host_client.lan_server.listen_port
	guest_client.join_lan_room("127.0.0.1:%d" % port, "")
	for _i in range(50):
		host_client.tick(0.02)
		guest_client.tick(0.02)
		await process_frame
		if guest_entered[0]:
			break
	check(guest_entered[0] and guest_client.in_room and not guest_client.is_host and guest_client.is_lan_mode,
		"Guest joined LAN room directly via 127.0.0.1:%d" % port)
	check(str(guest_client.current_room.get("spawn_id", "")) == "jump_ramps",
		"Guest received room's custom spawn_id='jump_ramps'")
	check(guest_client.remote_peers.has(host_client.my_peer_id),
		"Guest sees Host peer (id=%d) in remote_peers" % host_client.my_peer_id)
	check(absf(guest_client.room_time_hours - 22.5) < 0.05 and guest_client.room_time_flow == true,
		"Guest inherited Host time-of-day on join (hours=%.2f, flow=%s)" % [guest_client.room_time_hours, str(guest_client.room_time_flow)])
	check(absf(float(guest_client.room_weather.get("r", 0.0)) - 0.9) < 0.05 and absf(float(guest_client.room_weather.get("t", 0.0)) - 0.7) < 0.05,
		"Guest inherited Host storm weather on join (rain=%.2f, thunder=%.2f)" % [float(guest_client.room_weather.get("r", 0.0)), float(guest_client.room_weather.get("t", 0.0))])

	# 3b. Live Host time-of-day, time-flow, weather & winter season broadcast (both LAN + Internet vehicle_custom mirror!)
	guest_tod_events.clear()
	guest_weather_events.clear()
	main.set_time_hours(6.25, true, true, true)
	main.set_time_flow_enabled(false)
	main.weather.preset("blizzard")
	for _i in range(25):
		host_client.tick(0.02)
		guest_client.tick(0.02)
		await process_frame
	var h_custom_on_guest: Dictionary = guest_client.remote_peers.get(host_client.my_peer_id, {}).get("custom", {})
	check(absf(guest_client.room_time_hours - 6.25) < 0.05 and guest_client.room_time_flow == false and not guest_tod_events.is_empty(),
		"Host live time-of-day change propagated to Guest (hours=%.2f, flow=%s, events=%d)" % [guest_client.room_time_hours, str(guest_client.room_time_flow), guest_tod_events.size()])
	check(h_custom_on_guest.has("_room_time_hours") and absf(float(h_custom_on_guest.get("_room_time_hours", -1.0)) - 6.25) < 0.05,
		"Host vehicle_custom mirrors _room_time_hours for live Internet relay servers (%.2f)" % float(h_custom_on_guest.get("_room_time_hours", -1.0)))
	check(bool(guest_client.room_weather.get("win", false)) == true and absf(float(guest_client.room_weather.get("s", 0.0)) - 1.0) < 0.05 and not guest_weather_events.is_empty(),
		"Host live weather + winter change ('blizzard') propagated to Guest (win=%s, snow=%.2f, events=%d)" % [str(guest_client.room_weather.get("win", false)), float(guest_client.room_weather.get("s", 0.0)), guest_weather_events.size()])
	var h_cw: Variant = h_custom_on_guest.get("_room_weather", {})
	check(h_cw is Dictionary and bool((h_cw as Dictionary).get("win", false)) == true and absf(float((h_cw as Dictionary).get("s", 0.0)) - 1.0) < 0.05,
		"Host vehicle_custom mirrors _room_weather for live Internet relay servers")
	# Restore clean summer clear weather after test so later checks start clean
	main.set_winter_mode(false)
	main.weather.preset("clear")

	# 4. Pause status sync (Host pauses -> Guest sees paused=true + nametag shows pause badge)
	host_client.set_local_paused(true)
	for _i in range(25):
		host_client.tick(0.02)
		guest_client.tick(0.02)
		await process_frame
	var h_on_guest: Dictionary = guest_client.remote_peers.get(host_client.my_peer_id, {})
	check(bool(h_on_guest.get("paused", false)), "Pause state propagated from Host to Guest")

	# 5. Walk Mode sync (Host exits vehicle -> Guest spawns visible avatar & nametag moves above avatar head!)
	var walk_world_pos := Vector3(518.0, 0.5, 514.0)
	host_client.send_walk_state(true, walk_world_pos, 1.2, Vector3.ZERO, true, true)
	for _i in range(25):
		host_client.tick(0.02)
		guest_client.tick(0.02)
		await process_frame
	var h_av: Node3D = guest_client.remote_peers.get(host_client.my_peer_id, {}).get("avatar", null)
	check(is_instance_valid(h_av) and h_av.visible, "Walk Mode spawns visible 3D remote avatar on Guest")
	var tag_pos: Vector3 = guest_client.get_peer_nametag_world_pos(host_client.my_peer_id)
	check(tag_pos.distance_to(walk_world_pos + Vector3(0.0, 2.08, 0.0)) < 0.8,
		"Nametag tracks above remote walking player's head (pos=%s)" % str(tag_pos))
	var tag_lbl: Label = guest_client.remote_peers.get(host_client.my_peer_id, {}).get("tag_label", null)
	check(is_instance_valid(tag_lbl) and ("ПАУЗА" in tag_lbl.text or "PAUSED" in tag_lbl.text),
		"Remote nametag displays pause badge alongside nickname ('%s')" % (tag_lbl.text if is_instance_valid(tag_lbl) else ""))

	# 6. Safe collision-free + ground-flush spawn/respawn check!
	var occupied_pos: Vector3 = main.sim_node.get_vehicle_position()
	var safe_res: Dictionary = guest_client.find_safe_spawn_pose(occupied_pos, 0.0, -1)
	var shifted_pos: Vector3 = safe_res.get("pos", Vector3.ZERO)
	var dist_xz := Vector2(shifted_pos.x - occupied_pos.x, shifted_pos.z - occupied_pos.z).length()
	var surf_at_shifted: float = float(main.sim_node.get_surface_height_at(shifted_pos.x, shifted_pos.z, shifted_pos.y + 3.0))
	check(bool(safe_res.get("shifted", false)) and dist_xz >= 4.8,
		"find_safe_spawn_pose shifts away from occupied spawn point (dist=%.2fm)" % dist_xz)
	check(absf(shifted_pos.y - surf_at_shifted) <= 0.05,
		"find_safe_spawn_pose places vehicle flush on ground surface (pos.y=%.3f vs surf=%.3f)" % [shifted_pos.y, surf_at_shifted])

	# 7. Host map + spawn point change propagation
	host_client.change_map("caldera_island", "Caldera Island", "harbor_pier", "Причал")
	for _i in range(25):
		host_client.tick(0.02)
		guest_client.tick(0.02)
		await process_frame
	check(guest_map_changed[0] == "caldera_island" and str(guest_client.current_room.get("spawn_id", "")) == "harbor_pier",
		"Host map change propagated map_id='caldera_island' + spawn_id='harbor_pier' to Guest")

	# 8. Host closes LAN room -> Guest receives clean room_closed (no crash, exits cleanly!)
	var guest_left_reason := [""]
	guest_client.room_left.connect(func(r: String): guest_left_reason[0] = r)
	host_client.leave_room("")
	for _i in range(25):
		guest_client.tick(0.02)
		await process_frame
	check(not guest_client.in_room and not guest_client._is_reconnecting,
		"Guest exits cleanly when LAN host closes room (reason='%s')" % guest_left_reason[0])

	# 9. Handbrake static-hold check on BMW M4 (kurogane_f82_street): 0 phantom heating & minimal drift, while gas still overpowers handbrake!
	var f82_path := "res://assets/vehicles/kurogane_f82/kurogane_f82_street.truck"
	if FileAccess.file_exists(f82_path):
		main.sim_node.load_vehicle_from_text(FileAccess.get_file_as_string(f82_path), f82_path, Vector3.ZERO)
		main.sim_node.step_exact_substeps(400)
		main.sim_node.set_parking_brake(true)
		main.sim_node.set_throttle(0.0)
		main.sim_node.set_brake(0.0)
		var hb_p0: Vector3 = main.sim_node.get_vehicle_position()
		var hb_max_drift := 0.0
		for _s in range(180):
			main.sim_node.step_exact_substeps(33)
			hb_max_drift = maxf(hb_max_drift, main.sim_node.get_vehicle_position().distance_to(hb_p0))
		var hb_max_bt := 0.0
		for w in main.sim_node.get_wheel_states():
			hb_max_bt = maxf(hb_max_bt, float(w.get("brake_temp_c", 22.0)))
		check(hb_max_bt < 26.0 and hb_max_drift < 0.03,
			"BMW M4 parked on handbrake stays still with 0 phantom brake heating (max_temp=%.1fC, drift=%.4fm)" % [hb_max_bt, hb_max_drift])

		# Verify flooring throttle against handbrake STILL moves and heats rear brakes realistically!
		main.sim_node.set_paused(false)
		main.sim_node.set_gearbox_mode(0)
		main.sim_node.set_throttle(1.0)
		for _s in range(240):
			main.sim_node.step_exact_substeps(33)
		var drag_dist: float = main.sim_node.get_vehicle_position().distance_to(hb_p0)
		var drag_bt := 0.0
		for w in main.sim_node.get_wheel_states():
			drag_bt = maxf(drag_bt, float(w.get("brake_temp_c", 22.0)))
		check(drag_dist > 1.5 and drag_bt > 35.0,
			"BMW M4 full throttle overpowers handbrake and realistically heats brakes (dist=%.2fm, max_temp=%.1fC)" % [drag_dist, drag_bt])
		main.sim_node.set_throttle(0.0)
		main.sim_node.set_parking_brake(false)

	# Clean teardown
	guest_client.leave_room("")
	guest_client.queue_free()

	print("\n=== RESULT: %d PASSED, %d FAILED ===" % [_passed, _failed])
	quit(0 if _failed == 0 else 1)
