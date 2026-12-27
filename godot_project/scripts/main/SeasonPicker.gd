extends HBoxContainer
## Map selector row: SEASON [SUMMER | WINTER]   WEATHER   SNOW DEPTH.
## The season is a choice for the map about to be loaded: it is applied on LOAD & DRIVE
## (Main._load_map_and_play), so backing out of the selector changes nothing.

var main: Node
var winter := false
var depth_level := 2
var _lbl: Label
var _btn_summer: Button
var _btn_winter: Button
var _btn_weather: Button
var _btn_depth: Button
var _hint: Label


func setup(m: Node) -> void:
	main = m
	name = "SeasonRow"
	add_theme_constant_override("separation", 10)
	_lbl = Label.new()
	_lbl.custom_minimum_size = Vector2(76, 0)
	_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	_lbl.add_theme_font_size_override("font_size", 13)
	_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	add_child(_lbl)
	_btn_summer = _make_button("BtnSeasonSummer", func(): _pick(false))
	_btn_summer.custom_minimum_size = Vector2(124, 46)
	_btn_winter = _make_button("BtnSeasonWinter", func(): _pick(true))
	_btn_winter.custom_minimum_size = Vector2(170, 46)
	_btn_winter.alignment = HORIZONTAL_ALIGNMENT_LEFT
	main._attach_beta_badge(_btn_winter, "BETA")
	add_child(RixofUI.make_vsep())
	_btn_weather = _make_button("BtnWeather", func(): Main.WEATHER_PANEL_SCRIPT.window(main))
	main.weather.changed.connect(func():
		winter = bool(main.winter_mode) if is_visible_in_tree() and main.active_modal != null else winter
		refresh())
	_btn_depth = _make_button("BtnSnowDepth", func():
		depth_level = (depth_level + 1) % 4
		refresh()
	)
	_hint = Label.new()
	_hint.add_theme_font_size_override("font_size", 12)
	_hint.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	_hint.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint.max_lines_visible = 2
	add_child(_hint)


func _make_button(n: String, cb: Callable) -> Button:
	var b := Button.new()
	b.name = n
	b.custom_minimum_size = Vector2(120, 46)
	b.add_theme_font_override("font", RixofUI.ui_bold_font())
	b.add_theme_font_size_override("font_size", 14)
	b.focus_mode = Control.FOCUS_NONE
	b.pressed.connect(cb)
	add_child(b)
	return b


## The selector opened: start from the season the game is currently in.
func sync_from_game() -> void:
	winter = bool(main.winter_mode)
	depth_level = int(main.snow_depth_level)
	refresh()


func _pick(w: bool) -> void:
	winter = w
	refresh()


func refresh() -> void:
	_lbl.text = Loc.t("SEASON", "СЕЗОН")
	_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	_btn_summer.text = Loc.t("SUMMER", "ЛЕТО")
	_btn_winter.text = Loc.t("WINTER", "ЗИМА")
	_style(_btn_summer, not winter)
	_style(_btn_winter, winter)
	_btn_weather.text = main.weather_label()
	_btn_weather.custom_minimum_size = Vector2(210, 46)
	_btn_depth.text = main.snow_depth_label(depth_level)
	_btn_depth.visible = winter
	_btn_depth.custom_minimum_size = Vector2(186, 46)
	_style(_btn_depth, false)
	_hint.text = Loc.t("Procedural snow on any map", "Процедурный снег на любой карте") if winter else ""
	_hint.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	_style(_btn_weather, false)


func _style(b: Button, active: bool) -> void:
	RixofUI.style_pill_tab(b, active, 14, 16, 8)
