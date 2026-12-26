extends OccupantRig
class_name WalkerRig
## A person on foot, of any skin of the drivers: stands, walks, runs, backs off, turns on the spot, jumps, lands.
## The steps come from the speed over the ground, so the feet do not slide; both the own player (step) and other
## players (push_network_pose, moved in _process) use it.

const HEIGHT_HUMAN := 1.0          # on foot people have their real height; in a seat they are drawn a little smaller
const HEIGHT_DUMMY := 0.96
const HIDE := 220.0                # m from the camera
const ANKLE := 0.095               # height of the ankle above the sole

var ground := Callable()           # (x, z) -> height of the surface, for feet on a slope
var view_camera: Camera3D = null
var first_person := false          # the camera is in the head: the body stays a little behind it

var _phase := 0.0                  # of a whole cycle, two steps
var _speed := 0.0                  # shown speed, smoothed
var _back := 1.0                   # +1 forwards, -1 backwards
var _body_yaw := 0.0
var _view_yaw := 0.0
var _turn := 0.0                   # 0..1 steps on the spot
var _air := 0.0
var _air_time := 0.0
var _land := 0.0                   # crouch after a landing
var _idle := randf() * TAU
var _slope := {"L": 0.0, "R": 0.0}
var _slope_goal := {"L": 0.0, "R": 0.0}
var _slope_t := 0.0
var _y := 0.0                      # smoothed height, steps and kerbs do not jerk the body
var _fresh := true

var _net := false
var _net_pos := Vector3.ZERO
var _net_yaw := 0.0
var _net_vel := Vector3.ZERO
var _net_grounded := true
var _net_age := 0.0


func _build_rig() -> void:
	super()
	set_process(_net)
	if _skel == null:
		return
	body_scale = HEIGHT_HUMAN if is_human else HEIGHT_DUMMY
	for mi: MeshInstance3D in find_children("*", "MeshInstance3D", true, false):
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON


# ---------------------------------------------------------------- other players

func push_network_pose(pos: Vector3, yaw: float, vel: Vector3, grounded: bool) -> void:
	if not _net or global_position.distance_to(pos) > 12.0:
		_net = true
		_fresh = true
		global_position = pos
		_view_yaw = yaw
		set_process(true)
	_net_pos = pos
	_net_yaw = yaw
	_net_vel = vel
	_net_grounded = grounded
	_net_age = 0.0


func _process(delta: float) -> void:
	if not _net or not visible:
		return
	_net_age += delta
	# Ahead of the last message by its age, not for long: the connection may be gone.
	var goal := _net_pos + _net_vel * minf(_net_age, 0.25)
	var pos := global_position.lerp(goal, 1.0 - exp(-14.0 * delta))
	var vel := _net_vel if _net_age < 0.6 else Vector3.ZERO
	step(delta, pos, lerp_angle(_view_yaw, _net_yaw, 1.0 - exp(-14.0 * delta)), vel, _net_grounded or _net_age > 1.5)


# ---------------------------------------------------------------- the pose

## pos: the soles. yaw: where the person looks, 0 = -Z. vel: over the ground, m/s.
func step(dt: float, pos: Vector3, yaw: float, vel: Vector3, grounded: bool) -> void:
	global_position = pos
	_view_yaw = yaw
	var flat := Vector3(vel.x, 0.0, vel.z)
	var v := flat.length()
	var look := Vector3(-sin(yaw), 0.0, -cos(yaw))
	if _fresh:
		_fresh = false
		_body_yaw = yaw
		_speed = v
		_y = pos.y
	_speed = lerpf(_speed, v, 1.0 - exp(-10.0 * dt))

	# The body goes where the feet go; backwards when that is away from the view.
	var goal := yaw
	if v > 0.4:
		var dir := flat / v
		var back := look.dot(dir) < (-0.35 if _back > 0.0 else -0.15)
		_back = -1.0 if back else 1.0
		goal = yaw + clampf(angle_difference(yaw, atan2(-dir.x * _back, -dir.z * _back)), -1.45, 1.45)
	var off := angle_difference(_body_yaw, goal)
	var turning := v <= 0.4 and absf(off) > (0.12 if _turn > 0.1 else 0.8)
	if v > 0.4:
		_body_yaw = lerp_angle(_body_yaw, goal, 1.0 - exp(-9.0 * dt))
	elif turning:
		_body_yaw += clampf(off, -4.5 * dt, 4.5 * dt)
	elif absf(off) > 1.2:
		_body_yaw += off - signf(off) * 1.2
	_turn = move_toward(_turn, 1.0 if turning else 0.0, dt * 5.0)

	if grounded:
		if _air_time > 0.25:
			_land = clampf(_air_time * 1.1, 0.25, 1.0)
		_air_time = 0.0
	else:
		_air_time += dt
	_air = move_toward(_air, 1.0 if _air_time > 0.09 else 0.0, dt * 7.0)      # a bump of the road is not a jump
	_land = move_toward(_land, 0.0, dt * 2.6)
	_idle += dt
	_y = pos.y if not grounded or absf(_y - pos.y) > 0.6 else lerpf(_y, pos.y, 1.0 - exp(-18.0 * dt))

	if _skel == null or not visible or (view_camera != null and not first_person and view_camera.global_position.distance_to(pos) > HIDE):
		if _model_root != null:
			_model_root.visible = false
		return
	_model_root.visible = true
	_feel_ground(dt, pos, grounded)
	_pose(dt)
	if is_human:
		blink(dt)


static func stride(v: float) -> float:
	return 0.72 + 0.47 * v      # m per two steps: 1.4 at a stroll, 2.5 jogging, 3.9 sprinting


func _feel_ground(dt: float, pos: Vector3, grounded: bool) -> void:
	_slope_t -= dt
	if _slope_t <= 0.0:
		_slope_t = 0.08
		var side := Vector3(cos(_body_yaw), 0.0, -sin(_body_yaw)) * 0.11
		var ahead := Vector3(-sin(_body_yaw), 0.0, -cos(_body_yaw)) * 0.12
		var ok := grounded and ground.is_valid()
		if ok:      # on a roof or a bridge the ground below says nothing about the feet
			var here := float(ground.call(pos.x, pos.z, pos.y + 0.75))
			ok = is_nan(here) or absf(here - pos.y) < 0.25      # nan: cannot be read right now, keep the last one
		for s: String in ["L", "R"]:
			var at := pos - side * (1.0 if s == "L" else -1.0) + ahead * 0.5
			var h := float(ground.call(at.x, at.z, pos.y + 0.75)) - pos.y if ok else 0.0
			if not is_nan(h):
				_slope_goal[s] = h if absf(h) < 0.35 else 0.0
	for s: String in ["L", "R"]:
		_slope[s] = lerpf(_slope[s], _slope_goal[s], 1.0 - exp(-12.0 * dt))


func _pose(dt: float) -> void:
	var v := _speed
	var run := smoothstep(2.3, 3.8, v)
	var move := smoothstep(0.05, 0.9, v)
	var steps := maxf(move, _turn * 0.55)
	if steps > 0.01:
		_phase = fposmod(_phase + dt * (maxf(v, 0.05) / stride(v) if v > 0.4 else 1.1) * _back, 1.0)
	var duty := lerpf(0.60, 0.36, run)                 # part of the cycle a foot is on the ground
	var reach := stride(v) * duty * 0.5 * move         # the foot goes from +reach to -reach under the body
	var lean := deg_to_rad(lerpf(2.0, 9.0, run) * move * _back) * (0.35 if first_person else 1.0)
	var legs_len: float = _skel.get_bone_rest(_bone["shin.L"]).origin.length() + _skel.get_bone_rest(_bone["foot.L"]).origin.length()

	# The root: skeleton space is +Z ahead, +X to the left.
	var crouch := 0.17 * sin(PI * minf(_land, 1.0)) if _land > 0.0 else 0.0
	var bob := cos(TAU * 2.0 * (_phase - duty * 0.5)) * lerpf(0.016, -0.034, run) * steps
	var low: float = minf(_slope.L, _slope.R)
	var sway := cos(TAU * (_phase - duty * 0.5)) * 0.022 * steps * (1.0 - run * 0.6)
	var sink := lerpf(0.018, 0.06, run) * move + 0.012 + crouch
	var b := _orient_model_basis(Vector3(-sin(_body_yaw), 0.0, -cos(_body_yaw)), Vector3.UP)
	var root := Vector3(global_position.x, _y, global_position.z)
	if first_person:
		root -= b.z * (0.13 + 0.06 * run)
	_model_root.global_transform = Transform3D(b.scaled(Vector3.ONE * body_scale), root)
	_skel.reset_bone_poses()
	var hips: int = _bone["hips"]
	var hips_rest := _skel.get_bone_rest(hips)
	var parent := _skel.get_bone_global_pose(_skel.get_bone_parent(hips))      # turned, so everything goes through it
	var home := parent * hips_rest.origin
	var hips_at := home + Vector3(sway, bob - sink + low / body_scale, 0.0)
	_skel.set_bone_pose_position(hips, parent.affine_inverse() * hips_at)
	var swing := cos(TAU * _phase)                              # +1: the left foot is ahead
	var twist_hips := -swing * lerpf(0.10, 0.16, run) * move
	var hips_basis := (parent.basis * hips_rest.basis).orthonormalized()
	_set_global(hips, Basis(Vector3.UP, twist_hips) * Basis(Vector3.RIGHT, lean * 0.5) * hips_basis)

	# Back, neck, head: the shoulders turn against the hips, the head keeps looking at the view.
	var breath := sin(_idle * 1.7) * 0.008 * (1.0 - move)
	var head_yaw := clampf(angle_difference(_body_yaw, _view_yaw), -1.2, 1.2)
	var chest_yaw := -twist_hips * 1.1 + head_yaw * 0.25
	var i := 0
	for n: String in ["spine.001", "spine.002", "spine.003"]:
		i += 1
		var part := _skel.get_bone_global_rest(_bone[n]).basis.orthonormalized()
		var bend := lean * (0.7 + 0.2 * i) + breath * i + crouch * 0.9
		_set_global(_bone[n], Basis(Vector3.UP, lerpf(twist_hips, chest_yaw, i / 3.0)) * Basis(Vector3.RIGHT, bend) * part)
	var hb := Basis(Vector3.UP, head_yaw * 0.8)
	_aim_bone_y(_bone["neck"], Basis(Vector3.UP, chest_yaw) * Vector3(0.0, 1.0, 0.10 + lean * 0.7), 1.0)
	_orient_bone_yz(_bone["head"], hb * Vector3(0.0, 1.0, 0.03), hb * Vector3(0.0, -0.03, 1.0))
	if not is_human and not _head_visible:
		_skel.set_bone_pose_scale(_b_head, Vector3.ONE * 0.001)
		_skel.set_bone_pose_scale(_b_neck, Vector3.ONE * 0.001)

	for s: String in ["L", "R"]:
		_leg(s, duty, reach, steps, run, legs_len)
		_arm(s, swing if s == "R" else -swing, move, run, chest_yaw, lean)


func _leg(s: String, duty: float, reach: float, steps: float, run: float, legs_len: float) -> void:
	var left := 1.0 if s == "L" else -1.0
	var p := fposmod(_phase + (0.0 if s == "L" else 0.5), 1.0)
	var hip := _skel.get_bone_global_pose(_bone["thigh." + s]).origin
	var z := 0.0
	var lift := 0.0
	var pitch := 0.0                      # of the sole, + toes down
	if p < duty:                          # on the ground: heel, sole, toes
		var t := p / duty
		z = lerpf(reach, -reach, t)
		pitch = lerpf(-0.34, 0.0, smoothstep(0.0, 0.16, t)) * (1.0 - run * 0.7) + 0.85 * smoothstep(0.62, 1.0, t)
		pitch *= smoothstep(0.0, 0.25, reach)
	else:                                 # in the air
		var t := (p - duty) / (1.0 - duty)
		z = lerpf(-reach, reach, smoothstep(0.0, 1.0, t))
		lift = sin(PI * pow(t, lerpf(0.85, 0.62, run))) * lerpf(0.085, 0.36, run) * steps
		pitch = lerpf(0.85, -0.34 * (1.0 - run * 0.7), smoothstep(0.0, 0.85, t)) * smoothstep(0.0, 0.25, reach)
	if pitch > 0.0:
		lift += sin(pitch) * 0.135        # the toes stay, the ankle rises
	elif pitch < 0.0:
		lift += sin(-pitch) * 0.05
	var stand := lerpf(0.105, 0.06, run * steps)
	var foot := Vector3(left * stand, ANKLE + lift + float(_slope[s]) / body_scale, z - 0.02 + (0.035 * left * (1.0 - steps)))
	if _air > 0.0:                        # one knee up, the other leg trails
		var tuck := Vector3(left * 0.10, hip.y - legs_len * (0.66 if s == "L" else 0.86), 0.16 if s == "L" else -0.20)
		foot = foot.lerp(tuck, _air)
		pitch = lerpf(pitch, 0.55, _air)
	_two_bone("thigh." + s, "shin." + s, "foot." + s, foot, Vector3(0.10 * left, 0.0, 1.0))
	# The bone of the foot points to the toes and down by about 31 degrees when the sole is flat.
	var flat := _skel.get_bone_global_rest(_bone["foot." + s]).basis.orthonormalized()
	var out := Basis(Vector3.UP, 0.13 * left * (1.0 - run * 0.7))
	_set_global(_bone["foot." + s], out * Basis(Vector3.RIGHT, pitch) * flat)
	if _bone.has("toe." + s) and pitch > 0.0 and _air < 0.5:
		var toe := _skel.get_bone_global_rest(_bone["toe." + s]).basis.orthonormalized()
		_set_global(_bone["toe." + s], out * Basis(Vector3.RIGHT, pitch * 0.35) * toe)


func _arm(s: String, swing: float, move: float, run: float, chest_yaw: float, lean: float) -> void:
	var left := 1.0 if s == "L" else -1.0
	var a := swing * lerpf(0.42, 0.72, run) * move - 0.05 + sin(_idle * 1.7) * 0.012 * (1.0 - move)    # + ahead
	var elbow := lerpf(0.22, 1.45, run) * move + 0.16 * (1.0 - move) + maxf(a, 0.0) * 0.55
	var out := lerpf(0.13, 0.20, run * move)
	if _air > 0.0:
		a = lerpf(a, 0.25 if s == "R" else -0.15, _air)
		out = lerpf(out, 0.62, _air)
		elbow = lerpf(elbow, 0.75, _air)
	var turn := Basis(Vector3.UP, chest_yaw)
	a -= lean * 0.3
	var upper := turn * Vector3(left * sin(out), -cos(out) * cos(a), sin(a) * cos(out))
	var fore := turn * Vector3(left * sin(out * lerpf(0.6, -0.9, run * move)), -cos(a + elbow), sin(a + elbow))
	_aim_bone_y(_bone["upper_arm." + s], upper)
	_aim_bone_y(_bone["forearm." + s], fore)
	_aim_bone_y(_bone["hand." + s], fore + turn * Vector3(-left * 0.08, 0.0, 0.10), 1.0)
	_curl(s, lerpf(0.28, 0.75, run * move))


## Where the camera of the first person stands.
func eye_point() -> Vector3:
	return Vector3(global_position.x, _y, global_position.z) + Vector3.UP * (1.64 if is_human else 1.60)
