class_name MudField
extends RefCounted
## The mud of a map: a soft layer on a hard bottom that wheels sink into and leave ruts in. The physics lives in C++
## (Collisions::mudContact, Actor::CalcMudWheels); this draws its surface and keeps up with the ruts, live and in the replay.
##
## terrain.json, one of
##   "mud": {"map": "mud.raw", "size": [w, h], "origin": [x, z], "cell": 1.0, "max_depth": 0.6}   one byte per point
##        and, if water stands in its hollows, "water": 23.9 (height); "tint": [r, g, b] for earth of another colour
##   "mud": [{"x": 100, "z": 200, "rx": 20, "rz": 12, "level": 5.0, "max_depth": 0.5}, ...]        hollows filled to a level

const CHUNK := 16.0                       # m
const STEPS := [0.25, 0.5, 1.0, 4.0]      # m between vertices, near to far
const REACH := [22.0, 48.0, 140.0]        # m, up to which each of them is used; the last one goes on for ever
const SKIRT := -0.4

const SHADER := """
uniform sampler2D ground_tex : filter_nearest, repeat_disable;   // height of the hard ground, depth of untouched mud
uniform sampler2D left_tex : filter_linear, repeat_disable;      // how much of that depth is left
uniform sampler2D mud_albedo : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D mud_detail : filter_linear_mipmap, repeat_enable;   // normal x, y, height
uniform vec3 tint = vec3(0.80, 0.65, 0.52);
uniform vec4 area;                                               // origin x, z, points in x, z
varying vec3 v_wp;
varying vec3 v_n;
varying float v_fresh;
#ifdef STANDING_WATER
uniform float water_level;
varying float v_under;                                           // m of water above the mud
#endif

vec2 ground_at(ivec2 c) {
	return texelFetch(ground_tex, clamp(c, ivec2(0), ivec2(area.zw) - 1), 0).rg;
}
float left_at(ivec2 c) {
	return texelFetch(left_tex, clamp(c, ivec2(0), ivec2(area.zw) - 1), 0).r;
}

void vertex() {
	vec3 wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	ivec2 c = ivec2(round((wp.xz - area.xy) * 4.0));
	vec2 g = ground_at(c);
	float left = left_at(c);
	// What a wheel pushed out of its rut lies beside it.
	float around = 0.25 * (left_at(c + ivec2(2, 0)) + left_at(c - ivec2(2, 0)) + left_at(c + ivec2(0, 2)) + left_at(c - ivec2(0, 2)));
	float berm = min(clamp(left - around, 0.0, 1.0) * g.g * 0.35, 0.07);
	float y = g.r + g.g * left + berm - 0.15 * (1.0 - smoothstep(0.0, 0.04, g.g));
#ifdef STANDING_WATER
	v_under = water_level - y;
	y = max(y, water_level);
#endif
	VERTEX.y += y;
	vec2 xl = ground_at(c - ivec2(4, 0)), xr = ground_at(c + ivec2(4, 0)), zl = ground_at(c - ivec2(0, 4)), zr = ground_at(c + ivec2(0, 4));
	v_n = vec3((xl.r + xl.g - xr.r - xr.g) * 0.5, 1.0, (zl.r + zl.g - zr.r - zr.g) * 0.5);
	v_wp = vec3(wp.x, VERTEX.y, wp.z);
	v_fresh = g.g;
}

void fragment() {
	vec3 near = texture(mud_detail, v_wp.xz * 0.34).rgb;
	if (v_fresh < 0.015 + 0.06 * near.b) {
		discard;
	}
	vec3 far = texture(mud_detail, v_wp.zx * vec2(0.083, -0.083) + 0.37).rgb;
	vec2 px = 1.0 / area.zw;
	vec2 uv = ((v_wp.xz - area.xy) * 4.0 + 0.5) * px;
	float left = texture(left_tex, uv).r;
	vec2 slope = vec2(texture(left_tex, uv - vec2(px.x, 0.0)).r - texture(left_tex, uv + vec2(px.x, 0.0)).r,
		texture(left_tex, uv - vec2(0.0, px.y)).r - texture(left_tex, uv + vec2(0.0, px.y)).r) * v_fresh * 2.0;
	float rut = 1.0 - left;
	// Water stands in the ruts and in the lowest places.
	float pool = textureLod(mud_detail, v_wp.xz * 0.041 + 0.13, 5.0).b;
	float water = smoothstep(0.0, 0.10, 0.36 - pool + 0.34 * smoothstep(0.35, 0.8, rut) - 0.16 * near.b) * (1.0 - smoothstep(0.35, 0.9, length(slope)));
	float bumps = 1.0 - water;
	vec2 bump = ((near.xy - 0.5) * 1.5 + (far.xy - 0.5) * 1.1) * bumps;
	vec3 wn = normalize(vec3(v_n.x + slope.x * bumps + bump.x, 1.0, v_n.z + slope.y * bumps - bump.y));
	NORMAL = normalize((VIEW_MATRIX * vec4(wn, 0.0)).xyz);
	vec3 mud = mix(texture(mud_albedo, v_wp.xz * 0.34).rgb, texture(mud_albedo, v_wp.zx * vec2(0.083, -0.083) + 0.37).rgb, 0.4);
	mud *= tint;
	mud *= mix(1.0, 0.68, smoothstep(0.03, 0.30, rut));       // stirred up it is wetter
	ALBEDO = mix(mud, vec3(0.050, 0.037, 0.024), water * 0.85);
	ROUGHNESS = mix(mix(0.78, 0.55, smoothstep(0.03, 0.30, rut)) + 0.15 * near.b, 0.05, water);
	SPECULAR = mix(0.22, 0.42, water);
	AO = mix(1.0, 0.55 + 0.45 * near.b, bumps);
#ifdef STANDING_WATER
	AO = mix(1.0, AO, 0.35);
	float deep = v_under + 0.028 * (near.b - 0.5);
	float shore = smoothstep(-0.018, 0.0, deep);
	ALBEDO *= mix(1.0, 0.62, shore);                         // soaked at the edge
	ROUGHNESS = mix(ROUGHNESS, 0.35, shore);
	float stand = smoothstep(0.0, 0.010, deep);
	if (stand > 0.0) {
		float dist = length(CAMERA_POSITION_WORLD - v_wp);
		vec2 drift = vec2(world_clock * 0.021, world_clock * -0.014);
		vec2 ripple = (texture(mud_detail, v_wp.xz * 0.21 + drift).xy + texture(mud_detail, v_wp.zx * 0.47 - drift * 1.7).xy - 1.0) * 0.045 * smoothstep(0.0, 0.08, deep);
		if (weather_ground.w > 0.0 && dist < 16.0) {
			ripple += wet_rings(v_wp.xz, weather_ground.w) * (1.0 - smoothstep(4.0, 16.0, dist)) * 0.16;
		}
		vec3 n = normalize(vec3(ripple.x, 1.0, ripple.y));
		vec3 silt = OUTPUT_IS_SRGB ? vec3(0.345, 0.285, 0.205) : vec3(0.098, 0.066, 0.035);
		ALBEDO = mix(ALBEDO, mix(ALBEDO * 0.8, silt, 1.0 - exp(-13.0 * max(deep, 0.0))), stand);
		ROUGHNESS = mix(ROUGHNESS, 0.05, stand);
		SPECULAR = mix(SPECULAR, 0.5, stand);
		AO = mix(AO, 1.0, stand);
		NORMAL = normalize(mix(NORMAL, (VIEW_MATRIX * vec4(n, 0.0)).xyz, stand));
		EMISSION = wet_sky(n, (CAMERA_POSITION_WORLD - v_wp) / max(dist, 0.01), 0.05) * stand;
	}
#endif
}
"""
const NO_WATER := -1e9

var main: Node
var cfg: Variant = null                   # as terrain.json has it
var dir := ""
var _info := PackedFloat32Array()         # origin x, z, size x, z, deepest
var _nx := 0
var _nz := 0
var _root: Node3D = null
var _mat: ShaderMaterial = null
var water := NO_WATER                     # height of the water in the hollows
var _left: ImageTexture = null
var _chunks: Array[MeshInstance3D] = []
var _meshes: Array[ArrayMesh] = []
var _rev := -1
var _t := 0.0
var _look_in := 0.0                       # s until the next look at a car that may be stuck
var _stuck := 0.0                         # s it has been
var _quiet_for := 0.0


func _init(m: Node) -> void:
	main = m


## Called while a map loads, after its ground: `source` is the "mud" entry of terrain.json, null for a map without any.
func load_map(source: Variant, map_dir: String) -> void:
	cfg = source
	dir = map_dir
	var sim = main.sim_node
	_drop()
	water = float(source.get("water", NO_WATER)) if source is Dictionary else NO_WATER
	if not sim.has_method("set_mud"):
		return
	var zones := PackedFloat32Array()
	if source is Dictionary and source.has("map"):
		var bytes := FileAccess.get_file_as_bytes(dir.path_join(str(source["map"])))
		var size: Array = source.get("size", [0, 0])
		var origin: Array = source.get("origin", [0, 0])
		if size.size() == 2 and origin.size() == 2 and bytes.size() == int(size[0]) * int(size[1]):
			sim.set_mud_map(float(origin[0]), float(origin[1]), float(source.get("cell", 1.0)), int(size[0]), int(size[1]), bytes, float(source.get("max_depth", 0.5)), water)
			_build()
			return
		push_warning("mud: %s does not have the size terrain.json gives" % source["map"])
	elif source is Array:
		for q in source:
			if q is Dictionary:
				var rx := float(q.get("rx", 10.0))
				zones.append_array([float(q.get("x", 0.0)), float(q.get("z", 0.0)), rx, float(q.get("rz", rx)), float(q.get("level", 0.0)), float(q.get("max_depth", 0.4))])
	sim.set_mud(zones)
	_build()


func active() -> bool:
	return _root != null


func _drop() -> void:
	if _root != null and is_instance_valid(_root):
		_root.queue_free()
	_root = null
	_chunks.clear()
	if main.tire_effects != null:
		main.tire_effects.mud_near = false
		main.tire_effects.pool = Callable()
	_info = PackedFloat32Array()
	_left = null
	_rev = -1


func _build() -> void:
	var sim = main.sim_node
	_info = sim.get_mud_info()
	if _info.size() < 5:
		return
	_nx = mini(int(_info[2] * 4.0) + 1, 4096)
	_nz = mini(int(_info[3] * 4.0) + 1, 4096)
	var ground: Image = sim.get_mud_ground(_info[0], _info[1], _nx, _nz)
	var left: Image = sim.get_mud_left(_info[0], _info[1], _nx, _nz)
	if ground == null or left == null:
		return
	_left = ImageTexture.create_from_image(left)
	if _mat == null:
		_mat = ShaderMaterial.new()
		_mat.set_shader_parameter("mud_albedo", load("res://assets/effects/mud_albedo.jpg"))
		_mat.set_shader_parameter("mud_detail", load("res://assets/effects/mud_detail.jpg"))
		for k in STEPS.size():
			_meshes.append(_chunk_mesh(STEPS[k]))
	_mat.shader = _shader(water > NO_WATER)
	var tint: Array = cfg.get("tint", []) if cfg is Dictionary else []
	_mat.set_shader_parameter("tint", Vector3(tint[0], tint[1], tint[2]) if tint.size() == 3 else Vector3(0.80, 0.65, 0.52))
	if water > NO_WATER:
		_mat.set_shader_parameter("water_level", water)
		_mat.set_shader_parameter("snow_noise", main._winter._noise_texture())
	_mat.set_shader_parameter("ground_tex", ImageTexture.create_from_image(ground))
	_mat.set_shader_parameter("left_tex", _left)
	_mat.set_shader_parameter("area", Vector4(_info[0], _info[1], _nx, _nz))
	_root = Node3D.new()
	_root.name = "MudSurface"
	main.add_child(_root)
	# Only where there is some, with the heights the surface really has: a chunk behind a hill is not drawn.
	var step := int(CHUNK * 4.0)
	for j in range(0, _nz - 1, step):
		for i in range(0, _nx - 1, step):
			var lo := INF
			var hi := -INF
			for b in range(j, mini(j + step + 1, _nz), 4):
				for a in range(i, mini(i + step + 1, _nx), 4):
					var c := ground.get_pixel(a, b)
					if c.g > 0.01:
						lo = minf(lo, c.r)
						hi = maxf(hi, c.r + c.g)
			if lo > hi:
				continue
			var m := MeshInstance3D.new()
			m.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			m.material_override = _mat
			m.custom_aabb = AABB(Vector3(0.0, lo - 1.0, 0.0), Vector3(CHUNK, hi - lo + 1.5, CHUNK))
			m.position = Vector3(_info[0] + i * 0.25, 0.0, _info[1] + j * 0.25)
			m.mesh = _meshes[STEPS.size() - 1]
			_root.add_child(m)
			_chunks.append(m)
	_rev = sim.get_mud_revision()
	_show_season()


func _shader(standing: bool) -> Shader:
	var sh := Shader.new()
	sh.code = "shader_type spatial;\nrender_mode diffuse_lambert;\n"
	if standing:
		sh.code += "#define STANDING_WATER\nuniform sampler2D snow_noise : filter_linear_mipmap, repeat_enable;\n" + main._winter.WET_GLSL
	sh.code += SHADER
	return sh


## How deep the water is that a wheel at `at` stands in, m; 0 = none.
func water_over(at: Vector3) -> float:
	if water <= NO_WATER or _root == null or bool(main.winter_mode) or at.x < _info[0] or at.z < _info[1] or at.x > _info[0] + _info[2] or at.z > _info[1] + _info[3]:
		return 0.0
	var deep := water - at.y
	return deep if deep > 0.0 and deep < 0.7 else 0.0


## A CHUNK x CHUNK sheet with a skirt that hides the gaps to neighbours of another step.
func _chunk_mesh(step: float) -> ArrayMesh:
	var n := int(CHUNK / step) + 1
	var verts := PackedVector3Array()
	var idx := PackedInt32Array()
	for j in n:
		for i in n:
			verts.append(Vector3(i * step, 0.0, j * step))
	for j in n - 1:
		for i in n - 1:
			var a := j * n + i
			idx.append_array([a, a + 1, a + n, a + 1, a + n + 1, a + n])
	for side in 4:
		var first := verts.size()
		for k in n:
			var e: int = [k, (n - 1) * n + (n - 1 - k), (n - 1 - k) * n, k * n + n - 1][side]
			verts.append(verts[e])
			verts.append(verts[e] + Vector3(0.0, SKIRT, 0.0))
		for k in n - 1:
			var a := first + k * 2
			idx.append_array([a, a + 1, a + 2, a + 2, a + 1, a + 3])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return m


## In winter it is frozen under the snow.
func _show_season() -> void:
	if _root != null:
		_root.visible = not bool(main.winter_mode)
	if main.tire_effects != null:
		main.tire_effects.mud_near = _root != null and _root.visible
		main.tire_effects.pool = water_over if main.tire_effects.mud_near and water > NO_WATER else Callable()


## Per frame. seconds >= 0: the ruts as they were at that time of the replay.
func update(delta: float, seconds := -1.0) -> void:
	if _root == null or not is_instance_valid(_root):
		return
	_show_season()
	if not _root.visible or main.camera == null:
		return
	if seconds < 0.0:
		_watch(delta)
	var eye: Vector3 = main.camera.global_position
	var near := 0.6 if OS.has_feature("mobile") or int(main.gfx_preset) <= 1 else 1.0
	for m in _chunks:
		var d := Vector2(maxf(absf(eye.x - m.position.x - CHUNK * 0.5) - CHUNK * 0.5, 0.0), maxf(absf(eye.z - m.position.z - CHUNK * 0.5) - CHUNK * 0.5, 0.0)).length()
		var k := 0
		while k < REACH.size() and d > REACH[k] * near:
			k += 1
		if m.mesh != _meshes[k]:
			m.mesh = _meshes[k]
	_t += delta
	if _t < 0.05 * maxf(1.0, _nx * _nz / 600000.0):
		return
	var rev: int = main.sim_node.get_mud_revision() if seconds < 0.0 else -2 - floori(seconds * 20.0)
	if rev == _rev:
		return
	_t = 0.0
	var img: Image = main.sim_node.get_mud_left(_info[0], _info[1], _nx, _nz, seconds)
	if img != null:
		_left.update(img)
		_rev = rev


## Tells whoever is stuck on full throttle what this vehicle can still do about it.
func _watch(delta: float) -> void:
	_quiet_for -= delta
	_look_in -= delta
	if _look_in > 0.0 or _quiet_for > 0.0:
		return
	_look_in = 0.5
	var sim = main.sim_node
	var idx: int = sim.get_active_vehicle_index()
	if main.app_state != Main.AppState.PLAYING or main.is_walking or idx < 0 or sim.get_speed_kmh() > 3.0 \
			or float(sim.get_telemetry_dict().throttle) < 0.5 or not _in_mud(sim.get_wheel_mud_for(idx)):
		_stuck = 0.0
		return
	_stuck += 0.5
	if _stuck >= 2.5:
		_stuck = 0.0
		_quiet_for = 40.0
		main._show_hud_toast(advice(sim.get_drivetrain_state()), 6.0)


static func _in_mud(wheels: PackedFloat32Array) -> bool:
	for i in range(0, wheels.size(), 8):
		if wheels[i] > 0.05:
			return true
	return false


static func advice(drive: Dictionary) -> String:
	var tips := PackedStringArray()
	if drive.get("switch_drive", false) and not drive.get("four_wd", true):
		tips.append(Loc.t("switch 4WD on", "включите полный привод"))
	var open := func(key: String) -> bool: return Array(drive.get(key, [])).any(func(mode: String) -> bool: return mode != "Locked")
	if (drive.get("switch_wheels", false) and open.call("wheel_modes")) or (drive.get("switch_axles", false) and open.call("axle_modes")):
		tips.append(Loc.t("lock the differentials", "заблокируйте дифференциалы"))
	if drive.get("has_low_range", false) and is_equal_approx(float(drive.get("ratio", 1.0)), 1.0):
		tips.append(Loc.t("take the low range", "включите пониженную"))
	if drive.get("tc", false) and drive.get("switch_tc", false):
		tips.append(Loc.t("switch TC off", "отключите TC"))
	if tips.is_empty():
		return Loc.t("Stuck? Rock it: reverse, then forward again", "Застряли? Раскачивайте: назад и снова вперёд")
	return Loc.t("Stuck? Drivetrain menu: ", "Застряли? Меню «Привод»: ") + ", ".join(tips)


func restore_live() -> void:
	_rev = -1
	_t = 1.0
	update(0.0)
