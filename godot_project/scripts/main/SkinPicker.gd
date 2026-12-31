extends PanelContainer
## Looks of one person in the vehicle: the skin and what they wear, on two pages, beside a large seated model that turns.
## Opened from the DUMMIES panel, stands to the left of it so the car stays in sight. The player's own character for all
## vehicles is made in CharacterEditor.gd.

const PERSON_VIEW := preload("res://scripts/main/PersonView.gd")
const GEAR_PAGE := preload("res://scripts/main/GearPage.gd")
const SKIN_GRID := preload("res://scripts/main/SkinGrid.gd")

signal chosen(slot: int, id: String)
signal chosen_for_all(id: String)
signal shuffled
signal dressed(slot: int, gear: Array)
signal dressed_all(gear: Array)

var main: Node
var slot := 0
var current := ""
var gear := []
var page := "skin"                # or "gear"

var view: PERSON_VIEW
var things: GEAR_PAGE
var shield: GEAR_PAGE.Shield
var _skins: SKIN_GRID
var _grid: GridContainer
var _title: Label
var _name: Label
var _hint: Label
var _btn_all: Button
var _btn_random: Button
var _tabs := {}                   # page -> its button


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
	head.add_theme_constant_override("separation", 6)
	vb.add_child(head)
	_title = Label.new()
	_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title.clip_text = true
	_title.add_theme_font_size_override("font_size", 14)
	_title.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
	head.add_child(_title)
	for id: String in ["skin", "gear"]:
		var t := _button("", func() -> void: show_page(id))
		t.name = "Tab_" + id
		t.custom_minimum_size = Vector2(112, 36)
		head.add_child(t)
		_tabs[id] = t
	var x := _button("X", func() -> void: hide())
	x.custom_minimum_size = Vector2(40, 36)
	head.add_child(x)

	var row := HBoxContainer.new()
	row.size_flags_vertical = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override("separation", 10)
	vb.add_child(row)
	_skins = SKIN_GRID.new()
	_skins.setup(main.occupants, 3)
	_grid = _skins.grid
	_skins.chosen.connect(func(id: String) -> void:
		chosen.emit(slot, id)
		select(id))
	row.add_child(_skins)
	things = GEAR_PAGE.new()
	things.setup(3, 2)
	things.changed.connect(_dress)
	things.told.connect(func(text: String) -> void: _hint.text = text)
	row.add_child(things)

	var right := VBoxContainer.new()
	right.custom_minimum_size = Vector2(232, 0)
	row.add_child(right)
	view = PERSON_VIEW.new()
	view.occ = main.occupants
	view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right.add_child(view)
	_name = Label.new()
	_name.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_name.clip_text = true
	_name.add_theme_font_size_override("font_size", 15)
	right.add_child(_name)
	_hint = Label.new()
	_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint.custom_minimum_size = Vector2(0, 32)
	_hint.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_hint.add_theme_font_size_override("font_size", 11)
	_hint.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	right.add_child(_hint)
	shield = GEAR_PAGE.Shield.new()
	right.add_child(shield)

	var foot := HBoxContainer.new()
	foot.add_theme_constant_override("separation", 6)
	vb.add_child(foot)
	_btn_all = _button("", func() -> void:
		if page == "gear": dressed_all.emit(gear)
		else: chosen_for_all.emit(current))
	_btn_random = _button("", func() -> void:
		if page == "gear": _dress([])
		else: shuffled.emit())
	for b: Button in [_btn_all, _btn_random]:
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		foot.add_child(b)


func _button(text: String, pressed: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(0, 38)
	b.add_theme_font_size_override("font_size", 12)
	RixofUI.style_button(b, RixofUI.card(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 10, 6)
	b.pressed.connect(pressed)
	return b


func open(seat_slot: int, seat_name: String, id: String, worn: Array, on_page := "skin") -> void:
	slot = seat_slot
	gear = worn
	_title.text = seat_name.to_upper()
	show()
	select(id)
	show_page(on_page)


func show_page(id: String) -> void:
	page = id
	var dress_up := id == "gear"
	_skins.visible = not dress_up
	things.visible = dress_up
	for k: String in _tabs:
		_tabs[k].text = Loc.t("SKIN", "СКИН") if k == "skin" else Loc.t("GEAR", "СНАРЯЖЕНИЕ")
		RixofUI.style_pill_tab(_tabs[k], k == id, 12, 10, 6)
	_btn_all.text = Loc.t("SAME FOR ALL", "ВСЕМ ТАКОЕ ЖЕ" if dress_up else "ВСЕМ ТАКОЙ ЖЕ")
	_btn_random.text = Loc.t("TAKE ALL OFF", "СНЯТЬ ВСЁ") if dress_up else Loc.t("RANDOM FOR ALL", "ВСЕМ СЛУЧАЙНО")
	_name.visible = not dress_up
	_hint.visible = dress_up
	shield.visible = dress_up
	_show_gear()


## Marks the skin and shows its model.
func select(id: String) -> void:
	current = main.occupants.skin(id).id
	_name.text = main.occupants.skin_name(current)
	_skins.fill("driver" if slot == 0 else "passenger", current)
	view.show_person(current, gear)


func _dress(worn: Array) -> void:
	gear = worn
	dressed.emit(slot, gear)
	_show_gear()


func _show_gear() -> void:
	things.show_gear(gear)
	shield.show_gear(gear)
	_hint.text = Loc.t("Nothing on: every blow counts in full", "Ничего не надето: каждый удар в полную силу") if gear.is_empty() else Loc.t("How much of a blow the gear takes", "Сколько удара берёт на себя снаряжение")
	view.show_person(current, gear)
