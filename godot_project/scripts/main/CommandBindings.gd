extends RefCounted
## Shortcuts target the actual buttons in the current layout, including mods.
## Each input owns its hold until that same input is released.

const PAD := [JOY_BUTTON_DPAD_UP, JOY_BUTTON_DPAD_DOWN, JOY_BUTTON_Y, JOY_BUTTON_A,
	JOY_BUTTON_DPAD_LEFT, JOY_BUTTON_DPAD_RIGHT, JOY_BUTTON_X, JOY_BUTTON_B]
const SYMBOLS := ["↑", "↓", "Y", "A", "←", "→", "X", "B"]
var main: Main
var buttons: Array[Dictionary] = []
var page := 0
var pad := false
var keyboard := false
var _modifier := -1
var _poll := 0.0
var _bar: Label
var _held := {}

func _init(owner: Main) -> void:
	main = owner


func reset() -> void:
	release()
	buttons.clear()
	page = 0


func register(button: Button, key: int, toggle := false, tracks := false) -> void:
	var badge := Label.new()
	badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	badge.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	badge.add_theme_font_size_override("font_size", 11)
	badge.add_theme_color_override("font_color", Color("ffd694"))
	badge.add_theme_color_override("font_outline_color", Color("131820"))
	badge.add_theme_constant_override("outline_size", 3)
	button.add_child(badge)
	badge.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	badge.offset_right = -4
	buttons.append({"button": button, "badge": badge, "key": key, "toggle": toggle, "tracks": tracks})


func finish() -> void:
	# Two independent thumbs can hold the forward keys for both tracks.
	var ordered := buttons.filter(func(b): return b.tracks)
	ordered.append_array(buttons.filter(func(b): return not b.tracks))
	buttons.assign(ordered)
	if not is_instance_valid(_bar):
		_bar = Label.new()
		_bar.name = "CommandShortcuts"
		_bar.add_theme_font_size_override("font_size", 12)
		_bar.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var box := main.commands_panel.get_node("VBox")
		box.add_child(_bar)
		box.move_child(_bar, main.commands_scroll.get_index())
	keyboard = _keyboard_connected()
	pad = not Input.get_connected_joypads().is_empty() and (main.using_gamepad_hud or not keyboard)
	_refresh()


func _keyboard_connected() -> bool:
	if main._is_desktop_platform():
		return true
	if OS.get_name() == "Android":
		var devices: Variant = JavaClassWrapper.wrap("android.view.InputDevice")
		if devices != null:
			var ids: Variant = devices.getDeviceIds()
			if ids != null:
				for id in ids:
					var d: Variant = devices.getDevice(id)
					if d != null and not d.isVirtual() and d.getKeyboardType() == 2:
						return true
				return false
	return keyboard


func tick(delta: float) -> void:
	if not main.commands_panel.visible or buttons.is_empty():
		return
	_poll -= delta
	if _poll > 0:
		return
	_poll = 0.75
	var kb := _keyboard_connected()
	var pads := Input.get_connected_joypads()
	if _modifier >= 0 and not pads.has(_modifier):
		release()
	var use_pad := not pads.is_empty() and (pad or not kb)
	if kb != keyboard or use_pad != pad:
		keyboard = kb
		pad = use_pad
		_refresh()


func _refresh() -> void:
	if not is_instance_valid(_bar):
		return
	_bar.visible = not buttons.is_empty() and (keyboard or pad)
	var pages := ceili(buttons.size() / 8.0)
	_bar.text = Loc.t("Hold LB + button", "Удерживай LB + кнопку") if pad else Loc.t("Keys 1–8", "Клавиши 1–8")
	if pages > 1:
		_bar.text += "   ·   %d/%d   %s" % [page + 1, pages, "RB →" if pad else "9 / 0"]
	for i in buttons.size():
		var rec := buttons[i]
		var badge: Label = rec.badge
		badge.visible = _bar.visible
		var current := i >> 3 == page
		badge.text = ("LB+" + SYMBOLS[i % 8] if pad else str(i % 8 + 1)) if current else Loc.t("p.", "стр.") + str((i >> 3) + 1)
		badge.modulate.a = 1.0 if current else 0.55


func _up(ptr: int) -> void:
	if not _held.has(ptr):
		return
	var btn: Button = _held[ptr]
	_held.erase(ptr)
	main._sandbox_panels._mech_release(ptr)
	if is_instance_valid(btn) and not _held.values().has(btn):
		btn.modulate = Color.WHITE


func release() -> void:
	for ptr in _held.keys():
		_up(ptr)
	_modifier = -1


func handle(event: InputEvent) -> bool:
	var slot := -1
	var ptr := 0
	var change := 0
	var key := event is InputEventKey
	if key:
		var code: int = event.keycode
		if code >= KEY_1 and code <= KEY_8:
			slot = code - KEY_1
			ptr = -100 - slot
		elif code == KEY_9 or code == KEY_0:
			change = -1 if code == KEY_9 else 1
		else:
			return false
	elif event is InputEventJoypadButton:
		slot = PAD.find(event.button_index)
		ptr = -200 - slot - event.device * 10
	else:
		return false
	if not event.pressed and _held.has(ptr):
		_up(ptr)
		return true
	if not main.commands_panel.visible or buttons.is_empty() or main.radial_menu.visible or main._menu_scope() != main.commands_panel:
		return false
	if key:
		if event.ctrl_pressed or event.alt_pressed or event.meta_pressed:
			return false
		if not keyboard or pad:
			keyboard = true
			pad = false
			_refresh()
		if event.echo:
			return true
	else:
		if not pad:
			pad = true
			_refresh()
		if event.button_index == JOY_BUTTON_LEFT_SHOULDER:
			if event.pressed:
				_modifier = event.device
			else:
				for id in _held.keys():
					if id <= -200:
						_up(id)
				_modifier = -1
			return true
		if event.button_index == JOY_BUTTON_RIGHT_SHOULDER:
			change = 1
		elif slot < 0 or _modifier != event.device:
			return false
	if not event.pressed:
		return true
	if change != 0:
		page = posmod(page + change, ceili(buttons.size() / 8.0))
		_refresh()
		main.commands_scroll.ensure_control_visible(buttons[page * 8].button)
		return true
	var i := page * 8 + slot
	if i >= buttons.size() or _held.has(ptr):
		return true
	var rec := buttons[i]
	if rec.button.disabled:
		return true
	if rec.toggle:
		# A completed touch scroll must not swallow a hardware shortcut.
		var old := main._cmd_scroll_accum
		main._cmd_scroll_accum = 0.0
		rec.button.pressed.emit()
		main._cmd_scroll_accum = old
	else:
		_held[ptr] = rec.button
		rec.button.modulate = Color(1.3, 1.12, 0.72)
		main._sandbox_panels._mech_press(ptr, rec.key)
	return true
