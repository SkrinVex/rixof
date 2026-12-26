extends Control
class_name ThemePickerOverlay

## First-launch & on-demand visual UI theme picker for Rixof.
## Shows all curated matte themes (Graphite default, OLED Black, Cobalt, Emerald,
## Crimson, Rally Sand) with live mini-UI previews and applies the chosen theme
## in real time to the menu behind it.

signal theme_previewed(theme_id: String)
signal theme_confirmed(theme_id: String)

var _selected_id: String = "graphite"
var _initial_id: String = "graphite"
var _first_launch: bool = true
var _scrim: ColorRect = null
var _card: PanelContainer = null
var _title_lbl: Label = null
var _sub_lbl: Label = null
var _grid: GridContainer = null
var _cancel_btn: Button = null
var _confirm_btn: Button = null
var _theme_cards: Dictionary = {}

func _ready() -> void:
	name = "ThemePickerOverlay"
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	visible = false
	_build_ui()

func open(initial_theme_id: String = "graphite", first_launch: bool = true) -> void:
	_initial_id = initial_theme_id if not initial_theme_id.is_empty() else RixofUI.current_theme_id
	_selected_id = _initial_id
	_first_launch = first_launch
	_refresh_visuals()
	visible = true
	move_to_front()

func close_without_saving() -> void:
	visible = false
	if _selected_id != _initial_id:
		_selected_id = _initial_id
		RixofUI.apply_theme(_initial_id)
		theme_previewed.emit(_initial_id)

func _input(event: InputEvent) -> void:
	if not visible or _first_launch:
		return
	if event is InputEventKey and (event as InputEventKey).pressed and (event as InputEventKey).keycode == KEY_ESCAPE:
		close_without_saving()
		get_viewport().set_input_as_handled()

func _build_ui() -> void:
	_scrim = ColorRect.new()
	_scrim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_scrim.color = Color(0.03, 0.035, 0.045, 0.62)
	add_child(_scrim)

	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	margin.add_theme_constant_override("margin_left", 28)
	margin.add_theme_constant_override("margin_right", 28)
	margin.add_theme_constant_override("margin_top", 24)
	margin.add_theme_constant_override("margin_bottom", 24)
	add_child(margin)

	var center := CenterContainer.new()
	center.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	center.size_flags_vertical = Control.SIZE_EXPAND_FILL
	margin.add_child(center)

	_card = PanelContainer.new()
	_card.custom_minimum_size = Vector2(780, 0)
	center.add_child(_card)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 18)
	_card.add_child(vb)

	var head := VBoxContainer.new()
	head.add_theme_constant_override("separation", 4)
	vb.add_child(head)

	_title_lbl = Label.new()
	_title_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 24)
	head.add_child(_title_lbl)

	_sub_lbl = Label.new()
	_sub_lbl.add_theme_font_override("font", RixofUI.ui_font())
	_sub_lbl.add_theme_font_size_override("font_size", 14)
	head.add_child(_sub_lbl)

	_grid = GridContainer.new()
	_grid.columns = 3
	_grid.add_theme_constant_override("h_separation", 14)
	_grid.add_theme_constant_override("v_separation", 14)
	vb.add_child(_grid)

	for td: Dictionary in RixofUI.THEMES:
		var tid := str(td["id"])
		var cell := _make_theme_card(td)
		_grid.add_child(cell)
		_theme_cards[tid] = cell

	var foot := HBoxContainer.new()
	foot.alignment = BoxContainer.ALIGNMENT_END
	foot.add_theme_constant_override("separation", 12)
	vb.add_child(foot)

	_cancel_btn = Button.new()
	_cancel_btn.custom_minimum_size = Vector2(140, 48)
	_cancel_btn.add_theme_font_size_override("font_size", 14)
	_cancel_btn.pressed.connect(close_without_saving)
	foot.add_child(_cancel_btn)

	_confirm_btn = Button.new()
	_confirm_btn.custom_minimum_size = Vector2(210, 48)
	_confirm_btn.add_theme_font_size_override("font_size", 15)
	_confirm_btn.pressed.connect(_on_confirm_pressed)
	foot.add_child(_confirm_btn)

	_refresh_visuals()

func _make_theme_card(td: Dictionary) -> PanelContainer:
	var tid := str(td["id"])
	var card := PanelContainer.new()
	card.custom_minimum_size = Vector2(232, 146)
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var vb := VBoxContainer.new()
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_theme_constant_override("separation", 8)
	card.add_child(vb)

	# Mini interactive UI preview canvas inside each theme card
	var prev := Control.new()
	prev.name = "MiniPreview"
	prev.custom_minimum_size = Vector2(0, 74)
	prev.mouse_filter = Control.MOUSE_FILTER_IGNORE
	prev.set_meta("theme_def", td)
	prev.draw.connect(func(): _draw_mini_preview(prev, td))
	vb.add_child(prev)

	var text_row := HBoxContainer.new()
	text_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	text_row.add_theme_constant_override("separation", 8)
	vb.add_child(text_row)

	var labels := VBoxContainer.new()
	labels.mouse_filter = Control.MOUSE_FILTER_IGNORE
	labels.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	labels.add_theme_constant_override("separation", 1)
	text_row.add_child(labels)

	var title := Label.new()
	title.name = "NameLbl"
	title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title.add_theme_font_override("font", RixofUI.ui_bold_font())
	title.add_theme_font_size_override("font_size", 15)
	labels.add_child(title)

	var desc := Label.new()
	desc.name = "DescLbl"
	desc.mouse_filter = Control.MOUSE_FILTER_IGNORE
	desc.add_theme_font_override("font", RixofUI.ui_font())
	desc.add_theme_font_size_override("font_size", 11)
	desc.clip_text = true
	labels.add_child(desc)

	var badge := Label.new()
	badge.name = "ActiveDot"
	badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	badge.custom_minimum_size = Vector2(26, 26)
	badge.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	badge.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	badge.add_theme_font_override("font", RixofUI.ui_bold_font())
	badge.add_theme_font_size_override("font_size", 15)
	text_row.add_child(badge)

	var hit := Button.new()
	hit.name = "HitBtn"
	hit.flat = true
	hit.set_anchors_preset(Control.PRESET_FULL_RECT)
	hit.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	var empty := StyleBoxEmpty.new()
	hit.add_theme_stylebox_override("normal", empty)
	hit.add_theme_stylebox_override("hover", RixofUI.box(Color(1.0, 1.0, 1.0, 0.05), 14, 0, 0, 0, 0))
	hit.add_theme_stylebox_override("pressed", RixofUI.box(Color(1.0, 1.0, 1.0, 0.09), 14, 0, 0, 0, 0))
	hit.add_theme_stylebox_override("focus", empty)
	hit.pressed.connect(func(): _select_theme(tid))
	card.add_child(hit)

	return card

func _draw_mini_preview(ctrl: Control, td: Dictionary) -> void:
	var s := ctrl.size
	if s.x < 20.0 or s.y < 20.0:
		return
	var c_bg: Color = td["graphite"]
	var c_surf: Color = td["asphalt"]
	var c_card: Color = td["card"]
	var c_acc: Color = td["accent"]
	var c_txt: Color = td["text"]
	var c_mut: Color = td["text_muted"]

	# Mini screen backdrop
	ctrl.draw_style_box(RixofUI.box(c_bg, 10, 0, 0, 0, 0), Rect2(Vector2.ZERO, s))
	# Mini left sidebar
	var sb_w := s.x * 0.36
	ctrl.draw_style_box(RixofUI.box_corners(c_surf, 10, 0, 0, 10, 0, 0, 0, 0), Rect2(0.0, 0.0, sb_w, s.y))
	# Mini accent CTA button in sidebar
	ctrl.draw_style_box(RixofUI.box(c_acc, 5, 0, 0, 0, 0), Rect2(8.0, 12.0, sb_w - 16.0, 14.0))
	# Mini menu items
	ctrl.draw_style_box(RixofUI.box(c_card, 4, 0, 0, 0, 0), Rect2(8.0, 32.0, sb_w - 16.0, 10.0))
	ctrl.draw_style_box(RixofUI.box(c_card, 4, 0, 0, 0, 0), Rect2(8.0, 46.0, sb_w - 16.0, 10.0))

	# Mini top-right HUD capsule
	var pill_w := s.x * 0.34
	ctrl.draw_style_box(RixofUI.box(c_surf, 7, 0, 0, 0, 0), Rect2(s.x - pill_w - 8.0, 8.0, pill_w, 16.0))
	ctrl.draw_circle(Vector2(s.x - pill_w + 2.0, 16.0), 4.0, c_acc)
	ctrl.draw_circle(Vector2(s.x - pill_w + 15.0, 16.0), 3.0, c_txt)
	ctrl.draw_circle(Vector2(s.x - pill_w + 27.0, 16.0), 3.0, c_mut)

	# Mini speedometer pill bottom-right with curved RPM accent arc
	var spd_w := s.x * 0.44
	var spd_r := Rect2(s.x - spd_w - 8.0, s.y - 28.0, spd_w, 20.0)
	ctrl.draw_style_box(RixofUI.box(c_surf, 7, 0, 0, 0, 0), spd_r)
	ctrl.draw_line(Vector2(spd_r.position.x + 8.0, spd_r.position.y + 10.0), Vector2(spd_r.position.x + 28.0, spd_r.position.y + 10.0), c_txt, 3.0, true)
	ctrl.draw_line(Vector2(spd_r.position.x + 36.0, spd_r.position.y + 10.0), Vector2(spd_r.end.x - 8.0, spd_r.position.y + 10.0), c_acc, 3.0, true)

func _select_theme(theme_id: String) -> void:
	_selected_id = theme_id
	RixofUI.apply_theme(_selected_id)
	theme_previewed.emit(_selected_id)
	_refresh_visuals()

func _on_confirm_pressed() -> void:
	RixofUI.apply_theme(_selected_id)
	visible = false
	theme_confirmed.emit(_selected_id)

func _refresh_visuals() -> void:
	if _card == null:
		return
	RixofUI.style_panel(_card, RixofUI.graphite(0.98), 22, 26, 24)
	_title_lbl.text = Loc.t("CHOOSE INTERFACE THEME", "ВЫБЕРИТЕ ТЕМУ ИНТЕРФЕЙСА")
	_title_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	_sub_lbl.text = Loc.t("You can change the theme anytime in Settings -> Graphics", "Тему можно изменить в любой момент в Настройках -> Графика")
	_sub_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)

	for td: Dictionary in RixofUI.THEMES:
		var tid := str(td["id"])
		var card := _theme_cards.get(tid) as PanelContainer
		if card == null:
			continue
		var sel := (tid == _selected_id)
		var bg := RixofUI.COL_ASPHALT_HOVER if sel else RixofUI.card(0.96)
		var sb := RixofUI.box(bg, 16, 12, 12, 12, 12)
		card.add_theme_stylebox_override("panel", sb)

		var name_lbl := card.find_child("NameLbl", true, false) as Label
		var desc_lbl := card.find_child("DescLbl", true, false) as Label
		var dot_lbl := card.find_child("ActiveDot", true, false) as Label
		var prev := card.find_child("MiniPreview", true, false) as Control
		if name_lbl != null:
			name_lbl.text = str(td["name_ru"]) if Loc.is_ru() else str(td["name_en"])
			name_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
		if desc_lbl != null:
			desc_lbl.text = str(td["desc_ru"]) if Loc.is_ru() else str(td["desc_en"])
			desc_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		if dot_lbl != null:
			dot_lbl.text = "✓" if sel else ""
			dot_lbl.add_theme_color_override("font_color", td["text_dark"] if sel else td["accent"])
			dot_lbl.add_theme_stylebox_override("normal", RixofUI.box(td["accent"], 13, 0, 0, 0, 0) if sel else StyleBoxEmpty.new())
		if prev != null:
			prev.queue_redraw()

	if _cancel_btn != null:
		_cancel_btn.visible = not _first_launch
		_cancel_btn.text = Loc.t("CANCEL", "ОТМЕНА")
		RixofUI.style_button(_cancel_btn, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 14, 18, 10)
	_confirm_btn.text = Loc.t("CONTINUE", "ПРОДОЛЖИТЬ") if _first_launch else Loc.t("APPLY", "ПРИМЕНИТЬ")
	RixofUI.style_accent_button(_confirm_btn, 14, 24, 12)
	RixofUI.attach_chevron(_confirm_btn, RixofUI.COL_TEXT_DARK, true)
