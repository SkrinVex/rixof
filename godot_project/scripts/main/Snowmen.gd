class_name Snowmen
extends Node3D
## Snowmen: on the maps in winter (SnowmanPlaces.gd, or "snowmen" of a terrain.json) and as a prop from the garage at any time of the year. How they stand,
## break and melt is core/Snowmen.cpp, how they are made is SnowmanShapes.gd; this draws them, brings them and takes them away.
##   "snowmen": [{"at": [x, z] or [x, y, z], "yaw": degrees, 0 looks along +z, "kind": id of SnowmanShapes.KINDS, "size": 1.0}]
## Every snowman is one RenderingServer skeleton: a bone per ball, per piece of a ball and per thing it wears, so it stays one or two
## draw calls, whole or in forty pieces. The replay shows the same poses out of its history.

const PLACES := preload("res://scripts/main/SnowmanPlaces.gd")
const SHAPES := preload("res://scripts/main/SnowmanShapes.gd")
const SNOW := preload("res://assets/effects/snowman_snow.gdshader")
const THINGS := preload("res://assets/effects/snowman_things.gdshader")
const POOL := preload("res://assets/effects/snowman_pool.gdshader")
const BONES := 36               # balls and their pieces; the things come after them
const AWAY := 110.0             # m nobody may be near while a broken one on the map is built anew
const AFTER := 45.0             # s it takes at least
const GRID := 8                 # the puddle follows the ground
const POOL_SIZE := 1.9

var main: Node
var _shapes := SHAPES.new()
var _known := false             # the simulation has the kinds
var _snow := ShaderMaterial.new()
var _things := ShaderMaterial.new()
var _bodies := {}               # kind -> [mesh of the balls, mesh of the things, bones]
var _pieces: ArrayMesh
var _drawn := {}                # id -> what is on the screen
var _places: Array = []         # of this map: {at, yaw, kind, size, id, broken: s}
var _own: Array[int] = []       # the player's, oldest first
var _look := 0.0
var _voices: Array[AudioStreamPlayer3D] = []
var _voice := 0
var _last_thump_msec := 0
var _last_thaw := -1.0


func _init(m: Node) -> void:
	main = m
	name = "Snowmen"


func _ready() -> void:
	_snow.shader = SNOW
	_things.shader = THINGS


func _exit_tree() -> void:
	for id: int in _drawn.keys():
		_forget(id)


## Red: height, green and blue: how it changes to the right and down.
static func _noise() -> Texture2D:
	const N := 128
	var n := FastNoiseLite.new()
	n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	n.frequency = 0.035
	n.fractal_octaves = 3
	n.seed = 11
	var img := n.get_seamless_image(N, N)
	img.convert(Image.FORMAT_L8)
	var h := img.get_data()
	var out := PackedByteArray()
	out.resize(N * N * 4)
	for y in N:
		for x in N:
			var i := y * N + x
			out[i * 4] = h[i]
			out[i * 4 + 1] = clampi(128 + (h[y * N + (x + 1) % N] - h[y * N + (x + N - 1) % N]) * 2, 0, 255)
			out[i * 4 + 2] = clampi(128 + (h[((y + 1) % N) * N + x] - h[((y + N - 1) % N) * N + x]) * 2, 0, 255)
			out[i * 4 + 3] = 255
	img = Image.create_from_data(N, N, false, Image.FORMAT_RGBA8, out)
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


static func own_limit() -> int:
	return 20 if OS.has_feature("mobile") else 40


static func balls_text(kind: int) -> String:
	return Loc.t("%d balls of snow", "%d снежных шара") % SHAPES.KINDS[kind].radius.size()


## kg, about: rolled snow weighs 420 kg/m3 (DENSITY in core/Snowmen.cpp).
static func weight(kind: int) -> int:
	var sum := 0.0
	for r: float in SHAPES.KINDS[kind].radius:
		sum += r * r * r
	return roundi(sum * 4.18879 * 420.0 / 5.0) * 5


# ---------------------------------------------------------------- coming and going

func load_map(entry: Dictionary) -> void:
	main.sim_node.clear_snowmen()
	_own.clear()
	_places.clear()
	var list: Variant = entry.get("snowmen")
	if not list is Array:
		for p: Array in PLACES.PLACES.get(str(entry.get("id", "")), []):
			_places.append({"at": Vector3(p[1], p[2], p[3]), "yaw": deg_to_rad(p[4]), "kind": SHAPES.find(p[0]), "size": 1.0, "id": 0, "broken": 0.0})
	else:
		for d: Variant in list:
			if not d is Dictionary or not d.get("at") is Array or d.at.size() < 2 or not d.at.all(func(v: Variant) -> bool: return v is float or v is int):
				continue
			var at := Vector3(d.at[0], d.at[1] if d.at.size() > 2 else 1e6, d.at[-1])
			_places.append({"at": at, "yaw": deg_to_rad(float(d.get("yaw", 0.0))), "kind": maxi(SHAPES.find(str(d.get("kind", "classic"))), 0), "size": clampf(float(d.get("size", 1.0)), 0.4, 2.5), "id": 0, "broken": 0.0})
	_look = 0.0


func _teach() -> void:
	if _known:
		return
	_known = true
	_snow.set_shader_parameter("noise_tex", _noise())
	var kinds := []
	for i in SHAPES.KINDS.size():
		var radius: Array = SHAPES.KINDS[i].radius
		kinds.append({"balls": radius.size(), "radius": radius, "things": _shapes.things(i)})
	main.sim_node.set_snowman_kinds(kinds)


func _stand(kind: int, at: Vector3, yaw: float, size: float, number: int, tag: int) -> int:
	_teach()
	at.y = main.sim_node.get_snowman_ground(at)
	return main.sim_node.add_snowman(kind, at, yaw, size, number, tag)


## One of the player's. False: there is no room for it.
func build(kind: int, at: Vector3, yaw: float) -> bool:
	for k in 7:             # next to the one that stands there already
		var side := Vector3(cos(yaw), 0.0, -sin(yaw)) * 1.3 * ceilf(k * 0.5) * (1.0 if k % 2 == 1 else -1.0)
		if main.sim_node.is_snowman_near(at + side, 1.15):
			continue
		_teach()
		_own = _own.filter(func(id: int) -> bool: return not main.sim_node.get_snowman(id).is_empty())
		while _own.size() >= own_limit():
			main.sim_node.remove_snowman(_own.pop_front())
		var id := _stand(kind, at + side, yaw, randf_range(0.94, 1.08), randi() & 0xffffff, 0)
		if id > 0:
			_own.append(id)
			return true
	return false


## From the garage: at the crosshair of the free camera, before the person on foot or before the car.
func build_here(kind: int, crosshair: Variant = null) -> bool:
	var at: Vector3
	var eye: Vector3
	if crosshair is Vector3:
		at = crosshair
		eye = main.camera.global_position
	elif main.is_walking:
		eye = main.walk_pos
		at = eye + (-main.camera.global_basis.z).slide(Vector3.UP).normalized() * 2.4
	else:
		eye = main.sim_node.get_vehicle_position()
		at = eye + main.sim_node.get_vehicle_direction().slide(Vector3.UP).normalized() * 7.5
	var way := (eye - at).slide(Vector3.UP)
	return build(kind, at, atan2(way.x, way.z))


func own_count() -> int:
	return _own.filter(func(id: int) -> bool: return not main.sim_node.get_snowman(id).is_empty()).size()


func remove_own() -> void:
	for id in _own:
		main.sim_node.remove_snowman(id)
	_own.clear()


func _keep_map() -> void:
	var eye: Vector3 = main.camera.global_position
	for i in _places.size():
		var p: Dictionary = _places[i]
		var s: Dictionary = main.sim_node.get_snowman(p.id) if p.id > 0 else {}
		if not main.winter_mode:        # in the thaw they melt like all the others
			p.broken = AFTER if s.is_empty() else 0.0
			continue
		if not s.is_empty() and s.untouched:
			p.broken = 0.0
			continue
		p.broken += 1.0
		var fresh: bool = p.id == 0
		if not fresh and (p.broken < AFTER or eye.distance_to(Vector3(p.at.x, eye.y, p.at.z)) < AWAY):
			continue
		main.sim_node.remove_snowman(p.id)
		p.id = _stand(p.kind, p.at, p.yaw, p.size, 1000 + i * 37, i + 1)
		p.broken = 0.0


# ---------------------------------------------------------------- saves

## Fits into the JSON header of a saved world.
func capture() -> Dictionary:
	if main.sim_node.get_snowman_revisions().is_empty():
		return {}
	var data: PackedByteArray = main.sim_node.save_snowmen()
	return {"size": data.size(), "data": Marshalls.raw_to_base64(data.compress(FileAccess.COMPRESSION_ZSTD))}


## `state`: none = an older save, or there were none. The map brings its own ones then.
func restore(state: Variant) -> void:
	if not state is Dictionary or not state.get("data") is String or not state.get("size") is float or state.size < 8.0 or state.size > 4e6:
		return
	var packed := Marshalls.base64_to_raw(state.data)
	var data := packed.decompress(int(state.size), FileAccess.COMPRESSION_ZSTD) if not packed.is_empty() else PackedByteArray()
	_teach()
	if data.is_empty() or not main.sim_node.restore_snowmen(data):
		return
	_own.clear()
	for p in _places:
		p.id = 0
	var list: PackedInt32Array = main.sim_node.get_snowman_revisions()
	for i in range(0, list.size(), 3):
		var tag: int = main.sim_node.get_snowman(list[i]).tag
		if tag == 0:
			_own.append(list[i])
		elif tag <= _places.size():
			_places[tag - 1].id = list[i]
		else:
			main.sim_node.remove_snowman(list[i])


# ---------------------------------------------------------------- every frame

func tick(delta: float) -> void:
	_look -= delta
	if _look <= 0.0:
		_look = 1.0
		if _places.size() > 0:
			_keep_map()
		var w: Weather = main.weather
		var night := 1.0 if main.time_hours < 6.0 or main.time_hours > 21.0 else 0.0
		main.sim_node.set_warmth(lerpf(1.0, 0.6, night) * (1.0 + 0.8 * w.rain()))
	show_all()
	if _known:
		var best_thump: Dictionary = {}
		for b: Dictionary in main.sim_node.take_snow_bursts():
			if int(b.type) == 2:
				var fx: Node3D = main.tire_effects
				if int(b.actor) >= 0:
					fx.throw_snow(b.at, b.velocity * 0.5, 0.12 + 0.2 * b.size, int(4.0 + 14.0 * b.size), 0.35 + 0.6 * b.size)
				if best_thump.is_empty() or float(b.size) > float(best_thump.size):
					best_thump = b
			else:
				_burst(b)
		if not best_thump.is_empty():
			_thump(best_thump.at, float(best_thump.size), int(best_thump.actor) >= 0)


## Whatever the simulation, or the moment of the replay, has to show.
func show_all() -> void:
	if not _known:
		return
	var list: PackedInt32Array = main.sim_node.get_snowman_revisions()
	if list.is_empty() and _drawn.is_empty():
		return
	var there := {}
	for i in range(0, list.size(), 3):
		there[list[i]] = true
		var d: Dictionary = _drawn.get(list[i], {})
		if d.is_empty():
			d = _bring(list[i], list[i + 2])
		if list[i + 1] == -1 or d.revision != list[i + 1]:
			d.revision = list[i + 1]
			_pose(list[i], d)
	for id: int in _drawn.keys():
		if not there.has(id):
			_forget(id)
	var thaw := 0.0 if main.winter_mode else 1.0
	if not is_equal_approx(thaw, _last_thaw):
		_last_thaw = thaw
		_snow.set_shader_parameter("thaw", thaw)
		_things.set_shader_parameter("thaw", thaw)


func _bring(id: int, kind: int) -> Dictionary:
	var rs := RenderingServer
	var parts := _meshes(kind)
	var node := Node3D.new()
	add_child(node)
	var skeleton := rs.skeleton_create()
	rs.skeleton_allocate_data(skeleton, parts[2], false)
	var d := {"node": node, "skeleton": skeleton, "revision": -2, "pool": null, "placed": false}
	for part: Array in [["balls", parts[0], _snow, 300.0], ["things", parts[1], _things, 120.0], ["pieces", _pieces, _snow, 300.0]]:
		var mi := MeshInstance3D.new()
		mi.mesh = part[1]
		mi.material_override = part[2]
		mi.visibility_range_end = part[3]
		mi.visible = part[0] != "pieces"
		node.add_child(mi)
		rs.instance_attach_skeleton(mi.get_instance(), skeleton)
		d[part[0]] = mi
	_drawn[id] = d
	return d


func _forget(id: int) -> void:
	var d: Dictionary = _drawn[id]
	for part: String in ["balls", "things", "pieces"]:
		RenderingServer.instance_attach_skeleton((d[part] as MeshInstance3D).get_instance(), RID())
	d.node.queue_free()
	RenderingServer.free_rid(d.skeleton)
	_drawn.erase(id)


func _pose(id: int, d: Dictionary) -> void:
	var node: Node3D = d.node
	if not d.placed:
		var info: PackedFloat32Array = main.sim_node.pose_snowman(id, RID(), Vector3.ZERO)
		if info.is_empty():
			return
		d.placed = true
		node.position = Vector3(info[3], info[4], info[5])
	var info: PackedFloat32Array = main.sim_node.pose_snowman(id, d.skeleton, node.position)
	if info.is_empty():
		return
	d.pieces.visible = info[0] < 0.5
	var box := AABB(-Vector3.ONE * info[6], Vector3.ONE * info[6] * 2.0)
	for part: String in ["balls", "things", "pieces"]:
		(d[part] as MeshInstance3D).custom_aabb = box
	if info[1] > 0.05 and info[2] > 0.0:
		if d.pool == null:
			d.pool = _puddle(node)
		var mat: ShaderMaterial = d.pool.material_override
		mat.set_shader_parameter("radius", info[1])
		mat.set_shader_parameter("wet", info[2])
	if d.pool != null:
		d.pool.visible = info[1] > 0.05 and info[2] > 0.0


func _puddle(node: Node3D) -> MeshInstance3D:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for j in GRID + 1:
		for i in GRID + 1:
			var uv := (Vector2(i, j) / GRID * 2.0 - Vector2.ONE) * POOL_SIZE
			var y: float = main.sim_node.get_snowman_ground(node.position + Vector3(uv.x, 0.0, uv.y))
			st.set_uv(uv)
			st.set_normal(Vector3.UP)
			st.add_vertex(Vector3(uv.x, clampf(y - node.position.y, -0.8, 0.8) + 0.02, uv.y))
	for j in GRID:
		for i in GRID:
			var p := j * (GRID + 1) + i
			for q: int in [p, p + 1, p + GRID + 1, p + 1, p + GRID + 2, p + GRID + 1]:
				st.add_index(q)
	var mat := ShaderMaterial.new()
	mat.shader = POOL
	mat.set_shader_parameter("noise_tex", _snow.get_shader_parameter("noise_tex"))
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.visibility_range_end = 60.0
	node.add_child(mi)
	return mi


# ---------------------------------------------------------------- what flies and what is heard

func _burst(b: Dictionary) -> void:
	var fx: Node3D = main.tire_effects
	var at: Vector3 = b.at
	var vel: Vector3 = b.velocity
	match int(b.type):
		0:                  # a piece pressed to crumbs
			fx.throw_snow(at, vel, b.size, 18, 0.80)
		1:                  # a crack
			fx.throw_snow(at, vel, b.size, 3, 0.10)
		2:
			if int(b.actor) >= 0:
				fx.throw_snow(at, vel * 0.5, 0.12 + 0.2 * b.size, int(4.0 + 14.0 * b.size), 0.35 + 0.6 * b.size)
			_thump(at, b.size, int(b.actor) >= 0)


func _thump(at: Vector3, loud: float, hit: bool) -> void:
	if main.vehicle_audio == null or DisplayServer.get_name() == "headless":
		return
	var rate: float = float(main.world_rate())
	if rate <= 0.01:
		return
	var now := Time.get_ticks_msec()
	if now - _last_thump_msec < 170:
		return
	_last_thump_msec = now
	if _voices.is_empty():
		for i in 3:
			var p := AudioStreamPlayer3D.new()
			p.unit_size = 2.6
			p.max_distance = 55.0
			p.max_db = -7.0
			add_child(p)
			_voices.append(p)
	_voice = (_voice + 1) % _voices.size()
	var v := _voices[_voice]
	var veh_bus := AudioServer.get_bus_index("VehEffects") >= 0
	var world_bus := AudioServer.get_bus_index("WorldEffects") >= 0
	v.bus = "VehEffects" if (hit and veh_bus) else ("WorldEffects" if world_bus else "Master")
	var title := "hit%d" % (1 + randi() % 3) if hit and loud > 0.22 else "fall%d" % (1 + randi() % 2)
	v.stream = main.vehicle_audio._load_wav("res://assets/sounds/snow/%s.ogg" % title, false)
	v.volume_db = linear_to_db(clampf(0.08 + loud * 0.36, 0.05, 0.44))
	v.pitch_scale = randf_range(0.92, 1.08) * maxf(0.35, minf(1.0, rate))
	v.global_position = at
	v.play()


# ---------------------------------------------------------------- meshes

func _meshes(kind: int) -> Array:
	if _bodies.has(kind):
		return _bodies[kind]
	var parts: Array = main.sim_node.get_snowman_surfaces()
	var snow := _skin(parts.slice(0, 3), true)
	if _pieces == null:
		_pieces = _skin(parts.slice(3), false)
	var things := _shapes.things(kind)
	var mesh := ArrayMesh.new()
	var a := _arrays()
	for i in things.size():
		var m: Dictionary = things[i].mesh
		var first: int = a[Mesh.ARRAY_VERTEX].size()
		a[Mesh.ARRAY_VERTEX].append_array(m.pos)
		a[Mesh.ARRAY_NORMAL].append_array(m.normal)
		a[Mesh.ARRAY_COLOR].append_array(m.color)
		a[Mesh.ARRAY_TEX_UV].append_array(m.uv)
		a[Mesh.ARRAY_TEX_UV2].append_array(m.look)
		for k: int in m.index:
			a[Mesh.ARRAY_INDEX].append(first + k)
		_bind(a, m.pos.size(), BONES + i)
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
	_bodies[kind] = [snow, mesh, BONES + things.size()]
	return _bodies[kind]


func _arrays() -> Array:
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array()
	a[Mesh.ARRAY_NORMAL] = PackedVector3Array()
	a[Mesh.ARRAY_COLOR] = PackedColorArray()
	a[Mesh.ARRAY_TEX_UV] = PackedVector2Array()
	a[Mesh.ARRAY_TEX_UV2] = PackedVector2Array()
	a[Mesh.ARRAY_BONES] = PackedInt32Array()
	a[Mesh.ARRAY_WEIGHTS] = PackedFloat32Array()
	a[Mesh.ARRAY_INDEX] = PackedInt32Array()
	return a


static func _bind(a: Array, count: int, bone: int) -> void:
	for i in count:
		a[Mesh.ARRAY_BONES].append_array([bone, 0, 0, 0])
		a[Mesh.ARRAY_WEIGHTS].append_array([1.0, 0.0, 0.0, 0.0])


func _skin(parts: Array, whole: bool) -> ArrayMesh:
	var a := _arrays()
	var coarse := PackedInt32Array()
	for part: Dictionary in parts:
		var first: int = a[Mesh.ARRAY_VERTEX].size()
		var pos: PackedVector3Array = part.pos
		var normal: PackedVector3Array = part.normal
		var bone: int = part.bone
		var ball := bone / 2.0 if whole else (0.0 if bone < 16 else 0.5 if bone < 28 else 1.0)
		a[Mesh.ARRAY_VERTEX].append_array(pos)
		a[Mesh.ARRAY_NORMAL].append_array(normal)
		for i in pos.size():
			a[Mesh.ARRAY_COLOR].append(Color(normal[i].x * 0.5 + 0.5, normal[i].y * 0.5 + 0.5, normal[i].z * 0.5 + 0.5, ball))
			var at: Vector3 = pos[i] + part.center      # in the ball, so a piece keeps its looks when it breaks out
			a[Mesh.ARRAY_TEX_UV].append(Vector2(at.x, at.y))
			a[Mesh.ARRAY_TEX_UV2].append(Vector2(at.z, part.deep[i]))
		for k: int in part.index:
			a[Mesh.ARRAY_INDEX].append(first + k)
		for k: int in part.coarse:
			coarse.append(first + k)
		_bind(a, pos.size(), bone)
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a, [], {0.12: coarse} if whole else {})
	return mesh
