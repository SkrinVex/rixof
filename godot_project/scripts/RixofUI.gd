extends RefCounted
class_name RixofUI

# Centralized Matte Pill Design System & Theme Engine for Rixof.
# Rules:
#   - Matte opaque surfaces (ZERO glass/blur borders; border_width_* == 0 everywhere).
#   - Clean rounded pills & cards (Manrope UI typography + NotoSansMono telemetry).
#   - Dynamic runtime UI themes: Graphite (default), OLED Black (Velora), Cobalt, Emerald, Crimson, Rally Sand.

static var current_theme_id: String = "graphite"

static var COL_GRAPHITE: Color = Color(0.0784, 0.0863, 0.1020, 1.0)         # #14161A
static var COL_ASPHALT: Color = Color(0.1176, 0.1333, 0.1569, 1.0)          # #1E2228
static var COL_CARD: Color = Color(0.1412, 0.1529, 0.1804, 1.0)             # #24272E
static var COL_ASPHALT_HOVER: Color = Color(0.1647, 0.1843, 0.2157, 1.0)    # #2A2F37
static var COL_ASPHALT_PRESSED: Color = Color(0.0980, 0.1098, 0.1294, 1.0)  # #191C21
static var COL_ACCENT: Color = Color(1.0, 0.5843, 0.0, 1.0)                 # #FF9500
static var COL_ACCENT_HOVER: Color = Color(1.0, 0.6667, 0.1804, 1.0)        # #FFAA2E
static var COL_ACCENT_PRESSED: Color = Color(0.8471, 0.4902, 0.0, 1.0)      # #D87D00
static var COL_TEXT: Color = Color(0.9490, 0.9569, 0.9725, 1.0)             # #F2F4F8
static var COL_TEXT_DARK: Color = Color(0.0784, 0.0863, 0.1020, 1.0)        # #14161A
static var COL_TEXT_MUTED: Color = Color(0.5569, 0.5882, 0.6275, 1.0)       # #8E96A0
static var COL_RED: Color = Color(0.8980, 0.2235, 0.2078, 1.0)              # #E53935
static var COL_RED_HOVER: Color = Color(0.9569, 0.2980, 0.2784, 1.0)
static var COL_DIVIDER: Color = Color(0.9490, 0.9569, 0.9725, 0.10)

const THEMES: Array = [
	{
		"id": "graphite",
		"name_en": "Graphite",
		"name_ru": "Графит",
		"desc_en": "Matte grey & Rixof amber",
		"desc_ru": "Фирменный серый и янтарь",
		"graphite": Color(0.0784, 0.0863, 0.1020, 1.0),
		"asphalt": Color(0.1176, 0.1333, 0.1569, 1.0),
		"card": Color(0.1412, 0.1529, 0.1804, 1.0),
		"asphalt_hover": Color(0.1647, 0.1843, 0.2157, 1.0),
		"asphalt_pressed": Color(0.0980, 0.1098, 0.1294, 1.0),
		"accent": Color(1.0, 0.5843, 0.0, 1.0),
		"accent_hover": Color(1.0, 0.6667, 0.1804, 1.0),
		"accent_pressed": Color(0.8471, 0.4902, 0.0, 1.0),
		"text": Color(0.9490, 0.9569, 0.9725, 1.0),
		"text_dark": Color(0.0784, 0.0863, 0.1020, 1.0),
		"text_muted": Color(0.5569, 0.5882, 0.6275, 1.0),
	},
	{
		"id": "obsidian",
		"name_en": "OLED Black",
		"name_ru": "Чёрный OLED",
		"desc_en": "Pure pitch-black & gold",
		"desc_ru": "Глубокий чёрный и золото",
		"graphite": Color(0.0314, 0.0353, 0.0431, 1.0),
		"asphalt": Color(0.0706, 0.0784, 0.0902, 1.0),
		"card": Color(0.0941, 0.1020, 0.1176, 1.0),
		"asphalt_hover": Color(0.1373, 0.1490, 0.1686, 1.0),
		"asphalt_pressed": Color(0.0471, 0.0510, 0.0627, 1.0),
		"accent": Color(1.0, 0.6863, 0.2627, 1.0),
		"accent_hover": Color(1.0, 0.7529, 0.4000, 1.0),
		"accent_pressed": Color(0.8627, 0.5608, 0.1412, 1.0),
		"text": Color(0.9569, 0.9608, 0.9725, 1.0),
		"text_dark": Color(0.0392, 0.0431, 0.0510, 1.0),
		"text_muted": Color(0.5569, 0.5725, 0.6078, 1.0),
	},
	{
		"id": "cobalt",
		"name_en": "Cobalt",
		"name_ru": "Кобальт",
		"desc_en": "Cool slate & cobalt blue",
		"desc_ru": "Холодный сланец и синий",
		"graphite": Color(0.0627, 0.0784, 0.1098, 1.0),
		"asphalt": Color(0.0980, 0.1255, 0.1765, 1.0),
		"card": Color(0.1176, 0.1490, 0.2118, 1.0),
		"asphalt_hover": Color(0.1490, 0.1922, 0.2667, 1.0),
		"asphalt_pressed": Color(0.0745, 0.0980, 0.1373, 1.0),
		"accent": Color(0.2314, 0.5098, 0.9647, 1.0),
		"accent_hover": Color(0.3765, 0.6471, 0.9804, 1.0),
		"accent_pressed": Color(0.1451, 0.3882, 0.9216, 1.0),
		"text": Color(0.9451, 0.9608, 0.9804, 1.0),
		"text_dark": Color(0.0431, 0.0667, 0.1098, 1.0),
		"text_muted": Color(0.5412, 0.6000, 0.6902, 1.0),
	},
	{
		"id": "emerald",
		"name_en": "Emerald",
		"name_ru": "Изумруд",
		"desc_en": "Deep pine & emerald",
		"desc_ru": "Тёмная хвоя и изумруд",
		"graphite": Color(0.0588, 0.0863, 0.0784, 1.0),
		"asphalt": Color(0.0902, 0.1333, 0.1216, 1.0),
		"card": Color(0.1098, 0.1608, 0.1451, 1.0),
		"asphalt_hover": Color(0.1373, 0.2000, 0.1804, 1.0),
		"asphalt_pressed": Color(0.0706, 0.1059, 0.0941, 1.0),
		"accent": Color(0.0627, 0.7255, 0.5059, 1.0),
		"accent_hover": Color(0.2039, 0.8275, 0.6000, 1.0),
		"accent_pressed": Color(0.0196, 0.5882, 0.4118, 1.0),
		"text": Color(0.9412, 0.9686, 0.9569, 1.0),
		"text_dark": Color(0.0314, 0.0863, 0.0667, 1.0),
		"text_muted": Color(0.5255, 0.6275, 0.5882, 1.0),
	},
	{
		"id": "crimson",
		"name_en": "Crimson",
		"name_ru": "Кармин",
		"desc_en": "Motorsport dark & red",
		"desc_ru": "Спорт-обсидиан и алый",
		"graphite": Color(0.0784, 0.0627, 0.0706, 1.0),
		"asphalt": Color(0.1255, 0.0941, 0.1059, 1.0),
		"card": Color(0.1529, 0.1137, 0.1294, 1.0),
		"asphalt_hover": Color(0.1882, 0.1412, 0.1569, 1.0),
		"asphalt_pressed": Color(0.0941, 0.0706, 0.0784, 1.0),
		"accent": Color(0.9373, 0.2667, 0.2667, 1.0),
		"accent_hover": Color(0.9725, 0.4431, 0.4431, 1.0),
		"accent_pressed": Color(0.8627, 0.1490, 0.1490, 1.0),
		"text": Color(0.9725, 0.9490, 0.9529, 1.0),
		"text_dark": Color(0.0980, 0.0431, 0.0510, 1.0),
		"text_muted": Color(0.6392, 0.5608, 0.5804, 1.0),
	},
	{
		"id": "sand",
		"name_en": "Rally Sand",
		"name_ru": "Ралли",
		"desc_en": "Warm stone & rally gold",
		"desc_ru": "Тёплый камень и золото",
		"graphite": Color(0.0902, 0.0824, 0.0706, 1.0),
		"asphalt": Color(0.1373, 0.1255, 0.1059, 1.0),
		"card": Color(0.1647, 0.1490, 0.1255, 1.0),
		"asphalt_hover": Color(0.2000, 0.1843, 0.1569, 1.0),
		"asphalt_pressed": Color(0.1098, 0.1020, 0.0863, 1.0),
		"accent": Color(0.9176, 0.7020, 0.0314, 1.0),
		"accent_hover": Color(0.9804, 0.8000, 0.0824, 1.0),
		"accent_pressed": Color(0.7922, 0.5412, 0.0157, 1.0),
		"text": Color(0.9647, 0.9569, 0.9373, 1.0),
		"text_dark": Color(0.0902, 0.0745, 0.0392, 1.0),
		"text_muted": Color(0.6314, 0.6078, 0.5647, 1.0),
	},
]

static func get_theme_def(theme_id: String) -> Dictionary:
	for td: Dictionary in THEMES:
		if str(td.get("id", "")) == theme_id:
			return td
	return THEMES[0]

static func get_theme_label(theme_id: String) -> String:
	var td := get_theme_def(theme_id)
	return str(td["name_ru"]) if Loc.is_ru() else str(td["name_en"])

static func apply_theme(theme_id: String) -> void:
	var td := get_theme_def(theme_id)
	current_theme_id = str(td["id"])
	COL_GRAPHITE = td["graphite"]
	COL_ASPHALT = td["asphalt"]
	COL_CARD = td["card"]
	COL_ASPHALT_HOVER = td["asphalt_hover"]
	COL_ASPHALT_PRESSED = td["asphalt_pressed"]
	COL_ACCENT = td["accent"]
	COL_ACCENT_HOVER = td["accent_hover"]
	COL_ACCENT_PRESSED = td["accent_pressed"]
	COL_TEXT = td["text"]
	COL_TEXT_DARK = td["text_dark"]
	COL_TEXT_MUTED = td["text_muted"]
	COL_DIVIDER = Color(COL_TEXT.r, COL_TEXT.g, COL_TEXT.b, 0.10)
	_cached_theme = null

static var _mono_regular: Font = null
static var _mono_bold: Font = null
static var _ui_regular: Font = null
static var _ui_bold: Font = null
static var _cached_theme: Theme = null

static func graphite(alpha: float = 0.90) -> Color:
	return Color(COL_GRAPHITE.r, COL_GRAPHITE.g, COL_GRAPHITE.b, alpha)

static func asphalt(alpha: float = 0.94) -> Color:
	return Color(COL_ASPHALT.r, COL_ASPHALT.g, COL_ASPHALT.b, alpha)

static func card(alpha: float = 0.98) -> Color:
	return Color(COL_CARD.r, COL_CARD.g, COL_CARD.b, alpha)

static func accent(alpha: float = 1.0) -> Color:
	return Color(COL_ACCENT.r, COL_ACCENT.g, COL_ACCENT.b, alpha)

static func red(alpha: float = 1.0) -> Color:
	return Color(COL_RED.r, COL_RED.g, COL_RED.b, alpha)

static func ui_font() -> Font:
	if _ui_regular == null:
		if ResourceLoader.exists("res://assets/fonts/Manrope.ttf"):
			var base := load("res://assets/fonts/Manrope.ttf") as Font
			if base != null:
				var fv := FontVariation.new()
				fv.base_font = base
				var ts := TextServerManager.get_primary_interface()
				if ts != null:
					fv.variation_opentype = {ts.name_to_tag("wght"): 600}
				_ui_regular = fv
		if _ui_regular == null:
			_ui_regular = ThemeDB.fallback_font
	return _ui_regular

static func ui_bold_font() -> Font:
	if _ui_bold == null:
		if ResourceLoader.exists("res://assets/fonts/Manrope.ttf"):
			var base := load("res://assets/fonts/Manrope.ttf") as Font
			if base != null:
				var fv := FontVariation.new()
				fv.base_font = base
				var ts := TextServerManager.get_primary_interface()
				if ts != null:
					fv.variation_opentype = {ts.name_to_tag("wght"): 800}
				_ui_bold = fv
		if _ui_bold == null:
			_ui_bold = ui_font()
	return _ui_bold

static func mono_font() -> Font:
	if _mono_regular == null:
		if ResourceLoader.exists("res://assets/fonts/NotoSansMono-Regular.ttf"):
			_mono_regular = load("res://assets/fonts/NotoSansMono-Regular.ttf") as Font
		if _mono_regular == null:
			_mono_regular = ThemeDB.fallback_font
	return _mono_regular

static func mono_bold_font() -> Font:
	if _mono_bold == null:
		if ResourceLoader.exists("res://assets/fonts/NotoSansMono-Bold.ttf"):
			_mono_bold = load("res://assets/fonts/NotoSansMono-Bold.ttf") as Font
		if _mono_bold == null:
			_mono_bold = mono_font()
	return _mono_bold

static func apply_mono(ctrl: Control, bold: bool = false) -> void:
	if ctrl == null:
		return
	var f := mono_bold_font() if bold else mono_font()
	if f != null:
		ctrl.add_theme_font_override("font", f)

static func box(
	bg: Color,
	radius: int = 12,
	pad_l: int = 14,
	pad_r: int = 14,
	pad_t: int = 8,
	pad_b: int = 8
) -> StyleBoxFlat:
	var r := clampi(radius, 0, 28)
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_width_left = 0
	sb.border_width_top = 0
	sb.border_width_right = 0
	sb.border_width_bottom = 0
	sb.corner_radius_top_left = r
	sb.corner_radius_top_right = r
	sb.corner_radius_bottom_right = r
	sb.corner_radius_bottom_left = r
	sb.corner_detail = 10 if r > 3 else 2
	sb.anti_aliasing = r > 0
	sb.content_margin_left = pad_l
	sb.content_margin_right = pad_r
	sb.content_margin_top = pad_t
	sb.content_margin_bottom = pad_b
	return sb

static func box_corners(
	bg: Color,
	tl: int,
	tr: int,
	br: int,
	bl: int,
	pad_l: int = 14,
	pad_r: int = 14,
	pad_t: int = 8,
	pad_b: int = 8
) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_width_left = 0
	sb.border_width_top = 0
	sb.border_width_right = 0
	sb.border_width_bottom = 0
	var rtl := clampi(tl, 0, 28)
	var rtr := clampi(tr, 0, 28)
	var rbr := clampi(br, 0, 28)
	var rbl := clampi(bl, 0, 28)
	sb.corner_radius_top_left = rtl
	sb.corner_radius_top_right = rtr
	sb.corner_radius_bottom_right = rbr
	sb.corner_radius_bottom_left = rbl
	var max_r := maxi(maxi(rtl, rtr), maxi(rbr, rbl))
	sb.corner_detail = 10 if max_r > 3 else 2
	sb.anti_aliasing = max_r > 0
	sb.content_margin_left = pad_l
	sb.content_margin_right = pad_r
	sb.content_margin_top = pad_t
	sb.content_margin_bottom = pad_b
	return sb

## The focus of a see-through button that lies over a card: a frame, so that the card stays visible.
static func focus_frame() -> StyleBoxFlat:
	var sb := box(Color.TRANSPARENT, 14, 0, 0, 0, 0)
	sb.draw_center = false
	sb.set_border_width_all(2)
	sb.border_color = COL_ACCENT
	sb.set_expand_margin_all(5)
	return sb

static func style_panel(
	panel: PanelContainer,
	bg: Color = Color(-1.0, -1.0, -1.0, -1.0),
	radius: int = 18,
	pad_h: int = 18,
	pad_v: int = 14
) -> void:
	if panel == null:
		return
	var fill := graphite(0.96) if bg.r < 0.0 else bg
	var r := 18 if (radius == 2 or radius == 3) else clampi(radius, 0, 28)
	panel.add_theme_stylebox_override("panel", box(fill, r, pad_h, pad_h, pad_v, pad_v))

static func style_button(
	btn: Button,
	bg: Color = Color(-1.0, -1.0, -1.0, -1.0),
	hover: Color = Color(-1.0, -1.0, -1.0, -1.0),
	radius: int = 12,
	pad_h: int = 14,
	pad_v: int = 8,
	dark_text: bool = false
) -> void:
	if btn == null:
		return
	var fill := asphalt(0.96) if bg.r < 0.0 else bg
	var hov := COL_ASPHALT_HOVER if hover.r < 0.0 else hover
	var r := 12 if (radius == 2 or radius == 3) else clampi(radius, 0, 28)
	var n := box(fill, r, pad_h, pad_h, pad_v, pad_v)
	var h := box(hov, r, pad_h, pad_h, pad_v, pad_v)
	var p := box(Color(fill.r * 0.84, fill.g * 0.84, fill.b * 0.84, maxf(fill.a, 0.96)), r, pad_h, pad_h, pad_v, pad_v)
	var d := box(Color(COL_ASPHALT.r, COL_ASPHALT.g, COL_ASPHALT.b, 0.45), r, pad_h, pad_h, pad_v, pad_v)
	btn.add_theme_stylebox_override("normal", n)
	btn.add_theme_stylebox_override("hover", h)
	btn.add_theme_stylebox_override("pressed", p)
	btn.add_theme_stylebox_override("focus", h.duplicate())
	btn.add_theme_stylebox_override("disabled", d)
	var fg := COL_TEXT_DARK if dark_text else COL_TEXT
	btn.add_theme_color_override("font_color", fg)
	btn.add_theme_color_override("font_hover_color", fg)
	btn.add_theme_color_override("font_pressed_color", fg)
	btn.add_theme_color_override("font_focus_color", fg)
	btn.add_theme_color_override("font_disabled_color", COL_TEXT_MUTED)

static func style_pill_tab(btn: Button, active: bool, radius: int = 12, pad_h: int = 14, pad_v: int = 8) -> void:
	if btn == null:
		return
	if active:
		style_button(btn, COL_ACCENT, COL_ACCENT_HOVER, radius, pad_h, pad_v, true)
		btn.add_theme_font_override("font", ui_bold_font())
	else:
		style_button(btn, card(0.96), COL_ASPHALT_HOVER, radius, pad_h, pad_v, false)
		btn.add_theme_font_override("font", ui_font())

static func style_option_button(ob: OptionButton, radius: int = 12) -> void:
	if ob == null:
		return
	style_button(ob, card(0.96), COL_ASPHALT_HOVER, radius, 14, 8, false)
	var pop := ob.get_popup()
	if pop != null:
		pop.add_theme_stylebox_override("panel", box(COL_GRAPHITE, 14, 8, 8, 8, 8))
		pop.add_theme_stylebox_override("hover", box(COL_ASPHALT_HOVER, 10, 10, 10, 6, 6))
		pop.add_theme_color_override("font_color", COL_TEXT)
		pop.add_theme_color_override("font_hover_color", COL_TEXT)

static func style_item_list(il: ItemList, radius: int = 14) -> void:
	if il == null:
		return
	il.add_theme_stylebox_override("panel", box(asphalt(0.96), radius, 8, 8, 8, 8))
	il.add_theme_stylebox_override("selected", box(COL_ACCENT, 10, 10, 10, 6, 6))
	il.add_theme_stylebox_override("selected_focus", box(COL_ACCENT, 10, 10, 10, 6, 6))
	il.add_theme_stylebox_override("hovered", box(COL_ASPHALT_HOVER, 10, 10, 10, 6, 6))
	il.add_theme_color_override("font_color", COL_TEXT)
	il.add_theme_color_override("font_selected_color", COL_TEXT_DARK)

static func style_accent_button(btn: Button, radius: int = 14, pad_h: int = 18, pad_v: int = 10) -> void:
	var r := 14 if radius <= 3 else radius
	style_button(btn, COL_ACCENT, COL_ACCENT_HOVER, r, pad_h, pad_v, true)
	if btn != null:
		btn.add_theme_font_override("font", ui_bold_font())

static func style_danger_button(btn: Button, radius: int = 12, pad_h: int = 14, pad_v: int = 8) -> void:
	var r := 12 if radius <= 3 else radius
	style_button(btn, COL_RED, COL_RED_HOVER, r, pad_h, pad_v, false)

static func _draw_chevron(ctrl: Control) -> void:
	if not is_instance_valid(ctrl):
		return
	var col: Color = ctrl.get_meta("_chev_col", COL_TEXT_MUTED)
	var stem: bool = bool(ctrl.get_meta("_chev_stem", false))
	var c := Vector2(ctrl.size.x - 20.0, ctrl.size.y * 0.5)
	ctrl.draw_polyline(PackedVector2Array([c + Vector2(-5.0, -6.5), c + Vector2(2.5, 0.0), c + Vector2(-5.0, 6.5)]), col, 2.2, true)
	if stem:
		ctrl.draw_line(c + Vector2(-14.0, 0.0), c + Vector2(1.5, 0.0), col, 2.2, true)

static func attach_chevron(btn: Button, col: Color = COL_TEXT_MUTED, with_stem: bool = false) -> void:
	if btn == null:
		return
	var chev := btn.get_node_or_null("_RixofChevron") as Control
	if chev == null:
		chev = Control.new()
		chev.name = "_RixofChevron"
		chev.mouse_filter = Control.MOUSE_FILTER_IGNORE
		chev.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		btn.add_child(chev)
		chev.draw.connect(func(): _draw_chevron(chev))
	chev.set_meta("_chev_col", col)
	chev.set_meta("_chev_stem", with_stem)
	chev.queue_redraw()

static func style_sidebar_item(btn: Button, danger: bool = false) -> void:
	# Matte rounded Velora-inspired menu card item (zero glass, clean right chevron)
	if btn == null:
		return
	btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
	var old_marker := btn.get_node_or_null("_AccentMarker")
	if old_marker != null:
		old_marker.visible = false
	if danger:
		var n := box(card(0.45), 14, 18, 18, 10, 10)
		var h := box(Color(COL_RED.r, COL_RED.g, COL_RED.b, 0.22), 14, 18, 18, 10, 10)
		var p := box(Color(COL_RED.r, COL_RED.g, COL_RED.b, 0.34), 14, 18, 18, 10, 10)
		btn.add_theme_stylebox_override("normal", n)
		btn.add_theme_stylebox_override("hover", h)
		btn.add_theme_stylebox_override("pressed", p)
		btn.add_theme_stylebox_override("focus", h.duplicate())
		btn.add_theme_stylebox_override("disabled", n.duplicate())
		btn.add_theme_color_override("font_color", COL_TEXT_MUTED)
		btn.add_theme_color_override("font_hover_color", COL_RED_HOVER)
		btn.add_theme_color_override("font_pressed_color", COL_RED_HOVER)
		btn.add_theme_color_override("font_focus_color", COL_RED_HOVER)
		btn.add_theme_color_override("font_disabled_color", Color(COL_TEXT_MUTED.r, COL_TEXT_MUTED.g, COL_TEXT_MUTED.b, 0.45))
		return

	var n := box(card(0.98), 14, 18, 36, 10, 10)
	var h := box(COL_ASPHALT_HOVER, 14, 18, 36, 10, 10)
	var p := box(COL_ASPHALT_PRESSED, 14, 18, 36, 10, 10)
	var d := box(asphalt(0.45), 14, 18, 36, 10, 10)
	btn.add_theme_stylebox_override("normal", n)
	btn.add_theme_stylebox_override("hover", h)
	btn.add_theme_stylebox_override("pressed", p)
	btn.add_theme_stylebox_override("focus", h.duplicate())
	btn.add_theme_stylebox_override("disabled", d)
	btn.add_theme_color_override("font_color", COL_TEXT)
	btn.add_theme_color_override("font_hover_color", COL_TEXT)
	btn.add_theme_color_override("font_pressed_color", COL_TEXT)
	btn.add_theme_color_override("font_focus_color", COL_TEXT)
	btn.add_theme_color_override("font_disabled_color", Color(COL_TEXT_MUTED.r, COL_TEXT_MUTED.g, COL_TEXT_MUTED.b, 0.45))
	attach_chevron(btn, COL_TEXT_MUTED, false)

static func _draw_container_accent(ctrl: Control) -> void:
	if not is_instance_valid(ctrl):
		return
	if not bool(ctrl.get_meta("_rixof_accent_active", false)):
		return
	var edge := str(ctrl.get_meta("_rixof_accent_edge", "left"))
	var col: Color = ctrl.get_meta("_rixof_accent_col", COL_ACCENT)
	var th: float = float(ctrl.get_meta("_rixof_accent_th", 3.0))
	var sz := ctrl.size
	if edge == "top":
		# Subtle rounded inset pill stripe at top so it never clips rounded panel corners
		var pad := minf(18.0, sz.x * 0.12)
		var r_rect := Rect2(pad, 3.0, maxf(12.0, sz.x - pad * 2.0), th)
		ctrl.draw_style_box(box(col, int(ceilf(th)), 0, 0, 0, 0), r_rect)
	elif edge == "right":
		var pad := minf(10.0, sz.y * 0.18)
		var r_rect := Rect2(sz.x - th - 3.0, pad, th, maxf(10.0, sz.y - pad * 2.0))
		ctrl.draw_style_box(box(col, int(ceilf(th)), 0, 0, 0, 0), r_rect)
	else:
		var pad := minf(16.0, sz.y * 0.22)
		var r_rect := Rect2(5.0, pad, th, maxf(10.0, sz.y - pad * 2.0))
		ctrl.draw_style_box(box(col, int(ceilf(th)), 0, 0, 0, 0), r_rect)

static func _wire_container_accent(ctrl: Control) -> void:
	if not ctrl.has_meta("_rixof_accent_draw_wired"):
		ctrl.set_meta("_rixof_accent_draw_wired", true)
		ctrl.draw.connect(func(): _draw_container_accent(ctrl))

static func set_left_indicator(ctrl: Control, active: bool, col: Color = COL_ACCENT, width: float = 3.0) -> void:
	if ctrl == null:
		return
	if ctrl is Container:
		ctrl.set_meta("_rixof_accent_active", active)
		ctrl.set_meta("_rixof_accent_edge", "left")
		ctrl.set_meta("_rixof_accent_col", col)
		ctrl.set_meta("_rixof_accent_th", width)
		_wire_container_accent(ctrl)
		ctrl.queue_redraw()
		return
	var ind := ctrl.get_node_or_null("_SelectedBar") as ColorRect
	if ind == null:
		ind = ColorRect.new()
		ind.name = "_SelectedBar"
		ind.mouse_filter = Control.MOUSE_FILTER_IGNORE
		ind.set_anchors_preset(Control.PRESET_LEFT_WIDE)
		ind.offset_left = 0.0
		ind.offset_right = width
		ind.offset_top = 0.0
		ind.offset_bottom = 0.0
		ctrl.add_child(ind)
	ind.color = col
	ind.visible = active

static func add_edge_accent(ctrl: Control, edge: String = "left", col: Color = COL_ACCENT, thickness: float = 3.0) -> ColorRect:
	if ctrl == null:
		return null
	if ctrl is Container:
		ctrl.set_meta("_rixof_accent_active", true)
		ctrl.set_meta("_rixof_accent_edge", edge)
		ctrl.set_meta("_rixof_accent_col", col)
		ctrl.set_meta("_rixof_accent_th", thickness)
		_wire_container_accent(ctrl)
		ctrl.queue_redraw()
		return null
	var bar := ctrl.get_node_or_null("_EdgeAccent") as ColorRect
	if bar == null:
		bar = ColorRect.new()
		bar.name = "_EdgeAccent"
		bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
		ctrl.add_child(bar)
	bar.color = col
	if edge == "top":
		bar.set_anchors_preset(Control.PRESET_TOP_WIDE)
		bar.offset_left = 0.0
		bar.offset_right = 0.0
		bar.offset_top = 0.0
		bar.offset_bottom = thickness
	elif edge == "right":
		bar.set_anchors_preset(Control.PRESET_RIGHT_WIDE)
		bar.offset_left = -thickness
		bar.offset_right = 0.0
		bar.offset_top = 0.0
		bar.offset_bottom = 0.0
	else:
		bar.set_anchors_preset(Control.PRESET_LEFT_WIDE)
		bar.offset_left = 0.0
		bar.offset_right = thickness
		bar.offset_top = 0.0
		bar.offset_bottom = 0.0
	return bar

static func make_vsep(alpha: float = 0.12) -> VSeparator:
	var sep := VSeparator.new()
	sep.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sep.custom_minimum_size = Vector2(1, 0)
	var line := StyleBoxLine.new()
	line.vertical = true
	line.thickness = 1
	line.color = Color(COL_TEXT.r, COL_TEXT.g, COL_TEXT.b, alpha)
	line.grow_begin = -6.0
	line.grow_end = -6.0
	sep.add_theme_stylebox_override("separator", line)
	sep.add_theme_constant_override("separation", 1)
	return sep

static func style_input(le: LineEdit) -> void:
	if le == null:
		return
	var n := box(asphalt(0.96), 12, 14, 14, 8, 8)
	var f := box(COL_ASPHALT_HOVER, 12, 14, 14, 8, 8)
	var ro := box(graphite(0.75), 12, 14, 14, 8, 8)
	le.add_theme_stylebox_override("normal", n)
	le.add_theme_stylebox_override("focus", f)
	le.add_theme_stylebox_override("read_only", ro)
	le.add_theme_color_override("font_color", COL_TEXT)
	le.add_theme_color_override("font_placeholder_color", COL_TEXT_MUTED)
	le.add_theme_color_override("caret_color", COL_ACCENT)
	le.add_theme_color_override("selection_color", Color(COL_ACCENT.r, COL_ACCENT.g, COL_ACCENT.b, 0.38))

static func style_slider(sl: HSlider) -> void:
	if sl == null:
		return
	sl.add_theme_stylebox_override("slider", box(asphalt(0.95), 4, 0, 0, 4, 4))
	sl.add_theme_stylebox_override("grabber_area", box(COL_ACCENT, 4, 0, 0, 4, 4))
	sl.add_theme_stylebox_override("grabber_area_highlight", box(COL_ACCENT_HOVER, 4, 0, 0, 4, 4))

static func sanitize_tree_no_borders(root: Node, skip_names: Array = ["BootSplashOverlay"]) -> void:
	if root == null:
		return
	if root.name in skip_names:
		return
	if root is Control:
		var c := root as Control
		for sb_name in ["panel", "normal", "hover", "pressed", "focus", "disabled", "read_only", "background", "fill", "slider", "grabber_area", "grabber_area_highlight"]:
			if c.has_theme_stylebox_override(sb_name):
				var sb := c.get_theme_stylebox(sb_name)
				if sb is StyleBoxFlat:
					var f := sb as StyleBoxFlat
					if f.draw_center and (f.border_width_left > 0 or f.border_width_top > 0 or f.border_width_right > 0 or f.border_width_bottom > 0):
						var dup := f.duplicate() as StyleBoxFlat
						dup.border_width_left = 0
						dup.border_width_top = 0
						dup.border_width_right = 0
						dup.border_width_bottom = 0
						c.add_theme_stylebox_override(sb_name, dup)
	for ch in root.get_children():
		sanitize_tree_no_borders(ch, skip_names)

static func get_theme() -> Theme:
	if _cached_theme != null:
		return _cached_theme
	var t := Theme.new()
	t.default_font = ui_font()
	# PanelContainer (clean matte rounded dark card)
	t.set_stylebox("panel", "PanelContainer", box(graphite(0.94), 16, 18, 18, 14, 14))
	# Button (rounded matte pill)
	t.set_stylebox("normal", "Button", box(asphalt(0.96), 12, 14, 14, 8, 8))
	t.set_stylebox("hover", "Button", box(COL_ASPHALT_HOVER, 12, 14, 14, 8, 8))
	t.set_stylebox("pressed", "Button", box(COL_ASPHALT_PRESSED, 12, 14, 14, 8, 8))
	t.set_stylebox("focus", "Button", box(COL_ASPHALT_HOVER, 12, 14, 14, 8, 8))
	t.set_stylebox("disabled", "Button", box(asphalt(0.45), 12, 14, 14, 8, 8))
	t.set_color("font_color", "Button", COL_TEXT)
	t.set_color("font_hover_color", "Button", COL_TEXT)
	t.set_color("font_pressed_color", "Button", COL_TEXT)
	t.set_color("font_focus_color", "Button", COL_TEXT)
	t.set_color("font_disabled_color", "Button", COL_TEXT_MUTED)
	# LineEdit
	t.set_stylebox("normal", "LineEdit", box(asphalt(0.96), 12, 14, 14, 7, 7))
	t.set_stylebox("focus", "LineEdit", box(COL_ASPHALT_HOVER, 12, 14, 14, 7, 7))
	t.set_stylebox("read_only", "LineEdit", box(graphite(0.75), 12, 14, 14, 7, 7))
	t.set_color("font_color", "LineEdit", COL_TEXT)
	t.set_color("font_placeholder_color", "LineEdit", COL_TEXT_MUTED)
	t.set_color("caret_color", "LineEdit", COL_ACCENT)
	# HSlider
	t.set_stylebox("slider", "HSlider", box(asphalt(0.95), 4, 0, 0, 4, 4))
	t.set_stylebox("grabber_area", "HSlider", box(COL_ACCENT, 4, 0, 0, 4, 4))
	t.set_stylebox("grabber_area_highlight", "HSlider", box(COL_ACCENT_HOVER, 4, 0, 0, 4, 4))
	# ProgressBar
	t.set_stylebox("background", "ProgressBar", box(asphalt(0.95), 6, 0, 0, 0, 0))
	t.set_stylebox("fill", "ProgressBar", box(COL_ACCENT, 6, 0, 0, 0, 0))
	# Sleek slim matte scrollbars (zero bulky grey stock bars!)
	var sb_track := box(Color(COL_TEXT.r, COL_TEXT.g, COL_TEXT.b, 0.05), 4, 2, 2, 2, 2)
	var sb_grab := box(Color(COL_TEXT.r, COL_TEXT.g, COL_TEXT.b, 0.22), 4, 2, 2, 2, 2)
	var sb_grab_h := box(Color(COL_ACCENT.r, COL_ACCENT.g, COL_ACCENT.b, 0.72), 4, 2, 2, 2, 2)
	for sb_cls in ["VScrollBar", "HScrollBar"]:
		t.set_stylebox("scroll", sb_cls, sb_track)
		t.set_stylebox("scroll_focus", sb_cls, sb_track)
		t.set_stylebox("grabber", sb_cls, sb_grab)
		t.set_stylebox("grabber_highlight", sb_cls, sb_grab_h)
		t.set_stylebox("grabber_pressed", sb_cls, sb_grab_h)
	# Separators
	var hline := StyleBoxLine.new()
	hline.color = COL_DIVIDER
	hline.thickness = 1
	t.set_stylebox("separator", "HSeparator", hline)
	var vline := StyleBoxLine.new()
	vline.vertical = true
	vline.color = COL_DIVIDER
	vline.thickness = 1
	t.set_stylebox("separator", "VSeparator", vline)
	# Label
	t.set_color("font_color", "Label", COL_TEXT)
	_cached_theme = t
	return t
