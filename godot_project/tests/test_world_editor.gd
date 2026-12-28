extends SceneTree

# End-to-end regression test for Rixof World Editor (PC + Mobile + Multi-Select + WorldSaves).

const WorldEditorScript := preload("res://scripts/main/WorldEditor.gd")

var failures: int = 0
var checks: int = 0

func assert_true(cond: bool, msg: String) -> void:
	checks += 1
	if cond:
		print("[PASS] ", msg)
	else:
		failures += 1
		print("[FAIL] ", msg)

func _find_entry(game: Main, family_id: String, cfg_substr: String = "") -> Array:
	for vi in range(game.VEHICLE_CATALOG.size()):
		var fam: Dictionary = game.VEHICLE_CATALOG[vi]
		if str(fam.get("id", "")) == family_id:
			var cfgs: Array = fam.get("configs", [])
			if cfg_substr.is_empty():
				return [vi, 0]
			for ci in range(cfgs.size()):
				var hay := (str(cfgs[ci].get("id", "")) + " " + str(cfgs[ci].get("path", "")) + " " + str(cfgs[ci].get("label", ""))).to_lower()
				if hay.find(cfg_substr.to_lower()) != -1:
					return [vi, ci]
			return [vi, 0]
	return [-1, -1]

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	var scene := load("res://scenes/Main.tscn") as PackedScene
	var game := scene.instantiate() as Main
	root.add_child(game)
	while not game._startup_ready:
		await process_frame
	if game.boot_splash != null:
		game.boot_splash.skip_immediately()
	if game.hardware_notice != null:
		game.hardware_notice.skip_immediately()
	for _i in range(6):
		await process_frame

	# Switch to PLAYING state
	game._set_app_state(Main.AppState.PLAYING)
	for _i in range(4):
		await process_frame

	# 1. Verify RadialMenu exposes world_editor with vector icon
	assert_true(game.radial_menu.has_icon_for("world_editor"), "RadialMenu has vector icon for world_editor")
	var found_in_world_tab := false
	for it in game.radial_menu.world_items:
		if str(it.get("id", "")) == "world_editor":
			found_in_world_tab = true
			break
	assert_true(found_in_world_tab, "world_editor is present in RadialMenu world_items tab")

	# 2. Open World Editor via radial action
	game._on_radial_action("world_editor")
	for _i in range(4):
		await process_frame
	var ed: WorldEditorScript = game.world_editor
	assert_true(ed != null and ed.active, "WorldEditor opens via radial action")
	assert_true(game.physics_frozen, "WorldEditor pauses physics on open")
	assert_true(not game.hud_root.visible, "Main driving HUD hides while WorldEditor is active")
	assert_true(ed.root_ctrl != null and ed.root_ctrl.visible, "WorldEditor root overlay is visible")

	# 3. Spawn trailer + cargo crate at crosshair
	var tr_pair := _find_entry(game, "sever_pm810")
	var cr_pair := _find_entry(game, "rixof_props", "crate")
	assert_true(tr_pair[0] >= 0 and cr_pair[0] >= 0, "Catalog contains sever_pm810 trailer and rixof_props crate")

	var tr_idx := ed.spawn_catalog_item(tr_pair[0], tr_pair[1])
	assert_true(tr_idx == 1, "Spawned trailer at actor index 1 (got %d)" % tr_idx)
	assert_true(game.physics_frozen, "Spawning while paused keeps physics frozen")

	var cr1_idx := ed.spawn_catalog_item(cr_pair[0], cr_pair[1])
	assert_true(cr1_idx == 2, "Spawned first crate at actor index 2 (got %d)" % cr1_idx)

	# 4. Duplicate single crate
	var dup_single := ed.duplicate_selected()
	assert_true(dup_single.size() == 1 and dup_single[0] == 3, "Single duplicate created crate at index 3 (got %s)" % str(dup_single))
	var cr2_idx := dup_single[0]

	# 5. Multi-select both crates and move + rotate together around shared pivot!
	ed.select_actor(cr1_idx, false)
	ed.select_actor(cr2_idx, true)
	assert_true(ed.selected_ids.size() == 2 and ed.selected_ids.has(cr1_idx) and ed.selected_ids.has(cr2_idx),
		"Multi-select holds both crates: %s" % str(ed.selected_ids))

	var p1_before := game.sim_node.get_vehicle_position_for(cr1_idx)
	var p2_before := game.sim_node.get_vehicle_position_for(cr2_idx)
	var dist_before := p1_before.distance_to(p2_before)

	# Pure translation of group
	var move_delta := Vector3(1.5, 0.75, -1.0)
	ed._transform_selected(move_delta, 0.0, false)
	var p1_moved := game.sim_node.get_vehicle_position_for(cr1_idx)
	var p2_moved := game.sim_node.get_vehicle_position_for(cr2_idx)
	assert_true((p1_moved - p1_before).distance_to(move_delta) < 0.05, "Crate 1 translated accurately with group")
	assert_true((p2_moved - p2_before).distance_to(move_delta) < 0.05, "Crate 2 translated accurately with group")

	# Pure rotation of group around shared pivot (90 degrees = PI/2)
	var pivot_before := (p1_moved + p2_moved) * 0.5
	ed._transform_selected(Vector3.ZERO, PI * 0.5, false)
	var p1_rot := game.sim_node.get_vehicle_position_for(cr1_idx)
	var p2_rot := game.sim_node.get_vehicle_position_for(cr2_idx)
	var pivot_after := (p1_rot + p2_rot) * 0.5
	var dist_after := p1_rot.distance_to(p2_rot)
	assert_true(pivot_after.distance_to(pivot_before) < 0.08, "Group rotation preserves shared pivot (drift=%.3fm)" % pivot_after.distance_to(pivot_before))
	assert_true(absf(dist_after - dist_before) < 0.08, "Group rotation preserves inter-object spacing (before=%.2f after=%.2f)" % [dist_before, dist_after])

	# 6. Duplicate multi-selected group of 2 crates -> 2 new crates!
	var dup_group := ed.duplicate_selected()
	assert_true(dup_group.size() == 2, "Group duplicate spawned 2 copies (got %d)" % dup_group.size())
	assert_true(game.player_vehicle_count() == 6, "Total player actors is now 6 (got %d)" % game.player_vehicle_count())

	# 7. Snap-to-crosshair + Level + Physics freeze toggle
	ed.snap_selected_to_crosshair()
	ed.level_selected()
	ed.toggle_physics_freeze()
	assert_true(not game.physics_frozen, "Physics freeze toggle unpauses simulation")
	ed.tick(0.016)
	ed.toggle_physics_freeze()
	assert_true(game.physics_frozen, "Physics freeze toggle re-pauses simulation")

	# 8. Delete the duplicated group of 2 crates -> back to 4 actors
	ed.delete_selected()
	assert_true(game.player_vehicle_count() == 4, "Deleting selected group of 2 restores actor count to 4 (got %d)" % game.player_vehicle_count())

	# 9. Save built world and reload it -> all 4 actors survive!
	var pos_saved_2 := game.sim_node.get_vehicle_position_for(2)
	var world_id := game.world_saves.save_world("Editor Regression Scene")
	assert_true(not world_id.is_empty(), "WorldSaves saves built scene from inside WorldEditor (id=%s)" % world_id)

	var loaded := await game.world_saves.load_world(world_id)
	for _i in range(4):
		await process_frame
	assert_true(loaded, "WorldSaves loads built scene cleanly")
	assert_true(not ed.active, "Loading a saved world closes WorldEditor cleanly")
	assert_true(game.player_vehicle_count() == 4, "Reloaded world preserves all 4 built actors (got %d)" % game.player_vehicle_count())
	var pos_reloaded_2 := game.sim_node.get_vehicle_position_for(2)
	assert_true(pos_reloaded_2.distance_to(pos_saved_2) < 0.15,
		"Reloaded crate matches saved position (drift=%.3fm)" % pos_reloaded_2.distance_to(pos_saved_2))

	# 10. Reopen Editor in Mobile mode -> verify outliner starts collapsed, BOTH left joystick & right rotate/lift pad
	#     are immediately visible, rotate works in BOTH Camera & Move modes, ±90°/±15° step buttons work, and
	#     toggling Outliner / Spawn Palette cleanly toggles mobile pads + Android Back closes drawers first!
	game.pc_show_touch_hud = true
	ed.open()
	await process_frame
	assert_true(not ed._outliner_panel.visible, "Mobile open collapses Outliner so right rotate/lift pad is immediately visible")
	assert_true(ed._mobile_layer.visible and not ed._pc_hint_panel.visible, "Mobile mode shows TouchJoystick & pads and hides PC hint bar")
	assert_true(ed._joystick.visible and ed._mobile_right_pad.visible, "Mobile open shows BOTH left joystick and right rotate/lift pad")
	assert_true(ed._joystick.offset_left >= 55.0, "Mobile TouchJoystick has generous margin from left screen edge (%.1fpx)" % ed._joystick.offset_left)
	assert_true(not ed._action_dock_panel.get_global_rect().intersects(ed._joystick.get_global_rect()), "Bottom action dock does not overlap mobile joystick")
	assert_true(not ed._action_dock_panel.get_global_rect().intersects(ed._mobile_right_pad.get_global_rect()), "Bottom action dock does not overlap mobile rotate/lift pad")

	# Opening & closing Outliner on mobile MUST hide/restore _mobile_right_pad cleanly!
	ed.toggle_outliner()
	await process_frame
	assert_true(ed._outliner_panel.visible and not ed._mobile_right_pad.visible, "Opening Outliner on mobile hides right pad cleanly")
	# Pressing Back on mobile closes Outliner first and restores right pad without closing WorldEditor!
	ed.back()
	await process_frame
	assert_true(ed.active and not ed._outliner_panel.visible and ed._mobile_right_pad.visible, "Mobile Back closes Outliner first and restores right rotate/lift pad")

	# Test mobile continuous rotation pad (↺ ВЛЕВО) in DEFAULT CAMERA mode (transform_mode == false)!
	assert_true(not ed.transform_mode, "WorldEditor starts in CAMERA mode")
	var rot_idx := ed.selected_ids[0]
	var dir_before_rot := game.sim_node.get_vehicle_direction_for(rot_idx)
	var rot_l_pos := ed._btn_mob_rot_l.get_global_rect().get_center()
	var rt_down := InputEventScreenTouch.new()
	rt_down.index = 2; rt_down.position = rot_l_pos; rt_down.pressed = true
	assert_true(ed.handle_input(rt_down), "Mobile rotate-left pad accepts ScreenTouch press")
	assert_true(ed._hold_rot_l, "Mobile rotate-left hold flag activates")
	for _k in range(5):
		ed.tick(0.05)
	var dir_after_rot := game.sim_node.get_vehicle_direction_for(rot_idx)
	var yaw_delta_cam := absf(dir_before_rot.signed_angle_to(dir_after_rot, Vector3.UP))
	assert_true(yaw_delta_cam > 0.15, "Mobile rotate-left rotates selected object even in CAMERA mode (dyaw=%.2f rad)" % yaw_delta_cam)
	var rt_up := InputEventScreenTouch.new()
	rt_up.index = 2; rt_up.position = rot_l_pos; rt_up.pressed = false
	ed.handle_input(rt_up)
	assert_true(not ed._hold_rot_l, "Releasing mobile rotate-left clears hold flag")

	# Test mobile quick ±90° and Fine ±15° step rotation buttons!
	var dir_before_90 := game.sim_node.get_vehicle_direction_for(rot_idx)
	ed._btn_mob_step_l.pressed.emit()
	var dir_after_90 := game.sim_node.get_vehicle_direction_for(rot_idx)
	var yaw_delta_90 := absf(dir_before_90.signed_angle_to(dir_after_90, Vector3.UP))
	assert_true(absf(yaw_delta_90 - PI * 0.5) < 0.12, "Mobile ↺ 90° step button rotates selected object by ~90 deg (got %.1f deg)" % rad_to_deg(yaw_delta_90))
	ed.fine_mode = true
	ed._refresh_mobile_pad_highlights()
	assert_true(ed._btn_mob_step_l.text.find("15°") != -1, "Fine mode switches mobile step rotate buttons to 15° (%s)" % ed._btn_mob_step_l.text)
	var dir_before_15 := game.sim_node.get_vehicle_direction_for(rot_idx)
	ed._btn_mob_step_r.pressed.emit()
	var dir_after_15 := game.sim_node.get_vehicle_direction_for(rot_idx)
	var yaw_delta_15 := absf(dir_before_15.signed_angle_to(dir_after_15, Vector3.UP))
	assert_true(absf(yaw_delta_15 - deg_to_rad(15.0)) < 0.08, "Mobile 15° ↻ fine step button rotates by ~15 deg (got %.1f deg)" % rad_to_deg(yaw_delta_15))
	ed.fine_mode = false
	ed._refresh_mobile_pad_highlights()

	# Test mobile elevation pad (▲ ВЫШЕ) in CAMERA mode raises camera!
	var cam_y_before := ed._cam_pos.y
	var up_pos := ed._btn_mob_up.get_global_rect().get_center()
	var up_down := InputEventScreenTouch.new()
	up_down.index = 3; up_down.position = up_pos; up_down.pressed = true
	assert_true(ed.handle_input(up_down), "Mobile UP pad accepts ScreenTouch press")
	ed.tick(0.15)
	assert_true(ed._cam_pos.y > cam_y_before + 0.5, "Mobile UP pad lifts camera in CAMERA mode (+%.2fm)" % (ed._cam_pos.y - cam_y_before))
	var up_up := InputEventScreenTouch.new()
	up_up.index = 3; up_up.position = up_pos; up_up.pressed = false
	ed.handle_input(up_up)

	# Simulate real phone finger touching & dragging the joystick upward in CAMERA mode
	var jrect: Rect2 = ed._joystick.get_global_rect()
	var jcenter: Vector2 = jrect.get_center()
	var cam_before: Vector3 = ed._cam_pos
	var td := InputEventScreenTouch.new()
	td.index = 0; td.position = jcenter; td.pressed = true
	assert_true(ed.handle_input(td), "Mobile TouchJoystick accepts InputEventScreenTouch press")
	var dr := InputEventScreenDrag.new()
	dr.index = 0; dr.position = jcenter + Vector2(0.0, -52.0); dr.relative = Vector2(0.0, -52.0)
	assert_true(ed.handle_input(dr), "Mobile TouchJoystick accepts InputEventScreenDrag")
	assert_true(ed._joystick.stick_vec.y > 0.5, "TouchJoystick stick_vec updates on drag (y=%.2f)" % ed._joystick.stick_vec.y)
	ed.tick(0.1)
	assert_true(ed._cam_pos.distance_to(cam_before) > 0.3, "Dragging TouchJoystick actually flies camera in CAMERA mode (moved=%.2fm)" % ed._cam_pos.distance_to(cam_before))

	# Switch to MOVE mode while dragging joystick -> moves selected object!
	ed.set_transform_mode(true)
	var obj_before: Vector3 = game.sim_node.get_vehicle_position_for(ed.selected_ids[0])
	ed.tick(0.1)
	var obj_after: Vector3 = game.sim_node.get_vehicle_position_for(ed.selected_ids[0])
	assert_true(obj_after.distance_to(obj_before) > 0.1, "Dragging TouchJoystick moves selected object in MOVE mode (moved=%.2fm)" % obj_after.distance_to(obj_before))

	# Release joystick touch -> returns cleanly to zero
	var tu := InputEventScreenTouch.new()
	tu.index = 0; tu.position = dr.position; tu.pressed = false
	ed.handle_input(tu)
	assert_true(ed._joystick.stick_vec == Vector2.ZERO, "Releasing TouchJoystick zeros stick_vec cleanly")

	game.pc_show_touch_hud = false
	ed._refresh_all_ui()
	assert_true(not ed._mobile_layer.visible and ed._pc_hint_panel.visible, "PC mode shows bottom hotkey bar and hides mobile pads")

	ed.close()
	assert_true(not ed.active, "WorldEditor closes cleanly")
	assert_true(game.hud_root.visible, "Main driving HUD restores after closing WorldEditor")
	assert_true(not game.physics_frozen, "Physics resumes after closing WorldEditor")

	# 11. Verify PC HUD focus bug is fixed: arrow keys + Space NEVER focus or trigger HUD panel buttons while driving!
	game.signals_dropdown.visible = true
	await process_frame
	var sig_btns := game.signals_dropdown.find_children("*", "Button", true, false)
	if not sig_btns.is_empty():
		var sb := sig_btns[0] as Button
		var pressed_count := [0]
		var spy := func(): pressed_count[0] += 1
		sb.pressed.connect(spy)
		# First: arrow key while panel is open must NOT steal focus into the HUD panel!
		var down_key := InputEventKey.new()
		down_key.keycode = KEY_DOWN; down_key.pressed = true
		game.get_viewport().push_input(down_key)
		await process_frame
		var fo_after_arrow := game.get_viewport().gui_get_focus_owner()
		assert_true(fo_after_arrow == null or not game.signals_dropdown.is_ancestor_of(fo_after_arrow),
			"Arrow keys while HUD drawer is open NEVER steal focus into HUD panel")
		# Second: even if a HUD button somehow had focus, pressing Space triggers handbrake ONLY, NOT the HUD button!
		sb.grab_focus()
		var sp_key := InputEventKey.new()
		sp_key.keycode = KEY_SPACE; sp_key.pressed = true
		game.get_viewport().push_input(sp_key)
		await process_frame
		var sp_up := InputEventKey.new()
		sp_up.keycode = KEY_SPACE; sp_up.pressed = false
		game.get_viewport().push_input(sp_up)
		await process_frame
		sb.pressed.disconnect(spy)
		assert_true(pressed_count[0] == 0, "Pressing Space while HUD panel button had focus NEVER triggers the HUD button (hits=%d)" % pressed_count[0])
		assert_true(game.get_viewport().gui_get_focus_owner() != sb, "Pressing driving key releases sticky HUD button focus")
	game.signals_dropdown.visible = false

	print("==============================================")
	print("WORLD EDITOR TEST COMPLETE: checks=%d failures=%d" % [checks, failures])
	print("==============================================")
	quit(0 if failures == 0 else 1)
