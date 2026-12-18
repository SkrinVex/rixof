class_name OgreParticleTemplates
extends RefCounted
## Reads Ogre `.particle` scripts (RoR's built-in tracks/* templates and the ones shipped in mods) into
## simple emitter descriptions for the puff renderer in TireEffects. Only what a puff system can show is
## kept: size, emission rate, direction cone, speed, lifetime, colour range, colour fade, linear force and
## scaler growth. Names are global, like Ogre's particle template registry.

const BUILTIN_DIR := "res://assets/particles"

static var _templates: Dictionary = {}  # name -> Dictionary
static var _loaded_dirs: Dictionary = {}

static func clear() -> void:
	_templates.clear()
	_loaded_dirs.clear()

static func get_template(name: String) -> Dictionary:
	if _loaded_dirs.is_empty():
		load_dir(BUILTIN_DIR)
	return _templates.get(name, {})

static func has_template(name: String) -> bool:
	return not get_template(name).is_empty()

## Loads every *.particle file of a directory once (mod dirs: "<mod>/particles").
static func load_dir(dir_path: String) -> int:
	if _loaded_dirs.has(dir_path):
		return 0
	_loaded_dirs[dir_path] = true
	if dir_path != BUILTIN_DIR and not _loaded_dirs.has(BUILTIN_DIR):
		load_dir(BUILTIN_DIR)
	var d := DirAccess.open(dir_path)
	if d == null:
		return 0
	var n := 0
	for f in d.get_files():
		var fl := String(f).to_lower()
		if fl.ends_with(".particle") or fl.ends_with(".particle.remap"):
			var path := dir_path.path_join(String(f).trim_suffix(".remap"))
			var fa := FileAccess.open(path, FileAccess.READ)
			if fa:
				n += register_text(fa.get_as_text())
	return n

## Parses a .particle script and registers its systems. Returns the number of systems found.
static func register_text(text: String) -> int:
	var parsed := parse(text)
	for k in parsed.keys():
		_templates[k] = parsed[k]
	return parsed.size()

static func _strip_comments(text: String) -> String:
	var out := PackedStringArray()
	for raw in text.split("\n"):
		var line := String(raw)
		var c := line.find("//")
		if c != -1:
			line = line.substr(0, c)
		out.append(line.strip_edges())
	return "\n".join(out)

static func _floats(toks: PackedStringArray, from: int) -> PackedFloat32Array:
	var r := PackedFloat32Array()
	for i in range(from, toks.size()):
		var t := toks[i].replace(",", "").strip_edges()
		if t.is_empty():
			continue
		if t.is_valid_float() or t.is_valid_int():
			r.append(float(t))
	return r

static func _tokens(line: String) -> PackedStringArray:
	var r := PackedStringArray()
	for t in line.replace("\t", " ").replace(",", " ").split(" ", false):
		r.append(t)
	return r

static func _default_emitter() -> Dictionary:
	return {
		"rate": 10.0, "angle_deg": 0.0, "dir": Vector3.UP,
		"vel_min": 1.0, "vel_max": 1.0, "ttl_min": 5.0, "ttl_max": 5.0,
		"col_start": Color(1, 1, 1, 1), "col_end": Color(1, 1, 1, 1),
		"box": Vector3.ZERO,
	}

## Returns {system_name: {material, width, height, quota, emitters: [..], force, scaler, fade}}.
static func parse(text: String) -> Dictionary:
	var lines := _strip_comments(text).split("\n")
	var systems := {}
	var cur := {}
	var cur_name := ""
	var depth := 0
	var block := ""   # "", "emitter", "affector:<Type>"
	var em := {}
	for raw in lines:
		var line := String(raw)
		if line.is_empty():
			continue
		var toks := _tokens(line)
		if toks.is_empty():
			continue
		var key := toks[0].to_lower()
		if key == "particle_system" and toks.size() >= 2 and depth == 0:
			cur_name = toks[1]
			cur = {"material": "", "width": 1.0, "height": 1.0, "quota": 100, "emitters": [],
				"force": Vector3.ZERO, "scaler": 0.0, "fade": Color(0, 0, 0, 0)}
			continue
		if key == "{":
			depth += 1
			continue
		if key == "}":
			depth -= 1
			if depth == 1:
				if block == "emitter" and not em.is_empty():
					(cur["emitters"] as Array).append(em)
				block = ""
				em = {}
			elif depth <= 0:
				depth = 0
				if not cur_name.is_empty():
					systems[cur_name] = cur
				cur_name = ""
				cur = {}
			continue
		if cur_name.is_empty():
			continue
		if depth == 1:
			if key == "emitter":
				block = "emitter"
				em = _default_emitter()
				continue
			if key == "affector" and toks.size() >= 2:
				block = "affector:" + toks[1]
				continue
			var v := _floats(toks, 1)
			match key:
				"material":
					if toks.size() >= 2: cur["material"] = toks[1]
				"particle_width":
					if v.size() >= 1: cur["width"] = v[0]
				"particle_height":
					if v.size() >= 1: cur["height"] = v[0]
				"quota":
					if v.size() >= 1: cur["quota"] = int(v[0])
			continue
		if depth == 2 and block == "emitter":
			var v := _floats(toks, 1)
			match key:
				"emission_rate":
					if v.size() >= 1: em["rate"] = v[0]
				"angle":
					if v.size() >= 1: em["angle_deg"] = v[0]
				"direction":
					if v.size() >= 3: em["dir"] = Vector3(v[0], v[1], v[2])
				"velocity":
					if v.size() >= 1:
						em["vel_min"] = v[0]
						em["vel_max"] = v[0]
				"velocity_min":
					if v.size() >= 1: em["vel_min"] = v[0]
				"velocity_max":
					if v.size() >= 1: em["vel_max"] = v[0]
				"time_to_live":
					if v.size() >= 1:
						em["ttl_min"] = v[0]
						em["ttl_max"] = v[0]
				"time_to_live_min":
					if v.size() >= 1: em["ttl_min"] = v[0]
				"time_to_live_max":
					if v.size() >= 1: em["ttl_max"] = v[0]
				"colour", "color":
					if v.size() >= 3:
						var c := Color(v[0], v[1], v[2], v[3] if v.size() >= 4 else 1.0)
						em["col_start"] = c
						em["col_end"] = c
				"colour_range_start", "color_range_start":
					if v.size() >= 3: em["col_start"] = Color(v[0], v[1], v[2], v[3] if v.size() >= 4 else 1.0)
				"colour_range_end", "color_range_end":
					if v.size() >= 3: em["col_end"] = Color(v[0], v[1], v[2], v[3] if v.size() >= 4 else 1.0)
				"width":
					if v.size() >= 1:
						var bx: Vector3 = em["box"]
						bx.x = v[0]
						em["box"] = bx
				"height":
					if v.size() >= 1:
						var bx: Vector3 = em["box"]
						bx.y = v[0]
						em["box"] = bx
				"depth":
					if v.size() >= 1:
						var bx: Vector3 = em["box"]
						bx.z = v[0]
						em["box"] = bx
			continue
		if depth == 2 and block.begins_with("affector:"):
			var atype := block.substr(9).to_lower()
			var v := _floats(toks, 1)
			if atype == "linearforce" and key == "force_vector" and v.size() >= 3:
				cur["force"] = Vector3(v[0], v[1], v[2])
			elif atype == "scaler" and key == "rate" and v.size() >= 1:
				cur["scaler"] = v[0]
			elif atype == "colourfader" or atype == "colorfader":
				var f: Color = cur["fade"]
				match key:
					"red": if v.size() >= 1: f.r = v[0]
					"green": if v.size() >= 1: f.g = v[0]
					"blue": if v.size() >= 1: f.b = v[0]
					"alpha": if v.size() >= 1: f.a = v[0]
				cur["fade"] = f
	return systems

## Puff look for a template: 1 = dust/mud-like (kind 1 batch), 0 = smoke.
static func puff_kind(tpl: Dictionary) -> int:
	var m := str(tpl.get("material", "")).to_lower()
	if m.find("dust") != -1 or m.find("mud") != -1 or m.find("dirt") != -1 or m.find("sand") != -1:
		return 1
	return 0
