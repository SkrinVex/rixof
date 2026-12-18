extends Control
class_name SurveyMap
## RoR-style survey map: a small north-up corner view that follows the player
## and a full-terrain overview. The terrain picture is a hillshaded relief
## rendered once per map by the GDExtension (heights + ground models + water),
## so it covers the whole map even when terrain chunks are streamed out.

enum Mode { OFF, SMALL, BIG }

const SMALL_SIZE_FRAC := 0.24      # of viewport height
const SMALL_RANGE_M := 320.0       # world metres shown across the small view
const BIG_SIZE_FRAC := 0.86
const IMAGE_SIZE_DESKTOP := 1024
const IMAGE_SIZE_MOBILE := 512
const REDRAW_INTERVAL := 1.0 / 20.0

var mode: int = Mode.OFF
var main_ref: Node = null           # Main (duck-typed so tests can use a stub)
var map_texture: Texture2D = null
var world_rect := Rect2(0, 0, 1, 1)  # x/z origin + size in world metres
var small_zoom := 1.0               # 0.5..4 multiplier on SMALL_RANGE_M

var _redraw_acc := 0.0
var _small_rect := Rect2()
var _big_rect := Rect2()


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	visible = false


## Re-render the terrain picture. Call after a terrain finished loading.
func rebuild(sim: Object) -> void:
	map_texture = null
	if sim == null or not sim.has_method("render_minimap_image"):
		return
	world_rect = sim.get_terrain_world_rect()
	if world_rect.size.x <= 1.0 or world_rect.size.y <= 1.0:
		return
	var px := IMAGE_SIZE_MOBILE if OS.has_feature("mobile") else IMAGE_SIZE_DESKTOP
	var img: Image = sim.render_minimap_image(px)
	if img == null or img.is_empty():
		return
	img.generate_mipmaps()
	map_texture = ImageTexture.create_from_image(img)
	queue_redraw()


func set_mode(m: int) -> void:
	mode = clampi(m, Mode.OFF, Mode.BIG)
	visible = mode != Mode.OFF
	_layout()
	# Taps are routed by Main._input (it runs before the GUI and the touch controls).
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


func _process(delta: float) -> void:
	if mode == Mode.OFF:
		return
	_redraw_acc += delta
	if _redraw_acc >= REDRAW_INTERVAL:
		_redraw_acc = 0.0
		queue_redraw()


func _layout() -> void:
	if not is_inside_tree():
		return
	var vp := get_viewport_rect().size
	var s := roundf(vp.y * SMALL_SIZE_FRAC)
	var margin := roundf(maxf(14.0, vp.y * 0.03))
	# Top-right, below the status/toast strip.
	_small_rect = Rect2(vp.x - s - margin, margin + roundf(vp.y * 0.09), s, s)
	var b := roundf(minf(vp.x, vp.y) * BIG_SIZE_FRAC)
	_big_rect = Rect2((vp.x - b) * 0.5, (vp.y - b) * 0.5, b, b)


func is_point_in_small_map(p: Vector2) -> bool:
	if mode != Mode.SMALL:
		return false
	_layout()
	return _small_rect.has_point(p)


func zoom_small(factor: float) -> void:
	small_zoom = clampf(small_zoom * factor, 0.25, 4.0)
	queue_redraw()


# ---------------------------------------------------------------- markers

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
	elif sim != null and int(sim.get_vehicle_count()) > 0:
		var idx := int(sim.get_active_vehicle_index())
		out["pos"] = sim.get_vehicle_position_for(idx)
		out["dir"] = sim.get_vehicle_direction_for(idx)
		out["ok"] = true
	return out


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
	draw_rect(dst.grow(3.0), Color(0, 0, 0, 0.55), true)
	draw_rect(dst.grow(1.5), Color(1, 1, 1, 0.18), false, 1.5)


func _draw_terrain(view_world: Rect2, dst: Rect2) -> void:
	draw_rect(dst, Color(0.10, 0.12, 0.14, 0.92), true)
	if map_texture == null:
		return
	# Clip the visible world window against the terrain, then map both ways.
	var clip := view_world.intersection(world_rect)
	if clip.size.x <= 0.0 or clip.size.y <= 0.0:
		return
	var tsz := Vector2(map_texture.get_width(), map_texture.get_height())
	var src := Rect2((clip.position - world_rect.position) / world_rect.size * tsz, clip.size / world_rect.size * tsz)
	var d0 := _map_point(Vector3(clip.position.x, 0, clip.position.y), view_world, dst)
	var d1 := _map_point(Vector3(clip.end.x, 0, clip.end.y), view_world, dst)
	draw_texture_rect_region(map_texture, Rect2(d0, d1 - d0), src, Color(1, 1, 1, 0.96))


func _draw_markers(view_world: Rect2, dst: Rect2, focus: Dictionary, scale_px: float) -> void:
	if main_ref == null:
		return
	var sim: Object = main_ref.get("sim_node")
	# Gas stations
	var gas = main_ref.get("_gas_station_positions")
	if gas is Array:
		for gp in gas:
			var q := _map_point(gp, view_world, dst)
			if dst.has_point(q):
				draw_rect(Rect2(q - Vector2(4, 4) * scale_px, Vector2(8, 8) * scale_px), Color(0.95, 0.80, 0.20), true)
				draw_rect(Rect2(q - Vector2(4, 4) * scale_px, Vector2(8, 8) * scale_px), Color(0, 0, 0, 0.7), false, 1.0)
	# Vehicles (others first so the player's own arrow sits on top)
	if sim != null:
		var active := int(sim.get_active_vehicle_index())
		var walking := bool(main_ref.get("is_walking"))
		for i in range(int(sim.get_vehicle_count())):
			if i == active and not walking:
				continue
			var q := _map_point(sim.get_vehicle_position_for(i), view_world, dst)
			if not dst.has_point(q):
				continue
			var col := Color(0.45, 0.80, 1.0) if i == active else Color(0.92, 0.92, 0.92)
			_draw_arrow(q, sim.get_vehicle_direction_for(i), 6.0 * scale_px, col)
	if bool(focus["ok"]):
		var fq := _map_point(focus["pos"], view_world, dst)
		if dst.has_point(fq):
			var fc := Color(0.35, 1.0, 0.45) if bool(main_ref.get("is_walking")) else Color(1.0, 0.42, 0.18)
			_draw_arrow(fq, focus["dir"], 9.0 * scale_px, fc)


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


func _draw_north(dst: Rect2) -> void:
	var font := get_theme_default_font()
	var fs := int(maxf(10.0, dst.size.y * 0.075))
	draw_string_outline(font, dst.position + Vector2(dst.size.x * 0.5 - fs * 0.3, fs + 2), "N", HORIZONTAL_ALIGNMENT_LEFT, -1, fs, 3, Color(0, 0, 0, 0.8))
	draw_string(font, dst.position + Vector2(dst.size.x * 0.5 - fs * 0.3, fs + 2), "N", HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Color(1, 1, 1, 0.9))


func _draw_small(focus: Dictionary) -> void:
	var dst := _small_rect
	var range_m := SMALL_RANGE_M * small_zoom
	var c: Vector3 = focus["pos"] if bool(focus["ok"]) else Vector3(world_rect.get_center().x, 0, world_rect.get_center().y)
	var view_world := Rect2(c.x - range_m * 0.5, c.z - range_m * 0.5, range_m, range_m)
	_draw_frame(dst)
	_draw_terrain(view_world, dst)
	_draw_markers(view_world, dst, focus, maxf(0.8, dst.size.y / 220.0))
	_draw_north(dst)
	# Scale hint
	var font := get_theme_default_font()
	var fs := int(maxf(9.0, dst.size.y * 0.06))
	var txt := "%d m" % int(range_m)
	draw_string_outline(font, dst.position + Vector2(4, dst.size.y - 4), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, 3, Color(0, 0, 0, 0.8))
	draw_string(font, dst.position + Vector2(4, dst.size.y - 4), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Color(1, 1, 1, 0.85))


func _draw_big(focus: Dictionary) -> void:
	draw_rect(Rect2(Vector2.ZERO, get_viewport_rect().size), Color(0, 0, 0, 0.45), true)
	# Keep the terrain's aspect ratio inside the square slot.
	var dst := _big_rect
	var ar := world_rect.size.x / maxf(1.0, world_rect.size.y)
	if ar > 1.0:
		dst = Rect2(dst.position.x, dst.position.y + (dst.size.y - dst.size.y / ar) * 0.5, dst.size.x, dst.size.y / ar)
	elif ar < 1.0:
		dst = Rect2(dst.position.x + (dst.size.x - dst.size.x * ar) * 0.5, dst.position.y, dst.size.x * ar, dst.size.y)
	_draw_frame(dst)
	_draw_terrain(world_rect, dst)
	_draw_markers(world_rect, dst, focus, maxf(1.0, dst.size.y / 420.0))
	_draw_north(dst)
	var font := get_theme_default_font()
	var fs := int(maxf(11.0, dst.size.y * 0.03))
	var txt := "%d x %d m" % [int(world_rect.size.x), int(world_rect.size.y)]
	draw_string_outline(font, dst.position + Vector2(6, dst.size.y - 6), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, 3, Color(0, 0, 0, 0.8))
	draw_string(font, dst.position + Vector2(6, dst.size.y - 6), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Color(1, 1, 1, 0.9))
