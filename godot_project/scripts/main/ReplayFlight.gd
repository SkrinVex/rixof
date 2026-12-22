extends Control
## Free camera touch zones stay in place when the overlay is hidden for recording.
const Stick := preload("res://scripts/TouchJoystick.gd")
var stick := Stick.new()
var up: Button
var down: Button
var _owners := {}
var available := OS.has_feature("mobile") or DisplayServer.is_touchscreen_available()


func setup(parent: Control) -> void:
	name = "Flight"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(self)
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	stick.label_text = Loc.t("MOVE", "ПОЛЁТ")
	add_child(stick)
	stick.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	stick.offset_left = 64
	stick.offset_right = 268
	stick.offset_top = -364
	stick.offset_bottom = -160
	up = _height_button(Loc.t("UP", "ВВЕРХ"), -333)
	down = _height_button(Loc.t("DOWN", "ВНИЗ"), -252)


func _height_button(text: String, top: int) -> Button:
	var btn := Button.new()
	btn.text = text
	btn.mouse_filter = Control.MOUSE_FILTER_IGNORE
	btn.focus_mode = Control.FOCUS_NONE
	btn.toggle_mode = true
	btn.add_theme_font_size_override("font_size", 16)
	RixofUI.style_button(btn, RixofUI.graphite(0.82))
	btn.add_theme_stylebox_override("pressed", RixofUI.box(RixofUI.COL_ACCENT, 2, 14, 14, 8, 8))
	btn.add_theme_color_override("font_pressed_color", RixofUI.COL_TEXT_DARK)
	add_child(btn)
	btn.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	btn.offset_left = -192
	btn.offset_right = -72
	btn.offset_top = top
	btn.offset_bottom = top + 70
	return btn


func reset() -> void:
	_owners.clear()
	stick.release()
	up.button_pressed = false
	down.button_pressed = false


func direction() -> Vector3:
	return Vector3(stick.stick_vec.x, int(up.button_pressed) - int(down.button_pressed), -stick.stick_vec.y)


func handle_touch(event: InputEvent) -> bool:
	if event is InputEventScreenTouch:
		if not event.pressed or event.canceled:
			if not _owners.has(event.index):
				return false
			var zone: Control = _owners[event.index]
			_owners.erase(event.index)
			if zone == stick:
				stick.release()
			else:
				zone.button_pressed = false
			return true
		for zone in [stick, up, down]:
			if zone.get_global_rect().has_point(event.position) and not _owners.values().has(zone):
				_owners[event.index] = zone
				if zone == stick:
					stick.update_from_global_pos(event.position)
				else:
					zone.button_pressed = true
				return true
	elif event is InputEventScreenDrag and _owners.has(event.index):
		if _owners[event.index] == stick:
			stick.update_from_global_pos(event.position)
		return true
	return false
