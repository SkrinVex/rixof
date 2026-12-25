extends ColorRect
## Modal screen inside the same scaled canvas as the rest of the game.
signal confirmed
signal dismissed

const Glyph := preload("res://scripts/RixofGlyph.gd")
var panel: PanelContainer
var body: VBoxContainer
var header: HBoxContainer
var close_button: Button
var ok: Button
var _return_focus: Control
var _return_hidden := false      # the focus came from a tap: it comes back as unseen as it was


func setup(parent: Node, title: String, extent: Vector2, symbol := "save") -> void:
	name = "RixofModal"
	top_level = true
	theme = RixofUI.get_theme()
	color = Color(0.01, 0.016, 0.025, 0.68)
	parent.add_child(self)
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	_return_focus = get_viewport().gui_get_focus_owner()
	_return_hidden = _return_focus != null and not _return_focus.has_focus(true)
	get_viewport().gui_release_focus()
	var center := CenterContainer.new()
	add_child(center)
	center.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	panel = PanelContainer.new()
	panel.custom_minimum_size = extent
	RixofUI.style_panel(panel, RixofUI.COL_GRAPHITE, 3, 24, 20)
	RixofUI.add_edge_accent(panel, "top", RixofUI.COL_ACCENT, 3)
	center.add_child(panel)
	body = VBoxContainer.new()
	body.add_theme_constant_override("separation", 14)
	panel.add_child(body)
	header = HBoxContainer.new()
	header.add_theme_constant_override("separation", 10)
	body.add_child(header)
	var icon := Control.new()
	icon.custom_minimum_size.x = 28
	header.add_child(icon)
	Glyph.attach(icon, symbol, RixofUI.COL_RED if symbol == "trash" else RixofUI.COL_ACCENT, 0)
	var heading := Label.new()
	heading.text = title.to_upper()
	heading.add_theme_font_size_override("font_size", 23)
	heading.size_flags_horizontal = SIZE_EXPAND_FILL
	header.add_child(heading)
	close_button = Button.new()
	close_button.custom_minimum_size = Vector2(46, 44)
	close_button.tooltip_text = Loc.t("Close", "Закрыть")
	RixofUI.style_button(close_button)
	Glyph.attach(close_button, "close", RixofUI.COL_TEXT, 11)
	header.add_child(close_button)
	close_button.pressed.connect(dismiss)
	visibility_changed.connect(_on_visibility)


func _on_visibility() -> void:
	if visible:
		return
	if is_instance_valid(_return_focus) and _return_focus.is_visible_in_tree():
		_return_focus.grab_focus(_return_hidden)
	dismissed.emit()
	queue_free()


func dismiss() -> void:
	hide()


func actions(caption: String, danger := false, enabled := true) -> void:
	var bar := HBoxContainer.new()
	bar.alignment = BoxContainer.ALIGNMENT_END
	bar.add_theme_constant_override("separation", 10)
	body.add_child(bar)
	var cancel := Button.new()
	cancel.text = Loc.t("CANCEL", "ОТМЕНА") if enabled else Loc.t("BACK", "НАЗАД")
	cancel.custom_minimum_size = Vector2(140, 46)
	RixofUI.style_button(cancel)
	bar.add_child(cancel)
	cancel.pressed.connect(dismiss)
	ok = Button.new()
	ok.text = caption.to_upper()
	ok.custom_minimum_size = Vector2(166, 46)
	ok.disabled = not enabled
	if danger:
		RixofUI.style_danger_button(ok)
	else:
		RixofUI.style_accent_button(ok)
	bar.add_child(ok)
	ok.pressed.connect(accept)


func accept() -> void:
	if ok.disabled or not visible:
		return
	dismiss()
	confirmed.emit()


func get_ok_button() -> Button:
	return ok


static func scroll_area(parent: Control) -> ScrollContainer:
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = SIZE_EXPAND_FILL
	scroll.follow_focus = true
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	parent.add_child(scroll)
	var bar := scroll.get_v_scroll_bar()
	bar.add_theme_stylebox_override("scroll", RixofUI.box(RixofUI.COL_ASPHALT, 2, 4, 4, 0, 0))
	for state in ["grabber", "grabber_highlight", "grabber_pressed"]:
		bar.add_theme_stylebox_override(state, RixofUI.box(RixofUI.COL_ACCENT, 2, 4, 4, 0, 0))
	return scroll
