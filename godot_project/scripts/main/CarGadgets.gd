extends RefCounted
## Cabin light and parking sensors, for vehicles whose .truck file asks for them. RoR reads both lines as comments:
##   ;rixof_cabin_light [#rrggbb]
##   ;rixof_parking_sensors [front] [rear]      (both ends when none is named)
##   ;rixof_gauge_panel <material>: lamp, lamp ...      see GaugePanel.gd

enum Light { AUTO, ON, OFF }

const RANGE := 1.5          # metres the sensors see
const SOLID := 0.3          # from here on the tone is continuous
const LIGHT_LAYER := 1 << 12 # the cabin lamp lights only its own vehicle, not the road under it

var main: Node
var display: ParkingDisplay
var _specs := {}            # truck path -> {light, front, rear}
var _t := 0.0
var _scan := 0.0
var _doors := 0.0
var _dist := PackedFloat32Array()
var _engaged := false       # reverse was selected; the sensors stay on until the car drives off
var _still := 0.0
var _reverse := false
var _last_actor := -1


func _init(m: Node) -> void:
	main = m


## What this vehicle has: {light: Color or null, front: bool, rear: bool}.
func spec(ai: int) -> Dictionary:
	if ai < 0 or ai >= main.vehicle_slots.size():
		return {}
	var path := str(main.vehicle_slots[ai].get("entry", {}).get("path", ""))
	if not _specs.has(path):
		_specs[path] = parse(FileAccess.get_file_as_string(path)) if FileAccess.file_exists(path) else {}
	return _specs[path]


static func parse(truck: String) -> Dictionary:
	var out := {}
	for line in truck.split("\n"):
		var words := line.strip_edges().to_lower().replace(",", " ").split(" ", false)
		if words.is_empty():
			continue
		if words[0] == ";rixof_cabin_light":
			out["light"] = Color.from_string(words[1] if words.size() > 1 else "", Color("ffe0b0"))
		elif words[0] == ";rixof_parking_sensors":
			var both := not ("front" in words or "rear" in words)
			out["front"] = both or "front" in words
			out["rear"] = both or "rear" in words
	return out


func has_light(ai: int) -> bool:
	return spec(ai).has("light")


func has_sensors(ai: int) -> bool:
	return bool(spec(ai).get("rear", false)) or bool(spec(ai).get("front", false))


func light_mode(ai: int) -> int:
	return clampi(int(_custom(ai).get("cabin_light", Light.AUTO)), 0, 2) if has_light(ai) else int(Light.OFF)


func sensors_on(ai: int) -> bool:
	return has_sensors(ai) and bool(_custom(ai).get("parking_sensors", true))


func cycle_light(ai: int) -> void:
	if has_light(ai):
		_custom(ai)["cabin_light"] = (light_mode(ai) + 1) % 3


func toggle_sensors(ai: int) -> void:
	if has_sensors(ai):
		_custom(ai)["parking_sensors"] = not sensors_on(ai)


func _custom(ai: int) -> Dictionary:
	var slot: Dictionary = main.vehicle_slots[ai]
	if not slot.has("custom"):
		slot["custom"] = {}
	return slot["custom"]


func tick(delta: float) -> void:
	_t += delta
	var active: int = main.sim_node.get_active_vehicle_index()
	if _t >= 0.2:
		_t = 0.0
		_doors = _door_open(active)
	for i in main.vehicle_slots.size():
		if has_light(i):
			_tick_light(i, i == active, delta)
	_tick_sensors(active, delta)
	GaugePanel.tick(main, delta)
	DashScreen.tick(main, delta)


# --- cabin light ---------------------------------------------------------------------------------------------------

func _door_open(ai: int) -> float:
	var sim: Object = main.sim_node
	if sim.get_panel_open_mask_for(ai) & 12:
		return 1.0
	var open := 0.0
	for cmd in sim.get_vehicle_commands():
		var label := str(cmd.get("label", "")).to_lower()
		if label.contains("door") or label.contains("двер"):
			open = maxf(open, float(cmd.get("progress", 0.0)))
	return open


func _tick_light(ai: int, active: bool, delta: float) -> void:
	var slot: Dictionary = main.vehicle_slots[ai]
	var lamp: CabinLamp = slot.get("cabin_lamp")
	if lamp == null:
		lamp = _install(ai, slot)
		if lamp == null:
			return
	var want := false
	var has_pwr := bool(main.sim_node.get_light_state_for(ai).get("has_power", true))
	match light_mode(ai):
		Light.ON:
			want = true
		Light.AUTO:
			if active:
				# Stays lit for a moment after the last door has shut.
				lamp.hold = 2.0 if _doors > 0.06 else maxf(0.0, lamp.hold - delta)
			elif main.sim_node.get_panel_open_mask_for(ai) & 12 == 0:
				lamp.hold = maxf(0.0, lamp.hold - delta)
			want = lamp.hold > 0.0
	lamp.fade(want and has_pwr, delta)


## Puts the lamp on the ceiling in the middle of the car, a little behind the driver's eyes.
func _install(ai: int, slot: Dictionary) -> CabinLamp:
	var sim: Object = main.sim_node
	var mount: Dictionary = sim.get_cabin_mount_for(ai, Vector3.ZERO)
	if not bool(mount.get("valid", false)) or not is_instance_valid(slot.get("root")):
		return null
	var eye: Transform3D = mount.transform
	var at := Vector3((sim.get_vehicle_position_for(ai) - eye.origin).dot(eye.basis.x), 0.0, 0.05)
	if absf(at.x) > 1.3:
		at.x = 0.0
	var hit: Dictionary = sim.raycast_flexbodies_for(ai, eye * at, eye.basis.y.normalized(), 0.8, PackedInt32Array())
	at.y = float(hit.get("dist", 0.24)) - 0.012
	var lamp := CabinLamp.new()
	lamp.setup(spec(ai).light, at, LIGHT_LAYER, not hit.is_empty())
	slot.root.add_child(lamp)
	slot.prop_instances.append(lamp)
	slot["cabin_lamp"] = lamp
	# Not the paintwork: without shadows the lamp would shine on the bonnet and the outside of the doors.
	var paint: Array = slot.get("paintable_mats", [])
	for list in ["flex_instances", "prop_instances"]:
		for mi in slot.get(list, []):
			if is_instance_valid(mi) and mi.material_override not in paint:
				mi.layers |= LIGHT_LAYER
	return lamp


# --- parking sensors -----------------------------------------------------------------------------------------------

func distances() -> PackedFloat32Array:
	return _dist


func _tick_sensors(ai: int, delta: float) -> void:
	var sim: Object = main.sim_node
	if ai != _last_actor:
		_last_actor = ai
		_engaged = false
		_dist = PackedFloat32Array()
	var speed := absf(sim.get_speed_kmh())
	var reverse: bool = sim.get_current_gear() < 0
	var has_pwr := bool(sim.get_light_state_for(ai).get("has_power", false))
	var ready: bool = sensors_on(ai) and not main.is_walking and not sim.is_paused() and has_pwr
	if not ready or speed > 15.0:
		_engaged = false
	elif reverse:
		_engaged = true
	# Counted from the last movement or from selecting reverse, whichever is later.
	_still = _still + delta if speed < 0.4 and reverse == _reverse else 0.0
	_reverse = reverse
	var watch: bool = ready and (_engaged or (bool(spec(ai).front) and speed > 0.4 and speed < 10.0)) and _still < 12.0
	if not watch:
		_dist = PackedFloat32Array()
		if display != null:
			display.rest()
		return
	_scan -= delta
	if _scan <= 0.0:
		_scan = 0.07
		_dist = sim.get_parking_distances_for(ai, RANGE)
		var s := spec(ai)
		for i in _dist.size():
			if not bool(s.rear if i >= 4 else s.front):
				_dist[i] = -1.0
	if _dist.size() != 8:
		return
	var near := [INF, INF]
	for i in 8:
		if _dist[i] >= 0.0:
			near[i / 4] = minf(near[i / 4], _dist[i])
	# Driving forward past things on the side of the road should not chirp: the front alone starts nearer.
	if not _engaged and near[0] > 0.8:
		if display != null:
			display.rest()
		return
	if display == null:
		display = ParkingDisplay.new()
		main.hud_root.add_child(display)
	var rear_first: bool = near[1] <= near[0]
	var loud: float = near[1] if reverse else near[0]
	if reverse and near[0] < SOLID:
		loud = minf(near[0], near[1])
	display.show_distances(_dist, spec(ai), loud if _still < 4.0 else INF, reverse and rear_first)
	_place()


func _place() -> void:
	var gauges: Control = main.gauge_cluster
	var area: Rect2 = main.hud_root.get_global_rect()
	var k := clampf(main.ui_scale_effective, 0.8, 1.22)
	display.scale = Vector2.ONE * k
	var size := display.size * k
	var g := gauges.get_global_rect()
	var at := Vector2(area.get_center().x - size.x * 0.5, area.position.y + 64.0 * k)
	if gauges.is_visible_in_tree():
		at = Vector2(g.get_center().x - size.x * 0.5, g.position.y - size.y - 6.0)
		if at.y < area.position.y + 50.0:
			at = Vector2(g.position.x - size.x - 8.0, g.get_center().y - size.y * 0.5)
	display.global_position = at.clamp(area.position, (area.end - size).max(area.position))


class CabinLamp extends MeshInstance3D:
	var hold := 0.0
	var level := 0.0
	var lens := StandardMaterial3D.new()
	var light := OmniLight3D.new()

	func setup(color: Color, at: Vector3, layer: int, on_ceiling: bool) -> void:
		name = "CabinLamp"
		set_meta("cabin_offset", at)
		if on_ceiling:
			var box := BoxMesh.new()
			box.size = Vector3(0.13, 0.014, 0.065)
			mesh = box
		lens.albedo_color = Color(0.72, 0.71, 0.68)
		lens.roughness = 0.4
		lens.emission_enabled = true
		lens.emission = color
		lens.emission_energy_multiplier = 0.0
		material_override = lens
		cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		light.position = Vector3(0, -0.06, 0)
		light.light_color = color
		light.omni_range = 1.9
		light.omni_attenuation = 1.1
		light.light_specular = 0.25
		light.shadow_enabled = false
		light.light_cull_mask = layer
		light.visible = false
		add_child(light)

	func fade(on: bool, delta: float) -> void:
		var target := 1.0 if on else 0.0
		if is_equal_approx(level, target):
			return
		level = move_toward(level, target, delta * (6.0 if on else 1.4))
		light.visible = level > 0.01
		light.light_energy = level * 1.1
		lens.emission_energy_multiplier = level * 2.2


## Car from above with the warning zones, and the beeper.
class ParkingDisplay extends Control:
	const RATE := 22050
	const NEAR := [0.3, 0.6, 1.0, 1.5]
	const COLORS := [Color(0.95, 0.24, 0.2), Color(0.98, 0.62, 0.15), Color(0.95, 0.85, 0.25), Color(0.35, 0.85, 0.45)]

	var values := PackedFloat32Array()
	var ends := {}
	var beeps := 0            # counted for the tests
	var solid := false
	var _alive := 0.0
	var _next := 0.0
	var _loud := INF
	var _low := false
	var _shown := []
	var _player := AudioStreamPlayer.new()
	static var _tones := {}

	func _init() -> void:
		name = "ParkingDisplay"
		size = Vector2(118, 178)
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		visible = false
		_player.bus = "VehEffects" if AudioServer.get_bus_index("VehEffects") >= 0 else "Master"
		_player.volume_db = -9.0
		add_child(_player)

	func show_distances(d: PackedFloat32Array, spec: Dictionary, loud: float, low: bool) -> void:
		values = d
		ends = spec
		_loud = loud
		_low = low
		_alive = 0.25
		visible = true
		var state := []
		for v in d:
			state.append(roundi(v * 20.0))
		if state != _shown:
			_shown = state
			queue_redraw()

	func rest() -> void:
		if visible or solid:
			visible = false
			_loud = INF
			solid = false
			_player.stop()

	func _process(delta: float) -> void:
		_alive -= delta
		if _alive <= 0.0: # nobody drives it any more: a menu, a replay, another map
			rest()
			return
		_next -= delta
		if _loud <= 0.3:
			if not solid:
				solid = true
				_player.stream = _tone(_low, true)
				_player.play()
			return
		if solid:
			solid = false
			_player.stop()
		if _loud < 1.5 and _next <= 0.0:
			_next = lerpf(0.13, 0.62, (_loud - 0.3) / 1.2)
			beeps += 1
			_player.stream = _tone(_low, false)
			_player.play()

	static func _tone(low: bool, looped: bool) -> AudioStreamWAV:
		var key := int(low) * 2 + int(looped)
		if _tones.has(key):
			return _tones[key]
		var hz := 800.0 if low else 1150.0
		var n := roundi(roundf(hz * (0.4 if looped else 0.065)) / hz * RATE)
		var data := PackedByteArray()
		data.resize(n * 2)
		for i in n:
			var x := TAU * hz * i / RATE
			var s := (sin(x) + 0.25 * sin(3.0 * x)) * 0.6
			if not looped:
				s *= clampf(minf(i, n - i) / 120.0, 0.0, 1.0)
			data.encode_s16(i * 2, int(s * 30000.0))
		var w := AudioStreamWAV.new()
		w.format = AudioStreamWAV.FORMAT_16_BITS
		w.mix_rate = RATE
		w.data = data
		if looped:
			w.loop_mode = AudioStreamWAV.LOOP_FORWARD
			w.loop_end = n
		_tones[key] = w
		return w

	func _draw() -> void:
		var c := Vector2(size.x * 0.5, size.y * 0.5)
		draw_style_box(_panel(), Rect2(Vector2.ZERO, size))
		# Car from above, nose up.
		var car := Color(0.78, 0.81, 0.86)
		draw_style_box(_body(), Rect2(c - Vector2(16, 33), Vector2(32, 66)))
		draw_colored_polygon(PackedVector2Array([c + Vector2(-12, -14), c + Vector2(12, -14), c + Vector2(10, -5), c + Vector2(-10, -5)]), Color(0.12, 0.14, 0.18))
		draw_colored_polygon(PackedVector2Array([c + Vector2(-10, 17), c + Vector2(10, 17), c + Vector2(12, 24), c + Vector2(-12, 24)]), Color(0.12, 0.14, 0.18))
		for sx in [-1.0, 1.0]:
			draw_line(c + Vector2(sx * 16, -11), c + Vector2(sx * 20, -9), car, 2.0, true)
		if values.size() != 8:
			return
		var least := INF
		for i in 8:
			var rear := i >= 4
			if not bool(ends.get("rear" if rear else "front", false)):
				continue
			var v := values[i]
			if v >= 0.0:
				least = minf(least, v)
			var zone := 4
			if v >= 0.0:
				zone = 3
				while zone > 0 and v <= NEAR[zone - 1]:
					zone -= 1
			# Four arcs per sensor; the ones between the car and the obstacle light up.
			var mid := -PI * 0.5 + (float(i % 4) - 1.5) * 0.46
			if rear:
				mid = PI * 0.5 - (float(i % 4) - 1.5) * 0.46
			var hub := c + Vector2(0, 14.0 if rear else -14.0)
			for k in 4:
				var lit := v >= 0.0 and k >= zone
				var col: Color = COLORS[zone] if lit else Color(1, 1, 1, 0.10)
				draw_arc(hub, 27.0 + k * 7.0, mid - 0.2, mid + 0.2, 7, col, 5.0, true)
		if least < INF:
			var text := "STOP" if least <= 0.3 else "%.1f" % least
			var font := ThemeDB.fallback_font
			var w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_CENTER, -1, 13).x
			draw_string(font, c + Vector2(-w * 0.5, 10), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Color(0.08, 0.09, 0.11))

	static func _panel() -> StyleBoxFlat:
		var s := StyleBoxFlat.new()
		s.bg_color = Color(0.05, 0.06, 0.08, 0.66)
		s.set_corner_radius_all(14)
		return s

	static func _body() -> StyleBoxFlat:
		var s := StyleBoxFlat.new()
		s.bg_color = Color(0.78, 0.81, 0.86)
		s.set_corner_radius_all(9)
		return s
