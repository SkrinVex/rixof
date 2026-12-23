extends Control

# Where the car is damaged: its outline from above, each panel coloured by its own damage, a cross for a lost wheel.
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

# The car from above. Everything is cut out of one smooth outline, so the panels follow the shape of the body.
# Across: -1 left side, 1 right side. Along: 0 nose, 1 tail.
const HALF_WIDTH := 0.335     # of the control's width, the wheels stick out of it
const GAP := 0.011
const WHEELS := {"wheel_fl": Vector2(-1, 0.205), "wheel_fr": Vector2(1, 0.205), "wheel_rl": Vector2(-1, 0.80), "wheel_rr": Vector2(1, 0.80)}


static func _half(y: float) -> float:
	var t := absf(2.0 * y - 1.0)
	var round_off := pow(maxf(0.0, 1.0 - pow(t, 7.0 if y < 0.5 else 9.0)), 0.42)
	return round_off * (1.0 - 0.045 * exp(-pow((y - 0.47) * 6.0, 2.0)))


func _at(x: float, y: float) -> Vector2:
	return Vector2(size.x * (0.5 + x * HALF_WIDTH), 4.0 + y * (size.y - 8.0))


## A piece between two lines across the car. `share`: how much of the half width it takes at its front and rear edge,
## `bow`: how far the edges curve towards the nose in the middle.
func _panel(y0: float, y1: float, share0: float, share1: float, bow0: float, bow1: float, color: Color) -> void:
	var pts := PackedVector2Array()
	const N := 10
	for i in N + 1:
		var x := lerpf(-1.0, 1.0, float(i) / N)
		pts.append(_at(x * share0 * _half(y0), y0 - bow0 * (1.0 - x * x)))
	for i in range(1, N):
		var y := lerpf(y0, y1, float(i) / N)
		pts.append(_at(lerpf(share0, share1, float(i) / N) * _half(y), y))
	for i in N + 1:
		var x := lerpf(1.0, -1.0, float(i) / N)
		pts.append(_at(x * share1 * _half(y1), y1 - bow1 * (1.0 - x * x)))
	for i in range(1, N):
		var y := lerpf(y1, y0, float(i) / N)
		pts.append(_at(-lerpf(share1, share0, float(i) / N) * _half(y), y))
	_fill(pts, color)


## The strip along one side: doors and wings.
func _side(s: float, y0: float, y1: float, color: Color) -> void:
	var pts := PackedVector2Array()
	const N := 10
	for i in N + 1:
		var y := lerpf(y0, y1, float(i) / N)
		pts.append(_at(s * _half(y), y))
	for i in N + 1:
		var y := lerpf(y1, y0, float(i) / N)
		pts.append(_at(s * 0.80 * _half(y), y))
	_fill(pts, color)


## Filled, with a thin soft edge: polygons have no smoothing of their own.
func _fill(pts: PackedVector2Array, color: Color) -> void:
	draw_colored_polygon(pts, color)
	pts.append(pts[0])
	draw_polyline(pts, color, 1.0, true)


func _wheel(id: String) -> void:
	var at: Vector2 = WHEELS[id]
	var c := _at(at.x * 1.13, at.y)
	var half := Vector2(size.x * 0.043, size.y * 0.062)
	if detached_wheels[id]:
		var red := Color(RixofUI.COL_RED, 0.95)
		var d := half.x * 1.25
		draw_line(c - Vector2(d, d), c + Vector2(d, d), red, 2.0, true)
		draw_line(c + Vector2(d, -d), c + Vector2(-d, d), red, 2.0, true)
		return
	var pts := PackedVector2Array()
	for i in 20:
		var a := TAU * i / 20.0
		var p := Vector2(cos(a), sin(a)) * half.x
		p.y += signf(sin(a)) * (half.y - half.x)
		pts.append(c + p)
	_fill(pts, _dmg_color(float(zones[id]), 0.62))


func _draw() -> void:
	if size.x < 24.0 or size.y < 48.0:
		return
	var glass := Color(RixofUI.COL_TEXT, 0.13)
	for id: String in WHEELS:
		_wheel(id)
	_panel(0.0, 0.062, 1.0, 1.0, 0.0, 0.012, _dmg_color(float(zones["front_bumper"]), 0.46))
	_panel(0.075 + GAP, 0.300, 0.78, 0.78, 0.012, 0.030, _dmg_color(float(zones["hood"]), 0.34))
	_panel(0.300 + GAP, 0.390, 0.78, 0.66, 0.030, 0.016, glass)
	_panel(0.390 + GAP, 0.655, 0.66, 0.66, 0.016, -0.006, _dmg_color(float(zones["roof"]), 0.42))
	_panel(0.655 + GAP, 0.735, 0.66, 0.76, -0.006, -0.014, glass)
	_panel(0.735 + GAP, 0.925, 0.76, 0.78, -0.014, -0.006, _dmg_color(float(zones["trunk"]), 0.34))
	_panel(0.938, 1.0, 1.0, 1.0, -0.006, 0.0, _dmg_color(float(zones["rear_bumper"]), 0.46))
	for s: float in [-1.0, 1.0]:
		var name_ := "left" if s < 0.0 else "right"
		_side(s, 0.075 + GAP, 0.515, _dmg_color(float(zones[name_ + "_front"]), 0.40))
		_side(s, 0.515 + GAP, 0.925, _dmg_color(float(zones[name_ + "_rear"]), 0.40))
