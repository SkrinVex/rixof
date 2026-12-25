class_name WiperButton
extends Button
## The buttons for wipers and washer beside those of the lights: the usual symbol, and how the wipers are set.
## The washer sprays as long as its button is held.

var main: Node
var washer := false
var level := 0:                  # 0 off, 1 with pauses, 2 slow, 3 fast; of the washer 1 = sprays
	set(v):
		if level != v:
			level = v
			queue_redraw()


func _init(m: Node, wash: bool) -> void:
	main = m
	washer = wash
	name = "BtnWasher" if wash else "BtnWipers"
	custom_minimum_size = Vector2(56, 44)
	if wash:
		button_down.connect(func() -> void: main.wash_windscreen(0.9))
	else:
		pressed.connect(func() -> void: main.switch_wipers())


func _process(_delta: float) -> void:
	if washer and button_pressed and is_visible_in_tree():
		main.wash_windscreen(0.3)


func _draw() -> void:
	var ink := RixofUI.COL_TEXT_DARK if level > 0 else Color(0.94, 0.97, 1.0)
	symbol(self, size * 0.5 - Vector2(0, 0 if washer else 5), ink, 1.8, washer)
	if washer:
		return
	# Three marks for the three speeds, the first one broken: strokes with pauses.
	for k in 3:
		var at := Vector2(size.x * 0.5 + (k - 1) * 13.0, size.y - 8.0)
		var c := ink if level == k + 1 else Color(ink, 0.32)
		if k == 0:
			for d: float in [-4.0, 1.5]:
				draw_line(at + Vector2(d, 0), at + Vector2(d + 2.5, 0), c, 2.6)
		else:
			draw_line(at - Vector2(4.5, 0), at + Vector2(4.5, 0), c, 2.6 if k == 1 else 4.4)


## The pane with a blade on it, or with a jet. Also drawn by the radial menu.
static func symbol(on: CanvasItem, p: Vector2, col: Color, width: float, wash: bool) -> void:
	var pane := PackedVector2Array()
	for k in 9:
		var a := deg_to_rad(205.0 + 16.25 * k)
		pane.append(p + Vector2(cos(a) * 11.0, sin(a) * 9.0 + 2.5))
	for k in 9:
		var a := deg_to_rad(335.0 - 16.25 * k)
		pane.append(p + Vector2(cos(a) * 5.4, sin(a) * 3.8 + 8.0))
	pane.append(pane[0])
	on.draw_polyline(pane, col, width, true)
	if not wash:
		on.draw_line(p + Vector2(0.0, 9.0), p + Vector2(4.6, -4.4), col, width + 0.4, true)
		on.draw_circle(p + Vector2(0.0, 9.0), 1.7, col)
		return
	on.draw_line(p + Vector2(0.0, 9.5), p + Vector2(0.0, -2.0), col, width, true)
	for d: float in [-1.0, 1.0]:
		on.draw_arc(p + Vector2(d * 3.6, -2.0), 3.6, PI if d > 0.0 else PI * 1.5, PI * 1.5 if d > 0.0 else TAU, 8, col, width, true)
		on.draw_circle(p + Vector2(d * 5.0, -1.5), 1.2, col)
