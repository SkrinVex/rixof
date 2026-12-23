extends VBoxContainer
class_name SuspensionPage
## Suspension tab of the configurator. Works for every vehicle: the engine finds the springs itself.
## Everything applies at once; the bars show the live travel of each wheel.

signal changed(values: Dictionary)
signal bounce_requested()

## Set by the owner: () -> Dictionary of get_vehicle_suspension(), () -> PackedFloat32Array of get_wheel_travel()
var read_info := Callable()
var read_travel := Callable()

## key: [minimum, maximum, step, stock, slider units per value]
const KEYS := {
	"spring": [50.0, 200.0, 5.0, 100.0, 100.0],
	"height": [-12.0, 15.0, 0.5, 0.0, 100.0],
	"bump": [30.0, 250.0, 5.0, 100.0, 100.0],
	"rebound": [30.0, 250.0, 5.0, 100.0, 100.0],
	"antiroll": [0.0, 200.0, 10.0, 0.0, 100.0],
}
const AXLES := ["front", "rear"]
## front and rear, in slider units
const PRESETS := {
	"stock": {"spring": [100, 100], "height": [0, 0], "bump": [100, 100], "rebound": [100, 100], "antiroll": [0, 0]},
	"comfort": {"spring": [70, 70], "height": [1, 1], "bump": [85, 85], "rebound": [105, 105], "antiroll": [0, 0]},
	"sport": {"spring": [130, 125], "height": [-2, -2], "bump": [110, 110], "rebound": [120, 120], "antiroll": [30, 20]},
	"track": {"spring": [170, 160], "height": [-4, -3.5], "bump": [120, 120], "rebound": [135, 135], "antiroll": [60, 40]},
	"drift": {"spring": [150, 110], "height": [-3, -2], "bump": [115, 100], "rebound": [125, 110], "antiroll": [80, 10]},
	"offroad": {"spring": [85, 85], "height": [8, 8], "bump": [105, 105], "rebound": [115, 115], "antiroll": [0, 0]},
}
const DIM := Color(0.65, 0.72, 0.80)
const LIGHT := Color(0.84, 0.88, 0.94)
const ACCENT := Color(0.96, 0.62, 0.30)

var values := clean({})
var linked := true
var _rows := {}       # "front_spring" -> {slider, val}
var _presets := {}    # id -> Button
var _numbers := {}    # axle -> Label
var _info := {}
var _bars: TravelBars
var _quiet := false


## One bar per wheel: how far it has moved from rest, up or down
class TravelBars extends Control:
	var travel := PackedFloat32Array()

	func _init() -> void:
		custom_minimum_size = Vector2(0, 92)

	func _draw() -> void:
		var font := get_theme_default_font()
		var n := travel.size() / 4
		if n == 0:
			return
		var cell := size.x / n
		var mid := size.y * 0.5 - 7.0
		var reach := mid - 4.0
		for i in n:
			var x := cell * (i + 0.5)
			var z := clampf(travel[i * 4 + 2], -0.15, 0.15)
			draw_rect(Rect2(x - 9, mid - reach, 18, reach * 2), Color(1, 1, 1, 0.07))
			var y := -z / 0.15 * reach
			draw_rect(Rect2(x - 9, mid + minf(y, 0.0), 18, maxf(absf(y), 1.5)), Color(0.95, 0.30, 0.22) if absf(z) > 0.11 else ACCENT)
			draw_line(Vector2(x - 13, mid), Vector2(x + 13, mid), Color(1, 1, 1, 0.45), 1.0)
			var side := travel[i * 4 + 1]
			var where := Loc.t("F", "П") if travel[i * 4] < 0.5 else Loc.t("R", "З")
			if absf(side) > 0.15:
				where += Loc.t("L", "Л") if side < 0.0 else Loc.t("R", "П")
			var text := "%s %+d" % [where, roundi(travel[i * 4 + 2] * 1000.0)]
			draw_string(font, Vector2(x - cell * 0.5, size.y - 3), text, HORIZONTAL_ALIGNMENT_CENTER, cell, 11 if n <= 6 else 8, LIGHT)


static func stock_of(key: String) -> float:
	return KEYS[key][3] / KEYS[key][4]


## Full set of values inside the limits. Builds saved before this tab had one stiffness and one height for the car.
static func clean(raw: Variant, old_spring := 1.0, old_height := 0.0) -> Dictionary:
	var out := {}
	for axle: String in AXLES:
		for key: String in KEYS:
			var spec: Array = KEYS[key]
			var fallback := stock_of(key)
			if key == "spring" and is_finite(old_spring): fallback = old_spring
			if key == "height" and is_finite(old_height): fallback = old_height
			var v: Variant = raw.get(axle + "_" + key, fallback) if raw is Dictionary else fallback
			if not (v is int or v is float) or not is_finite(float(v)):
				v = stock_of(key)
			out[axle + "_" + key] = clampf(float(v), spec[0] / spec[4], spec[1] / spec[4])
	return out


static func preset(id: String) -> Dictionary:
	var out := {}
	for key: String in KEYS:
		for a in 2:
			out[AXLES[a] + "_" + key] = float(PRESETS[id][key][a]) / KEYS[key][4]
	return out


static func same(a: Dictionary, b: Dictionary) -> bool:
	for key: String in a:
		if absf(float(a[key]) - float(b.get(key, INF))) > 0.0021:
			return false
	return true


static func preset_name(id: String) -> String:
	return {
		"stock": Loc.t("Stock", "Сток"), "comfort": Loc.t("Comfort", "Комфорт"), "sport": Loc.t("Sport", "Спорт"),
		"track": Loc.t("Track", "Трек"), "drift": Loc.t("Drift", "Дрифт"), "offroad": Loc.t("Off-road", "Бездорожье"),
	}[id]


## Short text for a garage card
static func summary(v: Dictionary) -> String:
	for id: String in PRESETS:
		if same(v, preset(id)):
			return preset_name(id)
	var f := roundi(v.front_spring * 100.0)
	var r := roundi(v.rear_spring * 100.0)
	return "%d%%" % f if f == r else "%d%% / %d%%" % [f, r]


static func height_text(v: Dictionary) -> String:
	var f := roundi(v.front_height * 1000.0)
	var r := roundi(v.rear_height * 1000.0)
	return Loc.t("%s mm", "%s мм") % ("%+d" % f if f == r else "%+d / %+d" % [f, r])


func _init() -> void:
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_theme_constant_override("separation", 9)


## Shows the vehicle that is being edited now
func show_vehicle(raw: Variant) -> void:
	values = clean(raw)
	linked = true
	for key: String in KEYS:
		if absf(values["front_" + key] - values["rear_" + key]) > 0.0021:
			linked = false
	_rebuild()


func _label(parent: Control, text: String, font := 12, color := LIGHT) -> Label:
	var l := Label.new()
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	l.add_theme_font_size_override("font_size", font)
	l.add_theme_color_override("font_color", color)
	parent.add_child(l)
	return l


func _button(parent: Control, text: String, action: Callable, height := 38.0) -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size = Vector2(0, height)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.pressed.connect(action)
	parent.add_child(b)
	_paint_button(b, false)
	return b


func _paint_button(b: Button, on: bool) -> void:
	b.add_theme_font_size_override("font_size", 12)
	RixofUI.style_button(b, RixofUI.COL_ACCENT if on else RixofUI.COL_ASPHALT,
		RixofUI.COL_ACCENT_HOVER if on else RixofUI.COL_ASPHALT_HOVER, 3, 6, 6, on)


func _rebuild() -> void:
	for c in get_children():
		remove_child(c)
		c.queue_free()
	_rows.clear()
	_presets.clear()
	_numbers.clear()
	_bars = null
	_info = read_info.call() if read_info.is_valid() else {}
	var there := AXLES.filter(func(a: String) -> bool: return int((_info.get(a, {}) as Dictionary).get("corners", 0)) > 0)
	if there.is_empty():
		_label(self, Loc.t("This vehicle has no springs: its wheels or tracks are fixed to the frame, as on many tractors and construction machines. There is nothing to adjust here.",
			"У этой машины нет пружин: колёса или гусеницы закреплены прямо на раме, как у многих тракторов и строительной техники. Настраивать тут нечего."), 13)
		return

	var grid := GridContainer.new()
	grid.columns = 3
	grid.add_theme_constant_override("h_separation", 5)
	grid.add_theme_constant_override("v_separation", 5)
	add_child(grid)
	for id: String in PRESETS:
		_presets[id] = _button(grid, preset_name(id), apply_preset.bind(id))

	_bars = TravelBars.new()
	add_child(_bars)
	var under := HBoxContainer.new()
	under.add_theme_constant_override("separation", 5)
	add_child(under)
	_button(under, Loc.t("Bounce the car", "Качнуть машину"), func(): bounce_requested.emit())
	if there.size() == 2:
		var link := _button(under, Loc.t("Front = rear", "Перед = зад"), func():
			linked = not linked
			if linked:
				for key: String in KEYS:
					values["rear_" + key] = values["front_" + key]
				_send()
			_rebuild())
		_paint_button(link, linked)

	for axle: String in (["front"] if linked and there.size() == 2 else there):
		var title: String = Loc.t("FRONT AND REAR", "ПЕРЕД И ЗАД") if linked and there.size() == 2 \
			else (Loc.t("FRONT", "ПЕРЕД") if axle == "front" else Loc.t("REAR", "ЗАД"))
		if there.size() == 1:
			title = Loc.t("SUSPENSION", "ПОДВЕСКА")
		add_child(HSeparator.new())
		_label(self, title, 15, Color(0.97, 0.98, 1.0))
		_numbers[axle] = _label(self, "", 11, DIM)
		_row(axle, "spring", Loc.t("Spring stiffness", "Жёсткость пружин"))
		_row(axle, "height", Loc.t("Ride height", "Высота (клиренс)"))
		_row(axle, "bump", Loc.t("Dampers: over bumps", "Амортизаторы: сжатие"))
		_row(axle, "rebound", Loc.t("Dampers: coming back", "Амортизаторы: отбой"))
		if int(_info[axle].get("pairs", 0)) > 0:
			_row(axle, "antiroll", Loc.t("Anti-roll bar", "Стабилизатор (меньше крен)"))
	_label(self, Loc.t("Stiffer springs do not raise the car: height is a setting of its own. More compression damping, less dive over bumps; more rebound damping, less swinging afterwards. A stiffer bar at the front makes the car understeer, at the rear oversteer.",
		"Жёсткие пружины машину не поднимают: высота настраивается отдельно. Больше сжатие — меньше проваливается на кочках, больше отбой — меньше раскачивается после них. Стабилизатор жёстче спереди — машину тянет наружу поворота, жёстче сзади — легче сорвать зад."), 11, DIM)
	_button(self, Loc.t("BACK TO STOCK", "ВЕРНУТЬ СТОК"), apply_preset.bind("stock"), 40)
	_refresh()


func _row(axle: String, key: String, title: String) -> void:
	var spec: Array = KEYS[key]
	var id := axle + "_" + key
	var top := HBoxContainer.new()
	add_child(top)
	_label(top, title)
	var val := Label.new()
	val.add_theme_font_size_override("font_size", 12)
	val.add_theme_color_override("font_color", ACCENT)
	top.add_child(val)
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 6)
	add_child(line)
	var sl := HSlider.new()
	var step := func(dir: float): sl.value += dir * float(spec[2])
	var less := _button(line, "−", step.bind(-1.0), 32)
	sl.min_value = spec[0]
	sl.max_value = spec[1]
	sl.step = spec[2]
	sl.value = values[id] * spec[4]
	sl.custom_minimum_size = Vector2(0, 30)
	sl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	RixofUI.style_slider(sl)
	line.add_child(sl)
	var more := _button(line, "+", step.bind(1.0), 32)
	for b: Button in [less, more]:
		b.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		b.custom_minimum_size.x = 34
	_rows[id] = {"slider": sl, "val": val}
	sl.value_changed.connect(func(v: float):
		if _quiet:
			return
		values[id] = v / spec[4]
		if linked:
			values["rear_" + key] = values[id]
		_send())


func apply_preset(id: String) -> void:
	values = preset(id)
	var was := linked
	linked = PRESETS[id].values().all(func(pair: Array) -> bool: return is_equal_approx(float(pair[0]), float(pair[1])))
	_send()
	if was != linked:
		_rebuild()


func _send() -> void:
	changed.emit(values.duplicate())
	if read_info.is_valid():
		_info = read_info.call()
	_refresh()


func _refresh() -> void:
	_quiet = true
	for id: String in _rows:
		var key: String = id.get_slice("_", 1)
		var v: float = values[id] * KEYS[key][4]
		_rows[id].slider.value = v
		var text := "%d%%" % roundi(v)
		if key == "height":
			text = Loc.t("%+.1f cm", "%+.1f см") % v if absf(v) > 0.01 else Loc.t("stock", "сток")
		elif key == "antiroll":
			text = "+%d%%" % roundi(v) if v > 0.5 else Loc.t("stock", "сток")
		_rows[id].val.text = text
	_quiet = false
	for id: String in _presets:
		_paint_button(_presets[id], same(values, preset(id)))
	for axle: String in _numbers:
		var x: Dictionary = _info.get(axle, {})
		var hz := float(x.get("frequency_hz", 0.0))
		var feel: String = Loc.t("very soft", "очень мягко") if hz < 1.3 else Loc.t("soft", "мягко") if hz < 2.0 \
			else Loc.t("firm", "упруго") if hz < 3.0 else Loc.t("stiff", "жёстко") if hz < 4.2 else Loc.t("very stiff", "очень жёстко")
		_numbers[axle].text = Loc.t("%s: %.1f Hz, sinks %d mm under its own weight, damping %d%% / %d%%", "%s: %.1f Гц, под своим весом садится на %d мм, гашение %d%% / %d%%") % [
			feel, hz, roundi(float(x.get("sag_m", 0.0)) * 1000.0), roundi(float(x.get("bump_ratio", 0.0)) * 100.0), roundi(float(x.get("rebound_ratio", 0.0)) * 100.0)]


func _process(_dt: float) -> void:
	if _bars != null and read_travel.is_valid() and is_visible_in_tree():
		_bars.travel = read_travel.call()
		_bars.queue_redraw()
