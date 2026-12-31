extends "res://scripts/main/SnowmanShapes.gd"
## What people can wear, made here from numbers like the things of the snowmen. The skull, the eyes, the neck, the limbs and the
## chest are measured on the mesh of the character first, so everything fits any skin, also one from the user's folder.
## All sizes are in the rest pose of the skeleton, metres: x to the left of the person, y up, z ahead.

const SOLID := preload("res://assets/effects/people_gear.gdshader")
const CLOTH := preload("res://assets/effects/people_cloth.gdshader")
const BLACK := Color(0.020, 0.020, 0.022)
const RUBBER := Vector2(0.75, 0.0)
const PLASTIC := Vector2(0.34, 0.0)
const PAINT := Vector2(0.16, 0.0)
const PULL := 0.012                  # m, how much nearer clothes are drawn: nothing worn below shows in the folds
enum Part { HEAD, TORSO, ARM_L, ARM_R, HAND_L, HAND_R, LEG_L, LEG_R, FEET }

static var _fits := {}               # skin id -> Fit
static var _made := {}               # skin id and item -> what build gives
static var _paints := {}             # [colour, pull] -> material of the solid things


## A character as the things see it.
class Fit extends RefCounted:
	var rest := {}                   # bone without DEF- -> Transform3D
	var pos := PackedVector3Array()
	var normal := PackedVector3Array()
	var bones := PackedInt32Array()  # four a vertex, indices of the Skin of the body
	var weights := PackedFloat32Array()
	var smooth := PackedVector3Array()   # as normal, one for all vertices at a place; for clothes
	var tri := PackedInt32Array()
	var part := PackedByteArray()
	var c := Vector3.ZERO            # middle of the skull; from it to the side, up, ahead and behind:
	var rx := 0.08
	var up := 0.10
	var rz := 0.105
	var eye := Vector3.ZERO          # the left one
	var chin := Vector3.ZERO
	var jaw := 0.0                   # how far ahead the lower face comes
	var neck := Vector3.ZERO         # middle of its base
	var face: TriangleMesh = null    # of a head with a mesh of its own
	var surfaces: Array = []         # of the mesh of the head: arrays, blend shapes, pieces; read once
	var _nets := {}

	## Surfaces of these parts of the body, for rays.
	func net(parts: Array) -> Array:
		if not _nets.has(parts):
			var faces := PackedVector3Array()
			var first := PackedInt32Array()
			for t in range(0, tri.size(), 3):
				if parts.has(int(part[tri[t]])) and parts.has(int(part[tri[t + 1]])) and parts.has(int(part[tri[t + 2]])):
					for e in 3:
						faces.append(pos[tri[t + e]])
					first.append(t)
			var m := TriangleMesh.new()
			if not faces.is_empty():
				m.create_from_faces(faces)
			_nets[parts] = [m, first]
		return _nets[parts]

	## How far from `at` the surface is in that direction, seen from outside, and where its triangle begins in tri; nothing hit: [-1, -1].
	func reach(parts: Array, at: Vector3, way: Vector3, from := 0.45) -> Array:
		var n := net(parts)
		if (n[1] as PackedInt32Array).is_empty():
			return [-1.0, -1]
		var hit: Dictionary = (n[0] as TriangleMesh).intersect_ray(at + way * from, -way)
		if hit.is_empty():
			return [-1.0, -1]
		var r := (hit.position as Vector3 - at).dot(way)
		return [r, n[1][hit.face_index]] if r > 0.0 else [-1.0, -1]


var _fit: Fit
var _bones := PackedInt32Array()
var _weights := PackedFloat32Array()
var _who := []                       # bones and their weights for the next vertices


# ---------------------------------------------------------------- measuring

static func fit_of(id: String, skel: Skeleton3D, body: MeshInstance3D, head: MeshInstance3D) -> Fit:
	if not _fits.has(id):
		_fits[id] = _measure(skel, body, head)
	return _fits[id]


static func _measure(skel: Skeleton3D, body: MeshInstance3D, head: MeshInstance3D) -> Fit:
	var f := Fit.new()
	for i in skel.get_bone_count():
		f.rest[String(skel.get_bone_name(i)).trim_prefix("DEF-")] = skel.get_bone_global_rest(i)
	var kinds := PackedByteArray()          # of every bind
	for i in body.skin.get_bind_count():
		var n := String(body.skin.get_bind_name(i))
		if n == "" and body.skin.get_bind_bone(i) >= 0:
			n = String(skel.get_bone_name(body.skin.get_bind_bone(i)))
		kinds.append(_part_of(n.trim_prefix("DEF-")))
	for s in body.mesh.get_surface_count():
		_append(f, body.mesh.surface_get_arrays(s), kinds)
	var skull := PackedVector3Array()
	if head != null:
		skull = _biggest_piece(head.mesh)
		f.face = TriangleMesh.new()
		f.face.create_from_faces(skull)
	else:
		for i in f.pos.size():
			if f.part[i] == Part.HEAD:
				skull.append(f.pos[i])
	var bone: Vector3 = f.rest["head"].origin
	var top := -INF
	var nose := -INF
	for p in skull:
		top = maxf(top, p.y)
		nose = maxf(nose, p.z)
	if f.rest.has("EYE.L"):
		f.eye = f.rest["EYE.L"].origin
	else:
		f.eye = Vector3(0.030, top - 0.42 * (top - bone.y), 0.0)
	var brow := f.eye.y + 0.035
	var ahead := -INF
	var behind := INF
	f.rx = 0.0
	for p in skull:
		if p.y > brow:
			f.rx = maxf(f.rx, absf(p.x))
			ahead = maxf(ahead, p.z)
		if p.y > f.eye.y - 0.01:
			behind = minf(behind, p.z)
	f.c = Vector3(0.0, f.eye.y + 0.012, (ahead + behind) * 0.5)
	f.up = top - f.c.y
	f.rz = (ahead - behind) * 0.5
	f.chin = Vector3(0.0, f.eye.y, nose)
	f.jaw = -INF
	for p in skull:
		if p.y < f.eye.y - 0.045:
			f.jaw = maxf(f.jaw, p.z)
		if absf(p.x) < 0.02 and p.z > f.c.z + f.rz * 0.5 and p.y < f.chin.y:
			f.chin = Vector3(0.0, p.y, p.z)
	if not f.rest.has("EYE.L"):
		f.eye.z = ahead - 0.012
	f.neck = f.rest["neck"].origin
	return f


static func _part_of(bone: String) -> int:
	var right := bone.ends_with(".R") or bone.ends_with("_R")
	if bone == "head" or bone == "neck" or bone.begins_with("EYE"):
		return Part.HEAD
	if bone.begins_with("upper_arm") or bone.begins_with("forearm"):
		return Part.ARM_R if right else Part.ARM_L
	if bone.begins_with("hand") or bone.begins_with("f_") or bone.begins_with("thumb"):
		return Part.HAND_R if right else Part.HAND_L
	if bone.begins_with("thigh") or bone.begins_with("shin"):
		return Part.LEG_R if right else Part.LEG_L
	if bone.begins_with("foot") or bone.begins_with("toe"):
		return Part.FEET
	return Part.TORSO


static func _append(f: Fit, a: Array, kinds: PackedByteArray) -> void:
	var first := f.pos.size()
	var p: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
	var b: PackedInt32Array = a[Mesh.ARRAY_BONES]
	var w: PackedFloat32Array = a[Mesh.ARRAY_WEIGHTS]
	f.pos.append_array(p)
	f.normal.append_array(a[Mesh.ARRAY_NORMAL])
	var each := b.size() / p.size()
	for i in p.size():
		var best := 0
		for k in 4:
			f.bones.append(b[i * each + k])
			f.weights.append(w[i * each + k])
			if w[i * each + k] > w[i * each + best]:
				best = k
		f.part.append(kinds[b[i * each + best]])
	for i: int in a[Mesh.ARRAY_INDEX]:
		f.tri.append(first + i)


## Pieces of a surface that hang together: the number of its piece for every vertex. The same place counts as the same vertex.
static func _pieces(p: PackedVector3Array, index: PackedInt32Array) -> PackedInt32Array:
	var at := {}
	var up := PackedInt32Array()
	up.resize(p.size())
	for i in p.size():
		up[i] = at.get_or_add(Vector3i(p[i] * 5000.0), i)
	for t in range(0, index.size(), 3):
		var a := index[t]
		while up[a] != a:
			a = up[a]
		for e in 2:
			var b := index[t + 1 + e]
			while up[b] != b:
				up[b] = up[up[b]]
				b = up[b]
			up[b] = a
	for i in p.size():
		var r := i
		while up[r] != r:
			r = up[r]
		up[i] = r
	return up


## The triangles of the skin of the head, without caps, hair, eyes and glasses.
static func _biggest_piece(mesh: Mesh) -> PackedVector3Array:
	var best := PackedVector3Array()
	var size := 0
	for s in mesh.get_surface_count():
		var a := mesh.surface_get_arrays(s)
		var p: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		var piece := _pieces(p, a[Mesh.ARRAY_INDEX])
		var count := {}
		for r in piece:
			count[r] = count.get(r, 0) + 1
		for r: int in count:
			if count[r] > size:
				size = count[r]
				best = PackedVector3Array()
				for i: int in a[Mesh.ARRAY_INDEX]:
					if piece[i] == r:
						best.append(p[i])
	return best


## The head under something: without its own cap, without the hair above the edge, and without anything there when the thing is
## closed all round. edge: height at the angle round the head.
static func bare_head(mesh: ArrayMesh, f: Fit, edge: Callable, closed: bool) -> ArrayMesh:
	if f.surfaces.is_empty():
		for s in mesh.get_surface_count():
			var a := mesh.surface_get_arrays(s)
			f.surfaces.append([a, mesh.surface_get_blend_shape_arrays(s), _pieces(a[Mesh.ARRAY_VERTEX], a[Mesh.ARRAY_INDEX])])
	var out := ArrayMesh.new()
	out.blend_shape_mode = mesh.blend_shape_mode
	for i in mesh.get_blend_shape_count():
		out.add_blend_shape(mesh.get_blend_shape_name(i))
	for s in mesh.get_surface_count():
		var a: Array = f.surfaces[s][0].duplicate()
		var p: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		var index: PackedInt32Array = a[Mesh.ARRAY_INDEX]
		var piece: PackedInt32Array = f.surfaces[s][2]
		var box := {}
		for i in p.size():
			box[piece[i]] = box[piece[i]].expand(p[i]) if box.has(piece[i]) else AABB(p[i], Vector3.ZERO)
		var hair := box.size() > 1 and not mesh.surface_get_name(s).containsn("skin")
		var kept := PackedInt32Array()
		for t in range(0, index.size(), 3):
			var b: AABB = box[piece[index[t]]]
			if hair and b.get_center().y > f.eye.y + 0.03 and b.size.y < 0.13 and mesh.surface_get_name(s) != "Hair":      # a cap, its peak and badge
				continue
			if closed or mesh.surface_get_name(s) == "Hair":
				var m := (p[index[t]] + p[index[t + 1]] + p[index[t + 2]]) / 3.0
				if m.y > float(edge.call(atan2(m.x, m.z - f.c.z))) + (0.012 if closed else 0.004):
					continue
				if not closed and Vector2(m.x / (f.rx + 0.030), (m.z - f.c.z) / (f.rz + 0.030)).length() > 1.0:      # locks that stand out
					continue
			for e in 3:
				kept.append(index[t + e])
		if kept.is_empty():
			kept = PackedInt32Array([0, 0, 0])      # the surfaces keep their numbers
		a[Mesh.ARRAY_INDEX] = kept
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a, f.surfaces[s][1])
		out.surface_set_name(s, mesh.surface_get_name(s))
		out.surface_set_material(s, mesh.surface_get_material(s))
	return out


# ---------------------------------------------------------------- one thing for one character

## [{mesh, on: "body" bends with it, a bone, or "elbow.L"... kept over that joint, cloth: numbers of its shader}], and under "head" the
## bare head. Made once for every character.
static func build(item: String, id: String, skel: Skeleton3D, body: MeshInstance3D, head: MeshInstance3D) -> Dictionary:
	var key := id + "/" + item
	if not _made.has(key):
		var maker = load("res://scripts/main/GearShapes.gd").new()
		maker._fit = fit_of(id, skel, body, head)
		_made[key] = maker._make(item, head.mesh if head != null else null)
	return _made[key]


static func paint(accent: Color, pull := 0.0) -> ShaderMaterial:
	var key := [accent, pull]
	if not _paints.has(key):
		var m := ShaderMaterial.new()
		m.shader = SOLID
		m.set_shader_parameter("accent", accent)
		m.set_shader_parameter("pull", pull)
		_paints[key] = m
	return _paints[key]


static func cloth(numbers: Dictionary, accent: Color) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = CLOTH
	for k: String in numbers:
		m.set_shader_parameter(k, numbers[k])
	m.set_shader_parameter("accent", accent)
	return m


func _make(item: String, head: ArrayMesh) -> Dictionary:
	_rng.seed = 7
	var f := _fit
	var parts: Array[Dictionary] = []
	var edge := Callable()
	var closed := false
	match item:
		"helmet_full":
			edge = _full_face()
			closed = true
		"helmet_open":
			edge = _open_face()
		"helmet_bike":
			edge = _bike()
		"helmet_hard":
			edge = _hard_hat()
		"helmet_tank":
			edge = _tank()
		"ushanka":
			edge = _ushanka()
		"santa":
			_santa(f.rx + 0.018)
			edge = _worn(f.eye.y + 0.046, Basis(Vector3.RIGHT, -0.08) * Basis.from_scale(Vector3(1.0, 1.18, 1.0)), (f.rz + 0.012) / (f.rx + 0.018))
		"bucket":
			_bucket(f.rz * 1.56)
			edge = _worn(f.eye.y + 0.026, Basis(Vector3.BACK, 0.11) * Basis(Vector3.RIGHT, -0.10), 1.0)
		"cone":
			_traffic_cone()
			edge = _worn(f.c.y + f.up - 0.058, Basis(Vector3.BACK, 0.07) * Basis(Vector3.RIGHT, -0.05), 1.0)
		"shades":
			_sunglasses()
			parts.append(_part("head"))
		"collar":
			_collar()
			parts.append(_part("neck"))
		"armor":
			parts.append(_shell([Part.TORSO, Part.ARM_L, Part.ARM_R], 0.006, {"kind": 1, "pull": PULL}))
			_plates()
			parts.append(_part("body"))
			parts[-1]["pull"] = PULL
		"vest":
			parts.append(_shell([Part.TORSO], 0.010, {"kind": 0, "pull": PULL}))
		"gloves":
			parts.append(_shell([Part.HAND_L, Part.HAND_R, Part.ARM_L, Part.ARM_R], 0.0028, {"kind": 2, "pull": 0.004}))
		"elbows":
			for s: String in ["L", "R"]:
				_sleeve(["upper_arm." + s, "forearm." + s, "hand." + s], Part.ARM_L if s == "L" else Part.ARM_R, Vector3.FORWARD, -0.078, 0.092)
			parts.append(_part("body"))
			_cup(_girth(["upper_arm.L", "forearm.L", "hand.L"], Part.ARM_L, Vector3.FORWARD), 0.064)
			parts.append(_part("elbow"))
		"knees":
			for s: String in ["L", "R"]:
				var leg := Part.LEG_L if s == "L" else Part.LEG_R
				_sleeve(["thigh." + s, "shin." + s, "foot." + s], leg, Vector3.BACK, -0.105, 0.125)
				_shin(s, leg)
			parts.append(_part("body"))
			_cup(_girth(["thigh.L", "shin.L", "foot.L"], Part.LEG_L, Vector3.BACK), 0.083)
			parts.append(_part("knee"))
	var out := {"parts": parts}
	if edge.is_valid():
		parts.append(_part("head"))
		if head != null:
			out["head"] = bare_head(head, f, edge, closed)
		out["closed"] = closed
	return out


## What was made since the last call, as a mesh. On a bone it is in the coordinates of that bone.
func _part(on: String) -> Dictionary:
	for i in range(0, _index.size(), 3):        # every triangle faces where its normals point; clockwise is the front
		var a := _index[i]
		var b := _index[i + 1]
		var c := _index[i + 2]
		if (_pos[c] - _pos[a]).cross(_pos[b] - _pos[a]).dot(_normal[a] + _normal[b] + _normal[c]) < 0.0:
			_index[i + 1] = c
			_index[i + 2] = b
	if _fit.rest.has(on):
		var into: Transform3D = _fit.rest[on].affine_inverse()
		for i in _pos.size():
			_pos[i] = into * _pos[i]
			_normal[i] = (into.basis * _normal[i]).normalized()
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = _pos
	arrays[Mesh.ARRAY_NORMAL] = _normal
	arrays[Mesh.ARRAY_COLOR] = _color
	arrays[Mesh.ARRAY_TEX_UV] = _uv
	arrays[Mesh.ARRAY_TEX_UV2] = _look
	arrays[Mesh.ARRAY_INDEX] = _index
	if on == "body":
		arrays[Mesh.ARRAY_BONES] = _bones
		arrays[Mesh.ARRAY_WEIGHTS] = _weights
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	_pos = PackedVector3Array()
	_normal = PackedVector3Array()
	_color = PackedColorArray()
	_uv = PackedVector2Array()
	_look = PackedVector2Array()
	_index = PackedInt32Array()
	_bones = PackedInt32Array()
	_weights = PackedFloat32Array()
	return {"mesh": mesh, "on": on}


## A shade of the colour the player picked.
static func _own(shade: float) -> Color:
	return Color(shade, shade, shade, 0.0)


func _vertex(p: Vector3, n: Vector3, tone: Color, uv: Vector2, look: Vector2, stitch := 0.0) -> void:
	super(p, n, tone, uv, look + Vector2(2.0, 0.0) if tone.a == 0.0 else look, stitch)
	if not _who.is_empty():
		_bones.append_array(_who[0])
		_weights.append_array(_who[1])


## The bones a point on that triangle of the body goes along with.
func _along(triangle: int, p: Vector3) -> Array:
	var f := _fit
	var v := [f.tri[triangle], f.tri[triangle + 1], f.tri[triangle + 2]]
	var share := Geometry3D.get_triangle_barycentric_coords(p, f.pos[v[0]], f.pos[v[1]], f.pos[v[2]])
	var sum := {}
	for e in 3:
		var s := clampf(share[e], 0.0, 1.0) + 0.001
		for k in 4:
			var w := f.weights[v[e] * 4 + k] * s
			if w > 0.0:
				sum[f.bones[v[e] * 4 + k]] = sum.get(f.bones[v[e] * 4 + k], 0.0) + w
	var bones := PackedInt32Array([0, 0, 0, 0])
	var weights := PackedFloat32Array([0.0, 0.0, 0.0, 0.0])
	var all := 0.0
	for k in 4:                                 # the four that pull most
		var best := -1
		for b: int in sum:
			if best < 0 or sum[b] > sum[best]:
				best = b
		if best < 0:
			break
		bones[k] = best
		weights[k] = sum[best]
		all += sum[best]
		sum.erase(best)
	for k in 4:
		weights[k] /= all
	return [bones, weights]


## A smooth sheet through rows of points; faces away from `mid`, or towards it. ring: the last column joins the first. who: what
## _along gave for each point.
func _sheet(rows: Array, tone: Variant, look: Vector2, mid: Vector3, ring := false, inside := false, stitch := 0.0, who: Array = []) -> void:
	var first := _pos.size()
	var high := rows.size()
	var wide: int = rows[0].size()
	var normals := PackedVector3Array()
	var sum := 0.0
	for i in high:
		for j in wide:
			var p: Vector3 = rows[i][j]
			var along: Vector3 = rows[mini(i + 1, high - 1)][j] - rows[maxi(i - 1, 0)][j]
			var across: Vector3 = rows[i][(j + 1) % wide if ring else mini(j + 1, wide - 1)] - rows[i][posmod(j - 1, wide) if ring else maxi(j - 1, 0)]
			var n := along.cross(across)
			n = n.normalized() if n.length_squared() > 1e-14 else Vector3.ZERO
			normals.append(n)
			sum += n.dot((p - mid).normalized())
	for i in normals.size():
		if normals[i] == Vector3.ZERO:          # a point where a whole row meets
			normals[i] = (rows[i / wide][i % wide] - mid).normalized()
		elif sum < 0.0:
			normals[i] = -normals[i]
		if inside:
			normals[i] = -normals[i]
	var cols := wide + (1 if ring else 0)
	for i in high:
		for j in cols:
			var p: Vector3 = rows[i][j % wide]
			if not who.is_empty():
				_who = who[i][j % wide]
			_vertex(p, normals[i * wide + j % wide], tone.call(i, j, p) if tone is Callable else tone, Vector2(p.x, p.z), look, stitch)
	for i in high - 1:
		for j in cols - 1:
			var q := first + i * cols + j
			_quad(q, q + 1, q + cols + 1, q + cols, false)


## Puts a thing of a snowman, made round the y axis, on the head: `y` is where it begins. Gives the height of its edge.
func _worn(y: float, turn: Basis, deep: float) -> Callable:
	var shape := turn * Basis.from_scale(Vector3(1.0, 1.0, deep))
	var at := Vector3(0.0, y, _fit.c.z)
	var straight := shape.inverse().transposed()
	for i in _pos.size():
		_pos[i] = at + shape * _pos[i]
		_normal[i] = (straight * _normal[i]).normalized()
	return func(_a: float) -> float: return y


# ---------------------------------------------------------------- for the head

## A point of a shell round the skull. a: round the head, 0 ahead, to the left; b: down from the crown, a quarter turn is the dome,
## then the wall that narrows a little.
func _around(a: float, b: float, gap: float) -> Vector3:
	var f := _fit
	var y := cos(b) * (f.up + gap)
	var s := sin(b)
	var ahead := 0.0
	if b > PI * 0.5:
		var t := b - PI * 0.5
		y = -t * (f.up + gap)
		s = 1.0 - 0.17 * t * t
		if cos(a) > 0.0:                        # a long face pushes the chin guard out
			ahead = maxf(0.0, f.jaw + 0.020 + gap * 0.3 - f.c.z - (f.rz + gap) * s) * cos(a) * cos(a) * smoothstep(0.0, 0.6, t)
	return f.c + Vector3(sin(a) * (f.rx + gap) * s, y, cos(a) * (f.rz + gap) * s + ahead)


## The b of _around at that height above the middle of the skull.
func _down_to(y: float, gap: float) -> float:
	var t := y / (_fit.up + gap)
	return acos(clampf(t, -1.0, 1.0)) if t >= 0.0 else PI * 0.5 - t


## The dome of a helmet down to its edge, with the padding inside and a rubber rim.
func _dome(edge: Callable, gap: float, tone: Variant, look: Vector2, stitch := 0.0, rim := 0.0045, thick := 0.016) -> void:
	const AROUND := 44
	const DOWN := 15
	for shell in 2:
		var rows: Array = []
		var g := gap - (thick if shell == 1 else 0.0)
		for i in DOWN + 1:
			var row := PackedVector3Array()
			for j in AROUND:
				var a := TAU * j / AROUND
				row.append(_around(a, _down_to(float(edge.call(a)) - _fit.c.y, g) * i / DOWN, g))
			rows.append(row)
		_sheet(rows, tone if shell == 0 else BLACK * 0.8, look if shell == 0 else Vector2(0.95, 0.0), _fit.c, true, shell == 1, stitch if shell == 0 else 0.0)
	if rim > 0.0:
		var line: Array[Vector3] = []
		var wide := PackedFloat32Array()
		var tones := PackedColorArray()
		for j in AROUND + 1:
			var a := TAU * j / AROUND
			var g := gap - thick * 0.5
			line.append(_around(a, _down_to(float(edge.call(a)) - _fit.c.y, g), g))
			wide.append(maxf(rim, thick * 0.62))
			tones.append(BLACK)
		_tube(line, wide, tones, 7, RUBBER, false)


## A patch that lies on a shell: from -half to +half round the head, between two heights over the eyes.
func _patch(middle: float, half: float, low: float, high: float, gap: float, tone: Variant, look: Vector2, round := 6.0) -> void:
	const N := 28
	var rows: Array = []
	for i in 7:
		var row := PackedVector3Array()
		for j in N + 1:
			var u := -1.0 + 2.0 * j / N
			var a := middle + half * u
			var open := pow(maxf(0.0, 1.0 - pow(absf(u), round)), 0.5)
			var y := lerpf(low, high, 0.5 + (i / 6.0 - 0.5) * open)
			row.append(_around(a, _down_to(_fit.eye.y + y - _fit.c.y, gap), gap))
		rows.append(row)
	_sheet(rows, tone, look, _fit.c)


## A strap under the chin: over the cheeks as far as they stand out.
func _strap(z: float, top: float) -> void:
	var f := _fit
	var from := Vector3(0.0, lerpf(f.chin.y, f.eye.y, 0.55), z)
	var points := PackedVector3Array()
	var outs := PackedVector3Array()
	const N := 26
	for i in N + 1:
		var a := lerpf(-1.0, 1.0, float(i) / N) * PI * 0.62
		var way := Vector3(sin(a), -cos(a), 0.0)
		var lean := Vector3(0.0, 0.0, (f.chin.z - 0.016 - z) * smoothstep(0.35, 1.0, cos(a)))
		var hit := _face_reach(from + lean, way, 0.13)
		var r := hit if hit > 0.0 else 0.07
		points.append(from + lean + way * (r + 0.0035))
		outs.append(way)
	for k in 3:                                 # it is tight, not in every hollow
		for i in range(1, N):
			var straight := (points[i - 1] + points[i + 1]) * 0.5
			if (straight - points[i]).dot(outs[i]) > 0.0:
				points[i] = straight
	var rows: Array = [PackedVector3Array(), PackedVector3Array(), PackedVector3Array(), PackedVector3Array()]
	for e: int in [0, N]:                       # up to the helmet
		points[e] = Vector3(points[e].x, maxf(top, points[e].y), points[e].z)
	for i in N + 1:
		for k in 4:
			rows[k].append(points[i] + Vector3(0.0, 0.0, [-0.0075, -0.0075, 0.0075, 0.0075][k]) + outs[i] * [-0.004, 0.0008, 0.0008, -0.004][k])
	_sheet(rows, BLACK * 1.3, Vector2(0.85, 0.0), from)


## As Fit.reach, for the face and the neck.
func _face_reach(at: Vector3, way: Vector3, from := 0.3) -> float:
	if _fit.face == null:
		return float(_fit.reach([Part.HEAD], at, way, from)[0])
	var hit := _fit.face.intersect_ray(at + way * from, -way)
	return -1.0 if hit.is_empty() else (hit.position as Vector3 - at).dot(way)


func _full_face() -> Callable:
	var f := _fit
	const GAP := 0.034
	var front := f.chin.y - 0.016
	var edge := func(a: float) -> float:
		return lerpf(f.eye.y - 0.088, front, smoothstep(-0.2, 0.75, cos(a)))
	_dome(edge, GAP, _own(1.0), PAINT, 1.5, 0.006)
	_patch(0.0, deg_to_rad(83.0), -0.049, 0.053, GAP + 0.0018, BLACK, RUBBER)
	_patch(0.0, deg_to_rad(79.0), -0.043, 0.047, GAP + 0.0052, Color(0.030, 0.036, 0.050), Vector2(0.06, 0.55))
	for side: float in [1.0, -1.0]:             # hinges of the visor, vents beside the chin and over the brow
		_patch(side * deg_to_rad(86.0), 0.115, -0.014, 0.018, GAP + 0.0075, BLACK * 1.5, PLASTIC, 2.0)
		_patch(side * 0.36, 0.13, front - f.eye.y + 0.028, front - f.eye.y + 0.040, GAP + 0.0015, BLACK * 0.6, RUBBER, 3.0)
		_patch(side * 0.27, 0.10, 0.075, 0.083, GAP + 0.0015, BLACK * 0.6, RUBBER, 3.0)
	_patch(0.0, 0.17, front - f.eye.y + 0.026, front - f.eye.y + 0.043, GAP + 0.0015, BLACK * 0.6, RUBBER, 3.0)
	return edge


func _open_face() -> Callable:
	var f := _fit
	const GAP := 0.031
	var edge := func(a: float) -> float:
		return lerpf(f.eye.y - 0.074, f.eye.y + 0.034, smoothstep(0.16, 0.56, cos(a)))
	_dome(edge, GAP, _own(1.0), PAINT, 1.5, 0.006)
	for under in 2:                             # the peak
		var rows: Array = []
		for i in 6:
			var row := PackedVector3Array()
			for j in 21:
				var u := -1.0 + j / 10.0
				var from := _around(u * 1.02, _down_to(f.eye.y + 0.050 - f.c.y, GAP + 0.003), GAP + 0.003)
				var out := sqrt(maxf(0.0, 1.0 - u * u)) * 0.060 * i / 5.0
				row.append(from + Vector3(0.0, 0.002 - out * 0.34 - out * out * 1.6 - 0.003 * under, out))
			rows.append(row)
		_sheet(rows, BLACK * 1.2, PLASTIC, f.c - Vector3(0.0, 0.3, 0.0), false, under == 1)
	for side: float in [1.0, -1.0]:
		var at := _around(side * 1.06, _down_to(f.eye.y + 0.050 - f.c.y, GAP), GAP)
		_ball(at, Vector3(0.009, 0.009, 0.009), Color(0.5, 0.5, 0.5), 5, Vector2(0.3, 0.9))
	_strap(f.c.z + 0.012, f.eye.y - 0.050)
	return edge


## One rib from the brow over the crown to the back of the head, `off` metres beside the middle.
func _rib(off: float, gap: float, high: float, wide: float, edge: Callable, tone: Variant, look: Vector2, square := false) -> void:
	var f := _fit
	var rows: Array = []
	const N := 18
	var r := Vector3(f.rx + gap, f.up + gap, f.rz + gap)
	for i in N + 1:
		var t := float(i) / N
		var row := PackedVector3Array()
		for k in 5:
			var v := (k - 2) * 0.5
			var narrow := 1.0 - 0.30 * pow(absf(t * 2.0 - 1.0), 3.0)
			var x := (off + v * wide) * narrow
			var s := sqrt(maxf(0.02, 1.0 - pow(x / r.x, 2.0)))
			var from := asin(clampf((float(edge.call(0.0)) - f.c.y) / (r.y * s), -0.95, 0.95))
			var to := asin(clampf((float(edge.call(PI)) - f.c.y) / (r.y * s), -0.95, 0.95))
			var a := lerpf(from, PI - to, t)
			var p := Vector3(x, sin(a) * r.y * s, cos(a) * r.z * s)
			var n := (p / (r * r)).normalized()
			var ends := minf(1.0, minf(t, 1.0 - t) * 9.0)
			var lift: float = high * ends * ([0.0, 0.95, 1.0, 0.95, 0.0][k] if square else sqrt(maxf(0.0, 1.0 - v * v)))
			row.append(f.c + p + n * (lift - (0.004 if k % 4 == 0 else 0.0)))
		rows.append(row)
	_sheet(rows, tone, look, f.c)


func _bike() -> Callable:
	var f := _fit
	var edge := func(a: float) -> float:
		return f.eye.y + lerpf(-0.006, 0.047, smoothstep(-0.9, 0.7, cos(a))) + 0.010 * (1.0 - absf(cos(a)))
	_dome(edge, 0.013, BLACK, Vector2(0.8, 0.0), 0.0, 0.0, 0.008)
	for k in 5:
		_rib((k - 2) * 0.0305 * f.rx / 0.078, 0.012, 0.021 - 0.0015 * absf(k - 2), 0.0108, edge, _own(1.0) if k in [0, 2, 4] else Color(0.78, 0.78, 0.78), PLASTIC, true)
	const N := 44                               # the band all round and two bridges over the ribs
	for ring in 3:
		var rows: Array = []
		for i in 5:
			var row := PackedVector3Array()
			for j in N:
				var a := TAU * j / N
				var y: float = float(edge.call(a)) + [0.0, 0.002, 0.012, 0.021, 0.023][i]
				var gap: float = 0.012 + [0.0, 0.017, 0.021, 0.017, 0.0][i]
				if ring > 0:                    # across the head, from ear to ear
					var b := PI * j / (N - 1.0) - PI * 0.5
					var z: float = f.rz * (0.36 if ring == 1 else -0.34) + (i - 2) * 0.0055
					var s := sqrt(maxf(0.05, 1.0 - pow(z / (f.rz + 0.012), 2.0)))
					var r: float = 0.012 + [0.0, 0.010, 0.011, 0.010, 0.0][i]
					var p := Vector3(sin(b) * (f.rx + r) * s, cos(b) * (f.up + r) * s, z)
					p.y = maxf(p.y, float(edge.call(b)) + 0.006 - f.c.y)
					row.append(f.c + p)
				else:
					row.append(_around(a, _down_to(y - f.c.y, gap), gap))
			rows.append(row)
		_sheet(rows, _own(0.92) if ring == 0 else BLACK * 1.6, PLASTIC, f.c, ring == 0)
	_strap(f.c.z + 0.016, f.eye.y + 0.030)
	return edge


func _hard_hat() -> Callable:
	var f := _fit
	const GAP := 0.027
	var at := f.eye.y + 0.046
	var edge := func(_a: float) -> float: return at
	_dome(edge, GAP, _own(1.0), Vector2(0.38, 0.0), 0.0, 0.0, 0.006)
	_rib(0.0, GAP - 0.002, 0.012, 0.017, func(_a: float) -> float: return at + 0.030, _own(1.0), Vector2(0.38, 0.0))
	for side: float in [1.0, -1.0]:
		_rib(side * 0.040, GAP - 0.002, 0.006, 0.007, func(_a: float) -> float: return at + 0.036, _own(1.0), Vector2(0.38, 0.0))
	var rows: Array = []
	for i in 6:                                 # the brim, a peak ahead: over and under
		var row := PackedVector3Array()
		for j in 44:
			var a := TAU * j / 44.0
			var from := _around(a, _down_to(at - f.c.y, GAP - 0.002), GAP - 0.002)
			var out := 0.012 + 0.034 * pow(maxf(0.0, cos(a)), 2.0)
			var t: float = [0.0, 0.5, 1.0, 1.0, 0.5, 0.0][i]
			row.append(from + Vector3(sin(a), 0.0, cos(a)) * out * t + Vector3(0.0, -out * 0.24 * t - (0.0035 if i > 2 else 0.0), 0.0))
		rows.append(row)
	_sheet(rows.slice(0, 3), _own(1.0), Vector2(0.38, 0.0), f.c - Vector3(0.0, 0.5, 0.0), true)
	_sheet(rows.slice(2, 4), _own(0.9), Vector2(0.38, 0.0), f.c, true)
	_sheet(rows.slice(3), _own(0.55), Vector2(0.5, 0.0), f.c + Vector3(0.0, 0.5, 0.0), true)
	_strap(f.c.z + 0.014, at)
	return edge


func _tank() -> Callable:
	var f := _fit
	var hide := Color(0.030, 0.027, 0.024)
	var edge := func(a: float) -> float:
		return lerpf(f.eye.y - 0.070, f.eye.y + 0.040, smoothstep(0.10, 0.58, cos(a)))
	var brow := func(_a: float) -> float: return f.eye.y + 0.034
	_dome(edge, 0.014, hide * 0.8, Vector2(0.62, 0.0), 0.0, 0.0, 0.007)
	for k in 5:
		_rib((k - 2) * 0.0315, 0.012, 0.020, 0.0148, brow, hide, Vector2(0.55, 0.0))
	var line: Array[Vector3] = []               # a roll along the edge
	var wide := PackedFloat32Array()
	var tones := PackedColorArray()
	for j in 45:
		var a := TAU * j / 44.0
		line.append(_around(a, _down_to(float(edge.call(a)) + 0.004 - f.c.y, 0.014), 0.014))
		wide.append(0.0105)
		tones.append(hide)
	_tube(line, wide, tones, 8, Vector2(0.55, 0.0), false)
	for side: float in [1.0, -1.0]:             # the phones
		var at := Vector3(side * (f.rx + 0.019), f.eye.y - 0.018, f.c.z - 0.004)
		_ball(at, Vector3(0.020, 0.040, 0.036), hide * 1.2, 10, Vector2(0.55, 0.0))
		_ball(at + Vector3(side * 0.012, 0.0, 0.0), Vector3(0.012, 0.024, 0.021), BLACK * 0.7, 8, Vector2(0.4, 0.0))
	_strap(f.c.z + 0.010, f.eye.y - 0.040)
	return edge


func _ushanka() -> Callable:
	var f := _fit
	var fur := Color(0.200, 0.145, 0.100)
	var hide := Color(0.072, 0.078, 0.062)
	var at := f.eye.y + 0.036
	var edge := func(_a: float) -> float: return at
	_dome(func(_a: float) -> float: return at + 0.02, 0.026, hide, Vector2(0.9, 0.0), 0.0, 0.0, 0.006)
	const N := 72
	var first := _pos.size()
	var rows: Array = []
	for i in 13:                                # flaps turned up: one over the brow, one at each ear up to the crown
		var row := PackedVector3Array()
		for j in N:
			var a := TAU * j / N
			var side := absf(angle_difference(0.0, a))
			var brow := 1.0 - smoothstep(0.62, 0.78, side)
			var ear := smoothstep(0.90, 1.06, side) * (1.0 - smoothstep(2.05, 2.30, side))
			var tall := 0.047 + 0.030 * brow + 0.052 * ear
			var fat := 0.65 + 0.35 * maxf(brow, ear)
			var b := PI * i / 12.0
			var tuft := 1.0 + 0.09 * sin(j * 2.7 + i * 1.9) * cos(j * 4.1 - i * 3.3) + 0.05 * sin(j * 7.3 + i * 5.1)
			var out := 0.012 + sin(b) * 0.024 * tuft * fat
			var h := (0.5 - 0.5 * cos(b)) * tall
			row.append(_around(a, _down_to(at - f.c.y + minf(h, 0.045), out), out) + Vector3(0.0, maxf(0.0, h - 0.045), 0.0))
		rows.append(row)
	_sheet(rows, func(i: int, j: int, _p: Vector3) -> Color: return fur * (1.0 + 0.40 * sin(j * 5.3 + i * 3.7) * cos(i * 2.9 + j * 1.3)), Vector2(1.0, 0.0), f.c, true)
	for i in range(first, _pos.size()):         # tufts catch the light in every direction
		_normal[i] = (_normal[i] + Vector3(_rng.randf_range(-0.35, 0.35), _rng.randf_range(-0.35, 0.35), _rng.randf_range(-0.35, 0.35))).normalized()
	var crown := f.c + Vector3(0.0, f.up + 0.030, 0.0)      # the strings are tied on top
	var string := PackedColorArray([BLACK * 2.0, BLACK * 2.0, BLACK * 2.0, BLACK * 2.0])
	var thin := PackedFloat32Array([0.0022, 0.0022, 0.0022, 0.0022])
	for side: float in [1.0, -1.0]:
		_tube([Vector3(side * (f.rx + 0.020), at + 0.088, f.c.z), crown + Vector3(side * 0.045, -0.004, 0.0), crown + Vector3(side * 0.015, 0.003, 0.0), crown], thin, string, 5, Vector2(0.8, 0.0), true)
		_tube([crown, crown + Vector3(side * 0.018, 0.010, 0.012), crown + Vector3(side * 0.030, 0.003, 0.004), crown], thin, string, 5, Vector2(0.8, 0.0), true)
		_tube([crown, crown + Vector3(side * 0.010, 0.001, -0.016), crown + Vector3(side * 0.020, -0.003, -0.030), crown + Vector3(side * 0.024, -0.010, -0.042)], thin, string, 5, Vector2(0.8, 0.0), true)
	return edge


func _sunglasses() -> void:
	var f := _fit
	var gold := Color(0.52, 0.42, 0.22)
	var metal := Vector2(0.25, 0.9)
	var y := f.eye.y + 0.002
	var z := 0.0                                # in front of brow, cheeks and lashes
	for q: Vector2 in [Vector2(0.0, 0.010), Vector2(0.018, 0.016), Vector2(0.030, 0.016), Vector2(0.030, 0.0), Vector2(0.042, 0.010), Vector2(0.030, -0.018)]:
		var r := _face_reach(Vector3(q.x, y + q.y, f.c.z), Vector3.BACK)
		z = maxf(z, f.c.z + r + q.x * q.x * 5.0 - (0.006 if q.x < 0.01 else 0.0))
	z += 0.005
	var on := func(x: float, h: float) -> Vector3: return Vector3(x, y + h, z - x * x * 5.0)
	for side: float in [1.0, -1.0]:
		var outline: Array[Vector3] = []
		for i in 25:                            # a drop: wider below and outside
			var a := TAU * i / 24.0
			var h := sin(a) * (0.0165 if sin(a) > 0.0 else 0.0235)
			outline.append(on.call(side * (0.0325 + cos(a) * 0.0245 + (0.004 * sin(a) * -1.0 if sin(a) < 0.0 else 0.0)), h))
		var rows: Array = []
		for i in 4:
			var row := PackedVector3Array()
			for j in 24:
				row.append(Vector3(on.call(side * 0.0325, -0.002)).lerp(outline[j], i / 3.0))
			rows.append(row)
		_sheet(rows, Color(0.012, 0.013, 0.016), Vector2(0.05, 0.3), f.c, true)
		_sheet(rows, Color(0.012, 0.013, 0.016), Vector2(0.05, 0.3), f.c, true, true)
		var wide := PackedFloat32Array()
		var tones := PackedColorArray()
		for i in 25:
			wide.append(0.0012)
			tones.append(gold)
		_tube(outline, wide, tones, 5, metal, false)
		var arm: Array[Vector3] = [on.call(side * 0.0565, 0.007)]
		for i in 5:
			var back := lerpf(z - 0.030, f.c.z - 0.018, i / 4.0)
			var r := _face_reach(Vector3(0.0, y + 0.007, back), Vector3(side, 0.0, 0.0))
			arm.append(Vector3(side * maxf(r + 0.0025, 0.0600 + 0.002 * i), y + 0.007 - (0.010 if i == 4 else 0.0), back))
		_tube(arm, PackedFloat32Array([0.0014, 0.0014, 0.0014, 0.0014, 0.0016, 0.0020]), PackedColorArray([gold, gold, gold, gold, BLACK, BLACK]), 5, metal, true)
	for h: float in [0.004, 0.0135]:
		_tube([on.call(-0.011, h), on.call(0.0, h + 0.002) + Vector3(0.0, 0.0, 0.002), on.call(0.011, h)], PackedFloat32Array([0.0012, 0.0012, 0.0012]), PackedColorArray([gold, gold, gold]), 5, metal, false)


## The foam ring racing drivers wear under the helmet, open in front.
func _collar() -> void:
	var f := _fit
	var line: Array[Vector3] = []
	var middle := f.neck + Vector3(0.0, 0.012, 0.006)
	const N := 30
	var far := PackedFloat32Array()
	for i in N + 1:
		var a := lerpf(-1.0, 1.0, float(i) / N) * PI * 0.91 + PI
		var way := Vector3(sin(a), 0.0, cos(a))
		var r := 0.0
		for h: float in [0.0, 0.015, 0.03]:
			var hit := _face_reach(middle + Vector3(0.0, h + 0.016 * -cos(a), 0.0), way)
			if hit < 0.11:
				r = maxf(r, hit)
		far.append(clampf(r, 0.055, 0.085))
	for k in 6:
		for i in range(1, N):
			far[i] = (far[i - 1] + 2.0 * far[i] + far[i + 1]) * 0.25
	var wide := PackedFloat32Array()
	var tones := PackedColorArray()
	for i in N + 1:
		var a := lerpf(-1.0, 1.0, float(i) / N) * PI * 0.91 + PI
		line.append(middle + Vector3(sin(a), 0.0, cos(a)) * (far[i] + 0.020) + Vector3(0.0, 0.012 - 0.024 * cos(a), 0.0))
		wide.append(0.0235 * (0.80 if i == 0 or i == N else 1.0))
		tones.append(BLACK * 1.2)
	_tube(line, wide, tones, 12, Vector2(0.92, 0.0), true)
	for i in [6, N / 2, N - 6]:                 # bands of the player's colour round the foam
		var way: Vector3 = (line[i + 1] - line[i - 1]).normalized() * 0.007
		_tube([line[i] - way, line[i] + way], PackedFloat32Array([0.0245, 0.0245]), PackedColorArray([_own(0.9), _own(0.9)]), 12, Vector2(0.7, 0.0), false)


# ---------------------------------------------------------------- for the body

## The surface of the body itself, moved outwards. Its edges are cut by the shader.
func _shell(parts: Array, lift: float, numbers: Dictionary) -> Dictionary:
	var f := _fit
	var waist: float = f.rest["hips"].origin.y + 0.115
	var shoulder: Vector3 = f.rest["upper_arm.L"].origin
	var wrist: Vector3 = f.rest["hand.L"].origin
	var elbow: Vector3 = f.rest["forearm.L"].origin
	var glove: bool = numbers.kind == 2
	numbers["body"] = Vector4(waist, f.neck.y - 0.045, wrist.z if glove else f.neck.z - 0.004, shoulder.x)
	numbers["arm"] = Vector2(wrist.x - 0.040, wrist.x + 0.078) if glove else Vector2(elbow.x - 0.052, 0.0)
	if f.smooth.is_empty():                     # the same place moves the same way, or hard edges tear open
		var sum := {}
		for i in f.pos.size():
			var k := Vector3i(f.pos[i] * 5000.0)
			sum[k] = sum.get(k, Vector3.ZERO) + f.normal[i]
		for i in f.pos.size():
			var n: Vector3 = sum[Vector3i(f.pos[i] * 5000.0)]
			f.smooth.append(n.normalized() if n.length() > 0.2 else f.normal[i])
	var number := {}                            # vertex of the body -> vertex here
	var place := PackedFloat32Array()
	for t in range(0, f.tri.size(), 3):
		var use := true
		var near := false
		for e in 3:
			var v := f.tri[t + e]
			use = use and parts.has(int(f.part[v]))
			var p := f.pos[v]
			near = near or (absf(p.x) > numbers.arm.x if glove else p.y > waist and absf(p.x) < numbers.arm.x)
		if not use or not near:
			continue
		for e in 3:
			var v := f.tri[t + e]
			if not number.has(v):
				number[v] = _pos.size()
				# A collar stands up under it.
				var collar := (1.0 - smoothstep(0.09, 0.17, Vector2(f.pos[v].x, f.pos[v].z - f.neck.z).length())) * smoothstep(f.neck.y - 0.17, f.neck.y - 0.08, f.pos[v].y) if not glove else 0.0
				_pos.append(f.pos[v] + f.smooth[v] * (lift + 0.008 * collar))
				_normal.append(f.smooth[v])
				place.append_array([f.pos[v].x, f.pos[v].y, f.pos[v].z, f.smooth[v].y])
				for k in 4:
					_bones.append(f.bones[v * 4 + k])
					_weights.append(f.weights[v * 4 + k])
			_index.append(number[v])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = _pos
	arrays[Mesh.ARRAY_NORMAL] = _normal
	arrays[Mesh.ARRAY_CUSTOM0] = place
	arrays[Mesh.ARRAY_BONES] = _bones
	arrays[Mesh.ARRAY_WEIGHTS] = _weights
	arrays[Mesh.ARRAY_INDEX] = _index
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT)
	_pos = PackedVector3Array()
	_normal = PackedVector3Array()
	_bones = PackedInt32Array()
	_weights = PackedFloat32Array()
	_index = PackedInt32Array()
	return {"mesh": mesh, "on": "body", "cloth": numbers}


## A hard plate with rounded corners that lies on the body like on a table: at every point of it `on` gives [the surface, outwards, triangle].
## u, v: its middle; ru, rv: half its size in the same units.
func _plate(on: Callable, u: float, v: float, ru: float, rv: float, high: float, tone: Variant, look := PLASTIC, square := 4.0) -> void:
	const N := 26
	const RINGS := [0.0, 0.40, 0.72, 0.90, 0.985, 1.03, 1.05]
	const HIGH := [1.0, 0.98, 0.93, 0.85, 0.66, 0.25, -0.35]
	var middle: Array = on.call(u, v)
	if middle[2] < 0:
		return
	var rows: Array = []
	var who: Array = []
	for i in RINGS.size():
		var row := PackedVector3Array()
		var w: Array = []
		for j in N:
			var a := TAU * j / N
			var r: float = RINGS[i] / pow(pow(absf(cos(a)), square) + pow(absf(sin(a)), square), 1.0 / square)
			var p: Array = on.call(u + cos(a) * r * ru, v + sin(a) * r * rv)
			if p[2] < 0:
				p = middle
			row.append(p[0] + p[1] * high * HIGH[i])
			if i in [2, 4]:
				w.append(_along(p[2], p[0]))
		rows.append(row)
		who.append(w)
	who[0].resize(N)
	who[0].fill(_along(middle[2], middle[0]))
	who[1] = who[2]
	who[3] = who[2]
	who[5] = who[4]
	who[6] = who[4]
	for k in 6:                                 # hard, so it does not follow every fold
		for i in range(1, rows.size() - 2):
			for j in N:
				rows[i][j] = rows[i][j] * 0.5 + (rows[i][(j + 1) % N] + rows[i][(j + N - 1) % N] + rows[i - 1][j] + rows[i + 1][j]) * 0.125
	_sheet(rows, tone, look, middle[0] - middle[1] * 0.2, true, false, 0.0, who)
	_who = []


## Plates of the "turtle": chest, belly, ribs, spine, shoulder blades, shoulders.
func _plates() -> void:
	var f := _fit
	var top: float = f.rest["upper_arm.L"].origin.y
	var torso := func(a: float, y: float) -> Array:
		var way := Vector3(sin(a), 0.0, cos(a))
		var at := Vector3(0.0, y, 0.01)
		var hit := f.reach([Part.TORSO], at, way)
		return [at + way * (float(hit[0]) + 0.006), way, hit[1]]
	var dark := Color(0.034, 0.035, 0.040)
	for side: float in [1.0, -1.0]:
		_plate(torso, side * 0.50, top - 0.092, 0.41, 0.062, 0.016, _own(0.95))
		for k in 3:
			_plate(torso, side * 0.235, top - 0.192 - 0.052 * k, 0.200, 0.0215, 0.012, dark)
		_plate(torso, side * 0.98, top - 0.222, 0.40, 0.058, 0.011, dark)
		_plate(torso, side * 2.52, top - 0.105, 0.300, 0.062, 0.014, dark)
		_plate(torso, side * 2.45, top - 0.250, 0.330, 0.050, 0.011, dark)
		var s := "L" if side > 0.0 else "R"
		var arm: Transform3D = f.rest["upper_arm." + s]
		var limb := func(a: float, x: float) -> Array:
			var way := Vector3(0.0, cos(a), sin(a))
			var at := arm.origin + Vector3(side * x, 0.0, 0.0)
			var hit := f.reach([Part.ARM_L if side > 0.0 else Part.ARM_R, Part.TORSO], at, way, 0.14)
			return [at + way * (float(hit[0]) + 0.007), way, hit[1]]
		_plate(limb, 0.0, 0.047, 1.05, 0.056, 0.016, _own(0.95), PLASTIC, 2.6)
		_plate(limb, 0.0, 0.128, 0.92, 0.026, 0.012, dark, PLASTIC, 3.0)
	for k in 7:
		_plate(torso, PI, top - 0.022 - 0.0475 * k, 0.215 - 0.008 * absf(k - 2), 0.0205, 0.018, _own(0.95) if k % 2 == 0 else dark)


## Frame of a limb at its joint: the joint, along the upper bone, along the lower one, to the outside, across.
func _limb(names: Array, out: Vector3) -> Array:
	var from: Vector3 = _fit.rest[names[0]].origin
	var at: Vector3 = _fit.rest[names[1]].origin
	var to: Vector3 = _fit.rest[names[2]].origin
	var way := (to - from).normalized()
	var o := out.slide(way).normalized()
	return [at, (at - from).normalized(), (to - at).normalized(), o, way.cross(o).normalized()]


## How thick the limb is at the joint: to the outside and to the sides.
func _girth(names: Array, part: int, out: Vector3) -> Vector2:
	var l := _limb(names, out)
	var o := 0.0
	var side := 0.0
	for s: float in [-0.02, 0.0, 0.02]:
		var at: Vector3 = l[0] + l[2] * s
		o = maxf(o, _fit.reach([part], at, l[3], 0.2)[0])
		side = maxf(side, maxf(_fit.reach([part], at, l[4], 0.2)[0], _fit.reach([part], at, -l[4], 0.2)[0]))
	return Vector2(clampf(o, 0.025, 0.11), clampf(side, 0.025, 0.11))


## The soft part of a pad, all round the limb.
func _sleeve(names: Array, part: int, out: Vector3, from: float, to: float) -> void:
	const AROUND := 22
	const ROWS := 12
	var l := _limb(names, out)
	var far: Array = []
	var who: Array = []
	for i in ROWS:
		var s := lerpf(from, to, i / (ROWS - 1.0))
		var at: Vector3 = l[0] + (l[1] if s < 0.0 else l[2]) * s
		var row := PackedFloat32Array()
		var w: Array = []
		for j in AROUND:
			var a := TAU * j / AROUND
			var hit := _fit.reach([part], at, l[3] * cos(a) + l[4] * sin(a), 0.2)
			row.append(hit[0])
			w.append(_along(hit[1], at + (l[3] * cos(a) + l[4] * sin(a)) * float(hit[0])) if hit[1] >= 0 else [])
		for j in AROUND * 2:                    # a gap in the mesh: as its neighbour
			if w[j % AROUND].is_empty():
				row[j % AROUND] = row[posmod(j - 1, AROUND)]
				w[j % AROUND] = w[posmod(j - 1, AROUND)]
		far.append(row)
		who.append(w)
	if who.any(func(w: Array) -> bool: return w.has([])):
		return
	var rows: Array = []
	for i in ROWS:
		var s := lerpf(from, to, i / (ROWS - 1.0))
		var at: Vector3 = l[0] + (l[1] if s < 0.0 else l[2]) * s
		var row := PackedVector3Array()
		for j in AROUND:
			var a := TAU * j / AROUND
			var r: float = maxf(far[i][j], (far[i][posmod(j - 1, AROUND)] + far[i][(j + 1) % AROUND] + far[maxi(i - 1, 0)][j] + far[mini(i + 1, ROWS - 1)][j]) * 0.25)
			row.append(at + (l[3] * cos(a) + l[4] * sin(a)) * (r + (0.001 if i == 0 or i == ROWS - 1 else 0.0065)))
		rows.append(row)
	var tone := func(i: int, _j: int, _p: Vector3) -> Color: return _own(0.75) if i in [1, 2, ROWS - 3, ROWS - 2] else BLACK * 1.3
	_sheet(rows, tone, Vector2(0.9, 0.0), l[0], true, false, 0.0, who)
	_who = []


## The hard cap over a joint, in its own frame: y along the limb, z to the outside.
func _cup(girth: Vector2, long: float) -> void:
	const N := 24
	var size := Vector3(girth.y + 0.007, long, girth.x + 0.017)
	for layer in 2:                             # the rubber rim it sits in, then the cap with three steps
		var rows: Array = []
		for i in 11:
			var row := PackedVector3Array()
			var b := lerpf(1.12, PI * 0.5 + 0.30, i / 10.0) if layer == 0 else 1.42 * i / 10.0
			for j in N:
				var a := TAU * j / N
				var d := Vector2(cos(a), sin(a)) / pow(pow(absf(cos(a)), 3.0) + pow(absf(sin(a)), 3.0), 1.0 / 3.0)
				var p := Vector3(d.x * sin(b) * size.x, d.y * sin(b) * size.y, cos(b) * size.z)
				if layer == 0:
					p *= Vector3(1.09, 1.11, 0.90)
				else:
					p.z += 0.0042 * smoothstep(0.35, 0.65, absf(fposmod(p.y / size.y * 1.9, 1.0) - 0.5) * 2.0) * cos(b)
				row.append(p)
			rows.append(row)
		_sheet(rows, BLACK * 0.9 if layer == 0 else _own(1.0), RUBBER if layer == 0 else PLASTIC, Vector3(0.0, 0.0, -0.1), true)
	for side: float in [1.0, -1.0]:
		for y: float in [0.62, -0.62]:
			_ball(Vector3(side * size.x * 0.52, y * size.y, size.z * 0.62), Vector3(0.0045, 0.0045, 0.0035), Color(0.45, 0.45, 0.46), 5, Vector2(0.3, 0.9))


## The plate down the shin, below the knee pad.
func _shin(s: String, part: int) -> void:
	var l := _limb(["thigh." + s, "shin." + s, "foot." + s], Vector3.BACK)
	var on := func(a: float, y: float) -> Array:
		var way: Vector3 = l[3] * cos(a) + l[4] * sin(a)
		var at: Vector3 = l[0] + l[2] * y
		var hit := _fit.reach([part], at, way, 0.2)
		return [at + way * (float(hit[0]) + 0.004), way, hit[1]]
	_plate(on, 0.0, 0.205, 0.82, 0.095, 0.014, _own(0.95), PLASTIC, 3.0)
	_plate(on, 0.0, 0.205, 0.20, 0.078, 0.021, BLACK * 1.4, PLASTIC, 3.0)
