extends RefCounted
class_name WorldEditor
## Full-featured World & Scene Builder / Object Editor for PC and Mobile.
## Features:
##   - Free-fly camera + center crosshair raycasting onto terrain, static surfaces, trailer beds, and props
##   - 1-tap Spawn Palette directly at the crosshair (Props/Cargo, Trailers, Vehicles, Mods)
##   - 1-tap Physics Freeze / Live Simulation toggle inside the Editor
##   - Single & Multi-object selection (via Outliner side panel checkboxes or 3D crosshair targeting)
##   - Group Transform: move X/Z, lift/lower Y, rotate around shared group pivot, snap to crosshair, upright/level
##   - 1-tap Duplicate (copies single object or entire selected group cleanly) & Delete
##   - Adaptive PC (clean bottom hotkey bar + mouse/WASD) & Mobile (TouchJoystick + thumb action pads)
##   - Direct World Save integration & live multi-theme support (RixofUI)

const TOUCH_WHEEL_JOY := preload("res://scripts/TouchJoystick.gd")
const COL_OK := Color(0.24, 0.84, 0.54, 1.0)
const COL_OK_BG := Color(0.13, 0.44, 0.28, 0.90)
const COL_OK_HOV := Color(0.17, 0.54, 0.35, 0.96)

var main: Main
var active: bool = false
var transform_mode: bool = false # false = CAMERA fly, true = MOVE selected object(s)
var fine_mode: bool = false
var multi_select_mode: bool = false
var batch_spawn_mode: bool = false

# Selected player actor indices (0 .. main.player_vehicle_count() - 1)
var selected_ids: Array[int] = []

# Editor camera state
var _cam_pos: Vector3 = Vector3.ZERO
var _cam_yaw: float = 0.0
var _cam_pitch: float = -0.25
var _cam_speed_idx: int = 2
const CAM_SPEEDS: Array[float] = [3.5, 8.0, 16.0, 36.0]
const CAM_SPEED_LABELS: Array[String] = ["0.25×", "0.5×", "1×", "2.2×"]

# Crosshair 3D aim state
var _aim_valid: bool = false
var _aim_pos: Vector3 = Vector3.ZERO
var _aim_normal: Vector3 = Vector3.UP
var _aim_dist: float = 8.0
var _aim_actor_idx: int = -1 # >= 0 if crosshair hits an actor's flexbody
var _aim_label: String = ""

# Touch / mouse viewport drag state
var _look_touch_id: int = -999
var _look_mouse_down: bool = false
var _look_mouse_btn: int = 0
var _look_drag_accum: float = 0.0
var _joy_touch_id: int = -999
var _hold_up: bool = false
var _hold_down: bool = false
var _hold_rot_l: bool = false
var _hold_rot_r: bool = false
var _hold_touches: Dictionary = {} # touch_id -> "up"|"down"|"rot_l"|"rot_r"
var _prev_quit_on_go_back: bool = true
var _saved_hud_visible: bool = true

# UI Root (sibling of HUDRoot under $UILayer)
var root_ctrl: Control = null
var _canvas: Control = null # Custom 2D overlay: crosshair, aimed surface label, 3D selection brackets
var _top_bar: HBoxContainer = null
var _top_left_pill: PanelContainer = null
var _top_mid_pill: PanelContainer = null
var _top_right_pill: PanelContainer = null
var _btn_mode_cam: Button = null
var _btn_mode_move: Button = null
var _btn_fine: Button = null
var _btn_speed: Button = null
var _btn_freeze: Button = null
var _btn_save_world: Button = null
var _btn_toggle_outliner: Button = null
var _btn_exit: Button = null

# Bottom Action Dock & PC Hotkey Bar
var _action_dock_panel: PanelContainer = null
var _btn_spawn: Button = null
var _btn_pick: Button = null
var _btn_dup: Button = null
var _btn_snap: Button = null
var _btn_level: Button = null
var _btn_delete: Button = null
var _pc_hint_panel: PanelContainer = null
var _pc_hint_hb: HBoxContainer = null

# Mobile Controls
var _mobile_layer: Control = null
var _joystick: Control = null
var _mobile_right_pad: PanelContainer = null
var _btn_mob_up: PanelContainer = null
var _btn_mob_down: PanelContainer = null
var _btn_mob_rot_l: PanelContainer = null
var _btn_mob_rot_r: PanelContainer = null
var _btn_mob_step_l: Button = null
var _btn_mob_step_r: Button = null

# Right Scene Outliner Panel
var _outliner_panel: PanelContainer = null
var _outliner_title: Label = null
var _outliner_count_lbl: Label = null
var _btn_multi_toggle: Button = null
var _btn_sel_all: Button = null
var _btn_sel_clear: Button = null
var _outliner_list: VBoxContainer = null
var _outliner_footer: Label = null

# Left Spawn Palette Drawer
var _spawn_panel: PanelContainer = null
var _spawn_search: LineEdit = null
var _spawn_cat: String = "prop" # prop | trailer | vehicle | mod
var _spawn_cat_btns: Dictionary = {}
var _spawn_list: VBoxContainer = null
var _btn_batch_spawn: Button = null

# 3D Target Ring Marker
var _marker_mesh: MeshInstance3D = null
var _marker_mat: StandardMaterial3D = null
var _prev_physics_frozen: bool = false


func _init(m: Main) -> void:
	main = m


func open() -> void:
	if active or main.app_state != Main.AppState.PLAYING:
		return
	if main.mp_client != null and main.mp_client.in_room:
		main._show_hud_toast(Loc.t("World Editor is available in singleplayer", "Редактор мира доступен в одиночной игре"))
		return
	# Exit conflicting sandbox submodes cleanly
	if main.is_walking:
		main._exit_walk_mode()
	if main.move_vehicle_mode:
		main._exit_move_vehicle_mode(false)
	if main.camera_mode == Main.View.FREE:
		main._exit_freecam()
	if main.configurator_ui != null:
		main.configurator_ui.visible = false
	if main.radial_menu != null and main.radial_menu.visible:
		main._toggle_radial_menu(false)
	for p in [main.vehicle_panel, main.commands_panel, main.couplers_panel, main.dummies_panel, main.slowmo_dropdown, main.signals_dropdown]:
		if p != null:
			p.visible = false
	main._clear_all_touch_inputs()
	main.sim_node.set_throttle(0.0)
	main.sim_node.set_brake(0.0)
	main.sim_node.set_steering(0.0)

	_ensure_ui()
	_ensure_3d_marker()

	# Initialize editor camera nicely from current viewport camera
	if main.camera != null:
		_cam_pos = main.camera.global_position
		var fwd := -main.camera.global_transform.basis.z
		_cam_yaw = atan2(-fwd.x, -fwd.z)
		_cam_pitch = clampf(asin(clampf(fwd.y, -0.98, 0.98)), -1.42, 1.42)
		# Pull back slightly if sitting inside cockpit
		if main.camera_mode == Main.View.COCKPIT:
			_cam_pos += Vector3(sin(_cam_yaw) * 4.5, 2.2, cos(_cam_yaw) * 4.5)
			_cam_pitch = -0.35

	# Select current active player vehicle by default
	var cur_idx := clampi(main.sim_node.get_active_vehicle_index(), 0, maxi(0, main.player_vehicle_count() - 1))
	selected_ids.assign([cur_idx] if main.player_vehicle_count() > 0 else [])
	transform_mode = false
	fine_mode = false
	multi_select_mode = false
	_clear_inputs()

	# Pause physics on entry by default so player can safely build / load trailers!
	_prev_physics_frozen = main.physics_frozen
	main.physics_frozen = true
	main.sim_node.set_paused(true)
	if main.vehicle_audio != null:
		main.vehicle_audio.set_paused(true)

	_saved_hud_visible = main.hud_root.visible
	main.hud_root.visible = false
	_prev_quit_on_go_back = main.get_tree().quit_on_go_back
	main.get_tree().quit_on_go_back = false

	active = true
	root_ctrl.visible = true
	_spawn_panel.visible = false
	# On mobile, start with Outliner collapsed so BOTH left joystick and right rotate/lift pad are immediately visible!
	_outliner_panel.visible = not _use_mobile_controls()
	if _marker_mesh != null:
		_marker_mesh.visible = true
	_refresh_all_ui()
	_update_aim()


func close() -> void:
	if not active:
		return
	active = false
	_clear_inputs()
	if root_ctrl != null:
		root_ctrl.visible = false
	if _marker_mesh != null:
		_marker_mesh.visible = false
	main.get_tree().quit_on_go_back = _prev_quit_on_go_back
	# Restore focus to primary selected actor if valid
	_prune_selection()
	if not selected_ids.is_empty():
		var primary := selected_ids[0]
		if primary >= 0 and primary < main.player_vehicle_count():
			main.sim_node.set_active_vehicle(primary)
			main._sync_active_vehicle_settings(false)
	main.hud_root.visible = (main.app_state == Main.AppState.PLAYING)
	main.physics_frozen = _prev_physics_frozen
	main.sim_node.set_paused(main.physics_frozen or main.app_state != Main.AppState.PLAYING)
	if main.vehicle_audio != null:
		main.vehicle_audio.set_paused(main.physics_frozen or main.app_state != Main.AppState.PLAYING)
	main._update_status_pill_display()
	main._update_touch_controls_visibility()
	main._refresh_settings_labels()


func back() -> void:
	if not active:
		return
	if main.world_saves != null and main.world_saves.is_open():
		main.world_saves.close()
		return
	if _spawn_panel != null and _spawn_panel.visible:
		_spawn_panel.visible = false
		_refresh_all_ui()
		return
	if _use_mobile_controls() and _outliner_panel != null and _outliner_panel.visible:
		_outliner_panel.visible = false
		_refresh_all_ui()
		return
	close()


func _use_mobile_controls() -> bool:
	return (not main._is_desktop_platform()) or main.pc_show_touch_hud


func _clear_inputs() -> void:
	_look_touch_id = -999
	_look_mouse_down = false
	_look_mouse_btn = 0
	_look_drag_accum = 0.0
	_joy_touch_id = -999
	_hold_up = false
	_hold_down = false
	_hold_rot_l = false
	_hold_rot_r = false
	_hold_touches.clear()
	if _joystick != null and _joystick.has_method("release"):
		_joystick.release()


func _ensure_3d_marker() -> void:
	if _marker_mesh != null and is_instance_valid(_marker_mesh):
		return
	_marker_mesh = MeshInstance3D.new()
	_marker_mesh.name = "WorldEditorTargetMarker"
	var tm := TorusMesh.new()
	tm.inner_radius = 0.24
	tm.outer_radius = 0.34
	tm.rings = 24
	tm.ring_segments = 12
	_marker_mesh.mesh = tm
	_marker_mat = StandardMaterial3D.new()
	_marker_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_marker_mat.albedo_color = RixofUI.COL_ACCENT
	_marker_mat.no_depth_test = false
	_marker_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_marker_mesh.material_override = _marker_mat
	_marker_mesh.visible = false
	main.add_child(_marker_mesh)


# ----------------------------------------------------------------------------
# UI Construction (Matte Pill Studio Aesthetic — PC & Mobile Adaptive)
# ----------------------------------------------------------------------------
func _ensure_ui() -> void:
	if root_ctrl != null and is_instance_valid(root_ctrl):
		return
	root_ctrl = Control.new()
	root_ctrl.name = "WorldEditorRoot"
	root_ctrl.visible = false
	root_ctrl.set_anchors_preset(Control.PRESET_FULL_RECT)
	root_ctrl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root_ctrl.theme = RixofUI.get_theme()
	main.ui_layer.add_child(root_ctrl)

	# 1. Fullscreen 2D Canvas for Crosshair + Selection Brackets
	_canvas = Control.new()
	_canvas.name = "EditorCanvas"
	_canvas.set_anchors_preset(Control.PRESET_FULL_RECT)
	_canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_canvas.draw.connect(_draw_canvas)
	root_ctrl.add_child(_canvas)

	# 2. Safe-Inset Layout Margin
	var inset := MarginContainer.new()
	inset.name = "EditorInset"
	inset.set_anchors_preset(Control.PRESET_FULL_RECT)
	inset.mouse_filter = Control.MOUSE_FILTER_IGNORE
	inset.add_theme_constant_override("margin_left", 26)
	inset.add_theme_constant_override("margin_right", 26)
	inset.add_theme_constant_override("margin_top", 21)
	inset.add_theme_constant_override("margin_bottom", 21)
	root_ctrl.add_child(inset)

	var main_vb := VBoxContainer.new()
	main_vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	main_vb.add_theme_constant_override("separation", 10)
	inset.add_child(main_vb)

	# --- TOP BAR (3 floating matte capsules: Mode/Precision | Physics Freeze | Save/Objects/Exit) ---
	_top_bar = HBoxContainer.new()
	_top_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_top_bar.add_theme_constant_override("separation", 10)
	main_vb.add_child(_top_bar)

	# Top-Left: Mode segmented pill + Fine + Speed
	_top_left_pill = PanelContainer.new()
	_top_left_pill.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.92), 16, 6, 6, 5, 5))
	_top_bar.add_child(_top_left_pill)
	var tl_hb := HBoxContainer.new()
	tl_hb.add_theme_constant_override("separation", 5)
	_top_left_pill.add_child(tl_hb)

	_btn_mode_cam = _pill_btn("BtnEdCam", "CAMERA", "КАМЕРА", 36)
	_btn_mode_cam.pressed.connect(func(): set_transform_mode(false))
	tl_hb.add_child(_btn_mode_cam)

	_btn_mode_move = _pill_btn("BtnEdMove", "MOVE", "ДВИГАТЬ", 36)
	_btn_mode_move.pressed.connect(func(): set_transform_mode(true))
	tl_hb.add_child(_btn_mode_move)

	tl_hb.add_child(RixofUI.make_vsep(0.14))

	_btn_fine = _pill_btn("BtnEdFine", "FINE", "ТОЧНО", 36)
	_btn_fine.pressed.connect(func():
		fine_mode = not fine_mode
		_refresh_top_bar()
		_refresh_mobile_pad_highlights()
		_rebuild_pc_hints()
	)
	tl_hb.add_child(_btn_fine)

	_btn_speed = _pill_btn("BtnEdSpeed", "1×", "1×", 36)
	_btn_speed.custom_minimum_size.x = 52
	_btn_speed.pressed.connect(func():
		_cam_speed_idx = (_cam_speed_idx + 1) % CAM_SPEEDS.size()
		_refresh_top_bar()
	)
	tl_hb.add_child(_btn_speed)

	var sp1 := Control.new()
	sp1.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sp1.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_top_bar.add_child(sp1)

	# Top-Center: Physics Freeze / Live toggle
	_top_mid_pill = PanelContainer.new()
	_top_mid_pill.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.92), 16, 6, 6, 5, 5))
	_top_bar.add_child(_top_mid_pill)
	_btn_freeze = _pill_btn("BtnEdFreeze", "PHYSICS: PAUSED", "ФИЗИКА: ПАУЗА", 36)
	_btn_freeze.custom_minimum_size.x = 158
	_btn_freeze.pressed.connect(toggle_physics_freeze)
	_top_mid_pill.add_child(_btn_freeze)

	var sp2 := Control.new()
	sp2.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sp2.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_top_bar.add_child(sp2)

	# Top-Right: Save World | Objects Panel | Exit
	_top_right_pill = PanelContainer.new()
	_top_right_pill.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.92), 16, 6, 6, 5, 5))
	_top_bar.add_child(_top_right_pill)
	var tr_hb := HBoxContainer.new()
	tr_hb.add_theme_constant_override("separation", 5)
	_top_right_pill.add_child(tr_hb)

	_btn_save_world = _pill_btn("BtnEdSaveWorld", "SAVE WORLD", "СОХРАНИТЬ", 36)
	_btn_save_world.pressed.connect(_on_save_world_pressed)
	tr_hb.add_child(_btn_save_world)

	_btn_toggle_outliner = _pill_btn("BtnEdOutliner", "OBJECTS", "ОБЪЕКТЫ", 36)
	_btn_toggle_outliner.pressed.connect(toggle_outliner)
	tr_hb.add_child(_btn_toggle_outliner)

	_btn_exit = _pill_btn("BtnEdExit", "✕ EXIT", "✕ ВЫХОД", 36)
	_btn_exit.pressed.connect(close)
	tr_hb.add_child(_btn_exit)

	# --- MIDDLE WORKSPACE (Left Spawn Palette | Open 3D Viewport | Right Scene Outliner) ---
	var mid_hb := HBoxContainer.new()
	mid_hb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	mid_hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mid_hb.add_theme_constant_override("separation", 12)
	main_vb.add_child(mid_hb)

	_build_spawn_palette(mid_hb)

	var center_vp := Control.new()
	center_vp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	center_vp.size_flags_vertical = Control.SIZE_EXPAND_FILL
	center_vp.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mid_hb.add_child(center_vp)

	_build_outliner_panel(mid_hb)

	# --- BOTTOM ACTION DOCK + PC HOTKEY BAR ---
	var bot_vb := VBoxContainer.new()
	bot_vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bot_vb.add_theme_constant_override("separation", 6)
	main_vb.add_child(bot_vb)

	var dock_center := CenterContainer.new()
	dock_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bot_vb.add_child(dock_center)

	_action_dock_panel = PanelContainer.new()
	_action_dock_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.92), 18, 8, 8, 6, 6))
	dock_center.add_child(_action_dock_panel)

	var dock_hb := HBoxContainer.new()
	dock_hb.add_theme_constant_override("separation", 6)
	_action_dock_panel.add_child(dock_hb)

	_btn_spawn = _pill_btn("BtnEdSpawn", "+ SPAWN", "+ СОЗДАТЬ", 40)
	_btn_spawn.pressed.connect(toggle_spawn_palette)
	dock_hb.add_child(_btn_spawn)

	_btn_pick = _pill_btn("BtnEdPick", "SELECT", "ВЫБРАТЬ", 40)
	_btn_pick.pressed.connect(func(): select_aimed_actor(multi_select_mode))
	dock_hb.add_child(_btn_pick)

	_btn_dup = _pill_btn("BtnEdDuplicate", "DUPLICATE", "КОПИЯ", 40)
	_btn_dup.pressed.connect(duplicate_selected)
	dock_hb.add_child(_btn_dup)

	_btn_snap = _pill_btn("BtnEdSnap", "TO CROSSHAIR", "НА КРЕСТИК", 40)
	_btn_snap.pressed.connect(snap_selected_to_crosshair)
	dock_hb.add_child(_btn_snap)

	_btn_level = _pill_btn("BtnEdLevel", "LEVEL", "ВЫРОВНЯТЬ", 40)
	_btn_level.pressed.connect(level_selected)
	dock_hb.add_child(_btn_level)

	_btn_delete = _pill_btn("BtnEdDelete", "DELETE", "УДАЛИТЬ", 40)
	_btn_delete.pressed.connect(delete_selected)
	dock_hb.add_child(_btn_delete)

	# PC Bottom Hotkey Hints Capsule (hidden on Mobile!)
	var hint_center := CenterContainer.new()
	hint_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bot_vb.add_child(hint_center)

	_pc_hint_panel = PanelContainer.new()
	_pc_hint_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_pc_hint_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.84), 12, 12, 12, 5, 5))
	hint_center.add_child(_pc_hint_panel)

	_pc_hint_hb = HBoxContainer.new()
	_pc_hint_hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_pc_hint_hb.add_theme_constant_override("separation", 10)
	_pc_hint_panel.add_child(_pc_hint_hb)
	_rebuild_pc_hints()

	# --- MOBILE ERGONOMIC OVERLAY (Left Joystick + Right 2x2 Hold Pad) ---
	_build_mobile_controls(root_ctrl)


func _build_spawn_palette(parent: Control) -> void:
	_spawn_panel = PanelContainer.new()
	_spawn_panel.name = "EditorSpawnPalette"
	_spawn_panel.visible = false
	_spawn_panel.custom_minimum_size = Vector2(316, 0)
	_spawn_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_spawn_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.95), 18, 14, 14, 14, 12))
	parent.add_child(_spawn_panel)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 8)
	_spawn_panel.add_child(vb)

	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 6)
	vb.add_child(hdr)

	var title := Label.new()
	RixofUI.bind_loc(title, "SPAWN AT CROSSHAIR", "СОЗДАТЬ НА КРЕСТИКЕ")
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.add_theme_font_override("font", RixofUI.ui_bold_font())
	title.add_theme_font_size_override("font_size", 14)
	title.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	hdr.add_child(title)

	_btn_batch_spawn = _pill_btn("BtnEdBatchSpawn", "MULTI", "СЕРИЯ", 28)
	_btn_batch_spawn.tooltip_text = Loc.t("Keep palette open to stamp multiple items", "Не закрывать меню после создания")
	_btn_batch_spawn.pressed.connect(func():
		batch_spawn_mode = not batch_spawn_mode
		_refresh_spawn_header()
	)
	hdr.add_child(_btn_batch_spawn)

	var btn_close := _pill_btn("BtnEdSpawnClose", "✕", "✕", 28)
	btn_close.custom_minimum_size = Vector2(30, 28)
	btn_close.pressed.connect(func():
		_spawn_panel.visible = false
		_refresh_all_ui()
	)
	hdr.add_child(btn_close)

	_spawn_search = LineEdit.new()
	_spawn_search.name = "EditorSpawnSearch"
	_spawn_search.placeholder_text = Loc.t("Search props, trailers, cars...", "Поиск пропов, прицепов, авто...")
	_spawn_search.clear_button_enabled = true
	_spawn_search.custom_minimum_size = Vector2(0, 36)
	_spawn_search.add_theme_font_size_override("font_size", 13)
	RixofUI.style_input(_spawn_search)
	_spawn_search.text_changed.connect(func(_t: String): _rebuild_spawn_list())
	vb.add_child(_spawn_search)

	# 4 Category Tabs
	var cat_hb := HBoxContainer.new()
	cat_hb.add_theme_constant_override("separation", 4)
	vb.add_child(cat_hb)
	_spawn_cat_btns.clear()
	for spec in [
		["prop", "PROPS", "ГРУЗЫ"],
		["trailer", "TRAILERS", "ПРИЦЕПЫ"],
		["vehicle", "CARS", "АВТО"],
		["mod", "MODS", "МОДЫ"],
	]:
		var cb := _pill_btn("BtnEdCat_" + str(spec[0]), str(spec[1]), str(spec[2]), 32)
		cb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		cb.add_theme_font_size_override("font_size", 11)
		var cat_id := str(spec[0])
		cb.pressed.connect(func():
			_spawn_cat = cat_id
			_rebuild_spawn_list()
		)
		cat_hb.add_child(cb)
		_spawn_cat_btns[cat_id] = cb

	var sc := ScrollContainer.new()
	sc.name = "EditorSpawnScroll"
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	vb.add_child(sc)

	var pad := MarginContainer.new()
	pad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pad.add_theme_constant_override("margin_right", 6)
	sc.add_child(pad)

	_spawn_list = VBoxContainer.new()
	_spawn_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_spawn_list.add_theme_constant_override("separation", 6)
	pad.add_child(_spawn_list)


func _build_outliner_panel(parent: Control) -> void:
	_outliner_panel = PanelContainer.new()
	_outliner_panel.name = "EditorOutlinerPanel"
	_outliner_panel.custom_minimum_size = Vector2(276, 0)
	_outliner_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_outliner_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.94), 18, 14, 14, 14, 12))
	parent.add_child(_outliner_panel)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 8)
	_outliner_panel.add_child(vb)

	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 6)
	vb.add_child(hdr)

	_outliner_title = Label.new()
	RixofUI.bind_loc(_outliner_title, "SCENE OBJECTS", "ОБЪЕКТЫ В МИРЕ")
	_outliner_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_outliner_title.add_theme_font_override("font", RixofUI.ui_bold_font())
	_outliner_title.add_theme_font_size_override("font_size", 13)
	_outliner_title.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	hdr.add_child(_outliner_title)

	_outliner_count_lbl = Label.new()
	_outliner_count_lbl.text = "1 / 10"
	_outliner_count_lbl.add_theme_font_override("font", RixofUI.mono_bold_font())
	_outliner_count_lbl.add_theme_font_size_override("font_size", 12)
	_outliner_count_lbl.add_theme_color_override("font_color", RixofUI.accent_text())
	hdr.add_child(_outliner_count_lbl)

	var out_close := _pill_btn("BtnEdOutlinerClose", "✕", "✕", 28)
	out_close.custom_minimum_size = Vector2(30, 28)
	out_close.pressed.connect(func():
		_outliner_panel.visible = false
		_refresh_all_ui()
	)
	hdr.add_child(out_close)

	# Multi-select toolbar
	var sel_hb := HBoxContainer.new()
	sel_hb.add_theme_constant_override("separation", 5)
	vb.add_child(sel_hb)

	_btn_multi_toggle = _pill_btn("BtnEdMulti", "MULTI-SELECT", "МУЛЬТИВЫБОР", 30)
	_btn_multi_toggle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_multi_toggle.add_theme_font_size_override("font_size", 11)
	_btn_multi_toggle.pressed.connect(func():
		multi_select_mode = not multi_select_mode
		_refresh_outliner()
	)
	sel_hb.add_child(_btn_multi_toggle)

	_btn_sel_all = _pill_btn("BtnEdSelAll", "ALL", "ВСЕ", 30)
	_btn_sel_all.add_theme_font_size_override("font_size", 11)
	_btn_sel_all.pressed.connect(select_all_actors)
	sel_hb.add_child(_btn_sel_all)

	_btn_sel_clear = _pill_btn("BtnEdSelClear", "ONE", "ОДИН", 30)
	_btn_sel_clear.add_theme_font_size_override("font_size", 11)
	_btn_sel_clear.pressed.connect(func():
		if selected_ids.size() > 1:
			selected_ids.assign([selected_ids[0]])
			_refresh_outliner()
	)
	sel_hb.add_child(_btn_sel_clear)

	var sc := ScrollContainer.new()
	sc.name = "EditorOutlinerScroll"
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	vb.add_child(sc)

	var pad := MarginContainer.new()
	pad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pad.add_theme_constant_override("margin_right", 6)
	sc.add_child(pad)

	_outliner_list = VBoxContainer.new()
	_outliner_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_outliner_list.add_theme_constant_override("separation", 6)
	pad.add_child(_outliner_list)

	_outliner_footer = Label.new()
	_outliner_footer.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_outliner_footer.add_theme_font_size_override("font_size", 11)
	_outliner_footer.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	vb.add_child(_outliner_footer)


func _build_mobile_controls(parent: Control) -> void:
	_mobile_layer = Control.new()
	_mobile_layer.name = "EditorMobileControls"
	_mobile_layer.set_anchors_preset(Control.PRESET_FULL_RECT)
	_mobile_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(_mobile_layer)

	# Bottom-Left Virtual Stick (generous Velora + Android safe-area inset so thumbs never hit screen edges!)
	_joystick = TOUCH_WHEEL_JOY.new()
	_joystick.name = "EditorTouchJoystick"
	_joystick.anchor_left = 0.0
	_joystick.anchor_top = 1.0
	_joystick.anchor_right = 0.0
	_joystick.anchor_bottom = 1.0
	_joystick.custom_minimum_size = Vector2(176, 176)
	_joystick.label_text = Loc.t("FLY", "ПОЛЁТ")
	_mobile_layer.add_child(_joystick)

	# Bottom-Right Transform Pad (Continuous Rotate L/R + Quick ±90°/±15° Step + Lift Up/Down)
	_mobile_right_pad = PanelContainer.new()
	_mobile_right_pad.name = "EditorMobilePad"
	_mobile_right_pad.anchor_left = 1.0
	_mobile_right_pad.anchor_top = 1.0
	_mobile_right_pad.anchor_right = 1.0
	_mobile_right_pad.anchor_bottom = 1.0
	_mobile_right_pad.mouse_filter = Control.MOUSE_FILTER_STOP
	_mobile_right_pad.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.86), 16, 8, 8, 8, 8))
	_mobile_layer.add_child(_mobile_right_pad)
	_apply_mobile_safe_insets()

	var pad_vb := VBoxContainer.new()
	pad_vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	pad_vb.add_theme_constant_override("separation", 6)
	_mobile_right_pad.add_child(pad_vb)

	var rot_hb := HBoxContainer.new()
	rot_hb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	rot_hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rot_hb.add_theme_constant_override("separation", 6)
	pad_vb.add_child(rot_hb)

	_btn_mob_rot_l = _make_hold_pad("↺", "ROT L", "ВЛЕВО")
	_btn_mob_rot_r = _make_hold_pad("↻", "ROT R", "ВПРАВО")
	rot_hb.add_child(_btn_mob_rot_l)
	rot_hb.add_child(_btn_mob_rot_r)

	var step_hb := HBoxContainer.new()
	step_hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	step_hb.add_theme_constant_override("separation", 6)
	pad_vb.add_child(step_hb)

	_btn_mob_step_l = _pill_btn("BtnEdRotStepL", "↺ 90°", "↺ 90°", 30)
	_btn_mob_step_l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_mob_step_l.add_theme_font_override("font", RixofUI.mono_bold_font())
	_btn_mob_step_l.add_theme_font_size_override("font_size", 11)
	_btn_mob_step_l.pressed.connect(func(): rotate_selected_step(1.0))
	step_hb.add_child(_btn_mob_step_l)

	_btn_mob_step_r = _pill_btn("BtnEdRotStepR", "90° ↻", "90° ↻", 30)
	_btn_mob_step_r.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_mob_step_r.add_theme_font_override("font", RixofUI.mono_bold_font())
	_btn_mob_step_r.add_theme_font_size_override("font_size", 11)
	_btn_mob_step_r.pressed.connect(func(): rotate_selected_step(-1.0))
	step_hb.add_child(_btn_mob_step_r)

	var lift_hb := HBoxContainer.new()
	lift_hb.size_flags_vertical = Control.SIZE_EXPAND_FILL
	lift_hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lift_hb.add_theme_constant_override("separation", 6)
	pad_vb.add_child(lift_hb)

	_btn_mob_up = _make_hold_pad("▲", "UP", "ВЫШЕ")
	_btn_mob_down = _make_hold_pad("▼", "DOWN", "НИЖЕ")
	lift_hb.add_child(_btn_mob_up)
	lift_hb.add_child(_btn_mob_down)


func _apply_mobile_safe_insets() -> void:
	var safe_l := 0.0
	var safe_r := 0.0
	var safe_b := 0.0
	if OS.get_name() in ["Android", "iOS"]:
		var safe := DisplayServer.get_display_safe_area()
		var win_sz := DisplayServer.window_get_size()
		var vp_sz := main.get_viewport().get_visible_rect().size
		if win_sz.x > 0 and win_sz.y > 0 and safe.size.x > 0 and safe.size.y > 0 and vp_sz.x > 100.0 and vp_sz.y > 100.0:
			var sx := vp_sz.x / float(win_sz.x)
			var sy := vp_sz.y / float(win_sz.y)
			safe_l = maxf(0.0, float(safe.position.x) * sx)
			safe_r = maxf(0.0, float(win_sz.x - (safe.position.x + safe.size.x)) * sx)
			safe_b = maxf(0.0, float(win_sz.y - (safe.position.y + safe.size.y)) * sy)
	var edge_m := 62.0 + float(main.hud_edge_margin)
	var bot_m := 96.0 + safe_b + float(main.hud_edge_margin) * 0.5
	if _joystick != null:
		var jsz := 176.0
		_joystick.offset_left = edge_m + safe_l
		_joystick.offset_right = edge_m + safe_l + jsz
		_joystick.offset_bottom = -bot_m
		_joystick.offset_top = -(bot_m + jsz)
	if _mobile_right_pad != null:
		var pw := 192.0
		var ph := 176.0
		_mobile_right_pad.offset_right = -(edge_m + safe_r)
		_mobile_right_pad.offset_left = -(edge_m + safe_r + pw)
		_mobile_right_pad.offset_bottom = -bot_m
		_mobile_right_pad.offset_top = -(bot_m + ph)


func _make_hold_pad(glyph: String, sub_en: String, sub_ru: String) -> PanelContainer:
	var p := PanelContainer.new()
	p.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	p.size_flags_vertical = Control.SIZE_EXPAND_FILL
	p.mouse_filter = Control.MOUSE_FILTER_IGNORE
	p.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.96), 12, 6, 6, 4, 4))
	var vb := VBoxContainer.new()
	vb.alignment = BoxContainer.ALIGNMENT_CENTER
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_theme_constant_override("separation", 0)
	p.add_child(vb)
	var l1 := Label.new()
	l1.text = glyph
	l1.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l1.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l1.add_theme_font_override("font", RixofUI.ui_bold_font())
	l1.add_theme_font_size_override("font_size", 18)
	l1.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	vb.add_child(l1)
	var l2 := Label.new()
	RixofUI.bind_loc(l2, sub_en, sub_ru)
	l2.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l2.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l2.add_theme_font_size_override("font_size", 9)
	l2.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	vb.add_child(l2)
	return p


func _pill_btn(node_name: String, en: String, ru: String, h: int = 36) -> Button:
	var b := Button.new()
	b.name = node_name
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size = Vector2(0, h)
	b.clip_text = false
	b.add_theme_font_size_override("font_size", 12)
	RixofUI.bind_loc(b, en, ru)
	RixofUI.style_button(b, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 12, 6, false)
	return b


func _rebuild_pc_hints() -> void:
	if _pc_hint_hb == null:
		return
	for ch in _pc_hint_hb.get_children():
		_pc_hint_hb.remove_child(ch)
		ch.queue_free()
	var hints: Array = []
	var step_lbl := "±15°" if fine_mode else "±90°"
	if transform_mode:
		hints = [
			["WASD", Loc.t("Move Obj", "Двигать")],
			["Q / E", Loc.t("Rotate", "Поворот")],
			["Z / X", step_lbl],
			["R / F", Loc.t("Lift", "Выше/Ниже")],
			["ПКМ", "Осмотр"] if Loc.is_ru() else ["RMB", "Look"],
			["ЛКМ", "Выбор"] if Loc.is_ru() else ["LMB", "Select"],
			["B", Loc.t("Spawn", "Создать")],
			["V", Loc.t("Copy", "Копия")],
			["G", Loc.t("Snap", "На крестик")],
			["Tab", Loc.t("Camera", "Камера")],
			["J", Loc.t("Freeze", "Пауза")],
			["Del", Loc.t("Delete", "Удалить")],
		]
	else:
		hints = [
			["WASD", Loc.t("Fly", "Полёт")],
			["Q / E", Loc.t("Up / Down", "Выше/Ниже")],
			["Z / X", step_lbl],
			["ПКМ", "Осмотр"] if Loc.is_ru() else ["RMB", "Look"],
			["ЛКМ", "Выбор"] if Loc.is_ru() else ["LMB", "Select"],
			["B", Loc.t("Spawn", "Создать")],
			["V", Loc.t("Copy", "Копия")],
			["G", Loc.t("Snap", "На крестик")],
			["Tab", Loc.t("Move Mode", "Сдвиг")],
			["J", Loc.t("Freeze", "Пауза")],
			["L", Loc.t("Level", "Выровнять")],
			["Del", Loc.t("Delete", "Удалить")],
		]
	for item in hints:
		var pair := HBoxContainer.new()
		pair.mouse_filter = Control.MOUSE_FILTER_IGNORE
		pair.add_theme_constant_override("separation", 4)
		var cap := PanelContainer.new()
		cap.mouse_filter = Control.MOUSE_FILTER_IGNORE
		cap.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.98), 6, 6, 6, 2, 2))
		var kl := Label.new()
		kl.text = str(item[0])
		kl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		kl.add_theme_font_override("font", RixofUI.mono_bold_font())
		kl.add_theme_font_size_override("font_size", 10)
		kl.add_theme_color_override("font_color", RixofUI.accent_text())
		cap.add_child(kl)
		pair.add_child(cap)
		var dl := Label.new()
		dl.text = str(item[1])
		dl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		dl.add_theme_font_size_override("font_size", 11)
		dl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		pair.add_child(dl)
		_pc_hint_hb.add_child(pair)


# ----------------------------------------------------------------------------
# Actions: Spawn, Select, Multi-Select, Duplicate, Snap, Level, Delete, Save
# ----------------------------------------------------------------------------
func set_transform_mode(move_on: bool) -> void:
	transform_mode = move_on
	if _joystick != null:
		_joystick.label_text = Loc.t("MOVE", "СДВИГ") if transform_mode else Loc.t("FLY", "ПОЛЁТ")
		_joystick.queue_redraw()
	_rebuild_pc_hints()
	_refresh_top_bar()
	_refresh_mobile_pad_highlights()


func toggle_physics_freeze() -> void:
	main.physics_frozen = not main.physics_frozen
	main.sim_node.set_paused(main.physics_frozen)
	if main.vehicle_audio != null:
		main.vehicle_audio.set_paused(main.physics_frozen)
	_refresh_top_bar()


func toggle_spawn_palette() -> void:
	if _spawn_panel == null:
		return
	_spawn_panel.visible = not _spawn_panel.visible
	if _spawn_panel.visible and _use_mobile_controls() and _outliner_panel != null:
		_outliner_panel.visible = false
	_refresh_all_ui()


func toggle_outliner() -> void:
	if _outliner_panel == null:
		return
	_outliner_panel.visible = not _outliner_panel.visible
	if _outliner_panel.visible and _use_mobile_controls() and _spawn_panel != null:
		_spawn_panel.visible = false
	_refresh_all_ui()


func rotate_selected_step(dir_sign: float) -> void:
	_prune_selection()
	if selected_ids.is_empty():
		main._show_hud_toast(Loc.t("Select an object first", "Сначала выберите объект"))
		return
	var use_fine := fine_mode or (not _is_text_focused() and Input.is_key_pressed(KEY_SHIFT))
	var step_deg := 15.0 if use_fine else 90.0
	var dyaw := deg_to_rad(step_deg) * signf(dir_sign)
	_transform_selected(Vector3.ZERO, dyaw, false)


func _prune_selection() -> void:
	var n := main.player_vehicle_count()
	var cleaned: Array[int] = []
	for idx in selected_ids:
		if idx >= 0 and idx < n and not cleaned.has(idx):
			cleaned.append(idx)
	selected_ids = cleaned


func select_actor(actor_idx: int, additive: bool = false) -> void:
	var n := main.player_vehicle_count()
	if actor_idx < 0 or actor_idx >= n:
		return
	_prune_selection()
	if additive:
		if selected_ids.has(actor_idx):
			if selected_ids.size() > 1:
				selected_ids.erase(actor_idx)
		else:
			selected_ids.append(actor_idx)
	else:
		selected_ids.assign([actor_idx])
	main.sim_node.set_active_vehicle(actor_idx)
	_refresh_outliner()
	_refresh_action_dock()
	_refresh_mobile_pad_highlights()


func select_all_actors() -> void:
	selected_ids.clear()
	var n := main.player_vehicle_count()
	for i in range(n):
		selected_ids.append(i)
	_refresh_outliner()
	_refresh_action_dock()
	_refresh_mobile_pad_highlights()


func select_aimed_actor(additive: bool = false, silent_miss: bool = false) -> void:
	_update_aim()
	if _aim_actor_idx >= 0 and _aim_actor_idx < main.player_vehicle_count():
		select_actor(_aim_actor_idx, additive)
		var slot: Dictionary = main.vehicle_slots[_aim_actor_idx]
		main._show_hud_toast(Loc.t("Selected: %s", "Выбрано: %s") % str(slot.entry.get("label", "#%d" % (_aim_actor_idx + 1))))
	else:
		# Fallback: nearest player actor along aim ray within 2.4m radius
		var best := -1
		var best_d := 2.4
		if main.camera != null:
			var vp := main.get_viewport().get_visible_rect().size
			var ro := main.camera.project_ray_origin(vp * 0.5)
			var rd := main.camera.project_ray_normal(vp * 0.5)
			for i in range(main.player_vehicle_count()):
				var p := main.sim_node.get_vehicle_position_for(i)
				var t := maxf(0.0, (p - ro).dot(rd))
				var perp := (ro + rd * t).distance_to(p)
				if perp < best_d and t < 80.0:
					best_d = perp
					best = i
		if best >= 0:
			select_actor(best, additive)
			var bslot: Dictionary = main.vehicle_slots[best]
			main._show_hud_toast(Loc.t("Selected: %s", "Выбрано: %s") % str(bslot.entry.get("label", "#%d" % (best + 1))))
		elif not silent_miss:
			main._show_hud_toast(Loc.t("Aim crosshair at an object to select it", "Наведите крестик на объект для выбора"))


func _focus_actor(actor_idx: int) -> void:
	if actor_idx < 0 or actor_idx >= main.player_vehicle_count():
		return
	var p := main.sim_node.get_vehicle_position_for(actor_idx)
	var fwd := Vector3(-sin(_cam_yaw), 0.0, -cos(_cam_yaw)).normalized()
	_cam_pos = p - fwd * 5.2 + Vector3(0.0, 2.4, 0.0)
	_cam_pitch = -0.36
	select_actor(actor_idx, multi_select_mode)


func _find_catalog_indices_for_path(path: String) -> Array:
	for vi in range(main.VEHICLE_CATALOG.size()):
		var cfgs: Array = main.VEHICLE_CATALOG[vi].get("configs", [])
		for ci in range(cfgs.size()):
			if str(cfgs[ci].get("path", "")) == path:
				return [vi, ci]
	return [-1, -1]


func spawn_catalog_item(v_idx: int, c_idx: int) -> int:
	if main.player_vehicle_count() >= Main.MAX_VEHICLES:
		main._show_hud_toast(Loc.t("World object limit reached (%d / %d)", "Достигнут лимит объектов в мире (%d / %d)") % [main.player_vehicle_count(), Main.MAX_VEHICLES])
		return -1
	_update_aim()
	var pos := _aim_pos + Vector3(0.0, 0.08, 0.0) if _aim_valid else (_cam_pos + _cam_forward() * 6.0)
	var yaw := _cam_yaw
	var new_idx := _spawn_at_exact(v_idx, c_idx, pos, yaw)
	if new_idx >= 0:
		selected_ids.assign([new_idx])
		if not batch_spawn_mode and _spawn_panel != null:
			_spawn_panel.visible = false
		_refresh_all_ui()
		var entry: Dictionary = main.vehicle_slots[new_idx].entry
		main._show_hud_toast(Loc.t("Spawned: %s", "Создано: %s") % str(entry.get("label", "")))
	return new_idx


func _spawn_at_exact(v_idx: int, c_idx: int, pos: Vector3, yaw: float) -> int:
	var was_frozen := main.physics_frozen
	main._pending_spawn_at_freecam = true
	main._pending_spawn_pos = pos
	main._pending_spawn_yaw = yaw
	var ok := main._spawn_additional_vehicle(v_idx, c_idx, not was_frozen)
	if not ok:
		main._pending_spawn_at_freecam = false
		return -1
	var new_idx := main.player_vehicle_count() - 1
	main.physics_frozen = was_frozen
	main.sim_node.set_paused(was_frozen)
	if main.vehicle_audio != null:
		main.vehicle_audio.set_paused(was_frozen)
	main._update_all_vehicle_visuals()
	return new_idx


func duplicate_selected() -> Array[int]:
	_prune_selection()
	if selected_ids.is_empty():
		main._show_hud_toast(Loc.t("Select an object first", "Сначала выберите объект"))
		return []
	var avail := Main.MAX_VEHICLES - main.player_vehicle_count()
	if avail <= 0:
		main._show_hud_toast(Loc.t("World object limit reached (%d / %d)", "Достигнут лимит объектов (%d / %d)") % [main.player_vehicle_count(), Main.MAX_VEHICLES])
		return []

	_update_aim()
	var src_ids := selected_ids.duplicate()
	var pivot := _selection_pivot(src_ids)
	var cam_r := Vector3(cos(_cam_yaw), 0.0, -sin(_cam_yaw)).normalized()
	# If single object and crosshair aims at a valid surface within 35m (and >0.4m from source), stamp directly on crosshair!
	var dest_pivot := pivot + cam_r * 1.65
	if src_ids.size() == 1 and _aim_valid and _aim_dist < 35.0 and _aim_pos.distance_to(pivot) > 0.35:
		dest_pivot = _aim_pos + Vector3(0.0, 0.12, 0.0)

	var created: Array[int] = []
	for sid in src_ids:
		if main.player_vehicle_count() >= Main.MAX_VEHICLES:
			break
		if sid < 0 or sid >= main.vehicle_slots.size():
			continue
		var src_slot: Dictionary = main.vehicle_slots[sid]
		var entry: Dictionary = src_slot.get("entry", {})
		var pair := _find_catalog_indices_for_path(str(entry.get("path", "")))
		if pair[0] < 0:
			continue
		var src_pos := main.sim_node.get_vehicle_position_for(sid)
		var src_dir := main.sim_node.get_vehicle_direction_for(sid)
		var src_yaw := atan2(src_dir.z, -src_dir.x)
		var src_custom: Dictionary = (src_slot.get("custom", {}) as Dictionary).duplicate(true)
		var spawn_pos := dest_pivot + (src_pos - pivot)
		var new_idx := _spawn_at_exact(pair[0], pair[1], spawn_pos, src_yaw)
		if new_idx >= 0:
			if not src_custom.is_empty():
				main.apply_vehicle_custom_for(new_idx, src_custom)
			created.append(new_idx)

	if not created.is_empty():
		selected_ids = created
		main.sim_node.set_active_vehicle(created[0])
		main._update_all_vehicle_visuals()
		_refresh_all_ui()
		main._show_hud_toast(Loc.t("Duplicated: %d", "Создано копий: %d") % created.size())
	return created


func snap_selected_to_crosshair() -> void:
	_prune_selection()
	if selected_ids.is_empty():
		return
	# Raycast ignoring currently selected objects so you can aim THROUGH a crate right onto a trailer bed!
	var hit := _raycast_world(selected_ids)
	if not bool(hit.get("valid", false)):
		main._show_hud_toast(Loc.t("Aim at a surface (ground, trailer, prop)", "Наведите крестик на поверхность (земля, прицеп, груз)"))
		return
	var target: Vector3 = hit["pos"]
	var pivot := _selection_pivot(selected_ids)
	var min_y := INF
	for idx in selected_ids:
		# Measure the actual underside of each load, including its current tilt.
		var path := str(main.vehicle_slots[idx].entry.get("path", ""))
		if path.ends_with(".load"):
			for node: Vector3 in main.sim_node.get_grabbable_nodes_for(idx):
				min_y = minf(min_y, node.y - 0.04)
		else:
			min_y = minf(min_y, main.sim_node.get_vehicle_position_for(idx).y - 0.32)
	if not is_finite(min_y):
		return
	var delta := Vector3(target.x - pivot.x, target.y - min_y, target.z - pivot.z)
	_transform_selected(delta, 0.0, false)
	main._show_hud_toast(Loc.t("Placed at crosshair", "Перемещено на крестик"))


func level_selected() -> void:
	_prune_selection()
	if selected_ids.is_empty():
		return
	_transform_selected(Vector3.ZERO, 0.0, true)
	main._show_hud_toast(Loc.t("Levelled (%d)", "Выровнено (%d)") % selected_ids.size())


func delete_selected() -> void:
	_prune_selection()
	if selected_ids.is_empty():
		return
	var total := main.player_vehicle_count()
	if total <= 1:
		main._show_hud_toast(Loc.t("Cannot delete the last object in the world", "Нельзя удалить последний объект в мире"))
		return
	# Delete highest indices first so lower indices remain stable!
	var to_del := selected_ids.duplicate()
	to_del.sort()
	to_del.reverse()
	var deleted := 0
	for idx in to_del:
		if main.player_vehicle_count() <= 1:
			break
		if idx >= 0 and idx < main.player_vehicle_count():
			main.sim_node.set_active_vehicle(idx)
			if main._remove_active_vehicle():
				deleted += 1
	var rem := main.player_vehicle_count()
	selected_ids.assign([clampi(main.sim_node.get_active_vehicle_index(), 0, maxi(0, rem - 1))] if rem > 0 else [])
	_refresh_all_ui()
	if deleted > 0:
		main._show_hud_toast(Loc.t("Deleted: %d", "Удалено объектов: %d") % deleted)


func _on_save_world_pressed() -> void:
	if main.world_saves == null:
		return
	# Capture clean viewport preview without editor overlays momentarily? Or direct capture!
	root_ctrl.visible = false
	if _marker_mesh != null:
		_marker_mesh.visible = false
	main.world_saves.capture_preview()
	root_ctrl.visible = true
	if _marker_mesh != null:
		_marker_mesh.visible = true
	main.world_saves.open(true)


func _selection_pivot(ids: Array[int]) -> Vector3:
	if ids.is_empty():
		return Vector3.ZERO
	var acc := Vector3.ZERO
	var cnt := 0
	var n := main.player_vehicle_count()
	for idx in ids:
		if idx >= 0 and idx < n:
			acc += main.sim_node.get_vehicle_position_for(idx)
			cnt += 1
	return acc / float(maxi(1, cnt))


func _transform_selected(delta_pos: Vector3, delta_yaw: float, level_upright: bool) -> void:
	_prune_selection()
	if selected_ids.is_empty():
		return
	var pivot := _selection_pivot(selected_ids)
	var prev_active := main.sim_node.get_active_vehicle_index()
	for idx in selected_ids:
		var p_i := main.sim_node.get_vehicle_position_for(idx)
		var rel := p_i - pivot
		var rot_rel := rel.rotated(Vector3.UP, delta_yaw)
		var dpos := delta_pos + (rot_rel - rel)
		main.sim_node.set_active_vehicle(idx)
		main.sim_node.move_active_vehicle(dpos, delta_yaw, level_upright)
	if prev_active >= 0 and prev_active < main.player_vehicle_count():
		main.sim_node.set_active_vehicle(prev_active)
	main._update_all_vehicle_visuals()


# ----------------------------------------------------------------------------
# 3D Raycasting (Flexbodies + Terrain/Static Collision Surfaces)
# ----------------------------------------------------------------------------
func _cam_forward() -> Vector3:
	var b := Basis.from_euler(Vector3(_cam_pitch, _cam_yaw, 0.0), EULER_ORDER_YXZ)
	return -b.z


func _raycast_world(ignore_actors: Array[int] = []) -> Dictionary:
	if main.camera == null or main.sim_node == null:
		return {"valid": false}
	var vp := main.get_viewport().get_visible_rect().size
	var ro := main.camera.project_ray_origin(vp * 0.5)
	var rd := main.camera.project_ray_normal(vp * 0.5)

	var best_dist := 120.0
	var best_pos := Vector3.ZERO
	var best_norm := Vector3.UP
	var best_actor := -1
	var found := false

	# 1. Exact flexbody ray-triangle test against every player vehicle / trailer / prop!
	var pcount := main.player_vehicle_count()
	var empty_skip := PackedInt32Array()
	for idx in range(pcount):
		if ignore_actors.has(idx):
			continue
		var hit: Dictionary = main.sim_node.raycast_flexbodies_for(idx, ro, rd, best_dist, empty_skip)
		if not hit.is_empty():
			var d := float(hit.get("dist", 9999.0))
			if d > 0.25 and d < best_dist:
				best_dist = d
				best_pos = hit.get("pos", ro + rd * d)
				best_norm = (hit.get("normal", Vector3.UP) as Vector3).normalized()
				best_actor = idx
				found = true

	# 2. Terrain & static surface ray-march (with 6 binary-search refinements)
	var step := 2.0
	var max_t := minf(best_dist, 100.0)
	var prev_t := 0.5
	var t := 2.0
	while t <= max_t:
		var pt := ro + rd * t
		var sy: float = main.sim_node.get_surface_height_at(pt.x, pt.z, pt.y + 0.45)
		if pt.y <= sy + 0.08:
			var lo := prev_t
			var hi := t
			for _k in 6:
				var mid := (lo + hi) * 0.5
				var mp := ro + rd * mid
				var msy: float = main.sim_node.get_surface_height_at(mp.x, mp.z, mp.y + 0.45)
				if mp.y <= msy + 0.04:
					hi = mid
				else:
					lo = mid
			var hp := ro + rd * hi
			hp.y = main.sim_node.get_surface_height_at(hp.x, hp.z, hp.y + 0.45)
			if hi < best_dist:
				best_dist = hi
				best_pos = hp
				best_norm = Vector3.UP
				best_actor = -1
				found = true
			break
		prev_t = t
		t += step

	return {"valid": found, "pos": best_pos, "normal": best_norm, "dist": best_dist, "actor_idx": best_actor}


func _update_aim() -> void:
	var hit := _raycast_world()
	_aim_valid = bool(hit.get("valid", false))
	_aim_pos = hit.get("pos", _cam_pos + _cam_forward() * 8.0)
	_aim_normal = hit.get("normal", Vector3.UP)
	_aim_dist = float(hit.get("dist", 8.0))
	_aim_actor_idx = int(hit.get("actor_idx", -1))

	if _aim_valid:
		if _aim_actor_idx >= 0 and _aim_actor_idx < main.vehicle_slots.size():
			var nm := str(main.vehicle_slots[_aim_actor_idx].entry.get("label", "#%d" % (_aim_actor_idx + 1)))
			_aim_label = "%s · %.1f %s" % [nm, _aim_dist, Loc.t("m", "м")]
		else:
			_aim_label = "%s · %.1f %s" % [Loc.t("Surface", "Поверхность"), _aim_dist, Loc.t("m", "м")]
	else:
		_aim_label = ""

	if _marker_mesh != null:
		_marker_mesh.visible = active and _aim_valid
		if _marker_mesh.visible:
			var n := _aim_normal.normalized()
			if n.length_squared() < 0.1:
				n = Vector3.UP
			var up_ref := Vector3.FORWARD if absf(n.dot(Vector3.UP)) > 0.95 else Vector3.UP
			var right := up_ref.cross(n).normalized()
			var fwd := n.cross(right).normalized()
			_marker_mesh.global_transform = Transform3D(Basis(right, n, fwd), _aim_pos + n * 0.04)


# ----------------------------------------------------------------------------
# Frame Tick (Called from Main._process when editor.active == true)
# ----------------------------------------------------------------------------
func tick(delta: float) -> void:
	if not active:
		return
	var dt := clampf(delta, 0.001, 0.05)

	# 1. Gather directional input (PC keyboard + Mobile joystick + hold pads)
	var move_fwd := 0.0
	var move_right := 0.0
	var move_up := 0.0
	var rot_yaw := 0.0

	var typing := _is_text_focused()
	if not typing:
		if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP): move_fwd += 1.0
		if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN): move_fwd -= 1.0
		if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT): move_right += 1.0
		if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT): move_right -= 1.0
		if transform_mode:
			if Input.is_key_pressed(KEY_R): move_up += 1.0
			if Input.is_key_pressed(KEY_F): move_up -= 1.0
			if Input.is_key_pressed(KEY_Q): rot_yaw += 1.0
			if Input.is_key_pressed(KEY_E): rot_yaw -= 1.0
		else:
			if Input.is_key_pressed(KEY_E) or Input.is_key_pressed(KEY_R): move_up += 1.0
			if Input.is_key_pressed(KEY_Q) or Input.is_key_pressed(KEY_F): move_up -= 1.0

	if _joystick != null and _joystick.visible:
		var sv: Vector2 = _joystick.stick_vec
		if sv.length() > 0.08:
			move_right += sv.x
			move_fwd += sv.y
	if _hold_up: move_up += 1.0
	if _hold_down: move_up -= 1.0
	if _hold_rot_l: rot_yaw += 1.0
	if _hold_rot_r: rot_yaw -= 1.0

	var basis := Basis.from_euler(Vector3(_cam_pitch, _cam_yaw, 0.0), EULER_ORDER_YXZ)
	var boost := 2.2 if (not typing and Input.is_key_pressed(KEY_SHIFT) and not transform_mode) else 1.0
	var fine_mul := 0.25 if (fine_mode or (not typing and Input.is_key_pressed(KEY_SHIFT) and transform_mode)) else 1.0

	if transform_mode and not selected_ids.is_empty():
		# Move & Rotate selected object(s) relative to horizontal camera axes
		var h_fwd := Vector3(-basis.z.x, 0.0, -basis.z.z).normalized()
		var h_right := Vector3(basis.x.x, 0.0, basis.x.z).normalized()
		var spd := 7.0 * fine_mul
		var yspd := 4.0 * fine_mul
		var rspd := 1.45 * fine_mul
		var dpos := (h_fwd * move_fwd + h_right * move_right) * (spd * dt) + Vector3.UP * (move_up * yspd * dt)
		var dyaw := rot_yaw * rspd * dt
		if dpos.length_squared() > 1e-9 or absf(dyaw) > 1e-6:
			_transform_selected(dpos, dyaw, false)
	else:
		# Fly Editor Camera smoothly
		var spd: float = CAM_SPEEDS[_cam_speed_idx] * boost * (0.35 if fine_mode else 1.0)
		var fwd := -basis.z
		var right := basis.x
		_cam_pos += (fwd * move_fwd + right * move_right + Vector3.UP * move_up) * (spd * dt)
		var floor_y: float = main.sim_node.get_terrain_height_at(_cam_pos.x, _cam_pos.z) + 0.35
		if _cam_pos.y < floor_y:
			_cam_pos.y = floor_y
		# Allow rotating selected object(s) directly even in CAMERA mode (huge ergonomics win on mobile!)
		if absf(rot_yaw) > 1e-6 and not selected_ids.is_empty():
			var rspd := 1.45 * fine_mul
			_transform_selected(Vector3.ZERO, rot_yaw * rspd * dt, false)

	# 2. Apply Camera Transform
	if main.camera != null:
		main.camera.fov = 68.0
		main.camera.global_position = _cam_pos
		main.camera.global_basis = Basis.from_euler(Vector3(_cam_pitch, _cam_yaw, 0.0), EULER_ORDER_YXZ)

	# 3. Live physics step if player unpaused physics inside the Editor!
	if not main.physics_frozen and main.app_state == Main.AppState.PLAYING:
		main.sim_node.step_simulation(dt * main.time_scale)
		main._update_all_vehicle_visuals()

	main._update_terrain_chunk_lod()
	_update_aim()
	if _canvas != null:
		_canvas.queue_redraw()


# ----------------------------------------------------------------------------
# Input Handling (Takes over cleanly from Main._input while editor.active)
# ----------------------------------------------------------------------------
func _is_text_focused() -> bool:
	var fo := main.get_viewport().gui_get_focus_owner()
	return fo is LineEdit or fo is TextEdit


func _point_in_ui(pos: Vector2) -> bool:
	var panels: Array[Control] = [_top_left_pill, _top_mid_pill, _top_right_pill, _action_dock_panel, _outliner_panel, _spawn_panel]
	if _mobile_layer != null and _mobile_layer.visible:
		if _mobile_right_pad != null and _mobile_right_pad.visible:
			panels.append(_mobile_right_pad)
		if _joystick != null and _joystick.visible:
			panels.append(_joystick)
	for p in panels:
		if p != null and p.visible and p.get_global_rect().has_point(pos):
			return true
	return false


func _hit_mobile_pad(pos: Vector2) -> String:
	if not _use_mobile_controls() or _mobile_layer == null or not _mobile_layer.visible:
		return ""
	if _mobile_right_pad == null or not _mobile_right_pad.visible:
		return ""
	if _btn_mob_up != null and _btn_mob_up.get_global_rect().has_point(pos): return "up"
	if _btn_mob_down != null and _btn_mob_down.get_global_rect().has_point(pos): return "down"
	if _btn_mob_rot_l != null and _btn_mob_rot_l.get_global_rect().has_point(pos): return "rot_l"
	if _btn_mob_rot_r != null and _btn_mob_rot_r.get_global_rect().has_point(pos): return "rot_r"
	return ""


func _sync_holds_from_touches() -> void:
	_hold_up = false; _hold_down = false; _hold_rot_l = false; _hold_rot_r = false
	for v in _hold_touches.values():
		match str(v):
			"up": _hold_up = true
			"down": _hold_down = true
			"rot_l": _hold_rot_l = true
			"rot_r": _hold_rot_r = true
	_refresh_mobile_pad_highlights()


func _style_hold_pad(pad: PanelContainer, pressed: bool, dimmed: bool = false) -> void:
	if pad == null:
		return
	var bg := RixofUI.COL_ACCENT if pressed else RixofUI.card(0.98).lightened(0.06)
	pad.add_theme_stylebox_override("panel", RixofUI.box(bg, 12, 6, 6, 4, 4))
	pad.modulate.a = 0.45 if (dimmed and not pressed) else 1.0
	if pad.get_child_count() > 0:
		var vb := pad.get_child(0)
		if vb.get_child_count() >= 2:
			var l1 := vb.get_child(0) as Label
			var l2 := vb.get_child(1) as Label
			if l1 != null:
				l1.add_theme_color_override("font_color", RixofUI.COL_TEXT_DARK if pressed else RixofUI.COL_TEXT)
			if l2 != null:
				l2.add_theme_color_override("font_color", Color(RixofUI.COL_TEXT_DARK.r, RixofUI.COL_TEXT_DARK.g, RixofUI.COL_TEXT_DARK.b, 0.85) if pressed else RixofUI.COL_TEXT_MUTED)


func _refresh_mobile_pad_highlights() -> void:
	var no_sel := selected_ids.is_empty()
	_style_hold_pad(_btn_mob_rot_l, _hold_rot_l, no_sel)
	_style_hold_pad(_btn_mob_rot_r, _hold_rot_r, no_sel)
	_style_hold_pad(_btn_mob_up, _hold_up, transform_mode and no_sel)
	_style_hold_pad(_btn_mob_down, _hold_down, transform_mode and no_sel)
	var deg_s := "15°" if fine_mode else "90°"
	var step_bg := RixofUI.card(0.98).lightened(0.06)
	if _btn_mob_step_l != null:
		_btn_mob_step_l.text = "↺ %s" % deg_s
		_btn_mob_step_l.disabled = no_sel
		RixofUI.style_button(_btn_mob_step_l, step_bg, RixofUI.COL_ASPHALT_HOVER, 9, 4, 2, false)
	if _btn_mob_step_r != null:
		_btn_mob_step_r.text = "%s ↻" % deg_s
		_btn_mob_step_r.disabled = no_sel
		RixofUI.style_button(_btn_mob_step_r, step_bg, RixofUI.COL_ASPHALT_HOVER, 9, 4, 2, false)


func handle_input(event: InputEvent) -> bool:
	if not active:
		return false
	# Let WorldSaves modal handle its own input when open over the Editor!
	if main.world_saves != null and main.world_saves.is_open():
		return false

	# Keyboard shortcuts
	if event is InputEventKey:
		var ke := event as InputEventKey
		if ke.pressed and not ke.echo:
			if ke.keycode == KEY_ESCAPE:
				back()
				return true
			if _is_text_focused():
				return false
			match ke.keycode:
				KEY_F7:
					close()
					return true
				KEY_TAB:
					set_transform_mode(not transform_mode)
					return true
				KEY_B, KEY_N:
					toggle_spawn_palette()
					return true
				KEY_V:
					duplicate_selected()
					return true
				KEY_D:
					if ke.ctrl_pressed:
						duplicate_selected()
						return true
				KEY_G:
					snap_selected_to_crosshair()
					return true
				KEY_J, KEY_SPACE:
					toggle_physics_freeze()
					return true
				KEY_L:
					level_selected()
					return true
				KEY_DELETE, KEY_BACKSPACE:
					delete_selected()
					return true
				KEY_O:
					toggle_outliner()
					return true
				KEY_Z, KEY_BRACKETLEFT:
					rotate_selected_step(1.0)
					return true
				KEY_X, KEY_BRACKETRIGHT:
					rotate_selected_step(-1.0)
					return true
				KEY_F8:
					if main.world_saves != null:
						main.world_saves.quick_save()
					return true
		return false

	# Mobile Touch Handling
	if event is InputEventScreenTouch:
		var st := event as InputEventScreenTouch
		if st.pressed:
			if _use_mobile_controls() and _joystick != null and _joystick.visible and _joystick.get_global_rect().grow(22.0).has_point(st.position):
				_joy_touch_id = st.index
				_joystick.update_from_global_pos(st.position)
				return true
			var hold := _hit_mobile_pad(st.position)
			if not hold.is_empty():
				_hold_touches[st.index] = hold
				_sync_holds_from_touches()
				return true
			if _point_in_ui(st.position):
				return false # Let Godot GUI buttons process taps cleanly!
			if _look_touch_id == -999:
				_look_touch_id = st.index
				_look_drag_accum = 0.0
				return true
		else:
			if st.index == _joy_touch_id:
				_joy_touch_id = -999
				if _joystick != null:
					_joystick.release()
				return true
			if _hold_touches.has(st.index):
				_hold_touches.erase(st.index)
				_sync_holds_from_touches()
				return true
			if st.index == _look_touch_id:
				var was_tap := _look_drag_accum < 14.0
				_look_touch_id = -999
				if was_tap:
					select_aimed_actor(multi_select_mode, true)
				return true
		return false

	if event is InputEventScreenDrag:
		var sd := event as InputEventScreenDrag
		if sd.index == _joy_touch_id and _joystick != null:
			_joystick.update_from_global_pos(sd.position)
			return true
		if sd.index == _look_touch_id:
			_look_drag_accum += sd.relative.length()
			_cam_yaw -= sd.relative.x * 0.0052
			_cam_pitch = clampf(_cam_pitch - sd.relative.y * 0.0048, -1.45, 1.45)
			return true
		return false

	# PC Mouse Handling (ignore Android emulated touch mouse events!)
	if event is InputEventMouseButton and event.device != InputEvent.DEVICE_ID_EMULATION:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed and not _point_in_ui(mb.position):
			_cam_pos += _cam_forward() * (1.8 if not fine_mode else 0.5)
			return true
		if mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed and not _point_in_ui(mb.position):
			_cam_pos -= _cam_forward() * (1.8 if not fine_mode else 0.5)
			return true
		if mb.button_index in [MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_LEFT]:
			if mb.pressed:
				if _point_in_ui(mb.position):
					return false
				_look_mouse_down = true
				_look_mouse_btn = mb.button_index
				_look_drag_accum = 0.0
				return true
			else:
				if _look_mouse_down and mb.button_index == _look_mouse_btn:
					var was_click := (_look_mouse_btn == MOUSE_BUTTON_LEFT and _look_drag_accum < 8.0)
					_look_mouse_down = false
					_look_mouse_btn = 0
					if was_click:
						select_aimed_actor(multi_select_mode or Input.is_key_pressed(KEY_SHIFT))
					return true
		return false

	if event is InputEventMouseMotion and event.device != InputEvent.DEVICE_ID_EMULATION:
		var mm := event as InputEventMouseMotion
		if _look_mouse_down:
			_look_drag_accum += mm.relative.length()
			_cam_yaw -= mm.relative.x * 0.0046
			_cam_pitch = clampf(_cam_pitch - mm.relative.y * 0.0044, -1.45, 1.45)
			return true
		return false

	return false


# ----------------------------------------------------------------------------
# 2D Canvas Drawing: Crosshair + Aim Pill + 3D-Projected Multi-Select Brackets
# ----------------------------------------------------------------------------
func _draw_canvas() -> void:
	if not active or _canvas == null:
		return
	var sz := _canvas.size
	var c := sz * 0.5

	# 1. Selection Brackets around EVERY selected object in 3D space (two-pass: brackets first, then tags on top!)
	if main.camera != null:
		var n := main.player_vehicle_count()
		var font_b := RixofUI.ui_bold_font()
		var placed_tags: Array[Rect2] = []
		var tag_draw_queue: Array[Dictionary] = []
		for idx in selected_ids:
			if idx < 0 or idx >= n:
				continue
			var wp := main.sim_node.get_vehicle_position_for(idx)
			if main.camera.is_position_behind(wp):
				continue
			var sp := main.camera.unproject_position(wp)
			var dist := _cam_pos.distance_to(wp)
			var r := clampf(160.0 / maxf(dist, 2.2), 18.0, 56.0)
			var col := RixofUI.accent_text() if idx == selected_ids[0] else RixofUI.accent_text(0.85)
			var arm := minf(12.0, r * 0.45)
			# Pass 1: Draw 4 crisp corner brackets
			for sx in [-1.0, 1.0]:
				for sy in [-1.0, 1.0]:
					var corner := sp + Vector2(sx * r, sy * r)
					_canvas.draw_line(corner, corner + Vector2(-sx * arm, 0.0), col, 2.2, true)
					_canvas.draw_line(corner, corner + Vector2(0.0, -sy * arm), col, 2.2, true)
			# Queue name tag for Pass 2 so brackets NEVER slice through text!
			var raw_lbl := str(main.vehicle_slots[idx].entry.get("label", ""))
			if Loc.is_ru():
				raw_lbl = raw_lbl.replace(" kg", " кг").replace(" | ", " · ")
			var tag := "#%d %s" % [idx + 1, raw_lbl]
			if tag.length() > 24:
				tag = tag.substr(0, 22) + "…"
			var tw := font_b.get_string_size(tag, HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x + 14.0
			var tr := Rect2(sp.x - tw * 0.5, sp.y - r - 24.0, tw, 18.0)
			for _tries in range(8):
				var collided := false
				for prev_r in placed_tags:
					if tr.grow(2.0).intersects(prev_r):
						tr.position.y = prev_r.position.y - tr.size.y - 4.0
						collided = true
						break
				if not collided:
					break
			placed_tags.append(tr)
			tag_draw_queue.append({"rect": tr, "tag": tag, "col": col})

		# Shared Group Pivot marker when multiple objects are selected
		if selected_ids.size() > 1:
			var pv := _selection_pivot(selected_ids)
			if not main.camera.is_position_behind(pv):
				var psp := main.camera.unproject_position(pv)
				var pts := PackedVector2Array([
					psp + Vector2(0, -8), psp + Vector2(8, 0),
					psp + Vector2(0, 8), psp + Vector2(-8, 0), psp + Vector2(0, -8),
				])
				_canvas.draw_polyline(pts, COL_OK, 2.2, true)

		# Pass 2: Draw all de-overlapped name tag pills cleanly on top of all brackets!
		for td in tag_draw_queue:
			var tr: Rect2 = td["rect"]
			_canvas.draw_style_box(RixofUI.cached_box(RixofUI.graphite(0.90), 6, 0, 0, 0, 0), tr)
			_canvas.draw_string(font_b, Vector2(tr.position.x + 7.0, tr.position.y + 13.0), str(td["tag"]), HORIZONTAL_ALIGNMENT_LEFT, -1, 10, td["col"] as Color)

	# 2. Crisp Center Crosshair (+)
	var arm_in := 5.0
	var arm_out := 13.0
	var shadow := Color(0.0, 0.0, 0.0, 0.55)
	var fg := RixofUI.accent_text() if _aim_valid else Color(1.0, 1.0, 1.0, 0.85)
	for dir in [Vector2.LEFT, Vector2.RIGHT, Vector2.UP, Vector2.DOWN]:
		_canvas.draw_line(c + dir * arm_in, c + dir * arm_out, shadow, 3.8, true)
		_canvas.draw_line(c + dir * arm_in, c + dir * arm_out, fg, 2.0, true)
	if _aim_valid:
		_canvas.draw_circle(c, 2.4, fg)

	# 3. Subtle Aimed Surface / Object Tag beneath crosshair
	if not _aim_label.is_empty():
		var f := RixofUI.ui_bold_font()
		var w := f.get_string_size(_aim_label, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x + 16.0
		var rect := Rect2(c.x - w * 0.5, c.y + 20.0, w, 22.0)
		_canvas.draw_style_box(RixofUI.cached_box(RixofUI.graphite(0.84), 8, 0, 0, 0, 0), rect)
		var lcol := RixofUI.accent_text() if _aim_actor_idx >= 0 else RixofUI.COL_TEXT
		_canvas.draw_string(f, Vector2(rect.position.x + 8.0, rect.position.y + 15.0), _aim_label, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, lcol)


# ----------------------------------------------------------------------------
# UI Refresh & Theme Sync
# ----------------------------------------------------------------------------
func _refresh_all_ui() -> void:
	_prune_selection()
	var mob := _use_mobile_controls()
	_apply_mobile_safe_insets()
	if _mobile_layer != null:
		_mobile_layer.visible = mob
		if _joystick != null:
			_joystick.label_text = Loc.t("MOVE", "СДВИГ") if transform_mode else Loc.t("FLY", "ПОЛЁТ")
			_joystick.queue_redraw()
			var show_joy := mob and not (_spawn_panel != null and _spawn_panel.visible)
			_joystick.visible = show_joy
			if not show_joy and _joy_touch_id != -999:
				_joy_touch_id = -999
				_joystick.release()
		if _mobile_right_pad != null:
			var show_pad := mob and not (_outliner_panel != null and _outliner_panel.visible)
			_mobile_right_pad.visible = show_pad
			if not show_pad and not _hold_touches.is_empty():
				_hold_touches.clear()
				_sync_holds_from_touches()
	if _pc_hint_panel != null:
		_pc_hint_panel.visible = not mob
	_refresh_top_bar()
	_refresh_action_dock()
	_refresh_outliner()
	_refresh_mobile_pad_highlights()
	_rebuild_pc_hints()
	if _spawn_panel != null and _spawn_panel.visible:
		_rebuild_spawn_list()
		_refresh_spawn_header()


func _refresh_top_bar() -> void:
	if _btn_mode_cam == null:
		return
	RixofUI.style_pill_tab(_btn_mode_cam, not transform_mode, 10, 12, 6)
	RixofUI.style_pill_tab(_btn_mode_move, transform_mode, 10, 12, 6)
	RixofUI.style_pill_tab(_btn_fine, fine_mode, 10, 12, 6)
	_btn_speed.text = CAM_SPEED_LABELS[_cam_speed_idx]
	RixofUI.style_button(_btn_speed, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 10, 6, false)

	if main.physics_frozen:
		_btn_freeze.text = Loc.t("||  PHYSICS: PAUSED", "||  ФИЗИКА: ПАУЗА")
		RixofUI.style_accent_button(_btn_freeze, 10, 14, 6)
	else:
		_btn_freeze.text = Loc.t("●  PHYSICS: LIVE", "●  ФИЗИКА: ИДЁТ")
		RixofUI.style_button(_btn_freeze, COL_OK_BG, COL_OK_HOV, 10, 14, 6, false)
		_btn_freeze.add_theme_font_override("font", RixofUI.ui_bold_font())

	RixofUI.style_button(_btn_save_world, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 12, 6, false)
	var out_vis := _outliner_panel != null and _outliner_panel.visible
	_btn_toggle_outliner.text = Loc.t("OBJECTS (%d)", "ОБЪЕКТЫ (%d)") % main.player_vehicle_count()
	RixofUI.style_pill_tab(_btn_toggle_outliner, out_vis, 10, 12, 6)
	RixofUI.style_button(_btn_exit, Color(RixofUI.COL_RED.r, RixofUI.COL_RED.g, RixofUI.COL_RED.b, 0.20), Color(RixofUI.COL_RED.r, RixofUI.COL_RED.g, RixofUI.COL_RED.b, 0.34), 10, 12, 6, false)
	_btn_exit.add_theme_color_override("font_color", Color(1.0, 0.50, 0.48, 1.0))
	_btn_exit.add_theme_color_override("font_hover_color", Color(1.0, 0.62, 0.60, 1.0))


func _refresh_action_dock() -> void:
	if _btn_spawn == null:
		return
	var has_sel := not selected_ids.is_empty()
	RixofUI.style_accent_button(_btn_spawn, 12, 16, 8)
	for b in [_btn_pick, _btn_dup, _btn_snap, _btn_level]:
		RixofUI.style_button(b, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 12, 14, 8, false)
	_btn_dup.disabled = (not has_sel) or (main.player_vehicle_count() >= Main.MAX_VEHICLES)
	_btn_snap.disabled = not has_sel
	_btn_level.disabled = not has_sel
	_btn_delete.disabled = (not has_sel) or (main.player_vehicle_count() <= 1)
	RixofUI.style_button(_btn_delete, RixofUI.card(0.98), Color(RixofUI.COL_RED.r, RixofUI.COL_RED.g, RixofUI.COL_RED.b, 0.28), 12, 14, 8, false)
	_btn_delete.add_theme_color_override("font_color", Color(1.0, 0.48, 0.46, 1.0))
	_btn_delete.add_theme_color_override("font_hover_color", Color(1.0, 0.60, 0.58, 1.0))


func _refresh_spawn_header() -> void:
	if _btn_batch_spawn != null:
		RixofUI.style_pill_tab(_btn_batch_spawn, batch_spawn_mode, 8, 10, 4)


func _rebuild_spawn_list() -> void:
	if _spawn_list == null:
		return
	for cat_id in _spawn_cat_btns.keys():
		RixofUI.style_pill_tab(_spawn_cat_btns[cat_id], cat_id == _spawn_cat, 9, 6, 4)
	for ch in _spawn_list.get_children():
		_spawn_list.remove_child(ch)
		ch.queue_free()

	var q := _spawn_search.text.strip_edges().to_lower() if _spawn_search != null else ""
	var shown := 0
	for vi in range(main.VEHICLE_CATALOG.size()):
		var fam: Dictionary = main.VEHICLE_CATALOG[vi]
		var is_mod := bool(fam.get("is_user_mod", false))
		var fam_cat := str(fam.get("category", "vehicle"))
		var cfgs: Array = fam.get("configs", [])
		for ci in range(cfgs.size()):
			var cfg: Dictionary = cfgs[ci]
			var c_cat := str(cfg.get("category", fam_cat))
			if _spawn_cat == "mod":
				if not is_mod:
					continue
			else:
				if is_mod:
					continue
				if c_cat != _spawn_cat:
					continue
			var cname := str(cfg.get("label", fam.get("label", "")))
			var hay := (cname + " " + str(fam.get("label", "")) + " " + str(cfg.get("id", ""))).to_lower()
			if not q.is_empty() and hay.find(q) == -1:
				continue

			var row := PanelContainer.new()
			row.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.98), 11, 10, 8, 8, 8))
			var hb := HBoxContainer.new()
			hb.add_theme_constant_override("separation", 8)
			row.add_child(hb)

			var info_vb := VBoxContainer.new()
			info_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			info_vb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			info_vb.add_theme_constant_override("separation", 1)
			hb.add_child(info_vb)

			var nl := Label.new()
			var disp_name := cname.replace(" | ", " · ")
			if Loc.is_ru():
				disp_name = disp_name.replace(" kg", " кг")
			nl.text = disp_name
			nl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			nl.add_theme_font_override("font", RixofUI.ui_bold_font())
			nl.add_theme_font_size_override("font_size", 12)
			nl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
			info_vb.add_child(nl)

			var mass := int(cfg.get("approx_mass_kg", 0))
			var low_nm := cname.to_lower()
			var has_wt_in_name := low_nm.find("kg") != -1 or low_nm.find("кг") != -1
			var sub_s := ""
			if c_cat == "prop":
				if has_wt_in_name:
					sub_s = str(fam.get("label", Loc.t("Cargo Prop", "Груз / Проп")))
				elif mass > 0:
					sub_s = "%d %s" % [mass, Loc.t("kg", "кг")]
			elif mass > 0:
				sub_s = "%d %s" % [mass, Loc.t("kg", "кг")]
			else:
				sub_s = str(cfg.get("drivetrain", ""))
			if not sub_s.is_empty():
				var sl := Label.new()
				sl.text = sub_s
				sl.add_theme_font_override("font", RixofUI.mono_font())
				sl.add_theme_font_size_override("font_size", 10)
				sl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
				info_vb.add_child(sl)

			var add_btn := Button.new()
			add_btn.focus_mode = Control.FOCUS_NONE
			add_btn.text = "+"
			add_btn.custom_minimum_size = Vector2(36, 34)
			add_btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			add_btn.add_theme_font_size_override("font_size", 17)
			RixofUI.style_accent_button(add_btn, 9, 8, 2)
			var cap_vi := vi
			var cap_ci := ci
			add_btn.pressed.connect(func(): spawn_catalog_item(cap_vi, cap_ci))
			hb.add_child(add_btn)

			_spawn_list.add_child(row)
			shown += 1

	if shown == 0:
		var empty := Label.new()
		empty.text = Loc.t("Nothing found in this category.", "В этой категории пока ничего нет.")
		empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		empty.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		empty.add_theme_font_size_override("font_size", 12)
		empty.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		_spawn_list.add_child(empty)


func _refresh_outliner() -> void:
	if _outliner_list == null:
		return
	_prune_selection()
	var n := main.player_vehicle_count()
	if _outliner_count_lbl != null:
		_outliner_count_lbl.text = "%d / %d" % [n, Main.MAX_VEHICLES]
		_outliner_count_lbl.add_theme_color_override("font_color", RixofUI.accent_text())
	if _btn_multi_toggle != null:
		RixofUI.style_pill_tab(_btn_multi_toggle, multi_select_mode, 9, 8, 4)
	if _btn_sel_all != null:
		RixofUI.style_button(_btn_sel_all, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 9, 8, 4, false)
	if _btn_sel_clear != null:
		RixofUI.style_button(_btn_sel_clear, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 9, 8, 4, false)

	for ch in _outliner_list.get_children():
		_outliner_list.remove_child(ch)
		ch.queue_free()

	for idx in range(n):
		if idx >= main.vehicle_slots.size():
			break
		var entry: Dictionary = main.vehicle_slots[idx].get("entry", {})
		var label := str(entry.get("label", "Object #%d" % (idx + 1)))
		if Loc.is_ru():
			label = label.replace(" kg", " кг").replace(" | ", " · ")
		var cat := str(entry.get("category", "vehicle"))
		var cat_ru := Loc.t("PROP", "ГРУЗ") if cat == "prop" else (Loc.t("TRAILER", "ПРИЦЕП") if cat == "trailer" else Loc.t("CAR", "АВТО"))
		var is_sel := selected_ids.has(idx)

		var row := PanelContainer.new()
		var bg := Color(RixofUI.COL_ACCENT.r, RixofUI.COL_ACCENT.g, RixofUI.COL_ACCENT.b, 0.18) if is_sel else RixofUI.card(0.98)
		row.add_theme_stylebox_override("panel", RixofUI.box(bg, 11, 8, 8, 6, 6))
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 6)
		row.add_child(hb)

		# Checkbox / Multi-select pill
		var chk := Button.new()
		chk.name = "BtnOutlinerCheck_%d" % idx
		chk.focus_mode = Control.FOCUS_NONE
		chk.text = "✓" if is_sel else ""
		chk.custom_minimum_size = Vector2(28, 28)
		chk.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		chk.add_theme_font_size_override("font_size", 13)
		if is_sel:
			RixofUI.style_accent_button(chk, 8, 4, 2)
		else:
			RixofUI.style_button(chk, RixofUI.asphalt(0.98).lightened(0.09), RixofUI.COL_ASPHALT_HOVER, 8, 4, 2, false)
		var cap_idx := idx
		chk.pressed.connect(func(): select_actor(cap_idx, true))
		hb.add_child(chk)

		# Clickable object title button
		var name_btn := Button.new()
		name_btn.name = "BtnOutlinerItem_%d" % idx
		name_btn.focus_mode = Control.FOCUS_NONE
		name_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		name_btn.clip_text = true
		name_btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		name_btn.custom_minimum_size = Vector2(0, 32)
		name_btn.text = "%d. %s" % [idx + 1, label]
		name_btn.add_theme_font_size_override("font_size", 12)
		RixofUI.style_button(name_btn, Color(0, 0, 0, 0), RixofUI.COL_ASPHALT_HOVER, 8, 6, 4, false)
		if is_sel:
			name_btn.add_theme_font_override("font", RixofUI.ui_bold_font())
			name_btn.add_theme_color_override("font_color", RixofUI.accent_text())
		name_btn.pressed.connect(func(): select_actor(cap_idx, multi_select_mode))
		hb.add_child(name_btn)

		# Focus camera button
		var foc := Button.new()
		foc.name = "BtnOutlinerFocus_%d" % idx
		foc.focus_mode = Control.FOCUS_NONE
		foc.text = "◎"
		foc.tooltip_text = Loc.t("Fly camera to object", "Подлететь к объекту")
		foc.custom_minimum_size = Vector2(30, 30)
		foc.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		foc.add_theme_font_size_override("font_size", 13)
		RixofUI.style_button(foc, RixofUI.asphalt(0.96), RixofUI.COL_ASPHALT_HOVER, 8, 4, 2, false)
		foc.pressed.connect(func(): _focus_actor(cap_idx))
		hb.add_child(foc)

		# Tiny type badge tooltip
		name_btn.tooltip_text = "%s · %s" % [cat_ru, label]
		_outliner_list.add_child(row)

	if _outliner_footer != null:
		if selected_ids.size() > 1:
			_outliner_footer.text = Loc.t("Group selected: %d objects (move, rotate & duplicate together!)", "Выбрана группа: %d шт. (двигайте, вращайте и копируйте вместе!)") % selected_ids.size()
			_outliner_footer.add_theme_color_override("font_color", COL_OK)
		elif selected_ids.size() == 1:
			_outliner_footer.text = Loc.t("Tip: tap ✓ checkboxes to move multiple objects together.", "Совет: отмечайте ✓ чтобы двигать и копировать несколько объектов сразу.")
			_outliner_footer.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		else:
			_outliner_footer.text = Loc.t("No object selected.", "Объект не выбран.")
			_outliner_footer.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	_refresh_top_bar()
	_refresh_action_dock()


func refresh_theme() -> void:
	if root_ctrl == null:
		return
	root_ctrl.theme = RixofUI.get_theme()
	for p in [_top_left_pill, _top_mid_pill, _top_right_pill]:
		if p != null:
			p.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.92), 16, 6, 6, 5, 5))
	if _action_dock_panel != null:
		_action_dock_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.92), 18, 8, 8, 6, 6))
	if _pc_hint_panel != null:
		_pc_hint_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.84), 12, 12, 12, 5, 5))
	if _outliner_panel != null:
		_outliner_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.94), 18, 14, 14, 14, 12))
	if _spawn_panel != null:
		_spawn_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.95), 18, 14, 14, 14, 12))
	if _spawn_search != null:
		RixofUI.style_input(_spawn_search)
	if _marker_mat != null:
		_marker_mat.albedo_color = RixofUI.COL_ACCENT
	if _outliner_count_lbl != null:
		_outliner_count_lbl.add_theme_color_override("font_color", RixofUI.accent_text())
	if _mobile_right_pad != null:
		_mobile_right_pad.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.86), 16, 8, 8, 8, 8))
	_refresh_mobile_pad_highlights()
	_rebuild_pc_hints()
	if active:
		_refresh_all_ui()
		if _canvas != null:
			_canvas.queue_redraw()
