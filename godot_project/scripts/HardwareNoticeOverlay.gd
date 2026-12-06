extends Control

# Full-screen startup hardware & performance notice for Rixof.
# Shown as a dedicated screen right after BootSplashOverlay (auto-advances or tap/key to continue).
# Automatically bypassed in headless test runs.

signal finished()

const FADE_IN_S := 0.25
const HOLD_S := 4.50
const FADE_OUT_S := 0.35

var _active: bool = false
var _done: bool = false
var _elapsed: float = 0.0
var _bg: ColorRect = null
var _brand_lbl: Label = null
var _title_lbl: Label = null
var _body_lbl: Label = null
var _rec_head_lbl: Label = null
var _rec_lbl: Label = null
var _min_head_lbl: Label = null
var _min_lbl: Label = null
var _hint_lbl: Label = null
var _progress_fill: ColorRect = null

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	visible = false
	_build_ui()
	if DisplayServer.get_name() == "headless":
		_done = true
		visible = false

func _make_spec_box(parent: Control) -> Array:
	var box := PanelContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.075, 0.088, 0.112, 1.0)
	sb.border_color = Color(1.0, 1.0, 1.0, 0.09)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(10)
	sb.content_margin_left = 22
	sb.content_margin_right = 22
	sb.content_margin_top = 18
	sb.content_margin_bottom = 18
	box.add_theme_stylebox_override("panel", sb)
	parent.add_child(box)

	var vb := VBoxContainer.new()
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_theme_constant_override("separation", 8)
	box.add_child(vb)

	var head := Label.new()
	head.mouse_filter = Control.MOUSE_FILTER_IGNORE
	head.add_theme_font_size_override("font_size", 13)
	head.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0))
	vb.add_child(head)

	var body := Label.new()
	body.mouse_filter = Control.MOUSE_FILTER_IGNORE
	body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body.custom_minimum_size = Vector2(180, 0)
	body.add_theme_font_size_override("font_size", 13)
	body.add_theme_color_override("font_color", Color(0.74, 0.79, 0.86))
	vb.add_child(body)

	return [head, body]

func _build_ui() -> void:
	# Dedicated 100% opaque full-screen dark backdrop (no modal card, no colored frame)
	_bg = ColorRect.new()
	_bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	_bg.color = Color(0.038, 0.045, 0.060, 1.0)
	add_child(_bg)

	var margin := MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	margin.add_theme_constant_override("margin_left", 64)
	margin.add_theme_constant_override("margin_right", 64)
	margin.add_theme_constant_override("margin_top", 44)
	margin.add_theme_constant_override("margin_bottom", 36)
	add_child(margin)

	var root_vb := VBoxContainer.new()
	root_vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_vb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vb.add_theme_constant_override("separation", 0)
	margin.add_child(root_vb)

	# Top subtle brand header
	_brand_lbl = Label.new()
	_brand_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_brand_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_brand_lbl.add_theme_font_size_override("font_size", 13)
	_brand_lbl.add_theme_color_override("font_color", Color(0.54, 0.60, 0.69))
	_brand_lbl.text = "RIXOF"
	root_vb.add_child(_brand_lbl)

	# Centered main content area
	var center := CenterContainer.new()
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	center.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	center.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vb.add_child(center)

	var content := VBoxContainer.new()
	content.mouse_filter = Control.MOUSE_FILTER_IGNORE
	content.custom_minimum_size = Vector2(760, 0)
	content.add_theme_constant_override("separation", 20)
	center.add_child(content)

	_title_lbl = Label.new()
	_title_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_title_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_title_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_title_lbl.add_theme_font_size_override("font_size", 28)
	_title_lbl.add_theme_color_override("font_color", Color(0.97, 0.98, 1.0))
	content.add_child(_title_lbl)

	_body_lbl = Label.new()
	_body_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_body_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_body_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_body_lbl.add_theme_font_size_override("font_size", 15)
	_body_lbl.add_theme_color_override("font_color", Color(0.76, 0.81, 0.88))
	content.add_child(_body_lbl)

	var sep := HSeparator.new()
	sep.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sep.modulate = Color(1.0, 1.0, 1.0, 0.14)
	content.add_child(sep)

	var specs_row := HBoxContainer.new()
	specs_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	specs_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	specs_row.add_theme_constant_override("separation", 18)
	content.add_child(specs_row)

	var rec_pair := _make_spec_box(specs_row)
	_rec_head_lbl = rec_pair[0]
	_rec_lbl = rec_pair[1]

	var min_pair := _make_spec_box(specs_row)
	_min_head_lbl = min_pair[0]
	_min_lbl = min_pair[1]

	# Bottom progress bar + continue prompt
	var footer := VBoxContainer.new()
	footer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	footer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	footer.add_theme_constant_override("separation", 12)
	root_vb.add_child(footer)

	_hint_lbl = Label.new()
	_hint_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hint_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_hint_lbl.add_theme_font_size_override("font_size", 12)
	_hint_lbl.add_theme_color_override("font_color", Color(0.56, 0.62, 0.70))
	footer.add_child(_hint_lbl)

	var bar_bg := ColorRect.new()
	bar_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bar_bg.custom_minimum_size = Vector2(0, 2)
	bar_bg.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar_bg.color = Color(1.0, 1.0, 1.0, 0.10)
	footer.add_child(bar_bg)

	_progress_fill = ColorRect.new()
	_progress_fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_progress_fill.set_anchors_preset(Control.PRESET_LEFT_WIDE)
	_progress_fill.color = Color(0.86, 0.90, 0.96, 0.75)
	bar_bg.add_child(_progress_fill)

	_refresh_text()

func _refresh_text() -> void:
	var ru := Loc.is_ru()
	if ru:
		_title_lbl.text = "ТРЕБОВАНИЯ К ПРОИЗВОДИТЕЛЬНОСТИ"
		_body_lbl.text = "Rixof просчитывает физику мягких тел (узлы и балки) в реальном времени на частоте 2000 Гц и рассчитан на производительные современные устройства."
		_rec_head_lbl.text = "РЕКОМЕНДУЕМЫЕ"
		_rec_lbl.text = "Snapdragon 778G / 865 или выше (например, Xiaomi 11 Lite 5G NE — около 90 FPS на средних настройках), от 6 ГБ ОЗУ."
		_min_head_lbl.text = "МИНИМАЛЬНЫЕ"
		_min_lbl.text = "64-бит ARMv8 (уровень Snapdragon 680 / Helio G99), 4 ГБ ОЗУ. На слабых устройствах переключите графику на «Низкую» или физику на «УПРОЩ. (120 Гц)» в настройках."
		_hint_lbl.text = "Нажмите в любое место, чтобы продолжить"
	else:
		_title_lbl.text = "HARDWARE REQUIREMENTS"
		_body_lbl.text = "Rixof simulates real-time 2000 Hz soft-body node-and-beam physics and is designed for capable modern hardware."
		_rec_head_lbl.text = "RECOMMENDED"
		_rec_lbl.text = "Snapdragon 778G / 865 or newer (e.g., Xiaomi 11 Lite 5G NE — ~90 FPS on Medium settings), 6+ GB RAM."
		_min_head_lbl.text = "MINIMUM"
		_min_lbl.text = "64-bit ARMv8 (Snapdragon 680 / Helio G99 class), 4 GB RAM. On older devices, switch graphics to Low or physics to LITE (120 Hz) in Settings."
		_hint_lbl.text = "Tap anywhere or press any key to continue"

func show_notice() -> void:
	if DisplayServer.get_name() == "headless":
		_finish_now()
		return
	_refresh_text()
	_done = false
	_active = true
	_elapsed = 0.0
	modulate.a = 0.0
	visible = true

func skip_immediately() -> void:
	_finish_now()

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
