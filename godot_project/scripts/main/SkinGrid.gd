extends ScrollContainer
## The portraits of the characters, the chosen one marked.

signal chosen(id: String)

var occ                           # Occupants
var grid: GridContainer


func setup(occupants, columns: int) -> void:
	occ = occupants
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	grid = GridContainer.new()
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.columns = columns
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 6)
	add_child(grid)


func fill(role: String, current: String) -> void:
	for c in grid.get_children():
		grid.remove_child(c)
		c.queue_free()
	for s: Dictionary in occ.skins_for(role):
		var b := Button.new()
		b.name = "Skin_" + str(s.id).validate_node_name()
		b.custom_minimum_size = Vector2(94, 118)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.tooltip_text = occ.skin_name(s.id)
		if s.id == current:
			RixofUI.style_accent_button(b, 12, 4, 4)
		else:
			RixofUI.style_button(b, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 4, 4)
		var pic := TextureRect.new()
		pic.texture = occ.preview(s.id)
		pic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		pic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
		pic.mouse_filter = Control.MOUSE_FILTER_IGNORE
		pic.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT, Control.PRESET_MODE_MINSIZE, 3)
		pic.offset_bottom = -24
		b.add_child(pic)
		var l := Label.new()
		l.text = occ.skin_name(s.id)
		l.clip_text = true
		l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		l.mouse_filter = Control.MOUSE_FILTER_IGNORE
		l.add_theme_font_size_override("font_size", 11)
		l.add_theme_color_override("font_color", RixofUI.COL_TEXT_DARK if s.id == current else RixofUI.COL_TEXT)
		l.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
		l.offset_top = -22
		b.add_child(l)
		b.pressed.connect(func() -> void: chosen.emit(s.id))
		grid.add_child(b)
