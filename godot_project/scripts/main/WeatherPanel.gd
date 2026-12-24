extends PanelContainer
## The weather beside the game (radial menu: WORLD - WEATHER): what is chosen shows at once in the open part of the screen.

const Board := preload("res://scripts/main/WeatherBoard.gd")
const Glyph := preload("res://scripts/RixofGlyph.gd")
const WIDTH := 412.0

var main: Main
var board: Board
var _scroll: ScrollContainer


func setup(game: Main) -> void:
	main = game
	name = "WeatherPanel"
	visible = false
	anchor_left = 1.0
	anchor_right = 1.0
	offset_top = 66.0
	offset_bottom = 66.0
	custom_minimum_size.x = WIDTH
	RixofUI.style_panel(self, RixofUI.graphite(0.95), 3, 14, 12)
	RixofUI.add_edge_accent(self, "top", RixofUI.COL_ACCENT, 3)


func open() -> void:
	for ch in get_children():
		if ch is Container:
			ch.queue_free()
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	add_child(box)
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 8)
	box.add_child(head)
	var icon := Control.new()
	icon.custom_minimum_size.x = 26
	head.add_child(icon)
	Glyph.attach(icon, "weather", RixofUI.COL_ACCENT, 0)
	var title := Label.new()
	title.text = Loc.t("WEATHER", "ПОГОДА")
	title.add_theme_font_size_override("font_size", 17)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(title)
	var close := Button.new()
	close.name = "WeatherClose"
	close.custom_minimum_size = Vector2(40, 36)
	close.focus_mode = Control.FOCUS_NONE
	close.tooltip_text = Loc.t("Close", "Закрыть")
	RixofUI.style_button(close)
	Glyph.attach(close, "close", RixofUI.COL_TEXT, 8)
	close.pressed.connect(hide)
	head.add_child(close)
	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	box.add_child(_scroll)
	board = Board.new()
	board.setup(main, false)
	_scroll.add_child(board)
	visible = true
	_fit.call_deferred()


func _fit() -> void:
	if not is_instance_valid(board):
		return
	var tall := board.get_combined_minimum_size().y
	_scroll.custom_minimum_size = Vector2(WIDTH - 28.0, minf(tall, maxf(200.0, get_viewport_rect().size.y - 162.0)))
	reset_size()
	offset_right = main.vehicle_panel.offset_right
	offset_left = offset_right - WIDTH


## The same as a window over a menu.
static func window(game: Main) -> void:
	var modal = game.show_modal(Loc.t("Weather", "Погода"), Vector2(940, 480), "weather")
	var board_now := Board.new()
	board_now.setup(game, true)
	modal.body.add_child(board_now)
