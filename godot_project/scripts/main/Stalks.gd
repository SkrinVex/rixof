class_name Stalks
extends RefCounted
## The levers behind the steering wheel for cabins that have none (;rixof_stalks): one for wipers and washer, one for the
## indicators. The driver works them: when something was switched, his hand goes there first and then the lever moves.
## Everything follows the state of the vehicle, so the replay shows the same.

const NEAR := 9.0               # m from the camera
const WAIT := 0.55              # s: a driver whose hands are busy, or none at all: the lever moves by itself
const HOLD := 0.12              # s the hand stays after the lever stopped
const STEP := deg_to_rad(5.0)   # of the wiper lever per position
const TURN := deg_to_rad(7.0)   # of the indicator lever
const PULL := deg_to_rad(8.0)   # towards the driver for the washer

var main: Node
var _meshes := {}
var _paint := {}


func _init(m: Node) -> void:
	main = m


## After the wipers, before the people: their hands ask where the levers are.
func update() -> void:
	var sim = main.sim_node
	var slots: Array = main.vehicle_slots
	var active: int = main.view_actor()
	var dt: float = main.get_process_delta_time() * main.world_rate() if main.occupants.fixed_dt < 0.0 else main.occupants.fixed_dt
	for i in mini(slots.size(), sim.get_vehicle_count()):
		var slot: Dictionary = slots[i]
		var info: Dictionary = slot.get("wipers", {}).get("info", {})
		if int(info.get("stalks", 0)) == 0:
			continue
		var s: Dictionary = slot.get("stalks", {})
		if s.is_empty() or s.root != slot.get("root"):
			s = _make(slot, info)
		if s.levers.is_empty():
			continue
		var in_cab: bool = (i == active and main._in_cabin_view())
		var near_cam: bool = main.photo_mode_active or in_cab or (s.at.is_finite() and s.at.distance_to(main.camera.global_position) < 4.2) or (not s.at.is_finite() and sim.get_vehicle_position_for(i).distance_to(main.camera.global_position) < 5.5)
		if not near_cam:
			_hide(s)
			continue
		var wheel: Dictionary = main.occupants._shown_wheel(i, main.occupants.info(i)) if (in_cab or i == active or s.at.distance_to(main.camera.global_position) < NEAR + 3.0 or Engine.get_process_frames() % 20 == i % 20) else {}
		if wheel.is_empty():
			_hide(s)
			continue
		s.at = wheel.xf * (wheel.info.center as Vector3)
		if main.camera.global_position.distance_to(s.at) > NEAR:
			_hide(s)
			continue
		_place(i, s, wheel)
		_work(i, s, dt)


## What the hand of the driver of this vehicle is needed for: {side, tip, out, axis} in the world, or {}.
func wanted(i: int) -> Dictionary:
	var s: Dictionary = main.vehicle_slots[i].get("stalks", {}) if i >= 0 and i < main.vehicle_slots.size() else {}
	return s.get("ask", {})


## The hand is on the lever now.
func touched(i: int) -> void:
	main.vehicle_slots[i].stalks.held = true


func settle() -> void:
	for slot: Dictionary in main.vehicle_slots:
		for l: Dictionary in slot.get("stalks", {}).get("levers", []):
			l.fresh = true


func _hide(s: Dictionary) -> void:
	s.ask = {}
	for l: Dictionary in s.levers:
		l.node.visible = false
		l.fresh = true


func _make(slot: Dictionary, info: Dictionary) -> Dictionary:
	var s := {"root": slot.get("root"), "levers": [], "at": Vector3.INF, "ask": {}, "held": false, "depth": info.stalk_depth}
	slot["stalks"] = s
	if not is_instance_valid(slot.get("root")):
		return s
	for what: String in ["wipers", "signals"] if int(info.stalks) == 2 else ["wipers"]:
		var mi := MeshInstance3D.new()
		mi.name = "Stalk_" + what
		mi.set_meta("no_proxy", true)
		mi.set_meta("rods", info.stalk_rods)
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.material_override = _material()
		mi.visible = false
		slot.root.add_child(mi)
		s.levers.append({"what": what, "node": mi, "side": "", "goal": Vector2.ZERO, "set": Vector2.ZERO, "now": Vector2.ZERO, "wait": 0.0, "rest": INF, "fresh": true})
	return s


## They stand still while the wheel turns. The indicators are on the side of the door, as is usual where the wheel is.
func _place(i: int, s: Dictionary, wheel: Dictionary) -> void:
	var axis: Vector3 = (wheel.xf.basis * wheel.info.axis).normalized()
	var cabin: Dictionary = main.sim_node.get_cabin_for(i)
	var car: Transform3D = (cabin.to_car as Transform3D).affine_inverse() if not cabin.is_empty() else Transform3D()
	var up := car.basis.y.slide(axis).normalized()
	var right := up.cross(axis)
	var middle: Vector3 = car * Vector3(cabin.pane.w, 0.0, 0.5 * (cabin.lo.z + cabin.hi.z)) if not cabin.is_empty() else s.at
	var door := "L" if (s.at - middle).dot(right) < 0.0 else "R"
	var r: float = wheel.info.radius
	for l: Dictionary in s.levers:
		var side: String = door if l.what == "signals" else ("R" if door == "L" else "L")
		var node: MeshInstance3D = l.node
		if l.side != side:
			l.side = side
			node.mesh = _mesh(l.what, side, node.get_meta("rods"), snappedf(r, 0.005))
		# Pushed the way the wheel turns: up on the right, down on the left
		var turn := Basis(axis, l.now.x) * Basis(up, l.now.y * (-1.0 if side == "R" else 1.0))
		node.global_transform = Transform3D(turn * Basis(right, up, axis), s.at - axis * float(s.depth))
		node.visible = true


func _work(i: int, s: Dictionary, dt: float) -> void:
	var state: Dictionary = main.wipers.state(i)
	var ask := {}
	for l: Dictionary in s.levers:
		var goal := Vector2.ZERO             # round the axis of the wheel (+ left turn), towards the driver
		if l.what == "signals":
			var m := int(state.get("signals", 0))
			goal.x = TURN if m == 1 else -TURN if m == 2 else 0.0
		else:
			goal.x = STEP * int(state.get("mode", 0)) * (1.0 if l.side == "R" else -1.0)
			goal.y = PULL if state.get("spray", 0.0) > 0.05 else 0.0
		l.goal = goal
		if l.fresh:                          # just came into view
			l.fresh = false
			l.set = goal
			l.now = goal
			l.wait = 0.0
			l.rest = INF
		if goal != l.set:
			l.wait += dt
			if s.held and s.ask.get("what") == l.what or l.wait > WAIT or not _driver(i):
				l.set = goal
				l.wait = 0.0
				l.rest = 0.0
		var step := dt * deg_to_rad(110.0)
		l.now = Vector2(move_toward(l.now.x, l.set.x, step), move_toward(l.now.y, l.set.y, step))
		if l.now == l.set and l.set.y == 0.0:
			l.rest += dt
		if ask.is_empty() and (goal != l.set or l.rest < HOLD or l.set.y > 0.0):
			ask = _tip(l)
	s.ask = ask
	s.held = false


## Somebody at the wheel who is awake?
func _driver(i: int) -> bool:
	return main._dummy_cached_states.any(func(st: Dictionary) -> bool:
		return int(st.get("actor_idx", -1)) == i and int(st.get("seat_slot", 0)) == 0 and not st.get("ejected", false) and not st.get("ragdoll_in_cabin", false))


func _tip(l: Dictionary) -> Dictionary:
	var node: MeshInstance3D = l.node
	var t := node.global_transform
	var out := t.basis.x * (1.0 if l.side == "R" else -1.0)
	return {"what": l.what, "side": l.side, "tip": t * (node.mesh.get_meta("tip") as Vector3), "out": out, "axis": t.basis.z, "up": t.basis.y}


# ------------------------------------------------------------------------------------------------------- the meshes

func _material() -> StandardMaterial3D:
	if _paint.is_empty():
		var m := StandardMaterial3D.new()
		m.vertex_color_use_as_albedo = true
		m.vertex_color_is_srgb = false
		m.roughness = 0.62
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
		_paint.mat = m
	return _paint.mat


const PLASTIC := Color(0.020, 0.020, 0.022)
const KNOB := Color(0.030, 0.030, 0.032)
const PRINT := Color(0.55, 0.55, 0.55)

## Origin: on the axis of the wheel, behind its rim. x to the right of the driver, y up, z to him.
func _mesh(what: String, side: String, rods: bool, radius: float) -> ArrayMesh:
	var key := [what, side, rods, radius]
	if _meshes.has(key):
		return _meshes[key]
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var s := 1.0 if side == "R" else -1.0
	var from := 0.030
	var to := radius * (0.97 if rods else 0.93)
	var long := to - from
	var lift := 0.024 if rods else 0.028             # rises towards its end
	var tip: Vector3
	if rods:
		_bar(st, s, [[from, 0.0, 0.0, 0.0055, 0.0055], [from + long * 0.35, lift * 0.3, 0.004, 0.0045, 0.0045], [to - 0.042, lift * 0.8, 0.012, 0.0040, 0.0040]], 8, PLASTIC)
		_bar(st, s, [[to - 0.045, lift * 0.8, 0.012, 0.0055, 0.0055], [to - 0.040, lift * 0.82, 0.0125, 0.0085, 0.0085], [to - 0.008, lift, 0.014, 0.0095, 0.0095], [to - 0.002, lift, 0.014, 0.0075, 0.0075]], 10, KNOB)
		tip = Vector3(s * (to - 0.02), lift, 0.014)
		_icon(st, what, side, Vector3(s * (to - 0.023), lift, 0.0238), 0.0052)
	else:
		_bar(st, s, [[from, 0.0, 0.0, 0.0085, 0.0065], [from + long * 0.30, lift * 0.35, 0.003, 0.0090, 0.0055], [from + long * 0.65, lift * 0.8, 0.008, 0.0105, 0.0055],
			[to - 0.006, lift, 0.012, 0.0110, 0.0052], [to, lift, 0.012, 0.0085, 0.0035]], 12, PLASTIC)
		tip = Vector3(s * (to - 0.018), lift, 0.012)
		_icon(st, what, side, Vector3(s * (from + long * 0.80), lift * 0.93, 0.0162), 0.0062)
	var mesh := st.commit()
	mesh.set_meta("tip", tip)
	_meshes[key] = mesh
	return mesh


## A rod along x. rings: [x, y, z, half the height, half the depth]
static func _bar(st: SurfaceTool, s: float, rings: Array, sides: int, color: Color) -> void:
	var at := func(r: Array, e: int) -> Vector3:
		var a := TAU * e / sides
		return Vector3(s * r[0], r[1] + r[3] * cos(a), r[2] + r[4] * sin(a))
	var normal := func(r: Array, e: int) -> Vector3:
		var a := TAU * e / sides
		return Vector3(0.0, cos(a) / r[3], sin(a) / r[4]).normalized()
	for k in rings.size() - 1:
		for e in sides:
			for c: Array in [[k, e], [k + 1, e], [k + 1, e + 1], [k, e], [k + 1, e + 1], [k, e + 1]]:
				st.set_normal(normal.call(rings[c[0]], c[1]))
				st.set_color(color)
				st.add_vertex(at.call(rings[c[0]], c[1]))
	for e in sides:
		for p: Vector3 in [Vector3(s * rings[-1][0], rings[-1][1], rings[-1][2]), at.call(rings[-1], e), at.call(rings[-1], e + 1)]:
			st.set_normal(Vector3(s, 0, 0))
			st.set_color(color)
			st.add_vertex(p)


## The print on the side of the driver: a pane with a blade on it, or two arrows.
static func _icon(st: SurfaceTool, what: String, _side: String, at: Vector3, size: float) -> void:
	var tri := func(a: Vector2, b: Vector2, c: Vector2) -> void:
		for p: Vector2 in [a, b, c]:
			st.set_normal(Vector3(0, 0, 1))
			st.set_color(PRINT)
			st.add_vertex(at + Vector3(p.x, p.y, 0.0) * size)
	if what == "signals":
		for d: float in [-1.0, 1.0]:
			tri.call(Vector2(d * 1.0, 0.0), Vector2(d * 0.45, 0.55), Vector2(d * 0.45, -0.55))
			tri.call(Vector2(d * 0.45, 0.2), Vector2(d * 0.12, 0.2), Vector2(d * 0.45, -0.2))
			tri.call(Vector2(d * 0.12, 0.2), Vector2(d * 0.12, -0.2), Vector2(d * 0.45, -0.2))
		return
	var line := func(a: Vector2, b: Vector2, w: float) -> void:
		var n := (b - a).orthogonal().normalized() * w * 0.5
		tri.call(a + n, b + n, b - n)
		tri.call(a + n, b - n, a - n)
	for k in 6:
		for r: float in [1.0, 0.35]:
			var a := deg_to_rad(150.0 - 20.0 * k)
			var b := deg_to_rad(130.0 - 20.0 * k)
			line.call(Vector2(cos(a), sin(a) - 0.35) * r - Vector2(0, 0.35 * (1.0 - r)), Vector2(cos(b), sin(b) - 0.35) * r - Vector2(0, 0.35 * (1.0 - r)), 0.13)
	for d: float in [-1.0, 1.0]:
		var c := Vector2(cos(deg_to_rad(30.0)) * d, sin(deg_to_rad(30.0)))
		line.call(c * 0.35 - Vector2(0, 0.35), c - Vector2(0, 0.35), 0.13)
	line.call(Vector2(0.0, -0.55), Vector2(0.42, 0.42), 0.16)
