extends Node

# Authentic Rigs of Rods .soundscript audio engine (zero hardcode!)
# Plays real per-config vehicle WAVs: multi-layer RPM engine, tire skid, road rollin, wind, starter, shift, break, horn.

var master_volume: float = 0.80
var _stream_cache: Dictionary = {}

var _engine_players: Array = [] # Flat list of all engine AudioStreamPlayer dicts (for mute/stop/test inspection)
var _engine_groups: Array = []  # Multi-script RoR engine groups: [{cfg: Dictionary, entries: [{player, ref_pitch, is_silence}]}]
var _engine_cfg: Dictionary = {}

var _skid_player: AudioStreamPlayer = null
var _rollin_player: AudioStreamPlayer = null
var _wind_player: AudioStreamPlayer = null
var _horn_player: AudioStreamPlayer = null
var _turbo_player: AudioStreamPlayer = null
var _turbo_cfg: Dictionary = {}    # soundscript of the turbo sound (pitch/gain source + factors)
var _turbo_ref_pitch: float = 0.0   # ref pitch of the layer that plays (0 = unpitched)
var _airbrake_player: AudioStreamPlayer = null
var _reverse_beep_player: AudioStreamPlayer = null
var _hydraulics_player: AudioStreamPlayer = null

var _starter_player: AudioStreamPlayer = null
var _shift_player: AudioStreamPlayer = null
var _break_player: AudioStreamPlayer = null
var _blinker_player: AudioStreamPlayer = null
var _explosion_player: AudioStreamPlayer = null
var _seize_player: AudioStreamPlayer = null
var _fire_loop_player: AudioStreamPlayer = null
var _brake_steam_player: AudioStreamPlayer = null
var _puncture_player: AudioStreamPlayer = null
var _air_vent_player: AudioStreamPlayer = null
var _air_comp_player: AudioStreamPlayer = null
var _explosion_wav: AudioStreamWAV = null
var _seize_wav: AudioStream = null
var _fire_wav: AudioStreamWAV = null
var _brake_steam_wav: AudioStreamWAV = null
var _puncture_wav: AudioStreamWAV = null
var _air_vent_wav: AudioStreamWAV = null
var _air_comp_wav: AudioStreamWAV = null

# Dynamic 3D Acoustics (cab muffling, window/door opening, camera distance rolloff)
var acoustics_enabled: bool = true
var _ext_bus_idx: int = -1
var _ext_lpf: AudioEffectLowPassFilter = null
var _acoustics_cutoff_hz: float = 20000.0
var _acoustics_gain_db: float = 0.0

var _horn_active: bool = false
var _last_brake_val: float = 0.0
var _airbrake_cooldown: float = 0.0
var _remote_3d_audio: Dictionary = {} # peer_id -> {eng: AudioStreamPlayer3D, crash: AudioStreamPlayer3D, last_dmg: int, cooldown: float}

var _last_gear: int = 1
var _last_deformed: int = 0
var _last_broken: int = 0
var _last_world_deformed: int = 0
var _last_world_broken: int = 0
var _last_world_actor_count: int = 0
var _world_dmg_synced: bool = false
var last_impact_play_count: int = 0
var _last_blinker_phase: bool = false
var _impact_cooldown: float = 0.0
var _is_paused: bool = true
var _rate := 1.0             # slow motion drags every sound

# Starter sequencing: silence engine completely while starter cranks, then smoothly fade in as ignition catches!
var _starter_mute_timer: float = 0.0
var _engine_fade_in: float = 1.0
var _pending_starter: bool = false
var _cold_crank_phase: float = 0.0

func _ready() -> void:
	_setup_acoustics_bus()
	_setup_mix_buses()
	set_master_volume(master_volume)
	_build_procedural_fx_wavs()

func _setup_acoustics_bus() -> void:
	_ext_bus_idx = AudioServer.get_bus_index("VehicleExterior")
	if _ext_bus_idx < 0:
		_ext_bus_idx = AudioServer.bus_count
		AudioServer.add_bus(_ext_bus_idx)
		AudioServer.set_bus_name(_ext_bus_idx, "VehicleExterior")
		AudioServer.set_bus_send(_ext_bus_idx, "Master")
	_ext_lpf = null
	for i in range(AudioServer.get_bus_effect_count(_ext_bus_idx)):
		var fx := AudioServer.get_bus_effect(_ext_bus_idx, i)
		if fx is AudioEffectLowPassFilter:
			_ext_lpf = fx as AudioEffectLowPassFilter
			break
	if _ext_lpf == null:
		_ext_lpf = AudioEffectLowPassFilter.new()
		_ext_lpf.cutoff_hz = 20000.0
		_ext_lpf.resonance = 0.52
		AudioServer.add_bus_effect(_ext_bus_idx, _ext_lpf, 0)

## Sound mix (Settings -> Audio): engine and effects each have a bus; the local car's go through
## VehicleExterior (cabin / distance muffling), other players' cars straight to Master.
const MIX_BUSES := {"VehEngine": "VehicleExterior", "VehEffects": "VehicleExterior", "WorldEngine": "Master", "WorldEffects": "Master"}
var engine_volume := 1.0
var effects_volume := 1.0

func _setup_mix_buses() -> void:
	for nm in MIX_BUSES.keys():
		if AudioServer.get_bus_index(nm) < 0:
			var i := AudioServer.bus_count
			AudioServer.add_bus(i)
			AudioServer.set_bus_name(i, nm)
			AudioServer.set_bus_send(i, MIX_BUSES[nm])
	set_mix(engine_volume, effects_volume)

## 0..1.5 each (1 = as the vehicle / mod sounds by default).
func set_mix(engine: float, effects: float) -> void:
	engine_volume = clampf(engine, 0.0, 1.5)
	effects_volume = clampf(effects, 0.0, 1.5)
	for nm in MIX_BUSES.keys():
		var i := AudioServer.get_bus_index(nm)
		if i < 0:
			continue
		var v := engine_volume if nm.ends_with("Engine") else effects_volume
		AudioServer.set_bus_mute(i, v <= 0.005)
		AudioServer.set_bus_volume_db(i, linear_to_db(maxf(v, 0.0001)))

func update_acoustics(is_fpv: bool, window_open_frac: float, door_open_frac: float, cam_dist_m: float, delta: float) -> void:
	if _ext_bus_idx < 0 or _ext_lpf == null:
		return
	var target_cutoff := 20000.0
	var target_db := 0.0
	if acoustics_enabled:
		if is_fpv:
			# Inside cabin: cozy soundproofing, opening smoothly as you turn toward the side window, lean out, or open doors!
			var open_w := clampf(maxf(window_open_frac, door_open_frac * 0.92), 0.0, 1.0)
			target_cutoff = lerpf(1550.0, 16500.0, pow(open_w, 0.85))
			target_db = lerpf(-6.2, -0.4, open_w)
		else:
			# Exterior / Orbit / FreeCam / Walk: physical distance attenuation + natural air-absorption LPF
			var d := maxf(1.4, cam_dist_m)
			var ref_d := 4.4
			if d < ref_d:
				# Zooming in close makes the exhaust/engine slightly punchier & crisper
				target_db = clampf(linear_to_db(ref_d / maxf(2.2, d)) * 0.45, 0.0, 2.4)
				target_cutoff = 20000.0
			else:
				var ratio := ref_d / d
				target_db = clampf(linear_to_db(pow(ratio, 0.82)), -26.0, 0.0)
				var air_t := clampf((d - ref_d) / 52.0, 0.0, 1.0)
				target_cutoff = lerpf(19500.0, 1900.0, pow(air_t, 0.72))
	var alpha := clampf(delta * 12.0, 0.08, 1.0)
	_acoustics_cutoff_hz = lerpf(_acoustics_cutoff_hz, target_cutoff, alpha)
	_acoustics_gain_db = lerpf(_acoustics_gain_db, target_db, alpha)
	_ext_lpf.cutoff_hz = clampf(_acoustics_cutoff_hz, 350.0, 20500.0)
	AudioServer.set_bus_volume_db(_ext_bus_idx, _acoustics_gain_db)

func _make_pcm16_wav(samples: PackedFloat32Array, mix_rate: int, looped: bool) -> AudioStreamWAV:
	var n := samples.size()
	var bytes := PackedByteArray()
	bytes.resize(n * 2)
	for i in range(n):
		var v := clampi(int(round(samples[i] * 32767.0)), -32767, 32767)
		bytes[i * 2] = v & 0xFF
		bytes[i * 2 + 1] = (v >> 8) & 0xFF
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = mix_rate
	wav.stereo = false
	wav.data = bytes
	if looped:
		wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
		wav.loop_begin = 0
		wav.loop_end = maxi(n - 1, 0) # inclusive end, see wav_safe_loop_end()
	else:
		wav.loop_mode = AudioStreamWAV.LOOP_DISABLED
	return wav

func _build_procedural_fx_wavs() -> void:
	var sr := 16000
	var rng := RandomNumberGenerator.new()
	rng.seed = 4201337
	# 1. Fuel-tank explosion boom (sub-bass shockwave + filtered roar rumble, ~1.25s)
	var exp_n := int(sr * 1.25)
	var exp_s := PackedFloat32Array()
	exp_s.resize(exp_n)
	var lp1 := 0.0
	var lp2 := 0.0
	var phase := 0.0
	for i in range(exp_n):
		var t := float(i) / float(sr)
		var env := exp(-t * 3.1) * clampf(t / 0.012, 0.0, 1.0)
		var freq := lerpf(72.0, 22.0, clampf(t * 2.2, 0.0, 1.0))
		phase += TAU * freq / float(sr)
		var sub := sin(phase) * exp(-t * 4.5) * 0.72
		var raw_n := rng.randf_range(-1.0, 1.0)
		lp1 += (raw_n - lp1) * (0.18 if t < 0.14 else 0.065)
		lp2 += (lp1 - lp2) * 0.12
		exp_s[i] = clampf((sub + lp2 * 1.65) * env * 1.15, -0.98, 0.98)
	_explosion_wav = _make_pcm16_wav(exp_s, sr, false)

	# 2. Authentic real-world mechanical engine seizure recording (CC0 rod-knock deceleration + hard metal lockup)
	_seize_wav = _load_wav("res://assets/sounds/engine_seize.wav", false)

	# 3. Vehicle fire roar + dry crackles (looped 1.4s)
	var fr_n := int(sr * 1.4)
	var fr_s := PackedFloat32Array()
	fr_s.resize(fr_n)
	var lp_f := 0.0
	for i in range(fr_n):
		var raw_n := rng.randf_range(-1.0, 1.0)
		lp_f += (raw_n - lp_f) * 0.075
		var crackle := (rng.randf_range(0.45, 0.95) * (1.0 if rng.randf() > 0.5 else -1.0)) if rng.randf() < 0.0045 else 0.0
		# Smooth crossfade margins at ends for clickless looping
		var edge := clampf(float(mini(i, fr_n - 1 - i)) / 320.0, 0.0, 1.0)
		fr_s[i] = clampf((lp_f * 1.15 + crackle * 0.35) * edge, -0.90, 0.90)
	_fire_wav = _make_pcm16_wav(fr_s, sr, true)

	# 4. Tyre blowout POP + pressurized air HISS (~0.75s)
	var pn_n := int(sr * 0.75)
	var pn_s := PackedFloat32Array()
	pn_s.resize(pn_n)
	var hp_p := 0.0
	var prev_r := 0.0
	var pop_ph := 0.0
	for i in range(pn_n):
		var t := float(i) / float(sr)
		pop_ph += TAU * lerpf(185.0, 48.0, clampf(t / 0.06, 0.0, 1.0)) / float(sr)
		var pop := sin(pop_ph) * exp(-t * 42.0) * 0.92
		var raw_n := rng.randf_range(-1.0, 1.0)
		hp_p = 0.84 * (hp_p + raw_n - prev_r)
		prev_r = raw_n
		var hiss_env := exp(-t * 4.2) * clampf(t / 0.008, 0.0, 1.0)
		pn_s[i] = clampf(pop + hp_p * hiss_env * 0.75, -0.98, 0.98)
	_puncture_wav = _make_pcm16_wav(pn_s, sr, false)
	# 4. Hot-brake water quench hiss loop (~1.3s high-passed sizzling steam)
	var bs_n := int(sr * 1.3)
	var bs_s := PackedFloat32Array()
	bs_s.resize(bs_n)
	var b_hp := 0.0
	var b_prev := 0.0
	var b_lp := 0.0
	for i in range(bs_n):
		var t := float(i) / float(sr)
		var raw_n := rng.randf_range(-1.0, 1.0)
		b_hp = 0.78 * (b_hp + raw_n - b_prev)
		b_prev = raw_n
		b_lp += (b_hp - b_lp) * 0.42
		var mod := 0.72 + 0.28 * sin(TAU * t * 3.07) * cos(TAU * t * 1.54)
		var xf := 1.0
		if i < 640: xf = float(i) / 640.0
		elif i > bs_n - 640: xf = float(bs_n - i) / 640.0
		bs_s[i] = clampf(b_lp * mod * xf * 0.58, -0.95, 0.95)
	_brake_steam_wav = _make_pcm16_wav(bs_s, sr, true)
	# 5. Pneumatic air suspension dump-valve hiss loop (~0.9s crisp pressurized "PSSSSSHHH!")
	var av_n := int(sr * 0.9)
	var av_s := PackedFloat32Array()
	av_s.resize(av_n)
	var av_hp := 0.0
	var av_prev := 0.0
	var av_lp := 0.0
	for i in range(av_n):
		var raw_n := rng.randf_range(-1.0, 1.0)
		av_hp = 0.86 * (av_hp + raw_n - av_prev)
		av_prev = raw_n
		av_lp += (av_hp - av_lp) * 0.52
		var xf := 1.0
		if i < 512: xf = float(i) / 512.0
		elif i > av_n - 512: xf = float(av_n - i) / 512.0
		av_s[i] = clampf(av_lp * xf * 0.72, -0.95, 0.95)
	_air_vent_wav = _make_pcm16_wav(av_s, sr, true)
	# 6. Pneumatic 12V compressor subtle piston hum loop (~0.6s)
	var ac_n := int(sr * 0.6)
	var ac_s := PackedFloat32Array()
	ac_s.resize(ac_n)
	for i in range(ac_n):
		var t := float(i) / float(sr)
		var f0 := sin(TAU * 90.0 * t) * 0.45 + sin(TAU * 180.0 * t) * 0.28 + sin(TAU * 270.0 * t) * 0.14
		var pulse := 0.75 + 0.25 * sin(TAU * 15.0 * t)
		var xf := 1.0
		if i < 400: xf = float(i) / 400.0
		elif i > ac_n - 400: xf = float(ac_n - i) / 400.0
		ac_s[i] = clampf(f0 * pulse * xf * 0.42, -0.90, 0.90)
	_air_comp_wav = _make_pcm16_wav(ac_s, sr, true)

func _ensure_fx_players() -> void:
	if _explosion_wav != null and (_explosion_player == null or not is_instance_valid(_explosion_player)):
		_explosion_player = _make_player(_explosion_wav, -1.5)
	if _seize_wav != null and (_seize_player == null or not is_instance_valid(_seize_player)):
		_seize_player = _make_player(_seize_wav, -2.5)
	if _fire_wav != null and (_fire_loop_player == null or not is_instance_valid(_fire_loop_player)):
		_fire_loop_player = _make_player(_fire_wav, -80.0)
	if _brake_steam_wav != null and (_brake_steam_player == null or not is_instance_valid(_brake_steam_player)):
		_brake_steam_player = _make_player(_brake_steam_wav, -80.0)
	if _puncture_wav != null and (_puncture_player == null or not is_instance_valid(_puncture_player)):
		_puncture_player = _make_player(_puncture_wav, -2.0)
	if _air_vent_wav != null and (_air_vent_player == null or not is_instance_valid(_air_vent_player)):
		_air_vent_player = _make_player(_air_vent_wav, -80.0)
	if _air_comp_wav != null and (_air_comp_player == null or not is_instance_valid(_air_comp_player)):
		_air_comp_player = _make_player(_air_comp_wav, -80.0)

func play_tyre_puncture() -> void:
	if _is_paused:
		return
	_ensure_fx_players()
	if is_instance_valid(_puncture_player):
		_puncture_player.volume_db = -1.5
		_puncture_player.pitch_scale = randf_range(0.92, 1.08) * _rate
		_puncture_player.play(0.0)

func play_explosion(intensity: float = 1.0) -> void:
	if _is_paused:
		return
	_ensure_fx_players()
	if is_instance_valid(_explosion_player):
		_explosion_player.volume_db = linear_to_db(clampf(0.88 * intensity, 0.2, 1.0))
		_explosion_player.pitch_scale = randf_range(0.92, 1.08) * _rate
		_explosion_player.play(0.0)

func play_engine_seize() -> void:
	if _is_paused:
		return
	if _seize_wav == null:
		_seize_wav = _load_wav("res://assets/sounds/engine_seize.wav", false)
	_ensure_fx_players()
	if is_instance_valid(_seize_player):
		_seize_player.volume_db = -1.0
		_seize_player.pitch_scale = randf_range(0.95, 1.05) * _rate
		_seize_player.play(0.0)

func update_fire_audio(intensity: float) -> void:
	if intensity <= 0.02 and _fire_loop_player == null:
		return
	_ensure_fx_players()
	var gain := clampf(intensity * 0.42, 0.0, 0.45) if intensity > 0.02 else 0.0
	_set_loop_player(_fire_loop_player, gain, 0.95 + intensity * 0.14)

func update_brake_steam_audio(intensity: float) -> void:
	if intensity <= 0.05 and _brake_steam_player == null:
		return
	_ensure_fx_players()
	var gain := clampf(intensity * 0.36, 0.0, 0.38) if intensity > 0.05 else 0.0
	_set_loop_player(_brake_steam_player, gain, (0.94 + intensity * 0.24) * _rate)

func set_master_volume(vol: float) -> void:
	master_volume = clampf(vol, 0.0, 1.0)
	var bus := AudioServer.get_bus_index("Master")
	if bus >= 0:
		AudioServer.set_bus_mute(bus, master_volume <= 0.005)
		if master_volume > 0.005:
			AudioServer.set_bus_volume_db(bus, linear_to_db(master_volume))

# Godot mixes WAV loops up to and including loop_end, so the last valid value is frames - 1.
# loop_end == frames reads one sample past the buffer; on Android that faults whenever the
# buffer ends on a page boundary (native crash in the AudioTrack thread with some mod sounds).
static func wav_safe_loop_end(wav: AudioStreamWAV) -> int:
	var frames := int(round(wav.get_length() * float(wav.mix_rate)))
	return maxi(frames - 1, 0)

func _load_wav(path: String, looped: bool) -> AudioStream:
	if path.is_empty():
		return null
	var key := path + ("|L" if looped else "|O")
	if _stream_cache.has(key):
		return _stream_cache[key]
	var res: AudioStream = null
	if not path.begins_with("res://assets/official/") and ResourceLoader.exists(path):
		var loaded := ResourceLoader.load(path)
		if loaded is AudioStream:
			res = loaded
	if res == null and FileAccess.file_exists(path):
		# Runtime WAV / OGG loader for user-imported mods in user://mods/
		var low_p := path.to_lower()
		if low_p.ends_with(".wav"):
			var wav_dyn := AudioStreamWAV.load_from_file(path)
			if wav_dyn != null:
				res = wav_dyn
		elif low_p.ends_with(".ogg"):
			var ogg_dyn := AudioStreamOggVorbis.load_from_file(path)
			if ogg_dyn != null:
				res = ogg_dyn
	if res == null:
		return null
	var st: AudioStream = res
	if res is AudioStreamWAV:
		var dup: AudioStreamWAV = (res as AudioStreamWAV).duplicate()
		if looped:
			dup.loop_mode = AudioStreamWAV.LOOP_FORWARD
			dup.loop_begin = 0
			dup.loop_end = wav_safe_loop_end(dup)
		else:
			dup.loop_mode = AudioStreamWAV.LOOP_DISABLED
		st = dup
	elif res is AudioStreamOggVorbis:
		var dup_o: AudioStreamOggVorbis = (res as AudioStreamOggVorbis).duplicate()
		dup_o.loop = looped
		st = dup_o
	_stream_cache[key] = st
	return st

func _make_player(stream: AudioStream, initial_db: float = -80.0, bus_name: String = "VehEffects") -> AudioStreamPlayer:
	var p := AudioStreamPlayer.new()
	p.stream = stream
	p.volume_db = initial_db
	p.bus = bus_name if AudioServer.get_bus_index(bus_name) >= 0 else "Master"
	add_child(p)
	return p

func _stop_engine_players() -> void:
	for ep in _engine_players:
		var p: AudioStreamPlayer = ep["player"]
		if is_instance_valid(p) and p.playing:
			p.stop()

func stop_engine_audio() -> void:
	_starter_mute_timer = 0.0
	_engine_fade_in = 0.0
	if is_instance_valid(_starter_player) and _starter_player.playing:
		_starter_player.stop()
	_stop_engine_players()

func clear_sounds() -> void:
	for c in get_children():
		if c is AudioStreamPlayer:
			(c as AudioStreamPlayer).stop()
			c.queue_free()
	_engine_players.clear()
	_engine_groups.clear()
	_engine_cfg = {}
	_skid_player = null
	_rollin_player = null
	_wind_player = null
	_horn_player = null
	_turbo_player = null
	_turbo_cfg = {}
	_turbo_ref_pitch = 0.0
	_airbrake_player = null
	_reverse_beep_player = null
	_hydraulics_player = null
	_starter_player = null
	_shift_player = null
	_break_player = null
	_blinker_player = null
	_explosion_player = null
	_seize_player = null
	_fire_loop_player = null
	_brake_steam_player = null
	_puncture_player = null
	_air_vent_player = null
	_air_comp_player = null
	_horn_active = false
	_last_brake_val = 0.0
	_airbrake_cooldown = 0.0
	_last_blinker_phase = false
	_starter_mute_timer = 0.0
	_engine_fade_in = 1.0

func _ensure_fallback_break_player() -> void:
	if _break_player == null or not is_instance_valid(_break_player):
		var fb_st := _load_wav("res://assets/vehicles/kurogane_s86/sounds/kurogane_s86_break.wav", false)
		if fb_st != null:
			_break_player = _make_player(fb_st, -4.0)

func _ensure_motion_fallback_players(entry: Dictionary) -> void:
	var cat := str(entry.get("category", "")).to_lower()
	var dt := str(entry.get("drivetrain", "")).to_upper()
	if cat == "prop" or dt == "PROP":
		return
	if _rollin_player == null:
		var st_r := _load_wav("res://assets/vehicles/kurogane_s86/sounds/kurogane_s86_rollin.wav", true)
		if st_r != null:
			_rollin_player = _make_player(st_r, -80.0)
	if _skid_player == null:
		var st_sk := _load_wav("res://assets/vehicles/kurogane_s86/sounds/kurogane_s86_skid.wav", true)
		if st_sk != null:
			_skid_player = _make_player(st_sk, -80.0)
	if _wind_player == null:
		var st_w := _load_wav("res://assets/vehicles/kurogane_s86/sounds/kurogane_s86_wind.wav", true)
		if st_w != null:
			_wind_player = _make_player(st_w, -80.0)

func _load_default_motorized_fallback(entry: Dictionary) -> void:
	var cat := str(entry.get("category", "")).to_lower()
	var dt := str(entry.get("drivetrain", "")).to_upper()
	var eng_t := str(entry.get("engine_type", "")).to_lower()
	if cat == "prop" or cat == "trailer" or dt == "PROP" or dt == "TRAILER" or dt == "FREEWHEEL" or eng_t == "none":
		return
	var title_low := str(entry.get("name", entry.get("label", ""))).to_lower()
	var mass_kg := int(entry.get("mass_kg", 0))
	var is_heavy := (
		mass_kg >= 4500 or
		title_low.find("crane") != -1 or title_low.find("terex") != -1 or title_low.find("volvo") != -1 or
		title_low.find("komatsu") != -1 or title_low.find("scania") != -1 or title_low.find("truck") != -1 or
		title_low.find("loader") != -1 or title_low.find("grader") != -1 or title_low.find("bus") != -1 or
		title_low.find("stacker") != -1 or title_low.find("excavator") != -1
	)
	var base_dir := "res://assets/vehicles/kurogane_k250/sounds" if is_heavy else "res://assets/vehicles/kurogane_e36/sounds"
	var layer_specs: Array = (
		[[690.0, "kurogane_k250_engine_690.wav"], [1600.0, "kurogane_k250_engine_1600.wav"], [2900.0, "kurogane_k250_engine_2900.wav"]]
		if is_heavy else
		[[950.0, "kurogane_e36_engine_950.wav"], [2200.0, "kurogane_e36_engine_2200.wav"], [4500.0, "kurogane_e36_engine_4500.wav"]]
	)
	var entries: Array = []
	for ls in layer_specs:
		var st := _load_wav(base_dir.path_join(str(ls[1])), true)
		if st != null:
			var p := _make_player(st, -40.0, "VehEngine")
			var rec := {"player": p, "ref_pitch": float(ls[0]), "is_silence": false}
			entries.append(rec)
			_engine_players.append(rec)
	if not entries.is_empty():
		var fb_cfg := {"pitch_source": "engine_rpm", "pitch_factors": [0.0, 1.0], "gain_source": "", "gain_factors": [0.35, 0.45]}
		if _engine_cfg.is_empty():
			_engine_cfg = fb_cfg
		_engine_groups.append({"cfg": fb_cfg, "entries": entries})
	if _starter_player == null:
		var st_s := _load_wav(base_dir.path_join("kurogane_k250_starter.ogg" if is_heavy else "kurogane_e36_starter.ogg"), false)
		if st_s != null:
			_starter_player = _make_player(st_s, -7.0, "VehEngine")
	if _horn_player == null:
		var st_h := _load_wav(base_dir.path_join("kurogane_k250_horn.wav" if is_heavy else "kurogane_e36_horn.wav"), true)
		if st_h != null:
			_horn_player = _make_player(st_h, -8.0)
	_ensure_motion_fallback_players(entry)

func load_vehicle_sounds(entry: Dictionary, play_starter_now: bool = false) -> void:
	clear_sounds()
	var snd_dir := str(entry.get("dir", "")).path_join("sounds")
	var sounds: Dictionary = entry.get("sounds", {})
	if sounds.is_empty():
		# Motorized mods without custom soundscripts receive built-in engine sound;
		# engineless wheeled vehicles (Freewheel cart/chair, trailers) still get rolling/wind/crash audio!
		_load_default_motorized_fallback(entry)
		_ensure_motion_fallback_players(entry)
		_ensure_fallback_break_player()
		if play_starter_now and not _engine_groups.is_empty():
			play_starter()
		return

	# 1. Engine soundscripts (supports BOTH single-script vehicles AND multi-script V8 diesel trucks!)
	var eng_scripts: Array = []
	if sounds.has("engine_scripts") and sounds["engine_scripts"] is Array and not (sounds["engine_scripts"] as Array).is_empty():
		eng_scripts = sounds["engine_scripts"]
	elif sounds.has("engine") and sounds["engine"] is Dictionary:
		eng_scripts = [sounds["engine"]]

	for sc in eng_scripts:
		if not (sc is Dictionary):
			continue
		var sc_cfg: Dictionary = (sc as Dictionary).duplicate(true)
		if _engine_cfg.is_empty():
			_engine_cfg = sc_cfg
		var layers: Array = (sc_cfg.get("sounds", []) as Array).duplicate()
		layers.sort_custom(func(a, b): return float(a.get("ref_pitch", 0.0)) < float(b.get("ref_pitch", 0.0)))
		var entries: Array = []
		var has_real_sound := false
		for ly in layers:
			var wf: String = str(ly.get("file", ""))
			var is_sil: bool = bool(ly.get("is_silence", false)) or (wf.to_lower().find("silence") != -1)
			var ref_p: float = float(ly.get("ref_pitch", 2000.0))
			if is_sil:
				entries.append({"player": null, "ref_pitch": ref_p, "is_silence": true})
			else:
				var st := _load_wav(snd_dir.path_join(wf), true)
				if st != null:
					var p := _make_player(st, -40.0, "VehEngine")
					var rec := {"player": p, "ref_pitch": maxf(250.0, ref_p), "is_silence": false}
					entries.append(rec)
					_engine_players.append(rec)
					has_real_sound = true
		if has_real_sound:
			_engine_groups.append({"cfg": sc_cfg, "entries": entries})

	# Helper: pick first non-silence WAV from a soundscript dict
	var pick_sound_file := func(sd: Dictionary, prefer_start: bool = false) -> String:
		if prefer_start and sd.get("start_sound") is Dictionary:
			var sf: String = str(sd["start_sound"].get("file", ""))
			if not sf.is_empty() and sf.to_lower().find("silence") == -1:
				return sf
		for it in (sd.get("sounds", []) as Array):
			if it is Dictionary:
				var f: String = str((it as Dictionary).get("file", ""))
				if not f.is_empty() and f.to_lower().find("silence") == -1:
					return f
		if sd.get("start_sound") is Dictionary:
			return str(sd["start_sound"].get("file", ""))
		return ""

	# 2. Tire Skid (looped)
	if sounds.has("skid"):
		var wf: String = pick_sound_file.call(sounds["skid"], true)
		var st := _load_wav(snd_dir.path_join(wf), true)
		if st != null:
			_skid_player = _make_player(st, -80.0)

	# 3. Rolling Tire / Road Noise (looped — skips silence anchors!)
	if sounds.has("rollin"):
		var wf: String = pick_sound_file.call(sounds["rollin"], false)
		var st := _load_wav(snd_dir.path_join(wf), true)
		if st != null:
			_rollin_player = _make_player(st, -80.0)

	# 4. Wind (looped)
	if sounds.has("wind"):
		var wf: String = pick_sound_file.call(sounds["wind"], false)
		var st := _load_wav(snd_dir.path_join(wf), true)
		if st != null:
			_wind_player = _make_player(st, -80.0)

	# 5. Horn (looped while held; fallback to Scania/Accord horn if present)
	if sounds.has("horn"):
		var wf: String = pick_sound_file.call(sounds["horn"], false)
		var st := _load_wav(snd_dir.path_join(wf), true)
		if st != null:
			_horn_player = _make_player(st, -8.0)

	# 5b. Custom Mod SoundSources: Turbo, Airbrake, Reverse Beeper, Hydraulics
	if sounds.has("turbo"):
		var wf: String = pick_sound_file.call(sounds["turbo"], false)
		var st := _load_wav(snd_dir.path_join(wf), true)
		if st != null:
			_turbo_player = _make_player(st, -80.0, "VehEngine")
			_turbo_cfg = sounds["turbo"] if sounds["turbo"] is Dictionary else {}
			_turbo_ref_pitch = 0.0
			for it in (_turbo_cfg.get("sounds", []) as Array):
				if it is Dictionary and str((it as Dictionary).get("file", "")) == wf:
					_turbo_ref_pitch = maxf(0.0, float((it as Dictionary).get("ref_pitch", 0.0)))
					break
	if sounds.has("airbrake"):
		var wf: String = pick_sound_file.call(sounds["airbrake"], true)
		var st := _load_wav(snd_dir.path_join(wf), false)
		if st != null:
			_airbrake_player = _make_player(st, -10.0)
	if sounds.has("reverse_beep"):
		var wf: String = pick_sound_file.call(sounds["reverse_beep"], false)
		var st := _load_wav(snd_dir.path_join(wf), true)
		if st != null:
			_reverse_beep_player = _make_player(st, -14.0)
	if sounds.has("hydraulics"):
		var wf: String = pick_sound_file.call(sounds["hydraulics"], false)
		var st := _load_wav(snd_dir.path_join(wf), true)
		if st != null:
			_hydraulics_player = _make_player(st, -80.0)

	# 6. One-shots: Starter, Shift, Crash/Break
	if sounds.has("starter"):
		var st_d: Dictionary = sounds["starter"]
		# Prefer main crank loop sound (e.g. ScaniaRstart.wav 0.85s) if present, else start_sound
		var wf: String = pick_sound_file.call(st_d, false)
		if wf.is_empty():
			wf = pick_sound_file.call(st_d, true)
		var st := _load_wav(snd_dir.path_join(wf), false)
		if st != null:
			_starter_player = _make_player(st, -7.0, "VehEngine")

	if sounds.has("shift"):
		var sh_d: Dictionary = sounds["shift"]
		var wf := str(sh_d["start_sound"].get("file", "")) if sh_d.get("start_sound") is Dictionary else ""
		var st := _load_wav(snd_dir.path_join(wf), false)
		if st != null:
			_shift_player = _make_player(st, -9.0)

	if sounds.has("break"):
		var br_d: Dictionary = sounds["break"]
		var wf := ""
		if not (br_d.get("sounds", []) as Array).is_empty():
			wf = str(br_d["sounds"][0].get("file", ""))
		elif br_d.get("start_sound") is Dictionary:
			wf = str(br_d["start_sound"].get("file", ""))
		var st := _load_wav(snd_dir.path_join(wf), false)
		if st != null:
			_break_player = _make_player(st, -4.0)
	if _engine_groups.is_empty():
		_load_default_motorized_fallback(entry)
	_ensure_motion_fallback_players(entry)
	_ensure_fallback_break_player()

	# 7. Authentic upstream RoR Turn Signal Relay Click (interior relay -> always crisp on Master bus!)
	var ts_st := _load_wav("res://assets/sounds/default_turn_signal.wav", false)
	if ts_st != null:
		_blinker_player = _make_player(ts_st, -14.0, "WorldEffects")

	_last_gear = 1
	_last_deformed = 0
	_last_broken = 0
	_last_blinker_phase = false

	if play_starter_now:
		play_starter()

func reset_world_damage_baseline() -> void:
	_world_dmg_synced = false
	_last_world_deformed = 0
	_last_world_broken = 0
	_last_world_actor_count = 0

func play_starter() -> void:
	# Silence engine & motion loops FIRST so starter cranks cleanly before ignition fires!
	_stop_engine_players()
	for lp in [_skid_player, _rollin_player, _wind_player]:
		if is_instance_valid(lp) and (lp as AudioStreamPlayer).playing:
			(lp as AudioStreamPlayer).stop()
	_last_deformed = 0
	_last_broken = 0

	if _starter_player != null and is_instance_valid(_starter_player):
		var st_len := 0.65
		if _starter_player.stream != null:
			st_len = maxf(0.35, _starter_player.stream.get_length())
		_starter_mute_timer = clampf(st_len * 0.85, 0.42, 0.95)
		_engine_fade_in = 0.0
		if not _is_paused:
			_pending_starter = false
			_starter_player.stop()
			_starter_player.play(0.0)
		else:
			_pending_starter = true
	else:
		_pending_starter = false
		_starter_mute_timer = 0.0
		_engine_fade_in = 1.0

func is_starter_cranking() -> bool:
	return _starter_mute_timer > 0.0

func set_horn_active(active: bool) -> void:
	_horn_active = active
	if not active and is_instance_valid(_horn_player) and _horn_player.playing:
		_horn_player.stop()

func set_paused(paused: bool) -> void:
	_is_paused = paused
	if paused:
		_stop_engine_players()
		if is_instance_valid(_starter_player) and _starter_player.playing:
			_starter_player.stop()
		for lp in [_skid_player, _rollin_player, _wind_player, _horn_player, _turbo_player, _reverse_beep_player, _hydraulics_player, _fire_loop_player, _brake_steam_player,
				_shift_player, _break_player, _blinker_player, _explosion_player, _seize_player, _puncture_player, _airbrake_player, _air_vent_player, _air_comp_player]:
			if is_instance_valid(lp) and (lp as AudioStreamPlayer).playing:
				(lp as AudioStreamPlayer).stop()
		for pid in _remote_3d_audio:
			var rec: Dictionary = _remote_3d_audio[pid]
			var eng3d: AudioStreamPlayer3D = rec.get("eng")
			if is_instance_valid(eng3d) and eng3d.playing:
				eng3d.stop()
	elif _pending_starter:
		_pending_starter = false
		play_starter()

## Mix level of a soundscript-driven turbo relative to the other loops (engine groups peak at 0.8).
const TURBO_MIX := 0.55

## Upstream SoundScriptManager::modulate + SoundScriptInstance::setPitch for a turbo soundscript driven by
## "turbo_rpm": value -> square*v^2 + multiplier*v + offset (factors are [offset, multiplier, square]);
## pitch scale = value / ref pitch; below ref/3 the sound fades out and is cut at ref/5. Returns {} when the
## script is not turbo-driven or the native library gives no turbo speed (older build).
static func turbo_modulation(cfg: Dictionary, ref_pitch: float, turbo_rpm: float) -> Dictionary:
	if cfg.is_empty() or turbo_rpm < 0.0:
		return {}
	var p_src := str(cfg.get("pitch_source", ""))
	var g_src := str(cfg.get("gain_source", ""))
	if p_src != "turbo_rpm" and g_src != "turbo_rpm":
		return {}
	var v := turbo_rpm
	var pitch_scale := 1.0
	var cutoff := 1.0
	if p_src == "turbo_rpm":
		var pf: Array = cfg.get("pitch_factors", [0.0, 1.0])
		var pv := maxf(0.0, _poly(pf, v, 0.0, 1.0))
		if ref_pitch > 0.0:
			pitch_scale = pv / ref_pitch
			if pv < ref_pitch / 5.0:
				cutoff = 0.0
			elif pv < ref_pitch / 3.0:
				cutoff = (pv - ref_pitch / 5.0) / (ref_pitch / 3.0 - ref_pitch / 5.0)
	var gain := 1.0
	if g_src == "turbo_rpm":
		var gf: Array = cfg.get("gain_factors", [0.0, 1.0])
		gain = clampf(_poly(gf, v, 0.0, 1.0), 0.0, 1.0)
	return {"gain": gain * cutoff, "pitch": pitch_scale}

static func _poly(f: Array, v: float, def_offset: float, def_mul: float) -> float:
	var off := float(f[0]) if f.size() >= 1 else def_offset
	var mul := float(f[1]) if f.size() >= 2 else def_mul
	var sq := float(f[2]) if f.size() >= 3 else 0.0
	return v * v * sq + v * mul + off

## Layers cut to be at the same point of the engine cycle ("in_step", tools/audio) start together and all go on, heard or
## not: layers that are not in step cancel each other out where they cross-fade, and a player that joins later cannot hit
## the point (its position is known to 128 samples only). Locked, so that no mix falls between two of them.
func _play_in_step(layers: Array) -> void:
	AudioServer.lock()
	var start := layers.any(func(l): return not l[0].playing)
	for l in layers:
		var p: AudioStreamPlayer = l[0]
		p.pitch_scale = clampf(l[2], 0.02, 16.0)
		p.volume_db = linear_to_db(clampf(l[1], 0.0001, 1.0))
		if start:
			p.play()
	AudioServer.unlock()

func _set_loop_player(p: AudioStreamPlayer, gain: float, pitch: float) -> void:
	if p == null or not is_instance_valid(p):
		return
	if gain <= 0.008 or _is_paused:
		if p.playing:
			p.stop()
		return
	p.pitch_scale = clampf(pitch, 0.25, 3.2)
	p.volume_db = linear_to_db(clampf(gain, 0.001, 1.0))
	if not p.playing:
		p.play()

func update_from_telemetry(t: Dictionary, time_scale: float, delta: float, is_interior_cam: bool = false) -> void:
	if _is_paused:
		return
	_impact_cooldown = maxf(0.0, _impact_cooldown - delta)

	var ts := clampf(time_scale, 0.20, 1.0)
	_rate = ts
	var eng_running := bool(t.get("engine_running", true))
	var has_contact := bool(t.get("has_contact", true))
	var has_light_power := bool(t.get("has_light_power", has_contact))
	var starter_act := bool(t.get("starter_active", false))
	var blk_mode := int(t.get("blinker_mode", 0))
	var blk_phase := bool(t.get("blinker_phase", false))
	var rpm := float(t.get("rpm", 800.0))
	var throttle := clampf(float(t.get("throttle", 0.0)), 0.0, 1.0)
	var spd_kmh := float(t.get("speed_kmh", 0.0))
	var wh_spd_kmh := float(t.get("wheel_speed_kmh", spd_kmh))
	var wheel_slip := float(t.get("wheel_slip", 0.0))
	var grounded := int(t.get("grounded_wheels", 4))
	var gear := int(t.get("gear", 1))
	var def_b := int(t.get("deformed_beams", 0))
	var brk_b := int(t.get("broken_beams", 0))
	var cold_factor := clampf(float(t.get("cold_factor", 0.0)), 0.0, 1.0)
	var crank_cough := clampf(float(t.get("crank_cough", 0.0)), 0.0, 1.0)
	var cold_misfire := clampf(float(t.get("cold_misfire", 0.0)), 0.0, 1.0)
	var runaway := bool(t.get("diesel_runaway", false))
	var runaway_int := clampf(float(t.get("runaway_intensity", 0.0)), 0.0, 1.0) if runaway else 0.0

	# 0. Authentic RoR Turn Signal Relay Click (requires live battery/alternator power — silent at 0V!)
	if has_light_power and blk_mode != 0:
		if blk_phase and not _last_blinker_phase:
			if _blinker_player != null and is_instance_valid(_blinker_player):
				_blinker_player.volume_db = -3.5 if is_interior_cam else -16.0
				_blinker_player.pitch_scale = clampf(ts, 0.5, 1.05)
				_blinker_player.play(0.0)
		_last_blinker_phase = blk_phase
	else:
		_last_blinker_phase = false
		if _blinker_player != null and is_instance_valid(_blinker_player) and _blinker_player.playing:
			_blinker_player.stop()

	# 1. Multi-layer RoR Engine audio (muted when engine is OFF or while starter is cranking!)
	if not eng_running or starter_act or rpm < 120.0:
		if starter_act and _starter_player != null and is_instance_valid(_starter_player):
			_cold_crank_phase += delta * lerpf(15.0, 6.2, cold_factor) * ts
			var chug := 1.0 + 0.11 * cold_factor * sin(_cold_crank_phase)
			var spitch := clampf(lerpf(1.0, 0.56, pow(cold_factor, 1.1)) * chug * ts, 0.35, 1.25)
			_starter_player.pitch_scale = spitch
			if not _starter_player.playing:
				_starter_player.play(0.0)
		elif not starter_act and _starter_player != null and is_instance_valid(_starter_player) and _starter_player.playing and _starter_mute_timer <= 0.0:
			_starter_player.stop()
		# Cold-start compression coughs: brief low-RPM sputter burst on lowest engine layer!
		if starter_act and crank_cough > 0.14 and not _engine_groups.is_empty():
			var grp0: Dictionary = _engine_groups[0]
			var ent0: Array = grp0.get("entries", [])
			if not ent0.is_empty():
				var ep0: Dictionary = ent0[0]
				if not bool(ep0.get("is_silence", false)):
					var p0: AudioStreamPlayer = ep0["player"]
					_set_loop_player(p0, clampf(crank_cough * 0.42, 0.0, 0.45), clampf((0.46 + crank_cough * 0.24) * ts, 0.32, 0.95))
		else:
			_stop_engine_players()
		_engine_fade_in = 0.0
	elif _starter_mute_timer > 0.0:
		_starter_mute_timer = maxf(0.0, _starter_mute_timer - delta)
		_stop_engine_players()
	else:
		if _starter_player != null and is_instance_valid(_starter_player) and _starter_player.playing:
			_starter_player.stop()
		_engine_fade_in = minf(1.0, _engine_fade_in + delta * 3.8)
		var misfire_gain := 1.0 - 0.34 * cold_misfire
		var misfire_pitch := 1.0 - 0.09 * cold_misfire
		var group_scale: float = 1.0 if _engine_groups.size() <= 1 else (0.72 / sqrt(float(_engine_groups.size())))
		for grp in _engine_groups:
			var sc_cfg: Dictionary = grp["cfg"]
			var entries: Array = grp["entries"]
			var n_ent: int = entries.size()
			if n_ent == 0:
				continue
			var pf: Array = sc_cfg.get("pitch_factors", [0.0, 1.0])
			var gf: Array = sc_cfg.get("gain_factors", [0.20, 0.25])
			var p_mul: float = float(pf[1]) if pf.size() >= 2 else 1.0
			var in_step := bool(sc_cfg.get("in_step", false))
			var together: Array = []
			var g_base: float = float(gf[0]) if gf.size() >= 1 else 0.20
			var g_thr: float = float(gf[1]) if gf.size() >= 2 else 0.25
			var raw_gain: float = clampf(g_base + g_thr * (1.0 if runaway else throttle), 0.0, 1.2)
			var run_gain_mul: float = 1.0 + 0.22 * runaway_int
			var eng_gain: float = clampf(raw_gain * 1.15 * group_scale * run_gain_mul, 0.0, 0.94 if runaway else 0.80) * _engine_fade_in * misfire_gain
			var run_pitch_mul: float = 1.0 + 0.28 * runaway_int
			var max_pitch: float = 3.6 if runaway else 2.5

			for i in range(n_ent):
				var ep: Dictionary = entries[i]
				if bool(ep.get("is_silence", false)):
					continue
				var p: AudioStreamPlayer = ep["player"]
				var ref_p: float = float(ep["ref_pitch"])
				var weight: float = 1.0
				if n_ent > 1:
					var prev_p: float = float(entries[i - 1]["ref_pitch"]) if i > 0 else 0.0
					var next_p: float = float(entries[i + 1]["ref_pitch"]) if i + 1 < n_ent else 100000.0
					if i > 0 and rpm < ref_p:
						weight = clampf((rpm - prev_p) / maxf(80.0, ref_p - prev_p), 0.0, 1.0)
					elif i + 1 < n_ent and rpm > ref_p:
						weight = clampf((next_p - rpm) / maxf(80.0, next_p - ref_p), 0.0, 1.0)
				var pitch: float = (maxf(250.0, rpm) / maxf(200.0, ref_p)) * p_mul * ts * misfire_pitch * run_pitch_mul
				if in_step:
					together.append([p, eng_gain * weight, pitch]) # not clamped: at different limits the loops leave the step
				else:
					_set_loop_player(p, eng_gain * weight, clampf(pitch, 0.35, max_pitch))
			if in_step:
				_play_in_step(together)

	# 2. Tire Skid (authentic upstream RoR threshold: SCREECH_THRESHOLD ~ 4.8)
	var skid_gain := 0.0
	if grounded > 0 and wheel_slip > 4.6:
		skid_gain = clampf((wheel_slip - 4.6) * 0.09, 0.0, 0.55)
	_set_loop_player(_skid_player, skid_gain, (0.90 + clampf((wheel_slip - 4.6) * 0.03, 0.0, 0.35)) * ts)

	# 3. Road Rolling Noise
	var roll_gain := 0.0
	if grounded > 0 and wh_spd_kmh > 4.0:
		roll_gain = clampf((wh_spd_kmh - 4.0) * 0.0038, 0.0, 0.42)
	_set_loop_player(_rollin_player, roll_gain, clampf((0.55 + wh_spd_kmh / 95.0) * ts, 0.35, 2.2))

	# 4. Wind Noise
	var wind_gain := 0.0
	if spd_kmh > 30.0:
		wind_gain = clampf((spd_kmh - 30.0) * 0.0032, 0.0, 0.40)
	_set_loop_player(_wind_player, wind_gain, clampf((0.75 + spd_kmh / 180.0) * ts, 0.45, 2.2))

	# 5. Gear shift one-shot (only when engine is running and not cranking)
	if eng_running and _starter_mute_timer <= 0.0 and gear != _last_gear and _last_gear != 0 and gear != 0:
		if _shift_player != null and is_instance_valid(_shift_player):
			_shift_player.pitch_scale = clampf(ts, 0.4, 1.2)
			_shift_player.play()
	_last_gear = gear

	# 6. World-wide metal crash / beam break one-shot across ALL actors immediately on impact
	#    (never delayed until switching back to a damaged vehicle!)
	var w_def := int(t.get("world_deformed_beams", def_b))
	var w_brk := int(t.get("world_broken_beams", brk_b))
	var w_cnt := int(t.get("world_actor_count", t.get("vehicle_count", 1)))
	if not _world_dmg_synced or w_cnt != _last_world_actor_count:
		_world_dmg_synced = true
		_last_world_actor_count = w_cnt
		_last_world_deformed = w_def
		_last_world_broken = w_brk
	else:
		var delta_dmg := maxi(0, w_def - _last_world_deformed) + maxi(0, w_brk - _last_world_broken) * 3
		if delta_dmg >= 4 and _impact_cooldown <= 0.0:
			if _break_player != null and is_instance_valid(_break_player):
				var intensity := clampf(float(delta_dmg) / 28.0, 0.25, 1.0)
				_break_player.volume_db = linear_to_db(intensity * 0.85)
				_break_player.pitch_scale = clampf((0.88 + randf() * 0.24) * ts, 0.35, 1.4)
				_break_player.play()
				last_impact_play_count += 1
				_impact_cooldown = 0.14
		_last_world_deformed = w_def
		_last_world_broken = w_brk
	# 7. Custom Mod Sounds: Horn, Turbo Spool, Airbrake Purge, Reverse Beeper, Hydraulics, Air Ride
	_airbrake_cooldown = maxf(0.0, _airbrake_cooldown - delta)
	var horn_ok := _horn_active and (has_light_power or (not bool(t.get("has_engine", true))))
	_set_loop_player(_horn_player, 0.55 if horn_ok else 0.0, 1.0 * ts)

	var redline := maxf(1800.0, float(t.get("redline_rpm", 5500.0)))
	var turbo_mod := turbo_modulation(_turbo_cfg, _turbo_ref_pitch, float(t.get("turbo_rpm", -1.0)))
	if not turbo_mod.is_empty():
		# Upstream soundscript modulation by the simulated turbo speed (pitch_source / gain_source turbo_rpm).
		var on := eng_running and _starter_mute_timer <= 0.0
		_set_loop_player(_turbo_player, float(turbo_mod["gain"]) * TURBO_MIX if on else 0.0, float(turbo_mod["pitch"]) * ts)
	else:
		var turbo_gain := 0.0
		if eng_running and _starter_mute_timer <= 0.0 and throttle > 0.25 and rpm > redline * 0.35:
			turbo_gain = clampf((rpm / redline - 0.30) * throttle * 0.45, 0.0, 0.38)
		_set_loop_player(_turbo_player, turbo_gain, clampf((0.65 + (rpm / redline) * 0.95) * ts, 0.4, 2.2))

	var cur_brake := float(t.get("brake", 0.0))
	if _last_brake_val > 0.45 and cur_brake < 0.10 and _airbrake_cooldown <= 0.0:
		if _airbrake_player != null and is_instance_valid(_airbrake_player):
			_airbrake_player.pitch_scale = clampf(ts, 0.5, 1.2)
			_airbrake_player.play(0.0)
			_airbrake_cooldown = 0.75
	_last_brake_val = cur_brake

	var rev_beep_on := has_light_power and eng_running and gear < 0
	_set_loop_player(_reverse_beep_player, 0.32 if rev_beep_on else 0.0, 1.0 * ts)

	var hyd_moving := bool(t.get("hydraulics_moving", false))
	_set_loop_player(_hydraulics_player, 0.34 if (hyd_moving and has_light_power) else 0.0, 1.0 * ts)

	var air_vent := clampf(float(t.get("air_vent", 0.0)), 0.0, 1.0)
	var air_comp := bool(t.get("air_comp", false))
	if (air_vent > 0.04 or air_comp) and (_air_vent_player == null or _air_comp_player == null):
		_ensure_fx_players()
	_set_loop_player(_air_vent_player, air_vent * 0.62 if air_vent > 0.04 else 0.0, (0.94 + air_vent * 0.16) * ts)
	_set_loop_player(_air_comp_player, 0.15 if air_comp else 0.0, 1.0 * ts)

	_last_deformed = def_b
	_last_broken = brk_b

func update_remote_peer_audio(peer_id: String, world_pos: Vector3, rpm: float, max_rpm: float, throttle: float, running: bool, dmg_total: int, delta: float, time_scale: float = 1.0) -> void:
	if peer_id.is_empty():
		return
	if not _remote_3d_audio.has(peer_id):
		var eng_st := _load_wav("res://assets/vehicles/kurogane_e36/sounds/kurogane_e36_engine_2200.wav", true)
		var brk_st := _load_wav("res://assets/vehicles/kurogane_s86/sounds/kurogane_s86_break.wav", false)
		var eng3d := AudioStreamPlayer3D.new()
		eng3d.name = "RemoteEng3D_" + peer_id
		eng3d.stream = eng_st
		eng3d.unit_size = 7.0
		eng3d.max_distance = 75.0
		eng3d.attenuation_model = AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE
		eng3d.volume_db = -80.0
		eng3d.bus = "WorldEngine"
		add_child(eng3d)

		var crash3d := AudioStreamPlayer3D.new()
		crash3d.name = "RemoteCrash3D_" + peer_id
		crash3d.stream = brk_st
		crash3d.unit_size = 10.0
		crash3d.max_distance = 90.0
		crash3d.attenuation_model = AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE
		crash3d.volume_db = -4.0
		crash3d.bus = "WorldEffects"
		add_child(crash3d)

		_remote_3d_audio[peer_id] = {
			"eng": eng3d,
			"crash": crash3d,
			"last_dmg": dmg_total,
			"cooldown": 0.0,
		}

	var rec: Dictionary = _remote_3d_audio[peer_id]
	var eng3d: AudioStreamPlayer3D = rec["eng"]
	var crash3d: AudioStreamPlayer3D = rec["crash"]
	rec["cooldown"] = maxf(0.0, float(rec["cooldown"]) - delta)

	if is_instance_valid(eng3d):
		eng3d.global_position = world_pos
		if _is_paused or not running or rpm < 120.0:
			if eng3d.playing:
				eng3d.stop()
		else:
			var ts := clampf(time_scale, 0.25, 1.0)
			var gain := clampf(0.18 + clampf(throttle, 0.0, 1.0) * 0.34, 0.05, 0.56)
			var norm_rpm := clampf(rpm / maxf(1800.0, max_rpm), 0.12, 1.4)
			eng3d.volume_db = linear_to_db(gain)
			eng3d.pitch_scale = clampf((0.48 + norm_rpm * 1.45) * ts, 0.35, 2.4)
			if not eng3d.playing and eng3d.stream != null:
				eng3d.play()

	if is_instance_valid(crash3d):
		crash3d.global_position = world_pos
		var prev_dmg: int = int(rec["last_dmg"])
		var dd := maxi(0, dmg_total - prev_dmg)
		rec["last_dmg"] = dmg_total
		if dd >= 4 and float(rec["cooldown"]) <= 0.0 and not _is_paused and crash3d.stream != null:
			var inten := clampf(float(dd) / 24.0, 0.3, 1.0)
			crash3d.volume_db = linear_to_db(inten * 0.85)
			crash3d.pitch_scale = clampf(0.88 + randf() * 0.24, 0.5, 1.35)
			crash3d.play(0.0)
			rec["cooldown"] = 0.18

func remove_remote_peer_audio(peer_id: String) -> void:
	if not _remote_3d_audio.has(peer_id):
		return
	var rec: Dictionary = _remote_3d_audio[peer_id]
	for k in ["eng", "crash"]:
		var n: AudioStreamPlayer3D = rec.get(k)
		if is_instance_valid(n):
			n.stop()
			n.queue_free()
	_remote_3d_audio.erase(peer_id)

func clear_remote_peer_audio() -> void:
	for pid in _remote_3d_audio.keys():
		remove_remote_peer_audio(str(pid))
