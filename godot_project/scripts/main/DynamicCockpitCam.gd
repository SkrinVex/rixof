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

# Dedicated motorcycle / pitbike rider helmet dynamics (Ride / MX Bikes / MotoGP feel)
const BIKE_MAX_POS_X := 0.115
const BIKE_MAX_POS_Y_UP := 0.065
const BIKE_MAX_POS_Y_DN := -0.085
const BIKE_MAX_POS_Z_FWD := 0.085
const BIKE_MAX_POS_Z_BACK := -0.105
const BIKE_BASE_PULLBACK := -0.15  # natural seated helmet distance behind handlebars/gauges
const BIKE_BASE_LIFT := 0.055      # slightly higher natural eye line over mirrors/tank
const BIKE_BASE_FOV := 7.5         # natural wider helmet-visor FOV
const BIKE_MAX_SPEED_FOV := 12.5
const BIKE_MAX_LOOK_YAW := 0.62    # ~35 deg lean-into-corner apex gaze
const BIKE_MAX_LOOK_PITCH := 0.11
const BIKE_MAX_LOOK_ROLL := 0.22   # tactile ~12.5 deg dynamic bank while keeping horizon readable

var _has_prev := false
var _prev_actor := -1
var _prev_pos := Vector3.ZERO
var _prev_fwd := Vector3(-1.0, 0.0, 0.0)
var _has_prev_clock := false
var _prev_sim_clock := 0.0
var _smooth_vel := Vector3.ZERO
var _prev_smooth_vel := Vector3.ZERO
var _smooth_yaw_rate := 0.0
var _gaze := 0.0
var _seated := false
var view_axes := Basis.IDENTITY
var eye_local := Vector3.ZERO
var head_tilt := Vector2.ZERO

# Filtered vehicle G-forces (in m/s^2, vehicle-local: x=right, y=up, z=forward)
var _g_lat := 0.0
var _g_long := 0.0
var _g_vert := 0.0

# Plush critically-damped vertical neck spring for suspension jolts & curbs
var _vert_pos := 0.0
var _vert_vel := 0.0
var _bike_roll_smooth := 0.0
var _bike_bob_phase := 0.0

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
	_has_prev_clock = false
	_prev_sim_clock = 0.0
	_smooth_vel = Vector3.ZERO
	_prev_smooth_vel = Vector3.ZERO
	_smooth_yaw_rate = 0.0
	_gaze = 0.0
	_seated = false
	eye_local = Vector3.ZERO
	head_tilt = Vector2.ZERO
	_g_lat = 0.0
	_g_long = 0.0
	_g_vert = 0.0
	_vert_pos = 0.0
	_vert_vel = 0.0
	_bike_roll_smooth = 0.0
	_bike_bob_phase = 0.0
	pos_offset = Vector3.ZERO
	yaw_offset = 0.0
	pitch_offset = 0.0
	roll_offset = 0.0
	fov_delta = 0.0
	horizon_relax = 0.0


# Filter only motion relative to the seat. Filtering world positions would
# drag the camera through the headrest during a fast turn or a teleport.
func stabilize_head(cabin: Basis, eye: Vector3, tilt: Vector2, dt: float, fallen: bool) -> void:
	if fallen or not _seated or eye.distance_squared_to(eye_local) > 0.25:
		_seated = not fallen
		view_axes = cabin
		eye_local = eye
		head_tilt = tilt
		return
	# Predict the cabin's turn before filtering the soft-body camera nodes.
	# This removes vibration without a steady heading lag in a tight donut.
	var prediction := view_axes.rotated(Vector3.UP, _smooth_yaw_rate * minf(dt, 0.06))
	view_axes = prediction.slerp(cabin, 1.0 - exp(-16.0 * dt)).orthonormalized()
	eye_local = eye_local.lerp(eye, 1.0 - exp(-13.0 * dt))
	head_tilt = head_tilt.lerp(tilt, 1.0 - exp(-9.0 * dt))


func update(
	actor_idx: int,
	pos: Vector3,
	fwd: Vector3,
	right: Vector3,
	up: Vector3,
	sim_dt: float,
	manual_yaw: float,
	upright_w: float,
	is_open_cockpit: bool,
	native_vel: Vector3 = Vector3.INF,
	phys_dt: float = -1.0,
	sim_clock: float = -1.0
) -> void:
	var has_native_vel := native_vel.is_finite()
	if not _has_prev or actor_idx != _prev_actor or pos.distance_squared_to(_prev_pos) > 25.0:
		reset()
		_has_prev = true
		_prev_actor = actor_idx
		_prev_pos = pos
		_prev_fwd = fwd
		if has_native_vel:
			_smooth_vel = native_vel
			_prev_smooth_vel = native_vel
		if sim_clock >= 0.0:
			_has_prev_clock = true
			_prev_sim_clock = sim_clock
		return

	if sim_dt <= 0.0001:
		return

	var dt := minf(sim_dt, 0.06)
	var step_dt := dt
	var physics_advanced := true
	if sim_clock >= 0.0:
		if _has_prev_clock:
			var clock_delta := sim_clock - _prev_sim_clock
			if clock_delta > 0.00005:
				step_dt = clampf(clock_delta, 0.002, 0.08)
				_prev_sim_clock = sim_clock
			elif clock_delta < -0.5:
				_prev_sim_clock = sim_clock
				physics_advanced = false
			else:
				physics_advanced = false
		else:
			_has_prev_clock = true
			_prev_sim_clock = sim_clock
			if phys_dt > 0.00005:
				step_dt = clampf(phys_dt, 0.002, 0.08)
	elif phys_dt > 0.00005:
		step_dt = clampf(phys_dt, 0.002, 0.08)

	if physics_advanced:
		# Prefer exact 2000 Hz C++ chassis velocity when available so async physics frame-time
		# jitter (e.g. 22-28 FPS at 250 km/h) NEVER creates false (disp / render_dt) longitudinal G spikes!
		var raw_vel := native_vel if has_native_vel else ((pos - _prev_pos) / step_dt)
		var a_vel := 1.0 - exp(-11.0 * step_dt)
		_smooth_vel = _smooth_vel.lerp(raw_vel, a_vel)

		var dfwd := fwd - _prev_fwd
		var raw_yaw_rate := clampf(-dfwd.dot(right) / step_dt, -3.5, 3.5)
		_smooth_yaw_rate = lerpf(_smooth_yaw_rate, raw_yaw_rate, 1.0 - exp(-9.5 * step_dt))

		# World-space acceleration from filtered velocity over TRUE physics step_dt
		var world_accel := (_smooth_vel - _prev_smooth_vel) / step_dt
		var raw_accel := Vector3(world_accel.dot(right), world_accel.dot(up), world_accel.dot(fwd))
		raw_accel.x = clampf(raw_accel.x, -26.0, 26.0)
		raw_accel.y = clampf(raw_accel.y, -24.0, 24.0)
		raw_accel.z = clampf(raw_accel.z, -26.0, 26.0)

		_prev_pos = pos
		_prev_fwd = fwd
		_prev_smooth_vel = _smooth_vel

		# Smooth inertial G-force filters (soft deadband on tiny cruise micro-chatter along Z)
		var a_g := 1.0 - exp(-7.0 * step_dt)
		var long_in := raw_accel.z
		if absf(long_in) < 0.30:
			long_in *= absf(long_in) / 0.30
		_g_lat = lerpf(_g_lat, raw_accel.x, a_g)
		_g_long = lerpf(_g_long, long_in, 1.0 - exp(-5.4 * step_dt))
		_g_vert = lerpf(_g_vert, raw_accel.y, 1.0 - exp(-10.0 * step_dt))

	# Plush critically-damped vertical spring for bumps (never jittery).
	# Motorcycles use a softer, longer-travel human-spine/knees spring so fork & bars visibly work underneath!
	var vert_impulse := clampf(-_g_vert * (0.0054 if is_open_cockpit else 0.0026),
		BIKE_MAX_POS_Y_DN if is_open_cockpit else -0.036,
		BIKE_MAX_POS_Y_UP if is_open_cockpit else 0.030)
	var k_spring := 44.0 if is_open_cockpit else 78.0
	var k_damp := 10.8 if is_open_cockpit else 16.5
	var spring_acc := (vert_impulse - _vert_pos) * k_spring - _vert_vel * k_damp
	_vert_vel += spring_acc * dt
	_vert_pos = clampf(_vert_pos + _vert_vel * dt,
		BIKE_MAX_POS_Y_DN if is_open_cockpit else MAX_POS_Y_DN,
		BIKE_MAX_POS_Y_UP if is_open_cockpit else MAX_POS_Y_UP)

	var local_vel := Vector3(_smooth_vel.dot(right), _smooth_vel.dot(up), _smooth_vel.dot(fwd))
	var horiz_speed := Vector2(local_vel.x, local_vel.z).length()
	var abs_speed := _smooth_vel.length()
	var manual_fade := 1.0 - smoothstep(0.25, 0.95, absf(manual_yaw))

	if is_open_cockpit:
		# ---- Dedicated Motorcycle / Pitbike Rider Helmet Dynamics ----
		var raw_bike_roll := atan2(right.y, maxf(up.y, 0.15))
		_bike_roll_smooth = lerpf(_bike_roll_smooth, raw_bike_roll, 1.0 - exp(-8.5 * dt))

		# Subtle organic road-feel bob as speed picks up (damps to 0 when stopped)
		var speed_kmh_b := abs_speed * 3.6
		var move_w := smoothstep(4.0, 28.0, speed_kmh_b)
		_bike_bob_phase = fmod(_bike_bob_phase + dt * clampf(4.8 + abs_speed * 0.22, 4.8, 12.5), TAU)
		var road_bob := sin(_bike_bob_phase) * 0.0075 * move_w * upright_w
		var lat_sway := cos(_bike_bob_phase * 0.5) * 0.006 * move_w * upright_w

		# 1. Rider looks smoothly into the corner apex (driven by lean angle + yaw rate + rear-wheel powerslide)
		var forward_share_b := local_vel.z / maxf(horiz_speed, 1.0)
		var speed_w_b := smoothstep(1.2, 4.5, horiz_speed) * smoothstep(-0.6, -0.1, forward_share_b)
		var slip_b := -atan2(local_vel.x, maxf(local_vel.z, 1.0))
		var target_yaw_b := clampf(-_bike_roll_smooth * 0.52 + _smooth_yaw_rate * 0.28 + slip_b * 0.58, -BIKE_MAX_LOOK_YAW, BIKE_MAX_LOOK_YAW)
		_gaze = lerpf(_gaze, target_yaw_b * speed_w_b * upright_w * manual_fade, 1.0 - exp(-10.0 * dt))
		yaw_offset = lerpf(yaw_offset, _gaze, 1.0 - exp(-7.5 * dt))

		# 2. Natural seated pullback + leaning torso slightly inside the corner + plush bump/accel/brake shift
		var lean_shift_x := clampf((-_bike_roll_smooth * 0.18 + _g_lat * 0.0042) * upright_w + lat_sway, -BIKE_MAX_POS_X, BIKE_MAX_POS_X)
		var long_shift_z := clampf(-_g_long * 0.0082 * upright_w, BIKE_MAX_POS_Z_BACK, BIKE_MAX_POS_Z_FWD)
		var look_fade := 1.0 - smoothstep(1.2, 2.0, absf(manual_yaw))
		var target_pos_b := Vector3(
			lean_shift_x * look_fade,
			BIKE_BASE_LIFT * upright_w + (_vert_pos + road_bob) * upright_w,
			BIKE_BASE_PULLBACK * upright_w + long_shift_z * look_fade
		)
		pos_offset = pos_offset.lerp(target_pos_b, 1.0 - exp(-7.8 * dt))

		# 3. Expressive accel/brake/bump head nod (feels alive on jumps, wheelies, and hard front braking!)
		var target_pitch_b := clampf((-_g_long * 0.0072 + _vert_vel * 0.13) * upright_w, -BIKE_MAX_LOOK_PITCH, BIKE_MAX_LOOK_PITCH)
		pitch_offset = lerpf(pitch_offset, target_pitch_b, 1.0 - exp(-6.8 * dt))

		# 4. Exhilarating partial horizon bank (bike leans strongly, helmet stabilizes ~65-72% toward horizon)
		var target_roll_b := clampf((_bike_roll_smooth * 0.30 + _g_lat * 0.0055) * upright_w, -BIKE_MAX_LOOK_ROLL, BIKE_MAX_LOOK_ROLL)
		roll_offset = lerpf(roll_offset, target_roll_b, 1.0 - exp(-6.0 * dt))

		# 5. Wider natural helmet visor FOV + rush-of-wind speed widening (25..155 km/h)
		var target_fov_b := BIKE_BASE_FOV + smoothstep(25.0, 155.0, speed_kmh_b) * BIKE_MAX_SPEED_FOV
		fov_delta = lerpf(fov_delta, target_fov_b, 1.0 - exp(-5.0 * dt))

		# 6. Keep horizon comfortable & readable while banking through mountain switchbacks
		horizon_relax = lerpf(horizon_relax, 0.22 * upright_w, 1.0 - exp(-5.5 * dt))
		return

	# Fade toward reverse continuously, even as the car slides past 90 degrees.
	# In a donut the apex and the direction of travel point opposite ways.
	# Let the latter take over as sideslip builds, so the two don't cancel.
	var forward_share := local_vel.z / maxf(horiz_speed, 1.0)
	var speed_w := smoothstep(1.0, 3.8, horiz_speed) * smoothstep(-0.75, -0.15, forward_share)
	var slip_angle := -atan2(local_vel.x, maxf(local_vel.z, 1.0))
	var drift_w := smoothstep(0.14, 0.44, absf(slip_angle))
	var apex_yaw := clampf(_smooth_yaw_rate * 0.30, -0.40, 0.40) * (1.0 - drift_w)
	var target_yaw := clampf(slip_angle * 0.95 + apex_yaw, -MAX_LOOK_YAW, MAX_LOOK_YAW)
	_gaze = lerpf(_gaze, target_yaw * speed_w * upright_w * manual_fade, 1.0 - exp(-12.0 * dt))
	yaw_offset = lerpf(yaw_offset, _gaze, 1.0 - exp(-8.5 * dt))

	# 2. G-force head translation inside cabin (smooth, clamped cleanly inside walls/roof)
	var target_pos := Vector3(
		clampf(-_g_lat * 0.0046 * upright_w, -MAX_POS_X, MAX_POS_X),
		_vert_pos * upright_w,
		clampf(-_g_long * 0.0048 * upright_w, MAX_POS_Z_BACK, MAX_POS_Z_FWD)
	)
	target_pos *= (1.0 - smoothstep(1.1, 1.8, absf(manual_yaw)))
	pos_offset = pos_offset.lerp(target_pos, 1.0 - exp(-8.5 * dt))

	# 3. Dynamic accel/brake pitch (chin lifts under hard launch, dips under braking)
	var target_pitch := clampf((-_g_long * 0.0044 + _vert_vel * 0.06) * upright_w, -MAX_LOOK_PITCH, MAX_LOOK_PITCH)
	pitch_offset = lerpf(pitch_offset, target_pitch, 1.0 - exp(-7.5 * dt))

	# 4. Dynamic cornering roll (tactile, smooth, zero chatter)
	var target_roll := clampf((_g_lat * 0.0062 + _smooth_yaw_rate * 0.024) * upright_w, -MAX_LOOK_ROLL, MAX_LOOK_ROLL)
	roll_offset = lerpf(roll_offset, target_roll, 1.0 - exp(-6.2 * dt))

	# 5. Speed-sensitive FOV widening (35..210 km/h -> 0..+10.0 deg)
	var speed_kmh := abs_speed * 3.6
	var target_fov := smoothstep(35.0, 210.0, speed_kmh) * MAX_SPEED_FOV
	fov_delta = lerpf(fov_delta, target_fov, 1.0 - exp(-4.8 * dt))

	# 6. Slight horizon-lock relaxation for natural chassis feel
	horizon_relax = lerpf(horizon_relax, 0.34 * upright_w, 1.0 - exp(-5.5 * dt))
