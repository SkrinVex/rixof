extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. Snow on tinted windows: it lies on the glass and never on the film, so the wipers take off
## all they reach, in front and behind; from outside it is over the film, from the seat before it.
const CARS := {"vlt_2110_classic": ["smoke", "night"], "vlt_2109_classic": ["night"]}      # not in every checkout
const W := 96
const H := 48

var failures := 0
var game: Main
var sim: RoRSimulationNode


func _initialize() -> void:
	_run.call_deferred()


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func run(seconds: float, draw := true) -> void:
	for i in roundi(seconds * 30.0):
		sim.step_simulation(1.0 / 30.0)
		if draw:
			look()


func look() -> void:
	game.camera.global_position = sim.get_vehicle_position() + Vector3(2, 1, 0)
	game._update_vehicle_lod_visibility()
	game._update_all_vehicle_visuals()


func tint(slot: Dictionary, what: String) -> void:
	var custom: Dictionary = slot.get("custom", {}).duplicate(true)
	custom["parts"] = custom.get("parts", {}).duplicate()
	for spec: Dictionary in game.car_parts._slots(slot):
		if "tint" in str(spec.id):
			custom.parts[spec.id] = what if spec.parts.any(func(p: Dictionary) -> bool: return p.id == what) else spec.stock
	game._vehicle_visuals.apply_vehicle_custom_for(sim.get_active_vehicle_index(), custom)


## Mean snow where no blade comes, and where one does.
func snow(mask: PackedByteArray, img: Image) -> Vector2:
	var d := img.get_data()
	var sum := [0.0, 0.0, 0.0]
	var n := [0, 0, 0]
	for i in mask.size():
		sum[mask[i]] += d[i * 4 + 2] / 255.0
		n[mask[i]] += 1
	return Vector2(sum[1] / maxi(n[1], 1), sum[2] / maxi(n[2], 1))


## What is drawn over a mesh, one material after the other.
func layers(mi: MeshInstance3D) -> Array:
	var out := []
	var m := mi.material_overlay
	while m != null:
		out.append(m)
		m = m.next_pass
	return out


func _run() -> void:
	game = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	while not game._startup_ready:
		await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	game.set_process(false)
	game.set_physics_process(false)
	sim = game.sim_node
	await game._load_selected_terrain()
	game._set_app_state(Main.AppState.PLAYING)
	for car: String in CARS:
		var found := false
		for i in game.VEHICLE_CATALOG.size():
			for j in game.VEHICLE_CATALOG[i].configs.size():
				if str(game.VEHICLE_CATALOG[i].configs[j].path).ends_with("/%s.truck" % car):
					game.selected_vehicle_idx = i
					game.selected_config_idx = j
					found = true
		if not found:
			print("SKIP ", car)
			continue
		for what: String in CARS[car]:
			snowed_in(car, what)
		tinted_later(car, CARS[car][-1])
	print("ALL PASSED" if failures == 0 else "%d FAILED" % failures)
	quit(1 if failures else 0)


func snowed_in(car: String, what: String) -> void:
	var name := "%s, %s film" % [car, what]
	game._load_initial_vehicle()
	var at := sim.get_active_vehicle_index()
	var slot: Dictionary = game.vehicle_slots[at]
	sim.set_ignition_contact(true)
	sim.set_parking_brake(true)
	tint(slot, what)
	game.weather.preset("blizzard")
	game.weather.arrive()
	game.camera_mode = Main.View.ORBIT
	sim.set_wipers_for(at, 0)
	run(25.0, false)
	run(0.1)

	var w: Dictionary = game._dirt.windows(slot)
	var film: Array = w.film.keys().filter(func(mi: MeshInstance3D) -> bool: return mi.visible)
	check(film.size() >= 5 and w.glass.size() >= 5 and w.glass.size() <= 7, "%s: %d films on %d windows" % [name, film.size(), w.glass.size()])
	check(slot.has("dirt") and slot.get("glass", {}).get("on", false), name + ": snow lies on the car and on its glass")
	check(w.film.keys().all(func(mi: MeshInstance3D) -> bool: return mi.material_overlay == null), name + ": none lies on a film, where no blade could take it off")
	var info: Dictionary = sim.get_windscreen_info_for(at)
	var panes := {"windscreen": [int(info.part), slot.glass.pane]}
	if not info.get("rear", {}).is_empty():
		panes["rear window"] = [int(info.rear.part), slot.glass.rear_pane]
	for pane: String in panes:
		var over := layers(slot.flex_instances[panes[pane][0]])
		check(over.size() == 2 and over[1] == panes[pane][1] and bool(over[0].get_shader_parameter("split")), "%s: the %s shows the snow the wipers work on, and no other" % [name, pane])
	var beside: Array = w.glass.filter(func(mi: MeshInstance3D) -> bool: return game._dirt.pane_of(mi, slot).is_empty())
	check(beside.all(func(mi: MeshInstance3D) -> bool: return layers(mi) == [slot.dirt.glass, slot.glass.other]), name + ": the side windows have theirs")
	var before_snow := func(mi: MeshInstance3D) -> bool: return mi.material_override.render_priority < slot.dirt.glass.render_priority
	check(w.all.all(before_snow), name + ": from outside the snow is over glass and film")
	var between: Vector4 = slot.dirt.glass.get_shader_parameter("cabin_film")
	check(between.w > 0.2, "%s: the far windows are seen through the film (%.2f)" % [name, between.w])
	game.camera_mode = Main.View.COCKPIT
	look()
	check(not w.all.any(before_snow) and (slot.dirt.glass.get_shader_parameter("cabin_film") as Vector4).w == 0.0, name + ": from the seat the film is before the snow")

	var thick := snow(info.mask, sim.get_windscreen_image_for(at))
	check(thick.y > 0.4, "%s: much snow has fallen on the windscreen (%.2f)" % [name, thick.y])
	sim.set_wipers_for(at, 3)
	run(5.0)
	var wiped := snow(info.mask, sim.get_windscreen_image_for(at))
	check(wiped.y < 0.08 and wiped.x > thick.x * 0.8, "%s: the wipers take off what they reach (%.2f), the rest stays (%.2f)" % [name, wiped.y, wiped.x])
	game.weather.preset("clear")
	game.weather.arrive()


## Film put on in the configurator while the snow lies on the car.
func tinted_later(car: String, what: String) -> void:
	game._load_initial_vehicle()
	var at := sim.get_active_vehicle_index()
	var slot: Dictionary = game.vehicle_slots[at]
	tint(slot, "clear")
	game.weather.preset("blizzard")
	game.weather.arrive()
	game.camera_mode = Main.View.ORBIT
	run(25.0, false)
	run(0.1)
	var bare: Array = game._dirt.windows(slot).glass.duplicate()
	check(slot.has("dirt") and bare.all(func(mi: MeshInstance3D) -> bool: return mi.material_overlay != null), car + ": snow on the clear windows")
	tint(slot, what)
	run(1.0)
	var w: Dictionary = game._dirt.windows(slot)
	var film: Array = w.film.keys().filter(func(mi: MeshInstance3D) -> bool: return mi.visible)
	check(w.glass == bare and film.size() >= 5 and film.all(func(mi: MeshInstance3D) -> bool: return mi.material_overlay == null), "%s: tinted afterwards, the snow stays on the glass (%d films, %d windows)" % [car, film.size(), w.glass.size()])
	tint(slot, "clear")
	run(0.4)
	check(w.glass.all(func(mi: MeshInstance3D) -> bool: return mi.material_overlay != null) and (slot.dirt.glass.get_shader_parameter("cabin_film") as Vector4).w == 0.0, car + ": the film off again, nothing is left of it")
	game.weather.preset("clear")
	game.weather.arrive()
