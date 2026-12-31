extends RefCounted
## In-game sandbox panels: sandbox overlays/HUD pads, commands panel, couplers panel + 3D markers,
## tyres panel, crash-dummy panel, refuel UI.
## Functions moved out of Main.gd verbatim; Main keeps thin forwarding stubs with the same names.
## All scene state still lives on Main and is accessed through `main`.

var main: Main
var _command_revision := 0
var _handle_presses := {}
var _crew_car := 0          # uid of the vehicle picked in the DUMMIES panel, 0 = the one the player drives
const SKIN_PICKER := preload("res://scripts/main/SkinPicker.gd")
const PEOPLE_GEAR := preload("res://scripts/main/PeopleGear.gd")


func _init(m: Main) -> void:
	main = m


func _build_sandbox_overlays() -> void:
	var accent := RixofUI.COL_ACCENT
	var accent_h := RixofUI.COL_ACCENT_HOVER
	var neutral := RixofUI.COL_CARD
	var neutral_h := RixofUI.COL_ASPHALT_HOVER

	# 1. BeamNG-style Messages Widget / Status Feed (draggable, resizable & hideable in HUD & Widget Designer!)
	main._status_feed_box = VBoxContainer.new()
	main._status_feed_box.name = "MessagesWidget"
	main._status_feed_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main._status_feed_box.set_anchors_preset(Control.PRESET_TOP_LEFT)
	main._status_feed_box.size = Main.HUD_LAYOUT_BASE_SIZES["messages"]
	main._status_feed_box.add_theme_constant_override("separation", 5)
	main.hud_root.add_child(main._status_feed_box)

	main.hud_toast_panel = PanelContainer.new()
	main.hud_toast_panel.name = "HudToast"
	main.hud_toast_panel.visible = false
	main.hud_toast_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main.hud_toast_panel.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	main.hud_toast_panel.custom_minimum_size = Vector2(180.0, 0.0)
	RixofUI.style_panel(main.hud_toast_panel, RixofUI.graphite(0.90), 14, 14, 8)
	main.hud_toast_label = Label.new()
	main.hud_toast_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	main.hud_toast_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	main.hud_toast_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	main.hud_toast_label.custom_minimum_size = Vector2(200.0, 0.0)
	main.hud_toast_label.add_theme_font_size_override("font_size", 12)
	main.hud_toast_label.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	main.hud_toast_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main.hud_toast_panel.add_child(main.hud_toast_label)
	main._status_feed_box.add_child(main.hud_toast_panel)

	# 2. Free Camera Overlay (Left analog fly joystick, center crosshair, Right UP/DOWN/SPEED/TO CAR)
	main.freecam_overlay = Control.new()
	main.freecam_overlay.name = "FreeCamOverlay"
	main.freecam_overlay.visible = false
	main.freecam_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main.freecam_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	main.hud_root.add_child(main.freecam_overlay)

	# Subtle center crosshair reticle
	var cross_h := ColorRect.new()
	cross_h.color = Color(1.0, 1.0, 1.0, 0.70)
	cross_h.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cross_h.set_anchors_preset(Control.PRESET_CENTER)
	cross_h.offset_left = -8.0; cross_h.offset_right = 8.0
	cross_h.offset_top = -1.0; cross_h.offset_bottom = 1.0
	main.freecam_overlay.add_child(cross_h)
	var cross_v := ColorRect.new()
	cross_v.color = Color(1.0, 1.0, 1.0, 0.70)
	cross_v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cross_v.set_anchors_preset(Control.PRESET_CENTER)
	cross_v.offset_left = -1.0; cross_v.offset_right = 1.0
	cross_v.offset_top = -8.0; cross_v.offset_bottom = 8.0
	main.freecam_overlay.add_child(cross_v)

	main.fc_joystick = Main.TOUCH_JOYSTICK_SCRIPT.new()
	main.fc_joystick.name = "FreeCamJoystick"
	main.fc_joystick.label_text = "FLY"
	main.fc_joystick.custom_minimum_size = Vector2(204, 204)
	main.fc_joystick.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	main.fc_joystick.offset_left = 14.0; main.fc_joystick.offset_right = 218.0
	main.fc_joystick.offset_top = -218.0; main.fc_joystick.offset_bottom = -14.0
	main.freecam_overlay.add_child(main.fc_joystick)

	var fc_right := VBoxContainer.new()
	fc_right.name = "FreeCamRightPad"
	fc_right.mouse_filter = Control.MOUSE_FILTER_IGNORE
	fc_right.add_theme_constant_override("separation", 7)
	fc_right.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	fc_right.grow_vertical = Control.GROW_DIRECTION_BEGIN
	fc_right.offset_left = -162.0; fc_right.offset_right = -14.0
	fc_right.offset_top = -384.0; fc_right.offset_bottom = -36.0
	main.freecam_overlay.add_child(fc_right)
	main.fc_right_pad = fc_right

	main.fc_btn_speed = Button.new()
	main.fc_btn_speed.text = Loc.t("SPEED ", "СКОРОСТЬ ") + Main.FREECAM_SPEED_LABELS[main.freecam_speed_idx]
	main.fc_btn_speed.custom_minimum_size = Vector2(148, 42)
	main.fc_btn_speed.add_theme_font_size_override("font_size", 14)
	main._style_button(main.fc_btn_speed, neutral, neutral_h, 10, 10, 6)
	main.cameras.tap_or_hold(main.fc_btn_speed, func(): main.set_freecam_speed(main.freecam_speed_idx + 1), main.cameras.open_speeds)
	fc_right.add_child(main.fc_btn_speed)

	main.fc_btn_photo = Button.new()
	main.fc_btn_photo.name = "BtnFreeCamPhoto"
	main.fc_btn_photo.text = "PHOTO"
	main.fc_btn_photo.custom_minimum_size = Vector2(148, 42)
	main.fc_btn_photo.add_theme_font_size_override("font_size", 14)
	main._style_button(main.fc_btn_photo, Color(0.72, 0.48, 0.14, 0.94), Color(0.86, 0.58, 0.18, 1.0), 10, 10, 6)
	main.fc_btn_photo.pressed.connect(func(): main._enter_photo_mode())
	fc_right.add_child(main.fc_btn_photo)

	main.fc_btn_tp_car = Button.new()
	main.fc_btn_tp_car.name = "BtnFreeCamTpCar"
	main.fc_btn_tp_car.text = "TP CAR"
	main.fc_btn_tp_car.custom_minimum_size = Vector2(148, 48)
	main.fc_btn_tp_car.add_theme_font_size_override("font_size", 14)
	main._style_button(main.fc_btn_tp_car, neutral, neutral_h, 10, 10, 6)
	main.fc_btn_tp_car.pressed.connect(func():
		# Teleport active vehicle directly to current Free Cam position & look heading WITHOUT repairing damage!
		var fwd_v: Vector3 = -main.camera.global_transform.basis.z
		var cam_yaw: float = atan2(fwd_v.z, -fwd_v.x)
		var surf_y: float = float(main.sim_node.get_surface_height_at(main.freecam_pos.x, main.freecam_pos.z, main.freecam_pos.y + 0.5))
		var drop_y: float = maxf(main.freecam_pos.y - 0.85, surf_y)
		main.sim_node.teleport_active_vehicle(Vector3(main.freecam_pos.x, drop_y, main.freecam_pos.z), cam_yaw, false)
		main._update_all_vehicle_visuals()
		main._show_hud_toast("TP CAR  •  MOVED HERE (NO REPAIR)")
	)
	fc_right.add_child(main.fc_btn_tp_car)

	main.fc_btn_up = _make_hold_pad("UP", Vector2(148, 58), 15)
	main.fc_btn_down = _make_hold_pad("DOWN", Vector2(148, 58), 15)
	fc_right.add_child(main.fc_btn_up)
	fc_right.add_child(main.fc_btn_down)

	main.fc_btn_return = Button.new()
	main.fc_btn_return.text = "TO CAR"
	main.fc_btn_return.custom_minimum_size = Vector2(148, 46)
	main.fc_btn_return.add_theme_font_size_override("font_size", 14)
	main._style_button(main.fc_btn_return, accent, accent_h, 10, 10, 6)
	main.fc_btn_return.pressed.connect(func(): main._exit_freecam())
	fc_right.add_child(main.fc_btn_return)

	# 3. Precision Vehicle Lift / Place Overlay (RoR Backspace-style multi-touch!)
	main.move_car_overlay = Control.new()
	main.move_car_overlay.name = "MoveCarOverlay"
	main.move_car_overlay.visible = false
	main.move_car_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main.move_car_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	main.hud_root.add_child(main.move_car_overlay)

	main.mv_action_bar = PanelContainer.new()
	main.mv_action_bar.name = "MoveActionBar"
	main.mv_action_bar.set_anchors_preset(Control.PRESET_CENTER_TOP)
	main.mv_action_bar.offset_left = -410.0; main.mv_action_bar.offset_right = 410.0
	main.mv_action_bar.offset_top = 60.0; main.mv_action_bar.offset_bottom = 122.0
	main._style_panel(main.mv_action_bar, Color(0.07, 0.09, 0.13, 0.92), Color(0.24, 0.29, 0.36, 0.65), 12, 10, 7, 1)
	main.move_car_overlay.add_child(main.mv_action_bar)

	var mv_hb := HBoxContainer.new()
	mv_hb.add_theme_constant_override("separation", 8)
	main.mv_action_bar.add_child(mv_hb)

	var btn_mv_editor := Button.new()
	btn_mv_editor.text = Loc.t("EDITOR", "РЕДАКТОР")
	btn_mv_editor.custom_minimum_size = Vector2(0, 48)
	btn_mv_editor.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_mv_editor.add_theme_font_size_override("font_size", 14)
	main._style_button(btn_mv_editor, accent, accent_h, 8, 10, 6)
	btn_mv_editor.pressed.connect(func():
		main._exit_move_vehicle_mode(false)
		if main.world_editor != null:
			main.world_editor.open()
	)
	mv_hb.add_child(btn_mv_editor)

	var btn_mv_level := Button.new()
	btn_mv_level.text = "UPRIGHT"
	btn_mv_level.custom_minimum_size = Vector2(0, 48)
	btn_mv_level.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_mv_level.add_theme_font_size_override("font_size", 14)
	main._style_button(btn_mv_level, neutral, neutral_h, 8, 10, 6)
	btn_mv_level.pressed.connect(func():
		main.sim_node.move_active_vehicle(Vector3.ZERO, 0.0, true)
		main._update_all_vehicle_visuals()
		main._show_hud_toast("VEHICLE UPRIGHTED (NO REPAIR)")
	)
	mv_hb.add_child(btn_mv_level)

	main.mv_btn_fine = Button.new()
	main.mv_btn_fine.text = "FAST"
	main.mv_btn_fine.custom_minimum_size = Vector2(0, 48)
	main.mv_btn_fine.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	main.mv_btn_fine.add_theme_font_size_override("font_size", 14)
	main._style_button(main.mv_btn_fine, neutral, neutral_h, 8, 10, 6)
	main.mv_btn_fine.pressed.connect(func():
		main._move_car_fine_mode = not main._move_car_fine_mode
		main.mv_btn_fine.text = "FINE" if main._move_car_fine_mode else "FAST"
	)
	mv_hb.add_child(main.mv_btn_fine)

	var btn_mv_spawn := Button.new()
	btn_mv_spawn.text = "SET SPAWN"
	btn_mv_spawn.custom_minimum_size = Vector2(0, 48)
	btn_mv_spawn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_mv_spawn.add_theme_font_size_override("font_size", 14)
	main._style_button(btn_mv_spawn, neutral, neutral_h, 8, 10, 6)
	btn_mv_spawn.pressed.connect(func():
		var p: Vector3 = main.sim_node.get_vehicle_position()
		var d: Vector3 = main.sim_node.get_vehicle_direction()
		var yaw: float = atan2(d.z, -d.x)
		main.sim_node.set_vehicle_spawn_point(p, yaw)
		main._show_hud_toast("SPAWN POINT SAVED  •  CAR %d" % (main.sim_node.get_active_vehicle_index() + 1))
	)
	mv_hb.add_child(btn_mv_spawn)

	var btn_mv_drop := Button.new()
	btn_mv_drop.text = "DROP HERE"
	btn_mv_drop.custom_minimum_size = Vector2(0, 48)
	btn_mv_drop.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_mv_drop.add_theme_font_size_override("font_size", 14)
	main._style_button(btn_mv_drop, accent, accent_h, 8, 12, 6)
	btn_mv_drop.pressed.connect(func(): main._exit_move_vehicle_mode(false))
	mv_hb.add_child(btn_mv_drop)

	var btn_mv_cancel := Button.new()
	btn_mv_cancel.text = "CANCEL"
	btn_mv_cancel.custom_minimum_size = Vector2(0, 48)
	btn_mv_cancel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_mv_cancel.add_theme_font_size_override("font_size", 14)
	main._style_button(btn_mv_cancel, Color(0.18, 0.14, 0.16, 0.92), Color(0.32, 0.20, 0.22, 0.98), 8, 10, 6)
	btn_mv_cancel.pressed.connect(func(): main._exit_move_vehicle_mode(true))
	mv_hb.add_child(btn_mv_cancel)

	main.mv_joystick = Main.TOUCH_JOYSTICK_SCRIPT.new()
	main.mv_joystick.name = "MoveCarJoystick"
	main.mv_joystick.label_text = "MOVE"
	main.mv_joystick.custom_minimum_size = Vector2(204, 204)
	main.mv_joystick.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	main.mv_joystick.offset_left = 14.0; main.mv_joystick.offset_right = 218.0
	main.mv_joystick.offset_top = -218.0; main.mv_joystick.offset_bottom = -14.0
	main.move_car_overlay.add_child(main.mv_joystick)

	var mv_grid := GridContainer.new()
	mv_grid.name = "MoveRightGrid"
	mv_grid.columns = 2
	mv_grid.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mv_grid.add_theme_constant_override("h_separation", 12)
	mv_grid.add_theme_constant_override("v_separation", 12)
	mv_grid.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	mv_grid.offset_left = -254.0; mv_grid.offset_right = -14.0
	mv_grid.offset_top = -198.0; mv_grid.offset_bottom = -14.0
	main.move_car_overlay.add_child(mv_grid)
	main.mv_right_grid = mv_grid

	main.mv_btn_rot_l = _make_hold_pad("ROT L", Vector2(114, 86), 16)
	main.mv_btn_rot_r = _make_hold_pad("ROT R", Vector2(114, 86), 16)
	main.mv_btn_up = _make_hold_pad("UP +", Vector2(114, 86), 16)
	main.mv_btn_down = _make_hold_pad("DOWN -", Vector2(114, 86), 16)
	mv_grid.add_child(main.mv_btn_rot_l)
	mv_grid.add_child(main.mv_btn_rot_r)
	mv_grid.add_child(main.mv_btn_up)
	mv_grid.add_child(main.mv_btn_down)

	# 4. BeamNG-Style Floating Couplers Panel + Glowing 3D Lock Markers
	main.couplers_viz_root = Node3D.new()
	main.couplers_viz_root.name = "CouplersVizRoot"
	main.add_child(main.couplers_viz_root)

	main.couplers_panel = PanelContainer.new()
	main.couplers_panel.name = "CouplersPanel"
	main.couplers_panel.visible = false
	main.couplers_panel.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	main.couplers_panel.offset_left = -396.0
	main.couplers_panel.offset_right = 0.0
	main.couplers_panel.offset_top = 68.0
	main.couplers_panel.offset_bottom = 410.0
	main._style_panel(main.couplers_panel, Color(0.07, 0.09, 0.13, 0.92), Color(0.24, 0.29, 0.36, 0.65), 12, 12, 10, 1)
	main.hud_root.add_child(main.couplers_panel)

	var cp_vbox := VBoxContainer.new()
	cp_vbox.add_theme_constant_override("separation", 10)
	main.couplers_panel.add_child(cp_vbox)

	var cp_hdr := HBoxContainer.new()
	cp_hdr.add_theme_constant_override("separation", 8)
	cp_vbox.add_child(cp_hdr)

	var cp_title := Label.new()
	cp_title.text = "COUPLERS"
	cp_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cp_title.add_theme_font_size_override("font_size", 16)
	cp_title.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0))
	cp_hdr.add_child(cp_title)

	var cp_close := Button.new()
	cp_close.text = "X"
	cp_close.custom_minimum_size = Vector2(42, 36)
	cp_close.add_theme_font_size_override("font_size", 15)
	main._style_button(cp_close, neutral, neutral_h, 6, 6, 2)
	cp_close.pressed.connect(func():
		main.couplers_panel.visible = false
		main._update_couplers_panel_and_3d_markers(0.0)
	)
	cp_hdr.add_child(cp_close)

	var cp_hint := Label.new()
	cp_hint.text = "Glowing markers show hitches & lock pins in 3D"
	cp_hint.add_theme_font_size_override("font_size", 11)
	cp_hint.add_theme_color_override("font_color", Color(0.62, 0.69, 0.78))
	cp_vbox.add_child(cp_hint)

	var cp_scroll := ScrollContainer.new()
	cp_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	cp_scroll.custom_minimum_size = Vector2(0, 175)
	cp_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	cp_vbox.add_child(cp_scroll)
	main.couplers_scroll = cp_scroll

	main.couplers_list = VBoxContainer.new()
	main.couplers_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	main.couplers_list.add_theme_constant_override("separation", 6)
	cp_scroll.add_child(main.couplers_list)

	var cp_bulk := HBoxContainer.new()
	cp_bulk.add_theme_constant_override("separation", 8)
	cp_vbox.add_child(cp_bulk)

	var btn_cpl_arm_all := Button.new()
	btn_cpl_arm_all.text = "LOCK / ARM ALL"
	btn_cpl_arm_all.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_cpl_arm_all.custom_minimum_size = Vector2(0, 32)
	btn_cpl_arm_all.add_theme_font_size_override("font_size", 11)
	main._style_button(btn_cpl_arm_all, accent, accent_h, 7, 8, 4)
	btn_cpl_arm_all.pressed.connect(func():
		main.sim_node.arm_or_lock_all_couplers()
		_rebuild_couplers_panel()
		main._update_couplers_panel_and_3d_markers(0.0)
		main._show_hud_toast("COUPLERS ARMED / LOCKED")
	)
	cp_bulk.add_child(btn_cpl_arm_all)

	var btn_cpl_unlock_all := Button.new()
	btn_cpl_unlock_all.text = "UNLOCK ALL"
	btn_cpl_unlock_all.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_cpl_unlock_all.custom_minimum_size = Vector2(0, 32)
	btn_cpl_unlock_all.add_theme_font_size_override("font_size", 11)
	main._style_button(btn_cpl_unlock_all, neutral, neutral_h, 7, 8, 4)
	btn_cpl_unlock_all.pressed.connect(func():
		main.sim_node.unlock_all_couplers()
		_rebuild_couplers_panel()
		main._update_couplers_panel_and_3d_markers(0.0)
		main._show_hud_toast("COUPLERS UNLOCKED")
	)
	cp_bulk.add_child(btn_cpl_unlock_all)

	# 5. Build 19: BeamNG-style Vehicle Configurator Drawer
	main.configurator_ui = Main.CONFIGURATOR_UI_SCRIPT.new()
	main.configurator_ui.config_selected.connect(func(c_idx: int):
		if main._replace_active_vehicle(main.selected_vehicle_idx, c_idx):
			main.open_configurator()
	)
	main.configurator_ui.open_garage_requested.connect(func():
		main._on_radial_action("garage")
	)
	main.configurator_ui.paint_changed.connect(func(rgba: Array, finish_idx: int):
		var ai: int = main.sim_node.get_active_vehicle_index()
		if ai >= 0 and ai < main.vehicle_slots.size():
			var cust: Dictionary = main.vehicle_slots[ai].get("custom", {}).duplicate(true)
			cust["paint"] = rgba
			cust["finish"] = finish_idx
			main.apply_vehicle_custom_for(ai, cust)
			if main.mp_client != null and main.mp_client.in_room:
				main.mp_client.send_vehicle_custom(cust)
	)
	main.configurator_ui.skin_selected.connect(func(skin_name: String):
		var ai: int = main.sim_node.get_active_vehicle_index()
		if ai >= 0 and ai < main.vehicle_slots.size():
			var cust: Dictionary = main.vehicle_slots[ai].get("custom", {}).duplicate(true)
			cust["skin"] = skin_name
			main.apply_vehicle_custom_for(ai, cust) # rebuilds the visual slot with the skin's textures / materials
			if main.mp_client != null and main.mp_client.in_room:
				main.mp_client.send_vehicle_custom(main.vehicle_slots[ai].get("custom", {}))
			main.open_configurator()
	)
	main.configurator_ui.parts_changed.connect(func(hidden_parts: Array):
		var ai: int = main.sim_node.get_active_vehicle_index()
		if ai >= 0 and ai < main.vehicle_slots.size():
			var cust: Dictionary = main.vehicle_slots[ai].get("custom", {}).duplicate(true)
			cust["hidden_parts"] = hidden_parts
			main.apply_vehicle_custom_for(ai, cust)
			if main.mp_client != null and main.mp_client.in_room:
				main.mp_client.send_vehicle_custom(cust)
	)
	var set_custom := func(key: String, value: Variant):
		var ai: int = main.sim_node.get_active_vehicle_index()
		if ai >= 0 and ai < main.vehicle_slots.size():
			var cust: Dictionary = main.vehicle_slots[ai].get("custom", {}).duplicate(true)
			cust[key] = value
			main.apply_vehicle_custom_for(ai, cust)
			if main.mp_client != null and main.mp_client.in_room:
				main.mp_client.send_vehicle_custom(cust)
	main.configurator_ui.fitted_parts_changed.connect(func(fitted: Dictionary): set_custom.call("parts", fitted))
	main.configurator_ui.rim_color_changed.connect(func(rgba: Array): set_custom.call("rim_color", rgba))
	main.configurator_ui.plates.changed.connect(func(cfg: Dictionary):
		set_custom.call("plates", cfg)
		main.plates.save()
	)
	main.configurator_ui.plates.look_requested.connect(main.plates.look_at_end)
	main.configurator_ui.plates.closed.connect(main.plates.look_away)
	main.configurator_ui.tuning_changed.connect(func(pwr: float, grip: float, psi: float):
		main.sim_node.set_vehicle_tuning(pwr, grip, NAN, NAN) # the suspension has a tab of its own
		main.sim_node.set_tyre_pressure(psi)
	)
	main.configurator_ui.wheel_tyre_pressure_changed.connect(func(w_idx: int, psi: float):
		if main.sim_node.has_method("set_wheel_tyre_pressure"):
			main.sim_node.set_wheel_tyre_pressure(w_idx, psi)
	)
	main.configurator_ui.handling_changed.connect(func(values: Dictionary):
		main.sim_node.set_vehicle_handling(values)
		if values.has("ev_unlock") or values.has("ev_wheelie"):
			var ai: int = main.sim_node.get_active_vehicle_index()
			if ai >= 0 and ai < main.vehicle_slots.size():
				if values.has("ev_unlock") and not bool(values["ev_unlock"]):
					main.vehicle_slots[ai]["ev_wheelie"] = false
				elif values.has("ev_wheelie"):
					main.vehicle_slots[ai]["ev_wheelie"] = bool(values["ev_wheelie"])
			main._refresh_wheelie_allowed()
	)
	var springs: SuspensionPage = main.configurator_ui.suspension
	springs.read_info = func() -> Dictionary: return main.sim_node.get_vehicle_suspension()
	springs.read_travel = func() -> PackedFloat32Array: return main.sim_node.get_wheel_travel()
	springs.changed.connect(func(values: Dictionary):
		main.sim_node.set_vehicle_suspension(values)
		main._refresh_quick_air_btn()
	)
	springs.bounce_requested.connect(func(): main.sim_node.bounce_vehicle(1.2))
	springs.air_panel_requested.connect(func():
		main.configurator_ui.visible = false
		main.toggle_air_panel(true)
	)
	main.configurator_ui.tyre_kind_selected.connect(func(kind: int):
		main.sim_node.set_tyre_kind(kind)
		var ai: int = main.sim_node.get_active_vehicle_index()
		if ai >= 0 and ai < main.vehicle_slots.size():
			var cust: Dictionary = main.vehicle_slots[ai].get("custom", {})
			cust["tyre_kind"] = kind
			main.vehicle_slots[ai]["custom"] = cust
	)
	var refresh_interior := func():
		main.configurator_ui.refresh_dash_screen(main.cabin_items.has_dash_screen(), main.cabin_items.dash_screen_config())
		main.configurator_ui.refresh_interior(main.cabin_items.available(), main.cabin_items.display_config())
		main.configurator_ui.refresh_dashcam(main.cabin_items.available(), main.cabin_items.camera_config(), main.camera_mode == Main.View.ITEM)
	main.configurator_ui.interior_shown.connect(func(on: bool):
		main.cabin_items.show_cabin(on)
		if on:
			refresh_interior.call()
	)
	main.configurator_ui.dash_screen_changed.connect(func(cfg: Dictionary):
		main.cabin_items.set_dash_screen(cfg)
		refresh_interior.call()
	)
	main.configurator_ui.display_toggled.connect(func(on: bool):
		main.cabin_items.set_display(main.cabin_items.default_config() if on else {})
		refresh_interior.call()
	)
	main.configurator_ui.display_changed.connect(func(key: String, value: float):
		var cfg: Dictionary = main.cabin_items.display_config()
		if not cfg.is_empty():
			cfg[key] = value
			if key in ["x", "z"]:
				cfg = main.cabin_items.inside_glass(cfg)
			main.cabin_items.set_display(cfg, false)
	)
	main.configurator_ui.dashcam_placed.connect(func(place: String):
		main.cabin_items.set_camera(main.cabin_items.camera_preset(place) if place else {})
		if place.is_empty() and main.camera_mode == Main.View.ITEM:
			main.cabin_items.look_through(false)
		refresh_interior.call()
	)
	main.configurator_ui.dashcam_changed.connect(func(key: String, value: float):
		var cfg: Dictionary = main.cabin_items.camera_config()
		if not cfg.is_empty():
			cfg[key] = value
			main.cabin_items.set_camera(cfg, false)
	)
	main.configurator_ui.dashcam_viewed.connect(func():
		main.cabin_items.look_through(main.camera_mode != Main.View.ITEM)
		refresh_interior.call()
	)
	main.configurator_ui.save_build_requested.connect(func(): main.garage_save_current_prompt())
	main.configurator_ui.drivetrain_action.connect(func(act: String):
		match act:
			"drive_mode": main.sim_node.toggle_transfer_mode()
			"drive_range": main.sim_node.toggle_transfer_range()
			"drive_wheels": main.sim_node.cycle_differentials(false)
			"drive_axles": main.sim_node.cycle_differentials(true)
			"drive_tc": main.sim_node.toggle_traction_control()
			"drive_abs": main.sim_node.toggle_anti_lock_brake()
		if act == "drive_range":
			main.show_range_toast(main.sim_node.get_drivetrain_state())
		main.configurator_ui.refresh_drivetrain(main.sim_node.get_drivetrain_state())
		main.radial_menu.set_drivetrain_state(main.sim_node.get_drivetrain_state())
	)
	main.hud_root.add_child(main.configurator_ui)

	# 6. Build 19: BeamNG-style Walk Mode Overlay + Floating 3D Door/Hood/Trunk Handle Buttons
	main.walk_overlay = Control.new()
	main.walk_overlay.name = "WalkOverlay"
	main.walk_overlay.visible = false
	main.walk_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	main.walk_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main.hud_root.add_child(main.walk_overlay)

	main.walk_handles_layer = Control.new()
	main.walk_handles_layer.name = "WalkHandlesLayer"
	main.walk_handles_layer.set_anchors_preset(Control.PRESET_FULL_RECT)
	main.walk_handles_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	# Parented directly under hud_root so interactive 3D door triggers work BOTH in Walk Mode AND First-Person (COCKPIT / DUMMY)!
	main.hud_root.add_child(main.walk_handles_layer)

	main._walk_handle_buttons.clear()
	for hi in range(12):
		var hbtn := Button.new()
		hbtn.name = "WalkHandle_%d" % hi
		hbtn.visible = false
		hbtn.text = ""
		hbtn.focus_mode = Control.FOCUS_NONE
		hbtn.custom_minimum_size = Vector2(38, 38)
		var dot := Panel.new()
		dot.name = "Dot"
		dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
		dot.set_anchors_preset(Control.PRESET_CENTER)
		dot.offset_left = -6.0; dot.offset_right = 6.0
		dot.offset_top = -6.0; dot.offset_bottom = 6.0
		hbtn.add_child(dot)
		main._style_walk_trigger(hbtn, false)
		hbtn.set_meta("styled_open", false)
		var cap_btn := hbtn
		# The pool may project a different handle under the same finger next frame.
		hbtn.button_down.connect(func():
			_handle_presses[cap_btn] = [cap_btn.get_meta("actor_idx", -1), cap_btn.get_meta("part_id", "")]
		)
		hbtn.pressed.connect(func():
			var a_i: int = int(cap_btn.get_meta("actor_idx", -1))
			var pid: String = str(cap_btn.get_meta("part_id", ""))
			var target: Array = _handle_presses.get(cap_btn, [])
			_handle_presses.erase(cap_btn)
			if target != [a_i, pid] or not cap_btn.is_visible_in_tree():
				return
			if a_i >= 0 and not pid.is_empty():
				if main.sim_node.toggle_interactive_part(a_i, pid):
					var pmask: int = main.sim_node.get_panel_open_mask_for(a_i)
					if a_i < main.vehicle_slots.size():
						var cust: Dictionary = main.vehicle_slots[a_i].get("custom", {}).duplicate(true)
						cust["panel_mask"] = pmask
						main.vehicle_slots[a_i]["custom"] = cust
						if main.mp_client != null and main.mp_client.in_room and a_i == main.sim_node.get_active_vehicle_index():
							main.mp_client.send_vehicle_custom(cust)
		)
		main.walk_handles_layer.add_child(hbtn)
		main._walk_handle_buttons.append(hbtn)

	main.walk_joystick = Main.TOUCH_JOYSTICK_SCRIPT.new()
	main.walk_joystick.name = "WalkJoystick"
	main.walk_joystick.label_text = "WALK"
	main.walk_joystick.custom_minimum_size = Vector2(204, 204)
	main.walk_joystick.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	main.walk_joystick.offset_left = 16.0; main.walk_joystick.offset_right = 220.0
	main.walk_joystick.offset_top = -220.0; main.walk_joystick.offset_bottom = -16.0
	main.walk_overlay.add_child(main.walk_joystick)

	main.walk_right_pad = VBoxContainer.new()
	main.walk_right_pad.name = "WalkRightPad"
	main.walk_right_pad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main.walk_right_pad.add_theme_constant_override("separation", 10)
	main.walk_right_pad.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	main.walk_right_pad.offset_left = -138.0; main.walk_right_pad.offset_right = -16.0
	main.walk_right_pad.offset_top = -254.0; main.walk_right_pad.offset_bottom = -16.0
	main.walk_overlay.add_child(main.walk_right_pad)

	main.walk_btn_sprint = Button.new()
	main.walk_btn_sprint.name = "WalkSprintBtn"
	main.walk_btn_sprint.text = "SPRINT"
	main.walk_btn_sprint.focus_mode = Control.FOCUS_NONE
	main.walk_btn_sprint.custom_minimum_size = Vector2(122, 48)
	main.walk_btn_sprint.add_theme_font_size_override("font_size", 14)
	main._style_button(main.walk_btn_sprint, neutral, neutral_h, 10, 10, 6)
	main.walk_btn_sprint.pressed.connect(func():
		main.walk_sprint = not main.walk_sprint
		main._style_button(main.walk_btn_sprint, accent if main.walk_sprint else neutral, accent_h if main.walk_sprint else neutral_h, 10, 10, 6)
	)
	main.walk_right_pad.add_child(main.walk_btn_sprint)

	main.walk_btn_view = Button.new()
	main.walk_btn_view.name = "WalkViewBtn"
	main.walk_btn_view.focus_mode = Control.FOCUS_NONE
	main.walk_btn_view.custom_minimum_size = Vector2(122, 48)
	main.walk_btn_view.add_theme_font_size_override("font_size", 13)
	main._style_button(main.walk_btn_view, neutral, neutral_h, 10, 8, 6)
	main.walk_btn_view.pressed.connect(func(): main.on_foot.toggle_view())
	main.walk_right_pad.add_child(main.walk_btn_view)
	main.walk_right_pad.move_child(main.walk_btn_view, 0)

	main.walk_btn_jump = _make_hold_pad("JUMP", Vector2(122, 92), 16)
	main.walk_right_pad.add_child(main.walk_btn_jump)

	main.walk_btn_enter = Button.new()
	main.walk_btn_enter.name = "WalkEnterCarBtn"
	main.walk_btn_enter.text = "ENTER CAR (F)"
	main.walk_btn_enter.focus_mode = Control.FOCUS_NONE
	main.walk_btn_enter.custom_minimum_size = Vector2(180, 48)
	main.walk_btn_enter.add_theme_font_size_override("font_size", 14)
	main.walk_btn_enter.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	main.walk_btn_enter.offset_left = -96.0; main.walk_btn_enter.offset_right = 96.0
	main.walk_btn_enter.offset_top = -66.0; main.walk_btn_enter.offset_bottom = -18.0
	main._style_button(main.walk_btn_enter, accent, accent_h, 10, 14, 8)
	main.walk_btn_enter.pressed.connect(func(): main.exit_walk_mode())
	main.walk_overlay.add_child(main.walk_btn_enter)

# ----------------------------------------------------------------------------
# Free Camera + Precision Vehicle Lift / Place (RoR Backspace-style)
# ----------------------------------------------------------------------------
func _make_hold_pad(label_txt: String, min_sz: Vector2, font_sz: int = 13) -> PanelContainer:
	var pc := PanelContainer.new()
	pc.custom_minimum_size = min_sz
	pc.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main._style_pad(pc, 18)
	var lbl := Label.new()
	lbl.text = label_txt
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lbl.add_theme_font_size_override("font_size", font_sz)
	lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	pc.add_child(lbl)
	return pc

func _ensure_vehicle_refuel_ui() -> void:
	if main._veh_refuel_box != null or main.vehicle_panel == null:
		return
	var vb := main.vehicle_panel.get_node_or_null("VBox") as VBoxContainer
	if vb == null:
		return
	var sep := HSeparator.new()
	vb.add_child(sep)
	main._veh_refuel_box = VBoxContainer.new()
	main._veh_refuel_box.name = "RefuelBox"
	main._veh_refuel_box.add_theme_constant_override("separation", 6)
	vb.add_child(main._veh_refuel_box)

	main._veh_fuel_lbl = Label.new()
	main._veh_fuel_lbl.text = "FUEL: 100%"
	main._veh_fuel_lbl.add_theme_font_size_override("font_size", 12)
	main._veh_fuel_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	main._veh_refuel_box.add_child(main._veh_fuel_lbl)

	# Block & Air temperature readout + 1-tap Cold Soak button for instant frost cold-start testing
	var t_hb := HBoxContainer.new()
	t_hb.add_theme_constant_override("separation", 6)
	main._veh_refuel_box.add_child(t_hb)
	main._veh_temp_lbl = Label.new()
	main._veh_temp_lbl.text = "BLOCK: 82°C  •  AIR: +22°C"
	main._veh_temp_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	main._veh_temp_lbl.add_theme_font_size_override("font_size", 11)
	main._veh_temp_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	t_hb.add_child(main._veh_temp_lbl)
	main._veh_cool_btn = Button.new()
	main._veh_cool_btn.name = "BtnCoolEngine"
	main._veh_cool_btn.text = Loc.t("COOL ENGINE", "ОСТУДИТЬ")
	main._veh_cool_btn.custom_minimum_size = Vector2(96, 30)
	main._veh_cool_btn.add_theme_font_size_override("font_size", 11)
	RixofUI.style_button(main._veh_cool_btn, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 10, 8, 3)
	main._veh_cool_btn.pressed.connect(func():
		if main.sim_node != null and main.sim_node.has_method("cool_engine_to_ambient"):
			main.sim_node.cool_engine_to_ambient()
			main.vehicle_audio.stop_engine_audio()
			var amb := roundi(main.sim_node.get_ambient_temp_c())
			main._show_hud_toast(Loc.t("ENGINE COOLED TO %+d°C" % amb, "ДВИГАТЕЛЬ ОСТУЖЕН ДО %+d°C" % amb), 2.2)
			main._refresh_vehicle_panel()
	)
	t_hb.add_child(main._veh_cool_btn)

	# Emergency air-intake shutoff (visible only during Diesel Runaway — realistic way to smother runaway on AUTO!)
	main._veh_choke_btn = Button.new()
	main._veh_choke_btn.name = "BtnShutOffIntake"
	main._veh_choke_btn.text = Loc.t("CUT AIR INTAKE (STOP RUNAWAY)", "ПЕРЕКРЫТЬ ВПУСК (СТОП РАЗНОС)")
	main._veh_choke_btn.custom_minimum_size = Vector2(0, 34)
	main._veh_choke_btn.add_theme_font_size_override("font_size", 11)
	main._veh_choke_btn.visible = false
	RixofUI.style_button(main._veh_choke_btn, RixofUI.COL_RED, RixofUI.COL_RED_HOVER, 10, 8, 4, true)
	main._veh_choke_btn.pressed.connect(func():
		if main.sim_node != null and main.sim_node.has_method("shut_off_air_intake"):
			if main.sim_node.shut_off_air_intake():
				main._show_hud_toast(Loc.t("AIR INTAKE BLOCKED — RUNAWAY STOPPED", "ВПУСК ПЕРЕКРЫТ — РАЗНОС ОСТАНОВЛЕН"), 3.0)
				main._refresh_vehicle_panel()
	)
	main._veh_refuel_box.add_child(main._veh_choke_btn)

	main._veh_fuel_bar = ProgressBar.new()
	main._veh_fuel_bar.custom_minimum_size = Vector2(0, 10)
	main._veh_fuel_bar.min_value = 0.0
	main._veh_fuel_bar.max_value = 100.0
	main._veh_fuel_bar.value = 100.0
	main._veh_fuel_bar.show_percentage = false
	main._veh_fuel_bar.add_theme_stylebox_override("background", RixofUI.box(RixofUI.asphalt(0.96), 5, 0, 0, 0, 0))
	main._veh_fuel_bar.add_theme_stylebox_override("fill", RixofUI.box(RixofUI.COL_ACCENT, 5, 0, 0, 0, 0))
	main._veh_refuel_box.add_child(main._veh_fuel_bar)

	var r_hb := HBoxContainer.new()
	r_hb.add_theme_constant_override("separation", 6)
	main._veh_refuel_box.add_child(r_hb)
	for pair in [[0.25, "+25%"], [0.50, "+50%"], [1.00, "100%"]]:
		var amt: float = float(pair[0])
		var lbl: String = str(pair[1])
		var b := Button.new()
		b.name = "BtnRefuel_" + lbl.replace("%", "").replace("+", "")
		b.text = lbl
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.custom_minimum_size = Vector2(0, 34)
		b.add_theme_font_size_override("font_size", 12)
		if amt >= 0.99:
			RixofUI.style_accent_button(b, 12, 8, 4)
		else:
			RixofUI.style_button(b, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 8, 4)
		b.pressed.connect(func():
			main._refuel_active_vehicle(amt)
		)
		r_hb.add_child(b)

func _ensure_tyres_panel() -> void:
	if main.tyres_panel != null or main.hud_root == null:
		return
	main.tyres_panel = PanelContainer.new()
	main.tyres_panel.name = "TyresPanel"
	main.tyres_panel.visible = false
	main.tyres_panel.anchor_left = 1.0
	main.tyres_panel.anchor_right = 1.0
	main.tyres_panel.anchor_top = 0.0
	main.tyres_panel.anchor_bottom = 0.0
	main.tyres_panel.offset_left = -316.0
	main.tyres_panel.offset_right = -14.0
	main.tyres_panel.offset_top = 66.0
	main.tyres_panel.offset_bottom = 350.0
	main._style_panel(main.tyres_panel, Color(0.07, 0.09, 0.13, 0.94), Color(0.24, 0.30, 0.38, 0.72), 12, 12, 10, 1)
	main.hud_root.add_child(main.tyres_panel)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 8)
	main.tyres_panel.add_child(vb)

	var hdr_hb := HBoxContainer.new()
	vb.add_child(hdr_hb)
	main.tyres_psi_lbl = Label.new()
	main.tyres_psi_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	main.tyres_psi_lbl.text = "TYRES  •  34 PSI"
	main.tyres_psi_lbl.add_theme_font_size_override("font_size", 14)
	main.tyres_psi_lbl.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0))
	hdr_hb.add_child(main.tyres_psi_lbl)

	var btn_x := Button.new()
	btn_x.text = "X"
	btn_x.custom_minimum_size = Vector2(32, 28)
	main._style_button(btn_x, Color(0.16, 0.19, 0.25, 0.95), Color(0.23, 0.28, 0.36, 1.0), 6, 4, 2)
	btn_x.pressed.connect(func(): main.tyres_panel.visible = false)
	hdr_hb.add_child(btn_x)

	main.tyres_psi_slider = HSlider.new()
	main.tyres_psi_slider.min_value = 10.0
	main.tyres_psi_slider.max_value = 100.0
	main.tyres_psi_slider.step = 1.0
	main.tyres_psi_slider.value = 34.0
	main.tyres_psi_slider.value_changed.connect(func(v: float):
		main.sim_node.set_tyre_pressure(v)
		_refresh_tyres_panel()
	)
	vb.add_child(main.tyres_psi_slider)

	var p_hb := HBoxContainer.new()
	p_hb.add_theme_constant_override("separation", 6)
	vb.add_child(p_hb)
	for pr in [[18.0, "18 PSI"], [34.0, "34 PSI"], [55.0, "55 PSI"], [80.0, "80 PSI"]]:
		var pv: float = float(pr[0])
		var pb := Button.new()
		pb.text = str(pr[1])
		pb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		pb.custom_minimum_size = Vector2(0, 28)
		pb.add_theme_font_size_override("font_size", 11)
		main._style_button(pb, Color(0.16, 0.19, 0.25, 0.95), Color(0.23, 0.28, 0.36, 1.0), 6, 4, 2)
		pb.pressed.connect(func():
			main.sim_node.set_tyre_pressure(pv)
			_refresh_tyres_panel()
		)
		p_hb.add_child(pb)

	main.tyres_scroll = ScrollContainer.new()
	main.tyres_scroll.name = "TyresScroll"
	main.tyres_scroll.custom_minimum_size = Vector2(0, 128)
	main.tyres_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	main.tyres_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	vb.add_child(main.tyres_scroll)

	main.tyres_wheels_box = VBoxContainer.new()
	main.tyres_wheels_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	main.tyres_wheels_box.mouse_filter = Control.MOUSE_FILTER_PASS
	main.tyres_wheels_box.add_theme_constant_override("separation", 5)
	main.tyres_scroll.add_child(main.tyres_wheels_box)

	var btn_rep := Button.new()
	btn_rep.name = "BtnRepairTyres"
	btn_rep.text = "ПОЧИНИТЬ ШИНЫ" if main.language_code == "ru" else "REPAIR ALL TYRES"
	btn_rep.custom_minimum_size = Vector2(0, 36)
	btn_rep.add_theme_font_size_override("font_size", 12)
	main._style_button(btn_rep, Color(0.92, 0.40, 0.12, 0.96), Color(1.0, 0.49, 0.19, 1.0), 7, 8, 4)
	btn_rep.pressed.connect(func():
		main.sim_node.repair_tyres()
		main._show_hud_toast("ШИНЫ ВОССТАНОВЛЕНЫ" if main.language_code == "ru" else "TYRES REPAIRED", 1.8)
		_refresh_tyres_panel()
	)
	vb.add_child(btn_rep)

func _refresh_tyres_panel() -> void:
	_ensure_tyres_panel()
	if main.tyres_panel == null or main.sim_node == null:
		return
	var cur_psi: float = main.sim_node.get_tyre_pressure()
	var bar_v := cur_psi * 0.0689476
	main.tyres_psi_lbl.text = ("%s  •  %d PSI (%.1f BAR)" % ["ШИНЫ" if main.language_code == "ru" else "TYRES", int(round(cur_psi)), bar_v])
	if absf(main.tyres_psi_slider.value - cur_psi) > 0.5:
		main.tyres_psi_slider.set_value_no_signal(cur_psi)
	var btn_rep := main.tyres_panel.find_child("BtnRepairTyres", true, false) as Button
	if btn_rep != null:
		btn_rep.text = "ПОЧИНИТЬ ШИНЫ" if main.language_code == "ru" else "REPAIR ALL TYRES"
	var ws: Array = main.sim_node.get_wheel_states()
	# Rebuild row widgets ONLY when wheel count changes (NEVER queue_free buttons every 8 frames, which kills clicks mid-press!)
	if main._tyre_row_widgets.size() != ws.size():
		main._tyre_row_widgets.clear()
		for c in main.tyres_wheels_box.get_children():
			c.queue_free()
		for idx in range(ws.size()):
			var row_card := PanelContainer.new()
			row_card.mouse_filter = Control.MOUSE_FILTER_PASS
			main._style_panel(row_card, Color(0.11, 0.14, 0.19, 0.90), Color(0.22, 0.27, 0.34, 0.55), 7, 8, 5, 1)
			var row := HBoxContainer.new()
			row.mouse_filter = Control.MOUSE_FILTER_PASS
			row.add_theme_constant_override("separation", 6)
			row_card.add_child(row)
			var l := Label.new()
			l.mouse_filter = Control.MOUSE_FILTER_IGNORE
			l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			l.add_theme_font_size_override("font_size", 11)
			row.add_child(l)
			var pb := Button.new()
			pb.mouse_filter = Control.MOUSE_FILTER_PASS
			pb.custom_minimum_size = Vector2(96, 26)
			pb.add_theme_font_size_override("font_size", 11)
			var cap_slot := idx
			pb.pressed.connect(func():
				if main._ui_scroll_accum > 12.0 or main.sim_node == null:
					return
				var cur_ws: Array = main.sim_node.get_wheel_states()
				if cap_slot < 0 or cap_slot >= cur_ws.size():
					return
				var wdict: Dictionary = cur_ws[cap_slot]
				var wid: int = int(wdict.get("index", cap_slot))
				var is_flat: bool = bool(wdict.get("punctured", false))
				var ok: bool = main.sim_node.shred_wheel(wid) if is_flat else main.sim_node.puncture_wheel(wid)
				if ok:
					main.vehicle_audio.play_tyre_puncture()
					_refresh_tyres_panel()
			)
			row.add_child(pb)
			main.tyres_wheels_box.add_child(row_card)
			main._tyre_row_widgets.append({"card": row_card, "label": l, "btn": pb, "sig": ""})

	for idx in range(ws.size()):
		var w: Dictionary = ws[idx]
		var wi: int = int(w.get("index", idx))
		var wlbl: String = str(w.get("label", "W%d" % (wi + 1)))
		var wpsi: int = int(round(float(w.get("pressure", cur_psi))))
		var wflat: bool = bool(w.get("punctured", false))
		var wshred: bool = bool(w.get("shredded", false))
		var sig := "%s|%d|%d|%d|%s" % [wlbl, wpsi, 1 if wflat else 0, 1 if wshred else 0, main.language_code]
		var wd: Dictionary = main._tyre_row_widgets[idx]
		if str(wd.get("sig", "")) == sig:
			continue
		wd["sig"] = sig
		var l: Label = wd["label"]
		var pb: Button = wd["btn"]
		if wshred:
			l.text = "%s  •  %s" % [wlbl, "ГОЛЫЙ ДИСК" if main.language_code == "ru" else "BARE RIM"]
			l.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
		elif wflat:
			l.text = "%s  •  %s" % [wlbl, "СПУЩЕНО (0 PSI)" if main.language_code == "ru" else "FLAT (0 PSI)"]
			l.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
		else:
			l.text = "%s  •  %d PSI" % [wlbl, wpsi]
			l.add_theme_color_override("font_color", Color(0.88, 0.92, 0.98))
		pb.disabled = wshred
		if wshred:
			pb.text = "РАЗОРВАНО" if main.language_code == "ru" else "BLOWN"
			main._style_button(pb, Color(0.12, 0.14, 0.18, 0.80), Color(0.12, 0.14, 0.18, 0.80), 6, 6, 2)
		elif wflat:
			pb.text = "СОРВАТЬ" if main.language_code == "ru" else "SHRED"
			main._style_button(pb, Color(0.26, 0.18, 0.14, 0.95), Color(0.36, 0.24, 0.16, 1.0), 6, 6, 2)
		else:
			pb.text = "ПРОКОЛОТЬ" if main.language_code == "ru" else "PUNCTURE"
			main._style_button(pb, Color(0.16, 0.19, 0.25, 0.95), Color(0.23, 0.28, 0.36, 1.0), 6, 6, 2)

## Whose crew the DUMMIES panel shows: the vehicle picked in it, otherwise the one the player drives.
func dummy_car() -> int:
	var active: int = main.sim_node.get_active_vehicle_index()
	if _crew_car != 0:
		for i: int in main.vehicle_ai.own_cars():
			if main.vehicle_ai.uid(i) == _crew_car:
				return i
	return active


## One button per vehicle of the player, as in the panel of the AI.
func _add_car_row(ai: int) -> void:
	var cars: PackedInt32Array = main.vehicle_ai.own_cars()
	for ch in main._dummy_car_box.get_children():
		main._dummy_car_box.remove_child(ch)
		ch.queue_free()
	main._dummy_car_box.visible = cars.size() > 1
	if cars.size() < 2:
		return
	var active: int = main.sim_node.get_active_vehicle_index()
	for i in cars:
		var b := Button.new()
		b.name = "Car%d" % i
		b.custom_minimum_size = Vector2(0, 34)
		b.clip_text = true
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.add_theme_font_size_override("font_size", 12)
		b.text = preload("res://scripts/main/AiPanel.gd").car_name(main, i) + (Loc.t("  (you)", "  (вы)") if i == active else "")
		if i == ai:
			RixofUI.style_accent_button(b, 7, 8, 4)
		else:
			main._style_button(b, Color(0.16, 0.19, 0.25, 0.95), Color(0.24, 0.30, 0.38, 1.0), 7, 8, 4)
		var id: int = main.vehicle_ai.uid(i)
		b.pressed.connect(func() -> void:
			_crew_car = id
			main.skin_picker.hide()
			_refresh_dummies_panel())
		main._dummy_car_box.add_child(b)


## The player took another vehicle: the panel goes along.
func follow_active_car() -> void:
	_crew_car = 0
	if main.skin_picker != null:
		main.skin_picker.hide()


func _ensure_dummies_panel() -> void:
	if main.dummies_panel != null or main.hud_root == null:
		return
	main.dummies_panel = PanelContainer.new()
	main.dummies_panel.name = "DummiesPanel"
	main.dummies_panel.visible = false
	main.dummies_panel.anchor_left = 1.0
	main.dummies_panel.anchor_right = 1.0
	main.dummies_panel.anchor_top = 0.0
	main.dummies_panel.anchor_bottom = 0.0
	main.dummies_panel.offset_left = -438.0
	main.dummies_panel.offset_right = -14.0
	main.dummies_panel.offset_top = 66.0
	main.dummies_panel.offset_bottom = 532.0
	main._style_panel(main.dummies_panel, Color(0.07, 0.09, 0.13, 0.94), Color(0.24, 0.30, 0.38, 0.72), 12, 12, 10, 1)
	main.hud_root.add_child(main.dummies_panel)
	main.skin_picker = SKIN_PICKER.new()
	main.skin_picker.setup(main)
	main.skin_picker.chosen.connect(_on_skin_chosen)
	main.skin_picker.chosen_for_all.connect(func(id: String) -> void: _dress_everybody(func(_slot: int) -> String: return id))
	main.skin_picker.shuffled.connect(_shuffle_skins)
	main.skin_picker.dressed.connect(_on_gear_chosen)
	main.skin_picker.dressed_all.connect(func(gear: Array) -> void:
		for slot_i: int in _everybody(dummy_car()):
			main.occupants.set_gear(dummy_car(), slot_i, gear)
		_show_looks())
	main.hud_root.add_child(main.skin_picker)
	main.dummies_panel.visibility_changed.connect(func() -> void:
		if not main.dummies_panel.visible: main.skin_picker.hide())

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 7)
	main.dummies_panel.add_child(vb)

	var hdr := HBoxContainer.new()
	var ttl := Label.new()
	ttl.name = "LblTitle"
	ttl.text = "МАНЕКЕНЫ" if main.language_code == "ru" else "CRASH DUMMIES"
	ttl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ttl.add_theme_font_size_override("font_size", 14)
	ttl.add_theme_color_override("font_color", Color(0.96, 0.78, 0.18))
	hdr.add_child(ttl)
	var btn_x := Button.new()
	btn_x.text = "X"
	btn_x.custom_minimum_size = Vector2(30, 28)
	main._style_button(btn_x, Color(0.16, 0.19, 0.25, 0.95), Color(0.26, 0.31, 0.40, 1.0), 6, 4, 2)
	btn_x.pressed.connect(func(): main.dummies_panel.visible = false)
	hdr.add_child(btn_x)
	vb.add_child(hdr)

	main._dummy_info_lbl = Label.new()
	main._dummy_info_lbl.add_theme_font_size_override("font_size", 11)
	main._dummy_info_lbl.add_theme_color_override("font_color", Color(0.68, 0.75, 0.84))
	vb.add_child(main._dummy_info_lbl)
	main._dummy_car_box = VBoxContainer.new()
	main._dummy_car_box.name = "DummyCars"
	main._dummy_car_box.add_theme_constant_override("separation", 4)
	vb.add_child(main._dummy_car_box)

	# Seat belts of everybody in the car chosen above; each person has a switch in the own row
	main._dummy_mode_btn = Button.new()
	main._dummy_mode_btn.name = "BtnCrashMode"
	main._dummy_mode_btn.custom_minimum_size = Vector2(0, 34)
	main._dummy_mode_btn.add_theme_font_size_override("font_size", 12)
	main._dummy_mode_btn.pressed.connect(func(): main._toggle_vehicle_dummy_stay_in_cabin())
	vb.add_child(main._dummy_mode_btn)

	# Dummy Head-Cam row
	var cam_row := HBoxContainer.new()
	cam_row.add_theme_constant_override("separation", 6)
	main._dummy_cam_btn = Button.new()
	main._dummy_cam_btn.name = "BtnDummyCam"
	main._dummy_cam_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	main._dummy_cam_btn.custom_minimum_size = Vector2(0, 34)
	main._dummy_cam_btn.add_theme_font_size_override("font_size", 12)
	main._dummy_cam_btn.pressed.connect(func():
		if main.camera_mode == Main.View.DUMMY:
			main.camera_mode = Main.View.ORBIT
			main._update_all_dummy_visuals()
			main._refresh_settings_labels()
			_refresh_dummies_panel()
		else:
			main._enter_dummy_camera()
	)
	cam_row.add_child(main._dummy_cam_btn)

	main._dummy_next_btn = Button.new()
	main._dummy_next_btn.name = "BtnDummyNext"
	main._dummy_next_btn.custom_minimum_size = Vector2(68, 34)
	main._dummy_next_btn.add_theme_font_size_override("font_size", 11)
	main._style_button(main._dummy_next_btn, Color(0.16, 0.19, 0.25, 0.95), Color(0.24, 0.30, 0.38, 1.0), 7, 6, 4)
	main._dummy_next_btn.pressed.connect(func(): main._cycle_dummy_camera_target())
	cam_row.add_child(main._dummy_next_btn)
	vb.add_child(cam_row)

	# Scrollable seat buttons + manual position sliders
	var sc := ScrollContainer.new()
	sc.name = "DummiesScroll"
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	vb.add_child(sc)

	var inner := VBoxContainer.new()
	inner.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	inner.add_theme_constant_override("separation", 6)
	sc.add_child(inner)

	main._dummy_seat_box = VBoxContainer.new()
	main._dummy_seat_box.add_theme_constant_override("separation", 5)
	inner.add_child(main._dummy_seat_box)

	# Manual 3-axis seat offset sliders (for any custom mod, crane, pickup bed, roof!)
	main._dummy_off_lbl = Label.new()
	main._dummy_off_lbl.add_theme_font_size_override("font_size", 11)
	main._dummy_off_lbl.add_theme_color_override("font_color", Color(0.76, 0.82, 0.90))
	inner.add_child(main._dummy_off_lbl)

	var make_off_row := func(lbl_txt: String, min_v: float, max_v: float) -> HSlider:
		var r := HBoxContainer.new()
		r.add_theme_constant_override("separation", 6)
		var l := Label.new()
		l.text = lbl_txt
		l.custom_minimum_size = Vector2(54, 0)
		l.add_theme_font_size_override("font_size", 11)
		l.add_theme_color_override("font_color", Color(0.78, 0.84, 0.92))
		r.add_child(l)
		var sl := HSlider.new()
		sl.min_value = min_v
		sl.max_value = max_v
		sl.step = 0.04
		sl.value = 0.0
		sl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		sl.value_changed.connect(func(_v: float): main._apply_selected_dummy_offset_from_sliders())
		sl.drag_ended.connect(func(_changed: bool): main.occupants.remember(dummy_car()))
		r.add_child(sl)
		inner.add_child(r)
		return sl

	main._dummy_sl_z = make_off_row.call("Z (Впер)", -1.6, 1.6)
	main._dummy_sl_x = make_off_row.call("X (Бок)", -1.4, 1.4)
	main._dummy_sl_y = make_off_row.call("Y (Выс)", -0.8, 1.6)

	var act_row := HBoxContainer.new()
	act_row.add_theme_constant_override("separation", 6)
	var btn_reseat := Button.new()
	btn_reseat.name = "BtnReseatDummies"
	btn_reseat.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_reseat.custom_minimum_size = Vector2(0, 32)
	btn_reseat.add_theme_font_size_override("font_size", 11)
	main._style_button(btn_reseat, Color(0.16, 0.22, 0.30, 0.95), Color(0.24, 0.32, 0.44, 1.0), 7, 6, 4)
	btn_reseat.pressed.connect(func():
		if main.sim_node == null: return
		var ai := dummy_car()
		if main._selected_dummy_id >= 0:
			main.sim_node.set_dummy_seat_offset(main._selected_dummy_id, Vector3.ZERO)
		main.sim_node.reset_dummies_for(ai)
		main._update_all_dummy_visuals()
		_refresh_dummies_panel()
	)
	act_row.add_child(btn_reseat)

	var btn_clear := Button.new()
	btn_clear.name = "BtnClearDummies"
	btn_clear.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_clear.custom_minimum_size = Vector2(0, 32)
	btn_clear.add_theme_font_size_override("font_size", 11)
	main._style_button(btn_clear, Color(0.32, 0.14, 0.14, 0.95), Color(0.46, 0.18, 0.18, 1.0), 7, 6, 4)
	btn_clear.pressed.connect(func():
		if main.sim_node == null: return
		var ai := dummy_car()
		main.sim_node.clear_dummies_for(ai)
		main.occupants.dismiss_driver(ai, true)
		main.occupants.remember(ai)
		main._selected_dummy_id = -1
		main._dummy_cam_id = -1
		main._update_all_dummy_visuals()
		_refresh_dummies_panel()
	)
	act_row.add_child(btn_clear)
	vb.add_child(act_row)

func _refresh_dummies_panel() -> void:
	_ensure_dummies_panel()
	if main.dummies_panel == null or main.sim_node == null:
		return
	var is_ru := (main.language_code == "ru")
	var ai := dummy_car()
	var mine: bool = ai == main.sim_node.get_active_vehicle_index()
	var seats: Array = main.sim_node.get_vehicle_seats_for(ai)
	main._dummy_cached_states = main.sim_node.get_dummy_states()
	_add_car_row(ai)
	(main._dummy_cam_btn.get_parent() as Control).visible = mine      # only the people of the player's own vehicle lend their eyes

	var ttl := main.dummies_panel.find_child("LblTitle", true, false) as Label
	if ttl != null:
		ttl.text = "МАНЕКЕНЫ" if is_ru else "CRASH DUMMIES"

	var is_single := (seats.size() == 1 and bool(seats[0].get("is_single_seat", false)))
	var active_for_car: Dictionary = {} # slot -> state dict
	var active_ids_for_car: Array[int] = []
	for st in main._dummy_cached_states:
		if int(st.get("actor_idx", -1)) == ai:
			var sl_i: int = int(st.get("seat_slot", 0))
			active_for_car[sl_i] = st
			active_ids_for_car.append(int(st.get("id", -1)))

	if main._dummy_info_lbl != null:
		if is_single:
			main._dummy_info_lbl.text = ("1 место (спецтехника) • Активно: %d" if is_ru else "1-seat cab (special) • Active: %d") % active_ids_for_car.size()
		else:
			main._dummy_info_lbl.text = ("Мест в салоне: %d • Активно: %d" if is_ru else "Cabin seats: %d • Active: %d") % [seats.size(), active_ids_for_car.size()]

	if main._dummy_mode_btn != null:
		var worn: int = main.occupants.belt_state(ai)
		if worn < 0:      # nobody inside: what the next one will do
			worn = int(main.occupants.belt_on(ai, -1))
		main._dummy_mode_btn.visible = main.occupants.has_belts(ai)
		main._dummy_mode_btn.text = Loc.t(["ALL SEAT BELTS: OFF", "ALL SEAT BELTS: ON", "SEAT BELTS: NOT EVERYBODY"][worn], ["РЕМНИ У ВСЕХ: ОТСТЁГНУТЫ", "РЕМНИ У ВСЕХ: ПРИСТЁГНУТЫ", "РЕМНИ: НЕ У ВСЕХ"][worn])
		if worn == 2:
			RixofUI.style_button(main._dummy_mode_btn, Color(0.36, 0.29, 0.10, 0.96), Color(0.48, 0.38, 0.14, 1.0), 8, 8, 4)
		else:
			_style_belt(main._dummy_mode_btn, worn == 1, 8)

	if main._dummy_cam_btn != null:
		var in_dcam := (main.camera_mode == Main.View.DUMMY)
		main._dummy_cam_btn.text = ("ВЫЙТИ ИЗ КАМ. МАНЕКЕНА" if in_dcam else "КАМЕРА ОТ МАНЕКЕНА") if is_ru else ("EXIT DUMMY CAM" if in_dcam else "DUMMY HEAD CAM")
		if in_dcam:
			main._style_button(main._dummy_cam_btn, Color(0.90, 0.46, 0.12, 0.98), Color(1.0, 0.56, 0.18, 1.0), 8, 8, 4)
		else:
			main._style_button(main._dummy_cam_btn, Color(0.16, 0.24, 0.34, 0.96), Color(0.24, 0.36, 0.48, 1.0), 8, 8, 4)
	if main._dummy_next_btn != null:
		main._dummy_next_btn.text = "СЛЕД." if is_ru else "NEXT"
		main._dummy_next_btn.disabled = (active_ids_for_car.size() < 2)

	for ch in main._dummy_seat_box.get_children():
		main._dummy_seat_box.remove_child(ch)
		ch.queue_free()

	if not seats.any(func(s: Dictionary) -> bool: return int(s.get("slot", 0)) == 0) and not seats.is_empty():
		# The vehicle has no driver (`driver off`, a trailer): the row stays, so one can still be seated by hand.
		if not main.occupants.info(ai).get("found", false):
			_add_seat_row(0, _seat_name({"label": "Driver"}), active_for_car.has(0), ai)
	for s in seats:
		_add_seat_row(int(s.get("slot", 0)), _seat_name(s), active_for_car.has(int(s.get("slot", 0))), ai)
	for slot_i: int in active_for_car:      # places set by hand
		if not seats.any(func(s: Dictionary) -> bool: return int(s.get("slot", 0)) == slot_i):
			_add_seat_row(slot_i, _seat_name({"label": "Custom"}), true, ai)

	# Always allow spawning a custom/manual dummy (for roof/hood/bed or any weird mod!)
	var btn_cust := Button.new()
	btn_cust.name = "BtnSeatByHand"
	btn_cust.custom_minimum_size = Vector2(0, 36)
	btn_cust.add_theme_font_size_override("font_size", 11)
	btn_cust.text = "+ Посадить вручную (крыша / мод)" if is_ru else "+ Spawn Custom Dummy (Roof / Mod)"
	main._style_button(btn_cust, Color(0.12, 0.18, 0.24, 0.92), Color(0.18, 0.26, 0.34, 1.0), 7, 8, 4)
	btn_cust.pressed.connect(func():
		if main.sim_node == null: return
		var cur_ai := dummy_car()
		var free_slot: int = main.occupants.CUSTOM_SLOT
		for st in main.sim_node.get_dummy_states():
			if int(st.actor_idx) == cur_ai: free_slot = maxi(free_slot, int(st.seat_slot) + 1)
		_seat_person(cur_ai, free_slot)
	)
	main._dummy_seat_box.add_child(btn_cust)

	# Sync manual offset sliders to selected dummy
	if main._selected_dummy_id < 0 or main._get_dummy_state_by_id(main._selected_dummy_id).is_empty() or int(main._get_dummy_state_by_id(main._selected_dummy_id).get("actor_idx", -1)) != ai:
		main._selected_dummy_id = active_ids_for_car[0] if not active_ids_for_car.is_empty() else -1
	var sel_st := main._get_dummy_state_by_id(main._selected_dummy_id)
	var has_sel := not sel_st.is_empty()
	main._dummy_ui_syncing = true
	var off: Vector3 = sel_st.get("manual_offset", Vector3.ZERO) if has_sel else Vector3.ZERO
	if main._dummy_sl_x != null: main._dummy_sl_x.editable = has_sel; main._dummy_sl_x.value = off.x
	if main._dummy_sl_y != null: main._dummy_sl_y.editable = has_sel; main._dummy_sl_y.value = off.y
	if main._dummy_sl_z != null: main._dummy_sl_z.editable = has_sel; main._dummy_sl_z.value = off.z
	main._dummy_ui_syncing = false
	if main._dummy_off_lbl != null:
		if has_sel:
			main._dummy_off_lbl.text = ("ПОЗИЦИЯ: X %.2f  Y %.2f  Z %.2f" if is_ru else "OFFSET: X %.2f  Y %.2f  Z %.2f") % [off.x, off.y, off.z]
		else:
			main._dummy_off_lbl.text = "Добавьте манекена для подгонки позиции" if is_ru else "Spawn a dummy to adjust seat position"

	var btn_rs := main.dummies_panel.find_child("BtnReseatDummies", true, false) as Button
	if btn_rs != null: btn_rs.text = "ПОСАДИТЬ / СБРОС" if is_ru else "RE-SEAT / RESET"
	var btn_cl := main.dummies_panel.find_child("BtnClearDummies", true, false) as Button
	if btn_cl != null: btn_cl.text = "УБРАТЬ ВСЕХ" if is_ru else "CLEAR ALL"

func _seat_name(seat: Dictionary) -> String:
	var known := {
		"Driver": "Водитель", "driver": "Водитель",
		"Passenger": "Пассажир", "passenger": "Пассажир",
		"Rear Left": "Задний левый", "Rear Right": "Задний правый", "rear_left": "Задний левый", "rear_right": "Задний правый",
		"rear_middle": "Задний средний", "front": "Передний пассажир", "rear": "Задний пассажир", "Custom": "Своё место",
	}
	var label := str(seat.get("label", "Driver"))
	if main.language_code == "ru":
		return known.get(label, label)
	return {"front": "Front passenger", "rear": "Rear passenger"}.get(label, label.capitalize()) if known.has(label) else label

## One seat: seat or remove the person, the belt, the eyes, the gear and the skin.
func _add_seat_row(slot_i: int, seat_name: String, present: bool, ai: int) -> void:
	var is_ru := (main.language_code == "ru")
	var row := HBoxContainer.new()
	row.name = "Seat_%d" % slot_i
	row.add_theme_constant_override("separation", 5)
	main._dummy_seat_box.add_child(row)

	var b := Button.new()
	b.name = "BtnSeat"
	b.custom_minimum_size = Vector2(0, 44)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.clip_text = true
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.add_theme_font_size_override("font_size", 12)
	b.text = ("✓ " if present else "+ ") + seat_name
	b.tooltip_text = (("Убрать" if is_ru else "Remove") if present else ("Посадить" if is_ru else "Seat")) + ": " + seat_name
	main._style_button(b, Color(0.28, 0.24, 0.10, 0.96) if present else Color(0.13, 0.16, 0.21, 0.94), Color.WHITE, 7, 8, 4)
	if present:
		b.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
	b.pressed.connect(func() -> void:
		var cur := dummy_car()
		var id := _person_at(cur, slot_i)
		if id < 0:
			_seat_person(cur, slot_i)
			return
		main.sim_node.remove_dummy(id)
		if slot_i == 0:
			main.occupants.dismiss_driver(cur, true)
		main.occupants.remember(cur)
		if main._selected_dummy_id == id:
			main._selected_dummy_id = -1
		main._update_all_dummy_visuals()
		_refresh_dummies_panel())
	row.add_child(b)

	if present and _has_belt(ai, slot_i):
		var on: bool = main.occupants.belt_on(ai, slot_i)
		var bb := Button.new()
		bb.name = "BtnBelt"
		bb.custom_minimum_size = Vector2(44, 44)
		bb.tooltip_text = seat_name + ": " + (Loc.t("belt on", "ремень пристёгнут") if on else Loc.t("belt off", "ремень отстёгнут"))
		preload("res://scripts/RixofGlyph.gd").attach(bb, "belt" if on else "belt_off", RixofUI.COL_TEXT, 10)
		_style_belt(bb, on, 4)
		bb.pressed.connect(func() -> void: main._toggle_belt_of(dummy_car(), slot_i, seat_name))
		row.add_child(bb)

	if present and ai == main.sim_node.get_active_vehicle_index():
		var id_here := _person_at(ai, slot_i)
		var eyes: Dictionary = main.cameras.eyes_of(id_here)
		var watching: bool = main.cameras.is_current(eyes)
		var cb := Button.new()
		cb.name = "BtnEyes"
		cb.custom_minimum_size = Vector2(44, 44)
		cb.tooltip_text = Loc.t("Look with the eyes of this person", "Смотреть глазами этого человека")
		preload("res://scripts/RixofGlyph.gd").attach(cb, "camera", RixofUI.COL_TEXT, 10)
		if watching:
			RixofUI.style_accent_button(cb, 7, 4, 2)
		else:
			RixofUI.style_button(cb, Color(0.16, 0.19, 0.25, 0.95), Color(0.24, 0.30, 0.38, 1.0), 7, 4, 2)
		cb.pressed.connect(func() -> void:
			main.cameras.select({"mode": Main.View.ORBIT} if watching else eyes))
		row.add_child(cb)

	var id: String = main.occupants.skin(main.occupants.skin_of(ai, slot_i)).id
	if present:
		var worn: Array = main.occupants.gear_of(ai, slot_i)
		var gb := Button.new()
		gb.name = "BtnGear"
		gb.custom_minimum_size = Vector2(44, 44)
		gb.tooltip_text = seat_name + ": " + (Loc.t("no gear", "без снаряжения") if worn.is_empty() else ", ".join(PEOPLE_GEAR.things(worn).map(PEOPLE_GEAR.title)))
		preload("res://scripts/RixofGlyph.gd").attach(gb, "helmet", RixofUI.COL_TEXT, 10)
		if worn.is_empty():
			RixofUI.style_button(gb, Color(0.16, 0.19, 0.25, 0.95), Color(0.24, 0.30, 0.38, 1.0), 7, 4, 2)
		else:
			_style_belt(gb, true, 4)
		gb.pressed.connect(func() -> void: _open_looks(slot_i, seat_name, "gear"))
		row.add_child(gb)

	var sb := Button.new()
	sb.name = "BtnSkin"
	sb.custom_minimum_size = Vector2(150 if not present else 48, 44)      # there is no room for the name beside a person
	sb.tooltip_text = Loc.t("Skin: ", "Скин: ") + main.occupants.skin_name(id)
	sb.clip_text = true
	sb.alignment = HORIZONTAL_ALIGNMENT_LEFT
	sb.expand_icon = true
	sb.icon = main.occupants.preview(id)
	sb.add_theme_constant_override("icon_max_width", 38)
	sb.add_theme_font_size_override("font_size", 12)
	sb.text = main.occupants.skin_name(id) if not present else ""
	main._style_button(sb, Color(0.16, 0.19, 0.25, 0.95), Color(0.24, 0.30, 0.38, 1.0), 7, 4, 2)
	sb.pressed.connect(func() -> void: _open_looks(slot_i, seat_name, "skin"))
	row.add_child(sb)

func _open_looks(slot_i: int, seat_name: String, page: String) -> void:
	var ai := dummy_car()
	main._selected_dummy_id = _person_at(ai, slot_i)
	main.skin_picker.open(slot_i, seat_name, main.occupants.skin_of(ai, slot_i), main.occupants.gear_of(ai, slot_i), page)

## From the ring menu and the settings straight to the gear: of the driver, or of whoever is in the car when there is none.
func open_gear() -> void:
	_refresh_dummies_panel()
	if main.dummies_panel == null:
		return
	main.dummies_panel.visible = true
	var ai := dummy_car()
	var seats: Array = main.sim_node.get_vehicle_seats_for(ai)
	var slot_i := 0
	if _person_at(ai, 0) < 0 and not (main.is_walking and ai == main.sim_node.get_active_vehicle_index()):
		var inside: Array = main._dummy_cached_states.filter(func(st: Dictionary) -> bool: return int(st.get("actor_idx", -1)) == ai)
		if not inside.is_empty():
			slot_i = int(inside[0].seat_slot)
	var seat := {"label": "Driver" if slot_i == 0 else "Custom"}
	for s: Dictionary in seats:
		if int(s.get("slot", 0)) == slot_i:
			seat = s
	_open_looks(slot_i, _seat_name(seat), "gear")

## Green on, red off, for the switch of everybody and of each person.
func _style_belt(b: Button, on: bool, side: int) -> void:
	if on:
		RixofUI.style_button(b, Color(0.14, 0.34, 0.22, 0.96), Color(0.18, 0.44, 0.28, 1.0), 8, side, 4)
	else:
		RixofUI.style_button(b, Color(0.42, 0.20, 0.12, 0.96), Color(0.56, 0.26, 0.14, 1.0), 8, side, 4)

## Only in a cabin: not on a motorcycle, a roof or a load bed.
func _has_belt(ai: int, slot_i: int) -> bool:
	return main.occupants.has_belts(ai) and main._dummy_cached_states.any(func(st: Dictionary) -> bool:
		return int(st.get("actor_idx", -1)) == ai and int(st.get("seat_slot", -1)) == slot_i and st.get("has_cabin", false))

func _person_at(ai: int, slot_i: int) -> int:
	for st in main.sim_node.get_dummy_states():
		if int(st.get("actor_idx", -1)) == ai and int(st.get("seat_slot", -1)) == slot_i:
			return int(st.get("id", -1))
	return -1

func _seat_person(ai: int, slot_i: int) -> void:
	if slot_i == 0:
		main.occupants.dismiss_driver(ai, false)
		main.occupants.crew(ai)["sits"] = true
	var new_id: int = main.sim_node.spawn_dummy(ai, slot_i, main.occupants.belt_on(ai, slot_i))
	if new_id >= 0:
		main._selected_dummy_id = new_id
		if slot_i == 0:
			main.occupants.note_manual_driver(new_id)
		main.occupants.remember(ai)
	main._update_all_dummy_visuals()
	_refresh_dummies_panel()

func _on_skin_chosen(slot_i: int, id: String) -> void:
	main.occupants.set_skin(dummy_car(), slot_i, id)
	_show_choice(slot_i)

func _on_gear_chosen(slot_i: int, gear: Array) -> void:
	main.occupants.set_gear(dummy_car(), slot_i, gear)
	_show_choice(slot_i)

## An empty seat gets its person at once: the choice has to be visible in the car.
func _show_choice(slot_i: int) -> void:
	var ai := dummy_car()
	if _person_at(ai, slot_i) < 0 and not (slot_i == 0 and main.is_walking and ai == main.sim_node.get_active_vehicle_index()):      # on foot he is dressed where he stands
		_seat_person(ai, slot_i)
	else:
		main._update_all_dummy_visuals()
		_refresh_dummies_panel()

## Every seat of the car and every place set by hand.
func _everybody(ai: int) -> Array:
	var slots := {}
	for s in main.sim_node.get_vehicle_seats_for(ai):
		slots[int(s.get("slot", 0))] = true
	for st in main.sim_node.get_dummy_states():
		if int(st.get("actor_idx", -1)) == ai:
			slots[int(st.seat_slot)] = true
	return slots.keys()

func _dress_everybody(pick: Callable) -> void:
	var ai := dummy_car()
	for slot_i: int in _everybody(ai):
		main.occupants.set_skin(ai, slot_i, pick.call(slot_i))
	_show_looks()

func _show_looks() -> void:
	var ai := dummy_car()
	main._update_all_dummy_visuals()
	_refresh_dummies_panel()
	if main.skin_picker.visible:
		main.skin_picker.select(main.occupants.skin_of(ai, main.skin_picker.slot))

func _shuffle_skins() -> void:
	var bag: Array = []
	_dress_everybody(func(slot_i: int) -> String:
		var fit: Array = main.occupants.skins_for("driver" if slot_i == 0 else "passenger").map(func(s: Dictionary) -> String: return s.id)
		if fit.is_empty():
			return main.occupants.DUMMY
		if not fit.any(func(id: String) -> bool: return bag.has(id)):      # everybody is different while there is a choice
			bag.append_array(fit)
			bag.shuffle()
		for id: String in bag:
			if fit.has(id):
				bag.erase(id)
				return id
		return fit[0])

func _rebuild_couplers_panel() -> void:
	if main.couplers_list == null:
		return
	for c in main.couplers_list.get_children():
		c.queue_free()
	main.coupler_row_widgets.clear()

	var infos: Array = main.sim_node.get_coupler_infos()
	var tow_info: Dictionary = main.sim_node.get_tow_anchor_infos() if main.sim_node.has_method("get_tow_anchor_infos") else {}
	var has_tow_row: bool = bool(tow_info.get("has_target", false)) or bool(tow_info.get("attached", false))
	if infos.is_empty() and not has_tow_row:
		var empty_lbl := Label.new()
		empty_lbl.text = "No hitches / couplers on current vehicles"
		empty_lbl.add_theme_font_size_override("font_size", 12)
		empty_lbl.add_theme_color_override("font_color", Color(0.62, 0.68, 0.76))
		main.couplers_list.add_child(empty_lbl)
		return

	if has_tow_row:
		var tow_panel := PanelContainer.new()
		tow_panel.mouse_filter = Control.MOUSE_FILTER_PASS
		main._style_panel(tow_panel, Color(0.11, 0.14, 0.19, 0.90), Color(0.22, 0.28, 0.36, 0.65), 8, 9, 7, 1)
		var thb := HBoxContainer.new()
		thb.mouse_filter = Control.MOUSE_FILTER_PASS
		thb.add_theme_constant_override("separation", 8)
		tow_panel.add_child(thb)
		var tvb := VBoxContainer.new()
		tvb.mouse_filter = Control.MOUSE_FILTER_IGNORE
		tvb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tvb.add_theme_constant_override("separation", 2)
		thb.add_child(tvb)
		var is_att: bool = bool(tow_info.get("attached", false))
		var t_dist: float = float(tow_info.get("distance", -1.0))
		var t_name: String = str(tow_info.get("target_name", "Vehicle"))
		var end_a: String = Loc.t("Rear", "Зад") if bool(tow_info.get("active_is_rear", false)) else Loc.t("Front", "Перед")
		var end_b: String = Loc.t("Rear", "Зад") if bool(tow_info.get("target_is_rear", false)) else Loc.t("Front", "Перед")
		var t_title := Label.new()
		t_title.text = Loc.t("Tow Rope", "Буксирный трос") + ("  •  %s <-> %s" % [end_a, end_b])
		t_title.mouse_filter = Control.MOUSE_FILTER_IGNORE
		t_title.add_theme_font_size_override("font_size", 12)
		t_title.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0))
		t_title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		tvb.add_child(t_title)
		var t_sub := Label.new()
		t_sub.mouse_filter = Control.MOUSE_FILTER_IGNORE
		t_sub.add_theme_font_size_override("font_size", 10)
		t_sub.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		if is_att:
			t_sub.text = (Loc.t("ATTACHED  ->  %s (%.1fm)", "ЗАЦЕПЛЕН  ->  %s (%.1f м)")) % [t_name, t_dist]
			t_sub.add_theme_color_override("font_color", Color(0.18, 0.92, 0.46))
		else:
			t_sub.text = (Loc.t("READY (%.1fm)  •  %s", "ГОТОВ (%.1f м)  •  %s")) % [t_dist, t_name]
			t_sub.add_theme_color_override("font_color", Color(0.98, 0.80, 0.24))
		tvb.add_child(t_sub)
		var t_btn := Button.new()
		t_btn.name = "BtnTowRopePanel"
		t_btn.custom_minimum_size = Vector2(86, 30)
		t_btn.mouse_filter = Control.MOUSE_FILTER_PASS
		t_btn.add_theme_font_size_override("font_size", 11)
		t_btn.text = Loc.t("DETACH", "ОТЦЕПИТЬ") if is_att else Loc.t("ATTACH", "ЗАЦЕПИТЬ")
		if is_att:
			main._style_button(t_btn, Color(0.24, 0.30, 0.39, 0.98), Color(0.30, 0.37, 0.47, 1.0), 6, 8, 3)
		else:
			main._style_button(t_btn, Color(0.92, 0.40, 0.12, 0.96), Color(1.0, 0.49, 0.19, 1.0), 6, 8, 3)
		t_btn.pressed.connect(func():
			if main._ui_scroll_accum >= 14.0:
				return
			main._trigger_tow_or_ties()
			_rebuild_couplers_panel()
			main._update_couplers_panel_and_3d_markers(0.0)
		)
		thb.add_child(t_btn)
		main.couplers_list.add_child(tow_panel)

	# Show active vehicle couplers first, followed by other vehicles (so you can chain 2 trailers directly!)
	var ordered: Array = []
	for info in infos:
		if bool(info.get("is_active_actor", false)):
			ordered.append(info)
	for info in infos:
		if not bool(info.get("is_active_actor", false)):
			ordered.append(info)

	for info in ordered:
		var a_idx: int = int(info.get("actor_idx", 0))
		var c_idx: int = int(info.get("coupler_idx", 0))
		var is_act: bool = bool(info.get("is_active_actor", false))
		var lbl_txt: String = str(info.get("label", "Coupler"))
		var veh_name: String = str(info.get("actor_name", "Vehicle"))
		var st: String = str(info.get("state", "open"))

		var row_panel := PanelContainer.new()
		row_panel.mouse_filter = Control.MOUSE_FILTER_PASS
		main._style_panel(row_panel, Color(0.11, 0.14, 0.19, 0.90), Color(0.22, 0.28, 0.36, 0.65), 8, 9, 7, 1)

		var hb := HBoxContainer.new()
		hb.mouse_filter = Control.MOUSE_FILTER_PASS
		hb.add_theme_constant_override("separation", 8)
		row_panel.add_child(hb)

		var vb := VBoxContainer.new()
		vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
		vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		vb.add_theme_constant_override("separation", 2)
		hb.add_child(vb)

		var title_l := Label.new()
		title_l.text = lbl_txt if is_act else ("%s  •  %s" % [lbl_txt, veh_name])
		title_l.mouse_filter = Control.MOUSE_FILTER_IGNORE
		title_l.add_theme_font_size_override("font_size", 12)
		title_l.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0) if is_act else Color(0.80, 0.85, 0.92))
		title_l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		vb.add_child(title_l)

		var sub_l := Label.new()
		sub_l.mouse_filter = Control.MOUSE_FILTER_IGNORE
		sub_l.add_theme_font_size_override("font_size", 10)
		sub_l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		vb.add_child(sub_l)

		var act_btn := Button.new()
		act_btn.custom_minimum_size = Vector2(78, 30)
		act_btn.mouse_filter = Control.MOUSE_FILTER_PASS
		act_btn.add_theme_font_size_override("font_size", 11)
		act_btn.pressed.connect(func():
			if main._ui_scroll_accum >= 14.0:
				return
			main.sim_node.toggle_coupler(a_idx, c_idx)
			_rebuild_couplers_panel()
			main._update_couplers_panel_and_3d_markers(0.0)
			if main.radial_menu.visible:
				main._sync_radial_state()
		)
		hb.add_child(act_btn)

		if bool(info.get("has_landing_legs", false)):
			var legs_btn := Button.new()
			legs_btn.custom_minimum_size = Vector2(72, 30)
			legs_btn.mouse_filter = Control.MOUSE_FILTER_PASS
			legs_btn.add_theme_font_size_override("font_size", 11)
			var ext_now: bool = bool(info.get("legs_extended", false))
			legs_btn.text = ("ОПОРЫ ▲" if ext_now else "ОПОРЫ ▼") if main.language_code == "ru" else ("LEGS UP" if ext_now else "LEGS DN")
			if ext_now:
				main._style_button(legs_btn, Color(0.92, 0.40, 0.12, 0.96), Color(1.0, 0.49, 0.19, 1.0), 6, 6, 3)
			else:
				main._style_button(legs_btn, Color(0.16, 0.19, 0.25, 0.95), Color(0.23, 0.28, 0.36, 1.0), 6, 6, 3)
			legs_btn.pressed.connect(func():
				if main._ui_scroll_accum >= 14.0:
					return
				main.sim_node.toggle_trailer_legs(a_idx)
				_rebuild_couplers_panel()
			)
			hb.add_child(legs_btn)

		main.couplers_list.add_child(row_panel)
		var rec := {"actor_idx": a_idx, "coupler_idx": c_idx, "sub": sub_l, "btn": act_btn, "last_state": ""}
		main._apply_coupler_row_state(rec, info)
		main.coupler_row_widgets.append(rec)

# ----------------------------------------------------------------------------
# Floating RoR Vehicle Commands Panel (doors, hood, trunk, crane booms, etc.)
# ----------------------------------------------------------------------------
func _rebuild_commands_panel() -> void:
	# Removed controls stay alive until the end of the frame. A late release
	# must never send the old key pair to the newly selected vehicle.
	_command_revision += 1
	var revision := _command_revision
	_release_all_mech_holds()
	main.command_bindings.reset()
	_ensure_commands_header()
	for c in main.commands_list.get_children():
		c.queue_free()
	main.command_row_widgets.clear()
	main.mech_widgets.clear()
	main._mech_layout = {}
	main._hook_toggle_btn = null
	main._hook_last_locked = -1
	main._tie_toggle_btn = null
	main._tie_last_count = -1

	# Ties (upstream `ties`): crane slings or cargo tie-downs of the active vehicle AND of the trailers
	# it tows (e.g. a bike trailer behind a car). Any object with ties gets a row with a counter.
	main._tie_rows = []
	if main.sim_node != null and main.sim_node.has_method("get_tie_status_for"):
		var act: int = main.sim_node.get_active_vehicle_index()
		var owners: Array = [act]
		for co in main.sim_node.get_coupled_actors(act):
			if not owners.has(int(co)):
				owners.append(int(co))
		for owner in owners:
			var st: Dictionary = main.sim_node.get_tie_status_for(owner)
			var total := int(st.get("total", 0))
			if total <= 0:
				continue
			var crane := bool(st.get("shared_root", false))
			var tie_panel := PanelContainer.new()
			tie_panel.mouse_filter = Control.MOUSE_FILTER_PASS
			main._style_panel(tie_panel, Color(0.14, 0.17, 0.23, 0.95), Color(0.94, 0.48, 0.14, 0.80), 10, 12, 9, 1)
			var trow := HBoxContainer.new()
			trow.mouse_filter = Control.MOUSE_FILTER_PASS
			trow.add_theme_constant_override("separation", 8)
			tie_panel.add_child(trow)
			var tlbl := Label.new()
			tlbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			tlbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
			tlbl.add_theme_font_size_override("font_size", 15)
			tlbl.add_theme_color_override("font_color", Color(0.98, 0.92, 0.80))
			tlbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			trow.add_child(tlbl)
			var tbtn := Button.new()
			tbtn.custom_minimum_size = Vector2(126, 44)
			tbtn.mouse_filter = Control.MOUSE_FILTER_PASS
			tbtn.add_theme_font_size_override("font_size", 14)
			var ow: int = owner
			var cr: bool = crane
			tbtn.pressed.connect(func():
				if revision == _command_revision and main.commands_panel.is_visible_in_tree() and main._cmd_scroll_accum < 12.0:
					main.toggle_cargo_ties(ow, cr)
			)
			main.command_bindings.register(tbtn, 0, true)
			trow.add_child(tbtn)
			main.commands_list.add_child(tie_panel)
			var row := {"owner": owner, "btn": tbtn, "lbl": tlbl, "crane": crane, "total": total, "trailer": owner != act, "last": -1}
			var tied := int(st.get("tied", 0))
			row["last"] = tied
			style_tie_row(row, tied)
			main._tie_rows.append(row)
			if owner == act:
				main._tie_toggle_btn = tbtn
				main._tie_last_count = tied

	var hook_infos: Array = main.sim_node.get_hook_infos() if (main.sim_node != null and main.sim_node.has_method("get_hook_infos")) else []
	var has_crane_hook := false
	var locked_hooks := 0
	for hi in hook_infos:
		if bool(hi.get("is_crane_hook", false)):
			has_crane_hook = true
		if bool(hi.get("locked", false)):
			locked_hooks += 1

	if has_crane_hook:
		var hook_panel := PanelContainer.new()
		hook_panel.mouse_filter = Control.MOUSE_FILTER_PASS
		main._style_panel(hook_panel, Color(0.14, 0.17, 0.23, 0.95), Color(0.94, 0.48, 0.14, 0.80), 10, 12, 9, 1)
		var hrow := HBoxContainer.new()
		hrow.mouse_filter = Control.MOUSE_FILTER_PASS
		hrow.add_theme_constant_override("separation", 8)
		hook_panel.add_child(hrow)

		var hlbl := Label.new()
		hlbl.text = Loc.t("Crane hook", "Крюк крана")
		hlbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		hlbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		hlbl.add_theme_font_size_override("font_size", 15)
		hlbl.add_theme_color_override("font_color", Color(0.98, 0.92, 0.80))
		hrow.add_child(hlbl)

		var hbtn := Button.new()
		hbtn.custom_minimum_size = Vector2(126, 44)
		hbtn.mouse_filter = Control.MOUSE_FILTER_PASS
		hbtn.add_theme_font_size_override("font_size", 14)
		hbtn.text = ("RELEASE (%d)" % locked_hooks) if locked_hooks > 0 else Loc.t("HOOK", "ЗАЦЕПИТЬ")
		if locked_hooks > 0:
			main._style_button(hbtn, Color(0.88, 0.36, 0.12, 0.98), Color(1.0, 0.46, 0.18, 1.0), 8, 12, 5)
		else:
			main._style_button(hbtn, Color(0.18, 0.25, 0.34, 0.96), Color(0.28, 0.38, 0.50, 1.0), 8, 12, 5)
		hbtn.pressed.connect(func():
			if revision == _command_revision and main.commands_panel.is_visible_in_tree() and main._cmd_scroll_accum < 12.0:
				main._trigger_hooks_or_ropes()
		)
		hrow.add_child(hbtn)
		main.commands_list.add_child(hook_panel)
		main.command_bindings.register(hbtn, 0, true)
		main._hook_toggle_btn = hbtn
		main._hook_last_locked = locked_hooks

	var cmds: Array = main.sim_node.get_vehicle_commands()
	_set_commands_title(Loc.tr_text("VEHICLE COMMANDS"))
	if main._btn_cmd_view_mode != null:
		main._btn_cmd_view_mode.visible = false
	if not cmds.is_empty():
		var layout: Dictionary = Main.MECH_LAYOUT_SCRIPT.build_layout(cmds, Loc.is_ru(), main.sim_node.get_vehicle_name())
		if bool(layout.get("has_mechanisms", false)):
			if main._btn_cmd_view_mode != null:
				main._btn_cmd_view_mode.visible = true
				main._btn_cmd_view_mode.text = Loc.t("LAYOUT", "СХЕМА") if main.commands_view_list else Loc.t("LIST", "СПИСОК")
			if not main.commands_view_list:
				_build_mechanism_layout(layout, cmds)
				main.command_bindings.finish()
				return
	if cmds.is_empty():
		main.command_bindings.finish()
		main.commands_bulk_row.visible = false
		if not has_crane_hook and main._tie_rows.is_empty():
			var empty_lbl := Label.new()
			empty_lbl.text = "No interactive commands on this vehicle"
			empty_lbl.add_theme_font_size_override("font_size", 12)
			empty_lbl.add_theme_color_override("font_color", Color(0.62, 0.68, 0.76))
			main.commands_list.add_child(empty_lbl)
		return

	var one_press_count := 0
	for cmd in cmds:
		var sk: int = int(cmd.get("short_key", 0))
		var lk: int = int(cmd.get("long_key", 0))
		var lbl_txt: String = str(cmd.get("label", "Command"))
		var is_1p: bool = bool(cmd.get("is_1press", false))
		var prog: float = float(cmd.get("progress", 0.0))
		if is_1p:
			one_press_count += 1

		var row_panel := PanelContainer.new()
		row_panel.mouse_filter = Control.MOUSE_FILTER_PASS
		main._style_panel(row_panel, Color(0.11, 0.14, 0.19, 0.92), Color(0.22, 0.28, 0.36, 0.68), 10, 12, 9, 1)

		var vbx := VBoxContainer.new()
		vbx.mouse_filter = Control.MOUSE_FILTER_PASS
		vbx.add_theme_constant_override("separation", 6)
		row_panel.add_child(vbx)

		var top_r := HBoxContainer.new()
		top_r.mouse_filter = Control.MOUSE_FILTER_PASS
		top_r.add_theme_constant_override("separation", 8)
		vbx.add_child(top_r)

		var lbl := Label.new()
		lbl.text = lbl_txt
		lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		lbl.add_theme_font_size_override("font_size", 15)
		lbl.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0))
		lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		top_r.add_child(lbl)

		var toggle_btn: Button = null
		if is_1p:
			toggle_btn = Button.new()
			toggle_btn.custom_minimum_size = Vector2(102, 44)
			toggle_btn.mouse_filter = Control.MOUSE_FILTER_PASS
			toggle_btn.add_theme_font_size_override("font_size", 14)
			toggle_btn.text = "CLOSE" if prog > 0.5 else "OPEN"
			main._style_button(toggle_btn, Color(0.16, 0.21, 0.28, 0.95), Color(0.24, 0.32, 0.42, 1.0), 8, 12, 5)
			toggle_btn.pressed.connect(func():
				if revision == _command_revision and main.commands_panel.is_visible_in_tree() and main._cmd_scroll_accum < 12.0:
					main.sim_node.toggle_command_pair(sk, lk)
			)
			main.command_bindings.register(toggle_btn, sk, true)
			top_r.add_child(toggle_btn)
		else:
			var btn_m := Button.new()
			btn_m.custom_minimum_size = Vector2(56, 44)
			btn_m.mouse_filter = Control.MOUSE_FILTER_PASS
			btn_m.text = "-"
			btn_m.set_meta("touch_hold", true)
			btn_m.add_theme_font_size_override("font_size", 22)
			main._style_button(btn_m, Color(0.16, 0.21, 0.28, 0.95), Color(0.24, 0.32, 0.42, 1.0), 8, 6, 3)
			main.command_bindings.register(btn_m, sk)
			btn_m.button_down.connect(func(): _mech_press(-1000 - sk, sk))
			btn_m.button_up.connect(func(): _mech_release(-1000 - sk))
			top_r.add_child(btn_m)

			var btn_p := Button.new()
			btn_p.custom_minimum_size = Vector2(56, 44)
			btn_p.mouse_filter = Control.MOUSE_FILTER_PASS
			btn_p.text = "+"
			btn_p.set_meta("touch_hold", true)
			btn_p.add_theme_font_size_override("font_size", 22)
			main._style_button(btn_p, Color(0.92, 0.40, 0.12, 0.96), Color(1.0, 0.49, 0.19, 1.0), 8, 6, 3)
			main.command_bindings.register(btn_p, lk)
			btn_p.button_down.connect(func(): _mech_press(-1000 - lk, lk))
			btn_p.button_up.connect(func(): _mech_release(-1000 - lk))
			top_r.add_child(btn_p)

		var pb := ProgressBar.new()
		pb.custom_minimum_size = Vector2(0, 7)
		pb.mouse_filter = Control.MOUSE_FILTER_IGNORE
		pb.min_value = 0.0
		pb.max_value = 100.0
		pb.value = prog * 100.0
		pb.show_percentage = false
		vbx.add_child(pb)

		main.commands_list.add_child(row_panel)
		main.command_row_widgets.append({"sk": sk, "lk": lk, "is_1p": is_1p, "btn": toggle_btn, "pb": pb, "last_open": prog > 0.5})
	main.command_bindings.finish()

	main.commands_bulk_row.visible = (one_press_count >= 2)


# ----------------------------------------------------------------------------
# Adaptive mechanism menu (grouped layout built by MechanismLayout.gd)
# Rebuilt only on vehicle change / panel open; live state refreshed by update_mechanism_live() (~12 Hz).
# Hold buttons: press = set_command_key(key, 1), release = 0. Every touch index is tracked separately
# (InputEventScreenTouch via gui_input), so two mechanisms can be moved at once with two fingers;
# Godot's emulated mouse click from the first finger is swallowed. Mouse and gamepad (ui_accept) use
# button_down / button_up. Hardware shortcuts share the same hold table.
# ----------------------------------------------------------------------------
const MECH_PTR_MOUSE := -1

func _ensure_commands_header() -> void:
	if main._btn_cmd_view_mode != null and is_instance_valid(main._btn_cmd_view_mode):
		return
	var hdr := main.commands_panel.get_node_or_null("VBox/Header") as HBoxContainer
	if hdr == null:
		return
	var b := Button.new()
	b.name = "BtnCmdViewMode"
	b.custom_minimum_size = Vector2(86, 36)
	b.add_theme_font_size_override("font_size", 12)
	b.visible = false
	main._style_button(b, Color(0.16, 0.19, 0.25, 0.95), Color(0.23, 0.28, 0.36, 1.0), 6, 8, 3)
	b.pressed.connect(func():
		main.commands_view_list = not main.commands_view_list
		main._save_persistent_settings()
		_rebuild_commands_panel()
	)
	hdr.add_child(b)
	var close_btn := hdr.get_node_or_null("BtnClose")
	if close_btn != null:
		hdr.move_child(b, close_btn.get_index())
	main._btn_cmd_view_mode = b
	if not main.commands_panel.visibility_changed.is_connected(_on_commands_panel_visibility):
		main.commands_panel.visibility_changed.connect(_on_commands_panel_visibility)

func _on_commands_panel_visibility() -> void:
	if not main.commands_panel.visible:
		_release_all_mech_holds()

func _set_commands_title(t: String) -> void:
	var tl := main.commands_panel.get_node_or_null("VBox/Header/TitleLabel") as Label
	if tl != null:
		tl.text = t

func _release_all_mech_holds() -> void:
	_handle_presses.clear()
	main.command_bindings.release()
	if main.sim_node != null:
		for ptr in main._mech_hold_keys.keys():
			main.sim_node.set_command_key(int(main._mech_hold_keys[ptr]), 0.0)
	main._mech_hold_keys.clear()
	for w in main.mech_widgets:
		if str(w.get("kind", "")) == "hold" and w.get("held", false):
			w["held"] = false
			_apply_hold_style(w)

func _mech_press(ptr: int, key: int) -> void:
	if main._mech_hold_keys.has(ptr):
		_mech_release(ptr)
	main._mech_hold_keys[ptr] = key
	main.sim_node.set_command_key(key, 1.0)
	_refresh_hold_visuals(key)

func _mech_release(ptr: int) -> void:
	if not main._mech_hold_keys.has(ptr):
		return
	var key := int(main._mech_hold_keys[ptr])
	main._mech_hold_keys.erase(ptr)
	if not main._mech_hold_keys.values().has(key):
		main.sim_node.set_command_key(key, 0.0)
	_refresh_hold_visuals(key)

func _refresh_hold_visuals(key: int) -> void:
	var held := main._mech_hold_keys.values().has(key)
	for w in main.mech_widgets:
		if str(w.get("kind", "")) == "hold" and int(w.get("key", -1)) == key:
			w["held"] = held
			_apply_hold_style(w)

func _apply_hold_style(w: Dictionary) -> void:
	var b: Button = w.get("btn", null)
	if not is_instance_valid(b):
		return
	var active := bool(w.get("held", false)) or bool(w.get("moving", false))
	if w.has("styled_active") and bool(w["styled_active"]) == active:
		return
	w["styled_active"] = active
	if active:
		main._style_button(b, Color(0.92, 0.40, 0.12, 0.96), Color(1.0, 0.49, 0.19, 1.0), 8, 8, 4)
	else:
		main._style_button(b, Color(0.16, 0.21, 0.28, 0.95), Color(0.24, 0.32, 0.42, 1.0), 8, 8, 4)

func _mech_progress_bar(parent: Control) -> ProgressBar:
	var pb := ProgressBar.new()
	pb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	pb.show_percentage = false
	pb.min_value = 0.0
	pb.max_value = 100.0
	pb.custom_minimum_size = Vector2(0, 4)
	pb.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
	pb.offset_left = 6.0
	pb.offset_right = -6.0
	pb.offset_top = -7.0
	pb.offset_bottom = -3.0
	var bg := StyleBoxFlat.new()
	bg.bg_color = Color(0.0, 0.0, 0.0, 0.35)
	var fg := StyleBoxFlat.new()
	fg.bg_color = Color(RixofUI.COL_ACCENT.r, RixofUI.COL_ACCENT.g, RixofUI.COL_ACCENT.b, 0.85)
	pb.add_theme_stylebox_override("background", bg)
	pb.add_theme_stylebox_override("fill", fg)
	parent.add_child(pb)
	return pb

func _make_mech_hold(text: String, key: int, cmd_i: int, cmd: Dictionary, font_sz: int = 13, tracks := false) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(0, 52)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	b.add_theme_font_size_override("font_size", font_sz)
	b.mouse_filter = Control.MOUSE_FILTER_PASS
	RixofUI.apply_mono(b, false)
	main._style_button(b, Color(0.16, 0.21, 0.28, 0.95), Color(0.24, 0.32, 0.42, 1.0), 8, 8, 4)
	b.focus_mode = Control.FOCUS_ALL
	main.command_bindings.register(b, key, false, tracks)
	b.set_meta("mech_key", key)
	b.set_meta("touch_hold", true) # TouchScroll: press after a short delay, a quick swipe scrolls instead
	b.gui_input.connect(func(ev: InputEvent):
		if ev is InputEventScreenTouch:
			var st := ev as InputEventScreenTouch
			if st.pressed:
				_mech_press(st.index, key)
			else:
				_mech_release(st.index)
			b.accept_event()
		elif ev is InputEventMouseButton and (ev as InputEventMouseButton).device == InputEvent.DEVICE_ID_EMULATION:
			b.accept_event() # the touch above already drove it
	)
	b.button_down.connect(func(): _mech_press(MECH_PTR_MOUSE, key))
	b.button_up.connect(func(): _mech_release(MECH_PTR_MOUSE))
	var pb := _mech_progress_bar(b)
	pb.value = float(cmd.get("progress", 0.0)) * 100.0
	var sk := int(cmd.get("short_key", 0))
	var lk := int(cmd.get("long_key", 0))
	main.mech_widgets.append({"kind": "hold", "cmd": cmd_i, "key": key, "dir": (1 if key == lk else (-1 if key == sk else 0)), "btn": b, "pb": pb, "held": false, "moving": false})
	return b

func _make_mech_toggle(text: String, sk: int, lk: int, cmd_i: int, cmd: Dictionary, font_sz: int = 13) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(0, 48)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	b.add_theme_font_size_override("font_size", font_sz)
	b.mouse_filter = Control.MOUSE_FILTER_PASS
	RixofUI.apply_mono(b, false)
	b.focus_mode = Control.FOCUS_ALL
	var revision := _command_revision
	b.pressed.connect(func():
		if revision == _command_revision and main.commands_panel.is_visible_in_tree() and main._cmd_scroll_accum < 12.0:
			main.sim_node.toggle_command_pair(sk, lk)
	)
	var prog := float(cmd.get("progress", 0.0))
	var moving := int(cmd.get("moving", 0))
	var is_open := (moving > 0) or (moving == 0 and prog > 0.5)
	var rec := {"kind": "toggle", "cmd": cmd_i, "btn": b, "last_open": not is_open}
	main.command_bindings.register(b, sk, true)
	main.mech_widgets.append(rec)
	_apply_toggle_style(rec, is_open)
	return b

func _apply_toggle_style(rec: Dictionary, is_open: bool) -> void:
	if bool(rec.get("last_open", false)) == is_open:
		return
	rec["last_open"] = is_open
	var b: Button = rec["btn"]
	if not is_instance_valid(b):
		return
	if is_open:
		main._style_button(b, Color(0.92, 0.40, 0.12, 0.96), Color(1.0, 0.49, 0.19, 1.0), 8, 8, 4)
	else:
		main._style_button(b, Color(0.16, 0.21, 0.28, 0.95), Color(0.24, 0.32, 0.42, 1.0), 8, 8, 4)

func _build_mechanism_layout(layout: Dictionary, cmds: Array) -> void:
	main._mech_layout = layout
	main.commands_bulk_row.visible = false
	_set_commands_title(str(layout.get("title", "")))
	for g in layout.get("groups", []):
		var gid := str(g.get("id", ""))
		var box := VBoxContainer.new()
		box.name = "MechGroup_" + gid
		box.mouse_filter = Control.MOUSE_FILTER_PASS
		box.add_theme_constant_override("separation", 8)
		var gt := str(g.get("title", ""))
		if not gt.is_empty():
			var gl := Label.new()
			gl.text = gt.to_upper()
			gl.mouse_filter = Control.MOUSE_FILTER_IGNORE
			gl.add_theme_font_size_override("font_size", 12)
			gl.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
			RixofUI.apply_mono(gl, true)
			box.add_child(gl)
		var group_rows: Array = g.get("rows", [])
		var tracks_first := group_rows.filter(func(r): return not r.is_empty() and r[0].get("role") == "tracks")
		tracks_first.append_array(group_rows.filter(func(r): return r.is_empty() or r[0].get("role") != "tracks"))
		for row in tracks_first:
			var hb := HBoxContainer.new()
			hb.mouse_filter = Control.MOUSE_FILTER_PASS
			hb.add_theme_constant_override("separation", 8)
			var cells: Array = row
			var centered := cells.size() == 1 and str(cells[0].get("kind", "")) == "hold"
			if centered:
				var sp_l := Control.new()
				sp_l.mouse_filter = Control.MOUSE_FILTER_IGNORE
				sp_l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				sp_l.size_flags_stretch_ratio = 0.5
				hb.add_child(sp_l)
			for cell in cells:
				var ci := int(cell.get("cmd", 0))
				var cmd: Dictionary = cmds[ci] if ci >= 0 and ci < cmds.size() else {}
				match str(cell.get("kind", "")):
					"hold":
						hb.add_child(_make_mech_hold(str(cell["text"]), int(cell["key"]), ci, cmd, 13, cell.get("role") == "tracks"))
					"toggle":
						hb.add_child(_make_mech_toggle(str(cell["text"]), int(cell["short_key"]), int(cell["long_key"]), ci, cmd))
					"pair":
						var sk := int(cell["short_key"])
						var lk := int(cell["long_key"])
						if bool(cell.get("is_1press", false)):
							hb.add_child(_make_mech_toggle(str(cell["text"]), sk, lk, ci, cmd))
						else:
							var lbl := Label.new()
							lbl.text = str(cell["text"])
							lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
							lbl.size_flags_stretch_ratio = 1.6
							lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
							lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
							lbl.add_theme_font_size_override("font_size", 13)
							lbl.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0))
							hb.add_child(lbl)
							var bm := _make_mech_hold("−", sk, ci, cmd, 20)
							bm.size_flags_stretch_ratio = 0.7
							hb.add_child(bm)
							var bp := _make_mech_hold("+", lk, ci, cmd, 20)
							bp.size_flags_stretch_ratio = 0.7
							hb.add_child(bp)
			if centered:
				var sp_r := Control.new()
				sp_r.mouse_filter = Control.MOUSE_FILTER_IGNORE
				sp_r.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				sp_r.size_flags_stretch_ratio = 0.5
				hb.add_child(sp_r)
			box.add_child(hb)
		main.commands_list.add_child(box)

## Live progress / moving / toggle state (throttled by Main, no node creation).
func update_mechanism_live() -> void:
	if main.mech_widgets.is_empty() or main.sim_node == null:
		return
	var cmds: Array = main.sim_node.get_vehicle_commands()
	for w in main.mech_widgets:
		var ci := int(w.get("cmd", -1))
		if ci < 0 or ci >= cmds.size():
			continue
		var c: Dictionary = cmds[ci]
		var prog := float(c.get("progress", 0.0))
		var moving := int(c.get("moving", 0))
		if str(w["kind"]) == "hold":
			var pb: ProgressBar = w.get("pb", null)
			if is_instance_valid(pb):
				pb.value = prog * 100.0
			var mv := moving != 0 and int(w.get("dir", 0)) != 0 and signi(moving) == int(w["dir"])
			if mv != bool(w.get("moving", false)):
				w["moving"] = mv
				_apply_hold_style(w)
		else:
			_apply_toggle_style(w, (moving > 0) or (moving == 0 and prog > 0.5))


func style_tie_row(row: Dictionary, tied: int) -> void:
	var total := int(row["total"])
	var crane := bool(row["crane"])
	var what := Loc.t("Crane slings", "Крановые стропы") if crane else (Loc.rf("Стяжки груза прицепа") if bool(row["trailer"]) else Loc.t("Cargo ties", "Стяжки груза"))
	(row["lbl"] as Label).text = "%s  %d/%d" % [what, tied, total]
	var btn: Button = row["btn"]
	btn.text = Loc.rf("ОТПУСТИТЬ") if tied > 0 else (Loc.rf("ЗАЦЕПИТЬ") if crane else Loc.rf("ЗАКРЕПИТЬ"))
	if tied > 0:
		main._style_button(btn, Color(0.88, 0.36, 0.12, 0.98), Color(1.0, 0.46, 0.18, 1.0), 8, 12, 5)
	else:
		main._style_button(btn, Color(0.18, 0.25, 0.34, 0.96), Color(0.28, 0.38, 0.50, 1.0), 8, 12, 5)


# ==============================================================================
# VEHICLE FAULTS & FAILURE SCENARIOS DRAWER (Radial Menu -> Physics -> Faults)
# ==============================================================================
var _faults_status_lbl: Label = null
var _faults_btns: Dictionary = {}

func _ensure_faults_panel() -> void:
	if main.faults_panel != null or main.hud_root == null:
		return
	main.faults_panel = PanelContainer.new()
	main.faults_panel.name = "FaultsPanel"
	main.faults_panel.visible = false
	main.faults_panel.anchor_left = 1.0
	main.faults_panel.anchor_right = 1.0
	main.faults_panel.anchor_top = 0.0
	main.faults_panel.anchor_bottom = 0.0
	main.faults_panel.offset_left = -364.0
	main.faults_panel.offset_right = -14.0
	main.faults_panel.offset_top = 66.0
	main.faults_panel.offset_bottom = 486.0
	main.faults_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.94), 16, 14, 14, 12, 12))
	main.hud_root.add_child(main.faults_panel)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 8)
	main.faults_panel.add_child(vb)

	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 6)
	vb.add_child(hdr)

	var title := Label.new()
	RixofUI.bind_loc(title, "FAULTS & SCENARIOS", "ПОЛОМКИ И СЦЕНАРИИ")
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.add_theme_font_override("font", RixofUI.ui_bold_font())
	title.add_theme_font_size_override("font_size", 14)
	title.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	hdr.add_child(title)

	var btn_x := Button.new()
	btn_x.name = "BtnFaultsClose"
	btn_x.focus_mode = Control.FOCUS_NONE
	btn_x.text = "✕"
	btn_x.custom_minimum_size = Vector2(32, 28)
	RixofUI.style_button(btn_x, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 8, 4, 2, false)
	btn_x.pressed.connect(func(): main.faults_panel.visible = false)
	hdr.add_child(btn_x)

	# Live compact telemetry summary line (updated in-place without rebuilding nodes!)
	var status_card := PanelContainer.new()
	status_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.96), 10, 10, 10, 7, 7))
	vb.add_child(status_card)

	_faults_status_lbl = Label.new()
	_faults_status_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_faults_status_lbl.add_theme_font_override("font", RixofUI.mono_font())
	_faults_status_lbl.add_theme_font_size_override("font_size", 11)
	_faults_status_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	status_card.add_child(_faults_status_lbl)

	main.faults_scroll = ScrollContainer.new()
	main.faults_scroll.name = "FaultsScroll"
	main.faults_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	main.faults_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	vb.add_child(main.faults_scroll)

	var content := VBoxContainer.new()
	content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content.mouse_filter = Control.MOUSE_FILTER_PASS
	content.add_theme_constant_override("separation", 8)
	main.faults_scroll.add_child(content)

	_faults_btns.clear()
	var sections := [
		{
			"key": "brakes", "en": "BRAKES & ROTORS", "ru": "ТОРМОЗА И ДИСКИ",
			"items": [
				["brake_circuit_a", "1 Circuit (50%)", "1 контур (50%)", "warn"],
				["brake_total_fail", "No Brakes (0%)", "Отказ 0%", "danger"],
				["brake_warp_discs", "Warp Discs", "Деформ. дисков", "warn"],
				["brake_crack_discs", "Crack Discs", "Трещина дисков", "danger"],
				["handbrake_snap", "Snap Handbrake", "Обрыв ручника", "warn"],
			],
		},
		{
			"key": "battery", "en": "BATTERY & ELECTRICS", "ru": "АККУМУЛЯТОР И ЭЛЕКТРИКА",
			"items": [
				["battery_low", "Low Battery", "Посадить АКБ", "warn"],
				["battery_overheat", "Overheat EV Pack", "Перегрев АКБ (EV)", "danger"],
				["battery_dead", "Kill Battery", "Убить АКБ (КЗ)", "danger"],
				["battery_jump", "Jump-Start", "Прикурить 100%", "ok"],
			],
		},
		{
			"key": "engine", "en": "ENGINE & DRIVETRAIN", "ru": "ДВИГАТЕЛЬ И ТРАНСМИССИЯ",
			"items": [
				["radiator_leak", "Radiator Leak", "Пробить радиатор", "warn"],
				["oil_pan_leak", "Oil Pan Leak", "Пробить поддон", "warn"],
				["oil_burn", "Oil Burning (Smoke)", "Износ колец (дым)", "warn"],
				["head_gasket", "Head Gasket (Steam)", "Пробой ГБЦ (пар)", "danger"],
				["diesel_runaway", "Diesel Runaway!", "Разнос дизеля!", "danger"],
				["engine_overheat", "Overheat Engine", "Перегрев мотора", "danger"],
				["engine_hydrolock", "Hydrolock", "Гидроудар", "danger"],
				["clutch_burn", "Burn Clutch", "Сжечь сцепление", "warn"],
				["fuel_empty", "Drain Fuel", "Слить топливо", "warn"],
			],
		},
		{
			"key": "tyres", "en": "TYRES", "ru": "ШИНЫ",
			"items": [
				["puncture_fl", "Flat FL", "Прокол ПЛ", "warn"],
				["puncture_fr", "Flat FR", "Прокол ПП", "warn"],
				["puncture_rl", "Flat RL", "Прокол ЗЛ", "warn"],
				["puncture_rr", "Flat RR", "Прокол ЗП", "warn"],
			],
		},
	]

	main.faults_panel.set_meta("fault_sections", [])
	for sec in sections:
		var sl := Label.new()
		RixofUI.bind_loc(sl, str(sec["en"]), str(sec["ru"]))
		sl.add_theme_font_override("font", RixofUI.ui_bold_font())
		sl.add_theme_font_size_override("font_size", 11)
		sl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		content.add_child(sl)

		var grid := GridContainer.new()
		grid.columns = 2
		grid.mouse_filter = Control.MOUSE_FILTER_PASS
		grid.add_theme_constant_override("h_separation", 6)
		grid.add_theme_constant_override("v_separation", 6)
		content.add_child(grid)
		(main.faults_panel.get_meta("fault_sections") as Array).append({"key": str(sec["key"]), "label": sl, "grid": grid})

		for spec in sec["items"]:
			var fid := str(spec[0])
			var b := Button.new()
			b.name = "BtnFault_" + fid
			b.focus_mode = Control.FOCUS_NONE
			b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			b.custom_minimum_size = Vector2(0, 34)
			b.add_theme_font_size_override("font_size", 11)
			RixofUI.bind_loc(b, str(spec[1]), str(spec[2]))
			var tone := str(spec[3])
			var bg := RixofUI.card(0.98)
			var hov := RixofUI.COL_ASPHALT_HOVER
			if tone == "danger":
				bg = Color(RixofUI.COL_RED.r, RixofUI.COL_RED.g, RixofUI.COL_RED.b, 0.18)
				hov = Color(RixofUI.COL_RED.r, RixofUI.COL_RED.g, RixofUI.COL_RED.b, 0.34)
			elif tone == "ok":
				bg = Color(0.14, 0.42, 0.28, 0.72)
				hov = Color(0.18, 0.54, 0.36, 0.92)
			RixofUI.style_button(b, bg, hov, 10, 8, 5, false)
			if tone == "danger":
				b.add_theme_color_override("font_color", Color(1.0, 0.58, 0.54))
			var cap_id := fid
			b.pressed.connect(func():
				if main.sim_node != null and main.sim_node.has_method("trigger_vehicle_fault"):
					main.sim_node.trigger_vehicle_fault(cap_id)
					main._update_road_headlights()
					main._refresh_vehicle_panel()
					_refresh_faults_panel()
			)
			grid.add_child(b)
			_faults_btns[fid] = b

	var btn_repair := Button.new()
	btn_repair.name = "BtnFault_repair_all"
	btn_repair.focus_mode = Control.FOCUS_NONE
	btn_repair.custom_minimum_size = Vector2(0, 38)
	btn_repair.add_theme_font_size_override("font_size", 12)
	RixofUI.bind_loc(btn_repair, "REPAIR ALL SYSTEMS", "ПОЧИНИТЬ ВСЕ СИСТЕМЫ")
	RixofUI.style_accent_button(btn_repair, 12, 14, 6)
	btn_repair.pressed.connect(func():
		if main.sim_node != null and main.sim_node.has_method("trigger_vehicle_fault"):
			main.sim_node.trigger_vehicle_fault("repair_all")
			main._update_road_headlights()
			main._refresh_vehicle_panel()
			_refresh_faults_panel()
			main._show_hud_toast(Loc.t("All vehicle systems repaired", "Все системы автомобиля восстановлены"), 2.2)
	)
	vb.add_child(btn_repair)


func _refresh_faults_panel() -> void:
	if main.faults_panel == null or _faults_status_lbl == null or main.sim_node == null:
		return
	var t: Dictionary = main.sim_node.get_telemetry_dict()
	var has_ice := bool(t.get("has_ice_engine", true))
	var is_diesel := bool(t.get("is_diesel", false))
	var has_bat := bool(t.get("has_battery", true))
	var has_hyd := bool(t.get("has_hydraulic_brakes", true))
	var has_tyres := bool(t.get("has_pneumatic_tyres", true))
	var is_bike := bool(t.get("is_bike", false))

	for sec in main.faults_panel.get_meta("fault_sections", []):
		var k := str(sec["key"])
		var show_sec := true
		if k == "brakes": show_sec = has_hyd
		elif k == "battery": show_sec = has_bat
		elif k == "engine": show_sec = has_ice
		elif k == "tyres": show_sec = has_tyres
		(sec["label"] as Control).visible = show_sec
		(sec["grid"] as Control).visible = show_sec
	if _faults_btns.has("battery_overheat"):
		(_faults_btns["battery_overheat"] as Control).visible = has_bat and not has_ice
	if _faults_btns.has("diesel_runaway"):
		(_faults_btns["diesel_runaway"] as Control).visible = has_ice and is_diesel
	if _faults_btns.has("puncture_fr"):
		(_faults_btns["puncture_fr"] as Control).visible = has_tyres and not is_bike
	if _faults_btns.has("puncture_rr"):
		(_faults_btns["puncture_rr"] as Control).visible = has_tyres and not is_bike

	var pa := roundi(float(t.get("brake_circuit_pressure_a", 1.0)) * 100.0)
	var pb := roundi(float(t.get("brake_circuit_pressure_b", 1.0)) * 100.0)
	var warp := roundi(float(t.get("max_disc_warp", 0.0)) * 100.0)
	var crk := bool(t.get("any_disc_cracked", false))
	var bv := float(t.get("battery_voltage", 12.6))
	var bc := roundi(float(t.get("battery_charge", 1.0)) * 100.0)
	var bdead := bool(t.get("battery_dead", false))
	var hb_snap := bool(t.get("handbrake_snapped", false))
	var disc_s := Loc.t("CRACKED", "ТРЕЩИНА") if crk else ("%d%%" % warp if warp > 0 else "OK")
	var bat_s := Loc.t("DEAD", "МЁРТВ") if bdead else ("%.1fV · %d%%" % [bv, bc])
	var hb_s := (" · " + Loc.t("HB: OFF", "Ручн: ОБРЫВ")) if hb_snap else ""
	var oil_pct := roundi(float(t.get("oil_level", 1.0)) * 100.0)
	var oil_run := bool(t.get("diesel_runaway", false))
	var oil_s := Loc.t("RUNAWAY!", "РАЗНОС!") if oil_run else ("%d%%" % oil_pct)
	var lines: PackedStringArray = []
	if has_hyd:
		lines.append("%s: A %d%% / B %d%% · %s: %s%s" % [Loc.t("Brakes", "Тормоза"), pa, pb, Loc.t("Discs", "Диски"), disc_s, hb_s])
	if has_ice:
		lines.append("%s: %s · %s: %d°C · %s: %s" % [Loc.t("Battery", "АКБ"), bat_s, Loc.t("Eng", "ДВС"), roundi(float(t.get("engine_temp_c", 82.0))), Loc.t("Oil", "Масло"), oil_s])
	elif has_bat:
		var btmp := roundi(float(t.get("battery_temp_c", 22.0)))
		var bcut_s := (" · " + Loc.t("BMS CUTOFF", "BMS ОТКЛ.")) if bool(t.get("battery_thermal_cutoff", false)) else ""
		lines.append("%s: %s · %d°C%s" % [Loc.t("Traction Battery", "Тяговая АКБ"), bat_s, btmp, bcut_s])
	if lines.is_empty():
		lines.append(Loc.t("No engine, battery or hydraulic systems", "Нет двигателя, АКБ и гидравлики"))
	_faults_status_lbl.text = "\n".join(lines)
