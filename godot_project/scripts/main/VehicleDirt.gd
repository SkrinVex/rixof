class_name VehicleDirt
extends RefCounted
## Mud and snow on vehicles. How much sits where comes from C++ (core/BodyDirt.h): a coarse box of amounts around each dirty
## vehicle. This lays a second material over its meshes that turns the amounts into clumps, splashes and a film of dirt.
## A clean vehicle has no such material and costs nothing.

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
#ifdef GLASS
#ifndef LAMP
#define WINDOW
uniform mat4 to_car;            // world -> along, up, to the side
varying vec3 v_c;
%s
#endif
#endif
#ifdef PANE
uniform bool split = false;     // the windscreen has its own picture of the mud on it, see GlassRain.gd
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
#endif
#ifdef WINDOW
	v_c = (to_car * vec4(wp, 1.0)).xyz;
#endif
	// Towards the eye by a hair: the same place on the screen, but safely on top of the panel.
	vec3 eye = CAMERA_POSITION_WORLD - wp;
	float far = length(eye);
	VERTEX = (inverse(MODEL_MATRIX) * vec4(wp + eye / max(far, 0.01) * min(0.0015 + 0.00025 * far, 0.3 * far), 1.0)).xyz;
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
	d *= smoothstep(-0.55, -0.25, dot(n, from_mid));
	#endif
#endif
#ifndef GLASS
	if (outside < -0.02) {
		discard;
	}
#endif
	if (max(d.r, d.g) < 0.01) {
		discard;
	}
	vec3 w = abs(n);
#ifdef RICH
	w = pow(w, vec3(4.0));
	w /= w.x + w.y + w.z;
#else
	w = w.y >= max(w.x, w.z) ? vec3(0.0, 1.0, 0.0) : (w.x > w.z ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 0.0, 1.0));
#endif
	vec3 broad = look(mud_detail, p * vec3(1.0, 0.7, 1.0), w, 0.55).rgb;
	vec3 fine = look(mud_detail, p, w, 2.1).rgb;
	float rank = clamp((broad.b * 0.55 + fine.b * 0.45 - 0.22) * 1.9, 0.0, 1.0);

	float mud_on = smoothstep(rank - 0.10, rank + 0.10, d.r * 1.22 - 0.10);
	// Single drops ahead of the clumps.
	vec2 q = w.y > 0.5 ? p.xz : (w.x > 0.5 ? p.zy : p.xy);
	vec2 some = d * (1.0 - 0.6 * d);
	vec2 spots = vec2(drops(q * 9.0, some.r + 0.02), drops(q * 9.0 + 41.0, some.g));
#ifdef RICH
	spots = max(spots, vec2(drops(q * 21.0 + 17.0, some.r * 1.5), drops(q * 21.0 + 73.0, some.g)));
#endif
	mud_on = max(mud_on, spots.r * smoothstep(0.02, 0.10, d.r));
	float film = 0.62 * smoothstep(0.0, 0.7, d.r) * (0.75 + 0.5 * fine.b);
	float up = clamp(wn.y, 0.0, 1.0);
	float snow_on = smoothstep(rank - 0.14, rank + 0.14, d.g * (1.15 + 0.35 * up) - 0.12);
	snow_on = max(snow_on, spots.g);
	float frost = 0.40 * smoothstep(0.0, 0.8, d.g);

	vec3 mud = look(mud_albedo, p, w, 0.7).rgb * vec3(0.92, 0.75, 0.60);
	mud = mix(mud * 1.45, mud * (0.55 + 0.75 * fine.b), mud_on);           // a thin film dries light
	float mud_a = max(film, mud_on * 0.98);
	float snow_a = max(frost, snow_on * 0.98);
	float a = 1.0 - (1.0 - mud_a) * (1.0 - snow_a);
	ALBEDO = mix(mud, vec3(0.80, 0.84, 0.90) * (0.86 + 0.2 * fine.b), snow_a / max(a, 0.001));
#ifdef LAMP
	a *= 0.74;                      // some of the light always finds its way out
#endif
	ALPHA = a;
	float thick = max(mud_on, snow_on);
	vec2 b = ((fine.xy - 0.5) * 1.1 + (broad.xy - 0.5) * 0.8) * thick;
	// The bump lies in the plane of the panel.
	vec3 t = normalize(abs(wn.y) < 0.9 ? cross(vec3(0.0, 1.0, 0.0), wn) : cross(vec3(1.0, 0.0, 0.0), wn));
	vec3 bent = normalize(wn * (outside < 0.0 ? -1.0 : 1.0) + t * b.x + cross(wn, t) * b.y);
	NORMAL = normalize((VIEW_MATRIX * vec4(bent, 0.0)).xyz);
	ROUGHNESS = mix(0.92, 0.62 + 0.3 * fine.b, mud_on * (1.0 - snow_on));
	SPECULAR = 0.25;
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
	if not _warm and (main.winter_mode or main._mud.active()):
		_warm_up()
	var sim = main.sim_node
	var slots: Array = main.vehicle_slots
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
		tell_cabin([slot.dirt.glass, slot.dirt.pane] if slot.has("dirt") else [], sim.get_cabin_for(i))


## Where a vehicle can get dirty the shaders are compiled at the start and not at the first splash: specks before the
## camera for a few frames, invisible since there is no dirt on them.
func _warm_up() -> void:
	_warm = true
	var specks := Node3D.new()
	specks.position.z = -0.5
	var quad := QuadMesh.new()
	quad.size = Vector2(0.0003, 0.0003)
	for defines: String in _variants().values():
		var speck := MeshInstance3D.new()
		speck.mesh = quad
		speck.material_override = _material(defines)
		if defines.begins_with("WHEEL"):
			speck.material_override.set_shader_parameter("amount", Vector2.ZERO)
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
	var cells: PackedByteArray = picture.cells
	var layers: Array[Image] = []
	var layer := size.x * size.y * 2
	for z in size.z:
		layers.append(Image.create_from_data(size.x, size.y, false, Image.FORMAT_RG8, cells.slice(z * layer, (z + 1) * layer)))
	var d: Dictionary = slot.get_or_add("dirt", {"meshes": [], "size": Vector3i.ZERO, "wheels": []})
	d.id = int(picture.id)
	if d.size != size:
		d.size = size
		d.tex = ImageTexture3D.new()
		d.tex.create(Image.FORMAT_RG8, size.x, size.y, size.z, false, layers)
	else:
		d.tex.update(layers)
	var rich := _rich()
	var variants := _variants()
	if d.get("rich") != rich or not d.has("body"):
		d.rich = rich
		d.body = _material(variants.body)
		d.glass = _material(variants.glass)
		d.pane = _material(variants.pane)
		d.lens = _material(variants.lens)
		d.lens.render_priority = 1                      # lenses are nearly opaque: over them, not under
		d.lamp = _material(variants.lamp)
		d.looks = {}                                    # which of them a mesh gets
		d.wheels = []
	for m: ShaderMaterial in [d.body, d.glass, d.pane, d.lens, d.lamp]:
		m.set_shader_parameter("dirt_tex", d.tex)
	var wheels: PackedByteArray = picture.wheels
	while d.wheels.size() < wheels.size() / 2:
		d.wheels.append(_material(variants.wheel))
	for w in d.wheels.size():
		d.wheels[w].set_shader_parameter("amount", Vector2(wheels[2 * w], wheels[2 * w + 1]) / 255.0)
	_cover(slot, d)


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
		d.looks[mi] = _choose(mi, slot)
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
		var part := int(slot.get("wipers", {}).get("info", {}).get("part", -1))
		return d.pane if part >= 0 and part < slot.flex_instances.size() and slot.flex_instances[part] == mi else d.glass
	if not _any(LAMPS, stem) and not slot.get("anim_light_mats", []).any(func(al: Dictionary) -> bool: return al.mat == mat):
		return d.body
	# A reflector behind its glass stays clean.
	for lens: MeshInstance3D in slot.flex_instances:
		if lens != mi and _any(LENSES, str(lens.get_meta("mesh_stem", "")).to_lower()) and main.cabin_items._see_through(lens.material_override) \
				and lens.get_aabb().grow(0.05).encloses(lens.transform.affine_inverse() * mi.transform * mi.get_aabb()):
			return null
	return d.lamp


## Small things whose name does not tell that they are inside.
func _in_cabin(mi: MeshInstance3D, slot: Dictionary) -> bool:
	var box := mi.get_aabb()
	var cabin: Dictionary = main.sim_node.get_cabin_for(main.vehicle_slots.find(slot)) if box.size.length() < 0.7 else {}
	if cabin.is_empty():
		return false
	var at: Transform3D = cabin.to_car * mi.global_transform
	for k in 8:
		var q := at * box.get_endpoint(k)
		if q.dot(Vector3(cabin.pane.x, cabin.pane.y, cabin.pane.z)) > cabin.pane.w - 0.02 or q.y < cabin.lo.y + 0.5 or q.x < cabin.lo.x \
				or absf(q.z - 0.5 * (cabin.lo.z + cabin.hi.z)) > 0.5 * (cabin.hi.z - cabin.lo.z) - 0.15:
			return false
	return true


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
	for m: ShaderMaterial in [d.body, d.glass, d.pane, d.lens, d.lamp]:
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
