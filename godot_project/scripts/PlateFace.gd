extends Control
class_name PlateFace
## The face of a number plate and what may be written on it: the long one, 520 x 112 mm, or the square one with two rows.
## The same drawing is the preview in the menu and, rendered once, the texture on the car (main/Plates.gd).

const SIZE_MM := Vector2(520, 112)
const SQUARE_MM := {"ru": Vector2(290, 170), "de": Vector2(340, 200), "pl": Vector2(305, 214), "own": Vector2(290, 170)}
const SQUARE_ELSE := Vector2(280, 200)
const CAP := 0.655          # height of a capital letter of the font, of the font size
const INK := Color("16181b")
const WHITE := Color("f1f2ee")
const EU_BLUE := Color("1c3f94")
const FREE_MAX := 12        # letters of the player's own text; a nickname has 10 at most

## text and region: groups of [kind, at least, at most], kinds L letter, 9 digit, A either, * anything allowed.
const STYLES := {
	"ru": {"en": "Russia", "ru": "Россия", "letters": "ABEKMHOPCTYX", "text": [["L", 1, 1], ["9", 3, 3], ["L", 2, 2]], "region": [["9", 2, 3]],
		"region_en": "Region", "region_ru": "Регион", "sample": ["A123BC", "77"]},
	"kz": {"en": "Kazakhstan", "ru": "Казахстан", "letters": "ABCDEFGHIJKLMNOPQRSTUVWXYZ", "text": [["9", 3, 3], ["L", 2, 3]], "region": [["9", 2, 2]],
		"region_en": "Region", "region_ru": "Регион", "sample": ["123ABC", "02"]},
	"by": {"en": "Belarus", "ru": "Беларусь", "letters": "ABEIKMHOPCTX", "text": [["9", 4, 4], ["L", 2, 2]], "region": [["9", 1, 1]],
		"region_en": "Region", "region_ru": "Регион", "sample": ["1234AB", "7"]},
	"ua": {"en": "Ukraine", "ru": "Украина", "letters": "ABCEHIKMOPTX", "text": [["9", 4, 4], ["L", 2, 2]], "region": [["L", 2, 2]],
		"region_en": "Region", "region_ru": "Регион", "sample": ["1234BC", "AA"]},
	"de": {"en": "Germany", "ru": "Германия", "letters": "ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÜ", "text": [["L", 1, 2], ["9", 1, 4]], "region": [["L", 1, 3]],
		"region_en": "City", "region_ru": "Город", "sample": ["AB1234", "M"]},
	"pl": {"en": "Poland", "ru": "Польша", "letters": "ABCDEFGHIJKLMNOPQRSTUVWXYZ", "text": [["A", 4, 5]], "region": [["L", 2, 3]],
		"region_en": "Region", "region_ru": "Регион", "sample": ["12345", "WA"]},
	"eu": {"en": "Europe", "ru": "Европа", "letters": "ABCDEFGHIJKLMNOPQRSTUVWXYZ", "text": [["*", 1, 9]], "region": [["L", 1, 3]],
		"region_en": "Country", "region_ru": "Страна", "sample": ["AB-123-CD", "F"]},
	"own": {"en": "My text", "ru": "Свой текст", "letters": "", "text": [["*", 1, FREE_MAX]], "region": [], "region_en": "", "region_ru": "", "sample": ["RIXOF", ""]},
}
const BADGES := ["", "ru", "kz", "by", "ua", "eu"]
const LOOKS := [ # own text: [plate, letters]
	[WHITE, INK], [Color("15171a"), Color("f0f0ec")], [Color("f2bd1d"), INK], [Color("1d4fa8"), Color("f4f5f7")], [Color("b3202a"), Color("f6f4f0")],
]
## Letters that look the same in both alphabets
const TWINS := {"А": "A", "В": "B", "Е": "E", "К": "K", "М": "M", "Н": "H", "О": "O", "Р": "P", "С": "C", "Т": "T", "У": "Y", "Х": "X", "І": "I"}

static var _font: FontVariation

var square := false:
	set(v):
		square = v
		queue_redraw()
var cfg := {}:
	set(v):
		cfg = v
		queue_redraw()


static func measure(style: String, two_rows: bool) -> Vector2:
	return SQUARE_MM.get(style, SQUARE_ELSE) if two_rows else SIZE_MM


# --- what may be written -----------------------------------------------------------------------------------------

static func _fits(kind: String, c: String, letters: String) -> bool:
	match kind:
		"L": return c in letters
		"9": return c >= "0" and c <= "9"
		"A": return (c >= "0" and c <= "9") or c in letters
	return (c >= "0" and c <= "9") or (c >= "A" and c <= "Z") or (c >= "a" and c <= "z") or (c >= "А" and c <= "я") or c in "ЁёІіЇїЄєӘәҒғҚқҢңӨөҰұҮүҺһЎў -._"


## Keeps what fits the pattern, in order: "а 123 вс" -> "A123BC". Characters in the wrong place are dropped.
static func filter(style: String, field: String, raw: String) -> String:
	var spec: Dictionary = STYLES[style]
	var groups: Array = spec[field]
	var out := ""
	var g := 0
	var n := 0
	for i in raw.length():
		if g >= groups.size():
			break
		var c := raw[i]
		if style != "own":
			c = c.to_upper()
			c = TWINS.get(c, c)
		if n == groups[g][2] or (not _fits(groups[g][0], c, spec.letters) and n >= groups[g][1]):
			if g + 1 >= groups.size():
				if n == groups[g][2]: break
				continue
			if not _fits(groups[g + 1][0], c, spec.letters):
				continue
			g += 1
			n = 0
		if _fits(groups[g][0], c, spec.letters) and not (out.is_empty() and c == " "):
			out += c
			n += 1
	return out


static func complete(style: String, field: String, value: String) -> bool:
	var spec: Dictionary = STYLES[style]
	var groups: Array = spec[field]
	if filter(style, field, value) != value:
		return false
	var g := 0
	var n := 0
	for i in value.length():
		if n == groups[g][2] or not _fits(groups[g][0], value[i], spec.letters):
			if n < groups[g][1]:
				return false
			g += 1
			n = 0
		n += 1
	return groups.is_empty() or (g == groups.size() - 1 and n >= groups[g][1] and not value.strip_edges().is_empty())


static func most(style: String, field: String) -> int:
	var n := 0
	for g: Array in STYLES[style][field]:
		n += g[2]
	return n


## "letter, 3 digits, 2 letters"
static func rule(style: String, field: String) -> String:
	var out := PackedStringArray()
	for g: Array in STYLES[style][field]:
		var many: String = str(g[2]) if g[1] == g[2] else "%d-%d" % [g[1], g[2]]
		var n: int = g[2]
		match g[0]:
			"L": out.append(many + " " + (Loc.t("letter" if n == 1 else "letters", Loc.ru_plural(n, "буква", "буквы", "букв"))))
			"9": out.append(many + " " + (Loc.t("digit" if n == 1 else "digits", Loc.ru_plural(n, "цифра", "цифры", "цифр"))))
			"A": out.append(many + " " + Loc.t("letters or digits", "букв или цифр"))
			_: out.append(Loc.t("up to %d characters", "до %d символов") % n)
	return ", ".join(out)


static func random(style: String) -> Dictionary:
	var out := {}
	for field: String in ["text", "region"]:
		var s := ""
		for g: Array in STYLES[style][field]:
			for i in g[2]:
				s += str(randi() % 10) if g[0] in ["9", "A"] else STYLES[style].letters[randi() % STYLES[style].letters.length()]
		out[field] = s
	match style:
		"ru":
			out.region = ["77", "78", "99", "116", "161", "177", "23", "54", "66", "25"].pick_random()
			if out.text.substr(1, 3) == "000": out.text = out.text[0] + "001" + out.text.substr(4)
		"kz": out.region = "%02d" % randi_range(1, 20)
		"by": out.region = str(randi_range(1, 7))
		"ua": out.region = ["AA", "BC", "AE", "BH", "AX", "KA", "AB", "BB"].pick_random()
		"de": out.region = ["B", "M", "HH", "K", "S", "F", "D", "DD"].pick_random()
		"pl": out.region = ["WA", "KR", "GD", "PO", "DW", "WX"].pick_random()
		"eu":
			out.region = ["F", "I", "E", "NL", "CZ", "LT", "LV", "EST"].pick_random()
			var l: String = STYLES.eu.letters
			out.text = "%s%s-%03d-%s%s" % [l[randi() % 26], l[randi() % 26], randi_range(1, 999), l[randi() % 26], l[randi() % 26]]
	return out


# --- the drawing -------------------------------------------------------------------------------------------------

static func font() -> Font:
	if _font == null:
		_font = FontVariation.new()
		_font.base_font = load("res://assets/fonts/SofiaSansCondensed.ttf")
		_font.variation_opentype = {TextServerManager.get_primary_interface().name_to_tag("wght"): 720}
	return _font


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR


func _draw() -> void:
	if cfg.is_empty():
		return
	var style := str(cfg.style)
	var badge := bool(cfg.flag)
	var text := str(cfg.text)
	var region := str(cfg.region)
	var paper := WHITE
	var ink := INK
	if style == "own":
		paper = LOOKS[cfg.look][0]
		ink = LOOKS[cfg.look][1]
	var mm := measure(style, square)
	_box(Rect2(Vector2.ZERO, mm), paper.darkened(0.25), 11)
	_box(Rect2(Vector2(1.5, 1.5), mm - Vector2(3, 3)), ink, 10)
	_box(Rect2(Vector2(5, 5), mm - Vector2(10, 10)), paper, 7)
	if square:
		_draw_rows(style, text, region, badge, paper, ink, mm)
		return
	var left := 16.0
	var right := 504.0
	match style:
		"ru":
			var wall := 386.0
			_fill(Rect2(wall, 4, 3.5, 104), ink)
			_groups([[text.substr(0, 1), 58.0], [text.substr(1, 3), 76.0], [text.substr(4), 58.0]], left, wall - 8, 92.0, ink, 12.0)
			_groups([[region, 58.0]], wall + 8, 510, 74.0 if badge else 84.0, ink)
			if badge:
				_groups([["RUS", 18.0]], wall + 14, wall + 66, 99.0, ink)
				_flag("ru", Rect2(wall + 72, 81, 32, 19))
		"kz":
			if badge:
				_flag("kz", Rect2(16, 20, 46, 29))
				_groups([["KZ", 28.0]], 14, 64, 90.0, ink)
				left = 74.0
			var wall := 402.0
			_fill(Rect2(wall, 4, 3.5, 104), ink)
			_groups([[text.substr(0, 3), 74.0], [text.substr(3), 74.0]], left, wall - 8, 93.0, ink, 20.0)
			_groups([[region, 74.0]], wall + 8, 508, 93.0, ink)
		"by":
			if badge:
				_flag("by", Rect2(16, 22, 44, 25))
				_groups([["BY", 26.0]], 14, 62, 88.0, ink)
				left = 70.0
			_groups([[text.substr(0, 4), 76.0], [text.substr(4) + ("-" + region if region else ""), 76.0]], left, right, 94.0, ink, 24.0)
		"ua":
			if badge:
				_strip("ua", "UA")
				left = 62.0
			_groups([[region, 76.0], [text.substr(0, 4), 76.0], [text.substr(4), 76.0]], left, right, 94.0, ink, 20.0)
		"de":
			if badge:
				_strip("eu", "D")
				left = 60.0
			var cut := 0
			while cut < text.length() and not (text[cut] >= "0" and text[cut] <= "9"):
				cut += 1
			var at := _groups([[region, 75.0], ["", 34.0], [text.substr(0, cut), 75.0], [text.substr(cut), 75.0]], left, right, 93.5, ink, 13.0)
			if at.size() > 1:       # the two stickers
				for y: float in [36.0, 76.0]:
					_disc(Vector2(at[1], y), 14.0, Color("c9ccd0"))
					_disc(Vector2(at[1], y), 9.5, Color("8f979f") if y < 50.0 else Color("d98a2b"))
		"pl":
			if badge:
				_strip("eu", "PL")
				left = 60.0
			_groups([[region, 76.0], [text, 76.0]], left, right, 94.0, ink, 26.0)
		"eu":
			if badge:
				_strip("eu", region)
				left = 60.0
			_groups([[text, 76.0]], left, right, 94.0, ink)
		"own":
			var code := str(cfg.badge)
			if badge and code == "eu":
				_strip("eu", "EU")
				left = 60.0
			elif badge and code in STYLES:
				_flag(code, Rect2(16, 22, 46, 28))
				_groups([[{"ru": "RUS", "kz": "KZ", "by": "BY", "ua": "UA"}[code], 25.0]], 13, 65, 89.0, ink)
				left = 74.0
			# Room for tails below the line and marks above the capitals
			var tails := range(text.length()).any(func(i: int) -> bool: return text[i] in "gjpqyруфцщдДЦЩҚқҒғҢңҺһ_")
			var marks := range(text.length()).any(func(i: int) -> bool: return text[i] in "ЁЇЙЎ")
			var cap := 74.0 - (12.0 if tails else 0.0) - (12.0 if marks else 0.0)
			_groups([[text, cap]], left, right, 93.0 - (10.0 if tails else 0.0) - (0.0 if marks else (74.0 - cap) * 0.12), ink)


## Two rows. Russia as drawn in GOST R 50577 (type 1A); the others keep the order their long plates have.
func _draw_rows(style: String, text: String, region: String, badge: bool, paper: Color, ink: Color, mm: Vector2) -> void:
	var left := 14.0
	var right := mm.x - 14.0
	var cap := 76.0
	var high := mm.y * 0.5 - (mm.y * 0.5 - cap) * 0.42      # the line the upper row stands on
	var low := mm.y - (mm.y * 0.5 - cap) * 0.62 - 3.0
	match style:
		"ru":
			cap = 62.0
			_groups([[text.substr(0, 1), cap], [text.substr(1, 3), cap]], left, right, 76.0, ink, 22.0)
			var box := Rect2(172, 84, 114, 82)
			_box(box, ink, 8)
			_box(Rect2(box.position + Vector2(3.5, 3.5), box.size - Vector2(4.5, 4.5)), paper, 6)
			_groups([[text.substr(4), cap]], left, box.position.x - 6, 156.0, ink)
			_groups([[region, 46.0 if badge else 56.0]], box.position.x + 8, box.end.x - 6, 139.0 if badge else 153.0, ink)
			if badge:
				_groups([["RUS", 15.0]], box.position.x + 14, box.position.x + 62, 160.0, ink)
				_flag("ru", Rect2(box.position.x + 68, 144, 28, 17))
		"kz":       # the flag stands over the window of the region
			_box(Rect2(5, 102, 78, 93), ink, 7)
			_box(Rect2(5, 105.5, 74.5, 89.5), paper, 6)
			if badge:
				_flag("kz", Rect2(18, 20, 50, 31))
				_groups([["KZ", 27.0]], 12, 74, 88.0, ink)
			_groups([[region, 58.0]], 11, 76, 180.0, ink)
			_groups([[text.substr(0, 3), cap]], 90, right, high, ink)
			_groups([[text.substr(3), cap]], 90, right, low, ink)
		"by":
			var from := left
			if badge:
				_flag("by", Rect2(16, 22, 42, 24))
				_groups([["BY", 24.0]], 12, 62, 82.0, ink)
				from = 68.0
			_groups([[text.substr(0, 4), cap]], from, right, high, ink)
			_groups([[text.substr(4) + ("-" + region if region else ""), cap]], left, right, low, ink)
		"ua":
			if badge:
				_strip("ua", "UA")
				left = 58.0
			_groups([[text.substr(0, 4), cap]], left, right, high, ink)
			_groups([[region, cap], [text.substr(4), cap]], left, right, low, ink, 14.0)
		"de":
			if badge:
				_strip("eu", "D")
				left = 58.0
			var cut := 0
			while cut < text.length() and not (text[cut] >= "0" and text[cut] <= "9"):
				cut += 1
			var at := _groups([[region, cap], ["", 34.0], ["", 0.0], ["", 0.0]], left, right, high, ink, 6.0)
			for y: float in [high - 58.0, high - 18.0]:
				_disc(Vector2(at[1], y), 14.0, Color("c9ccd0"))
				_disc(Vector2(at[1], y), 9.5, Color("8f979f") if y < high - 40.0 else Color("d98a2b"))
			_groups([[text.substr(0, cut), cap], [text.substr(cut), cap]], left, right, low, ink, 16.0)
		"pl":
			if badge:
				_strip("eu", "PL")
				left = 58.0
			_groups([[region, cap]], left, right, high, ink)
			_groups([[text, cap]], left, right, low, ink)
		_:
			var code := str(cfg.badge) if style == "own" else "eu"
			if badge and code == "eu":
				_strip("eu", "EU" if style == "own" else region)
				left = 58.0
			elif badge and code in STYLES:
				_flag(code, Rect2(16, 18, 42, 26))
				_groups([[{"ru": "RUS", "kz": "KZ", "by": "BY", "ua": "UA"}[code], 21.0]], 13, 61, 74.0, ink)
			var rows := _halves(text)
			cap = minf(cap, mm.y * 0.5 - 26.0)
			if rows.size() == 1:
				var one := left if badge and code == "eu" else (68.0 if badge and code in STYLES else left)
				_groups([[text, 82.0]], one, right, mm.y * 0.5 + 41.0, ink)
			else:
				_groups([[rows[0], cap]], 68.0 if badge and code != "eu" and code in STYLES else left, right, mm.y * 0.5 - 7.0, ink)
				_groups([[rows[1], cap]], left, right, mm.y - 19.0, ink)


## Where a free text breaks into two rows: at a gap near its middle, before a capital, or in the middle of a long one.
static func _halves(text: String) -> PackedStringArray:
	var n := text.length()
	var best := -1
	for i in range(1, n - 1):
		if text[i] in " -._" and (best < 0 or absi(2 * i + 1 - n) < absi(2 * best + 1 - n)):
			best = i
	if best > 0:
		return [text.left(best), text.substr(best + 1)]
	for i in range(2, n - 1):       # SkrinVex
		if text[i] == text[i].to_upper() and text[i - 1] != text[i - 1].to_upper():
			return [text.left(i), text.substr(i)]
	return [text] if n <= 5 else [text.left((n + 1) / 2), text.substr((n + 1) / 2)]


func _k() -> float:
	return size.x / measure(str(cfg.get("style", "")), square).x


func _box(r: Rect2, c: Color, radius: float) -> void:
	var s := StyleBoxFlat.new()
	s.bg_color = c
	s.set_corner_radius_all(roundi(radius * _k()))
	draw_style_box(s, Rect2(r.position * _k(), r.size * _k()))


func _fill(r: Rect2, c: Color) -> void:
	draw_rect(Rect2(r.position * _k(), r.size * _k()), c)


func _disc(at: Vector2, r: float, c: Color) -> void:
	draw_circle(at * _k(), r * _k(), c, true, -1.0, true)


static func _wide(text: String, cap: float) -> float:
	var out := 0.0
	for c in text:      # letter by letter, as it is drawn: without kerning
		out += font().get_string_size(c, HORIZONTAL_ALIGNMENT_LEFT, -1, 200).x
	return out * cap / (CAP * 200.0) + maxf(text.length() - 1.0, 0.0) * cap * 0.055


## Groups of [text, height] side by side, centred between two edges and squeezed when they are too long. An empty text
## leaves its height as free width. Returns the middle of every group.
func _groups(list: Array, from: float, to: float, base: float, ink: Color, gap := 0.0) -> Array:
	var parts := list.filter(func(g: Array) -> bool: return not (g[0] as String).is_empty() or list.size() == 4)
	var total := gap * maxf(parts.size() - 1.0, 0.0)
	for g: Array in parts:
		total += g[1] if (g[0] as String).is_empty() else _wide(g[0], g[1])
	if total <= 0.0:
		return []
	# Wide letters look like the pressed ones of a real plate; long texts get narrow ones, then smaller ones.
	var squeeze := clampf((to - from) / total, 0.56, 1.22)
	var small := minf(1.0, (to - from) / (total * squeeze))
	var x := (from + to - total * squeeze * small) * 0.5
	var y := base
	if small < 1.0:
		y -= (list[0][1] as float) * (1.0 - small) * 0.5
	var middles := []
	for g: Array in parts:
		var cap: float = g[1] * small
		var px := maxi(1, roundi(cap / CAP * _k()))
		var wide: float = g[1] * squeeze * small if (g[0] as String).is_empty() else _wide(g[0], g[1]) * squeeze * small
		middles.append(x + wide * 0.5)
		var cx := x
		for i in (g[0] as String).length():
			var c := (g[0] as String)[i]
			draw_set_transform(Vector2(cx, y) * _k(), 0.0, Vector2(squeeze, 1.0))
			draw_string(font(), Vector2.ZERO, c, HORIZONTAL_ALIGNMENT_LEFT, -1, px, ink)
			cx += (_wide(c, cap) + cap * 0.055) * squeeze
		x += wide + gap * squeeze * small
	draw_set_transform(Vector2.ZERO)
	return middles


## The blue strip at the left edge: stars or a flag above the letters of the country.
func _strip(kind: String, code: String) -> void:
	var tall := measure(str(cfg.style), square).y
	_box(Rect2(5, 5, 44, tall - 10), EU_BLUE, 6)
	if kind == "eu":
		for i in 12:
			_star(Vector2(27, 34) + Vector2.from_angle(TAU * i / 12.0) * 14.5, 3.6, Color("ffd21f"))
	else:
		_flag(kind, Rect2(12, 17, 30, 20))
	_groups([[code, 25.0]], 8, 46, tall - 20.0, Color.WHITE)


func _star(at: Vector2, r: float, c: Color) -> void:
	var pts := PackedVector2Array()
	for i in 10:
		pts.append((at + Vector2.from_angle(-PI * 0.5 + TAU * i / 10.0) * (r if i % 2 == 0 else r * 0.42)) * _k())
	draw_colored_polygon(pts, c)


func _flag(code: String, r: Rect2) -> void:
	_fill(r.grow(0.8), Color(0, 0, 0, 0.35))
	var bands: Array = {
		"ru": [[1.0, "ffffff"], [1.0, "1c4fa1"], [1.0, "d22b2b"]],
		"ua": [[1.0, "1f5fc0"], [1.0, "ffd21f"]],
		"by": [[2.0, "c8313e"], [1.0, "4aa657"]],
		"kz": [[1.0, "00afca"]],
	}[code]
	var sum := 0.0
	for b: Array in bands:
		sum += b[0]
	var y := r.position.y
	for b: Array in bands:
		var h: float = r.size.y * b[0] / sum
		_fill(Rect2(r.position.x, y, r.size.x, h), Color(b[1] as String))
		y += h
	if code == "by":        # the ornament at the hoist
		_fill(Rect2(r.position, Vector2(r.size.x * 0.12, r.size.y)), Color.WHITE)
		for i in 5:
			var c := r.position + Vector2(r.size.x * 0.06, r.size.y * (i + 0.5) / 5.0)
			draw_colored_polygon(PackedVector2Array([(c + Vector2(0, -2.0)) * _k(), (c + Vector2(1.8, 0)) * _k(), (c + Vector2(0, 2.0)) * _k(), (c + Vector2(-1.8, 0)) * _k()]), Color("c8313e"))
	elif code == "kz":      # the sun over the wings, and the ornament
		var c := r.position + Vector2(r.size.x * 0.53, r.size.y * 0.42)
		var gold := Color("fec50c")
		for i in 16:
			var d := Vector2.from_angle(TAU * i / 16.0)
			draw_line((c + d * r.size.y * 0.2) * _k(), (c + d * r.size.y * 0.29) * _k(), gold, 1.1 * _k(), true)
		_disc(c, r.size.y * 0.17, gold)
		draw_arc((c + Vector2(0, -r.size.y * 0.06)) * _k(), r.size.y * 0.42 * _k(), PI * 0.18, PI * 0.82, 14, gold, r.size.y * 0.07 * _k(), true)
		_fill(Rect2(r.position + Vector2(r.size.x * 0.04, r.size.y * 0.08), Vector2(r.size.x * 0.04, r.size.y * 0.84)), gold)
