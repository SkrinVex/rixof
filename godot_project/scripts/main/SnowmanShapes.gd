extends RefCounted
## Which snowmen there are and what they wear. Everything is made here from numbers, no model files: a thing is a list of
## triangles in metres with its colour in the vertices, and the physics (core/Snowmen.h) gets its place, its box and how firmly
## it sits. A new kind is one more line in KINDS, a new thing one more function and its line in thing().

const KINDS: Array[Dictionary] = [
	{"id": "classic", "en": "Classic, with a bucket", "ru": "Классический, с ведром", "radius": [0.45, 0.32, 0.22],
		"wears": ["bucket", "nose", "eyes", "smile", "buttons", "arms", "broom"]},
	{"id": "hat", "en": "Bobble hat", "ru": "В шапке", "radius": [0.44, 0.32, 0.225],
		"wears": ["hat:red", "nose", "eyes", "smile", "buttons", "arms", "mittens:red"]},
	{"id": "scarf", "en": "Scarf", "ru": "В шарфе", "radius": [0.46, 0.33, 0.225],
		"wears": ["scarf:green", "nose", "eyes", "smile", "arms"]},
	{"id": "warm", "en": "Hat and scarf", "ru": "В шапке и шарфе", "radius": [0.44, 0.32, 0.22],
		"wears": ["hat:blue", "scarf:blue", "nose", "eyes", "smile", "buttons", "arms", "mittens:blue"]},
	{"id": "gent", "en": "Gentleman", "ru": "Джентльмен", "radius": [0.43, 0.32, 0.215],
		"wears": ["tophat", "bowtie", "nose", "eyes", "smile", "buttons", "arms"]},
	{"id": "newyear", "en": "New Year", "ru": "Новогодний", "radius": [0.46, 0.33, 0.23],
		"wears": ["santa", "scarf:red", "nose", "eyes", "smile", "buttons", "arms", "mittens:red"]},
	{"id": "racer", "en": "Racer", "ru": "Гонщик", "radius": [0.43, 0.32, 0.22],
		"wears": ["helmet", "scarf:race", "nose", "eyes", "smile", "arms"]},
	{"id": "beach", "en": "On holiday", "ru": "Отпускник", "radius": [0.44, 0.33, 0.225],
		"wears": ["straw", "shades", "nose", "smile", "buttons", "arms"]},
	{"id": "plain", "en": "Plain", "ru": "Простой", "radius": [0.45, 0.32, 0.22],
		"wears": ["nose", "eyes", "smile", "arms"]},
	{"id": "kid", "en": "Little one, two balls", "ru": "Малыш, два шара", "radius": [0.36, 0.24],
		"wears": ["hat:yellow", "nose", "eyes", "smile", "arms"]},
	{"id": "cone", "en": "Road worker, two balls", "ru": "Дорожник, два шара", "radius": [0.42, 0.28],
		"wears": ["cone", "nose", "eyes", "smile", "arms"]},
]

const YARN := {
	"red": [Color(0.62, 0.05, 0.05), Color(0.86, 0.83, 0.78)],
	"blue": [Color(0.06, 0.15, 0.42), Color(0.72, 0.80, 0.88)],
	"green": [Color(0.05, 0.28, 0.14), Color(0.78, 0.62, 0.16)],
	"yellow": [Color(0.86, 0.52, 0.04), Color(0.12, 0.20, 0.38)],
	"race": [Color(0.03, 0.03, 0.035), Color(0.88, 0.88, 0.86)],
}
const COAL := Color(0.022, 0.022, 0.026)
const BARK := Color(0.115, 0.070, 0.042)
const WOOL := Color(0.86, 0.86, 0.84)

var _pos := PackedVector3Array()
var _normal := PackedVector3Array()
var _color := PackedColorArray()
var _uv := PackedVector2Array()         # along the yarn, for the stitches
var _look := PackedVector2Array()       # roughness, metal
var _index := PackedInt32Array()
var _rng := RandomNumberGenerator.new()


static func title(kind: int) -> String:
	return Loc.t(KINDS[kind].en, KINDS[kind].ru)


static func find(id: String) -> int:
	for i in KINDS.size():
		if KINDS[i].id == id:
			return i
	return -1


## What the kind wears: [{ball, at, turn, box, corners, mass, hold, melt, limp, mesh: arrays}]. `at` is counted from the centre of its ball.
func things(kind: int) -> Array[Dictionary]:
	var list: Array[Dictionary] = []
	var k: Dictionary = KINDS[kind]
	var r: Array = k.radius
	var head := r.size() - 1
	_rng.seed = 40 + kind
	var mitten: Array = []
	for w: String in k.wears:
		if w.begins_with("mittens"):
			mitten = YARN[w.get_slice(":", 1)]
	for w: String in k.wears:
		var yarn: Array = YARN.get(w.get_slice(":", 1), YARN.red)
		var h: float = r[head]
		match w.get_slice(":", 0):
			"nose":
				_carrot(h)
				_put(list, head, Vector3(0.0, 0.01, h * 0.90), Basis(Vector3.RIGHT, 0.10), 0.07, 2.4, 0.74)
			"eyes":
				for side: float in [1.0, -1.0]:
					_lump(h * 0.105, COAL)
					_put(list, head, Vector3(side * 0.36, 0.30, 0.90).normalized() * h * 0.985, _any(), 0.03, 2.0, 0.80)
			"smile":
				for i in 5:
					var a := deg_to_rad(-34.0 + 17.0 * i)
					_lump(h * 0.062, COAL)
					_put(list, head, Vector3(sin(a) * 0.62, -0.50 + 0.16 * absf(sin(a)) * 1.6, 0.80).normalized() * h * 0.99, _any(), 0.012, 1.8, 0.83)
			"buttons":
				for i in 3:
					var a := deg_to_rad(30.0 - 27.0 * i)
					_lump(0.030, COAL)
					_put(list, head - 1, Vector3(0.0, sin(a), cos(a)) * r[head - 1] * 0.985, _any(), 0.05, 2.0, 0.80)
			"arms":
				var ball := head - 1 if head > 1 else 0
				for side: float in [1.0, -1.0]:
					_branch(r[ball] * 1.55, mitten)
					var out := Basis(Vector3.BACK, -side * deg_to_rad(58.0 + _rng.randf_range(-12.0, 12.0))) * Basis(Vector3.UP, _rng.randf_range(-0.5, 0.5) + (PI if side < 0.0 else 0.0))
					var way := Vector3(side, 0.36, 0.08).normalized()
					_put(list, ball, way * r[ball] * 0.86, out, 0.35, 1.5, 0.66)
			"broom":
				_broom()
				_put(list, 1, Vector3(-r[1] * 1.55, -r[1] * 0.55 - 0.42, 0.13), Basis(Vector3.BACK, 0.10) * Basis(Vector3.RIGHT, 0.05), 0.9, 0.8, 0.86)
			"bucket":
				_bucket(h)
				_put(list, head, Vector3(0.0, h * 0.62, -h * 0.05), Basis(Vector3.BACK, 0.20) * Basis(Vector3.RIGHT, -0.08), 1.2, 0.9, 0.60)
			"hat":
				_hat(h, yarn)
				_put(list, head, Vector3(0.0, h * 0.30, -h * 0.02), Basis(Vector3.BACK, -0.10) * Basis(Vector3.RIGHT, -0.16), 0.18, 1.3, 0.58, 0.45)
			"tophat":
				_top_hat(h)
				_put(list, head, Vector3(0.0, h * 0.74, 0.0), Basis(Vector3.BACK, 0.13) * Basis(Vector3.RIGHT, -0.08), 0.3, 1.0, 0.62)
			"santa":
				_santa(h)
				_put(list, head, Vector3(0.0, h * 0.36, 0.0), Basis(Vector3.RIGHT, -0.14), 0.2, 1.3, 0.58, 0.55)
			"cone":
				_traffic_cone()
				_put(list, head, Vector3(0.0, h * 0.86, 0.0), Basis(Vector3.BACK, 0.09), 1.6, 0.9, 0.62)
			"straw":
				_straw(h)
				_put(list, head, Vector3(0.0, h * 0.56, 0.0), Basis(Vector3.BACK, -0.10) * Basis(Vector3.RIGHT, -0.14), 0.15, 0.9, 0.62)
			"helmet":
				_helmet(h)
				_put(list, head, Vector3.ZERO, Basis(Vector3.RIGHT, -0.10), 1.3, 1.6, 0.55)
			"shades":
				_shades(h)
				_put(list, head, Vector3.ZERO, Basis.IDENTITY, 0.05, 1.5, 0.76)
			"scarf":
				_scarf(r[head - 1], h, yarn, w.ends_with("race"))
				_put(list, head - 1, Vector3.ZERO, Basis.IDENTITY, 0.35, 3.4, 0.62, 0.78)
			"bowtie":
				_bow(h)
				_put(list, head - 1, Vector3(0.0, sin(1.0), cos(1.0)) * r[head - 1] * 1.03, Basis(Vector3.RIGHT, -0.42), 0.05, 1.8, 0.78)
	return list


func _put(list: Array[Dictionary], ball: int, at: Vector3, turn: Basis, mass: float, hold: float, melt: float, limp := 0.0) -> void:
	for i in range(0, _index.size(), 3):        # every triangle faces where its normals point
		var a := _index[i]
		var b := _index[i + 1]
		var c := _index[i + 2]
		if (_pos[c] - _pos[a]).cross(_pos[b] - _pos[a]).dot(_normal[a] + _normal[b] + _normal[c]) < 0.0:
			_index[i + 1] = c
			_index[i + 2] = b
	var box := AABB(_pos[0], Vector3.ZERO)
	for p in _pos:
		box = box.expand(p)
	# The physics works with the middle of the box.
	var mid := box.get_center()
	for i in _pos.size():
		_pos[i] -= mid
	box.position -= mid
	var corners := PackedVector3Array()
	for x in range(-1, 2):
		for y in range(-1, 2):
			for z in range(-1, 2):
				var d := Vector3(x, y, z)
				var best := _pos[0]
				for p in _pos:
					if p.dot(d) > best.dot(d):
						best = p
				if d != Vector3.ZERO and not Array(corners).any(func(c: Vector3) -> bool: return c.distance_to(best) < 0.006):
					corners.append(best)
	list.append({"corners": corners, "ball": ball, "at": at + turn * mid, "turn": turn.get_rotation_quaternion(), "box": box, "mass": mass, "hold": hold, "melt": melt, "limp": limp,
		"mesh": {"pos": _pos, "normal": _normal, "color": _color, "uv": _uv, "look": _look, "index": _index}})
	_pos = PackedVector3Array()
	_normal = PackedVector3Array()
	_color = PackedColorArray()
	_uv = PackedVector2Array()
	_look = PackedVector2Array()
	_index = PackedInt32Array()


func _any() -> Basis:
	return Basis.from_euler(Vector3(_rng.randf() * TAU, _rng.randf() * TAU, _rng.randf() * TAU))


# ---------------------------------------------------------------- the things

func _carrot(h: float) -> void:
	var tone := Color(0.90, 0.30, 0.03)
	var line: Array[Vector3] = []
	var wide := PackedFloat32Array()
	var tones := PackedColorArray()
	for i in 13:
		var t := i / 12.0
		line.append(Vector3(sin(t * 2.0) * 0.012, -t * t * 0.018, t * h * 0.95))
		wide.append(lerpf(h * 0.135, h * 0.018, pow(t, 0.85)) * (1.0 + (0.05 if i % 3 == 1 else 0.0)))
		tones.append(tone * (0.72 if i % 3 == 2 else 1.0))
	_tube(line, wide, tones, 10, Vector2(0.62, 0.0), true)


func _lump(r: float, tone: Color) -> void:
	_ball(Vector3.ZERO, Vector3(r, r * 0.86, r * 0.92), tone, 6, Vector2(0.55, 0.0), 0.22)


## A stick that grows along y, with two twigs; the mitten sits on its end.
func _branch(length: float, mitten: Array) -> void:
	var bend := _rng.randf_range(-0.05, 0.05)
	var at := func(t: float) -> Vector3: return Vector3(bend * sin(t * PI) + 0.012 * sin(t * 11.0), t * length, 0.010 * sin(t * 7.0 + 1.0))
	var line: Array[Vector3] = []
	var wide := PackedFloat32Array()
	var tones := PackedColorArray()
	for i in 8:
		var t := i / 7.0
		line.append(at.call(t))
		wide.append(lerpf(0.017, 0.008, t) * (1.0 + _rng.randf_range(-0.12, 0.12)))
		tones.append(BARK * _rng.randf_range(0.8, 1.3))
	_tube(line, wide, tones, 6, Vector2(0.92, 0.0), true)
	for k in (1 if not mitten.is_empty() else 3):
		var from: Vector3 = at.call(0.62 + 0.16 * k)
		var way := Vector3((1.0 if k % 2 == 0 else -1.0) * _rng.randf_range(0.55, 0.8), 1.0, _rng.randf_range(-0.4, 0.4)).normalized() * length * _rng.randf_range(0.22, 0.30)
		_tube([from, from + way * 0.55 + Vector3(0.0, -0.006, 0.0), from + way], PackedFloat32Array([0.0085, 0.0065, 0.004]), PackedColorArray([BARK, BARK * 1.2, BARK * 1.35]), 5, Vector2(0.92, 0.0), true)
	if not mitten.is_empty():
		var top: Vector3 = at.call(1.0)
		_ball(top + Vector3(0.0, 0.055, 0.0), Vector3(0.050, 0.075, 0.032), mitten[0], 8, Vector2(0.95, 0.0), 0.05, 1.0)
		_ball(top + Vector3(0.050, 0.030, 0.0), Vector3(0.020, 0.042, 0.018), mitten[0], 6, Vector2(0.95, 0.0), 0.05, 1.0)
		_lathe([Vector2(0.034, -0.045), Vector2(0.040, -0.040), Vector2(0.040, -0.006), Vector2(0.032, 0.0)], [mitten[1], mitten[1], mitten[1]], 12, Vector2(0.95, 0.0), top, 1.0)


func _broom() -> void:
	_tube([Vector3(0.0, 0.0, 0.0), Vector3(0.004, 0.55, 0.0), Vector3(0.0, 1.12, 0.003)], PackedFloat32Array([0.014, 0.014, 0.012]), PackedColorArray([Color(0.36, 0.25, 0.14), Color(0.40, 0.28, 0.16), Color(0.36, 0.25, 0.14)]), 7, Vector2(0.8, 0.0), true)
	for i in 46:         # besom: twigs tied round the upper end
		var a := i * 2.39996
		var r := sqrt((i + 0.5) / 46.0)
		var foot := Vector3(cos(a) * 0.022 * r, 1.04, sin(a) * 0.022 * r)
		var tip := Vector3(cos(a) * 0.105 * r, 1.50 + _rng.randf_range(-0.05, 0.05) - 0.05 * r, sin(a) * 0.085 * r)
		var tone := Color(0.30, 0.19, 0.09) * _rng.randf_range(0.6, 1.35)
		_tube([foot, foot.lerp(tip, 0.45) + Vector3(cos(a), 0.0, sin(a)) * 0.012, tip], PackedFloat32Array([0.0055, 0.005, 0.0025]), PackedColorArray([tone, tone, tone * 1.2]), 3, Vector2(0.95, 0.0), false)
	_lathe([Vector2(0.030, 1.075), Vector2(0.034, 1.085), Vector2(0.034, 1.115), Vector2(0.030, 1.125)], [Color(0.55, 0.42, 0.22), Color(0.55, 0.42, 0.22), Color(0.55, 0.42, 0.22)], 10, Vector2(0.9, 0.0))


## Upside down on the head, the rim below.
func _bucket(h: float) -> void:
	var zinc := Color(0.40, 0.42, 0.44)
	var r0 := h * 0.80
	var r1 := h * 0.58
	var tall := h * 1.12
	var look := Vector2(0.48, 0.35)
	_lathe([Vector2(r0 * 0.985, 0.012), Vector2(r0 + 0.007, 0.0), Vector2(r0 + 0.009, 0.007), Vector2(r0 + 0.003, 0.014),
		Vector2(lerpf(r0, r1, 0.30), tall * 0.30), Vector2(lerpf(r0, r1, 0.33) + 0.004, tall * 0.33), Vector2(lerpf(r0, r1, 0.36), tall * 0.36),
		Vector2(r1, tall), Vector2(r1 - 0.003, tall + 0.006), Vector2(r1 - 0.010, tall + 0.004), Vector2(r1 - 0.014, tall - 0.008), Vector2(0.0, tall - 0.008)],
		[zinc * 0.6, zinc, zinc * 1.15, zinc, zinc * 1.1, zinc * 1.1, zinc * 0.95, zinc, zinc * 1.1, zinc * 0.7, zinc * 0.8], 26, look)
	_lathe([Vector2(r1 - 0.02, tall - 0.012), Vector2(r0 - 0.010, 0.012)], [zinc * 0.35], 20, Vector2(0.7, 0.6))      # inside
	var line: Array[Vector3] = []           # the handle hangs down over the face to one side
	var wide := PackedFloat32Array()
	var tones := PackedColorArray()
	for i in 15:
		var a := PI * i / 14.0
		line.append(Vector3(cos(a) * (r0 + 0.006), 0.035 - sin(a) * 0.05, -sin(a) * r0 * 1.10))
		wide.append(0.0042)
		tones.append(zinc * 0.8)
	_tube(line, wide, tones, 5, look, true)


func _hat(h: float, yarn: Array) -> void:
	var a: Color = yarn[0]
	var b: Color = yarn[1]
	var look := Vector2(0.96, 0.0)
	var shape: Array[Vector2] = []
	var tones: Array[Color] = []
	for i in 11:            # the dome, over the head
		var t := i / 10.0
		var p := Vector2(cos(t * PI * 0.5), sin(t * PI * 0.5))
		shape.append(Vector2(p.x * h * 1.045, h * 0.12 + p.y * h * 0.98))
		if i > 0:
			tones.append(b if i in [3, 5] else a)
	_lathe(shape, tones, 28, look, Vector3.ZERO, 1.0)
	_lathe([Vector2(h * 0.99, -h * 0.03), Vector2(h * 1.09, -h * 0.05), Vector2(h * 1.13, h * 0.04), Vector2(h * 1.13, h * 0.24), Vector2(h * 1.08, h * 0.31), Vector2(h * 1.0, h * 0.30)],
		[b, b, b, b, b], 28, look, Vector3.ZERO, 2.0)       # turned up edge, ribbed
	_back(0, 0)             # it may fly over the camera
	_ball(Vector3(0.0, h * 1.24, 0.0), Vector3.ONE * h * 0.27, b, 12, look, 0.30)


func _top_hat(h: float) -> void:
	var felt := Color(0.018, 0.018, 0.022)
	var r := h * 0.74
	var tall := h * 1.10
	var look := Vector2(0.62, 0.0)
	_lathe([Vector2(r * 0.95, 0.0), Vector2(r * 1.40, 0.006), Vector2(r * 1.56, 0.022), Vector2(r * 1.57, 0.029), Vector2(r * 1.40, 0.016), Vector2(r * 1.01, 0.012)],
		[felt, felt, felt, felt, felt], 30, look)
	_lathe([Vector2(r, 0.010), Vector2(r * 1.005, 0.012), Vector2(r * 0.985, 0.052), Vector2(r * 0.975, 0.054)], [Color(0.45, 0.02, 0.03), Color(0.45, 0.02, 0.03), Color(0.45, 0.02, 0.03)], 30, Vector2(0.45, 0.0))
	_lathe([Vector2(r * 0.975, 0.050), Vector2(r * 0.94, tall * 0.55), Vector2(r * 1.02, tall * 0.96), Vector2(r * 1.0, tall), Vector2(r * 0.94, tall + 0.004), Vector2(0.0, tall)],
		[felt, felt, felt * 1.3, felt * 1.3, felt], 30, look)
	_back(0, 0)


func _santa(h: float) -> void:
	var red := Color(0.60, 0.025, 0.03)
	var line: Array[Vector3] = []
	var wide := PackedFloat32Array()
	var tones := PackedColorArray()
	for i in 12:            # a cone that tips over to one side
		var t := i / 11.0
		var bend := maxf(0.0, t - 0.35) / 0.65
		line.append(Vector3(bend * bend * h * 1.05, h * 0.10 + t * h * 1.45 - bend * bend * h * 0.62, -bend * h * 0.18))
		wide.append(h * lerpf(1.03, 0.10, pow(t, 0.92)))
		tones.append(red * (0.86 if i % 4 == 2 else 1.0))
	_tube(line, wide, tones, 24, Vector2(0.92, 0.0), false)
	_back(0, 0)
	_lathe([Vector2(h * 0.96, -h * 0.04), Vector2(h * 1.12, -h * 0.05), Vector2(h * 1.18, h * 0.06), Vector2(h * 1.16, h * 0.20), Vector2(h * 1.04, h * 0.26)],
		[WOOL, WOOL, WOOL, WOOL], 30, Vector2(0.98, 0.0), Vector3.ZERO, 0.0, 0.07)
	_ball(line[11] + Vector3(h * 0.06, -h * 0.05, 0.0), Vector3.ONE * h * 0.23, WOOL, 12, Vector2(0.98, 0.0), 0.28)


func _traffic_cone() -> void:
	var orange := Color(0.92, 0.17, 0.02)
	var white := Color(0.86, 0.86, 0.84)
	var look := Vector2(0.5, 0.0)
	_block(Vector3(0.0, 0.012, 0.0), Vector3(0.30, 0.024, 0.30), orange * 0.92, look)
	_lathe([Vector2(0.115, 0.024), Vector2(0.105, 0.034), Vector2(0.087, 0.12), Vector2(0.069, 0.20), Vector2(0.057, 0.255), Vector2(0.041, 0.33), Vector2(0.027, 0.395), Vector2(0.022, 0.40), Vector2(0.0, 0.398)],
		[orange, orange, white, orange, white, orange, orange, orange * 0.5], 24, look)


func _straw(h: float) -> void:
	var straw := Color(0.72, 0.52, 0.22)
	var r := h * 0.82
	var tones: Array[Color] = []
	for i in 12:
		tones.append(straw * (0.82 if i % 2 == 0 else 1.05))
	var shape: Array[Vector2] = []
	for i in 7:
		var t := i / 6.0
		shape.append(Vector2(lerpf(h * 1.95, r, t), -h * 0.10 + 0.05 * pow(1.0 - t, 2.0) - 0.02 * sin(t * PI)))
	shape.append_array([Vector2(r * 0.99, h * 0.18), Vector2(r * 0.95, h * 0.42), Vector2(r * 0.82, h * 0.58), Vector2(r * 0.52, h * 0.66), Vector2(0.0, h * 0.67)])
	_lathe(shape, tones, 34, Vector2(0.88, 0.0), Vector3.ZERO, 1.0)
	_back(0, 0)             # the brim is seen from below
	_lathe([Vector2(r * 1.02, -h * 0.05), Vector2(r * 1.04, -h * 0.03), Vector2(r * 1.02, h * 0.14), Vector2(r * 0.99, h * 0.15)], [Color(0.05, 0.12, 0.30), Color(0.05, 0.12, 0.30), Color(0.05, 0.12, 0.30)], 34, Vector2(0.8, 0.0))


## An open-face helmet: it ends above the eyes and goes down over the back of the head.
func _helmet(h: float) -> void:
	var paint := func(p: Vector3) -> Color:
		if absf(p.x) < 0.10:
			return Color(0.86, 0.86, 0.84)
		return Color(0.02, 0.02, 0.025) if absf(p.x) < 0.17 else Color(0.62, 0.03, 0.03)
	var around := 40
	var down := 12
	for shell in 2:
		var first := _pos.size()
		var size := h * (1.16 if shell == 0 else 1.05)
		for i in around + 1:
			var a := TAU * i / around
			var front := smoothstep(0.30, 0.62, cos(a))         # a = 0 looks forward
			var end := lerpf(deg_to_rad(118.0), deg_to_rad(60.0), front)
			for j in down + 1:
				var b := end * j / down
				var d := Vector3(sin(a) * sin(b), cos(b), cos(a) * sin(b))
				_vertex(d * size, d if shell == 0 else -d, paint.call(d) if shell == 0 else Color(0.03, 0.03, 0.03), Vector2.ZERO, Vector2(0.16, 0.0) if shell == 0 else Vector2(0.95, 0.0))
		for i in around:
			for j in down:
				var p := first + i * (down + 1) + j
				_quad(p, p + 1, p + down + 2, p + down + 1, shell == 1)
	var rim: Array[Vector3] = []
	var wide := PackedFloat32Array()
	var tones := PackedColorArray()
	for i in around + 1:
		var a := TAU * i / around
		var b := lerpf(deg_to_rad(118.0), deg_to_rad(60.0), smoothstep(0.30, 0.62, cos(a)))
		rim.append(Vector3(sin(a) * sin(b), cos(b), cos(a) * sin(b)) * h * 1.105)
		wide.append(h * 0.062)
		tones.append(Color(0.02, 0.02, 0.022))
	_tube(rim, wide, tones, 6, Vector2(0.7, 0.0), false)
	var peak := _pos.size()
	for i in 13:            # and a peak over the eyes
		var a := deg_to_rad(-50.0 + 100.0 * i / 12.0)
		var d := Vector3(sin(a) * sin(1.02), cos(1.02), cos(a) * sin(1.02))
		for j in 2:
			_vertex(d * h * 1.15 + Vector3(0.0, 0.012, h * 0.42 * cos(a)) * j, Vector3(0.0, 0.9, 0.3).normalized(), Color(0.02, 0.02, 0.025), Vector2.ZERO, Vector2(0.3, 0.0))
	for i in 12:
		var p := peak + i * 2
		_quad(p, p + 1, p + 3, p + 2, false)
	_back(peak, _index.size() - 72)


func _shades(h: float) -> void:
	var black := Color(0.012, 0.012, 0.014)
	for side: float in [1.0, -1.0]:
		var d := Vector3(side * 0.38, 0.27, 0.88).normalized()
		var turn := Basis.looking_at(-d, Vector3.UP)
		var ring: Array[Vector3] = []
		var wide := PackedFloat32Array()
		var tones := PackedColorArray()
		var first := _pos.size()
		_vertex(d * h * 1.10, d, black, Vector2.ZERO, Vector2(0.06, 0.0))
		for i in 21:
			var a := TAU * i / 20.0
			var p := turn * Vector3(cos(a) * h * 0.30, sin(a) * h * (0.24 if sin(a) < 0.0 else 0.17), 0.0) + d * h * 1.075
			ring.append(p)
			wide.append(h * 0.028)
			tones.append(Color(0.70, 0.50, 0.10))
			_vertex(p, d, black, Vector2.ZERO, Vector2(0.06, 0.0))
		for i in 20:
			_index.append_array([first, first + 1 + i, first + 2 + i])
		_tube(ring, wide, tones, 5, Vector2(0.25, 0.9), false)
		var hinge := d * h * 1.075 + turn * Vector3(-side * h * 0.28, h * 0.08, 0.0) * (-1.0 if (turn * Vector3.RIGHT).x * side > 0.0 else 1.0)
		_tube([hinge, Vector3(side * h * 1.04, h * 0.36, h * 0.30), Vector3(side * h * 1.02, h * 0.28, -h * 0.10)], PackedFloat32Array([h * 0.024, h * 0.022, h * 0.02]), PackedColorArray([Color(0.70, 0.50, 0.10), Color(0.70, 0.50, 0.10), Color(0.70, 0.50, 0.10)]), 5, Vector2(0.25, 0.9), true)
	var middle := Vector3(0.0, 0.34, 0.94).normalized() * h * 1.10
	_tube([middle - Vector3(h * 0.12, 0.006, 0.004), middle, middle + Vector3(h * 0.12, -0.006, -0.004)], PackedFloat32Array([h * 0.026, h * 0.026, h * 0.026]), PackedColorArray([Color(0.70, 0.50, 0.10), Color(0.70, 0.50, 0.10), Color(0.70, 0.50, 0.10)]), 5, Vector2(0.25, 0.9), false)


## Round the neck, both ends down the front. The origin is the centre of the ball under the head.
func _scarf(r: float, h: float, yarn: Array, chequered: bool) -> void:
	var look := Vector2(0.96, 0.0)
	var up := (r + h) * 0.80 * r / (r + h) + 0.012       # where the balls meet, see Snowmen::Stack
	var ring := sqrt(maxf(r * r - up * up, 0.01)) + 0.020
	var first := _pos.size()
	var around := 40
	var rows := 9
	for i in around + 1:
		var a := TAU * i / around
		var fold := 1.0 + 0.05 * sin(a * 3.0 + 1.0) + 0.03 * sin(a * 7.0)
		for j in rows:
			var b := TAU * j / (rows - 1)
			var out := Vector3(sin(a), 0.0, cos(a))
			var n := (out * cos(b) + Vector3.UP * sin(b)).normalized()
			var p := out * (ring + cos(b) * 0.036 * fold) + Vector3.UP * (up + sin(b) * 0.052 * fold + 0.010 * sin(a * 2.0))
			_vertex(p, n, _stripe(yarn, a * ring / 0.075, b / TAU * 4.0, chequered), Vector2(a * ring, b * 0.045), look, 0.5)
	for i in around:
		for j in rows - 1:
			var p := first + i * rows + j
			_quad(p, p + rows, p + rows + 1, p + 1, false)
	for end in 2:
		var a := 0.42 + 0.20 * end
		var long := r * (1.05 - 0.22 * end)
		var strip := _pos.size()
		var steps := 14
		for i in steps + 1:
			var t := i / float(steps)
			# Along the ball down from the neck, a little off it
			var polar := asin(clampf(ring / (r * 1.0), 0.0, 1.0)) + t * long / r
			var side := a + 0.10 * sin(t * 3.0 + end)
			var out := Vector3(sin(side) * sin(polar), cos(polar), cos(side) * sin(polar))
			var across := Vector3(cos(side), 0.0, -sin(side))
			var lift := r * 1.045 + 0.022 * (1.0 - t) + 0.006 * sin(t * 9.0) + 0.010 * end
			for j in 4:
				var w: float = [-0.050, 0.050, 0.050, -0.050][j]
				var thick: float = [0.010, 0.010, -0.008, -0.008][j]
				_vertex(out * (lift + thick) + across * w, out if j < 2 else -out, _stripe(yarn, t * long / 0.075, (w + 0.05) / 0.05, chequered), Vector2(t * long, w), look, 0.5)
		for i in steps:
			var p := strip + i * 4
			for j in 4:
				var q := (j + 1) % 4
				_quad(p + j, p + q, p + 4 + q, p + 4 + j, false)
		var last := strip + steps * 4
		for k in 7:         # tassels
			var from := _pos[last].lerp(_pos[last + 1], (k + 0.5) / 7.0)
			var fall := (_pos[last] - _pos[last - 4]).normalized() * 0.045 + _normal[last] * 0.002
			_tube([from - fall * 0.1, from + fall], PackedFloat32Array([0.0050, 0.0035]), PackedColorArray([yarn[k % 2], yarn[k % 2]]), 4, look, false)


static func _stripe(yarn: Array, along: float, across: float, chequered: bool) -> Color:
	var n := int(floorf(along)) + (int(floorf(across)) if chequered else 0)
	if chequered:
		return yarn[posmod(n, 2)]
	return yarn[1] if posmod(n, 4) == 3 else yarn[0]


func _bow(h: float) -> void:
	var red := Color(0.55, 0.02, 0.035)
	for side: float in [1.0, -1.0]:
		var line: Array[Vector3] = []
		var wide := PackedFloat32Array()
		var tones := PackedColorArray()
		for i in 6:
			var t := i / 5.0
			line.append(Vector3(side * t * h * 0.52, 0.0, 0.0))
			wide.append(h * (0.07 + 0.19 * sin(t * PI * 0.62)) * (0.25 if i == 5 else 1.0))
			tones.append(red * (0.75 if i < 2 else 1.0))
		var first := _pos.size()
		_tube(line, wide, tones, 10, Vector2(0.5, 0.0), true)
		for i in range(first, _pos.size()):
			_pos[i].z *= 0.34
			_normal[i] = Vector3(_normal[i].x, _normal[i].y * 0.34, _normal[i].z).normalized()
	_ball(Vector3.ZERO, Vector3(h * 0.10, h * 0.11, h * 0.09), red * 0.8, 7, Vector2(0.5, 0.0), 0.0)


# ---------------------------------------------------------------- the tools

func _vertex(p: Vector3, n: Vector3, tone: Color, uv: Vector2, look: Vector2, stitch := 0.0) -> void:
	_pos.append(p)
	_normal.append(n)
	_color.append(Color(tone.r, tone.g, tone.b, stitch * 0.5))      # alpha: 0 smooth, 0.25 and 0.5 knitted, 1 ribbed
	_uv.append(uv)
	_look.append(look)


## The other side of everything since that vertex and that index, for sheets.
func _back(vertex: int, index: int) -> void:
	var count := _pos.size() - vertex
	var last := _index.size()
	for i in range(vertex, vertex + count):
		_pos.append(_pos[i])
		_normal.append(-_normal[i])
		_color.append(_color[i])
		_uv.append(_uv[i])
		_look.append(_look[i])
	for i in range(index, last):
		_index.append(_index[i] + count)


## a, b, c, d go round clockwise as seen from outside.
func _quad(a: int, b: int, c: int, d: int, other_way: bool) -> void:
	_index.append_array([a, c, b, a, d, c] if other_way else [a, b, c, a, c, d])


## Turns a line of (radius, height) round the y axis. Between two of its points the surface is smooth round the axis and has an
## edge along it where the line has a corner.
func _lathe(line: Array, tones: Array, around: int, look: Vector2, at := Vector3.ZERO, stitch := 0.0, fuzz := 0.0) -> void:
	var normals: Array[Vector2] = []
	for i in line.size() - 1:
		var d: Vector2 = line[i + 1] - line[i]
		normals.append(Vector2(d.y, -d.x).normalized())
	for i in line.size() - 1:
		var first := _pos.size()
		var n0: Vector2 = normals[i]
		var n1: Vector2 = normals[i]
		if i > 0 and normals[i - 1].dot(n0) > 0.55:
			n0 = (normals[i - 1] + n0).normalized()
		if i + 2 < line.size() and normals[i + 1].dot(n1) > 0.55:
			n1 = (normals[i + 1] + n1).normalized()
		for k in around + 1:
			var a := TAU * k / around
			var out := Vector3(sin(a), 0.0, cos(a))
			for e in 2:
				var p: Vector2 = line[i + e]
				var n: Vector2 = n0 if e == 0 else n1
				var rough := 1.0 + fuzz * sin((k % around) * 2.7 + (i + e) * 1.9) * cos((k % around) * 4.1 - (i + e) * 3.3)
				_vertex(at + out * p.x * rough + Vector3.UP * p.y, out * n.x + Vector3.UP * n.y, tones[i], Vector2(a * maxf(0.05, line[0].x), p.y), look, stitch)
		for k in around:
			var q := first + k * 2
			_quad(q, q + 1, q + 3, q + 2, false)


func _tube(line: Array, wide: PackedFloat32Array, tones: PackedColorArray, around: int, look: Vector2, closed: bool) -> void:
	var first := _pos.size()
	var side := Vector3.ZERO
	for i in line.size():
		var way: Vector3 = (line[mini(i + 1, line.size() - 1)] - line[maxi(i - 1, 0)]).normalized()
		if i == 0:
			side = way.cross(Vector3.RIGHT if absf(way.x) < 0.8 else Vector3.UP).normalized()
		else:
			side = (side - way * side.dot(way)).normalized()
		var up := way.cross(side)
		for k in around + 1:
			var a := TAU * k / around
			var n := side * cos(a) + up * sin(a)
			_vertex(line[i] + n * wide[i], n, tones[i], Vector2(a * wide[i], i * 0.03), look)
	var row := around + 1
	for i in line.size() - 1:
		for k in around:
			var p := first + i * row + k
			_quad(p, p + row, p + row + 1, p + 1, false)
	if not closed:
		return
	for e in 2:
		var i := 0 if e == 0 else line.size() - 1
		var way: Vector3 = (line[1] - line[0]).normalized() * -1.0 if e == 0 else (line[i] - line[i - 1]).normalized()
		var mid := _pos.size()
		_vertex(line[i] + way * wide[i] * 0.4, way, tones[i], Vector2.ZERO, look)
		for k in around:
			var p := first + i * row + k
			_index.append_array([mid, p, p + 1] if e == 0 else [mid, p + 1, p])


func _ball(at: Vector3, size: Vector3, tone: Color, detail: int, look: Vector2, rough := 0.0, stitch := 0.0) -> void:
	var first := _pos.size()
	var around := detail * 2
	var salt := _rng.randf() * 100.0
	for j in detail + 1:
		var b := PI * j / detail
		for k in around + 1:
			var a := TAU * (k % around) / around
			var d := Vector3(sin(b) * sin(a), cos(b), sin(b) * cos(a))
			var bump := 1.0 + rough * 0.5 * (sin(d.x * 7.0 + salt) * cos(d.y * 8.0 - salt) + sin(d.z * 9.0 + d.y * 5.0 + salt))
			_vertex(at + d * size * bump, (d / size).normalized(), tone, Vector2(TAU * k / around * size.x, b * size.y), look, stitch)
	for j in detail:
		for k in around:
			var p := first + j * (around + 1) + k
			_quad(p, p + around + 1, p + around + 2, p + 1, true)
	if rough > 0.1:             # flat facets of coal, tufts of wool: the light has to see them
		for i in range(first, _pos.size()):
			_normal[i] = Vector3.ZERO
		for i in range(_index.size() - detail * around * 6, _index.size(), 3):
			var n := (_pos[_index[i + 2]] - _pos[_index[i]]).cross(_pos[_index[i + 1]] - _pos[_index[i]])
			for e in 3:
				_normal[_index[i + e]] += n
		for j in detail + 1:
			var p := first + j * (around + 1)
			var seam := _normal[p] + _normal[p + around]
			_normal[p] = seam
			_normal[p + around] = seam
		for i in range(first, _pos.size()):
			_normal[i] = _normal[i].normalized() if _normal[i].length_squared() > 0.0 else (_pos[i] - at).normalized()


func _block(at: Vector3, size: Vector3, tone: Color, look: Vector2) -> void:
	for axis in 3:
		for side: float in [1.0, -1.0]:
			var n := Vector3.ZERO
			n[axis] = side
			var u := Vector3.ZERO
			u[(axis + 1) % 3] = 1.0
			var v := n.cross(u)
			var first := _pos.size()
			for c: Vector2 in [Vector2(-1, -1), Vector2(-1, 1), Vector2(1, 1), Vector2(1, -1)]:
				_vertex(at + (n + u * c.x + v * c.y) * size * 0.5, n, tone, Vector2.ZERO, look)
			_quad(first, first + 1, first + 2, first + 3, false)
