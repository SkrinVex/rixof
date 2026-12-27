extends RefCounted
class_name WheelHands
## Two hands on a turning steering wheel. update(wheel angle in degrees, dt), then grip("L"/"R", column).
## The angle is the one the wheel shows: + is clockwise as the driver sees it. Positions on the rim are clock hours:
## the left hand lives in 6..12, the right one in 0..6.
##   a hand holds the rim and rides with it -> reaches "from" -> lets go -> takes the rim again at "to".
## The hands never let go together. When the wheel turns faster than a hand can follow, the hand slides on the rim.

const Rig := preload("OccupantRig.gd")
const HOME := {"L": 9.25, "R": 2.75}
const REGRIP := {"L": {"cw": [10.65, 8.15], "ccw": [7.95, 10.1]}, "R": {"cw": [4.05, 1.9], "ccw": [1.35, 3.85]}}

const SPEED := 13.0          # clock hours per second a hand can ride; a faster wheel slips through the palm

var home := HOME.duplicate()
var regrip := REGRIP.duplicate(true)
var radius := 0.18
var regrip_time := 0.19      # s in the air
var lift := 0.045            # m away from the rim
var hold_curl := 1.0          # less for a thick rim
var idle_home_after := 0.28  # s at a steady angle, even at full lock

var clock := HOME.duplicate()
var _move := {"L": null, "R": null}      # [from, to, elapsed]
var _last := INF
var _idle := 0.0
var _planted := 0.0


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
	_idle = 0.0
	_planted = 0.0


func update(wheel_deg: float, dt: float, can_release := true) -> void:
	if _last == INF:
		_last = wheel_deg
		clock = home.duplicate()
	if dt <= 0.0:
		return
	var delta := wheel_deg - _last
	_last = wheel_deg
	# At constant lock unwind the wrists, one at a time. Small steering corrections
	# should not make both hands shuffle back to their starting marks.
	var quiet := absf(delta) < 7.0 * dt
	_idle = _idle + dt if quiet else 0.0
	_planted = maxf(0.0, _planted - dt)
	var d := clampf(delta / 30.0, -SPEED * dt, SPEED * dt)
	var candidate := ""
	var to := 0.0
	var priority := 0.0
	for s: String in ["L", "R"]:
		if is_moving(s):
			var m: Array = _move[s]
			m[2] += dt
			clock[s] = lerpf(m[0], m[1], smoothstep(0.0, regrip_time, m[2]))
			if m[2] >= regrip_time:
				_move[s] = null
				_planted = 0.03
			continue
		var lo: float = regrip[s].ccw[0]
		var hi: float = regrip[s].cw[0]
		var c: float = clampf(clock[s] + d, lo, hi)
		clock[s] = c
		var strain := absf(c - home[s])
		if strain <= priority:
			continue
		if not quiet and ((d > 0.0 and c >= hi) or (d < 0.0 and c <= lo)):
			to = regrip[s].cw[1] if d > 0.0 else regrip[s].ccw[1]
		elif _idle >= idle_home_after and strain > (0.05 if absf(wheel_deg) < 6.0 else 0.38):
			to = home[s]
		else:
			continue
		candidate = s
		priority = strain
	if can_release and candidate != "" and _planted <= 0.0 and not is_moving("L") and not is_moving("R"):
		_move[candidate] = [clock[candidate], to, 0.0]


func _release(s: String) -> float:
	if not is_moving(s):
		return 0.0
	var t := clampf(_move[s][2] / regrip_time, 0.0, 1.0)
	return smoothstep(0.0, 0.32, t) * smoothstep(0.0, 0.32, 1.0 - t)


func is_moving(s: String) -> bool:
	return _move[s] != null


## column: rim centre, +Z towards the driver, +Y to 12 o'clock. It does NOT turn with the wheel.
func grip(s: String, column: Transform3D) -> Transform3D:
	var t: Transform3D = Rig.rim_grip(column, radius, clock[s], s)
	if _move[s] != null:
		# Clear the rim with the fingers. Travel on the outside of the wheel.
		var out := column.basis.x * (1.0 if s == "R" else -1.0)
		t.origin += (column.basis.z + out * 0.42) * lift * _release(s)
	return t


func curl(s: String) -> float:
	return lerpf(hold_curl, 0.22, _release(s))
