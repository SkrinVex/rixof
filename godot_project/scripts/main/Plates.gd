extends RefCounted
## Number plates: which one a car wears, its texture and the two sheets on the car. The engine finds the place and keeps
## the sheet on the panel under it (place_plate_for). Lives in the vehicle's custom data, so builds, world saves and
## multiplayer carry it: custom["plates"], see clean(). Vehicle files may say where the plates belong:
##   ;rixof_plate front|rear <x> <y> <z>     middle of the plate, coordinates of the nodes section
##   ;rixof_plate front|rear none            no plate at this end

const PATH := "user://plates.cfg"
const PIXELS_MM := 2.0      # of the texture; a square plate is shorter and gets more
const DAY_GLOW := 0.62
const KEEP := 24            # textures kept for reuse
## Moved by the player: [least, most], centimetres and degrees
const LIMITS := {"side": [-60.0, 60.0], "up": [-60.0, 60.0], "tilt": [-45.0, 45.0]}

var main: Node
var _glow := DAY_GLOW
var _far := -1.0            # distance of the outside view before the plates were looked at
var _near := -1.0
var baked := 0              # counted for the tests
var _store := ConfigFile.new()
var _spots := {}            # truck path -> {"front": Vector3 or null, "rear": ...}
var _moto := {}             # truck path -> bool (motorcycle plate proportions & default square rear)
var _faces := {}            # face -> ImageTexture


func _init(m: Node) -> void:
	main = m
	_store.load(PATH)


## A full, valid setting or {} for none. raw may come from a file or from another player.
static func clean(raw: Variant) -> Dictionary:
	if not raw is Dictionary or not PlateFace.STYLES.has(raw.get("style")):
		return {}
	var style: String = raw.style
	var out := {"style": style, "flag": bool(raw.flag) if raw.get("flag") is bool else true}
	for field: String in ["text", "region"]:
		out[field] = PlateFace.filter(style, field, raw[field] if raw.get(field) is String else "").strip_edges()
		if not PlateFace.complete(style, field, out[field]):
			return {}
	out["badge"] = raw.badge if raw.get("badge") is String and raw.badge in PlateFace.BADGES else ""
	out["look"] = clampi(int(_number(raw.get("look"))), 0, PlateFace.LOOKS.size() - 1)
	for end: String in ["front", "rear"]:
		out[end] = bool(raw[end]) if raw.get(end) is bool else true
		out[end + "_square"] = raw.get(end + "_square") is bool and raw[end + "_square"]
		for key: String in LIMITS:
			out[end + "_" + key] = clampf(_number(raw.get(end + "_" + key)), LIMITS[key][0], LIMITS[key][1])
	return out


static func _number(v: Variant) -> float:
	return float(v) if (v is int or v is float) and is_finite(float(v)) else 0.0


static func sample(style: String) -> Dictionary:
	var s: Array = PlateFace.STYLES[style].sample
	return clean({"style": style, "text": s[0], "region": s[1]})


static func parse(truck: String) -> Dictionary:
	var out := {}
	for raw in truck.split("\n"):
		var w := raw.strip_edges().replace(",", " ").split(" ", false)
		if w.size() < 3 or w[0] != ";rixof_plate" or not w[1] in ["front", "rear"]:
			continue
		if w[2] == "none":
			out[w[1]] = null
		elif w.size() >= 5:
			out[w[1]] = Vector3(w[2].to_float(), w[3].to_float(), w[4].to_float())
	return out


func _slot(actor: int) -> Dictionary:
	return main.vehicle_slots[actor] if actor >= 0 and actor < main.vehicle_slots.size() else {}


func _path(slot: Dictionary) -> String:
	return str(slot.get("entry", {}).get("path", ""))


func config(actor := -1) -> Dictionary:
	return clean(_slot(actor if actor >= 0 else main.sim_node.get_active_vehicle_index()).get("custom", {}).get("plates"))


func spots(slot: Dictionary) -> Dictionary:
	var path := _path(slot)
	if not _spots.has(path):
		var text := FileAccess.get_file_as_string(path) if FileAccess.file_exists(path) else ""
		_spots[path] = parse(text)
		var moto := false
		for raw in text.split("\n"):
			var w := raw.strip_edges().replace(",", " ").split(" ", false)
			if w.size() >= 6 and w[0] == ";rixof_plate" and "moto" in w.slice(5):
				moto = true
				break
		_moto[path] = moto
	return _spots[path]


func is_moto(slot: Dictionary) -> bool:
	spots(slot)
	return bool(_moto.get(_path(slot), false))


func has_front(slot: Dictionary) -> bool:
	return spots(slot).get("front", Vector3.ZERO) != null


static func _is_own_vehicle(slot: Dictionary) -> bool:
	var entry: Dictionary = slot.get("entry", {})
	var path := str(entry.get("path", ""))
	if path.ends_with(".load") or path.ends_with(".trailer"):
		return false
	var cat := str(entry.get("category", "")).to_lower()
	if cat in ["prop", "load", "trailer"]:
		return false
	return path.begins_with("res://assets/vehicles/") or path.begins_with("res://assets/official/vehicles/")


# --- on the car --------------------------------------------------------------------------------------------------

static func _is_old(stem: String) -> bool:
	var s := stem.to_lower().replace("_", "").replace("-", "")
	return "licenseplate" in s or "licenceplate" in s or "numberplate" in s or "numplate" in s


## The plates the car came with. Ours always replace those of our own cars; those of a mod stay until the player picks one.
func hide_old(slot: Dictionary) -> void:
	var own := _is_own_vehicle(slot)
	if not own and clean(slot.get("custom", {}).get("plates")).is_empty():
		return
	for list: String in ["flex_instances", "prop_instances"]:
		for mi: MeshInstance3D in slot.get(list, []):
			if is_instance_valid(mi) and _is_old(str(mi.get_meta("mesh_stem", ""))):
				mi.set_meta("configurator_hidden", true)
				mi.visible = false
				if own:
					mi.set_meta("part_hidden", true)


## Puts the plates on or takes them off to match slot.custom. Called on every change of the vehicle's looks.
func apply(actor: int) -> void:
	var slot := _slot(actor)
	if slot.is_empty():
		return
	var cfg := config(actor)
	var nodes: Dictionary = slot.get_or_add("plate_nodes", {})
	hide_old(slot)
	if cfg.is_empty() and nodes.is_empty():
		return
	var skip := PackedInt32Array()
	var old := PackedInt32Array()
	for i in slot.flex_instances.size():
		var mi: MeshInstance3D = slot.flex_instances[i]
		if _is_old(str(mi.get_meta("mesh_stem", ""))):
			old.append(i)
		elif bool(mi.get_meta("configurator_hidden", false)) or main.cabin_items._see_through(mi.material_override):
			skip.append(i)
	for e in 2:
		var end: String = ["front", "rear"][e]
		var node: MeshInstance3D = nodes.get(end)
		var key := []
		var found := false
		if not cfg.is_empty() and cfg[end] and spots(slot).get(end, Vector3.ZERO) != null:
			var mm := PlateFace.measure(cfg.style, cfg[end + "_square"])
			if is_moto(slot):
				mm *= 0.72 if cfg[end + "_square"] else 0.56
			var options := {"width": mm.x * 0.001, "height": mm.y * 0.001, "side": cfg[end + "_side"] * 0.01, "up": cfg[end + "_up"] * 0.01, "tilt": cfg[end + "_tilt"], "skip": skip, "old": old}
			if spots(slot).has(end):
				options["at"] = spots(slot)[end]
			key = [options]
			found = true if node != null and node.get_meta("placed") == key else main.sim_node.place_plate_for(actor, e == 1, options).valid
		if not found:
			if node != null:
				slot.prop_instances.erase(node)
				node.queue_free()
				nodes.erase(end)
			continue
		if node == null:
			node = _sheet(e)
			nodes[end] = node
			slot.root.add_child(node)
			slot.prop_instances.append(node)
		node.set_meta("placed", key)
		var mat: StandardMaterial3D = node.material_override
		mat.albedo_texture = texture(cfg, cfg[end + "_square"])
		mat.emission_texture = mat.albedo_texture


func _sheet(end: int) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.name = "NumberPlate%d" % end
	mi.set_meta("plate_end", end)
	mi.set_meta("mesh_stem", "rixof_plate")
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.ignore_occlusion_culling = true
	var mat := StandardMaterial3D.new()
	mat.resource_name = "rixof_plate"
	mat.roughness = 0.6
	mat.metallic_specular = 0.2
	mat.cull_mode = BaseMaterial3D.CULL_BACK
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	mat.albedo_color = Color(0.62, 0.62, 0.62)
	mat.emission_enabled = true
	mat.emission_operator = BaseMaterial3D.EMISSION_OP_MULTIPLY
	mat.emission = Color.WHITE
	mat.emission_energy_multiplier = _glow
	mi.material_override = mat
	return mi


## Real plates throw light back and have to be readable from any side, so the shaded end of the car does not darken them.
func set_light(energy: float) -> void:
	_glow = energy
	for slot: Dictionary in main.vehicle_slots:
		for node: MeshInstance3D in slot.get("plate_nodes", {}).values():
			(node.material_override as StandardMaterial3D).emission_energy_multiplier = energy


## Drawn once and shared. White until the picture is ready, a frame or two.
func texture(cfg: Dictionary, square := false) -> ImageTexture:
	var key := [cfg.style, cfg.text, cfg.region, cfg.flag, cfg.badge, cfg.look, square]
	if _faces.has(key):
		return _faces[key]
	if _faces.size() >= KEEP:
		_faces.erase(_faces.keys()[0])      # a car that wears it keeps it alive
	var blank := Image.create(4, 4, false, Image.FORMAT_RGB8)
	blank.fill(PlateFace.WHITE)
	var tex := ImageTexture.create_from_image(blank)
	_faces[key] = tex
	if DisplayServer.get_name() != "headless":
		_bake(cfg, tex, square)
	return tex


func _bake(cfg: Dictionary, tex: ImageTexture, square: bool) -> void:
	var vp := SubViewport.new()
	vp.size = Vector2i(PlateFace.measure(cfg.style, square) * PIXELS_MM * (1.5 if square else 1.0))
	vp.disable_3d = true
	vp.render_target_update_mode = SubViewport.UPDATE_ONCE
	var face := PlateFace.new()
	face.size = Vector2(vp.size)
	face.square = square
	face.cfg = cfg
	vp.add_child(face)
	main.add_child(vp)
	await RenderingServer.frame_post_draw
	if not is_instance_valid(vp):
		return
	var img := vp.get_texture().get_image()
	vp.queue_free()
	if img == null or img.is_empty():
		return
	img.convert(Image.FORMAT_RGB8)
	img.generate_mipmaps()
	tex.set_image(img)
	baked += 1


# --- the player's car --------------------------------------------------------------------------------------------

## The car gets back the plate it had. Our own cars that never had one get the last one made: a plate belongs to a person.
func restore(actor: int) -> void:
	var slot := _slot(actor)
	if slot.is_empty() or slot.custom.has("plates"):
		return
	var path := _path(slot)
	var cfg := {}
	if _store.has_section_key("cars", path):
		cfg = clean(_store.get_value("cars", path))
	elif _is_own_vehicle(slot):
		cfg = clean(_store.get_value("player", "last", {}))
		if not cfg.is_empty() and is_moto(slot):
			cfg["rear_square"] = true
			cfg["front"] = false
	if cfg.is_empty():
		return
	slot.custom["plates"] = cfg
	apply(actor)
	main._update_vehicle_lod_visibility()


func save() -> void:
	var slot := _slot(main.sim_node.get_active_vehicle_index())
	if slot.is_empty() or _path(slot).is_empty():
		return
	var cfg := config()
	_store.set_value("cars", _path(slot), cfg)
	if not cfg.is_empty():
		var last := {}
		for key: String in ["style", "text", "region", "flag", "badge", "look"]:
			last[key] = cfg[key]
		_store.set_value("player", "last", last)
	_store.save(PATH)


## Turns the outside view to one end of the car and comes closer.
func look_at_end(rear: bool) -> void:
	if main.camera_mode != Main.View.ORBIT:
		main.cameras.select({"mode": Main.View.ORBIT})
	main.cam_orbit_yaw = 0.42 if rear else PI - 0.42
	main.cam_orbit_pitch = 0.12
	main._cam_manual_hold = 1.0
	var node: MeshInstance3D = _slot(main.sim_node.get_active_vehicle_index()).get("plate_nodes", {}).get("rear" if rear else "front")
	if node != null and node.mesh == null:
		main._update_all_vehicle_visuals()      # just put on
	if node == null or node.mesh == null:
		return
	if _far < 0.0 or not is_equal_approx(main.cam_orbit_dist, _near):
		_far = main.cam_orbit_dist
	var away: Vector3 = node.global_transform * node.mesh.get_aabb().get_center() - main.sim_node.get_vehicle_position()
	_near = clampf(Vector2(away.x, away.z).length() + 1.9, Main.CAM_DIST_MIN, maxf(_far, Main.CAM_DIST_MIN))
	main.cam_orbit_dist = _near


## The tab was closed: back to the distance from before, unless the player has chosen another one since.
func look_away() -> void:
	if _far > 0.0 and is_equal_approx(main.cam_orbit_dist, _near):
		main.cam_orbit_dist = _far
	_far = -1.0
