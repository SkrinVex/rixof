extends Node
## AI traffic (BETA).
##
## Cars are real vehicles from the catalog, but while they drive they are kinematic: the C++
## core (RoRTraffic.cpp) places their rigid shape on the ground along a path each frame, so
## they cost no physics. When the player hits one it wakes up into a normal soft body and the
## crash is real; the wreck is repaired and recycled once nobody looks at it.
##
## Routes:
##   * MY ROUTES - recorded by driving them (record -> stop -> save panel), per map in
##     user://traffic/<map id>/*.json.
##   * AUTO (BETA) - road centre lines found from the surface ground models around the player
##     (RoRSimulationNode.traffic_scan_roads, on a worker thread).
## Both become one graph of edges (polylines) joined at nodes; cars pick a way at each node.
##
## Collisions: OFF (ghosts, nothing to hit) or NEAR PLAYER (only cars within the zone radius
## can be hit; the rest stay ghosts). Cars never collide with each other: they keep distance.

signal routes_changed
signal recording_changed
signal recording_interrupted

const LocalJson := preload("res://scripts/main/LocalJson.gd")
const TrafficSimplify := preload("res://scripts/main/TrafficSimplify.gd")

const ROUTES_DIR := "user://traffic"
const MAX_CARS := 12
const MAX_CARS_SIMPLIFIED := 24
const SRC_MINE := 0
const SRC_AUTO := 1
const SRC_BOTH := 2
const COL_OFF := 0
const COL_NEAR := 1

# ---- settings (persisted in the [traffic] section of the settings file)
var enabled := false
var source := SRC_BOTH
var density := 6
var collisions := COL_NEAR
var zone_radius := 60.0
var speed_kmh := 60.0
var include_tracks := false
var use_mods := false
var headlights := true   # cars switch headlights on at dusk / night
var simplified := false  # exterior-only stripped models + tinted glass + LOD proxy + up to 24 highway cars

var main: Node
var sim: Node
var audio: Node   # TrafficAudio

# ---- network
## edge: {pts: PackedVector3Array, cum: PackedFloat32Array, len, vmax: PackedFloat32Array,
##        a, b, two_way, lane, src ("auto" / "rec"), route}
var _edges: Array = []
var _node_pos: Array = []          # node id -> Vector3
var _node_edges: Array = []        # node id -> Array of [edge, end] (end 0 = a, 1 = b)
var _auto_roads: Array = []        # last scan result (dictionaries from C++)
var _scan_center := Vector3.INF
var _scan_task := -1
var _scan_again := false
var _scan_result: Array = []
var _scan_mutex := Mutex.new()
var _scan_done := false
var _routes: Array = []            # recorded routes of this map: {file, name, enabled, two_way, loop, points}

# ---- cars
## car: {actor, slot, e, dir, u, v, lane, lane_t, pass, wb, front, rear, half_w, x, z, yaw,
##       state, wreck_t, wait_t, unseen_t, ne, ndir, pe, pdir, frozen, ref_xf, drv, entry}
var _cars: Array = []
var _rng := RandomNumberGenerator.new()
var _map_id := ""
var _pending_spawns := 0
var _spawn_cool := 0.0
var _player_prev: Dictionary = {}  # actor idx -> Vector3 (velocity estimate)
var _status := ""
const LIGHTING := preload("res://scripts/LightingController.gd")
var use_proxies := true
var debug_force_proxy := false   # tests: simplified model even up close
var _proxy = preload("res://scripts/main/TrafficProxy.gd").new()
var _lamp_frame := 0
var _lights_t := 0.0

# ---- traffic initialization overlay (prevents gameplay hitching while spawning up to 24 cars)
var _init_overlay: PanelContainer = null
var _init_lbl: Label = null
var _init_bar: ProgressBar = null
var _init_active := false
var _init_target := 0
var _init_timer := 0.0
var _init_was_paused := false

# ---- recording
var recording := false
var rec_points: Array = []         # [Vector3, speed m/s]
var rec_length := 0.0
var _rec_last := Vector3.INF

const NONE := -100
const STATE_DRIVE := 0
const STATE_WRECK := 1


func setup(m: Node) -> void:
	main = m
	sim = m.sim_node
	name = "TrafficManager"
	_rng.randomize()
	audio = preload("res://scripts/main/TrafficAudio.gd").new()
	add_child(audio)
	audio.setup(m)


# ------------------------------------------------------------------------------- settings

func max_cars() -> int:
	return MAX_CARS_SIMPLIFIED if simplified else MAX_CARS


func load_cfg(cfg: ConfigFile) -> void:
	enabled = bool(cfg.get_value("traffic", "enabled", false))
	source = clampi(int(cfg.get_value("traffic", "source", SRC_BOTH)), 0, 2)
	simplified = bool(cfg.get_value("traffic", "simplified", false))
	density = clampi(int(cfg.get_value("traffic", "density", 6)), 1, max_cars())
	collisions = clampi(int(cfg.get_value("traffic", "collisions", COL_NEAR)), 0, 1)
	zone_radius = clampf(float(cfg.get_value("traffic", "zone_radius", 60.0)), 20.0, 200.0)
	speed_kmh = clampf(float(cfg.get_value("traffic", "speed_kmh", 60.0)), 20.0, 130.0)
	include_tracks = bool(cfg.get_value("traffic", "include_tracks", false))
	use_mods = bool(cfg.get_value("traffic", "use_mods", false))
	headlights = bool(cfg.get_value("traffic", "headlights", true))


func save_cfg(cfg: ConfigFile) -> void:
	cfg.set_value("traffic", "enabled", enabled)
	cfg.set_value("traffic", "source", source)
	cfg.set_value("traffic", "simplified", simplified)
	cfg.set_value("traffic", "density", density)
	cfg.set_value("traffic", "collisions", collisions)
	cfg.set_value("traffic", "zone_radius", zone_radius)
	cfg.set_value("traffic", "speed_kmh", speed_kmh)
	cfg.set_value("traffic", "include_tracks", include_tracks)
	cfg.set_value("traffic", "use_mods", use_mods)
	cfg.set_value("traffic", "headlights", headlights)


func save_settings() -> void:
	main._save_persistent_settings()


func set_enabled(on: bool) -> void:
	if on == enabled:
		return
	enabled = on
	save_settings()
	if on:
		_load_fixed_loops()
		_rebuild_network()
		_request_scan(true)
		_pending_spawns = _target_count()
		_begin_init_overlay(_pending_spawns)
	else:
		_finish_init_overlay()
		clear_cars()
	routes_changed.emit()


func set_source(v: int) -> void:
	source = clampi(v, 0, 2)
	save_settings()
	_rebuild_network()
	if source != SRC_MINE:
		_request_scan(true)
	_reproject_cars()
	routes_changed.emit()


func set_density(v: int) -> void:
	density = clampi(v, 1, max_cars())
	save_settings()
	if enabled:
		var want := _target_count()
		if _cars.size() > want:
			_trim_cars(want)
		_pending_spawns = maxi(0, want - _cars.size())


func set_simplified(on: bool) -> void:
	if on == simplified:
		return
	simplified = on
	if not simplified and density > MAX_CARS:
		density = MAX_CARS
	save_settings()
	if enabled:
		clear_cars()
		_pending_spawns = _target_count()
		_begin_init_overlay(_pending_spawns)
	routes_changed.emit()
	if main != null and main.has_method("_refresh_settings_labels"):
		main._refresh_settings_labels()


func set_collisions(v: int) -> void:
	collisions = clampi(v, 0, 1)
	save_settings()


func set_zone_radius(v: float) -> void:
	zone_radius = clampf(v, 20.0, 200.0)
	save_settings()


func set_speed(v: float) -> void:
	speed_kmh = clampf(v, 20.0, 130.0)
	save_settings()
	_rebuild_network()
	_reproject_cars()


func set_include_tracks(on: bool) -> void:
	include_tracks = on
	save_settings()
	if source != SRC_MINE:
		_request_scan(true)


func set_use_mods(on: bool) -> void:
	use_mods = on
	save_settings()
	if enabled:
		clear_cars()
		_pending_spawns = _target_count()


func set_headlights(on: bool) -> void:
	headlights = on
	save_settings()
	_update_headlights()


# ------------------------------------------------------------------------------- map life

## Called before the world is rebuilt for another map: the actors go away with it.
func on_map_unloading() -> void:
	_finish_init_overlay()
	_fixed_loops.clear()
	_loop_cells.clear()
	discard_scan()
	clear_cars()
	_edges.clear()
	_node_pos.clear()
	_node_edges.clear()
	_auto_roads.clear()
	_scan_center = Vector3.INF
	_player_prev.clear()
	if recording or not rec_points.is_empty():
		cancel_recording()


func on_map_loaded() -> void:
	_finish_init_overlay()
	_map_id = _current_map_id()
	_load_routes()
	_load_fixed_loops()
	_cars.clear()
	_auto_roads.clear()
	_scan_center = Vector3.INF
	if not enabled or _in_mp():
		_rebuild_network()
		return
	# The loading screen still covers the world: scan right here and fill the pool.
	if source != SRC_MINE and _fixed_loops.is_empty():
		_auto_roads = _scan_now(_focus_pos())
		_scan_center = _focus_pos()
	_rebuild_network()
	var want := _target_count()
	for i in want:
		if not _spawn_one(true):
			break
	_pending_spawns = maxi(0, want - _cars.size())


func status_text() -> String:
	return _status


func car_count() -> int:
	return _cars.size()


func is_busy() -> bool:
	return _scan_task >= 0


func edge_count() -> int:
	return _edges.size()


func auto_road_count() -> int:
	return _fixed_loops.size() if not _fixed_loops.is_empty() else _auto_roads.size()


## Removes every traffic actor (highest index first, so player cars keep their indices).
func clear_cars() -> void:
	var seen := {}
	var idxs: Array = []
	var n_sim := int(sim.get_vehicle_count()) if sim != null else 0
	for c in _cars:
		var ai := int(c.get("actor", -1))
		if ai >= 0 and ai < n_sim and not seen.has(ai):
			seen[ai] = true
			idxs.append(ai)
	# Also sweep any traffic actors left in C++ world (defensive against desync).
	for i in range(n_sim):
		if not seen.has(i) and sim.is_actor_traffic(i):
			seen[i] = true
			idxs.append(i)
	idxs.sort()
	idxs.reverse()
	for ai in idxs:
		_remove_actor(ai)
	_cars.clear()
	_pending_spawns = 0
	if sim != null:
		sim.pop_traffic_wake_events()
	if audio != null:
		audio.silence()
	if main != null and main.has_method("_update_vehicle_lod_visibility"):
		main._update_vehicle_lod_visibility()


## The player's own vehicle list changes (spawn / remove): traffic goes and comes back after.
func suspend() -> int:
	var n := _cars.size()
	clear_cars()
	return n


func resume(n: int = -1) -> void:
	if enabled and not _in_mp():
		_pending_spawns = maxi(0, (_target_count() if n < 0 else mini(n, _target_count())) - _cars.size())
		_spawn_cool = 0.5


## Actor indices shift when a vehicle before them is removed: find the traffic ones again (the
## order never changes).
func reindex() -> void:
	var idxs: Array = []
	for i in int(sim.get_vehicle_count()):
		if sim.is_actor_traffic(i):
			idxs.append(i)
	if idxs.size() != _cars.size():
		_cars = _cars.slice(0, mini(_cars.size(), idxs.size()))
	for k in _cars.size():
		_cars[k]["actor"] = idxs[k]


func is_traffic_actor(ai: int) -> bool:
	for c in _cars:
		if int(c["actor"]) == ai:
			return true
	return false


# ------------------------------------------------------------------------------- per frame

func tick(delta: float) -> void:
	if sim == null:
		return
	if recording and main.app_state == main.AppState.PLAYING and not main.move_vehicle_mode and not sim.is_paused():
		_record_tick()
	_poll_scan()
	if _init_active:
		_tick_init_overlay(delta)
		return
	if not enabled or _cars.is_empty() and _pending_spawns <= 0:
		audio.silence()
		return
	if _in_mp():
		if not _cars.is_empty():
			clear_cars()
		return
	if main.app_state != main.AppState.PLAYING or bool(sim.is_paused()):
		audio.silence()
		return
	var dt := minf(delta, 0.05) * float(main.time_scale)
	var focus := _focus_pos()
	if source != SRC_MINE and _scan_center != Vector3.INF and Vector2(focus.x - _scan_center.x, focus.z - _scan_center.z).length() > _scan_radius() * 0.45:
		_request_scan(false)

	_handle_wakes()
	var obstacles := _gather_obstacles(dt)
	var batch := PackedFloat32Array()
	var batch_cars: Array = []
	var cam: Camera3D = main.camera
	for c in _cars:
		var ai := int(c["actor"])
		var pos := Vector3(float(c["x"]), float(c["y"]), float(c["z"]))
		var d_focus := Vector2(pos.x - focus.x, pos.z - focus.z).length()
		var seen := _in_view(cam, pos, d_focus)
		c["unseen_t"] = 0.0 if seen else float(c["unseen_t"]) + delta
		# Collision zone: only cars near the player can be touched.
		var ghost := collisions == COL_OFF or d_focus > zone_radius
		if ghost != bool(c["ghost"]):
			c["ghost"] = ghost
			sim.traffic_set_ghost(ai, ghost)
		if int(c["state"]) == STATE_WRECK:
			c["wreck_t"] = float(c["wreck_t"]) + delta
			var wp: Vector3 = sim.get_vehicle_position_for(ai)
			c["x"] = wp.x
			c["y"] = wp.y
			c["z"] = wp.z
			if (not seen and float(c["unseen_t"]) > 2.0 and d_focus > 70.0) or d_focus > 400.0:
				_recycle(c, true)
			continue
		if _should_recycle(c, d_focus, seen):
			_recycle(c, false)
			continue
		_drive(c, dt, obstacles)
		var wheel_spd := -1.5 if float(c.get("rev", 0.0)) > 0.0 else float(c["v"])
		batch.append(float(ai))
		batch.append(float(c["x"]))
		batch.append(float(c["z"]))
		batch.append(float(c["yaw"]))
		batch.append(wheel_spd)
		batch.append(float(c["steer"]))
		batch.append(float(c["y"]))
		batch_cars.append(c)
	if not batch_cars.is_empty():
		var out: PackedFloat32Array = sim.traffic_drive_batch(batch, dt)
		for k in batch_cars.size():
			var c: Dictionary = batch_cars[k]
			var o := k * 12
			if o + 11 >= out.size():
				break
			var xf := Transform3D(Basis(Vector3(out[o], out[o + 1], out[o + 2]), Vector3(out[o + 3], out[o + 4], out[o + 5]), Vector3(out[o + 6], out[o + 7], out[o + 8])), Vector3(out[o + 9], out[o + 10], out[o + 11]))
			c["xf"] = xf
	_lights_t -= delta
	if _lights_t <= 0.0:
		_lights_t = 0.5
		_update_headlights()
	_update_visual_lod(cam, dt)
	audio.update(_cars, delta, float(main.time_scale))
	_spawn_tick(delta)


## Replay meshes already use world coordinates. Remove the rigid traffic
## transform and merged proxy before posing them, including off-screen cars.
func begin_replay() -> void:
	audio.silence()
	for c in _cars:
		var ai := int(c.actor)
		if ai < 0 or ai >= main.vehicle_slots.size():
			continue
		var slot: Dictionary = main.vehicle_slots[ai]
		if c.frozen:
			_set_frozen(c, slot, false)
		slot.root.transform = Transform3D.IDENTITY
		if c.has("xf"):
			c.ref_xf = c.xf


func end_replay() -> void:
	if not _cars.is_empty():
		_update_visual_lod(main.camera)


## Far / unseen kinematic cars skip mesh skinning: their slot root is moved rigidly instead and,
## once the merged model of their config is built, they show that (few draw calls, LODs).
## Close cars in view and wrecks keep the full model, so crashes look and deform as before.
func _update_visual_lod(cam: Camera3D, dt: float = 0.0) -> void:
	var low := int(main.gfx_preset) <= 1
	var detail_d := 35.0 if low else 60.0
	var shadow_d_full := 45.0 if low else 90.0
	var shadow_d_simp := 36.0 if low else 65.0
	var draw_d := 380.0
	var cam_p := cam.global_position
	_proxy.poll()
	_lamp_frame += 1
	for c in _cars:
		var ai := int(c["actor"])
		if ai < 0 or ai >= main.vehicle_slots.size():
			continue
		var slot: Dictionary = main.vehicle_slots[ai]
		var root: Node3D = slot.get("root", null)
		if not is_instance_valid(root):
			continue
		var is_simp := bool(c.get("simplified", false))
		var shadow_d := shadow_d_simp if is_simp else shadow_d_full
		var pos := Vector3(float(c["x"]), float(c["y"]), float(c["z"]))
		var d := cam_p.distance_to(pos)
		root.visible = d < draw_d
		var detailed := int(c["state"]) == STATE_WRECK or (not is_simp and d < detail_d and _in_view(cam, pos, d))
		if not c.has("xf") or not c.has("ref_xf") or not _skinned_once(c, slot):
			detailed = true
		elif debug_force_proxy and int(c["state"]) != STATE_WRECK:
			detailed = false
		if detailed:
			if bool(c["frozen"]):
				_set_frozen(c, slot, false)
				root.transform = Transform3D.IDENTITY
			if c.has("xf"):
				c["ref_xf"] = c["xf"]
		else:
			if not bool(c["frozen"]):
				_set_frozen(c, slot, true)
			var ref: Transform3D = c.get("ref_xf", c["xf"])
			root.transform = (c["xf"] as Transform3D) * ref.affine_inverse()
			if use_proxies and root.visible:
				var key := str(c.get("proxy_key", ""))
				if not bool(c.get("proxy", false)):
					if not _proxy.is_ready(key):
						_proxy.request(key, slot, ref.affine_inverse(), is_simp)
					elif _proxy.attach(key, slot, ref, d < shadow_d, is_simp):
						c["proxy"] = true
						if is_simp:
							_capture_rim_refs(slot)
				else:
					_proxy.set_shadow(slot, d < shadow_d)
					if is_simp and d < 60.0 and dt > 0.0:
						_spin_simplified_rims(c, slot, ref, dt)
			# Lamp lenses of rigidly moved cars: state changes only, a few cars per frame.
			if (_lamp_frame + ai) % 6 == 0:
				main._update_vehicle_lamp_emission_for(ai, slot, true)


func _capture_rim_refs(slot: Dictionary) -> void:
	if slot.has("simp_rim_refs"):
		return
	var refs: Array = []
	for rmi in slot.get("rim_instances", []):
		if is_instance_valid(rmi):
			refs.append((rmi as MeshInstance3D).transform)
		else:
			refs.append(Transform3D.IDENTITY)
	slot["simp_rim_refs"] = refs


func _spin_simplified_rims(c: Dictionary, slot: Dictionary, ref: Transform3D, dt: float) -> void:
	var rims: Array = slot.get("rim_instances", [])
	var refs: Array = slot.get("simp_rim_refs", [])
	if rims.is_empty() or refs.size() != rims.size():
		return
	var ang := fmod(float(c.get("wheel_spin", 0.0)) + (float(c["v"]) / 0.33) * dt, TAU)
	c["wheel_spin"] = ang
	var axle := ref.basis.x.normalized()
	var spin_b := Basis(axle, ang)
	for i in rims.size():
		var rmi := rims[i] as MeshInstance3D
		if is_instance_valid(rmi):
			var base_xf: Transform3D = refs[i]
			rmi.transform = Transform3D(spin_b * base_xf.basis, base_xf.origin)


## A new car's skinned parts get their meshes over its first visual updates; it is not frozen
## (or snapshotted for its simplified model) before that.
func _skinned_once(c: Dictionary, slot: Dictionary) -> bool:
	if bool(c.get("skinned", false)):
		return true
	var n := int(c.get("skin_frames", 0)) + 1
	c["skin_frames"] = n
	var ok := n > 2
	var any_mesh := false
	for arr in [slot.get("flex_instances", []), slot.get("tire_instances", [])]:
		for mi in arr:
			if is_instance_valid(mi):
				if (mi as MeshInstance3D).mesh != null:
					any_mesh = true
				elif n < 40:
					ok = false
	if not any_mesh:
		ok = false
	if ok:
		c["skinned"] = true
	return ok


func _set_frozen(c: Dictionary, slot: Dictionary, on: bool) -> void:
	var ai := int(c["actor"])
	c["frozen"] = on
	slot["traffic_frozen"] = on
	sim.set_actor_visual_frozen(ai, on)
	if on:
		main.wipers.hold(ai)
	if not on and bool(c.get("proxy", false)):
		_proxy.detach(slot)
		c["proxy"] = false
		if slot.has("simp_rim_refs"):
			var rims: Array = slot.get("rim_instances", [])
			var refs: Array = slot["simp_rim_refs"]
			for i in mini(rims.size(), refs.size()):
				if is_instance_valid(rims[i]):
					(rims[i] as MeshInstance3D).transform = refs[i]
			slot.erase("simp_rim_refs")


## Dusk and night: each car switches its headlights on at its own sun height, like real drivers.
func _update_headlights() -> void:
	var elev: float = LIGHTING.sun_elevation(float(main.time_hours))
	for c in _cars:
		var ai := int(c["actor"])
		var on_at := float(c.get("lights_at", 7.0))
		var want := elev < on_at if not bool(c.get("lights", false)) else elev < on_at + 2.0
		want = want and headlights
		if want != bool(c.get("lights", false)) or not c.has("lights"):
			c["lights"] = want
			sim.set_headlight_mode_for(ai, 1 if want else 0)


func _in_view(cam: Camera3D, pos: Vector3, dist: float) -> bool:
	if dist < 14.0:
		return true
	if cam == null:
		return true
	return cam.is_position_in_frustum(pos + Vector3(0, 1.0, 0)) or cam.is_position_in_frustum(pos + Vector3(0, 0.2, 0))


func _focus_pos() -> Vector3:
	if bool(main.is_walking):
		return main.walk_pos
	if int(sim.get_vehicle_count()) > 0:
		return sim.get_vehicle_position()
	return main.camera.global_position if main.camera != null else Vector3.ZERO


func _in_mp() -> bool:
	return main.mp_client != null and (bool(main.mp_client.in_room) or bool(main.mp_client._is_reconnecting))


func _target_count() -> int:
	var cap := 34 if simplified else 22
	var room := cap - (int(sim.get_vehicle_count()) - _cars.size())
	return clampi(mini(density, room), 0, max_cars())


# ------------------------------------------------------------------------------- driving

## Everything a car must not drive into: the player's vehicles and the other traffic cars.
func _gather_obstacles(dt: float) -> Array:
	var obs: Array = []
	var n := int(sim.get_vehicle_count())
	var traffic := {}
	for c in _cars:
		traffic[int(c["actor"])] = c
	for i in n:
		if traffic.has(i):
			var c: Dictionary = traffic[i]
			var cf := Vector3(sin(float(c["yaw"])), 0, cos(float(c["yaw"])))
			var wreck := int(c["state"]) == STATE_WRECK
			obs.append({"id": i, "pos": Vector3(float(c["x"]), float(c["y"]), float(c["z"])), "fwd": cf,
				"v": 0.0 if wreck else float(c["v"]), "half_w": float(c["half_w"]), "half_l": 0.5 * (float(c["front"]) + float(c["rear"])), "traffic": not wreck,
				"passing": int(c["pass"]) != NONE})
			continue
		var p: Vector3 = sim.get_vehicle_position_for(i)
		var prev: Vector3 = _player_prev.get(i, p)
		_player_prev[i] = p
		var vel := (p - prev) / maxf(dt, 1e-3)
		var f: Vector3 = sim.get_vehicle_direction_for(i)
		var ext: Vector3 = sim.get_vehicle_half_extents_for(i) if sim.has_method("get_vehicle_half_extents_for") else Vector3(1.1, 1.0, 2.5)
		obs.append({"id": i, "pos": p, "fwd": Vector3(f.x, 0, f.z).normalized() if Vector2(f.x, f.z).length() > 0.01 else Vector3.FORWARD,
			"v": vel.length(), "vel": vel, "half_w": clampf(ext.x, 0.85, 3.2), "half_l": clampf(ext.z, 1.5, 11.0), "traffic": false})
	if bool(main.is_walking):
		obs.append({"id": -2, "pos": main.walk_pos, "fwd": Vector3.FORWARD, "v": 0.0, "half_w": 0.5, "half_l": 0.5, "traffic": false})
	return obs


func _drive(c: Dictionary, dt: float, obstacles: Array) -> void:
	var e: Dictionary = _edges[int(c["e"])]
	var fixed := not _loop_cells.is_empty() and int(c["e"]) < _fixed_loops.size()
	var v := float(c["v"])
	var yaw := float(c["yaw"])
	var fwd := Vector3(sin(yaw), 0, cos(yaw))
	var right := Vector3(-cos(yaw), 0, sin(yaw))
	var pos := Vector3(float(c["x"]), float(c["y"]), float(c["z"]))
	var half_l := 0.5 * (float(c["front"]) + float(c["rear"]))

	# Free-road speed: limits of the road ahead (curves, junctions) within braking reach.
	var v_free := _speed_ahead(c, v) * float(c["drv"])
	# Car following (IDM) + intersection crossing yield + head-on protection against ALL vehicles.
	var gap := 1.0e9
	var lead_v := 0.0
	var lead_id := NONE
	var oncoming_near := false
	var my_id := int(c["actor"])
	var my_w := float(c["half_w"])
	for o in obstacles:
		var oid := int(o["id"])
		if oid == my_id:
			continue
		var d: Vector3 = (o["pos"] as Vector3) - pos
		if absf(d.y) > 4.0:
			continue
		var dist_sq := d.x * d.x + d.z * d.z
		if dist_sq > 75.0 * 75.0:
			continue
		var along := d.dot(fwd)
		var lat := d.dot(right)
		var of: Vector3 = o["fwd"]
		var o_w := float(o["half_w"])
		var o_l := float(o["half_l"])
		var same_dir := of.dot(fwd)
		var is_tr := bool(o["traffic"])
		# Effective obstacle half-width/half-length projected onto our axes (accurate when angled/crossing!)
		var abs_cos := absf(same_dir)
		var abs_sin := sqrt(maxf(0.0, 1.0 - abs_cos * abs_cos))
		var o_eff_l := o_l * abs_cos + o_w * abs_sin
		var o_eff_w := o_w * abs_cos + o_l * abs_sin
		var reach := my_w + o_eff_w + 0.48
		if along < -(half_l + o_eff_l + 0.5) or along > 70.0:
			continue

		# 1. Head-on oncoming traffic: keep right on narrow roads; NEVER phase through if laterally overlapping!
		if is_tr and same_dir < -0.35:
			if absf(lat) < 3.4 and along > -2.0 and along < 38.0:
				oncoming_near = true
			var we_pass := int(c["pass"]) != NONE
			var they_pass := bool(o.get("passing", false))
			var direct_conflict := absf(lat) < (my_w + o_w + 0.25) and along > -half_l and along < 36.0
			if direct_conflict or ((we_pass or they_pass) and absf(lat) < reach and along < 45.0):
				var g_on := along - half_l - o_eff_l
				if we_pass and bool(c.get("committed", false)) and g_on > 3.5:
					continue
				# On narrow head-on roads, higher-ID car (or passing car) yields smoothly so they don't deadlock or clip.
				if we_pass or they_pass or my_id > oid or g_on < 4.5:
					if g_on < gap:
						gap = g_on
						lead_v = 0.0
						lead_id = oid
			continue

		# 2. Predictive crossing & intersection conflict check for ALL vehicles (traffic AND player!)
		var ovel: Vector3 = o.get("vel", of * float(o["v"])) if not is_tr else of * float(o["v"])
		if same_dir < 0.72 and along > -half_l - o_eff_l and dist_sq < 38.0 * 38.0:
			# Check immediate occupancy + future trajectory intersection over next 2.6 s
			var v_probe := maxf(v, 3.0)
			var conflict := false
			var conflict_along := along
			var best_t := 0.0
			for ti in range(9):
				var t := float(ti) * 0.32
				var my_p := pos + fwd * (v_probe * t)
				var ot_p: Vector3 = (o["pos"] as Vector3) + ovel * t
				var rel := ot_p - my_p
				var r_a := rel.dot(fwd)
				var r_l := absf(rel.dot(right))
				if r_l < (my_w + o_eff_w + 0.55) and absf(r_a) < (half_l + o_eff_l + 0.9):
					conflict = true
					best_t = t
					conflict_along = v_probe * t + r_a
					break
			if conflict:
				var d_me := maxf(0.0, conflict_along)
				var d_o := ovel.length() * best_t
				# Yield if: player/non-traffic, OR other car is closer to conflict point, OR right-of-way (помеха справа), OR lower ID tie-break
				var must_yield := (not is_tr) or (d_o + 1.8 < d_me) or (absf(d_o - d_me) <= 1.8 and (lat > 0.6 or (absf(lat) <= 0.6 and oid < my_id)))
				if must_yield:
					var g_cross := maxf(0.05, d_me - half_l - o_eff_l - 1.4)
					if g_cross < gap:
						gap = g_cross
						lead_v = 0.0
						lead_id = oid
					continue

		# 3. Sideways non-overlapping check (and player pulling into our lane)
		if absf(lat) > reach:
			if is_tr or ovel.length() < 2.0:
				continue
			for t in [0.8, 1.6]:
				var dp: Vector3 = d + ovel * t - fwd * (v * t)
				var a_rel := dp.dot(fwd)
				if absf(dp.dot(right)) < reach and a_rel > -half_l - o_eff_l and a_rel < 35.0:
					var gp := maxf(0.3, along - half_l - o_eff_l)
					if gp < gap:
						gap = gp
						lead_v = 0.0
						lead_id = oid
					break
			continue

		# 4. Overtaking: ONLY ignore the passed obstacle once we have ACTUALLY cleared it laterally!
		if int(c["pass"]) == oid and absf(lat) >= my_w + o_eff_w + 0.25:
			continue
		var g := along - half_l - o_eff_l
		if g < gap:
			gap = g
			lead_v = float(o["v"]) * maxf(0.0, same_dir) if is_tr else maxf(0.0, ovel.dot(fwd))
			lead_id = oid

	var acc := _idm(v, v_free, gap, lead_v)
	var v_old := v
	v = clampf(v + acc * dt, 0.0, maxf(v_free, 0.0) + 0.5)
	if gap < 0.75:
		v = 0.0
	if dt > 0.0:
		c["acc"] = lerpf(float(c.get("acc", 0.0)), (v - v_old) / dt, minf(1.0, dt * 4.0))
	# The player stands in the way: a short honk now and then.
	c["honk_t"] = maxf(0.0, float(c.get("honk_t", 0.0)) - dt)
	var lead_is_player := lead_id != NONE and not is_traffic_actor(lead_id)
	if lead_is_player and v < 0.5 and gap < 15.0 and float(c["wait_t"]) > 1.5 and float(c["honk_t"]) <= 0.0:
		audio.honk(c)
		main.replay.record_sound(&"honk", c.actor)
		c["honk_t"] = _rng.randf_range(6.0, 10.0)

	# Stuck behind something that does not move (a wreck, a parked car, a trailer, the player): go round cleanly!
	var rev := float(c.get("rev", 0.0))
	if rev > 0.0:
		# Backing up to get room to swing out: stop if something is behind.
		if not _behind_clear(c, pos, fwd, right, obstacles):
			rev = 0.0
		v = 0.0
	elif v < 0.4 and gap < 13.0 and lead_v < 0.35 and lead_id != NONE and int(c["pass"]) == NONE:
		c["wait_t"] = float(c["wait_t"]) + dt
		if not fixed and float(c["wait_t"]) > 3.2:
			var lead_hl := float(_obstacle_half_l(obstacles, lead_id))
			var need := gap + half_l * 2.0 + lead_hl * 2.0 + 7.5
			var pass_off := clampf(my_w + _obstacle_half_w(obstacles, lead_id) + 1.55, 3.4, 4.6)
			var side := 0
			var blocked_by_traffic := false
			for sd in [-1, 1]:
				if not _side_clear(pos, fwd, right, float(sd) * pass_off, need, float(c["y"])):
					continue
				if not _corridor_clear(c, pos, fwd, right, float(sd) * pass_off, need, obstacles, lead_id):
					blocked_by_traffic = true
					continue
				side = sd
				break
			var tries := int(c.get("tries", 0))
			# Always back up if too close to swing out cleanly without clipping the bumper/trailer corner!
			if side != 0 and gap < 4.8 and tries < 2 and _behind_clear(c, pos, fwd, right, obstacles):
				rev = clampf(5.5 - gap, 2.2, 5.5)
				c["tries"] = tries + 1
				c["wait_t"] = 2.4
			elif side != 0 and gap >= 3.2:
				c["pass"] = lead_id
				c["pass_t"] = 0.0
				c["pass_side"] = side
				c["pass_off"] = pass_off
				c["committed"] = false
				c["yield_t"] = 0.0
			elif not blocked_by_traffic and tries < 2 and gap < 6.5 and _behind_clear(c, pos, fwd, right, obstacles):
				rev = 5.0
				c["tries"] = tries + 1
				c["wait_t"] = 1.8
			else:
				c["wait_t"] = 1.5 if blocked_by_traffic else 2.0
				# Deadlock breaker: if completely boxed in for > 12 s out of view, mark dead_t for clean recycle
				if float(c.get("stuck_t", 0.0)) > 12.0:
					c["dead_t"] = float(c.get("dead_t", 0.0)) + dt * 2.0
	elif int(c["pass"]) == NONE:
		c["wait_t"] = 0.0
		if v > 2.0:
			c["tries"] = 0
	c["stuck_t"] = (float(c.get("stuck_t", 0.0)) + dt) if v < 0.25 else 0.0
	if rev > 0.0:
		var back := minf(rev, 1.8 * dt)
		var u0 := float(c["u"])
		c["u"] = maxf(0.0, u0 - back)
		rev = 0.0 if u0 - back <= 0.0 else rev - back
	c["rev"] = rev
	if int(c["pass"]) != NONE:
		c["pass_t"] = float(c.get("pass_t", 0.0)) + dt
		var still_beside := false
		var cleared_lat := false
		for o in obstacles:
			if int(o["id"]) == int(c["pass"]):
				var d2: Vector3 = (o["pos"] as Vector3) - pos
				var along2 := d2.dot(fwd)
				var lat2 := absf(d2.dot(right))
				still_beside = along2 > -half_l - float(o["half_l"]) - 3.5
				cleared_lat = lat2 >= my_w + float(o["half_w"]) + 0.30
				if along2 < half_l + float(o["half_l"]) + 1.0:
					c["committed"] = true
		if not still_beside or float(c["pass_t"]) > 22.0:
			c["pass"] = NONE
		elif cleared_lat and gap > 6.0:
			v = minf(maxf(v, 3.0), 5.0)
		elif not cleared_lat and gap > 1.8:
			# Swing out smoothly at low creep speed while lane offset shifts; NEVER ram straight into the obstacle!
			v = minf(maxf(v, 1.6), 2.4)
		else:
			c["yield_t"] = float(c.get("yield_t", 0.0)) + dt
			if float(c["yield_t"]) > 1.8 and not bool(c.get("committed", false)):
				c["pass"] = NONE
				c["wait_t"] = 1.5

	# Hard 2D anti-overlap emergency bumper guard: NEVER let kinematic traffic clip into another car or trailer!
	if v > 0.0:
		var step_d := v * dt + 0.45
		var p_next := pos + fwd * step_d
		for o in obstacles:
			var oid := int(o["id"])
			if oid == my_id:
				continue
			var op: Vector3 = o["pos"]
			if absf(op.y - pos.y) > 3.5:
				continue
			var rel_now := op - pos
			if rel_now.x * rel_now.x + rel_now.z * rel_now.z > 14.0 * 14.0:
				continue
			var rel_next := p_next - op
			# Only block if moving forward actually brings us closer to the obstacle
			if rel_next.x * rel_next.x + rel_next.z * rel_next.z >= rel_now.x * rel_now.x + rel_now.z * rel_now.z:
				continue
			var of2: Vector3 = o["fwd"]
			var or2 := Vector3(-of2.z, 0, of2.x)
			var loc_a := absf(rel_next.dot(of2))
			var loc_l := absf(rel_next.dot(or2))
			var pad_a := float(o["half_l"]) + half_l * 0.85 + 0.30
			var pad_l := float(o["half_w"]) + my_w * 0.85 + 0.25
			if loc_a < pad_a and loc_l < pad_l:
				v = 0.0
				break

	# Lane: right of travel direction; only shift laterally while actually moving (no stationary crab-sliding!).
	var lane_t := float(c["lane_t"])
	if int(c["pass"]) != NONE:
		lane_t += float(c.get("pass_off", 3.6)) * float(c.get("pass_side", -1))
	elif oncoming_near:
		lane_t += 1.25
	if fixed:
		c["lane"] = 0.0
	else:
		var move_spd := v if v > 0.1 else (1.8 if rev > 0.0 else 0.0)
		if move_spd > 0.05:
			var lat_rate := clampf(1.2 + move_spd * 0.42, 1.2, 3.2)
			c["lane"] = lerpf(float(c["lane"]), lane_t, minf(1.0, dt * lat_rate))
	c["v"] = v

	# Advance along the path; continue onto the next edge at its end.
	var u := float(c["u"]) + v * dt
	var guard := 0
	while u > float(e["len"]) and guard < 4:
		guard += 1
		u -= float(e["len"])
		if not _advance_edge(c):
			u = float(e["len"])
			c["v"] = 0.0
			c["dead_t"] = float(c.get("dead_t", 0.0)) + dt
			break
		e = _edges[int(c["e"])]
	if int(c["ne"]) < 0 and float(e["len"]) - u <= 3.0 and v < 0.25:
		c["dead_t"] = float(c.get("dead_t", 0.0)) + dt
	c["u"] = u
	_place(c, dt)


## Can a car drive `offset` metres to the side over the next `length` metres? Samples
## across the car width so fences and walls are seen; heights are compared with the road
## itself (works on bridges) rather than with the terrain.
func _side_clear(pos: Vector3, fwd: Vector3, right: Vector3, offset: float, length: float, y0: float) -> bool:
	var water: float = float(sim.get_water_level()) if sim.has_water() else -1.0e6
	var k := 1.5
	var last_y := y0
	while k <= length:
		var swing := clampf(k / 6.0, 0.35, 1.0)
		var mid_y := last_y
		for w in [-0.9, 0.0, 0.9]:
			var p: Vector3 = pos + fwd * k + right * (offset * swing + float(w))
			var surf := float(sim.get_surface_height_at(p.x, p.z))
			if surf < water + 0.3 or surf - last_y > 0.5 or surf - last_y < -1.0:
				return false
			if float(w) == 0.0:
				mid_y = surf
		last_y = mid_y
		k += 1.5
	return true


## No car (oncoming, parked or slower) in the overtaking corridor for the whole pass.
func _corridor_clear(c: Dictionary, pos: Vector3, fwd: Vector3, right: Vector3, offset: float, length: float, obstacles: Array, lead_id: int) -> bool:
	var half_l := 0.5 * (float(c["front"]) + float(c["rear"]))
	var t_pass := length / 3.8 + 1.0
	for o in obstacles:
		var oid := int(o["id"])
		if oid == int(c["actor"]) or oid == lead_id:
			continue
		var d: Vector3 = (o["pos"] as Vector3) - pos
		var along := d.dot(fwd)
		var lat := d.dot(right)
		var lo := minf(0.0, offset) - float(c["half_w"]) - float(o["half_w"]) - 0.6
		var hi := maxf(0.0, offset) + float(c["half_w"]) + float(o["half_w"]) + 0.6
		if lat < lo or lat > hi:
			continue
		var ov: float = float(o["v"])
		var toward := (o["fwd"] as Vector3).dot(fwd) < -0.3
		if not bool(o["traffic"]):
			var vel: Vector3 = o.get("vel", Vector3.ZERO)
			toward = vel.dot(fwd) < -1.0
			ov = vel.length()
		var reach := length + (ov * t_pass if toward else 0.0)
		if along > -half_l - float(o["half_l"]) and along < reach:
			return false
	return true


## Nothing within a few metres behind the car.
func _behind_clear(c: Dictionary, pos: Vector3, fwd: Vector3, right: Vector3, obstacles: Array) -> bool:
	var half_l := 0.5 * (float(c["front"]) + float(c["rear"]))
	for o in obstacles:
		if int(o["id"]) == int(c["actor"]):
			continue
		var d: Vector3 = (o["pos"] as Vector3) - pos
		var along := d.dot(fwd)
		if along < 0.0 and along > -half_l - float(o["half_l"]) - 6.0 and absf(d.dot(right)) < float(c["half_w"]) + float(o["half_w"]) + 0.5:
			return false
	var back := pos - fwd * (half_l + 2.0)
	var surf := float(sim.get_surface_height_at(back.x, back.z))
	return absf(surf - pos.y) < 0.8


func _obstacle_half_l(obstacles: Array, oid: int) -> float:
	for o in obstacles:
		if int(o["id"]) == oid:
			return float(o["half_l"])
	return 2.5


func _obstacle_half_w(obstacles: Array, oid: int) -> float:
	for o in obstacles:
		if int(o["id"]) == oid:
			return float(o["half_w"])
	return 1.1


## Intelligent driver model acceleration.
func _idm(v: float, v0: float, gap: float, lead_v: float) -> float:
	const A := 1.7
	const B := 2.6
	const S0 := 2.5
	const T := 1.3
	v0 = maxf(v0, 0.1)
	var free := 1.0 - pow(v / v0, 4.0)
	if gap > 1.0e8:
		return clampf(A * free, -6.0, A)
	var s_star := S0 + maxf(0.0, v * T + v * (v - lead_v) / (2.0 * sqrt(A * B)))
	var inter := s_star / maxf(gap, 0.3)
	return clampf(A * (free - inter * inter), -8.0, A)


## Lowest speed the road ahead allows within braking distance (curves, the end of a dead end).
func _speed_ahead(c: Dictionary, v: float) -> float:
	const BRAKE := 2.2
	var reach := v * v / (2.0 * BRAKE) + 12.0
	var best := 1.0e9
	var e: Dictionary = _edges[int(c["e"])]
	var u := float(c["u"])
	var vmax: PackedFloat32Array = e["vmax"]
	var n := vmax.size()
	var step := float(e["len"]) / float(maxi(1, n - 1))
	var dir := int(c["dir"])
	# Current edge.
	var d0 := 0.0
	var i0 := clampi(int(u / maxf(step, 0.01)), 0, n - 1)
	var k := i0
	while k < n and d0 <= reach:
		var vi := vmax[k if dir > 0 else n - 1 - k]
		best = minf(best, sqrt(vi * vi + 2.0 * BRAKE * maxf(0.0, d0)))
		k += 1
		d0 += step
	var left := float(e["len"]) - u
	if left < reach:
		var ne := int(c["ne"])
		if ne < 0:
			best = minf(best, sqrt(2.0 * BRAKE * maxf(0.0, left - 2.0)))   # dead end: stop before it
		else:
			var turn := absf(float(c.get("turn", 0.0)))
			if turn > 0.25:
				var v_turn := sqrt(3.0 * 10.0 / turn)
				best = minf(best, sqrt(v_turn * v_turn + 2.0 * BRAKE * maxf(0.0, left)))
			var e2: Dictionary = _edges[ne]
			var vm2: PackedFloat32Array = e2["vmax"]
			var n2 := vm2.size()
			var step2 := float(e2["len"]) / float(maxi(1, n2 - 1))
			var d2 := left
			var j := 0
			while j < n2 and d2 <= reach:
				var vj := vm2[j if int(c["ndir"]) > 0 else n2 - 1 - j]
				best = minf(best, sqrt(vj * vj + 2.0 * BRAKE * d2))
				j += 1
				d2 += step2
	return best


## Pose from the path: axles on smooth C1/Bezier path with realistic yaw-rate & lateral damping (zero jitter!).
func _place(c: Dictionary, dt: float = 0.0) -> void:
	var half_wb := 0.5 * float(c["wb"])
	var lane := float(c["lane"])
	var fr := _path_point(c, half_wb, lane)
	var rr := _path_point(c, -half_wb, lane)
	var mid := (fr + rr) * 0.5
	var dx := fr.x - rr.x
	var dz := fr.z - rr.z
	var target_yaw := atan2(dx, dz) if dx * dx + dz * dz > 1e-4 else float(c["yaw"])
	var ahead := _path_point(c, half_wb + 2.8, lane)
	var steer := wrapf(atan2(ahead.x - fr.x, ahead.z - fr.z) - target_yaw, -PI, PI)
	if dt <= 0.0 or not bool(c.get("placed", false)):
		c["x"] = mid.x
		c["y"] = mid.y
		c["z"] = mid.z
		c["yaw"] = target_yaw
		c["steer"] = clampf(steer * 1.4, -0.58, 0.58)
		c["placed"] = true
		return
	var v := float(c["v"])
	var rev_spd := 1.8 if float(c.get("rev", 0.0)) > 0.0 else 0.0
	var spd := maxf(v, rev_spd)
	# Smooth position tracking: eliminates sudden sideways teleports on edge switches / reprojection
	var k_pos := minf(1.0, 1.0 - exp(-dt * clampf(9.0 + spd * 0.35, 9.0, 18.0)))
	var cur_x := float(c["x"])
	var cur_z := float(c["z"])
	var dist_err := Vector2(mid.x - cur_x, mid.z - cur_z).length()
	if dist_err > 12.0:
		c["x"] = mid.x
		c["z"] = mid.z
	else:
		c["x"] = lerpf(cur_x, mid.x, k_pos)
		c["z"] = lerpf(cur_z, mid.z, k_pos)
	c["y"] = mid.y
	# Realistic bicycle-model yaw-rate limit so corners never snap instantaneously!
	var cur_yaw := float(c["yaw"])
	var dyaw := wrapf(target_yaw - cur_yaw, -PI, PI)
	var max_rate := maxf(0.85, (spd / maxf(float(c["wb"]), 1.8)) * 1.45 + 0.55)
	var max_step := max_rate * dt
	var k_yaw := minf(1.0, 1.0 - exp(-dt * clampf(6.5 + spd * 0.35, 6.5, 13.0)))
	c["yaw"] = wrapf(cur_yaw + clampf(dyaw * k_yaw, -max_step, max_step), -PI, PI)
	var k_st := minf(1.0, 1.0 - exp(-dt * 9.0))
	c["steer"] = lerpf(float(c["steer"]), clampf(steer * 1.45, -0.58, 0.58), k_st)


## Raw edge sample at arc offset `u_on_e` along edge `e` in direction `dir`, offset `lane` metres right.
func _raw_edge_point(e: int, dir: int, u_on_e: float, lane: float) -> Vector3:
	var ed: Dictionary = _edges[e]
	var length := float(ed["len"])
	var u := clampf(u_on_e, 0.0, length)
	var s := u if dir > 0 else length - u
	var r := _sample(ed, s)
	var p: Vector3 = r[0]
	var t: Vector3 = r[1] * float(dir)
	return p + Vector3(-t.z, 0, t.x) * lane


## Smooth quadratic Bezier corner arc across a junction between edge e0 -> e1.
func _corner_bezier(e0: int, dir0: int, lane0: float, e1: int, dir1: int, lane1: float, radius: float, tau: float) -> Vector3:
	var ed0: Dictionary = _edges[e0]
	var len0 := float(ed0["len"])
	var p0 := _raw_edge_point(e0, dir0, maxf(0.0, len0 - radius), lane0)
	var p2 := _raw_edge_point(e1, dir1, minf(float(_edges[e1]["len"]), radius), lane1)
	var s0 := maxf(0.0, len0 - radius) if dir0 > 0 else minf(len0, radius)
	var t0: Vector3 = (_sample(ed0, s0)[1] as Vector3) * float(dir0)
	var ed1: Dictionary = _edges[e1]
	var s1 := minf(float(ed1["len"]), radius) if dir1 > 0 else maxf(0.0, float(ed1["len"]) - radius)
	var t1: Vector3 = (_sample(ed1, s1)[1] as Vector3) * float(dir1)
	# Corner control point P1: projected intersection along entry/exit tangents, safely clamped near junction.
	var mid_ctrl := (p0 + t0 * radius + (p2 - t1 * radius)) * 0.5
	var node_anchor := (_raw_edge_point(e0, dir0, len0, lane0) + _raw_edge_point(e1, dir1, 0.0, lane1)) * 0.5
	var off := mid_ctrl - node_anchor
	var max_off := radius * 0.85
	if off.length() > max_off:
		mid_ctrl = node_anchor + off.normalized() * max_off
	var om := 1.0 - tau
	return p0 * (om * om) + mid_ctrl * (2.0 * om * tau) + p2 * (tau * tau)


## A point `du` metres ahead (or behind) of the car centre on its path, `lane` metres right of it.
## Uses smooth quadratic Bezier fillets across junctions so turns are curved instead of 90-degree snaps!
func _path_point(c: Dictionary, du: float, lane: float) -> Vector3:
	var e := int(c["e"])
	var dir := int(c["dir"])
	var u := float(c["u"]) + du
	var ed: Dictionary = _edges[e]
	var length := float(ed["len"])
	var ne := int(c["ne"])
	var pe := int(c["pe"])
	var is_fixed := not _loop_cells.is_empty() and e < _fixed_loops.size()

	# Smooth Bezier corner transition exiting edge `e` into `ne` (handles u in [length - r, length + r])
	if not is_fixed and ne >= 0 and ne != e and absf(float(c.get("turn", 0.0))) > 0.14:
		var ed_n: Dictionary = _edges[ne]
		var r_out := clampf(minf(length, float(ed_n["len"])) * 0.35, 2.8, 7.2)
		if u >= length - r_out and u <= length + r_out:
			var tau := clampf((u - (length - r_out)) / maxf(2.0 * r_out, 0.1), 0.0, 1.0)
			var n_lane := float(ed_n["lane"]) if int(c["pass"]) == NONE else lane
			return _corner_bezier(e, dir, lane, ne, int(c["ndir"]), n_lane, r_out, tau)

	# Smooth Bezier corner transition entering edge `e` from `pe` (handles u in [-r, r])
	if not is_fixed and pe >= 0 and pe != e and absf(float(c.get("p_turn", 0.0))) > 0.14:
		var ed_p: Dictionary = _edges[pe]
		var r_in := clampf(minf(length, float(ed_p["len"])) * 0.35, 2.8, 7.2)
		if u >= -r_in and u <= r_in:
			var tau := clampf((u + r_in) / maxf(2.0 * r_in, 0.1), 0.0, 1.0)
			var p_lane := float(c.get("p_lane", lane))
			return _corner_bezier(pe, int(c["pdir"]), p_lane, e, dir, lane, r_in, tau)

	if u > length and ne >= 0:
		u -= length
		e = ne
		dir = int(c["ndir"])
		ed = _edges[e]
		length = float(ed["len"])
	elif u < 0.0 and pe >= 0:
		var ed_prev: Dictionary = _edges[pe]
		u += float(ed_prev["len"])
		e = pe
		dir = int(c["pdir"])
		ed = ed_prev
		length = float(ed["len"])
	return _raw_edge_point(e, dir, u, lane)


## [position, smooth C1 unit horizontal tangent (edge direction)] at arc length s.
func _sample(ed: Dictionary, s: float) -> Array:
	var pts: PackedVector3Array = ed["pts"]
	var cum: PackedFloat32Array = ed["cum"]
	var n := pts.size()
	var i := clampi(cum.bsearch(s) - 1, 0, n - 2)
	var seg := maxf(cum[i + 1] - cum[i], 1e-4)
	var f := clampf((s - cum[i]) / seg, 0.0, 1.0)
	var a := pts[i]
	var b := pts[i + 1]
	var pos := a.lerp(b, f)
	var tans: PackedVector3Array = ed.get("tans", PackedVector3Array())
	if tans.size() == n:
		var t := tans[i].lerp(tans[i + 1], f)
		t = t.normalized() if t.length_squared() > 1e-8 else Vector3.FORWARD
		return [pos, t]
	var t_fb := Vector3(b.x - a.x, 0, b.z - a.z)
	t_fb = t_fb.normalized() if t_fb.length_squared() > 1e-8 else Vector3.FORWARD
	return [pos, t_fb]


## Moves the car onto the edge it picked at the node; picks the one after that.
func _advance_edge(c: Dictionary) -> bool:
	var ne := int(c["ne"])
	if ne < 0:
		return false
	c["pe"] = c["e"]
	c["pdir"] = c["dir"]
	c["p_turn"] = float(c.get("turn", 0.0))
	c["p_lane"] = float(c["lane"])
	c["e"] = ne
	c["dir"] = c["ndir"]
	_set_lane_target(c)
	_choose_next(c)
	return true


func _set_lane_target(c: Dictionary) -> void:
	var ed: Dictionary = _edges[int(c["e"])]
	c["lane_t"] = float(ed["lane"])


## Pick the edge to take at the node at the end of the current one: mostly straight on.
func _choose_next(c: Dictionary) -> void:
	var e := int(c["e"])
	var dir := int(c["dir"])
	var ed: Dictionary = _edges[e]
	if not _loop_cells.is_empty() and e < _fixed_loops.size():
		c["pe"] = e
		c["pdir"] = 1
		c["ne"] = e
		c["ndir"] = 1
		c["turn"] = 0.0
		return
	var node := int(ed["b"]) if dir > 0 else int(ed["a"])
	c["ne"] = -1
	c["ndir"] = 1
	c["turn"] = 0.0
	if node < 0 or node >= _node_edges.size():
		return
	var arrive_t: Vector3 = _sample(ed, float(ed["len"]) if dir > 0 else 0.0)[1] * float(dir)
	var options: Array = []
	var weights: Array = []
	var total := 0.0
	for pair in _node_edges[node]:
		var e2 := int(pair[0])
		var end := int(pair[1])
		if e2 == e and end == (1 if dir > 0 else 0):
			continue   # the end we arrive at
		var ndir := 1 if end == 0 else -1
		var ed2: Dictionary = _edges[e2]
		if ndir < 0 and not bool(ed2["two_way"]):
			continue
		var leave_t: Vector3 = _sample(ed2, 0.0 if ndir > 0 else float(ed2["len"]))[1] * float(ndir)
		var ang := arrive_t.signed_angle_to(leave_t, Vector3.UP)
		var w := 0.25 + pow(maxf(0.0, cos(ang * 0.5)), 6.0) * 3.0
		if absf(ang) > 2.6:
			w *= 0.05   # nearly a U-turn
		options.append([e2, ndir, ang])
		weights.append(w)
		total += w
	if options.is_empty():
		return
	var r := _rng.randf() * total
	var pick: Array = options[options.size() - 1]
	for k in options.size():
		r -= float(weights[k])
		if r <= 0.0:
			pick = options[k]
			break
	c["ne"] = int(pick[0])
	c["ndir"] = int(pick[1])
	c["turn"] = float(pick[2])


func _should_recycle(c: Dictionary, d_focus: float, seen: bool) -> bool:
	if d_focus > 340.0:
		return true
	if not seen and float(c["unseen_t"]) > 2.0 and d_focus > 170.0:
		return true
	if float(c.get("dead_t", 0.0)) > 1.0 and (not seen or float(c["dead_t"]) > 18.0):
		return true   # a dead end: vanish out of sight
	return false


# ------------------------------------------------------------------------------- wakes / wrecks

func _handle_wakes() -> void:
	var ev: PackedInt32Array = sim.pop_traffic_wake_events()
	for ai in ev:
		for c in _cars:
			if int(c["actor"]) == ai and int(c["state"]) != STATE_WRECK:
				var impact := clampf(float(c["v"]) / 12.0 + 0.4, 0.4, 1.0)
				audio.crash(c, impact)
				main.replay.record_sound(&"crash", ai, impact, Vector3(c.x, c.y, c.z))
				c["state"] = STATE_WRECK
				c["wreck_t"] = 0.0
				c["v"] = 0.0
				sim.traffic_controls(ai, 0.0, 1.0, 0.0)
	# Too many soft-body wrecks cost real physics: repair the oldest unseen one.
	var wrecks: Array = []
	for c in _cars:
		if int(c["state"]) == STATE_WRECK:
			wrecks.append(c)
	var max_w := 2 if int(main.gfx_preset) <= 1 else 4
	if wrecks.size() > max_w:
		wrecks.sort_custom(func(a, b): return float(a["wreck_t"]) > float(b["wreck_t"]))
		for c in wrecks:
			if wrecks.size() <= max_w:
				break
			if float(c["unseen_t"]) > 0.5:
				_recycle(c, true)
				wrecks.erase(c)


# ------------------------------------------------------------------------------- spawning

func _allowed_entries() -> Array:
	var out: Array = []
	var node_cap := 1300 if int(main.gfx_preset) <= 1 else 2600
	for fam in main.VEHICLE_CATALOG:
		var user := bool(fam.get("is_user_mod", false))
		if user and (not use_mods or simplified):
			continue
		for cfg in fam.get("configs", []):
			var ent: Dictionary = cfg
			if str(ent.get("category", "vehicle")) != "vehicle":
				continue
			var dt := str(ent.get("drivetrain", "")).to_upper()
			if dt == "PROP" or dt == "TRAILER" or dt == "FIXED":
				continue
			if not bool(ent.get("traffic", true)):
				continue
			if int(ent.get("approx_mass_kg", 1500)) > 3600 or int(ent.get("est_top_speed_kmh", 160)) < 70:
				continue
			if user and int(ent.get("node_count", 0)) > node_cap:
				continue
			out.append(ent)
			if not user:
				break   # one config per built-in family is enough
	return out


func _spawn_tick(delta: float) -> void:
	if _pending_spawns <= 0:
		return
	_spawn_cool -= delta
	if _spawn_cool > 0.0:
		return
	_spawn_cool = 0.35   # one car at a time: spawning loads meshes and materials
	if _cars.size() >= _target_count():
		_pending_spawns = 0
		return
	if _spawn_one(false):
		_pending_spawns -= 1
	else:
		_spawn_cool = 2.0


## Picks a free spot on the network around the player. `anywhere` = also in view (load time).
func _pick_spot(anywhere: bool) -> Dictionary:
	if not _loop_cells.is_empty():
		if _edges.size() == _fixed_loops.size() or _rng.randf() < 0.84:
			var found := _loop_spot(anywhere)
			if not found.is_empty() or _edges.size() == _fixed_loops.size():
				return found
	if _edges.is_empty():
		return {}
	var focus := _focus_pos()
	var front := Vector3.ZERO
	if sim != null and int(sim.get_vehicle_count()) > 0 and not bool(main.is_walking):
		front = sim.get_vehicle_direction()
		front.y = 0.0
		if front.length_squared() > 0.001:
			front = front.normalized()
	var cam: Camera3D = main.camera
	var total := 0.0
	for ed in _edges:
		total += float(ed["len"])
	var best := {}
	var best_score := -INF
	for attempt in 64:
		var r := _rng.randf() * total
		var e := 0
		for k in _edges.size():
			r -= float(_edges[k]["len"])
			if r <= 0.0:
				e = k
				break
		var ed: Dictionary = _edges[e]
		var s := _rng.randf_range(0.0, float(ed["len"]))
		var sample := _sample(ed, s)
		var p: Vector3 = sample[0]
		var d := Vector2(p.x - focus.x, p.z - focus.z).length()
		var min_d := 25.0 if anywhere else 90.0
		if d < min_d or d > 305.0:
			continue
		# Never pop a car directly in front of the player's nose!
		var to_p := Vector3(p.x - focus.x, 0.0, p.z - focus.z)
		var to_p_dir := to_p / maxf(d, 0.01)
		if not anywhere:
			if front.length_squared() > 0.5 and front.dot(to_p_dir) > 0.55 and d < 135.0:
				continue
			if d < 210.0 and _in_view(cam, p, d):
				continue
		var min_gap := 15.0 if anywhere else 18.0
		var crowded := false
		for c in _cars:
			if Vector2(float(c["x"]) - p.x, float(c["z"]) - p.z).length() < min_gap:
				crowded = true
				break
		if crowded:
			continue
		var dir := 1
		if bool(ed["two_way"]) and _rng.randf() < 0.5:
			dir = -1
		var u := s if dir > 0 else float(ed["len"]) - s
		# Prefer dense flow near and ahead of the player rather than far corners of the map.
		var score := _rng.randf() * 0.45 + (1.0 - clampf((d - min_d) / 180.0, 0.0, 1.0)) * 0.9
		if front.length_squared() > 0.5 and front.dot(to_p_dir) > 0.1:
			score += 0.35
		if score > best_score:
			best_score = score
			best = {"e": e, "dir": dir, "u": u, "pos": p}
	return best


func _spawn_one(anywhere: bool) -> bool:
	if _edges.is_empty():
		_status = Loc.t("No routes on this map yet: record one or switch on AUTO.", "На этой карте нет маршрутов: запишите свой или включите АВТО.")
		return false
	var entries := _allowed_entries()
	if entries.is_empty():
		_status = Loc.t("No suitable cars for traffic.", "Нет подходящих машин для трафика.")
		return false
	if int(sim.get_vehicle_count()) >= (34 if simplified else 22):
		return false
	var spot := _pick_spot(anywhere)
	if spot.is_empty():
		return false
	var entry: Dictionary = entries[_rng.randi() % entries.size()]
	var truck_text: String = main._read_asset_text(entry["path"])
	if truck_text.is_empty():
		return false
	var is_simp := simplified
	if is_simp:
		truck_text = TrafficSimplify.simplify_truck_text(truck_text)
	var c := _new_car(spot)
	_place(c)
	var cfg_name: String = main._apply_pending_section_config(entry)
	var ai: int = sim.spawn_traffic_vehicle_at(truck_text, entry["path"], Vector3(float(c["x"]), float(c["y"]) + 0.5, float(c["z"])), float(c["yaw"]))
	if ai < 0:
		return false
	if not sim.traffic_capture_shape(ai) or not sim.traffic_set_kinematic(ai, true):
		_remove_actor(ai)
		return false
	main._vehicle_visuals.building_traffic = true
	main._vehicle_visuals.building_traffic_simplified = is_simp
	var slot: Dictionary = main._build_visual_slot(ai, entry)
	main._vehicle_visuals.building_traffic_simplified = false
	main._vehicle_visuals.building_traffic = false
	if main.vehicle_slots.size() == ai:
		main.vehicle_slots.append(slot)
	elif ai >= 0 and ai < main.vehicle_slots.size():
		main.vehicle_slots[ai] = slot
	else:
		var r_bad: Node3D = slot.get("root", null)
		if is_instance_valid(r_bad):
			r_bad.queue_free()
		_remove_actor(ai)
		return false
	_strip_instance_params(main.vehicle_slots[ai])
	var info: Dictionary = sim.traffic_shape_info(ai)
	c["actor"] = ai
	c["entry"] = entry
	c["simplified"] = is_simp
	c["wheel_spin"] = 0.0
	c["proxy_key"] = "%s|%s%s" % [str(entry.get("path", "")), cfg_name, "|simp" if is_simp else ""]
	c["lights_at"] = _rng.randf_range(3.0, 11.0)
	c["wb"] = clampf(float(info.get("wheelbase", 2.6)), 1.5, 7.0)
	c["front"] = clampf(float(info.get("front", 2.2)), 0.8, 8.0)
	c["rear"] = clampf(float(info.get("rear", 2.2)), 0.8, 8.0)
	c["half_w"] = clampf(float(info.get("width", 1.8)) * 0.5, 0.6, 1.6)
	c["ghost"] = collisions == COL_OFF
	sim.traffic_set_ghost(ai, bool(c["ghost"]))
	_place(c)
	_cars.append(c)
	main._refresh_settings_labels()
	_status = ""
	return true


## GL keeps 16 instance-uniform slots per mesh in a 4096-slot buffer shared by every car (~6
## cars). Traffic meshes use the same paint shader without instance uniforms: the slot's own
## materials switch shader in place (lamps and quality presets keep working on them); shared
## catalog materials get a cached traffic copy.
var _ni_copies: Dictionary = {}   # original material instance id -> copy

func _strip_instance_params(slot: Dictionary) -> void:
	slot["no_instance_params"] = true
	var own: Array = slot.get("shader_mats", [])
	var low := int(main.gfx_preset) <= 1
	var root: Node = slot.get("root", null)
	if root == null:
		return
	var fix := func(m: Material) -> Material:
		if not (m is ShaderMaterial):
			return m
		var sm := m as ShaderMaterial
		if sm.shader != main.flex_std_shader and sm.shader != main.flex_std_low:
			return m
		var target: Shader = main.flex_std_ni_low if (sm.shader == main.flex_std_low or low) else main.flex_std_ni
		if own.has(sm) and not main._shared_ror_mat_cache.values().has(sm):
			sm.shader = target
			return sm
		var key := sm.get_instance_id()
		if not _ni_copies.has(key):
			var cp := sm.duplicate() as ShaderMaterial
			cp.shader = target
			_ni_copies[key] = cp
		return _ni_copies[key]
	for gi in root.find_children("*", "GeometryInstance3D", true, false):
		var g := gi as GeometryInstance3D
		if g.material_override != null:
			g.material_override = fix.call(g.material_override)
		if g is MeshInstance3D:
			var mi := g as MeshInstance3D
			for k in mi.get_surface_override_material_count():
				var om := mi.get_surface_override_material(k)
				if om != null:
					mi.set_surface_override_material(k, fix.call(om))
				elif mi.mesh != null and k < mi.mesh.get_surface_count():
					var sm0 := mi.mesh.surface_get_material(k)
					if sm0 != null:
						var f: Material = fix.call(sm0)
						if f != sm0:
							mi.set_surface_override_material(k, f)


func _new_car(spot: Dictionary) -> Dictionary:
	var c := {
		"actor": -1, "e": int(spot["e"]), "dir": int(spot["dir"]), "u": float(spot["u"]),
		"v": 0.0, "lane": 0.0, "lane_t": 0.0, "pass": NONE, "wb": 2.6, "front": 2.2, "rear": 2.2, "half_w": 0.9,
		"x": 0.0, "y": 0.0, "z": 0.0, "yaw": 0.0, "steer": 0.0, "state": STATE_DRIVE, "wreck_t": 0.0,
		"wait_t": 0.0, "unseen_t": 0.0, "ne": -1, "ndir": 1, "pe": -1, "pdir": 1, "frozen": false,
		"ghost": false, "drv": _rng.randf_range(0.85, 1.08), "dead_t": 0.0,
	}
	_set_lane_target(c)
	c["lane"] = c["lane_t"]
	_choose_next(c)
	var ed: Dictionary = _edges[int(c["e"])]
	c["v"] = minf(float(_sample_vmax(ed, float(c["u"]), int(c["dir"]))), speed_kmh / 3.6) * 0.8
	return c


func _sample_vmax(ed: Dictionary, u: float, dir: int) -> float:
	var vm: PackedFloat32Array = ed["vmax"]
	var n := vm.size()
	var k := clampi(int(u / maxf(float(ed["len"]) / float(maxi(1, n - 1)), 0.01)), 0, n - 1)
	return vm[k if dir > 0 else n - 1 - k]


## Back to a fresh spot out of sight. Wrecks are repaired first.
func _recycle(c: Dictionary, repair: bool) -> bool:
	var spot := _pick_spot(false)
	if spot.is_empty():
		return false
	var ai := int(c["actor"])
	var keep := {"actor": ai, "entry": c.get("entry", {}), "wb": c["wb"], "front": c["front"], "rear": c["rear"], "half_w": c["half_w"], "ghost": c["ghost"], "frozen": c["frozen"],
		"simplified": c.get("simplified", false), "wheel_spin": 0.0,
		"proxy": c.get("proxy", false), "proxy_key": c.get("proxy_key", ""), "skinned": false, "skin_frames": 0, "lights_at": c.get("lights_at", 7.0)}
	var fresh := _new_car(spot)
	for k in keep.keys():
		fresh[k] = keep[k]
	_place(fresh)
	if repair or int(c["state"]) == STATE_WRECK:
		sim.traffic_restore(ai, Vector3(float(fresh["x"]), float(fresh["y"]) + 0.5, float(fresh["z"])), float(fresh["yaw"]))
	else:
		sim.traffic_set_kinematic(ai, true)   # pose jump: no ground smoothing from the old spot
	c.clear()
	c.merge(fresh)
	c.erase("xf")
	c.erase("ref_xf")
	if ai >= 0 and ai < main.vehicle_slots.size():
		if bool(c["frozen"]) or bool(c.get("proxy", false)):
			_set_frozen(c, main.vehicle_slots[ai], false)
		var root: Node3D = main.vehicle_slots[ai].get("root", null)
		if is_instance_valid(root):
			root.transform = Transform3D.IDENTITY
	return true


func _trim_cars(want: int) -> void:
	while _cars.size() > want:
		var c: Dictionary = _cars.pop_back()
		_remove_actor(int(c["actor"]))
		reindex()


func _remove_actor(ai: int) -> void:
	if sim == null or ai < 0 or ai >= int(sim.get_vehicle_count()):
		return
	if ai < main.vehicle_slots.size():
		_proxy.detach(main.vehicle_slots[ai])
	if not sim.remove_vehicle_at(ai):
		return
	if main != null and main.bulk_cargo != null:
		main.bulk_cargo.on_actor_removed(ai)
	if ai < main.vehicle_slots.size():
		var r: Node3D = main.vehicle_slots[ai].get("root", null)
		if is_instance_valid(r):
			r.queue_free()
		main.vehicle_slots.remove_at(ai)
	_player_prev.clear()


## After the network changed: put each car on the nearest matching edge, or recycle it.
func _reproject_cars() -> void:
	for c in _cars:
		if int(c["state"]) == STATE_WRECK:
			continue
		var p := Vector3(float(c["x"]), float(c["y"]), float(c["z"]))
		var fwd := Vector3(sin(float(c["yaw"])), 0, cos(float(c["yaw"])))
		var best := {}
		var best_d := 9.0
		for e in _edges.size():
			var ed: Dictionary = _edges[e]
			var pts: PackedVector3Array = ed["pts"]
			var cum: PackedFloat32Array = ed["cum"]
			for i in pts.size() - 1:
				var a := pts[i]
				var b := pts[i + 1]
				var ab := Vector2(b.x - a.x, b.z - a.z)
				var l2 := ab.length_squared()
				if l2 < 1e-6:
					continue
				var t := clampf(Vector2(p.x - a.x, p.z - a.z).dot(ab) / l2, 0.0, 1.0)
				var q := Vector2(a.x, a.z) + ab * t
				var d := q.distance_to(Vector2(p.x, p.z))
				if d >= best_d:
					continue
				var tan := Vector3(ab.x, 0, ab.y).normalized()
				var dir := 1 if tan.dot(fwd) >= 0.0 else -1
				if dir < 0 and not bool(ed["two_way"]):
					continue
				best_d = d
				var s := cum[i] + (cum[i + 1] - cum[i]) * t
				best = {"e": e, "dir": dir, "u": s if dir > 0 else float(ed["len"]) - s}
		if best.is_empty():
			c["e"] = 0 if not _edges.is_empty() else -1
			c["dead_t"] = 99.0   # recycled out of sight on the next frames
			if _edges.is_empty():
				continue
			c["u"] = 0.0
			c["dir"] = 1
			c["pe"] = -1
			c["ne"] = -1
			continue
		c["e"] = best["e"]
		c["dir"] = best["dir"]
		c["u"] = best["u"]
		c["pe"] = -1
		_set_lane_target(c)
		_choose_next(c)
	if _edges.is_empty() and not _cars.is_empty():
		clear_cars()


# ------------------------------------------------------------------------------- network

func _scan_radius() -> float:
	return 650.0 if int(main.gfx_preset) <= 1 else 800.0


func _scan_cell() -> float:
	return 4.0 if int(main.gfx_preset) <= 1 else 3.5


func _scan_now(center: Vector3) -> Array:
	return sim.traffic_scan_roads(center, _scan_radius(), _scan_cell(), include_tracks)


## Background road scan (BETA auto routes) when the player has driven away from the last one.
func _request_scan(force: bool) -> void:
	if not _fixed_loops.is_empty():
		return
	if not enabled or source == SRC_MINE or sim == null:
		return
	if _scan_task >= 0:
		_scan_again = _scan_again or force
		return
	if int(sim.get_vehicle_count()) <= 0:
		return
	var center := _focus_pos()
	if not force and _scan_center != Vector3.INF and Vector2(center.x - _scan_center.x, center.z - _scan_center.z).length() < _scan_radius() * 0.45:
		return
	_scan_center = center
	var radius := _scan_radius()
	var cell := _scan_cell()
	var tracks := include_tracks
	var node: Node = sim
	_scan_done = false
	_scan_task = WorkerThreadPool.add_task(func():
		var res: Array = node.traffic_scan_roads(center, radius, cell, tracks)
		_scan_mutex.lock()
		_scan_result = res
		_scan_done = true
		_scan_mutex.unlock(), false, "traffic road scan")


func _exit_tree() -> void:
	discard_scan()


func discard_scan() -> void:
	# The worker reads terrain collision data. Join it before replacing the map.
	if _scan_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_scan_task)
		_scan_task = -1
	_scan_done = false
	_scan_again = false
	_scan_result = []


func _poll_scan() -> void:
	if _scan_task < 0:
		return
	_scan_mutex.lock()
	var done := _scan_done
	var res := _scan_result
	_scan_mutex.unlock()
	if not done:
		return
	WorkerThreadPool.wait_for_task_completion(_scan_task)
	_scan_task = -1
	_scan_result = []
	if _scan_again:
		_scan_again = false
		_request_scan(true)
		return
	_auto_roads = res
	_rebuild_network()
	_reproject_cars()
	if enabled and _cars.size() < _target_count():
		_pending_spawns = _target_count() - _cars.size()
	routes_changed.emit()


## A map may supply closed one-way lane centrelines as data. Use them instead
## of the 2-way scanner in Auto/Both. "My Routes" stays user-controlled.
var _fixed_loops: Array = []
var _loop_cells: Dictionary = {}

func _load_fixed_loops() -> void:
	_fixed_loops.clear()
	_loop_cells.clear()
	var idx := int(main.loaded_terrain_idx)
	if idx < 0 or idx >= main.TERRAIN_CATALOG.size():
		return
	var entry: Dictionary = main.TERRAIN_CATALOG[idx]
	var path := str(entry.get("dir", "")).path_join("traffic_lanes.json")
	if not FileAccess.file_exists(path):
		return
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null or f.get_length() > 2097152:
		return
	var doc: Variant = JSON.parse_string(f.get_as_text())
	if not doc is Dictionary or doc.get("format") != "rixof-loops-v1":
		return
	var data: Variant = doc.get("loops")
	if not data is Array or data.is_empty() or data.size() > 16:
		return
	var ws: Array = entry.get("world_size", [])
	if ws.size() < 3:
		return
	var clean: Array = []
	for row in data:
		if not row is Dictionary or not row.get("points") is Array:
			return
		var points: Array = row["points"]
		if points.size() < 16 or points.size() > 4096:
			return
		var pts := PackedVector3Array()
		var speeds := PackedFloat32Array()
		for p in points:
			if not p is Array or p.size() != 4:
				return
			for n in p:
				if (not n is float and not n is int) or not is_finite(float(n)):
					return
			var pt := Vector3(p[0], p[1], p[2])
			if pt.x < -50.0 or pt.x > float(ws[0]) + 50.0 or pt.z < -50.0 or pt.z > float(ws[2]) + 50.0 or absf(pt.y) > 3000.0:
				return
			pts.append(pt)
			speeds.append(clampf(float(p[3]), 5.0, 40.0))
		for i in pts.size():
			var v := pts[i] - pts[(i + pts.size() - 1) % pts.size()]
			if v.length() < 0.4 or v.length() > 20.0 or absf(v.y) > 0.35 * v.length():
				return
		pts.append(pts[0])
		speeds.append(speeds[0])
		clean.append([pts, speeds])
	_fixed_loops = clean


func _build_fixed_loops(base_v: float) -> void:
	for data in _fixed_loops:
		var pts: PackedVector3Array = data[0]
		var node := _node_edges.size()
		# Never merge neighboring lanes at the seam, even within the snap radius.
		_node_pos.append(pts[0])
		_node_edges.append([])
		var edge_idx := _edges.size()
		_add_edge(pts, node, node, false, 0.0, base_v, data[1], "auto", -1)
		for i in range(0, pts.size() - 1, 3):
			var cell := Vector2i(floori(pts[i].x / 128.0), floori(pts[i].z / 128.0))
			if not _loop_cells.has(cell):
				_loop_cells[cell] = []
			_loop_cells[cell].append(Vector2i(edge_idx, i))


func _loop_spot(anywhere: bool) -> Dictionary:
	var focus := _focus_pos()
	var front := Vector3.ZERO
	if sim.get_vehicle_count() > 0 and not main.is_walking:
		front = sim.get_vehicle_direction()
		front.y = 0.0
		if front.length_squared() > 0.001:
			front = front.normalized()
	var near: Array = []
	var base := Vector2i(floori(focus.x / 128.0), floori(focus.z / 128.0))
	for x in range(-3, 4):
		for y in range(-3, 4):
			var key := base + Vector2i(x, y)
			if _loop_cells.has(key):
				near.append_array(_loop_cells[key])
	if near.is_empty():
		return {}
	var best := {}
	var best_score := -INF
	for attempt in 64:
		var item: Vector2i = near[_rng.randi_range(0, near.size() - 1)]
		var ed: Dictionary = _edges[item.x]
		var s := float(ed.cum[item.y]) + _rng.randf_range(0.0, 10.0)
		if s >= float(ed.len):
			s -= float(ed.len)
		var sample := _sample(ed, s)
		var p: Vector3 = sample[0]
		var d := focus.distance_to(p)
		if d > 310.0 or d < (28.0 if anywhere else 95.0):
			continue
		if not anywhere:
			var to_p := Vector3(p.x - focus.x, 0.0, p.z - focus.z)
			if front.length_squared() > 0.5 and front.dot(to_p / maxf(d, 0.01)) > 0.55 and d < 135.0:
				continue
			if d < 220.0 and _in_view(main.camera, p, d):
				continue
		var clear := true
		var occupied := 0
		for car in _cars:
			var dx := p.x - float(car.x)
			var dz := p.z - float(car.z)
			var same := int(car.e) == item.x
			if same:
				occupied += 1
			if dx * dx + dz * dz < (1156.0 if same else 169.0):
				clear = false
				break
		if clear:
			var score := _rng.randf() - 0.40 * occupied + 0.31 * front.dot(sample[1])
			if front.dot(p - focus) > 0:
				score += 0.38
			if score > best_score:
				best_score = score
				best = {"e": item.x, "dir": 1, "u": s, "pos": p}
	return best


func _begin_init_overlay(target: int) -> void:
	if target <= 0 or main == null or main.app_state != main.AppState.PLAYING or DisplayServer.get_name() == "headless":
		return
	_init_active = true
	_init_target = target
	_init_timer = 0.0
	_init_was_paused = bool(sim.is_paused()) if sim != null else false
	if sim != null and not _init_was_paused:
		sim.set_paused(true)
	if _init_overlay == null and main.hud_root != null:
		_init_overlay = PanelContainer.new()
		_init_overlay.name = "TrafficInitOverlay"
		_init_overlay.set_anchors_preset(Control.PRESET_CENTER)
		_init_overlay.grow_horizontal = Control.GROW_DIRECTION_BOTH
		_init_overlay.grow_vertical = Control.GROW_DIRECTION_BOTH
		_init_overlay.z_index = 90
		RixofUI.style_panel(_init_overlay, RixofUI.graphite(0.95), 16, 22, 16)
		var vb := VBoxContainer.new()
		vb.add_theme_constant_override("separation", 8)
		vb.custom_minimum_size = Vector2(310, 0)
		_init_overlay.add_child(vb)
		_init_lbl = Label.new()
		_init_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_init_lbl.add_theme_font_size_override("font_size", 15)
		_init_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
		vb.add_child(_init_lbl)
		_init_bar = ProgressBar.new()
		_init_bar.custom_minimum_size = Vector2(280, 10)
		_init_bar.show_percentage = false
		var bg := StyleBoxFlat.new()
		bg.bg_color = Color(0.18, 0.21, 0.26, 0.9)
		bg.set_corner_radius_all(5)
		var fg := StyleBoxFlat.new()
		fg.bg_color = RixofUI.COL_ACCENT
		fg.set_corner_radius_all(5)
		_init_bar.add_theme_stylebox_override("background", bg)
		_init_bar.add_theme_stylebox_override("fill", fg)
		vb.add_child(_init_bar)
		main.hud_root.add_child(_init_overlay)
	if is_instance_valid(_init_overlay):
		_init_overlay.visible = true
		_update_init_overlay()


func _update_init_overlay() -> void:
	if not is_instance_valid(_init_overlay):
		return
	var done := _cars.size()
	var total := maxi(1, _init_target)
	if is_busy() and _edges.is_empty():
		_init_lbl.text = Loc.t("Scanning roads for traffic…", "Поиск дорог для трафика…")
		_init_bar.value = 15.0
	else:
		_init_lbl.text = Loc.t("Initializing traffic… %d / %d", "Инициализация трафика… %d / %d") % [mini(done, total), total]
		_init_bar.value = clampf(float(done) / float(total) * 100.0, 5.0, 100.0)


func _tick_init_overlay(delta: float) -> void:
	_init_timer += delta
	if not enabled or _in_mp() or main.app_state != main.AppState.PLAYING:
		_finish_init_overlay()
		return
	_update_init_overlay()
	if _edges.is_empty():
		if not is_busy() or _init_timer > 4.0:
			_finish_init_overlay()
		return
	var spawned_this_frame := 0
	while spawned_this_frame < 2 and _cars.size() < _init_target and _pending_spawns > 0:
		if _spawn_one(true):
			_pending_spawns = maxi(0, _pending_spawns - 1)
			spawned_this_frame += 1
		else:
			break
	_update_init_overlay()
	if _cars.size() >= _init_target or _pending_spawns <= 0 or spawned_this_frame == 0 or _init_timer > 4.5:
		_finish_init_overlay()


func _finish_init_overlay() -> void:
	if _init_active:
		_init_active = false
		if sim != null and not _init_was_paused:
			sim.set_paused(false)
	if is_instance_valid(_init_overlay):
		_init_overlay.visible = false


func _rebuild_network() -> void:
	_loop_cells.clear()
	_edges.clear()
	_node_pos.clear()
	_node_edges.clear()
	var base_v := speed_kmh / 3.6
	if source != SRC_MINE and not _fixed_loops.is_empty():
		_build_fixed_loops(base_v)
	elif source != SRC_MINE:
		var id_map := {}
		for rd in _auto_roads:
			var pts: PackedVector3Array = rd["points"]
			if pts.size() < 2:
				continue
			var width := float(rd["width"])
			var kind := float(rd["kind"])
			var a := _auto_node(id_map, int(rd["a"]), pts[0])
			var b := _auto_node(id_map, int(rd["b"]), pts[pts.size() - 1])
			var lane := clampf(width * 0.24, 1.5, 2.4) if width >= 7.0 else 0.0
			_add_edge(pts, a, b, true, lane, base_v * (1.0 if kind >= 0.9 else 0.65), PackedFloat32Array(), "auto", -1)
	if source != SRC_AUTO:
		for ri in _routes.size():
			var r: Dictionary = _routes[ri]
			if not _loop_cells.is_empty() and r.get("bundled_copy") == "rixof-loops-v1":
				continue
			if not bool(r.get("enabled", true)):
				continue
			var pts := PackedVector3Array()
			var spd := PackedFloat32Array()
			for p in r.get("points", []):
				if p is Array and (p as Array).size() >= 3:
					pts.append(Vector3(float(p[0]), float(p[1]), float(p[2])))
					spd.append(float(p[3]) if (p as Array).size() > 3 else base_v)
			if pts.size() < 2:
				continue
			var loop := bool(r.get("loop", false))
			var two_way := bool(r.get("two_way", true))
			var a := _snap_node(pts[0], 12.0)
			var b := a if loop else _snap_node(pts[pts.size() - 1], 12.0)
			if loop:
				pts.append(pts[0])
				spd.append(spd[0])
			else:
				pts[0] = _node_pos[a]
				pts[pts.size() - 1] = _node_pos[b]
			_add_edge(pts, a, b, two_way, 1.7 if two_way else 0.0, base_v, spd, "rec", ri)


func _auto_node(id_map: Dictionary, cid: int, p: Vector3) -> int:
	if cid >= 0 and id_map.has(cid):
		return int(id_map[cid])
	var id := _snap_node(p, 4.5)
	if cid >= 0:
		id_map[cid] = id
	return id


## Endpoints closer than `radius` m share a node (4.5 m for AUTO roads so parallel lanes don't collapse; 12 m for recorded routes).
func _snap_node(p: Vector3, radius: float = 12.0) -> int:
	for i in _node_pos.size():
		var q: Vector3 = _node_pos[i]
		if Vector2(q.x - p.x, q.z - p.z).length() < radius and absf(q.y - p.y) < 4.0:
			return i
	_node_pos.append(p)
	_node_edges.append([])
	return _node_pos.size() - 1


func _add_edge(pts: PackedVector3Array, a: int, b: int, two_way: bool, lane: float, base_v: float, rec_speed: PackedFloat32Array, src: String, route: int) -> void:
	var cum := PackedFloat32Array()
	cum.resize(pts.size())
	var acc := 0.0
	cum[0] = 0.0
	for i in range(1, pts.size()):
		acc += pts[i - 1].distance_to(pts[i])
		cum[i] = acc
	if acc < 8.0:
		return
	# Speed limit per point: the road's own speed, the curve (3 m/s2 sideways) and, on recorded
	# routes, a little over the speed the route was driven at (slow bits stay slow).
	var vmax := PackedFloat32Array()
	vmax.resize(pts.size())
	for i in pts.size():
		var v := base_v
		if i > 0 and i < pts.size() - 1:
			var d1 := Vector2(pts[i].x - pts[i - 1].x, pts[i].z - pts[i - 1].z)
			var d2 := Vector2(pts[i + 1].x - pts[i].x, pts[i + 1].z - pts[i].z)
			var ang := absf(d1.angle_to(d2))
			var ds := maxf(0.5 * (d1.length() + d2.length()), 0.5)
			var curv := ang / ds
			if curv > 1e-4:
				v = minf(v, sqrt(3.0 / curv))
		if rec_speed.size() == pts.size():
			v = minf(v, maxf(rec_speed[i] * 1.15, 22.0 / 3.6))
		vmax[i] = maxf(v, 2.5)
	# Smooth the limits so a single sharp sample does not stab the brakes.
	for _it in 2:
		var sm := vmax.duplicate()
		for i in range(1, pts.size() - 1):
			sm[i] = minf(vmax[i], (vmax[i - 1] + vmax[i] * 2.0 + vmax[i + 1]) * 0.25)
		vmax = sm
	# Precompute smooth C1 per-vertex horizontal tangents so lane offsets never jump at 4m polyline vertices!
	var n_pts := pts.size()
	var tans := PackedVector3Array()
	tans.resize(n_pts)
	var is_closed := n_pts >= 3 and pts[0].distance_to(pts[n_pts - 1]) < 0.8
	for i in n_pts:
		var p_prev: Vector3
		var p_next: Vector3
		if i == 0:
			p_prev = pts[n_pts - 2] if is_closed else pts[0]
			p_next = pts[1]
		elif i == n_pts - 1:
			p_prev = pts[n_pts - 2]
			p_next = pts[1] if is_closed else pts[n_pts - 1]
		else:
			p_prev = pts[i - 1]
			p_next = pts[i + 1]
		var tv := Vector3(p_next.x - p_prev.x, 0.0, p_next.z - p_prev.z)
		tans[i] = tv.normalized() if tv.length_squared() > 1e-8 else Vector3.FORWARD
	for _sm in 2:
		var sm_t := tans.duplicate()
		for i in range(1, n_pts - 1):
			var v_avg := tans[i - 1] + tans[i] * 2.0 + tans[i + 1]
			if v_avg.length_squared() > 1e-8:
				sm_t[i] = v_avg.normalized()
		if is_closed:
			var v_end := tans[n_pts - 2] + tans[0] * 2.0 + tans[1]
			if v_end.length_squared() > 1e-8:
				var vn := v_end.normalized()
				sm_t[0] = vn
				sm_t[n_pts - 1] = vn
		tans = sm_t
	var e := _edges.size()
	_edges.append({"pts": pts, "tans": tans, "cum": cum, "len": acc, "vmax": vmax, "a": a, "b": b,
		"two_way": two_way, "lane": lane, "src": src, "route": route})
	_node_edges[a].append([e, 0])
	_node_edges[b].append([e, 1])


# ------------------------------------------------------------------------------- my routes

func _current_map_id() -> String:
	var idx := int(main.loaded_terrain_idx)
	if idx >= 0 and idx < main.TERRAIN_CATALOG.size():
		return str(main.TERRAIN_CATALOG[idx].get("id", "map")).validate_filename()
	return "map"


func _routes_dir() -> String:
	return ROUTES_DIR.path_join(_map_id if not _map_id.is_empty() else _current_map_id())


func routes() -> Array:
	return _routes


func _load_routes() -> void:
	_routes.clear()
	var dir := _routes_dir()
	if not DirAccess.dir_exists_absolute(dir):
		return
	var files := DirAccess.get_files_at(dir)
	files.sort()
	for f in files:
		if not f.ends_with(".json"):
			continue
		var txt := FileAccess.get_file_as_string(dir.path_join(f))
		var d: Variant = JSON.parse_string(txt)
		if d is Dictionary and (d as Dictionary).get("points") is Array:
			var r: Dictionary = d
			r["file"] = dir.path_join(f)
			_routes.append(r)


func _write_route(r: Dictionary) -> bool:
	var out := r.duplicate()
	out.erase("file")
	return LocalJson.write(str(r["file"]), out)


func set_route_enabled(i: int, on: bool) -> void:
	_set_route_option(i, "enabled", on)


func set_route_two_way(i: int, on: bool) -> void:
	_set_route_option(i, "two_way", on)


func _set_route_option(i: int, option: String, on: bool) -> void:
	if i < 0 or i >= _routes.size():
		return
	var route: Dictionary = _routes[i].duplicate()
	route[option] = on
	if not _write_route(route):
		main._show_hud_toast(Loc.t("Could not save route changes.", "Не удалось сохранить изменения маршрута."))
		return
	_routes[i] = route
	_network_changed()


func delete_route(i: int) -> void:
	if i < 0 or i >= _routes.size():
		return
	if DirAccess.remove_absolute(str(_routes[i]["file"])) != OK:
		main._show_hud_toast(Loc.t("Could not delete the route.", "Не удалось удалить маршрут."))
		return
	_routes.remove_at(i)
	_network_changed()


func _network_changed() -> void:
	_rebuild_network()
	_reproject_cars()
	if enabled and _cars.size() < _target_count():
		_pending_spawns = _target_count() - _cars.size()
	routes_changed.emit()


## Edges as polylines for the survey map: [{pts, src}].
func map_lines() -> Array:
	var out: Array = []
	for ed in _edges:
		out.append({"pts": ed["pts"], "src": ed["src"]})
	if recording and rec_points.size() >= 2:
		var pts := PackedVector3Array()
		for p in rec_points:
			pts.append(p[0])
		out.append({"pts": pts, "src": "recording"})
	return out


# ------------------------------------------------------------------------------- recording

func start_recording() -> void:
	if int(sim.get_vehicle_count()) <= 0:
		return
	if _map_id.is_empty():
		_map_id = _current_map_id()
	recording = true
	rec_points.clear()
	rec_length = 0.0
	_rec_last = Vector3.INF
	_record_tick()
	recording_changed.emit()


func stop_recording() -> void:
	if not recording:
		return
	recording = false
	recording_changed.emit()


func cancel_recording() -> void:
	recording = false
	rec_points.clear()
	rec_length = 0.0
	recording_changed.emit()


func resume_recording() -> void:
	if rec_points.is_empty():
		start_recording()
		return
	recording = true
	recording_changed.emit()


func recording_loop_possible() -> bool:
	if rec_points.size() < 8 or rec_length < 80.0:
		return false
	var a: Vector3 = rec_points[0][0]
	var b: Vector3 = rec_points[rec_points.size() - 1][0]
	return Vector2(a.x - b.x, a.z - b.z).length() < 35.0


func _record_tick() -> void:
	if bool(main.is_walking) or int(sim.get_vehicle_count()) <= 0:
		return
	var p: Vector3 = sim.get_vehicle_position()
	if _rec_last != Vector3.INF:
		var d := Vector2(p.x - _rec_last.x, p.z - _rec_last.z).length()
		if d > 60.0:
			# Preserve the last real point, including when the player resumes recording.
			if rec_points.size() > 1:
				stop_recording()
				recording_interrupted.emit()
				return
			rec_points.clear()
		elif d < 3.0:
			return
		else:
			rec_length += d
	var spd := float(sim.get_speed_kmh()) / 3.6
	rec_points.append([p, absf(spd)])
	_rec_last = p


## Saves the recording as a route of this map. Returns "" on success, else an error text.
func save_recording(route_name: String, two_way: bool, loop: bool) -> String:
	if rec_points.size() < 4 or rec_length < 30.0:
		return Loc.t("The route is too short (at least 30 m).", "Маршрут слишком короткий (нужно от 30 м).")
	var pts: Array = []
	for p in rec_points:
		pts.append(p)
	# Chaikin smoothing (twice) then ~4 m resampling: the line stays on the road, wobbles go.
	for _it in 2:
		var sm: Array = [pts[0]]
		for i in pts.size() - 1:
			var a: Vector3 = pts[i][0]
			var b: Vector3 = pts[i + 1][0]
			var sa := float(pts[i][1])
			var sb := float(pts[i + 1][1])
			sm.append([a.lerp(b, 0.25), lerpf(sa, sb, 0.25)])
			sm.append([a.lerp(b, 0.75), lerpf(sa, sb, 0.75)])
		sm.append(pts[pts.size() - 1])
		pts = sm
	var out: Array = []
	var acc := 0.0
	var prev: Vector3 = pts[0][0]
	out.append([snappedf(prev.x, 0.01), snappedf(prev.y, 0.01), snappedf(prev.z, 0.01), snappedf(float(pts[0][1]), 0.1)])
	for i in range(1, pts.size()):
		var q: Vector3 = pts[i][0]
		acc += prev.distance_to(q)
		prev = q
		if acc >= 4.0 or i == pts.size() - 1:
			acc = 0.0
			var y := float(sim.get_surface_height_at(q.x, q.z))
			if absf(y - q.y) > 3.0:
				y = q.y - 0.4   # under a bridge / in a tunnel: trust the car height
			out.append([snappedf(q.x, 0.01), snappedf(y, 0.01), snappedf(q.z, 0.01), snappedf(float(pts[i][1]), 0.1)])
	var nm := route_name.strip_edges()
	if nm.is_empty():
		nm = Loc.t("Route %d", "Маршрут %d") % (_routes.size() + 1)
	var dir := _routes_dir()
	DirAccess.make_dir_recursive_absolute(dir)
	var base := "%d_%s" % [int(Time.get_unix_time_from_system()), nm.validate_filename().left(40)]
	var fname := base + ".json"
	var suffix := 2
	while FileAccess.file_exists(dir.path_join(fname)):
		fname = "%s_%d.json" % [base, suffix]
		suffix += 1
	var r := {"v": 1, "name": nm, "map": _map_id, "enabled": true, "two_way": two_way, "loop": loop and recording_loop_possible(),
		"length": snappedf(rec_length, 0.1), "points": out, "file": dir.path_join(fname)}
	if not _write_route(r):
		return Loc.t("Could not write the route file.", "Не удалось записать файл маршрута.")
	_routes.append(r)
	rec_points.clear()
	rec_length = 0.0
	recording = false
	recording_changed.emit()
	_network_changed()
	return ""
