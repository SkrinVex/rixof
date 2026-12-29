extends RefCounted
## Accessories in the cabin: installs the dash display and the dashcam, keeps the values live, lets the player drag them
## and remembers them per vehicle.

const PATH := "user://cabin_items.cfg"
const REACH := 1.5 # metres from the eye where items may be placed

var main: Node
var _store := ConfigFile.new()
var _drag_id := -999
var _drag_shift := Vector2.ZERO
var _drag_what := "display"
var _prop_shapes := {} # Mesh -> TriangleMesh
var _view := [] # camera to return to after leaving the INTERIOR tab


func _init(m: Node) -> void:
	main = m
	_store.load(PATH)


static func clean(raw: Variant) -> Dictionary:
	var out := {}
	if raw is Dictionary:
		var display := CabinDisplay.clean(raw.get("display"))
		if not display.is_empty():
			out["display"] = display
		var cam := CabinCamera.clean(raw.get("camera"))
		if not cam.is_empty():
			out["camera"] = cam
		var ds := DashScreen.clean_override(raw.get("dash_screen"))
		if not ds.is_empty():
			out["dash_screen"] = ds
	return out


# --- installed items ---------------------------------------------------------------------------------------------

func _slot(actor: int) -> Dictionary:
	return main.vehicle_slots[actor] if actor >= 0 and actor < main.vehicle_slots.size() else {}


func _config(what: String, actor := -1) -> Dictionary:
	var custom: Dictionary = _slot(actor if actor >= 0 else main.sim_node.get_active_vehicle_index()).get("custom", {})
	return clean(custom.get("cabin")).get(what, {})


func display_config(actor := -1) -> Dictionary:
	return _config("display", actor)


func camera_config(actor := -1) -> Dictionary:
	return _config("camera", actor)


func dash_screen_config(actor := -1) -> Dictionary:
	return _config("dash_screen", actor)


func has_dash_screen(actor := -1) -> bool:
	var idx: int = actor if actor >= 0 else int(main.sim_node.get_active_vehicle_index())
	var slot := _slot(idx)
	return not slot.is_empty() and not DashScreen.of(slot).is_empty()


func camera_node(actor: int) -> CabinCamera:
	return _slot(actor).get("cabin_camera")


## Creates, moves or removes the items to match slot.custom.
func apply(actor: int) -> void:
	_apply_item(actor, "cabin_display", display_config(actor), CabinDisplay)
	_apply_item(actor, "cabin_camera", camera_config(actor), CabinCamera)
	var slot := _slot(actor)
	if not slot.is_empty():
		DashScreen.apply_override(slot, dash_screen_config(actor))


func _apply_item(actor: int, key: String, cfg: Dictionary, kind: GDScript) -> void:
	var slot := _slot(actor)
	if slot.is_empty():
		return
	var node: MeshInstance3D = slot.get(key)
	if cfg.is_empty():
		if node != null:
			slot.prop_instances.erase(node)
			node.queue_free()
			slot.erase(key)
		return
	if node == null:
		node = kind.new()
		slot.root.add_child(node)
		slot.prop_instances.append(node)
		slot[key] = node
	node.configure(cfg)


## The player's own vehicle gets back what was mounted in it before.
func restore(actor: int) -> void:
	var slot := _slot(actor)
	if slot.is_empty() or slot.custom.has("cabin"):
		return
	var key := _key(slot)
	if not key.is_empty() and _store.has_section_key("cabin", key):
		slot.custom["cabin"] = clean(_store.get_value("cabin", key))
		if slot.custom.cabin.has("display") and actor == main.sim_node.get_active_vehicle_index():
			slot.custom.cabin.display = inside_glass(slot.custom.cabin.display)
		apply(actor)
		main._update_vehicle_lod_visibility()


func _key(slot: Dictionary) -> String:
	return str(slot.get("entry", {}).get("path", ""))


func set_display(cfg: Dictionary, remember := true) -> void:
	_set_item("display", cfg, remember)


func set_camera(cfg: Dictionary, remember := true) -> void:
	_set_item("camera", cfg, remember)


func set_dash_screen(cfg: Dictionary, remember := true) -> void:
	_set_item("dash_screen", DashScreen.clean_override(cfg), remember)
	DashScreen.tick(main, 0.0)


func _set_item(what: String, cfg: Dictionary, remember: bool) -> void:
	var actor: int = main.sim_node.get_active_vehicle_index()
	var slot := _slot(actor)
	if slot.is_empty():
		return
	var all := clean(slot.custom.get("cabin"))
	all[what] = cfg
	slot.custom["cabin"] = clean(all)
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
			var lpow: bool = bool(main.get("_last_has_light_power")) if main.get("_last_has_light_power") != null else main.sim_node.has_ignition_contact()
			node.show_values(main.sim_node.get_speed_kmh(), main.sim_node.get_engine_rpm(), main.sim_node.get_engine_redline_rpm(),
				main.sim_node.get_current_gear(), lpow)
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
	if main.has_method("_is_open_cockpit_actor") and main._is_open_cockpit_actor(actor):
		return false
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
		return mat.shader in [main.flex_glass_shader, main.flex_glass_low, main.flex_panes_low]      # the last two on low presets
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
	return inside_glass(cfg)


## Moves a display that pokes through the windscreen toward the driver until the whole case is inside.
func inside_glass(cfg: Dictionary) -> Dictionary:
	if cfg.is_empty() or not available():
		return cfg
	var eye: Transform3D = main.sim_node.get_cabin_mount_for(main.sim_node.get_active_vehicle_index(), Vector3.ZERO).transform
	var body := CabinDisplay.case_basis(cfg)
	var out := cfg.duplicate()
	for step in 24:
		var at := Vector3(out.x, out.y + out.lift, out.z)
		if not CabinDisplay.CORNERS.any(func(c: Vector3) -> bool: return _behind_glass(eye.origin, eye * (at + body * c))):
			return out
		out.z += 0.02
		if out.z > -0.35: # that is no longer the dash: leave it to the player
			break
	return cfg


## Ready places for the dashcam: "road" and "driver" at the top of the windscreen, "behind" between the seats.
func camera_preset(place: String) -> Dictionary:
	var actor: int = main.sim_node.get_active_vehicle_index()
	var eye: Transform3D = main.sim_node.get_cabin_mount_for(actor, Vector3.ZERO).transform
	var middle: float = -(eye.origin - main.sim_node.get_vehicle_position()).dot(eye.basis.x)
	if absf(middle) > 1.2:
		middle = 0.0
	var shown := display_config()
	if place != "behind" and not shown.is_empty() and absf(shown.x - middle) < 0.2: # not with the display in the picture
		middle = shown.x + (0.2 if shown.x > 0.0 else -0.2)
	# As far forward as the windscreen lets it, in sight of the driver's seat; the mirror may be in the way higher up.
	var at := Vector3(middle, 0.05, -0.35)
	var heights := [0.1, 0.05, 0.0, 0.15]
	var depth := [-0.9, -0.35]
	if place == "behind":
		at = Vector3(middle, 0.05, 0.4)
		heights = [0.1, 0.05]
		depth = [0.9, 0.4]
	var steps := 11
	for i in steps * heights.size():
		@warning_ignore("integer_division")
		var try := Vector3(middle, heights[i % heights.size()], lerpf(depth[0], depth[1], float(i / heights.size()) / (steps - 1)))
		var to := eye * try
		var dir := (to - eye.origin).normalized()
		if not _behind_glass(eye.origin, to + dir * 0.06) and _surface(eye.origin + dir * 0.12, dir, eye.origin.distance_to(to) - 0.07).is_empty():
			at = try
			break
	var cfg := CabinCamera.clean({"x": at.x, "y": at.y, "z": at.z, "tilt": -2.0})
	if place == "driver":
		var look := Vector3(0, -0.12, 0.05) - at
		cfg.turn = rad_to_deg(atan2(look.x, -look.z))
		cfg.tilt = rad_to_deg(atan2(look.y, Vector2(look.x, look.z).length()))
		cfg.fov = 80.0
	elif place == "behind":
		cfg.tilt = -8.0
	return CabinCamera.clean(cfg)


func press(screen: Vector2, id: int) -> bool:
	if _drag_id != -999 or main.configurator_ui == null or not main.configurator_ui.is_interior_open() or main.camera_mode == Main.View.ITEM:
		return false
	var slot := _slot(main.sim_node.get_active_vehicle_index())
	var best := INF
	for key: String in ["cabin_display", "cabin_camera"]:
		var node: Node3D = slot.get(key)
		if node == null or not node.is_visible_in_tree() or main.camera.is_position_behind(node.global_position):
			continue
		var up := Vector3(0, CabinDisplay.BASE if key == "cabin_display" else 0.0, 0)
		var wide := 0.09 if key == "cabin_display" else 0.04
		var middle: Vector2 = main.camera.unproject_position(node.pivot.global_transform * up)
		var edge: Vector2 = main.camera.unproject_position(node.pivot.global_transform * (up + Vector3(wide, 0, 0)))
		if middle.distance_to(screen) < minf(best, maxf(56.0, middle.distance_to(edge) * 1.3)):
			best = middle.distance_to(screen)
			_drag_what = key.trim_prefix("cabin_")
			_drag_shift = main.camera.unproject_position(node.global_position) - screen
	if best == INF:
		return false
	_drag_id = id
	return true


func drag(screen: Vector2, id: int) -> bool:
	if id != _drag_id:
		return false
	var cfg := _config(_drag_what)
	if cfg.is_empty():
		_drag_id = -999
		return true
	var actor: int = main.sim_node.get_active_vehicle_index()
	var from: Vector3 = main.camera.project_ray_origin(screen + _drag_shift)
	var dir: Vector3 = main.camera.project_ray_normal(screen + _drag_shift)
	var here := Vector3(cfg.x, cfg.y, cfg.z)
	var mount: Transform3D = main.sim_node.get_cabin_mount_for(actor, here).transform
	var hit := _surface(from, dir, REACH) if _drag_what == "display" else {} # the camera hangs in the air
	var target: Vector3
	if not hit.is_empty() and not _behind_glass(from, hit.pos + mount.basis.y * 0.02):
		# On a steep surface keep the case in front of it instead of half inside.
		var steep := 1.0 - clampf((hit.normal as Vector3).dot(mount.basis.y), 0.0, 1.0)
		# Back along the view ray, so it stays under the finger.
		target = hit.pos - dir * (0.07 * float(cfg.size) * steep / maxf(-(hit.normal as Vector3).dot(dir), 0.5))
	else: # over glass or outside: slide in the plane it is in now
		var plane: Vector3 = -mount.basis.z
		if _drag_what == "camera" and absf(dir.dot(plane)) < 0.5: # beside or above the driver: across the view
			plane = -main.camera.global_basis.z
		if absf(dir.dot(plane)) < 0.2:
			return true
		target = from + dir * ((mount.origin - from).dot(plane) / dir.dot(plane))
	var at := here + mount.basis.inverse() * (target - mount.origin)
	if at.length() > REACH:
		return true
	cfg.x = at.x
	cfg.y = at.y
	cfg.z = at.z
	_set_item(_drag_what, inside_glass(cfg) if _drag_what == "display" else cfg, false)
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
		var actor_i: int = main.sim_node.get_active_vehicle_index()
		var open_screen: bool = has_dash_screen(actor_i) and main.has_method("_is_open_cockpit_actor") and bool(main._is_open_cockpit_actor(actor_i))
		if open_screen or main.camera_mode != Main.View.COCKPIT:
			main.camera_mode = Main.View.COCKPIT
			main.cockpit_index = 0
			main.cam_orbit_yaw = 0.22 if open_screen else 0.12
			main.cam_orbit_pitch = 0.68 if open_screen else 0.12
	else:
		release(_drag_id)
		if main.camera_mode in [Main.View.COCKPIT, Main.View.ITEM]:
			main.camera_mode = _view[0]
			main.cam_orbit_yaw = _view[1]
			main.cam_orbit_pitch = _view[2]
		_view = []
	main._refresh_settings_labels()
	main._update_vehicle_lod_visibility()


## Through the dashcam and back to the seat, without leaving the tab.
func look_through(on: bool) -> void:
	main.camera_mode = Main.View.ITEM if on else Main.View.COCKPIT
	main.cockpit_index = 0
	main.cam_orbit_yaw = 0.0 if on else 0.12
	main.cam_orbit_pitch = 0.0 if on else 0.12
	main._refresh_settings_labels()
	main._update_vehicle_lod_visibility()
