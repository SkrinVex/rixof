extends Control

signal action_selected(action_id: String)
signal menu_closed()

# Clean categorized circular radial menu (pure vector drawing, zero duplicate BACK slices, 100% icon coverage)
const OUTER_RADIUS := 248.0
const INNER_RADIUS := 62.0

var driving_items: Array = [
	{"id": "respawn",         "label": "RESPAWN",      "accent": Color(0.24, 0.72, 0.44), "enabled": true},
	{"id": "vehicle_submenu", "label": "VEHICLE",      "accent": Color(0.96, 0.64, 0.14), "enabled": true},
	{"id": "configurator",    "label": "CONFIGURATOR", "accent": Color(0.98, 0.56, 0.16), "enabled": true},
	{"id": "dummies",         "label": "DUMMIES",      "accent": Color(0.96, 0.76, 0.14), "enabled": true},
	{"id": "garage",          "label": "VEHICLES",     "accent": Color(0.95, 0.44, 0.14), "enabled": true},
	{"id": "walk_mode",       "label": "WALK / EXIT",  "accent": Color(0.32, 0.86, 0.62), "enabled": true},
	{"id": "lift_car",        "label": "LIFT CAR",     "accent": Color(0.24, 0.74, 0.90), "enabled": true},
	{"id": "free_cam",        "label": "FREE CAM",     "accent": Color(0.56, 0.64, 0.96), "enabled": true},
	{"id": "clean_hud",       "label": "HIDE HUD",     "accent": Color(0.35, 0.80, 0.86), "enabled": true},
	{"id": "photo_mode",      "label": "PHOTO MODE",   "accent": Color(0.92, 0.72, 0.24), "enabled": true},
	{"id": "switch_car",      "label": "SWITCH CAR",   "accent": Color(0.26, 0.62, 0.92), "enabled": true},
	{"id": "delete_car",      "label": "DELETE CAR",   "accent": Color(0.76, 0.24, 0.28), "enabled": true},
	{"id": "maps",            "label": "MAPS",         "accent": Color(0.46, 0.54, 0.68), "enabled": true},
]

# Top-level VEHICLE categories (clean 5-slice ring — tap center hub to go BACK!)
var vehicle_items: Array = [
	{"id": "cat_drive",  "label": "DRIVE",       "accent": Color(0.96, 0.64, 0.14), "enabled": true},
	{"id": "cat_lights", "label": "LIGHTS",      "accent": Color(0.96, 0.78, 0.28), "enabled": true},
	{"id": "cat_body",   "label": "BODY & TOW",  "accent": Color(0.18, 0.78, 0.86), "enabled": true},
	{"id": "vehicle_ai", "label": "AI",          "accent": Color(0.62, 0.52, 0.98), "enabled": true},
	{"id": "cat_fun",    "label": "REPAIR/FUN",  "accent": Color(0.92, 0.44, 0.18), "enabled": true},
	{"id": "cat_world",  "label": "WORLD",       "accent": Color(0.48, 0.62, 0.90), "enabled": true},
]

var drive_items: Array = [
	{"id": "vehicle_panel", "label": "ENGINE",      "accent": Color(0.96, 0.64, 0.14), "enabled": true},
	{"id": "cruise",        "label": "CRUISE",      "accent": Color(0.28, 0.82, 0.56), "enabled": true},
	{"id": "tyre_psi",      "label": "TYRES 50PSI", "accent": Color(0.58, 0.68, 0.86), "enabled": true},
	{"id": "radio",         "label": "RADIO",       "accent": Color(0.92, 0.42, 0.62), "enabled": true},
]

var lights_items: Array = [
	{"id": "light_low",    "label": "LOW BEAM",  "accent": Color(0.28, 0.88, 0.48), "enabled": true},
	{"id": "light_high",   "label": "HIGH BEAM", "accent": Color(0.28, 0.64, 1.00), "enabled": true},
	{"id": "light_fog",    "label": "FOG / AUX", "accent": Color(1.00, 0.72, 0.18), "enabled": true},
	{"id": "light_beacon", "label": "BEACONS",   "accent": Color(1.00, 0.56, 0.12), "enabled": true},
	{"id": "light_hazard", "label": "HAZARDS",   "accent": Color(0.96, 0.28, 0.20), "enabled": true},
]

var body_items: Array = [
	{"id": "commands",  "label": "COMMANDS",   "accent": Color(0.16, 0.76, 0.86), "enabled": true},
	{"id": "couplers",  "label": "COUPLERS",   "accent": Color(0.22, 0.84, 0.68), "enabled": true},
	{"id": "tow_ties",  "label": "TOW / TIES", "accent": Color(0.92, 0.72, 0.22), "enabled": true},
	{"id": "node_grab", "label": "GRAB NODE",  "accent": Color(0.32, 0.78, 0.96), "enabled": true},
]

var fun_items: Array = [
	{"id": "live_repair", "label": "REPAIR",      "accent": Color(0.24, 0.84, 0.46), "enabled": false},
	{"id": "disassemble", "label": "DISASSEMBLE", "accent": Color(0.92, 0.56, 0.16), "enabled": true},
	{"id": "explode",     "label": "EXPLODE",     "accent": Color(0.94, 0.24, 0.18), "enabled": true},
]

var world_items: Array = [
	{"id": "survey_map",    "label": "SHOW MAP",           "accent": Color(0.36, 0.78, 0.52), "enabled": true},
	{"id": "weather",       "label": "WEATHER",       "accent": Color(0.42, 0.72, 1.00), "enabled": true},
	{"id": "time_of_day",   "label": "SKY: DAY",      "accent": Color(0.95, 0.56, 0.26), "enabled": true},
	{"id": "fc_slowmo",     "label": "SLOW-MO",       "accent": Color(0.46, 0.62, 0.88), "enabled": true},
	{"id": "pause_physics", "label": "PAUSE PHYSICS", "accent": Color(0.92, 0.36, 0.16), "enabled": true},
]

var drivetrain_items: Array = []

var freecam_items: Array = [
	{"id": "fc_teleport_car", "label": "MOVE CAR HERE", "accent": Color(0.24, 0.76, 0.48), "enabled": true},
	{"id": "fc_set_spawn",    "label": "SET SPAWN",     "accent": Color(0.95, 0.52, 0.16), "enabled": true},
	{"id": "fc_spawn_here",   "label": "SPAWN HERE",    "accent": Color(0.95, 0.44, 0.14), "enabled": true},
	{"id": "fc_lift_car",     "label": "LIFT CAR",      "accent": Color(0.24, 0.74, 0.90), "enabled": true},
	{"id": "fc_switch_car",   "label": "SWITCH CAR",    "accent": Color(0.26, 0.62, 0.92), "enabled": true},
	{"id": "fc_slowmo",       "label": "SLOW-MO",       "accent": Color(0.46, 0.62, 0.88), "enabled": true},
	{"id": "clean_hud",       "label": "HIDE HUD",     "accent": Color(0.35, 0.80, 0.86), "enabled": true},
	{"id": "photo_mode",      "label": "PHOTO MODE",    "accent": Color(0.92, 0.72, 0.24), "enabled": true},
	{"id": "fc_return_car",   "label": "TO VEHICLE",    "accent": Color(0.78, 0.82, 0.88), "enabled": true},
]

var items: Array = driving_items
var is_freecam_mode: bool = false
var menu_page: String = "root" # "root", "vehicle", "cat_drive", "cat_lights", "cat_body", "cat_fun", "cat_world", "drivetrain", "freecam"

var hovered_idx: int = -1 # -2 = center close/back, >=0 = slice index
var _last_touch_msec: int = -10000
var _page_switch_msec: int = -10000
var vehicle_count: int = 1
var active_idx: int = 0
var command_count: int = 0
var engine_running: bool = true
var has_engine: bool = true
var coupler_count: int = 0
var locked_coupler_count: int = 0

func set_freecam_mode(enabled: bool) -> void:
	is_freecam_mode = enabled
	if enabled:
		menu_page = "freecam"
		items = freecam_items
	elif menu_page == "freecam":
		menu_page = "root"
		items = driving_items
	hovered_idx = -1
	queue_redraw()

func set_dummies_active_count(active_dummies: int) -> void:
	for it in driving_items:
		if str(it.get("id", "")) == "dummies":
			it["active"] = (active_dummies > 0)
	queue_redraw()

func reset_to_root() -> void:
	menu_page = "freecam" if is_freecam_mode else "root"
	items = freecam_items if is_freecam_mode else driving_items
	hovered_idx = -1
	queue_redraw()

func open_page(page_id: String) -> void:
	var prev_page := menu_page
	if is_freecam_mode:
		menu_page = "freecam"
		items = freecam_items
	else:
		match page_id:
			"vehicle":
				menu_page = "vehicle"
				items = vehicle_items
			"cat_drive":
				menu_page = "cat_drive"
				items = drive_items
			"cat_lights":
				menu_page = "cat_lights"
				items = lights_items
			"cat_body":
				menu_page = "cat_body"
				items = body_items
			"cat_fun":
				menu_page = "cat_fun"
				items = fun_items
			"cat_world":
				menu_page = "cat_world"
				items = world_items
			"drivetrain":
				if not drivetrain_items.is_empty():
					menu_page = "drivetrain"
					items = drivetrain_items
				else:
					menu_page = "cat_drive"
					items = drive_items
			_:
				menu_page = "root"
				items = driving_items
	if menu_page != prev_page:
		_page_switch_msec = Time.get_ticks_msec()
	hovered_idx = -1
	queue_redraw()

func set_drivetrain_state(state: Dictionary) -> void:
	var menu_index := drive_items.find_custom(func(item): return item.id == "drivetrain")
	if state.is_empty():
		if menu_index >= 0: drive_items.remove_at(menu_index)
		drivetrain_items.clear()
		if menu_page == "drivetrain": open_page("cat_drive")
		return
	if menu_index < 0:
		drive_items.insert(1, {"id": "drivetrain", "label": "DRIVETRAIN", "accent": Color(0.30, 0.73, 0.90), "enabled": true})
	drivetrain_items.clear()
	if state.transfer_case:
		_add_drive_item("drive_mode", "DRIVE", "4WD" if state.four_wd else "2WD", state.switch_drive,
			"4WD connects the second axle for more traction.")
		if state.has_low_range:
			var range_text := "HIGH" if is_equal_approx(state.ratio, 1.0) else "LOW ×%s" % str(state.ratio)
			_add_drive_item("drive_range", "RANGE", range_text, state.switch_range,
				"Low range gives more wheel torque at lower speed." if state.switch_range else "Select 4WD to use low range.")
	else:
		_add_drive_item("drive_mode", "DRIVE", state.drive, false, "Drive layout defined by this vehicle.")
	for between_axles in [false, true]:
		var modes: PackedStringArray = state.axle_modes if between_axles else state.wheel_modes
		if modes.is_empty(): continue
		var mode := modes[0]
		for value in modes:
			if value != mode:
				mode = "Mixed"
				break
		var hint := "Distributes torque between axles." if between_axles else "Distributes torque between left and right wheels."
		var switchable: bool = state.switch_axles if between_axles else state.switch_wheels
		match mode:
			"Open": hint = "Allows different speeds when turning."
			"Viscous": hint = "Resists differences in speed."
			"Locked": hint = "Keeps both sides turning together."
			"Split": hint = "Sends equal torque to both sides."
			"Mixed": hint = " / ".join(modes)
		_add_drive_item("drive_axles" if between_axles else "drive_wheels", "CENTER DIFF" if between_axles else "WHEEL DIFF", mode.to_upper(), switchable, hint)
	_add_drive_item("drive_tc", "TC", Loc.t("ON", "ВКЛ") if state.tc else Loc.t("OFF", "ВЫКЛ"), state.switch_tc,
		Loc.t("Traction control cuts wheelspin. Switch it off to slide on the gas.", "Антипробуксовка. Выключи, чтобы скользить на газу."))
	_add_drive_item("drive_abs", "ABS", Loc.t("ON", "ВКЛ") if state.abs else Loc.t("OFF", "ВЫКЛ"), state.switch_abs,
		Loc.t("Keeps the wheels from locking under braking.", "Не даёт колёсам блокироваться при торможении.") if state.switch_abs
		else Loc.t("Fixed by this vehicle.", "Задано самой машиной."))
	queue_redraw()

func _add_drive_item(id: String, title: String, value: String, enabled: bool, hint: String) -> void:
	drivetrain_items.append({"id": id, "label": title + " " + value, "enabled": enabled,
		"accent": Color(0.30, 0.73, 0.90), "hint": hint})

func back() -> void:
	match menu_page:
		"drivetrain": open_page("cat_drive")
		"cat_drive", "cat_lights", "cat_body", "cat_fun", "cat_world": open_page("vehicle")
		"vehicle": open_page("root")
		_: menu_closed.emit()

func set_vehicle_state(v_count: int, a_idx: int, cmd_count: int = 0, eng_on: bool = true, has_eng: bool = true, cpl_count: int = 0, cpl_locked: int = 0) -> void:
	vehicle_count = max(1, v_count)
	active_idx = clampi(a_idx, 0, vehicle_count - 1)
	command_count = max(0, cmd_count)
	engine_running = eng_on
	has_engine = has_eng
	coupler_count = max(0, cpl_count)
	locked_coupler_count = max(0, cpl_locked)
	for it in driving_items:
		if it["id"] == "switch_car":
			it["label"] = "SWITCH (%d/%d)" % [active_idx + 1, vehicle_count]
			it["enabled"] = (vehicle_count > 1)
		elif it["id"] == "delete_car":
			it["enabled"] = (vehicle_count > 1)
	for it in drive_items:
		if it["id"] == "vehicle_panel":
			it["label"] = "ENGINE" if has_engine else "NO ENGINE"
			it["enabled"] = has_engine
			it["accent"] = Color(0.22, 0.78, 0.44) if engine_running else Color(0.90, 0.34, 0.22)
	for it in body_items:
		if it["id"] == "commands":
			it["label"] = ("COMMANDS (%d)" % command_count) if command_count > 0 else "COMMANDS"
			it["enabled"] = (command_count > 0)
		elif it["id"] == "couplers":
			if locked_coupler_count > 0:
				it["label"] = "COUPLERS (%d)" % locked_coupler_count
				it["accent"] = Color(0.20, 0.88, 0.44)
			else:
				it["label"] = "COUPLERS"
				it["accent"] = Color(0.22, 0.84, 0.68)
			it["enabled"] = (coupler_count > 0)
	for it in freecam_items:
		if it["id"] == "fc_switch_car":
			it["label"] = "SWITCH (%d/%d)" % [active_idx + 1, vehicle_count]
			it["enabled"] = (vehicle_count > 1)
		elif it["id"] == "fc_spawn_here":
			it["enabled"] = (vehicle_count < 5)
	queue_redraw()

func set_extra_vehicle_features(live_repair_on: bool, grab_mode_on: bool, cc_on: bool, cc_kmh: float, tyre_psi: float, tod_label: String, tether_cnt: int, hl_mode: int = 0, fog_on: bool = false, beacons_on: bool = false, hazards_on: bool = false, has_fog: bool = false, has_beacons: bool = false, has_particles: bool = false, particles_on: bool = false) -> void:
	for it in fun_items:
		if str(it["id"]) == "live_repair":
			it["enabled"] = live_repair_on
			it["label"] = "REPAIR" if live_repair_on else "REPAIR (OFF)"
	for it in body_items:
		match str(it["id"]):
			"node_grab":
				it["label"] = "GRAB: ON" if grab_mode_on else "GRAB NODE"
				it["accent"] = Color(0.98, 0.54, 0.16) if grab_mode_on else Color(0.32, 0.78, 0.96)
			"tow_ties":
				it["label"] = ("TETHER (%d)" % tether_cnt) if tether_cnt > 0 else "TOW / TIES"
				it["accent"] = Color(0.24, 0.86, 0.50) if tether_cnt > 0 else Color(0.92, 0.72, 0.22)
	for it in drive_items:
		match str(it["id"]):
			"cruise":
				it["enabled"] = has_engine
				it["label"] = ("CC %d" % int(round(cc_kmh))) if cc_on else "CRUISE"
				it["accent"] = Color(0.20, 0.88, 0.44) if cc_on else Color(0.28, 0.82, 0.56)
			"tyre_psi":
				it["label"] = "TYRES %dPSI" % int(round(tyre_psi))
	# Build LIGHTS submenu strictly with capabilities present on this vehicle (hide FOG/BCN when absent!)
	lights_items.clear()
	lights_items.append({"id": "light_low", "label": "LOW: ON" if hl_mode >= 1 else "LOW BEAM", "accent": Color(0.28, 0.88, 0.48), "enabled": true, "active": hl_mode >= 1})
	lights_items.append({"id": "light_high", "label": "HIGH: ON" if hl_mode >= 2 else "HIGH BEAM", "accent": Color(0.28, 0.64, 1.00), "enabled": true, "active": hl_mode >= 2})
	if has_fog:
		lights_items.append({"id": "light_fog", "label": "FOG: ON" if fog_on else "FOG / AUX", "accent": Color(1.00, 0.72, 0.18), "enabled": true, "active": fog_on})
	if has_beacons:
		lights_items.append({"id": "light_beacon", "label": "BEACON: ON" if beacons_on else "BEACONS", "accent": Color(1.00, 0.56, 0.12), "enabled": true, "active": beacons_on})
	lights_items.append({"id": "light_hazard", "label": "HAZARD: ON" if hazards_on else "HAZARDS", "accent": Color(0.96, 0.28, 0.20), "enabled": true, "active": hazards_on})
	if _siren_has:
		lights_items.append({"id": "light_siren", "label": ("SIREN: " + _siren_mode) if _siren_on else "SIREN", "accent": Color(0.30, 0.45, 1.00), "enabled": true, "active": _siren_on})
		lights_items.append({"id": "light_siren_mode", "label": "MODE: " + _siren_mode, "accent": Color(0.85, 0.25, 0.30), "enabled": true})
	if has_particles:
		# .truck 'particles' emitters (upstream: toggle custom particles, key G)
		lights_items.append({"id": "light_particles", "label": "FX: ON" if particles_on else "EFFECTS", "accent": Color(0.70, 0.74, 0.80), "enabled": true, "active": particles_on})
	if menu_page == "cat_lights":
		items = lights_items
	for it in world_items:
		if str(it["id"]) == "time_of_day":
			it["label"] = "SKY: %s" % tod_label
	queue_redraw()

var _siren_has := false
var _siren_on := false
var _siren_mode := "WAIL"

## Police siren entries of the LIGHTS page (call before set_extra_vehicle_features rebuilds it).
func set_siren_state(has: bool, on: bool, mode: String) -> void:
	var changed := has != _siren_has or on != _siren_on or mode != _siren_mode
	_siren_has = has
	_siren_on = on
	_siren_mode = mode
	if changed:
		for i in range(lights_items.size() - 1, -1, -1):
			if str(lights_items[i]["id"]) in ["light_siren", "light_siren_mode"]:
				lights_items.remove_at(i)
		if has:
			var at := lights_items.size()
			for i in lights_items.size():
				if str(lights_items[i]["id"]) == "light_particles":
					at = i
			lights_items.insert(at, {"id": "light_siren", "label": ("SIREN: " + mode) if on else "SIREN", "accent": Color(0.30, 0.45, 1.00), "enabled": true, "active": on})
			lights_items.insert(at + 1, {"id": "light_siren_mode", "label": "MODE: " + mode, "accent": Color(0.85, 0.25, 0.30), "enabled": true})
		if menu_page == "cat_lights":
			items = lights_items
		queue_redraw()

## Cabin light (LIGHTS) and parking sensors (DRIVE) of vehicles that have them; -1 = not fitted. Call after the pages are rebuilt.
func set_gadget_state(light: int, sensors: int) -> void:
	for list in [lights_items, drive_items]:
		for i in range(list.size() - 1, -1, -1):
			if str(list[i]["id"]) in ["light_cabin", "parking_sensors"]:
				list.remove_at(i)
	if light >= 0:
		lights_items.append({"id": "light_cabin", "label": ["CABIN: AUTO", "CABIN: ON", "CABIN: OFF"][light], "accent": Color(1.0, 0.86, 0.6), "enabled": true, "active": light == 1})
	if sensors >= 0:
		drive_items.append({"id": "parking_sensors", "label": "PARKING: ON" if sensors == 1 else "PARKING: OFF", "accent": Color(0.35, 0.85, 0.45), "enabled": true, "active": sensors == 1})
	queue_redraw()

## Seat belts of the people in the car (DRIVE): 1 on, 0 off, 2 not everybody wears one, -1 no seat with a belt (a motorcycle). Call after the pages are rebuilt.
func set_belt_state(state: int) -> void:
	for i in range(drive_items.size() - 1, -1, -1):
		if str(drive_items[i]["id"]) == "seat_belts":
			drive_items.remove_at(i)
	if state >= 0:
		drive_items.append({"id": "seat_belts", "label": ["BELTS: OFF", "BELTS: ON", "BELTS: SOME"][state], "accent": Color(0.95, 0.62, 0.22), "enabled": true, "active": state == 1})
	if menu_page == "cat_drive":
		items = drive_items
	queue_redraw()

## Wipers and washer (LIGHTS) of vehicles that have them; mode -1 = none. Call after the pages are rebuilt.
func set_wiper_state(mode: int, washer: bool) -> void:
	for i in range(lights_items.size() - 1, -1, -1):
		if str(lights_items[i]["id"]) in ["wipers", "washer"]:
			lights_items.remove_at(i)
	if mode >= 0:
		lights_items.append({"id": "wipers", "label": ["WIPERS: OFF", "WIPERS: PAUSES", "WIPERS: SLOW", "WIPERS: FAST"][mode], "accent": Color(0.42, 0.72, 1.00), "enabled": true, "active": mode > 0})
	if washer:
		lights_items.append({"id": "washer", "label": "WASHER", "accent": Color(0.36, 0.86, 0.92), "enabled": true})
	queue_redraw()

## WORLD -> MAP is an on/off switch for the corner map (state saved by Main).
func set_map_shown(shown: bool) -> void:
	for it in world_items:
		if str(it["id"]) == "survey_map":
			it["label"] = "HIDE MAP" if shown else "SHOW MAP"
			it["active"] = shown
	queue_redraw()

func get_all_menus() -> Array:
	return [driving_items, vehicle_items, drive_items, lights_items, body_items, fun_items, world_items, drivetrain_items, freecam_items]

func has_icon_for(id: String) -> bool:
	return id in [
		"respawn", "configurator", "dummies", "vehicle_submenu", "garage", "walk_mode", "lift_car", "free_cam", "clean_hud", "photo_mode", "switch_car", "delete_car", "maps",
		"cat_drive", "cat_lights", "cat_body", "cat_fun", "cat_world", "vehicle_ai",
		"vehicle_panel", "drivetrain", "drive_mode", "drive_range", "drive_wheels", "drive_axles", "drive_tc", "drive_abs", "cruise", "tyre_psi", "radio",
		"light_low", "light_high", "light_fog", "light_beacon", "light_hazard", "light_particles", "light_siren", "light_siren_mode", "light_cabin", "parking_sensors", "seat_belts", "wipers", "washer",
		"commands", "couplers", "tow_ties", "node_grab",
		"live_repair", "disassemble", "explode",
		"time_of_day", "weather", "fc_slowmo", "pause_physics", "survey_map",
		"fc_teleport_car", "fc_set_spawn", "fc_spawn_here", "fc_lift_car", "fc_switch_car", "fc_return_car",
	]

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP

func _hit_test(local_pos: Vector2) -> int:
	var c := size * 0.5
	var v := local_pos - c
	var dist := v.length()
	if dist <= INNER_RADIUS:
		return -2 # Center Close / Back
	if dist > OUTER_RADIUS + 18.0:
		return -3 # Outside backdrop -> close
	var n := items.size()
	if n <= 0:
		return -1
	var angle := atan2(v.y, v.x) + PI * 0.5 # 0 = top
	if angle < 0.0:
		angle += TAU
	var step := TAU / float(n)
	var shifted := fmod(angle + step * 0.5, TAU)
	return clampi(int(floor(shifted / step)), 0, n - 1)

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if mm.device == InputEvent.DEVICE_ID_EMULATION:
			accept_event()
			return
		var h := _hit_test(mm.position)
		if h != hovered_idx:
			hovered_idx = h
			queue_redraw()
		accept_event()
	elif event is InputEventScreenTouch:
		var st := event as InputEventScreenTouch
		if st.pressed:
			_last_touch_msec = Time.get_ticks_msec()
			hovered_idx = _hit_test(st.position)
			queue_redraw()
			_handle_tap(st.position)
		accept_event()
	elif event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.device == InputEvent.DEVICE_ID_EMULATION or (Time.get_ticks_msec() - _last_touch_msec) < 350:
			accept_event()
			return
		if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
			_handle_tap(mb.position)
		accept_event()

func _activate_item(id: String) -> void:
	if id == "vehicle_submenu":
		open_page("vehicle")
		return
	if id in ["cat_drive", "cat_lights", "cat_body", "cat_fun", "cat_world", "drivetrain"]:
		open_page(id)
		return
	action_selected.emit(id)

func _handle_tap(pos: Vector2) -> void:
	if (Time.get_ticks_msec() - _page_switch_msec) < 180:
		return
	var h := _hit_test(pos)
	if h == -2:
		back()
		return
	if h == -3:
		menu_closed.emit()
		return
	if h >= 0 and h < items.size():
		if bool(items[h].get("enabled", true)):
			_activate_item(str(items[h]["id"]))

func set_gamepad_aim(stick: Vector2) -> void:
	if stick.length() < 0.35:
		return
	var n := items.size()
	if n <= 0:
		return
	var angle := atan2(stick.y, stick.x) + PI * 0.5
	if angle < 0.0:
		angle += TAU
	var step := TAU / float(n)
	var shifted := fmod(angle + step * 0.5, TAU)
	var idx := clampi(int(floorf(shifted / step)), 0, n - 1)
	if idx != hovered_idx:
		hovered_idx = idx
		queue_redraw()

func select_relative(direction: int) -> void:
	if not items.is_empty():
		hovered_idx = posmod(hovered_idx + direction, items.size())
		queue_redraw()

func confirm_hovered() -> void:
	if hovered_idx >= 0 and hovered_idx < items.size():
		if bool(items[hovered_idx].get("enabled", true)):
			_activate_item(str(items[hovered_idx]["id"]))
		return
	back()

func _draw_wedge(center: Vector2, r_in: float, r_out: float, a0: float, a1: float, col: Color, accent_arc: Color = Color(0, 0, 0, 0)) -> void:
	var segs := 18
	var pts := PackedVector2Array()
	pts.resize((segs + 1) * 2)
	for i in range(segs + 1):
		var a := lerpf(a0, a1, float(i) / float(segs))
		pts[i] = center + Vector2(cos(a), sin(a)) * r_out
	for i in range(segs + 1):
		var a := lerpf(a1, a0, float(i) / float(segs))
		pts[segs + 1 + i] = center + Vector2(cos(a), sin(a)) * r_in
	draw_colored_polygon(pts, col)
	if accent_arc.a > 0.01:
		draw_arc(center, r_out - 1.5, a0, a1, segs, accent_arc, 3.0, true)

func _draw_headlight_symbol(p: Vector2, col: Color, sw: float, angled: bool, wavy: bool) -> void:
	var dome := p + Vector2(2.5, 0.0)
	draw_arc(dome, 6.2, -PI * 0.5, PI * 0.5, 12, col, sw, true)
	draw_line(dome + Vector2(0, -6.2), dome + Vector2(0, 6.2), col, sw, true)
	var tilt := 2.8 if angled else 0.0
	for dy in [-4.0, 0.0, 4.0]:
		draw_line(dome + Vector2(-2.2, dy), dome + Vector2(-10.5, dy + tilt), col, sw, true)
	if wavy:
		var wx := dome.x - 6.2
		draw_polyline(PackedVector2Array([
			Vector2(wx - 1.2, p.y - 6.5), Vector2(wx + 1.4, p.y - 2.2),
			Vector2(wx - 1.4, p.y + 2.2), Vector2(wx + 1.2, p.y + 6.5)
		]), col, sw, true)

func _draw_slice_icon(id: String, p: Vector2, col: Color) -> void:
	var sw := 2.2
	match id:
		"respawn":
			draw_arc(p, 8.0, deg_to_rad(-40.0), deg_to_rad(250.0), 18, col, sw, true)
			var tip := p + Vector2(cos(deg_to_rad(-40.0)), sin(deg_to_rad(-40.0))) * 8.0
			draw_line(tip, tip + Vector2(-4.5, -1.0), col, sw, true)
			draw_line(tip, tip + Vector2(1.0, -5.0), col, sw, true)
		"configurator":
			# Precision tuning sliders + wrench gear symbol
			draw_circle(p, 5.2, col, false, sw)
			draw_circle(p, 1.8, col)
			for k in range(6):
				var ga := float(k) * (TAU / 6.0)
				draw_line(p + Vector2(cos(ga), sin(ga)) * 6.5, p + Vector2(cos(ga), sin(ga)) * 9.8, col, sw, true)
		"walk_mode":
			# Crisp walking figure silhouette
			draw_circle(p + Vector2(0.0, -7.2), 2.4, col)
			draw_line(p + Vector2(0.0, -4.5), p + Vector2(0.0, 2.2), col, sw, true)
			draw_line(p + Vector2(-4.8, -1.2), p + Vector2(4.8, -2.8), col, sw, true)
			draw_line(p + Vector2(0.0, 2.2), p + Vector2(-4.2, 9.0), col, sw, true)
			draw_line(p + Vector2(0.0, 2.2), p + Vector2(4.6, 8.6), col, sw, true)
		"vehicle_submenu", "cat_drive":
			draw_circle(p, 9.0, col, false, sw)
			draw_circle(p, 2.4, col)
			draw_line(p + Vector2(-8.2, -1.0), p + Vector2(8.2, -1.0), col, sw, true)
			draw_line(p + Vector2(0.0, 2.0), p + Vector2(0.0, 8.8), col, sw, true)
		"cat_lights", "light_low":
			_draw_headlight_symbol(p, col, sw, true, false)
		"light_high":
			_draw_headlight_symbol(p, col, sw, false, false)
		"light_fog":
			_draw_headlight_symbol(p, col, sw, true, true)
		"light_beacon":
			draw_arc(p + Vector2(0, 3.0), 6.0, PI, TAU, 12, col, sw, true)
			draw_line(p + Vector2(-7.5, 4.0), p + Vector2(7.5, 4.0), col, sw, true)
			draw_line(p + Vector2(0, -5.5), p + Vector2(0, -9.5), col, sw, true)
			draw_line(p + Vector2(-6.0, -3.5), p + Vector2(-9.5, -6.5), col, sw, true)
			draw_line(p + Vector2(6.0, -3.5), p + Vector2(9.5, -6.5), col, sw, true)
		"light_siren", "light_siren_mode":
			# speaker with sound waves
			draw_rect(Rect2(p + Vector2(-8.0, -3.0), Vector2(4.0, 6.0)), col, false, sw)
			draw_line(p + Vector2(-4.0, -3.0), p + Vector2(1.0, -7.0), col, sw, true)
			draw_line(p + Vector2(-4.0, 3.0), p + Vector2(1.0, 7.0), col, sw, true)
			draw_line(p + Vector2(1.0, -7.0), p + Vector2(1.0, 7.0), col, sw, true)
			draw_arc(p + Vector2(2.0, 0.0), 4.5, -0.9, 0.9, 8, col, sw, true)
			draw_arc(p + Vector2(2.0, 0.0), 8.0, -0.9, 0.9, 10, col, sw, true)
		"light_cabin":
			# ceiling lamp and its light
			draw_line(p + Vector2(-9.0, -7.5), p + Vector2(9.0, -7.5), col, sw, true)
			draw_arc(p + Vector2(0, -7.0), 5.0, 0.0, PI, 12, col, sw, true)
			for lx: float in [-1.0, 0.0, 1.0]:
				draw_line(p + Vector2(lx * 4.5, 1.5), p + Vector2(lx * 8.5, 8.0), col, sw, true)
		"parking_sensors":
			# car tail and waves
			draw_polyline(PackedVector2Array([p + Vector2(-7.0, -9.0), p + Vector2(-7.0, -2.0), p + Vector2(7.0, -2.0), p + Vector2(7.0, -9.0)]), col, sw, true)
			for wr: float in [5.0, 8.5, 12.0]:
				draw_arc(p + Vector2(0, -3.0), wr, 0.75, PI - 0.75, 10, col, sw, true)
		"seat_belts":
			# a seat back and the belt across it
			draw_polyline(PackedVector2Array([p + Vector2(-5.0, -10.0), p + Vector2(-6.5, 4.0), p + Vector2(7.0, 4.0)]), col, sw, true)
			draw_line(p + Vector2(-5.5, -7.5), p + Vector2(5.0, 2.0), col, sw + 1.0, true)
			draw_line(p + Vector2(-6.0, 1.5), p + Vector2(5.0, 1.5), col, sw, true)
			draw_rect(Rect2(p + Vector2(4.0, 0.0), Vector2(3.5, 3.5)), col, true)
		"light_particles":
			# three rising puffs
			draw_arc(p + Vector2(-4.5, 5.0), 3.6, 0, TAU, 12, col, sw, true)
			draw_arc(p + Vector2(3.5, 1.0), 4.4, 0, TAU, 14, col, sw, true)
			draw_arc(p + Vector2(-1.0, -6.0), 3.0, 0, TAU, 12, col, sw, true)
		"weather":
			for k: Vector3 in [Vector3(-4.5, -2.0, 3.6), Vector3(1.0, -4.5, 5.0), Vector3(5.6, -1.4, 3.4)]:
				draw_circle(p + Vector2(k.x, k.y), k.z, col)
			draw_rect(Rect2(p + Vector2(-4.5, -2.0), Vector2(10.0, 3.8)), col)
			for wx: float in [-4.5, 0.5, 5.5]:
				draw_line(p + Vector2(wx, 4.5), p + Vector2(wx - 2.0, 9.5), col, sw, true)
		"wipers", "washer":
			WiperButton.symbol(self, p, col, sw, str(id) == "washer")
		"light_hazard":
			draw_polyline(PackedVector2Array([p + Vector2(0, -8.5), p + Vector2(9.0, 7.5), p + Vector2(-9.0, 7.5), p + Vector2(0, -8.5)]), col, sw, true)
			draw_line(p + Vector2(0, -3.0), p + Vector2(0, 2.0), col, sw, true)
			draw_circle(p + Vector2(0, 4.8), 1.3, col)
		"cat_body":
			# Car door / body tools wrench+frame icon
			draw_rect(Rect2(p.x - 9, p.y - 6, 18, 12), col, false, sw)
			draw_line(p + Vector2(0, -6), p + Vector2(0, 6), col, sw, true)
			draw_line(p + Vector2(-5, 0), p + Vector2(-2, 0), col, sw, true)
			draw_line(p + Vector2(2, 0), p + Vector2(5, 0), col, sw, true)
		"cat_fun", "live_repair":
			# Wrench icon
			draw_line(p + Vector2(-6.5, 6.5), p + Vector2(3.5, -3.5), col, sw + 0.4, true)
			draw_arc(p + Vector2(5.5, -5.5), 4.2, deg_to_rad(45.0), deg_to_rad(315.0), 12, col, sw, true)
			draw_circle(p + Vector2(-6.5, 6.5), 2.2, col)
		"cat_world", "time_of_day":
			# Sun / day-night globe icon
			draw_circle(p, 4.8, col, false, sw)
			for k in range(8):
				var a := float(k) * (TAU / 8.0)
				draw_line(p + Vector2(cos(a), sin(a)) * 7.2, p + Vector2(cos(a), sin(a)) * 10.0, col, sw - 0.3, true)
		"vehicle_ai":
			# Robot head
			draw_rect(Rect2(p.x - 8.0, p.y - 5.0, 16.0, 12.0), col, false, sw)
			draw_line(p + Vector2(0, -5.0), p + Vector2(0, -9.0), col, sw, true)
			draw_circle(p + Vector2(0, -9.5), 1.8, col)
			draw_circle(p + Vector2(-3.4, 0.0), 1.7, col)
			draw_circle(p + Vector2(3.4, 0.0), 1.7, col)
			draw_line(p + Vector2(-3.5, 4.0), p + Vector2(3.5, 4.0), col, sw - 0.4, true)
		"survey_map":
			# Folded map with a location pin
			var fold := PackedVector2Array([p + Vector2(-10, -6), p + Vector2(-4, -9), p + Vector2(3, -6), p + Vector2(10, -9), p + Vector2(10, 7), p + Vector2(3, 10), p + Vector2(-4, 7), p + Vector2(-10, 10), p + Vector2(-10, -6)])
			draw_polyline(fold, col, sw, true)
			draw_line(p + Vector2(-4, -9), p + Vector2(-4, 7), col, sw - 0.6, true)
			draw_line(p + Vector2(3, -6), p + Vector2(3, 10), col, sw - 0.6, true)
			draw_circle(p + Vector2(-0.5, -0.5), 2.4, col)
		"pause_physics":
			# Crisp double-bar physics pause icon inside outer ring
			draw_circle(p, 9.0, col, false, sw - 0.2)
			draw_rect(Rect2(p.x - 4.4, p.y - 4.8, 3.0, 9.6), col, true)
			draw_rect(Rect2(p.x + 1.4, p.y - 4.8, 3.0, 9.6), col, true)
		"cruise":
			# Speedometer dial with cruise indicator needle
			draw_arc(p + Vector2(0, 2.0), 8.5, deg_to_rad(180.0), deg_to_rad(360.0), 14, col, sw, true)
			draw_line(p + Vector2(0, 2.0), p + Vector2(5.5, -4.5), col, sw, true)
			draw_circle(p + Vector2(0, 2.0), 2.0, col)
		"radio":
			# Car radio: speaker box with a note-ish cone and waves
			draw_rect(Rect2(p.x - 9.0, p.y - 5.5, 18.0, 11.0), col, false, sw - 0.2)
			draw_circle(p + Vector2(-3.5, 0.0), 3.0, col, false, sw - 0.4)
			draw_line(p + Vector2(2.5, -2.5), p + Vector2(6.5, -2.5), col, sw - 0.6, true)
			draw_line(p + Vector2(2.5, 0.5), p + Vector2(6.5, 0.5), col, sw - 0.6, true)
			draw_line(p + Vector2(2.5, 3.0), p + Vector2(6.5, 3.0), col, sw - 0.6, true)
			draw_line(p + Vector2(-6.0, -5.5), p + Vector2(4.0, -10.0), col, sw - 0.6, true)
		"tyre_psi":
			# Tire profile with inner rim
			draw_circle(p, 8.8, col, false, sw + 0.4)
			draw_circle(p, 4.2, col, false, sw - 0.4)
			draw_circle(p, 1.5, col)
		"dummies":
			# Crash-test dummy head with EuroNCAP quadrant crosshair + shoulders
			draw_circle(p + Vector2(0, -4.5), 4.8, col, false, sw)
			draw_line(p + Vector2(-4.4, -4.5), p + Vector2(4.4, -4.5), col, sw - 0.5, true)
			draw_line(p + Vector2(0, -8.9), p + Vector2(0, -0.1), col, sw - 0.5, true)
			draw_arc(p + Vector2(0, 9.5), 8.2, deg_to_rad(205.0), deg_to_rad(335.0), 14, col, sw + 0.2, true)
		"tow_ties":
			# Tow hook / winch loop
			draw_line(p + Vector2(-8.0, -5.0), p + Vector2(2.0, -5.0), col, sw, true)
			draw_arc(p + Vector2(2.0, 1.0), 6.0, deg_to_rad(-90.0), deg_to_rad(140.0), 14, col, sw, true)
			draw_circle(p + Vector2(-8.0, -5.0), 2.2, col)
		"node_grab":
			# Target crosshair + node center
			draw_circle(p, 7.0, col, false, sw)
			draw_circle(p, 2.3, col)
			draw_line(p + Vector2(0, -10.5), p + Vector2(0, -6.5), col, sw, true)
			draw_line(p + Vector2(0, 6.5), p + Vector2(0, 10.5), col, sw, true)
			draw_line(p + Vector2(-10.5, 0), p + Vector2(-6.5, 0), col, sw, true)
			draw_line(p + Vector2(6.5, 0), p + Vector2(10.5, 0), col, sw, true)
		"garage":
			draw_rect(Rect2(p.x - 10, p.y - 2, 20, 7), col, false, sw)
			var roof := PackedVector2Array([Vector2(p.x - 6, p.y - 2), Vector2(p.x - 3.5, p.y - 7), Vector2(p.x + 3.5, p.y - 7), Vector2(p.x + 6, p.y - 2)])
			draw_polyline(roof, col, sw, true)
			draw_circle(Vector2(p.x - 5.5, p.y + 6.5), 2.5, col)
			draw_circle(Vector2(p.x + 5.5, p.y + 6.5), 2.5, col)
		"vehicle_panel":
			draw_arc(p, 8.5, deg_to_rad(-55.0), deg_to_rad(235.0), 20, col, sw + 0.2, true)
			draw_line(p + Vector2(0, -10.5), p + Vector2(0, -1.0), col, sw + 0.3, true)
		"commands":
			draw_line(Vector2(p.x - 9, p.y - 6), Vector2(p.x + 9, p.y - 6), col, sw, true)
			draw_circle(Vector2(p.x - 3, p.y - 6), 2.6, col)
			draw_line(Vector2(p.x - 9, p.y), Vector2(p.x + 9, p.y), col, sw, true)
			draw_circle(Vector2(p.x + 4, p.y), 2.6, col)
			draw_line(Vector2(p.x - 9, p.y + 6), Vector2(p.x + 9, p.y + 6), col, sw, true)
			draw_circle(Vector2(p.x - 1, p.y + 6), 2.6, col)
		"couplers":
			draw_arc(p + Vector2(-4.5, 0.0), 5.5, deg_to_rad(60.0), deg_to_rad(300.0), 14, col, sw, true)
			draw_arc(p + Vector2(4.5, 0.0), 5.5, deg_to_rad(-120.0), deg_to_rad(120.0), 14, col, sw, true)
			draw_line(p + Vector2(-3.5, 0.0), p + Vector2(3.5, 0.0), col, sw + 0.2, true)
		"drivetrain", "drive_mode", "drive_range", "drive_wheels", "drive_axles", "drive_tc", "drive_abs":
			draw_line(p + Vector2(0, -7), p + Vector2(0, 7), col, sw)
			for y in [-7, 7]:
				draw_line(p + Vector2(-8, y), p + Vector2(8, y), col, sw)
				for x in [-9, 9]: draw_rect(Rect2(p + Vector2(x - 2, y - 3), Vector2(4, 6)), col)
		"switch_car", "fc_switch_car":
			draw_line(Vector2(p.x - 9, p.y - 3.5), Vector2(p.x + 9, p.y - 3.5), col, sw, true)
			draw_line(Vector2(p.x + 5, p.y - 7.5), Vector2(p.x + 9, p.y - 3.5), col, sw, true)
			draw_line(Vector2(p.x + 5, p.y + 0.5), Vector2(p.x + 9, p.y - 3.5), col, sw, true)
			draw_line(Vector2(p.x + 9, p.y + 4.5), Vector2(p.x - 9, p.y + 4.5), col, sw, true)
			draw_line(Vector2(p.x - 5, p.y + 0.5), Vector2(p.x - 9, p.y + 4.5), col, sw, true)
			draw_line(Vector2(p.x - 5, p.y + 8.5), Vector2(p.x - 9, p.y + 4.5), col, sw, true)
		"lift_car", "fc_lift_car":
			draw_line(Vector2(p.x, p.y - 10), Vector2(p.x, p.y + 10), col, sw, true)
			draw_line(Vector2(p.x - 10, p.y), Vector2(p.x + 10, p.y), col, sw, true)
			draw_polyline(PackedVector2Array([Vector2(p.x - 3.5, p.y - 6.5), Vector2(p.x, p.y - 10), Vector2(p.x + 3.5, p.y - 6.5)]), col, sw, true)
			draw_polyline(PackedVector2Array([Vector2(p.x - 3.5, p.y + 6.5), Vector2(p.x, p.y + 10), Vector2(p.x + 3.5, p.y + 6.5)]), col, sw, true)
			draw_polyline(PackedVector2Array([Vector2(p.x - 6.5, p.y - 3.5), Vector2(p.x - 10, p.y), Vector2(p.x - 6.5, p.y + 3.5)]), col, sw, true)
			draw_polyline(PackedVector2Array([Vector2(p.x + 6.5, p.y - 3.5), Vector2(p.x + 10, p.y), Vector2(p.x + 6.5, p.y + 3.5)]), col, sw, true)
		"free_cam":
			draw_rect(Rect2(p.x - 10, p.y - 6, 14, 12), col, false, sw)
			draw_polyline(PackedVector2Array([Vector2(p.x + 4, p.y - 3), Vector2(p.x + 10, p.y - 6), Vector2(p.x + 10, p.y + 6), Vector2(p.x + 4, p.y + 3)]), col, sw, true)
			draw_circle(Vector2(p.x - 3, p.y), 2.5, col)
		"clean_hud":
			draw_rect(Rect2(p.x - 10, p.y - 7, 20, 14), col, false, sw)
			draw_line(p + Vector2(-10, 10), p + Vector2(10, -10), col, sw, true)
		"photo_mode":
			draw_rect(Rect2(p.x - 10, p.y - 5.5, 20, 13.5), col, false, sw)
			draw_polyline(PackedVector2Array([Vector2(p.x - 5, p.y - 5.5), Vector2(p.x - 3, p.y - 9), Vector2(p.x + 3, p.y - 9), Vector2(p.x + 5, p.y - 5.5)]), col, sw, true)
			draw_arc(Vector2(p.x, p.y + 1.2), 4.0, 0.0, TAU, 16, col, sw, true)
			draw_circle(Vector2(p.x + 6.5, p.y - 2.2), 1.3, col)
		"fc_teleport_car":
			draw_line(Vector2(p.x, p.y - 10), Vector2(p.x, p.y + 4), col, sw, true)
			draw_polyline(PackedVector2Array([Vector2(p.x - 4.5, p.y - 0.5), Vector2(p.x, p.y + 4), Vector2(p.x + 4.5, p.y - 0.5)]), col, sw, true)
			draw_arc(Vector2(p.x, p.y + 7), 7.5, deg_to_rad(190.0), deg_to_rad(350.0), 12, col, sw, true)
		"fc_set_spawn":
			draw_circle(Vector2(p.x, p.y - 3.5), 5.0, col, false, sw)
			draw_circle(Vector2(p.x, p.y - 3.5), 1.8, col)
			draw_polyline(PackedVector2Array([Vector2(p.x - 4.5, p.y - 0.5), Vector2(p.x, p.y + 9.5), Vector2(p.x + 4.5, p.y - 0.5)]), col, sw, true)
		"fc_spawn_here":
			draw_rect(Rect2(p.x - 10, p.y - 1, 16, 6), col, false, sw)
			draw_line(Vector2(p.x + 6, p.y - 9), Vector2(p.x + 6, p.y - 3), col, sw, true)
			draw_line(Vector2(p.x + 3, p.y - 6), Vector2(p.x + 9, p.y - 6), col, sw, true)
			draw_circle(Vector2(p.x - 6, p.y + 6.5), 2.2, col)
			draw_circle(Vector2(p.x + 2, p.y + 6.5), 2.2, col)
		"fc_slowmo":
			draw_circle(p, 8.5, col, false, sw)
			draw_line(p, p + Vector2(0, -5), col, sw, true)
			draw_line(p, p + Vector2(4.5, 2.0), col, sw, true)
		"fc_return_car":
			draw_rect(Rect2(p.x - 9, p.y - 1, 18, 7), col, false, sw)
			draw_polyline(PackedVector2Array([Vector2(p.x - 5, p.y - 1), Vector2(p.x - 2.5, p.y - 6), Vector2(p.x + 2.5, p.y - 6), Vector2(p.x + 5, p.y - 1)]), col, sw, true)
			draw_circle(Vector2(p.x - 5, p.y + 7.5), 2.2, col)
			draw_circle(Vector2(p.x + 5, p.y + 7.5), 2.2, col)
		"disassemble":
			draw_rect(Rect2(p.x - 9, p.y - 8, 7, 6), col, false, sw)
			draw_rect(Rect2(p.x + 2, p.y - 8, 7, 6), col, false, sw)
			draw_rect(Rect2(p.x - 9, p.y + 2, 7, 6), col, false, sw)
			draw_rect(Rect2(p.x + 2, p.y + 2, 7, 6), col, false, sw)
		"explode":
			for k in range(8):
				var ang := float(k) * (TAU / 8.0)
				var r0 := 3.5 if (k % 2 == 0) else 5.0
				var r1 := 10.5 if (k % 2 == 0) else 8.5
				draw_line(p + Vector2(cos(ang), sin(ang)) * r0, p + Vector2(cos(ang), sin(ang)) * r1, col, sw, true)
			draw_circle(p, 2.2, col)
		"delete_car":
			draw_line(p + Vector2(-7, -7), p + Vector2(7, 7), col, sw + 0.4, true)
			draw_line(p + Vector2(7, -7), p + Vector2(-7, 7), col, sw + 0.4, true)
		"maps":
			var pts := PackedVector2Array([
				Vector2(p.x - 9, p.y - 6), Vector2(p.x - 3, p.y - 8), Vector2(p.x + 3, p.y - 6), Vector2(p.x + 9, p.y - 8),
				Vector2(p.x + 9, p.y + 6), Vector2(p.x + 3, p.y + 8), Vector2(p.x - 3, p.y + 6), Vector2(p.x - 9, p.y + 8),
				Vector2(p.x - 9, p.y - 6)
			])
			draw_polyline(pts, col, sw, true)

func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.04, 0.05, 0.06, 0.56), true)

	var c := size * 0.5
	var n := items.size()
	if n <= 0:
		return
	var step := TAU / float(n)
	var gap := 0.020
	var font := RixofUI.ui_bold_font()
	var font_reg := RixofUI.ui_font()

	for i in range(n):
		var it: Dictionary = items[i]
		var enabled: bool = bool(it.get("enabled", true))
		var is_active: bool = bool(it.get("active", false))
		var is_hov: bool = (hovered_idx == i and enabled)
		var a_mid := -PI * 0.5 + float(i) * step
		var a0 := a_mid - step * 0.5 + gap
		var a1 := a_mid + step * 0.5 - gap

		var bg := RixofUI.graphite(0.95)
		var accent_arc := Color(0, 0, 0, 0)
		if not enabled:
			bg = RixofUI.graphite(0.56)
		elif is_hov:
			bg = Color(0.155, 0.172, 0.205, 0.98)
			accent_arc = RixofUI.COL_ACCENT
		elif is_active:
			bg = Color(0.135, 0.150, 0.180, 0.97)
			accent_arc = Color(RixofUI.COL_ACCENT.r, RixofUI.COL_ACCENT.g, RixofUI.COL_ACCENT.b, 0.85)

		var r_out := OUTER_RADIUS + (5.0 if is_hov else 0.0)
		_draw_wedge(c, INNER_RADIUS + 6.0, r_out, a0, a1, bg, accent_arc)

		var r_icon := lerpf(INNER_RADIUS + 6.0, r_out, 0.42)
		var r_text := lerpf(INNER_RADIUS + 6.0, r_out, 0.72)
		var icon_pos := c + Vector2(cos(a_mid), sin(a_mid)) * r_icon
		var text_pos := c + Vector2(cos(a_mid), sin(a_mid)) * r_text
		var fg := RixofUI.COL_ACCENT if ((is_active or is_hov) and enabled) else (RixofUI.COL_TEXT if enabled else RixofUI.COL_TEXT_MUTED)

		if menu_page == "drivetrain":
			var anchor := c + Vector2(cos(a_mid), sin(a_mid)) * lerpf(INNER_RADIUS, r_out, 0.53)
			icon_pos = anchor - Vector2(0, 12)
			text_pos = anchor + Vector2(0, 16)
			if not enabled: fg = Color(0.68, 0.72, 0.79)
		_draw_slice_icon(str(it["id"]), icon_pos, fg)

		var lbl: String = Loc.tr_text(str(it["label"]))
		var max_chord_w: float = maxf(66.0, 2.0 * r_text * sin(maxf(0.14, (step - gap * 2.0) * 0.46)) - 10.0)
		var fsize: int = 12
		var single_w: float = font.get_string_size(lbl, HORIZONTAL_ALIGNMENT_CENTER, -1, fsize).x
		if single_w <= max_chord_w:
			draw_string(font, text_pos + Vector2(-single_w * 0.5, 4.0), lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize, fg)
		elif lbl.find(" ") != -1:
			var words: PackedStringArray = lbl.split(" ", false)
			var best_l1: String = words[0]
			var best_l2: String = " ".join(words.slice(1))
			if words.size() >= 3:
				best_l1 = words[0] + " " + words[1]
				best_l2 = " ".join(words.slice(2))
			var f2: int = 11
			while f2 > 9:
				var w1 := font.get_string_size(best_l1, HORIZONTAL_ALIGNMENT_CENTER, -1, f2).x
				var w2 := font.get_string_size(best_l2, HORIZONTAL_ALIGNMENT_CENTER, -1, f2).x
				if maxf(w1, w2) <= max_chord_w:
					break
				f2 -= 1
			var lw1 := font.get_string_size(best_l1, HORIZONTAL_ALIGNMENT_CENTER, -1, f2).x
			var lw2 := font.get_string_size(best_l2, HORIZONTAL_ALIGNMENT_CENTER, -1, f2).x
			draw_string(font, text_pos + Vector2(-lw1 * 0.5, -2.0), best_l1, HORIZONTAL_ALIGNMENT_LEFT, -1, f2, fg)
			draw_string(font, text_pos + Vector2(-lw2 * 0.5, float(f2) + 1.0), best_l2, HORIZONTAL_ALIGNMENT_LEFT, -1, f2, fg)
		else:
			while fsize > 9 and font.get_string_size(lbl, HORIZONTAL_ALIGNMENT_CENTER, -1, fsize).x > max_chord_w:
				fsize -= 1
			var tw := font.get_string_size(lbl, HORIZONTAL_ALIGNMENT_CENTER, -1, fsize).x
			draw_string(font, text_pos + Vector2(-tw * 0.5, 4.0), lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize, fg)

	if menu_page == "drivetrain" and hovered_idx >= 0 and hovered_idx < n:
		var hint := Loc.tr_text(str(items[hovered_idx].get("hint", "")))
		if not hint.is_empty():
			var width := minf(size.x - 24, font_reg.get_string_size(hint, HORIZONTAL_ALIGNMENT_LEFT, -1, 14).x + 32)
			var rect := Rect2(Vector2(c.x - width * 0.5, c.y + OUTER_RADIUS + 12), Vector2(width, 32))
			draw_style_box(RixofUI.box(RixofUI.graphite(0.95), 14, 0, 0, 0, 0), rect)
			draw_string(font_reg, rect.position + Vector2(0, 21), hint, HORIZONTAL_ALIGNMENT_CENTER, width, 14, RixofUI.COL_TEXT)

	# Matte rounded center hub: BACK arrow on sub-menus, crisp X on Root/FreeCam
	var hub_col := RixofUI.COL_ACCENT if hovered_idx == -2 else RixofUI.COL_GRAPHITE
	var hub_fg := RixofUI.COL_TEXT_DARK if hovered_idx == -2 else RixofUI.COL_TEXT
	draw_circle(c, INNER_RADIUS, hub_col, true, -1, true)
	if menu_page not in ["root", "freecam"]:
		draw_line(c + Vector2(9, -4), c + Vector2(-9, -4), hub_fg, 2.5, true)
		draw_polyline(PackedVector2Array([c + Vector2(-2, -10), c + Vector2(-9, -4), c + Vector2(-2, 2)]), hub_fg, 2.5, true)
		var back_lbl := Loc.tr_text("BACK")
		var back_w := font.get_string_size(back_lbl, HORIZONTAL_ALIGNMENT_CENTER, -1, 11).x
		draw_string(font, c + Vector2(-back_w * 0.5, 20.0), back_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, hub_fg)
	else:
		draw_line(c + Vector2(-9, -9), c + Vector2(9, 9), hub_fg, 2.5, true)
		draw_line(c + Vector2(9, -9), c + Vector2(-9, 9), hub_fg, 2.5, true)
