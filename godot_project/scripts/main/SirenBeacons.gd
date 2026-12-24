extends RefCounted
## RoR special props and the police siren.
##  - Props with the stock meshes beacon.mesh (orange, rotating), redbeacon.mesh (red, flashing)
##    and lightbar.mesh (blue/red police bar) light up with the vehicle's beacons, as in RoR.
##  - A lightbar makes the vehicle a police car (upstream: ar_is_police) -> it has a siren; so does
##    any vehicle whose mod ships a siren sound. As upstream, the horn key toggles the siren of a
##    police car. Rixof adds three siren modes: WAIL (the mod's own siren when it has one), YELP, HI-LO.
## Siren tones are synthesised here (no sound files needed).

const MODES := ["WAIL", "YELP", "HI-LO"]
const RATE := 22050

var main: Node
var _streams := {}          # mode -> AudioStreamWAV (synthesised)
var _mod_streams := {}      # vehicle dir -> AudioStream or null
var _t := 0.0


func _init(m: Node) -> void:
	main = m


## Called by VehicleVisualBuilder for every prop mesh instance of a vehicle.
func register_prop(slot: Dictionary, prop_mi: MeshInstance3D, stem: String) -> void:
	var s := stem.to_lower()
	var kind := ""
	if s == "lightbar":
		kind = "bar"
		slot["is_police"] = true
	elif s == "redbeacon":
		kind = "red"
	elif s == "beacon":
		kind = "amber"
	if kind.is_empty():
		return
	var fx := {"kind": kind, "parts": []}
	var mobile := OS.has_feature("mobile")
	match kind:
		"bar":
			fx["parts"].append(_make_part(prop_mi, Vector3(-0.42, 0.08, 0.0), Color(0.15, 0.35, 1.0), not mobile))
			fx["parts"].append(_make_part(prop_mi, Vector3(0.42, 0.08, 0.0), Color(1.0, 0.1, 0.08), true))
		"red":
			fx["parts"].append(_make_part(prop_mi, Vector3(0.0, 0.1, 0.0), Color(1.0, 0.1, 0.08), true))
		_:
			fx["parts"].append(_make_part(prop_mi, Vector3(0.0, 0.1, 0.0), Color(1.0, 0.55, 0.08), true))
	fx["phase"] = randf() * TAU
	if not slot.has("beacon_fx"):
		slot["beacon_fx"] = []
	(slot["beacon_fx"] as Array).append(fx)


func _make_part(parent: Node3D, at: Vector3, col: Color, with_light: bool) -> Dictionary:
	var spr := Sprite3D.new()
	spr.texture = _flare_tex()
	spr.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	spr.modulate = col
	spr.pixel_size = 0.0045
	spr.position = at
	spr.no_depth_test = false
	spr.shaded = false
	spr.double_sided = true
	spr.transparent = true
	spr.alpha_cut = SpriteBase3D.ALPHA_CUT_DISABLED
	spr.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	spr.visible = false
	var mat := StandardMaterial3D.new()
	mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	mat.albedo_texture = spr.texture
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.vertex_color_use_as_albedo = true
	spr.material_override = mat
	parent.add_child(spr)
	var part := {"spr": spr, "col": col}
	if with_light:
		var l := OmniLight3D.new()
		l.light_color = col
		l.omni_range = 9.0
		l.light_energy = 0.0
		l.shadow_enabled = false
		l.position = at
		l.visible = false
		parent.add_child(l)
		part["light"] = l
	return part


var _flare: Texture2D = null
func _flare_tex() -> Texture2D:
	if _flare != null:
		return _flare
	var n := 64
	var img := Image.create(n, n, false, Image.FORMAT_RGBA8)
	for y in n:
		for x in n:
			var d := Vector2(x - n * 0.5 + 0.5, y - n * 0.5 + 0.5).length() / (n * 0.5)
			var a := clampf(1.0 - d, 0.0, 1.0)
			a = a * a * (0.6 + 0.4 * a)
			img.set_pixel(x, y, Color(1, 1, 1, a))
	_flare = ImageTexture.create_from_image(img)
	return _flare


## Per frame: beacon animation for every vehicle that has beacon props; siren gain.
func tick(delta: float) -> void:
	var rate: float = main.world_rate()
	_t += delta * rate
	var slots: Array = main.vehicle_slots
	for ai in slots.size():
		var slot: Dictionary = slots[ai]
		var fxs: Array = slot.get("beacon_fx", [])
		var sir: Dictionary = slot.get("siren", {})
		if fxs.is_empty() and sir.is_empty():
			continue
		var lst: Dictionary = main.sim_node.get_light_state_for(ai)
		if not fxs.is_empty():
			var on := bool(lst.get("beacons", false))
			for fx in fxs:
				_animate(fx, on)
		if not sir.is_empty():
			var p: AudioStreamPlayer3D = sir.get("player", null)
			var want := bool(sir.get("on", false)) and bool(lst.get("has_power", false))
			if is_instance_valid(p):
				if want and not p.playing:
					p.play()
				elif not want and p.playing:
					p.stop()
				p.stream_paused = rate <= 0.0
				p.pitch_scale = maxf(rate, 0.2)


## Beacons at a moment of the replay.
func show_replay(time: float) -> void:
	var live := _t
	_t = time
	for ai in main.vehicle_slots.size():
		var fxs: Array = main.vehicle_slots[ai].get("beacon_fx", [])
		if not fxs.is_empty():
			var on := bool(main.sim_node.get_light_state_for(ai).get("beacons", false))
			for fx in fxs:
				_animate(fx, on)
	_t = live


func _animate(fx: Dictionary, on: bool) -> void:
	var parts: Array = fx["parts"]
	var ph := float(fx["phase"])
	for i in parts.size():
		var part: Dictionary = parts[i]
		var spr: Sprite3D = part["spr"]
		if not is_instance_valid(spr):
			continue
		var k := 0.0
		if on:
			match str(fx["kind"]):
				"bar":
					# Alternating blue / red double flashes.
					var cyc := fmod(_t * 1.6 + ph, 1.0)
					var half := cyc < 0.5 if i == 0 else cyc >= 0.5
					var sub := fmod(cyc * 2.0, 1.0)
					k = 1.0 if half and (sub < 0.22 or (sub > 0.36 and sub < 0.58)) else 0.0
				"red":
					k = 1.0 if fmod(_t * 1.5 + ph, 1.0) < 0.45 else 0.0
				_:
					# Rotating mirror: a bright sweep once per turn.
					var a := fmod(_t * 4.0 + ph, TAU)
					k = pow(maxf(0.0, cos(a)), 6.0) * 0.85 + 0.15
		spr.visible = k > 0.02
		spr.modulate = Color(part["col"].r, part["col"].g, part["col"].b, k)
		var l: OmniLight3D = part.get("light", null)
		if l != null and is_instance_valid(l):
			l.visible = k > 0.02
			l.light_energy = 2.2 * k


# --- Siren -------------------------------------------------------------------

## Police (lightbar prop) or a mod siren sound.
func has_siren(ai: int) -> bool:
	if ai < 0 or ai >= main.vehicle_slots.size():
		return false
	var slot: Dictionary = main.vehicle_slots[ai]
	return bool(slot.get("is_police", false)) or _mod_siren(slot) != null


func is_on(ai: int) -> bool:
	if ai < 0 or ai >= main.vehicle_slots.size():
		return false
	return bool((main.vehicle_slots[ai] as Dictionary).get("siren", {}).get("on", false))


func mode_of(ai: int) -> int:
	if ai < 0 or ai >= main.vehicle_slots.size():
		return 0
	return int((main.vehicle_slots[ai] as Dictionary).get("siren", {}).get("mode", 0))


func mode_label(ai: int) -> String:
	return MODES[mode_of(ai)]


func toggle(ai: int) -> void:
	set_on(ai, not is_on(ai))


func set_on(ai: int, on: bool) -> void:
	if not has_siren(ai):
		return
	var sir := _ensure(ai)
	sir["on"] = on
	# Upstream: lights go with the siren when it is switched on.
	if on and not main.sim_node.get_beacons_on() and ai == main.sim_node.get_active_vehicle_index():
		main.sim_node.set_beacons(true)


func cycle_mode(ai: int) -> void:
	if not has_siren(ai):
		return
	var sir := _ensure(ai)
	sir["mode"] = (int(sir.get("mode", 0)) + 1) % MODES.size()
	_apply_stream(ai, sir)


func _ensure(ai: int) -> Dictionary:
	var slot: Dictionary = main.vehicle_slots[ai]
	var sir: Dictionary = slot.get("siren", {})
	if sir.is_empty():
		sir = {"on": false, "mode": 0}
		slot["siren"] = sir
	var p: AudioStreamPlayer3D = sir.get("player", null)
	if not is_instance_valid(p):
		var root: Node3D = slot.get("root", null)
		if root == null:
			return sir
		p = AudioStreamPlayer3D.new()
		p.name = "Siren"
		p.bus = "VehEffects" if AudioServer.get_bus_index("VehEffects") >= 0 else "Master"
		p.unit_size = 14.0
		p.max_db = 6.0
		p.volume_db = -2.0
		p.attenuation_filter_cutoff_hz = 9000.0
		p.position = Vector3(0, 1.6, 0)
		root.add_child(p)
		sir["player"] = p
		_apply_stream(ai, sir)
	return sir


func _apply_stream(ai: int, sir: Dictionary) -> void:
	var p: AudioStreamPlayer3D = sir.get("player", null)
	if not is_instance_valid(p):
		return
	var mode := int(sir.get("mode", 0))
	var st: AudioStream = null
	if mode == 0:
		st = _mod_siren(main.vehicle_slots[ai])
	if st == null:
		st = _synth(mode)
	var was := p.playing
	p.stream = st
	if was:
		p.play()


## The mod's own siren: a soundscript classified as siren, or a horn whose sound is clearly a siren.
func _mod_siren(slot: Dictionary) -> AudioStream:
	var entry: Dictionary = slot.get("entry", {})
	var dir := str(entry.get("dir", ""))
	if dir.is_empty():
		return null
	if _mod_streams.has(dir):
		return _mod_streams[dir]
	var sounds: Dictionary = entry.get("sounds", {})
	var file := ""
	for key in ["siren", "horn"]:
		if not sounds.has(key) or not (sounds[key] is Dictionary):
			continue
		var sd: Dictionary = sounds[key]
		var cand := ""
		for it in (sd.get("sounds", []) as Array):
			if it is Dictionary and not str(it.get("file", "")).is_empty():
				cand = str(it["file"])
				break
		var low := (str(sd.get("name", "")) + " " + cand).to_lower()
		if key == "siren" or low.find("siren") != -1 or low.find("police") != -1 or low.find("wail") != -1 or low.find("yelp") != -1:
			file = cand
			break
	var st: AudioStream = null
	if not file.is_empty():
		var va = main.get("vehicle_audio")
		if va != null and va.has_method("_load_wav"):
			st = va._load_wav(dir.path_join("sounds").path_join(file), true)
	_mod_streams[dir] = st
	return st


func _synth(mode: int) -> AudioStreamWAV:
	if _streams.has(mode):
		return _streams[mode]
	var freq := PackedFloat32Array()
	match mode:
		0:   # WAIL: slow rise and fall
			freq = _sweep(650.0, 1450.0, 2.3, 2.1)
		1:   # YELP: fast sweep
			freq = PackedFloat32Array()
			for r in 4:
				freq.append_array(_sweep(700.0, 1500.0, 0.17, 0.13))
		_:   # HI-LO: two tones
			for f in [960.0, 770.0]:
				var seg := PackedFloat32Array()
				seg.resize(int(RATE * 0.5))
				seg.fill(f)
				freq.append_array(seg)
	var n := freq.size()
	# Integrate the phase; scale so the loop closes on a whole number of cycles (no click).
	var total := 0.0
	for i in n:
		total += freq[i] / RATE
	var scale := roundf(total) / total
	var data := PackedByteArray()
	data.resize(n * 2)
	var ph := 0.0
	for i in n:
		ph += freq[i] * scale / RATE
		var x := TAU * ph
		# Horn-speaker timbre: odd harmonics, softly clipped.
		var s := sin(x) + 0.33 * sin(3.0 * x) + 0.18 * sin(5.0 * x) + 0.08 * sin(7.0 * x)
		s = tanh(s * 1.4) * 0.72
		data.encode_s16(i * 2, int(clampf(s, -1.0, 1.0) * 32000.0))
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = RATE
	w.stereo = false
	w.data = data
	w.loop_mode = AudioStreamWAV.LOOP_FORWARD
	w.loop_begin = 0
	w.loop_end = n
	_streams[mode] = w
	return w


func _sweep(f0: float, f1: float, up: float, down: float) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	var nu := int(RATE * up)
	var nd := int(RATE * down)
	out.resize(nu + nd)
	for i in nu:
		var t := float(i) / nu
		out[i] = lerpf(f0, f1, sin(t * PI * 0.5))
	for i in nd:
		var t := float(i) / nd
		out[nu + i] = lerpf(f1, f0, 1.0 - cos(t * PI * 0.5))
	return out
