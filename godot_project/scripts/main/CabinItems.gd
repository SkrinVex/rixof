extends RefCounted
## Accessories in the cabin: installs the dash display, keeps its values live, lets the player drag it along the dash
## and remembers it per vehicle.

const PATH := "user://cabin_items.cfg"
const REACH := 1.5 # metres from the eye where items may be placed

var main: Node
var _store := ConfigFile.new()
var _drag_id := -999
var _drag_shift := Vector2.ZERO
var _prop_shapes := {} # Mesh -> TriangleMesh
var _view := [] # camera to return to after leaving the INTERIOR tab


func _init(m: Node) -> void:
	main = m
	_store.load(PATH)


static func clean(raw: Variant) -> Dictionary:
	var display := CabinDisplay.clean(raw.get("display") if raw is Dictionary else null)
	return {} if display.is_empty() else {"display": display}


# --- installed items ---------------------------------------------------------------------------------------------

func _slot(actor: int) -> Dictionary:
	return main.vehicle_slots[actor] if actor >= 0 and actor < main.vehicle_slots.size() else {}


func display_config(actor := -1) -> Dictionary:
	var custom: Dictionary = _slot(actor if actor >= 0 else main.sim_node.get_active_vehicle_index()).get("custom", {})
	return clean(custom.get("cabin")).get("display", {})


## Creates, moves or removes the display to match slot.custom.
func apply(actor: int) -> void:
	var slot := _slot(actor)
	if slot.is_empty():
		return
	var cfg := display_config(actor)
	var node: CabinDisplay = slot.get("cabin_display")
	if cfg.is_empty():
		if node != null:
			slot.prop_instances.erase(node)
			node.queue_free()
			slot.erase("cabin_display")
		return
	if node == null:
		node = CabinDisplay.new()
		slot.root.add_child(node)
		slot.prop_instances.append(node)
		slot["cabin_display"] = node
	node.configure(cfg)


## The player's own vehicle gets back what was mounted in it before.
func restore(actor: int) -> void:
	var slot := _slot(actor)
	if slot.is_empty() or slot.custom.has("cabin"):
		return
	var key := _key(slot)
	if not key.is_empty() and _store.has_section_key("cabin", key):
		slot.custom["cabin"] = clean(_store.get_value("cabin", key))
		apply(actor)
		main._update_vehicle_lod_visibility()


func _key(slot: Dictionary) -> String:
	return str(slot.get("entry", {}).get("path", ""))


func set_display(cfg: Dictionary, remember := true) -> void:
	var actor: int = main.sim_node.get_active_vehicle_index()
	var slot := _slot(actor)
	if slot.is_empty():
		return
	slot.custom["cabin"] = clean({"display": cfg})
	apply(actor)
	main._update_vehicle_lod_visibility()
	main._update_all_vehicle_visuals()
	if remember:
		save()


func save() -> void:
	var slot := _slot(main.sim_node.get_active_vehicle_index())
	var key := _key(slot) if not slot.is_empty() else ""
	if not key.is_empty():
		_store.set_value("cabin", key, slot.custom.get("cabin", {}))
		_store.save(PATH)


func tick() -> void:
	var active: int = main.sim_node.get_active_vehicle_index()
	for i in main.vehicle_slots.size():
		var node: CabinDisplay = main.vehicle_slots[i].get("cabin_display")
		if node == null:
			continue
		if i == active:
			node.show_values(main.sim_node.get_speed_kmh(), main.sim_node.get_engine_rpm(), main.sim_node.get_engine_redline_rpm(),
				main.sim_node.get_current_gear(), main.sim_node.has_ignition_contact())
		else:
			node.show_values(0.0, 0.0, 1.0, 0, false)


func show_replay(frame: Dictionary) -> void:
	var node: CabinDisplay = _slot(int(frame.get("focus", -1))).get("cabin_display")
	if node != null:
		node.show_values(frame.get("speed_kmh", 0.0), frame.get("rpm", 0.0), frame.get("redline_rpm", 1.0),
			int(frame.get("gear", 0)), bool(frame.get("has_contact", false)))


# --- placement ---------------------------------------------------------------------------------------------------

func available() -> bool:
	var actor: int = main.sim_node.get_active_vehicle_index()
	return main.sim_node.has_flexbodies_for(actor) and main.sim_node.get_cabin_mount_for(actor, Vector3.ZERO).valid


## Nearest interior surface on the ray: {} or {pos, normal}. Glass and hidden parts are ignored.
func _surface(from: Vector3, dir: Vector3, reach: float) -> Dictionary:
	var actor: int = main.sim_node.get_active_vehicle_index()
	var slot := _slot(actor)
	var skip := PackedInt32Array()
	for i in slot.flex_instances.size():
		var mi: MeshInstance3D = slot.flex_instances[i]
		if not mi.visible or _see_through(mi.material_override):
			skip.append(i)
	var hit: Dictionary = main.sim_node.raycast_flexbodies_for(actor, from, dir, reach, skip)
	var best: float = hit.get("dist", reach)
	for mi: MeshInstance3D in slot.prop_instances:
		if mi.mesh == null or not mi.visible or _see_through(mi.material_override):
			continue
		var low := mi.name.to_lower()
		if "steer" in low or "wheel" in low or "needle" in low:
			continue
		if not _prop_shapes.has(mi.mesh):
			_prop_shapes[mi.mesh] = mi.mesh.generate_triangle_mesh()
		var shape: TriangleMesh = _prop_shapes[mi.mesh]
		if shape == null:
			continue
		var inv := mi.global_transform.affine_inverse()
		var res := shape.intersect_ray(inv * from, (inv.basis * dir).normalized())
		if res.is_empty():
			continue
		var pos: Vector3 = mi.global_transform * (res.position as Vector3)
		if from.distance_to(pos) < best:
			best = from.distance_to(pos)
			var n: Vector3 = (inv.basis.transposed() * (res.normal as Vector3)).normalized()
			hit = {"pos": pos, "normal": -n if n.dot(dir) > 0.0 else n, "dist": best}
	return hit


## True when a window is between two points, so the far one is outside the cabin.
func _behind_glass(from: Vector3, to: Vector3) -> bool:
	var actor: int = main.sim_node.get_active_vehicle_index()
	var parts: Array = _slot(actor).flex_instances
	var solid := PackedInt32Array()
	for i in parts.size():
		if not _see_through(parts[i].material_override):
			solid.append(i)
	return not main.sim_node.raycast_flexbodies_for(actor, from, (to - from).normalized(), from.distance_to(to), solid).is_empty()


func _see_through(mat: Material) -> bool:
	if mat is ShaderMaterial:
		return mat.shader == main.flex_glass_shader
	return mat is BaseMaterial3D and mat.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA


## Stands the display on the dash between the wheel and the middle of the car, a little turned to the driver.
func default_config() -> Dictionary:
	var actor: int = main.sim_node.get_active_vehicle_index()
	var eye: Transform3D = main.sim_node.get_cabin_mount_for(actor, Vector3.ZERO).transform
	var centre: Vector3 = main.sim_node.get_vehicle_position()
	var side := -1.0 if (eye.origin - centre).dot(eye.basis.x) > 0.12 else 1.0
	var cfg := CabinDisplay.clean({"x": 0.3 * side, "turn": -10.0 * side})
	var top := -INF
	for step in 9:
		var z := -0.5 - 0.05 * step
		var hit := _surface(eye * Vector3(cfg.x, 0.05, z), -eye.basis.y, 0.65)
		if hit.is_empty() or (hit.normal as Vector3).dot(eye.basis.y) < 0.5 or _behind_glass(eye.origin, hit.pos + eye.basis.y * 0.02):
			continue
		var p: Vector3 = eye.affine_inverse() * (hit.pos as Vector3)
		if p.y < -0.06 and p.y > top + 0.025: # nearest spot on the top of the dash
			top = p.y
			cfg.y = p.y
			cfg.z = z - 0.03
	return cfg


func press(screen: Vector2, id: int) -> bool:
	if _drag_id != -999 or main.configurator_ui == null or not main.configurator_ui.is_interior_open():
		return false
	var node: CabinDisplay = _slot(main.sim_node.get_active_vehicle_index()).get("cabin_display")
	if node == null or not node.is_visible_in_tree() or main.camera.is_position_behind(node.global_position):
		return false
	var middle: Vector2 = main.camera.unproject_position(node.pivot.global_transform * Vector3(0, CabinDisplay.BASE, 0))
	var edge: Vector2 = main.camera.unproject_position(node.pivot.global_transform * Vector3(0.09, CabinDisplay.BASE, 0))
	if middle.distance_to(screen) > maxf(56.0, middle.distance_to(edge) * 1.3):
		return false
	_drag_id = id
	_drag_shift = main.camera.unproject_position(node.global_position) - screen
	return true


func drag(screen: Vector2, id: int) -> bool:
	if id != _drag_id:
		return false
	var cfg := display_config()
	if cfg.is_empty():
		_drag_id = -999
		return true
	var actor: int = main.sim_node.get_active_vehicle_index()
	var from: Vector3 = main.camera.project_ray_origin(screen + _drag_shift)
	var dir: Vector3 = main.camera.project_ray_normal(screen + _drag_shift)
	var here := Vector3(cfg.x, cfg.y, cfg.z)
	var mount: Transform3D = main.sim_node.get_cabin_mount_for(actor, here).transform
	var hit := _surface(from, dir, REACH)
	var target: Vector3
	if not hit.is_empty() and not _behind_glass(from, hit.pos + mount.basis.y * 0.02):
		# On a steep surface keep the case in front of it instead of half inside.
		var steep := 1.0 - clampf((hit.normal as Vector3).dot(mount.basis.y), 0.0, 1.0)
		# Back along the view ray, so it stays under the finger.
		target = hit.pos - dir * (0.07 * float(cfg.size) * steep / maxf(-(hit.normal as Vector3).dot(dir), 0.5))
	else: # over glass or outside: slide in the plane it is in now
		var facing: float = dir.dot(-mount.basis.z)
		if facing < 0.2:
			return true
		target = from + dir * ((mount.origin - from).dot(-mount.basis.z) / facing)
	var at := here + mount.basis.inverse() * (target - mount.origin)
	if at.length() > REACH:
		return true
	cfg.x = at.x
	cfg.y = at.y
	cfg.z = at.z
	set_display(cfg, false)
	return true


func release(id: int) -> bool:
	if id != _drag_id:
		return false
	_drag_id = -999
	save()
	return true


# --- INTERIOR tab ------------------------------------------------------------------------------------------------

## The tab works from the driver's seat, looking a little toward the free part of the screen.
func show_cabin(on: bool) -> void:
	if on == not _view.is_empty():
		return
	if on:
		if main.camera_mode == Main.View.FREE:
			main._exit_freecam()
		_view = [main.camera_mode, main.cam_orbit_yaw, main.cam_orbit_pitch]
		if main.camera_mode != Main.View.COCKPIT:
			main.camera_mode = Main.View.COCKPIT
			main.cockpit_index = 0
			main.cam_orbit_yaw = 0.12
			main.cam_orbit_pitch = 0.12
	else:
		release(_drag_id)
		if main.camera_mode == Main.View.COCKPIT and _view[0] != Main.View.COCKPIT:
			main.camera_mode = _view[0]
			main.cam_orbit_yaw = _view[1]
			main.cam_orbit_pitch = _view[2]
		_view = []
	main._refresh_settings_labels()
	main._update_vehicle_lod_visibility()
