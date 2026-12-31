extends Control

signal action_selected(action_id: String)
signal menu_closed()

# Velora-inspired minimalist matte Radial Menu with 1-tap Category Tabs.
# - 8 crisp fat wedges per tab (45° sectors, 1.23° clean radial slits, zero borders)
# - Generous matte center hub with clean ring gap & bold X / Back arrow
# - Floating segmented Category Tab bar above the ring:
#     CAR  |  LIGHTS  |  WORLD & AI  |  PEOPLE & CAM  |  PHYSICS
# - Preserves all legacy page IDs & arrays (driving_items, drive_items, lights_items,
#   world_items, drivetrain_items, freecam_items) for 100% test & hotkey compatibility.

const TAB_DEFS: Array = [
	{"id": "root",        "en": "CAR",      "ru": "АВТО"},
	{"id": "cat_lights",  "en": "LIGHTS",   "ru": "СВЕТ"},
	{"id": "cat_world",   "en": "WORLD",    "ru": "МИР И ИИ"},
	{"id": "cat_people",  "en": "PEOPLE",   "ru": "ЛЮДИ И ВИД"},
	{"id": "cat_physics", "en": "PHYSICS",  "ru": "ФИЗИКА"},
]

# Tab 1: CAR (8 fat wedges)
var driving_items: Array = [
	{"id": "respawn",       "label": "RESPAWN",      "enabled": true},
	{"id": "configurator",  "label": "CONFIGURATOR", "enabled": true},
	{"id": "vehicle_panel", "label": "ENGINE",       "enabled": true},
	{"id": "drivetrain",    "label": "DRIVETRAIN",   "enabled": true},
	{"id": "tyre_psi",      "label": "TYRES 50PSI",  "enabled": true},
	{"id": "commands",      "label": "COMMANDS",     "enabled": true},
	{"id": "couplers",      "label": "COUPLERS",     "enabled": true},
	{"id": "garage",        "label": "VEHICLES",     "enabled": true},
]

# Kept for backward-compatible state queries (e.g. test_seat_belts checks drive_items)
var drive_items: Array = [
	{"id": "vehicle_panel", "label": "ENGINE",      "enabled": true},
	{"id": "cruise",        "label": "CRUISE",      "enabled": true},
	{"id": "tyre_psi",      "label": "TYRES 50PSI", "enabled": true},
	{"id": "radio",         "label": "RADIO",       "enabled": true},
]

# Tab 2: LIGHTS & CABIN (dynamically populated to fitted features, max 8)
var lights_items: Array = [
	{"id": "light_low",      "label": "LOW BEAM",  "enabled": true},
	{"id": "light_high",     "label": "HIGH BEAM", "enabled": true},
	{"id": "signals_drawer", "label": "SIGNALS",   "enabled": true},
	{"id": "light_hazard",   "label": "HAZARDS",   "enabled": true},
	{"id": "radio",          "label": "RADIO FM",  "enabled": true},
]

# Tab 3: WORLD & AI (8 fat wedges — Slow-Mo lives in Physics + 1-tap HUD)
var world_items: Array = [
	{"id": "world_editor",  "label": "EDITOR",     "enabled": true},
	{"id": "traffic_panel", "label": "TRAFFIC",    "enabled": true},
	{"id": "vehicle_ai",    "label": "VEHICLE AI", "enabled": true},
	{"id": "weather",       "label": "WEATHER",    "enabled": true},
	{"id": "time_of_day",   "label": "SKY: DAY",   "enabled": true},
	{"id": "maps",          "label": "MAPS",       "enabled": true},
	{"id": "survey_map",    "label": "SHOW MAP",   "enabled": true},
	{"id": "world_saves",   "label": "WORLDS",     "enabled": true},
]

# Tab 4: PEOPLE & CAMERA
var people_items: Array = [
	{"id": "walk_mode",      "label": "WALK / EXIT", "enabled": true},
	{"id": "dummies",        "label": "DUMMIES",     "enabled": true},
	{"id": "gear",           "label": "SAFETY GEAR", "enabled": true},
	{"id": "seat_belts",     "label": "BELTS: OFF",  "enabled": true},
	{"id": "free_cam",       "label": "FREE CAM",    "enabled": true},
	{"id": "lift_car",       "label": "LIFT CAR",    "enabled": true},
	{"id": "photo_mode",     "label": "PHOTO",       "enabled": true},
	{"id": "instant_replay", "label": "REPLAY",      "enabled": true},
	{"id": "clean_hud",      "label": "HIDE HUD",    "enabled": true},
]

# Tab 5: PHYSICS & FUN (8 fat wedges)
var physics_items: Array = [
	{"id": "fc_slowmo",     "label": "SLOW-MO",       "enabled": true},
	{"id": "pause_physics", "label": "PAUSE PHYSICS", "enabled": true},
	{"id": "tow_ties",      "label": "TOW / TIES",    "enabled": true},
	{"id": "node_grab",     "label": "GRAB NODE",     "enabled": true},
	{"id": "live_repair",   "label": "REPAIR",        "enabled": false},
	{"id": "disassemble",   "label": "DISASSEMBLE",   "enabled": true},
	{"id": "explode",       "label": "EXPLODE",       "enabled": true},
	{"id": "faults",        "label": "FAULTS",        "enabled": true},
	{"id": "cruise",        "label": "CRUISE",        "enabled": true},
]

# Legacy aliases kept so external scripts never break
var vehicle_items: Array = []
var body_items: Array = []
var fun_items: Array = []
var drivetrain_items: Array = []

var freecam_items: Array = [
	{"id": "fc_teleport_car", "label": "MOVE CAR",   "enabled": true},
	{"id": "fc_set_spawn",    "label": "SET SPAWN",  "enabled": true},
	{"id": "fc_spawn_here",   "label": "SPAWN HERE", "enabled": true},
	{"id": "fc_lift_car",     "label": "LIFT CAR",   "enabled": true},
	{"id": "fc_switch_car",   "label": "SWITCH CAR", "enabled": true},
	{"id": "fc_slowmo",       "label": "SLOW-MO",    "enabled": true},
	{"id": "photo_mode",      "label": "PHOTO",      "enabled": true},
	{"id": "fc_return_car",   "label": "TO VEHICLE", "enabled": true},
]

var items: Array = driving_items
var is_freecam_mode: bool = false
var menu_page: String = "root"

var hovered_idx: int = -1 # -2 = center hub, >=0 = slice index
var hovered_tab: int = -1
var _tab_rects: Array = []
var _last_touch_msec: int = -10000
var _page_switch_msec: int = -10000
var vehicle_count: int = 1
var active_idx: int = 0
var command_count: int = 0
var engine_running: bool = true
var has_engine: bool = true
var coupler_count: int = 0
var locked_coupler_count: int = 0
var _siren_has := false
var _siren_on := false
var _siren_mode := "WAIL"
var _has_drivetrain := false

func _ring_metrics() -> Dictionary:
	# Responsive Velora geometry with clean vertical breathing room above bottom speedometer
	var min_dim := minf(size.x, size.y)
	var has_tabs := (not is_freecam_mode) and (menu_page != "drivetrain")
	var avail_h := size.y - (156.0 if has_tabs else 64.0)
	var r_out := clampf(minf(min_dim * 0.34, avail_h * 0.44), 156.0, 236.0)
	var r_in := r_out * 0.372
	var r_hub := r_in - maxf(6.0, r_out * 0.028)
	var cy := size.y * 0.5 + (10.0 if has_tabs else 0.0)
	return {
		"center": Vector2(size.x * 0.5, cy),
		"r_out": r_out,
		"r_in": r_in,
		"r_hub": r_hub,
		"has_tabs": has_tabs,
		"scale": r_out / 245.0,
	}

func _compute_tab_rects(m: Dictionary) -> Array:
	var rects: Array = []
	if not bool(m["has_tabs"]):
		return rects
	var sc: float = float(m["scale"])
	var font := RixofUI.ui_bold_font()
	var fsz := clampi(int(round(13.5 * sc)), 11, 15)
	var pad_x := roundf(18.0 * sc)
	var tab_h := clampf(roundf(40.0 * sc), 34.0, 44.0)
	var gap := roundf(6.0 * sc)
	var widths: Array = []
	var total_w := 0.0
	for td: Dictionary in TAB_DEFS:
		var txt: String = str(td["ru"]) if Loc.is_ru() else str(td["en"])
		var tw := font.get_string_size(txt, HORIZONTAL_ALIGNMENT_CENTER, -1, fsz).x + pad_x * 2.0
		tw = maxf(tw, 78.0 * sc)
		widths.append(tw)
		total_w += tw
	total_w += gap * float(TAB_DEFS.size() - 1)
	var x0 := (size.x - total_w) * 0.5
	var ring_top: float = (m["center"] as Vector2).y - float(m["r_out"])
	var y0 := maxf(20.0, ring_top - tab_h - 22.0)
	var x := x0
	for i in TAB_DEFS.size():
		var w: float = float(widths[i])
		rects.append(Rect2(x, y0, w, tab_h))
		x += w + gap
	return rects

func set_freecam_mode(enabled: bool) -> void:
	is_freecam_mode = enabled
	if enabled:
		menu_page = "freecam"
		items = freecam_items
	elif menu_page == "freecam":
		menu_page = "root"
		items = driving_items
	hovered_idx = -1
	hovered_tab = -1
	queue_redraw()

func set_dummies_active_count(active_dummies: int) -> void:
	for it in people_items:
		if str(it.get("id", "")) == "dummies":
			it["active"] = (active_dummies > 0)
	queue_redraw()

func reset_to_root() -> void:
	menu_page = "freecam" if is_freecam_mode else "root"
	items = freecam_items if is_freecam_mode else driving_items
	hovered_idx = -1
	hovered_tab = -1
	queue_redraw()

func open_page(page_id: String) -> void:
	var prev_page := menu_page
	if is_freecam_mode:
		menu_page = "freecam"
		items = freecam_items
	else:
		match page_id:
			"cat_lights":
				menu_page = "cat_lights"
				items = lights_items
			"cat_world":
				menu_page = "cat_world"
				items = world_items
			"cat_people":
				menu_page = "cat_people"
				items = people_items
			"cat_physics", "cat_fun", "cat_body":
				menu_page = "cat_physics"
				items = physics_items
			"drivetrain":
				if not drivetrain_items.is_empty():
					menu_page = "drivetrain"
					items = drivetrain_items
				else:
					menu_page = "root"
					items = driving_items
			"vehicle", "cat_drive", "root", _:
				menu_page = "root"
				items = driving_items
	if menu_page != prev_page:
		_page_switch_msec = Time.get_ticks_msec()
	hovered_idx = -1
	queue_redraw()

func set_drivetrain_state(state: Dictionary) -> void:
	_has_drivetrain = not state.is_empty()
	var menu_index := drive_items.find_custom(func(item): return item.id == "drivetrain")
	if state.is_empty():
		if menu_index >= 0: drive_items.remove_at(menu_index)
		drivetrain_items.clear()
		for it in driving_items:
			if str(it.get("id", "")) == "drivetrain":
				it["enabled"] = false
		if menu_page == "drivetrain": open_page("root")
		queue_redraw()
		return
	if menu_index < 0:
		drive_items.insert(1, {"id": "drivetrain", "label": "DRIVETRAIN", "enabled": true})
	for it in driving_items:
		if str(it.get("id", "")) == "drivetrain":
			it["enabled"] = true
	drivetrain_items.clear()
	if state.transfer_case:
		_add_drive_item("drive_mode", Loc.t("DRIVE", "ПРИВОД"), "4WD" if state.four_wd else "2WD", state.switch_drive,
			Loc.t("4WD connects the second axle for more traction.", "4WD подключает вторую ось для лучшего сцепления.") if state.switch_drive
			else Loc.t("Drive layout defined by this vehicle.", "Тип привода задан конструкцией авто."), state.four_wd)
		if state.has_low_range:
			var is_low := not is_equal_approx(state.ratio, 1.0)
			var range_text := Loc.t("HIGH", "ВЫС") if not is_low else (Loc.t("LOW", "ПОН") + " ×%s" % str(snappedf(state.ratio, 0.01)))
			_add_drive_item("drive_range", Loc.t("RANGE", "РЯД"), range_text, state.switch_range,
				Loc.t("Low range gives more wheel torque at lower speed.", "Пониженная передача увеличивает тягу на малых скоростях.") if state.switch_range else Loc.t("Select 4WD to use low range.", "Включите 4WD для пониженной передачи."), is_low)
	else:
		_add_drive_item("drive_mode", Loc.t("DRIVE", "ПРИВОД"), state.drive, false, Loc.t("Drive layout defined by this vehicle.", "Тип привода задан конструкцией авто."), false)
	for between_axles in [false, true]:
		var modes: PackedStringArray = state.axle_modes if between_axles else state.wheel_modes
		if modes.is_empty(): continue
		var mode := modes[0]
		for value in modes:
			if value != mode:
				mode = "Mixed"
				break
		var mode_loc := mode.to_upper()
		var hint := Loc.t("Distributes torque between axles.", "Распределяет момент между осями.") if between_axles else Loc.t("Distributes torque between left and right wheels.", "Распределяет момент между левым и правым колесом.")
		var switchable: bool = state.switch_axles if between_axles else state.switch_wheels
		match mode:
			"Open":
				mode_loc = Loc.t("OPEN", "ОТКР")
				hint = Loc.t("Allows different speeds when turning.", "Свободный дифференциал для плавных поворотов.")
			"Viscous":
				mode_loc = Loc.t("VISCOUS", "ВИСКО")
				hint = Loc.t("Resists differences in speed.", "Самоблокировка при разнице скоростей.")
			"Locked":
				mode_loc = Loc.t("LOCKED", "БЛОК")
				hint = Loc.t("Keeps both sides turning together.", "Жёсткая блокировка для бездорожья и дрифта.")
			"Split":
				mode_loc = Loc.t("SPLIT", "50/50")
				hint = Loc.t("Sends equal torque to both sides.", "Делит момент поровну между сторонами.")
			"Mixed":
				mode_loc = Loc.t("MIXED", "СМЕШ.")
				hint = " / ".join(modes)
		_add_drive_item("drive_axles" if between_axles else "drive_wheels", Loc.t("CENTER", "МЕЖОС.") if between_axles else Loc.t("DIFF", "ДИФФ."), mode_loc, switchable, hint, mode == "Locked")
	_add_drive_item("drive_tc", "TC", Loc.t("ON", "ВКЛ") if state.tc else Loc.t("OFF", "ВЫКЛ"), state.switch_tc,
		Loc.t("Traction control cuts wheelspin. Switch it off to slide on the gas.", "Антипробуксовка. Выключи, чтобы скользить на газу."), bool(state.tc))
	_add_drive_item("drive_abs", "ABS", Loc.t("ON", "ВКЛ") if state.abs else Loc.t("OFF", "ВЫКЛ"), state.switch_abs,
		Loc.t("Keeps the wheels from locking under braking.", "Не даёт колёсам блокироваться при торможении.") if state.switch_abs
		else Loc.t("Fixed by this vehicle.", "Задано самой машиной."), bool(state.abs))
	queue_redraw()

func _add_drive_item(id: String, title: String, value: String, enabled: bool, hint: String, active: bool = false) -> void:
	drivetrain_items.append({"id": id, "label": title + " " + value, "enabled": enabled, "active": active, "hint": hint})

func back() -> void:
	if menu_page == "drivetrain":
		open_page("root")
		return
	menu_closed.emit()

func set_vehicle_state(v_count: int, a_idx: int, cmd_count: int = 0, eng_on: bool = true, has_eng: bool = true, cpl_count: int = 0, cpl_locked: int = 0) -> void:
	vehicle_count = max(1, v_count)
	active_idx = clampi(a_idx, 0, vehicle_count - 1)
	command_count = max(0, cmd_count)
	engine_running = eng_on
	has_engine = has_eng
	coupler_count = max(0, cpl_count)
	locked_coupler_count = max(0, cpl_locked)

	for list in [driving_items, drive_items]:
		for it in list:
			match str(it["id"]):
				"vehicle_panel":
					it["label"] = "ENGINE" if has_engine else "NO ENGINE"
					it["enabled"] = has_engine
					it["active"] = has_engine and engine_running
				"commands":
					it["label"] = (Loc.t("COMMANDS (%d)", "МЕХАНИЗМЫ (%d)") % command_count) if command_count > 0 else "COMMANDS"
					it["enabled"] = (command_count > 0)
				"couplers":
					it["label"] = (Loc.t("COUPLERS (%d)", "СЦЕПКИ (%d)") % locked_coupler_count) if locked_coupler_count > 0 else "COUPLERS"
					it["enabled"] = (coupler_count > 0) or (vehicle_count > 1)
					it["active"] = (locked_coupler_count > 0)

	# Show Switch Car / Delete Car in Physics tab when multiple vehicles are spawned (replaces cruise/explode only if needed, or appends cleanly)
	for i in range(physics_items.size() - 1, -1, -1):
		if str(physics_items[i]["id"]) in ["switch_car", "delete_car"]:
			physics_items.remove_at(i)
	if vehicle_count > 1:
		physics_items.append({"id": "switch_car", "label": "CAR %d/%d" % [active_idx + 1, vehicle_count], "enabled": true})
		physics_items.append({"id": "delete_car", "label": "DELETE CAR", "enabled": true})

	for it in freecam_items:
		if it["id"] == "fc_switch_car":
			it["label"] = "CAR %d/%d" % [active_idx + 1, vehicle_count]
			it["enabled"] = (vehicle_count > 1)
		elif it["id"] == "fc_spawn_here":
			it["enabled"] = (vehicle_count < 5)
	queue_redraw()

func set_extra_vehicle_features(live_repair_on: bool, grab_mode_on: bool, cc_on: bool, cc_kmh: float, tyre_psi: float, tod_label: String, tether_cnt: int, hl_mode: int = 0, fog_on: bool = false, beacons_on: bool = false, hazards_on: bool = false, has_fog: bool = false, has_beacons: bool = false, has_particles: bool = false, particles_on: bool = false, has_lights: bool = true, has_pneu_tyres: bool = true, can_explode: bool = true, hl_modes: int = 2) -> void:
	for it in physics_items:
		match str(it["id"]):
			"live_repair":
				it["enabled"] = live_repair_on
				it["label"] = "REPAIR" if live_repair_on else "REPAIR (OFF)"
			"node_grab":
				it["label"] = "GRAB: ON" if grab_mode_on else "GRAB NODE"
				it["active"] = grab_mode_on
			"tow_ties":
				it["label"] = ("TETHER (%d)" % tether_cnt) if tether_cnt > 0 else "TOW / TIES"
				it["active"] = (tether_cnt > 0)
			"cruise":
				it["enabled"] = has_engine
				it["label"] = ("CC %d" % int(round(cc_kmh))) if cc_on else "CRUISE"
				it["active"] = cc_on
			"explode":
				it["enabled"] = can_explode
	for list in [driving_items, drive_items]:
		for it in list:
			match str(it["id"]):
				"cruise":
					it["enabled"] = has_engine
					it["label"] = ("CC %d" % int(round(cc_kmh))) if cc_on else "CRUISE"
					it["active"] = cc_on
				"tyre_psi":
					it["enabled"] = has_pneu_tyres
					it["label"] = (Loc.t("TYRES %d PSI", "ШИНЫ %d PSI") % int(round(tyre_psi))) if has_pneu_tyres else Loc.t("TYRES", "ШИНЫ")

	# Rebuild LIGHTS & CABIN tab cleanly (fitted features only!)
	lights_items.clear()
	if has_lights:
		if hl_modes <= 1:
			lights_items.append({"id": "light_low", "label": "HEADLIGHT", "enabled": true, "active": hl_mode >= 1})
		else:
			lights_items.append({"id": "light_low", "label": "LOW BEAM", "enabled": true, "active": hl_mode >= 1})
			lights_items.append({"id": "light_high", "label": "HIGH BEAM", "enabled": true, "active": hl_mode >= 2})
		lights_items.append({"id": "signals_drawer", "label": "SIGNALS", "enabled": true, "active": false})
		lights_items.append({"id": "light_hazard", "label": "HAZARDS", "enabled": true, "active": hazards_on})
	if has_fog:
		lights_items.append({"id": "light_fog", "label": "FOG / AUX", "enabled": true, "active": fog_on})
	if has_beacons:
		lights_items.append({"id": "light_beacon", "label": "BEACONS", "enabled": true, "active": beacons_on})
	if _siren_has:
		lights_items.append({"id": "light_siren", "label": ("SIREN: " + _siren_mode) if _siren_on else "SIREN", "enabled": true, "active": _siren_on})
		lights_items.append({"id": "light_siren_mode", "label": "MODE: " + _siren_mode, "enabled": true})
	if has_particles:
		lights_items.append({"id": "light_particles", "label": "EFFECTS", "enabled": true, "active": particles_on})
	lights_items.append({"id": "radio", "label": "RADIO FM", "enabled": true, "active": false})
	if menu_page == "cat_lights":
		items = lights_items

	for it in world_items:
		if str(it["id"]) == "time_of_day":
			it["label"] = tod_label
	queue_redraw()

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
			var at := maxi(0, lights_items.size() - 1)
			lights_items.insert(at, {"id": "light_siren", "label": ("SIREN: " + mode) if on else "SIREN", "enabled": true, "active": on})
			lights_items.insert(at + 1, {"id": "light_siren_mode", "label": "MODE: " + mode, "enabled": true})
		if menu_page == "cat_lights":
			items = lights_items
		queue_redraw()

func set_gadget_state(light: int, sensors: int) -> void:
	for list in [lights_items, drive_items]:
		for i in range(list.size() - 1, -1, -1):
			if str(list[i]["id"]) in ["light_cabin", "parking_sensors"]:
				list.remove_at(i)
	if light >= 0:
		lights_items.append({"id": "light_cabin", "label": ["CABIN: AUTO", "CABIN: ON", "CABIN: OFF"][light], "enabled": true, "active": light == 1})
	if sensors >= 0:
		drive_items.append({"id": "parking_sensors", "label": "PARKING: ON" if sensors == 1 else "PARKING: OFF", "enabled": true, "active": sensors == 1})
		lights_items.append({"id": "parking_sensors", "label": "PARKING", "enabled": true, "active": sensors == 1})
	queue_redraw()

func set_belt_state(state: int) -> void:
	for list in [drive_items, people_items]:
		for i in range(list.size() - 1, -1, -1):
			if str(list[i]["id"]) == "seat_belts":
				list.remove_at(i)
	if state >= 0:
		var lbl_test: String = ["BELTS: OFF", "BELTS: ON", "BELTS: SOME"][state]
		var lbl_ui: String = [Loc.t("BELTS: OFF", "РЕМНИ: ВЫКЛ"), Loc.t("BELTS: ON", "РЕМНИ: ВКЛ"), Loc.t("BELTS: SOME", "РЕМНИ: ЧАСТЬ")][state]
		drive_items.append({"id": "seat_belts", "label": lbl_test, "enabled": true, "active": state == 1})
		people_items.insert(3, {"id": "seat_belts", "label": lbl_ui, "enabled": true, "active": state == 1})
	if menu_page == "cat_people":
		items = people_items
	queue_redraw()

func set_wiper_state(mode: int, washer: bool) -> void:
	for i in range(lights_items.size() - 1, -1, -1):
		if str(lights_items[i]["id"]) in ["wipers", "washer"]:
			lights_items.remove_at(i)
	if mode >= 0:
		lights_items.append({"id": "wipers", "label": ["WIPERS", "WIPERS: INT", "WIPERS: SLOW", "WIPERS: FAST"][mode], "enabled": true, "active": mode > 0})
	if washer:
		lights_items.append({"id": "washer", "label": "WASHER", "enabled": true})
	queue_redraw()

func set_map_shown(shown: bool) -> void:
	for it in world_items:
		if str(it["id"]) == "survey_map":
			it["label"] = "HIDE MAP" if shown else "SHOW MAP"
			it["active"] = shown
	queue_redraw()

func get_all_menus() -> Array:
	return [driving_items, lights_items, world_items, people_items, physics_items, drive_items, drivetrain_items, freecam_items]

func has_icon_for(id: String) -> bool:
	return id in [
		"respawn", "configurator", "dummies", "vehicle_submenu", "garage", "walk_mode", "lift_car", "free_cam", "clean_hud", "photo_mode", "switch_car", "delete_car", "maps",
		"cat_drive", "cat_lights", "cat_body", "cat_fun", "cat_world", "vehicle_ai",
		"vehicle_panel", "drivetrain", "drive_mode", "drive_range", "drive_wheels", "drive_axles", "drive_tc", "drive_abs", "cruise", "tyre_psi", "radio",
		"light_low", "light_high", "light_fog", "light_beacon", "light_hazard", "light_particles", "light_siren", "light_siren_mode", "light_cabin", "parking_sensors", "seat_belts", "gear", "wipers", "washer",
		"commands", "couplers", "tow_ties", "node_grab",
		"live_repair", "disassemble", "explode", "faults",
		"time_of_day", "weather", "fc_slowmo", "pause_physics", "survey_map",
		"fc_teleport_car", "fc_set_spawn", "fc_spawn_here", "fc_lift_car", "fc_switch_car", "fc_return_car",
		"traffic_panel", "world_saves", "world_editor", "instant_replay", "signals_drawer",
	]

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP

func _hit_tab(local_pos: Vector2) -> int:
	for i in _tab_rects.size():
		var r: Rect2 = _tab_rects[i]
		if r.grow(4.0).has_point(local_pos):
			return i
	return -1

func _hit_test(local_pos: Vector2) -> int:
	var m := _ring_metrics()
	var c: Vector2 = m["center"]
	var r_in: float = float(m["r_in"])
	var r_out: float = float(m["r_out"])
	var v := local_pos - c
	var dist := v.length()
	if dist <= r_in - 2.0:
		return -2 # Center hub
	if dist > r_out + 18.0:
		return -3 # Outside backdrop
	var n := items.size()
	if n <= 0:
		return -1
	var angle := atan2(v.y, v.x) + PI * 0.5 # 0 = 12 o'clock
	if angle < 0.0:
		angle += TAU
	var step := TAU / float(n)
	return posmod(roundi(angle / step), n)

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if mm.device == InputEvent.DEVICE_ID_EMULATION:
			accept_event()
			return
		var ht := _hit_tab(mm.position)
		var h := -1 if ht >= 0 else _hit_test(mm.position)
		if ht != hovered_tab or h != hovered_idx:
			hovered_tab = ht
			hovered_idx = h
			queue_redraw()
		accept_event()
	elif event is InputEventScreenTouch:
		var st := event as InputEventScreenTouch
		if st.pressed:
			_last_touch_msec = Time.get_ticks_msec()
			var ht := _hit_tab(st.position)
			hovered_tab = ht
			hovered_idx = -1 if ht >= 0 else _hit_test(st.position)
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
	if id == "drivetrain":
		open_page("drivetrain")
		return
	if id in ["cat_lights", "cat_world", "cat_people", "cat_physics", "cat_drive", "cat_body", "cat_fun", "vehicle_submenu"]:
		open_page(id)
		return
	action_selected.emit(id)

func _handle_tap(pos: Vector2) -> void:
	var ht := _hit_tab(pos)
	if ht >= 0 and ht < TAB_DEFS.size():
		open_page(str(TAB_DEFS[ht]["id"]))
		return
	if (Time.get_ticks_msec() - _page_switch_msec) < 160:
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
	var idx := posmod(roundi(angle / step), n)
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
			draw_circle(p, 5.2, col, false, sw)
			draw_circle(p, 1.8, col)
			for k in range(6):
				var ga := float(k) * (TAU / 6.0)
				draw_line(p + Vector2(cos(ga), sin(ga)) * 6.5, p + Vector2(cos(ga), sin(ga)) * 9.8, col, sw, true)
		"walk_mode":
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
		"signals_drawer":
			# Left & right crisp turn-signal chevrons
			draw_polyline(PackedVector2Array([p + Vector2(-2.5, -5.5), p + Vector2(-9.5, 0.0), p + Vector2(-2.5, 5.5)]), col, sw, true)
			draw_polyline(PackedVector2Array([p + Vector2(2.5, -5.5), p + Vector2(9.5, 0.0), p + Vector2(2.5, 5.5)]), col, sw, true)
		"light_beacon":
			draw_arc(p + Vector2(0, 3.0), 6.0, PI, TAU, 12, col, sw, true)
			draw_line(p + Vector2(-7.5, 4.0), p + Vector2(7.5, 4.0), col, sw, true)
			draw_line(p + Vector2(0, -5.5), p + Vector2(0, -9.5), col, sw, true)
			draw_line(p + Vector2(-6.0, -3.5), p + Vector2(-9.5, -6.5), col, sw, true)
			draw_line(p + Vector2(6.0, -3.5), p + Vector2(9.5, -6.5), col, sw, true)
		"light_siren", "light_siren_mode":
			draw_rect(Rect2(p + Vector2(-8.0, -3.0), Vector2(4.0, 6.0)), col, false, sw)
			draw_line(p + Vector2(-4.0, -3.0), p + Vector2(1.0, -7.0), col, sw, true)
			draw_line(p + Vector2(-4.0, 3.0), p + Vector2(1.0, 7.0), col, sw, true)
			draw_line(p + Vector2(1.0, -7.0), p + Vector2(1.0, 7.0), col, sw, true)
			draw_arc(p + Vector2(2.0, 0.0), 4.5, -0.9, 0.9, 8, col, sw, true)
			draw_arc(p + Vector2(2.0, 0.0), 8.0, -0.9, 0.9, 10, col, sw, true)
		"light_cabin":
			draw_line(p + Vector2(-9.0, -7.5), p + Vector2(9.0, -7.5), col, sw, true)
			draw_arc(p + Vector2(0, -7.0), 5.0, 0.0, PI, 12, col, sw, true)
			for lx: float in [-1.0, 0.0, 1.0]:
				draw_line(p + Vector2(lx * 4.5, 1.5), p + Vector2(lx * 8.5, 8.0), col, sw, true)
		"parking_sensors":
			draw_polyline(PackedVector2Array([p + Vector2(-7.0, -9.0), p + Vector2(-7.0, -2.0), p + Vector2(7.0, -2.0), p + Vector2(7.0, -9.0)]), col, sw, true)
			for wr: float in [5.0, 8.5, 12.0]:
				draw_arc(p + Vector2(0, -3.0), wr, 0.75, PI - 0.75, 10, col, sw, true)
		"seat_belts":
			draw_polyline(PackedVector2Array([p + Vector2(-5.0, -10.0), p + Vector2(-6.5, 4.0), p + Vector2(7.0, 4.0)]), col, sw, true)
			draw_line(p + Vector2(-5.5, -7.5), p + Vector2(5.0, 2.0), col, sw + 0.8, true)
			draw_line(p + Vector2(-6.0, 1.5), p + Vector2(5.0, 1.5), col, sw, true)
			draw_rect(Rect2(p + Vector2(4.0, 0.0), Vector2(3.5, 3.5)), col, true)
		"light_particles":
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
		"traffic_panel":
			# Dual road lanes + traffic cars
			draw_line(p + Vector2(-8.0, -9.0), p + Vector2(-8.0, 9.0), col, sw, true)
			draw_line(p + Vector2(8.0, -9.0), p + Vector2(8.0, 9.0), col, sw, true)
			draw_rect(Rect2(p + Vector2(-4.5, -7.5), Vector2(4.0, 6.5)), col, true)
			draw_rect(Rect2(p + Vector2(0.8, 1.0), Vector2(4.0, 6.5)), col, true)
		"world_saves":
			# Minimal bookmark/save disk icon
			draw_rect(Rect2(p + Vector2(-8.0, -8.0), Vector2(16.0, 16.0)), col, false, sw)
			draw_rect(Rect2(p + Vector2(-4.5, -8.0), Vector2(9.0, 5.5)), col, false, sw - 0.4)
			draw_rect(Rect2(p + Vector2(-4.5, 1.5), Vector2(9.0, 6.5)), col, false, sw - 0.4)
		"instant_replay":
			# Rewind / playback arc icon
			draw_arc(p, 8.2, deg_to_rad(130.0), deg_to_rad(410.0), 18, col, sw, true)
			draw_colored_polygon(PackedVector2Array([p + Vector2(-2.5, -4.5), p + Vector2(5.0, 0.0), p + Vector2(-2.5, 4.5)]), col)
		"cat_body":
			draw_rect(Rect2(p.x - 9, p.y - 6, 18, 12), col, false, sw)
			draw_line(p + Vector2(0, -6), p + Vector2(0, 6), col, sw, true)
			draw_line(p + Vector2(-5, 0), p + Vector2(-2, 0), col, sw, true)
			draw_line(p + Vector2(2, 0), p + Vector2(5, 0), col, sw, true)
		"cat_fun", "live_repair":
			draw_line(p + Vector2(-6.5, 6.5), p + Vector2(3.5, -3.5), col, sw + 0.4, true)
			draw_arc(p + Vector2(5.5, -5.5), 4.2, deg_to_rad(45.0), deg_to_rad(315.0), 12, col, sw, true)
			draw_circle(p + Vector2(-6.5, 6.5), 2.2, col)
		"cat_world", "time_of_day":
			draw_circle(p, 4.8, col, false, sw)
			for k in range(8):
				var a := float(k) * (TAU / 8.0)
				draw_line(p + Vector2(cos(a), sin(a)) * 7.2, p + Vector2(cos(a), sin(a)) * 10.0, col, sw - 0.3, true)
		"vehicle_ai":
			draw_rect(Rect2(p.x - 8.0, p.y - 5.0, 16.0, 12.0), col, false, sw)
			draw_line(p + Vector2(0, -5.0), p + Vector2(0, -9.0), col, sw, true)
			draw_circle(p + Vector2(0, -9.5), 1.8, col)
			draw_circle(p + Vector2(-3.4, 0.0), 1.7, col)
			draw_circle(p + Vector2(3.4, 0.0), 1.7, col)
			draw_line(p + Vector2(-3.5, 4.0), p + Vector2(3.5, 4.0), col, sw - 0.4, true)
		"survey_map":
			var fold := PackedVector2Array([p + Vector2(-10, -6), p + Vector2(-4, -9), p + Vector2(3, -6), p + Vector2(10, -9), p + Vector2(10, 7), p + Vector2(3, 10), p + Vector2(-4, 7), p + Vector2(-10, 10), p + Vector2(-10, -6)])
			draw_polyline(fold, col, sw, true)
			draw_line(p + Vector2(-4, -9), p + Vector2(-4, 7), col, sw - 0.6, true)
			draw_line(p + Vector2(3, -6), p + Vector2(3, 10), col, sw - 0.6, true)
			draw_circle(p + Vector2(-0.5, -0.5), 2.4, col)
		"pause_physics":
			draw_circle(p, 9.0, col, false, sw - 0.2)
			draw_rect(Rect2(p.x - 4.4, p.y - 4.8, 3.0, 9.6), col, true)
			draw_rect(Rect2(p.x + 1.4, p.y - 4.8, 3.0, 9.6), col, true)
		"cruise":
			draw_arc(p + Vector2(0, 2.0), 8.5, deg_to_rad(180.0), deg_to_rad(360.0), 14, col, sw, true)
			draw_line(p + Vector2(0, 2.0), p + Vector2(5.5, -4.5), col, sw, true)
			draw_circle(p + Vector2(0, 2.0), 2.0, col)
		"radio":
			draw_rect(Rect2(p.x - 9.0, p.y - 5.5, 18.0, 11.0), col, false, sw - 0.2)
			draw_circle(p + Vector2(-3.5, 0.0), 3.0, col, false, sw - 0.4)
			draw_line(p + Vector2(2.5, -2.5), p + Vector2(6.5, -2.5), col, sw - 0.6, true)
			draw_line(p + Vector2(2.5, 0.5), p + Vector2(6.5, 0.5), col, sw - 0.6, true)
			draw_line(p + Vector2(2.5, 3.0), p + Vector2(6.5, 3.0), col, sw - 0.6, true)
			draw_line(p + Vector2(-6.0, -5.5), p + Vector2(4.0, -10.0), col, sw - 0.6, true)
		"tyre_psi":
			draw_circle(p, 8.8, col, false, sw + 0.4)
			draw_circle(p, 4.2, col, false, sw - 0.4)
			draw_circle(p, 1.5, col)
		"dummies":
			draw_circle(p + Vector2(0, -4.5), 4.8, col, false, sw)
			draw_line(p + Vector2(-4.4, -4.5), p + Vector2(4.4, -4.5), col, sw - 0.5, true)
			draw_line(p + Vector2(0, -8.9), p + Vector2(0, -0.1), col, sw - 0.5, true)
			draw_arc(p + Vector2(0, 9.5), 8.2, deg_to_rad(205.0), deg_to_rad(335.0), 14, col, sw + 0.2, true)
		"gear":
			draw_arc(p, 9.0, PI, TAU - 0.05, 22, col, sw, true)
			draw_polyline(PackedVector2Array([p + Vector2(-9.0, 0), p + Vector2(-8.4, 5.0), p + Vector2(-5.0, 8.5), p + Vector2(-1.0, 8.5), p + Vector2(-1.0, 4.5)]), col, sw, true)
			draw_polyline(PackedVector2Array([p + Vector2(9.0, -0.5), p + Vector2(-1.0, -0.5), p + Vector2(-2.5, 2.0), p + Vector2(-1.0, 4.5), p + Vector2(8.4, 4.5), p + Vector2(9.0, -0.5)]), col, sw, true)
		"tow_ties":
			draw_line(p + Vector2(-8.0, -5.0), p + Vector2(2.0, -5.0), col, sw, true)
			draw_arc(p + Vector2(2.0, 1.0), 6.0, deg_to_rad(-90.0), deg_to_rad(140.0), 14, col, sw, true)
			draw_circle(p + Vector2(-8.0, -5.0), 2.2, col)
		"node_grab":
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
		"faults":
			# Warning triangle + exclamation mark for vehicle faults / failure scenarios
			var tri := PackedVector2Array([
				Vector2(p.x, p.y - 9.5), Vector2(p.x + 9.5, p.y + 7.5),
				Vector2(p.x - 9.5, p.y + 7.5), Vector2(p.x, p.y - 9.5),
			])
			draw_polyline(tri, col, sw, true)
			draw_line(Vector2(p.x, p.y - 3.5), Vector2(p.x, p.y + 1.8), col, sw + 0.3, true)
			draw_circle(Vector2(p.x, p.y + 4.8), 1.2, col)
		"world_editor":
			# Isometric 3D builder cube + small placement plus badge
			var hex := PackedVector2Array([
				Vector2(p.x, p.y - 9.5), Vector2(p.x + 8.5, p.y - 4.8), Vector2(p.x + 8.5, p.y + 4.8),
				Vector2(p.x, p.y + 9.5), Vector2(p.x - 8.5, p.y + 4.8), Vector2(p.x - 8.5, p.y - 4.8),
				Vector2(p.x, p.y - 9.5),
			])
			draw_polyline(hex, col, sw, true)
			draw_line(Vector2(p.x - 8.5, p.y - 4.8), Vector2(p.x, p.y), col, sw, true)
			draw_line(Vector2(p.x + 8.5, p.y - 4.8), Vector2(p.x, p.y), col, sw, true)
			draw_line(Vector2(p.x, p.y), Vector2(p.x, p.y + 9.5), col, sw, true)

func _draw() -> void:
	# Velora-grade soft dark backdrop scrim (42% alpha)
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.047, 0.051, 0.059, 0.44), true)

	var m := _ring_metrics()
	var c: Vector2 = m["center"]
	var r_in: float = float(m["r_in"])
	var r_out: float = float(m["r_out"])
	var r_hub: float = float(m["r_hub"])
	var sc: float = float(m["scale"])
	var font := RixofUI.ui_bold_font()
	var font_reg := RixofUI.ui_font()

	# 1. Floating Category Tab Bar above the radial ring
	_tab_rects = _compute_tab_rects(m)
	if not _tab_rects.is_empty():
		var first_r: Rect2 = _tab_rects[0]
		var last_r: Rect2 = _tab_rects[_tab_rects.size() - 1]
		var bar_r := Rect2(first_r.position - Vector2(6.0, 5.0), Vector2(last_r.end.x - first_r.position.x + 12.0, first_r.size.y + 10.0))
		draw_style_box(RixofUI.cached_box(RixofUI.graphite(0.95), 22, 0, 0, 0, 0), bar_r)
		var t_fsz := clampi(int(round(13.5 * sc)), 11, 15)
		for i in TAB_DEFS.size():
			var td: Dictionary = TAB_DEFS[i]
			var tr: Rect2 = _tab_rects[i]
			var active_tab := (str(td["id"]) == menu_page)
			var hov_tab := (hovered_tab == i)
			if active_tab:
				draw_style_box(RixofUI.cached_box(RixofUI.COL_ACCENT, 16, 0, 0, 0, 0), tr)
			elif hov_tab:
				draw_style_box(RixofUI.cached_box(RixofUI.COL_ASPHALT_HOVER, 16, 0, 0, 0, 0), tr)
			var txt: String = str(td["ru"]) if Loc.is_ru() else str(td["en"])
			var tw := font.get_string_size(txt, HORIZONTAL_ALIGNMENT_CENTER, -1, t_fsz).x
			var tc := RixofUI.COL_TEXT_DARK if active_tab else (RixofUI.COL_TEXT if hov_tab else RixofUI.COL_TEXT_MUTED)
			draw_string(font, Vector2(tr.position.x + (tr.size.x - tw) * 0.5, tr.position.y + tr.size.y * 0.5 + float(t_fsz) * 0.36), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, t_fsz, tc)

	# 2. Velora-geometry annular ring wedges
	var n := items.size()
	if n <= 0:
		return
	var step := TAU / float(n)
	# Crisp Velora 1.23° slit gap (~0.011 rad per side)
	var half_gap := 0.012
	var r_anchor := lerpf(r_in, r_out, 0.545)
	var icon_scale := clampf(1.38 * sc, 1.05, 1.52)
	var base_fsz := clampi(int(round(16.5 * sc)), 12, 18)

	for i in range(n):
		var it: Dictionary = items[i]
		var enabled: bool = bool(it.get("enabled", true))
		var is_active: bool = bool(it.get("active", false))
		var is_hov: bool = (hovered_idx == i and enabled)
		var a_mid := -PI * 0.5 + float(i) * step
		var a0 := a_mid - step * 0.5 + half_gap
		var a1 := a_mid + step * 0.5 - half_gap

		var bg := RixofUI.graphite(0.95)
		var accent_arc := Color(0, 0, 0, 0)
		var wedge_r_out := r_out
		if not enabled:
			# Keep disabled wedge opaque matte (no patchy grass bleed!), dim icon & text only
			bg = RixofUI.graphite(0.90)
		elif is_hov:
			bg = Color(RixofUI.COL_ASPHALT_HOVER.r, RixofUI.COL_ASPHALT_HOVER.g, RixofUI.COL_ASPHALT_HOVER.b, 0.99)
			accent_arc = RixofUI.COL_TEXT if not is_active else RixofUI.COL_ACCENT
			wedge_r_out = r_out + 5.0 * sc
		elif is_active:
			bg = Color(RixofUI.COL_CARD.r, RixofUI.COL_CARD.g, RixofUI.COL_CARD.b, 0.97)
			accent_arc = Color(RixofUI.COL_ACCENT.r, RixofUI.COL_ACCENT.g, RixofUI.COL_ACCENT.b, 0.85)

		_draw_wedge(c, r_in, wedge_r_out, a0, a1, bg, accent_arc)

		var anchor := c + Vector2(cos(a_mid), sin(a_mid)) * r_anchor
		var fg := Color(RixofUI.COL_TEXT_MUTED.r, RixofUI.COL_TEXT_MUTED.g, RixofUI.COL_TEXT_MUTED.b, 0.36) if not enabled else (
			RixofUI.COL_ACCENT if is_active else RixofUI.COL_TEXT
		)
		# Crisp small status dot at outer edge for active (toggled ON) slices — unmistakably distinct from hover!
		if is_active and enabled:
			var dot_p := c + Vector2(cos(a_mid), sin(a_mid)) * (wedge_r_out - 13.0 * sc)
			draw_circle(dot_p, 3.6 * sc, RixofUI.COL_ACCENT)

		# Velora cohesive icon-above-label lockup (scaled clean vector stroke icon!)
		var icon_center := anchor + Vector2(0.0, -15.5 * sc)
		draw_set_transform(icon_center, 0.0, Vector2(icon_scale, icon_scale))
		_draw_slice_icon(str(it["id"]), Vector2.ZERO, fg)
		draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)

		var lbl: String = Loc.tr_text(str(it["label"]))
		var chord_w := maxf(78.0 * sc, 2.0 * r_anchor * sin(maxf(0.18, (step - half_gap * 2.0) * 0.45)) - 12.0)
		var fsz := base_fsz
		var text_y := anchor.y + 20.5 * sc
		var single_w := font.get_string_size(lbl, HORIZONTAL_ALIGNMENT_CENTER, -1, fsz).x
		if single_w <= chord_w:
			draw_string(font, Vector2(anchor.x - single_w * 0.5, text_y), lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, fsz, fg)
		elif lbl.find(" ") != -1:
			var words: PackedStringArray = lbl.split(" ", false)
			var l1 := words[0]
			var l2 := " ".join(words.slice(1))
			if words.size() >= 3:
				l1 = words[0] + " " + words[1]
				l2 = " ".join(words.slice(2))
			var f2 := maxi(11, fsz - 2)
			while f2 > 10 and maxf(font.get_string_size(l1, HORIZONTAL_ALIGNMENT_CENTER, -1, f2).x, font.get_string_size(l2, HORIZONTAL_ALIGNMENT_CENTER, -1, f2).x) > chord_w:
				f2 -= 1
			var w1 := font.get_string_size(l1, HORIZONTAL_ALIGNMENT_CENTER, -1, f2).x
			var w2 := font.get_string_size(l2, HORIZONTAL_ALIGNMENT_CENTER, -1, f2).x
			draw_string(font, Vector2(anchor.x - w1 * 0.5, text_y - 5.0 * sc), l1, HORIZONTAL_ALIGNMENT_LEFT, -1, f2, fg)
			draw_string(font, Vector2(anchor.x - w2 * 0.5, text_y + float(f2) - 2.0 * sc), l2, HORIZONTAL_ALIGNMENT_LEFT, -1, f2, fg)
		else:
			while fsz > 10 and font.get_string_size(lbl, HORIZONTAL_ALIGNMENT_CENTER, -1, fsz).x > chord_w:
				fsz -= 1
			var tw := font.get_string_size(lbl, HORIZONTAL_ALIGNMENT_CENTER, -1, fsz).x
			draw_string(font, Vector2(anchor.x - tw * 0.5, text_y), lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, fsz, fg)

	# Drivetrain contextual explanation pill below ring
	if menu_page == "drivetrain" and hovered_idx >= 0 and hovered_idx < n:
		var hint := Loc.tr_text(str(items[hovered_idx].get("hint", "")))
		if not hint.is_empty():
			var width := minf(size.x - 32.0, font_reg.get_string_size(hint, HORIZONTAL_ALIGNMENT_LEFT, -1, 14).x + 34.0)
			var rect := Rect2(Vector2(c.x - width * 0.5, c.y + r_out + 14.0), Vector2(width, 34.0))
			draw_style_box(RixofUI.cached_box(RixofUI.graphite(0.96), 16, 0, 0, 0, 0), rect)
			draw_string(font_reg, rect.position + Vector2(0.0, 22.0), hint, HORIZONTAL_ALIGNMENT_CENTER, width, 14, RixofUI.COL_TEXT)

	# 3. Matte Velora Center Hub (generous clean circle + crisp 3px X or Back arrow)
	var hub_col := RixofUI.COL_ACCENT if hovered_idx == -2 else RixofUI.COL_GRAPHITE
	var hub_fg := RixofUI.COL_TEXT_DARK if hovered_idx == -2 else RixofUI.COL_TEXT
	draw_circle(c, r_hub, hub_col, true, -1, true)
	if menu_page == "drivetrain":
		draw_line(c + Vector2(10.0 * sc, -4.0 * sc), c + Vector2(-10.0 * sc, -4.0 * sc), hub_fg, 2.8, true)
		draw_polyline(PackedVector2Array([c + Vector2(-2.0 * sc, -11.0 * sc), c + Vector2(-10.0 * sc, -4.0 * sc), c + Vector2(-2.0 * sc, 3.0 * sc)]), hub_fg, 2.8, true)
		var back_lbl := Loc.tr_text("BACK")
		var back_w := font.get_string_size(back_lbl, HORIZONTAL_ALIGNMENT_CENTER, -1, 12).x
		draw_string(font, c + Vector2(-back_w * 0.5, 22.0 * sc), back_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, hub_fg)
	else:
		var xm := 10.5 * sc
		draw_line(c + Vector2(-xm, -xm), c + Vector2(xm, xm), hub_fg, 3.0, true)
		draw_line(c + Vector2(xm, -xm), c + Vector2(-xm, xm), hub_fg, 3.0, true)
