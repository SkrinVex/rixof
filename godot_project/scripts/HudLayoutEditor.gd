extends Control
class_name HudLayoutEditor

# Full Interactive Mobile HUD Layout Editor for Rixof:
# - Independently drag & resize Gas, Brake, Handbrake, Reverse / Manual Gears + Clutch,
#   Steer Left/Right OR Virtual Steering Wheel, and Gauges.
# - Live Android safe screen-edge margin frame (dead-zone inset from corner gestures).
# - Strict single-pointer tracking (ignores DEVICE_ID_EMULATION) -> ZERO phantom touches!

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
	"map": "КАРТА",
	"damage": "ПОВРЕЖДЕНИЯ",
	"dummy_injury": "МАНЕКЕНЫ",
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
	"map": "MAP",
	"damage": "DAMAGE",
	"dummy_injury": "DUMMIES",
}

var _main: Node = null
var _selected_id: String = "gas"
var _handles: Dictionary = {} # item_id -> Panel
var _drag_pointer: int = -2
var _drag_id: String = ""
var _drag_offset: Vector2 = Vector2.ZERO

var _toolbar: PanelContainer = null
var _lbl_selected: Label = null
var _lbl_size_val: Label = null
var _lbl_margin_val: Label = null
var _btn_steer_preview: Button = null
var _btn_gear_preview: Button = null
var _btn_shown: Button = null
var _done_btn: Button = null

const CAN_HIDE := ["map", "damage", "dummy_injury"]

func setup(main_node: Node) -> void:
	_main = main_node

func _is_ru() -> bool:
	return _main != null and str(_main.language_code) == "ru"

func _label_for(id: String) -> String:
	var tbl := ITEM_LABELS_RU if _is_ru() else ITEM_LABELS_EN
	return str(tbl.get(id, id.to_upper()))

func _ready() -> void:
	name = "HudLayoutEditor"
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	_build_ui()
	_rebuild_handles()
	resized.connect(_sync_all_handles, CONNECT_DEFERRED)

func _draw() -> void:
	# Subtle dark backdrop + crisp amber safe-area frame showing exact screen-edge dead-zone inset!
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.03, 0.05, 0.08, 0.44), true)
	if _main == null or _main.hud_root == null:
		return
	var area: Rect2 = _main.hud_root.get_global_rect()
	var local_area := Rect2(area.position - global_position, area.size)
	# Tint outer dead-zone margins softly so the player clearly sees Android gesture-safe zone
	var dead_col := RixofUI.accent(0.14)
	if local_area.position.x > 1.0:
		draw_rect(Rect2(0, 0, local_area.position.x, size.y), dead_col, true)
	var right_x := local_area.position.x + local_area.size.x
	if right_x < size.x - 1.0:
		draw_rect(Rect2(right_x, 0, size.x - right_x, size.y), dead_col, true)
	var bot_y := local_area.position.y + local_area.size.y
	if bot_y < size.y - 1.0:
		draw_rect(Rect2(local_area.position.x, bot_y, local_area.size.x, size.y - bot_y), dead_col, true)
	draw_rect(local_area, RixofUI.accent(0.65), false, 2.0)

func _build_ui() -> void:
	_toolbar = PanelContainer.new()
	_toolbar.name = "Toolbar"
	_toolbar.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	_toolbar.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_toolbar.position.y = 14.0
	_toolbar.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.94), 18, 14, 14, 10, 10))
	add_child(_toolbar)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 6)
	_toolbar.add_child(vb)

	# Row 1: Selected item + Scale (- / +) + Reset + Done
	var r1 := HBoxContainer.new()
	r1.add_theme_constant_override("separation", 6)
	vb.add_child(r1)

	_lbl_selected = Label.new()
	_lbl_selected.custom_minimum_size = Vector2(118, 0)
	_lbl_selected.add_theme_font_size_override("font_size", 13)
	_lbl_selected.add_theme_color_override("font_color", Color(0.98, 0.68, 0.22))
	r1.add_child(_lbl_selected)

	var btn_sz_m := _make_btn("−", Vector2(42, 38), false)
	btn_sz_m.pressed.connect(func(): _nudge_selected_scale(-0.10))
	r1.add_child(btn_sz_m)

	_lbl_size_val = Label.new()
	_lbl_size_val.custom_minimum_size = Vector2(48, 0)
	_lbl_size_val.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_lbl_size_val.add_theme_font_size_override("font_size", 13)
	_lbl_size_val.add_theme_color_override("font_color", Color(0.92, 0.95, 0.98))
	r1.add_child(_lbl_size_val)

	var btn_sz_p := _make_btn("+", Vector2(42, 38), false)
	btn_sz_p.pressed.connect(func(): _nudge_selected_scale(0.10))
	r1.add_child(btn_sz_p)

	# The map and the damage diagram can be taken off the screen; here they stay visible as empty frames.
	_btn_shown = _make_btn("", Vector2(96, 38), false)
	_btn_shown.name = "Shown"
	_btn_shown.pressed.connect(func():
		_set_shown(_selected_id, not _is_shown(_selected_id))
		_sync_all_handles())
	r1.add_child(_btn_shown)

	var btn_reset := _make_btn("СБРОС" if _is_ru() else "RESET", Vector2(78, 38), false)
	btn_reset.name = "Reset"
	btn_reset.pressed.connect(_on_reset_all)
	r1.add_child(btn_reset)

	_done_btn = _make_btn("ГОТОВО" if _is_ru() else "DONE", Vector2(88, 38), true)
	_done_btn.name = "Done"
	_done_btn.pressed.connect(_on_done)
	r1.add_child(_done_btn)

	# Row 2: Screen Edge Margin (- / +) + Mode preview chips (Steer Buttons/Wheel, Auto/Manual)
	var r2 := HBoxContainer.new()
	r2.add_theme_constant_override("separation", 6)
	vb.add_child(r2)

	var m_lbl := Label.new()
	m_lbl.text = "ОТСТУП КРАЁВ:" if _is_ru() else "EDGE MARGIN:"
	m_lbl.add_theme_font_size_override("font_size", 12)
	m_lbl.add_theme_color_override("font_color", Color(0.75, 0.82, 0.90))
	r2.add_child(m_lbl)

	var btn_m_m := _make_btn("−", Vector2(36, 32), false)
	btn_m_m.pressed.connect(func(): _nudge_edge_margin(-8.0))
	r2.add_child(btn_m_m)

	_lbl_margin_val = Label.new()
	_lbl_margin_val.custom_minimum_size = Vector2(46, 0)
	_lbl_margin_val.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_lbl_margin_val.add_theme_font_size_override("font_size", 12)
	_lbl_margin_val.add_theme_color_override("font_color", Color(0.96, 0.72, 0.28))
	r2.add_child(_lbl_margin_val)

	var btn_m_p := _make_btn("+", Vector2(36, 32), false)
	btn_m_p.pressed.connect(func(): _nudge_edge_margin(8.0))
	r2.add_child(btn_m_p)

	_btn_steer_preview = _make_btn("", Vector2(106, 32), false)
	_btn_steer_preview.pressed.connect(func():
		if _main == null: return
		_main.steering_mode = 1 if _main.steering_mode == 0 else 0
		_main._update_touch_controls_visibility()
		_main._apply_hud_scale_now()
		_rebuild_handles()
	)
	r2.add_child(_btn_steer_preview)

	_btn_gear_preview = _make_btn("", Vector2(96, 32), false)
	_btn_gear_preview.pressed.connect(func():
		if _main == null: return
		_main.gearbox_mode = (_main.gearbox_mode + 1) % 3
		if _main.sim_node != null:
			_main.sim_node.set_gearbox_mode(_main.gearbox_mode)
		_main._update_touch_controls_visibility()
		_main._apply_hud_scale_now()
		_rebuild_handles()
	)
	r2.add_child(_btn_gear_preview)

	var hint := Label.new()
	hint.text = "Перетаскивайте кнопки пальцем • Нажмите на элемент, чтобы изменить размер" if _is_ru() else "Drag any button to move • Tap an element to adjust its size"
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.add_theme_font_size_override("font_size", 11)
	hint.add_theme_color_override("font_color", Color(0.64, 0.72, 0.82))
	vb.add_child(hint)

func _make_btn(txt: String, min_sz: Vector2, accent: bool) -> Button:
	var b := Button.new()
	b.text = txt
	b.custom_minimum_size = min_sz
	b.add_theme_font_size_override("font_size", 12)
	if accent:
		RixofUI.style_accent_button(b, 12, 12, 6)
	else:
		RixofUI.style_button(b, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 12, 6)
	return b

func _active_item_ids() -> Array[String]:
	var ids: Array[String] = ["gas", "brake", "handbrake", "gauges"]
	if _main != null:
		if _main.steering_mode == 1:
			ids.append("wheel")
		elif _main.steering_mode == 0:
			ids.append("steer_left")
			ids.append("steer_right")
		if _main.gearbox_mode > 0:
			ids.append("gears")
			if _main.gearbox_mode == 2: ids.append("clutch")
		else:
			ids.append("reverse")
		ids.append("map")
		ids.append("damage")
		ids.append("dummy_injury")
	return ids

func _rebuild_handles() -> void:
	for h in _handles.values():
		if is_instance_valid(h):
			h.queue_free()
	_handles.clear()
	_drag_pointer = -2
	_drag_id = ""

	var ids := _active_item_ids()
	if not (_selected_id in ids) and not ids.is_empty():
		_selected_id = ids[0]

	for id in ids:
		var h := Panel.new()
		h.name = "Handle_" + id
		h.mouse_filter = Control.MOUSE_FILTER_STOP
		var lbl := Label.new()
		lbl.name = "Tag"
		lbl.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
		lbl.grow_horizontal = Control.GROW_DIRECTION_BOTH
		lbl.grow_vertical = Control.GROW_DIRECTION_BOTH
		lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		lbl.add_theme_font_size_override("font_size", 12)
		lbl.add_theme_color_override("font_color", Color(1.0, 0.98, 0.92))
		lbl.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.92))
		lbl.add_theme_constant_override("shadow_offset_x", 1)
		lbl.add_theme_constant_override("shadow_offset_y", 1)
		lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		h.add_child(lbl)
		var cap_id := id
		h.gui_input.connect(func(ev: InputEvent): _on_handle_gui_input(cap_id, ev))
		add_child(h)
		# Keep toolbar on top of all handles!
		if _toolbar != null:
			move_child(h, _toolbar.get_index())
		_handles[id] = h

	_sync_all_handles()

func _is_shown(id: String) -> bool:
	match id:
		"map": return int(_main.survey_map_pref) != 0
		"damage": return _main.show_damage_diagram
		"dummy_injury": return _main.show_dummy_injury_panel
	return true

func _set_shown(id: String, on: bool) -> void:
	match id:
		"map": _main._set_survey_map_mode(1 if on else 0, false)
		"damage":
			_main.show_damage_diagram = on
			_main._update_touch_controls_visibility()
		"dummy_injury":
			_main.show_dummy_injury_panel = on
			_main._update_touch_controls_visibility()

func _style_handle(h: Panel, selected: bool) -> void:
	var col := RixofUI.accent(0.36) if selected else RixofUI.graphite(0.55)
	h.add_theme_stylebox_override("panel", RixofUI.box(col, 14, 0, 0, 0, 0))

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
		_style_handle(h, id == _selected_id)
		var sc: float = _main._get_hud_item_scale(id)
		var tag := h.get_node_or_null("Tag") as Label
		if tag != null:
			tag.text = "%s\n%s" % [_label_for(id), "%d%%" % int(round(sc * 100.0)) if _is_shown(id) else ("скрыто" if _is_ru() else "hidden")]
			tag.modulate.a = 1.0 if _is_shown(id) else 0.6

	if _btn_shown != null:
		_btn_shown.visible = _selected_id in CAN_HIDE
		if _is_shown(_selected_id):
			_btn_shown.text = "СКРЫТЬ" if _is_ru() else "HIDE"
		else:
			_btn_shown.text = "ПОКАЗАТЬ" if _is_ru() else "SHOW"
	if _lbl_selected != null:
		_lbl_selected.text = _label_for(_selected_id)
	if _lbl_size_val != null:
		_lbl_size_val.text = "%d%%" % int(round(_main._get_hud_item_scale(_selected_id) * 100.0))
	if _lbl_margin_val != null:
		_lbl_margin_val.text = "%d px" % int(round(_main.hud_edge_margin))
	if _btn_steer_preview != null:
		if _is_ru():
			_btn_steer_preview.text = "ВИД: РУЛЬ" if _main.steering_mode == 1 else "ВИД: КНОПКИ"
		else:
			_btn_steer_preview.text = "STEER: WHEEL" if _main.steering_mode == 1 else "STEER: BTNS"
	if _btn_gear_preview != null:
		if _is_ru():
			_btn_gear_preview.text = ["КПП: АВТО", "КПП: ПОЛУАВТ.", "КПП: МКПП"][_main.gearbox_mode]
		else:
			_btn_gear_preview.text = ["GEAR: AUTO", "GEAR: SEMI", "GEAR: MANUAL"][_main.gearbox_mode]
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
			var gpos: Vector2 = h.get_global_transform() * event.position
			_drag_offset = gpos - h.global_position
			_sync_all_handles()
			accept_event()
		elif not event.pressed and _drag_pointer == pointer:
			_drag_pointer = -2
			_drag_id = ""
			accept_event()
	elif (event is InputEventMouseMotion or event is InputEventScreenDrag) and _drag_pointer == pointer and _drag_id == id:
		var h: Panel = _handles.get(id, null)
		if h == null or _main == null:
			return
		var gpos: Vector2 = h.get_global_transform() * event.position
		var target_top_left := gpos - _drag_offset
		_main._set_hud_item_from_global_pos(id, target_top_left)
		_sync_all_handles()
		accept_event()

func _nudge_selected_scale(delta: float) -> void:
	if _main == null:
		return
	var cur: float = _main._get_hud_item_scale(_selected_id)
	_main._set_hud_item_scale(_selected_id, clampf(snappedf(cur + delta, 0.05), 0.55, 1.85))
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
	_sync_all_handles()

func _on_done() -> void:
	if _main != null:
		_main._close_hud_layout_editor()
	closed.emit()
