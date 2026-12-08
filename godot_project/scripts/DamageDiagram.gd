extends Control

# Ultra-minimalist BeamNG.drive-style Vehicle Damage Diagram
# Pure flat primitive shapes with thin gaps, zero frames/borders/clutter, plus clear detached-wheel X!
var zones: Dictionary = {
	"front_bumper": 0.0,
	"hood": 0.0,
	"roof": 0.0,
	"trunk": 0.0,
	"rear_bumper": 0.0,
	"left_front": 0.0,
	"right_front": 0.0,
	"left_rear": 0.0,
	"right_rear": 0.0,
	"wheel_fl": 0.0,
	"wheel_fr": 0.0,
	"wheel_rl": 0.0,
	"wheel_rr": 0.0,
}

var detached_wheels: Dictionary = {
	"wheel_fl": false,
	"wheel_fr": false,
	"wheel_rl": false,
	"wheel_rr": false,
}

var overall_integrity: float = 1.0
var _last_hash: int = -1

func set_damage_zones(z: Dictionary) -> void:
	if z.is_empty():
		return
	var h := 0
	for k in zones.keys():
		var v := clampf(float(z.get(k, 0.0)), 0.0, 1.0)
		zones[k] = v
		h = h * 31 + int(round(v * 50.0))
	for wk in detached_wheels.keys():
		var det := bool(z.get(wk + "_detached", false))
		detached_wheels[wk] = det
		h = h * 31 + (1 if det else 0)
	if z.has("overall_integrity"):
		overall_integrity = clampf(float(z.get("overall_integrity", 1.0)), 0.0, 1.0)
	if h != _last_hash:
		_last_hash = h
		queue_redraw()

func _dmg_color(d: float, base_alpha: float = 0.36) -> Color:
	var clean := Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, base_alpha)
	var yel := Color(1.0, 0.78, 0.18, 0.88)
	var org := Color(RixofUI.COL_ACCENT.r, RixofUI.COL_ACCENT.g, RixofUI.COL_ACCENT.b, 0.94)
	var red := Color(RixofUI.COL_RED.r, RixofUI.COL_RED.g, RixofUI.COL_RED.b, 0.96)
	if d < 0.04:
		return clean
	if d < 0.35:
		return clean.lerp(yel, (d - 0.04) / 0.31)
	if d < 0.68:
		return yel.lerp(org, (d - 0.35) / 0.33)
	return org.lerp(red, clampf((d - 0.68) / 0.32, 0.0, 1.0))

func _rounded_rect(x: float, y: float, rw: float, rh: float, rad: float) -> PackedVector2Array:
	var r := minf(rad, minf(rw, rh) * 0.45)
	var pts := PackedVector2Array()
	var corners := [
		[Vector2(x + rw - r, y + r), -PI * 0.5, 0.0],
		[Vector2(x + rw - r, y + rh - r), 0.0, PI * 0.5],
		[Vector2(x + r, y + rh - r), PI * 0.5, PI],
		[Vector2(x + r, y + r), PI, PI * 1.5],
	]
	for c in corners:
		for i in range(4):
			var a := lerpf(float(c[1]), float(c[2]), float(i) / 3.0)
			pts.append((c[0] as Vector2) + Vector2(cos(a), sin(a)) * r)
	return pts

func _draw_box(x: float, y: float, rw: float, rh: float, _rad: float, dmg: float, base_alpha: float = 0.36) -> void:
	# Batched filled rect: collapses 16 separate polygon draw calls into 1 single mobile GPU batch!
	draw_rect(Rect2(x, y, rw, rh), _dmg_color(dmg, base_alpha), true)

func _draw_wheel(cx: float, cy: float, ww: float, wh: float, dmg: float, detached: bool) -> void:
	if detached:
		var red := Color(0.96, 0.20, 0.20, 0.95)
		var rx := ww * 0.45
		var ry := wh * 0.28
		draw_line(Vector2(cx - rx, cy - ry), Vector2(cx + rx, cy + ry), red, 2.2, false)
		draw_line(Vector2(cx + rx, cy - ry), Vector2(cx - rx, cy + ry), red, 2.2, false)
		return
	_draw_box(cx - ww * 0.5, cy - wh * 0.5, ww, wh, ww * 0.32, dmg, 0.52)

func _draw() -> void:
	var w := size.x
	var h := size.y
	if w < 24.0 or h < 48.0:
		return

	var pad := 6.0
	var bw := w - pad * 2.0
	var bh := h - pad * 2.0
	var ox := pad
	var oy := pad
	var mx := ox + bw * 0.5
	var fy := oy + bh * 0.23
	var ry := oy + bh * 0.77

	# Minimal chassis lines: axles + driveshaft (drawn as rects so the ENTIRE diagram is 1 draw call!)
	var line_col := Color(0.90, 0.93, 0.97, 0.26)
	draw_rect(Rect2(mx - 1.0, fy, 2.0, ry - fy), line_col, true)
	for axle_cfg in [
		[fy, false, "wheel_fl"], [fy, true, "wheel_fr"],
		[ry, false, "wheel_rl"], [ry, true, "wheel_rr"]
	]:
		var ay: float = axle_cfg[0]
		var is_r: bool = axle_cfg[1]
		var wk: String = axle_cfg[2]
		var x_end := ox + bw * (0.86 if is_r else 0.14)
		var x0 := mx
		var x1 := lerpf(mx, x_end, 0.50) if bool(detached_wheels[wk]) else x_end
		var col := Color(0.96, 0.22, 0.22, 0.85) if bool(detached_wheels[wk]) else line_col
		draw_rect(Rect2(minf(x0, x1), ay - 1.0, absf(x1 - x0), 2.0), col, true)

	# Front bumper
	_draw_box(ox + bw * 0.14, oy + bh * 0.02, bw * 0.72, bh * 0.075, 5.0, float(zones["front_bumper"]), 0.42)

	# Hood + simple engine block
	_draw_box(ox + bw * 0.23, oy + bh * 0.115, bw * 0.54, bh * 0.215, 4.0, float(zones["hood"]), 0.32)
	var eng_dmg := clampf(float(zones["hood"]) * 0.9 + float(zones["front_bumper"]) * 0.35, 0.0, 1.0)
	_draw_box(mx - bw * 0.12, oy + bh * 0.175, bw * 0.24, bh * 0.10, 3.0, eng_dmg, 0.50)

	# Doors / side panels (front & rear, left & right)
	var side_w := bw * 0.115
	_draw_box(ox + bw * 0.08, oy + bh * 0.34, side_w, bh * 0.19, 3.0, float(zones["left_front"]), 0.40)
	_draw_box(ox + bw * 0.805, oy + bh * 0.34, side_w, bh * 0.19, 3.0, float(zones["right_front"]), 0.40)
	_draw_box(ox + bw * 0.08, oy + bh * 0.55, side_w, bh * 0.13, 3.0, float(zones["left_rear"]), 0.40)
	_draw_box(ox + bw * 0.805, oy + bh * 0.55, side_w, bh * 0.13, 3.0, float(zones["right_rear"]), 0.40)

	# Cabin / Roof
	_draw_box(ox + bw * 0.23, oy + bh * 0.35, bw * 0.54, bh * 0.34, 6.0, float(zones["roof"]), 0.34)

	# Trunk
	_draw_box(ox + bw * 0.23, oy + bh * 0.71, bw * 0.54, bh * 0.165, 4.0, float(zones["trunk"]), 0.34)

	# Rear bumper
	_draw_box(ox + bw * 0.14, oy + bh * 0.895, bw * 0.72, bh * 0.075, 5.0, float(zones["rear_bumper"]), 0.42)

	# Four simple wheels
	var ww := bw * 0.145
	var wh := bh * 0.175
	_draw_wheel(ox + bw * 0.11, fy, ww, wh, float(zones["wheel_fl"]), bool(detached_wheels["wheel_fl"]))
	_draw_wheel(ox + bw * 0.89, fy, ww, wh, float(zones["wheel_fr"]), bool(detached_wheels["wheel_fr"]))
	_draw_wheel(ox + bw * 0.11, ry, ww, wh, float(zones["wheel_rl"]), bool(detached_wheels["wheel_rl"]))
	_draw_wheel(ox + bw * 0.89, ry, ww, wh, float(zones["wheel_rr"]), bool(detached_wheels["wheel_rr"]))
