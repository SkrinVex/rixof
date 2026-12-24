extends VBoxContainer
class_name PlatesPage
## Number plate tab of the configurator: country, characters, where the plates stand. Everything applies at once.

signal changed(cfg: Dictionary)
signal look_requested(rear: bool)
signal closed

const PlatesScript := preload("res://scripts/main/Plates.gd")
const DIM := Color(0.68, 0.74, 0.82)
const ORDER := ["ru", "kz", "by", "ua", "de", "pl", "eu", "own"]
const SLIDERS := [["up", "Height", "Высота"], ["side", "To the side", "Вбок"], ["tilt", "Tilt", "Наклон"]]

var cfg := {}               # what the car wears; {} = no plates
var nickname := ""
var _end := "rear"          # the plate the sliders move
var _texts := {}            # style -> [text, region] typed before, to come back to
var _face: PlateFace
var _frame: AspectRatioContainer
var _styles := {}
var _body: VBoxContainer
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
var _ends := {}             # end -> [select button, on/off button]
var _rows := {}
var _quiet := false
var _keys: GridContainer    # only what may come next; the system keyboard would cover the menu on a phone
var _field_now := "text"


func _init() -> void:
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_theme_constant_override("separation", 9)


func _ready() -> void:
	_frame = AspectRatioContainer.new()
	_frame.ratio = PlateFace.SIZE_MM.x / PlateFace.SIZE_MM.y
	_frame.custom_minimum_size = Vector2(0, 66)
	_face = PlateFace.new()
	_frame.add_child(_face)
	add_child(_frame)
	var grid := GridContainer.new()
	grid.columns = 4
	grid.add_theme_constant_override("h_separation", 5)
	grid.add_theme_constant_override("v_separation", 5)
	add_child(grid)
	for id: String in ORDER:
		var b := _button("BtnPlate_" + id, 42)
		b.add_theme_font_size_override("font_size", 11)
		b.pressed.connect(choose.bind(id))
		grid.add_child(b)
		_styles[id] = b
	_body = VBoxContainer.new()
	_body.add_theme_constant_override("separation", 9)
	add_child(_body)

	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 6)
	_body.add_child(line)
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
		e.focus_exited.connect(func():        # an unfinished number goes back to the one on the car
			if not _text.has_focus() and not _region.has_focus():
				_show.call_deferred())
	_text.focus_entered.connect(_pick_field.bind("text"))
	_region.focus_entered.connect(_pick_field.bind("region"))
	_face.mouse_filter = Control.MOUSE_FILTER_STOP
	_face.gui_input.connect(func(e: InputEvent):
		if e is InputEventMouseButton and e.pressed and e.button_index == MOUSE_BUTTON_LEFT and not cfg.is_empty():
			(_region if _region_box.visible and _on_region(e.position / _face.size) else _text).grab_focus())
	_keys = GridContainer.new()
	_keys.name = "PlateKeys"
	_keys.columns = 7
	_keys.add_theme_constant_override("h_separation", 4)
	_keys.add_theme_constant_override("v_separation", 4)
	_body.add_child(_keys)
	_hint = _note()
	_body.add_child(_hint)

	_random = _button("BtnPlateRandom", 40)
	_random.pressed.connect(func():
		var r := PlateFace.random(cfg.style)
		_change({"text": r.text, "region": r.region}))
	_body.add_child(_random)
	_nick = _button("BtnPlateNick", 40)
	_nick.pressed.connect(func(): _change({"text": PlateFace.filter("own", "text", nickname)}))
	_body.add_child(_nick)
	_flag = _button("BtnPlateFlag", 40)
	_flag.pressed.connect(func(): _change({"flag": not cfg.flag}))
	_body.add_child(_flag)

	_own = VBoxContainer.new()
	_own.add_theme_constant_override("separation", 6)
	_body.add_child(_own)
	var badges := GridContainer.new()
	badges.columns = 6
	badges.add_theme_constant_override("h_separation", 4)
	_own.add_child(badges)
	for code: String in PlateFace.BADGES:
		var b := _button("BtnPlateBadge_" + code, 40)
		b.text = code.to_upper() if code else "—"
		b.pressed.connect(func(): _change({"badge": code, "flag": true}))
		badges.add_child(b)
		_badges.append(b)
	var looks := HBoxContainer.new()
	looks.add_theme_constant_override("separation", 4)
	_own.add_child(looks)
	for i in PlateFace.LOOKS.size():
		var b := Button.new()
		b.name = "BtnPlateLook_%d" % i
		b.custom_minimum_size = Vector2(0, 40)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.focus_mode = Control.FOCUS_NONE
		RixofUI.style_button(b, PlateFace.LOOKS[i][0], (PlateFace.LOOKS[i][0] as Color).lerp(Color.GRAY, 0.2), 2, 4, 4, true)
		for state: String in ["font_color", "font_hover_color", "font_pressed_color"]:
			b.add_theme_color_override(state, PlateFace.LOOKS[i][1])
		b.pressed.connect(func(): _change({"look": i}))
		looks.add_child(b)
		_looks.append(b)

	_body.add_child(HSeparator.new())
	for end: String in ["rear", "front"]:
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 5)
		_body.add_child(row)
		var pick := _button("BtnPlateEnd_" + end, 42)
		pick.pressed.connect(func():
			_end = end
			_show()
			look_requested.emit(end == "rear"))
		row.add_child(pick)
		var shape := _button("BtnPlateShape_" + end, 42)
		shape.size_flags_horizontal = Control.SIZE_SHRINK_END
		shape.custom_minimum_size.x = 104
		shape.pressed.connect(func():
			_end = end
			look_requested.emit(end == "rear")
			_change({end + "_square": not cfg[end + "_square"], end: true}))
		row.add_child(shape)
		var on := _button("BtnPlateOn_" + end, 42)
		on.size_flags_horizontal = Control.SIZE_SHRINK_END
		on.custom_minimum_size.x = 64
		on.pressed.connect(func():
			_end = end
			look_requested.emit(end == "rear")
			_change({end: not cfg[end]}))
		row.add_child(on)
		_ends[end] = [pick, on, shape]
	for spec: Array in SLIDERS:
		var box := VBoxContainer.new()
		box.add_theme_constant_override("separation", 2)
		_body.add_child(box)
		var top := HBoxContainer.new()
		box.add_child(top)
		var name_label := _note()
		name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		top.add_child(name_label)
		var value := _note()
		value.autowrap_mode = TextServer.AUTOWRAP_OFF
		value.add_theme_color_override("font_color", Color(0.96, 0.62, 0.30))
		top.add_child(value)
		var s := HSlider.new()
		s.name = "PlateSlider_" + spec[0]
		s.min_value = PlatesScript.LIMITS[spec[0]][0]
		s.max_value = PlatesScript.LIMITS[spec[0]][1]
		s.step = 1.0
		s.custom_minimum_size = Vector2(0, 30)
		RixofUI.style_slider(s)
		s.value_changed.connect(func(v: float):
			if not _quiet:
				_change({_end + "_" + spec[0]: v}))
		box.add_child(s)
		_rows[spec[0]] = {"slider": s, "name": name_label, "value": value}
	var off := _button("BtnPlateOff", 42)
	off.pressed.connect(func():
		cfg = {}
		_show()
		changed.emit({}))
	_body.add_child(off)
	_ends["off"] = [off]
	_show()
	visibility_changed.connect(_opened)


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
	b.add_theme_font_size_override("font_size", 12)
	_paint(b, false)
	return b


func _paint(b: Button, on: bool) -> void:
	RixofUI.style_button(b, RixofUI.COL_ACCENT if on else RixofUI.COL_ASPHALT, RixofUI.COL_ACCENT_HOVER if on else RixofUI.COL_ASPHALT_HOVER, 2, 6, 6, on)


func _note() -> Label:
	var l := Label.new()
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_font_size_override("font_size", 12)
	l.add_theme_color_override("font_color", DIM)
	return l


func _field() -> Dictionary:
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 3)
	var label := _note()
	box.add_child(label)
	var edit := LineEdit.new()
	edit.custom_minimum_size = Vector2(0, 44)
	edit.add_theme_font_size_override("font_size", 17)
	RixofUI.style_input(edit)
	box.add_child(edit)
	return {"box": box, "label": label, "edit": edit}


## The vehicle that is being edited now
func show_vehicle(raw: Variant, nick: String) -> void:
	cfg = PlatesScript.clean(raw)
	nickname = nick
	_show()


func _pick_field(field: String) -> void:
	_field_now = field
	_edit().set_deferred("caret_column", _edit().text.length())
	_show_keys()
	var scroll := get_parent()
	while scroll != null and not scroll is ScrollContainer:
		scroll = scroll.get_parent()
	if scroll != null and _keys.visible:
		(scroll as ScrollContainer).ensure_control_visible.call_deferred(_keys)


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
	if not on:
		return
	var now := _edit().text
	if now.length() >= PlateFace.most(cfg.style, _field_now):
		now = ""            # full: the next key starts it anew
	var chars := PackedStringArray()
	for c: String in "0123456789" + PlateFace.STYLES[cfg.style].letters + "-":
		if PlateFace.filter(cfg.style, _field_now, now + c).length() > now.length():
			chars.append(c)
	chars.append("⌫")
	while _keys.get_child_count() < chars.size():
		var b := _button("Key%d" % _keys.get_child_count(), 40)
		b.add_theme_font_size_override("font_size", 17)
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
	# The preview shows the unfinished number too.
	_face.cfg = cfg.merged({"text": text, "region": region}, true)
	_mark_hint(not next.is_empty())
	if not next.is_empty() and next != cfg:
		cfg = next
		changed.emit(cfg.duplicate())
	_show_keys()


func _mark_hint(ok: bool) -> void:
	_hint.add_theme_color_override("font_color", DIM if ok else Color(0.98, 0.62, 0.30))


func _show() -> void:
	if _face == null:
		return
	var worn := not cfg.is_empty()
	_frame.visible = worn
	_body.visible = worn
	if worn:                # the preview shows the plate that is being moved
		_face.square = cfg[_end + "_square"]
		_frame.ratio = PlateFace.measure(cfg.style, _face.square).aspect()
		_frame.custom_minimum_size.y = 104 if _face.square else 66
	_face.cfg = cfg
	for id: String in _styles:
		_styles[id].text = Loc.t(PlateFace.STYLES[id].en, PlateFace.STYLES[id].ru)
		_paint(_styles[id], worn and cfg.style == id)
	if not worn:
		return
	var spec: Dictionary = PlateFace.STYLES[cfg.style]
	if _text.text != cfg.text: _text.text = cfg.text
	if _region.text != cfg.region: _region.text = cfg.region
	# One more than fits: a letter typed too many shows that there is no room instead of doing nothing.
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
	_nick.visible = cfg.style == "own" and not nickname.is_empty()
	_nick.text = Loc.t("MY NICKNAME: ", "МОЙ НИК: ") + nickname
	_flag.visible = cfg.style != "own"
	_flag.text = Loc.t("FLAG AND COUNTRY: ", "ФЛАГ И СТРАНА: ") + (Loc.t("ON", "ЕСТЬ") if cfg.flag else Loc.t("OFF", "НЕТ"))
	_paint(_flag, cfg.flag)
	_own.visible = cfg.style == "own"
	for i in _badges.size():
		_paint(_badges[i], PlateFace.BADGES[i] == cfg.badge)
	for i in _looks.size():
		_looks[i].text = "✓" if i == cfg.look else ""
	for end: String in ["rear", "front"]:
		_ends[end][0].text = Loc.t("REAR PLATE", "ЗАДНИЙ НОМЕР") if end == "rear" else Loc.t("FRONT PLATE", "ПЕРЕДНИЙ НОМЕР")
		_paint(_ends[end][0], end == _end)
		_ends[end][1].text = Loc.t("ON", "ЕСТЬ") if cfg[end] else Loc.t("OFF", "НЕТ")
		_ends[end][2].text = Loc.t("SQUARE", "КВАДРАТ") if cfg[end + "_square"] else Loc.t("LONG", "ДЛИННЫЙ")
	_ends.off[0].text = Loc.t("REMOVE THE PLATES", "СНЯТЬ НОМЕРА")
	_quiet = true
	for row: Array in SLIDERS:
		var r: Dictionary = _rows[row[0]]
		r.slider.value = cfg[_end + "_" + row[0]]
		r.slider.editable = cfg[_end]
		r.name.text = Loc.t(row[1], row[2])
		r.value.text = (("%+d°" if row[0] == "tilt" else Loc.t("%+d cm", "%+d см")) % roundi(cfg[_end + "_" + row[0]]))
	_quiet = false
