extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. Water from under the wheels in puddles (none on dry ground), the same in the
## replay; the car wash cleans a car and stops when it leaves; the camera button of the walk controls on phones.
var failures := 0
var game: Main
var sim: RoRSimulationNode


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


func contact(speed: float, extra := {}) -> Dictionary:
	var c := {"wheel_idx": 0, "is_front": true, "pos": sim.get_vehicle_position(), "vel": Vector3(speed, 0, 0), "right": Vector3(0, 0, 1), "width": 0.2, "wheel_speed_ms": speed, "fx_type": 1, "gm_name": "asphalt"}
	c.merge(extra, true)
	return c


## Pieces of water a wheel throws in a second.
func thrown(c: Dictionary) -> int:
	var fx: Node3D = game.tire_effects
	fx.spray.flush(sim)
	fx.spray._owed.clear()
	for i in 30:
		fx._splash("t", c, 1.0 / 30.0)
	return fx.spray.flush(sim).size() / WaterSpray.SIZE


func dirt() -> float:
	var d: Variant = sim.get_dirt_for(0)
	var sum := 0.0
	var bytes: PackedByteArray = d.data if d is Dictionary and d.has("data") else d if d is PackedByteArray else PackedByteArray()
	for b in bytes:
		sum += b
	return sum / maxf(1.0, bytes.size())


func _run() -> void:
	game = load("res://scenes/Main.tscn").instantiate()
	root.add_child(game)
	while not game._startup_ready:
		await process_frame
	game.boot_splash.skip_immediately()
	game.hardware_notice.skip_immediately()
	sim = game.sim_node
	game.traffic.enabled = false
	await game._load_selected_terrain()
	game._load_initial_vehicle()
	game._set_app_state(Main.AppState.PLAYING)
	for i in 20:
		await process_frame
	var fx: Node3D = game.tire_effects
	fx.set_smoke_quality(3)

	check(thrown(contact(15.0)) == 0, "no water on dry ground")
	var slow := thrown(contact(3.0, {"wet": 1.0, "puddle": 1.0}))
	var fast := thrown(contact(16.0, {"wet": 1.0, "puddle": 1.0}))
	var road := thrown(contact(16.0, {"wet": 1.0, "puddle": 0.0}))
	check(slow > 5 and fast > 2 * slow, "a puddle splashes, the more the faster: %d, %d" % [slow, fast])
	check(road > 3 and road < fast / 2, "a wet road only sprays: %d" % road)
	check(thrown(contact(0.2, {"wet": 1.0, "puddle": 1.0, "wheel_speed_ms": 0.2})) == 0, "nothing under a standing wheel")
	check(thrown(contact(16.0, {"wet": 1.0, "puddle": 0.0, "gm_name": "snow", "fx_type": 3})) == 0, "nothing on snow")
	fx.set_smoke_quality(1)
	var low := thrown(contact(16.0, {"wet": 1.0, "puddle": 1.0}))
	check(low > 0 and low < fast * 0.6, "less at low quality: %d" % low)
	fx.set_smoke_quality(0)
	check(fx.spray.multimesh.instance_count == 0, "none with the effects off")
	fx.set_smoke_quality(3)
	fx.pool = func(_at: Vector3) -> float: return 0.1
	check(thrown(contact(8.0, {"gm_name": "mud", "fx_type": 3})) > 5, "water that stands in the mud splashes in dry weather")
	fx.pool = Callable()

	# Drawn, and the same pieces in the replay.
	fx.spray.clear()
	fx._splash("t", contact(16.0, {"wet": 1.0, "puddle": 1.0}), 0.2)
	var pieces: PackedFloat32Array = fx.spray.fresh.duplicate()
	var logged: int = fx.log.events.size()
	fx.log.now = 1.0
	fx._flush_spray(sim)
	check(fx.spray.visible and fx.spray.multimesh.visible_instance_count == pieces.size() / WaterSpray.SIZE, "drawn")
	var rec := ReplayEffects.new(game)
	rec.events = [fx.log.events[-1].duplicate()]
	check(fx.log.events.size() == logged + 1 and rec.events[0][1] == ReplayEffects.Kind.SPLASH, "written down for the replay")
	rec.events[0][0] = 1.0
	var again: Node3D = preload("res://scripts/TireEffects.gd").new()
	game.add_child(again)
	again.set_smoke_quality(3)
	again.play(rec, 0.9, sim)
	check(not again.spray.visible, "the replay: not there yet")
	again.play(rec, 1.05, sim)
	check(again.spray.visible and again.spray.multimesh.visible_instance_count == fx.spray.multimesh.visible_instance_count, "the replay: the same splash")
	check(again.spray.multimesh.get_instance_transform(0).origin == fx.spray.multimesh.get_instance_transform(0).origin, "the replay: in the same place")
	again.play(rec, 3.5, sim)
	check(not again.spray.visible, "the replay: gone again")
	again.play(rec, 1.05, sim)
	check(again.spray.visible, "the replay: there again after going back")
	again.queue_free()

	# Real driving in a downpour.
	game.weather.preset("downpour")
	game.weather.arrive()
	fx.spray.clear()
	var most := 0
	sim.set_ignition_contact(true)
	sim.set_engine_running(true)
	sim.set_parking_brake(false)
	sim.auto_shift_up() if sim.has_method("auto_shift_up") else null
	for i in 240:
		game.weather.tick(1.0 / 30.0)
		sim.set_throttle(1.0)
		sim.step_simulation(1.0 / 30.0)
		fx.update_effects(sim, 1.0 / 30.0)
		most = maxi(most, fx.spray.multimesh.visible_instance_count)
	check(most > 10, "driving in a downpour throws water: %d pieces at %d km/h" % [most, roundi(sim.get_speed_kmh())])
	sim.set_throttle(0.0)
	game.weather.preset("clear")
	game.weather.arrive()
	sim.reset_simulation() if sim.has_method("reset_simulation") else game._load_initial_vehicle()
	for i in 40:
		await process_frame

	# The car wash.
	var at := sim.get_vehicle_position()
	var way := sim.get_vehicle_direction()
	var rot := atan2(way.z, way.x)
	var entry := {"car_wash": [{"x": at.x, "y": at.y - 0.5, "z": at.z, "rot": rot, "half": 3.9, "height": 3.3, "bays": [[-2.0, 2.0]]}], "lamps": [{"at": [at.x, at.y + 3.0, at.z], "color": [1.0, 1.0, 1.0]}]}
	var places: RefCounted = game.map_places
	check(not places.ready() and not places.covers(Vector2(640, 520)), "no wash, no button")
	places.load_map(entry)
	for i in 20:
		await process_frame
	check(places.ready() and places._panel.visible, "in the bay there is a button")
	check(places.covers(places._panel.get_global_rect().get_center()) and game._point_in_top_pills(places._panel.get_global_rect().get_center()), "a finger on it does not turn the camera")
	check(places._lamps.size() == 1 and not places._lamps[0].light.visible, "the lamp is off by day")
	fx.spray.clear()
	places.press()
	check(places.washing > 0.0 and not places._button.visible or places.washing > 0.0, "it starts")
	var saw := false
	var water := 0
	for i in 60:
		await process_frame
		saw = saw or sim.is_washed_for(0)
		water = maxi(water, fx.spray.multimesh.visible_instance_count)
	check(saw and water > 20, "the car is washed, the jets spray: %d" % water)
	check(not places._button.visible and places._label.text.contains("%"), "it says how far it is")
	places.washing = 0.01
	for i in 30:
		await process_frame
	check(places.washing <= 0.0 and not sim.is_washed_for(0) and places.ready(), "it ends and can start again")
	places.press()
	for i in 5:
		await process_frame
	sim.teleport_active_vehicle(at + Vector3(30, 0.5, 0), 0.0, true)
	for i in 30:
		await process_frame
	check(places.washing <= 0.0 and not places._panel.visible, "it stops when the car is gone")
	game.set_time_hours(0.5)
	for i in 30:
		await process_frame
	check(places._lamps[0].light.visible, "the lamp is on at night")
	places.load_map({})
	check(places._lamps.is_empty() and not places.has_wash(), "another map has neither")
	game.set_time_hours(13.0)

	# On foot with touch controls.
	game.enter_walk_mode()
	for i in 10:
		await process_frame
	var b: Button = game.walk_btn_view
	check(b != null and b.get_parent() == game.walk_right_pad, "the walk controls have a camera button")
	game.walk_overlay.visible = true
	game.walk_right_pad.visible = true
	for i in 3:
		await process_frame
	var r := b.get_global_rect()
	check(Rect2(Vector2.ZERO, game.get_viewport().get_visible_rect().size).encloses(r), "it is on the screen")
	check(not r.intersects(game.walk_btn_jump.get_global_rect()) and not r.intersects(game.walk_btn_sprint.get_global_rect()), "it covers no other button")
	var was: bool = game.on_foot.third
	var said := b.text
	b.pressed.emit()
	for i in 3:
		await process_frame
	check(game.on_foot.third != was and b.text != said, "it switches between the two views: %s -> %s" % [said, b.text])
	b.pressed.emit()
	check(game.on_foot.third == was, "and back")
	print("test_spray_and_wash: ", "FAILED %d" % failures if failures else "all passed")
	quit(1 if failures else 0)
