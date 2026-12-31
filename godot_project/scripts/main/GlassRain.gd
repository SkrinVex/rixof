class_name GlassRain
extends RefCounted
## What rain, snow, mud and the washer leave on the windows of the vehicles near the camera. The windscreen shows the map that
## C++ keeps of it (core/Windscreen.h: drops, mud, snow, a wet film), so exactly what a blade passed is clean; the other windows
## have drops as long as it rains and a while after. A second layer over the glass; on dry glass there is none.

const NEAR := 20.0             # m, how far drops are drawn
const MAX_CARS := 4

const SHADER := """
shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, diffuse_lambert, specular_schlick_ggx;
global uniform vec4 weather_low;        // the sky at the horizon and above, linear
global uniform vec4 weather_top;
global uniform vec4 weather_ground;
uniform mat4 to_car;                    // world -> along, up, to the side
uniform float side = 0.0;               // drops on the other windows
uniform float flow = 0.0;               // m the running drops have gone, + down
uniform bool rising = false;            // the wind of driving pushes them up
uniform float light = 1.0;              // how bright it is around
uniform float frost = 0.0;              // 0..1 winter glass frost cover
uniform float defrost = 0.0;            // 0..1 heater defrost progress from cabin vents
uniform vec4 cabin_film = vec4(0.0);          // tint film: between the camera outside and a window seen through the cabin,
uniform vec4 pane_film = vec4(0.0);     // and on this window; VehicleDirt.order_windows()
uniform sampler2D detail : filter_linear_mipmap, repeat_enable;         // normal x, y, height
#ifdef PANE
uniform sampler2D pane : filter_linear, repeat_disable;                  // drops, mud, snow, film
uniform vec2 size = vec2(1.0);          // of the pane, m
uniform vec4 wiper[4];                  // pivot, inner and outer edge of what it wipes
uniform sampler2D mud_albedo : source_color, filter_linear_mipmap, repeat_enable;
#endif
#ifdef RICH
uniform sampler2D screen : hint_screen_texture, filter_linear_mipmap, repeat_disable;
#endif
varying vec3 v_p;
varying vec3 v_n;
%s

void vertex() {
	vec3 wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_p = (to_car * vec4(wp, 1.0)).xyz;
	v_n = mat3(to_car) * normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	vec3 eye = CAMERA_POSITION_WORLD - wp;
	float far = length(eye);
	vec3 w_off = eye / max(far, 0.01) * min(0.0011 + 0.0002 * far, 0.3 * far);
	mat3 mb = mat3(MODEL_MATRIX);
	VERTEX += vec3(dot(mb[0], w_off) / max(dot(mb[0], mb[0]), 1e-6), dot(mb[1], w_off) / max(dot(mb[1], mb[1]), 1e-6), dot(mb[2], w_off) / max(dot(mb[2], mb[2]), 1e-6));
}

vec3 luck(vec2 c) {
	vec3 h = fract(vec3(c.x, c.y, c.x + c.y) * vec3(0.1031, 0.1030, 0.0973));
	h += dot(h, h.yzx + 33.33);
	return fract((h.xxy + h.yzz) * h.zyx);
}

// Rank of a drop -> how much of it is there. The wettest places carry them all.
float grown(float rank, float water) {
	return smoothstep(rank * 0.75, rank * 0.75 + 0.25, water);
}

// Standing drops, one per cell: slope of its surface, how deep inside it we are.
vec3 drops(vec2 m, float cells, float seed, float water, bool on_pane, float pixel) {
	float fade = 1.0 - smoothstep(0.30, 0.75, pixel * cells);
	if (fade <= 0.0) return vec3(0.0);
	// Every layer lies askew and its rows are shifted, or the eye finds the grid.
	float turn = 0.45 + seed * 0.7;
	mat2 askew = mat2(vec2(cos(turn), sin(turn)), vec2(-sin(turn), cos(turn)));
	vec2 q = askew * m * cells;
	q.x += floor(q.y) * 0.381;
	vec2 c = floor(q);
	vec2 f = q - c - 0.5;
	vec3 h = luck(c + seed);
#ifdef PANE
	if (on_pane) water = textureLod(pane, vec2(c.x + 0.5 - c.y * 0.381, c.y + 0.5) * askew / cells / size, 0.0).r;
#endif
	float r = (0.16 + 0.32 * h.y * h.y) * grown(h.z, water);
	if (r < 0.03) return vec3(0.0);
	vec2 off = f - (h.xy - 0.5) * (1.0 - 2.2 * r);
	off = off * askew;                                      // upright again
	off += 0.022 * sin(m.yx * cells * 9.0 + h.zx * 20.0);    // none is quite round
	off.y *= off.y > 0.0 ? 0.78 : 1.0;
	float d = length(off) / r;
	float soft = clamp(pixel * cells / r * 1.2, 0.06, 0.7);
	return vec3(off / r, (1.0 - smoothstep(1.0 - soft, 1.0 + soft * 0.3, d)) * fade);
}

// Drops that run, each with its trail.
vec3 runners(vec2 m, float water, float pixel) {
	const float LANES = 26.0;
	float fade = 1.0 - smoothstep(0.35, 0.8, pixel * LANES * 1.6);
	if (fade <= 0.0 || water < 0.30) return vec3(0.0);
	float lane = floor(m.x * LANES);
	vec3 h = luck(vec2(lane, 7.0));
	float y = m.y * 2.2 + flow * 2.2 * (0.55 + 0.9 * h.x) + h.y * 11.0;
	float n = floor(y);
	vec3 k = luck(vec2(lane, n));
	if (k.x > (water - 0.25) * 0.95) return vec3(0.0);
	float u = rising ? 1.0 - y + n : y - n;                 // 0 = the head
	float bend = sin(m.y * 23.0 + h.z * 9.0) * 0.10 + sin(m.y * 57.0 + h.x * 5.0) * 0.05;
	float x = fract(m.x * LANES) - 0.5 - (k.y - 0.5) * 0.45 - bend;
	float head = length(vec2(x, (u - 0.07) / 2.2 * LANES)) / 0.17;
	float trail = abs(x) / mix(0.10, 0.03, u) ;
	float in_head = 1.0 - smoothstep(0.75, 1.0, head);
	float in_trail = (1.0 - smoothstep(0.6, 1.0, trail)) * step(0.07, u) * (1.0 - smoothstep(0.35, 0.95, u)) * 0.75;
	vec2 slope = in_head > in_trail ? vec2(x / 0.17, (u - 0.07) / 2.2 * LANES / 0.17) : vec2(x / 0.10, 0.0);
	return vec3(slope, max(in_head, in_trail) * fade);
}

void fragment() {
	vec3 n = normalize(v_n);
	vec3 ax;
	vec2 m;
	vec4 d;
	bool on_pane = false;
#ifdef PANE
	on_pane = UV2.x > -1.0;
	if (on_pane) {
		m = UV2 * size;
		d = texture(pane, UV2);
		ax = vec3(0.0, 0.0, 1.0);
	} else
#endif
	{
		if (of_dash(v_p)) {
			discard;
		}
		vec3 a = abs(n);
		m = a.y > 0.75 ? v_p.zx : (a.x > a.z ? v_p.zy : v_p.xy);
		ax = a.y > 0.75 || a.x > a.z ? vec3(0.0, 0.0, 1.0) : vec3(1.0, 0.0, 0.0);
		d = vec4(side, 0.0, 0.0, 0.0);
	}
	if (max(max(d.r, d.g), max(d.b, d.a)) < 0.004 && frost < 0.004) {
		discard;
	}
	float pixel = length(fwidth(m)) * 0.7;
	float water = d.r * (1.0 - d.b);
	// The most wins.
	vec3 w = drops(m, 62.0, 3.0, water, on_pane, pixel);
	vec3 fine = drops(m + 0.37, 145.0, 19.0, water * 1.15, on_pane, pixel);
	if (fine.z > w.z) w = fine;
#ifdef RICH
	fine = drops(m + 0.11, 260.0, 47.0, water * 0.9, on_pane, pixel);
	fine.z *= 0.8;
	if (fine.z > w.z) w = fine;
#endif
	vec3 run = runners(m, water, pixel);
	if (run.z > w.z) w = run;
	// So much water that it is one sheet
	float sheet = smoothstep(0.62, 1.0, water) * 0.85;
	vec2 wave = vec2(0.0);
	if (sheet > 0.0) {
		wave = (texture(detail, m * vec2(3.1, 1.1) + vec2(0.0, flow * 1.3)).xy + texture(detail, m * vec2(7.3, 2.3) + vec2(0.4, flow * 2.9)).xy - 1.0) * 1.6 * sheet;
	}
	vec2 slope = w.z > 0.01 ? w.xy : wave;
	float deep = clamp(dot(w.xy, w.xy), 0.0, 1.0);

	mat3 back = mat3(VIEW_MATRIX) * transpose(mat3(to_car));
	vec3 vn = normalize(back * n);
	vec3 vx = normalize(back * ax);
	vec3 vy = normalize(cross(vx, vn));
	if (dot(back * vec3(0.0, 1.0, 0.0), vy) < 0.0) vy = -vy;
	bool through = dot(vn, VIEW) < 0.0;         // the inner side
	if (through) vn = -vn;

	// A drop is a lens: it shows what is behind it upside down, dark at its rim.
	float wet = max(w.z, sheet * 0.5);
	vec3 seen;
	float a;
#ifdef RICH
	vec2 lens = (vx.xy * slope.x + vy.xy * slope.y) * vec2(1.0, -1.0) * (w.z > 0.01 ? 0.085 : 0.018);
	lens.x *= VIEWPORT_SIZE.y / VIEWPORT_SIZE.x;
	seen = textureLod(screen, clamp(SCREEN_UV - lens, vec2(0.002), vec2(0.998)), w.z > 0.01 ? 0.0 : 1.5 * sheet).rgb * mix(1.04, 0.62, deep * deep * w.z);
	if (!through) seen = mix(seen, pane_film.rgb * weather_low.rgb, pane_film.a);        // the picture behind the drop has no glass in it yet
	seen += weather_low.rgb * 0.05 * (1.0 - deep) * light;
	a = max(w.z * 0.96, sheet * 0.75);
#else
	float up = clamp(0.5 - slope.y * 0.75, 0.0, 1.0);
	seen = mix(weather_low.rgb * vec3(0.40, 0.41, 0.42), mix(weather_low.rgb, weather_top.rgb, 0.2) * 1.12, smoothstep(0.20, 0.80, up)) * light;
	seen *= mix(1.0, 0.62, deep * deep);
	a = max(w.z * mix(0.30, 0.62, deep), sheet * 0.24);
#endif
	// Too far to tell the drops apart: a grey veil.
	float veil = water * 0.16 * smoothstep(0.004, 0.012, pixel);
	a = max(a, veil);
	vec3 glow = seen;
	vec3 paint = vec3(0.0);
	float rough = 0.06;

#ifdef PANE
	if (on_pane && (d.a > 0.01 || d.g > 0.01 || d.b > 0.01)) {
		vec3 rub = texture(detail, m * 2.1).rgb;
		vec3 broad = (d.g > 0.01 || d.b > 0.01) ? texture(detail, m * vec2(0.55, 0.38)).rgb : vec3(0.5);
		// Strokes of the blade (only needed when film or mud is present)
		float stroke = 0.5;
		if (d.a > 0.01 || d.g > 0.01) {
			for (int i = 0; i < 4; i++) {
				if (wiper[i].w > 0.0) {
					vec2 q = m - wiper[i].xy;
					float r2 = dot(q, q);
					if (r2 > wiper[i].z * wiper[i].z && r2 < wiper[i].w * wiper[i].w) stroke = texture(detail, vec2(sqrt(r2) * 9.0, 0.37 + float(i) * 0.21 + atan(q.y, q.x) * 0.03)).b;
				}
			}
		}
		if (d.a > 0.01) {
			float film = d.a * (0.05 + 0.24 * smoothstep(0.35, 0.8, stroke)) + 0.34 * smoothstep(0.75, 1.0, d.a) * smoothstep(0.35, 0.75, rub.b);
			film *= 1.0 - w.z;
			glow = mix(glow, weather_low.rgb * 0.92 * light, film / max(film + a, 0.001));
			a = 1.0 - (1.0 - a) * (1.0 - film);
		}
		if (d.g > 0.01) {
			float rank = clamp((broad.b * 0.5 + rub.b * 0.5 - 0.22) * 1.9, 0.0, 1.0);
			float smear = clamp(d.g * (0.35 + 1.1 * stroke), 0.0, 1.0);
			float lump = smoothstep(rank - 0.10, rank + 0.10, d.g * 1.22 - 0.10);
			float mud = max(lump * 0.97, 0.66 * smoothstep(0.0, 0.6, smear));
			vec3 earth = texture(mud_albedo, m * 0.7).rgb * vec3(0.92, 0.75, 0.60) * mix(1.45, 0.55 + 0.75 * rub.b, lump);
			paint = mix(paint, earth, mud);
			glow *= 1.0 - mud;
			a = 1.0 - (1.0 - a) * (1.0 - mud);
			paint /= max(a, 0.001);
			rough = mix(rough, 0.8, mud);
		}
		if (d.b > 0.01) {
			float rank = clamp((broad.b * 0.35 + rub.b * 0.65 - 0.2) * 1.8, 0.0, 1.0);
			float snow = max(smoothstep(rank - 0.16, rank + 0.16, d.b * 1.35 - 0.12) * 0.97, 0.42 * smoothstep(0.0, 0.6, d.b));
			paint = mix(paint, vec3(0.80, 0.84, 0.90) * (0.88 + 0.2 * rub.b), snow);
			// From inside some daylight comes through.
			glow = mix(glow, weather_low.rgb * 0.16 * light, snow);
			a = 1.0 - (1.0 - a) * (1.0 - snow);
			rough = mix(rough, 0.9, snow);
		}
	}
#endif
	// Winter freezing frost crystals + organic heater defrost expanding from dashboard vents (0 cost when frost == 0)
	if (frost > 0.004) {
		vec3 cr1 = texture(detail, m * 2.6).rgb;
		vec3 cr2 = texture(detail, m * 9.2 + vec2(0.17, 0.43)).rgb;
		float grain = clamp(cr1.b * 0.58 + cr2.b * 0.42, 0.0, 1.0);
		float edge_w = 0.65;
		float vent_d = 0.55;
#ifdef PANE
		if (on_pane) {
			vec2 u = UV2;
			// Thicker rime along roof/pillar edges; twin lower-center heater vents clear upward in a natural fan!
			edge_w = clamp(length((u - vec2(0.5, 0.42)) * vec2(1.25, 1.40)), 0.0, 1.15);
			float vL = length((u - vec2(0.32, 0.18)) * vec2(1.05, 1.25));
			float vR = length((u - vec2(0.68, 0.18)) * vec2(1.05, 1.25));
			vent_d = min(vL, vR);
		} else
#endif
		{
			// Side & rear windows frost heaviest near edges and thaw from cabin-warm center outward
			edge_w = clamp(0.45 + 0.45 * abs(fract(m.x * 0.85) - 0.5) * 2.0 + 0.35 * abs(fract(m.y * 1.1) - 0.5) * 2.0, 0.0, 1.1);
			vent_d = clamp(0.30 + 0.55 * abs(n.y) + 0.30 * grain, 0.0, 1.1);
		}
		float melt_r = defrost * 1.18 - 0.18 * (grain - 0.5);
		float thaw_mask = smoothstep(melt_r - 0.18, melt_r + 0.16, vent_d);
		float cover = clamp((frost * (0.48 + 0.68 * edge_w) - 0.18 * (1.0 - grain)) * thaw_mask, 0.0, 1.0);
		// Keep a semi-translucent crystalline look (never an opaque white brick blocking driving visibility!)
		float ice_a = smoothstep(0.04, 0.68, cover) * mix(0.32, 0.78, smoothstep(0.35, 1.0, edge_w));
		if (ice_a > 0.005) {
			vec3 ice_tint = mix(vec3(0.80, 0.89, 0.98), vec3(0.95, 0.98, 1.0), cr2.b);
			vec3 ice_glow = (weather_low.rgb * 0.46 + vec3(0.05, 0.07, 0.10)) * light * ice_tint;
#ifdef RICH
			vec2 f_off = (cr2.xy - 0.5) * 0.014 * ice_a;
			vec3 refr = textureLod(screen, clamp(SCREEN_UV + f_off, vec2(0.002), vec2(0.998)), 2.2 * ice_a).rgb;
			ice_glow = mix(refr * ice_tint * 0.92, ice_glow * 1.15, 0.48);
#endif
			paint = mix(paint, ice_tint * 0.85, ice_a * 0.55);
			glow = mix(glow, ice_glow, ice_a / max(ice_a + a, 0.001));
			a = 1.0 - (1.0 - a) * (1.0 - ice_a);
			rough = mix(rough, 0.58 + 0.24 * (1.0 - cr2.b), ice_a);
		}
	}
	if (a < 0.004) {
		discard;
	}
	if (through) {
		paint = mix(paint, cabin_film.rgb, cabin_film.a);
		glow *= 1.0 - cabin_film.a;
	}
	ALBEDO = paint;
	EMISSION = glow;
	ALPHA = clamp(a, 0.0, 1.0);
	NORMAL = normalize(vn + (vx * slope.x + vy * slope.y) * 0.55 * step(0.01, wet));
	ROUGHNESS = rough;
	SPECULAR = mix(0.0, 0.5, wet);
}
"""

var main: Node
var _shaders := {}
var _textures := {}
var _warm := {}                 # quality, smoothing of edges and layout of a window mesh -> compiled for them
var _warm_for := []             # the car, quality and smoothing looked at last
var _drying := {}               # id of the slot root -> drops on the windows of a vehicle that has no ;rixof_windscreen
var _frost := {}                # id of the slot root -> {"frost": float, "defrost": float}


func _init(m: Node) -> void:
	main = m


func clear_frost_for(slot: Dictionary) -> void:
	if slot.is_empty() or slot.get("root") == null or not is_instance_valid(slot.root):
		return
	_frost.erase(slot.root.get_instance_id())


## Winter glass frost & cabin heater defrost (0 overhead above 0 C).
func _update_frost(i: int, slot: Dictionary, s: Dictionary, dt: float) -> Vector2:
	var sim = main.sim_node
	if main.has_method("_is_open_cockpit_actor") and main._is_open_cockpit_actor(i):
		return Vector2.ZERO
	if (sim.is_open_cockpit_for(i) if sim.has_method("is_open_cockpit_for") else sim.is_bike_for(i)):
		return Vector2.ZERO
	var id: int = slot.root.get_instance_id()
	var amb_c: float = float(sim.get_ambient_temp_c())
	var eng_c: float = float(sim.get_engine_temp_c_for(i))
	var eng_run: bool = bool(sim.is_engine_running_for(i))
	var snow_amt: float = float(main.weather.snow()) if main.winter_mode else 0.0
	var open_sky: float = float(sim.get_open_sky_for(i))
	var st: Dictionary = _frost.get(id, {})
	if st.is_empty():
		# Freshly spawned or cooled car in freezing air starts realistically frosted!
		var init_cold := clampf((-amb_c - 1.5) / 22.0, 0.0, 1.0)
		var init_def := clampf((eng_c - 34.0) / 46.0, 0.0, 1.0) if eng_run else 0.0
		var init_f := init_cold * (1.0 - init_def * 0.85) if amb_c <= -2.0 else 0.0
		st = {"frost": init_f, "defrost": init_def}
		_frost[id] = st
	if dt > 0.0 and not main.replay.active:
		var cold := clampf((-amb_c - 0.5) / 24.0, 0.0, 1.0)
		var target_frost := cold * (0.68 + 0.32 * clampf(snow_amt * 1.4 + open_sky * 0.45, 0.0, 1.0)) if amb_c < -0.5 else 0.0
		var heater_pwr := clampf((eng_c - 32.0) / 48.0, 0.0, 1.0) if eng_run else 0.0
		var wash_boost := clampf(float(s.get("spray", 0.0)) * 0.42, 0.0, 0.42) if amb_c > -4.0 else 0.0
		var target_def := clampf(heater_pwr + wash_boost, 0.0, 1.0) if amb_c < -0.5 else 1.0
		# Instant frost jump when player clicks "Cool Engine" in freezing air
		if amb_c <= -2.0 and eng_c <= amb_c + 6.0 and not eng_run and float(st.frost) < target_frost * 0.7:
			st.frost = maxf(float(st.frost), target_frost * 0.85)
			st.defrost = minf(float(st.defrost), 0.08)
		var f_rate := (0.045 + 0.055 * snow_amt) if target_frost > float(st.frost) else 0.14
		var d_rate := (0.065 + 0.12 * heater_pwr + wash_boost * 0.4) if target_def > float(st.defrost) else 0.025
		st.frost = move_toward(float(st.frost), target_frost, dt * f_rate)
		st.defrost = move_toward(float(st.defrost), target_def, dt * d_rate)
		if float(st.frost) < 0.005 and amb_c >= 0.0:
			_frost.erase(id)
			return Vector2.ZERO
	var f_val := float(st.frost)
	var d_val := float(st.defrost)
	# Once completely defrosted (defrost >= 0.99), turn off shader pass cleanly!
	if f_val < 0.008 or d_val >= 0.995:
		return Vector2.ZERO
	return Vector2(f_val, d_val)


## After the dirt was laid over the vehicles, once per frame.
func update() -> void:
	var sim = main.sim_node
	var slots: Array = main.vehicle_slots
	var count := mini(slots.size(), sim.get_vehicle_count())
	var active: int = sim.get_active_vehicle_index()
	var dt: float = main.get_process_delta_time() * main.world_rate()
	if active >= 0 and active < count:
		_warm_up(slots[active])
	var near := []
	for i in count:
		var slot: Dictionary = slots[i]
		if slot.get("traffic_simplified", false):
			continue
		var s: Dictionary = main.wipers.state(i)
		var wet: bool = _any_rain(i, dt) if s.is_empty() else s.side > 0.01 or s.marked
		var fr: Vector2 = Vector2.ZERO if slot.get("traffic_frozen", false) else _update_frost(i, slot, s, dt)
		if slot.get("traffic_frozen", false) or (not wet and fr.x < 0.008):
			_off(slot)
			continue
		var at: Vector3 = sim.get_vehicle_position_for(i)
		var far: float = main.camera.global_position.distance_to(at)
		if far > NEAR and i != active:
			_off(slot)
			continue
		near.append([far if i != active else -1.0, i, s, fr])
	near.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	for k in near.size():
		if k < (MAX_CARS if main.gfx_preset >= 1 else 1):
			_on(near[k][1], slots[near[k][1]], near[k][2], near[k][3])
		else:
			_off(slots[near[k][1]])
	for i in count:
		if not slots[i].get("traffic_simplified", false):
			main._dirt.order_windows(slots[i])


## Vehicles that name no windscreen still get wet.
func _any_rain(i: int, dt: float) -> bool:
	var id: int = main.vehicle_slots[i].root.get_instance_id()
	if main.replay.active:
		var shown: float = main.replay.effects.drops_at(id, main.replay._clip_start + main.replay.cursor)
		_drying[id] = shown
		return shown > 0.01
	var wet: float = _drying.get(id, 0.0)
	var r: float = main.weather.rain() * main.sim_node.get_open_sky_for(i) if main.weather.rain() > 0.0 else 0.0
	wet = move_toward(wet, minf(1.0, 0.25 + r), dt * (0.03 + 0.2 * r)) if r > 0.0 else maxf(0.0, wet - dt * 0.02)
	wet = maxf(wet, main.sim_node.get_splash_for(i))         # of a puddle
	if wet > 0.0:
		_drying[id] = wet
	else:
		_drying.erase(id)
	main.replay.effects.note_drops(id, wet)
	return wet > 0.01


func restore_live() -> void:
	for id: int in _drying:
		_drying[id] = main.replay.effects.drops_at(id, INF)


func _rich() -> bool:
	return int(main.gfx_preset) >= 2 and not OS.has_feature("mobile")


## The shaders of wet glass and of the spray are compiled when the car is there and not when it first drives into water, where
## that stopped the picture: specks before the camera for a few frames, one for every kind of mesh the windows of this car have.
func _warm_up(slot: Dictionary) -> void:
	var now := [slot.root.get_instance_id(), _rich(), main.get_viewport().msaa_3d]
	if now == _warm_for:
		return
	_warm_for = now
	var meshes := []
	for mi: Variant in slot.get("flex_instances", []):
		if is_instance_valid(mi) and mi.mesh is ArrayMesh and mi.mesh.get_surface_count() > 0 and main._dirt.is_window(mi):
			var kind := [now[1], now[2], mi.mesh.surface_get_format(0)]
			if not _warm.has(kind):
				_warm[kind] = true
				meshes.append(mi.mesh)
	if meshes.is_empty():
		return
	var specks := Node3D.new()
	specks.name = "WetGlassWarmUp"
	specks.position.z = -0.5
	var dry := ImageTexture.create_from_image(Image.create_empty(1, 1, false, Image.FORMAT_RGBA8))
	for defines: String in ["PANE" + ("\n#define RICH" if now[1] else ""), "RICH" if now[1] else ""]:
		var m := _material(defines)
		m.set_shader_parameter("pane", dry)
		for mesh: Mesh in meshes:
			var speck := MeshInstance3D.new()
			speck.mesh = mesh
			speck.scale = Vector3.ONE * 0.0002
			speck.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			speck.material_override = m
			specks.add_child(speck)
	if main.tire_effects != null:
		var spray := MultiMeshInstance3D.new()       # one piece whose life is over: drawn, nowhere to be seen
		spray.multimesh = MultiMesh.new()
		spray.multimesh.transform_format = MultiMesh.TRANSFORM_3D
		spray.multimesh.use_colors = true
		spray.multimesh.mesh = QuadMesh.new()
		spray.multimesh.instance_count = 1
		spray.multimesh.set_instance_transform(0, Transform3D(Vector3(-100.0, 0.01, 0.0), Vector3.ZERO, Vector3.ZERO, Vector3.ZERO))
		spray.multimesh.custom_aabb = AABB(Vector3.ONE * -1.0, Vector3.ONE * 2.0)
		spray.material_override = main.tire_effects.spray.material_override
		specks.add_child(spray)
	main.camera.add_child(specks)
	for k in 4:
		await main.get_tree().process_frame
	if is_instance_valid(specks):
		specks.queue_free()


func _on(i: int, slot: Dictionary, s: Dictionary, fr: Vector2 = Vector2.ZERO) -> void:
	var cabin: Dictionary = main.sim_node.get_cabin_for(i)
	if cabin.is_empty():
		return
	var g: Dictionary = slot.get_or_add("glass", {"rev": -1, "rear_rev": -1, "flow": 0.0, "rising": false})
	var rich := _rich()
	if g.get("rich") != rich:
		_off(slot)
		g.rich = rich
		g.pane = _material("PANE" + ("\n#define RICH" if rich else ""))
		g.other = _material("RICH" if rich else "")
		g.windows = []
		var info: Dictionary = main.sim_node.get_windscreen_info_for(i)
		g.part = int(info.get("part", -1))
		g.pane.set_shader_parameter("size", info.get("size", Vector2.ONE))
		g.pane.set_shader_parameter("mud_albedo", _textures.mud_albedo)
		g.pane.set_shader_parameter("wiper", _wiped(info))
		g.has_map = not info.is_empty()
		var rinfo: Variant = info.get("rear", {})
		g.has_rear = (rinfo is Dictionary) and not (rinfo as Dictionary).is_empty()
		if g.has_rear:
			var rd: Dictionary = rinfo
			g.rear_part = int(rd.get("part", -1))
			g.rear_pane = _material("PANE" + ("\n#define RICH" if rich else ""))
			g.rear_pane.set_shader_parameter("size", rd.get("size", Vector2.ONE))
			g.rear_pane.set_shader_parameter("mud_albedo", _textures.mud_albedo)
			g.rear_pane.set_shader_parameter("wiper", _wiped(rd))
			g.rear_rev = -1
		else:
			g.rear_part = -1
			g.rear_pane = null
	if not s.is_empty() and g.has_map:
		if g.rev != s.rev:
			g.rev = s.rev
			var img: Image = main.sim_node.get_windscreen_image_for(i)
			if g.has("tex"):
				g.tex.update(img)
			else:
				g.tex = ImageTexture.create_from_image(img)
		g.pane.set_shader_parameter("pane", g.tex)
		if s.flow != g.flow:
			g.rising = s.flow < g.flow and g.flow - s.flow < 10.0
			g.flow = s.flow
	if g.get("has_rear", false) and g.get("rear_pane", null) != null and main.sim_node.has_method("get_rear_windscreen_state_for"):
		var rs: PackedFloat32Array = main.sim_node.get_rear_windscreen_state_for(i)
		if rs.size() >= 1:
			var rrev := int(rs[0])
			if g.get("rear_rev", -1) != rrev:
				g.rear_rev = rrev
				var rimg: Image = main.sim_node.get_rear_windscreen_image_for(i)
				if rimg != null:
					if g.has("rear_tex"):
						g.rear_tex.update(rimg)
					else:
						g.rear_tex = ImageTexture.create_from_image(rimg)
			if g.has("rear_tex"):
				g.rear_pane.set_shader_parameter("pane", g.rear_tex)
	var light := _light()
	var mats: Array[ShaderMaterial] = [g.pane, g.other]
	if g.get("rear_pane", null) != null:
		mats.append(g.rear_pane)
	VehicleDirt.tell_cabin(mats, cabin)
	for m: ShaderMaterial in mats:
		m.set_shader_parameter("side", s.get("side", _drying.get(slot.root.get_instance_id(), 0.0)))
		m.set_shader_parameter("flow", s.get("flow", 0.0))
		m.set_shader_parameter("rising", g.rising)
		m.set_shader_parameter("light", light)
		m.set_shader_parameter("frost", fr.x)
		m.set_shader_parameter("defrost", fr.y)
	_cover(slot, g)


## Pivot and reach of every wiper on the pane, for the lines a blade leaves.
static func _wiped(info: Dictionary) -> PackedVector4Array:
	var out := PackedVector4Array()
	out.resize(4)
	var k := 0
	for w: Dictionary in info.get("wipers", []):
		if k < 4:
			var t: float = deg_to_rad(w.tilt)
			var tip := Vector2(w.arm + 0.5 * w.blade * cos(t), 0.5 * w.blade * sin(t))
			var heel := Vector2(w.arm - 0.5 * w.blade * cos(t), 0.5 * w.blade * sin(t))
			out[k] = Vector4(w.at.x, w.at.y, minf(tip.length(), heel.length()), maxf(tip.length(), heel.length()))
		k += 1
	return out


## The sky colours are those of the day; at night the drops only have what light there is.
func _light() -> float:
	return 1.0 + main.weather._flash * 0.8


## The dirt of the car lies on the same meshes: then this is its second pass.
func _cover(slot: Dictionary, g: Dictionary) -> void:
	var parts: Array = slot.get("flex_instances", [])
	var d: Dictionary = slot.get("dirt", {})
	g.windows = main._dirt.windows(slot).glass
	for mi: MeshInstance3D in g.windows:
		var mine: ShaderMaterial = g.other
		if g.has_map and g.part >= 0 and g.part < parts.size() and parts[g.part] == mi:
			mine = g.pane
		elif g.get("has_rear", false) and g.get("rear_pane", null) != null and g.get("rear_part", -1) >= 0 and g.rear_part < parts.size() and parts[g.rear_part] == mi:
			mine = g.rear_pane
		var under := mi.material_overlay as ShaderMaterial
		if not d.is_empty() and under != null and under in [d.get("glass"), d.get("pane"), d.get("rear")]:
			if under.next_pass != mine:
				under.next_pass = mine
				under.set_shader_parameter("split", mine == g.pane or mine == g.get("rear_pane", null))
		elif under != mine:
			mi.material_overlay = mine
	g.on = true


func _off(slot: Dictionary) -> void:
	var g: Dictionary = slot.get("glass", {})
	if not g.get("on", false):
		return
	g.on = false
	for mi in g.windows:
		if is_instance_valid(mi) and mi.material_overlay != null and mi.material_overlay in [g.pane, g.other, g.get("rear_pane", null)]:
			mi.material_overlay = null
	var d: Dictionary = slot.get("dirt", {})
	for k: String in ["glass", "pane", "rear"]:
		if d.has(k):
			d[k].next_pass = null
			d[k].set_shader_parameter("split", false)


func _material(defines: String) -> ShaderMaterial:
	if _textures.is_empty():
		_textures = {"mud_albedo": load("res://assets/effects/mud_albedo.jpg"), "detail": load("res://assets/effects/mud_detail.jpg")}
	if not _shaders.has(defines):
		var sh := Shader.new()
		sh.code = ("" if defines.is_empty() else "#define " + defines + "\n") + SHADER.replace("%s", VehicleDirt.DASH)
		_shaders[defines] = sh
	var m := ShaderMaterial.new()
	m.shader = _shaders[defines]
	m.render_priority = VehicleDirt.PRIORITY + 1
	m.set_shader_parameter("detail", _textures.detail)
	return m
