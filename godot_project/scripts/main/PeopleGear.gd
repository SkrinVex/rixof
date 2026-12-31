extends RefCounted
## What the driver, passengers and dummies can wear and what it saves them from. How it looks: GearShapes.gd, what it does
## in a crash: Gear in RoRDummy.h.
## The gear of one person is a list of short strings, one thing for each place and the colour: ["helmet_bike", "elbows",
## "color:red"], [] = nothing. That is what settings, saved worlds and other players get; only `clean` reads such lists.

const PLACES := ["head", "face", "neck", "body", "elbows", "hands", "knees"]
const PLACE_NAMES := {"head": ["Head", "Голова"], "face": ["Eyes", "Глаза"], "neck": ["Neck", "Шея"], "body": ["Body", "Корпус"],
	"elbows": ["Elbows", "Локти"], "hands": ["Hands", "Кисти"], "knees": ["Knees", "Колени"]}
# blow: part of the body -> how much of a blow on it the thing takes away, 0..1; jolt: the same for the jerk of a hard stop
# and the belt, where a helmet is no help. A heavy blow gets through more, down to 0.6 of the number (GearLeaves).
const ITEMS := {
	"helmet_full": {"place": "head", "en": "Full-face helmet", "ru": "Мотошлем", "blow": {"head": 0.80, "neck": 0.30}},
	"helmet_open": {"place": "head", "en": "Open helmet", "ru": "Открытый шлем", "blow": {"head": 0.62, "neck": 0.10}},
	"helmet_bike": {"place": "head", "en": "Bicycle helmet", "ru": "Велошлем", "blow": {"head": 0.48}},
	"helmet_tank": {"place": "head", "en": "Tanker helmet", "ru": "Танковый шлем", "blow": {"head": 0.38}},
	"helmet_hard": {"place": "head", "en": "Hard hat", "ru": "Каска", "blow": {"head": 0.35}},
	"bucket": {"place": "head", "en": "Bucket", "ru": "Ведро", "blow": {"head": 0.20}},
	"ushanka": {"place": "head", "en": "Ushanka", "ru": "Ушанка", "blow": {"head": 0.12}},
	"cone": {"place": "head", "en": "Traffic cone", "ru": "Конус", "blow": {"head": 0.06}},
	"santa": {"place": "head", "en": "Santa hat", "ru": "Колпак Мороза"},
	"shades": {"place": "face", "en": "Sunglasses", "ru": "Тёмные очки"},
	"collar": {"place": "neck", "en": "Neck brace", "ru": "Защита шеи", "blow": {"neck": 0.50}, "jolt": {"neck": 0.55}},
	"armor": {"place": "body", "en": "Body armour", "ru": "Черепаха", "blow": {"chest": 0.60, "pelvis": 0.25, "elbow": 0.35}, "jolt": {"chest": 0.15}},
	"vest": {"place": "body", "en": "Hi-vis vest", "ru": "Жилет"},
	"elbows": {"place": "elbows", "en": "Elbow pads", "ru": "Налокотники", "blow": {"elbow": 0.75}},
	"gloves": {"place": "hands", "en": "Gloves", "ru": "Перчатки", "blow": {"hand": 0.60}},
	"knees": {"place": "knees", "en": "Knee pads", "ru": "Наколенники", "blow": {"knee": 0.75, "foot": 0.40}},
}
const SETS := [
	{"id": "scooter", "en": "Scooter", "ru": "Самокатчик", "gear": ["helmet_bike", "elbows", "gloves", "knees"]},
	{"id": "biker", "en": "Biker", "ru": "Мотоциклист", "gear": ["helmet_full", "armor", "gloves", "knees"]},
	{"id": "racer", "en": "Racer", "ru": "Гонщик", "gear": ["helmet_full", "collar", "gloves"]},
	{"id": "worker", "en": "Worker", "ru": "Работяга", "gear": ["helmet_hard", "vest", "gloves"]},
]
const COLORS := {"red": Color(0.76, 0.05, 0.04), "orange": Color(0.96, 0.40, 0.04), "yellow": Color(0.95, 0.74, 0.08), "green": Color(0.12, 0.50, 0.17),
	"blue": Color(0.07, 0.27, 0.74), "pink": Color(0.93, 0.33, 0.58), "white": Color(0.90, 0.90, 0.88), "black": Color(0.11, 0.11, 0.12)}
const COLOR := "red"
const NODES := {"pelvis": [0], "chest": [1], "neck": [2], "head": [3], "elbow": [4, 6], "hand": [5, 7], "knee": [8, 10], "foot": [9, 11]}   # order of "nodes" in get_dummy_states
const ZONES := {"head": 0, "neck": 1, "chest": 2, "pelvis": 3}                                                                              # order of set_dummy_gear
const PART_NAMES := {"head": ["head", "голова"], "neck": ["neck", "шея"], "chest": ["chest", "грудь"], "pelvis": ["pelvis", "таз"],
	"elbow": ["elbows", "локти"], "hand": ["hands", "кисти"], "knee": ["knees", "колени"], "foot": ["feet", "стопы"]}

static var _guards := {}


## Any list, also from a file or another player, as it is kept: known things only, one for each place, in the order of places.
static func clean(raw: Variant) -> Array:
	var on := {}
	var color := COLOR
	if raw is Array:
		for v: Variant in raw.slice(0, 32):
			if not v is String:
				continue
			if ITEMS.has(v):
				on[ITEMS[v].place] = v
			elif v.begins_with("color:") and COLORS.has(v.substr(6)):
				color = v.substr(6)
	var out := []
	for place: String in PLACES:
		if on.has(place):
			out.append(on[place])
	if not out.is_empty():
		out.append("color:" + color)
	return out


static func things(gear: Array) -> Array:
	return gear.filter(func(v: String) -> bool: return ITEMS.has(v))


static func color_of(gear: Array) -> String:
	return gear.back().substr(6) if not gear.is_empty() and str(gear.back()).begins_with("color:") else COLOR


static func accent(gear: Array) -> Color:
	return COLORS.get(color_of(gear), COLORS[COLOR])


## The thing goes on in the place of another one, or off when it is on.
static func toggled(gear: Array, item: String) -> Array:
	return clean(gear.filter(func(v: String) -> bool: return v != item) if gear.has(item) else gear + [item])


static func painted(gear: Array, color: String) -> Array:
	return clean(gear + ["color:" + color])


## Part of the body -> how much of a blow on it all the things together take away.
static func blows(gear: Array) -> Dictionary:
	return _sum(gear, "blow")


static func _sum(gear: Array, kind: String) -> Dictionary:
	var left := {}
	for item: String in things(gear):
		var one: Dictionary = ITEMS[item].get(kind, {})
		for part: String in one:
			left[part] = float(left.get(part, 1.0)) * (1.0 - float(one[part]))
	for part: String in left:
		left[part] = 1.0 - float(left[part])
	return left


## Arguments of set_dummy_gear. key: 0 = no protection, equal for equal protection.
static func guard(gear: Array) -> Dictionary:
	var worn := things(gear)
	var id := ",".join(worn)
	if not _guards.has(id):
		var blow := PackedFloat32Array()
		blow.resize(12)
		var jolt := PackedFloat32Array()
		jolt.resize(8)
		var b := blows(worn)
		for part: String in b:
			for n: int in NODES[part]:
				blow[n] = b[part]
		var j := _sum(worn, "jolt")
		for zone: String in j:
			jolt[ZONES[zone]] = j[zone]
		_guards[id] = {"blow": blow, "jolt": jolt, "key": 0 if b.is_empty() and j.is_empty() else (id.hash() & 0x3fffffff) + 1}
	return _guards[id]


static func title(item: String) -> String:
	return Loc.t(ITEMS[item].en, ITEMS[item].ru)


## "head up to 80%, neck up to 30%", for a hint.
static func promise(item: String) -> String:
	var b: Dictionary = ITEMS[item].get("blow", {})
	if b.is_empty():
		return Loc.t("just for looks", "только для вида")
	return ", ".join(b.keys().map(func(part: String) -> String:
		return "%s −%d%%" % [Loc.t(PART_NAMES[part][0], PART_NAMES[part][1]), roundi(b[part] * 100.0)]))
