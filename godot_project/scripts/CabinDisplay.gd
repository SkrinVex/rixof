class_name CabinDisplay
extends MeshInstance3D
## Digital speedometer for the dash: speed, gear and a shift light bar.
##
## The node itself has no mesh. It sits in the slot's prop_instances with a "cabin_offset" meta (metres right / up /
## back from the driver's eye at rest), so the simulation keeps it on the cabin together with the vehicle's own props,
## in live play and in replays. The segments are drawn by one shader: three draw calls, no viewport.

const COLORS := [Color("b3f931"), Color("ffad28"), Color("ff3c17"), Color("4cc9ff"), Color("f2f6ff")]
const LIMITS := { # minimum, maximum, default
	"x": [-1.6, 1.6, 0.3], "y": [-1.2, 0.6, -0.2], "z": [-1.8, 0.4, -0.75],
	"lift": [-0.1, 0.25, 0.0], "size": [0.6, 2.0, 1.0], "tilt": [-45.0, 45.0, 14.0], "turn": [-70.0, 70.0, 0.0],
}
const SEGMENTS := [63, 6, 91, 79, 102, 109, 125, 7, 127, 111]
const SEG_R := 80
const SEG_N := 84
const BASE := 0.0785 # from the foot to the middle of the screen
const CORNERS := [Vector3(-0.09, 0.121, 0.0), Vector3(0.09, 0.121, 0.0), Vector3(-0.09, 0.119, -0.024), Vector3(0.09, 0.119, -0.024),
	Vector3(-0.069, 0.078, -0.056), Vector3(0.069, 0.078, -0.056)]

const SHADER := """
shader_type spatial;
render_mode unshaded, shadows_disabled;
uniform ivec3 speed;      // segment masks, left to right
uniform ivec2 gear;
uniform int lit = 0;      // shift lights on, 0..16
uniform bool shift = false;
uniform bool power = false;
uniform vec3 accent : source_color = vec3(0.45, 0.95, 0.03);

float box(vec2 p, vec2 c, vec2 h) {
	vec2 d = abs(p - c) - h;
	float e = max(d.x, d.y);
	float w = max(fwidth(e), 0.0001);
	return 1.0 - smoothstep(-w * 0.5, w * 0.5, e);
}

float digit(vec2 p, int mask) {
	float v = 0.0;
	const vec2 at[7] = vec2[7](vec2(0, 2), vec2(1, 1), vec2(1, -1), vec2(0, -2), vec2(-1, -1), vec2(-1, 1), vec2(0, 0));
	for (int i = 0; i < 7; i++) {
		vec2 c = vec2(8.0 * at[i].x + 0.8 * at[i].y, 8.0 * at[i].y);
		vec2 h = at[i].x == 0.0 ? vec2(7.15, 1.9) : vec2(1.85, 6.8);
		v = max(v, box(p, c, h) * ((mask & (1 << i)) != 0 ? 1.0 : 0.035));
	}
	return v;
}

void fragment() {
	vec2 p = (UV - 0.5) * vec2(167.0, -69.0); // millimetres
	vec3 c = vec3(0.004, 0.005, 0.008);
	if (power) {
		if (p.y > 17.0) {
			int k = int(floor((p.x + 75.74) / 9.48));
			if (k >= 0 && k < 16) {
				float on = box(p, vec2(-71.0 + float(k) * 9.48, 23.0), vec2(3.975, 3.0));
				vec3 led = k < 9 ? accent : (k < 13 ? vec3(1.0, 0.42, 0.02) : vec3(1.0, 0.045, 0.01));
				if (shift) led = vec3(1.0, 0.045, 0.01) * step(0.5, fract(TIME * 8.0));
				c += led * on * ((k < lit || shift) ? 1.0 : 0.05);
			}
		} else if (p.x < 30.0) {
			int i = p.x < -40.5 ? 0 : (p.x < -17.5 ? 1 : 2);
			c += vec3(0.88, 0.92, 1.0) * digit(p - vec2(float(i) * 23.0 - 52.0, -6.0), speed[i]);
		} else if (gear.x != 0) {
			c += accent * (p.x < 57.0 ? digit(p - vec2(45.0, -6.0), gear.x) : digit(p - vec2(68.0, -6.0), gear.y));
		} else {
			c += accent * digit(p - vec2(54.0, -6.0), gear.y);
		}
		c += vec3(0.12) * box(p, vec2(31.0, -6.0), vec2(0.8, 18.0));
	}
	ALBEDO = c;
}
"""

static var _housing: ArrayMesh
static var _shader: Shader

var pivot := Node3D.new()
var _screen := ShaderMaterial.new()
var _unit := Label3D.new()
var _shown := []


## Settings from saves and shared builds. Returns {} when there is no display.
static func clean(raw: Variant) -> Dictionary:
	if not raw is Dictionary or (raw as Dictionary).is_empty():
		return {}
	var out := {}
	for key: String in LIMITS:
		var v: Variant = raw.get(key, LIMITS[key][2])
		if not (v is int or v is float) or not is_finite(float(v)):
			v = LIMITS[key][2]
		out[key] = clampf(float(v), LIMITS[key][0], LIMITS[key][1])
	var c: Variant = raw.get("color", 0)
	out["color"] = clampi(int(c), 0, COLORS.size() - 1) if (c is int or c is float) and is_finite(float(c)) else 0
	return out


func _init() -> void:
	name = "CabinDisplay"
	if _housing == null:
		_housing = _build_housing()
		_shader = Shader.new()
		_shader.code = SHADER
	add_child(pivot)
	var body := MeshInstance3D.new()
	body.mesh = _housing
	pivot.add_child(body)
	_screen.shader = _shader
	var quad := QuadMesh.new()
	quad.size = Vector2(0.167, 0.069)
	var face := MeshInstance3D.new()
	face.mesh = quad
	face.material_override = _screen
	face.position = Vector3(0, BASE, 0.0008)
	pivot.add_child(face)
	_unit.text = "km/h"
	_unit.font_size = 44
	_unit.pixel_size = 0.000224
	_unit.outline_size = 0
	_unit.modulate = Color("b4c8e8")
	_unit.position = Vector3(0.0185, BASE - 0.0275, 0.0016)
	pivot.add_child(_unit)
	for mi: GeometryInstance3D in [body, face, _unit]:
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	show_values(0.0, 0.0, 1.0, 0, false)


static func case_basis(cfg: Dictionary) -> Basis:
	return (Basis(Vector3.UP, deg_to_rad(cfg.turn)) * Basis(Vector3.RIGHT, deg_to_rad(-cfg.tilt))).scaled(Vector3.ONE * float(cfg.size))


func configure(cfg: Dictionary) -> void:
	set_meta("cabin_offset", Vector3(cfg.x, cfg.y + cfg.lift, cfg.z))
	pivot.basis = case_basis(cfg)
	_screen.set_shader_parameter("accent", COLORS[int(cfg.color)])


func show_values(speed_kmh: float, rpm: float, redline: float, gear: int, power: bool) -> void:
	var km := clampi(roundi(absf(speed_kmh)), 0, 999)
	var level := rpm / maxf(redline, 1.0)
	var lit := clampi(ceili((level - 0.4) / 0.6 * 16.0), 0, 16)
	var state := [km, gear, lit, level >= 0.99, power]
	if state == _shown:
		return
	_shown = state
	_screen.set_shader_parameter("speed", Vector3i(SEGMENTS[km / 100] if km >= 100 else 0,
		SEGMENTS[km / 10 % 10] if km >= 10 else 0, SEGMENTS[km % 10]))
	var last: int = SEG_R if gear < 0 else (SEG_N if gear == 0 else SEGMENTS[gear % 10])
	_screen.set_shader_parameter("gear", Vector2i(SEGMENTS[gear / 10 % 10] if gear >= 10 else 0, last))
	_screen.set_shader_parameter("lit", lit)
	_screen.set_shader_parameter("shift", state[3])
	_screen.set_shader_parameter("power", power)
	_unit.visible = power


static func _build_housing() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var ink := Color(0.012, 0.013, 0.016)
	for part: Array in [ # centre, size, colour
		[Vector3(0, -0.039, -0.031), Vector3(0.138, 0.077, 0.05), ink],
		[Vector3(0, 0, -0.012), Vector3(0.179, 0.081, 0.023), Color(0.03, 0.033, 0.042)],
		[Vector3(0, 0.039, -0.001), Vector3(0.18, 0.006, 0.041), ink],
		[Vector3(-0.0865, 0.034, 0), Vector3(0.0036, 0.0036, 0.0022), Color(0.5, 0.52, 0.55)],
		[Vector3(0.0865, 0.034, 0), Vector3(0.0036, 0.0036, 0.0022), Color(0.5, 0.52, 0.55)],
		[Vector3(-0.0865, -0.034, 0), Vector3(0.0036, 0.0036, 0.0022), Color(0.5, 0.52, 0.55)],
		[Vector3(0.0865, -0.034, 0), Vector3(0.0036, 0.0036, 0.0022), Color(0.5, 0.52, 0.55)],
	]:
		var half: Vector3 = part[1] * 0.5
		for axis in 3:
			for side: float in [-1.0, 1.0]:
				var n := Vector3.ZERO
				n[axis] = side
				var u := Vector3.ZERO
				u[(axis + 1) % 3] = side
				var v := Vector3.ZERO
				v[(axis + 2) % 3] = 1.0
				for corner: Vector2 in [Vector2(-1, -1), Vector2(1, 1), Vector2(1, -1), Vector2(-1, -1), Vector2(-1, 1), Vector2(1, 1)]:
					st.set_normal(n)
					st.set_color(part[2])
					st.add_vertex(part[0] + Vector3(0, BASE, 0) + (n + u * corner.x + v * corner.y) * half)
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = 0.52
	st.set_material(mat)
	return st.commit()
