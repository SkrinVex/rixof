extends RefCounted
## Settings screen construction and labels: display/graphics controls, PC controls tab,
## analog pedals options, profiler overlay, Lite-physics prompt, settings tabs and scrolling.
## Functions moved out of Main.gd verbatim; Main keeps thin forwarding stubs with the same names.
## All scene state still lives on Main and is accessed through `main`.

var main: Main
var _smoke_hint: Label
var _screen_row: HBoxContainer = null
var _studio_built: bool = false
var _organized: bool = false
var _nav_rail: PanelContainer = null
var _nav_eyebrow: Label = null
var _nav_heading: Label = null
var _nav_list: VBoxContainer = null
var _content_title: Label = null
var _content_subtitle: Label = null
var _content_badge: PanelContainer = null
var _content_badge_lbl: Label = null
var _slider_cards: Array[PanelContainer] = []
var _inline_card_rows: Array[Control] = []
var _keycap_pills: Array[PanelContainer] = []
var _keycap_labels: Array[Label] = []
var _control_cards: Array[PanelContainer] = []
var _sec_headers: Array = [] # Array of [Label, en_str, ru_str]


func _init(m: Main) -> void:
	main = m



## One button of a row where exactly one is chosen.
func _choice(group: ButtonGroup) -> Button:
	var button := Button.new()
	button.toggle_mode = true
	button.button_group = group
	button.custom_minimum_size.y = 42
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.add_theme_font_size_override("font_size", 13)
	main._style_button(button, RixofUI.COL_CARD, RixofUI.COL_ASPHALT_HOVER, 12, 10, 6)
	var selected := RixofUI.box(RixofUI.COL_ACCENT, 12, 10, 10, 6, 6)
	button.add_theme_stylebox_override("pressed", selected)
	button.add_theme_stylebox_override("hover_pressed", selected)
	button.add_theme_color_override("font_pressed_color", RixofUI.COL_TEXT_DARK)
	button.add_theme_color_override("font_hover_pressed_color", RixofUI.COL_TEXT_DARK)
	return button


## In a window or on the whole screen: on a computer only, at the top of the graphics page.
func _build_screen_mode() -> void:
	_screen_row = HBoxContainer.new()
	_screen_row.name = "ScreenMode"
	_screen_row.add_theme_constant_override("separation", 8)
	var title := Label.new()
	title.name = "Title"
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.add_theme_font_size_override("font_size", 13)
	title.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	_screen_row.add_child(title)
	var group := ButtonGroup.new()
	for full: bool in [false, true]:
		var button := _choice(group)
		button.name = "FullScreen" if full else "Windowed"
		button.size_flags_horizontal = Control.SIZE_FILL
		button.custom_minimum_size = Vector2(146, 36)
		button.pressed.connect(func():
			Main.SCREEN_MODE.set_full(full)
			refresh_screen_mode()
		)
		_screen_row.add_child(button)
	main.tab_graphics.add_child(_screen_row)
	main.tab_graphics.move_child(_screen_row, 0)
	refresh_screen_mode()


func refresh_screen_mode() -> void:
	if _screen_row == null:
		return
	_screen_row.visible = main._is_desktop_platform()
	_screen_row.get_node("Title").text = Loc.t("DISPLAY (F11)", "ЭКРАН (F11)")
	var full: bool = Main.SCREEN_MODE.is_full()
	for button: Button in [_screen_row.get_node("Windowed"), _screen_row.get_node("FullScreen")]:
		var on := (button.name == &"FullScreen") == full
		button.text = Loc.t("FULL SCREEN", "ПОЛНЫЙ ЭКРАН") if button.name == &"FullScreen" else Loc.t("WINDOW", "В ОКНЕ")
		button.set_pressed_no_signal(on)


func _build_display_controls() -> void:
	main._apply_frame_limit()
	main.btn_frame_limit = Button.new()
	main.btn_frame_limit.name = "BtnFrameLimit"
	main.btn_frame_limit.custom_minimum_size = Vector2(0, 44)
	main.btn_frame_limit.add_theme_font_size_override("font_size", 14)
	main.btn_frame_limit.text = main._frame_limit_label()
	main._style_button(main.btn_frame_limit, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
	main.btn_frame_limit.pressed.connect(func():
		var idx := Main.FRAME_LIMITS.find(main.frame_limit)
		main.frame_limit = Main.FRAME_LIMITS[(idx + 1) % Main.FRAME_LIMITS.size()]
		main._apply_frame_limit()
		main._save_persistent_settings()
		_refresh_settings_labels()
	)
	main.tab_graphics.add_child(main.btn_frame_limit)
	_build_screen_mode()
	main.sim_node.set_physics_detail(main.physics_detail)
	var row := HBoxContainer.new()
	row.name = "PhysicsDetail"
	row.add_theme_constant_override("separation", 8)
	main.tab_gameplay.add_child(row)
	var title := Label.new()
	title.text = "PHYSICS"
	title.add_theme_font_size_override("font_size", 13)
	title.add_theme_color_override("font_color", Color(0.84, 0.88, 0.94))
	row.add_child(title)
	var hint := Label.new()
	hint.text = Main.PHYSICS_HINTS[main.physics_detail]
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_font_size_override("font_size", 12)
	hint.add_theme_color_override("font_color", Color(0.66, 0.72, 0.80))
	main.tab_gameplay.add_child(hint)
	main._physics_mode_hint = hint
	main._physics_mode_buttons.clear()
	var group := ButtonGroup.new()
	for i in Main.PHYSICS_MODES.size():
		var button := _choice(group)
		button.name = Main.PHYSICS_MODES[i]
		button.text = Main.PHYSICS_MODES[i].to_upper()
		button.button_pressed = i == main.physics_detail
		button.pressed.connect(func():
			main.set_physics_mode(i)
		)
		if i == 1:
			main._attach_beta_badge(button, "BETA")
		row.add_child(button)
		main._physics_mode_buttons.append(button)
	# Screen Edge Margin / Android Corner Gesture Safe Inset row
	var edge_row := HBoxContainer.new()
	edge_row.name = "EdgeMarginRow"
	edge_row.add_theme_constant_override("separation", 8)
	var edge_title := Label.new()
	edge_title.name = "LblEdgeMarginTitle"
	edge_title.text = "SCREEN EDGE MARGIN"
	edge_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	edge_title.add_theme_font_size_override("font_size", 13)
	edge_title.add_theme_color_override("font_color", Color(0.84, 0.88, 0.94))
	edge_row.add_child(edge_title)
	var btn_em_m := Button.new()
	btn_em_m.name = "BtnEdgeMarginDown"
	btn_em_m.text = "−"
	btn_em_m.custom_minimum_size = Vector2(46, 40)
	main._style_button(btn_em_m, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
	btn_em_m.pressed.connect(func():
		main.hud_edge_margin = clampf(snappedf(main.hud_edge_margin - 8.0, 4.0), 0.0, 80.0)
		main._apply_hud_scale()
		main._save_persistent_settings()
		_refresh_settings_labels()
	)
	edge_row.add_child(btn_em_m)
	main._edge_margin_lbl = Label.new()
	main._edge_margin_lbl.name = "LblEdgeMarginVal"
	main._edge_margin_lbl.custom_minimum_size = Vector2(58, 0)
	main._edge_margin_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	main._edge_margin_lbl.add_theme_font_size_override("font_size", 13)
	main._edge_margin_lbl.add_theme_color_override("font_color", Color(0.96, 0.72, 0.28))
	edge_row.add_child(main._edge_margin_lbl)
	var btn_em_p := Button.new()
	btn_em_p.name = "BtnEdgeMarginUp"
	btn_em_p.text = "+"
	btn_em_p.custom_minimum_size = Vector2(46, 40)
	main._style_button(btn_em_p, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
	btn_em_p.pressed.connect(func():
		main.hud_edge_margin = clampf(snappedf(main.hud_edge_margin + 8.0, 4.0), 0.0, 80.0)
		main._apply_hud_scale()
		main._save_persistent_settings()
		_refresh_settings_labels()
	)
	edge_row.add_child(btn_em_p)
	main.tab_gameplay.add_child(edge_row)

	var edit := Button.new()
	edit.name = "BtnAdjustGauges"
	edit.text = "HUD & WIDGET DESIGNER"
	edit.custom_minimum_size = Vector2(0, 44)
	edit.add_theme_font_size_override("font_size", 14)
	main._style_button(edit, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
	edit.pressed.connect(func(): main._open_gauge_editor(true))
	main.tab_gameplay.add_child(edit)
	main.btn_gauge_editor = edit
	_build_replay_length()
	_build_lite_physics_prompt()


func _build_replay_length() -> void:
	var row := HBoxContainer.new()
	row.name = "ReplayLength"
	row.add_theme_constant_override("separation", 10)
	main.tab_gameplay.add_child(row)
	var title := Label.new()
	title.text = Loc.t("REPLAY LENGTH", "ДЛИНА ПОВТОРА")
	title.add_theme_font_size_override("font_size", 13)
	title.add_theme_color_override("font_color", Color(0.84, 0.88, 0.94))
	row.add_child(title)
	var slider := HSlider.new()
	slider.name = "Slider"
	RixofUI.style_slider(slider)
	slider.min_value = main.replay.LENGTHS.x
	slider.max_value = main.replay.LENGTHS.y
	slider.step = 15
	slider.value = main.replay.length
	slider.custom_minimum_size.y = 40
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(slider)
	var value := Label.new()
	value.name = "Value"
	value.text = main.replay.length_text()
	value.custom_minimum_size.x = 84
	value.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	value.add_theme_font_size_override("font_size", 13)
	value.add_theme_color_override("font_color", Color(0.96, 0.72, 0.28))
	row.add_child(value)
	slider.value_changed.connect(func(v: float):
		main.replay.length = int(v)
		value.text = main.replay.length_text()
		main._save_persistent_settings()
	)

func _build_lite_physics_prompt() -> void:
	if main._lite_prompt_panel != null and is_instance_valid(main._lite_prompt_panel):
		return
	var ui_layer := main.get_node_or_null("UILayer")
	if ui_layer == null:
		return
	var p := PanelContainer.new()
	p.name = "LitePhysicsPrompt"
	p.visible = false
	p.anchor_left = 0.5
	p.anchor_top = 0.5
	p.anchor_right = 0.5
	p.anchor_bottom = 0.5
	p.offset_left = -215.0
	p.offset_top = -112.0
	p.offset_right = 215.0
	p.offset_bottom = 112.0
	main._style_panel(p, Color(0.07, 0.09, 0.12, 0.96), Color(0.26, 0.31, 0.39, 0.78), 14, 22, 18, 1)
	ui_layer.add_child(p)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	p.add_child(vb)

	var hdr := Label.new()
	hdr.text = "LOW FPS DETECTED"
	hdr.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hdr.add_theme_font_size_override("font_size", 16)
	hdr.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0))
	vb.add_child(hdr)

	var body := Label.new()
	body.text = "Switch to LITE (BETA) physics (120 Hz rigid + minimal damage) for smoother 60 FPS on this device?\nMultiplayer Cross-Play stays 100% compatible."
	body.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body.add_theme_font_size_override("font_size", 13)
	body.add_theme_color_override("font_color", Color(0.76, 0.81, 0.88))
	vb.add_child(body)

	var btn_row := HBoxContainer.new()
	btn_row.add_theme_constant_override("separation", 10)
	vb.add_child(btn_row)

	var btn_lite := Button.new()
	btn_lite.name = "BtnSwitchLite"
	btn_lite.text = "SWITCH TO LITE"
	btn_lite.custom_minimum_size = Vector2(0, 44)
	btn_lite.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_lite.add_theme_font_size_override("font_size", 13)
	main._style_button(btn_lite, Color(0.86, 0.35, 0.09, 0.96), Color(0.95, 0.43, 0.15, 1.0), 8)
	btn_lite.pressed.connect(func():
		p.visible = false
		main.lite_prompt_dismissed = true
		main.set_physics_mode(1)
		main._show_hud_toast("LITE PHYSICS ENABLED")
	)
	btn_row.add_child(btn_lite)

	var btn_keep := Button.new()
	btn_keep.name = "BtnKeepFull"
	btn_keep.text = "KEEP FULL"
	btn_keep.custom_minimum_size = Vector2(0, 44)
	btn_keep.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_keep.add_theme_font_size_override("font_size", 13)
	main._style_button(btn_keep, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
	btn_keep.pressed.connect(func():
		p.visible = false
		main.lite_prompt_dismissed = true
		main._save_persistent_settings()
	)
	btn_row.add_child(btn_keep)

	main._lite_prompt_panel = p

func _build_pc_controls_tab() -> void:
	var tabs_bar := main.settings_panel.get_node_or_null("VBox/TabsBar") as HBoxContainer
	var settings_vbox := main.settings_panel.get_node_or_null("VBox") as VBoxContainer
	if tabs_bar == null or settings_vbox == null:
		return

	var neutral := Color(0.13, 0.16, 0.21, 0.90)
	var neutral_h := Color(0.19, 0.23, 0.30, 0.96)

	main.btn_tab_controls = Button.new()
	main.btn_tab_controls.name = "BtnTabControls"
	main.btn_tab_controls.text = "PC CONTROLS"
	main.btn_tab_controls.custom_minimum_size = Vector2(0, 38)
	main.btn_tab_controls.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	main.btn_tab_controls.add_theme_font_size_override("font_size", 12)
	main.btn_tab_controls.visible = main._is_desktop_platform()
	main._style_button(main.btn_tab_controls, neutral, neutral_h, 8)
	main.btn_tab_controls.pressed.connect(func(): _select_settings_tab(4))
	tabs_bar.add_child(main.btn_tab_controls)

	main.tab_controls = ScrollContainer.new()
	main.tab_controls.name = "TabControls"
	main.tab_controls.visible = false
	main.tab_controls.size_flags_vertical = Control.SIZE_EXPAND_FILL
	main.tab_controls.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	settings_vbox.add_child(main.tab_controls)
	settings_vbox.move_child(main.tab_controls, main.settings_back_btn.get_index())

	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 10)
	main.tab_controls.add_child(vb)

	var hdr := Label.new()
	hdr.text = "KEYBOARD & MOUSE"
	hdr.add_theme_font_size_override("font_size", 13)
	hdr.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
	vb.add_child(hdr)

	# Keyboard steering response: FAST = the mobile response (quick to full lock at any speed,
	# centres on release); CLASSIC = original Rigs of Rods (slow at speed, centres while held).
	main.btn_kb_steer_mode = Button.new()
	main.btn_kb_steer_mode.name = "BtnKbSteerMode"
	main.btn_kb_steer_mode.custom_minimum_size = Vector2(0, 44)
	main.btn_kb_steer_mode.add_theme_font_size_override("font_size", 14)
	main._style_button(main.btn_kb_steer_mode, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
	main.btn_kb_steer_mode.pressed.connect(func():
		main.kb_steer_fast = not main.kb_steer_fast
		main._save_persistent_settings()
		_refresh_settings_labels()
	)
	vb.add_child(main.btn_kb_steer_mode)
	var kb_hint := Label.new()
	RixofUI.bind_loc(kb_hint,
		"FAST: full lock in well under a second at any speed, like the touch controls. CLASSIC: original Rigs of Rods — slower at speed, the wheel pulls back to centre while a key is held. Speed of both: STEERING SENSITIVITY.",
		"БЫСТРЫЙ: полный поворот меньше чем за секунду на любой скорости, как на телефоне. КЛАССИКА: как в Rigs of Rods — на скорости руль поворачивается медленно и тянется к центру, даже пока держишь клавишу. Скорость обоих — «Чувствительность руля».")
	kb_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	kb_hint.add_theme_font_size_override("font_size", 12)
	kb_hint.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	vb.add_child(kb_hint)

	main.btn_pc_touch_hud = Button.new()
	main.btn_pc_touch_hud.name = "BtnPcTouchHud"
	main.btn_pc_touch_hud.custom_minimum_size = Vector2(0, 42)
	main.btn_pc_touch_hud.add_theme_font_size_override("font_size", 13)
	main._style_button(main.btn_pc_touch_hud, Color(0.16, 0.19, 0.25, 0.92), Color(0.23, 0.28, 0.36, 0.98), 8)
	main.btn_pc_touch_hud.pressed.connect(func():
		main.pc_show_touch_hud = not main.pc_show_touch_hud
		main._save_persistent_settings()
		_refresh_pc_controls_labels()
		main._update_touch_controls_visibility()
	)
	vb.add_child(main.btn_pc_touch_hud)

	var guide_holder := VBoxContainer.new()
	guide_holder.name = "ControlsGuideHolder"
	guide_holder.add_theme_constant_override("separation", 8)
	vb.add_child(guide_holder)
	_binding_rows(guide_holder, "Driving", [
		[["W / S  ·  ▲ / ▼", "W / S  ·  ▲ / ▼"], ["Accelerate / brake", "Газ / тормоз"]],
		[["A / D  ·  ◀ / ▶", "A / D  ·  ◀ / ▶"], ["Steer", "Поворот руля"]],
		[["B or Z (Auto)", "B или Z (Авто)"], ["Toggle reverse in automatic", "Задний ход (Автомат)"]],
		[["Shift", "Shift"], ["Clutch", "Сцепление"]],
		[["X / Z", "X / Z"], ["Shift up / down (semi-auto, manual)", "Передача выше / ниже (полуавтомат, механика)"]],
		[["Q", "Q"], ["Change gearbox mode", "Сменить режим коробки передач"]],
		[["Space", "Пробел"], ["Hold parking brake", "Ручной тормоз (удерживать)"]],
		[["P", "P"], ["Toggle parking brake", "Ручной тормоз (переключить)"]],
		[["V", "V"], ["Ignition / starter", "Зажигание / стартер"]],
		[["N", "N"], ["Headlights", "Фары"]],
		[["H", "H"], ["Horn", "Звуковой сигнал"]],
		[["K", "K"], ["Cruise control", "Круиз-контроль"]],
		[["T", "T"], ["Tow rope / cargo ties", "Буксирный трос / стяжки"]],
		[["L", "L"], ["Hooks / ropes or hold for live repair", "Крюки / тросы или удерживать для ремонта"]],
		[["O", "O"], ["Ties / slings", "Стяжки / стропы"]],
		[["F", "F"], ["Walk / enter", "Выйти из авто / сесть"]],
		[["G", "G"], ["Refuel / vehicle particles", "Заправка / эффекты техники"]],
		[[", / .", ", / ."], ["Left / right indicator", "Левый / правый поворотник"]],
		[["/", "/"], ["Hazard lights", "Аварийная сигнализация"]]], "Вождение")
	_binding_rows(guide_holder, "Time and cameras", [
		[["J", "J"], ["Freeze / resume physics", "Пауза / пуск физики"]],
		[["Alt + ▲ / ▼", "Alt + ▲ / ▼"], ["Toggle slow motion", "Включить / выключить замедление"]],
		[["Alt + ◀ / ▶", "Alt + ◀ / ▶"], ["Slower / faster", "Медленнее / быстрее"]],
		[["C", "C"], ["Orbit / cockpit / vehicle cameras", "Смена камеры (орбита / салон / авто)"]],
		[["Mouse drag", "Перетаскивание мышью"], ["Look around / move along camera rail", "Осмотр вокруг / смещение камеры"]],
		[["Mouse Wheel · + / −", "Колесо мыши · + / −"], ["Zoom", "Приблизить / отдалить"]],
		[["Shift + C", "Shift + C"], ["Free camera", "Свободная камера"]]], "Время и камеры")
	_binding_rows(guide_holder, "Vehicles and menus", [
		[["R", "R"], ["Reset vehicle", "Восстановить транспорт"]],
		[["Tab", "Tab"], ["Next vehicle", "Следующая машина"]],
		[["Ctrl + E", "Ctrl + E"], ["Open garage", "Открыть гараж"]],
		[["E or M", "E или M"], ["Radial menu", "Круговое меню"]],
		[["Esc", "Esc"], ["Pause / back", "Пауза / назад"]],
		[["Arrows / Enter", "Стрелки / Enter"], ["Navigate / select", "Навигация / выбор"]],
		[["F3", "F3"], ["Performance display", "Монитор производительности"]],
		[["F11 / Alt + Enter", "F11 / Alt + Enter"], ["Full screen / window", "Полный экран / окно"]],
		[["Backspace", "Backspace"], ["Lift / place vehicle", "Поднять / переместить авто"]],
		[["WASD, R / F, Q / E", "WASD, R / F, Q / E"], ["Move, raise / lower, rotate", "Двигать, выше / ниже, вращать"]],
		[["L, Enter, Esc", "L, Enter, Esc"], ["Level, place, cancel", "Выровнять, поставить, отмена"]],
		[["WASD, E / Q", "WASD, E / Q"], ["Fly free camera", "Полёт свободной камеры"]]], "Техника и меню")
	_binding_rows(guide_holder, "Recording and commands", [
		[["F2", "F2"], ["Hide / show HUD, keep driving", "Скрыть / вернуть HUD, управление остаётся"]],
		[["F4", "F4"], ["X-ray view", "Режим рентгена"]],
		[["U", "U"], ["Map", "Карта"]],
		[["Y", "Y"], ["Time of day", "Время суток"]],
		[["F5", "F5"], ["Vehicle commands", "Команды техники"]],
		[["1–8 / LB + Buttons", "1–8 / LB + кнопки"], ["Hold several commands at once", "Несколько команд одновременно"]],
		[["9 / 0  ·  RB", "9 / 0  ·  RB"], ["Command pages", "Страницы команд"]],
		[["F6", "F6"], ["Instant replay", "Открыть повтор"]],
		[["F8 / F9", "F8 / F9"], ["Quick save / load world", "Быстро сохранить / загрузить мир"]],
		[["Space / Tab / C / V", "Пробел / Tab / C / V"], ["Play, speed, camera, next vehicle", "Пуск, скорость, камера, смена техники"]],
		[["H / LB", "H / LB"], ["Hide replay UI, double tap to restore", "Скрыть панели повтора, двойное касание возвращает их"]],
		[["◀ / ▶ · Shift + ◀ / ▶", "◀ / ▶ · Shift + ◀ / ▶"], ["Seek 1 second / one sample", "На секунду / на один кадр"]],
		[["Home / End", "Home / End"], ["Replay start / end", "Начало / конец повтора"]]], "Съёмка и команды")
	_refresh_pc_controls_labels()

func _binding_rows(parent: VBoxContainer, title: String, entries: Array, title_ru: String = "") -> void:
	parent.add_child(RixofUI.make_section_header(title.to_upper(), 10, (title_ru if not title_ru.is_empty() else title).to_upper()))
	var card := PanelContainer.new()
	RixofUI.style_panel(card, RixofUI.card(0.98), 14, 14, 10)
	_control_cards.append(card)
	parent.add_child(card)
	var list_vb := VBoxContainer.new()
	list_vb.add_theme_constant_override("separation", 6)
	card.add_child(list_vb)
	for idx in entries.size():
		var entry: Array = entries[idx]
		if idx > 0:
			var sep := HSeparator.new()
			sep.modulate = Color(1, 1, 1, 0.5)
			list_vb.add_child(sep)
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 12)
		row.custom_minimum_size.y = 30
		list_vb.add_child(row)
		var key_holder := HBoxContainer.new()
		key_holder.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		key_holder.size_flags_stretch_ratio = 0.42
		key_holder.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		row.add_child(key_holder)
		var cap := PanelContainer.new()
		cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		cap.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.98), 8, 10, 10, 4, 4))
		_keycap_pills.append(cap)
		key_holder.add_child(cap)
		var key_lbl := Label.new()
		if entry[0] is Array:
			RixofUI.bind_loc(key_lbl, str(entry[0][0]), str(entry[0][1]))
		else:
			key_lbl.text = str(entry[0])
		key_lbl.add_theme_font_override("font", RixofUI.mono_bold_font())
		key_lbl.add_theme_font_size_override("font_size", 12)
		key_lbl.add_theme_color_override("font_color", RixofUI.accent_text())
		_keycap_labels.append(key_lbl)
		cap.add_child(key_lbl)
		var desc := Label.new()
		if entry[1] is Array:
			RixofUI.bind_loc(desc, str(entry[1][0]), str(entry[1][1]))
		else:
			desc.text = str(entry[1])
		desc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		desc.size_flags_stretch_ratio = 0.58
		desc.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		desc.add_theme_font_size_override("font_size", 13)
		desc.add_theme_color_override("font_color", RixofUI.COL_TEXT)
		row.add_child(desc)

func _refresh_pc_controls_labels() -> void:
	if main.btn_tab_controls != null:
		main.btn_tab_controls.visible = main._is_desktop_platform()
	if main.btn_pc_touch_hud != null:
		main.btn_pc_touch_hud.text = "ON-SCREEN TOUCH BUTTONS (PC): " + ("ON" if main.pc_show_touch_hud else "OFF (AUTO-HIDDEN)")

func _build_profiler_overlay() -> void:
	main.profiler_panel = PanelContainer.new()
	main.profiler_panel.name = "ProfilerPanel"
	main.profiler_panel.visible = false
	main.profiler_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main.profiler_panel.anchor_left = 0.0
	main.profiler_panel.anchor_top = 0.0
	main.profiler_panel.anchor_right = 0.0
	main.profiler_panel.anchor_bottom = 0.0
	main.profiler_panel.offset_left = 14.0
	main.profiler_panel.offset_top = 60.0
	main.profiler_panel.offset_right = 700.0
	main.profiler_panel.offset_bottom = 132.0
	main._style_panel(main.profiler_panel, Color(0.05, 0.07, 0.10, 0.86), Color(0.26, 0.34, 0.44, 0.72), 8, 10, 4, 1)
	main.hud_root.add_child(main.profiler_panel)

	main.profiler_label = Label.new()
	main.profiler_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main.profiler_label.add_theme_font_size_override("font_size", 11)
	main.profiler_label.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	RixofUI.apply_mono(main.profiler_label, false)
	main.profiler_label.text = "PROF"
	main.profiler_panel.add_child(main.profiler_label)

	main.xray_telemetry_panel = PanelContainer.new()
	main.xray_telemetry_panel.name = "XRayTelemetryPanel"
	main.xray_telemetry_panel.visible = false
	main.xray_telemetry_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main.xray_telemetry_panel.anchor_left = 0.0
	main.xray_telemetry_panel.anchor_top = 0.0
	main.xray_telemetry_panel.anchor_right = 0.0
	main.xray_telemetry_panel.anchor_bottom = 0.0
	main.xray_telemetry_panel.offset_left = 108.0
	main.xray_telemetry_panel.offset_top = 62.0
	main.xray_telemetry_panel.offset_right = 576.0
	main.xray_telemetry_panel.offset_bottom = 286.0
	main._style_panel(main.xray_telemetry_panel, RixofUI.graphite(0.88), Color.TRANSPARENT, 2, 14, 10, 0)
	RixofUI.add_edge_accent(main.xray_telemetry_panel, "left", RixofUI.COL_ACCENT, 3.0)
	main.hud_root.add_child(main.xray_telemetry_panel)

	main.xray_telemetry_label = Label.new()
	main.xray_telemetry_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main.xray_telemetry_label.add_theme_font_size_override("font_size", 11)
	main.xray_telemetry_label.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	RixofUI.apply_mono(main.xray_telemetry_label, false)
	main.xray_telemetry_label.text = "X-RAY + TELEMETRY"
	main.xray_telemetry_panel.add_child(main.xray_telemetry_label)

func _draw_nav_icon(ctrl: Control) -> void:
	if not is_instance_valid(ctrl):
		return
	var btn := ctrl.get_parent() as Button
	if btn == null:
		return
	var is_sel := bool(ctrl.get_meta("_nav_sel", false))
	var col := RixofUI.COL_TEXT_DARK if is_sel else RixofUI.COL_TEXT_MUTED
	var kind := str(ctrl.get_meta("_nav_kind", "gameplay"))
	var c := Vector2(21.0, ctrl.size.y * 0.5)
	if kind == "gameplay":
		ctrl.draw_arc(c, 7.5, 0.0, TAU, 24, col, 1.8, true)
		ctrl.draw_circle(c, 2.0, col)
		ctrl.draw_line(c + Vector2(-6.5, 0.0), c + Vector2(6.5, 0.0), col, 1.6, true)
		ctrl.draw_line(c, c + Vector2(0.0, 6.8), col, 1.6, true)
	elif kind == "camera":
		ctrl.draw_rect(Rect2(c + Vector2(-8.0, -5.0), Vector2(16.0, 11.0)), col, false, 1.8)
		ctrl.draw_arc(c + Vector2(0.0, 0.5), 3.2, 0.0, TAU, 18, col, 1.7, true)
		ctrl.draw_line(c + Vector2(-3.5, -5.0), c + Vector2(-2.0, -7.5), col, 1.7, true)
		ctrl.draw_line(c + Vector2(-2.0, -7.5), c + Vector2(2.0, -7.5), col, 1.7, true)
		ctrl.draw_line(c + Vector2(2.0, -7.5), c + Vector2(3.5, -5.0), col, 1.7, true)
	elif kind == "graphics":
		ctrl.draw_rect(Rect2(c + Vector2(-8.0, -6.5), Vector2(16.0, 10.5)), col, false, 1.8)
		ctrl.draw_line(c + Vector2(-4.0, 6.8), c + Vector2(4.0, 6.8), col, 1.8, true)
		ctrl.draw_line(c + Vector2(0.0, 4.0), c + Vector2(0.0, 6.8), col, 1.8, true)
	elif kind == "audio":
		ctrl.draw_polyline(PackedVector2Array([
			c + Vector2(-7.5, -2.5), c + Vector2(-3.5, -2.5), c + Vector2(0.5, -6.2),
			c + Vector2(0.5, 6.2), c + Vector2(-3.5, 2.5), c + Vector2(-7.5, 2.5), c + Vector2(-7.5, -2.5)
		]), col, 1.7, true)
		ctrl.draw_arc(c + Vector2(1.5, 0.0), 4.0, -0.8, 0.8, 12, col, 1.6, true)
		ctrl.draw_arc(c + Vector2(1.5, 0.0), 7.0, -0.8, 0.8, 12, col, 1.6, true)
	elif kind == "gamepad":
		ctrl.draw_rect(Rect2(c + Vector2(-8.0, -4.5), Vector2(16.0, 9.5)), col, false, 1.8)
		ctrl.draw_line(c + Vector2(-4.5, -2.0), c + Vector2(-4.5, 2.5), col, 1.6, true)
		ctrl.draw_line(c + Vector2(-6.7, 0.2), c + Vector2(-2.3, 0.2), col, 1.6, true)
		ctrl.draw_circle(c + Vector2(4.5, -1.2), 1.3, col)
		ctrl.draw_circle(c + Vector2(2.6, 1.4), 1.3, col)
	else:
		ctrl.draw_rect(Rect2(c + Vector2(-8.5, -5.0), Vector2(17.0, 10.0)), col, false, 1.8)
		for kx in [-5.0, -1.5, 2.0, 5.5]:
			ctrl.draw_circle(c + Vector2(kx, -1.5), 1.0, col)
		ctrl.draw_line(c + Vector2(-4.5, 2.2), c + Vector2(4.5, 2.2), col, 1.6, true)

func _attach_nav_icon(btn: Button, kind: String) -> void:
	if btn == null:
		return
	var ic := btn.get_node_or_null("_RixofNavGlyph") as Control
	if ic == null:
		ic = Control.new()
		ic.name = "_RixofNavGlyph"
		ic.mouse_filter = Control.MOUSE_FILTER_IGNORE
		ic.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		btn.add_child(ic)
		ic.draw.connect(func(): _draw_nav_icon(ic))
	ic.set_meta("_nav_kind", kind)
	ic.queue_redraw()

func _style_nav_button(btn: Button, selected: bool) -> void:
	if btn == null:
		return
	btn.custom_minimum_size = Vector2(0, 44)
	btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
	btn.clip_text = true
	btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	btn.add_theme_font_size_override("font_size", 13)
	if selected:
		var n := RixofUI.box(RixofUI.COL_ACCENT, 12, 42, 14, 10, 10)
		var h := RixofUI.box(RixofUI.COL_ACCENT_HOVER, 12, 42, 14, 10, 10)
		btn.add_theme_stylebox_override("normal", n)
		btn.add_theme_stylebox_override("hover", h)
		btn.add_theme_stylebox_override("pressed", h)
		btn.add_theme_stylebox_override("focus", h)
		btn.add_theme_font_override("font", RixofUI.ui_bold_font())
		for c_name in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]:
			btn.add_theme_color_override(c_name, RixofUI.COL_TEXT_DARK)
	else:
		var n := RixofUI.box(Color(0, 0, 0, 0), 12, 42, 14, 10, 10)
		var h := RixofUI.box(RixofUI.card(0.96), 12, 42, 14, 10, 10)
		var p := RixofUI.box(RixofUI.COL_ASPHALT_HOVER, 12, 42, 14, 10, 10)
		btn.add_theme_stylebox_override("normal", n)
		btn.add_theme_stylebox_override("hover", h)
		btn.add_theme_stylebox_override("pressed", p)
		btn.add_theme_stylebox_override("focus", h)
		btn.add_theme_font_override("font", RixofUI.ui_font())
		for c_name in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]:
			btn.add_theme_color_override(c_name, RixofUI.COL_TEXT)
	var ic := btn.get_node_or_null("_RixofNavGlyph") as Control
	if ic != null:
		ic.set_meta("_nav_sel", selected)
		ic.queue_redraw()

func _style_inline_row_card(row: Control, pad_lr: int = 14) -> void:
	if row == null:
		return
	row.custom_minimum_size.y = maxi(int(row.custom_minimum_size.y), 50)
	if row is BoxContainer:
		(row as BoxContainer).add_theme_constant_override("separation", 10)
	RixofUI.style_inline_card(row, 12)
	if not _inline_card_rows.has(row):
		_inline_card_rows.append(row)
	if row.get_node_or_null("_PadL") == null:
		var pl := Control.new()
		pl.name = "_PadL"
		pl.custom_minimum_size = Vector2(pad_lr, 1)
		pl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_child(pl)
		row.move_child(pl, 0)
	if row.get_node_or_null("_PadR") == null:
		var pr := Control.new()
		pr.name = "_PadR"
		pr.custom_minimum_size = Vector2(pad_lr, 1)
		pr.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_child(pr)

func _style_stepper_row(row: Control, val_lbl: Label) -> void:
	if row == null:
		return
	_style_inline_row_card(row, 14)
	for ch in row.get_children():
		if ch is Button:
			var b := ch as Button
			b.custom_minimum_size = Vector2(38, 34)
			b.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			b.add_theme_font_override("font", RixofUI.ui_bold_font())
			b.add_theme_font_size_override("font_size", 16)
			RixofUI.style_button(b, RixofUI.asphalt(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 8, 4, false)
		elif ch is Label and ch != val_lbl:
			var tl := ch as Label
			tl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			tl.add_theme_font_size_override("font_size", 13)
			tl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	if val_lbl != null:
		val_lbl.custom_minimum_size.x = 112
		val_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		val_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		val_lbl.add_theme_font_override("font", RixofUI.mono_bold_font())
		val_lbl.add_theme_font_size_override("font_size", 13)
		val_lbl.add_theme_color_override("font_color", RixofUI.COL_ACCENT)

func _style_slider_row_inline(row: Control) -> void:
	if row == null:
		return
	_style_inline_row_card(row, 14)
	for ch in row.get_children():
		if ch is HSlider:
			var sl := ch as HSlider
			sl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			RixofUI.style_slider(sl)
		elif ch is Label:
			var l := ch as Label
			l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			if l.name == &"Value" or l.name == &"LblVolVal" or l.horizontal_alignment == HORIZONTAL_ALIGNMENT_RIGHT:
				l.custom_minimum_size.x = 76
				l.add_theme_font_override("font", RixofUI.mono_bold_font())
				l.add_theme_font_size_override("font_size", 13)
				l.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
			else:
				l.add_theme_font_size_override("font_size", 13)
				l.add_theme_color_override("font_color", RixofUI.COL_TEXT)

func _make_sec_hdr(en: String, ru: String, top_margin: int = 12) -> MarginContainer:
	var mc := RixofUI.make_section_header(Loc.t(en, ru), top_margin)
	for ch in mc.get_children():
		if ch is HBoxContainer:
			var lbl := ch.get_node_or_null("Title") as Label
			if lbl != null:
				_sec_headers.append([lbl, en, ru])
			break
	return mc

func _reorder_children(parent: Control, ordered: Array) -> void:
	if parent == null:
		return
	var idx := 0
	for item in ordered:
		if item == null:
			continue
		if item is Control:
			var c := item as Control
			if c.get_parent() != parent:
				parent.add_child(c)
			parent.move_child(c, mini(idx, parent.get_child_count() - 1))
			idx += 1

func _organize_settings_tabs() -> void:
	if _organized:
		return
	_organized = true

	# --- TAB 0: GAMEPLAY ---
	if main.tab_gameplay != null:
		main.tab_gameplay.add_theme_constant_override("separation", 8)
		# Hide legacy raw HUD header label from line 838 if present
		for ch in main.tab_gameplay.get_children():
			if ch is Label and ch.text == "HUD & INDICATORS":
				ch.visible = false
		var phys_row := main.tab_gameplay.get_node_or_null("PhysicsDetail") as Control
		var sens_row := main.tab_gameplay.get_node_or_null("SensRow") as Control
		var scale_row := main.tab_gameplay.get_node_or_null("UiScaleRow") as Control
		var edge_row := main.tab_gameplay.get_node_or_null("EdgeMarginRow") as Control
		var replay_row := main.tab_gameplay.get_node_or_null("ReplayLength") as Control
		if phys_row != null:
			_style_inline_row_card(phys_row, 14)
			for ch in phys_row.get_children():
				if ch is Label:
					(ch as Label).size_flags_horizontal = Control.SIZE_EXPAND_FILL
					(ch as Label).add_theme_color_override("font_color", RixofUI.COL_TEXT)
				elif ch is Button:
					var pb := ch as Button
					var has_beta := pb.get_node_or_null("BetaBadge") != null
					pb.custom_minimum_size = Vector2(168 if has_beta else 138, 36)
					pb.size_flags_horizontal = Control.SIZE_FILL
					pb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
					if has_beta:
						pb.alignment = HORIZONTAL_ALIGNMENT_LEFT
						var beta := pb.get_node("BetaBadge") as Control
						beta.anchor_left = 1.0
						beta.anchor_right = 1.0
						beta.anchor_top = 0.5
						beta.anchor_bottom = 0.5
						beta.offset_right = -8.0
						beta.offset_left = -52.0
						beta.offset_top = -9.0
						beta.offset_bottom = 9.0
		if main._physics_mode_hint != null:
			main._physics_mode_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
			main._physics_mode_hint.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		_style_stepper_row(sens_row, main.sens_val_label)
		_style_stepper_row(scale_row, main.scale_val_label)
		_style_stepper_row(edge_row, main._edge_margin_lbl)
		_style_slider_row_inline(replay_row)
		var gp_order: Array = [
			_make_sec_hdr("GENERAL", "ОСНОВНЫЕ", 2),
			main.btn_language,
			_make_sec_hdr("PHYSICS & SIMULATION", "ФИЗИКА И СИМУЛЯЦИЯ", 14),
			phys_row,
			main._physics_mode_hint,
			main.btn_simplified_traffic,
			main._simplified_traffic_hint,
			main.btn_fire_enabled,
			main.btn_live_repair,
			main.btn_node_grab_mesh,
			_make_sec_hdr("DRIVING & CONTROLS", "ВОЖДЕНИЕ И УПРАВЛЕНИЕ", 14),
			main.btn_gearbox_mode,
			main.btn_auto_start,
			main.btn_brake_reverses,
			main.btn_steering_mode,
			main.btn_analog_pedals,
			sens_row,
			_make_sec_hdr("CABIN & MECHANISMS", "КАБИНА И МЕХАНИЗМЫ", 14),
			main.btn_driver_in_cabin,
			main.btn_first_person,
			main.btn_mech_auto_open,
			_make_sec_hdr("HUD & INTERFACE", "ИНТЕРФЕЙС (HUD)", 14),
			main.btn_hud_gauge_style,
			main.btn_show_damage_diagram,
			main.btn_show_fps,
			main.btn_show_vehicle_name,
			main.btn_show_damage_counter,
			scale_row,
			edge_row,
			main.btn_gauge_editor,
			_make_sec_hdr("INSTANT REPLAY", "МГНОВЕННЫЙ ПОВТОР", 14),
			replay_row,
		]
		_reorder_children(main.tab_gameplay, gp_order)

	# --- TAB 5: CAMERA ---
	if main.tab_camera != null:
		main.tab_camera.add_theme_constant_override("separation", 8)
		for ch in main.tab_camera.get_children():
			if ch is Label and ch != main._fpv_cam_style_hint:
				ch.visible = false
			elif ch is PanelContainer:
				RixofUI.style_panel(ch as PanelContainer, RixofUI.card(0.98), 14, 16, 12)
				if not _slider_cards.has(ch):
					_slider_cards.append(ch as PanelContainer)
		for sl in [main.slider_fov_ext, main.slider_fov_fpv]:
			RixofUI.style_slider(sl)
		for lbl in [main.lbl_fov_ext, main.lbl_fov_fpv]:
			if lbl != null:
				lbl.add_theme_font_override("font", RixofUI.mono_bold_font())
				lbl.add_theme_font_size_override("font_size", 13)
				lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
		var cam_ext_card := main.slider_fov_ext.get_parent().get_parent() as Control if main.slider_fov_ext != null else null
		var cam_fpv_card := main.slider_fov_fpv.get_parent().get_parent() as Control if main.slider_fov_fpv != null else null
		var btn_reset_fov := main.tab_camera.get_node_or_null("BtnResetFov") as Button
		var fpv_style_row := main.tab_camera.get_node_or_null("FpvCameraStyle") as Control
		if fpv_style_row != null:
			_style_inline_row_card(fpv_style_row, 14)
			for ch in fpv_style_row.get_children():
				if ch is Label:
					(ch as Label).size_flags_horizontal = Control.SIZE_EXPAND_FILL
					(ch as Label).add_theme_color_override("font_color", RixofUI.COL_TEXT)
				elif ch is Button:
					var sb := ch as Button
					sb.custom_minimum_size = Vector2(150, 36)
					sb.size_flags_horizontal = Control.SIZE_FILL
					sb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		if main._fpv_cam_style_hint != null:
			main._fpv_cam_style_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
			main._fpv_cam_style_hint.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		_reorder_children(main.tab_camera, [
			_make_sec_hdr("FIELD OF VIEW (LIVE)", "УГОЛ ОБЗОРА (LIVE)", 2),
			cam_ext_card,
			cam_fpv_card,
			btn_reset_fov,
			_make_sec_hdr("CAMERA BEHAVIOR & PHOTO", "ПОВЕДЕНИЕ КАМЕРЫ И ФОТО", 14),
			fpv_style_row,
			main._fpv_cam_style_hint,
			main.btn_cam_auto_return,
			main.btn_cam_reverse_look,
			main.btn_cockpit_gauges,
			main.btn_photo_watermark,
		])

	# --- TAB 1: GRAPHICS ---
	# CONTRACT: ScreenMode MUST remain direct child at index 0; UltraSmokeHint, BtnWinter, BtnWeather, BtnSnowDepth direct children.
	if main.tab_graphics != null:
		main.tab_graphics.add_theme_constant_override("separation", 8)
		for ch in main.tab_graphics.get_children():
			if ch is Label and ch != _smoke_hint:
				ch.visible = false
			elif ch is PanelContainer:
				RixofUI.style_panel(ch as PanelContainer, RixofUI.card(0.98), 14, 16, 12)
				if not _slider_cards.has(ch):
					_slider_cards.append(ch as PanelContainer)
		_style_inline_row_card(_screen_row, 14)
		for sl in [main.slider_time_of_day, main.slider_light_exposure]:
			RixofUI.style_slider(sl)
		for lbl in [main.lbl_time_of_day, main.lbl_light_exposure]:
			if lbl != null:
				lbl.add_theme_font_override("font", RixofUI.mono_bold_font())
				lbl.add_theme_font_size_override("font_size", 13)
				lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
		if _smoke_hint != null:
			_smoke_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
			_smoke_hint.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		var tod_card := main.slider_time_of_day.get_parent().get_parent() as Control if main.slider_time_of_day != null else null
		var exp_card := main.slider_light_exposure.get_parent().get_parent() as Control if main.slider_light_exposure != null else null
		_reorder_children(main.tab_graphics, [
			_screen_row, # MUST BE INDEX 0!
			_make_sec_hdr("APPEARANCE & PERFORMANCE", "ОФОРМЛЕНИЕ И ПРОИЗВОДИТЕЛЬНОСТЬ", 10),
			main.btn_ui_theme,
			main.btn_gfx_preset,
			main.btn_frame_limit,
			main.btn_render_scale,
			main.btn_dynamic_resolution,
			main.btn_anti_aliasing,
			_make_sec_hdr("QUALITY & VISIBILITY", "КАЧЕСТВО И ДАЛЬНОСТЬ", 14),
			main.btn_shadows,
			main.btn_light_shadow_dist,
			main.btn_view_dist,
			main.btn_reflections,
			main.btn_mirrors,
			_make_sec_hdr("EFFECTS & SURFACE", "ЭФФЕКТЫ И ПОВРЕЖДЕНИЯ", 14),
			main.btn_tire_smoke,
			_smoke_hint,
			main.btn_skidmarks,
			main.btn_tracks_lifetime,
			main.btn_gfx_scratches,
			main.btn_beam_mode,
			_make_sec_hdr("WEATHER & SEASON", "ПОГОДА И СЕЗОН", 14),
			main.btn_weather,
			main.btn_winter,
			main.btn_snow_depth,
			_make_sec_hdr("LIGHTING & TIME OF DAY", "ОСВЕЩЕНИЕ И ВРЕМЯ СУТОК", 14),
			main.btn_time_of_day,
			tod_card,
			exp_card,
			main.btn_light_headlights,
			main.btn_light_bloom,
		])

	# --- TAB 2: AUDIO ---
	if main.tab_audio != null:
		main.tab_audio.add_theme_constant_override("separation", 8)
		var vol_row := main.tab_audio.get_node_or_null("VolRow") as Control
		var mix_rows: Array = []
		var mix_hint: Control = null
		for ch in main.tab_audio.get_children():
			if ch is HBoxContainer:
				_style_slider_row_inline(ch as Control)
				if ch != vol_row:
					mix_rows.append(ch)
			elif ch is Label:
				mix_hint = ch as Control
				(ch as Label).add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		var audio_order: Array = [
			_make_sec_hdr("MASTER & MIXER", "ГРОМКОСТЬ И МИКШЕР", 2),
			vol_row,
		]
		for mr in mix_rows:
			audio_order.append(mr)
		audio_order.append(mix_hint)
		audio_order.append(_make_sec_hdr("ACOUSTICS & RADIO", "АКУСТИКА И РАДИО", 14))
		audio_order.append(main.btn_audio_acoustics)
		audio_order.append(main.btn_radio_folder)
		_reorder_children(main.tab_audio, audio_order)

	# --- TAB 3: GAMEPAD ---
	if main.tab_gamepad != null:
		var gp_vb := main.tab_gamepad.get_node_or_null("VBox") as VBoxContainer
		if gp_vb != null:
			gp_vb.add_theme_constant_override("separation", 8)
			var dz_row := gp_vb.get_node_or_null("DeadzoneRow") as Control
			var lin_row := gp_vb.get_node_or_null("LinRow") as Control
			_style_stepper_row(dz_row, main.lbl_dz_val)
			_style_stepper_row(lin_row, main.lbl_lin_val)

	# --- TAB 4: PC CONTROLS ---
	if main.tab_controls != null:
		var pc_vb := main.tab_controls.get_child(0) as VBoxContainer if main.tab_controls.get_child_count() > 0 else null
		if pc_vb != null:
			pc_vb.add_theme_constant_override("separation", 8)
			for ch in pc_vb.get_children():
				if ch is Label and ch.text == "KEYBOARD & MOUSE":
					ch.visible = false
			var hdr := RixofUI.make_section_header(Loc.t("KEYBOARD & MOUSE", "КЛАВИАТУРА И МЫШЬ"), 2)
			pc_vb.add_child(hdr)
			pc_vb.move_child(hdr, 0)

func _setup_settings_scroll() -> void:
	if main.settings_panel == null:
		return
	var vbox := main.settings_panel.get_node_or_null("VBox") as VBoxContainer
	if vbox == null:
		return

	# Full-inset responsive Velora-grade two-pane Studio window
	main.settings_panel.anchor_left = 0.0
	main.settings_panel.anchor_top = 0.0
	main.settings_panel.anchor_right = 1.0
	main.settings_panel.anchor_bottom = 1.0
	main.settings_panel.offset_left = 26.0
	main.settings_panel.offset_top = 21.0
	main.settings_panel.offset_right = -26.0
	main.settings_panel.offset_bottom = -21.0

	var wrap_tab := func(tab_ctrl: Control, scroll_name: String) -> ScrollContainer:
		if tab_ctrl == null:
			return null
		if tab_ctrl.get_parent() != null and tab_ctrl.get_parent().get_parent() is ScrollContainer:
			return tab_ctrl.get_parent().get_parent() as ScrollContainer
		if tab_ctrl.get_parent() is ScrollContainer:
			return tab_ctrl.get_parent() as ScrollContainer
		var sc := ScrollContainer.new()
		sc.name = scroll_name
		sc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
		sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		sc.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
		sc.follow_focus = true
		var pad := MarginContainer.new()
		pad.name = "Pad"
		pad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		pad.add_theme_constant_override("margin_right", 10)
		pad.add_theme_constant_override("margin_bottom", 16)
		sc.add_child(pad)
		if tab_ctrl.get_parent() != null:
			tab_ctrl.get_parent().remove_child(tab_ctrl)
		tab_ctrl.visible = true
		tab_ctrl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tab_ctrl.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
		pad.add_child(tab_ctrl)
		return sc

	main._tab_gameplay_scroll = wrap_tab.call(main.tab_gameplay, "TabGameplayScroll")
	main._tab_camera_scroll = wrap_tab.call(main.tab_camera, "TabCameraScroll")
	main._tab_graphics_scroll = wrap_tab.call(main.tab_graphics, "TabGraphicsScroll")
	main._tab_audio_scroll = wrap_tab.call(main.tab_audio, "TabAudioScroll")

	if not _studio_built:
		_studio_built = true
		vbox.add_theme_constant_override("separation", 0)
		var old_heading := vbox.get_node_or_null("Heading") as Control
		if old_heading != null:
			old_heading.visible = false
		var old_tabs := vbox.get_node_or_null("TabsBar") as Control
		if old_tabs != null:
			old_tabs.visible = false

		var split := HBoxContainer.new()
		split.name = "StudioSplit"
		split.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		split.size_flags_vertical = Control.SIZE_EXPAND_FILL
		split.add_theme_constant_override("separation", 0)
		vbox.add_child(split)

		# --- LEFT NAVIGATION RAIL ---
		_nav_rail = PanelContainer.new()
		_nav_rail.name = "NavRail"
		_nav_rail.custom_minimum_size = Vector2(226, 0)
		_nav_rail.size_flags_vertical = Control.SIZE_EXPAND_FILL
		split.add_child(_nav_rail)

		var rail_vb := VBoxContainer.new()
		rail_vb.add_theme_constant_override("separation", 6)
		_nav_rail.add_child(rail_vb)

		_nav_eyebrow = Label.new()
		_nav_eyebrow.text = ""
		_nav_eyebrow.visible = false
		rail_vb.add_child(_nav_eyebrow)

		_nav_heading = Label.new()
		_nav_heading.text = "SETTINGS"
		_nav_heading.add_theme_font_override("font", RixofUI.ui_bold_font())
		_nav_heading.add_theme_font_size_override("font_size", 22)
		_nav_heading.add_theme_color_override("font_color", RixofUI.COL_TEXT)
		rail_vb.add_child(_nav_heading)

		var sp_top := Control.new()
		sp_top.custom_minimum_size = Vector2(0, 10)
		rail_vb.add_child(sp_top)

		_nav_list = VBoxContainer.new()
		_nav_list.name = "NavList"
		_nav_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
		_nav_list.add_theme_constant_override("separation", 6)
		rail_vb.add_child(_nav_list)

		var nav_specs := [
			[main.btn_tab_gameplay, "gameplay"],
			[main.btn_tab_camera, "camera"],
			[main.btn_tab_graphics, "graphics"],
			[main.btn_tab_audio, "audio"],
			[main.btn_tab_gamepad, "gamepad"],
			[main.btn_tab_controls, "controls"],
		]
		for ns in nav_specs:
			var tb: Button = ns[0]
			var kind: String = ns[1]
			if tb != null:
				if tb.get_parent() != null:
					tb.get_parent().remove_child(tb)
				_nav_list.add_child(tb)
				_attach_nav_icon(tb, kind)

		var foot_sep := HSeparator.new()
		rail_vb.add_child(foot_sep)
		var sp_bot := Control.new()
		sp_bot.custom_minimum_size = Vector2(0, 4)
		rail_vb.add_child(sp_bot)

		if main.settings_back_btn != null:
			if main.settings_back_btn.get_parent() != null:
				main.settings_back_btn.get_parent().remove_child(main.settings_back_btn)
			main.settings_back_btn.custom_minimum_size = Vector2(0, 44)
			main.settings_back_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			main.settings_back_btn.add_theme_font_override("font", RixofUI.ui_bold_font())
			main.settings_back_btn.add_theme_font_size_override("font_size", 13)
			rail_vb.add_child(main.settings_back_btn)

		# --- RIGHT CONTENT PANE ---
		var content_mc := MarginContainer.new()
		content_mc.name = "ContentPane"
		content_mc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		content_mc.size_flags_vertical = Control.SIZE_EXPAND_FILL
		content_mc.add_theme_constant_override("margin_left", 28)
		content_mc.add_theme_constant_override("margin_right", 22)
		content_mc.add_theme_constant_override("margin_top", 22)
		content_mc.add_theme_constant_override("margin_bottom", 18)
		split.add_child(content_mc)

		var content_vb := VBoxContainer.new()
		content_vb.name = "ContentVBox"
		content_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		content_vb.size_flags_vertical = Control.SIZE_EXPAND_FILL
		content_vb.add_theme_constant_override("separation", 12)
		content_mc.add_child(content_vb)

		var hdr_row := HBoxContainer.new()
		hdr_row.add_theme_constant_override("separation", 12)
		content_vb.add_child(hdr_row)

		var title_vb := VBoxContainer.new()
		title_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		title_vb.add_theme_constant_override("separation", 2)
		hdr_row.add_child(title_vb)

		_content_title = Label.new()
		_content_title.add_theme_font_override("font", RixofUI.ui_bold_font())
		_content_title.add_theme_font_size_override("font_size", 20)
		_content_title.add_theme_color_override("font_color", RixofUI.COL_TEXT)
		title_vb.add_child(_content_title)

		_content_subtitle = Label.new()
		_content_subtitle.add_theme_font_size_override("font_size", 12)
		_content_subtitle.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		title_vb.add_child(_content_subtitle)

		_content_badge = PanelContainer.new()
		_content_badge.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		hdr_row.add_child(_content_badge)
		_content_badge_lbl = Label.new()
		_content_badge_lbl.add_theme_font_override("font", RixofUI.mono_bold_font())
		_content_badge_lbl.add_theme_font_size_override("font_size", 11)
		_content_badge.add_child(_content_badge_lbl)

		var hdr_sep := HSeparator.new()
		content_vb.add_child(hdr_sep)

		for sc_item in [main._tab_gameplay_scroll, main._tab_camera_scroll, main._tab_graphics_scroll, main._tab_audio_scroll, main.tab_gamepad, main.tab_controls]:
			if sc_item != null:
				if sc_item.get_parent() != null:
					sc_item.get_parent().remove_child(sc_item)
				sc_item.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				sc_item.size_flags_vertical = Control.SIZE_EXPAND_FILL
				content_vb.add_child(sc_item)

	_organize_settings_tabs()
	refresh_theme()

func _update_content_header() -> void:
	if _content_title == null:
		return
	var meta := {
		0: [Loc.t("Gameplay & Driving", "Геймплей и управление"), Loc.t("Physics simulation, gearbox, HUD & instant replay", "Физика, коробка передач, интерфейс и повтор")],
		5: [Loc.t("Camera & Field of View", "Камера и обзор"), Loc.t("Live FOV sliders, cockpit behavior & photo watermark", "Угол обзора в реальном времени, камера салона и фото")],
		1: [Loc.t("Graphics & World", "Графика и мир"), Loc.t("Theme, render quality, effects, weather & time of day", "Тема, качество графики, эффекты, погода и время суток")],
		2: [Loc.t("Audio & Radio", "Звук и радио"), Loc.t("Master volume, engine/effects/radio mixer & acoustics", "Общая громкость, микшер двигателя/радио и 3D-акустика")],
		3: [Loc.t("Gamepad & Controller", "Геймпад и контроллер"), Loc.t("Deadzone, linearity & controller bindings", "Мёртвая зона, линейность и раскладка контроллера")],
		4: [Loc.t("Keyboard & Mouse", "Клавиатура и мышь"), Loc.t("Steering response, touch HUD toggle & key bindings", "Отклик руля, экранные кнопки и горячие клавиши")],
	}
	if _nav_heading != null:
		_nav_heading.text = Loc.t("SETTINGS", "НАСТРОЙКИ")
	for sh in _sec_headers:
		var lbl: Label = sh[0]
		if is_instance_valid(lbl):
			lbl.text = Loc.t(str(sh[1]), str(sh[2]))
	var pair: Array = meta.get(main.active_settings_tab, meta[0])
	_content_title.text = str(pair[0])
	if _content_subtitle != null:
		_content_subtitle.text = str(pair[1])
	if _content_badge != null and _content_badge_lbl != null:
		var live_preview: bool = (main.return_state in [Main.AppState.PLAYING, Main.AppState.PAUSED] and main.active_settings_tab in [1, 5])
		if live_preview:
			_content_badge_lbl.text = Loc.t("LIVE PREVIEW", "LIVE-ПРЕДПРОСМОТР")
			_content_badge_lbl.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
			_content_badge.add_theme_stylebox_override("panel", RixofUI.box(Color(RixofUI.COL_ACCENT.r, RixofUI.COL_ACCENT.g, RixofUI.COL_ACCENT.b, 0.16), 9, 10, 10, 4, 4))
		else:
			_content_badge_lbl.text = RixofUI.get_theme_label(main.ui_theme_id).to_upper()
			_content_badge_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
			_content_badge.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.96), 9, 10, 10, 4, 4))

func _sync_all_row_visuals() -> void:
	# Toggles
	var toggles := [
		[main.btn_auto_start, main.auto_start_engine],
		[main.btn_brake_reverses, main.brake_reverses],
		[main.btn_analog_pedals, main.analog_pedals],
		[main.btn_driver_in_cabin, main.occupants.driver_enabled],
		[main.btn_live_repair, main.live_repair_enabled],
		[main.btn_node_grab_mesh, main.node_grab_mesh_visible],
		[main.btn_fire_enabled, main.fire_enabled],
		[main.btn_simplified_traffic, main.traffic != null and main.traffic.simplified],
		[main.btn_mech_auto_open, main.mech_panel_auto_open],
		[main.btn_show_fps, main.show_fps_counter],
		[main.btn_show_vehicle_name, main.show_vehicle_name],
		[main.btn_show_damage_counter, main.show_damage_counter],
		[main.btn_show_damage_diagram, main.show_damage_diagram],
		[main.btn_cam_auto_return, main.cam_auto_return],
		[main.btn_cam_reverse_look, main.cam_reverse_look],
		[main.btn_cockpit_gauges, main.show_cockpit_hud_gauges],
		[main.btn_photo_watermark, main.photo_watermark_enabled],
		[main.btn_winter, main.winter_mode],
		[main.btn_light_headlights, main.light_dynamic_headlights],
		[main.btn_light_bloom, main.light_bloom_enabled],
		[main.btn_gfx_scratches, main.scratches_enabled],
		[main.btn_time_flow, main.time_flow_enabled],
		[main.btn_audio_acoustics, main.audio_acoustics_enabled],
		[main.btn_pc_touch_hud, main.pc_show_touch_hud],
	]
	for item in toggles:
		var b: Button = item[0]
		if b != null:
			RixofUI.style_setting_row(b, "toggle", bool(item[1]))

	# Cyclers (left title + right matte value chip)
	var cyclers := [
		main.btn_language,
		main.btn_gearbox_mode,
		main.btn_steering_mode,
		main.btn_first_person,
		main.btn_hud_gauge_style,
		main.btn_gfx_preset,
		main.btn_frame_limit,
		main.btn_render_scale,
		main.btn_dynamic_resolution,
		main.btn_anti_aliasing,
		main.btn_shadows,
		main.btn_light_shadow_dist,
		main.btn_view_dist,
		main.btn_reflections,
		main.btn_mirrors,
		main.btn_tire_smoke,
		main.btn_skidmarks,
		main.btn_tracks_lifetime,
		main.btn_beam_mode,
		main.btn_snow_depth,
		main.btn_time_of_day,
		main.btn_kb_steer_mode,
	]
	for cb in cyclers:
		if cb != null:
			RixofUI.style_setting_row(cb as Button, "cycle", false)

	# Theme picker row with live 3-color swatch dots
	if main.btn_ui_theme != null:
		RixofUI.style_setting_row(main.btn_ui_theme, "theme", false, main.ui_theme_id)

	# Action rows (modals / pickers / resets)
	var btn_reset_fov := main.tab_camera.get_node_or_null("BtnResetFov") as Button if main.tab_camera != null else null
	for ab in [main.btn_gauge_editor, main.btn_weather, main.btn_radio_folder, btn_reset_fov]:
		if ab != null:
			RixofUI.style_setting_row(ab as Button, "action", false)

func refresh_theme() -> void:
	if main.settings_panel == null:
		return
	var live_preview: bool = (main.app_state == Main.AppState.SETTINGS and main.return_state in [Main.AppState.PLAYING, Main.AppState.PAUSED] and main.active_settings_tab in [1, 5])
	var bg_a: float = 0.80 if live_preview else 0.96
	main.settings_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(bg_a), 20, 0, 0, 0, 0))
	if _nav_rail != null:
		var rail_a: float = 0.86 if live_preview else 0.98
		_nav_rail.add_theme_stylebox_override("panel", RixofUI.box_corners(RixofUI.asphalt(rail_a), 20, 0, 0, 20, 14, 14, 22, 18))
	if _nav_eyebrow != null:
		_nav_eyebrow.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
	if _nav_heading != null:
		_nav_heading.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	if _content_title != null:
		_content_title.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	if _content_subtitle != null:
		_content_subtitle.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	if main.settings_back_btn != null:
		RixofUI.style_button(main.settings_back_btn, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 12, 14, 10, false)
	for c in _slider_cards:
		if is_instance_valid(c):
			RixofUI.style_panel(c, RixofUI.card(0.98), 14, 16, 12)
	for c in _control_cards:
		if is_instance_valid(c):
			RixofUI.style_panel(c, RixofUI.card(0.98), 14, 14, 10)
	for r in _inline_card_rows:
		if is_instance_valid(r):
			r.queue_redraw()
			for ch in r.get_children():
				if ch is HSlider:
					RixofUI.style_slider(ch as HSlider)
				elif ch is Button and not (ch as Button).toggle_mode:
					RixofUI.style_button(ch as Button, RixofUI.asphalt(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 8, 4, false)
	for kp in _keycap_pills:
		if is_instance_valid(kp):
			kp.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.98), 8, 10, 10, 4, 4))
	for kl in _keycap_labels:
		if is_instance_valid(kl):
			kl.add_theme_color_override("font_color", RixofUI.accent_text())
	for val_lbl in [main.sens_val_label, main.scale_val_label, main._edge_margin_lbl, main.vol_val_label, main.lbl_dz_val, main.lbl_lin_val]:
		if val_lbl != null:
			val_lbl.add_theme_color_override("font_color", RixofUI.accent_text())
	for sl in [main.slider_fov_ext, main.slider_fov_fpv, main.slider_time_of_day, main.slider_light_exposure, main.vol_slider]:
		if sl != null:
			RixofUI.style_slider(sl)
	# Re-style segmented choice buttons (ScreenMode & PhysicsDetail)
	var seg_btns: Array = []
	if _screen_row != null:
		for ch in _screen_row.get_children():
			if ch is Button:
				seg_btns.append(ch)
	for pb in main._physics_mode_buttons:
		seg_btns.append(pb)
	for fb in main._fpv_cam_style_buttons:
		seg_btns.append(fb)
	for sb in seg_btns:
		var b := sb as Button
		if b != null:
			var has_beta := b.get_node_or_null("BetaBadge") != null
			var pr := 56 if has_beta else 10
			var pl := 14 if has_beta else 10
			RixofUI.style_button(b, RixofUI.asphalt(0.96), RixofUI.COL_ASPHALT_HOVER, 10, pl, 6, false)
			var norm_sb := RixofUI.box(RixofUI.asphalt(0.96), 10, pl, pr, 6, 6)
			var hov_sb := RixofUI.box(RixofUI.COL_ASPHALT_HOVER, 10, pl, pr, 6, 6)
			var sel_sb := RixofUI.box(RixofUI.COL_ACCENT, 10, pl, pr, 6, 6)
			b.add_theme_stylebox_override("normal", norm_sb)
			b.add_theme_stylebox_override("hover", hov_sb)
			b.add_theme_stylebox_override("pressed", sel_sb)
			b.add_theme_stylebox_override("hover_pressed", sel_sb)
			b.add_theme_color_override("font_pressed_color", RixofUI.COL_TEXT_DARK)
			b.add_theme_color_override("font_hover_pressed_color", RixofUI.COL_TEXT_DARK)
	RixofUI.refresh_section_headers(main.settings_panel)
	_sync_all_row_visuals()
	_update_content_header()

func _select_settings_tab(tab_idx: int) -> void:
	if tab_idx == 3 and not main._is_gamepad_connected():
		tab_idx = 0
	if tab_idx == 4 and not main._is_desktop_platform():
		tab_idx = 0
	main.active_settings_tab = clampi(tab_idx, 0, 5)
	main.tab_gameplay.visible = (main.active_settings_tab == 0)
	main.tab_graphics.visible = (main.active_settings_tab == 1)
	main.tab_audio.visible = (main.active_settings_tab == 2)
	if main.tab_camera != null:
		main.tab_camera.visible = (main.active_settings_tab == 5)
	if main._tab_gameplay_scroll != null:
		main._tab_gameplay_scroll.visible = (main.active_settings_tab == 0)
		if main.active_settings_tab == 0: main._tab_gameplay_scroll.scroll_vertical = 0
	if main._tab_camera_scroll != null:
		main._tab_camera_scroll.visible = (main.active_settings_tab == 5)
		if main.active_settings_tab == 5: main._tab_camera_scroll.scroll_vertical = 0
	if main._tab_graphics_scroll != null:
		main._tab_graphics_scroll.visible = (main.active_settings_tab == 1)
		if main.active_settings_tab == 1: main._tab_graphics_scroll.scroll_vertical = 0
	if main._tab_audio_scroll != null:
		main._tab_audio_scroll.visible = (main.active_settings_tab == 2)
		if main.active_settings_tab == 2: main._tab_audio_scroll.scroll_vertical = 0
	main.tab_gamepad.visible = (main.active_settings_tab == 3)
	if main.tab_controls != null:
		main.tab_controls.visible = (main.active_settings_tab == 4)
	var tab_pairs := [
		[main.btn_tab_gameplay, 0],
		[main.btn_tab_camera, 5],
		[main.btn_tab_graphics, 1],
		[main.btn_tab_audio, 2],
		[main.btn_tab_gamepad, 3],
		[main.btn_tab_controls, 4],
	]
	for tp in tab_pairs:
		var tb: Button = tp[0]
		var ti: int = tp[1]
		if tb != null:
			_style_nav_button(tb, main.active_settings_tab == ti)
	refresh_theme()

func _gameplay_button(id: String, pressed: Callable) -> Button:
	var b := Button.new()
	b.name = id
	b.custom_minimum_size = Vector2(0, 44)
	b.add_theme_font_size_override("font_size", 14)
	main._style_button(b, RixofUI.COL_CARD, RixofUI.COL_ASPHALT_HOVER, 12)
	b.pressed.connect(func():
		pressed.call()
		main._save_persistent_settings()
		_refresh_settings_labels()
	)
	main.tab_gameplay.add_child(b)
	return b

func _build_analog_pedals_ui_and_toggle() -> void:
	var analog_script := preload("res://scripts/AnalogPedal.gd")

	# Create analog overlay inside BtnGas & BtnBrake (clean neutral graphite, zero text/colored borders)
	if main.analog_gas_pedal == null and main.btn_gas != null:
		main.analog_gas_pedal = analog_script.new()
		main.analog_gas_pedal.name = "AnalogGas"
		main.analog_gas_pedal.rib_count = 6
		main.analog_gas_pedal.set_anchors_preset(Control.PRESET_FULL_RECT)
		main.analog_gas_pedal.visible = false
		main.btn_gas.add_child(main.analog_gas_pedal)

	if main.analog_brake_pedal == null and main.btn_brake != null:
		main.analog_brake_pedal = analog_script.new()
		main.analog_brake_pedal.name = "AnalogBrake"
		main.analog_brake_pedal.rib_count = 5
		main.analog_brake_pedal.set_anchors_preset(Control.PRESET_FULL_RECT)
		main.analog_brake_pedal.visible = false
		main.btn_brake.add_child(main.analog_brake_pedal)

	# Add toggle button in Settings -> GAMEPLAY right next to AUTO-START ENGINE
	if main.btn_analog_pedals == null and main.tab_gameplay != null:
		main.btn_analog_pedals = Button.new()
		main.btn_analog_pedals.name = "BtnAnalogPedals"
		main.btn_analog_pedals.custom_minimum_size = Vector2(0, 44)
		main.btn_analog_pedals.add_theme_font_size_override("font_size", 14)
		main.btn_analog_pedals.text = "ANALOG GAS & BRAKE: " + ("ON" if main.analog_pedals else "OFF")
		main._style_button(main.btn_analog_pedals, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_analog_pedals.pressed.connect(func():
			main.analog_pedals = not main.analog_pedals
			main._touch_gas_id = -999
			main._touch_gas_val = 0.0
			main._touch_brake_id = -999
			main._touch_brake_val = 0.0
			main._save_persistent_settings()
			_refresh_settings_labels()
		)
		main.tab_gameplay.add_child(main.btn_analog_pedals)
	if main.btn_brake_reverses == null and main.tab_gameplay != null:
		main.btn_brake_reverses = _gameplay_button("BtnBrakeReverses", func(): main.brake_reverses = not main.brake_reverses)
	if main.btn_driver_in_cabin == null and main.tab_gameplay != null:
		main.btn_driver_in_cabin = _gameplay_button("BtnDriverInCabin", func(): main.occupants.set_driver_enabled(not main.occupants.driver_enabled))
	if main.btn_first_person == null and main.tab_gameplay != null:
		main.btn_first_person = _gameplay_button("BtnFirstPerson", func(): main.cameras.set_driver_eyes(not main.occupants.driver_eyes))
	if main.btn_live_repair == null and main.tab_gameplay != null:
		main.btn_live_repair = Button.new()
		main.btn_live_repair.name = "BtnLiveRepair"
		main.btn_live_repair.custom_minimum_size = Vector2(0, 44)
		main.btn_live_repair.add_theme_font_size_override("font_size", 14)
		main.btn_live_repair.text = "LIVE REPAIR: " + ("ON" if main.live_repair_enabled else "OFF")
		main._style_button(main.btn_live_repair, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_live_repair.pressed.connect(func():
			main.live_repair_enabled = not main.live_repair_enabled
			if not main.live_repair_enabled:
				main._live_repair_holding = false
				main._live_repair_auto_timer = 0.0
			main._save_persistent_settings()
			_refresh_settings_labels()
		)
		main.tab_gameplay.add_child(main.btn_live_repair)
	# Dedicated CAMERA Settings Tab (tab_idx == 5) positioned right after GAMEPLAY for instant live FOV & camera tuning!
	if main.btn_tab_camera == null and main.settings_panel != null:
		var tabs_bar := main.settings_panel.get_node_or_null("VBox/TabsBar") as HBoxContainer
		var settings_vbox := main.settings_panel.get_node_or_null("VBox") as VBoxContainer
		if tabs_bar != null and settings_vbox != null:
			main.btn_tab_camera = Button.new()
			main.btn_tab_camera.name = "BtnTabCamera"
			main.btn_tab_camera.text = "CAMERA"
			main.btn_tab_camera.custom_minimum_size = Vector2(0, 38)
			main.btn_tab_camera.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			main.btn_tab_camera.add_theme_font_size_override("font_size", 12)
			main._style_button(main.btn_tab_camera, Color(0.13, 0.16, 0.21, 0.90), Color(0.19, 0.23, 0.30, 0.96), 8)
			main.btn_tab_camera.pressed.connect(func(): _select_settings_tab(5))
			tabs_bar.add_child(main.btn_tab_camera)
			if main.btn_tab_gameplay != null and main.btn_tab_gameplay.get_parent() == tabs_bar:
				tabs_bar.move_child(main.btn_tab_camera, main.btn_tab_gameplay.get_index() + 1)

			main.tab_camera = VBoxContainer.new()
			main.tab_camera.name = "TabCamera"
			main.tab_camera.visible = false
			main.tab_camera.add_theme_constant_override("separation", 10)
			settings_vbox.add_child(main.tab_camera)
			settings_vbox.move_child(main.tab_camera, main.settings_back_btn.get_index())

			var fov_hdr := Label.new()
			fov_hdr.text = "FIELD OF VIEW (LIVE)"
			fov_hdr.add_theme_font_size_override("font_size", 13)
			fov_hdr.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
			main.tab_camera.add_child(fov_hdr)

			# Exterior FOV slider (45..110 deg) — updates live while playing!
			var ext_card := PanelContainer.new()
			main._style_panel(ext_card, Color(0.11, 0.14, 0.19, 0.90), Color(0.24, 0.30, 0.38, 0.55), 10, 14, 10, 1)
			main.tab_camera.add_child(ext_card)
			var ext_vb := VBoxContainer.new()
			ext_vb.add_theme_constant_override("separation", 6)
			ext_card.add_child(ext_vb)
			main.lbl_fov_ext = Label.new()
			main.lbl_fov_ext.text = "EXTERIOR FOV: %d°" % int(round(main.camera_fov_exterior))
			main.lbl_fov_ext.add_theme_font_size_override("font_size", 14)
			ext_vb.add_child(main.lbl_fov_ext)
			main.slider_fov_ext = HSlider.new()
			main.slider_fov_ext.name = "SliderFovExterior"
			main.slider_fov_ext.min_value = 45.0
			main.slider_fov_ext.max_value = 110.0
			main.slider_fov_ext.step = 1.0
			main.slider_fov_ext.value = main.camera_fov_exterior
			main.slider_fov_ext.custom_minimum_size = Vector2(0, 28)
			main.slider_fov_ext.value_changed.connect(func(v: float):
				main.camera_fov_exterior = clampf(v, 45.0, 110.0)
				if main.camera != null and main.camera_mode != Main.View.COCKPIT:
					main.camera.fov = main.camera_fov_exterior
				main._update_camera(0.0)
				main._save_persistent_settings()
				_refresh_settings_labels()
			)
			ext_vb.add_child(main.slider_fov_ext)

			# Cockpit / FPV FOV slider (50..115 deg, default 76 deg) — updates live while sitting in cab!
			var fpv_card := PanelContainer.new()
			main._style_panel(fpv_card, Color(0.11, 0.14, 0.19, 0.90), Color(0.24, 0.30, 0.38, 0.55), 10, 14, 10, 1)
			main.tab_camera.add_child(fpv_card)
			var fpv_vb := VBoxContainer.new()
			fpv_vb.add_theme_constant_override("separation", 6)
			fpv_card.add_child(fpv_vb)
			main.lbl_fov_fpv = Label.new()
			main.lbl_fov_fpv.text = "COCKPIT (FPV) FOV: %d°" % int(round(main.camera_fov_cockpit))
			main.lbl_fov_fpv.add_theme_font_size_override("font_size", 14)
			fpv_vb.add_child(main.lbl_fov_fpv)
			main.slider_fov_fpv = HSlider.new()
			main.slider_fov_fpv.name = "SliderFovCockpit"
			main.slider_fov_fpv.min_value = 50.0
			main.slider_fov_fpv.max_value = 115.0
			main.slider_fov_fpv.step = 1.0
			main.slider_fov_fpv.value = main.camera_fov_cockpit
			main.slider_fov_fpv.custom_minimum_size = Vector2(0, 28)
			main.slider_fov_fpv.value_changed.connect(func(v: float):
				main.camera_fov_cockpit = clampf(v, 50.0, 115.0)
				if main.camera != null and main.camera_mode == Main.View.COCKPIT:
					main.camera.fov = main.camera_fov_cockpit
				main._update_camera(0.0)
				main._save_persistent_settings()
				_refresh_settings_labels()
			)
			fpv_vb.add_child(main.slider_fov_fpv)

			var btn_fov_reset := Button.new()
			btn_fov_reset.name = "BtnResetFov"
			btn_fov_reset.text = "RESET DEFAULT FOV (65° / 76°)"
			btn_fov_reset.custom_minimum_size = Vector2(0, 40)
			btn_fov_reset.add_theme_font_size_override("font_size", 13)
			main._style_button(btn_fov_reset, Color(0.15, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
			btn_fov_reset.pressed.connect(func():
				main.camera_fov_exterior = 65.0
				main.camera_fov_cockpit = 76.0
				if main.slider_fov_ext != null: main.slider_fov_ext.value = 65.0
				if main.slider_fov_fpv != null: main.slider_fov_fpv.value = 76.0
				main._update_camera(0.0)
				main._save_persistent_settings()
				_refresh_settings_labels()
			)
			main.tab_camera.add_child(btn_fov_reset)

			var cam_beh_hdr := Label.new()
			cam_beh_hdr.text = "CAMERA BEHAVIOR & PHOTO"
			cam_beh_hdr.add_theme_font_size_override("font_size", 13)
			cam_beh_hdr.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
			main.tab_camera.add_child(cam_beh_hdr)

	var cam_target: VBoxContainer = main.tab_camera if main.tab_camera != null else (main.tab_gameplay as VBoxContainer)
	if cam_target != null and cam_target.get_node_or_null("FpvCameraStyle") == null:
		var fpv_row := HBoxContainer.new()
		fpv_row.name = "FpvCameraStyle"
		fpv_row.add_theme_constant_override("separation", 8)
		cam_target.add_child(fpv_row)
		var fpv_title := Label.new()
		fpv_title.name = "LblFpvCamStyleTitle"
		fpv_title.text = Loc.t("FIRST-PERSON CAMERA", "КАМЕРА В САЛОНЕ")
		fpv_title.add_theme_font_size_override("font_size", 13)
		fpv_title.add_theme_color_override("font_color", Color(0.84, 0.88, 0.94))
		fpv_row.add_child(fpv_title)
		main._fpv_cam_style_buttons.clear()
		var fpv_group := ButtonGroup.new()
		var fpv_names := ["FpvClassic", "FpvDynamic"]
		for idx in 2:
			var b := _choice(fpv_group)
			b.name = fpv_names[idx]
			b.button_pressed = ((idx == 1) == main.camera_dynamic_fpv)
			var is_dyn := (idx == 1)
			b.pressed.connect(func():
				main.set_dynamic_fpv_camera(is_dyn)
			)
			fpv_row.add_child(b)
			main._fpv_cam_style_buttons.append(b)
		var fpv_hint := Label.new()
		fpv_hint.name = "FpvCamStyleHint"
		fpv_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		fpv_hint.add_theme_font_size_override("font_size", 12)
		fpv_hint.add_theme_color_override("font_color", Color(0.66, 0.72, 0.80))
		cam_target.add_child(fpv_hint)
		main._fpv_cam_style_hint = fpv_hint
	if main.btn_cam_auto_return == null and cam_target != null:
		main.btn_cam_auto_return = Button.new()
		main.btn_cam_auto_return.name = "BtnCamAutoReturn"
		main.btn_cam_auto_return.custom_minimum_size = Vector2(0, 44)
		main.btn_cam_auto_return.add_theme_font_size_override("font_size", 14)
		main.btn_cam_auto_return.text = "CAMERA AUTO-RETURN: " + ("ON" if main.cam_auto_return else "OFF")
		main._style_button(main.btn_cam_auto_return, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_cam_auto_return.pressed.connect(func():
			main.cam_auto_return = not main.cam_auto_return
			main._save_persistent_settings()
			_refresh_settings_labels()
		)
		cam_target.add_child(main.btn_cam_auto_return)
	if main.btn_cam_reverse_look == null and cam_target != null:
		main.btn_cam_reverse_look = Button.new()
		main.btn_cam_reverse_look.name = "BtnCamReverseLook"
		main.btn_cam_reverse_look.custom_minimum_size = Vector2(0, 44)
		main.btn_cam_reverse_look.add_theme_font_size_override("font_size", 14)
		main.btn_cam_reverse_look.text = "REVERSE LOOK CAMERA: " + ("ON" if main.cam_reverse_look else "OFF")
		main._style_button(main.btn_cam_reverse_look, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_cam_reverse_look.pressed.connect(func():
			main.cam_reverse_look = not main.cam_reverse_look
			if not main.cam_reverse_look:
				main._cam_reverse_active = false
			main._save_persistent_settings()
			_refresh_settings_labels()
		)
		cam_target.add_child(main.btn_cam_reverse_look)
	if main.btn_node_grab_mesh == null and main.tab_gameplay != null:
		main.btn_node_grab_mesh = Button.new()
		main.btn_node_grab_mesh.name = "BtnNodeGrabMesh"
		main.btn_node_grab_mesh.custom_minimum_size = Vector2(0, 44)
		main.btn_node_grab_mesh.add_theme_font_size_override("font_size", 14)
		main.btn_node_grab_mesh.text = "NODE GRABBER MESH: " + ("ON" if main.node_grab_mesh_visible else "OFF")
		main._style_button(main.btn_node_grab_mesh, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_node_grab_mesh.pressed.connect(func():
			main.node_grab_mesh_visible = not main.node_grab_mesh_visible
			main._save_persistent_settings()
			_refresh_settings_labels()
		)
		main.tab_gameplay.add_child(main.btn_node_grab_mesh)
	if main.btn_language == null and main.tab_gameplay != null:
		main.btn_language = Button.new()
		main.btn_language.name = "BtnLanguage"
		main.btn_language.custom_minimum_size = Vector2(0, 44)
		main.btn_language.add_theme_font_size_override("font_size", 14)
		main._style_button(main.btn_language, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_language.pressed.connect(func():
			main.set_language("ru" if main.language_code == "en" else "en")
		)
		main.tab_gameplay.add_child(main.btn_language)
		main.tab_gameplay.move_child(main.btn_language, 0)
	if main.btn_steering_mode == null and main.tab_gameplay != null:
		main.btn_steering_mode = Button.new()
		main.btn_steering_mode.name = "BtnSteeringMode"
		main.btn_steering_mode.custom_minimum_size = Vector2(0, 44)
		main.btn_steering_mode.add_theme_font_size_override("font_size", 14)
		main._style_button(main.btn_steering_mode, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_steering_mode.pressed.connect(func():
			main.steering_mode = (main.steering_mode + 1) % Main.STEERING_MODE_LABELS.size()
			main._wheel_touch_id = -999
			if main.touch_steering_wheel != null:
				main.touch_steering_wheel.release_touch()
			main._save_persistent_settings()
			_refresh_settings_labels()
		)
		main.tab_gameplay.add_child(main.btn_steering_mode)
	if main.btn_fire_enabled == null and main.tab_gameplay != null:
		main.btn_fire_enabled = Button.new()
		main.btn_fire_enabled.name = "BtnFireEnabled"
		main.btn_fire_enabled.custom_minimum_size = Vector2(0, 44)
		main.btn_fire_enabled.add_theme_font_size_override("font_size", 14)
		main._style_button(main.btn_fire_enabled, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_fire_enabled.pressed.connect(func():
			main.fire_enabled = not main.fire_enabled
			main.sim_node.set_fire_enabled(main.fire_enabled)
			main._save_persistent_settings()
			_refresh_settings_labels()
		)
		main.tab_gameplay.add_child(main.btn_fire_enabled)
	if main.btn_simplified_traffic == null and main.tab_gameplay != null:
		main.btn_simplified_traffic = Button.new()
		main.btn_simplified_traffic.name = "BtnSimplifiedTraffic"
		main.btn_simplified_traffic.custom_minimum_size = Vector2(0, 44)
		main.btn_simplified_traffic.add_theme_font_size_override("font_size", 14)
		main._style_button(main.btn_simplified_traffic, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_simplified_traffic.pressed.connect(func():
			if main.traffic != null:
				main.traffic.set_simplified(not main.traffic.simplified)
			_refresh_settings_labels()
		)
		main.tab_gameplay.add_child(main.btn_simplified_traffic)
		main._simplified_traffic_hint = Label.new()
		main._simplified_traffic_hint.name = "LblSimplifiedTrafficHint"
		main._simplified_traffic_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		main._simplified_traffic_hint.add_theme_font_size_override("font_size", 12)
		main._simplified_traffic_hint.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		main.tab_gameplay.add_child(main._simplified_traffic_hint)
	if main.btn_mech_auto_open == null and main.tab_gameplay != null:
		main.btn_mech_auto_open = Button.new()
		main.btn_mech_auto_open.name = "BtnMechAutoOpen"
		main.btn_mech_auto_open.custom_minimum_size = Vector2(0, 44)
		main.btn_mech_auto_open.add_theme_font_size_override("font_size", 14)
		main._style_button(main.btn_mech_auto_open, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_mech_auto_open.pressed.connect(func():
			main.mech_panel_auto_open = not main.mech_panel_auto_open
			main._save_persistent_settings()
			_refresh_settings_labels()
		)
		main.tab_gameplay.add_child(main.btn_mech_auto_open)
	if main.btn_show_fps == null and main.tab_gameplay != null:
		var hud_hdr := Label.new()
		hud_hdr.text = "HUD & INDICATORS"
		hud_hdr.add_theme_font_size_override("font_size", 13)
		hud_hdr.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
		main.tab_gameplay.add_child(hud_hdr)

		main.btn_show_fps = Button.new()
		main.btn_show_fps.name = "BtnShowFps"
		main.btn_show_fps.custom_minimum_size = Vector2(0, 44)
		main.btn_show_fps.add_theme_font_size_override("font_size", 14)
		main._style_button(main.btn_show_fps, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_show_fps.pressed.connect(func():
			main.show_fps_counter = not main.show_fps_counter
			main._save_persistent_settings()
			_refresh_settings_labels()
			main._update_status_pill_display()
		)
		main.tab_gameplay.add_child(main.btn_show_fps)

		main.btn_show_vehicle_name = Button.new()
		main.btn_show_vehicle_name.name = "BtnShowVehicleName"
		main.btn_show_vehicle_name.custom_minimum_size = Vector2(0, 44)
		main.btn_show_vehicle_name.add_theme_font_size_override("font_size", 14)
		main._style_button(main.btn_show_vehicle_name, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_show_vehicle_name.pressed.connect(func():
			main.show_vehicle_name = not main.show_vehicle_name
			main._save_persistent_settings()
			_refresh_settings_labels()
			main._update_status_pill_display()
		)
		main.tab_gameplay.add_child(main.btn_show_vehicle_name)

		main.btn_show_damage_counter = Button.new()
		main.btn_show_damage_counter.name = "BtnShowDamageCounter"
		main.btn_show_damage_counter.custom_minimum_size = Vector2(0, 44)
		main.btn_show_damage_counter.add_theme_font_size_override("font_size", 14)
		main._style_button(main.btn_show_damage_counter, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_show_damage_counter.pressed.connect(func():
			main.show_damage_counter = not main.show_damage_counter
			main._save_persistent_settings()
			_refresh_settings_labels()
			main._update_status_pill_display()
		)
		main.tab_gameplay.add_child(main.btn_show_damage_counter)

		main.btn_show_damage_diagram = Button.new()
		main.btn_show_damage_diagram.name = "BtnShowDamageDiagram"
		main.btn_show_damage_diagram.custom_minimum_size = Vector2(0, 44)
		main.btn_show_damage_diagram.add_theme_font_size_override("font_size", 14)
		main._style_button(main.btn_show_damage_diagram, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_show_damage_diagram.pressed.connect(func():
			main.show_damage_diagram = not main.show_damage_diagram
			main._save_persistent_settings()
			_refresh_settings_labels()
			main._update_touch_controls_visibility()
		)
		main.tab_gameplay.add_child(main.btn_show_damage_diagram)

		main.btn_hud_gauge_style = Button.new()
		main.btn_hud_gauge_style.name = "BtnHudGaugeStyle"
		main.btn_hud_gauge_style.custom_minimum_size = Vector2(0, 44)
		main.btn_hud_gauge_style.add_theme_font_size_override("font_size", 14)
		main._style_button(main.btn_hud_gauge_style, RixofUI.COL_CARD, RixofUI.COL_ASPHALT_HOVER, 12)
		main.btn_hud_gauge_style.pressed.connect(func():
			main.hud_minimal_gauges = not main.hud_minimal_gauges
			if main.gauge_cluster != null:
				main.gauge_cluster.minimal_mode = main.hud_minimal_gauges
			main._save_persistent_settings()
			_refresh_settings_labels()
		)
		main.tab_gameplay.add_child(main.btn_hud_gauge_style)

		main.btn_ui_theme = Button.new()
		main.btn_ui_theme.name = "BtnUiTheme"
		main.btn_ui_theme.custom_minimum_size = Vector2(0, 44)
		main.btn_ui_theme.add_theme_font_size_override("font_size", 14)
		RixofUI.style_button(main.btn_ui_theme, RixofUI.COL_CARD, RixofUI.COL_ASPHALT_HOVER, 12)
		main.btn_ui_theme.pressed.connect(func(): main.open_theme_picker(false))
		if main.tab_graphics != null:
			main.tab_graphics.add_child(main.btn_ui_theme)
			var screen_idx := main.tab_graphics.get_node("ScreenMode").get_index() + 1 if main.tab_graphics.has_node("ScreenMode") else 0
			main.tab_graphics.move_child(main.btn_ui_theme, mini(screen_idx, main.tab_graphics.get_child_count() - 1))
		else:
			main.tab_gameplay.add_child(main.btn_ui_theme)
	if main.btn_cockpit_gauges == null and cam_target != null:
		main.btn_cockpit_gauges = Button.new()
		main.btn_cockpit_gauges.name = "BtnCockpitGauges"
		main.btn_cockpit_gauges.custom_minimum_size = Vector2(0, 44)
		main.btn_cockpit_gauges.add_theme_font_size_override("font_size", 14)
		main._style_button(main.btn_cockpit_gauges, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_cockpit_gauges.pressed.connect(func():
			main.show_cockpit_hud_gauges = not main.show_cockpit_hud_gauges
			main._save_persistent_settings()
			_refresh_settings_labels()
		)
		cam_target.add_child(main.btn_cockpit_gauges)
	if main.btn_photo_watermark == null and cam_target != null:
		main.btn_photo_watermark = Button.new()
		main.btn_photo_watermark.name = "BtnPhotoWatermark"
		main.btn_photo_watermark.custom_minimum_size = Vector2(0, 44)
		main.btn_photo_watermark.add_theme_font_size_override("font_size", 14)
		main._style_button(main.btn_photo_watermark, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_photo_watermark.pressed.connect(func():
			main.photo_watermark_enabled = not main.photo_watermark_enabled
			main._save_persistent_settings()
			_refresh_settings_labels()
		)
		cam_target.add_child(main.btn_photo_watermark)
	if _smoke_hint == null and main.tab_graphics != null:
		_smoke_hint = Label.new()
		_smoke_hint.name = "UltraSmokeHint"
		_smoke_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_smoke_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_smoke_hint.add_theme_font_size_override("font_size", 13)
		_smoke_hint.add_theme_color_override("font_color", Color(0.76, 0.81, 0.88))
		main.tab_graphics.add_child(_smoke_hint)
		main.tab_graphics.move_child(_smoke_hint, main.btn_tire_smoke.get_index() + 1)
	if main.btn_tracks_lifetime == null and main.tab_graphics != null:
		main.btn_tracks_lifetime = Button.new()
		main.btn_tracks_lifetime.name = "BtnTracksLifetime"
		main.btn_tracks_lifetime.custom_minimum_size = Vector2(0, 44)
		main.btn_tracks_lifetime.add_theme_font_size_override("font_size", 14)
		main._style_button(main.btn_tracks_lifetime, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_tracks_lifetime.pressed.connect(func():
			main.tracks_lifetime_idx = (main.tracks_lifetime_idx + 1) % main.tire_effects.TRACK_LIFETIME_OPTIONS.size()
			main.tire_effects.set_tracks_lifetime_idx(main.tracks_lifetime_idx)
			main._save_persistent_settings()
			_refresh_settings_labels()
		)
		main.tab_graphics.add_child(main.btn_tracks_lifetime)

	# Quick 1-tap Slow-Mo stopwatch icon button right beside Lights in TopBar
	if main.quick_slowmo_btn == null and main.slowmo_btn != null and main.slowmo_btn.get_parent() != null:
		main.quick_slowmo_btn = Button.new()
		main.quick_slowmo_btn.name = "BtnQuickSlowMo"
		main.quick_slowmo_btn.text = ""
		main.quick_slowmo_btn.focus_mode = Control.FOCUS_NONE
		main.quick_slowmo_btn.custom_minimum_size = Vector2(46, 44)
		var sm_ic := preload("res://scripts/HudIcon.gd").new()
		sm_ic.name = "Icon"
		sm_ic.icon_type = "slowmo"
		sm_ic.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		main.quick_slowmo_btn.add_child(sm_ic)
		main._style_topbar_btn(main.quick_slowmo_btn, false, false)
		main.quick_slowmo_btn.pressed.connect(func(): main.toggle_quick_slowmo())
		var ahb := main.slowmo_btn.get_parent()
		ahb.add_child(main.quick_slowmo_btn)
		ahb.move_child(main.quick_slowmo_btn, main.slowmo_btn.get_index())
		main.quick_slowmo_btn.visible = true
		main._rebuild_topbar_separators()
	# Quick radio: kept in TopBar container for compatibility, surfaced in Radial -> Electrics.
	if main.quick_radio_btn == null and main.quick_slowmo_btn != null and main.radio != null:
		main.quick_radio_btn = Button.new()
		main.quick_radio_btn.name = "BtnQuickRadio"
		main.quick_radio_btn.text = "FM"
		main.quick_radio_btn.focus_mode = Control.FOCUS_NONE
		main.quick_radio_btn.custom_minimum_size = Vector2(50, 44)
		main.quick_radio_btn.add_theme_font_size_override("font_size", 14)
		RixofUI.apply_mono(main.quick_radio_btn, true)
		main._style_topbar_btn(main.quick_radio_btn, false, false)
		main.quick_radio_btn.pressed.connect(func(): main.toggle_radio_panel())
		var rhb := main.quick_slowmo_btn.get_parent()
		rhb.add_child(main.quick_radio_btn)
		rhb.move_child(main.quick_radio_btn, main.quick_slowmo_btn.get_index())
		main.quick_radio_btn.visible = false
		main._rebuild_topbar_separators()
	# Missions board (only in MISSIONS mode).
	if main.quick_missions_btn == null and main.quick_radio_btn != null and main.missions != null:
		main.quick_missions_btn = Button.new()
		main.quick_missions_btn.name = "BtnQuickMissions"
		main.quick_missions_btn.text = Loc.t("MISSIONS", "ЗАДАНИЯ")
		main.quick_missions_btn.focus_mode = Control.FOCUS_NONE
		main.quick_missions_btn.custom_minimum_size = Vector2(50, 44)
		main.quick_missions_btn.add_theme_font_size_override("font_size", 14)
		RixofUI.apply_mono(main.quick_missions_btn, true)
		main._style_topbar_btn(main.quick_missions_btn, false, false)
		main.quick_missions_btn.pressed.connect(func():
			main.missions.toggle_board()
			main._refresh_quick_missions_btn())
		main.missions.board.visibility_changed.connect(main._refresh_quick_missions_btn)
		var mhb := main.quick_radio_btn.get_parent()
		mhb.add_child(main.quick_missions_btn)
		mhb.move_child(main.quick_missions_btn, main.quick_radio_btn.get_index())
		main.quick_missions_btn.visible = main.missions_mode
		main._rebuild_topbar_separators()
	# Traffic (BETA): surfaced in Radial -> World & AI, node kept in TopBar container hidden.
	if main.quick_traffic_btn == null and main.quick_radio_btn != null and main.traffic != null:
		main.quick_traffic_btn = Button.new()
		main.quick_traffic_btn.name = "BtnQuickTraffic"
		main.quick_traffic_btn.text = Loc.t("TRAFFIC", "ТРАФИК")
		main.quick_traffic_btn.focus_mode = Control.FOCUS_NONE
		main.quick_traffic_btn.custom_minimum_size = Vector2(50, 44)
		main.quick_traffic_btn.add_theme_font_size_override("font_size", 14)
		RixofUI.apply_mono(main.quick_traffic_btn, true)
		main._style_topbar_btn(main.quick_traffic_btn, false, false)
		main.quick_traffic_btn.pressed.connect(func(): main.toggle_traffic_panel())
		var thb := main.quick_radio_btn.get_parent()
		thb.add_child(main.quick_traffic_btn)
		thb.move_child(main.quick_traffic_btn, main.quick_radio_btn.get_index() + 1)
		main.quick_traffic_btn.visible = false
		main._rebuild_topbar_separators()

	# Touch Steering Wheel + Tilt indicator inside left_pad (swapped cleanly by steering_mode!)
	if main.touch_steering_wheel == null and main.left_pad != null:
		main.touch_steering_wheel = Main.TOUCH_WHEEL_SCRIPT.new()
		main.touch_steering_wheel.name = "TouchSteeringWheel"
		main.touch_steering_wheel.custom_minimum_size = Vector2(236, 236)
		main.touch_steering_wheel.visible = false
		main.left_pad.add_child(main.touch_steering_wheel)
	if main.tilt_indicator_panel == null and main.left_pad != null:
		main.tilt_indicator_panel = PanelContainer.new()
		main.tilt_indicator_panel.name = "TiltIndicatorPanel"
		main.tilt_indicator_panel.custom_minimum_size = Vector2(176, 44)
		main.tilt_indicator_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
		main.tilt_indicator_panel.visible = false
		main._style_panel(main.tilt_indicator_panel, Color(0.07, 0.09, 0.13, 0.86), Color(0.28, 0.34, 0.44, 0.72), 10, 10, 6, 1)
		var tvb := VBoxContainer.new()
		tvb.mouse_filter = Control.MOUSE_FILTER_IGNORE
		tvb.add_theme_constant_override("separation", 4)
		main.tilt_indicator_panel.add_child(tvb)
		var tlbl := Label.new()
		tlbl.text = "TILT STEER"
		tlbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		tlbl.add_theme_font_size_override("font_size", 10)
		tlbl.add_theme_color_override("font_color", Color(0.76, 0.82, 0.90))
		tlbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		tvb.add_child(tlbl)
		var track_c := Control.new()
		track_c.custom_minimum_size = Vector2(150, 10)
		track_c.mouse_filter = Control.MOUSE_FILTER_IGNORE
		tvb.add_child(track_c)
		var track_bg := ColorRect.new()
		track_bg.color = Color(0.16, 0.20, 0.26, 0.95)
		track_bg.set_anchors_preset(Control.PRESET_FULL_RECT)
		track_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
		track_c.add_child(track_bg)
		main.tilt_indicator_bar = ColorRect.new()
		main.tilt_indicator_bar.color = Color(0.95, 0.44, 0.14, 0.98)
		main.tilt_indicator_bar.size = Vector2(14, 10)
		main.tilt_indicator_bar.position = Vector2(68, 0)
		main.tilt_indicator_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
		track_c.add_child(main.tilt_indicator_bar)
		main.left_pad.add_child(main.tilt_indicator_panel)

	main._build_photo_mode_overlay()
	main.sim_node.set_fire_enabled(main.fire_enabled)
	main.tire_effects.set_tracks_lifetime_idx(main.tracks_lifetime_idx)
	if main.btn_time_of_day == null and main.tab_graphics != null:
		main.btn_time_of_day = Button.new()
		main.btn_time_of_day.name = "BtnTimeOfDay"
		main.btn_time_of_day.custom_minimum_size = Vector2(0, 44)
		main.btn_time_of_day.add_theme_font_size_override("font_size", 14)
		main.btn_time_of_day.text = "TIME OF DAY: " + main._time_of_day_text()
		main._style_button(main.btn_time_of_day, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_time_of_day.pressed.connect(func():
			main.set_time_of_day((main.time_of_day + 1) % 3)
		)
		main.tab_graphics.add_child(main.btn_time_of_day)
	if main.btn_reflections == null and main.tab_graphics != null:
		main.btn_reflections = Button.new()
		main.btn_reflections.name = "BtnReflections"
		main.btn_reflections.custom_minimum_size = Vector2(0, 44)
		main.btn_reflections.add_theme_font_size_override("font_size", 14)
		main.btn_reflections.text = "REFLECTIONS: " + Main.REFLECT_MIRROR_LABELS[clampi(main.reflections_quality, 0, 3)]
		main._style_button(main.btn_reflections, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_reflections.pressed.connect(func():
			main.reflections_quality = (main.reflections_quality + 1) % 4
			main._probe_force_refresh = true
			main._sync_gfx_preset_state()
			main._apply_graphics_settings()
			main._save_persistent_settings()
			_refresh_settings_labels()
		)
		main.tab_graphics.add_child(main.btn_reflections)
	if main.btn_mirrors == null and main.tab_graphics != null:
		main.btn_mirrors = Button.new()
		main.btn_mirrors.name = "BtnMirrors"
		main.btn_mirrors.custom_minimum_size = Vector2(0, 44)
		main.btn_mirrors.add_theme_font_size_override("font_size", 14)
		main.btn_mirrors.text = "MIRRORS: " + Main.REFLECT_MIRROR_LABELS[clampi(main.mirrors_quality, 0, 3)]
		main._style_button(main.btn_mirrors, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_mirrors.pressed.connect(func():
			main.mirrors_quality = (main.mirrors_quality + 1) % 4
			main._sync_gfx_preset_state()
			main._apply_graphics_settings()
			main._save_persistent_settings()
			_refresh_settings_labels()
		)
		main.tab_graphics.add_child(main.btn_mirrors)
	if main.btn_winter == null and main.tab_graphics != null:
		var whdr := Label.new()
		whdr.name = "WinterHeader"
		whdr.text = Loc.t("WEATHER AND SEASON", "ПОГОДА И СЕЗОН")
		whdr.add_theme_font_size_override("font_size", 13)
		whdr.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
		main.tab_graphics.add_child(whdr)
		main.btn_weather = _winter_button("BtnWeather", func(): Main.WEATHER_PANEL_SCRIPT.window(main))
		main.weather.changed.connect(_refresh_settings_labels)
		main.btn_winter = _winter_button("BtnWinter", func():
			main.set_winter_mode(not main.winter_mode)
			_refresh_settings_labels()
		)
		main._attach_beta_badge(main.btn_winter, "BETA")
		main.btn_snow_depth = _winter_button("BtnSnowDepth", func():
			main.set_snow_depth_level((main.snow_depth_level + 1) % 4)
			_refresh_settings_labels()
		)
	if main.btn_light_shadow_dist == null and main.tab_graphics != null:
		var lhdr := Label.new()
		lhdr.text = "ADVANCED LIGHTING"
		lhdr.add_theme_font_size_override("font_size", 13)
		lhdr.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
		main.tab_graphics.add_child(lhdr)

		main.btn_light_shadow_dist = Button.new()
		main.btn_light_shadow_dist.name = "BtnLightShadowDist"
		main.btn_light_shadow_dist.custom_minimum_size = Vector2(0, 44)
		main.btn_light_shadow_dist.add_theme_font_size_override("font_size", 14)
		main._style_button(main.btn_light_shadow_dist, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_light_shadow_dist.pressed.connect(func():
			main.light_shadow_dist_idx = (main.light_shadow_dist_idx + 1) % 3
			main._apply_graphics_settings()
			main._save_persistent_settings()
			_refresh_settings_labels()
		)
		main.tab_graphics.add_child(main.btn_light_shadow_dist)

		main.btn_light_headlights = Button.new()
		main.btn_light_headlights.name = "BtnLightHeadlights"
		main.btn_light_headlights.custom_minimum_size = Vector2(0, 44)
		main.btn_light_headlights.add_theme_font_size_override("font_size", 14)
		main._style_button(main.btn_light_headlights, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_light_headlights.pressed.connect(func():
			main.light_dynamic_headlights = not main.light_dynamic_headlights
			main._update_road_headlights()
			main._save_persistent_settings()
			_refresh_settings_labels()
		)
		main.tab_graphics.add_child(main.btn_light_headlights)

		main.btn_light_bloom = Button.new()
		main.btn_light_bloom.name = "BtnLightBloom"
		main.btn_light_bloom.custom_minimum_size = Vector2(0, 44)
		main.btn_light_bloom.add_theme_font_size_override("font_size", 14)
		main._style_button(main.btn_light_bloom, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_light_bloom.pressed.connect(func():
			main.light_bloom_enabled = not main.light_bloom_enabled
			main._apply_graphics_settings()
			main._save_persistent_settings()
			_refresh_settings_labels()
		)
		main.tab_graphics.add_child(main.btn_light_bloom)

		main.btn_gfx_scratches = Button.new()
		main.btn_gfx_scratches.name = "BtnGfxScratches"
		main.btn_gfx_scratches.custom_minimum_size = Vector2(0, 44)
		main.btn_gfx_scratches.add_theme_font_size_override("font_size", 14)
		main._style_button(main.btn_gfx_scratches, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main._attach_beta_badge(main.btn_gfx_scratches, "BETA")
		main.btn_gfx_scratches.pressed.connect(func():
			main.scratches_enabled = not main.scratches_enabled
			main._apply_graphics_settings()
			main._save_persistent_settings()
			_refresh_settings_labels()
		)
		main.tab_graphics.add_child(main.btn_gfx_scratches)

		var tod_card := PanelContainer.new()
		main._style_panel(tod_card, Color(0.11, 0.14, 0.19, 0.90), Color(0.24, 0.30, 0.38, 0.55), 10, 14, 10, 1)
		main.tab_graphics.add_child(tod_card)
		var tod_vb := VBoxContainer.new()
		tod_vb.add_theme_constant_override("separation", 6)
		tod_card.add_child(tod_vb)
		main.lbl_time_of_day = Label.new()
		main.lbl_time_of_day.text = Loc.tr_text("CLOCK: " + Main.LIGHTING.format_clock(main.time_hours))
		main.lbl_time_of_day.add_theme_font_size_override("font_size", 14)
		tod_vb.add_child(main.lbl_time_of_day)
		main.slider_time_of_day = HSlider.new()
		main.slider_time_of_day.name = "SliderTimeOfDay"
		main.slider_time_of_day.min_value = 0.0
		main.slider_time_of_day.max_value = 23.75
		main.slider_time_of_day.step = 0.25
		main.slider_time_of_day.value = main.time_hours
		main.slider_time_of_day.custom_minimum_size = Vector2(0, 28)
		main.slider_time_of_day.value_changed.connect(func(v: float):
			main.set_time_hours(v)
		)
		tod_vb.add_child(main.slider_time_of_day)
		main.btn_time_flow = Button.new()
		main.btn_time_flow.name = "BtnTimeFlow"
		main.btn_time_flow.custom_minimum_size = Vector2(0, 40)
		main.btn_time_flow.add_theme_font_size_override("font_size", 14)
		main.btn_time_flow.text = Loc.tr_text("TIME FLOW: " + ("ON" if main.time_flow_enabled else "OFF"))
		main._style_button(main.btn_time_flow, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_time_flow.pressed.connect(func():
			main.time_flow_enabled = not main.time_flow_enabled
			main._time_flow_accum = 0.0
			main._save_persistent_settings()
			_refresh_settings_labels()
		)
		tod_vb.add_child(main.btn_time_flow)

		var exp_card := PanelContainer.new()
		main._style_panel(exp_card, Color(0.11, 0.14, 0.19, 0.90), Color(0.24, 0.30, 0.38, 0.55), 10, 14, 10, 1)
		main.tab_graphics.add_child(exp_card)
		var exp_vb := VBoxContainer.new()
		exp_vb.add_theme_constant_override("separation", 6)
		exp_card.add_child(exp_vb)
		main.lbl_light_exposure = Label.new()
		main.lbl_light_exposure.text = "EXPOSURE / BRIGHTNESS: %d%%" % int(round(main.light_exposure_scale * 100.0))
		main.lbl_light_exposure.add_theme_font_size_override("font_size", 14)
		exp_vb.add_child(main.lbl_light_exposure)
		main.slider_light_exposure = HSlider.new()
		main.slider_light_exposure.name = "SliderLightExposure"
		main.slider_light_exposure.min_value = 0.70
		main.slider_light_exposure.max_value = 1.35
		main.slider_light_exposure.step = 0.05
		main.slider_light_exposure.value = main.light_exposure_scale
		main.slider_light_exposure.custom_minimum_size = Vector2(0, 28)
		main.slider_light_exposure.value_changed.connect(func(v: float):
			main.light_exposure_scale = clampf(v, 0.70, 1.35)
			main._apply_graphics_settings()
			main._save_persistent_settings()
			_refresh_settings_labels()
		)
		exp_vb.add_child(main.slider_light_exposure)

	if main.btn_audio_acoustics == null and main.tab_audio != null:
		main.btn_audio_acoustics = Button.new()
		main.btn_audio_acoustics.name = "BtnAudioAcoustics"
		main.btn_audio_acoustics.custom_minimum_size = Vector2(0, 44)
		main.btn_audio_acoustics.add_theme_font_size_override("font_size", 14)
		main._style_button(main.btn_audio_acoustics, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_audio_acoustics.pressed.connect(func():
			main.audio_acoustics_enabled = not main.audio_acoustics_enabled
			if main.vehicle_audio != null and not main.audio_acoustics_enabled and main.vehicle_audio.has_method("update_acoustics"):
				main.vehicle_audio.update_acoustics(false, 0.0, 0.0, 5.0, 1.0)
			main._save_persistent_settings()
			_refresh_settings_labels()
		)
		main.tab_audio.add_child(main.btn_audio_acoustics)

	# Sound mix: engine / effects / radio volumes (all vehicles and mods).
	if main.mix_sliders.is_empty() and main.tab_audio != null:
		var vol_row: Control = main.tab_audio.get_node_or_null("VolRow")
		var at := vol_row.get_index() + 1 if vol_row != null else main.tab_audio.get_child_count()
		for spec in [
			["engine", "ENGINE", "ДВИГАТЕЛЬ", "SliderMixEngine"],
			["effects", "EFFECTS (impacts, tyres, horn, wind)", "ЭФФЕКТЫ (удары, шины, гудок, ветер)", "SliderMixEffects"],
			["radio", "RADIO (in the cabin)", "РАДИО (в салоне)", "SliderMixRadio"],
			["radio_out", "RADIO (outside the car)", "РАДИО (снаружи машины)", "SliderMixRadioOut"],
		]:
			var key: String = spec[0]
			var row := HBoxContainer.new()
			row.add_theme_constant_override("separation", 8)
			var lt := Label.new()
			RixofUI.bind_loc(lt, str(spec[1]), str(spec[2]))
			lt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			lt.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			row.add_child(lt)
			var sl := HSlider.new()
			sl.name = spec[3]
			sl.custom_minimum_size = Vector2(180, 28)
			sl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			sl.min_value = 0.0
			sl.max_value = 150.0
			sl.step = 5.0
			row.add_child(sl)
			var lv := Label.new()
			lv.custom_minimum_size = Vector2(52, 0)
			lv.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			row.add_child(lv)
			sl.value = main.get_mix_volume(key) * 100.0
			lv.text = "%d%%" % int(round(sl.value))
			sl.value_changed.connect(func(v: float):
				main.set_mix_volume(key, v / 100.0, false)
				lv.text = "%d%%" % int(round(v)))
			sl.drag_ended.connect(func(_c: bool): main._save_persistent_settings())
			main.tab_audio.add_child(row)
			main.tab_audio.move_child(row, at)
			at += 1
			main.mix_sliders[key] = sl
		var mix_hint := Label.new()
		RixofUI.bind_loc(mix_hint,
			"100% = how the vehicle / mod sounds by default. Turn the engine down or the radio up if a loud mod drowns the music.",
			"100% — как звучит машина / мод по умолчанию. Если громкий мод заглушает музыку — убавьте двигатель или прибавьте радио.")
		mix_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		mix_hint.add_theme_font_size_override("font_size", 12)
		mix_hint.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		main.tab_audio.add_child(mix_hint)
		main.tab_audio.move_child(mix_hint, at)

	if main.btn_radio_folder == null and main.tab_audio != null and main.radio != null:
		main.btn_radio_folder = Button.new()
		main.btn_radio_folder.name = "BtnRadioFolder"
		main.btn_radio_folder.custom_minimum_size = Vector2(0, 44)
		main.btn_radio_folder.add_theme_font_size_override("font_size", 14)
		main.btn_radio_folder.clip_text = true
		main._style_button(main.btn_radio_folder, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		main.btn_radio_folder.pressed.connect(func(): main.radio.pick_folder())
		main.radio.library_changed.connect(_refresh_settings_labels)
		main.tab_audio.add_child(main.btn_radio_folder)

	_setup_settings_scroll()
	_select_settings_tab(main.active_settings_tab)
	main._apply_analog_pedals_mode()

func _refresh_settings_labels() -> void:
	main.sens_val_label.text = "%.1fx" % main.steering_sensitivity
	main.scale_val_label.text = ("AUTO (%.2fx)" % main.ui_scale_effective) if main.ui_scale_auto else ("%.2fx" % main.ui_scale_manual)
	main.vol_val_label.text = "%d%%" % int(round(main.sound_volume * 100.0))
	if absf(main.vol_slider.value - main.sound_volume * 100.0) > 0.5:
		main.vol_slider.value = main.sound_volume * 100.0
	if main.btn_language != null:
		main.btn_language.text = "ЯЗЫК: РУССКИЙ" if main.language_code == "ru" else "LANGUAGE: ENGLISH"
	main.btn_gearbox_mode.text = "GEARBOX: " + ["AUTOMATIC", "SEMI-AUTO", "MANUAL + CLUTCH"][main.gearbox_mode]
	if main.btn_brake_reverses != null:
		main.btn_brake_reverses.text = Loc.t("BRAKE ENGAGES REVERSE: ", "ТОРМОЗ ВКЛЮЧАЕТ ЗАДНЮЮ: ") + (Loc.t("ON", "ВКЛ") if main.brake_reverses else Loc.t("OFF", "ВЫКЛ"))
	if main.btn_driver_in_cabin != null:
		main.btn_driver_in_cabin.text = Loc.t("DRIVER IN CABIN: ", "ВОДИТЕЛЬ В КАБИНЕ: ") + (Loc.t("ON", "ВКЛ") if main.occupants.driver_enabled else Loc.t("OFF", "ВЫКЛ"))
	if main.btn_first_person != null:
		main.btn_first_person.text = Loc.t("FIRST PERSON: ", "ВИД ИЗ САЛОНА: ") + (Loc.t("EYES OF THE DRIVER", "ГЛАЗАМИ ВОДИТЕЛЯ") if main.occupants.driver_eyes else Loc.t("CABIN CAMERA", "КАМЕРА САЛОНА"))
	main.btn_auto_start.text = "AUTO-START ENGINE: " + ("ON" if main.auto_start_engine else "OFF")
	if main.btn_analog_pedals != null:
		main.btn_analog_pedals.text = "ANALOG GAS & BRAKE: " + ("ON" if main.analog_pedals else "OFF")
	if main._edge_margin_lbl != null:
		main._edge_margin_lbl.text = "%d px" % int(round(main.hud_edge_margin))
	if main.btn_camera_style != null:
		main.btn_camera_style.text = "CAMERA: " + ("STATIC" if main.camera_static else "DYNAMIC")
	if main.tab_camera != null:
		var fpv_row := main.tab_camera.get_node_or_null("FpvCameraStyle")
		if fpv_row != null:
			var tl := fpv_row.get_node_or_null("LblFpvCamStyleTitle") as Label
			if tl != null:
				tl.text = Loc.t("FIRST-PERSON CAMERA", "КАМЕРА В САЛОНЕ")
		if main._fpv_cam_style_buttons.size() >= 2:
			main._fpv_cam_style_buttons[0].text = Loc.t("CLASSIC", "КЛАССИЧЕСКАЯ")
			main._fpv_cam_style_buttons[1].text = Loc.t("DYNAMIC", "ДИНАМИЧЕСКАЯ")
			main._fpv_cam_style_buttons[0].set_pressed_no_signal(not main.camera_dynamic_fpv)
			main._fpv_cam_style_buttons[1].set_pressed_no_signal(main.camera_dynamic_fpv)
		if main._fpv_cam_style_hint != null:
			main._fpv_cam_style_hint.text = (
				Loc.t(
					"Dynamic driver eyes & cabin: look-to-apex & drift gaze, G-force head sway, suspension bumps, and speed FOV. Driver falls & crashes work as usual.",
					"Живые глаза и салон: взгляд в поворот и занос, инерция перегрузок, кочки и динамический FOV. Падения и аварии водителя работают как обычно."
				) if main.camera_dynamic_fpv else Loc.t(
					"Classic static cabin & driver eyes camera without head sway or look-to-apex.",
					"Классическая статичная камера салона и глаз водителя без инерции и поворота взгляда."
				)
			)
	if main.btn_cam_auto_return != null:
		main.btn_cam_auto_return.text = "CAMERA AUTO-RETURN: " + ("ON" if main.cam_auto_return else "OFF")
	if main.btn_cam_reverse_look != null:
		main.btn_cam_reverse_look.text = "REVERSE LOOK CAMERA: " + ("ON" if main.cam_reverse_look else "OFF")
	if main.btn_node_grab_mesh != null:
		main.btn_node_grab_mesh.text = "NODE GRABBER MESH: " + ("ON" if main.node_grab_mesh_visible else "OFF")
	if main.btn_live_repair != null:
		main.btn_live_repair.text = "LIVE REPAIR: " + ("ON" if main.live_repair_enabled else "OFF")
	if main.btn_steering_mode != null:
		main.btn_steering_mode.text = "STEERING: " + Main.STEERING_MODE_LABELS[clampi(main.steering_mode, 0, Main.STEERING_MODE_LABELS.size() - 1)]
	if main.btn_fire_enabled != null:
		main.btn_fire_enabled.text = "VEHICLE FIRE & EXPLOSIONS: " + ("ON" if main.fire_enabled else "OFF")
	if main.btn_simplified_traffic != null and main.traffic != null:
		main.btn_simplified_traffic.text = Loc.t("SIMPLIFIED TRAFFIC: ", "УПРОЩЁННЫЙ ТРАФИК: ") + (Loc.t("ON", "ВКЛ") if main.traffic.simplified else Loc.t("OFF", "ВЫКЛ"))
	if main._simplified_traffic_hint != null:
		main._simplified_traffic_hint.text = Loc.t(
			"Strips interiors & cabin props from traffic cars, adds tinted glass & highway LODs, unlocks up to 24 cars. Crash damage physics stay full.",
			"Убирает салон и лишние детали у машин трафика, включает тонировку и лёгкие LOD-модели, открывает до 24 машин на трассе. Физика повреждений полная."
		)
	if main.btn_mech_auto_open != null:
		main.btn_mech_auto_open.text = Loc.t("AUTO-OPEN MECHANISM PANEL: ", "АВТООТКРЫТИЕ ПАНЕЛИ МЕХАНИЗМОВ: ") + (Loc.t("ON", "ВКЛ") if main.mech_panel_auto_open else Loc.t("OFF", "ВЫКЛ"))
	if main.btn_show_fps != null:
		main.btn_show_fps.text = "FPS COUNTER: " + ("ON" if main.show_fps_counter else "OFF")
	if main.btn_show_vehicle_name != null:
		main.btn_show_vehicle_name.text = "VEHICLE NAME HUD: " + ("ON" if main.show_vehicle_name else "OFF")
	if main.btn_show_damage_counter != null:
		main.btn_show_damage_counter.text = "DAMAGE COUNTER: " + ("ON" if main.show_damage_counter else "OFF")
	if main.btn_hud_gauge_style != null:
		main.btn_hud_gauge_style.text = Loc.t("GAUGES: ", "ПРИБОРЫ: ") + (Loc.t("MINIMAL", "МИНИМАЛИСТИЧНЫЕ") if main.hud_minimal_gauges else Loc.t("DETAILED", "ПОДРОБНЫЕ"))
	if main.btn_ui_theme != null:
		main.btn_ui_theme.text = Loc.t("UI THEME: ", "ТЕМА ИНТЕРФЕЙСА: ") + RixofUI.get_theme_label(main.ui_theme_id)
	if main.btn_show_damage_diagram != null:
		main.btn_show_damage_diagram.text = Loc.t("DAMAGE DIAGRAM: ", "СХЕМА ПОВРЕЖДЕНИЙ: ") + (Loc.t("ON", "ВКЛ") if main.show_damage_diagram else Loc.t("OFF", "ВЫКЛ"))
	if main.btn_gauge_editor != null:
		main.btn_gauge_editor.text = Loc.t("HUD & WIDGET DESIGNER", "КОНСТРУКТОР HUD И ВИДЖЕТОВ")
	if main.btn_cockpit_gauges != null:
		main.btn_cockpit_gauges.text = "COCKPIT HUD GAUGES: " + ("ON" if main.show_cockpit_hud_gauges else "OFF")
	if main.btn_photo_watermark != null:
		main.btn_photo_watermark.text = "PHOTO WATERMARK: " + ("ON" if main.photo_watermark_enabled else "OFF")
	if main.btn_tracks_lifetime != null:
		main.btn_tracks_lifetime.text = "TRACKS & FLUIDS LIFETIME: " + main.tire_effects.TRACK_LIFETIME_LABELS[clampi(main.tracks_lifetime_idx, 0, main.tire_effects.TRACK_LIFETIME_LABELS.size() - 1)]
	if main.photo_btn_wm != null:
		main.photo_btn_wm.text = "WATERMARK: " + ("ON" if main.photo_watermark_enabled else "OFF")
	if main.btn_time_of_day != null:
		main.btn_time_of_day.text = "TIME OF DAY: " + main._time_of_day_text()
	if main.lbl_time_of_day != null:
		main.lbl_time_of_day.text = Loc.tr_text("CLOCK: " + Main.LIGHTING.format_clock(main.time_hours))
	if main.slider_time_of_day != null and absf(main.slider_time_of_day.value - main.time_hours) > 0.01:
		main.slider_time_of_day.set_value_no_signal(main.time_hours)
	if main.btn_time_flow != null:
		main.btn_time_flow.text = Loc.tr_text("TIME FLOW: " + ("ON" if main.time_flow_enabled else "OFF"))
	if main.btn_reflections != null:
		main.btn_reflections.text = "REFLECTIONS: " + Main.REFLECT_MIRROR_LABELS[clampi(main.reflections_quality, 0, 3)]
	if main.btn_mirrors != null:
		main.btn_mirrors.text = "MIRRORS: " + Main.REFLECT_MIRROR_LABELS[clampi(main.mirrors_quality, 0, 3)]
	if main.btn_winter != null:
		main.btn_winter.text = Loc.t("WINTER: ", "ЗИМА: ") + (Loc.t("ON", "ВКЛ") if main.winter_mode else Loc.t("OFF", "ВЫКЛ"))
		main.btn_weather.text = main.weather_label()
		main.btn_snow_depth.text = main.snow_depth_label()
		main.btn_snow_depth.disabled = not main.winter_mode
	if main.lbl_fov_ext != null:
		main.lbl_fov_ext.text = "EXTERIOR FOV: %d°" % int(round(main.camera_fov_exterior))
	if main.slider_fov_ext != null and absf(main.slider_fov_ext.value - main.camera_fov_exterior) > 0.5:
		main.slider_fov_ext.set_value_no_signal(main.camera_fov_exterior)
	if main.lbl_fov_fpv != null:
		main.lbl_fov_fpv.text = "COCKPIT (FPV) FOV: %d°" % int(round(main.camera_fov_cockpit))
	if main.slider_fov_fpv != null and absf(main.slider_fov_fpv.value - main.camera_fov_cockpit) > 0.5:
		main.slider_fov_fpv.set_value_no_signal(main.camera_fov_cockpit)
	if main.btn_light_shadow_dist != null:
		const SD_LABELS := ["NEAR", "MEDIUM", "FAR"]
		main.btn_light_shadow_dist.text = "SHADOW DISTANCE: " + SD_LABELS[clampi(main.light_shadow_dist_idx, 0, 2)]
	if main.btn_light_headlights != null:
		main.btn_light_headlights.text = "DYNAMIC HEADLIGHTS: " + ("ON" if main.light_dynamic_headlights else "OFF")
	if main.btn_light_bloom != null:
		main.btn_light_bloom.text = "BLOOM / GLOW: " + ("ON" if main.light_bloom_enabled else "OFF")
	if main.btn_gfx_scratches != null:
		main.btn_gfx_scratches.text = "UNIVERSAL SCRATCHES: " + ("ON" if main.scratches_enabled else "OFF")
	if main.lbl_light_exposure != null:
		main.lbl_light_exposure.text = "EXPOSURE / BRIGHTNESS: %d%%" % int(round(main.light_exposure_scale * 100.0))
	if main.slider_light_exposure != null and absf(main.slider_light_exposure.value - main.light_exposure_scale) > 0.01:
		main.slider_light_exposure.set_value_no_signal(main.light_exposure_scale)
	if main.btn_audio_acoustics != null:
		main.btn_audio_acoustics.text = "3D CABIN & DISTANCE ACOUSTICS: " + ("ON" if main.audio_acoustics_enabled else "OFF")
	if main.btn_frame_limit != null:
		main.btn_frame_limit.text = main._frame_limit_label()
	refresh_screen_mode()
	if main.btn_kb_steer_mode != null:
		main.btn_kb_steer_mode.text = Loc.t("KEYBOARD STEERING: ", "РУЛЬ С КЛАВИАТУРЫ: ") + (Loc.t("FAST", "БЫСТРЫЙ") if main.kb_steer_fast else Loc.t("CLASSIC RoR", "КЛАССИКА RoR"))
	if main.btn_radio_folder != null:
		var rn: String = main.radio.source_name if not str(main.radio.source).is_empty() else ""
		main.btn_radio_folder.text = Loc.t("RADIO MUSIC FOLDER: ", "ПАПКА С МУЗЫКОЙ ДЛЯ РАДИО: ") + (rn if not rn.is_empty() else (Loc.t("%d files", "%d файлов") % main.radio.tracks.size() if main.radio.has_tracks() else Loc.t("CHOOSE", "ВЫБРАТЬ")))
	main._apply_analog_pedals_mode()
	main.btn_gfx_preset.text = "QUALITY PRESET: " + Main.GFX_PRESET_LABELS[clampi(main.gfx_preset, 0, Main.GFX_PRESET_LABELS.size() - 1)]
	main.btn_render_scale.text = "RENDER SCALE: " + Main.RENDER_SCALE_LABELS[clampi(main.render_scale_idx, 0, Main.RENDER_SCALE_LABELS.size() - 1)]
	main.btn_dynamic_resolution.tooltip_text = Loc.t("30 FPS also reduces shadows and particles during sustained GPU overload.", "В режиме 30 FPS при длительной перегрузке видеочипа снижается качество теней и частиц.")
	main.btn_dynamic_resolution.text = "DYNAMIC RESOLUTION: " + ("OFF" if main.dynamic_target_fps == 0 else "%d FPS" % main.dynamic_target_fps)
	main.btn_anti_aliasing.text = "ANTI-ALIASING: " + Main.AA_LABELS[clampi(main.aa_mode, 0, Main.AA_LABELS.size() - 1)]
	main.btn_shadows.text = "SHADOWS: " + Main.SHADOW_LABELS[clampi(main.shadow_quality, 0, Main.SHADOW_LABELS.size() - 1)]
	main.btn_view_dist.text = "VIEW DISTANCE: " + Main.VIEW_DIST_LABELS[clampi(main.view_distance_idx, 0, Main.VIEW_DIST_LABELS.size() - 1)]
	main.btn_beam_mode.text = "SKELETON: " + Main.OVERLAY_MODES[main.overlay_mode]
	const QNAMES := ["OFF", "LOW", "MEDIUM", "HIGH"]
	main.btn_tire_smoke.text = "TIRE SMOKE: " + Main.TIRE_FX.SMOKE_QUALITY_NAMES[main.tire_smoke_quality]
	if _smoke_hint != null:
		_smoke_hint.visible = main.tire_smoke_quality == Main.TIRE_FX.SMOKE_ULTRA
		_smoke_hint.text = Loc.t(
			"Dense smoke trails behind the rear tyres on asphalt and concrete. May reduce frame rate on phones.",
			"Густой дым за задними колёсами на асфальте и бетоне. На телефонах может снизиться FPS.")
	main.btn_skidmarks.text = "SKIDMARKS: " + QNAMES[clampi(main.skidmarks_quality, 0, 3)]
	main._update_touch_controls_visibility()
	main._refresh_gamepad_labels()
	_refresh_pc_controls_labels()
	main.cam_btn.text = main.cameras.short_title()
	if main.fc_btn_speed != null:
		main.fc_btn_speed.text = Loc.t("SPEED ", "СКОРОСТЬ ") + Main.FREECAM_SPEED_LABELS[main.freecam_speed_idx]

	var v_cnt := main.player_vehicle_count()
	var a_idx := main.sim_node.get_active_vehicle_index()
	main.switch_car_btn.visible = (v_cnt > 1)
	main.switch_car_btn.text = "CAR %d/%d" % [a_idx + 1, v_cnt]
	main._sync_topbar_separators_visibility()

	main._update_gauge_cluster_visibility()
	main._update_status_pill_display()
	main._update_vehicle_lod_visibility()
	if main.radial_menu.visible:
		main._sync_radial_state()
	if main.commands_panel.visible:
		main._rebuild_commands_panel()
	if main.settings_panel != null:
		Loc.apply_tree(main.settings_panel)
		_sync_all_row_visuals()
		_update_content_header()
	if main.hud_root != null:
		Loc.apply_tree(main.hud_root)


func _winter_button(n: String, cb: Callable) -> Button:
	var b := Button.new()
	b.name = n
	b.custom_minimum_size = Vector2(0, 44)
	b.add_theme_font_size_override("font_size", 14)
	main._style_button(b, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
	b.pressed.connect(cb)
	main.tab_graphics.add_child(b)
	return b
