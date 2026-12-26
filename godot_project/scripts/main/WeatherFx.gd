extends RefCounted
## Rain and snow in the air and the splashes on the ground. Every drop is a quad of one mesh; the shader wraps them all around
## the camera, moves them by how far the rain has fallen so far (`moved`, so they stand in a pause and go back in the replay),
## slants them by the speed of the camera, and hides those under a roof (RoRSimulationNode.update_cover) or inside the cabin.

const HALF_RAIN := Vector3(13.0, 9.0, 13.0)
const HALF_SNOW := Vector3(13.0, 8.0, 13.0)
const SPLASH_REACH := 12.0
const RAIN_SPEED := 8.5         # m/s
const SNOW_SPEED := 1.25
const COVER_BUDGET := 160       # cells per frame

var main: Node
var weather: Weather
var moved := Vector3.ZERO       # x, z: with the wind; y: down
var age := 0.0                  # clock of the splashes
var root: Node3D
var _rain: MeshInstance3D
var _snow: MeshInstance3D
var _splash: MeshInstance3D
var _cover: ImageTexture
var _cam := Vector3.INF
var _cam_speed := Vector3.ZERO
var _size := 0
var inside := false             # the camera sits in the cabin


func _init(m: Node, w: Weather) -> void:
	main = m
	weather = w


const COMMON := """
#include "res://assets/effects/viewed_cabin.gdshaderinc"
uniform sampler2D cover_map : filter_nearest, repeat_enable;
uniform vec3 moved;
uniform vec3 speed;                     // of the drops, m/s
uniform vec3 camera_speed;
uniform float amount = 0.0;
uniform vec3 tint = vec3(0.7);
uniform int lamps = 0;
uniform vec4 lamp_pos[4];               // w: reach
uniform vec4 lamp_dir[4];               // w: cosine of the cone
uniform vec3 lamp_light[4];

float roof_at(vec2 xz) {
	return texelFetch(cover_map, ivec2(floor(xz / 0.75)) & ivec2(63), 0).r;
}

bool dry(vec3 w) {
	if (w.y < roof_at(w.xz) - 0.02) return true;
	vec3 q = (viewed_cabin * vec4(w, 1.0)).xyz;
	return all(greaterThan(q, viewed_cabin_lo.xyz)) && all(lessThan(q, viewed_cabin_hi.xyz)) && dot(q, viewed_cabin_pane.xyz) < viewed_cabin_pane.w;
}

// Headlights show what falls through them.
vec3 beams(vec3 w) {
	vec3 sum = vec3(0.0);
	for (int i = 0; i < lamps; i++) {
		vec3 d = w - lamp_pos[i].xyz;
		float r = length(d);
		float on = smoothstep(lamp_dir[i].w - 0.10, lamp_dir[i].w + 0.06, dot(d, lamp_dir[i].xyz) / max(r, 0.01));
		sum += lamp_light[i] * on * clamp(1.0 - r / lamp_pos[i].w, 0.0, 1.0) / (1.0 + 0.12 * r * r);
	}
	return sum;
}
"""

const HEAD := """
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;
"""

const RAIN := """
const vec3 HALF = vec3(13.0, 9.0, 13.0);
varying float v_a;
varying vec3 v_col;

void vertex() {
	float quick = 0.82 + 0.36 * UV2.y;
	vec3 cam = INV_VIEW_MATRIX[3].xyz;
	vec3 at = VERTEX * 2.0 * HALF + vec3(moved.x, moved.y * quick, moved.z);
	// The box reaches further up than down: there the ground is.
	const vec3 LOW = vec3(13.0, 5.0, 13.0);
	vec3 rel = mod(at - cam + LOW, 2.0 * HALF) - LOW;
	vec3 w = cam + rel;
	float r = length(rel);
	v_a = 0.0;
	POSITION = vec4(2.0, 2.0, 2.0, 1.0);
	if (UV2.x < amount && !dry(w)) {
		vec3 way = vec3(speed.x, speed.y * quick, speed.z) - camera_speed;
		// What the eye sees of a drop is its path over a few hundredths of a second.
		vec3 streak = way * 0.040;
		float len = length(streak);
		streak *= clamp(len, 0.16, 1.0) / max(len, 0.001);
		vec3 side = normalize(cross(streak, rel));
		float pixel = 2.0 * r / (PROJECTION_MATRIX[1][1] * VIEWPORT_SIZE.y);
		float width = max(0.0022, pixel * 1.0);
		w += -streak * UV.y + side * (UV.x - 0.5) * 2.0 * width;
		vec3 e = abs(rel - HALF + LOW) / HALF;
		v_a = (1.0 - smoothstep(0.75, 1.0, max(e.x, max(e.y, e.z)))) * smoothstep(0.25, 0.9, r) * min(1.0, 0.016 / width) * (0.45 + 0.55 * UV2.y);
		v_col = tint + beams(w) * 0.8;
		POSITION = PROJECTION_MATRIX * (VIEW_MATRIX * vec4(w, 1.0));
	}
}

void fragment() {
	float across = 1.0 - abs(UV.x - 0.5) * 2.0;
	ALBEDO = v_col;
	ALPHA = v_a * min(1.0, across * 1.6) * smoothstep(0.0, 0.25, UV.y) * (1.0 - UV.y * 0.75) * 0.85;
}
"""

const SNOW := """
const vec3 HALF = vec3(13.0, 8.0, 13.0);
const vec3 LOW = vec3(13.0, 5.0, 13.0);
varying float v_a;
varying vec3 v_col;

void vertex() {
	float quick = 0.65 + 0.7 * UV2.y;
	vec3 cam = INV_VIEW_MATRIX[3].xyz;
	vec3 at = VERTEX * 2.0 * HALF + vec3(moved.x, moved.y * quick, moved.z);
	// They do not fall straight.
	float phase = UV2.x * 61.0 + moved.y * (0.55 + UV2.y);
	at.xz += vec2(sin(phase), cos(phase * 0.83 + UV2.y * 9.0)) * 0.28;
	vec3 rel = mod(at - cam + LOW, 2.0 * HALF) - LOW;
	vec3 w = cam + rel;
	float r = length(rel);
	v_a = 0.0;
	POSITION = vec4(2.0, 2.0, 2.0, 1.0);
	if (UV2.x < amount && !dry(w)) {
		vec3 way = (vec3(speed.x, speed.y * quick, speed.z) - camera_speed) * 0.016;
		vec3 right = INV_VIEW_MATRIX[0].xyz;
		vec3 up = INV_VIEW_MATRIX[1].xyz;
		float pixel = 2.0 * r / (PROJECTION_MATRIX[1][1] * VIEWPORT_SIZE.y);
		float size = max(mix(0.012, 0.032, fract(UV2.x * 37.0)), pixel * 1.1);
		vec2 c = (UV - 0.5) * 2.0;
		w += (right * c.x + up * c.y) * size + way * c.y * 0.5;
		vec3 e = abs(rel - HALF + LOW) / HALF;
		v_a = (1.0 - smoothstep(0.75, 1.0, max(e.x, max(e.y, e.z)))) * smoothstep(0.2, 0.8, r);
		v_col = tint + beams(w);
		POSITION = PROJECTION_MATRIX * (VIEW_MATRIX * vec4(w, 1.0));
	}
}

void fragment() {
	float d = length(UV - 0.5) * 2.0;
	ALBEDO = v_col;
	ALPHA = v_a * smoothstep(1.0, 0.35, d) * 0.92;
}
"""

const SPLASH := """
uniform float age = 0.0;
const float REACH = 12.0;
varying float v_a;
varying float v_t;
varying float v_kind;
varying vec3 v_col;

void vertex() {
	// Every one lands somewhere else each time.
	float beat = age * (3.4 + 1.8 * UV2.y) + VERTEX.y * 7.0;
	float turn = floor(beat);
	float t = fract(beat);
	vec2 spot = fract(VERTEX.xz + vec2(turn * 0.7548777, turn * 0.5698403)) * 2.0 * REACH;
	vec3 cam = INV_VIEW_MATRIX[3].xyz;
	vec2 rel = mod(spot - cam.xz + REACH, 2.0 * REACH) - REACH;
	vec3 w = vec3(cam.x + rel.x, 0.0, cam.z + rel.y);
	w.y = roof_at(w.xz);
	float r = distance(w, cam);
	v_a = 0.0;
	v_t = t;
	v_kind = fract(UV2.y * 13.0);
	POSITION = vec4(2.0, 2.0, 2.0, 1.0);
	vec3 q = (viewed_cabin * vec4(w, 1.0)).xyz;
	bool under = q.x > viewed_cabin_lo.x - 1.6 && q.x < viewed_cabin_hi.x + 1.6 && q.z > viewed_cabin_lo.z && q.z < viewed_cabin_hi.z && q.y > -2.0 && q.y < viewed_cabin_hi.y;
	if (UV2.x < amount && w.y > -9000.0 && r < REACH && !under) {
		vec3 right = INV_VIEW_MATRIX[0].xyz;
		float size = mix(0.030, 0.062, UV2.y);
		w += right * (UV.x - 0.5) * 2.0 * size + vec3(0.0, (UV.y - 0.12) * size * 1.5, 0.0);
		v_a = (1.0 - t) * (1.0 - smoothstep(0.55, 1.0, r / REACH));
		v_col = tint + beams(w) * 0.6;
		POSITION = PROJECTION_MATRIX * (VIEW_MATRIX * vec4(w, 1.0));
	}
}

void fragment() {
	// A small crown over a ring that runs outwards
	vec2 p = vec2((UV.x - 0.5) * 2.0, UV.y);
	float high = (0.45 + 0.55 * v_kind) * 3.6 * v_t * (1.0 - v_t) + 0.10;
	float y = p.y - 0.10;
	float wall = abs(abs(p.x) - (0.08 + 0.42 * v_t + 0.30 * max(y, 0.0)));
	float a = smoothstep(0.24, 0.0, wall) * 0.8 * smoothstep(high, high * 0.35, y) * step(0.0, y);
	a = max(a, smoothstep(0.10, 0.0, length(vec2(p.x - 0.15 * (v_kind - 0.5), y - high * 0.95))) * 0.9);
	vec2 e = vec2(p.x, y * 4.2);
	a = max(a, smoothstep(0.14, 0.0, abs(length(e) - (0.10 + 0.80 * v_t))) * 0.55);
	ALBEDO = v_col;
	ALPHA = a * v_a * 0.85;
}
"""


## n quads: VERTEX = where in the box (0..1), UV = corner, UV2 = two random numbers.
func _quads(n: int, seed_value: int) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var at := PackedVector3Array()
	var corner := PackedVector2Array()
	var luck := PackedVector2Array()
	var index := PackedInt32Array()
	for i in n:
		var p := Vector3(rng.randf(), rng.randf(), rng.randf())
		var l := Vector2((i + rng.randf()) / n, rng.randf())
		for c: Vector2 in [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]:
			at.append(p)
			corner.append(c)
			luck.append(l)
		for k: int in [0, 1, 2, 0, 2, 3]:
			index.append(4 * i + k)
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = at
	a[Mesh.ARRAY_TEX_UV] = corner
	a[Mesh.ARRAY_TEX_UV2] = luck
	a[Mesh.ARRAY_INDEX] = index
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
	return m


func _layer(title: String, n: int, code: String) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.name = title
	mi.mesh = _quads(n, hash(title))
	mi.layers = 32       # as the snowfall always was: mirrors and pictures of the map leave it out
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.custom_aabb = AABB(Vector3.ONE * -8000.0, Vector3.ONE * 16000.0)
	var mat := ShaderMaterial.new()
	mat.shader = Shader.new()
	mat.shader.code = HEAD + COMMON + code
	mat.render_priority = 1
	mi.material_override = mat
	mi.visible = false
	root.add_child(mi)
	return mi


## How many quads this machine gets.
func _budget() -> int:
	var n := 3 if main.gfx_preset >= 3 else (2 if main.gfx_preset == 2 or main.gfx_preset == 4 else 1)
	return mini(n, 2) if OS.has_feature("mobile") else n


func refresh() -> void:
	var wanted := _budget()
	if root != null and is_instance_valid(root) and wanted == _size:
		return
	if root != null and is_instance_valid(root):
		root.queue_free()
		root = null
	_size = wanted


## Another map: other roofs.
func forget() -> void:
	_cover = null


func _build() -> void:
	root = Node3D.new()
	root.name = "WeatherFx"
	main.add_child(root)
	_size = _budget()
	_rain = _layer("Rain", 5000 * _size, RAIN)
	_snow = _layer("Snowfall", 4500 * _size, SNOW)
	_splash = _layer("Splashes", 700 * _size, SPLASH)
	_cover = null
	main.sim_node.reset_cover()


## seconds: how much the world moved on; 0 in a pause.
func tick(delta: float, seconds: float) -> void:
	var rain := weather.rain()
	var snow := weather.snow()
	if main.camera == null or (rain <= 0.0 and snow <= 0.0):
		if root != null and is_instance_valid(root):
			for mi: MeshInstance3D in [_rain, _snow, _splash]:
				mi.visible = false
		_cam = Vector3.INF
		return
	if root == null or not is_instance_valid(root):
		_build()
	# Down here it blows only half as hard as up there.
	var wind := weather.wind() * 0.55
	if seconds > 0.0:
		var span := HALF_RAIN * 2.0
		# Rain and snow share the way the wind has blown; both boxes repeat it.
		moved.x = fposmod(moved.x + wind.x * seconds, span.x * HALF_SNOW.x)
		moved.z = fposmod(moved.z + wind.z * seconds, span.z * HALF_SNOW.z)
		moved.y -= seconds
		if moved.y < -7200.0:
			moved.y = 0.0
		age = fposmod(age + seconds, 1000.0)
	var eye: Vector3 = main.camera.global_position
	if _cam == Vector3.INF or delta <= 0.0 or eye.distance_to(_cam) > 40.0:
		_cam_speed = Vector3.ZERO
	else:
		_cam_speed = _cam_speed.lerp((eye - _cam) / delta, minf(1.0, delta * 14.0)).limit_length(70.0)
	_cam = eye
	if main.sim_node.update_cover(eye, COVER_BUDGET if _cover != null else 4096):
		var img: Image = main.sim_node.get_cover_image()
		if _cover == null:
			_cover = ImageTexture.create_from_image(img)
			for mi: MeshInstance3D in [_rain, _snow, _splash]:
				mi.material_override.set_shader_parameter("cover_map", _cover)
		else:
			_cover.update(img)
	var light := _light()
	var share := 0.5 if main._gpu_relief else 1.0
	_show(_rain, rain, minf(1.0, 0.12 + rain * 0.88) * share, Vector3(wind.x, -RAIN_SPEED, wind.z), Vector3(moved.x, moved.y * RAIN_SPEED, moved.z), light * 1.9)
	_show(_splash, rain, (0.15 + 0.85 * rain) * share, Vector3.ZERO, moved, light * 1.25)
	_splash.material_override.set_shader_parameter("age", age)
	_show(_snow, snow, minf(1.0, 0.10 + snow * 0.90) * share, Vector3(wind.x, -SNOW_SPEED, wind.z), Vector3(moved.x, moved.y * SNOW_SPEED, moved.z), light * 1.75)


func _show(mi: MeshInstance3D, strength: float, amount: float, speed: Vector3, way: Vector3, tint: Vector3) -> void:
	mi.visible = strength > 0.0
	if not mi.visible:
		return
	var m: ShaderMaterial = mi.material_override
	m.set_shader_parameter("amount", amount)
	m.set_shader_parameter("speed", speed)
	m.set_shader_parameter("moved", way)
	m.set_shader_parameter("camera_speed", _cam_speed * (1.0 if main.world_rate() > 0.0 else 0.0))
	m.set_shader_parameter("tint", tint)
	# Seen through the glass the drops on it lie over the rain behind it.
	var order := -10 if inside else 1
	if m.render_priority != order:
		m.render_priority = order
	_lamps(m)


## What a drop looks like without a lamp near it: the sky behind it.
func _light() -> Vector3:
	var env: Environment = main.world_env.environment
	var c: Color = env.fog_light_color.srgb_to_linear()
	var up := weather.sky_colors()
	if up.size() == 2:
		c = c.lerp((up[1] as Color).srgb_to_linear(), 0.5)
	var k: float = 1.15 + weather._flash * 3.0
	return Vector3(c.r, c.g, c.b) * k + Vector3.ONE * 0.012


## The vehicle the camera may be in.
func _whose() -> int:
	return main.replay._focus if main.replay.active else main.sim_node.get_active_vehicle_index()


## After the vehicles were moved: where the cabin is that nothing from outside gets into (assets/effects/viewed_cabin.gdshaderinc).
func follow_cabin() -> void:
	var sim: Node = main.sim_node
	var cabin: Dictionary = sim.get_cabin_for(_whose()) if sim != null and sim.get_vehicle_count() > 0 and main.camera != null else {}
	inside = false
	var lo: Vector3 = cabin.get("lo", Vector3.ZERO)
	var hi: Vector3 = cabin.get("hi", Vector3.ZERO)
	var pane: Vector4 = cabin.get("pane", Vector4(1.0, 0.0, 0.0, 1000.0))
	var to_car: Transform3D = cabin.get("to_car", Transform3D.IDENTITY)
	if not cabin.is_empty():
		var q: Vector3 = to_car * main.camera.global_position
		inside = q.x > lo.x and q.y > lo.y and q.z > lo.z and q.x < hi.x and q.y < hi.y and q.z < hi.z and q.dot(Vector3(pane.x, pane.y, pane.z)) < pane.w
	RenderingServer.global_shader_parameter_set("viewed_cabin", to_car)
	RenderingServer.global_shader_parameter_set("viewed_cabin_lo", Vector4(lo.x, lo.y, lo.z, cabin.get("floor", lo.y)))
	RenderingServer.global_shader_parameter_set("viewed_cabin_hi", Vector4(hi.x, hi.y, hi.z, 0.0))
	RenderingServer.global_shader_parameter_set("viewed_cabin_pane", pane)


func _lamps(m: ShaderMaterial) -> void:
	var pos: Array[Vector4] = []
	var dir: Array[Vector4] = []
	var light: Array[Vector3] = []
	for l: Variant in main._headlight_spots:
		if l is SpotLight3D and is_instance_valid(l) and l.visible and l.light_energy > 0.05 and pos.size() < 4:
			var g: Transform3D = l.global_transform
			var way := -g.basis.z.normalized()
			pos.append(Vector4(g.origin.x, g.origin.y, g.origin.z, 26.0))
			dir.append(Vector4(way.x, way.y, way.z, cos(deg_to_rad(l.spot_angle))))
			var k: float = clampf(l.light_energy * 0.16, 0.0, 2.2)
			light.append(Vector3(l.light_color.r, l.light_color.g, l.light_color.b) * k)
	m.set_shader_parameter("lamps", pos.size())
	while pos.size() < 4:
		pos.append(Vector4.ZERO)
		dir.append(Vector4.ZERO)
		light.append(Vector3.ZERO)
	m.set_shader_parameter("lamp_pos", pos)
	m.set_shader_parameter("lamp_dir", dir)
	m.set_shader_parameter("lamp_light", light)
