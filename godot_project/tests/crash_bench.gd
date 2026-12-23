extends SceneTree
## Crash bench: runs a car into obstacles and reports how the body took it. Pictures are optional.
##   xvfb-run -a godot4 --rendering-driver opengl3 --path . -s tests/crash_bench.gd -- car=sever107.truck \
##     runs=wall40,wall70,offset60,pole50,rear30,side45 shots=/out/dir tag=before
## One line per run: speed at the wall, crush (how much shorter the car got), cabin (how far cabin nodes moved
## against each other), torn triangles, and edge stretch of the body mesh (creases show as a high 99th percentile).
var main
var sim
var args := {"car": "sever107.truck", "runs": "wall40,wall70,offset60,pole50", "shots": "", "tag": "run"}
var lane := 0

func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		var kv := a.split("=", true, 1)
		args[kv[0]] = kv[1] if kv.size() > 1 else "1"
	_run.call_deferred()

func box(at: Vector3, dir: Vector3, half: Vector3) -> void:
	sim.add_terrain_collision_box(at, Vector3(0, rad_to_deg(atan2(dir.x, dir.z)), 0), Vector3(-half.x, -1, -half.z),
		Vector3(half.x, half.y * 2.0, half.z), Vector3.ZERO, false, false, Vector3.ONE, "concrete")
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(half.x * 2, half.y * 2, half.z * 2)
	mi.mesh = bm
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.55, 0.5, 0.45, 0.35)
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mi.material_override = m
	root.add_child(mi)
	mi.global_transform = Transform3D(Basis.looking_at(-dir, Vector3.UP), at + Vector3.UP * half.y)

func meshes() -> Array:
	var out := []
	for mi in main.vehicle_slots[sim.get_active_vehicle_index()].flex_instances:
		if is_instance_valid(mi) and mi.visible and mi.mesh != null and mi.mesh.get_surface_count() > 0:
			var a: Array = mi.mesh.surface_get_arrays(0)
			out.append([mi.name, a[Mesh.ARRAY_VERTEX], a[Mesh.ARRAY_INDEX], mi.global_transform])
	return out

func size_of(ms: Array, d: Vector3) -> float:
	var lo := INF
	var hi := -INF
	for m in ms:
		for v: Vector3 in m[1]:
			var x := d.dot(m[3] * v)
			lo = minf(lo, x)
			hi = maxf(hi, x)
	return hi - lo

func compare(rest: Array, now: Array) -> String:
	var torn := 0
	var ratios := PackedFloat32Array()
	for k in rest.size():
		if not str(rest[k][0]).to_lower().contains("body"): continue
		torn += (rest[k][2].size() - now[k][2].size()) / 3
		var idx: PackedInt32Array = rest[k][2]
		var a: PackedVector3Array = rest[k][1]
		var b: PackedVector3Array = now[k][1]
		for t in range(0, idx.size(), 3):
			for e in 3:
				var i := idx[t + e]
				var j := idx[t + (e + 1) % 3]
				var l := a[i].distance_to(a[j])
				if l > 0.01: ratios.append(absf(b[i].distance_to(b[j]) / l - 1.0))
	ratios.sort()
	var n := ratios.size()
	if n == 0: return "no body mesh"
	var bad := 0
	for r in ratios: if r > 0.35: bad += 1
	return "torn=%d stretch50=%.3f stretch90=%.3f stretch99=%.3f bad_edges=%.1f%%" % [torn, ratios[n / 2], ratios[n * 9 / 10], ratios[n * 99 / 100], 100.0 * bad / n]

## all=1: the worst stretched drawn triangles of every part, by how much longer an edge got (metres).
func worst(rest: Array, now: Array) -> void:
	for k in mini(rest.size(), now.size()):
		var a: PackedVector3Array = rest[k][1]
		var b: PackedVector3Array = now[k][1]
		var idx: PackedInt32Array = now[k][2]
		var most := 0.0
		var where := 0
		var long := 0
		for t in range(0, idx.size(), 3):
			for e in 3:
				var i := idx[t + e]
				var j := idx[t + (e + 1) % 3]
				var g := b[i].distance_to(b[j]) - a[i].distance_to(a[j])
				if g > 0.12: long += 1
				if g > most:
					most = g
					where = i
		if most > 0.08 or idx.size() != rest[k][2].size():
			print("PART ", rest[k][0], " longest +%.2f m at rest %s, edges over 12 cm: %d, hidden %d of %d" % [most, a[where], long, (rest[k][2].size() - idx.size()) / 3, rest[k][2].size() / 3])

## film=N: a picture every N * 20 ms while it crashes.
var film_n := 0
func film(run: String, d: Vector3, right: Vector3, s: float) -> void:
	main._update_all_vehicle_visuals()
	var c: Vector3 = sim.get_vehicle_position() + Vector3.UP * 0.2
	main.camera.global_position = c + d * s * 4.6 + right * 3.4 + Vector3.UP * 1.5
	main.camera.look_at(c + d * s * 0.4, Vector3.UP)
	main.camera.fov = 48.0
	main.camera.current = true
	for k in 2: await process_frame
	root.get_texture().get_image().save_png("%s/%s_%s_f%02d.png" % [args.shots, args.tag, run, film_n])
	film_n += 1

func _run() -> void:
	main = load("res://scenes/Main.tscn").instantiate()
	root.add_child(main)
	while not main._startup_ready: await process_frame
	main.boot_splash.skip_immediately()
	main.hardware_notice.skip_immediately()
	main._apply_graphics_preset(2)
	main.mirrors_quality = 0
	main._set_app_state(main.AppState.PLAYING)
	main.set_process(false)
	main.set_physics_process(false)
	main.get_node("UILayer").visible = false
	sim = main.sim_node
	for i in main.VEHICLE_CATALOG.size():
		for j in main.VEHICLE_CATALOG[i].configs.size():
			if str(main.VEHICLE_CATALOG[i].configs[j].path).ends_with("/" + str(args.car)):
				main.selected_vehicle_idx = i
				main.selected_config_idx = j
	main._load_initial_vehicle()
	var home: Vector3 = sim.get_vehicle_position()
	for run: String in str(args.runs).split(","):
		await one(run, home)
	quit()

## How far the rammed car leans away from the hit (degrees) and how high both cars are.
var leans := PackedStringArray()
func lean(right: Vector3, back_to: int) -> void:
	sim.set_active_vehicle(0)
	var up: Vector3 = sim.get_vehicle_up()
	leans.append("%.0f/%.2f/%.1f" % [rad_to_deg(atan2(-up.dot(right), up.y)), sim.get_vehicle_position().y, sim.get_speed_kmh()])
	sim.set_active_vehicle(back_to)

## A second car drives into the side of the first.
func ram(d: Vector3, right: Vector3, speed: float) -> void:
	var p: Vector3 = sim.get_vehicle_position() + right * maxf(45.0, speed * speed * 0.03)
	var cfg: Dictionary = main.VEHICLE_CATALOG[main.selected_vehicle_idx].configs[main.selected_config_idx]
	var idx: int = sim.spawn_additional_vehicle_at(FileAccess.get_file_as_string(str(cfg.path)), str(cfg.path).get_file(), p, 0.0)
	var a: Vector3 = sim.get_vehicle_direction_for(idx)
	sim.set_active_vehicle(idx)
	sim.teleport_active_vehicle(p, atan2(a.cross(-right).y, a.dot(-right)), true)
	sim.step_exact_substeps(1000)
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	sim.set_gearbox_mode(0)
	var hit := false
	for i in 1500:
		var gap: float = (sim.get_vehicle_position_for(idx) - sim.get_vehicle_position_for(0)).dot(right)
		sim.set_throttle(1.0 if absf(sim.get_speed_kmh()) < speed and gap > 4.5 else 0.0)
		# keep it on course: it has to meet the doors
		var off: float = (sim.get_vehicle_position_for(idx) - sim.get_vehicle_position_for(0)).dot(d)
		sim.set_steering(clampf(-off * 0.12 - sim.get_vehicle_direction_for(idx).dot(d) * 2.5, -0.5, 0.5), 0)
		sim.step_exact_substeps(40)
		if gap < 3.6 and not hit:
			hit = true
			print("CRASH  rammed at %.0f km/h, %.1f m ahead of the middle" % [sim.get_speed_kmh(), (sim.get_vehicle_position_for(idx) - sim.get_vehicle_position_for(0)).dot(d)])
		if hit:
			lean(right, idx)
			if sim.get_speed_kmh() < 2.0: break
	print("CRASH  the other car: broken %d deformed %d" % [sim.get_broken_beam_count(), sim.get_deformed_beam_count()])
	print("CRASH  end ", sim.get_vehicle_position_for(idx) - sim.get_vehicle_position_for(0), " dir ", sim.get_vehicle_direction_for(idx), " d ", d, " count ", sim.get_vehicle_count())
	sim.set_active_vehicle(0)

func one(run: String, home: Vector3) -> void:
	var kind := run.rstrip("0123456789")
	var speed := float(run.substr(kind.length()))
	lane += 1
	sim.set_vehicle_spawn_point(home + Vector3(0, 0, (lane - 3) * 14.0), 0.0)
	main._load_initial_vehicle()
	sim.teleport_active_vehicle(home + Vector3(0, 0.1, (lane - 3) * 14.0), 0.0, true)
	sim.step_exact_substeps(1500)
	main._update_all_vehicle_visuals()
	await process_frame
	var rest := meshes()
	var d: Vector3 = sim.get_vehicle_direction()
	d.y = 0
	d = d.normalized()
	var right := d.cross(Vector3.UP)
	var len0 := size_of(rest, d)
	var back := kind == "rear"
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	sim.set_gearbox_mode(0)
	if back:
		for i in 6:
			if sim.get_current_gear() < 0: break
			sim.shift_down()
			sim.step_exact_substeps(200)
	var t := 0
	while absf(sim.get_speed_kmh()) < speed and t < 900 and kind not in ["rest", "side"]:
		if back: sim.set_reverse(true)
		sim.set_throttle(1.0)
		sim.step_exact_substeps(40)
		t += 1
	var p: Vector3 = sim.get_vehicle_position()
	var v0: float = absf(sim.get_speed_kmh())
	var way := -d if back else d
	var at := p + way * 3.6
	at.y = sim.get_terrain_height_at(at.x, at.z)
	match kind:
		"wall", "rear": box(at + way * 0.5, way, Vector3(2.5, 0.9, 0.5))
		"offset": box(at + way * 0.5 + right * 1.35, way, Vector3(1.3, 0.9, 0.5))
		"pole": box(at + way * 0.15 + right * 0.15, way, Vector3(0.14, 1.6, 0.14))
		"side": pass      # see ram(): another car of the same kind comes from the right
		"scrape":         # slides along a wall at a shallow angle: what the paint looks like after that
			var along := way.rotated(Vector3.UP, deg_to_rad(12.0))
			box(at + along * 12.0 + right * 1.6, along, Vector3(0.4, 0.9, 16.0))
		"roll":           # a ramp under the right wheels: the car lands on its side or its roof
			# (the turns go X, Y, Z: a ramp across the heading has to lie along the box's X)
			sim.add_terrain_collision_box(at + way * 4.0 + right * 0.9 + Vector3.UP * 0.6, Vector3(0, rad_to_deg(atan2(-way.z, way.x)), 17.0), Vector3(-4.0, -1, -0.7),
				Vector3(4.0, 0.4, 0.7), Vector3.ZERO, false, false, Vector3.ONE, "concrete")
		"rest": pass      # only stands there: shows what gravity alone does
		"low": box(at + way * 0.5, way, Vector3(2.5, 0.3, 0.5))
	sim.set_throttle(0.0)
	film_n = 0
	if kind == "side": await ram(d, right, speed)
	for i in (250 if kind == "roll" else 50):
		if kind == "scrape": sim.set_throttle(0.4)
		sim.step_exact_substeps(40)
		if args.has("film") and i % int(args.film) == 0: await film(run, d, right, -1.0 if back else 1.0)
		if kind == "side" and i % 3 == 0 or kind == "roll" and i % 12 == 0: lean(right, 0)
	if kind in ["side", "roll"]: print("CRASH  lean/height/speed ", " ".join(leans))
	if kind == "roll":         # back on its wheels, to look at the roof
		sim.move_active_vehicle(-d * 6.0 + right * 6.0 + Vector3.UP * 0.5, 0.0, true)
	sim.set_throttle(0.0)
	sim.set_brake(1.0)
	for i in 30:
		sim.step_exact_substeps(40)
	main._update_all_vehicle_visuals()
	await process_frame
	var now := meshes()
	d = sim.get_vehicle_direction()
	print("CRASH %s %s v=%.0f crush=%.2fm broken=%d deformed=%d %s" % [args.tag, run, v0, len0 - size_of(now, d),
		sim.get_broken_beam_count(), sim.get_deformed_beam_count(), compare(rest, now)])
	if args.has("all"):
		worst(rest, now)
		print("PART open: ", sim.get_interactive_parts_for(0).filter(func(part): return part.is_open).map(func(part): return part.label))
	# where every part of the body ended up: a panel far from the car was torn off
	for m in now:
		if m[1].is_empty(): print("CRASH  empty part ", m[0]); continue
		var c := Vector3.ZERO
		for v: Vector3 in m[1]: c += v
		c = m[3] * (c / m[1].size()) - sim.get_vehicle_position()
		if args.has("parts"): print("PART ", m[0], " ", c)
		if c.length() > 3.0 or not c.is_finite(): print("CRASH  torn off: %s, %.1f m away" % [m[0], c.length()])
	sim.set_brake(0.0)
	if args.has("crew"):       # crew=0: the pictures without the people
		for rig in root.find_children("*", "Skeleton3D", true, false): (rig as Node3D).visible = false
	if args.has("tint"):       # tint=word,word,...: these parts in red, green, blue, yellow, magenta, cyan
		var words := str(args.tint).to_lower().split(",")
		for mi in main.vehicle_slots[sim.get_active_vehicle_index()].flex_instances:
			for k in words.size():
				if is_instance_valid(mi) and str(mi.name).to_lower().contains(words[k]):
					var paint := StandardMaterial3D.new()
					paint.albedo_color = [Color.RED, Color.GREEN, Color.BLUE, Color.YELLOW, Color.MAGENTA, Color.CYAN][k % 6]
					paint.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
					paint.cull_mode = BaseMaterial3D.CULL_DISABLED
					mi.material_override = paint
	if args.has("hide"):       # hide=word: without the parts of this material or name
		for mi in root.find_children("*", "MeshInstance3D", true, false):
			var mat: Material = mi.get_active_material(0) if mi.mesh != null and mi.mesh.get_surface_count() > 0 else null
			if (str(mi.name) + (str(mat.resource_name) if mat else "")).to_lower().contains(str(args.hide).to_lower()): mi.visible = false
	if str(args.shots) != "":
		var c: Vector3 = sim.get_vehicle_position() + Vector3.UP * 0.2
		right = d.cross(Vector3.UP).normalized()
		var s := -1.0 if back else 1.0
		var views := [d * s * 3.6 + right * 2.6 + Vector3.UP * 1.3, right * 5.0 + Vector3.UP * 0.8, d * s * 2.6 - right * 2.4 + Vector3.UP * 2.6]
		var look := d * s * 0.7
		if args.has("close"):
			look = right * 0.6 if kind in ["side", "scrape"] else d * s * 1.5
			views = [look + (right * 2.3 + d * 1.5 + Vector3.UP * 0.8), look + right * 2.4 + Vector3.UP * 0.3, look + right * 1.5 - d * 1.3 + Vector3.UP * 1.3] if kind in ["side", "scrape"] else [look + d * s * 2.0 + right * 1.4 + Vector3.UP * 0.7, look + right * 2.6 + Vector3.UP * 0.4, look + d * s * 1.2 - right * 1.3 + Vector3.UP * 1.6]
		var n := 0
		for off: Vector3 in views:
			main.camera.global_position = c + off
			main.camera.look_at(c + (look if n != 1 or args.has("close") else Vector3.ZERO), Vector3.UP)
			main.camera.fov = 48.0
			main.camera.current = true
			for k in 3: await process_frame
			root.get_texture().get_image().save_png("%s/%s_%s_%d.png" % [args.shots, args.tag, run, n])
			n += 1
	if args.has("drive") and not back: drive_on(d)

## Does the damage reach the wheels: turned round and back along the free run-up, steering straight.
## Only the first run of a call has a lane that is surely free.
func drive_on(d: Vector3) -> void:
	sim.move_active_vehicle(-d * 4.0, PI)
	sim.step_exact_substeps(1500)
	sim.set_gearbox_mode(0)
	sim.set_parking_brake(false)
	sim.set_brake(0.0)
	sim.set_steering(0.0, 0)
	var p: Vector3 = sim.get_vehicle_position()
	var from: Vector3 = sim.get_vehicle_direction()
	var t := 0
	while t < 250 and (sim.get_vehicle_position() - p).length() < 40.0:
		sim.set_throttle(0.6)
		sim.step_exact_substeps(40)
		t += 1
	var way: Vector3 = sim.get_vehicle_position() - p
	print("CRASH  driving on: %.0f m in %.1f s, %.0f km/h, pulled aside by %.2f m, turned by %.1f deg" % [way.length(), t * 0.02, sim.get_speed_kmh(),
		way.dot(from.cross(Vector3.UP)), rad_to_deg(from.signed_angle_to(sim.get_vehicle_direction(), Vector3.UP))])
	print("CRASH  engine running %s, %.0f rpm, gear %d" % [sim.is_engine_running(), sim.get_engine_rpm(), sim.get_current_gear()])
	sim.set_throttle(0.0)
