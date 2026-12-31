extends SceneTree
## Pictures of the things people can wear (main/PeopleGear.gd) for the menu, on the crash dummy. Run after a change of
## GearShapes.gd, with a display (xvfb-run is enough), then let the editor import them:
##   godot4 --path godot_project --rendering-driver opengl3 -s ../tools/characters/make_gear_previews.gd
const POSE := preload("res://scripts/main/PersonView.gd").SEAT
const GEAR := preload("res://scripts/main/PeopleGear.gd")
const OUT := "res://assets/characters/gear/"
const SIZE := 128
# Place or thing -> [centre, metres from top to bottom, yaw and pitch of the view in degrees]. Centre: a point of the seat or
# a bone and the way from it.
const VIEW := {
	"head": [Vector3(0, 0.665, -0.20), 0.36, 28, 12],
	"bucket": [Vector3(0, 0.71, -0.20), 0.44, 28, 12],
	"santa": [Vector3(0, 0.71, -0.20), 0.44, 28, 12],
	"cone": [Vector3(0, 0.765, -0.20), 0.54, 28, 12],
	"face": [Vector3(0, 0.655, -0.20), 0.30, 24, 12],
	"neck": [Vector3(0, 0.525, -0.18), 0.28, 28, 12],
	"body": [Vector3(0, 0.30, -0.08), 0.60, 24, 12],
	"elbows": ["forearm.L", Vector3(0, 0.02, 0), 0.34, 118, 12],
	"hands": ["hand.L", Vector3(0.01, 0, 0.05), 0.27, 20, 48],
	"knees": ["shin.L", Vector3(-0.05, -0.08, 0), 0.42, 40, 12],
}


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var vp := SubViewport.new()
	vp.size = Vector2i.ONE * SIZE * 3
	vp.own_world_3d = true
	vp.transparent_bg = true
	vp.msaa_3d = Viewport.MSAA_4X
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(vp)
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0, 0, 0, 0)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.85, 0.88, 0.95)
	env.ambient_light_energy = 0.75
	var we := WorldEnvironment.new()
	we.environment = env
	vp.add_child(we)
	for l: Array in [[Vector3(-38, 40, 0), 1.35], [Vector3(-15, -120, 0), 0.7]]:
		var sun := DirectionalLight3D.new()
		sun.rotation_degrees = l[0]
		sun.light_energy = l[1]
		vp.add_child(sun)
	var cam := Camera3D.new()
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.far = 30
	vp.add_child(cam)
	var rig := OccupantRig.new()
	for s: Dictionary in JSON.parse_string(FileAccess.get_file_as_string("res://assets/characters/skins.json")).skins:
		if s.id == "crash_dummy":
			rig.skin = s
			rig.skin_id = s.id
	vp.add_child(rig)
	for item: String in GEAR.ITEMS:
		rig.wear([item], GEAR.COLORS[GEAR.COLOR])
		rig.grips = {"L": OccupantRig.KNEES, "R": OccupantRig.KNEES}
		rig.apply_state({"nodes": PackedVector3Array(POSE), "scale": 0.92, "head_up": Vector3.UP, "head_fwd": Vector3.BACK})
		var v: Array = VIEW.get(item, VIEW[GEAR.ITEMS[item].place]).duplicate()
		if v[0] is String:
			var bone: Transform3D = rig._skel.global_transform * rig._skel.get_bone_global_pose(rig._bone[v[0]])
			v[1] += bone.origin
			v.pop_front()
		cam.size = v[1]
		cam.look_at_from_position(v[0] + Basis.from_euler(Vector3(-deg_to_rad(v[3]), deg_to_rad(v[2]), 0)) * Vector3(0, 0, 6), v[0])
		for i in 3:
			await process_frame
		await RenderingServer.frame_post_draw
		var img := vp.get_texture().get_image()
		img.resize(SIZE, SIZE, Image.INTERPOLATE_LANCZOS)
		img.save_png(OUT + item + ".png")
		print(item)
	quit()
