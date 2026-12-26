extends PanelContainer
class_name ConfiguratorUI

# BeamNG.drive-style Vehicle Configurator Drawer (Mobile-first + PC-friendly)
# Live 3D vehicle stays visible & rotatable on the right while editing:
#   0: CONFIGS (trim / variant hot-swap)
#   1: PAINT   (presets + custom RGB + strength + Gloss/Metallic/Matte/Chrome)
#   2: PARTS   (install / remove individual FlexBody parts + Strip / Restore All)
#   3: TUNING  (Engine Power, Tire Grip, Tyre PSI, Handling, Drivetrain)
#   7: NUMBER PLATES
#   4: INTERIOR (dash display, placed from the driver's seat)
#   5: STYLING  (exchangeable parts of the .truck: bumpers, hoods, wheels, liveries)
#   6: SUSPENSION (SuspensionPage.gd)

signal config_selected(config_idx: int)
signal skin_selected(skin_name: String)
signal open_garage_requested()
signal paint_changed(rgba: Array, finish_idx: int)
signal parts_changed(hidden_parts: Array)
signal fitted_parts_changed(fitted: Dictionary)
signal rim_color_changed(rgba: Array)
signal tuning_changed(power_mul: float, grip_mul: float, tyre_psi: float)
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

const PAINT_PRESETS := [
	{"name": "Factory",   "col": Color(1.00, 1.00, 1.00), "strength": 0.0},
	{"name": "Rosso",     "col": Color(0.86, 0.12, 0.14), "strength": 1.0},
	{"name": "Cobalt",    "col": Color(0.11, 0.36, 0.88), "strength": 1.0},
	{"name": "Emerald",   "col": Color(0.10, 0.54, 0.30), "strength": 1.0},
	{"name": "Pearl",     "col": Color(0.95, 0.96, 0.98), "strength": 1.0},
	{"name": "Obsidian",  "col": Color(0.10, 0.11, 0.13), "strength": 1.0},
	{"name": "Graphite",  "col": Color(0.36, 0.40, 0.46), "strength": 1.0},
	{"name": "Sunburst",  "col": Color(0.96, 0.78, 0.10), "strength": 1.0},
	{"name": "Tangerine", "col": Color(0.96, 0.42, 0.10), "strength": 1.0},
	{"name": "Amethyst",  "col": Color(0.48, 0.18, 0.76), "strength": 1.0},
	{"name": "Bronze",    "col": Color(0.56, 0.38, 0.22), "strength": 1.0},
	{"name": "Mint",      "col": Color(0.14, 0.76, 0.68), "strength": 1.0},
]

const FINISH_NAMES := ["GLOSS", "METALLIC", "MATTE", "CHROME"]

var active_tab: int = 0
var _supports_paint: bool = true
var _title_lbl: Label
var _subtitle_lbl: Label
var _tab_buttons: Array[Button] = []
var _wide_tabs: HBoxContainer
var plates := PlatesPage.new()
var _pages: Array[Control] = []

# Tab 0: Configs
var _configs_vbox: VBoxContainer

# Tab 1: Paint
var _paint_preview: ColorRect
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
var _paint_note: Label
var _paint_controls: VBoxContainer
var _skin_buttons: Dictionary = {} # lower-case skin name ("" = factory) -> Button

# Tab 2: Parts
var _parts_search: LineEdit
var _parts_vbox: VBoxContainer
var _parts_empty_search_lbl: Label
var _part_rows: Dictionary = {} # part_name -> Button
var _part_row_entries: Array[Dictionary] = [] # [{row, part_name, haystack}]
var _all_parts: Array[String] = []
var _hidden_parts: Dictionary = {} # part_name -> true

# Tab 3: Tuning
# Label, minimum, maximum, stock percentage. Shared with the garage importer.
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
	return values


func _show_handling(raw: Variant) -> void:
	var values := clean_handling(raw)
	for key in _handling_rows:
		var row: Dictionary = _handling_rows[key]
		row.slider.set_value_no_signal(roundi(values[key] * 100.0))
		_label_handling(key)


func _label_handling(key: String) -> void:
	var row: Dictionary = _handling_rows[key]
	var pct := roundi(row.slider.value)
	row.val.text = "%d / %d" % [pct, 100 - pct] if key == "brake_front" else "%d%%" % pct


func _change_handling(pct: float, key: String) -> void:
	_label_handling(key)
	handling_changed.emit({key: pct / 100.0})


var _tune_power_sl: HSlider
var _tune_grip_sl: HSlider
var _tune_psi_sl: HSlider
var _tune_power_val: Label
var _tune_grip_val: Label
var suspension := SuspensionPage.new()
var _tune_psi_val: Label
var _drivetrain_box: VBoxContainer
var _tyres_box: VBoxContainer
var _suppress_tuning_emit: bool = false

func _make_box(bg: Color, radius: int = 12, pad_x: int = 12, pad_y: int = 8) -> StyleBoxFlat:
	var r := 12 if (radius > 0 and radius <= 3) else clampi(radius, 0, 22)
	return RixofUI.box(bg, r, pad_x, pad_x, pad_y, pad_y)

func _style_btn(btn: Button, bg: Color, hov: Color, radius: int = 12, font_sz: int = 13) -> void:
	btn.focus_mode = Control.FOCUS_NONE
	btn.add_theme_font_size_override("font_size", font_sz)
	var r := 12 if (radius > 0 and radius <= 3) else clampi(radius, 0, 22)
	var is_accent := (bg.r > 0.78 and bg.g > 0.30 and bg.b < 0.25 and absf(bg.r - bg.b) > 0.45)
	var is_neutral := (bg.a > 0.5 and absf(bg.r - bg.g) < 0.08 and absf(bg.b - bg.g) < 0.14 and bg.r < 0.38)
	var use_bg := RixofUI.COL_ACCENT if is_accent else (RixofUI.card(0.96) if is_neutral else bg)
	var use_hov := RixofUI.COL_ACCENT_HOVER if is_accent else (RixofUI.COL_ASPHALT_HOVER if is_neutral else hov)
	var dark_fg := is_accent or (not is_neutral and bg.a > 0.6 and bg.get_luminance() > 0.58)
	RixofUI.style_button(btn, use_bg, use_hov, r, 12, 8, dark_fg)

func _style_slider(sl: HSlider) -> void:
	sl.custom_minimum_size = Vector2(0, 30)
	sl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	RixofUI.style_slider(sl)

func _ready() -> void:
	name = "ConfiguratorUI"
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP

	# Left flush industrial side drawer (leaves right 65%+ clear for live 3D car preview & orbit!)
	set_anchors_preset(Control.PRESET_LEFT_WIDE)
	offset_left = 0
	offset_top = 0
	offset_right = 376
	offset_bottom = 0

	add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.96), 20, 16, 16, 16, 16))

	var root_vb := VBoxContainer.new()
	root_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_vb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vb.add_theme_constant_override("separation", 10)
	add_child(root_vb)

	# Header
	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 8)
	root_vb.add_child(hdr)

	var title_col := VBoxContainer.new()
	title_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_col.add_theme_constant_override("separation", 1)
	hdr.add_child(title_col)

	_title_lbl = Label.new()
	_title_lbl.text = Loc.t("CONFIGURATOR", "КОНФИГУРАТОР")
	_title_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 17)
	_title_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	title_col.add_child(_title_lbl)

	_subtitle_lbl = Label.new()
	_subtitle_lbl.text = "Vehicle"
	_subtitle_lbl.add_theme_font_size_override("font_size", 12)
	_subtitle_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	_subtitle_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	title_col.add_child(_subtitle_lbl)

	var close_btn := Button.new()
	close_btn.text = "✕"
	close_btn.custom_minimum_size = Vector2(38, 36)
	RixofUI.style_button(close_btn, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 8, 6)
	close_btn.pressed.connect(func():
		visible = false
		closed.emit()
	)
	hdr.add_child(close_btn)

	# Clean balanced 4x2 pill tab grid (no awkward giant full-width banner button!)
	var tab_hb := GridContainer.new()
	tab_hb.columns = 4
	tab_hb.add_theme_constant_override("h_separation", 5)
	tab_hb.add_theme_constant_override("v_separation", 5)
	root_vb.add_child(tab_hb)
	var tab_names := ["CONFIGS", "PAINT", "PARTS", "TUNING", "INTERIOR", "STYLING"]
	for i in range(tab_names.size()):
		var tb := Button.new()
		tb.text = tab_names[i]
		tb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tb.custom_minimum_size = Vector2(0, 36)
		tb.clip_text = true
		var idx := i
		tb.pressed.connect(func(): select_tab(idx))
		tab_hb.add_child(tb)
		_tab_buttons.append(tb)
	tab_hb.move_child(_tab_buttons[5], 1)
	var susp_tab := Button.new()
	susp_tab.text = "SUSPENSION"
	susp_tab.custom_minimum_size = Vector2(0, 36)
	susp_tab.clip_text = true
	susp_tab.pressed.connect(func(): select_tab(6))
	susp_tab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tab_hb.add_child(susp_tab)
	_tab_buttons.append(susp_tab)
	_wide_tabs = HBoxContainer.new()
	_wide_tabs.visible = false
	root_vb.add_child(_wide_tabs)
	var plates_tab := Button.new()
	plates_tab.text = "NUMBER PLATES"
	plates_tab.custom_minimum_size = Vector2(0, 36)
	plates_tab.clip_text = true
	plates_tab.pressed.connect(func(): select_tab(7))
	plates_tab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tab_hb.add_child(plates_tab)
	_tab_buttons.append(plates_tab)

	# Scrollable Content Container
	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	root_vb.add_child(scroll)

	var content_holder := VBoxContainer.new()
	content_holder.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content_holder.add_theme_constant_override("separation", 10)
	scroll.add_child(content_holder)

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

	# Save this build (paint, parts, tyres, tuning) to the garage's MY BUILDS.
	var save_btn := Button.new()
	save_btn.name = "BtnSaveBuild"
	save_btn.text = "SAVE TO GARAGE"
	save_btn.custom_minimum_size = Vector2(0, 44)
	_style_btn(save_btn, Color(0.92, 0.40, 0.12, 0.96), Color(1.0, 0.49, 0.19, 1.0), 8, 14)
	save_btn.pressed.connect(func(): save_build_requested.emit())
	root_vb.add_child(save_btn)

	select_tab(0)

func _build_configs_page(parent: Control) -> void:
	var page := VBoxContainer.new()
	page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.add_theme_constant_override("separation", 8)
	parent.add_child(page)
	_pages.append(page)

	var hint := Label.new()
	hint.text = "Select trim / configuration for instant hot-swap:"
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_font_size_override("font_size", 12)
	hint.add_theme_color_override("font_color", Color(0.68, 0.74, 0.82))
	page.add_child(hint)

	_configs_vbox = VBoxContainer.new()
	_configs_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_configs_vbox.add_theme_constant_override("separation", 6)
	page.add_child(_configs_vbox)

	var garage_btn := Button.new()
	garage_btn.text = "BROWSE ALL VEHICLES"
	garage_btn.custom_minimum_size = Vector2(0, 42)
	_style_btn(garage_btn, Color(0.15, 0.19, 0.26, 0.95), Color(0.24, 0.30, 0.40, 1.0), 8, 13)
	garage_btn.pressed.connect(func():
		visible = false
		open_garage_requested.emit()
	)
	page.add_child(garage_btn)

func _build_paint_page(parent: Control) -> void:
	var page := VBoxContainer.new()
	page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.add_theme_constant_override("separation", 10)
	parent.add_child(page)
	_pages.append(page)

	# RoR skins (.skin files of the mod): factory + every skin matching the truck GUID
	_skins_box = VBoxContainer.new()
	_skins_box.add_theme_constant_override("separation", 6)
	_skins_box.visible = false
	page.add_child(_skins_box)

	_paint_note = Label.new()
	_paint_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_paint_note.add_theme_font_size_override("font_size", 12)
	_paint_note.add_theme_color_override("font_color", Color(0.86, 0.80, 0.62))
	_paint_note.visible = false
	page.add_child(_paint_note)

	var ctl := VBoxContainer.new()
	ctl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ctl.add_theme_constant_override("separation", 10)
	page.add_child(ctl)
	_paint_controls = ctl

	# Swatch Grid (4 columns x 3 rows)
	var sw_lbl := Label.new()
	sw_lbl.text = "QUICK PAINT PRESETS"
	sw_lbl.add_theme_font_size_override("font_size", 11)
	sw_lbl.add_theme_color_override("font_color", Color(0.65, 0.72, 0.80))
	ctl.add_child(sw_lbl)

	var grid := GridContainer.new()
	grid.columns = 4
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 6)
	ctl.add_child(grid)

	for pr in PAINT_PRESETS:
		var btn := Button.new()
		btn.custom_minimum_size = Vector2(0, 40)
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.text = str(pr["name"])
		var pcol: Color = pr["col"]
		var pstr: float = float(pr["strength"])
		var bg := Color(0.18, 0.21, 0.27, 0.95) if pstr < 0.01 else pcol.darkened(0.08)
		var hov := bg.lightened(0.14)
		_style_btn(btn, bg, hov, 8, 11)
		var luma := pcol.r * 0.299 + pcol.g * 0.587 + pcol.b * 0.114
		if pstr > 0.01 and luma > 0.62:
			btn.add_theme_color_override("font_color", Color(0.08, 0.10, 0.14))
			btn.add_theme_color_override("font_hover_color", Color(0.05, 0.07, 0.10))
		btn.pressed.connect(func():
			set_paint_preset(pcol, pstr, _paint_finish)
		)
		grid.add_child(btn)

	# Finish Selector
	var fin_lbl := Label.new()
	fin_lbl.text = "PAINT FINISH"
	fin_lbl.add_theme_font_size_override("font_size", 11)
	fin_lbl.add_theme_color_override("font_color", Color(0.65, 0.72, 0.80))
	ctl.add_child(fin_lbl)

	var fin_hb := HBoxContainer.new()
	fin_hb.add_theme_constant_override("separation", 5)
	ctl.add_child(fin_hb)
	for fi in range(FINISH_NAMES.size()):
		var fb := Button.new()
		fb.text = FINISH_NAMES[fi]
		fb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		fb.custom_minimum_size = Vector2(0, 36)
		var fidx := fi
		fb.pressed.connect(func():
			_paint_finish = fidx
			if _paint_strength < 0.05 and fidx > 0:
				_paint_strength = 0.0
			_refresh_finish_buttons()
			_emit_paint()
		)
		fin_hb.add_child(fb)
		_finish_btns.append(fb)

	# Custom RGB + Strength Sliders
	var cust_hdr := HBoxContainer.new()
	cust_hdr.add_theme_constant_override("separation", 8)
	ctl.add_child(cust_hdr)

	var cust_lbl := Label.new()
	cust_lbl.text = "CUSTOM COLOR"
	cust_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cust_lbl.add_theme_font_size_override("font_size", 11)
	cust_lbl.add_theme_color_override("font_color", Color(0.65, 0.72, 0.80))
	cust_hdr.add_child(cust_lbl)

	_paint_preview = ColorRect.new()
	_paint_preview.custom_minimum_size = Vector2(44, 20)
	_paint_preview.color = Color.WHITE
	cust_hdr.add_child(_paint_preview)

	var r_row := _make_slider_row(ctl, "Red", 0.0, 255.0, 1.0, 255.0)
	_paint_r_slider = r_row["slider"]; _paint_r_val = r_row["val"]
	var g_row := _make_slider_row(ctl, "Green", 0.0, 255.0, 1.0, 255.0)
	_paint_g_slider = g_row["slider"]; _paint_g_val = g_row["val"]
	var b_row := _make_slider_row(ctl, "Blue", 0.0, 255.0, 1.0, 255.0)
	_paint_b_slider = b_row["slider"]; _paint_b_val = b_row["val"]
	var s_row := _make_slider_row(ctl, "Blend", 0.0, 100.0, 1.0, 0.0)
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
		_emit_paint()

	_paint_r_slider.value_changed.connect(on_rgb)
	_paint_g_slider.value_changed.connect(on_rgb)
	_paint_b_slider.value_changed.connect(on_rgb)
	_paint_s_slider.value_changed.connect(func(_v: float):
		if _suppress_paint_emit:
			return
		_paint_strength = _paint_s_slider.value / 100.0
		_sync_paint_labels()
		_emit_paint()
	)

	var reset_btn := Button.new()
	reset_btn.text = "RESET FACTORY PAINT"
	reset_btn.custom_minimum_size = Vector2(0, 40)
	_style_btn(reset_btn, Color(0.16, 0.19, 0.25, 0.95), Color(0.25, 0.30, 0.38, 1.0), 8, 12)
	reset_btn.pressed.connect(func():
		set_paint_preset(Color(1.0, 1.0, 1.0), 0.0, 0)
	)
	ctl.add_child(reset_btn)

func _build_parts_page(parent: Control) -> void:
	var page := VBoxContainer.new()
	page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.add_theme_constant_override("separation", 8)
	parent.add_child(page)
	_pages.append(page)

	var util_hb := HBoxContainer.new()
	util_hb.add_theme_constant_override("separation", 6)
	page.add_child(util_hb)

	var strip_btn := Button.new()
	strip_btn.text = "STRIP PANELS"
	strip_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	strip_btn.custom_minimum_size = Vector2(0, 38)
	RixofUI.style_button(strip_btn, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 10, 6)
	strip_btn.pressed.connect(_strip_removable_panels)
	util_hb.add_child(strip_btn)

	var restore_btn := Button.new()
	restore_btn.text = "RESTORE ALL"
	restore_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	restore_btn.custom_minimum_size = Vector2(0, 38)
	RixofUI.style_button(restore_btn, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 10, 6)
	restore_btn.pressed.connect(restore_all_parts)
	util_hb.add_child(restore_btn)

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

	_parts_empty_search_lbl = Label.new()
	_parts_empty_search_lbl.text = "No matching parts."
	_parts_empty_search_lbl.visible = false
	_parts_empty_search_lbl.add_theme_font_size_override("font_size", 12)
	_parts_empty_search_lbl.add_theme_color_override("font_color", Color(0.62, 0.68, 0.76))
	page.add_child(_parts_empty_search_lbl)

	_parts_vbox = VBoxContainer.new()
	_parts_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_parts_vbox.add_theme_constant_override("separation", 5)
	page.add_child(_parts_vbox)

func _build_tuning_page(parent: Control) -> void:
	var page := VBoxContainer.new()
	page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.add_theme_constant_override("separation", 10)
	parent.add_child(page)
	_pages.append(page)

	var r1 := _make_slider_row(page, "Engine Power", 50.0, 250.0, 5.0, 100.0)
	_tune_power_sl = r1["slider"]; _tune_power_val = r1["val"]
	var r2 := _make_slider_row(page, "Tire Grip", 60.0, 160.0, 5.0, 100.0)
	_tune_grip_sl = r2["slider"]; _tune_grip_val = r2["val"]
	var r5 := _make_slider_row(page, "Tyre Pressure", 20.0, 75.0, 5.0, 50.0)
	_tune_psi_sl = r5["slider"]; _tune_psi_val = r5["val"]

	var on_tune := func(_v: float):
		if _suppress_tuning_emit:
			return
		_sync_tuning_labels()
		_emit_tuning()

	for sl in [_tune_power_sl, _tune_grip_sl, _tune_psi_sl]:
		sl.value_changed.connect(on_tune)

	var header := Label.new()
	header.text = "HANDLING"
	header.add_theme_font_size_override("font_size", 15)
	page.add_child(header)
	var hint := Label.new()
	hint.text = "Axle grip multiplies tyre grip. A higher final drive shortens every gear."
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_font_size_override("font_size", 12)
	page.add_child(hint)
	for key in HANDLING:
		var spec: Array = HANDLING[key]
		var row := _make_slider_row(page, spec[0], spec[1], spec[2], 5.0, spec[3])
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
	reset_btn.custom_minimum_size = Vector2(0, 40)
	_style_btn(reset_btn, Color(0.16, 0.19, 0.25, 0.95), Color(0.25, 0.30, 0.38, 1.0), 8, 12)
	reset_btn.pressed.connect(func():
		set_tuning_values(1.0, 1.0, 50.0)
		_show_handling({})
		handling_changed.emit(clean_handling({}))
	)
	page.add_child(reset_btn)

# Tab 5: Styling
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
	_styling_box.add_theme_constant_override("separation", 5)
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

## Brings an unfolded category to the top, so that its parts are not below the edge.
func _scroll_to_slot(slot_id: String) -> void:
	await get_tree().process_frame
	var head := _styling_box.get_node_or_null("Slot_" + slot_id) as Control
	var scroll := _styling_box.get_parent().get_parent() as ScrollContainer
	if head != null and _open_slot == slot_id:
		scroll.scroll_vertical = int(head.position.y)

func _rebuild_styling() -> void:
	for ch in _styling_box.get_children():
		_styling_box.remove_child(ch)
		ch.queue_free()
	for spec: Dictionary in _part_slots:
		var fitted := fitted_part(spec)
		var head := Button.new()
		head.name = "Slot_" + spec.id
		head.custom_minimum_size = Vector2(0, 46)
		head.alignment = HORIZONTAL_ALIGNMENT_LEFT
		head.clip_text = true
		var unfolded: bool = _open_slot == spec.id
		head.text = "%s  %s:  %s" % ["▼" if unfolded else "▶", Loc.t(spec.en, spec.ru), Loc.t(fitted.en, fitted.ru)]
		_style_btn(head, Color(0.15, 0.19, 0.26, 0.95), Color(0.24, 0.30, 0.40, 1.0), 8, 13)
		head.pressed.connect(func():
			_open_slot = "" if unfolded else str(spec.id)
			_rebuild_styling()
			_scroll_to_slot.call_deferred(str(spec.id)))
		_styling_box.add_child(head)
		if not unfolded:
			continue
		var grid := GridContainer.new()
		grid.columns = 2
		grid.add_theme_constant_override("h_separation", 5)
		grid.add_theme_constant_override("v_separation", 5)
		_styling_box.add_child(grid)
		for p: Dictionary in spec.parts:
			var b := Button.new()
			b.name = "Part_%s_%s" % [spec.id, p.id]
			b.text = Loc.t(p.en, p.ru)
			b.custom_minimum_size = Vector2(0, 52)
			b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			if p.id == fitted.id:
				_style_btn(b, Color(0.92, 0.42, 0.14, 0.96), Color(0.98, 0.48, 0.20, 1.0), 8, 12)
			else:
				_style_btn(b, Color(0.13, 0.16, 0.22, 0.92), Color(0.20, 0.25, 0.33, 1.0), 8, 12)
			b.pressed.connect(fit_part.bind(str(spec.id), str(p.id)))
			grid.add_child(b)
		if fitted.wheel != "":
			_styling_box.add_child(_note(Loc.t("RIM COLOUR", "ЦВЕТ ДИСКОВ")))
			var colors := GridContainer.new()
			colors.columns = 6
			colors.add_theme_constant_override("h_separation", 5)
			colors.add_theme_constant_override("v_separation", 5)
			_styling_box.add_child(colors)
			for c: Color in RIM_COLORS:
				var b := Button.new()
				b.custom_minimum_size = Vector2(0, 42)
				b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				var bg := Color(c, 1.0) if c.a > 0.0 else Color("3a3f47")
				b.text = "✓" if c.is_equal_approx(_rim_color) else ("↺" if c.a == 0.0 else "")
				RixofUI.style_button(b, bg, bg.lightened(0.2), 2, 4, 4, true)
				b.pressed.connect(_set_rim_color.bind(c))
				colors.add_child(b)
	var stock := Button.new()
	stock.name = "BtnStockParts"
	stock.text = Loc.t("BACK TO STOCK", "ВЕРНУТЬ ЗАВОДСКОЕ")
	stock.custom_minimum_size = Vector2(0, 40)
	_style_btn(stock, Color(0.16, 0.19, 0.25, 0.95), Color(0.25, 0.30, 0.38, 1.0), 8, 12)
	stock.pressed.connect(func():
		_fitted.clear()
		_set_rim_color(Color(1, 1, 1, 0))
		fitted_parts_changed.emit({}))
	_styling_box.add_child(stock)

# Tab 4: Interior
const DISPLAY_SLIDERS := [ # setting, label, shown units per stored unit, step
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

func _build_interior_page(parent: Control) -> void:
	var page := VBoxContainer.new()
	page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.add_theme_constant_override("separation", 10)
	parent.add_child(page)
	_pages.append(page)

	var title := Label.new()
	title.text = "DIGITAL SPEEDOMETER"
	title.add_theme_font_size_override("font_size", 15)
	page.add_child(title)
	page.add_child(_note("Speed, gear and shift lights on the dash."))
	_display_none = _note("This vehicle has no driver's view to mount it in.")
	page.add_child(_display_none)

	_display_btn = Button.new()
	_display_btn.name = "BtnDisplay"
	_display_btn.custom_minimum_size = Vector2(0, 44)
	_display_btn.pressed.connect(func(): display_toggled.emit(not _display_installed))
	page.add_child(_display_btn)

	_display_box = VBoxContainer.new()
	_display_box.add_theme_constant_override("separation", 10)
	page.add_child(_display_box)
	_display_box.add_child(_note("Drag the display along the dash or set it with the sliders. Drag elsewhere to look around."))
	_display_box.add_child(_note("DISPLAY COLOUR"))
	var colors := HBoxContainer.new()
	colors.add_theme_constant_override("separation", 6)
	_display_box.add_child(colors)
	for i in CabinDisplay.COLORS.size():
		var b := Button.new()
		b.custom_minimum_size = Vector2(0, 42)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		RixofUI.style_button(b, CabinDisplay.COLORS[i], (CabinDisplay.COLORS[i] as Color).lightened(0.2), 2, 4, 4, true)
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
	reset.custom_minimum_size = Vector2(0, 40)
	_style_btn(reset, Color(0.16, 0.19, 0.25, 0.95), Color(0.25, 0.30, 0.38, 1.0), 8, 12)
	reset.pressed.connect(func(): display_toggled.emit(true))
	_display_box.add_child(reset)
	_build_dashcam(page)


const DASHCAM_SLIDERS := [ # setting, label, shown units per stored unit, step
	["x", "To the side", 100.0, 1.0], ["y", "Up", 100.0, 1.0], ["z", "Back", 100.0, 1.0],
	["turn", "Camera turn", 1.0, 1.0], ["tilt", "Camera tilt", 1.0, 1.0], ["fov", "Angle of view", 1.0, 1.0],
]
var _dashcam_rows := {}
var _dashcam_box: VBoxContainer
var _dashcam_view: Button
var _dashcam_off: Button
var _dashcam_places: HBoxContainer

func _build_dashcam(page: Control) -> void:
	var line := HSeparator.new()
	page.add_child(line)
	var title := Label.new()
	title.text = "DASHCAM"
	title.add_theme_font_size_override("font_size", 15)
	page.add_child(title)
	page.add_child(_note("A camera of your own anywhere in the cabin. It joins the list of cameras and works in replays."))
	_dashcam_places = HBoxContainer.new()
	_dashcam_places.add_theme_constant_override("separation", 6)
	page.add_child(_dashcam_places)
	for place: Array in [["road", "ROAD"], ["driver", "DRIVER"], ["behind", "FROM BEHIND"]]:
		var b := Button.new()
		b.name = "BtnDashcam_" + place[0]
		b.text = place[1]
		b.custom_minimum_size = Vector2(0, 44)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_style_btn(b, Color(0.16, 0.19, 0.25, 0.95), Color(0.25, 0.30, 0.38, 1.0), 8, 12)
		b.pressed.connect(func(): dashcam_placed.emit(place[0]))
		_dashcam_places.add_child(b)
	_dashcam_box = VBoxContainer.new()
	_dashcam_box.add_theme_constant_override("separation", 10)
	page.add_child(_dashcam_box)
	_dashcam_view = Button.new()
	_dashcam_view.name = "BtnDashcamView"
	_dashcam_view.custom_minimum_size = Vector2(0, 44)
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
	_dashcam_off.custom_minimum_size = Vector2(0, 40)
	_style_btn(_dashcam_off, Color(0.16, 0.19, 0.25, 0.95), Color(0.25, 0.30, 0.38, 1.0), 8, 12)
	_dashcam_off.pressed.connect(func(): dashcam_placed.emit(""))
	_dashcam_box.add_child(_dashcam_off)

func _label_dashcam(key: String, v: float) -> void:
	_dashcam_rows[key].val.text = Loc.t("%+d cm", "%+d см") % roundi(v) if key in ["x", "y", "z"] else ("%d°" if key == "fov" else "%+d°") % roundi(v)

func refresh_dashcam(can_mount: bool, cfg: Dictionary, looking: bool) -> void:
	_dashcam_places.visible = can_mount
	_dashcam_box.visible = can_mount and not cfg.is_empty()
	_dashcam_view.text = Loc.t("BACK TO THE SEAT", "ВЕРНУТЬСЯ ЗА РУЛЬ") if looking else Loc.t("LOOK THROUGH IT", "СМОТРЕТЬ ЧЕРЕЗ НЕЁ")
	_style_btn(_dashcam_view, Color(0.16, 0.19, 0.25, 0.95) if looking else Color(0.92, 0.42, 0.14, 0.96), Color(0.25, 0.30, 0.38, 1.0) if looking else Color(0.98, 0.48, 0.20, 1.0), 8, 13)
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
	l.add_theme_font_size_override("font_size", 12)
	l.add_theme_color_override("font_color", Color(0.68, 0.74, 0.82))
	return l

func _label_display(key: String, v: float) -> void:
	_display_rows[key].val.text = {"x": Loc.t("%+d cm", "%+d см") % roundi(v), "z": Loc.t("%+d cm", "%+d см") % roundi(v), "size": "%d%%" % roundi(v), "lift": Loc.t("%+.1f cm", "%+.1f см") % v}.get(key, "%+d°" % roundi(v))

func _mark_display_color(idx: int) -> void:
	for i in _display_colors.size():
		_display_colors[i].text = "✓" if i == idx else ""

func refresh_interior(can_mount: bool, cfg: Dictionary) -> void:
	_display_installed = not cfg.is_empty()
	_display_none.visible = not can_mount
	_display_btn.visible = can_mount
	_display_box.visible = can_mount and _display_installed
	_display_btn.text = Loc.tr_text("REMOVE" if _display_installed else "INSTALL")
	if _display_installed:
		_style_btn(_display_btn, Color(0.16, 0.19, 0.25, 0.95), Color(0.25, 0.30, 0.38, 1.0), 8, 13)
		_suppress_display = true
		for spec: Array in DISPLAY_SLIDERS:
			_display_rows[spec[0]].slider.value = cfg[spec[0]] * spec[2]
			_label_display(spec[0], _display_rows[spec[0]].slider.value)
		_suppress_display = false
		_mark_display_color(int(cfg.color))
	else:
		_style_btn(_display_btn, Color(0.92, 0.42, 0.14, 0.96), Color(0.98, 0.48, 0.20, 1.0), 8, 13)

func _make_slider_row(parent: Control, label_txt: String, min_v: float, max_v: float, step_v: float, def_v: float) -> Dictionary:
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 2)
	parent.add_child(box)

	var top := HBoxContainer.new()
	box.add_child(top)
	var lbl := Label.new()
	lbl.text = label_txt
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lbl.add_theme_font_size_override("font_size", 12)
	lbl.add_theme_color_override("font_color", Color(0.84, 0.88, 0.94))
	top.add_child(lbl)

	var val_lbl := Label.new()
	val_lbl.text = str(int(round(def_v)))
	val_lbl.add_theme_font_size_override("font_size", 12)
	val_lbl.add_theme_color_override("font_color", Color(0.96, 0.62, 0.30))
	top.add_child(val_lbl)

	var sl := HSlider.new()
	sl.min_value = min_v
	sl.max_value = max_v
	sl.step = step_v
	sl.value = def_v
	_style_slider(sl)
	box.add_child(sl)
	return {"slider": sl, "val": val_lbl}

func select_tab(tab_idx: int) -> void:
	var target := clampi(tab_idx, 0, _pages.size() - 1)
	active_tab = target
	for i in range(_pages.size()):
		_pages[i].visible = (i == active_tab)
	for i in range(_tab_buttons.size()):
		RixofUI.style_pill_tab(_tab_buttons[i], i == active_tab, 10, 4, 6)
		_tab_buttons[i].add_theme_font_size_override("font_size", 11)
	_sync_interior()

func _refresh_finish_buttons() -> void:
	for i in range(_finish_btns.size()):
		if i == _paint_finish:
			_style_btn(_finish_btns[i], Color(0.92, 0.42, 0.14, 0.96), Color(0.98, 0.48, 0.20, 1.0), 7, 10)
		else:
			_style_btn(_finish_btns[i], Color(0.14, 0.17, 0.23, 0.92), Color(0.22, 0.27, 0.35, 1.0), 7, 10)

func _sync_paint_labels() -> void:
	_paint_r_val.text = str(int(round(_paint_r_slider.value)))
	_paint_g_val.text = str(int(round(_paint_g_slider.value)))
	_paint_b_val.text = str(int(round(_paint_b_slider.value)))
	_paint_s_val.text = "%d%%" % int(round(_paint_s_slider.value))
	_paint_preview.color = _paint_color if _paint_strength > 0.01 else Color(0.32, 0.36, 0.42)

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
	_tune_psi_sl.value = clampf(round(tyre_psi), 20.0, 75.0)
	_suppress_tuning_emit = false
	_sync_tuning_labels()
	_emit_tuning()

static func _prettify_part_name(raw_name: String) -> String:
	var s := raw_name.trim_prefix("Flex_").replace("_", " ").replace("-", " ").strip_edges()
	var low := s.to_lower()
	if low.find("hood") != -1 or low.find("bonnet") != -1:
		return "%s  (%s)" % [Loc.rf("Капот") if Loc.is_ru() else "Hood", s]
	if low.find("fbumper") != -1 or low.find("frontbumper") != -1 or (low.find("bumper") != -1 and low.find("f") != -1 and low.find("rear") == -1):
		return "%s  (%s)" % [Loc.rf("Передний бампер") if Loc.is_ru() else "Front Bumper", s]
	if low.find("rbumper") != -1 or low.find("rearbumper") != -1 or low.find("bumper") != -1:
		return "%s  (%s)" % [Loc.rf("Задний бампер") if Loc.is_ru() else "Rear Bumper", s]
	if low.find("trunk") != -1 or low.find("tailgate") != -1 or low.find("boot") != -1:
		return "%s  (%s)" % [Loc.rf("Багажник") if Loc.is_ru() else "Trunk / Tailgate", s]
	if low.find("door") != -1:
		return "%s  (%s)" % [Loc.rf("Дверь") if Loc.is_ru() else "Door", s]
	if low.find("fender") != -1 or low.find("wing") != -1:
		return "%s  (%s)" % [Loc.rf("Крыло") if Loc.is_ru() else "Fender", s]
	if low.find("spoiler") != -1:
		return "%s  (%s)" % [Loc.rf("Спойлер") if Loc.is_ru() else "Spoiler", s]
	if low.find("mirror") != -1:
		return "%s  (%s)" % [Loc.rf("Зеркало") if Loc.is_ru() else "Mirror", s]
	return s.capitalize() if not s.is_empty() else raw_name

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
	parts_changed.emit(_hidden_parts.keys())

func restore_all_parts() -> void:
	_hidden_parts.clear()
	for pn in _all_parts:
		_refresh_part_row_style(pn)
	parts_changed.emit([])

func _strip_removable_panels() -> void:
	for pn in _all_parts:
		var low := pn.to_lower()
		if low.find("hood") != -1 or low.find("bonnet") != -1 or low.find("bumper") != -1 or low.find("trunk") != -1 or low.find("tailgate") != -1 or low.find("door") != -1 or low.find("spoiler") != -1 or low.find("fender") != -1:
			_hidden_parts[pn] = true
			_refresh_part_row_style(pn)
	parts_changed.emit(_hidden_parts.keys())

func _refresh_part_row_style(part_name: String) -> void:
	if not _part_rows.has(part_name):
		return
	var btn: Button = _part_rows[part_name]
	var removed := _hidden_parts.has(part_name)
	btn.text = Loc.tr_text("REMOVED" if removed else "INSTALLED")
	if removed:
		RixofUI.style_button(btn, RixofUI.asphalt(0.96), RixofUI.COL_ASPHALT_HOVER, 10, 10, 5)
		btn.add_theme_color_override("font_color", RixofUI.COL_RED_HOVER)
		btn.add_theme_color_override("font_hover_color", RixofUI.COL_RED_HOVER)
	else:
		RixofUI.style_button(btn, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 10, 10, 5)
		btn.add_theme_color_override("font_color", Color(0.28, 0.88, 0.56))
		btn.add_theme_color_override("font_hover_color", Color(0.38, 0.94, 0.64))

func refresh_theme() -> void:
	add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.96), 20, 16, 16, 16, 16))
	if _title_lbl != null:
		_title_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	if _subtitle_lbl != null:
		_subtitle_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	if _parts_search != null:
		RixofUI.style_input(_parts_search)
	select_tab(active_tab)
	for pn in _all_parts:
		_refresh_part_row_style(pn)

## The remove / install list.
func _populate_parts(raw_parts: Array, custom: Dictionary) -> void:
	for ch in _parts_vbox.get_children():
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
		var empty_lbl := Label.new()
		empty_lbl.text = "This vehicle has no separate FlexBody panels."
		empty_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		empty_lbl.add_theme_font_size_override("font_size", 12)
		empty_lbl.add_theme_color_override("font_color", Color(0.62, 0.68, 0.76))
		_parts_vbox.add_child(empty_lbl)
	else:
		if _parts_search != null:
			_parts_search.visible = true
		for pn_v in raw_parts:
			var pn := str(pn_v)
			_all_parts.append(pn)
			var row := HBoxContainer.new()
			row.add_theme_constant_override("separation", 6)
			_parts_vbox.add_child(row)

			var pretty := _prettify_part_name(pn)
			var plbl := Label.new()
			plbl.text = pretty
			plbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			plbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			plbl.add_theme_font_size_override("font_size", 12)
			plbl.add_theme_color_override("font_color", Color(0.88, 0.92, 0.96))
			row.add_child(plbl)

			var tbtn := Button.new()
			tbtn.custom_minimum_size = Vector2(96, 36)
			var cap_pn := pn
			tbtn.pressed.connect(func(): toggle_part_by_name(cap_pn))
			row.add_child(tbtn)
			_part_rows[pn] = tbtn
			_part_row_entries.append({
				"row": row,
				"part_name": pn,
				"haystack": (pn + " " + pretty + " " + pn.replace("_", " ").replace("-", " ")).to_lower(),
			})
			_refresh_part_row_style(pn)

func open_for_vehicle(info: Dictionary) -> void:
	var vp := get_viewport_rect().size
	if vp.x > 100.0:
		offset_right = minf(364.0, maxf(290.0, vp.x * 0.42))

	_subtitle_lbl.text = str(info.get("vehicle_name", "Vehicle"))
	_supports_paint = bool(info.get("supports_paint", false))
	_paint_mode = str(info.get("paint_mode", "material" if _supports_paint else "none"))
	# The PAINT tab always stays visible: it lists skins and explains when paint is unavailable.
	if _tab_buttons.size() > 1:
		_tab_buttons[1].visible = true
	_refresh_paint_mode(str(info.get("paint_reason", "")))
	_rebuild_skins(info.get("skins", []), str(info.get("active_skin", "")), str(info.get("skin_dir", "")))

	# 1. Populate Configs
	for ch in _configs_vbox.get_children():
		ch.queue_free()
	var configs: Array = info.get("configs", [])
	var active_cfg := int(info.get("active_config_idx", 0))
	for ci in range(configs.size()):
		var cfg: Dictionary = configs[ci]
		var btn := Button.new()
		btn.custom_minimum_size = Vector2(0, 42)
		btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		var lbl_txt := str(cfg.get("label", "Config %d" % (ci + 1)))
		btn.text = ("●  " + lbl_txt) if ci == active_cfg else ("    " + lbl_txt)
		if ci == active_cfg:
			_style_btn(btn, Color(0.92, 0.42, 0.14, 0.94), Color(0.98, 0.48, 0.20, 1.0), 8, 13)
		else:
			_style_btn(btn, Color(0.13, 0.16, 0.22, 0.92), Color(0.21, 0.26, 0.34, 1.0), 8, 13)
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
	_sync_paint_labels()

	_show_part_slots(info.get("part_slots", []), custom)
	plates.show_vehicle(info.get("plates", {}), str(info.get("nickname", "")))
	select_tab(active_tab)
	_populate_parts(info.get("parts", []), custom)

	# 4. Populate Tuning & Drivetrain
	var tune: Dictionary = info.get("tuning", {})
	_show_handling(tune.get("handling", {}))
	suspension.show_vehicle(tune.get("suspension", {}))
	_suppress_tuning_emit = true
	_tune_power_sl.value = clampf(round(float(tune.get("power_mul", 1.0)) * 100.0), 50.0, 250.0)
	_tune_grip_sl.value = clampf(round(float(tune.get("grip_mul", 1.0)) * 100.0), 60.0, 160.0)
	_tune_psi_sl.value = clampf(round(float(tune.get("tyre_psi", 50.0))), 20.0, 75.0)
	_suppress_tuning_emit = false
	_sync_tuning_labels()

	refresh_tyres(info.get("tyres", {}))
	refresh_drivetrain(info.get("drivetrain", {}))
	Loc.apply_tree(self)
	visible = true

## TYRES: standard / winter / studded for wheeled vehicles; tracked and wheel-less machines only
## get a note (compounds do not apply to them). info = RoRSimulationNode.get_tyre_info().
func refresh_tyres(info: Dictionary) -> void:
	for ch in _tyres_box.get_children():
		ch.queue_free()
	if info.is_empty():
		return
	var lbl := Label.new()
	lbl.text = Loc.t("TYRES", "ШИНЫ")
	lbl.add_theme_font_size_override("font_size", 11)
	lbl.add_theme_color_override("font_color", Color(0.65, 0.72, 0.80))
	_tyres_box.add_child(lbl)
	var gear := int(info.get("gear", 1))
	if gear != 1:
		var note := Label.new()
		note.text = Loc.t("Tracks: grip set by the tracks themselves", "Гусеницы: сцепление задают сами гусеницы") if gear == 2 \
			else Loc.t("No wheels: tyres do not apply", "Нет колёс: шины не применяются")
		note.add_theme_font_size_override("font_size", 12)
		note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_tyres_box.add_child(note)
		return
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	_tyres_box.add_child(row)
	var kind := int(info.get("kind", 0))
	var names := [Loc.t("STANDARD", "ОБЫЧНЫЕ"), Loc.t("WINTER", "ЗИМНИЕ"), Loc.t("STUDDED", "ШИПЫ")]
	for k in 3:
		var b := Button.new()
		b.name = "BtnTyre%d" % k
		b.text = names[k]
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.custom_minimum_size = Vector2(0, 36)
		if k == kind:
			_style_btn(b, Color(0.92, 0.42, 0.14, 0.94), Color(0.98, 0.48, 0.20, 1.0), 8, 11)
		else:
			_style_btn(b, Color(0.14, 0.19, 0.26, 0.95), Color(0.22, 0.30, 0.40, 1.0), 8, 11)
		var cap := k
		b.pressed.connect(func():
			tyre_kind_selected.emit(cap)
			refresh_tyres({"kind": cap, "gear": 1})
		)
		row.add_child(b)
	var hint := Label.new()
	hint.text = [Loc.t("Summer / all-round: best on dry roads", "Летние / всесезонные: лучше всего на сухом"),
		Loc.t("Winter: +25-35% grip on snow and ice", "Зимние: +25–35% сцепления на снегу и льду"),
		Loc.t("Studded: ice grip x2.3, a little less on dry tarmac", "Шипы: на льду ×2.3, на сухом асфальте чуть хуже")][kind]
	hint.add_theme_font_size_override("font_size", 11)
	hint.add_theme_color_override("font_color", Color(0.58, 0.64, 0.72))
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_tyres_box.add_child(hint)


func refresh_drivetrain(dt: Dictionary) -> void:
	for ch in _drivetrain_box.get_children():
		ch.queue_free()
	if dt.is_empty():
		return
	var lbl := Label.new()
	lbl.text = "DRIVETRAIN"
	lbl.add_theme_font_size_override("font_size", 11)
	lbl.add_theme_color_override("font_color", Color(0.65, 0.72, 0.80))
	_drivetrain_box.add_child(lbl)

	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 6)
	_drivetrain_box.add_child(grid)

	if bool(dt.get("transfer_case", false)):
		var b_dm := Button.new()
		b_dm.text = "DRIVE: %s" % ("4WD" if bool(dt.get("four_wd", false)) else "2WD")
		b_dm.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b_dm.custom_minimum_size = Vector2(0, 36)
		b_dm.disabled = not bool(dt.get("switch_drive", false))
		_style_btn(b_dm, Color(0.14, 0.19, 0.26, 0.95), Color(0.22, 0.30, 0.40, 1.0), 8, 11)
		b_dm.pressed.connect(func(): drivetrain_action.emit("drive_mode"))
		grid.add_child(b_dm)
		if bool(dt.get("has_low_range", false)):
			var b_rg := Button.new()
			b_rg.text = "RANGE: %s" % ("HIGH" if is_equal_approx(float(dt.get("ratio", 1.0)), 1.0) else "LOW")
			b_rg.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b_rg.custom_minimum_size = Vector2(0, 36)
			b_rg.disabled = not bool(dt.get("switch_range", false))
			_style_btn(b_rg, Color(0.14, 0.19, 0.26, 0.95), Color(0.22, 0.30, 0.40, 1.0), 8, 11)
			b_rg.pressed.connect(func(): drivetrain_action.emit("drive_range"))
			grid.add_child(b_rg)

	var wmodes: PackedStringArray = dt.get("wheel_modes", PackedStringArray())
	if not wmodes.is_empty():
		var b_wd := Button.new()
		b_wd.text = "WHEEL DIFF: %s" % str(wmodes[0]).to_upper()
		b_wd.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b_wd.custom_minimum_size = Vector2(0, 36)
		b_wd.disabled = not bool(dt.get("switch_wheels", false))
		_style_btn(b_wd, Color(0.14, 0.19, 0.26, 0.95), Color(0.22, 0.30, 0.40, 1.0), 8, 11)
		b_wd.pressed.connect(func(): drivetrain_action.emit("drive_wheels"))
		grid.add_child(b_wd)

	var amodes: PackedStringArray = dt.get("axle_modes", PackedStringArray())
	if not amodes.is_empty():
		var b_ad := Button.new()
		b_ad.text = "CENTER DIFF: %s" % str(amodes[0]).to_upper()
		b_ad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b_ad.custom_minimum_size = Vector2(0, 36)
		b_ad.disabled = not bool(dt.get("switch_axles", false))
		_style_btn(b_ad, Color(0.14, 0.19, 0.26, 0.95), Color(0.22, 0.30, 0.40, 1.0), 8, 11)
		b_ad.pressed.connect(func(): drivetrain_action.emit("drive_axles"))
		grid.add_child(b_ad)
	for aid in ["tc", "abs"]:
		var b := Button.new()
		b.name = "BtnAid_" + aid
		b.text = "%s: %s" % [aid.to_upper(), Loc.t("ON", "ВКЛ") if dt.get(aid, false) else Loc.t("OFF", "ВЫКЛ")]
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.custom_minimum_size = Vector2(0, 36)
		b.disabled = not bool(dt.get("switch_" + aid, false))
		_style_btn(b, Color(0.14, 0.19, 0.26, 0.95), Color(0.22, 0.30, 0.40, 1.0), 8, 11)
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

func _rebuild_skins(skins: Array, active: String, skin_dir: String) -> void:
	for ch in _skins_box.get_children():
		ch.queue_free()
	_skin_buttons.clear()
	_skins_box.visible = not skins.is_empty()
	if skins.is_empty():
		if _paint_mode == "none":
			_refresh_paint_mode("no_body_material")
		return
	var ru := Loc.is_ru()
	var hdr := Label.new()
	hdr.text = "СКИНЫ" if ru else "SKINS"
	hdr.add_theme_font_size_override("font_size", 11)
	hdr.add_theme_color_override("font_color", Color(0.65, 0.72, 0.80))
	_skins_box.add_child(hdr)
	var entries: Array = [{"name": "", "label": "Заводской" if ru else "Factory", "preview": "", "description": ""}]
	for sk in skins:
		if sk is Dictionary:
			entries.append({"name": str(sk.get("name", "")), "label": str(sk.get("name", "")), "preview": str(sk.get("preview", "")), "description": str(sk.get("description", ""))})
	for e in entries:
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 6)
		_skins_box.add_child(row)
		var prev_rel := str(e["preview"])
		if not prev_rel.is_empty() and not skin_dir.is_empty():
			var img := Image.load_from_file(skin_dir.path_join(prev_rel)) if FileAccess.file_exists(skin_dir.path_join(prev_rel)) else null
			if img != null:
				var tr := TextureRect.new()
				tr.texture = ImageTexture.create_from_image(img)
				tr.custom_minimum_size = Vector2(56, 40)
				tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
				tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
				tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
				row.add_child(tr)
		var b := Button.new()
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.custom_minimum_size = Vector2(0, 40)
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		b.tooltip_text = str(e["description"])
		var nm := str(e["name"])
		var is_act := nm.to_lower() == active.to_lower()
		b.text = ("●  " if is_act else "    ") + str(e["label"])
		if is_act:
			_style_btn(b, Color(0.92, 0.42, 0.14, 0.94), Color(0.98, 0.48, 0.20, 1.0), 8, 12)
		else:
			_style_btn(b, Color(0.13, 0.16, 0.22, 0.92), Color(0.21, 0.26, 0.34, 1.0), 8, 12)
		b.pressed.connect(func(): skin_selected.emit(nm))
		row.add_child(b)
		_skin_buttons[nm.to_lower()] = b
	if _paint_mode == "none":
		_refresh_paint_mode("no_body_material")
