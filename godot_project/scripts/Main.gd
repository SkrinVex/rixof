extends Node3D

const VEHICLE_CATALOG := [
	{
		"label": "DAF Semi Truck (Official)",
		"path": "res://assets/vehicles/b6b0UID-semi.truck",
		"cam_dist": 10.5,
		"cam_height": 3.4
	},
	{
		"label": "RVI Agora S Bus (Official)",
		"path": "res://assets/vehicles/95bbUID-agoras.truck",
		"cam_dist": 13.5,
		"cam_height": 3.8
	},
	{
		"label": "RoR 4x4 Offroad Buggy",
		"path": "res://assets/vehicles/ror_offroad.truck",
		"cam_dist": 6.8,
		"cam_height": 2.3
	}
]

const CAMERA_MODES := ["Chase Orbit", "Close Cab", "Suspension View", "Free Orbit"]
const OVERLAY_MODES := ["All + Stress", "Shocks & Hydros", "Hidden"]

enum AppState { MENU, SETTINGS, PLAYING, PAUSED }

@onready var sim_node: RoRSimulationNode = $RoRSimulationNode
@onready var camera: Camera3D = $Camera3D
@onready var terrain_mesh_inst: MeshInstance3D = $TerrainMesh
@onready var obstacles_root: Node3D = $ObstaclesRoot
@onready var body_mesh_inst: MeshInstance3D = $VehicleBodyMesh
@onready var wheel_mesh_inst: MeshInstance3D = $VehicleWheelMesh
@onready var beam_mesh_inst: MeshInstance3D = $VehicleBeamMesh

# UI References
@onready var ui_layer: CanvasLayer = $UILayer
@onready var main_menu_panel: PanelContainer = $UILayer/MainMenuPanel
@onready var settings_panel: PanelContainer = $UILayer/SettingsPanel
@onready var pause_panel: PanelContainer = $UILayer/PausePanel
@onready var hud_root: Control = $UILayer/HUDRoot

@onready var telemetry_label: Label = $UILayer/HUDRoot/TopBar/HBox/TelemetryLabel
@onready var cam_btn: Button = $UILayer/HUDRoot/TopBar/HBox/BtnCam
@onready var reset_btn: Button = $UILayer/HUDRoot/TopBar/HBox/BtnReset
@onready var pause_btn: Button = $UILayer/HUDRoot/TopBar/HBox/BtnPause
@onready var menu_btn: Button = $UILayer/HUDRoot/TopBar/HBox/BtnMenu

@onready var btn_steer_left: Control = $UILayer/HUDRoot/BottomControls/LeftPad/BtnSteerLeft
@onready var btn_steer_right: Control = $UILayer/HUDRoot/BottomControls/LeftPad/BtnSteerRight
@onready var btn_gas: Control = $UILayer/HUDRoot/BottomControls/RightPad/BtnGas
@onready var btn_brake: Control = $UILayer/HUDRoot/BottomControls/RightPad/BtnBrake
@onready var btn_reverse: Control = $UILayer/HUDRoot/BottomControls/RightPad/BtnReverse
@onready var btn_gear_up: Button = $UILayer/HUDRoot/BottomControls/RightPad/ManualGears/BtnGearUp
@onready var btn_gear_down: Button = $UILayer/HUDRoot/BottomControls/RightPad/ManualGears/BtnGearDown
@onready var manual_gears_box: Control = $UILayer/HUDRoot/BottomControls/RightPad/ManualGears

# Settings widgets
@onready var btn_vehicle_cycle: Button = $UILayer/SettingsPanel/VBox/BtnVehicle
@onready var btn_sens_down: Button = $UILayer/SettingsPanel/VBox/SensRow/BtnSensDown
@onready var sens_val_label: Label = $UILayer/SettingsPanel/VBox/SensRow/LblSensVal
@onready var btn_sens_up: Button = $UILayer/SettingsPanel/VBox/SensRow/BtnSensUp
@onready var btn_gearbox_mode: Button = $UILayer/SettingsPanel/VBox/BtnGearbox
@onready var btn_beam_mode: Button = $UILayer/SettingsPanel/VBox/BtnBeamOverlay
@onready var settings_back_btn: Button = $UILayer/SettingsPanel/VBox/BtnBack

var app_state: AppState = AppState.MENU
var settings_return_state: AppState = AppState.MENU
var selected_vehicle_idx: int = 0
var steering_sensitivity: float = 1.0
var gearbox_mode: int = 0 # 0=AUTO, 2=MANUAL
var overlay_mode: int = 0
var camera_mode: int = 0

var cam_orbit_yaw: float = 0.0
var cam_orbit_pitch: float = 0.22
var cam_orbit_dist: float = 10.5
var smoothed_cam_target: Vector3 = Vector3.ZERO
var smoothed_cam_dir: Vector3 = Vector3(-1, 0, 0)

# Multi-touch state: touch pointer index -> action string ("left", "right", "gas", "brake", "orbit")
var active_touches: Dictionary = {}
var is_reverse_engaged: bool = false
var last_frame_time_ms: float = 0.0

func _read_asset_text(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_warning("Missing asset: " + path)
		return ""
	return f.get_as_text()

func _make_flat_style(bg: Color, radius: int = 4) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.set_corner_radius_all(radius)
	sb.set_border_width_all(0)
	sb.content_margin_left = 12
	sb.content_margin_right = 12
	sb.content_margin_top = 8
	sb.content_margin_bottom = 8
	return sb

func _style_button(btn: Button, normal_col: Color, active_col: Color) -> void:
	btn.add_theme_stylebox_override("normal", _make_flat_style(normal_col))
	btn.add_theme_stylebox_override("hover", _make_flat_style(active_col))
	btn.add_theme_stylebox_override("pressed", _make_flat_style(active_col))
	btn.add_theme_stylebox_override("focus", _make_flat_style(normal_col))
	btn.add_theme_color_override("font_color", Color(0.90, 0.92, 0.94))
	btn.add_theme_color_override("font_hover_color", Color(1.0, 1.0, 1.0))
	btn.add_theme_color_override("font_pressed_color", Color(1.0, 1.0, 1.0))

func _setup_ui_theme() -> void:
	var panel_bg := Color(0.08, 0.09, 0.11, 0.94)
	var btn_bg := Color(0.16, 0.19, 0.23, 0.95)
	var btn_active := Color(0.24, 0.29, 0.36, 1.0)

	main_menu_panel.add_theme_stylebox_override("panel", _make_flat_style(panel_bg, 6))
	settings_panel.add_theme_stylebox_override("panel", _make_flat_style(panel_bg, 6))
	pause_panel.add_theme_stylebox_override("panel", _make_flat_style(panel_bg, 6))
	$UILayer/HUDRoot/TopBar.add_theme_stylebox_override("panel", _make_flat_style(Color(0.07, 0.08, 0.10, 0.85), 0))

	for b in [
		$UILayer/MainMenuPanel/VBox/BtnPlay,
		$UILayer/MainMenuPanel/VBox/BtnSettings,
		$UILayer/MainMenuPanel/VBox/BtnExit,
		btn_vehicle_cycle, btn_sens_down, btn_sens_up, btn_gearbox_mode, btn_beam_mode, settings_back_btn,
		$UILayer/PausePanel/VBox/BtnResume,
		$UILayer/PausePanel/VBox/BtnPauseReset,
		$UILayer/PausePanel/VBox/BtnPauseSettings,
		$UILayer/PausePanel/VBox/BtnPauseMenu,
		cam_btn, reset_btn, pause_btn, menu_btn,
		btn_gear_up, btn_gear_down
	]:
		_style_button(b, btn_bg, btn_active)

	for pad in [btn_steer_left, btn_steer_right, btn_gas, btn_brake, btn_reverse]:
		if pad is PanelContainer:
			pad.add_theme_stylebox_override("panel", _make_flat_style(Color(0.14, 0.17, 0.21, 0.82), 6))

func _setup_materials() -> void:
	var terrain_mat := StandardMaterial3D.new()
	terrain_mat.vertex_color_use_as_albedo = true
	terrain_mat.roughness = 0.85
	terrain_mesh_inst.material_override = terrain_mat

	var body_mat := StandardMaterial3D.new()
	body_mat.vertex_color_use_as_albedo = true
	body_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	body_mat.roughness = 0.55
	body_mat.metallic = 0.2
	body_mesh_inst.material_override = body_mat

	var wheel_mat := StandardMaterial3D.new()
	wheel_mat.vertex_color_use_as_albedo = true
	wheel_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	wheel_mat.roughness = 0.85
	wheel_mesh_inst.material_override = wheel_mat

	var beam_mat := StandardMaterial3D.new()
	beam_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	beam_mat.vertex_color_use_as_albedo = true
	beam_mesh_inst.material_override = beam_mat

func _build_obstacles() -> void:
	for c in obstacles_root.get_children():
		c.queue_free()
	var obs_mat := StandardMaterial3D.new()
	obs_mat.albedo_color = Color(0.50, 0.52, 0.55)
	obs_mat.roughness = 0.9

	var boxes: Array = sim_node.get_obstacle_boxes()
	for b in boxes:
		var mi := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = b["size"]
		mi.mesh = bm
		mi.position = b["center"]
		mi.material_override = obs_mat
		obstacles_root.add_child(mi)

func _load_selected_vehicle() -> void:
	var entry: Dictionary = VEHICLE_CATALOG[selected_vehicle_idx]
	var truck_text := _read_asset_text(entry["path"])
	if truck_text.is_empty():
		return
	sim_node.load_vehicle_from_text(truck_text, entry["path"], Vector3.ZERO)
	sim_node.set_steering_sensitivity(steering_sensitivity)
	sim_node.set_gearbox_mode(gearbox_mode)
	sim_node.set_beam_overlay_mode(overlay_mode)
	is_reverse_engaged = false
	cam_orbit_dist = entry["cam_dist"]
	smoothed_cam_target = sim_node.get_vehicle_position()
	smoothed_cam_dir = sim_node.get_vehicle_direction()
	sim_node.update_vehicle_meshes(body_mesh_inst, wheel_mesh_inst, beam_mesh_inst)
	_refresh_settings_labels()

func _ready() -> void:
	_setup_ui_theme()
	_setup_materials()

	var gm_cfg := _read_asset_text("res://assets/config/simple2_groundmodel.cfg")
	var tq_cfg := _read_asset_text("res://assets/config/torque_models.cfg")
	var in_cfg := _read_asset_text("res://assets/config/inertia_models.cfg")
	sim_node.init_world(gm_cfg, tq_cfg, in_cfg)

	terrain_mesh_inst.mesh = sim_node.build_terrain_mesh()
	_build_obstacles()
	_load_selected_vehicle()

	# Settle 0.35s for crisp initial menu backdrop preview
	sim_node.step_exact_substeps(700)
	sim_node.update_vehicle_meshes(body_mesh_inst, wheel_mesh_inst, beam_mesh_inst)
	_update_camera(1.0)

	_connect_signals()
	_set_app_state(AppState.MENU)

func _connect_signals() -> void:
	$UILayer/MainMenuPanel/VBox/BtnPlay.pressed.connect(func(): _set_app_state(AppState.PLAYING))
	$UILayer/MainMenuPanel/VBox/BtnSettings.pressed.connect(func():
		settings_return_state = AppState.MENU
		_set_app_state(AppState.SETTINGS)
	)
	$UILayer/MainMenuPanel/VBox/BtnExit.pressed.connect(func(): get_tree().quit())

	btn_vehicle_cycle.pressed.connect(func():
		selected_vehicle_idx = (selected_vehicle_idx + 1) % VEHICLE_CATALOG.size()
		_load_selected_vehicle()
		sim_node.step_exact_substeps(700)
		sim_node.update_vehicle_meshes(body_mesh_inst, wheel_mesh_inst, beam_mesh_inst)
	)
	btn_sens_down.pressed.connect(func():
		steering_sensitivity = clampf(steering_sensitivity - 0.1, 0.5, 2.0)
		sim_node.set_steering_sensitivity(steering_sensitivity)
		_refresh_settings_labels()
	)
	btn_sens_up.pressed.connect(func():
		steering_sensitivity = clampf(steering_sensitivity + 0.1, 0.5, 2.0)
		sim_node.set_steering_sensitivity(steering_sensitivity)
		_refresh_settings_labels()
	)
	btn_gearbox_mode.pressed.connect(func():
		gearbox_mode = 2 if gearbox_mode == 0 else 0
		sim_node.set_gearbox_mode(gearbox_mode)
		_refresh_settings_labels()
	)
	btn_beam_mode.pressed.connect(func():
		overlay_mode = (overlay_mode + 1) % OVERLAY_MODES.size()
		sim_node.set_beam_overlay_mode(overlay_mode)
		sim_node.update_vehicle_meshes(body_mesh_inst, wheel_mesh_inst, beam_mesh_inst)
		_refresh_settings_labels()
	)
	settings_back_btn.pressed.connect(func(): _set_app_state(settings_return_state))

	cam_btn.pressed.connect(func():
		camera_mode = (camera_mode + 1) % CAMERA_MODES.size()
		cam_btn.text = "CAM: " + CAMERA_MODES[camera_mode]
	)
	reset_btn.pressed.connect(func():
		sim_node.reset_vehicle()
		is_reverse_engaged = false
	)
	pause_btn.pressed.connect(func():
		_set_app_state(AppState.PAUSED if app_state == AppState.PLAYING else AppState.PLAYING)
	)
	menu_btn.pressed.connect(func(): _set_app_state(AppState.MENU))

	$UILayer/PausePanel/VBox/BtnResume.pressed.connect(func(): _set_app_state(AppState.PLAYING))
	$UILayer/PausePanel/VBox/BtnPauseReset.pressed.connect(func():
		sim_node.reset_vehicle()
		is_reverse_engaged = false
		_set_app_state(AppState.PLAYING)
	)
	$UILayer/PausePanel/VBox/BtnPauseSettings.pressed.connect(func():
		settings_return_state = AppState.PAUSED
		_set_app_state(AppState.SETTINGS)
	)
	$UILayer/PausePanel/VBox/BtnPauseMenu.pressed.connect(func(): _set_app_state(AppState.MENU))

	btn_gear_up.pressed.connect(func(): sim_node.shift_up())
	btn_gear_down.pressed.connect(func(): sim_node.shift_down())

func _refresh_settings_labels() -> void:
	btn_vehicle_cycle.text = "VEHICLE: " + VEHICLE_CATALOG[selected_vehicle_idx]["label"]
	sens_val_label.text = "%.1fx" % steering_sensitivity
	btn_gearbox_mode.text = "GEARBOX: " + ("MANUAL" if gearbox_mode == 2 else "AUTOMATIC")
	btn_beam_mode.text = "SKELETON: " + OVERLAY_MODES[overlay_mode]
	manual_gears_box.visible = (gearbox_mode == 2)
	cam_btn.text = "CAM: " + CAMERA_MODES[camera_mode]

func _set_app_state(new_state: AppState) -> void:
	app_state = new_state
	active_touches.clear()
	main_menu_panel.visible = (app_state == AppState.MENU)
	settings_panel.visible = (app_state == AppState.SETTINGS)
	pause_panel.visible = (app_state == AppState.PAUSED)
	hud_root.visible = (app_state == AppState.PLAYING)
	sim_node.set_paused(app_state != AppState.PLAYING)
	_refresh_settings_labels()

func _hit_pad(pos: Vector2) -> String:
	if btn_steer_left.get_global_rect().has_point(pos): return "left"
	if btn_steer_right.get_global_rect().has_point(pos): return "right"
	if btn_gas.get_global_rect().has_point(pos): return "gas"
	if btn_brake.get_global_rect().has_point(pos): return "brake"
	if btn_reverse.get_global_rect().has_point(pos): return "reverse"
	return "orbit"

func _input(event: InputEvent) -> void:
	if app_state != AppState.PLAYING:
		return

	if event is InputEventScreenTouch:
		var st := event as InputEventScreenTouch
		if st.pressed:
			# Ignore touches on the top bar buttons so Godot Buttons handle them cleanly
			if $UILayer/HUDRoot/TopBar.get_global_rect().has_point(st.position):
				return
			if manual_gears_box.visible and manual_gears_box.get_global_rect().has_point(st.position):
				return
			var role := _hit_pad(st.position)
			if role == "reverse":
				is_reverse_engaged = !is_reverse_engaged
				sim_node.set_reverse(is_reverse_engaged)
			active_touches[st.index] = role
		else:
			active_touches.erase(st.index)
	elif event is InputEventScreenDrag:
		var sd := event as InputEventScreenDrag
		if active_touches.get(sd.index, "") == "orbit":
			cam_orbit_yaw -= sd.relative.x * 0.005
			cam_orbit_pitch = clampf(cam_orbit_pitch + sd.relative.y * 0.004, 0.05, 1.15)
	elif event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				if $UILayer/HUDRoot/TopBar.get_global_rect().has_point(mb.position):
					return
				if manual_gears_box.visible and manual_gears_box.get_global_rect().has_point(mb.position):
					return
				var role := _hit_pad(mb.position)
				if role == "reverse":
					is_reverse_engaged = !is_reverse_engaged
					sim_node.set_reverse(is_reverse_engaged)
				active_touches[-1] = role
			else:
				active_touches.erase(-1)
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if active_touches.get(-1, "") == "orbit":
			cam_orbit_yaw -= mm.relative.x * 0.005
			cam_orbit_pitch = clampf(cam_orbit_pitch + mm.relative.y * 0.004, 0.05, 1.15)

func _gather_driving_inputs() -> void:
	var steer := 0.0
	var gas := 0.0
	var brake := 0.0

	for role in active_touches.values():
		if role == "left": steer -= 1.0
		elif role == "right": steer += 1.0
		elif role == "gas": gas = 1.0
		elif role == "brake": brake = 1.0

	if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT): steer -= 1.0
	if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT): steer += 1.0
	if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP): gas = 1.0
	if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN): brake = 1.0

	sim_node.set_steering(clampf(steer, -1.0, 1.0))
	sim_node.set_throttle(gas)
	sim_node.set_brake(brake)

	# Visual highlight on touch pads
	_highlight_pad(btn_steer_left, steer < -0.1)
	_highlight_pad(btn_steer_right, steer > 0.1)
	_highlight_pad(btn_gas, gas > 0.1)
	_highlight_pad(btn_brake, brake > 0.1)
	_highlight_pad(btn_reverse, is_reverse_engaged)

func _highlight_pad(pad: Control, active: bool) -> void:
	if pad is PanelContainer:
		var col := Color(0.28, 0.34, 0.42, 0.95) if active else Color(0.14, 0.17, 0.21, 0.82)
		var sb: StyleBoxFlat = pad.get_theme_stylebox("panel")
		if sb != null:
			sb.bg_color = col

func _update_camera(delta: float) -> void:
	var pos := sim_node.get_vehicle_position()
	var dir := sim_node.get_vehicle_direction().normalized()
	if dir.length_squared() < 0.01:
		dir = Vector3(-1, 0, 0)

	var alpha := clampf(delta * 6.0, 0.0, 1.0)
	smoothed_cam_target = smoothed_cam_target.lerp(pos, alpha)
	smoothed_cam_dir = smoothed_cam_dir.lerp(dir, alpha).normalized()

	var base_yaw := atan2(-smoothed_cam_dir.x, -smoothed_cam_dir.z)
	var dist := cam_orbit_dist
	var target_offset := Vector3(0.0, 1.1, 0.0)
	var yaw := base_yaw + cam_orbit_yaw
	var pitch := cam_orbit_pitch

	if camera_mode == 1: # Close Cab
		dist *= 0.65
		target_offset = Vector3(0.0, 1.4, 0.0)
	elif camera_mode == 2: # Suspension View
		yaw = base_yaw + PI * 0.42 + cam_orbit_yaw
		pitch = 0.08
		dist *= 0.72
		target_offset = Vector3(0.0, 0.6, 0.0)
	elif camera_mode == 3: # Free Orbit
		yaw = cam_orbit_yaw

	var horiz := cos(pitch) * dist
	var vert := sin(pitch) * dist
	var cam_offset := Vector3(sin(yaw) * horiz, vert, cos(yaw) * horiz)
	camera.global_position = smoothed_cam_target + target_offset + cam_offset
	camera.look_at(smoothed_cam_target + target_offset, Vector3.UP)

func _process(delta: float) -> void:
	var frame_t0 := Time.get_ticks_usec()

	if app_state == AppState.PLAYING:
		_gather_driving_inputs()
		sim_node.step_simulation(delta)
		sim_node.update_vehicle_meshes(body_mesh_inst, wheel_mesh_inst, beam_mesh_inst)
	elif app_state == AppState.MENU:
		cam_orbit_yaw += delta * 0.15

	_update_camera(delta)

	last_frame_time_ms = float(Time.get_ticks_usec() - frame_t0) * 0.001

	if hud_root.visible:
		var t: Dictionary = sim_node.get_telemetry_dict()
		var fps := Engine.get_frames_per_second()
		telemetry_label.text = "%s | %.1f km/h | %d RPM | G:%s | N:%d B:%d D:%d X:%d | FPS:%d F:%.1fms P:%.2fms" % [
			str(t.get("name", "RoR")),
			float(t.get("speed_kmh", 0.0)),
			int(t.get("rpm", 0.0)),
			str(t.get("gear_str", "N")),
			int(t.get("nodes", 0)),
			int(t.get("beams", 0)),
			int(t.get("deformed_beams", 0)),
			int(t.get("broken_beams", 0)),
			fps,
			last_frame_time_ms,
			float(t.get("physics_ms", 0.0))
		]
