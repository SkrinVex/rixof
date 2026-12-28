extends RefCounted
## Dynamic first-person camera engine ("Динамическая" vs "Классическая" in Settings -> Camera).
##
## Tuned for smooth, responsive drift-simulator feel (Assetto Corsa Neck FX / CarX / BeamNG style):
##  - Double-filtered velocity & angular-rate pipeline eliminates chassis micro-jitter during slides.
##  - Wide look-into-drift & apex tracking (up to ~53 deg) follows the real travel vector even in
##    tight low-speed donuts and deep-angle drifts, smoothly yielding when the player looks around.
##  - Plush, well-damped G-force head shift, cornering roll, bump absorption, and speed-sensitive FOV.
##  - Yields cleanly (via caller weight `1.0 - fall_share`) when the driver goes limp or is ejected.

const MAX_POS_X := 0.056     # lateral cabin sway (m)
const MAX_POS_Y_UP := 0.030
const MAX_POS_Y_DN := -0.042
const MAX_POS_Z_FWD := 0.054
const MAX_POS_Z_BACK := -0.048

const MAX_LOOK_YAW := 0.92   # ~53 deg wide look-into-drift + apex tracking!
const MAX_LOOK_PITCH := 0.062
const MAX_LOOK_ROLL := 0.085 # ~4.9 deg tactile cornering lean
const MAX_SPEED_FOV := 10.0  # +10 deg at highway speed

var _has_prev := false
var _prev_actor := -1
var _prev_pos := Vector3.ZERO
var _prev_fwd := Vector3(-1.0, 0.0, 0.0)
var _smooth_vel := Vector3.ZERO
var _prev_smooth_vel := Vector3.ZERO
var _smooth_yaw_rate := 0.0

# Filtered vehicle G-forces (in m/s^2, vehicle-local: x=right, y=up, z=forward)
var _g_lat := 0.0
var _g_long := 0.0
var _g_vert := 0.0

# Plush critically-damped vertical neck spring for suspension jolts & curbs
var _vert_pos := 0.0
var _vert_vel := 0.0

# Current smoothed outputs
var pos_offset := Vector3.ZERO   # local (right, up, forward) meters
var yaw_offset := 0.0            # radians (+left, -right around head_up)
var pitch_offset := 0.0          # radians (+down, -up matching Main.gd look_pitch sign)
var roll_offset := 0.0           # radians around look axis
var fov_delta := 0.0             # degrees added to camera_fov_cockpit
var horizon_relax := 0.0         # 0..1 slight relaxation of rigid horizon lock


func reset() -> void:
	_has_prev = false
	_prev_actor = -1
	_prev_pos = Vector3.ZERO
	_prev_fwd = Vector3(-1.0, 0.0, 0.0)
	_smooth_vel = Vector3.ZERO
	_prev_smooth_vel = Vector3.ZERO
	_smooth_yaw_rate = 0.0
	_g_lat = 0.0
	_g_long = 0.0
	_g_vert = 0.0
	_vert_pos = 0.0
	_vert_vel = 0.0
	pos_offset = Vector3.ZERO
	yaw_offset = 0.0
	pitch_offset = 0.0
	roll_offset = 0.0
	fov_delta = 0.0
	horizon_relax = 0.0


func update(
	actor_idx: int,
	pos: Vector3,
	fwd: Vector3,
	right: Vector3,
	up: Vector3,
	sim_dt: float,
	manual_yaw: float,
	upright_w: float,
	is_open_cockpit: bool
) -> void:
	if not _has_prev or actor_idx != _prev_actor:
		_has_prev = true
		_prev_actor = actor_idx
		_prev_pos = pos
		_prev_fwd = fwd
		_smooth_vel = Vector3.ZERO
		_prev_smooth_vel = Vector3.ZERO
		_smooth_yaw_rate = 0.0
		pos_offset = Vector3.ZERO
		yaw_offset = 0.0
		pitch_offset = 0.0
		roll_offset = 0.0
		fov_delta = 0.0
		horizon_relax = 0.0
		return

	if sim_dt <= 0.0001:
		return

	var dt := minf(sim_dt, 0.06)
	var disp := pos - _prev_pos
	if disp.length_squared() > 25.0:
		reset()
		_has_prev = true
		_prev_actor = actor_idx
		_prev_pos = pos
		_prev_fwd = fwd
		return

	# Pre-filter world velocity & yaw rate so soft-body chassis vibration NEVER causes twitch/jitter
	var raw_vel := disp / dt
	var a_vel := 1.0 - exp(-11.0 * dt)
	_smooth_vel = _smooth_vel.lerp(raw_vel, a_vel)

	var dfwd := fwd - _prev_fwd
	var raw_yaw_rate := clampf(-dfwd.dot(right) / dt, -3.5, 3.5)
	_smooth_yaw_rate = lerpf(_smooth_yaw_rate, raw_yaw_rate, 1.0 - exp(-9.5 * dt))

	# World-space acceleration from filtered velocity (smoothly captures both linear & centripetal G)
	var world_accel := (_smooth_vel - _prev_smooth_vel) / dt
	var raw_accel := Vector3(world_accel.dot(right), world_accel.dot(up), world_accel.dot(fwd))
	raw_accel.x = clampf(raw_accel.x, -26.0, 26.0)
	raw_accel.y = clampf(raw_accel.y, -24.0, 24.0)
	raw_accel.z = clampf(raw_accel.z, -26.0, 26.0)

	_prev_pos = pos
	_prev_fwd = fwd
	_prev_smooth_vel = _smooth_vel

	# Smooth inertial G-force filters
	var a_g := 1.0 - exp(-7.0 * dt)
	_g_lat = lerpf(_g_lat, raw_accel.x, a_g)
	_g_long = lerpf(_g_long, raw_accel.z, a_g)
	_g_vert = lerpf(_g_vert, raw_accel.y, 1.0 - exp(-10.0 * dt))

	# Plush critically-damped vertical spring for bumps (never jittery)
	var vert_impulse := clampf(-_g_vert * 0.0026, -0.036, 0.030)
	var spring_acc := (vert_impulse - _vert_pos) * 78.0 - _vert_vel * 16.5
	_vert_vel += spring_acc * dt
	_vert_pos = clampf(_vert_pos + _vert_vel * dt, MAX_POS_Y_DN, MAX_POS_Y_UP)

	var local_vel := Vector3(_smooth_vel.dot(right), _smooth_vel.dot(up), _smooth_vel.dot(fwd))
	var horiz_speed := Vector2(local_vel.x, local_vel.z).length()
	var abs_speed := _smooth_vel.length()

	# Engage drift/apex tracking smoothly starting from low donut speeds (1.4..5.5 m/s)
	var moving_fwd := smoothstep(-0.5, 1.8, local_vel.z)
	var speed_w := smoothstep(1.2, 5.2, horiz_speed) * upright_w * (0.35 + 0.65 * moving_fwd)

	# 1. Wide drift-simulator look-into-turn & travel-vector tracking (Assetto Corsa Neck FX style)
	#    - Drift slip gaze: looks directly toward the real velocity heading (up to +-45 deg)
	#    - Apex lead: turns head smoothly into the corner direction from yaw_rate (up to +-24 deg)
	var slip_angle := 0.0
	if horiz_speed > 1.2 and local_vel.z > -1.0:
		slip_angle = -atan2(local_vel.x, maxf(local_vel.z, 1.6))
		slip_angle = clampf(slip_angle, -1.05, 1.05)
	var drift_yaw := clampf(slip_angle * 0.88, -0.78, 0.78)
	var apex_yaw := clampf(_smooth_yaw_rate * 0.30, -0.40, 0.40)
	var manual_fade := 1.0 - smoothstep(0.25, 0.95, absf(manual_yaw))
	var target_yaw := clampf((drift_yaw + apex_yaw) * speed_w * manual_fade, -MAX_LOOK_YAW, MAX_LOOK_YAW)
	yaw_offset = lerpf(yaw_offset, target_yaw, 1.0 - exp(-6.8 * dt))

	# 2. G-force head translation inside cabin (smooth, clamped cleanly inside walls/roof)
	var lat_sign := 0.38 if is_open_cockpit else -1.0
	var target_pos := Vector3(
		clampf(_g_lat * 0.0046 * lat_sign * upright_w, -MAX_POS_X, MAX_POS_X),
		_vert_pos * upright_w,
		clampf(-_g_long * 0.0048 * upright_w, MAX_POS_Z_BACK, MAX_POS_Z_FWD)
	)
	target_pos *= (1.0 - smoothstep(1.1, 1.8, absf(manual_yaw)))
	pos_offset = pos_offset.lerp(target_pos, 1.0 - exp(-8.5 * dt))

	# 3. Dynamic accel/brake pitch (chin lifts under hard launch, dips under braking)
	var target_pitch := clampf((-_g_long * 0.0044 + _vert_vel * 0.06) * upright_w, -MAX_LOOK_PITCH, MAX_LOOK_PITCH)
	pitch_offset = lerpf(pitch_offset, target_pitch, 1.0 - exp(-7.5 * dt))

	# 4. Dynamic cornering roll (tactile, smooth, zero chatter)
	var roll_sign := -0.90 if is_open_cockpit else 1.0
	var target_roll := clampf((_g_lat * 0.0062 + _smooth_yaw_rate * 0.024) * roll_sign * upright_w, -MAX_LOOK_ROLL, MAX_LOOK_ROLL)
	roll_offset = lerpf(roll_offset, target_roll, 1.0 - exp(-6.2 * dt))

	# 5. Speed-sensitive FOV widening (35..210 km/h -> 0..+10.0 deg)
	var speed_kmh := abs_speed * 3.6
	var target_fov := smoothstep(35.0, 210.0, speed_kmh) * MAX_SPEED_FOV
	fov_delta = lerpf(fov_delta, target_fov, 1.0 - exp(-4.8 * dt))

	# 6. Slight horizon-lock relaxation for natural chassis feel
	horizon_relax = lerpf(horizon_relax, 0.34 * upright_w, 1.0 - exp(-5.5 * dt))
