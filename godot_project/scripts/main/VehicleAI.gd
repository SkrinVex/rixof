extends Node
## The player's own cars driven by the game: follow, chase, flee, or steer behind a tow rope.
## The order lives in the car's slot (slot["ai"]), so it disappears together with the car. A car the player
## is driving is never touched; its order goes on when the player leaves it (another car, free camera).
## Steering is pure pursuit about the rear axle, along the track the target has left; the turning circle of each
## car is learnt while it drives, so any mod works.

enum Mode { OFF, FOLLOW, CHASE, FLEE, TOW }

const AUDIO := preload("res://scripts/main/TrafficAudio.gd")
const TRAIL_MAX := 900          # points, about 1 m apart
const JUMP := 9.0               # a target that moves this far between two frames was reset or teleported
## Per manner (calm, normal, sharp): sideways grip used, braking (m/s2), most throttle.
const LATERAL := [2.2, 4.2, 6.5]
const BRAKING := [2.0, 3.8, 6.0]
const THROTTLE := [0.55, 0.85, 1.0]
const FAN := [-1.75, -1.3, -0.95, -0.65, -0.4, -0.2, 0.0, 0.2, 0.4, 0.65, 0.95, 1.3, 1.75]

var main: Main
var sim: RoRSimulationNode
var audio: Node
## Last used settings of each mode, saved with the game settings.
var defaults := {
	Mode.FOLLOW: {"speed": 60.0, "dist": 8.0, "manner": 1},
	Mode.CHASE: {"speed": 120.0, "dist": 0.0, "manner": 2},
	Mode.FLEE: {"speed": 90.0, "dist": 40.0, "manner": 1},
	Mode.TOW: {"speed": 20.0, "dist": 0.0, "manner": 0, "help": true},
}
var _trails := {}               # car uid -> {pts, s (path length at each point), last}
var _senses := {}
var _busy := false              # some car has an order
var _voices: Array = []
var _hurt_t := 0.0
var _wipe_t := 0.0


func setup(game: Main) -> void:
	main = game
	sim = game.sim_node
	name = "VehicleAI"
	audio = AUDIO.new()
	add_child(audio)
	audio.setup(game)


func load_cfg(cfg: ConfigFile) -> void:
	for m: int in defaults:
		var d: Dictionary = defaults[m]
		d.speed = clampf(float(cfg.get_value("vehicle_ai", "speed_%d" % m, d.speed)), 5.0, 200.0)
		d.dist = clampf(float(cfg.get_value("vehicle_ai", "dist_%d" % m, d.dist)), 0.0, 100.0)
		d.manner = clampi(int(cfg.get_value("vehicle_ai", "manner_%d" % m, d.manner)), 0, 2)
	defaults[Mode.TOW].help = bool(cfg.get_value("vehicle_ai", "tow_help", true))


func save_cfg(cfg: ConfigFile) -> void:
	for m: int in defaults:
		for key: String in ["speed", "dist", "manner"]:
			cfg.set_value("vehicle_ai", "%s_%d" % [key, m], defaults[m][key])
	cfg.set_value("vehicle_ai", "tow_help", defaults[Mode.TOW].help)


# ------------------------------------------------------------------------------- orders

## Cars that belong to the player: no traffic, nobody else's.
func own_cars() -> PackedInt32Array:
	var out := PackedInt32Array()
	for i in mini(main.vehicle_slots.size(), sim.get_vehicle_count()):
		if not sim.is_actor_traffic(i) and not sim.is_actor_networked(i):
			out.append(i)
	return out


func order(i: int) -> Dictionary:
	return main.vehicle_slots[i].get("ai", {}) if i >= 0 and i < main.vehicle_slots.size() else {}


func uid(i: int) -> int:
	var node: Node = main.vehicle_slots[i].get("root")
	return node.get_instance_id() if is_instance_valid(node) else 0


## target: uid of a car, 0 = whichever the player drives.
func give(i: int, mode: int, target := 0) -> void:
	if i < 0 or i >= main.vehicle_slots.size():
		return
	if mode == Mode.OFF:
		stop(i)
		return
	var o := {"mode": mode, "target": target, "taken": false, "kmax": 0.0, "integ": 0.0, "status": "",
		"slow_t": 0.0, "rev_t": 0.0, "rev_steer": 0.0, "tries": 0, "think_t": 0.0, "at": -1.0, "trail": 0,
		"yaw": 0.0, "clear": 0.0, "retry_t": 0.0, "damage": -1}
	o.merge(defaults[mode])
	main.vehicle_slots[i]["ai"] = o


## The car stops where it is, with the parking brake on.
func stop(i: int) -> void:
	if order(i).is_empty():
		return
	var was_taken := bool(order(i).get("taken", false))
	main.vehicle_slots[i].erase("ai")
	if not player_drives(i):
		sim.ai_drive(i, 0.0, 0.0, 0.0, 1)
		sim.ai_park(i)
	elif was_taken and i == sim.get_active_vehicle_index():
		sim.set_gearbox_mode(main.gearbox_mode)


func set_option(i: int, key: String, value: Variant) -> void:
	var o := order(i)
	if o.is_empty():
		return
	o[key] = value
	if key == "help":
		o.taken = false
	if key != "target":
		defaults[int(o.mode)][key] = value


func player_drives(i: int) -> bool:
	return i == sim.get_active_vehicle_index() and (main.is_walking or main.camera_mode != Main.View.FREE)


## The game is at the wheel of this car right now (a driver should be seen in it).
func driving(i: int) -> bool:
	return not order(i).is_empty() and not player_drives(i)


func status(i: int) -> String:
	var o := order(i)
	if o.is_empty():
		return Loc.t("Parked.", "Стоит.")
	if player_drives(i):
		return Loc.t("You are driving it. The order starts when you switch to another car or to the free camera.",
			"Сейчас за рулём вы. Приказ начнёт работать, когда вы пересядете или включите свободную камеру.")
	return str(o.status)


func _target_of(i: int, o: Dictionary) -> int:
	if int(o.target) != 0:
		for k in own_cars():
			if uid(k) == int(o.target):
				return k
		o.target = 0
	return sim.get_active_vehicle_index()


# ------------------------------------------------------------------------------- per frame

func tick(delta: float) -> void:
	if sim == null or main.app_state != Main.AppState.PLAYING or sim.is_paused() or main.mp_client != null and main.mp_client.in_room:
		if audio != null:
			audio.silence()
		return
	var cars := own_cars()
	_busy = false
	for i in cars:
		_busy = _busy or not order(i).is_empty()
	# With a second car around, the player's track is kept from the start: a late "follow me" goes by the road.
	if cars.size() < 2:
		_trails.clear()
		audio.silence()
		return
	_senses.clear()
	var dt := minf(delta, 0.1) * float(main.time_scale)
	var wanted := {}
	wanted[sim.get_active_vehicle_index()] = true
	for i in cars:
		if not order(i).is_empty():
			wanted[_target_of(i, order(i))] = true
	var known := {}
	for i: int in wanted:
		_record(i)
		known[uid(i)] = true
	for id: int in _trails.keys():
		if not known.has(id):
			_trails.erase(id)
	if not _busy:
		audio.silence()
		return
	_wipe_t -= dt
	for i in cars:
		if driving(i):
			_drive(i, order(i), dt)
			if _wipe_t <= 0.0:
				_wipe(i)
		elif not order(i).is_empty():
			if bool(order(i).get("taken", false)):
				order(i).taken = false
				if i == sim.get_active_vehicle_index():
					sim.set_gearbox_mode(main.gearbox_mode)
	if _wipe_t <= 0.0:
		_wipe_t = 1.0
	_sound(cars, delta)


## The wipers as the weather asks for them, like those of other drivers (RoRWorld.cpp).
func _wipe(i: int) -> void:
	var sky: float = sim.get_open_sky_for(i)
	var rain: float = main.weather.rain() * sky
	var mode := 3 if rain > 0.75 else 2 if rain > 0.02 or main.weather.snow() * sky > 0.1 else 0
	if int(main.wipers.state(i).get("mode", mode)) != mode:
		sim.set_wipers_for(i, mode)


func sense(i: int) -> Dictionary:
	if not _senses.has(i):
		_senses[i] = sim.get_ai_sense_for(i)
	return _senses[i]


func _record(i: int) -> void:
	var s := sense(i)
	if s.is_empty():
		return
	var id := uid(i)
	var p: Vector3 = s.rear
	var t: Dictionary = _trails.get(id, {})
	if t.is_empty() or p.distance_to(t.last) > JUMP:
		_trails[id] = {"pts": PackedVector3Array([p]), "s": PackedFloat32Array([0.0]), "last": p}
		return
	t.last = p
	var pts: PackedVector3Array = t.pts
	var step := p.distance_to(pts[-1])
	# Backing up shortens the track instead of folding it.
	if pts.size() > 2 and step < 1.6 and (p - pts[-1]).dot(pts[-1] - pts[-2]) < -0.2:
		var shorter := pts.size() - 1
		t.pts.resize(shorter)
		t.s.resize(shorter)
		return
	if step < 1.0:
		return
	t.pts.append(p)
	t.s.append(float(t.s[-1]) + step)
	if t.pts.size() > TRAIL_MAX:
		t.pts = t.pts.slice(200)
		t.s = t.s.slice(200)


func _drive(i: int, o: Dictionary, dt: float) -> void:
	var me := sense(i)
	if me.is_empty():
		return
	var t := _target_of(i, o)
	if t == i:
		o.status = Loc.t("Nobody to follow: it is the player's own car.", "Не за кем: это машина самого игрока.")
		sim.ai_drive(i, 0.0, 0.5, 0.0, 1)
		return
	var tow := int(o.mode) == Mode.TOW
	var engine: bool = not tow or bool(o.help)
	if not o.taken:
		sim.ai_take(i, engine)
		o.taken = true
		o.yaw = atan2(me.dir.x, me.dir.z)
		if o.kmax <= 0.0:
			o.kmax = 0.45 / maxf(1.5, (me.front as Vector3).distance_to(me.rear))
	if (me.up as Vector3).y < 0.35:
		o.status = Loc.t("Overturned.", "Перевернулась.")
		sim.ai_drive(i, 0.0, 0.0, 0.0, 0)
		return
	if not tow and not me.has_engine:
		o.status = Loc.t("It has no engine: only the tow mode will do.", "Двигателя нет: подойдёт только режим буксировки.")
		return
	if engine and me.has_engine and not me.engine_on:
		o.retry_t -= dt
		if o.retry_t <= 0.0:
			o.retry_t = 2.0
			sim.ai_take(i, true)
		if not tow:
			o.status = Loc.t("The engine does not start.", "Двигатель не заводится.")
			return
	_learn(me, o, dt)
	var you := sense(t)
	if you.is_empty():
		return
	var flat: Vector3 = you.rear - me.rear
	flat.y = 0.0
	match int(o.mode):
		Mode.TOW:
			_tow(i, t, me, you, o, dt)
		Mode.FLEE:
			_flee(i, me, you, flat, o, dt)
		_:
			_pursue(i, t, me, you, o, dt)


## The turning circle: curvature per unit of steering as it is now (less at speed, on ice, with a load).
func _learn(me: Dictionary, o: Dictionary, dt: float) -> void:
	var yaw := atan2(-me.dir.x, -me.dir.z)
	var v: float = me.vel.dot(me.dir)
	if o.has("was_yaw") and dt > 0.0 and absf(me.steer) > 0.12 and absf(v) > 1.5 and me.vel.angle_to(me.dir * signf(v)) < 0.2:
		var k := -angle_difference(float(o.was_yaw), yaw) / (dt * v * float(me.steer))
		var length := maxf(1.5, (me.front as Vector3).distance_to(me.rear))
		if k > 0.0:
			o.kmax = lerpf(o.kmax, clampf(k, 0.06 / length, 1.1 / length), minf(1.0, dt * 1.4))
	o.was_yaw = yaw


# ------------------------------------------------------------------------------- modes

func _pursue(i: int, t: int, me: Dictionary, you: Dictionary, o: Dictionary, dt: float) -> void:
	var manner := int(o.manner)
	var chase := int(o.mode) == Mode.CHASE
	var v: float = me.vel.dot(me.dir)
	var path := _path(o, t, me)
	var behind := _train_tail(t, you)
	var gap: float = path.left - float(me.nose) - behind
	var limit := float(o.speed) / 3.6
	var point: Vector3 = path.point
	var straight: float = Vector2(you.rear.x - me.rear.x, you.rear.z - me.rear.z).length()
	var open := false
	var think := _think(o, dt)
	if chase:
		# Nothing in between: cut the corner and aim at where the target will be.
		var lead := clampf(straight / maxf(v, 8.0), 0.0, 1.4) if you.vel.length() > 2.0 else 0.0
		var aim: Vector3 = you.rear + you.dir * (float(you.nose) - float(you.tail)) * 0.5 + you.vel * lead
		var need := maxf(3.0, straight - float(me.nose) - 1.0)
		if think:
			var seen: PackedFloat32Array = sim.ai_probe(i, PackedFloat32Array([_bearing(me, aim)]), minf(need, 60.0), t)
			o.open = seen[0] >= minf(need, 60.0) - 3.0
		open = o.get("open", false)
		if open:
			point = aim
			gap = straight - float(me.nose) - behind
	var off_track: bool = not open and path.off > 9.0
	if off_track:
		# Away from the track: get to it first, round whatever stands in the way.
		if think:
			_pick_way(i, me, o, _bearing(me, point), t, false)
		point = me.rear + Vector3(sin(o.yaw), 0.0, cos(o.yaw)) * 14.0
		limit = minf(limit, _stop_speed(float(o.clear) - 3.0, BRAKING[manner]) + 1.5)
	var target_speed := maxf(0.0, you.vel.dot(you.dir))
	var room := gap - float(o.dist)
	var want := limit
	if not chase or float(o.dist) > 0.5:
		if room > 0.0:
			want = minf(target_speed + 0.55 * room, sqrt(target_speed * target_speed + 1.2 * BRAKING[manner] * room))
		else:
			want = target_speed + 0.7 * room
		if target_speed < 0.4 and room < 0.6:
			want = 0.0
	if not open and not off_track:
		want = minf(want, float(path.bend))
	want = clampf(want, 0.0, limit)
	o.status = Loc.t("%d km/h, %d m to the target", "%d км/ч, до цели %d м") % [int(absf(v) * 3.6), int(maxf(0.0, gap))]
	_go(i, me, o, point, want, dt)


func _flee(i: int, me: Dictionary, you: Dictionary, flat: Vector3, o: Dictionary, dt: float) -> void:
	var manner := int(o.manner)
	var gap := maxf(0.0, flat.length() - float(me.tail) - float(you.nose))
	if _think(o, dt):
		_pick_way(i, me, o, _bearing(me, me.rear - flat), -1, true)
	var limit := float(o.speed) / 3.6
	var want := minf(limit, _stop_speed(float(o.clear) - 4.0, BRAKING[manner]) + 1.0)
	# It never runs out of the picture: past the set distance it waits for the pursuer.
	if float(o.dist) > 0.5:
		want = minf(want, maxf(0.0, you.vel.length() + 0.5 * (float(o.dist) - gap)))
	o.status = Loc.t("%d km/h, %d m ahead", "%d км/ч, отрыв %d м") % [int(me.vel.length() * 3.6), int(gap)]
	_go(i, me, o, me.rear + Vector3(sin(o.yaw), 0.0, cos(o.yaw)) * maxf(9.0, me.vel.length() * 0.9), want, dt)


func _tow(i: int, t: int, me: Dictionary, you: Dictionary, o: Dictionary, dt: float) -> void:
	var rope := rope_between(i, t)
	if rope.is_empty():
		o.status = Loc.t("Waiting for the rope.", "Ждёт трос.")
		o.at = -1.0
		sim.ai_drive(i, 0.0, 0.6, 0.0, 1)
		return
	# Hooked by the tail it rolls backwards: the same geometry, only the gear differs.
	var mine: Vector3 = rope.mine
	var back: bool = (mine - me.rear).dot(me.dir) < 0.0
	var heading: Vector3 = -me.dir if back else me.dir
	var v: float = me.vel.dot(heading)
	var path := _path(o, t, me)
	var steer := _steer_to(me, o, path.point)
	var pull := mine.distance_to(rope.other) / maxf(0.5, float(rope.rest))
	var target_speed := maxf(0.0, you.vel.dot(you.dir))
	var throttle := 0.0
	var brake := 0.0
	if pull < 0.9 and v > target_speed + 0.2:
		brake = clampf((v - target_speed) * 0.35 + (0.9 - pull) * 1.5, 0.0, 1.0)
	elif target_speed < 0.2 and v < 0.3 and pull < 0.97:
		brake = 0.5
	elif bool(o.help) and me.has_engine and me.engine_on and pull > 0.94:
		var want := target_speed + 0.4
		if float(you.throttle) > 0.15:
			want = maxf(want, 1.5)      # stuck: both pull
		want = minf(want, float(o.speed) / 3.6)
		throttle = clampf((want - v) * 0.45, 0.0, 0.85) if float(you.throttle) > 0.05 or target_speed > 0.4 else 0.0
	o.status = Loc.t("On the rope, %d km/h", "На тросе, %d км/ч") % int(absf(v) * 3.6)
	if back:
		o.status += Loc.t(" (backwards: hooked by the tail)", " (задом: зацеплена сзади)")
	var gear := 0
	if bool(o.help):
		gear = -1 if back else 1
	sim.ai_drive(i, throttle, brake, steer, gear)


## The rope between the two cars, or between their trailers.
func rope_between(i: int, t: int) -> Dictionary:
	var ours := _train(i)
	var theirs := _train(t)
	for r: Dictionary in sim.get_active_tethers():
		var a := int(r.actor_a)
		var b := int(r.actor_b)
		if ours.has(a) and theirs.has(b):
			return {"mine": r.pos_a, "other": r.pos_b, "rest": r.rest_len, "id": r.id}
		if ours.has(b) and theirs.has(a):
			return {"mine": r.pos_b, "other": r.pos_a, "rest": r.rest_len, "id": r.id}
	return {}


func _train(i: int) -> PackedInt32Array:
	var out := PackedInt32Array([i])
	var k := 0
	while k < out.size() and k < 6:
		for c in sim.get_coupled_actors(out[k]):
			if not out.has(c):
				out.append(c)
		k += 1
	return out


## From the target's rear axle to the very end of it, its trailers included.
func _train_tail(t: int, you: Dictionary) -> float:
	var tail := float(you.tail)
	for c in _train(t):
		if c != t:
			var s := sense(c)
			if not s.is_empty():
				tail = maxf(tail, (you.rear as Vector3).distance_to(s.rear) + float(s.tail))
	return tail


# ------------------------------------------------------------------------------- way

func _think(o: Dictionary, dt: float) -> bool:
	o.think_t -= dt
	if o.think_t > 0.0:
		return false
	o.think_t = 0.2
	return true


## Place on the target's track. point: where to steer, left: metres of track up to the target's rear axle,
## off: how far the car is from the track, bend: the speed the bends ahead allow (m/s).
func _path(o: Dictionary, t: int, me: Dictionary) -> Dictionary:
	var id := uid(t)
	var trail: Dictionary = _trails[id]
	var pts: PackedVector3Array = trail.pts
	var s: PackedFloat32Array = trail.s
	var here: Vector3 = me.rear
	var n := pts.size()
	# The place is kept as a path length, it survives the cutting of old points.
	var from := 0
	var to := n
	var kept: bool = o.trail == id and float(o.get("off", 0.0)) < 9.0
	if kept and float(o.at) >= s[0] and float(o.at) <= s[-1] + 0.01:
		from = maxi(0, s.bsearch(float(o.at)) - 1)
		to = mini(n, from + 14)
	var best := INF
	var k := from
	for j in range(from, to):
		var d := Vector2(pts[j].x - here.x, pts[j].z - here.z).length_squared()
		if not kept:
			d = maxf(d, 30.0)      # of several passes close by, the last one
		if d < best or d == best and not kept:
			best = d
			k = j
	o.trail = id
	o.at = s[k]
	var off := Vector2(pts[k].x - here.x, pts[k].z - here.z).length()
	o.off = off
	var speed: float = me.vel.length()
	var length := (me.front as Vector3).distance_to(me.rear)
	var ahead := length + 1.2 + speed * (0.42 if int(o.mode) != Mode.TOW else 0.3)
	var last: Vector3 = trail.last
	var left := s[-1] - s[k] + pts[-1].distance_to(last) + maxf(0.0, off - 1.5)
	var point := last
	var j := k
	while j < n and pts[j].distance_to(here) < ahead:
		j += 1
	if j < n:
		point = pts[j]
	# Bends: each allows a speed, and there is some way left to brake to it.
	var manner := int(o.manner)
	var side := minf(float(LATERAL[manner]), 5.5 * maxf(0.4, float(me.half_track)) / maxf(0.3, float(me.cog_height)))
	var bend := INF
	var reach: float = speed * speed / (2.0 * BRAKING[manner]) + 12.0
	var q := k
	while q + 6 < n and s[q] - s[k] < reach:
		var a := pts[q + 3] - pts[q]
		var b := pts[q + 6] - pts[q + 3]
		var turn := absf(Vector2(a.x, a.z).angle_to(Vector2(b.x, b.z)))
		var curve := turn / maxf(1.0, s[q + 3] - s[q])
		if curve > 0.004:
			bend = minf(bend, sqrt(side / curve + 2.0 * BRAKING[manner] * maxf(0.0, s[q] - s[k] - 2.0)))
		q += 2
	return {"point": point, "left": left, "off": off, "bend": bend}


static func _stop_speed(way: float, braking: float) -> float:
	return sqrt(2.0 * braking * maxf(0.0, way))


## Angle to a point from the nose, positive to the right.
func _bearing(me: Dictionary, point: Vector3) -> float:
	var to: Vector3 = point - me.rear
	var right: Vector3 = (me.dir as Vector3).cross(Vector3.UP)
	return atan2(to.dot(right), to.x * me.dir.x + to.z * me.dir.z)


## Looks around and keeps the best heading in o.yaw (world, sin = x, cos = z) and the free way along it in o.clear.
func _pick_way(i: int, me: Dictionary, o: Dictionary, aim: float, ignore: int, roads: bool) -> void:
	var fan := PackedFloat32Array(FAN)
	if absf(aim) < 1.7:
		fan.append(aim)
	var reach: float = clampf(20.0 + me.vel.length() * 1.8, 25.0, 70.0)
	var seen: PackedFloat32Array = sim.ai_probe(i, fan, reach, ignore)
	var nose_yaw := atan2(me.dir.x, me.dir.z)
	var best := -INF
	for k in fan.size():
		var clear := seen[2 * k]
		var h := fan[k]
		var score := 1.5 * minf(clear / minf(reach, 40.0), 1.0) + 0.5 * cos(h - aim) - 0.22 * absf(h)
		score -= 0.2 * absf(angle_difference(nose_yaw - h, o.yaw))
		if roads:
			score += 0.6 * seen[2 * k + 1]
		else:
			score += 0.7 * cos(h - aim)
		if clear < 7.0:
			score -= 1.5
		if score > best:
			best = score
			o.next_yaw = nose_yaw - h
			o.clear = clear
	o.yaw = o.next_yaw


# ------------------------------------------------------------------------------- wheel and pedals

func _steer_to(me: Dictionary, o: Dictionary, point: Vector3) -> float:
	var to: Vector3 = point - me.rear
	to.y = 0.0
	var right := (me.dir as Vector3).cross(Vector3.UP).normalized()
	var curve := 2.0 * to.dot(right) / maxf(4.0, to.length_squared())
	return clampf(curve / maxf(0.005, o.kmax), -1.0, 1.0)


func _go(i: int, me: Dictionary, o: Dictionary, point: Vector3, want: float, dt: float) -> void:
	var v: float = me.vel.dot(me.dir)
	var bearing := _bearing(me, point)
	var steer := _steer_to(me, o, point)
	if absf(bearing) > PI * 0.5:
		steer = signf(bearing)
	var trailer := not sim.get_coupled_actors(i).is_empty()

	if o.rev_t > 0.0:
		# Backing out: after an obstacle, or because the target is behind.
		o.rev_t -= dt
		if o.turning and absf(bearing) < 0.9:
			o.rev_t = 0.0
		_pedals(i, me, o, 2.6, o.rev_steer, dt, -1)
		return
	if want > 1.0 and absf(v) < 0.6:
		o.slow_t += dt
	elif absf(v) > 1.5:
		o.slow_t = 0.0
		if absf(v) > 4.0:
			o.tries = 0
	if o.slow_t > 2.2:
		o.slow_t = 0.0 if o.tries < 4 else -6.0     # do not dig itself in for ever
		o.tries += 1
		_back_out(o, 1.5 + 0.4 * (int(o.tries) % 3), -signf(steer) * minf(1.0, absf(steer) + 0.4) if absf(steer) > 0.1 else (0.6 if int(o.tries) % 2 else -0.6), false)
		return
	if o.tries >= 4 and absf(v) < 1.0:
		o.status = Loc.t("Stuck. Tow it out or reset it.", "Застряла. Вытащите тросом или восстановите.")
	if absf(bearing) > 1.9 and absf(v) < 2.5 and want > 0.5 and not trailer and point.distance_to(me.rear) < 3.0 / maxf(0.01, o.kmax):
		_back_out(o, 3.0, -signf(bearing), true)
		return
	# The grip and the turning circle set the speed of the turn it is making now.
	var curve := absf(steer) * float(o.kmax)
	if curve > 0.004:
		var side := minf(float(LATERAL[int(o.manner)]), 5.5 * maxf(0.4, float(me.half_track)) / maxf(0.3, float(me.cog_height)))
		want = minf(want, maxf(2.5, sqrt(side / curve)))
	_pedals(i, me, o, want, steer, dt, 1)


func _back_out(o: Dictionary, time: float, steer: float, turning: bool) -> void:
	o.rev_t = time
	o.rev_steer = steer
	o.turning = turning
	o.integ = 0.0


func _pedals(i: int, me: Dictionary, o: Dictionary, want: float, steer: float, dt: float, gear: int) -> void:
	var v: float = me.vel.dot(me.dir) * gear
	var err := want - v
	if v < -0.7:
		sim.ai_drive(i, 0.0, 0.8, steer, gear)      # rolling the wrong way: stop first
		return
	if want < 0.15 and absf(v) < 0.8:
		o.integ = 0.0
		sim.ai_drive(i, 0.0, 0.7, steer, gear)
		return
	o.integ = clampf(o.integ + err * dt * 0.15, -0.15, 0.7)
	var throttle := 0.0
	var brake := 0.0
	if err > -0.4:
		throttle = clampf(err * 0.3 + o.integ + 0.06, 0.0, float(THROTTLE[int(o.manner)]) * (1.0 - 0.45 * absf(steer)))
	elif err < -0.9:
		brake = clampf((-err - 0.6) * 0.4, 0.05, 1.0)
		o.integ = minf(o.integ, 0.1)
	sim.ai_drive(i, throttle, brake, steer, gear)


# ------------------------------------------------------------------------------- sound

func _sound(cars: PackedInt32Array, delta: float) -> void:
	_voices.clear()
	_hurt_t -= delta
	var look := _hurt_t <= 0.0
	if look:
		_hurt_t = 0.12
	for i in cars:
		if i == sim.get_active_vehicle_index() or order(i).is_empty():
			continue
		var s := sense(i)
		var p: Vector3 = s.get("rear", Vector3.ZERO)
		var c := {"actor": i, "x": p.x, "y": p.y, "z": p.z, "v": s.vel.length(), "acc": 1.4 * float(s.throttle),
			"rpm": float(s.rpm), "entry": main.vehicle_slots[i].get("entry", {}), "state": 0 if s.engine_on else 1}
		_voices.append(c)
		if look:
			var o := order(i)
			var hurt := int(sim.get_actor_audio_state_for(i).get("deformed", 0))
			if int(o.damage) >= 0 and hurt - int(o.damage) >= 4:
				var force := clampf((hurt - int(o.damage)) / 24.0, 0.3, 1.0)
				audio.crash(c, force)
				main.replay.record_sound(&"crash", i, force, p)
			o.damage = hurt
	audio.update(_voices, delta, float(main.time_scale))
