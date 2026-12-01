extends SceneTree

# Live End-to-End Integration Test: Real Go rixof-modhub Server <-> Real Godot Client
# Invoked with env vars:
#   MODHUB_E2E_URL=http://127.0.0.1:18080
#   MODHUB_E2E_PHASE=online | update | offline
#   MODHUB_E2E_MOD_ID=<hub_mod_id> (for update/offline phases)

var failed := false

func assert_true(cond: bool, msg: String) -> void:
	if cond:
		print("[PASS] ", msg)
	else:
		push_error("[FAIL] " + msg)
		failed = true

func _pump(frames: int) -> void:
	for _i in range(frames):
		await process_frame

func _wait_until(pred: Callable, timeout_ms: int = 25000) -> bool:
	var start := Time.get_ticks_msec()
	while Time.get_ticks_msec() - start < timeout_ms:
		if pred.call():
			return true
		await process_frame
	return pred.call()

func _find_catalog_idx(main: Node, vid: String) -> int:
	for i in range(main.VEHICLE_CATALOG.size()):
		if str(main.VEHICLE_CATALOG[i].get("id", "")) == vid:
			return i
	return -1

func _initialize() -> void:
	call_deferred("_run_all")

func _run_all() -> void:
	var base_url := OS.get_environment("MODHUB_E2E_URL").strip_edges()
	var phase := OS.get_environment("MODHUB_E2E_PHASE").strip_edges()
	if base_url.is_empty():
		base_url = "http://127.0.0.1:18080"
	if phase.is_empty():
		phase = "online"
	print("=== Mod Hub Live E2E Test (phase=%s, url=%s) ===" % [phase, base_url])

	var main_scene: PackedScene = load("res://scenes/Main.tscn")
	assert_true(main_scene != null, "Loaded Main.tscn")
	var main := main_scene.instantiate()
	root.add_child(main)
	await _pump(10)

	assert_true(main.mod_hub_client != null, "ModHubClient initialized")
	assert_true(main.mod_download_manager != null, "ModDownloadManager initialized")
	assert_true(main.mod_hub_ui != null, "ModHubUI initialized")

	main.mod_hub_client.set_base_url(base_url)

	if phase == "online":
		await _run_online_phase(main)
	elif phase == "update":
		await _run_update_phase(main)
	elif phase == "offline":
		await _run_offline_and_cleanup_phase(main)
	else:
		assert_true(false, "Unknown phase: " + phase)

	main.queue_free()
	await _pump(4)
	if failed:
		print("=== MOD HUB E2E PHASE '%s' FAILED ===" % phase)
		quit(1)
	else:
		print("=== MOD HUB E2E PHASE '%s' PASSED ===" % phase)
		quit(0)

func _run_online_phase(main: Node) -> void:
	# 1. Fetch categories & mods from live Go server
	var cat_res := {}
	main.mod_hub_client.fetch_categories(func(res: Dictionary): cat_res.merge(res, true))
	assert_true(await _wait_until(func(): return not cat_res.is_empty(), 10000), "fetch_categories returned")
	assert_true(bool(cat_res.get("ok", false)), "fetch_categories HTTP 200 ok")
	var cats: Array = (cat_res.get("data", {}) as Dictionary).get("items", [])
	assert_true(cats.size() >= 8, "Server returned dynamic categories (%d)" % cats.size())

	var mods_res := {}
	main.mod_hub_client.fetch_mods({"page": 1, "limit": 20, "sort": "popular"}, func(res: Dictionary): mods_res.merge(res, true))
	assert_true(await _wait_until(func(): return not mods_res.is_empty(), 10000), "fetch_mods returned")
	assert_true(bool(mods_res.get("ok", false)), "fetch_mods HTTP 200 ok")
	var items: Array = (mods_res.get("data", {}) as Dictionary).get("items", [])
	assert_true(items.size() >= 1, "Published mod visible in public catalog (%d)" % items.size())
	if items.is_empty():
		return

	var mod_item: Dictionary = items[0]
	var hub_id := str(mod_item.get("id", ""))
	var hub_ver := str(mod_item.get("version", ""))
	print("[INFO] Testing hub_id=%s title=%s version=%s" % [hub_id, str(mod_item.get("title", "")), hub_ver])

	# 2. Fetch full mod detail
	var detail_res := {}
	main.mod_hub_client.fetch_mod_detail(hub_id, func(res: Dictionary): detail_res.merge(res, true))
	assert_true(await _wait_until(func(): return not detail_res.is_empty(), 10000), "fetch_mod_detail returned")
	assert_true(bool(detail_res.get("ok", false)), "fetch_mod_detail ok")
	var detail: Dictionary = detail_res.get("data", {})
	assert_true(str(detail.get("publisher", "")) == "SkrinVex", "Publisher is SkrinVex")
	assert_true((detail.get("configurations", []) as Array).size() >= 1, "Detail has parsed configurations (%d)" % (detail.get("configurations", []) as Array).size())

	# 3. Open ModHubUI and enqueue download via ModDownloadManager
	main._set_app_state(main.AppState.MODS)
	await _pump(5)
	var before_count: int = main.VEHICLE_CATALOG.size()
	var finished_state := {}
	main.mod_download_manager.mod_installed.connect(func(hid: String, local_id: String, _res: Dictionary):
		if hid == hub_id:
			finished_state["ok"] = true
			finished_state["msg"] = local_id
	)
	main.mod_download_manager.mod_failed.connect(func(hid: String, err_msg: String):
		if hid == hub_id:
			finished_state["ok"] = false
			finished_state["msg"] = err_msg
	)
	main.mod_download_manager.enqueue_mod(detail)
	assert_true(await _wait_until(func(): return not finished_state.is_empty(), 45000), "Background streaming download + SHA-256 + ModImporter completed")
	assert_true(bool(finished_state.get("ok", false)), "Mod Hub install succeeded cleanly (msg=%s)" % str(finished_state.get("msg", "")))

	# 4. Verify live registration in VEHICLE_CATALOG without restart
	var after_count: int = main.VEHICLE_CATALOG.size()
	assert_true(after_count > before_count, "Downloaded mod appeared LIVE in VEHICLE_CATALOG (%d -> %d)" % [before_count, after_count])
	var installed: Dictionary = ModImporter.find_installed_by_hub_id(hub_id)
	assert_true(not installed.is_empty(), "Installed mod tracked by hub_id (%s)" % str(installed.get("id", "")))
	assert_true(str(installed.get("version", "")) == hub_ver, "Stored version matches (%s)" % str(installed.get("version", "")))

	var offline_meta := ModImporter.load_mod_offline_meta(installed)
	assert_true(str(offline_meta.get("id", "")) == hub_id, "Offline modhub_meta.json saved with hub metadata")

	# 5. Spawn downloaded mod live in 3D simulation!
	var vid := str(installed.get("id", ""))
	var vidx := _find_catalog_idx(main, vid)
	assert_true(vidx >= 0, "Found downloaded mod in VEHICLE_CATALOG (idx=%d)" % vidx)
	if vidx >= 0:
		var spawned: bool = main._replace_active_vehicle(vidx, 0)
		await _pump(6)
		var nodes: int = main.sim_node.get_node_count()
		var broken: int = main.sim_node.get_broken_beam_count()
		assert_true(spawned and nodes > 10 and broken == 0, "Downloaded Mod Hub vehicle spawned in 3D world cleanly (nodes=%d, broken=%d)" % [nodes, broken])

	# 6. Verify safe deletion while actively spawned, then re-install for update/offline phases!
	main.delete_installed_mod_safely(vid)
	await _pump(5)
	assert_true(ModImporter.find_installed_by_hub_id(hub_id).is_empty(), "Active spawned mod deleted safely without crash")
	var cur_id := str(main.VEHICLE_CATALOG[main.selected_vehicle_idx].get("id", ""))
	assert_true(cur_id != vid and main.sim_node.get_node_count() > 10, "Game safely switched to fallback built-in vehicle (%s)" % cur_id)

	# Re-install so next phases (update + offline) can test updating and offline viewing!
	finished_state.clear()
	main.mod_download_manager.enqueue_mod(detail)
	assert_true(await _wait_until(func(): return not finished_state.is_empty(), 45000), "Re-installed mod for update/offline phases")
	assert_true(bool(finished_state.get("ok", false)), "Re-install succeeded cleanly")

func _run_update_phase(main: Node) -> void:
	var hub_id := OS.get_environment("MODHUB_E2E_MOD_ID").strip_edges()
	var installed := ModImporter.find_installed_by_hub_id(hub_id)
	assert_true(not installed.is_empty(), "Previously installed mod persisted across restart (id=%s)" % str(installed.get("id", "")))
	if installed.is_empty():
		return

	# Check updates against live server after v1.1.0 was uploaded
	var payload: Array = [{
		"id": hub_id,
		"version": str(installed.get("version", "")),
		"sha256": str(installed.get("sha256", "")),
	}]
	var upd_res := {}
	main.mod_hub_client.check_updates(payload, func(res: Dictionary): upd_res.merge(res, true))
	assert_true(await _wait_until(func(): return not upd_res.is_empty(), 10000), "check_updates returned")
	assert_true(bool(upd_res.get("ok", false)), "check_updates ok")
	var updates: Array = (upd_res.get("data", {}) as Dictionary).get("updates", [])
	assert_true(updates.size() == 1, "Detected v1.1.0 update for installed mod (%d)" % updates.size())
	if updates.is_empty():
		return
	var u: Dictionary = updates[0]
	assert_true(str(u.get("latest_version", "")) == "1.1.0", "Update version is 1.1.0 (got %s)" % str(u.get("latest_version", "")))

	# Fetch updated detail and perform atomic update
	var detail_res := {}
	main.mod_hub_client.fetch_mod_detail(hub_id, func(res: Dictionary): detail_res.merge(res, true))
	assert_true(await _wait_until(func(): return not detail_res.is_empty(), 10000), "Fetched v1.1.0 detail")
	var detail: Dictionary = detail_res.get("data", {})

	var finished_state := {}
	main.mod_download_manager.mod_installed.connect(func(hid: String, local_id: String, _res: Dictionary):
		if hid == hub_id:
			finished_state["ok"] = true
			finished_state["msg"] = local_id
	)
	main.mod_download_manager.mod_failed.connect(func(hid: String, err_msg: String):
		if hid == hub_id:
			finished_state["ok"] = false
			finished_state["msg"] = err_msg
	)
	main.mod_download_manager.enqueue_mod(detail)
	assert_true(await _wait_until(func(): return not finished_state.is_empty(), 45000), "Atomic v1.1.0 update completed")
	assert_true(bool(finished_state.get("ok", false)), "Atomic v1.1.0 update succeeded (msg=%s)" % str(finished_state.get("msg", "")))

	var updated := ModImporter.find_installed_by_hub_id(hub_id)
	assert_true(str(updated.get("version", "")) == "1.1.0", "Installed mod metadata atomically updated to v1.1.0")

func _run_offline_and_cleanup_phase(main: Node) -> void:
	var hub_id := OS.get_environment("MODHUB_E2E_MOD_ID").strip_edges()
	var installed := ModImporter.find_installed_by_hub_id(hub_id)
	assert_true(not installed.is_empty(), "Updated mod persisted for offline check")

	# Server is STOPPED — open Mod Hub UI and check graceful offline behavior
	main._set_app_state(main.AppState.MODS)
	await _pump(5)
	var cat_res := {}
	main.mod_hub_client.fetch_mods({"page": 1, "limit": 12}, func(res: Dictionary): cat_res.merge(res, true))
	assert_true(await _wait_until(func(): return not cat_res.is_empty(), 10000), "Offline catalog request failed cleanly without hanging")
	assert_true(not bool(cat_res.get("ok", true)) and bool(cat_res.get("offline", false)), "Offline state accurately detected (err=%s)" % str(cat_res.get("error", "")))

	# Open Installed tab & offline detail page
	main.mod_hub_ui.switch_tab("installed")
	await _pump(3)
	var offline_meta := ModImporter.load_mod_offline_meta(installed)
	assert_true(str(offline_meta.get("version", "")) == "1.1.0", "Offline detail metadata available with server stopped")
	main.mod_hub_ui.open_mod_detail(offline_meta, true)
	await _pump(3)
	assert_true(main.mod_hub_ui.detail_view_root.visible, "Offline Mod Detail page opened cleanly without internet")

	# Spawn installed mod completely offline
	var vid := str(installed.get("id", ""))
	var vidx := _find_catalog_idx(main, vid)
	assert_true(vidx >= 0, "Installed mod present in VEHICLE_CATALOG offline (idx=%d)" % vidx)
	if vidx >= 0:
		var spawned: bool = main._replace_active_vehicle(vidx, 0)
		await _pump(6)
		assert_true(spawned and main.sim_node.get_node_count() > 10 and main.sim_node.get_broken_beam_count() == 0, "Installed mod spawns & simulates cleanly OFFLINE")

	# Cleanup so user's environment remains pristine
	main.delete_installed_mod_safely(vid)
	await _pump(3)
	assert_true(ModImporter.find_installed_by_hub_id(hub_id).is_empty(), "Cleaned up E2E test mod cleanly")
