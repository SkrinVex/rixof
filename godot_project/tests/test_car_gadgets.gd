extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. Cabin light and parking sensors: opt-in, modes, obstacles, saves.
const Gadgets := preload("res://scripts/main/CarGadgets.gd")
var failures := 0
var game: Main
var sim: Node


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func find(file: String) -> Vector2i:
	for i in game.VEHICLE_CATALOG.size():
		for j in game.VEHICLE_CATALOG[i].configs.size():
			if str(game.VEHICLE_CATALOG[i].configs[j].path).get_file() == file:
				return Vector2i(i, j)
	return Vector2i(-1, -1)


## Flat pad with one vehicle standing on it.
func pad(file: String, heights := PackedFloat32Array([0, 0, 0, 0])) -> void:
	sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, heights)
	var at := find(file)
	game.selected_vehicle_idx = at.x
	game.selected_config_idx = at.y
	game._load_initial_vehicle()
	game._set_app_state(Main.AppState.PLAYING)
	sim.set_paused(false)
	sim.set_parking_brake(true)
	sim.step_exact_substeps(3000)
	game._update_all_vehicle_visuals()


func axes() -> Transform3D:
	return sim.get_cabin_mount_for(0, Vector3.ZERO).transform


## Wall across the car, `z` metres behind (+) or ahead (-) of the driver's eyes.
func wall(z: float, x := 0.0, half_width := 2.0) -> void:
	var t := axes()
	var back := Vector3(t.basis.z.x, 0, t.basis.z.z).normalized()
	var right := Vector3(back.z, 0, -back.x)
	var c := t.origin + right * x + back * (z + signf(z) * 0.1)
	sim.add_terrain_collision_box(Vector3(c.x, 0, c.z), Vector3(0, rad_to_deg(atan2(back.x, back.z)), 0),
		Vector3(-half_width, 0, -0.1), Vector3(half_width, 1.4, 0.1), Vector3.ZERO, false, false, Vector3.ONE, "concrete")


func nearest(d: PackedFloat32Array, from: int) -> float:
	var out := INF
	for i in range(from, from + 4):
		if d[i] >= 0.0:
			out = minf(out, d[i])
	return out


func clear(d: PackedFloat32Array) -> bool:
	return d.size() == 8 and is_inf(nearest(d, 0)) and is_inf(nearest(d, 4))


func ticks(n: int) -> void:
	for i in n:
		game.car_gadgets.tick(1.0 / 60.0)


func reverse() -> void:
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	for i in 8:
		if sim.get_current_gear() < 0:
			return
		sim.shift_down()
		sim.step_exact_substeps(1600)


func _run() -> void:
	if OS.get_environment("RIXOF_TEST_PROFILE") != "1" or FileAccess.file_exists(Main.SETTINGS_CFG_PATH):
		push_error("Use an isolated, empty profile")
		quit(1)
		return
	var p := Gadgets.parse("Title\n;rixof_cabin_light #ff0000\n;rixof_parking_sensors\n")
	check(p.light == Color.RED and p.front and p.rear, "Both lines, both ends by default")
	p = Gadgets.parse("; rixof\n  ;RIXOF_Parking_Sensors rear\r\n")
	check(not p.has("light") and p.rear and not p.front, "Rear only, no light")
	check(Gadgets.parse(";rixof_cabin_light nonsense\n").light == Color("ffe0b0") and Gadgets.parse("cabin_light\n").is_empty(), "Bad colour falls back, plain vehicles have nothing")

	game = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	game.set_process(false)
	sim = game.sim_node
	var g = game.car_gadgets

	# Not on vehicles that did not ask.
	pad("kurogane_s86_gt.truck")
	reverse()
	ticks(30)
	check(not g.has_light(0) and not g.has_sensors(0) and g.distances().is_empty() and not game.vehicle_slots[0].has("cabin_lamp"), "S86 has neither")

	pad("kurogane_e36_street.truck")
	check(g.has_light(0) and g.has_sensors(0), "E36 has both")

	# --- light
	ticks(30)
	var lamp = game.vehicle_slots[0].get("cabin_lamp")
	check(lamp != null and not lamp.light.visible, "Lamp fitted, dark with the doors shut")
	sim.set_panel_open_mask_for(0, 4)
	ticks(60)
	check(lamp.light.visible and lamp.level > 0.99, "AUTO lights with a door open")
	sim.set_panel_open_mask_for(0, 0)
	ticks(60)
	check(lamp.level > 0.99, "Stays lit for a moment after the door shuts")
	ticks(240)
	check(not lamp.light.visible, "Then goes out")
	game._on_radial_action("light_cabin")
	ticks(60)
	check(g.light_mode(0) == Gadgets.Light.ON and lamp.light.visible, "ON")
	game._on_radial_action("light_cabin")
	sim.set_panel_open_mask_for(0, 12)
	ticks(120)
	check(g.light_mode(0) == Gadgets.Light.OFF and not lamp.light.visible, "OFF ignores the doors")
	sim.set_panel_open_mask_for(0, 0)

	# --- saves
	game._on_radial_action("parking_sensors")
	check(not g.sensors_on(0), "Sensors switched off")
	var garage = game.garage_saves
	var build: Dictionary = garage.parse_share_text(garage.to_share_text(garage.capture_active()))
	game._on_radial_action("light_cabin")
	game._on_radial_action("parking_sensors")
	check(g.light_mode(0) == Gadgets.Light.AUTO and g.sensors_on(0), "Both back to normal")
	garage.apply_to_active(build)
	check(g.light_mode(0) == Gadgets.Light.OFF and not g.sensors_on(0), "Saved build restores both switches")
	g.cycle_light(0)
	g.toggle_sensors(0)
	game.apply_vehicle_custom_for(0, {"paint": [0.2, 0.3, 0.7, 1.0], "finish": 1})
	check(g.sensors_on(0), "A repaint keeps the sensors")

	# --- obstacles
	check(clear(sim.get_parking_distances_for(0)), "Open flat ground is clear")
	var d: PackedFloat32Array
	var seen := []
	for z in [3.6, 3.3, 3.0]:
		pad("kurogane_e36_street.truck")
		wall(z)
		d = sim.get_parking_distances_for(0)
		seen.append(nearest(d, 4))
		print("  wall %.1f m behind the eyes: %s" % [z, d])
		check(is_inf(nearest(d, 0)), "Wall behind is not in front")
	check(not is_inf(seen[1]) and absf(seen[1] - seen[2] - 0.3) < 0.05, "Rear distance follows the wall")
	seen.clear()
	for z in [-3.0, -2.7]:
		pad("kurogane_e36_street.truck")
		wall(z)
		d = sim.get_parking_distances_for(0)
		seen.append(nearest(d, 0))
		print("  wall %.1f m: %s" % [z, d])
		check(is_inf(nearest(d, 4)), "Wall in front is not behind")
	check(not is_inf(seen[0]) and absf(seen[0] - seen[1] - 0.3) < 0.05, "Front distance follows the wall")
	pad("kurogane_e36_street.truck")
	wall(3.0, -0.8, 0.12)
	d = sim.get_parking_distances_for(0)
	print("  post at the left rear corner: ", d)
	check(d[4] >= 0.0 and (d[7] < 0.0 or d[7] > d[4] + 0.4), "A post is seen by its own side")
	# 12% slope: 4096 m long.
	pad("kurogane_e36_street.truck", PackedFloat32Array([0, 0, 490, 490]))
	d = sim.get_parking_distances_for(0)
	check(clear(d), "A slope under the car is not an obstacle %s" % d)

	# --- another vehicle
	pad("kurogane_e36_street.truck")
	var s86 := find("kurogane_s86_gt.truck")
	check(game._spawn_additional_vehicle(s86.x, s86.y), "Second car")
	var back: Vector3 = axes().basis.z
	back = Vector3(back.x, 0, back.z).normalized()
	sim.move_active_vehicle(sim.get_vehicle_position_for(0) + back * 5.0 - sim.get_vehicle_position_for(1), 0.0)
	sim.set_active_vehicle(0)
	d = sim.get_parking_distances_for(0)
	print("  car behind: ", d)
	check(not is_inf(nearest(d, 4)) and is_inf(nearest(d, 0)), "Another car behind is seen")

	# --- display and beeps
	pad("kurogane_e36_street.truck")
	wall(3.3)
	ticks(1200)
	check(g.distances().is_empty(), "Silent in neutral, however long it stands")
	reverse()
	check(sim.get_current_gear() < 0, "Reverse")
	sim.set_parking_brake(true)
	ticks(3)
	check(g.display != null and g.display.visible and not is_inf(nearest(g.distances(), 4)), "Reverse shows the display")
	for i in 60:
		g.tick(1.0 / 60.0)
		g.display._process(1.0 / 60.0)
	check(g.display.beeps >= 1 and not g.display.solid, "Beeps (%d in a second)" % g.display.beeps)
	g.toggle_sensors(0)
	ticks(3)
	check(not g.display.visible, "Switched off")
	g.toggle_sensors(0)
	ticks(900)
	check(not g.display.visible, "Hides when the car just stands there")

	# --- K-250: rear only, a coupled trailer is not an obstacle
	pad("kurogane_k250_stock.truck")
	wall(-3.4)
	wall(3.9)
	ticks(3)
	reverse()
	ticks(3)
	print("  K-250 between walls: ", g.distances(), " raw ", sim.get_parking_distances_for(0))
	check(g.distances().size() == 8 and is_inf(nearest(g.distances(), 0)) and not is_inf(nearest(g.distances(), 4)), "K-250 has rear sensors only")
	var tow := find("sever107tow.truck")
	var trailer := find("m01.trailer")
	if tow.x < 0 or trailer.x < 0:
		print("Optional official pack unavailable. Skipping the trailer.")
	else:
		pad("sever107tow.truck")
		check(game._spawn_additional_vehicle(trailer.x, trailer.y), "Trailer")
		var hitch := {}
		var pin := {}
		for c in sim.get_coupler_infos():
			if c.actor_idx == 0 and c.is_hook:
				hitch = c
			if c.actor_idx == 1 and c.is_pin:
				pin = c
		sim.move_active_vehicle(hitch.pos - pin.pos, 0)
		var loose: PackedFloat32Array = sim.get_parking_distances_for(0)
		sim.toggle_coupler(0, hitch.coupler_idx)
		var locked: PackedFloat32Array = sim.get_parking_distances_for(0)
		print("  trailer loose ", loose, " coupled ", locked)
		check(not is_inf(nearest(loose, 4)) and is_inf(nearest(locked, 4)), "Only a loose trailer is an obstacle")
	gauge_panel()
	print("CAR GADGETS: %d failures" % failures)
	quit(1 if failures else 0)


## The lamps of an instrument panel are dark until there is a reason to light them.
func gauge_panel() -> void:
	pad("kurogane_k250_stock.truck")
	var m := GaugePanel.of(game.vehicle_slots[0])
	if m == null:
		print("K-250 meshes unavailable. Skipping the instrument panel.")
		return
	var lamps: Array = m.get_meta("gauge_panel")
	var lit := func(name: String) -> bool:
		GaugePanel.tick(game, 0.0)
		return (int(m.get_shader_parameter("lit")) >> lamps.find(name)) & 1 == 1
	sim.set_engine_running(true)
	sim.set_ignition_contact(true)
	sim.set_parking_brake(false)
	sim.set_headlight_mode(0)
	sim.set_blinker_mode(0)
	sim.step_exact_substeps(200)
	GaugePanel.tick(game, 10.0)
	GaugePanel.tick(game, 0.0)
	var idle := lamps.filter(func(l: String) -> bool: return lit.call(l))
	check(idle == ["4wd"], "Panel: with the engine running only 4WD is lit: %s" % [idle])
	sim.set_parking_brake(true)
	sim.set_headlight_mode(2)
	check(lit.call("parking") and lit.call("high") and not lit.call("low"), "Panel: parking brake and high beam")
	sim.toggle_transfer_range()
	sim.toggle_anti_lock_brake()
	check(lit.call("4lo") and lit.call("abs"), "Panel: low range, ABS switched off")
	sim.stop_engine_keep_power()
	check(lit.call("oil") and lit.call("battery"), "Panel: engine off, ignition on")
	sim.set_ignition_contact(false)
	GaugePanel.tick(game, 0.0)
	check(int(m.get_shader_parameter("lit")) == 0 and float(m.get_shader_parameter("glow")) == 0.0, "Panel: dark without ignition")
	sim.set_ignition_contact(true)
	check(lit.call("engine") and lit.call("temp"), "Panel: lamp check when the ignition comes on")
