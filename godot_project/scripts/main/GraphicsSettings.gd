extends RefCounted
## Graphics presets / quality application (render scale, shadows, AA, env, view distance)
## and persistent settings load/save (user://rixof_settings.cfg).
## Functions moved out of Main.gd verbatim; Main keeps thin forwarding stubs with the same names.
## All scene state still lives on Main and is accessed through `main`.

var main: Main


func _init(m: Main) -> void:
	main = m


# ----------------------------------------------------------------------------
# Persistent Settings + Garage Category Filters + Universal On-Device MODS UI
# ----------------------------------------------------------------------------
func _load_persistent_settings() -> void:
	main.language_code = Loc.detect_system_language()
	var cfg := ConfigFile.new()
	if cfg.load(Main.SETTINGS_CFG_PATH) == OK:
		if cfg.has_section_key("general", "language"):
			var saved_lang := str(cfg.get_value("general", "language", main.language_code)).to_lower()
			main.language_code = "ru" if saved_lang.begins_with("ru") else "en"
		main.replay.enabled = bool(cfg.get_value("gameplay", "instant_replay", true))
		main.replay.length = int(cfg.get_value("gameplay", "replay_seconds", 15))
		main.camera_static = true
		main.cam_auto_return = bool(cfg.get_value("gameplay", "cam_auto_return", true))
		main.cam_reverse_look = bool(cfg.get_value("gameplay", "cam_reverse_look", true))
		main.node_grab_mesh_visible = bool(cfg.get_value("gameplay", "node_grab_mesh_visible", true))
		main.live_repair_enabled = bool(cfg.get_value("gameplay", "live_repair_enabled", false))
		main.fire_enabled = bool(cfg.get_value("gameplay", "fire_enabled", true))
		main.occupants.driver_enabled = bool(cfg.get_value("gameplay", "driver_in_cabin", true))
		main.occupants.driver_eyes = bool(cfg.get_value("gameplay", "driver_eyes", false))
		main.freecam_speed_idx = clampi(int(cfg.get_value("gameplay", "freecam_speed", 4)), 0, Main.FREECAM_SPEEDS.size() - 1)
		main.occupants.load_cfg(cfg)
		main.show_cockpit_hud_gauges = bool(cfg.get_value("gameplay", "show_cockpit_hud_gauges", true))
		main.photo_watermark_enabled = bool(cfg.get_value("gameplay", "photo_watermark_enabled", true))
		main.mech_panel_auto_open = bool(cfg.get_value("gameplay", "mech_panel_auto_open", false))
		# Migration 1: builds before 1.5.2 saved auto-open = ON as the old default; switch it off once.
		if int(cfg.get_value("general", "settings_migration", 0)) < 1:
			main.mech_panel_auto_open = false
		main.commands_view_list = bool(cfg.get_value("gameplay", "commands_view_list", false))
		var sc_choice: Variant = cfg.get_value("garage", "section_configs", {})
		main.section_config_choice = (sc_choice as Dictionary).duplicate() if sc_choice is Dictionary else {}
		var ds_choice: Variant = cfg.get_value("maps", "default_spawns", {})
		main.map_default_spawns = (ds_choice as Dictionary).duplicate() if ds_choice is Dictionary else {}
		main.steering_mode = clampi(int(cfg.get_value("controls", "steering_mode", 0)), 0, 2)
		main.tilt_sensitivity = clampf(float(cfg.get_value("controls", "tilt_sensitivity", 1.0)), 0.5, 2.0)
		main.saved_slowmo_scale = clampf(float(cfg.get_value("gameplay", "saved_slowmo_scale", 0.50)), 0.05, 0.90)
		main.camera_fov_exterior = clampf(float(cfg.get_value("camera", "fov_exterior", 65.0)), 45.0, 110.0)
		main.camera_fov_cockpit = clampf(float(cfg.get_value("camera", "fov_cockpit", 76.0)), 50.0, 115.0)
		main.camera_dynamic_fpv = bool(cfg.get_value("camera", "dynamic_fpv", false))
		main.audio_acoustics_enabled = bool(cfg.get_value("audio", "acoustics_enabled", true))
		main.mix_engine_volume = clampf(float(cfg.get_value("audio", "engine_volume", 1.0)), 0.0, 1.5)
		main.mix_effects_volume = clampf(float(cfg.get_value("audio", "effects_volume", 1.0)), 0.0, 1.5)
		if main.vehicle_audio != null and main.vehicle_audio.has_method("set_mix"):
			main.vehicle_audio.set_mix(main.mix_engine_volume, main.mix_effects_volume)
		main.tracks_lifetime_idx = clampi(int(cfg.get_value("graphics", "tracks_lifetime_idx", 1)), 0, 3)
		main.dynamic_target_fps = int(cfg.get_value("graphics", "dynamic_target_fps", 0))
		if main.dynamic_target_fps not in Main.DYNAMIC_TARGETS:
			main.dynamic_target_fps = 0
		main.frame_limit = int(cfg.get_value("graphics", "frame_limit", 60))
		main.time_hours = fposmod(float(cfg.get_value("graphics", "time_hours", Main.LIGHTING.hour_for_mode(int(cfg.get_value("graphics", "time_of_day", 0))))), 24.0)
		main.time_flow_enabled = bool(cfg.get_value("graphics", "time_flow_enabled", false))
		main._tod_weights = Main.LIGHTING.tod_weights(main.time_hours)
		main.time_of_day = Main.LIGHTING.phase(main._tod_weights)
		main.light_exposure_scale = clampf(float(cfg.get_value("graphics", "light_exposure_scale", 1.0)), 0.70, 1.35)
		main.light_shadow_dist_idx = clampi(int(cfg.get_value("graphics", "light_shadow_dist_idx", 1)), 0, 2)
		main.light_dynamic_headlights = bool(cfg.get_value("graphics", "light_dynamic_headlights", true))
		main.light_bloom_enabled = bool(cfg.get_value("graphics", "light_bloom_enabled", OS.get_name() != "Android"))
		main.scratches_enabled = bool(cfg.get_value("graphics", "scratches_enabled", true))
		if not Main.FRAME_LIMITS.has(main.frame_limit):
			main.frame_limit = 60
		main.aa_mode = clampi(int(cfg.get_value("graphics", "aa_mode", 0)), 0, Main.AA_LABELS.size() - 1)
		if cfg.has_section_key("graphics", "gfx_preset"):
			main._has_saved_gfx_settings = true
			var saved_schema := int(cfg.get_value("graphics", "gfx_schema_v", 1))
			main.gfx_preset = clampi(int(cfg.get_value("graphics", "gfx_preset", 3)), 0, Main.GFX_PRESET_LABELS.size() - 1)
			if saved_schema < Main.GFX_SCHEMA_VERSION and main.gfx_preset <= 3:
				# Upgrade stale pre-1.1 preset values (e.g. old MEDIUM 85%/mirrors ON) to the optimized 1.1 preset table
				_load_preset_defaults_only(main.gfx_preset)
				cfg.set_value("graphics", "gfx_schema_v", Main.GFX_SCHEMA_VERSION)
				cfg.set_value("graphics", "render_scale_idx", main.render_scale_idx)
				cfg.set_value("graphics", "shadow_quality", main.shadow_quality)
				cfg.set_value("graphics", "view_distance_idx", main.view_distance_idx)
				cfg.set_value("graphics", "tire_smoke_quality", main.tire_smoke_quality)
				cfg.set_value("graphics", "skidmarks_quality", main.skidmarks_quality)
				cfg.set_value("graphics", "reflections_quality", main.reflections_quality)
				cfg.set_value("graphics", "mirrors_quality", main.mirrors_quality)
				cfg.save(Main.SETTINGS_CFG_PATH)
			else:
				main.render_scale_idx = clampi(int(cfg.get_value("graphics", "render_scale_idx", 4)), 0, Main.RENDER_SCALE_VALUES.size() - 1)
				main.shadow_quality = clampi(int(cfg.get_value("graphics", "shadow_quality", 2)), 0, 2)
				main.view_distance_idx = clampi(int(cfg.get_value("graphics", "view_distance_idx", 3)), 0, Main.VIEW_DIST_FAR.size() - 1)
				main.tire_smoke_quality = clampi(int(cfg.get_value("graphics", "tire_smoke_quality", 2)), 0, Main.TIRE_FX.SMOKE_ULTRA)
				main.skidmarks_quality = clampi(int(cfg.get_value("graphics", "skidmarks_quality", 2)), 0, 3)
				main.reflections_quality = clampi(int(cfg.get_value("graphics", "reflections_quality", 2)), 0, 3)
				main.mirrors_quality = clampi(int(cfg.get_value("graphics", "mirrors_quality", 2)), 0, 3)
		var anchor: Variant = cfg.get_value("hud", "gauge_anchor", main.gauge_anchor)
		if anchor is Vector2 and anchor.is_finite():
			main.gauge_anchor = anchor.clamp(Vector2.ZERO, Vector2.ONE)
		main.gauge_zoom = clampf(float(cfg.get_value("hud", "gauge_zoom", 1.0)), 0.6, 1.6)
		var def_edge := 20.0 if (OS.get_name() in ["Android", "iOS"]) else 0.0
		main.hud_edge_margin = clampf(float(cfg.get_value("hud", "edge_margin", def_edge)), 0.0, 80.0)
		main.hud_custom_layout.clear()
		if cfg.has_section("hud_layout"):
			for item_id in Main.HUD_LAYOUT_BASE_SIZES.keys():
				if cfg.has_section_key("hud_layout", item_id + "_anchor") or cfg.has_section_key("hud_layout", item_id + "_scale"):
					var a_v: Variant = cfg.get_value("hud_layout", item_id + "_anchor", Vector2(0.5, 1.0))
					var s_v: float = clampf(float(cfg.get_value("hud_layout", item_id + "_scale", 1.0)), 0.55, 1.85)
					if a_v is Vector2 and a_v.is_finite():
						main.hud_custom_layout[item_id] = {"anchor": (a_v as Vector2).clamp(Vector2.ZERO, Vector2.ONE), "scale": s_v}
		main.show_fps_counter = bool(cfg.get_value("hud", "show_fps_counter", false))
		main.survey_map_pref = clampi(int(cfg.get_value("hud", "survey_map_mode", 1)), 0, 1)
		main.survey_map_small_zoom = clampi(int(cfg.get_value("hud", "survey_map_small_zoom", 2)), 0, 4)
		main.winter_mode = bool(cfg.get_value("graphics", "winter_mode", false))
		if cfg.has_section_key("weather", "state"):
			main.weather.from_save(cfg.get_value("weather", "state"))
		else:
			main.snowfall_level = clampi(int(cfg.get_value("graphics", "snowfall_level", 1)), 0, 2)
		if main.radio != null:
			main.radio.load_cfg(cfg)
		if main.traffic != null:
			main.traffic.load_cfg(cfg)
		if main.vehicle_ai != null:
			main.vehicle_ai.load_cfg(cfg)
		main.snow_depth_level = clampi(int(cfg.get_value("graphics", "snow_depth_level", 2)), 0, 3)
		main.show_vehicle_name = bool(cfg.get_value("hud", "show_vehicle_name", false))
		main.show_damage_counter = bool(cfg.get_value("hud", "show_damage_counter", true))
		main.show_damage_diagram = bool(cfg.get_value("hud", "show_damage_diagram", true))
		main.show_dummy_injury_panel = bool(cfg.get_value("hud", "show_dummy_injury_panel", false))
		var clean_v17 := bool(cfg.get_value("hud", "widgets_default_clean_v17", false))
		main.show_brake_temp_widget = bool(cfg.get_value("hud", "show_brake_temp_widget", false)) if clean_v17 else false
		main.show_tire_temp_widget = bool(cfg.get_value("hud", "show_tire_temp_widget", false))
		main.show_g_meter_widget = bool(cfg.get_value("hud", "show_g_meter_widget", false))
		main.show_perf_timer_widget = bool(cfg.get_value("hud", "show_perf_timer_widget", false))
		main.show_drivetrain_widget = bool(cfg.get_value("hud", "show_drivetrain_widget", false))
		main.show_messages_widget = bool(cfg.get_value("hud", "show_messages_widget", true))
		if not clean_v17:
			cfg.set_value("hud", "widgets_default_clean_v17", true)
			cfg.set_value("hud", "show_brake_temp_widget", false)
			cfg.save(Main.SETTINGS_CFG_PATH)
		main.hud_minimal_gauges = bool(cfg.get_value("hud", "minimal_gauges", true))
		if main.gauge_cluster != null:
			main.gauge_cluster.minimal_mode = main.hud_minimal_gauges
		main.ui_theme_id = str(cfg.get_value("ui", "theme_id", "graphite"))
		main.ui_theme_chosen = bool(cfg.get_value("ui", "theme_chosen", false))
		RixofUI.apply_theme(main.ui_theme_id)
		main.developer_mode = bool(cfg.get_value("mods", "developer_mode", false))
		var saved_url := str(cfg.get_value("mods", "api_base_url", "https://repo-rixof.nyxora.top")).strip_edges().trim_suffix("/")
		if saved_url.is_empty() or saved_url == "https://mods.skrinvex.com":
			saved_url = "https://repo-rixof.nyxora.top"
			cfg.set_value("mods", "api_base_url", saved_url)
			cfg.save(Main.SETTINGS_CFG_PATH)
		main.modhub_api_url = saved_url
		main.pc_show_touch_hud = bool(cfg.get_value("controls", "pc_show_touch_hud", false))
		main.analog_pedals = bool(cfg.get_value("controls", "analog_pedals", false))
		main.analog_clutch = bool(cfg.get_value("controls", "analog_clutch", true))
		main.kb_steer_fast = bool(cfg.get_value("controls", "kb_steer_fast", true))
		main.gearbox_mode = clampi(int(cfg.get_value("controls", "gearbox_mode", 0)), 0, 2)
		main.brake_reverses = bool(cfg.get_value("controls", "brake_reverses", false))
		main.mp_nickname = Main.MULTIPLAYER_CLIENT_SCRIPT.filter_nickname(str(cfg.get_value("multiplayer", "nickname", "")))
		main.mp_nickname_set = bool(cfg.get_value("multiplayer", "nickname_set", false)) and bool(Main.MULTIPLAYER_CLIENT_SCRIPT.validate_nickname(main.mp_nickname)["ok"])
		var saved_mp_url := str(cfg.get_value("multiplayer", "server_url", Main.MULTIPLAYER_CLIENT_SCRIPT.DEFAULT_SERVER_URL)).strip_edges().trim_suffix("/")
		main.mp_server_url = saved_mp_url if not saved_mp_url.is_empty() else Main.MULTIPLAYER_CLIENT_SCRIPT.DEFAULT_SERVER_URL
	Loc.set_lang(main.language_code)

func _save_persistent_settings() -> void:
	var cfg := ConfigFile.new()
	cfg.load(Main.SETTINGS_CFG_PATH)
	cfg.set_value("general", "language", main.language_code)
	cfg.set_value("gameplay", "instant_replay", main.replay.enabled)
	cfg.set_value("gameplay", "replay_seconds", main.replay.length)
	cfg.set_value("general", "settings_migration", 1)
	cfg.set_value("gameplay", "camera_static", main.camera_static)
	cfg.set_value("gameplay", "cam_auto_return", main.cam_auto_return)
	cfg.set_value("gameplay", "cam_reverse_look", main.cam_reverse_look)
	cfg.set_value("gameplay", "node_grab_mesh_visible", main.node_grab_mesh_visible)
	cfg.set_value("gameplay", "live_repair_enabled", main.live_repair_enabled)
	cfg.set_value("gameplay", "fire_enabled", main.fire_enabled)
	cfg.set_value("gameplay", "driver_in_cabin", main.occupants.driver_enabled)
	cfg.set_value("gameplay", "driver_eyes", main.occupants.driver_eyes)
	cfg.set_value("gameplay", "freecam_speed", main.freecam_speed_idx)
	main.occupants.save_cfg(cfg)
	cfg.set_value("gameplay", "show_cockpit_hud_gauges", main.show_cockpit_hud_gauges)
	cfg.set_value("hud", "show_fps_counter", main.show_fps_counter)
	cfg.set_value("hud", "survey_map_mode", main.survey_map_pref)
	cfg.set_value("hud", "survey_map_small_zoom", main.survey_map_small_zoom)
	cfg.set_value("graphics", "winter_mode", main.winter_mode)
	cfg.set_value("graphics", "snowfall_level", main.snowfall_level)
	cfg.set_value("weather", "state", main.weather.to_save())
	cfg.set_value("graphics", "snow_depth_level", main.snow_depth_level)
	cfg.set_value("hud", "show_vehicle_name", main.show_vehicle_name)
	cfg.set_value("hud", "show_damage_counter", main.show_damage_counter)
	cfg.set_value("hud", "show_damage_diagram", main.show_damage_diagram)
	cfg.set_value("hud", "show_dummy_injury_panel", main.show_dummy_injury_panel)
	cfg.set_value("hud", "widgets_default_clean_v17", true)
	cfg.set_value("hud", "show_brake_temp_widget", main.show_brake_temp_widget)
	cfg.set_value("hud", "show_tire_temp_widget", main.show_tire_temp_widget)
	cfg.set_value("hud", "show_g_meter_widget", main.show_g_meter_widget)
	cfg.set_value("hud", "show_perf_timer_widget", main.show_perf_timer_widget)
	cfg.set_value("hud", "show_drivetrain_widget", main.show_drivetrain_widget)
	cfg.set_value("hud", "show_messages_widget", main.show_messages_widget)
	cfg.set_value("gameplay", "photo_watermark_enabled", main.photo_watermark_enabled)
	cfg.set_value("gameplay", "mech_panel_auto_open", main.mech_panel_auto_open)
	cfg.set_value("gameplay", "commands_view_list", main.commands_view_list)
	cfg.set_value("garage", "section_configs", main.section_config_choice)
	cfg.set_value("maps", "default_spawns", main.map_default_spawns)
	cfg.set_value("gameplay", "saved_slowmo_scale", main.saved_slowmo_scale)
	cfg.set_value("camera", "fov_exterior", main.camera_fov_exterior)
	cfg.set_value("camera", "fov_cockpit", main.camera_fov_cockpit)
	cfg.set_value("camera", "dynamic_fpv", main.camera_dynamic_fpv)
	cfg.set_value("audio", "acoustics_enabled", main.audio_acoustics_enabled)
	cfg.set_value("audio", "engine_volume", main.mix_engine_volume)
	cfg.set_value("audio", "effects_volume", main.mix_effects_volume)
	cfg.set_value("controls", "steering_mode", main.steering_mode)
	cfg.set_value("controls", "tilt_sensitivity", main.tilt_sensitivity)
	cfg.set_value("graphics", "tracks_lifetime_idx", main.tracks_lifetime_idx)
	cfg.set_value("graphics", "light_exposure_scale", main.light_exposure_scale)
	cfg.set_value("graphics", "light_shadow_dist_idx", main.light_shadow_dist_idx)
	cfg.set_value("graphics", "light_dynamic_headlights", main.light_dynamic_headlights)
	cfg.set_value("graphics", "light_bloom_enabled", main.light_bloom_enabled)
	cfg.set_value("graphics", "scratches_enabled", main.scratches_enabled)
	if cfg.has_section_key("gameplay", "simplified_physics"):
		cfg.erase_section_key("gameplay", "simplified_physics")
	cfg.set_value("graphics", "frame_limit", main.frame_limit)
	cfg.set_value("graphics", "dynamic_target_fps", main.dynamic_target_fps)
	cfg.set_value("graphics", "time_of_day", main.time_of_day)
	cfg.set_value("graphics", "time_hours", main.time_hours)
	cfg.set_value("graphics", "time_flow_enabled", main.time_flow_enabled)
	cfg.set_value("graphics", "gfx_schema_v", Main.GFX_SCHEMA_VERSION)
	cfg.set_value("graphics", "gfx_preset", main.gfx_preset)
	cfg.set_value("graphics", "render_scale_idx", main.render_scale_idx)
	cfg.set_value("graphics", "aa_mode", main.aa_mode)
	cfg.set_value("graphics", "shadow_quality", main.shadow_quality)
	cfg.set_value("graphics", "view_distance_idx", main.view_distance_idx)
	cfg.set_value("graphics", "tire_smoke_quality", main.tire_smoke_quality)
	cfg.set_value("graphics", "skidmarks_quality", main.skidmarks_quality)
	cfg.set_value("graphics", "reflections_quality", main.reflections_quality)
	cfg.set_value("graphics", "mirrors_quality", main.mirrors_quality)
	cfg.set_value("hud", "gauge_anchor", main.gauge_anchor)
	cfg.set_value("hud", "gauge_zoom", main.gauge_zoom)
	cfg.set_value("hud", "edge_margin", main.hud_edge_margin)
	cfg.set_value("hud", "minimal_gauges", main.hud_minimal_gauges)
	cfg.set_value("ui", "theme_id", main.ui_theme_id)
	cfg.set_value("ui", "theme_chosen", main.ui_theme_chosen)
	if cfg.has_section("hud_layout"):
		cfg.erase_section("hud_layout")
	for item_id in main.hud_custom_layout.keys():
		var ent: Dictionary = main.hud_custom_layout[item_id]
		if ent.has("anchor") and ent["anchor"] is Vector2:
			cfg.set_value("hud_layout", str(item_id) + "_anchor", ent["anchor"])
		if ent.has("scale"):
			cfg.set_value("hud_layout", str(item_id) + "_scale", float(ent["scale"]))
	cfg.set_value("mods", "developer_mode", main.developer_mode)
	cfg.set_value("mods", "api_base_url", main.modhub_api_url)
	cfg.set_value("controls", "pc_show_touch_hud", main.pc_show_touch_hud)
	cfg.set_value("controls", "analog_pedals", main.analog_pedals)
	cfg.set_value("controls", "analog_clutch", main.analog_clutch)
	cfg.set_value("controls", "kb_steer_fast", main.kb_steer_fast)
	cfg.set_value("controls", "gearbox_mode", main.gearbox_mode)
	cfg.set_value("controls", "brake_reverses", main.brake_reverses)
	cfg.set_value("multiplayer", "nickname", main.mp_nickname)
	cfg.set_value("multiplayer", "nickname_set", main.mp_nickname_set)
	cfg.set_value("multiplayer", "server_url", main.mp_server_url)
	if main.radio != null:
		main.radio.save_cfg(cfg)
	if main.traffic != null:
		main.traffic.save_cfg(cfg)
	if main.vehicle_ai != null:
		main.vehicle_ai.save_cfg(cfg)
	cfg.save(Main.SETTINGS_CFG_PATH)

func _load_preset_defaults_only(preset_idx: int) -> void:
	main.gfx_preset = clampi(preset_idx, 0, 3)
	if main.gfx_preset == 0: # VERY LOW: Maximum FPS for low-end GPUs (50% 3D scale, no shadows/FX/clutter, tight LOD)
		main.render_scale_idx = 0 # 50%
		main.shadow_quality = 0   # OFF
		main.view_distance_idx = 0 # VERY NEAR (200m)
		main.tire_smoke_quality = 0
		main.skidmarks_quality = 0
		main.reflections_quality = 0
		main.mirrors_quality = 0
		main.light_shadow_dist_idx = 0
		main.light_dynamic_headlights = false
		main.light_bloom_enabled = false
	elif main.gfx_preset == 1: # LOW: High mobile FPS, crisp 65% 3D, shadows & reflections OFF
		main.render_scale_idx = 1 # 65%
		main.shadow_quality = 0   # OFF
		main.view_distance_idx = 1 # NEAR (320m)
		main.tire_smoke_quality = 1
		main.skidmarks_quality = 1
		main.reflections_quality = 0
		main.mirrors_quality = 0
		main.light_shadow_dist_idx = 0
		main.light_dynamic_headlights = true
		main.light_bloom_enabled = false
	elif main.gfx_preset == 2: # MEDIUM: Smooth mobile default (crisp native HUD + 75% 3D + vehicle shadow, zero 6-face probe stalls)
		main.render_scale_idx = 2 # 75%
		main.shadow_quality = 1   # LOW
		main.view_distance_idx = 2 # MEDIUM (420m)
		main.tire_smoke_quality = 1
		main.skidmarks_quality = 2
		main.reflections_quality = 0
		main.mirrors_quality = 0
		main.light_shadow_dist_idx = 1
		main.light_dynamic_headlights = true
		main.light_bloom_enabled = false
	else: # HIGH: Full resolution + extended shadows & far view distance + real-time reflections & mirrors
		main.render_scale_idx = 4 # 100%
		main.shadow_quality = 2   # HIGH
		main.view_distance_idx = 3 # FAR (880m)
		main.tire_smoke_quality = 2
		main.skidmarks_quality = 2
		main.reflections_quality = 3
		main.mirrors_quality = 2
		main.light_shadow_dist_idx = 1 if OS.get_name() == "Android" else 2
		main.light_dynamic_headlights = true
		main.light_bloom_enabled = (OS.get_name() != "Android")

func _apply_graphics_preset(preset_idx: int) -> void:
	_load_preset_defaults_only(preset_idx)
	if main.tire_effects != null:
		main._apply_smoke_quality()
		main.tire_effects.set_skid_quality(main.skidmarks_quality)
	main._probe_force_refresh = true
	_apply_graphics_settings()

func _sync_gfx_preset_state() -> void:
	if main.render_scale_idx == 0 and main.shadow_quality == 0 and main.view_distance_idx == 0 and main.tire_smoke_quality == 0 and main.skidmarks_quality == 0 and main.reflections_quality == 0 and main.mirrors_quality == 0:
		main.gfx_preset = 0
	elif main.render_scale_idx == 1 and main.shadow_quality == 0 and main.view_distance_idx == 1 and main.tire_smoke_quality == 1 and main.skidmarks_quality == 1 and main.reflections_quality == 0 and main.mirrors_quality == 0:
		main.gfx_preset = 1
	elif main.render_scale_idx == 2 and main.shadow_quality == 1 and main.view_distance_idx == 2 and main.tire_smoke_quality == 1 and main.skidmarks_quality == 2 and main.reflections_quality == 0 and main.mirrors_quality == 0:
		main.gfx_preset = 2
	elif main.render_scale_idx == 4 and main.shadow_quality == 2 and main.view_distance_idx == 3 and main.tire_smoke_quality == 2 and main.skidmarks_quality == 2 and main.reflections_quality == 3 and main.mirrors_quality == 2:
		main.gfx_preset = 3
	else:
		main.gfx_preset = 4 # CUSTOM

## Preset-dependent environment values. Runs after every atmosphere update, so the running clock
## cannot undo them (fog range, ambient level, skipped post-process pass) between two settings changes.
func _apply_env_quality() -> void:
	var far_q: float = float(Main.VIEW_DIST_FAR[clampi(main.view_distance_idx, 0, Main.VIEW_DIST_FAR.size() - 1)])
	if main.world_env != null and main.world_env.environment != null:
		var env := main.world_env.environment
		env.fog_depth_end = far_q * 0.98
		# Like upstream initFog, the fog only covers the last stretch before the far plane instead of hazing the whole map.
		env.fog_depth_begin = far_q * 0.58 if far_q >= 400.0 else (far_q * 0.45)
		env.glow_enabled = main.light_bloom_enabled
		env.fog_enabled = (main.gfx_preset >= 1)
		# CRITICAL MOBILE GPU WIN: skip full-screen HDR color-adjustment post-process pass on VERY LOW / LOW / MEDIUM
		# unless the player explicitly moved the Exposure slider away from 100%!
		var exp_val := clampf(main.light_exposure_scale, 0.70, 1.35)
		env.adjustment_brightness = exp_val
		env.adjustment_enabled = (main.gfx_preset >= 3) or (absf(exp_val - 1.0) > 0.015)
		# Skip heavy per-pixel Sky IBL radiance cubemap lookups on VERY LOW / LOW when reflections are OFF!
		if main.gfx_preset <= 1 and main.reflections_quality <= 0:
			env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
			env.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
			Main.LIGHTING.apply_tonemap(env, main.gfx_preset)
			# Compensate for disabled sky radiance IBL so shaded sides of dark cars stay crisp & readable
			env.ambient_light_energy = Main.LIGHTING.blend(main._tod_weights, 0.74, 0.58, 0.24)
			# Nothing samples the radiance map now, but the sky background still re-filters it whenever the
			# running clock recolours the sky: keep it at the smallest size.
			if env.sky != null and env.sky.radiance_size != Sky.RADIANCE_SIZE_32:
				env.sky.radiance_size = Sky.RADIANCE_SIZE_32
		else:
			env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
			env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
			Main.LIGHTING.apply_tonemap(env, main.gfx_preset)
			env.ambient_light_energy = Main.LIGHTING.blend(main._tod_weights, 0.48, 0.46, 0.22)
			var want_rad := Sky.RADIANCE_SIZE_64 if (OS.has_feature("mobile") and main.gfx_preset == 2 and main.reflections_quality <= 0) else Sky.RADIANCE_SIZE_256
			if env.sky != null and env.sky.radiance_size != want_rad:
				env.sky.radiance_size = want_rad

## VERY LOW / LOW: the cheaper shader paths for weak GPUs (CUSTOM counts as low when its render scale is).
func _low_gpu_preset() -> bool:
	return main.gfx_preset <= 1 or (main.gfx_preset == 4 and main.render_scale_idx <= 1)

## Materials built with a "shader_low" variant (terrain splat, water) use it on the low presets.
## The uniforms live on the material, so swapping the shader keeps textures and parameters.
func _select_shader_variant(mat: Material) -> void:
	if mat == null or not mat.has_meta("shader_low") or not (mat is ShaderMaterial):
		return
	var sm := mat as ShaderMaterial
	var want: Shader = sm.get_meta("shader_low") if _low_gpu_preset() else sm.get_meta("shader_full")
	if sm.has_meta("winter_capable"):
		want = main._winter.terrain_variant(sm, want)
	if sm.shader != want:
		sm.shader = want

func _reset_dynamic_resolution() -> void:
	main._scale_pressure = 0.0
	main.get_viewport().scaling_3d_scale = Main.RENDER_SCALE_VALUES[main.render_scale_idx]

func apply_sun_shadows() -> void:
	var quality := maxi(0, main.shadow_quality - 1) if main._gpu_relief else main.shadow_quality
	# 2. Directional Sun Shadows (ZERO effect on physics or vehicle sky reflections!)
	var is_mob_sh := (OS.get_name() == "Android" or OS.get_name() == "iOS")
	# Desktop HIGH follows Rigs of Rods PSSM: the whole visible scene is shadowed, not only the car's surroundings.
	var sh_dist_values: Array = [40.0, 75.0, 130.0]
	if quality >= 2 and not is_mob_sh:
		sh_dist_values = [70.0, 150.0, 320.0]
	var sh_dist_base: float = float(sh_dist_values[clampi(main.light_shadow_dist_idx, 0, 2)])
	if main.sun_light != null:
		if quality <= 0:
			main.sun_light.shadow_enabled = false
		elif quality == 1:
			# LOW: one tight vehicle-focused orthogonal map. Mobile keeps the 1-tap hard filter; the desktop uses
			# enough PCF taps that the per-pixel sample rotation no longer shows as noise.
			RenderingServer.directional_shadow_atlas_set_size(768 if is_mob_sh else 2048, true)
			RenderingServer.directional_soft_shadow_filter_set_quality(
				RenderingServer.SHADOW_QUALITY_HARD if is_mob_sh else RenderingServer.SHADOW_QUALITY_SOFT_MEDIUM
			)
			main.sun_light.shadow_enabled = true
			main.sun_light.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
			main.sun_light.directional_shadow_blend_splits = false
			main.sun_light.directional_shadow_max_distance = clampf(sh_dist_base * (0.45 if is_mob_sh else 0.55), 22.0, 65.0)
			main.sun_light.directional_shadow_fade_start = 0.78
			main.sun_light.shadow_bias = 0.12
			main.sun_light.shadow_normal_bias = 3.5
			main.sun_light.shadow_blur = 0.9 if is_mob_sh else 0.8
		elif is_mob_sh:
			# HIGH on mobile: 2048 2-split cascades (longer shadow range than MEDIUM), hard filter like MEDIUM.
			# The Mobile renderer compiles soft directional shadows into every lit shader (specialization
			# constant); on Adreno 642L the vehicle paint program with soft cascades failed and car bodies
			# disappeared from the colour pass. Hard filtering keeps that program the size MEDIUM uses.
			RenderingServer.directional_shadow_atlas_set_size(2048, true)
			RenderingServer.directional_soft_shadow_filter_set_quality(RenderingServer.SHADOW_QUALITY_HARD)
			main.sun_light.shadow_enabled = true
			main.sun_light.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
			main.sun_light.directional_shadow_split_1 = 0.18
			main.sun_light.directional_shadow_blend_splits = true
			main.sun_light.directional_shadow_max_distance = sh_dist_base * 0.80
			main.sun_light.directional_shadow_fade_start = 0.80
			main.sun_light.shadow_bias = 0.12
			main.sun_light.shadow_normal_bias = 3.5
			main.sun_light.shadow_blur = 0.7
		else:
			# HIGH on desktop: 4096 atlas, 4 cascades, 16-tap filter.
			RenderingServer.directional_shadow_atlas_set_size(4096, false)
			RenderingServer.directional_soft_shadow_filter_set_quality(RenderingServer.SHADOW_QUALITY_SOFT_HIGH)
			main.sun_light.shadow_enabled = true
			main.sun_light.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
			main.sun_light.directional_shadow_split_1 = 0.06
			main.sun_light.directional_shadow_split_2 = 0.17
			main.sun_light.directional_shadow_split_3 = 0.42
			main.sun_light.directional_shadow_blend_splits = true
			main.sun_light.directional_shadow_max_distance = sh_dist_base
			main.sun_light.directional_shadow_fade_start = 0.85
			main.sun_light.shadow_bias = 0.10
			main.sun_light.shadow_normal_bias = 3.5
			main.sun_light.shadow_blur = 1.0

func _apply_graphics_settings() -> void:
	main._set_gpu_relief(false)
	main._scale_pressure = 0.0
	# 1. 3D Viewport Render Scale (2D HUD stays 100% crisp native resolution!)
	var vp := main.get_viewport()
	if vp != null:
		var is_mob_vp := (OS.get_name() == "Android" or OS.get_name() == "iOS")
		var rs: float = float(Main.RENDER_SCALE_VALUES[clampi(main.render_scale_idx, 0, Main.RENDER_SCALE_VALUES.size() - 1)])
		# FSR 1 is only available in Forward+, including on desktop.
		vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR if (rs < 0.999 and not is_mob_vp and RenderingServer.get_current_rendering_method() == "forward_plus") else Viewport.SCALING_3D_MODE_BILINEAR
		vp.scaling_3d_scale = rs
		# Anti-aliasing: without it every edge, fence and distant tree crawls and reads as grain.
		var aa := main.aa_mode
		if aa == 0:
			if main.gfx_preset == 0:
				aa = 1
			elif main.gfx_preset == 1:
				aa = 2
			elif main.gfx_preset <= 3:
				aa = 3 # 2x MSAA costs next to nothing; 4x stays a manual choice
			else:
				aa = 2 if rs < 0.999 else 3
		vp.msaa_3d = Viewport.MSAA_4X if aa == 4 else (Viewport.MSAA_2X if aa == 3 else Viewport.MSAA_DISABLED)
		vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA if aa == 2 and RenderingServer.get_current_rendering_method() != "gl_compatibility" else Viewport.SCREEN_SPACE_AA_DISABLED
		vp.use_debanding = (main.gfx_preset >= 1)
		# Anisotropic filtering on the grazing-angle terrain is among the most expensive things a weak iGPU
		# does every frame: off on VERY LOW, 2x on LOW and on phones up to MEDIUM, the project default (8x desktop / 4x mobile) above.
		if main.gfx_preset == 0:
			vp.anisotropic_filtering_level = Viewport.ANISOTROPY_DISABLED
		elif _low_gpu_preset() or (is_mob_vp and main.gfx_preset == 2):
			vp.anisotropic_filtering_level = Viewport.ANISOTROPY_2X
		else:
			vp.anisotropic_filtering_level = int(ProjectSettings.get_setting_with_override("rendering/textures/default_filters/anisotropic_filtering_level")) as Viewport.AnisotropicFiltering

	apply_sun_shadows()

	# 3. View Distance: Camera far plane, depth fog, terrain chunk culling & terrain object culling
	var vidx := clampi(main.view_distance_idx, 0, Main.VIEW_DIST_FAR.size() - 1)
	var far_d: float = float(Main.VIEW_DIST_FAR[vidx])
	var obj_scale: float = float(Main.VIEW_DIST_OBJ_SCALE[vidx])
	if main.camera != null:
		main.camera.far = far_d
	_apply_env_quality()
	for s in main.vehicle_slots:
		main._apply_vehicle_material_quality(s)
	main._update_vehicle_lod_visibility()
	var use_fast_t: bool = (main.gfx_preset <= 2)
	var use_mac_t: bool = (main.gfx_preset >= 2)
	if main.terrain_mesh_inst != null and main.terrain_mesh_inst.material_override is ShaderMaterial:
		var tmi_sm := main.terrain_mesh_inst.material_override as ShaderMaterial
		tmi_sm.set_shader_parameter("fast_terrain", use_fast_t)
		tmi_sm.set_shader_parameter("use_macro", use_mac_t)
		_select_shader_variant(tmi_sm)
	# The viewport anisotropy level does not reach every renderer (Compatibility), so map materials also drop
	# their anisotropic filter on the low presets.
	var obj_filter := BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS if _low_gpu_preset() else BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	for tm in main._terrain_textured_mats:
		if tm.texture_filter != obj_filter:
			tm.texture_filter = obj_filter
	if main.terrain_chunks_root != null:
		var chunk_vis_end: float = far_d + main._terrain_chunk_radius
		# All chunks share the material configured above.
		for ch in main.terrain_chunks_root.get_children():
			if ch is GeometryInstance3D:
				(ch as GeometryInstance3D).visibility_range_end = chunk_vis_end
		main._update_terrain_chunk_lod(true)
	if main.water_mesh_inst != null and is_instance_valid(main.water_mesh_inst):
		main.water_mesh_inst.visibility_range_end = far_d + 1600.0
		_select_shader_variant(main.water_mesh_inst.material_override)
	if main.terrain_objects_root != null:
		var hide_decor: bool = (main.gfx_preset == 0)
		var decor_shadows: bool = (main.shadow_quality >= 2 and not main._is_large_terrain)
		# Keep MEDIUM (shadow_quality == 1) fast with crisp vehicle-only shadows (no 14-150 map building shadow passes!)
		var env_building_shadows: bool = (main.shadow_quality >= 2)
		for ch in main.terrain_objects_root.get_children():
			if ch is GeometryInstance3D:
				var gi := ch as GeometryInstance3D
				var is_dec := ch.has_meta("is_minor_decor") and bool(ch.get_meta("is_minor_decor"))
				if is_dec:
					gi.visible = not hide_decor
					gi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if decor_shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				elif ch.has_meta("base_cast_shadow"):
					var want_sh := bool(ch.get_meta("base_cast_shadow")) and env_building_shadows
					gi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if want_sh else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				if ch.has_meta("base_vis_end"):
					var base_v: float = float(ch.get_meta("base_vis_end"))
					var arad: float = float(ch.get_meta("aabb_radius")) if ch.has_meta("aabb_radius") else 0.0
					if base_v > 0.0:
						gi.visibility_range_end = arad + base_v * obj_scale
	_apply_reflection_and_mirror_settings()

func _apply_reflection_and_mirror_settings() -> void:
	var boost := 0.0 if main.reflections_quality == 0 else (0.65 if main.reflections_quality == 1 else (0.85 if main.reflections_quality == 2 else 1.0))
	for s in main.vehicle_slots:
		for sm in s.get("shader_mats", []):
			if sm is ShaderMaterial:
				(sm as ShaderMaterial).set_shader_parameter("probe_reflect_boost", boost)
	if main._car_reflection_probe != null and is_instance_valid(main._car_reflection_probe):
		main._car_reflection_probe.visible = (main.reflections_quality > 0)
	main._probe_force_refresh = true
	main._rebuild_active_mirrors()
