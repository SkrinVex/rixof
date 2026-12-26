class_name WaterSpray
extends MultiMeshInstance3D
## Water thrown up by the wheels, and by the jets of a car wash: sheets, drops and mist, one draw call. A piece of water is
## written down once, when it is born (16 numbers); from then on the shader moves it by `elapsed`. The replay writes the same
## numbers again (TireEffects.play()).

enum { SHEET, DROPS, MIST, IN_AIR = 4 }      # IN_AIR + kind: from a nozzle, not off the ground
const SIZE := 16                 # numbers a piece: s after `time`, place, speed, life, size, size at the end, kind, dice, colour
const MAX_BY_Q := [0, 120, 230, 380, 500]
const SHARE_BY_Q := [0.0, 0.42, 0.7, 1.0, 1.25]
const DRAG := Vector3(1.1, 0.45, 2.4)                  # of sheet, drops, mist, 1/s
const FALL := Vector3(-9.8 / 1.1, -9.8 / 0.45, -0.35)  # where their speed ends, m/s
const FAR := 110.0               # m from the camera
const CLEAR_WATER := Color(0.80, 0.84, 0.88)
const MUDDY_WATER := Color(0.55, 0.465, 0.37)

var quality := 2
var fresh := PackedFloat32Array()        # born since the last flush()
var _thrown := PackedFloat32Array()      # the same pieces for stop_at_vehicles()
var _owed := {}                          # "actor:wheel" -> [pieces owed: sheets, drops, mist; water it stood in]
var _next := 0
var _until := -1.0                       # when the last piece is gone
var _mat := ShaderMaterial.new()


func _init() -> void:
	name = "WaterSpray"
	_mat.shader = preload("res://assets/effects/water_spray.gdshader")
	_mat.set_shader_parameter("atlas", preload("res://assets/effects/water_spray.png"))
	_mat.set_shader_parameter("drags", DRAG)
	_mat.set_shader_parameter("falls", FALL)
	material_override = _mat
	multimesh = MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.use_colors = true
	multimesh.mesh = QuadMesh.new()
	# The transforms are not places, so the engine cannot work out where the water is.
	multimesh.custom_aabb = AABB(Vector3(-20000.0, -2000.0, -20000.0), Vector3(40000.0, 8000.0, 40000.0))
	custom_aabb = multimesh.custom_aabb
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	layers = 4
	visible = false


func set_quality(q: int) -> void:
	quality = clampi(q, 0, MAX_BY_Q.size() - 1)
	if multimesh.instance_count != MAX_BY_Q[quality]:
		multimesh.instance_count = MAX_BY_Q[quality]
		clear()


func clear() -> void:
	multimesh.visible_instance_count = 0
	visible = false
	fresh.clear()
	_thrown.clear()
	_owed.clear()
	_next = 0
	_until = -1.0


## The clock of the water; it stands and runs with the effects around it.
func show_at(time: float) -> void:
	if visible:
		_mat.set_shader_parameter("elapsed", time)
		visible = time <= _until


## Draws `pieces`, born at `time`.
func put(pieces: PackedFloat32Array, time: float) -> void:
	var cap := multimesh.instance_count
	if cap <= 0:
		return
	for i in range(0, pieces.size(), SIZE):
		var born := time + pieces[i]
		multimesh.set_instance_transform(_next, Transform3D(Vector3(pieces[i + 4], pieces[i + 5], pieces[i + 6]), Vector3(born, pieces[i + 7], pieces[i + 11]),
			Vector3(pieces[i + 8], pieces[i + 9], pieces[i + 10]), Vector3(pieces[i + 1], pieces[i + 2], pieces[i + 3])))
		multimesh.set_instance_color(_next, Color(pieces[i + 12], pieces[i + 13], pieces[i + 14], pieces[i + 15]))
		_next += 1
		if multimesh.visible_instance_count < _next:
			multimesh.visible_instance_count = _next
		_next %= cap
		_until = maxf(_until, born + pieces[i + 7])
	visible = _until > time
	_mat.set_shader_parameter("elapsed", time)


## What has been born since the last call. Water that flies against a vehicle ends there: at the floor, the wheel arch, the sill.
func flush(sim: RoRSimulationNode) -> PackedFloat32Array:
	var got := fresh
	var lives := sim.stop_at_vehicles(_thrown)
	for i in lives.size():
		if int(got[i * SIZE + 10]) % IN_AIR != MIST:      # that drifts around what is in its way
			got[i * SIZE + 7] = lives[i]
	fresh = PackedFloat32Array()
	_thrown = PackedFloat32Array()
	return got


func add(kind: int, at: Vector3, speed: Vector3, life: float, size: float, size_end: float, col: Color, late := 0.0) -> void:
	fresh.append_array([late, at.x, at.y, at.z, speed.x, speed.y, speed.z, life, size, size_end, kind, randf(), col.r, col.g, col.b, col.a])
	var k := kind % IN_AIR
	_thrown.append_array([late, at.x, at.y, at.z, speed.x, speed.y, speed.z, life, DRAG[k], FALL[k]])


## A wheel that touches the ground (get_wheel_contacts_for). water: 0..1, how much of it stands there; wet: 0..1, how wet the
## road is; tint: the colour of that water.
func wheel(key: String, c: Dictionary, water: float, wet: float, tint: Color, delta: float) -> void:
	var had: Array = _owed.get_or_add(key, [randf(), randf(), randf(), 0.0])
	var before: float = had[3]
	had[3] = water
	if quality <= 0 or water < 0.03 and wet < 0.05:
		return
	var speed := Vector3(c.vel.x, 0.0, c.vel.z)
	var pace := speed.length()
	var spin := float(c.get("wheel_speed_ms", 0.0)) - pace
	if pace < 0.9 and spin < 2.0:
		return
	var way := speed / pace if pace > 0.3 else Vector3(c.right.z, 0.0, -c.right.x)
	var side := way.cross(Vector3.UP).normalized()
	var half := float(c.get("width", 0.22)) * 0.5
	var at: Vector3 = c.pos
	var force := pow(clampf((pace - 0.8) / 17.0, 0.0, 1.0), 0.85)
	var share: float = SHARE_BY_Q[quality]
	# The rear wheels run where the front ones have pushed the water away.
	var path := 1.0 if c.get("is_front", true) else 0.62
	if water >= 0.03 and pace >= 0.9:
		var burst := 0.0
		if water > before + 0.2 and pace > 2.2:
			burst = (water - before) * (4.0 + 12.0 * force) * share      # it runs into the pool
		had[0] += (delta * water * (9.0 + 50.0 * force) * path) * share + burst
		had[1] += (delta * water * (12.0 + 46.0 * force) * path) * share + burst * 0.8
		var n := mini(int(had[0]), 14)
		had[0] = minf(had[0] - n, 1.0)
		for k in n:
			var late := -randf() * delta
			var s := -1.0 if (k + _next) & 1 == 0 else 1.0
			var hard := randf_range(0.55, 1.12)
			var v := way * pace * randf_range(0.35, 0.92) + side * s * (0.7 + 5.4 * force) * hard + Vector3.UP * (0.8 + 3.3 * force) * randf_range(0.45, 1.1)
			var size := (0.10 + 0.16 * force) * randf_range(0.75, 1.2)
			add(SHEET, at + speed * late + side * s * half * randf_range(0.5, 1.1) + way * randf_range(-0.10, 0.22) + Vector3.UP * 0.03, v, clampf(v.y * 0.21 + 0.16, 0.22, 0.95), size, size + (0.14 + 0.62 * force) * randf_range(0.7, 1.2),
				Color(tint, randf_range(0.45, 0.8) * lerpf(0.75, 1.0, water)), late)
		n = mini(int(had[1]), 14)
		had[1] = minf(had[1] - n, 1.0)
		for k in n:
			var late := -randf() * delta
			var s := -1.0 if (k + _next) & 1 == 0 else 1.0
			var v := way * pace * randf_range(0.25, 1.0) + side * s * (0.5 + 5.0 * force) * randf_range(0.3, 1.4) + Vector3.UP * (1.0 + 4.0 * force) * randf_range(0.4, 1.15)
			var size := (0.08 + 0.10 * force) * randf_range(0.7, 1.3)
			add(DROPS, at + speed * late + side * s * half * randf_range(0.0, 1.1) + Vector3.UP * 0.04, v, clampf(v.y * 0.22 + 0.15, 0.25, 1.15), size, size + 0.12 + 0.34 * force, Color(tint, randf_range(0.7, 0.95)), late)
	# A spinning wheel shovels it out behind itself.
	if water >= 0.03 and spin > 2.0:
		had[1] += delta * water * minf(spin, 14.0) * 3.4 * share
		var n := mini(int(had[1]), 8)
		had[1] = minf(had[1] - n, 1.0)
		for k in n:
			var late := -randf() * delta
			var v := way * (pace - minf(spin, 14.0) * randf_range(0.2, 0.55)) + side * randf_range(-1.0, 1.0) + Vector3.UP * minf(spin, 14.0) * randf_range(0.12, 0.38)
			add(DROPS, at + speed * late - way * 0.12 + side * randf_range(-half, half) + Vector3.UP * 0.06, v, clampf(v.y * 0.22 + 0.15, 0.25, 1.0), 0.09, 0.42, Color(tint, 0.85), late)
	# On a wet road the tread lifts a film of water that hangs behind the car as mist.
	if wet >= 0.05 and pace > 7.0:
		var fast := smoothstep(7.0, 30.0, pace)
		had[2] += delta * maxf(wet, water) * (4.0 + 22.0 * fast) * share
		var n := mini(int(had[2]), 5)
		had[2] = minf(had[2] - n, 1.0)
		for k in n:
			var late := -randf() * delta
			if k & 1 == 0 or quality <= 1:
				var v := way * pace * randf_range(0.45, 0.68) + side * randf_range(-0.9, 0.9) + Vector3.UP * (0.6 + 1.5 * fast) * randf_range(0.5, 1.2)
				add(MIST, at + speed * late - way * 0.25 + Vector3.UP * 0.12, v, randf_range(0.7, 1.15), 0.16, 0.75 + 0.85 * fast, Color(tint.lerp(Color(0.80, 0.83, 0.86), 0.5), (0.10 + 0.17 * fast) * maxf(wet, water)), late)
			else:
				var v := way * pace * randf_range(0.35, 0.80) + side * randf_range(-0.8, 0.8) + Vector3.UP * (0.6 + 2.6 * fast) * randf_range(0.4, 1.2)
				add(DROPS, at + speed * late - way * 0.18 + side * randf_range(-half, half) + Vector3.UP * 0.05, v, clampf(v.y * 0.22 + 0.15, 0.2, 0.8), 0.07, 0.30, Color(tint, 0.42 * maxf(wet, water)), late)
