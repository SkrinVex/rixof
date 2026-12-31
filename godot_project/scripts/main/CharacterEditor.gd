extends RefCounted
## The player's own character, from the main menu and the settings: who is at the wheel of every vehicle and on foot, and what
## they wear. Everything applies at once. Another driver for one vehicle only: SkinPicker.gd, from the DUMMIES panel.

const PERSON_VIEW := preload("res://scripts/main/PersonView.gd")
const GEAR_PAGE := preload("res://scripts/main/GearPage.gd")
const SKIN_GRID := preload("res://scripts/main/SkinGrid.gd")
const GEAR := preload("res://scripts/main/PeopleGear.gd")
const POSES := [["stand", "STANDS", "СТОИТ"], ["walk", "WALKS", "ИДЁТ"], ["sit", "SITS", "СИДИТ"]]
const NEAR := [[0.0, "WHOLE", "В РОСТ"], [0.55, "WAIST UP", "ПО ПОЯС"], [1.0, "FACE", "ЛИЦО"]]

var main: Main
var menu_button: Button
var dialog: Control                # RixofModal while open
var skin := ""
var gear := []
var page := "skin"

var view: PERSON_VIEW
var skins: SKIN_GRID
var things: GEAR_PAGE
var shield: GEAR_PAGE.Shield
var _name: Label
var _hint: Label
var _tabs := {}
var _poses := {}
var _near: Array[Button] = []
var _off: Button


func setup(m: Main) -> void:
	main = m
	var menu := main.main_menu_panel.get_node("VBox") as VBoxContainer
	menu_button = Button.new()
	menu_button.name = "BtnCharacter"
	menu_button.text = "CHARACTER"
	menu_button.add_theme_font_size_override("font_size", 18)
	RixofUI.style_sidebar_item(menu_button, false)
	menu_button.pressed.connect(open)
	menu.add_child(menu_button)
	menu.move_child(menu_button, main.btn_menu_garage.get_index() + 1)
	for b in menu.get_children():      # one more has to fit in
		if b is Button and b.name != "BtnPlay":
			b.custom_minimum_size.y = 46


func is_open() -> bool:
	return is_instance_valid(dialog) and dialog.visible


func open() -> void:
	if is_open():
		return
	var room := main.ui_layer.get_viewport().get_visible_rect().size
	dialog = main.show_modal(Loc.t("My character", "Мой персонаж"), Vector2(minf(room.x - 40.0, 1240.0), minf(room.y - 32.0, 700.0)), "helmet")
	dialog.body.add_theme_constant_override("separation", 10)
	var me: Array = main.occupants.my_looks()
	skin = me[0]
	gear = me[1]
	var row := HBoxContainer.new()
	row.size_flags_vertical = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override("separation", 16)
	dialog.body.add_child(row)
	_make_stage(row)
	_make_pages(row)
	show_page(page)
	_set_pose("stand")
	_set_near(0)
	_refresh()


## The person, how they stand and how close they are seen.
func _make_stage(row: Control) -> void:
	var left := VBoxContainer.new()
	left.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left.add_theme_constant_override("separation", 8)
	row.add_child(left)
	var card := PanelContainer.new()
	card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.85), 16, 4, 4, 4, 4))
	left.add_child(card)
	view = PERSON_VIEW.new()
	view.name = "Person"
	view.occ = main.occupants
	view.pose = "stand"
	view.idle_turn = 0.0
	view.pad = true
	view.gui_input.connect(func(e: InputEvent) -> void:      # it turns by itself only until it is touched
		if e is InputEventMouseButton or e is InputEventScreenTouch:
			view.idle_turn = INF
			_mark_near())
	card.add_child(view)
	_name = Label.new()
	_name.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_name.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_name.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	_name.add_theme_font_override("font", RixofUI.ui_bold_font())
	_name.add_theme_font_size_override("font_size", 20)
	card.add_child(_name)
	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 6)
	left.add_child(bar)
	_poses.clear()
	for p: Array in POSES:
		_poses[p[0]] = _button(bar, Loc.t(p[1], p[2]), _set_pose.bind(p[0]))
	bar.add_child(VSeparator.new())
	_near.clear()
	for i in NEAR.size():
		_near.append(_button(bar, Loc.t(NEAR[i][1], NEAR[i][2]), _set_near.bind(i)))


func _make_pages(row: Control) -> void:
	var right := VBoxContainer.new()
	right.custom_minimum_size = Vector2(560, 0)
	right.add_theme_constant_override("separation", 10)
	row.add_child(right)
	var tabs := HBoxContainer.new()
	tabs.add_theme_constant_override("separation", 6)
	right.add_child(tabs)
	_tabs.clear()
	for t: Array in [["skin", "WHO", "СКИН"], ["gear", "GEAR", "СНАРЯЖЕНИЕ"]]:
		_tabs[t[0]] = _button(tabs, Loc.t(t[1], t[2]), show_page.bind(t[0]))
		_tabs[t[0]].name = "Tab_" + t[0]
	skins = SKIN_GRID.new()
	skins.setup(main.occupants, 5)
	skins.chosen.connect(func(id: String) -> void:
		skin = id
		main.occupants.set_my_skin(id)
		_refresh())
	right.add_child(skins)
	things = GEAR_PAGE.new()
	things.setup(5, 4)
	things.changed.connect(_dress)
	things.told.connect(func(text: String) -> void: _hint.text = text)
	right.add_child(things)
	_hint = Label.new()
	_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint.custom_minimum_size = Vector2(0, 34)
	_hint.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_hint.add_theme_font_size_override("font_size", 12)
	_hint.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	right.add_child(_hint)
	shield = GEAR_PAGE.Shield.new(13)
	shield.add_theme_constant_override("h_separation", 16)
	right.add_child(shield)
	var foot := HBoxContainer.new()
	foot.add_theme_constant_override("separation", 6)
	right.add_child(foot)
	_button(foot, Loc.t("RANDOM", "СЛУЧАЙНО"), _surprise).name = "BtnRandom"
	_off = _button(foot, Loc.t("TAKE ALL OFF", "СНЯТЬ ВСЁ"), _dress.bind([]))
	_off.name = "BtnOff"
	var done := _button(foot, Loc.t("DONE", "ГОТОВО"), dialog.dismiss)
	done.name = "BtnDone"
	RixofUI.style_accent_button(done, 12, 10, 6)


func _button(parent: Control, text: String, pressed: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(0, 44)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.clip_text = true
	b.add_theme_font_size_override("font_size", 13)
	RixofUI.style_button(b, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 8, 6)
	b.pressed.connect(pressed)
	parent.add_child(b)
	return b


func show_page(id: String) -> void:
	page = id
	skins.visible = id == "skin"
	things.visible = id == "gear"
	shield.visible = id == "gear"
	for k: String in _tabs:
		RixofUI.style_pill_tab(_tabs[k], k == id, 12, 8, 6)
	_say()


func _say() -> void:
	if page == "skin":
		_hint.text = Loc.t("This is you, at the wheel of every vehicle and on foot. Another driver for one vehicle only: DUMMIES in the round menu.",
			"Это вы: за рулём любой машины и пешком. Другой водитель только для одной машины: «Манекены» в круговом меню.")
	else:
		_hint.text = Loc.t("Nothing on: every blow counts in full", "Ничего не надето: каждый удар в полную силу") if gear.is_empty() else Loc.t("How much of a blow the gear takes", "Сколько удара берёт на себя снаряжение")


func _set_pose(id: String) -> void:
	view.set_pose(id)
	for k: String in _poses:
		RixofUI.style_pill_tab(_poses[k], k == id, 12, 6, 6)


func _set_near(i: int) -> void:
	view.zoom(NEAR[i][0])
	_mark_near()


func _mark_near() -> void:
	for i in _near.size():
		RixofUI.style_pill_tab(_near[i], is_equal_approx(view.closer, NEAR[i][0]), 12, 6, 6)


func _dress(worn: Array) -> void:
	gear = worn
	main.occupants.set_my_gear(gear)
	_refresh()


func _surprise() -> void:
	var all: Array = main.occupants.skins_for("driver").filter(func(s: Dictionary) -> bool: return s.id != skin)
	if not all.is_empty():
		skin = all.pick_random().id
		main.occupants.set_my_skin(skin)
	var some := GEAR.ITEMS.keys().filter(func(_i: String) -> bool: return randf() < 0.4)
	some.shuffle()
	_dress(GEAR.painted(GEAR.clean(some), GEAR.COLORS.keys().pick_random()))


func _refresh() -> void:
	_name.text = main.occupants.skin_name(skin)
	skins.fill("driver", skin)
	things.show_gear(gear)
	shield.show_gear(gear)
	_off.disabled = gear.is_empty()
	view.show_person(skin, gear)
	_say()
