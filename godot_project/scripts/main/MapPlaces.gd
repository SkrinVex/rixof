extends RefCounted
## Places on a map that do something: the car wash and the lamps, from "car_wash" and "lamps" of its terrain.json.
##   "car_wash": [{"x": , "y": floor, "z": , "rot": , "half": half the length, "height": , "bays": [[z0, z1], …]}]
##       The cars stand along local x; world x = x + cos(rot) * lx - sin(rot) * lz, world z = z + sin(rot) * lx + cos(rot) * lz.
##   "lamps": [{"at": [x, y, z], "to": [x, y, z] of the other end of the tube, "tube": false = the model has one, "color": [r, g, b], "energy": , "range": }]
## The water itself is WaterSpray, so the replay shows it with everything else.

const WASH_TIME := 11.0          # s; the dirt is off after some six
const NOZZLE := 7.0              # m/s

var main: Node
var washing := 0.0               # s left
var _washes: Array = []
var _lamps: Array[Dictionary] = []
var _box: Array = []             # [wash, z0, z1] the vehicle stands in
var _panel: PanelContainer
var _label: Label
var _button: Button
var _sound: AudioStreamPlayer3D
var _owed := 0.0
var _t := 0.0
var _look_in := 0.0
var _said := ""


func _init(m: Node) -> void:
	main = m


func load_map(entry: Dictionary) -> void:
	for l in _lamps:
		for n: Node in [l.light, l.tube]:
			if is_instance_valid(n):
				n.queue_free()
	_lamps.clear()
	_stop()
	_box = []
	_washes = entry.get("car_wash", []) if entry.get("car_wash", []) is Array else []
	var list: Variant = entry.get("lamps", [])
	if not list is Array:
		return
	for d: Dictionary in list:
		var a := Vector3(d.at[0], d.at[1], d.at[2])
		var b := Vector3(d.to[0], d.to[1], d.to[2]) if d.has("to") else a + Vector3(0.05, 0.0, 0.0)
		var tone := Color(d.color[0], d.color[1], d.color[2])
		var light := OmniLight3D.new()
		light.position = (a + b) * 0.5 - Vector3(0.0, 0.12, 0.0)
		light.light_color = tone
		light.omni_range = float(d.get("range", 8.0))
		light.omni_attenuation = 1.2
		light.light_specular = 0.4
		light.shadow_enabled = false
		light.distance_fade_enabled = true
		light.distance_fade_begin = 90.0
		light.distance_fade_length = 30.0
		var tube := MeshInstance3D.new()
		var mesh := BoxMesh.new()
		mesh.size = Vector3(maxf(a.distance_to(b), 0.10), 0.05, 0.05)
		tube.mesh = mesh
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.albedo_color = tone
		tube.material_override = mat
		tube.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var way := b - a
		tube.transform = Transform3D(Basis(Vector3.UP, atan2(-way.z, way.x)), (a + b) * 0.5)
		for n: Node3D in [light, tube]:
			n.visible = false
			main.add_child(n)
		_lamps.append({"light": light, "tube": tube, "drawn": bool(d.get("tube", true)), "energy": float(d.get("energy", 1.5))})


func has_wash() -> bool:
	return not _washes.is_empty()


## Before the effects of the wheels, once a frame.
func update(delta: float) -> void:
	_look_in -= delta
	if _look_in <= 0.0:
		_look_in = 0.2
		var night := clampf(float(main._tod_weights.get("night", 0.0)) * 1.4 + float(main._tod_weights.get("dusk", 0.0)) * 0.7, 0.0, 1.0)
		for l in _lamps:
			var on: bool = night > 0.25 or main.weather.clouds() > 0.8 and main.weather.rain() > 0.6
			l.light.visible = on
			l.tube.visible = on and l.drawn
			l.light.light_energy = l.energy * maxf(night, 0.45)
		_find()
	if washing > 0.0:
		_wash(delta * main.world_rate())


func _find() -> void:
	_box = []
	if _washes.is_empty() or main.app_state != main.AppState.PLAYING or main.sim_node.get_vehicle_count() <= 0 or main.is_walking or main.photo_mode_active \
			or main.camera_mode == main.View.FREE or main.move_vehicle_mode or main.replay.active:
		_show("")
		return
	var at: Vector3 = main.sim_node.get_vehicle_position()
	for w: Dictionary in _washes:
		var p := _local(w, at)
		if absf(p.x) > float(w.half) + 0.8 or absf(p.y) > 3.5:
			continue
		for bay: Array in w.bays:
			if p.z > float(bay[0]) and p.z < float(bay[1]):
				_box = [w, float(bay[0]), float(bay[1])]
	if _box.is_empty():
		_show("")
	elif washing > 0.0:
		_show(Loc.t("WASHING…  %d%%", "МОЕМ…  %d%%") % int(100.0 * (1.0 - washing / WASH_TIME)))
	else:
		_show(Loc.t("CAR WASH", "АВТОМОЙКА"))


func _local(w: Dictionary, at: Vector3) -> Vector3:
	var d := Vector3(at.x - float(w.x), at.y - float(w.y), at.z - float(w.z))
	var c := cos(float(w.rot))
	var s := sin(float(w.rot))
	return Vector3(d.x * c + d.z * s, d.y, d.z * c - d.x * s)


func _world(w: Dictionary, p: Vector3) -> Vector3:
	return Vector3(float(w.x), float(w.y), float(w.z)) + _turn(w, p)


func _turn(w: Dictionary, v: Vector3) -> Vector3:
	var c := cos(float(w.rot))
	var s := sin(float(w.rot))
	return Vector3(v.x * c - v.z * s, v.y, v.x * s + v.z * c)


## Is there something to press?
func ready() -> bool:
	return not _box.is_empty() and washing <= 0.0


func press() -> void:
	if not ready():
		return
	if main.sim_node.get_speed_kmh() > 6.0:
		main._show_hud_toast(Loc.t("Stop inside the bay first", "Сначала остановись в боксе"))
		return
	washing = WASH_TIME
	_t = 0.0
	_look_in = 0.0
	if _sound == null:
		_sound = AudioStreamPlayer3D.new()
		_sound.stream = Weather.Sounds.stream(main, "rain", true)
		_sound.bus = "WorldEffects" if AudioServer.get_bus_index("WorldEffects") >= 0 else "Master"
		_sound.unit_size = 5.0
		_sound.max_distance = 70.0
		main.add_child(_sound)
	_sound.global_position = main.sim_node.get_vehicle_position()
	_sound.play(randf() * 3.0)


func _stop() -> void:
	washing = 0.0
	if _sound != null:
		_sound.stop()
	if main.sim_node != null and main.sim_node.get_vehicle_count() > 0:
		main.sim_node.wash_vehicle_for(main.sim_node.get_active_vehicle_index(), 0.0)


func _wash(dt: float) -> void:
	if _sound != null:
		_sound.stream_paused = dt <= 0.0
	if dt <= 0.0:
		return
	washing -= dt
	_t += dt
	if washing <= 0.0 or _box.is_empty():
		_stop()
		if _box.is_empty():
			return
		main._show_hud_toast(Loc.t("The car is clean", "Машина чистая"))
		_look_in = 0.0
		return
	if _sound != null:
		_sound.volume_db = linear_to_db(clampf(minf(_t * 2.0, washing * 2.0), 0.01, 1.0) * 1.1)
		_sound.pitch_scale = 1.22 + 0.05 * sin(_t * 1.7)
	main.sim_node.wash_vehicle_for(main.sim_node.get_active_vehicle_index(), 0.25)
	_jets(dt)


## Four lances on the walls go to and fro along the car and one arch passes over it.
func _jets(dt: float) -> void:
	var spray: WaterSpray = main.tire_effects.spray
	if spray.quality <= 0:
		return
	var w: Dictionary = _box[0]
	var car := _local(w, main.sim_node.get_vehicle_position())
	var share: float = WaterSpray.SHARE_BY_Q[spray.quality]
	var tint := Color(0.90, 0.93, 0.96)
	_owed = minf(_owed + dt * 330.0 * share, 30.0)
	while _owed >= 1.0:
		_owed -= 1.0
		var k := randi() % 5
		var phase := _t * 1.15 + k * 1.9
		var x := clampf(car.x + sin(phase) * 2.3, -float(w.half), float(w.half))
		var side := -1.0 if k & 1 == 0 else 1.0
		var wall: float = _box[1] + 0.25 if side < 0.0 else _box[2] - 0.25
		var gap := absf(wall - car.z) - 0.85          # to the side of the car
		var from := Vector3(x, randf_range(0.5, 1.5), wall)
		var way := Vector3(randf_range(-0.16, 0.16), randf_range(-0.10, 0.12), -side)
		if k == 4:
			from = Vector3(x, float(w.height) - 0.25, car.z + randf_range(-0.7, 0.7))
			way = Vector3(randf_range(-0.12, 0.12), -1.0, randf_range(-0.2, 0.2))
			gap = float(w.height) - 1.7
		way = way.normalized()
		var flight := maxf(gap, 0.25) / NOZZLE
		var dice := randf()
		if dice < 0.55:
			spray.add(WaterSpray.IN_AIR + WaterSpray.SHEET, _world(w, from), _turn(w, way * NOZZLE * 1.25), flight * 1.35, 0.05, 0.46, Color(tint, 0.85), -randf() * dt)
		elif dice < 0.78:
			# What bounces off the car.
			var hit := from + way * gap
			var off := Vector3(randf_range(-1.1, 1.1), randf_range(0.5, 2.0), side * randf_range(0.4, 1.5)) if k < 4 else Vector3(randf_range(-1.4, 1.4), randf_range(0.5, 1.8), randf_range(-1.6, 1.6))
			spray.add(WaterSpray.IN_AIR + WaterSpray.DROPS, _world(w, hit), _turn(w, off), randf_range(0.3, 0.6), 0.10, 0.38, Color(tint, 0.8), -randf() * dt)
		elif dice < 0.90:
			var hit := from + way * gap
			spray.add(WaterSpray.IN_AIR + WaterSpray.MIST, _world(w, hit), _turn(w, Vector3(randf_range(-0.4, 0.4), randf_range(0.2, 0.7), side * 0.3)), randf_range(0.9, 1.6), 0.25, 1.05, Color(tint, 0.26), -randf() * dt)
		else:
			# And runs off it along the floor.
			spray.add(WaterSpray.DROPS, _world(w, Vector3(car.x + randf_range(-2.0, 2.0), 0.35, car.z + side * randf_range(0.6, 0.9))), _turn(w, Vector3(0.0, -0.2, side * randf_range(0.2, 0.8))), 0.28, 0.08, 0.22, Color(tint, 0.7), -randf() * dt)


func covers(at: Vector2) -> bool:
	return _panel != null and _panel.is_visible_in_tree() and _panel.get_global_rect().has_point(at)


func hide_prompt() -> void:
	_show("")


## The replay begins: nothing of the live world is to be heard or pressed.
func hush() -> void:
	_show("")
	if _sound != null:
		_sound.stream_paused = true


func _show(text: String) -> void:
	if text == "" and _panel == null or main.hud_root == null:
		return
	if _panel == null:
		_make_panel()
	_panel.visible = text != ""
	_button.visible = washing <= 0.0
	_button.text = Loc.t("WASH THE CAR", "ПОМЫТЬ МАШИНУ") + (" [G]" if main._is_desktop_platform() else "")
	if text != _said:
		_said = text
		_label.text = text


func _make_panel() -> void:
	_panel = PanelContainer.new()
	_panel.name = "CarWashPrompt"
	_panel.visible = false
	_panel.anchor_left = 0.5
	_panel.anchor_right = 0.5
	_panel.anchor_top = 1.0
	_panel.anchor_bottom = 1.0
	_panel.offset_left = -190.0
	_panel.offset_right = 190.0
	_panel.offset_top = -232.0
	_panel.offset_bottom = -178.0
	main._style_panel(_panel, Color(0.07, 0.09, 0.13, 0.94), Color(0.24, 0.30, 0.38, 0.72), 12, 14, 8, 1)
	main.hud_root.add_child(_panel)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	_panel.add_child(row)
	_label = Label.new()
	_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_label.add_theme_font_size_override("font_size", 13)
	_label.add_theme_color_override("font_color", Color(0.92, 0.95, 0.99))
	row.add_child(_label)
	_button = Button.new()
	_button.name = "BtnCarWash"
	_button.focus_mode = Control.FOCUS_NONE
	_button.custom_minimum_size = Vector2(170, 38)
	_button.add_theme_font_size_override("font_size", 12)
	main._style_button(_button, Color(0.92, 0.40, 0.12, 0.96), Color(1.0, 0.49, 0.19, 1.0), 8, 10, 4)
	_button.pressed.connect(press)
	row.add_child(_button)
