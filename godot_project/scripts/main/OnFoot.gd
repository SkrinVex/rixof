extends RefCounted
## The player outside the car: his figure in the skin and the gear of the driver, and the two views of it (from behind, from the eyes).
## Where he goes is decided by Main._step_walk_mode, how he moves by WalkerRig.

const RIG := preload("res://scripts/WalkerRig.gd")
const SPEED_WALK := 2.6
const SPEED_RUN := 6.8
const DIST := Vector2(1.3, 9.0)

var main: Main
var body: Node3D = null            # WalkerRig
var third := true                  # seen from behind
var dist := 3.4
var _shown_dist := 3.4


func _init(m: Node) -> void:
	main = m


## The driver of the vehicle the player left, also when nobody is drawn at its wheel.
func skin_id() -> String:
	var occ = main.occupants
	return occ.skin(occ.skin_of(main.sim_node.get_active_vehicle_index(), 0)).id


func enter() -> void:
	third = not main._pre_walk_camera_mode in [Main.View.COCKPIT, Main.View.DUMMY, Main.View.ITEM]
	_shown_dist = 0.6
	_dress()
	main._refresh_settings_labels()


func leave() -> void:
	if is_instance_valid(body):
		body.queue_free()
	body = null


static func make(skin: Dictionary, parent: Node, camera: Camera3D, sim: Object) -> Node3D:
	var b := RIG.new()
	b.skin = skin
	b.skin_id = skin.id
	b.view_camera = camera
	b.ground = func(x: float, z: float, max_y: float = 1000.0) -> float:
		return NAN if sim.is_step_running() else float(sim.get_surface_height_at(x, z, max_y))      # never wait for the physics
	parent.add_child(b)
	return b


func _dress() -> void:
	var id := skin_id()
	if not is_instance_valid(body) or body.get_meta("wanted", "") != id:
		_make_body(id)
	main.occupants.dress(body, main.occupants.gear_of(main.sim_node.get_active_vehicle_index(), 0))


func _make_body(id: String) -> void:
	leave()
	body = make(main.occupants.skin(id), main, main.camera, main.sim_node)
	if not body.has_model():
		body.free()
		body = make(main.occupants.skin(main.occupants.DUMMY), main, main.camera, main.sim_node)
	body.name = "OnFoot"
	body.set_meta("wanted", id)


func tick(dt: float) -> void:
	_dress()
	body.visible = true
	body.first_person = not third
	body.set_head_visible(third)
	body.step(dt, main.walk_pos, main.walk_yaw, main.walk_vel, main.walk_grounded)


func hide() -> void:
	if is_instance_valid(body):
		body.visible = false


func eye() -> Vector3:
	return body.eye_point() if is_instance_valid(body) else main.walk_pos + Vector3.UP * 1.64


func toggle_view() -> void:
	set_third(not third)


func set_third(on: bool) -> void:
	third = on
	_shown_dist = 0.6
	main.walk_pitch = clampf(main.walk_pitch, -0.9, 0.5)
	main._refresh_settings_labels()


## On the button of the touch controls: what is on now.
func view_label() -> String:
	return Loc.t("VIEW: BEHIND", "ВИД: 3-Е ЛИЦО") if third else Loc.t("VIEW: EYES", "ВИД: 1-Е ЛИЦО")


func views() -> Array:
	return [
		{"text": Loc.t("From behind", "От третьего лица"), "on": third, "do": set_third.bind(true)},
		{"text": Loc.t("From the eyes", "От первого лица"), "on": not third, "do": set_third.bind(false)}]


func zoom(factor: float) -> void:
	dist = clampf(dist * factor, DIST.x, DIST.y)


func place_camera(dt: float, bob: float) -> void:
	var cam: Camera3D = main.camera
	cam.near = 0.05
	cam.global_basis = Basis.from_euler(Vector3(main.walk_pitch, main.walk_yaw, 0.0), EULER_ORDER_YXZ)
	if not third:
		cam.fov = 72.0
		cam.global_position = eye() + Vector3.UP * bob
		return
	cam.fov = 62.0
	# Over the right shoulder; walls, slopes and roofs push the camera closer.
	var from := eye() + Vector3.DOWN * 0.10
	var side := cam.global_basis.x * 0.5 * smoothstep(0.8, 2.2, _shown_dist)
	var way := cam.global_basis.z * dist + side
	var free: float = main.sim_node.clear_view_distance(from, way.normalized(), way.length(), 0.16)
	var want := dist * free / way.length()
	_shown_dist = want if want < _shown_dist and want < dist * 0.98 else lerpf(_shown_dist, want, 1.0 - exp(-7.0 * dt))
	cam.global_position = from + cam.global_basis.z * _shown_dist + side * (_shown_dist / dist)
	body.visible = _shown_dist > 0.45
