extends RefCounted
## One-shot UI wiring at startup: theme/safe-area styling, connecting all scene UI signals,
## and the photo-mode overlay.
## Functions moved out of Main.gd verbatim; Main keeps thin forwarding stubs with the same names.
## All scene state still lives on Main and is accessed through `main`.

const Glyph := preload("res://scripts/RixofGlyph.gd")
const BrandLogo := preload("res://scripts/RixofLogo.gd")
var main: Main


func _init(m: Main) -> void:
	main = m


func _style_pause() -> void:
	var panel := main.pause_panel
	var shade := ColorRect.new()
	shade.name = "PauseShade"
	main.ui_layer.add_child(shade)
	main.ui_layer.move_child(shade, panel.get_index())
	shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	shade.color = Color(0.01, 0.016, 0.025, 0.44)
	shade.visible = panel.visible
	panel.visibility_changed.connect(func(): shade.visible = panel.visible)
	RixofUI.style_panel(panel, RixofUI.COL_GRAPHITE, 20, 24, 22)
	panel.offset_left = -245
	panel.offset_right = 245
	var menu := panel.get_node("VBox") as VBoxContainer
	menu.add_theme_constant_override("separation", 10)
	var title := menu.get_node("Title") as Label
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	title.custom_minimum_size.y = 42
	title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 24)
	title.add_theme_stylebox_override("normal", RixofUI.box(Color.TRANSPARENT, 0, 38, 0, 0, 0))
	Glyph.attach(title, "pause", RixofUI.COL_ACCENT, 0)
	var brand := Label.new()
	brand.text = "RIXOF"
	RixofUI.apply_mono(brand, true)
	brand.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
	brand.add_theme_font_size_override("font_size", 18)
	title.add_child(brand)
	brand.set_anchors_and_offsets_preset(Control.PRESET_CENTER_RIGHT, Control.PRESET_MODE_MINSIZE)
	var icons := {"BtnResume": "play", "BtnPauseReset": "reset", "BtnPauseVehicles": "car",
		"BtnPauseMaps": "map", "BtnPauseSettings": "settings", "BtnPauseMenu": "exit"}
	for key in icons:
		var btn := menu.get_node(key) as Button
		btn.custom_minimum_size.y = 50
		Glyph.attach(btn, icons[key], RixofUI.COL_TEXT_DARK if key == "BtnResume" else RixofUI.COL_TEXT)


func _apply_safe_area_and_theme() -> void:
	# Apply global industrial theme across UILayer (excluding BootSplashOverlay!)
	var ui_theme := RixofUI.get_theme()
	for child in main.ui_layer.get_children():
		if child is Control and child.name != "BootSplashOverlay":
			(child as Control).theme = ui_theme

	main._apply_safe_area_margins()

	main._style_panel(main.gp_guide_card, RixofUI.COL_ASPHALT, Color.TRANSPARENT, 14, 14, 12, 0)
	main._style_panel(main.map_selector_panel, RixofUI.graphite(0.95), Color.TRANSPARENT, 20, 24, 20, 0)
	main._style_panel(main.vehicle_selector_panel, RixofUI.graphite(0.95), Color.TRANSPARENT, 20, 24, 20, 0)
	main._style_panel(main.specs_panel, RixofUI.COL_ASPHALT, Color.TRANSPARENT, 14, 16, 12, 0)
	main._style_panel(main.settings_panel, RixofUI.graphite(0.95), Color.TRANSPARENT, 20, 24, 20, 0)
	_style_pause()

	# Matte rounded HUD TopBar StatusPill & floating drawers (Velora-grade clean pills, zero glass!)
	main.status_pill.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.90), 16, 12, 14, 6, 6))
	main.damage_panel.add_theme_stylebox_override("panel", RixofUI.box(Color(0, 0, 0, 0), 0, 0, 0, 0, 0))
	for drawer in [main.slowmo_dropdown, main.signals_dropdown, main.vehicle_panel, main.commands_panel]:
		drawer.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.95), 18, 16, 16, 14, 14))
	if main.gauge_cluster != null:
		main.gauge_cluster.minimal_mode = main.hud_minimal_gauges

	# Main Menu brand header: Official canonical RIXOF geometric wordmark + live car/map context!
	var mm_vb := main.main_menu_panel.get_node_or_null("VBox") as VBoxContainer
	if mm_vb != null:
		mm_vb.add_theme_constant_override("separation", 8)
		var old_accent := mm_vb.get_node_or_null("AccentBar")
		if old_accent != null:
			old_accent.visible = false
		var old_title := mm_vb.get_node_or_null("Title")
		if old_title != null:
			old_title.visible = false
		if mm_vb.get_node_or_null("BrandLogo") == null:
			var logo: Control = BrandLogo.new()
			logo.name = "BrandLogo"
			logo.show_bars = true
			logo.left_aligned = true
			logo.custom_minimum_size = Vector2(210, 56)
			mm_vb.add_child(logo)
			var insert_at := old_title.get_index() if old_title != null else 1
			mm_vb.move_child(logo, insert_at)
		if mm_vb.get_node_or_null("MenuContext") == null:
			var ctx := VBoxContainer.new()
			ctx.name = "MenuContext"
			ctx.add_theme_constant_override("separation", 2)
			var row1 := HBoxContainer.new()
			var car_lbl := Label.new()
			car_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			car_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
			car_lbl.add_theme_font_size_override("font_size", 19)
			car_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
			car_lbl.text = "Kurogane S86"
			var cfg_lbl := Label.new()
			cfg_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
			cfg_lbl.add_theme_font_size_override("font_size", 14)
			cfg_lbl.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
			cfg_lbl.text = "GT"
			row1.add_child(car_lbl)
			row1.add_child(cfg_lbl)
			var map_lbl := Label.new()
			map_lbl.add_theme_font_size_override("font_size", 14)
			map_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
			map_lbl.text = "Rixof Proving Grounds"
			ctx.add_child(row1)
			ctx.add_child(map_lbl)
			mm_vb.add_child(ctx)
			var play_btn := mm_vb.get_node_or_null("BtnPlay")
			if play_btn != null:
				mm_vb.move_child(ctx, play_btn.get_index())
			main._menu_context_car_lbl = car_lbl
			main._menu_context_cfg_lbl = cfg_lbl
			main._menu_context_map_lbl = map_lbl

	# Tabular monospace typography on all live numeric HUD readouts
	RixofUI.apply_mono(main.telemetry_label, false)
	RixofUI.apply_mono(main.damage_badge, true)
	RixofUI.apply_mono(main.slowmo_btn, true)
	RixofUI.apply_mono(main.switch_car_btn, true)
	RixofUI.apply_mono(main.slowmo_label, true)
	var author_badge := main.main_menu_panel.get_node_or_null("VBox/AuthorBadge") as Control
	if author_badge != null:
		RixofUI.apply_mono(author_badge, true)

	var accent := RixofUI.COL_ACCENT
	var accent_h := RixofUI.COL_ACCENT_HOVER
	var neutral := RixofUI.COL_ASPHALT
	var neutral_h := RixofUI.COL_ASPHALT_HOVER

	# Main Menu: primary amber rounded pill PLAY + matte rounded card items
	var play_btn_main := main.get_node("UILayer/MainMenuPanel/VBox/BtnPlay") as Button
	play_btn_main.alignment = HORIZONTAL_ALIGNMENT_LEFT
	RixofUI.style_accent_button(play_btn_main, 14, 20, 12)
	RixofUI.attach_chevron(play_btn_main, RixofUI.COL_TEXT_DARK, true)
	RixofUI.style_sidebar_item(main.btn_menu_garage, false)
	RixofUI.style_sidebar_item(main.get_node("UILayer/MainMenuPanel/VBox/BtnSettings"), false)
	RixofUI.style_sidebar_item(main.get_node("UILayer/MainMenuPanel/VBox/BtnExit"), true)

	RixofUI.style_accent_button(main.btn_map_load, 14)
	main._style_button(main.btn_map_back, neutral, neutral_h, 12)
	RixofUI.style_accent_button(main.btn_vehicle_spawn_new, 14)
	main._style_button(main.btn_vehicle_replace, neutral, neutral_h, 12)
	main._style_button(main.btn_vehicle_back, neutral, neutral_h, 12)

	for b in [
		main.btn_tab_gameplay, main.btn_tab_graphics, main.btn_tab_audio, main.btn_tab_gamepad,
		main.btn_sens_down, main.btn_sens_up, main.btn_scale_down, main.btn_scale_up, main.btn_gearbox_mode, main.btn_auto_start,
		main.btn_gfx_preset, main.btn_render_scale, main.btn_dynamic_resolution, main.btn_anti_aliasing, main.btn_shadows, main.btn_view_dist,
		main.btn_beam_mode, main.btn_tire_smoke, main.btn_skidmarks,
		main.btn_dz_down, main.btn_dz_up, main.btn_lin_down, main.btn_lin_up,
		main.btn_gp_layout, main.btn_gp_autohide, main.btn_gp_rumble,
		main.settings_back_btn
	]:
		main._style_button(b, neutral, neutral_h, 12)
	RixofUI.style_accent_button(main.get_node("UILayer/PausePanel/VBox/BtnResume"), 14)
	for b in [
		main.get_node("UILayer/PausePanel/VBox/BtnPauseReset"),
		main.get_node("UILayer/PausePanel/VBox/BtnPauseVehicles"),
		main.get_node("UILayer/PausePanel/VBox/BtnPauseMaps"),
		main.get_node("UILayer/PausePanel/VBox/BtnPauseSettings"),
	]:
		main._style_button(b, neutral, neutral_h, 12)
	RixofUI.style_danger_button(main.get_node("UILayer/PausePanel/VBox/BtnPauseMenu"), 12)

	# Clean mobile-friendly TopBar capsule:
	# [Radial] [Camera] [SwitchCar?] [Missions?] [SLO] [1.0x?] [Lights/Signals] [Reset] [Pause]
	# Keeps 1-tap mobile access to Lights/Blinkers/Wipers & Slow-Mo while hiding clutter (FM, Traffic, duplicate Menu).
	main._style_topbar_btn(main.radial_btn, false, true)
	for b in [main.cam_btn, main.switch_car_btn, main.slowmo_btn, main.signals_btn, main.reset_btn, main.pause_btn, main.menu_btn]:
		main._style_topbar_btn(b, false, false)
	main.signals_btn.visible = true
	main.menu_btn.visible = false
	main.slowmo_btn.visible = (main.physics_frozen or main.time_scale < 0.99)
	main._rebuild_topbar_separators()
	for b in [
		main.get_node("UILayer/HUDRoot/SlowMoDropdown/VBox/Presets/Btn01"),
		main.get_node("UILayer/HUDRoot/SlowMoDropdown/VBox/Presets/Btn025"),
		main.get_node("UILayer/HUDRoot/SlowMoDropdown/VBox/Presets/Btn05"),
		main.get_node("UILayer/HUDRoot/SlowMoDropdown/VBox/Presets/Btn10"),
		main.btn_sig_left,
		main.btn_sig_hazard,
		main.btn_sig_right,
		main.btn_veh_close,
		main.btn_power_toggle,
		main.btn_engine_toggle,
		main.btn_cmd_close,
		main.btn_cmd_all_close,
	]:
		main._style_button(b, RixofUI.COL_CARD, neutral_h, 12, 8, 5)
	RixofUI.style_accent_button(main.btn_cmd_all_open, 12, 8, 5)
	# Matte rounded mobile touch controls (Velora ergonomics + Rixof graphite/amber palette)
	main._style_button(main.btn_gear_up, RixofUI.graphite(0.84), RixofUI.accent(0.90), 16, 6, 4)
	main._style_button(main.btn_gear_down, RixofUI.graphite(0.84), RixofUI.accent(0.90), 16, 6, 4)

	main._style_pad(main.btn_steer_left, 18)
	main._style_pad(main.btn_steer_right, 18)
	main._style_pad(main.btn_handbrake, 18)
	main._style_pad(main.btn_clutch, 20)
	main._style_pad(main.btn_reverse, 18)
	main._style_pad(main.btn_brake, 21)
	main._style_pad(main.btn_gas, 21)
	for rib_parent in [main.btn_brake.get_node_or_null("VBox"), main.btn_gas.get_node_or_null("VBox")]:
		if rib_parent != null:
			for r in rib_parent.get_children():
				if r is ColorRect:
					(r as ColorRect).color = Color(RixofUI.COL_TEXT_MUTED.r, RixofUI.COL_TEXT_MUTED.g, RixofUI.COL_TEXT_MUTED.b, 0.62)
	main._select_settings_tab(0)

func _connect_ui_signals() -> void:
	# BeamNG Main Menu flow: PLAY -> Map Selector -> Load & Drive!
	main.get_node("UILayer/MainMenuPanel/VBox/BtnPlay").pressed.connect(func():
		main.return_state = Main.AppState.MENU
		main.pending_terrain_idx = main.selected_terrain_idx
		main._refresh_selector_highlights()
		main._set_app_state(Main.AppState.MAP_SELECT)
	)
	main.btn_menu_garage.pressed.connect(func():
		main.return_state = Main.AppState.MENU
		main.pending_vehicle_idx = main.selected_vehicle_idx
		main.pending_config_idx = main.selected_config_idx
		main.garage_showing_configs = false
		main._rebuild_vehicle_grid()
		main._refresh_selector_highlights()
		main._set_app_state(Main.AppState.VEHICLE_SELECT)
	)
	main.get_node("UILayer/MainMenuPanel/VBox/BtnSettings").pressed.connect(func():
		main.return_state = Main.AppState.MENU
		main._refresh_gamepad_presence()
		main._set_app_state(Main.AppState.SETTINGS)
	)
	main.get_node("UILayer/MainMenuPanel/VBox/BtnExit").pressed.connect(func(): main.get_tree().quit())

	# Map selector actions (2-step BeamNG flow: Maps -> Spawn Points -> Load & Drive)
	main.btn_map_back.pressed.connect(func():
		if main.map_showing_spawns:
			main.map_showing_spawns = false
			main._garage_ui._rebuild_map_grid()
			main._garage_ui._refresh_selector_highlights()
		else:
			main._set_app_state(main.return_state)
	)
	main.btn_map_load.pressed.connect(func(): main._load_map_and_play())
	main.season_picker = main.SEASON_PICKER_SCRIPT.new()
	main.season_picker.setup(main)
	var map_vbox: Node = main.map_selector_panel.get_node("VBox")
	map_vbox.add_child(main.season_picker)
	map_vbox.move_child(main.season_picker, map_vbox.get_node("Footer").get_index())
	main.season_picker.sync_from_game()
	main.mode_picker = main.MODE_PICKER_SCRIPT.new()
	main.mode_picker.setup(main)
	map_vbox.add_child(main.mode_picker)
	map_vbox.move_child(main.mode_picker, main.season_picker.get_index())

	# Vehicle selector actions (BeamNG 2-step Garage: Models -> Configurations -> Replace / Spawn New!)
	main.btn_vehicle_back.pressed.connect(func():
		if main.garage_showing_configs:
			main.garage_showing_configs = false
			main._rebuild_vehicle_grid()
			main._refresh_selector_highlights()
		else:
			main._set_app_state(main.return_state)
	)
	main.btn_vehicle_replace.pressed.connect(func():
		if main.garage_category_filter == "saved":
			if main.garage_saves.load_save(main.pending_save_id, false):
				main._set_app_state(Main.AppState.PLAYING)
			return
		if main.garage_showing_configs and main.garage_snowmen:
			if main._garage_ui.use_snowman(false):
				main._set_app_state(Main.AppState.PLAYING)
			return
		if main._replace_active_vehicle(main.pending_vehicle_idx, main.pending_config_idx):
			main.cam_orbit_yaw = 0.0
			main.cam_orbit_pitch = 0.22
			main._set_app_state(Main.AppState.PLAYING)
	)
	main.btn_vehicle_spawn_new.pressed.connect(func():
		if main.garage_category_filter == "saved":
			if main.garage_saves.load_save(main.pending_save_id, true):
				main._set_app_state(Main.AppState.PLAYING)
			return
		if main.garage_showing_configs and main.garage_snowmen:
			if main._garage_ui.use_snowman(true):
				main._set_app_state(Main.AppState.PLAYING)
			return
		var was_fc_spawn: bool = main._pending_spawn_at_freecam
		if main._spawn_additional_vehicle(main.pending_vehicle_idx, main.pending_config_idx):
			if not was_fc_spawn:
				main.cam_orbit_yaw = 0.0
				main.cam_orbit_pitch = 0.22
			main._set_app_state(Main.AppState.PLAYING)
			if was_fc_spawn:
				main._show_hud_toast("VEHICLE SPAWNED AT CROSSHAIR")
	)

	# Floating Commands & Vehicle Panels + Pull-Out Signals Bar actions
	main.btn_cmd_close.pressed.connect(func(): main.commands_panel.visible = false)
	main.btn_cmd_all_open.pressed.connect(func(): main._set_all_onepress_commands(true))
	main.btn_cmd_all_close.pressed.connect(func(): main._set_all_onepress_commands(false))

	main.btn_veh_close.pressed.connect(func(): main.vehicle_panel.visible = false)
	main.btn_power_toggle.pressed.connect(func():
		var next_pwr: bool = not main.sim_node.has_ignition_contact()
		main.sim_node.set_ignition_contact(next_pwr)
		if not next_pwr:
			main.vehicle_audio.stop_engine_audio()
		main._last_blinker_ui_state = -1
		main._refresh_signals_ui()
		main._refresh_vehicle_panel()
	)
	main.btn_engine_toggle.pressed.connect(func():
		if not main.sim_node.has_ignition_contact():
			return
		if main.sim_node.is_engine_running():
			main.sim_node.stop_engine_keep_power()
			main.vehicle_audio.stop_engine_audio()
		elif main.sim_node.is_starter_active():
			# Allow interrupting a long freezing cold crank cleanly on mobile & PC
			main.sim_node.set_starter(false)
			main.vehicle_audio.stop_engine_audio()
		else:
			# Authentic RoR 2-stage starter crank (spins real m_starter torque until RPM catches idle!)
			main.sim_node.set_starter(true)
			main.vehicle_audio.play_starter()
		main._refresh_vehicle_panel()
	)

	main.signals_btn.pressed.connect(func():
		main.signals_dropdown.visible = not main.signals_dropdown.visible
		if main.signals_dropdown.visible:
			main.slowmo_dropdown.visible = false
			main.commands_panel.visible = false
			main.vehicle_panel.visible = false
			main.radial_menu.visible = false
			main._last_blinker_ui_state = -1
			main._refresh_signals_ui()
	)
	main.btn_headlights.pressed.connect(func():
		main.sim_node.cycle_headlight_mode()
		main._update_all_vehicle_visuals()
		main._update_road_headlights()
		main._last_blinker_ui_state = -1
		main._refresh_signals_ui()
	)
	if main.btn_fog_lights == null and main.signals_dropdown != null:
		var sig_hbox := main.signals_dropdown.get_node_or_null("HBox")
		if sig_hbox != null:
			main.signals_dropdown.offset_left = -388.0
			main.btn_headlights.custom_minimum_size = Vector2(72, 44)
			main.btn_fog_lights = Button.new()
			main.btn_fog_lights.name = "BtnFogLights"
			main.btn_fog_lights.custom_minimum_size = Vector2(56, 44)
			main.btn_fog_lights.add_theme_font_size_override("font_size", 12)
			main.btn_fog_lights.text = "FOG"
			main.btn_fog_lights.pressed.connect(func():
				main.sim_node.toggle_fog_lights()
				main._update_all_vehicle_visuals()
				main._update_road_headlights()
				main._last_blinker_ui_state = -1
				main._refresh_signals_ui()
			)
			sig_hbox.add_child(main.btn_fog_lights)
			sig_hbox.move_child(main.btn_fog_lights, 1)

			main.btn_beacons = Button.new()
			main.btn_beacons.name = "BtnBeacons"
			main.btn_beacons.custom_minimum_size = Vector2(56, 44)
			main.btn_beacons.add_theme_font_size_override("font_size", 12)
			main.btn_beacons.text = "BCN"
			main.btn_beacons.pressed.connect(func():
				main.sim_node.toggle_beacons()
				main._update_all_vehicle_visuals()
				main._last_blinker_ui_state = -1
				main._refresh_signals_ui()
			)
			sig_hbox.add_child(main.btn_beacons)
			sig_hbox.move_child(main.btn_beacons, 2)

			# Siren (police cars / mod sirens): tap = on/off, long press = next mode.
			main.btn_siren = Button.new()
			main.btn_siren.name = "BtnSiren"
			main.btn_siren.custom_minimum_size = Vector2(56, 44)
			main.btn_siren.add_theme_font_size_override("font_size", 12)
			main.btn_siren.text = "SRN"
			main.btn_siren.visible = false
			var srn_hold := {"t": 0, "long": false}
			main.btn_siren.button_down.connect(func():
				srn_hold["t"] = Time.get_ticks_msec()
				srn_hold["long"] = false
				main.get_tree().create_timer(0.5).timeout.connect(func():
					if main.btn_siren.button_pressed and Time.get_ticks_msec() - int(srn_hold["t"]) >= 480:
						srn_hold["long"] = true
						var ai: int = main.sim_node.get_active_vehicle_index()
						main.siren.cycle_mode(ai)
						main._show_hud_toast(Loc.rf("СИРЕНА: %s") % main.siren.mode_label(ai))
						main._last_blinker_ui_state = -1
						main._refresh_signals_ui()
				)
			)
			main.btn_siren.pressed.connect(func():
				if not bool(srn_hold["long"]):
					main.siren.toggle(main.sim_node.get_active_vehicle_index())
				main._update_all_vehicle_visuals()
				main._last_blinker_ui_state = -1
				main._refresh_signals_ui()
			)
			sig_hbox.add_child(main.btn_siren)
			sig_hbox.move_child(main.btn_siren, 3)

			main.btn_wipers = WiperButton.new(main, false)
			main.btn_washer = WiperButton.new(main, true)
			for b: Button in [main.btn_wipers, main.btn_washer]:
				b.visible = false
				sig_hbox.add_child(b)
	main.btn_sig_left.pressed.connect(func():
		main.sim_node.toggle_blinker_mode(1)
		main._update_all_vehicle_visuals()
		main._last_blinker_ui_state = -1
		main._refresh_signals_ui()
	)
	main.btn_sig_hazard.pressed.connect(func():
		main.sim_node.toggle_blinker_mode(3)
		main._update_all_vehicle_visuals()
		main._last_blinker_ui_state = -1
		main._refresh_signals_ui()
	)
	main.btn_sig_right.pressed.connect(func():
		main.sim_node.toggle_blinker_mode(2)
		main._update_all_vehicle_visuals()
		main._last_blinker_ui_state = -1
		main._refresh_signals_ui()
	)

	# Settings tabs & options
	main.btn_tab_gameplay.pressed.connect(func(): main._select_settings_tab(0))
	main.btn_tab_graphics.pressed.connect(func(): main._select_settings_tab(1))
	main.btn_tab_audio.pressed.connect(func(): main._select_settings_tab(2))
	main.btn_tab_gamepad.pressed.connect(func(): main._select_settings_tab(3))
	main.btn_dz_down.pressed.connect(func():
		main.gamepad_deadzone = clampf(main.gamepad_deadzone - 0.02, 0.02, 0.35)
		main._refresh_gamepad_labels()
	)
	main.btn_dz_up.pressed.connect(func():
		main.gamepad_deadzone = clampf(main.gamepad_deadzone + 0.02, 0.02, 0.35)
		main._refresh_gamepad_labels()
	)
	main.btn_lin_down.pressed.connect(func():
		main.gamepad_linearity = clampf(main.gamepad_linearity - 0.1, 0.6, 2.2)
		main._refresh_gamepad_labels()
	)
	main.btn_lin_up.pressed.connect(func():
		main.gamepad_linearity = clampf(main.gamepad_linearity + 0.1, 0.6, 2.2)
		main._refresh_gamepad_labels()
	)
	main.btn_gp_layout.pressed.connect(func():
		main.gamepad_layout = (main.gamepad_layout + 1) % 2
		main._refresh_gamepad_labels()
	)
	main.btn_gp_autohide.pressed.connect(func():
		main.gamepad_auto_hide_touch = not main.gamepad_auto_hide_touch
		main._refresh_gamepad_labels()
		main._update_touch_controls_visibility()
	)
	main.btn_gp_rumble.pressed.connect(func():
		main.gamepad_rumble = not main.gamepad_rumble
		main._refresh_gamepad_labels()
	)
	main.btn_auto_start.pressed.connect(func():
		main.auto_start_engine = not main.auto_start_engine
		main._refresh_settings_labels()
	)
	main._build_analog_pedals_ui_and_toggle()
	main.btn_sens_down.pressed.connect(func():
		main.steering_sensitivity = clampf(main.steering_sensitivity - 0.1, 0.5, 2.0)
		main.sim_node.set_steering_sensitivity(main.steering_sensitivity)
		main._refresh_settings_labels()
	)
	main.btn_sens_up.pressed.connect(func():
		main.steering_sensitivity = clampf(main.steering_sensitivity + 0.1, 0.5, 2.0)
		main.sim_node.set_steering_sensitivity(main.steering_sensitivity)
		main._refresh_settings_labels()
	)
	main.btn_scale_down.pressed.connect(func():
		if main.ui_scale_auto:
			main.ui_scale_auto = false
			main.ui_scale_manual = clampf(snappedf(main.ui_scale_effective - 0.05, 0.05), 0.75, 1.35)
		else:
			var next_s := snappedf(main.ui_scale_manual - 0.05, 0.05)
			if next_s < 0.75:
				main.ui_scale_auto = true
			else:
				main.ui_scale_manual = next_s
		main._apply_hud_scale()
		main._refresh_settings_labels()
	)
	main.btn_scale_up.pressed.connect(func():
		if main.ui_scale_auto:
			main.ui_scale_auto = false
			main.ui_scale_manual = clampf(snappedf(main.ui_scale_effective + 0.05, 0.05), 0.75, 1.35)
		else:
			var next_s := snappedf(main.ui_scale_manual + 0.05, 0.05)
			if next_s > 1.35:
				main.ui_scale_auto = true
			else:
				main.ui_scale_manual = next_s
		main._apply_hud_scale()
		main._refresh_settings_labels()
	)
	main.vol_slider.value_changed.connect(func(v: float):
		main.sound_volume = clampf(v / 100.0, 0.0, 1.0)
		main.vehicle_audio.set_master_volume(main.sound_volume)
		main.vol_val_label.text = "%d%%" % int(round(main.sound_volume * 100.0))
	)
	main.btn_gearbox_mode.pressed.connect(func():
		main.gearbox_mode = (main.gearbox_mode + 1) % 3
		main.sim_node.set_gearbox_mode(main.gearbox_mode)
		main.is_reverse_engaged = main.sim_node.get_current_gear() < 0
		main._update_touch_controls_visibility()
		main._save_persistent_settings()
		main._refresh_settings_labels()
	)
	main.btn_gfx_preset.pressed.connect(func():
		var next_preset: int = (main.gfx_preset + 1) % 4 if main.gfx_preset < 4 else 2
		main._apply_graphics_preset(next_preset)
		main._save_persistent_settings()
		main._refresh_settings_labels()
	)
	main.btn_render_scale.pressed.connect(func():
		main.render_scale_idx = (main.render_scale_idx + 1) % Main.RENDER_SCALE_VALUES.size()
		main._sync_gfx_preset_state()
		main._apply_graphics_settings()
		main._save_persistent_settings()
		main._refresh_settings_labels()
	)
	main.btn_dynamic_resolution.pressed.connect(func():
		var idx := Main.DYNAMIC_TARGETS.find(main.dynamic_target_fps)
		main.dynamic_target_fps = Main.DYNAMIC_TARGETS[(idx + 1) % Main.DYNAMIC_TARGETS.size()]
		main._reset_dynamic_resolution()
		main._save_persistent_settings()
		main._refresh_settings_labels()
	)
	main.btn_anti_aliasing.pressed.connect(func():
		main.aa_mode = (main.aa_mode + 1) % Main.AA_LABELS.size()
		main._apply_graphics_settings()
		main._save_persistent_settings()
		main._refresh_settings_labels()
	)
	main.btn_shadows.pressed.connect(func():
		main.shadow_quality = (main.shadow_quality + 1) % 3
		main._sync_gfx_preset_state()
		main._apply_graphics_settings()
		main._save_persistent_settings()
		main._refresh_settings_labels()
	)
	main.btn_view_dist.pressed.connect(func():
		main.view_distance_idx = (main.view_distance_idx + 1) % Main.VIEW_DIST_FAR.size()
		main._sync_gfx_preset_state()
		main._apply_graphics_settings()
		main._save_persistent_settings()
		main._refresh_settings_labels()
	)
	main.btn_beam_mode.pressed.connect(func():
		main.overlay_mode = (main.overlay_mode + 1) % Main.OVERLAY_MODES.size()
		main._apply_overlay_mode()
		main._update_all_vehicle_visuals()
		main._update_xray_telemetry_hud()
		main._refresh_settings_labels()
	)
	main.btn_tire_smoke.pressed.connect(func():
		main.tire_smoke_quality = (main.tire_smoke_quality + 1) % Main.TIRE_FX.SMOKE_QUALITY_NAMES.size()
		main._apply_smoke_quality()
		main._sync_gfx_preset_state()
		main._save_persistent_settings()
		main._refresh_settings_labels()
	)
	main.btn_skidmarks.pressed.connect(func():
		main.skidmarks_quality = (main.skidmarks_quality + 1) % 4
		main.tire_effects.set_skid_quality(main.skidmarks_quality)
		main._sync_gfx_preset_state()
		main._save_persistent_settings()
		main._refresh_settings_labels()
	)
	main.settings_back_btn.pressed.connect(func(): main._set_app_state(main.return_state))

	# Radial menu signals
	main.radial_menu.action_selected.connect(main._on_radial_action)
	main.radial_menu.menu_closed.connect(func(): main._toggle_radial_menu(false))

	# HUD TopBar buttons (Vehicle & Map spawning live inside Radial Menu!)
	main.radial_btn.pressed.connect(func(): main._toggle_radial_menu(not main.radial_menu.visible))
	main.cameras.tap_or_hold(main.cam_btn, main._cycle_camera, main.cameras.open_list)
	main.switch_car_btn.pressed.connect(func(): main._switch_next_vehicle())
	main.slowmo_btn.pressed.connect(func():
		main.slowmo_dropdown.visible = not main.slowmo_dropdown.visible
		if main.slowmo_dropdown.visible:
			main.radial_menu.visible = false
	)
	main.slowmo_slider.value_changed.connect(func(v: float): main._set_time_scale(v))
	main.get_node("UILayer/HUDRoot/SlowMoDropdown/VBox/Presets/Btn01").pressed.connect(func(): main._set_time_scale(0.10))
	main.get_node("UILayer/HUDRoot/SlowMoDropdown/VBox/Presets/Btn025").pressed.connect(func(): main._set_time_scale(0.25))
	main.get_node("UILayer/HUDRoot/SlowMoDropdown/VBox/Presets/Btn05").pressed.connect(func(): main._set_time_scale(0.50))
	main.get_node("UILayer/HUDRoot/SlowMoDropdown/VBox/Presets/Btn10").pressed.connect(func(): main._set_time_scale(1.00))
	var sm_vbox := main.get_node("UILayer/HUDRoot/SlowMoDropdown/VBox") as VBoxContainer
	if sm_vbox != null and main.btn_slowmo_pause == null:
		main.btn_slowmo_pause = Button.new()
		main.btn_slowmo_pause.name = "BtnSlowMoPause"
		main.btn_slowmo_pause.custom_minimum_size = Vector2(0, 34)
		main.btn_slowmo_pause.add_theme_font_size_override("font_size", 12)
		main.btn_slowmo_pause.text = "ПАУЗА ФИЗИКИ (0x)" if main.language_code == "ru" else "PAUSE PHYSICS (0x)"
		RixofUI.style_button(main.btn_slowmo_pause, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 10, 6)
		main.btn_slowmo_pause.pressed.connect(func(): main._toggle_physics_freeze())
		sm_vbox.add_child(main.btn_slowmo_pause)
		var sm_close := Button.new()
		sm_close.name = "BtnSlowMoClose"
		sm_close.text = Loc.t("CLOSE", "ЗАКРЫТЬ")
		sm_close.custom_minimum_size = Vector2(0, 34)
		sm_close.add_theme_font_size_override("font_size", 12)
		RixofUI.style_button(sm_close, RixofUI.asphalt(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 10, 5)
		sm_close.pressed.connect(func(): main.slowmo_dropdown.visible = false)
		sm_vbox.add_child(sm_close)
	if main.signals_dropdown != null:
		var sig_hb := main.signals_dropdown.get_node_or_null("HBox") as HBoxContainer
		if sig_hb != null and sig_hb.get_node_or_null("BtnSignalsClose") == null:
			var sc := Button.new()
			sc.name = "BtnSignalsClose"
			sc.text = "✕"
			sc.custom_minimum_size = Vector2(40, 44)
			sc.add_theme_font_size_override("font_size", 14)
			RixofUI.style_button(sc, RixofUI.asphalt(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 6, 4)
			sc.pressed.connect(func(): main.signals_dropdown.visible = false)
			sig_hb.add_child(sc)
	main.reset_btn.pressed.connect(func():
		main._reset_active_vehicle()
	)
	main.pause_btn.pressed.connect(func():
		main._toggle_radial_menu(false)
		main.slowmo_dropdown.visible = false
		main._set_app_state(Main.AppState.PAUSED if main.app_state == Main.AppState.PLAYING else Main.AppState.PLAYING)
	)
	main.menu_btn.pressed.connect(func():
		main._toggle_radial_menu(false)
		main.slowmo_dropdown.visible = false
		if main.mp_client != null and main.mp_client.in_room:
			main.mp_client.leave_room("")
		main._set_app_state(Main.AppState.MENU)
	)

	# Pause menu
	main.get_node("UILayer/PausePanel/VBox/BtnResume").pressed.connect(func(): main._set_app_state(Main.AppState.PLAYING))
	main.get_node("UILayer/PausePanel/VBox/BtnPauseReset").pressed.connect(func():
		main._set_app_state(Main.AppState.PLAYING)
		main._reset_active_vehicle()
	)
	main.get_node("UILayer/PausePanel/VBox/BtnPauseVehicles").pressed.connect(func():
		main.return_state = Main.AppState.PAUSED
		main.pending_vehicle_idx = main.selected_vehicle_idx
		main.pending_config_idx = main.selected_config_idx
		main.garage_showing_configs = false
		main._rebuild_vehicle_grid()
		main._refresh_selector_highlights()
		main._set_app_state(Main.AppState.VEHICLE_SELECT)
	)
	main.get_node("UILayer/PausePanel/VBox/BtnPauseMaps").pressed.connect(func():
		main.return_state = Main.AppState.PAUSED
		main.pending_terrain_idx = main.selected_terrain_idx
		main._refresh_selector_highlights()
		main._set_app_state(Main.AppState.MAP_SELECT)
	)
	main.get_node("UILayer/PausePanel/VBox/BtnPauseSettings").pressed.connect(func():
		main.return_state = Main.AppState.PAUSED
		main._set_app_state(Main.AppState.SETTINGS)
	)
	main.get_node("UILayer/PausePanel/VBox/BtnPauseMenu").pressed.connect(func():
		if main.mp_client != null and main.mp_client.in_room:
			main.mp_client.leave_room("")
		main._set_app_state(Main.AppState.MENU)
	)

	main.btn_gear_up.pressed.connect(func():
		main.sim_node.shift_up()
		main.is_reverse_engaged = (main.sim_node.get_current_gear() < 0)
	)
	main.btn_gear_down.pressed.connect(func():
		main.sim_node.shift_down()
		main.is_reverse_engaged = (main.sim_node.get_current_gear() < 0)
	)

# ----------------------------------------------------------------------------
# Photo Mode + Optional RIXOF Watermark Frame + Gallery Export
# ----------------------------------------------------------------------------
func _build_photo_mode_overlay() -> void:
	if main.photo_overlay != null or main.hud_root == null:
		return
	main.photo_overlay = Control.new()
	main.photo_overlay.name = "PhotoModeOverlay"
	main.photo_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	main.photo_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main.photo_overlay.visible = false
	main.hud_root.add_child(main.photo_overlay)

	var bar := PanelContainer.new()
	bar.name = "PhotoBar"
	bar.anchor_left = 0.5
	bar.anchor_right = 0.5
	bar.anchor_top = 1.0
	bar.anchor_bottom = 1.0
	bar.offset_left = -250.0
	bar.offset_right = 250.0
	bar.grow_horizontal = Control.GROW_DIRECTION_BOTH
	bar.offset_top = -74.0
	bar.offset_bottom = -16.0
	RixofUI.style_panel(bar, RixofUI.graphite(0.94), 18, 14, 10)
	main.photo_overlay.add_child(bar)

	var hb := HBoxContainer.new()
	hb.alignment = BoxContainer.ALIGNMENT_CENTER
	hb.add_theme_constant_override("separation", 10)
	bar.add_child(hb)

	main.photo_btn_capture = Button.new()
	main.photo_btn_capture.name = "BtnPhotoCapture"
	main.photo_btn_capture.text = "CAPTURE PHOTO"
	main.photo_btn_capture.custom_minimum_size = Vector2(160, 42)
	main.photo_btn_capture.add_theme_font_size_override("font_size", 14)
	RixofUI.style_accent_button(main.photo_btn_capture, 12, 14, 6)
	main.photo_btn_capture.pressed.connect(func(): main.capture_photo())
	hb.add_child(main.photo_btn_capture)

	main.photo_btn_pause = Button.new()
	main.photo_btn_pause.name = "BtnPhotoPauseToggle"
	main.photo_btn_pause.text = "RESUME" if main.physics_frozen else "PAUSE"
	main.photo_btn_pause.custom_minimum_size = Vector2(118, 42)
	main.photo_btn_pause.add_theme_font_size_override("font_size", 13)
	RixofUI.style_button(main.photo_btn_pause, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 12, 6)
	main.photo_btn_pause.pressed.connect(func():
		main._toggle_physics_freeze()
	)
	hb.add_child(main.photo_btn_pause)

	main.photo_btn_wm = Button.new()
	main.photo_btn_wm.name = "BtnPhotoWatermarkToggle"
	main.photo_btn_wm.text = "WATERMARK: " + ("ON" if main.photo_watermark_enabled else "OFF")
	main.photo_btn_wm.custom_minimum_size = Vector2(168, 42)
	main.photo_btn_wm.add_theme_font_size_override("font_size", 13)
	RixofUI.style_button(main.photo_btn_wm, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 12, 6)
	main.photo_btn_wm.pressed.connect(func():
		main.photo_watermark_enabled = not main.photo_watermark_enabled
		main._save_persistent_settings()
		main._refresh_settings_labels()
	)
	hb.add_child(main.photo_btn_wm)

	main.photo_btn_close = Button.new()
	main.photo_btn_close.name = "BtnPhotoExit"
	main.photo_btn_close.text = "EXIT"
	main.photo_btn_close.custom_minimum_size = Vector2(96, 42)
	main.photo_btn_close.add_theme_font_size_override("font_size", 13)
	RixofUI.style_button(main.photo_btn_close, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 12, 6)
	main.photo_btn_close.pressed.connect(func(): main._exit_photo_mode())
	hb.add_child(main.photo_btn_close)

	main.photo_watermark_overlay = Main.PHOTO_WATERMARK_SCRIPT.new()
	main.photo_watermark_overlay.name = "PhotoWatermarkOverlay"
	main.photo_watermark_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	main.photo_watermark_overlay.visible = false
	main.hud_root.add_child(main.photo_watermark_overlay)

	main.photo_flash_rect = ColorRect.new()
	main.photo_flash_rect.name = "PhotoFlash"
	main.photo_flash_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	main.photo_flash_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main.photo_flash_rect.color = Color(1.0, 1.0, 1.0, 0.0)
	main.photo_flash_rect.visible = false
	main.hud_root.add_child(main.photo_flash_rect)
