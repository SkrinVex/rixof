extends RefCounted
## Adaptive mechanism control layout for RoR command pairs (cranes, excavators, loaders, graders, tippers...).
##
## Pure data module (no scene access, no per-frame work): it classifies each entry of
## sim_node.get_vehicle_commands() by its description / label keywords (EN + RU + common RoR wording),
## falls back to the native "motion" hint, detects the vehicle type and builds a grouped button layout:
##
##   АВТОКРАН
##          [ Поднять стрелу ]
##   [ Поворот ← ] [ Поворот → ]
##          [ Опустить стрелу ]
##   [ Выдвинуть ] [ Задвинуть ]
##   [ Лебёдка ↑ ] [ Лебёдка ↓ ]
##   [ Опоры ]      [ Захват ]
##
## The UI (SandboxPanels) only renders the returned rows; tests print them with layout_to_text().

# Role keyword table, checked in order (more specific nouns first; generic "slew" words last so that
# "rotate_grapple" becomes a grab rotation and "turn_left/right" the superstructure slew).
# "pre" = token prefix match (>= 4 chars), "exact" = whole token (also plural -s / -es).
const ROLE_KEYWORDS := [
	{"role": "spreader", "pre": ["spreader", "спредер"], "exact": []},
	{"role": "grab", "pre": ["grab", "grapl", "grapp", "claw", "clamp", "pinch", "захват", "грейфер", "клешн", "зажим"], "exact": ["jaw", "jaws"]},
	{"role": "bucket", "pre": ["bucket", "scoop", "ковш"], "exact": []},
	{"role": "ripper", "pre": ["ripper", "рыхл"], "exact": []},
	{"role": "blade", "pre": ["blade", "moldboard", "mouldboard", "plow", "plough", "dozer", "отвал"], "exact": []},
	{"role": "fork", "pre": ["fork", "forks", "tine", "мачт"], "exact": ["mast", "вилы", "вил"]},
	{"role": "winch", "pre": ["winch", "hoist", "rope", "cable", "hook", "лебёд", "лебед", "трос", "крюк", "канат", "тали"], "exact": []},
	{"role": "outriggers", "pre": ["outrigger", "stabiliz", "stabilis", "support", "опор", "аутригер", "стабилиз", "выносн"], "exact": ["leg", "legs", "jack", "jacks"]},
	{"role": "tracks", "pre": ["track", "гусен"], "exact": []},
	{"role": "tilt", "pre": ["dump", "tipper", "tipping", "кузов", "самосв", "опрокид"], "exact": ["bed", "tip", "box"]},
	{"role": "ramp", "pre": ["ramp", "трап", "аппарел", "сходн"], "exact": []},
	{"role": "door", "pre": ["door", "tailgate", "hood", "bonnet", "trunk", "hatch", "двер", "капот", "багаж", "борт", "люк"], "exact": ["gate", "gates"]},
	{"role": "lift_axle", "pre": ["axle", "мост"], "exact": ["ось", "оси"]},
	{"role": "hitch", "pre": ["hitch", "3point", "linkage", "навеск", "сцеп"], "exact": ["pto", "вом"]},
	{"role": "tow", "pre": ["wrecker", "underlift", "wheellift", "эваку"], "exact": ["tow", "towing"]},
	{"role": "suspension", "pre": ["suspension", "подвеск"], "exact": []},
	{"role": "lock", "pre": ["lock", "unlock", "latch", "фикс", "замок", "замк", "блокир"], "exact": ["pin", "pins"]},
	{"role": "cab", "pre": ["cabin", "кабин"], "exact": ["cab"]},
	{"role": "telescope", "pre": ["telescop", "extend", "retract", "extension", "телескоп", "выдвиж", "выдвин", "задвин"], "exact": []},
	{"role": "arm", "pre": ["dipper", "рукоят"], "exact": ["arm", "arms", "stick"]},
	{"role": "boom", "pre": ["boom", "стрел"], "exact": ["jib"]},
	{"role": "slew", "pre": ["slew", "swing", "rotat", "turret", "поворот", "вращ", "башн"], "exact": ["turn", "spin"]},
]

const ASPECT_ROTATION_PRE := ["rotat", "swing", "slew", "поворот", "вращ"]
const ASPECT_ROTATION_EXACT := ["turn", "spin"]
const ASPECT_TELESCOPIC_PRE := ["extend", "retract", "telescop", "extension", "выдв", "задв", "телескоп"]
const ASPECT_TILT_PRE := ["tilt", "pitch", "наклон", "крен"]
const ASPECT_LATERAL_PRE := ["slide", "shift", "sideshift", "sidetoside", "сдвиг", "смещ"]
const ASPECT_LATERAL_EXACT := ["side"]
const ASPECT_VERTICAL_PRE := ["raise", "lower", "lift", "подъ", "подн", "опуск", "опуст", "вверх", "вниз"]
const ASPECT_VERTICAL_EXACT := ["up", "down"]

# Natural motion of each role when the description does not say otherwise.
const ROLE_DEFAULT_ASPECT := {
	"boom": "vertical", "arm": "reach", "bucket": "curl", "telescope": "telescopic", "winch": "vertical",
	"spreader": "lateral", "grab": "clamp", "fork": "vertical", "tilt": "vertical", "blade": "vertical",
	"ripper": "vertical", "ramp": "vertical", "tow": "vertical", "hitch": "vertical", "tracks": "drive",
	"cab": "vertical", "lift_axle": "vertical", "outriggers": "legs", "suspension": "vertical",
	"lock": "vertical", "door": "vertical", "slew": "rotation", "motion": "vertical",
}

# Main-block order (crane-style cross first: boom + slew), toggles always go to the end.
const ROLE_ORDER := ["boom", "slew", "arm", "bucket", "telescope", "winch", "spreader", "grab", "fork", "tilt",
	"blade", "ripper", "ramp", "tow", "hitch", "tracks", "cab", "lift_axle", "outriggers", "suspension",
	"lock", "door", "motion"]

# Roles that do not by themselves make a vehicle a "mechanism" vehicle (cars with doors / hood only).
const PASSIVE_ROLES := ["door", "lock", "suspension", "lift_axle", "other"]

const ROLE_NOUNS := {
	"boom": ["Boom", "Стрела"], "arm": ["Arm", "Рукоять"], "bucket": ["Bucket", "Ковш"],
	"telescope": ["Telescope", "Телескоп"], "winch": ["Winch", "Лебёдка"], "spreader": ["Spreader", "Спредер"],
	"grab": ["Grab", "Захват"], "fork": ["Forks", "Вилы"], "tilt": ["Dump bed", "Кузов"],
	"blade": ["Blade", "Отвал"], "ripper": ["Ripper", "Рыхлитель"], "ramp": ["Ramp", "Трап"],
	"tow": ["Tow lift", "Подъёмник"], "hitch": ["Hitch", "Навеска"], "tracks": ["Track", "Гусеница"],
	"cab": ["Cab", "Кабина"], "lift_axle": ["Lift axle", "Подъёмная ось"], "outriggers": ["Outriggers", "Опоры"],
	"suspension": ["Suspension", "Подвеска"], "lock": ["Lock", "Фиксатор"], "door": ["Door", "Двери"],
	"slew": ["Slew", "Поворот"],
}

# Nice fixed phrases when the command moves along its role's natural axis: [pos_en, pos_ru, neg_en, neg_ru]
const ROLE_PHRASES := {
	"boom:vertical": ["Raise boom", "Поднять стрелу", "Lower boom", "Опустить стрелу"],
	"arm:reach": ["Arm out", "Рукоять от себя", "Arm in", "Рукоять к себе"],
	"bucket:curl": ["Bucket dump", "Ковш: высыпать", "Bucket curl", "Ковш: зачерпнуть"],
	"telescope:telescopic": ["Extend", "Выдвинуть", "Retract", "Задвинуть"],
	"winch:vertical": ["Winch ↑", "Лебёдка ↑", "Winch ↓", "Лебёдка ↓"],
	"grab:clamp": ["Close grab", "Сжать захват", "Open grab", "Разжать захват"],
	"tilt:vertical": ["Raise bed", "Поднять кузов", "Lower bed", "Опустить кузов"],
	"slew:rotation": ["Slew →", "Поворот →", "Slew ←", "Поворот ←"],
	"outriggers:legs": ["Outriggers ▼", "Опоры ▼", "Outriggers ▲", "Опоры ▲"],
	"fork:vertical": ["Forks ▲", "Вилы ▲", "Forks ▼", "Вилы ▼"],
	"blade:vertical": ["Blade ▲", "Отвал ▲", "Blade ▼", "Отвал ▼"],
	"ripper:vertical": ["Ripper ▲", "Рыхлитель ▲", "Ripper ▼", "Рыхлитель ▼"],
	"ramp:vertical": ["Ramp ▲", "Трап ▲", "Ramp ▼", "Трап ▼"],
}

const TYPE_TITLES := {
	"crane": ["CRANE", "АВТОКРАН"], "excavator": ["EXCAVATOR", "ЭКСКАВАТОР"], "loader": ["LOADER", "ПОГРУЗЧИК"],
	"tow": ["TOW TRUCK", "ЭВАКУАТОР"], "dump": ["DUMP TRUCK", "САМОСВАЛ"], "grader": ["GRADER", "ГРЕЙДЕР"],
	"dozer": ["DOZER", "БУЛЬДОЗЕР"], "tractor": ["TRACTOR", "ТРАКТОР"], "generic": ["MECHANISMS", "МЕХАНИЗМЫ"],
}

# Vehicle-name hints (substring, lower-case) checked before the command-based guess.
const NAME_HINTS := [
	["excavator", "excavator"], ["экскаватор", "excavator"], ["digger", "excavator"],
	["grader", "grader"], ["грейдер", "grader"], ["dozer", "dozer"], ["бульдозер", "dozer"],
	["reachstacker", "loader"], ["reach stacker", "loader"], ["forklift", "loader"], ["loader", "loader"], ["погрузчик", "loader"],
	["wrecker", "tow"], ["tow truck", "tow"], ["towtruck", "tow"], ["эвакуатор", "tow"],
	["tipper", "dump"], ["dump truck", "dump"], ["самосвал", "dump"],
	["tractor", "tractor"], ["трактор", "tractor"],
	["crane", "crane"], ["кран", "crane"],
]


static func _is_word_char(ch: String) -> bool:
	if ch.is_empty():
		return false
	var c := ch.unicode_at(0)
	if c >= 48 and c <= 57:
		return true
	return ch.to_upper() != ch.to_lower()


static func tokenize(text: String) -> PackedStringArray:
	var out := PackedStringArray()
	var cur := ""
	var low := text.to_lower()
	for i in range(low.length()):
		var ch := low.substr(i, 1)
		if _is_word_char(ch):
			cur += ch
		elif not cur.is_empty():
			out.append(cur)
			cur = ""
	if not cur.is_empty():
		out.append(cur)
	return out


static func _tok_match(toks: PackedStringArray, pre: Array, exact: Array) -> bool:
	for t in toks:
		for p in pre:
			if t.begins_with(str(p)):
				return true
		for e in exact:
			var es := str(e)
			if t == es or t == es + "s" or t == es + "es":
				return true
	return false


static func _detect_aspect(toks: PackedStringArray) -> String:
	if _tok_match(toks, ASPECT_ROTATION_PRE, ASPECT_ROTATION_EXACT):
		return "rotation"
	if _tok_match(toks, ASPECT_TELESCOPIC_PRE, []) or (toks.has("in") and toks.has("out")):
		return "telescopic"
	if _tok_match(toks, ASPECT_TILT_PRE, []):
		return "tilt"
	if _tok_match(toks, ASPECT_LATERAL_PRE, ASPECT_LATERAL_EXACT):
		return "lateral"
	if _tok_match(toks, ASPECT_VERTICAL_PRE, ASPECT_VERTICAL_EXACT):
		return "vertical"
	return ""


static func _detect_side(toks: PackedStringArray) -> String:
	var l := _tok_match(toks, ["лев"], ["left", "l", "lh"])
	var r := _tok_match(toks, ["прав"], ["right", "r", "rh"])
	if l and not r:
		return "left"
	if r and not l:
		return "right"
	var f := _tok_match(toks, ["перед"], ["front"])
	var b := _tok_match(toks, ["задн"], ["rear", "back"])
	if f and not b:
		return "front"
	if b and not f:
		return "rear"
	return ""


static func _motion_to_aspect(motion: String) -> String:
	match motion:
		"vertical": return "vertical"
		"lateral": return "lateral"
		"longitudinal": return "telescopic"
		"rotation": return "rotation"
	return ""


## Classifies one get_vehicle_commands() entry.
## Returns {"role", "aspect", "side", "source": "keyword"|"motion"|"none", "toggle": bool}
static func classify(cmd: Dictionary) -> Dictionary:
	var text := "%s %s" % [str(cmd.get("description", "")), str(cmd.get("label", ""))]
	var toks := tokenize(text)
	var role := ""
	for ent in ROLE_KEYWORDS:
		if _tok_match(toks, ent["pre"], ent["exact"]):
			role = str(ent["role"])
			break
	var aspect := _detect_aspect(toks)
	if role == "boom" and _tok_match(toks, ["second", "secondary", "втор"], ["2nd", "2"]):
		role = "arm"
	if role == "boom" and aspect == "telescopic":
		role = "telescope"
	var source := "keyword"
	if role.is_empty():
		var motion := str(cmd.get("motion", ""))
		var m_aspect := _motion_to_aspect(motion)
		if not m_aspect.is_empty():
			role = "motion"
			source = "motion"
			if aspect.is_empty():
				aspect = m_aspect
		else:
			role = "other"
			source = "none"
	if aspect.is_empty() or (role in ["telescope", "slew"] and aspect != ROLE_DEFAULT_ASPECT[role] and aspect in ["vertical", "lateral"]):
		aspect = str(ROLE_DEFAULT_ASPECT.get(role, "vertical"))
	# Native motion hint refines generic nouns that do not imply an axis
	if source == "keyword" and role in ["cab", "lock", "suspension", "lift_axle"] and str(cmd.get("motion", "")) in ["lateral", "rotation"]:
		aspect = _motion_to_aspect(str(cmd.get("motion", "")))
	if role == "outriggers" and aspect == "vertical":
		aspect = "legs" # extending the leg cylinders lowers the legs
	var side := _detect_side(toks)
	return {
		"role": role,
		"aspect": aspect,
		"side": side,
		"source": source,
		"toggle": bool(cmd.get("is_1press", false)),
	}


static func _tr(en: String, ru: String, ru_lang: bool) -> String:
	return ru if ru_lang else en


static func _side_text(side: String, ru_lang: bool) -> String:
	match side:
		"left": return _tr(" L", " лев.", ru_lang)
		"right": return _tr(" R", " прав.", ru_lang)
		"front": return _tr(" front", " перед.", ru_lang)
		"rear": return _tr(" rear", " задн.", ru_lang)
	return ""


static func _clean_label(cmd: Dictionary) -> String:
	var l := str(cmd.get("label", "")).strip_edges()
	if l.is_empty():
		l = str(cmd.get("description", "")).replace("_", " ").strip_edges()
	# RoR commands2 lines often leak trailing numeric option fields into the description ("Slide Cab 1.0")
	var words := l.split(" ", false)
	while words.size() > 1 and str(words[words.size() - 1]).is_valid_float():
		words.remove_at(words.size() - 1)
	l = " ".join(words)
	if l.is_empty():
		l = "Command %d / %d" % [int(cmd.get("short_key", 0)), int(cmd.get("long_key", 0))]
	return l


## Button texts for a classified command: {"pos", "neg", "toggle"}
static func button_texts(cmd: Dictionary, cls: Dictionary, ru_lang: bool, use_label: bool = false) -> Dictionary:
	var role := str(cls.get("role", "other"))
	var aspect := str(cls.get("aspect", "vertical"))
	var side := str(cls.get("side", ""))
	var noun := _clean_label(cmd)
	if use_label:
		side = ""
	elif ROLE_NOUNS.has(role):
		var nn: Array = ROLE_NOUNS[role]
		noun = str(nn[1] if ru_lang else nn[0])
	var sfx := _side_text(side, ru_lang)
	var key := "%s:%s" % [role, aspect]
	var toggle_txt := noun + sfx
	if aspect != str(ROLE_DEFAULT_ASPECT.get(role, "")) and not use_label:
		match aspect:
			"telescopic": toggle_txt += _tr(": extend", ": выдвижение", ru_lang)
			"lateral": toggle_txt += _tr(": shift", ": сдвиг", ru_lang)
			"rotation": toggle_txt += _tr(": rotate", ": поворот", ru_lang)
			"tilt": toggle_txt += _tr(": tilt", ": наклон", ru_lang)
	if ROLE_PHRASES.has(key) and side.is_empty() and not use_label:
		var ph: Array = ROLE_PHRASES[key]
		return {"pos": str(ph[1] if ru_lang else ph[0]), "neg": str(ph[3] if ru_lang else ph[2]), "toggle": toggle_txt}
	var base := noun + sfx
	var pos := ""
	var neg := ""
	match aspect:
		"vertical", "legs":
			if aspect == "legs":
				pos = base + " ▼"; neg = base + " ▲"
			else:
				pos = base + " ▲"; neg = base + " ▼"
		"lateral":
			pos = base + _tr(": shift →", ": сдвиг →", ru_lang); neg = base + _tr(": shift ←", ": сдвиг ←", ru_lang)
		"rotation":
			if role == "slew":
				pos = base + " →"; neg = base + " ←"
			else:
				pos = base + _tr(": rotate →", ": поворот →", ru_lang); neg = base + _tr(": rotate ←", ": поворот ←", ru_lang)
		"telescopic":
			pos = base + _tr(": extend", ": выдвинуть", ru_lang); neg = base + _tr(": retract", ": задвинуть", ru_lang)
		"tilt":
			pos = base + _tr(": tilt ▲", ": наклон ▲", ru_lang); neg = base + _tr(": tilt ▼", ": наклон ▼", ru_lang)
		"drive":
			pos = base + _tr(" fwd", " вперёд", ru_lang); neg = base + _tr(" back", " назад", ru_lang)
		"reach":
			pos = base + _tr(" out", " от себя", ru_lang); neg = base + _tr(" in", " к себе", ru_lang)
		"curl":
			pos = base + _tr(" dump", " высыпать", ru_lang); neg = base + _tr(" curl", " зачерпнуть", ru_lang)
		"clamp":
			pos = base + _tr(" close", " сжать", ru_lang); neg = base + _tr(" open", " разжать", ru_lang)
		_:
			pos = base + " +"; neg = base + " −"
	return {"pos": pos, "neg": neg, "toggle": toggle_txt}


# Probe metric that measures the "positive" caption of each role:aspect (sign -1 = the caption means the
# metric decreasing). Keys come from the native kinematic probe (get_vehicle_commands()[i]["probe"]).
const PROBE_METRIC := {
	"vertical": ["up", 1.0], "legs": ["up", -1.0], "reach": ["reach", 1.0], "telescopic": ["extend", 1.0],
	"rotation": ["yaw", -1.0], "lateral": ["lateral", 1.0], "drive": ["drive", 1.0], "clamp": ["spread", -1.0],
	"tilt": ["up", 1.0], # "tilt ▲": the tilting part (tray front, blade top edge) rises
}
const PROBE_MIN_LINEAR := 0.004 # m/s
const PROBE_MIN_ANGULAR := 0.25 # deg/s


static func _probe_metric_for(cls: Dictionary, vtype: String) -> Array:
	var aspect := str(cls.get("aspect", ""))
	if aspect == "curl":
		# "dump" tips the bucket mouth outward/up on an excavator stick, forward/down on a loader
		if vtype == "excavator":
			return ["pitch", 1.0]
		if vtype == "loader" or vtype == "dozer" or vtype == "tractor":
			return ["pitch", -1.0]
		return []
	return PROBE_METRIC.get(aspect, [])


## Axis a generic (unnamed) mechanism really moves along according to the probe: the metric whose response
## differs most between the two keys. Returns "" without probe data.
static func probe_aspect(cmd: Dictionary) -> String:
	var pr = cmd.get("probe", null)
	if not (pr is Dictionary):
		return ""
	var ds = (pr as Dictionary).get("short", null)
	var dl = (pr as Dictionary).get("long", null)
	if not (ds is Dictionary) or not (dl is Dictionary):
		return ""
	if not bool(ds.get("moved", false)) and not bool(dl.get("moved", false)):
		return ""
	# [aspect, metric, scale]: 5 cm/s of linear motion ~ 2 deg/s of rotation
	var best := ""
	var best_v := 1.0
	for c in [["vertical", "up", 0.05], ["lateral", "lateral", 0.05], ["telescopic", "extend", 0.05], ["rotation", "yaw", 2.0]]:
		var v := absf(float(dl.get(c[1], 0.0)) - float(ds.get(c[1], 0.0))) / float(c[2])
		if v > best_v * 1.2 or (best.is_empty() and v > 0.2):
			best = str(c[0])
			best_v = v
	return best


## Key that the kinematic probe says moves the mechanism toward the positive caption, or -1 when the probe
## has no clear answer (no data, nothing moved, or both keys move the same way).
static func probe_positive_key(cmd: Dictionary, cls: Dictionary, vtype: String = "") -> int:
	var pr = cmd.get("probe", null)
	if not (pr is Dictionary):
		return -1
	var met := _probe_metric_for(cls, vtype)
	if met.is_empty():
		return -1
	var ds = (pr as Dictionary).get("short", null)
	var dl = (pr as Dictionary).get("long", null)
	if not (ds is Dictionary) or not (dl is Dictionary):
		return -1
	if not bool(ds.get("moved", false)) and not bool(dl.get("moved", false)):
		return -1
	var name := str(met[0])
	var sgn := float(met[1])
	var vs := float(ds.get(name, 0.0)) * sgn
	var vl := float(dl.get(name, 0.0)) * sgn
	var d := vl - vs
	var floor_abs := PROBE_MIN_ANGULAR if name in ["yaw", "pitch"] else PROBE_MIN_LINEAR
	# The difference must be clear in absolute terms and against the larger of the two responses
	if absf(d) < maxf(floor_abs, 0.25 * maxf(absf(vs), absf(vl))):
		return -1
	return int(cmd.get("long_key", 0)) if d > 0.0 else int(cmd.get("short_key", 0))


## Which command key moves the mechanism in the "positive" direction (up / extend / right / forward / out).
## Measured by the native kinematic probe when available; otherwise the RoR convention: the long key
## lengthens the hydraulic beams (cylinder out = boom up, legs down, telescope out), and winch rope beams
## are the exception (shortening the rope lifts the hook).
static func positive_key(cmd: Dictionary, cls: Dictionary, vtype: String = "") -> int:
	var pk := probe_positive_key(cmd, cls, vtype)
	if pk != -1:
		return pk
	return convention_positive_key(cmd, cls)


static func convention_positive_key(cmd: Dictionary, cls: Dictionary) -> int:
	var sk := int(cmd.get("short_key", 0))
	var lk := int(cmd.get("long_key", 0))
	if str(cls.get("role", "")) == "winch" and str(cmd.get("kind", "command")) != "rotator":
		return sk
	return lk


static func _negative_key(cmd: Dictionary, cls: Dictionary, vtype: String = "") -> int:
	var pk := positive_key(cmd, cls, vtype)
	var sk := int(cmd.get("short_key", 0))
	var lk := int(cmd.get("long_key", 0))
	return lk if pk == sk else sk


static func detect_vehicle_type(roles: Dictionary, vehicle_name: String = "") -> String:
	var nm := vehicle_name.to_lower()
	if not nm.is_empty():
		for h in NAME_HINTS:
			if nm.find(str(h[0])) != -1:
				return str(h[1])
	if roles.has("tow"):
		return "tow"
	if roles.has("bucket") or (roles.has("arm") and roles.has("boom")):
		return "excavator"
	if roles.has("spreader") or roles.has("fork"):
		return "loader"
	if roles.has("winch") and (roles.has("boom") or roles.has("telescope") or roles.has("slew")):
		return "crane"
	if roles.has("tilt"):
		return "dump"
	if roles.has("blade"):
		return "grader" if roles.has("ripper") or roles.has("blade_moldboard") else "dozer"
	if roles.has("hitch"):
		return "tractor"
	if roles.has("winch") and roles.has("ramp"):
		return "tow"
	return "generic"


static func type_title(vtype: String, ru_lang: bool) -> String:
	var tt: Array = TYPE_TITLES.get(vtype, TYPE_TITLES["generic"])
	return str(tt[1] if ru_lang else tt[0])


static func _hold(cmd_i: int, key: int, text: String, role: String, positive: bool = true, measured: bool = false) -> Dictionary:
	return {"kind": "hold", "cmd": cmd_i, "key": key, "text": text, "role": role, "positive": positive, "probe": measured}


## Builds the grouped layout for a list of get_vehicle_commands() entries.
## Returns {"vehicle_type", "title", "has_mechanisms", "groups": [{"id","title","rows": [[cell,...],...]}], "entries": [...]}
## Cells: {"kind": "hold", "cmd", "key", "text", "role", "positive", "probe"} (press = set_command_key(key, 1), release = 0;
##        "probe" = direction measured by the native kinematic probe instead of the naming convention)
##        {"kind": "toggle", "cmd", "short_key", "long_key", "text", "role"} (toggle_command_pair)
##        {"kind": "pair", "cmd", "short_key", "long_key", "text", "is_1press"} (original label + −/+ for "Другое")
static func build_layout(cmds: Array, ru_lang: bool, vehicle_name: String = "") -> Dictionary:
	var entries: Array = []
	var by_role: Dictionary = {}
	var seen_pairs: Dictionary = {}
	var seen_captions: Dictionary = {}
	var roles_present: Dictionary = {}
	for i in range(cmds.size()):
		var cmd: Dictionary = cmds[i]
		var sk := int(cmd.get("short_key", 0))
		var lk := int(cmd.get("long_key", 0))
		var pair_id := "%d_%d" % [mini(sk, lk), maxi(sk, lk)]
		if seen_pairs.has(pair_id):
			continue
		seen_pairs[pair_id] = true
		var cls := classify(cmd)
		if str(cls["source"]) == "motion" and not bool(cls["toggle"]):
			var pa := probe_aspect(cmd)
			if not pa.is_empty():
				cls["aspect"] = pa
		var texts := button_texts(cmd, cls, ru_lang)
		# Two mechanisms that would get the same caption (e.g. grader "moldboard side shift" and "blade slide"):
		# keep the mod's own wording for the second one so the buttons stay distinguishable.
		var cap_id := "%s|%s|%s" % [texts["pos"], texts["neg"], texts["toggle"]]
		if seen_captions.has(cap_id):
			texts = button_texts(cmd, cls, ru_lang, true)
		seen_captions[cap_id] = true
		var e := {"cmd": i, "cls": cls, "texts": texts, "data": cmd}
		entries.append(e)
		var role := str(cls["role"])
		roles_present[role] = true
		if role == "blade" and _tok_match(tokenize(str(cmd.get("description", "")) + " " + str(cmd.get("label", ""))), ["moldboard", "mouldboard"], []):
			roles_present["blade_moldboard"] = true
		if not by_role.has(role):
			by_role[role] = []
		(by_role[role] as Array).append(e)

	var vtype := detect_vehicle_type(roles_present, vehicle_name)
	var main_rows: Array = []
	var toggles: Array = []
	var used: Dictionary = {}

	# Crane / excavator cross: boom up on top, slew left/right in the middle, boom down below.
	var boom_list: Array = by_role.get("boom", [])
	var slew_list: Array = by_role.get("slew", [])
	var boom_e: Dictionary = {}
	var slew_e: Dictionary = {}
	for e in boom_list:
		if not bool(e["cls"]["toggle"]) and str(e["cls"]["side"]).is_empty():
			boom_e = e
			break
	for e in slew_list:
		if not bool(e["cls"]["toggle"]):
			slew_e = e
			break
	if not boom_e.is_empty() and not slew_e.is_empty():
		var bc: Dictionary = boom_e["data"]
		var sc: Dictionary = slew_e["data"]
		var bm := probe_positive_key(bc, boom_e["cls"], vtype) != -1
		var sm := probe_positive_key(sc, slew_e["cls"], vtype) != -1
		main_rows.append([_hold(boom_e["cmd"], positive_key(bc, boom_e["cls"], vtype), boom_e["texts"]["pos"], "boom", true, bm)])
		main_rows.append([
			_hold(slew_e["cmd"], _negative_key(sc, slew_e["cls"], vtype), slew_e["texts"]["neg"], "slew", false, sm),
			_hold(slew_e["cmd"], positive_key(sc, slew_e["cls"], vtype), slew_e["texts"]["pos"], "slew", true, sm),
		])
		main_rows.append([_hold(boom_e["cmd"], _negative_key(bc, boom_e["cls"], vtype), boom_e["texts"]["neg"], "boom", false, bm)])
		used[boom_e["cmd"]] = true
		used[slew_e["cmd"]] = true

	for role in ROLE_ORDER:
		for e in by_role.get(role, []):
			if used.has(e["cmd"]):
				continue
			used[e["cmd"]] = true
			var c: Dictionary = e["data"]
			var cls: Dictionary = e["cls"]
			if bool(cls["toggle"]):
				toggles.append({"kind": "toggle", "cmd": e["cmd"], "short_key": int(c.get("short_key", 0)), "long_key": int(c.get("long_key", 0)), "text": str(e["texts"]["toggle"]), "role": role})
				continue
			var measured := probe_positive_key(c, cls, vtype) != -1
			var pos_cell := _hold(e["cmd"], positive_key(c, cls, vtype), e["texts"]["pos"], role, true, measured)
			var neg_cell := _hold(e["cmd"], _negative_key(c, cls, vtype), e["texts"]["neg"], role, false, measured)
			if str(cls["aspect"]) in ["lateral", "rotation"]:
				main_rows.append([neg_cell, pos_cell])
			else:
				main_rows.append([pos_cell, neg_cell])
	for ti in range(0, toggles.size(), 2):
		var row: Array = [toggles[ti]]
		if ti + 1 < toggles.size():
			row.append(toggles[ti + 1])
		main_rows.append(row)

	var other_rows: Array = []
	for e in by_role.get("other", []):
		var c2: Dictionary = e["data"]
		other_rows.append([{"kind": "pair", "cmd": e["cmd"], "short_key": int(c2.get("short_key", 0)), "long_key": int(c2.get("long_key", 0)), "text": _clean_label(c2), "is_1press": bool(c2.get("is_1press", false))}])

	var has_mech := false
	for r in roles_present.keys():
		if not PASSIVE_ROLES.has(str(r)) and str(r) != "blade_moldboard":
			has_mech = true
			break
	var groups: Array = []
	if not main_rows.is_empty():
		groups.append({"id": "main", "title": "", "rows": main_rows})
	if not other_rows.is_empty():
		groups.append({"id": "other", "title": _tr("Other", "Другое", ru_lang), "rows": other_rows})
	return {
		"vehicle_type": vtype,
		"title": type_title(vtype, ru_lang),
		"has_mechanisms": has_mech,
		"groups": groups,
		"entries": entries,
	}


## Plain-text rendering of a layout (for tests / logs / review).
static func layout_to_text(layout: Dictionary) -> String:
	var lines := PackedStringArray()
	lines.append(str(layout.get("title", "")))
	for g in layout.get("groups", []):
		if not str(g.get("title", "")).is_empty():
			lines.append("  -- %s --" % str(g["title"]))
		for row in g.get("rows", []):
			var parts := PackedStringArray()
			for cell in row:
				var k := str(cell.get("kind", ""))
				if k == "hold":
					parts.append("[ %s ]" % str(cell["text"]))
				elif k == "toggle":
					parts.append("[ %s (вкл/выкл) ]" % str(cell["text"]))
				else:
					parts.append("[ %s  %s ]" % [str(cell["text"]), "(вкл/выкл)" if bool(cell.get("is_1press", false)) else "− / +"])
			var ln := "  ".join(parts)
			if (row as Array).size() == 1 and str((row as Array)[0].get("kind", "")) == "hold":
				ln = "        " + ln
			lines.append("  " + ln)
	return "\n".join(lines)
