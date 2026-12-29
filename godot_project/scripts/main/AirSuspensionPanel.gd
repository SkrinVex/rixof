extends PanelContainer
class_name AirSuspensionPanel
## Universal Pneumatic Air Suspension ("Air Ride") live controller panel.
## Matte graphite + amber design matching RixofUI (no borders/gradients).
## Works on any vehicle with springs (official or mod): 4-corner digital PSI/cm readout,
## pressurized air tank + electric compressor status, 4 one-tap presets, axle & 4-corner rockers.

const PRESETS := [
	{"id": "slam",   "en": "AIR OUT", "ru": "В ПОЛ",  "h": -0.135},
	{"id": "low",    "en": "LOW",     "ru": "НИЗКО",  "h": -0.055},
	{"id": "ride",   "en": "RIDE",    "ru": "НОРМА",  "h": 0.0},
	{"id": "lift",   "en": "LIFT",    "ru": "ВВЕРХ",  "h": 0.115},
]
const STEP_M := 0.025
const MIN_H := -0.14
const MAX_H := 0.14

var main: Node
var _tank_lbl: Label
var _tank_bar: ProgressBar
var _comp_badge: Label
var _corner_lbls: Array[Label] = []
var _preset_btns: Dictionary = {}
var _corner_mode: bool = false
var _axle_box: Control
var _corner_box: Control
var _mode_btn: Button
var _targets: PackedFloat32Array = PackedFloat32Array([0.0, 0.0, 0.0, 0.0])
var _hold_mask: PackedInt32Array = PackedInt32Array([0, 0, 0, 0])
var _hold_dir: float = 0.0
var _refresh_accum: float = 0.0
var _synced_actor: int = -1


func setup(m: Node) -> void:
	main = m
	name = "AirSuspensionPanel"
	visible = false
	z_index = 42
	anchor_left = 1.0
	anchor_right = 1.0
	anchor_top = 0.5
	anchor_bottom = 0.5
	offset_left = -316.0
	offset_right = -16.0
	offset_top = -230.0
	offset_bottom = 230.0
	_build_ui()


func refresh_theme() -> void:
	for c in get_children():
		remove_child(c)
		c.queue_free()
	_corner_lbls.clear()
	_preset_btns.clear()
	_build_ui()
	if visible:
		sync_from_sim()


func open() -> void:
	sync_from_sim()
	visible = true


func sync_from_sim() -> void:
	if main == null or main.sim_node == null:
		return
	_synced_actor = main.sim_node.get_active_vehicle_index()
	var st: Dictionary = main.sim_node.get_vehicle_air_suspension()
	var tgs: PackedFloat32Array = st.get("targets", PackedFloat32Array())
	if tgs.size() >= 4:
		for i in 4:
			_targets[i] = tgs[i]
	_update_display(st)


func _build_ui() -> void:
	add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.95), 18, 14, 14, 12, 12))
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 8)
	add_child(vb)

	# Header
	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 6)
	vb.add_child(hdr)
	var title := Label.new()
	title.text = Loc.t("AIR SUSPENSION", "ПНЕВМОПОДВЕСКА")
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.add_theme_font_override("font", RixofUI.ui_bold_font())
	title.add_theme_font_size_override("font_size", 14)
	title.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	hdr.add_child(title)

	_comp_badge = Label.new()
	_comp_badge.text = Loc.t("COMP", "КОМПР.")
	_comp_badge.visible = false
	_comp_badge.add_theme_font_override("font", RixofUI.mono_bold_font())
	_comp_badge.add_theme_font_size_override("font_size", 10)
	_comp_badge.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
	hdr.add_child(_comp_badge)

	var xbtn := Button.new()
	xbtn.text = "✕"
	xbtn.focus_mode = Control.FOCUS_NONE
	xbtn.custom_minimum_size = Vector2(30, 30)
	RixofUI.style_button(xbtn, RixofUI.asphalt(0.95), RixofUI.COL_ASPHALT_HOVER, 10, 4, 2, false)
	xbtn.pressed.connect(func(): visible = false)
	hdr.add_child(xbtn)

	# Digital gauge card: Tank PSI + 4-corner live height & PSI
	var gcard := PanelContainer.new()
	gcard.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.96), 12, 10, 10, 8, 8))
	vb.add_child(gcard)
	var gvb := VBoxContainer.new()
	gvb.add_theme_constant_override("separation", 6)
	gcard.add_child(gvb)

	var tank_row := HBoxContainer.new()
	tank_row.add_theme_constant_override("separation", 8)
	gvb.add_child(tank_row)
	_tank_lbl = Label.new()
	_tank_lbl.text = Loc.t("TANK 145 PSI", "РЕСИВЕР 145 PSI")
	_tank_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tank_lbl.add_theme_font_override("font", RixofUI.mono_bold_font())
	_tank_lbl.add_theme_font_size_override("font_size", 11)
	_tank_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	tank_row.add_child(_tank_lbl)

	_tank_bar = ProgressBar.new()
	_tank_bar.min_value = 0.0
	_tank_bar.max_value = 150.0
	_tank_bar.value = 145.0
	_tank_bar.show_percentage = false
	_tank_bar.custom_minimum_size = Vector2(110, 7)
	_tank_bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var sbg := StyleBoxFlat.new()
	sbg.bg_color = Color(0.18, 0.21, 0.26, 0.85)
	sbg.set_corner_radius_all(4)
	var sfg := StyleBoxFlat.new()
	sfg.bg_color = RixofUI.COL_ACCENT
	sfg.set_corner_radius_all(4)
	_tank_bar.add_theme_stylebox_override("background", sbg)
	_tank_bar.add_theme_stylebox_override("fill", sfg)
	tank_row.add_child(_tank_bar)

	var cgrid := GridContainer.new()
	cgrid.columns = 2
	cgrid.add_theme_constant_override("h_separation", 8)
	cgrid.add_theme_constant_override("v_separation", 4)
	gvb.add_child(cgrid)
	var cnames := [
		Loc.t("FL", "ПЛ"), Loc.t("FR", "ПП"),
		Loc.t("RL", "ЗЛ"), Loc.t("RR", "ЗП"),
	]
	for i in 4:
		var cl := Label.new()
		cl.text = "%s  +0.0 · 60 PSI" % cnames[i]
		cl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		cl.add_theme_font_override("font", RixofUI.mono_font())
		cl.add_theme_font_size_override("font_size", 11)
		cl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
		cgrid.add_child(cl)
		_corner_lbls.append(cl)

	# 4 Quick 1-tap Presets
	var pgrid := GridContainer.new()
	pgrid.columns = 4
	pgrid.add_theme_constant_override("h_separation", 5)
	vb.add_child(pgrid)
	for pr in PRESETS:
		var b := Button.new()
		b.text = Loc.t(pr["en"], pr["ru"])
		b.focus_mode = Control.FOCUS_NONE
		b.custom_minimum_size = Vector2(0, 34)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.add_theme_font_override("font", RixofUI.ui_bold_font())
		b.add_theme_font_size_override("font_size", 11)
		RixofUI.style_button(b, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 4, 4, false)
		var hval: float = float(pr["h"])
		b.pressed.connect(func(): _apply_all_height(hval))
		pgrid.add_child(b)
		_preset_btns[str(pr["id"])] = b

	# Mode toggle: Axles (All / Front / Rear / L / R) vs 4-Corner Individual
	var mrow := HBoxContainer.new()
	mrow.add_theme_constant_override("separation", 6)
	vb.add_child(mrow)
	_mode_btn = Button.new()
	_mode_btn.focus_mode = Control.FOCUS_NONE
	_mode_btn.custom_minimum_size = Vector2(0, 30)
	_mode_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mode_btn.add_theme_font_size_override("font_size", 11)
	RixofUI.style_button(_mode_btn, RixofUI.asphalt(0.92), RixofUI.COL_ASPHALT_HOVER, 9, 8, 4, false)
	_mode_btn.pressed.connect(func():
		_corner_mode = not _corner_mode
		_sync_mode_visibility()
	)
	mrow.add_child(_mode_btn)

	# Axle & Side Rockers (default mode — super handy on phones!)
	var avb := VBoxContainer.new()
	avb.add_theme_constant_override("separation", 5)
	vb.add_child(avb)
	_axle_box = avb
	_add_rocker_row(avb, Loc.t("ALL", "ВСЁ"), PackedInt32Array([1, 1, 1, 1]))
	_add_rocker_row(avb, Loc.t("FRONT", "ПЕРЕД"), PackedInt32Array([1, 1, 0, 0]))
	_add_rocker_row(avb, Loc.t("REAR", "ЗАД"), PackedInt32Array([0, 0, 1, 1]))
	_add_rocker_row(avb, Loc.t("LEFT", "ЛЕВО"), PackedInt32Array([1, 0, 1, 0]))
	_add_rocker_row(avb, Loc.t("RIGHT", "ПРАВО"), PackedInt32Array([0, 1, 0, 1]))

	# Individual 4-Corner Rockers (FL / FR / RL / RR for lowrider / 3-wheel stance!)
	var cvb := VBoxContainer.new()
	cvb.add_theme_constant_override("separation", 5)
	vb.add_child(cvb)
	_corner_box = cvb
	_add_rocker_row(cvb, Loc.t("FRONT LEFT", "ПЕРЕД ЛЕВ."), PackedInt32Array([1, 0, 0, 0]))
	_add_rocker_row(cvb, Loc.t("FRONT RIGHT", "ПЕРЕД ПРАВ."), PackedInt32Array([0, 1, 0, 0]))
	_add_rocker_row(cvb, Loc.t("REAR LEFT", "ЗАД ЛЕВ."), PackedInt32Array([0, 0, 1, 0]))
	_add_rocker_row(cvb, Loc.t("REAR RIGHT", "ЗАД ПРАВ."), PackedInt32Array([0, 0, 0, 1]))

	_sync_mode_visibility()


func _sync_mode_visibility() -> void:
	if _axle_box != null:
		_axle_box.visible = not _corner_mode
	if _corner_box != null:
		_corner_box.visible = _corner_mode
	if _mode_btn != null:
		_mode_btn.text = Loc.t("MODE: 4 CORNERS (FL/FR/RL/RR)", "РЕЖИМ: 4 КОНТУРА (ПЛ/ПП/ЗЛ/ЗП)") if _corner_mode \
			else Loc.t("MODE: AXLES & SIDES", "РЕЖИМ: ОСИ И СТОРОНЫ")


func _add_rocker_row(parent: Control, label_txt: String, mask: PackedInt32Array) -> void:
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 6)
	parent.add_child(hb)
	var lbl := Label.new()
	lbl.text = label_txt
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	lbl.add_theme_font_size_override("font_size", 12)
	lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	hb.add_child(lbl)

	var dn := Button.new()
	dn.text = "▼"
	dn.focus_mode = Control.FOCUS_NONE
	dn.custom_minimum_size = Vector2(58, 34)
	dn.add_theme_font_size_override("font_size", 13)
	RixofUI.style_button(dn, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 6, 4, false)
	dn.button_down.connect(func():
		_nudge(mask, -STEP_M)
		_hold_mask = mask
		_hold_dir = -1.0
	)
	dn.button_up.connect(_clear_hold)
	hb.add_child(dn)

	var up := Button.new()
	up.text = "▲"
	up.focus_mode = Control.FOCUS_NONE
	up.custom_minimum_size = Vector2(58, 34)
	up.add_theme_font_size_override("font_size", 13)
	RixofUI.style_button(up, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 6, 4, false)
	up.button_down.connect(func():
		_nudge(mask, STEP_M)
		_hold_mask = mask
		_hold_dir = 1.0
	)
	up.button_up.connect(_clear_hold)
	hb.add_child(up)


func _clear_hold() -> void:
	_hold_dir = 0.0
	_hold_mask = PackedInt32Array([0, 0, 0, 0])


func _apply_all_height(h: float) -> void:
	var ch := clampf(h, MIN_H, MAX_H)
	for i in 4:
		_targets[i] = ch
	_push_targets()


func _nudge(mask: PackedInt32Array, delta_h: float) -> void:
	for i in 4:
		if i < mask.size() and mask[i] != 0:
			_targets[i] = clampf(_targets[i] + delta_h, MIN_H, MAX_H)
	_push_targets()


func _push_targets() -> void:
	if main == null or main.sim_node == null:
		return
	main.sim_node.set_vehicle_air_suspension(true, _targets)
	_update_display(main.sim_node.get_vehicle_air_suspension())


func _process(delta: float) -> void:
	if not visible or main == null or main.sim_node == null:
		_clear_hold()
		return
	var cur_ai: int = main.sim_node.get_active_vehicle_index()
	if cur_ai != _synced_actor:
		_clear_hold()
		sync_from_sim()
		return
	if _hold_dir != 0.0:
		var rate := 0.20 if _hold_dir > 0.0 else 0.28
		var changed := false
		for i in 4:
			if _hold_mask[i] != 0:
				var nv := clampf(_targets[i] + _hold_dir * rate * delta, MIN_H, MAX_H)
				if absf(nv - _targets[i]) > 1e-4:
					_targets[i] = nv
					changed = true
		if changed:
			main.sim_node.set_vehicle_air_suspension(true, _targets)
	_refresh_accum += delta
	if _refresh_accum >= 0.08:
		_refresh_accum = 0.0
		var st: Dictionary = main.sim_node.get_vehicle_air_suspension()
		if not bool(st.get("enabled", false)):
			visible = false
			return
		_update_display(st)


func _update_display(st: Dictionary) -> void:
	var psi := float(st.get("tank_psi", 0.0))
	var comp := bool(st.get("compressor_on", false))
	if _tank_lbl != null:
		_tank_lbl.text = Loc.t("TANK %d PSI", "РЕСИВЕР %d PSI") % roundi(psi)
	if _tank_bar != null:
		_tank_bar.value = psi
	if _comp_badge != null:
		_comp_badge.visible = comp
	var cur: PackedFloat32Array = st.get("current", PackedFloat32Array())
	var bpsi: PackedFloat32Array = st.get("bag_psi", PackedFloat32Array())
	var cnames := [Loc.t("FL", "ПЛ"), Loc.t("FR", "ПП"), Loc.t("RL", "ЗЛ"), Loc.t("RR", "ЗП")]
	for i in mini(4, _corner_lbls.size()):
		var cm := (cur[i] if i < cur.size() else 0.0) * 100.0
		var bp := roundi(bpsi[i] if i < bpsi.size() else 0.0)
		_corner_lbls[i].text = "%s %+5.1fсм · %3d PSI" % [cnames[i], cm, bp] if Loc.lang == "ru" \
			else "%s %+5.1fcm · %3d PSI" % [cnames[i], cm, bp]
	for pr in PRESETS:
		var id := str(pr["id"])
		var b: Button = _preset_btns.get(id, null)
		if b == null:
			continue
		var hval: float = float(pr["h"])
		var active := true
		for i in 4:
			if absf(_targets[i] - hval) > 0.008:
				active = false
				break
		if active:
			RixofUI.style_button(b, RixofUI.COL_ACCENT, RixofUI.COL_ACCENT_HOVER, 10, 4, 4, true)
		else:
			RixofUI.style_button(b, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 4, 4, false)
