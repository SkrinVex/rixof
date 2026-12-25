extends SceneTree
## Draws godot_project/assets/effects/water_spray.png, four pictures for WaterSpray.gd:
##   godot4 --headless --path godot_project -s ../tools/effects/make_water_spray.gd
## Red: how thick the water is there; the shader lets go of the thin places first. Green: how much light it catches.
## Top: two sheets of water (flying upwards). Bottom left: a handful of drops. Bottom right: mist.

const CELL := 256
var thick := PackedFloat32Array()
var shine := PackedFloat32Array()
var dice := RandomNumberGenerator.new()


func _initialize() -> void:
	dice.seed = 77
	var img := Image.create(CELL * 2, CELL * 2, false, Image.FORMAT_RGB8)
	for cell in 4:
		thick.resize(CELL * CELL)
		shine.resize(CELL * CELL)
		thick.fill(0.0)
		shine.fill(0.0)
		if cell < 2:
			_sheet()
		elif cell == 2:
			_drops()
		else:
			_mist()
		for y in CELL:
			for x in CELL:
				# Nothing may touch the border: the next picture begins there.
				var edge := smoothstep(0.0, 14.0, minf(minf(x, y), CELL - 1.0 - maxf(x, y)))
				var t := 1.0 - exp(-thick[y * CELL + x] * edge)
				img.set_pixel((cell & 1) * CELL + x, (cell >> 1) * CELL + y, Color(t, clampf(shine[y * CELL + x] / maxf(thick[y * CELL + x], 0.02), 0.0, 1.0), 0.0))
	img.save_png("res://assets/effects/water_spray.png")
	quit()


## One soft blot, longer along `way`.
func _blot(at: Vector2, way: Vector2, wide: float, long: float, much: float, light: float) -> void:
	var r := int(ceilf(maxf(wide, long) * 2.2))
	var side := way.orthogonal()
	for y in range(maxi(0, int(at.y) - r), mini(CELL, int(at.y) + r + 1)):
		for x in range(maxi(0, int(at.x) - r), mini(CELL, int(at.x) + r + 1)):
			var d := Vector2(x, y) - at
			var u := d.dot(side) / wide
			var v := d.dot(way) / long
			var q := u * u + v * v
			if q < 4.5:
				var a := much * exp(-q)
				thick[y * CELL + x] += a
				# The upper left of every drop catches the sky.
				shine[y * CELL + x] += a * clampf(light + 0.45 * (-d.x - d.y) / maxf(wide * 1.5, 1.0), 0.0, 1.0)


func _sheet() -> void:
	# Threads rise from a strip along the bottom and fan out; each is a string of blots that thins out and breaks up towards
	# its end. The strip itself is ragged and thin: that is where the sheet tears off the ground.
	for k in 84:
		var u := clampf(dice.randfn(0.0, 0.42), -1.0, 1.0)
		var foot := Vector2(CELL * (0.5 + 0.21 * u), CELL * (0.90 - 0.07 * dice.randf() - 0.05 * u * u))
		var a := u * 0.42 + dice.randfn(0.0, 0.13)
		var way := Vector2(sin(a), -cos(a))
		var reach := CELL * dice.randf_range(0.34, 0.80) * (1.0 - 0.42 * absf(u))
		var bend := dice.randfn(0.0, 0.10)
		var wide := dice.randf_range(1.4, 4.0)
		var light := dice.randf_range(0.15, 0.85)
		var s := 0.0
		while s < reach:
			var t := s / reach
			var w := way.rotated(bend * t)
			_blot(foot + w * s + way.orthogonal() * dice.randfn(0.0, 0.8 + 3.0 * t), w, wide * lerpf(1.3, 0.55, t), wide * dice.randf_range(1.6, 3.2), lerpf(0.40, 0.34, t) * smoothstep(-0.05, 0.22, t) * (1.0 if dice.randf() > 0.12 + t * 0.5 else 0.0), light)
			s += wide * lerpf(1.7, 3.4, t)
		for d in dice.randi_range(1, 5):
			_blot(foot + way.rotated(bend + dice.randfn(0.0, 0.06)) * reach * dice.randf_range(0.78, 1.14), way, dice.randf_range(0.9, 2.3), dice.randf_range(1.4, 4.2), dice.randf_range(0.6, 1.6), 0.7)
	# The thin skin of water between the threads.
	for k in 80:
		var u := dice.randf_range(-0.8, 0.8)
		var way := Vector2(sin(u * 0.42), -cos(u * 0.42))
		_blot(Vector2(CELL * (0.5 + 0.2 * u), CELL * 0.88) + way * CELL * dice.randf_range(0.10, 0.52), way, dice.randf_range(6.0, 13.0), dice.randf_range(10.0, 24.0), dice.randf_range(0.02, 0.08), 0.35)


func _drops() -> void:
	for k in 74:
		var at := Vector2(CELL * 0.5, CELL * 0.5) + Vector2(dice.randfn(0.0, 44.0), dice.randfn(0.0, 48.0))
		var r := 0.9 + 3.4 * pow(dice.randf(), 3.0)
		_blot(at, Vector2.UP.rotated(dice.randfn(0.0, 0.12)), r, r * dice.randf_range(1.2, 2.6), dice.randf_range(1.0, 2.4), 0.55)


func _mist() -> void:
	for k in 150:
		var at := Vector2(CELL * 0.5, CELL * 0.5) + Vector2(dice.randfn(0.0, 36.0), dice.randfn(0.0, 36.0))
		var r := dice.randf_range(9.0, 26.0)
		_blot(at, Vector2.UP.rotated(dice.randf() * TAU), r, r * dice.randf_range(1.0, 1.5), dice.randf_range(0.03, 0.11), dice.randf_range(0.35, 0.65))
