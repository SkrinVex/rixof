extends CrashDummyRig
class_name OccupantRig
## A person or the crash dummy posed by the 12 nodes of get_dummy_states(). Hands go exactly to the grips given by
## OccupantHands (wheel rim, lever, knees); eyes blink. Characters: docs/OCCUPANTS.md, "Skins".

const KNEES := &"knees"
const SHAPES := preload("res://scripts/main/GearShapes.gd")

var skin := {}                     # entry of the catalogue
var skin_id := ""
var body_scale := MODEL_SCALE
var grips := {}                    # "L"/"R" -> Transform3D of the hand in the world, KNEES, or missing = follow the nodes
var finger_curl := {"L": 0.35, "R": 0.35}   # 0 open palm, 1 fist
var elbow_out := 0.45
var feet := {}                     # "L"/"R" -> [ankle in the world, direction of the foot in the world]; missing = in front of the seat
var twist := 0.0                   # turn of the shoulders after a handlebar, radians, + to the left
var cast_shadows := true

var head_mesh: MeshInstance3D = null
var is_human := false
var limp := false
var _bone := {}
var _blink := {}                   # blend shape name -> index
var _blink_t := 2.0
var _head_axes := Basis.IDENTITY
var _hand_world := {}              # where each hand ended up, for smooth hand-overs
var _curl_bones := {}              # "L"/"R" -> Array of [bone_idx, rest_quat, factor]
var _last_curl := {"L": NAN, "R": NAN}
var _last_rag_fwd := Vector3.ZERO
var gear := []                     # what the person wears, see wear
var _gear_nodes: Array[MeshInstance3D] = []
var _gear_joints: Array = []       # [node, upper bone, lower bone, its tip, outside of the limb in the lower bone]
var _own_head: Mesh = null         # with the own cap and hair


func _build_rig() -> void:
	is_human = skin_id != "" and skin_id != "crash_dummy"
	if is_human:
		_head_node = Node3D.new()
		_head_node.name = "HeadVisibilityProxy"
		add_child(_head_node)
		_model_root = Node3D.new()
		_model_root.name = "ModelRoot"
		add_child(_model_root)
		var scene := load_scene(skin)
		if scene != null:
			_model_root.add_child(scene)
			_skel = scene.find_children("*", "Skeleton3D", true, false)[0]
			_body_mesh = scene.find_child("Body", true, false) as MeshInstance3D
			head_mesh = scene.find_child("Head", true, false) as MeshInstance3D
			_hips_rest_y = _skel.get_bone_global_rest(_skel.find_bone("DEF-hips")).origin.y
			if head_mesh != null:
				_blink["Blink"] = head_mesh.find_blend_shape_by_name("Blink")
	else:
		super()
		skin_id = "crash_dummy"
	if _skel == null:
		return
	for i in _skel.get_bone_count():
		_bone[String(_skel.get_bone_name(i)).trim_prefix("DEF-")] = i
	_curl_bones.clear()
	_last_curl = {"L": NAN, "R": NAN}
	for s: String in ["L", "R"]:
		var arr: Array = []
		for f: String in ["f_index", "f_middle", "f_ring", "f_pinky", "thumb"]:
			for j in 3:
				var bi: int = _bone.get("%s.0%d.%s" % [f, j + 1, s], -1)
				if bi < 0:
					continue
				var fac: float = [0.95, 1.35, 0.9][j] if f != "thumb" else [0.1, 0.35, 0.5][j]
				arr.append([bi, _skel.get_bone_rest(bi).basis.get_rotation_quaternion(), fac])
		_curl_bones[s] = arr


## The scene of a character, checked: skeleton with the bones of the crash dummy, meshes Body and Head.
static func load_scene(entry: Dictionary) -> Node3D:
	var path := str(entry.get("file", ""))
	var scene: Node3D = null
	if ResourceLoader.exists(path):
		scene = (load(path) as PackedScene).instantiate() as Node3D
	elif FileAccess.file_exists(path):
		var doc := GLTFDocument.new()
		var st := GLTFState.new()
		if doc.append_from_file(path, st) == OK:
			scene = doc.generate_scene(st) as Node3D
	if scene == null:
		return null
	var skels := scene.find_children("*", "Skeleton3D", true, false)
	if not skels.is_empty() and scene.find_child("Body", true, false) is MeshInstance3D:
		var sk: Skeleton3D = skels[0]
		for i in sk.get_bone_count():      # files made elsewhere may use "_" for "."
			var n := String(sk.get_bone_name(i))
			if n.ends_with("_L") or n.ends_with("_R"):
				sk.set_bone_name(i, n.left(-2) + "." + n.right(1))
		var ok := true
		for b: String in ["hips", "spine.001", "spine.002", "spine.003", "neck", "head", "upper_arm.L", "forearm.L", "hand.L",
				"upper_arm.R", "forearm.R", "hand.R", "thigh.L", "shin.L", "foot.L", "thigh.R", "shin.R", "foot.R"]:
			ok = ok and sk.find_bone("DEF-" + b) >= 0
		if ok:
			return scene
	push_warning("Character %s: no suitable skeleton" % path)
	scene.free()
	return null


func has_model() -> bool:
	return _skel != null


## Things of main/PeopleGear.gd, by the names of GearShapes.gd: at most one for each place of the body. accent: their colour.
func wear(things: Array, accent: Color) -> void:
	if _skel == null or gear == [things, accent]:
		return
	gear = [things.duplicate(), accent]
	for n in _gear_nodes:
		n.queue_free()
	_gear_nodes.clear()
	_gear_joints.clear()
	if _own_head == null and head_mesh != null:
		_own_head = head_mesh.mesh
	var bare: Mesh = _own_head
	var hat := false
	var closed := false
	for thing: String in things:
		var made := SHAPES.build(thing, skin_id, _skel, _body_mesh, head_mesh)
		if made.has("closed"):
			hat = true
			closed = closed or made.closed
			bare = made.get("head", bare)
		for part: Dictionary in made.parts:
			_hang(thing, part, accent)
	if closed:                                 # nobody sees glasses behind a dark visor
		for n in _gear_nodes:
			if n.get_meta("thing") == "shades":
				n.visible = false
				n.set_meta("covered", true)
	if head_mesh != null:
		head_mesh.mesh = bare
	if _head_attach != null:                   # the marks of the dummy
		_head_attach.set_meta("covered", hat)
		_chest_attach.visible = not (things.has("armor") or things.has("vest"))
	if not _gear_joints.is_empty() and not _skel.skeleton_updated.is_connected(_place_pads):
		_skel.skeleton_updated.connect(_place_pads)
	_place_pads()
	_show_gear()


func _hang(thing: String, part: Dictionary, accent: Color) -> void:
	var places := [part.on]
	if part.on in ["elbow", "knee"]:
		places = [part.on + ".L", part.on + ".R"]
	for on: String in places:
		var mi := MeshInstance3D.new()
		mi.name = "Gear_%s_%s" % [thing, on.replace(".", "_")]
		mi.mesh = part.mesh
		mi.material_override = SHAPES.cloth(part.cloth, accent) if part.has("cloth") else SHAPES.paint(accent, part.get("pull", 0.0))
		mi.set_meta("thing", thing)
		mi.set_meta("head", on == "head")
		if on == "body":
			_skel.add_child(mi)
			mi.skin = _body_mesh.skin
			mi.skeleton = NodePath("..")
		elif _bone.has(on):
			var hold := BoneAttachment3D.new()
			hold.name = "GearOn_" + on
			hold.bone_name = _skel.get_bone_name(_bone[on])
			_skel.add_child(hold)
			hold.add_child(mi)
			mi.tree_exited.connect(hold.queue_free)
		else:
			_skel.add_child(mi)
			var s := on.right(1)
			var elbow := on.begins_with("elbow")
			var lower: String = ("forearm." if elbow else "shin.") + s
			var out := _skel.get_bone_global_rest(_bone[lower]).basis.inverse() * (Vector3.FORWARD if elbow else Vector3.BACK)
			_gear_joints.append([mi, _bone[("upper_arm." if elbow else "thigh.") + s], _bone[lower], _bone[("hand." if elbow else "foot.") + s], out])
		_gear_nodes.append(mi)


## Pads sit over the joint, on the outside of the bend, whichever way the limb is turned.
func _place_pads() -> void:
	for j: Array in _gear_joints:
		var from := _skel.get_bone_global_pose(j[1]).origin
		var low := _skel.get_bone_global_pose(j[2])
		var to := _skel.get_bone_global_pose(j[3]).origin
		var upper := (low.origin - from).normalized()
		var lower := (to - low.origin).normalized()
		var way := (upper + lower).normalized() if upper.dot(lower) > -0.95 else upper
		var bend := (upper - lower) * 0.5           # its length is the sine of half the bend
		var out := (low.basis * (j[4] as Vector3)).slide(way).normalized()
		out = out.lerp(bend.normalized(), smoothstep(0.06, 0.30, bend.length())).slide(way).normalized()
		(j[0] as MeshInstance3D).transform = Transform3D(Basis(way.cross(out), way, out), low.origin)


## Goes with the body: its shadow, and the head that is not drawn in first person.
func _show_gear() -> void:
	var shadow := _body_mesh.cast_shadow
	for n in _gear_nodes:
		var here: bool = _head_visible or not n.get_meta("head")
		n.visible = not n.has_meta("covered") and (here or cast_shadows and is_human)
		n.cast_shadow = shadow if here else GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	if _head_attach != null:
		_head_attach.visible = _head_visible and not _head_attach.get_meta("covered", false)


## First person: the head is not drawn but keeps its shadow.
func set_head_visible(vis: bool) -> void:
	var changed := vis != _head_visible
	if not is_human:
		super(vis)
		if changed:
			_show_gear()
		return
	_head_visible = vis
	_head_node.visible = vis
	if changed:
		_show_gear()
	if head_mesh == null:
		return
	head_mesh.visible = vis or cast_shadows
	head_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY if not vis else _body_mesh.cast_shadow


## Speak, Blink, Smile, Brows, Strain: 0..1
func set_face(channel: String, value: float) -> void:
	if head_mesh == null:
		return
	if not _blink.has(channel):
		_blink[channel] = head_mesh.find_blend_shape_by_name(channel)
	if _blink[channel] >= 0:
		head_mesh.set_blend_shape_value(_blink[channel], value)


## Between the eyes, in the world.
func eye_position() -> Vector3:
	if _bone.has("EYE.L") and _bone.has("EYE.R"):
		return _skel.global_transform * ((_skel.get_bone_global_pose(_bone["EYE.L"]).origin + _skel.get_bone_global_pose(_bone["EYE.R"]).origin) * 0.5)
	var h := _skel.global_transform * _skel.get_bone_global_pose(_bone["head"])
	return h * Vector3(0.0, 0.09, 0.09)


## The head in the world: x to its right, y up, z where the face looks.
func head_axes() -> Basis:
	return _head_axes


func hand_position(s: String) -> Transform3D:
	return _hand_world.get(s, Transform3D.IDENTITY)


func blink(dt: float) -> void:
	_blink_t -= dt
	if _blink_t < 0.16:
		set_face("Blink", sin(PI * clampf(_blink_t / 0.16, 0.0, 1.0)))
		if _blink_t <= 0.0:
			_blink_t = randf_range(3.0, 6.0)


func apply_state(state: Dictionary) -> void:
	var pts: PackedVector3Array = state.get("nodes", PackedVector3Array())
	visible = pts.size() >= 12 and _skel != null
	if not visible:
		return
	body_scale = float(state.get("scale", body_scale))
	limp = bool(state.get("ejected", false)) or bool(state.get("ragdoll_in_cabin", false))
	var shadow := GeometryInstance3D.SHADOW_CASTING_SETTING_ON if state.get("ejected", false) or (is_human and cast_shadows) else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	if _shadow_state != shadow:
		_shadow_state = shadow
		_body_mesh.cast_shadow = shadow
		if head_mesh != null and _head_visible:
			head_mesh.cast_shadow = shadow
		_show_gear()

	# A hit tears hands off the wheel and feet off the pedals; they follow the nodes until the person has a hold again.
	var off: Vector2 = state.get("hands_off", Vector2.ZERO)
	var loose_feet := smoothstep(0.25, 0.7, float(state.get("shock", 0.0)))
	var head_up: Vector3 = state.get("head_up", Vector3.UP)
	var head_fwd: Vector3 = state.get("head_fwd", Vector3.FORWARD)
	_head_axes = Basis(head_fwd.cross(head_up), head_up, head_fwd)
	var up := (pts[1] - pts[0]).normalized()
	var fwd: Vector3
	if limp:
		# When airborne or tumbling, legs can straighten or trail behind the pelvis: derive forward
		# from the left-right hip/elbow width cross spine-up so the torso never flips 180 deg!
		var left_span := ((pts[8] - pts[10]) + (pts[4] - pts[6]) * 0.6).slide(up)
		if left_span.length_squared() > 0.008:
			fwd = left_span.cross(up).normalized()
		else:
			var knee_fwd := ((pts[8] + pts[10]) * 0.5 - pts[0]).slide(up)
			fwd = knee_fwd.normalized() if knee_fwd.length() > 0.08 else head_fwd.slide(up).normalized()
		if _last_rag_fwd.length_squared() > 0.5:
			var prev_proj := _last_rag_fwd.slide(up)
			if prev_proj.length_squared() > 0.04:
				prev_proj = prev_proj.normalized()
				if fwd.dot(prev_proj) < -0.2:
					fwd = prev_proj
				else:
					fwd = prev_proj.lerp(fwd, 0.35).normalized()
		_last_rag_fwd = fwd
	else:
		fwd = ((pts[8] + pts[10]) * 0.5 - pts[0]).slide(up)
		fwd = fwd.normalized() if fwd.length() > 0.1 else head_fwd
		_last_rag_fwd = fwd
	var rb := _orient_model_basis(fwd, up)
	_model_root.global_transform = Transform3D(rb.scaled(Vector3.ONE * body_scale), pts[0] - rb.y * (_hips_rest_y * body_scale))
	var to_world := _skel.global_transform
	var inv := to_world.affine_inverse()
	var p := inv * pts

	_skel.reset_bone_poses()
	_aim_bone_y(_bone["spine.001"], p[1] - p[0], 0.35)
	_aim_bone_y(_bone["spine.002"], p[1] - p[0], 0.65)
	_aim_bone_y(_bone["spine.003"], p[2] - p[1], 0.75)
	if twist != 0.0 and not limp:
		for b: String in ["spine.002", "spine.003"]:      # both stand along the back, so their own Y is the axis
			_skel.set_bone_pose_rotation(_bone[b], _skel.get_bone_pose_rotation(_bone[b]) * Quaternion(Vector3.UP, twist * 0.5))
		_lean_to_grips(inv)
	_aim_bone_y(_bone["neck"], p[3] - p[2], 0.5)
	_orient_bone_yz(_bone["head"], inv.basis * head_up, inv.basis * head_fwd)
	if not is_human and not _head_visible:
		_skel.set_bone_pose_scale(_b_head, Vector3.ONE * 0.001)
		_skel.set_bone_pose_scale(_b_neck, Vector3.ONE * 0.001)
	for s: String in ["L", "R"]:
		var o := 0 if s == "L" else 2
		var left := 1.0 if s == "L" else -1.0
		# A seated leg bends up, a limp one the way the nodes say.
		var knee_pole := Vector3(0.25 * left, 1.0, 0.6)
		if limp:
			knee_pole = p[8 + o] - (p[0] + p[9 + o]) * 0.5
		var foot: Array = feet.get(s, []) if not limp else []
		var ankle := p[9 + o] + inv.basis * (up * 0.06 if not limp else Vector3.ZERO)
		if not foot.is_empty():
			ankle = (inv * (foot[0] as Vector3)).lerp(ankle, loose_feet)
		_two_bone("thigh." + s, "shin." + s, "foot." + s, ankle, knee_pole)
		if not limp:
			_aim_bone_y(_bone["foot." + s], inv.basis * (foot[1] as Vector3) if not foot.is_empty() else Vector3(0.12 * left, -0.35, 1.0))
		var elbow_pole := Vector3(left * elbow_out, -1.0, -0.25)
		var g: Variant = null if limp else grips.get(s)
		if g is StringName:
			g = knee_grip(s)
		var free := smoothstep(0.0, 1.0, off.x if s == "L" else off.y) if g != null else 1.0
		if free > 0.0:
			var at := p[5 + o]
			var on_belt: bool = limp and state.get("belted", false)
			if on_belt:
				at = _clear_thigh(s, at)
			# Measure elbow bend from the shoulder of this skin. Using the chest
			# here can put the elbow on the other side of a nearly straight arm.
			var shoulder := _skel.get_bone_global_pose(_bone["upper_arm." + s]).origin
			var axis := (at - shoulder).normalized()
			var hanging := (p[4 + o] - shoulder).slide(axis)
			var outward := elbow_pole.slide(axis)
			if outward.length_squared() < 0.01:
				outward = Vector3(left, 0.0, -0.5).slide(axis)
			outward = outward.normalized()
			if on_belt:
				# A relaxed elbow can swing away from the ribs, never through them.
				hanging += outward * maxf(0.055 - hanging.dot(outward), 0.0)
			elif hanging.length_squared() < 0.0004:
				hanging = outward
			var grip: Transform3D = inv * (g as Transform3D) if g != null else Transform3D.IDENTITY
			if g != null:
				at = grip.origin.lerp(at, free)
				hanging = elbow_pole.normalized().lerp(hanging.normalized(), free)
			elif not limp and off == Vector2.ZERO:
				hanging = elbow_pole
			_two_bone("upper_arm." + s, "forearm." + s, "hand." + s, at, hanging)
			var forearm := _skel.get_bone_global_pose(_bone["forearm." + s]).basis.y.normalized()
			_aim_bone_y(_bone["hand." + s], forearm, 0.85)
			var pose := _skel.get_bone_global_pose(_bone["hand." + s])
			if g != null and free < 1.0:
				_set_global(_bone["hand." + s], grip.basis.orthonormalized().slerp(pose.basis.orthonormalized(), free))
			_hand_world[s] = (to_world * Transform3D(pose.basis.orthonormalized(), pose.origin)).orthonormalized()
		else:
			var local: Transform3D = inv * (g as Transform3D)
			_reach("shoulder." + s, "upper_arm." + s, "forearm." + s, "hand." + s, local.origin)
			_two_bone("upper_arm." + s, "forearm." + s, "hand." + s, local.origin, elbow_pole)
			_set_global(_bone["hand." + s], local.basis.orthonormalized())
			_hand_world[s] = g
		_curl(s, lerpf(float(finger_curl[s]), 0.15 if limp else 0.22, free))


## Two bones to a target, the joint bends towards the pole. Out of reach: a straight limb.
func _two_bone(a: String, b: String, tip: String, target: Vector3, pole: Vector3) -> void:
	var from := _skel.get_bone_global_pose(_bone[a]).origin
	var l1: float = _skel.get_bone_rest(_bone[b]).origin.length()
	var l2: float = _skel.get_bone_rest(_bone[tip]).origin.length()
	var d := target - from
	var r := clampf(d.length(), absf(l1 - l2) + 0.01, l1 + l2 - 0.002)
	var n := d.normalized()
	var x := (l1 * l1 - l2 * l2 + r * r) / (2.0 * r)
	var side := (pole - n * pole.dot(n)).normalized()
	var joint := from + n * x + side * sqrt(maxf(0.0, l1 * l1 - x * x))
	_aim_bone_y(_bone[a], joint - from)
	_aim_bone_y(_bone[b], from + n * r - joint)


## A handlebar turned far takes one grip out of reach: the rider slides forward and leans after it, as far as the arm is short.
func _lean_to_grips(inv: Transform3D) -> void:
	var spine: int = _bone["spine.001"]
	var hips: int = _skel.get_bone_parent(spine)
	var left := 0.6                                       # radians, never further
	var slide := 0.08                                     # m
	for i in 8:
		var short := 0.0
		var after := Vector3.ZERO
		var high := 1.0
		for s: String in ["L", "R"]:
			if not grips.get(s) is Transform3D:
				continue
			var arm := _skel.get_bone_global_pose(_bone["upper_arm." + s]).origin
			var to := inv * (grips[s] as Transform3D).origin - arm
			var length: float = (_skel.get_bone_rest(_bone["forearm." + s]).origin.length() + _skel.get_bone_rest(_bone["hand." + s]).origin.length()) * 0.985
			var d := to.length() - length
			if d > short:
				short = d
				after = Vector3(to.x, 0.0, to.z)
				high = arm.distance_to(_skel.get_bone_global_pose(spine).origin)
		if short <= 0.001 or after.length() < 0.1:
			return
		var on := minf(short * 0.4, slide)
		slide -= on
		var at := _skel.get_bone_global_pose(hips)
		at.origin.z += on
		_skel.set_bone_global_pose(hips, at)
		var angle := minf((short - on) / high, left)
		left -= angle
		_set_global(spine, Basis(Vector3.UP.cross(after.normalized()), angle) * _skel.get_bone_global_pose(spine).basis.orthonormalized())


## A grip just out of reach: the shoulder goes after it, a few centimetres like a real one.
func _reach(shoulder: String, a: String, b: String, tip: String, target: Vector3) -> void:
	var i: int = _bone.get(shoulder, -1)
	if i < 0:
		return
	var arm := _skel.get_bone_global_pose(_bone[a]).origin
	var short := arm.distance_to(target) - (_skel.get_bone_rest(_bone[b]).origin.length() + _skel.get_bone_rest(_bone[tip]).origin.length()) * 0.985
	if short > 0.0:
		var from := _skel.get_bone_global_pose(i).origin
		_aim_bone_y(i, _skel.get_bone_global_pose(i).basis.y.normalized() * from.distance_to(arm) + (target - arm).normalized() * minf(short * 1.25, 0.11), 1.0)


func _set_global(i: int, b: Basis) -> void:
	var parent := _skel.get_bone_global_pose(_skel.get_bone_parent(i)).basis
	_skel.set_bone_pose_rotation(i, (parent.inverse() * b).orthonormalized().get_rotation_quaternion())


func _curl(s: String, amount: float) -> void:
	var prev: float = _last_curl.get(s, NAN)
	if not is_nan(prev) and absf(amount - prev) < 0.004:
		return
	_last_curl[s] = amount
	for entry: Array in _curl_bones.get(s, []):
		_skel.set_bone_pose_rotation(int(entry[0]), (entry[1] as Quaternion) * Quaternion(Vector3.RIGHT, amount * float(entry[2])))


## Footwell height changes how high the skinned knee sits above its physics node.
## Let a loose wrist rest on the posed thigh only while it is over the lap.
func _clear_thigh(s: String, wrist: Vector3) -> Vector3:
	var hip := _skel.get_bone_global_pose(_bone["thigh." + s]).origin
	var knee := _skel.get_bone_global_pose(_bone["shin." + s]).origin
	var along := (knee - hip).normalized()
	var up := Vector3.UP.slide(along).normalized()
	var offset := wrist - Geometry3D.get_closest_point_to_segment(wrist, hip, knee)
	var overlap := 1.0 - smoothstep(0.06, 0.14, offset.slide(up).length())
	var lift := clampf(0.125 - offset.dot(up), 0.0, 0.11)
	return wrist + up * lift * overlap


## A free hand: the palm rests on the thigh near the knee. The legs must be posed first.
func knee_grip(s: String) -> Transform3D:
	var w := _skel.global_transform
	var hip := w * _skel.get_bone_global_pose(_bone["thigh." + s]).origin
	var knee := w * _skel.get_bone_global_pose(_bone["shin." + s]).origin
	var f := (knee - hip).normalized()
	var up := _model_root.global_basis.y.normalized().slide(f).normalized()
	return hand_frame(knee - f * 0.13 * body_scale + up * 0.08 * body_scale, f, -up, s)


## The hand on a rim. wheel: centre, +Z towards the driver, +Y to 12 o'clock. clock: 9 = left, 3 = right.
static func rim_grip(wheel: Transform3D, radius: float, clock: float, side: String) -> Transform3D:
	var ang := deg_to_rad(90.0 - clock * 30.0)
	var out := (wheel.basis.x * cos(ang) + wheel.basis.y * sin(ang)).normalized()
	var axis := wheel.basis.z.normalized()
	# The wrist remains below a high grip. Following the column axis at the
	# top of the rim would bend the hand down over the top of the forearm.
	var up := wheel.basis.y.normalized()
	var reach := (-axis + up * (0.36 + 0.65 * out.dot(up)) - out * 0.23).normalized()
	var palm := (-out - reach * (-out).dot(reach)).normalized()           # where the palm faces
	return hand_frame(wheel.origin + out * radius, reach, palm, side)


## A grip on a point (lever, rail, knee): reach = direction of the fingers, palm = where the palm faces.
static func hand_frame(at: Vector3, reach: Vector3, palm: Vector3, side: String) -> Transform3D:
	var y := reach.normalized()
	var x := (palm - y * palm.dot(y)).normalized() * (1.0 if side == "L" else -1.0)
	return Transform3D(Basis(x, y, x.cross(y)), at - y * 0.088 - palm.normalized() * 0.030)
