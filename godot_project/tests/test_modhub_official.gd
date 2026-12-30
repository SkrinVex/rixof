extends SceneTree

# Verification & visual screenshot test for Official Content in Mod Hub:
#   - ModHubClient.build_mods_endpoint query formatting (?official=1)
#   - ModHubUI "★ Официальные" toggle pill + combinable category filters
#   - "★ ОФИЦИАЛЬНЫЙ" card badge & detail view official banner
#   - When run with OpenGL3 (non-headless), captures verification screenshots.

const ARTIFACT_DIR := "/home/komari/.agy-second/.gemini/antigravity-cli/brain/72b4fc8c-a3bd-4598-9f28-dd309694f259"

var passed := 0
var failed := 0

class MockModHubClient extends ModHubClient:
	var last_endpoint: String = ""
	var mock_items: Array = []
	var mock_categories: Array = []
	var simulate_legacy_server: bool = false

	func fetch_categories(callback: Callable) -> void:
		var off_cnt := 0
		for it in mock_items:
			if bool(it.get("official", false)):
				off_cnt += 1
		if callback.is_valid():
			callback.call({"ok": true, "status": 200, "data": {"items": mock_categories, "official_count": off_cnt}})

	func fetch_mods(query: Dictionary, callback: Callable) -> void:
		last_endpoint = build_mods_endpoint(query)
		var want_off := bool(query.get("official", false)) or str(query.get("category", "")) == "official"
		var want_cat := str(query.get("category", "all"))
		var filtered: Array = []
		for it in mock_items:
			if not simulate_legacy_server and want_off and not bool(it.get("official", false)):
				continue
			if want_cat != "" and want_cat != "all" and want_cat != "official":
				if str(it.get("category_slug", "")) != want_cat:
					continue
			filtered.append(it)
		if callback.is_valid():
			callback.call({"ok": true, "status": 200, "data": {"items": filtered, "total": filtered.size(), "has_more": false}})

	func fetch_mod_detail(mod_id: String, callback: Callable) -> void:
		for it in mock_items:
			if str(it.get("id", "")) == mod_id:
				if callback.is_valid():
					callback.call({"ok": true, "status": 200, "data": it})
				return
		if callback.is_valid():
			callback.call({"ok": false, "status": 404, "error": "not found"})

	func fetch_image_async(_url: String, _cb: Callable, _fb: String = "") -> void:
		pass

func _check(cond: bool, msg: String) -> void:
	if cond:
		passed += 1
		print("[PASS] ", msg)
	else:
		failed += 1
		push_error("[FAIL] " + msg)
		print("[FAIL] ", msg)

func _pick_preview(candidates: Array[String]) -> String:
	for p in candidates:
		if FileAccess.file_exists(p):
			return p
	return ""

func _init() -> void:
	call_deferred("_run")

func _run() -> void:
	Loc.set_lang("ru")

	# 1. Endpoint builder tests
	var client := MockModHubClient.new()
	root.add_child(client)

	var ep_all := client.build_mods_endpoint({"category": "all", "official": false, "sort": "popular", "page": 1, "per_page": 18})
	_check(ep_all.find("official=1") == -1 and ep_all.find("category=") == -1, "build_mods_endpoint default omits official & category=all: " + ep_all)

	var ep_off := client.build_mods_endpoint({"category": "all", "official": true, "sort": "popular", "page": 1, "per_page": 18})
	_check(ep_off.find("official=1") != -1 and ep_off.find("category=") == -1, "build_mods_endpoint official=true adds official=1: " + ep_off)

	var ep_combo := client.build_mods_endpoint({"category": "cars", "official": true, "q": "Kurogane", "sort": "newest", "page": 2, "per_page": 12})
	_check(ep_combo.find("official=1") != -1 and ep_combo.find("category=cars") != -1 and ep_combo.find("q=Kurogane") != -1, "build_mods_endpoint combines official=1 + category + q: " + ep_combo)

	var ep_virt := client.build_mods_endpoint({"category": "official"})
	_check(ep_virt.find("official=1") != -1 and ep_virt.find("category=official") == -1, "build_mods_endpoint virtual category 'official' maps to official=1: " + ep_virt)

	# 2. Populate realistic mock catalog with local Rixof vehicle previews
	var prev_f82 := _pick_preview(["res://assets/vehicles/kurogane_f82/preview.png", "res://assets/vehicles/sever107/preview.png"])
	var prev_buh := _pick_preview(["res://assets/vehicles/furgon4x4/preview.png", "res://assets/vehicles/sever107/preview.png"])
	var prev_sev := _pick_preview(["res://assets/vehicles/sever107/preview.png"])

	client.mock_categories = [
		{"slug": "maps", "name": "Карты", "mod_count": 3},
		{"slug": "cars", "name": "Легковые автомобили", "mod_count": 8},
		{"slug": "offroad", "name": "Внедорожники", "mod_count": 4},
		{"slug": "trucks", "name": "Грузовики", "mod_count": 5},
	]
	client.mock_items = [
		{
			"id": "off-kurogane-gt",
			"title": "Kurogane F82 Track Pack",
			"short_description": "Официальный дополнительный спорт-пакет с каркасом безопасности и гоночной подвеской.",
			"description": "Официальное дополнение от команды Rixof. Поставляется отдельно через Mod Hub, чтобы не увеличивать размер установочного пакета игры.",
			"category_slug": "cars",
			"category_name": "Легковые автомобили",
			"official": true,
			"version": "1.7.0",
			"publisher": "Rixof Official",
			"original_author": "SkrinVex",
			"license_name": "Rixof Official DLC",
			"archive_size": 18400000,
			"config_count": 3,
			"downloads_count": 1420,
			"local_preview": prev_f82,
			"tech_specs": {"total_mass_kg": 1540, "engine_type": "I6 Twin-Turbo", "drivetrain": "RWD", "wheel_count": 4, "axle_count": 2, "gears": 6, "torque_nm": 550, "est_top_speed_kmh": 285},
			"configurations": [{"name": "F82 Track", "truck_file": "kurogane_f82_track.truck", "mass_kg": 1540, "engine_type": "I6 Twin-Turbo", "drivetrain": "RWD"}],
		},
		{
			"id": "off-furgon-expedition",
			"title": "Фургон 4x4 Экспедиция",
			"short_description": "Официальная экспедиционная версия с усиленным багажником, лебёдкой и шноркелем.",
			"description": "Официальное дополнение для бездорожья.",
			"category_slug": "offroad",
			"category_name": "Внедорожники",
			"official": true,
			"version": "1.7.0",
			"publisher": "Rixof Official",
			"original_author": "SkrinVex",
			"license_name": "Rixof Official DLC",
			"archive_size": 14200000,
			"config_count": 2,
			"downloads_count": 980,
			"local_preview": prev_buh,
			"tech_specs": {"total_mass_kg": 2180, "engine_type": "I4 Petrol", "drivetrain": "4WD", "wheel_count": 4, "axle_count": 2, "gears": 4},
			"configurations": [{"name": "Экспедиция 4x4", "truck_file": "furgon4x4_exp.truck", "mass_kg": 2180, "engine_type": "I4", "drivetrain": "4WD"}],
		},
		{
			"id": "comm-sever-rally",
			"title": "Sever 107 Rally Spec",
			"short_description": "Пользовательская раллийная сборка сообщества с гравийной резиной.",
			"description": "Модификация сообщества.",
			"category_slug": "cars",
			"category_name": "Легковые автомобили",
			"official": false,
			"version": "1.2.0",
			"publisher": "Community",
			"original_author": "Modder42",
			"license_name": "CC BY-SA",
			"archive_size": 9600000,
			"config_count": 1,
			"downloads_count": 530,
			"local_preview": prev_sev,
			"configurations": [{"name": "Rally", "truck_file": "sever107_rally.truck", "mass_kg": 1020}],
		},
	]

	var bg := ColorRect.new()
	bg.color = Color(0.05, 0.06, 0.08, 1.0)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.add_child(bg)

	var ui := ModHubUI.new()
	ui.setup(client, null)
	root.add_child(ui)
	ui.visible = true
	ui.on_opened()

	await process_frame
	await process_frame

	# Check category pills
	var btn_all := ui.cat_pills_hbox.get_node_or_null("BtnModHubCat_all") as Button
	var btn_off := ui.cat_pills_hbox.get_node_or_null("BtnModHubOfficialFilter") as Button
	_check(btn_all != null, "BtnModHubCat_all exists in category bar")
	_check(btn_off != null, "BtnModHubOfficialFilter exists in category bar")
	_check(btn_off != null and btn_off.text.find("Официальные") != -1 and btn_off.text.find("(2)") != -1, "Official filter pill shows label & count: " + (btn_off.text if btn_off else "null"))
	_check(ui.grid_container.get_child_count() == 3, "Initial catalog renders all 3 cards (got %d)" % ui.grid_container.get_child_count())

	# Check official badges on cards (first 2 official, 3rd community)
	var badge0 := ui.grid_container.get_child(0).find_child("BadgeOfficial", true, false)
	var badge1 := ui.grid_container.get_child(1).find_child("BadgeOfficial", true, false)
	var badge2 := ui.grid_container.get_child(2).find_child("BadgeOfficial", true, false)
	_check(badge0 != null and badge1 != null, "Official cards render BadgeOfficial pill")
	_check(badge2 == null, "Community card does NOT render BadgeOfficial pill")

	# Capture all-catalog screenshot (shows both Official & Community cards + Official filter pill)
	var is_visual := DisplayServer.get_name() != "headless"
	if is_visual:
		await process_frame
		await process_frame
		var img_all := root.get_texture().get_image()
		if img_all != null:
			img_all.save_png(ARTIFACT_DIR.path_join("verify_modhub_official_catalog.png"))
			print("[SCREENSHOT] Saved verify_modhub_official_catalog.png")

	# Click Official filter pill -> should filter to 2 official items and send ?official=1
	btn_off.pressed.emit()
	await process_frame
	await process_frame
	_check(ui.official_only == true, "Clicking Official pill sets official_only=true")
	_check(client.last_endpoint.find("official=1") != -1, "Clicking Official pill queries official=1: " + client.last_endpoint)
	_check(ui.grid_container.get_child_count() == 2, "Official filter shows strictly 2 official cards (got %d)" % ui.grid_container.get_child_count())

	# Combine Official + Cars -> strictly 1 official car!
	var btn_cars := ui.cat_pills_hbox.get_node_or_null("BtnModHubCat_cars") as Button
	_check(btn_cars != null, "Cars category pill exists")
	if btn_cars != null:
		btn_cars.pressed.emit()
		await process_frame
		await process_frame
		_check(client.last_endpoint.find("official=1") != -1 and client.last_endpoint.find("category=cars") != -1, "Official + Cars combines both query params: " + client.last_endpoint)
		_check(ui.grid_container.get_child_count() == 1, "Official + Cars shows strictly 1 card (got %d)" % ui.grid_container.get_child_count())

	# Open detail page of official mod and verify official badge + note
	ui.open_mod_detail(client.mock_items[0], false)
	await process_frame
	await process_frame
	var det_badge := ui.detail_content_vbox.find_child("DetailBadgeOfficial", true, false)
	var det_note := ui.detail_content_vbox.find_child("DetailOfficialNote", true, false)
	_check(det_badge != null, "Official mod detail renders DetailBadgeOfficial")
	_check(det_note != null, "Official mod detail renders DetailOfficialNote")

	if is_visual:
		await process_frame
		await process_frame
		var img_det := root.get_texture().get_image()
		if img_det != null:
			img_det.save_png(ARTIFACT_DIR.path_join("verify_modhub_official_detail.png"))
			print("[SCREENSHOT] Saved verify_modhub_official_detail.png")

	# Clicking "All categories" resets official_only
	ui._show_list_view()
	var btn_all_now := ui.cat_pills_hbox.get_node_or_null("BtnModHubCat_all") as Button
	btn_all_now.pressed.emit()
	await process_frame
	_check(ui.official_only == false and ui.current_category == "all", "Clicking All Categories resets official_only & category")
	_check(ui.grid_container.get_child_count() == 3, "Resetting filter restores all 3 cards (got %d)" % ui.grid_container.get_child_count())

	# Legacy server safeguard: if server ignores ?official=1 and returns non-official mods, UI filters them out cleanly
	client.simulate_legacy_server = true
	var btn_off_legacy := ui.cat_pills_hbox.get_node_or_null("BtnModHubOfficialFilter") as Button
	btn_off_legacy.pressed.emit()
	await process_frame
	_check(ui.official_only == true and ui.grid_container.get_child_count() == 2, "Client-side safeguard hides non-official mods even if server ignores ?official=1 (got %d)" % ui.grid_container.get_child_count())
	client.simulate_legacy_server = false

	print("=== ModHub Official Suite: %d passed, %d failed ===" % [passed, failed])
	quit(0 if failed == 0 else 1)
