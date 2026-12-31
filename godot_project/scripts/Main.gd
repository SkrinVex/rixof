extends Node3D
class_name Main

# Helper modules (scripts/main/*). Each holds a typed back-reference to this node; the moved
# functions keep same-named forwarding stubs below so internal and external callers are unchanged.
# Per-frame code (_process/_input/_update_* paths) intentionally stays here.
const TERRAIN_BUILDER_SCRIPT := preload("res://scripts/main/TerrainBuilder.gd")
var _terrain_builder := TERRAIN_BUILDER_SCRIPT.new(self)
const VEHICLE_VISUAL_BUILDER_SCRIPT := preload("res://scripts/main/VehicleVisualBuilder.gd")
var _vehicle_visuals := VEHICLE_VISUAL_BUILDER_SCRIPT.new(self)
const GARAGE_UI_SCRIPT := preload("res://scripts/main/GarageUI.gd")
var _garage_ui := GARAGE_UI_SCRIPT.new(self)
const MODS_MULTIPLAYER_SCRIPT := preload("res://scripts/main/ModsMultiplayer.gd")
var _mods_mp := MODS_MULTIPLAYER_SCRIPT.new(self)
const GRAPHICS_SETTINGS_SCRIPT := preload("res://scripts/main/GraphicsSettings.gd")
var _gfx_settings := GRAPHICS_SETTINGS_SCRIPT.new(self)
var replay := preload("res://scripts/main/InstantReplay.gd").new(self)
var world_editor := preload("res://scripts/main/WorldEditor.gd").new(self)
const Modal := preload("res://scripts/RixofModal.gd")
const DummyInjuryPanelScript := preload("res://scripts/DummyInjuryPanel.gd")
const HudWidgetsScript := preload("res://scripts/HudWidgets.gd")
var active_modal: Modal
var world_saves := preload("res://scripts/main/WorldSaves.gd").new(self)
var character_editor := preload("res://scripts/main/CharacterEditor.gd").new()
var cabin_items := preload("res://scripts/main/CabinItems.gd").new(self)
var plates := preload("res://scripts/main/Plates.gd").new(self)
var cameras := preload("res://scripts/main/Cameras.gd").new(self)
var car_parts := preload("res://scripts/main/CarParts.gd").new(self)
var occupants := preload("res://scripts/main/Occupants.gd").new(self)
var on_foot := preload("res://scripts/main/OnFoot.gd").new(self)
var car_gadgets := preload("res://scripts/main/CarGadgets.gd").new(self)
var _winter := WINTER_MODE_SCRIPT.new(self)
var _mud := MUD_FIELD_SCRIPT.new(self)
var map_places := preload("res://scripts/main/MapPlaces.gd").new(self)
var snowmen := preload("res://scripts/main/Snowmen.gd").new(self)
var weather := Weather.new(self)
var _dirt := preload("res://scripts/main/VehicleDirt.gd").new(self)
var wipers := preload("res://scripts/main/Wipers.gd").new(self)
var stalks := preload("res://scripts/main/Stalks.gd").new(self)
var airbags := preload("res://scripts/main/AirbagVisuals.gd").new()
var _glass := preload("res://scripts/main/GlassRain.gd").new(self)
const MUD_FIELD_SCRIPT = preload("res://scripts/main/MudField.gd")
const WINTER_MODE_SCRIPT = preload("res://scripts/main/WinterMode.gd")
## Procedural winter (snow on terrain + objects, snow physics). Saved in settings.
var winter_mode := false
## Snowfall while winter is on: 0 off, 1 light, 2 heavy.
var snowfall_level: int:
	get:
		return 0 if weather.goal.snow < 0.05 else (1 if weather.goal.snow < 0.7 else 2)
	set(level):
		weather.goal.snow = [0.0, 0.4, 1.0][clampi(level, 0, 2)]

func set_winter_mode(on: bool) -> void:
	if is_mp_guest_time_locked():
		_show_hud_toast(Loc.t("Weather is controlled by the room host", "Погодой управляет хост комнаты"))
		_refresh_settings_labels()
		return
	if on == winter_mode and _winter.applied == on:
		return
	winter_mode = on
	_winter.apply(on)
	weather.season_changed()
	_save_persistent_settings()
	# The survey-map picture shows the snow too (cached separately).
	if survey_map != null and survey_map.map_texture != null:
		survey_map.rebuild(sim_node, _current_terrain_id())
		_capture_survey_map_picture()
	_show_hud_toast(Loc.t("WINTER ON", "ЗИМА ВКЛЮЧЕНА") if on else Loc.t("WINTER OFF", "ЗИМА ВЫКЛЮЧЕНА"), 1.6)
	_push_mp_weather(true, true)

func _apply_mp_winter_mode(on: bool, depth_level: int) -> void:
	depth_level = clampi(depth_level, 0, 3)
	var depth_changed := (depth_level != snow_depth_level)
	var season_changed := (on != winter_mode or _winter.applied != on)
	snow_depth_level = depth_level
	if season_changed:
		winter_mode = on
		_winter.apply(on)
		if survey_map != null and survey_map.map_texture != null:
			survey_map.rebuild(sim_node, _current_terrain_id())
			_capture_survey_map_picture()
	elif depth_changed and _winter.applied:
		_winter.refresh_deep()

func set_snowfall_level(level: int) -> void:
	snowfall_level = level
	weather.asked()
	_push_mp_weather(false, true)

## Deep snow (drifts you sink into, ruts): 0 none, 1 thin, 2 medium, 3 deep. Rebuilds it live.
var snow_depth_level := 2

func set_snow_depth_level(level: int) -> void:
	if is_mp_guest_time_locked():
		_show_hud_toast(Loc.t("Weather is controlled by the room host", "Погодой управляет хост комнаты"))
		_refresh_settings_labels()
		return
	level = clampi(level, 0, 3)
	if level == snow_depth_level:
		return
	snow_depth_level = level
	if _winter.applied:
		_winter.refresh_deep()
	_save_persistent_settings()
	_push_mp_weather(false, true)

func _push_mp_weather(announce: bool = false, immediate: bool = true) -> void:
	if mp_client != null and mp_client.in_room and mp_client.is_host:
		mp_client.send_room_weather(weather.pack_mp_state(), announce, immediate)

## Labels shared by the map selector and the graphics settings.
func weather_label() -> String:
	return Loc.t("WEATHER: ", "ПОГОДА: ") + weather.title()

func snow_depth_label(level: int = -1) -> String:
	var l := snow_depth_level if level < 0 else level
	return Loc.t("SNOW DEPTH: ", "СУГРОБЫ: ") + [Loc.t("NONE", "НЕТ"), Loc.t("THIN", "МАЛЕНЬКИЕ"), Loc.t("MEDIUM", "СРЕДНИЕ"), Loc.t("DEEP", "ГЛУБОКИЕ")][clampi(l, 0, 3)]
const SETTINGS_UI_SCRIPT := preload("res://scripts/main/SettingsUI.gd")
var _settings_ui := SETTINGS_UI_SCRIPT.new(self)
const SANDBOX_PANELS_SCRIPT := preload("res://scripts/main/SandboxPanels.gd")
var _sandbox_panels := SANDBOX_PANELS_SCRIPT.new(self)
const UI_SETUP_SCRIPT := preload("res://scripts/main/UiSetup.gd")
var _ui_setup := UI_SETUP_SCRIPT.new(self)

enum View { ORBIT, COCKPIT, RAIL, FREE, DUMMY, ITEM } # ITEM: through the dashcam
const OVERLAY_MODES := ["All + Stress", "Shocks & Hydros", "Hidden", "X-Ray + Telemetry", "Skeleton + Telemetry"]
const MAX_VEHICLES := 10 # must match RoRWorld::MAX_WORLD_ACTORS
const TOUCH_JOYSTICK_SCRIPT := preload("res://scripts/TouchJoystick.gd")
const MOD_IMPORTER_SCRIPT := preload("res://scripts/ModImporter.gd")
const MOD_HUB_CLIENT_SCRIPT := preload("res://scripts/ModHubClient.gd")
const MOD_DL_MGR_SCRIPT := preload("res://scripts/ModDownloadManager.gd")
const MOD_HUB_UI_SCRIPT := preload("res://scripts/ModHubUI.gd")
const MULTIPLAYER_CLIENT_SCRIPT := preload("res://scripts/MultiplayerClient.gd")
const MULTIPLAYER_UI_SCRIPT := preload("res://scripts/MultiplayerUI.gd")
const ABOUT_UI_SCRIPT := preload("res://scripts/AboutUI.gd")
const LIGHTING := preload("res://scripts/LightingController.gd")
const CONFIGURATOR_UI_SCRIPT := preload("res://scripts/ConfiguratorUI.gd")
const HUD_LAYOUT_EDITOR_SCRIPT := preload("res://scripts/HudLayoutEditor.gd")
const SETTINGS_CFG_PATH := "user://rixof_settings.cfg"
const SCREEN_MODE := preload("res://scripts/ScreenMode.gd")
const COMPAT_REPORT_SCRIPT := preload("res://scripts/CompatReport.gd")
const MECH_LAYOUT_SCRIPT := preload("res://scripts/MechanismLayout.gd")

# Build 19: BeamNG-style Vehicle Configurator & Walk Mode state
var configurator_ui: PanelContainer = null
var is_walking: bool = false:
	set(on):
		is_walking = on
		if not on:
			on_foot.leave()
var walk_pos: Vector3 = Vector3.ZERO
var survey_map: SurveyMap = null
var _survey_map_mode_before_big: int = 0
var survey_map_pref: int = 1          # corner map shown by default (0 = off), persisted in settings
var survey_map_small_zoom: int = 2    # corner map zoom step, persisted
var walk_vel: Vector3 = Vector3.ZERO
var walk_yaw: float = 0.0
var walk_pitch: float = -0.06
var walk_grounded: bool = true
var walk_sprint: bool = false
var _walk_jump_queued: bool = false
var _walk_bob_phase: float = 0.0
var _walk_nearest_car_idx: int = -1
var _walk_nearest_car_dist: float = 999.0
var walk_overlay: Control = null
var walk_joystick: Control = null
var walk_right_pad: Control = null
var walk_btn_jump: PanelContainer = null
var walk_btn_sprint: Button = null
var walk_btn_view: Button = null
var walk_btn_enter: Button = null
var walk_handles_layer: Control = null
var _walk_handle_buttons: Array[Button] = []

const SHADER_SOURCES := preload("res://scripts/main/ShaderSources.gd")
const FLEX_STANDARD_SHADER_CODE := SHADER_SOURCES.FLEX_STANDARD_SHADER_CODE
const FLEX_GLASS_SHADER_CODE := SHADER_SOURCES.FLEX_GLASS_SHADER_CODE
const MIRROR_SURFACE_SHADER_CODE := SHADER_SOURCES.MIRROR_SURFACE_SHADER_CODE
const WATER_SHADER_CODE := SHADER_SOURCES.WATER_SHADER_CODE
const TERRAIN_SPLAT_8_SHADER_CODE := SHADER_SOURCES.TERRAIN_SPLAT_8_SHADER_CODE
const GRASS_TUFT_SHADER_CODE := SHADER_SOURCES.GRASS_TUFT_SHADER_CODE
const TERRAIN_SPLAT_SHADER_CODE := SHADER_SOURCES.TERRAIN_SPLAT_SHADER_CODE

enum AppState { MENU, MAP_SELECT, VEHICLE_SELECT, MODS, MULTIPLAYER, SETTINGS, PLAYING, PAUSED, ABOUT }

@onready var sim_node: RoRSimulationNode = $RoRSimulationNode
@onready var world_env: WorldEnvironment = $WorldEnvironment
@onready var sun_light: DirectionalLight3D = $DirectionalLight3D
@onready var camera: Camera3D = $Camera3D
@onready var terrain_mesh_inst: MeshInstance3D = $TerrainMesh
@onready var terrain_objects_root: Node3D = $TerrainObjectsRoot
@onready var obstacles_root: Node3D = $ObstaclesRoot
@onready var vehicles_root: Node3D = $VehiclesRoot
@onready var effects_root: Node3D = $EffectsRoot
@onready var tire_effects: Node3D = $TireEffects
@onready var vehicle_audio: Node = $VehicleAudio
@onready var dash_viewport: SubViewport = $DashViewport
@onready var dash_gauges: Control = $DashViewport/DashGauges

# UI Panels
@onready var ui_layer: CanvasLayer = $UILayer
@onready var main_menu_panel: PanelContainer = $UILayer/MainMenuPanel
@onready var map_selector_panel: PanelContainer = $UILayer/MapSelectorPanel
@onready var vehicle_selector_panel: PanelContainer = $UILayer/VehicleSelectorPanel
@onready var settings_panel: PanelContainer = $UILayer/SettingsPanel
@onready var pause_panel: PanelContainer = $UILayer/PausePanel
@onready var hud_root: Control = $UILayer/HUDRoot
@onready var radial_menu: Control = $UILayer/RadialMenu
@onready var boot_splash: Control = $UILayer/BootSplashOverlay
@onready var hardware_notice: Control = $UILayer/HardwareNoticeOverlay
@onready var btn_menu_garage: Button = $UILayer/MainMenuPanel/VBox/BtnGarage

# Map selector
@onready var map_scroll: ScrollContainer = $UILayer/MapSelectorPanel/VBox/Scroll
@onready var map_grid: GridContainer = $UILayer/MapSelectorPanel/VBox/Scroll/Grid
@onready var map_selected_info: Label = $UILayer/MapSelectorPanel/VBox/Footer/SelectedInfo
@onready var btn_map_load: Button = $UILayer/MapSelectorPanel/VBox/Footer/BtnMapLoad
@onready var btn_map_back: Button = $UILayer/MapSelectorPanel/VBox/Header/BtnMapBack

# BeamNG-style Vehicle Selector (Models -> Configurations) + Specs Inspector
@onready var vehicle_heading: Label = $UILayer/VehicleSelectorPanel/VBox/Header/Heading
@onready var vehicle_scroll: ScrollContainer = $UILayer/VehicleSelectorPanel/VBox/BodySplit/Scroll
@onready var vehicle_grid: GridContainer = $UILayer/VehicleSelectorPanel/VBox/BodySplit/Scroll/Grid
@onready var vehicle_slot_count_label: Label = $UILayer/VehicleSelectorPanel/VBox/Header/SlotCountLabel
@onready var btn_vehicle_back: Button = $UILayer/VehicleSelectorPanel/VBox/Header/BtnVehicleBack
@onready var specs_panel: PanelContainer = $UILayer/VehicleSelectorPanel/VBox/BodySplit/SpecsPanel
@onready var specs_preview: TextureRect = $UILayer/VehicleSelectorPanel/VBox/BodySplit/SpecsPanel/VBox/PreviewImage
@onready var specs_title: Label = $UILayer/VehicleSelectorPanel/VBox/BodySplit/SpecsPanel/VBox/TitleLabel
@onready var specs_list: VBoxContainer = $UILayer/VehicleSelectorPanel/VBox/BodySplit/SpecsPanel/VBox/SpecsList
@onready var btn_vehicle_replace: Button = $UILayer/VehicleSelectorPanel/VBox/BodySplit/SpecsPanel/VBox/ActionButtons/BtnVehicleReplace
@onready var btn_vehicle_spawn_new: Button = $UILayer/VehicleSelectorPanel/VBox/BodySplit/SpecsPanel/VBox/ActionButtons/BtnVehicleSpawnNew

# Floating Vehicle Commands Panel (opened via Radial Menu -> COMMANDS)
@onready var commands_panel: PanelContainer = $UILayer/HUDRoot/CommandsPanel
@onready var commands_scroll: ScrollContainer = $UILayer/HUDRoot/CommandsPanel/VBox/Scroll
@onready var commands_list: VBoxContainer = $UILayer/HUDRoot/CommandsPanel/VBox/Scroll/CmdList
@onready var commands_bulk_row: HBoxContainer = $UILayer/HUDRoot/CommandsPanel/VBox/BulkRow
@onready var btn_cmd_close: Button = $UILayer/HUDRoot/CommandsPanel/VBox/Header/BtnClose
@onready var btn_cmd_all_open: Button = $UILayer/HUDRoot/CommandsPanel/VBox/BulkRow/BtnAllOpen
@onready var btn_cmd_all_close: Button = $UILayer/HUDRoot/CommandsPanel/VBox/BulkRow/BtnAllClose

# BeamNG-style Live Vehicle Damage Illustration Widget + Signals Pull-Out Drawer + Floating Vehicle Panel
@onready var damage_panel: PanelContainer = $UILayer/HUDRoot/DamagePanel
@onready var damage_diagram: Control = $UILayer/HUDRoot/DamagePanel/DamageDiagram
@onready var signals_dropdown: PanelContainer = $UILayer/HUDRoot/SignalsDropdown
@onready var btn_headlights: Button = $UILayer/HUDRoot/SignalsDropdown/HBox/Headlights
@onready var btn_sig_left: Button = $UILayer/HUDRoot/SignalsDropdown/HBox/BtnSigLeft
@onready var btn_sig_hazard: Button = $UILayer/HUDRoot/SignalsDropdown/HBox/BtnSigHazard
@onready var btn_sig_right: Button = $UILayer/HUDRoot/SignalsDropdown/HBox/BtnSigRight
@onready var vehicle_panel: PanelContainer = $UILayer/HUDRoot/VehiclePanel
@onready var btn_veh_close: Button = $UILayer/HUDRoot/VehiclePanel/VBox/Header/BtnClose
@onready var lbl_power_status: Label = $UILayer/HUDRoot/VehiclePanel/VBox/PowerRow/LblPower
@onready var btn_power_toggle: Button = $UILayer/HUDRoot/VehiclePanel/VBox/PowerRow/BtnPowerToggle
@onready var lbl_engine_status: Label = $UILayer/HUDRoot/VehiclePanel/VBox/EngineRow/LblEngine
@onready var btn_engine_toggle: Button = $UILayer/HUDRoot/VehiclePanel/VBox/EngineRow/BtnEngineToggle

# HUD TopBar (Floating BeamNG Pills, zero emojis)
@onready var top_bar: Control = $UILayer/HUDRoot/TopBar
@onready var status_pill: PanelContainer = $UILayer/HUDRoot/TopBar/StatusPill
@onready var action_pill: PanelContainer = $UILayer/HUDRoot/TopBar/ActionPill
@onready var telemetry_label: Label = $UILayer/HUDRoot/TopBar/StatusPill/HBox/TelemetryLabel
@onready var damage_badge: Label = $UILayer/HUDRoot/TopBar/StatusPill/HBox/DamageBadge
@onready var radial_btn: Button = $UILayer/HUDRoot/TopBar/ActionPill/HBox/BtnRadial
@onready var cam_btn: Button = $UILayer/HUDRoot/TopBar/ActionPill/HBox/BtnCam
@onready var switch_car_btn: Button = $UILayer/HUDRoot/TopBar/ActionPill/HBox/BtnSwitchCar
@onready var slowmo_btn: Button = $UILayer/HUDRoot/TopBar/ActionPill/HBox/BtnSlowMo
@onready var signals_btn: Button = $UILayer/HUDRoot/TopBar/ActionPill/HBox/BtnSignals
@onready var slowmo_dropdown: PanelContainer = $UILayer/HUDRoot/SlowMoDropdown
@onready var slowmo_label: Label = $UILayer/HUDRoot/SlowMoDropdown/VBox/TitleLabel
@onready var slowmo_slider: HSlider = $UILayer/HUDRoot/SlowMoDropdown/VBox/Slider
@onready var reset_btn: Button = $UILayer/HUDRoot/TopBar/ActionPill/HBox/BtnReset
@onready var pause_btn: Button = $UILayer/HUDRoot/TopBar/ActionPill/HBox/BtnPause
@onready var menu_btn: Button = $UILayer/HUDRoot/TopBar/ActionPill/HBox/BtnMenu
@onready var gauge_cluster: Control = $UILayer/HUDRoot/BottomControls/GaugeCluster

# Driving controls (ergonomic two-thumb layout: Left = Steer + Analog Clutch, Right = Gas/Brake + Gears + Handbrake)
@onready var left_controls_group: Control = $UILayer/HUDRoot/BottomControls/LeftControlsGroup
@onready var right_controls_group: Control = $UILayer/HUDRoot/BottomControls/RightControlsGroup
@onready var left_pad: Control = $UILayer/HUDRoot/BottomControls/LeftControlsGroup/LeftPad
@onready var right_pad: Control = $UILayer/HUDRoot/BottomControls/RightControlsGroup/RightPad
@onready var btn_steer_left: Control = $UILayer/HUDRoot/BottomControls/LeftControlsGroup/LeftPad/BtnSteerLeft
@onready var btn_steer_right: Control = $UILayer/HUDRoot/BottomControls/LeftControlsGroup/LeftPad/BtnSteerRight
@onready var btn_handbrake: Control = $UILayer/HUDRoot/BottomControls/RightControlsGroup/BtnHandbrake
var btn_wheelie: PanelContainer = null
var _wheelie_cache_ai: int = -2
var _wheelie_cache_slot: Variant = null
var _wheelie_cache_allowed: bool = false
@onready var btn_clutch: Control = $UILayer/HUDRoot/BottomControls/LeftControlsGroup/BtnClutch
@onready var analog_clutch_pedal: Control = $UILayer/HUDRoot/BottomControls/LeftControlsGroup/BtnClutch/AnalogClutch
@onready var btn_gas: Control = $UILayer/HUDRoot/BottomControls/RightControlsGroup/RightPad/BtnGas
@onready var btn_brake: Control = $UILayer/HUDRoot/BottomControls/RightControlsGroup/RightPad/BtnBrake
@onready var btn_reverse: Control = $UILayer/HUDRoot/BottomControls/RightControlsGroup/BtnReverse
@onready var btn_gear_up: Button = $UILayer/HUDRoot/BottomControls/RightControlsGroup/ManualGears/BtnGearUp
@onready var btn_gear_down: Button = $UILayer/HUDRoot/BottomControls/RightControlsGroup/ManualGears/BtnGearDown
@onready var manual_gears_box: Control = $UILayer/HUDRoot/BottomControls/RightControlsGroup/ManualGears

# Tabbed Settings widgets (GAMEPAD tab appears dynamically when a controller is connected!)
@onready var btn_tab_gameplay: Button = $UILayer/SettingsPanel/VBox/TabsBar/BtnTabGameplay
@onready var btn_tab_graphics: Button = $UILayer/SettingsPanel/VBox/TabsBar/BtnTabGraphics
@onready var btn_tab_audio: Button = $UILayer/SettingsPanel/VBox/TabsBar/BtnTabAudio
@onready var btn_tab_gamepad: Button = $UILayer/SettingsPanel/VBox/TabsBar/BtnTabGamepad
@onready var tab_gameplay: Control = $UILayer/SettingsPanel/VBox/TabGameplay
@onready var tab_graphics: Control = $UILayer/SettingsPanel/VBox/TabGraphics
@onready var tab_audio: Control = $UILayer/SettingsPanel/VBox/TabAudio
@onready var tab_gamepad: ScrollContainer = $UILayer/SettingsPanel/VBox/TabGamepad
@onready var lbl_gp_device: Label = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/LblGamepadDevice
@onready var btn_dz_down: Button = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/DeadzoneRow/BtnDzDown
@onready var lbl_dz_val: Label = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/DeadzoneRow/LblDzVal
@onready var btn_dz_up: Button = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/DeadzoneRow/BtnDzUp
@onready var btn_lin_down: Button = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/LinRow/BtnLinDown
@onready var lbl_lin_val: Label = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/LinRow/LblLinVal
@onready var btn_lin_up: Button = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/LinRow/BtnLinUp
@onready var btn_gp_layout: Button = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/BtnGpLayout
@onready var btn_gp_autohide: Button = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/BtnGpAutoHide
@onready var btn_gp_rumble: Button = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/BtnGpRumble
@onready var gp_guide_card: PanelContainer = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/GuideCard
@onready var lbl_gp_guide: Label = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/GuideCard/GuideVBox/LblGpGuide
@onready var btn_sens_down: Button = $UILayer/SettingsPanel/VBox/TabGameplay/SensRow/BtnSensDown
@onready var sens_val_label: Label = $UILayer/SettingsPanel/VBox/TabGameplay/SensRow/LblSensVal
@onready var btn_sens_up: Button = $UILayer/SettingsPanel/VBox/TabGameplay/SensRow/BtnSensUp
@onready var btn_scale_down: Button = $UILayer/SettingsPanel/VBox/TabGameplay/UiScaleRow/BtnScaleDown
@onready var scale_val_label: Label = $UILayer/SettingsPanel/VBox/TabGameplay/UiScaleRow/LblScaleVal
@onready var btn_scale_up: Button = $UILayer/SettingsPanel/VBox/TabGameplay/UiScaleRow/BtnScaleUp
@onready var btn_gearbox_mode: Button = $UILayer/SettingsPanel/VBox/TabGameplay/BtnGearbox
@onready var btn_auto_start: Button = $UILayer/SettingsPanel/VBox/TabGameplay/BtnAutoStart
@onready var btn_gfx_preset: Button = $UILayer/SettingsPanel/VBox/TabGraphics/BtnGfxPreset
@onready var btn_render_scale: Button = $UILayer/SettingsPanel/VBox/TabGraphics/BtnRenderScale
@onready var btn_dynamic_resolution: Button = $UILayer/SettingsPanel/VBox/TabGraphics/BtnDynamicResolution
@onready var btn_anti_aliasing: Button = $UILayer/SettingsPanel/VBox/TabGraphics/BtnAntiAliasing
@onready var btn_shadows: Button = $UILayer/SettingsPanel/VBox/TabGraphics/BtnShadows
@onready var btn_view_dist: Button = $UILayer/SettingsPanel/VBox/TabGraphics/BtnViewDist
@onready var btn_beam_mode: Button = $UILayer/SettingsPanel/VBox/TabGraphics/BtnBeamOverlay
@onready var btn_tire_smoke: Button = $UILayer/SettingsPanel/VBox/TabGraphics/BtnTireSmoke
@onready var btn_skidmarks: Button = $UILayer/SettingsPanel/VBox/TabGraphics/BtnSkidmarks
@onready var vol_slider: HSlider = $UILayer/SettingsPanel/VBox/TabAudio/VolRow/VolSlider
@onready var vol_val_label: Label = $UILayer/SettingsPanel/VBox/TabAudio/VolRow/LblVolVal
@onready var settings_back_btn: Button = $UILayer/SettingsPanel/VBox/BtnBack

# Dynamically discovered catalogs (zero hardcode!)
var VEHICLE_CATALOG: Array = []
var TERRAIN_CATALOG: Array = []

var app_state: AppState = AppState.MENU
var return_state: AppState = AppState.MENU
var selected_terrain_idx: int = 0
var pending_terrain_idx: int = 0
var map_showing_spawns: bool = false
var selected_spawn_id: String = ""
var pending_spawn_idx: int = 0
var map_default_spawns: Dictionary = {} # terrain_id -> spawn_id (persisted in rixof_settings.cfg)
var btn_map_set_default: Button = null
var map_spawn_card_panels: Array = []
var selected_vehicle_idx: int = 0
var selected_config_idx: int = 0
var pending_vehicle_idx: int = 0
var pending_config_idx: int = 0
var garage_showing_configs: bool = false
var garage_snowmen: bool = false     # the configurations on show are snowmen (scripts/main/Snowmen.gd), not those of a vehicle
var pending_snowman: int = 0
var garage_category_filter: String = "all" # "all", "vehicle", "trailer", "prop"
var garage_filter_bar: HBoxContainer = null
var garage_filter_btns: Dictionary = {}
var garage_visible_vehicle_indices: Array = []

# Mod Hub + Global Download Manager + Developer Mode (persisted in user://rixof_settings.cfg)
var developer_mode: bool = false
var _fetching_mod_covers: Dictionary = {}
var modhub_api_url: String = "https://repo-rixof.nyxora.top"
var mod_hub_client: ModHubClient = null
var mod_download_manager: ModDownloadManager = null
var mod_hub_ui: ModHubUI = null
var btn_menu_mods: Button = null
var mods_panel: PanelContainer = null
var mods_list_vbox: VBoxContainer = null
var mods_dev_popup: PanelContainer = null
var btn_mods_dev_toggle: Button = null
var btn_mods_import_zip: Button = null
var lbl_mods_dev_hint: Label = null
var mods_progress_box: PanelContainer = null
var mods_progress_bar: ProgressBar = null
var mods_status_label: Label = null
var _mod_importer: RefCounted = null

# Multiplayer (5-player rooms, RoRnet soft-body sync, Mod Hub auto-sync + local ZIP proxy)
var mp_server_url: String = "https://mp-rixof.nyxora.top"
var mp_nickname: String = ""
var mp_nickname_set: bool = false
var mp_client: MultiplayerClient = null
var mp_ui: MultiplayerUI = null
var about_ui: ABOUT_UI_SCRIPT = null
var btn_menu_about: Button = null
var btn_menu_multiplayer: Button = null

var loaded_terrain_idx: int = -1
var command_bindings := preload("res://scripts/main/CommandBindings.gd").new(self)
var clean_hud := false
var command_row_widgets: Array = []
# Vehicle compatibility report popup + RoR section configs (sectionconfig) chosen in the garage
var compat_overlay: Control = null
var _compat_pending_summary: Dictionary = {}
var section_config_choice: Dictionary = {} # "<family id>/<config id>" -> section config name (persisted)
var garage_config_cards: Array = [] # garage step-2 card index -> {"c_idx": int, "section": String}
# Adaptive mechanism menu (cranes, excavators, loaders...): grouped layout of the commands panel
var mech_panel_auto_open: bool = false # Settings: open the mechanism panel when entering such a vehicle (off by default: keeps previews/screenshots clean)
var commands_view_list: bool = false # user switched the commands panel to the flat list
var mech_widgets: Array = [] # live-update records of the grouped layout
var _mech_layout: Dictionary = {}
var _mech_hold_keys: Dictionary = {} # pointer id (touch index / -1 mouse / -2 gamepad) -> command key
var _mech_auto_opened: Dictionary = {}
var _mech_autoopen_pending: bool = false
var _cmd_live_accum: float = 0.0
var _btn_cmd_view_mode: Button = null
var btn_mech_auto_open: Button = null
var couplers_panel: PanelContainer = null
var couplers_scroll: ScrollContainer = null
var couplers_list: VBoxContainer = null
var coupler_row_widgets: Array = []
var couplers_viz_root: Node3D = null
var _coupler_marker_pool: Array = []
var _coupler_link_pool: Array = []
var _coupler_pulse_t: float = 0.0
var _coupler_last_sig: String = ""
var _tow_marker_flash_timer: float = 0.0
var _last_radio_load_actor: int = -1
var sound_volume: float = 0.80
var _damage_poll_counter: int = 0
var mods_scroll: ScrollContainer = null
var _ui_scroll_target: ScrollContainer = null
var _ui_scroll_touch_id: int = -999
var _ui_scroll_accum: float = 0.0
var _cmd_scroll_touch_id: int = -999
var _cmd_scroll_accum: float = 0.0
const TOUCH_SCROLL_SCRIPT := preload("res://scripts/TouchScroll.gd")
var touch_scroll: Node = null # gesture layer: swipe-to-scroll / tap / hold for all ScrollContainers

# Desktop PC Controls tab & auto-hide touch HUD + Camera Zoom state
var pc_show_touch_hud: bool = false
var _force_desktop_mode: bool = false
var btn_tab_controls: Button = null
var tab_controls: ScrollContainer = null
var btn_pc_touch_hud: Button = null
var pad_guide: VBoxContainer
var pad_guide_layout := -1
const CAM_DIST_MIN := 2.4
const CAM_DIST_MAX := 38.0
var _orbit_touch_positions: Dictionary = {}
var _pinch_prev_dist: float = 0.0

var steering_sensitivity: float = 1.0
var ui_scale_auto: bool = true
var ui_scale_manual: float = 1.0
var ui_scale_effective: float = 1.0
var gearbox_mode: int = 0 # 0=AUTO, 1=SEMI-AUTO (own gears, automatic clutch), 2=MANUAL
var brake_reverses := false # holding the brake at a standstill engages reverse (upstream "arcade controls")
var btn_brake_reverses: Button
var btn_driver_in_cabin: Button
var btn_people_gear: Button
var btn_first_person: Button
var auto_start_engine: bool = true
# 0 = VSync (display refresh rate, no tearing, lowest power on phones)
const FRAME_LIMITS := [0, 30, 60, 120, 240]
var frame_limit := 60
var gauge_anchor := Vector2(0.5, 1.0)
var gauge_zoom := 1.0
var hud_edge_margin := 0.0
var hud_custom_layout: Dictionary = {} # item_id -> {"anchor": Vector2, "scale": float}
var hud_free_layer: Control = null
var _hud_controls_detached: bool = false
var _edge_margin_lbl: Label = null
var gauge_editor: Control

const HUD_LAYOUT_BASE_SIZES := {
	"steer_left": Vector2(158, 126),
	"steer_right": Vector2(158, 126),
	"wheel": Vector2(236, 236),
	"clutch": Vector2(158, 138),
	"gas": Vector2(122, 156),
	"brake": Vector2(134, 124),
	"handbrake": Vector2(122, 68),
	"wheelie": Vector2(122, 62),
	"reverse": Vector2(134, 70),
	"gears": Vector2(134, 138),
	"gauges": Vector2(284, 126),
	"map": Vector2(176, 176),
	"damage": Vector2(92, 184),
	"dummy_injury": Vector2(114, 152),
	"brake_temp": Vector2(114, 128),
	"tire_temp": Vector2(128, 134),
	"g_meter": Vector2(118, 132),
	"perf_timer": Vector2(152, 108),
	"drivetrain": Vector2(154, 110),
	"messages": Vector2(260, 88),
}
var menu_nav := preload("res://scripts/MenuNavigation.gd").new()

var active_settings_tab: int = 0 # 0=GAMEPLAY, 1=GRAPHICS, 2=AUDIO
var overlay_mode: int = 2
var camera_mode: int = View.ORBIT
var cockpit_index := 0
var rail_position := 0.5
var physics_frozen := false
var _world_clock := 0.0     # seconds, see _run_world_clock()
var btn_simplified_traffic: Button = null
var _simplified_traffic_hint: Label = null
var btn_gauge_editor: Button = null
var keyboard_handbrake := false
var saved_parking_brake := false
var time_scale: float = 1.0
var _startup_ready: bool = false
var _hook_toggle_btn: Button = null
var _hook_last_locked: int = -1
var _tie_toggle_btn: Button = null
var _tie_last_count: int = -1
var _tie_rows: Array = []   # [{owner, btn, lbl, crane, total, last}] ties of the active vehicle and what it tows

var cam_orbit_yaw: float = 0.55
var cam_orbit_pitch: float = 0.20
var cam_orbit_dist: float = 5.2
var orbit_heading := 0.0
var orbit_velocity := Vector3.ZERO
var smoothed_cam_target: Vector3 = Vector3.ZERO
var camera_static: bool = true # Static Orbit only (dynamic drift-sway camera permanently removed!)
var btn_camera_style: Button = null
var cam_auto_return: bool = true
var cam_reverse_look: bool = true
var camera_dynamic_fpv: bool = false # false = Classic (static), true = Dynamic (look-to-apex, G-force head sway, bumps, speed FOV)
var dynamic_cockpit_cam = preload("res://scripts/main/DynamicCockpitCam.gd").new()
var _fpv_cam_style_buttons: Array[Button] = []
var _fpv_cam_style_hint: Label = null
var btn_cam_auto_return: Button = null
var btn_cam_reverse_look: Button = null
var _cam_manual_hold: float = 0.0
var _cam_reverse_active: bool = false


# Per-actor visual slots (supports up to 5 simultaneous vehicles!)
var vehicle_slots: Array = []
var texture_cache: Dictionary = {}
var flex_std_shader: Shader
var flex_glass_shader: Shader
var flex_std_low: Shader
## Traffic cars: the same paint shader without per-instance uniforms (GL allows only ~256
## meshes with instance uniforms in total, 16 slots each).
var flex_std_ni: Shader = null
var flex_std_ni_low: Shader = null
var flex_glass_low: Shader
var flex_panes_low: Shader
var _lod_in_cockpit := false
var _lod_cockpit_index := -1
var fallback_body_mat: StandardMaterial3D
var fallback_wheel_mat: StandardMaterial3D
var fallback_beam_mat: StandardMaterial3D
var xray_beam_mat: StandardMaterial3D
var xray_telemetry_panel: PanelContainer = null
var xray_telemetry_label: Label = null

# Lightweight explosion flash effects (zero Light3D light sources!)
var active_blasts: Array = []
var terrain_chunks_root: Node3D = null
var _terrain_chunk_records: Array = [] # [{node, mesh_hi, mesh_lo, center, is_hi}]
var _terrain_lod_counter: int = 0
var water_mesh_inst: MeshInstance3D = null
var _terrain_chunk_radius: float = 360.0
var _is_large_terrain: bool = false
var _terrain_uv_scroll_mats: Array = [] # [{mat: StandardMaterial3D, u: float, v: float}]
var _terrain_textured_mats: Array[StandardMaterial3D] = [] # map object materials; texture filter follows the preset
# Built-in Live Performance Profiler HUD (visible when Developer Mode is enabled or toggled via F3!)
var profiler_panel: PanelContainer = null
var profiler_label: Label = null
var profiler_overlay_enabled: bool = false
var _prof_phys_ms: float = 0.0
# Physics runs on a worker thread between frames: _process queues the step and kicks it off as the
# last thing in the frame, so it overlaps rendering. Visuals show the previous step's result.
var async_physics := true
var _pending_sim_dt := -1.0
var _prof_vis_ms: float = 0.0
var _prof_fx_ms: float = 0.0
var _prof_hud_ms: float = 0.0
var _prof_frame_ms: float = 16.7
var _prof_measure_enabled: bool = false
const DYNAMIC_TARGETS := [0, 30, 60]
var dynamic_target_fps := 0
var _scale_pressure := 0.0
var _gpu_pressure := 0.0
var _gpu_relief := false
var _prof_traffic_ms := 0.0
var _prof_snow_ms := 0.0
var _prof_mission_ms := 0.0
var _prof_telemetry_ms := 0.0
var _prof_wait_total := 0.0
var _prof_wait_ms := 0.0
var _prof_hi_chunks: int = 0
# Graphics settings (zero impact on 2000 Hz soft-body physics!)
const RENDER_SCALE_VALUES := [0.50, 0.65, 0.75, 0.85, 1.00]
const RENDER_SCALE_LABELS := ["50%", "65%", "75%", "85%", "100%"]
const SHADOW_LABELS := ["OFF", "LOW", "HIGH"]
const VIEW_DIST_LABELS := ["VERY NEAR", "NEAR", "MEDIUM", "FAR"]
const VIEW_DIST_FAR := [200.0, 320.0, 420.0, 880.0]
const VIEW_DIST_OBJ_SCALE := [0.35, 0.60, 0.78, 1.00]
const GFX_SCHEMA_VERSION := 2
const GFX_PRESET_LABELS := ["VERY LOW", "LOW", "MEDIUM", "HIGH", "CUSTOM"]
var gfx_preset: int = 3 # 0=VERY LOW, 1=LOW, 2=MEDIUM, 3=HIGH, 4=CUSTOM
var render_scale_idx: int = 4 # 0=50%, 1=65%, 2=75%, 3=85%, 4=100%
var shadow_quality: int = 2 # 0=OFF, 1=LOW, 2=HIGH
const AA_LABELS := ["AUTO", "OFF", "FXAA", "MSAA 2X", "MSAA 4X"]
var aa_mode: int = 0 # 0=AUTO (by preset), 1=OFF, 2=FXAA, 3=MSAA 2X, 4=MSAA 4X
var view_distance_idx: int = 3 # 0=VERY NEAR, 1=NEAR, 2=MEDIUM, 3=FAR
var _has_saved_gfx_settings: bool = false
const TIRE_FX := preload("res://scripts/TireEffects.gd")
var tire_smoke_quality: int = 2
var skidmarks_quality: int = 2  # 0=OFF, 1=LOW, 2=MEDIUM, 3=HIGH
const TIME_OF_DAY_LABELS := ["DAY", "SUNSET", "NIGHT"]
const REFLECT_MIRROR_LABELS := ["OFF", "LOW", "MEDIUM", "HIGH"]
var time_of_day: int = 0 # derived phase of time_hours: 0=DAY, 1=SUNSET/DAWN, 2=NIGHT
var time_hours: float = 13.0 # clock time driving the sun, sky and headlights
var time_flow_enabled: bool = false # let the clock run (1 game hour per 2 real minutes)
var _tod_weights: Dictionary = {"dusk": 0.0, "night": 0.0}
var _time_flow_accum: float = 0.0
var _mp_saved_time_valid: bool = false
var _mp_saved_time_hours: float = 13.0
var _mp_saved_time_flow: bool = false
var _mp_saved_weather_valid: bool = false
var _mp_saved_weather: Dictionary = {}
var _mp_saved_winter: bool = false
var _mp_saved_snow_depth: int = 2
var slider_time_of_day: HSlider = null
var lbl_time_of_day: Label = null
var btn_time_flow: Button = null
var reflections_quality: int = 2 # 0=OFF, 1=LOW, 2=MEDIUM, 3=HIGH
var mirrors_quality: int = 2 # 0=OFF, 1=LOW, 2=MEDIUM, 3=HIGH
var btn_reflections: Button = null
var btn_mirrors: Button = null
var btn_winter: Button = null
var btn_weather: Button = null
var btn_snow_depth: Button = null
## Map selector SEASON row (SeasonPicker); applied on LOAD & DRIVE.
var season_picker: HBoxContainer = null
const SEASON_PICKER_SCRIPT := preload("res://scripts/main/SeasonPicker.gd")
const GARAGE_SAVES_SCRIPT := preload("res://scripts/main/GarageSaves.gd")
## Player's saved builds (MY BUILDS tab in the vehicle selector).
var garage_saves: RefCounted = null
var pending_save_id := ""
const RADIO_SCRIPT := preload("res://scripts/main/RadioPlayer.gd")
const RADIO_PANEL_SCRIPT := preload("res://scripts/main/RadioPanel.gd")
## Car radio (player's own music) + its in-car panel and the settings button.
var radio: Node = null
var radio_panel: PanelContainer = null
var btn_radio_folder: Button = null
## Settings -> Audio mix sliders: "engine" / "effects" / "radio" -> HSlider
var mix_sliders: Dictionary = {}
var mix_engine_volume := 1.0
var mix_effects_volume := 1.0

func get_mix_volume(key: String) -> float:
	match key:
		"engine": return mix_engine_volume
		"effects": return mix_effects_volume
		"radio": return radio.volume if radio != null else 0.8
		"radio_out": return radio.volume_out if radio != null else 0.8
	return 1.0

## Sound mix volume (0..1.5); also used by the radio panel's slider.
func set_mix_volume(key: String, v: float, save := true) -> void:
	v = clampf(v, 0.0, 1.5)
	match key:
		"engine": mix_engine_volume = v
		"effects": mix_effects_volume = v
		"radio":
			if radio != null:
				radio.set_volume(v)
		"radio_out":
			if radio != null:
				radio.set_volume_out(v)
	if vehicle_audio != null and vehicle_audio.has_method("set_mix"):
		vehicle_audio.set_mix(mix_engine_volume, mix_effects_volume)
	var sl: HSlider = mix_sliders.get(key)
	if sl != null and absf(sl.value - v * 100.0) > 0.5:
		sl.set_value_no_signal(v * 100.0)
	if save:
		_save_persistent_settings()
var btn_frame_limit: Button = null
var btn_fog_lights: Button = null
var btn_beacons: Button = null
var _tab_gameplay_scroll: ScrollContainer = null
var _tab_graphics_scroll: ScrollContainer = null
var _tab_audio_scroll: ScrollContainer = null
var _car_reflection_probe: ReflectionProbe = null
var _probe_last_pos: Vector3 = Vector3(1e9, 1e9, 1e9)
var _probe_refresh_timer: float = 0.0
var _probe_force_refresh: bool = true
var _mirror_shader: Shader = null
var _active_videocams: Array = [] # [{vp, cam, mat_name, is_mirror, mat_shader, orig_mats: [{mi, surf, mat}]}]
var _mirror_sun: DirectionalLight3D = null
const MIRROR_SUN_LAYER := 1 << 17
var live_repair_enabled: bool = false # Gameplay toggle: OFF by default!
var _live_repair_holding: bool = false
var _live_repair_auto_timer: float = 0.0
var btn_live_repair: Button = null
var btn_time_of_day: Button = null
const TOUCH_WHEEL_SCRIPT = preload("res://scripts/TouchSteeringWheel.gd")
const PHOTO_WATERMARK_SCRIPT = preload("res://scripts/PhotoWatermarkOverlay.gd")
const STEERING_MODE_LABELS := ["BUTTONS", "WHEEL", "TILT"]
var steering_mode: int = 0 # 0=BUTTONS, 1=WHEEL, 2=TILT
var tilt_sensitivity: float = 1.0
var _tilt_sens_lbl: Label = null
var touch_steering_wheel: Control = null
var _wheel_touch_id: int = -999
var tilt_indicator_panel: PanelContainer = null
var tilt_indicator_bar: ColorRect = null
var _tilt_steer_smooth: float = 0.0
var _sim_tilt_override: float = -99.0
var fire_enabled: bool = true
var show_cockpit_hud_gauges: bool = true
var show_fps_counter: bool = false
var show_vehicle_name: bool = false
var show_damage_counter: bool = true
var show_damage_diagram := true
var show_dummy_injury_panel := false
var show_brake_temp_widget := false
var show_tire_temp_widget := false
var show_g_meter_widget := false
var show_perf_timer_widget := false
var show_drivetrain_widget := false
var show_messages_widget := true
var _messages_preview_active := false
var _hud_editor_from_settings := true
var hud_minimal_gauges: bool = true
var ui_theme_id: String = "graphite"
var ui_theme_chosen: bool = false
var theme_picker: Control = null
var btn_ui_theme: Button = null
const THEME_PICKER_SCRIPT := preload("res://scripts/ThemePickerOverlay.gd")
var btn_show_fps: Button = null
var survey_map_slot: Control = null  # layout placeholder the corner map draws into
var btn_show_vehicle_name: Button = null
var btn_show_damage_counter: Button = null
var btn_show_damage_diagram: Button = null
var dummy_injury_panel: Control = null
var brake_temp_widget: Control = null
var tire_temp_widget: Control = null
var g_meter_widget: Control = null
var perf_timer_widget: Control = null
var drivetrain_widget: Control = null
var btn_hud_gauge_style: Button = null
var _menu_context_car_lbl: Label = null
var _menu_context_cfg_lbl: Label = null
var _menu_context_map_lbl: Label = null
var photo_watermark_enabled: bool = true
var tracks_lifetime_idx: int = 1 # 0=30s, 1=60s, 2=3m, 3=INF
var saved_slowmo_scale: float = 0.50 # Quick slow-mo toggle target (defaults to half-speed 0.5x!)
var language_code: String = "en" # "en" or "ru" (auto-detected from OS locale on first launch)
var quick_slowmo_btn: Button = null
## Top bar "FM": opens / closes the compact radio panel (visible once opened or played in this session).
var quick_radio_btn: Button = null
var _radio_session_active: bool = false
var _last_has_light_power: bool = true
## Missions mode (map selector MODE row): AngelScript missions, board, checkpoints.
const MISSIONS_SCRIPT := preload("res://scripts/main/MissionManager.gd")
const TRAFFIC_SCRIPT := preload("res://scripts/main/TrafficManager.gd")
const BULK_CARGO_SCRIPT := preload("res://scripts/main/BulkCargo.gd")
const SIREN_SCRIPT := preload("res://scripts/main/SirenBeacons.gd")
const TRAFFIC_PANEL_SCRIPT := preload("res://scripts/main/TrafficPanel.gd")
## AI traffic (BETA) + its panel (top bar "ТРАФИК").
var traffic: Node = null
var bulk_cargo: Node = null
var siren: RefCounted = null
var btn_siren: Button = null
var btn_wipers: WiperButton = null
var btn_washer: WiperButton = null
var traffic_panel: PanelContainer = null
const VEHICLE_AI_SCRIPT := preload("res://scripts/main/VehicleAI.gd")
const AI_PANEL_SCRIPT := preload("res://scripts/main/AiPanel.gd")
const WEATHER_PANEL_SCRIPT := preload("res://scripts/main/WeatherPanel.gd")
var vehicle_ai: Node = null
var ai_panel: PanelContainer = null
var weather_panel: PanelContainer = null
var quick_traffic_btn: Button = null
var quick_air_btn: Button = null
var air_panel: PanelContainer = null
const AIR_SUSPENSION_PANEL_SCRIPT := preload("res://scripts/main/AirSuspensionPanel.gd")
const MODE_PICKER_SCRIPT := preload("res://scripts/main/ModePicker.gd")
var missions: Node = null
var mode_picker: HBoxContainer = null
var missions_mode := false
var mission_map_points: Array = []      # drawn by SurveyMap
var quick_missions_btn: Button = null
var btn_language: Button = null
var btn_steering_mode: Button = null
var btn_fire_enabled: Button = null
var btn_cockpit_gauges: Button = null
var btn_photo_watermark: Button = null
var btn_tracks_lifetime: Button = null
var fc_btn_photo: Button = null
var photo_mode_active: bool = false
var photo_overlay: Control = null
var photo_btn_capture: Button = null
var photo_btn_pause: Button = null
var photo_btn_wm: Button = null
var photo_btn_close: Button = null
var _photo_prev_frozen: bool = false
var photo_watermark_overlay: Control = null
var photo_flash_rect: ColorRect = null
var _photo_flash_timer: float = 0.0
var last_saved_photo_path: String = ""

# 1.2 Features: Live FOV, Advanced Lighting, 3D Acoustics, Procedural Scratches, Tyres & Refuel, Gas Stations
var camera_fov_exterior: float = 65.0
var camera_fov_cockpit: float = 76.0
var light_exposure_scale: float = 1.0 # 0.70..1.35
var light_shadow_dist_idx: int = 1 # 0=NEAR (40m), 1=MEDIUM (75m), 2=FAR (130m)
var light_dynamic_headlights: bool = true
var light_bloom_enabled: bool = true
var scratches_enabled: bool = true
var audio_acoustics_enabled: bool = true
var _last_fpv_window_open: float = 0.0
var _last_cam_dist: float = 5.0
var _last_puncture_events: int = 0
var _procedural_scratch_tex: ImageTexture = null

# Dedicated Camera Settings Tab + Advanced Lighting + Audio Acoustics controls
var btn_tab_camera: Button = null
var tab_camera: VBoxContainer = null
var _tab_camera_scroll: ScrollContainer = null
var lbl_fov_ext: Label = null
var slider_fov_ext: HSlider = null
var lbl_fov_fpv: Label = null
var slider_fov_fpv: HSlider = null
var btn_light_shadow_dist: Button = null
var btn_light_headlights: Button = null
var btn_light_bloom: Button = null
var btn_gfx_scratches: Button = null
var lbl_light_exposure: Label = null
var slider_light_exposure: HSlider = null
var btn_audio_acoustics: Button = null
var btn_slowmo_pause: Button = null

# VehiclePanel Refuel UI + Floating TyresPanel + Map Gas Stations
var _veh_fuel_lbl: Label = null
var _veh_fuel_bar: ProgressBar = null
var _veh_temp_lbl: Label = null
var _veh_cool_btn: Button = null
var _veh_choke_btn: Button = null
var _veh_refuel_box: VBoxContainer = null
var tyres_panel: PanelContainer = null
var tyres_scroll: ScrollContainer = null
var tyres_psi_lbl: Label = null
var tyres_psi_slider: HSlider = null
var tyres_wheels_box: VBoxContainer = null
var faults_panel: PanelContainer = null
var faults_scroll: ScrollContainer = null
var _tyre_row_widgets: Array[Dictionary] = []

# Crash-Test Dummies (120 Hz C++ Ragdoll Drivers/Passengers, Seatbelt & 6-DOF Dummy Head-Cam)
var dummies_panel: PanelContainer = null
var skin_picker: PanelContainer = null
var _dummy_root: Node3D = null
var _dummy_rigs: Dictionary = {} # dummy_id: int -> CrashDummyRig
var _dummy_cached_states: Array = []
var _dummy_cam_id: int = -1
var _selected_dummy_id: int = -1
var _dummy_info_lbl: Label = null
var _dummy_seat_box: VBoxContainer = null
var _dummy_car_box: VBoxContainer = null
var _dummy_mode_btn: Button = null
var _dummy_cam_btn: Button = null
var _dummy_next_btn: Button = null
var _dummy_sl_x: HSlider = null
var _dummy_sl_y: HSlider = null
var _dummy_sl_z: HSlider = null
var _dummy_off_lbl: Label = null
var _dummy_ui_syncing: bool = false
var _gas_station_positions: Array[Vector3] = []
var _at_gas_station: bool = false
var _gas_prompt_panel: PanelContainer = null
var _gas_prompt_lbl: Label = null
var _headlight_spots: Array[SpotLight3D] = []
var _other_headlight_spots: Array[SpotLight3D] = []
var _tether_mesh_inst: MeshInstance3D = null
var _cable_mesh_inst: MeshInstance3D = null
var _cable_imm: ImmediateMesh = null
var _tether_imm: ImmediateMesh = null
var node_grab_mode: bool = false
var node_grab_mesh_visible: bool = true
var btn_node_grab_mesh: Button = null
var _grab_active: bool = false
var _grab_actor_idx: int = -1
var _grab_node_idx: int = -1
var _grab_dist: float = 6.0
var _grab_touch_id: int = -999
var _grab_strength_pct: int = 100
var _grab_hud_pill: PanelContainer = null
var _grab_hud_lbl: Label = null
var _grab_ctrl_override: bool = false
var _status_feed_box: VBoxContainer = null
var _status_feed_extras: Array[Dictionary] = []
var _horn_key_held: bool = false
var _last_blinker_ui_state: int = -1
var _hud_frame_counter: int = 0
var _last_hud_spd: float = -999.0
var _last_hud_rpm: float = -999.0
var _last_hud_gear: String = ""
var _last_clutch_ui: float = -1.0
var _last_gas_ui: float = -1.0
var _last_gas_ui_active: bool = false
var _last_brake_ui: float = -1.0
var _last_brake_ui_active: bool = false
var analog_pedals: bool = false
var analog_clutch: bool = true
## PC keyboard steering: true = mobile-like quick response, false = classic Rigs of Rods.
var kb_steer_fast: bool = true
var btn_kb_steer_mode: Button = null
var btn_analog_pedals: Button = null
var btn_analog_clutch: Button = null
var analog_gas_pedal: Control = null
var analog_brake_pedal: Control = null
var _touch_gas_id: int = -999
var _touch_gas_val: float = 0.0
var _touch_brake_id: int = -999
var _touch_brake_val: float = 0.0
var _last_clutch_ui_active: bool = false

# Card button references for BeamNG selector highlight
var map_card_panels: Array = []
var vehicle_card_panels: Array = []

# Multi-touch + Analog Clutch + Gamepad state
var active_touches: Dictionary = {}
var _gear_touch_ids: Dictionary = {}
var _touch_clutch_id: int = -999
var _touch_clutch_val: float = 0.0
var _gp_clutch_val: float = 0.0
var gamepad_deadzone: float = 0.10
var gamepad_linearity: float = 1.4
var gamepad_layout: int = 0 # 0=STANDARD (B/X Gears, LB Clutch), 1=BUMPERS (RB/LB Gears, R-Stick Y Clutch)
var gamepad_auto_hide_touch: bool = true
var gamepad_rumble: bool = true
var using_gamepad_hud: bool = false
var _sim_gamepad_connected: bool = false
var _sim_gamepad_name: String = ""
var _last_impact_broken: int = 0
var is_reverse_engaged: bool = false
var last_frame_time_ms: float = 0.0

# Free Camera (camera_mode == View.FREE) + Precision Vehicle Lift / Place (RoR Backspace-style)
const FREECAM_SPEEDS := [0.6, 1.2, 3.0, 6.0, 12.0, 36.0, 95.0]
const FREECAM_SPEED_LABELS := ["0.05x", "0.1x", "0.25x", "0.5x", "1x", "3x", "8x"]
var freecam_pos: Vector3 = Vector3.ZERO
var freecam_yaw: float = 0.0
var freecam_pitch: float = -0.15
var freecam_speed_idx: int = 4
var _pending_spawn_at_freecam: bool = false
var _pending_spawn_pos: Vector3 = Vector3.ZERO
var _pending_spawn_yaw: float = 0.0

var move_vehicle_mode: bool = false
var _move_car_saved_pos: Vector3 = Vector3.ZERO
var _move_car_saved_yaw: float = 0.0
var _move_car_fine_mode: bool = false
var _joystick_touch_id: int = -999

# Dynamically built sandbox overlays (Free Cam + Lift/Place + HUD Toast)
var freecam_overlay: Control = null
var fc_joystick: Control = null
var fc_right_pad: Control = null
var fc_btn_tp_car: Button = null
var fc_btn_up: PanelContainer = null
var fc_btn_down: PanelContainer = null
var fc_btn_speed: Button = null
var fc_btn_return: Button = null

var move_car_overlay: Control = null
var mv_joystick: Control = null
var mv_right_grid: Control = null
var mv_btn_up: PanelContainer = null
var mv_btn_down: PanelContainer = null
var mv_btn_rot_l: PanelContainer = null
var mv_btn_rot_r: PanelContainer = null
var mv_btn_fine: Button = null
var mv_action_bar: PanelContainer = null

var hud_toast_panel: PanelContainer = null
var hud_toast_label: Label = null
var _hud_toast_timer: float = 0.0

func _read_asset_text(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_warning("Missing asset: " + path)
		return ""
	return f.get_as_text()

func _read_json_dict(path: String) -> Dictionary:
	var txt := _read_asset_text(path)
	if txt.is_empty():
		return {}
	var parsed = JSON.parse_string(txt)
	return parsed if parsed is Dictionary else {}

func _load_texture(path: String) -> Texture2D:
	if path.is_empty():
		return null
	if texture_cache.has(path):
		return texture_cache[path]
	var tex: Texture2D = null
	# Official content pack files and spawn_*.jpg thumbnails are kept raw ("keep" import), read like mod files below.
	if not path.begins_with("res://assets/official/") and not path.get_file().begins_with("spawn_") and ResourceLoader.exists(path):
		var res := ResourceLoader.load(path)
		if res is Texture2D:
			tex = res
	# Phones get the pack's map textures GPU-compressed (.local_tools/pack_mobile_textures.gd).
	if tex == null and FileAccess.file_exists(path + ".gputex") and (OS.has_feature("mobile") or not FileAccess.file_exists(path)):
		tex = _load_packed_texture(path + ".gputex")
	if tex == null and FileAccess.file_exists(path):
		var bytes := FileAccess.get_file_as_bytes(path)
		if not bytes.is_empty():
			var img := Image.new()
			var ok := ERR_CANT_OPEN
			var low := path.to_lower()
			if low.ends_with(".png"):
				ok = img.load_png_from_buffer(bytes)
			elif low.ends_with(".jpg") or low.ends_with(".jpeg"):
				ok = img.load_jpg_from_buffer(bytes)
			elif low.ends_with(".webp"):
				ok = img.load_webp_from_buffer(bytes)
			if ok == OK:
				var alpha_kind := _classify_cpu_image_alpha(img)
				img.generate_mipmaps()
				tex = ImageTexture.create_from_image(img)
				if tex != null:
					tex.set_meta("ror_alpha_kind", alpha_kind)
	if tex != null:
		texture_cache[path] = tex
	return tex

func _load_packed_texture(path: String) -> Texture2D:
	var f := FileAccess.open_compressed(path, FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
	if f == null:
		return null
	var w := f.get_32()
	var h := f.get_32()
	var format := f.get_32() as Image.Format
	var mipmaps := f.get_32() != 0
	var img := Image.create_from_data(w, h, mipmaps, format, f.get_buffer(f.get_length() - f.get_position()))
	if img == null or img.is_empty():
		return null
	if img.is_compressed() and not RenderingServer.has_os_feature("etc2"):
		img.decompress()
	var alpha_kind := _classify_cpu_image_alpha(img)
	var tex := ImageTexture.create_from_image(img)
	if tex != null:
		tex.set_meta("ror_alpha_kind", alpha_kind)
	return tex

static func _classify_cpu_image_alpha(img: Image) -> String:
	if img == null or img.is_empty():
		return "opaque"
	var fmt := img.get_format()
	if fmt in [Image.FORMAT_L8, Image.FORMAT_RGB8, Image.FORMAT_R8, Image.FORMAT_RG8, Image.FORMAT_RGBF, Image.FORMAT_RGBH, Image.FORMAT_RGBE9995, Image.FORMAT_DXT1, Image.FORMAT_RGTC_R, Image.FORMAT_RGTC_RG, Image.FORMAT_ETC, Image.FORMAT_ETC2_RGB8]:
		return "opaque"
	if img.is_compressed():
		# Avoid decompressing large compressed textures eagerly at load; lazy fallback will handle if needed.
		return ""
	var w := img.get_width()
	var h := img.get_height()
	if w <= 0 or h <= 0:
		return "opaque"
	var step_x := maxi(1, w / 24)
	var step_y := maxi(1, h / 24)
	var has_opaque := false
	var has_zero := false
	var has_semi := false
	var y := 0
	while y < h:
		var x := 0
		while x < w:
			var a := img.get_pixel(x, y).a
			if a >= 0.96:
				has_opaque = true
			elif a <= 0.04:
				has_zero = true
			else:
				has_semi = true
			x += step_x
		y += step_y
	if not has_opaque and not has_semi:
		return "empty"
	if has_semi:
		return "translucent"
	if has_zero:
		return "cutout"
	return "opaque"

func _resolve_tex_png(tex_dir: String, raw_name: String) -> Texture2D:
	var clean := raw_name.strip_edges()
	if clean.is_empty() or clean == "-":
		return null
	if clean.begins_with("res://") or clean.begins_with("user://"):
		return _load_texture(clean)
	var stem := clean.get_basename()
	var direct := tex_dir.path_join(stem + ".png")
	var tex := _load_texture(direct)
	if tex == null:
		# The official pack keeps its large pictures as WebP.
		tex = _load_texture(tex_dir.path_join(stem + ".webp"))
	if tex != null:
		return tex
	# Case-insensitive lookup inside vehicle tex_dir (Linux/Android filesystems are case-sensitive)
	if not tex_dir.is_empty() and DirAccess.dir_exists_absolute(tex_dir):
		var want_low := [(stem + ".png").to_lower(), (stem + ".webp").to_lower()]
		var da := DirAccess.open(tex_dir)
		if da != null:
			da.list_dir_begin()
			var fn := da.get_next()
			while not fn.is_empty():
				if not da.current_is_dir() and want_low.has(fn.to_lower()):
					da.list_dir_end()
					return _load_texture(tex_dir.path_join(fn))
				fn = da.get_next()
			da.list_dir_end()
	# Fallback to bundled upstream RoR shared textures (res://assets/ror_shared/textures/)
	var shared_p := ModImporter.find_shared_texture_path(clean)
	if not shared_p.is_empty():
		return _load_texture(shared_p)
	return null

func _discover_catalogs() -> void:
	_garage_ui._discover_catalogs()

func _ready() -> void:
	get_tree().quit_on_go_back = false
	terrain_chunks_root = Node3D.new()
	terrain_chunks_root.name = "TerrainChunksRoot"
	add_child(terrain_chunks_root)
	add_child(snowmen)
	touch_scroll = TOUCH_SCROLL_SCRIPT.new()
	touch_scroll.name = "TouchScroll"
	add_child(touch_scroll)
	touch_scroll.gesture_began.connect(func():
		_ui_scroll_accum = 0.0
		_cmd_scroll_accum = 0.0)
	touch_scroll.scroll_started.connect(func(sc: ScrollContainer):
		_ui_scroll_target = sc
		_ui_scroll_accum = 999.0
		_cmd_scroll_accum = 999.0)
	touch_scroll.gesture_ended.connect(func():
		_ui_scroll_target = null
		_ui_scroll_accum = 0.0
		_cmd_scroll_accum = 0.0)
	_setup_shaders()
	radio = RADIO_SCRIPT.new()
	add_child(radio)
	radio.setup(self)
	radio.state_changed.connect(_refresh_quick_radio_btn)
	siren = SIREN_SCRIPT.new(self)
	traffic = TRAFFIC_SCRIPT.new()
	add_child(traffic)
	traffic.setup(self)
	bulk_cargo = BULK_CARGO_SCRIPT.new()
	add_child(bulk_cargo)
	bulk_cargo.setup(self)
	vehicle_ai = VEHICLE_AI_SCRIPT.new()
	add_child(vehicle_ai)
	vehicle_ai.setup(self)
	_load_persistent_settings()
	radio.restore_library()
	garage_saves = GARAGE_SAVES_SCRIPT.new(self)
	_apply_safe_area_and_theme()
	missions = MISSIONS_SCRIPT.new()
	add_child(missions)
	missions.setup(self)
	_build_sandbox_overlays()
	_build_garage_filters_and_mods_ui()
	_build_multiplayer_ui()
	_build_about_ui()
	_build_pc_controls_tab()
	_build_display_controls()
	_build_profiler_overlay()
	_setup_base_materials()
	_connect_ui_signals()
	world_saves.setup()
	character_editor.setup(self)
	replay.setup()
	_init_free_hud_layout_controls()
	Input.joy_connection_changed.connect(_on_joy_connection_changed)
	get_viewport().size_changed.connect(_apply_hud_scale)
	_refresh_gamepad_presence()
	_apply_hud_scale()
	Loc.apply_tree(self)
	if boot_splash != null and hardware_notice != null:
		boot_splash.finished.connect(func(): hardware_notice.show_notice(), CONNECT_ONE_SHOT)
		hardware_notice.finished.connect(_on_startup_notices_finished, CONNECT_ONE_SHOT)
	_set_app_state(AppState.MENU)

	# On headless test runs, finish startup synchronously so scene tests can query sim_node immediately.
	# On Android / Desktop UI, defer heavy world & vehicle initialization until after frame 1 renders
	# so the OS / Godot boot splash dismisses immediately and never hangs on splash_rixof.png.
	if DisplayServer.get_name() == "headless":
		_complete_deferred_startup()
	else:
		call_deferred("_complete_deferred_startup")

func _complete_deferred_startup() -> void:
	if _startup_ready:
		return
	_discover_catalogs()

	# Default to MEDIUM preset on Android (85% 3D render scale, crisp native HUD, single-pass 42m shadows)
	# and HIGH preset on Desktop unless the user saved custom graphics settings.
	if _has_saved_gfx_settings:
		if tire_effects != null:
			_apply_smoke_quality()
			tire_effects.set_skid_quality(skidmarks_quality)
		_apply_graphics_settings()
	else:
		_apply_graphics_preset(2 if OS.get_name() == "Android" else 3)

	if sim_node == null or not sim_node.has_method("init_world"):
		push_error("Rixof: RoRSimulationNode GDExtension failed to load!")
		_show_hud_toast("PHYSICS LIBRARY LOAD ERROR — REINSTALL APK", 8.0)
		_startup_ready = true
		return

	var gm_cfg := _read_asset_text("res://assets/config/ground_models.cfg")
	if gm_cfg.is_empty():
		gm_cfg = _read_asset_text("res://assets/config/simple2_groundmodel.cfg")
	var tq_cfg := _read_asset_text("res://assets/config/torque_models.cfg")
	var in_cfg := _read_asset_text("res://assets/config/inertia_models.cfg")
	sim_node.init_world(gm_cfg, tq_cfg, in_cfg)
	var th_cfg := _read_asset_text("res://assets/config/engine_thermal.cfg")
	if not th_cfg.is_empty() and sim_node.has_method("load_thermal_config"):
		sim_node.load_thermal_config(th_cfg)

	selected_terrain_idx = clampi(selected_terrain_idx, 0, max(0, TERRAIN_CATALOG.size() - 1))
	_load_selected_terrain()
	selected_vehicle_idx = clampi(selected_vehicle_idx, 0, max(0, VEHICLE_CATALOG.size() - 1))
	_load_initial_vehicle()
	if sim_node.get_vehicle_count() <= 0 and not VEHICLE_CATALOG.is_empty():
		# Fallback to default built-in vehicle if saved user mod failed to parse
		selected_vehicle_idx = 0
		selected_config_idx = 0
		_load_initial_vehicle()
	if sim_node.get_vehicle_count() > 0:
		# The menu already holds the world: let the car sit down on its wheels before it is shown.
		sim_node.set_paused(false)
		sim_node.step_exact_substeps(700)
		_update_all_vehicle_visuals()

	_build_selector_cards()
	_refresh_settings_labels()
	Loc.apply_tree(self)
	_startup_ready = true
	var cli_test_mod := _find_cli_test_mod_arg()
	if not cli_test_mod.is_empty() and FileAccess.file_exists(cli_test_mod):
		_launch_cli_test_mod(cli_test_mod)
	else:
		_set_app_state(AppState.MENU)

func _find_cli_test_mod_arg() -> String:
	var all_args := PackedStringArray()
	all_args.append_array(OS.get_cmdline_args())
	all_args.append_array(OS.get_cmdline_user_args())
	for i in range(all_args.size()):
		var a := str(all_args[i])
		if a == "--test-mod" and i + 1 < all_args.size():
			return str(all_args[i + 1]).strip_edges()
		if a.begins_with("--test-mod="):
			return a.substr(11).strip_edges()
	return ""

func _launch_cli_test_mod(zip_path: String) -> void:
	if boot_splash != null:
		boot_splash.visible = false
	if hardware_notice != null:
		hardware_notice.visible = false
	var res := import_mod_zip(zip_path)
	if not bool(res.get("ok", false)):
		_set_app_state(AppState.MENU)
		_show_hud_toast("Ошибка теста мода: " + str(res.get("error", zip_path.get_file())), 6.0)
		return
	var target_id := str(res.get("id", ""))
	var target_dir := str(res.get("dir", ""))
	for i in range(VEHICLE_CATALOG.size()):
		var v: Dictionary = VEHICLE_CATALOG[i]
		if (not target_id.is_empty() and str(v.get("id", "")) == target_id) or (not target_dir.is_empty() and str(v.get("dir", "")) == target_dir):
			selected_vehicle_idx = i
			selected_config_idx = 0
			break
	for ti in range(TERRAIN_CATALOG.size()):
		var tid := str(TERRAIN_CATALOG[ti].get("id", "")).to_lower()
		if tid.find("proving") != -1 or tid.find("poly") != -1:
			if selected_terrain_idx != ti:
				selected_terrain_idx = ti
				_load_selected_terrain()
			break
	_load_initial_vehicle()
	if sim_node != null and sim_node.get_vehicle_count() > 0:
		sim_node.set_paused(false)
		sim_node.step_exact_substeps(400)
		_update_all_vehicle_visuals()
	_set_app_state(AppState.PLAYING)
	_show_hud_toast("Тест из Vehicle Studio: " + str(res.get("name", target_id)), 4.5)

func _setup_shaders() -> void:
	_vehicle_visuals._setup_shaders()

func _apply_vehicle_material_quality(slot: Dictionary) -> void:
	_vehicle_visuals._apply_vehicle_material_quality(slot)

func _style_panel(panel: PanelContainer, bg: Color, _border: Color, radius: int = 16, pad_h: int = 18, pad_v: int = 14, _border_w: int = 0) -> void:
	var use_bg := bg
	if bg.a > 0.01:
		var lum := bg.r * 0.299 + bg.g * 0.587 + bg.b * 0.114
		use_bg = RixofUI.asphalt(clampf(bg.a, 0.90, 0.98)) if lum >= 0.105 else RixofUI.graphite(clampf(bg.a, 0.90, 0.96))
	var r := 16 if (radius == 2 or radius == 3) else clampi(radius, 0, 28)
	panel.add_theme_stylebox_override("panel", RixofUI.box(use_bg, r, pad_h, pad_h, pad_v, pad_v))

func _style_button(btn: Button, bg: Color, _hover: Color, radius: int = 12, pad_h: int = 14, pad_v: int = 8) -> void:
	var is_accent := bg.is_equal_approx(RixofUI.COL_ACCENT) or (bg.r > 0.72 and bg.g > 0.30 and bg.b < 0.26)
	var is_danger := (not is_accent) and (bg.is_equal_approx(RixofUI.COL_RED) or (bg.r > 0.55 and bg.g < 0.30 and bg.b < 0.30))
	var use_bg := RixofUI.COL_ACCENT if is_accent else (RixofUI.COL_RED if is_danger else RixofUI.COL_CARD)
	var use_h := RixofUI.COL_ACCENT_HOVER if is_accent else (RixofUI.COL_RED_HOVER if is_danger else RixofUI.COL_ASPHALT_HOVER)
	if bg.a <= 0.05:
		use_bg = Color(0.0, 0.0, 0.0, 0.0)
	elif not is_accent and not is_danger and bg.a < 0.55:
		use_bg = RixofUI.graphite(bg.a)
	var r := 12 if (radius == 2 or radius == 3) else clampi(radius, 0, 28)
	RixofUI.style_button(btn, use_bg, use_h, r, pad_h, pad_v, is_accent)
	btn.focus_mode = Control.FOCUS_NONE if btn in [cam_btn, radial_btn, reset_btn, pause_btn, menu_btn, switch_car_btn, slowmo_btn, signals_btn, quick_slowmo_btn, quick_radio_btn, quick_missions_btn, quick_traffic_btn, quick_air_btn] else Control.FOCUS_ALL

func _style_topbar_btn(btn: Button, active: bool = false, is_radial: bool = false) -> void:
	if btn == null:
		return
	var r := 18 if is_radial else 16
	var pad_h := 11 if is_radial else 10
	var bg := RixofUI.COL_ACCENT if (is_radial or active) else Color(0.0, 0.0, 0.0, 0.0)
	var hov := RixofUI.COL_ACCENT_HOVER if (is_radial or active) else RixofUI.COL_ASPHALT_HOVER
	var prs := RixofUI.COL_ACCENT_PRESSED if (is_radial or active) else RixofUI.COL_ASPHALT
	var dis := Color(0.0, 0.0, 0.0, 0.0)
	btn.add_theme_stylebox_override("normal", RixofUI.box(bg, r, pad_h, pad_h, 4, 4))
	btn.add_theme_stylebox_override("hover", RixofUI.box(hov, r, pad_h, pad_h, 4, 4))
	btn.add_theme_stylebox_override("pressed", RixofUI.box(prs, r, pad_h, pad_h, 4, 4))
	btn.add_theme_stylebox_override("focus", RixofUI.box(hov, r, pad_h, pad_h, 4, 4))
	btn.add_theme_stylebox_override("disabled", RixofUI.box(dis, r, pad_h, pad_h, 4, 4))
	var fg := RixofUI.COL_TEXT_DARK if (is_radial or active) else RixofUI.COL_TEXT
	btn.add_theme_color_override("font_color", fg)
	btn.add_theme_color_override("font_hover_color", fg)
	btn.add_theme_color_override("font_pressed_color", fg)
	btn.add_theme_color_override("font_disabled_color", RixofUI.COL_TEXT_MUTED)
	var ic := btn.get_node_or_null("Icon")
	if ic != null and "icon_color" in ic:
		ic.icon_color = fg
		ic.queue_redraw()
	btn.focus_mode = Control.FOCUS_NONE

func _rebuild_topbar_separators() -> void:
	if action_pill == null:
		return
	var ahb := action_pill.get_node_or_null("HBox") as HBoxContainer
	if ahb == null:
		return
	# Clean Velora capsule spacing without visual divider clutter
	ahb.add_theme_constant_override("separation", 3)
	for ch in ahb.get_children():
		if ch is VSeparator:
			ahb.remove_child(ch)
			ch.queue_free()

func _sync_topbar_separators_visibility() -> void:
	pass

func _style_pad(pad: PanelContainer, radius: int = 18, _border_col: Color = Color(0, 0, 0, 0)) -> void:
	# Clean matte rounded Velora-style touch pad (zero perimeter borders)
	var r := 18 if radius <= 3 else clampi(radius, 0, 24)
	pad.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.84), r, 6, 6, 6, 6))

func _apply_safe_area_margins() -> void:
	# Respect Android display cutouts (camera notch / punch-hole / rounded corners / gesture bar)
	# using the REAL expanded viewport size so 20:9 / 21:9 phones map cutout insets accurately!
	var safe := DisplayServer.get_display_safe_area()
	var win_sz := DisplayServer.window_get_size()
	var vp_sz := get_viewport().get_visible_rect().size
	if vp_sz.x < 100.0 or vp_sz.y < 100.0:
		vp_sz = Vector2(1280.0, 720.0)
	# Comfortable Velora-grade breathing margins from all screen edges right out of the box (PC & Mobile!)
	var left_m := 26.0
	var right_m := 26.0
	var top_m := 21.0
	var bottom_m := 21.0
	var safe_right_inset := 0.0
	var safe_left_inset := 0.0
	# On a PC the "safe area" is the desktop without the taskbar, in desktop coordinates: nothing to do with the window.
	if OS.get_name() in ["Android", "iOS"] and win_sz.x > 0 and win_sz.y > 0 and safe.size.x > 0 and safe.size.y > 0:
		var scale_x := vp_sz.x / float(win_sz.x)
		var scale_y := vp_sz.y / float(win_sz.y)
		safe_left_inset = maxf(0.0, float(safe.position.x) * scale_x)
		safe_right_inset = maxf(0.0, float(win_sz.x - (safe.position.x + safe.size.x)) * scale_x)
		left_m = maxf(left_m, safe_left_inset + 10.0)
		right_m = maxf(right_m, safe_right_inset + 10.0)
		top_m = maxf(top_m, float(safe.position.y) * scale_y + 10.0)
		bottom_m = maxf(bottom_m, float(win_sz.y - (safe.position.y + safe.size.y)) * scale_y + 12.0)

	hud_root.offset_left = left_m + hud_edge_margin
	hud_root.offset_right = -(right_m + hud_edge_margin)
	hud_root.offset_top = top_m
	hud_root.offset_bottom = -(bottom_m + hud_edge_margin * 0.75)

	# Floating rounded matte TopBar capsule cleanly inset from top-right edge
	if top_bar != null:
		top_bar.offset_left = 0.0
		top_bar.offset_right = 0.0
	if action_pill != null:
		action_pill.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.92), 22, 5, 5, 4, 4))
	for right_drawer in [slowmo_dropdown, signals_dropdown, vehicle_panel, commands_panel, couplers_panel]:
		if right_drawer != null and right_drawer is Control:
			(right_drawer as Control).offset_right = 0.0
	# MapSelectorPanel: Full-viewport Velora workspace (spacious & comfortable on both Mobile and PC!)
	if map_selector_panel != null:
		map_selector_panel.set_anchors_preset(Control.PRESET_FULL_RECT)
		map_selector_panel.offset_left = left_m
		map_selector_panel.offset_right = -right_m
		map_selector_panel.offset_top = top_m
		map_selector_panel.offset_bottom = -bottom_m
		map_selector_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.96), 22, 24, 24, 20, 20))
	# MainMenuPanel flush to LEFT edge (solid matte graphite, Velora-grade generous padding)
	if main_menu_panel != null:
		var m_pad_l := int(round(32.0 + safe_left_inset))
		main_menu_panel.offset_left = 0.0
		main_menu_panel.offset_top = 0.0
		main_menu_panel.offset_bottom = 0.0
		main_menu_panel.offset_right = 372.0 + safe_left_inset
		main_menu_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.97), 0, m_pad_l, 28, 28, 24))

func _apply_safe_area_and_theme() -> void:
	_ui_setup._apply_safe_area_and_theme()

func _setup_base_materials() -> void:
	_vehicle_visuals._setup_base_materials()

func _build_obstacles() -> void:
	_terrain_builder._build_obstacles()

func _clear_terrain_objects() -> void:
	_terrain_builder._clear_terrain_objects()

func _clear_gas_stations() -> void:
	_terrain_builder._clear_gas_stations()

func _extract_local_fuel_pump_positions(am: ArrayMesh, smats: PackedStringArray) -> Array[Vector3]:
	return _terrain_builder._extract_local_fuel_pump_positions(am, smats)

func _ensure_gas_prompt_ui() -> void:
	_terrain_builder._ensure_gas_prompt_ui()

func _update_gas_station_proximity() -> void:
	if sim_node == null or sim_node.get_vehicle_count() <= 0 or _gas_station_positions.is_empty() or app_state != AppState.PLAYING or photo_mode_active or is_walking or camera_mode == View.FREE or move_vehicle_mode:
		_at_gas_station = false
		if _gas_prompt_panel != null:
			_gas_prompt_panel.visible = false
		return
	var td_gas: Dictionary = sim_node.get_telemetry_dict()
	if not bool(td_gas.get("has_ice_engine", false)):
		_at_gas_station = false
		if _gas_prompt_panel != null:
			_gas_prompt_panel.visible = false
		return
	var vpos := sim_node.get_vehicle_position()
	var near := false
	for sp in _gas_station_positions:
		var dx := vpos.x - sp.x
		var dz := vpos.z - sp.z
		if (dx * dx + dz * dz) <= 81.0: # 9m pump bay trigger radius
			near = true
			break
	_at_gas_station = near
	if near:
		_ensure_gas_prompt_ui()
		if _gas_prompt_panel != null:
			_gas_prompt_panel.visible = true
			var td: Dictionary = sim_node.get_telemetry_dict()
			var fpct: int = int(round(clampf(float(td.get("fuel_level", 1.0)), 0.0, 1.0) * 100.0))
			if _gas_prompt_lbl != null:
				_gas_prompt_lbl.text = Loc.tr_text("FUEL STATION") + " • %d%%" % fpct
	elif _gas_prompt_panel != null:
		_gas_prompt_panel.visible = false

func _make_ror_object_basis(rot_deg: Vector3, mode_standard: bool) -> Basis:
	return _terrain_builder._make_ror_object_basis(rot_deg, mode_standard)

func _apply_terrain_atmosphere(t_entry: Dictionary) -> void:
	# Lighting lives in LightingController.gd: terrain daylight first, then the time-of-day layer.
	if world_env == null or world_env.environment == null or sun_light == null:
		return
	var env := world_env.environment
	var sky_mat := weather.sky_base(env)
	_is_large_terrain = LIGHTING.apply_terrain_daylight(env, sky_mat, sun_light, t_entry)
	_tod_weights = LIGHTING.apply_time_of_day(env, sky_mat, sun_light, time_hours)
	time_of_day = LIGHTING.phase(_tod_weights)
	plates.set_light(LIGHTING.blend(_tod_weights, plates.DAY_GLOW, 0.36, 0.2))
	_winter.apply_atmosphere(env, sky_mat, sun_light, LIGHTING.blend(_tod_weights, 1.0, 0.55, 0.1))
	_apply_env_quality()
	weather.apply_atmosphere(env, sun_light, LIGHTING.blend(_tod_weights, 1.0, 0.55, 0.1))
	_sync_water_shader_atmosphere()

func _sync_water_shader_atmosphere() -> void:
	if water_mesh_inst == null or not is_instance_valid(water_mesh_inst):
		return
	var wmat := water_mesh_inst.material_override as ShaderMaterial
	if wmat == null:
		return
	var sky := weather.sky_colors()
	if sky.size() == 2:
		wmat.set_shader_parameter("sky_top_col", sky[0])
		wmat.set_shader_parameter("sky_horizon_col", sky[1])
	if sun_light != null:
		var sdir := (sun_light.global_transform.basis.z).normalized()
		wmat.set_shader_parameter("sun_dir", sdir)

func is_mp_guest_time_locked() -> bool:
	return mp_client != null and mp_client.in_room and not mp_client.is_host

func set_time_of_day(mode: int) -> void:
	set_time_hours(LIGHTING.hour_for_mode(mode), true, true, true)

func set_time_flow_enabled(enabled: bool) -> void:
	if is_mp_guest_time_locked():
		_show_hud_toast(Loc.t("Time of day is controlled by the room host", "Время суток задаёт хост комнаты"))
		_refresh_settings_labels()
		return
	time_flow_enabled = enabled
	_time_flow_accum = 0.0
	_save_persistent_settings()
	_refresh_settings_labels()
	if mp_client != null and mp_client.in_room and mp_client.is_host:
		mp_client.send_room_time(time_hours, time_flow_enabled, true, true)

func _time_of_day_text() -> String:
	return "%s %s" % [TIME_OF_DAY_LABELS[clampi(time_of_day, 0, 2)], LIGHTING.format_clock(time_hours)]

func set_time_hours(hours: float, persist: bool = true, mp_immediate: bool = false, mp_announce: bool = false) -> void:
	if persist and is_mp_guest_time_locked():
		_show_hud_toast(Loc.t("Time of day is controlled by the room host", "Время суток задаёт хост комнаты"))
		_refresh_settings_labels()
		return
	time_hours = fposmod(hours, 24.0)
	_tod_weights = LIGHTING.tod_weights(time_hours)
	time_of_day = LIGHTING.phase(_tod_weights)
	if not persist:
		# Running clock / MP guest sync: only re-light the scene, skip settings I/O and probe refresh.
		_reapply_current_atmosphere()
		return
	_reapply_current_atmosphere()
	_probe_force_refresh = true
	_apply_graphics_settings()
	_save_persistent_settings()
	_refresh_settings_labels()
	if mp_client != null and mp_client.in_room and mp_client.is_host:
		mp_client.send_room_time(time_hours, time_flow_enabled, mp_announce, mp_immediate)

func _reapply_current_atmosphere() -> void:
	if not TERRAIN_CATALOG.is_empty():
		var idx := clampi(loaded_terrain_idx if loaded_terrain_idx >= 0 else selected_terrain_idx, 0, TERRAIN_CATALOG.size() - 1)
		_apply_terrain_atmosphere(TERRAIN_CATALOG[idx])

## How fast the world runs: 0 while it is paused, below 1 in slow motion. Goes for all that is not physics but belongs
## to the world: the sun, falling snow, water and grass, beacons, the music in the car.
func world_rate() -> float:
	if replay.active:
		return replay.rate()
	if physics_frozen or move_vehicle_mode or app_state == AppState.PAUSED or (app_state == AppState.SETTINGS and return_state in [AppState.PLAYING, AppState.PAUSED]):
		return 0.0
	return time_scale

## Shaders read the global world_clock instead of TIME, which never stops.
func _run_world_clock(delta: float) -> void:
	var rate := world_rate()
	if rate > 0.0:
		_world_clock = fposmod(_world_clock + delta * rate, 3600.0)
		RenderingServer.global_shader_parameter_set(&"world_clock", _world_clock)

## The running clock and the replay: another hour, nothing saved.
func show_time(hours: float) -> void:
	var prev_phase := time_of_day
	set_time_hours(hours, false)
	if time_of_day != prev_phase:
		_apply_graphics_settings()

func _process_time_flow(delta: float) -> void:
	if not time_flow_enabled or app_state != AppState.PLAYING or delta <= 0.0:
		return
	_time_flow_accum += delta
	if _time_flow_accum < 1.0:
		return
	# 1 game hour per 120 s; re-light once per second (sky radiance updates are not free on phones).
	var step := _time_flow_accum / 120.0
	_time_flow_accum = 0.0
	show_time(time_hours + step)
	if lbl_time_of_day != null:
		lbl_time_of_day.text = Loc.tr_text("CLOCK: " + LIGHTING.format_clock(time_hours))
	if slider_time_of_day != null:
		slider_time_of_day.set_value_no_signal(time_hours)

func _load_selected_terrain() -> void:
	# Synchronous unless loading_async is set (map selector "Load & Play": loading screen).
	if is_walking:
		exit_walk_mode()
	if traffic != null:
		traffic.on_map_unloading()
	await _terrain_builder._load_selected_terrain()
	_winter.on_map_loaded()
	weather.on_map_loaded()
	_rebuild_survey_map()

# --- Loading screen -----------------------------------------------------------------------
## True while a map loads behind the loading screen: loader code yields at its stage
## boundaries (_loading_step) so the screen can redraw and animate.
var loading_async := false
var loading_screen: LoadingScreen = null
var _loading_last_yield_us := 0

func _loading_step(frac: float, stage: String = "") -> void:
	if not loading_async:
		return
	if loading_screen != null:
		loading_screen.set_progress(frac, stage)
	if DisplayServer.get_name() == "headless":
		await get_tree().process_frame
	else:
		await RenderingServer.frame_post_draw
	_loading_last_yield_us = Time.get_ticks_usec()

## For long loops: yield at most every ~50 ms (keeps the screen live without slowing the load).
func _loading_due() -> bool:
	return loading_async and Time.get_ticks_usec() - _loading_last_yield_us > 50000

func _begin_loading(terrain_idx: int) -> void:
	if loading_screen == null:
		loading_screen = LoadingScreen.new()
		loading_screen.name = "LoadingScreen"
		var layer := CanvasLayer.new()
		layer.name = "LoadingLayer"
		layer.layer = 120
		add_child(layer)
		layer.add_child(loading_screen)
	var t_entry: Dictionary = TERRAIN_CATALOG[clampi(terrain_idx, 0, TERRAIN_CATALOG.size() - 1)] if not TERRAIN_CATALOG.is_empty() else {}
	loading_screen.begin(_terrain_display_name(t_entry), _load_texture(str(t_entry.get("preview", ""))))
	loading_async = true


func _get_default_spawn_idx(t_entry: Dictionary) -> int:
	var sps: Array = t_entry.get("spawn_points", [])
	if sps.is_empty():
		return 0
	var tid := str(t_entry.get("id", ""))
	var saved_id := str(map_default_spawns.get(tid, ""))
	if not saved_id.is_empty():
		for i in range(sps.size()):
			if str(sps[i].get("id", "")) == saved_id:
				return i
	for i in range(sps.size()):
		if bool(sps[i].get("default", false)):
			return i
	return 0


func _get_active_spawn_point(t_entry: Dictionary, spawn_idx: int = -1) -> Dictionary:
	var sps: Array = t_entry.get("spawn_points", [])
	if sps.is_empty():
		var base_sp: Array = t_entry.get("start_pos", [256.0, 5.0, 256.0])
		return {
			"id": "default",
			"name": "Default Spawn",
			"name_ru": "Стартовая точка",
			"description": "",
			"description_ru": "",
			"pos": base_sp,
			"yaw": 0.0,
			"preview": str(t_entry.get("preview", "")),
			"default": true,
		}
	var idx := spawn_idx if (spawn_idx >= 0 and spawn_idx < sps.size()) else _get_default_spawn_idx(t_entry)
	return sps[clampi(idx, 0, sps.size() - 1)]


func _apply_spawn_point_to_active_vehicle(sp_entry: Dictionary, force_teleport: bool = false) -> void:
	if sp_entry.is_empty() or sim_node == null or sim_node.get_vehicle_count() <= 0:
		return
	var sp_arr: Array = sp_entry.get("pos", [256.0, 5.0, 256.0])
	if sp_arr.size() < 3:
		return
	var sp_pos := Vector3(float(sp_arr[0]), float(sp_arr[1]), float(sp_arr[2]))
	if sim_node.has_method("get_surface_height_at"):
		var surf_y: float = float(sim_node.get_surface_height_at(sp_pos.x, sp_pos.z, sp_pos.y + 3.0))
		if is_finite(surf_y):
			sp_pos.y = surf_y
	var yaw_rad := deg_to_rad(float(sp_entry.get("yaw", 0.0)))
	selected_spawn_id = str(sp_entry.get("id", "default"))
	if sim_node.has_method("set_vehicle_spawn_point"):
		sim_node.set_vehicle_spawn_point(sp_pos, yaw_rad)
	if force_teleport or absf(yaw_rad) > 0.001:
		sim_node.teleport_active_vehicle(sp_pos, yaw_rad, true)
	var fwd := sim_node.get_vehicle_direction()
	if Vector2(fwd.x, fwd.z).length_squared() > 0.04:
		orbit_heading = atan2(-fwd.x, -fwd.z)
	smoothed_cam_target = sim_node.get_orbit_center()
	orbit_velocity = Vector3.ZERO


## Map selector "Load & Play": map + vehicle behind the loading screen, then play.
func _load_map_and_play() -> void:
	if loading_async:
		return
	if mp_client != null and (mp_client.in_room or mp_client._is_reconnecting):
		var mp_t_idx := clampi(pending_terrain_idx, 0, max(0, TERRAIN_CATALOG.size() - 1))
		var mp_te: Dictionary = TERRAIN_CATALOG[mp_t_idx] if not TERRAIN_CATALOG.is_empty() else {}
		var mp_sp_idx := pending_spawn_idx if map_showing_spawns else _get_default_spawn_idx(mp_te)
		var mp_sp: Dictionary = _get_active_spawn_point(mp_te, mp_sp_idx)
		if mp_t_idx != loaded_terrain_idx and not mp_te.is_empty():
			if mp_client.is_host and mp_client.in_room:
				mp_client.change_map(
					str(mp_te.get("id", "")),
					_terrain_display_name(mp_te),
					str(mp_sp.get("id", "")),
					str(mp_sp.get("name_ru", mp_sp.get("name", "")))
				)
				map_showing_spawns = false
				map_selector_panel.visible = false
				return
			mp_client.leave_room(Loc.rf("Вы вышли из комнаты при смене карты."))
		else:
			# Same map in multiplayer: safely teleport to chosen spawn point without overlapping other players!
			if map_showing_spawns and not mp_sp.is_empty():
				var sp_arr: Array = mp_sp.get("pos", [0.0, 0.5, 0.0])
				if sp_arr.size() >= 3:
					var base_p := Vector3(float(sp_arr[0]), float(sp_arr[1]), float(sp_arr[2]))
					var base_y := deg_to_rad(float(mp_sp.get("yaw", 0.0)))
					var ai := sim_node.get_active_vehicle_index()
					var safe: Dictionary = mp_client.find_safe_spawn_pose(base_p, base_y, ai)
					selected_spawn_id = str(mp_sp.get("id", "default"))
					if sim_node.has_method("set_vehicle_spawn_point"):
						sim_node.set_vehicle_spawn_point(safe["pos"], float(safe["yaw"]))
					sim_node.teleport_active_vehicle(safe["pos"], float(safe["yaw"]), true)
					sim_node.step_exact_substeps(160)
					_update_all_vehicle_visuals()
					_update_terrain_chunk_lod(true)
					mp_client.notify_local_reset()
			map_showing_spawns = false
			_set_app_state(AppState.PLAYING)
			return
	var t_idx := clampi(pending_terrain_idx, 0, max(0, TERRAIN_CATALOG.size() - 1))
	var t_entry: Dictionary = TERRAIN_CATALOG[t_idx] if not TERRAIN_CATALOG.is_empty() else {}
	var chosen_sp_idx := pending_spawn_idx if map_showing_spawns else _get_default_spawn_idx(t_entry)
	var sp_entry: Dictionary = _get_active_spawn_point(t_entry, chosen_sp_idx)
	var target_spawn_id := str(sp_entry.get("id", "default"))
	var need_reload := (pending_terrain_idx != loaded_terrain_idx) or (sim_node.get_vehicle_count() == 0)
	var same_map_teleport := (not need_reload) and map_showing_spawns and (not target_spawn_id.is_empty()) and (target_spawn_id != selected_spawn_id or (t_entry.get("spawn_points", []) as Array).size() > 1)
	pending_spawn_idx = chosen_sp_idx
	selected_terrain_idx = pending_terrain_idx
	var want_winter: bool = season_picker.winter if season_picker != null else winter_mode
	var want_depth: int = season_picker.depth_level if season_picker != null else snow_depth_level
	if need_reload:
		# The new map applies the season itself while it loads (WinterMode.on_map_loaded).
		if want_winter != winter_mode or want_depth != snow_depth_level:
			winter_mode = want_winter
			snow_depth_level = want_depth
			_save_persistent_settings()
	else:
		set_snow_depth_level(want_depth)
		if want_winter != winter_mode or _winter.applied != want_winter:
			set_winter_mode(want_winter)
	if need_reload:
		_begin_loading(selected_terrain_idx)
		var was_paused := bool(sim_node.is_paused()) if sim_node.has_method("is_paused") else false
		sim_node.set_paused(true)
		_loading_last_yield_us = 0
		await _loading_step(0.02, Loc.t("Preparing", "Подготовка"))
		await _load_selected_terrain()
		await _loading_step(0.90, Loc.t("Loading vehicle", "Загрузка машины"))
		_load_initial_vehicle()
		_apply_spawn_point_to_active_vehicle(sp_entry, false)
		if traffic != null and traffic.enabled:
			await _loading_step(0.93, Loc.t("Traffic", "Трафик"))
			traffic.on_map_loaded()
		elif traffic != null:
			traffic.on_map_loaded()
		await _loading_step(0.96, Loc.t("Settling physics", "Расчёт физики"))
		sim_node.set_paused(was_paused)
		sim_node.step_exact_substeps(700)
		_update_all_vehicle_visuals()
		await _loading_step(1.0, Loc.t("Ready", "Готово"))
		# Let the bar visibly reach 100 % before the world appears.
		var t0 := Time.get_ticks_msec()
		while loading_screen.shown_fraction() < 0.999 and Time.get_ticks_msec() - t0 < 600:
			await get_tree().process_frame
		loading_async = false
		loading_screen.finish()
	elif same_map_teleport:
		_apply_spawn_point_to_active_vehicle(sp_entry, true)
		sim_node.step_exact_substeps(160)
		_update_all_vehicle_visuals()
		_update_terrain_chunk_lod(true)
	map_showing_spawns = false
	cam_orbit_yaw = 0.0
	cam_orbit_pitch = 0.22
	_set_app_state(AppState.PLAYING)
	missions_mode = mode_picker.missions if mode_picker != null else false
	if missions != null:
		missions.on_map_loaded(missions_mode)

func _refresh_quick_missions_btn() -> void:
	if quick_missions_btn != null:
		quick_missions_btn.visible = missions_mode
		_style_topbar_btn(quick_missions_btn, missions != null and (missions.board.visible or missions.running), false)

func _ensure_survey_map() -> void:
	if survey_map != null and is_instance_valid(survey_map):
		return
	if hud_root == null:
		return
	survey_map_slot = Control.new()
	survey_map_slot.name = "SurveyMapSlot"
	survey_map_slot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	survey_map_slot.set_anchors_preset(Control.PRESET_TOP_LEFT)
	survey_map_slot.size = HUD_LAYOUT_BASE_SIZES["map"]
	hud_root.add_child(survey_map_slot)
	survey_map = SurveyMap.new()
	survey_map.name = "SurveyMap"
	survey_map.small_slot = survey_map_slot
	survey_map.main_ref = self
	survey_map.small_range_idx = survey_map_small_zoom
	survey_map.teleport_requested.connect(_on_survey_map_teleport)
	hud_root.add_child(survey_map)
	hud_root.move_child(survey_map, 0)
	_place_hud_item("map", hud_root.get_global_rect())

func _rebuild_survey_map() -> void:
	_ensure_survey_map()
	if survey_map != null:
		if survey_map_pref == 0:
			# Hidden map: don't spend load time / memory on the picture; it is built when shown.
			survey_map.invalidate()
			survey_map.terrain_id = ""
		else:
			survey_map.rebuild(sim_node, _current_terrain_id())
			_capture_survey_map_picture()
		if survey_map.mode != SurveyMap.Mode.BIG:
			_set_survey_map_mode(survey_map_pref, false)

var _survey_capture_gen := 0

## RoR-style map picture (top-down render of the real scene, see SurveyMapCapture). The
## relief image from rebuild() stays up until this finishes; cached per map afterwards.
func _capture_survey_map_picture() -> void:
	if survey_map == null or survey_map.map_texture == null:
		return
	_survey_capture_gen += 1
	var gen := _survey_capture_gen
	var tid := survey_map.terrain_id
	var rect: Rect2 = survey_map.world_rect
	var px := SurveyMapCapture.capture_size(gfx_preset <= 1)
	var stamp := ""
	if loaded_terrain_idx >= 0 and loaded_terrain_idx < TERRAIN_CATALOG.size():
		var man := str(TERRAIN_CATALOG[loaded_terrain_idx].get("manifest", ""))
		if not man.is_empty() and FileAccess.file_exists(man):
			stamp = str(FileAccess.get_modified_time(man))
	if winter_mode:
		stamp += "|winter"
	var img := SurveyMapCapture.load_cached(tid, stamp, rect, px)
	if img == null:
		# Let the freshly loaded terrain settle (objects added, materials compiled) first.
		for i in 3:
			await get_tree().process_frame
		if gen != _survey_capture_gen or survey_map == null or survey_map.map_texture == null:
			return
		img = await SurveyMapCapture.capture(self, rect, px)
		if img == null:
			return
		SurveyMapCapture.save_cached(tid, stamp, rect, px, img)
	if gen != _survey_capture_gen or survey_map == null or survey_map.map_texture == null or survey_map.world_rect != rect:
		return
	survey_map.set_picture(img)

func _set_survey_map_mode(m: int, announce: bool = true) -> void:
	_ensure_survey_map()
	if survey_map == null:
		return
	if survey_map.map_texture == null and m != SurveyMap.Mode.OFF:
		survey_map.rebuild(sim_node, _current_terrain_id())
		_capture_survey_map_picture()
	if m == SurveyMap.Mode.BIG and survey_map.mode != SurveyMap.Mode.BIG:
		_survey_map_mode_before_big = survey_map.mode
	survey_map.set_mode(m)
	if m != SurveyMap.Mode.BIG and m != survey_map_pref:
		survey_map_pref = m
		_save_persistent_settings()
	if radial_menu != null:
		radial_menu.set_map_shown(survey_map.mode != SurveyMap.Mode.OFF)
	# Small view sits under the rest of the HUD, the overview above it.
	if m == SurveyMap.Mode.BIG:
		hud_root.move_child(survey_map, hud_root.get_child_count() - 1)
	else:
		hud_root.move_child(survey_map, 0)
	if announce:
		_show_hud_toast("MAP: " + survey_map.mode_name(), 1.0)

## The map gets every pointer/key event first while it is shown (see SurveyMap.handle_input).
func _survey_map_input(event: InputEvent) -> bool:
	if survey_map == null or not survey_map.visible or not hud_root.is_visible_in_tree():
		return false
	if survey_map.mode == SurveyMap.Mode.BIG and event is InputEventKey and event.pressed and event.keycode == KEY_U:
		_set_survey_map_mode(SurveyMap.Mode.OFF)
		return true
	if survey_map.mode == SurveyMap.Mode.SMALL and (event is InputEventScreenTouch or event is InputEventMouseButton):
		# Anything drawn above the corner map (commands / vehicle / couplers panels, dropdowns,
		# pills, radial menu, MP chat...) owns taps over it.
		if radial_menu != null and radial_menu.visible:
			return false
		if _point_in_top_pills(event.position):
			return false
	return survey_map.handle_input(event)

func _close_survey_map_big() -> void:
	_set_survey_map_mode(_survey_map_mode_before_big, false)

func _current_terrain_id() -> String:
	if loaded_terrain_idx >= 0 and loaded_terrain_idx < TERRAIN_CATALOG.size():
		return str(TERRAIN_CATALOG[loaded_terrain_idx].get("id", ""))
	return ""

## Teleport from the survey map: the car keeps its heading; on foot the walker is moved.
func _on_survey_map_teleport(world_pos: Vector3) -> void:
	var ground := float(sim_node.get_surface_height_at(world_pos.x, world_pos.z))
	if is_walking:
		walk_pos = Vector3(world_pos.x, ground + 0.05, world_pos.z)
		walk_vel = Vector3.ZERO
	else:
		if sim_node.get_vehicle_count() <= 0:
			return
		var d: Vector3 = sim_node.get_vehicle_direction()
		var yaw := atan2(d.z, -d.x) if Vector2(d.x, d.z).length_squared() > 1e-4 else 0.0
		sim_node.teleport_active_vehicle(Vector3(world_pos.x, ground, world_pos.z), yaw, false)
		smoothed_cam_target = sim_node.get_orbit_center()
		orbit_velocity = Vector3.ZERO
		_update_all_vehicle_visuals()
	_update_terrain_chunk_lod(true)
	_close_survey_map_big()
	_show_hud_toast("TELEPORTED")

## Radial WORLD -> MAP: show / hide the map entirely (hidden = not drawn, not processed). Remembered.
func _toggle_minimap() -> void:
	_ensure_survey_map()
	if survey_map == null:
		return
	var show_it := survey_map.mode == SurveyMap.Mode.OFF
	_set_survey_map_mode(SurveyMap.Mode.SMALL if show_it else SurveyMap.Mode.OFF, false)
	_show_hud_toast("MAP SHOWN" if show_it else "MAP HIDDEN", 1.2)
	if radial_menu != null:
		radial_menu.set_map_shown(show_it)

func _cycle_survey_map() -> void:
	_ensure_survey_map()
	if survey_map != null:
		_set_survey_map_mode((survey_map.mode + 1) % 3)

func _update_terrain_chunk_lod(force: bool = false) -> void:
	if _terrain_chunk_records.is_empty():
		return
	if not force:
		_terrain_lod_counter += 1
		if (_terrain_lod_counter % 6) != 0:
			return
	var ref_pos := view_center() if (sim_node != null and sim_node.get_vehicle_count() > 0) else (camera.global_position if camera != null else Vector3.ZERO)
	# Always keep the chunk under the vehicle + all immediate neighbors at 1:1 native heightmap density so tires NEVER sink or hover!
	var min_hi_r := _terrain_chunk_radius * 1.45
	var hi_radius: float
	if gfx_preset == 0:
		hi_radius = min_hi_r
	else:
		var lod_dist := 95.0 if gfx_preset == 1 else (120.0 if gfx_preset == 2 else 280.0)
		hi_radius = maxf(min_hi_r, lod_dist + _terrain_chunk_radius * 0.85)
	var hi_dist_sq := hi_radius * hi_radius
	var lo_radius := hi_radius + 14.0
	var lo_dist_sq := lo_radius * lo_radius
	var hi_cnt := 0
	var swaps := 0
	const MAX_SWAPS_PER_TICK := 3
	for rec in _terrain_chunk_records:
		var cpos: Vector3 = rec["center"]
		var dx := cpos.x - ref_pos.x
		var dz := cpos.z - ref_pos.z
		var d2 := dx * dx + dz * dz
		var cur_hi := bool(rec["is_hi"])
		var want_hi: bool = (d2 <= hi_dist_sq) if (force or not cur_hi) else (d2 <= lo_dist_sq)
		if want_hi != cur_hi or force:
			if not force and swaps >= MAX_SWAPS_PER_TICK:
				if cur_hi:
					hi_cnt += 1
				continue
			rec["is_hi"] = want_hi
			swaps += 1
			var mi: MeshInstance3D = rec["node"]
			if is_instance_valid(mi):
				mi.mesh = rec["mesh_hi"] if want_hi else rec["mesh_lo"]
			if want_hi:
				hi_cnt += 1
		elif cur_hi:
			hi_cnt += 1
	# If budget capped swaps this tick, re-run next frame until settled.
	if not force and swaps >= MAX_SWAPS_PER_TICK:
		_terrain_lod_counter = 5
	_prof_hi_chunks = hi_cnt

func _build_terrain_water_surface(world_x: float, world_z: float, water_y: float) -> void:
	_terrain_builder._build_terrain_water_surface(world_x, world_z, water_y)

func _make_grass_tuft_mesh() -> ArrayMesh:
	return _terrain_builder._make_grass_tuft_mesh()

func _build_terrain_grass_layers(t_entry: Dictionary, world_x: float, world_z: float, has_w: bool, water_y: float) -> void:
	_terrain_builder._build_terrain_grass_layers(t_entry, world_x, world_z, has_w, water_y)

# ----------------------------------------------------------------------------
# Multi-Vehicle Visual Slots (1..5 simultaneous vehicles!)
# ----------------------------------------------------------------------------
func _clear_all_vehicle_slots() -> void:
	if bulk_cargo != null:
		bulk_cargo.clear_all()
	_clear_active_mirrors()
	for s in vehicle_slots:
		var r: Node3D = s.get("root", null)
		if is_instance_valid(r):
			r.queue_free()
	vehicle_slots.clear()

func _classify_anim_light_role(mat_name: String) -> String:
	return _vehicle_visuals._classify_anim_light_role(mat_name)

func _resolve_light_role_from_binding(btype: String, low_n: String, has_main_f: bool = true) -> String:
	return _vehicle_visuals._resolve_light_role_from_binding(btype, low_n, has_main_f)

func _default_light_emit_color(role: String, low_n: String) -> Color:
	return _vehicle_visuals._default_light_emit_color(role, low_n)

func _load_mat_tex_ref(tex_dir: String, ref_path: String) -> Texture2D:
	return _vehicle_visuals._load_mat_tex_ref(tex_dir, ref_path)

func _build_standard_material_from_def(em_str: String, em: Dictionary, tex_dir: String, bindings_ci: Dictionary, out_anim_lights: Array) -> StandardMaterial3D:
	return _vehicle_visuals._build_standard_material_from_def(em_str, em, tex_dir, bindings_ci, out_anim_lights)

func _build_managed_materials_for(actor_idx: int, entry: Dictionary, out_anim_lights: Array = []) -> Dictionary:
	return _vehicle_visuals._build_managed_materials_for(actor_idx, entry, out_anim_lights)

func _get_procedural_scratch_texture() -> ImageTexture:
	return _vehicle_visuals._get_procedural_scratch_texture()

func _sample_vehicle_paint_color(tex: Texture2D) -> Color:
	return _vehicle_visuals._sample_vehicle_paint_color(tex)

func _analyze_texture_alpha(tex: Texture2D) -> String:
	return _vehicle_visuals._analyze_texture_alpha(tex)

func _is_texture_fully_transparent(tex: Texture2D) -> bool:
	return _vehicle_visuals._is_texture_fully_transparent(tex)

func _is_ror_transparent_material_name(mat_name: String) -> bool:
	return _vehicle_visuals._is_ror_transparent_material_name(mat_name)

var _shared_ror_mat_cache: Dictionary = {}

func _resolve_material(mats: Dictionary, mat_name: String) -> Material:
	return _vehicle_visuals._resolve_material(mats, mat_name)

func _uses_dashboard_texture(mat: Material) -> bool:
	return _vehicle_visuals._uses_dashboard_texture(mat)

func _build_rigid_lods(source: Mesh) -> Mesh:
	return _vehicle_visuals._build_rigid_lods(source)

func _build_visual_slot(actor_idx: int, entry: Dictionary) -> Dictionary:
	return _vehicle_visuals._build_visual_slot(actor_idx, entry)

## Upstream prop_camera_mode / flexbody_camera_mode: -3 never shown, -2 always, -1 only outside the cabin
## cameras, N >= 0 only while viewing through cinecam N of that vehicle.
static func ror_camera_mode_visible(mode: int, viewing_from_cinecam: bool, cinecam_idx: int) -> bool:
	if mode == -2 or mode < -3:
		return true
	if mode == -3:
		return false
	if mode == -1:
		return not viewing_from_cinecam
	return viewing_from_cinecam and cinecam_idx == mode

func _sync_lod_to_view() -> void:
	if _lod_in_cockpit != _in_cabin_view() or (_lod_in_cockpit and _lod_cockpit_index != (cockpit_index if camera_mode == View.COCKPIT else 0)):
		_update_vehicle_lod_visibility()

## The vehicle the view belongs to.
func view_actor() -> int:
	return replay._focus if replay.active else sim_node.get_active_vehicle_index()

## The middle of that vehicle.
func view_center() -> Vector3:
	return replay._center if replay.active else sim_node.get_orbit_center()

## The view is inside the cabin: the cockpit cameras, everybody on board, the dashcam.
func _in_cabin_view() -> bool:
	if is_walking:
		return false
	if camera_mode == View.DUMMY:
		return not bool(_get_dummy_state_by_id(_dummy_cam_id).get("ejected", false))
	if camera_mode == View.COCKPIT and cockpit_index == 0 and occupants.fallen_driver(_dummy_cached_states, view_actor()).get("ejected", false):
		return false
	return camera_mode in [View.COCKPIT, View.ITEM]


func _is_open_cockpit_actor(ai: int) -> bool:
	if sim_node == null or ai < 0:
		return false
	if sim_node.has_method("is_open_cockpit_for") and sim_node.is_open_cockpit_for(ai):
		return true
	if sim_node.is_bike_for(ai):
		return true
	if ai < vehicle_slots.size():
		var dt_str := str(vehicle_slots[ai].get("entry", {}).get("drivetrain", ""))
		if dt_str == "FREEWHEEL" or dt_str == "TRAILER":
			return true
	return false

func _update_vehicle_lod_visibility() -> void:
	if sim_node == null:
		return
	var active_idx := view_actor()
	var in_cockpit := _in_cabin_view()
	var cockpit_index := self.cockpit_index if camera_mode == View.COCKPIT else 0
	_lod_in_cockpit = in_cockpit
	_lod_cockpit_index = cockpit_index
	var show_dash := in_cockpit and active_idx >= 0 and active_idx < vehicle_slots.size() and bool(vehicle_slots[active_idx].get("has_dashboard", false))
	dash_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS if show_dash else SubViewport.UPDATE_DISABLED
	for i in range(vehicle_slots.size()):
		var s: Dictionary = vehicle_slots[i]
		if s.has("proxy_parts"):
			continue
		_vehicle_visuals.order_draws(s, in_cockpit and i == active_idx)
		var show_skin := not (overlay_mode == 4 and i == active_idx)
		var show_cabin := (i == active_idx) and (in_cockpit or camera_mode == View.FREE or is_walking or gfx_preset >= 2)
		for mi: MeshInstance3D in s.get("prop_instances", []):
			if not is_instance_valid(mi):
				continue
			var show_prop := show_skin and not bool(mi.get_meta("configurator_hidden", false))
			if mi.has_meta("is_cabin_detail"):
				show_prop = show_prop and show_cabin
			elif mi.has_meta("is_low_lod_part"):
				show_prop = show_prop and (gfx_preset >= 2 or (i == active_idx and in_cockpit))
			if mi.has_meta("ror_camera_mode"):
				show_prop = show_prop and ror_camera_mode_visible(int(mi.get_meta("ror_camera_mode")), in_cockpit and i == active_idx, cockpit_index)
			mi.visible = show_prop
		var hidden_panels := PackedInt32Array()
		var parts: Array = s.get("flex_instances", [])
		for part_idx in parts.size():
			var mi: MeshInstance3D = parts[part_idx]
			if not is_instance_valid(mi):
				continue
			# Recompute both ways on spawn, preset/camera changes and leaving X-ray.
			mi.visible = (show_skin
				and not bool(mi.get_meta("configurator_hidden", false))
				and not bool(mi.get_meta("ror_shred_hidden", false))
				and not (mi.material_override != null and bool(mi.material_override.get_meta("ror_invisible", false)))
				and (not mi.has_meta("ror_camera_mode") or ror_camera_mode_visible(int(mi.get_meta("ror_camera_mode")), in_cockpit and i == active_idx, cockpit_index)))
			if not mi.visible:
				hidden_panels.append(part_idx)
		s["hidden_panels"] = hidden_panels

func _sync_active_vehicle_settings(play_starter: bool = false, restored: bool = false) -> void:
	var active_idx := sim_node.get_active_vehicle_index()
	if active_idx < 0 or active_idx >= vehicle_slots.size():
		return
	var entry: Dictionary = vehicle_slots[active_idx]["entry"]
	# Keep catalog selection indices aligned with the active vehicle so Configurator & Garage Saves never save under the wrong car!
	var act_path := str(entry.get("path", ""))
	if not act_path.is_empty():
		var matched := false
		for vi in range(VEHICLE_CATALOG.size()):
			var cfgs: Array = VEHICLE_CATALOG[vi].get("configs", [])
			for ci in range(cfgs.size()):
				if str(cfgs[ci].get("path", "")) == act_path:
					selected_vehicle_idx = vi
					selected_config_idx = ci
					matched = true
					break
			if matched:
				break
	_sync_vehicle_reflection_layers()
	_sandbox_panels.follow_active_car()
	_refresh_quick_air_btn()
	_refresh_quick_radio_btn()
	_probe_force_refresh = true
	_rebuild_active_mirrors()
	sim_node.set_steering_sensitivity(steering_sensitivity)
	sim_node.set_gearbox_mode(gearbox_mode)
	_apply_overlay_mode()
	is_reverse_engaged = (sim_node.get_current_gear() < 0)

	var redline := float(sim_node.get_engine_redline_rpm())
	var max_disp := maxf(3000.0, ceilf((redline * 1.25) / 1000.0) * 1000.0)
	gauge_cluster.redline_rpm = redline
	gauge_cluster.max_rpm = max_disp
	dash_gauges.redline_rpm = redline
	dash_gauges.max_rpm = max_disp
	cabin_items.restore(active_idx)
	plates.restore(active_idx)

	cam_orbit_dist = float(entry.get("cam_dist", 5.5))
	if sim_node.is_bike_for(active_idx):
		cam_orbit_dist = maxf(cam_orbit_dist, 5.1)
	cockpit_index = 0
	if camera_mode == View.RAIL and sim_node.get_camera_rail().is_empty(): camera_mode = View.ORBIT
	rail_position = 0.5
	orbit_velocity = Vector3.ZERO
	smoothed_cam_target = sim_node.get_orbit_center()
	var forward := sim_node.get_vehicle_direction()
	orbit_heading = atan2(-forward.x, -forward.z)
	_cam_manual_hold = 0.0
	_cam_reverse_active = false
	var has_eng: bool = sim_node.has_engine()
	if not has_eng:
		vehicle_audio.load_vehicle_sounds(entry, false)
		vehicle_audio.stop_engine_audio()
	elif not auto_start_engine and not restored:
		sim_node.set_ignition_contact(false)
		if sim_node.has_method("cool_engine_to_ambient") and weather.now_temp_c < 10.0:
			sim_node.cool_engine_to_ambient()
			sim_node.set_ignition_contact(false)
		vehicle_audio.load_vehicle_sounds(entry, false)
		vehicle_audio.stop_engine_audio()
	else:
		vehicle_audio.load_vehicle_sounds(entry, play_starter)
	damage_diagram.set_damage_zones(sim_node.get_damage_zones())
	_last_impact_broken = sim_node.get_broken_beam_count()
	_last_puncture_events = int(sim_node.get_telemetry_dict().get("puncture_event_count", 0))
	_update_status_pill_display()
	_refresh_settings_labels()
	_update_touch_controls_visibility()
	_last_blinker_ui_state = -1
	_refresh_signals_ui()
	if commands_panel != null and commands_panel.visible:
		_rebuild_commands_panel()
	if couplers_panel != null and couplers_panel.visible:
		_rebuild_couplers_panel()
	if dummies_panel != null and dummies_panel.visible:
		_refresh_dummies_panel()
	if faults_panel != null and faults_panel.visible:
		_refresh_faults_panel()
	if tyres_panel != null and tyres_panel.visible:
		_refresh_tyres_panel()
	if vehicle_panel != null and vehicle_panel.visible:
		_refresh_vehicle_panel()
	_maybe_auto_open_mechanism_panel()

func _get_config_entry(v_idx: int, c_idx: int) -> Dictionary:
	if VEHICLE_CATALOG.is_empty():
		return {}
	var fam: Dictionary = VEHICLE_CATALOG[clampi(v_idx, 0, VEHICLE_CATALOG.size() - 1)]
	var cfgs: Array = fam.get("configs", [])
	if cfgs.is_empty():
		return {}
	return cfgs[clampi(c_idx, 0, cfgs.size() - 1)]

# ----------------------------------------------------------------------------
# RoR section configs (sectionconfig) + vehicle compatibility reports
# ----------------------------------------------------------------------------
## Section-config names of a catalog config entry (cached on the entry; vehicle.json stores them for mods).
func _get_section_configs(entry: Dictionary) -> PackedStringArray:
	if entry.is_empty():
		return PackedStringArray()
	if entry.has("section_configs"):
		return PackedStringArray(entry["section_configs"])
	var txt := _read_asset_text(str(entry.get("path", "")))
	var secs := MOD_IMPORTER_SCRIPT.section_configs_for_text(txt, sim_node) if not txt.is_empty() else PackedStringArray()
	entry["section_configs"] = Array(secs)
	return secs

## Chosen section config for an entry ("" = the truck's default / first one).
func _chosen_section_config(entry: Dictionary) -> String:
	var secs := _get_section_configs(entry)
	if secs.size() <= 1:
		return ""
	var ch := str(section_config_choice.get(str(entry.get("path", "")), ""))
	return ch if secs.has(ch) else ""

## Section config that will actually be used (default resolves to the first declared one).
func _effective_section_config(entry: Dictionary) -> String:
	var secs := _get_section_configs(entry)
	if secs.size() <= 1:
		return ""
	var ch := _chosen_section_config(entry)
	return ch if not ch.is_empty() else str(secs[0])

func _set_section_config_choice(entry: Dictionary, sec_name: String) -> void:
	var key := str(entry.get("path", ""))
	if key.is_empty():
		return
	if sec_name.is_empty():
		section_config_choice.erase(key)
	else:
		section_config_choice[key] = sec_name
	_save_persistent_settings()

## Must be called right before every load/spawn/replace native call: the native side consumes the
## pending section config on its next vehicle load. Remote (multiplayer) vehicles pass their own name.
func _apply_pending_section_config(entry: Dictionary, name_override: Variant = null) -> String:
	var nm := _chosen_section_config(entry) if name_override == null else str(name_override)
	if sim_node != null and sim_node.has_method("set_pending_section_config"):
		sim_node.set_pending_section_config(nm)
	return nm

func _ensure_compat_overlay() -> Control:
	if compat_overlay == null or not is_instance_valid(compat_overlay):
		compat_overlay = COMPAT_REPORT_SCRIPT.new()
		ui_layer.add_child(compat_overlay)
		compat_overlay.closed.connect(func():
			if using_gamepad_hud:
				_focus_menu_entry.call_deferred()
		)
	return compat_overlay

func open_compat_report(report: Dictionary, title: String = "", details: bool = false) -> void:
	if report.is_empty():
		return
	_ensure_compat_overlay().open_report(report, title, details)

## Compatibility report of a catalog config: cached in vehicle.json for user mods (computed lazily once
## for mods installed before the analyzer existed). Built-in vehicles show no card (all supported).
func _get_entry_compat(entry: Dictionary) -> Dictionary:
	var rep: Dictionary = entry.get("compat", {}) if entry.get("compat", {}) is Dictionary else {}
	if not rep.is_empty() or not str(entry.get("dir", "")).begins_with("user://"):
		return rep
	if bool(entry.get("_compat_tried", false)) or sim_node == null or not sim_node.has_method("analyze_vehicle_text"):
		return rep
	entry["_compat_tried"] = true
	var summ: Dictionary = MOD_IMPORTER_SCRIPT.analyze_installed_vehicle_mod(str(entry.get("dir", "")), sim_node)
	var tf := str(entry.get("path", "")).get_file()
	for r in summ.get("reports", []):
		if str(r.get("truck_file", "")).get_file() == tf:
			entry["compat"] = r.get("compat", {})
			entry["section_configs"] = r.get("section_configs", entry.get("section_configs", []))
	return entry.get("compat", {}) if entry.get("compat", {}) is Dictionary else {}

## After a mod install (ZIP or Mod Hub): popup with the compatibility card, or a toast while driving.
func _show_import_compat_summary(res: Dictionary) -> void:
	var summ: Dictionary = res.get("compat_summary", {}) if res.get("compat_summary", {}) is Dictionary else {}
	var reps: Array = summ.get("reports", [])
	var rep: Dictionary = {}
	var cfg_label := ""
	var with_reports := 0
	for r in reps:
		var c: Variant = r.get("compat", {})
		if c is Dictionary and not (c as Dictionary).is_empty():
			with_reports += 1
			if rep.is_empty():
				rep = c
				cfg_label = str(r.get("label", ""))
	if rep.is_empty():
		return
	var title := str(res.get("name", summ.get("name", cfg_label)))
	if with_reports > 1 and not cfg_label.is_empty() and cfg_label != title:
		title = "%s — %s" % [title, cfg_label]
	if app_state == AppState.PLAYING:
		var model: Dictionary = COMPAT_REPORT_SCRIPT.card_model(rep, Loc.is_ru(), title)
		if not bool(model.get("all_ok", false)):
			_show_hud_toast(Loc.t("«%s»: partially supported — see the report in the garage", "«%s»: поддержка частичная — отчёт в гараже") % title, 5.0)
		return
	open_compat_report(rep, title, false)

func _load_initial_vehicle() -> void:
	if VEHICLE_CATALOG.is_empty():
		return
	selected_vehicle_idx = clampi(selected_vehicle_idx, 0, VEHICLE_CATALOG.size() - 1)
	var cfgs: Array = VEHICLE_CATALOG[selected_vehicle_idx].get("configs", [])
	selected_config_idx = clampi(selected_config_idx, 0, max(0, cfgs.size() - 1))
	pending_vehicle_idx = selected_vehicle_idx
	pending_config_idx = selected_config_idx
	var entry := _get_config_entry(selected_vehicle_idx, selected_config_idx)
	if entry.is_empty():
		return
	var truck_text := _read_asset_text(entry["path"])
	if truck_text.is_empty():
		return
	_prepare_vehicle_change()
	if traffic != null:
		traffic.clear_cars()
	_clear_all_vehicle_slots()
	_apply_pending_section_config(entry)
	if not sim_node.load_vehicle_from_text(truck_text, entry["path"], Vector3.ZERO):
		return
	overlay_mode = int(entry.get("default_overlay", 2))
	vehicle_slots.append(_build_visual_slot(0, entry))
	_sync_active_vehicle_settings()
	_update_all_vehicle_visuals()
	_refresh_menu_context()

func _spawn_additional_vehicle(v_idx: int, c_idx: int = 0, settle: bool = true) -> bool:
	if mp_client != null and mp_client.in_room:
		_show_hud_toast(Loc.rf("В мультиплеере используйте ЗАМЕНИТЬ для смены машины"))
		return false
	if VEHICLE_CATALOG.is_empty() or player_vehicle_count() >= MAX_VEHICLES:
		return false
	var idx := clampi(v_idx, 0, VEHICLE_CATALOG.size() - 1)
	var cfgs: Array = VEHICLE_CATALOG[idx].get("configs", [])
	var cidx := clampi(c_idx, 0, max(0, cfgs.size() - 1))
	var entry := _get_config_entry(idx, cidx)
	if entry.is_empty():
		return false
	var truck_text := _read_asset_text(entry["path"])
	if truck_text.is_empty():
		return false
	var new_actor_idx: int = -1
	# Traffic actors live after the player's: they step aside while this one is added.
	_prepare_vehicle_change()
	var traffic_n: int = traffic.suspend() if traffic != null else 0
	_apply_pending_section_config(entry)
	if _pending_spawn_at_freecam:
		new_actor_idx = sim_node.spawn_additional_vehicle_at(truck_text, entry["path"], _pending_spawn_pos, _pending_spawn_yaw)
		_pending_spawn_at_freecam = false
	else:
		new_actor_idx = sim_node.spawn_additional_vehicle(truck_text, entry["path"])
	if traffic != null and traffic_n > 0:
		traffic.resume(traffic_n)
	if new_actor_idx < 0:
		return false
	selected_vehicle_idx = idx
	selected_config_idx = cidx
	vehicle_slots.append(_build_visual_slot(new_actor_idx, entry))
	_sync_active_vehicle_settings(true)
	if settle:
		sim_node.step_exact_substeps(500)
	_last_puncture_events = int(sim_node.get_telemetry_dict().get("puncture_event_count", 0))
	_update_all_vehicle_visuals()
	_refresh_menu_context()
	if mp_client != null and mp_client.in_room:
		var swap_pos := sim_node.get_vehicle_position()
		var swap_fwd := sim_node.get_vehicle_direction()
		var swap_yaw := atan2(swap_fwd.z, -swap_fwd.x) if Vector2(swap_fwd.x, swap_fwd.z).length_squared() > 0.04 else 0.0
		var safe_swap: Dictionary = mp_client.find_safe_spawn_pose(swap_pos, swap_yaw, sim_node.get_active_vehicle_index())
		if bool(safe_swap.get("shifted", false)):
			sim_node.teleport_active_vehicle(safe_swap["pos"], float(safe_swap["yaw"]), true)
			sim_node.step_exact_substeps(80)
			_update_all_vehicle_visuals()
		mp_client.announce_local_vehicle(sim_node.get_vehicle_position(), swap_yaw)
	return true

func _replace_active_vehicle(v_idx: int, c_idx: int = 0) -> bool:
	if VEHICLE_CATALOG.is_empty():
		return false
	var idx := clampi(v_idx, 0, VEHICLE_CATALOG.size() - 1)
	if _is_vehicle_blocked_in_current_room(idx):
		_show_hud_toast(Loc.rf("Локальные ZIP-моды запрещены в этой комнате"))
		return false
	var cfgs: Array = VEHICLE_CATALOG[idx].get("configs", [])
	var cidx := clampi(c_idx, 0, max(0, cfgs.size() - 1))
	var entry := _get_config_entry(idx, cidx)
	if entry.is_empty():
		return false
	var truck_text := _read_asset_text(entry["path"])
	if truck_text.is_empty():
		return false
	_apply_pending_section_config(entry)
	_prepare_vehicle_change()
	if not sim_node.replace_active_vehicle(truck_text, entry["path"]):
		return false
	var a_idx := sim_node.get_active_vehicle_index()
	if a_idx >= 0 and a_idx < vehicle_slots.size():
		var old_r: Node3D = vehicle_slots[a_idx].get("root", null)
		if is_instance_valid(old_r):
			old_r.queue_free()
		vehicle_slots[a_idx] = _build_visual_slot(a_idx, entry)
	else:
		vehicle_slots.append(_build_visual_slot(a_idx, entry))
	selected_vehicle_idx = idx
	selected_config_idx = cidx
	_sync_active_vehicle_settings(true)
	sim_node.step_exact_substeps(500)
	_last_puncture_events = int(sim_node.get_telemetry_dict().get("puncture_event_count", 0))
	_update_all_vehicle_visuals()
	_refresh_menu_context()
	if mp_client != null and mp_client.in_room:
		var swap_pos := sim_node.get_vehicle_position()
		var swap_fwd := sim_node.get_vehicle_direction()
		var swap_yaw := atan2(swap_fwd.z, -swap_fwd.x) if Vector2(swap_fwd.x, swap_fwd.z).length_squared() > 0.04 else 0.0
		var safe_swap: Dictionary = mp_client.find_safe_spawn_pose(swap_pos, swap_yaw, sim_node.get_active_vehicle_index())
		if bool(safe_swap.get("shifted", false)):
			sim_node.teleport_active_vehicle(safe_swap["pos"], float(safe_swap["yaw"]), true)
			sim_node.step_exact_substeps(80)
			_update_all_vehicle_visuals()
		mp_client.announce_local_vehicle(sim_node.get_vehicle_position(), swap_yaw)
	return true

## The player's own vehicles (traffic and remote multiplayer actors not counted).
func player_vehicle_count() -> int:
	if sim_node == null:
		return 0
	var total := int(sim_node.get_vehicle_count())
	var local_cnt := 0
	for i in total:
		if not sim_node.is_actor_networked(i) and (traffic == null or not traffic.is_traffic_actor(i)):
			local_cnt += 1
	return local_cnt

func _remove_active_vehicle() -> bool:
	if mp_client != null and (mp_client.in_room or mp_client._is_reconnecting):
		_show_hud_toast(Loc.rf("В мультиплеере нельзя удалить основную машину"))
		return false
	if player_vehicle_count() <= 1:
		return false
	var a_idx := sim_node.get_active_vehicle_index()
	_prepare_vehicle_change()
	if not sim_node.remove_active_vehicle():
		return false
	if bulk_cargo != null:
		bulk_cargo.on_actor_removed(a_idx)
	if a_idx >= 0 and a_idx < vehicle_slots.size():
		var old_r: Node3D = vehicle_slots[a_idx].get("root", null)
		if is_instance_valid(old_r):
			old_r.queue_free()
		vehicle_slots.remove_at(a_idx)
	if traffic != null:
		traffic.reindex()
	_sync_active_vehicle_settings(false, true)
	_update_all_vehicle_visuals()
	_refresh_menu_context()
	return true

func _switch_next_vehicle() -> void:
	if player_vehicle_count() <= 1:
		return
	_prepare_vehicle_change()
	sim_node.switch_next_vehicle()
	_sync_active_vehicle_settings(false, true)

func _apply_overlay_mode() -> void:
	var cpp_mode: int = 2
	if overlay_mode == 0 or overlay_mode == 3 or overlay_mode == 4:
		cpp_mode = 0
	elif overlay_mode == 1:
		cpp_mode = 1
	if sim_node != null:
		sim_node.set_beam_overlay_mode(cpp_mode)
	var active_idx := sim_node.get_active_vehicle_index() if sim_node != null else -1
	var is_xray := (overlay_mode == 3 or overlay_mode == 4)
	for i in range(vehicle_slots.size()):
		var s: Dictionary = vehicle_slots[i]
		var beam_mi: MeshInstance3D = s["beam_mesh_inst"]
		if beam_mi != null:
			beam_mi.material_override = xray_beam_mat if (is_xray and i == active_idx) else fallback_beam_mat
	_update_vehicle_lod_visibility()
	if xray_telemetry_panel != null:
		xray_telemetry_panel.visible = is_xray and (app_state == AppState.PLAYING) and (not photo_mode_active)

func set_xray_mode(mode: int) -> void:
	# 0 = Off (Hidden), 1 = X-Ray + Live Telemetry, 2 = Skeleton Only + Live Telemetry
	if mode <= 0:
		overlay_mode = 2
	elif mode == 1:
		overlay_mode = 3
	else:
		overlay_mode = 4
	_apply_overlay_mode()
	_update_all_vehicle_visuals()
	_update_xray_telemetry_hud()
	_refresh_settings_labels()

func get_xray_mode() -> int:
	if overlay_mode == 3:
		return 1
	elif overlay_mode == 4:
		return 2
	return 0

func _update_xray_telemetry_hud() -> void:
	if xray_telemetry_panel == null or xray_telemetry_label == null or sim_node == null:
		return
	var is_xray := (overlay_mode == 3 or overlay_mode == 4) and (app_state == AppState.PLAYING) and (not photo_mode_active)
	xray_telemetry_panel.visible = is_xray
	if not is_xray or sim_node.get_vehicle_count() <= 0:
		return
	var aidx := sim_node.get_active_vehicle_index()
	var ct: Dictionary = sim_node.get_chassis_telemetry_for(aidx)
	if ct.is_empty():
		return
	var mode_tag := "X-RAY + TELEMETRY" if overlay_mode == 3 else "SKELETON + TELEMETRY"
	var lines: PackedStringArray = PackedStringArray()
	lines.append("%s   [F4]" % mode_tag)
	lines.append("MASS: %.0f kg | F/R: %.0f%% / %.0f%% | RIDE: %.0f mm" % [
		float(ct.get("mass_kg", 0.0)),
		float(ct.get("front_weight_pct", 50.0)),
		float(ct.get("rear_weight_pct", 50.0)),
		float(ct.get("ride_height_m", 0.0)) * 1000.0,
	])
	lines.append("SPD: %.1f km/h | RPM: %.0f | GEAR: %s | TRQ: %.0f Nm" % [
		float(ct.get("speed_kmh", 0.0)),
		float(ct.get("rpm", 0.0)),
		str(ct.get("gear_str", "N")),
		float(ct.get("torque_nm", 0.0)),
	])
	lines.append("PITCH: %+.1f° | ROLL: %+.1f° | SURF: %s" % [
		float(ct.get("pitch_deg", 0.0)),
		float(ct.get("roll_deg", 0.0)),
		str(ct.get("active_ground_model", "air")),
	])
	lines.append("BEAMS: %d | DEF: %d | BRK: %d | MAX STRESS: %.0f%%" % [
		int(ct.get("num_beams", 0)),
		int(ct.get("deformed_beams", 0)),
		int(ct.get("broken_beams", 0)),
		minf(999.0, float(ct.get("max_stress_ratio", 0.0)) * 100.0),
	])
	var whs: Array = ct.get("wheels", [])
	for wi in range(mini(whs.size(), 6)):
		var w: Dictionary = whs[wi]
		var st_tag := "DET" if bool(w.get("detached", false)) else ("SHR" if bool(w.get("shredded", false)) else ("FLT" if bool(w.get("punctured", false)) else "OK"))
		lines.append("%-3s %5.0fN | str %+5.1f° | slp %.2f | %.0fpsi | %s (%s)" % [
			str(w.get("label", "W")),
			float(w.get("normal_load_n", 0.0)),
			float(w.get("steer_deg", 0.0)),
			float(w.get("slip", 0.0)),
			float(w.get("pressure_psi", 34.0)),
			str(w.get("ground_model", "air")),
			st_tag,
		])
	var shks: Array = ct.get("shocks", [])
	if not shks.is_empty():
		var sh_parts: PackedStringArray = PackedStringArray()
		for si in range(mini(shks.size(), 4)):
			var sh: Dictionary = shks[si]
			sh_parts.append("S%d:%+.0fmm" % [si + 1, float(sh.get("compression_mm", 0.0))])
		lines.append("SHOCKS: " + "  ".join(sh_parts))
	lines.append("LEGEND: BLUE=Struct  GREEN=Shock  CYAN=Hydro  ORG=Cmd  RED=Deform  GOLD=CoM")
	xray_telemetry_label.text = "\n".join(lines)

func _update_all_vehicle_visuals() -> void:
	var n_actors := sim_node.get_vehicle_count()
	var active_idx := sim_node.get_active_vehicle_index()
	if n_actors > 0:
		# Allow a fraction of a rendered pixel of distant panel motion on low presets.
		# Keep near panels, physics nodes, mirrors and photo captures at full precision.
		var tolerance := 0.0
		if not photo_mode_active and mirrors_quality == 0 and camera.projection == Camera3D.PROJECTION_PERSPECTIVE:
			var px_tol := 0.5 if gfx_preset <= 1 else (0.30 if (gfx_preset == 2 and OS.has_feature("mobile")) else 0.0)
			if px_tol > 0.0:
				var vp := get_viewport()
				var height := maxf(1.0, vp.get_visible_rect().size.y * vp.scaling_3d_scale)
				tolerance = px_tol * tan(deg_to_rad(camera.fov) * 0.5) / height
		sim_node.prepare_all_flexbodies_parallel(vehicle_slots, camera.global_position, tolerance)
	var is_xray := (overlay_mode == 3 or overlay_mode == 4)
	for i in range(mini(n_actors, vehicle_slots.size())):
		var s: Dictionary = vehicle_slots[i]
		if s.get("traffic_frozen", false):
			continue   # far traffic car: moved rigidly by TrafficManager, no skinning
		var body_mi: MeshInstance3D = s["body_mesh_inst"]
		var wheel_mi: MeshInstance3D = s["wheel_mesh_inst"]
		var beam_mi: MeshInstance3D = s["beam_mesh_inst"]
		if sim_node.has_flexbodies_for(i):
			sim_node.update_flexbody_visuals_for(i, s["flex_instances"], s["tire_instances"], s["rim_instances"], s["prop_instances"])
		var sv: Dictionary = s.get("suspension_visuals", {})
		if not sv.is_empty():
			var cull_cam := camera.global_position if (camera != null and i != active_idx) else Vector3.INF
			var vpos: Vector3 = sim_node.get_vehicle_position_for(i) if cull_cam.is_finite() else Vector3.INF
			SuspensionVisuals.update_for_slot(sim_node, i, sv, null, cull_cam, vpos)
		var show_grab_wire := node_grab_mode and node_grab_mesh_visible and (app_state == AppState.PLAYING) and (not photo_mode_active)
		beam_mi.visible = (overlay_mode != 2 and i == active_idx) or show_grab_wire
		if beam_mi.visible:
			beam_mi.material_override = xray_beam_mat if (is_xray and i == active_idx) else fallback_beam_mat
		if body_mi.visible or wheel_mi.visible or beam_mi.visible:
			sim_node.update_vehicle_meshes_for(i, body_mi if body_mi.visible else null, wheel_mi if wheel_mi.visible else null, beam_mi if beam_mi.visible else null)
		_update_vehicle_lamp_emission_for(i, s)
	wipers.update()
	stalks.update()
	_dirt.update()
	_glass.update()
	weather.fx.follow_cabin()
	_update_all_dummy_visuals()

func _update_all_dummy_visuals(replay_states: Variant = null) -> void:
	if sim_node == null:
		return
	airbags.update(vehicle_slots, sim_node.get_airbag_states())
	_dummy_cached_states = sim_node.get_dummy_states() if replay_states == null else replay_states
	if replay_states == null and occupants.sync(_dummy_cached_states):
		_dummy_cached_states = sim_node.get_dummy_states()
	if (_hud_frame_counter % 4 == 0) or dummy_injury_panel == null or _dummy_cached_states.size() != _dummy_rigs.size():
		_sync_dummy_injury_panel()
	if _dummy_cached_states.is_empty():
		if not _dummy_rigs.is_empty():
			for rig in _dummy_rigs.values():
				if is_instance_valid(rig):
					rig.queue_free()
			if replay_states == null:
				occupants.forget(_dummy_rigs.keys())
			_dummy_rigs.clear()
		if camera_mode == View.DUMMY:
			camera_mode = View.ORBIT
			_refresh_settings_labels()
		return
	if _dummy_root == null:
		_dummy_root = Node3D.new()
		_dummy_root.name = "CrashDummiesRoot"
		add_child(_dummy_root)
	var active_ai := view_actor()
	var fallen_id := int(occupants.fallen_driver(_dummy_cached_states, active_ai).get("id", -1)) if camera_mode == View.COCKPIT and cockpit_index == 0 and not is_walking and not photo_mode_active else -1
	var seen_ids := {}
	var dt := get_process_delta_time() * (time_scale if replay_states == null else 1.0) if not physics_frozen or replay_states != null else 0.0
	for st in _dummy_cached_states:
		var did: int = int(st.get("id", -1))
		if did < 0:
			continue
		seen_ids[did] = true
		var rig: OccupantRig = occupants.draw(st, _dummy_rigs, _dummy_root, dt, replay_states == null)
		var hide_head := false
		if camera_mode == View.DUMMY and did == _dummy_cam_id and not is_walking and not photo_mode_active:
			hide_head = true
		elif did == fallen_id:
			hide_head = true
		elif camera_mode == View.COCKPIT and not is_walking and not photo_mode_active and rig.actor_idx == active_ai and not bool(st.get("ejected", false)) and _cockpit_eye_near(st):
			hide_head = true
		rig.set_head_visible(not hide_head)
	for old_id in _dummy_rigs.keys():
		if not seen_ids.has(old_id):
			var old_rig: Node3D = _dummy_rigs[old_id]
			if is_instance_valid(old_rig):
				old_rig.queue_free()
			_dummy_rigs.erase(old_id)
			if replay_states == null:
				occupants.forget([old_id])

## The cockpit camera looks out of this person's head (a hood camera does not).
func _cockpit_eye_near(st: Dictionary) -> bool:
	var nodes: PackedVector3Array = st.get("nodes", PackedVector3Array())
	if nodes.size() < 12:
		return false
	var eye := Vector3((replay.cockpit if replay.active else sim_node.get_first_person_camera(cockpit_index)).get("pos", Vector3.INF))
	# The hips stay where they are when a hit throws the head out of the camera's place.
	return eye.distance_to(nodes[3]) < 0.55 or cockpit_index == 0 and int(st.get("seat_slot", -1)) == 0 and eye.distance_to(nodes[0]) < 0.95

## lens_only: rigidly moved traffic cars. Lamp lens materials only; the shader-space glow uses
## world positions that would trail a car that is not re-skinned, so it is switched off.
func _update_vehicle_lamp_emission_for(actor_idx: int, slot: Dictionary, lens_only := false) -> void:
	# 1. Update authentic RoR 2-frame anim_texture light materials (blinkers, brake, reverse, markers, dash indicators!)
	#    Uses C++ get_light_state_for(actor_idx) so coupled trailers sync lights live with their towing truck!
	var anim_lights: Array = slot.get("anim_light_mats", [])
	var smats: Array = slot.get("shader_mats", [])
	if anim_lights.is_empty() and smats.is_empty():
		return
	var lst: Dictionary = sim_node.get_light_state_for(actor_idx)
	var has_pwr: bool = bool(lst.get("has_power", false))
	var bm: int = int(lst.get("blinker_mode", 0))
	var bp: bool = bool(lst.get("blinker_phase", false))
	var braking: bool = bool(lst.get("braking", false))
	var reversing: bool = bool(lst.get("reversing", false))
	var head_mode: int = int(lst.get("headlight_mode", 1 if bool(lst.get("headlights", false)) else 0))
	var head_on: bool = head_mode >= 1
	var high_on: bool = (head_mode >= 2) or (head_mode >= 1 and not bool(lst.get("has_main_f", true)))
	var fog_on: bool = bool(lst.get("fog_lights", false))
	var beacon_on: bool = bool(lst.get("beacons", false))
	var left_on: bool = ((bm == 1 or bm == 3) and bp)
	var right_on: bool = ((bm == 2 or bm == 3) and bp)
	var mat_health: Dictionary = lst.get("mat_health", {})
	var front_health: float = float(lst.get("front_health", 1.0))
	var rear_health: float = float(lst.get("rear_health", 1.0))
	if not anim_lights.is_empty():
		for al in anim_lights:
			var role: String = str(al.get("role", ""))
			var mlow: String = str(al.get("mat_low", ""))
			var is_gauge_or_dash := (mlow.find("gauge") != -1 or mlow.find("dash") != -1 or mlow.find("gps") != -1 or mlow.find("screen") != -1)
			var want_on: bool = false
			if role == "left":
				want_on = left_on
			elif role == "right":
				want_on = right_on
			elif role == "brake":
				want_on = braking
			elif role == "reverse":
				want_on = reversing
			elif role == "marker":
				want_on = (head_on or fog_on) if bool(al.get("bound", false)) else has_pwr
			elif role == "headlight":
				want_on = head_on
			elif role == "highbeam":
				want_on = high_on
			elif role == "fog":
				want_on = fog_on
			elif role == "beacon":
				want_on = beacon_on
			elif role == "tail":
				want_on = head_on or fog_on
			elif role == "ignition":
				want_on = has_pwr
			# Real crash light failure: smashed lamp housings extinguish/flicker their lens mesh too!
			var lamp_h := 1.0
			if want_on and not is_gauge_or_dash:
				if not mlow.is_empty() and mat_health.has(mlow):
					lamp_h = float(mat_health[mlow])
				elif role in ["headlight", "highbeam", "fog"]:
					lamp_h = front_health
				elif role in ["tail", "brake", "reverse"]:
					lamp_h = rear_health
				elif role == "ignition" and al.end != "":
					lamp_h = front_health if al.end == "front" else rear_health
				if lamp_h <= 0.05:
					want_on = false
			var want_energy := 0.0
			if want_on:
				if role in ["left", "right", "beacon"]:
					want_energy = 3.2
				elif role == "brake":
					want_energy = 3.0
				elif role == "highbeam":
					want_energy = 2.6
				elif role == "headlight":
					want_energy = 2.35 if high_on else 1.75
				elif role == "reverse":
					want_energy = 2.4
				elif role == "ignition":
					want_energy = al.energy
				else:
					want_energy = 1.85
				want_energy *= lamp_h
			if want_on != bool(al.get("last_on", false)) or absf(want_energy - float(al.get("last_energy", -1.0))) > 0.05:
				al["last_on"] = want_on
				al["last_energy"] = want_energy
				var mat_any: Material = al["mat"]
				if mat_any is StandardMaterial3D:
					var smat := mat_any as StandardMaterial3D
					if al["tex_on"] != al["tex_off"] and al["tex_off"] != null:
						smat.albedo_texture = al["tex_on"] if want_on else al["tex_off"]
					# Keep emission_enabled=true permanently and ONLY adjust energy -> ZERO shader pipeline stalls on hazard blink!
					smat.emission_energy_multiplier = want_energy
				elif mat_any is ShaderMaterial:
					(mat_any as ShaderMaterial).set_shader_parameter("emission_strength", want_energy)

	if smats.is_empty():
		return
	if lens_only:
		if bool(slot.get("had_lamps", false)):
			slot["had_lamps"] = false
			slot["last_lamp_frame"] = -1
			slot["last_lamp_sig"] = -1
			for sm in smats:
				(sm as ShaderMaterial).set_shader_parameter("lamp_count", 0)
		return
	# Core-computed signature of every flare's intensity: covers 'd' (dashboard) lamps, custom blink
	# rates and the flares3 bulb fade, which the toggle states alone can't see.
	var lamp_sig: int = sim_node.get_lamp_signature_for(actor_idx)
	var any_lamp_on: bool = lamp_sig != 0
	if not any_lamp_on:
		if bool(slot.get("had_lamps", false)):
			slot["had_lamps"] = false
			slot["last_lamp_frame"] = -1
			for sm in smats:
				(sm as ShaderMaterial).set_shader_parameter("lamp_count", 0)
		return
	# Throttle lamp emitter uniform uploads when parked or unchanged (avoids 60fps C++->GDScript Dictionary churn during hazards!)
	var cur_frame := Engine.get_physics_frames()
	var state_sig := lamp_sig
	var vpos := sim_node.get_vehicle_position_for(actor_idx)
	var last_vpos: Vector3 = slot.get("last_lamp_vpos", Vector3(1e9, 1e9, 1e9))
	if int(slot.get("last_lamp_sig", -1)) == state_sig and vpos.distance_squared_to(last_vpos) < 0.0004 and (cur_frame - int(slot.get("last_lamp_frame", -99))) < 6:
		return
	slot["last_lamp_sig"] = state_sig
	slot["last_lamp_vpos"] = vpos
	slot["last_lamp_frame"] = cur_frame

	var emitters: Array = sim_node.get_lamp_emitters_for(actor_idx)
	# Skip shader-space lamp emitters for light roles already rendered via authentic RoR materialflarebindings / anim_texture EMISSION!
	if not anim_lights.is_empty() and not emitters.is_empty():
		var bound_roles := {}
		for al in anim_lights:
			if bool(al.get("bound", false)) or al.get("tex_on") != al.get("tex_off"):
				bound_roles[str(al.get("role", ""))] = true
		if not bound_roles.is_empty():
			var filtered: Array = []
			for em in emitters:
				var et := str(em.get("type", ""))
				if (et == "f" and (bound_roles.has("headlight") or bound_roles.has("highbeam"))) \
					or (et == "u" and bound_roles.has("fog")) \
					or (et == "s" and (bound_roles.has("marker") or bound_roles.has("beacon"))) \
					or (et == "b" and bound_roles.has("brake")) \
					or (et == "t" and bound_roles.has("tail")) \
					or (et == "R" and bound_roles.has("reverse")) \
					or (et == "l" and bound_roles.has("left")) \
					or (et == "r" and bound_roles.has("right")):
					continue
				filtered.append(em)
			emitters = filtered
	var cnt := mini(emitters.size(), 16)
	if cnt == 0:
		if bool(slot.get("had_lamps", false)):
			slot["had_lamps"] = false
			for sm in smats:
				(sm as ShaderMaterial).set_shader_parameter("lamp_count", 0)
		return

	slot["had_lamps"] = true
	var pos_arr: Array[Vector4]
	var col_arr: Array[Vector4]
	var dir_arr: Array[Vector4]
	if slot.has("lamp_pos_arr"):
		pos_arr = slot["lamp_pos_arr"]
		col_arr = slot["lamp_col_arr"]
		dir_arr = slot["lamp_dir_arr"]
	else:
		pos_arr = []
		col_arr = []
		dir_arr = []
		pos_arr.resize(16)
		col_arr.resize(16)
		dir_arr.resize(16)
		slot["lamp_pos_arr"] = pos_arr
		slot["lamp_col_arr"] = col_arr
		slot["lamp_dir_arr"] = dir_arr
	for k in range(16):
		if k < cnt:
			var em: Dictionary = emitters[k]
			var p: Vector3 = em.get("pos", Vector3.ZERO)
			var rad: float = float(em.get("radius", 0.18))
			var c: Color = em.get("color", Color(1.0, 0.44, 0.0, 1.0))
			var en: float = float(em.get("energy", 2.8))
			var dv: Vector3 = em.get("dir", Vector3.ZERO)
			pos_arr[k] = Vector4(p.x, p.y, p.z, rad)
			col_arr[k] = Vector4(c.r, c.g, c.b, en)
			dir_arr[k] = Vector4(dv.x, dv.y, dv.z, 0.0)
		else:
			pos_arr[k] = Vector4.ZERO
			col_arr[k] = Vector4.ZERO
			dir_arr[k] = Vector4.ZERO
	for sm in smats:
		var mat := sm as ShaderMaterial
		mat.set_shader_parameter("lamp_count", cnt)
		mat.set_shader_parameter("lamp_pos_rad", pos_arr)
		mat.set_shader_parameter("lamp_col", col_arr)
		mat.set_shader_parameter("lamp_dir", dir_arr)

# ----------------------------------------------------------------------------
# Lightweight Explosion Visual Effect (pure shader/unshaded sphere, zero lights)
# ----------------------------------------------------------------------------
func _spawn_explosion_fx(world_pos: Vector3, burst := false) -> void:
	replay.record_blast(world_pos, burst)
	active_blasts.append(_make_blast(world_pos))

func _make_blast(world_pos: Vector3) -> Dictionary:
	var mi := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = 0.65
	sm.height = 1.30
	sm.radial_segments = 16
	sm.rings = 10
	mi.mesh = sm
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	mat.albedo_color = Color(1.0, 0.52, 0.14, 0.92)
	mi.material_override = mat
	effects_root.add_child(mi)
	mi.global_position = world_pos + Vector3(0.0, 0.4, 0.0)
	return {"node": mi, "mat": mat, "age": 0.0, "dur": 0.48}

func _update_explosion_fx(delta: float) -> void:
	var i := active_blasts.size() - 1
	while i >= 0:
		var b: Dictionary = active_blasts[i]
		b["age"] = float(b["age"]) + delta
		var t := float(b["age"]) / float(b["dur"])
		var mi: MeshInstance3D = b["node"]
		if t >= 1.0 or not is_instance_valid(mi):
			if is_instance_valid(mi):
				mi.queue_free()
			active_blasts.remove_at(i)
		else:
			_pose_blast(b, t)
		i -= 1

func _pose_blast(b: Dictionary, t: float) -> void:
	var mi: MeshInstance3D = b.node
	var sc := 1.0 + t * 7.5
	mi.scale = Vector3.ONE * sc
	var mat: StandardMaterial3D = b["mat"]
	mat.albedo_color = Color(1.0, lerpf(0.68, 0.22, t), lerpf(0.24, 0.05, t), (1.0 - t) * (1.0 - t) * 0.92)

func _terrain_display_name(t: Dictionary) -> String:
	return _garage_ui._terrain_display_name(t)

func _terrain_display_desc(t: Dictionary) -> String:
	return _garage_ui._terrain_display_desc(t)

func _build_selector_cards() -> void:
	_garage_ui._build_selector_cards()

func _rebuild_vehicle_grid() -> void:
	_garage_ui._rebuild_vehicle_grid()

func _create_preview_card(title: String, subtitle: String, preview_path: String, min_sz: Vector2, thumb_h: int, on_click: Callable, is_disabled: bool = false, disabled_badge: String = "") -> PanelContainer:
	return _garage_ui._create_preview_card(title, subtitle, preview_path, min_sz, thumb_h, on_click, is_disabled, disabled_badge)

func _add_spec_row(key_text: String, val_text: String) -> void:
	_garage_ui._add_spec_row(key_text, val_text)

func _refresh_vehicle_specs_panel() -> void:
	_garage_ui._refresh_vehicle_specs_panel()

func _refresh_selector_highlights() -> void:
	_garage_ui._refresh_selector_highlights()

func _load_persistent_settings() -> void:
	_gfx_settings._load_persistent_settings()

func _save_persistent_settings() -> void:
	_gfx_settings._save_persistent_settings()

func set_modhub_api_url(url: String) -> void:
	modhub_api_url = url.strip_edges().trim_suffix("/")
	if modhub_api_url.is_empty():
		modhub_api_url = ModHubClient.DEFAULT_API_BASE_URL
	if mod_hub_client != null:
		mod_hub_client.set_base_url(modhub_api_url)
	_save_persistent_settings()

func set_developer_mode(enabled: bool) -> void:
	developer_mode = enabled
	_save_persistent_settings()
	if mod_hub_ui != null:
		mod_hub_ui.set_developer_mode(enabled)
	if profiler_panel != null and app_state == AppState.PLAYING:
		profiler_panel.visible = profiler_overlay_enabled or developer_mode
	_refresh_mods_ui()

func _set_garage_category(cat: String) -> void:
	_garage_ui._set_garage_category(cat)

func reload_catalogs_live() -> void:
	_garage_ui.reload_catalogs_live()

func _build_garage_filters_and_mods_ui() -> void:
	_garage_ui._build_garage_filters_and_mods_ui()

func _refresh_mods_ui() -> void:
	_garage_ui._refresh_mods_ui()

func _attach_beta_badge(btn: Button, badge_text: String = "BETA", right_margin: float = 12.0) -> void:
	_garage_ui._attach_beta_badge(btn, badge_text, right_margin)

func _build_about_ui() -> void:
	_garage_ui._build_about_ui()

func _build_multiplayer_ui() -> void:
	_mods_mp._build_multiplayer_ui()

func _enforce_mp_neutral_borders(node: Node) -> void:
	_mods_mp._enforce_mp_neutral_borders(node)

func _is_mp_local_zip_blocked() -> bool:
	return _mods_mp._is_mp_local_zip_blocked()

func _build_modhub_lookup() -> Dictionary:
	return _mods_mp._build_modhub_lookup()

func _is_vehicle_family_local_zip(fam: Dictionary, modhub_lookup: Dictionary = {}) -> bool:
	return _mods_mp._is_vehicle_family_local_zip(fam, modhub_lookup)

func _is_vehicle_blocked_in_current_room(v_idx: int, modhub_lookup: Dictionary = {}) -> bool:
	return _mods_mp._is_vehicle_blocked_in_current_room(v_idx, modhub_lookup)

func _mp_get_local_vehicle_info() -> Dictionary:
	return _mods_mp._mp_get_local_vehicle_info()

func _on_mp_room_entered(room: Dictionary, _my_peer_id: int, _peers: Array) -> void:
	_mods_mp._on_mp_room_entered(room, _my_peer_id, _peers)

func _on_mp_room_left(reason: String) -> void:
	_mods_mp._on_mp_room_left(reason)

func _on_mp_map_changed(map_id: String, map_name: String, by: String) -> void:
	_mods_mp._on_mp_map_changed(map_id, map_name, by)

func _on_mp_room_time_changed(hours: float, flow: bool, by: String, announce: bool) -> void:
	_mods_mp._on_mp_room_time_changed(hours, flow, by, announce)

func _on_mp_room_weather_changed(w: Dictionary, by: String, announce: bool, snap_now: bool) -> void:
	_mods_mp._on_mp_room_weather_changed(w, by, announce, snap_now)

func _mp_spawn_remote_vehicle(entry: Dictionary, spawn_pos: Vector3, spawn_yaw: float) -> int:
	return _mods_mp._mp_spawn_remote_vehicle(entry, spawn_pos, spawn_yaw)

func _mp_replace_remote_vehicle(actor_idx: int, entry: Dictionary) -> bool:
	return _mods_mp._mp_replace_remote_vehicle(actor_idx, entry)

func _mp_remove_remote_vehicle(actor_idx: int) -> bool:
	return _mods_mp._mp_remove_remote_vehicle(actor_idx)

func delete_installed_mod_safely(local_mod_id: String) -> bool:
	return _mods_mp.delete_installed_mod_safely(local_mod_id)

func _on_import_zip_pressed() -> void:
	_mods_mp._on_import_zip_pressed()

func start_background_zip_import(zip_path: String) -> String:
	return _mods_mp.start_background_zip_import(zip_path)

func import_mod_zip(zip_path: String) -> Dictionary:
	return _mods_mp.import_mod_zip(zip_path)

func _save_mod_preview_image(img: Image, dst_dir: String, mod_id: String) -> void:
	_mods_mp._save_mod_preview_image(img, dst_dir, mod_id)

func _render_procedural_fallback_preview(_title_hint: String, category: String = "vehicle") -> Image:
	return _mods_mp._render_procedural_fallback_preview(_title_hint, category)

func generate_missing_mod_previews(mod_dir: String, mod_id: String) -> void:
	_mods_mp.generate_missing_mod_previews(mod_dir, mod_id)

func _render_3d_mod_preview_async(mod_dir: String, mod_id: String, mdict: Dictionary) -> void:
	await _mods_mp._render_3d_mod_preview_async(mod_dir, mod_id, mdict)

func _on_map_card_selected(idx: int) -> void:
	_garage_ui._on_map_card_selected(idx)

func _on_vehicle_model_clicked(v_idx: int) -> void:
	_garage_ui._on_vehicle_model_clicked(v_idx)

func _on_vehicle_config_selected(c_idx: int, section: String = "") -> void:
	_garage_ui._on_vehicle_config_selected(c_idx, section)

func _rebuild_commands_panel() -> void:
	_sandbox_panels._rebuild_commands_panel()

func _update_commands_panel_live() -> void:
	if not commands_panel.visible:
		return
	for row in _tie_rows:
		if not is_instance_valid(row["btn"]) or sim_node == null:
			continue
		var tied_cnt := int(sim_node.get_tie_status_for(int(row["owner"])).get("tied", 0))
		if tied_cnt != int(row["last"]):
			row["last"] = tied_cnt
			_sandbox_panels.style_tie_row(row, tied_cnt)
	if is_instance_valid(_hook_toggle_btn) and sim_node != null and sim_node.has_method("get_hook_infos"):
		var hook_infos: Array = sim_node.get_hook_infos()
		var locked_hooks := 0
		for hi in hook_infos:
			if bool(hi.get("locked", false)):
				locked_hooks += 1
		if locked_hooks != _hook_last_locked:
			_hook_last_locked = locked_hooks
			_hook_toggle_btn.text = ("RELEASE (%d)" % locked_hooks) if locked_hooks > 0 else Loc.t("HOOK", "ЗАЦЕПИТЬ")
			if locked_hooks > 0:
				_style_button(_hook_toggle_btn, Color(0.88, 0.36, 0.12, 0.98), Color(1.0, 0.46, 0.18, 1.0), 8, 12, 5)
			else:
				_style_button(_hook_toggle_btn, Color(0.18, 0.25, 0.34, 0.96), Color(0.28, 0.38, 0.50, 1.0), 8, 12, 5)
	if not mech_widgets.is_empty():
		_sandbox_panels.update_mechanism_live()
		return
	if command_row_widgets.is_empty():
		return
	var cmds: Array = sim_node.get_vehicle_commands()
	if cmds.size() != command_row_widgets.size():
		_rebuild_commands_panel()
		return
	for i in range(cmds.size()):
		var prog: float = float(cmds[i].get("progress", 0.0))
		var moving: int = int(cmds[i].get("moving", 0))
		var w: Dictionary = command_row_widgets[i]
		var pb: ProgressBar = w["pb"]
		if is_instance_valid(pb):
			pb.value = prog * 100.0
		if bool(w["is_1p"]) and is_instance_valid(w["btn"]):
			var btn: Button = w["btn"]
			var is_open := (moving > 0) or (moving == 0 and prog > 0.5)
			btn.text = "CLOSE" if is_open else "OPEN"
			if is_open != bool(w["last_open"]):
				w["last_open"] = is_open
				if is_open:
					_style_button(btn, Color(0.88, 0.40, 0.12, 0.96), Color(0.98, 0.48, 0.18, 1.0), 6, 8, 3)
				else:
					_style_button(btn, Color(0.16, 0.21, 0.28, 0.95), Color(0.24, 0.32, 0.42, 1.0), 6, 8, 3)

func _point_on_mech_hold(pos: Vector2) -> bool:
	if mech_widgets.is_empty() or not commands_panel.visible:
		return false
	for w in mech_widgets:
		if str(w.get("kind", "")) != "hold":
			continue
		var b: Control = w.get("btn", null)
		if is_instance_valid(b) and b.is_visible_in_tree() and b.get_global_rect().has_point(pos):
			return true
	return false

## Opens the grouped mechanism panel the first time the player enters a crane / excavator / loader...
## Off by default (Settings > Gameplay enables it). Called on every active-vehicle change; cheap (one native query).
func _maybe_auto_open_mechanism_panel() -> void:
	if sim_node == null or sim_node.get_vehicle_count() <= 0:
		return
	if app_state != AppState.PLAYING:
		_mech_autoopen_pending = true
		return
	_mech_autoopen_pending = false
	var a_idx := sim_node.get_active_vehicle_index()
	var key := ""
	if a_idx >= 0 and a_idx < vehicle_slots.size():
		key = str((vehicle_slots[a_idx].get("entry", {}) as Dictionary).get("path", ""))
	if commands_panel.visible:
		_rebuild_commands_panel()
		return
	if not mech_panel_auto_open or key.is_empty() or _mech_auto_opened.has(key) or is_walking:
		return
	var cmds: Array = sim_node.get_vehicle_commands()
	if cmds.is_empty():
		return
	var layout: Dictionary = MECH_LAYOUT_SCRIPT.build_layout(cmds, Loc.is_ru(), sim_node.get_vehicle_name())
	if not bool(layout.get("has_mechanisms", false)):
		return
	_mech_auto_opened[key] = true
	slowmo_dropdown.visible = false
	signals_dropdown.visible = false
	vehicle_panel.visible = false
	if couplers_panel != null:
		couplers_panel.visible = false
	commands_panel.visible = true
	_rebuild_commands_panel()

func _set_all_onepress_commands(open_all: bool) -> void:
	for cmd in sim_node.get_vehicle_commands():
		if not bool(cmd.get("is_1press", false)):
			continue
		var sk: int = int(cmd.get("short_key", 0))
		var lk: int = int(cmd.get("long_key", 0))
		var prog: float = float(cmd.get("progress", 0.0))
		var moving: int = int(cmd.get("moving", 0))
		var cur_open := (moving > 0) or (moving == 0 and prog > 0.5)
		if cur_open != open_all:
			sim_node.toggle_command_pair(sk, lk)

# ----------------------------------------------------------------------------
# Radial Menu Actions
# ----------------------------------------------------------------------------
func _toggle_physics_freeze() -> void:
	physics_frozen = not physics_frozen
	sim_node.set_paused(physics_frozen or move_vehicle_mode)
	vehicle_audio.set_paused(physics_frozen)
	_set_time_scale(time_scale)
	_refresh_photo_pause_btn()

func _set_time_scale(val: float) -> void:
	time_scale = clampf(val, 0.05, 1.0)
	if time_scale < 0.98:
		saved_slowmo_scale = time_scale
	if absf(slowmo_slider.value - time_scale) > 0.005:
		slowmo_slider.value = time_scale
	slowmo_label.text = Loc.tr_text("TIME SCALE  |  %.2fx" % time_scale) if not physics_frozen else Loc.tr_text("TIME SCALE  |  PAUSED (0.00x)")
	slowmo_btn.text = "%.2fx" % time_scale if time_scale < 0.99 else "1.0x"
	if physics_frozen:
		slowmo_btn.text = "PAUSED" if language_code == "en" else "ПАУЗА"
	var slowmo_active := physics_frozen or time_scale < 0.99
	slowmo_btn.visible = slowmo_active
	_style_topbar_btn(slowmo_btn, slowmo_active, false)
	if btn_slowmo_pause != null:
		btn_slowmo_pause.text = ("ПРОДОЛЖИТЬ ФИЗИКУ" if physics_frozen else "ПАУЗА ФИЗИКИ (0x)") if language_code == "ru" else ("RESUME PHYSICS" if physics_frozen else "PAUSE PHYSICS (0x)")
		if physics_frozen:
			RixofUI.style_accent_button(btn_slowmo_pause, 2, 8, 5)
		else:
			_style_button(btn_slowmo_pause, RixofUI.COL_ASPHALT, RixofUI.COL_ASPHALT_HOVER, 2, 8, 5)
	if quick_slowmo_btn != null:
		var q_active := (not physics_frozen) and (time_scale < 0.99)
		quick_slowmo_btn.text = ""
		_style_topbar_btn(quick_slowmo_btn, q_active, false)

func toggle_quick_slowmo() -> void:
	if physics_frozen:
		_toggle_physics_freeze()
	if time_scale >= 0.98:
		_set_time_scale(clampf(saved_slowmo_scale, 0.05, 0.90))
	else:
		_set_time_scale(1.0)

## Upstream COMMON_TOGGLE_CUSTOM_PARTICLES: the vehicle's own 'particles' emitters.
func _toggle_custom_particles() -> void:
	sim_node.toggle_custom_particles()
	_show_hud_toast("EFFECTS ON" if sim_node.are_custom_particles_active() else "EFFECTS OFF")

func _sync_radial_state() -> void:
	radial_menu.set_freecam_mode(camera_mode == View.FREE)
	radial_menu.set_drivetrain_state(sim_node.get_drivetrain_state())
	var cpls: Array = sim_node.get_coupler_infos()
	var my_cpl_cnt := 0
	var locked_cnt := 0
	for c in cpls:
		if bool(c.get("is_active_actor", false)):
			my_cpl_cnt += 1
		if str(c.get("state", "")) == "locked":
			locked_cnt += 1
	radial_menu.set_vehicle_state(
		sim_node.get_vehicle_count(),
		sim_node.get_active_vehicle_index(),
		sim_node.get_vehicle_commands().size(),
		sim_node.is_engine_running(),
		sim_node.has_engine(),
		cpls.size() if cpls.size() > 0 else my_cpl_cnt,
		locked_cnt / 2
	)
	var cc_st: Dictionary = sim_node.get_cruise_control_state()
	var act_lst: Dictionary = sim_node.get_light_state_for(sim_node.get_active_vehicle_index())
	var act_td: Dictionary = sim_node.get_telemetry_dict()
	var has_lights_r: bool = bool(act_lst.get("has_main_f", false)) or bool(act_lst.get("has_fog_lights", false)) or bool(act_lst.get("has_beacons", false)) or bool(act_td.get("has_battery", true))
	var has_pneu_r: bool = bool(act_td.get("has_pneumatic_tyres", true))
	var can_explode_r: bool = bool(act_td.get("has_ice_engine", false)) or bool(act_td.get("is_electric", false))
	radial_menu.set_extra_vehicle_features(
		live_repair_enabled,
		node_grab_mode,
		bool(cc_st.get("enabled", false)),
		float(cc_st.get("target_kmh", 0.0)),
		sim_node.get_tyre_pressure(),
		_time_of_day_text(),
		sim_node.get_active_tethers().size(),
		sim_node.get_headlight_mode(),
		bool(act_lst.get("fog_lights", false)),
		bool(act_lst.get("beacons", false)),
		sim_node.get_blinker_mode() == 3,
		bool(act_lst.get("has_fog_lights", false)),
		bool(act_lst.get("has_beacons", false)),
		sim_node.has_custom_particles(),
		sim_node.are_custom_particles_active(),
		has_lights_r,
		has_pneu_r,
		can_explode_r,
		int(act_lst.get("headlight_modes", 2))
	)
	var sai_r: int = sim_node.get_active_vehicle_index()
	radial_menu.set_siren_state(siren != null and siren.has_siren(sai_r), siren != null and siren.is_on(sai_r), siren.mode_label(sai_r) if siren != null else "")
	radial_menu.set_gadget_state(car_gadgets.light_mode(sai_r) if car_gadgets.has_light(sai_r) else -1, int(car_gadgets.sensors_on(sai_r)) if car_gadgets.has_sensors(sai_r) else -1)
	radial_menu.set_wiper_state(int(wipers.state(sai_r).get("mode", 0)) if wipers.has_wipers(sai_r) else -1, wipers.has_washer(sai_r))
	radial_menu.set_belt_state(occupants.belt_state(sai_r))
	var active_ai_r: int = sim_node.get_active_vehicle_index()
	var act_dum_cnt := 0
	for dst_r in _dummy_cached_states:
		if int(dst_r.get("actor_idx", -1)) == active_ai_r and not (int(dst_r.get("seat_slot", 0)) == 0 and driver_seated_by_game(dst_r)):
			act_dum_cnt += 1
	radial_menu.set_dummies_active_count(act_dum_cnt)

func _is_gamepad_connected() -> bool:
	return _sim_gamepad_connected or (not Input.get_connected_joypads().is_empty())

func _get_gamepad_device_id() -> int:
	var pads := Input.get_connected_joypads()
	return pads[0] if not pads.is_empty() else -1

func _get_gamepad_name() -> String:
	if _sim_gamepad_connected and not _sim_gamepad_name.is_empty():
		return _sim_gamepad_name
	var dev_id := _get_gamepad_device_id()
	if dev_id >= 0:
		var nm := Input.get_joy_name(dev_id).strip_edges()
		return nm if not nm.is_empty() else ("Controller #%d" % (dev_id + 1))
	return "None"

func set_simulated_gamepad(connected: bool, dev_name: String = "Xbox Wireless Controller") -> void:
	_sim_gamepad_connected = connected
	_sim_gamepad_name = dev_name if connected else ""
	_refresh_gamepad_presence()

func _on_joy_connection_changed(_device: int, _connected: bool) -> void:
	_refresh_gamepad_presence()

func _refresh_gamepad_presence() -> void:
	var has_gp := _is_gamepad_connected()
	btn_tab_gamepad.visible = has_gp
	if not has_gp:
		if active_settings_tab == 3:
			_select_settings_tab(0)
		if using_gamepad_hud:
			_set_using_gamepad_hud(false)
	_refresh_gamepad_labels()

func _set_using_gamepad_hud(active: bool) -> void:
	if using_gamepad_hud == active:
		return
	using_gamepad_hud = active
	if active:
		active_touches.clear()
		_touch_clutch_id = -999
		_touch_clutch_val = 0.0
		_touch_gas_id = -999
		_touch_gas_val = 0.0
		_touch_brake_id = -999
		_touch_brake_val = 0.0
	_update_touch_controls_visibility()

func _is_desktop_platform() -> bool:
	if _force_desktop_mode:
		return true
	var os_n := OS.get_name()
	return os_n == "Linux" or os_n == "Windows" or os_n == "macOS"

func _apply_frame_limit() -> void:
	if frame_limit <= 0:
		Engine.max_fps = 0
		# Plain VSync halves the rate (60 -> 30 -> 20) as soon as a frame is a little late; adaptive shows it at once.
		# Where a driver has no adaptive mode Godot uses the plain one.
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ADAPTIVE if _is_desktop_platform() else DisplayServer.VSYNC_ENABLED)
	else:
		Engine.max_fps = frame_limit
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)

func _frame_limit_label() -> String:
	return "FPS LIMIT: VSYNC" if frame_limit <= 0 else "FPS LIMIT: %d FPS" % frame_limit

func _build_display_controls() -> void:
	_settings_ui._build_display_controls()

func set_dynamic_fpv_camera(on: bool) -> void:
	camera_dynamic_fpv = on
	if dynamic_cockpit_cam != null:
		dynamic_cockpit_cam.reset()
	for idx in range(_fpv_cam_style_buttons.size()):
		var b: Button = _fpv_cam_style_buttons[idx]
		if is_instance_valid(b):
			b.set_pressed_no_signal((idx == 1) == camera_dynamic_fpv)
	_save_persistent_settings()
	_refresh_settings_labels()

func _release_handbrake() -> void:
	if keyboard_handbrake:
		keyboard_handbrake = false
		sim_node.set_parking_brake(saved_parking_brake)


func _release_horn() -> void:
	if not _horn_key_held:
		return
	_horn_key_held = false
	if vehicle_audio != null and vehicle_audio.has_method("set_horn_active"):
		vehicle_audio.set_horn_active(false)
		replay.record_sound(&"horn", sim_node.get_active_vehicle_index(), 0.0)


func _prepare_vehicle_change() -> void:
	# Return temporary controls to the vehicle that received the press.
	_clear_all_touch_inputs()
	_live_repair_auto_timer = 0.0


func _release_hud_focus_if_non_text() -> void:
	if app_state != AppState.PLAYING or using_gamepad_hud or radial_menu.visible or active_modal != null:
		return
	var fo := get_viewport().gui_get_focus_owner()
	if fo != null and hud_root != null and hud_root.is_ancestor_of(fo) and not (fo is LineEdit or fo is TextEdit):
		fo.release_focus()

func _clear_all_touch_inputs() -> void:
	_tow_marker_flash_timer = 0.0
	if replay.active:
		replay.reset_input()
	if world_editor != null and world_editor.active:
		world_editor._clear_inputs()
	_release_handbrake()
	_release_horn()
	if sim_node != null and sim_node.has_method("set_bike_wheelie"):
		sim_node.set_bike_wheelie(0.0)
	_live_repair_holding = false
	_walk_jump_queued = false
	_sandbox_panels._release_all_mech_holds()
	if touch_scroll != null:
		touch_scroll.reset()
	active_touches.clear()
	_orbit_touch_positions.clear()
	_gear_touch_ids.clear()
	_pinch_prev_dist = 0.0
	_wheel_touch_id = -999
	if touch_steering_wheel != null:
		touch_steering_wheel.release_touch()
	_touch_clutch_id = -999
	_touch_clutch_val = 0.0
	_touch_gas_id = -999
	_touch_gas_val = 0.0
	_touch_brake_id = -999
	_touch_brake_val = 0.0
	_joystick_touch_id = -999
	if fc_joystick != null: fc_joystick.release()
	if mv_joystick != null: mv_joystick.release()
	if walk_joystick != null: walk_joystick.release()
	_cmd_scroll_touch_id = -999
	if _grab_active:
		_end_node_grab()

var _last_menu_back_ms: int = -10000

func _handle_android_go_back() -> void:
	if (boot_splash != null and boot_splash.visible) or (hardware_notice != null and hardware_notice.visible):
		return
	if active_modal:
		active_modal.dismiss()
		return
	if replay.active:
		replay.back()
		return
	if world_editor != null and world_editor.active:
		world_editor.back()
		return
	if is_instance_valid(gauge_editor):
		_close_hud_layout_editor()
		return
	if compat_overlay != null and is_instance_valid(compat_overlay) and compat_overlay.visible:
		compat_overlay.go_back()
		return
	if mod_download_manager and mod_download_manager.drawer_panel and mod_download_manager.drawer_panel.is_visible_in_tree():
		mod_download_manager.toggle_drawer()
		return
	if app_state == AppState.MODS and mod_hub_ui != null:
		if mod_hub_ui.is_dev_popup_open():
			mod_hub_ui._close_dev_popup()
			return
		if mod_hub_ui._confirm_backdrop != null and mod_hub_ui._confirm_backdrop.visible:
			mod_hub_ui._confirm_backdrop.hide()
			return
		if mod_hub_ui.detail_view_root != null and mod_hub_ui.detail_view_root.visible:
			mod_hub_ui._show_list_view()
			return
		_set_app_state(return_state)
		return
	if app_state == AppState.MULTIPLAYER and mp_ui != null:
		if mp_ui._pw_backdrop != null and mp_ui._pw_backdrop.visible:
			mp_ui._pw_backdrop.visible = false
			return
		if mp_ui._nick_backdrop != null and mp_ui._nick_backdrop.visible:
			mp_ui._nick_backdrop.visible = false
			if not mp_ui.nickname_configured:
				_set_app_state(return_state)
			return
		if mp_ui.current_tab == "create" and mp_ui.create_subscreen == "spawn":
			mp_ui._set_create_subscreen("map")
			return
		if mp_ui.current_tab == "create" and mp_ui.create_subscreen == "map":
			mp_ui._set_create_subscreen("form")
			return
		_set_app_state(return_state)
		return
	if app_state == AppState.PLAYING:
		if photo_mode_active:
			_exit_photo_mode()
			return
		if move_vehicle_mode:
			_exit_move_vehicle_mode(false)
			return
		if camera_mode == View.FREE:
			_exit_freecam()
			return
		if configurator_ui != null and configurator_ui.visible:
			configurator_ui.visible = false
			_update_touch_controls_visibility()
			return
		if radial_menu != null and radial_menu.visible:
			radial_menu.back()
			return
		if dummy_injury_panel != null and dummy_injury_panel.is_report_open():
			dummy_injury_panel.close_report()
			return
		if survey_map != null and survey_map.visible and survey_map.mode == SurveyMap.Mode.BIG:
			_set_survey_map_mode(SurveyMap.Mode.SMALL, false)
			return
		var hud_sc := _menu_scope()
		if hud_sc != null:
			_menu_back(hud_sc)
			return
		_set_app_state(AppState.PAUSED)
		return
	if app_state == AppState.MENU:
		if theme_picker != null and theme_picker.visible:
			if ui_theme_chosen:
				theme_picker.hide()
			return
		var now_ms := Time.get_ticks_msec()
		if now_ms - _last_menu_back_ms < 2200:
			get_tree().quit()
		else:
			_last_menu_back_ms = now_ms
			_show_hud_toast(Loc.t("Press Back again to exit", "Нажмите «Назад» ещё раз для выхода"), 2.0)
		return
	var sc := _menu_scope()
	if sc != null:
		_menu_back(sc)

func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_GO_BACK_REQUEST:
		_handle_android_go_back()
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_WM_WINDOW_FOCUS_OUT or what == NOTIFICATION_APPLICATION_PAUSED:
		_clear_all_touch_inputs()
	if what == NOTIFICATION_APPLICATION_PAUSED and _startup_ready:
		if replay.active:
			replay._pause()
		if OS.get_name() == "Android":
			world_saves.autosave()

func _init_free_hud_layout_controls() -> void:
	if _hud_controls_detached or hud_root == null:
		return
	_hud_controls_detached = true
	hud_free_layer = Control.new()
	hud_free_layer.name = "HudFreeControlsLayer"
	hud_free_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	hud_free_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud_root.add_child(hud_free_layer)
	# Keep free controls underneath TopBar and floating panels so menus/dropdowns always draw on top!
	var top_bar := hud_root.get_node_or_null("TopBar")
	if top_bar != null:
		hud_root.move_child(hud_free_layer, top_bar.get_index())

	if btn_wheelie == null and hud_free_layer != null:
		btn_wheelie = PanelContainer.new()
		btn_wheelie.name = "BtnWheelie"
		btn_wheelie.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_style_pad(btn_wheelie, 18)
		var wl := Label.new()
		wl.text = Loc.t("WHEELIE", "ВИЛЛИ")
		wl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		wl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		wl.add_theme_font_size_override("font_size", 18)
		wl.add_theme_color_override("font_color", Color(0.95, 0.96, 0.98, 0.96))
		wl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		btn_wheelie.add_child(wl)
		btn_wheelie.visible = false
		hud_free_layer.add_child(btn_wheelie)

	for item_id in ["steer_left", "steer_right", "wheel", "clutch", "gas", "brake", "handbrake", "wheelie", "reverse", "gears"]:
		var ctrl := _get_hud_item_control(item_id)
		if ctrl == null:
			continue
		var old_p := ctrl.get_parent()
		if old_p != null and old_p != hud_free_layer:
			old_p.remove_child(ctrl)
			hud_free_layer.add_child(ctrl)
		ctrl.set_anchors_preset(Control.PRESET_TOP_LEFT)
		ctrl.pivot_offset = Vector2.ZERO
		ctrl.size = HUD_LAYOUT_BASE_SIZES[item_id]

func _get_hud_item_control(id: String) -> Control:
	match id:
		"steer_left": return btn_steer_left
		"steer_right": return btn_steer_right
		"wheel": return touch_steering_wheel
		"clutch": return btn_clutch
		"gas": return btn_gas
		"brake": return btn_brake
		"handbrake": return btn_handbrake
		"wheelie": return btn_wheelie
		"reverse": return btn_reverse
		"gears": return manual_gears_box
		"gauges": return gauge_cluster
		"map":
			_ensure_survey_map()
			return survey_map_slot
		"damage": return damage_panel
		"dummy_injury":
			_ensure_dummy_injury_panel()
			return dummy_injury_panel
		"brake_temp":
			_ensure_hud_widget("brake_temp")
			return brake_temp_widget
		"tire_temp":
			_ensure_hud_widget("tire_temp")
			return tire_temp_widget
		"g_meter":
			_ensure_hud_widget("g_meter")
			return g_meter_widget
		"perf_timer":
			_ensure_hud_widget("perf_timer")
			return perf_timer_widget
		"drivetrain":
			_ensure_hud_widget("drivetrain")
			return drivetrain_widget
		"messages":
			return _status_feed_box
	return null

func _get_hud_item_scale(id: String) -> float:
	if id == "gauges":
		return gauge_zoom
	if hud_custom_layout.has(id):
		return clampf(float((hud_custom_layout[id] as Dictionary).get("scale", 1.0)), 0.50, 1.85)
	return 1.0

func _get_default_hud_item_pos(id: String, area: Rect2, base_sz: Vector2, factor: float) -> Vector2:
	var s := clampf(ui_scale_effective, 0.80, 1.22)
	var sw := base_sz.x * factor
	var sh := base_sz.y * factor
	var bl := Vector2(area.position.x, area.position.y + area.size.y)
	var br := Vector2(area.position.x + area.size.x, area.position.y + area.size.y)
	match id:
		"steer_left":  return Vector2(bl.x, bl.y - sh)
		"steer_right": return Vector2(bl.x + 174.0 * s, bl.y - sh)
		"wheel":       return Vector2(bl.x, bl.y - sh)
		"clutch":
			var left_top := (HUD_LAYOUT_BASE_SIZES["wheel"].y * _get_hud_item_scale("wheel") + 16.0) * s if steering_mode == 1 else (142.0 * s)
			return Vector2(bl.x, bl.y - left_top - sh)
		"gas":         return Vector2(br.x - sw, br.y - sh)
		"brake":       return Vector2(br.x - 138.0 * s - sw, br.y - sh)
		"handbrake":   return Vector2(br.x - sw, br.y - 170.0 * s - sh)
		"wheelie":     return Vector2(br.x - sw, br.y - 252.0 * s - sh)
		"reverse":     return Vector2(br.x - 138.0 * s - sw, br.y - 138.0 * s - sh)
		"gears":       return Vector2(br.x - 138.0 * s - sw, br.y - 138.0 * s - sh)
		"gauges":      return area.position + (area.size - base_sz * factor).max(Vector2.ZERO) * gauge_anchor
		"map":         return Vector2(br.x - sw, area.position.y + 64.0 * s)  # top-right, under the top bar
		"damage":       return Vector2(bl.x, area.position.y + 64.0 * s)
		"dummy_injury": return Vector2(bl.x + (96.0 if show_damage_diagram else 0.0) * s, area.position.y + 64.0 * s)
		"brake_temp":   return Vector2(bl.x, area.position.y + 258.0 * s)
		"tire_temp":    return Vector2(bl.x + (122.0 if show_brake_temp_widget else 0.0) * s, area.position.y + 258.0 * s)
		"g_meter":      return Vector2(br.x - sw, area.position.y + 250.0 * s)
		"perf_timer":   return Vector2(br.x - sw - (186.0 if int(survey_map_pref) != 0 else 0.0) * s, area.position.y + 64.0 * s)
		"drivetrain":   return Vector2(bl.x, area.position.y + 394.0 * s)
		"messages":     return Vector2(area.position.x + (area.size.x - sw) * 0.5, area.position.y + 60.0 * s)
	return area.position

func _place_hud_item(id: String, area: Rect2) -> void:
	var ctrl := _get_hud_item_control(id)
	if ctrl == null:
		return
	if id == "gauges":
		_place_gauges(ctrl, area)
		return
	var base_sz: Vector2 = HUD_LAYOUT_BASE_SIZES.get(id, ctrl.size)
	var item_sc := _get_hud_item_scale(id)
	var factor := clampf(ui_scale_effective, 0.78, 1.25) * item_sc
	factor = minf(factor, minf(area.size.x / maxf(base_sz.x, 1.0), area.size.y / maxf(base_sz.y, 1.0)))
	ctrl.pivot_offset = Vector2.ZERO
	ctrl.size = base_sz
	ctrl.scale = Vector2.ONE * factor
	var scaled_sz := base_sz * factor
	var room := (area.size - scaled_sz).max(Vector2.ZERO)
	if hud_custom_layout.has(id) and (hud_custom_layout[id] as Dictionary).has("anchor"):
		var a: Vector2 = ((hud_custom_layout[id] as Dictionary)["anchor"] as Vector2).clamp(Vector2.ZERO, Vector2.ONE)
		ctrl.global_position = area.position + room * a
	else:
		var def_p := _get_default_hud_item_pos(id, area, base_sz, factor)
		ctrl.global_position = Vector2(
			clampf(def_p.x, area.position.x, area.position.x + room.x),
			clampf(def_p.y, area.position.y, area.position.y + room.y))

func _apply_all_hud_item_layouts() -> void:
	if hud_root == null:
		return
	var area := hud_root.get_global_rect()
	if area.size.x < 100.0 or area.size.y < 100.0:
		return
	for id in HUD_LAYOUT_BASE_SIZES.keys():
		_place_hud_item(id, area)

func _set_hud_item_scale(id: String, sc: float) -> void:
	var clamped := clampf(sc, 0.55, 1.85)
	if id == "gauges":
		gauge_zoom = clampf(clamped, 0.6, 1.6)
		_place_gauges(gauge_cluster, hud_root.get_global_rect())
		return
	if not hud_custom_layout.has(id):
		var area := hud_root.get_global_rect()
		var ctrl := _get_hud_item_control(id)
		var room := (area.size - ctrl.get_global_rect().size).max(Vector2.ONE) if ctrl != null else Vector2.ONE
		var cur_a := ((ctrl.global_position - area.position) / room).clamp(Vector2.ZERO, Vector2.ONE) if ctrl != null else Vector2(0.5, 1.0)
		hud_custom_layout[id] = {"anchor": cur_a, "scale": clamped}
	else:
		(hud_custom_layout[id] as Dictionary)["scale"] = clamped
	_place_hud_item(id, hud_root.get_global_rect())

func _set_hud_item_from_global_pos(id: String, global_top_left: Vector2) -> void:
	var area := hud_root.get_global_rect()
	var ctrl := _get_hud_item_control(id)
	if ctrl == null:
		return
	var scaled_sz := ctrl.size * ctrl.scale
	var room := (area.size - scaled_sz).max(Vector2.ONE)
	var a := ((global_top_left - area.position) / room).clamp(Vector2.ZERO, Vector2.ONE)
	if id == "gauges":
		gauge_anchor = a
		_place_gauges(gauge_cluster, area)
		return
	var cur_sc := _get_hud_item_scale(id)
	hud_custom_layout[id] = {"anchor": a, "scale": cur_sc}
	_place_hud_item(id, area)

func _reset_custom_hud_layout() -> void:
	hud_custom_layout.clear()
	gauge_zoom = 1.0
	gauge_anchor = Vector2(0.5, 1.0)
	hud_edge_margin = 20.0 if (OS.get_name() in ["Android", "iOS"]) else 0.0
	_apply_hud_scale()

func _place_gauges(cluster: Control, area: Rect2) -> void:
	var factor := clampf(ui_scale_effective, 0.80, 1.22) * gauge_zoom
	factor = minf(factor, minf(area.size.x / cluster.size.x, area.size.y / cluster.size.y))
	cluster.pivot_offset = Vector2.ZERO
	cluster.scale = Vector2.ONE * factor
	cluster.global_position = area.position + (area.size - cluster.size * factor) * gauge_anchor

func _open_gauge_editor(from_settings: bool = true) -> void:
	if is_instance_valid(gauge_editor):
		return
	_hud_editor_from_settings = from_settings
	_clear_all_touch_inputs()
	var editor: Control = HUD_LAYOUT_EDITOR_SCRIPT.new()
	editor.setup(self)
	gauge_editor = editor
	if from_settings:
		settings_panel.hide()
	hud_root.show()
	var top_bar := hud_root.get_node_or_null("TopBar") as Control
	if top_bar != null:
		top_bar.hide()
	gauge_cluster.show()
	_update_touch_controls_visibility()
	_apply_hud_scale()
	$UILayer.add_child(editor)

func _close_hud_layout_editor() -> void:
	_clear_all_touch_inputs()
	_apply_hud_scale()
	_save_persistent_settings()
	var ed := gauge_editor
	gauge_editor = null
	if is_instance_valid(ed):
		ed.queue_free()
	var top_bar := hud_root.get_node_or_null("TopBar") as Control
	if top_bar != null:
		top_bar.show()
	if _hud_editor_from_settings:
		settings_panel.show()
		hud_root.hide()
	else:
		hud_root.show()
	_update_touch_controls_visibility()
	_refresh_settings_labels()

func _build_pc_controls_tab() -> void:
	_settings_ui._build_pc_controls_tab()

func _binding_rows(parent: VBoxContainer, title: String, entries: Array) -> void:
	_settings_ui._binding_rows(parent, title, entries)

func _refresh_pc_controls_labels() -> void:
	_settings_ui._refresh_pc_controls_labels()

func adjust_camera_zoom(scale_factor: float) -> void:
	if is_walking:
		on_foot.zoom(scale_factor)
		return
	if camera_mode == View.COCKPIT:
		return
	cam_orbit_dist = clampf(cam_orbit_dist * scale_factor, CAM_DIST_MIN, CAM_DIST_MAX)

func _build_profiler_overlay() -> void:
	_settings_ui._build_profiler_overlay()

func _update_gauge_cluster_visibility() -> void:
	if gauge_cluster == null:
		return
	if photo_mode_active or is_walking or camera_mode == View.FREE or move_vehicle_mode:
		gauge_cluster.visible = false
		return
	if camera_mode == View.COCKPIT:
		gauge_cluster.visible = show_cockpit_hud_gauges
	else:
		gauge_cluster.visible = true

func _update_touch_controls_visibility() -> void:
	var in_sandbox_mode: bool = (camera_mode == View.FREE or move_vehicle_mode or is_walking or photo_mode_active)
	var hide_for_pc: bool = _is_desktop_platform() and (not pc_show_touch_hud)
	var show_touch := (not photo_mode_active) and (is_instance_valid(gauge_editor) or (not hide_for_pc) and (not (using_gamepad_hud and gamepad_auto_hide_touch)) and (not in_sandbox_mode))
	left_pad.visible = show_touch
	if btn_steer_left != null: btn_steer_left.visible = show_touch and (steering_mode == 0)
	if btn_steer_right != null: btn_steer_right.visible = show_touch and (steering_mode == 0)
	if touch_steering_wheel != null: touch_steering_wheel.visible = show_touch and (steering_mode == 1)
	if tilt_indicator_panel != null: tilt_indicator_panel.visible = show_touch and (steering_mode == 2)
	var editing_hud_t := is_instance_valid(gauge_editor)
	var act_has_eng := (sim_node == null or sim_node.get_vehicle_count() <= 0 or sim_node.has_engine())
	var act_has_hyd := act_has_eng
	var act_has_pb := true
	if sim_node != null and sim_node.get_vehicle_count() > 0:
		var td_tc: Dictionary = sim_node.get_telemetry_dict()
		act_has_hyd = bool(td_tc.get("has_hydraulic_brakes", act_has_eng))
		var ai_tc: int = sim_node.get_active_vehicle_index()
		if ai_tc >= 0 and ai_tc < vehicle_slots.size() and str(vehicle_slots[ai_tc].get("entry", {}).get("drivetrain", "")) == "FREEWHEEL":
			act_has_pb = act_has_hyd
	right_pad.visible = show_touch and (editing_hud_t or act_has_eng or act_has_hyd or act_has_pb)
	if btn_gas != null: btn_gas.visible = show_touch and (editing_hud_t or act_has_eng)
	if btn_brake != null: btn_brake.visible = show_touch and (editing_hud_t or act_has_hyd)
	btn_handbrake.visible = show_touch and (editing_hud_t or act_has_pb)
	if btn_wheelie != null:
		_refresh_wheelie_allowed()
		btn_wheelie.visible = show_touch and (_wheelie_cache_allowed or editing_hud_t)
	manual_gears_box.visible = show_touch and (gearbox_mode > 0) and (editing_hud_t or act_has_eng)
	btn_clutch.visible = show_touch and (gearbox_mode == 2) and (editing_hud_t or act_has_eng)
	btn_reverse.visible = show_touch and (gearbox_mode == 0) and (editing_hud_t or act_has_eng)
	_refresh_quick_radio_btn()
	_refresh_quick_air_btn()
	_update_gauge_cluster_visibility()
	_update_status_pill_display()
	if freecam_overlay != null:
		freecam_overlay.visible = (camera_mode == View.FREE and not move_vehicle_mode and not is_walking and not photo_mode_active)
		if fc_joystick != null:
			fc_joystick.visible = not hide_for_pc
		if fc_right_pad != null:
			fc_right_pad.visible = not hide_for_pc
	if move_car_overlay != null:
		move_car_overlay.visible = move_vehicle_mode and not is_walking and not photo_mode_active
		if mv_joystick != null:
			mv_joystick.visible = not hide_for_pc
		if mv_right_grid != null:
			mv_right_grid.visible = not hide_for_pc
	if walk_overlay != null:
		walk_overlay.visible = is_walking and camera_mode != View.FREE and not move_vehicle_mode and not photo_mode_active
		if walk_joystick != null:
			walk_joystick.visible = not hide_for_pc
		if walk_right_pad != null:
			walk_right_pad.visible = not hide_for_pc
	if _gas_prompt_panel != null and (camera_mode == View.FREE or move_vehicle_mode or is_walking or photo_mode_active):
		_gas_prompt_panel.visible = false
	if _status_feed_box != null:
		var editing_hud := is_instance_valid(gauge_editor)
		var cfg_open_m := (configurator_ui != null and configurator_ui.visible)
		_status_feed_box.visible = show_messages_widget and (editing_hud or (camera_mode != View.FREE and not photo_mode_active and not cfg_open_m))
		if not show_messages_widget:
			_messages_preview_active = false
			if hud_toast_panel != null:
				hud_toast_panel.visible = false
			_hud_toast_timer = 0.0
			for ex in _status_feed_extras:
				var p: Control = ex.get("panel", null)
				if is_instance_valid(p):
					p.queue_free()
			_status_feed_extras.clear()
		elif editing_hud:
			if hud_toast_panel != null and hud_toast_label != null and not hud_toast_panel.visible:
				hud_toast_label.text = Loc.t("Messages & vehicle events", "Сообщения и события авто")
				hud_toast_panel.visible = true
				_messages_preview_active = true
		elif _messages_preview_active:
			_messages_preview_active = false
			if hud_toast_panel != null:
				hud_toast_panel.visible = false
			_hud_toast_timer = 0.0
	if camera_mode == View.FREE or photo_mode_active:
		for hb in _walk_handle_buttons:
			if is_instance_valid(hb):
				hb.visible = false
	if damage_diagram != null:
		var cfg_open := (configurator_ui != null and configurator_ui.visible)
		var dmg_parent := damage_diagram.get_parent()
		if dmg_parent is Control:
			(dmg_parent as Control).visible = show_damage_diagram and not in_sandbox_mode and not cfg_open
		else:
			damage_diagram.visible = show_damage_diagram and not in_sandbox_mode and not cfg_open
	_update_dummy_injury_visibility(in_sandbox_mode)
	_update_extra_hud_widgets_visibility(in_sandbox_mode)
	if status_pill != null:
		_update_status_pill_display()
	if action_pill != null:
		action_pill.visible = not photo_mode_active
	if profiler_panel != null:
		profiler_panel.visible = (profiler_overlay_enabled or developer_mode) and (app_state == AppState.PLAYING) and (not photo_mode_active) and (camera_mode != View.FREE)
	if xray_telemetry_panel != null:
		xray_telemetry_panel.visible = (overlay_mode == 3 or overlay_mode == 4) and (app_state == AppState.PLAYING) and (not photo_mode_active)
	if mp_ui != null:
		if mp_ui.ingame_bar != null:
			mp_ui.ingame_bar.visible = (mp_client != null and (mp_client.in_room or mp_client._is_reconnecting)) and (not photo_mode_active)
		if photo_mode_active:
			if mp_ui.chat_panel != null:
				mp_ui.chat_panel.visible = false
			if mp_ui.players_panel != null:
				mp_ui.players_panel.visible = false
	if photo_overlay != null:
		photo_overlay.visible = photo_mode_active
	if (photo_mode_active or camera_mode == View.FREE) and dummies_panel != null:
		dummies_panel.visible = false

func _update_status_pill_display(vname: String = "", fps: int = -1, def_b: int = -1, brk_b: int = -1) -> void:
	if status_pill == null:
		return
	if vname.is_empty() and sim_node != null and sim_node.get_vehicle_count() > 0:
		vname = sim_node.get_vehicle_name()
	if fps < 0:
		fps = Engine.get_frames_per_second()
	if (def_b < 0 or brk_b < 0) and sim_node != null and sim_node.get_vehicle_count() > 0:
		var td := sim_node.get_telemetry_dict()
		def_b = int(td.get("deformed_beams", 0))
		brk_b = int(td.get("broken_beams", 0))
	var parts: Array[String] = []
	if show_vehicle_name and not vname.is_empty():
		parts.append(vname)
	if show_fps_counter:
		parts.append("%d FPS" % fps)
	var has_telemetry := not parts.is_empty()
	if telemetry_label != null:
		telemetry_label.visible = has_telemetry
		if has_telemetry:
			telemetry_label.text = "  •  ".join(parts)
	var integrity: float = float(damage_diagram.overall_integrity) if damage_diagram != null else 1.0
	var dmg_pct := clampi(int(round((1.0 - integrity) * 100.0)), 0, 100)
	if (def_b > 0 or brk_b > 0) and dmg_pct == 0:
		dmg_pct = 1
	var show_dmg := show_damage_counter and (dmg_pct > 0)
	var dmg_col := Color(0.98, 0.84, 0.24, 1.0)
	if dmg_pct >= 60:
		dmg_col = Color(1.0, 0.28, 0.24, 1.0)
	elif dmg_pct >= 25:
		dmg_col = Color(1.0, 0.52, 0.16, 1.0)
	if damage_badge != null:
		damage_badge.visible = show_dmg
		if show_dmg:
			var dmg_prefix := "ПОВРЕЖДЕНИЯ" if language_code == "ru" else "DAMAGE"
			damage_badge.text = "%s: %d%%" % [dmg_prefix, dmg_pct]
			damage_badge.add_theme_color_override("font_color", dmg_col)
	var accent := status_pill.get_node_or_null("HBox/AccentBar") as ColorRect
	if accent != null:
		accent.visible = false
	var dot := status_pill.get_node_or_null("HBox/StatusDot") as Panel
	if dot == null:
		var hb := status_pill.get_node_or_null("HBox") as HBoxContainer
		if hb != null:
			dot = Panel.new()
			dot.name = "StatusDot"
			dot.custom_minimum_size = Vector2(8, 8)
			dot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
			hb.add_child(dot)
			hb.move_child(dot, 0)
	if dot != null:
		var dot_col := dmg_col if (show_dmg and not has_telemetry) else RixofUI.COL_ACCENT
		dot.add_theme_stylebox_override("panel", RixofUI.box(dot_col, 4, 0, 0, 0, 0))
	var cfg_open := (configurator_ui != null and configurator_ui.visible)
	status_pill.visible = (not photo_mode_active) and (not cfg_open) and (camera_mode != View.FREE) and (has_telemetry or show_dmg)

func _refresh_gamepad_labels() -> void:
	lbl_gp_device.text = "CONNECTED: " + _get_gamepad_name()
	lbl_dz_val.text = "%d%%" % int(round(gamepad_deadzone * 100.0))
	lbl_lin_val.text = "%.1fx" % gamepad_linearity
	btn_gp_layout.text = "LAYOUT: STANDARD" if gamepad_layout == 0 else "LAYOUT: BUMPERS"
	if pad_guide_layout != gamepad_layout:
		pad_guide_layout = gamepad_layout
		lbl_gp_guide.hide()
		if pad_guide:
			pad_guide.get_parent().remove_child(pad_guide)
			pad_guide.queue_free()
		pad_guide = VBoxContainer.new()
		lbl_gp_guide.get_parent().add_child(pad_guide)
		var standard := gamepad_layout == 0
		_binding_rows(pad_guide, "Driving", [
			["Left stick", "Steer"], ["RT / LT", "Accelerate / brake"], ["A / Cross", "Parking brake"],
			["B / X" if standard else "RB / LB", Loc.t("Shift up / down (semi-auto, manual)", "Передача выше / ниже (полуавтомат, механика)")],
			["LB" if standard else "Right stick down", "Clutch"], ["X", "Reverse in automatic"],
			["D-pad ← / →", "Turn signals"], ["D-pad ↑ / ↓", "Hazards / ignition"], ["R3", "Reset vehicle"]])
		_binding_rows(pad_guide, "Camera and time", [
			["Y / Triangle", "Cycle cameras"], ["Right stick", "Look / move along camera rail"],
			["LB + D-pad ↑ / ↓", "Zoom"], ["Hold Select + Start", "Freeze / resume physics"], ["Start", "Pause menu"]])
		_binding_rows(pad_guide, "Menus and garage", [
			["Select or L3", "Radial menu"], ["Left stick / D-pad", "Navigate"], ["A / Cross or X", "Select"],
			["B / Circle", "Back"], ["Right stick ↑ / ↓", "Scroll list"], ["LB / RB", "Focus Replace / Spawn in garage"], ["Vehicle → Lights / Time", "Lighting and simulation speed"], ["Right stick in HUD editor", "Position gauges"]])
		_binding_rows(pad_guide, "Free camera and placement", [
			["Left stick / RT / LT", "Move / raise / lower"], ["Right stick", "Look or rotate vehicle"],
			["A / B", "Teleport here or place / return or cancel"], ["X / Y", "Change speed / upright vehicle"]])
	btn_gp_autohide.text = "AUTO-HIDE TOUCH HUD: " + ("ON" if gamepad_auto_hide_touch else "OFF")
	btn_gp_rumble.text = "VIBRATION / RUMBLE: " + ("ON" if gamepad_rumble else "OFF")

func _compute_auto_hud_scale() -> float:
	# Smart physical-screen-aware UI scale for Android phones, phablets, tablets & desktop
	var win_sz := DisplayServer.window_get_size()
	var dpi := float(DisplayServer.screen_get_dpi())
	if win_sz.x > 0 and win_sz.y > 0 and dpi >= 120.0:
		var diag_in := sqrt(float(win_sz.x * win_sz.x + win_sz.y * win_sz.y)) / dpi
		if diag_in < 5.8:
			return 1.12 # Compact phone: boost buttons for comfortable thumbs
		elif diag_in < 6.4:
			return 1.05 # Standard phone
		elif diag_in > 9.0:
			return 0.88 # Large tablet: crisp, non-giant controls
	# Also ensure controls never crowd gauges on narrow aspect ratios (< 16:9)
	var vp_sz := get_viewport().get_visible_rect().size
	if vp_sz.x > 100.0 and vp_sz.y > 100.0:
		var aspect := vp_sz.x / vp_sz.y
		if aspect < 1.60:
			return 0.90
	return 1.0

func _apply_hud_scale() -> void:
	_apply_safe_area_margins()
	ui_scale_effective = _compute_auto_hud_scale() if ui_scale_auto else clampf(ui_scale_manual, 0.75, 1.35)
	_apply_hud_scale_now()
	call_deferred("_apply_hud_scale_now")

func _apply_hud_scale_now() -> void:
	var s := Vector2(ui_scale_effective, ui_scale_effective)
	if left_controls_group != null:
		left_controls_group.pivot_offset = Vector2(0.0, left_controls_group.size.y)
		left_controls_group.scale = s
	if right_controls_group != null:
		right_controls_group.pivot_offset = Vector2(right_controls_group.size.x, right_controls_group.size.y)
		right_controls_group.scale = s
	if gauge_cluster != null:
		_place_gauges(gauge_cluster, hud_root.get_global_rect())
	if _hud_controls_detached:
		_apply_all_hud_item_layouts()

	# Uniformly scale ALL top-bar & floating HUD panels (TopBar pills, Commands, Couplers, Vehicle, SlowMo, Signals, Damage!)
	var top_s := clampf(ui_scale_effective, 0.85, 1.30)
	var drop_s := clampf(ui_scale_effective, 0.85, 1.25)
	var drop_v := Vector2(drop_s, drop_s)
	var top_btn_h := roundf(44.0 * top_s)
	var top_font := maxi(12, int(round(14.0 * top_s)))
	var status_font := maxi(13, int(round(15.0 * top_s)))
	var drop_top := top_btn_h + 22.0

	# TopBar is an HBoxContainer (Godot Containers reset child .scale), so scale real button/font sizes natively!
	if status_pill != null:
		status_pill.scale = Vector2.ONE
	if action_pill != null:
		action_pill.scale = Vector2.ONE
	if telemetry_label != null:
		telemetry_label.add_theme_font_size_override("font_size", status_font)
	if damage_badge != null:
		damage_badge.add_theme_font_size_override("font_size", top_font)
	if radial_btn != null:
		radial_btn.custom_minimum_size = Vector2(roundf(54.0 * top_s), top_btn_h)
	if cam_btn != null:
		cam_btn.custom_minimum_size = Vector2(roundf(88.0 * top_s), top_btn_h)
		cam_btn.add_theme_font_size_override("font_size", top_font)
	if switch_car_btn != null:
		switch_car_btn.custom_minimum_size = Vector2(roundf(84.0 * top_s), top_btn_h)
		switch_car_btn.add_theme_font_size_override("font_size", top_font)
	if quick_slowmo_btn != null:
		quick_slowmo_btn.custom_minimum_size = Vector2(roundf(54.0 * top_s), top_btn_h)
		quick_slowmo_btn.add_theme_font_size_override("font_size", top_font)
	if quick_radio_btn != null:
		quick_radio_btn.custom_minimum_size = Vector2(roundf(50.0 * top_s), top_btn_h)
		quick_radio_btn.add_theme_font_size_override("font_size", top_font)
	if quick_missions_btn != null:
		quick_missions_btn.custom_minimum_size = Vector2(roundf(50.0 * top_s), top_btn_h)
		quick_missions_btn.add_theme_font_size_override("font_size", top_font)
	if slowmo_btn != null:
		slowmo_btn.custom_minimum_size = Vector2(roundf(68.0 * top_s), top_btn_h)
		slowmo_btn.add_theme_font_size_override("font_size", top_font)
	for icon_btn in [signals_btn, reset_btn, pause_btn, menu_btn]:
		if icon_btn != null:
			(icon_btn as Button).custom_minimum_size = Vector2(roundf(48.0 * top_s), top_btn_h)
	if damage_panel != null:
		_place_hud_item("damage", hud_root.get_global_rect())
	if dummy_injury_panel != null:
		_place_hud_item("dummy_injury", hud_root.get_global_rect())
	for wid in ["brake_temp", "tire_temp", "g_meter", "perf_timer"]:
		if _get_hud_item_control(wid) != null:
			_place_hud_item(wid, hud_root.get_global_rect())
	for right_panel in [commands_panel, couplers_panel, vehicle_panel, slowmo_dropdown, signals_dropdown]:
		if right_panel != null and right_panel is Control:
			var rp: Control = right_panel as Control
			var prev_h: float = rp.offset_bottom - rp.offset_top
			rp.offset_top = drop_top
			if prev_h > 20.0:
				rp.offset_bottom = drop_top + prev_h
			rp.pivot_offset = Vector2(rp.size.x, 0.0)
			rp.scale = drop_v

	var sb_s := clampf(ui_scale_effective, 0.85, 1.28)
	var sb_v := Vector2(sb_s, sb_s)
	if fc_joystick != null:
		fc_joystick.pivot_offset = Vector2(0.0, fc_joystick.size.y)
		fc_joystick.scale = sb_v
	if fc_right_pad != null:
		fc_right_pad.pivot_offset = Vector2(fc_right_pad.size.x, fc_right_pad.size.y)
		fc_right_pad.scale = sb_v
	if mv_joystick != null:
		mv_joystick.pivot_offset = Vector2(0.0, mv_joystick.size.y)
		mv_joystick.scale = sb_v
	if mv_right_grid != null:
		mv_right_grid.pivot_offset = Vector2(mv_right_grid.size.x, mv_right_grid.size.y)
		mv_right_grid.scale = sb_v
	if mv_action_bar != null:
		mv_action_bar.pivot_offset = Vector2(mv_action_bar.size.x * 0.5, 0.0)
		mv_action_bar.scale = Vector2(clampf(ui_scale_effective, 0.85, 1.20), clampf(ui_scale_effective, 0.85, 1.20))

func _setup_settings_scroll() -> void:
	_settings_ui._setup_settings_scroll()

func _select_settings_tab(tab_idx: int) -> void:
	_settings_ui._select_settings_tab(tab_idx)

func _ensure_vehicle_refuel_ui() -> void:
	_sandbox_panels._ensure_vehicle_refuel_ui()

func _refuel_active_vehicle(amount_frac: float) -> void:
	if sim_node == null or not sim_node.has_engine():
		return
	sim_node.refuel_vehicle(amount_frac)
	var td := sim_node.get_telemetry_dict()
	var pct := int(round(float(td.get("fuel_level", 1.0)) * 100.0))
	_show_hud_toast(("ЗАПРАВЛЕНО: %d%%" if language_code == "ru" else "REFUELED: %d%%") % pct, 2.0)
	_refresh_vehicle_panel()

## Saves the active vehicle as a new build and shows it selected in MY BUILDS.
func garage_save_current_prompt() -> String:
	if garage_saves == null or sim_node == null or sim_node.get_vehicle_count() <= 0:
		return ""
	var id: String = garage_saves.save_active(garage_saves.default_name())
	if id.is_empty():
		_show_hud_toast(Loc.t("Could not save the build", "Не удалось сохранить сборку"), 1.8)
		return ""
	pending_save_id = id
	_show_hud_toast(Loc.t("Saved to garage: ", "Сохранено в гараж: ") + str(garage_saves.get_save(id).get("name", "")), 2.0)
	_on_garage_saves_changed()
	return id

func _on_garage_saves_changed() -> void:
	if app_state == AppState.VEHICLE_SELECT and garage_category_filter == "saved":
		_rebuild_vehicle_grid()
		_refresh_selector_highlights()

func toggle_radio_panel() -> void:
	_radio_session_active = true
	if radio_panel == null and hud_root != null:
		radio_panel = RADIO_PANEL_SCRIPT.new()
		radio_panel.setup(self, radio)
		hud_root.add_child(radio_panel)
		radio_panel.visibility_changed.connect(_refresh_quick_radio_btn)
	_refresh_quick_radio_btn()
	if radio_panel == null:
		return
	if radio_panel.visible:
		radio_panel.visible = false
	else:
		if tyres_panel != null:
			tyres_panel.visible = false
		radio_panel.open()

func toggle_traffic_panel() -> void:
	if traffic_panel == null and hud_root != null:
		traffic_panel = TRAFFIC_PANEL_SCRIPT.new()
		traffic_panel.setup(self, traffic)
		hud_root.add_child(traffic_panel)
		traffic_panel.visibility_changed.connect(_refresh_quick_traffic_btn)
	if traffic_panel == null:
		return
	if traffic_panel.visible:
		traffic_panel.visible = false
	else:
		if radio_panel != null:
			radio_panel.visible = false
		if tyres_panel != null:
			tyres_panel.visible = false
		traffic_panel.open()

func toggle_weather_panel() -> void:
	if weather_panel == null and hud_root != null:
		weather_panel = WEATHER_PANEL_SCRIPT.new()
		weather_panel.setup(self)
		hud_root.add_child(weather_panel)
	if weather_panel == null:
		return
	if weather_panel.visible:
		weather_panel.visible = false
		return
	for other: Control in [radio_panel, tyres_panel, faults_panel, air_panel, traffic_panel, dummies_panel, ai_panel, couplers_panel, commands_panel, vehicle_panel, slowmo_dropdown, signals_dropdown]:
		if other != null:
			other.visible = false
	weather_panel.open()

func toggle_ai_panel() -> void:
	if ai_panel == null and hud_root != null:
		ai_panel = AI_PANEL_SCRIPT.new()
		ai_panel.setup(self, vehicle_ai)
		hud_root.add_child(ai_panel)
	if ai_panel == null:
		return
	if ai_panel.visible:
		ai_panel.visible = false
		return
	for other: Control in [radio_panel, tyres_panel, faults_panel, air_panel, traffic_panel, dummies_panel, weather_panel, couplers_panel, commands_panel, vehicle_panel, slowmo_dropdown, signals_dropdown]:
		if other != null:
			other.visible = false
	ai_panel.open()

func toggle_air_panel(force_open: bool = false) -> void:
	if sim_node == null:
		return
	var st: Dictionary = sim_node.get_vehicle_air_suspension()
	if not bool(st.get("enabled", false)):
		if air_panel != null:
			air_panel.visible = false
		_refresh_quick_air_btn()
		return
	if air_panel == null and hud_root != null:
		air_panel = AIR_SUSPENSION_PANEL_SCRIPT.new()
		air_panel.setup(self)
		hud_root.add_child(air_panel)
		air_panel.visibility_changed.connect(_refresh_quick_air_btn)
	if air_panel == null:
		return
	if air_panel.visible and not force_open:
		air_panel.visible = false
		return
	for other: Control in [radio_panel, tyres_panel, faults_panel, traffic_panel, dummies_panel, weather_panel, ai_panel, couplers_panel, commands_panel, vehicle_panel, slowmo_dropdown, signals_dropdown]:
		if other != null:
			other.visible = false
	air_panel.open()

func _refresh_quick_air_btn() -> void:
	var has_air := false
	if sim_node != null and sim_node.get_vehicle_count() > 0:
		var st: Dictionary = sim_node.get_vehicle_air_suspension()
		has_air = bool(st.get("enabled", false))
	if air_panel != null and not has_air:
		air_panel.visible = false
	if quick_air_btn != null:
		quick_air_btn.visible = has_air and app_state == AppState.PLAYING and not photo_mode_active
		quick_air_btn.text = Loc.t("AIR", "ПНЕВМА")
		var on: bool = air_panel != null and air_panel.visible
		_style_topbar_btn(quick_air_btn, on, false)

func _refresh_quick_traffic_btn() -> void:
	if quick_traffic_btn != null:
		var on: bool = (traffic_panel != null and traffic_panel.visible) or (traffic != null and traffic.recording)
		_style_topbar_btn(quick_traffic_btn, on, false)

func _refresh_quick_radio_btn() -> void:
	if radio != null and radio.is_playing():
		_radio_session_active = true
	if quick_radio_btn != null:
		var want_vis := _radio_session_active and app_state == AppState.PLAYING and not photo_mode_active
		if quick_radio_btn.visible != want_vis:
			quick_radio_btn.visible = want_vis
			_rebuild_topbar_separators()
		var on: bool = (radio_panel != null and radio_panel.visible) or (radio != null and radio.is_playing())
		_style_topbar_btn(quick_radio_btn, on, false)

func _ensure_tyres_panel() -> void:
	_sandbox_panels._ensure_tyres_panel()

func _refresh_tyres_panel() -> void:
	_sandbox_panels._refresh_tyres_panel()

func _ensure_faults_panel() -> void:
	_sandbox_panels._ensure_faults_panel()

func _refresh_faults_panel() -> void:
	_sandbox_panels._refresh_faults_panel()

func _get_dummy_state_by_id(did: int) -> Dictionary:
	for st in _dummy_cached_states:
		if int(st.get("id", -1)) == did:
			return st
	return {}

## passengers_only: the driver's own view is the cockpit camera already.
func _find_first_dummy_for_active(passengers_only := false) -> int:
	if sim_node == null:
		return -1
	var ai: int = sim_node.get_active_vehicle_index()
	for st in _dummy_cached_states:
		if int(st.get("actor_idx", -1)) == ai and not (passengers_only and int(st.get("seat_slot", 0)) == 0 and driver_seated_by_game(st)):
			return int(st.get("id", -1))
	return -1

func _get_limp_occupants() -> Array:
	var ai: int = sim_node.get_active_vehicle_index()
	return _dummy_cached_states.filter(func(st: Dictionary) -> bool: return int(st.get("actor_idx", -1)) == ai and (st.get("ejected", false) or st.get("ragdoll_in_cabin", false)))

func driver_seated_by_game(st: Dictionary) -> bool:
	return occupants.driver_enabled and not occupants._manual.has(int(st.get("id", -1)))

## The belt button of the people panel: for the car chosen there.
func _toggle_vehicle_dummy_stay_in_cabin() -> void:
	if sim_node != null:
		_toggle_seat_belts(_sandbox_panels.dummy_car())


## Everybody in the car buckles up or takes the belt off; without it a crash throws them into the wheel or out.
func _toggle_seat_belts(ai: int) -> void:
	if sim_node == null or ai < 0:
		return
	var on: bool = occupants.toggle_belts(ai)
	_belts_changed(Loc.t("SEAT BELTS ON", "РЕМНИ ПРИСТЁГНУТЫ") if on else Loc.t("SEAT BELTS OFF", "РЕМНИ ОТСТЁГНУТЫ"))


## One person does; `who` is the name of the seat.
func _toggle_belt_of(ai: int, slot: int, who: String) -> void:
	if sim_node == null or ai < 0:
		return
	var on: bool = occupants.toggle_belt_of(ai, slot)
	_belts_changed(who.to_upper() + ": " + (Loc.t("BELT ON", "РЕМЕНЬ ПРИСТЁГНУТ") if on else Loc.t("BELT OFF", "РЕМЕНЬ ОТСТЁГНУТ")))


func _belts_changed(toast: String) -> void:
	_update_all_dummy_visuals()
	if dummies_panel != null and dummies_panel.visible:
		_refresh_dummies_panel()
	_show_hud_toast(toast, 1.8)

func _enter_dummy_camera() -> void:
	if sim_node == null:
		return
	if is_walking:
		exit_walk_mode()
	if camera_mode == View.FREE:
		_exit_freecam()
	var ai: int = sim_node.get_active_vehicle_index()
	var did := _selected_dummy_id
	if _get_dummy_state_by_id(did).is_empty() or int(_get_dummy_state_by_id(did).get("actor_idx", -1)) != ai:
		did = _find_first_dummy_for_active()
	if did < 0:
		did = sim_node.spawn_dummy(ai, 0, occupants.belt_on(ai, 0))
		_update_all_dummy_visuals()
	if did < 0:
		return
	_selected_dummy_id = did
	cameras.select(cameras.eyes_of(did))

func _cycle_dummy_camera_target() -> void:
	if sim_node == null:
		return
	var ai: int = sim_node.get_active_vehicle_index()
	var ids: Array[int] = []
	for st in _dummy_cached_states:
		if int(st.get("actor_idx", -1)) == ai:
			ids.append(int(st.get("id", -1)))
	if ids.is_empty():
		return
	_selected_dummy_id = ids[(ids.find(_selected_dummy_id) + 1) % ids.size()]
	cameras.select(cameras.eyes_of(_selected_dummy_id))

func _apply_selected_dummy_offset_from_sliders() -> void:
	if _dummy_ui_syncing or sim_node == null or _selected_dummy_id < 0:
		return
	var off := Vector3(_dummy_sl_x.value, _dummy_sl_y.value, _dummy_sl_z.value)
	sim_node.set_dummy_seat_offset(_selected_dummy_id, off)
	_update_all_dummy_visuals()
	if _dummy_off_lbl != null:
		_dummy_off_lbl.text = ("ПОЗИЦИЯ: X %.2f  Y %.2f  Z %.2f" if language_code == "ru" else "OFFSET: X %.2f  Y %.2f  Z %.2f") % [off.x, off.y, off.z]

func _ensure_dummies_panel() -> void:
	_sandbox_panels._ensure_dummies_panel()

func _refresh_dummies_panel() -> void:
	_sandbox_panels._refresh_dummies_panel()

func _refresh_vehicle_panel() -> void:
	_ensure_vehicle_refuel_ui()
	if not sim_node.has_engine():
		if _veh_refuel_box != null:
			_veh_refuel_box.visible = false
		var cur_ai := sim_node.get_active_vehicle_index()
		var is_freewheel := (cur_ai >= 0 and cur_ai < vehicle_slots.size() and str(vehicle_slots[cur_ai].get("entry", {}).get("drivetrain", "")) == "FREEWHEEL")
		lbl_power_status.text = Loc.t("FREEWHEEL  •  NO ENGINE", "БЕЗ ДВИГАТЕЛЯ") if is_freewheel else Loc.t("TRAILER  •  NO ENGINE", "ПРИЦЕП  •  БЕЗ ДВИГАТЕЛЯ")
		lbl_power_status.add_theme_color_override("font_color", Color(0.68, 0.74, 0.82))
		btn_power_toggle.text = "N/A"
		btn_power_toggle.disabled = true
		_style_button(btn_power_toggle, Color(0.12, 0.14, 0.18, 0.75), Color(0.12, 0.14, 0.18, 0.75), 6, 8, 4)
		lbl_engine_status.text = Loc.t("ENGINE: NONE (COASTING)", "ДВИГАТЕЛЬ: ОТСУТСТВУЕТ") if is_freewheel else Loc.t("ENGINE: NONE (TOWED)", "ДВИГАТЕЛЬ: НЕТ (ПРИЦЕП)")
		lbl_engine_status.add_theme_color_override("font_color", Color(0.54, 0.60, 0.68))
		btn_engine_toggle.text = "N/A"
		btn_engine_toggle.disabled = true
		_style_button(btn_engine_toggle, Color(0.12, 0.14, 0.18, 0.75), Color(0.12, 0.14, 0.18, 0.75), 6, 8, 4)
		return
	btn_power_toggle.disabled = false
	var has_pwr: bool = sim_node.has_ignition_contact()
	var eng_on: bool = sim_node.is_engine_running()
	var cranking: bool = sim_node.is_starter_active() or vehicle_audio.is_starter_cranking()

	lbl_power_status.text = "POWER: ON" if has_pwr else "POWER: OFF"
	lbl_power_status.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0) if has_pwr else Color(0.58, 0.64, 0.72))
	btn_power_toggle.text = "TURN OFF" if has_pwr else "TURN ON"
	_style_button(btn_power_toggle, Color(0.20, 0.24, 0.30, 0.96) if has_pwr else Color(0.92, 0.40, 0.12, 0.96), Color(0.28, 0.33, 0.41, 1.0) if has_pwr else Color(1.0, 0.49, 0.19, 1.0), 6, 8, 4)

	if not has_pwr:
		lbl_engine_status.text = "ENGINE: NO POWER"
		lbl_engine_status.add_theme_color_override("font_color", Color(0.58, 0.64, 0.72))
		btn_engine_toggle.text = "NO POWER"
		btn_engine_toggle.disabled = true
		_style_button(btn_engine_toggle, Color(0.12, 0.14, 0.18, 0.75), Color(0.12, 0.14, 0.18, 0.75), 6, 8, 4)
	elif cranking and not eng_on:
		lbl_engine_status.text = "ENGINE: CRANKING..."
		lbl_engine_status.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
		btn_engine_toggle.text = Loc.t("STOP CRANK", "СТОП СТАРТЕР")
		btn_engine_toggle.disabled = false
		_style_button(btn_engine_toggle, Color(0.32, 0.20, 0.16, 0.96), Color(0.44, 0.26, 0.20, 1.0), 6, 8, 4)
	elif eng_on:
		lbl_engine_status.text = "ENGINE: RUNNING"
		lbl_engine_status.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
		btn_engine_toggle.text = "STOP ENGINE"
		btn_engine_toggle.disabled = false
		_style_button(btn_engine_toggle, Color(0.18, 0.22, 0.28, 0.95), Color(0.26, 0.31, 0.39, 1.0), 6, 8, 4)
	else:
		lbl_engine_status.text = "ENGINE: OFF"
		lbl_engine_status.add_theme_color_override("font_color", Color(0.84, 0.88, 0.94))
		btn_engine_toggle.text = "START ENGINE"
		btn_engine_toggle.disabled = false
		_style_button(btn_engine_toggle, Color(0.92, 0.40, 0.12, 0.96), Color(1.0, 0.49, 0.19, 1.0), 6, 8, 4)
	if _veh_refuel_box != null:
		var td := sim_node.get_telemetry_dict()
		var is_ice := bool(td.get("has_ice_engine", true))
		_veh_refuel_box.visible = is_ice
		if is_ice:
			var fpct := clampf(float(td.get("fuel_level", 1.0)) * 100.0, 0.0, 100.0)
			var station_tag := ("  •  АЗС" if language_code == "ru" else "  •  GAS STATION") if _at_gas_station else ""
			_veh_fuel_lbl.text = ("%s: %d%%%s" % ["ТОПЛИВО / ЗАПРАВИТЬ" if language_code == "ru" else "FUEL / REFUEL", int(round(fpct)), station_tag])
			_veh_fuel_lbl.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24) if (_at_gas_station or fpct < 18.0) else Color(0.88, 0.92, 0.98))
			_veh_fuel_bar.value = fpct
			if _veh_temp_lbl != null:
				var bt := roundi(float(td.get("engine_temp_c", 82.0)))
				var at := roundi(float(td.get("ambient_temp_c", weather.now_temp_c)))
				_veh_temp_lbl.visible = true
				if _veh_cool_btn != null:
					_veh_cool_btn.visible = true
					_veh_cool_btn.text = Loc.t("COOL ENGINE", "ОСТУДИТЬ")
				if _veh_choke_btn != null:
					var is_runaway := bool(td.get("diesel_runaway", false))
					_veh_choke_btn.visible = is_runaway
					if is_runaway:
						_veh_choke_btn.text = Loc.t("CUT AIR INTAKE (STOP RUNAWAY)", "ПЕРЕКРЫТЬ ВПУСК (СТОП РАЗНОС)")
				_veh_temp_lbl.text = (Loc.t("BLOCK: %+d°C  •  AIR: %+d°C", "БЛОК: %+d°C  •  ВОЗДУХ: %+d°C")) % [bt, at]
				_veh_temp_lbl.add_theme_color_override("font_color", Color(0.56, 0.84, 1.0) if bt <= 0 else RixofUI.COL_TEXT_MUTED)
	if vehicle_panel != null:
		Loc.apply_tree(vehicle_panel)

func _refresh_signals_ui() -> void:
	var sai := sim_node.get_active_vehicle_index()
	var lst: Dictionary = sim_node.get_light_state_for(sai)
	var has_pwr := bool(lst.get("has_power", true))
	var bm := int(lst.get("blinker_mode", 0)) if has_pwr else 0
	var ph := bool(lst.get("blinker_phase", false)) if has_pwr else false
	var hl_m := int(lst.get("headlight_mode", 0)) if has_pwr else 0
	var hl_modes := int(lst.get("headlight_modes", 2))
	var has_fog := bool(lst.get("has_fog_lights", false))
	var has_bcn := bool(lst.get("has_beacons", false))
	var fog_on := has_pwr and has_fog and bool(lst.get("fog_lights", false))
	var bcn_on := has_pwr and has_bcn and bool(lst.get("beacons", false))
	var has_srn: bool = siren != null and siren.has_siren(sai)
	var srn_on: bool = has_pwr and has_srn and siren.is_on(sai)
	var glass: Dictionary = wipers.state(sai)
	var wipe := int(glass.get("mode", 0)) if wipers.has_wipers(sai) else -1
	var washing := int(float(glass.get("spray", 0.0)) > 0.05) if wipers.has_washer(sai) else -1
	var st_key: int = bm * 256 + (1 if ph else 0) + hl_m * 2 + (8 if fog_on else 0) + (16 if bcn_on else 0) + (32 if has_fog else 0) + (64 if has_bcn else 0) + (128 if has_srn else 0) + (4096 if srn_on else 0) + (8192 * (int(siren.mode_of(sai)) if has_srn else 0)) + ((1 << 20) if hl_modes <= 1 else 0) + (1 << 24) * (wipe + 1) + (1 << 28) * (washing + 1)
	if st_key == _last_blinker_ui_state:
		return
	_last_blinker_ui_state = st_key

	var idle_bg := RixofUI.card(0.96)
	var idle_h := RixofUI.COL_ASPHALT_HOVER
	var low_on := Color(0.18, 0.62, 0.34, 0.96)
	var high_on := Color(0.16, 0.44, 0.86, 0.98)
	var amb_on := RixofUI.COL_ACCENT
	var amb_dim := Color(RixofUI.COL_ACCENT.r * 0.45, RixofUI.COL_ACCENT.g * 0.45, RixofUI.COL_ACCENT.b * 0.45, 0.92)
	var haz_on := RixofUI.COL_RED
	var haz_dim := Color(RixofUI.COL_RED.r * 0.48, RixofUI.COL_RED.g * 0.48, RixofUI.COL_RED.b * 0.48, 0.92)

	if bm != 0:
		_style_topbar_btn(signals_btn, ph, false)
	elif hl_m >= 1 or fog_on or bcn_on:
		_style_topbar_btn(signals_btn, true, false)
	else:
		_style_topbar_btn(signals_btn, false, false)

	btn_headlights.set_pressed_no_signal(hl_m > 0)
	if hl_modes <= 1:
		btn_headlights.text = Loc.t("ON", "ВКЛ") if hl_m > 0 else Loc.t("LIGHTS", "ФАРЫ")
	else:
		btn_headlights.text = Loc.t("HIGH", "ДАЛЬН.") if hl_m >= 2 else (Loc.t("LOW", "БЛИЖН.") if hl_m == 1 else Loc.t("LIGHTS", "ФАРЫ"))
	RixofUI.style_button(btn_headlights, high_on if hl_m >= 2 else (low_on if hl_m == 1 else idle_bg), idle_h, 12, 8, 5, false)
	if btn_fog_lights != null:
		btn_fog_lights.visible = has_fog
		RixofUI.style_button(btn_fog_lights, amb_on if fog_on else idle_bg, RixofUI.COL_ACCENT_HOVER if fog_on else idle_h, 12, 8, 5, fog_on)
	if btn_beacons != null:
		btn_beacons.visible = has_bcn
		RixofUI.style_button(btn_beacons, amb_on if bcn_on else idle_bg, RixofUI.COL_ACCENT_HOVER if bcn_on else idle_h, 12, 8, 5, bcn_on)
	if btn_siren != null:
		btn_siren.visible = has_srn
		btn_siren.text = siren.mode_label(sai) if srn_on else "SRN"
		RixofUI.style_button(btn_siren, haz_on if srn_on else idle_bg, RixofUI.COL_RED_HOVER if srn_on else idle_h, 12, 8, 5, false)
	if btn_wipers != null:
		btn_wipers.visible = wipe >= 0
		btn_wipers.level = maxi(wipe, 0)
		RixofUI.style_button(btn_wipers, amb_on if wipe > 0 else idle_bg, RixofUI.COL_ACCENT_HOVER if wipe > 0 else idle_h, 12, 8, 5, wipe > 0)
		btn_washer.visible = washing >= 0
		btn_washer.level = maxi(washing, 0)
		RixofUI.style_button(btn_washer, amb_on if washing > 0 else idle_bg, RixofUI.COL_ACCENT_HOVER if washing > 0 else idle_h, 12, 8, 5, washing > 0)
	if signals_dropdown != null:
		var extra_w := (64.0 if has_fog else 0.0) + (64.0 if has_bcn else 0.0) + (64.0 if has_srn else 0.0) + (64.0 if wipe >= 0 else 0.0) + (64.0 if washing >= 0 else 0.0)
		var w_sig := 304.0 + extra_w
		var map_pad := 0.0
		if survey_map_slot != null and survey_map_slot.visible and survey_map != null and survey_map.mode == 1:
			map_pad = survey_map_slot.size.x * survey_map_slot.scale.x + 14.0
		signals_dropdown.offset_right = -map_pad
		signals_dropdown.offset_left = -(map_pad + w_sig)
	RixofUI.style_button(btn_sig_left, (amb_on if ph else amb_dim) if bm == 1 else idle_bg, RixofUI.COL_ACCENT_HOVER if bm == 1 else idle_h, 12, 8, 5, bm == 1 and ph)
	RixofUI.style_button(btn_sig_hazard, (haz_on if ph else haz_dim) if bm == 3 else idle_bg, RixofUI.COL_RED_HOVER if bm == 3 else idle_h, 12, 8, 5, false)
	RixofUI.style_button(btn_sig_right, (amb_on if ph else amb_dim) if bm == 2 else idle_bg, RixofUI.COL_ACCENT_HOVER if bm == 2 else idle_h, 12, 8, 5, bm == 2 and ph)

## Off -> with pauses -> slow -> fast -> off. mode: set this one.
func switch_wipers(mode := -1) -> void:
	var ai: int = sim_node.get_active_vehicle_index()
	if not wipers.has_wipers(ai) or not _glass_has_power():
		return
	var next: int = (int(wipers.state(ai).get("mode", 0)) + 1) % 4 if mode < 0 else mode
	sim_node.set_wipers_for(ai, next)
	_show_hud_toast([Loc.t("WIPERS OFF", "ДВОРНИКИ ВЫКЛЮЧЕНЫ"), Loc.t("WIPERS: WITH PAUSES", "ДВОРНИКИ: С ПАУЗАМИ"), Loc.t("WIPERS: SLOW", "ДВОРНИКИ: МЕДЛЕННО"), Loc.t("WIPERS: FAST", "ДВОРНИКИ: БЫСТРО")][next], 1.0)
	_last_blinker_ui_state = -1
	_refresh_signals_ui()


func wash_windscreen(seconds: float) -> void:
	var ai: int = sim_node.get_active_vehicle_index()
	if wipers.has_washer(ai) and _glass_has_power():
		sim_node.wash_windscreen_for(ai, seconds)


func _glass_has_power() -> bool:
	if not sim_node.has_engine():
		return true
	var td_gp: Dictionary = sim_node.get_telemetry_dict()
	if bool(td_gp.get("has_light_power", false)):
		return true
	if bool(td_gp.get("battery_dead", false)):
		_show_hud_toast(Loc.t("BATTERY DEAD — NO POWER", "АККУМУЛЯТОР РАЗРЯЖЕН — НЕТ ПИТАНИЯ"), 1.6)
	else:
		_show_hud_toast(Loc.t("TURN ON THE IGNITION FIRST", "СНАЧАЛА ВКЛЮЧИТЕ ЗАЖИГАНИЕ"), 1.4)
	return false


func _reset_active_vehicle() -> void:
	_clear_all_touch_inputs()
	sim_node.reset_vehicle()
	var rst_ai := sim_node.get_active_vehicle_index()
	if mp_client != null and mp_client.in_room and rst_ai >= 0:
		var rst_pos := sim_node.get_vehicle_position()
		var rst_fwd := sim_node.get_vehicle_direction()
		var rst_yaw := atan2(rst_fwd.z, -rst_fwd.x) if Vector2(rst_fwd.x, rst_fwd.z).length_squared() > 0.04 else 0.0
		var safe_rst: Dictionary = mp_client.find_safe_spawn_pose(rst_pos, rst_yaw, rst_ai)
		if bool(safe_rst.get("shifted", false)):
			sim_node.teleport_active_vehicle(safe_rst["pos"], float(safe_rst["yaw"]), true)
			sim_node.step_exact_substeps(80)
	if _glass != null and rst_ai >= 0 and rst_ai < vehicle_slots.size():
		_glass.clear_frost_for(vehicle_slots[rst_ai])
	if bulk_cargo != null:
		bulk_cargo.refill_actor(rst_ai)
	smoothed_cam_target = sim_node.get_orbit_center()
	orbit_velocity = Vector3.ZERO
	if camera_mode == View.ORBIT:
		var fwd_r := sim_node.get_vehicle_direction()
		if Vector2(fwd_r.x, fwd_r.z).length_squared() > 0.04:
			orbit_heading = atan2(-fwd_r.x, -fwd_r.z)
		cam_orbit_yaw = 0.0
		_cam_manual_hold = 0.0
		_cam_reverse_active = false
	sim_node.set_blinker_mode(0)
	sim_node.set_gearbox_mode(gearbox_mode)
	is_reverse_engaged = false
	if not sim_node.has_engine() or not auto_start_engine:
		if sim_node.has_engine():
			sim_node.set_ignition_contact(false)
			if sim_node.has_method("cool_engine_to_ambient") and weather.now_temp_c < 10.0:
				sim_node.cool_engine_to_ambient()
				sim_node.set_ignition_contact(false)
		vehicle_audio.stop_engine_audio()
	else:
		vehicle_audio.play_starter()
	_update_all_vehicle_visuals()
	_update_vehicle_lod_visibility()
	damage_diagram.set_damage_zones(sim_node.get_damage_zones())
	_last_puncture_events = 0
	_update_status_pill_display()
	if commands_panel.visible:
		_rebuild_commands_panel()
	if couplers_panel != null and couplers_panel.visible:
		_rebuild_couplers_panel()
	if dummies_panel != null and dummies_panel.visible:
		_refresh_dummies_panel()
	if vehicle_panel.visible:
		_refresh_vehicle_panel()
	_last_blinker_ui_state = -1
	if mp_client != null and mp_client.in_room:
		mp_client.notify_local_reset()
	_refresh_signals_ui()

func _set_clean_hud(on: bool) -> void:
	clean_hud = on
	# Keep touch hit testing, controls and their layout active.
	hud_root.modulate.a = 0.0 if on else 1.0
	for items in [radial_menu.driving_items, radial_menu.freecam_items]:
		for item in items:
			if item.id == "clean_hud":
				item.label = "SHOW HUD" if on else "HIDE HUD"


func _toggle_radial_menu(show_menu: bool) -> void:
	if show_menu:
		_clear_all_touch_inputs()
	radial_menu.visible = show_menu
	if gauge_cluster != null:
		if show_menu:
			gauge_cluster.visible = false
		else:
			_update_touch_controls_visibility()
	if show_menu:
		cameras.close()
		slowmo_dropdown.visible = false
		signals_dropdown.visible = false
		radial_menu.reset_to_root()
		_sync_radial_state()

func show_range_toast(drive: Dictionary) -> void:
	var ratio := float(drive.get("ratio", 1.0))
	if ratio > 1.01:
		_show_hud_toast(Loc.t("LOW RANGE ×%s: more pull, lower speed", "ПОНИЖЕННАЯ ×%s: больше тяги, меньше скорость") % str(snappedf(ratio, 0.01)), 3.0)
	else:
		_show_hud_toast(Loc.t("LOW RANGE OFF", "ПОНИЖЕННАЯ ВЫКЛЮЧЕНА"), 2.0)

func _on_radial_action(action_id: String) -> void:
	if action_id in ["drive_mode", "drive_range", "drive_wheels", "drive_axles", "drive_tc", "drive_abs"]:
		match action_id:
			"drive_mode": sim_node.toggle_transfer_mode()
			"drive_range": sim_node.toggle_transfer_range()
			"drive_tc": sim_node.toggle_traction_control()
			"drive_abs": sim_node.toggle_anti_lock_brake()
			_: sim_node.cycle_differentials(action_id == "drive_axles")
		var drive: Dictionary = sim_node.get_drivetrain_state()
		radial_menu.set_drivetrain_state(drive)
		if action_id == "drive_range":
			show_range_toast(drive)
		return
	if action_id == "seat_belts":
		_toggle_seat_belts(sim_node.get_active_vehicle_index())
		_sync_radial_state()
		return
	if action_id in ["light_low", "light_high", "light_fog", "light_beacon", "light_hazard", "light_particles", "light_siren", "light_siren_mode", "light_cabin", "parking_sensors", "wipers", "washer"]:
		match action_id:
			"wipers":
				switch_wipers()
			"washer":
				wash_windscreen(1.6)
			"light_cabin":
				car_gadgets.cycle_light(sim_node.get_active_vehicle_index())
			"parking_sensors":
				car_gadgets.toggle_sensors(sim_node.get_active_vehicle_index())
			"light_siren":
				siren.toggle(sim_node.get_active_vehicle_index())
			"light_siren_mode":
				siren.cycle_mode(sim_node.get_active_vehicle_index())
			"light_particles":
				_toggle_custom_particles()
			"light_low":
				sim_node.set_headlight_mode(0 if sim_node.get_headlight_mode() >= 1 else 1)
			"light_high":
				var h_lst: Dictionary = sim_node.get_light_state_for(sim_node.get_active_vehicle_index())
				if int(h_lst.get("headlight_modes", 2)) <= 1:
					sim_node.set_headlight_mode(0 if sim_node.get_headlight_mode() >= 1 else 1)
				else:
					sim_node.set_headlight_mode(1 if sim_node.get_headlight_mode() >= 2 else 2)
			"light_fog":
				sim_node.toggle_fog_lights()
			"light_beacon":
				sim_node.toggle_beacons()
			"light_hazard":
				sim_node.toggle_blinker_mode(3)
		_update_all_vehicle_visuals()
		_update_road_headlights()
		_last_blinker_ui_state = -1
		_refresh_signals_ui()
		_sync_radial_state()
		return
	_toggle_radial_menu(false)
	match action_id:
		"clean_hud":
			_set_clean_hud(not clean_hud)
		"respawn":
			_reset_active_vehicle()
		"configurator":
			if configurator_ui != null and configurator_ui.visible:
				close_configurator()
			else:
				open_configurator()
		"walk_mode":
			if is_walking:
				exit_walk_mode()
			else:
				enter_walk_mode()
		"dummies", "gear":
			slowmo_dropdown.visible = false
			signals_dropdown.visible = false
			commands_panel.visible = false
			vehicle_panel.visible = false
			if couplers_panel != null:
				couplers_panel.visible = false
			if tyres_panel != null:
				tyres_panel.visible = false
			if faults_panel != null:
				faults_panel.visible = false
			_ensure_dummies_panel()
			if action_id == "gear":
				_sandbox_panels.open_gear()
			elif dummies_panel != null:
				dummies_panel.visible = not dummies_panel.visible
				if dummies_panel.visible:
					_refresh_dummies_panel()
		"vehicle_panel":
			slowmo_dropdown.visible = false
			signals_dropdown.visible = false
			commands_panel.visible = false
			if couplers_panel != null:
				couplers_panel.visible = false
			vehicle_panel.visible = not vehicle_panel.visible
			if vehicle_panel.visible:
				_refresh_vehicle_panel()
		"couplers":
			slowmo_dropdown.visible = false
			signals_dropdown.visible = false
			commands_panel.visible = false
			vehicle_panel.visible = false
			if couplers_panel != null:
				couplers_panel.visible = not couplers_panel.visible
				if couplers_panel.visible:
					_rebuild_couplers_panel()
				_update_couplers_panel_and_3d_markers(0.0)
		"garage":
			_pending_spawn_at_freecam = false
			return_state = AppState.PLAYING
			pending_vehicle_idx = selected_vehicle_idx
			pending_config_idx = selected_config_idx
			garage_showing_configs = false
			_rebuild_vehicle_grid()
			_refresh_selector_highlights()
			_set_app_state(AppState.VEHICLE_SELECT)
		"lift_car", "fc_lift_car":
			_enter_move_vehicle_mode()
		"free_cam":
			_enter_freecam()
		"photo_mode":
			if not is_walking:
				_enter_photo_mode()
		"fc_teleport_car":
			var tgt: Dictionary = _get_freecam_target()
			sim_node.teleport_active_vehicle(tgt["pos"], float(tgt["yaw"]), false)
			_update_all_vehicle_visuals()
			_show_hud_toast("VEHICLE MOVED TO CROSSHAIR")
		"fc_set_spawn":
			var tgt2: Dictionary = _get_freecam_target()
			sim_node.set_vehicle_spawn_point(tgt2["pos"], float(tgt2["yaw"]))
			_show_hud_toast("SPAWN POINT SAVED  •  CAR %d" % (sim_node.get_active_vehicle_index() + 1))
		"fc_spawn_here":
			var tgt3: Dictionary = _get_freecam_target()
			_pending_spawn_at_freecam = true
			_pending_spawn_pos = tgt3["pos"]
			_pending_spawn_yaw = float(tgt3["yaw"])
			return_state = AppState.PLAYING
			pending_vehicle_idx = selected_vehicle_idx
			pending_config_idx = selected_config_idx
			garage_showing_configs = false
			_rebuild_vehicle_grid()
			_refresh_selector_highlights()
			_set_app_state(AppState.VEHICLE_SELECT)
		"fc_switch_car":
			_switch_next_vehicle()
			_show_hud_toast("ACTIVE CAR %d/%d" % [sim_node.get_active_vehicle_index() + 1, sim_node.get_vehicle_count()])
		"lights", "signals_drawer":
			signals_btn.pressed.emit()
			if using_gamepad_hud: menu_nav.focus_first(signals_dropdown)
		"traffic_panel":
			toggle_traffic_panel()
		"world_saves":
			if world_saves != null:
				world_saves.capture_preview()
				world_saves.open(true)
		"world_editor":
			if world_editor != null:
				world_editor.open()
		"instant_replay":
			if replay != null:
				replay.open()
		"fc_slowmo":
			slowmo_btn.pressed.emit()
			if using_gamepad_hud: menu_nav.focus_first(slowmo_dropdown)
		"fc_return_car":
			_exit_freecam()
		"commands":
			slowmo_dropdown.visible = false
			signals_dropdown.visible = false
			vehicle_panel.visible = false
			if couplers_panel != null:
				couplers_panel.visible = false
			commands_panel.visible = not commands_panel.visible
			if commands_panel.visible:
				_rebuild_commands_panel()
		"switch_car":
			_switch_next_vehicle()
			if commands_panel.visible:
				_rebuild_commands_panel()
			if couplers_panel != null and couplers_panel.visible:
				_rebuild_couplers_panel()
		"disassemble":
			sim_node.disassemble_vehicle()
		"explode":
			var pos := sim_node.get_vehicle_position()
			sim_node.explode_vehicle()
			_spawn_explosion_fx(pos)
		"delete_car":
			_remove_active_vehicle()
			if commands_panel.visible:
				_rebuild_commands_panel()
			if couplers_panel != null and couplers_panel.visible:
				_rebuild_couplers_panel()
		"maps":
			return_state = AppState.PLAYING
			pending_terrain_idx = selected_terrain_idx
			_refresh_selector_highlights()
			_set_app_state(AppState.MAP_SELECT)
		"tow_ties":
			_trigger_tow_or_ties()
		"node_grab":
			node_grab_mode = not node_grab_mode
			if not node_grab_mode:
				_end_node_grab()
			_show_hud_toast("NODE GRABBER: ON (Drag car to pull)" if node_grab_mode else "NODE GRABBER: OFF")
		"cruise":
			sim_node.toggle_cruise_control()
			var cc: Dictionary = sim_node.get_cruise_control_state()
			if bool(cc.get("enabled", false)):
				_show_hud_toast("CRUISE CONTROL: %d km/h" % int(round(float(cc.get("target_kmh", 30.0)))))
			else:
				_show_hud_toast("CRUISE CONTROL: OFF")
		"radio":
			toggle_radio_panel()
		"tyre_psi":
			_ensure_tyres_panel()
			slowmo_dropdown.visible = false
			signals_dropdown.visible = false
			vehicle_panel.visible = false
			commands_panel.visible = false
			if couplers_panel != null:
				couplers_panel.visible = false
			if faults_panel != null:
				faults_panel.visible = false
			tyres_panel.visible = not tyres_panel.visible
			if tyres_panel.visible:
				_refresh_tyres_panel()
		"faults":
			_ensure_faults_panel()
			slowmo_dropdown.visible = false
			signals_dropdown.visible = false
			vehicle_panel.visible = false
			commands_panel.visible = false
			if couplers_panel != null:
				couplers_panel.visible = false
			if tyres_panel != null:
				tyres_panel.visible = false
			if dummies_panel != null:
				dummies_panel.visible = false
			if faults_panel != null:
				faults_panel.visible = not faults_panel.visible
				if faults_panel.visible:
					_refresh_faults_panel()
		"pause_physics":
			_toggle_physics_freeze()
			_show_hud_toast(("ФИЗИКА НА ПАУЗЕ" if physics_frozen else "ФИЗИКА ПРОДОЛЖЕНА") if language_code == "ru" else ("PHYSICS PAUSED" if physics_frozen else "PHYSICS RESUMED"))
		"vehicle_ai":
			toggle_ai_panel()
		"survey_map":
			_toggle_minimap()
		"weather":
			toggle_weather_panel()
		"time_of_day":
			if is_mp_guest_time_locked():
				_show_hud_toast(Loc.t("Time of day is controlled by the room host", "Время суток задаёт хост комнаты"))
			else:
				set_time_of_day((time_of_day + 1) % 3)
				_show_hud_toast("TIME OF DAY: %s" % _time_of_day_text())
		"live_repair":
			if live_repair_enabled:
				_live_repair_auto_timer = 1.6
				_show_hud_toast("LIVE REPAIRING IN PLACE...")
			else:
				_show_hud_toast("Enable LIVE REPAIR in Settings -> Gameplay")

func _make_hold_pad(label_txt: String, min_sz: Vector2, font_sz: int = 13) -> PanelContainer:
	return _sandbox_panels._make_hold_pad(label_txt, min_sz, font_sz)

func _build_sandbox_overlays() -> void:
	_sandbox_panels._build_sandbox_overlays()

func _ensure_coupler_marker(idx: int) -> Dictionary:
	while _coupler_marker_pool.size() <= idx:
		var root_m := Node3D.new()
		root_m.visible = false
		couplers_viz_root.add_child(root_m)

		# Inner bright glowing core sphere (visible through body panels like BeamNG couplers!)
		var core_mi := MeshInstance3D.new()
		var core_sm := SphereMesh.new()
		core_sm.radius = 0.13
		core_sm.height = 0.26
		core_sm.radial_segments = 16
		core_sm.rings = 10
		core_mi.mesh = core_sm
		core_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var core_mat := StandardMaterial3D.new()
		core_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		core_mat.no_depth_test = true
		core_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		core_mat.render_priority = 14
		core_mi.material_override = core_mat
		root_m.add_child(core_mi)

		# Outer pulsing additive halo sphere
		var halo_mi := MeshInstance3D.new()
		var halo_sm := SphereMesh.new()
		halo_sm.radius = 0.26
		halo_sm.height = 0.52
		halo_sm.radial_segments = 16
		halo_sm.rings = 10
		halo_mi.mesh = halo_sm
		halo_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var halo_mat := StandardMaterial3D.new()
		halo_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		halo_mat.no_depth_test = true
		halo_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		halo_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		halo_mat.render_priority = 13
		halo_mi.material_override = halo_mat
		root_m.add_child(halo_mi)

		_coupler_marker_pool.append({
			"root": root_m,
			"core": core_mi,
			"core_mat": core_mat,
			"halo": halo_mi,
			"halo_mat": halo_mat,
		})
	return _coupler_marker_pool[idx]

func _ensure_coupler_link(idx: int) -> Dictionary:
	while _coupler_link_pool.size() <= idx:
		var mi := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = Vector3(0.08, 0.08, 1.0)
		mi.mesh = bm
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.no_depth_test = true
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		mat.render_priority = 12
		mat.albedo_color = Color(1.0, 0.48, 0.12, 0.86)
		mi.material_override = mat
		mi.visible = false
		couplers_viz_root.add_child(mi)
		_coupler_link_pool.append({"node": mi, "mat": mat})
	return _coupler_link_pool[idx]

func _rebuild_couplers_panel() -> void:
	_sandbox_panels._rebuild_couplers_panel()

func _apply_coupler_row_state(rec: Dictionary, info: Dictionary) -> void:
	var st: String = str(info.get("state", "open"))
	var sub_l: Label = rec["sub"]
	var btn: Button = rec["btn"]
	var ndist: float = float(info.get("nearest_dist", -1.0))
	# Strictly unified Rixof graphite + orange accent palette
	var orange_txt := Color(0.98, 0.56, 0.24)
	var bright_txt := Color(0.90, 0.93, 0.98)
	var muted_txt := Color(0.68, 0.74, 0.82)
	var accent_bg := Color(0.92, 0.40, 0.12, 0.96)
	var accent_h := Color(1.0, 0.49, 0.19, 1.0)
	var active_slate_bg := Color(0.24, 0.30, 0.39, 0.98)
	var active_slate_h := Color(0.30, 0.37, 0.47, 1.0)
	var slate_bg := Color(0.16, 0.19, 0.25, 0.95)
	var slate_h := Color(0.23, 0.28, 0.36, 1.0)
	if st == "locked":
		var tgt_name: String = str(info.get("locked_name", "Trailer"))
		sub_l.text = "LOCKED  ->  %s" % tgt_name
		sub_l.add_theme_color_override("font_color", orange_txt)
		btn.text = "UNLOCK"
		if rec["last_state"] != st:
			_style_button(btn, active_slate_bg, active_slate_h, 6, 8, 3)
	elif st == "armed":
		sub_l.text = ("ARMED  •  %.1fm to lock" % ndist) if ndist >= 0.0 else "ARMED  •  Waiting for hitch"
		sub_l.add_theme_color_override("font_color", orange_txt)
		btn.text = "DISARM"
		if rec["last_state"] != st:
			_style_button(btn, active_slate_bg, active_slate_h, 6, 8, 3)
	elif st == "ready":
		var nname: String = str(info.get("nearest_name", "Target"))
		sub_l.text = "IN RANGE (%.1fm)  •  %s" % [ndist, nname]
		sub_l.add_theme_color_override("font_color", bright_txt)
		btn.text = "LOCK"
		if rec["last_state"] != st:
			_style_button(btn, accent_bg, accent_h, 6, 8, 3)
	else:
		sub_l.text = ("UNLOCKED  •  Nearest %.1fm" % ndist) if ndist >= 0.0 else "UNLOCKED  •  Open hitch"
		sub_l.add_theme_color_override("font_color", muted_txt)
		btn.text = "ARM LOCK"
		if rec["last_state"] != st:
			_style_button(btn, slate_bg, slate_h, 6, 8, 3)
	rec["last_state"] = st

func _update_couplers_panel_and_3d_markers(delta: float) -> void:
	if couplers_viz_root == null:
		return
	_coupler_pulse_t += maxf(0.0, delta)
	if _tow_marker_flash_timer > 0.0:
		_tow_marker_flash_timer = maxf(0.0, _tow_marker_flash_timer - maxf(0.0, delta))
	var playing_clean: bool = (app_state == AppState.PLAYING) and (not photo_mode_active)
	var panel_open: bool = playing_clean and (couplers_panel != null and couplers_panel.visible)
	var show_tow_flash: bool = playing_clean and (_tow_marker_flash_timer > 0.0)
	if not panel_open and not show_tow_flash:
		for m in _coupler_marker_pool:
			(m["root"] as Node3D).visible = false
		for l in _coupler_link_pool:
			(l["node"] as MeshInstance3D).visible = false
		return

	var infos: Array = sim_node.get_coupler_infos() if panel_open else []
	var tow_info: Dictionary = sim_node.get_tow_anchor_infos() if sim_node.has_method("get_tow_anchor_infos") else {}
	var tow_anchors: Array = tow_info.get("anchors", []) if (bool(tow_info.get("has_target", false)) or bool(tow_info.get("attached", false)) or show_tow_flash) else []

	# Detect structure or state changes to keep CouplersPanel live without churning widgets
	if panel_open:
		var sig := ""
		for info in infos:
			sig += "%d:%d|" % [int(info.get("actor_idx", -1)), int(info.get("coupler_idx", -1))]
		sig += "T:%d:%d:%d:%d:%d" % [
			1 if bool(tow_info.get("has_target", false)) else 0,
			1 if bool(tow_info.get("attached", false)) else 0,
			int(tow_info.get("target_actor", -1)),
			1 if bool(tow_info.get("active_is_rear", false)) else 0,
			1 if bool(tow_info.get("target_is_rear", false)) else 0,
		]
		if sig != _coupler_last_sig:
			_coupler_last_sig = sig
			_rebuild_couplers_panel()
		else:
			for rec in coupler_row_widgets:
				var ai: int = int(rec["actor_idx"])
				var ci: int = int(rec["coupler_idx"])
				for info in infos:
					if int(info.get("actor_idx", -1)) == ai and int(info.get("coupler_idx", -1)) == ci:
						_apply_coupler_row_state(rec, info)
						break

	if infos.is_empty() and tow_anchors.is_empty():
		for m in _coupler_marker_pool:
			(m["root"] as Node3D).visible = false
		for l in _coupler_link_pool:
			(l["node"] as MeshInstance3D).visible = false
		return

	var pulse := 0.5 + 0.5 * sin(_coupler_pulse_t * 5.2)
	var m_idx := 0
	var l_idx := 0
	for info in infos:
		var pos: Vector3 = info.get("pos", Vector3.ZERO)
		var st: String = str(info.get("state", "open"))
		var is_act: bool = bool(info.get("is_active_actor", false))

		# Distinct unambiguous state colors:
		# UNLOCKED / OPEN = Bright Cyan | READY = Golden Yellow | ARMED = Vivid Orange | LOCKED = Vivid Emerald Green
		var core_col := Color(0.24, 0.80, 0.98, 0.94) if is_act else Color(0.42, 0.78, 0.94, 0.85)
		var halo_col := Color(0.16, 0.72, 0.98, 0.44) if is_act else Color(0.24, 0.68, 0.92, 0.30)
		var scale_mul := (0.94 if is_act else 0.84) + 0.14 * pulse
		if st == "locked":
			core_col = Color(0.18, 0.92, 0.46, 0.98)
			halo_col = Color(0.12, 0.84, 0.38, 0.58)
			scale_mul = 0.98 + 0.14 * pulse
		elif st == "armed":
			core_col = Color(1.0, 0.52, 0.12, 0.98)
			halo_col = Color(1.0, 0.44, 0.08, 0.62)
			scale_mul = 1.06 + 0.24 * pulse
		elif st == "ready":
			core_col = Color(1.0, 0.84, 0.18, 0.98)
			halo_col = Color(1.0, 0.76, 0.10, 0.64)
			scale_mul = 1.12 + 0.26 * pulse

		var mk := _ensure_coupler_marker(m_idx)
		m_idx += 1
		var rnode: Node3D = mk["root"]
		rnode.visible = true
		rnode.global_position = pos
		(mk["core"] as MeshInstance3D).scale = Vector3.ONE * (0.90 + 0.12 * pulse)
		(mk["halo"] as MeshInstance3D).scale = Vector3.ONE * scale_mul
		(mk["core_mat"] as StandardMaterial3D).albedo_color = core_col
		(mk["halo_mat"] as StandardMaterial3D).albedo_color = halo_col

		# Draw vivid emerald connector beam between locked pairs (once per pair)
		if st == "locked" and int(info.get("actor_idx", 0)) < int(info.get("locked_actor", -1)):
			var p2: Vector3 = info.get("locked_pos", pos)
			var dist := pos.distance_to(p2)
			var lk := _ensure_coupler_link(l_idx)
			l_idx += 1
			var lnode: MeshInstance3D = lk["node"]
			(lk["mat"] as StandardMaterial3D).albedo_color = Color(0.18, 0.92, 0.46, 0.88)
			if dist > 0.02:
				lnode.visible = true
				lnode.global_position = (pos + p2) * 0.5
				var up_ref := Vector3.UP if absf((p2 - pos).normalized().dot(Vector3.UP)) < 0.95 else Vector3.RIGHT
				lnode.look_at(p2, up_ref)
				lnode.scale = Vector3(1.0, 1.0, dist)
			else:
				lnode.visible = false

	# Draw glowing 3D tow-rope anchor markers (front/rear centered tow eyes + pair link preview)
	for ta in tow_anchors:
		var tpos: Vector3 = ta.get("pos", Vector3.ZERO)
		var tst: String = str(ta.get("state", "idle"))
		var tis_act: bool = bool(ta.get("is_active", false))
		var tcore := Color(0.24, 0.80, 0.98, 0.88) if tis_act else Color(0.42, 0.78, 0.94, 0.76)
		var thalo := Color(0.16, 0.72, 0.98, 0.36) if tis_act else Color(0.24, 0.68, 0.92, 0.24)
		var tscale := (0.78 if tis_act else 0.70) + 0.14 * pulse
		if tst == "attached":
			tcore = Color(0.18, 0.92, 0.46, 0.98)
			thalo = Color(0.12, 0.84, 0.38, 0.56)
			tscale = 0.88 + 0.16 * pulse
		elif tst == "ready":
			tcore = Color(1.0, 0.84, 0.18, 0.98)
			thalo = Color(1.0, 0.76, 0.10, 0.60)
			tscale = 0.94 + 0.20 * pulse
		var tmk := _ensure_coupler_marker(m_idx)
		m_idx += 1
		var trnode: Node3D = tmk["root"]
		trnode.visible = true
		trnode.global_position = tpos
		(tmk["core"] as MeshInstance3D).scale = Vector3.ONE * (0.76 + 0.10 * pulse)
		(tmk["halo"] as MeshInstance3D).scale = Vector3.ONE * tscale
		(tmk["core_mat"] as StandardMaterial3D).albedo_color = tcore
		(tmk["halo_mat"] as StandardMaterial3D).albedo_color = thalo

	if bool(tow_info.get("has_target", false)) and tow_info.has("pos_a") and tow_info.has("pos_b"):
		var tpa: Vector3 = tow_info["pos_a"]
		var tpb: Vector3 = tow_info["pos_b"]
		var tdist := tpa.distance_to(tpb)
		if tdist > 0.05:
			var tlk := _ensure_coupler_link(l_idx)
			l_idx += 1
			var tlnode: MeshInstance3D = tlk["node"]
			var is_t_att := bool(tow_info.get("attached", false))
			(tlk["mat"] as StandardMaterial3D).albedo_color = Color(0.18, 0.92, 0.46, 0.72) if is_t_att else Color(1.0, 0.82, 0.18, 0.55)
			tlnode.visible = true
			tlnode.global_position = (tpa + tpb) * 0.5
			var tup_ref := Vector3.UP if absf((tpb - tpa).normalized().dot(Vector3.UP)) < 0.95 else Vector3.RIGHT
			tlnode.look_at(tpb, tup_ref)
			tlnode.scale = Vector3(0.65, 0.65, tdist)

	for k in range(m_idx, _coupler_marker_pool.size()):
		(_coupler_marker_pool[k]["root"] as Node3D).visible = false
	for k in range(l_idx, _coupler_link_pool.size()):
		(_coupler_link_pool[k]["node"] as MeshInstance3D).visible = false

func _show_hud_toast(msg: String, duration: float = 2.6) -> void:
	if not show_messages_widget:
		return
	if hud_toast_panel == null or hud_toast_label == null:
		return
	if _messages_preview_active:
		_messages_preview_active = false
		hud_toast_panel.visible = false
		_hud_toast_timer = 0.0
	var tr_msg := Loc.tr_text(msg)
	# Stack previous live status notification below in top-center feed (never overlaps left HUD widgets!)
	if hud_toast_panel.visible and _hud_toast_timer > 0.25 and hud_toast_label.text != tr_msg and _status_feed_box != null:
		var ep := PanelContainer.new()
		ep.mouse_filter = Control.MOUSE_FILTER_IGNORE
		ep.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		RixofUI.style_panel(ep, RixofUI.graphite(0.82), 12, 14, 6)
		var el := Label.new()
		el.text = hud_toast_label.text
		el.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		el.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		el.custom_minimum_size = Vector2(200.0, 0.0)
		el.add_theme_font_size_override("font_size", 12)
		el.add_theme_color_override("font_color", Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.86))
		el.mouse_filter = Control.MOUSE_FILTER_IGNORE
		ep.add_child(el)
		_status_feed_box.add_child(ep)
		_status_feed_box.move_child(ep, mini(1, _status_feed_box.get_child_count() - 1))
		_status_feed_extras.push_front({"panel": ep, "timer": minf(_hud_toast_timer, 3.0)})
		while _status_feed_extras.size() > 3:
			var old_e: Dictionary = _status_feed_extras.pop_back()
			var old_p: Control = old_e.get("panel", null)
			if is_instance_valid(old_p):
				old_p.queue_free()
	hud_toast_label.text = tr_msg
	hud_toast_panel.visible = true
	_hud_toast_timer = duration

func _enter_freecam() -> void:
	var start_pos: Vector3 = camera.global_position
	var start_fwd: Vector3 = -camera.global_transform.basis.z
	if is_walking:
		is_walking = false
		walk_sprint = false
		_walk_jump_queued = false
		if walk_joystick != null:
			walk_joystick.release()
		if walk_overlay != null:
			walk_overlay.visible = false
		for it in radial_menu.driving_items:
			if str(it.get("id", "")) == "walk_mode":
				it["label"] = "WALK / EXIT"
		if mp_client != null and mp_client.in_room:
			mp_client.send_walk_state(false, walk_pos, walk_yaw, Vector3.ZERO, true, true)
	if move_vehicle_mode:
		_exit_move_vehicle_mode(false)
	close_configurator()
	_toggle_radial_menu(false)
	for panel_to_hide in [vehicle_panel, commands_panel, couplers_panel, dummies_panel, slowmo_dropdown, signals_dropdown, _gas_prompt_panel]:
		if panel_to_hide != null and is_instance_valid(panel_to_hide):
			panel_to_hide.visible = false
	for hb in _walk_handle_buttons:
		if is_instance_valid(hb):
			hb.visible = false
	_clear_all_touch_inputs()
	freecam_pos = start_pos
	freecam_yaw = atan2(-start_fwd.x, -start_fwd.z)
	freecam_pitch = clampf(asin(clampf(start_fwd.y, -0.99, 0.99)), -1.45, 1.45)
	camera_mode = View.FREE
	# Stop throttle/steer while flying Free Cam
	sim_node.set_throttle(0.0)
	sim_node.set_brake(0.0)
	sim_node.set_steering(0.0)
	if sim_node.has_method("set_bike_wheelie"):
		sim_node.set_bike_wheelie(0.0)
	_update_touch_controls_visibility()
	_refresh_settings_labels()
	_show_hud_toast("FREE CAM  •  Radial Menu: Move / Spawn / Set Spawn")

func _exit_freecam() -> void:
	_clear_all_touch_inputs()
	camera_mode = View.ORBIT
	cam_orbit_yaw = 0.0
	cam_orbit_pitch = 0.22
	_update_touch_controls_visibility()
	_update_gas_station_proximity()
	_refresh_settings_labels()

func _get_freecam_target() -> Dictionary:
	var fwd: Vector3 = -camera.global_transform.basis.z
	if fwd.length_squared() < 1e-4:
		fwd = Vector3(-1, 0, 0)
	fwd = fwd.normalized()
	var target_yaw: float = atan2(fwd.z, -fwd.x)
	var origin: Vector3 = camera.global_position
	var prev_d: float = 4.0
	for step_i in range(1, 30):
		var d: float = 4.0 + float(step_i) * 2.5
		var pt: Vector3 = origin + fwd * d
		var surf_y: float = float(sim_node.get_surface_height_at(pt.x, pt.z, pt.y + 0.35))
		if pt.y <= surf_y + 0.15:
			# Refine exact intersection with 5 binary-search steps
			var lo: float = prev_d
			var hi: float = d
			for _b in range(5):
				var mid: float = (lo + hi) * 0.5
				var mp: Vector3 = origin + fwd * mid
				var my: float = float(sim_node.get_surface_height_at(mp.x, mp.z, mp.y + 0.35))
				if mp.y <= my + 0.15:
					hi = mid
				else:
					lo = mid
			var hit: Vector3 = origin + fwd * hi
			var hit_y: float = float(sim_node.get_surface_height_at(hit.x, hit.z, hit.y + 0.35))
			return {"pos": Vector3(hit.x, hit_y, hit.z), "yaw": target_yaw}
		prev_d = d
	# Fallback when looking horizontally/skyward: 12m ahead snapped onto ground
	var fb: Vector3 = origin + fwd * 12.0
	var fb_y: float = float(sim_node.get_surface_height_at(fb.x, fb.z, origin.y + 0.5))
	return {"pos": Vector3(fb.x, fb_y, fb.z), "yaw": target_yaw}

func _enter_move_vehicle_mode() -> void:
	if camera_mode == View.FREE:
		camera_mode = View.ORBIT
		cam_orbit_yaw = 0.35
		cam_orbit_pitch = 0.26
	_clear_all_touch_inputs()
	_move_car_saved_pos = sim_node.get_vehicle_position()
	var d: Vector3 = sim_node.get_vehicle_direction()
	_move_car_saved_yaw = atan2(d.z, -d.x)
	move_vehicle_mode = true
	sim_node.set_paused(true)
	# Lift gently 25cm off ground on entry so tires clear surface cleanly
	sim_node.move_active_vehicle(Vector3(0.0, 0.25, 0.0), 0.0, false)
	_update_all_vehicle_visuals()
	_refresh_settings_labels()
	_show_hud_toast("LIFT / PLACE MODE  •  Drag screen to orbit camera")

func _exit_move_vehicle_mode(cancel: bool = false) -> void:
	if not move_vehicle_mode:
		return
	_clear_all_touch_inputs()
	if cancel:
		sim_node.teleport_active_vehicle(_move_car_saved_pos, _move_car_saved_yaw, false)
		_update_all_vehicle_visuals()
	move_vehicle_mode = false
	if app_state == AppState.PLAYING:
		sim_node.set_paused(physics_frozen)
	_refresh_settings_labels()
	_show_hud_toast("PLACEMENT CANCELLED" if cancel else "VEHICLE DROPPED")

func _step_freecam(delta: float) -> void:
	var spd: float = float(FREECAM_SPEEDS[clampi(freecam_speed_idx, 0, FREECAM_SPEEDS.size() - 1)])
	if Input.is_key_pressed(KEY_SHIFT):
		spd *= 2.4
	var move_fwd: float = 0.0
	var move_right: float = 0.0
	var move_up: float = 0.0
	var pad := _get_gamepad_device_id()
	if pad >= 0 and not radial_menu.visible:
		move_fwd -= _apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_LEFT_Y), gamepad_deadzone, 1.2)
		move_right += _apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_LEFT_X), gamepad_deadzone, 1.2)
		move_up += Input.get_joy_axis(pad, JOY_AXIS_TRIGGER_RIGHT) - Input.get_joy_axis(pad, JOY_AXIS_TRIGGER_LEFT)
		_apply_camera_drag(Vector2(_apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_RIGHT_X), gamepad_deadzone, 1.2) * 360, _apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_RIGHT_Y), gamepad_deadzone, 1.2) * 280) * delta)
	if fc_joystick != null:
		move_fwd += fc_joystick.stick_vec.y
		move_right += fc_joystick.stick_vec.x
	for role in active_touches.values():
		if role == "fc_up": move_up += 1.0
		elif role == "fc_down": move_up -= 1.0
	if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP): move_fwd += 1.0
	if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN): move_fwd -= 1.0
	if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT): move_right += 1.0
	if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT): move_right -= 1.0
	if Input.is_key_pressed(KEY_E) or Input.is_key_pressed(KEY_SPACE): move_up += 1.0
	if Input.is_key_pressed(KEY_Q) or Input.is_key_pressed(KEY_C): move_up -= 1.0

	var basis := Basis.from_euler(Vector3(freecam_pitch, freecam_yaw, 0.0), EULER_ORDER_YXZ)
	var fwd := -basis.z
	var right := basis.x
	freecam_pos += (fwd * move_fwd + right * move_right + Vector3.UP * move_up) * (spd * delta)
	var ground_y: float = float(sim_node.get_terrain_height_at(freecam_pos.x, freecam_pos.z))
	if freecam_pos.y < ground_y + 0.35:
		freecam_pos.y = ground_y + 0.35

	_highlight_pad(fc_btn_up, move_up > 0.1, Color(0.24, 0.30, 0.40, 0.94))
	_highlight_pad(fc_btn_down, move_up < -0.1, Color(0.24, 0.30, 0.40, 0.94))

func _step_move_vehicle(delta: float) -> void:
	var spd: float = 2.2 if _move_car_fine_mode else 9.0
	var rot_spd: float = 0.65 if _move_car_fine_mode else 1.65
	var move_fwd: float = 0.0
	var move_right: float = 0.0
	var move_up: float = 0.0
	var rot_yaw: float = 0.0
	var pad := _get_gamepad_device_id()
	if pad >= 0 and not radial_menu.visible:
		move_fwd -= _apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_LEFT_Y), gamepad_deadzone, 1.2)
		move_right += _apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_LEFT_X), gamepad_deadzone, 1.2)
		move_up += Input.get_joy_axis(pad, JOY_AXIS_TRIGGER_RIGHT) - Input.get_joy_axis(pad, JOY_AXIS_TRIGGER_LEFT)
		rot_yaw -= _apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_RIGHT_X), gamepad_deadzone, 1.2)
	if mv_joystick != null:
		move_fwd += mv_joystick.stick_vec.y
		move_right += mv_joystick.stick_vec.x
	for role in active_touches.values():
		if role == "mv_up": move_up += 1.0
		elif role == "mv_down": move_up -= 1.0
		elif role == "mv_rot_l": rot_yaw += 1.0
		elif role == "mv_rot_r": rot_yaw -= 1.0
	if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP): move_fwd += 1.0
	if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN): move_fwd -= 1.0
	if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT): move_right += 1.0
	if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT): move_right -= 1.0
	if Input.is_key_pressed(KEY_R): move_up += 1.0
	if Input.is_key_pressed(KEY_F): move_up -= 1.0
	if Input.is_key_pressed(KEY_Q): rot_yaw += 1.0
	if Input.is_key_pressed(KEY_E): rot_yaw -= 1.0

	var cam_fwd := -camera.global_transform.basis.z
	cam_fwd.y = 0.0
	if cam_fwd.length_squared() < 1e-4:
		cam_fwd = Vector3(-1, 0, 0)
	else:
		cam_fwd = cam_fwd.normalized()
	var cam_right := cam_fwd.cross(Vector3.UP).normalized()
	var dpos: Vector3 = (cam_fwd * move_fwd + cam_right * move_right + Vector3.UP * move_up * 0.75) * (spd * delta)
	var dyaw: float = rot_yaw * rot_spd * delta
	if dpos.length_squared() > 1e-10 or absf(dyaw) > 1e-6:
		sim_node.move_active_vehicle(dpos, dyaw, false)
		_update_all_vehicle_visuals()

	_highlight_pad(mv_btn_up, move_up > 0.1, Color(0.24, 0.30, 0.40, 0.94))
	_highlight_pad(mv_btn_down, move_up < -0.1, Color(0.24, 0.30, 0.40, 0.94))
	_highlight_pad(mv_btn_rot_l, rot_yaw > 0.1, Color(0.24, 0.30, 0.40, 0.94))
	_highlight_pad(mv_btn_rot_r, rot_yaw < -0.1, Color(0.24, 0.30, 0.40, 0.94))

func _connect_ui_signals() -> void:
	_ui_setup._connect_ui_signals()

func _load_preset_defaults_only(preset_idx: int) -> void:
	_gfx_settings._load_preset_defaults_only(preset_idx)

func _apply_graphics_preset(preset_idx: int) -> void:
	_gfx_settings._apply_graphics_preset(preset_idx)

func _sync_gfx_preset_state() -> void:
	_gfx_settings._sync_gfx_preset_state()

func _apply_env_quality() -> void:
	_gfx_settings._apply_env_quality()

func _reset_dynamic_resolution() -> void:
	_set_gpu_relief(false)
	_gfx_settings._reset_dynamic_resolution()


func _apply_smoke_quality() -> void:
	tire_effects.set_smoke_quality(maxi(0, tire_smoke_quality - 1) if _gpu_relief else tire_smoke_quality)


# A temporary visual budget for the 30 FPS profile. Never write these overrides
# to user preferences or change the physics mode under the player.
func _set_gpu_relief(enabled: bool) -> void:
	_gpu_pressure = 0.0
	if _gpu_relief == enabled:
		return
	_gpu_relief = enabled
	_gfx_settings.apply_sun_shadows()
	if tire_effects != null:
		_apply_smoke_quality()


func _sample_effects_budget(delta: float, gpu_ms: float, budget: float, at_floor: bool) -> void:
	if dynamic_target_fps != 30:
		if _gpu_relief:
			_set_gpu_relief(false)
		return
	if not _gpu_relief and at_floor and gpu_ms > budget * 1.07:
		_gpu_pressure = maxf(0.0, _gpu_pressure) + delta
		if _gpu_pressure >= 1.5:
			_set_gpu_relief(true)
	elif _gpu_relief and gpu_ms < budget * 0.72:
		_gpu_pressure = minf(0.0, _gpu_pressure) - delta
		if _gpu_pressure <= -4.5:
			_set_gpu_relief(false)
	else:
		_gpu_pressure = move_toward(_gpu_pressure, 0.0, delta)

# Only react to sustained GPU pressure. Resizing the render targets is expensive,
# so require longer headroom for recovery and allow for the next step's pixel cost.
func _sample_dynamic_resolution(delta: float, gpu_ms: float) -> void:
	if dynamic_target_fps == 0 or not is_finite(gpu_ms) or gpu_ms <= 0.0:
		_scale_pressure = 0.0
		_gpu_pressure = 0.0
		return
	var vp := get_viewport()
	var ceiling: float = RENDER_SCALE_VALUES[render_scale_idx]
	var floor_scale := maxf(0.40, ceiling - 0.20)
	var current := vp.scaling_3d_scale
	var target := mini(dynamic_target_fps, frame_limit) if frame_limit > 0 else dynamic_target_fps
	var budget := 1000.0 / target
	var step_time := minf(delta, 0.10)
	_sample_effects_budget(step_time, gpu_ms, budget, current <= floor_scale + 0.001)
	if gpu_ms > budget * 1.07 and current > floor_scale + 0.001:
		_scale_pressure = maxf(0.0, _scale_pressure) + step_time
	elif current < ceiling - 0.001 and gpu_ms * (current + 0.05) ** 2 < budget * 0.90 * current * current:
		_scale_pressure = minf(0.0, _scale_pressure) - step_time
	else:
		_scale_pressure = move_toward(_scale_pressure, 0.0, step_time)
	if _scale_pressure >= 1.25 or _scale_pressure <= -3.50:
		var next := current - 0.05 if _scale_pressure > 0.0 else current + 0.05
		vp.scaling_3d_scale = clampf(next, floor_scale, ceiling)
		_scale_pressure = 0.0

func _update_render_timing(delta: float) -> void:
	var playing := app_state == AppState.PLAYING and not photo_mode_active
	var adaptive := playing and dynamic_target_fps > 0
	var measure := adaptive or (playing and (profiler_overlay_enabled or developer_mode))
	if measure != _prof_measure_enabled:
		RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), measure)
		_prof_measure_enabled = measure
	if adaptive:
		_sample_dynamic_resolution(delta, RenderingServer.viewport_get_measured_render_time_gpu(get_viewport().get_viewport_rid()))

func _apply_graphics_settings() -> void:
	_gfx_settings._apply_graphics_settings()

func _build_analog_pedals_ui_and_toggle() -> void:
	_settings_ui._build_analog_pedals_ui_and_toggle()

func _apply_analog_pedals_mode() -> void:
	if btn_gas != null:
		var gv := btn_gas.get_node_or_null("VBox")
		if gv != null:
			gv.visible = not analog_pedals
	if btn_brake != null:
		var bv := btn_brake.get_node_or_null("VBox")
		if bv != null:
			bv.visible = not analog_pedals
	if analog_gas_pedal != null:
		analog_gas_pedal.visible = analog_pedals
	if analog_brake_pedal != null:
		analog_brake_pedal.visible = analog_pedals
	if analog_clutch_pedal != null and analog_clutch_pedal.has_method("set_analog_enabled"):
		analog_clutch_pedal.set_analog_enabled(analog_clutch)

func set_language(code: String) -> void:
	language_code = "ru" if code.to_lower().begins_with("ru") else "en"
	_save_persistent_settings()
	apply_language_live()

func apply_language_live() -> void:
	Loc.set_lang(language_code)
	world_saves.refresh_labels()
	replay.refresh()
	_refresh_settings_labels()
	if not TERRAIN_CATALOG.is_empty() or not VEHICLE_CATALOG.is_empty():
		_build_selector_cards()
	if has_method("_refresh_vehicle_panel"):
		_refresh_vehicle_panel()
	if has_method("_refresh_signals_ui"):
		_refresh_signals_ui()
	if slowmo_label != null:
		slowmo_label.text = Loc.tr_text("TIME SCALE  |  %.2fx" % time_scale)
	Loc.apply_tree(self)
	if radial_menu != null:
		radial_menu.queue_redraw()
	if mod_hub_ui != null and mod_hub_ui.has_method("refresh_localization"):
		mod_hub_ui.refresh_localization()
	if mp_ui != null and mp_ui.has_method("refresh_localization"):
		mp_ui.refresh_localization()
	if about_ui != null:
		about_ui.refresh_localization()
	if configurator_ui != null:
		Loc.apply_tree(configurator_ui)
	if world_editor != null:
		world_editor.refresh_theme()

func _refresh_settings_labels() -> void:
	_settings_ui._refresh_settings_labels()

func _on_startup_notices_finished() -> void:
	if DisplayServer.get_name() == "headless":
		return
	if OS.get_environment("RIXOF_TEST_PROFILE") == "1" or OS.has_environment("D"):
		return
	if boot_splash != null and boot_splash.has_method("was_skipped_programmatically") and bool(boot_splash.was_skipped_programmatically()):
		return
	if hardware_notice != null and hardware_notice.has_method("was_skipped_programmatically") and bool(hardware_notice.was_skipped_programmatically()):
		return
	if not ui_theme_chosen and app_state == AppState.MENU:
		open_theme_picker(true)

func open_theme_picker(first_launch: bool = false) -> void:
	if theme_picker == null:
		theme_picker = THEME_PICKER_SCRIPT.new()
		ui_layer.add_child(theme_picker)
		theme_picker.theme_previewed.connect(func(tid: String): apply_ui_theme(tid, false))
		theme_picker.theme_confirmed.connect(func(tid: String):
			ui_theme_chosen = true
			apply_ui_theme(tid, true)
		)
	theme_picker.open(ui_theme_id, first_launch)

func apply_ui_theme(theme_id: String, save: bool = true) -> void:
	RixofUI.apply_theme(theme_id)
	ui_theme_id = RixofUI.current_theme_id
	var ui_theme := RixofUI.get_theme()
	for child in ui_layer.get_children():
		if child is Control and child.name != "BootSplashOverlay":
			(child as Control).theme = ui_theme
	_apply_safe_area_margins()
	_style_panel(gp_guide_card, RixofUI.COL_ASPHALT, Color.TRANSPARENT, 14, 14, 12, 0)
	map_selector_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.96), 22, 24, 24, 20, 20))
	if btn_map_load != null:
		RixofUI.style_accent_button(btn_map_load, 14, 24, 12)
	if btn_map_back != null:
		RixofUI.style_button(btn_map_back, RixofUI.COL_ASPHALT, RixofUI.COL_ASPHALT_HOVER, 12, 18, 10, false)
	if season_picker != null:
		season_picker.refresh()
	if mode_picker != null:
		mode_picker.refresh()
	_style_panel(vehicle_selector_panel, RixofUI.graphite(0.95), Color.TRANSPARENT, 20, 24, 20, 0)
	_style_panel(specs_panel, RixofUI.COL_ASPHALT, Color.TRANSPARENT, 14, 16, 12, 0)
	if _settings_ui != null:
		_settings_ui.refresh_theme()
	else:
		_style_panel(settings_panel, RixofUI.graphite(0.96), Color.TRANSPARENT, 20, 0, 0, 0)
	RixofUI.style_panel(pause_panel, RixofUI.COL_GRAPHITE, 20, 24, 22)
	RixofUI.style_accent_button(pause_panel.get_node("VBox/BtnResume"), 14)
	status_pill.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.90), 16, 12, 14, 6, 6))
	for drawer in [slowmo_dropdown, signals_dropdown, vehicle_panel, commands_panel]:
		if drawer != null:
			drawer.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.95), 18, 16, 16, 14, 14))
	var play_btn_main := get_node_or_null("UILayer/MainMenuPanel/VBox/BtnPlay") as Button
	if play_btn_main != null:
		RixofUI.style_accent_button(play_btn_main, 14, 20, 12)
		RixofUI.attach_chevron(play_btn_main, RixofUI.COL_TEXT_DARK, true)
	for b in [btn_menu_garage, btn_menu_mods, btn_menu_multiplayer, btn_menu_about, get_node_or_null("UILayer/MainMenuPanel/VBox/BtnSettings")]:
		if b != null:
			RixofUI.style_sidebar_item(b, false)
	if world_saves != null and world_saves.menu_button != null:
		RixofUI.style_sidebar_item(world_saves.menu_button, false)
	if character_editor.menu_button != null:
		RixofUI.style_sidebar_item(character_editor.menu_button, false)
	var exit_btn := get_node_or_null("UILayer/MainMenuPanel/VBox/BtnExit") as Button
	if exit_btn != null:
		RixofUI.style_sidebar_item(exit_btn, true)
	if _menu_context_car_lbl != null:
		_menu_context_car_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	if _menu_context_cfg_lbl != null:
		_menu_context_cfg_lbl.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
	if _menu_context_map_lbl != null:
		_menu_context_map_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	_style_topbar_btn(radial_btn, false, true)
	for b in [cam_btn, switch_car_btn, slowmo_btn, signals_btn, reset_btn, pause_btn, menu_btn]:
		if b != null:
			_style_topbar_btn(b, false, false)
	if radial_menu != null:
		radial_menu.queue_redraw()
	if gauge_cluster != null:
		gauge_cluster.queue_redraw()
	if damage_diagram != null:
		damage_diagram.queue_redraw()
	if dummy_injury_panel != null:
		dummy_injury_panel.refresh_theme()
	for wctrl in [brake_temp_widget, tire_temp_widget, g_meter_widget, perf_timer_widget, drivetrain_widget]:
		if wctrl != null:
			wctrl.queue_redraw()
	if mod_hub_ui != null:
		mod_hub_ui.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.96), 20, 20, 20, 16, 16))
		if mod_hub_ui.has_method("refresh_theme"):
			mod_hub_ui.refresh_theme()
	if configurator_ui != null:
		configurator_ui.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.96), 20, 16, 16, 16, 16))
		if configurator_ui.has_method("refresh_theme"):
			configurator_ui.refresh_theme()
	if mp_ui != null and _mods_mp != null:
		_mods_mp._enforce_mp_neutral_borders(mp_ui)
	if survey_map != null:
		survey_map.queue_redraw()
	if world_editor != null:
		world_editor.refresh_theme()
	for pad_ctrl in [left_pad, right_pad, btn_steer_left, btn_steer_right, btn_gas, btn_brake, btn_handbrake, btn_wheelie, btn_reverse, btn_clutch]:
		if pad_ctrl is PanelContainer:
			_style_pad(pad_ctrl as PanelContainer, 18)
	# Re-tint all BetaBadge pills cleanly across UILayer (respecting active accent buttons!)
	for node in ui_layer.find_children("BetaBadge", "PanelContainer", true, false):
		var bp := node as PanelContainer
		var on_acc := bp.get_parent() != null and bool(bp.get_parent().get_meta("_pill_active", false))
		RixofUI.style_beta_badge(bp, on_acc)
	_last_blinker_ui_state = -1
	_refresh_signals_ui()
	_update_status_pill_display()
	_select_settings_tab(active_settings_tab)
	_refresh_selector_highlights()
	_refresh_settings_labels()
	if save:
		_save_persistent_settings()

func _refresh_menu_context() -> void:
	if _menu_context_car_lbl == null:
		return
	var car_name := "Kurogane S86"
	var cfg_name := ""
	if selected_vehicle_idx >= 0 and selected_vehicle_idx < VEHICLE_CATALOG.size():
		var v: Dictionary = VEHICLE_CATALOG[selected_vehicle_idx]
		car_name = str(v.get("label", v.get("name", car_name)))
		var cfgs: Array = v.get("configs", [])
		if selected_config_idx >= 0 and selected_config_idx < cfgs.size():
			var c: Dictionary = cfgs[selected_config_idx]
			cfg_name = str(c.get("label", c.get("name", ""))).strip_edges()
			if cfg_name.begins_with(car_name):
				cfg_name = cfg_name.substr(car_name.length()).strip_edges()
				while cfg_name.begins_with("-") or cfg_name.begins_with("—") or cfg_name.begins_with("/"):
					cfg_name = cfg_name.substr(1).strip_edges()
	_menu_context_car_lbl.text = car_name
	if _menu_context_cfg_lbl != null:
		_menu_context_cfg_lbl.text = cfg_name
		_menu_context_cfg_lbl.visible = not cfg_name.is_empty()
	if _menu_context_map_lbl != null:
		var map_name := "Rixof Proving Grounds"
		if selected_terrain_idx >= 0 and selected_terrain_idx < TERRAIN_CATALOG.size():
			var t: Dictionary = TERRAIN_CATALOG[selected_terrain_idx]
			if Loc.is_ru() and not str(t.get("name_ru", "")).is_empty():
				map_name = str(t.get("name_ru"))
			else:
				map_name = Loc.tr_text(str(t.get("name", map_name)))
		var season_txt := Loc.t("Winter", "Зима") if winter_mode else Loc.t("Summer", "Лето")
		_menu_context_map_lbl.text = "%s  /  %s" % [map_name, season_txt]


func _set_app_state(new_state: AppState) -> void:
	if app_state == AppState.PLAYING and new_state == AppState.PAUSED:
		world_saves.capture_preview()
	_clear_all_touch_inputs()
	if new_state != AppState.PLAYING and clean_hud:
		_set_clean_hud(false)
	if replay.active:
		replay.close()
	if world_editor != null and world_editor.active and new_state != AppState.PLAYING:
		world_editor.close()
	app_state = new_state
	if dynamic_target_fps > 0 and app_state != AppState.PLAYING:
		_reset_dynamic_resolution()
	_ui_scroll_target = null
	_ui_scroll_touch_id = -999
	_ui_scroll_accum = 0.0
	radial_menu.visible = false
	slowmo_dropdown.visible = false
	signals_dropdown.visible = false
	if app_state != AppState.PLAYING:
		commands_panel.visible = false
		vehicle_panel.visible = false
		if couplers_panel != null:
			couplers_panel.visible = false
		if tyres_panel != null:
			tyres_panel.visible = false
		if faults_panel != null:
			faults_panel.visible = false
		if _gas_prompt_panel != null:
			_gas_prompt_panel.visible = false
		_update_couplers_panel_and_3d_markers(0.0)
	menu_nav.clear()
	get_viewport().gui_release_focus()
	main_menu_panel.visible = (app_state == AppState.MENU)
	if app_state == AppState.MENU:
		_refresh_menu_context()
	var opening_maps := (app_state == AppState.MAP_SELECT) and not map_selector_panel.visible
	map_selector_panel.visible = (app_state == AppState.MAP_SELECT)
	if opening_maps:
		map_showing_spawns = false
		if _garage_ui != null:
			_garage_ui._rebuild_map_grid()
			_garage_ui._refresh_selector_highlights()
	if opening_maps and season_picker != null:
		season_picker.sync_from_game()
	if opening_maps and mode_picker != null:
		mode_picker.missions = missions_mode
		mode_picker.refresh()
	vehicle_selector_panel.visible = (app_state == AppState.VEHICLE_SELECT)
	if mods_panel != null:
		var opening_mods := (app_state == AppState.MODS) and not mods_panel.visible
		mods_panel.visible = (app_state == AppState.MODS)
		if opening_mods and mod_hub_ui != null:
			mod_hub_ui.on_opened()
	if mp_ui != null:
		var opening_mp: bool = (app_state == AppState.MULTIPLAYER) and not mp_ui.visible
		mp_ui.visible = (app_state == AppState.MULTIPLAYER)
		if opening_mp:
			mp_ui.set_terrains(TERRAIN_CATALOG)
			mp_ui.on_opened()
			if mp_client != null:
				mp_client.start_lan_discovery()
		elif app_state != AppState.MULTIPLAYER and mp_client != null:
			mp_client.stop_lan_discovery()
	if about_ui != null:
		var opening_about := (app_state == AppState.ABOUT) and not about_ui.visible
		about_ui.visible = (app_state == AppState.ABOUT)
		if opening_about:
			about_ui.on_opened()
	settings_panel.visible = (app_state == AppState.SETTINGS)
	if app_state == AppState.SETTINGS and settings_panel != null and _settings_ui != null:
		_settings_ui.refresh_theme()
	world_saves.refresh_labels()
	pause_panel.visible = (app_state == AppState.PAUSED)
	hud_root.visible = (app_state == AppState.PLAYING)
	var is_paused := (app_state != AppState.PLAYING) or move_vehicle_mode or physics_frozen
	sim_node.set_paused(is_paused)
	vehicle_audio.set_paused(is_paused)
	if mp_client != null and mp_client.in_room:
		mp_client.set_local_paused(app_state != AppState.PLAYING)
	replay.state_changed()
	_refresh_settings_labels()
	_update_node_grab_hud_pill()
	if using_gamepad_hud:
		_focus_menu_entry.call_deferred()
	if app_state == AppState.PLAYING and _mech_autoopen_pending:
		_maybe_auto_open_mechanism_panel.call_deferred()

func _focus_menu_entry() -> void:
	var scope := _menu_scope()
	if not scope: return
	var grid: GridContainer = vehicle_grid if scope == vehicle_selector_panel else map_grid if scope == map_selector_panel else null
	if grid and grid.get_child_count():
		menu_nav.focus_first(grid)
	else:
		menu_nav.focus_first(scope)

func _hit_pad(pos: Vector2) -> String:
	if is_walking:
		if walk_joystick != null and walk_joystick.visible and walk_joystick.get_global_rect().has_point(pos): return "walk_stick"
		if walk_btn_jump != null and walk_btn_jump.visible and walk_btn_jump.get_global_rect().has_point(pos): return "walk_jump"
		return "orbit"
	if move_vehicle_mode:
		if mv_joystick != null and mv_joystick.get_global_rect().has_point(pos): return "mv_stick"
		if mv_btn_up != null and mv_btn_up.get_global_rect().has_point(pos): return "mv_up"
		if mv_btn_down != null and mv_btn_down.get_global_rect().has_point(pos): return "mv_down"
		if mv_btn_rot_l != null and mv_btn_rot_l.get_global_rect().has_point(pos): return "mv_rot_l"
		if mv_btn_rot_r != null and mv_btn_rot_r.get_global_rect().has_point(pos): return "mv_rot_r"
		return "orbit"
	if camera_mode == View.FREE:
		if fc_joystick != null and fc_joystick.get_global_rect().has_point(pos): return "fc_stick"
		if fc_btn_up != null and fc_btn_up.get_global_rect().has_point(pos): return "fc_up"
		if fc_btn_down != null and fc_btn_down.get_global_rect().has_point(pos): return "fc_down"
		return "orbit"
	if left_pad.visible:
		if steering_mode == 1 and touch_steering_wheel != null and touch_steering_wheel.visible and touch_steering_wheel.get_global_rect().has_point(pos):
			return "wheel"
		if btn_steer_left.visible and btn_steer_left.get_global_rect().has_point(pos): return "left"
		if btn_steer_right.visible and btn_steer_right.get_global_rect().has_point(pos): return "right"
	if btn_handbrake.visible and btn_handbrake.get_global_rect().has_point(pos): return "handbrake"
	if btn_wheelie != null and btn_wheelie.visible and btn_wheelie.get_global_rect().has_point(pos): return "wheelie"
	if btn_clutch.visible and btn_clutch.get_global_rect().has_point(pos): return "clutch"
	if right_pad.visible:
		if btn_gas.get_global_rect().has_point(pos): return "gas"
		if btn_brake.get_global_rect().has_point(pos): return "brake"
	if btn_reverse.visible and btn_reverse.get_global_rect().has_point(pos): return "reverse"
	return "orbit"

func _point_in_top_pills(pos: Vector2) -> bool:
	if configurator_ui != null and configurator_ui.visible and configurator_ui.get_global_rect().has_point(pos):
		return true
	if is_walking and walk_overlay != null and walk_overlay.visible:
		if walk_btn_enter != null and walk_btn_enter.visible and walk_btn_enter.get_global_rect().has_point(pos): return true
		if walk_btn_sprint != null and walk_btn_sprint.visible and walk_btn_sprint.get_global_rect().has_point(pos): return true
		if walk_btn_view != null and walk_btn_view.is_visible_in_tree() and walk_btn_view.get_global_rect().has_point(pos): return true
		for hb in _walk_handle_buttons:
			if is_instance_valid(hb) and hb.visible and hb.get_global_rect().has_point(pos):
				return true
	if slowmo_dropdown.visible and slowmo_dropdown.get_global_rect().has_point(pos):
		return true
	if cameras.covers(pos):
		return true
	if signals_dropdown.visible and signals_dropdown.get_global_rect().has_point(pos):
		return true
	if vehicle_panel.visible and vehicle_panel.get_global_rect().has_point(pos):
		return true
	if commands_panel.visible and commands_panel.get_global_rect().has_point(pos):
		return true
	if couplers_panel != null and couplers_panel.visible and couplers_panel.get_global_rect().has_point(pos):
		return true
	if tyres_panel != null and tyres_panel.visible and tyres_panel.get_global_rect().has_point(pos):
		return true
	if faults_panel != null and faults_panel.visible and faults_panel.get_global_rect().has_point(pos):
		return true
	if dummies_panel != null and dummies_panel.visible and dummies_panel.get_global_rect().has_point(pos):
		return true
	if skin_picker != null and skin_picker.visible and skin_picker.get_global_rect().has_point(pos):
		return true
	if ai_panel != null and ai_panel.visible and ai_panel.get_global_rect().has_point(pos):
		return true
	if weather_panel != null and weather_panel.visible and weather_panel.get_global_rect().has_point(pos):
		return true
	if _gas_prompt_panel != null and _gas_prompt_panel.visible and _gas_prompt_panel.get_global_rect().has_point(pos):
		return true
	if map_places.covers(pos):
		return true
	if move_vehicle_mode and mv_action_bar != null and mv_action_bar.get_global_rect().has_point(pos):
		return true
	if photo_mode_active and photo_overlay != null and photo_overlay.visible:
		var bar := photo_overlay.get_node_or_null("PhotoBar") as Control
		if bar != null and bar.get_global_rect().has_point(pos):
			return true
	if camera_mode == View.FREE and freecam_overlay != null and freecam_overlay.visible:
		if fc_btn_speed != null and fc_btn_speed.get_global_rect().has_point(pos): return true
		if fc_btn_photo != null and fc_btn_photo.get_global_rect().has_point(pos): return true
		if fc_btn_tp_car != null and fc_btn_tp_car.get_global_rect().has_point(pos): return true
		if fc_btn_return != null and fc_btn_return.get_global_rect().has_point(pos): return true
	if mp_ui != null and mp_ui.is_point_inside_ingame_ui(pos):
		return true
	if dummy_injury_panel != null and dummy_injury_panel.visible and dummy_injury_panel.get_global_rect().has_point(pos):
		return true
	if dummy_injury_panel != null and dummy_injury_panel.is_report_open() and dummy_injury_panel._report_panel.get_global_rect().has_point(pos):
		return true
	if g_meter_widget != null and g_meter_widget.visible and g_meter_widget.get_global_rect().has_point(pos):
		return true
	if perf_timer_widget != null and perf_timer_widget.visible and perf_timer_widget.get_global_rect().has_point(pos):
		return true
	return (status_pill.visible and status_pill.get_global_rect().has_point(pos)) or (action_pill.visible and action_pill.get_global_rect().has_point(pos))

func _ensure_dummy_injury_panel() -> void:
	if dummy_injury_panel != null and is_instance_valid(dummy_injury_panel):
		return
	if hud_root == null:
		return
	dummy_injury_panel = DummyInjuryPanelScript.new()
	dummy_injury_panel.name = "DummyInjuryPanel"
	dummy_injury_panel.gear_fn = occupants.gear_of
	dummy_injury_panel.set_anchors_preset(Control.PRESET_TOP_LEFT)
	dummy_injury_panel.size = HUD_LAYOUT_BASE_SIZES["dummy_injury"]
	dummy_injury_panel.visible = false
	hud_root.add_child(dummy_injury_panel)
	var top_b := hud_root.get_node_or_null("TopBar")
	if top_b != null:
		hud_root.move_child(dummy_injury_panel, top_b.get_index())
	dummy_injury_panel.attach_report_host(hud_root)
	_place_hud_item("dummy_injury", hud_root.get_global_rect())

func _sync_dummy_injury_panel() -> void:
	if hud_root == null:
		return
	if show_dummy_injury_panel or dummy_injury_panel != null:
		_ensure_dummy_injury_panel()
	if dummy_injury_panel == null:
		return
	dummy_injury_panel.set_occupants(_dummy_cached_states, view_actor())
	var in_sb := (camera_mode == View.FREE) or photo_mode_active or is_walking
	_update_dummy_injury_visibility(in_sb)

func _update_dummy_injury_visibility(in_sandbox_mode: bool) -> void:
	if dummy_injury_panel == null:
		return
	var cfg_open := (configurator_ui != null and configurator_ui.visible)
	var editing := is_instance_valid(gauge_editor)
	var should_show: bool = show_dummy_injury_panel and not in_sandbox_mode and not cfg_open and (bool(dummy_injury_panel.has_occupants()) or editing)
	dummy_injury_panel.visible = should_show
	if not should_show:
		dummy_injury_panel.close_report()
	elif hud_root != null and not hud_custom_layout.has("dummy_injury"):
		_place_hud_item("dummy_injury", hud_root.get_global_rect())

func _ensure_hud_widget(id: String) -> void:
	if hud_root == null:
		return
	var ctrl: Control = null
	match id:
		"brake_temp":
			if brake_temp_widget != null and is_instance_valid(brake_temp_widget): return
			brake_temp_widget = HudWidgetsScript.BrakeTempWidget.new()
			brake_temp_widget.name = "BrakeTempWidget"
			ctrl = brake_temp_widget
		"tire_temp":
			if tire_temp_widget != null and is_instance_valid(tire_temp_widget): return
			tire_temp_widget = HudWidgetsScript.TyreTempWidget.new()
			tire_temp_widget.name = "TyreTempWidget"
			ctrl = tire_temp_widget
		"g_meter":
			if g_meter_widget != null and is_instance_valid(g_meter_widget): return
			g_meter_widget = HudWidgetsScript.GMeterWidget.new()
			g_meter_widget.name = "GMeterWidget"
			ctrl = g_meter_widget
		"perf_timer":
			if perf_timer_widget != null and is_instance_valid(perf_timer_widget): return
			perf_timer_widget = HudWidgetsScript.PerfTimerWidget.new()
			perf_timer_widget.name = "PerfTimerWidget"
			ctrl = perf_timer_widget
		"drivetrain":
			if drivetrain_widget != null and is_instance_valid(drivetrain_widget): return
			drivetrain_widget = HudWidgetsScript.DrivetrainWidget.new()
			drivetrain_widget.name = "DrivetrainWidget"
			ctrl = drivetrain_widget
	if ctrl == null:
		return
	ctrl.set_anchors_preset(Control.PRESET_TOP_LEFT)
	ctrl.size = HUD_LAYOUT_BASE_SIZES.get(id, Vector2(118, 128))
	ctrl.visible = false
	hud_root.add_child(ctrl)
	var top_b := hud_root.get_node_or_null("TopBar")
	if top_b != null:
		hud_root.move_child(ctrl, top_b.get_index())
	_place_hud_item(id, hud_root.get_global_rect())

func _update_extra_hud_widgets_visibility(in_sandbox_mode: bool) -> void:
	var cfg_open := (configurator_ui != null and configurator_ui.visible)
	var can_show := (not in_sandbox_mode) and (not cfg_open)
	var specs := [
		["brake_temp", show_brake_temp_widget],
		["tire_temp", show_tire_temp_widget],
		["g_meter", show_g_meter_widget],
		["perf_timer", show_perf_timer_widget],
		["drivetrain", show_drivetrain_widget],
	]
	for sp in specs:
		var wid: String = sp[0]
		var on: bool = sp[1]
		if on:
			_ensure_hud_widget(wid)
		var ctrl: Control = null
		if on:
			ctrl = _get_hud_item_control(wid)
		else:
			match wid:
				"brake_temp": ctrl = brake_temp_widget
				"tire_temp": ctrl = tire_temp_widget
				"g_meter": ctrl = g_meter_widget
				"perf_timer": ctrl = perf_timer_widget
				"drivetrain": ctrl = drivetrain_widget
		if ctrl != null and is_instance_valid(ctrl):
			ctrl.visible = on and can_show
			if ctrl.visible and hud_root != null and not hud_custom_layout.has(wid):
				_place_hud_item(wid, hud_root.get_global_rect())

func _update_extra_hud_widgets(t: Dictionary, delta: float) -> void:
	var need_wheels := (brake_temp_widget != null and brake_temp_widget.visible) or (tire_temp_widget != null and tire_temp_widget.visible)
	if need_wheels and sim_node != null and (_hud_frame_counter % 5 == 0):
		var ws: Array = sim_node.get_wheel_states_for(view_actor())
		if brake_temp_widget != null and brake_temp_widget.visible:
			brake_temp_widget.update_wheels(ws, float(t.get("brake_line_damage", 0.0)), float(t.get("brake_line_pressure", 1.0)))
		if tire_temp_widget != null and tire_temp_widget.visible:
			tire_temp_widget.update_wheels(ws)
	if g_meter_widget != null and g_meter_widget.visible:
		g_meter_widget.update_g(float(t.get("g_lat", 0.0)), float(t.get("g_long", 0.0)), delta)
	if perf_timer_widget != null and perf_timer_widget.visible:
		perf_timer_widget.update_perf(float(t.get("speed_kmh", 0.0)), float(t.get("brake", 0.0)), delta)
	if drivetrain_widget != null and drivetrain_widget.visible and (_hud_frame_counter % 5 == 0):
		drivetrain_widget.update_drivetrain(t)

func _handle_gamepad_ignition_button() -> void:
	var has_pwr: bool = sim_node.has_ignition_contact()
	var eng_on: bool = sim_node.is_engine_running()
	if not has_pwr:
		sim_node.set_ignition_contact(true)
	elif not eng_on:
		sim_node.set_starter(true)
		vehicle_audio.play_starter()
	else:
		sim_node.stop_engine_keep_power()
		vehicle_audio.stop_engine_audio()
	if vehicle_panel.visible:
		_refresh_vehicle_panel()

func _find_scroll_container_at(pos: Vector2) -> ScrollContainer:
	if touch_scroll != null:
		return touch_scroll.scroll_container_at(pos)
	var cands: Array = []
	if compat_overlay != null and is_instance_valid(compat_overlay) and compat_overlay.visible:
		var csc: ScrollContainer = compat_overlay.get_active_scroll()
		if csc != null and csc.is_visible_in_tree() and csc.get_global_rect().has_point(pos):
			return csc
	if app_state == AppState.VEHICLE_SELECT and vehicle_selector_panel.visible:
		cands.append(vehicle_scroll)
	elif app_state == AppState.MAP_SELECT and map_selector_panel.visible:
		cands.append(map_scroll)
	elif app_state == AppState.MODS and mods_panel != null and mods_panel.visible:
		if mod_hub_ui != null:
			var msc := mod_hub_ui.get_active_scroll()
			if msc != null:
				cands.append(msc)
		elif mods_scroll != null:
			cands.append(mods_scroll)
	elif app_state == AppState.MULTIPLAYER and mp_ui != null and mp_ui.visible:
		var mpsc: ScrollContainer = mp_ui.get_active_scroll()
		if mpsc != null:
			cands.append(mpsc)
	elif app_state == AppState.ABOUT and about_ui != null and about_ui.visible:
		cands.append(about_ui.get_active_scroll())
	elif app_state == AppState.SETTINGS and settings_panel.visible:
		if _tab_gameplay_scroll != null and _tab_gameplay_scroll.visible:
			cands.append(_tab_gameplay_scroll)
		if _tab_camera_scroll != null and _tab_camera_scroll.visible:
			cands.append(_tab_camera_scroll)
		if _tab_graphics_scroll != null and _tab_graphics_scroll.visible:
			cands.append(_tab_graphics_scroll)
		if _tab_audio_scroll != null and _tab_audio_scroll.visible:
			cands.append(_tab_audio_scroll)
		if tab_gamepad != null and tab_gamepad.visible:
			cands.append(tab_gamepad)
		if tab_controls != null and tab_controls.visible:
			cands.append(tab_controls)
	elif app_state == AppState.PLAYING:
		if commands_panel.visible:
			cands.append(commands_scroll)
		if couplers_panel != null and couplers_panel.visible:
			cands.append(couplers_scroll)
		if tyres_panel != null and tyres_panel.visible and tyres_scroll != null:
			cands.append(tyres_scroll)
		if faults_panel != null and faults_panel.visible and faults_scroll != null:
			cands.append(faults_scroll)
	for sc in cands:
		if sc != null and is_instance_valid(sc) and (sc as ScrollContainer).is_visible_in_tree():
			if (sc as ScrollContainer).get_global_rect().has_point(pos):
				return sc as ScrollContainer
	return null

func show_modal(title: String, extent: Vector2, symbol := "save") -> Modal:
	if app_state == AppState.PLAYING and not active_modal:
		_clear_all_touch_inputs()
	var previous := active_modal
	var quit_on_back := get_tree().quit_on_go_back
	get_tree().quit_on_go_back = false
	menu_nav.clear()
	active_modal = Modal.new()
	active_modal.setup(ui_layer, title, extent, symbol)
	active_modal.dismissed.connect(func():
		active_modal = previous
		get_tree().quit_on_go_back = quit_on_back
		menu_nav.clear())
	return active_modal


func _menu_scope() -> Control:
	if active_modal:
		return active_modal.panel
	if is_instance_valid(gauge_editor):
		return gauge_editor
	if compat_overlay != null and is_instance_valid(compat_overlay) and compat_overlay.visible:
		return compat_overlay
	if mod_download_manager and mod_download_manager.drawer_panel and mod_download_manager.drawer_panel.is_visible_in_tree():
		return mod_download_manager.drawer_panel
	match app_state:
		AppState.MENU: return main_menu_panel
		AppState.MAP_SELECT: return map_selector_panel
		AppState.VEHICLE_SELECT: return vehicle_selector_panel
		AppState.PAUSED: return pause_panel
		AppState.SETTINGS: return settings_panel
		AppState.ABOUT: return about_ui
		AppState.MODS:
			if mod_hub_ui.is_dev_popup_open():
				return mod_hub_ui.dev_popup
			if mod_hub_ui._confirm_backdrop and mod_hub_ui._confirm_backdrop.visible:
				return mod_hub_ui._confirm_backdrop
			return mods_panel
		AppState.MULTIPLAYER:
			if mp_ui != null and mp_ui._nick_backdrop and mp_ui._nick_backdrop.visible:
				return mp_ui._nick_backdrop
			if mp_ui != null and mp_ui._pw_backdrop and mp_ui._pw_backdrop.visible:
				return mp_ui._pw_backdrop
			return mp_ui
	if not radial_menu.visible:
		for panel in [cameras.popup, skin_picker, commands_panel, vehicle_panel, couplers_panel, tyres_panel, faults_panel, dummies_panel, ai_panel, weather_panel, slowmo_dropdown, signals_dropdown]:
			if is_instance_valid(panel) and panel.is_visible_in_tree():
				return panel
	return null

func _menu_back(scope: Control) -> void:
	if active_modal:
		active_modal.dismiss()
		return
	if compat_overlay != null and scope == compat_overlay:
		compat_overlay.go_back()
	elif scope == gauge_editor:
		_close_hud_layout_editor()
	elif mod_download_manager and scope == mod_download_manager.drawer_panel:
		mod_download_manager.toggle_drawer()
	elif app_state == AppState.MODS:
		if mod_hub_ui.is_dev_popup_open(): mod_hub_ui._close_dev_popup()
		elif scope == mod_hub_ui._confirm_backdrop: scope.hide()
		elif mod_hub_ui.detail_view_root.visible: mod_hub_ui._show_list_view()
		else: _set_app_state(return_state)
	elif app_state == AppState.MULTIPLAYER:
		if mp_ui != null and scope == mp_ui._nick_backdrop:
			scope.hide()
			if not mp_nickname_set: _set_app_state(return_state)
		elif mp_ui != null and scope == mp_ui._pw_backdrop: scope.hide()
		else: _set_app_state(return_state)
	elif app_state == AppState.VEHICLE_SELECT: btn_vehicle_back.pressed.emit()
	elif app_state == AppState.MAP_SELECT: btn_map_back.pressed.emit()
	elif app_state == AppState.SETTINGS: settings_back_btn.pressed.emit()
	elif app_state == AppState.ABOUT: _set_app_state(AppState.MENU)
	elif app_state == AppState.PAUSED: _set_app_state(AppState.PLAYING)
	elif app_state == AppState.PLAYING: scope.hide()

func _menu_input(event: InputEvent) -> bool:
	if not (event is InputEventJoypadMotion or event is InputEventJoypadButton or event is InputEventKey):
		return false
	var scope := _menu_scope()
	if not scope:
		return false
	if event is InputEventKey:
		if (event.keycode == KEY_ESCAPE or event.keycode == KEY_BACK) and event.pressed and not event.echo:
			_menu_back(scope)
			return true
		# Never steal keyboard arrows / Tab / Enter focus into floating HUD panels while driving on PC!
		# (Gamepad D-pad / stick still navigates them cleanly below.)
		var is_driving_hud_drawer := (app_state == AppState.PLAYING and active_modal == null and hud_root != null and hud_root.is_ancestor_of(scope))
		if not is_driving_hud_drawer and event.pressed and event.keycode in [KEY_LEFT, KEY_RIGHT, KEY_UP, KEY_DOWN, KEY_TAB, KEY_ENTER]:
			var owner := get_viewport().gui_get_focus_owner()
			if owner == null or not scope.is_ancestor_of(owner):
				_focus_menu_entry()
				return true
		return false
	if event is InputEventJoypadMotion:
		if absf(event.axis_value) > 0.35: _set_using_gamepad_hud(true)
		menu_nav.motion(scope, event)
		return true
	if scope == mods_panel and event.button_index in [JOY_BUTTON_LEFT_SHOULDER, JOY_BUTTON_RIGHT_SHOULDER]:
		return false
	_set_using_gamepad_hud(true)
	_ui_scroll_accum = 0
	if event.button_index in [JOY_BUTTON_A, JOY_BUTTON_X]:
		menu_nav.accept(scope, event.pressed)
	elif event.pressed:
		match event.button_index:
			JOY_BUTTON_DPAD_UP: menu_nav.move(scope, Vector2.UP)
			JOY_BUTTON_DPAD_DOWN: menu_nav.move(scope, Vector2.DOWN)
			JOY_BUTTON_DPAD_LEFT: menu_nav.move(scope, Vector2.LEFT)
			JOY_BUTTON_DPAD_RIGHT: menu_nav.move(scope, Vector2.RIGHT)
			JOY_BUTTON_B: _menu_back(scope)
			JOY_BUTTON_START:
				if app_state == AppState.PAUSED: _set_app_state(AppState.PLAYING)
			JOY_BUTTON_LEFT_SHOULDER, JOY_BUTTON_RIGHT_SHOULDER:
				if app_state == AppState.VEHICLE_SELECT and garage_showing_configs:
					var action := btn_vehicle_spawn_new if event.button_index == JOY_BUTTON_RIGHT_SHOULDER else btn_vehicle_replace
					action.grab_focus()
	return true

func _input(event: InputEvent) -> void:
	if SCREEN_MODE.handle(event):
		_settings_ui.refresh_screen_mode()
		get_viewport().set_input_as_handled()
		return
	if world_saves.restoring:
		return
	if active_modal:
		if touch_scroll != null and touch_scroll.handle_input(event):
			get_viewport().set_input_as_handled()
			return
		if event is InputEventJoypadButton and event.button_index == JOY_BUTTON_START:
			if event.pressed:
				_menu_back(_menu_scope())
		elif event is InputEventKey and event.keycode == KEY_BACK:
			if event.pressed and not event.echo:
				_menu_back(_menu_scope())
		elif not _menu_input(event):
			return
		get_viewport().set_input_as_handled()
		return
	if not _startup_ready:
		return
	if event is InputEventKey and not event.pressed:
		if event.keycode == KEY_SPACE and keyboard_handbrake:
			_release_handbrake()
			get_viewport().set_input_as_handled()
			return
		if event.keycode == KEY_H:
			_release_horn()
		elif event.keycode == KEY_L:
			_live_repair_holding = false
	cameras.watch(event)
	if replay.active:
		if cameras.is_open() and touch_scroll != null and (touch_scroll.is_replaying() or touch_scroll.handle_input(event)):
			if not touch_scroll.is_replaying():
				get_viewport().set_input_as_handled()
			return
		if replay.handle_input(event):
			get_viewport().set_input_as_handled()
		return
	if world_editor != null and world_editor.active:
		if touch_scroll != null and (touch_scroll.is_replaying() or touch_scroll.handle_input(event)):
			if not touch_scroll.is_replaying():
				get_viewport().set_input_as_handled()
			return
		if world_editor.handle_input(event):
			get_viewport().set_input_as_handled()
		return
	if (boot_splash != null and boot_splash.visible) or (hardware_notice != null and hardware_notice.visible):
		return
	if app_state == AppState.PLAYING and not photo_mode_active and not is_instance_valid(gauge_editor):
		if event is InputEventKey and event.pressed and get_viewport().gui_get_focus_owner() is LineEdit and event.keycode not in [KEY_ESCAPE, KEY_TAB]:
			return
		if event is InputEventKey and event.pressed and not event.echo and event.keycode in [KEY_F7, KEY_F8, KEY_F9] and not move_vehicle_mode and not radial_menu.visible:
			get_viewport().set_input_as_handled()
			if event.keycode == KEY_F7:
				if world_editor != null:
					world_editor.open()
			elif event.keycode == KEY_F8:
				world_saves.quick_save()
			else:
				world_saves.quick_load()
			return
		if event is InputEventKey and event.pressed and not event.echo and event.keycode in [KEY_F2, KEY_F5]:
			if event.keycode == KEY_F2:
				_set_clean_hud(not clean_hud)
			elif not move_vehicle_mode and not is_walking:
				_on_radial_action("commands")
			get_viewport().set_input_as_handled()
			return
		if command_bindings.handle(event):
			get_viewport().set_input_as_handled()
			return
	if _menu_input(event):
		get_viewport().set_input_as_handled()
		return
	if is_instance_valid(gauge_editor):
		return
	if _survey_map_input(event):
		get_viewport().set_input_as_handled()
		return

	# Native-mobile scrolling for EVERY ScrollContainer (garage, tuning, settings, Mod Hub, commands, couplers...):
	# swipe = scroll with inertia (the button under the finger never fires), tap = click, see TouchScroll.gd.
	if touch_scroll != null:
		if touch_scroll.is_replaying():
			return # tap / hold replayed by the gesture layer: GUI only
		if touch_scroll.handle_input(event):
			get_viewport().set_input_as_handled()
			return

	if compat_overlay != null and is_instance_valid(compat_overlay) and compat_overlay.visible:
		return # modal report popup: GUI only (Esc / gamepad B handled by _menu_input -> _menu_back)

	# Keyboard & Gamepad navigation inside Mod Hub (Esc/B = back, LB/RB = switch sections)
	if app_state == AppState.MODS and mod_hub_ui != null and mod_hub_ui.visible:
		if event is InputEventKey and (event as InputEventKey).pressed and (event as InputEventKey).keycode == KEY_ESCAPE:
			if mod_hub_ui.detail_view_root.visible:
				mod_hub_ui._show_list_view()
			else:
				_set_app_state(return_state)
			return
		elif event is InputEventJoypadButton and (event as InputEventJoypadButton).pressed:
			var jbm := (event as InputEventJoypadButton).button_index
			if jbm == JOY_BUTTON_B:
				if mod_hub_ui.detail_view_root.visible:
					mod_hub_ui._show_list_view()
				else:
					_set_app_state(return_state)
				return
			elif jbm == JOY_BUTTON_LEFT_SHOULDER or jbm == JOY_BUTTON_RIGHT_SHOULDER:
				var order := ["catalog", "installed", "updates", "import"]
				var cur_i := order.find(mod_hub_ui.current_tab)
				var nxt := (cur_i + (1 if jbm == JOY_BUTTON_RIGHT_SHOULDER else -1) + order.size()) % order.size()
				mod_hub_ui.switch_tab(order[nxt])
				return

	# Allow Start button on gamepad to unpause from Pause screen
	if app_state == AppState.PAUSED and event is InputEventJoypadButton:
		var jb_p := event as InputEventJoypadButton
		if jb_p.pressed and (jb_p.button_index == JOY_BUTTON_START or jb_p.button_index == JOY_BUTTON_B):
			_set_app_state(AppState.PLAYING)
			return

	if app_state != AppState.PLAYING:
		return

	# Gamepad button events (also auto-hide touch HUD when enabled)
	if event is InputEventJoypadButton:
		var jb := event as InputEventJoypadButton
		get_viewport().set_input_as_handled()
		if jb.pressed:
			_set_using_gamepad_hud(true)
			if jb.button_index == JOY_BUTTON_START and Input.is_joy_button_pressed(jb.device, JOY_BUTTON_BACK):
				_toggle_radial_menu(false)
				_toggle_physics_freeze()
				get_viewport().set_input_as_handled()
				return
			if jb.button_index == JOY_BUTTON_START:
				_toggle_radial_menu(false)
				_set_app_state(AppState.PAUSED)
				return
			if jb.button_index == JOY_BUTTON_BACK or jb.button_index == JOY_BUTTON_LEFT_STICK:
				_toggle_radial_menu(not radial_menu.visible)
				return
			if radial_menu.visible:
				get_viewport().set_input_as_handled()
				if jb.button_index in [JOY_BUTTON_A, JOY_BUTTON_X]:
					radial_menu.confirm_hovered()
				elif jb.button_index in [JOY_BUTTON_DPAD_LEFT, JOY_BUTTON_DPAD_RIGHT, JOY_BUTTON_DPAD_UP, JOY_BUTTON_DPAD_DOWN]:
					radial_menu.select_relative(-1 if jb.button_index in [JOY_BUTTON_DPAD_LEFT, JOY_BUTTON_DPAD_UP] else 1)
				elif jb.button_index == JOY_BUTTON_B:
					radial_menu.back()
				return
			if move_vehicle_mode:
				match jb.button_index:
					JOY_BUTTON_A: _exit_move_vehicle_mode(false)
					JOY_BUTTON_B: _exit_move_vehicle_mode(true)
					JOY_BUTTON_Y: sim_node.move_active_vehicle(Vector3.ZERO, 0.0, true)
					JOY_BUTTON_X: mv_btn_fine.pressed.emit()
				return
			if camera_mode == View.FREE:
				match jb.button_index:
					JOY_BUTTON_B: _exit_freecam()
					JOY_BUTTON_X: fc_btn_speed.pressed.emit()
					JOY_BUTTON_A: fc_btn_tp_car.pressed.emit()
				return
			var dev_id_btn := _get_gamepad_device_id()
			var lb_held := (dev_id_btn >= 0 and Input.is_joy_button_pressed(dev_id_btn, JOY_BUTTON_LEFT_SHOULDER))
			match jb.button_index:
				JOY_BUTTON_A:
					sim_node.toggle_parking_brake()
				JOY_BUTTON_Y:
					cameras.pad_button(jb.device, JOY_BUTTON_Y)
				JOY_BUTTON_B:
					if gamepad_layout == 0 and gearbox_mode > 0:
						sim_node.shift_up()
						is_reverse_engaged = (sim_node.get_current_gear() < 0)
				JOY_BUTTON_X:
					if gearbox_mode > 0 and gamepad_layout == 0:
						sim_node.shift_down()
						is_reverse_engaged = (sim_node.get_current_gear() < 0)
					elif gearbox_mode == 0:
						is_reverse_engaged = !is_reverse_engaged
						sim_node.set_reverse(is_reverse_engaged)
				JOY_BUTTON_RIGHT_SHOULDER:
					if gearbox_mode > 0:
						sim_node.shift_up()
						is_reverse_engaged = (sim_node.get_current_gear() < 0)
				JOY_BUTTON_LEFT_SHOULDER:
					if gearbox_mode > 0 and gamepad_layout == 1:
						sim_node.shift_down()
						is_reverse_engaged = (sim_node.get_current_gear() < 0)
				JOY_BUTTON_DPAD_LEFT:
					sim_node.toggle_blinker_mode(1)
					_last_blinker_ui_state = -1
					_refresh_signals_ui()
				JOY_BUTTON_DPAD_RIGHT:
					sim_node.toggle_blinker_mode(2)
					_last_blinker_ui_state = -1
					_refresh_signals_ui()
				JOY_BUTTON_DPAD_UP:
					if lb_held:
						adjust_camera_zoom(0.86)
					else:
						sim_node.toggle_blinker_mode(3)
						_last_blinker_ui_state = -1
						_refresh_signals_ui()
				JOY_BUTTON_DPAD_DOWN:
					if lb_held:
						adjust_camera_zoom(1.16)
					else:
						_handle_gamepad_ignition_button()
				JOY_BUTTON_RIGHT_STICK:
					_reset_active_vehicle()
		return
	elif event is InputEventJoypadMotion:
		var jm := event as InputEventJoypadMotion
		if absf(jm.axis_value) > maxf(gamepad_deadzone + 0.12, 0.25):
			_set_using_gamepad_hud(true)
		return

	if radial_menu.visible:
		if event is InputEventKey and event.pressed:
			match event.keycode:
				KEY_ESCAPE: radial_menu.back()
				KEY_LEFT, KEY_UP: radial_menu.select_relative(-1)
				KEY_RIGHT, KEY_DOWN: radial_menu.select_relative(1)
				KEY_ENTER, KEY_KP_ENTER, KEY_SPACE:
					if not event.echo: radial_menu.confirm_hovered()
				_: return
			get_viewport().set_input_as_handled()
		return

	# Prevent PC mouse clicks on HUD panels (Commands, Lights/Signals, Engine, etc.) from leaving sticky
	# keyboard focus on HUD buttons — otherwise pressing Space (handbrake) or Arrow keys triggers the
	# focused HUD button (e.g. wiper washer) or bounces focus across panel buttons while driving!
	if app_state == AppState.PLAYING and not radial_menu.visible and not using_gamepad_hud:
		if (event is InputEventMouseButton and not (event as InputEventMouseButton).pressed) or (event is InputEventScreenTouch and not (event as InputEventScreenTouch).pressed):
			_release_hud_focus_if_non_text.call_deferred()
		elif event is InputEventKey:
			var fo_k := get_viewport().gui_get_focus_owner()
			if fo_k != null and hud_root != null and hud_root.is_ancestor_of(fo_k) and not (fo_k is LineEdit or fo_k is TextEdit):
				fo_k.release_focus()
				# Consume Space / Arrows / Enter / Tab when driving so Godot GUI never fires ui_accept or ui_focus_*!
				var kc_k := (event as InputEventKey).keycode
				if kc_k in [KEY_UP, KEY_DOWN, KEY_LEFT, KEY_RIGHT, KEY_ENTER, KEY_KP_ENTER]:
					get_viewport().set_input_as_handled()

	# Gear buttons are driven by InputEventScreenTouch below. Godot also synthesizes a mouse event from every touch
	# (input_devices/pointing/emulate_mouse_from_touch), which would reach BtnGearUp/BtnGearDown and fire `pressed`
	# a second time -> N to 2, 2 to 4. Swallow those emulated mouse clicks; real desktop mouse clicks still work.
	if event is InputEventMouseButton and event.device == InputEvent.DEVICE_ID_EMULATION \
			and manual_gears_box.visible and manual_gears_box.get_global_rect().has_point(event.position):
		get_viewport().set_input_as_handled()
		return

	if event is InputEventScreenTouch:
		var st := event as InputEventScreenTouch
		if st.pressed:
			# Touching the screen immediately restores touch HUD if hidden by gamepad mode!
			if using_gamepad_hud:
				_set_using_gamepad_hud(false)
				return
			# Interactive HUD widgets: handle touch taps directly (works even under multi-touch while driving,
			# and avoids Godot's ScreenTouch + emulated MouseButton double-toggle!).
			if dummy_injury_panel != null and dummy_injury_panel.visible and dummy_injury_panel.get_global_rect().has_point(st.position):
				dummy_injury_panel.handle_tap_global(st.position)
				get_viewport().set_input_as_handled()
				return
			if g_meter_widget != null and g_meter_widget.visible and g_meter_widget.get_global_rect().has_point(st.position):
				g_meter_widget.reset_peak()
				get_viewport().set_input_as_handled()
				return
			if perf_timer_widget != null and perf_timer_widget.visible and perf_timer_widget.get_global_rect().has_point(st.position):
				perf_timer_widget.reset_run()
				get_viewport().set_input_as_handled()
				return
			if _point_in_top_pills(st.position):
				return
			if manual_gears_box.visible and manual_gears_box.get_global_rect().has_point(st.position):
				# Handle ALL touch fingers exclusively here & consume event so Button.pressed NEVER double-fires!
				if btn_gear_up.get_global_rect().has_point(st.position):
					sim_node.shift_up()
					is_reverse_engaged = (sim_node.get_current_gear() < 0)
				elif btn_gear_down.get_global_rect().has_point(st.position):
					sim_node.shift_down()
					is_reverse_engaged = (sim_node.get_current_gear() < 0)
				_gear_touch_ids[st.index] = true
				get_viewport().set_input_as_handled()
				return
			var role := _hit_pad(st.position)
			if role == "walk_stick" and walk_joystick != null:
				_joystick_touch_id = st.index
				walk_joystick.update_from_global_pos(st.position)
			elif role == "walk_jump":
				_walk_jump_queued = true
			elif role == "fc_stick" and fc_joystick != null:
				_joystick_touch_id = st.index
				fc_joystick.update_from_global_pos(st.position)
			elif role == "mv_stick" and mv_joystick != null:
				_joystick_touch_id = st.index
				mv_joystick.update_from_global_pos(st.position)
			elif role == "reverse":
				is_reverse_engaged = !is_reverse_engaged
				sim_node.set_reverse(is_reverse_engaged)
			elif role == "handbrake":
				sim_node.toggle_parking_brake()
			elif role == "wheel" and touch_steering_wheel != null:
				_wheel_touch_id = st.index
				touch_steering_wheel.begin_touch(st.position)
			elif role == "clutch":
				_touch_clutch_id = st.index
				_touch_clutch_val = analog_clutch_pedal.compute_value_from_global_y(st.position.y) if analog_clutch else 1.0
			elif role == "gas" and analog_pedals and analog_gas_pedal != null:
				_touch_gas_id = st.index
				_touch_gas_val = analog_gas_pedal.compute_value_from_global_y(st.position.y)
			elif role == "brake" and analog_pedals and analog_brake_pedal != null:
				_touch_brake_id = st.index
				_touch_brake_val = analog_brake_pedal.compute_value_from_global_y(st.position.y)
			elif role == "orbit":
				if cabin_items.press(st.position, st.index):
					return
				if node_grab_mode and _begin_node_grab(st.position, st.index):
					return
				_orbit_touch_positions[st.index] = st.position
				if _orbit_touch_positions.size() == 2:
					var pts := _orbit_touch_positions.values()
					_pinch_prev_dist = (pts[0] as Vector2).distance_to(pts[1] as Vector2)
			active_touches[st.index] = role
		else:
			if cabin_items.release(st.index):
				return
			if _grab_active and st.index == _grab_touch_id:
				_end_node_grab()
				return
			if _gear_touch_ids.has(st.index):
				_gear_touch_ids.erase(st.index)
				get_viewport().set_input_as_handled()
				return
			if st.index == _cmd_scroll_touch_id:
				_cmd_scroll_touch_id = -999
			if st.index == _wheel_touch_id:
				_wheel_touch_id = -999
				if touch_steering_wheel != null:
					touch_steering_wheel.release_touch()
			if st.index == _touch_clutch_id:
				_touch_clutch_id = -999
				_touch_clutch_val = 0.0
			if st.index == _touch_gas_id:
				_touch_gas_id = -999
				_touch_gas_val = 0.0
			if st.index == _touch_brake_id:
				_touch_brake_id = -999
				_touch_brake_val = 0.0
			if st.index == _joystick_touch_id:
				_joystick_touch_id = -999
				if fc_joystick != null: fc_joystick.release()
				if mv_joystick != null: mv_joystick.release()
				if walk_joystick != null: walk_joystick.release()
			_orbit_touch_positions.erase(st.index)
			if _orbit_touch_positions.size() < 2:
				_pinch_prev_dist = 0.0
			active_touches.erase(st.index)
	elif event is InputEventKey:
		if get_viewport().gui_get_focus_owner() is LineEdit:
			return
		var ke := event as InputEventKey
		if ke.pressed and not ke.echo:
			if ke.keycode == KEY_F6 and not photo_mode_active and not move_vehicle_mode:
				if replay.enabled and sim_node.get_replay_info().frames >= 2:
					_set_app_state(AppState.PAUSED)
					replay.open()
				return
			elif ke.keycode == KEY_F3:
				profiler_overlay_enabled = not profiler_overlay_enabled
				if profiler_panel != null:
					profiler_panel.visible = profiler_overlay_enabled or developer_mode
			elif ke.keycode == KEY_F4:
				set_xray_mode((get_xray_mode() + 1) % 3)
				_show_hud_toast("DEBUG VIEW: " + OVERLAY_MODES[overlay_mode])
			elif ke.keycode == KEY_EQUAL or ke.keycode == KEY_KP_ADD:
				adjust_camera_zoom(0.86)
			elif ke.keycode == KEY_MINUS or ke.keycode == KEY_KP_SUBTRACT:
				adjust_camera_zoom(1.16)
			elif ke.keycode == KEY_BACKSPACE:
				if move_vehicle_mode:
					_exit_move_vehicle_mode(false)
				else:
					_enter_move_vehicle_mode()
			elif move_vehicle_mode and (ke.keycode == KEY_ENTER or ke.keycode == KEY_SPACE):
				_exit_move_vehicle_mode(false)
			elif move_vehicle_mode and ke.keycode == KEY_ESCAPE:
				_exit_move_vehicle_mode(true)
			elif move_vehicle_mode and ke.keycode == KEY_L:
				sim_node.move_active_vehicle(Vector3.ZERO, 0.0, true)
				_update_all_vehicle_visuals()
			elif ke.keycode == KEY_C and ke.alt_pressed and not move_vehicle_mode:
				cameras.open_list()
			elif ke.keycode == KEY_C and ke.shift_pressed:
				if camera_mode == View.FREE:
					_exit_freecam()
				else:
					_enter_freecam()
			elif ke.keycode == KEY_J:
				_toggle_physics_freeze()
			elif ke.keycode == KEY_U and not photo_mode_active:
				_cycle_survey_map()
			elif ke.alt_pressed and ke.keycode in [KEY_UP, KEY_DOWN, KEY_LEFT, KEY_RIGHT]:
				if ke.keycode == KEY_LEFT: _set_time_scale(time_scale * 0.5)
				elif ke.keycode == KEY_RIGHT: _set_time_scale(time_scale * 2)
				else: _set_time_scale(0.25 if time_scale >= 0.99 else 1.0)
			elif ke.keycode == KEY_C and not move_vehicle_mode:
				_cycle_camera()
			elif ke.keycode == KEY_R and not move_vehicle_mode:
				_reset_active_vehicle()
			elif ke.keycode == KEY_ESCAPE:
				if photo_mode_active:
					_exit_photo_mode()
				else:
					_set_app_state(AppState.PAUSED)
			elif ke.keycode == KEY_E and ke.ctrl_pressed:
				_on_radial_action("garage")
			elif ke.keycode == KEY_TAB:
				_switch_next_vehicle()
				get_viewport().set_input_as_handled()
			elif ke.keycode == KEY_F and not move_vehicle_mode and camera_mode != View.FREE:
				if is_walking:
					exit_walk_mode()
				else:
					enter_walk_mode()
			elif ke.keycode == KEY_G and _at_gas_station and not is_walking and not photo_mode_active:
				_refuel_active_vehicle(1.0)
			elif ke.keycode == KEY_G and map_places.ready():
				map_places.press()
			elif ke.keycode == KEY_G and not is_walking and not photo_mode_active and sim_node.has_custom_particles():
				_toggle_custom_particles()
			elif (ke.keycode == KEY_PAGEUP or ke.keycode == KEY_PAGEDOWN or ke.keycode == KEY_END) and not is_walking and not photo_mode_active:
				var ast: Dictionary = sim_node.get_vehicle_air_suspension()
				if bool(ast.get("enabled", false)):
					var tgs: PackedFloat32Array = ast.get("targets", PackedFloat32Array([0.0, 0.0, 0.0, 0.0]))
					if tgs.size() < 4:
						tgs = PackedFloat32Array([0.0, 0.0, 0.0, 0.0])
					if ke.keycode == KEY_END:
						for ai_c in 4:
							tgs[ai_c] = -0.135
						_show_hud_toast(Loc.t("Air suspension: AIR OUT", "Пневма: В ПОЛ"), 1.2)
					else:
						var dh := 0.03 if ke.keycode == KEY_PAGEUP else -0.03
						for ai_c in 4:
							tgs[ai_c] = clampf(tgs[ai_c] + dh, -0.14, 0.14)
						_show_hud_toast(Loc.t("Air suspension: %+.0f cm", "Пневма: %+.0f см") % (tgs[0] * 100.0), 1.0)
					sim_node.set_vehicle_air_suspension(true, tgs)
					if air_panel != null and air_panel.visible:
						air_panel.sync_from_sim()
			elif ke.keycode in [KEY_M, KEY_E] and not move_vehicle_mode and camera_mode != View.FREE:
				_toggle_radial_menu(true)
			elif ke.keycode == KEY_SPACE and is_walking:
				_walk_jump_queued = true
				get_viewport().set_input_as_handled()
			elif ke.keycode == KEY_SPACE and camera_mode != View.FREE:
				saved_parking_brake = sim_node.is_parking_brake_on()
				keyboard_handbrake = true
				sim_node.set_parking_brake(true)
				get_viewport().set_input_as_handled()
			elif ke.keycode == KEY_P:
				sim_node.toggle_parking_brake()
			elif ke.keycode == KEY_N:
				sim_node.toggle_headlights()
			elif ke.keycode == KEY_H and siren != null and siren.has_siren(sim_node.get_active_vehicle_index()):
				# Upstream: the horn key toggles a police car's siren. Shift+H: next siren mode.
				var sai := sim_node.get_active_vehicle_index()
				if ke.shift_pressed:
					siren.cycle_mode(sai)
					_show_hud_toast(Loc.rf("СИРЕНА: %s") % siren.mode_label(sai))
				else:
					siren.toggle(sai)
				_last_blinker_ui_state = -1
				_refresh_signals_ui()
				_sync_radial_state()
			elif ke.keycode == KEY_H:
				var h_td: Dictionary = sim_node.get_telemetry_dict()
				var h_pwr: bool = (not bool(h_td.get("has_battery", true))) or bool(h_td.get("has_light_power", true))
				if h_pwr:
					_horn_key_held = true
					if vehicle_audio != null and vehicle_audio.has_method("set_horn_active"):
						vehicle_audio.set_horn_active(true)
						replay.record_sound(&"horn", sim_node.get_active_vehicle_index())
			elif ke.keycode == KEY_T:
				_trigger_tow_or_ties()
			elif ke.keycode == KEY_K:
				_on_radial_action("cruise")
			elif ke.keycode == KEY_Y:
				if is_mp_guest_time_locked():
					_show_hud_toast(Loc.t("Time of day is controlled by the room host", "Время суток задаёт хост комнаты"))
				else:
					set_time_of_day((time_of_day + 1) % 3)
					_show_hud_toast("TIME OF DAY: %s" % _time_of_day_text())
			elif ke.keycode == KEY_O:
				_trigger_ties_or_slings()
			elif ke.keycode == KEY_L:
				if _trigger_hooks_or_ropes(false):
					pass
				elif live_repair_enabled:
					_live_repair_holding = true
				else:
					_show_hud_toast("Live Repair is OFF (enable in Settings -> Gameplay)")
			elif ke.keycode == KEY_V and sim_node.has_engine():
				_handle_gamepad_ignition_button()
			elif ke.keycode in [KEY_COMMA, KEY_PERIOD, KEY_SLASH]:
				sim_node.toggle_blinker_mode([KEY_COMMA, KEY_PERIOD, KEY_SLASH].find(ke.keycode) + 1)
				_refresh_signals_ui()
			elif ke.keycode == KEY_I and not is_walking and not move_vehicle_mode:
				if ke.shift_pressed:
					wash_windscreen(1.6)
				else:
					switch_wipers()
			elif ke.keycode == KEY_Q and not move_vehicle_mode and camera_mode != View.FREE and sim_node.has_engine():
				btn_gearbox_mode.pressed.emit()
			elif gearbox_mode == 0 and camera_mode != View.FREE and not move_vehicle_mode and sim_node.has_engine() and (ke.keycode == KEY_B or ke.keycode == KEY_Z):
				is_reverse_engaged = !is_reverse_engaged
				sim_node.set_reverse(is_reverse_engaged)
				_show_hud_toast("REVERSE GEAR (R)" if is_reverse_engaged else "DRIVE GEAR (D)", 1.1)
			elif gearbox_mode > 0 and camera_mode != View.FREE and not move_vehicle_mode and sim_node.has_engine() and ke.keycode == KEY_X:
				sim_node.shift_up()
				is_reverse_engaged = (sim_node.get_current_gear() < 0)
			elif gearbox_mode > 0 and camera_mode != View.FREE and not move_vehicle_mode and sim_node.has_engine() and ke.keycode == KEY_Z:
				sim_node.shift_down()
				is_reverse_engaged = (sim_node.get_current_gear() < 0)
	elif event is InputEventScreenDrag:
		var sd := event as InputEventScreenDrag
		if cabin_items.drag(sd.position, sd.index):
			return
		if _grab_active and sd.index == _grab_touch_id:
			_update_node_grab_pos(sd.position)
			return
		if sd.index == _joystick_touch_id:
			if is_walking and walk_joystick != null:
				walk_joystick.update_from_global_pos(sd.position)
			elif move_vehicle_mode and mv_joystick != null:
				mv_joystick.update_from_global_pos(sd.position)
			elif camera_mode == View.FREE and fc_joystick != null:
				fc_joystick.update_from_global_pos(sd.position)
			return
		if sd.index == _wheel_touch_id and touch_steering_wheel != null:
			touch_steering_wheel.update_touch(sd.position)
			return
		if sd.index == _touch_clutch_id:
			_touch_clutch_val = analog_clutch_pedal.compute_value_from_global_y(sd.position.y) if analog_clutch else 1.0
			return
		if sd.index == _touch_gas_id and analog_pedals and analog_gas_pedal != null:
			_touch_gas_val = analog_gas_pedal.compute_value_from_global_y(sd.position.y)
			return
		if sd.index == _touch_brake_id and analog_pedals and analog_brake_pedal != null:
			_touch_brake_val = analog_brake_pedal.compute_value_from_global_y(sd.position.y)
			return
		if active_touches.get(sd.index, "") == "orbit":
			_orbit_touch_positions[sd.index] = sd.position
			if _orbit_touch_positions.size() >= 2:
				var pts := _orbit_touch_positions.values()
				var cur_dist := (pts[0] as Vector2).distance_to(pts[1] as Vector2)
				if _pinch_prev_dist > 12.0 and cur_dist > 12.0:
					adjust_camera_zoom(clampf(_pinch_prev_dist / cur_dist, 0.78, 1.28))
				_pinch_prev_dist = cur_dist
			else:
				_apply_camera_drag(sd.relative)
	elif event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.device == InputEvent.DEVICE_ID_EMULATION:
			return
		if mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			if mb.ctrl_pressed or Input.is_key_pressed(KEY_CTRL) or _grab_active:
				if mb.shift_pressed and _grab_active:
					_grab_dist = clampf(_grab_dist + 0.6, 1.5, 35.0)
					_update_node_grab_pos(mb.position)
				else:
					adjust_node_grab_strength(10)
				return
			if not _point_in_top_pills(mb.position):
				adjust_camera_zoom(0.88)
			return
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			if mb.ctrl_pressed or Input.is_key_pressed(KEY_CTRL) or _grab_active:
				if mb.shift_pressed and _grab_active:
					_grab_dist = clampf(_grab_dist - 0.6, 1.5, 35.0)
					_update_node_grab_pos(mb.position)
				else:
					adjust_node_grab_strength(-10)
				return
			if not _point_in_top_pills(mb.position):
				adjust_camera_zoom(1.14)
			return
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_MIDDLE and _grab_active:
			_pin_current_grab_node()
			return
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				if using_gamepad_hud:
					_set_using_gamepad_hud(false)
					return
				if _point_in_top_pills(mb.position):
					return
				if manual_gears_box.visible and manual_gears_box.get_global_rect().has_point(mb.position):
					return
				if (mb.ctrl_pressed or node_grab_mode) and _begin_node_grab(mb.position, -1):
					return
				var role := _hit_pad(mb.position)
				if role == "orbit" and cabin_items.press(mb.position, -1):
					return
				if role == "walk_stick" and walk_joystick != null:
					_joystick_touch_id = -1
					walk_joystick.update_from_global_pos(mb.position)
				elif role == "walk_jump":
					_walk_jump_queued = true
				elif role == "fc_stick" and fc_joystick != null:
					_joystick_touch_id = -1
					fc_joystick.update_from_global_pos(mb.position)
				elif role == "mv_stick" and mv_joystick != null:
					_joystick_touch_id = -1
					mv_joystick.update_from_global_pos(mb.position)
				elif role == "reverse":
					is_reverse_engaged = !is_reverse_engaged
					sim_node.set_reverse(is_reverse_engaged)
				elif role == "handbrake":
					sim_node.toggle_parking_brake()
				elif role == "wheel" and touch_steering_wheel != null:
					_wheel_touch_id = -1
					touch_steering_wheel.begin_touch(mb.position)
				elif role == "clutch":
					_touch_clutch_id = -1
					_touch_clutch_val = analog_clutch_pedal.compute_value_from_global_y(mb.position.y) if analog_clutch else 1.0
				elif role == "gas" and analog_pedals and analog_gas_pedal != null:
					_touch_gas_id = -1
					_touch_gas_val = analog_gas_pedal.compute_value_from_global_y(mb.position.y)
				elif role == "brake" and analog_pedals and analog_brake_pedal != null:
					_touch_brake_id = -1
					_touch_brake_val = analog_brake_pedal.compute_value_from_global_y(mb.position.y)
				active_touches[-1] = role
			else:
				if cabin_items.release(-1):
					return
				if _grab_active and _grab_touch_id == -1:
					_end_node_grab()
				if _cmd_scroll_touch_id == -1:
					_cmd_scroll_touch_id = -999
				if _wheel_touch_id == -1:
					_wheel_touch_id = -999
					if touch_steering_wheel != null:
						touch_steering_wheel.release_touch()
				if _touch_clutch_id == -1:
					_touch_clutch_id = -999
					_touch_clutch_val = 0.0
				if _touch_gas_id == -1:
					_touch_gas_id = -999
					_touch_gas_val = 0.0
				if _touch_brake_id == -1:
					_touch_brake_id = -999
					_touch_brake_val = 0.0
				if _joystick_touch_id == -1:
					_joystick_touch_id = -999
					if fc_joystick != null: fc_joystick.release()
					if mv_joystick != null: mv_joystick.release()
					if walk_joystick != null: walk_joystick.release()
				active_touches.erase(-1)
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if mm.device == InputEvent.DEVICE_ID_EMULATION:
			return
		if cabin_items.drag(mm.position, -1):
			return
		if _joystick_touch_id == -1:
			if is_walking and walk_joystick != null:
				walk_joystick.update_from_global_pos(mm.position)
			elif move_vehicle_mode and mv_joystick != null:
				mv_joystick.update_from_global_pos(mm.position)
			elif camera_mode == View.FREE and fc_joystick != null:
				fc_joystick.update_from_global_pos(mm.position)
			return
		if _wheel_touch_id == -1 and touch_steering_wheel != null:
			touch_steering_wheel.update_touch(mm.position)
			return
		if _touch_clutch_id == -1:
			_touch_clutch_val = analog_clutch_pedal.compute_value_from_global_y(mm.position.y) if analog_clutch else 1.0
			return
		if _touch_gas_id == -1 and analog_pedals and analog_gas_pedal != null:
			_touch_gas_val = analog_gas_pedal.compute_value_from_global_y(mm.position.y)
			return
		if _touch_brake_id == -1 and analog_pedals and analog_brake_pedal != null:
			_touch_brake_val = analog_brake_pedal.compute_value_from_global_y(mm.position.y)
			return
		if _grab_active and _grab_touch_id == -1:
			_update_node_grab_pos(mm.position)
			return
		if active_touches.get(-1, "") == "orbit":
			_apply_camera_drag(mm.relative)

func _apply_camera_drag(rel: Vector2) -> void:
	if is_walking and app_state == AppState.PLAYING:
		walk_yaw -= rel.x * 0.0055
		walk_pitch = clampf(walk_pitch - rel.y * 0.0050, -1.35, 1.35)
	elif camera_mode == View.FREE and app_state == AppState.PLAYING:
		freecam_yaw -= rel.x * 0.0055
		freecam_pitch = clampf(freecam_pitch - rel.y * 0.0050, -1.45, 1.45)
	elif camera_mode == View.RAIL:
		var points := sim_node.get_camera_rail()
		var position_on_rail := rail_position + rel.x * 0.002
		var closed := points.size() > 2 and points[0].distance_to(points[-1]) < 1.0
		rail_position = fposmod(position_on_rail, 1.0) if closed else clampf(position_on_rail, 0.0, 1.0)
		cam_orbit_pitch = clampf(cam_orbit_pitch + rel.y * 0.0055, -0.35, 1.48)
	elif camera_mode in [View.COCKPIT, View.DUMMY, View.ITEM]:
		# FPV cockpit / Dummy Head-Cam look: full vertical pitch + realistic yaw
		cam_orbit_yaw = clampf(cam_orbit_yaw - rel.x * 0.0055, -3.05, 3.05)
		cam_orbit_pitch = clampf(cam_orbit_pitch + rel.y * 0.0050, -0.85, 0.95)
	else:
		# Full 360-degree horizontal + full vertical orbit (low wheel angle to top-down bird's-eye!)
		cam_orbit_yaw = wrapf(cam_orbit_yaw - rel.x * 0.0055, -PI, PI)
		cam_orbit_pitch = clampf(cam_orbit_pitch + rel.y * 0.0055, -0.35, 1.48)
		_cam_manual_hold = 1.6

func _apply_deadzone(val: float, dz: float, power: float = 1.0) -> float:
	var a := absf(val)
	if a <= dz:
		return 0.0
	var norm := clampf((a - dz) / maxf(0.05, 1.0 - dz), 0.0, 1.0)
	return signf(val) * pow(norm, power)

const STEER_KEYBOARD := 0
const STEER_ANALOG := 1
const STEER_TOUCH := 2
var _steer_button_source := STEER_KEYBOARD

# RoR takes the strongest input per direction. A button wins equal values.
# Keyboard keeps RoR's speed-coupled response; touch zones get a quicker mobile ramp.
func _apply_steering_input(left: bool, right: bool, mobile: float, stick: float, touch_button: bool = false) -> float:
	var analog_left := maxf(0.0, -minf(mobile, stick))
	var analog_right := maxf(0.0, maxf(mobile, stick))
	var analog := (not left and analog_left > 0.0) or (not right and analog_right > 0.0)
	var steer := (1.0 if right else analog_right) - (1.0 if left else analog_left)
	if left or right:
		_steer_button_source = STEER_TOUCH if touch_button else STEER_KEYBOARD
	# After release, keep the last button source so the wheel re-centres with that response.
	var source := STEER_ANALOG if analog else _steer_button_source
	if source == STEER_KEYBOARD and kb_steer_fast:
		source = STEER_TOUCH
	sim_node.set_steering(steer, source)
	return steer

## Pedals to the simulation. With brake_reverses the brake held at a standstill engages reverse, and in
## reverse the two pedals swap, so the brake always drives backwards and the gas forwards.
func _apply_pedals(gas: float, brake: float) -> void:
	if brake_reverses and gearbox_mode < 2 and sim_node.is_engine_running() and not sim_node.get_cruise_control_state().get("enabled", false):
		var backwards: bool = sim_node.get_current_gear() < 0
		if sim_node.get_speed_kmh() < 3.6 and (gas > 0.5) != (brake > 0.5) and (brake > 0.5) != backwards:
			backwards = not backwards
			is_reverse_engaged = backwards
			sim_node.set_reverse(backwards)
		if backwards:
			sim_node.set_throttle(brake)
			sim_node.set_brake(gas)
			return
	sim_node.set_throttle(gas)
	sim_node.set_brake(brake)

func _refresh_wheelie_allowed() -> void:
	_wheelie_cache_ai = -2
	_wheelie_cache_slot = null
	var allowed := _is_wheelie_allowed_for_active()
	if btn_wheelie != null and btn_handbrake != null:
		btn_wheelie.visible = btn_handbrake.visible and (allowed or is_instance_valid(gauge_editor))


func _is_wheelie_allowed_for_active() -> bool:
	if sim_node == null:
		return false
	var ai: int = sim_node.get_active_vehicle_index()
	var slot_ref: Variant = vehicle_slots[ai] if (ai >= 0 and ai < vehicle_slots.size()) else null
	if ai == _wheelie_cache_ai and slot_ref == _wheelie_cache_slot:
		return _wheelie_cache_allowed
	_wheelie_cache_ai = ai
	_wheelie_cache_slot = slot_ref
	if ai < 0 or not sim_node.is_bike_for(ai):
		_wheelie_cache_allowed = false
		return false
	var tune: Dictionary = sim_node.get_vehicle_tuning()
	if bool(tune.get("is_electric", false)):
		var h: Dictionary = tune.get("handling", {})
		var unl := bool(h.get("ev_unlock", false))
		var w_on := (slot_ref is Dictionary) and bool((slot_ref as Dictionary).get("ev_wheelie", false))
		_wheelie_cache_allowed = unl and w_on
	else:
		_wheelie_cache_allowed = true
	return _wheelie_cache_allowed


func _gather_driving_inputs(delta: float) -> void:
	var left := false
	var right := false
	var touch_button := false
	var mobile_steer := 0.0
	var stick_steer := 0.0
	var gas := 0.0
	var brake := 0.0
	var clutch := 0.0
	var wheelie := 0.0
	var is_bike_now: bool = sim_node != null and sim_node.is_bike_for(sim_node.get_active_vehicle_index())
	var wheelie_allowed: bool = is_bike_now and _is_wheelie_allowed_for_active()
	if btn_wheelie != null:
		var want_w_vis: bool = btn_handbrake.visible and (wheelie_allowed or is_instance_valid(gauge_editor))
		if btn_wheelie.visible != want_w_vis:
			btn_wheelie.visible = want_w_vis

	var dev_id := _get_gamepad_device_id()
	var m_scope := _menu_scope()
	var is_hud_popup := m_scope != null and m_scope in [cameras.popup, skin_picker, commands_panel, vehicle_panel, couplers_panel, tyres_panel, faults_panel, dummies_panel, ai_panel, weather_panel, slowmo_dropdown, signals_dropdown]
	# Never block touch/keyboard driving while compact HUD popups (Lights, Engine, SlowMo, Commands, Couplers) are open!
	if photo_mode_active or (m_scope != null and (not is_hud_popup or using_gamepad_hud)) or (get_viewport().gui_get_focus_owner() is LineEdit):
		sim_node.set_throttle(0.0)
		sim_node.set_brake(0.0)
		sim_node.set_steering(0.0)
		if is_bike_now:
			sim_node.set_bike_wheelie(0.0)
		return

	if not radial_menu.visible:
		for role in active_touches.values():
			if role == "left":
				left = true
				touch_button = true
			elif role == "right":
				right = true
				touch_button = true
			elif role == "gas": gas = maxf(gas, _touch_gas_val if analog_pedals else 1.0)
			elif role == "brake": brake = maxf(brake, _touch_brake_val if analog_pedals else 1.0)
			elif role == "clutch": clutch = maxf(clutch, _touch_clutch_val if analog_clutch else 1.0)
			elif role == "wheelie": wheelie = 1.0

		if steering_mode != 2:
			_tilt_steer_smooth = 0.0
		if steering_mode == 1 and touch_steering_wheel != null:
			touch_steering_wheel.step_return(delta)
			if absf(touch_steering_wheel.steer_value) > 0.001:
				mobile_steer = touch_steering_wheel.steer_value
		elif steering_mode == 2:
			var raw_tilt := 0.0
			if _sim_tilt_override > -50.0:
				raw_tilt = clampf(_sim_tilt_override, -1.0, 1.0)
			else:
				var grav := Input.get_gravity()
				if grav.length_squared() < 0.01:
					grav = Input.get_accelerometer()
				# Landscape device tilt along screen-X axis (gravity ~9.8 m/s^2, scaled by tilt_sensitivity)
				var full_lock_g := 6.0 / clampf(tilt_sensitivity, 0.5, 2.0)
				raw_tilt = clampf(grav.x / full_lock_g, -1.0, 1.0)
			var tgt_tilt := _apply_deadzone(raw_tilt, 0.06, 1.15)
			_tilt_steer_smooth = lerpf(_tilt_steer_smooth, tgt_tilt, clampf(delta * 14.0, 0.0, 1.0))
			if absf(_tilt_steer_smooth) > 0.001:
				mobile_steer = _tilt_steer_smooth
			if tilt_indicator_bar != null:
				tilt_indicator_bar.position.x = 68.0 + _tilt_steer_smooth * 64.0

		if Input.is_key_pressed(KEY_A) or (Input.is_key_pressed(KEY_LEFT) and not Input.is_key_pressed(KEY_ALT)): left = true
		if Input.is_key_pressed(KEY_D) or (Input.is_key_pressed(KEY_RIGHT) and not Input.is_key_pressed(KEY_ALT)): right = true
		if Input.is_key_pressed(KEY_W) or (Input.is_key_pressed(KEY_UP) and not Input.is_key_pressed(KEY_ALT)): gas = 1.0
		if Input.is_key_pressed(KEY_S) or (Input.is_key_pressed(KEY_DOWN) and not Input.is_key_pressed(KEY_ALT)): brake = 1.0
		if Input.is_key_pressed(KEY_SHIFT):
			clutch = 1.0
			if wheelie_allowed and gearbox_mode != 2:
				wheelie = 1.0
		if wheelie_allowed and Input.is_key_pressed(KEY_ALT):
			wheelie = 1.0

		# Native Bluetooth / USB Gamepad analog driving & camera axes
		if dev_id >= 0:
			var gp_steer := _apply_deadzone(Input.get_joy_axis(dev_id, JOY_AXIS_LEFT_X), gamepad_deadzone, gamepad_linearity)
			var gp_gas := clampf(Input.get_joy_axis(dev_id, JOY_AXIS_TRIGGER_RIGHT), 0.0, 1.0)
			var gp_brake := clampf(Input.get_joy_axis(dev_id, JOY_AXIS_TRIGGER_LEFT), 0.0, 1.0)
			if wheelie_allowed:
				var gp_pitch := _apply_deadzone(Input.get_joy_axis(dev_id, JOY_AXIS_LEFT_Y), gamepad_deadzone, 1.2)
				if absf(gp_pitch) > absf(wheelie):
					wheelie = gp_pitch
			if absf(gp_steer) > 0.001:
				stick_steer = gp_steer
			gas = maxf(gas, gp_gas)
			brake = maxf(brake, gp_brake)

			var rx := _apply_deadzone(Input.get_joy_axis(dev_id, JOY_AXIS_RIGHT_X), gamepad_deadzone, 1.2)
			var ry := _apply_deadzone(Input.get_joy_axis(dev_id, JOY_AXIS_RIGHT_Y), gamepad_deadzone, 1.2)
			if gamepad_layout == 0:
				# Standard layout: LB smooth clutch + Right Stick full camera orbit/look
				var lb_pressed := Input.is_joy_button_pressed(dev_id, JOY_BUTTON_LEFT_SHOULDER)
				var rate := 9.0 if lb_pressed else 3.8
				_gp_clutch_val = move_toward(_gp_clutch_val, 1.0 if lb_pressed else 0.0, delta * rate)
				clutch = maxf(clutch, _gp_clutch_val)
				if absf(rx) > 0.01 or absf(ry) > 0.01:
					_apply_camera_drag(Vector2(rx * 360.0 * delta, ry * 280.0 * delta))
			else:
				# Bumpers layout: Right Stick Down = true analog clutch, Right Stick X = camera yaw
				var analog_gp_c := clampf((Input.get_joy_axis(dev_id, JOY_AXIS_RIGHT_Y) - gamepad_deadzone) / maxf(0.1, 1.0 - gamepad_deadzone), 0.0, 1.0)
				_gp_clutch_val = analog_gp_c
				clutch = maxf(clutch, analog_gp_c)
				if absf(rx) > 0.01:
					_apply_camera_drag(Vector2(rx * 360.0 * delta, 0.0))

	var steer := _apply_steering_input(left, right, mobile_steer, stick_steer, touch_button)
	_apply_pedals(gas, brake)
	if is_bike_now:
		sim_node.set_bike_wheelie(wheelie if wheelie_allowed else 0.0)
	if gearbox_mode == 2:
		sim_node.set_clutch(clutch)
	var clutch_active: bool = (_touch_clutch_id != -999 or clutch > 0.01)
	if absf(clutch - _last_clutch_ui) > 0.005 or clutch_active != _last_clutch_ui_active:
		_last_clutch_ui = clutch
		_last_clutch_ui_active = clutch_active
		analog_clutch_pedal.set_clutch_level(clutch, clutch_active)

	if analog_pedals:
		var gas_active: bool = (_touch_gas_id != -999 or gas > 0.01)
		if analog_gas_pedal != null and (absf(gas - _last_gas_ui) > 0.005 or gas_active != _last_gas_ui_active):
			_last_gas_ui = gas
			_last_gas_ui_active = gas_active
			analog_gas_pedal.set_level(gas, gas_active)
		var brake_active: bool = (_touch_brake_id != -999 or brake > 0.01)
		if analog_brake_pedal != null and (absf(brake - _last_brake_ui) > 0.005 or brake_active != _last_brake_ui_active):
			_last_brake_ui = brake
			_last_brake_ui_active = brake_active
			analog_brake_pedal.set_level(brake, brake_active)

	_highlight_pad(btn_steer_left, steer < -0.1, RixofUI.accent(0.85))
	_highlight_pad(btn_steer_right, steer > 0.1, RixofUI.accent(0.85))
	_highlight_pad(btn_clutch, clutch > 0.05, RixofUI.graphite(0.46) if analog_clutch else RixofUI.accent(0.82))
	_highlight_pad(btn_handbrake, sim_node.is_parking_brake_on(), RixofUI.red(0.85))
	if btn_wheelie != null:
		_highlight_pad(btn_wheelie, wheelie > 0.1, RixofUI.accent(0.85))
	_highlight_pad(btn_gas, gas > 0.05, RixofUI.graphite(0.46) if analog_pedals else RixofUI.accent(0.85))
	_highlight_pad(btn_brake, brake > 0.05, RixofUI.graphite(0.46) if analog_pedals else RixofUI.red(0.85))
	_highlight_pad(btn_reverse, is_reverse_engaged, RixofUI.accent(0.85))

func _highlight_pad(pad: Control, active: bool, active_col: Color = Color(1.0, 0.5843, 0.0, 0.85)) -> void:
	if pad is PanelContainer:
		var col := active_col if active else RixofUI.graphite(0.34)
		var sb: StyleBoxFlat = pad.get_theme_stylebox("panel")
		if sb != null and sb.bg_color != col:
			sb.bg_color = col

func _cycle_camera() -> void:
	cameras.next()

func set_freecam_speed(idx: int) -> void:
	freecam_speed_idx = posmod(idx, FREECAM_SPEEDS.size())
	fc_btn_speed.text = Loc.t("SPEED ", "СКОРОСТЬ ") + FREECAM_SPEED_LABELS[freecam_speed_idx]
	_save_persistent_settings()

## Out of the head of a person: st is the live or the recorded state.
func _place_dummy_camera(dst: Dictionary, pos: Vector3, dir: Vector3) -> void:
	var h_nodes: PackedVector3Array = dst.get("nodes", PackedVector3Array())
	var h_pos: Vector3 = dst.get("head_pos", h_nodes[3] if h_nodes.size() > 3 else pos + Vector3(0.0, 1.1, 0.0)) # a replay has no head_pos
	var h_fwd: Vector3 = Vector3(dst.get("head_fwd", dir)).normalized()
	var h_up: Vector3 = Vector3(dst.get("head_up", Vector3.UP)).normalized()
	if h_fwd.length_squared() < 0.01: h_fwd = dir
	if h_up.length_squared() < 0.01: h_up = Vector3.UP
	var h_right := h_fwd.cross(h_up)
	if h_right.length_squared() < 0.01: h_right = Vector3.RIGHT
	else: h_right = h_right.normalized()
	h_up = h_right.cross(h_fwd).normalized()

	# True 6-DOF ragdoll head camera: zero artificial horizon dampening so every bump, turn G-force,
	# crash whiplash & unbuckled airborne tumble is felt directly through the dummy's eyes!
	var look_yaw := clampf(cam_orbit_yaw, -2.35, 2.35)
	var look_pitch := clampf(cam_orbit_pitch, -1.15, 0.95)
	var eye_pos := h_pos + h_fwd * 0.095 + h_up * 0.025
	var eyes: OccupantRig = _dummy_rigs.get(int(dst.get("id", _dummy_cam_id)))
	if is_instance_valid(eyes) and eyes.is_human:
		eye_pos = eyes.eye_position() + h_fwd * 0.03
	var look_dir := h_fwd.rotated(h_up, look_yaw)
	var look_right := look_dir.cross(h_up)
	if look_right.length_squared() < 0.01: look_right = h_right
	else: look_right = look_right.normalized()
	look_dir = look_dir.rotated(look_right, -look_pitch).normalized()

	var is_ej := bool(dst.get("ejected", false))
	_last_fpv_window_open = 1.0 if is_ej else 0.0
	_last_cam_dist = 1.2 if not is_ej else eye_pos.distance_to(pos)
	camera.near = 0.025
	camera.fov = clampf(camera_fov_cockpit, 55.0, 115.0)
	eye_pos.y = maxf(eye_pos.y, sim_node.get_terrain_height_at(eye_pos.x, eye_pos.z) + 0.14)
	camera.global_position = eye_pos
	camera.look_at(eye_pos + look_dir * 10.0, h_up)

## First Person cockpit camera (BeamNG Driver camera: horizon-stabilized upright head + lean-out-window!)
func _place_cockpit_camera(fpv: Dictionary, pos: Vector3, dir: Vector3) -> void:
	var seat_pos: Vector3 = fpv.get("pos", pos + Vector3(0.0, 1.1, 0.0))
	var anchor_pos: Vector3 = fpv.get("anchor_pos", seat_pos)
	var base_seat := anchor_pos if (camera_dynamic_fpv and cockpit_index == 0 and not replay.active) else seat_pos
	var eye_pos := base_seat
	var fwd: Vector3 = Vector3(fpv.get("forward", dir)).normalized()
	var car_up: Vector3 = Vector3(fpv.get("up", Vector3.UP)).normalized()
	if cockpit_index == 0:
		eye_pos = occupants.first_person_eye(eye_pos, fwd, car_up, _dummy_rigs, view_actor())
	if fwd.length_squared() < 0.01: fwd = Vector3(-1, 0, 0)
	if car_up.length_squared() < 0.01: car_up = Vector3.UP
	var car_right := fwd.cross(car_up).normalized()
	if car_right.length_squared() < 0.01: car_right = Vector3(0, 0, -1)
	car_up = car_right.cross(fwd).normalized()

	# BeamNG-style Driver head horizon stabilization:
	# When upright (car_up.y > 0.30), blend head_up ~78% toward world UP so turning your head left/right
	# or cornering body roll NEVER feels like lying on your side ("боком"), while smoothly yielding to
	# car_up during rollovers / upside-down flips!
	var upright_w := smoothstep(0.20, 0.68, car_up.y)
	var is_open_cockpit := _is_open_cockpit_actor(view_actor())
	var fallen: Dictionary = {}
	var fall_share_w: float = 0.0
	if cockpit_index == 0:
		fallen = occupants.fallen_driver(_dummy_cached_states, view_actor())
		fall_share_w = occupants.fall_share(not fallen.is_empty())

	var nod := occupants.first_person_tilt() if cockpit_index == 0 else Vector2.ZERO
	var dyn_w := 0.0
	if camera_dynamic_fpv and cockpit_index == 0 and dynamic_cockpit_cam != null:
		var sim_dt := get_process_delta_time() * (0.0 if (physics_frozen or (app_state != AppState.PLAYING and not replay.active)) else (1.0 if replay.active else time_scale))
		var native_vel: Vector3 = fpv.get("vel", Vector3.INF) if not replay.active else Vector3.INF
		var phys_dt: float = float(fpv.get("sim_dt", -1.0)) if not replay.active else -1.0
		var sim_clock: float = float(fpv.get("sim_clock", -1.0)) if not replay.active else -1.0
		dynamic_cockpit_cam.update(view_actor(), pos, fwd, car_right, car_up, sim_dt, cam_orbit_yaw, upright_w, is_open_cockpit, native_vel, phys_dt, sim_clock)
		dyn_w = 1.0 - fall_share_w
		var cabin := Basis(car_right, car_up, -fwd)
		dynamic_cockpit_cam.stabilize_head(cabin, cabin.transposed() * (eye_pos - base_seat), nod, sim_dt, not fallen.is_empty())
		eye_pos = base_seat + cabin * dynamic_cockpit_cam.eye_local
		nod = dynamic_cockpit_cam.head_tilt
		var view_axes := cabin.slerp(dynamic_cockpit_cam.view_axes, upright_w * dyn_w)
		fwd = -view_axes.z
		car_up = view_axes.y

	var dyn_relax: float = float(dynamic_cockpit_cam.horizon_relax) * dyn_w if dyn_w > 0.0 else 0.0
	var horizon_blend: float = (0.78 - 0.24 * dyn_relax) * upright_w
	var head_up := car_up.lerp(Vector3.UP, horizon_blend)
	if head_up.length_squared() < 0.01:
		head_up = car_up
	else:
		head_up = head_up.normalized()
	# Project forward cleanly onto the stabilized head plane (preserving subtle 45% road-slope pitch)
	var fwd_horiz := fwd - head_up * fwd.dot(head_up)
	if fwd_horiz.length_squared() < 0.01:
		fwd_horiz = fwd
	else:
		fwd_horiz = fwd_horiz.normalized()
	var base_fwd := fwd_horiz.lerp(fwd, 0.45 + 0.55 * (1.0 - upright_w)).normalized()
	var right_vec := base_fwd.cross(head_up).normalized()
	if right_vec.length_squared() < 0.01: right_vec = car_right

	# Auto-detect LHD vs RHD driver side purely from cinecam seat position relative to vehicle center!
	var seat_lateral := (eye_pos - pos).dot(car_right)
	var driver_is_left := (seat_lateral <= 0.0)
	var min_yaw := -2.18 if driver_is_left else -3.05
	var max_yaw := 3.05 if driver_is_left else 2.18
	if is_open_cockpit:
		min_yaw = -2.85
		max_yaw = 2.85
	cam_orbit_yaw = clampf(cam_orbit_yaw, min_yaw, max_yaw)
	var look_yaw := cam_orbit_yaw
	var look_pitch := clampf(cam_orbit_pitch, -0.85, 0.95)

	# BeamNG-style lean out driver side window ONLY on closed-cabin vehicles (never on open motorcycles!)
	var window_yaw := look_yaw if driver_is_left else -look_yaw
	var lean_t := 0.0
	if (not is_open_cockpit) and cockpit_index == 0 and window_yaw > 1.50:
		lean_t = smoothstep(1.50, 2.35, window_yaw)
		var out_dir := -car_right if driver_is_left else car_right
		eye_pos += out_dir * (0.44 * lean_t) + head_up * (0.04 * lean_t) - fwd * (0.06 * lean_t)
	# Authentic closed-cabin acoustics: turning your head inside the closed cabin NEVER un-muffles audio!
	# Open-cockpit motorcycles are ALWAYS open-air regardless of look angle.
	_last_fpv_window_open = 1.0 if is_open_cockpit else smoothstep(0.45, 0.95, lean_t)
	_last_cam_dist = 1.6

	if dyn_w > 0.001:
		var doff: Vector3 = dynamic_cockpit_cam.pos_offset * dyn_w
		eye_pos += right_vec * doff.x + head_up * doff.y + base_fwd * doff.z
		look_yaw += dynamic_cockpit_cam.yaw_offset * dyn_w
		look_pitch = clampf(look_pitch + dynamic_cockpit_cam.pitch_offset * dyn_w, -0.92, 1.0)
	elif is_open_cockpit and cockpit_index == 0 and fallen.is_empty():
		# Even in Classic camera, pull motorcycle FPV back naturally so bars, gauges & road sit comfortably in view
		eye_pos += head_up * (0.04 * upright_w) - base_fwd * (0.12 * upright_w)

	var look_dir := base_fwd.rotated(head_up, look_yaw)
	var look_right := look_dir.cross(head_up).normalized()
	if look_right.length_squared() < 0.01: look_right = right_vec
	look_dir = look_dir.rotated(look_right, -look_pitch)

	camera.near = 0.025
	var dyn_fov: float = dynamic_cockpit_cam.fov_delta * dyn_w if dyn_w > 0.001 else 0.0
	camera.fov = clampf(camera_fov_cockpit + dyn_fov, 50.0, 115.0)
	eye_pos.y = maxf(eye_pos.y, sim_node.get_terrain_height_at(eye_pos.x, eye_pos.z) + 0.16)
	camera.global_position = eye_pos
	camera.look_at(eye_pos + look_dir * 10.0, head_up)
	if dyn_w > 0.001 and absf(dynamic_cockpit_cam.roll_offset) > 1e-5:
		camera.global_basis = (Basis(look_dir.normalized(), dynamic_cockpit_cam.roll_offset * dyn_w) * camera.global_basis).orthonormalized()
	if cockpit_index == 0:
		if nod.length_squared() > 1e-6:      # about the axes of the car, wherever the player looks
			camera.global_basis = (Basis(base_fwd, nod.y) * Basis(right_vec, nod.x) * camera.global_basis).orthonormalized()
		# A driver who went limp or flew out takes the view with him, by way of the seat in the first moment.
		if not fallen.is_empty():
			var seat := camera.global_transform
			_place_dummy_camera(fallen, pos, dir)
			camera.global_transform = seat.interpolate_with(camera.global_transform, fall_share_w)

## Through the dashcam; dragging turns it a little. False when the vehicle has none.
func _place_item_camera() -> bool:
	var node := cabin_items.camera_node(view_actor())
	if node == null:
		return false
	cam_orbit_yaw = clampf(cam_orbit_yaw, -1.2, 1.2)
	cam_orbit_pitch = clampf(cam_orbit_pitch, -0.8, 0.8)
	_last_fpv_window_open = 0.0
	_last_cam_dist = 1.2
	camera.near = 0.02
	camera.fov = node.fov
	camera.global_transform = node.lens.global_transform.orthonormalized() * Transform3D(Basis.from_euler(Vector3(-cam_orbit_pitch, cam_orbit_yaw, 0.0), EULER_ORDER_YXZ), Vector3.ZERO)
	return true

func _update_camera(delta: float) -> void:
	if is_walking and app_state == AppState.PLAYING:
		var hspd := Vector2(walk_vel.x, walk_vel.z).length()
		if walk_grounded and hspd > 0.35:
			_walk_bob_phase += delta * (10.5 if walk_sprint else 7.6)
		var bob := sin(_walk_bob_phase) * (0.036 if walk_sprint else 0.022) if (walk_grounded and hspd > 0.35) else 0.0
		on_foot.place_camera(delta, bob)
		_last_fpv_window_open = 1.0
		_last_cam_dist = camera.global_position.distance_to(sim_node.get_vehicle_position())
		return
	if camera_mode == View.FREE and app_state == AppState.PLAYING and not move_vehicle_mode:
		camera.fov = 68.0
		camera.global_position = freecam_pos
		camera.global_basis = Basis.from_euler(Vector3(freecam_pitch, freecam_yaw, 0.0), EULER_ORDER_YXZ)
		_last_fpv_window_open = 1.0
		_last_cam_dist = freecam_pos.distance_to(sim_node.get_vehicle_position())
		return

	var pos := sim_node.get_vehicle_position()
	var dir := sim_node.get_vehicle_direction().normalized()
	if dir.length_squared() < 0.01:
		dir = Vector3(-1, 0, 0)

	if camera_mode == View.DUMMY and (app_state == AppState.PLAYING or (app_state == AppState.SETTINGS and return_state in [AppState.PLAYING, AppState.PAUSED])):
		var dst := _get_dummy_state_by_id(_dummy_cam_id)
		if dst.is_empty():
			var fallback_id := _find_first_dummy_for_active()
			if fallback_id >= 0:
				_dummy_cam_id = fallback_id
				dst = _get_dummy_state_by_id(_dummy_cam_id)
		if not dst.is_empty():
			_place_dummy_camera(dst, pos, dir)
			return
		else:
			camera_mode = View.ORBIT

	if camera_mode == View.ITEM and (app_state == AppState.PLAYING or (app_state == AppState.SETTINGS and return_state in [AppState.PLAYING, AppState.PAUSED])):
		if _place_item_camera():
			return
		camera_mode = View.ORBIT
		_refresh_settings_labels()

	if camera_mode == View.COCKPIT and (app_state == AppState.PLAYING or (app_state == AppState.SETTINGS and return_state in [AppState.PLAYING, AppState.PAUSED])): # First Person cockpit camera (BeamNG Driver camera: horizon-stabilized upright head + lean-out-window!)
		_place_cockpit_camera(sim_node.get_first_person_camera(cockpit_index), pos, dir)
		return

	_last_fpv_window_open = 0.0
	camera.near = 0.15
	camera.fov = clampf(camera_fov_exterior, 45.0, 110.0)
	var is_orbit_dragging := false
	for role in active_touches.values():
		if role == "orbit":
			is_orbit_dragging = true
			break
	if is_orbit_dragging and camera_mode == View.ORBIT and app_state == AppState.PLAYING:
		_cam_manual_hold = maxf(_cam_manual_hold, 0.25)
	elif _cam_manual_hold > 0.0 and delta > 0.0:
		_cam_manual_hold = maxf(0.0, _cam_manual_hold - delta)
	var target := sim_node.get_orbit_center()
	var sim_dt := delta * (0.0 if (physics_frozen or app_state != AppState.PLAYING) else time_scale)
	if delta <= 0.0 or delta > 0.25 or target.distance_squared_to(smoothed_cam_target) > 100.0:
		smoothed_cam_target = target
		orbit_velocity = Vector3.ZERO
	else:
		# BeamNG.drive-style Orbit pivot: directly lock onto the vehicle's smoothed center of mass!
		# Zero velocity prediction/overshoot -> zero car shoot-ahead or rubber-banding in slow-motion!
		if sim_dt > 0.0001:
			var raw_vel: Vector3 = sim_node.get_vehicle_velocity() if (not replay.active and sim_node.has_method("get_vehicle_velocity")) else ((target - smoothed_cam_target) / sim_dt)
			orbit_velocity = orbit_velocity.lerp(raw_vel, 1.0 - exp(-12.0 * minf(delta, 0.05)))
		smoothed_cam_target = target

		var fwd_2d := Vector2(dir.x, dir.z)
		if app_state == AppState.PLAYING and sim_dt > 0.0 and fwd_2d.length_squared() > 0.04:
			var nose_heading := atan2(-fwd_2d.x, -fwd_2d.y)
			var up_y := sim_node.get_vehicle_up().y
			var horiz_spd := Vector2(orbit_velocity.x, orbit_velocity.z).length()
			var fwd_speed := orbit_velocity.dot(dir)
			var in_reverse_gear := (sim_node.get_current_gear() < 0) or is_reverse_engaged
			if not cam_reverse_look or up_y <= 0.5:
				_cam_reverse_active = false
			elif _cam_reverse_active:
				if fwd_speed > 0.35 or (not in_reverse_gear and fwd_speed > -0.35):
					_cam_reverse_active = false
			else:
				# Only engage reverse-look when reverse gear is actually engaged (never during a forward-gear spinout!)
				if in_reverse_gear and fwd_speed < -0.9:
					_cam_reverse_active = true
			var desired_heading := wrapf(nose_heading + PI, -PI, PI) if _cam_reverse_active else nose_heading
			if _cam_manual_hold > 0.0:
				# Preserve the exact world yaw while the player drags/holds the camera so turning the car
				# during manual look never causes a delayed jump sideways when the hold expires.
				var prev_world_yaw := orbit_heading + cam_orbit_yaw
				orbit_heading = desired_heading
				cam_orbit_yaw = wrapf(prev_world_yaw - orbit_heading, -PI, PI)
			else:
				# Smoothly follow the chassis heading (and gently swing around for reverse look when enabled).
				var heading_diff := absf(angle_difference(orbit_heading, desired_heading))
				var heading_rate := 4.2 if (_cam_reverse_active or heading_diff > 2.0) else 6.0
				orbit_heading = lerp_angle(orbit_heading, desired_heading, 1.0 - exp(-heading_rate * sim_dt))
				# When driving upright with auto-return enabled, smoothly recenter manual orbit offset to 0.
				if cam_auto_return and horiz_spd > 0.8 and up_y > 0.5 and absf(cam_orbit_yaw) > 0.0005:
					var recenter_rate := clampf(2.4 + horiz_spd * 0.25, 2.4, 5.5)
					cam_orbit_yaw = lerp_angle(cam_orbit_yaw, 0.0, 1.0 - exp(-recenter_rate * sim_dt))
	target = smoothed_cam_target
	if camera_mode == View.RAIL and app_state == AppState.PLAYING:
		var points := sim_node.get_camera_rail()
		if points.size() > 1:
			var t := rail_position * (points.size() - 1)
			var index := mini(floori(t), points.size() - 2)
			var closed := points.size() > 2 and points[0].distance_to(points[-1]) < 1.0
			var prev := posmod(index - 1, points.size() - 1) if closed else maxi(0, index - 1)
			var next := (index + 2) % (points.size() - 1) if closed else mini(index + 2, points.size() - 1)
			target = points[index].cubic_interpolate(points[index + 1], points[prev], points[next], t - index)
		elif points.size() == 1:
			target = points[0]
	var is_bike_chase := (app_state == AppState.PLAYING) and sim_node.is_bike_for(view_actor())
	var bike_spd_t := smoothstep(5.5, 36.0, orbit_velocity.length()) if (is_bike_chase and camera_dynamic_fpv) else 0.0
	if is_bike_chase and camera_dynamic_fpv:
		camera.fov = clampf(camera_fov_exterior + bike_spd_t * 6.5, 45.0, 110.0)
	var yaw := orbit_heading + cam_orbit_yaw
	var pitch := 0.20 if app_state == AppState.MENU else cam_orbit_pitch
	var dist := cam_orbit_dist * (1.06 if app_state == AppState.MENU else 1.0)
	if is_bike_chase and camera_dynamic_fpv:
		dist += 0.35 + bike_spd_t * 0.65
	var horiz := cos(pitch) * dist
	var vert := sin(pitch) * dist
	var cam_offset := Vector3(sin(yaw) * horiz, vert, cos(yaw) * horiz)
	var cam_pos := target + cam_offset
	if is_bike_chase and camera_dynamic_fpv:
		cam_pos.y += 0.14
	cam_pos.y = maxf(cam_pos.y, sim_node.get_terrain_height_at(cam_pos.x, cam_pos.z) + 0.18)
	_last_cam_dist = cam_pos.distance_to(target)
	camera.global_position = cam_pos
	var look_target := target
	if app_state == AppState.MENU:
		# Frame the rotating showcase vehicle cleanly in the open right 2/3 beside the left sidebar
		var view_fwd := (look_target - cam_pos).normalized()
		var view_right := view_fwd.cross(Vector3.UP).normalized()
		look_target -= view_right * 1.15
	camera.look_at(look_target, Vector3.UP)

func _process(delta: float) -> void:
	_run_world_clock(delta)
	if replay.active:
		on_foot.hide()
		replay.tick(delta)
		return
	if world_editor != null and world_editor.active:
		on_foot.hide()
		world_editor.tick(delta)
		return
	if world_saves.restoring:
		return
	command_bindings.tick(delta)
	var frame_t0 := Time.get_ticks_usec()
	var profiling := profiler_overlay_enabled or developer_mode
	_winter.update(delta)
	_mud.update(delta)
	map_places.update(delta)
	weather.tick(delta)
	if not _startup_ready:
		return
	var snow_end := Time.get_ticks_usec() if profiling else 0
	if missions != null:
		missions.tick(delta)
	var missions_end := Time.get_ticks_usec() if profiling else 0
	if traffic != null:
		traffic.tick(delta)
	vehicle_ai.tick(delta)
	if profiling:
		var traffic_end := Time.get_ticks_usec()
		_prof_snow_ms = lerpf(_prof_snow_ms, (snow_end - frame_t0) * 0.001, 0.2)
		_prof_mission_ms = lerpf(_prof_mission_ms, (missions_end - snow_end) * 0.001, 0.2)
		_prof_traffic_ms = lerpf(_prof_traffic_ms, (traffic_end - missions_end) * 0.001, 0.2)
	if siren != null:
		siren.tick(delta)
	_process_time_flow(delta * world_rate())
	_update_render_timing(delta)
	var menu_scope := _menu_scope()
	if menu_scope and using_gamepad_hud:
		menu_nav.tick(menu_scope, delta)
		if menu_scope == gauge_editor:
			var pad := _get_gamepad_device_id()
			if pad >= 0:
				var offset := Vector2(Input.get_joy_axis(pad, JOY_AXIS_RIGHT_X), Input.get_joy_axis(pad, JOY_AXIS_RIGHT_Y))
				if offset.length() > gamepad_deadzone:
					gauge_anchor = (gauge_anchor + offset * delta * 0.55).clamp(Vector2.ZERO, Vector2.ONE)
					if gauge_editor.has_method("_sync_all_handles"):
						gauge_editor._sync_all_handles()
	if not _terrain_uv_scroll_mats.is_empty():
		var flow := delta * world_rate()
		for sc_item in _terrain_uv_scroll_mats:
			var sc_mat: StandardMaterial3D = sc_item["mat"]
			if sc_mat != null:
				sc_mat.uv1_offset.x = fmod(sc_mat.uv1_offset.x + float(sc_item["u"]) * flow, 100.0)
				sc_mat.uv1_offset.y = fmod(sc_mat.uv1_offset.y + float(sc_item["v"]) * flow, 100.0)
	if mp_client != null:
		mp_client.tick(delta)

	if app_state == AppState.PLAYING:
		if radial_menu.visible:
			var pad := _get_gamepad_device_id()
			if pad >= 0:
				radial_menu.set_gamepad_aim(Vector2(Input.get_joy_axis(pad, JOY_AXIS_LEFT_X), Input.get_joy_axis(pad, JOY_AXIS_LEFT_Y)))
		if move_vehicle_mode:
			_step_move_vehicle(delta)
			_update_couplers_panel_and_3d_markers(delta)
		elif is_walking:
			var sim_dt_wk := delta * (0.0 if physics_frozen else time_scale)
			sim_node.set_throttle(0.0)
			sim_node.set_brake(0.0)
			sim_node.set_steering(0.0)
			var pt0 := Time.get_ticks_usec()
			_queue_sim_step(sim_dt_wk)
			var pt1 := Time.get_ticks_usec()
			_update_all_vehicle_visuals()
			var pt2 := Time.get_ticks_usec()
			tire_effects.update_effects(sim_node, sim_dt_wk)
			snowmen.tick(sim_dt_wk)
			if bulk_cargo != null:
				bulk_cargo.tick(sim_dt_wk)
			var pt3 := Time.get_ticks_usec()
			_prof_phys_ms = lerpf(_prof_phys_ms, _phys_step_ms(pt1 - pt0), 0.25)
			_prof_vis_ms = lerpf(_prof_vis_ms, float(pt2 - pt1) * 0.001, 0.25)
			_prof_fx_ms = lerpf(_prof_fx_ms, float(pt3 - pt2) * 0.001, 0.25)
			_step_walk_mode(delta)
			_update_explosion_fx(sim_dt_wk)
		elif camera_mode == View.FREE:
			_step_freecam(delta)
			var sim_dt_fc := delta * (0.0 if physics_frozen else time_scale)
			var pt0 := Time.get_ticks_usec()
			_queue_sim_step(sim_dt_fc)
			var pt1 := Time.get_ticks_usec()
			_update_all_vehicle_visuals()
			var pt2 := Time.get_ticks_usec()
			tire_effects.update_effects(sim_node, sim_dt_fc)
			snowmen.tick(sim_dt_fc)
			if bulk_cargo != null:
				bulk_cargo.tick(sim_dt_fc)
			var pt3 := Time.get_ticks_usec()
			_prof_phys_ms = lerpf(_prof_phys_ms, _phys_step_ms(pt1 - pt0), 0.25)
			_prof_vis_ms = lerpf(_prof_vis_ms, float(pt2 - pt1) * 0.001, 0.25)
			_prof_fx_ms = lerpf(_prof_fx_ms, float(pt3 - pt2) * 0.001, 0.25)
			_update_explosion_fx(sim_dt_fc)
			_update_couplers_panel_and_3d_markers(delta)
		else:
			_gather_driving_inputs(delta)
			var sim_dt := delta * (0.0 if physics_frozen else time_scale)
			var pt0 := Time.get_ticks_usec()
			_queue_sim_step(sim_dt)
			var pt1 := Time.get_ticks_usec()
			_update_all_vehicle_visuals()
			var pt2 := Time.get_ticks_usec()
			tire_effects.update_effects(sim_node, sim_dt)
			snowmen.tick(sim_dt)
			if bulk_cargo != null:
				bulk_cargo.tick(sim_dt)
			var pt3 := Time.get_ticks_usec()
			_prof_phys_ms = lerpf(_prof_phys_ms, _phys_step_ms(pt1 - pt0), 0.25)
			_prof_vis_ms = lerpf(_prof_vis_ms, float(pt2 - pt1) * 0.001, 0.25)
			_prof_fx_ms = lerpf(_prof_fx_ms, float(pt3 - pt2) * 0.001, 0.25)
			_update_explosion_fx(sim_dt)
			_cmd_live_accum += delta
			if _cmd_live_accum >= 0.08:
				_cmd_live_accum = 0.0
				_update_commands_panel_live()
			_update_couplers_panel_and_3d_markers(delta)
			_refresh_signals_ui()
			if live_repair_enabled and (_live_repair_holding or _live_repair_auto_timer > 0.0):
				if _live_repair_auto_timer > 0.0:
					_live_repair_auto_timer = maxf(0.0, _live_repair_auto_timer - delta)
				var still_dmg: bool = sim_node.repair_active_vehicle_step(delta)
				if not still_dmg and not _get_limp_occupants().is_empty():
					sim_node.reset_dummies_for(sim_node.get_active_vehicle_index())
				if not still_dmg and _live_repair_auto_timer > 0.0:
					_live_repair_auto_timer = 0.0
					_show_hud_toast("VEHICLE REPAIRED IN PLACE")
	elif app_state == AppState.MENU or app_state == AppState.MAP_SELECT or app_state == AppState.VEHICLE_SELECT:
		cam_orbit_yaw += delta * 0.14

	if _hud_toast_timer > 0.0:
		_hud_toast_timer -= delta
		if _hud_toast_timer <= 0.0 and hud_toast_panel != null:
			hud_toast_panel.visible = false
	if not _status_feed_extras.is_empty():
		var ei := _status_feed_extras.size() - 1
		while ei >= 0:
			var entry: Dictionary = _status_feed_extras[ei]
			entry["timer"] = float(entry["timer"]) - delta
			if float(entry["timer"]) <= 0.0:
				var ep: Control = entry.get("panel", null)
				if is_instance_valid(ep):
					ep.queue_free()
				_status_feed_extras.remove_at(ei)
			ei -= 1

	_update_camera(delta)
	if app_state == AppState.PLAYING:
		_update_walk_interactive_handles()
	elif walk_handles_layer != null:
		for hb in _walk_handle_buttons:
			if is_instance_valid(hb):
				hb.visible = false
	_update_road_headlights()
	_update_other_headlights()
	_update_dynamic_reflections(delta)
	_update_mirrors(delta)
	cabin_items.tick()
	car_gadgets.tick(delta)
	_update_tether_and_grab_visuals()
	_update_terrain_chunk_lod(false)

	last_frame_time_ms = float(Time.get_ticks_usec() - frame_t0) * 0.001
	_prof_frame_ms = lerpf(_prof_frame_ms, clampf(delta * 1000.0, 0.1, 200.0), 0.15)

	if hud_root.visible:
		var hud_t0 := Time.get_ticks_usec()
		var t: Dictionary = sim_node.get_telemetry_dict()
		var total_wait := float(t.get("worker_wait_total_ms", 0.0))
		if profiling:
			_prof_telemetry_ms = lerpf(_prof_telemetry_ms, (Time.get_ticks_usec() - hud_t0) * 0.001, 0.2)
			_prof_wait_ms = lerpf(_prof_wait_ms, maxf(0.0, total_wait - _prof_wait_total), 0.2)
		_prof_wait_total = total_wait
		var fps := Engine.get_frames_per_second()
		var vname := str(t.get("name", "Vehicle"))
		var spd := float(t.get("speed_kmh", 0.0))
		var rpm := float(t.get("rpm", 0.0))
		var gear := str(t.get("gear_str", "N"))
		if bool(t.get("low_range", false)):
			gear += Loc.t("L", "П")
		var def_b := int(t.get("deformed_beams", 0))
		var brk_b := int(t.get("broken_beams", 0))
		is_reverse_engaged = (int(t.get("gear", 0)) < 0)
		_hud_frame_counter += 1
		var hud_changed: bool = (absf(spd - _last_hud_spd) > 0.20 or absf(rpm - _last_hud_rpm) > 14.0 or gear != _last_hud_gear)
		if hud_changed or (_hud_frame_counter % 4 == 0):
			_last_hud_spd = spd
			_last_hud_rpm = rpm
			_last_hud_gear = gear
			var brake_on := bool(t.get("parking_brake", false))
			var signals := int(t.get("blinker_mode", 0)) if bool(t.get("blinker_phase", false)) else 0
			var hl_mode := int(t.get("headlight_mode", 0))
			var fog_on := bool(t.get("fog_lights", false))
			var bcn_on := bool(t.get("beacons", false))
			var eng_temp := float(t.get("engine_temp_c", 82.0))
			var fuel_lvl := float(t.get("fuel_level", 1.0))
			var batt_chg := float(t.get("battery_charge", 1.0))
			var batt_v := float(t.get("battery_voltage", 12.6))
			var batt_dead := bool(t.get("battery_dead", false))
			var oil_low := bool(t.get("oil_pressure_low", false))
			var eng_szd := bool(t.get("engine_seized", false))
			var is_ice := bool(t.get("has_ice_engine", true))
			var has_eng_v := bool(t.get("has_engine", true))
			var has_batt_v := bool(t.get("has_battery", true))
			_last_has_light_power = bool(t.get("has_light_power", true))
			gauge_cluster.set_indicators(brake_on, signals, hl_mode, fog_on, bcn_on)
			gauge_cluster.set_engine_vitals(eng_temp, fuel_lvl, oil_low, eng_szd, is_ice, batt_chg, batt_v, batt_dead, has_eng_v, has_batt_v, _last_has_light_power)
			gauge_cluster.set_values(spd, rpm, gear)
			if dash_viewport.render_target_update_mode != SubViewport.UPDATE_DISABLED:
				dash_gauges.set_indicators(brake_on, signals, hl_mode, fog_on, bcn_on)
				dash_gauges.set_engine_vitals(eng_temp, fuel_lvl, oil_low, eng_szd, is_ice, batt_chg, batt_v, batt_dead, has_eng_v, has_batt_v, _last_has_light_power)
				dash_gauges.set_values(spd, rpm, gear)
		# Drain physical fuel-tank explosion events (local + multiplayer) & engine seizure audio
		var exp_evts: Array = sim_node.drain_explosion_events()
		for ev in exp_evts:
			var epos: Vector3 = ev.get("pos", Vector3.ZERO)
			var erad: float = float(ev.get("radius", 6.0))
			var eai: int = int(ev.get("actor_idx", sim_node.get_active_vehicle_index()))
			tire_effects.spawn_explosion_burst(epos, erad, eai)
			_spawn_explosion_fx(epos, true)
			vehicle_audio.play_explosion(1.0)
		var brake_ev: int = sim_node.pop_brake_fail_event() if sim_node.has_method("pop_brake_fail_event") else 0
		if brake_ev == 1:
			_show_hud_toast(Loc.t("BRAKE LINE RUPTURED — FLUID LEAKING!", "ПРОБИТА ТОРМОЗНАЯ МАГИСТРАЛЬ — УТЕЧКА ЖИДКОСТИ!"), 3.2)
		elif brake_ev == 2:
			_show_hud_toast(Loc.t("TOTAL BRAKE FAILURE (0%) — USE HANDBRAKE / ENGINE!", "ПОЛНЫЙ ОТКАЗ ТОРМОЗОВ (0%) — РУЧНИК ИЛИ ДВИГАТЕЛЬ!"), 3.8)
		elif brake_ev == 3:
			_show_hud_toast(Loc.t("BRAKE CIRCUIT LOST — 50% BRAKING LEFT!", "ОТКАЗАЛ КОНТУР ТОРМОЗОВ — ОСТАЛОСЬ 50%!"), 3.4)
		elif brake_ev == 4:
			_show_hud_toast(Loc.t("BRAKE DISCS WARPED — PULSATING BRAKES!", "ТОРМОЗНЫЕ ДИСКИ ПОВЕЛО — БИЕНИЕ ПРИ ТОРМОЖЕНИИ!"), 3.2)
		elif brake_ev == 5:
			_show_hud_toast(Loc.t("BRAKE DISC CRACKED — BRAKE LOST!", "ТРЕСНУЛ ТОРМОЗНОЙ ДИСК — ТОРМОЗ НЕ ДЕРЖИТ!"), 3.6)
		var batt_ev: int = sim_node.pop_battery_event() if sim_node.has_method("pop_battery_event") else 0
		if batt_ev == 1:
			_show_hud_toast(Loc.t("LOW BATTERY — DIM LIGHTS & SLOW CRANK", "НИЗКИЙ ЗАРЯД АКБ — ТУСКЛЫЙ СВЕТ И СЛАБЫЙ СТАРТЕР"), 3.0)
		elif batt_ev == 2:
			_show_hud_toast(Loc.t("BATTERY DEAD — NO ELECTRICS / STARTER!", "АККУМУЛЯТОР РАЗРЯЖЕН — НЕТ ЭЛЕКТРИКИ И СТАРТЕРА!"), 3.4)
		elif batt_ev == 3:
			_show_hud_toast(Loc.t("BATTERY SHORTED IN WATER!", "КОРОТКОЕ ЗАМЫКАНИЕ АКБ В ВОДЕ!"), 3.6)
		elif batt_ev == 4:
			_show_hud_toast(Loc.t("BATTERY CHARGED (100%)", "АККУМУЛЯТОР ЗАРЯЖЕН (100%)"), 2.2)
		elif batt_ev == 5:
			_show_hud_toast(Loc.t("EV BATTERY OVERHEATING — POWER THROTTLED (SLOW DOWN)", "ПЕРЕГРЕВ АКБ — МОЩНОСТЬ ОГРАНИЧЕНА (СБРОСЬТЕ СКОРОСТЬ)"), 3.4)
		elif batt_ev == 6:
			_show_hud_toast(Loc.t("EV BATTERY CRITICAL OVERHEAT — BMS THERMAL CUTOFF!", "КРИТИЧЕСКИЙ ПЕРЕГРЕВ АКБ — ЗАЩИТА BMS ОТКЛЮЧИЛА ПРИВОД!"), 4.0)
		elif batt_ev == 7:
			_show_hud_toast(Loc.t("EV BATTERY COOLED — POWER RESTORED", "АКБ ОСТЫЛ — МОЩНОСТЬ ВОССТАНОВЛЕНА"), 2.6)
		var clutch_ev: int = sim_node.pop_clutch_event() if sim_node.has_method("pop_clutch_event") else 0
		if clutch_ev == 1:
			_show_hud_toast(Loc.t("CLUTCH OVERHEATING — SLIPPING!", "ПЕРЕГРЕВ СЦЕПЛЕНИЯ — ПРОБУКСОВКА!"), 2.8)
		elif clutch_ev == 2:
			_show_hud_toast(Loc.t("CLUTCH BURNED — REDUCED GRIP!", "СЦЕПЛЕНИЕ ПОДГОРЕЛО — СНИЖЕНА ТЯГА!"), 3.2)
		var oil_ev: int = sim_node.pop_oil_event() if sim_node.has_method("pop_oil_event") else 0
		if oil_ev == 1:
			_show_hud_toast(Loc.t("OIL BURNING — WORN PISTON RINGS (BLUE SMOKE)", "МАСЛОЖОР — ИЗНОС КОЛЕЦ (СИЗЫЙ ДЫМ)"), 3.2)
		elif oil_ev == 2:
			_show_hud_toast(Loc.t("BLOWN HEAD GASKET — WHITE EXHAUST STEAM!", "ПРОБОЙ ПРОКЛАДКИ ГБЦ — БЕЛЫЙ ПАР И ПЕРЕГРЕВ!"), 3.6)
		elif oil_ev == 3:
			_show_hud_toast(Loc.t("ENGINE RUNAWAY! KEY WON'T STOP — STALL IT WITH GEAR & BRAKE!", "РАЗНОС ДВИГАТЕЛЯ! ЗАЖИГАНИЕ НЕ ГЛУШИТ — ЗАДУШИТЕ ПЕРЕДАЧЕЙ И ТОРМОЗОМ!"), 4.5)
		elif oil_ev == 4:
			_show_hud_toast(Loc.t("ENGINE RUNAWAY STOPPED UNDER LOAD!", "РАЗНОС ДВИГАТЕЛЯ ОСТАНОВЛЕН НАГРУЗКОЙ!"), 3.2)
		var flood_ev: int = sim_node.pop_flood_event() if sim_node.has_method("pop_flood_event") else 0
		var cold_ev: int = sim_node.pop_cold_start_event() if sim_node.has_method("pop_cold_start_event") else 0
		if cold_ev != 0:
			var blk_t := roundi(float(t.get("engine_temp_c", 22.0)))
			if cold_ev == 1:
				_show_hud_toast(Loc.t("COLD START (%+d°C)..." % blk_t, "ХОЛОДНЫЙ ЗАПУСК (%+d°C)..." % blk_t), 2.2)
			elif cold_ev == 2:
				_show_hud_toast(Loc.t("FAILED TO CATCH — TRY AGAIN (LIGHT THROTTLE HELPS)", "НЕ ЗАВЕЛАСЬ — ПОПРОБУЙТЕ СНОВА (ЧУТЬ ГАЗА)"), 2.8)
				_refresh_vehicle_panel()
			elif cold_ev == 3:
				_show_hud_toast(Loc.t("ENGINE CAUGHT • WARMING UP (%+d°C)" % blk_t, "ДВИГАТЕЛЬ ЗАВЁЛСЯ • ПРОГРЕВ (%+d°C)" % blk_t), 2.4)
				_refresh_vehicle_panel()
		if sim_node.pop_engine_seize_event():
			vehicle_audio.play_engine_seize()
			if flood_ev != 2:
				_show_hud_toast("ENGINE SEIZED!")
		_update_flood_hud(t, flood_ev, delta)
		var fire_int := float(t.get("fire_intensity", 0.0))
		vehicle_audio.update_fire_audio(fire_int)
		vehicle_audio.update_brake_steam_audio(float(t.get("brake_steam", 0.0)))
		_update_extra_hud_widgets(t, delta)
		if _photo_flash_timer > 0.0 and photo_flash_rect != null:
			_photo_flash_timer = maxf(0.0, _photo_flash_timer - delta)
			photo_flash_rect.color.a = clampf(_photo_flash_timer / 0.28, 0.0, 1.0) * 0.85
			photo_flash_rect.visible = _photo_flash_timer > 0.005
		_sync_lod_to_view()
		var in_cabin := _in_cabin_view()
		var active_ai := sim_node.get_active_vehicle_index()
		var open_cockpit := _is_open_cockpit_actor(active_ai)
		var closed_cabin := in_cabin and not open_cockpit
		vehicle_audio.update_from_telemetry(t, time_scale, delta, closed_cabin)
		# Dynamic 3D Acoustics: closed-cabin muffling only for enclosed cars; open motorcycles stay full-range in all look angles!
		var cam_d := camera.global_position.distance_to(sim_node.get_vehicle_position()) if camera != null else 5.0
		_last_cam_dist = cam_d
		var open_door_frac := sim_node.get_door_open_fraction_for(active_ai, true) if closed_cabin else 0.0
		vehicle_audio.acoustics_enabled = audio_acoustics_enabled
		vehicle_audio.update_acoustics(closed_cabin, _last_fpv_window_open, open_door_frac, cam_d, delta)
		var radio_pwr := (not bool(t.get("exploded", false))) and (bool(t.get("has_light_power", true)) or not bool(t.get("has_battery", true)))
		if _horn_key_held and not radio_pwr:
			_release_horn()
		if radio != null:
			if radio.has_tracks():
				var radio_door := open_door_frac if closed_cabin else sim_node.get_door_open_fraction_for(active_ai, false)
				var sub_ratio := float(t.get("submerged_ratio", 0.0))
				radio.feed(delta, sim_node.get_vehicle_position(), closed_cabin, radio_door, open_cockpit, radio_pwr, sub_ratio)
			elif radio.has_method("set_vehicle_power"):
				radio.set_vehicle_power(radio_pwr)
			if sim_node.has_method("set_radio_load_for"):
				if _last_radio_load_actor >= 0 and _last_radio_load_actor != active_ai:
					sim_node.set_radio_load_for(_last_radio_load_actor, false)
				var drawing: bool = radio.is_actively_drawing_power() if radio.has_method("is_actively_drawing_power") else radio.is_playing()
				sim_node.set_radio_load_for(active_ai, drawing)
				_last_radio_load_actor = active_ai
		# Detect new physical tyre punctures / blowouts!
		var p_evts := int(t.get("puncture_event_count", 0))
		if p_evts > _last_puncture_events:
			_last_puncture_events = p_evts
			var p_wheel := int(t.get("last_punctured_wheel", -1))
			if p_wheel >= 0:
				vehicle_audio.play_tyre_puncture()
				replay.record_sound(&"puncture", sim_node.get_active_vehicle_index())
				_show_hud_toast(Loc.rf("ПРОКОЛ ШИНЫ! Колесо #%d" if language_code == "ru" else "TYRE PUNCTURE! Wheel #%d") % (p_wheel + 1), 2.6)
			if tyres_panel != null and tyres_panel.visible:
				_refresh_tyres_panel()
		elif p_evts < _last_puncture_events:
			_last_puncture_events = p_evts
		if tyres_panel != null and tyres_panel.visible and (_hud_frame_counter % 8 == 0):
			_refresh_tyres_panel()
		if faults_panel != null and faults_panel.visible and (_hud_frame_counter % 8 == 0):
			_refresh_faults_panel()
		if _hud_frame_counter % 10 == 0:
			_update_gas_station_proximity()
		if gamepad_rumble:
			var gp_id := _get_gamepad_device_id()
			if gp_id >= 0:
				var slip_v := float(t.get("wheel_slip", 0.0))
				if brk_b > _last_impact_broken:
					Input.start_joy_vibration(gp_id, 0.55, 0.75, 0.16)
				elif slip_v > 5.0:
					Input.start_joy_vibration(gp_id, clampf((slip_v - 4.5) * 0.08, 0.08, 0.35), 0.0, 0.08)
		_last_impact_broken = brk_b
		if vehicle_panel.visible and (_hud_frame_counter % 4 == 0):
			_refresh_vehicle_panel()
		_damage_poll_counter += 1
		if _damage_poll_counter >= 6:
			_damage_poll_counter = 0
			damage_diagram.set_damage_zones(sim_node.get_damage_zones())
			_update_status_pill_display(vname, fps, def_b, brk_b)
			_update_xray_telemetry_hud()
			if profiler_panel != null:
				var show_prof := (profiler_overlay_enabled or developer_mode) and (not photo_mode_active)
				profiler_panel.visible = show_prof
				var vp := get_viewport()
				if show_prof and profiler_label != null:
					var dc := int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME))
					var objs := int(Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME))
					var prims := Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME) / 1000.0
					var gpu_ms := 0.0
					var rcpu_ms := 0.0
					var vp_w := 0
					var vp_h := 0
					var r_sc := 1.0
					if vp != null:
						var vrid := vp.get_viewport_rid()
						gpu_ms = RenderingServer.viewport_get_measured_render_time_gpu(vrid)
						rcpu_ms = RenderingServer.viewport_get_measured_render_time_cpu(vrid) + RenderingServer.get_frame_setup_time_cpu()
						vp_w = int(vp.size.x)
						vp_h = int(vp.size.y)
						r_sc = vp.scaling_3d_scale
					var shd_str := "OFF"
					if sun_light != null and sun_light.shadow_enabled:
						shd_str = "ORTH" if sun_light.directional_shadow_mode == DirectionalLight3D.SHADOW_ORTHOGONAL else ("4SPL" if sun_light.directional_shadow_mode == DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS else "2SPL")
					var glow_i := 1 if (world_env != null and world_env.environment != null and world_env.environment.glow_enabled) else 0
					var p_names: PackedStringArray = PackedStringArray(["VL", "LOW", "MED", "HI", "CST"])
					var p_lbl: String = p_names[clampi(gfx_preset, 0, 4)]
					var hz := int(t.get("physics_hz", 2000))
					var mode := "FULL"
					var reason := ""
					var main_ms := last_frame_time_ms + _prof_hud_ms
					profiler_label.text = ("Frame %.1f ms | CPU %.1f • GPU %.1f • RCPU %.1f | Vis %.1f • FX %.1f • HUD %.1f\n" +
						"%s %d Hz • %d steps • %.2f ms | Wait %.2f ms • Sleep %d%s\n" +
						"Traffic %.2f • Missions %.2f • HUD data %.2f • Snow %.2f ms | Grid %.2f + upload %.2f ms\n" +
						"%d DC • %.0fK tris • %d obj | %dx%d %.0f%% • %s • Shd %s • Ref %d • Mir %d • Glow %d • Lim %d%s") % [
						_prof_frame_ms, main_ms, gpu_ms, rcpu_ms, _prof_vis_ms, _prof_fx_ms, _prof_hud_ms,
						mode, hz, int(t.substeps), _prof_phys_ms, _prof_wait_ms, int(t.parked_sleeping), reason,
						_prof_traffic_ms, _prof_mission_ms, _prof_telemetry_ms, _prof_snow_ms, _winter.grid_ms, _winter.upload_ms,
						dc, prims, objs, vp_w, vp_h, r_sc * 100.0, p_lbl, shd_str, reflections_quality, mirrors_quality, glow_i, frame_limit,
						" • AUTO 30" if _gpu_relief else ""
					]
		_prof_hud_ms = lerpf(_prof_hud_ms, float(Time.get_ticks_usec() - hud_t0) * 0.001, 0.25)

	# Snapshot minimap actors BEFORE launching async physics worker so SurveyMap._draw()
	# never calls sync_step() and stalls the main thread mid-frame!
	if survey_map != null and survey_map.visible:
		survey_map.update_snapshot(sim_node)

	# Must stay the last simulation call of the frame (any later call would wait for the worker).
	if _pending_sim_dt >= 0.0:
		sim_node.step_simulation_async(_pending_sim_dt)
		_pending_sim_dt = -1.0

func _queue_sim_step(dt: float) -> void:
	if async_physics and sim_node.has_method("step_simulation_async"):
		_pending_sim_dt = dt
	else:
		sim_node.step_simulation(dt)

func _phys_step_ms(inline_us: int) -> float:
	if async_physics:
		return float(sim_node.get_physics_step_time_ms())
	return float(inline_us) * 0.001

# ----------------------------------------------------------------------------
# Build 11 Systems: Road Headlights (SpotLight3D), Node Grabber, Tow Ropes/Ties
# ----------------------------------------------------------------------------
## Cargo ties of one vehicle (the active one or a trailer it tows): attach / release with a toast.
func toggle_cargo_ties(owner: int, crane: bool) -> void:
	var res: int = sim_node.toggle_ties_for(owner, -1)
	if res > 0:
		_show_hud_toast((Loc.rf("СТРОПЫ ЗАЦЕПЛЕНЫ (%d)") if crane else Loc.rf("ГРУЗ ЗАКРЕПЛЁН: СТЯЖЕК %d")) % res)
	elif res < 0:
		_show_hud_toast(Loc.rf("СТРОПЫ ОТЦЕПЛЕНЫ") if crane else Loc.rf("СТЯЖКИ СНЯТЫ"))
	else:
		_show_hud_toast(Loc.rf("НЕТ ГРУЗА В ЗОНЕ СТРОП") if crane else Loc.rf("НА ПЛАТФОРМЕ НЕТ ГРУЗА ДЛЯ СТЯЖЕК"))
	_update_commands_panel_live()

func _trigger_ties_or_slings() -> bool:
	if sim_node == null:
		return false
	# The active vehicle has no ties of its own: the O key works the ties of the trailer it tows.
	var act_ai: int = sim_node.get_active_vehicle_index()
	if int(sim_node.get_tie_status_for(act_ai).get("total", 0)) <= 0:
		for co in sim_node.get_coupled_actors(act_ai):
			var cst: Dictionary = sim_node.get_tie_status_for(int(co))
			if int(cst.get("total", 0)) > 0:
				toggle_cargo_ties(int(co), bool(cst.get("shared_root", false)))
				return true
	var ties_res: int = sim_node.toggle_ties(-1)
	if ties_res > 0:
		_show_hud_toast("SLINGS ATTACHED (%d)" % ties_res)
		_update_commands_panel_live()
		return true
	elif ties_res < 0:
		_show_hud_toast("SLINGS RELEASED")
		_update_commands_panel_live()
		return true
	if sim_node.has_method("get_tie_status"):
		var st: Dictionary = sim_node.get_tie_status()
		if int(st.get("total", 0)) > 0:
			_show_hud_toast("NO TARGET WITHIN SLING REACH")
			return true
	return false

func _trigger_hooks_or_ropes(always_toast_empty: bool = true) -> bool:
	if sim_node == null or not sim_node.has_method("get_hook_infos"):
		return false
	var hooks: Array = sim_node.get_hook_infos()
	var has_crane_hook := false
	for hi in hooks:
		if bool(hi.get("is_crane_hook", false)):
			has_crane_hook = true
			break
	# On cranes that attach cargo via RoR `ties` slings (e.g. Terex-RT-130), prefer slings on L/O!
	var tie_st: Dictionary = sim_node.get_tie_status() if sim_node.has_method("get_tie_status") else {}
	var has_crane_ties := bool(tie_st.get("is_crane_ties", false)) and int(tie_st.get("total", 0)) > 0
	if has_crane_ties and not has_crane_hook:
		return _trigger_ties_or_slings()
	if not hooks.is_empty():
		var res: int = sim_node.toggle_hooks(-1)
		if res > 0:
			_show_hud_toast("HOOK LOCKED (%d)" % res if res > 1 else "HOOK LOCKED")
			_update_commands_panel_live()
			return true
		elif res < 0:
			_show_hud_toast("HOOK RELEASED")
			_update_commands_panel_live()
			return true
	if has_crane_ties:
		return _trigger_ties_or_slings()
	if always_toast_empty or has_crane_hook:
		_show_hud_toast("NO TARGET NEAR HOOK (MOVE CLOSER & PRESS L)")
		return true
	return false

func _trigger_tow_or_ties() -> void:
	if sim_node == null:
		return
	var ties_res: int = sim_node.toggle_ties(-1)
	if ties_res != 0:
		_show_hud_toast("SLINGS ATTACHED (%d)" % ties_res if ties_res > 0 else "SLINGS RELEASED")
		_update_commands_panel_live()
		return
	if sim_node.has_method("get_hook_infos"):
		var hooks: Array = sim_node.get_hook_infos()
		var has_crane_hook := false
		for hi in hooks:
			if bool(hi.get("is_crane_hook", false)):
				has_crane_hook = true
				break
		if has_crane_hook:
			_trigger_hooks_or_ropes(true)
			return
	var lg_res: int = sim_node.toggle_lockgroups(-1)
	if lg_res != 0:
		_show_hud_toast("LOCKGROUPS LOCKED (%d)" % lg_res if lg_res > 0 else "LOCKGROUPS RELEASED")
		return
	var prev_tethers: Array = sim_node.get_active_tethers()
	var res: int = sim_node.toggle_quick_tow_rope()
	if res > 0:
		_tow_marker_flash_timer = 3.8
		var t_inf: Dictionary = sim_node.get_tow_anchor_infos() if sim_node.has_method("get_tow_anchor_infos") else {}
		if bool(t_inf.get("attached", false)):
			var ea: String = Loc.t("Rear", "Зад") if bool(t_inf.get("active_is_rear", false)) else Loc.t("Front", "Перед")
			var eb: String = Loc.t("Rear", "Зад") if bool(t_inf.get("target_is_rear", false)) else Loc.t("Front", "Перед")
			_show_hud_toast((Loc.t("TOW ROPE: %s - %s", "ТРОС ЗАКРЕПЛЁН: %s — %s")) % [ea, eb])
		else:
			_show_hud_toast("TOW ROPE ATTACHED")
		if mp_client != null and mp_client.in_room:
			var cur_tethers: Array = sim_node.get_active_tethers()
			for td in cur_tethers:
				if int(td.get("id", -1)) == res:
					var target_actor := int(td.get("actor_b", -1))
					var target_pid: int = mp_client.find_peer_id_for_actor(target_actor)
					if target_pid > 0:
						mp_client.send_tether_update("attach", target_pid, int(td.get("node_a", 0)), int(td.get("node_b", 0)), float(td.get("rest_len", -1.0)), 0)
					break
	elif res < 0:
		_tow_marker_flash_timer = 1.6
		_show_hud_toast("TOW ROPE DETACHED")
		if mp_client != null and mp_client.in_room:
			for td in prev_tethers:
				var target_pid: int = mp_client.find_peer_id_for_actor(int(td.get("actor_b", -1)))
				if target_pid <= 0:
					target_pid = mp_client.find_peer_id_for_actor(int(td.get("actor_a", -1)))
				if target_pid > 0:
					mp_client.send_tether_update("detach", target_pid, 0, 0, 0.0, 0)
	else:
		_show_hud_toast("NO NEARBY VEHICLE FOR TOW ROPE (<18m)")

func _is_node_grab_overlay_active() -> bool:
	return (app_state == AppState.PLAYING) and (not photo_mode_active) and (
		node_grab_mode or _grab_active or _grab_ctrl_override or Input.is_key_pressed(KEY_CTRL)
	)

func adjust_node_grab_strength(delta_pct: int) -> void:
	_grab_strength_pct = clampi(_grab_strength_pct + delta_pct, 10, 300)
	if _grab_active and sim_node != null:
		var info: Dictionary = sim_node.get_node_grab_info()
		var tpos: Vector3 = info.get("target_pos", Vector3.ZERO)
		sim_node.set_node_grab(_grab_actor_idx, _grab_node_idx, tpos, float(_grab_strength_pct) / 100.0)
	_update_node_grab_hud_pill()

func _update_node_grab_hud_pill() -> void:
	var show_pill := _is_node_grab_overlay_active()
	if not show_pill:
		if _grab_hud_pill != null:
			_grab_hud_pill.visible = false
		return
	if _grab_hud_pill == null and hud_root != null:
		_grab_hud_pill = PanelContainer.new()
		_grab_hud_pill.name = "NodeGrabStrengthPill"
		_grab_hud_pill.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_grab_hud_pill.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		# Clean minimalist matte card placed in top-center status feed
		RixofUI.style_panel(_grab_hud_pill, RixofUI.graphite(0.88), 12, 14, 7)
		_grab_hud_lbl = Label.new()
		_grab_hud_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_grab_hud_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		_grab_hud_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_grab_hud_lbl.add_theme_font_size_override("font_size", 12)
		_grab_hud_lbl.add_theme_color_override("font_color", Color(0.94, 0.96, 0.99, 0.96))
		_grab_hud_pill.add_child(_grab_hud_lbl)
		if _status_feed_box != null:
			_status_feed_box.add_child(_grab_hud_pill)
			_status_feed_box.move_child(_grab_hud_pill, 0)
		else:
			_grab_hud_pill.set_anchors_preset(Control.PRESET_TOP_LEFT)
			_grab_hud_pill.offset_left = 10.0
			_grab_hud_pill.offset_top = 266.0
			hud_root.add_child(_grab_hud_pill)
	if _grab_hud_pill != null and _grab_hud_lbl != null:
		if _grab_active:
			_grab_hud_lbl.text = (
				"Захват узла  •  Сила: %d%%\nКолесо: сила  •  Shift+колесо: дистанция  •  СКМ: закрепить"
				if language_code == "ru"
				else "Node Grab  •  Force: %d%%\nWheel: Force  •  Shift+Wheel: Dist  •  MMB: Pin"
			) % _grab_strength_pct
		else:
			_grab_hud_lbl.text = (
				"Захват узлов  •  Сила: %d%%\nЛКМ: тянуть узел  •  Колесо: сила"
				if language_code == "ru"
				else "Node Grab  •  Force: %d%%\nLMB: Pull Node  •  Wheel: Force"
			) % _grab_strength_pct
		_grab_hud_pill.visible = true

func _begin_node_grab(screen_pos: Vector2, touch_id: int) -> bool:
	if camera == null or sim_node == null:
		return false
	var ray_o := camera.project_ray_origin(screen_pos)
	var ray_d := camera.project_ray_normal(screen_pos)
	var hit: Dictionary = sim_node.pick_nearest_node(ray_o, ray_d, 45.0)
	if not bool(hit.get("found", false)):
		return false
	_grab_active = true
	_grab_actor_idx = int(hit.get("actor_idx", -1))
	_grab_node_idx = int(hit.get("node_idx", -1))
	var npos: Vector3 = hit.get("pos", Vector3.ZERO)
	_grab_dist = clampf(ray_o.distance_to(npos), 1.5, 35.0)
	_grab_touch_id = touch_id
	sim_node.set_node_grab(_grab_actor_idx, _grab_node_idx, npos, float(_grab_strength_pct) / 100.0)
	_update_node_grab_hud_pill()
	return true

func _update_node_grab_pos(screen_pos: Vector2) -> void:
	if not _grab_active or camera == null or sim_node == null:
		return
	var ray_o := camera.project_ray_origin(screen_pos)
	var ray_d := camera.project_ray_normal(screen_pos)
	var target_pos := ray_o + ray_d * _grab_dist
	sim_node.set_node_grab(_grab_actor_idx, _grab_node_idx, target_pos, float(_grab_strength_pct) / 100.0)

func _end_node_grab() -> void:
	_grab_active = false
	_grab_actor_idx = -1
	_grab_node_idx = -1
	_grab_touch_id = -999
	if sim_node != null:
		sim_node.clear_node_grab()
	_update_node_grab_hud_pill()

func _pin_current_grab_node() -> void:
	if not _grab_active or sim_node == null:
		return
	var info: Dictionary = sim_node.get_node_grab_info()
	var tpos: Vector3 = info.get("target_pos", Vector3.ZERO)
	var tid: int = sim_node.add_world_pin_tether(_grab_actor_idx, _grab_node_idx, tpos)
	_end_node_grab()
	if tid > 0:
		_show_hud_toast("NODE PINNED TO WORLD")

func _ensure_headlight_spots() -> void:
	if _headlight_spots.size() >= 4:
		return
	for i in range(_headlight_spots.size(), 4):
		var sp := SpotLight3D.new()
		sp.name = "RoadHeadlightSpot_%d" % i
		sp.shadow_enabled = false # Shadowless -> zero extra shadow pass cost!
		sp.light_color = Color(1.0, 0.96, 0.86)
		sp.light_energy = 5.0
		sp.spot_range = 64.0
		sp.spot_angle = 36.0
		sp.spot_angle_attenuation = 1.4
		sp.spot_attenuation = 1.25
		sp.visible = false
		add_child(sp)
		_headlight_spots.append(sp)

# Road beams for the other vehicles in the scene: one shadowless spot per vehicle (centred between
# its headlights), only at dusk/night and only for the nearest few, so the cost stays flat on phones.
func _update_other_headlights() -> void:
	var max_spots := 2 if OS.get_name() in ["Android", "iOS"] else 4
	var cands: Array = []
	if sim_node != null and light_dynamic_headlights and time_of_day != 0 and (app_state == AppState.PLAYING or replay.active):
		var cam := get_viewport().get_camera_3d()
		var cam_pos := cam.global_position if cam != null else Vector3.ZERO
		var active_idx := view_actor()
		for vi in range(int(sim_node.get_vehicle_count())):
			if vi == active_idx:
				continue
			var beams: Dictionary = sim_node.get_headlight_beams_for(vi)
			var xfs: Array = beams.transforms
			if xfs.is_empty():
				continue
			var p := Vector3.ZERO
			var n := mini(2, xfs.size())
			var clarity := 0.0
			for k in range(n):
				p += (xfs[k] as Transform3D).origin
				clarity += beams.clarity[k] / n
			p /= float(n)
			var d2 := p.distance_squared_to(cam_pos)
			if d2 > 160.0 * 160.0:
				continue
			cands.append([d2, p, (xfs[0] as Transform3D).basis, clarity])
	cands.sort_custom(func(a: Array, b: Array) -> bool: return float(a[0]) < float(b[0]))
	while _other_headlight_spots.size() < mini(max_spots, cands.size()):
		var sp := SpotLight3D.new()
		sp.name = "OtherHeadlightSpot_%d" % _other_headlight_spots.size()
		sp.shadow_enabled = false
		sp.light_color = Color(1.0, 0.95, 0.84)
		sp.spot_angle = 42.0
		sp.spot_angle_attenuation = 1.4
		sp.spot_attenuation = 1.25
		add_child(sp)
		_other_headlight_spots.append(sp)
	var energy := maxf(6.5, LIGHTING.headlight_energy(_tod_weights))
	for i in range(_other_headlight_spots.size()):
		var sp := _other_headlight_spots[i]
		if i >= cands.size() or i >= max_spots:
			sp.visible = false
			continue
		var b: Basis = cands[i][2]
		var fwd := -b.z.normalized()
		var up := b.y.normalized()
		var pos: Vector3 = cands[i][1] + fwd * 0.12
		sp.visible = true
		# Two lamps merged into one light: roughly double energy, a bit wider.
		sp.light_energy = energy * 1.6 * cands[i][3]
		sp.spot_range = 64.0 * lerpf(0.6, 1.0, cands[i][3])
		sp.global_position = pos
		sp.look_at(pos + (fwd - up * 0.13).normalized() * 18.0, up)

func _update_road_headlights() -> void:
	if sim_node == null or sim_node.get_vehicle_count() <= 0:
		for sp in _headlight_spots:
			if is_instance_valid(sp): sp.visible = false
		return
	var active_idx := view_actor()
	var lst: Dictionary = sim_node.get_light_state_for(active_idx)
	var hl_mode: int = int(lst.get("headlight_mode", 1 if bool(lst.get("headlights", false)) else 0))
	var hl_modes: int = int(lst.get("headlight_modes", 2))
	var single_hl: bool = (hl_modes <= 1 and hl_mode >= 1)
	var fog_on: bool = bool(lst.get("fog_lights", false))
	var beam_active: bool = (hl_mode > 0 or fog_on) and light_dynamic_headlights
	if not beam_active:
		for sp in _headlight_spots:
			if is_instance_valid(sp): sp.visible = false
		return
	_ensure_headlight_spots()
	var base_energy := LIGHTING.headlight_energy(_tod_weights) * clampf(float(lst.get("battery_voltage_scale", 1.0)), 0.0, 1.0)
	var energy := base_energy * (1.50 if hl_mode >= 2 else (1.22 if single_hl else (1.0 if hl_mode == 1 else 0.72)))
	if fog_on and hl_mode >= 1:
		energy *= 1.15
	var sp_range := 112.0 if hl_mode >= 2 else (84.0 if single_hl else (64.0 if hl_mode == 1 else 36.0))
	var sp_angle := 44.0 if (hl_mode >= 2 or fog_on) else (40.0 if single_hl else 36.0)
	var sp_col := Color(0.95, 0.97, 1.0) if hl_mode >= 2 else (Color(1.0, 0.91, 0.72) if (fog_on and hl_mode == 0) else Color(1.0, 0.96, 0.86))
	var beams: Dictionary = sim_node.get_headlight_beams_for(active_idx)
	var hl_xforms: Array = beams.transforms
	var frame: Basis = (hl_xforms[0] as Transform3D).basis if not hl_xforms.is_empty() else Basis.IDENTITY
	var fwd := -frame.z.normalized()
	var up := frame.y.normalized()
	var aim_pitch := 0.05 if hl_mode >= 2 else (0.09 if single_hl else (0.20 if (fog_on and hl_mode == 0) else 0.13))
	var aim_dir := (fwd - up * aim_pitch).normalized()
	var positions: Array[Vector3] = []
	for xf in hl_xforms:
		if xf is Transform3D and positions.size() < 4:
			positions.append((xf as Transform3D).origin + fwd * 0.12)
	var aux_scale := 0.68 if positions.size() > 2 else 1.0
	for i in range(_headlight_spots.size()):
		var sp := _headlight_spots[i]
		if i >= positions.size():
			sp.visible = false
			continue
		var is_aux := (i >= 2)
		sp.visible = true
		# Mud and snow on the lens: a weaker and shorter beam, never none.
		var clarity: float = beams.clarity[i]
		sp.light_energy = energy * (0.62 if is_aux else aux_scale) * clarity
		sp.light_color = Color(0.95, 0.98, 1.0) if (is_aux and hl_mode >= 2) else sp_col
		sp.spot_range = sp_range * (1.15 if (is_aux and hl_mode >= 2) else 1.0) * lerpf(0.6, 1.0, clarity)
		sp.spot_angle = sp_angle * (0.85 if is_aux else 1.0)
		sp.global_position = positions[i]
		sp.look_at(positions[i] + aim_dir * 18.0, up)

func _update_tether_and_grab_visuals(replay_frame: Dictionary = {}) -> void:
	if sim_node == null:
		return
	var tethers: Array = sim_node.get_active_tethers() if replay_frame.is_empty() else replay_frame.links
	var rope_cables: Array = sim_node.get_active_rope_cables() if replay_frame.is_empty() else replay_frame.cables
	var grab_info: Dictionary = sim_node.get_node_grab_info() if replay_frame.is_empty() else {}
	var has_grab := bool(grab_info.get("active", false))
	var ctrl_held := _grab_ctrl_override or Input.is_key_pressed(KEY_CTRL)
	var show_grab_nodes := (app_state == AppState.PLAYING) and (not photo_mode_active) and (ctrl_held or (node_grab_mode and node_grab_mesh_visible))
	_update_node_grab_hud_pill()

	# 1. Realistic 3D cylindrical shaded metallic cables, crane hoist wires & slings (authentic RoR look, ZERO yellow dots!)
	var has_cables := (not tethers.is_empty()) or (not rope_cables.is_empty())
	if not has_cables:
		if _cable_mesh_inst != null:
			_cable_mesh_inst.visible = false
	else:
		if _cable_mesh_inst == null:
			_cable_imm = ImmediateMesh.new()
			_cable_mesh_inst = MeshInstance3D.new()
			_cable_mesh_inst.name = "SteelCableMesh"
			_cable_mesh_inst.mesh = _cable_imm
			_cable_mesh_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			var cmat := StandardMaterial3D.new()
			cmat.vertex_color_use_as_albedo = true
			cmat.metallic = 0.65
			cmat.roughness = 0.40
			cmat.cull_mode = BaseMaterial3D.CULL_BACK
			_cable_mesh_inst.material_override = cmat
			add_child(_cable_mesh_inst)

		var cable_verts := [0]
		_cable_imm.clear_surfaces()
		var add_3d_cable := func(pa: Vector3, pb: Vector3, col: Color, rad: float) -> void:
			var seg := pb - pa
			var seg_len_sq := seg.length_squared()
			if seg_len_sq < 0.0004:
				return
			if cable_verts[0] == 0:
				_cable_imm.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
			var dir := seg / sqrt(seg_len_sq)
			var up_ref := Vector3.UP if absf(dir.y) < 0.92 else Vector3.RIGHT
			var u := dir.cross(up_ref).normalized()
			var v := dir.cross(u).normalized()
			const SIDES := 6
			for si in range(SIDES):
				var a0 := TAU * float(si) / float(SIDES)
				var a1 := TAU * float((si + 1) % SIDES) / float(SIDES)
				var n0 := u * cos(a0) + v * sin(a0)
				var n1 := u * cos(a1) + v * sin(a1)
				var p0a := pa + n0 * rad
				var p1a := pa + n1 * rad
				var p0b := pb + n0 * rad
				var p1b := pb + n1 * rad
				_cable_imm.surface_set_color(col)
				_cable_imm.surface_set_normal(n0)
				_cable_imm.surface_add_vertex(p0a)
				_cable_imm.surface_set_color(col)
				_cable_imm.surface_set_normal(n1)
				_cable_imm.surface_add_vertex(p1a)
				_cable_imm.surface_set_color(col)
				_cable_imm.surface_set_normal(n1)
				_cable_imm.surface_add_vertex(p1b)
				_cable_imm.surface_set_color(col)
				_cable_imm.surface_set_normal(n0)
				_cable_imm.surface_add_vertex(p0a)
				_cable_imm.surface_set_color(col)
				_cable_imm.surface_set_normal(n1)
				_cable_imm.surface_add_vertex(p1b)
				_cable_imm.surface_set_color(col)
				_cable_imm.surface_set_normal(n0)
				_cable_imm.surface_add_vertex(p0b)
				cable_verts[0] += 6

		for rc in rope_cables:
			var pa: Vector3 = rc.get("pos_a", Vector3.ZERO)
			var pb: Vector3 = rc.get("pos_b", Vector3.ZERO)
			var kind: int = int(rc.get("kind", 0))
			var rad: float = clampf(float(rc.get("radius", 0.011)), 0.007, 0.028)
			var col := Color(0.26, 0.29, 0.33) if kind == 0 else Color(0.36, 0.40, 0.45)
			add_3d_cable.call(pa, pb, col, rad)

		for td in tethers:
			var pa: Vector3 = td.get("pos_a", Vector3.ZERO)
			var pb: Vector3 = td.get("pos_b", Vector3.ZERO)
			var kind: int = int(td.get("kind", 0))
			if kind == 2 and pa.distance_squared_to(pb) < 0.0225:
				continue
			var col := Color(0.52, 0.56, 0.62) # braided steel tow rope
			var rad := 0.014
			if kind == 1:
				col = Color(0.32, 0.36, 0.42) # heavy steel crane sling / cargo tie wire
				rad = 0.013
			elif kind == 2:
				col = Color(0.42, 0.46, 0.52)
				rad = 0.011
			elif kind == 3:
				col = Color(0.68, 0.46, 0.24)
				rad = 0.012
			add_3d_cable.call(pa, pb, col, rad)

		if cable_verts[0] > 0:
			_cable_imm.surface_end()
			_cable_mesh_inst.visible = true
		else:
			_cable_mesh_inst.visible = false

	# 2. Unshaded Node Grabber overlay (ONLY visible when Node Grabber is active!)
	if not has_grab and not show_grab_nodes:
		if _tether_mesh_inst != null:
			_tether_mesh_inst.visible = false
		return
	if _tether_mesh_inst == null:
		_tether_imm = ImmediateMesh.new()
		_tether_mesh_inst = MeshInstance3D.new()
		_tether_mesh_inst.name = "TetherCableOverlay"
		_tether_mesh_inst.mesh = _tether_imm
		_tether_mesh_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.vertex_color_use_as_albedo = true
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.no_depth_test = true
		mat.render_priority = 12
		mat.cull_mode = BaseMaterial3D.CULL_DISABLED
		_tether_mesh_inst.material_override = mat
		add_child(_tether_mesh_inst)

	var grab_verts := [0]
	_tether_imm.clear_surfaces()
	var cam_pos := camera.global_position if camera != null else Vector3.ZERO
	var cam_right := camera.global_basis.x if camera != null else Vector3.RIGHT
	var cam_up := camera.global_basis.y if camera != null else Vector3.UP
	var add_node_dot := func(p: Vector3, col: Color, rad: float) -> void:
		if grab_verts[0] == 0:
			_tether_imm.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
		var rx := cam_right * rad
		var ry := cam_up * rad
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(p - rx - ry)
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(p + rx - ry)
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(p + rx + ry)
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(p - rx - ry)
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(p + rx + ry)
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(p - rx + ry)
		grab_verts[0] += 6
	var add_ribbon := func(pa: Vector3, pb: Vector3, col: Color, half_w: float) -> void:
		var seg := pb - pa
		if seg.length_squared() < 1e-6:
			return
		if grab_verts[0] == 0:
			_tether_imm.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
		var mid := (pa + pb) * 0.5
		var view_d := (cam_pos - mid).normalized()
		var side := seg.normalized().cross(view_d)
		if side.length_squared() < 1e-4:
			side = Vector3.UP
		else:
			side = side.normalized()
		var off := side * half_w
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(pa - off)
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(pa + off)
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(pb + off)
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(pa - off)
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(pb + off)
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(pb - off)
		grab_verts[0] += 6

	if show_grab_nodes:
		var n_actors: int = sim_node.get_vehicle_count()
		var active_ai: int = sim_node.get_active_vehicle_index()
		for ai in range(n_actors):
			if sim_node.is_actor_networked(ai):
				continue
			if ai != active_ai and cam_pos.distance_squared_to(sim_node.get_vehicle_position_for(ai)) > 1600.0:
				continue
			var pts: PackedVector3Array = sim_node.get_grabbable_nodes_for(ai)
			for idx_p in range(pts.size()):
				var p := pts[idx_p]
				var dist_r := clampf(cam_pos.distance_to(p) * 0.0085, 0.024, 0.085)
				add_node_dot.call(p, Color(0.24, 0.88, 1.0, 0.85), dist_r)
		if (not has_grab) and camera != null:
			var mpos := get_viewport().get_mouse_position()
			var hover_hit: Dictionary = sim_node.pick_nearest_node(
				camera.project_ray_origin(mpos),
				camera.project_ray_normal(mpos),
				45.0
			)
			if bool(hover_hit.get("found", false)):
				var hp: Vector3 = hover_hit.get("pos", Vector3.ZERO)
				var hrad := clampf(cam_pos.distance_to(hp) * 0.016, 0.048, 0.14)
				add_node_dot.call(hp, Color(1.0, 0.72, 0.14, 1.0), hrad)

	if has_grab and grab_info.has("node_pos"):
		var np: Vector3 = grab_info.get("node_pos", Vector3.ZERO)
		var tp: Vector3 = grab_info.get("target_pos", np)
		add_ribbon.call(np, tp, Color(1.0, 0.52, 0.14, 0.96), 0.022)
		add_node_dot.call(np, Color(0.22, 0.96, 0.44, 1.0), 0.068)
		add_node_dot.call(tp, Color(1.0, 0.40, 0.12, 0.95), 0.052)
	if grab_verts[0] > 0:
		_tether_imm.surface_end()
		_tether_mesh_inst.visible = true
	else:
		_tether_mesh_inst.visible = false

# ----------------------------------------------------------------------------
# Build 12 Systems: Configurable Dynamic Reflections (ReflectionProbe) +
# Working 3D RoR `videocamera` Mirrors + Universal Cockpit Rearview Mirror
# ----------------------------------------------------------------------------
func _ensure_reflection_probe() -> void:
	if _car_reflection_probe != null and is_instance_valid(_car_reflection_probe):
		return
	_car_reflection_probe = ReflectionProbe.new()
	_car_reflection_probe.name = "VehicleReflectionProbe"
	# Generous volume so the car stays inside the cached cubemap between refreshes without moving the probe every frame!
	# (Moving a ReflectionProbe transform every frame in Godot 4 forces a full 6-face cubemap re-bake EVEN in UPDATE_ONCE!)
	_car_reflection_probe.size = Vector3(44.0, 18.0, 44.0)
	_car_reflection_probe.box_projection = false
	_car_reflection_probe.interior = false
	_car_reflection_probe.enable_shadows = false
	_car_reflection_probe.mesh_lod_threshold = 4.0
	_car_reflection_probe.ambient_mode = ReflectionProbe.AMBIENT_DISABLED
	_car_reflection_probe.cull_mask = 1 | 8 | LIGHTING.SUN_LAYER  # world + other cars (not the car itself, not decor/grass)
	_car_reflection_probe.update_mode = ReflectionProbe.UPDATE_ONCE
	_car_reflection_probe.visible = false
	add_child(_car_reflection_probe)

func _set_subtree_layers(node: Node, mask: int) -> void:
	if node is VisualInstance3D:
		var item := node as VisualInstance3D
		item.layers = mask | (item.layers & car_gadgets.LIGHT_LAYER)
	for ch in node.get_children():
		_set_subtree_layers(ch, mask)

func _sync_vehicle_reflection_layers() -> void:
	if sim_node == null:
		return
	var active_idx := sim_node.get_active_vehicle_index()
	for i in range(vehicle_slots.size()):
		var root_n: Node3D = vehicle_slots[i].get("root", null)
		if is_instance_valid(root_n):
			# Active car on 2 (kept out of its own reflection probe), other cars on 8:
			# both stay out of the survey-map capture camera, which only sees world (1) + decor (4).
			_set_subtree_layers(root_n, 2 if i == active_idx else 8)

func _apply_reflection_and_mirror_settings() -> void:
	_gfx_settings._apply_reflection_and_mirror_settings()

func _update_dynamic_reflections(delta: float) -> void:
	if sim_node == null or sim_node.get_vehicle_count() <= 0:
		return
	if reflections_quality <= 0:
		if _car_reflection_probe != null and is_instance_valid(_car_reflection_probe):
			_car_reflection_probe.visible = false
		return

	_ensure_reflection_probe()
	_car_reflection_probe.visible = true
	var day_scale: float = LIGHTING.blend(_tod_weights, 0.62, 1.0, 1.0)
	var center := view_center() + Vector3(0.0, 0.85, 0.0)

	# CRITICAL MOBILE OPTIMIZATION: NEVER write global_position on cached frames!
	# Moving ReflectionProbe.global_position every frame marks it dirty in Godot 4 Vulkan and forces
	# a full 6-face cubemap + GGX radiance bake on 100% of frames (~10ms/frame) even in UPDATE_ONCE!
	# Only move & re-bake when the vehicle ACTUALLY traveled >= move_thresh (or on forced scene/setting change).
	var want_int := (0.78 if reflections_quality == 1 else (0.92 if reflections_quality == 2 else 1.05)) * day_scale
	var want_dist := 55.0 if reflections_quality == 1 else (85.0 if reflections_quality == 2 else 120.0)
	var desktop_high := reflections_quality >= 3 and OS.get_name() != "Android"
	if absf(_car_reflection_probe.intensity - want_int) > 0.01:
		_car_reflection_probe.intensity = want_int
	if absf(_car_reflection_probe.max_distance - want_dist) > 0.5:
		_car_reflection_probe.max_distance = want_dist
	_probe_refresh_timer += delta
	var is_mob := OS.has_feature("mobile")
	var min_interval: float
	var move_thresh: float
	if is_mob:
		min_interval = 7.0 if reflections_quality == 1 else (3.5 if reflections_quality == 2 else 2.0)
		move_thresh = 65.0 if reflections_quality == 1 else (42.0 if reflections_quality == 2 else 28.0)
	else:
		min_interval = 6.0 if reflections_quality == 1 else (2.0 if reflections_quality == 2 else (0.30 if desktop_high else 0.70))
		move_thresh = 60.0 if reflections_quality == 1 else (24.0 if reflections_quality == 2 else (7.0 if desktop_high else 14.0))
	# From the seat only the bonnet shows reflections.
	if desktop_high and _in_cabin_view():
		min_interval = 1.0
		move_thresh = 20.0
	var moved_far := center.distance_to(_probe_last_pos) >= move_thresh
	if _probe_force_refresh or (moved_far and _probe_refresh_timer >= min_interval):
		var was_forced := _probe_force_refresh
		_probe_refresh_timer = 0.0
		_probe_last_pos = center
		_probe_force_refresh = false
		_car_reflection_probe.global_position = center
		if was_forced:
			_car_reflection_probe.update_mode = ReflectionProbe.UPDATE_ALWAYS
			_car_reflection_probe.set_deferred("update_mode", ReflectionProbe.UPDATE_ONCE)
		else:
			_car_reflection_probe.update_mode = ReflectionProbe.UPDATE_ONCE

func _clear_active_mirrors() -> void:
	for rec in _active_videocams:
		for ob in rec.get("orig_mats", []):
			var mi: MeshInstance3D = ob.get("mi", null)
			if is_instance_valid(mi):
				var surf: int = int(ob.get("surf", -1))
				var mat: Material = ob.get("mat", null)
				if surf >= 0:
					mi.set_surface_override_material(surf, mat)
				else:
					mi.material_override = mat
		var vp: SubViewport = rec.get("vp", null)
		if is_instance_valid(vp):
			vp.queue_free()
	_active_videocams.clear()

func _rebuild_active_mirrors() -> void:
	_clear_active_mirrors()
	if sim_node == null or sim_node.get_vehicle_count() <= 0:
		return
	var active_idx := sim_node.get_active_vehicle_index()
	if active_idx < 0 or active_idx >= vehicle_slots.size():
		return
	if mirrors_quality <= 0:
		return

	if _mirror_shader == null:
		_mirror_shader = Shader.new()
		_mirror_shader.code = MIRROR_SURFACE_SHADER_CODE

	var slot: Dictionary = vehicle_slots[active_idx]
	var bindings: Array = slot.get("mat_bindings", [])
	var vcams: Array = sim_node.get_videocameras_for(active_idx)
	var max_dim := 128 if mirrors_quality == 1 else (256 if mirrors_quality == 2 else 512)
	var far_clip := 95.0 if mirrors_quality == 1 else (165.0 if mirrors_quality == 2 else 260.0)

	for vi in range(mini(vcams.size(), 4)):
		var vc: Dictionary = vcams[vi]
		var mat_name: String = str(vc.get("material", ""))
		var mat_low := mat_name.to_lower()
		if mat_low.is_empty():
			continue

		var raw_w := maxi(64, int(vc.get("tex_w", 128)))
		var raw_h := maxi(64, int(vc.get("tex_h", 128)))
		var scale_f := minf(1.0, float(max_dim) / float(maxi(raw_w, raw_h)))
		var vp_w := maxi(64, int(round(float(raw_w) * scale_f)))
		var vp_h := maxi(64, int(round(float(raw_h) * scale_f)))

		var vp := SubViewport.new()
		vp.name = "MirrorVP_%d" % vi
		vp.size = Vector2i(vp_w, vp_h)
		vp.msaa_3d = Viewport.MSAA_DISABLED
		vp.render_target_update_mode = SubViewport.UPDATE_DISABLED      # see _update_mirrors
		vp.positional_shadow_atlas_size = 0
		vp.mesh_lod_threshold = 3.0
		vp.world_3d = get_viewport().world_3d
		add_child(vp)

		var cam := Camera3D.new()
		cam.name = "MirrorCam_%d" % vi
		cam.fov = clampf(float(vc.get("fov", 60.0)), 25.0, 110.0)
		cam.near = maxf(0.10, float(vc.get("min_clip", 0.10)))
		cam.far = minf(far_clip, maxf(40.0, float(vc.get("max_clip", 120.0))))
		cam.cull_mask = 1 | 2 | 4 | 8 | (16 if mirrors_quality >= 3 else 0) | MIRROR_SUN_LAYER # world, own body, decor/trees, other cars, grass
		vp.add_child(cam)

		var mmat := ShaderMaterial.new()
		mmat.shader = _mirror_shader
		mmat.set_shader_parameter("mirror_tex", vp.get_texture())
		mmat.set_shader_parameter("flip_x", bool(vc.get("is_mirror", true)))
		mmat.set_shader_parameter("brightness", 1.0)

		var orig_mats: Array = []
		for b in bindings:
			var bn := str(b.get("mat_name", "")).to_lower()
			if bn == mat_low or bn.begins_with(mat_low):
				var mi: MeshInstance3D = b.get("mi", null)
				if not is_instance_valid(mi):
					continue
				var surf: int = int(b.get("surf", -1))
				var old_m: Material = mi.get_surface_override_material(surf) if surf >= 0 else mi.material_override
				orig_mats.append({"mi": mi, "surf": surf, "mat": old_m})
				if surf >= 0:
					mi.set_surface_override_material(surf, mmat)
				else:
					mi.material_override = mmat

		_active_videocams.append({
			"idx": vi,
			"vp": vp,
			"cam": cam,
			"mat_name": mat_name,
			"is_mirror": bool(vc.get("is_mirror", true)),
			"mat_shader": mmat,
			"orig_mats": orig_mats,
		})

## The sun as the mirrors see it: the same light without shadows. Every camera draws the shadow maps of its own view
## again, four cascades of the whole map, and three mirrors made the cabin the most expensive view of the game.
func _sync_mirror_sun() -> void:
	if _mirror_sun == null:
		_mirror_sun = DirectionalLight3D.new()
		_mirror_sun.name = "MirrorSun"
		_mirror_sun.layers = MIRROR_SUN_LAYER
		_mirror_sun.shadow_enabled = false
		_mirror_sun.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
		sun_light.add_child(_mirror_sun)
	_mirror_sun.light_color = sun_light.light_color
	_mirror_sun.light_energy = sun_light.light_energy
	_mirror_sun.light_specular = sun_light.light_specular
	_mirror_sun.light_cull_mask = sun_light.light_cull_mask

func _set_mirrors_paused() -> void:
	for rec in _active_videocams:
		var vp_off: SubViewport = rec.get("vp", null)
		if is_instance_valid(vp_off) and vp_off.render_target_update_mode != SubViewport.UPDATE_DISABLED:
			vp_off.render_target_update_mode = SubViewport.UPDATE_DISABLED
	if _mirror_sun != null:
		_mirror_sun.visible = false

## One mirror a frame at most, the one that waited longest, and only mirrors that are on the screen: the cost of
## a frame stays the same however many mirrors the car has.
func _update_mirrors(_delta: float) -> void:
	if mirrors_quality <= 0 or sim_node == null or sim_node.get_vehicle_count() <= 0 or _active_videocams.is_empty():
		return
	# Mirrors are only visible inside COCKPIT view: completely pause all mirror SubViewports in ORBIT/WALK/FREE!
	if not _in_cabin_view() or view_actor() != sim_node.get_active_vehicle_index():
		_set_mirrors_paused()
		return
	_sync_mirror_sun()
	_mirror_sun.visible = sun_light.visible

	var interval := 66 if mirrors_quality == 1 else (42 if OS.get_name() == "Android" else (30 if mirrors_quality == 2 else 15))
	var now := Time.get_ticks_msec()
	var vcams: Array = sim_node.get_videocameras_for(sim_node.get_active_vehicle_index())
	var next := {}
	for rec in _active_videocams:
		var idx: int = int(rec["idx"])
		if idx < 0 or idx >= vcams.size() or not is_instance_valid(rec["cam"]) or not is_instance_valid(rec["vp"]):
			continue
		if now - int(rec.get("drawn", -100000)) < interval or (not next.is_empty() and int(rec.get("drawn", -100000)) >= int(next.get("drawn", -100000))):
			continue
		if not _mirror_on_screen(rec, vcams[idx].get("pos", Vector3.ZERO)):
			continue
		next = rec
	if next.is_empty():
		return
	next["drawn"] = now
	var vc: Dictionary = vcams[int(next["idx"])]
	var cam: Camera3D = next["cam"]
	var p: Vector3 = vc.get("pos", Vector3.ZERO)
	var f: Vector3 = (vc.get("forward", Vector3.BACK) as Vector3).normalized()
	var u: Vector3 = (vc.get("up", Vector3.UP) as Vector3).normalized()
	if f.length_squared() > 0.01:
		cam.global_position = p
		cam.look_at(p + f * 10.0, u if u.length_squared() > 0.01 else Vector3.UP)
	(next["vp"] as SubViewport).render_target_update_mode = SubViewport.UPDATE_ONCE

## Whether the camera sees the mirror: its own lens point or the box of its glass.
func _mirror_on_screen(rec: Dictionary, lens: Vector3) -> bool:
	var spheres := [[lens, 0.35]]
	for ob in rec["orig_mats"]:
		var mi: MeshInstance3D = ob["mi"]
		if is_instance_valid(mi) and mi.is_visible_in_tree():
			var box := mi.global_transform * mi.get_aabb()
			spheres.append([box.get_center(), box.size.length() * 0.5])
	var frustum := camera.get_frustum()
	return spheres.any(func(s: Array) -> bool:
		return not frustum.any(func(plane: Plane) -> bool: return plane.distance_to(s[0]) > s[1]))

func apply_vehicle_custom_for(actor_idx: int, custom: Dictionary) -> void:
	_vehicle_visuals.apply_vehicle_custom_for(actor_idx, custom)

func open_configurator() -> void:
	if configurator_ui == null or sim_node == null or sim_node.get_vehicle_count() <= 0:
		return
	if is_walking:
		exit_walk_mode()
	slowmo_dropdown.visible = false
	signals_dropdown.visible = false
	vehicle_panel.visible = false
	commands_panel.visible = false
	if couplers_panel != null:
		couplers_panel.visible = false

	var ai: int = sim_node.get_active_vehicle_index()
	var fam: Dictionary = VEHICLE_CATALOG[selected_vehicle_idx] if (selected_vehicle_idx >= 0 and selected_vehicle_idx < VEHICLE_CATALOG.size()) else {}
	var cfgs: Array = fam.get("configs", [])
	var parts: Array = []
	var custom: Dictionary = {}
	if ai >= 0 and ai < vehicle_slots.size():
		custom = vehicle_slots[ai].get("custom", {})
		for mi in vehicle_slots[ai].get("flex_instances", []):
			if not is_instance_valid(mi):
				continue
			if mi.material_override != null and bool(mi.material_override.get_meta("ror_invisible", false)):
				continue
			var low_n: String = mi.name.to_lower()
			if low_n.find("dash") != -1 or low_n.find("needle") != -1 or low_n.find("gauge") != -1 or low_n.find("steer") != -1:
				continue
			if not bool(mi.get_meta("part_hidden", false)):
				parts.append(mi.name)

	var tune: Dictionary = sim_node.get_vehicle_tuning()
	var td_cfg: Dictionary = sim_node.get_telemetry_dict()
	tune["tyre_psi"] = sim_node.get_tyre_pressure()
	if sim_node.has_method("get_wheel_pressure_info"):
		tune["wheel_pressures"] = sim_node.get_wheel_pressure_info()
	tune["is_bike"] = sim_node.is_bike_for(ai)
	tune["has_engine"] = bool(td_cfg.get("has_engine", sim_node.has_engine()))
	tune["has_pneumatic_tyres"] = bool(td_cfg.get("has_pneumatic_tyres", true))
	if tune.get("handling") is Dictionary:
		var h_copy: Dictionary = (tune["handling"] as Dictionary).duplicate()
		h_copy["ev_wheelie"] = bool(vehicle_slots[ai].get("ev_wheelie", false))
		tune["handling"] = h_copy
	var paint_info := vehicle_paint_info(ai)
	configurator_ui.open_for_vehicle({
		"paint_mode": str(paint_info["mode"]),
		"paint_reason": str(paint_info.get("reason", "")),
		"skins": paint_info.get("skins", []),
		"active_skin": str(paint_info.get("active_skin", "")),
		"skin_dir": str(paint_info.get("skin_dir", "")),
		"vehicle_name": sim_node.get_vehicle_name(),
		"configs": cfgs,
		"active_config_idx": selected_config_idx,
		"parts": parts,
		"part_slots": car_parts.slots_of(ai),
		"plates": plates.config(ai),
		"plates_has_front": plates.has_front(vehicle_slots[ai]),
		"plates_moto": plates.is_moto(vehicle_slots[ai]),
		"nickname": mp_client.nickname if mp_client != null else "",
		"custom": custom,
		"tuning": tune,
		"drivetrain": sim_node.get_drivetrain_state(),
		"tyres": sim_node.get_tyre_info(),
		"supports_paint": str(paint_info["mode"]) != "none",
	})
	_update_touch_controls_visibility()

## How the tuning menu can colour this vehicle: "material" (dedicated paint material, e.g. Kurogane),
## "mask" (automatic body-colour mask on an atlas texture, e.g. ETK) or "none" (+ reason), plus its RoR skins.
func vehicle_paint_info(ai: int) -> Dictionary:
	var info := {"mode": "none", "reason": "no_vehicle", "skins": [], "active_skin": "", "skin_dir": ""}
	if ai < 0 or ai >= vehicle_slots.size():
		return info
	var slot: Dictionary = vehicle_slots[ai]
	var entry: Dictionary = slot.get("entry", {})
	info["skins"] = entry.get("skins", [])
	info["active_skin"] = str(slot.get("active_skin", ""))
	info["skin_dir"] = str(entry.get("dir", ""))
	if not (slot.get("paintable_mats", []) as Array).is_empty():
		info["mode"] = "material"
		info["reason"] = ""
	elif _vehicle_visuals.ensure_mask_paint(ai):
		info["mode"] = "mask"
		info["reason"] = ""
		info["mask_material"] = str((slot.get("mask_paint", {}) as Dictionary).get("material", ""))
	else:
		info["reason"] = "no_body_material"
	return info

func close_configurator() -> void:
	if configurator_ui != null:
		configurator_ui.visible = false
	_update_touch_controls_visibility()

var _pre_walk_camera_mode: int = View.ORBIT

func enter_walk_mode() -> void:
	if is_walking or sim_node == null or sim_node.get_vehicle_count() <= 0:
		return
	_pre_walk_camera_mode = camera_mode
	if camera_mode == View.FREE:
		_exit_freecam()
		_pre_walk_camera_mode = View.ORBIT
	if move_vehicle_mode:
		_exit_move_vehicle_mode(false)
	close_configurator()
	_toggle_radial_menu(false)
	slowmo_dropdown.visible = false
	signals_dropdown.visible = false
	vehicle_panel.visible = false
	commands_panel.visible = false
	for wp in [couplers_panel, tyres_panel, faults_panel, air_panel, radio_panel, dummies_panel, weather_panel, ai_panel]:
		if wp != null:
			wp.visible = false
	if _gas_prompt_panel != null:
		_gas_prompt_panel.visible = false
	map_places.hide_prompt()
	if hud_toast_panel != null:
		hud_toast_panel.visible = false
	_prepare_vehicle_change()

	var ai: int = sim_node.get_active_vehicle_index()
	var cpos: Vector3 = sim_node.get_vehicle_position_for(ai)
	var side_offset := 1.65 if (_pre_walk_camera_mode == View.COCKPIT or _pre_walk_camera_mode == View.DUMMY) else 2.05
	_walk_nearest_car_idx = -1
	_walk_nearest_car_dist = 999.0
	var ejected_pos := Vector3.ZERO
	var had_ejected_driver := false
	for st in sim_node.get_dummy_states():
		if not (st is Dictionary):
			continue
		if int(st.get("actor_idx", -1)) == ai and int(st.get("seat_slot", -1)) == 0 and bool(st.get("ejected", false)):
			var did := int(st.get("id", -1))
			if occupants == null or not occupants._manual.has(did):
				var hp = st.get("head_pos", Vector3.ZERO)
				if hp is Vector3 and hp.is_finite() and hp.distance_to(cpos) < 250.0:
					ejected_pos = hp
					had_ejected_driver = true
				if did >= 0:
					sim_node.remove_dummy(did)
	if had_ejected_driver:
		var ground_y: float = sim_node.get_terrain_height_at(ejected_pos.x, ejected_pos.z)
		walk_pos = Vector3(ejected_pos.x, maxf(ground_y, ejected_pos.y - 0.6), ejected_pos.z)
	else:
		walk_pos = sim_node.find_vehicle_exit_position(ai, side_offset)
	walk_vel = Vector3.ZERO
	walk_grounded = true
	walk_sprint = false
	_walk_jump_queued = false
	# Look directly toward the vehicle upon exiting!
	var to_car: Vector3 = (cpos - walk_pos)
	walk_yaw = atan2(-to_car.x, -to_car.z)
	walk_pitch = -0.22
	is_walking = true
	on_foot.enter()

	sim_node.set_throttle(0.0)
	sim_node.set_brake(0.0)
	sim_node.set_steering(0.0)
	if sim_node.has_method("set_bike_wheelie"):
		sim_node.set_bike_wheelie(0.0)
	_update_touch_controls_visibility()
	for it in radial_menu.driving_items:
		if str(it.get("id", "")) == "walk_mode":
			it["label"] = "ENTER CAR"
	if mp_client != null and mp_client.in_room:
		mp_client.send_walk_state(true, walk_pos, walk_yaw, walk_vel, walk_grounded, true)
	_show_hud_toast(Loc.t("ON FOOT  •  Tap doors/hood to open  •  C view  •  F to enter car", "ПЕШКОМ  •  Нажмите на дверь/капот  •  C — вид  •  F — сесть"))

func exit_walk_mode(target_actor_idx: int = -1) -> void:
	if not is_walking:
		return
	is_walking = false
	walk_sprint = false
	_walk_jump_queued = false
	_prepare_vehicle_change()
	for hb in _walk_handle_buttons:
		if is_instance_valid(hb):
			hb.visible = false
	var chosen := target_actor_idx
	if chosen < 0 and _walk_nearest_car_dist <= 5.0 and sim_node.can_enter_vehicle(_walk_nearest_car_idx):
		chosen = _walk_nearest_car_idx
	if chosen >= 0 and chosen < sim_node.get_vehicle_count() and not sim_node.is_actor_networked(chosen):
		if chosen != sim_node.get_active_vehicle_index():
			sim_node.set_active_vehicle(chosen)
			_sync_active_vehicle_settings(false, true)
	var enter_ai: int = sim_node.get_active_vehicle_index()
	for st in sim_node.get_dummy_states():
		if not (st is Dictionary):
			continue
		if int(st.get("actor_idx", -1)) == enter_ai and int(st.get("seat_slot", -1)) == 0 and bool(st.get("ejected", false)):
			var did := int(st.get("id", -1))
			if did >= 0 and (occupants == null or not occupants._manual.has(did)):
				sim_node.remove_dummy(did)
	if _pre_walk_camera_mode == View.COCKPIT and sim_node.get_cockpit_camera_count() > 0:
		camera_mode = View.COCKPIT
		cam_orbit_yaw = 0.0
		cam_orbit_pitch = occupants.first_person_pitch()
	elif _pre_walk_camera_mode == View.DUMMY and _find_first_dummy_for_active() >= 0:
		camera_mode = View.DUMMY
		cam_orbit_yaw = 0.0
		cam_orbit_pitch = 0.04
	else:
		camera_mode = View.ORBIT
		cam_orbit_yaw = 0.0
		cam_orbit_pitch = 0.22
	_update_touch_controls_visibility()
	for it in radial_menu.driving_items:
		if str(it.get("id", "")) == "walk_mode":
			it["label"] = "WALK / EXIT"
	if mp_client != null and mp_client.in_room:
		mp_client.send_walk_state(false, walk_pos, walk_yaw, Vector3.ZERO, true, true)
	_refresh_settings_labels()
	_show_hud_toast("ENTERED VEHICLE")

func _step_walk_mode(delta: float) -> void:
	var dt := minf(maxf(delta, 0.001), 0.05)
	var move_2d := Vector2.ZERO
	var sprint_now := walk_sprint

	if _menu_scope() == null and not (get_viewport().gui_get_focus_owner() is LineEdit) and not radial_menu.visible:
		if walk_joystick != null:
			move_2d.x += walk_joystick.stick_vec.x
			move_2d.y -= walk_joystick.stick_vec.y
		if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP): move_2d.y -= 1.0
		if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN): move_2d.y += 1.0
		if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT): move_2d.x -= 1.0
		if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT): move_2d.x += 1.0
		if Input.is_key_pressed(KEY_SHIFT): sprint_now = true
		var pad := _get_gamepad_device_id()
		if pad >= 0:
			var lx := _apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_LEFT_X), gamepad_deadzone, 1.1)
			var ly := _apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_LEFT_Y), gamepad_deadzone, 1.1)
			move_2d += Vector2(lx, ly)
			var rx := _apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_RIGHT_X), gamepad_deadzone, 1.2)
			var ry := _apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_RIGHT_Y), gamepad_deadzone, 1.2)
			if absf(rx) > 0.01 or absf(ry) > 0.01:
				_apply_camera_drag(Vector2(rx * 340.0 * dt, ry * 260.0 * dt))
			if Input.is_joy_button_pressed(pad, JOY_BUTTON_LEFT_STICK):
				sprint_now = true

	if move_2d.length() > 1.0:
		move_2d = move_2d.normalized()

	var fwd := Vector3(-sin(walk_yaw), 0.0, -cos(walk_yaw))
	var right := Vector3(cos(walk_yaw), 0.0, -sin(walk_yaw))
	var speed: float = on_foot.SPEED_RUN if sprint_now else on_foot.SPEED_WALK
	var wish_vel := (fwd * (-move_2d.y) + right * move_2d.x) * speed
	var jump_req := _walk_jump_queued
	_walk_jump_queued = false

	var wres: Dictionary = sim_node.step_walker(walk_pos, walk_vel, wish_vel, jump_req, dt)
	walk_pos = wres.get("pos", walk_pos)
	walk_vel = wres.get("vel", walk_vel)
	walk_grounded = bool(wres.get("grounded", true))
	on_foot.tick(dt)

	if mp_client != null and mp_client.in_room:
		mp_client.send_walk_state(true, walk_pos, walk_yaw, walk_vel, walk_grounded, false)

	# A pallet inside a van can be closer than the van's centre. Only offer seats
	# in local vehicles. Cargo is still selectable with the normal switch button.
	_walk_nearest_car_idx = -1
	_walk_nearest_car_dist = 999.0
	var n_veh: int = sim_node.get_vehicle_count()
	for i in range(n_veh):
		if not sim_node.can_enter_vehicle(i):
			continue
		var d := walk_pos.distance_to(sim_node.get_vehicle_position_for(i))
		if d < _walk_nearest_car_dist:
			_walk_nearest_car_dist = d
			_walk_nearest_car_idx = i
	if walk_btn_view != null:
		walk_btn_view.text = on_foot.view_label()
	if walk_btn_enter != null:
		if _walk_nearest_car_dist <= 5.0:
			walk_btn_enter.text = Loc.t("ENTER CAR (F)", "СЕСТЬ (F)") if _is_desktop_platform() else Loc.t("ENTER CAR", "СЕСТЬ")
		else:
			walk_btn_enter.text = Loc.t("RETURN TO CAR (F)", "К МАШИНЕ (F)") if _is_desktop_platform() else Loc.t("RETURN TO CAR", "К МАШИНЕ")

func _style_walk_trigger(btn: Button, is_open: bool) -> void:
	var n_sb := RixofUI.box(RixofUI.accent(0.86) if is_open else RixofUI.graphite(0.76), 2, 0, 0, 0, 0)
	var h_sb := RixofUI.box(RixofUI.COL_ACCENT_HOVER if is_open else RixofUI.accent(0.90), 2, 0, 0, 0, 0)
	var p_sb := RixofUI.box(RixofUI.COL_ACCENT_PRESSED, 2, 0, 0, 0, 0)
	btn.add_theme_stylebox_override("normal", n_sb)
	btn.add_theme_stylebox_override("hover", h_sb)
	btn.add_theme_stylebox_override("pressed", p_sb)
	btn.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	var dot := btn.get_node_or_null("Dot") as Panel
	if dot != null:
		var d_sb := RixofUI.box(RixofUI.COL_TEXT_DARK if is_open else RixofUI.COL_ACCENT, 2, 0, 0, 0, 0)
		dot.add_theme_stylebox_override("panel", d_sb)

func _is_fpv_cabin_door_part(pid: String, plbl: String) -> bool:
	var s := (pid + " " + plbl).to_lower()
	if s.find("hood") != -1 or s.find("bonnet") != -1 or s.find("trunk") != -1 or s.find("tailgate") != -1 or s.find("bed") != -1 or s.find("ramp") != -1 or s.find("lift") != -1:
		return false
	# Exclude rear doors from front driver-seat FPV so rear-door handles never clutter the front passenger dash!
	if s.find("back") != -1 or s.find("rear") != -1 or s.find("_rl") != -1 or s.find("_rr") != -1 or s.find("задн") != -1:
		return false
	return (s.find("door") != -1 or s.find("двер") != -1 or s.find("cab") != -1 or s.find("window") != -1)

func _update_walk_interactive_handles() -> void:
	var fpv_mode: bool = (not is_walking and (camera_mode == View.COCKPIT or camera_mode == View.DUMMY) and app_state == AppState.PLAYING and not photo_mode_active and _menu_scope() == null and not radial_menu.visible and not move_vehicle_mode)
	if (not is_walking and not fpv_mode) or sim_node == null or camera == null or walk_handles_layer == null:
		for hb in _walk_handle_buttons:
			if is_instance_valid(hb):
				hb.visible = false
		return
	var vp_rect := walk_handles_layer.get_viewport_rect()
	var eye_pos := camera.global_position if not is_walking else walk_pos + Vector3.UP * 1.64
	var cam_fwd := -camera.global_transform.basis.z
	var used := 0
	var n_veh: int = sim_node.get_vehicle_count()
	var active_ai: int = sim_node.get_active_vehicle_index()
	for ai in range(n_veh):
		if used >= _walk_handle_buttons.size():
			break
		if fpv_mode and ai != active_ai:
			continue
		var car_c := sim_node.get_vehicle_position_for(ai)
		if is_walking and walk_pos.distance_to(car_c) > 8.5:
			continue
		var to_player_xz := Vector2(walk_pos.x - car_c.x, walk_pos.z - car_c.z)
		var player_r := to_player_xz.length()
		var player_dir_xz := (to_player_xz / player_r) if player_r > 0.35 else Vector2.ZERO
		var parts: Array = sim_node.get_interactive_parts_for(ai)
		for pt in parts:
			if used >= _walk_handle_buttons.size():
				break
			var pid := str(pt.get("id", ""))
			var plbl := str(pt.get("label", "PART"))
			if fpv_mode and not _is_fpv_cabin_door_part(pid, plbl):
				continue
			var ppos: Vector3 = pt.get("world_pos", pt.get("pos", Vector3.ZERO))
			if fpv_mode:
				# Keep authentic 3D door panel position without shifting handles onto the dashboard;
				# only gently lift floor-level hinges to armrest height so they stay cleanly on the door!
				ppos.y = maxf(ppos.y, eye_pos.y - 0.24)
			var dist := eye_pos.distance_to(ppos)
			var max_dist := 2.35 if fpv_mode else 2.95
			if dist > max_dist or camera.is_position_behind(ppos):
				continue
			# Require player to actually face the door/hood/trunk (BeamNG look-cone; stays 100% hidden when looking straight ahead driving!)
			var to_part_dir := (ppos - eye_pos) / maxf(dist, 0.001)
			if fpv_mode:
				var cf_xz := Vector2(cam_fwd.x, cam_fwd.z)
				var tp_xz := Vector2(to_part_dir.x, to_part_dir.z)
				var h_dot := cf_xz.normalized().dot(tp_xz.normalized()) if (cf_xz.length_squared() > 1e-4 and tp_xz.length_squared() > 1e-4) else 0.0
				if h_dot < 0.32 or cam_fwd.dot(to_part_dir) < 0.22:
					continue
			else:
				if cam_fwd.dot(to_part_dir) < 0.38:
					continue
			# Side-aware occlusion in Walk Mode only (in FPV player sits INSIDE the cabin looking outward at the inner door!)
			if is_walking:
				var to_part_xz := Vector2(ppos.x - car_c.x, ppos.z - car_c.z)
				if player_r > 0.35 and to_part_xz.length() > 0.30:
					var side_dot := player_dir_xz.dot(to_part_xz.normalized())
					if side_dot < 0.22:
						continue
			var scr := camera.unproject_position(ppos)
			if scr.x < 16.0 or scr.x > vp_rect.size.x - 16.0 or scr.y < 44.0 or scr.y > vp_rect.size.y - 24.0:
				continue
			var btn: Button = _walk_handle_buttons[used]
			var is_open := bool(pt.get("is_open", false))
			btn.text = ""
			btn.set_meta("actor_idx", ai)
			btn.set_meta("part_id", pid)
			btn.set_meta("part_label", plbl)
			if bool(btn.get_meta("styled_open", not is_open)) != is_open:
				_style_walk_trigger(btn, is_open)
				btn.set_meta("styled_open", is_open)
			var sz := Vector2(36.0, 36.0) if fpv_mode else Vector2(38.0, 38.0)
			btn.size = sz
			var local_p := scr - walk_handles_layer.global_position
			btn.position = Vector2(local_p.x - sz.x * 0.5, local_p.y - sz.y * 0.5)
			btn.modulate = Color(1.0, 1.0, 1.0, clampf(inverse_lerp(max_dist, max_dist * 0.68, dist), 0.32, 1.0))
			btn.visible = true
			used += 1
	for i in range(used, _walk_handle_buttons.size()):
		if is_instance_valid(_walk_handle_buttons[i]):
			_walk_handle_buttons[i].visible = false

func get_visible_walk_handles() -> Array:
	var out: Array = []
	for hb in _walk_handle_buttons:
		if is_instance_valid(hb) and hb.visible:
			out.append({
				"actor_idx": int(hb.get_meta("actor_idx", -1)),
				"part_id": str(hb.get_meta("part_id", "")),
				"text": hb.text,
			})
	return out

func _build_photo_mode_overlay() -> void:
	_ui_setup._build_photo_mode_overlay()

func _refresh_photo_pause_btn() -> void:
	if photo_btn_pause == null:
		return
	if language_code == "ru":
		photo_btn_pause.text = "ПЛЕЙ" if physics_frozen else "ПАУЗА"
	else:
		photo_btn_pause.text = "RESUME" if physics_frozen else "PAUSE"
	_style_button(
		photo_btn_pause,
		Color(0.92, 0.42, 0.12, 0.96) if physics_frozen else Color(0.15, 0.19, 0.26, 0.94),
		Color(1.0, 0.50, 0.18, 1.0) if physics_frozen else Color(0.24, 0.30, 0.40, 1.0),
		9, 8, 5
	)

func _enter_photo_mode() -> void:
	if is_walking or app_state != AppState.PLAYING:
		return
	photo_mode_active = true
	if dynamic_target_fps > 0:
		_reset_dynamic_resolution()
	_photo_prev_frozen = physics_frozen
	if not physics_frozen:
		physics_frozen = true
		sim_node.set_paused(true)
		vehicle_audio.set_paused(true)
		_set_time_scale(time_scale)
	radial_menu.visible = false
	slowmo_dropdown.visible = false
	signals_dropdown.visible = false
	vehicle_panel.visible = false
	commands_panel.visible = false
	if tyres_panel != null:
		tyres_panel.visible = false
	if faults_panel != null:
		faults_panel.visible = false
	if ai_panel != null:
		ai_panel.visible = false
	if weather_panel != null:
		weather_panel.visible = false
	if couplers_panel != null:
		couplers_panel.visible = false
	if _gas_prompt_panel != null:
		_gas_prompt_panel.visible = false
	map_places.hide_prompt()
	if hud_toast_panel != null:
		hud_toast_panel.visible = false
	_clear_all_touch_inputs()
	_refresh_photo_pause_btn()
	_refresh_settings_labels()
	_update_touch_controls_visibility()

func _exit_photo_mode() -> void:
	photo_mode_active = false
	if physics_frozen != _photo_prev_frozen:
		physics_frozen = _photo_prev_frozen
		sim_node.set_paused(physics_frozen or move_vehicle_mode)
		vehicle_audio.set_paused(physics_frozen)
		_set_time_scale(time_scale)
	_refresh_photo_pause_btn()
	_update_touch_controls_visibility()

func _resolve_gallery_photo_path() -> String:
	var dt := Time.get_datetime_dict_from_system()
	var fname := "rixof_%04d%02d%02d_%02d%02d%02d.png" % [
		int(dt.get("year", 2026)), int(dt.get("month", 1)), int(dt.get("day", 1)),
		int(dt.get("hour", 0)), int(dt.get("minute", 0)), int(dt.get("second", 0))
	]
	var candidates: Array[String] = []
	if OS.get_name() == "Android":
		candidates.append("/storage/emulated/0/Pictures/Rixof")
		candidates.append("/storage/emulated/0/DCIM/Rixof")
	var pics := OS.get_system_dir(OS.SYSTEM_DIR_PICTURES)
	if not pics.is_empty():
		candidates.append(pics.path_join("Rixof"))
	candidates.append(ProjectSettings.globalize_path("user://photos"))

	for dir_path in candidates:
		if DirAccess.make_dir_recursive_absolute(dir_path) == OK:
			var test_path := dir_path.path_join(fname)
			var f := FileAccess.open(test_path, FileAccess.WRITE)
			if f != null:
				f.close()
				return test_path
	return ProjectSettings.globalize_path("user://photos").path_join(fname)

func _draw_img_rect(img: Image, x0: int, y0: int, w: int, h: int, col: Color) -> void:
	var iw := img.get_width()
	var ih := img.get_height()
	var sx := clampi(x0, 0, iw)
	var sy := clampi(y0, 0, ih)
	var ex := clampi(x0 + w, 0, iw)
	var ey := clampi(y0 + h, 0, ih)
	if ex <= sx or ey <= sy:
		return
	var a := col.a
	if a >= 0.995:
		img.fill_rect(Rect2i(sx, sy, ex - sx, ey - sy), col)
		return
	var inv_a := 1.0 - a
	for y in range(sy, ey):
		for x in range(sx, ex):
			var dst := img.get_pixel(x, y)
			img.set_pixel(x, y, Color(
				dst.r * inv_a + col.r * a,
				dst.g * inv_a + col.g * a,
				dst.b * inv_a + col.b * a,
				1.0
			))

func _draw_pixel_word_rixof(img: Image, ox: int, oy: int, px: int, col: Color) -> void:
	# Crisp 5x7 pixel-art bitmap font for "RIXOF" (zero external font rasterizer dependencies!)
	const GLYPHS := {
		"R": ["11110", "10001", "10001", "11110", "10100", "10010", "10001"],
		"I": ["11111", "00100", "00100", "00100", "00100", "00100", "11111"],
		"X": ["10001", "10001", "01010", "00100", "01010", "10001", "10001"],
		"O": ["01110", "10001", "10001", "10001", "10001", "10001", "01110"],
		"F": ["11111", "10000", "10000", "11110", "10000", "10000", "10000"],
	}
	var cx := ox
	for ch in ["R", "I", "X", "O", "F"]:
		var rows: Array = GLYPHS[ch]
		for r in range(rows.size()):
			var line: String = rows[r]
			for c in range(line.length()):
				if line[c] == "1":
					_draw_img_rect(img, cx + c * px, oy + r * px, px, px, col)
		cx += 6 * px

func _apply_photo_watermark(img: Image) -> void:
	if img == null or img.is_empty():
		return
	if img.get_format() != Image.FORMAT_RGBA8:
		img.convert(Image.FORMAT_RGBA8)
	var w := img.get_width()
	var h := img.get_height()
	var m := maxi(14, int(round(minf(float(w), float(h)) * 0.022)))
	var bw := maxi(2, int(round(minf(float(w), float(h)) * 0.003)))

	# Subtle cinematic outer frame (semi-transparent white hairline + dark drop border)
	var frame_col := Color(0.96, 0.97, 1.0, 0.72)
	var shadow_col := Color(0.03, 0.04, 0.06, 0.45)
	_draw_img_rect(img, m - 1, m - 1, w - 2 * m + 2, bw + 2, shadow_col)
	_draw_img_rect(img, m - 1, h - m - bw - 1, w - 2 * m + 2, bw + 2, shadow_col)
	_draw_img_rect(img, m - 1, m - 1, bw + 2, h - 2 * m + 2, shadow_col)
	_draw_img_rect(img, w - m - bw - 1, m - 1, bw + 2, h - 2 * m + 2, shadow_col)
	_draw_img_rect(img, m, m, w - 2 * m, bw, frame_col)
	_draw_img_rect(img, m, h - m - bw, w - 2 * m, bw, frame_col)
	_draw_img_rect(img, m, m, bw, h - 2 * m, frame_col)
	_draw_img_rect(img, w - m - bw, m, bw, h - 2 * m, frame_col)

	# Bottom-right RIXOF wordmark badge inside the frame (no app icon)
	var px := clampi(int(round(float(h) / 210.0)), 2, 5)
	var word_h := px * 9
	var word_w := 29 * px
	var badge_pad := px * 3
	var badge_w := badge_pad * 2 + px * 2 + word_w
	var badge_h := word_h + badge_pad * 2
	var bx := w - m - bw - badge_w - px * 3
	var by := h - m - bw - badge_h - px * 3

	_draw_img_rect(img, bx, by, badge_w, badge_h, Color(0.05, 0.07, 0.11, 0.80))
	_draw_img_rect(img, bx, by, px, badge_h, Color(0.95, 0.44, 0.14, 0.96))

	var tx := bx + badge_pad + px * 2
	var ty := by + badge_pad + px
	_draw_pixel_word_rixof(img, tx + 1, ty + 1, px, Color(0.0, 0.0, 0.0, 0.65))
	_draw_pixel_word_rixof(img, tx, ty, px, Color(0.97, 0.98, 1.0, 0.98))

func capture_photo(override_path: String = "") -> String:
	var prev_overlay_vis := (photo_overlay != null and photo_overlay.visible)
	var prev_toast_vis := (hud_toast_panel != null and hud_toast_panel.visible)
	var prev_feed_vis := (_status_feed_box != null and _status_feed_box.visible)
	var prev_prof_vis := (profiler_panel != null and profiler_panel.visible)
	if photo_overlay != null:
		photo_overlay.visible = false
	if hud_toast_panel != null:
		hud_toast_panel.visible = false
	if _status_feed_box != null:
		_status_feed_box.visible = false
	if profiler_panel != null:
		profiler_panel.visible = false
	if photo_flash_rect != null:
		photo_flash_rect.visible = false
	if photo_watermark_overlay != null:
		photo_watermark_overlay.visible = photo_watermark_enabled
		if photo_watermark_enabled:
			photo_watermark_overlay.queue_redraw()

	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var img: Image = get_viewport().get_texture().get_image()

	if photo_watermark_overlay != null:
		photo_watermark_overlay.visible = false
	if photo_overlay != null:
		photo_overlay.visible = prev_overlay_vis
	if hud_toast_panel != null:
		hud_toast_panel.visible = prev_toast_vis
	if _status_feed_box != null:
		_status_feed_box.visible = prev_feed_vis
	if profiler_panel != null:
		profiler_panel.visible = prev_prof_vis and (not photo_mode_active)

	if img == null or img.is_empty():
		push_error("[Main] capture_photo failed: viewport image is empty")
		_show_hud_toast("PHOTO SAVE FAILED")
		return ""

	var save_res: Dictionary = PhotoGallerySaver.save_photo(img, override_path)
	if bool(save_res.get("ok", false)):
		var saved_path := str(save_res.get("path", ""))
		var disp_name := str(save_res.get("display_name", saved_path.get_file()))
		last_saved_photo_path = saved_path
		_photo_flash_timer = 0.28
		if photo_flash_rect != null:
			photo_flash_rect.visible = true
			photo_flash_rect.color = Color(1.0, 1.0, 1.0, 0.85)
		_show_hud_toast("PHOTO SAVED TO GALLERY: " + disp_name)
		return saved_path
	var err_detail := str(save_res.get("error", "unknown error"))
	push_error("[Main] capture_photo failed: " + err_detail)
	_show_hud_toast(Loc.tr_text("PHOTO SAVE FAILED") + ": " + err_detail.left(72))
	return ""

## Engine flooding / fire put out by water: one-off events plus a throttled warning while the air
## intake is close to the water and a hint while cranking a wet engine.
var _flood_warn_cd := 0.0
var _flood_crank_hint_shown := false

func _update_flood_hud(t: Dictionary, ev: int, delta: float) -> void:
	_flood_warn_cd = maxf(0.0, _flood_warn_cd - delta)
	match ev:
		1:
			_show_hud_toast(Loc.t("Engine stalled: water in the air intake", "Двигатель заглох: вода попала во впуск"), 4.0)
		2:
			_show_hud_toast(Loc.t("HYDROLOCK! Water in the cylinders, engine destroyed", "ГИДРОУДАР! Вода в цилиндрах, двигатель разрушен"), 6.0)
		3:
			_show_hud_toast(Loc.t("The fire was put out by water", "Пожар потушен водой"), 4.0)
		4:
			_show_hud_toast(Loc.t("LAVA! Pull vehicle out before explosion!", "ЛАВА! Вытащите транспорт до взрыва!"), 4.5)
	if bool(t.get("hydrolocked", false)) or not bool(t.get("has_ice_engine", false)):
		return
	var depth := float(t.get("intake_depth", -9.0))
	if bool(t.get("engine_running", false)) and depth > -0.12 and _flood_warn_cd <= 0.0:
		_flood_warn_cd = 6.0
		_show_hud_toast(Loc.t("Water at the air intake: slow down", "Вода у воздухозаборника: сбавьте скорость"), 3.0)
	if bool(t.get("engine_flooded", false)) and bool(t.get("starter_active", false)):
		if not _flood_crank_hint_shown:
			_flood_crank_hint_shown = true
			if depth > 0.0:
				_show_hud_toast(Loc.t("The air intake is under water: the engine will not start", "Воздухозаборник под водой: двигатель не заведётся"), 4.0)
			else:
				_show_hud_toast(Loc.t("Engine flooded: keep cranking to pump the water out", "Двигатель залит: крутите стартер, чтобы выгнать воду"), 4.0)
	elif not bool(t.get("engine_flooded", false)):
		_flood_crank_hint_shown = false
