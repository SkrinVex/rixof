extends Control

# Clean pure-vector analog thumbstick for Free Camera & Lift/Place multi-touch controls (zero colored borders!)
var stick_vec: Vector2 = Vector2.ZERO # x: -1..+1 (left/right), y: -1..+1 (down/up, +1 = forward)
var is_pressed: bool = false
var label_text: String = "MOVE"

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	if custom_minimum_size == Vector2.ZERO:
		custom_minimum_size = Vector2(204, 204)

func update_from_global_pos(gpos: Vector2) -> void:
	var rect := get_global_rect()
	var center := rect.get_center()
	var max_r := maxf(24.0, minf(rect.size.x, rect.size.y) * 0.42)
	var delta := gpos - center
	var dist := delta.length()
	if dist > max_r:
		delta = delta * (max_r / dist)
	var nx := clampf(delta.x / max_r, -1.0, 1.0)
	var ny := clampf(-delta.y / max_r, -1.0, 1.0) # +1 = push up/forward
	# Tiny deadzone for steady hold
	var v := Vector2(nx, ny)
	if v.length() < 0.08:
		v = Vector2.ZERO
	stick_vec = v
	is_pressed = true
	queue_redraw()

func release() -> void:
	if is_pressed or stick_vec != Vector2.ZERO:
		is_pressed = false
		stick_vec = Vector2.ZERO
		queue_redraw()

func _draw() -> void:
	var c := size * 0.5
	var r := minf(size.x, size.y) * 0.46
	var bg := RixofUI.graphite(0.62 if is_pressed else 0.34)
	draw_circle(c, r, bg, true, -1.0, true)

	# Subtle directional tick marks
	var tick_col := Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.30)
	draw_line(c + Vector2(0, -r + 8), c + Vector2(0, -r + 16), tick_col, 2.0, true)
	draw_line(c + Vector2(0, r - 8), c + Vector2(0, r - 16), tick_col, 2.0, true)
	draw_line(c + Vector2(-r + 8, 0), c + Vector2(-r + 16, 0), tick_col, 2.0, true)
	draw_line(c + Vector2(r - 8, 0), c + Vector2(r - 16, 0), tick_col, 2.0, true)

	# Thumb nub
	var nub_offset := Vector2(stick_vec.x, -stick_vec.y) * (r * 0.62)
	var nub_pos := c + nub_offset
	var nub_r := r * 0.34
	var nub_col := RixofUI.accent(0.86) if is_pressed else RixofUI.asphalt(0.72)
	draw_circle(nub_pos, nub_r, nub_col, true, -1.0, true)

	if not is_pressed and not label_text.is_empty():
		var font := RixofUI.mono_bold_font()
		var said: String = {"WALK": Loc.t("WALK", "ИДТИ"), "FLY": Loc.t("FLY", "ЛЕТЕТЬ"), "MOVE": Loc.t("MOVE", "ДВИГАТЬ")}.get(label_text, label_text)
		var tw := font.get_string_size(said, HORIZONTAL_ALIGNMENT_CENTER, -1, 13).x
		draw_string(font, c + Vector2(-tw * 0.5, 5.0), said, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, RixofUI.COL_TEXT)
