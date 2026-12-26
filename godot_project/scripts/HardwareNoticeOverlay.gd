extends Control

# Full-screen startup hardware & performance notice for Rixof.
# Industrial technical auto-sim layout: zero perimeter borders, 3px amber accent strip,
# crisp typographic hierarchy, and borderless confirmation button.
# Automatically bypassed in headless test runs.

signal finished()

const FADE_IN_S := 0.25
const HOLD_S := 5.50
const FADE_OUT_S := 0.30

var _active: bool = false
var _done: bool = false
var _skipped_programmatically: bool = false
var _elapsed: float = 0.0
var _bg: ColorRect = null
var _brand_lbl: Label = null
var _title_lbl: Label = null
var _body_lbl: Label = null
var _rec_head_lbl: Label = null
var _rec_lbl: Label = null
var _min_head_lbl: Label = null
var _min_lbl: Label = null
var _confirm_btn: Button = null
var _hint_lbl: Label = null
var _progress_fill: ColorRect = null

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	visible = false
	_build_ui()
	if DisplayServer.get_name() == "headless":
		_done = true
		visible = false

func _make_spec_box(parent: Control, top_accent: Color) -> Array:
	var wrap := VBoxContainer.new()
	wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	wrap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	wrap.add_theme_constant_override("separation", 0)
	parent.add_child(wrap)

	var bar := ColorRect.new()
	bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bar.custom_minimum_size = Vector2(0, 3)
	bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar.color = top_accent
	wrap.add_child(bar)

	var box := PanelContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_theme_stylebox_override("panel", RixofUI.box_corners(RixofUI.graphite(1.0), 0, 0, 2, 2, 20, 20, 16, 18))
	wrap.add_child(box)

	var vb := VBoxContainer.new()
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_theme_constant_override("separation", 8)
	box.add_child(vb)

	var head := Label.new()
	head.mouse_filter = Control.MOUSE_FILTER_IGNORE
	head.add_theme_font_size_override("font_size", 12)
	head.add_theme_color_override("font_color", top_accent)
	RixofUI.apply_mono(head, true)
	vb.add_child(head)

	var body := Label.new()
	body.mouse_filter = Control.MOUSE_FILTER_IGNORE
	body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body.custom_minimum_size = Vector2(180, 0)
	body.add_theme_font_size_override("font_size", 13)
	body.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	vb.add_child(body)

	return [head, body]

func _build_ui() -> void:
	# 100% opaque Deep Graphite full-screen backdrop (#14161A)
	_bg = ColorRect.new()
	_bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	_bg.color = RixofUI.COL_GRAPHITE
	add_child(_bg)

	var margin := MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	margin.add_theme_constant_override("margin_left", 48)
	margin.add_theme_constant_override("margin_right", 48)
	margin.add_theme_constant_override("margin_top", 36)
	margin.add_theme_constant_override("margin_bottom", 36)
	add_child(margin)

	var center := CenterContainer.new()
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	center.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	center.size_flags_vertical = Control.SIZE_EXPAND_FILL
	margin.add_child(center)

	# Industrial technical notice block: Asphalt (#1E2228), 0px border, 3px amber left bar
	var block_row := HBoxContainer.new()
	block_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	block_row.custom_minimum_size = Vector2(780, 0)
	block_row.add_theme_constant_override("separation", 0)
	center.add_child(block_row)

	var left_accent := ColorRect.new()
	left_accent.mouse_filter = Control.MOUSE_FILTER_IGNORE
	left_accent.custom_minimum_size = Vector2(3, 0)
	left_accent.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_accent.color = RixofUI.COL_ACCENT
	block_row.add_child(left_accent)

	var panel := PanelContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_theme_stylebox_override("panel", RixofUI.box_corners(RixofUI.COL_ASPHALT, 0, 2, 2, 0, 32, 32, 28, 24))
	block_row.add_child(panel)

	var content := VBoxContainer.new()
	content.mouse_filter = Control.MOUSE_FILTER_IGNORE
	content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content.add_theme_constant_override("separation", 16)
	panel.add_child(content)

	# Tagline + Title
	var hdr_vb := VBoxContainer.new()
	hdr_vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hdr_vb.add_theme_constant_override("separation", 4)
	content.add_child(hdr_vb)

	_brand_lbl = Label.new()
	_brand_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_brand_lbl.add_theme_font_size_override("font_size", 11)
	_brand_lbl.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
	RixofUI.apply_mono(_brand_lbl, true)
	_brand_lbl.text = "RIXOF  //  2000 HZ SOFT-BODY ENGINE"
	hdr_vb.add_child(_brand_lbl)

	_title_lbl = Label.new()
	_title_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_title_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_title_lbl.add_theme_font_size_override("font_size", 24)
	_title_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	hdr_vb.add_child(_title_lbl)

	_body_lbl = Label.new()
	_body_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_body_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_body_lbl.add_theme_font_size_override("font_size", 14)
	_body_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	content.add_child(_body_lbl)

	var sep := ColorRect.new()
	sep.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sep.custom_minimum_size = Vector2(0, 1)
	sep.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sep.color = RixofUI.COL_DIVIDER
	content.add_child(sep)

	var specs_row := HBoxContainer.new()
	specs_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	specs_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	specs_row.add_theme_constant_override("separation", 14)
	content.add_child(specs_row)

	var rec_pair := _make_spec_box(specs_row, RixofUI.COL_ACCENT)
	_rec_head_lbl = rec_pair[0]
	_rec_lbl = rec_pair[1]

	var min_pair := _make_spec_box(specs_row, RixofUI.COL_TEXT_MUTED)
	_min_head_lbl = min_pair[0]
	_min_lbl = min_pair[1]

	# Action footer: borderless confirmation button + subtle auto-continue progress bar
	var action_row := HBoxContainer.new()
	action_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	action_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	action_row.add_theme_constant_override("separation", 16)
	content.add_child(action_row)

	_hint_lbl = Label.new()
	_hint_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hint_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_hint_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_hint_lbl.add_theme_font_size_override("font_size", 12)
	_hint_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	RixofUI.apply_mono(_hint_lbl, false)
	action_row.add_child(_hint_lbl)

	_confirm_btn = Button.new()
	_confirm_btn.name = "BtnAcknowledge"
	_confirm_btn.custom_minimum_size = Vector2(180, 42)
	_confirm_btn.add_theme_font_size_override("font_size", 14)
	RixofUI.style_accent_button(_confirm_btn, 2, 22, 10)
	_confirm_btn.pressed.connect(_finish_now)
	action_row.add_child(_confirm_btn)

	var bar_bg := ColorRect.new()
	bar_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bar_bg.custom_minimum_size = Vector2(0, 2)
	bar_bg.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar_bg.color = Color(1.0, 1.0, 1.0, 0.08)
	content.add_child(bar_bg)

	_progress_fill = ColorRect.new()
	_progress_fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_progress_fill.set_anchors_preset(Control.PRESET_LEFT_WIDE)
	_progress_fill.color = RixofUI.COL_ACCENT
	bar_bg.add_child(_progress_fill)

	_refresh_text()

func _refresh_text() -> void:
	var ru := Loc.is_ru()
	if ru:
		_title_lbl.text = "ТРЕБОВАНИЯ К ПРОИЗВОДИТЕЛЬНОСТИ"
		_body_lbl.text = "Rixof просчитывает физику мягких тел (узлы и балки) в реальном времени на частоте 2000 Гц и рассчитан на производительные современные устройства."
		_rec_head_lbl.text = "РЕКОМЕНДУЕМЫЕ"
		_rec_lbl.text = "Snapdragon 778G / 865 или выше (например, Xiaomi 11 Lite 5G NE — ~90 FPS на средних настройках), от 6 ГБ ОЗУ."
		_min_head_lbl.text = "МИНИМАЛЬНЫЕ"
		_min_lbl.text = "64-бит ARMv8 (Snapdragon 680 / Helio G99), 4 ГБ ОЗУ. На слабых устройствах переключите графику на «Низкую» или физику на «УПРОЩ. (120 Гц)»."
		_hint_lbl.text = "НАЖМИТЕ В ЛЮБОЕ МЕСТО ИЛИ ПОДТВЕРДИТЕ"
		if _confirm_btn != null:
			_confirm_btn.text = "ПРОДОЛЖИТЬ"
	else:
		_title_lbl.text = "PERFORMANCE & HARDWARE NOTICE"
		_body_lbl.text = "Rixof simulates real-time 2000 Hz soft-body node-and-beam physics and is designed for capable modern hardware."
		_rec_head_lbl.text = "RECOMMENDED"
		_rec_lbl.text = "Snapdragon 778G / 865 or newer (e.g., Xiaomi 11 Lite 5G NE — ~90 FPS on Medium settings), 6+ GB RAM."
		_min_head_lbl.text = "MINIMUM"
		_min_lbl.text = "64-bit ARMv8 (Snapdragon 680 / Helio G99 class), 4 GB RAM. On older devices, switch graphics to Low or physics to LITE (120 Hz) in Settings."
		_hint_lbl.text = "TAP ANYWHERE OR PRESS ANY KEY"
		if _confirm_btn != null:
			_confirm_btn.text = "CONTINUE"

func show_notice() -> void:
	if DisplayServer.get_name() == "headless":
		_skipped_programmatically = true
		_finish_now()
		return
	_refresh_text()
	_done = false
	_active = true
	_elapsed = 0.0
	modulate.a = 0.0
	visible = true

func skip_immediately() -> void:
	_skipped_programmatically = true
	_finish_now()

func was_skipped_programmatically() -> bool:
	return _skipped_programmatically

func _finish_now() -> void:
	if _done:
		return
	_done = true
	_active = false
	visible = false
	finished.emit()

func _input(event: InputEvent) -> void:
	if not _active or _done or not visible:
		return
	if _elapsed < 0.20:
		return
	if event is InputEventScreenTouch and (event as InputEventScreenTouch).pressed:
		_finish_now()
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton and (event as InputEventMouseButton).pressed:
		_finish_now()
		get_viewport().set_input_as_handled()
	elif event is InputEventKey and (event as InputEventKey).pressed:
		_finish_now()
		get_viewport().set_input_as_handled()
	elif event is InputEventJoypadButton and (event as InputEventJoypadButton).pressed:
		_finish_now()
		get_viewport().set_input_as_handled()

func _process(delta: float) -> void:
	if not _active or _done:
		return
	_elapsed += minf(delta, 0.05)
	var total := FADE_IN_S + HOLD_S + FADE_OUT_S
	if _elapsed >= total:
		_finish_now()
		return
	if _elapsed < FADE_IN_S:
		modulate.a = clampf(_elapsed / FADE_IN_S, 0.0, 1.0)
	elif _elapsed > FADE_IN_S + HOLD_S:
		modulate.a = clampf(1.0 - (_elapsed - FADE_IN_S - HOLD_S) / FADE_OUT_S, 0.0, 1.0)
	else:
		modulate.a = 1.0
	if _progress_fill != null and _progress_fill.get_parent() is Control:
		var frac := clampf(_elapsed / (FADE_IN_S + HOLD_S), 0.0, 1.0)
		var pw: float = (_progress_fill.get_parent() as Control).size.x
		_progress_fill.offset_right = pw * (1.0 - frac)
