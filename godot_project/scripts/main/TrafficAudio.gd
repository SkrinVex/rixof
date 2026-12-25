extends Node
## 3D sound of the traffic cars: each car's own engine (two soundscript layers cross-faded by
## a virtual gearbox rpm), tyre roll, a horn when the player blocks the road, a crash when one
## is hit. Only the nearest few cars get voices (a small pool, streams cached per vehicle).

const FALLBACK_DIR := "res://assets/vehicles/kurogane_s86/sounds"
const FALLBACK_ENGINE := [[2350.0, "kurogane_s86_4age_low.ogg"], [4150.0, "kurogane_s86_4age_high.ogg"]]
const HEAR_DIST := 110.0
const IDLE_RPM := 850.0
## Top speed of each gear (m/s) for the virtual gearbox.
const GEAR_TOP := [9.0, 16.0, 24.0, 32.0, 42.0, 70.0]

var main: Node
var _va: Node                     # VehicleAudio (its stream loader + cache)
var _voices: Array = []           # {eng: [AudioStreamPlayer3D x2], roll, horn, actor, set: {}, horn_t}
var _crash: Array = []
var _crash_i := 0
var _sets: Dictionary = {}        # entry path -> {eng: [[ref, stream]...], roll, horn, crash}


func setup(m: Node) -> void:
	main = m
	_va = m.vehicle_audio
	name = "TrafficAudio"


func _voice_count() -> int:
	return 4 if int(main.gfx_preset) <= 1 else 6


func _player(bus: String, unit: float, max_d: float) -> AudioStreamPlayer3D:
	var p := AudioStreamPlayer3D.new()
	p.bus = bus
	p.unit_size = unit
	p.max_distance = max_d
	p.attenuation_model = AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE
	p.doppler_tracking = AudioStreamPlayer3D.DOPPLER_TRACKING_IDLE_STEP
	p.volume_db = -80.0
	add_child(p)
	return p


func _ensure_pool() -> void:
	var want := _voice_count()
	while _voices.size() < want:
		_voices.append({"eng": [_player("WorldEngine", 6.0, HEAR_DIST), _player("WorldEngine", 6.0, HEAR_DIST)],
			"roll": _player("WorldEffects", 4.0, 60.0), "horn": _player("WorldEffects", 12.0, 160.0),
			"actor": -1, "set": {}, "horn_t": 0.0})
	while _crash.size() < 2:
		var c := _player("WorldEffects", 10.0, 120.0)
		c.doppler_tracking = AudioStreamPlayer3D.DOPPLER_TRACKING_DISABLED
		_crash.append(c)
	if main.camera != null and main.camera.doppler_tracking == Camera3D.DOPPLER_TRACKING_DISABLED:
		main.camera.doppler_tracking = Camera3D.DOPPLER_TRACKING_IDLE_STEP


## Engine layers / roll / horn / crash streams of one vehicle entry (its soundscript, or the
## built-in car's sounds for mods without one).
func _sound_set(entry: Dictionary) -> Dictionary:
	var key := str(entry.get("path", ""))
	if _sets.has(key):
		return _sets[key]
	var out := {"eng": [], "roll": null, "horn": null, "crash": null, "in_step": false}
	var sounds: Dictionary = entry.get("sounds", {}) if entry.get("sounds") is Dictionary else {}
	var dir := str(entry.get("dir", "")).path_join("sounds")
	var eng: Dictionary = {}
	if sounds.get("engine_scripts") is Array and not (sounds["engine_scripts"] as Array).is_empty():
		eng = sounds["engine_scripts"][0]
	elif sounds.get("engine") is Dictionary:
		eng = sounds["engine"]
	var layers: Array = []
	for ly in eng.get("sounds", []):
		if ly is Dictionary and not bool(ly.get("is_silence", false)) and not str(ly.get("file", "")).to_lower().contains("silence"):
			var st: AudioStream = _va._load_wav(dir.path_join(str(ly["file"])), true)
			if st != null:
				layers.append([maxf(250.0, float(ly.get("ref_pitch", 2000.0))), st])
	layers.sort_custom(func(a, b): return float(a[0]) < float(b[0]))
	if layers.is_empty():
		for ly in FALLBACK_ENGINE:
			var st: AudioStream = _va._load_wav(FALLBACK_DIR.path_join(str(ly[1])), true)
			if st != null:
				layers.append([float(ly[0]), st])
	out["eng"] = _two_of(layers)
	out["in_step"] = bool(eng.get("in_step", false))
	out["roll"] = _first(sounds, "rollin", dir, true, FALLBACK_DIR.path_join("kurogane_s86_rollin.wav"))
	out["horn"] = _first(sounds, "horn", dir, true, FALLBACK_DIR.path_join("kurogane_s86_horn.wav"))
	out["crash"] = _first(sounds, "break", dir, false, FALLBACK_DIR.path_join("kurogane_s86_break.wav"))
	_sets[key] = out
	return out


## A traffic car has two engine players: of a car with many loops, one for low revs and one for driving.
static func _two_of(layers: Array) -> Array:
	if layers.size() <= 2:
		return layers
	var out: Array = []
	for want in [1500.0, 3200.0]:
		var best: Array = layers[0]
		for ly in layers:
			if absf(log(float(ly[0]) / want)) < absf(log(float(best[0]) / want)):
				best = ly
		if not out.has(best):
			out.append(best)
	return out


func _first(sounds: Dictionary, k: String, dir: String, looped: bool, fallback: String) -> AudioStream:
	var sd: Variant = sounds.get(k)
	if sd is Dictionary:
		for it in (sd as Dictionary).get("sounds", []):
			if it is Dictionary:
				var f := str(it.get("file", ""))
				if not f.is_empty() and not f.to_lower().contains("silence"):
					var st: AudioStream = _va._load_wav(dir.path_join(f), looped)
					if st != null:
						return st
	return _va._load_wav(fallback, looped)


## Virtual gearbox: engine rpm for a speed, a bit higher under throttle.
static func rpm_for(v: float, throttle: float) -> float:
	if v < 0.6:
		return IDLE_RPM + throttle * 400.0
	var lo := 0.0
	for top in GEAR_TOP:
		if v <= float(top) or top == GEAR_TOP[GEAR_TOP.size() - 1]:
			var f := clampf((v - lo * 0.62) / maxf(float(top) - lo * 0.62, 1.0), 0.0, 1.25)
			return 1300.0 + f * 3300.0 + throttle * 450.0
		lo = float(top)
	return 3000.0


func update(cars: Array, delta: float, ts: float) -> void:
	_ensure_pool()
	var cam: Camera3D = main.camera
	var ear: Vector3 = cam.global_position if cam != null else Vector3.ZERO
	# Nearest driving cars get the voices; a car keeps its voice while it stays in the set.
	var near: Array = []
	for c in cars:
		if int(c.get("actor", -1)) < 0:
			continue
		var p := Vector3(float(c["x"]), float(c["y"]) + 0.6, float(c["z"]))
		var d := ear.distance_to(p)
		if d < HEAR_DIST:
			near.append([d, c])
	near.sort_custom(func(a, b): return float(a[0]) < float(b[0]))
	near = near.slice(0, _voices.size())
	var wanted := {}
	for it in near:
		wanted[int(it[1]["actor"])] = it[1]
	var free: Array = []
	for v in _voices:
		if not wanted.has(int(v["actor"])):
			_mute(v)
			v["actor"] = -1
			free.append(v)
		else:
			wanted[int(v["actor"])]["_voice"] = v
	for it in near:
		var c: Dictionary = it[1]
		var v: Dictionary = c.get("_voice", {})
		if v.is_empty() or int(v["actor"]) != int(c["actor"]):
			if free.is_empty():
				continue
			v = free.pop_back()
			v["actor"] = int(c["actor"])
			v["set"] = _sound_set(c.get("entry", {}))
			var engs: Array = v["eng"]
			var layers: Array = v["set"]["eng"]
			for k in 2:
				(engs[k] as AudioStreamPlayer3D).stream = (layers[k][1] if k < layers.size() else null)
			(v["roll"] as AudioStreamPlayer3D).stream = v["set"]["roll"]
			(v["horn"] as AudioStreamPlayer3D).stream = v["set"]["horn"]
		c.erase("_voice")
		_drive_voice(v, c, delta, ts)
	for c in cars:
		c.erase("_voice")


func _drive_voice(v: Dictionary, c: Dictionary, delta: float, ts: float) -> void:
	var pos := Vector3(float(c["x"]), float(c["y"]) + 0.6, float(c["z"]))
	var wreck := int(c.get("state", 0)) == 1
	var speed := float(c.get("v", 0.0))
	var throttle := clampf(float(c.get("acc", 0.0)) / 1.4, 0.0, 1.0)
	var rpm := float(c.rpm) if c.has("rpm") else rpm_for(speed, throttle)
	var layers: Array = v["set"].get("eng", [])
	var engs: Array = v["eng"]
	var pitch_ts := clampf(ts, 0.3, 1.0)
	var in_step := bool(v["set"].get("in_step", false))
	for k in 2:
		var p: AudioStreamPlayer3D = engs[k]
		p.global_position = pos
		if wreck or k >= layers.size() or p.stream == null:
			if p.playing:
				p.stop()
			continue
		# Cross-fade: the low layer below the high layer's pitch, the high one above.
		var ref := float(layers[k][0])
		var w := 1.0
		if layers.size() >= 2:
			var r0 := float(layers[0][0])
			var r1 := float(layers[1][0])
			var f := clampf((rpm - r0) / maxf(r1 - r0, 1.0), 0.0, 1.0)
			w = (1.0 - f) if k == 0 else f
		var gain := (0.30 + 0.38 * throttle) * w
		p.volume_db = linear_to_db(maxf(gain, 0.0001))
		# Loops cut to be in step start together and go on together, heard or not (see VehicleAudio._play_in_step).
		p.pitch_scale = clampf(rpm / ref * pitch_ts, 0.05 if in_step else 0.3, 5.0 if in_step else 2.6)
		if (gain > 0.01 or in_step) and not p.playing:
			p.play(0.0 if in_step else randf() * 0.5)
	var roll: AudioStreamPlayer3D = v["roll"]
	roll.global_position = pos
	var rg := clampf(speed * 3.6 * 0.006, 0.0, 0.6)
	if wreck or rg < 0.02 or roll.stream == null:
		if roll.playing:
			roll.stop()
	else:
		roll.volume_db = linear_to_db(rg)
		roll.pitch_scale = clampf((0.75 + speed * 3.6 / 150.0) * pitch_ts, 0.4, 2.0)
		if not roll.playing:
			roll.play()
	var horn: AudioStreamPlayer3D = v["horn"]
	horn.global_position = pos
	v["horn_t"] = maxf(0.0, float(v["horn_t"]) - delta)
	if horn.playing and float(v["horn_t"]) <= 0.0:
		horn.stop()


## A short honk from car `c` (the player is in the way). Returns false when it has no voice.
func honk(c: Dictionary) -> bool:
	for v in _voices:
		if int(v["actor"]) == int(c.get("actor", -2)):
			var horn: AudioStreamPlayer3D = v["horn"]
			if horn.stream == null:
				return false
			horn.volume_db = linear_to_db(0.55)
			horn.play()
			v["horn_t"] = 0.45
			return true
	return false


func crash(c: Dictionary, intensity: float = 1.0, speed := 1.0) -> void:
	_ensure_pool()
	var st: AudioStream = _sound_set(c.get("entry", {})).get("crash")
	if st == null:
		return
	var p: AudioStreamPlayer3D = _crash[_crash_i % _crash.size()]
	_crash_i += 1
	p.stream = st
	p.global_position = Vector3(float(c["x"]), float(c["y"]) + 0.6, float(c["z"]))
	p.volume_db = linear_to_db(clampf(intensity, 0.3, 1.0) * 0.9)
	p.pitch_scale = randf_range(0.9, 1.1) * speed
	p.play()


func _mute(v: Dictionary) -> void:
	for p in v["eng"]:
		if (p as AudioStreamPlayer3D).playing:
			(p as AudioStreamPlayer3D).stop()
	for k in ["roll", "horn"]:
		if (v[k] as AudioStreamPlayer3D).playing:
			(v[k] as AudioStreamPlayer3D).stop()


## Paused / menu / traffic off: everything quiet.
func silence(stop_crashes := true) -> void:
	if stop_crashes:
		for player in _crash:
			player.stop()
	for v in _voices:
		_mute(v)
		v["actor"] = -1
