extends Control
class_name TouchSteeringWheel

# Modern flat steering wheel styled identically to Rixof's pedal pads:
# matte slate-charcoal body + horizontal grey grip ribs (exact pedal palette),
# NO outer outline ring, seamless modern 3-spoke airbag hub.
# Batched into 1 SINGLE GPU draw call via RenderingServer.canvas_item_add_triangle_array!

var steer_value: float = 0.0 # -1.0 (full left) .. +1.0 (full right)
var visual_angle: float = 0.0 # radians, up to +/- 420 deg
var active: bool = false
var _last_angle: float = 0.0
var _last_pos: Vector2 = Vector2.ZERO
const MAX_WHEEL_RAD := deg_to_rad(420.0)
const RETURN_SPEED := 5.6

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE

func begin_touch(global_pos: Vector2) -> void:
	active = true
	_last_pos = global_pos
	var c := get_global_rect().get_center()
	var d := global_pos - c
	_last_angle = atan2(d.y, d.x) if d.length_squared() > 16.0 else 0.0
	queue_redraw()

func update_touch(global_pos: Vector2) -> void:
	if not active:
		begin_touch(global_pos)
		return
	var r := get_global_rect()
	var c := r.get_center()
	var rad := maxf(24.0, minf(r.size.x, r.size.y) * 0.45)
	var d := global_pos - c
	var dist := d.length()
	var delta_rad := 0.0

	if dist > rad * 0.28:
		var cur_ang := atan2(d.y, d.x)
		delta_rad = wrapf(cur_ang - _last_angle, -PI, PI)
		_last_angle = cur_ang
	else:
		delta_rad = ((global_pos.x - _last_pos.x) / rad) * 2.1
		_last_angle = atan2(d.y, d.x) if dist > 4.0 else _last_angle

	_last_pos = global_pos
	visual_angle = clampf(visual_angle + delta_rad, -MAX_WHEEL_RAD, MAX_WHEEL_RAD)
	var lin := clampf(visual_angle / MAX_WHEEL_RAD, -1.0, 1.0)
	steer_value = signf(lin) * pow(absf(lin), 1.18)
	queue_redraw()

func release_touch() -> void:
	active = false
	queue_redraw()

func step_return(delta: float) -> void:
	if active:
		return
	if absf(visual_angle) > 0.001 or absf(steer_value) > 0.001:
		visual_angle = move_toward(visual_angle, 0.0, MAX_WHEEL_RAD * RETURN_SPEED * delta)
		var lin := clampf(visual_angle / MAX_WHEEL_RAD, -1.0, 1.0)
		steer_value = signf(lin) * pow(absf(lin), 1.18)
		queue_redraw()

static func _push_rot_convex(
	verts: PackedVector2Array,
	cols: PackedColorArray,
	idxs: PackedInt32Array,
	c: Vector2,
	cs: float,
	sn: float,
	pts: Array,
	col: Color
) -> void:
	var n := pts.size()
	if n < 3:
		return
	var base := verts.size()
	for i in range(n):
		var p: Vector2 = pts[i]
		verts.append(c + Vector2(p.x * cs - p.y * sn, p.x * sn + p.y * cs))
		cols.append(col)
	for i in range(1, n - 1):
		idxs.append(base)
		idxs.append(base + i)
		idxs.append(base + i + 1)

static func _push_ring(
	verts: PackedVector2Array,
	cols: PackedColorArray,
	idxs: PackedInt32Array,
	c: Vector2,
	r_in: float,
	r_out: float,
	a0: float,
	a1: float,
	segs: int,
	col: Color
) -> void:
	var base := verts.size()
	for i in range(segs + 1):
		var a := lerpf(a0, a1, float(i) / float(segs))
		var dir := Vector2(cos(a), sin(a))
		verts.append(c + dir * r_in)
		verts.append(c + dir * r_out)
		cols.append(col)
		cols.append(col)
	for i in range(segs):
		var k := base + i * 2
		idxs.append(k)
		idxs.append(k + 1)
		idxs.append(k + 3)
		idxs.append(k)
		idxs.append(k + 3)
		idxs.append(k + 2)

func _draw() -> void:
	var c := size * 0.5
	var r := minf(size.x, size.y) * 0.435
	if r < 16.0:
		return

	var body_col := Color(0.18, 0.21, 0.27, 0.96) if active else Color(0.14, 0.17, 0.22, 0.94)
	var hub_col := Color(0.15, 0.18, 0.24, 0.98) if active else Color(0.12, 0.15, 0.20, 0.96)
	var rib_col := Color(0.48, 0.54, 0.62, 0.96) if active else Color(0.40, 0.45, 0.52, 0.92)
	var rib_dim := Color(0.32, 0.37, 0.45, 0.86)
	var top_mark_col := Color(0.92, 0.42, 0.14, 0.95) if active else rib_col

	var rot := visual_angle
	var cs := cos(rot)
	var sn := sin(rot)
	var rim_w := r * 0.22
	var inner_r := r - rim_w * 0.46

	var verts := PackedVector2Array()
	var cols := PackedColorArray()
	var idxs := PackedInt32Array()

	# 1. Modern wide horizontal side spokes + chunky bottom spoke
	_push_rot_convex(verts, cols, idxs, c, cs, sn, [
		Vector2(-inner_r, -r * 0.135),
		Vector2(-r * 0.24, -r * 0.185),
		Vector2(-r * 0.24,  r * 0.145),
		Vector2(-inner_r,  r * 0.105),
	], body_col)
	_push_rot_convex(verts, cols, idxs, c, cs, sn, [
		Vector2(r * 0.24, -r * 0.185),
		Vector2(inner_r,  -r * 0.135),
		Vector2(inner_r,   r * 0.105),
		Vector2(r * 0.24,  r * 0.145),
	], body_col)
	_push_rot_convex(verts, cols, idxs, c, cs, sn, [
		Vector2(-r * 0.18, r * 0.18),
		Vector2( r * 0.18, r * 0.18),
		Vector2( r * 0.14, inner_r),
		Vector2(-r * 0.14, inner_r),
	], body_col)

	# 2. Seamless modern wheel rim (zero outer circle outline!)
	_push_ring(verts, cols, idxs, c, r - rim_w * 0.5, r + rim_w * 0.5, 0.0, TAU, 44, body_col)

	# 3. Pedal-style slate-grey grip ribs at 9 & 3 o'clock + spoke multifunction trim bars
	var rw := maxf(1.2, r * 0.018)
	for side in [-1.0, 1.0]:
		_push_rot_convex(verts, cols, idxs, c, cs, sn, [
			Vector2(side * r * 0.42, -r * 0.055),
			Vector2(side * r * 0.72, -r * 0.042),
			Vector2(side * r * 0.72,  r * 0.042),
			Vector2(side * r * 0.42,  r * 0.055),
		], rib_dim)
		for k in [-1, 0, 1]:
			var a := (PI if side < 0.0 else 0.0) + rot + float(k) * 0.13
			var dir := Vector2(cos(a), sin(a))
			var perp := Vector2(-dir.y, dir.x) * rw
			var p0 := c + dir * (r - rim_w * 0.26)
			var p1 := c + dir * (r + rim_w * 0.26)
			var b := verts.size()
			verts.append(p0 - perp)
			verts.append(p1 - perp)
			verts.append(p1 + perp)
			verts.append(p0 + perp)
			cols.append(rib_col)
			cols.append(rib_col)
			cols.append(rib_col)
			cols.append(rib_col)
			idxs.append(b); idxs.append(b + 1); idxs.append(b + 2)
			idxs.append(b); idxs.append(b + 2); idxs.append(b + 3)

	# Bottom spoke inner slot accent
	_push_rot_convex(verts, cols, idxs, c, cs, sn, [
		Vector2(-r * 0.075, r * 0.36),
		Vector2( r * 0.075, r * 0.36),
		Vector2( r * 0.055, r * 0.76),
		Vector2(-r * 0.055, r * 0.76),
	], rib_dim)

	# 4. Clean 12-o'clock center marker stripe flush inside the rim
	var top_a := rot - PI * 0.5
	_push_ring(verts, cols, idxs, c, r - rim_w * 0.38, r + rim_w * 0.38, top_a - 0.11, top_a + 0.11, 5, top_mark_col)

	# 5. Modern sculpted airbag center pad + minimalist horizontal pedal rib bars
	_push_rot_convex(verts, cols, idxs, c, cs, sn, [
		Vector2(-r * 0.26, -r * 0.24),
		Vector2( r * 0.26, -r * 0.24),
		Vector2( r * 0.34, -r * 0.06),
		Vector2( r * 0.26,  r * 0.21),
		Vector2( r * 0.12,  r * 0.28),
		Vector2(-r * 0.12,  r * 0.28),
		Vector2(-r * 0.26,  r * 0.21),
		Vector2(-r * 0.34, -r * 0.06),
	], hub_col)
	_push_rot_convex(verts, cols, idxs, c, cs, sn, [
		Vector2(-r * 0.15, -r * 0.055),
		Vector2( r * 0.15, -r * 0.055),
		Vector2( r * 0.15, -r * 0.005),
		Vector2(-r * 0.15, -r * 0.005),
	], rib_col)
	_push_rot_convex(verts, cols, idxs, c, cs, sn, [
		Vector2(-r * 0.10, r * 0.045),
		Vector2( r * 0.10, r * 0.045),
		Vector2( r * 0.10, r * 0.095),
		Vector2(-r * 0.10, r * 0.095),
	], rib_dim)

	# Single batched GPU draw call for the ENTIRE steering wheel!
	RenderingServer.canvas_item_add_triangle_array(get_canvas_item(), idxs, verts, cols)
