extends RefCounted
## Settings screen construction and labels: display/graphics controls, PC controls tab,
## analog pedals options, profiler overlay, Lite-physics prompt, settings tabs and scrolling.
## Functions moved out of Main.gd verbatim; Main keeps thin forwarding stubs with the same names.
## All scene state still lives on Main and is accessed through `main`.

var main: Main
var _smoke_hint: Label
var _screen_row: HBoxContainer = null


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
	title.add_theme_font_size_override("font_size", 13)
	title.add_theme_color_override("font_color", Color(0.84, 0.88, 0.94))
	_screen_row.add_child(title)
	var group := ButtonGroup.new()
	for full: bool in [false, true]:
		var button := _choice(group)
		button.name = "FullScreen" if full else "Windowed"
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
	edit.text = "CUSTOMIZE HUD & BUTTONS"
	edit.custom_minimum_size = Vector2(0, 44)
	edit.add_theme_font_size_override("font_size", 14)
	main._style_button(edit, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
	edit.pressed.connect(main._open_gauge_editor)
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
	kb_hint.text = Loc.t(
		"FAST: full lock in well under a second at any speed, like the touch controls. CLASSIC: original Rigs of Rods — slower at speed, the wheel pulls back to centre while a key is held. Speed of both: STEERING SENSITIVITY.",
		"БЫСТРЫЙ: полный поворот меньше чем за секунду на любой скорости, как на телефоне. КЛАССИКА: как в Rigs of Rods — на скорости руль поворачивается медленно и тянется к центру, даже пока держишь клавишу. Скорость обоих — «Чувствительность руля».")
	kb_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	kb_hint.add_theme_font_size_override("font_size", 12)
	kb_hint.add_theme_color_override("font_color", Color(0.62, 0.68, 0.76))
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

	var guide_card := PanelContainer.new()
	main._style_panel(guide_card, Color(0.10, 0.12, 0.17, 0.90), Color(0.22, 0.27, 0.34, 0.55), 10, 14, 12, 1)
	vb.add_child(guide_card)

	var guide := VBoxContainer.new()
	guide_card.add_child(guide)
	_binding_rows(guide, "Driving", [
		["↑ / ↓ or W / S", "Accelerate / brake"], ["← / → or A / D", "Steer"],
		["B or Z (Auto)", "Toggle reverse in automatic"],
		["Shift", "Clutch"], ["X / Z", Loc.t("Shift up / down (semi-auto, manual)", "Передача выше / ниже (полуавтомат, механика)")], ["Q", "Change gearbox mode"],
		["Space", "Hold parking brake"], ["P", "Toggle parking brake"], ["V", "Ignition / starter"],
		["N", "Headlights"], ["H", "Horn"], ["K", "Cruise control"],
		["T", "Tow rope / cargo ties"], ["L", Loc.t("Hooks / ropes or hold for live repair", "Крюки / тросы или удерживать для ремонта")],
		["O", Loc.t("Ties / slings", "Стяжки / стропы")], ["F", Loc.t("Walk / enter", "Выйти / сесть")],
		["G", Loc.t("Refuel / vehicle particles", "Заправка / эффекты техники")],
		[", / .", "Left / right indicator"], ["/", "Hazard lights"]])
	_binding_rows(guide, "Time and cameras", [
		["J", "Freeze / resume physics"], ["Alt + ↑ / ↓", "Toggle slow motion"],
		["Alt + ← / →", "Slower / faster"], ["C", "Orbit / cockpit / vehicle cameras"],
		["Mouse drag", "Look around / move along camera rail"], ["Mouse Wheel or + / −", "Zoom"], ["Shift + C", "Free camera"]])
	_binding_rows(guide, "Vehicles and menus", [
		["R", "Reset vehicle"], ["Tab", "Next vehicle"], ["Ctrl + E", "Open garage"], ["E or M", "Radial menu"],
		["Esc", "Pause / back"], ["Arrows / Enter", "Navigate / select"], ["F3", "Performance display"],
		["F11 / Alt + Enter", Loc.t("Full screen / window", "Полный экран / окно")],
		["Backspace", "Lift / place vehicle"], ["WASD, R / F, Q / E", "Move, raise / lower, rotate"],
		["L, Enter, Esc", "Level, place, cancel"], ["WASD, E / Q", "Fly free camera"]])
	_binding_rows(guide, Loc.t("Recording and commands", "Съёмка и команды"), [
		["F2", Loc.t("Hide / show HUD, keep driving", "Скрыть / вернуть HUD, управление остаётся")],
		["F4", Loc.t("X-ray view", "Режим рентгена")], ["U", Loc.t("Map", "Карта")], ["Y", Loc.t("Time of day", "Время суток")],
		["F5", Loc.t("Vehicle commands", "Команды техники")],
		["1–8 / LB + ↑ ↓ Y A ← → X B", Loc.t("Hold several commands at once", "Несколько команд одновременно")],
		["9 / 0  ·  RB", Loc.t("Command pages", "Страницы команд")],
		["F6", Loc.t("Instant replay", "Открыть повтор")],
		["F8 / F9", Loc.t("Quick save / load world", "Быстро сохранить / загрузить мир")],
		["Space / Tab / C / V", Loc.t("Play, speed, camera, next vehicle", "Пуск, скорость, камера, смена техники")],
		["H / LB", Loc.t("Hide replay UI, double tap to restore", "Скрыть панели повтора, двойное касание возвращает их")],
		["← / →  ·  Shift + ← / →", Loc.t("Seek 1 second / one sample", "На секунду / на один кадр")],
		["Home / End", Loc.t("Replay start / end", "Начало / конец повтора")]])
	_refresh_pc_controls_labels()

func _binding_rows(parent: VBoxContainer, title: String, entries: Array) -> void:
	var heading := Label.new()
	heading.text = title.to_upper()
	heading.add_theme_color_override("font_color", Color(1, 0.57, 0.27))
	parent.add_child(heading)
	for entry in entries:
		var row := HBoxContainer.new()
		parent.add_child(row)
		for col in range(2):
			var label := Label.new()
			label.text = entry[col]
			label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			label.size_flags_stretch_ratio = 0.9 if col == 0 else 1.1
			label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			label.add_theme_font_size_override("font_size", 14)
			row.add_child(label)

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

func _setup_settings_scroll() -> void:
	if main.settings_panel == null:
		return
	# Comfortable centered height that fits cleanly on both 720p PC and narrow mobile displays
	main.settings_panel.offset_top = -270.0
	main.settings_panel.offset_bottom = 270.0
	var vbox := main.settings_panel.get_node_or_null("VBox")
	if vbox == null:
		return
	var wrap_tab := func(tab_ctrl: Control, scroll_name: String) -> ScrollContainer:
		if tab_ctrl == null:
			return null
		if tab_ctrl.get_parent() is ScrollContainer:
			return tab_ctrl.get_parent() as ScrollContainer
		var idx := tab_ctrl.get_index()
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
		pad.add_theme_constant_override("margin_right", 8)
		pad.add_theme_constant_override("margin_bottom", 4)
		sc.add_child(pad)
		vbox.add_child(sc)
		vbox.move_child(sc, idx)
		vbox.remove_child(tab_ctrl)
		tab_ctrl.visible = true
		tab_ctrl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tab_ctrl.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
		pad.add_child(tab_ctrl)
		return sc
	main._tab_gameplay_scroll = wrap_tab.call(main.tab_gameplay, "TabGameplayScroll")
	main._tab_camera_scroll = wrap_tab.call(main.tab_camera, "TabCameraScroll")
	main._tab_graphics_scroll = wrap_tab.call(main.tab_graphics, "TabGraphicsScroll")
	main._tab_audio_scroll = wrap_tab.call(main.tab_audio, "TabAudioScroll")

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
	var act_bg := RixofUI.COL_ASPHALT_HOVER
	var act_h := RixofUI.COL_ASPHALT_HOVER
	var idle_bg := RixofUI.COL_ASPHALT
	var idle_h := RixofUI.COL_ASPHALT_HOVER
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
			var is_sel := (main.active_settings_tab == ti)
			RixofUI.style_pill_tab(tb, is_sel, 12, 14, 8)
			RixofUI.set_left_indicator(tb, false)
	# Slightly translucent settings backdrop when previewing Camera/Graphics live in-game!
	if main.settings_panel != null and main.app_state == Main.AppState.SETTINGS and main.return_state in [Main.AppState.PLAYING, Main.AppState.PAUSED]:
		var bg_a: float = 0.78 if main.active_settings_tab in [1, 5] else 0.94
		main._style_panel(main.settings_panel, RixofUI.graphite(bg_a), Color.TRANSPARENT, 20, 24, 20, 0)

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
			["engine", Loc.t("ENGINE", "ДВИГАТЕЛЬ"), "SliderMixEngine"],
			["effects", Loc.t("EFFECTS (impacts, tyres, horn, wind)", "ЭФФЕКТЫ (удары, шины, гудок, ветер)"), "SliderMixEffects"],
			["radio", Loc.t("RADIO (in the cabin)", "РАДИО (в салоне)"), "SliderMixRadio"],
			["radio_out", Loc.t("RADIO (outside the car)", "РАДИО (снаружи машины)"), "SliderMixRadioOut"],
		]:
			var key: String = spec[0]
			var row := HBoxContainer.new()
			row.add_theme_constant_override("separation", 8)
			var lt := Label.new()
			lt.text = spec[1]
			lt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			lt.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			row.add_child(lt)
			var sl := HSlider.new()
			sl.name = spec[2]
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
		mix_hint.text = Loc.t("100% = how the vehicle / mod sounds by default. Turn the engine down or the radio up if a loud mod drowns the music.",
			"100% — как звучит машина / мод по умолчанию. Если громкий мод заглушает музыку — убавьте двигатель или прибавьте радио.")
		mix_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		mix_hint.add_theme_font_size_override("font_size", 12)
		mix_hint.add_theme_color_override("font_color", Color(0.62, 0.68, 0.76))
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
