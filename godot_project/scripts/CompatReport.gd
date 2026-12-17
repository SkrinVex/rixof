extends Control
## Vehicle compatibility report (native sim_node.analyze_vehicle_text / get_vehicle_compatibility):
##  * static model helpers (compact storage form, summary card model, plain-text summary, RU plurals),
##  * reusable summary card builder (garage specs panel + post-import popup),
##  * this script itself is the full-screen popup with the summary card and the scrollable detailed report
##    (per-category details + per-keyword table). Touch scroll via Main's universal scroller
##    (get_active_scroll), gamepad via MenuNavigation (Main._menu_scope returns this overlay), mouse native.

signal closed

const REPORT_VERSION := 1

# Category id -> [EN name, RU name (nominative), RU genitive for "Частичная поддержка ..."]
const CATEGORY_NAMES := {
	"geometry": ["Geometry", "Геометрия", "геометрии"],
	"physics": ["Physics (nodes & beams)", "Физика (узлы и балки)", "физики"],
	"engine": ["Engine", "Двигатель", "двигателя"],
	"suspension": ["Suspension", "Подвеска", "подвески"],
	"materials": ["Materials", "Материалы", "материалов"],
	"interior": ["Interior", "Салон", "салона"],
	"animations": ["Animations", "Анимации", "анимаций"],
	"mechanisms": ["Mechanisms", "Механизмы", "механизмов"],
	"lights": ["Lights", "Свет", "света"],
	"sounds": ["Sounds", "Звуки", "звуков"],
	"aero": ["Aerodynamics", "Аэродинамика", "аэродинамики"],
	"marine": ["Buoyancy", "Плавучесть", "плавучести"],
	"scripts": ["Scripts", "Скрипты", "скриптов"],
}
const CATEGORY_ORDER := ["geometry", "physics", "engine", "suspension", "materials", "interior", "animations",
	"mechanisms", "lights", "sounds", "aero", "marine", "scripts"]

const COL_OK := Color(0.36, 0.80, 0.42, 1.0)
const COL_WARN := Color(1.0, 0.70, 0.18, 1.0)
const COL_BAD := Color(0.94, 0.33, 0.30, 1.0)
const COL_INFO := Color(0.55, 0.62, 0.72, 1.0)


# ----------------------------------------------------------------------------
# Model helpers (static, testable without UI)
# ----------------------------------------------------------------------------
static func category_name(id: String, ru_lang: bool) -> String:
	var n: Array = CATEGORY_NAMES.get(id, [id.capitalize(), id.capitalize(), id])
	return str(n[1] if ru_lang else n[0])


static func category_genitive(id: String, ru_lang: bool) -> String:
	var n: Array = CATEGORY_NAMES.get(id, [id.capitalize(), id.capitalize(), id])
	return str(n[2]) if ru_lang else str(n[0]).to_lower()


## "Пропущена одна секция" / "Пропущены две секции" / "Пропущено пять секций" / "2 sections skipped"
static func skipped_sections_text(n: int, ru_lang: bool) -> String:
	if not ru_lang:
		return "%d section%s skipped" % [n, "" if n == 1 else "s"]
	var verb := Loc.ru_plural(n, "Пропущена", "Пропущены", "Пропущено")
	return "%s %s" % [verb, Loc.ru_count(n, "секция", "секции", "секций", true)]


static func partial_sections_text(n: int, ru_lang: bool) -> String:
	if not ru_lang:
		return "%d section%s partially supported" % [n, "" if n == 1 else "s"]
	var verb := Loc.ru_plural(n, "Частично поддержана", "Частично поддержаны", "Частично поддержано")
	return "%s %s" % [verb, Loc.ru_count(n, "секция", "секции", "секций", true)]


## Strips a native report down to what we persist in vehicle.json (small, JSON-safe).
static func compact_report(report: Dictionary) -> Dictionary:
	if report.is_empty():
		return {}
	var cats: Array = []
	for c in report.get("categories", []):
		if c is Dictionary:
			cats.append({"id": str(c.get("id", "")), "status": str(c.get("status", "none")), "details": str(c.get("details", ""))})
	var secs: Array = []
	for s in report.get("sections", []):
		if s is Dictionary:
			secs.append({"keyword": str(s.get("keyword", "")), "count": int(s.get("count", 0)), "status": str(s.get("status", "supported")), "note": str(s.get("note", ""))})
	var stats: Dictionary = {}
	var raw_stats: Variant = report.get("stats", {})
	if raw_stats is Dictionary:
		for k in (raw_stats as Dictionary).keys():
			var v: Variant = raw_stats[k]
			if typeof(v) in [TYPE_INT, TYPE_FLOAT, TYPE_BOOL, TYPE_STRING]:
				stats[str(k)] = v
	var cfgs: Array = []
	for n in report.get("configs", PackedStringArray()):
		cfgs.append(str(n))
	return {
		"v": REPORT_VERSION,
		"name": str(report.get("name", "")),
		"configs": cfgs,
		"active_config": str(report.get("active_config", "")),
		"categories": cats,
		"sections": secs,
		"skipped_count": int(report.get("skipped_count", 0)),
		"partial_count": int(report.get("partial_count", 0)),
		"stats": stats,
	}


static func _sorted_categories(report: Dictionary) -> Array:
	var by_id: Dictionary = {}
	var extra: Array = []
	for c in report.get("categories", []):
		if not (c is Dictionary):
			continue
		var id := str(c.get("id", ""))
		if CATEGORY_ORDER.has(id):
			by_id[id] = c
		else:
			extra.append(c)
	var out: Array = []
	for id in CATEGORY_ORDER:
		if by_id.has(id):
			out.append(by_id[id])
	out.append_array(extra)
	return out


## Summary card model:
## {"title", "ok": [String], "warnings": [{"level": "partial"|"missing"|"skipped"|"partial_sections", "text"}], "all_ok": bool}
## Categories with status "none" are hidden.
static func card_model(report: Dictionary, ru_lang: bool, title_override: String = "") -> Dictionary:
	var ok: Array = []
	var warns: Array = []
	for c in _sorted_categories(report):
		var id := str(c.get("id", ""))
		match str(c.get("status", "none")):
			"ok":
				ok.append(category_name(id, ru_lang))
			"partial":
				warns.append({"level": "partial", "id": id, "text": ("Частичная поддержка %s" % category_genitive(id, true)) if ru_lang else ("Partial support: %s" % category_genitive(id, false))})
			"missing":
				warns.append({"level": "missing", "id": id, "text": ("Нет поддержки %s" % category_genitive(id, true)) if ru_lang else ("Not supported: %s" % category_genitive(id, false))})
	var skipped := int(report.get("skipped_count", 0))
	if skipped > 0:
		warns.append({"level": "skipped", "text": skipped_sections_text(skipped, ru_lang)})
	var title := title_override if not title_override.is_empty() else str(report.get("name", ""))
	return {"title": title, "ok": ok, "warnings": warns, "all_ok": warns.is_empty()}


## Plain-text card (✓ / ⚠ / ✗), used for logs, toasts and tests.
static func card_text(report: Dictionary, ru_lang: bool, title_override: String = "") -> String:
	var m := card_model(report, ru_lang, title_override)
	var lines := PackedStringArray()
	if not str(m["title"]).is_empty():
		lines.append(str(m["title"]))
	var oks := PackedStringArray()
	for o in m["ok"]:
		oks.append("✓ " + str(o))
	if not oks.is_empty():
		lines.append("  ".join(oks))
	for w in m["warnings"]:
		lines.append(("✗ " if str(w["level"]) == "missing" else "⚠ ") + str(w["text"]))
	return "\n".join(lines)


static func section_status_text(status: String, ru_lang: bool) -> String:
	match status:
		"supported": return "поддерживается" if ru_lang else "supported"
		"partial": return "частично" if ru_lang else "partial"
		"skipped": return "пропущено" if ru_lang else "skipped"
		"informational": return "справочно" if ru_lang else "info"
	return status


static func status_color(status: String) -> Color:
	match status:
		"ok", "supported": return COL_OK
		"partial": return COL_WARN
		"missing", "skipped": return COL_BAD
	return COL_INFO


# ----------------------------------------------------------------------------
# Font-independent status glyph (✓ / ⚠ / ✗ are missing from the bundled fonts)
# ----------------------------------------------------------------------------
class StatusIcon extends Control:
	var kind := "ok"

	func _init(k: String = "ok", sz: float = 16.0) -> void:
		kind = k
		custom_minimum_size = Vector2(sz, sz)
		size_flags_vertical = Control.SIZE_SHRINK_CENTER
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var s := minf(size.x, size.y)
		var o := Vector2((size.x - s) * 0.5, (size.y - s) * 0.5)
		match kind:
			"ok", "supported":
				draw_polyline(PackedVector2Array([o + Vector2(s * 0.14, s * 0.54), o + Vector2(s * 0.40, s * 0.80), o + Vector2(s * 0.88, s * 0.22)]), COL_OK, maxf(2.0, s * 0.16), true)
			"partial", "skipped", "partial_sections":
				var tri := PackedVector2Array([o + Vector2(s * 0.5, s * 0.06), o + Vector2(s * 0.96, s * 0.92), o + Vector2(s * 0.04, s * 0.92)])
				draw_colored_polygon(tri, COL_WARN)
				draw_line(o + Vector2(s * 0.5, s * 0.34), o + Vector2(s * 0.5, s * 0.64), RixofUI.COL_TEXT_DARK, maxf(1.5, s * 0.11))
				draw_circle(o + Vector2(s * 0.5, s * 0.78), maxf(1.0, s * 0.065), RixofUI.COL_TEXT_DARK)
			"missing":
				var w := maxf(2.0, s * 0.16)
				draw_line(o + Vector2(s * 0.18, s * 0.18), o + Vector2(s * 0.82, s * 0.82), COL_BAD, w, true)
				draw_line(o + Vector2(s * 0.82, s * 0.18), o + Vector2(s * 0.18, s * 0.82), COL_BAD, w, true)
			_:
				draw_circle(o + Vector2(s * 0.5, s * 0.5), s * 0.22, COL_INFO)


static func _label(text: String, font_sz: int, col: Color, wrap: bool = false) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", font_sz)
	l.add_theme_color_override("font_color", col)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if wrap:
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.custom_minimum_size = Vector2(40, 0)
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return l


static func _icon_row(kind: String, text: String, font_sz: int, col: Color) -> HBoxContainer:
	var hb := HBoxContainer.new()
	hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hb.add_theme_constant_override("separation", 6)
	hb.add_child(StatusIcon.new(kind, float(font_sz) + 3.0))
	hb.add_child(_label(text, font_sz, col, true))
	return hb


## Summary card: title, ✓ chips (wrapping), ⚠ lines, [Show detailed report] button.
## on_details may be invalid (no button). compact = smaller fonts for the garage specs panel.
static func build_card(report: Dictionary, on_details: Callable, compact: bool = false, title_override: String = "") -> VBoxContainer:
	var ru := Loc.is_ru()
	var m := card_model(report, ru, title_override)
	var fs := 11 if compact else 14
	var vb := VBoxContainer.new()
	vb.name = "CompatCard"
	vb.mouse_filter = Control.MOUSE_FILTER_PASS
	vb.add_theme_constant_override("separation", 3 if compact else 8)
	if not str(m["title"]).is_empty():
		var t := _label(str(m["title"]), 13 if compact else 20, RixofUI.COL_TEXT, true)
		t.name = "CompatTitle"
		vb.add_child(t)
	if not (m["ok"] as Array).is_empty():
		var flow := HFlowContainer.new()
		flow.name = "CompatOkFlow"
		flow.mouse_filter = Control.MOUSE_FILTER_IGNORE
		flow.add_theme_constant_override("h_separation", 10 if compact else 14)
		flow.add_theme_constant_override("v_separation", 2 if compact else 6)
		for o in m["ok"]:
			var chip := HBoxContainer.new()
			chip.mouse_filter = Control.MOUSE_FILTER_IGNORE
			chip.add_theme_constant_override("separation", 4)
			chip.add_child(StatusIcon.new("ok", float(fs) + 2.0))
			chip.add_child(_label(str(o), fs, Color(0.86, 0.92, 0.88)))
			flow.add_child(chip)
		vb.add_child(flow)
	for w in m["warnings"]:
		var lvl := str(w["level"])
		vb.add_child(_icon_row(lvl, str(w["text"]), fs, COL_BAD.lerp(RixofUI.COL_TEXT, 0.35) if lvl == "missing" else COL_WARN.lerp(RixofUI.COL_TEXT, 0.25)))
	if on_details.is_valid():
		var b := Button.new()
		b.name = "BtnCompatDetails"
		b.text = Loc.t("Show detailed report", "Показать подробный отчёт")
		b.custom_minimum_size = Vector2(0, 32 if compact else 44)
		b.add_theme_font_size_override("font_size", 12 if compact else 14)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL if not compact else Control.SIZE_SHRINK_BEGIN
		RixofUI.style_button(b, RixofUI.COL_ASPHALT_HOVER, RixofUI.COL_ASPHALT_PRESSED, 2, 12, 4)
		b.focus_mode = Control.FOCUS_ALL
		b.pressed.connect(func(): on_details.call())
		vb.add_child(b)
	return vb


## Detailed report body: categories (with details text) + per-keyword table + stats line.
static func build_details(report: Dictionary) -> VBoxContainer:
	var ru := Loc.is_ru()
	var vb := VBoxContainer.new()
	vb.name = "CompatDetails"
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 8)

	var cat_hdr := _label(Loc.t("CATEGORIES", "КАТЕГОРИИ"), 13, RixofUI.COL_ACCENT)
	RixofUI.apply_mono(cat_hdr, true)
	vb.add_child(cat_hdr)
	for c in _sorted_categories(report):
		var st := str(c.get("status", "none"))
		if st == "none":
			continue
		var row := VBoxContainer.new()
		row.add_theme_constant_override("separation", 1)
		row.add_child(_icon_row(st, category_name(str(c.get("id", "")), ru), 14, RixofUI.COL_TEXT))
		var det := str(c.get("details", "")).strip_edges()
		if not det.is_empty():
			var dl := _label(det, 12, RixofUI.COL_TEXT_MUTED, true)
			var mc := MarginContainer.new()
			mc.add_theme_constant_override("margin_left", 23)
			mc.add_child(dl)
			row.add_child(mc)
		vb.add_child(row)

	var sk := int(report.get("skipped_count", 0))
	var pc := int(report.get("partial_count", 0))
	if sk > 0 or pc > 0:
		var parts := PackedStringArray()
		if sk > 0:
			parts.append(skipped_sections_text(sk, ru))
		if pc > 0:
			parts.append(partial_sections_text(pc, ru))
		vb.add_child(_icon_row("partial", ", ".join(parts), 13, COL_WARN.lerp(RixofUI.COL_TEXT, 0.25)))

	var secs: Array = report.get("sections", [])
	if not secs.is_empty():
		vb.add_child(HSeparator.new())
		var sec_hdr := _label(Loc.t("TRUCK FILE SECTIONS", "СЕКЦИИ ФАЙЛА ТЕХНИКИ"), 13, RixofUI.COL_ACCENT)
		RixofUI.apply_mono(sec_hdr, true)
		vb.add_child(sec_hdr)
		# Problems first, then the rest, each block in file order
		var ordered: Array = []
		for pass_i in range(2):
			for s in secs:
				var bad := str(s.get("status", "")) in ["skipped", "partial"]
				if (pass_i == 0) == bad:
					ordered.append(s)
		var grid := GridContainer.new()
		grid.name = "CompatSectionTable"
		grid.columns = 3
		grid.add_theme_constant_override("h_separation", 12)
		grid.add_theme_constant_override("v_separation", 4)
		grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		for h in [Loc.t("Section", "Секция"), Loc.t("Qty", "Кол-во"), Loc.t("Status / note", "Статус / примечание")]:
			var hl := _label(h, 11, RixofUI.COL_TEXT_MUTED)
			grid.add_child(hl)
		for s in ordered:
			var st2 := str(s.get("status", "supported"))
			var kw := _label(str(s.get("keyword", "")), 13, RixofUI.COL_TEXT)
			RixofUI.apply_mono(kw, false)
			grid.add_child(kw)
			var cnt := _label(str(int(s.get("count", 0))), 13, RixofUI.COL_TEXT_MUTED)
			RixofUI.apply_mono(cnt, false)
			cnt.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			grid.add_child(cnt)
			var note := str(s.get("note", "")).strip_edges()
			var stl := _label(section_status_text(st2, ru) + ((" — " + note) if not note.is_empty() else ""), 12, status_color(st2).lerp(RixofUI.COL_TEXT, 0.2), true)
			grid.add_child(stl)
		vb.add_child(grid)

	var stats: Dictionary = report.get("stats", {}) if report.get("stats", {}) is Dictionary else {}
	if not stats.is_empty():
		vb.add_child(HSeparator.new())
		var keys := ["nodes", "beams", "wheels", "commands", "hydros", "rotators", "flexbodies", "props"]
		var ru_names := {"nodes": "узлов", "beams": "балок", "wheels": "колёс", "commands": "команд", "hydros": "гидравлик", "rotators": "ротаторов", "flexbodies": "флексбоди", "props": "пропов"}
		var parts2 := PackedStringArray()
		for k in keys:
			if stats.has(k) and int(stats[k]) > 0:
				parts2.append(("%d %s" % [int(stats[k]), ru_names[k]]) if ru else ("%d %s" % [int(stats[k]), k]))
		for k in stats.keys():
			if not keys.has(str(k)) and typeof(stats[k]) in [TYPE_INT, TYPE_FLOAT] and int(stats[k]) > 0:
				parts2.append("%d %s" % [int(stats[k]), str(k)])
		var sl := _label(" · ".join(parts2), 12, RixofUI.COL_TEXT_MUTED, true)
		RixofUI.apply_mono(sl, false)
		vb.add_child(sl)
	return vb


# ----------------------------------------------------------------------------
# Popup overlay (summary card -> detailed report)
# ----------------------------------------------------------------------------
var _report: Dictionary = {}
var _title := ""
var _panel: PanelContainer = null
var _scroll: ScrollContainer = null
var _content: VBoxContainer = null
var _btn_back: Button = null
var _btn_close: Button = null
var _hdr_lbl: Label = null
var showing_details := false


func _ready() -> void:
	name = "CompatReportOverlay"
	visible = false
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	var dim := ColorRect.new()
	dim.color = Color(0.0, 0.0, 0.0, 0.55)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(dim)
	var center := CenterContainer.new()
	center.name = "Center"
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)
	_panel = PanelContainer.new()
	_panel.name = "CompatPanel"
	_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.97), 2, 20, 20, 16, 16))
	RixofUI.add_edge_accent(_panel, "top", RixofUI.COL_ACCENT, 3.0)
	center.add_child(_panel)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	_panel.add_child(vb)
	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 10)
	vb.add_child(hdr)
	var bar := ColorRect.new()
	bar.custom_minimum_size = Vector2(5, 26)
	bar.color = RixofUI.COL_ACCENT
	hdr.add_child(bar)
	_hdr_lbl = _label("", 16, RixofUI.COL_TEXT)
	_hdr_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_hdr_lbl.clip_text = true
	_hdr_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	RixofUI.apply_mono(_hdr_lbl, true)
	hdr.add_child(_hdr_lbl)
	_scroll = ScrollContainer.new()
	_scroll.name = "CompatScroll"
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	vb.add_child(_scroll)
	_content = VBoxContainer.new()
	_content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.add_child(_content)
	var btns := HBoxContainer.new()
	btns.add_theme_constant_override("separation", 10)
	vb.add_child(btns)
	_btn_back = Button.new()
	_btn_back.name = "BtnCompatBack"
	_btn_back.custom_minimum_size = Vector2(0, 46)
	_btn_back.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_back.add_theme_font_size_override("font_size", 14)
	RixofUI.style_button(_btn_back, RixofUI.COL_ASPHALT, RixofUI.COL_ASPHALT_HOVER, 2)
	_btn_back.pressed.connect(func(): show_summary())
	btns.add_child(_btn_back)
	_btn_close = Button.new()
	_btn_close.name = "BtnCompatClose"
	_btn_close.custom_minimum_size = Vector2(0, 46)
	_btn_close.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_btn_close.add_theme_font_size_override("font_size", 14)
	RixofUI.style_accent_button(_btn_close, 2)
	_btn_close.pressed.connect(func(): close())
	btns.add_child(_btn_close)
	for b in [_btn_back, _btn_close]:
		(b as Button).focus_mode = Control.FOCUS_ALL
	if get_viewport() != null and not get_viewport().size_changed.is_connected(_relayout):
		get_viewport().size_changed.connect(_relayout)


func _safe_insets() -> Rect2:
	var left := 12.0; var right := 12.0; var top := 12.0; var bottom := 12.0
	var vp := get_viewport()
	if vp != null:
		var win_sz := DisplayServer.window_get_size()
		var safe := DisplayServer.get_display_safe_area()
		var vp_sz := vp.get_visible_rect().size
		if win_sz.x > 0 and win_sz.y > 0 and safe.size.x > 0 and safe.size.y > 0:
			var sx := vp_sz.x / float(win_sz.x)
			var sy := vp_sz.y / float(win_sz.y)
			left = maxf(left, float(safe.position.x) * sx + 12.0)
			top = maxf(top, float(safe.position.y) * sy + 12.0)
			right = maxf(right, float(maxi(0, win_sz.x - (safe.position.x + safe.size.x))) * sx + 12.0)
			bottom = maxf(bottom, float(maxi(0, win_sz.y - (safe.position.y + safe.size.y))) * sy + 12.0)
	return Rect2(left, top, right, bottom)


func _relayout() -> void:
	if _panel == null or get_viewport() == null:
		return
	var vp_sz := get_viewport().get_visible_rect().size
	var ins := _safe_insets()
	var avail_w := maxf(280.0, vp_sz.x - ins.position.x - ins.size.x)
	var avail_h := maxf(260.0, vp_sz.y - ins.position.y - ins.size.y)
	var w := minf(avail_w, 640.0 if showing_details else 560.0)
	var h := avail_h if showing_details else minf(avail_h, 420.0)
	_panel.custom_minimum_size = Vector2(w, h)
	var center := get_node_or_null("Center") as Control
	if center != null:
		center.offset_left = ins.position.x
		center.offset_top = ins.position.y
		center.offset_right = -ins.size.x
		center.offset_bottom = -ins.size.y


func open_report(report: Dictionary, title: String = "", details: bool = false) -> void:
	_report = report
	_title = title if not title.is_empty() else str(report.get("name", ""))
	visible = true
	if details:
		show_details()
	else:
		show_summary()


func _clear_content() -> void:
	for c in _content.get_children():
		_content.remove_child(c)
		c.queue_free()


func show_summary() -> void:
	showing_details = false
	_clear_content()
	_hdr_lbl.text = Loc.t("COMPATIBILITY", "СОВМЕСТИМОСТЬ")
	_content.add_child(build_card(_report, func(): show_details(), false, _title))
	_btn_back.visible = false
	_btn_close.text = Loc.t("CLOSE", "ЗАКРЫТЬ")
	_relayout()
	_scroll.scroll_vertical = 0
	_focus_default()


func show_details() -> void:
	showing_details = true
	_clear_content()
	_hdr_lbl.text = Loc.t("DETAILED REPORT", "ПОДРОБНЫЙ ОТЧЁТ") + ("  ·  " + _title if not _title.is_empty() else "")
	_content.add_child(build_details(_report))
	_btn_back.visible = true
	_btn_back.text = Loc.t("BACK", "НАЗАД")
	_btn_close.text = Loc.t("CLOSE", "ЗАКРЫТЬ")
	_relayout()
	_scroll.scroll_vertical = 0
	_focus_default()


func _focus_default() -> void:
	if not is_inside_tree():
		return
	var det := _content.find_child("BtnCompatDetails", true, false) as Button
	if det != null and not showing_details:
		det.grab_focus.call_deferred()
	else:
		_btn_close.grab_focus.call_deferred()


## Gamepad B / Esc: details -> summary -> closed
func go_back() -> void:
	if showing_details and _btn_back.visible:
		show_summary()
	else:
		close()


func close() -> void:
	visible = false
	_clear_content()
	closed.emit()


func get_active_scroll() -> ScrollContainer:
	return _scroll
