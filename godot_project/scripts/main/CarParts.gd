extends RefCounted
## Exchangeable parts of a vehicle: bumpers, hoods, spoilers, wheels, liveries. The .truck lists them in lines
## RoR reads as comments (docs/TRUCK_EXTENSIONS.md):
##   ;rixof_slot <id>, <English name>, <Russian name>
##   ;rixof_part <slot>, <id>, <English name>, <Russian name>, <item>, ...
##   ;rixof_fitted <slot>=<part>, ...      what this version leaves the factory with; else the first part of a slot
## Items: a mesh of the flexbodies or props section, wheel:<rim mesh>, tex:<material>=<texture file>,
## seat:<name>=<right> <up> <forward> [backrest angle], exhaust:<x> <y> <z> (a tailpipe end, coordinates of the
## nodes section), or - for nothing.
##   ;rixof_exhaust <x> <y> <z>, ...       tailpipe ends of a vehicle whose exhaust is not exchangeable
## The choice lives in the vehicle's custom data, so saves and multiplayer carry it: custom["parts"] = {slot: part}
## and custom["rim_color"] = [r, g, b, strength].

var main: Node
var _specs := {}     # truck path -> slots
var _pipes := {}     # truck path -> PackedVector3Array of ;rixof_exhaust


func _init(m: Node) -> void:
	main = m


static func parse(truck: String) -> Array:
	var slots: Array = []
	var by_id := {}
	var fitted := {}
	for raw in truck.split("\n"):
		var line := raw.strip_edges()
		if not line.begins_with(";rixof_"):
			continue
		var head := line.get_slice(" ", 0)
		var f := Array(line.substr(head.length()).split(",", true)).map(func(s: String) -> String: return s.strip_edges())
		if head == ";rixof_slot" and not f[0].is_empty() and not by_id.has(f[0]):
			var en: String = f[1] if f.size() > 1 and f[1] else f[0].capitalize()
			by_id[f[0]] = {"id": f[0], "en": en, "ru": f[2] if f.size() > 2 and f[2] else en, "stock": "", "parts": []}
			slots.append(by_id[f[0]])
		elif head == ";rixof_part" and f.size() >= 5 and by_id.has(f[0]) and not f[1].is_empty():
			var part := {"id": f[1], "en": f[2] if f[2] else f[1].capitalize(), "ru": f[3] if f[3] else (f[2] if f[2] else f[1].capitalize()), "meshes": [], "wheel": "", "tex": {}, "seats": {}, "exhaust": PackedVector3Array()}
			for item: String in f.slice(4):
				if item.begins_with("wheel:"):
					part.wheel = item.substr(6).strip_edges()
				elif item.begins_with("tex:") and "=" in item:
					part.tex[item.substr(4).get_slice("=", 0).strip_edges()] = item.get_slice("=", 1).strip_edges()
				elif item.begins_with("seat:") and "=" in item:
					var v := item.get_slice("=", 1).split_floats(" ", false)
					if v.size() >= 3:
						part.seats[item.substr(5).get_slice("=", 0).strip_edges()] = v
				elif item.begins_with("exhaust:"):
					part.exhaust.append_array(points([item.substr(8)]))
				elif not item in ["", "-"]:
					part.meshes.append(item)
			by_id[f[0]].parts.append(part)
		elif head == ";rixof_fitted":
			for pair: String in f:
				fitted[pair.get_slice("=", 0).strip_edges()] = pair.get_slice("=", 1).strip_edges()
	for s: Dictionary in slots:
		s.stock = fitted.get(s.id, "")
	return slots.filter(func(s: Dictionary) -> bool: return s.parts.size() > 0)


static func points(items: Array) -> PackedVector3Array:
	var out := PackedVector3Array()
	for item: String in items:
		var v := item.split_floats(" ", false)
		if v.size() >= 3:
			out.append(Vector3(v[0], v[1], v[2]))
	return out


static func parse_exhaust(truck: String) -> PackedVector3Array:
	var out := PackedVector3Array()
	for raw in truck.split("\n"):
		if raw.strip_edges().begins_with(";rixof_exhaust "):
			out.append_array(points(Array(raw.strip_edges().substr(15).split(","))))
	return out


## Where the smoke leaves the car: the ends of the fitted pipes; empty = as the exhausts section says.
func exhausts(slot: Dictionary) -> PackedVector3Array:
	var out := PackedVector3Array()
	for spec: Dictionary in _slots(slot):
		out.append_array(chosen(spec, slot.get("custom", {})).exhaust)
	return out if out.size() > 0 else _pipes.get(str(slot.get("entry", {}).get("path", "")), out)


func slots_of(ai: int) -> Array:
	return _slots(main.vehicle_slots[ai]) if ai >= 0 and ai < main.vehicle_slots.size() else []


func _slots(slot: Dictionary) -> Array:
	var path := str(slot.get("entry", {}).get("path", ""))
	if not _specs.has(path):
		var text := FileAccess.get_file_as_string(path) if FileAccess.file_exists(path) else ""
		_specs[path] = parse(text)
		_pipes[path] = parse_exhaust(text)
	return _specs[path]


## The fitted part of a slot. Unknown or missing choices fall back to what the factory fitted.
static func chosen(spec: Dictionary, custom: Dictionary) -> Dictionary:
	var parts: Variant = custom.get("parts", {})
	for want in [str(parts.get(spec.id, "")) if parts is Dictionary else "", spec.stock]:
		for p: Dictionary in spec.parts:
			if p.id == want:
				return p
	return spec.parts[0]


## Everything the choice changes on the car. Called when the visuals are built and on every change.
func apply_to(actor_idx: int, slot: Dictionary) -> void:
	var specs := _slots(slot)
	main.sim_node.set_exhaust_points_for(actor_idx, exhausts(slot))
	if specs.is_empty():
		return
	var custom: Dictionary = slot.get("custom", {})
	var shown := {}
	var optional := {}
	for spec: Dictionary in specs:
		var part := chosen(spec, custom)
		for p: Dictionary in spec.parts:
			for m: String in p.meshes:
				optional[m.get_basename()] = true
		for m: String in part.meshes:
			shown[m.get_basename()] = true
		if spec.parts.any(func(p: Dictionary) -> bool: return p.wheel != ""):
			_fit_wheels(actor_idx, slot, part.wheel, custom)
		_dress(slot, spec, part)
	for mi: MeshInstance3D in slot.flex_instances:
		var stem := str(mi.get_meta("mesh_stem", ""))
		if optional.has(stem):
			var hide_part := not shown.has(stem)
			mi.set_meta("part_hidden", hide_part)
			mi.set_meta("configurator_hidden", bool(mi.get_meta("configurator_hidden", false)) or hide_part)
			if hide_part:
				mi.visible = false
	for mi: MeshInstance3D in slot.get("prop_instances", []):      # steering wheels, seats made as props
		var stem := str(mi.get_meta("mesh_stem", ""))
		if optional.has(stem):
			var hide_part := not shown.has(stem)
			mi.set_meta("part_hidden", hide_part)
			mi.set_meta("configurator_hidden", hide_part)
			if hide_part:
				mi.visible = false


func _fit_wheels(actor_idx: int, slot: Dictionary, mesh_name: String, custom: Dictionary) -> void:
	var c: Variant = custom.get("rim_color", [])
	var tint := Color(1, 1, 1, 0)
	if c is Array and c.size() >= 4 and c.all(func(v: Variant) -> bool: return v is float or v is int):
		tint = Color(clampf(c[0], 0, 1), clampf(c[1], 0, 1), clampf(c[2], 0, 1), clampf(c[3], 0, 1))
	var info: Dictionary = main.sim_node.get_loaded_mesh_for(actor_idx, mesh_name) if mesh_name != str(slot.get("fitted_wheel", "")) else {}
	if not info.is_empty():
		var mesh: Mesh = main._vehicle_visuals._build_rigid_lods(info.mesh)
		var mat: Material = main._vehicle_visuals._resolve_material(slot.mats, str(info.materials[0]))
		for rim: MeshInstance3D in slot.rim_instances:
			rim.mesh = mesh
			rim.material_override = mat
		slot["fitted_wheel"] = mesh_name
	for rim: MeshInstance3D in slot.rim_instances:
		var sm := rim.material_override as ShaderMaterial
		if sm != null:
			sm.set_shader_parameter("paint_by_alpha", 1.0)
			sm.set_shader_parameter("paint_tint", tint)


func _dress(slot: Dictionary, spec: Dictionary, part: Dictionary) -> void:
	var targets := {}
	for p: Dictionary in spec.parts:
		targets.merge(p.tex)
	for mat_name: String in targets:
		var base := slot.mats.get(mat_name) as ShaderMaterial
		if base == null:
			continue
		if not base.has_meta("stock_albedo"):
			base.set_meta("stock_albedo", base.get_shader_parameter("albedo_tex"))
		var tex: Texture2D = base.get_meta("stock_albedo")
		if part.tex.has(mat_name):
			var path := str(slot.entry.get("tex_dir", "")).path_join(str(part.tex[mat_name]))
			# Not through the texture cache: a livery is several megabytes and only the fitted one is needed.
			var res: Texture2D = load(path) as Texture2D if ResourceLoader.exists(path) else main._resolve_tex_png(str(slot.entry.get("tex_dir", "")), str(part.tex[mat_name]))
			if res != null:
				tex = res
		var mats: Array = [base]
		mats.append_array((slot.get("panel_variants", {}) as Dictionary).get(base, {}).values())
		for m: ShaderMaterial in mats:
			m.set_shader_parameter("albedo_tex", tex)
			m.set_shader_parameter("paint_by_alpha", 1.0)


## How the fitted parts move a seat of the occupants section: {"shift": Vector3 (right, up, forward), "recline": degrees}.
func seat_change(actor_idx: int, seat: String) -> Dictionary:
	var out := {}
	if actor_idx < 0 or actor_idx >= main.vehicle_slots.size():
		return out
	for spec: Dictionary in _slots(main.vehicle_slots[actor_idx]):
		var v: PackedFloat64Array = chosen(spec, main.vehicle_slots[actor_idx].get("custom", {})).seats.get(seat, PackedFloat64Array())
		if v.size() >= 3:
			out["shift"] = out.get("shift", Vector3.ZERO) + Vector3(v[0], v[1], v[2])
			if v.size() >= 4:
				out["recline"] = v[3]
	return out
