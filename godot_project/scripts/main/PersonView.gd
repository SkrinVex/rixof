extends SubViewportContainer
## One person on show, dressed: turns all the way round under a finger or the mouse, up and down shows it from above or below,
## the wheel or two fingers bring it closer. Sits as in a car, stands, or walks on the spot. Nothing is kept while it is hidden.

const SEATED := preload("res://scripts/OccupantRig.gd")
const ON_FOOT := preload("res://scripts/WalkerRig.gd")
# A seated person facing +Z, metres from the hip: hips, chest, neck, head, elbow and hand L, R, knee and foot L, R.
const SEAT := [Vector3.ZERO, Vector3(0, 0.295, -0.170), Vector3(0, 0.445, -0.200), Vector3(0, 0.608, -0.234),
	Vector3(0.235, 0.253, 0.054), Vector3(0.160, 0.331, 0.319), Vector3(-0.235, 0.253, 0.054), Vector3(-0.160, 0.331, 0.319),
	Vector3(0.143, 0.022, 0.424), Vector3(0.121, -0.254, 0.313), Vector3(-0.140, 0.022, 0.424), Vector3(-0.119, -0.254, 0.313)]
const SEAT_SCALE := 0.92
const FOV := 28.0
# How much is seen from far away and up close: middle and height of the picture, m.
const FRAMES := {"sit": [Vector3(0, 0.22, 0), 1.52, Vector3(0, 0.62, -0.18), 0.50], "stand": [Vector3(0, 1.0, 0), 2.52, Vector3(0, 1.63, 0), 0.56]}
const PITCH := Vector2(-0.35, 1.05)

var occ                           # Occupants
var pose := "sit"                 # "sit", "stand", "walk"
var idle_turn := 3.0              # s without a touch until it turns by itself, INF = never
var yaw := 0.5
var pitch := 0.05
var closer := 0.0                 # 0 the whole person .. 1 the face
var pad := false                  # the right stick turns the person too

var _skin := ""
var _gear := []
var _vp: SubViewport
var _cam: Camera3D
var _pivot: Node3D
var _floor: Node3D
var _rig: OccupantRig
var _shown_closer := 0.0
var _drag := -1000                # pointer that turns the person: finger index, -1 mouse
var _fingers := {}
var _idle := 0.0


func _init() -> void:
	stretch = true
	mouse_default_cursor_shape = Control.CURSOR_DRAG


func _ready() -> void:
	visibility_changed.connect(_on_visibility)
	_on_visibility()


func show_person(skin: String, gear: Array) -> void:
	_skin = occ.skin(skin).id
	_gear = gear
	if is_visible_in_tree():
		_refresh()


func set_pose(id: String) -> void:
	pose = id
	show_person(_skin, _gear)


## 0..1, see closer; smoothly.
func zoom(to: float) -> void:
	closer = clampf(to, 0.0, 1.0)
	_idle = 0.0


func turn(by: Vector2) -> void:
	yaw = wrapf(yaw + by.x, -PI, PI)
	pitch = clampf(pitch + by.y, PITCH.x, PITCH.y)
	_idle = 0.0


func _refresh() -> void:
	if occ == null or _skin == "":
		return
	if _vp == null:
		_make_world()
	var kind: Script = SEATED if pose == "sit" else ON_FOOT
	if not is_instance_valid(_rig) or _rig.skin_id != _skin or _rig.get_script() != kind:
		_drop()
		_rig = kind.new()
		_rig.skin = occ.skin(_skin)
		_rig.skin_id = _skin
		_pivot.add_child(_rig)
	_floor.visible = pose != "sit"
	occ.dress(_rig, _gear)
	_place(0.0)


func _drop() -> void:
	if is_instance_valid(_rig):
		_rig.queue_free()
	_rig = null


func _make_world() -> void:
	_vp = SubViewport.new()
	_vp.own_world_3d = true
	_vp.transparent_bg = true
	_vp.msaa_3d = Viewport.MSAA_2X
	add_child(_vp)
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.10, 0.11, 0.13)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.72, 0.78, 0.88)
	env.ambient_light_energy = 0.55
	var we := WorldEnvironment.new()
	we.environment = env
	_vp.add_child(we)
	for l: Array in [[Vector3(-35, 35, 0), 1.1], [Vector3(-20, -140, 0), 0.5]]:
		var d := DirectionalLight3D.new()
		d.rotation_degrees = l[0]
		d.light_energy = l[1]
		_vp.add_child(d)
	_cam = Camera3D.new()
	_cam.fov = FOV
	_cam.near = 0.1
	_vp.add_child(_cam)
	_pivot = Node3D.new()
	_vp.add_child(_pivot)
	_floor = Node3D.new()
	_vp.add_child(_floor)
	for ring: Array in [[0.62, 0.03, Color(0.17, 0.18, 0.21), -0.018], [0.64, 0.02, RixofUI.COL_ACCENT, -0.030]]:
		var disc := MeshInstance3D.new()
		var mesh := CylinderMesh.new()
		mesh.top_radius = ring[0]
		mesh.bottom_radius = ring[0]
		mesh.height = ring[1]
		mesh.radial_segments = 72
		mesh.rings = 1
		var mat := StandardMaterial3D.new()
		mat.albedo_color = ring[2]
		mat.roughness = 0.8
		mesh.material = mat
		disc.mesh = mesh
		disc.position.y = ring[3]
		_floor.add_child(disc)


func _on_visibility() -> void:
	set_process(is_visible_in_tree())
	_drag = -1000
	_fingers.clear()
	if is_visible_in_tree():
		_refresh()
	else:
		_drop()


func _process(dt: float) -> void:
	_idle += dt
	if pad and not Input.get_connected_joypads().is_empty():
		var id: int = Input.get_connected_joypads()[0]
		var stick := Vector2(Input.get_joy_axis(id, JOY_AXIS_RIGHT_X), Input.get_joy_axis(id, JOY_AXIS_RIGHT_Y))
		if stick.length() > 0.25:
			turn(stick * Vector2(3.2, 1.4) * dt)
	if _drag == -1000 and _fingers.is_empty() and _idle > idle_turn:
		yaw = wrapf(yaw + dt * 0.35, -PI, PI)
	_place(dt)


func _place(dt: float) -> void:
	if not is_instance_valid(_rig) or not _rig.has_model():
		return
	_pivot.rotation = Vector3.ZERO            # the rigs are posed in the world
	if pose == "sit":
		_rig.grips = {"L": OccupantRig.KNEES, "R": OccupantRig.KNEES}
		_rig.apply_state({"nodes": PackedVector3Array(SEAT), "scale": SEAT_SCALE, "head_up": Vector3.UP, "head_fwd": Vector3.BACK})
		if _rig.is_human:
			_rig.blink(dt)
	else:
		(_rig as WalkerRig).step(dt, Vector3.ZERO, PI, Vector3.BACK * 1.4 if pose == "walk" else Vector3.ZERO, true)
	_pivot.rotation.y = yaw
	_shown_closer = closer if dt == 0.0 else lerpf(_shown_closer, closer, 1.0 - exp(-10.0 * dt))
	var f: Array = FRAMES["sit" if pose == "sit" else "stand"]
	var near_one: Vector3 = (f[2] as Vector3).rotated(Vector3.UP, yaw)
	var mid: Vector3 = (f[0] as Vector3).lerp(near_one, _shown_closer)
	# Never cut off at the sides on a narrow picture.
	var high: float = lerpf(f[1], f[3], _shown_closer) * maxf(1.0, 0.72 * size.y / maxf(size.x, 1.0))
	_cam.look_at_from_position(mid + Vector3(0, sin(pitch), cos(pitch)) * high * 0.5 / tan(deg_to_rad(FOV * 0.5)), mid)


func _gui_input(e: InputEvent) -> void:
	if e is InputEventMouseButton and e.button_index == MOUSE_BUTTON_LEFT:
		if not e.pressed:                 # also of a finger that left the picture and was lifted elsewhere
			_fingers.clear()
			_drag = -1000
		elif _fingers.is_empty():
			_drag = -1
	elif e is InputEventMouseButton and e.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
		if e.pressed:
			zoom(closer + (0.12 if e.button_index == MOUSE_BUTTON_WHEEL_UP else -0.12))
	elif e is InputEventScreenTouch:
		if e.pressed:
			if e.index == 0:
				_fingers.clear()
			_fingers[e.index] = e.position
		else:
			_fingers.erase(e.index)
		_drag = _fingers.keys()[0] if _fingers.size() == 1 else -1000
	elif e is InputEventScreenDrag and _fingers.has(e.index):
		if _fingers.size() == 2:
			var other: Vector2 = _fingers[_fingers.keys().filter(func(i: int) -> bool: return i != e.index)[0]]
			zoom(closer + (e.position.distance_to(other) - (_fingers[e.index] as Vector2).distance_to(other)) * 0.0035)
		elif _drag == e.index:
			_turn_by(e.relative)
		_fingers[e.index] = e.position
	elif e is InputEventMouseMotion and _drag == -1:
		_turn_by(e.relative)
	else:
		return
	accept_event()


func _turn_by(way: Vector2) -> void:
	turn(Vector2(way.x * 0.012, way.y * 0.006))
