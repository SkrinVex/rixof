extends HBoxContainer
## Map selector row: MODE [FREE ROAM | MISSIONS]. Applied on LOAD & DRIVE; free roam shows
## no mission markers or HUD at all.

var main: Node
var missions := false
var _lbl: Label
var _btn_free: Button
var _btn_missions: Button
var _hint: Label


func setup(m: Node) -> void:
	main = m
	name = "ModeRow"
	add_theme_constant_override("separation", 10)
	_lbl = Label.new()
	_lbl.custom_minimum_size = Vector2(76, 0)
	_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	_lbl.add_theme_font_size_override("font_size", 13)
	_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	add_child(_lbl)
	_btn_free = _make_button("BtnModeFree", func(): _pick(false))
	_btn_free.custom_minimum_size = Vector2(186, 46)
	_btn_missions = _make_button("BtnModeMissions", func(): _pick(true))
	_btn_missions.custom_minimum_size = Vector2(160, 46)
	_hint = Label.new()
	_hint.add_theme_font_size_override("font_size", 13)
	_hint.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	_hint.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint.max_lines_visible = 2
	add_child(_hint)
	missions = bool(main.missions_mode)
	refresh()


func _make_button(n: String, cb: Callable) -> Button:
	var b := Button.new()
	b.name = n
	b.custom_minimum_size = Vector2(140, 46)
	b.add_theme_font_override("font", RixofUI.ui_bold_font())
	b.add_theme_font_size_override("font_size", 14)
	b.focus_mode = Control.FOCUS_NONE
	b.pressed.connect(cb)
	add_child(b)
	return b


func _pick(on: bool) -> void:
	missions = on
	refresh()


func refresh() -> void:
	_lbl.text = Loc.t("MODE", "РЕЖИМ")
	_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	_btn_free.text = Loc.t("FREE ROAM", "СВОБОДНАЯ ЕЗДА")
	_btn_missions.text = Loc.t("MISSIONS", "ЗАДАНИЯ")
	_style(_btn_free, not missions)
	_style(_btn_missions, missions)
	_hint.text = Loc.t("Checkpoint sprint, drift, hill climb and more on any map", "Спринт, дрифт, подъём на вершину и др. на любой карте") if missions else Loc.t("Open sandbox driving, building & experiments", "Свободная езда, редактор мира и эксперименты")
	_hint.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)


func _style(b: Button, active: bool) -> void:
	RixofUI.style_pill_tab(b, active, 14, 16, 8)
