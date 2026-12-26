extends SceneTree
## Window or full screen: the choice in Settings -> Graphics, F11 and Alt+Enter from anywhere, and that it is remembered.
## Without a screen only what was asked for is checked, not the window itself.

const MODE := preload("res://scripts/ScreenMode.gd")
var failures := 0


func _initialize() -> void:
	if OS.get_environment("RIXOF_TEST_PROFILE") != "1":
		printerr("Run with RIXOF_TEST_PROFILE=1 and an XDG_DATA_HOME of its own: it changes the settings")
		quit(1)
		return
	_run.call_deferred()


func check(ok: bool, what: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + what)
	failures += int(not ok)


func _saved() -> Variant:
	var cfg := ConfigFile.new()
	cfg.load(MODE.CFG)
	return cfg.get_value("display", "fullscreen", null)


func _key(code: Key, alt := false, echo := false) -> void:
	var e := InputEventKey.new()
	e.keycode = code
	e.physical_keycode = code
	e.alt_pressed = alt
	e.pressed = true
	e.echo = echo
	root.push_input(e)


func _run() -> void:
	check(not MODE.is_full(), "The first start is in a window")
	var main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(main)
	while not main._startup_ready:
		await process_frame
	main.boot_splash.skip_immediately()
	main.hardware_notice.skip_immediately()
	var row: Control = main.tab_graphics.get_node("ScreenMode")
	var window: Button = row.get_node("Windowed")
	var full: Button = row.get_node("FullScreen")
	check(row.visible and row.get_index() == 0, "The choice is at the top of the graphics page")
	check(window.button_pressed and not full.button_pressed, "It says: window")
	full.pressed.emit()
	check(MODE.is_full() and _saved() == true and full.button_pressed and not window.button_pressed, "Full screen chosen and saved")
	full.pressed.emit()
	check(MODE.is_full(), "Choosing it twice changes nothing")
	main._save_persistent_settings()
	check(_saved() == true, "Saving the other settings leaves it alone")
	MODE._full = false
	var again: Node = MODE.new()
	check(MODE.is_full(), "The next start is in full screen")
	again.free()
	_key(KEY_F11)
	check(not MODE.is_full() and _saved() == false and window.button_pressed, "F11: back to the window, the page shows it")
	_key(KEY_F11, false, true)
	check(not MODE.is_full(), "A key held down does not flicker")
	_key(KEY_ENTER, true)
	check(MODE.is_full(), "Alt+Enter")
	_key(KEY_ENTER)
	check(MODE.is_full(), "Enter alone does nothing here")
	main._set_app_state(main.AppState.PLAYING)
	_key(KEY_F11)
	check(not MODE.is_full(), "F11 while driving")
	main._set_app_state(main.AppState.MENU)
	for lang: String in ["ru", "en"]:
		main.language_code = lang
		Loc.set_lang(lang)
		main._refresh_settings_labels()
		check(full.text == ("ПОЛНЫЙ ЭКРАН" if lang == "ru" else "FULL SCREEN") and window.text == ("В ОКНЕ" if lang == "ru" else "WINDOW"), "Words in " + lang)
	print("Screen mode failures: ", failures)
	quit(failures)
