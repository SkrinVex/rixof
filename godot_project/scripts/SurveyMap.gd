extends Control
class_name SurveyMap
## RoR-style survey map.
##  * SMALL: north-up corner view that follows the player, with +/- zoom buttons.
##  * BIG: interactive overview — pinch / wheel zoom, drag to pan, markers, teleport.
## The terrain picture is a hillshaded relief rendered once per map by the GDExtension
## from the terrain's own heightmap + landuse ground models + water level, so it is
## generated automatically for every RoR map and covers streamed-out terrain chunks too.
##
## Input is routed by Main._input -> handle_input() (Main sees events before the GUI and
## before the touch joysticks), so everything here is hit-tested by hand.

signal teleport_requested(world_pos: Vector3)

enum Mode { OFF, SMALL, BIG }

const SMALL_SIZE_FRAC := 0.24          # of viewport height
const SMALL_RANGES := [80.0, 160.0, 320.0, 640.0, 1280.0]   # metres across the corner view
const BIG_MIN_RANGE := 40.0            # metres across the short side at max zoom
const IMAGE_SIZE := 1024
const REDRAW_INTERVAL := 1.0 / 20.0
const LONG_PRESS_S := 0.5
const MAX_MARKERS := 40
const MARKER_COLORS := [Color(0.98, 0.30, 0.30), Color(0.30, 0.70, 1.0), Color(1.0, 0.82, 0.22), Color(0.62, 0.42, 1.0), Color(0.30, 0.92, 0.55), Color(1.0, 0.55, 0.15)]
const MARKERS_FILE := "user://survey_markers.cfg"

var mode: int = Mode.OFF
var main_ref: Node = null               # Main (duck-typed so tests can use a stub)
var small_slot: Control = null          # HUD-layout placeholder: corner map position + size
var map_texture: Texture2D = null
var world_rect := Rect2(0, 0, 1, 1)     # x/z origin + size in world metres
var terrain_id := ""
var markers: Array = []                 # [{ "pos": Vector3, "color": int, "name": String }]
var markers_file := MARKERS_FILE        # overridable by tests

var small_range_idx := 2
# BIG view state: centre (world x/z) + metres across the panel's short side.
var big_center := Vector2.ZERO
var big_range := 1000.0

var _redraw_acc := 0.0
var _small_rect := Rect2()
var _big_rect := Rect2()
var _btn := {}                          # id -> Rect2 for the frame's drawn buttons
var _popup := {}                        # {} or {"kind": "point"|"marker", "world": Vector3, "marker": int, "at": Vector2, "buttons": {id: Rect2}}

# gesture state (BIG view)
var _touches := {}                      # index -> Vector2
var _press_pos := Vector2.ZERO
var _press_time := 0.0                 # wall-clock press start (s)
var _press_active := false
var _press_moved := false
var _press_index := -1
var _pinched := false
var _long_fired := false
var _mouse_drag := false
var _pinch_last_dist := 0.0
var _pinch_last_mid := Vector2.ZERO


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	visible = false
	set_process(false)


# ======================================================================== setup

## Re-render the terrain picture. Call after a terrain finished loading.
func rebuild(sim: Object, new_terrain_id: String = "") -> void:
	map_texture = null
	if not new_terrain_id.is_empty() and new_terrain_id != terrain_id:
		terrain_id = new_terrain_id
		load_markers()
	if sim == null or not sim.has_method("render_minimap_image"):
		return
	world_rect = sim.get_terrain_world_rect()
	if world_rect.size.x <= 1.0 or world_rect.size.y <= 1.0:
		return
	var img: Image = sim.render_minimap_image(IMAGE_SIZE)
	if img == null or img.is_empty():
		return
	img.generate_mipmaps()
	map_texture = ImageTexture.create_from_image(img)
	_fit_whole_map()
	queue_redraw()


## Swap in a better picture of the same world_rect (the RoR-style scene capture).
func set_picture(img: Image) -> void:
	if img == null or img.is_empty():
		return
	img.generate_mipmaps()
	map_texture = ImageTexture.create_from_image(img)
	queue_redraw()


## Drop the terrain picture (hidden map: no image in memory, rebuilt when shown again).
func invalidate() -> void:
	map_texture = null


func set_mode(m: int) -> void:
	mode = clampi(m, Mode.OFF, Mode.BIG)
	visible = mode != Mode.OFF
	set_process(mode != Mode.OFF)  # hidden map costs nothing per frame
	_popup = {}
	_touches.clear()
	_press_active = false
	_mouse_drag = false
	_layout()
	if mode == Mode.BIG:
		_fit_whole_map()
	queue_redraw()


## Upstream TOGGLE_SURVEY_MAP cycle: off -> small -> big -> off.
func cycle_mode() -> int:
	set_mode((mode + 1) % 3)
	return mode


func mode_name() -> String:
	return ["OFF", "SMALL", "BIG"][mode]


## World XZ -> normalised map UV (0..1, north = -Z is up).
static func world_to_uv(p: Vector3, rect: Rect2) -> Vector2:
	return Vector2((p.x - rect.position.x) / rect.size.x, (p.z - rect.position.y) / rect.size.y)


func small_range() -> float:
	return float(SMALL_RANGES[small_range_idx])


func zoom_small(steps: int) -> void:
	small_range_idx = clampi(small_range_idx + steps, 0, SMALL_RANGES.size() - 1)
	if main_ref != null and main_ref.get("survey_map_small_zoom") != null and int(main_ref.survey_map_small_zoom) != small_range_idx:
		main_ref.survey_map_small_zoom = small_range_idx
		if main_ref.has_method("_save_persistent_settings"):
			main_ref._save_persistent_settings()
	queue_redraw()


# ======================================================================== markers

func add_marker(world_pos: Vector3) -> int:
	if markers.size() >= MAX_MARKERS:
		markers.pop_front()
	var used := {}
	for mk in markers:
		used[int(mk["color"])] = true
	var col := markers.size() % MARKER_COLORS.size()
	for c in MARKER_COLORS.size():
		if not used.has(c):
			col = c
			break
	markers.append({"pos": world_pos, "color": col, "name": str(_next_marker_number())})
	save_markers()
	queue_redraw()
	return markers.size() - 1


func remove_marker(i: int) -> void:
	if i >= 0 and i < markers.size():
		markers.remove_at(i)
		save_markers()
		queue_redraw()


func _next_marker_number() -> int:
	var n := 1
	var names := {}
	for mk in markers:
		names[str(mk["name"])] = true
	while names.has(str(n)):
		n += 1
	return n


func save_markers() -> void:
	if terrain_id.is_empty():
		return
	var cfg := ConfigFile.new()
	cfg.load(markers_file)
	var arr: Array = []
	for mk in markers:
		var p: Vector3 = mk["pos"]
		arr.append({"x": p.x, "y": p.y, "z": p.z, "c": int(mk["color"]), "n": str(mk["name"])})
	cfg.set_value("markers", terrain_id, arr)
	cfg.save(markers_file)


func load_markers() -> void:
	markers.clear()
	if terrain_id.is_empty():
		return
	var cfg := ConfigFile.new()
	if cfg.load(markers_file) != OK:
		return
	for d in cfg.get_value("markers", terrain_id, []):
		if d is Dictionary:
			markers.append({"pos": Vector3(float(d.get("x", 0)), float(d.get("y", 0)), float(d.get("z", 0))),
				"color": int(d.get("c", 0)) % MARKER_COLORS.size(), "name": str(d.get("n", "?"))})


# ======================================================================== layout / transforms

func _ui() -> float:
	# Finger-friendly unit: ~45 px at 720p, scales with the canvas.
	return maxf(36.0, get_viewport_rect().size.y * 0.062) if is_inside_tree() else 44.0  # finger size: physical screen


func _layout() -> void:
	if not is_inside_tree():
		return
	# Our own rect is the HUD area: on phones it is already inset from notches / rounded
	# corners (safe area), so everything is laid out in it — never in the raw viewport.
	var vp := size if size.x > 64.0 and size.y > 64.0 else get_viewport_rect().size
	if small_slot != null and is_instance_valid(small_slot):
		# Placed / scaled by the HUD layout system (and the layout editor); convert to our space.
		var gr := small_slot.get_global_rect()
		_small_rect = Rect2(gr.position - global_position, gr.size)
	else:
		var s := roundf(vp.y * SMALL_SIZE_FRAC)
		var margin := roundf(maxf(14.0, vp.y * 0.03))
		_small_rect = Rect2(vp.x - s - margin, margin + roundf(vp.y * 0.09), s, s)
	var m2 := roundf(maxf(10.0, vp.y * 0.03))
	_big_rect = Rect2(m2, m2, vp.x - m2 * 2.0, vp.y - m2 * 2.0)


func is_point_in_small_map(p: Vector2) -> bool:
	if mode != Mode.SMALL:
		return false
	_layout()
	return _small_rect.has_point(p)


func _big_view_world() -> Rect2:
	var dst := _big_rect
	var short_px := minf(dst.size.x, dst.size.y)
	var mpp := big_range / maxf(1.0, short_px)     # metres per pixel
	var w := dst.size.x * mpp
	var h := dst.size.y * mpp
	return Rect2(big_center.x - w * 0.5, big_center.y - h * 0.5, w, h)


func big_screen_to_world(p: Vector2) -> Vector3:
	var vw := _big_view_world()
	var u := (p - _big_rect.position) / _big_rect.size
	return Vector3(vw.position.x + u.x * vw.size.x, 0.0, vw.position.y + u.y * vw.size.y)


func big_world_to_screen(w: Vector3) -> Vector2:
	return _map_point(w, _big_view_world(), _big_rect)


func _big_max_range() -> float:
	return maxf(world_rect.size.x, world_rect.size.y) * 1.25


func _clamp_big_view() -> void:
	big_range = clampf(big_range, BIG_MIN_RANGE, maxf(BIG_MIN_RANGE, _big_max_range()))
	big_center.x = clampf(big_center.x, world_rect.position.x, world_rect.end.x)
	big_center.y = clampf(big_center.y, world_rect.position.y, world_rect.end.y)


func _fit_whole_map() -> void:
	big_center = world_rect.get_center()
	_layout()
	var short_px := minf(_big_rect.size.x, _big_rect.size.y)
	# metres across the short side so the whole terrain fits both ways
	var need_x := world_rect.size.x * short_px / maxf(1.0, _big_rect.size.x)
	var need_y := world_rect.size.y * short_px / maxf(1.0, _big_rect.size.y)
	big_range = maxf(need_x, need_y) * 1.04
	_clamp_big_view()


func center_on_player() -> void:
	var f := _focus()
	if bool(f["ok"]):
		var p: Vector3 = f["pos"]
		big_center = Vector2(p.x, p.z)
		big_range = minf(big_range, 400.0)
		_clamp_big_view()
	queue_redraw()


## Zoom the BIG view by `factor` (<1 = in) keeping the world point under `pivot` fixed.
func zoom_big(factor: float, pivot: Vector2) -> void:
	var before := big_screen_to_world(pivot)
	big_range = clampf(big_range * factor, BIG_MIN_RANGE, maxf(BIG_MIN_RANGE, _big_max_range()))
	var after := big_screen_to_world(pivot)
	big_center += Vector2(before.x - after.x, before.z - after.z)
	_clamp_big_view()
	queue_redraw()


func pan_big_pixels(delta_px: Vector2) -> void:
	var vw := _big_view_world()
	big_center -= delta_px * (vw.size.x / maxf(1.0, _big_rect.size.x))
	_clamp_big_view()
	queue_redraw()


# ======================================================================== input

func _process(delta: float) -> void:
	if mode == Mode.OFF:
		return
	if mode == Mode.BIG and _press_active and not _press_moved and not _pinched and not _long_fired:
		# Wall clock: slow-motion (Engine.time_scale) must not stretch the UI gesture.
		if float(Time.get_ticks_msec()) * 0.001 - _press_time >= LONG_PRESS_S:
			_long_fired = true
			open_point_popup(_press_pos)
	_redraw_acc += delta
	if _redraw_acc >= REDRAW_INTERVAL:
		_redraw_acc = 0.0
		queue_redraw()


## Returns true when the event was consumed by the map.
func handle_input(event: InputEvent) -> bool:
	if mode == Mode.OFF:
		return false
	if global_position != Vector2.ZERO and (event is InputEventMouse or event is InputEventScreenTouch or event is InputEventScreenDrag):
		event = event.xformed_by(Transform2D(0.0, -global_position))
	_layout()
	if mode == Mode.SMALL:
		return _small_input(event)
	return _big_input(event)


func _small_input(event: InputEvent) -> bool:
	var pos := Vector2.ZERO
	if event is InputEventScreenTouch:
		if not event.pressed:
			return false
		pos = event.position
	elif event is InputEventMouseButton and event.device != InputEvent.DEVICE_ID_EMULATION and event.pressed:
		pos = event.position
		if _small_rect.has_point(pos):
			if event.button_index == MOUSE_BUTTON_WHEEL_UP:
				zoom_small(-1)
				return true
			if event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
				zoom_small(1)
				return true
			if event.button_index != MOUSE_BUTTON_LEFT:
				return true
	else:
		return false
	if not _small_rect.has_point(pos):
		return false
	_small_buttons_layout()
	if _btn.get("s_zoom_in", Rect2()).has_point(pos):
		zoom_small(-1)
	elif _btn.get("s_zoom_out", Rect2()).has_point(pos):
		zoom_small(1)
	elif main_ref != null and main_ref.has_method("_set_survey_map_mode"):
		main_ref._set_survey_map_mode(Mode.BIG, false)
	else:
		set_mode(Mode.BIG)
	return true


func _big_input(event: InputEvent) -> bool:
	# Keyboard while the overview is open
	if event is InputEventKey:
		if not event.pressed:
			return false
		match event.keycode:
			KEY_ESCAPE, KEY_U:
				_request_close()
				return true
			KEY_EQUAL, KEY_KP_ADD:
				zoom_big(0.7, _big_rect.get_center())
				return true
			KEY_MINUS, KEY_KP_SUBTRACT:
				zoom_big(1.0 / 0.7, _big_rect.get_center())
				return true
		return false

	if event is InputEventScreenTouch:
		var st := event as InputEventScreenTouch
		if st.pressed:
			_touches[st.index] = st.position
			if _touches.size() == 1:
				if _press_buttons(st.position):
					_touches.erase(st.index)
					return true
				_begin_press(st.position, st.index)
			else:
				_pinched = true
				_start_pinch()
		else:
			if not _touches.has(st.index):
				return false  # finger that started before the map opened (pedal, wheel): let the game release it
			_touches.erase(st.index)
			if st.index == _press_index and _press_active:
				_end_press(st.position)
			if _touches.size() == 1:
				_start_pinch()  # continue panning with the remaining finger
			elif _touches.is_empty():
				_press_active = false
		return true

	if event is InputEventScreenDrag:
		var sd := event as InputEventScreenDrag
		if not _touches.has(sd.index):
			return false
		var prev: Vector2 = _touches.get(sd.index, sd.position)
		_touches[sd.index] = sd.position
		if _touches.size() >= 2:
			_update_pinch()
		elif sd.index == _press_index:
			_drag_to(sd.position, sd.position - prev)
		return true

	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.device == InputEvent.DEVICE_ID_EMULATION:
			return true  # the real touch events already handled this
		if mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			zoom_big(0.85, mb.position)
			return true
		if mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			zoom_big(1.0 / 0.85, mb.position)
			return true
		if mb.button_index == MOUSE_BUTTON_RIGHT and mb.pressed:
			if not _press_buttons(mb.position):
				open_point_popup(mb.position)
			return true
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				if _press_buttons(mb.position):
					return true
				_mouse_drag = true
				_begin_press(mb.position, -2)
			else:
				_mouse_drag = false
				if _press_active:
					_end_press(mb.position)
		return true

	if event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if mm.device == InputEvent.DEVICE_ID_EMULATION:
			return true
		if _mouse_drag and _press_active:
			_drag_to(mm.position, mm.relative)
		return true
	return false


func _begin_press(p: Vector2, index: int) -> void:
	_press_active = true
	_press_moved = false
	_press_pos = p
	_press_time = float(Time.get_ticks_msec()) * 0.001  # press start, seconds
	_press_index = index
	_pinched = false
	_long_fired = false


func _drag_to(p: Vector2, rel: Vector2) -> void:
	if not _press_active:
		return
	if not _press_moved and p.distance_to(_press_pos) > _ui() * 0.25:
		_press_moved = true
		_popup = {}
	if _press_moved:
		pan_big_pixels(rel)


func _end_press(p: Vector2) -> void:
	var was_tap := not _press_moved and not _pinched and not _long_fired
	_press_active = false
	_press_index = -1
	if not was_tap:
		return
	if not _popup.is_empty():
		_popup = {}      # a tap outside an open popup just dismisses it
		queue_redraw()
		return
	var mi := marker_at(p)
	if mi >= 0:
		open_marker_popup(mi)
	elif not _big_rect.has_point(p):
		_request_close()


func _start_pinch() -> void:
	var pts: Array = _touches.values()
	if pts.size() >= 2:
		_pinch_last_dist = (pts[0] as Vector2).distance_to(pts[1])
		_pinch_last_mid = ((pts[0] as Vector2) + (pts[1] as Vector2)) * 0.5
	elif pts.size() == 1:
		# One finger left after a pinch: continue as a pan (never a tap / long-press).
		_press_active = true
		_press_moved = true
		_press_index = _touches.keys()[0]


func _update_pinch() -> void:
	var pts: Array = _touches.values()
	var a: Vector2 = pts[0]
	var b: Vector2 = pts[1]
	var d := a.distance_to(b)
	var mid := (a + b) * 0.5
	# Pan first (the spot under the fingers follows them), then zoom about the new midpoint.
	pan_big_pixels(mid - _pinch_last_mid)
	if _pinch_last_dist > 1.0 and d > 1.0:
		zoom_big(_pinch_last_dist / d, mid)
	_pinch_last_dist = d
	_pinch_last_mid = mid
	_popup = {}


func _press_buttons(p: Vector2) -> bool:
	# Popup buttons first (they sit above the map)
	if not _popup.is_empty():
		var pb: Dictionary = _popup.get("buttons", {})
		for id in pb:
			if (pb[id] as Rect2).has_point(p):
				press_popup_button(str(id))
				return true
	for id in _btn:
		if (_btn[id] as Rect2).has_point(p):
			_on_big_button(str(id))
			return true
	return false


func _on_big_button(id: String) -> void:
	match id:
		"close": _request_close()
		"zoom_in": zoom_big(0.6, _big_rect.get_center())
		"zoom_out": zoom_big(1.0 / 0.6, _big_rect.get_center())
		"me": center_on_player()
		"fit": _fit_whole_map()
	queue_redraw()


func press_popup_button(id: String) -> void:
	var pop := _popup
	_popup = {}
	if pop.is_empty():
		return
	match id:
		"teleport":
			teleport_requested.emit(pop["world"])
		"mark":
			add_marker(pop["world"])
		"delete":
			remove_marker(int(pop.get("marker", -1)))
	queue_redraw()


func popup_kind() -> String:
	return str(_popup.get("kind", ""))


func _request_close() -> void:
	if main_ref != null and main_ref.has_method("_close_survey_map_big"):
		main_ref._close_survey_map_big()
	else:
		set_mode(Mode.SMALL)


func marker_at(p: Vector2) -> int:
	var best := -1
	var best_d := _ui() * 0.6
	var mscale := clampf(_big_rect.size.y / 420.0, 1.0, 2.4)
	for i in markers.size():
		var q := big_world_to_screen(markers[i]["pos"]) + Vector2(0, -7.0 * mscale * 1.9)  # pin head
		var d := minf(q.distance_to(p), big_world_to_screen(markers[i]["pos"]).distance_to(p))
		if d < best_d:
			best_d = d
			best = i
	return best


func open_point_popup(p: Vector2) -> void:
	if not _big_rect.has_point(p):
		return
	var w := big_screen_to_world(p)
	if not world_rect.has_point(Vector2(w.x, w.z)):
		return
	if main_ref != null and main_ref.get("sim_node") != null:
		w.y = float(main_ref.sim_node.get_terrain_height_at(w.x, w.z))
	_popup = {"kind": "point", "world": w, "at": p, "buttons": {}}
	queue_redraw()


func open_marker_popup(i: int) -> void:
	var p := big_world_to_screen(markers[i]["pos"])
	_popup = {"kind": "marker", "world": markers[i]["pos"], "marker": i, "at": p, "buttons": {}}
	queue_redraw()


# ======================================================================== player focus

var _snap_active: int = -1
var _snap_pos := PackedVector3Array()
var _snap_dir := PackedVector3Array()


## Snapshots live actor positions/directions BEFORE step_simulation_async() so _draw()
## never stalls the main thread on the physics worker mutex.
func update_snapshot(sim: Object) -> void:
	if sim == null or mode == Mode.OFF:
		_snap_pos.clear()
		_snap_dir.clear()
		_snap_active = -1
		return
	var n := int(sim.get_vehicle_count())
	_snap_active = int(sim.get_active_vehicle_index())
	if _snap_pos.size() != n:
		_snap_pos.resize(n)
		_snap_dir.resize(n)
	for i in range(n):
		_snap_pos[i] = sim.get_vehicle_position_for(i)
		_snap_dir[i] = sim.get_vehicle_direction_for(i)


func _focus() -> Dictionary:
	var out := {"pos": Vector3.ZERO, "dir": Vector3(0, 0, -1), "ok": false}
	if main_ref == null:
		return out
	var sim: Object = main_ref.get("sim_node")
	if bool(main_ref.get("is_walking")):
		out["pos"] = main_ref.get("walk_pos")
		var cam: Camera3D = main_ref.get_viewport().get_camera_3d() if main_ref.is_inside_tree() else null
		if cam != null:
			out["dir"] = -cam.global_transform.basis.z
		out["ok"] = true
	elif _snap_active >= 0 and _snap_active < _snap_pos.size():
		out["pos"] = _snap_pos[_snap_active]
		out["dir"] = _snap_dir[_snap_active]
		out["ok"] = true
	elif sim != null and int(sim.get_vehicle_count()) > 0:
		var idx := int(sim.get_active_vehicle_index())
		out["pos"] = sim.get_vehicle_position_for(idx)
		out["dir"] = sim.get_vehicle_direction_for(idx)
		out["ok"] = true
	return out


# ======================================================================== drawing

func _draw() -> void:
	if mode == Mode.OFF:
		return
	_layout()
	var focus := _focus()
	if mode == Mode.SMALL:
		_draw_small(focus)
	else:
		_draw_big(focus)


func _map_point(p: Vector3, view_world: Rect2, dst: Rect2) -> Vector2:
	return dst.position + Vector2((p.x - view_world.position.x) / view_world.size.x * dst.size.x,
		(p.z - view_world.position.y) / view_world.size.y * dst.size.y)


func _draw_frame(dst: Rect2) -> void:
	draw_style_box(RixofUI.cached_box(RixofUI.graphite(0.94), 16, 0, 0, 0, 0), dst.grow(5.0))


func _draw_terrain(view_world: Rect2, dst: Rect2) -> void:
	draw_style_box(RixofUI.cached_box(RixofUI.COL_GRAPHITE, 12, 0, 0, 0, 0), dst)
	if map_texture == null:
		return
	var clip := view_world.intersection(world_rect)
	if clip.size.x <= 0.0 or clip.size.y <= 0.0:
		return
	var tsz := Vector2(map_texture.get_width(), map_texture.get_height())
	var src := Rect2((clip.position - world_rect.position) / world_rect.size * tsz, clip.size / world_rect.size * tsz)
	var d0 := _map_point(Vector3(clip.position.x, 0, clip.position.y), view_world, dst)
	var d1 := _map_point(Vector3(clip.end.x, 0, clip.end.y), view_world, dst)
	draw_texture_rect_region(map_texture, Rect2(d0, d1 - d0), src, Color(1, 1, 1, 0.97))


func _draw_markers(view_world: Rect2, dst: Rect2, focus: Dictionary, scale_px: float, edge_markers: bool) -> void:
	if main_ref == null:
		return
	var sim: Object = main_ref.get("sim_node")
	var gas = main_ref.get("_gas_station_positions")
	if gas is Array:
		for gp in gas:
			var q := _map_point(gp, view_world, dst)
			if dst.has_point(q):
				var r := Rect2(q - Vector2(4, 4) * scale_px, Vector2(8, 8) * scale_px)
				draw_rect(r, Color(0.95, 0.80, 0.20), true)
				draw_rect(r, Color(0, 0, 0, 0.7), false, 1.0)
	# User markers (pins). In the corner view, off-screen ones are clamped to the edge.
	for i in markers.size():
		var mk: Dictionary = markers[i]
		var q := _map_point(mk["pos"], view_world, dst)
		var col: Color = MARKER_COLORS[int(mk["color"])]
		if dst.has_point(q):
			_draw_pin(q, col, str(mk["name"]), scale_px)
		elif edge_markers:
			_draw_edge_arrow(q, dst, col, scale_px)
	# Mission checkpoints / targets (Main.mission_map_points): the next one is bright and
	# clamped to the edge of the corner view, later ones are small dots.
	var mpts = main_ref.get("mission_map_points")
	if mpts is Array:
		for mp in mpts:
			var q := _map_point(mp["pos"], view_world, dst)
			var nxt := bool(mp.get("next", false))
			var mcol := Color(1.0, 0.55, 0.10) if nxt else Color(1.0, 0.80, 0.45, 0.75)
			if dst.has_point(q):
				if nxt:
					_draw_pin(q, mcol, str(mp.get("label", "")), scale_px * 1.15)
				else:
					draw_circle(q, 3.5 * scale_px, mcol)
					draw_circle(q, 3.5 * scale_px, Color(0, 0, 0, 0.7), false, 1.0)
			elif nxt and edge_markers:
				_draw_edge_arrow(q, dst, mcol, scale_px)
	if sim != null:
		var use_snap := not _snap_pos.is_empty()
		var active := _snap_active if use_snap else int(sim.get_active_vehicle_index())
		var walking := bool(main_ref.get("is_walking"))
		var trf: Node = main_ref.get("traffic")
		if trf != null:
			for ln in trf.map_lines():
				var pts: PackedVector3Array = ln["pts"]
				var lc := Color(1.0, 0.35, 0.3, 0.9) if str(ln["src"]) == "recording" else (Color(1.0, 0.78, 0.35, 0.55) if str(ln["src"]) == "rec" else Color(0.75, 0.85, 1.0, 0.35))
				# Only the parts inside the map (draw calls are not clipped to it).
				var run := PackedVector2Array()
				var stride := 2 if pts.size() > 400 else 1
				for k in range(0, pts.size() + stride, stride):
					var q2 := _map_point(pts[mini(k, pts.size() - 1)], view_world, dst)
					if dst.has_point(q2):
						run.append(q2)
					else:
						if run.size() >= 2:
							draw_polyline(run, lc, maxf(1.0, 1.5 * scale_px))
						run.clear()
				if run.size() >= 2:
					draw_polyline(run, lc, maxf(1.0, 1.5 * scale_px))
		var vcount := _snap_pos.size() if use_snap else int(sim.get_vehicle_count())
		for i in range(vcount):
			if i == active and not walking:
				continue
			var vp: Vector3 = _snap_pos[i] if use_snap else sim.get_vehicle_position_for(i)
			var q := _map_point(vp, view_world, dst)
			if not dst.has_point(q):
				continue
			var is_trf: bool = trf != null and trf.is_traffic_actor(i)
			var col := Color(0.45, 0.80, 1.0) if i == active else (Color(0.62, 0.64, 0.68) if is_trf else Color(0.92, 0.92, 0.92))
			var vd: Vector3 = _snap_dir[i] if use_snap else sim.get_vehicle_direction_for(i)
			_draw_arrow(q, vd, (4.0 if is_trf else 6.0) * scale_px, col)
	if bool(focus["ok"]):
		var fq := _map_point(focus["pos"], view_world, dst)
		if dst.has_point(fq):
			var fc := Color(0.35, 1.0, 0.45) if bool(main_ref.get("is_walking")) else RixofUI.COL_ACCENT
			_draw_arrow(fq, focus["dir"], 9.0 * scale_px, fc)


## Off-screen marker in the corner view: a small triangle on the edge pointing at it.
func _draw_edge_arrow(q: Vector2, dst: Rect2, col: Color, scale_px: float) -> void:
	var c := dst.get_center()
	var dir := q - c
	var inset := dst.grow(-6.0 * scale_px)
	var t := 1.0
	if absf(dir.x) > 1e-3: t = minf(t, (inset.size.x * 0.5) / absf(dir.x))
	if absf(dir.y) > 1e-3: t = minf(t, (inset.size.y * 0.5) / absf(dir.y))
	var e := c + dir * t
	var n := dir.normalized()
	var side := Vector2(-n.y, n.x)
	var s := 6.0 * scale_px
	var tri := PackedVector2Array([e + n * s, e - n * s * 0.6 + side * s * 0.8, e - n * s * 0.6 - side * s * 0.8])
	draw_colored_polygon(tri, col)
	tri.append(tri[0])
	draw_polyline(tri, Color(0, 0, 0, 0.8), 1.0, true)


func _draw_pin(at: Vector2, col: Color, label: String, scale_px: float) -> void:
	var r := 7.0 * scale_px
	var head := at + Vector2(0, -r * 1.9)
	draw_colored_polygon(PackedVector2Array([at, head + Vector2(-r * 0.75, r * 0.5), head + Vector2(r * 0.75, r * 0.5)]), col.darkened(0.25))
	draw_circle(head, r, col)
	draw_circle(head, r, Color(0, 0, 0, 0.8), false, 1.2)
	var font := get_theme_default_font()
	var fs := int(maxf(9.0, r * 1.25))
	var tw := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
	draw_string(font, head + Vector2(-tw * 0.5, fs * 0.36), label, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Color(0, 0, 0, 0.9))


func _draw_arrow(at: Vector2, dir3: Vector3, size: float, col: Color) -> void:
	var d := Vector2(dir3.x, dir3.z)
	if d.length_squared() < 1e-6:
		d = Vector2(0, -1)
	d = d.normalized()
	var side := Vector2(-d.y, d.x)
	var pts := PackedVector2Array([at + d * size, at - d * size * 0.6 + side * size * 0.65, at - d * size * 0.25, at - d * size * 0.6 - side * size * 0.65])
	draw_colored_polygon(pts, col)
	pts.append(pts[0])
	draw_polyline(pts, Color(0, 0, 0, 0.85), 1.2, true)


func _text(at: Vector2, txt: String, fs: int, col: Color = Color(1, 1, 1, 0.92)) -> void:
	var font := RixofUI.mono_bold_font()
	draw_string_outline(font, at, txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, 3, Color(0, 0, 0, 0.8))
	draw_string(font, at, txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, col)


func _draw_north(dst: Rect2) -> void:
	var fs := int(clampf(dst.size.y * 0.075, 11.0, 20.0))
	var n_txt := Loc.t("N", "С")
	_text(dst.position + Vector2(dst.size.x * 0.5 - fs * 0.32, fs + 3), n_txt, fs)


static func fmt_dist(m: float) -> String:
	if Loc.is_ru():
		return ("%.1f км" % (m / 1000.0)) if m >= 1000.0 else ("%d м" % int(round(m)))
	return ("%.1f km" % (m / 1000.0)) if m >= 1000.0 else ("%d m" % int(round(m)))


func _draw_button(r: Rect2, icon: String) -> void:
	var rad := 10 if mode == Mode.SMALL else 12
	draw_style_box(RixofUI.cached_box(RixofUI.graphite(0.90), rad, 0, 0, 0, 0), r)
	var c := r.get_center()
	var s := r.size.y * 0.22
	var col := RixofUI.COL_TEXT
	var w := maxf(2.0, r.size.y * 0.07)
	match icon:
		"+":
			draw_line(c - Vector2(s, 0), c + Vector2(s, 0), col, w)
			draw_line(c - Vector2(0, s), c + Vector2(0, s), col, w)
		"-":
			draw_line(c - Vector2(s, 0), c + Vector2(s, 0), col, w)
		"x":
			draw_line(c - Vector2(s, s), c + Vector2(s, s), col, w)
			draw_line(c - Vector2(s, -s), c + Vector2(s, -s), col, w)
		"me":
			draw_circle(c, s * 1.05, col, false, w * 0.8)
			draw_circle(c, s * 0.35, col)
			for v in [Vector2(1, 0), Vector2(-1, 0), Vector2(0, 1), Vector2(0, -1)]:
				draw_line(c + v * s * 1.05, c + v * s * 1.6, col, w * 0.8)
		"fit":
			for k in 4:
				var sx := 1.0 if k % 2 == 0 else -1.0
				var sy := 1.0 if k < 2 else -1.0
				var corner := c + Vector2(sx, sy) * s * 1.3
				draw_line(corner, corner - Vector2(sx * s * 0.8, 0), col, w * 0.8)
				draw_line(corner, corner - Vector2(0, sy * s * 0.8), col, w * 0.8)


func _small_buttons_layout() -> void:
	var b := roundf(clampf(_small_rect.size.y * 0.23, 34.0, 44.0))
	var pad := 6.0
	_btn = {
		"s_zoom_in": Rect2(_small_rect.end.x - b - pad, _small_rect.end.y - b * 2.0 - pad * 2.0, b, b),
		"s_zoom_out": Rect2(_small_rect.end.x - b - pad, _small_rect.end.y - b - pad, b, b),
	}


func _big_buttons_layout() -> void:
	var u := _ui()
	var gap := u * 0.18
	var x := _big_rect.end.x - u - gap
	var y := _big_rect.position.y + gap
	_btn = {}
	for id in ["close", "zoom_in", "zoom_out", "me", "fit"]:
		_btn[id] = Rect2(x, y, u, u)
		y += u + gap * (2.5 if id == "close" else 1.0)


func button_rect(id: String) -> Rect2:
	_layout()
	if mode == Mode.SMALL:
		_small_buttons_layout()
	elif mode == Mode.BIG:
		_big_buttons_layout()
	return _btn.get(id, Rect2())


func _draw_small(focus: Dictionary) -> void:
	var dst := _small_rect
	var range_m := small_range()
	var c: Vector3 = focus["pos"] if bool(focus["ok"]) else Vector3(world_rect.get_center().x, 0, world_rect.get_center().y)
	var view_world := Rect2(c.x - range_m * 0.5, c.z - range_m * 0.5, range_m, range_m)
	_draw_frame(dst)
	_draw_terrain(view_world, dst)
	_draw_markers(view_world, dst, focus, maxf(0.8, dst.size.y / 220.0), true)
	_draw_north(dst)
	_small_buttons_layout()
	_draw_button(_btn["s_zoom_in"], "+")
	_draw_button(_btn["s_zoom_out"], "-")
	var fs := int(clampf(dst.size.y * 0.065, 10.0, 16.0))
	_text(dst.position + Vector2(5, dst.size.y - 5), fmt_dist(range_m), fs)


func _draw_big(focus: Dictionary) -> void:
	# Dim the whole screen (including the safe-area insets around the HUD).
	draw_rect(Rect2(-global_position, get_viewport_rect().size), Color(0, 0, 0, 0.55), true)
	var dst := _big_rect
	var vw := _big_view_world()
	_draw_frame(dst)
	_draw_terrain(vw, dst)
	var mscale := clampf(dst.size.y / 420.0, 1.0, 2.4)
	_draw_markers(vw, dst, focus, mscale, false)
	_draw_north(dst)

	# Scale bar: a round length of about 1/5 of the panel width
	var mpp := vw.size.x / dst.size.x
	var target := dst.size.x * 0.18 * mpp
	var nice := 1.0
	for v in [1, 2, 5, 10, 20, 50, 100, 200, 500, 1000, 2000, 5000, 10000]:
		if float(v) <= target:
			nice = float(v)
	var bar_px := nice / mpp
	var fs := int(clampf(dst.size.y * 0.03, 12.0, 20.0))
	var by := dst.end.y - fs * 0.9
	var bx := dst.position.x + 12.0
	draw_line(Vector2(bx, by), Vector2(bx + bar_px, by), Color(0, 0, 0, 0.8), 5.0)
	draw_line(Vector2(bx, by), Vector2(bx + bar_px, by), Color(1, 1, 1, 0.95), 2.5)
	_text(Vector2(bx, by - 6), fmt_dist(nice), fs)

	var hint := Loc.tr_text("HOLD ON THE MAP: TELEPORT OR MARKER  •  TAP A MARKER FOR OPTIONS")
	var hfs := int(fs * 0.85)
	var hw := get_theme_default_font().get_string_size(hint, HORIZONTAL_ALIGNMENT_LEFT, -1, hfs).x
	var hx := maxf(dst.get_center().x - hw * 0.5, bx + bar_px + 24.0)
	_text(Vector2(hx, dst.end.y - fs * 0.6), hint, hfs, Color(1, 1, 1, 0.75))

	_big_buttons_layout()
	_draw_button(_btn["close"], "x")
	_draw_button(_btn["zoom_in"], "+")
	_draw_button(_btn["zoom_out"], "-")
	_draw_button(_btn["me"], "me")
	_draw_button(_btn["fit"], "fit")

	# Distance from the player to each visible marker, next to the pin
	if bool(focus["ok"]):
		var fp: Vector3 = focus["pos"]
		for mk in markers:
			var q := _map_point(mk["pos"], vw, dst)
			if dst.has_point(q):
				var mp: Vector3 = mk["pos"]
				var dd := Vector2(mp.x - fp.x, mp.z - fp.z).length()
				_text(q + Vector2(8.0 * mscale, -10.0 * mscale), fmt_dist(dd), int(fs * 0.8))

	_draw_popup()


func _popup_items() -> Array:
	if _popup.is_empty():
		return []
	if _popup["kind"] == "marker":
		return [["teleport", Loc.tr_text("TELEPORT HERE")], ["delete", Loc.tr_text("DELETE MARKER")]]
	return [["teleport", Loc.tr_text("TELEPORT HERE")], ["mark", Loc.tr_text("PLACE MARKER")]]


## Lays out the popup buttons (also used by tests without drawing).
func _popup_layout() -> Rect2:
	var items := _popup_items()
	if items.is_empty():
		return Rect2()
	var u := _ui()
	var fs := int(clampf(u * 0.36, 12.0, 20.0))
	var font := get_theme_default_font()
	var w := u * 3.2
	for it in items:
		w = maxf(w, font.get_string_size(str(it[1]), HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x + u * 0.8)
	var h := u * float(items.size()) + 8.0
	var at: Vector2 = _popup["at"]
	if _popup["kind"] == "marker":
		at = big_world_to_screen(_popup["world"])
	var pos := at + Vector2(14, -h * 0.5)
	if pos.x + w > _big_rect.end.x - u * 1.4:
		pos.x = at.x - 14 - w
	pos.y = clampf(pos.y, _big_rect.position.y + 4, _big_rect.end.y - h - 4)
	var btns := {}
	var yy := pos.y + 4
	for it in items:
		btns[str(it[0])] = Rect2(pos.x + 4, yy, w - 8, u - 4)
		yy += u
	_popup["buttons"] = btns
	return Rect2(pos, Vector2(w, h))


func popup_button_rect(id: String) -> Rect2:
	_layout()
	_popup_layout()
	return (_popup.get("buttons", {}) as Dictionary).get(id, Rect2())


func _draw_popup() -> void:
	var box := _popup_layout()
	if box.size.x <= 0.0:
		return
	var u := _ui()
	var fs := int(clampf(u * 0.36, 12.0, 20.0))
	var font := RixofUI.ui_bold_font()
	var at: Vector2 = _popup["at"] if _popup["kind"] != "marker" else big_world_to_screen(_popup["world"])
	draw_circle(at, 5.0, RixofUI.COL_TEXT)
	draw_circle(at, 5.0, RixofUI.COL_GRAPHITE, false, 1.5)
	draw_style_box(RixofUI.cached_box(RixofUI.graphite(0.96), 16, 0, 0, 0, 0), box)
	for it in _popup_items():
		var id := str(it[0])
		var r: Rect2 = _popup["buttons"][id]
		var bg := RixofUI.card(0.96)
		var fg := RixofUI.COL_TEXT
		if id == "teleport":
			bg = RixofUI.COL_ACCENT
			fg = RixofUI.COL_TEXT_DARK
		elif id == "delete":
			bg = RixofUI.COL_RED
		draw_style_box(RixofUI.cached_box(bg, 10, 0, 0, 0, 0), r)
		var tw := font.get_string_size(str(it[1]), HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
		draw_string(font, Vector2(r.get_center().x - tw * 0.5, r.get_center().y + fs * 0.35), str(it[1]), HORIZONTAL_ALIGNMENT_LEFT, -1, fs, fg)
