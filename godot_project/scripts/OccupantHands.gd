extends RefCounted
class_name OccupantHands
## Decides what each hand of a seated person holds and where that is now:
## worked lever -> fixed grip (handlebar) -> steering wheel -> knees.

const Rig := preload("OccupantRig.gd")
const LEVER_TIME := 0.15     # s from rest to full stroke
const TAKE_TIME := 0.28      # s for a hand to move from one control to another

var wheel := WheelHands.new()
var angle := 0.0             # shown angle of the wheel, degrees, + clockwise for the driver
var source := {"L": "", "R": ""}

var _seat := {}
var _forward := Vector3(-1, 0, 0)
var _up := Vector3.UP
var _levers := {"L": [], "R": []}
var _keys := PackedInt32Array()
var _return := 1.2
var _last_lever := {"L": null, "R": null}
var _lever_idle := {"L": INF, "R": INF}
var _gear := 0
var _gear_t := INF
var _from := {"L": Transform3D.IDENTITY, "R": Transform3D.IDENTITY}
var _take := {"L": 1.0, "R": 1.0}
var _last_angle := INF
var _hold_frame := {}
var _brake_side := 0.0       # 0 the right foot is on the gas, 1 on the brake
var _press := {"L": 0.0, "R": 0.0}


## occ: get_occupants_for(); seat: its entry for this person, or {} when the file has no section.
func setup(occ: Dictionary, seat: Dictionary) -> void:
	_seat = seat
	_forward = occ.get("forward", _forward)
	_up = occ.get("up", _up)
	wheel.setup(seat)
	_return = float(seat.get("lever_return", 1.2))
	var levers: Dictionary = seat.get("levers", {})
	for n: String in levers:
		var l: Dictionary = levers[n]
		var axes: Array = []
		for a: Dictionary in l.axes:
			axes.append({"def": a, "k": _keys.size(), "v": 0.0})
			_keys.append_array(PackedInt32Array([a.keys[0], a.keys[1]]))
		_levers[l.side].append({"name": n, "axes": axes, "prop": _prop_of(l, occ.get("lever_props", [])), "rest": null, "still": 0.0})


## The drawn lever worked by the same commands, or -1.
static func _prop_of(l: Dictionary, props: Array) -> int:
	for p: Dictionary in props:
		for a: Dictionary in l.axes:
			if not a.get("gear", false) and p.keys.has(a.keys[0]) and p.keys.has(a.keys[1]):
				return p.prop
	return -1


## Handlebars: where the part that carries the grip is now, vehicle file coordinates -> world.
func set_hold_frame(s: String, frame: Transform3D) -> void:
	_hold_frame[s] = frame


func command_keys() -> PackedInt32Array:
	return _keys


## frame: vehicle file coordinates -> world. prop: {"xf": transform of the shown wheel, "info": its measures} or {}.
## steer: -1..1 for a wheel described by hand. rig: receives the grips.
func update(dt: float, frame: Transform3D, prop: Dictionary, steer: float, values: PackedFloat32Array, gear: int, rig: OccupantRig, props: Array = []) -> void:
	var column: Variant = null
	if not bool(_seat.get("hands", "") == "knees"):
		column = _column(frame, prop, steer)
	if column != null:
		wheel.update(angle, dt)
	if gear != _gear:
		_gear = gear
		_gear_t = 0.0
	_gear_t += dt

	rig.twist = 0.0
	if _seat.get("hold", {}).size() == 2:      # shoulders follow the handlebar
		var across := frame.affine_inverse().basis * (_hold_point("L", frame) - _hold_point("R", frame))
		rig.twist = clampf(_forward.cross(-_up).signed_angle_to(across.slide(_up), _up) * 0.5, -0.35, 0.35)
	for s: String in ["L", "R"]:
		_watch_props(s, dt, frame, props)
		var want := ""
		var target: Variant = Rig.KNEES
		var curl := 0.25
		var lever: Variant = _lever(s, dt, values, column != null)
		if lever != null:
			want = "lever " + str(lever.name)
			target = _lever_grip(lever, s, frame)
			curl = 0.95
		elif _seat.get("hold", {}).has(s):
			want = "hold"
			target = _hold_grip(_seat.hold[s], s, frame)
			curl = 0.95
		elif column != null:
			want = "wheel"
			target = wheel.grip(s, column)
			curl = wheel.curl(s)
		if want != source[s]:
			_take[s] = 1.0 if source[s] == "" and want == "" or rig.hand_position(s) == Transform3D.IDENTITY else 0.0
			_from[s] = frame.affine_inverse() * rig.hand_position(s)
			source[s] = want
		if _take[s] < 1.0:
			_take[s] = minf(1.0, _take[s] + dt / TAKE_TIME)
			var goal: Transform3D = rig.knee_grip(s) if target is StringName else target
			var t := smoothstep(0.0, 1.0, _take[s])
			target = (frame * _from[s]).orthonormalized().interpolate_with(goal.orthonormalized(), t)
			target.origin += frame.basis * _up * 0.05 * sin(PI * t)
			curl *= 0.4 + 0.6 * absf(2.0 * t - 1.0)
		rig.grips[s] = target
		rig.finger_curl[s] = curl


## Feet of the driver: the right one works gas and brake, the left one the clutch. The heel stands, the toe presses.
## stand: ankles in the world as the seat puts them. work: {gas, brake, clutch} 0..1.
func update_feet(dt: float, frame: Transform3D, stand: Dictionary, work: Dictionary, rig: OccupantRig) -> void:
	rig.feet = {}
	var pedals: Dictionary = _seat.get("pedals", {})
	if pedals.is_empty() and source.L != "wheel" and source.R != "wheel" or stand.is_empty():
		return
	var gas := clampf((float(work.get("gas", 0.0)) - 0.08) / 0.92, 0.0, 1.0)
	var brake := clampf(float(work.get("brake", 0.0)), 0.0, 1.0)
	var clutch := clampf(float(work.get("clutch", 0.0)), 0.0, 1.0)
	_brake_side = move_toward(_brake_side, 1.0 if brake > 0.03 and brake >= gas * 0.5 else 0.0, dt / 0.13)
	_press.R = lerpf(_press.R, brake * smoothstep(0.7, 1.0, _brake_side) if _brake_side > 0.5 else gas * (1.0 - _brake_side), 1.0 - exp(-dt * 20.0))
	_press.L = lerpf(_press.L, clutch if pedals.is_empty() or pedals.has("clutch") else 0.0, 1.0 - exp(-dt * 16.0))
	var right := _forward.cross(_up)
	var inv := frame.affine_inverse()
	for s: String in ["L", "R"]:
		var ankle: Vector3 = inv * (stand[s] as Vector3)
		var along := (_forward + _up * 0.22).normalized()
		if s == "R":
			var spot: Array = [_foot_on(ankle, pedals.get("gas"), along), _foot_on(ankle - right * 0.11 + _up * 0.02, pedals.get("brake"), along)]
			var t := smoothstep(0.0, 1.0, _brake_side)
			ankle = (spot[0][0] as Vector3).lerp(spot[1][0], t) + (_up * 0.03 - _forward * 0.03) * sin(PI * t)
			along = (spot[0][1] as Vector3).lerp(spot[1][1], t).normalized()
		elif pedals.has("clutch"):
			var spot: Array = _foot_on(ankle, pedals.clutch, along)
			var t := smoothstep(0.0, 0.25, _press.L)      # beside the pedal until it is needed
			ankle = ankle.lerp(spot[0], t)
			along = along.lerp(spot[1], t).normalized()
		var p: float = _press[s]
		along = along.rotated(right, -deg_to_rad(17.0) * p)
		rig.feet[s] = [frame * (ankle + _forward * (0.05 if _seat.has("pedals") else 0.02) * p), frame.basis * along]


## Where the ankle stands and how the foot points when its ball is on the pedal.
func _foot_on(ankle: Vector3, pedal: Variant, along: Vector3) -> Array:
	if pedal == null:
		return [ankle, along]
	var right := _forward.cross(_up)
	var beside: Vector3 = ankle + right * ((pedal as Vector3) - ankle).dot(right)
	var way := ((pedal as Vector3) - beside).normalized()
	return [pedal - way * 0.14, way]


## Rim centre with axes: +Z to the driver, +Y to 12 o'clock. Also reads the angle. null = no wheel to hold.
func _column(frame: Transform3D, prop: Dictionary, steer: float) -> Variant:
	var w: Variant = _seat.get("wheel")
	if w is Dictionary and w.has("center"):
		var back := (-_forward).rotated(_up, deg_to_rad(float(_seat.get("yaw", 0.0))))
		var tilt := deg_to_rad(w.tilt)
		var z := back * cos(tilt) + _up * sin(tilt)
		var y := _up * cos(tilt) - back * sin(tilt)
		wheel.radius = w.radius
		angle = -steer * float(w.turn) * 0.5
		return Transform3D((frame.basis * Basis(y.cross(z), y, z)).orthonormalized(), frame * w.center)
	if prop.is_empty() or (not _seat.is_empty() and w == null):
		return null
	var info: Dictionary = prop.info
	var xf: Transform3D = prop.xf
	var axis: Vector3 = (xf.basis * info.axis).normalized()
	var rest: Vector3 = (frame.basis * info.up_rest).slide(axis).normalized()
	var shown: float = -rest.signed_angle_to(xf.basis * info.up, axis)
	# The mark on the wheel tells the angle within one turn; whole turns are counted.
	angle = rad_to_deg(shown) if _last_angle == INF else _last_angle + rad_to_deg(wrapf(shown - deg_to_rad(_last_angle), -PI, PI))
	_last_angle = angle
	var r: Variant = w.get("radius") if w is Dictionary else null
	wheel.radius = float(r) if r != null else float(info.radius)
	wheel.hold_curl = remap(clampf(float(info.get("thickness", 0.0)), 0.025, 0.05), 0.025, 0.05, 1.0, 0.72)
	return Transform3D(Basis(rest.cross(axis), rest, axis), xf * info.center)


## The lever this hand is on, or null. Moves all levers of the hand.
func _lever(s: String, dt: float, values: PackedFloat32Array, has_wheel: bool) -> Variant:
	if _levers[s].is_empty():
		return null
	_lever_idle[s] += dt
	for l: Dictionary in _levers[s]:
		for a: Dictionary in l.axes:
			var v := 0.0
			if a.def.get("gear", false):
				v = (1.0 if absi(_gear) % 2 == 1 else -1.0) if _gear != 0 else 0.0
				if _gear_t < 0.35:
					_last_lever[s] = l
					_lever_idle[s] = 0.0
			elif values.size() > a.k + 1:
				v = (1.0 if values[a.k] > 0.05 else 0.0) - (1.0 if values[a.k + 1] > 0.05 else 0.0)
				if v != 0.0:
					_last_lever[s] = l
					_lever_idle[s] = 0.0
			a.v = move_toward(a.v, v, dt / LEVER_TIME)
	if has_wheel or _seat.get("hands") == "knees":
		var gear_only: bool = _last_lever[s] != null and _last_lever[s].axes.all(func(a: Dictionary) -> bool: return a.def.get("gear", false))
		return _last_lever[s] if _lever_idle[s] < (0.25 if gear_only else _return) else null
	return _last_lever[s] if _last_lever[s] != null else _levers[s][0]


## A drawn lever leads the hand: remember where it stands at rest, then read how far it went.
func _watch_props(s: String, dt: float, frame: Transform3D, props: Array) -> void:
	for l: Dictionary in _levers[s]:
		var mi: Node3D = props[l.prop] if l.prop >= 0 and l.prop < props.size() and is_instance_valid(props[l.prop]) else null
		if mi == null:
			l.now = null
			continue
		var at := (frame.affine_inverse() * mi.global_transform).orthonormalized()
		l.still = l.still + dt if l.axes.all(func(a: Dictionary) -> bool: return a.v == 0.0) else 0.0
		if l.still > 0.6 or l.rest == null and l.still > 0.0:
			l.rest = at
			l.now = Basis.IDENTITY
		elif l.rest != null:
			var turn: Basis = at.basis * l.rest.basis.inverse()
			l.now = (l.now as Basis).slerp(turn.orthonormalized(), 1.0 - exp(-dt * 22.0)) if l.get("now") is Basis else turn


func _lever_grip(l: Dictionary, s: String, frame: Transform3D) -> Transform3D:
	var d: Dictionary = l.axes[0].def
	var turn := Basis.IDENTITY
	if l.get("now") is Basis:
		turn = l.now
	else:
		for a: Dictionary in l.axes:
			turn = turn * Basis((a.def.axis as Vector3).normalized(), deg_to_rad(a.def.deg) * a.v)
	var stick: Vector3 = turn * ((d.knob as Vector3) - d.pivot)
	var side := _forward.cross(_up) * (1.0 if s == "L" else -1.0)      # towards the other hand
	var down := -stick.normalized() if stick.length() > 0.02 else -_up
	return Rig.hand_frame(frame * ((d.pivot as Vector3) + stick), frame.basis * (_forward + side * 0.35).slide(down), frame.basis * down, s)


func _hold_point(s: String, frame: Transform3D) -> Vector3:
	return (_hold_frame.get(s, frame) as Transform3D) * (_seat.hold[s].point as Vector3)


func _hold_grip(h: Dictionary, s: String, frame: Transform3D) -> Transform3D:
	var f: Transform3D = _hold_frame.get(s, frame)     # rides on its own nodes when they are known
	var reach: Vector3 = h.reach
	var palm := (-_up).slide(reach.normalized())
	return Rig.hand_frame(f * (h.point as Vector3), f.basis * reach, f.basis * palm, s)
