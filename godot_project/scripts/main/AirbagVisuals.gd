extends RefCounted
## Each vehicle owns its deployed fabric, including after the occupant leaves.
## Both the live simulation and replay provide the mount and time since firing.

const SIDES := 64
const RINGS := 32
var _meshes := {}
var _any_active := false


func update(slots: Array, states: Array) -> void:
	if states.is_empty():
		if not _any_active:
			return
		_any_active = false
		for slot: Dictionary in slots:
			if slot.has("airbag_meshes"):
				for mi: MeshInstance3D in slot.airbag_meshes.values():
					if is_instance_valid(mi):
						mi.visible = false
		return
	if _any_active:
		for slot: Dictionary in slots:
			if slot.has("airbag_meshes"):
				for mi: MeshInstance3D in slot.airbag_meshes.values():
					if is_instance_valid(mi):
						mi.visible = false
	_any_active = true
	for bag: Dictionary in states:
		var i: int = bag.actor_idx
		if i < 0 or i >= slots.size():
			continue
		var slot: Dictionary = slots[i]
		if slot.get("traffic_simplified", false):
			continue
		var parent: Node3D = slot.get("root")
		if not is_instance_valid(parent):
			continue
		if not slot.has("airbag_meshes"):
			slot.airbag_meshes = {}
		var mi: MeshInstance3D = slot.airbag_meshes.get(bag.seat)
		if not is_instance_valid(mi) or mi.get_parent() != parent:
			mi = MeshInstance3D.new()
			mi.name = "Airbag_" + str(bag.seat).validate_node_name()
			mi.set_meta("no_proxy", true)
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			if not _meshes.has(bag.driver):
				_meshes[bag.driver] = _make_mesh(bag.driver)
			mi.mesh = _meshes[bag.driver]
			mi.visibility_range_end = 42.0
			parent.add_child(mi)
			slot.airbag_meshes[bag.seat] = mi
		mi.visible = true
		var mount: Transform3D = bag.mount
		var size: Vector3 = bag.size
		var pressure: float = bag.pressure
		# The cover opens first. After the gas vents, the empty sack hangs from it.
		var opening := smoothstep(0.0, 0.045, bag.age)
		var across := lerpf(0.14, 1.0, sqrt(opening))
		var scale := Vector3(across, across, lerpf(0.035, 1.0, opening))
		mi.global_transform = Transform3D(mount.basis.scaled_local(size * scale), mount.origin)
		mi.set_blend_shape_value(0, 1.0 - pressure if bag.age > 0.13 else 0.0)


# Two sewn panels. +Z points into the cabin, the rear pole is the attachment.
func _surface(driver: bool, spent: bool) -> Array:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for j in RINGS + 1:
		var phi := PI * j / RINGS
		# Two tightly spaced rings define the binding around the edge.
		if absi(j - RINGS / 2) == 1:
			phi = PI * 0.5 + signf(j - RINGS * 0.5) * 0.022
		var r := sin(phi)
		var z := 0.5 - 0.5 * cos(phi)
		var hem := absf(phi - PI * 0.5)
		for i in SIDES:
			var a := TAU * i / SIDES
			var x := cos(a)
			var y := sin(a)
			# A wider, squarer section for the dashboard module.
			var outline := 1.0 if driver else pow(pow(absf(x), 3.4) + pow(absf(y), 3.4), -1.0 / 3.4)
			var pleat := sin(13.0 * a + 1.8 * cos(5.0 * a) + 2.6 * z) + 0.45 * sin(23.0 * a - 3.0 * z)
			var edge := r * (0.50 + 0.011 * pleat * r + 0.012 * sin(4.0 * a + z))
			if j == RINGS / 2:
				edge += 0.009
			var p := Vector3(x * outline * edge, y * outline * edge, z)
			p.z += 0.026 * pleat * r * r - 0.033 * pow(z, 12.0)
			if spent:
				# Fold the far end down over the wheel. The attachment stays put.
				var fold := sin(22.0 * p.x + 0.85 * sin(7.0 * p.y) + z) + 0.42 * sin(29.0 * p.x - 7.0 * z)
				p.x *= 0.71 + 0.028 * pleat
				p.y = p.y * 0.43 - 0.67 * z + 0.12 * p.x + 0.017 * fold
				p.z = 0.28 * z + 0.095 * r + 0.043 * fold + 0.04 * sin(z * 8.0) - 0.08 * p.y
			var shade := 1.0 - 0.31 * exp(-hem * 31.0) + 0.014 * pleat * r
			# Preserve correspondence at the two poles when SurfaceTool reindexes normals.
			st.set_uv(Vector2(float(i) / SIDES, float(j) / RINGS))
			st.set_color(Color(0.94 * shade, 0.917 * shade, 0.86 * shade))
			st.add_vertex(p)
	for j in RINGS:
		for i in SIDES:
			var k := j * SIDES + i
			var next := j * SIDES + (i + 1) % SIDES
			if j > 0:
				st.add_index(k)
				st.add_index(k + SIDES)
				st.add_index(next)
			if j < RINGS - 1:
				st.add_index(next)
				st.add_index(k + SIDES)
				st.add_index(next + SIDES)
	st.generate_normals()
	return st.commit_to_arrays()


func _make_mesh(driver: bool) -> ArrayMesh:
	var mesh := ArrayMesh.new()
	mesh.blend_shape_mode = Mesh.BLEND_SHAPE_MODE_NORMALIZED
	mesh.add_blend_shape("Vented")
	var folded := _surface(driver, true)
	folded[Mesh.ARRAY_INDEX] = null
	folded[Mesh.ARRAY_COLOR] = null
	folded[Mesh.ARRAY_TEX_UV] = null
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _surface(driver, false), [folded])
	var fabric := StandardMaterial3D.new()
	fabric.vertex_color_use_as_albedo = true
	fabric.roughness = 0.94
	fabric.cull_mode = BaseMaterial3D.CULL_DISABLED
	mesh.surface_set_material(0, fabric)
	return mesh
