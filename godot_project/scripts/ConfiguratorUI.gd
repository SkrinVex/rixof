extends PanelContainer
class_name ConfiguratorUI

# Pro Matte-Pill Vehicle Configurator Side Studio (Mobile-first + PC-friendly)
# Live 3D vehicle stays visible & rotatable on the right while editing:
#   0: CONFIGS    (trim / variant hot-swap)
#   1: PAINT      (live preview + presets + custom RGB + finish + RoR skins)
#   2: PARTS      (humanized FlexBody panels + search + counter + Strip / Restore All)
#   3: TUNING     (Engine Power, Tyre Grip, Tyre PSI, Handling, Tyres, Drivetrain)
#   4: INTERIOR   (digital speedometer & dashcam)
#   5: STYLING    (exchangeable parts of the .truck: bumpers, hoods, wheels, rim colour)
#   6: SUSPENSION (SuspensionPage.gd)
#   7: PLATES     (PlatesPage.gd)

signal config_selected(config_idx: int)
signal skin_selected(skin_name: String)
signal open_garage_requested()
signal paint_changed(rgba: Array, finish_idx: int)
signal parts_changed(hidden_parts: Array)
signal fitted_parts_changed(fitted: Dictionary)
signal rim_color_changed(rgba: Array)
signal tuning_changed(power_mul: float, grip_mul: float, tyre_psi: float)
signal wheel_tyre_pressure_changed(wheel_idx: int, psi: float)
signal handling_changed(values: Dictionary)
signal drivetrain_action(action_id: String)
signal tyre_kind_selected(kind: int)
signal closed()
signal save_build_requested()
signal interior_shown(on: bool)
signal display_toggled(on: bool)
signal display_changed(key: String, value: float)
signal dashcam_placed(place: String) # "" = take it off
signal dashcam_changed(key: String, value: float)
signal dashcam_viewed()
signal dash_screen_changed(cfg: Dictionary)

const PAINT_PRESETS := [
	{"name": "Factory",   "ru": "Сток",      "col": Color(1.00, 1.00, 1.00), "strength": 0.0},
	{"name": "Rosso",     "ru": "Алый",      "col": Color(0.86, 0.12, 0.14), "strength": 1.0},
	{"name": "Cobalt",    "ru": "Кобальт",   "col": Color(0.11, 0.36, 0.88), "strength": 1.0},
	{"name": "Emerald",   "ru": "Изумруд",   "col": Color(0.10, 0.54, 0.30), "strength": 1.0},
	{"name": "Pearl",     "ru": "Жемчуг",    "col": Color(0.95, 0.96, 0.98), "strength": 1.0},
	{"name": "Obsidian",  "ru": "Обсидиан",  "col": Color(0.10, 0.11, 0.13), "strength": 1.0},
	{"name": "Graphite",  "ru": "Графит",    "col": Color(0.36, 0.40, 0.46), "strength": 1.0},
	{"name": "Sunburst",  "ru": "Янтарь",    "col": Color(0.96, 0.78, 0.10), "strength": 1.0},
	{"name": "Tangerine", "ru": "Мандарин",  "col": Color(0.96, 0.42, 0.10), "strength": 1.0},
	{"name": "Amethyst",  "ru": "Аметист",   "col": Color(0.48, 0.18, 0.76), "strength": 1.0},
	{"name": "Bronze",    "ru": "Бронза",    "col": Color(0.56, 0.38, 0.22), "strength": 1.0},
	{"name": "Mint",      "ru": "Мята",      "col": Color(0.14, 0.76, 0.68), "strength": 1.0},
]

const FINISH_NAMES := ["GLOSS", "METALLIC", "MATTE", "CHROME"]
const COL_OK := Color(0.24, 0.84, 0.54, 1.0)
const COL_OK_BG := Color(0.13, 0.44, 0.28, 0.90)
const COL_OK_HOV := Color(0.17, 0.54, 0.35, 0.96)

var active_tab: int = 0
var _supports_paint: bool = true
var _eyebrow_lbl: Label
var _title_lbl: Label
var _subtitle_lbl: Label
var _close_btn: Button
var _tabs_capsule: PanelContainer
var _save_btn: Button
var _tab_buttons: Array[Button] = []
var _wide_tabs: HBoxContainer
var plates := PlatesPage.new()
var _pages: Array[Control] = []
var _main_scroll: ScrollContainer = null
var _themed_cards: Array[PanelContainer] = []
var _themed_asphalt_cards: Array[PanelContainer] = []
var _themed_sliders: Array[HSlider] = []
var _themed_val_lbls: Array[Label] = []
var _themed_secondary_btns: Array[Button] = []

# Tab 0: Configs
var _configs_hint: Label
var _configs_vbox: VBoxContainer
var _garage_btn: Button

# Tab 1: Paint
var _paint_preview_card: PanelContainer
var _paint_preview: ColorRect
var _paint_hex_lbl: Label
var _paint_preset_btns: Array[Button] = []
var _paint_r_slider: HSlider
var _paint_g_slider: HSlider
var _paint_b_slider: HSlider
var _paint_s_slider: HSlider
var _paint_r_val: Label
var _paint_g_val: Label
var _paint_b_val: Label
var _paint_s_val: Label
var _finish_btns: Array[Button] = []
var _paint_color: Color = Color(1.0, 1.0, 1.0)
var _paint_strength: float = 0.0
var _paint_finish: int = 0
var _suppress_paint_emit: bool = false
var _paint_mode: String = "material" # material | mask | none
var _skins_box: VBoxContainer
var _paint_note_card: PanelContainer
var _paint_note: Label
var _paint_controls: VBoxContainer
var _skin_buttons: Dictionary = {} # lower-case skin name ("" = factory) -> Button

# Tab 2: Parts
var _parts_search: LineEdit
var _parts_count_lbl: Label
var _parts_vbox: VBoxContainer
var _parts_empty_search_lbl: Label
var _part_rows: Dictionary = {} # part_name -> Button
var _part_row_entries: Array[Dictionary] = [] # [{row, part_name, haystack}]
var _all_parts: Array[String] = []
var _hidden_parts: Dictionary = {} # part_name -> true
var _strip_btn: Button
var _restore_btn: Button

# Tab 3: Tuning
const HANDLING := {
	"front_grip": ["Front tyre grip", 70, 130, 100],
	"rear_grip": ["Rear tyre grip", 70, 130, 100],
	"steering_lock": ["Steering lock", 70, 120, 100],
	"steering_return": ["Steering return speed", 50, 200, 100],
	"brake_front": ["Brake balance · front / rear", 30, 80, 50],
	"final_drive": ["Final drive ratio", 75, 135, 100],
}
var _handling_rows := {}

static func clean_handling(raw: Variant) -> Dictionary:
	var values := {}
	for key in HANDLING:
		var spec: Array = HANDLING[key]
		var fallback := float(spec[3]) / 100.0
		var value: Variant = raw.get(key, fallback) if raw is Dictionary else fallback
		if not (value is int or value is float) or not is_finite(float(value)):
			value = fallback
		values[key] = clampf(float(value), float(spec[1]) / 100.0, float(spec[2]) / 100.0)
	var ev_unl := bool(raw.get("ev_unlock", false)) if raw is Dictionary else false
	values["ev_unlock"] = ev_unl
	values["ev_wheelie"] = (ev_unl and bool(raw.get("ev_wheelie", false))) if raw is Dictionary else false
	return values


func _show_handling(raw: Variant) -> void:
	var values := clean_handling(raw)
	for key in _handling_rows:
		var row: Dictionary = _handling_rows[key]
		row.slider.set_value_no_signal(roundi(values[key] * 100.0))
		_label_handling(key)
	_ev_unlock_on = bool(values.get("ev_unlock", false))
	_ev_wheelie_on = bool(values.get("ev_wheelie", false)) if _ev_unlock_on else false
	_refresh_ev_unlock_btn()


func _label_handling(key: String) -> void:
	var row: Dictionary = _handling_rows[key]
	var pct := roundi(row.slider.value)
	row.val.text = "%d / %d" % [pct, 100 - pct] if key == "brake_front" else "%d%%" % pct


func _change_handling(pct: float, key: String) -> void:
	_label_handling(key)
	handling_changed.emit({key: pct / 100.0})


func _refresh_ev_unlock_btn() -> void:
	if _ev_unlock_btn == null:
		return
	if _ev_unlock_on:
		_ev_unlock_btn.text = Loc.t("CONTROLLER UNLOCKED (75–80 km/h) · ON", "КОНТРОЛЛЕР РАЗБЛОКИРОВАН (75–80 км/ч) · ВКЛ")
		RixofUI.style_accent_button(_ev_unlock_btn, 10, 12, 6)
	else:
		_ev_unlock_btn.text = Loc.t("UNLOCK CONTROLLER (75–80 km/h) · STOCK", "РАЗБЛОКИРОВКА КОНТРОЛЛЕРА (75–80 км/ч) · СТОК")
		RixofUI.style_button(_ev_unlock_btn, RixofUI.asphalt(0.96), RixofUI.COL_ASPHALT_HOVER, 10, 12, 6, false)
	if _ev_wheelie_btn != null:
		_ev_wheelie_btn.visible = _ev_unlock_on and _ev_is_bike
		if _ev_wheelie_on:
			_ev_wheelie_btn.text = Loc.t("WHEELIE BUTTON · ON", "КНОПКА ВИЛЛИ · ВКЛ")
			RixofUI.style_accent_button(_ev_wheelie_btn, 10, 12, 6)
		else:
			_ev_wheelie_btn.text = Loc.t("WHEELIE BUTTON · OFF", "КНОПКА ВИЛЛИ · ВЫКЛ")
			RixofUI.style_button(_ev_wheelie_btn, RixofUI.asphalt(0.96), RixofUI.COL_ASPHALT_HOVER, 10, 12, 6, false)


var _tune_power_sl: HSlider
var _tune_grip_sl: HSlider
var _tune_psi_sl: HSlider
var _tune_power_row: Control
var _tune_psi_row: Control
var _tune_power_val: Label
var _tune_grip_val: Label
var suspension := SuspensionPage.new()
var _tune_psi_val: Label
var _wheel_psi_toggle: Button
var _wheel_psi_box: VBoxContainer
var _wheel_psi_rows: Array = [] # [{wheel_idx, slider, val, punctured}]
var _wheel_psi_expanded: bool = false
var _last_wheel_pressures: Array = []
var _ev_unlock_box: VBoxContainer
var _ev_unlock_btn: Button
var _ev_wheelie_btn: Button
var _ev_unlock_on: bool = false
var _ev_wheelie_on: bool = false
var _ev_is_bike: bool = false
var _drivetrain_box: VBoxContainer
var _tyres_box: VBoxContainer
var _suppress_tuning_emit: bool = false
var _last_tyres_info: Dictionary = {}
var _last_dt_info: Dictionary = {}

func _make_card(parent: Control, pad_x: int = 12, pad_y: int = 12, asphalt: bool = false) -> VBoxContainer:
	var p := PanelContainer.new()
	p.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var bg := RixofUI.asphalt(0.96) if asphalt else RixofUI.card(0.98)
	p.add_theme_stylebox_override("panel", RixofUI.box(bg, 14, pad_x, pad_x, pad_y, pad_y))
	parent.add_child(p)
	if asphalt:
		_themed_asphalt_cards.append(p)
	else:
		_themed_cards.append(p)
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 8)
	p.add_child(vb)
	return vb

func _style_secondary_btn(btn: Button, radius: int = 10, font_sz: int = 12) -> void:
	btn.focus_mode = Control.FOCUS_NONE
	btn.clip_text = true
	btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	btn.add_theme_font_size_override("font_size", font_sz)
	RixofUI.style_button(btn, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, radius, 12, 8, false)
	if not _themed_secondary_btns.has(btn):
		_themed_secondary_btns.append(btn)

func _style_slider(sl: HSlider) -> void:
	sl.custom_minimum_size = Vector2(0, 26)
	sl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	RixofUI.style_slider(sl)
	if not _themed_sliders.has(sl):
		_themed_sliders.append(sl)

func _ready() -> void:
	name = "ConfiguratorUI"
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP

	# Left flush Studio Side Drawer (rounded right corners only, leaves 68%+ open for live 3D car!)
	set_anchors_preset(Control.PRESET_LEFT_WIDE)
	offset_left = 0
	offset_top = 0
	offset_right = 392
	offset_bottom = 0

	add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.96), 20, 16, 16, 16, 14))

	var root_vb := VBoxContainer.new()
	root_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_vb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vb.add_theme_constant_override("separation", 10)
	add_child(root_vb)

	# --- Studio Header ---
	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 8)
	root_vb.add_child(hdr)

	var title_col := VBoxContainer.new()
	title_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_col.add_theme_constant_override("separation", 1)
	hdr.add_child(title_col)

	_eyebrow_lbl = Label.new()
	_eyebrow_lbl.text = ""
	_eyebrow_lbl.visible = false
	title_col.add_child(_eyebrow_lbl)

	_title_lbl = Label.new()
	_title_lbl.text = Loc.t("CONFIGURATOR", "КОНФИГУРАТОР")
	_title_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 18)
	_title_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	title_col.add_child(_title_lbl)

	_subtitle_lbl = Label.new()
	_subtitle_lbl.text = "Vehicle"
	_subtitle_lbl.add_theme_font_size_override("font_size", 12)
	_subtitle_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	_subtitle_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	title_col.add_child(_subtitle_lbl)

	_close_btn = Button.new()
	_close_btn.text = "✕"
	_close_btn.focus_mode = Control.FOCUS_NONE
	_close_btn.custom_minimum_size = Vector2(38, 38)
	_close_btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	RixofUI.style_button(_close_btn, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 12, 8, 6, false)
	_close_btn.pressed.connect(func():
		visible = false
		closed.emit()
	)
	hdr.add_child(_close_btn)

	# --- Balanced 4x2 Pill Tab Capsule ---
	_tabs_capsule = PanelContainer.new()
	_tabs_capsule.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.96), 14, 4, 4, 4, 4))
	root_vb.add_child(_tabs_capsule)

	var tab_hb := GridContainer.new()
	tab_hb.columns = 4
	tab_hb.add_theme_constant_override("h_separation", 4)
	tab_hb.add_theme_constant_override("v_separation", 4)
	_tabs_capsule.add_child(tab_hb)

	var tab_specs := [
		["CONFIGS", "ВЕРСИИ"],
		["PAINT", "ПОКРАСКА"],
		["PARTS", "ДЕТАЛИ"],
		["TUNING", "ТЮНИНГ"],
		["INTERIOR", "САЛОН"],
		["STYLING", "СТАЙЛИНГ"],
		["SUSPENSION", "ПОДВЕСКА"],
		["PLATES", "НОМЕРА"],
	]
	for i in range(tab_specs.size()):
		var tb := Button.new()
		tb.text = Loc.t(tab_specs[i][0], tab_specs[i][1])
		tb.set_meta("_tab_en", tab_specs[i][0])
		tb.set_meta("_tab_ru", tab_specs[i][1])
		tb.focus_mode = Control.FOCUS_NONE
		tb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tb.custom_minimum_size = Vector2(0, 34)
		tb.clip_text = true
		tb.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		var idx := i
		tb.pressed.connect(func(): select_tab(idx))
		tab_hb.add_child(tb)
		_tab_buttons.append(tb)
	# Keep Styling visually right after Configs (preserves _tab_buttons[5] index contract!)
	tab_hb.move_child(_tab_buttons[5], 1)

	_wide_tabs = HBoxContainer.new()
	_wide_tabs.visible = false
	root_vb.add_child(_wide_tabs)

	# --- Single Scrollable Content Area (required by TouchScroll tests) ---
	_main_scroll = ScrollContainer.new()
	_main_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_main_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_main_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	root_vb.add_child(_main_scroll)

	var scroll_vb := VBoxContainer.new()
	scroll_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll_vb.add_theme_constant_override("separation", 0)
	_main_scroll.add_child(scroll_vb)

	var scroll_pad := MarginContainer.new()
	scroll_pad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll_pad.add_theme_constant_override("margin_right", 6)
	scroll_pad.add_theme_constant_override("margin_bottom", 8)
	scroll_vb.add_child(scroll_pad)

	var content_holder := VBoxContainer.new()
	content_holder.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content_holder.add_theme_constant_override("separation", 10)
	scroll_pad.add_child(content_holder)

	_build_configs_page(content_holder)
	_build_paint_page(content_holder)
	_build_parts_page(content_holder)
	_build_tuning_page(content_holder)
	_build_interior_page(content_holder)
	_build_styling_page(content_holder)
	content_holder.add_child(suspension)
	_pages.append(suspension)
	content_holder.add_child(plates)
	_pages.append(plates)
	visibility_changed.connect(_sync_interior)

	# --- Footer Primary CTA (with clean hairline separation so scrolled headers never touch CTA) ---
	var foot_sep := HSeparator.new()
	root_vb.add_child(foot_sep)
	_save_btn = Button.new()
	_save_btn.name = "BtnSaveBuild"
	_save_btn.text = "SAVE TO GARAGE"
	_save_btn.focus_mode = Control.FOCUS_NONE
	_save_btn.custom_minimum_size = Vector2(0, 44)
	_save_btn.add_theme_font_size_override("font_size", 13)
	RixofUI.style_accent_button(_save_btn, 12, 16, 10)
	_save_btn.pressed.connect(func(): save_build_requested.emit())
	root_vb.add_child(_save_btn)

	select_tab(0)

# ----------------------------------------------------------------------------
# TAB 0: CONFIGS
# ----------------------------------------------------------------------------
func _build_configs_page(parent: Control) -> void:
	var page := VBoxContainer.new()
	page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.add_theme_constant_override("separation", 8)
	parent.add_child(page)
	_pages.append(page)

	page.add_child(RixofUI.make_section_header("TRIM / CONFIGURATION", 2, "КОМПЛЕКТАЦИЯ"))

	_configs_hint = _note("")
	RixofUI.bind_loc(_configs_hint, "Select a trim or variant for instant hot-swap:", "Выберите комплектацию для мгновенной замены:")
	page.add_child(_configs_hint)

	_configs_vbox = VBoxContainer.new()
	_configs_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_configs_vbox.add_theme_constant_override("separation", 6)
	page.add_child(_configs_vbox)

	page.add_child(HSeparator.new())

	_garage_btn = Button.new()
	_garage_btn.text = "BROWSE ALL VEHICLES"
	_garage_btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
	_garage_btn.custom_minimum_size = Vector2(0, 44)
	_style_secondary_btn(_garage_btn, 12, 13)
	RixofUI.attach_chevron(_garage_btn, RixofUI.COL_ACCENT, false)
	_garage_btn.pressed.connect(func():
		visible = false
		open_garage_requested.emit()
	)
	page.add_child(_garage_btn)

# ----------------------------------------------------------------------------
# TAB 1: PAINT & SKINS
# ----------------------------------------------------------------------------
func _build_paint_page(parent: Control) -> void:
	var page := VBoxContainer.new()
	page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.add_theme_constant_override("separation", 10)
	parent.add_child(page)
	_pages.append(page)

	_skins_box = VBoxContainer.new()
	_skins_box.add_theme_constant_override("separation", 6)
	_skins_box.visible = false
	page.add_child(_skins_box)

	_paint_note_card = PanelContainer.new()
	_paint_note_card.visible = false
	_paint_note_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.96), 12, 12, 12, 10, 10))
	_themed_asphalt_cards.append(_paint_note_card)
	page.add_child(_paint_note_card)

	_paint_note = Label.new()
	_paint_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_paint_note.add_theme_font_size_override("font_size", 12)
	_paint_note.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	_paint_note.visible = false
	_paint_note_card.add_child(_paint_note)

	var ctl := VBoxContainer.new()
	ctl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ctl.add_theme_constant_override("separation", 10)
	page.add_child(ctl)
	_paint_controls = ctl

	# Quick Paint Presets (true color swatches — zero heuristic corruption!)
	ctl.add_child(RixofUI.make_section_header("PAINT PRESETS", 2, "ПАЛИТРА КУЗОВА"))

	var grid := GridContainer.new()
	grid.columns = 4
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 6)
	ctl.add_child(grid)

	_paint_preset_btns.clear()
	for i in range(PAINT_PRESETS.size()):
		var pr: Dictionary = PAINT_PRESETS[i]
		var btn := Button.new()
		btn.focus_mode = Control.FOCUS_NONE
		btn.custom_minimum_size = Vector2(0, 36)
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.clip_text = true
		btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		btn.add_theme_font_size_override("font_size", 11)
		var pcol: Color = pr["col"]
		var pstr: float = float(pr["strength"])
		btn.pressed.connect(func():
			set_paint_preset(pcol, pstr, _paint_finish)
		)
		grid.add_child(btn)
		_paint_preset_btns.append(btn)
	_refresh_paint_preset_buttons()

	# Segmented Finish Selector
	ctl.add_child(RixofUI.make_section_header("PAINT FINISH", 2, "ТИП ПОКРЫТИЯ"))
	var fin_wrap := PanelContainer.new()
	fin_wrap.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.96), 12, 3, 3, 3, 3))
	_themed_asphalt_cards.append(fin_wrap)
	ctl.add_child(fin_wrap)

	var fin_hb := HBoxContainer.new()
	fin_hb.add_theme_constant_override("separation", 4)
	fin_wrap.add_child(fin_hb)
	for fi in range(FINISH_NAMES.size()):
		var fb := Button.new()
		fb.focus_mode = Control.FOCUS_NONE
		fb.text = FINISH_NAMES[fi]
		fb.clip_text = true
		fb.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		fb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		fb.custom_minimum_size = Vector2(0, 32)
		var fidx := fi
		fb.pressed.connect(func():
			_paint_finish = fidx
			_refresh_finish_buttons()
			_emit_paint()
		)
		fin_hb.add_child(fb)
		_finish_btns.append(fb)

	# Custom RGB & Blend Studio Card (with rounded live swatch chip!)
	var rgb_vb := _make_card(ctl, 12, 10, false)
	var cust_hdr := HBoxContainer.new()
	cust_hdr.add_theme_constant_override("separation", 8)
	rgb_vb.add_child(cust_hdr)

	var cust_lbl := Label.new()
	RixofUI.bind_loc(cust_lbl, "CUSTOM COLOR", "СВОЙ ОТТЕНОК")
	cust_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cust_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	cust_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	cust_lbl.add_theme_font_size_override("font_size", 11)
	cust_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	cust_hdr.add_child(cust_lbl)

	_paint_hex_lbl = Label.new()
	_paint_hex_lbl.text = "STOCK"
	_paint_hex_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_paint_hex_lbl.add_theme_font_override("font", RixofUI.mono_bold_font())
	_paint_hex_lbl.add_theme_font_size_override("font_size", 11)
	_paint_hex_lbl.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
	cust_hdr.add_child(_paint_hex_lbl)

	_paint_preview_card = PanelContainer.new()
	_paint_preview_card.clip_children = CanvasItem.CLIP_CHILDREN_AND_DRAW
	_paint_preview_card.custom_minimum_size = Vector2(46, 20)
	_paint_preview_card.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_paint_preview_card.add_theme_stylebox_override("panel", RixofUI.box(Color.WHITE, 7, 0, 0, 0, 0))
	cust_hdr.add_child(_paint_preview_card)

	_paint_preview = ColorRect.new()
	_paint_preview.set_anchors_preset(Control.PRESET_FULL_RECT)
	_paint_preview.color = Color.WHITE
	_paint_preview_card.add_child(_paint_preview)

	var r_row := _make_slider_row(rgb_vb, "Red", 0.0, 255.0, 1.0, 255.0, "Красный")
	_paint_r_slider = r_row["slider"]; _paint_r_val = r_row["val"]
	var g_row := _make_slider_row(rgb_vb, "Green", 0.0, 255.0, 1.0, 255.0, "Зелёный")
	_paint_g_slider = g_row["slider"]; _paint_g_val = g_row["val"]
	var b_row := _make_slider_row(rgb_vb, "Blue", 0.0, 255.0, 1.0, 255.0, "Синий")
	_paint_b_slider = b_row["slider"]; _paint_b_val = b_row["val"]
	var s_row := _make_slider_row(rgb_vb, "Intensity", 0.0, 100.0, 1.0, 0.0, "Насыщенность")
	_paint_s_slider = s_row["slider"]; _paint_s_val = s_row["val"]

	var on_rgb := func(_v: float):
		if _suppress_paint_emit:
			return
		_paint_color = Color(_paint_r_slider.value / 255.0, _paint_g_slider.value / 255.0, _paint_b_slider.value / 255.0)
		if _paint_s_slider.value < 5.0:
			_suppress_paint_emit = true
			_paint_s_slider.value = 100.0
			_suppress_paint_emit = false
		_paint_strength = _paint_s_slider.value / 100.0
		_sync_paint_labels()
		_refresh_paint_preset_buttons()
		_emit_paint()

	_paint_r_slider.value_changed.connect(on_rgb)
	_paint_g_slider.value_changed.connect(on_rgb)
	_paint_b_slider.value_changed.connect(on_rgb)
	_paint_s_slider.value_changed.connect(func(_v: float):
		if _suppress_paint_emit:
			return
		_paint_strength = _paint_s_slider.value / 100.0
		_sync_paint_labels()
		_refresh_paint_preset_buttons()
		_emit_paint()
	)

	var reset_btn := Button.new()
	reset_btn.text = "RESET FACTORY PAINT"
	reset_btn.custom_minimum_size = Vector2(0, 38)
	_style_secondary_btn(reset_btn, 10, 12)
	reset_btn.pressed.connect(func():
		set_paint_preset(Color(1.0, 1.0, 1.0), 0.0, 0)
	)
	ctl.add_child(reset_btn)

# ----------------------------------------------------------------------------
# TAB 2: PARTS
# ----------------------------------------------------------------------------
func _build_parts_page(parent: Control) -> void:
	var page := VBoxContainer.new()
	page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.add_theme_constant_override("separation", 8)
	parent.add_child(page)
	_pages.append(page)

	var hdr_hb := HBoxContainer.new()
	hdr_hb.add_theme_constant_override("separation", 8)
	page.add_child(hdr_hb)
	var sec := RixofUI.make_section_header("BODY PANELS", 2, "КУЗОВНЫЕ ДЕТАЛИ")
	sec.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hdr_hb.add_child(sec)

	_parts_count_lbl = Label.new()
	_parts_count_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_parts_count_lbl.add_theme_font_override("font", RixofUI.mono_bold_font())
	_parts_count_lbl.add_theme_font_size_override("font_size", 11)
	_parts_count_lbl.add_theme_color_override("font_color", RixofUI.accent_text())
	hdr_hb.add_child(_parts_count_lbl)

	var util_hb := HBoxContainer.new()
	util_hb.add_theme_constant_override("separation", 6)
	page.add_child(util_hb)

	_strip_btn = Button.new()
	_strip_btn.text = "STRIP PANELS"
	_strip_btn.focus_mode = Control.FOCUS_NONE
	_strip_btn.clip_text = true
	_strip_btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_strip_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_strip_btn.custom_minimum_size = Vector2(0, 36)
	_strip_btn.add_theme_font_override("font", RixofUI.ui_bold_font())
	_strip_btn.add_theme_font_size_override("font_size", 12)
	RixofUI.style_button(_strip_btn, RixofUI.card(0.98), Color(RixofUI.COL_RED.r, RixofUI.COL_RED.g, RixofUI.COL_RED.b, 0.24), 10, 10, 6, false)
	_strip_btn.add_theme_color_override("font_color", Color(1.0, 0.46, 0.43, 1.0))
	_strip_btn.add_theme_color_override("font_hover_color", Color(1.0, 0.56, 0.54, 1.0))
	_strip_btn.pressed.connect(_strip_removable_panels)
	util_hb.add_child(_strip_btn)

	_restore_btn = Button.new()
	_restore_btn.text = "RESTORE ALL"
	_restore_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_restore_btn.custom_minimum_size = Vector2(0, 36)
	_style_secondary_btn(_restore_btn, 10, 12)
	_restore_btn.pressed.connect(restore_all_parts)
	util_hb.add_child(_restore_btn)

	_parts_search = LineEdit.new()
	_parts_search.name = "PartsSearchInput"
	_parts_search.placeholder_text = "Search parts..."
	_parts_search.clear_button_enabled = true
	_parts_search.custom_minimum_size = Vector2(0, 38)
	_parts_search.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_parts_search.add_theme_font_size_override("font_size", 13)
	RixofUI.style_input(_parts_search)
	_parts_search.text_changed.connect(func(q: String): filter_parts(q))
	page.add_child(_parts_search)

	_parts_empty_search_lbl = _note("No matching parts.")
	_parts_empty_search_lbl.visible = false
	page.add_child(_parts_empty_search_lbl)

	_parts_vbox = VBoxContainer.new()
	_parts_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_parts_vbox.add_theme_constant_override("separation", 6)
	page.add_child(_parts_vbox)

# ----------------------------------------------------------------------------
# TAB 3: TUNING
# ----------------------------------------------------------------------------
func _build_tuning_page(parent: Control) -> void:
	var page := VBoxContainer.new()
	page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.add_theme_constant_override("separation", 10)
	parent.add_child(page)
	_pages.append(page)

	page.add_child(RixofUI.make_section_header("POWER & GRIP", 2, "ДВИГАТЕЛЬ И ШИНЫ"))
	var core_vb := _make_card(page, 12, 10, false)
	var r1 := _make_slider_row(core_vb, "Engine power", 50.0, 250.0, 5.0, 100.0, "Мощность двигателя")
	_tune_power_sl = r1["slider"]; _tune_power_val = r1["val"]; _tune_power_row = r1["box"]
	var r2 := _make_slider_row(core_vb, "Tyre grip", 60.0, 160.0, 5.0, 100.0, "Сцепление шин")
	_tune_grip_sl = r2["slider"]; _tune_grip_val = r2["val"]
	var r5 := _make_slider_row(core_vb, "Tyre pressure", 15.0, 95.0, 1.0, 50.0, "Давление в шинах")
	_tune_psi_sl = r5["slider"]; _tune_psi_val = r5["val"]; _tune_psi_row = r5["box"]

	_wheel_psi_toggle = Button.new()
	_wheel_psi_toggle.name = "BtnPerWheelPsi"
	_wheel_psi_toggle.focus_mode = Control.FOCUS_NONE
	_wheel_psi_toggle.custom_minimum_size = Vector2(0, 34)
	_wheel_psi_toggle.alignment = HORIZONTAL_ALIGNMENT_LEFT
	_wheel_psi_toggle.add_theme_font_size_override("font_size", 11)
	_wheel_psi_toggle.visible = false
	_wheel_psi_toggle.pressed.connect(func():
		_wheel_psi_expanded = not _wheel_psi_expanded
		_refresh_wheel_psi_toggle_visual()
	)
	core_vb.add_child(_wheel_psi_toggle)

	_wheel_psi_box = VBoxContainer.new()
	_wheel_psi_box.name = "PerWheelPsiBox"
	_wheel_psi_box.visible = false
	_wheel_psi_box.add_theme_constant_override("separation", 4)
	core_vb.add_child(_wheel_psi_box)

	_ev_unlock_box = VBoxContainer.new()
	_ev_unlock_box.visible = false
	_ev_unlock_box.add_theme_constant_override("separation", 4)
	core_vb.add_child(_ev_unlock_box)
	var ev_note := _note("")
	RixofUI.bind_loc(ev_note, "Removes electric controller speed/RPM limiter (up to 75-80 km/h).", "Снимает ограничитель контроллера и оборотов электромотора (разгон до 75–80 км/ч).")
	_ev_unlock_box.add_child(ev_note)
	_ev_unlock_btn = Button.new()
	_ev_unlock_btn.name = "BtnEvUnlock"
	_ev_unlock_btn.focus_mode = Control.FOCUS_NONE
	_ev_unlock_btn.custom_minimum_size = Vector2(0, 38)
	_ev_unlock_btn.add_theme_font_size_override("font_size", 11)
	_ev_unlock_btn.pressed.connect(func():
		_ev_unlock_on = not _ev_unlock_on
		if not _ev_unlock_on:
			_ev_wheelie_on = false
		_refresh_ev_unlock_btn()
		handling_changed.emit({"ev_unlock": _ev_unlock_on, "ev_wheelie": _ev_wheelie_on})
	)
	_ev_unlock_box.add_child(_ev_unlock_btn)
	_ev_wheelie_btn = Button.new()
	_ev_wheelie_btn.name = "BtnEvWheelie"
	_ev_wheelie_btn.focus_mode = Control.FOCUS_NONE
	_ev_wheelie_btn.custom_minimum_size = Vector2(0, 36)
	_ev_wheelie_btn.add_theme_font_size_override("font_size", 11)
	_ev_wheelie_btn.visible = false
	_ev_wheelie_btn.pressed.connect(func():
		_ev_wheelie_on = not _ev_wheelie_on
		_refresh_ev_unlock_btn()
		handling_changed.emit({"ev_wheelie": _ev_wheelie_on})
	)
	_ev_unlock_box.add_child(_ev_wheelie_btn)
	_refresh_ev_unlock_btn()

	var on_tune := func(_v: float):
		if _suppress_tuning_emit:
			return
		_sync_tuning_labels()
		_emit_tuning()

	for sl in [_tune_power_sl, _tune_grip_sl]:
		sl.value_changed.connect(on_tune)
	_tune_psi_sl.value_changed.connect(func(v: float):
		if _suppress_tuning_emit:
			return
		_sync_tuning_labels()
		_suppress_tuning_emit = true
		for wr in _wheel_psi_rows:
			if not bool(wr.get("punctured", false)):
				var wsl: HSlider = wr["slider"]
				wsl.value = v
				(wr["val"] as Label).text = "%d PSI" % int(round(v))
		_suppress_tuning_emit = false
		_emit_tuning()
	)

	page.add_child(RixofUI.make_section_header("HANDLING", 4, "УПРАВЛЯЕМОСТЬ"))
	var hand_vb := _make_card(page, 12, 10, false)
	var hand_note := _note("")
	RixofUI.bind_loc(hand_note, "Axle grip multiplies tyre grip. A higher final drive shortens every gear.", "Сцепление по осям умножает общее. Выше главная пара — короче передачи и резче разгон.")
	hand_vb.add_child(hand_note)
	for key in HANDLING:
		var spec: Array = HANDLING[key]
		var row := _make_slider_row(hand_vb, spec[0], spec[1], spec[2], 5.0, spec[3])
		_handling_rows[key] = row
		row.slider.value_changed.connect(_change_handling.bind(key))

	_tyres_box = VBoxContainer.new()
	_tyres_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tyres_box.add_theme_constant_override("separation", 6)
	page.add_child(_tyres_box)

	_drivetrain_box = VBoxContainer.new()
	_drivetrain_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_drivetrain_box.add_theme_constant_override("separation", 6)
	page.add_child(_drivetrain_box)

	var reset_btn := Button.new()
	reset_btn.text = "RESET TUNING"
	reset_btn.custom_minimum_size = Vector2(0, 38)
	_style_secondary_btn(reset_btn, 10, 12)
	reset_btn.pressed.connect(func():
		set_tuning_values(1.0, 1.0, 50.0)
		_show_handling({})
		handling_changed.emit(clean_handling({}))
	)
	page.add_child(reset_btn)

# ----------------------------------------------------------------------------
# TAB 5: STYLING
# ----------------------------------------------------------------------------
const CarParts := preload("res://scripts/main/CarParts.gd")
const RIM_COLORS := [ # Factory keeps the finish of the wheel
	Color(1, 1, 1, 0), Color("d9dcdf"), Color("f4f4f2"), Color("17181b"), Color("4b4f55"), Color("7a5433"),
	Color("c39a3f"), Color("b3202a"), Color("1f4fb0"), Color("2aa198"), Color("d64f8a"), Color("6fbf3a"),
]
var _styling_box: VBoxContainer
var _part_slots: Array = []
var _fitted := {}          # slot id -> part id
var _rim_color := Color(1, 1, 1, 0)
var _open_slot := ""       # the unfolded category

func _build_styling_page(parent: Control) -> void:
	_styling_box = VBoxContainer.new()
	_styling_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_styling_box.add_theme_constant_override("separation", 6)
	parent.add_child(_styling_box)
	_pages.append(_styling_box)

func _show_part_slots(slots: Array, custom: Dictionary) -> void:
	_part_slots = slots
	_fitted = (custom.parts as Dictionary).duplicate() if custom.get("parts") is Dictionary else {}
	var c: Variant = custom.get("rim_color", [])
	_rim_color = Color(c[0], c[1], c[2], c[3]) if c is Array and c.size() == 4 else Color(1, 1, 1, 0)
	_tab_buttons[5].visible = not slots.is_empty()
	if slots.is_empty() and active_tab == 5:
		active_tab = 0
	if not slots.any(func(s: Dictionary) -> bool: return s.id == _open_slot):
		_open_slot = ""
	_rebuild_styling()

func fitted_part(spec: Dictionary) -> Dictionary:
	return CarParts.chosen(spec, {"parts": _fitted})

func fit_part(slot_id: String, part_id: String) -> void:
	_fitted[slot_id] = part_id
	_rebuild_styling()
	fitted_parts_changed.emit(_fitted.duplicate())

func _set_rim_color(c: Color) -> void:
	_rim_color = c
	_rebuild_styling()
	rim_color_changed.emit([c.r, c.g, c.b, c.a])

func _scroll_to_slot(slot_id: String) -> void:
	await get_tree().process_frame
	var head := _styling_box.get_node_or_null("Slot_" + slot_id) as Control
	if head != null and _open_slot == slot_id and _main_scroll != null:
		_main_scroll.scroll_vertical = int(head.position.y)

func _rebuild_styling() -> void:
	for ch in _styling_box.get_children():
		_styling_box.remove_child(ch)
		ch.queue_free()
	if not _part_slots.is_empty():
		_styling_box.add_child(RixofUI.make_section_header(Loc.t("BODYKIT & WHEELS", "ОБВЕС И КОЛЁСА"), 2))
	for spec: Dictionary in _part_slots:
		var fitted := fitted_part(spec)
		var is_custom := _fitted.has(spec.id) and str(spec.parts[0].id) != str(fitted.id)
		var head := Button.new()
		head.name = "Slot_" + spec.id
		head.focus_mode = Control.FOCUS_NONE
		head.custom_minimum_size = Vector2(0, 44)
		head.alignment = HORIZONTAL_ALIGNMENT_LEFT
		head.clip_text = true
		head.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		head.add_theme_font_size_override("font_size", 13)
		var unfolded: bool = _open_slot == spec.id
		var prefix := "▾  " if unfolded else ("●  " if is_custom else "▸  ")
		head.text = "%s%s:  %s" % [prefix, Loc.t(spec.en, spec.ru), Loc.t(fitted.en, fitted.ru)]
		if unfolded:
			RixofUI.style_button(head, RixofUI.COL_ASPHALT_HOVER, RixofUI.COL_ASPHALT_HOVER, 12, 14, 8, false)
			head.add_theme_font_override("font", RixofUI.ui_bold_font())
			head.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
			head.add_theme_color_override("font_hover_color", RixofUI.COL_ACCENT)
		else:
			RixofUI.style_button(head, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 12, 14, 8, false)
			if is_custom:
				head.add_theme_color_override("font_color", RixofUI.COL_TEXT)
		head.pressed.connect(func():
			_open_slot = "" if unfolded else str(spec.id)
			_rebuild_styling()
			_scroll_to_slot.call_deferred(str(spec.id)))
		_styling_box.add_child(head)
		if not unfolded:
			continue
		var tray := PanelContainer.new()
		tray.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.94), 12, 8, 8, 8, 8))
		_styling_box.add_child(tray)
		var tray_vb := VBoxContainer.new()
		tray_vb.add_theme_constant_override("separation", 8)
		tray.add_child(tray_vb)

		var grid := GridContainer.new()
		grid.columns = 2
		grid.add_theme_constant_override("h_separation", 6)
		grid.add_theme_constant_override("v_separation", 6)
		tray_vb.add_child(grid)
		for p: Dictionary in spec.parts:
			var b := Button.new()
			b.name = "Part_%s_%s" % [spec.id, p.id]
			b.focus_mode = Control.FOCUS_NONE
			b.text = Loc.t(p.en, p.ru)
			b.custom_minimum_size = Vector2(0, 48)
			b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			b.add_theme_font_size_override("font_size", 12)
			if p.id == fitted.id:
				RixofUI.style_accent_button(b, 10, 8, 6)
			else:
				RixofUI.style_button(b, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 8, 6, false)
			b.pressed.connect(fit_part.bind(str(spec.id), str(p.id)))
			grid.add_child(b)
		if fitted.wheel != "":
			tray_vb.add_child(RixofUI.make_section_header(Loc.t("RIM COLOUR", "ЦВЕТ ДИСКОВ"), 2))
			var colors := GridContainer.new()
			colors.columns = 6
			colors.add_theme_constant_override("h_separation", 5)
			colors.add_theme_constant_override("v_separation", 5)
			tray_vb.add_child(colors)
			for c: Color in RIM_COLORS:
				var b := Button.new()
				b.focus_mode = Control.FOCUS_NONE
				b.custom_minimum_size = Vector2(0, 36)
				b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				var bg := Color(c, 1.0) if c.a > 0.0 else Color("3a3f47")
				b.text = "✓" if c.is_equal_approx(_rim_color) else ("↺" if c.a == 0.0 else "")
				var dark_txt := bg.get_luminance() > 0.52
				RixofUI.style_button(b, bg, bg.lightened(0.18), 9, 4, 4, dark_txt)
				b.pressed.connect(_set_rim_color.bind(c))
				colors.add_child(b)

	var stock := Button.new()
	stock.name = "BtnStockParts"
	stock.text = Loc.t("BACK TO STOCK", "ВЕРНУТЬ ЗАВОДСКОЕ")
	stock.custom_minimum_size = Vector2(0, 40)
	_style_secondary_btn(stock, 10, 12)
	stock.pressed.connect(func():
		_fitted.clear()
		_set_rim_color(Color(1, 1, 1, 0))
		fitted_parts_changed.emit({}))
	_styling_box.add_child(stock)

# ----------------------------------------------------------------------------
# TAB 4: INTERIOR (Digital Speedometer + Dashcam)
# ----------------------------------------------------------------------------
const DISPLAY_SLIDERS := [
	["x", "To the side", 100.0, 1.0], ["z", "Back", 100.0, 1.0], ["size", "Display size", 100.0, 5.0], ["lift", "Display height", 100.0, 0.5],
	["tilt", "Display tilt", 1.0, 1.0], ["turn", "Display turn", 1.0, 1.0],
]
var _interior_on := false
var _display_rows := {}
var _display_colors: Array[Button] = []
var _display_box: VBoxContainer
var _display_btn: Button
var _display_none: Label
var _display_installed := false
var _suppress_display := false

func is_interior_open() -> bool:
	return visible and active_tab == 4

func _sync_interior() -> void:
	if _interior_on != is_interior_open():
		_interior_on = not _interior_on
		interior_shown.emit(_interior_on)

var _display_section: VBoxContainer
var _dash_screen_section: VBoxContainer
var _dash_screen_preset_btns: Dictionary = {} # int (-1..3) -> Button
var _dash_screen_color_btns: Array[Button] = []
var _dash_screen_stock_col_btn: Button
var _dash_screen_unit_btns: Dictionary = {} # ""|"kmh"|"mph" -> Button
var _dash_screen_cfg: Dictionary = {}
var _dash_screen_has: bool = false

func _build_interior_page(parent: Control) -> void:
	var page := VBoxContainer.new()
	page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.add_theme_constant_override("separation", 10)
	parent.add_child(page)
	_pages.append(page)

	_build_dash_screen_section(page)

	_display_section = VBoxContainer.new()
	_display_section.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_display_section.add_theme_constant_override("separation", 8)
	page.add_child(_display_section)

	_display_section.add_child(RixofUI.make_section_header("DIGITAL SPEEDOMETER", 2, "ЦИФРОВОЙ СПИДОМЕТР"))
	var sp_vb := _make_card(_display_section, 12, 12, false)
	sp_vb.add_child(_note("Speed, gear and shift lights on the dash."))
	_display_none = _note("This vehicle has no driver's view to mount it in.")
	sp_vb.add_child(_display_none)

	_display_btn = Button.new()
	_display_btn.name = "BtnDisplay"
	_display_btn.focus_mode = Control.FOCUS_NONE
	_display_btn.custom_minimum_size = Vector2(0, 42)
	_display_btn.pressed.connect(func(): display_toggled.emit(not _display_installed))
	sp_vb.add_child(_display_btn)

	_display_box = VBoxContainer.new()
	_display_box.add_theme_constant_override("separation", 8)
	sp_vb.add_child(_display_box)
	_display_box.add_child(_note("Drag the display along the dash or set it with the sliders. Drag elsewhere to look around."))
	_display_box.add_child(RixofUI.make_section_header("DISPLAY COLOUR", 2, "ЦВЕТ ПОДСВЕТКИ"))
	var colors := HBoxContainer.new()
	colors.add_theme_constant_override("separation", 6)
	_display_box.add_child(colors)
	for i in CabinDisplay.COLORS.size():
		var col: Color = CabinDisplay.COLORS[i]
		var b := Button.new()
		b.focus_mode = Control.FOCUS_NONE
		b.custom_minimum_size = Vector2(0, 38)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		RixofUI.style_button(b, col, col.lightened(0.18), 10, 4, 4, col.get_luminance() > 0.52)
		b.pressed.connect(func():
			_mark_display_color(i)
			display_changed.emit("color", i)
		)
		colors.add_child(b)
		_display_colors.append(b)
	for spec: Array in DISPLAY_SLIDERS:
		var limit: Array = CabinDisplay.LIMITS[spec[0]]
		var row := _make_slider_row(_display_box, spec[1], limit[0] * spec[2], limit[1] * spec[2], spec[3], limit[2] * spec[2])
		_display_rows[spec[0]] = row
		row.slider.value_changed.connect(func(v: float):
			_label_display(spec[0], v)
			if not _suppress_display:
				display_changed.emit(spec[0], v / spec[2])
		)
	var reset := Button.new()
	reset.text = "PUT BACK BY THE WHEEL"
	reset.custom_minimum_size = Vector2(0, 38)
	_style_secondary_btn(reset, 10, 12)
	reset.pressed.connect(func(): display_toggled.emit(true))
	_display_box.add_child(reset)
	_build_dashcam(page)


func _build_dash_screen_section(page: Control) -> void:
	_dash_screen_section = VBoxContainer.new()
	_dash_screen_section.name = "DashScreenSection"
	_dash_screen_section.visible = false
	_dash_screen_section.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_dash_screen_section.add_theme_constant_override("separation", 8)
	page.add_child(_dash_screen_section)

	_dash_screen_section.add_child(RixofUI.make_section_header("INSTRUMENT DISPLAY", 2, "ПРИБОРНЫЙ ДИСПЛЕЙ"))
	var card := _make_card(_dash_screen_section, 12, 12, false)
	var note := _note(Loc.t("Choose dial layout, backlight colour and speed units.", "Выберите стиль циферблата, цвет подсветки и единицы скорости."))
	card.add_child(note)

	card.add_child(RixofUI.make_section_header("DIAL STYLE", 2, "СТИЛЬ ЦИФЕРБЛАТА"))
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 6)
	card.add_child(grid)
	for choice: Array in DashScreen.PRESET_CHOICES:
		var pid: int = int(choice[0])
		var b := Button.new()
		b.name = "BtnDashPreset_%d" % pid
		b.text = Loc.t(str(choice[1]), str(choice[2]))
		b.set_meta("_lbl_en", str(choice[1]))
		b.set_meta("_lbl_ru", str(choice[2]))
		b.focus_mode = Control.FOCUS_NONE
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.custom_minimum_size = Vector2(0, 36)
		b.add_theme_font_size_override("font_size", 11)
		b.pressed.connect(func():
			var next := _dash_screen_cfg.duplicate()
			if pid < 0:
				next.erase("preset")
			else:
				next["preset"] = pid
			_dash_screen_cfg = DashScreen.clean_override(next)
			_refresh_dash_screen_buttons()
			dash_screen_changed.emit(_dash_screen_cfg)
		)
		grid.add_child(b)
		_dash_screen_preset_btns[pid] = b

	card.add_child(RixofUI.make_section_header("ACCENT COLOUR", 2, "ЦВЕТ ПОДСВЕТКИ"))
	var col_hb := HBoxContainer.new()
	col_hb.add_theme_constant_override("separation", 5)
	card.add_child(col_hb)
	_dash_screen_stock_col_btn = Button.new()
	_dash_screen_stock_col_btn.name = "BtnDashColorStock"
	_dash_screen_stock_col_btn.text = Loc.t("AUTO", "СТОК")
	_dash_screen_stock_col_btn.focus_mode = Control.FOCUS_NONE
	_dash_screen_stock_col_btn.custom_minimum_size = Vector2(54, 34)
	_dash_screen_stock_col_btn.add_theme_font_size_override("font_size", 10)
	_dash_screen_stock_col_btn.pressed.connect(func():
		var next := _dash_screen_cfg.duplicate()
		next.erase("accent")
		_dash_screen_cfg = DashScreen.clean_override(next)
		_refresh_dash_screen_buttons()
		dash_screen_changed.emit(_dash_screen_cfg)
	)
	col_hb.add_child(_dash_screen_stock_col_btn)
	for ci in range(DashScreen.ACCENT_COLORS.size()):
		var col: Color = DashScreen.ACCENT_COLORS[ci]
		var hex_s := "#" + col.to_html(false).to_lower()
		var cb := Button.new()
		cb.name = "BtnDashColor_%d" % ci
		cb.set_meta("_hex", hex_s)
		cb.focus_mode = Control.FOCUS_NONE
		cb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		cb.custom_minimum_size = Vector2(0, 34)
		RixofUI.style_button(cb, col, col.lightened(0.18), 8, 2, 2, col.get_luminance() > 0.52)
		cb.pressed.connect(func():
			var next := _dash_screen_cfg.duplicate()
			next["accent"] = hex_s
			_dash_screen_cfg = DashScreen.clean_override(next)
			_refresh_dash_screen_buttons()
			dash_screen_changed.emit(_dash_screen_cfg)
		)
		col_hb.add_child(cb)
		_dash_screen_color_btns.append(cb)

	card.add_child(RixofUI.make_section_header("UNITS", 2, "ЕДИНИЦЫ"))
	var u_hb := HBoxContainer.new()
	u_hb.add_theme_constant_override("separation", 6)
	card.add_child(u_hb)
	for u_spec: Array in [["", "STOCK", "СТОК"], ["kmh", "KM/H", "КМ/Ч"], ["mph", "MPH", "МИЛЬ/Ч"]]:
		var uid: String = str(u_spec[0])
		var ub := Button.new()
		ub.name = "BtnDashUnit_" + ("stock" if uid.is_empty() else uid)
		ub.text = Loc.t(str(u_spec[1]), str(u_spec[2]))
		ub.set_meta("_lbl_en", str(u_spec[1]))
		ub.set_meta("_lbl_ru", str(u_spec[2]))
		ub.focus_mode = Control.FOCUS_NONE
		ub.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		ub.custom_minimum_size = Vector2(0, 34)
		ub.add_theme_font_size_override("font_size", 11)
		ub.pressed.connect(func():
			var next := _dash_screen_cfg.duplicate()
			if uid.is_empty():
				next.erase("units")
			else:
				next["units"] = uid
			_dash_screen_cfg = DashScreen.clean_override(next)
			_refresh_dash_screen_buttons()
			dash_screen_changed.emit(_dash_screen_cfg)
		)
		u_hb.add_child(ub)
		_dash_screen_unit_btns[uid] = ub


func _refresh_dash_screen_buttons() -> void:
	var active_p: int = int(_dash_screen_cfg.get("preset", -1)) if _dash_screen_cfg.has("preset") else -1
	for pid: int in _dash_screen_preset_btns.keys():
		var b: Button = _dash_screen_preset_btns[pid]
		b.text = Loc.t(str(b.get_meta("_lbl_en", "")), str(b.get_meta("_lbl_ru", "")))
		if pid == active_p:
			RixofUI.style_accent_button(b, 10, 8, 6)
		else:
			RixofUI.style_button(b, RixofUI.asphalt(0.96), RixofUI.COL_ASPHALT_HOVER, 10, 8, 6, false)
	var active_hex := str(_dash_screen_cfg.get("accent", "")).to_lower()
	if _dash_screen_stock_col_btn != null:
		_dash_screen_stock_col_btn.text = Loc.t("AUTO", "СТОК")
		if active_hex.is_empty():
			RixofUI.style_accent_button(_dash_screen_stock_col_btn, 8, 6, 4)
		else:
			RixofUI.style_button(_dash_screen_stock_col_btn, RixofUI.asphalt(0.96), RixofUI.COL_ASPHALT_HOVER, 8, 6, 4, false)
	for cb: Button in _dash_screen_color_btns:
		cb.text = "✓" if str(cb.get_meta("_hex", "")) == active_hex else ""
	var active_u := str(_dash_screen_cfg.get("units", ""))
	for uid: String in _dash_screen_unit_btns.keys():
		var ub: Button = _dash_screen_unit_btns[uid]
		ub.text = Loc.t(str(ub.get_meta("_lbl_en", "")), str(ub.get_meta("_lbl_ru", "")))
		if uid == active_u:
			RixofUI.style_accent_button(ub, 10, 8, 5)
		else:
			RixofUI.style_button(ub, RixofUI.asphalt(0.96), RixofUI.COL_ASPHALT_HOVER, 10, 8, 5, false)


func refresh_dash_screen(has_screen: bool, cfg: Dictionary) -> void:
	_dash_screen_has = has_screen
	_dash_screen_cfg = DashScreen.clean_override(cfg)
	if _dash_screen_section != null:
		_dash_screen_section.visible = has_screen
	if _display_section != null:
		_display_section.visible = (not has_screen) or (not _display_none.visible)
	_refresh_dash_screen_buttons()


const DASHCAM_SLIDERS := [
	["x", "To the side", 100.0, 1.0], ["y", "Up", 100.0, 1.0], ["z", "Back", 100.0, 1.0],
	["turn", "Camera turn", 1.0, 1.0], ["tilt", "Camera tilt", 1.0, 1.0], ["fov", "Angle of view", 1.0, 1.0],
]
var _dashcam_section: VBoxContainer
var _dashcam_rows := {}
var _dashcam_box: VBoxContainer
var _dashcam_view: Button
var _dashcam_off: Button
var _dashcam_places: HBoxContainer

func _build_dashcam(page: Control) -> void:
	_dashcam_section = VBoxContainer.new()
	_dashcam_section.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_dashcam_section.add_theme_constant_override("separation", 8)
	page.add_child(_dashcam_section)

	_dashcam_section.add_child(RixofUI.make_section_header("DASHCAM", 6, "ВИДЕОРЕГИСТРАТОР"))
	var dc_vb := _make_card(_dashcam_section, 12, 12, false)
	dc_vb.add_child(_note("A camera of your own anywhere in the cabin. It joins the list of cameras and works in replays."))
	_dashcam_places = HBoxContainer.new()
	_dashcam_places.add_theme_constant_override("separation", 5)
	dc_vb.add_child(_dashcam_places)
	for place: Array in [["road", "ROAD"], ["driver", "DRIVER"], ["behind", "FROM BEHIND"]]:
		var b := Button.new()
		b.name = "BtnDashcam_" + place[0]
		b.text = place[1]
		b.focus_mode = Control.FOCUS_NONE
		b.clip_text = true
		b.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		b.custom_minimum_size = Vector2(0, 38)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.add_theme_font_size_override("font_size", 11)
		RixofUI.style_button(b, RixofUI.asphalt(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 6, 6, false)
		b.pressed.connect(func(): dashcam_placed.emit(place[0]))
		_dashcam_places.add_child(b)
	_dashcam_box = VBoxContainer.new()
	_dashcam_box.add_theme_constant_override("separation", 8)
	dc_vb.add_child(_dashcam_box)
	_dashcam_view = Button.new()
	_dashcam_view.name = "BtnDashcamView"
	_dashcam_view.focus_mode = Control.FOCUS_NONE
	_dashcam_view.custom_minimum_size = Vector2(0, 40)
	_dashcam_view.pressed.connect(func(): dashcam_viewed.emit())
	_dashcam_box.add_child(_dashcam_view)
	_dashcam_box.add_child(_note("Drag the camera with a finger or set it with the sliders."))
	for spec: Array in DASHCAM_SLIDERS:
		var limit: Array = CabinCamera.LIMITS[spec[0]]
		var row := _make_slider_row(_dashcam_box, spec[1], limit[0] * spec[2], limit[1] * spec[2], spec[3], limit[2] * spec[2])
		_dashcam_rows[spec[0]] = row
		row.slider.value_changed.connect(func(v: float):
			_label_dashcam(spec[0], v)
			if not _suppress_display:
				dashcam_changed.emit(spec[0], v / spec[2])
		)
	_dashcam_off = Button.new()
	_dashcam_off.name = "BtnDashcamOff"
	_dashcam_off.text = "REMOVE"
	_dashcam_off.focus_mode = Control.FOCUS_NONE
	_dashcam_off.custom_minimum_size = Vector2(0, 38)
	_dashcam_off.add_theme_font_size_override("font_size", 12)
	RixofUI.style_button(_dashcam_off, Color(RixofUI.COL_RED.r, RixofUI.COL_RED.g, RixofUI.COL_RED.b, 0.18), Color(RixofUI.COL_RED.r, RixofUI.COL_RED.g, RixofUI.COL_RED.b, 0.32), 10, 12, 8, false)
	_dashcam_off.add_theme_color_override("font_color", RixofUI.COL_RED_HOVER)
	_dashcam_off.add_theme_color_override("font_hover_color", RixofUI.COL_RED_HOVER)
	_dashcam_off.pressed.connect(func(): dashcam_placed.emit(""))
	_dashcam_box.add_child(_dashcam_off)

func _label_dashcam(key: String, v: float) -> void:
	_dashcam_rows[key].val.text = Loc.t("%+d cm", "%+d см") % roundi(v) if key in ["x", "y", "z"] else ("%d°" if key == "fov" else "%+d°") % roundi(v)

func refresh_dashcam(can_mount: bool, cfg: Dictionary, looking: bool) -> void:
	if _dashcam_section != null:
		_dashcam_section.visible = can_mount
	_dashcam_places.visible = can_mount
	_dashcam_box.visible = can_mount and not cfg.is_empty()
	_dashcam_view.text = Loc.t("BACK TO THE SEAT", "ВЕРНУТЬСЯ ЗА РУЛЬ") if looking else Loc.t("LOOK THROUGH IT", "СМОТРЕТЬ ЧЕРЕЗ НЕЁ")
	if looking:
		RixofUI.style_button(_dashcam_view, RixofUI.asphalt(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 12, 8, false)
	else:
		RixofUI.style_accent_button(_dashcam_view, 10, 12, 8)
	if cfg.is_empty():
		return
	_suppress_display = true
	for spec: Array in DASHCAM_SLIDERS:
		_dashcam_rows[spec[0]].slider.value = cfg[spec[0]] * spec[2]
		_label_dashcam(spec[0], _dashcam_rows[spec[0]].slider.value)
	_suppress_display = false

func _note(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_font_size_override("font_size", 11)
	l.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	return l

func _label_display(key: String, v: float) -> void:
	_display_rows[key].val.text = {"x": Loc.t("%+d cm", "%+d см") % roundi(v), "z": Loc.t("%+d cm", "%+d см") % roundi(v), "size": "%d%%" % roundi(v), "lift": Loc.t("%+.1f cm", "%+.1f см") % v}.get(key, "%+d°" % roundi(v))

func _mark_display_color(idx: int) -> void:
	for i in _display_colors.size():
		_display_colors[i].text = "✓" if i == idx else ""

func refresh_interior(can_mount: bool, cfg: Dictionary) -> void:
	_display_installed = not cfg.is_empty()
	_display_none.visible = not can_mount
	if _display_section != null:
		_display_section.visible = can_mount or not _dash_screen_has
	_display_btn.visible = can_mount
	_display_box.visible = can_mount and _display_installed
	_display_btn.text = Loc.tr_text("REMOVE" if _display_installed else "INSTALL")
	if _display_installed:
		RixofUI.style_button(_display_btn, Color(RixofUI.COL_RED.r, RixofUI.COL_RED.g, RixofUI.COL_RED.b, 0.18), Color(RixofUI.COL_RED.r, RixofUI.COL_RED.g, RixofUI.COL_RED.b, 0.32), 10, 12, 8, false)
		_display_btn.add_theme_color_override("font_color", RixofUI.COL_RED_HOVER)
		_display_btn.add_theme_color_override("font_hover_color", RixofUI.COL_RED_HOVER)
		_suppress_display = true
		for spec: Array in DISPLAY_SLIDERS:
			_display_rows[spec[0]].slider.value = cfg[spec[0]] * spec[2]
			_label_display(spec[0], _display_rows[spec[0]].slider.value)
		_suppress_display = false
		_mark_display_color(int(cfg.color))
	else:
		RixofUI.style_accent_button(_display_btn, 10, 12, 8)

func _make_slider_row(parent: Control, label_txt: String, min_v: float, max_v: float, step_v: float, def_v: float, label_ru: String = "") -> Dictionary:
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 2)
	parent.add_child(box)

	var top := HBoxContainer.new()
	box.add_child(top)
	var lbl := Label.new()
	if not label_ru.is_empty():
		RixofUI.bind_loc(lbl, label_txt, label_ru)
	else:
		lbl.text = label_txt
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lbl.add_theme_font_size_override("font_size", 12)
	lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	top.add_child(lbl)

	var val_lbl := Label.new()
	val_lbl.text = str(int(round(def_v)))
	val_lbl.add_theme_font_override("font", RixofUI.mono_bold_font())
	val_lbl.add_theme_font_size_override("font_size", 12)
	val_lbl.add_theme_color_override("font_color", RixofUI.accent_text())
	_themed_val_lbls.append(val_lbl)
	top.add_child(val_lbl)

	var sl := HSlider.new()
	sl.min_value = min_v
	sl.max_value = max_v
	sl.step = step_v
	sl.value = def_v
	_style_slider(sl)
	box.add_child(sl)
	return {"slider": sl, "val": val_lbl, "box": box}

func select_tab(tab_idx: int) -> void:
	var target := clampi(tab_idx, 0, _pages.size() - 1)
	active_tab = target
	for i in range(_pages.size()):
		_pages[i].visible = (i == active_tab)
	for i in range(_tab_buttons.size()):
		var tb := _tab_buttons[i]
		tb.text = Loc.t(str(tb.get_meta("_tab_en", tb.text)), str(tb.get_meta("_tab_ru", tb.text)))
		var sel := (i == active_tab)
		if sel:
			RixofUI.style_button(tb, RixofUI.COL_ACCENT, RixofUI.COL_ACCENT_HOVER, 10, 4, 6, true)
			tb.add_theme_font_override("font", RixofUI.ui_bold_font())
		else:
			RixofUI.style_button(tb, Color(0, 0, 0, 0), RixofUI.card(0.96), 10, 4, 6, false)
			tb.add_theme_font_override("font", RixofUI.ui_font())
		tb.add_theme_font_size_override("font_size", 11)
	if _main_scroll != null:
		_main_scroll.scroll_vertical = 0
	_sync_interior()

func _refresh_paint_preset_buttons() -> void:
	for i in range(mini(_paint_preset_btns.size(), PAINT_PRESETS.size())):
		var pr: Dictionary = PAINT_PRESETS[i]
		var btn := _paint_preset_btns[i]
		var pcol: Color = pr["col"]
		var pstr: float = float(pr["strength"])
		var is_match := (pstr < 0.01 and _paint_strength < 0.05) or (pstr > 0.5 and _paint_strength > 0.5 and absf(pcol.r - _paint_color.r) < 0.04 and absf(pcol.g - _paint_color.g) < 0.04 and absf(pcol.b - _paint_color.b) < 0.04)
		var label := str(pr["ru"]) if Loc.is_ru() else str(pr["name"])
		btn.text = ("✓ " + label) if is_match else label
		var bg := RixofUI.card(0.98) if pstr < 0.01 else pcol.darkened(0.06)
		var hov := RixofUI.COL_ASPHALT_HOVER if pstr < 0.01 else bg.lightened(0.14)
		var dark_txt := pstr > 0.01 and bg.get_luminance() > 0.42
		RixofUI.style_button(btn, bg, hov, 10, 4, 4, dark_txt)
		btn.add_theme_font_override("font", RixofUI.ui_bold_font() if is_match else RixofUI.ui_font())

func _refresh_finish_buttons() -> void:
	for i in range(_finish_btns.size()):
		var fb := _finish_btns[i]
		var sel := (i == _paint_finish)
		if sel:
			RixofUI.style_button(fb, RixofUI.COL_ACCENT, RixofUI.COL_ACCENT_HOVER, 9, 4, 5, true)
			fb.add_theme_font_override("font", RixofUI.ui_bold_font())
		else:
			RixofUI.style_button(fb, Color(0, 0, 0, 0), RixofUI.card(0.96), 9, 4, 5, false)
			fb.add_theme_font_override("font", RixofUI.ui_font())
		fb.add_theme_font_size_override("font_size", 10)

func _sync_paint_labels() -> void:
	_paint_r_val.text = str(int(round(_paint_r_slider.value)))
	_paint_g_val.text = str(int(round(_paint_g_slider.value)))
	_paint_b_val.text = str(int(round(_paint_b_slider.value)))
	_paint_s_val.text = "%d%%" % int(round(_paint_s_slider.value))
	var active_c := _paint_color if _paint_strength > 0.01 else RixofUI.asphalt(0.96)
	_paint_preview.color = active_c
	if _paint_hex_lbl != null:
		_paint_hex_lbl.text = ("#" + _paint_color.to_html(false).to_upper()) if _paint_strength > 0.01 else Loc.t("FACTORY", "ЗАВОД")

func _emit_paint() -> void:
	paint_changed.emit([_paint_color.r, _paint_color.g, _paint_color.b, _paint_strength], _paint_finish)

func set_paint_preset(col: Color, strength: float, finish_idx: int) -> void:
	_paint_color = col
	_paint_strength = clampf(strength, 0.0, 1.0)
	_paint_finish = clampi(finish_idx, 0, 3)
	_suppress_paint_emit = true
	_paint_r_slider.value = round(col.r * 255.0)
	_paint_g_slider.value = round(col.g * 255.0)
	_paint_b_slider.value = round(col.b * 255.0)
	_paint_s_slider.value = round(_paint_strength * 100.0)
	_suppress_paint_emit = false
	_refresh_finish_buttons()
	_refresh_paint_preset_buttons()
	_sync_paint_labels()
	_emit_paint()

func _sync_tuning_labels() -> void:
	_tune_power_val.text = "%d%%" % int(round(_tune_power_sl.value))
	_tune_grip_val.text = "%d%%" % int(round(_tune_grip_sl.value))
	_tune_psi_val.text = "%d PSI" % int(round(_tune_psi_sl.value))

func _emit_tuning() -> void:
	tuning_changed.emit(
		_tune_power_sl.value / 100.0,
		_tune_grip_sl.value / 100.0,
		_tune_psi_sl.value
	)

func set_tuning_values(power_mul: float, grip_mul: float, tyre_psi: float) -> void:
	_suppress_tuning_emit = true
	_tune_power_sl.value = clampf(round(power_mul * 100.0), 50.0, 250.0)
	_tune_grip_sl.value = clampf(round(grip_mul * 100.0), 60.0, 160.0)
	_tune_psi_sl.value = clampf(round(tyre_psi), 15.0, 95.0)
	for wr in _wheel_psi_rows:
		if not bool(wr.get("punctured", false)):
			(wr["slider"] as HSlider).value = _tune_psi_sl.value
			(wr["val"] as Label).text = "%d PSI" % int(round(_tune_psi_sl.value))
	_suppress_tuning_emit = false
	_sync_tuning_labels()
	_emit_tuning()


func _refresh_wheel_psi_toggle_visual() -> void:
	if _wheel_psi_toggle == null or _wheel_psi_box == null:
		return
	var n := _last_wheel_pressures.size()
	var arrow := "▾  " if _wheel_psi_expanded else "▸  "
	_wheel_psi_toggle.text = arrow + (
		Loc.t("PER-WHEEL PRESSURE (%d wheels)", "ДАВЛЕНИЕ ПО КОЛЁСАМ (%d кол.)") % n
	)
	RixofUI.style_button(_wheel_psi_toggle, RixofUI.asphalt(0.95), RixofUI.COL_ASPHALT_HOVER, 9, 10, 5, false)
	_wheel_psi_toggle.add_theme_color_override("font_color", RixofUI.COL_ACCENT if _wheel_psi_expanded else RixofUI.COL_TEXT)
	_wheel_psi_box.visible = _wheel_psi_expanded and n > 0


static func _build_labeled_wheels(raw_wheels: Array) -> Array:
	# Groups wheels into axles by longitudinal position (`along`), front-to-back, left-to-right,
	# automatically distinguishing dual inner/outer wheels (e.g. Z-130's 6 wheels)!
	if raw_wheels.is_empty():
		return []
	var items: Array = []
	for w in raw_wheels:
		if w is Dictionary:
			items.append((w as Dictionary).duplicate())
	items.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return float(a.get("along", 0.0)) > float(b.get("along", 0.0))
	)
	var axles: Array = []
	for it in items:
		var al := float(it.get("along", 0.0))
		if axles.is_empty():
			axles.append({"along": al, "wheels": [it]})
		else:
			var last_ax: Dictionary = axles[axles.size() - 1]
			if absf(al - float(last_ax["along"])) < 0.65:
				(last_ax["wheels"] as Array).append(it)
			else:
				axles.append({"along": al, "wheels": [it]})
	var out: Array = []
	var n_ax := axles.size()
	for ai in range(n_ax):
		var ax_ws: Array = axles[ai]["wheels"]
		var ax_en := "Front" if ai == 0 else ("Rear" if ai == n_ax - 1 else "Axle %d" % (ai + 1))
		var ax_ru := "Переднее" if ai == 0 else ("Заднее" if ai == n_ax - 1 else "Ось %d" % (ai + 1))
		if ax_ws.size() == 1:
			var w0: Dictionary = ax_ws[0]
			w0["label_en"] = ax_en
			w0["label_ru"] = ax_ru
			out.append(w0)
			continue
		var lat_sum := 0.0
		for w in ax_ws:
			lat_sum += float(w.get("lateral", 0.0))
		var mid_lat := lat_sum / float(ax_ws.size())
		var lefts: Array = []
		var rights: Array = []
		for w in ax_ws:
			if float(w.get("lateral", 0.0)) < mid_lat:
				lefts.append(w)
			else:
				rights.append(w)
		# Sort lefts outer->inner (most negative lateral first), rights inner->outer (smallest positive first)
		lefts.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a.get("lateral", 0.0)) < float(b.get("lateral", 0.0)))
		rights.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a.get("lateral", 0.0)) < float(b.get("lateral", 0.0)))
		for li in range(lefts.size()):
			var wl: Dictionary = lefts[li]
			var dual_en := (" Outer" if li == 0 else " Inner") if lefts.size() == 2 else (" #%d" % (li + 1) if lefts.size() > 2 else "")
			var dual_ru := (" наруж." if li == 0 else " внутр.") if lefts.size() == 2 else (" #%d" % (li + 1) if lefts.size() > 2 else "")
			wl["label_en"] = "%s Left%s" % [ax_en, dual_en]
			wl["label_ru"] = "%s левое%s" % [ax_ru, dual_ru]
			out.append(wl)
		for ri in range(rights.size()):
			var wr: Dictionary = rights[ri]
			var dual_en := (" Inner" if ri == 0 else " Outer") if rights.size() == 2 else (" #%d" % (ri + 1) if rights.size() > 2 else "")
			var dual_ru := (" внутр." if ri == 0 else " наруж.") if rights.size() == 2 else (" #%d" % (ri + 1) if rights.size() > 2 else "")
			wr["label_en"] = "%s Right%s" % [ax_en, dual_en]
			wr["label_ru"] = "%s правое%s" % [ax_ru, dual_ru]
			out.append(wr)
	return out


func _populate_wheel_pressures(raw_wheels: Array, has_pneu: bool) -> void:
	_last_wheel_pressures = raw_wheels.duplicate(true) if has_pneu else []
	_wheel_psi_rows.clear()
	if _wheel_psi_box == null or _wheel_psi_toggle == null:
		return
	for ch in _wheel_psi_box.get_children():
		_wheel_psi_box.remove_child(ch)
		ch.queue_free()
	var show_ctrl := has_pneu and raw_wheels.size() >= 2
	_wheel_psi_toggle.visible = show_ctrl
	if not show_ctrl:
		_wheel_psi_box.visible = false
		return
	# Auto-expand for multi-wheel / dual-wheel trucks (e.g. Z-130 6 wheels!) so individual dual pressures are immediately accessible
	if raw_wheels.size() > 4:
		_wheel_psi_expanded = true
	var labeled := _build_labeled_wheels(raw_wheels)
	for lw in labeled:
		var w_idx: int = int(lw.get("index", 0))
		var is_flat: bool = bool(lw.get("punctured", false)) or bool(lw.get("shredded", false))
		var cur_psi: float = clampf(round(float(lw.get("psi", _tune_psi_sl.value))), 15.0, 95.0)
		var row := _make_slider_row(
			_wheel_psi_box,
			str(lw.get("label_en", "Wheel %d" % (w_idx + 1))),
			15.0, 95.0, 1.0, cur_psi,
			str(lw.get("label_ru", "Колесо %d" % (w_idx + 1)))
		)
		var sl: HSlider = row["slider"]
		var vl: Label = row["val"]
		sl.name = "WheelPsiSlider_%d" % w_idx
		if is_flat:
			sl.editable = false
			vl.text = Loc.t("FLAT", "ПРОКОЛ")
			vl.add_theme_color_override("font_color", RixofUI.COL_RED)
		else:
			vl.text = "%d PSI" % int(round(cur_psi))
		sl.value_changed.connect(func(v: float):
			if _suppress_tuning_emit or is_flat:
				return
			vl.text = "%d PSI" % int(round(v))
			wheel_tyre_pressure_changed.emit(w_idx, v)
			# Sync master PSI display to average of intact wheels without overwriting individual sliders
			var sum := 0.0; var cnt := 0
			for wr in _wheel_psi_rows:
				if not bool(wr.get("punctured", false)):
					sum += (wr["slider"] as HSlider).value
					cnt += 1
			if cnt > 0:
				_suppress_tuning_emit = true
				_tune_psi_sl.value = clampf(round(sum / float(cnt)), 15.0, 95.0)
				_tune_psi_val.text = "%d PSI" % int(round(_tune_psi_sl.value))
				_suppress_tuning_emit = false
		)
		_wheel_psi_rows.append({"wheel_idx": w_idx, "slider": sl, "val": vl, "punctured": is_flat})
	_refresh_wheel_psi_toggle_visual()

static func _humanize_part_name(raw_name: String) -> Dictionary:
	# Returns {"base": String, "sub": String} — clean human Russian/English name without ugly vehicle mesh IDs!
	var s := raw_name.trim_prefix("Flex_")
	var sub_tag := ""
	var dbl := s.find("__")
	if dbl != -1:
		var mat_low := s.substr(dbl + 2).to_lower().strip_edges()
		s = s.substr(0, dbl)
		if mat_low.find("glass") != -1 or mat_low.find("window") != -1:
			sub_tag = Loc.t("glass", "стекло")
		elif mat_low.find("chrome") != -1:
			sub_tag = Loc.t("chrome", "хром")
		elif mat_low.find("trim") != -1 or mat_low.find("plastic") != -1:
			sub_tag = Loc.t("trim", "отделка")
		elif mat_low.find("grill") != -1:
			sub_tag = Loc.t("grille", "решётка")
		elif mat_low.find("light") != -1 or mat_low.find("lamp") != -1 or mat_low.find("lens") != -1:
			sub_tag = Loc.t("optics", "оптика")
		elif mat_low.find("interior") != -1 or mat_low.find("inner") != -1:
			sub_tag = Loc.t("interior", "внутри")
		elif mat_low.find("badge") != -1 or mat_low.find("logo") != -1 or mat_low.find("emblem") != -1:
			sub_tag = Loc.t("badge", "шильдик")
		elif mat_low.find("mirror") != -1:
			sub_tag = Loc.t("mirror", "зеркало")

	var tokens := PackedStringArray()
	for tok in s.replace("-", "_").split("_", false):
		var t := tok.to_lower().strip_edges()
		if not t.is_empty():
			tokens.append(t)
	var low := " " + " ".join(tokens) + " "
	var ru := Loc.is_ru()

	var is_left := tokens.has("left") or tokens.has("l") or tokens.has("fl") or tokens.has("rl") or low.find(" l ") != -1
	var is_right := tokens.has("right") or tokens.has("r") or tokens.has("fr") or tokens.has("rr") or low.find(" r ") != -1
	var is_front := tokens.has("front") or tokens.has("f") or tokens.has("fl") or tokens.has("fr") or low.find("fbumper") != -1 or low.find("frontbumper") != -1
	var is_rear := tokens.has("rear") or tokens.has("back") or tokens.has("rl") or tokens.has("rr") or low.find("rbumper") != -1 or low.find("rearbumper") != -1

	var side_str := ""
	if is_left and not is_right:
		side_str = "левая" if ru else "Left"
	elif is_right and not is_left:
		side_str = "правая" if ru else "Right"
	var side_m := "левый" if (is_left and not is_right) else ("правый" if (is_right and not is_left) else "")
	var side_n := "левое" if (is_left and not is_right) else ("правое" if (is_right and not is_left) else "")

	var base := ""
	if low.find("mirror") != -1 or sub_tag == Loc.t("mirror", "зеркало"):
		base = (("Зеркало (%s)" % side_n) if not side_n.is_empty() else "Зеркало") if ru else (("%s Mirror" % side_str).strip_edges())
		sub_tag = ""
	elif low.find("hood") != -1 or low.find("bonnet") != -1:
		base = "Капот" if ru else "Hood"
	elif low.find("bumper") != -1:
		if is_front and not is_rear:
			base = "Передний бампер" if ru else "Front Bumper"
		elif is_rear:
			base = "Задний бампер" if ru else "Rear Bumper"
		else:
			base = "Бампер" if ru else "Bumper"
	elif low.find("trunk") != -1 or low.find("tailgate") != -1 or low.find("boot") != -1 or low.find("hatch") != -1:
		base = "Крышка багажника" if ru else "Trunk / Tailgate"
	elif low.find("door") != -1:
		if ru:
			var pos_d := ("Передняя " if is_front else ("Задняя " if is_rear else ""))
			base = (pos_d + (side_str + " " if not side_str.is_empty() else "") + "дверь").strip_edges()
			base = base[0].to_upper() + base.substr(1)
		else:
			base = ("%s %s Door" % ["Front" if is_front else ("Rear" if is_rear else ""), side_str]).strip_edges().replace("  ", " ")
	elif low.find("fender") != -1 or low.find("wing") != -1:
		if ru:
			var pos_f := ("Переднее " if is_front else ("Заднее " if is_rear else ""))
			base = (pos_f + (side_n + " " if not side_n.is_empty() else "") + "крыло").strip_edges()
			base = base[0].to_upper() + base.substr(1)
		else:
			base = ("%s %s Fender" % ["Front" if is_front else ("Rear" if is_rear else ""), side_str]).strip_edges().replace("  ", " ")
	elif low.find("spoiler") != -1 or low.find("lip") != -1:
		base = "Спойлер" if ru else "Spoiler"
	elif low.find("grille") != -1 or low.find("grill") != -1:
		base = "Решётка радиатора" if ru else "Grille"
	elif low.find("headlight") != -1 or low.find("taillight") != -1 or low.find("light") != -1 or low.find("lamp") != -1:
		if low.find("tail") != -1 or is_rear:
			base = "Задние фонари" if ru else "Taillights"
		else:
			base = "Передние фары" if ru else "Headlights"
	elif low.find("windshield") != -1 or low.find("glass") != -1 or low.find("window") != -1:
		base = "Остекление" if ru else "Glass / Windows"
	elif low.find("exhaust") != -1 or low.find("muffler") != -1:
		base = "Выхлопная система" if ru else "Exhaust"
	elif low.find("engine") != -1 or low.find("motor") != -1 or low.find("radiator") != -1:
		base = "Двигатель / подкапотка" if ru else "Engine Bay"
	elif low.find("interior") != -1 or low.find("dash") != -1 or low.find("seat") != -1 or low.find("steer") != -1:
		if low.find("steer") != -1:
			base = "Рулевое колесо" if ru else "Steering Wheel"
		elif low.find("seat") != -1:
			base = "Сиденья" if ru else "Seats"
		else:
			base = "Салон" if ru else "Interior"
	elif low.find("skirt") != -1 or low.find("sill") != -1:
		base = (("Порог (%s)" % side_m) if not side_m.is_empty() else "Пороги") if ru else (("%s Side Skirt" % side_str).strip_edges())
	elif low.find("body") != -1 or low.find("chassis") != -1 or low.find("frame") != -1 or low.find("shell") != -1:
		base = "Кузов (основа)" if ru else "Body Shell"
	elif low.find("roof") != -1:
		base = "Крыша" if ru else "Roof"
	elif low.find("plate") != -1:
		base = "Рамка номера" if ru else "Plate Frame"
	else:
		# Strip leading brand/model noise tokens when falling back
		var clean_toks: Array[String] = []
		for t in tokens:
			if t in ["kurogane", "e36", "s13", "s14", "s15", "r32", "r33", "r34", "bmw", "nissan", "toyota", "lada", "vaz", "gaz", "kamaz", "uaz", "primary", "main", "mesh"]:
				continue
			clean_toks.append(t)
		var fallback := " ".join(clean_toks) if not clean_toks.is_empty() else " ".join(tokens)
		base = fallback.capitalize() if not fallback.is_empty() else raw_name

	return {"base": base, "sub": sub_tag}

static func _prettify_part_name(raw_name: String) -> String:
	var h := _humanize_part_name(raw_name)
	return ("%s · %s" % [h["base"], h["sub"]]) if not str(h["sub"]).is_empty() else str(h["base"])

func _update_parts_counter() -> void:
	if _parts_count_lbl == null:
		return
	var total := _all_parts.size()
	var installed := maxi(0, total - _hidden_parts.size())
	_parts_count_lbl.text = "%d / %d" % [installed, total]

func filter_parts(query: String) -> int:
	var q := query.strip_edges().to_lower()
	var shown := 0
	for entry in _part_row_entries:
		var row: Control = entry["row"]
		if not is_instance_valid(row):
			continue
		var hay: String = entry["haystack"]
		var matched := q.is_empty() or (hay.find(q) != -1)
		row.visible = matched
		if matched:
			shown += 1
	if _parts_empty_search_lbl != null:
		_parts_empty_search_lbl.text = Loc.rf("Детали не найдены") if Loc.is_ru() else "No matching parts."
		_parts_empty_search_lbl.visible = (not q.is_empty()) and (shown == 0) and (not _part_row_entries.is_empty())
	return shown

func toggle_part_by_name(part_name: String) -> void:
	if _hidden_parts.has(part_name):
		_hidden_parts.erase(part_name)
	else:
		_hidden_parts[part_name] = true
	_refresh_part_row_style(part_name)
	_update_parts_counter()
	parts_changed.emit(_hidden_parts.keys())

func restore_all_parts() -> void:
	_hidden_parts.clear()
	for pn in _all_parts:
		_refresh_part_row_style(pn)
	_update_parts_counter()
	parts_changed.emit([])

func _strip_removable_panels() -> void:
	for pn in _all_parts:
		var low := pn.to_lower()
		if low.find("hood") != -1 or low.find("bonnet") != -1 or low.find("bumper") != -1 or low.find("trunk") != -1 or low.find("tailgate") != -1 or low.find("door") != -1 or low.find("spoiler") != -1 or low.find("fender") != -1:
			_hidden_parts[pn] = true
			_refresh_part_row_style(pn)
	_update_parts_counter()
	parts_changed.emit(_hidden_parts.keys())

func _refresh_part_row_style(part_name: String) -> void:
	if not _part_rows.has(part_name):
		return
	var btn: Button = _part_rows[part_name]
	var removed := _hidden_parts.has(part_name)
	btn.text = Loc.t("OFF", "СНЯТО") if removed else Loc.t("ON", "ЕСТЬ")
	btn.add_theme_font_override("font", RixofUI.ui_bold_font())
	btn.add_theme_font_size_override("font_size", 11)
	if removed:
		RixofUI.style_button(btn, Color(RixofUI.COL_RED.r, RixofUI.COL_RED.g, RixofUI.COL_RED.b, 0.16), Color(RixofUI.COL_RED.r, RixofUI.COL_RED.g, RixofUI.COL_RED.b, 0.28), 9, 10, 4, false)
		btn.add_theme_color_override("font_color", Color(1.0, 0.48, 0.46, 1.0))
		btn.add_theme_color_override("font_hover_color", Color(1.0, 0.58, 0.56, 1.0))
	else:
		RixofUI.style_button(btn, Color(0.13, 0.77, 0.37, 0.16), Color(0.13, 0.77, 0.37, 0.28), 9, 10, 4, false)
		btn.add_theme_color_override("font_color", Color(0.29, 0.87, 0.50, 1.0))
		btn.add_theme_color_override("font_hover_color", Color(0.42, 0.94, 0.62, 1.0))

func refresh_theme() -> void:
	add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.96), 20, 16, 16, 16, 14))
	if _eyebrow_lbl != null:
		_eyebrow_lbl.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
	if _title_lbl != null:
		_title_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	if _subtitle_lbl != null:
		_subtitle_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	if _close_btn != null:
		RixofUI.style_button(_close_btn, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 12, 8, 6, false)
	if _tabs_capsule != null:
		_tabs_capsule.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.96), 14, 4, 4, 4, 4))
	if _save_btn != null:
		RixofUI.style_accent_button(_save_btn, 12, 16, 10)
	for c in _themed_cards:
		if is_instance_valid(c):
			c.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.98), 14, 12, 12, 10, 10))
	for ac in _themed_asphalt_cards:
		if is_instance_valid(ac):
			ac.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.96), 12, 10, 10, 8, 8))
	for sl in _themed_sliders:
		if is_instance_valid(sl):
			RixofUI.style_slider(sl)
	for vl in _themed_val_lbls:
		if is_instance_valid(vl):
			vl.add_theme_color_override("font_color", RixofUI.accent_text())
	for sb in _themed_secondary_btns:
		if is_instance_valid(sb):
			RixofUI.style_button(sb, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 12, 8, false)
	if _strip_btn != null:
		RixofUI.style_button(_strip_btn, RixofUI.card(0.98), Color(RixofUI.COL_RED.r, RixofUI.COL_RED.g, RixofUI.COL_RED.b, 0.24), 10, 10, 6, false)
		_strip_btn.add_theme_color_override("font_color", Color(1.0, 0.46, 0.43, 1.0))
		_strip_btn.add_theme_color_override("font_hover_color", Color(1.0, 0.56, 0.54, 1.0))
	if _garage_btn != null:
		RixofUI.attach_chevron(_garage_btn, RixofUI.COL_ACCENT, false)
	if _parts_search != null:
		RixofUI.style_input(_parts_search)
	if _parts_count_lbl != null:
		_parts_count_lbl.add_theme_color_override("font_color", RixofUI.accent_text())
	if _paint_hex_lbl != null:
		_paint_hex_lbl.add_theme_color_override("font_color", RixofUI.accent_text())
	_refresh_paint_preset_buttons()
	_refresh_finish_buttons()
	select_tab(active_tab)
	for entry in _part_row_entries:
		var r: Control = entry["row"]
		if is_instance_valid(r):
			r.queue_redraw()
	for pn in _all_parts:
		_refresh_part_row_style(pn)
	if not _part_slots.is_empty():
		_rebuild_styling()
	if not _last_tyres_info.is_empty():
		refresh_tyres(_last_tyres_info)
	if not _last_dt_info.is_empty():
		refresh_drivetrain(_last_dt_info)
	if suspension != null:
		suspension.refresh_theme()
	if plates != null:
		plates.refresh_theme()
	if _dash_screen_section != null:
		_refresh_dash_screen_buttons()
	RixofUI.refresh_section_headers(self)

## The remove / install list with clean humanized names & duplicate disambiguation.
func _populate_parts(raw_parts: Array, custom: Dictionary) -> void:
	for ch in _parts_vbox.get_children():
		_parts_vbox.remove_child(ch)
		ch.queue_free()
	_part_rows.clear()
	_part_row_entries.clear()
	_all_parts.clear()
	_hidden_parts.clear()
	for hp in custom.get("hidden_parts", []):
		_hidden_parts[str(hp)] = true
	if _parts_search != null:
		_parts_search.placeholder_text = Loc.rf("Поиск детали...") if Loc.is_ru() else "Search parts..."
		_parts_search.text = ""
	if _parts_empty_search_lbl != null:
		_parts_empty_search_lbl.visible = false

	if raw_parts.is_empty():
		if _parts_search != null:
			_parts_search.visible = false
		var empty_lbl := _note(Loc.t("This vehicle has no separate FlexBody panels.", "У этой машины нет отдельных съёмных панелей кузова."))
		_parts_vbox.add_child(empty_lbl)
	else:
		if _parts_search != null:
			_parts_search.visible = true
		# First pass: compute clean labels & count duplicates so identical sub-meshes get crisp numbering
		var labels: Array[String] = []
		var counts: Dictionary = {}
		for pn_v in raw_parts:
			var pretty := _prettify_part_name(str(pn_v))
			labels.append(pretty)
			counts[pretty] = int(counts.get(pretty, 0)) + 1
		var seen: Dictionary = {}
		for idx in range(raw_parts.size()):
			var pn := str(raw_parts[idx])
			_all_parts.append(pn)
			var pretty := labels[idx]
			var display_name := pretty
			if int(counts.get(pretty, 0)) > 1:
				var n: int = int(seen.get(pretty, 0)) + 1
				seen[pretty] = n
				display_name = "%s #%d" % [pretty, n]

			var row := HBoxContainer.new()
			row.custom_minimum_size = Vector2(0, 42)
			row.add_theme_constant_override("separation", 8)
			RixofUI.style_inline_card(row, 10)
			_parts_vbox.add_child(row)

			var pl := Control.new()
			pl.custom_minimum_size = Vector2(10, 1)
			pl.mouse_filter = Control.MOUSE_FILTER_IGNORE
			row.add_child(pl)

			var plbl := Label.new()
			plbl.text = display_name
			plbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			plbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			plbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			plbl.add_theme_font_size_override("font_size", 12)
			plbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
			row.add_child(plbl)

			var tbtn := Button.new()
			tbtn.focus_mode = Control.FOCUS_NONE
			tbtn.custom_minimum_size = Vector2(72, 30)
			tbtn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			var cap_pn := pn
			tbtn.pressed.connect(func(): toggle_part_by_name(cap_pn))
			row.add_child(tbtn)

			var pr := Control.new()
			pr.custom_minimum_size = Vector2(8, 1)
			pr.mouse_filter = Control.MOUSE_FILTER_IGNORE
			row.add_child(pr)

			_part_rows[pn] = tbtn
			_part_row_entries.append({
				"row": row,
				"part_name": pn,
				"haystack": (pn + " " + display_name + " " + pn.replace("_", " ").replace("-", " ")).to_lower(),
			})
			_refresh_part_row_style(pn)
	_update_parts_counter()

func open_for_vehicle(info: Dictionary) -> void:
	var vp := get_viewport_rect().size
	if vp.x > 100.0:
		offset_right = minf(392.0, maxf(310.0, vp.x * 0.42))

	_subtitle_lbl.text = str(info.get("vehicle_name", "Vehicle"))
	_supports_paint = bool(info.get("supports_paint", false))
	_paint_mode = str(info.get("paint_mode", "material" if _supports_paint else "none"))
	if _tab_buttons.size() > 1:
		_tab_buttons[1].visible = true
	_rebuild_skins(info.get("skins", []), str(info.get("active_skin", "")), str(info.get("skin_dir", "")))
	_refresh_paint_mode(str(info.get("paint_reason", "")))

	# 1. Populate Configs
	for ch in _configs_vbox.get_children():
		_configs_vbox.remove_child(ch)
		ch.queue_free()
	var configs: Array = info.get("configs", [])
	var active_cfg := int(info.get("active_config_idx", 0))
	if _configs_hint != null:
		_configs_hint.visible = configs.size() > 1
	for ci in range(configs.size()):
		var cfg: Dictionary = configs[ci]
		var btn := Button.new()
		btn.focus_mode = Control.FOCUS_NONE
		btn.custom_minimum_size = Vector2(0, 44)
		btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		btn.clip_text = true
		btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		btn.add_theme_font_size_override("font_size", 13)
		var lbl_txt := str(cfg.get("label", "Config %d" % (ci + 1)))
		btn.text = ("✓  " + lbl_txt) if ci == active_cfg else lbl_txt
		if ci == active_cfg:
			RixofUI.style_accent_button(btn, 12, 14, 8)
		else:
			RixofUI.style_button(btn, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 12, 14, 8, false)
		var cap_ci := ci
		btn.pressed.connect(func(): config_selected.emit(cap_ci))
		_configs_vbox.add_child(btn)

	# 2. Populate Paint
	var custom: Dictionary = info.get("custom", {})
	var p_arr: Array = custom.get("paint", [1.0, 1.0, 1.0, 0.0])
	if p_arr.size() >= 4:
		_paint_color = Color(float(p_arr[0]), float(p_arr[1]), float(p_arr[2]))
		_paint_strength = clampf(float(p_arr[3]), 0.0, 1.0)
	else:
		_paint_color = Color.WHITE
		_paint_strength = 0.0
	_paint_finish = clampi(int(custom.get("finish", 0)), 0, 3)
	_suppress_paint_emit = true
	_paint_r_slider.value = round(_paint_color.r * 255.0)
	_paint_g_slider.value = round(_paint_color.g * 255.0)
	_paint_b_slider.value = round(_paint_color.b * 255.0)
	_paint_s_slider.value = round(_paint_strength * 100.0)
	_suppress_paint_emit = false
	_refresh_finish_buttons()
	_refresh_paint_preset_buttons()
	_sync_paint_labels()

	_show_part_slots(info.get("part_slots", []), custom)
	plates.show_vehicle(info.get("plates", {}), str(info.get("nickname", "")), bool(info.get("plates_has_front", true)), bool(info.get("plates_moto", false)))
	select_tab(active_tab)
	_populate_parts(info.get("parts", []), custom)

	# 4. Populate Tuning & Drivetrain
	var tune: Dictionary = info.get("tuning", {})
	var has_eng := bool(tune.get("has_engine", true))
	var is_ev := bool(tune.get("is_electric", false))
	var has_pneu := bool(tune.get("has_pneumatic_tyres", true))
	_ev_is_bike = bool(tune.get("is_bike", false))
	if _tune_power_row != null:
		_tune_power_row.visible = has_eng
	if _tune_psi_row != null:
		_tune_psi_row.visible = has_pneu
	if _ev_unlock_box != null:
		_ev_unlock_box.visible = is_ev
	if _handling_rows.has("final"):
		var fbox: Control = _handling_rows["final"].get("box", null)
		if fbox != null:
			fbox.visible = has_eng and not is_ev
	_show_handling(tune.get("handling", {}))
	suspension.show_vehicle(tune.get("suspension", {}))
	_suppress_tuning_emit = true
	_tune_power_sl.value = clampf(round(float(tune.get("power_mul", 1.0)) * 100.0), 50.0, 250.0)
	_tune_grip_sl.value = clampf(round(float(tune.get("grip_mul", 1.0)) * 100.0), 60.0, 160.0)
	_tune_psi_sl.value = clampf(round(float(tune.get("tyre_psi", 50.0))), 15.0, 95.0)
	_populate_wheel_pressures(tune.get("wheel_pressures", []), has_pneu)
	_suppress_tuning_emit = false
	_sync_tuning_labels()

	refresh_tyres(info.get("tyres", {}) if has_pneu else {})
	refresh_drivetrain(info.get("drivetrain", {}))
	Loc.apply_tree(self)
	select_tab(active_tab)
	visible = true

## TYRES: standard / winter / studded for wheeled vehicles; tracked and wheel-less machines only get a note.
func refresh_tyres(info: Dictionary) -> void:
	_last_tyres_info = info.duplicate(true)
	for ch in _tyres_box.get_children():
		_tyres_box.remove_child(ch)
		ch.queue_free()
	if info.is_empty():
		return
	_tyres_box.add_child(RixofUI.make_section_header(Loc.t("TYRE COMPOUND", "ТИП РЕЗИНЫ"), 4))
	var card := PanelContainer.new()
	card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.98), 14, 12, 12, 10, 10))
	_tyres_box.add_child(card)
	var cvb := VBoxContainer.new()
	cvb.add_theme_constant_override("separation", 8)
	card.add_child(cvb)

	var gear := int(info.get("gear", 1))
	if gear != 1:
		cvb.add_child(_note(Loc.t("Tracks: grip set by the tracks themselves", "Гусеницы: сцепление задают сами гусеницы") if gear == 2 \
			else Loc.t("No wheels: tyres do not apply", "Нет колёс: шины не применяются")))
		return

	var seg_wrap := PanelContainer.new()
	seg_wrap.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.96), 11, 3, 3, 3, 3))
	cvb.add_child(seg_wrap)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	seg_wrap.add_child(row)

	var kind := int(info.get("kind", 0))
	var names := [Loc.t("STANDARD", "ОБЫЧНЫЕ"), Loc.t("WINTER", "ЗИМНИЕ"), Loc.t("STUDDED", "ШИПЫ")]
	for k in 3:
		var b := Button.new()
		b.name = "BtnTyre%d" % k
		b.text = names[k]
		b.focus_mode = Control.FOCUS_NONE
		b.clip_text = true
		b.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.custom_minimum_size = Vector2(0, 34)
		b.add_theme_font_size_override("font_size", 11)
		if k == kind:
			RixofUI.style_accent_button(b, 9, 6, 5)
		else:
			RixofUI.style_button(b, Color(0, 0, 0, 0), RixofUI.card(0.96), 9, 6, 5, false)
		var cap := k
		b.pressed.connect(func():
			tyre_kind_selected.emit(cap)
			refresh_tyres({"kind": cap, "gear": 1})
		)
		row.add_child(b)
	cvb.add_child(_note([Loc.t("Summer / all-round: best on dry roads", "Летние / всесезонные: лучше всего на сухом"),
		Loc.t("Winter: +25-35% grip on snow and ice", "Зимние: +25–35% сцепления на снегу и льду"),
		Loc.t("Studded: ice grip x2.3, a little less on dry tarmac", "Шипы: на льду ×2.3, на сухом асфальте чуть хуже")][kind]))


func _style_dt_button(b: Button, active: bool) -> void:
	b.focus_mode = Control.FOCUS_NONE
	b.clip_text = true
	b.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.custom_minimum_size = Vector2(0, 36)
	b.add_theme_font_size_override("font_size", 11)
	if active and not b.disabled:
		RixofUI.style_button(b, Color(RixofUI.COL_ACCENT.r, RixofUI.COL_ACCENT.g, RixofUI.COL_ACCENT.b, 0.22), Color(RixofUI.COL_ACCENT.r, RixofUI.COL_ACCENT.g, RixofUI.COL_ACCENT.b, 0.34), 10, 8, 6, false)
		b.add_theme_font_override("font", RixofUI.ui_bold_font())
		b.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
		b.add_theme_color_override("font_hover_color", RixofUI.COL_ACCENT)
	else:
		RixofUI.style_button(b, RixofUI.asphalt(0.96), RixofUI.COL_ASPHALT_HOVER, 10, 8, 6, false)

func refresh_drivetrain(dt: Dictionary) -> void:
	_last_dt_info = dt.duplicate(true)
	for ch in _drivetrain_box.get_children():
		_drivetrain_box.remove_child(ch)
		ch.queue_free()
	if dt.is_empty():
		return
	_drivetrain_box.add_child(RixofUI.make_section_header(Loc.t("DRIVETRAIN & ASSISTS", "ПРИВОД И ПОМОЩНИКИ"), 4))
	var card := PanelContainer.new()
	card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.98), 14, 10, 10, 10, 10))
	_drivetrain_box.add_child(card)

	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 6)
	card.add_child(grid)

	if bool(dt.get("transfer_case", false)):
		var is_4wd := bool(dt.get("four_wd", false))
		var b_dm := Button.new()
		b_dm.text = "DRIVE: %s" % ("4WD" if is_4wd else "2WD")
		b_dm.disabled = not bool(dt.get("switch_drive", false))
		_style_dt_button(b_dm, is_4wd)
		b_dm.pressed.connect(func(): drivetrain_action.emit("drive_mode"))
		grid.add_child(b_dm)
		if bool(dt.get("has_low_range", false)):
			var is_low := not is_equal_approx(float(dt.get("ratio", 1.0)), 1.0)
			var b_rg := Button.new()
			b_rg.text = Loc.t("RANGE: LOW ×%s", "РЯД: ПОН ×%s") % str(snappedf(float(dt.ratio), 0.01)) if is_low else Loc.t("RANGE: HIGH", "РЯД: ВЫС")
			b_rg.disabled = not bool(dt.get("switch_range", false))
			_style_dt_button(b_rg, is_low)
			b_rg.pressed.connect(func(): drivetrain_action.emit("drive_range"))
			grid.add_child(b_rg)

	var wmodes: PackedStringArray = dt.get("wheel_modes", PackedStringArray())
	if not wmodes.is_empty():
		var w0 := str(wmodes[0]).to_upper()
		var b_wd := Button.new()
		b_wd.text = "WHEEL DIFF: %s" % w0
		b_wd.disabled = not bool(dt.get("switch_wheels", false))
		_style_dt_button(b_wd, w0 != "OPEN")
		b_wd.pressed.connect(func(): drivetrain_action.emit("drive_wheels"))
		grid.add_child(b_wd)

	var amodes: PackedStringArray = dt.get("axle_modes", PackedStringArray())
	if not amodes.is_empty():
		var a0 := str(amodes[0]).to_upper()
		var b_ad := Button.new()
		b_ad.text = "CENTER DIFF: %s" % a0
		b_ad.disabled = not bool(dt.get("switch_axles", false))
		_style_dt_button(b_ad, a0 != "OPEN")
		b_ad.pressed.connect(func(): drivetrain_action.emit("drive_axles"))
		grid.add_child(b_ad)

	for aid in ["tc", "abs"]:
		var on := bool(dt.get(aid, false))
		var b := Button.new()
		b.name = "BtnAid_" + aid
		b.text = "%s: %s" % [aid.to_upper(), Loc.t("ON", "ВКЛ") if on else Loc.t("OFF", "ВЫКЛ")]
		b.disabled = not bool(dt.get("switch_" + aid, false))
		_style_dt_button(b, on)
		b.pressed.connect(func(): drivetrain_action.emit("drive_" + aid))
		grid.add_child(b)
	Loc.apply_tree(_drivetrain_box)


func _refresh_paint_mode(reason: String) -> void:
	var ru := Loc.is_ru()
	_paint_controls.visible = _paint_mode != "none"
	match _paint_mode:
		"mask":
			_paint_note.text = ("Авто-покраска: у мода нет отдельного материала кузова, поэтому перекрашиваются участки цвета кузова (фары, стёкла, хром и наклейки другого цвета не меняются)."
				if ru else "Auto paint: this mod has no separate body paint material, so texels matching the body colour are recoloured (lights, glass, chrome and differently coloured decals keep their colour).")
			_paint_note.visible = true
		"none":
			var why := ""
			if reason == "no_body_material":
				why = ("Не удалось определить материал кузова (текстура не найдена или кузов сделан из стекла / хрома / освещения)."
					if ru else "The body material could not be identified (no texture, or the body only uses glass / chrome / light materials).")
			_paint_note.text = ("Покраска недоступна для этой машины. " if ru else "Painting is not available for this vehicle. ") + why + \
				((" Используйте скины выше, если они есть." if ru else " Use the skins above if the mod ships any.") if not _skin_buttons.is_empty() else "")
			_paint_note.visible = true
		_:
			_paint_note.visible = false
	if _paint_note_card != null:
		_paint_note_card.visible = _paint_note.visible

func _rebuild_skins(skins: Array, active: String, skin_dir: String) -> void:
	for ch in _skins_box.get_children():
		_skins_box.remove_child(ch)
		ch.queue_free()
	_skin_buttons.clear()
	_skins_box.visible = not skins.is_empty()
	if skins.is_empty():
		return
	var ru := Loc.is_ru()
	_skins_box.add_child(RixofUI.make_section_header("СКИНЫ И ЛИВРЕИ" if ru else "SKINS & LIVERIES", 2))
	var entries: Array = [{"name": "", "label": "Заводской" if ru else "Factory", "preview": "", "description": ""}]
	for sk in skins:
		if sk is Dictionary:
			entries.append({"name": str(sk.get("name", "")), "label": str(sk.get("name", "")), "preview": str(sk.get("preview", "")), "description": str(sk.get("description", ""))})
	for e in entries:
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 8)
		_skins_box.add_child(row)
		var prev_rel := str(e["preview"])
		if not prev_rel.is_empty() and not skin_dir.is_empty():
			var img := Image.load_from_file(skin_dir.path_join(prev_rel)) if FileAccess.file_exists(skin_dir.path_join(prev_rel)) else null
			if img != null:
				var clip := PanelContainer.new()
				clip.clip_children = CanvasItem.CLIP_CHILDREN_AND_DRAW
				clip.custom_minimum_size = Vector2(60, 40)
				clip.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_GRAPHITE, 8, 0, 0, 0, 0))
				var tr := TextureRect.new()
				tr.set_anchors_preset(Control.PRESET_FULL_RECT)
				tr.texture = ImageTexture.create_from_image(img)
				tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
				tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
				tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
				clip.add_child(tr)
				row.add_child(clip)
		var b := Button.new()
		b.focus_mode = Control.FOCUS_NONE
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.custom_minimum_size = Vector2(0, 40)
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.clip_text = true
		b.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		b.add_theme_font_size_override("font_size", 12)
		b.tooltip_text = str(e["description"])
		var nm := str(e["name"])
		var is_act := nm.to_lower() == active.to_lower()
		b.text = ("✓  " if is_act else "") + str(e["label"])
		if is_act:
			RixofUI.style_accent_button(b, 10, 12, 6)
		else:
			RixofUI.style_button(b, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 12, 6, false)
		b.pressed.connect(func(): skin_selected.emit(nm))
		row.add_child(b)
		_skin_buttons[nm.to_lower()] = b
