extends ScrollContainer
## Everything a person can put on (PeopleGear.gd): ready sets, the colour, and all the things with their pictures.

signal changed(gear: Array)
signal told(text: String)         # about the thing just pressed

const GEAR := preload("res://scripts/main/PeopleGear.gd")
const PICS := "res://assets/characters/gear/"
const COL_SAFE := Color(0.46, 0.88, 0.56)

var gear := []
var things := {}                  # item -> its button
var sets := {}
var colors := {}
var _heads: Array = []            # [label, en, ru]


func setup(columns: int, set_columns: int) -> void:
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 7)
	add_child(vb)
	var row := _grid(vb, set_columns)
	for one: Dictionary in GEAR.SETS:
		var b := Button.new()
		b.name = "Set_" + one.id
		b.custom_minimum_size = Vector2(0, 36)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.clip_text = true
		b.add_theme_font_size_override("font_size", 12)
		b.pressed.connect(func() -> void: _change(GEAR.painted(one.gear, GEAR.color_of(gear))))
		row.add_child(b)
		sets[one.id] = b
	var chips := HBoxContainer.new()
	chips.add_theme_constant_override("separation", 5)
	vb.add_child(chips)
	for id: String in GEAR.COLORS:
		var b := Button.new()
		b.name = "Color_" + id
		b.custom_minimum_size = Vector2(0, 32)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.pressed.connect(func() -> void: _change(GEAR.painted(gear, id)))
		chips.add_child(b)
		colors[id] = b
	for part: Array in [["ON THE HEAD", "НА ГОЛОВУ", true], ["ON THE BODY", "НА ТЕЛО", false]]:
		var l := Label.new()
		l.add_theme_font_size_override("font_size", 11)
		l.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		vb.add_child(l)
		_heads.append([l, part[1], part[0]])
		var grid := _grid(vb, columns)
		for item: String in GEAR.ITEMS:
			if (GEAR.ITEMS[item].place in ["head", "face"]) == part[2]:
				grid.add_child(_thing(item))


static func _grid(parent: Control, columns: int) -> GridContainer:
	var g := GridContainer.new()
	g.columns = columns
	g.add_theme_constant_override("h_separation", 6)
	g.add_theme_constant_override("v_separation", 6)
	parent.add_child(g)
	return g


func _thing(item: String) -> Button:
	var b := Button.new()
	b.name = "Gear_" + item
	b.custom_minimum_size = Vector2(94, 104)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.pressed.connect(func() -> void:
		_change(GEAR.toggled(gear, item))
		told.emit(GEAR.title(item) + ": " + GEAR.promise(item)))
	var pic := TextureRect.new()
	pic.texture = load(PICS + item + ".png")
	pic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	pic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	pic.mouse_filter = Control.MOUSE_FILTER_IGNORE
	pic.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT, Control.PRESET_MODE_MINSIZE, 3)
	pic.offset_bottom = -21
	b.add_child(pic)
	var l := Label.new()
	l.name = "Title"
	l.clip_text = true
	l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.add_theme_font_size_override("font_size", 11)
	l.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	l.offset_top = -21
	l.offset_left = 2
	l.offset_right = -2
	b.add_child(l)
	var best := 0.0
	for v: float in GEAR.ITEMS[item].get("blow", {}).values():
		best = maxf(best, v)
	if best > 0.0:
		var n := Label.new()
		n.text = "%d%%" % roundi(best * 100.0)
		n.mouse_filter = Control.MOUSE_FILTER_IGNORE
		n.add_theme_font_size_override("font_size", 10)
		n.add_theme_color_override("font_color", COL_SAFE)
		n.add_theme_stylebox_override("normal", RixofUI.box(RixofUI.graphite(0.85), 6, 5, 5, 0, 0))
		n.position = Vector2(4, 4)
		b.add_child(n)
	things[item] = b
	return b


func _change(to: Array) -> void:
	show_gear(to)
	changed.emit(gear)


## Marks what is on.
func show_gear(worn: Array) -> void:
	gear = worn
	for h: Array in _heads:
		h[0].text = Loc.t(h[2], h[1])
	for item: String in things:
		var b: Button = things[item]
		var on := gear.has(item)
		if on:
			RixofUI.style_accent_button(b, 12, 4, 4)
		else:
			RixofUI.style_button(b, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 4, 4)
		var l: Label = b.get_node("Title")
		l.text = GEAR.title(item)
		l.add_theme_color_override("font_color", RixofUI.COL_TEXT_DARK if on else RixofUI.COL_TEXT)
		b.tooltip_text = GEAR.title(item) + ": " + GEAR.promise(item)
	for one: Dictionary in GEAR.SETS:
		sets[one.id].text = Loc.t(one.en, one.ru).to_upper()
		RixofUI.style_pill_tab(sets[one.id], GEAR.things(gear) == GEAR.things(GEAR.clean(one.gear)), 12, 6, 4)
	for id: String in colors:
		var chip := RixofUI.box(GEAR.COLORS[id], 9, 0, 0, 0, 0)
		if id == GEAR.color_of(gear) and not gear.is_empty():
			chip.set_border_width_all(3)
			chip.border_color = RixofUI.COL_TEXT if GEAR.COLORS[id].get_luminance() < 0.6 else RixofUI.COL_ACCENT
		elif GEAR.COLORS[id].get_luminance() < 0.15:      # black on a black panel
			chip.set_border_width_all(1)
			chip.border_color = RixofUI.COL_TEXT_MUTED
		for state: String in ["normal", "hover", "pressed", "focus", "disabled"]:
			colors[id].add_theme_stylebox_override(state, chip)
		colors[id].disabled = gear.is_empty()
		colors[id].modulate.a = 0.35 if gear.is_empty() else 1.0


## How much of a blow each part of the body is spared.
class Shield extends GridContainer:
	const GEAR := preload("res://scripts/main/PeopleGear.gd")
	var values := {}
	var _names := {}

	func _init(font_size := 11) -> void:
		columns = 4
		add_theme_constant_override("h_separation", 8)
		add_theme_constant_override("v_separation", 1)
		for part: String in ["head", "elbow", "neck", "hand", "chest", "knee", "pelvis", "foot"]:
			var what := Label.new()
			what.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			var number := Label.new()
			number.custom_minimum_size = Vector2(38, 0)
			number.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			RixofUI.apply_mono(number)
			for l: Label in [what, number]:
				l.add_theme_font_size_override("font_size", font_size)
				add_child(l)
			_names[part] = what
			values[part] = number

	func show_gear(gear: Array) -> void:
		var saves: Dictionary = GEAR.blows(gear)
		for part: String in values:
			var v := float(saves.get(part, 0.0))
			_names[part].text = Loc.t(GEAR.PART_NAMES[part][0], GEAR.PART_NAMES[part][1]).capitalize()
			values[part].text = "−%d%%" % roundi(v * 100.0) if v > 0.0 else "—"
			values[part].add_theme_color_override("font_color", Color(0.46, 0.88, 0.56) if v > 0.0 else RixofUI.COL_TEXT_MUTED)
