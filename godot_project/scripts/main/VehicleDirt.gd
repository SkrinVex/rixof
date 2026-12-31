class_name VehicleDirt
extends RefCounted
## Mud and snow on vehicles, and the water of puddles. How much sits where comes from C++ (core/BodyDirt.h): a coarse box of
## amounts around each dirty vehicle. This lays a second material over its meshes that turns the amounts into clumps, splashes, a
## film of dirt and drops. The drops on the windows are in GlassRain.gd. A clean, dry vehicle has no such material and costs nothing.

## The glass over the instruments may be in one mesh with the windows: neither rain nor mud gets there.
const DASH := """
uniform bool has_dash = false;
uniform vec4 screen_plane;              // of the windscreen, in the coordinates of the car
uniform vec3 cabin_lo;
uniform vec3 cabin_hi;

bool of_dash(vec3 q) {
	float mid = cabin_lo.y + 1.5;       // the middle of the windscreen
	return has_dash && dot(q, screen_plane.xyz) < screen_plane.w - 0.10 && q.y < mid && abs(q.z - 0.5 * (cabin_lo.z + cabin_hi.z)) < 0.5 * (cabin_hi.z - cabin_lo.z) - 0.30
			&& q.x > (screen_plane.w - screen_plane.y * mid) / screen_plane.x - 1.1;
}
"""

const SHADER := """
shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, diffuse_lambert;
uniform sampler2D mud_albedo : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D mud_detail : filter_linear_mipmap, repeat_enable;      // normal x, y, height
uniform mat4 to_box;            // world -> 0..1 in the box; for a wheel world -> metres in the frame of its rim
#ifdef WHEEL
uniform vec2 amount;
#else
uniform sampler3D dirt_tex : filter_linear, repeat_disable;              // mud, snow
uniform vec3 box_size;
#endif
#if !defined(WHEEL) && (!defined(GLASS) || defined(LAMP))
#define WATER
uniform sampler3D wet_tex : filter_linear, repeat_disable;
uniform bool has_wet = false;
global uniform vec4 weather_low;        // the sky at the horizon and above, linear
global uniform vec4 weather_top;
#endif
#ifdef GLASS
#ifndef LAMP
#define WINDOW
uniform mat4 to_car;            // world -> along, up, to the side
varying vec3 v_c;
%s
#endif
#endif
#ifdef WINDOW
uniform vec4 cabin_film = vec4(0.0);  // tint film between the camera outside and a window it sees through the cabin, see order_windows()
#endif
#ifdef PANE
uniform bool split = false;     // the windscreen has its own picture of the mud on it, see GlassRain.gd
#endif
#ifndef WHEEL
varying vec2 v_shut;            // how shut in the surface is, before and behind it: core/BodyShell.h; 0 where nobody knows
#endif
varying vec3 v_p;
varying vec3 v_n;
varying vec3 v_wn;

void vertex() {
	vec3 wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_wn = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	v_p = (to_box * vec4(wp, 1.0)).xyz;
	v_n = mat3(to_box) * v_wn;
#ifndef WHEEL
	v_n *= box_size;
	v_shut = CUSTOM0.xy;
#endif
#ifdef WINDOW
	v_c = (to_car * vec4(wp, 1.0)).xyz;
#endif
	// Towards the eye by a hair: the same place on the screen, but safely on top of the panel.
	vec3 eye = CAMERA_POSITION_WORLD - wp;
	float far = length(eye);
	vec3 w_off = eye / max(far, 0.01) * min(0.0015 + 0.00025 * far, 0.3 * far);
	mat3 mb = mat3(MODEL_MATRIX);
	VERTEX += vec3(dot(mb[0], w_off) / max(dot(mb[0], mb[0]), 1e-6), dot(mb[1], w_off) / max(dot(mb[1], mb[1]), 1e-6), dot(mb[2], w_off) / max(dot(mb[2], mb[2]), 1e-6));
}

vec4 look(sampler2D tex, vec3 p, vec3 w, float scale) {
	vec3 q = p * scale, dx = dFdx(p) * scale, dy = dFdy(p) * scale;
#ifdef RICH
	vec4 c = vec4(0.0);
	if (w.x > 0.02) c += textureGrad(tex, q.zy, dx.zy, dy.zy) * w.x;
	if (w.y > 0.02) c += textureGrad(tex, q.xz, dx.xz, dy.xz) * w.y;
	if (w.z > 0.02) c += textureGrad(tex, q.xy, dx.xy, dy.xy) * w.z;
	return c;
#else
	if (w.y > 0.5) return textureGrad(tex, q.xz, dx.xz, dy.xz);
	return w.x > 0.5 ? textureGrad(tex, q.zy, dx.zy, dy.zy) : textureGrad(tex, q.xy, dx.xy, dy.xy);
#endif
}

// A drop in some of the cells, none like the other.
float drops(vec2 uv, float chance) {
	vec2 c = floor(uv);
	vec3 h = fract(vec3(c.x, c.y, c.x + c.y) * vec3(0.1031, 0.1030, 0.0973));
	h += dot(h, h.yzx + 33.33);
	h = fract((h.xxy + h.yzz) * h.zyx);
	if (fract(h.x * 7.31 + h.y * 3.77) > chance) {
		return 0.0;
	}
	float r = 0.07 + 0.24 * h.z * h.z;
	vec2 off = (fract(uv) - 0.5 - (h.xy - 0.5) * (1.0 - 2.4 * r)) * vec2(1.0, 0.75 + 0.25 * h.x);
	return 1.0 - smoothstep(r - 0.03, r + 0.03, length(off));
}

#ifdef WATER
vec3 luck(vec2 c) {
	vec3 h = fract(vec3(c.x, c.y, c.x + c.y) * vec3(0.1031, 0.1030, 0.0973));
	h += dot(h, h.yzx + 33.33);
	return fract((h.xxy + h.yzz) * h.zyx);
}

// Water on paint, one drop per cell: slope of its surface, how much of a drop is here.
vec3 beads(vec2 m, float cells, float seed, float water, float pixel) {
	float fade = 1.0 - smoothstep(0.30, 0.75, pixel * cells);
	if (fade <= 0.0) return vec3(0.0);
	float turn = 0.45 + seed * 0.7;                          // askew, or the eye finds the grid
	mat2 askew = mat2(vec2(cos(turn), sin(turn)), vec2(-sin(turn), cos(turn)));
	vec2 q = askew * m * cells;
	q.x += floor(q.y) * 0.381;
	vec2 c = floor(q);
	vec3 h = luck(c + seed);
	float r = (0.10 + 0.34 * h.y * h.y * h.y) * smoothstep(h.z * 1.5, h.z * 1.5 + 0.25, water);        // even soaked, half the cells are bare
	if (r < 0.03) return vec3(0.0);
	vec2 off = (q - c - 0.5 - (h.xy - 0.5) * (1.0 - 2.2 * r)) * askew;
	off += 0.022 * sin(m.yx * cells * 9.0 + h.zx * 20.0);
	off.y *= off.y > 0.0 ? 0.74 : 1.0;                       // it hangs
	float soft = clamp(pixel * cells / r * 1.2, 0.06, 0.7);
	return vec3(off / r, (1.0 - smoothstep(1.0 - soft, 1.0 + soft * 0.3, length(off) / r)) * fade);
}

// On upright panels it runs down: a head and the wet track above it.
vec3 runs(vec2 m, float water, float pixel) {
	const float LANES = 17.0;
	float fade = 1.0 - smoothstep(0.35, 0.8, pixel * LANES * 1.6);
	if (fade <= 0.0 || water < 0.30) return vec3(0.0);
	float lane = floor(m.x * LANES);
	vec3 h = luck(vec2(lane, 11.0));
	float y = m.y * 2.6 + h.y * 11.0;
	vec3 k = luck(vec2(lane, floor(y)));
	if (k.x > (water - 0.25) * 0.8) return vec3(0.0);
	float u = fract(y);
	float x = fract(m.x * LANES) - 0.5 - (k.y - 0.5) * 0.5 - sin(m.y * 21.0 + h.z * 9.0) * 0.07 - sin(m.y * 53.0 + h.x * 5.0) * 0.04;
	float head = length(vec2(x, (u - 0.08) / 2.6 * LANES)) / 0.13;
	float track = abs(x) / mix(0.09, 0.02, u);
	float in_track = (1.0 - smoothstep(0.6, 1.0, track)) * step(0.08, u) * (1.0 - smoothstep(0.35, 0.95, u)) * 0.6;
	float in_head = 1.0 - smoothstep(0.75, 1.0, head);
	return vec3(in_head > in_track ? vec2(x, (u - 0.08) / 2.6 * LANES) / 0.13 : vec2(x / 0.09, 0.0), max(in_head, in_track) * fade);
}
#endif

void fragment() {
#ifdef WINDOW
	if (of_dash(v_c)) {
		discard;
	}
#endif
#ifdef PANE
	if (split && UV2.x > -1.0) {
		discard;
	}
#endif
	vec3 wn = normalize(v_wn);
	vec3 n = normalize(v_n);
	float outside = dot(wn, (INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz);
#ifdef WHEEL
	vec3 p = v_p;
	vec2 d = amount;
#else
	vec3 p = v_p * box_size;
	vec2 d = texture(dirt_tex, v_p).rg;
	#ifdef GLASS
	#ifdef LAMP
	d *= 0.85;
	#else
	d *= outside < 0.0 ? 0.45 : 0.62;
	#endif
	#else
	// The inside of the cabin faces its middle.
	vec3 from_mid = normalize((v_p - vec3(0.5, 0.45, 0.5)) + 0.0001);
	float skin = smoothstep(-0.55, -0.25, dot(n, from_mid));
	d *= skin;
	#endif
	// A pane has the cabin on one side, the glass of an instrument on both.
	#ifdef GLASS
	float open = 1.0 - smoothstep(0.70, 0.90, min(v_shut.x, v_shut.y));
	#else
	float open = 1.0 - smoothstep(0.70, 0.90, v_shut.x);
	#endif
	d *= open;
#endif
	float wet = 0.0;
#ifdef WATER
	if (has_wet) {
		wet = texture(wet_tex, v_p).r * open;
	#ifndef GLASS
		wet *= skin;
	#endif
	}
#endif
#ifndef GLASS
	if (outside < -0.02) {
		discard;
	}
#endif
	if (max(max(d.r, d.g), wet) < 0.01) {
		discard;
	}
	vec3 w = abs(n);
#ifdef RICH
	w = pow(w, vec3(4.0));
	w /= w.x + w.y + w.z;
#else
	w = w.y >= max(w.x, w.z) ? vec3(0.0, 1.0, 0.0) : (w.x > w.z ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 0.0, 1.0));
#endif
	vec2 q = w.y > 0.5 ? p.xz : (w.x > 0.5 ? p.zy : p.xy);
	vec3 bent = wn * (outside < 0.0 ? -1.0 : 1.0);
	vec3 paint = vec3(0.0);
	float a = 0.0, mud_a = 0.0, crust = 0.0;
	float rough = 0.9;
	if (max(d.r, d.g) >= 0.01) {
	vec3 broad = look(mud_detail, p * vec3(1.0, 0.7, 1.0), w, 0.55).rgb;
	vec3 fine = look(mud_detail, p, w, 2.1).rgb;
	float rank = clamp((broad.b * 0.55 + fine.b * 0.45 - 0.22) * 1.9, 0.0, 1.0);

	float mud_on = (d.r > 0.005) ? smoothstep(rank - 0.10, rank + 0.10, d.r * 1.22 - 0.10) : 0.0;
	// Single drops ahead of the clumps (gated per-channel so snow-only never hashes mud & vice versa!).
	vec2 some = d * (1.0 - 0.6 * d);
	float spot_r = (d.r > 0.005) ? drops(q * 9.0, some.r + 0.02) : 0.0;
	float spot_g = (d.g > 0.005) ? drops(q * 9.0 + 41.0, some.g) : 0.0;
#ifdef RICH
	if (d.r > 0.005) spot_r = max(spot_r, drops(q * 21.0 + 17.0, some.r * 1.5));
	if (d.g > 0.005) spot_g = max(spot_g, drops(q * 21.0 + 73.0, some.g));
#endif
	mud_on = max(mud_on, spot_r * smoothstep(0.02, 0.10, d.r));
	float film = 0.62 * smoothstep(0.0, 0.7, d.r) * (0.75 + 0.5 * fine.b);
	float up = clamp(wn.y, 0.0, 1.0);
	float snow_on = (d.g > 0.005) ? max(smoothstep(rank - 0.14, rank + 0.14, d.g * (1.15 + 0.35 * up) - 0.12), spot_g) : 0.0;
	float frost = 0.40 * smoothstep(0.0, 0.8, d.g);

	vec3 mud = vec3(0.0);
	if (d.r > 0.005) {
		mud = look(mud_albedo, p, w, 0.7).rgb * vec3(0.92, 0.75, 0.60);
		mud = mix(mud * 1.45, mud * (0.55 + 0.75 * fine.b), mud_on);           // a thin film dries light
		mud *= 1.0 - 0.15 * smoothstep(0.0, 0.5, wet);
	}
	mud_a = max(film, mud_on * 0.98);
	float snow_a = max(frost, snow_on * 0.98);
	a = 1.0 - (1.0 - mud_a) * (1.0 - snow_a);
	paint = mix(mud, vec3(0.80, 0.84, 0.90) * (0.86 + 0.2 * fine.b), snow_a / max(a, 0.001));
#ifdef LAMP
	a *= 0.74;                      // some of the light always finds its way out
#endif
	crust = max(mud_on, snow_on);
	vec2 b = ((fine.xy - 0.5) * 1.1 + (broad.xy - 0.5) * 0.8) * crust;
	// The bump lies in the plane of the panel.
	vec3 t = normalize(abs(wn.y) < 0.9 ? cross(vec3(0.0, 1.0, 0.0), wn) : cross(vec3(1.0, 0.0, 0.0), wn));
	bent += t * b.x + cross(wn, t) * b.y;
	rough = mix(0.92, 0.62 + 0.3 * fine.b, mud_on * (1.0 - snow_on));
	}
	float spec = 0.25;
#ifdef WATER
	if (wet >= 0.01) {
		float pixel = length(fwidth(q)) * 0.7;
		vec3 drop = beads(q, 41.0, 3.0, wet, pixel);
		vec3 more = beads(q + 0.37, 97.0, 19.0, wet, pixel);
		if (more.z > drop.z) drop = more;
	#ifdef RICH
		more = beads(q + 0.11, 190.0, 47.0, wet, pixel);
		if (more.z > drop.z) drop = more;
	#endif
		if (w.y < 0.5) {
			more = runs(q, wet, pixel);
			if (more.z > drop.z) drop = more;
		}
		drop.z *= 1.0 - 0.65 * crust;                       // clods soak it up
		// A thin film darkens and shines, a drop is a small lens: bright below, dark above.
		float soaked = smoothstep(0.0, 0.6, wet);
		float under = 0.13 * soaked * (1.0 - a);
		float deep = clamp(dot(drop.xy, drop.xy), 0.0, 1.0);
		float bright = smoothstep(0.20, 0.80, clamp(0.5 - drop.y * 0.75, 0.0, 1.0));
		vec3 seen = mix(weather_low.rgb * 0.30, mix(weather_low.rgb, weather_top.rgb, 0.2) * 1.05, bright) * mix(1.0, 0.62, deep * deep);
		seen = mix(seen, seen * vec3(0.72, 0.56, 0.40), smoothstep(0.02, 0.25, d.r));      // brown water
		float over = drop.z * mix(0.24, 0.56, deep);
		float all = 1.0 - (1.0 - a) * (1.0 - under) * (1.0 - over);
		paint *= a * (1.0 - over) / max(all, 0.001);
		EMISSION = seen * over / max(all, 0.001);
		a = all;
		mat3 box = transpose(mat3(to_box));                 // its axes in the world
		vec3 ax = normalize(w.y > 0.5 || w.x <= 0.5 ? box[0] : box[2]), ay = normalize(w.y > 0.5 ? box[2] : box[1]);
		bent += (ax * drop.x + ay * drop.y) * 0.6 * drop.z;
		rough = mix(rough, mix(0.10, 0.34, mud_a), max(soaked, drop.z));
		spec = 0.5;
	}
#endif
#ifdef WINDOW
	if (outside < 0.0) paint = mix(paint, cabin_film.rgb, cabin_film.a);
#endif
	ALBEDO = paint;
	ALPHA = a;
	NORMAL = normalize((VIEW_MATRIX * vec4(normalize(bent), 0.0)).xyz);
	ROUGHNESS = rough;
	SPECULAR = spec;
}
"""

static var code := SHADER.replace("%s", DASH)

const PRIORITY := -5                      # before smoke, water and glass
const LENSES := ["light", "lamp", "blinker", "indicator", "lens", "glow", "glass_red", "glass_amber"]
const LAMPS := ["lamp", "_ref", "reflector", "lens"]
const INSIDE := ["interior", "inner_", "seat", "dash", "steer", "pedal", "gauge", "console", "needle", "speedo", "tacho", "doorpanel", "engine", "cluster", "shifter", "gearlever", "rollcage", "_cage", "bucket", "smallhand"]

var main: Node
var _shaders := {}
var _textures := {}
var _warm := false


func _init(m: Node) -> void:
	main = m


## After the vehicles were moved, once per frame.
func update() -> void:
	var sim = main.sim_node
	var slots: Array = main.vehicle_slots
	var active: int = sim.get_active_vehicle_index()
	if not _warm and active >= 0 and active < slots.size() and (main.winter_mode or main._mud.active() or sim.has_water() or main.weather.puddles > 0.0 or main.weather.rain() > 0.0):
		_warm_up(slots[active])
	for i in mini(slots.size(), sim.get_vehicle_count()):
		var slot: Dictionary = slots[i]
		var rev: int = sim.get_dirt_revision_for(i)
		if rev == 0:
			if slot.has("dirt"):
				clean(slot)
			continue
		var pose: Transform3D = sim.get_dirt_pose_for(i)
		if not slot.has("dirt") or slot.dirt.id != rev:
			show(slot, sim.get_dirt_for(i), pose)
		_place(slot, pose)
		tell_cabin([slot.dirt.glass, slot.dirt.pane, slot.dirt.rear] if slot.has("dirt") else [], sim.get_cabin_for(i))


## Where a vehicle can get dirty the shaders are compiled at the start and not at the first splash: specks before the
## camera for a few frames, too small to be seen, one for every kind of mesh this vehicle has.
func _warm_up(slot: Dictionary) -> void:
	_warm = true
	var specks := Node3D.new()
	specks.position.z = -0.5
	var quad := QuadMesh.new()
	quad.size = Vector2(1.5, 1.5)
	var kinds := {-1: quad}
	for mi: Variant in slot.get("flex_instances", []) + slot.get("rim_instances", []) + slot.get("tire_instances", []):
		if is_instance_valid(mi) and mi.mesh is ArrayMesh and mi.mesh.get_surface_count() > 0:
			kinds[mi.mesh.surface_get_format(0)] = mi.mesh
	for defines: String in _variants().values():
		var mat := _material(defines)
		if defines.begins_with("WHEEL"):
			mat.set_shader_parameter("amount", Vector2.ZERO)
		for mesh: Mesh in kinds.values():
			var speck := MeshInstance3D.new()
			speck.mesh = mesh
			speck.scale = Vector3.ONE * 0.0002
			speck.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			speck.material_override = mat
			specks.add_child(speck)
	main.camera.add_child(specks)
	for k in 4:
		await main.get_tree().process_frame
	if is_instance_valid(specks):
		specks.queue_free()


func _rich() -> bool:
	return int(main.gfx_preset) >= 2 and not OS.has_feature("mobile")


func _variants() -> Dictionary:
	var more := "\n#define RICH" if _rich() else ""
	return {"body": "RICH" if _rich() else "", "glass": "GLASS" + more, "pane": "GLASS\n#define PANE" + more, "lens": "GLASS\n#define LAMP" + more, "lamp": "LAMP" + more, "wheel": "WHEEL" + more}


func clean(slot: Dictionary) -> void:
	if not slot.has("dirt"):
		return
	for mi in slot.dirt.meshes:
		if is_instance_valid(mi):
			mi.material_overlay = null
	slot.erase("dirt")


## picture: what get_dirt_for() returns.
func show(slot: Dictionary, picture: Dictionary, _pose: Transform3D) -> void:
	if picture.is_empty():
		clean(slot)
		return
	var size: Vector3i = picture.size
	var d: Dictionary = slot.get_or_add("dirt", {"meshes": [], "size": Vector3i.ZERO, "wheels": []})
	d.id = int(picture.id)
	if d.size != size:
		d.size = size
		d.erase("tex")
		d.erase("wet")
	_fill(d, "tex", size, picture.cells, 2)
	var wet: PackedByteArray = picture.get("wet", PackedByteArray())
	if not wet.is_empty():
		_fill(d, "wet", size, wet, 1)
	var rich := _rich()
	var variants := _variants()
	if d.get("rich") != rich or not d.has("body"):
		d.rich = rich
		d.body = _material(variants.body)
		d.glass = _material(variants.glass)
		d.pane = _material(variants.pane)
		d.rear = _material(variants.pane)
		d.lens = _material(variants.lens)
		d.lens.render_priority = 1                      # lenses are nearly opaque: over them, not under
		d.lamp = _material(variants.lamp)
		d.looks = {}                                    # which of them a mesh gets
		d.wheels = []
	for m: ShaderMaterial in [d.body, d.glass, d.pane, d.rear, d.lens, d.lamp]:
		m.set_shader_parameter("dirt_tex", d.tex)
	for m: ShaderMaterial in [d.body, d.lens, d.lamp]:
		m.set_shader_parameter("has_wet", not wet.is_empty())
		if not wet.is_empty():
			m.set_shader_parameter("wet_tex", d.wet)
	var wheels: PackedByteArray = picture.wheels
	while d.wheels.size() < wheels.size() / 2:
		d.wheels.append(_material(variants.wheel))
	for w in d.wheels.size():
		d.wheels[w].set_shader_parameter("amount", Vector2(wheels[2 * w], wheels[2 * w + 1]) / 255.0)
	_cover(slot, d)


## bytes: of that many amounts per cell.
static func _fill(d: Dictionary, key: String, size: Vector3i, bytes: PackedByteArray, amounts: int) -> void:
	var format := Image.FORMAT_RG8 if amounts == 2 else Image.FORMAT_R8
	var layers: Array[Image] = []
	var layer := size.x * size.y * amounts
	for z in size.z:
		layers.append(Image.create_from_data(size.x, size.y, false, format, bytes.slice(z * layer, (z + 1) * layer)))
	if d.has(key):
		d[key].update(layers)
	else:
		d[key] = ImageTexture3D.new()
		d[key].create(format, size.x, size.y, size.z, false, layers)


## Which mesh gets which material. Again with every new picture: parts, plates and skins may have changed.
func _cover(slot: Dictionary, d: Dictionary) -> void:
	var seen := []
	for mi: MeshInstance3D in slot.get("flex_instances", []):
		var w := int(mi.get_meta("wheel_idx", -1))
		if w >= 0:
			_lay(mi, d.wheels[w] if w < d.wheels.size() else null, seen)
		else:
			_lay(mi, _for_part(mi, slot), seen)
	var plates: Array = slot.get("plate_nodes", {}).values()
	for mi: MeshInstance3D in slot.get("prop_instances", []):
		if is_instance_valid(mi) and (mi.has_meta("mesh_stem") and not mi.has_meta("is_cabin_detail") or mi in plates):
			_lay(mi, _for_part(mi, slot), seen)
	for list: String in ["tire_instances", "rim_instances"]:
		var parts: Array = slot.get(list, [])
		for w in mini(parts.size(), d.wheels.size()):
			_lay(parts[w], d.wheels[w], seen)
	if slot.get("body_mesh_inst") is MeshInstance3D:
		_lay(slot.body_mesh_inst, d.body, seen)
	d.meshes = seen


func _for_part(mi: MeshInstance3D, slot: Dictionary) -> ShaderMaterial:
	var d: Dictionary = slot.dirt
	if not d.looks.has(mi):
		var look := _choose(mi, slot)
		if not slot.has("wipers") or not mi.visible:    # it may yet turn out to be the windscreen, or a film
			return look
		d.looks[mi] = look
	return d.looks[mi]


func _choose(mi: MeshInstance3D, slot: Dictionary) -> ShaderMaterial:
	var d: Dictionary = slot.dirt
	var stem := str(mi.get_meta("mesh_stem", "")).to_lower()
	if _any(INSIDE, stem):
		return null
	var mat := mi.material_override
	if mat != null and bool(mat.get_meta("ror_invisible", false)):
		return null
	if _in_cabin(mi, slot):
		return null
	if main.cabin_items._see_through(mat):
		if _any(LENSES, stem):
			return d.lens
		if not mi in windows(slot).glass and is_window(mi):
			return null
		var which := pane_of(mi, slot)
		return d.glass if which.is_empty() else d[which]
	if not _any(LAMPS, stem) and not slot.get("anim_light_mats", []).any(func(al: Dictionary) -> bool: return al.mat == mat):
		return d.body
	# A reflector behind its glass stays clean.
	for lens: MeshInstance3D in slot.flex_instances:
		if lens != mi and _any(LENSES, str(lens.get_meta("mesh_stem", "")).to_lower()) and main.cabin_items._see_through(lens.material_override) \
				and lens.get_aabb().grow(0.05).encloses(lens.transform.affine_inverse() * mi.transform * mi.get_aabb()):
			return null
	return d.lamp


## Parts that are no flexbodies carry no v_shut: is one of them in the cabin as a whole?
func _in_cabin(mi: MeshInstance3D, slot: Dictionary) -> bool:
	if mi in slot.flex_instances:
		return false
	var box := mi.get_aabb()
	var points := PackedVector3Array()
	var normals := PackedVector3Array()
	for k in 8:
		var p := box.get_endpoint(k)
		for axis in 3:
			var n := Vector3.ZERO
			n[axis] = signf(p[axis] - box.get_center()[axis])
			points.append(mi.global_transform * p)
			normals.append(mi.global_basis * n)
	var reach: PackedFloat32Array = main.sim_node.get_reach_for(main.vehicle_slots.find(slot), points, normals)
	var open := 0
	for r in reach:
		open += int(r > 0.2)
	return not reach.is_empty() and open * 10 < reach.size()


## Works out which places of the car are open to the outside; again when other parts are fitted.
func survey(actor_idx: int, slot: Dictionary) -> void:
	var absent := PackedInt32Array()
	for i in slot.flex_instances.size():
		var mi: MeshInstance3D = slot.flex_instances[i]
		if bool(mi.get_meta("configurator_hidden", false)) or mi.material_override != null and bool(mi.material_override.get_meta("ror_invisible", false)):
			absent.append(i)
	main.sim_node.build_shell_for(actor_idx, absent)


static func tell_cabin(mats: Array, cabin: Dictionary) -> void:
	if cabin.is_empty():
		return
	for m: ShaderMaterial in mats:
		m.set_shader_parameter("to_car", cabin.to_car)
		m.set_shader_parameter("has_dash", cabin.pane.w < 900.0)
		m.set_shader_parameter("screen_plane", cabin.pane)
		m.set_shader_parameter("cabin_lo", cabin.lo)
		m.set_shader_parameter("cabin_hi", cabin.hi)


## A window, not a lamp and not the glass of an instrument.
func is_window(mi: MeshInstance3D) -> bool:
	var stem := str(mi.get_meta("mesh_stem", "")).to_lower()
	var mat := mi.material_override
	return int(mi.get_meta("wheel_idx", -1)) < 0 and not _any(INSIDE, stem) and not _any(LENSES, stem) and mat != null \
			and not bool(mat.get_meta("ror_invisible", false)) and main.cabin_items._see_through(mat)


## The windscreen ("pane") and the rear window with a wiper ("rear") have a picture of their own of what lies on them (core/Windscreen.h).
func pane_of(mi: MeshInstance3D, slot: Dictionary) -> String:
	var info: Dictionary = slot.get("wipers", {}).get("info", {})
	var part := slot.flex_instances.find(mi) as int
	if part < 0:
		return ""
	return "pane" if part == int(info.get("part", -1)) else ("rear" if part == int(info.get("rear", {}).get("part", -1)) else "")


## The windows of a vehicle: "glass", and "film" -> the glass it is on: tint and sun strips. Snow, mud and drops lie on the glass, where
## the wipers take them off, so a film carries none of its own: nothing could wipe it.
func windows(slot: Dictionary) -> Dictionary:
	var w: Dictionary = slot.get("windows", {})
	if w.is_empty() or not w.all.all(func(mi: Variant) -> bool: return is_instance_valid(mi)):
		var all: Array = slot.get("flex_instances", []).filter(is_window)
		w = {"all": all, "glass": [], "film": {}, "unfitted": all.duplicate()}
		slot.windows = w
	# A part that is not fitted stays where it was when the car was built: only one that is shown can be told by its place.
	var fitted: Array = w.unfitted.filter(func(mi: MeshInstance3D) -> bool: return mi.visible)
	for mi: MeshInstance3D in fitted:
		w.unfitted.erase(mi)
		var on := _glass_under(mi, w.all)
		if on == null:
			w.glass.append(mi)
		else:
			w.film[mi] = on
	return w


static func _glass_under(mi: MeshInstance3D, all: Array) -> MeshInstance3D:
	if not mi.material_override is BaseMaterial3D:
		return null
	for glass: MeshInstance3D in all:
		if glass != mi and glass.visible and glass.material_override is ShaderMaterial:
			var pane := glass.get_aabb()
			var box := glass.transform.affine_inverse() * mi.transform * mi.get_aabb()
			if pane.grow(0.05).encloses(box) and box.get_longest_axis_size() > 0.5 * pane.get_longest_axis_size():
				return glass
	return null


## What lies on a window is on its outside. From outside it comes over the glass and the film, from the seats both are before it.
## Once per frame, after the windows got what lies on them; a new film or material may wait a few frames, another view may not.
func order_windows(slot: Dictionary) -> void:
	var over: bool = not slot.get("seen_from_seat", false) and (slot.has("dirt") or slot.get("glass", {}).get("on", false))
	var was: bool = slot.get("windows_first", false)
	slot.windows_wait = 0 if over != was else int(slot.get("windows_wait", 0)) - 1
	if not over and not was or slot.windows_wait > 0:
		return
	slot.windows_first = over
	slot.windows_wait = 6
	var w := windows(slot)
	var at := PRIORITY - 1 if over else 0
	for mi: MeshInstance3D in w.all:
		if mi.material_override.render_priority != at:
			mi.material_override.render_priority = at
	if w.film.is_empty():
		return
	# The far windows are seen through the cabin: there the film of this side is before the snow, though it was drawn first.
	var films := {}
	if over:
		for mi: MeshInstance3D in w.film:
			var glass: MeshInstance3D = w.film[mi]
			if mi.visible and mi.get_aabb().get_longest_axis_size() > 0.9 * glass.get_aabb().get_longest_axis_size():
				var c := _film_color(mi.material_override)
				films[glass] = films[glass].blend(c) if films.has(glass) else c
	var veil := Color(0, 0, 0, 0)
	var beside := veil
	for glass: MeshInstance3D in films:
		if films[glass].a > veil.a:
			veil = films[glass]
		if films[glass].a > beside.a and pane_of(glass, slot).is_empty():
			beside = films[glass]
	var d: Dictionary = slot.get("dirt", {})
	for k: String in ["glass", "pane", "rear"]:
		if d.has(k):
			d[k].set_shader_parameter("cabin_film", _linear(veil))
	var g: Dictionary = slot.get("glass", {})
	for k: String in ["other", "pane", "rear_pane"]:
		if g.get(k) != null:
			g[k].set_shader_parameter("cabin_film", _linear(veil))
			if k == "other":
				g[k].set_shader_parameter("pane_film", _linear(beside))
	for glass: MeshInstance3D in w.glass:
		var which := pane_of(glass, slot)
		var m: Variant = g.get({"pane": "pane", "rear": "rear_pane"}.get(which, ""))
		if m != null:
			m.set_shader_parameter("pane_film", _linear(films.get(glass, Color(0, 0, 0, 0))))


static func _linear(c: Color) -> Vector4:
	var l := c.srgb_to_linear()
	return Vector4(l.r, l.g, l.b, c.a)


## Mean colour of a film and how much it hides.
static func _film_color(mat: BaseMaterial3D) -> Color:
	if mat.has_meta("film_color"):
		return mat.get_meta("film_color")
	var c := mat.albedo_color
	var img: Image = mat.albedo_texture.get_image() if mat.albedo_texture != null else null
	if img != null and not img.is_empty():
		img = img.duplicate()
		if not img.is_compressed() or img.decompress() == OK:
			img.resize(1, 1, Image.INTERPOLATE_TRILINEAR)
			c *= img.get_pixel(0, 0)
	mat.set_meta("film_color", c)
	return c


static func _any(words: Array, stem: String) -> bool:
	return words.any(func(word: String) -> bool: return word in stem)


func _lay(mi: MeshInstance3D, mat: ShaderMaterial, seen: Array) -> void:
	if not is_instance_valid(mi) or mat == null:
		return
	if mi.material_overlay != mat:
		mi.material_overlay = mat
	seen.append(mi)


func _place(slot: Dictionary, pose: Transform3D) -> void:
	var d: Dictionary = slot.get("dirt", {})
	if d.is_empty():
		return
	var scale := Vector3(1.0 / Vector3(pose.basis.x.x, pose.basis.y.x, pose.basis.z.x).length(), 1.0 / Vector3(pose.basis.x.y, pose.basis.y.y, pose.basis.z.y).length(), 1.0 / Vector3(pose.basis.x.z, pose.basis.y.z, pose.basis.z.z).length())
	for m: ShaderMaterial in [d.body, d.glass, d.pane, d.rear, d.lens, d.lamp]:
		m.set_shader_parameter("to_box", pose)
		m.set_shader_parameter("box_size", scale)
	var rims: Array = slot.get("rim_instances", [])
	for w in mini(rims.size(), d.wheels.size()):
		if is_instance_valid(rims[w]):
			d.wheels[w].set_shader_parameter("to_box", rims[w].global_transform.affine_inverse())


func _material(defines: String) -> ShaderMaterial:
	if _textures.is_empty():
		_textures = {"mud_albedo": load("res://assets/effects/mud_albedo.jpg"), "mud_detail": load("res://assets/effects/mud_detail.jpg")}
	if not _shaders.has(defines):
		var sh := Shader.new()
		sh.code = ("" if defines.is_empty() else "#define " + defines + "\n") + code
		_shaders[defines] = sh
	var m := ShaderMaterial.new()
	m.shader = _shaders[defines]
	m.render_priority = PRIORITY
	for k: String in _textures:
		m.set_shader_parameter(k, _textures[k])
	return m
