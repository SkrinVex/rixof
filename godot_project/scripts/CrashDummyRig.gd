extends Node3D
class_name CrashDummyRig

# Quaternius "Mannequin" (Universal Animation Library, CC0) used as the crash-test dummy (res://assets/models/crash_dummy.glb)
# Driven via exact hierarchical Skeleton3D bone aiming from the 12-node native C++ dummy solver,
# styled as EuroNCAP Hybrid III (matte yellow armor plates + dark titanium joints + fiducial targets).

const DUMMY_GLB_PATH := "res://assets/models/crash_dummy.glb"
const MODEL_SCALE := 0.78

static var _cache_built: bool = false
static var _dummy_scene: PackedScene = null
static var _glb_bytes: PackedByteArray = PackedByteArray()
static var _mat_yellow: StandardMaterial3D = null
static var _mat_joints: StandardMaterial3D = null
static var _mat_target: StandardMaterial3D = null
static var _mesh_target_disc: CylinderMesh = null

var dummy_id: int = -1
var actor_idx: int = -1
var seat_slot: int = 0
var _head_visible: bool = true
var _shadow_state: int = -1

# Public compat handle (checked by B36c test to verify own head is hidden in Dummy Head-Cam!)
var _head_node: Node3D = null

var _model_root: Node3D = null
var _skel: Skeleton3D = null
var _body_mesh: MeshInstance3D = null
var _head_attach: BoneAttachment3D = null
var _chest_attach: BoneAttachment3D = null

# Cached bone indices
var _b_hips: int = -1
var _b_sp1: int = -1
var _b_sp2: int = -1
var _b_sp3: int = -1
var _b_neck: int = -1
var _b_head: int = -1
var _b_uarm_l: int = -1
var _b_farm_l: int = -1
var _b_hand_l: int = -1
var _b_uarm_r: int = -1
var _b_farm_r: int = -1
var _b_hand_r: int = -1
var _b_thigh_l: int = -1
var _b_shin_l: int = -1
var _b_foot_l: int = -1
var _b_thigh_r: int = -1
var _b_shin_r: int = -1
var _b_foot_r: int = -1
var _finger_bones: Array[int] = []
var _hips_rest_y: float = 0.917

static func _build_fiducial_texture() -> ImageTexture:
	const SZ := 128
	var img := Image.create(SZ, SZ, false, Image.FORMAT_RGBA8)
	var c := float(SZ) * 0.5
	var r_outer := float(SZ) * 0.46
	var r_ring := float(SZ) * 0.40
	var yel := Color(0.96, 0.78, 0.10, 1.0)
	var blk := Color(0.05, 0.05, 0.06, 1.0)
	var rim := Color(0.14, 0.14, 0.16, 1.0)
	for y in range(SZ):
		for x in range(SZ):
			var dx := float(x) + 0.5 - c
			var dy := float(y) + 0.5 - c
			var d := sqrt(dx * dx + dy * dy)
			if d > r_outer:
				img.set_pixel(x, y, Color(0.91, 0.69, 0.12, 1.0))
			elif d > r_ring:
				img.set_pixel(x, y, rim)
			else:
				var q := (dx >= 0.0) != (dy >= 0.0)
				img.set_pixel(x, y, blk if q else yel)
	return ImageTexture.create_from_image(img)

static func _ensure_shared_cache() -> void:
	if _cache_built:
		return
	_cache_built = true

	if ResourceLoader.exists(DUMMY_GLB_PATH):
		var res := ResourceLoader.load(DUMMY_GLB_PATH)
		if res is PackedScene:
			_dummy_scene = res as PackedScene
	if _dummy_scene == null and FileAccess.file_exists(DUMMY_GLB_PATH):
		_glb_bytes = FileAccess.get_file_as_bytes(DUMMY_GLB_PATH)

	_mat_yellow = StandardMaterial3D.new()
	_mat_yellow.albedo_color = Color(0.91, 0.69, 0.12, 1.0)
	_mat_yellow.roughness = 0.46
	_mat_yellow.metallic = 0.06

	_mat_joints = StandardMaterial3D.new()
	_mat_joints.albedo_color = Color(0.11, 0.12, 0.15, 1.0)
	_mat_joints.roughness = 0.36
	_mat_joints.metallic = 0.52

	_mat_target = StandardMaterial3D.new()
	_mat_target.albedo_texture = _build_fiducial_texture()
	_mat_target.roughness = 0.34
	_mat_target.metallic = 0.04

	_mesh_target_disc = CylinderMesh.new()
	_mesh_target_disc.top_radius = 0.032
	_mesh_target_disc.bottom_radius = 0.032
	_mesh_target_disc.height = 0.006
	_mesh_target_disc.radial_segments = 16

func _ready() -> void:
	_ensure_shared_cache()
	_build_rig()

func _build_rig() -> void:
	_head_node = Node3D.new()
	_head_node.name = "HeadVisibilityProxy"
	add_child(_head_node)

	_model_root = Node3D.new()
	_model_root.name = "ModelRoot"
	add_child(_model_root)

	var sc: Node3D = null
	if _dummy_scene != null:
		sc = _dummy_scene.instantiate() as Node3D
	elif not _glb_bytes.is_empty():
		var doc := GLTFDocument.new()
		var st := GLTFState.new()
		if doc.append_from_buffer(_glb_bytes, "", st) == OK:
			sc = doc.generate_scene(st) as Node3D
	if sc != null:
		_model_root.add_child(sc)
		var skels := sc.find_children("*", "Skeleton3D", true, false)
		if not skels.is_empty():
			_skel = skels[0] as Skeleton3D
		var mis := sc.find_children("*", "MeshInstance3D", true, false)
		if not mis.is_empty():
			_body_mesh = mis[0] as MeshInstance3D
			_body_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			# Style Surface 0 = Hybrid III Matte Yellow Armor, Surface 1 = Dark Titanium Joints!
			if _body_mesh.mesh != null:
				var scnt := _body_mesh.mesh.get_surface_count()
				if scnt >= 1:
					_body_mesh.set_surface_override_material(0, _mat_yellow)
				if scnt >= 2:
					_body_mesh.set_surface_override_material(1, _mat_joints)

	if _skel != null:
		_b_hips    = _skel.find_bone("DEF-hips")
		_b_sp1     = _skel.find_bone("DEF-spine.001")
		_b_sp2     = _skel.find_bone("DEF-spine.002")
		_b_sp3     = _skel.find_bone("DEF-spine.003")
		_b_neck    = _skel.find_bone("DEF-neck")
		_b_head    = _skel.find_bone("DEF-head")
		_b_uarm_l  = _skel.find_bone("DEF-upper_arm.L")
		_b_farm_l  = _skel.find_bone("DEF-forearm.L")
		_b_hand_l  = _skel.find_bone("DEF-hand.L")
		_b_uarm_r  = _skel.find_bone("DEF-upper_arm.R")
		_b_farm_r  = _skel.find_bone("DEF-forearm.R")
		_b_hand_r  = _skel.find_bone("DEF-hand.R")
		_b_thigh_l = _skel.find_bone("DEF-thigh.L")
		_b_shin_l  = _skel.find_bone("DEF-shin.L")
		_b_foot_l  = _skel.find_bone("DEF-foot.L")
		_b_thigh_r = _skel.find_bone("DEF-thigh.R")
		_b_shin_r  = _skel.find_bone("DEF-shin.R")
		_b_foot_r  = _skel.find_bone("DEF-foot.R")
		if _b_hips >= 0:
			_hips_rest_y = _skel.get_bone_global_rest(_b_hips).origin.y
		for bi in range(_skel.get_bone_count()):
			var bn := _skel.get_bone_name(bi)
			if bn.begins_with("DEF-f_") or bn.begins_with("DEF-thumb"):
				_finger_bones.append(bi)

		# Attach crisp EuroNCAP black/yellow fiducial target discs flush onto sculpted head temples & sternum!
		if _b_head >= 0:
			_head_attach = BoneAttachment3D.new()
			_head_attach.name = "HeadFiducials"
			_head_attach.bone_name = "DEF-head"
			_skel.add_child(_head_attach)
			_add_fiducial(_head_attach, "TempleL", Vector3( 0.088, 0.115, 0.015), Vector3(0.0, 0.0, 90.0), 0.95)
			_add_fiducial(_head_attach, "TempleR", Vector3(-0.088, 0.115, 0.015), Vector3(0.0, 0.0, 90.0), 0.95)
			_add_fiducial(_head_attach, "Forehead", Vector3(0.0, 0.172, 0.094), Vector3(72.0, 0.0, 0.0), 0.72)

		if _b_sp2 >= 0:
			_chest_attach = BoneAttachment3D.new()
			_chest_attach.name = "ChestFiducial"
			_chest_attach.bone_name = "DEF-spine.002"
			_skel.add_child(_chest_attach)
			_add_fiducial(_chest_attach, "SternumTarget", Vector3(0.0, 0.125, 0.126), Vector3(90.0, 0.0, 0.0), 1.35)

func _add_fiducial(parent: Node3D, fname: String, pos: Vector3, rot_deg: Vector3, sc: float) -> void:
	var mi := MeshInstance3D.new()
	mi.name = fname
	mi.mesh = _mesh_target_disc
	mi.material_override = _mat_target
	mi.position = pos
	mi.rotation_degrees = rot_deg
	mi.scale = Vector3(sc, 1.0, sc)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)

func set_head_visible(vis: bool) -> void:
	if _head_visible == vis:
		return
	_head_visible = vis
	if _head_node != null:
		_head_node.visible = vis
	if _head_attach != null:
		_head_attach.visible = vis
	if _skel != null:
		var sc := Vector3.ONE if vis else Vector3(0.001, 0.001, 0.001)
		if _b_head >= 0:
			_skel.set_bone_pose_scale(_b_head, sc)
		if _b_neck >= 0:
			_skel.set_bone_pose_scale(_b_neck, sc)

func _orient_model_basis(fwd: Vector3, up: Vector3) -> Basis:
	# Quaternius mannequin faces +Z, Left = +X, Up = +Y!
	var f := fwd.normalized() if fwd.length_squared() > 1e-5 else Vector3(0, 0, 1)
	var u := up.normalized() if up.length_squared() > 1e-5 else Vector3.UP
	var left_x := u.cross(f)
	if left_x.length_squared() < 1e-5:
		left_x = Vector3.RIGHT
	else:
		left_x = left_x.normalized()
	u = f.cross(left_x).normalized()
	return Basis(left_x, u, f)

func _aim_bone_y(bone_idx: int, target_dir_skel: Vector3, weight: float = 1.0) -> void:
	if bone_idx < 0 or target_dir_skel.length_squared() < 1e-6:
		return
	var p_idx := _skel.get_bone_parent(bone_idx)
	var parent_b := _skel.get_bone_global_pose(p_idx).basis if p_idx >= 0 else Basis.IDENTITY
	var rest_b := _skel.get_bone_rest(bone_idx).basis
	var cur_global_b := (parent_b * rest_b).orthonormalized()
	var cur_y := cur_global_b.y.normalized()
	var dst_y := target_dir_skel.normalized()
	var d := clampf(cur_y.dot(dst_y), -1.0, 1.0)
	var delta_q := Quaternion.IDENTITY
	if d < -0.9995:
		var ax := cur_global_b.x.normalized()
		delta_q = Quaternion(ax, PI)
	elif d < 0.9999:
		delta_q = Quaternion(cur_y, dst_y)
	if weight < 0.999:
		delta_q = Quaternion.IDENTITY.slerp(delta_q, weight)
	var desired_global_b := Basis(delta_q) * cur_global_b
	var local_b := (parent_b.inverse() * desired_global_b).orthonormalized()
	_skel.set_bone_pose_rotation(bone_idx, local_b.get_rotation_quaternion())

func _orient_bone_yz(bone_idx: int, target_up_skel: Vector3, target_fwd_skel: Vector3) -> void:
	if bone_idx < 0:
		return
	var u := target_up_skel.normalized() if target_up_skel.length_squared() > 1e-5 else Vector3.UP
	var f := target_fwd_skel - u * target_fwd_skel.dot(u)
	if f.length_squared() < 1e-5:
		f = Vector3(0, 0, 1)
	else:
		f = f.normalized()
	var lx := u.cross(f)
	if lx.length_squared() < 1e-5:
		lx = Vector3.RIGHT
	else:
		lx = lx.normalized()
	f = lx.cross(u).normalized()
	var desired_global_b := Basis(lx, u, f)
	var p_idx := _skel.get_bone_parent(bone_idx)
	var parent_b := _skel.get_bone_global_pose(p_idx).basis if p_idx >= 0 else Basis.IDENTITY
	var local_b := (parent_b.inverse() * desired_global_b).orthonormalized()
	_skel.set_bone_pose_rotation(bone_idx, local_b.get_rotation_quaternion())

func apply_state(state: Dictionary) -> void:
	var pts: PackedVector3Array = state.get("nodes", PackedVector3Array())
	if pts.size() < 12 or _skel == null:
		visible = false
		return
	visible = true

	var ejected: bool = bool(state.get("ejected", false))
	var ragdoll_in_cabin: bool = bool(state.get("ragdoll_in_cabin", false))
	var is_limp: bool = ejected or ragdoll_in_cabin
	var sh_mode := GeometryInstance3D.SHADOW_CASTING_SETTING_ON if ejected else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	if _shadow_state != sh_mode and _body_mesh != null:
		_shadow_state = sh_mode
		_body_mesh.cast_shadow = sh_mode

	var p_pelv := pts[0]
	var p_chest := pts[1]
	var p_neck := pts[2]
	var p_head := pts[3]
	var p_lelb := pts[4]
	var p_lhnd := pts[5]
	var p_relb := pts[6]
	var p_rhnd := pts[7]
	var p_lknee := pts[8]
	var p_lfoot := pts[9]
	var p_rknee := pts[10]
	var p_rfoot := pts[11]

	var head_fwd: Vector3 = state.get("head_fwd", Vector3(-1, 0, 0))
	var head_up: Vector3 = state.get("head_up", Vector3.UP)
	var torso_up := (p_chest - p_pelv)
	torso_up = torso_up.normalized() if torso_up.length_squared() > 1e-5 else head_up

	var knee_mid := (p_lknee + p_rknee) * 0.5
	var body_fwd := (knee_mid - p_pelv)
	body_fwd -= torso_up * body_fwd.dot(torso_up)
	if body_fwd.length_squared() < 0.01:
		body_fwd = head_fwd
	else:
		body_fwd = body_fwd.normalized()

	# Place sculpted model root so DEF-hips aligns 1:1 with physics p_pelv!
	var root_b := _orient_model_basis(body_fwd, torso_up)
	_model_root.global_basis = root_b.scaled(Vector3(MODEL_SCALE, MODEL_SCALE, MODEL_SCALE))
	_model_root.global_position = p_pelv - root_b.y * (_hips_rest_y * MODEL_SCALE)

	# Transform all 12 world points into Skeleton3D local space for clean hierarchical bone posing!
	var skel_inv := _skel.global_transform.affine_inverse()
	var s_pelv := skel_inv * p_pelv
	var s_chest := skel_inv * p_chest
	var s_neck := skel_inv * p_neck
	var s_head := skel_inv * p_head
	var s_lelb := skel_inv * p_lelb
	var s_lhnd := skel_inv * p_lhnd
	var s_relb := skel_inv * p_relb
	var s_rhnd := skel_inv * p_rhnd
	var s_lknee := skel_inv * p_lknee
	var s_lfoot := skel_inv * p_lfoot
	var s_rknee := skel_inv * p_rknee
	var s_rfoot := skel_inv * p_rfoot
	var s_hfwd := (skel_inv.basis * head_fwd).normalized()
	var s_hup := (skel_inv.basis * head_up).normalized()

	# Reset bone rotations cleanly before hierarchical solve
	_skel.reset_bone_poses()

	# 1. Spine chain (smoothly bends across 3 spine segments + neck + full 6-DOF head!)
	var spine_dir := (s_chest - s_pelv)
	_aim_bone_y(_b_sp1, spine_dir, 0.35)
	_aim_bone_y(_b_sp2, spine_dir, 0.65)
	_aim_bone_y(_b_sp3, (s_neck - s_chest), 0.75)
	_aim_bone_y(_b_neck, (s_head - s_neck), 0.85)
	_orient_bone_yz(_b_head, s_hup, s_hfwd)

	# Re-apply head scale hiding for Dummy Head-Cam (reset_bone_poses clears scale!)
	if not _head_visible:
		if _b_head >= 0: _skel.set_bone_pose_scale(_b_head, Vector3(0.001, 0.001, 0.001))
		if _b_neck >= 0: _skel.set_bone_pose_scale(_b_neck, Vector3(0.001, 0.001, 0.001))

	# 2. Left & Right Arms (parent -> child so elbows & wrists connect with 0 gap!)
	var sh_l_pos := _skel.get_bone_global_pose(_b_uarm_l).origin
	_aim_bone_y(_b_uarm_l, s_lelb - sh_l_pos, 1.0)
	var elb_l_pos := _skel.get_bone_global_pose(_b_farm_l).origin
	_aim_bone_y(_b_farm_l, s_lhnd - elb_l_pos, 1.0)
	_aim_bone_y(_b_hand_l, s_lhnd - elb_l_pos, 0.7)

	var sh_r_pos := _skel.get_bone_global_pose(_b_uarm_r).origin
	_aim_bone_y(_b_uarm_r, s_relb - sh_r_pos, 1.0)
	var elb_r_pos := _skel.get_bone_global_pose(_b_farm_r).origin
	_aim_bone_y(_b_farm_r, s_rhnd - elb_r_pos, 1.0)
	_aim_bone_y(_b_hand_r, s_rhnd - elb_r_pos, 0.7)

	# Softly curl all fingers around the steering wheel grip ONLY while seated & conscious!
	if not is_limp:
		var q_curl := Quaternion(Vector3(1.0, 0.0, 0.0), 0.62)
		for fbi in _finger_bones:
			var r_q := _skel.get_bone_rest(fbi).basis.get_rotation_quaternion()
			_skel.set_bone_pose_rotation(fbi, r_q * q_curl)

	# 3. Left & Right Legs (hips -> knee -> foot)
	var hip_l_pos := _skel.get_bone_global_pose(_b_thigh_l).origin
	_aim_bone_y(_b_thigh_l, s_lknee - hip_l_pos, 1.0)
	var kn_l_pos := _skel.get_bone_global_pose(_b_shin_l).origin
	_aim_bone_y(_b_shin_l, s_lfoot - kn_l_pos, 1.0)

	var hip_r_pos := _skel.get_bone_global_pose(_b_thigh_r).origin
	_aim_bone_y(_b_thigh_r, s_rknee - hip_r_pos, 1.0)
	var kn_r_pos := _skel.get_bone_global_pose(_b_shin_r).origin
	_aim_bone_y(_b_shin_r, s_rfoot - kn_r_pos, 1.0)
