extends Control

# Startup Hardware & Performance Requirements Notice for Rixof.
# Shown briefly after BootSplashOverlay (auto-dismisses after HOLD_S or tap/key to skip).
# Automatically bypassed in headless test runs.

signal finished()

const FADE_IN_S := 0.25
const HOLD_S := 4.50
const FADE_OUT_S := 0.35

var _active: bool = false
var _done: bool = false
var _elapsed: float = 0.0
var _bg: ColorRect = null
var _card: PanelContainer = null
var _title_lbl: Label = null
var _body_lbl: Label = null
var _rec_lbl: Label = null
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

func _build_ui() -> void:
	_bg = ColorRect.new()
	_bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	_bg.color = Color(0.045, 0.055, 0.075, 0.96)
	add_child(_bg)

	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)

	_card = PanelContainer.new()
	_card.custom_minimum_size = Vector2(640, 0)
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.085, 0.102, 0.135, 0.98)
	sb.border_color = Color(0.94, 0.38, 0.12, 0.85)
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(14)
	sb.content_margin_left = 28
	sb.content_margin_right = 28
	sb.content_margin_top = 24
	sb.content_margin_bottom = 22
	_card.add_theme_stylebox_override("panel", sb)
	center.add_child(_card)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	_card.add_child(vb)

	var accent := ColorRect.new()
	accent.custom_minimum_size = Vector2(56, 4)
	accent.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	accent.color = Color(0.94, 0.38, 0.12, 1.0)
	vb.add_child(accent)

	_title_lbl = Label.new()
	_title_lbl.add_theme_font_size_override("font_size", 22)
	_title_lbl.add_theme_color_override("font_color", Color(0.97, 0.98, 1.0))
	vb.add_child(_title_lbl)

	_body_lbl = Label.new()
	_body_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_body_lbl.add_theme_font_size_override("font_size", 14)
	_body_lbl.add_theme_color_override("font_color", Color(0.82, 0.86, 0.92))
	vb.add_child(_body_lbl)

	var sep := HSeparator.new()
	sep.modulate = Color(1, 1, 1, 0.18)
	vb.add_child(sep)

	_rec_lbl = Label.new()
	_rec_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_rec_lbl.add_theme_font_size_override("font_size", 13)
	_rec_lbl.add_theme_color_override("font_color", Color(0.45, 0.92, 0.62))
	vb.add_child(_rec_lbl)

	_min_lbl = Label.new()
	_min_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_min_lbl.add_theme_font_size_override("font_size", 13)
	_min_lbl.add_theme_color_override("font_color", Color(0.96, 0.78, 0.42))
	vb.add_child(_min_lbl)

	var bar_bg := ColorRect.new()
	bar_bg.custom_minimum_size = Vector2(0, 4)
	bar_bg.color = Color(0.20, 0.24, 0.32, 0.85)
	vb.add_child(bar_bg)

	_progress_fill = ColorRect.new()
	_progress_fill.set_anchors_preset(Control.PRESET_LEFT_WIDE)
	_progress_fill.color = Color(0.94, 0.38, 0.12, 0.95)
	bar_bg.add_child(_progress_fill)

	_hint_lbl = Label.new()
	_hint_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_hint_lbl.add_theme_font_size_override("font_size", 11)
	_hint_lbl.add_theme_color_override("font_color", Color(0.60, 0.66, 0.74))
	vb.add_child(_hint_lbl)

	_refresh_text()

func _refresh_text() -> void:
	var ru := Loc.is_ru()
	if ru:
		_title_lbl.text = "ТРЕБОВАНИЯ К ПРОИЗВОДИТЕЛЬНОСТИ"
		_body_lbl.text = "Rixof просчитывает физику мягких тел (узлы и балки) в реальном времени на частоте 2000 Гц и рассчитан на производительные современные устройства."
		_rec_lbl.text = "Рекомендуемые: Snapdragon 778G / 865 или выше (например, Xiaomi 11 Lite 5G NE — ~90 FPS на средних настройках), от 6 ГБ ОЗУ."
		_min_lbl.text = "Минимальные: 64-бит ARMv8 (уровень Snapdragon 680 / Helio G99), 4 ГБ ОЗУ. На слабых устройствах переключите графику на «Низкую» или физику на «LITE (120 Гц)» в настройках."
		_hint_lbl.text = "Нажмите в любое место, чтобы продолжить"
	else:
		_title_lbl.text = "HARDWARE REQUIREMENTS NOTICE"
		_body_lbl.text = "Rixof runs real-time 2000 Hz soft-body node-and-beam physics and is designed for capable modern hardware."
		_rec_lbl.text = "Recommended: Snapdragon 778G / 865 or newer (e.g., Xiaomi 11 Lite 5G NE — ~90 FPS on Medium), 6+ GB RAM."
		_min_lbl.text = "Minimum: 64-bit ARMv8 (Snapdragon 680 / Helio G99 class), 4 GB RAM. On older devices, switch to Low graphics or LITE (120 Hz) physics in Settings."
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
