extends Node
## On a computer: the game in a window or on the whole screen. Loaded before the game itself (autoload), so it opens the way it was
## left. Plain full screen, not the exclusive one: the picture does not blink on Alt+Tab, and screen recorders and the system's file
## windows work over it. Everything is static: the settings page and the keys use it through the script.

const CFG := "user://rixof_settings.cfg"

static var _full := false                    # what was asked for
static var _before := DisplayServer.WINDOW_MODE_WINDOWED


func _init() -> void:
	var cfg := ConfigFile.new()
	if available() and cfg.load(CFG) == OK and bool(cfg.get_value("display", "fullscreen", false)):
		_apply(true)


static func available() -> bool:
	return OS.has_feature("pc")


static func is_full() -> bool:
	if DisplayServer.get_name() == "headless":
		return _full
	return DisplayServer.window_get_mode() in [DisplayServer.WINDOW_MODE_FULLSCREEN, DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN]


static func set_full(on: bool) -> void:
	if not available():
		return
	if on != is_full():
		_apply(on)
	var cfg := ConfigFile.new()
	cfg.load(CFG)
	cfg.set_value("display", "fullscreen", on)
	cfg.save(CFG)


static func _apply(on: bool) -> void:
	if on:
		_before = DisplayServer.WINDOW_MODE_MAXIMIZED if DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_MAXIMIZED else DisplayServer.WINDOW_MODE_WINDOWED
	_full = on
	DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_FULLSCREEN if on else _before)


## F11 or Alt+Enter, wherever the player is. True: the key is used up.
static func handle(event: InputEvent) -> bool:
	var key := event as InputEventKey
	if key == null or not key.pressed or not available():
		return false
	if key.keycode != KEY_F11 and not (key.alt_pressed and key.keycode in [KEY_ENTER, KEY_KP_ENTER]):
		return false
	if not key.echo:
		set_full(not is_full())
	return true
