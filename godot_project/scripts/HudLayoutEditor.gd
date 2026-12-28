extends Control
class_name HudLayoutEditor

## Unified BeamNG-style HUD & Widgets Designer for PC and Mobile.
## - Drag any widget or touch control anywhere inside the safe screen area (with optional 8px snap grid).
## - Resize smoothly by dragging the bottom-right corner grip OR tapping − / +.
## - Add / remove optional HUD widgets (Damage, Dummies, Brake Temps, Tyre Temps, G-Meter, Drag Timer, Map)
##   from the built-in "+ WIDGETS" catalog drawer — synced 1:1 with Settings and saved in settings.cfg.
## - Automatically hides mobile touch-pedal handles on desktop when touch controls are disabled.

signal closed

const ITEM_LABELS_RU := {
	"gas": "ГАЗ",
	"brake": "ТОРМОЗ",
	"handbrake": "РУЧНИК",
	"reverse": "ЗАДНИЙ ХОД",
	"gears": "ПЕРЕДАЧИ",
	"clutch": "СЦЕПЛЕНИЕ",
	"steer_left": "ВЛЕВО",
	"steer_right": "ВПРАВО",
	"wheel": "РУЛЬ",
	"gauges": "ПРИБОРЫ",
	"map": "МИНИ-КАРТА",
	"damage": "ПОВРЕЖДЕНИЯ",
	"dummy_injury": "МАНЕКЕНЫ",
	"brake_temp": "ТОРМОЗА °C",
	"tire_temp": "ШИНЫ °C / PSI",
	"g_meter": "G-МЕТР",
	"perf_timer": "ДРАГ-ТАЙМЕР",
	"drivetrain": "ТРАНСМИССИЯ",
	"messages": "СООБЩЕНИЯ",
}

const ITEM_LABELS_EN := {
	"gas": "GAS",
	"brake": "BRAKE",
	"handbrake": "HANDBRAKE",
	"reverse": "REVERSE",
	"gears": "GEARS",
	"clutch": "CLUTCH",
	"steer_left": "STEER L",
	"steer_right": "STEER R",
	"wheel": "WHEEL",
	"gauges": "GAUGES",
	"map": "MINI-MAP",
	"damage": "DAMAGE",
	"dummy_injury": "DUMMIES",
	"brake_temp": "BRAKE TEMPS",
	"tire_temp": "TYRE TEMPS",
	"g_meter": "G-METER",
	"perf_timer": "PERF TIMER",
	"drivetrain": "DRIVETRAIN",
	"messages": "MESSAGES",
}

const WIDGET_CATALOG := [
	{"id": "damage",       "ru": "Повреждения",     "en": "Damage Diagram", "sub_ru": "Схема деформации кузова",          "sub_en": "Live body damage blueprint",    "can_hide": true},
	{"id": "dummy_injury", "ru": "Манекены",        "en": "Dummy Injuries", "sub_ru": "Травмы экипажа, G и отчёт",        "sub_en": "Occupant trauma & crash report", "can_hide": true},
	{"id": "brake_temp",   "ru": "Тормоза °C",      "en": "Brake Temps",    "sub_ru": "Нагрев дисков, фейдинг и пар",     "sub_en": "Rotor temps, fade & steam",      "can_hide": true},
	{"id": "tire_temp",    "ru": "Шины °C / PSI",   "en": "Tyre Temps",     "sub_ru": "Прогрев, давление, держак и износ", "sub_en": "Heat, PSI, grip & wear",         "can_hide": true},
	{"id": "g_meter",      "ru": "G-метр",          "en": "G-Force Meter",  "sub_ru": "Продольные и боковые перегрузки",  "sub_en": "Live lateral & accel G-forces",  "can_hide": true},
	{"id": "perf_timer",   "ru": "Драг-таймер",     "en": "Perf Timer",     "sub_ru": "0–60, 0–100, торможение 100–0 м",  "sub_en": "0–60, 0–100, 100–0 braking",     "can_hide": true},
	{"id": "drivetrain",   "ru": "Трансмиссия",     "en": "Drivetrain",     "sub_ru": "Сцепление, контур тормозов, ДВС",  "sub_en": "Clutch heat, brake line & temps", "can_hide": true},
	{"id": "messages",     "ru": "Сообщения",       "en": "Messages",       "sub_ru": "Уведомления и события авто",       "sub_en": "System & vehicle event feed",    "can_hide": true},
	{"id": "map",          "ru": "Мини-карта",      "en": "Mini-Map",       "sub_ru": "Карта местности и телепорт",       "sub_en": "Navigation map & teleport",      "can_hide": true},
	{"id": "gauges",       "ru": "Приборы",         "en": "Gauges",         "sub_ru": "Спидометр, тахометр, передачи",    "sub_en": "Speedometer, RPM & gear",        "can_hide": false},
]

const CAN_HIDE := ["map", "damage", "dummy_injury", "brake_temp", "tire_temp", "g_meter", "perf_timer", "drivetrain", "messages"]

var _main: Node = null
var _selected_id: String = "damage"
var _handles: Dictionary = {} # item_id -> Panel
var _drag_pointer: int = -2
var _drag_id: String = ""
var _drag_mode: String = "" # "move" or "resize"
var _drag_offset: Vector2 = Vector2.ZERO
var _resize_start_gpos: Vector2 = Vector2.ZERO
var _resize_start_scale: float = 1.0
var _resize_base_len: float = 100.0
var _snap_grid: bool = true
var _catalog_open: bool = false

var _toolbar: PanelContainer = null
var _catalog_panel: PanelContainer = null
var _catalog_list: VBoxContainer = null
var _btn_widgets: Button = null
var _btn_snap: Button = null
var _lbl_selected: Label = null
var _lbl_size_val: Label = null
var _lbl_margin_val: Label = null
var _btn_steer_preview: Button = null
var _btn_gear_preview: Button = null
var _btn_shown: Button = null
var _done_btn: Button = null


func setup(main_node: Node) -> void:
	_main = main_node


func _is_ru() -> bool:
	return _main != null and str(_main.language_code) == "ru"


func _has_touch_controls() -> bool:
	if _main == null:
		return false
	return (not bool(_main._is_desktop_platform())) or bool(_main.pc_show_touch_hud)


func _label_for(id: String) -> String:
	var tbl := ITEM_LABELS_RU if _is_ru() else ITEM_LABELS_EN
	return str(tbl.get(id, id.to_upper()))


func _ready() -> void:
	name = "HudLayoutEditor"
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	_build_ui()
	_rebuild_handles()
	resized.connect(_on_resized, CONNECT_DEFERRED)
	call_deferred("_position_catalog_panel")


func _on_resized() -> void:
	_position_catalog_panel()
	_sync_all_handles()


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.03, 0.04, 0.06, 0.44), true)
	if _main == null or _main.hud_root == null:
		return
	var area: Rect2 = _main.hud_root.get_global_rect()
	var local_area := Rect2(area.position - global_position, area.size)
	# Subtle 32px visual alignment grid when snap is ON
	if _snap_grid:
		var gc := Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.055)
		var x := local_area.position.x + 32.0
		while x < local_area.position.x + local_area.size.x:
			draw_line(Vector2(x, local_area.position.y), Vector2(x, local_area.position.y + local_area.size.y), gc, 1.0)
			x += 32.0
		var y := local_area.position.y + 32.0
		while y < local_area.position.y + local_area.size.y:
			draw_line(Vector2(local_area.position.x, y), Vector2(local_area.position.x + local_area.size.x, y), gc, 1.0)
			y += 32.0

	var dead_col := RixofUI.accent(0.12)
	if local_area.position.x > 1.0:
		draw_rect(Rect2(0, 0, local_area.position.x, size.y), dead_col, true)
	var right_x := local_area.position.x + local_area.size.x
	if right_x < size.x - 1.0:
		draw_rect(Rect2(right_x, 0, size.x - right_x, size.y), dead_col, true)
	var bot_y := local_area.position.y + local_area.size.y
	if bot_y < size.y - 1.0:
		draw_rect(Rect2(local_area.position.x, bot_y, local_area.size.x, size.y - bot_y), dead_col, true)
	draw_rect(local_area, RixofUI.accent(0.55), false, 1.5)


func _build_ui() -> void:
	_toolbar = PanelContainer.new()
	_toolbar.name = "Toolbar"
	_toolbar.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	_toolbar.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_toolbar.position.y = 12.0
	_toolbar.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.95), 18, 12, 12, 9, 9))
	add_child(_toolbar)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 6)
	_toolbar.add_child(vb)

	# Row 1: [+ WIDGETS] | Selected label | - 100% + | [HIDE] | [RESET] | [DONE]
	var r1 := HBoxContainer.new()
	r1.add_theme_constant_override("separation", 6)
	vb.add_child(r1)

	_btn_widgets = _make_btn("+ ВИДЖЕТЫ" if _is_ru() else "+ WIDGETS", Vector2(104, 36), false)
	_btn_widgets.name = "WidgetsCatalogBtn"
	_btn_widgets.pressed.connect(_toggle_catalog)
	r1.add_child(_btn_widgets)

	_lbl_selected = Label.new()
	_lbl_selected.custom_minimum_size = Vector2(108, 0)
	_lbl_selected.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_lbl_selected.add_theme_font_size_override("font_size", 12)
	_lbl_selected.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
	r1.add_child(_lbl_selected)

	var btn_sz_m := _make_btn("−", Vector2(36, 36), false)
	btn_sz_m.pressed.connect(func(): _nudge_selected_scale(-0.10))
	r1.add_child(btn_sz_m)

	_lbl_size_val = Label.new()
	_lbl_size_val.custom_minimum_size = Vector2(44, 0)
	_lbl_size_val.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_lbl_size_val.add_theme_font_size_override("font_size", 12)
	_lbl_size_val.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	RixofUI.apply_mono(_lbl_size_val)
	r1.add_child(_lbl_size_val)

	var btn_sz_p := _make_btn("+", Vector2(36, 36), false)
	btn_sz_p.pressed.connect(func(): _nudge_selected_scale(0.10))
	r1.add_child(btn_sz_p)

	_btn_shown = _make_btn("", Vector2(82, 36), false)
	_btn_shown.name = "Shown"
	_btn_shown.pressed.connect(func():
		if _selected_id in CAN_HIDE:
			_set_shown(_selected_id, not _is_shown(_selected_id))
			_rebuild_handles()
			_rebuild_catalog_rows())
	r1.add_child(_btn_shown)

	var btn_reset := _make_btn("СБРОС" if _is_ru() else "RESET", Vector2(72, 36), false)
	btn_reset.name = "Reset"
	btn_reset.pressed.connect(_on_reset_all)
	r1.add_child(btn_reset)

	_done_btn = _make_btn("ГОТОВО" if _is_ru() else "DONE", Vector2(82, 36), true)
	_done_btn.name = "Done"
	_done_btn.pressed.connect(_on_done)
	r1.add_child(_done_btn)

	# Row 2: Snap Grid + (Touch controls options only when touch controls are shown!)
	var r2 := HBoxContainer.new()
	r2.alignment = BoxContainer.ALIGNMENT_CENTER
	r2.add_theme_constant_override("separation", 6)
	vb.add_child(r2)

	_btn_snap = _make_btn("", Vector2(102, 30), false)
	_btn_snap.pressed.connect(func():
		_snap_grid = not _snap_grid
		_sync_all_handles())
	r2.add_child(_btn_snap)

	if _has_touch_controls():
		var m_lbl := Label.new()
		m_lbl.text = "ОТСТУП:" if _is_ru() else "MARGIN:"
		m_lbl.add_theme_font_size_override("font_size", 11)
		m_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		r2.add_child(m_lbl)

		var btn_m_m := _make_btn("−", Vector2(32, 30), false)
		btn_m_m.pressed.connect(func(): _nudge_edge_margin(-8.0))
		r2.add_child(btn_m_m)

		_lbl_margin_val = Label.new()
		_lbl_margin_val.custom_minimum_size = Vector2(44, 0)
		_lbl_margin_val.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_lbl_margin_val.add_theme_font_size_override("font_size", 11)
		_lbl_margin_val.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
		r2.add_child(_lbl_margin_val)

		var btn_m_p := _make_btn("+", Vector2(32, 30), false)
		btn_m_p.pressed.connect(func(): _nudge_edge_margin(8.0))
		r2.add_child(btn_m_p)

		_btn_steer_preview = _make_btn("", Vector2(102, 30), false)
		_btn_steer_preview.pressed.connect(func():
			if _main == null: return
			_main.steering_mode = 1 if _main.steering_mode == 0 else 0
			_main._update_touch_controls_visibility()
			_main._apply_hud_scale_now()
			_rebuild_handles())
		r2.add_child(_btn_steer_preview)

		_btn_gear_preview = _make_btn("", Vector2(96, 30), false)
		_btn_gear_preview.pressed.connect(func():
			if _main == null: return
			_main.gearbox_mode = (_main.gearbox_mode + 1) % 3
			if _main.sim_node != null:
				_main.sim_node.set_gearbox_mode(_main.gearbox_mode)
			_main._update_touch_controls_visibility()
			_main._apply_hud_scale_now()
			_rebuild_handles())
		r2.add_child(_btn_gear_preview)

	var hint := Label.new()
	hint.text = "Перетащите виджет • Тяните угол ⤢ для масштаба • «+ ВИДЖЕТЫ» для добавления" if _is_ru() else "Drag any widget to move • Drag corner ⤢ to resize • Open '+ WIDGETS' to add/remove"
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.add_theme_font_size_override("font_size", 10)
	hint.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	vb.add_child(hint)

	_build_catalog_drawer()


func _build_catalog_drawer() -> void:
	_catalog_panel = PanelContainer.new()
	_catalog_panel.name = "WidgetsCatalogPanel"
	_catalog_panel.visible = false
	_catalog_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_catalog_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.96), 18, 12, 12, 12, 12))
	add_child(_catalog_panel)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 8)
	_catalog_panel.add_child(vb)

	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 8)
	vb.add_child(hdr)

	var ttl := Label.new()
	ttl.text = "ВИДЖЕТЫ HUD" if _is_ru() else "HUD WIDGETS"
	ttl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ttl.add_theme_font_size_override("font_size", 13)
	ttl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	hdr.add_child(ttl)

	var btn_x := _make_btn("✕", Vector2(28, 28), false)
	btn_x.pressed.connect(func(): _set_catalog_open(false))
	hdr.add_child(btn_x)

	var sc := ScrollContainer.new()
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	vb.add_child(sc)

	_catalog_list = VBoxContainer.new()
	_catalog_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_catalog_list.add_theme_constant_override("separation", 6)
	sc.add_child(_catalog_list)

	_position_catalog_panel()
	_rebuild_catalog_rows()


func _position_catalog_panel() -> void:
	if _catalog_panel == null:
		return
	var vp := size if size.x > 100.0 else Vector2(1280, 720)
	var pw := minf(300.0, maxf(240.0, vp.x * 0.36))
	var top_y := 112.0
	if _toolbar != null and _toolbar.size.y > 20.0:
		top_y = clampf(_toolbar.position.y + _toolbar.size.y + 8.0, 92.0, 148.0)
	var ph := clampf(vp.y - top_y - 14.0, 220.0, 560.0)
	_catalog_panel.position = Vector2(vp.x - pw - 16.0, top_y)
	_catalog_panel.size = Vector2(pw, ph)


func _toggle_catalog() -> void:
	_set_catalog_open(not _catalog_open)


func _set_catalog_open(open: bool) -> void:
	_catalog_open = open
	if _catalog_panel != null:
		_position_catalog_panel()
		_catalog_panel.visible = open
		if open:
			_rebuild_catalog_rows()
	_sync_all_handles()


func _rebuild_catalog_rows() -> void:
	if _catalog_list == null:
		return
	for ch in _catalog_list.get_children():
		ch.queue_free()

	for entry in WIDGET_CATALOG:
		var wid: String = entry["id"]
		var is_on := _is_shown(wid)
		var can_hide := bool(entry.get("can_hide", true))

		var card := PanelContainer.new()
		card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.92), 12, 10, 10, 8, 8))
		_catalog_list.add_child(card)

		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 8)
		card.add_child(row)

		var info := VBoxContainer.new()
		info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		info.add_theme_constant_override("separation", 2)
		row.add_child(info)

		var title := Label.new()
		title.text = str(entry["ru"] if _is_ru() else entry["en"])
		title.add_theme_font_size_override("font_size", 12)
		title.add_theme_color_override("font_color", RixofUI.COL_TEXT)
		info.add_child(title)

		var sub := Label.new()
		sub.text = str(entry["sub_ru"] if _is_ru() else entry["sub_en"])
		sub.add_theme_font_size_override("font_size", 10)
		sub.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		info.add_child(sub)

		var btn := Button.new()
		btn.name = "Toggle_" + wid
		btn.focus_mode = Control.FOCUS_NONE
		btn.custom_minimum_size = Vector2(64, 30)
		btn.add_theme_font_size_override("font_size", 11)
		if not can_hide:
			btn.text = "ВКЛ" if _is_ru() else "ON"
			btn.disabled = true
			RixofUI.style_button(btn, RixofUI.card(0.65), RixofUI.card(0.65), 10, 8, 4)
		else:
			btn.text = ("ВКЛ" if _is_ru() else "ON") if is_on else ("ВЫКЛ" if _is_ru() else "OFF")
			if is_on:
				RixofUI.style_accent_button(btn, 10, 8, 4)
			else:
				RixofUI.style_button(btn, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 10, 8, 4)
			var cap_id := wid
			btn.pressed.connect(func():
				var next_on := not _is_shown(cap_id)
				_set_shown(cap_id, next_on)
				if next_on:
					_selected_id = cap_id
				_rebuild_handles()
				_rebuild_catalog_rows())
		row.add_child(btn)


func _make_btn(txt: String, min_sz: Vector2, accent: bool) -> Button:
	var b := Button.new()
	b.text = txt
	b.focus_mode = Control.FOCUS_NONE
	b.custom_minimum_size = min_sz
	b.add_theme_font_size_override("font_size", 11)
	if accent:
		RixofUI.style_accent_button(b, 11, 10, 5)
	else:
		RixofUI.style_button(b, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 11, 10, 5)
	return b


func _active_item_ids() -> Array[String]:
	var ids: Array[String] = []
	if _main != null:
		if _has_touch_controls():
			ids.append_array(["gas", "brake", "handbrake"])
			if _main.steering_mode == 1:
				ids.append("wheel")
			elif _main.steering_mode == 0:
				ids.append_array(["steer_left", "steer_right"])
			if _main.gearbox_mode > 0:
				ids.append("gears")
				if _main.gearbox_mode == 2:
					ids.append("clutch")
			else:
				ids.append("reverse")
		# Active visible HUD widgets (mini-map also stays as an empty slot when hidden; optional widgets toggle via "+ WIDGETS")
		for wid in ["gauges", "map", "damage", "dummy_injury", "brake_temp", "tire_temp", "g_meter", "perf_timer", "drivetrain", "messages"]:
			if wid == "map" or _is_shown(wid):
				ids.append(wid)
	return ids


func _rebuild_handles() -> void:
	for h in _handles.values():
		if is_instance_valid(h):
			h.queue_free()
	_handles.clear()
	_drag_pointer = -2
	_drag_id = ""
	_drag_mode = ""

	var ids := _active_item_ids()
	if not (_selected_id in ids) and not ids.is_empty():
		_selected_id = ids[0]

	for id in ids:
		var h := Panel.new()
		h.name = "Handle_" + id
		h.mouse_filter = Control.MOUSE_FILTER_STOP
		h.mouse_default_cursor_shape = Control.CURSOR_MOVE

		var lbl := Label.new()
		lbl.name = "Tag"
		lbl.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
		lbl.grow_horizontal = Control.GROW_DIRECTION_BOTH
		lbl.grow_vertical = Control.GROW_DIRECTION_BOTH
		lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		lbl.add_theme_font_size_override("font_size", 11)
		lbl.add_theme_color_override("font_color", Color(1.0, 0.98, 0.94))
		lbl.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.95))
		lbl.add_theme_constant_override("shadow_offset_x", 1)
		lbl.add_theme_constant_override("shadow_offset_y", 1)
		lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		h.add_child(lbl)

		# Corner resize grip (drag with mouse or finger to scale smoothly!)
		var grip := Panel.new()
		grip.name = "ResizeGrip"
		grip.custom_minimum_size = Vector2(22, 22)
		grip.size = Vector2(22, 22)
		grip.mouse_filter = Control.MOUSE_FILTER_STOP
		grip.mouse_default_cursor_shape = Control.CURSOR_FDIAGSIZE
		var g_lbl := Label.new()
		g_lbl.text = "⤢"
		g_lbl.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		g_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		g_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		g_lbl.add_theme_font_size_override("font_size", 11)
		g_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_DARK)
		g_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		grip.add_child(g_lbl)
		grip.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_ACCENT, 6, 0, 0, 0, 0))
		h.add_child(grip)

		var cap_id := id
		h.gui_input.connect(func(ev: InputEvent): _on_handle_gui_input(cap_id, ev))
		grip.gui_input.connect(func(ev: InputEvent): _on_grip_gui_input(cap_id, ev))
		add_child(h)
		if _toolbar != null:
			move_child(h, _toolbar.get_index())
		_handles[id] = h

	_sync_all_handles()


func _is_shown(id: String) -> bool:
	if _main == null:
		return false
	match id:
		"map": return int(_main.survey_map_pref) != 0
		"damage": return bool(_main.show_damage_diagram)
		"dummy_injury": return bool(_main.show_dummy_injury_panel)
		"brake_temp": return bool(_main.show_brake_temp_widget)
		"tire_temp": return bool(_main.show_tire_temp_widget)
		"g_meter": return bool(_main.show_g_meter_widget)
		"perf_timer": return bool(_main.show_perf_timer_widget)
		"drivetrain": return bool(_main.show_drivetrain_widget)
		"messages": return bool(_main.show_messages_widget)
	return true


func _set_shown(id: String, on: bool) -> void:
	if _main == null:
		return
	match id:
		"map": _main._set_survey_map_mode(1 if on else 0, false)
		"damage": _main.show_damage_diagram = on
		"dummy_injury": _main.show_dummy_injury_panel = on
		"brake_temp": _main.show_brake_temp_widget = on
		"tire_temp": _main.show_tire_temp_widget = on
		"g_meter": _main.show_g_meter_widget = on
		"perf_timer": _main.show_perf_timer_widget = on
		"drivetrain": _main.show_drivetrain_widget = on
		"messages": _main.show_messages_widget = on
	_main._update_touch_controls_visibility()
	_main._apply_hud_scale_now()


func _style_handle(h: Panel, selected: bool, shown: bool = true) -> void:
	var sb := StyleBoxFlat.new()
	if not shown:
		sb.bg_color = RixofUI.accent(0.14) if selected else RixofUI.graphite(0.16)
		sb.border_color = RixofUI.COL_ACCENT if selected else Color(RixofUI.COL_TEXT_MUTED.r, RixofUI.COL_TEXT_MUTED.g, RixofUI.COL_TEXT_MUTED.b, 0.35)
	else:
		sb.bg_color = RixofUI.accent(0.24) if selected else RixofUI.graphite(0.32)
		sb.border_color = RixofUI.COL_ACCENT if selected else Color(RixofUI.COL_TEXT.r, RixofUI.COL_TEXT.g, RixofUI.COL_TEXT.b, 0.35)
	sb.set_border_width_all(2 if selected else 1)
	sb.set_corner_radius_all(12)
	h.add_theme_stylebox_override("panel", sb)
	var grip := h.get_node_or_null("ResizeGrip") as Control
	if grip != null:
		grip.visible = selected
		grip.position = Vector2(maxf(0.0, h.size.x - 22.0), maxf(0.0, h.size.y - 22.0))


func _sync_all_handles() -> void:
	if _main == null:
		return
	_main._apply_hud_scale_now()
	for id in _handles.keys():
		var h: Panel = _handles[id]
		var ctrl: Control = _main._get_hud_item_control(id)
		if ctrl == null or not is_instance_valid(h):
			continue
		var gr := ctrl.get_global_rect()
		h.global_position = gr.position
		h.size = gr.size
		var shown := _is_shown(id)
		_style_handle(h, id == _selected_id, shown)
		var sc: float = _main._get_hud_item_scale(id)
		var tag := h.get_node_or_null("Tag") as Label
		if tag != null:
			if shown:
				tag.text = "%s\n%d%%" % [_label_for(id), int(round(sc * 100.0))]
			else:
				tag.text = "%s\n(%s)" % [_label_for(id), "скрыто" if _is_ru() else "hidden"]

	if _btn_widgets != null:
		if _catalog_open:
			RixofUI.style_accent_button(_btn_widgets, 11, 10, 5)
		else:
			RixofUI.style_button(_btn_widgets, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 11, 10, 5)
	if _btn_snap != null:
		_btn_snap.text = ("СЕТКА: ВКЛ" if _snap_grid else "СЕТКА: ВЫКЛ") if _is_ru() else ("SNAP: ON" if _snap_grid else "SNAP: OFF")
	if _btn_shown != null:
		_btn_shown.visible = _selected_id in CAN_HIDE
		_btn_shown.text = ("СКРЫТЬ" if _is_ru() else "HIDE") if _is_shown(_selected_id) else ("ПОКАЗАТЬ" if _is_ru() else "SHOW")
	if _lbl_selected != null:
		_lbl_selected.text = _label_for(_selected_id)
	if _lbl_size_val != null:
		_lbl_size_val.text = "%d%%" % int(round(_main._get_hud_item_scale(_selected_id) * 100.0))
	if _lbl_margin_val != null:
		_lbl_margin_val.text = "%d px" % int(round(_main.hud_edge_margin))
	if _btn_steer_preview != null:
		_btn_steer_preview.text = ("ВИД: РУЛЬ" if _main.steering_mode == 1 else "ВИД: КНОПКИ") if _is_ru() else ("STEER: WHEEL" if _main.steering_mode == 1 else "STEER: BTNS")
	if _btn_gear_preview != null:
		_btn_gear_preview.text = (["КПП: АВТО", "КПП: ПОЛУАВТ.", "КПП: МКПП"] if _is_ru() else ["GEAR: AUTO", "GEAR: SEMI", "GEAR: MANUAL"])[_main.gearbox_mode]
	queue_redraw()


func _on_handle_gui_input(id: String, event: InputEvent) -> void:
	if event.device == InputEvent.DEVICE_ID_EMULATION:
		return
	var pointer := -1
	if event is InputEventScreenTouch or event is InputEventScreenDrag:
		pointer = event.index
	if event is InputEventMouseButton or event is InputEventScreenTouch:
		if event is InputEventMouseButton and event.button_index != MOUSE_BUTTON_LEFT:
			return
		var h: Panel = _handles.get(id, null)
		if h == null:
			return
		if event.pressed and _drag_pointer == -2:
			_selected_id = id
			_drag_pointer = pointer
			_drag_id = id
			_drag_mode = "move"
			var gpos: Vector2 = h.get_global_transform() * event.position
			_drag_offset = gpos - h.global_position
			_sync_all_handles()
			accept_event()
		elif not event.pressed and _drag_pointer == pointer and _drag_mode == "move":
			_drag_pointer = -2
			_drag_id = ""
			_drag_mode = ""
			accept_event()
	elif (event is InputEventMouseMotion or event is InputEventScreenDrag) and _drag_pointer == pointer and _drag_id == id and _drag_mode == "move":
		var h: Panel = _handles.get(id, null)
		if h == null or _main == null:
			return
		var gpos: Vector2 = h.get_global_transform() * event.position
		var target_top_left := gpos - _drag_offset
		if _snap_grid and _main.hud_root != null:
			var origin: Vector2 = _main.hud_root.get_global_rect().position
			target_top_left = origin + ((target_top_left - origin) / 8.0).round() * 8.0
		_main._set_hud_item_from_global_pos(id, target_top_left)
		_sync_all_handles()
		accept_event()


func _on_grip_gui_input(id: String, event: InputEvent) -> void:
	if event.device == InputEvent.DEVICE_ID_EMULATION:
		return
	var pointer := -1
	if event is InputEventScreenTouch or event is InputEventScreenDrag:
		pointer = event.index
	var h: Panel = _handles.get(id, null)
	if h == null or _main == null:
		return
	var grip := h.get_node_or_null("ResizeGrip") as Control
	if grip == null:
		return
	if event is InputEventMouseButton or event is InputEventScreenTouch:
		if event is InputEventMouseButton and event.button_index != MOUSE_BUTTON_LEFT:
			return
		if event.pressed and _drag_pointer == -2:
			_selected_id = id
			_drag_pointer = pointer
			_drag_id = id
			_drag_mode = "resize"
			_resize_start_gpos = grip.get_global_transform() * event.position
			_resize_start_scale = _main._get_hud_item_scale(id)
			_resize_base_len = maxf(64.0, h.size.length() / maxf(_resize_start_scale, 0.2))
			accept_event()
		elif not event.pressed and _drag_pointer == pointer and _drag_mode == "resize":
			_drag_pointer = -2
			_drag_id = ""
			_drag_mode = ""
			accept_event()
	elif (event is InputEventMouseMotion or event is InputEventScreenDrag) and _drag_pointer == pointer and _drag_id == id and _drag_mode == "resize":
		var cur_gpos: Vector2 = grip.get_global_transform() * event.position
		var delta_v := cur_gpos - _resize_start_gpos
		var proj := (delta_v.x + delta_v.y) * 0.7071
		var new_sc := clampf(snappedf(_resize_start_scale + proj / _resize_base_len, 0.05), 0.50, 1.85)
		_main._set_hud_item_scale(id, new_sc)
		_sync_all_handles()
		accept_event()


func _nudge_selected_scale(delta: float) -> void:
	if _main == null:
		return
	var cur: float = _main._get_hud_item_scale(_selected_id)
	_main._set_hud_item_scale(_selected_id, clampf(snappedf(cur + delta, 0.05), 0.50, 1.85))
	_sync_all_handles()


func _nudge_edge_margin(delta: float) -> void:
	if _main == null:
		return
	_main.hud_edge_margin = clampf(snappedf(_main.hud_edge_margin + delta, 4.0), 0.0, 80.0)
	_main._apply_hud_scale()
	_sync_all_handles()


func _on_reset_all() -> void:
	if _main == null:
		return
	_main._reset_custom_hud_layout()
	_rebuild_handles()
	_rebuild_catalog_rows()


func _on_done() -> void:
	if _main != null:
		_main._close_hud_layout_editor()
	closed.emit()
