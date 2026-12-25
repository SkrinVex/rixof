extends RefCounted
class_name WheelHands
## Two hands on a turning steering wheel. update(wheel angle in degrees, dt), then grip("L"/"R", column).
## The angle is the one the wheel shows: + is clockwise as the driver sees it. Positions on the rim are clock hours:
## the left hand lives in 6..12, the right one in 0..6.
##   a hand holds the rim and rides with it -> reaches "from" -> lets go -> takes the rim again at "to".
## The hands never let go together. When the wheel turns faster than a hand can follow, the hand slides on the rim.

const Rig := preload("OccupantRig.gd")
const HOME := {"L": 9.25, "R": 2.75}
const REGRIP := {"L": {"cw": [11.6, 7.6], "ccw": [7.0, 11.0]}, "R": {"cw": [5.0, 1.0], "ccw": [0.4, 4.4]}}

const SPEED := 20.0          # clock hours per second a hand can ride; a faster wheel slips through the palm

var home := HOME.duplicate()
var regrip := REGRIP.duplicate(true)
var radius := 0.18
var regrip_time := 0.22      # s in the air
var lift := 0.045            # m away from the rim
var hold_curl := 1.0          # less for a thick rim
var idle_home_after := 0.6   # s straight and still before the hands go back

var clock := HOME.duplicate()
var _move := {"L": null, "R": null}      # [from, to, elapsed]
var _last := INF
var _idle := 0.0


## seat: a seat of the occupants section, or {} for the defaults.
func setup(seat: Dictionary) -> void:
	home.merge(seat.get("grip", {}), true)
	for s: String in seat.get("regrip", {}):
		regrip[s].merge(seat.regrip[s], true)
	if seat.has("regrip_time"):
		regrip_time = seat.regrip_time[0]
		lift = seat.regrip_time[1]
	for s: String in ["L", "R"]:
		home[s] = clampf(home[s], regrip[s].ccw[0], regrip[s].cw[0])
	clock = home.duplicate()


func settle() -> void:
	_last = INF
	_move = {"L": null, "R": null}


func update(wheel_deg: float, dt: float) -> void:
	if _last == INF:
		_last = wheel_deg
		for s: String in ["L", "R"]:
			var at: float = home[s] + wheel_deg / 30.0
			clock[s] = at if at > regrip[s].ccw[0] and at < regrip[s].cw[0] else home[s]
	var d := (wheel_deg - _last) / 30.0
	_last = wheel_deg
	d = clampf(d, -SPEED * dt, SPEED * dt)
	_idle = _idle + dt if absf(d) < 0.002 and absf(wheel_deg) < 6.0 else 0.0
	for s: String in ["L", "R"]:
		if _move[s] != null:
			var m: Array = _move[s]
			m[2] += dt
			clock[s] = lerpf(m[0], m[1], smoothstep(0.0, 1.0, m[2] / regrip_time))
			if m[2] >= regrip_time:
				_move[s] = null
			continue
		var lo: float = regrip[s].ccw[0]
		var hi: float = regrip[s].cw[0]
		var c: float = clock[s] + d
		clock[s] = clampf(c, lo, hi)
		if _move["R" if s == "L" else "L"] != null:
			continue
		if c >= hi and d > 0.0:
			_move[s] = [clock[s], float(regrip[s].cw[1]), 0.0]
		elif c <= lo and d < 0.0:
			_move[s] = [clock[s], float(regrip[s].ccw[1]), 0.0]
		elif _idle > idle_home_after and absf(clock[s] - home[s]) > 0.05:
			_move[s] = [clock[s], float(home[s]), 0.0]


func is_moving(s: String) -> bool:
	return _move[s] != null


## column: rim centre, +Z towards the driver, +Y to 12 o'clock. It does NOT turn with the wheel.
func grip(s: String, column: Transform3D) -> Transform3D:
	var t: Transform3D = Rig.rim_grip(column, radius, clock[s], s)
	if _move[s] != null:
		t.origin += column.basis.z.normalized() * lift * sin(PI * clampf(_move[s][2] / regrip_time, 0.0, 1.0))
	return t


func curl(s: String) -> float:
	return 0.35 if is_moving(s) else hold_curl
