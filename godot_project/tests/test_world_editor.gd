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

	# 10. Reopen Editor, test Mobile controls toggle & clean exit
	ed.open()
	game.pc_show_touch_hud = true
	ed._refresh_all_ui()
	assert_true(ed._mobile_layer.visible and not ed._pc_hint_panel.visible, "Mobile mode shows TouchJoystick & pads and hides PC hint bar")
	game.pc_show_touch_hud = false
	ed._refresh_all_ui()
	assert_true(not ed._mobile_layer.visible and ed._pc_hint_panel.visible, "PC mode shows bottom hotkey bar and hides mobile pads")

	ed.close()
	assert_true(not ed.active, "WorldEditor closes cleanly")
	assert_true(game.hud_root.visible, "Main driving HUD restores after closing WorldEditor")
	assert_true(not game.physics_frozen, "Physics resumes after closing WorldEditor")

	print("==============================================")
	print("WORLD EDITOR TEST COMPLETE: checks=%d failures=%d" % [checks, failures])
	print("==============================================")
	quit(0 if failures == 0 else 1)
