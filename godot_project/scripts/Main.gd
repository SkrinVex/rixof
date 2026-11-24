extends Node3D

const ACCORD_MESH_NAMES := [
	"accord.mesh",
	"accordinterior.mesh",
	"accordgauges.mesh",
	"accordwindshield.mesh",
	"accorddoor.mesh",
	"accorddoorinterior.mesh",
	"accorddoorglass.mesh",
	"accordmirror.mesh",
	"accordhood.mesh",
	"accordFbumper.mesh",
	"accordRbumper.mesh",
	"accordtailgate.mesh",
	"accordtailgateglass.mesh",
	"accordwheel.mesh",
	"accordsteer.mesh",
	"accordarm.mesh",
	"dashboard-accord.mesh"
]

const VEHICLE_CATALOG := [
	{
		"label": "1988 Honda Accord Hatchback",
		"path": "res://assets/vehicles/accord/accord.truck",
		"mesh_dir": "res://assets/vehicles/accord/meshes",
		"tex_dir": "res://assets/vehicles/accord/textures",
		"meshes": ACCORD_MESH_NAMES,
		"cam_dist": 5.2,
		"cam_height": 1.65,
		"default_overlay": 2,
		"has_popup_headlights": true
	}
]

const CAMERA_MODES := ["Chase Orbit", "First Person", "Suspension View", "Free Orbit"]
const OVERLAY_MODES := ["All + Stress", "Shocks & Hydros", "Hidden"]

const FLEX_STANDARD_SHADER_CODE := """
shader_type spatial;
render_mode cull_disabled;

uniform sampler2D albedo_tex : source_color;
uniform sampler2D damage_tex : source_color;
uniform sampler2D spec_tex : hint_default_white;
uniform bool has_damage = false;
uniform bool has_spec = false;

varying float v_damage;

void vertex() {
	v_damage = COLOR.r;
}

void fragment() {
	vec4 base_c = texture(albedo_tex, UV);
	vec3 col = base_c.rgb;
	if (has_damage) {
		vec4 dmg_c = texture(damage_tex, UV);
		float dmg_w = clamp(v_damage, 0.0, 1.0);
		col = mix(col, dmg_c.rgb, dmg_w);
	}
	ALBEDO = col;
	float spec_val = has_spec ? texture(spec_tex, UV).r : 0.35;
	METALLIC = clamp(spec_val * 0.42, 0.06, 0.42);
	ROUGHNESS = clamp(0.62 - spec_val * 0.34, 0.20, 0.75);
	SPECULAR = 0.55;
}
"""

const FLEX_GLASS_SHADER_CODE := """
shader_type spatial;
render_mode blend_mix, cull_disabled;

uniform sampler2D albedo_tex : source_color;
uniform sampler2D damage_tex : source_color;
uniform bool has_damage = false;

varying float v_damage;

void vertex() {
	v_damage = COLOR.r;
}

void fragment() {
	vec4 base_c = texture(albedo_tex, UV);
	float dmg_w = has_damage ? clamp(v_damage, 0.0, 1.0) : 0.0;
	vec3 tint_clean = mix(vec3(0.08, 0.11, 0.14), base_c.rgb * 0.45, 0.35);
	float alpha_clean = clamp(base_c.a * 0.42, 0.22, 0.46);
	vec4 dmg_c = has_damage ? texture(damage_tex, UV) : base_c;
	ALBEDO = mix(tint_clean, dmg_c.rgb, dmg_w);
	ALPHA = mix(alpha_clean, clamp(max(dmg_c.a, 0.78), 0.72, 0.94), dmg_w);
	ROUGHNESS = mix(0.08, 0.45, dmg_w);
	METALLIC = mix(0.22, 0.05, dmg_w);
	SPECULAR = 0.85;
}
"""

enum AppState { MENU, SETTINGS, PLAYING, PAUSED }

@onready var sim_node: RoRSimulationNode = $RoRSimulationNode
@onready var camera: Camera3D = $Camera3D
@onready var terrain_mesh_inst: MeshInstance3D = $TerrainMesh
@onready var obstacles_root: Node3D = $ObstaclesRoot
@onready var body_mesh_inst: MeshInstance3D = $VehicleBodyMesh
@onready var wheel_mesh_inst: MeshInstance3D = $VehicleWheelMesh
@onready var beam_mesh_inst: MeshInstance3D = $VehicleBeamMesh
@onready var flex_body_root: Node3D = $FlexBodyRoot

# UI References
@onready var ui_layer: CanvasLayer = $UILayer
@onready var main_menu_panel: PanelContainer = $UILayer/MainMenuPanel
@onready var settings_panel: PanelContainer = $UILayer/SettingsPanel
@onready var pause_panel: PanelContainer = $UILayer/PausePanel
@onready var hud_root: Control = $UILayer/HUDRoot

@onready var telemetry_label: Label = $UILayer/HUDRoot/TopBar/HBox/TelemetryLabel
@onready var btn_lights: Button = $UILayer/HUDRoot/TopBar/HBox/BtnLights
@onready var cam_btn: Button = $UILayer/HUDRoot/TopBar/HBox/BtnCam
@onready var reset_btn: Button = $UILayer/HUDRoot/TopBar/HBox/BtnReset
@onready var pause_btn: Button = $UILayer/HUDRoot/TopBar/HBox/BtnPause
@onready var menu_btn: Button = $UILayer/HUDRoot/TopBar/HBox/BtnMenu
@onready var gauge_cluster: Control = $UILayer/HUDRoot/BottomControls/GaugeCluster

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
var overlay_mode: int = 2
var camera_mode: int = 0

var cam_orbit_yaw: float = 0.55
var cam_orbit_pitch: float = 0.20
var cam_orbit_dist: float = 5.2
var cam_target_height: float = 1.0
var smoothed_cam_target: Vector3 = Vector3.ZERO
var smoothed_cam_dir: Vector3 = Vector3(-1, 0, 0)

# Dynamic FlexBody / MeshWheels2 / Prop visuals
var flex_instances: Array = []
var tire_instances: Array = []
var rim_instances: Array = []
var prop_instances: Array = []
var headlight_roots: Array = []
var headlight_pivots: Array = []
var headlight_spots: Array = []
var headlights_on: bool = false
var headlight_open: float = 0.0
var texture_cache: Dictionary = {}
var flex_std_shader: Shader
var flex_glass_shader: Shader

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

func _load_texture(path: String) -> Texture2D:
	if texture_cache.has(path):
		return texture_cache[path]
	var tex: Texture2D = null
	if ResourceLoader.exists(path):
		var res := ResourceLoader.load(path)
		if res is Texture2D:
			tex = res
	if tex == null and FileAccess.file_exists(path):
		var bytes := FileAccess.get_file_as_bytes(path)
		if not bytes.is_empty():
			var img := Image.new()
			if img.load_png_from_buffer(bytes) == OK:
				img.generate_mipmaps()
				tex = ImageTexture.create_from_image(img)
	if tex != null:
		texture_cache[path] = tex
	else:
		push_warning("Missing texture: " + path)
	return tex

func _resolve_tex_png(tex_dir: String, raw_name: String) -> Texture2D:
	var clean := raw_name.strip_edges()
	if clean.is_empty() or clean == "-":
		return null
	var stem := clean.get_basename()
	var png_path := tex_dir.path_join(stem + ".png")
	return _load_texture(png_path)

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
	$UILayer/HUDRoot/TopBar.add_theme_stylebox_override("panel", _make_flat_style(Color(0.07, 0.08, 0.10, 0.88), 6))

	for b in [
		$UILayer/MainMenuPanel/VBox/BtnPlay,
		$UILayer/MainMenuPanel/VBox/BtnSettings,
		$UILayer/MainMenuPanel/VBox/BtnExit,
		btn_vehicle_cycle, btn_sens_down, btn_sens_up, btn_gearbox_mode, btn_beam_mode, settings_back_btn,
		$UILayer/PausePanel/VBox/BtnResume,
		$UILayer/PausePanel/VBox/BtnPauseReset,
		$UILayer/PausePanel/VBox/BtnPauseSettings,
		$UILayer/PausePanel/VBox/BtnPauseMenu,
		btn_lights, cam_btn, reset_btn, pause_btn, menu_btn,
		btn_gear_up, btn_gear_down
	]:
		_style_button(b, btn_bg, btn_active)

	for pad in [btn_steer_left, btn_steer_right, btn_gas, btn_brake, btn_reverse]:
		if pad is PanelContainer:
			pad.add_theme_stylebox_override("panel", _make_flat_style(Color(0.11, 0.13, 0.16, 0.84), 8))

func _apply_safe_area_margins() -> void:
	var vp_size := get_viewport().get_visible_rect().size
	if vp_size.x <= 1.0 or vp_size.y <= 1.0:
		return

	var pad_left := 36.0
	var pad_right := 36.0
	var pad_top := 18.0
	var pad_bottom := 28.0

	var screen_size := Vector2(DisplayServer.screen_get_size())
	var safe_rect := DisplayServer.get_display_safe_area()
	if screen_size.x > 0.0 and screen_size.y > 0.0 and safe_rect.size.x > 0 and safe_rect.size.y > 0:
		var sx := vp_size.x / screen_size.x
		var sy := vp_size.y / screen_size.y
		var safe_left := float(safe_rect.position.x) * sx
		var safe_top := float(safe_rect.position.y) * sy
		var safe_right := maxf(0.0, screen_size.x - float(safe_rect.position.x + safe_rect.size.x)) * sx
		var safe_bottom := maxf(0.0, screen_size.y - float(safe_rect.position.y + safe_rect.size.y)) * sy
		pad_left = maxf(pad_left, safe_left + 16.0)
		pad_right = maxf(pad_right, safe_right + 16.0)
		pad_top = maxf(pad_top, safe_top + 12.0)
		pad_bottom = maxf(pad_bottom, safe_bottom + 16.0)

	hud_root.offset_left = pad_left
	hud_root.offset_top = pad_top
	hud_root.offset_right = -pad_right
	hud_root.offset_bottom = -pad_bottom

func _setup_materials() -> void:
	flex_std_shader = Shader.new()
	flex_std_shader.code = FLEX_STANDARD_SHADER_CODE

	flex_glass_shader = Shader.new()
	flex_glass_shader.code = FLEX_GLASS_SHADER_CODE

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
	obs_mat.albedo_color = Color(0.54, 0.56, 0.59)
	obs_mat.roughness = 0.88

	var boxes: Array = sim_node.get_obstacle_boxes()
	for b in boxes:
		var mi := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = b["size"]
		mi.mesh = bm
		mi.position = b["center"]
		mi.material_override = obs_mat
		obstacles_root.add_child(mi)

func _clear_flexbody_visuals() -> void:
	for c in flex_body_root.get_children():
		c.queue_free()
	flex_instances.clear()
	tire_instances.clear()
	rim_instances.clear()
	prop_instances.clear()
	headlight_roots.clear()
	headlight_pivots.clear()
	headlight_spots.clear()

func _build_popup_headlights() -> void:
	var lid_mat := StandardMaterial3D.new()
	lid_mat.albedo_color = Color(0.56, 0.145, 0.15)
	lid_mat.metallic = 0.28
	lid_mat.roughness = 0.34

	var housing_mat := StandardMaterial3D.new()
	housing_mat.albedo_color = Color(0.08, 0.09, 0.10)
	housing_mat.roughness = 0.78

	var lens_mat := StandardMaterial3D.new()
	lens_mat.albedo_color = Color(1.0, 0.97, 0.88)
	lens_mat.emission_enabled = true
	lens_mat.emission = Color(1.0, 0.95, 0.80)
	lens_mat.emission_energy_multiplier = 3.2
	lens_mat.roughness = 0.15

	for idx in range(2):
		var root_node := Node3D.new()
		root_node.name = "PopupHeadlight_%d" % idx
		flex_body_root.add_child(root_node)

		var pivot := Node3D.new()
		pivot.name = "Pivot"
		root_node.add_child(pivot)

		# Black plastic pop-up bucket
		var bucket := MeshInstance3D.new()
		var b_mesh := BoxMesh.new()
		b_mesh.size = Vector3(0.225, 0.095, 0.195)
		bucket.mesh = b_mesh
		bucket.position = Vector3(0.0, 0.044, -0.105)
		bucket.material_override = housing_mat
		pivot.add_child(bucket)

		# Crimson painted top lid flush with Accord nose
		var lid := MeshInstance3D.new()
		var l_mesh := BoxMesh.new()
		l_mesh.size = Vector3(0.232, 0.016, 0.215)
		lid.mesh = l_mesh
		lid.position = Vector3(0.0, 0.094, -0.112)
		lid.material_override = lid_mat
		pivot.add_child(lid)

		# Glowing rectangular 1980s halogen lamp lens
		var lens := MeshInstance3D.new()
		var g_mesh := BoxMesh.new()
		g_mesh.size = Vector3(0.195, 0.070, 0.014)
		lens.mesh = g_mesh
		lens.position = Vector3(0.0, 0.045, -0.203)
		lens.material_override = lens_mat
		pivot.add_child(lens)

		# Real SpotLight3D beam pointing forward (-Z)
		var spot := SpotLight3D.new()
		spot.position = Vector3(0.0, 0.045, -0.22)
		spot.light_color = Color(1.0, 0.95, 0.84)
		spot.light_energy = 5.5
		spot.spot_range = 42.0
		spot.spot_angle = 36.0
		spot.spot_attenuation = 1.2
		spot.visible = false
		pivot.add_child(spot)

		pivot.visible = false
		headlight_roots.append(root_node)
		headlight_pivots.append(pivot)
		headlight_spots.append(spot)

func _update_popup_headlights(delta: float) -> void:
	if headlight_roots.is_empty():
		return
	var target := 1.0 if headlights_on else 0.0
	if delta > 0.0:
		headlight_open = move_toward(headlight_open, target, delta * 3.0)
	else:
		headlight_open = target

	var xforms: Array = sim_node.get_headlight_transforms()
	for i in range(mini(headlight_roots.size(), xforms.size())):
		var root_node: Node3D = headlight_roots[i]
		var pivot: Node3D = headlight_pivots[i]
		var spot: SpotLight3D = headlight_spots[i]
		root_node.global_transform = xforms[i]
		var is_open := headlight_open > 0.02
		pivot.visible = is_open
		# Tilt nose of housing upward around rear hinge (+X axis) — authentic low-profile Accord pop-ups
		pivot.rotation = Vector3(deg_to_rad(headlight_open * 24.0), 0.0, 0.0)
		spot.visible = (headlight_open > 0.35)

func _build_managed_materials(tex_dir: String) -> Dictionary:
	var mats: Dictionary = {}
	var mm_list: Array = sim_node.get_managed_materials()
	for mm in mm_list:
		var m_name: String = str(mm.get("name", ""))
		var effect: String = str(mm.get("effect", ""))
		var tex1 := _resolve_tex_png(tex_dir, str(mm.get("tex1", "")))
		var tex2 := _resolve_tex_png(tex_dir, str(mm.get("tex2", "")))
		var tex3 := _resolve_tex_png(tex_dir, str(mm.get("tex3", "")))

		if effect == "flexmesh_transparent":
			var sm := ShaderMaterial.new()
			sm.shader = flex_glass_shader
			if tex1 != null:
				sm.set_shader_parameter("albedo_tex", tex1)
			if tex2 != null:
				sm.set_shader_parameter("damage_tex", tex2)
				sm.set_shader_parameter("has_damage", true)
			else:
				sm.set_shader_parameter("has_damage", false)
			mats[m_name] = sm
		elif effect == "flexmesh_standard":
			var sm := ShaderMaterial.new()
			sm.shader = flex_std_shader
			if tex1 != null:
				sm.set_shader_parameter("albedo_tex", tex1)
			if tex2 != null:
				sm.set_shader_parameter("damage_tex", tex2)
				sm.set_shader_parameter("has_damage", true)
			else:
				sm.set_shader_parameter("has_damage", false)
			if tex3 != null:
				sm.set_shader_parameter("spec_tex", tex3)
				sm.set_shader_parameter("has_spec", true)
			else:
				sm.set_shader_parameter("has_spec", false)
			mats[m_name] = sm
		else:
			var std := StandardMaterial3D.new()
			std.cull_mode = BaseMaterial3D.CULL_DISABLED
			if tex1 != null:
				std.albedo_texture = tex1
			if m_name.find("band") != -1:
				std.roughness = 0.90
				std.metallic = 0.04
			elif m_name.find("wheel") != -1:
				std.roughness = 0.38
				std.metallic = 0.35
			else:
				std.roughness = 0.72
				std.metallic = 0.12
			mats[m_name] = std

	# Dark gauge cluster fallback for renderdash
	var dash_mat := StandardMaterial3D.new()
	dash_mat.albedo_color = Color(0.11, 0.12, 0.14)
	dash_mat.roughness = 0.55
	dash_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mats["renderdash"] = dash_mat

	return mats

func _resolve_material(mats: Dictionary, mat_name: String) -> Material:
	if mats.has(mat_name):
		return mats[mat_name]
	var fallback := StandardMaterial3D.new()
	fallback.albedo_color = Color(0.32, 0.34, 0.38)
	fallback.roughness = 0.65
	fallback.cull_mode = BaseMaterial3D.CULL_DISABLED
	return fallback

func _setup_flexbody_visuals(entry: Dictionary) -> void:
	_clear_flexbody_visuals()
	if not entry.has("mesh_dir"):
		return

	var mesh_dir: String = str(entry["mesh_dir"])
	var tex_dir: String = str(entry.get("tex_dir", ""))
	var mesh_names: Array = entry.get("meshes", [])

	var mesh_dict: Dictionary = {}
	for mname in mesh_names:
		var stem := str(mname).get_basename()
		var rormesh_path := mesh_dir.path_join(stem + ".rormesh")
		if FileAccess.file_exists(rormesh_path):
			mesh_dict[str(mname)] = FileAccess.get_file_as_bytes(rormesh_path)

	if mesh_dict.is_empty():
		return

	sim_node.load_flexbody_meshes(mesh_dict)
	if not sim_node.has_flexbodies():
		return

	var mats := _build_managed_materials(tex_dir)

	for fb_info in sim_node.get_flexbody_infos():
		var mi := MeshInstance3D.new()
		mi.name = "Flex_" + str(fb_info.get("mesh", "part")).get_basename()
		mi.material_override = _resolve_material(mats, str(fb_info.get("material", "")))
		flex_body_root.add_child(mi)
		flex_instances.append(mi)

	for wr_info in sim_node.get_wheel_rim_infos():
		var widx := int(wr_info.get("wheel_idx", 0))
		var tire_mi := MeshInstance3D.new()
		tire_mi.name = "Tire_%d" % widx
		tire_mi.material_override = _resolve_material(mats, str(wr_info.get("band_material", "")))
		flex_body_root.add_child(tire_mi)
		tire_instances.append(tire_mi)

		var rim_mi := MeshInstance3D.new()
		rim_mi.name = "Rim_%d" % widx
		var static_rim: Mesh = wr_info.get("static_mesh", null)
		if static_rim != null:
			rim_mi.mesh = static_rim
		rim_mi.material_override = _resolve_material(mats, str(wr_info.get("rim_material", "")))
		flex_body_root.add_child(rim_mi)
		rim_instances.append(rim_mi)

	for p_info in sim_node.get_prop_infos():
		var prop_mi := MeshInstance3D.new()
		prop_mi.name = "Prop_" + str(p_info.get("mesh", "prop")).get_basename()
		var static_prop: Mesh = p_info.get("static_mesh", null)
		if static_prop != null:
			prop_mi.mesh = static_prop
		prop_mi.material_override = _resolve_material(mats, str(p_info.get("material", "")))
		flex_body_root.add_child(prop_mi)
		prop_instances.append(prop_mi)

	if bool(entry.get("has_popup_headlights", false)):
		_build_popup_headlights()

func _update_all_vehicle_visuals() -> void:
	if sim_node.has_flexbodies():
		body_mesh_inst.visible = false
		wheel_mesh_inst.visible = false
		sim_node.update_flexbody_visuals(flex_instances, tire_instances, rim_instances, prop_instances)
		if overlay_mode != 2:
			beam_mesh_inst.visible = true
			sim_node.update_vehicle_meshes(null, null, beam_mesh_inst)
		else:
			beam_mesh_inst.visible = false
	else:
		body_mesh_inst.visible = true
		wheel_mesh_inst.visible = true
		beam_mesh_inst.visible = (overlay_mode != 2)
		sim_node.update_vehicle_meshes(body_mesh_inst, wheel_mesh_inst, beam_mesh_inst)

func _load_selected_vehicle() -> void:
	var entry: Dictionary = VEHICLE_CATALOG[selected_vehicle_idx]
	var truck_text := _read_asset_text(entry["path"])
	if truck_text.is_empty():
		return
	sim_node.load_vehicle_from_text(truck_text, entry["path"], Vector3.ZERO)
	_setup_flexbody_visuals(entry)
	overlay_mode = int(entry.get("default_overlay", 0))
	sim_node.set_steering_sensitivity(steering_sensitivity)
	sim_node.set_gearbox_mode(gearbox_mode)
	sim_node.set_beam_overlay_mode(overlay_mode)
	is_reverse_engaged = false
	cam_orbit_dist = float(entry["cam_dist"])
	cam_target_height = clampf(float(entry.get("cam_height", 1.6)) * 0.55, 0.75, 1.8)
	smoothed_cam_target = sim_node.get_vehicle_position()
	smoothed_cam_dir = sim_node.get_vehicle_direction()
	_update_all_vehicle_visuals()
	_refresh_settings_labels()

func _ready() -> void:
	_setup_ui_theme()
	_setup_materials()
	_apply_safe_area_margins()
	get_viewport().size_changed.connect(_apply_safe_area_margins)

	var gm_cfg := _read_asset_text("res://assets/config/simple2_groundmodel.cfg")
	var tq_cfg := _read_asset_text("res://assets/config/torque_models.cfg")
	var in_cfg := _read_asset_text("res://assets/config/inertia_models.cfg")
	sim_node.init_world(gm_cfg, tq_cfg, in_cfg)

	terrain_mesh_inst.mesh = sim_node.build_terrain_mesh()
	_build_obstacles()
	_load_selected_vehicle()

	# Settle 0.35s for crisp initial menu backdrop preview
	sim_node.step_exact_substeps(700)
	_update_all_vehicle_visuals()
	_update_camera(1.0)

	_connect_signals()
	_set_app_state(AppState.MENU)

func _connect_signals() -> void:
	$UILayer/MainMenuPanel/VBox/BtnPlay.pressed.connect(func():
		cam_orbit_yaw = 0.0
		cam_orbit_pitch = 0.22
		_set_app_state(AppState.PLAYING)
	)
	$UILayer/MainMenuPanel/VBox/BtnSettings.pressed.connect(func():
		settings_return_state = AppState.MENU
		_set_app_state(AppState.SETTINGS)
	)
	$UILayer/MainMenuPanel/VBox/BtnExit.pressed.connect(func(): get_tree().quit())

	btn_vehicle_cycle.pressed.connect(func():
		selected_vehicle_idx = (selected_vehicle_idx + 1) % VEHICLE_CATALOG.size()
		_load_selected_vehicle()
		sim_node.step_exact_substeps(700)
		_update_all_vehicle_visuals()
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
		_update_all_vehicle_visuals()
		_refresh_settings_labels()
	)
	settings_back_btn.pressed.connect(func(): _set_app_state(settings_return_state))

	btn_lights.pressed.connect(func():
		headlights_on = !headlights_on
		_refresh_settings_labels()
	)
	cam_btn.pressed.connect(func():
		camera_mode = (camera_mode + 1) % CAMERA_MODES.size()
		if camera_mode == 1:
			cam_orbit_yaw = 0.0
			cam_orbit_pitch = 0.04
		else:
			cam_orbit_yaw = 0.0
			cam_orbit_pitch = 0.22
		cam_btn.text = "CAM: " + CAMERA_MODES[camera_mode]
	)
	reset_btn.pressed.connect(func():
		sim_node.reset_vehicle()
		is_reverse_engaged = false
		_update_all_vehicle_visuals()
	)
	pause_btn.pressed.connect(func():
		_set_app_state(AppState.PAUSED if app_state == AppState.PLAYING else AppState.PLAYING)
	)
	menu_btn.pressed.connect(func(): _set_app_state(AppState.MENU))

	$UILayer/PausePanel/VBox/BtnResume.pressed.connect(func(): _set_app_state(AppState.PLAYING))
	$UILayer/PausePanel/VBox/BtnPauseReset.pressed.connect(func():
		sim_node.reset_vehicle()
		is_reverse_engaged = false
		_update_all_vehicle_visuals()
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
	btn_vehicle_cycle.disabled = (VEHICLE_CATALOG.size() <= 1)
	sens_val_label.text = "%.1fx" % steering_sensitivity
	btn_gearbox_mode.text = "GEARBOX: " + ("MANUAL" if gearbox_mode == 2 else "AUTOMATIC")
	btn_beam_mode.text = "SKELETON: " + OVERLAY_MODES[overlay_mode]
	manual_gears_box.visible = (gearbox_mode == 2)
	cam_btn.text = "CAM: " + CAMERA_MODES[camera_mode]
	btn_lights.text = "LIGHTS: ON" if headlights_on else "LIGHTS: OFF"
	var l_col := Color(0.46, 0.34, 0.14, 0.96) if headlights_on else Color(0.16, 0.19, 0.23, 0.95)
	_style_button(btn_lights, l_col, l_col.lightened(0.12))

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
		if mb.device == InputEvent.DEVICE_ID_EMULATION:
			return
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
		if mm.device == InputEvent.DEVICE_ID_EMULATION:
			return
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
	_highlight_pad(btn_steer_left, steer < -0.1, Color(0.26, 0.33, 0.43, 0.94))
	_highlight_pad(btn_steer_right, steer > 0.1, Color(0.26, 0.33, 0.43, 0.94))
	_highlight_pad(btn_gas, gas > 0.1, Color(0.21, 0.36, 0.27, 0.95))
	_highlight_pad(btn_brake, brake > 0.1, Color(0.45, 0.18, 0.18, 0.95))
	_highlight_pad(btn_reverse, is_reverse_engaged, Color(0.46, 0.32, 0.14, 0.95))

func _highlight_pad(pad: Control, active: bool, active_col: Color = Color(0.28, 0.34, 0.42, 0.95)) -> void:
	if pad is PanelContainer:
		var col := active_col if active else Color(0.11, 0.13, 0.16, 0.84)
		var sb: StyleBoxFlat = pad.get_theme_stylebox("panel")
		if sb != null:
			sb.bg_color = col

func _update_camera(delta: float) -> void:
	var pos := sim_node.get_vehicle_position()
	var dir := sim_node.get_vehicle_direction().normalized()
	if dir.length_squared() < 0.01:
		dir = Vector3(-1, 0, 0)

	if camera_mode == 1: # First Person cockpit camera with rotating steering wheel
		var fpv: Dictionary = sim_node.get_first_person_camera()
		var eye_pos: Vector3 = fpv.get("pos", pos + Vector3(0.0, 1.1, 0.0))
		var fwd: Vector3 = Vector3(fpv.get("forward", dir)).normalized()
		var up_vec: Vector3 = Vector3(fpv.get("up", Vector3.UP)).normalized()
		if fwd.length_squared() < 0.01:
			fwd = Vector3(-1, 0, 0)
		if up_vec.length_squared() < 0.01:
			up_vec = Vector3.UP
		var right_vec := fwd.cross(up_vec).normalized()
		if right_vec.length_squared() < 0.01:
			right_vec = Vector3(0, 0, -1)
		up_vec = right_vec.cross(fwd).normalized()

		var look_yaw := clampf(cam_orbit_yaw, -1.25, 1.25)
		var look_pitch := clampf(cam_orbit_pitch, -0.35, 0.35)
		var look_dir := fwd.rotated(up_vec, look_yaw)
		var look_right := look_dir.cross(up_vec).normalized()
		look_dir = look_dir.rotated(look_right, -look_pitch)

		camera.fov = 74.0
		camera.global_position = eye_pos
		camera.look_at(eye_pos + look_dir * 10.0, up_vec)
		return

	camera.fov = 60.0
	var alpha := clampf(delta * 6.0, 0.0, 1.0)
	smoothed_cam_target = smoothed_cam_target.lerp(pos, alpha)
	smoothed_cam_dir = smoothed_cam_dir.lerp(dir, alpha).normalized()

	var base_yaw := atan2(-smoothed_cam_dir.x, -smoothed_cam_dir.z)
	var dist := cam_orbit_dist
	var target_offset := Vector3(0.0, cam_target_height, 0.0)
	var yaw := base_yaw + cam_orbit_yaw
	var pitch := cam_orbit_pitch

	if camera_mode == 2: # Suspension View
		yaw = base_yaw + PI * 0.42 + cam_orbit_yaw
		pitch = 0.08
		dist *= 0.72
		target_offset = Vector3(0.0, 0.55, 0.0)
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
		_update_all_vehicle_visuals()
		_update_popup_headlights(delta)
	elif app_state == AppState.MENU:
		cam_orbit_yaw += delta * 0.15
		_update_popup_headlights(delta)

	_update_camera(delta)

	last_frame_time_ms = float(Time.get_ticks_usec() - frame_t0) * 0.001

	if hud_root.visible:
		var t: Dictionary = sim_node.get_telemetry_dict()
		var fps := Engine.get_frames_per_second()
		var spd := float(t.get("speed_kmh", 0.0))
		var rpm := float(t.get("rpm", 0.0))
		var gear := str(t.get("gear_str", "N"))
		var def_b := int(t.get("deformed_beams", 0))
		var brk_b := int(t.get("broken_beams", 0))
		gauge_cluster.set_values(spd, rpm, gear)
		if def_b > 0 or brk_b > 0:
			telemetry_label.text = "1988 Honda Accord  •  %d FPS  •  DMG %d/%d" % [fps, def_b, brk_b]
		else:
			telemetry_label.text = "1988 Honda Accord  •  %d FPS" % [fps]
