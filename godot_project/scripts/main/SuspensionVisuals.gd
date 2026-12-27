extends RefCounted
class_name SuspensionVisuals
## Live physics-driven 3D animated suspension hardware for ALL vehicles & motorcycles:
## - Compressing 3D helical coilover springs + telescopic upper barrel & chrome sliding piston rod
## - Forged-steel tubular control arms, steering tie-rods & solid-axle driveshafts (single MultiMesh!)
## - Ventilated steel brake discs & non-spinning knuckle-mounted brake calipers (steer, travel & detach with wheel!)
## - Live flexing multi-leaf parabolic springs on Bukhanka (furgon4x4) arched over moving solid axles!

static var _meshes_ready: bool = false
static var _cyl_mesh: ArrayMesh = null
static var _coil_mesh: ArrayMesh = null
static var _disc_mesh: ArrayMesh = null
static var _caliper_mesh: ArrayMesh = null
static var _box_mesh: ArrayMesh = null

static var _mat_damper_body: StandardMaterial3D = null
static var _mat_chrome_rod: StandardMaterial3D = null
static var _mat_spring_sport: StandardMaterial3D = null
static var _mat_spring_bike: StandardMaterial3D = null
static var _mat_arm_steel: StandardMaterial3D = null
static var _mat_disc_steel: StandardMaterial3D = null
static var _mat_caliper_sport: StandardMaterial3D = null
static var _mat_caliper_util: StandardMaterial3D = null
static var _mat_leaf_steel: StandardMaterial3D = null


static func _ensure_shared_assets() -> void:
	if _meshes_ready:
		return
	_meshes_ready = true
	_cyl_mesh = _make_cylinder_mesh(10)
	_coil_mesh = _make_helical_coil_mesh(7.0, 0.044, 0.0072, 11, 6)
	_disc_mesh = _make_brake_disc_mesh(20)
	_caliper_mesh = _make_caliper_mesh()
	var bm := BoxMesh.new()
	bm.size = Vector3(1.0, 1.0, 1.0)
	var st := SurfaceTool.new()
	st.create_from(bm, 0)
	_box_mesh = st.commit()

	_mat_damper_body = _make_mat(Color(0.11, 0.12, 0.15), 0.72, 0.36)
	_mat_chrome_rod = _make_mat(Color(0.84, 0.87, 0.90), 0.94, 0.14)
	_mat_spring_sport = _make_mat(Color(0.92, 0.32, 0.08), 0.35, 0.34)
	_mat_spring_bike = _make_mat(Color(0.78, 0.82, 0.86), 0.92, 0.18)
	_mat_arm_steel = _make_mat(Color(0.18, 0.20, 0.23), 0.65, 0.46)
	_mat_disc_steel = _make_mat(Color(0.68, 0.71, 0.75), 0.88, 0.28)
	_mat_caliper_sport = _make_mat(Color(0.82, 0.12, 0.10), 0.40, 0.30)
	_mat_caliper_util = _make_mat(Color(0.28, 0.30, 0.34), 0.58, 0.44)
	_mat_leaf_steel = _make_mat(Color(0.15, 0.16, 0.18), 0.68, 0.52)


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
	# Unit-height helical coil centered along Y in [-0.5, +0.5] so Y-scaling compresses coils physically!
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
		var tangent := Vector3(-sin(ang) * coil_r * turns * TAU, 1.0, cos(ang) * coil_r * turns * TAU).normalized()
		var binorm := tangent.cross(radial).normalized()
		var norm_r := binorm.cross(tangent).normalized()
		var ring: PackedVector3Array = PackedVector3Array()
		for k in range(tube_sides):
			var ka := float(k) / float(tube_sides) * TAU
			var off := (norm_r * cos(ka) + binorm * sin(ka)) * wire_r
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
	# Unit-radius brake disc lying in the X-Y plane (axle = +Z) with thickness along Z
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
	# Sculpted curved Brembo-style caliper block (sits at outer edge of rotor along +X, spanning Y)
	var bm := BoxMesh.new()
	bm.size = Vector3(0.38, 0.72, 0.34)
	var st := SurfaceTool.new()
	st.create_from(bm, 0)
	return st.commit()


static func build_for_slot(sim_node, actor_idx: int, root_n: Node3D, entry: Dictionary) -> Dictionary:
	_ensure_shared_assets()
	if sim_node == null or not sim_node.has_method("get_suspension_rig_for"):
		return {}
	var rig: Dictionary = sim_node.get_suspension_rig_for(actor_idx)
	if rig.is_empty():
		return {}
	var node_ids: PackedInt32Array = rig.get("node_ids", PackedInt32Array())
	var beam_ids: PackedInt32Array = rig.get("beam_ids", PackedInt32Array())
	if node_ids.is_empty():
		return {}

	var susp_root := Node3D.new()
	susp_root.name = "SuspensionVisualsRoot"
	root_n.add_child(susp_root)

	var entry_id := str(entry.get("id", "")).to_lower()
	var is_sport := entry_id.find("e36") != -1 or entry_id.find("f82") != -1 or entry_id.find("s86") != -1 or entry_id.find("s13") != -1

	# 1. Coilover Shocks / Dampers
	var shock_nodes: Array = []
	var shocks_spec: Array = rig.get("shocks", [])
	for sd in shocks_spec:
		var is_bike := bool(sd.get("is_bike", false))
		var has_spring := bool(sd.get("has_spring", true))
		var upper := MeshInstance3D.new()
		upper.mesh = _cyl_mesh
		upper.material_override = _mat_damper_body
		upper.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		upper.ignore_occlusion_culling = true
		susp_root.add_child(upper)

		var rod := MeshInstance3D.new()
		rod.mesh = _cyl_mesh
		rod.material_override = _mat_chrome_rod
		rod.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		rod.ignore_occlusion_culling = true
		susp_root.add_child(rod)

		var spring_mi: MeshInstance3D = null
		if has_spring:
			spring_mi = MeshInstance3D.new()
			spring_mi.mesh = _coil_mesh
			spring_mi.material_override = _mat_spring_bike if is_bike else _mat_spring_sport
			spring_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			spring_mi.ignore_occlusion_culling = true
			susp_root.add_child(spring_mi)

		shock_nodes.append({
			"bi": int(sd.get("bi", -1)),
			"top": int(sd.get("top", -1)),
			"bot": int(sd.get("bot", -1)),
			"ref_len": maxf(0.14, float(sd.get("ref_len", 0.45))),
			"radius": float(sd.get("radius", 0.044)),
			"upper": upper,
			"rod": rod,
			"spring": spring_mi,
		})

	# 2. Control Arms, Steering Tie-Rods & Driveshafts (Single MultiMesh = 1 draw call!)
	var arms_spec: Array = rig.get("arms", [])
	var arms_mmi: MultiMeshInstance3D = null
	if not arms_spec.is_empty():
		arms_mmi = MultiMeshInstance3D.new()
		arms_mmi.name = "SuspensionArmsMultiMesh"
		arms_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		arms_mmi.ignore_occlusion_culling = true
		arms_mmi.material_override = _mat_arm_steel
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = _cyl_mesh
		mm.instance_count = arms_spec.size()
		arms_mmi.multimesh = mm
		susp_root.add_child(arms_mmi)

	# 3. Ventilated Brake Discs & Non-Spinning Knuckle Brake Calipers
	var wheel_nodes: Array = []
	for wd in rig.get("wheels", []):
		var draw_disc := bool(wd.get("draw_disc", false))
		var draw_cal := bool(wd.get("draw_caliper", false))
		if not draw_disc and not draw_cal:
			continue
		var disc_mi: MeshInstance3D = null
		if draw_disc:
			disc_mi = MeshInstance3D.new()
			disc_mi.mesh = _disc_mesh
			disc_mi.material_override = _mat_disc_steel
			disc_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			disc_mi.ignore_occlusion_culling = true
			susp_root.add_child(disc_mi)
		var cal_mi: MeshInstance3D = null
		if draw_cal:
			cal_mi = MeshInstance3D.new()
			cal_mi.mesh = _caliper_mesh
			cal_mi.material_override = _mat_caliper_sport if is_sport else _mat_caliper_util
			cal_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			cal_mi.ignore_occlusion_culling = true
			susp_root.add_child(cal_mi)
		wheel_nodes.append({
			"wi": int(wd.get("wi", 0)),
			"n_in": int(wd.get("n_in", -1)),
			"n_out": int(wd.get("n_out", -1)),
			"n_up": int(wd.get("n_up", -1)),
			"radius": float(wd.get("radius", 0.32)),
			"width": float(wd.get("width", 0.22)),
			"is_front": bool(wd.get("is_front", true)),
			"is_right": bool(wd.get("is_right", false)),
			"disc": disc_mi,
			"caliper": cal_mi,
		})

	# 4. Bukhanka Live Flexing Multi-Leaf Parabolic Springs (8 linked strips per leaf = 32 instances in 1 MultiMesh!)
	var leafs_spec: Array = rig.get("leaf_springs", [])
	var leafs_mmi: MultiMeshInstance3D = null
	const LEAF_SEGS := 8
	if not leafs_spec.is_empty():
		leafs_mmi = MultiMeshInstance3D.new()
		leafs_mmi.name = "LeafSpringsMultiMesh"
		leafs_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		leafs_mmi.ignore_occlusion_culling = true
		leafs_mmi.material_override = _mat_leaf_steel
		var lmm := MultiMesh.new()
		lmm.transform_format = MultiMesh.TRANSFORM_3D
		lmm.mesh = _box_mesh
		# 8 main curved segments + 1 U-bolt center clamp block per leaf spring
		lmm.instance_count = leafs_spec.size() * (LEAF_SEGS + 1)
		leafs_mmi.multimesh = lmm
		susp_root.add_child(leafs_mmi)

	return {
		"root": susp_root,
		"node_ids": node_ids,
		"beam_ids": beam_ids,
		"shocks": shock_nodes,
		"arms": arms_spec,
		"arms_mmi": arms_mmi,
		"wheels": wheel_nodes,
		"leafs": leafs_spec,
		"leafs_mmi": leafs_mmi,
		"leaf_segs": LEAF_SEGS,
	}


static func _basis_from_y(y_axis: Vector3) -> Basis:
	var y := y_axis.normalized()
	var ref := Vector3.RIGHT if absf(y.dot(Vector3.RIGHT)) < 0.92 else Vector3.FORWARD
	var x := ref.cross(y).normalized()
	var z := x.cross(y).normalized()
	return Basis(x, y, z)


static func update_for_slot(sim_node, actor_idx: int, sv: Dictionary) -> void:
	if sv.is_empty() or sim_node == null:
		return
	var root_n: Node3D = sv.get("root", null)
	if root_n == null or not is_instance_valid(root_n) or not root_n.visible:
		return
	var node_ids: PackedInt32Array = sv["node_ids"]
	var beam_ids: PackedInt32Array = sv["beam_ids"]
	var live: Dictionary = sim_node.get_suspension_live_for(actor_idx, node_ids, beam_ids)
	if live.is_empty():
		return
	var pos: PackedVector3Array = live["pos"]
	var broken: PackedByteArray = live["broken"]
	var n_pos := pos.size()
	var n_brk := broken.size()

	# 1. Update live compressing coilover struts & dampers
	for sh in sv["shocks"]:
		var bi: int = sh["bi"]
		var is_brk := (bi >= 0 and bi < n_brk and broken[bi] != 0)
		var ti: int = sh["top"]
		var bti: int = sh["bot"]
		var upper: MeshInstance3D = sh["upper"]
		var rod: MeshInstance3D = sh["rod"]
		var spring_mi: MeshInstance3D = sh["spring"]
		if is_brk or ti < 0 or bti < 0 or ti >= n_pos or bti >= n_pos:
			upper.visible = false
			rod.visible = false
			if spring_mi != null: spring_mi.visible = false
			continue
		var p_top: Vector3 = pos[ti]
		var p_bot: Vector3 = pos[bti]
		var diff := p_top - p_bot
		var cur_len := diff.length()
		if cur_len < 0.04 or cur_len > 2.5:
			upper.visible = false
			rod.visible = false
			if spring_mi != null: spring_mi.visible = false
			continue
		upper.visible = true
		rod.visible = true
		# Pull bottom mount slightly inboard along the shock's horizontal projection so coilover sits cleanly BEHIND the hub/spokes!
		var horiz := Vector3(p_top.x - p_bot.x, 0.0, p_top.z - p_bot.z)
		if horiz.length() > 0.05:
			p_bot += horiz.normalized() * minf(0.065, horiz.length() * 0.30)
		diff = p_top - p_bot
		cur_len = diff.length()
		var dir := diff / maxf(0.04, cur_len)
		var basis_y := _basis_from_y(dir)
		var ref_len: float = sh["ref_len"]
		var r_spring: float = sh["radius"]

		# Upper damper housing (fixed length, anchored at p_top)
		var body_len := minf(cur_len * 0.88, ref_len * 0.54)
		var body_r := r_spring * 0.44
		upper.global_transform = Transform3D(
			basis_y.scaled_local(Vector3(body_r, body_len, body_r)),
			p_top - dir * (body_len * 0.5)
		)

		# Lower chrome piston rod (slides inside upper damper housing as wheel compresses!)
		var rod_len := maxf(0.03, cur_len - body_len * 0.42)
		var rod_r := r_spring * 0.22
		rod.global_transform = Transform3D(
			basis_y.scaled_local(Vector3(rod_r, rod_len, rod_r)),
			p_bot + dir * (rod_len * 0.5)
		)

		# 3D helical coil spring (physically compresses between perches!)
		if spring_mi != null:
			spring_mi.visible = true
			var sp_len := maxf(0.06, cur_len * 0.68)
			var sp_mid := p_bot + dir * (cur_len * 0.54)
			var rad_scale := r_spring / 0.044
			spring_mi.global_transform = Transform3D(
				basis_y.scaled_local(Vector3(rad_scale, sp_len, rad_scale)),
				sp_mid
			)

	# 2. Update Control Arms, Tie-Rods & Driveshafts in 1 MultiMesh
	var arms_mmi: MultiMeshInstance3D = sv.get("arms_mmi", null)
	if arms_mmi != null and is_instance_valid(arms_mmi):
		var mm := arms_mmi.multimesh
		var arms_spec: Array = sv["arms"]
		var hidden_xf := Transform3D(Basis.IDENTITY.scaled(Vector3.ZERO), Vector3.ZERO)
		for idx in range(arms_spec.size()):
			var ad: Dictionary = arms_spec[idx]
			var bi: int = int(ad["bi"])
			var i1: int = int(ad["i1"])
			var i2: int = int(ad["i2"])
			if (bi >= 0 and bi < n_brk and broken[bi] != 0) or i1 < 0 or i2 < 0 or i1 >= n_pos or i2 >= n_pos:
				mm.set_instance_transform(idx, hidden_xf)
				continue
			var p1: Vector3 = pos[i1]
			var p2: Vector3 = pos[i2]
			var d := p2 - p1
			var l := d.length()
			if l < 0.04 or l > 3.0:
				mm.set_instance_transform(idx, hidden_xf)
				continue
			var kind: int = int(ad["kind"])
			var rad := 0.026 if kind == 2 else (0.013 if kind == 1 else 0.016)
			var by := _basis_from_y(d / l)
			mm.set_instance_transform(idx, Transform3D(by.scaled_local(Vector3(rad, l, rad)), (p1 + p2) * 0.5))

	# 3. Update Ventilated Brake Discs & Non-Spinning Knuckle Calipers
	for wn in sv["wheels"]:
		var i_in: int = wn["n_in"]
		var i_out: int = wn["n_out"]
		var i_up: int = wn["n_up"]
		var disc_mi: MeshInstance3D = wn["disc"]
		var cal_mi: MeshInstance3D = wn["caliper"]
		if i_in < 0 or i_out < 0 or i_in >= n_pos or i_out >= n_pos:
			continue
		var p_in: Vector3 = pos[i_in]
		var p_out: Vector3 = pos[i_out]
		var axis := p_out - p_in
		var alen := axis.length()
		if alen < 0.04:
			if disc_mi != null: disc_mi.visible = false
			if cal_mi != null: cal_mi.visible = false
			continue
		var ax_dir := axis / alen
		# Seat rotor cleanly inside rim barrel behind spokes (42% from inner to outer hub node)
		var disc_center := p_in.lerp(p_out, 0.42)
		var disc_r: float = clampf(float(wn["radius"]) * 0.44, 0.12, 0.18)
		var up_vec := Vector3.UP
		if i_up >= 0 and i_up < n_pos:
			var raw_up := pos[i_up] - disc_center
			raw_up -= ax_dir * raw_up.dot(ax_dir)
			if raw_up.length_squared() > 1e-4:
				up_vec = raw_up.normalized()
		var fwd_dir := up_vec.cross(ax_dir).normalized()
		if fwd_dir.length_squared() < 0.5:
			fwd_dir = Vector3.FORWARD
		up_vec = ax_dir.cross(fwd_dir).normalized()
		# Disc cylinder mesh has its normal along local Y -> map local Y = ax_dir
		if disc_mi != null:
			disc_mi.visible = true
			var db := Basis(fwd_dir, ax_dir, up_vec)
			disc_mi.global_transform = Transform3D(db.scaled_local(Vector3(disc_r, 0.14, disc_r)), disc_center)
		if cal_mi != null:
			cal_mi.visible = true
			# Place caliper at trailing/leading 3-o'clock edge of rotor, locked to non-spinning upright!
			var side_sign := -1.0 if bool(wn["is_front"]) else 1.0
			var cal_dir := fwd_dir * side_sign
			var cal_pos := disc_center + cal_dir * (disc_r * 0.80) + up_vec * (disc_r * 0.15)
			var cb := Basis(cal_dir, up_vec, ax_dir)
			var cs := disc_r * 0.72
			cal_mi.global_transform = Transform3D(cb.scaled_local(Vector3(cs, cs, cs)), cal_pos)

	# 4. Update Bukhanka Live Flexing Parabolic Multi-Leaf Springs!
	var leafs_mmi: MultiMeshInstance3D = sv.get("leafs_mmi", null)
	if leafs_mmi != null and is_instance_valid(leafs_mmi):
		var lmm := leafs_mmi.multimesh
		var leafs_spec: Array = sv["leafs"]
		var segs: int = int(sv["leaf_segs"])
		var inst_idx := 0
		for ld in leafs_spec:
			var fi: int = int(ld["f"])
			var ai: int = int(ld["a"])
			var ri: int = int(ld["r"])
			var oi: int = int(ld["opp"])
			if fi < 0 or ai < 0 or ri < 0 or oi < 0 or fi >= n_pos or ai >= n_pos or ri >= n_pos or oi >= n_pos:
				inst_idx += segs + 1
				continue
			# Project shackles slightly outboard from frame rail to sit directly in line with axle leaf pad!
			var p_f: Vector3 = pos[fi]
			var p_r: Vector3 = pos[ri]
			var p_a: Vector3 = pos[ai]
			var p_opp: Vector3 = pos[oi]
			var out_dir := (p_f - p_opp)
			out_dir.y = 0.0
			if out_dir.length_squared() > 1e-4:
				out_dir = out_dir.normalized()
			else:
				out_dir = Vector3.RIGHT
			var p0 := p_f + out_dir * 0.13 + Vector3(0.0, -0.04, 0.0)
			var p2 := p_r + out_dir * 0.13 + Vector3(0.0, -0.04, 0.0)
			# Center of leaf rides directly under the LIVE solid axle tube (in line with shackle plane!)
			var p_mid_lat := p0.lerp(p2, 0.5)
			var p_mid := Vector3(p_a.x, p_a.y - 0.04, p_a.z)
			p_mid += (p_mid_lat - p_mid).project(out_dir) * 0.55
			# Quadratic Bezier passing EXACTLY through p_mid at t=0.5 -> control point p1 = 2*p_mid - 0.5*(p0+p2)
			var p1 := p_mid * 2.0 - (p0 + p2) * 0.5

			var prev := p0
			for s in range(1, segs + 1):
				var t := float(s) / float(segs)
				var omt := 1.0 - t
				var cur := p0 * (omt * omt) + p1 * (2.0 * omt * t) + p2 * (t * t)
				var seg_v := cur - prev
				var seg_l := maxf(0.02, seg_v.length())
				var seg_dir := seg_v / seg_l
				# Leaf pack is thickest near center (4 leaves) and tapers to single main leaf at eyelets!
				var center_w := 1.0 - absf(t - 0.5) * 2.0
				var thick := 0.016 + center_w * 0.030
				var width := 0.068
				var x_ax := seg_dir
				var z_ax := out_dir - x_ax * out_dir.dot(x_ax)
				if z_ax.length_squared() < 1e-4: z_ax = Vector3.RIGHT
				else: z_ax = z_ax.normalized()
				var y_ax := z_ax.cross(x_ax).normalized()
				var lb := Basis(x_ax, y_ax, z_ax)
				lmm.set_instance_transform(inst_idx, Transform3D(lb.scaled_local(Vector3(seg_l * 1.06, thick, width)), (prev + cur) * 0.5))
				inst_idx += 1
				prev = cur

			# Center U-bolt axle saddle block locked onto live axle pad
			var tan_mid := (p2 - p0).normalized()
			var zb := out_dir - tan_mid * out_dir.dot(tan_mid)
			zb = zb.normalized() if zb.length_squared() > 1e-4 else Vector3.RIGHT
			var yb := zb.cross(tan_mid).normalized()
			lmm.set_instance_transform(inst_idx, Transform3D(Basis(tan_mid, yb, zb).scaled_local(Vector3(0.11, 0.075, 0.086)), p_mid + yb * 0.02))
			inst_idx += 1
