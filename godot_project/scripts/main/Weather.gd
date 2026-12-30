class_name Weather
extends RefCounted
## The weather: what the player asked for (`goal`), what it is like now (`now`, follows the goal), and what it has done to the
## ground so far (wet, puddles, ice). It leads the physics (RoRSimulationNode.set_weather: grip, wind, washing), the shaders of
## the ground (global uniform weather_ground), sky, light and fog, what falls (WeatherFx.gd) and the sounds (WeatherSounds.gd).
##
## Rain in winter freezes on: a glaze in patches, mostly on roads. The same noise says where it lies in the shader and in the
## physics (GroundWeather::patch), so what looks slippery is.

signal changed

const Fx := preload("res://scripts/main/WeatherFx.gd")
const Sounds := preload("res://scripts/main/WeatherSounds.gd")

const KEYS: Array[String] = ["rain", "snow", "fog", "clouds", "wind", "heading", "thunder"]
const CLEAR := {"rain": 0.0, "snow": 0.0, "fog": 0.0, "clouds": 0.0, "wind": 0.0, "heading": 0.6, "thunder": 0.0}
const MAX_WIND := 25.0          # m/s at 1.0
const MIN_TEMP_C := -35.0
const MAX_TEMP_C := 35.0
const SUMMER_TEMPS := {"clear": 22.0, "cloudy": 18.0, "overcast": 15.0, "fog": 11.0, "drizzle": 13.0, "rain": 12.0, "downpour": 11.0, "storm": 16.0}
const WINTER_TEMPS := {"clear": -14.0, "cloudy": -10.0, "overcast": -7.0, "fog": -5.0, "drizzle": -2.0, "rain": -1.0, "downpour": -1.0, "storm": -3.0, "snowfall": -12.0, "blizzard": -24.0}
## winter: the season it needs; null = any
const PRESETS: Array[Dictionary] = [
	{"id": "clear", "en": "CLEAR", "ru": "ЯСНО", "winter": null, "v": {}},
	{"id": "cloudy", "en": "CLOUDY", "ru": "ОБЛАЧНО", "winter": null, "v": {"clouds": 0.55, "wind": 0.16}},
	{"id": "overcast", "en": "OVERCAST", "ru": "ПАСМУРНО", "winter": null, "v": {"clouds": 1.0, "wind": 0.2, "fog": 0.06}},
	{"id": "fog", "en": "FOG", "ru": "ТУМАН", "winter": null, "v": {"clouds": 0.7, "fog": 0.8}},
	{"id": "drizzle", "en": "DRIZZLE", "ru": "МОРОСЬ", "winter": null, "v": {"clouds": 0.9, "rain": 0.25, "wind": 0.12, "fog": 0.2}},
	{"id": "rain", "en": "RAIN", "ru": "ДОЖДЬ", "winter": null, "v": {"clouds": 1.0, "rain": 0.6, "wind": 0.28, "fog": 0.1}},
	{"id": "downpour", "en": "DOWNPOUR", "ru": "ЛИВЕНЬ", "winter": null, "v": {"clouds": 1.0, "rain": 1.0, "wind": 0.45, "fog": 0.2}},
	{"id": "storm", "en": "THUNDERSTORM", "ru": "ГРОЗА", "winter": null, "v": {"clouds": 1.0, "rain": 0.9, "wind": 0.65, "fog": 0.12, "thunder": 0.7}},
	{"id": "snowfall", "en": "SNOWFALL", "ru": "СНЕГОПАД", "winter": true, "v": {"clouds": 0.9, "snow": 0.5, "wind": 0.12, "fog": 0.1}},
	{"id": "blizzard", "en": "BLIZZARD", "ru": "МЕТЕЛЬ", "winter": true, "v": {"clouds": 1.0, "snow": 1.0, "wind": 0.75, "fog": 0.35}},
]

var main: Node
var fx: RefCounted
var sounds: RefCounted
var goal := CLEAR.duplicate()
var now := CLEAR.duplicate()
var changing := false               # picks another preset every few minutes
var wet := 0.0
var puddles := 0.0
var ice := 0.0
var temp_c := 22.0                  # goal outdoor air temperature (deg C)
var now_temp_c := 22.0              # live outdoor air temperature (deg C)
var _temp_custom := false           # true when the player manually adjusted air temperature
var strikes: Array[Array] = []      # lightning: [time on its clock, azimuth, seed, km away]
var clock := 0.0                    # s this weather has been running; stands with the world
var drift := Vector2.ZERO           # how far the clouds have moved
var open := 1.0                     # 0: the vehicle one sits in stands under a roof
var showing := false                # the replay shows a recorded moment
var _next_strike := 8.0
var _next_change := 0.0
var _sent := PackedFloat32Array()
var _lit := PackedFloat32Array()    # what the sky and the light were made for
var _light_wait := 0.0
var _mirror_wait := 0.0
var _sky: ShaderMaterial
var _base_sky: ProceduralSkyMaterial
var _kept := {}                     # the live state while the replay shows another
var _ambient := 1.0
var _last_sky_vec := Vector4(NAN, NAN, NAN, NAN)
var _flash := 0.0
var _rng := RandomNumberGenerator.new()


func _init(m: Node) -> void:
	main = m
	fx = Fx.new(m, self)
	sounds = Sounds.new(m, self)
	_rng.randomize()


# ------------------------------------------------------------------------------------------- what the player asks for

func preset(id: String) -> void:
	if main.is_mp_guest_time_locked():
		main._show_hud_toast(Loc.t("Weather is controlled by the room host", "Погодой управляет хост комнаты"))
		changed.emit()
		return
	for p in PRESETS:
		if p.id == id:
			var heading: float = goal.heading
			goal = CLEAR.duplicate()
			goal.merge(p.v, true)
			goal.heading = heading
			if p.winter == true and not main.winter_mode:
				main.set_winter_mode(true)
			_temp_custom = false
			temp_c = _default_temp_for(id, main.winter_mode)
	asked()
	main._push_mp_weather(true, true)

func _default_temp_for(id: String, is_winter: bool) -> float:
	if is_winter:
		return float(WINTER_TEMPS.get(id, -12.0))
	return float(SUMMER_TEMPS.get(id, 20.0))

func set_temp_c(v: float) -> void:
	if main.is_mp_guest_time_locked():
		main._show_hud_toast(Loc.t("Weather is controlled by the room host", "Погодой управляет хост комнаты"))
		changed.emit()
		return
	temp_c = clampf(v, MIN_TEMP_C, MAX_TEMP_C)
	now_temp_c = temp_c
	_temp_custom = true
	_send()
	main._save_persistent_settings()
	changed.emit()
	main._push_mp_weather(false, false)


## Which preset this is, "" = the player's own mixture.
func preset_id() -> String:
	for p in PRESETS:
		var same: bool = p.winter != true or main.winter_mode
		for k in KEYS:
			if k != "heading" and (k != "snow" or main.winter_mode) and absf(goal[k] - p.v.get(k, 0.0)) > 0.02:
				same = false
		if same:
			return p.id
	return ""


## The name of the preset for the buttons that open the window.
func title() -> String:
	var id := preset_id()
	for p in PRESETS:
		if p.id == id:
			return Loc.t(p.en, p.ru)
	return Loc.t("OWN MIX", "СВОЯ")


func ask(key: String, value: float) -> void:
	if main.is_mp_guest_time_locked():
		main._show_hud_toast(Loc.t("Weather is controlled by the room host", "Погодой управляет хост комнаты"))
		changed.emit()
		return
	goal[key] = fposmod(value, TAU) if key == "heading" else clampf(value, 0.0, 1.0)
	if key in ["rain", "snow"] and value > 0.0:
		goal.clouds = maxf(goal.clouds, 0.55 + 0.45 * value)
	if key == "clouds":
		goal.rain = minf(goal.rain, maxf(0.0, (value - 0.5) * 2.0))
		goal.snow = minf(goal.snow, maxf(0.0, (value - 0.5) * 2.0))
	if key == "snow" and value > 0.0 and not main.winter_mode:
		main.set_winter_mode(true)
	asked()
	main._push_mp_weather(false, false)


func asked() -> void:
	_next_change = clock + _rng.randf_range(150.0, 300.0)
	_prepare_ground()
	main._save_persistent_settings()
	changed.emit()


func set_changing(on: bool) -> void:
	if main.is_mp_guest_time_locked():
		main._show_hud_toast(Loc.t("Weather is controlled by the room host", "Погодой управляет хост комнаты"))
		changed.emit()
		return
	changing = on
	asked()
	main._push_mp_weather(false, true)


## Dry or soak the ground at once.
func soak(on: bool) -> void:
	if main.is_mp_guest_time_locked():
		main._show_hud_toast(Loc.t("Weather is controlled by the room host", "Погодой управляет хост комнаты"))
		changed.emit()
		return
	wet = 1.0 if on and not main.winter_mode else 0.0
	puddles = 0.75 if on and not main.winter_mode else 0.0
	ice = 0.85 if on and main.winter_mode else 0.0
	_prepare_ground()
	_send()
	changed.emit()
	main._push_mp_weather(false, true)


## No fading: a map or a save was just loaded, or a test asks.
func arrive() -> void:
	now = goal.duplicate()
	now_temp_c = temp_c
	_season()
	_lit.clear()
	_prepare_ground()
	fx.refresh()
	_send()
	main._reapply_current_atmosphere()
	main._probe_force_refresh = true


## Main.set_winter_mode: the other season is on already.
func season_changed() -> void:
	_season()
	if main.winter_mode and temp_c > 2.0:
		temp_c = _default_temp_for(preset_id(), true)
		now_temp_c = temp_c
		_temp_custom = false
	elif not main.winter_mode and temp_c < 2.0:
		temp_c = _default_temp_for(preset_id(), false)
		now_temp_c = temp_c
		_temp_custom = false
	_prepare_ground()
	_send()
	changed.emit()


func _season() -> void:
	if main.winter_mode:
		if wet > 0.0:
			ice = maxf(ice, 0.5 * wet)      # what was wet has frozen
		wet = 0.0
		puddles = 0.0
	else:
		if ice > 0.0:
			wet = maxf(wet, ice)
		ice = 0.0


## The ground shaders get their wet part as soon as it can be needed, not at the first drop.
func _prepare_ground() -> void:
	var need: bool = changing or goal.rain > 0.0 or now.rain > 0.0 or wet > 0.0 or ice > 0.0
	if need != main._winter.wet_on and (need or not main.app_state == main.AppState.PLAYING):
		main._winter.set_wet(need)


func on_map_loaded() -> void:
	strikes.clear()
	_sent.clear()
	var noise: Image = main._winter._noise_texture().get_image()
	noise.clear_mipmaps()
	main.sim_node.set_weather_noise(noise)
	main.sim_node.reset_cover()
	fx.forget()
	arrive()


func to_save() -> Dictionary:
	return {"goal": goal.duplicate(), "changing": changing, "wet": wet, "puddles": puddles, "ice": ice, "temp_c": temp_c, "temp_custom": _temp_custom}


func pack_mp_state() -> Dictionary:
	return {
		"r": snappedf(float(goal.get("rain", 0.0)), 0.01),
		"s": snappedf(float(goal.get("snow", 0.0)), 0.01),
		"f": snappedf(float(goal.get("fog", 0.0)), 0.01),
		"c": snappedf(float(goal.get("clouds", 0.0)), 0.01),
		"w": snappedf(float(goal.get("wind", 0.0)), 0.01),
		"h": snappedf(float(goal.get("heading", 0.6)), 0.01),
		"t": snappedf(float(goal.get("thunder", 0.0)), 0.01),
		"tc": snappedf(temp_c, 0.1),
		"ch": changing,
		"wet": snappedf(wet, 0.02),
		"pud": snappedf(puddles, 0.02),
		"ice": snappedf(ice, 0.02),
		"win": bool(main.winter_mode),
		"sd": int(main.snow_depth_level),
	}


func apply_mp_state(d: Dictionary, snap_now: bool = false) -> void:
	if d.is_empty():
		return
	var target_win := bool(d.get("win", main.winter_mode))
	var target_sd := clampi(int(d.get("sd", main.snow_depth_level)), 0, 3)
	if main.has_method("_apply_mp_winter_mode"):
		main._apply_mp_winter_mode(target_win, target_sd)
	var mapping := {"r": "rain", "s": "snow", "f": "fog", "c": "clouds", "w": "wind", "h": "heading", "t": "thunder"}
	for short_k in mapping.keys():
		if d.has(short_k):
			var full_k: String = mapping[short_k]
			var v := float(d.get(short_k, goal[full_k]))
			if is_finite(v):
				goal[full_k] = fposmod(v, TAU) if full_k == "heading" else clampf(v, 0.0, 1.0)
	if d.has("tc"):
		var tv := float(d.get("tc", temp_c))
		if is_finite(tv):
			temp_c = clampf(tv, MIN_TEMP_C, MAX_TEMP_C)
	if d.has("ch"):
		changing = bool(d.get("ch", false))
	if d.has("wet"):
		var nw := clampf(float(d.get("wet", wet)), 0.0, 1.0)
		if snap_now or absf(nw - wet) > 0.18:
			wet = nw
	if d.has("pud"):
		var np := clampf(float(d.get("pud", puddles)), 0.0, 1.0)
		if snap_now or absf(np - puddles) > 0.18:
			puddles = np
	if d.has("ice"):
		var ni := clampf(float(d.get("ice", ice)), 0.0, 1.0)
		if snap_now or absf(ni - ice) > 0.18:
			ice = ni
	_season()
	if snap_now:
		arrive()
	else:
		_prepare_ground()
		_send()
	changed.emit()


func from_save(d: Variant) -> void:
	goal = CLEAR.duplicate()
	changing = false
	wet = 0.0
	puddles = 0.0
	ice = 0.0
	_temp_custom = false
	temp_c = -12.0 if main.winter_mode else 22.0
	if d is Dictionary:
		var g: Variant = d.get("goal", {})
		if g is Dictionary:
			for k in KEYS:
				var v := float(g.get(k, goal[k]))
				goal[k] = clampf(v, 0.0, TAU if k == "heading" else 1.0) if is_finite(v) else 0.0
		changing = bool(d.get("changing", false))
		wet = clampf(float(d.get("wet", 0.0)), 0.0, 1.0)
		puddles = clampf(float(d.get("puddles", 0.0)), 0.0, 1.0)
		ice = clampf(float(d.get("ice", 0.0)), 0.0, 1.0)
		if d.has("temp_c"):
			var tv := float(d.get("temp_c", temp_c))
			if is_finite(tv):
				temp_c = clampf(tv, MIN_TEMP_C, MAX_TEMP_C)
			_temp_custom = bool(d.get("temp_custom", false))
	now_temp_c = temp_c


# --------------------------------------------------------------------------------------------------- how it goes on

## Rain, snow: 0..1 of what really falls now.
func rain() -> float:
	return now.rain


func snow() -> float:
	return now.snow if main.winter_mode else 0.0


## How much of the sky is covered: it does not snow or rain out of the blue.
func clouds() -> float:
	return maxf(now.clouds, maxf(minf(1.0, now.rain * 2.0) * 0.8, minf(1.0, snow() * 1.7) * 0.9))


func calm() -> bool:
	return now.rain <= 0.0 and now.snow <= 0.0 and now.fog <= 0.0 and now.clouds <= 0.0 and now.wind <= 0.0


## Wind over the ground, with its gusts, m/s.
func wind() -> Vector3:
	var w: float = now.wind
	if w <= 0.0:
		return Vector3.ZERO
	var gust := 0.78 + 0.22 * sin(clock * 0.53) * sin(clock * 0.31 + 1.7) + 0.34 * maxf(0.0, sin(clock * 0.83 + 2.0 * sin(clock * 0.19))) * w
	return Vector3(cos(now.heading), 0.0, sin(now.heading)) * (w * MAX_WIND * gust)


func tick(delta: float) -> void:
	if showing:
		return
	var dt: float = delta * main.world_rate()
	if dt > 0.0:
		clock += dt
		if changing and clock > _next_change and not main.is_mp_guest_time_locked():
			_another()
		for k in KEYS:
			if k == "heading":
				now.heading = lerp_angle(now.heading, goal.heading, minf(1.0, dt * 0.3))
			else:
				# A shower comes in some ten seconds, fog and clouds take a little longer.
				now[k] = move_toward(now[k], goal[k], dt * (0.09 if k in ["rain", "snow", "wind"] else 0.06))
		now_temp_c = move_toward(now_temp_c, temp_c, dt * 1.5)
		_run_ground(dt)
		_run_thunder(dt)
		var flow := wind()
		drift += Vector2(flow.x, flow.z) * dt * 0.0006 + Vector2(0.0011, 0.0004) * dt * now.clouds
	_send()
	_light(delta)
	var sim: Node = main.sim_node
	open = sim.get_open_sky_for(sim.get_active_vehicle_index()) if sim != null and sim.get_vehicle_count() > 0 else 1.0
	fx.tick(delta, dt)
	sounds.tick(delta)


func _another() -> void:
	var list := PRESETS.filter(func(p: Dictionary) -> bool: return p.winter == null and p.id != preset_id() or p.winter == true and main.winter_mode)
	if main.winter_mode:
		list = list.filter(func(p: Dictionary) -> bool: return not p.id in ["storm", "downpour", "rain"])
	preset(list[_rng.randi() % list.size()].id)


func _run_ground(dt: float) -> void:
	var r: float = now.rain
	if main.winter_mode:
		wet = 0.0
		puddles = 0.0
		if r > 0.0:
			ice = move_toward(ice, clampf(0.4 + r * 0.8, 0.0, 1.0), dt * (0.004 + 0.014 * r))
		else:
			# Fresh snow covers it, the sun takes it away slowly.
			ice = move_toward(ice, 0.0, dt * (0.0012 + 0.006 * snow()))
		return
	ice = 0.0
	if r > 0.0:
		wet = move_toward(wet, clampf(0.35 + r * 1.6, 0.0, 1.0), dt * (0.012 + 0.05 * r))
		puddles = move_toward(puddles, clampf(r * 1.15 - 0.08, 0.0, 1.0), dt * (0.002 + 0.012 * r))
	else:
		var air: float = (1.0 - 0.55 * now.clouds) * (1.0 + 1.5 * now.wind) * (1.0 - 0.5 * now.fog)
		puddles = move_toward(puddles, 0.0, dt * air / 420.0)
		if puddles < 0.35:
			wet = move_toward(wet, 0.0, dt * air / 240.0)


func _run_thunder(dt: float) -> void:
	if now.thunder <= 0.05 or now.clouds < 0.5:
		_next_strike = maxf(_next_strike, 3.0)
		return
	_next_strike -= dt
	if _next_strike > 0.0:
		return
	_next_strike = _rng.randf_range(4.0, 26.0) / (0.35 + now.thunder)
	strikes.append([clock, _rng.randf() * TAU, _rng.randf(), 0.25 + 3.5 * _rng.randf() * _rng.randf()])
	if strikes.size() > 200:
		strikes = strikes.slice(strikes.size() - 200)     # the replay looks back at most five minutes


## 0..1: how bright the last flash still is, and which it was.
func flash(at: float) -> Array:
	for i in range(strikes.size() - 1, -1, -1):
		var t: float = at - strikes[i][0]
		if t < 0.0:
			continue
		if t > 0.9:
			break
		# Three strokes down the same channel.
		var glow := exp(-t * 16.0) + 0.7 * exp(-absf(t - 0.16) * 30.0) + 0.45 * exp(-absf(t - 0.31) * 22.0)
		return [clampf(glow, 0.0, 1.0) * (1.0 if strikes[i][3] < 1.5 else 0.6), strikes[i]]
	return [0.0, []]


func _send() -> void:
	var w := wind()
	var state := PackedFloat32Array([now.rain, snow(), wet, puddles, ice, w.x, w.z, now_temp_c])
	if state == _sent:
		return
	_sent = state
	if main.sim_node != null:
		main.sim_node.set_weather(now.rain, snow(), wet, puddles, ice, w)
		if main.sim_node.has_method("set_ambient_temp_c"):
			main.sim_node.set_ambient_temp_c(now_temp_c)
	_show_ground()


func _show_ground() -> void:
	RenderingServer.global_shader_parameter_set(&"weather_ground", Vector4(wet, puddles, ice, now.rain))


# ------------------------------------------------------------------------------------------------- sky, light and fog

## Clouds and fog change slowly: the sky is made anew a few times a second at most, and only while something changes.
func _light(delta: float) -> void:
	var f := flash(clock)
	_flash = f[0]
	var sky_vec := Vector4(drift.x, drift.y, _flash, clouds())
	if sky_vec != _last_sky_vec:
		_last_sky_vec = sky_vec
		RenderingServer.global_shader_parameter_set(&"weather_sky", sky_vec)
	var env: Environment = main.world_env.environment if main.world_env != null else null
	if env == null:
		return
	if _flash > 0.0:
		env.ambient_light_energy = _ambient + _flash * 1.6
		if _sky != null and not f[1].is_empty():
			_sky.set_shader_parameter("bolt", Vector3(f[1][1], f[1][2], 1.0 if f[1][3] < 2.2 else 0.0))
	elif env.ambient_light_energy != _ambient and _ambient >= 0.0 and not _lit.is_empty():
		env.ambient_light_energy = _ambient
	_light_wait -= delta
	if _mirror_wait > 0.0:
		_mirror_wait -= delta
		if _mirror_wait <= 0.0:
			main._probe_force_refresh = true       # the paint mirrors the new sky
	var look := PackedFloat32Array([snappedf(clouds(), 0.02), snappedf(now.fog, 0.02), snappedf(now.rain, 0.04), snappedf(snow(), 0.04), snappedf(now.thunder, 0.1)])
	if look == _lit or _light_wait > 0.0:
		return
	_light_wait = 0.2
	_lit = look
	main._reapply_current_atmosphere()
	_mirror_wait = minf(_mirror_wait, 2.5) if _mirror_wait > 0.0 else 2.5


## The sky the rest of the game colours; the one with clouds takes its colours over.
func sky_base(env: Environment) -> ProceduralSkyMaterial:
	if env.sky != null and env.sky.sky_material is ProceduralSkyMaterial:
		_base_sky = env.sky.sky_material
	return _base_sky


## Last of all that make the light (Main._apply_terrain_atmosphere). day: 1 at noon .. 0.1 at night.
func apply_atmosphere(env: Environment, sun: DirectionalLight3D, day: float) -> void:
	_ambient = env.ambient_light_energy
	var c := clouds()
	var r: float = now.rain
	var s := snow()
	var f: float = now.fog
	var haze := maxf(f, maxf(r * 0.55, s * 0.75))
	if c <= 0.0 and haze <= 0.0:
		if env.sky != null and _base_sky != null and env.sky.sky_material != _base_sky:
			env.sky.sky_material = _base_sky
		sun.shadow_opacity = 1.0
		sun.light_specular = 1.0
		_mirror(env)
		return
	var gloom: float = 1.0 - 0.22 * r - 0.22 * now.thunder - 0.08 * s
	var grey: Color = Color(0.63, 0.67, 0.72) * (0.05 + 0.95 * day) * lerpf(1.0, gloom, day)
	grey.a = 1.0
	var top := _base_sky.sky_top_color
	var low := _base_sky.sky_horizon_color
	var veil := smoothstep(0.25, 1.0, c)
	top = top.lerp(grey * 0.80, veil * 0.94)
	low = low.lerp(grey * 1.04, veil * 0.90)
	var mist := low.lerp(Color(0.74, 0.77, 0.80) * (0.06 + 0.94 * day), 0.55 * f)
	mist.a = 1.0
	# The sun behind clouds: hardly a shadow, and most of the light from everywhere.
	# At night the moon is all there is, so less of it is taken away.
	sun.light_energy *= lerpf(1.0, lerpf(0.45, 0.13, day), pow(c, 1.6)) * lerpf(1.0, 0.45, f)
	sun.light_specular = lerpf(1.0, 0.25, veil)
	sun.light_color = sun.light_color.lerp(Color(0.86, 0.90, 0.96), veil * 0.7)
	sun.shadow_opacity = lerpf(1.0, 0.30, veil) * (1.0 - 0.5 * f)
	env.ambient_light_color = env.ambient_light_color.lerp(Color(0.70, 0.75, 0.82) * (0.25 + 0.75 * day), veil * 0.6)
	env.ambient_light_energy *= lerpf(1.0, lerpf(1.9, 1.65, day), veil) * lerpf(1.0, gloom, day)
	_ambient = env.ambient_light_energy
	env.fog_enabled = env.fog_enabled or haze > 0.01
	var far := env.fog_depth_end
	var seen := exp(lerpf(log(far), log(55.0), pow(f, 0.75)))
	seen = minf(seen, lerpf(far, 620.0, minf(1.0, r * 1.2)))
	seen = minf(seen, lerpf(far, 190.0, minf(1.0, s * 1.1)))
	env.fog_depth_end = seen
	env.fog_depth_begin = minf(env.fog_depth_begin, seen * lerpf(0.55, 0.0, minf(1.0, haze * 2.2)))
	env.fog_density = lerpf(env.fog_density, 1.0, minf(1.0, haze * 3.0))
	env.fog_depth_curve = lerpf(1.0, 0.75, f)
	env.fog_light_color = env.fog_light_color.lerp(mist, maxf(veil, minf(1.0, haze * 2.0)))
	env.fog_light_energy = lerpf(env.fog_light_energy, 1.0, minf(1.0, haze * 3.0))
	env.fog_sun_scatter = lerpf(env.fog_sun_scatter, 0.05, veil)
	env.fog_sky_affect = maxf(env.fog_sky_affect, smoothstep(0.10, 0.75, maxf(f, s * 0.6)))
	if env.sky == null:
		return
	if _sky == null:
		_sky = ShaderMaterial.new()
		_sky.shader = Shader.new()
		_sky.shader.code = SKY
		_sky.set_shader_parameter("noise", main._winter._noise_texture())
	for p: Array in [["sky_top", top], ["sky_low", low], ["ground_top", _base_sky.ground_horizon_color.lerp(mist, maxf(veil * 0.7, haze))],
			["ground_low", _base_sky.ground_bottom_color.lerp(mist * 0.8, haze)], ["cloud_light", (grey * 1.28).lerp(low * 1.1, 0.25)], ["cloud_dark", grey * lerpf(0.72, 0.42, maxf(r, now.thunder))],
			["sky_curve", 1.0 / maxf(_base_sky.sky_curve, 0.01)], ["ground_curve", 1.0 / maxf(_base_sky.ground_curve, 0.01)],
			["energy", _base_sky.energy_multiplier], ["night", 1.0 - day], ["cover", c]]:
		_sky.set_shader_parameter(p[0], p[1])
	if env.sky.sky_material != _sky:
		env.sky.sky_material = _sky
	_mirror(env)


## What wet ground mirrors where the renderer has no reflections of the sky itself (low presets).
func _mirror(env: Environment) -> void:
	var c := sky_colors()
	if c.size() < 2:
		return
	var low: Color = c[1].srgb_to_linear() * _base_sky.energy_multiplier
	var top: Color = c[0].srgb_to_linear() * _base_sky.energy_multiplier
	RenderingServer.global_shader_parameter_set(&"weather_low", Vector4(low.r, low.g, low.b, 1.0 if env.reflected_light_source == Environment.REFLECTION_SOURCE_DISABLED else 0.0))
	RenderingServer.global_shader_parameter_set(&"weather_top", Vector4(top.r, top.g, top.b, 0.0))


## What the water mirrors.
func sky_colors() -> Array:
	if _base_sky == null:
		return []
	if main.world_env.environment.sky.sky_material == _sky and _sky != null:
		return [_sky.get_shader_parameter("sky_top"), _sky.get_shader_parameter("sky_low")]
	return [_base_sky.sky_top_color, _base_sky.sky_horizon_color]


const SKY := """
shader_type sky;
global uniform vec4 weather_sky;        // cloud drift x, z, flash, clouds
uniform sampler2D noise : filter_linear_mipmap, repeat_enable;
uniform vec4 sky_top : source_color;
uniform vec4 sky_low : source_color;
uniform vec4 ground_top : source_color;
uniform vec4 ground_low : source_color;
uniform vec4 cloud_light : source_color;
uniform vec4 cloud_dark : source_color;
uniform float sky_curve = 6.0;
uniform float ground_curve = 50.0;
uniform float energy = 1.0;
uniform float night = 0.0;
uniform float cover = 0.0;
uniform vec3 bolt = vec3(0.0);           // azimuth, seed, 1 = to be seen

void sky() {
	float angle = acos(clamp(EYEDIR.y, -1.0, 1.0));
	vec3 col;
	if (EYEDIR.y >= 0.0) {
		float c = 1.0 - angle / (PI * 0.5);
		col = mix(sky_low.rgb, sky_top.rgb, clamp(1.0 - pow(1.0 - c, sky_curve), 0.0, 1.0)) * energy;
		float open = 1.0;
		vec3 clouds = vec3(0.0);
		float thick = 0.0;
		if (cover > 0.0) {
			// One layer high above, its nearer half denser; far away it melts into the horizon.
			vec2 p = EYEDIR.xz / (EYEDIR.y + 0.09) * 0.075 + weather_sky.xy;
			float a = texture(noise, p).r;
			float b = texture(noise, p * 2.7 + vec2(0.31, 0.77) + weather_sky.xy * 0.6).r;
			float d = texture(noise, p * 7.3 + vec2(0.13, 0.41) + weather_sky.xy * 1.1).r;
			float shape = a * 0.58 + b * 0.28 + d * 0.14;
			float edge = mix(0.74, 0.12, cover);
			thick = smoothstep(edge, edge + mix(0.22, 0.42, cover), shape);
			float deep = smoothstep(edge + 0.06, edge + 0.55, shape + (b - 0.5) * 0.25);
			clouds = mix(cloud_light.rgb, cloud_dark.rgb, deep * mix(0.85, 0.62, cover)) * energy;
			float far = smoothstep(0.0, 0.20, EYEDIR.y);
			clouds = mix(col, clouds, far);
			open = 1.0 - thick;
			col = mix(col, clouds, thick * mix(0.80, 1.0, cover));
		}
		if (LIGHT0_ENABLED) {
			float cd = dot(LIGHT0_DIRECTION, EYEDIR);
			if (cd > 0.8678) {
				float s = acos(min(cd, 1.0));
				vec3 sun = LIGHT0_COLOR * LIGHT0_ENERGY;
				float disk = 1.0 - smoothstep(LIGHT0_SIZE * 0.9, LIGHT0_SIZE * 1.1, s);
				float h = clamp(1.0 - s * 1.923077, 0.0, 1.0);
				float h2 = h * h;
				float halo = h2 * h2 * h2;
				col += sun * (disk * open * open * 2.0 + halo * (0.12 * open + 0.10 * (1.0 - night)));
			}
		}
		if (weather_sky.z > 0.0) {
			// Sheet lightning in the cloud, and the channel itself
			float az = atan(EYEDIR.z, EYEDIR.x) - bolt.x;
			az = abs(mod(az + PI, TAU) - PI);
			col += vec3(0.62, 0.70, 1.0) * weather_sky.z * (0.25 + 1.1 * exp(-az * 1.6)) * (0.35 + 0.65 * thick);
			if (bolt.z > 0.5 && EYEDIR.y < 0.55) {
				float h = EYEDIR.y;
				float side = mod(atan(EYEDIR.z, EYEDIR.x) - bolt.x + PI, TAU) - PI;
				float path = (texture(noise, vec2(bolt.y, h * 0.55)).r - 0.5) * 0.42 + (texture(noise, vec2(bolt.y + 0.3, h * 2.6)).r - 0.5) * 0.10;
				float line = abs(side - path);
				float fork = abs(side - path * 1.9 - (0.55 - h) * 0.12 * sign(path)) + step(h, 0.16) * 9.0 + step(0.4, h) * 9.0;
				float glow = exp(-line * 420.0) * 3.0 + exp(-line * 40.0) * 0.35 + exp(-fork * 700.0) * 1.3;
				col += vec3(0.80, 0.86, 1.0) * glow * weather_sky.z * smoothstep(0.55, 0.42, h);
			}
		}
	} else {
		float c = (angle - PI * 0.5) / (PI * 0.5);
		col = mix(ground_top.rgb, ground_low.rgb, clamp(1.0 - pow(1.0 - c, ground_curve), 0.0, 1.0)) * energy;
	}
	COLOR = col;
}
"""


# ------------------------------------------------------------------------------------------------------- the replay

const ANY := 18                     # where note() says whether there was any weather

## Something falls, blows, lies on the ground or hangs in the sky.
func any() -> bool:
	return not calm() or wet > 0.0 or puddles > 0.0 or ice > 0.0


## One moment, for ReplayEffects.
func note() -> PackedFloat32Array:
	return PackedFloat32Array([now.rain, now.snow, now.fog, now.clouds, now.wind, now.heading, now.thunder, wet, puddles, ice, clock, drift.x, drift.y,
		fx.moved.x, fx.moved.y, fx.moved.z, fx.age, open, 1.0 if any() else 0.0])


static func between(a: PackedFloat32Array, b: PackedFloat32Array, t: float) -> PackedFloat32Array:
	var out := a.duplicate()
	for i in a.size():
		out[i] = lerp_angle(a[i], b[i], t) if i == 5 else lerpf(a[i], b[i], t)
	# These run in circles: from the end on to the start is a small step, not all the way back.
	for i in range(13, 17):
		if absf(b[i] - a[i]) > 100.0:
			out[i] = a[i]
	return out


func show(n: PackedFloat32Array, delta: float) -> void:
	if not showing:
		_kept = {"now": now.duplicate(), "wet": wet, "puddles": puddles, "ice": ice, "clock": clock, "drift": drift, "moved": fx.moved, "age": fx.age, "open": open}
		showing = true
	if absf(n[10] - clock) > 0.5:
		_light_wait = 0.0          # another moment, another sky, at once
	_take(n)
	if not main._winter.wet_on and (wet > 0.0 or ice > 0.0 or now.rain > 0.0):
		main._winter.set_wet(true)
	_show_ground()
	_light(delta)
	fx.tick(delta, 0.0)
	sounds.tick(delta)


func _take(n: PackedFloat32Array) -> void:
	now = {"rain": n[0], "snow": n[1], "fog": n[2], "clouds": n[3], "wind": n[4], "heading": n[5], "thunder": n[6]}
	wet = n[7]
	puddles = n[8]
	ice = n[9]
	clock = n[10]
	drift = Vector2(n[11], n[12])
	fx.moved = Vector3(n[13], n[14], n[15])
	fx.age = n[16]
	open = n[17]


## Back from the replay.
func restore_live() -> void:
	if not showing:
		return
	showing = false
	now = _kept.now
	wet = _kept.wet
	puddles = _kept.puddles
	ice = _kept.ice
	clock = _kept.clock
	drift = _kept.drift
	fx.moved = _kept.moved
	fx.age = _kept.age
	open = _kept.open
	_sent.clear()
	_show_ground()
	_lit.clear()
