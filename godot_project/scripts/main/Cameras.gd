extends RefCounted
## Every view of a vehicle in one list: outside, the cinecams, the eyes of everybody on board, the dashcam, the rail.
## A tap on the camera button takes the next one, holding it opens the list. The replay viewer uses the same list.

const HOLD := 0.45 # s

var main: Main
var popup: PanelContainer
var _held := false # the release of a long press is not a tap
var _press := 0 # two quick taps are not a long press


func _init(m: Node) -> void:
	main = m


# --- views -------------------------------------------------------------------------------------------------------

## What can be looked through: [{mode, index, id, eyes, title}]. states: people of the live world or of a replay frame.
func views(ai: int, states: Array) -> Array:
	var out := [{"mode": Main.View.ORBIT, "title": Loc.t("Outside", "Снаружи")}]
	var driver := false
	var people := []
	for st: Dictionary in states:
		if int(st.get("actor_idx", -1)) != ai:
			continue
		var slot := int(st.get("seat_slot", 0))
		if slot == 0:
			driver = true # looks through his eyes below; a second view from the same head would only confuse
		else:
			people.append({"mode": Main.View.DUMMY, "id": int(st.id), "slot": slot, "title": _seat(ai, slot)})
	people.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.slot < b.slot)
	var cinecams: int = main.sim_node.get_cockpit_camera_count() if ai == main.sim_node.get_active_vehicle_index() else 1
	for i in maxi(cinecams, 1):
		out.append({"mode": Main.View.COCKPIT, "index": i, "eyes": false, "title": Loc.t("Cabin", "Салон") if i == 0 else Loc.t("Camera %d", "Камера %d") % (i + 1)})
		if i == 0 and driver:
			out.append({"mode": Main.View.COCKPIT, "index": 0, "eyes": true, "title": Loc.t("Eyes of the driver", "Глазами водителя")})
	out.append_array(people)
	if main.cabin_items.camera_node(ai) != null:
		out.append({"mode": Main.View.ITEM, "title": Loc.t("Dashcam", "Видеорегистратор")})
	return out


func _seat(ai: int, slot: int) -> String:
	for s: Dictionary in main.sim_node.get_vehicle_seats_for(ai):
		if int(s.get("slot", -1)) == slot:
			return main._sandbox_panels._seat_name(s)
	return main._sandbox_panels._seat_name({"label": "Custom"}) + (" %d" % (slot + 1) if slot > 0 else "")


func live_views() -> Array:
	var out := views(main.sim_node.get_active_vehicle_index(), main._dummy_cached_states)
	if not main.sim_node.get_camera_rail().is_empty():
		out.append({"mode": Main.View.RAIL, "title": Loc.t("Rail", "Рельс")})
	return out


func is_current(v: Dictionary) -> bool:
	if v.mode != main.camera_mode:
		return false
	match int(v.mode):
		Main.View.COCKPIT: return v.index == main.cockpit_index and (v.index != 0 or v.eyes == (main.occupants.driver_eyes and _has_eyes()))
		Main.View.DUMMY: return v.id == main._dummy_cam_id
	return true


func _has_eyes() -> bool:
	var ai: int = main.view_actor()
	return main._dummy_cached_states.any(func(st: Dictionary) -> bool: return int(st.get("actor_idx", -1)) == ai and int(st.get("seat_slot", 0)) == 0)


## The view of one person, by dummy id.
func eyes_of(id: int) -> Dictionary:
	if int(main._get_dummy_state_by_id(id).get("seat_slot", 0)) == 0:
		return {"mode": Main.View.COCKPIT, "index": 0, "eyes": true}
	return {"mode": Main.View.DUMMY, "id": id}


func select(v: Dictionary) -> void:
	if main.camera_mode == Main.View.FREE:
		main._exit_freecam()
	main.camera_mode = v.mode
	match int(v.mode):
		Main.View.COCKPIT:
			main.cockpit_index = v.index
			if v.index == 0 and v.eyes != main.occupants.driver_eyes and _has_eyes():
				set_driver_eyes(v.eyes)
		Main.View.DUMMY:
			main._dummy_cam_id = v.id
			main._selected_dummy_id = v.id
		Main.View.RAIL:
			main.rail_position = 0.5
		Main.View.ORBIT:
			main.orbit_velocity = Vector3.ZERO
			main.smoothed_cam_target = main.sim_node.get_orbit_center()
	main.cam_orbit_yaw = 0.0
	main.cam_orbit_pitch = start_pitch(v.mode)
	main._cam_manual_hold = 0.0
	main._cam_reverse_active = false
	if main.dynamic_cockpit_cam != null:
		main.dynamic_cockpit_cam.reset()
	main._update_all_dummy_visuals()
	main._refresh_settings_labels()
	if main.dummies_panel != null and main.dummies_panel.visible:
		main._refresh_dummies_panel()


func start_pitch(mode: int) -> float:
	match mode:
		Main.View.COCKPIT: return main.occupants.first_person_pitch()
		Main.View.DUMMY: return 0.04
		Main.View.ITEM: return 0.0
	return 0.22


func set_driver_eyes(on: bool) -> void:
	main.occupants.driver_eyes = on
	main._save_persistent_settings()
	main._refresh_settings_labels()


## A tap goes round the views; of the cabin and the driver's eyes it takes the one chosen last, the other is in the list.
func next() -> void:
	if main.is_walking:
		main.on_foot.toggle_view()
		return
	if main.camera_mode == Main.View.FREE:
		main._exit_freecam()
		return
	var ring := live_views().filter(func(v: Dictionary) -> bool:
		if v.mode == Main.View.COCKPIT and v.index == 0:
			return v.eyes == (main.occupants.driver_eyes and _has_eyes())
		return true)
	var at := -1
	for i in ring.size():
		if is_current(ring[i]):
			at = i
	select(ring[(at + 1) % ring.size()])


func short_title() -> String:
	if main.is_walking:
		return Loc.t("BEHIND", "СЗАДИ") if main.on_foot.third else Loc.t("EYES", "ГЛАЗА")
	match main.camera_mode:
		Main.View.ORBIT: return "ORBIT"
		Main.View.COCKPIT:
			if main.cockpit_index > 0:
				return "CAM %d" % (main.cockpit_index + 1)
			return "FPV" if not main.occupants.driver_eyes or not _has_eyes() else Loc.t("EYES", "ГЛАЗА")
		Main.View.DUMMY:
			return Loc.t("SEAT %d", "МЕСТО %d") % (int(main._get_dummy_state_by_id(main._dummy_cam_id).get("seat_slot", 0)) + 1)
		Main.View.RAIL: return "RAIL"
		Main.View.ITEM: return Loc.t("DASHCAM", "РЕГИСТР.")
	return "FREE CAM"


# --- the button and the list --------------------------------------------------------------------------------------

## Tap: tap(). Held for a moment: hold(), and the release that follows does nothing.
func tap_or_hold(btn: Button, tap: Callable, hold: Callable) -> void:
	btn.button_down.connect(func() -> void:
		_held = false
		_press += 1
		var mine := _press
		if await _holding(func() -> bool: return mine == _press and is_instance_valid(btn) and btn.is_pressed() and btn.is_visible_in_tree()):
			_held = true
			hold.call())
	btn.pressed.connect(func() -> void:
		if _held:
			_held = false
		else:
			_press += 1
			close()
			tap.call())


## Whether it stays down long enough. One slow frame is not a long press: the release may be waiting behind it.
func _holding(down: Callable) -> bool:
	var until := Time.get_ticks_msec() + int(HOLD * 1000)
	var frames := 0
	while down.call():
		if Time.get_ticks_msec() > until and frames > 4:
			return true
		await main.get_tree().process_frame
		frames += 1
	return false


func pad_button(device: int, button: JoyButton) -> void:
	if await _holding(func() -> bool: return Input.is_joy_button_pressed(device, button)):
		open_list()
	else:
		next()


func open_list() -> void:
	if main.is_walking:
		pick(main.cam_btn, Loc.t("CAMERA", "КАМЕРА"), main.on_foot.views(), main.hud_root)
		return
	var rows := live_views().map(func(v: Dictionary) -> Dictionary: return {"text": v.title, "on": is_current(v), "do": select.bind(v)})
	rows.append({"text": Loc.t("Free camera", "Свободная камера"), "on": main.camera_mode == Main.View.FREE, "do": func() -> void:
		if main.camera_mode != Main.View.FREE:
			main._enter_freecam()})
	pick(main.cam_btn, Loc.t("CAMERA", "КАМЕРА"), rows, main.hud_root)


func open_speeds() -> void:
	var rows := []
	for i in Main.FREECAM_SPEEDS.size():
		rows.append({"text": Main.FREECAM_SPEED_LABELS[i], "on": i == main.freecam_speed_idx, "do": main.set_freecam_speed.bind(i)})
	pick(main.fc_btn_speed, Loc.t("SPEED", "СКОРОСТЬ"), rows, main.hud_root)


func is_open() -> bool:
	return is_instance_valid(popup) and popup.is_visible_in_tree()


func covers(pos: Vector2) -> bool:
	return is_open() and popup.get_global_rect().has_point(pos)


func close() -> void:
	if is_instance_valid(popup):
		popup.queue_free()
	popup = null


## A press anywhere else puts the list away.
func watch(event: InputEvent) -> void:
	if is_instance_valid(popup) and (event is InputEventScreenTouch or event is InputEventMouseButton) and event.pressed and not covers(event.position):
		close()


## rows: [{text, on, do}], next to the button they belong to.
func pick(by: Control, title: String, rows: Array, parent: Control) -> void:
	close()
	popup = PanelContainer.new()
	popup.name = "ViewList"
	popup.theme = RixofUI.get_theme()
	RixofUI.style_panel(popup, RixofUI.graphite(0.95), 16, 12, 12)
	popup.z_index = 50
	parent.add_child(popup)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	popup.add_child(box)
	var head := Label.new()
	head.text = title
	head.add_theme_font_size_override("font_size", 13)
	head.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	box.add_child(head)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	box.add_child(scroll)
	var list := VBoxContainer.new()
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list.add_theme_constant_override("separation", 4)
	scroll.add_child(list)
	var chosen: Button = null
	for row: Dictionary in rows:
		var b := Button.new()
		b.text = row.text
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.custom_minimum_size = Vector2(230, 44)
		b.add_theme_font_size_override("font_size", 15)
		b.focus_mode = Control.FOCUS_ALL if main.using_gamepad_hud else Control.FOCUS_NONE
		if row.on:
			RixofUI.style_accent_button(b, 12, 12, 6)
			chosen = b
		else:
			RixofUI.style_button(b, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 12, 6)
		b.pressed.connect(func() -> void:
			close()
			row.do.call())
		list.add_child(b)
	var area := parent.get_global_rect()
	popup.scale = main.slowmo_dropdown.scale if parent == main.hud_root else Vector2.ONE
	scroll.custom_minimum_size = Vector2(238, minf(rows.size() * 48.0 - 4.0, area.size.y * 0.72 / popup.scale.y - 60.0))
	popup.reset_size()
	var size := popup.size * popup.scale
	var at := by.get_global_rect()
	var pos := Vector2(at.end.x - size.x, at.end.y + 8.0)
	if at.get_center().y > area.get_center().y or pos.y + size.y > area.end.y:
		pos = Vector2(at.end.x - size.x, at.position.y - size.y - 8.0)
	if pos.y < area.position.y:       # neither below nor above: beside it
		pos = Vector2(at.position.x - size.x - 8.0, at.position.y)
	popup.global_position = pos.clamp(area.position + Vector2(4, 4), (area.end - size - Vector2(4, 4)).max(area.position + Vector2(4, 4)))
	if chosen != null:
		scroll.ensure_control_visible.call_deferred(chosen)
	if main.using_gamepad_hud:
		main.menu_nav.focus_first(popup)
