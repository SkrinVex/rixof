extends VBoxContainer
class_name PlatesPage
## Number plate tab of the configurator: country, characters, where the plates stand. Everything applies at once.

signal changed(cfg: Dictionary)
signal look_requested(rear: bool)
signal closed

const PlatesScript := preload("res://scripts/main/Plates.gd")
const ORDER := ["ru", "kz", "by", "ua", "de", "pl", "eu", "own"]
const SLIDERS := [["up", "Height", "Высота"], ["side", "To the side", "Вбок"], ["tilt", "Tilt", "Наклон"]]
const COL_OK_BG := Color(0.14, 0.48, 0.30, 0.94)
const COL_OK_HOV := Color(0.18, 0.58, 0.36, 0.98)

var cfg := {}               # what the car wears; {} = no plates
var nickname := ""
var _end := "rear"          # the plate the sliders move
var _texts := {}            # style -> [text, region] typed before, to come back to
var _face: PlateFace
var _frame: AspectRatioContainer
var _stage_card: PanelContainer
var _empty_hint: Label
var _styles := {}
var _body: VBoxContainer
var _input_card: PanelContainer
var _keys_card: PanelContainer
var _pos_card: PanelContainer
var _text: LineEdit
var _region: LineEdit
var _text_label: Label
var _region_box: VBoxContainer
var _region_label: Label
var _hint: Label
var _flag: Button
var _random: Button
var _nick: Button
var _own: VBoxContainer
var _badges: Array[Button] = []
var _looks: Array[Button] = []
var _ends := {}             # end -> [select button, on/off button, shape button]
var _end_rows := {}         # end -> HBoxContainer
var _has_front := true
var _default_square := false
var _rows := {}
var _quiet := false
var _keys: GridContainer    # only what may come next; the system keyboard would cover the menu on a phone
var _field_now := "text"


func _init() -> void:
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_theme_constant_override("separation", 10)


func _ready() -> void:
	_stage_card = PanelContainer.new()
	_stage_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.96), 14, 12, 12, 12, 12))
	add_child(_stage_card)
	var stage_vb := VBoxContainer.new()
	stage_vb.add_theme_constant_override("separation", 6)
	_stage_card.add_child(stage_vb)

	_frame = AspectRatioContainer.new()
	_frame.ratio = PlateFace.SIZE_MM.x / PlateFace.SIZE_MM.y
	_frame.custom_minimum_size = Vector2(0, 68)
	_face = PlateFace.new()
	_frame.add_child(_face)
	stage_vb.add_child(_frame)

	_empty_hint = _note()
	_empty_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_hint.text = Loc.t("Select a country or custom text below to mount plates.", "Выберите страну или свой текст ниже, чтобы установить номера.")
	stage_vb.add_child(_empty_hint)

	add_child(RixofUI.make_section_header("COUNTRY / FORMAT", 2, "СТРАНА И ФОРМАТ"))
	var grid := GridContainer.new()
	grid.columns = 4
	grid.add_theme_constant_override("h_separation", 5)
	grid.add_theme_constant_override("v_separation", 5)
	add_child(grid)
	for id: String in ORDER:
		var b := _button("BtnPlate_" + id, 38)
		b.add_theme_font_size_override("font_size", 11)
		b.pressed.connect(choose.bind(id))
		grid.add_child(b)
		_styles[id] = b

	_body = VBoxContainer.new()
	_body.add_theme_constant_override("separation", 10)
	add_child(_body)

	# Plate Text & Controls Card
	_input_card = PanelContainer.new()
	_input_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.98), 14, 12, 12, 12, 12))
	_body.add_child(_input_card)
	var in_vb := VBoxContainer.new()
	in_vb.add_theme_constant_override("separation", 8)
	_input_card.add_child(in_vb)

	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 6)
	in_vb.add_child(line)
	var text_box := _field()
	text_box.box.size_flags_stretch_ratio = 2.4
	line.add_child(text_box.box)
	_text = text_box.edit
	_text.name = "PlateText"
	_text_label = text_box.label
	var region := _field()
	line.add_child(region.box)
	_region = region.edit
	_region.name = "PlateRegion"
	_region_box = region.box
	_region_label = region.label
	_text.text_changed.connect(_typed.bind("text"))
	_region.text_changed.connect(_typed.bind("region"))
	for e: LineEdit in [_text, _region]:
		e.text_submitted.connect(func(_t: String): e.release_focus())
		e.focus_exited.connect(func():
			if not _text.has_focus() and not _region.has_focus():
				_show.call_deferred())
	_text.focus_entered.connect(_pick_field.bind("text"))
	_region.focus_entered.connect(_pick_field.bind("region"))
	_face.mouse_filter = Control.MOUSE_FILTER_STOP
	_face.gui_input.connect(func(e: InputEvent):
		if e is InputEventMouseButton and e.pressed and e.button_index == MOUSE_BUTTON_LEFT and not cfg.is_empty():
			(_region if _region_box.visible and _on_region(e.position / _face.size) else _text).grab_focus())

	_keys_card = PanelContainer.new()
	_keys_card.visible = false
	_keys_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.98), 12, 8, 8, 8, 8))
	in_vb.add_child(_keys_card)
	_keys = GridContainer.new()
	_keys.name = "PlateKeys"
	_keys.columns = 7
	_keys.add_theme_constant_override("h_separation", 4)
	_keys.add_theme_constant_override("v_separation", 4)
	_keys_card.add_child(_keys)

	_hint = _note()
	in_vb.add_child(_hint)

	var act_row := HBoxContainer.new()
	act_row.add_theme_constant_override("separation", 6)
	in_vb.add_child(act_row)
	_random = _button("BtnPlateRandom", 38)
	_random.pressed.connect(func():
		var r := PlateFace.random(cfg.style)
		_change({"text": r.text, "region": r.region}))
	act_row.add_child(_random)
	_flag = _button("BtnPlateFlag", 38)
	_flag.pressed.connect(func(): _change({"flag": not cfg.flag}))
	act_row.add_child(_flag)

	_nick = _button("BtnPlateNick", 38)
	_nick.pressed.connect(func(): _change({"text": PlateFace.filter("own", "text", nickname)}))
	in_vb.add_child(_nick)

	_own = VBoxContainer.new()
	_own.add_theme_constant_override("separation", 8)
	in_vb.add_child(_own)
	var badges := GridContainer.new()
	badges.columns = 6
	badges.add_theme_constant_override("h_separation", 4)
	badges.add_theme_constant_override("v_separation", 4)
	_own.add_child(badges)
	for code: String in PlateFace.BADGES:
		var b := _button("BtnPlateBadge_" + code, 36)
		b.text = code.to_upper() if code else "—"
		b.pressed.connect(func(): _change({"badge": code, "flag": true}))
		badges.add_child(b)
		_badges.append(b)
	var looks := HBoxContainer.new()
	looks.add_theme_constant_override("separation", 5)
	_own.add_child(looks)
	for i in PlateFace.LOOKS.size():
		var b := Button.new()
		b.name = "BtnPlateLook_%d" % i
		b.custom_minimum_size = Vector2(0, 38)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.focus_mode = Control.FOCUS_NONE
		var look_bg: Color = PlateFace.LOOKS[i][0]
		RixofUI.style_button(b, look_bg, look_bg.lerp(Color.GRAY, 0.18), 10, 4, 4, true)
		for state: String in ["font_color", "font_hover_color", "font_pressed_color"]:
			b.add_theme_color_override(state, PlateFace.LOOKS[i][1])
		b.pressed.connect(func(): _change({"look": i}))
		looks.add_child(b)
		_looks.append(b)

	# Placement & Format Card
	_body.add_child(RixofUI.make_section_header("MOUNTING & POSITION", 4, "КРЕПЛЕНИЕ И ПОЗИЦИЯ"))
	_pos_card = PanelContainer.new()
	_pos_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.98), 14, 12, 12, 12, 12))
	_body.add_child(_pos_card)
	var pos_vb := VBoxContainer.new()
	pos_vb.add_theme_constant_override("separation", 8)
	_pos_card.add_child(pos_vb)

	for end: String in ["rear", "front"]:
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 5)
		pos_vb.add_child(row)
		_end_rows[end] = row
		var pick := _button("BtnPlateEnd_" + end, 38)
		pick.pressed.connect(func():
			_end = end
			_show()
			look_requested.emit(end == "rear"))
		row.add_child(pick)
		var shape := _button("BtnPlateShape_" + end, 38)
		shape.size_flags_horizontal = Control.SIZE_SHRINK_END
		shape.custom_minimum_size.x = 88
		shape.pressed.connect(func():
			_end = end
			look_requested.emit(end == "rear")
			_change({end + "_square": not cfg[end + "_square"], end: true}))
		row.add_child(shape)
		var on := _button("BtnPlateOn_" + end, 38)
		on.size_flags_horizontal = Control.SIZE_SHRINK_END
		on.custom_minimum_size.x = 58
		on.pressed.connect(func():
			_end = end
			look_requested.emit(end == "rear")
			_change({end: not cfg[end]}))
		row.add_child(on)
		_ends[end] = [pick, on, shape]

	pos_vb.add_child(HSeparator.new())
	for spec: Array in SLIDERS:
		var box := VBoxContainer.new()
		box.add_theme_constant_override("separation", 2)
		pos_vb.add_child(box)
		var top := HBoxContainer.new()
		box.add_child(top)
		var name_label := _note()
		name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_label.add_theme_color_override("font_color", RixofUI.COL_TEXT)
		top.add_child(name_label)
		var value := _note()
		value.autowrap_mode = TextServer.AUTOWRAP_OFF
		value.add_theme_font_override("font", RixofUI.mono_bold_font())
		value.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
		top.add_child(value)
		var s := HSlider.new()
		s.name = "PlateSlider_" + spec[0]
		s.min_value = PlatesScript.LIMITS[spec[0]][0]
		s.max_value = PlatesScript.LIMITS[spec[0]][1]
		s.step = 1.0
		s.custom_minimum_size = Vector2(0, 28)
		RixofUI.style_slider(s)
		s.value_changed.connect(func(v: float):
			if not _quiet:
				_change({_end + "_" + spec[0]: v}))
		box.add_child(s)
		_rows[spec[0]] = {"slider": s, "name": name_label, "value": value}

	var off := _button("BtnPlateOff", 40)
	off.add_theme_font_override("font", RixofUI.ui_bold_font())
	RixofUI.style_button(off, Color(RixofUI.COL_RED.r, RixofUI.COL_RED.g, RixofUI.COL_RED.b, 0.20), Color(RixofUI.COL_RED.r, RixofUI.COL_RED.g, RixofUI.COL_RED.b, 0.34), 10, 12, 8, false)
	off.add_theme_color_override("font_color", RixofUI.COL_RED_HOVER)
	off.add_theme_color_override("font_hover_color", RixofUI.COL_RED_HOVER)
	off.pressed.connect(func():
		cfg = {}
		_show()
		changed.emit({}))
	_body.add_child(off)
	_ends["off"] = [off]
	_show()
	visibility_changed.connect(_opened)


func refresh_theme() -> void:
	if _stage_card != null:
		_stage_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.96), 14, 12, 12, 12, 12))
	if _input_card != null:
		_input_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.98), 14, 12, 12, 12, 12))
	if _keys_card != null:
		_keys_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.98), 12, 8, 8, 8, 8))
	if _pos_card != null:
		_pos_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.98), 14, 12, 12, 12, 12))
	if _text != null:
		RixofUI.style_input(_text)
	if _region != null:
		RixofUI.style_input(_region)
	for k in _rows.keys():
		RixofUI.style_slider(_rows[k].slider)
		_rows[k].value.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
		_rows[k].name.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	RixofUI.refresh_section_headers(self)
	_show()


## Where the preview shows the region
func _on_region(at: Vector2) -> bool:
	if _face.square:
		return at.y > 0.5 and (at.x > 0.58 if cfg.style == "ru" else (at.x < 0.32 and cfg.style == "kz"))
	return at.x > 0.74 and cfg.style in ["ru", "kz"]


func _button(id: String, height: int) -> Button:
	var b := Button.new()
	b.name = id
	b.custom_minimum_size = Vector2(0, height)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.focus_mode = Control.FOCUS_NONE
	b.clip_text = true
	b.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	b.add_theme_font_size_override("font_size", 11)
	_paint(b, false)
	return b


func _paint(b: Button, on: bool, surface_card: bool = false) -> void:
	if on:
		b.add_theme_font_override("font", RixofUI.ui_bold_font())
		RixofUI.style_button(b, RixofUI.COL_ACCENT, RixofUI.COL_ACCENT_HOVER, 10, 6, 6, true)
	else:
		b.add_theme_font_override("font", RixofUI.ui_font())
		var bg := RixofUI.asphalt(0.96) if surface_card else RixofUI.card(0.98)
		RixofUI.style_button(b, bg, RixofUI.COL_ASPHALT_HOVER, 10, 6, 6, false)


func _note() -> Label:
	var l := Label.new()
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_font_size_override("font_size", 11)
	l.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	return l


func _field() -> Dictionary:
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 3)
	var label := _note()
	box.add_child(label)
	var edit := LineEdit.new()
	edit.custom_minimum_size = Vector2(0, 42)
	edit.add_theme_font_override("font", RixofUI.mono_bold_font())
	edit.add_theme_font_size_override("font_size", 16)
	RixofUI.style_input(edit)
	box.add_child(edit)
	return {"box": box, "label": label, "edit": edit}


## The vehicle that is being edited now
func show_vehicle(raw: Variant, nick: String, has_front: bool = true, default_square: bool = false) -> void:
	cfg = PlatesScript.clean(raw)
	nickname = nick
	_has_front = has_front
	_default_square = default_square
	if not _has_front:
		_end = "rear"
	_show()


func _pick_field(field: String) -> void:
	_field_now = field
	_edit().set_deferred("caret_column", _edit().text.length())
	_show_keys()
	var scroll := get_parent()
	while scroll != null and not scroll is ScrollContainer:
		scroll = scroll.get_parent()
	if scroll != null and _keys.visible:
		(scroll as ScrollContainer).ensure_control_visible.call_deferred(_keys_card)


func _opened() -> void:
	if not is_visible_in_tree():
		closed.emit()
	elif not cfg.is_empty():
		look_requested.emit(_end == "rear")


func _edit() -> LineEdit:
	return _text if _field_now == "text" else _region


func _show_keys() -> void:
	var on: bool = not cfg.is_empty() and cfg.style != "own" and (_text.has_focus() or _region.has_focus())
	_keys.visible = on
	if _keys_card != null:
		_keys_card.visible = on
	if not on:
		return
	var now := _edit().text
	if now.length() >= PlateFace.most(cfg.style, _field_now):
		now = ""
	var chars := PackedStringArray()
	for c: String in "0123456789" + PlateFace.STYLES[cfg.style].letters + "-":
		if PlateFace.filter(cfg.style, _field_now, now + c).length() > now.length():
			chars.append(c)
	chars.append("⌫")
	while _keys.get_child_count() < chars.size():
		var b := _button("Key%d" % _keys.get_child_count(), 38)
		b.add_theme_font_override("font", RixofUI.mono_bold_font())
		b.add_theme_font_size_override("font_size", 15)
		RixofUI.style_button(b, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 8, 4, 4, false)
		b.pressed.connect(func(): press_key(b.text))
		_keys.add_child(b)
	for i in _keys.get_child_count():
		_keys.get_child(i).visible = i < chars.size()
		if i < chars.size():
			_keys.get_child(i).text = chars[i]


func press_key(c: String) -> void:
	var edit := _edit()
	var now := edit.text
	if c == "⌫":
		if now.is_empty() and _field_now == "region":
			_text.grab_focus()
			edit = _text
			now = edit.text
		now = now.left(-1)
	else:
		if now.length() >= PlateFace.most(cfg.style, _field_now):
			now = ""
		now = PlateFace.filter(cfg.style, _field_now, now + c)
	edit.text = now
	edit.caret_column = now.length()
	_typed(now, _field_now)
	if c != "⌫" and _field_now == "text" and _region_box.visible and now.length() >= PlateFace.most(cfg.style, "text"):
		_region.grab_focus()
	_show_keys()


## Another country or the player's own text; the places of the plates stay.
func choose(style: String) -> void:
	if not cfg.is_empty():
		_texts[cfg.style] = [cfg.text, cfg.region]
	var next := PlatesScript.sample(style)
	if style == "own" and not PlateFace.filter("own", "text", nickname).is_empty():
		next.text = PlateFace.filter("own", "text", nickname)
	if _texts.has(style):
		next.text = _texts[style][0]
		next.region = _texts[style][1]
	var first := cfg.is_empty()
	for key: String in cfg:
		if not key in ["style", "text", "region"]:
			next[key] = cfg[key]
	if first and _default_square:
		next["rear_square"] = true
		if not _has_front:
			next["front"] = false
	cfg = PlatesScript.clean(next)
	_show()
	changed.emit(cfg.duplicate())
	if first:
		look_requested.emit(_end == "rear")


func _change(values: Dictionary) -> void:
	var next := PlatesScript.clean(cfg.merged(values, true))
	if next.is_empty():
		return
	cfg = next
	_show()
	changed.emit(cfg.duplicate())


## Only what fits the pattern stays in the field; the car gets the number once it is complete.
func _typed(raw: String, field: String) -> void:
	var edit: LineEdit = _text if field == "text" else _region
	var good := PlateFace.filter(cfg.style, field, raw)
	if good != raw:
		var at := edit.caret_column - (raw.length() - good.length())
		edit.text = good
		edit.caret_column = maxi(at, 0)
	var text := PlateFace.filter(cfg.style, "text", _text.text)
	var region := PlateFace.filter(cfg.style, "region", _region.text)
	var next := PlatesScript.clean(cfg.merged({"text": text, "region": region}, true))
	_face.cfg = cfg.merged({"text": text, "region": region}, true)
	_mark_hint(not next.is_empty())
	if not next.is_empty() and next != cfg:
		cfg = next
		changed.emit(cfg.duplicate())
	_show_keys()


func _mark_hint(ok: bool) -> void:
	_hint.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED if ok else RixofUI.COL_ACCENT)


func _show() -> void:
	if _face == null:
		return
	var worn := not cfg.is_empty()
	_frame.visible = worn
	if _empty_hint != null:
		_empty_hint.visible = not worn
		_empty_hint.text = Loc.t("Select a country or custom text below to mount plates.", "Выберите страну или свой текст ниже, чтобы установить номера.")
	_body.visible = worn
	if worn:
		_face.square = cfg[_end + "_square"]
		_frame.ratio = PlateFace.measure(cfg.style, _face.square).aspect()
		_frame.custom_minimum_size.y = 104 if _face.square else 68
	_face.cfg = cfg
	for id: String in _styles:
		_styles[id].text = Loc.t(PlateFace.STYLES[id].en, PlateFace.STYLES[id].ru)
		_paint(_styles[id], worn and cfg.style == id, false)
	if not worn:
		return
	var spec: Dictionary = PlateFace.STYLES[cfg.style]
	if _text.text != cfg.text: _text.text = cfg.text
	if _region.text != cfg.region: _region.text = cfg.region
	for e: LineEdit in [_text, _region]:
		e.virtual_keyboard_enabled = cfg.style == "own"
	_show_keys()
	_text.max_length = PlateFace.most(cfg.style, "text") + 1
	_region.max_length = PlateFace.most(cfg.style, "region") + 1
	_region_box.visible = not (spec.region as Array).is_empty()
	_text_label.text = Loc.t("Text", "Текст") if cfg.style in ["own", "eu"] else Loc.t("Number", "Номер")
	_region_label.text = Loc.t(spec.region_en, spec.region_ru)
	_hint.text = PlateFace.rule(cfg.style, "text")
	if _region_box.visible:
		_hint.text = "%s: %s\n%s: %s" % [_text_label.text, _hint.text, _region_label.text, PlateFace.rule(cfg.style, "region")]
	if spec.letters.length() in range(1, 20):
		_hint.text += "\n" + Loc.t("Letters: ", "Буквы: ") + " ".join(PackedStringArray(Array(spec.letters.split(""))))
	_mark_hint(true)
	_random.visible = cfg.style != "own"
	_random.text = Loc.t("RANDOM", "СЛУЧАЙНЫЙ")
	_paint(_random, false, true)
	_nick.visible = cfg.style == "own" and not nickname.is_empty()
	_nick.text = Loc.t("MY NICKNAME: ", "МОЙ НИК: ") + nickname
	_paint(_nick, false, true)
	_flag.visible = cfg.style != "own"
	_flag.text = Loc.t("FLAG: ", "ФЛАГ: ") + (Loc.t("ON", "ЕСТЬ") if cfg.flag else Loc.t("OFF", "НЕТ"))
	_paint(_flag, cfg.flag, true)
	_own.visible = cfg.style == "own"
	for i in _badges.size():
		_paint(_badges[i], PlateFace.BADGES[i] == cfg.badge, true)
	for i in _looks.size():
		_looks[i].text = "✓" if i == cfg.look else ""
	for end: String in ["rear", "front"]:
		if _end_rows.has(end):
			_end_rows[end].visible = true if end == "rear" else _has_front
		_ends[end][0].text = Loc.t("REAR PLATE", "ЗАДНИЙ") if end == "rear" else Loc.t("FRONT PLATE", "ПЕРЕДНИЙ")
		_paint(_ends[end][0], end == _end, true)
		var is_on := bool(cfg[end])
		_ends[end][1].text = Loc.t("ON", "ЕСТЬ") if is_on else Loc.t("OFF", "НЕТ")
		if is_on:
			RixofUI.style_button(_ends[end][1], COL_OK_BG, COL_OK_HOV, 10, 6, 6, false)
			_ends[end][1].add_theme_font_override("font", RixofUI.ui_bold_font())
		else:
			_paint(_ends[end][1], false, true)
		var is_sq := bool(cfg[end + "_square"])
		_ends[end][2].text = Loc.t("SQUARE", "КВАДРАТ") if is_sq else Loc.t("LONG", "ДЛИННЫЙ")
		_paint(_ends[end][2], false, true)
	_ends.off[0].text = Loc.t("REMOVE THE PLATES", "СНЯТЬ НОМЕРА")
	_quiet = true
	for row: Array in SLIDERS:
		var r: Dictionary = _rows[row[0]]
		r.slider.value = cfg[_end + "_" + row[0]]
		r.slider.editable = cfg[_end]
		r.name.text = Loc.t(row[1], row[2])
		r.value.text = (("%+d°" if row[0] == "tilt" else Loc.t("%+d cm", "%+d см")) % roundi(cfg[_end + "_" + row[0]]))
	_quiet = false
