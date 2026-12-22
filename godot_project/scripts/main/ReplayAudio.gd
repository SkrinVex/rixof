extends "res://scripts/VehicleAudio.gd"
## Separate players and event baselines for the viewer. Reuse loaded samples and the
## player's sound mix without resuming the live engine or changing its damage counters.
const Voices := preload("res://scripts/main/TrafficAudio.gd")
var nearby := Voices.new()
var main: Main
var focus := -1
var _new_segment := true
var _seized := false
var _events: Array[Dictionary] = []
var _saved_cutoff: float
var _saved_gain: float
var _saved_doppler: int


func setup(game: Main) -> void:
	main = game
	_stream_cache = game.vehicle_audio._stream_cache
	_explosion_wav = game.vehicle_audio._explosion_wav
	_fire_wav = game.vehicle_audio._fire_wav
	_puncture_wav = game.vehicle_audio._puncture_wav
	acoustics_enabled = game.audio_acoustics_enabled
	_saved_doppler = main.camera.doppler_tracking
	game.add_child(self)
	add_child(nearby)
	nearby.setup(game)


func _ready() -> void:
	_setup_acoustics_bus()
	_saved_cutoff = _ext_lpf.cutoff_hz
	_saved_gain = AudioServer.get_bus_volume_db(_ext_bus_idx)


func silence() -> void:
	_new_segment = true
	set_paused(true)
	nearby.silence()


func finish() -> void:
	silence()
	_ext_lpf.cutoff_hz = _saved_cutoff
	AudioServer.set_bus_volume_db(_ext_bus_idx, _saved_gain)
	main.camera.doppler_tracking = _saved_doppler
	queue_free()


func bind_events(sounds: Array[Dictionary], start: float) -> void:
	var indices := {}
	for i in main.vehicle_slots.size():
		indices[main.vehicle_slots[i].root.get_instance_id()] = i
	for event in sounds:
		if indices.has(event.id):
			_events.append({"time": event.time - start, "actor": indices[event.id],
				"kind": event.kind, "value": event.value, "position": event.position})


func _play_events(previous: float, cursor: float, speed: float, frame: Dictionary) -> void:
	var horn := false
	for event in _events:
		if event.time >= cursor:
			break
		if event.kind == &"horn":
			horn = event.actor == focus and event.value > 0
		elif event.kind == &"honk" and event.actor == focus:
			horn = cursor - event.time < 0.45
		elif previous <= event.time and frame.visible.has(event.actor):
			match event.kind:
				&"puncture":
					play_tyre_puncture()
				&"honk":
					nearby.honk(event)
				&"crash":
					var pos: Vector3 = event.position
					nearby.crash({"x": pos.x, "y": pos.y, "z": pos.z,
						"entry": main.vehicle_slots[event.actor].entry}, event.value, speed)
	set_horn_active(horn)


func play_frame(frame: Dictionary, previous: float, cursor: float, delta: float, speed: float) -> void:
	if not frame.has("focus"):
		silence()
		return
	if focus != frame.focus:
		silence()
		focus = frame.focus
		load_vehicle_sounds(main.vehicle_slots[focus].entry)
	if _new_segment:
		# Seeking into an already damaged car must not produce an impact or shift.
		_last_gear = frame.gear
		_last_brake_val = frame.brake
		_last_blinker_phase = frame.blinker_phase
		_impact_cooldown = 0
		_airbrake_cooldown = 0
		_seized = frame.engine_seized
		reset_world_damage_baseline()
		set_paused(false)
		_new_segment = false
	var cars := []
	for voice in frame.voices:
		if voice.actor == focus:
			continue
		voice.entry = main.vehicle_slots[voice.actor].entry
		cars.append(voice)
	if not cars.is_empty():
		nearby.update(cars, delta, speed)
	elif not nearby._voices.is_empty():
		nearby.silence(false)
	if frame.traffic_driving:
		# Kinematic traffic has no live powertrain. Match the virtual gearbox used in play.
		frame.rpm = Voices.rpm_for(frame.speed / 3.6, frame.throttle)
		frame.engine_running = true
		frame.wheel_speed_kmh = frame.speed
		frame.grounded_wheels = 4
	_play_events(previous, cursor, speed, frame)
	update_from_telemetry(frame, speed, delta)
	update_fire_audio(frame.fire_intensity)
	if frame.engine_seized and not _seized:
		play_engine_seize()
	_seized = frame.engine_seized
	update_acoustics(false, 0, 0, main.camera.global_position.distance_to(frame.center), delta)


func blast(speed: float) -> void:
	play_explosion()
	if is_instance_valid(_explosion_player):
		_explosion_player.pitch_scale = speed
