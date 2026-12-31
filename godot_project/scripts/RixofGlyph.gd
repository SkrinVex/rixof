extends Control
## Thin, fixed-size pictograms for the pause menu and the world library.
var kind: String
var ink: Color


static func attach(parent: Control, shape: String, tint := RixofUI.COL_TEXT, inset := 14) -> Control:
	var glyph := new()
	glyph.name = "Glyph"
	glyph.kind = shape
	glyph.ink = tint
	glyph.mouse_filter = MOUSE_FILTER_IGNORE
	parent.add_child(glyph)
	glyph.set_anchors_preset(PRESET_CENTER_LEFT)
	glyph.offset_left = inset
	glyph.offset_right = inset + 24
	glyph.offset_top = -12
	glyph.offset_bottom = 12
	return glyph


func _line(points: Array) -> void:
	draw_polyline(PackedVector2Array(points), ink, 1.8, true)


func _draw() -> void:
	var c := Vector2(12, 12)
	match kind:
		"pause":
			for x in [5, 14]:
				draw_rect(Rect2(x, 3, 5, 18), ink)
		"camera":
			_line([Vector2(2, 7), Vector2(15, 7), Vector2(15, 18), Vector2(2, 18), Vector2(2, 7)])
			draw_colored_polygon(PackedVector2Array([Vector2(16, 12.5), Vector2(22, 8), Vector2(22, 17)]), ink)
		"belt", "belt_off":
			draw_circle(Vector2(12, 5), 3.2, ink, true, -1, true)
			_line([Vector2(5, 21), Vector2(5, 13), Vector2(8, 10), Vector2(16, 10), Vector2(19, 13), Vector2(19, 21)])
			if kind == "belt":
				draw_line(Vector2(8, 10.5), Vector2(17.5, 20), ink, 3.0, true)
			else:
				draw_line(Vector2(2.5, 21.5), Vector2(21.5, 2.5), ink, 2.2, true)
		"helmet":
			draw_arc(Vector2(12, 12), 9, -PI, -0.05, 26, ink, 1.8, true)
			_line([Vector2(3, 12), Vector2(3.6, 17), Vector2(7, 20.5), Vector2(11, 20.5), Vector2(11, 16.5)])
			_line([Vector2(21, 11.5), Vector2(11, 11.5), Vector2(9.5, 14), Vector2(11, 16.5), Vector2(20.4, 16.5), Vector2(21, 11.5)])
		"play":
			draw_colored_polygon(PackedVector2Array([Vector2(6, 3), Vector2(20, 12), Vector2(6, 21)]), ink)
		"record":
			draw_arc(c, 9, 0, TAU, 40, ink, 1.6, true)
			if get_parent().button_pressed:
				draw_circle(c, 5.2, ink, true, -1, true)
		"replay", "reset":
			draw_arc(c, 9, -2.35, 3.75, 38, ink, 1.8, true)
			_line([Vector2(5, 1), Vector2(5, 6), Vector2(10, 6)])
			if kind == "replay":
				draw_colored_polygon(PackedVector2Array([Vector2(10, 8), Vector2(16, 12), Vector2(10, 16)]), ink)
		"save":
			_line([Vector2(3, 3), Vector2(17, 3), Vector2(21, 7), Vector2(21, 21), Vector2(3, 21), Vector2(3, 3)])
			_line([Vector2(7, 3), Vector2(7, 9), Vector2(16, 9), Vector2(16, 3)])
			draw_rect(Rect2(7, 14, 10, 7), ink, false, 1.8)
		"car":
			_line([Vector2(3, 18), Vector2(3, 12), Vector2(7, 6), Vector2(17, 6), Vector2(21, 12), Vector2(21, 18), Vector2(3, 18)])
			draw_line(Vector2(3, 11), Vector2(21, 11), ink, 1.8)
			for x in [6, 18]:
				draw_circle(Vector2(x, 14.5), 1.25, ink)
				draw_rect(Rect2(x - 1.5, 18, 3, 3), ink)
		"map":
			_line([Vector2(3, 6), Vector2(9, 3), Vector2(15, 6), Vector2(21, 3), Vector2(21, 18), Vector2(15, 21), Vector2(9, 18), Vector2(3, 21), Vector2(3, 6)])
			for x in [9, 15]:
				var y := 3 if x == 9 else 6
				draw_line(Vector2(x, y), Vector2(x, y + 15), ink, 1.6)
		"settings":
			for i in 3:
				var y := 5 + i * 7
				var x := 16 if i == 1 else 8
				draw_line(Vector2(2, y), Vector2(x - 3, y), ink, 1.8)
				draw_line(Vector2(x + 3, y), Vector2(22, y), ink, 1.8)
				draw_arc(Vector2(x, y), 2.5, 0, TAU, 16, ink, 1.8, true)
		"exit":
			_line([Vector2(10, 3), Vector2(3, 3), Vector2(3, 21), Vector2(10, 21)])
			_line([Vector2(15, 6), Vector2(21, 12), Vector2(15, 18)])
			draw_line(Vector2(8, 12), Vector2(21, 12), ink, 1.8)
		"weather":
			for k in [Vector3(8, 9.5, 4.0), Vector3(13.5, 7.5, 5.2), Vector3(18, 10.5, 3.4)]:
				draw_circle(Vector2(k.x, k.y), k.z, ink, true, -1, true)
			draw_rect(Rect2(8, 9.5, 10, 4.2), ink)
			for x in [8, 13, 18]:
				draw_line(Vector2(x, 16), Vector2(x - 2, 21), ink, 1.8, true)
		"close":
			draw_line(Vector2(5, 5), Vector2(19, 19), ink, 2, true)
			draw_line(Vector2(19, 5), Vector2(5, 19), ink, 2, true)
		"trash":
			_line([Vector2(5, 7), Vector2(6, 21), Vector2(18, 21), Vector2(19, 7)])
			_line([Vector2(8, 6), Vector2(8, 3), Vector2(16, 3), Vector2(16, 6)])
			draw_line(Vector2(3, 6), Vector2(21, 6), ink, 2)
			for x in [10, 14]:
				draw_line(Vector2(x, 10), Vector2(x, 17), ink, 1.6)
