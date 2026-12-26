extends PanelContainer
## Skin of one seat: a grid of portraits and a large seated model that turns under a finger or the mouse.
## Opened from the DUMMIES panel, stands to the left of it so the car stays in sight.

const RIG := preload("res://scripts/OccupantRig.gd")
# A seated person facing +Z, metres from the hip: hips, chest, neck, head, elbow and hand L, R, knee and foot L, R.
const POSE := [Vector3.ZERO, Vector3(0, 0.295, -0.170), Vector3(0, 0.445, -0.200), Vector3(0, 0.608, -0.234),
	Vector3(0.235, 0.253, 0.054), Vector3(0.160, 0.331, 0.319), Vector3(-0.235, 0.253, 0.054), Vector3(-0.160, 0.331, 0.319),
	Vector3(0.143, 0.022, 0.424), Vector3(0.121, -0.254, 0.313), Vector3(-0.140, 0.022, 0.424), Vector3(-0.119, -0.254, 0.313)]
const POSE_SCALE := 0.92

signal chosen(slot: int, id: String)
signal chosen_for_all(id: String)
signal shuffled

var main: Node
var slot := 0
var current := ""

var _title: Label
var _name: Label
var _grid: GridContainer
var _btn_all: Button
var _btn_random: Button
var _view: SubViewportContainer
var _vp: SubViewport
var _pivot: Node3D
var _rig: OccupantRig
var _yaw := 0.5
var _drag := -1000                # pointer that turns the model: finger index, -1 mouse
var _idle := 0.0


func setup(m: Node) -> void:
	main = m
	name = "SkinPicker"
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP
	anchor_left = 1.0
	anchor_right = 1.0
	offset_left = -1022.0
	offset_right = -446.0
	offset_top = 66.0
	offset_bottom = 532.0
	RixofUI.style_panel(self, RixofUI.graphite(0.95), 18, 16, 14)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 8)
	add_child(vb)

	var head := HBoxContainer.new()
	vb.add_child(head)
	_title = Label.new()
	_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title.clip_text = true
	_title.add_theme_font_size_override("font_size", 14)
	_title.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
	head.add_child(_title)
	var x := _button("X", func() -> void: hide())
	x.custom_minimum_size = Vector2(40, 36)
	head.add_child(x)

	var row := HBoxContainer.new()
	row.size_flags_vertical = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override("separation", 10)
	vb.add_child(row)
	var sc := ScrollContainer.new()
	sc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	row.add_child(sc)
	_grid = GridContainer.new()
	_grid.columns = 3
	_grid.add_theme_constant_override("h_separation", 6)
	_grid.add_theme_constant_override("v_separation", 6)
	sc.add_child(_grid)

	var right := VBoxContainer.new()
	right.custom_minimum_size = Vector2(232, 0)
	row.add_child(right)
	_view = SubViewportContainer.new()
	_view.stretch = true
	_view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_view.mouse_default_cursor_shape = Control.CURSOR_DRAG
	_view.gui_input.connect(_turn)
	right.add_child(_view)
	_name = Label.new()
	_name.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_name.clip_text = true
	_name.add_theme_font_size_override("font_size", 15)
	right.add_child(_name)

	var foot := HBoxContainer.new()
	foot.add_theme_constant_override("separation", 6)
	vb.add_child(foot)
	_btn_all = _button("", func() -> void: chosen_for_all.emit(current))
	_btn_random = _button("", func() -> void: shuffled.emit())
	for b: Button in [_btn_all, _btn_random]:
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		foot.add_child(b)
	visibility_changed.connect(_on_visibility)


func _button(text: String, pressed: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(0, 38)
	b.add_theme_font_size_override("font_size", 12)
	RixofUI.style_button(b, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 10, 6)
	b.pressed.connect(pressed)
	return b


func open(seat_slot: int, seat_name: String, id: String) -> void:
	slot = seat_slot
	_title.text = (Loc.t("SKIN: ", "СКИН: ") + seat_name).to_upper()
	_btn_all.text = Loc.t("SAME FOR ALL", "ВСЕМ ТАКОЙ ЖЕ")
	_btn_random.text = Loc.t("RANDOM FOR ALL", "ВСЕМ СЛУЧАЙНО")
	show()
	select(id)


## Marks the skin and shows its model.
func select(id: String) -> void:
	current = main.occupants.skin(id).id
	_name.text = main.occupants.skin_name(current)
	_fill()
	_show_model()


func _fill() -> void:
	for c in _grid.get_children():
		_grid.remove_child(c)
		c.queue_free()
	for s: Dictionary in main.occupants.skins_for("driver" if slot == 0 else "passenger"):
		var b := Button.new()
		b.name = "Skin_" + str(s.id).validate_node_name()
		b.custom_minimum_size = Vector2(96, 118)
		b.tooltip_text = main.occupants.skin_name(s.id)
		if s.id == current:
			RixofUI.style_accent_button(b, 12, 4, 4)
		else:
			RixofUI.style_button(b, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 4, 4)
		var pic := TextureRect.new()
		pic.texture = main.occupants.preview(s.id)
		pic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		pic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
		pic.mouse_filter = Control.MOUSE_FILTER_IGNORE
		pic.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT, Control.PRESET_MODE_MINSIZE, 3)
		pic.offset_bottom = -24
		b.add_child(pic)
		var l := Label.new()
		l.text = main.occupants.skin_name(s.id)
		l.clip_text = true
		l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		l.mouse_filter = Control.MOUSE_FILTER_IGNORE
		l.add_theme_font_size_override("font_size", 11)
		l.add_theme_color_override("font_color", RixofUI.COL_TEXT_DARK if s.id == current else RixofUI.COL_TEXT)
		l.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
		l.offset_top = -22
		b.add_child(l)
		b.pressed.connect(func() -> void:
			chosen.emit(slot, s.id)
			select(s.id))
		_grid.add_child(b)


func _make_viewport() -> void:
	_vp = SubViewport.new()
	_vp.own_world_3d = true
	_vp.transparent_bg = true
	_vp.msaa_3d = Viewport.MSAA_2X
	_view.add_child(_vp)
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.10, 0.11, 0.13)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.72, 0.78, 0.88)
	env.ambient_light_energy = 0.55
	var we := WorldEnvironment.new()
	we.environment = env
	_vp.add_child(we)
	for l: Array in [[Vector3(-35, 35, 0), 1.1], [Vector3(-20, -140, 0), 0.5]]:
		var d := DirectionalLight3D.new()
		d.rotation_degrees = l[0]
		d.light_energy = l[1]
		_vp.add_child(d)
	var cam := Camera3D.new()
	cam.fov = 28.0
	_vp.add_child(cam)
	cam.look_at_from_position(Vector3(0, 0.42, 2.75), Vector3(0, 0.17, 0))
	_pivot = Node3D.new()
	_vp.add_child(_pivot)


func _show_model() -> void:
	if _vp == null:
		_make_viewport()
	if is_instance_valid(_rig) and _rig.skin_id == current:
		return
	if is_instance_valid(_rig):
		_rig.queue_free()
	_rig = RIG.new()
	_rig.skin = main.occupants.skin(current)
	_rig.skin_id = current
	_pivot.add_child(_rig)


func _pose() -> void:
	if not is_instance_valid(_rig) or not _rig.has_model():
		return
	_pivot.rotation = Vector3.ZERO
	_rig.grips = {"L": OccupantRig.KNEES, "R": OccupantRig.KNEES}
	_rig.apply_state({"nodes": PackedVector3Array(POSE), "scale": POSE_SCALE, "head_up": Vector3.UP, "head_fwd": Vector3.BACK})
	_pivot.rotation.y = _yaw


func _on_visibility() -> void:
	set_process(is_visible_in_tree())
	_drag = -1000
	if not is_visible_in_tree() and is_instance_valid(_rig):      # nothing of it is kept in memory while closed
		_rig.queue_free()
		_rig = null


func _process(dt: float) -> void:
	if not is_visible_in_tree():
		return
	_idle += dt
	if _drag == -1000 and _idle > 3.0:
		_yaw += dt * 0.35
	_pose()
	if is_instance_valid(_rig) and _rig.is_human:
		_rig.blink(dt)


func _turn(e: InputEvent) -> void:
	if e is InputEventMouseButton and e.button_index == MOUSE_BUTTON_LEFT:
		_drag = -1 if e.pressed else -1000
	elif e is InputEventScreenTouch:
		_drag = e.index if e.pressed else -1000
	elif (e is InputEventMouseMotion and _drag == -1) or (e is InputEventScreenDrag and _drag == e.index):
		_yaw = wrapf(_yaw + e.relative.x * 0.012, -PI, PI)
		_idle = 0.0
	else:
		return
	_view.accept_event()
