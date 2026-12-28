extends RefCounted
class_name SuspensionVisuals
## Render only the parts that have physical mounts. The vehicle's own flexbodies
## animate solid axle leaf springs, motorcycle forks and swingarms.

static var _meshes_ready: bool = false
static var _cyl_mesh: ArrayMesh = null
static var _coil_mesh: ArrayMesh = null
static var _disc_mesh: ArrayMesh = null
static var _caliper_mesh: ArrayMesh = null

static var _mat_damper_body: StandardMaterial3D = null
static var _mat_chrome_rod: StandardMaterial3D = null
static var _mat_spring_sport: StandardMaterial3D = null
static var _mat_disc_steel: Material = null
static var _mat_caliper_sport: StandardMaterial3D = null
static var _mat_caliper_util: StandardMaterial3D = null

const _DISC_SHADER := """
shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;
varying float v_heat;
varying vec2 v_disc_xz;
void vertex() {
	v_heat = INSTANCE_CUSTOM.r;
	v_disc_xz = VERTEX.xz;
}
void fragment() {
	float r = length(v_disc_xz);
	// Outer friction ring heats hottest; inner hub hat stays cooler like a real cast-iron rotor!
	float ring = smoothstep(0.32, 0.62, r);
	float h = clamp(v_heat * mix(0.28, 1.0, ring), 0.0, 1.0);
	vec3 steel = mix(vec3(0.56, 0.59, 0.64), vec3(0.72, 0.75, 0.79), ring);
	// Temper tint as rotor gets hot
	ALBEDO = mix(steel, vec3(0.32, 0.16, 0.12), smoothstep(0.05, 0.55, h));
	METALLIC = mix(0.88, 0.35, h);
	ROUGHNESS = mix(0.28, 0.52, h);
	// Physically inspired blackbody glow: cherry red -> crimson -> orange -> bright incandescent orange-yellow
	vec3 glow = vec3(0.0);
	if (h > 0.01) {
		vec3 c1 = vec3(0.65, 0.05, 0.01);
		vec3 c2 = vec3(1.85, 0.24, 0.02);
		vec3 c3 = vec3(3.60, 1.15, 0.12);
		vec3 c4 = vec3(5.20, 2.85, 0.65);
		if (h < 0.33) glow = mix(vec3(0.0), c1, h / 0.33);
		else if (h < 0.66) glow = mix(c1, c2, (h - 0.33) / 0.33);
		else if (h < 0.88) glow = mix(c2, c3, (h - 0.66) / 0.22);
		else glow = mix(c3, c4, (h - 0.88) / 0.12);
	}
	EMISSION = glow;
}
"""


static func _make_disc_mat() -> ShaderMaterial:
	var sh := Shader.new()
	sh.code = _DISC_SHADER
	var m := ShaderMaterial.new()
	m.shader = sh
	return m


static func _ensure_shared_assets() -> void:
	if _meshes_ready:
		return
	_meshes_ready = true
	_cyl_mesh = _make_cylinder_mesh(10)
	_coil_mesh = _make_helical_coil_mesh(7.0, 0.044, 0.0072, 11, 6)
	_disc_mesh = _make_brake_disc_mesh(20)
	_caliper_mesh = _make_caliper_mesh()
	_mat_damper_body = _make_mat(Color(0.11, 0.12, 0.15), 0.72, 0.36)
	_mat_chrome_rod = _make_mat(Color(0.84, 0.87, 0.90), 0.94, 0.14)
	_mat_spring_sport = _make_mat(Color(0.37, 0.39, 0.41), 0.35, 0.34)
	_mat_disc_steel = _make_disc_mat()
	_mat_caliper_sport = _make_mat(Color(0.82, 0.12, 0.10), 0.40, 0.30)
	_mat_caliper_util = _make_mat(Color(0.28, 0.30, 0.34), 0.58, 0.44)


static func _make_mat(col: Color, met: float, rough: float) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	m.metallic = met
	m.roughness = rough
	return m


static func _make_cylinder_mesh(sides: int) -> ArrayMesh:
	var cm := CylinderMesh.new()
	cm.top_radius = 1.0
	cm.bottom_radius = 1.0
	cm.height = 1.0
	cm.radial_segments = sides
	cm.rings = 1
	var st := SurfaceTool.new()
	st.create_from(cm, 0)
	return st.commit()


static func _make_helical_coil_mesh(turns: float, coil_r: float, wire_r: float, segs_per_turn: int, tube_sides: int) -> ArrayMesh:
	# Form a round wire at ride height before normalizing the mesh to unit travel.
	const RIDE_HEIGHT := 0.25
	var total_steps := int(turns * float(segs_per_turn))
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var ring_verts: Array = []
	for s in range(total_steps + 1):
		var t := float(s) / float(total_steps)
		var ang := t * turns * TAU
		var y := -0.5 + t
		var center := Vector3(cos(ang) * coil_r, y, sin(ang) * coil_r)
		var radial := Vector3(cos(ang), 0.0, sin(ang))
		var tangent := Vector3(-sin(ang) * coil_r * turns * TAU, RIDE_HEIGHT, cos(ang) * coil_r * turns * TAU).normalized()
		var binorm := tangent.cross(radial).normalized()
		var norm_r := binorm.cross(tangent).normalized()
		var ring: PackedVector3Array = PackedVector3Array()
		for k in range(tube_sides):
			var ka := float(k) / float(tube_sides) * TAU
			var off := (norm_r * cos(ka) + binorm * sin(ka)) * wire_r
			off.y /= RIDE_HEIGHT
			ring.append(center + off)
		ring_verts.append(ring)

	for s in range(total_steps):
		var r0: PackedVector3Array = ring_verts[s]
		var r1: PackedVector3Array = ring_verts[s + 1]
		for k in range(tube_sides):
			var kn := (k + 1) % tube_sides
			var v00 := r0[k]
			var v01 := r0[kn]
			var v10 := r1[k]
			var v11 := r1[kn]
			st.add_vertex(v00); st.add_vertex(v10); st.add_vertex(v11)
			st.add_vertex(v00); st.add_vertex(v11); st.add_vertex(v01)

	st.generate_normals()
	return st.commit()


static func _make_brake_disc_mesh(sides: int) -> ArrayMesh:
	# CylinderMesh uses local Y for the axle.
	var cm := CylinderMesh.new()
	cm.top_radius = 1.0
	cm.bottom_radius = 1.0
	cm.height = 0.14
	cm.radial_segments = sides
	cm.rings = 1
	var st := SurfaceTool.new()
	st.create_from(cm, 0)
	return st.commit()


static func _make_caliper_mesh() -> ArrayMesh:
	# Caliper at the outer edge of the disc.
	var bm := BoxMesh.new()
	bm.size = Vector3(0.38, 0.72, 0.34)
	var st := SurfaceTool.new()
	st.create_from(bm, 0)
	return st.commit()


static func build_for_slot(sim_node, actor_idx: int, root_n: Node3D, entry: Dictionary) -> Dictionary:
	if sim_node == null or not sim_node.has_method("get_suspension_rig_for"):
		return {}
	var rig: Dictionary = sim_node.get_suspension_rig_for(actor_idx)
	if rig.is_empty():
		return {}
	var path := str(entry.get("path", ""))
	var is_official := path.begins_with("res://assets/vehicles/") or path.begins_with("res://assets/official/vehicles/")
	if not is_official and not bool(rig.get("explicit_brakes", false)):
		return {}
	var node_ids: PackedInt32Array = rig.get("node_ids", PackedInt32Array())
	var beam_ids: PackedInt32Array = rig.get("beam_ids", PackedInt32Array())
	if node_ids.is_empty():
		return {}

	_ensure_shared_assets()
	var susp_root := Node3D.new()
	susp_root.name = "SuspensionVisualsRoot"
	root_n.add_child(susp_root)

	var entry_id := str(entry.get("id", "")).to_lower()
	var is_sport := entry_id.find("e36") != -1 or entry_id.find("f82") != -1 or entry_id.find("s86") != -1 or entry_id.find("s13") != -1

	var shock_nodes: Array = []
	var shocks_spec: Array = rig.get("shocks", [])
	var spring_count := 0
	for sd in shocks_spec:
		var has_spring := bool(sd.get("has_spring", true))
		var sp_idx := -1
		if has_spring:
			sp_idx = spring_count
			spring_count += 1
		shock_nodes.append({
			"wi": sd.wi,
			"inner": sd.inner,
			"outer": sd.outer,
			"bi": int(sd.get("bi", -1)),
			"top": int(sd.get("top", -1)),
			"bot": int(sd.get("bot", -1)),
			"ref_len": maxf(0.14, float(sd.get("ref_len", 0.45))),
			"radius": float(sd.get("radius", 0.044)),
			"sp_idx": sp_idx,
		})

	var wheel_nodes: Array = []
	var cal_count := 0
	for wd in rig.get("wheels", []):
		var show_cal := bool(wd.get("show_caliper", true))
		var cal_idx := -1
		if show_cal:
			cal_idx = cal_count
			cal_count += 1
		wheel_nodes.append({
			"wi": int(wd.get("wi", 0)),
			"n_in": int(wd.get("n_in", -1)),
			"n_out": int(wd.get("n_out", -1)),
			"n_up": int(wd.get("n_up", -1)),
			"radius": float(wd.get("radius", 0.32)),
			"disc_radius": float(wd.get("disc_radius", 0.0)),
			"disc_offset": float(wd.get("disc_offset", 0.42)),
			"disc_thick": float(wd.get("disc_thick", 0.14)),
			"show_caliper": show_cal,
			"cal_idx": cal_idx,
			"is_front": bool(wd.get("is_front", true)),
			"is_right": bool(wd.get("is_right", false)),
		})

	var mm_upper := _make_mm(susp_root, "SuspUpper", _cyl_mesh, _mat_damper_body, shock_nodes.size())
	var mm_rod := _make_mm(susp_root, "SuspRod", _cyl_mesh, _mat_chrome_rod, shock_nodes.size())
	var mm_spring := _make_mm(susp_root, "SuspSpring", _coil_mesh, _mat_spring_sport, spring_count)
	var mm_disc := _make_mm(susp_root, "SuspDisc", _disc_mesh, _mat_disc_steel, wheel_nodes.size(), true)
	var mm_caliper := _make_mm(susp_root, "SuspCaliper", _caliper_mesh, _mat_caliper_sport if is_sport else _mat_caliper_util, cal_count)

	return {
		"root": susp_root,
		"node_ids": node_ids,
		"beam_ids": beam_ids,
		"shocks": shock_nodes,
		"wheels": wheel_nodes,
		"mm_upper": mm_upper,
		"mm_rod": mm_rod,
		"mm_spring": mm_spring,
		"mm_disc": mm_disc,
		"mm_caliper": mm_caliper,
	}


const _HIDDEN_XF := Transform3D(Basis(Vector3.ZERO, Vector3.ZERO, Vector3.ZERO), Vector3.ZERO)
const _LOCAL_AABB := AABB(Vector3(-3.2, -2.2, -3.2), Vector3(6.4, 4.4, 6.4))


static func _make_mm(parent: Node3D, node_name: String, mesh: Mesh, mat: Material, count: int, use_custom: bool = false) -> MultiMesh:
	if count <= 0:
		return null
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = use_custom
	mm.mesh = mesh
	mm.instance_count = count
	for i in range(count):
		mm.set_instance_transform(i, _HIDDEN_XF)
		if use_custom:
			mm.set_instance_custom_data(i, Color(0.0, 0.0, 0.0, 0.0))
	var mmi := MultiMeshInstance3D.new()
	mmi.name = node_name
	mmi.set_meta("no_proxy", true)
	mmi.multimesh = mm
	mmi.material_override = mat
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mmi.visibility_range_end = 42.0
	mmi.custom_aabb = _LOCAL_AABB
	mmi.ignore_occlusion_culling = true
	parent.add_child(mmi)
	return mm


static func _basis_from_y(y_axis: Vector3, ref := Vector3.RIGHT) -> Basis:
	var y := y_axis.normalized()
	if ref.cross(y).length_squared() < 0.0001:
		ref = Vector3.RIGHT if absf(y.x) < 0.92 else Vector3.FORWARD
	var x := ref.cross(y).normalized()
	var z := x.cross(y).normalized()
	return Basis(x, y, z)


static func update_for_slot(sim_node, actor_idx: int, sv: Dictionary, sample: Variant = null, cam_pos: Vector3 = Vector3.INF, actor_pos: Vector3 = Vector3.INF) -> void:
	if sv.is_empty() or sim_node == null:
		return
	var root_n: Node3D = sv.get("root", null)
	if root_n == null or not is_instance_valid(root_n):
		return
	if sample == null and cam_pos.is_finite() and actor_pos.is_finite():
		if cam_pos.distance_squared_to(actor_pos) > 44.0 * 44.0:
			if root_n.visible:
				root_n.visible = false
			return
		elif not root_n.visible:
			root_n.visible = true
	elif not root_n.visible:
		root_n.visible = true
	var node_ids: PackedInt32Array = sv["node_ids"]
	var beam_ids: PackedInt32Array = sv["beam_ids"]
	var live: Dictionary = sample if sample != null else sim_node.get_suspension_live_for(actor_idx, node_ids, beam_ids)
	if live.is_empty():
		return
	var pos: PackedVector3Array = live["pos"]
	var broken: PackedByteArray = live["broken"]
	var detached: PackedByteArray = live["detached"]
	if detached.is_empty() or pos.is_empty():
		return

	var center := Vector3.ZERO
	for p in pos:
		center += p
	center /= float(pos.size())
	root_n.global_transform = Transform3D(Basis.IDENTITY, center)

	var mm_upper: MultiMesh = sv.get("mm_upper")
	var mm_rod: MultiMesh = sv.get("mm_rod")
	var mm_spring: MultiMesh = sv.get("mm_spring")
	var mm_disc: MultiMesh = sv.get("mm_disc")
	var mm_caliper: MultiMesh = sv.get("mm_caliper")

	var shocks: Array = sv["shocks"]
	for idx in range(shocks.size()):
		var sh: Dictionary = shocks[idx]
		var bi: int = sh["bi"]
		var sp_idx: int = sh["sp_idx"]
		var p_top := pos[sh.top]
		var mount := pos[sh.bot]
		var inner := pos[sh.inner]
		var axle := pos[sh.outer] - inner
		var ref_len: float = sh.ref_len
		var length := p_top.distance_to(mount)
		# The inner end of the hub steers and rolls with the car. Leave clearance
		# behind the rim for the spring on full lock and through bump travel.
		var p_bot := inner - axle.normalized() * 0.025
		var diff := p_top - p_bot
		var cur_len := diff.length()
		var intact := (broken[bi] == 0 and detached[sh.wi] == 0 and axle.length() > 0.04
			and length > ref_len * 0.45 and length < ref_len * 1.32
			and cur_len > 0.09 and cur_len < ref_len * 1.35)
		if not intact:
			mm_upper.set_instance_transform(idx, _HIDDEN_XF)
			mm_rod.set_instance_transform(idx, _HIDDEN_XF)
			sh["xf_upper"] = _HIDDEN_XF
			sh["xf_rod"] = _HIDDEN_XF
			if sp_idx >= 0 and mm_spring != null:
				mm_spring.set_instance_transform(sp_idx, _HIDDEN_XF)
				sh["xf_spring"] = _HIDDEN_XF
			continue
		var dir := diff / cur_len
		var basis_y := _basis_from_y(dir, axle)
		var r_spring: float = sh.radius
		var body_len := minf(cur_len * 0.88, ref_len * 0.54)
		var body_r := r_spring * 0.44
		var xf_u := Transform3D(
			basis_y.scaled_local(Vector3(body_r, body_len, body_r)),
			(p_top - dir * (body_len * 0.5)) - center
		)
		mm_upper.set_instance_transform(idx, xf_u)
		sh["xf_upper"] = xf_u

		# The rod slides inside the housing as the wheel compresses.
		var rod_len := maxf(0.03, cur_len - body_len * 0.42)
		var rod_r := r_spring * 0.22
		var xf_r := Transform3D(
			basis_y.scaled_local(Vector3(rod_r, rod_len, rod_r)),
			(p_bot + dir * (rod_len * 0.5)) - center
		)
		mm_rod.set_instance_transform(idx, xf_r)
		sh["xf_rod"] = xf_r

		# Keep the coil between its two seats.
		if sp_idx >= 0 and mm_spring != null:
			var sp_len := maxf(0.06, cur_len * 0.68)
			var sp_mid := p_bot + dir * (cur_len * 0.54)
			var rad_scale := r_spring / 0.044
			var xf_s := Transform3D(
				basis_y.scaled_local(Vector3(rad_scale, sp_len, rad_scale)),
				sp_mid - center
			)
			mm_spring.set_instance_transform(sp_idx, xf_s)
			sh["xf_spring"] = xf_s

	var wheels: Array = sv["wheels"]
	var brake_temps: PackedFloat32Array = live.get("brake_temp", PackedFloat32Array())
	for idx in range(wheels.size()):
		var wn: Dictionary = wheels[idx]
		var wi: int = int(wn.wi)
		var cal_idx: int = int(wn.get("cal_idx", -1))
		var i_in: int = wn["n_in"]
		var i_out: int = wn["n_out"]
		var i_up: int = wn["n_up"]
		var p_in := pos[i_in]
		var p_out := pos[i_out]
		var axis := p_out - p_in
		var is_det := (wi < 0 or wi >= detached.size() or detached[wi] != 0)
		var intact := (not is_det) and axis.length() > 0.04
		if not intact:
			if mm_disc != null:
				mm_disc.set_instance_transform(idx, _HIDDEN_XF)
			if cal_idx >= 0 and mm_caliper != null:
				mm_caliper.set_instance_transform(cal_idx, _HIDDEN_XF)
			wn["xf_caliper"] = _HIDDEN_XF
			continue
		var ax_dir := axis.normalized()
		var off_f: float = float(wn.get("disc_offset", 0.42))
		var disc_center := p_in.lerp(p_out, off_f)
		var explicit_r: float = float(wn.get("disc_radius", 0.0))
		var disc_r := explicit_r if explicit_r > 0.02 else clampf(float(wn.radius) * 0.44, 0.12, 0.18)
		var disc_th: float = float(wn.get("disc_thick", 0.14))
		var upright := pos[i_up] - disc_center if i_up >= 0 else Vector3.ZERO
		var up_vec := upright.slide(ax_dir).normalized()
		var show_cal := cal_idx >= 0 and mm_caliper != null
		if up_vec.length_squared() < 0.5:
			up_vec = _basis_from_y(ax_dir).x
			show_cal = false
		var tangent := ax_dir.cross(up_vec)
		var db := Basis(tangent, ax_dir, up_vec)
		if mm_disc != null:
			mm_disc.set_instance_transform(idx, Transform3D(db.scaled_local(Vector3(disc_r, disc_th, disc_r)), disc_center - center))
			var b_temp := brake_temps[wi] if wi >= 0 and wi < brake_temps.size() else 22.0
			var b_heat := clampf((b_temp - 260.0) / 480.0, 0.0, 1.0)
			mm_disc.set_instance_custom_data(idx, Color(b_heat, 0.0, 0.0, 0.0))
			wn["brake_heat"] = b_heat
		if show_cal:
			var cal_dir := tangent if wn.is_right == wn.is_front else -tangent
			var cal_pos := disc_center + (cal_dir * 0.80 + up_vec * 0.15) * disc_r
			var cb := Basis(cal_dir, up_vec, cal_dir.cross(up_vec))
			var xf_c := Transform3D(cb.scaled(Vector3.ONE * disc_r * 0.72), cal_pos - center)
			mm_caliper.set_instance_transform(cal_idx, xf_c)
			wn["xf_caliper"] = xf_c
		elif cal_idx >= 0 and mm_caliper != null:
			mm_caliper.set_instance_transform(cal_idx, _HIDDEN_XF)
			wn["xf_caliper"] = _HIDDEN_XF
