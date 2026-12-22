extends SceneTree
## Use a clean test profile. Set D to a directory for screenshots on a graphical run.
var failures := 0

func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func frame(name: String, panel: Control) -> void:
	await process_frame
	await process_frame
	var surface := panel.get_theme_stylebox("panel") as StyleBoxFlat
	check(surface != null and surface.bg_color.is_equal_approx(RixofUI.COL_GRAPHITE), name + " uses Rixof panel")
	var bounds := panel.get_global_rect()
	check(root.get_visible_rect().grow(1).encloses(bounds), name + " fits screen " + str(bounds))
	for item in panel.find_children("*", "Button", true, false):
		if item.is_visible_in_tree():
			var rect: Rect2 = item.get_global_rect()
			if rect.position.x < bounds.position.x or rect.end.x > bounds.end.x:
				check(false, name + " clipped " + item.text)
	if DisplayServer.get_name() != "headless" and OS.has_environment("D"):
		await RenderingServer.frame_post_draw
		root.get_texture().get_image().save_png(OS.get_environment("D").path_join(name + ".png"))


func _run() -> void:
	var game: Main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	var store = game.world_saves
	if not store.slots().is_empty() or FileAccess.file_exists(Main.SETTINGS_CFG_PATH):
		push_error("Run UI tests in a clean user directory")
		quit(1)
		return
	Loc.set_lang("ru")
	game.language_code = "ru"
	Loc.apply_tree(game)
	game.survey_map_pref = 0
	game._load_selected_terrain()
	game._load_initial_vehicle()
	game._set_app_state(Main.AppState.PLAYING)
	for i in 90:
		game.sim_node.step_simulation(1.0 / 30)
	game._update_all_vehicle_visuals()
	await process_frame
	if DisplayServer.get_name() != "headless":
		await RenderingServer.frame_post_draw
	game._set_app_state(Main.AppState.PAUSED)
	await frame("pause", game.pause_panel)
	check("МИР" in store.pause_button.text, "Localized pause")
	var resume := game.pause_panel.get_node("VBox/BtnResume") as Button
	var primary := resume.get_theme_stylebox("normal") as StyleBoxFlat
	check(primary != null and primary.bg_color.is_equal_approx(RixofUI.COL_ACCENT), "Amber resume button")
	check(game.replay.record.toggle_mode and game.replay.record.has_node("Glyph"), "Custom replay indicator")
	game.replay.record.button_pressed = false
	await frame("record-off", game.pause_panel)
	check(not game.replay.enabled, "Recording switch works")
	game.replay.record.button_pressed = true
	for down in [true, false]:
		var click := InputEventMouseButton.new()
		click.button_index = MOUSE_BUTTON_LEFT
		click.pressed = down
		click.position = store.pause_button.get_global_rect().get_center()
		root.push_input(click, true)
	check(store.is_open(), "Pause button opens worlds")
	if not store.is_open():
		quit(1)
		return
	await frame("empty", store.dialog.panel)
	var title := "Испытательный полигон"
	for i in ["Мост через реку", "Северный маршрут", "Пробный заезд", title]:
		store.title_edit.text = i
		store._save_pressed()
	await frame("worlds", store.dialog.panel)
	var scroll := store.rows.get_parent() as ScrollContainer
	var load_button := store.rows.find_children("*", "Button", true, false)[6] as Button
	var touch := InputEventScreenTouch.new()
	touch.position = load_button.get_global_rect().get_center()
	touch.pressed = true
	game._input(touch)
	var drag := InputEventScreenDrag.new()
	drag.position = touch.position - Vector2(0, 95)
	drag.relative = Vector2(0, -95)
	game._input(drag)
	drag.position.y -= 30
	drag.relative.y = -30
	game._input(drag)
	touch.position = drag.position
	touch.pressed = false
	game._input(touch)
	game.touch_scroll.stop_flings()
	check(scroll.scroll_vertical > 0 and game.active_modal == store.dialog, "Swipe over Load only scrolls")
	scroll.scroll_vertical = 0
	var id: String = store.slots().filter(func(rec): return rec.title == title)[0].id
	var esc := InputEventKey.new()
	esc.keycode = KEY_ESCAPE
	esc.pressed = true
	for action in ["rename", "overwrite", "copy", "delete", "load"]:
		if action in ["delete", "load"]:
			store._confirm(id, title, action == "delete")
		else:
			store._edit(id, title, action)
		await frame(action, game.active_modal.panel)
		game._input(esc)
		check(game.active_modal == store.dialog and store.is_open(), "Cancel " + action)
	store._edit(id, title, "rename")
	var field := game.active_modal.body.find_children("*", "LineEdit", true, false)[0] as LineEdit
	field.text = "Ш".repeat(48)
	field.text_submitted.emit(field.text)
	await process_frame
	check(store.inspect_world(id).save.title == "Ш".repeat(48), "Enter saves the edited title")
	store._edit(id, "Ш".repeat(48), "rename")
	field = game.active_modal.body.find_children("*", "LineEdit", true, false)[0] as LineEdit
	field.text = title
	game.active_modal.ok.pressed.emit()
	check(store.inspect_world(id).save.title == title, "Confirm button saves the edited title")
	var foreign: Dictionary = store.inspect_world(id).save
	foreign.vehicles[0].package = {"id":"zip_01","name":"Custom loader","archive":"loader.zip","source":"zip","version":"2","sha256":"a".repeat(64)}
	foreign.map = {"id":"hub_42","name":"Custom quarry","source":"modhub","hub_id":"42","version":"3","sha256":"b".repeat(64)}
	var missing: String = store._write(foreign)
	store._confirm(missing, title, false)
	await frame("missing", game.active_modal.panel)
	game.active_modal.accept()
	check(game.active_modal != store.dialog, "Missing content blocks load")
	var back := InputEventJoypadButton.new()
	back.button_index = JOY_BUTTON_B
	back.pressed = true
	game._input(back)
	game._input(esc)
	check(game.pause_panel.visible and not store.is_open() and game.app_state == Main.AppState.PAUSED, "Back restores pause")
	game._set_app_state(Main.AppState.MENU)
	store.open(false)
	await frame("menu-worlds", store.dialog.panel)
	store.dialog.dismiss()
	check(not game.pause_panel.visible, "Menu stays in menu")
	for slot in store.slots():
		DirAccess.remove_absolute(store._path(slot.id))
	game._set_app_state(Main.AppState.PLAYING)
	game.toggle_traffic_panel()
	game.traffic_panel._confirm_delete(0, "Испытательный маршрут")
	await frame("route", game.active_modal.panel)
	game._notification(Main.NOTIFICATION_WM_GO_BACK_REQUEST)
	check(game.active_modal == null, "System back closes route confirmation")
	game.queue_free()
	await process_frame
	quit(1 if failures else 0)
