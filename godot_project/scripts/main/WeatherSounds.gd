extends RefCounted
## What the weather sounds like: rain outside or drumming on the roof of the cabin, wind, thunder that comes after its flash.
## Recordings by Joseph SARDIN, BigSoundBank.com (CC0), see CREDITS.md.

const DIR := "res://assets/sounds/weather/"
const SOUND_SPEED := 2.9        # s per kilometre
const NEAR := ["thunder_near", "thunder_mid"]
const FAR := ["thunder_far", "thunder_far2"]

var main: Node
var weather: Weather
var _loops := {}                # name -> AudioStreamPlayer
var _claps: Array[AudioStreamPlayer] = []
var _heard := 0.0               # the clock of the weather up to which thunder has been played
var _inside := 0.0


func _init(m: Node, w: Weather) -> void:
	main = m
	weather = w


static func stream(m: Node, title: String, looped: bool) -> AudioStream:
	return m.vehicle_audio._load_wav(DIR + title + ".ogg", looped) if m.vehicle_audio != null else null


func _player(title: String, looped: bool) -> AudioStreamPlayer:
	var p := AudioStreamPlayer.new()
	p.stream = stream(main, title, looped)
	p.bus = "WorldEffects" if AudioServer.get_bus_index("WorldEffects") >= 0 else "Master"
	main.add_child(p)
	return p


func _loop(title: String, gain: float, pitch: float) -> void:
	var p: AudioStreamPlayer = _loops.get(title)
	if p == null:
		if gain <= 0.003:
			return
		p = _player(title, true)
		_loops[title] = p
	if gain <= 0.003:
		if p.playing:
			p.stop()
		return
	p.volume_db = linear_to_db(gain)
	p.pitch_scale = maxf(0.05, pitch)
	if not p.playing:
		p.play(fposmod(weather.clock, maxf(1.0, p.stream.get_length())) if p.stream != null else 0.0)


## Silence while the world stands: nothing falls either.
func tick(delta: float) -> void:
	var rate: float = main.world_rate()
	var quiet: bool = rate <= 0.0 or main.app_state in [main.AppState.MENU, main.AppState.VEHICLE_SELECT, main.AppState.MAP_SELECT]
	var pitch := clampf(rate, 0.25, 1.0)
	_inside = move_toward(_inside, 1.0 if weather.fx.inside else 0.0, delta * 5.0)
	var k := 0.0 if quiet else 1.0
	var rain := weather.rain()
	var open: float = main.sim_node.get_open_sky_for(main.sim_node.get_active_vehicle_index()) if main.sim_node != null and main.sim_node.get_vehicle_count() > 0 else 1.0
	var pour := sqrt(rain)
	_loop("rain", k * pour * lerpf(0.75, 0.16, _inside) * lerpf(0.55, 1.0, open), pitch * lerpf(0.94, 1.03, rain))
	_loop("rain_roof", k * pour * 0.62 * _inside * open, pitch * lerpf(1.06, 0.98, rain))
	var blow := weather.wind().length() / Weather.MAX_WIND
	_loop("wind", k * clampf(pow(blow, 1.35) * 1.1, 0.0, 1.0) * lerpf(0.9, 0.30, _inside), pitch * lerpf(0.72, 1.12, blow))
	_thunder(quiet, pitch)
	for p in _claps:
		p.stream_paused = quiet


func _thunder(quiet: bool, pitch: float) -> void:
	var from := _heard
	_heard = weather.clock
	if quiet or _heard <= from or _heard - from > 1.0:
		return
	for s in weather.strikes:
		var at: float = s[0] + s[3] * SOUND_SPEED
		if at <= from or at > _heard:
			continue
		var near: bool = s[3] < 1.3
		var list: Array = NEAR if near else FAR
		var p := _clap()
		p.stream = stream(main, list[int(s[2] * 97.0) % list.size()], false)
		p.pitch_scale = pitch * lerpf(0.88, 1.10, s[2])
		p.volume_db = linear_to_db(clampf(1.15 / (0.8 + 0.75 * s[3]), 0.15, 1.0) * lerpf(1.0, 0.5, _inside))
		p.play()


func _clap() -> AudioStreamPlayer:
	for p in _claps:
		if not p.playing:
			return p
	if _claps.size() >= 5:
		return _claps[0]
	var p := _player("thunder_near", false)
	_claps.append(p)
	return p
