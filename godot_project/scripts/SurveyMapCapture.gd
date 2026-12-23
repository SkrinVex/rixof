extends RefCounted
class_name SurveyMapCapture
## Survey-map picture the way Rigs of Rods makes it (SurveyMapTextureCreator / SurveyMap::
## CreateTerrainTextures): an orthographic camera looks straight down over the whole terrain
## and renders the real scene — textured terrain, objects, trees, water — once, without
## shadows or sky. Vehicles and grass are not in the picture (camera cull mask: world 1 +
## decor 4; cars live on 2/8, grass on 16). Distance culling of terrain chunks and objects
## is lifted for the capture frames only. The result is cached per map in user://map_cache.

const CACHE_DIR := "user://map_cache"
const CACHE_VERSION := 1
const CULL_MASK := 1 | 4 | (1 << 18)      # the last one is LightingController.SUN_LAYER


static func capture_size(low_gpu: bool = false) -> int:
	# RoR uses 4096; phones and the PC's low presets get 2048 (1 m/px on a 2 km map, 16 MB render target).
	return 2048 if (OS.has_feature("mobile") or low_gpu) else 4096


## `stamp` identifies the map's content (e.g. its manifest's modification time), so a
## re-imported mod gets a fresh picture.
static func cache_path(terrain_id: String, stamp: String, rect: Rect2, px: int) -> String:
	var key := "%s|%s|%s|%d|v%d" % [terrain_id, stamp, str(rect), px, CACHE_VERSION]
	return CACHE_DIR.path_join("%s_%s.png" % [terrain_id.validate_filename(), str(key.hash())])


static func load_cached(terrain_id: String, stamp: String, rect: Rect2, px: int) -> Image:
	var p := cache_path(terrain_id, stamp, rect, px)
	if terrain_id.is_empty() or not FileAccess.file_exists(p):
		return null
	var img := Image.load_from_file(ProjectSettings.globalize_path(p))
	return img if img != null and not img.is_empty() else null


static func save_cached(terrain_id: String, stamp: String, rect: Rect2, px: int, img: Image) -> void:
	if terrain_id.is_empty() or img == null:
		return
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(CACHE_DIR))
	# Drop older captures of this map (other size / version).
	var prefix := terrain_id.validate_filename() + "_"
	var d := DirAccess.open(CACHE_DIR)
	if d != null:
		for f in d.get_files():
			if f.begins_with(prefix):
				d.remove(f)
	img.save_png(ProjectSettings.globalize_path(cache_path(terrain_id, stamp, rect, px)))


## Renders the map picture for `rect` (world x/z). Must be awaited; returns null on failure.
static func capture(main: Node, rect: Rect2, px: int) -> Image:
	if main == null or not main.is_inside_tree() or rect.size.x <= 1.0 or rect.size.y <= 1.0:
		return null
	var tree := main.get_tree()
	var sim: Object = main.sim_node

	# Height range (camera above everything, far plane below everything)
	var hmin := 1e9
	var hmax := -1e9
	for iz in 17:
		for ix in 17:
			var h := float(sim.get_terrain_height_at(rect.position.x + rect.size.x * ix / 16.0, rect.position.y + rect.size.y * iz / 16.0))
			hmin = minf(hmin, h)
			hmax = maxf(hmax, h)
	var cam_y := hmax + 150.0

	var side := maxf(rect.size.x, rect.size.y)
	var vp := SubViewport.new()
	vp.name = "SurveyMapCaptureVP"
	vp.size = Vector2i(px, px)
	vp.world_3d = main.get_viewport().world_3d
	vp.transparent_bg = false
	vp.msaa_3d = Viewport.MSAA_DISABLED
	vp.positional_shadow_atlas_size = 0
	vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	var cam := Camera3D.new()
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.size = side
	cam.keep_aspect = Camera3D.KEEP_HEIGHT
	cam.near = 1.0
	cam.far = cam_y - hmin + 60.0
	cam.cull_mask = CULL_MASK
	cam.environment = _capture_environment(main)
	vp.add_child(cam)
	main.add_child(vp)
	var c := rect.get_center()
	# Looking straight down with -Z (north) at the top of the image, like the map UV.
	cam.global_transform = Transform3D(Basis.from_euler(Vector3(-PI * 0.5, 0.0, 0.0)), Vector3(c.x, cam_y, c.y))
	cam.current = true

	# Lift distance culling + sun shadows for the capture frames only.
	# (The low preset hides minor decor; the map shows it regardless.)
	var restore: Array = []
	var shown: Array = []
	var geoms: Array = []
	for root_name in ["terrain_chunks_root", "terrain_objects_root"]:
		var root: Node = main.get(root_name)
		if root != null:
			geoms.append_array(root.get_children())
	geoms.append(main.get("water_mesh_inst"))
	for ch in geoms:
		if ch is GeometryInstance3D and is_instance_valid(ch) and not ch.has_meta("is_grass"):
			var gi := ch as GeometryInstance3D
			if gi.visibility_range_end > 0.0:
				restore.append([gi, gi.visibility_range_end])
				gi.visibility_range_end = 0.0
			if not gi.visible and gi.has_meta("is_minor_decor"):
				shown.append(gi)
				gi.visible = true
	var sun: DirectionalLight3D = main.get("sun_light")
	var sun_shadow := sun != null and sun.shadow_enabled
	if sun != null:
		sun.shadow_enabled = false

	vp.render_target_update_mode = SubViewport.UPDATE_ONCE
	await RenderingServer.frame_post_draw
	vp.render_target_update_mode = SubViewport.UPDATE_ONCE
	await RenderingServer.frame_post_draw
	var img: Image = vp.get_texture().get_image()

	for r in restore:
		if is_instance_valid(r[0]):
			(r[0] as GeometryInstance3D).visibility_range_end = float(r[1])
	for gi in shown:
		if is_instance_valid(gi):
			(gi as GeometryInstance3D).visible = false
	if sun != null and is_instance_valid(sun):
		sun.shadow_enabled = sun_shadow
	vp.queue_free()

	if img == null or img.is_empty():
		return null
	img.convert(Image.FORMAT_RGB8)
	# Crop the square render to the terrain's aspect ratio.
	if absf(rect.size.x - rect.size.y) > 0.5:
		var w := int(round(px * rect.size.x / side))
		var h := int(round(px * rect.size.y / side))
		img = img.get_region(Rect2i((px - w) / 2, (px - h) / 2, w, h))
	return img


static func _capture_environment(main: Node) -> Environment:
	# The game's look (tonemap, colours) without fog / glow / screen-space effects, plus a
	# steady ambient so night-time loads still give a readable map.
	var env: Environment = null
	var we: WorldEnvironment = main.get("world_env")
	if we != null and we.environment != null:
		env = we.environment.duplicate()
	else:
		env = Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.08, 0.10, 0.12)
	env.fog_enabled = false
	env.volumetric_fog_enabled = false
	env.glow_enabled = false
	env.ssao_enabled = false
	env.ssr_enabled = false
	env.ssil_enabled = false
	env.sdfgi_enabled = false
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(1, 1, 1)
	env.ambient_light_energy = 0.55
	return env
