extends RefCounted
## Scene lighting: per-terrain daylight, continuous time of day and tonemapping.
## Stateless helpers used by Main.gd; all inputs are passed explicitly.

const HOUR_DAY := 13.0
## The sun has a layer of its own, so a camera can leave it (and the pass of its shadows) out. See Main._sync_mirror_sun.
const SUN_LAYER := 1 << 18
const HOUR_SUNSET := 19.0
const HOUR_NIGHT := 23.0
const SUNRISE := 6.0
const SUNSET := 20.0

## Legacy saved setting / cycle button modes (0=day, 1=sunset, 2=night) -> clock hours.
static func hour_for_mode(mode: int) -> float:
	return [HOUR_DAY, HOUR_SUNSET, HOUR_NIGHT][clampi(mode, 0, 2)]

## Solar elevation in degrees for a clock hour (simple symmetric day arc, peak at 13:00).
static func sun_elevation(hours: float) -> float:
	var h := fposmod(hours, 24.0)
	var day_len := SUNSET - SUNRISE
	var t := (h - SUNRISE) / day_len
	if h < SUNRISE:
		t = (h + 24.0 - SUNRISE) / day_len
	return 60.0 * sin(t * PI)

## Blend weights for the dusk and night looks: {"dusk": 0..1, "night": 0..1}.
static func tod_weights(hours: float) -> Dictionary:
	var e := sun_elevation(hours)
	var night := smoothstep(0.0, -14.0, e) # civil twilight before full night
	var dusk := (1.0 - night) * smoothstep(28.0, 8.0, e)
	return {"dusk": dusk, "night": night}

## Discrete phase for code that only needs day/dusk/night (0/1/2).
static func phase(w: Dictionary) -> int:
	if float(w.get("night", 0.0)) >= 0.5:
		return 2
	if float(w.get("dusk", 0.0)) >= 0.35 or float(w.get("night", 0.0)) >= 0.2:
		return 1
	return 0

## Blend three values (day, dusk, night) by the weights.
static func blend(w: Dictionary, day, dusk, night):
	var v = lerp(day, dusk, float(w.get("dusk", 0.0)))
	return lerp(v, night, float(w.get("night", 0.0)))

static func format_clock(hours: float) -> String:
	var m := int(round(fposmod(hours, 24.0) * 60.0)) % 1440
	return "%02d:%02d" % [m / 60, m % 60]

## Tonemapper per graphics preset: AgX everywhere except the cheapest preset.
static func tonemap_for_preset(gfx_preset: int) -> int:
	return Environment.TONE_MAPPER_LINEAR if gfx_preset == 0 else Environment.TONE_MAPPER_AGX

static func apply_tonemap(env: Environment, gfx_preset: int) -> void:
	env.tonemap_mode = tonemap_for_preset(gfx_preset)
	# AgX desaturates and flattens more than the ACES look the scenes were tuned for.
	env.tonemap_agx_contrast = 1.38

## Terrain daylight (time of day not applied). Returns whether the terrain counts as large.
static func apply_terrain_daylight(env: Environment, sky_mat: ProceduralSkyMaterial, sun: DirectionalLight3D, t_entry: Dictionary) -> bool:
	var splat_d: Dictionary = t_entry.get("terrain_splat", {})
	var has_splat := not splat_d.is_empty()
	var is_ogre_multi := (str(splat_d.get("mode", "")) == "ogre_multi")
	var is_terrn2 := (str(t_entry.get("type", "")) == "terrn2")
	var is_legacy_desert := (not is_ogre_multi) and has_splat and bool(splat_d.get("desert_tint", false))
	var ws_a: Array = t_entry.get("world_size", [512.0, 1.0, 512.0])
	var max_w := maxf(float(ws_a[0]) if ws_a.size() >= 1 else 512.0, float(ws_a[2]) if ws_a.size() >= 3 else 512.0)

	if is_legacy_desert:
		# Legacy desert preset (only for old pre-ogre_multi desert manifests with desert_tint=true)
		sun.rotation_degrees = Vector3(-34.0, 42.0, 0.0)
		sun.light_color = Color(1.0, 0.91, 0.78)
		sun.light_energy = 0.98
		sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
		sun.directional_shadow_max_distance = 52.0
		sun.shadow_bias = 0.16
		sun.shadow_normal_bias = 3.5  # below ~3 sloped panels (bonnets, roofs) show shadow stripes
		env.ambient_light_color = Color(0.54, 0.60, 0.72)
		env.ambient_light_sky_contribution = 0.54
		env.ambient_light_energy = 0.48
		env.tonemap_exposure = 0.91
		env.fog_enabled = true
		env.fog_mode = Environment.FOG_MODE_DEPTH
		env.fog_light_color = Color(0.74, 0.65, 0.55)
		env.fog_light_energy = 0.86
		env.fog_sun_scatter = 0.28
		env.fog_density = 0.46
		env.fog_sky_affect = 0.24
		env.fog_depth_begin = 110.0
		env.fog_depth_end = 1100.0
		env.adjustment_enabled = true
		env.adjustment_brightness = 1.00
		env.adjustment_contrast = 1.06
		env.adjustment_saturation = 1.05
		if sky_mat != null:
			sky_mat.sky_top_color = Color(0.16, 0.30, 0.54)
			sky_mat.sky_horizon_color = Color(0.76, 0.67, 0.56)
			sky_mat.ground_bottom_color = Color(0.32, 0.25, 0.19)
			sky_mat.ground_horizon_color = Color(0.64, 0.54, 0.43)
	elif is_terrn2:
		# Rigs of Rods daylight (Terrain::initLight / initFog, non-Caelum sky): the main light is
		# directional along (0.785, -0.423, 0.453) and its colour is the .terrn2 AmbientColor.
		# SkyColor is a Rixof extension that only tints the procedural sky.
		var amb_a: Array = t_entry.get("ambient_color", [])
		var sky_a: Array = t_entry.get("sky_color", [])
		var sight_r := clampf(float(t_entry.get("sight_range", 2500.0)), 400.0, 5000.0)
		var map_light := Color(1.0, 1.0, 1.0)
		if amb_a is Array and amb_a.size() >= 3:
			map_light = Color(clampf(float(amb_a[0]), 0.0, 1.0), clampf(float(amb_a[1]), 0.0, 1.0), clampf(float(amb_a[2]), 0.0, 1.0))
		# Scene ambient stays a neutral sky fill (upstream uses a fixed grey), scaled by the map light
		# so dark/tinted AmbientColor maps keep their mood.
		var amb_col := Color(0.64, 0.68, 0.76) * Color(map_light.r, map_light.g, map_light.b).lerp(Color.WHITE, 0.25)
		var sky_hor := Color(0.66, 0.78, 0.90)
		var sky_top := Color(0.18, 0.38, 0.72)
		if sky_a is Array and sky_a.size() >= 3:
			var sr := clampf(float(sky_a[0]), 0.0, 1.0)
			var sg := clampf(float(sky_a[1]), 0.0, 1.0)
			var sb := clampf(float(sky_a[2]), 0.0, 1.0)
			sky_hor = Color(sr, sg, sb)
			sky_top = Color(sr * 0.45, sg * 0.62, minf(1.0, sb * 0.95))
		sun.global_transform.basis = Basis.looking_at(Vector3(0.785, -0.423, 0.453).normalized(), Vector3.UP)
		sun.light_color = map_light
		# Upstream pairs this light with a dim 0.3 grey scene ambient, so sunlit and shaded sides differ strongly.
		sun.light_energy = 1.32
		sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
		sun.directional_shadow_split_1 = 0.24
		sun.directional_shadow_blend_splits = true
		sun.directional_shadow_max_distance = 85.0
		sun.shadow_bias = 0.12
		sun.shadow_normal_bias = 3.5
		env.ambient_light_color = amb_col
		env.ambient_light_sky_contribution = 0.48
		env.ambient_light_energy = 0.44
		env.tonemap_exposure = 0.98
		env.fog_enabled = true
		env.fog_mode = Environment.FOG_MODE_DEPTH
		env.fog_light_color = sky_hor
		env.fog_light_energy = 0.92
		env.fog_sun_scatter = 0.16
		env.fog_density = 0.30
		env.fog_sky_affect = 0.0
		env.fog_aerial_perspective = 0.0
		env.fog_depth_begin = clampf(sight_r * 0.65, 140.0, 2100.0)
		env.fog_depth_end = clampf(sight_r * 0.95, 850.0, 3200.0)
		env.adjustment_enabled = true
		env.adjustment_brightness = 1.00
		env.adjustment_contrast = 1.02
		env.adjustment_saturation = 1.02
		if sky_mat != null:
			sky_mat.sky_top_color = sky_top
			sky_mat.sky_horizon_color = sky_hor
			sky_mat.ground_bottom_color = Color(0.22, 0.24, 0.26)
			sky_mat.ground_horizon_color = sky_hor.lerp(Color(0.42, 0.45, 0.48), 0.45)
			if bool(t_entry.get("open_sea", false)):
				# Island maps: past the view distance the sea ends in haze of the horizon's colour, with no grey band.
				sky_mat.ground_horizon_color = sky_hor
				sky_mat.ground_bottom_color = sky_hor
	else:
		# Crisp Balanced Daylight for N-Labs & Proving Ground (rich paint depth, zero overexposed milky glare!)
		sun.rotation_degrees = Vector3(-38.0, 28.0, 0.0)
		sun.light_color = Color(1.0, 0.96, 0.90)
		sun.light_energy = 1.28
		sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
		sun.directional_shadow_split_1 = 0.22
		sun.directional_shadow_blend_splits = true
		sun.directional_shadow_max_distance = 75.0
		sun.shadow_bias = 0.12
		sun.shadow_normal_bias = 3.5
		env.ambient_light_color = Color(0.56, 0.62, 0.72)
		env.ambient_light_sky_contribution = 0.56
		env.ambient_light_energy = 0.40
		env.tonemap_exposure = 0.94
		env.fog_enabled = true
		env.fog_mode = Environment.FOG_MODE_DEPTH
		env.fog_light_color = Color(0.56, 0.62, 0.70)
		env.fog_light_energy = 0.88
		env.fog_sun_scatter = 0.18
		env.fog_density = 0.42
		env.fog_sky_affect = 0.0
		env.fog_aerial_perspective = 0.0
		env.fog_depth_begin = 150.0
		env.fog_depth_end = 1200.0
		env.adjustment_enabled = true
		env.adjustment_brightness = 1.00
		env.adjustment_contrast = 1.04
		env.adjustment_saturation = 1.04
		if sky_mat != null:
			sky_mat.sky_top_color = Color(0.15, 0.27, 0.48)
			sky_mat.sky_horizon_color = Color(0.56, 0.63, 0.72)
			sky_mat.ground_bottom_color = Color(0.18, 0.20, 0.23)
			sky_mat.ground_horizon_color = Color(0.38, 0.42, 0.47)
	return has_splat or (max_w >= 1500.0)

## Layer the time of day on top of the terrain daylight already in env/sky/sun.
static func apply_time_of_day(env: Environment, sky_mat: ProceduralSkyMaterial, sun: DirectionalLight3D, hours: float) -> Dictionary:
	var w := tod_weights(hours)
	var dusk := float(w["dusk"])
	var night := float(w["night"])
	# Sun path: keep the terrain's own direction at 13:00, swing it across the sky with the clock,
	# lower it with the solar elevation; at night a fixed cool moon takes over.
	var base_rot := sun.rotation_degrees
	var base_elev := clampf(-base_rot.x, 8.0, 80.0)
	var f := clampf(sun_elevation(hours) / sun_elevation(HOUR_DAY), 0.0, 1.0)
	var day_q := Quaternion.from_euler(Vector3(deg_to_rad(-maxf(base_elev * f, 6.0)), deg_to_rad(base_rot.y + (fposmod(hours, 24.0) - HOUR_DAY) * 12.0), 0.0))
	var moon_q := Quaternion.from_euler(Vector3(deg_to_rad(-34.0), deg_to_rad(-32.0), 0.0))
	sun.quaternion = day_q.slerp(moon_q, night)
	sun.light_color = blend(w, sun.light_color, Color(1.0, 0.62, 0.34), Color(0.54, 0.68, 0.96))
	sun.light_energy = blend(w, sun.light_energy, 1.18, 0.24)
	env.ambient_light_color = blend(w, env.ambient_light_color, Color(0.46, 0.40, 0.54), Color(0.16, 0.22, 0.36))
	env.ambient_light_sky_contribution = blend(w, env.ambient_light_sky_contribution, 0.62, 0.42)
	env.ambient_light_energy = blend(w, env.ambient_light_energy, 0.56, 0.28)
	env.tonemap_exposure = blend(w, env.tonemap_exposure, 1.02, 1.08)
	env.fog_light_color = blend(w, env.fog_light_color, Color(0.76, 0.48, 0.36), Color(0.06, 0.09, 0.16))
	env.fog_light_energy = blend(w, env.fog_light_energy, 0.78, 0.55)
	env.fog_sun_scatter = blend(w, env.fog_sun_scatter, 0.42, 0.05)
	env.fog_density = blend(w, env.fog_density, 0.48, 0.55)
	if sky_mat != null:
		sky_mat.sky_top_color = blend(w, sky_mat.sky_top_color, Color(0.14, 0.15, 0.32), Color(0.02, 0.03, 0.08))
		sky_mat.sky_horizon_color = blend(w, sky_mat.sky_horizon_color, Color(0.92, 0.50, 0.28), Color(0.07, 0.11, 0.20))
		sky_mat.ground_bottom_color = blend(w, sky_mat.ground_bottom_color, Color(0.16, 0.12, 0.14), Color(0.02, 0.03, 0.05))
		sky_mat.ground_horizon_color = blend(w, sky_mat.ground_horizon_color, Color(0.54, 0.34, 0.24), Color(0.05, 0.07, 0.12))
	return w

## Headlight spot energy for the player's car at this time of day.
static func headlight_energy(w: Dictionary) -> float:
	return blend(w, 3.0, 6.5, 10.5)
