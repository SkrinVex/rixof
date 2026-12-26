extends Control

# Ultra-minimalist BeamNG.drive-style vehicle damage silhouette:
# - Single sleek continuous top-down car blueprint outline (ZERO chunky block panels or card background!)
# - Subtle translucent damage zone fills that ONLY light up when a zone takes damage (yellow -> amber -> red)
# - Minimalist windshield/rear glass creases, sleek wheel outlines, and crisp red X for detached wheels.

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

# Semantic damage fill color: completely transparent when healthy (<0.04), smoothly lighting up as damage grows.
func _damage_fill(d: float) -> Color:
	if d < 0.04:
		return Color(0.0, 0.0, 0.0, 0.0)
	var yel := Color(1.0, 0.80, 0.20, 0.52)
	var org := Color(1.0, 0.48, 0.08, 0.72)
	var red := Color(0.94, 0.22, 0.20, 0.86)
	if d < 0.35:
		var t := (d - 0.04) / 0.31
		return Color(yel.r, yel.g, yel.b, lerpf(0.16, yel.a, t))
	if d < 0.68:
		return yel.lerp(org, (d - 0.35) / 0.33)
	return org.lerp(red, clampf((d - 0.68) / 0.32, 0.0, 1.0))

func _damage_stroke(d: float, base_alpha: float = 0.68) -> Color:
	var clean := Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, base_alpha)
	if d < 0.04:
		return clean
	var yel := Color(1.0, 0.82, 0.22, 0.92)
	var org := Color(1.0, 0.52, 0.10, 0.96)
	var red := Color(0.96, 0.24, 0.22, 1.0)
	if d < 0.35:
		return clean.lerp(yel, (d - 0.04) / 0.31)
	if d < 0.68:
		return yel.lerp(org, (d - 0.35) / 0.33)
	return org.lerp(red, clampf((d - 0.68) / 0.32, 0.0, 1.0))

const HALF_WIDTH := 0.34
const WHEELS := {
	"wheel_fl": Vector2(-1.0, 0.215),
	"wheel_fr": Vector2(1.0, 0.215),
	"wheel_rl": Vector2(-1.0, 0.795),
	"wheel_rr": Vector2(1.0, 0.795),
}

# Sleek sedan/coupe silhouette width profile along y in [0..1]
static func _half(y: float) -> float:
	var t := clampf(absf(2.0 * y - 1.0), 0.0, 1.0)
	var nose_round := pow(maxf(0.0, 1.0 - pow(t, 6.2 if y < 0.5 else 8.2)), 0.44)
	# Subtle fender arches & gentle cabin waist taper
	var waist := 1.0 - 0.055 * exp(-pow((y - 0.50) * 5.0, 2.0))
	return nose_round * waist

func _at(x: float, y: float) -> Vector2:
	return Vector2(size.x * (0.5 + x * HALF_WIDTH), 6.0 + y * (size.y - 12.0))

func _zone_poly(y0: float, y1: float, s0: float, s1: float, b0: float, b1: float) -> PackedVector2Array:
	var pts := PackedVector2Array()
	const N := 10
	for i in N + 1:
		var x := lerpf(-1.0, 1.0, float(i) / N)
		pts.append(_at(x * s0 * _half(y0), y0 - b0 * (1.0 - x * x)))
	for i in range(1, N):
		var y := lerpf(y0, y1, float(i) / N)
		pts.append(_at(lerpf(s0, s1, float(i) / N) * _half(y), y))
	for i in N + 1:
		var x := lerpf(1.0, -1.0, float(i) / N)
		pts.append(_at(x * s1 * _half(y1), y1 - b1 * (1.0 - x * x)))
	for i in range(1, N):
		var y := lerpf(y1, y0, float(i) / N)
		pts.append(_at(-lerpf(s1, s0, float(i) / N) * _half(y), y))
	return pts

func _side_poly(side: float, y0: float, y1: float) -> PackedVector2Array:
	var pts := PackedVector2Array()
	const N := 10
	for i in N + 1:
		var y := lerpf(y0, y1, float(i) / N)
		pts.append(_at(side * _half(y), y))
	for i in N + 1:
		var y := lerpf(y1, y0, float(i) / N)
		pts.append(_at(side * 0.72 * _half(y), y))
	return pts

func _draw_body_silhouette() -> void:
	# Single seamless outer body contour (left edge nose->tail, right edge tail->nose)
	var outline := PackedVector2Array()
	const STEPS := 36
	for i in STEPS + 1:
		var y := float(i) / float(STEPS)
		outline.append(_at(_half(y), y))
	for i in range(STEPS, -1, -1):
		var y := float(i) / float(STEPS)
		outline.append(_at(-_half(y), y))

	# Ultra-subtle clean dark-tinted blueprint backdrop inside the car silhouette ONLY (no outer card!)
	draw_colored_polygon(outline, Color(0.06, 0.07, 0.09, 0.24))

	# Paint ONLY damaged zones softly inside the seamless silhouette (zero block gaps!)
	var zone_defs := [
		["front_bumper", _zone_poly(0.0, 0.09, 1.0, 1.0, 0.0, 0.015)],
		["hood", _zone_poly(0.08, 0.31, 0.78, 0.78, 0.015, 0.032)],
		["roof", _zone_poly(0.39, 0.66, 0.66, 0.66, 0.014, -0.008)],
		["trunk", _zone_poly(0.73, 0.92, 0.76, 0.78, -0.014, -0.008)],
		["rear_bumper", _zone_poly(0.91, 1.0, 1.0, 1.0, -0.008, 0.0)],
		["left_front", _side_poly(-1.0, 0.08, 0.52)],
		["right_front", _side_poly(1.0, 0.08, 0.52)],
		["left_rear", _side_poly(-1.0, 0.50, 0.92)],
		["right_rear", _side_poly(1.0, 0.50, 0.92)],
	]
	for zd in zone_defs:
		var d: float = float(zones[zd[0]])
		if d >= 0.04:
			draw_colored_polygon(zd[1], _damage_fill(d))

	# Continuous minimalist outer contour line (brightens locally where overall damage exists)
	var closed := PackedVector2Array(outline)
	closed.append(outline[0])
	var line_w := maxf(1.5, size.x * 0.018)
	draw_polyline(closed, Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.72), line_w, true)

	# Delicate BeamNG-style minimalist interior blueprint lines (windshield, rear glass, hood/trunk seams, mirrors)
	var line_subtle := Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.28)
	var thin := maxf(1.0, line_w * 0.68)

	# Windshield curve & A-pillars
	var ws_front := PackedVector2Array()
	var ws_rear := PackedVector2Array()
	for i in 11:
		var x := lerpf(-1.0, 1.0, float(i) / 10.0)
		ws_front.append(_at(x * 0.78 * _half(0.305), 0.305 - 0.026 * (1.0 - x * x)))
		ws_rear.append(_at(x * 0.64 * _half(0.405), 0.405 - 0.014 * (1.0 - x * x)))
	draw_polyline(ws_front, line_subtle, thin, true)
	draw_polyline(ws_rear, line_subtle, thin, true)
	draw_line(ws_front[0], ws_rear[0], line_subtle, thin, true)
	draw_line(ws_front[10], ws_rear[10], line_subtle, thin, true)

	# Rear window curve & C-pillars
	var rw_front := PackedVector2Array()
	var rw_rear := PackedVector2Array()
	for i in 11:
		var x := lerpf(-1.0, 1.0, float(i) / 10.0)
		rw_front.append(_at(x * 0.64 * _half(0.655), 0.655 + 0.008 * (1.0 - x * x)))
		rw_rear.append(_at(x * 0.76 * _half(0.745), 0.745 + 0.016 * (1.0 - x * x)))
	draw_polyline(rw_front, line_subtle, thin, true)
	draw_polyline(rw_rear, line_subtle, thin, true)
	draw_line(rw_front[0], rw_rear[0], line_subtle, thin, true)
	draw_line(rw_front[10], rw_rear[10], line_subtle, thin, true)

	# Roof side rails connecting A to C pillars
	draw_line(ws_rear[0], rw_front[0], Color(line_subtle.r, line_subtle.g, line_subtle.b, 0.20), thin, true)
	draw_line(ws_rear[10], rw_front[10], Color(line_subtle.r, line_subtle.g, line_subtle.b, 0.20), thin, true)

	# Subtle side mirror tabs at y=0.33
	for s: float in [-1.0, 1.0]:
		var m_base := _at(s * _half(0.33), 0.33)
		var m_tip := _at(s * (_half(0.33) + 0.14), 0.355)
		draw_line(m_base, m_tip, Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.55), line_w, true)

func _draw_wheel(id: String) -> void:
	var at: Vector2 = WHEELS[id]
	var c := _at(at.x * 1.08, at.y)
	var half := Vector2(size.x * 0.036, size.y * 0.056)
	if detached_wheels[id]:
		var red := Color(RixofUI.COL_RED.r, RixofUI.COL_RED.g, RixofUI.COL_RED.b, 0.96)
		var d := maxf(3.8, half.x * 1.45)
		draw_line(c - Vector2(d, d), c + Vector2(d, d), red, 2.0, true)
		draw_line(c + Vector2(d, -d), c + Vector2(-d, d), red, 2.0, true)
		return
	var dmg: float = float(zones[id])
	var pts := PackedVector2Array()
	for i in 16:
		var a := TAU * float(i) / 16.0
		var p := Vector2(cos(a), sin(a)) * half.x
		p.y += signf(sin(a)) * maxf(0.0, half.y - half.x)
		pts.append(c + p)
	# Subtle dark interior, bright semantic fill ONLY if damaged
	if dmg >= 0.04:
		draw_colored_polygon(pts, _damage_fill(dmg))
	else:
		draw_colored_polygon(pts, Color(0.06, 0.07, 0.09, 0.30))
	pts.append(pts[0])
	draw_polyline(pts, _damage_stroke(dmg, 0.65), maxf(1.3, size.x * 0.015), true)

func _draw() -> void:
	if size.x < 24.0 or size.y < 48.0:
		return
	for id: String in WHEELS:
		_draw_wheel(id)
	_draw_body_silhouette()
