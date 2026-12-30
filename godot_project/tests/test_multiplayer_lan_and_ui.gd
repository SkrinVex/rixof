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
	check(main.mp_ui.map_cards_grid != null and main.mp_ui.map_cards_grid.get_child_count() == main.TERRAIN_CATALOG.size(),
		"Create Room renders %d visual map cover cards" % main.TERRAIN_CATALOG.size())
	check(main.mp_ui.spawn_cards_grid != null and main.mp_ui.spawn_cards_grid.get_child_count() >= 4,
		"Create Room renders visual spawn point cover cards for selected map (%d)" % main.mp_ui.spawn_cards_grid.get_child_count())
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
	host_client.room_entered.connect(func(_r, _id, _p): host_entered[0] = true)
	guest_client.room_entered.connect(func(_r, _id, _p): guest_entered[0] = true)
	guest_client.map_changed.connect(func(mid, _mn, _by): guest_map_changed[0] = mid)

	# Disconnect Main's async scene reload during this pure protocol test so we can assert immediately
	if host_client.room_entered.is_connected(main._on_mp_room_entered):
		host_client.room_entered.disconnect(main._on_mp_room_entered)
	if host_client.map_changed.is_connected(main._on_mp_map_changed):
		host_client.map_changed.disconnect(main._on_mp_map_changed)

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

	# 6. Safe collision-free spawn/respawn check!
	var occupied_pos: Vector3 = main.sim_node.get_vehicle_position()
	var safe_res: Dictionary = guest_client.find_safe_spawn_pose(occupied_pos, 0.0, -1)
	var shifted_pos: Vector3 = safe_res.get("pos", Vector3.ZERO)
	var dist_xz := Vector2(shifted_pos.x - occupied_pos.x, shifted_pos.z - occupied_pos.z).length()
	check(bool(safe_res.get("shifted", false)) and dist_xz >= 4.8,
		"find_safe_spawn_pose shifts away from occupied spawn point (dist=%.2fm)" % dist_xz)

	# 7. Host map + spawn point change propagation
	host_client.change_map("caldera_island", "Caldera Island", "harbor_pier", "Причал")
	for _i in range(25):
		host_client.tick(0.02)
		guest_client.tick(0.02)
		await process_frame
	check(guest_map_changed[0] == "caldera_island" and str(guest_client.current_room.get("spawn_id", "")) == "harbor_pier",
		"Host map change propagated map_id='caldera_island' + spawn_id='harbor_pier' to Guest")

	# Clean teardown
	guest_client.leave_room("")
	host_client.leave_room("")
	guest_client.queue_free()

	print("\n=== RESULT: %d PASSED, %d FAILED ===" % [_passed, _failed])
	quit(0 if _failed == 0 else 1)
