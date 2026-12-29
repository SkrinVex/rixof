extends PanelContainer
## In-car media player panel for RadioPlayer: song, seek bar, transport, repeat / shuffle,
## volume, track list and the music source (folder or files).

var main: Node
var radio: Node

var _lbl_src: Label
var _lbl_title: Label
var _lbl_time: Label
var _seek: HSlider
var _btn_play: Button
var _btn_repeat: Button
var _btn_shuffle: Button
var _vol: HSlider
var _lbl_vol: Label
var _vol_inside := true
var _list: ItemList
var _lbl_hint: Label
var _seeking := false
var _list_rev := -1
## Compact = song, seek bar and |<< > >>| only (small while driving); full adds repeat /
## shuffle, volume, track list and the music source. Without songs it is always full.
var compact := true
var _btn_expand: Button
var _full_nodes: Array[Control] = []


func setup(m: Node, r: Node) -> void:
	main = m
	radio = r
	name = "RadioPanel"
	visible = false
	anchor_left = 1.0
	anchor_right = 1.0
	offset_left = -576.0
	offset_right = -196.0
	offset_top = 66.0
	offset_bottom = 66.0   # grows to fit: compact or full
	RixofUI.style_panel(self, RixofUI.graphite(0.95), 18, 16, 14)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 7)
	add_child(vb)

	var hdr := HBoxContainer.new()
	vb.add_child(hdr)
	_lbl_src = _label("", 14, Color(0.95, 0.97, 1.0))
	_lbl_src.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_lbl_src.clip_text = true
	hdr.add_child(_lbl_src)
	_btn_expand = _button("", Vector2(0, 28))
	_btn_expand.name = "RadioExpand"
	_btn_expand.add_theme_font_size_override("font_size", 12)
	_btn_expand.pressed.connect(func(): set_compact(not compact))
	hdr.add_child(_btn_expand)
	var bx := _button("X", Vector2(32, 28))
	bx.pressed.connect(func(): visible = false)
	hdr.add_child(bx)

	_lbl_title = _label("", 16, Color(1.0, 0.86, 0.48))
	_lbl_title.name = "RadioTitle"
	_lbl_title.clip_text = true
	vb.add_child(_lbl_title)

	var seek_row := HBoxContainer.new()
	vb.add_child(seek_row)
	_seek = HSlider.new()
	_seek.name = "RadioSeek"
	_seek.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_seek.custom_minimum_size = Vector2(0, 26)
	_seek.step = 0.5
	_seek.drag_started.connect(func(): _seeking = true)
	_seek.drag_ended.connect(func(_c: bool):
		_seeking = false
		radio.seek(_seek.value))
	seek_row.add_child(_seek)
	_lbl_time = _label("0:00 / 0:00", 12, Color(0.75, 0.80, 0.88))
	_lbl_time.custom_minimum_size = Vector2(86, 0)
	_lbl_time.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	seek_row.add_child(_lbl_time)

	var tr := HBoxContainer.new()
	tr.add_theme_constant_override("separation", 6)
	vb.add_child(tr)
	var bprev := _button("|<<", Vector2(56, 40))
	bprev.name = "RadioPrev"
	bprev.pressed.connect(func(): radio.prev())
	tr.add_child(bprev)
	_btn_play = _button(">", Vector2(0, 40))
	_btn_play.name = "RadioPlay"
	_btn_play.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_play.pressed.connect(func(): radio.toggle())
	tr.add_child(_btn_play)
	var bnext := _button(">>|", Vector2(56, 40))
	bnext.name = "RadioNext"
	bnext.pressed.connect(func(): radio.next())
	tr.add_child(bnext)

	var modes := HBoxContainer.new()
	modes.add_theme_constant_override("separation", 6)
	vb.add_child(modes)
	_btn_repeat = _button("", Vector2(0, 34))
	_btn_repeat.name = "RadioRepeat"
	_btn_repeat.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_repeat.pressed.connect(func(): radio.cycle_repeat())
	modes.add_child(_btn_repeat)
	_btn_shuffle = _button("", Vector2(0, 34))
	_btn_shuffle.name = "RadioShuffle"
	_btn_shuffle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_shuffle.pressed.connect(func(): radio.toggle_shuffle())
	modes.add_child(_btn_shuffle)

	var vol_row := HBoxContainer.new()
	vb.add_child(vol_row)
	_lbl_vol = _label("", 12, Color(0.75, 0.80, 0.88))
	vol_row.add_child(_lbl_vol)
	_vol = HSlider.new()
	_vol.name = "RadioVolume"
	_vol.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_vol.custom_minimum_size = Vector2(0, 26)
	_vol.min_value = 0.0
	_vol.max_value = 1.5
	_vol.step = 0.02
	_vol.value = radio.volume
	_vol.value_changed.connect(func(v: float): main.set_mix_volume(_vol_key(), v, false))
	_vol.drag_ended.connect(func(_c: bool): main.set_mix_volume(_vol_key(), _vol.value, true))
	vol_row.add_child(_vol)

	_list = ItemList.new()
	_list.name = "RadioList"
	_list.size_flags_vertical = Control.SIZE_FILL
	_list.custom_minimum_size = Vector2(0, 170)
	_list.add_theme_font_size_override("font_size", 13)
	RixofUI.style_item_list(_list, 14)
	_list.item_clicked.connect(func(i: int, _p: Vector2, _b: int): radio.play_index(i))
	vb.add_child(_list)

	_lbl_hint = _label("", 12, RixofUI.COL_TEXT_MUTED)
	_lbl_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	vb.add_child(_lbl_hint)

	var src := HBoxContainer.new()
	src.add_theme_constant_override("separation", 6)
	vb.add_child(src)
	var bdir := _button(Loc.t("FOLDER", "ПАПКА"), Vector2(0, 36))
	bdir.name = "RadioPickFolder"
	bdir.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bdir.pressed.connect(func(): radio.pick_folder())
	src.add_child(bdir)
	var bfiles := _button(Loc.t("FILES", "ФАЙЛЫ"), Vector2(0, 36))
	bfiles.name = "RadioPickFiles"
	bfiles.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bfiles.pressed.connect(func(): radio.pick_files())
	src.add_child(bfiles)
	var bclr := _button(Loc.t("CLEAR", "СБРОС"), Vector2(70, 36))
	bclr.pressed.connect(func(): radio.clear_library())
	src.add_child(bclr)

	_full_nodes = [modes, vol_row, _list, _lbl_hint, src]
	radio.library_changed.connect(_refresh_list)
	radio.track_changed.connect(_refresh_list)
	radio.state_changed.connect(refresh)
	radio.library_changed.connect(_apply_compact)
	_refresh_list()


func _label(t: String, fs: int, col: Color) -> Label:
	var l := Label.new()
	l.text = t
	l.add_theme_font_size_override("font_size", fs)
	l.add_theme_color_override("font_color", col)
	return l


func _button(t: String, min_size: Vector2) -> Button:
	var b := Button.new()
	b.text = t
	b.custom_minimum_size = min_size
	b.add_theme_font_size_override("font_size", 14)
	RixofUI.style_button(b, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 10, 6)
	b.focus_mode = Control.FOCUS_NONE
	return b


func open() -> void:
	visible = true
	_sync_volume()
	_refresh_list()
	_apply_compact()


func set_compact(on: bool) -> void:
	compact = on
	_apply_compact()


func _apply_compact() -> void:
	var c: bool = compact and radio.has_tracks()
	for n in _full_nodes:
		n.visible = not c
	_btn_expand.visible = radio.has_tracks()
	_btn_expand.text = Loc.t("EXPAND", "РАЗВЕРНУТЬ") if c else Loc.t("COMPACT", "СВЕРНУТЬ")
	# Right edge left of the minimap (top-right corner), fixed width; the height follows the content.
	offset_right = -196.0
	offset_left = offset_right - (330.0 if c else 380.0)
	custom_minimum_size.x = offset_right - offset_left
	offset_bottom = offset_top
	_shrink_to_fit.call_deferred()


func _shrink_to_fit() -> void:
	# Re-anchor to the right edge after the content height settles.
	reset_size()
	offset_right = -196.0
	offset_left = offset_right - custom_minimum_size.x


func _refresh_list() -> void:
	if _list == null:
		return
	_list.clear()
	for t in radio.tracks:
		_list.add_item(str(t["name"]))
	if radio.index >= 0 and radio.index < _list.item_count:
		_list.select(radio.index)
		_list.ensure_current_is_visible()
	refresh()


func refresh() -> void:
	if _lbl_src == null:
		return
	var src_name: String = radio.source_name if not str(radio.source).is_empty() else (Loc.t("My files", "Мои файлы") if radio.has_tracks() else "")
	_lbl_src.text = Loc.t("RADIO", "РАДИО") + ("  •  " + src_name if not src_name.is_empty() else "")
	var has_pwr: bool = radio.has_power() if radio.has_method("has_power") else true
	var title: String = radio.current_title()
	if not has_pwr:
		_lbl_title.text = Loc.t("NO POWER (BATTERY DEAD)", "НЕТ ПИТАНИЯ (АКБ РАЗРЯЖЕН)")
		_lbl_title.add_theme_color_override("font_color", RixofUI.COL_RED)
	else:
		_lbl_title.text = title if not title.is_empty() else Loc.t("No song", "Нет песни")
		_lbl_title.add_theme_color_override("font_color", Color(1.0, 0.86, 0.48))
	_btn_play.disabled = not has_pwr
	_seek.editable = has_pwr
	_btn_play.text = "||" if radio.is_playing() else ">"
	_btn_repeat.text = [Loc.t("REPEAT: OFF", "ПОВТОР: НЕТ"), Loc.t("REPEAT: ALL", "ПОВТОР: ВСЕ"), Loc.t("REPEAT: ONE", "ПОВТОР: ОДНА")][radio.repeat]
	_btn_shuffle.text = Loc.t("SHUFFLE: ", "ПЕРЕМЕШАТЬ: ") + (Loc.t("ON", "ВКЛ") if radio.shuffle else Loc.t("OFF", "ВЫКЛ"))
	if not radio.has_tracks():
		_lbl_hint.text = radio.last_error if not str(radio.last_error).is_empty() else Loc.t(
			"Pick a folder with your music (mp3, m4a, aac, flac, ogg, opus, wav). It plays in the car: loud inside, muffled outside, clearer with a door open.",
			"Выберите папку со своей музыкой (mp3, m4a, aac, flac, ogg, opus, wav). Играет в машине: в салоне громко, снаружи глухо, с открытой дверью — чище.")
	else:
		_lbl_hint.text = "%d %s" % [radio.tracks.size(), Loc.ru_plural(radio.tracks.size(), "песня", "песни", "песен") if Loc.is_ru() else "songs"]


func _process(_delta: float) -> void:
	if not visible or radio == null:
		return
	var ln: float = radio.length()
	var pos: float = radio.play_pos()
	_seek.max_value = maxf(ln, 1.0)
	if not _seeking:
		_seek.set_value_no_signal(pos)
	_lbl_time.text = "%s / %s" % [_fmt(_seek.value if _seeking else pos), _fmt(ln)]
	var has_pwr: bool = radio.has_power() if radio.has_method("has_power") else true
	if _btn_play.disabled != (not has_pwr):
		refresh()
	var want := "||" if radio.is_playing() else ">"
	if _btn_play.text != want:
		_btn_play.text = want
	if radio.listening_inside != _vol_inside and not _vol.has_focus():
		_sync_volume()


static func _fmt(s: float) -> String:
	var t := int(s)
	return "%d:%02d" % [t / 60, t % 60]


## The slider sets the cabin volume with the camera inside, the outside one otherwise.
func _vol_key() -> String:
	return "radio" if _vol_inside else "radio_out"


func _sync_volume() -> void:
	_vol_inside = radio.listening_inside
	_lbl_vol.text = Loc.t("VOLUME · CABIN", "ГРОМКОСТЬ · САЛОН") if _vol_inside else Loc.t("VOLUME · OUTSIDE", "ГРОМКОСТЬ · СНАРУЖИ")
	_vol.set_value_no_signal(radio.current_volume())
