class_name CabinCamera
extends MeshInstance3D
## Dashcam: a small camera anywhere in the cabin that the player can look through, live and in replays.
##
## Like CabinDisplay it stands in the slot's prop_instances with a "cabin_offset" meta (metres right / up / back from the
## driver's eye at rest), so the simulation carries it along with the cabin.

const LIMITS := { # minimum, maximum, default
	"x": [-1.6, 1.6, 0.35], "y": [-1.2, 0.8, 0.1], "z": [-1.8, 3.0, -0.5],
	"turn": [-180.0, 180.0, 0.0], "tilt": [-60.0, 60.0, 0.0], "fov": [40.0, 120.0, 85.0],
}

var pivot := Node3D.new()
var lens := Node3D.new() # looks along its -Z
var fov := 85.0


## Settings from saves and shared builds. Returns {} when there is no camera.
static func clean(raw: Variant) -> Dictionary:
	if not raw is Dictionary or (raw as Dictionary).is_empty():
		return {}
	var out := {}
	for key: String in LIMITS:
		var v: Variant = raw.get(key, LIMITS[key][2])
		if not (v is int or v is float) or not is_finite(float(v)):
			v = LIMITS[key][2]
		out[key] = clampf(float(v), LIMITS[key][0], LIMITS[key][1])
	return out


func _init() -> void:
	name = "CabinCamera"
	add_child(pivot)
	pivot.add_child(lens)
	lens.position = Vector3(0, 0, -0.034)
	_box(Vector3(0.072, 0.042, 0.03), Vector3.ZERO, Color(0.03, 0.032, 0.038))
	_box(Vector3(0.018, 0.022, 0.014), Vector3(0, 0.03, 0.004), Color(0.05, 0.053, 0.06))
	_box(Vector3(0.05, 0.027, 0.001), Vector3(0, 0, 0.0155), Color(0.02, 0.05, 0.08))
	_tube(0.0135, 0.014, -0.02, Color(0.09, 0.095, 0.11))
	_tube(0.0095, 0.0145, -0.0205, Color(0.01, 0.012, 0.03))
	var led := _box(Vector3(0.004, 0.004, 0.002), Vector3(0.028, 0.013, -0.0155), Color(1.0, 0.05, 0.02))
	var arm := _tube(0.0035, 0.09, 0.0, Color(0.05, 0.053, 0.06))     # to the glass; stays put when the camera turns
	arm.reparent(self, false)
	arm.position = Vector3(0, 0.062, -0.03)
	arm.rotation.x = -0.75
	var foot := _tube(0.017, 0.004, 0.0, Color(0.04, 0.043, 0.05))
	foot.reparent(self, false)
	foot.position = Vector3(0, 0.096, -0.062)
	foot.rotation.x = -0.75
	(led.material_override as StandardMaterial3D).shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED


func _part(shape: Mesh, at: Vector3, color: Color) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = shape
	mi.position = at
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.roughness = 0.45
	mi.material_override = mat
	pivot.add_child(mi)
	return mi


func _box(size: Vector3, at: Vector3, color: Color) -> MeshInstance3D:
	var m := BoxMesh.new()
	m.size = size
	return _part(m, at, color)


func _tube(radius: float, length: float, z: float, color: Color) -> MeshInstance3D:
	var m := CylinderMesh.new()
	m.top_radius = radius
	m.bottom_radius = radius
	m.height = length
	m.radial_segments = 16
	m.rings = 1
	var mi := _part(m, Vector3(0, 0, z), color)
	mi.rotation.x = PI / 2
	return mi


func configure(cfg: Dictionary) -> void:
	set_meta("cabin_offset", Vector3(cfg.x, cfg.y, cfg.z))
	pivot.basis = Basis(Vector3.UP, deg_to_rad(-cfg.turn)) * Basis(Vector3.RIGHT, deg_to_rad(cfg.tilt))
	fov = cfg.fov
