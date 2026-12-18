extends Control
class_name LoadingScreen
## Full-screen map loading overlay: the map's preview (dimmed) behind its name, the current
## stage, an orange progress bar and a spinning tyre-tread ring. Loading code calls
## set_progress(); the bar eases toward the target so short stages don't jump.
## It blocks all input underneath while visible.

const ACCENT := Color(0.96, 0.55, 0.12)
const PANEL := Color(0.06, 0.07, 0.09, 0.82)

var _bg: TextureRect
var _shade: ColorRect
var _fx: Control   # panel, bar and spinner (drawn above the preview + shade, below the labels)
var _title: Label
var _stage: Label
var _pct: Label
var _target := 0.0
var _shown := 0.0
var _spin := 0.0


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	visible = false
	set_process(false)
	_bg = TextureRect.new()
	_bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_bg.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_bg.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_bg)
	_shade = ColorRect.new()
	_shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_shade.color = Color(0.03, 0.035, 0.045, 0.72)
	_shade.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_shade)
	_fx = Control.new()
	_fx.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_fx.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_fx.draw.connect(_draw_fx)
	add_child(_fx)
	_title = _make_label(34)
	_stage = _make_label(16)
	_stage.modulate = Color(1, 1, 1, 0.78)
	_pct = _make_label(16)
	_pct.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_pct.add_theme_color_override("font_color", ACCENT)


func _make_label(fs: int) -> Label:
	var l := Label.new()
	l.add_theme_font_size_override("font_size", fs)
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.6))
	l.add_theme_constant_override("outline_size", 4)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.clip_text = true
	l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	add_child(l)
	return l


func begin(title: String, preview: Texture2D) -> void:
	_title.text = title
	_stage.text = ""
	_bg.texture = preview
	_target = 0.0
	_shown = 0.0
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
	_spin = fmod(_spin + delta * TAU * 0.9, TAU)
	_pct.text = "%d%%" % int(round(_shown * 100.0))
	_fx.queue_redraw()


func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED:
		_layout()


func _bar_rect() -> Rect2:
	var w := clampf(size.x * 0.56, 260.0, 760.0)
	return Rect2(Vector2((size.x - w) * 0.5, size.y * 0.62), Vector2(w, 8.0))


func _layout() -> void:
	if _title == null:
		return
	var b := _bar_rect()
	_title.position = Vector2(b.position.x, b.position.y - 118.0)
	_title.size = Vector2(b.size.x - 56.0, 46.0)
	_stage.position = Vector2(b.position.x, b.position.y - 34.0)
	_stage.size = Vector2(b.size.x - 70.0, 24.0)
	_pct.position = Vector2(b.end.x - 70.0, b.position.y - 34.0)
	_pct.size = Vector2(70.0, 24.0)


func _draw_fx() -> void:
	var b := _bar_rect()
	# Panel behind text + bar
	var panel := Rect2(b.position - Vector2(28.0, 140.0), b.size + Vector2(56.0, 172.0))
	_fx.draw_rect(panel, PANEL)
	_fx.draw_rect(Rect2(panel.position, Vector2(panel.size.x, 3.0)), ACCENT)
	# Bar track + fill with a moving stripe sheen
	_fx.draw_rect(b, Color(1, 1, 1, 0.10))
	var fw := b.size.x * _shown
	if fw > 0.5:
		_fx.draw_rect(Rect2(b.position, Vector2(fw, b.size.y)), ACCENT)
		var sx := fmod(_spin / TAU * b.size.x * 1.6, b.size.x + 80.0) - 40.0
		if sx < fw:
			var x0 := maxf(b.position.x, b.position.x + sx - 30.0)
			var x1 := minf(b.position.x + fw, b.position.x + sx + 30.0)
			if x1 > x0:
				_fx.draw_rect(Rect2(Vector2(x0, b.position.y), Vector2(x1 - x0, b.size.y)), Color(1, 1, 1, 0.22))
	# Spinning tread ring right of the title
	var c := Vector2(b.end.x - 22.0, b.position.y - 95.0)
	var r := 20.0
	_fx.draw_arc(c, r, 0.0, TAU, 40, Color(1, 1, 1, 0.12), 6.0, true)
	for i in 8:
		var a := _spin + i * TAU / 8.0
		var alpha := 0.25 + 0.75 * float(i) / 7.0
		_fx.draw_line(c + Vector2.from_angle(a) * (r - 5.0), c + Vector2.from_angle(a) * (r + 3.0), Color(ACCENT, alpha), 4.0, true)
