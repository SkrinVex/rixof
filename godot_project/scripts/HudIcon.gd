extends Control

@export var icon_type: String = ""
@export var icon_color: Color = Color(0.95, 0.97, 1.0, 0.96)
@export var stroke_width: float = 2.2

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE

func _draw() -> void:
	var c := size * 0.5
	var col := icon_color
	var sw := stroke_width

	match icon_type:
		"radial":
			# BeamNG-style segmented radial ring icon (pure vector, zero emoji)
			var r_out := 8.2
			var r_in := 3.2
			draw_arc(c, r_out, 0.0, TAU, 24, col, sw, true)
			draw_arc(c, r_in, 0.0, TAU, 16, col, sw * 0.9, true)
			for k in range(4):
				var ang := deg_to_rad(45.0 + float(k) * 90.0)
				draw_line(c + Vector2(cos(ang), sin(ang)) * r_in, c + Vector2(cos(ang), sin(ang)) * r_out, col, sw * 0.85, true)
		"lights":
			# Headlight D-shaped housing + 3 low-beam rays (pure vector, zero emoji)
			var r := 6.5
			var cx := c.x + 2.5
			draw_arc(Vector2(cx, c.y), r, -PI * 0.5, PI * 0.5, 14, col, sw, true)
			draw_line(Vector2(cx, c.y - r), Vector2(cx - 2.0, c.y - r), col, sw, true)
			draw_line(Vector2(cx, c.y + r), Vector2(cx - 2.0, c.y + r), col, sw, true)
			draw_line(Vector2(cx - 2.0, c.y - r), Vector2(cx - 2.0, c.y + r), col, sw, true)
			# Three crisp angled headlight beam rays to the left
			draw_line(Vector2(cx - 5.5, c.y - 4.5), Vector2(cx - 11.5, c.y - 2.5), col, sw * 0.9, true)
			draw_line(Vector2(cx - 5.5, c.y), Vector2(cx - 11.5, c.y + 2.0), col, sw * 0.9, true)
			draw_line(Vector2(cx - 5.5, c.y + 4.5), Vector2(cx - 11.5, c.y + 6.5), col, sw * 0.9, true)
		"reset":
			# Circular reset arrow
			var r := 7.0
			draw_arc(c, r, deg_to_rad(-45.0), deg_to_rad(250.0), 20, col, sw, true)
			var tip := c + Vector2(cos(deg_to_rad(-45.0)), sin(deg_to_rad(-45.0))) * r
			draw_line(tip, tip + Vector2(-4.5, -1.0), col, sw, true)
			draw_line(tip, tip + Vector2(0.8, -5.0), col, sw, true)
		"pause":
			# Two vertical rounded bars
			var bw := 3.4
			var bh := 13.0
			draw_rect(Rect2(c.x - 5.2, c.y - bh * 0.5, bw, bh), col, true)
			draw_rect(Rect2(c.x + 1.8, c.y - bh * 0.5, bw, bh), col, true)
		"menu":
			# Three horizontal hamburger lines
			var w := 14.0
			for dy in [-4.8, 0.0, 4.8]:
				draw_line(Vector2(c.x - w * 0.5, c.y + dy), Vector2(c.x + w * 0.5, c.y + dy), col, sw, true)
		"left":
			# Crisp left steering chevron
			var s := 11.0
			var pts := PackedVector2Array([
				Vector2(c.x + s * 0.45, c.y - s),
				Vector2(c.x - s * 0.55, c.y),
				Vector2(c.x + s * 0.45, c.y + s),
			])
			draw_polyline(pts, col, 3.6, true)
		"right":
			# Crisp right steering chevron
			var s := 11.0
			var pts := PackedVector2Array([
				Vector2(c.x - s * 0.45, c.y - s),
				Vector2(c.x + s * 0.55, c.y),
				Vector2(c.x - s * 0.45, c.y + s),
			])
			draw_polyline(pts, col, 3.6, true)
		"signals":
			# Opposing left/right turn signal arrows (pure vector)
			var lpts := PackedVector2Array([Vector2(c.x - 10, c.y), Vector2(c.x - 4, c.y - 5), Vector2(c.x - 4, c.y + 5), Vector2(c.x - 10, c.y)])
			var rpts := PackedVector2Array([Vector2(c.x + 10, c.y), Vector2(c.x + 4, c.y - 5), Vector2(c.x + 4, c.y + 5), Vector2(c.x + 10, c.y)])
			draw_polyline(lpts, col, 1.9, true)
			draw_polyline(rpts, col, 1.9, true)
		"sig_left":
			var pts := PackedVector2Array([
				c + Vector2(-9, 0), c + Vector2(-1, -7), c + Vector2(-1, -3),
				c + Vector2(9, -3), c + Vector2(9, 3), c + Vector2(-1, 3),
				c + Vector2(-1, 7), c + Vector2(-9, 0)
			])
			draw_polyline(pts, col, 2.0, true)
		"sig_right":
			var pts := PackedVector2Array([
				c + Vector2(9, 0), c + Vector2(1, -7), c + Vector2(1, -3),
				c + Vector2(-9, -3), c + Vector2(-9, 3), c + Vector2(1, 3),
				c + Vector2(1, 7), c + Vector2(9, 0)
			])
			draw_polyline(pts, col, 2.0, true)
		"sig_hazard":
			var t_out := PackedVector2Array([c + Vector2(0, -8.5), c + Vector2(9, 7), c + Vector2(-9, 7), c + Vector2(0, -8.5)])
			var t_in := PackedVector2Array([c + Vector2(0, -3.5), c + Vector2(4.5, 4.2), c + Vector2(-4.5, 4.2), c + Vector2(0, -3.5)])
			draw_polyline(t_out, col, 2.0, true)
			draw_polyline(t_in, col, 1.4, true)
		"handbrake":
			# Authentic ISO automotive parking brake symbol: ( (P) ) — pure vector, zero text label!
			var r_in := 11.0
			var r_shoe := 15.5
			draw_arc(c, r_in, 0.0, TAU, 28, col, 2.1, true)
			# Left & right brake shoe arcs
			draw_arc(c, r_shoe, deg_to_rad(138.0), deg_to_rad(222.0), 14, col, 2.4, true)
			draw_arc(c, r_shoe, deg_to_rad(-42.0), deg_to_rad(42.0), 14, col, 2.4, true)
			# Crisp geometric 'P' inside circle
			var px := c.x - 3.6
			draw_line(Vector2(px, c.y + 5.8), Vector2(px, c.y - 5.8), col, 2.2, true)
			draw_line(Vector2(px, c.y - 5.8), Vector2(px + 4.4, c.y - 5.8), col, 2.2, true)
			draw_line(Vector2(px, c.y + 0.4), Vector2(px + 4.4, c.y + 0.4), col, 2.2, true)
			draw_arc(Vector2(px + 4.2, c.y - 2.7), 3.1, -PI * 0.5, PI * 0.5, 12, col, 2.2, true)
