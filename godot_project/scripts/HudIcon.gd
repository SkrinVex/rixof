extends Control

@export var icon_type: String = ""
@export var icon_color: Color = Color(0.95, 0.97, 1.0, 0.96)
@export var stroke_width: float = 2.1

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE

func _draw() -> void:
	var c := size * 0.5
	var col := icon_color
	var sw := stroke_width

	match icon_type:
		"radial":
			# Crisp 4-segment circular radial menu wheel + center hub dot (unmistakably Radial Menu!)
			var r := 8.2
			var gap := 0.24
			for seg in 4:
				var a0 := float(seg) * PI * 0.5 - PI * 0.25 + gap
				var a1 := float(seg + 1) * PI * 0.5 - PI * 0.25 - gap
				draw_arc(c, r, a0, a1, 10, col, sw + 0.3, true)
			draw_circle(c, 2.5, col)
		"car":
			# Clean Velora-grade car silhouette
			var body := StyleBoxFlat.new()
			body.bg_color = col
			body.set_corner_radius_all(3)
			draw_style_box(body, Rect2(c.x - 11.5, c.y - 2.0, 23.0, 8.5))
			draw_colored_polygon(PackedVector2Array([
				c + Vector2(-8.8, -1.8), c + Vector2(-5.5, -8.2),
				c + Vector2(5.5, -8.2), c + Vector2(8.8, -1.8)
			]), col)
			var cut := RixofUI.COL_ACCENT if col.get_luminance() < 0.35 else RixofUI.COL_GRAPHITE
			draw_colored_polygon(PackedVector2Array([
				c + Vector2(-6.3, -1.8), c + Vector2(-4.1, -6.2),
				c + Vector2(4.1, -6.2), c + Vector2(6.3, -1.8)
			]), cut)
			for side in [-1.0, 1.0]:
				draw_circle(c + Vector2(side * 7.0, 6.6), 3.0, cut)
				draw_circle(c + Vector2(side * 7.0, 6.6), 1.8, col)
		"camera":
			var frame := StyleBoxFlat.new()
			frame.draw_center = false
			frame.set_border_width_all(2)
			frame.border_color = col
			frame.set_corner_radius_all(4)
			draw_style_box(frame, Rect2(c.x - 10.0, c.y - 5.5, 20.0, 13.5))
			draw_polyline(PackedVector2Array([c + Vector2(-5.0, -5.5), c + Vector2(-3.2, -9.0), c + Vector2(3.2, -9.0), c + Vector2(5.0, -5.5)]), col, 1.9, true)
			draw_arc(c + Vector2(0.0, 1.2), 3.5, 0.0, TAU, 18, col, 1.9, true)
		"slowmo":
			draw_arc(c + Vector2(0.0, 1.2), 8.2, 0.0, TAU, 24, col, 1.9, true)
			draw_line(c + Vector2(0.0, 1.2), c + Vector2(0.0, -3.6), col, 2.0, true)
			draw_line(c + Vector2(0.0, 1.2), c + Vector2(4.0, 2.8), col, 2.0, true)
			draw_line(c + Vector2(-3.2, -9.8), c + Vector2(3.2, -9.8), col, 2.0, true)
		"lights", "signals":
			# Clean ISO headlight D-housing + 3 crisp beam rays
			var r := 6.6
			var cx := c.x - 2.0
			draw_arc(Vector2(cx, c.y), r, -PI * 0.5, PI * 0.5, 16, col, sw, true)
			draw_line(Vector2(cx, c.y - r), Vector2(cx - 2.2, c.y - r), col, sw, true)
			draw_line(Vector2(cx, c.y + r), Vector2(cx - 2.2, c.y + r), col, sw, true)
			draw_line(Vector2(cx - 2.2, c.y - r), Vector2(cx - 2.2, c.y + r), col, sw, true)
			for yy in [-4.8, 0.0, 4.8]:
				draw_line(Vector2(cx + r + 2.4, c.y + yy), Vector2(cx + r + 7.6, c.y + yy + 1.6), col, sw * 0.9, true)
		"wipers":
			var p := c + Vector2(0.0, 7.5)
			draw_arc(p, 16.5, -2.2, -0.94, 20, col, sw, true)
			draw_polyline(PackedVector2Array([p + Vector2(-10.0, -13.5), p + Vector2(-6.0, -3.0), p + Vector2(6.0, -3.0), p + Vector2(10.0, -13.5)]), col, sw, true)
			draw_line(p, p + Vector2(-4.0, -12.0), col, sw + 0.3, true)
		"reset":
			var r := 7.6
			draw_arc(c + Vector2(0.0, 0.5), r, deg_to_rad(-50.0), deg_to_rad(235.0), 24, col, sw, true)
			var tip := c + Vector2(0.0, 0.5) + Vector2(cos(deg_to_rad(-50.0)), sin(deg_to_rad(-50.0))) * r
			draw_polyline(PackedVector2Array([tip + Vector2(-5.2, -0.5), tip + Vector2(0.6, 0.4), tip + Vector2(0.2, -5.2)]), col, sw, true)
		"pause":
			var bw := 3.6
			var bh := 14.0
			var sb := StyleBoxFlat.new()
			sb.bg_color = col
			sb.set_corner_radius_all(2)
			draw_style_box(sb, Rect2(c.x - 5.4, c.y - bh * 0.5, bw, bh))
			draw_style_box(sb, Rect2(c.x + 1.8, c.y - bh * 0.5, bw, bh))
		"menu":
			var w := 14.0
			for dy in [-5.0, 0.0, 5.0]:
				draw_line(Vector2(c.x - w * 0.5, c.y + dy), Vector2(c.x + w * 0.5, c.y + dy), col, sw, true)
		"left":
			var s := 11.0
			draw_polyline(PackedVector2Array([
				Vector2(c.x + s * 0.45, c.y - s),
				Vector2(c.x - s * 0.55, c.y),
				Vector2(c.x + s * 0.45, c.y + s),
			]), col, 3.4, true)
		"right":
			var s := 11.0
			draw_polyline(PackedVector2Array([
				Vector2(c.x - s * 0.45, c.y - s),
				Vector2(c.x + s * 0.55, c.y),
				Vector2(c.x - s * 0.45, c.y + s),
			]), col, 3.4, true)
		"sig_left":
			draw_colored_polygon(PackedVector2Array([
				c + Vector2(-9.5, 0), c + Vector2(-0.5, -7.2), c + Vector2(-0.5, -2.8),
				c + Vector2(9.0, -2.8), c + Vector2(9.0, 2.8), c + Vector2(-0.5, 2.8),
				c + Vector2(-0.5, 7.2)
			]), col)
		"sig_right":
			draw_colored_polygon(PackedVector2Array([
				c + Vector2(9.5, 0), c + Vector2(0.5, -7.2), c + Vector2(0.5, -2.8),
				c + Vector2(-9.0, -2.8), c + Vector2(-9.0, 2.8), c + Vector2(0.5, 2.8),
				c + Vector2(0.5, 7.2)
			]), col)
		"sig_hazard":
			var t_out := PackedVector2Array([c + Vector2(0, -8.8), c + Vector2(9.5, 7.2), c + Vector2(-9.5, 7.2), c + Vector2(0, -8.8)])
			var t_in := PackedVector2Array([c + Vector2(0, -3.5), c + Vector2(4.6, 4.2), c + Vector2(-4.6, 4.2), c + Vector2(0, -3.5)])
			draw_polyline(t_out, col, 2.1, true)
			draw_polyline(t_in, col, 1.5, true)
		"handbrake":
			var r_in := 10.5
			var r_shoe := 14.8
			draw_arc(c, r_in, 0.0, TAU, 28, col, 2.1, true)
			draw_arc(c, r_shoe, deg_to_rad(138.0), deg_to_rad(222.0), 14, col, 2.4, true)
			draw_arc(c, r_shoe, deg_to_rad(-42.0), deg_to_rad(42.0), 14, col, 2.4, true)
			var px := c.x - 3.4
			draw_line(Vector2(px, c.y + 5.5), Vector2(px, c.y - 5.5), col, 2.2, true)
			draw_line(Vector2(px, c.y - 5.5), Vector2(px + 4.2, c.y - 5.5), col, 2.2, true)
			draw_line(Vector2(px, c.y + 0.4), Vector2(px + 4.2, c.y + 0.4), col, 2.2, true)
			draw_arc(Vector2(px + 4.0, c.y - 2.6), 3.0, -PI * 0.5, PI * 0.5, 12, col, 2.2, true)
