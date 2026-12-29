extends RefCounted
## Simplified stand-ins for kinematic traffic cars. Every visible part of a car is merged per
## material into one mesh with automatic LODs, so a far car costs a few draw calls and a fraction
## of its triangles. The merged geometry is built once per vehicle config on a worker thread and
## shared; each car shows it with its own materials (paint, lamps). A car that is hit, or comes
## close and into view, gets its full model back.

const MIN_PARTS := 2

var _cache := {}   # key -> {"state": 0 building / 1 ready / -1 failed, "task", "groups", "importer", "mesh", "src"}


## The car's parts in a fixed order, so two cars of one config map surfaces the same way.
## When exclude_rims is true (Simplified Traffic mode), wheel rims stay separate so they can spin cheaply on the highway!
static func _parts(slot: Dictionary, exclude_rims: bool = false) -> Array:
	var out: Array = []
	var root: Node3D = slot.get("root", null)
	if not is_instance_valid(root):
		return out
	var skip := [slot.get("beam_mesh_inst", null)]
	for n in root.find_children("*", "MeshInstance3D", true, false):
		var mi := n as MeshInstance3D
		if mi.name == "TrafficProxy" or mi.has_meta("no_proxy") or bool(mi.get_meta("part_hidden", false)) or bool(mi.get_meta("configurator_hidden", false)) or skip.has(mi) or mi.mesh == null or not mi.is_visible_in_tree():
			continue
		if exclude_rims and mi.name.begins_with("Rim_"):
			continue
		if mi.mesh.get_surface_count() == 0:
			continue
		out.append(mi)
	return out


static func _material(mi: MeshInstance3D, si: int) -> Material:
	return mi.get_active_material(si)


func is_ready(key: String) -> bool:
	return _cache.has(key) and int(_cache[key]["state"]) == 1


func has_failed(key: String) -> bool:
	return _cache.has(key) and int(_cache[key]["state"]) == -1


## Starts building the merged mesh from this car's current pose. car_inv maps world to the car frame.
func request(key: String, slot: Dictionary, car_inv: Transform3D, exclude_rims: bool = false) -> void:
	if _cache.has(key):
		return
	var parts := _parts(slot, exclude_rims)
	if parts.size() < MIN_PARTS:
		return
	# Snapshot on the main thread (mesh data reads go through the RenderingServer).
	var src: Array = []   # [part index, surface index, format, arrays, xf]
	var root_inv := (slot["root"] as Node3D).global_transform.affine_inverse()
	var sig: Array = []
	for pi in parts.size():
		var mi: MeshInstance3D = parts[pi]
		sig.append(mi.mesh.get_surface_count())
		var xf: Transform3D = car_inv * (root_inv * mi.global_transform)
		var mesh := mi.mesh as ArrayMesh
		if mesh == null and mi.mesh is PrimitiveMesh:   # simple boxes: only an ArrayMesh tells its format
			mesh = ArrayMesh.new()
			mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, (mi.mesh as PrimitiveMesh).get_mesh_arrays())
		if mesh == null:
			continue
		for si in mesh.get_surface_count():
			if mesh.surface_get_primitive_type(si) != Mesh.PRIMITIVE_TRIANGLES:
				continue
			if _material(mi, si) == null:
				continue
			var arr: Array = mesh.surface_get_arrays(si)
			if arr.is_empty() or arr[Mesh.ARRAY_VERTEX] == null or (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).is_empty():
				continue
			src.append([pi, si, mesh.surface_get_format(si), arr, xf])
	if src.is_empty():
		_cache[key] = {"state": -1}
		return
	var e := {"state": 0, "groups": [], "importer": null, "src": src, "sig": sig}
	_cache[key] = e
	e["task"] = WorkerThreadPool.add_task(_build.bind(e, parts_materials(parts, src)))


## Material identity per snapshot surface, resolved on the main thread.
static func parts_materials(parts: Array, src: Array) -> Array:
	var out: Array = []
	for s in src:
		out.append(_material(parts[int(s[0])], int(s[1])).get_instance_id())
	return out


const _KEEP := [Mesh.ARRAY_VERTEX, Mesh.ARRAY_NORMAL, Mesh.ARRAY_TANGENT, Mesh.ARRAY_COLOR,
	Mesh.ARRAY_TEX_UV, Mesh.ARRAY_TEX_UV2, Mesh.ARRAY_CUSTOM0, Mesh.ARRAY_CUSTOM1,
	Mesh.ARRAY_CUSTOM2, Mesh.ARRAY_CUSTOM3]

## Worker thread: transform, merge per material + format, generate LODs.
func _build(e: Dictionary, mat_ids: Array) -> void:
	var src: Array = e["src"]
	var by_key := {}
	var groups: Array = []   # {"first": [part, surface], "format", "arrays"}
	for k in src.size():
		var s: Array = src[k]
		var fmt := int(s[2]) & ~Mesh.ARRAY_FLAG_USE_DYNAMIC_UPDATE
		var gk := "%d:%d" % [mat_ids[k], fmt]
		if not by_key.has(gk):
			by_key[gk] = groups.size()
			groups.append({"first": [s[0], s[1]], "format": fmt, "parts": []})
		groups[by_key[gk]]["parts"].append(k)
	var imp := ImporterMesh.new()
	for g in groups:
		var merged := _merge(src, g["parts"])
		if merged.is_empty():
			continue
		# Keep only the custom-channel formats (damage / scrape data the paint shader reads).
		var flags := int(g["format"]) & (0xFFF << Mesh.ARRAY_FORMAT_CUSTOM_BASE)
		imp.add_surface(Mesh.PRIMITIVE_TRIANGLES, merged, [], {}, null, "", flags)
		e["groups"].append(g["first"])
	if imp.get_surface_count() == 0:
		e["state"] = -1
		return
	imp.generate_lods(60.0, 25.0, [])
	e["importer"] = imp
	e["src"] = []


static func _merge(src: Array, idxs: Array) -> Array:
	var out: Array = []
	out.resize(Mesh.ARRAY_MAX)
	var present := []
	var first: Array = src[int(idxs[0])][3]
	for a in _KEEP:
		if first[a] != null:
			present.append(a)
	# Only keep attributes every merged surface has.
	for k in idxs:
		var arr: Array = src[int(k)][3]
		for a in present.duplicate():
			if arr[a] == null:
				present.erase(a)
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var tans := PackedFloat32Array()
	var indices := PackedInt32Array()
	var extra := {}
	for a in present:
		if a != Mesh.ARRAY_VERTEX and a != Mesh.ARRAY_NORMAL and a != Mesh.ARRAY_TANGENT:
			extra[a] = []
	for k in idxs:
		var s: Array = src[int(k)]
		var arr: Array = s[3]
		var xf: Transform3D = s[4]
		var nb := Transform3D(xf.basis.inverse().transposed(), Vector3.ZERO)
		var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var base := verts.size()
		verts.append_array(xf * v)
		if present.has(Mesh.ARRAY_NORMAL):
			norms.append_array(nb * (arr[Mesh.ARRAY_NORMAL] as PackedVector3Array))
		if present.has(Mesh.ARRAY_TANGENT):
			var t: PackedFloat32Array = arr[Mesh.ARRAY_TANGENT]
			var tn := t.duplicate()
			for i in range(0, t.size() - 3, 4):
				var tv := (nb * Vector3(t[i], t[i + 1], t[i + 2])).normalized()
				tn[i] = tv.x
				tn[i + 1] = tv.y
				tn[i + 2] = tv.z
			tans.append_array(tn)
		for a in extra:
			extra[a].append(arr[a])
		var ind = arr[Mesh.ARRAY_INDEX]
		if ind == null:
			var nv := v.size()
			var seq := PackedInt32Array()
			seq.resize(nv)
			for i in nv:
				seq[i] = base + i
			indices.append_array(seq)
		else:
			var src_i: PackedInt32Array = ind
			if base == 0:
				indices.append_array(src_i)
			else:
				var off := src_i.duplicate()
				for i in off.size():
					off[i] += base
				indices.append_array(off)
	if verts.is_empty() or indices.size() < 3:
		return []
	out[Mesh.ARRAY_VERTEX] = verts
	if present.has(Mesh.ARRAY_NORMAL):
		out[Mesh.ARRAY_NORMAL] = norms
	if present.has(Mesh.ARRAY_TANGENT):
		out[Mesh.ARRAY_TANGENT] = tans
	for a in extra:
		var pieces: Array = extra[a]
		var joined = pieces[0].duplicate()
		for i in range(1, pieces.size()):
			joined.append_array(pieces[i])
		out[a] = joined
	out[Mesh.ARRAY_INDEX] = indices
	return out


## Main thread, once per frame: finish at most one completed proxy build per frame to avoid GPU upload hitches.
func poll() -> void:
	for key in _cache:
		var e: Dictionary = _cache[key]
		if int(e["state"]) != 0 or not e.has("task"):
			continue
		if not WorkerThreadPool.is_task_completed(int(e["task"])):
			continue
		WorkerThreadPool.wait_for_task_completion(int(e["task"]))
		e.erase("task")
		if int(e["state"]) == -1 or e["importer"] == null:
			e["state"] = -1
			continue
		e["mesh"] = (e["importer"] as ImporterMesh).get_mesh()
		e["importer"] = null
		e["state"] = 1
		break


## Shows the merged model on this car (car_local: car frame in slot-root space). False if not ready.
func attach(key: String, slot: Dictionary, car_local: Transform3D, cast_shadow: bool, exclude_rims: bool = false) -> bool:
	if not is_ready(key):
		return false
	var e: Dictionary = _cache[key]
	var parts := _parts(slot, exclude_rims) if not slot.has("proxy_parts") else (slot["proxy_parts"] as Array)
	var sig: Array = e["sig"]
	if parts.size() != sig.size():
		return false
	for i in parts.size():
		if not is_instance_valid(parts[i]) or (parts[i] as MeshInstance3D).mesh.get_surface_count() != int(sig[i]):
			return false
	var mesh: ArrayMesh = e["mesh"]
	var groups: Array = e["groups"]
	var mats: Array = []
	for g in groups:
		var pi := int(g[0])
		var si := int(g[1])
		if pi >= parts.size() or not is_instance_valid(parts[pi]) or si >= (parts[pi] as MeshInstance3D).mesh.get_surface_count():
			return false
		mats.append(_material(parts[pi], si))
	var root: Node3D = slot["root"]
	var px: MeshInstance3D = slot.get("proxy", null)
	if not is_instance_valid(px):
		px = MeshInstance3D.new()
		px.name = "TrafficProxy"
		root.add_child(px)
		slot["proxy"] = px
	if px.mesh != mesh:
		px.mesh = mesh
	for i in mats.size():
		px.set_surface_override_material(i, mats[i])
	px.transform = car_local
	px.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if cast_shadow else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	px.visible = true
	if not slot.has("proxy_parts"):
		slot["proxy_parts"] = parts
		var vis: Array = []
		for p in parts:
			vis.append((p as MeshInstance3D).visible)
			(p as MeshInstance3D).visible = false
		slot["proxy_vis"] = vis
	return true


## Gives the car its full model back.
func detach(slot: Dictionary) -> void:
	var px: MeshInstance3D = slot.get("proxy", null)
	if is_instance_valid(px):
		px.visible = false
	if not slot.has("proxy_parts"):
		return
	var parts: Array = slot["proxy_parts"]
	var vis: Array = slot["proxy_vis"]
	for i in parts.size():
		if is_instance_valid(parts[i]):
			(parts[i] as MeshInstance3D).visible = bool(vis[i])
	slot.erase("proxy_parts")
	slot.erase("proxy_vis")


func set_shadow(slot: Dictionary, on: bool) -> void:
	var px: MeshInstance3D = slot.get("proxy", null)
	if is_instance_valid(px):
		px.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if on else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


func clear() -> void:
	for key in _cache:
		var e: Dictionary = _cache[key]
		if e.has("task"):
			WorkerThreadPool.wait_for_task_completion(int(e["task"]))
	_cache.clear()
