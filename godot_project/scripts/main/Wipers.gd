class_name Wipers
extends RefCounted
## The wipers of the vehicles, the jets of their washers and the sounds of both. Where every blade is comes from C++
## (core/Windscreen.h): places along it on the bent glass. Here one mesh per kind of wiper is laid along them by its shader,
## so a blade follows the glass, dents included.

const REACH := 45.0             # m: further away nobody sees them
const JET_REACH := 40.0
const NOZZLE_REACH := 25.0
const POINTS := 8
const SOUNDS := {"new": ["wiper_out", "wiper_back"], "old": ["wiper_old_out", "wiper_old_back"]}
const THUMP := {"wiper_out": 0.55, "wiper_back": 0.60, "wiper_old_out": 0.50, "wiper_old_back": 0.52}      # s into the clip: the blade turns round

## VERTEX: metres to the side, up from the glass, along; UV: share of the way along, part (0 blade, 1 arm, 2 hub).
const SHADER := """
shader_type spatial;
render_mode cull_disabled, diffuse_burley;
uniform vec3 at[8];             // along the blade, seen from the pivot
uniform vec3 out_of[8];         // the glass there
uniform vec3 hub = vec3(0.0, 1.0, 0.0);
varying float rough;

vec3 on_blade(float s, out vec3 n, out vec3 t) {
	float x = clamp(s, 0.0, 1.0) * 7.0;
	int i = min(int(x), 6);
	float f = x - float(i);
	n = normalize(mix(out_of[i], out_of[i + 1], f));
	t = normalize(at[i + 1] - at[i]);
	return mix(at[i], at[i + 1], f);
}

void vertex() {
	vec3 n;
	vec3 t;
	vec3 base;
	if (UV.y < 0.5) {
		base = on_blade(UV.x, n, t);
	} else {
		vec3 tip = on_blade(0.5, n, t);
		vec3 from = hub * 0.010;
		vec3 to = tip + n * 0.030;
		t = normalize(to - from);
		n = normalize(mix(hub, n, UV.x));
		base = mix(from, to, UV.x) + n * 0.014 * sin(PI * UV.x);
		if (UV.y > 1.5) {
			base = vec3(0.0);
			n = hub;
		}
	}
	vec3 side = normalize(cross(t, n));
	n = normalize(cross(side, t));
	VERTEX = base + side * VERTEX.x + n * VERTEX.y + t * VERTEX.z;
	NORMAL = normalize(side * NORMAL.x + n * NORMAL.y + t * NORMAL.z);
	rough = COLOR.a;
}

void fragment() {
	ALBEDO = COLOR.rgb;
	ROUGHNESS = rough;
	SPECULAR = 0.35;
	if (!FRONT_FACING) {
		NORMAL = -NORMAL;
	}
}
"""

## Three thin strands per nozzle. UV: along, across; UV2: nozzle, strand. The last piece of each lies on the glass as spray.
const JETS := """
shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, unshaded, shadows_disabled;
global uniform float world_clock;
global uniform vec4 weather_low;
uniform vec3 ends[12];          // from, to; seen from the first nozzle
uniform int count = 0;
uniform float press = 0.0;
varying float v_seed;

void vertex() {
	int k = int(UV2.x + 0.5);
	POSITION = vec4(2.0, 2.0, 2.0, 1.0);
	v_seed = UV2.x * 3.1 + UV2.y * 1.7;
	if (k < count && press > 0.0) {
		vec3 a = ends[2 * k];
		vec3 b = ends[2 * k + 1];
		vec3 way = b - a;
		vec3 aside = normalize(cross(way, vec3(0.0, 1.0, 0.0)));
		b += aside * (UV2.y - 1.0) * 0.055 + vec3(0.0, 0.012, 0.0) * (UV2.y - 1.0);
		way = b - a;
		float t = UV.x;
		vec3 p = a + way * t + vec3(0.0, 0.10 * length(way), 0.0) * t * (1.0 - t) * 4.0 * mix(0.6, 1.0, press);
		vec3 eye = INV_VIEW_MATRIX[3].xyz - (MODEL_MATRIX * vec4(p, 1.0)).xyz;
		vec3 across = normalize(cross(way, eye));
		float pixel = 2.0 * length(eye) / (PROJECTION_MATRIX[1][1] * VIEWPORT_SIZE.y);
		float width = max(mix(0.0022, 0.022, t * t), pixel * 0.8);
		p += across * (UV.y - 0.5) * 2.0 * width;
		POSITION = PROJECTION_MATRIX * (MODELVIEW_MATRIX * vec4(p, 1.0));
	}
}

void fragment() {
	// Whole at the nozzle, torn into drops further on
	float run = UV.x * 7.0 - world_clock * 19.0 + v_seed * 5.0;
	float cell = floor(run);
	float luck = fract(sin(cell * 12.9898 + v_seed * 78.233) * 43758.5453);
	float bead = 1.0 - abs(fract(run) - 0.5) * 2.0;
	float torn = smoothstep(0.15, 0.75, UV.x);
	float across = 1.0 - abs(UV.y - 0.5 - (luck - 0.5) * 0.5 * torn) * mix(2.0, 3.4, torn);
	ALBEDO = weather_low.rgb * 1.05 + 0.02;
	ALPHA = press * clamp(across, 0.0, 1.0) * mix(0.62, 0.55 * bead * step(0.25, luck), torn) * smoothstep(1.0, 0.94, UV.x);
}
"""

var main: Node
var _shader: Shader
var _jet_shader: Shader
var _meshes := {}               # style -> ArrayMesh
var _jet_mesh: ArrayMesh
var _nozzle_mesh: ArrayMesh
var _nozzle_mat: StandardMaterial3D
var _voices := {}               # name -> AudioStreamPlayer
var _phase := 0.0               # of the car that is heard, last frame
var _heard: Variant = null


func _init(m: Node) -> void:
	main = m


## After the vehicles were moved, once per frame; in the replay too.
func update() -> void:
	var sim = main.sim_node
	var slots: Array = main.vehicle_slots
	var active: int = sim.get_active_vehicle_index()
	for i in mini(slots.size(), sim.get_vehicle_count()):
		var slot: Dictionary = slots[i]
		if slot.get("traffic_frozen", false) or slot.get("traffic_simplified", false):
			continue
		var w: Dictionary = slot.get("wipers", {})
		if w.is_empty() or w.root != slot.get("root"):
			w = _make(i, slot)
		if w.arms.is_empty() and not w.washer:
			continue
		var far: float = main.camera.global_position.distance_to(sim.get_vehicle_position_for(i))
		var hidden: bool = far > REACH + 8.0 and i != active and w.has("at")
		if hidden and Engine.get_process_frames() % 30 != i % 30:
			for mi: MeshInstance3D in w.arms:
				mi.visible = false      # they stay behind where they were posed last
			continue
		if i != active and far > 14.0 and Engine.get_process_frames() % 2 != i % 2 and w.has("at"):
			continue
		_pose(i, w)
		_jet(i, slot, w, far)
	_sound(active)


## A car of the traffic is moved as one piece from now on: its wipers have to lie on the glass as it was drawn last.
func hold(i: int) -> void:
	var w: Dictionary = main.vehicle_slots[i].get("wipers", {})
	if not w.get("arms", []).is_empty():
		_pose(i, w)


## How the wipers of a vehicle are doing: get_windscreen_state_for() with names.
func state(i: int) -> Dictionary:
	var s: PackedFloat32Array = main.sim_node.get_windscreen_state_for(i)
	if s.size() < 10:
		return {}
	return {"rev": int(s[0]), "mode": int(s[1]), "phase": s[2], "spray": s[3], "scrape": s[4], "moving": s[5] > 0.5, "flow": s[6], "side": s[7], "marked": s[8] > 0.5, "signals": int(s[9])}


## Is there anything to switch on? The buttons ask.
func has_wipers(i: int) -> bool:
	var w: Dictionary = main.vehicle_slots[i].get("wipers", {}) if i >= 0 and i < main.vehicle_slots.size() else {}
	return not w.get("arms", []).is_empty() or not w.get("rear_arms", []).is_empty()


func has_washer(i: int) -> bool:
	return i >= 0 and i < main.vehicle_slots.size() and bool(main.vehicle_slots[i].get("wipers", {}).get("washer", false))


func _make(i: int, slot: Dictionary) -> Dictionary:
	var info: Dictionary = main.sim_node.get_windscreen_info_for(i)
	var w := {"arms": [], "rear_arms": [], "washer": info.get("washer", false), "drawn": info.get("nozzles_drawn", PackedByteArray()), "nozzles": [], "info": info, "old": false, "root": slot.get("root")}
	slot["wipers"] = w
	var root: Node3D = slot.get("root", null)
	if not is_instance_valid(root):
		return w
	for d: Dictionary in info.get("wipers", []):
		if _shader == null:
			_shader = Shader.new()
			_shader.code = SHADER
		var mi := MeshInstance3D.new()
		mi.name = "Wiper"
		mi.set_meta("no_proxy", true)
		mi.mesh = _mesh(d.flat)
		mi.material_override = ShaderMaterial.new()
		mi.material_override.shader = _shader
		mi.custom_aabb = AABB(Vector3.ONE * -1.3, Vector3.ONE * 2.6)
		mi.visibility_range_end = REACH
		mi.top_level = false
		root.add_child(mi)
		w.arms.append(mi)
		w.old = w.old or d.blade < 0.47 and not d.flat
	var rear_info: Variant = info.get("rear", {})
	if rear_info is Dictionary:
		for d: Dictionary in (rear_info as Dictionary).get("wipers", []):
			if _shader == null:
				_shader = Shader.new()
				_shader.code = SHADER
			var mi := MeshInstance3D.new()
			mi.name = "RearWiper"
			mi.set_meta("no_proxy", true)
			mi.mesh = _mesh(d.flat)
			mi.material_override = ShaderMaterial.new()
			mi.material_override.shader = _shader
			mi.custom_aabb = AABB(Vector3.ONE * -1.3, Vector3.ONE * 2.6)
			mi.visibility_range_end = REACH
			mi.top_level = false
			root.add_child(mi)
			w.rear_arms.append(mi)
	return w


func _pose(i: int, w: Dictionary) -> void:
	var p: PackedVector3Array = main.sim_node.get_wiper_poses_for(i)
	var per := 2 + 2 * POINTS
	for k: int in w.arms.size():
		var mi: MeshInstance3D = w.arms[k]
		mi.visible = p.size() >= (k + 1) * per
		if not mi.visible:
			continue
		var o := k * per
		if k == 0:
			w.at = p[o]
		mi.global_transform = Transform3D(Basis.IDENTITY, p[o])
		var m: ShaderMaterial = mi.material_override
		m.set_shader_parameter("hub", p[o + 1])
		m.set_shader_parameter("at", p.slice(o + 2, o + 2 + POINTS))
		m.set_shader_parameter("out_of", p.slice(o + 2 + POINTS, o + per))
	var rarms: Array = w.get("rear_arms", [])
	if not rarms.is_empty() and main.sim_node.has_method("get_rear_wiper_poses_for"):
		var rp: PackedVector3Array = main.sim_node.get_rear_wiper_poses_for(i)
		for k: int in rarms.size():
			var mi: MeshInstance3D = rarms[k]
			mi.visible = rp.size() >= (k + 1) * per
			if not mi.visible:
				continue
			var o := k * per
			mi.global_transform = Transform3D(Basis.IDENTITY, rp[o])
			var m: ShaderMaterial = mi.material_override
			m.set_shader_parameter("hub", rp[o + 1])
			m.set_shader_parameter("at", rp.slice(o + 2, o + 2 + POINTS))
			m.set_shader_parameter("out_of", rp.slice(o + 2 + POINTS, o + per))


func _jet(i: int, slot: Dictionary, w: Dictionary, far: float) -> void:
	if not w.washer:
		return
	var s := state(i)
	var spray: float = s.get("spray", 0.0)
	var drawn: bool = far < NOZZLE_REACH and w.drawn.has(1)
	if spray <= 0.02 and not drawn or far > JET_REACH:
		if w.has("jets"):
			w.jets.visible = false
		for n: Node3D in w.nozzles:
			n.visible = false
		return
	var p: PackedVector3Array = main.sim_node.get_washer_jets_for(i)
	if p.is_empty():
		return
	if drawn:
		_show_nozzles(slot, w, p)
	if not w.has("jets"):
		if spray <= 0.02:
			return
		w.jets = _make_jets(slot.root)
	w.jets.visible = spray > 0.02
	if not w.jets.visible:
		return
	w.jets.global_transform = Transform3D(Basis.IDENTITY, p[0])
	var ends := PackedVector3Array()
	ends.resize(12)
	for k in p.size():
		ends[k] = p[k] - p[0]
	var m: ShaderMaterial = w.jets.material_override
	m.set_shader_parameter("ends", ends)
	m.set_shader_parameter("count", p.size() / 2)
	m.set_shader_parameter("press", spray)


func _show_nozzles(slot: Dictionary, w: Dictionary, p: PackedVector3Array) -> void:
	if w.nozzles.is_empty():
		for k in p.size() / 2:
			var mi := MeshInstance3D.new()
			mi.name = "WasherNozzle"
			mi.set_meta("no_proxy", true)
			mi.mesh = _nozzle()
			mi.material_override = _nozzle_mat
			mi.visibility_range_end = NOZZLE_REACH
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			slot.root.add_child(mi)
			w.nozzles.append(mi)
	var up := Vector3.UP
	if p.size() >= 4:
		# Square to the line between two of them and to the way of the water
		var across := (p[p.size() - 2] - p[0]).normalized()
		up = (p[1] - p[0]).cross(across).normalized()
		if up.y < 0.0:
			up = -up
	for k: int in w.nozzles.size():
		var n: MeshInstance3D = w.nozzles[k]
		n.visible = k < w.drawn.size() and w.drawn[k] == 1 and 2 * k + 1 < p.size()
		if not n.visible:
			continue
		var ahead := (p[2 * k + 1] - p[2 * k]).normalized()
		var side := ahead.cross(up).normalized()
		n.global_transform = Transform3D(Basis(side, ahead.cross(side) * -1.0, -ahead), p[2 * k])


# ------------------------------------------------------------------------------------------------------- the meshes

## Pieces of a wiper: [part, [[share of the way, half the width, bottom, top, lean to the side], ...], colour, roughness]
const RUBBER := Color(0.012, 0.012, 0.013)
const PAINT := Color(0.022, 0.022, 0.024)
const STEEL := Color(0.050, 0.050, 0.054)


func _mesh(flat: bool) -> ArrayMesh:
	if _meshes.has(flat):
		return _meshes[flat]
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var strip: Array = []
	for k in 17:
		var s := k / 16.0
		strip.append([s, 0.0016, -0.001, 0.0035, 0.0])
	_loft(st, 0, strip, RUBBER, 0.9)
	strip = strip.map(func(q: Array) -> Array: return [q[0], 0.0042, 0.0035, 0.0085, 0.0])
	_loft(st, 0, strip, RUBBER, 0.85)
	if flat:
		# One spring from end to end with a spoiler on it
		var spoiler: Array = []
		for k in 17:
			var s := k / 16.0
			var mid := 1.0 - absf(2.0 * s - 1.0)
			spoiler.append([lerpf(0.004, 0.996, s), 0.0058, 0.0085, 0.0125 + 0.0055 * sqrt(mid), 0.0035])
		_loft(st, 0, spoiler, PAINT, 0.62)
		_loft(st, 0, [[0.435, 0.0070, 0.008, 0.015, 0.0], [0.455, 0.0085, 0.008, 0.024, 0.0], [0.545, 0.0085, 0.008, 0.026, 0.0], [0.565, 0.0070, 0.008, 0.015, 0.0]], PAINT, 0.5)
		for s: float in [0.0, 0.982]:
			_loft(st, 0, [[s, 0.0068, 0.003, 0.0125, 0.0], [s + 0.018, 0.0068, 0.003, 0.0125, 0.0]], PAINT, 0.55)
		_loft(st, 1, [[-0.030, 0.0100, -0.012, 0.004, 0.0], [0.03, 0.0125, -0.010, 0.007, 0.0], [0.17, 0.0110, -0.006, 0.007, 0.0], [0.20, 0.0100, -0.004, 0.006, 0.0],
			[0.55, 0.0080, -0.003, 0.0045, 0.0], [0.90, 0.0062, -0.003, 0.0040, 0.0], [1.02, 0.0060, -0.004, 0.0035, 0.0]], PAINT, 0.42)
	else:
		_loft(st, 0, [[0.01, 0.0036, 0.0085, 0.0098, 0.0], [0.25, 0.0036, 0.0085, 0.0098, 0.0], [0.5, 0.0036, 0.0085, 0.0098, 0.0], [0.75, 0.0036, 0.0085, 0.0098, 0.0], [0.99, 0.0036, 0.0085, 0.0098, 0.0]], STEEL, 0.4)
		# A bridge that carries two smaller ones, each with claws at its ends
		for from: float in [0.035, 0.545]:
			var half: Array = []
			for k in 9:
				var q := k / 8.0
				var arch := sin(PI * q)
				half.append([from + 0.42 * q, 0.0038 + 0.0012 * arch, 0.0075 + 0.0065 * arch, 0.0112 + 0.0082 * arch, 0.0])
			_loft(st, 0, half, PAINT, 0.45)
		var bridge: Array = []
		for k in 11:
			var q := k / 10.0
			var arch := sin(PI * q)
			bridge.append([0.225 + 0.55 * q, 0.0042 + 0.0022 * arch, 0.0150 + 0.0080 * arch, 0.0190 + 0.0100 * arch, 0.0])
		_loft(st, 0, bridge, PAINT, 0.42)
		for s: float in [0.245, 0.755]:          # rivets
			_loft(st, 0, [[s - 0.006, 0.0058, 0.0150, 0.0185, 0.0], [s + 0.006, 0.0058, 0.0150, 0.0185, 0.0]], STEEL, 0.35)
		_loft(st, 0, [[0.478, 0.0062, 0.016, 0.0325, 0.0], [0.522, 0.0062, 0.016, 0.0325, 0.0]], PAINT, 0.45)
		_loft(st, 1, [[-0.045, 0.0085, -0.012, 0.002, 0.0], [-0.01, 0.0110, -0.012, 0.006, 0.0], [0.10, 0.0110, -0.007, 0.007, 0.0], [0.27, 0.0090, -0.005, 0.0065, 0.0], [0.285, 0.0088, -0.004, 0.0060, 0.0]], PAINT, 0.42)
		_loft(st, 1, [[0.27, 0.0048, -0.0015, 0.0025, 0.0], [0.60, 0.0044, -0.0015, 0.0022, 0.0], [0.97, 0.0040, -0.0015, 0.0020, 0.0], [1.015, 0.0040, -0.004, 0.0015, 0.0]], PAINT, 0.40)
	_hub(st)
	var mesh := st.commit()
	_meshes[flat] = mesh
	return mesh


## A bar with a rectangular section that changes along the way.
static func _loft(st: SurfaceTool, part: int, way: Array, color: Color, rough: float) -> void:
	color.a = rough
	var rim := func(q: Array) -> Array:
		return [Vector3(-q[1], q[2], 0), Vector3(q[1], q[2], 0), Vector3(q[1] * 0.72 + q[4], q[3], 0), Vector3(-q[1] * 0.72 + q[4], q[3], 0)]
	for k in way.size() - 1:
		var a: Array = rim.call(way[k])
		var b: Array = rim.call(way[k + 1])
		var long: float = 0.45 * (way[k + 1][0] - way[k][0])
		for e in 4:
			var f := (e + 1) % 4
			var n := Vector3(b[e].x, b[e].y, long) - Vector3(a[e].x, a[e].y, 0.0)
			n = (a[f] - a[e]).cross(n).normalized()
			_quad(st, part, [a[e], a[f], b[f], b[e]], [way[k][0], way[k][0], way[k + 1][0], way[k + 1][0]], n, color)
	for end: Array in [[way[0], -1.0], [way[-1], 1.0]]:
		var c: Array = rim.call(end[0])
		_quad(st, part, c, [end[0][0], end[0][0], end[0][0], end[0][0]], Vector3(0, 0, end[1]), color)


static func _quad(st: SurfaceTool, part: int, p: Array, s: Array, n: Vector3, color: Color) -> void:
	for k: int in [0, 1, 2, 0, 2, 3]:
		st.set_normal(n)
		st.set_uv(Vector2(s[k], part))
		st.set_color(color)
		st.add_vertex(p[k])


## Spindle and nut
static func _hub(st: SurfaceTool) -> void:
	for ring: Array in [[0.0125, -0.030, 0.004, PAINT, 0.45], [0.0072, 0.004, 0.0215, PAINT, 0.4]]:
		var color: Color = ring[3]
		color.a = ring[4]
		for k in 12:
			var a := TAU * k / 12.0
			var b := TAU * (k + 1) / 12.0
			var u := Vector3(cos(a), 0, sin(a)) * float(ring[0])
			var v := Vector3(cos(b), 0, sin(b)) * float(ring[0])
			var lo := Vector3.UP * float(ring[1])
			var hi := Vector3.UP * float(ring[2])
			_quad(st, 2, [u + lo, v + lo, v + hi, u + hi], [0, 0, 0, 0], (u + v).normalized(), color)
			_quad(st, 2, [u + hi, v + hi, hi, hi], [0, 0, 0, 0], Vector3.UP, color)


func _nozzle() -> ArrayMesh:
	if _nozzle_mesh != null:
		return _nozzle_mesh
	_nozzle_mat = StandardMaterial3D.new()
	_nozzle_mat.albedo_color = Color(0.022, 0.022, 0.024)
	_nozzle_mat.roughness = 0.6
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	# A drop of plastic, blunt side to the glass (-z)
	var rings := [[-0.0115, 0.0085, 0.0075], [-0.0095, 0.0110, 0.0095], [0.002, 0.0110, 0.0090], [0.012, 0.0080, 0.0050], [0.017, 0.0040, 0.0015]]
	for k in rings.size() - 1:
		for e in 8:
			var p: Array = []
			for c: Array in [[k, e], [k, e + 1], [k + 1, e + 1], [k + 1, e]]:
				var r: Array = rings[c[0]]
				var a: float = PI * c[1] / 8.0
				p.append(Vector3(cos(a) * r[1], sin(a) * r[2] - 0.0015, r[0]))
			var n: Vector3 = (p[2] - p[0]).cross(p[1] - p[3]).normalized()
			if n.dot(p[0] + p[2]) < 0.0:
				n = -n
			_quad(st, 0, p, [0, 0, 0, 0], n, Color.WHITE)
	for e in 8:
		var r: Array = rings[0]
		var a := PI * e / 8.0
		var b := PI * (e + 1) / 8.0
		_quad(st, 0, [Vector3(0, -0.0015, r[0]), Vector3(cos(a) * r[1], sin(a) * r[2] - 0.0015, r[0]), Vector3(cos(b) * r[1], sin(b) * r[2] - 0.0015, r[0]), Vector3(0, -0.0015, r[0])], [0, 0, 0, 0], Vector3(0, 0, -1), Color.WHITE)
	_nozzle_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_nozzle_mesh = st.commit()
	return _nozzle_mesh


func _make_jets(root: Node3D) -> MeshInstance3D:
	if _jet_mesh == null:
		_jet_shader = Shader.new()
		_jet_shader.code = JETS
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		for nozzle in 6:
			for strand in 3:
				for k in 10:
					for c: Array in [[k, 0], [k + 1, 0], [k + 1, 1], [k, 0], [k + 1, 1], [k, 1]]:
						st.set_uv(Vector2(c[0] / 10.0, c[1]))
						st.set_uv2(Vector2(nozzle, strand))
						st.add_vertex(Vector3.ZERO)
		_jet_mesh = st.commit()
	var mi := MeshInstance3D.new()
	mi.name = "WasherJets"
	mi.set_meta("no_proxy", true)
	mi.mesh = _jet_mesh
	mi.material_override = ShaderMaterial.new()
	mi.material_override.shader = _jet_shader
	mi.custom_aabb = AABB(Vector3.ONE * -2.5, Vector3.ONE * 5.0)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(mi)
	return mi


# ------------------------------------------------------------------------------------------------------- the sounds

## Only of the car the player is in: from outside, wipers are not heard over anything else.
func _sound(i: int) -> void:
	var s := state(i) if i >= 0 and i < main.vehicle_slots.size() else {}
	var car: Variant = main.vehicle_slots[i].get("root") if not s.is_empty() else null
	var rate: float = main.world_rate()
	var quiet: bool = s.is_empty() or rate <= 0.0 or main.app_state in [main.AppState.MENU, main.AppState.VEHICLE_SELECT, main.AppState.MAP_SELECT]
	var inside: bool = main.weather.fx.inside
	var gain := 0.85 if inside else 0.16
	_washer(0.0 if quiet else float(s.spray), gain, clampf(rate, 0.25, 1.0))
	if quiet:
		silence()
		return
	var was := _phase
	_phase = s.phase
	if _heard != car:
		_heard = car
		return
	if not s.moving or _phase == was:
		return
	var back: bool = _phase >= 0.5
	if back == (was >= 0.5) and not (was == 0.0 or _phase < was):
		return
	# At the start of every stroke its clip, so far in that the thump of the blade falls on the end of the stroke.
	var clip: String = SOUNDS["old" if main.vehicle_slots[i].wipers.old else "new"][1 if back else 0]
	var lasts := 0.5 / (1.12 if s.mode == 3 else 0.76)
	var speed := clampf(rate, 0.25, 1.0)
	var v := _voice(clip)
	v.volume_db = linear_to_db(gain * lerpf(0.42, 0.9, s.scrape))
	v.pitch_scale = speed * lerpf(0.94, 1.08, s.scrape) * maxf(1.0, THUMP[clip] / lasts)
	v.play(maxf(0.0, THUMP[clip] - lasts * v.pitch_scale / speed))


## WeatherSounds too calls it: in a pause the vehicles are not drawn anew.
func silence() -> void:
	_heard = null
	for v: AudioStreamPlayer in _voices.values():
		v.stop()


func _washer(spray: float, gain: float, pitch: float) -> void:
	if spray < 0.05:
		if _voices.has("washer"):
			_voices.washer.stop()
		return
	var v := _voice("washer")
	v.volume_db = linear_to_db(gain * 0.7 * spray)
	v.pitch_scale = pitch * lerpf(0.85, 1.0, spray)
	if not v.playing:
		v.play()


func _voice(title: String) -> AudioStreamPlayer:
	if not _voices.has(title):
		_voices[title] = main.weather.sounds._player(title, title == "washer")
	return _voices[title]
