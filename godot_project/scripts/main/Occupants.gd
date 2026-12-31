extends RefCounted
## People in the vehicles: the driver who sits down by himself, passengers seated from the DUMMIES panel, their
## skins and hands. Where they sit and what they hold comes from the `occupants` section (docs/OCCUPANTS.md);
## bodies and crashes are simulated by RoRDummy.cpp, this file only draws them.

const RIG := preload("res://scripts/OccupantRig.gd")
const HANDS := preload("res://scripts/OccupantHands.gd")
const GEAR := preload("res://scripts/main/PeopleGear.gd")
const BUILTIN := "res://assets/characters/"
const USER := "user://characters/"
const DUMMY := "crash_dummy"
const CUSTOM_SLOT := 1000            # places set by hand; the vehicle's own seats count from 0
const HIDE_PASSENGERS := 40.0        # m from the camera
const HIDE_DRIVERS := 90.0

var main: Node
var driver_enabled := true           # setting "Driver in cabin"
# Every vehicle has a crew of its own, vehicle_slots[ai].crew: {"skins": {seat slot: skin id}, "sits": the driver is at the
# wheel although the player is elsewhere, "stay": seat belts on, "belts": {seat slot: on or off} for those who have a switch
# setting of their own, "gear": {seat slot: what he wears, see PeopleGear.gd}}. The last crew chosen for a vehicle file is what the next vehicle of that kind starts with.
var driver_skin := ""                # the last driver chosen anywhere: for vehicles never given one
var driver_gear := []                # what the player's character wears by default, see set_my_gear
var remembered := {}                 # vehicle file -> {"skins": {slot: skin id}, "seated": {slot: Vector3 moved by hand}, "belts": "stay", "belt_of": "belts", "gear": the same}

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
var _tilt := Vector2.ZERO
var _tilt_to := Vector2.ZERO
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
	if slot == 0 and main.sim_node.is_actor_networked(ai):
		return str(main.vehicle_slots[ai].get("custom", {}).get("driver", DUMMY)) if ai < main.vehicle_slots.size() else DUMMY
	var skins: Dictionary = crew(ai).get("skins", {})
	if slot != 0:
		return str(skins.get(slot, _defaults.passenger))
	var id := str(skins.get(0, driver_skin))
	return str(_defaults.driver) if id == "" else id if _by_id.has(id) else DUMMY


func set_skin(ai: int, slot: int, id: String) -> void:
	if slot == 0:
		driver_skin = id
	crew(ai).get_or_add("skins", {})[slot] = id
	remember(ai)


## The player's character as it is seen now: skin and gear.
func my_looks() -> Array:
	var ai: int = main.sim_node.get_active_vehicle_index()
	if crew(ai).is_empty():
		return [skin(driver_skin if driver_skin != "" else str(_defaults.driver)).id, driver_gear]
	return [skin(skin_of(ai, 0)).id, gear_of(ai, 0)]


## The player is this one in every vehicle from now on, also in those that have a driver of their own.
func set_my_skin(id: String) -> void:
	driver_skin = id
	_everywhere("skins", id)


func set_my_gear(gear: Array) -> void:
	driver_gear = GEAR.clean(gear)
	_everywhere("gear", driver_gear)


func _everywhere(what: String, value: Variant) -> void:
	for key: String in remembered:
		remembered[key].get_or_add(what, {})[0] = value
	for ai: int in main.vehicle_slots.size():
		var c := crew(ai)
		if not c.is_empty():
			c.get_or_add(what, {})[0] = value
	main._save_persistent_settings()
	main._update_all_dummy_visuals()


## What whoever sits there wears.
func gear_of(ai: int, slot: int) -> Array:
	if ai >= 0 and ai < main.vehicle_slots.size() and main.sim_node.is_actor_networked(ai):
		return GEAR.clean(main.vehicle_slots[ai].get("custom", {}).get("gear")) if slot == 0 else []
	return crew(ai).get("gear", {}).get(slot, [])


func set_gear(ai: int, slot: int, gear: Array) -> void:
	crew(ai).get_or_add("gear", {})[slot] = GEAR.clean(gear)
	remember(ai)


# ---------------------------------------------------------------- the crew of each vehicle

## Traffic and the vehicles of other players have none.
func crew(ai: int) -> Dictionary:
	if ai < 0 or ai >= main.vehicle_slots.size() or main.sim_node.is_actor_networked(ai):
		return {}
	var slot: Dictionary = main.vehicle_slots[ai]
	if not slot.has("crew"):
		var last: Dictionary = remembered.get(_vehicle_key(ai), {})
		var skins: Dictionary = last.get("skins", {}).duplicate()
		if not skins.has(0):
			skins[0] = driver_skin
		var gear := _gear_from(last.get("gear"))
		if not gear.has(0):
			gear[0] = driver_gear
		slot["crew"] = {"skins": skins, "sits": false, "stay": bool(last.get("belts", true)), "belts": last.get("belt_of", {}).duplicate(),
			"gear": gear, "to_seat": last.get("seated", {}).duplicate()}
	return slot.crew


## Whoever sat in the last vehicle of this kind gets in, each in his place.
func _get_in(ai: int) -> bool:
	var c := crew(ai)
	var todo: Dictionary = c.get("to_seat", {})
	c.erase("to_seat")
	var known := {}
	for s: Dictionary in main.sim_node.get_vehicle_seats_for(ai):
		known[int(s.get("slot", 0))] = true
	var any := false
	for slot: int in todo:
		if slot == 0 or slot < CUSTOM_SLOT and not known.has(slot):
			continue
		var id: int = main.sim_node.spawn_dummy(ai, slot, belt_on(ai, slot))
		if id >= 0:
			any = true
			if todo[slot] != Vector3.ZERO:
				main.sim_node.set_dummy_seat_offset(id, todo[slot])
	return any


## After every change in the panel. Notes who sits where and how they look.
func remember(ai: int) -> void:
	var c := crew(ai)
	var key := _vehicle_key(ai)
	if c.is_empty() or key == "":
		return
	var seated := {}
	for st: Dictionary in main.sim_node.get_dummy_states():
		if int(st.get("actor_idx", -1)) == ai and int(st.get("seat_slot", 0)) > 0:
			seated[int(st.seat_slot)] = st.get("manual_offset", Vector3.ZERO)
	remembered[key] = {"skins": c.skins.duplicate(), "seated": seated, "belts": c.get("stay", true), "belt_of": c.get("belts", {}).duplicate(),
		"gear": c.get("gear", {}).duplicate(true)}
	main._save_persistent_settings()


## Whether whoever sits there wears the belt; a seat without a choice of its own goes along with the switch for everybody.
func belt_on(ai: int, slot: int) -> bool:
	var c := crew(ai)
	return bool(c.get("belts", {}).get(slot, c.get("stay", true)))


## A motorcycle has none.
func has_belts(ai: int) -> bool:
	return not info(ai).get("seats", []).any(func(seat: Dictionary) -> bool: return seat.get("hold", {}).size() == 2)


## The belts of the people in the car: 1 everybody's on, 0 off, 2 some on and some off, -1 no seat with one (nobody inside,
## a motorcycle).
func belt_state(ai: int) -> int:
	if not has_belts(ai):
		return -1
	var state := -1
	for st: Dictionary in main._dummy_cached_states:
		if int(st.get("actor_idx", -1)) == ai and st.get("has_cabin", false):
			var on := int(belt_on(ai, int(st.get("seat_slot", 0))))
			state = on if state < 0 or state == on else 2
	return state


## Buckles or unbuckles everybody in the car and keeps it for the next time the car is taken. When only some wear the
## belt, the others buckle up first.
func toggle_belts(ai: int) -> bool:
	var c := crew(ai)
	var state := belt_state(ai)
	var on: bool = state != 1 if state >= 0 else not c.get("stay", true)
	c["stay"] = on
	c["belts"] = {}
	main.sim_node.set_vehicle_dummies_stay_in_cabin(ai, on)
	remember(ai)
	return on


## The same for one person.
func toggle_belt_of(ai: int, slot: int) -> bool:
	var on := not belt_on(ai, slot)
	crew(ai).get_or_add("belts", {})[slot] = on
	for st: Dictionary in main.sim_node.get_dummy_states():
		if int(st.get("actor_idx", -1)) == ai and int(st.get("seat_slot", -1)) == slot:
			main.sim_node.set_dummy_stay_in_cabin(int(st.id), on)
	remember(ai)
	return on


## For a saved world. The people themselves are in the snapshot of the physics.
func crew_to_save(ai: int) -> Dictionary:
	var c := crew(ai)
	return {"skins": c.get("skins", {}).duplicate(), "sits": c.get("sits", false), "stay": c.get("stay", true), "belts": c.get("belts", {}).duplicate(),
		"gear": c.get("gear", {}).duplicate(true), "away": main.vehicle_slots[ai].get("driver_away", false)}


func crew_from_save(ai: int, saved: Variant) -> void:
	var c := crew(ai)
	c.erase("to_seat")
	if not saved is Dictionary:
		return
	c.sits = bool(saved.get("sits", false))
	c.stay = bool(saved.get("stay", true))
	c.belts = {}
	if saved.get("belts") is Dictionary:
		for k: Variant in saved.belts:
			if str(k).is_valid_int():
				c.belts[int(str(k))] = bool(saved.belts[k])
	c.gear = _gear_from(saved.get("gear", {0: driver_gear}))
	main.vehicle_slots[ai]["driver_away"] = bool(saved.get("away", false))
	if saved.get("skins") is Dictionary:
		for k: Variant in saved.skins:
			if str(k).is_valid_int():
				c.skins[int(str(k))] = str(saved.skins[k])


## Seat slot -> gear, out of a file: the keys of JSON are strings.
static func _gear_from(kept: Variant) -> Dictionary:
	var out := {}
	if kept is Dictionary:
		for k: Variant in kept:
			if str(k).is_valid_int():
				out[int(str(k))] = GEAR.clean(kept[k])
	return out


## Settings file. Builds before 1.6 kept the skins of passengers only.
func load_cfg(cfg: ConfigFile) -> void:
	driver_skin = str(cfg.get_value("occupants", "driver_skin", ""))
	driver_gear = GEAR.clean(cfg.get_value("occupants", "driver_gear", []))
	remembered = {}
	var kept: Variant = cfg.get_value("occupants", "crews", {})
	if kept is Dictionary:
		for key: Variant in kept:
			if key is String and kept[key] is Dictionary and kept[key].get("skins") is Dictionary and kept[key].get("seated") is Dictionary:
				remembered[key] = kept[key].duplicate(true)
	var worn: Variant = cfg.get_value("occupants", "passenger_skins", {})
	if worn is Dictionary:
		for key: Variant in worn:
			if key is String and worn[key] is Dictionary and not remembered.has(key):
				remembered[key] = {"skins": worn[key].duplicate(), "seated": {}}


func save_cfg(cfg: ConfigFile) -> void:
	cfg.set_value("occupants", "driver_skin", driver_skin)
	cfg.set_value("occupants", "driver_gear", driver_gear)
	cfg.set_value("occupants", "crews", remembered)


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
	if ai >= main.vehicle_slots.size():
		return false
	var slot: Dictionary = main.vehicle_slots[ai]
	if slot.is_empty():
		return false
	if main.sim_node.is_actor_networked(ai):
		if str(slot.get("custom", {}).get("driver", "")) == "" or main.traffic != null and main.traffic.is_traffic_actor(ai):
			return false
		if main.mp_client != null and main.mp_client.is_peer_on_foot(main.mp_client.find_peer_id_for_actor(ai)):
			return false
	elif ai == active:
		crew(ai).sits = not main.is_walking      # and he stays there when the player takes another vehicle
		if main.is_walking and not main.vehicle_ai.driving(ai):
			return false
	elif not crew(ai).sits and not main.vehicle_ai.driving(ai):
		return false
	return driver_enabled and not slot.get("driver_away", false) and bool(info(ai).get("wants_driver", false))


## Seats and removes drivers so that they match the game. Cheap when nothing changed.
func sync(states: Array) -> bool:
	var sim: RoRSimulationNode = main.sim_node
	var active := sim.get_active_vehicle_index()
	var changed := false
	for ai in mini(sim.get_vehicle_count(), main.vehicle_slots.size()):
		if crew(ai).has("to_seat"):
			changed = _get_in(ai) or changed
	var drivers := {}
	for st: Dictionary in states:
		if int(st.get("seat_slot", -1)) == 0:
			drivers[int(st.actor_idx)] = st
	for ai: int in drivers:
		var is_ejected: bool = bool(drivers[ai].get("ejected", false))
		var keep_ejected: bool = is_ejected and not (ai == active and main.is_walking)
		if not _manual.has(int(drivers[ai].id)) and not _wants_driver(ai, active) and not keep_ejected:
			sim.remove_dummy(int(drivers[ai].id))
			changed = true
	for ai in mini(sim.get_vehicle_count(), main.vehicle_slots.size()):
		if not drivers.has(ai) and _wants_driver(ai, active):
			changed = sim.spawn_dummy(ai, 0, belt_on(ai, 0)) >= 0 or changed
	_protect(sim.get_dummy_states() if changed else states)
	_announce(active)
	return changed


## Tells the physics what everybody wears. Whoever sits down anew has nothing on yet.
func _protect(states: Array) -> void:
	for st: Dictionary in states:
		var worn: Dictionary = GEAR.guard(gear_of(int(st.get("actor_idx", -1)), int(st.get("seat_slot", 0))))
		if int(st.get("wears", 0)) != worn.key:
			main.sim_node.set_dummy_gear(int(st.id), worn.blow, worn.jolt, worn.key)


## Other players only need the name of the skin and of the gear; the wheel angle already travels with the vehicle.
func reset_mp_sync() -> void:
	_sent = ""


func _announce(active: int) -> void:
	var mp = main.mp_client
	if mp != null:
		mp.walk_skin = main.on_foot.skin_id()
	if mp == null or not mp.in_room or active < 0 or active >= main.vehicle_slots.size():
		_sent = ""
		return
	var slot: Dictionary = main.vehicle_slots[active]
	var id := skin_of(active, 0) if driver_enabled and not slot.get("driver_away", false) and info(active).get("wants_driver", false) else ""
	var gear := gear_of(active, 0)
	var key := "%s %s %s" % [id, gear, slot.root.get_instance_id() if is_instance_valid(slot.get("root")) else 0]
	mp.driver_skin = id
	mp.driver_gear = gear
	if key != _sent:
		_sent = key
		mp.send_vehicle_custom(slot.get("custom", {}))


# ---------------------------------------------------------------- drawing

## First person: normally the driver camera of the vehicle, or the driver's own eyes when the player chose them or when the
## vehicle file seats the driver so that this camera ends up inside the body or the head (motorcycles). That is decided
## once, from the driver at rest: a head nodding under braking must not throw the view from one point to the other.
## Either way the view goes along with his head, see also first_person_tilt.
func first_person_eye(eye: Vector3, forward: Vector3, up: Vector3, rigs: Dictionary, ai: int) -> Vector3:
	_tilt_to = Vector2.ZERO
	for id: int in rigs:
		var rig: OccupantRig = rigs[id] if is_instance_valid(rigs[id]) else null
		if rig == null or rig.seat_slot != 0 or rig.actor_idx != ai or rig.get_meta("away", false):
			continue
		var axes := Basis(forward.cross(up).normalized(), up, -forward)
		var d := axes.inverse() * (rig.eye_position() - eye)
		var look := axes.inverse() * rig.head_axes()
		var tilt := Vector2(atan2(look.z.y, Vector2(look.z.x, look.z.z).length()), atan2(-look.x.y, look.y.y))
		var key := [rig.get_instance_id(), _body.get(id)]
		if _eye.get("key") != key:
			_eye = {"key": key, "home": d, "now": d, "own": false, "frames": 0, "tilt": tilt}
		if _eye.frames < 6 and not rig.limp:      # a change of seat or height reaches the body a moment later
			_eye.frames += 1
			_eye.home = d
			_eye.now = d
			_eye.tilt = tilt
			_eye.own = info(ai).get("found", false) and d.length() < 0.6 and (d.z < 0.01 or d.y > 0.12)
		if (_eye.home as Vector3).length() > 1.2:
			return eye
		# Softly and not far while driving, further and at once when a hit throws him into the belt or the car rolls over; a
		# fallen driver: see Main._place_cockpit_camera.
		var home: Vector3 = _eye.home
		if d.distance_to(home) > 1.2:      # he is not where his car is: from the seat, not after him
			_eye.now = home
			d = home
		var off := (d - home).length()
		var sway := (d - home).limit_length(minf(off, 0.05) + maxf(0.0, off - 0.09) * 0.6)
		_eye.now = (_eye.now as Vector3).lerp(home + sway, 1.0 - exp(-lerpf(8.0, 24.0, smoothstep(0.08, 0.2, off)) * main.get_process_delta_time()))
		var turn: Vector2 = tilt - (_eye.tilt as Vector2)
		_tilt_to = Vector2(_lean(wrapf(turn.x, -PI, PI)), _lean(wrapf(turn.y, -PI, PI)))
		if not _eye.own and not driver_eyes:
			return eye + axes * ((_eye.now as Vector3) - home)
		return eye + axes * (_eye.now as Vector3) + forward * (0.05 if _eye.own else 0.03)
	return eye


## Small nods of the head are not for the view, they would only make the player sick.
static func _lean(a: float) -> float:
	return clampf(a, -0.8, 0.8) * 0.75 * smoothstep(0.08, 0.32, absf(a))


## Up and to the right, radians: how far the view turns with the head after first_person_eye.
func first_person_tilt() -> Vector2:
	_tilt = _tilt.lerp(_tilt_to, 1.0 - exp(-16.0 * main.get_process_delta_time()))
	return _tilt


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


## Where first person looks at first. On a motorcycle we pull back naturally so bars, gauges & road stay framed cleanly.
func first_person_pitch() -> float:
	var occ := info(main.sim_node.get_active_vehicle_index())
	for seat: Dictionary in occ.get("seats", []):
		if seat.role == "driver" and seat.get("hold", {}).size() == 2:
			return 0.24
	return 0.04


## Another moment is shown: hands, gear levers and stalks are where they belong then, without a way there.
func settle() -> void:
	for hands: OccupantHands in _hands.values():
		hands.settle()
	main.stalks.settle()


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
	dress(rig, gear_of(ai, slot))
	if live:
		_fit_body(st, id, ai, rig)

	var nodes: PackedVector3Array = st.get("nodes", PackedVector3Array())
	if nodes.size() >= 12 and not st.get("ejected", false):
		var far := HIDE_DRIVERS if slot == 0 else HIDE_PASSENGERS
		# Never in the car the view is inside of: the view hangs on their heads, and after a reset the car is far away from
		# where the camera still is.
		if main.camera.global_position.distance_to(nodes[0]) > far and not (ai == main.view_actor() and main._in_cabin_view()):
			rig.visible = false
			return rig
	var ejected_now: bool = bool(st.get("ejected", false))
	rig.cast_shadows = main.shadow_quality >= 1 and (main.gfx_preset >= 3 or ejected_now or (main.gfx_preset >= 2 and not OS.has_feature("mobile")))
	_place_hands(st, id, ai, rig, dt)
	rig.apply_state(st)
	rig.set_meta("away", st.get("ejected", false))
	if rig.is_human and not (st.get("ejected", false) or st.get("ragdoll_in_cabin", false)):
		rig.blink(dt)
	return rig


## Cheap when nothing changed.
static func dress(rig: OccupantRig, gear: Array) -> void:
	rig.wear(GEAR.things(gear), GEAR.accent(gear))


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
	var driving := int(st.get("seat_slot", 0)) == 0
	hands.stalk = main.stalks.wanted(ai) if driving else {}
	hands.update(dt, st.frame, prop, float(st.get("steer", 0.0)), values, st, rig, main.vehicle_slots[ai].get("prop_instances", []) if ai < main.vehicle_slots.size() else [])
	if hands.on_stalk():
		main.stalks.touched(ai)
	if driving and hands.has_gear_lever() and not (rig.limp or st.get("ejected", false)):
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
