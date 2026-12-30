extends PanelContainer
class_name ModHubUI

# Flagship native Godot Mod Hub store matching Rixof's matte rounded-pill design system.
# 4 sections: Catalog | Installed | Updates | Import ZIP (no Dev Mode required!).
# Adaptive for landscape mobile (Android) & desktop monitors; supports touch drag scroll,
# mouse, keyboard, gamepad navigation, live runtime themes, and full offline capability.

signal back_requested
signal manual_import_requested(zip_path: String)
signal delete_mod_requested(local_mod_id: String)
signal open_downloads_requested
signal developer_mode_toggled(enabled: bool)

const MOD_IMPORTER_SCRIPT := preload("res://scripts/ModImporter.gd")
const COL_OK := Color(0.16, 0.72, 0.45, 1.0)
const COL_OK_BG := Color(0.12, 0.44, 0.28, 0.92)
const COL_OK_HOV := Color(0.16, 0.54, 0.34, 0.98)

var client: ModHubClient = null
var dl_mgr: ModDownloadManager = null
var scroll_accum_fn: Callable = Callable() # returns float drag delta to ignore accidental tap-on-drag

# Navigation state
var current_tab: String = "catalog" # catalog, installed, updates, import
var current_category: String = "all"
var official_only: bool = false
var official_count: int = 0
var current_sort: String = "popular"
var current_search: String = ""
var current_page: int = 1
var has_more_pages: bool = false
var is_loading_catalog: bool = false
var categories_data: Array = []
var catalog_items: Array = []
var available_updates: Dictionary = {} # hub_id -> update dict
var active_detail_mod: Dictionary = {}

# Widgets exposed for Main.gd / GarageUI.gd scrolling & testing
var main_scroll: ScrollContainer = null
var detail_scroll: ScrollContainer = null
var tab_buttons: Dictionary = {}
var status_banner: PanelContainer = null
var status_banner_lbl: Label = null
var status_retry_btn: Button = null

var catalog_controls_box: VBoxContainer = null
var search_input: LineEdit = null
var sort_option: OptionButton = null
var cat_pills_hbox: HBoxContainer = null
var grid_container: GridContainer = null
var load_more_btn: Button = null
var empty_state_lbl: Label = null

var import_view_box: VBoxContainer = null
var import_progress_box: PanelContainer = null
var import_status_lbl: Label = null
var import_progress_bar: ProgressBar = null
var btn_import_zip: Button = null

var list_view_root: VBoxContainer = null
var detail_view_root: VBoxContainer = null
var detail_content_vbox: VBoxContainer = null
var btn_downloads_hdr: Button = null
var btn_more_menu: Button = null
var dev_popup: PanelContainer = null
var btn_dev_toggle: Button = null
var btn_mirror_mode: Button = null
var mirror_hint_lbl: Label = null
var dev_mode_enabled: bool = false

# Internal UI refs for clean live theming & context bars
var _tabs_capsule: PanelContainer = null
var _title_lbl: Label = null
var _eyebrow_lbl: Label = null
var _btn_back: Button = null
var _btn_search: Button = null
var _cat_scroll: ScrollContainer = null
var _cat_prev_btn: Button = null
var _cat_next_btn: Button = null
var _dev_backdrop: Control = null
var _sub_bar: PanelContainer = null
var _sub_bar_lbl: Label = null
var _sub_bar_actions: HBoxContainer = null
var _imp_card: PanelContainer = null
var _imp_chips: Array[PanelContainer] = []
var _imp_icon_ctrl: Control = null

# Delete confirmation modal
var _confirm_backdrop: ColorRect = null
var _confirm_card: PanelContainer = null
var _confirm_msg_lbl: Label = null
var _confirm_mod_id: String = ""
var _confirm_close_detail: bool = false

# Card state widgets indexed by hub_id for real-time updates without rebuilding entire grid
var _card_action_btns: Dictionary = {} # hub_id -> Button
var _card_status_lbls: Dictionary = {} # hub_id -> Label
var _card_prog_bars: Dictionary = {}   # hub_id -> ProgressBar
var _card_state_badges: Dictionary = {} # hub_id -> PanelContainer
var _detail_action_btn: Button = null
var _detail_status_lbl: Label = null
var _detail_progress_bar: ProgressBar = null

func setup(p_client: ModHubClient, p_dl_mgr: ModDownloadManager, p_scroll_accum_fn: Callable = Callable()) -> void:
	client = p_client
	dl_mgr = p_dl_mgr
	scroll_accum_fn = p_scroll_accum_fn
	_build_ui()
	if dl_mgr != null:
		dl_mgr.task_updated.connect(_on_download_task_updated)
		dl_mgr.mod_installed.connect(_on_download_mod_installed)
	if client != null:
		client.connectivity_changed.connect(_on_connectivity_changed)
		client.mirrors_updated.connect(func(_m: Array): _refresh_mirror_selector_ui())
		client.mirror_mode_changed.connect(func(_mode: String): _refresh_mirror_selector_ui())
	_refresh_mirror_selector_ui()

func on_opened() -> void:
	_close_dev_popup()
	_show_list_view()
	_refresh_downloads_badge()
	_refresh_mirror_selector_ui()
	if client != null:
		client.fetch_mirrors()
	if current_tab == "catalog":
		load_catalog(true)
	elif current_tab == "installed":
		_render_installed_tab()
	elif current_tab == "updates":
		check_updates_now()
	else:
		_render_import_tab()
	_check_updates_silent()

func get_active_scroll() -> ScrollContainer:
	if detail_view_root != null and detail_view_root.visible:
		return detail_scroll
	return main_scroll

func set_import_progress(pct: float, msg: String, is_error: bool = false) -> void:
	if import_progress_box != null:
		import_progress_box.visible = true
	if import_progress_bar != null:
		import_progress_bar.value = clampf(pct, 0.0, 100.0)
	if import_status_lbl != null:
		import_status_lbl.text = msg
		import_status_lbl.add_theme_color_override("font_color", RixofUI.COL_RED_HOVER if is_error else RixofUI.COL_ACCENT)

func refresh_installed_view() -> void:
	_update_all_card_states()
	if current_tab == "installed":
		_render_installed_tab()
	elif current_tab == "updates":
		_render_updates_tab()
	if detail_view_root != null and detail_view_root.visible and not active_detail_mod.is_empty():
		_refresh_detail_action_state()

func is_dev_popup_open() -> bool:
	return dev_popup != null and dev_popup.visible

func _close_dev_popup() -> void:
	if dev_popup != null:
		dev_popup.visible = false
	if _dev_backdrop != null:
		_dev_backdrop.visible = false

func _layout_dev_popup() -> void:
	if dev_popup == null:
		return
	var vp_w := size.x if size.x > 100.0 else float(DisplayServer.window_get_size().x)
	var pw := minf(520.0, maxf(280.0, vp_w - 32.0))
	dev_popup.offset_left = -pw - 16.0
	dev_popup.offset_right = -16.0
	dev_popup.offset_top = 66.0
	dev_popup.offset_bottom = 0.0

func _toggle_dev_popup() -> void:
	if dev_popup == null:
		return
	var show_it := not dev_popup.visible
	if show_it:
		_layout_dev_popup()
	dev_popup.visible = show_it
	if _dev_backdrop != null:
		_dev_backdrop.visible = show_it
		if show_it:
			_dev_backdrop.move_to_front()
	if show_it:
		dev_popup.move_to_front()
		_refresh_mirror_selector_ui()

func switch_tab(tab_key: String) -> void:
	_close_dev_popup()
	current_tab = tab_key
	_show_list_view()
	_style_tab_buttons()

	catalog_controls_box.visible = (tab_key == "catalog")
	import_view_box.visible = (tab_key == "import")
	main_scroll.visible = (tab_key != "import")
	if _sub_bar != null:
		_sub_bar.visible = (tab_key == "installed" or tab_key == "updates")
	status_banner.visible = false
	load_more_btn.visible = false

	if tab_key == "catalog":
		load_catalog(catalog_items.is_empty())
	elif tab_key == "installed":
		_render_installed_tab()
	elif tab_key == "updates":
		check_updates_now()
	elif tab_key == "import":
		_render_import_tab()

func _style_tab_buttons() -> void:
	for k in tab_buttons.keys():
		var b: Button = tab_buttons[k]
		var active: bool = (k == current_tab)
		if active:
			RixofUI.style_button(b, RixofUI.COL_ACCENT, RixofUI.COL_ACCENT_HOVER, 10, 14, 7, true)
			b.add_theme_font_override("font", RixofUI.ui_bold_font())
		else:
			RixofUI.style_button(b, Color(0, 0, 0, 0), RixofUI.card(0.96), 10, 14, 7, false)
			b.add_theme_font_override("font", RixofUI.ui_font())

func set_developer_mode(enabled: bool) -> void:
	dev_mode_enabled = enabled
	if btn_dev_toggle != null:
		btn_dev_toggle.text = Loc.rf("РЕЖИМ РАЗРАБОТЧИКА: ВКЛ") if enabled else Loc.rf("РЕЖИМ РАЗРАБОТЧИКА: ВЫКЛ")
		if enabled:
			RixofUI.style_button(btn_dev_toggle, COL_OK_BG, COL_OK_HOV, 10, 14, 8, false)
		else:
			RixofUI.style_button(btn_dev_toggle, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 14, 8, false)

func _refresh_mirror_selector_ui() -> void:
	if btn_mirror_mode != null and client != null:
		btn_mirror_mode.text = client.get_mirror_mode_label()
		var is_auto := (client.mirror_mode == "auto")
		if is_auto:
			RixofUI.style_accent_button(btn_mirror_mode, 10, 14, 8)
		else:
			RixofUI.style_button(btn_mirror_mode, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 14, 8, false)
	if mirror_hint_lbl != null and client != null:
		var has_kz := client.has_active_secondary_mirror()
		if has_kz:
			mirror_hint_lbl.text = Loc.rf("Доступно зеркало Yandex Cloud KZ. При обрыве связи скачивание автоматически продолжится с резервного сервера.")
		else:
			mirror_hint_lbl.text = Loc.rf("При обрыве связи клиент автоматически докачивает файл и переключается на резервное зеркало, как только оно активно на сервере.")

func _apply_safe_area_margins() -> void:
	var left := 26.0
	var right := 26.0
	var top := 21.0
	var bottom := 21.0
	var vp := get_viewport()
	if vp != null:
		var win_sz := DisplayServer.window_get_size()
		var safe := DisplayServer.get_display_safe_area()
		var vp_sz := vp.get_visible_rect().size
		if OS.get_name() in ["Android", "iOS"] and win_sz.x > 0 and win_sz.y > 0 and safe.size.x > 0 and safe.size.y > 0:
			var sx := vp_sz.x / float(win_sz.x)
			var sy := vp_sz.y / float(win_sz.y)
			left = maxf(left, float(safe.position.x) * sx + 12.0)
			top = maxf(top, float(safe.position.y) * sy + 12.0)
			right = maxf(right, float(maxi(0, win_sz.x - (safe.position.x + safe.size.x))) * sx + 12.0)
			bottom = maxf(bottom, float(maxi(0, win_sz.y - (safe.position.y + safe.size.y))) * sy + 12.0)
	offset_left = left
	offset_right = -right
	offset_top = top
	offset_bottom = -bottom

func _build_ui() -> void:
	name = "ModsPanel"
	visible = false
	set_anchors_preset(Control.PRESET_FULL_RECT)
	_apply_safe_area_margins()
	if get_viewport() != null and not get_viewport().size_changed.is_connected(_apply_safe_area_margins):
		get_viewport().size_changed.connect(_apply_safe_area_margins)
	add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.96), 20, 22, 22, 18, 16))

	var root_vb := VBoxContainer.new()
	root_vb.add_theme_constant_override("separation", 12)
	add_child(root_vb)

	# --- Flagship Header Row ---
	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 12)
	root_vb.add_child(hdr)

	var brand_vb := VBoxContainer.new()
	brand_vb.add_theme_constant_override("separation", 0)
	brand_vb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hdr.add_child(brand_vb)

	_eyebrow_lbl = Label.new()
	_eyebrow_lbl.text = "RIXOF STORE"
	_eyebrow_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	_eyebrow_lbl.add_theme_font_size_override("font_size", 9)
	_eyebrow_lbl.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
	brand_vb.add_child(_eyebrow_lbl)

	_title_lbl = Label.new()
	_title_lbl.text = "MOD HUB"
	_title_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	_title_lbl.add_theme_font_size_override("font_size", 21)
	_title_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	brand_vb.add_child(_title_lbl)

	# Segmented Matte Tab Capsule
	_tabs_capsule = PanelContainer.new()
	_tabs_capsule.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_tabs_capsule.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.98), 13, 4, 4, 4, 4))
	hdr.add_child(_tabs_capsule)

	var tabs_hb := HBoxContainer.new()
	tabs_hb.add_theme_constant_override("separation", 4)
	_tabs_capsule.add_child(tabs_hb)

	for spec in [
		["catalog", Loc.rf("КАТАЛОГ")],
		["installed", Loc.rf("УСТАНОВЛЕННЫЕ")],
		["updates", Loc.rf("ОБНОВЛЕНИЯ")],
		["import", Loc.rf("ИМПОРТ ZIP")],
	]:
		var tb := Button.new()
		tb.name = "BtnModHubTab_" + str(spec[0])
		tb.text = str(spec[1])
		tb.custom_minimum_size = Vector2(0, 36)
		tb.add_theme_font_size_override("font_size", 13)
		tb.pressed.connect(switch_tab.bind(str(spec[0])))
		tabs_hb.add_child(tb)
		tab_buttons[str(spec[0])] = tb
	_style_tab_buttons()

	var hdr_spacer := Control.new()
	hdr_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hdr.add_child(hdr_spacer)

	btn_downloads_hdr = Button.new()
	btn_downloads_hdr.name = "BtnModHubDownloads"
	btn_downloads_hdr.text = Loc.rf("ЗАГРУЗКИ")
	btn_downloads_hdr.custom_minimum_size = Vector2(104, 40)
	btn_downloads_hdr.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	btn_downloads_hdr.add_theme_font_size_override("font_size", 13)
	RixofUI.style_button(btn_downloads_hdr, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 12, 14, 8, false)
	btn_downloads_hdr.pressed.connect(func(): open_downloads_requested.emit())
	hdr.add_child(btn_downloads_hdr)

	btn_more_menu = Button.new()
	btn_more_menu.name = "BtnModsMore"
	btn_more_menu.text = "⋮"
	btn_more_menu.tooltip_text = Loc.rf("Настройки Mod Hub")
	btn_more_menu.custom_minimum_size = Vector2(40, 40)
	btn_more_menu.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	btn_more_menu.add_theme_font_size_override("font_size", 19)
	RixofUI.style_button(btn_more_menu, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 12, 8, 6, false)
	btn_more_menu.pressed.connect(_toggle_dev_popup)
	hdr.add_child(btn_more_menu)

	_btn_back = Button.new()
	_btn_back.name = "BtnModsBack"
	_btn_back.text = Loc.rf("НАЗАД")
	_btn_back.custom_minimum_size = Vector2(92, 40)
	_btn_back.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_btn_back.add_theme_font_override("font", RixofUI.ui_bold_font())
	_btn_back.add_theme_font_size_override("font_size", 13)
	RixofUI.style_button(_btn_back, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 12, 14, 8, false)
	_btn_back.pressed.connect(func():
		_close_dev_popup()
		if detail_view_root.visible:
			_show_list_view()
		else:
			back_requested.emit()
	)
	hdr.add_child(_btn_back)

	# --- List View Root ---
	list_view_root = VBoxContainer.new()
	list_view_root.size_flags_vertical = Control.SIZE_EXPAND_FILL
	list_view_root.add_theme_constant_override("separation", 10)
	root_vb.add_child(list_view_root)

	# Offline / Status notification banner
	status_banner = PanelContainer.new()
	status_banner.visible = false
	status_banner.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.96), 12, 16, 16, 10, 10))
	list_view_root.add_child(status_banner)

	var b_hb := HBoxContainer.new()
	b_hb.add_theme_constant_override("separation", 12)
	status_banner.add_child(b_hb)

	status_banner_lbl = Label.new()
	status_banner_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	status_banner_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status_banner_lbl.add_theme_font_size_override("font_size", 13)
	status_banner_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	b_hb.add_child(status_banner_lbl)

	status_retry_btn = Button.new()
	status_retry_btn.text = Loc.rf("ПРОВЕРИТЬ СОЕДИНЕНИЕ")
	status_retry_btn.custom_minimum_size = Vector2(180, 36)
	status_retry_btn.add_theme_font_size_override("font_size", 12)
	RixofUI.style_accent_button(status_retry_btn, 10, 14, 6)
	status_retry_btn.pressed.connect(func():
		if current_tab == "updates":
			check_updates_now()
		else:
			load_catalog(true)
	)
	b_hb.add_child(status_retry_btn)

	# --- Sub-tab Context Bar (Installed / Updates) ---
	_sub_bar = PanelContainer.new()
	_sub_bar.visible = false
	_sub_bar.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.94), 12, 16, 14, 10, 10))
	list_view_root.add_child(_sub_bar)

	var sub_hb := HBoxContainer.new()
	sub_hb.add_theme_constant_override("separation", 10)
	_sub_bar.add_child(sub_hb)

	_sub_bar_lbl = Label.new()
	_sub_bar_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_sub_bar_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_sub_bar_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	_sub_bar_lbl.add_theme_font_size_override("font_size", 13)
	_sub_bar_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	sub_hb.add_child(_sub_bar_lbl)

	_sub_bar_actions = HBoxContainer.new()
	_sub_bar_actions.add_theme_constant_override("separation", 8)
	sub_hb.add_child(_sub_bar_actions)

	# --- Catalog Filter Bar (Search + Sort + Scrollable Category Pills) ---
	catalog_controls_box = VBoxContainer.new()
	catalog_controls_box.add_theme_constant_override("separation", 8)
	list_view_root.add_child(catalog_controls_box)

	var filter_row := HBoxContainer.new()
	filter_row.add_theme_constant_override("separation", 8)
	catalog_controls_box.add_child(filter_row)

	search_input = LineEdit.new()
	search_input.name = "ModHubSearchInput"
	search_input.placeholder_text = Loc.rf("Поиск модификаций по названию и описанию...")
	search_input.clear_button_enabled = true
	search_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	search_input.custom_minimum_size = Vector2(200, 42)
	search_input.add_theme_font_size_override("font_size", 14)
	RixofUI.style_input(search_input)
	search_input.text_submitted.connect(func(txt: String):
		current_search = txt.strip_edges()
		load_catalog(true)
	)
	filter_row.add_child(search_input)

	_btn_search = Button.new()
	_btn_search.text = Loc.rf("НАЙТИ")
	_btn_search.custom_minimum_size = Vector2(96, 42)
	_btn_search.add_theme_font_override("font", RixofUI.ui_bold_font())
	_btn_search.add_theme_font_size_override("font_size", 13)
	RixofUI.style_button(_btn_search, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 12, 14, 8, false)
	_btn_search.pressed.connect(func():
		current_search = search_input.text.strip_edges()
		load_catalog(true)
	)
	filter_row.add_child(_btn_search)

	sort_option = OptionButton.new()
	sort_option.name = "ModHubSortOption"
	sort_option.custom_minimum_size = Vector2(188, 42)
	sort_option.add_theme_font_size_override("font_size", 13)
	RixofUI.style_option_button(sort_option, 12)
	sort_option.add_item(Loc.rf("По популярности"), 0)
	sort_option.add_item(Loc.rf("Сначала новые"), 1)
	sort_option.add_item(Loc.rf("По названию"), 2)
	sort_option.add_item(Loc.rf("По размеру (меньше)"), 3)
	sort_option.add_item(Loc.rf("По размеру (больше)"), 4)
	sort_option.item_selected.connect(func(idx: int):
		var keys := ["popular", "newest", "name", "size_asc", "size_desc"]
		current_sort = keys[clampi(idx, 0, keys.size() - 1)]
		load_catalog(true)
	)
	filter_row.add_child(sort_option)

	# Category strip with crisp left/right quick-scroll chevrons
	var cat_bar := HBoxContainer.new()
	cat_bar.add_theme_constant_override("separation", 6)
	catalog_controls_box.add_child(cat_bar)

	_cat_prev_btn = Button.new()
	_cat_prev_btn.text = "‹"
	_cat_prev_btn.visible = false
	_cat_prev_btn.custom_minimum_size = Vector2(30, 34)
	_cat_prev_btn.add_theme_font_size_override("font_size", 16)
	RixofUI.style_button(_cat_prev_btn, RixofUI.asphalt(0.96), RixofUI.COL_ASPHALT_HOVER, 10, 4, 2, false)
	_cat_prev_btn.pressed.connect(func():
		if _cat_scroll != null:
			_cat_scroll.scroll_horizontal = maxi(0, _cat_scroll.scroll_horizontal - 220)
			_update_cat_scroll_buttons.call_deferred()
	)
	cat_bar.add_child(_cat_prev_btn)

	_cat_scroll = ScrollContainer.new()
	_cat_scroll.custom_minimum_size = Vector2(0, 36)
	_cat_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_cat_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_cat_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_SHOW_NEVER
	cat_bar.add_child(_cat_scroll)

	cat_pills_hbox = HBoxContainer.new()
	cat_pills_hbox.add_theme_constant_override("separation", 6)
	_cat_scroll.add_child(cat_pills_hbox)

	_cat_next_btn = Button.new()
	_cat_next_btn.text = "›"
	_cat_next_btn.visible = false
	_cat_next_btn.custom_minimum_size = Vector2(30, 34)
	_cat_next_btn.add_theme_font_size_override("font_size", 16)
	RixofUI.style_button(_cat_next_btn, RixofUI.asphalt(0.96), RixofUI.COL_ASPHALT_HOVER, 10, 4, 2, false)
	_cat_next_btn.pressed.connect(func():
		if _cat_scroll != null:
			_cat_scroll.scroll_horizontal = _cat_scroll.scroll_horizontal + 220
			_update_cat_scroll_buttons.call_deferred()
	)
	cat_bar.add_child(_cat_next_btn)
	_rebuild_category_pills()

	# --- Main Scrollable Grid (Catalog / Installed / Updates) ---
	main_scroll = ScrollContainer.new()
	main_scroll.name = "ModHubMainScroll"
	main_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	main_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	list_view_root.add_child(main_scroll)

	var scroll_pad := MarginContainer.new()
	scroll_pad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll_pad.add_theme_constant_override("margin_right", 8)
	scroll_pad.add_theme_constant_override("margin_bottom", 10)
	main_scroll.add_child(scroll_pad)

	var scroll_inner := VBoxContainer.new()
	scroll_inner.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll_inner.add_theme_constant_override("separation", 14)
	scroll_pad.add_child(scroll_inner)

	empty_state_lbl = Label.new()
	empty_state_lbl.visible = false
	empty_state_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	empty_state_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	empty_state_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	empty_state_lbl.custom_minimum_size = Vector2(0, 120)
	empty_state_lbl.add_theme_font_size_override("font_size", 15)
	empty_state_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	scroll_inner.add_child(empty_state_lbl)

	grid_container = GridContainer.new()
	grid_container.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid_container.columns = _compute_columns()
	grid_container.add_theme_constant_override("h_separation", 14)
	grid_container.add_theme_constant_override("v_separation", 14)
	scroll_inner.add_child(grid_container)

	load_more_btn = Button.new()
	load_more_btn.visible = false
	load_more_btn.text = Loc.rf("ЗАГРУЗИТЬ ЕЩЁ")
	load_more_btn.custom_minimum_size = Vector2(220, 44)
	load_more_btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	load_more_btn.add_theme_font_override("font", RixofUI.ui_bold_font())
	load_more_btn.add_theme_font_size_override("font_size", 13)
	RixofUI.style_button(load_more_btn, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 12, 18, 10, false)
	load_more_btn.pressed.connect(func():
		if not is_loading_catalog and has_more_pages:
			current_page += 1
			load_catalog(false)
	)
	scroll_inner.add_child(load_more_btn)

	# --- Flagship Manual ZIP Import Section ---
	import_view_box = VBoxContainer.new()
	import_view_box.visible = false
	import_view_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	import_view_box.alignment = BoxContainer.ALIGNMENT_CENTER
	import_view_box.add_theme_constant_override("separation", 14)
	list_view_root.add_child(import_view_box)

	var imp_center := CenterContainer.new()
	imp_center.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	import_view_box.add_child(imp_center)

	_imp_card = PanelContainer.new()
	_imp_card.custom_minimum_size = Vector2(620, 0)
	_imp_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.98), 18, 32, 32, 28, 28))
	imp_center.add_child(_imp_card)

	var ivb := VBoxContainer.new()
	ivb.add_theme_constant_override("separation", 14)
	_imp_card.add_child(ivb)

	_imp_icon_ctrl = Control.new()
	_imp_icon_ctrl.custom_minimum_size = Vector2(56, 56)
	_imp_icon_ctrl.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_imp_icon_ctrl.draw.connect(func():
		var c := _imp_icon_ctrl.size * 0.5
		_imp_icon_ctrl.draw_style_box(RixofUI.box(Color(RixofUI.COL_ACCENT.r, RixofUI.COL_ACCENT.g, RixofUI.COL_ACCENT.b, 0.16), 16, 0, 0, 0, 0), Rect2(Vector2.ZERO, _imp_icon_ctrl.size))
		var col := RixofUI.COL_ACCENT
		_imp_icon_ctrl.draw_rect(Rect2(c + Vector2(-13, -11), Vector2(26, 22)), col, false, 2.2)
		_imp_icon_ctrl.draw_line(c + Vector2(-13, -4), c + Vector2(13, -4), col, 2.0, true)
		_imp_icon_ctrl.draw_line(c + Vector2(0, 1), c + Vector2(0, 8), col, 2.2, true)
		_imp_icon_ctrl.draw_polyline(PackedVector2Array([c + Vector2(-4, 4), c + Vector2(0, 0), c + Vector2(4, 4)]), col, 2.2, true)
	)
	ivb.add_child(_imp_icon_ctrl)

	var imp_t := Label.new()
	imp_t.text = Loc.rf("ИМПОРТ ИЗ .ZIP АРХИВА")
	imp_t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	imp_t.add_theme_font_override("font", RixofUI.ui_bold_font())
	imp_t.add_theme_font_size_override("font_size", 20)
	imp_t.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	ivb.add_child(imp_t)

	var imp_d := Label.new()
	imp_d.text = Loc.rf("Выберите .zip архив с транспортом или картой Rigs of Rods. Установка выполняется в фоне — можно сразу вернуться в игру.")
	imp_d.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	imp_d.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	imp_d.add_theme_font_size_override("font_size", 13)
	imp_d.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	ivb.add_child(imp_d)

	var chips_hb := HBoxContainer.new()
	chips_hb.alignment = BoxContainer.ALIGNMENT_CENTER
	chips_hb.add_theme_constant_override("separation", 8)
	ivb.add_child(chips_hb)
	_imp_chips.clear()
	for ext in [".zip", ".truck", ".car", ".terrn2"]:
		var ch_p := PanelContainer.new()
		ch_p.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.98), 8, 10, 10, 4, 4))
		var ch_l := Label.new()
		ch_l.text = ext
		ch_l.add_theme_font_override("font", RixofUI.mono_bold_font())
		ch_l.add_theme_font_size_override("font_size", 11)
		ch_l.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		ch_p.add_child(ch_l)
		chips_hb.add_child(ch_p)
		_imp_chips.append(ch_p)

	btn_import_zip = Button.new()
	btn_import_zip.name = "BtnImportZip"
	btn_import_zip.text = Loc.rf("ВЫБРАТЬ .ZIP ФАЙЛ")
	btn_import_zip.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	btn_import_zip.custom_minimum_size = Vector2(280, 48)
	btn_import_zip.add_theme_font_size_override("font_size", 14)
	RixofUI.style_accent_button(btn_import_zip, 12, 24, 10)
	btn_import_zip.pressed.connect(_on_pick_zip_pressed)
	ivb.add_child(btn_import_zip)

	import_progress_box = PanelContainer.new()
	import_progress_box.visible = false
	import_progress_box.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.96), 12, 16, 16, 12, 12))
	ivb.add_child(import_progress_box)

	var ip_vb := VBoxContainer.new()
	ip_vb.add_theme_constant_override("separation", 8)
	import_progress_box.add_child(ip_vb)

	import_status_lbl = Label.new()
	import_status_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	import_status_lbl.add_theme_font_size_override("font_size", 13)
	ip_vb.add_child(import_status_lbl)

	import_progress_bar = ProgressBar.new()
	import_progress_bar.custom_minimum_size = Vector2(0, 10)
	import_progress_bar.max_value = 100.0
	import_progress_bar.show_percentage = false
	ip_vb.add_child(import_progress_bar)

	# --- Mod Detail Page Root ---
	detail_view_root = VBoxContainer.new()
	detail_view_root.visible = false
	detail_view_root.size_flags_vertical = Control.SIZE_EXPAND_FILL
	detail_view_root.add_theme_constant_override("separation", 10)
	root_vb.add_child(detail_view_root)

	detail_scroll = ScrollContainer.new()
	detail_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	detail_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	detail_view_root.add_child(detail_scroll)

	var det_pad := MarginContainer.new()
	det_pad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	det_pad.add_theme_constant_override("margin_right", 8)
	det_pad.add_theme_constant_override("margin_bottom", 12)
	detail_scroll.add_child(det_pad)

	detail_content_vbox = VBoxContainer.new()
	detail_content_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	detail_content_vbox.add_theme_constant_override("separation", 14)
	det_pad.add_child(detail_content_vbox)

	# --- Floating Overflow Settings Sheet (Download Server / Region + Developer Mode) ---
	_build_dev_popup_overlay()

func _build_dev_popup_overlay() -> void:
	_dev_backdrop = ColorRect.new()
	_dev_backdrop.name = "ModsDevBackdrop"
	_dev_backdrop.visible = false
	_dev_backdrop.color = Color(0.0, 0.0, 0.0, 0.36)
	_dev_backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	_dev_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	_dev_backdrop.gui_input.connect(func(ev: InputEvent):
		if (ev is InputEventMouseButton and (ev as InputEventMouseButton).pressed) or (ev is InputEventScreenTouch and (ev as InputEventScreenTouch).pressed):
			_close_dev_popup()
	)
	add_child(_dev_backdrop)

	dev_popup = PanelContainer.new()
	dev_popup.name = "ModsDevPopup"
	dev_popup.visible = false
	dev_popup.anchor_left = 1.0
	dev_popup.anchor_right = 1.0
	dev_popup.anchor_top = 0.0
	dev_popup.anchor_bottom = 0.0
	dev_popup.grow_vertical = Control.GROW_DIRECTION_END
	dev_popup.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.99), 16, 18, 18, 14, 16))
	add_child(dev_popup)
	_layout_dev_popup()

	var popup_vb := VBoxContainer.new()
	popup_vb.add_theme_constant_override("separation", 12)
	dev_popup.add_child(popup_vb)

	var hdr_hb := HBoxContainer.new()
	hdr_hb.add_theme_constant_override("separation", 10)
	popup_vb.add_child(hdr_hb)

	var hdr_lbl := Label.new()
	hdr_lbl.text = Loc.t("MOD HUB SETTINGS", "НАСТРОЙКИ МОДОВ")
	hdr_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hdr_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	hdr_lbl.add_theme_font_size_override("font_size", 13)
	hdr_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	hdr_hb.add_child(hdr_lbl)

	var close_btn := Button.new()
	close_btn.name = "BtnCloseModsDevPopup"
	close_btn.text = "✕"
	close_btn.focus_mode = Control.FOCUS_NONE
	close_btn.custom_minimum_size = Vector2(36, 32)
	close_btn.add_theme_font_size_override("font_size", 13)
	RixofUI.style_button(close_btn, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 8, 4, false)
	close_btn.pressed.connect(_close_dev_popup)
	hdr_hb.add_child(close_btn)

	popup_vb.add_child(HSeparator.new())

	var srv_hb := HBoxContainer.new()
	srv_hb.add_theme_constant_override("separation", 14)
	popup_vb.add_child(srv_hb)

	var srv_info_vb := VBoxContainer.new()
	srv_info_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	srv_info_vb.add_theme_constant_override("separation", 3)
	srv_hb.add_child(srv_info_vb)

	var srv_title := Label.new()
	srv_title.text = Loc.rf("СЕРВЕР ЗАГРУЗКИ (РЕГИОН)")
	srv_title.add_theme_font_override("font", RixofUI.ui_bold_font())
	srv_title.add_theme_font_size_override("font_size", 12)
	srv_title.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	srv_info_vb.add_child(srv_title)

	mirror_hint_lbl = Label.new()
	mirror_hint_lbl.name = "LblModsMirrorHint"
	mirror_hint_lbl.text = Loc.rf("При обрыве связи клиент автоматически докачивает файл с резервного зеркала (Yandex Cloud KZ / Европа).")
	mirror_hint_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	mirror_hint_lbl.add_theme_font_size_override("font_size", 11)
	mirror_hint_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	srv_info_vb.add_child(mirror_hint_lbl)

	btn_mirror_mode = Button.new()
	btn_mirror_mode.name = "BtnModsMirrorMode"
	btn_mirror_mode.text = Loc.rf("АВТО (ПО РЕГИОНУ)")
	btn_mirror_mode.custom_minimum_size = Vector2(220, 40)
	btn_mirror_mode.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	btn_mirror_mode.add_theme_font_size_override("font_size", 12)
	RixofUI.style_accent_button(btn_mirror_mode, 10, 14, 8)
	btn_mirror_mode.pressed.connect(func():
		if client != null:
			client.cycle_mirror_mode()
			_refresh_mirror_selector_ui()
	)
	srv_hb.add_child(btn_mirror_mode)

	popup_vb.add_child(HSeparator.new())

	var dev_hb := HBoxContainer.new()
	dev_hb.add_theme_constant_override("separation", 14)
	popup_vb.add_child(dev_hb)

	var dev_info := Label.new()
	dev_info.text = Loc.rf("Включает панель нагрузки и профилировщик во время игры.")
	dev_info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	dev_info.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	dev_info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	dev_info.add_theme_font_size_override("font_size", 12)
	dev_info.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	dev_hb.add_child(dev_info)

	btn_dev_toggle = Button.new()
	btn_dev_toggle.name = "BtnModsDevToggle"
	btn_dev_toggle.text = Loc.rf("РЕЖИМ РАЗРАБОТЧИКА: ВЫКЛ")
	btn_dev_toggle.custom_minimum_size = Vector2(220, 40)
	btn_dev_toggle.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	btn_dev_toggle.add_theme_font_size_override("font_size", 12)
	RixofUI.style_button(btn_dev_toggle, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 14, 8, false)
	btn_dev_toggle.pressed.connect(func():
		developer_mode_toggled.emit(not dev_mode_enabled)
	)
	dev_hb.add_child(btn_dev_toggle)

func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED:
		if grid_container != null:
			grid_container.columns = _compute_columns()
		_layout_dev_popup()
		_update_cat_scroll_buttons.call_deferred()

func _update_cat_scroll_buttons() -> void:
	if _cat_scroll == null or cat_pills_hbox == null or _cat_prev_btn == null or _cat_next_btn == null:
		return
	var overflow := cat_pills_hbox.get_combined_minimum_size().x > (_cat_scroll.size.x + 8.0) and _cat_scroll.size.x > 60.0
	_cat_prev_btn.visible = overflow
	_cat_next_btn.visible = overflow
	if overflow:
		_cat_prev_btn.disabled = _cat_scroll.scroll_horizontal <= 2
		_cat_next_btn.disabled = _cat_scroll.scroll_horizontal >= int(cat_pills_hbox.get_combined_minimum_size().x - _cat_scroll.size.x) - 2

func _compute_columns() -> int:
	var w := size.x if size.x > 100.0 else float(DisplayServer.window_get_size().x)
	if w >= 1040.0:
		return 3
	if w >= 620.0:
		return 2
	return 1

func _on_pick_zip_pressed() -> void:
	DisplayServer.file_dialog_show(
		Loc.rf("Выберите архив модификации (.zip)"),
		"",
		"",
		false,
		DisplayServer.FILE_DIALOG_MODE_OPEN_FILE,
		PackedStringArray([Loc.rf("*.zip ; Архив модификации Rixof / RoR")]),
		func(status: bool, selected_paths: PackedStringArray, _filter_idx: int):
			if status and not selected_paths.is_empty():
				_dispatch_picked_zip.call_deferred(selected_paths[0])
	)

func _dispatch_picked_zip(zip_path: String) -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	manual_import_requested.emit(zip_path)

# ----------------------------------------------------------------------------
# Catalog Loading & Rendering
# ----------------------------------------------------------------------------
func load_catalog(reset_page: bool = true) -> void:
	if client == null:
		return
	if reset_page:
		current_page = 1
		catalog_items.clear()
		_clear_grid()
	is_loading_catalog = true
	status_banner.visible = false
	empty_state_lbl.visible = catalog_items.is_empty()
	empty_state_lbl.text = Loc.rf("Загрузка каталога модификаций...")
	load_more_btn.visible = false

	if categories_data.is_empty():
		client.fetch_categories(func(res: Dictionary):
			if bool(res.get("ok", false)) and res.get("data") is Dictionary:
				var cdict := res["data"] as Dictionary
				categories_data = cdict.get("items", [])
				official_count = int(cdict.get("official_count", 0))
				_rebuild_category_pills()
		)

	var q := {
		"q": current_search,
		"category": current_category,
		"official": official_only,
		"sort": current_sort,
		"page": current_page,
		"per_page": 18,
	}
	client.fetch_mods(q, func(res: Dictionary):
		is_loading_catalog = false
		if current_tab != "catalog":
			return
		if not bool(res.get("ok", false)):
			if reset_page:
				catalog_items.clear()
				_clear_grid()
			status_banner.visible = true
			status_banner_lbl.text = Loc.rf("Офлайн-режим: %s Установленные моды и ручной импорт ZIP доступны во вкладках выше.") % str(res.get("error", Loc.rf("нет связи с сервером.")))
			empty_state_lbl.visible = true
			empty_state_lbl.text = Loc.rf("Онлайн-каталог недоступен без интернета.\nПерейдите в «Установленные» или «Импорт ZIP».")
			return

		var data: Dictionary = res.get("data", {})
		var items: Array = data.get("items", [])
		var matched_page := 0
		for it in items:
			if it is Dictionary:
				if official_only and not bool((it as Dictionary).get("official", false)):
					continue
				matched_page += 1
				catalog_items.append(it)
				_append_mod_card(it, false)
		has_more_pages = bool(data.get("has_more", false)) and (not official_only or matched_page > 0)

		empty_state_lbl.visible = catalog_items.is_empty()
		if catalog_items.is_empty():
			if official_only:
				empty_state_lbl.text = Loc.rf("Официальных модификаций в этой категории пока нет.")
			else:
				empty_state_lbl.text = Loc.rf("По вашему запросу модификаций пока не найдено.")
		load_more_btn.visible = has_more_pages
	)

func _rebuild_category_pills() -> void:
	if cat_pills_hbox == null:
		return
	for c in cat_pills_hbox.get_children():
		cat_pills_hbox.remove_child(c)
		c.queue_free()

	# First pill: "All categories" (resets official_only when already on "all")
	var btn_all := Button.new()
	btn_all.name = "BtnModHubCat_all"
	btn_all.text = Loc.rf("Все категории")
	btn_all.custom_minimum_size = Vector2(0, 34)
	btn_all.add_theme_font_size_override("font_size", 12)
	RixofUI.style_pill_tab(btn_all, (current_category == "all" and not official_only), 16, 14, 6)
	btn_all.pressed.connect(func():
		current_category = "all"
		official_only = false
		_rebuild_category_pills()
		load_catalog(true)
	)
	cat_pills_hbox.add_child(btn_all)

	# Second pill: prominent toggleable "★ Official" filter (combinable with any category!)
	var btn_off := Button.new()
	btn_off.name = "BtnModHubOfficialFilter"
	btn_off.text = ("★ " + Loc.rf("Официальные") + " (%d)" % official_count) if official_count > 0 else ("★ " + Loc.rf("Официальные"))
	btn_off.custom_minimum_size = Vector2(0, 34)
	btn_off.add_theme_font_override("font", RixofUI.ui_bold_font())
	btn_off.add_theme_font_size_override("font_size", 12)
	if official_only:
		RixofUI.style_accent_button(btn_off, 16, 14, 6)
	else:
		var soft_bg := RixofUI.COL_ACCENT.lerp(RixofUI.COL_ASPHALT, 0.80)
		var soft_hov := RixofUI.COL_ACCENT.lerp(RixofUI.COL_ASPHALT_HOVER, 0.68)
		RixofUI.style_button(btn_off, soft_bg, soft_hov, 16, 14, 6, false)
		btn_off.add_theme_color_override("font_color", RixofUI.COL_ACCENT_HOVER)
		btn_off.add_theme_color_override("font_hover_color", RixofUI.COL_TEXT)
	btn_off.pressed.connect(func():
		official_only = not official_only
		_rebuild_category_pills()
		load_catalog(true)
	)
	cat_pills_hbox.add_child(btn_off)

	for cat in categories_data:
		if not (cat is Dictionary):
			continue
		var slug := str(cat.get("slug", "all"))
		if slug == "all" or slug == "official":
			continue
		var cname := Loc.tr_text(str(cat.get("name", slug)))
		var b := Button.new()
		b.name = "BtnModHubCat_" + slug
		b.text = cname
		b.custom_minimum_size = Vector2(0, 34)
		b.add_theme_font_size_override("font_size", 12)
		var active := (slug == current_category)
		RixofUI.style_pill_tab(b, active, 16, 14, 6)
		b.pressed.connect(func():
			current_category = slug
			_rebuild_category_pills()
			load_catalog(true)
		)
		cat_pills_hbox.add_child(b)
	_update_cat_scroll_buttons.call_deferred()

func _clear_grid() -> void:
	_card_action_btns.clear()
	_card_status_lbls.clear()
	_card_prog_bars.clear()
	_card_state_badges.clear()
	if grid_container == null:
		return
	for c in grid_container.get_children():
		grid_container.remove_child(c)
		c.queue_free()

func _make_overlay_pill(text: String, bg: Color, fg: Color, mono: bool = false) -> PanelContainer:
	var p := PanelContainer.new()
	p.mouse_filter = Control.MOUSE_FILTER_IGNORE
	p.add_theme_stylebox_override("panel", RixofUI.box(bg, 8, 9, 9, 3, 3))
	var l := Label.new()
	l.name = "Lbl"
	l.text = text
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.add_theme_font_override("font", RixofUI.mono_bold_font() if mono else RixofUI.ui_bold_font())
	l.add_theme_font_size_override("font_size", 10)
	l.add_theme_color_override("font_color", fg)
	p.add_child(l)
	return p

func _append_mod_card(mod_data: Dictionary, is_offline_installed: bool) -> void:
	var hub_id := str(mod_data.get("id", ""))
	var title := str(mod_data.get("title", mod_data.get("name", Loc.rf("Модификация"))))
	var cat_name := Loc.tr_text(str(mod_data.get("category_name", mod_data.get("category_slug", "")))).to_upper()
	var short_d := Loc.tr_text(str(mod_data.get("short_description", "")))
	var arch_sz := int(mod_data.get("archive_size", 0))
	var cfg_cnt := int(mod_data.get("config_count", mod_data.get("configs", 1)))

	var card := PanelContainer.new()
	card.mouse_filter = Control.MOUSE_FILTER_PASS
	card.clip_contents = true
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.98), 16, 0, 0, 0, 0))

	var vb := VBoxContainer.new()
	vb.mouse_filter = Control.MOUSE_FILTER_PASS
	vb.add_theme_constant_override("separation", 0)
	card.add_child(vb)

	# Full-bleed rounded top cover with floating category & size/status pills
	var img_box := PanelContainer.new()
	img_box.name = "CardImageClip"
	img_box.clip_children = CanvasItem.CLIP_CHILDREN_AND_DRAW
	img_box.custom_minimum_size = Vector2(0, 162)
	img_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	img_box.mouse_filter = Control.MOUSE_FILTER_PASS
	img_box.add_theme_stylebox_override("panel", RixofUI.box_corners(RixofUI.COL_GRAPHITE, 16, 16, 0, 0, 0, 0, 0, 0))
	vb.add_child(img_box)

	var tex_rect := TextureRect.new()
	tex_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	tex_rect.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tex_rect.size_flags_vertical = Control.SIZE_EXPAND_FILL
	tex_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tex_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	tex_rect.mouse_filter = Control.MOUSE_FILTER_PASS
	tex_rect.texture = client.get_placeholder_texture() if client != null else null
	img_box.add_child(tex_rect)

	# Subtle bottom gradient strip inside cover so floating badges always pop cleanly
	var badge_layer := MarginContainer.new()
	badge_layer.set_anchors_preset(Control.PRESET_FULL_RECT)
	badge_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	badge_layer.add_theme_constant_override("margin_left", 10)
	badge_layer.add_theme_constant_override("margin_right", 10)
	badge_layer.add_theme_constant_override("margin_top", 10)
	badge_layer.add_theme_constant_override("margin_bottom", 10)
	img_box.add_child(badge_layer)

	var badge_vb := VBoxContainer.new()
	badge_vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	badge_layer.add_child(badge_vb)

	var top_badges := HBoxContainer.new()
	top_badges.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_badges.add_theme_constant_override("separation", 6)
	badge_vb.add_child(top_badges)

	var is_official := bool(mod_data.get("official", false))
	if is_official:
		var off_pill := _make_overlay_pill("★ " + Loc.rf("ОФИЦИАЛЬНЫЙ"), RixofUI.COL_ACCENT, RixofUI.COL_TEXT_DARK, false)
		off_pill.name = "BadgeOfficial"
		top_badges.add_child(off_pill)
	elif not cat_name.is_empty():
		var cat_pill := _make_overlay_pill(cat_name, RixofUI.graphite(0.84), RixofUI.COL_TEXT, false)
		top_badges.add_child(cat_pill)

	var top_sp := Control.new()
	top_sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top_sp.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_badges.add_child(top_sp)

	var meta_parts: Array[String] = []
	if arch_sz > 0:
		meta_parts.append(_fmt_bytes(arch_sz))
	if cfg_cnt > 1:
		meta_parts.append(Loc.rf("%d конф.") % cfg_cnt)
	if not meta_parts.is_empty():
		var sz_pill := _make_overlay_pill(" · ".join(meta_parts), RixofUI.graphite(0.84), RixofUI.COL_ACCENT, true)
		top_badges.add_child(sz_pill)

	var mid_sp := Control.new()
	mid_sp.size_flags_vertical = Control.SIZE_EXPAND_FILL
	mid_sp.mouse_filter = Control.MOUSE_FILTER_IGNORE
	badge_vb.add_child(mid_sp)

	var bot_badges := HBoxContainer.new()
	bot_badges.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bot_badges.add_theme_constant_override("separation", 6)
	badge_vb.add_child(bot_badges)

	var state_badge := _make_overlay_pill("", COL_OK_BG, Color(0.95, 1.0, 0.96, 1.0), false)
	state_badge.visible = false
	bot_badges.add_child(state_badge)

	if is_official and not cat_name.is_empty():
		var bot_sp := Control.new()
		bot_sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		bot_sp.mouse_filter = Control.MOUSE_FILTER_IGNORE
		bot_badges.add_child(bot_sp)
		var cat_bot_pill := _make_overlay_pill(cat_name, RixofUI.graphite(0.84), RixofUI.COL_TEXT, false)
		bot_badges.add_child(cat_bot_pill)

	# Cover tap opens Detail View
	var cover_hit := Button.new()
	cover_hit.flat = true
	cover_hit.focus_mode = Control.FOCUS_NONE
	cover_hit.mouse_filter = Control.MOUSE_FILTER_PASS
	cover_hit.set_anchors_preset(Control.PRESET_FULL_RECT)
	cover_hit.add_theme_stylebox_override("normal", StyleBoxEmpty.new())
	cover_hit.add_theme_stylebox_override("hover", RixofUI.box(Color(1, 1, 1, 0.05), 0, 0, 0, 0, 0))
	cover_hit.add_theme_stylebox_override("pressed", RixofUI.box(Color(0, 0, 0, 0.14), 0, 0, 0, 0, 0))
	cover_hit.pressed.connect(func():
		if _was_drag():
			return
		open_mod_detail(mod_data, is_offline_installed)
	)
	img_box.add_child(cover_hit)

	var local_prev := str(mod_data.get("local_preview", mod_data.get("preview", "")))
	var loaded_local := false
	if not local_prev.is_empty() and client != null:
		var lt := client.load_local_texture(local_prev)
		if lt != null:
			tex_rect.texture = lt
			loaded_local = true
	if not loaded_local and client != null:
		var remote_img := str(mod_data.get("thumbnail_url", mod_data.get("primary_image_url", "")))
		var mirror_img := str(mod_data.get("thumbnail_mirror_url", mod_data.get("primary_image_mirror_url", "")))
		var img_urls := client.pick_image_urls(remote_img, mirror_img)
		if not img_urls.is_empty():
			var fb_img: String = img_urls[1] if img_urls.size() > 1 else ""
			client.fetch_image_async(img_urls[0], func(tex: Texture2D):
				if is_instance_valid(tex_rect) and tex != null:
					tex_rect.texture = tex
			, fb_img)

	# Inline 4px download progress bar flush under cover
	var card_prog := ProgressBar.new()
	card_prog.visible = false
	card_prog.custom_minimum_size = Vector2(0, 4)
	card_prog.max_value = 100.0
	card_prog.show_percentage = false
	card_prog.add_theme_stylebox_override("background", RixofUI.box(RixofUI.asphalt(0.95), 0, 0, 0, 0, 0))
	card_prog.add_theme_stylebox_override("fill", RixofUI.box(RixofUI.COL_ACCENT, 0, 0, 0, 0, 0))
	vb.add_child(card_prog)

	# Card Body
	var body_mc := MarginContainer.new()
	body_mc.mouse_filter = Control.MOUSE_FILTER_PASS
	body_mc.add_theme_constant_override("margin_left", 14)
	body_mc.add_theme_constant_override("margin_right", 14)
	body_mc.add_theme_constant_override("margin_top", 12)
	body_mc.add_theme_constant_override("margin_bottom", 12)
	vb.add_child(body_mc)

	var body_vb := VBoxContainer.new()
	body_vb.mouse_filter = Control.MOUSE_FILTER_PASS
	body_vb.add_theme_constant_override("separation", 6)
	body_mc.add_child(body_vb)

	var title_lbl := Label.new()
	title_lbl.text = title
	title_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	title_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	title_lbl.add_theme_font_size_override("font_size", 16)
	title_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	body_vb.add_child(title_lbl)

	var desc_lbl := Label.new()
	desc_lbl.text = short_d if not short_d.is_empty() else Loc.rf("Транспортная модификация Rigs of Rods")
	desc_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	desc_lbl.max_lines_visible = 2
	desc_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	desc_lbl.clip_text = true
	desc_lbl.custom_minimum_size = Vector2(0, 34)
	desc_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	desc_lbl.add_theme_font_size_override("font_size", 12)
	desc_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	body_vb.add_child(desc_lbl)

	var sp_foot := Control.new()
	sp_foot.custom_minimum_size = Vector2(0, 2)
	sp_foot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	body_vb.add_child(sp_foot)

	# Clean 1-CTA Footer (Status on left, Info + Primary Action CTA on right)
	var bottom := HBoxContainer.new()
	bottom.add_theme_constant_override("separation", 8)
	body_vb.add_child(bottom)

	var st_lbl := Label.new()
	st_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	st_lbl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	st_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	st_lbl.add_theme_font_size_override("font_size", 12)
	st_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bottom.add_child(st_lbl)

	var btn_info := Button.new()
	RixofUI.bind_loc(btn_info, "Info", "Инфо")
	btn_info.tooltip_text = Loc.rf("Подробнее")
	btn_info.mouse_filter = Control.MOUSE_FILTER_PASS
	btn_info.custom_minimum_size = Vector2(62, 36)
	btn_info.add_theme_font_size_override("font_size", 12)
	RixofUI.style_button(btn_info, RixofUI.asphalt(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 10, 6, false)
	btn_info.pressed.connect(func():
		if _was_drag():
			return
		open_mod_detail(mod_data, is_offline_installed)
	)
	bottom.add_child(btn_info)

	var btn_act := Button.new()
	btn_act.mouse_filter = Control.MOUSE_FILTER_PASS
	btn_act.custom_minimum_size = Vector2(124, 36)
	btn_act.add_theme_font_size_override("font_size", 12)
	btn_act.pressed.connect(func():
		if _was_drag():
			return
		var st_now := _resolve_mod_install_state(hub_id, mod_data, is_offline_installed)
		if st_now == "installed" and not is_offline_installed:
			open_mod_detail(mod_data, false)
			return
		_handle_mod_action(mod_data, is_offline_installed)
	)
	bottom.add_child(btn_act)

	if not hub_id.is_empty():
		_card_action_btns[hub_id] = btn_act
		_card_status_lbls[hub_id] = st_lbl
		_card_prog_bars[hub_id] = card_prog
		_card_state_badges[hub_id] = state_badge
	_apply_card_state(hub_id, mod_data, is_offline_installed, btn_act, st_lbl, card_prog, state_badge)

	grid_container.add_child(card)

func _resolve_mod_install_state(hub_id: String, mod_data: Dictionary, is_offline_installed: bool) -> String:
	if dl_mgr != null and not hub_id.is_empty():
		var ts := dl_mgr.get_task_state(hub_id)
		if not ts.is_empty():
			var st := str(ts.get("state", ""))
			if st in ["queued", "downloading", "verifying", "installing", "error"]:
				return st
	if available_updates.has(hub_id):
		return "update_available"
	if is_offline_installed:
		return "installed"
	if not hub_id.is_empty():
		var inst := MOD_IMPORTER_SCRIPT.find_installed_by_hub_id(hub_id)
		if not inst.is_empty():
			var srv_sha := str(mod_data.get("archive_sha256", "")).to_lower()
			var loc_sha := str(inst.get("sha256", "")).to_lower()
			var srv_ver := str(mod_data.get("version", ""))
			var loc_ver := str(inst.get("version", ""))
			if (not srv_sha.is_empty() and not loc_sha.is_empty() and srv_sha != loc_sha) or (not srv_ver.is_empty() and not loc_ver.is_empty() and srv_ver != loc_ver):
				return "update_available"
			return "installed"
	return "not_installed"

func _apply_card_state(
	hub_id: String,
	mod_data: Dictionary,
	is_offline_installed: bool,
	btn: Button,
	lbl: Label,
	prog: ProgressBar = null,
	badge: PanelContainer = null
) -> void:
	var st := _resolve_mod_install_state(hub_id, mod_data, is_offline_installed)
	var ts: Dictionary = dl_mgr.get_task_state(hub_id) if (dl_mgr != null and not hub_id.is_empty()) else {}
	if prog != null:
		prog.visible = st in ["downloading", "verifying", "installing"]
		prog.value = clampf(float(ts.get("progress", 0.0)) * 100.0, 0.0, 100.0)
	if badge != null:
		var bl := badge.get_node_or_null("Lbl") as Label
		if st == "installed":
			badge.visible = true
			badge.add_theme_stylebox_override("panel", RixofUI.box(COL_OK_BG, 8, 9, 9, 3, 3))
			if bl != null:
				bl.text = "✓ " + Loc.rf("УСТАНОВЛЕНО")
				bl.add_theme_color_override("font_color", Color(0.94, 1.0, 0.96, 1.0))
		elif st == "update_available":
			badge.visible = true
			badge.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_ACCENT, 8, 9, 9, 3, 3))
			if bl != null:
				bl.text = "↑ " + Loc.rf("ОБНОВЛЕНИЕ")
				bl.add_theme_color_override("font_color", RixofUI.COL_TEXT_DARK)
		else:
			badge.visible = false

	match st:
		"queued":
			lbl.text = Loc.rf("В очереди")
			lbl.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
			btn.visible = true
			btn.disabled = false
			btn.text = Loc.rf("ОТМЕНА")
			RixofUI.style_button(btn, RixofUI.asphalt(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 12, 6, false)
		"downloading":
			var pct := int(round(float(ts.get("progress", 0.0)) * 100.0))
			var srv := str(ts.get("active_server", "")).strip_edges()
			if not srv.is_empty():
				var short_srv := "Yandex KZ" if srv.to_lower().find("yandex") != -1 else (Loc.rf("Европа") if srv.to_lower().find("европ") != -1 or srv.to_lower().find("europe") != -1 else srv)
				lbl.text = (Loc.rf("Скачивание %d%%") % pct) + " · " + short_srv
			else:
				lbl.text = Loc.rf("Скачивание %d%%") % pct
			lbl.add_theme_color_override("font_color", RixofUI.COL_ACCENT_HOVER)
			btn.visible = true
			btn.disabled = false
			btn.text = Loc.rf("ОТМЕНА")
			RixofUI.style_button(btn, RixofUI.asphalt(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 12, 6, false)
		"verifying":
			lbl.text = Loc.rf("Проверка SHA-256...")
			lbl.add_theme_color_override("font_color", RixofUI.COL_ACCENT_HOVER)
			btn.visible = true
			btn.disabled = true
			btn.text = "..."
			RixofUI.style_button(btn, RixofUI.asphalt(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 12, 6, false)
		"installing":
			lbl.text = Loc.rf("Установка...")
			lbl.add_theme_color_override("font_color", RixofUI.COL_ACCENT_HOVER)
			btn.visible = true
			btn.disabled = true
			btn.text = "..."
			RixofUI.style_button(btn, RixofUI.asphalt(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 12, 6, false)
		"installed":
			lbl.text = Loc.rf("Установлено")
			lbl.add_theme_color_override("font_color", COL_OK)
			btn.visible = true
			btn.disabled = false
			if is_offline_installed:
				btn.text = Loc.rf("УДАЛИТЬ")
				RixofUI.style_danger_button(btn, 10, 12, 6)
			else:
				btn.text = "✓ " + Loc.rf("ОТКРЫТЬ")
				RixofUI.style_button(btn, COL_OK_BG, COL_OK_HOV, 10, 12, 6, false)
				btn.add_theme_font_override("font", RixofUI.ui_bold_font())
		"update_available":
			lbl.text = Loc.rf("Доступно обновление")
			lbl.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
			btn.visible = true
			btn.disabled = false
			btn.text = Loc.t("UPDATE", "ОБНОВИТЬ")
			RixofUI.style_accent_button(btn, 10, 14, 6)
		"error":
			lbl.text = Loc.rf("Ошибка загрузки")
			lbl.add_theme_color_override("font_color", RixofUI.COL_RED_HOVER)
			btn.visible = true
			btn.disabled = false
			btn.text = Loc.rf("ПОВТОРИТЬ")
			RixofUI.style_danger_button(btn, 10, 12, 6)
		_:
			var dl_cnt := int(mod_data.get("downloads_count", 0))
			var ver_s := str(mod_data.get("version", "")).strip_edges()
			if dl_cnt > 0:
				lbl.text = ("v%s · " % ver_s if not ver_s.is_empty() else "") + "↓ %d" % dl_cnt
			else:
				lbl.text = ("v%s" % ver_s) if not ver_s.is_empty() else Loc.rf("Доступно")
			lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
			btn.visible = true
			btn.disabled = false
			btn.text = Loc.rf("УСТАНОВИТЬ")
			RixofUI.style_accent_button(btn, 10, 14, 6)

func _ensure_confirm_dialog() -> void:
	if _confirm_backdrop != null:
		return
	_confirm_backdrop = ColorRect.new()
	_confirm_backdrop.name = "ModDeleteConfirmBackdrop"
	_confirm_backdrop.visible = false
	_confirm_backdrop.color = Color(0.0, 0.0, 0.0, 0.72)
	_confirm_backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	_confirm_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_confirm_backdrop)

	_confirm_card = PanelContainer.new()
	_confirm_card.set_anchors_preset(Control.PRESET_CENTER)
	_confirm_card.offset_left = -240.0; _confirm_card.offset_right = 240.0
	_confirm_card.offset_top = -108.0; _confirm_card.offset_bottom = 108.0
	_confirm_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.99), 18, 24, 24, 20, 20))
	_confirm_backdrop.add_child(_confirm_card)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	_confirm_card.add_child(vb)

	var t := Label.new()
	t.text = Loc.rf("УДАЛЕНИЕ МОДИФИКАЦИИ")
	t.add_theme_font_override("font", RixofUI.ui_bold_font())
	t.add_theme_font_size_override("font_size", 17)
	t.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	vb.add_child(t)

	_confirm_msg_lbl = Label.new()
	_confirm_msg_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_confirm_msg_lbl.add_theme_font_size_override("font_size", 13)
	_confirm_msg_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	vb.add_child(_confirm_msg_lbl)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 10)
	hb.alignment = BoxContainer.ALIGNMENT_END
	vb.add_child(hb)

	var btn_cancel := Button.new()
	btn_cancel.text = Loc.rf("ОТМЕНА")
	btn_cancel.custom_minimum_size = Vector2(118, 42)
	btn_cancel.add_theme_font_size_override("font_size", 13)
	RixofUI.style_button(btn_cancel, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 14, 8, false)
	btn_cancel.pressed.connect(func():
		_confirm_backdrop.visible = false
		_confirm_mod_id = ""
	)
	hb.add_child(btn_cancel)

	var btn_ok := Button.new()
	btn_ok.name = "BtnConfirmDeleteMod"
	btn_ok.text = Loc.rf("УДАЛИТЬ")
	btn_ok.custom_minimum_size = Vector2(126, 42)
	btn_ok.add_theme_font_override("font", RixofUI.ui_bold_font())
	btn_ok.add_theme_font_size_override("font_size", 13)
	RixofUI.style_danger_button(btn_ok, 10, 14, 8)
	btn_ok.pressed.connect(func():
		var mid := _confirm_mod_id
		var close_det := _confirm_close_detail
		_confirm_backdrop.visible = false
		_confirm_mod_id = ""
		if not mid.is_empty():
			delete_mod_requested.emit(mid)
			if close_det:
				_show_list_view()
	)
	hb.add_child(btn_ok)

func _ask_confirm_delete(local_mod_id: String, title: String, close_detail_after: bool) -> void:
	if local_mod_id.is_empty():
		return
	_ensure_confirm_dialog()
	_confirm_mod_id = local_mod_id
	_confirm_close_detail = close_detail_after
	_confirm_msg_lbl.text = Loc.rf("Удалить «%s» с устройства?\nВсе файлы модификации будут безвозвратно удалены.") % (title if not title.is_empty() else local_mod_id)
	_confirm_backdrop.visible = true
	_confirm_backdrop.move_to_front()

func _handle_mod_action(mod_data: Dictionary, is_offline_installed: bool) -> void:
	var hub_id := str(mod_data.get("id", ""))
	var st := _resolve_mod_install_state(hub_id, mod_data, is_offline_installed)
	if st in ["queued", "downloading"]:
		if dl_mgr != null:
			dl_mgr.cancel_task(hub_id)
		return
	if st == "error":
		if dl_mgr != null:
			dl_mgr.retry_task(hub_id)
		return
	if st == "installed":
		if is_offline_installed:
			var local_id := str(mod_data.get("local_mod_id", ""))
			if not local_id.is_empty():
				_ask_confirm_delete(local_id, str(mod_data.get("title", "")), false)
		return
	if st in ["not_installed", "update_available"]:
		if dl_mgr != null and client != null:
			if str(mod_data.get("archive_sha256", "")).is_empty() or not mod_data.has("configurations"):
				client.fetch_mod_detail(hub_id, func(res: Dictionary):
					var full_meta: Dictionary = res.get("data", mod_data) if bool(res.get("ok", false)) else mod_data
					dl_mgr.enqueue_mod(full_meta, st == "update_available")
				)
			else:
				dl_mgr.enqueue_mod(mod_data, st == "update_available")

# ----------------------------------------------------------------------------
# Installed & Updates & Import Tabs
# ----------------------------------------------------------------------------
func _set_sub_bar(title_text: String, actions: Array) -> void:
	if _sub_bar == null or _sub_bar_lbl == null or _sub_bar_actions == null:
		return
	_sub_bar.visible = true
	_sub_bar_lbl.text = title_text
	for ch in _sub_bar_actions.get_children():
		_sub_bar_actions.remove_child(ch)
		ch.queue_free()
	for spec in actions:
		var b := Button.new()
		b.text = str(spec["label"])
		b.custom_minimum_size = Vector2(0, 34)
		b.add_theme_font_size_override("font_size", 12)
		if bool(spec.get("accent", false)):
			RixofUI.style_accent_button(b, 10, 14, 6)
		else:
			RixofUI.style_button(b, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 14, 6, false)
		b.pressed.connect(spec["cb"])
		_sub_bar_actions.add_child(b)

func _render_installed_tab() -> void:
	_clear_grid()
	var installed := MOD_IMPORTER_SCRIPT.load_installed_mods()
	_set_sub_bar(
		Loc.t("Installed mods: %d", "Установлено модификаций: %d") % installed.size(),
		[{"label": Loc.rf("ИМПОРТ ZIP"), "accent": false, "cb": func(): switch_tab("import")}]
	)
	empty_state_lbl.visible = installed.is_empty()
	if installed.is_empty():
		empty_state_lbl.text = Loc.rf("Пользовательские модификации ещё не установлены.\nУстановите транспорт из «Каталога» или через «Импорт ZIP».")
		return
	for rec in installed:
		if rec is Dictionary:
			var meta := MOD_IMPORTER_SCRIPT.load_mod_offline_meta(rec)
			_append_mod_card(meta, true)

func _check_updates_silent() -> void:
	if client == null:
		return
	var req_items := _build_installed_check_payload()
	if req_items.is_empty():
		available_updates.clear()
		_update_updates_tab_badge()
		return
	client.check_updates(req_items, func(res: Dictionary):
		if bool(res.get("ok", false)) and res.get("data") is Dictionary:
			available_updates.clear()
			for u in (res["data"] as Dictionary).get("updates", []):
				if u is Dictionary:
					available_updates[str(u.get("id", ""))] = u
			_update_updates_tab_badge()
			_update_all_card_states()
	)

func check_updates_now() -> void:
	_clear_grid()
	_set_sub_bar(
		Loc.t("Mod updates", "Обновления модификаций"),
		[{"label": Loc.t("CHECK AGAIN", "ПРОВЕРИТЬ СНОВА"), "accent": false, "cb": func(): check_updates_now()}]
	)
	var req_items := _build_installed_check_payload()
	if req_items.is_empty():
		empty_state_lbl.visible = true
		empty_state_lbl.text = Loc.rf("Нет модификаций из Mod Hub для проверки обновлений.")
		return
	empty_state_lbl.visible = true
	empty_state_lbl.text = Loc.rf("Проверка обновлений...")
	client.check_updates(req_items, func(res: Dictionary):
		if current_tab != "updates":
			return
		if not bool(res.get("ok", false)):
			status_banner.visible = true
			status_banner_lbl.text = Loc.rf("Офлайн-режим: невозможно проверить обновления без соединения с сервером.")
			empty_state_lbl.visible = true
			empty_state_lbl.text = Loc.rf("Проверка обновлений недоступна в офлайн-режиме.")
			return
		available_updates.clear()
		for u in (res.get("data", {}) as Dictionary).get("updates", []):
			if u is Dictionary:
				available_updates[str(u.get("id", ""))] = u
		_update_updates_tab_badge()
		_render_updates_tab()
	)

func _render_updates_tab() -> void:
	_clear_grid()
	var acts: Array = [{"label": Loc.t("CHECK AGAIN", "ПРОВЕРИТЬ СНОВА"), "accent": false, "cb": func(): check_updates_now()}]
	if not available_updates.is_empty():
		acts.append({"label": Loc.t("UPDATE ALL", "ОБНОВИТЬ ВСЕ"), "accent": true, "cb": func():
			for u in available_updates.values():
				if u is Dictionary:
					_handle_mod_action(u, false)
		})
	_set_sub_bar(Loc.t("Updates available: %d", "Доступно обновлений: %d") % available_updates.size(), acts)
	if available_updates.is_empty():
		empty_state_lbl.visible = true
		empty_state_lbl.text = Loc.rf("Все установленные модификации актуальны!")
		return
	empty_state_lbl.visible = false
	for u in available_updates.values():
		var card_meta := {
			"id": str(u.get("id", "")),
			"title": str(u.get("title", "")),
			"category_name": Loc.rf("ОБНОВЛЕНИЕ v%s -> v%s") % [str(u.get("installed_version", "")), str(u.get("latest_version", ""))],
			"short_description": Loc.rf("Доступна новая версия модификации."),
			"version": str(u.get("latest_version", "")),
			"archive_size": int(u.get("archive_size", 0)),
			"archive_sha256": str(u.get("archive_sha256", "")),
			"download_url": str(u.get("download_url", "")),
			"download_mirrors": u.get("download_mirrors", []),
			"primary_image_url": str(u.get("primary_image_url", "")),
			"primary_image_mirror_url": str(u.get("primary_image_mirror_url", "")),
		}
		_append_mod_card(card_meta, false)

func _render_import_tab() -> void:
	if _imp_icon_ctrl != null:
		_imp_icon_ctrl.queue_redraw()

func _build_installed_check_payload() -> Array:
	var out: Array = []
	for rec in MOD_IMPORTER_SCRIPT.load_installed_mods():
		if rec is Dictionary:
			var hid := str(rec.get("hub_id", "")).strip_edges()
			if not hid.is_empty():
				out.append({
					"id": hid,
					"version": str(rec.get("version", "")),
					"sha256": str(rec.get("sha256", "")),
				})
	return out

func _update_updates_tab_badge() -> void:
	if tab_buttons.has("updates"):
		var n := available_updates.size()
		(tab_buttons["updates"] as Button).text = (Loc.rf("ОБНОВЛЕНИЯ (%d)") % n) if n > 0 else Loc.rf("ОБНОВЛЕНИЯ")

# ----------------------------------------------------------------------------
# Flagship Mod Detail Page (Online & Offline)
# ----------------------------------------------------------------------------
func open_mod_detail(mod_data: Dictionary, is_offline_installed: bool) -> void:
	_close_dev_popup()
	active_detail_mod = mod_data.duplicate(true)
	list_view_root.visible = false
	detail_view_root.visible = true

	var hub_id := str(mod_data.get("id", ""))
	var needs_fetch := not is_offline_installed and client != null and not hub_id.is_empty() and not mod_data.has("configurations")
	_render_detail_content(active_detail_mod, is_offline_installed, needs_fetch)

	if needs_fetch:
		client.fetch_mod_detail(hub_id, func(res: Dictionary):
			if not detail_view_root.visible:
				return
			if bool(res.get("ok", false)) and res.get("data") is Dictionary:
				var full: Dictionary = res["data"]
				if str(full.get("id", "")) == str(active_detail_mod.get("id", "")):
					active_detail_mod = full
					_render_detail_content(active_detail_mod, false, false)
			elif str(active_detail_mod.get("id", "")) == hub_id:
				_render_detail_content(active_detail_mod, false, false)
		)

func _show_list_view() -> void:
	detail_view_root.visible = false
	list_view_root.visible = true
	_detail_action_btn = null
	_detail_status_lbl = null
	_detail_progress_bar = null

func _render_detail_content(m: Dictionary, is_offline_installed: bool, is_loading_detail: bool = false) -> void:
	for c in detail_content_vbox.get_children():
		detail_content_vbox.remove_child(c)
		c.queue_free()

	# Breadcrumb Back Row
	var crumb_hb := HBoxContainer.new()
	crumb_hb.add_theme_constant_override("separation", 10)
	detail_content_vbox.add_child(crumb_hb)

	var btn_to_list := Button.new()
	btn_to_list.text = "←  " + Loc.t("Back to list", "К списку")
	btn_to_list.custom_minimum_size = Vector2(0, 34)
	btn_to_list.add_theme_font_override("font", RixofUI.ui_bold_font())
	btn_to_list.add_theme_font_size_override("font_size", 12)
	RixofUI.style_button(btn_to_list, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 10, 14, 6, false)
	btn_to_list.pressed.connect(_show_list_view)
	crumb_hb.add_child(btn_to_list)

	var is_official := bool(m.get("official", false))
	if is_official:
		var det_off := _make_overlay_pill("★ " + Loc.rf("ОФИЦИАЛЬНЫЙ КОНТЕНТ RIXOF"), RixofUI.COL_ACCENT, RixofUI.COL_TEXT_DARK, false)
		det_off.name = "DetailBadgeOfficial"
		crumb_hb.add_child(det_off)

	var cat_txt := Loc.tr_text(str(m.get("category_name", m.get("category_slug", "")))).to_upper()
	if not cat_txt.is_empty():
		crumb_hb.add_child(_make_overlay_pill(cat_txt, RixofUI.asphalt(0.98), RixofUI.COL_TEXT_MUTED, false))
	var ver_s := str(m.get("version", "1.0.0"))
	crumb_hb.add_child(_make_overlay_pill("v" + ver_s, RixofUI.asphalt(0.98), RixofUI.COL_ACCENT, true))
	var sz_s := _fmt_bytes(int(m.get("archive_size", 0)))
	if not sz_s.is_empty():
		crumb_hb.add_child(_make_overlay_pill(sz_s, RixofUI.asphalt(0.98), RixofUI.COL_TEXT_MUTED, true))

	# Responsive Hero (2-column on wide, stacked on narrow mobile)
	var is_wide := (size.x if size.x > 100.0 else 1280.0) >= 760.0
	var top_grid: BoxContainer = HBoxContainer.new() if is_wide else VBoxContainer.new()
	top_grid.add_theme_constant_override("separation", 18)
	detail_content_vbox.add_child(top_grid)

	# Left: Rounded Clipped Hero Image + Scrollable Gallery Thumbs
	var left_vb := VBoxContainer.new()
	left_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_vb.size_flags_stretch_ratio = 1.15
	left_vb.add_theme_constant_override("separation", 8)
	top_grid.add_child(left_vb)

	var big_box := PanelContainer.new()
	big_box.clip_children = CanvasItem.CLIP_CHILDREN_AND_DRAW
	big_box.custom_minimum_size = Vector2(320, 256)
	big_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	big_box.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_GRAPHITE, 14, 0, 0, 0, 0))
	left_vb.add_child(big_box)

	var big_img := TextureRect.new()
	big_img.set_anchors_preset(Control.PRESET_FULL_RECT)
	big_img.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	big_img.size_flags_vertical = Control.SIZE_EXPAND_FILL
	big_img.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	big_img.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	big_img.texture = client.get_placeholder_texture() if client != null else null
	big_box.add_child(big_img)

	var gal_status_box := VBoxContainer.new()
	gal_status_box.add_theme_constant_override("separation", 4)
	left_vb.add_child(gal_status_box)

	var gal_status_lbl := Label.new()
	gal_status_lbl.add_theme_font_size_override("font_size", 11)
	gal_status_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	gal_status_box.add_child(gal_status_lbl)

	var gal_prog := ProgressBar.new()
	gal_prog.custom_minimum_size = Vector2(0, 5)
	gal_prog.max_value = 100.0
	gal_prog.show_percentage = false
	gal_status_box.add_child(gal_prog)

	var local_prev := str(m.get("local_preview", ""))
	var loaded_local := false
	if not local_prev.is_empty() and client != null:
		var lt := client.load_local_texture(local_prev)
		if lt != null:
			big_img.texture = lt
			loaded_local = true
	if not loaded_local and client != null:
		var purl := str(m.get("primary_image_url", m.get("thumbnail_url", "")))
		var pmurl := str(m.get("primary_image_mirror_url", m.get("thumbnail_mirror_url", "")))
		var p_urls := client.pick_image_urls(purl, pmurl)
		if not p_urls.is_empty():
			var p_fb: String = p_urls[1] if p_urls.size() > 1 else ""
			client.fetch_image_async(p_urls[0], func(tex: Texture2D):
				if is_instance_valid(big_img) and tex != null:
					big_img.texture = tex
			, p_fb)

	var imgs: Array = m.get("images", [])
	if is_loading_detail:
		gal_status_lbl.text = Loc.rf("Загрузка подробностей и галереи...")
		gal_prog.visible = true
		gal_prog.value = 35.0
	elif imgs.size() > 1 and client != null:
		var total_imgs := imgs.size()
		var loaded_state := {"done": 0}
		gal_status_lbl.text = Loc.rf("Загрузка изображений (0 / %d)...") % total_imgs
		gal_prog.visible = true
		gal_prog.value = 10.0

		var gal_sc := ScrollContainer.new()
		gal_sc.custom_minimum_size = Vector2(0, 62)
		gal_sc.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		gal_sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_SHOW_NEVER
		left_vb.add_child(gal_sc)

		var gal := HBoxContainer.new()
		gal.add_theme_constant_override("separation", 8)
		gal_sc.add_child(gal)
		for im in imgs:
			if im is Dictionary:
				var th_wrap := PanelContainer.new()
				th_wrap.clip_children = CanvasItem.CLIP_CHILDREN_AND_DRAW
				th_wrap.custom_minimum_size = Vector2(96, 56)
				th_wrap.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_GRAPHITE, 8, 0, 0, 0, 0))
				var th_btn := TextureButton.new()
				th_btn.set_anchors_preset(Control.PRESET_FULL_RECT)
				th_btn.custom_minimum_size = Vector2(96, 56)
				th_btn.ignore_texture_size = true
				th_btn.stretch_mode = TextureButton.STRETCH_KEEP_ASPECT_COVERED
				var u_full := str(im.get("url", ""))
				var u_full_m := str(im.get("mirror_url", ""))
				var u_th := str(im.get("thumb_url", u_full))
				var u_th_m := str(im.get("thumb_mirror_url", u_full_m))
				var th_urls := client.pick_image_urls(u_th, u_th_m)
				var full_urls := client.pick_image_urls(u_full, u_full_m)
				var cap := str(im.get("caption", ""))
				th_btn.tooltip_text = cap
				client.fetch_image_async(th_urls[0] if not th_urls.is_empty() else u_th, func(tex: Texture2D):
					if is_instance_valid(th_btn) and tex != null:
						th_btn.texture_normal = tex
					loaded_state["done"] = int(loaded_state["done"]) + 1
					if is_instance_valid(gal_prog) and is_instance_valid(gal_status_lbl):
						var dn: int = int(loaded_state["done"])
						gal_prog.value = clampf(float(dn) / float(total_imgs) * 100.0, 10.0, 100.0)
						if dn >= total_imgs:
							gal_prog.visible = false
							gal_status_lbl.text = Loc.rf("Галерея (%d фото) — нажмите для просмотра") % total_imgs
						else:
							gal_status_lbl.text = Loc.rf("Загрузка изображений (%d / %d)...") % [dn, total_imgs]
				, th_urls[1] if th_urls.size() > 1 else "")
				th_btn.pressed.connect(func():
					if is_instance_valid(gal_prog) and is_instance_valid(gal_status_lbl):
						gal_prog.visible = true
						gal_prog.value = 40.0
						gal_status_lbl.text = Loc.rf("Загрузка фото...")
					client.fetch_image_async(full_urls[0] if not full_urls.is_empty() else u_full, func(tex: Texture2D):
						if is_instance_valid(big_img) and tex != null:
							big_img.texture = tex
						if is_instance_valid(gal_prog) and is_instance_valid(gal_status_lbl):
							gal_prog.visible = false
							gal_status_lbl.text = cap if not cap.is_empty() else (Loc.rf("Галерея (%d фото) — нажмите для просмотра") % total_imgs)
					, full_urls[1] if full_urls.size() > 1 else "")
				)
				th_wrap.add_child(th_btn)
				gal.add_child(th_wrap)
	else:
		gal_status_box.visible = false

	# Right: Flagship Action & Meta Card
	var right_card := PanelContainer.new()
	right_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_card.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	right_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.98), 16, 20, 20, 18, 18))
	top_grid.add_child(right_card)

	var right_vb := VBoxContainer.new()
	right_vb.add_theme_constant_override("separation", 10)
	right_card.add_child(right_vb)

	var t_lbl := Label.new()
	t_lbl.text = str(m.get("title", Loc.rf("Модификация")))
	t_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	t_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	t_lbl.add_theme_font_size_override("font_size", 24)
	t_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	right_vb.add_child(t_lbl)

	if is_official:
		var off_note := Label.new()
		off_note.name = "DetailOfficialNote"
		off_note.text = "★ " + Loc.rf("Официальный дополнительный контент от команды Rixof")
		off_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		off_note.add_theme_font_override("font", RixofUI.ui_bold_font())
		off_note.add_theme_font_size_override("font_size", 12)
		off_note.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
		right_vb.add_child(off_note)

	var meta_lines: Array[String] = []
	var pub_s := str(m.get("publisher", "")).strip_edges()
	var auth_s := str(m.get("original_author", "")).strip_edges()
	var lic_s := str(m.get("license_name", "")).strip_edges()
	var dl_cnt := int(m.get("downloads_count", 0))
	if not auth_s.is_empty():
		meta_lines.append(Loc.rf("Оригинальный автор: %s") % auth_s)
	if not pub_s.is_empty():
		meta_lines.append(Loc.rf("Издатель каталога: %s") % pub_s)
	if not lic_s.is_empty():
		meta_lines.append(Loc.rf("Лицензия: %s") % lic_s)
	if dl_cnt > 0:
		meta_lines.append(Loc.rf("Скачиваний: %d") % dl_cnt)
	var pub_at := str(m.get("published_at", "")).substr(0, 10)
	var upd_at := str(m.get("updated_at", "")).substr(0, 10)
	if not pub_at.is_empty():
		meta_lines.append(Loc.rf("Опубликовано: %s%s") % [pub_at, (Loc.rf("  ·  Обновлено: ") + upd_at) if not upd_at.is_empty() else ""])

	if not meta_lines.is_empty():
		var ml := Label.new()
		ml.text = "\n".join(meta_lines)
		ml.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		ml.add_theme_font_size_override("font_size", 12)
		ml.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		right_vb.add_child(ml)

	right_vb.add_child(HSeparator.new())

	_detail_status_lbl = Label.new()
	_detail_status_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	_detail_status_lbl.add_theme_font_size_override("font_size", 13)
	right_vb.add_child(_detail_status_lbl)

	_detail_progress_bar = ProgressBar.new()
	_detail_progress_bar.visible = false
	_detail_progress_bar.custom_minimum_size = Vector2(0, 8)
	_detail_progress_bar.max_value = 100.0
	_detail_progress_bar.show_percentage = false
	right_vb.add_child(_detail_progress_bar)

	var act_hb := HBoxContainer.new()
	act_hb.add_theme_constant_override("separation", 10)
	right_vb.add_child(act_hb)

	_detail_action_btn = Button.new()
	_detail_action_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_detail_action_btn.custom_minimum_size = Vector2(160, 46)
	_detail_action_btn.add_theme_font_size_override("font_size", 14)
	_detail_action_btn.pressed.connect(func(): _handle_mod_action(active_detail_mod, is_offline_installed))
	act_hb.add_child(_detail_action_btn)

	var hub_id := str(m.get("id", ""))
	var installed_rec := MOD_IMPORTER_SCRIPT.find_installed_by_hub_id(hub_id)
	var local_mod_id := str(m.get("local_mod_id", installed_rec.get("id", "")))
	if not local_mod_id.is_empty():
		var btn_del := Button.new()
		btn_del.name = "BtnDetailDeleteMod"
		btn_del.text = Loc.rf("УДАЛИТЬ")
		btn_del.custom_minimum_size = Vector2(138, 46)
		btn_del.add_theme_font_override("font", RixofUI.ui_bold_font())
		btn_del.add_theme_font_size_override("font_size", 13)
		RixofUI.style_danger_button(btn_del, 12, 16, 8)
		var mod_title := str(m.get("title", local_mod_id))
		btn_del.pressed.connect(func():
			_ask_confirm_delete(local_mod_id, mod_title, true)
		)
		act_hb.add_child(btn_del)

	_refresh_detail_action_state()

	# Description Card
	var desc_txt := str(m.get("description", m.get("short_description", ""))).strip_edges()
	if not desc_txt.is_empty():
		var d_panel := PanelContainer.new()
		d_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.96), 14, 18, 18, 14, 14))
		var dl := Label.new()
		dl.text = desc_txt
		dl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		dl.add_theme_font_size_override("font_size", 14)
		dl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
		d_panel.add_child(dl)
		detail_content_vbox.add_child(d_panel)

	# Metric Stat Tiles for Authentic Vehicle Specs
	var ts: Dictionary = m.get("tech_specs", {}) if m.get("tech_specs") is Dictionary else {}
	var player_specs: Array = []
	if int(ts.get("total_mass_kg", 0)) > 0:
		player_specs.append([Loc.rf("Масса"), Loc.rf("%d кг") % int(ts["total_mass_kg"])])
	if not str(ts.get("engine_type", "")).is_empty():
		player_specs.append([Loc.rf("Двигатель"), str(ts["engine_type"])])
	if not str(ts.get("drivetrain", "")).is_empty():
		player_specs.append([Loc.rf("Привод"), str(ts["drivetrain"])])
	if int(ts.get("wheel_count", 0)) > 0:
		player_specs.append([Loc.rf("Колёса / оси"), "%d / %d" % [int(ts["wheel_count"]), maxi(1, int(ts.get("axle_count", 0)))]])
	if int(ts.get("gears", 0)) > 0:
		player_specs.append([Loc.rf("Передачи"), str(int(ts["gears"]))])
	if float(ts.get("torque_nm", 0.0)) > 0.0:
		player_specs.append([Loc.rf("Крутящий момент"), Loc.rf("%.0f Н·м") % float(ts["torque_nm"])])
	if int(ts.get("est_top_speed_kmh", 0)) > 0:
		player_specs.append([Loc.rf("Расч. скорость"), Loc.rf("~%d км/ч") % int(ts["est_top_speed_kmh"])])

	if not player_specs.is_empty():
		detail_content_vbox.add_child(RixofUI.make_section_header(Loc.rf("ХАРАКТЕРИСТИКИ"), 4))
		var sg := GridContainer.new()
		sg.columns = 4 if is_wide else 2
		sg.add_theme_constant_override("h_separation", 10)
		sg.add_theme_constant_override("v_separation", 10)
		detail_content_vbox.add_child(sg)
		for row in player_specs:
			var tile := PanelContainer.new()
			tile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			tile.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.98), 12, 14, 14, 10, 10))
			var rvb := VBoxContainer.new()
			rvb.add_theme_constant_override("separation", 3)
			var rl := Label.new()
			rl.text = str(row[0]).to_upper()
			rl.add_theme_font_override("font", RixofUI.ui_bold_font())
			rl.add_theme_font_size_override("font_size", 10)
			rl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
			var rv := Label.new()
			rv.text = str(row[1])
			rv.add_theme_font_override("font", RixofUI.mono_bold_font())
			rv.add_theme_font_size_override("font_size", 15)
			rv.add_theme_color_override("font_color", RixofUI.COL_TEXT)
			rvb.add_child(rl)
			rvb.add_child(rv)
			tile.add_child(rvb)
			sg.add_child(tile)

	# Configurations List with Rounded Clipped Thumbnails
	var cfgs: Array = m.get("configurations", [])
	if not cfgs.is_empty():
		detail_content_vbox.add_child(RixofUI.make_section_header(Loc.rf("ДОСТУПНЫЕ КОНФИГУРАЦИИ (%d)") % cfgs.size(), 4))
		var cfg_grid := GridContainer.new()
		cfg_grid.columns = 2 if is_wide else 1
		cfg_grid.add_theme_constant_override("h_separation", 10)
		cfg_grid.add_theme_constant_override("v_separation", 10)
		detail_content_vbox.add_child(cfg_grid)
		for cfg in cfgs:
			if cfg is Dictionary:
				var c_card := PanelContainer.new()
				c_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				c_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.98), 12, 10, 14, 10, 10))
				var rhb := HBoxContainer.new()
				rhb.add_theme_constant_override("separation", 12)
				c_card.add_child(rhb)

				var tr_clip := PanelContainer.new()
				tr_clip.clip_children = CanvasItem.CLIP_CHILDREN_AND_DRAW
				tr_clip.custom_minimum_size = Vector2(84, 50)
				tr_clip.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_GRAPHITE, 8, 0, 0, 0, 0))
				var tr := TextureRect.new()
				tr.set_anchors_preset(Control.PRESET_FULL_RECT)
				tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
				tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
				tr_clip.add_child(tr)
				rhb.add_child(tr_clip)
				_load_config_thumbnail(tr, cfg, m)

				var c_vb := VBoxContainer.new()
				c_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				c_vb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
				c_vb.add_theme_constant_override("separation", 2)
				rhb.add_child(c_vb)

				var c_title := Label.new()
				c_title.text = str(cfg.get("name", cfg.get("truck_file", "")))
				c_title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
				c_title.add_theme_font_override("font", RixofUI.ui_bold_font())
				c_title.add_theme_font_size_override("font_size", 14)
				c_title.add_theme_color_override("font_color", RixofUI.COL_TEXT)
				c_vb.add_child(c_title)

				var sub_parts: Array[String] = []
				if int(cfg.get("mass_kg", 0)) > 0:
					sub_parts.append(Loc.rf("%d кг") % int(cfg["mass_kg"]))
				if not str(cfg.get("engine_type", "")).is_empty():
					sub_parts.append(str(cfg["engine_type"]))
				if not str(cfg.get("drivetrain", "")).is_empty():
					sub_parts.append(str(cfg["drivetrain"]))
				if not sub_parts.is_empty():
					var c_sub := Label.new()
					c_sub.text = " · ".join(sub_parts)
					c_sub.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
					c_sub.add_theme_font_size_override("font_size", 12)
					c_sub.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
					c_vb.add_child(c_sub)

				cfg_grid.add_child(c_card)

	# Collapsible Technical Engine Parameters & License
	if int(ts.get("node_count", 0)) > 0 or int(ts.get("beam_count", 0)) > 0 or not str(m.get("license_notes", "")).is_empty():
		var tech_toggle := Button.new()
		tech_toggle.text = "▸  " + Loc.rf("Технические параметры движка и лицензия")
		tech_toggle.alignment = HORIZONTAL_ALIGNMENT_LEFT
		tech_toggle.custom_minimum_size = Vector2(0, 42)
		tech_toggle.add_theme_font_size_override("font_size", 13)
		RixofUI.style_button(tech_toggle, RixofUI.asphalt(0.96), RixofUI.COL_ASPHALT_HOVER, 12, 16, 8, false)
		detail_content_vbox.add_child(tech_toggle)

		var tech_box := PanelContainer.new()
		tech_box.visible = false
		tech_box.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.96), 12, 16, 16, 12, 12))
		var tech_lines: Array[String] = []
		if int(ts.get("node_count", 0)) > 0:
			tech_lines.append(Loc.rf("Физических узлов (nodes): %d") % int(ts["node_count"]))
		if int(ts.get("beam_count", 0)) > 0:
			tech_lines.append(Loc.rf("Физических балок (beams): %d") % int(ts["beam_count"]))
		if int(ts.get("command_count", 0)) > 0:
			tech_lines.append(Loc.rf("Дополнительных команд (commands/rotators): %d") % int(ts["command_count"]))
		if not str(m.get("archive_sha256", "")).is_empty():
			tech_lines.append("SHA-256: %s" % str(m["archive_sha256"]))
		if not str(m.get("license_notes", "")).is_empty():
			tech_lines.append(Loc.rf("\nЛицензионные уведомления:\n") + str(m["license_notes"]))
		var tech_lbl := Label.new()
		tech_lbl.text = "\n".join(tech_lines)
		tech_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		tech_lbl.add_theme_font_override("font", RixofUI.mono_font())
		tech_lbl.add_theme_font_size_override("font_size", 12)
		tech_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		tech_box.add_child(tech_lbl)
		detail_content_vbox.add_child(tech_box)

		tech_toggle.pressed.connect(func():
			tech_box.visible = not tech_box.visible
			tech_toggle.text = ("▾  " if tech_box.visible else "▸  ") + Loc.rf("Технические параметры движка и лицензия")
		)

func _refresh_detail_action_state() -> void:
	if _detail_action_btn == null or _detail_status_lbl == null or active_detail_mod.is_empty():
		return
	var hub_id := str(active_detail_mod.get("id", ""))
	var is_off := not str(active_detail_mod.get("local_mod_id", "")).is_empty() and str(active_detail_mod.get("download_url", "")).is_empty()
	_apply_card_state(hub_id, active_detail_mod, is_off, _detail_action_btn, _detail_status_lbl, _detail_progress_bar, null)
	var st := _resolve_mod_install_state(hub_id, active_detail_mod, is_off)
	_detail_action_btn.visible = (st != "installed")
	if st == "not_installed":
		var sz_txt := _fmt_bytes(int(active_detail_mod.get("archive_size", 0)))
		_detail_status_lbl.text = (Loc.t("Ready to install · %s", "Готово к установке · %s") % sz_txt) if not sz_txt.is_empty() else Loc.t("Ready to install", "Готово к установке")
		_detail_status_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)

func _on_download_task_updated(hub_id: String, _ts: Dictionary) -> void:
	_refresh_downloads_badge()
	if _card_action_btns.has(hub_id) and _card_status_lbls.has(hub_id):
		var btn: Button = _card_action_btns[hub_id]
		var lbl: Label = _card_status_lbls[hub_id]
		var prog: ProgressBar = _card_prog_bars.get(hub_id, null)
		var badge: PanelContainer = _card_state_badges.get(hub_id, null)
		if is_instance_valid(btn) and is_instance_valid(lbl):
			var found := _find_catalog_item(hub_id)
			_apply_card_state(hub_id, found, current_tab == "installed", btn, lbl, prog, badge)
	if detail_view_root != null and detail_view_root.visible and str(active_detail_mod.get("id", "")) == hub_id:
		_refresh_detail_action_state()

func _on_download_mod_installed(hub_id: String, _local_id: String, _res: Dictionary) -> void:
	available_updates.erase(hub_id)
	_update_updates_tab_badge()
	_refresh_downloads_badge()
	refresh_installed_view()

func _on_connectivity_changed(online: bool, msg: String) -> void:
	if not visible:
		return
	if not online and current_tab == "catalog":
		status_banner.visible = true
		status_banner_lbl.text = Loc.rf("Офлайн-режим: ") + msg
	elif online:
		status_banner.visible = false

func _refresh_downloads_badge() -> void:
	if btn_downloads_hdr == null or dl_mgr == null:
		return
	var act := dl_mgr.get_active_count()
	btn_downloads_hdr.text = (Loc.rf("ЗАГРУЗКИ (%d)") % act) if act > 0 else Loc.rf("ЗАГРУЗКИ")
	if act > 0:
		RixofUI.style_accent_button(btn_downloads_hdr, 12, 14, 8)
	else:
		RixofUI.style_button(btn_downloads_hdr, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 12, 14, 8, false)

func _update_all_card_states() -> void:
	for hid in _card_action_btns.keys():
		var btn: Button = _card_action_btns[hid]
		var lbl: Label = _card_status_lbls.get(hid, null)
		var prog: ProgressBar = _card_prog_bars.get(hid, null)
		var badge: PanelContainer = _card_state_badges.get(hid, null)
		if is_instance_valid(btn) and is_instance_valid(lbl):
			_apply_card_state(hid, _find_catalog_item(hid), current_tab == "installed", btn, lbl, prog, badge)

func _find_catalog_item(hub_id: String) -> Dictionary:
	for it in catalog_items:
		if str(it.get("id", "")) == hub_id:
			return it
	return active_detail_mod if str(active_detail_mod.get("id", "")) == hub_id else {"id": hub_id}

func _was_drag() -> bool:
	return scroll_accum_fn.is_valid() and float(scroll_accum_fn.call()) >= 14.0

static func _fmt_bytes(b: int) -> String:
	if b <= 0:
		return ""
	if b < 1024:
		return Loc.rf("%d Б") % b
	if b < 1048576:
		return Loc.rf("%.1f КБ") % (float(b) / 1024.0)
	return Loc.rf("%.1f МБ") % (float(b) / 1048576.0)

func _load_config_thumbnail(target: TextureRect, cfg: Dictionary, mod: Dictionary) -> void:
	if client == null or not is_instance_valid(target):
		return
	var local := str(cfg.get("local_preview", ""))
	if not local.is_empty():
		target.texture = client.load_local_texture(local)
	if target.texture != null:
		return
	var url := str(cfg.get("preview_url", ""))
	if not url.is_empty():
		client.fetch_image_async(url, func(tex: Texture2D):
			if not is_instance_valid(target):
				return
			if tex != null and tex != client.get_placeholder_texture():
				target.texture = tex
			else:
				_load_config_thumbnail(target, {}, mod)
		)
		return
	target.texture = client.load_local_texture(str(mod.get("local_preview", "")))
	if target.texture == null:
		var cover := str(mod.get("thumbnail_url", ""))
		if cover.is_empty():
			cover = str(mod.get("primary_image_url", ""))
		client.fetch_image_async(cover, func(tex: Texture2D):
			if is_instance_valid(target):
				target.texture = tex
		)

func refresh_theme() -> void:
	add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.96), 20, 22, 22, 18, 16))
	if _eyebrow_lbl != null:
		_eyebrow_lbl.add_theme_color_override("font_color", RixofUI.COL_ACCENT)
	if _title_lbl != null:
		_title_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	if _tabs_capsule != null:
		_tabs_capsule.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.98), 13, 4, 4, 4, 4))
	_style_tab_buttons()
	_refresh_downloads_badge()
	if btn_more_menu != null:
		RixofUI.style_button(btn_more_menu, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 12, 8, 6, false)
	if _btn_back != null:
		RixofUI.style_button(_btn_back, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 12, 14, 8, false)
	if dev_popup != null:
		dev_popup.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.99), 16, 18, 18, 16, 16))
	if status_banner != null:
		status_banner.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.96), 12, 16, 16, 10, 10))
	if status_retry_btn != null:
		RixofUI.style_accent_button(status_retry_btn, 10, 14, 6)
	if _sub_bar != null:
		_sub_bar.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.94), 12, 16, 14, 10, 10))
	if sort_option != null:
		RixofUI.style_option_button(sort_option, 12)
	if search_input != null:
		RixofUI.style_input(search_input)
	if _btn_search != null:
		RixofUI.style_button(_btn_search, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 12, 14, 8, false)
	for cb in [_cat_prev_btn, _cat_next_btn]:
		if cb != null:
			RixofUI.style_button(cb, RixofUI.asphalt(0.96), RixofUI.COL_ASPHALT_HOVER, 10, 4, 2, false)
	if load_more_btn != null:
		RixofUI.style_button(load_more_btn, RixofUI.card(0.98), RixofUI.COL_ASPHALT_HOVER, 12, 18, 10, false)
	if _imp_card != null:
		_imp_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.98), 18, 32, 32, 28, 28))
	if btn_import_zip != null:
		RixofUI.style_accent_button(btn_import_zip, 12, 24, 10)
	if import_progress_box != null:
		import_progress_box.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.96), 12, 16, 16, 12, 12))
	if _imp_icon_ctrl != null:
		_imp_icon_ctrl.queue_redraw()
	for ch_p in _imp_chips:
		if is_instance_valid(ch_p):
			ch_p.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.98), 8, 10, 10, 4, 4))
	if _confirm_card != null:
		_confirm_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.99), 18, 24, 24, 20, 20))
	_refresh_mirror_selector_ui()
	set_developer_mode(dev_mode_enabled)
	_rebuild_category_pills()
	RixofUI.refresh_section_headers(self)
	if detail_view_root != null and detail_view_root.visible and not active_detail_mod.is_empty():
		var is_off := not str(active_detail_mod.get("local_mod_id", "")).is_empty() and str(active_detail_mod.get("download_url", "")).is_empty()
		_render_detail_content(active_detail_mod, is_off, false)
	elif visible:
		if current_tab == "catalog" and not catalog_items.is_empty():
			var items_copy := catalog_items.duplicate(false)
			_clear_grid()
			for it in items_copy:
				if it is Dictionary:
					_append_mod_card(it, false)
		elif current_tab == "installed":
			_render_installed_tab()
		elif current_tab == "updates":
			_render_updates_tab()

func refresh_localization() -> void:
	Loc.apply_tree(self)
	_rebuild_category_pills()
	_refresh_downloads_badge()
	_update_all_card_states()
	if detail_view_root != null and detail_view_root.visible:
		_refresh_detail_action_state()
