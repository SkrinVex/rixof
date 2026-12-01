extends Node3D
class_name PlayerAvatar

# Stylized articulated 3D Driver/Racer character for Multiplayer Walk Mode
# Lightweight procedural PBR meshes (~1.2K tris, zero external FBX dependencies, runs at <0.03 ms CPU!)

var accent_color: Color = Color(0.96, 0.44, 0.14)
var _root_body: Node3D = null
var _torso: Node3D = null
var _head_pivot: Node3D = null
var _arm_l: Node3D = null
var _arm_r: Node3D = null
var _leg_l: Node3D = null
var _leg_r: Node3D = null

var _target_pos: Vector3 = Vector3.ZERO
var _target_yaw: float = 0.0
var _target_vel: Vector3 = Vector3.ZERO
var _grounded: bool = true
var _has_pose: bool = false
var _walk_phase: float = 0.0
var _idle_phase: float = 0.0

func _ready() -> void:
	_build_character_mesh()

func set_accent_color(col: Color) -> void:
	accent_color = col
	if _root_body != null:
		for n in _root_body.find_children("Accent*", "MeshInstance3D", true, false):
			var mi := n as MeshInstance3D
			if mi != null and mi.material_override is StandardMaterial3D:
				(mi.material_override as StandardMaterial3D).albedo_color = accent_color

func push_network_pose(pos: Vector3, yaw: float, vel: Vector3, grounded: bool) -> void:
	_target_pos = pos
	_target_yaw = yaw
	_target_vel = vel
	_grounded = grounded
	if not _has_pose:
		global_position = pos
		rotation.y = yaw
		_has_pose = true

func reset_pose() -> void:
	_has_pose = false
	_target_vel = Vector3.ZERO

func _make_mat(col: Color, rough: float = 0.62, metal: float = 0.05) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	m.roughness = rough
	m.metallic = metal
	return m

func _add_part(parent: Node3D, part_name: String, mesh: Mesh, mat: Material, pos: Vector3, rot_deg: Vector3 = Vector3.ZERO) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.name = part_name
	mi.mesh = mesh
	mi.material_override = mat
	mi.position = pos
	mi.rotation_degrees = rot_deg
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	parent.add_child(mi)
	return mi

func _build_character_mesh() -> void:
	if _root_body != null:
		return
	_root_body = Node3D.new()
	_root_body.name = "AvatarRoot"
	add_child(_root_body)

	var mat_suit := _make_mat(Color(0.14, 0.16, 0.21), 0.72, 0.06)
	var mat_pants := _make_mat(Color(0.11, 0.12, 0.16), 0.78, 0.04)
	var mat_boot := _make_mat(Color(0.08, 0.08, 0.10), 0.50, 0.12)
	var mat_glove := _make_mat(Color(0.09, 0.10, 0.13), 0.55, 0.08)
	var mat_helmet := _make_mat(Color(0.92, 0.94, 0.96), 0.18, 0.22)
	var mat_visor := _make_mat(Color(0.06, 0.09, 0.14), 0.05, 0.72)
	var mat_accent := _make_mat(accent_color, 0.42, 0.15)
	var mat_belt := _make_mat(Color(0.24, 0.26, 0.30), 0.40, 0.35)

	# Pelvis & Torso (total character height ~1.76 m)
	_torso = Node3D.new()
	_torso.name = "Torso"
	_torso.position = Vector3(0.0, 0.94, 0.0)
	_root_body.add_child(_torso)

	# Pelvis block
	var pelvis_m := BoxMesh.new()
	pelvis_m.size = Vector3(0.32, 0.18, 0.21)
	_add_part(_torso, "Pelvis", pelvis_m, mat_pants, Vector3(0.0, 0.0, 0.0))

	# Racing belt
	var belt_m := BoxMesh.new()
	belt_m.size = Vector3(0.34, 0.06, 0.23)
	_add_part(_torso, "Belt", belt_m, mat_belt, Vector3(0.0, 0.08, 0.0))

	# Upper jacket torso
	var chest_m := BoxMesh.new()
	chest_m.size = Vector3(0.39, 0.46, 0.24)
	_add_part(_torso, "Chest", chest_m, mat_suit, Vector3(0.0, 0.31, 0.0))

	# Racing jacket chest & shoulder accent stripes (uses peer color!)
	var stripe_m := BoxMesh.new()
	stripe_m.size = Vector3(0.405, 0.09, 0.252)
	_add_part(_torso, "AccentChestStripe", stripe_m, mat_accent, Vector3(0.0, 0.40, 0.0))

	var back_pack_m := BoxMesh.new()
	back_pack_m.size = Vector3(0.24, 0.30, 0.06)
	_add_part(_torso, "BackCollar", back_pack_m, mat_suit, Vector3(0.0, 0.34, 0.13))

	# Collar
	var neck_m := CylinderMesh.new()
	neck_m.top_radius = 0.075
	neck_m.bottom_radius = 0.095
	neck_m.height = 0.10
	neck_m.radial_segments = 10
	_add_part(_torso, "Neck", neck_m, mat_suit, Vector3(0.0, 0.56, 0.0))

	# Head + Racing Helmet + Glossy Visor (faces -Z in local Godot forward!)
	_head_pivot = Node3D.new()
	_head_pivot.name = "Head"
	_head_pivot.position = Vector3(0.0, 0.62, 0.0)
	_torso.add_child(_head_pivot)

	var helm_m := SphereMesh.new()
	helm_m.radius = 0.145
	helm_m.height = 0.29
	helm_m.radial_segments = 14
	helm_m.rings = 8
	_add_part(_head_pivot, "Helmet", helm_m, mat_helmet, Vector3(0.0, 0.11, 0.0))

	var hstripe_m := BoxMesh.new()
	hstripe_m.size = Vector3(0.055, 0.15, 0.26)
	_add_part(_head_pivot, "AccentHelmetStripe", hstripe_m, mat_accent, Vector3(0.0, 0.19, 0.01))

	var visor_m := BoxMesh.new()
	visor_m.size = Vector3(0.23, 0.095, 0.12)
	_add_part(_head_pivot, "Visor", visor_m, mat_visor, Vector3(0.0, 0.12, -0.095))

	var chin_m := BoxMesh.new()
	chin_m.size = Vector3(0.21, 0.08, 0.14)
	_add_part(_head_pivot, "ChinGuard", chin_m, mat_helmet, Vector3(0.0, 0.04, -0.08))

	# Articulated Arms (pivoted at shoulders)
	for side in [-1.0, 1.0]:
		var arm_p := Node3D.new()
		arm_p.name = "ArmL" if side < 0.0 else "ArmR"
		arm_p.position = Vector3(side * 0.245, 0.48, 0.0)
		_torso.add_child(arm_p)

		var sh_m := SphereMesh.new()
		sh_m.radius = 0.068
		sh_m.height = 0.136
		sh_m.radial_segments = 8
		sh_m.rings = 6
		_add_part(arm_p, "AccentShoulder", sh_m, mat_accent, Vector3.ZERO)

		var sleeve_m := CapsuleMesh.new()
		sleeve_m.radius = 0.056
		sleeve_m.height = 0.48
		sleeve_m.radial_segments = 8
		sleeve_m.rings = 4
		_add_part(arm_p, "Sleeve", sleeve_m, mat_suit, Vector3(0.0, -0.25, 0.0))

		var glove_m := SphereMesh.new()
		glove_m.radius = 0.055
		glove_m.height = 0.11
		glove_m.radial_segments = 8
		glove_m.rings = 5
		_add_part(arm_p, "Glove", glove_m, mat_glove, Vector3(0.0, -0.50, -0.01))

		if side < 0.0:
			_arm_l = arm_p
		else:
			_arm_r = arm_p

	# Articulated Legs (pivoted at hips, y = 0.86 down to boots at y = 0.0)
	for side in [-1.0, 1.0]:
		var leg_p := Node3D.new()
		leg_p.name = "LegL" if side < 0.0 else "LegR"
		leg_p.position = Vector3(side * 0.105, 0.86, 0.0)
		_root_body.add_child(leg_p)

		var leg_m := CapsuleMesh.new()
		leg_m.radius = 0.072
		leg_m.height = 0.72
		leg_m.radial_segments = 8
		leg_m.rings = 4
		_add_part(leg_p, "Leg", leg_m, mat_pants, Vector3(0.0, -0.36, 0.0))

		var boot_m := BoxMesh.new()
		boot_m.size = Vector3(0.11, 0.13, 0.24)
		_add_part(leg_p, "Boot", boot_m, mat_boot, Vector3(0.0, -0.79, -0.04))

		if side < 0.0:
			_leg_l = leg_p
		else:
			_leg_r = leg_p

func _process(delta: float) -> void:
	if not visible:
		return
	if _has_pose:
		var t_pos := clampf(delta * 14.0, 0.0, 1.0)
		global_position = global_position.lerp(_target_pos, t_pos)
		rotation.y = lerp_angle(rotation.y, _target_yaw, clampf(delta * 14.0, 0.0, 1.0))

	var horiz_spd := Vector2(_target_vel.x, _target_vel.z).length()
	_idle_phase += delta * 2.2
	if not _grounded:
		# Crisp airborne jump pose
		_leg_l.rotation.x = lerpf(_leg_l.rotation.x, 0.35, delta * 10.0)
		_leg_r.rotation.x = lerpf(_leg_r.rotation.x, -0.28, delta * 10.0)
		_arm_l.rotation.x = lerpf(_arm_l.rotation.x, -0.65, delta * 10.0)
		_arm_r.rotation.x = lerpf(_arm_r.rotation.x, -0.65, delta * 10.0)
		_torso.position.y = lerpf(_torso.position.y, 0.96, delta * 10.0)
	elif horiz_spd > 0.25:
		var freq := clampf(horiz_spd * 2.35, 4.5, 13.5)
		var amp := clampf(horiz_spd * 0.13, 0.22, 0.78)
		_walk_phase += delta * freq
		var s := sin(_walk_phase)
		_leg_l.rotation.x = s * amp
		_leg_r.rotation.x = -s * amp
		_arm_l.rotation.x = -s * amp * 0.80
		_arm_r.rotation.x = s * amp * 0.80
		_torso.position.y = 0.94 + absf(cos(_walk_phase)) * 0.038
		_torso.rotation.z = s * 0.045
	else:
		_leg_l.rotation.x = lerpf(_leg_l.rotation.x, 0.0, delta * 10.0)
		_leg_r.rotation.x = lerpf(_leg_r.rotation.x, 0.0, delta * 10.0)
		_arm_l.rotation.x = lerpf(_arm_l.rotation.x, sin(_idle_phase) * 0.04, delta * 8.0)
		_arm_r.rotation.x = lerpf(_arm_r.rotation.x, -sin(_idle_phase) * 0.04, delta * 8.0)
		_torso.position.y = 0.94 + sin(_idle_phase) * 0.010
		_torso.rotation.z = lerpf(_torso.rotation.z, 0.0, delta * 8.0)
