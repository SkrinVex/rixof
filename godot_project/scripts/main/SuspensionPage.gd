extends VBoxContainer
class_name SuspensionPage
## Suspension tab of the configurator. Works for every vehicle: the engine finds the springs itself.
## Everything applies at once; the bars show the live travel of each wheel.

signal changed(values: Dictionary)
signal bounce_requested()
signal air_panel_requested()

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

var values := clean({})
var linked := true
var _rows := {}       # "front_spring" -> {slider, val}
var _presets := {}    # id -> Button
var _numbers := {}    # axle -> Label
var _info := {}
var _bars: TravelBars
var _quiet := false


## One rounded matte bar per wheel: how far it has moved from rest, up or down
class TravelBars extends Control:
	var travel := PackedFloat32Array()

	func _init() -> void:
		custom_minimum_size = Vector2(0, 104)

	func _draw() -> void:
		draw_style_box(RixofUI.cached_box(RixofUI.asphalt(0.96), 12, 0, 0, 0, 0), Rect2(Vector2.ZERO, size))
		var font := RixofUI.mono_bold_font()
		var n := travel.size() / 4
		if n == 0:
			draw_string(RixofUI.ui_font(), Vector2(12, size.y * 0.5 + 4), Loc.t("Live wheel travel (mm)", "Ход подвески колёс (мм)"), HORIZONTAL_ALIGNMENT_CENTER, size.x - 24, 11, RixofUI.COL_TEXT_MUTED)
			return
		var pad_x := 10.0
		var usable_w := maxf(40.0, size.x - pad_x * 2.0)
		var cell := usable_w / float(n)
		var mid := size.y * 0.5 - 6.0
		var reach := mid - 12.0
		var bar_w := minf(18.0, maxf(10.0, cell * 0.34))
		# Center datum hairline
		draw_line(Vector2(pad_x, mid), Vector2(size.x - pad_x, mid), RixofUI.COL_DIVIDER, 1.0)
		for i in n:
			var x := pad_x + cell * (i + 0.5)
			var z := clampf(travel[i * 4 + 2], -0.15, 0.15)
			draw_style_box(RixofUI.cached_box(Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.06), 5, 0, 0, 0, 0), Rect2(x - bar_w * 0.5, mid - reach, bar_w, reach * 2.0))
			var y := -z / 0.15 * reach
			var bar_col := RixofUI.COL_RED if absf(z) > 0.11 else RixofUI.COL_ACCENT
			draw_style_box(RixofUI.cached_box(bar_col, 4, 0, 0, 0, 0), Rect2(x - bar_w * 0.5, mid + minf(y, 0.0), bar_w, maxf(absf(y), 3.0)))
			draw_line(Vector2(x - bar_w * 0.72, mid), Vector2(x + bar_w * 0.72, mid), Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.45), 1.2)
			var side := travel[i * 4 + 1]
			var where := Loc.t("F", "П") if travel[i * 4] < 0.5 else Loc.t("R", "З")
			if absf(side) > 0.15:
				where += Loc.t("L", "Л") if side < 0.0 else Loc.t("R", "П")
			var text := "%s %+d" % [where, roundi(travel[i * 4 + 2] * 1000.0)]
			draw_string(font, Vector2(x - cell * 0.5, size.y - 8), text, HORIZONTAL_ALIGNMENT_CENTER, cell, 10 if n <= 6 else 8, RixofUI.COL_TEXT)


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
	out["air"] = bool(raw.get("air", false)) if raw is Dictionary else false
	return out


static func preset(id: String) -> Dictionary:
	var out := {}
	for key: String in KEYS:
		for a in 2:
			out[AXLES[a] + "_" + key] = float(PRESETS[id][key][a]) / KEYS[key][4]
	out["air"] = false
	return out


static func same(a: Dictionary, b: Dictionary) -> bool:
	for key: String in a:
		if key == "air":
			continue
		if absf(float(a[key]) - float(b.get(key, INF))) > 0.0021:
			return false
	return true


static func preset_name(id: String) -> String:
	return {
		"stock": Loc.t("Stock", "Сток"), "comfort": Loc.t("Comfort", "Комфорт"), "sport": Loc.t("Sport", "Спорт"),
		"track": Loc.t("Track", "Трек"), "drift": Loc.t("Drift", "Дрифт"), "offroad": Loc.t("Off-road", "Оффроуд"),
	}[id]


## Short text for a garage card
static func summary(v: Dictionary) -> String:
	var base := ""
	for id: String in PRESETS:
		if same(v, preset(id)):
			base = preset_name(id)
			break
	if base.is_empty():
		var f := roundi(v.front_spring * 100.0)
		var r := roundi(v.rear_spring * 100.0)
		base = "%d%%" % f if f == r else "%d%% / %d%%" % [f, r]
	return (base + " + " + Loc.t("Air", "Пневма")) if bool(v.get("air", false)) else base


static func height_text(v: Dictionary) -> String:
	var f := roundi(v.front_height * 1000.0)
	var r := roundi(v.rear_height * 1000.0)
	return Loc.t("%s mm", "%s мм") % ("%+d" % f if f == r else "%+d / %+d" % [f, r])


func _init() -> void:
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	add_theme_constant_override("separation", 10)


## Shows the vehicle that is being edited now
func show_vehicle(raw: Variant) -> void:
	values = clean(raw)
	linked = true
	for key: String in KEYS:
		if absf(values["front_" + key] - values["rear_" + key]) > 0.0021:
			linked = false
	_rebuild()


func refresh_theme() -> void:
	if not _info.is_empty() or get_child_count() > 0:
		_rebuild()


func _label(parent: Control, text: String, font := 12, color := Color(-1, -1, -1, -1)) -> Label:
	var l := Label.new()
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	l.add_theme_font_size_override("font_size", font)
	l.add_theme_color_override("font_color", RixofUI.COL_TEXT if color.r < 0.0 else color)
	parent.add_child(l)
	return l


func _button(parent: Control, text: String, action: Callable, height := 36.0) -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.clip_text = true
	b.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	b.custom_minimum_size = Vector2(0, height)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.pressed.connect(action)
	parent.add_child(b)
	_paint_button(b, false)
	return b


func _paint_button(b: Button, on: bool) -> void:
	b.add_theme_font_size_override("font_size", 12)
	if on:
		b.add_theme_font_override("font", RixofUI.ui_bold_font())
		RixofUI.style_button(b, RixofUI.COL_ACCENT, RixofUI.COL_ACCENT_HOVER, 10, 8, 6, true)
	else:
		b.add_theme_font_override("font", RixofUI.ui_font())
		RixofUI.style_button(b, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 8, 6, false)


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
		var empty_card := PanelContainer.new()
		empty_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.98), 14, 14, 14, 12, 12))
		add_child(empty_card)
		_label(empty_card, Loc.t("This vehicle has no springs: its wheels or tracks are fixed to the frame, as on many tractors and construction machines. There is nothing to adjust here.",
			"У этой машины нет пружин: колёса или гусеницы закреплены прямо на раме, как у многих тракторов и строительной техники. Настраивать тут нечего."), 12, RixofUI.COL_TEXT_MUTED)
		return

	# Universal Pneumatic Air Suspension ("Air Ride") install card — works on ANY sprung vehicle!
	var air_on := bool(values.get("air", false))
	add_child(RixofUI.make_section_header(Loc.t("AIR SUSPENSION (AIR RIDE)", "ПНЕВМОПОДВЕСКА (AIR RIDE)"), 2))
	var air_card := PanelContainer.new()
	air_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.98), 14, 12, 12, 10, 10))
	add_child(air_card)
	var avb := VBoxContainer.new()
	avb.add_theme_constant_override("separation", 8)
	air_card.add_child(avb)
	_label(avb, Loc.t(
		"Pressurized air bags, tank & compressor with live 4-corner ride height control while driving.",
		"Пневмобаллоны, ресивер и компрессор с живым 4-контурным управлением клиренсом прямо на ходу."
	), 11, RixofUI.COL_TEXT_MUTED)
	var ahb := HBoxContainer.new()
	ahb.add_theme_constant_override("separation", 6)
	avb.add_child(ahb)
	var air_toggle := _button(ahb,
		Loc.t("INSTALLED · ON", "УСТАНОВЛЕНА · ВКЛ") if air_on else Loc.t("INSTALL AIR RIDE", "УСТАНОВИТЬ ПНЕВМУ"),
		func():
			values["air"] = not bool(values.get("air", false))
			_send()
			_rebuild(),
		38.0)
	_paint_button(air_toggle, air_on)
	if air_on:
		var open_ctrl := _button(ahb, Loc.t("OPEN CONTROLLER", "ПУЛЬТ ПНЕВМЫ"), func(): air_panel_requested.emit(), 38.0)
		open_ctrl.add_theme_font_override("font", RixofUI.ui_bold_font())

	add_child(RixofUI.make_section_header(Loc.t("PRESETS", "ПРЕСЕТЫ ПОДВЕСКИ"), 6))
	var grid := GridContainer.new()
	grid.columns = 3
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 6)
	add_child(grid)
	for id: String in PRESETS:
		_presets[id] = _button(grid, preset_name(id), apply_preset.bind(id), 36.0)

	_bars = TravelBars.new()
	add_child(_bars)

	var under := HBoxContainer.new()
	under.add_theme_constant_override("separation", 6)
	add_child(under)
	_button(under, Loc.t("Bounce car", "Качнуть авто"), func(): bounce_requested.emit(), 36.0)
	if there.size() == 2:
		var link := _button(under, Loc.t("Front = rear", "Перед = зад"), func():
			linked = not linked
			if linked:
				for key: String in KEYS:
					values["rear_" + key] = values["front_" + key]
				_send()
			_rebuild(), 36.0)
		_paint_button(link, linked)

	for axle: String in (["front"] if linked and there.size() == 2 else there):
		var title: String = Loc.t("FRONT AND REAR", "ПЕРЕД И ЗАД") if linked and there.size() == 2 \
			else (Loc.t("FRONT AXLE", "ПЕРЕДНЯЯ ОСЬ") if axle == "front" else Loc.t("REAR AXLE", "ЗАДНЯЯ ОСЬ"))
		if there.size() == 1:
			title = Loc.t("SUSPENSION", "ПОДВЕСКА")
		add_child(RixofUI.make_section_header(title, 6))
		var card := PanelContainer.new()
		card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.98), 14, 12, 12, 12, 12))
		add_child(card)
		var cvb := VBoxContainer.new()
		cvb.add_theme_constant_override("separation", 8)
		card.add_child(cvb)

		var pill := PanelContainer.new()
		pill.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.96), 9, 10, 10, 6, 6))
		cvb.add_child(pill)
		var num_lbl := _label(pill, "", 11, RixofUI.COL_TEXT_MUTED)
		num_lbl.add_theme_font_override("font", RixofUI.mono_font())
		_numbers[axle] = num_lbl

		_row(cvb, axle, "spring", Loc.t("Spring stiffness", "Жёсткость пружин"))
		_row(cvb, axle, "height", Loc.t("Ride height", "Клиренс (высота)"))
		_row(cvb, axle, "bump", Loc.t("Compression damping", "Сжатие амортизаторов"))
		_row(cvb, axle, "rebound", Loc.t("Rebound damping", "Отбой амортизаторов"))
		if int(_info[axle].get("pairs", 0)) > 0:
			_row(cvb, axle, "antiroll", Loc.t("Anti-roll bar", "Стабилизатор крена"))

	var tip_card := PanelContainer.new()
	tip_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.92), 12, 12, 12, 10, 10))
	add_child(tip_card)
	_label(tip_card, Loc.t("Stiffer springs do not raise the car: height is separate. Higher compression reduces dive; higher rebound reduces bounce.",
		"Жёсткость не поднимает кузов — клиренс настраивается отдельно. Сжатие гасит удары на кочках, отбой убирает раскачку."), 11, RixofUI.COL_TEXT_MUTED)

	var reset_btn := _button(self, Loc.t("BACK TO STOCK", "ВЕРНУТЬ СТОК"), apply_preset.bind("stock"), 40.0)
	reset_btn.add_theme_font_override("font", RixofUI.ui_bold_font())
	_refresh()


func _row(parent: Control, axle: String, key: String, title: String) -> void:
	var spec: Array = KEYS[key]
	var id := axle + "_" + key
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 3)
	parent.add_child(box)
	var top := HBoxContainer.new()
	box.add_child(top)
	_label(top, title, 12, RixofUI.COL_TEXT)
	var val := Label.new()
	val.add_theme_font_override("font", RixofUI.mono_bold_font())
	val.add_theme_font_size_override("font_size", 12)
	val.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
	top.add_child(val)
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 6)
	box.add_child(line)
	var sl := HSlider.new()
	var step := func(dir: float): sl.value += dir * float(spec[2])
	var less := _button(line, "−", step.bind(-1.0), 30.0)
	sl.min_value = spec[0]
	sl.max_value = spec[1]
	sl.step = spec[2]
	sl.value = values[id] * spec[4]
	sl.custom_minimum_size = Vector2(0, 28)
	sl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	RixofUI.style_slider(sl)
	line.add_child(sl)
	var more := _button(line, "+", step.bind(1.0), 30.0)
	for b: Button in [less, more]:
		b.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		b.custom_minimum_size = Vector2(32, 30)
		b.add_theme_font_override("font", RixofUI.ui_bold_font())
		b.add_theme_font_size_override("font_size", 15)
		RixofUI.style_button(b, RixofUI.COL_ASPHALT_HOVER, RixofUI.COL_ASPHALT_HOVER.lightened(0.10), 8, 4, 2, false)
	_rows[id] = {"slider": sl, "val": val}
	sl.value_changed.connect(func(v: float):
		if _quiet:
			return
		values[id] = v / spec[4]
		if linked:
			values["rear_" + key] = values[id]
		_send())


func apply_preset(id: String) -> void:
	var keep_air := bool(values.get("air", false))
	values = preset(id)
	values["air"] = false if id == "stock" else keep_air
	var was := linked
	linked = PRESETS[id].values().all(func(pair: Array) -> bool: return is_equal_approx(float(pair[0]), float(pair[1])))
	_send()
	if was != linked or (id == "stock" and keep_air):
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
		var feel: String = Loc.t("Very soft", "Очень мягко") if hz < 1.3 else Loc.t("Soft", "Мягко") if hz < 2.0 \
			else Loc.t("Firm", "Упруго") if hz < 3.0 else Loc.t("Stiff", "Жёстко") if hz < 4.2 else Loc.t("Track stiff", "Очень жёстко")
		_numbers[axle].text = Loc.t("%s · %.1f Hz · sag %d mm · damp %d/%d%%", "%s · %.1f Гц · просадка %d мм · демпф. %d/%d%%") % [
			feel, hz, roundi(float(x.get("sag_m", 0.0)) * 1000.0), roundi(float(x.get("bump_ratio", 0.0)) * 100.0), roundi(float(x.get("rebound_ratio", 0.0)) * 100.0)]


func _process(_dt: float) -> void:
	if _bars != null and read_travel.is_valid() and is_visible_in_tree():
		_bars.travel = read_travel.call()
		_bars.queue_redraw()
