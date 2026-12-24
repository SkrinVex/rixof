extends RefCounted
## People in the vehicles: the driver who sits down by himself, passengers seated from the DUMMIES panel, their
## skins and hands. Where they sit and what they hold comes from the `occupants` section (docs/OCCUPANTS.md);
## bodies and crashes are simulated by RoRDummy.cpp, this file only draws them.

const RIG := preload("res://scripts/OccupantRig.gd")
const HANDS := preload("res://scripts/OccupantHands.gd")
const BUILTIN := "res://assets/characters/"
const USER := "user://characters/"
const DUMMY := "crash_dummy"
const CUSTOM_SLOT := 1000            # places set by hand; the vehicle's own seats count from 0
const HIDE_PASSENGERS := 40.0        # m from the camera
const HIDE_DRIVERS := 90.0

var main: Node
var driver_enabled := true           # setting "Driver in cabin"
var driver_skin := ""
var passenger_skins := {}            # vehicle file -> {seat slot: skin id}

var driver_eyes := false             # setting "First person": the eyes of the driver instead of the cabin camera
var fixed_dt := -1.0                 # tests step the game without frames

var _skins: Array = []
var _by_id := {}
var _defaults := {"driver": DUMMY, "passenger": DUMMY}
var _hands := {}                     # dummy id -> OccupantHands
var _body := {}                      # dummy id -> what set_dummy_body was last told
var _manual := {}                    # dummy id -> true: a driver the player seated while the setting was off
var _sent := ""
var _fall := 0.0                     # see fall_share
var _eye := {}                       # where the eyes of the driver are from the cabin camera, see first_person_eye


func _init(m: Node) -> void:
	main = m
	load_catalog()


# ---------------------------------------------------------------- skins

func load_catalog() -> void:
	_skins.clear()
	_by_id.clear()
	for dir: String in [BUILTIN, USER]:
		var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(dir + "skins.json")) if FileAccess.file_exists(dir + "skins.json") else null
		if not data is Dictionary or not data.get("skins") is Array:
			continue
		for raw: Variant in data.skins:
			if not raw is Dictionary:
				continue
			var id := str(raw.get("id", ""))
			var file := _inside(dir, str(raw.get("file", "")))
			if id == "" or _by_id.has(id) or file == "" or (dir == USER and raw.get("builtin", false)):
				continue
			var names: Dictionary = raw.name if raw.get("name") is Dictionary else {"en": str(raw.get("name", id))}
			var s := {"id": id, "en": str(names.get("en", id)), "ru": str(names.get("ru", names.get("en", id))), "file": file,
				"preview": _inside(dir, str(raw.get("preview", ""))), "scale": clampf(float(raw.get("scale", 0.92)), 0.4, 1.5), "roles": raw.get("roles", ["driver", "passenger"])}
			_skins.append(s)
			_by_id[id] = s
		if dir == BUILTIN:
			_defaults.driver = str(data.get("default_driver", DUMMY))
			_defaults.passenger = str(data.get("default_passenger", DUMMY))


## Paths in a catalogue are relative to it and cannot leave its folder.
static func _inside(dir: String, path: String) -> String:
	if path == "":
		return ""
	if dir == BUILTIN and path.begins_with("res://"):
		return path
	return "" if ".." in path or ":" in path or path.begins_with("/") else dir + path


func skins_for(role: String) -> Array:
	return _skins.filter(func(s: Dictionary) -> bool: return s.roles is Array and s.roles.has(role))


## A skin that was removed is replaced with the crash dummy.
func skin(id: String) -> Dictionary:
	return _by_id.get(id, _by_id.get(DUMMY, {"id": DUMMY, "en": "Crash dummy", "ru": "Манекен", "file": "", "preview": "", "scale": 0.78, "roles": ["driver", "passenger"]}))


func skin_name(id: String) -> String:
	return skin(id).ru if main.language_code == "ru" else skin(id).en


func preview(id: String) -> Texture2D:
	var path: String = skin(id).preview
	if path != "" and ResourceLoader.exists(path):
		return load(path)
	if path != "" and FileAccess.file_exists(path):
		var img := Image.load_from_file(path)
		return ImageTexture.create_from_image(img) if img != null else null
	return null


func _vehicle_key(ai: int) -> String:
	return str(main.vehicle_slots[ai].get("entry", {}).get("path", "")) if ai >= 0 and ai < main.vehicle_slots.size() else ""


func skin_of(ai: int, slot: int) -> String:
	if slot == 0:
		if main.sim_node.is_actor_networked(ai):
			return str(main.vehicle_slots[ai].get("custom", {}).get("driver", DUMMY)) if ai < main.vehicle_slots.size() else DUMMY
		return driver_skin if _by_id.has(driver_skin) else str(_defaults.driver) if driver_skin == "" else DUMMY
	return str(passenger_skins.get(_vehicle_key(ai), {}).get(slot, _defaults.passenger))


func set_skin(ai: int, slot: int, id: String) -> void:
	if slot == 0:
		driver_skin = id
	else:
		var key := _vehicle_key(ai)
		if not passenger_skins.has(key):
			passenger_skins[key] = {}
		passenger_skins[key][slot] = id
	main._save_persistent_settings()


# ---------------------------------------------------------------- who sits where

## What the vehicle file says, read once per loaded vehicle.
func info(ai: int) -> Dictionary:
	if ai < 0 or ai >= main.vehicle_slots.size():
		return {}
	var slot: Dictionary = main.vehicle_slots[ai]
	if not slot.has("occupants"):
		slot["occupants"] = main.sim_node.get_occupants_for(ai)
	return slot.occupants


func _seat_spec(ai: int, label: String) -> Dictionary:
	for s: Dictionary in info(ai).get("seats", []):
		if s.id == label:
			return s
	return {}


## The driver of this vehicle was sent away in the panel; stays so until seated again or the vehicle is reloaded.
func dismiss_driver(ai: int, away: bool) -> void:
	if ai >= 0 and ai < main.vehicle_slots.size():
		main.vehicle_slots[ai]["driver_away"] = away


## A driver seated by hand while the setting is off stays until the setting is switched.
func note_manual_driver(id: int) -> void:
	if not driver_enabled:
		_manual[id] = true


## The setting. Takes effect at once; also brings back a driver sent away in the panel.
func set_driver_enabled(on: bool) -> void:
	driver_enabled = on
	_manual.clear()
	if on:
		for slot: Dictionary in main.vehicle_slots:
			slot.erase("driver_away")
	main._update_all_dummy_visuals()


func _wants_driver(ai: int, active: int) -> bool:
	if not driver_enabled or ai >= main.vehicle_slots.size():
		return false
	var slot: Dictionary = main.vehicle_slots[ai]
	if slot.is_empty() or slot.get("driver_away", false):
		return false
	if main.sim_node.is_actor_networked(ai):
		if str(slot.get("custom", {}).get("driver", "")) == "" or main.traffic != null and main.traffic.is_traffic_actor(ai):
			return false
		if main.mp_client != null and main.mp_client.is_peer_on_foot(main.mp_client.find_peer_id_for_actor(ai)):
			return false
	elif (ai != active or main.is_walking) and not main.vehicle_ai.driving(ai):
		return false
	return bool(info(ai).get("wants_driver", false))


## Seats and removes drivers so that they match the game. Cheap when nothing changed.
func sync(states: Array) -> bool:
	var sim: RoRSimulationNode = main.sim_node
	var active := sim.get_active_vehicle_index()
	var changed := false
	var drivers := {}
	for st: Dictionary in states:
		if int(st.get("seat_slot", -1)) == 0:
			drivers[int(st.actor_idx)] = st
	for ai: int in drivers:
		if not _manual.has(int(drivers[ai].id)) and not _wants_driver(ai, active) and not drivers[ai].get("ejected", false):
			sim.remove_dummy(int(drivers[ai].id))
			changed = true
	for ai in mini(sim.get_vehicle_count(), main.vehicle_slots.size()):
		if not drivers.has(ai) and _wants_driver(ai, active):
			changed = sim.spawn_dummy(ai, 0, main._is_vehicle_dummy_stay_in_cabin(ai)) >= 0 or changed
	_announce(active)
	return changed


## Other players only need the name of the skin; the wheel angle already travels with the vehicle.
func _announce(active: int) -> void:
	var mp = main.mp_client
	if mp != null:
		mp.walk_skin = main.on_foot.skin_id()
	if mp == null or not mp.in_room or active < 0 or active >= main.vehicle_slots.size():
		_sent = ""
		return
	var slot: Dictionary = main.vehicle_slots[active]
	var id := skin_of(active, 0) if driver_enabled and not slot.get("driver_away", false) and info(active).get("wants_driver", false) else ""
	var key := "%s %s" % [id, slot.root.get_instance_id() if is_instance_valid(slot.get("root")) else 0]
	mp.driver_skin = id
	if key != _sent:
		_sent = key
		mp.send_vehicle_custom(slot.get("custom", {}))


# ---------------------------------------------------------------- drawing

## First person: normally the driver camera of the vehicle, or the driver's own eyes when the player chose them or when the
## vehicle file seats the driver so that this camera ends up inside the body or the head (motorcycles). That is decided
## once, from the driver at rest: a head nodding under braking must not throw the view from one point to the other.
func first_person_eye(eye: Vector3, forward: Vector3, up: Vector3, rigs: Dictionary, ai: int) -> Vector3:
	for id: int in rigs:
		var rig: OccupantRig = rigs[id] if is_instance_valid(rigs[id]) else null
		if rig == null or rig.seat_slot != 0 or rig.actor_idx != ai or rig.get_meta("away", false):
			continue
		var axes := Basis(forward.cross(up).normalized(), up, -forward)
		var d := axes.inverse() * (rig.eye_position() - eye)
		var key := [rig.get_instance_id(), _body.get(id)]
		if _eye.get("key") != key:
			_eye = {"key": key, "home": d, "now": d, "own": false, "frames": 0}
		if _eye.frames < 6 and not rig.limp:      # a change of seat or height reaches the body a moment later
			_eye.frames += 1
			_eye.home = d
			_eye.now = d
			_eye.own = info(ai).get("found", false) and d.length() < 0.6 and (d.z < 0.01 or d.y > 0.12)
		if not _eye.own and not driver_eyes or (_eye.home as Vector3).length() > 1.2:
			return eye
		# The view goes along with the head, softly and not far; a fallen driver: see Main._place_cockpit_camera.
		var home: Vector3 = _eye.home
		var sway := (d - home).limit_length(0.05) if not rig.limp else Vector3.ZERO
		_eye.now = (_eye.now as Vector3).lerp(home + sway, 1.0 - exp(-8.0 * main.get_process_delta_time()))
		return eye + axes * (_eye.now as Vector3) + forward * (0.05 if _eye.own else 0.03)
	return eye


## The driver whose eyes were chosen, once he hangs limp or was thrown out; empty while he sits.
func fallen_driver(states: Array, ai: int) -> Dictionary:
	if not driver_eyes:
		return {}
	for st: Dictionary in states:
		if int(st.get("actor_idx", -1)) == ai and int(st.get("seat_slot", 0)) == 0 and (st.get("ejected", false) or st.get("ragdoll_in_cabin", false)):
			return st
	return {}


## How far the view has gone from the seat to the fallen head, 0..1. Back in the seat at once: the car was reset.
func fall_share(fallen: bool) -> float:
	_fall = 0.0 if not fallen else 1.0 if main.replay.active else minf(_fall + main.get_process_delta_time() / 0.2, 1.0)
	return smoothstep(0.0, 1.0, _fall)


## Where first person looks at first. On a motorcycle nothing of it is in view of a level look, so the eyes start lower.
func first_person_pitch() -> float:
	var occ := info(main.sim_node.get_active_vehicle_index())
	for seat: Dictionary in occ.get("seats", []):
		if seat.role == "driver" and seat.get("hold", {}).size() == 2:
			return 0.42
	return 0.04


func forget(dummy_ids: Array) -> void:
	for id: int in dummy_ids:
		_hands.erase(id)
		_body.erase(id)
		_manual.erase(id)


## Poses one person. rigs: dummy id -> rig, kept by Main.
func draw(st: Dictionary, rigs: Dictionary, parent: Node3D, dt: float, live: bool) -> OccupantRig:
	if fixed_dt >= 0.0:
		dt = fixed_dt
	var id := int(st.id)
	var ai := int(st.get("actor_idx", -1))
	var slot := int(st.get("seat_slot", 0))
	var want := skin(skin_of(ai, slot)) if ai >= 0 else skin(DUMMY)
	var rig: OccupantRig = rigs.get(id) if is_instance_valid(rigs.get(id)) else null
	if rig != null and rig.get_meta("wanted", "") != want.id:
		rig.queue_free()
		rig = null
	if rig == null:
		rig = _make_rig(want)
		rig.name = "CrashDummy_%d" % id
		rig.dummy_id = id
		parent.add_child(rig)
		if not rig.has_model() and want.id != DUMMY:      # the file is gone or broken
			parent.remove_child(rig)
			rig.free()
			rig = _make_rig(skin(DUMMY))
			parent.add_child(rig)
		rig.set_meta("wanted", want.id)
		rigs[id] = rig
		_body.erase(id)
	rig.actor_idx = ai
	rig.seat_slot = slot
	if live:
		_fit_body(st, id, ai, rig)

	var nodes: PackedVector3Array = st.get("nodes", PackedVector3Array())
	if nodes.size() >= 12 and not st.get("ejected", false):
		var far := HIDE_DRIVERS if slot == 0 else HIDE_PASSENGERS
		if main.camera.global_position.distance_to(nodes[0]) > far:
			rig.visible = false
			return rig
	rig.cast_shadows = main.shadow_quality >= 1 and main.gfx_preset >= 2
	_place_hands(st, id, ai, rig, dt)
	rig.apply_state(st)
	rig.set_meta("away", st.get("ejected", false))
	if rig.is_human and not (st.get("ejected", false) or st.get("ragdoll_in_cabin", false)):
		rig.blink(dt)
	return rig


func _make_rig(s: Dictionary) -> OccupantRig:
	var rig: OccupantRig = RIG.new()
	rig.skin = s
	rig.skin_id = s.id
	return rig


## Height and backrest: the seat of the section decides, otherwise the skin. Tuning may bring another seat.
func _fit_body(st: Dictionary, id: int, ai: int, rig: OccupantRig) -> void:
	var scale := float(st.get("scale", 0.78))
	var recline := float(st.get("recline", 0.0))
	var shift := Vector3.ZERO
	if st.get("anchor_hip", false):
		var seat := _seat_spec(ai, str(st.get("seat_label", "")))
		var part: Dictionary = main.car_parts.seat_change(ai, str(st.get("seat_label", "")))
		recline = float(part.get("recline", seat.get("recline", recline)))
		shift = part.get("shift", Vector3.ZERO)
	else:
		var grown: bool = rig.is_human or int(st.get("seat_slot", 0)) == 0      # a driver has to reach the wheel
		scale = float(rig.skin.scale) if rig.is_human else 0.92 if grown else 0.78
		recline = 16.0 if grown else 0.0
	var key := [scale, recline, shift]
	if _body.get(id) != key:
		_body[id] = key
		if not is_equal_approx(scale, float(st.get("scale", 0.0))) or not is_equal_approx(recline, float(st.get("recline", 0.0))) or shift != Vector3.ZERO or rig.has_meta("shifted"):
			main.sim_node.set_dummy_body(id, scale, recline, shift)
			rig.set_meta("shifted", true)


func _place_hands(st: Dictionary, id: int, ai: int, rig: OccupantRig, dt: float) -> void:
	if not st.has("frame"):
		rig.grips = {"L": OccupantRig.KNEES, "R": OccupantRig.KNEES}
		return
	var occ := info(ai)
	var hands: OccupantHands = _hands.get(id)
	if hands == null or hands.get_meta("occ") != occ:
		hands = HANDS.new()
		hands.setup(occ, _seat_spec(ai, str(st.get("seat_label", ""))) if occ.get("found", false) else {})
		hands.set_meta("occ", occ)
		_hands[id] = hands
	var prop := {}
	if int(st.get("seat_slot", 0)) == 0 and (occ.get("found", false) or st.get("has_steer", true)):
		prop = _shown_wheel(ai, occ)
	var values: PackedFloat32Array = main.sim_node.get_command_values_for(ai, hands.command_keys()) if not hands.command_keys().is_empty() else PackedFloat32Array()
	for s: String in ["L", "R"]:
		if st.has("hold_" + s):
			hands.set_hold_frame(s, st["hold_" + s])
	hands.update(dt, st.frame, prop, float(st.get("steer", 0.0)), values, st, rig, main.vehicle_slots[ai].get("prop_instances", []) if ai < main.vehicle_slots.size() else [])
	if int(st.get("seat_slot", 0)) == 0 and hands.has_gear_lever() and not (rig.limp or st.get("ejected", false)):
		main.sim_node.set_gear_lever_for(ai, hands.gear_pose)
	var nodes: PackedVector3Array = st.get("nodes", PackedVector3Array())
	rig.feet = {}
	if int(st.get("seat_slot", 0)) == 0 and nodes.size() >= 12:
		var lift: Vector3 = st.frame.basis * occ.get("up", Vector3.UP) * 0.06
		hands.update_feet(dt, st.frame, {"L": nodes[9] + lift, "R": nodes[11] + lift}, st, rig)


## The steering wheel the car shows now: a tuning part may have replaced the stock one.
func _shown_wheel(ai: int, occ: Dictionary) -> Dictionary:
	var props: Array = main.vehicle_slots[ai].get("prop_instances", []) if ai < main.vehicle_slots.size() else []
	for w: Dictionary in occ.get("wheels", []):
		var mi: MeshInstance3D = props[w.prop] if w.prop < props.size() and is_instance_valid(props[w.prop]) else null
		if mi != null and mi.visible and not mi.get_meta("part_hidden", false):
			return {"xf": mi.global_transform, "info": w}
	return {}
