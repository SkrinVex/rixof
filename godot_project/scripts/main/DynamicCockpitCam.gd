extends RefCounted
## Dynamic first-person camera engine ("Динамическая" vs "Классическая" in Settings -> Camera).
##
## Drives natural head inertia (longitudinal / lateral / vertical G-forces with damped neck spring),
## steering & drift look-to-apex, subtle cornering roll, and speed-sensitive FOV in cockpit / driver-eyes view.
##
## Design guarantees:
##  - Completely disabled in Classic mode (returns zero offsets & zero FOV delta).
##  - Strictly clamped inside cabin bounds so the camera never clips roof, windshield, door, or headrest.
##  - Smoothly fades look-to-apex when the player manually looks around (e.g. leaning out the window).
##  - Zero snap on vehicle reset, teleport, pause, or slow-motion (tracks sim_dt and guards discontinuities).
##  - Yields cleanly (via caller weight `1.0 - fall_share`) when the driver goes limp or is ejected.

const MAX_POS_X := 0.052   # lateral cabin sway (m)
const MAX_POS_Y_UP := 0.032
const MAX_POS_Y_DN := -0.044
const MAX_POS_Z_FWD := 0.052
const MAX_POS_Z_BACK := -0.046

const MAX_LOOK_YAW := 0.44     # ~25 deg look-to-apex + drift gaze
const MAX_LOOK_PITCH := 0.060  # ~3.4 deg accel/brake pitch
const MAX_LOOK_ROLL := 0.068   # ~3.9 deg lateral head roll
const MAX_SPEED_FOV := 8.5     # +8.5 deg at high highway speed

var _has_prev := false
var _prev_actor := -1
var _prev_pos := Vector3.ZERO
var _prev_fwd := Vector3(-1.0, 0.0, 0.0)
var _prev_vel_world := Vector3.ZERO

# Filtered vehicle G-forces (in m/s^2, vehicle-local: x=right, y=up, z=forward)
var _g_lat := 0.0
var _g_long := 0.0
var _g_vert := 0.0

# Damped vertical neck spring for suspension jolts & curbs
var _vert_pos := 0.0
var _vert_vel := 0.0

# Current smoothed outputs
var pos_offset := Vector3.ZERO   # local (right, up, forward) meters
var yaw_offset := 0.0            # radians (+left, -right around head_up)
var pitch_offset := 0.0          # radians (+down, -up matching Main.gd look_pitch sign)
var roll_offset := 0.0           # radians around look axis
var fov_delta := 0.0             # degrees added to camera_fov_cockpit
var horizon_relax := 0.0         # 0..1 slight relaxation of rigid horizon lock for livelier chassis feel


func reset() -> void:
	_has_prev = false
	_prev_actor = -1
	_prev_pos = Vector3.ZERO
	_prev_fwd = Vector3(-1.0, 0.0, 0.0)
	_prev_vel_world = Vector3.ZERO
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


## Step dynamic first-person camera state for the current frame.
## `pos`: vehicle world position (e.g. orbit center / vehicle pos).
## `fwd`, `right`, `up`: orthonormal vehicle basis (right = fwd.cross(up)).
## `sim_dt`: simulation delta time (0 when physics paused -> holds current pose cleanly).
## `manual_yaw`: player's manual look-around yaw (radians).
## `upright_w`: 0..1 upright factor (0 during rollover/upside-down).
## `is_open_cockpit`: true on motorcycles/ATVs (rider leans slightly INTO corners).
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
		_prev_vel_world = Vector3.ZERO
		pos_offset = Vector3.ZERO
		yaw_offset = 0.0
		pitch_offset = 0.0
		roll_offset = 0.0
		fov_delta = 0.0
		horizon_relax = 0.0
		return

	# When paused (sim_dt <= 0), freeze pose cleanly without decaying or spiking
	if sim_dt <= 0.0001:
		return

	var dt := minf(sim_dt, 0.06)
	var disp := pos - _prev_pos
	# Guard against vehicle reset / teleport / replay seek jumps
	if disp.length_squared() > 25.0:
		reset()
		_has_prev = true
		_prev_actor = actor_idx
		_prev_pos = pos
		_prev_fwd = fwd
		return

	var vel_world := disp / dt
	var local_vel := Vector3(vel_world.dot(right), vel_world.dot(up), vel_world.dot(fwd))
	# World-space derivative automatically captures both linear accel/braking AND centripetal cornering G!
	var world_accel := (vel_world - _prev_vel_world) / dt
	var raw_accel := Vector3(world_accel.dot(right), world_accel.dot(up), world_accel.dot(fwd))
	# Clamp extreme single-frame collision spikes (crash handoff is handled by occupant physics/ragdoll)
	raw_accel.x = clampf(raw_accel.x, -28.0, 28.0)
	raw_accel.y = clampf(raw_accel.y, -28.0, 28.0)
	raw_accel.z = clampf(raw_accel.z, -28.0, 28.0)

	# Vehicle yaw rate (+left, -right around up)
	var dfwd := fwd - _prev_fwd
	var yaw_rate := clampf(-dfwd.dot(right) / dt, -3.5, 3.5)

	_prev_pos = pos
	_prev_fwd = fwd
	_prev_vel_world = vel_world

	# Smooth inertial G-force filters
	var a_g := 1.0 - exp(-9.0 * dt)
	_g_lat = lerpf(_g_lat, raw_accel.x, a_g)
	_g_long = lerpf(_g_long, raw_accel.z, a_g)
	_g_vert = lerpf(_g_vert, raw_accel.y, 1.0 - exp(-14.0 * dt))

	# 2nd-order spring-damper for vertical suspension jolts (road bumps / curbs / landings)
	var vert_impulse := clampf(-raw_accel.y * 0.0032, -0.04, 0.04)
	var stiffness := 135.0
	var damping := 18.5
	var spring_acc := (vert_impulse - _vert_pos) * stiffness - _vert_vel * damping
	_vert_vel += spring_acc * dt
	_vert_pos = clampf(_vert_pos + _vert_vel * dt, MAX_POS_Y_DN, MAX_POS_Y_UP)

	var fwd_speed := local_vel.z
	var abs_speed := vel_world.length()
	var driving_fwd := smoothstep(2.0, 8.0, fwd_speed) * upright_w

	# 1. Look-to-apex & drift counter-look (yaw)
	#  - Turn-in look from yaw_rate (+left, -right)
	#  - Drift/slip-angle look toward actual velocity vector (-atan2(local_vel.x, local_vel.z))
	var slip_angle := 0.0
	if fwd_speed > 2.2:
		slip_angle = -atan2(local_vel.x, maxf(fwd_speed, 3.5))
		slip_angle = clampf(slip_angle, -0.65, 0.65)
	var apex_yaw := clampf(yaw_rate * 0.24, -0.22, 0.22)
	var drift_yaw := clampf(slip_angle * 0.58, -0.34, 0.34)
	var manual_fade := 1.0 - smoothstep(0.25, 0.95, absf(manual_yaw))
	var target_yaw := clampf((apex_yaw + drift_yaw) * driving_fwd * manual_fade, -MAX_LOOK_YAW, MAX_LOOK_YAW)
	yaw_offset = lerpf(yaw_offset, target_yaw, 1.0 - exp(-7.5 * dt))

	# 2. G-force head translation inside cabin (strictly clamped to avoid clipping)
	# Accelerating (+g_long) pushes head BACK (-z); braking (-g_long) pushes head FORWARD (+z).
	# Cornering left (centripetal accel -x) pushes head RIGHT (+x); motorcycles counter-lean INTO corner.
	var lat_sign := 0.35 if is_open_cockpit else -1.0
	var target_pos := Vector3(
		clampf(_g_lat * 0.0042 * lat_sign * upright_w, -MAX_POS_X, MAX_POS_X),
		_vert_pos * upright_w,
		clampf(-_g_long * 0.0046 * upright_w, MAX_POS_Z_BACK, MAX_POS_Z_FWD)
	)
	# Gently fade positional sway when leaning out the window manually
	target_pos *= (1.0 - smoothstep(1.1, 1.8, absf(manual_yaw)))
	pos_offset = pos_offset.lerp(target_pos, 1.0 - exp(-11.0 * dt))

	# 3. Dynamic pitch (chin lifts under acceleration, dips under braking + subtle bump nod)
	# Main.gd pitch convention: +pitch looks DOWN, -pitch looks UP.
	var target_pitch := clampf((-_g_long * 0.0042 + _vert_vel * 0.09) * upright_w, -MAX_LOOK_PITCH, MAX_LOOK_PITCH)
	pitch_offset = lerpf(pitch_offset, target_pitch, 1.0 - exp(-10.0 * dt))

	# 4. Dynamic cornering roll (subtle natural head lean)
	var roll_sign := -0.85 if is_open_cockpit else 1.0
	var target_roll := clampf((_g_lat * 0.0052 + yaw_rate * 0.018) * roll_sign * upright_w, -MAX_LOOK_ROLL, MAX_LOOK_ROLL)
	roll_offset = lerpf(roll_offset, target_roll, 1.0 - exp(-8.0 * dt))

	# 5. Speed-sensitive FOV widening for highway weaving ("шашки") feel (40..220 km/h -> 0..+8.5 deg)
	var speed_kmh := abs_speed * 3.6
	var target_fov := smoothstep(40.0, 220.0, speed_kmh) * MAX_SPEED_FOV
	fov_delta = lerpf(fov_delta, target_fov, 1.0 - exp(-5.0 * dt))

	# 6. Slight horizon-lock relaxation (lets you feel road camber & chassis roll a bit more naturally)
	horizon_relax = lerpf(horizon_relax, 0.28 * upright_w, 1.0 - exp(-6.0 * dt))
