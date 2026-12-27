extends Control
class_name LoadingScreen
## Full-screen Velora-styled map loading overlay:
## - Dimmed full-bleed map preview with subtle animated physics node-and-beam constellation
## - Matte rounded Velora card (zero hard borders, live 6-theme reactive, Manrope + NotoSansMono)
## - Smooth easing capsule progress bar with traveling sheen & clean rotating arc spinner
## - Blocks all input underneath while visible; preserves begin/set_progress/finish/shown_fraction API.

var _bg: TextureRect
var _shade: ColorRect
var _fx: Control
var _eyebrow: Label
var _title: Label
var _stage: Label
var _pct: Label
var _target := 0.0
var _shown := 0.0
var _spin := 0.0
var _elapsed := 0.0

# Subtle drifting soft-body constellation nodes (normalized 0..1 screen coords)
var _nodes: Array[Dictionary] = []


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	visible = false
	set_process(false)
	_init_constellation()

	_bg = TextureRect.new()
	_bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_bg.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_bg.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_bg)

	_shade = ColorRect.new()
	_shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_shade.color = Color(0.05, 0.055, 0.07, 0.78)
	_shade.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_shade)

	_fx = Control.new()
	_fx.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_fx.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_fx.draw.connect(_draw_fx)
	add_child(_fx)

	_eyebrow = _make_label(11, true, true)
	_title = _make_label(32, true, false)
	_stage = _make_label(14, false, false)
	_pct = _make_label(16, true, true)
	_pct.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_apply_theme_colors()


func _init_constellation() -> void:
	_nodes.clear()
	var seeds := [
		Vector2(0.08, 0.14), Vector2(0.24, 0.09), Vector2(0.41, 0.17),
		Vector2(0.62, 0.11), Vector2(0.81, 0.18), Vector2(0.93, 0.10),
		Vector2(0.14, 0.38), Vector2(0.32, 0.32), Vector2(0.54, 0.36),
		Vector2(0.75, 0.34), Vector2(0.90, 0.44), Vector2(0.09, 0.68),
		Vector2(0.26, 0.86), Vector2(0.76, 0.88), Vector2(0.92, 0.76),
	]
	for i in range(seeds.size()):
		var p: Vector2 = seeds[i]
		_nodes.append({
			"base": p,
			"phase": float(i) * 0.93,
			"amp": Vector2(0.014 + float(i % 3) * 0.004, 0.012 + float((i + 1) % 3) * 0.004),
			"spd": 0.45 + float(i % 4) * 0.12,
			"accent": (i % 4 == 0),
		})


func _make_label(fs: int, bold: bool, mono: bool) -> Label:
	var l := Label.new()
	if mono:
		l.add_theme_font_override("font", RixofUI.mono_bold_font() if bold else RixofUI.mono_font())
	else:
		l.add_theme_font_override("font", RixofUI.ui_bold_font() if bold else RixofUI.ui_font())
	l.add_theme_font_size_override("font_size", fs)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.clip_text = true
	l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	add_child(l)
	return l


func _apply_theme_colors() -> void:
	if _eyebrow == null:
		return
	var bg := RixofUI.COL_GRAPHITE.darkened(0.35)
	_shade.color = Color(bg.r, bg.g, bg.b, 0.76 if _bg.texture != null else 0.96)
	_eyebrow.text = Loc.t("LOADING MAP", "ЗАГРУЗКА КАРТЫ")
	_eyebrow.add_theme_color_override("font_color", RixofUI.accent_text())
	_title.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	_stage.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	_pct.add_theme_color_override("font_color", RixofUI.accent_text())


func begin(title: String, preview: Texture2D) -> void:
	_title.text = title
	_stage.text = Loc.t("Preparing terrain...", "Подготовка карты...")
	_bg.texture = preview
	_target = 0.0
	_shown = 0.0
	_elapsed = 0.0
	_apply_theme_colors()
	visible = true
	set_process(true)
	_layout()
	_fx.queue_redraw()


func set_progress(frac: float, stage: String = "") -> void:
	_target = clampf(maxf(_target, frac), 0.0, 1.0)
	if not stage.is_empty():
		_stage.text = stage


func finish() -> void:
	visible = false
	set_process(false)
	_bg.texture = null


func shown_fraction() -> float:
	return _shown


func _process(delta: float) -> void:
	# Ease toward the target; never sit visibly "done" before the loader says so.
	_shown = minf(_target, _shown + maxf(0.6 * delta, (_target - _shown) * minf(1.0, delta * 9.0)))
	_spin = fmod(_spin + delta * TAU * 0.95, TAU)
	_elapsed += delta
	_pct.text = "%d%%" % int(round(_shown * 100.0))
	_fx.queue_redraw()


func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED:
		_layout()


func _card_rect() -> Rect2:
	var w := clampf(size.x * 0.66, 300.0, 740.0)
	var h := 162.0
	var x := (size.x - w) * 0.5
	var y := clampf(size.y * 0.58 - h * 0.5, 48.0, maxf(48.0, size.y - h - 48.0))
	return Rect2(Vector2(x, y), Vector2(w, h))


func _bar_rect() -> Rect2:
	var c := _card_rect()
	return Rect2(Vector2(c.position.x + 28.0, c.end.y - 34.0), Vector2(c.size.x - 56.0, 10.0))


func _layout() -> void:
	if _title == null:
		return
	var c := _card_rect()
	var b := _bar_rect()
	var pad_x := c.position.x + 28.0
	var inner_w := c.size.x - 56.0

	_eyebrow.position = Vector2(pad_x, c.position.y + 22.0)
	_eyebrow.size = Vector2(inner_w - 56.0, 18.0)

	_title.position = Vector2(pad_x, c.position.y + 42.0)
	_title.size = Vector2(inner_w - 60.0, 44.0)

	_stage.position = Vector2(pad_x, b.position.y - 28.0)
	_stage.size = Vector2(inner_w - 72.0, 22.0)

	_pct.position = Vector2(b.end.x - 72.0, b.position.y - 29.0)
	_pct.size = Vector2(72.0, 24.0)


func _draw_fx() -> void:
	var sz := _fx.size
	if sz.x < 10.0 or sz.y < 10.0:
		return

	# 1. Subtle animated Rixof node-and-beam constellation in background
	var pts: Array[Vector2] = []
	for nd in _nodes:
		var base: Vector2 = nd["base"]
		var amp: Vector2 = nd["amp"]
		var ph: float = float(nd["phase"]) + _elapsed * float(nd["spd"])
		var p := Vector2(
			(base.x + sin(ph) * amp.x) * sz.x,
			(base.y + cos(ph * 0.85) * amp.y) * sz.y
		)
		pts.append(p)

	var max_d := minf(sz.x, sz.y) * 0.42
	var line_col := Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.09)
	for i in range(pts.size()):
		for j in range(i + 1, pts.size()):
			var d := pts[i].distance_to(pts[j])
			if d < max_d:
				var a := (1.0 - d / max_d) * 0.14
				_fx.draw_line(pts[i], pts[j], Color(line_col.r, line_col.g, line_col.b, a), 1.2, true)
	for i in range(pts.size()):
		var is_acc := bool(_nodes[i]["accent"])
		var col := RixofUI.accent(0.45) if is_acc else Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.24)
		_fx.draw_circle(pts[i], 3.2 if is_acc else 2.2, col)

	# 2. Matte Rounded Velora Card (zero sharp borders!)
	var card := _card_rect()
	var b := _bar_rect()
	_fx.draw_style_box(RixofUI.box(RixofUI.graphite(0.95), 24, 0, 0, 0, 0), card)

	# Subtle top-left accent indicator bar inside card
	var tag_bar := Rect2(card.position.x + 28.0, card.position.y + 15.0, 28.0, 3.0)
	_fx.draw_style_box(RixofUI.box(RixofUI.COL_ACCENT, 2, 0, 0, 0, 0), tag_bar)

	# 3. Rounded Capsule Progress Track + Fill with smooth sheen
	_fx.draw_style_box(RixofUI.box(RixofUI.card(0.98), 5, 0, 0, 0, 0), b)
	var fw := b.size.x * _shown
	if fw > 4.0:
		var fill_r := Rect2(b.position, Vector2(fw, b.size.y))
		_fx.draw_style_box(RixofUI.box(RixofUI.COL_ACCENT, 5, 0, 0, 0, 0), fill_r)
		var sx := fmod(_spin / TAU * b.size.x * 1.45, b.size.x + 90.0) - 45.0
		if sx < fw:
			var x0 := maxf(b.position.x + 2.0, b.position.x + sx - 28.0)
			var x1 := minf(b.position.x + fw - 2.0, b.position.x + sx + 28.0)
			if x1 > x0 + 2.0:
				_fx.draw_style_box(RixofUI.box(Color(1.0, 1.0, 1.0, 0.24), 4, 0, 0, 0, 0), Rect2(Vector2(x0, b.position.y), Vector2(x1 - x0, b.size.y)))

	# 4. Crisp Minimalist Rotating Arc Spinner (top-right inside card)
	var sc := Vector2(card.end.x - 46.0, card.position.y + 52.0)
	var sr := 18.0
	_fx.draw_arc(sc, sr, 0.0, TAU, 40, Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.10), 4.0, true)
	_fx.draw_arc(sc, sr, _spin, _spin + PI * 0.72, 24, RixofUI.COL_ACCENT, 4.0, true)
	_fx.draw_circle(sc + Vector2.from_angle(_spin + PI * 0.72) * sr, 2.2, RixofUI.accent_text())
