extends PanelContainer
class_name ModHubUI

# Full native Godot Mod Hub UI matching Rixof dark-graphite + orange visual language.
# 4 sections: Catalog | Installed | Updates | Import ZIP (no Dev Mode required!).
# Adaptive for landscape mobile (Android) & large desktop monitors; supports touch drag scroll,
# mouse, keyboard, and gamepad navigation. Full offline capability for installed mods.

signal back_requested
signal manual_import_requested(zip_path: String)
signal scan_inbox_requested
signal delete_mod_requested(local_mod_id: String)
signal open_downloads_requested
signal developer_mode_toggled(enabled: bool)

const MOD_IMPORTER_SCRIPT := preload("res://scripts/ModImporter.gd")

const COL_BG := Color(0.07, 0.09, 0.12, 0.96)
const COL_CARD := Color(0.11, 0.14, 0.20, 0.95)
const COL_CARD_SUB := Color(0.09, 0.11, 0.16, 0.95)
const COL_BORDER := Color(0.26, 0.32, 0.42, 0.78)
const COL_ACCENT := Color(0.92, 0.40, 0.12, 0.96)
const COL_ACCENT_H := Color(1.0, 0.49, 0.19, 1.0)
const COL_NEUTRAL := Color(0.16, 0.19, 0.25, 0.94)
const COL_NEUTRAL_H := Color(0.23, 0.28, 0.36, 0.98)
const COL_TEXT := Color(0.96, 0.98, 1.0)
const COL_MUTED := Color(0.72, 0.78, 0.87)
const COL_OK := Color(0.22, 0.68, 0.44, 0.95)
const COL_ERR := Color(0.78, 0.24, 0.24, 0.95)

var client: ModHubClient = null
var dl_mgr: ModDownloadManager = null
var scroll_accum_fn: Callable = Callable() # returns float drag delta to ignore accidental tap-on-drag

# Navigation state
var current_tab: String = "catalog" # catalog, installed, updates, import
var current_category: String = "all"
var current_sort: String = "popular"
var current_search: String = ""
var current_page: int = 1
var has_more_pages: bool = false
var is_loading_catalog: bool = false
var categories_data: Array = []
var catalog_items: Array = []
var available_updates: Dictionary = {} # hub_id -> update dict
var active_detail_mod: Dictionary = {}

# Widgets exposed for Main.gd scrolling & testing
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
var btn_scan_inbox: Button = null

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
var import_lock_lbl: Label = null

# Delete confirmation modal
var _confirm_backdrop: ColorRect = null
var _confirm_msg_lbl: Label = null
var _confirm_mod_id: String = ""
var _confirm_close_detail: bool = false

# Card state widgets indexed by hub_id for real-time updates without rebuilding entire grid
var _card_action_btns: Dictionary = {} # hub_id -> Button
var _card_status_lbls: Dictionary = {} # hub_id -> Label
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
	# Background update badge check when online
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
		import_status_lbl.add_theme_color_override("font_color", Color(1.0, 0.50, 0.45) if is_error else Color(0.98, 0.62, 0.28))

func refresh_installed_view() -> void:
	_update_all_card_states()
	if current_tab == "installed":
		_render_installed_tab()
	elif current_tab == "updates":
		_render_updates_tab()
	if detail_view_root != null and detail_view_root.visible and not active_detail_mod.is_empty():
		_refresh_detail_action_state()

func switch_tab(tab_key: String) -> void:
	if tab_key == "import" and not dev_mode_enabled:
		if dev_popup != null:
			dev_popup.visible = true
		return
	if dev_popup != null:
		dev_popup.visible = false
	current_tab = tab_key
	_show_list_view()
	for k in tab_buttons.keys():
		var b: Button = tab_buttons[k]
		_style_btn(b, COL_ACCENT if k == tab_key else COL_NEUTRAL, COL_ACCENT_H if k == tab_key else COL_NEUTRAL_H, 9)

	catalog_controls_box.visible = (tab_key == "catalog")
	import_view_box.visible = (tab_key == "import")
	main_scroll.visible = (tab_key != "import")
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

func set_developer_mode(enabled: bool) -> void:
	dev_mode_enabled = enabled
	if btn_dev_toggle != null:
		btn_dev_toggle.text = Loc.rf("РЕЖИМ РАЗРАБОТЧИКА: ВКЛ") if enabled else Loc.rf("РЕЖИМ РАЗРАБОТЧИКА: ВЫКЛ")
		_style_btn(btn_dev_toggle, COL_OK if enabled else COL_NEUTRAL, COL_OK.lightened(0.1) if enabled else COL_NEUTRAL_H, 9)
	if tab_buttons.has("import"):
		var tb: Button = tab_buttons["import"]
		tb.disabled = not enabled
		tb.modulate = Color(1, 1, 1, 1.0) if enabled else Color(0.60, 0.65, 0.72, 0.55)
	if btn_import_zip != null:
		btn_import_zip.disabled = not enabled
	if btn_scan_inbox != null:
		btn_scan_inbox.disabled = not enabled
	if import_lock_lbl != null:
		import_lock_lbl.visible = not enabled
	if not enabled and current_tab == "import":
		switch_tab("catalog")

func _refresh_mirror_selector_ui() -> void:
	if btn_mirror_mode != null and client != null:
		btn_mirror_mode.text = client.get_mirror_mode_label()
		var is_auto := (client.mirror_mode == "auto")
		_style_btn(btn_mirror_mode, COL_ACCENT if is_auto else COL_NEUTRAL, COL_ACCENT_H if is_auto else COL_NEUTRAL_H, 9)
	if mirror_hint_lbl != null and client != null:
		var has_kz := client.has_active_secondary_mirror()
		if has_kz:
			mirror_hint_lbl.text = Loc.rf("Доступно зеркало Yandex Cloud KZ. При обрыве связи скачивание автоматически продолжится с резервного сервера.")
		else:
			mirror_hint_lbl.text = Loc.rf("При обрыве связи клиент автоматически докачивает файл и переключается на резервное зеркало, как только оно активно на сервере.")

func _apply_safe_area_margins() -> void:
	var left := 24.0
	var right := 24.0
	var top := 18.0
	var bottom := 18.0
	var vp := get_viewport()
	if vp != null:
		var win_sz := DisplayServer.window_get_size()
		var safe := DisplayServer.get_display_safe_area()
		var vp_sz := vp.get_visible_rect().size
		if win_sz.x > 0 and win_sz.y > 0 and safe.size.x > 0 and safe.size.y > 0:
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
	_apply_panel_style(self, COL_BG, COL_BORDER, 16, 20, 16, 2)

	var root_vb := VBoxContainer.new()
	root_vb.add_theme_constant_override("separation", 12)
	add_child(root_vb)

	# --- Header Row ---
	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 10)
	root_vb.add_child(hdr)

	var accent_bar := ColorRect.new()
	accent_bar.custom_minimum_size = Vector2(5, 32)
	accent_bar.color = COL_ACCENT
	hdr.add_child(accent_bar)

	var title_lbl := Label.new()
	title_lbl.text = "MOD HUB"
	title_lbl.add_theme_font_size_override("font_size", 22)
	title_lbl.add_theme_color_override("font_color", COL_TEXT)
	hdr.add_child(title_lbl)

	# 4 main section tabs
	var tabs_hb := HBoxContainer.new()
	tabs_hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tabs_hb.add_theme_constant_override("separation", 8)
	hdr.add_child(tabs_hb)

	for spec in [
		["catalog", Loc.rf("КАТАЛОГ")],
		["installed", Loc.rf("УСТАНОВЛЕННЫЕ")],
		["updates", Loc.rf("ОБНОВЛЕНИЯ")],
		["import", Loc.rf("ИМПОРТ ZIP")],
	]:
		var tb := Button.new()
		tb.name = "BtnModHubTab_" + str(spec[0])
		tb.text = str(spec[1])
		tb.custom_minimum_size = Vector2(118, 42)
		tb.add_theme_font_size_override("font_size", 14)
		_style_btn(tb, COL_ACCENT if spec[0] == "catalog" else COL_NEUTRAL, COL_ACCENT_H if spec[0] == "catalog" else COL_NEUTRAL_H, 9)
		tb.pressed.connect(switch_tab.bind(str(spec[0])))
		tabs_hb.add_child(tb)
		tab_buttons[str(spec[0])] = tb

	btn_downloads_hdr = Button.new()
	btn_downloads_hdr.name = "BtnModHubDownloads"
	btn_downloads_hdr.text = Loc.rf("ЗАГРУЗКИ")
	btn_downloads_hdr.custom_minimum_size = Vector2(106, 42)
	btn_downloads_hdr.add_theme_font_size_override("font_size", 13)
	_style_btn(btn_downloads_hdr, COL_NEUTRAL, COL_NEUTRAL_H, 9)
	btn_downloads_hdr.pressed.connect(func(): open_downloads_requested.emit())
	hdr.add_child(btn_downloads_hdr)

	btn_more_menu = Button.new()
	btn_more_menu.name = "BtnModsMore"
	btn_more_menu.text = "⋮"
	btn_more_menu.tooltip_text = Loc.rf("Настройки Mod Hub")
	btn_more_menu.custom_minimum_size = Vector2(44, 42)
	btn_more_menu.add_theme_font_size_override("font_size", 20)
	_style_btn(btn_more_menu, COL_NEUTRAL, COL_NEUTRAL_H, 9)
	btn_more_menu.pressed.connect(func():
		if dev_popup != null:
			dev_popup.visible = not dev_popup.visible
			if dev_popup.visible:
				_refresh_mirror_selector_ui()
	)
	hdr.add_child(btn_more_menu)

	var btn_back := Button.new()
	btn_back.name = "BtnModsBack"
	btn_back.text = Loc.rf("НАЗАД")
	btn_back.custom_minimum_size = Vector2(96, 42)
	btn_back.add_theme_font_size_override("font_size", 14)
	_style_btn(btn_back, COL_NEUTRAL, COL_NEUTRAL_H, 9)
	btn_back.pressed.connect(func():
		if dev_popup != null:
			dev_popup.visible = false
		if detail_view_root.visible:
			_show_list_view()
		else:
			back_requested.emit()
	)
	hdr.add_child(btn_back)

	# --- Mod Hub Settings Popup (Download Server / Region + Developer Mode, opened via ⋮ in header) ---
	dev_popup = PanelContainer.new()
	dev_popup.name = "ModsDevPopup"
	dev_popup.visible = false
	_apply_panel_style(dev_popup, Color(0.09, 0.12, 0.17, 0.98), COL_BORDER, 12, 16, 12, 1)
	root_vb.add_child(dev_popup)

	var popup_vb := VBoxContainer.new()
	popup_vb.add_theme_constant_override("separation", 12)
	dev_popup.add_child(popup_vb)

	# Row 1: Download Server / Region Selector (manual override + automatic failover)
	var srv_hb := HBoxContainer.new()
	srv_hb.add_theme_constant_override("separation", 14)
	popup_vb.add_child(srv_hb)

	var srv_info_vb := VBoxContainer.new()
	srv_info_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	srv_info_vb.add_theme_constant_override("separation", 3)
	srv_hb.add_child(srv_info_vb)

	var srv_title := Label.new()
	srv_title.text = Loc.rf("СЕРВЕР ЗАГРУЗКИ (РЕГИОН)")
	srv_title.add_theme_font_size_override("font_size", 13)
	srv_title.add_theme_color_override("font_color", COL_TEXT)
	srv_info_vb.add_child(srv_title)

	mirror_hint_lbl = Label.new()
	mirror_hint_lbl.name = "LblModsMirrorHint"
	mirror_hint_lbl.text = Loc.rf("При обрыве связи клиент автоматически докачивает файл с резервного зеркала (Yandex Cloud KZ / Европа).")
	mirror_hint_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	mirror_hint_lbl.add_theme_font_size_override("font_size", 12)
	mirror_hint_lbl.add_theme_color_override("font_color", COL_MUTED)
	srv_info_vb.add_child(mirror_hint_lbl)

	btn_mirror_mode = Button.new()
	btn_mirror_mode.name = "BtnModsMirrorMode"
	btn_mirror_mode.text = Loc.rf("АВТО (ПО РЕГИОНУ)")
	btn_mirror_mode.custom_minimum_size = Vector2(260, 42)
	btn_mirror_mode.add_theme_font_size_override("font_size", 13)
	_style_btn(btn_mirror_mode, COL_ACCENT, COL_ACCENT_H, 9)
	btn_mirror_mode.pressed.connect(func():
		if client != null:
			client.cycle_mirror_mode()
			_refresh_mirror_selector_ui()
	)
	srv_hb.add_child(btn_mirror_mode)

	var sep := ColorRect.new()
	sep.custom_minimum_size = Vector2(0, 1)
	sep.color = Color(0.26, 0.32, 0.42, 0.45)
	popup_vb.add_child(sep)

	# Row 2: Developer Mode
	var dev_hb := HBoxContainer.new()
	dev_hb.add_theme_constant_override("separation", 14)
	popup_vb.add_child(dev_hb)

	var dev_info := Label.new()
	dev_info.text = Loc.rf("Режим разработчика включает панель нагрузки во время игры и открывает ручной импорт .ZIP модификаций.")
	dev_info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	dev_info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	dev_info.add_theme_font_size_override("font_size", 13)
	dev_info.add_theme_color_override("font_color", COL_MUTED)
	dev_hb.add_child(dev_info)

	btn_dev_toggle = Button.new()
	btn_dev_toggle.name = "BtnModsDevToggle"
	btn_dev_toggle.text = Loc.rf("РЕЖИМ РАЗРАБОТЧИКА: ВЫКЛ")
	btn_dev_toggle.custom_minimum_size = Vector2(260, 42)
	btn_dev_toggle.add_theme_font_size_override("font_size", 13)
	_style_btn(btn_dev_toggle, COL_NEUTRAL, COL_NEUTRAL_H, 9)
	btn_dev_toggle.pressed.connect(func():
		developer_mode_toggled.emit(not dev_mode_enabled)
	)
	dev_hb.add_child(btn_dev_toggle)

	# --- List View Root ---
	list_view_root = VBoxContainer.new()
	list_view_root.size_flags_vertical = Control.SIZE_EXPAND_FILL
	list_view_root.add_theme_constant_override("separation", 10)
	root_vb.add_child(list_view_root)

	# Offline / Status notification banner
	status_banner = PanelContainer.new()
	status_banner.visible = false
	_apply_panel_style(status_banner, Color(0.11, 0.14, 0.19, 0.95), COL_BORDER, 10, 14, 10, 1)
	list_view_root.add_child(status_banner)

	var b_hb := HBoxContainer.new()
	b_hb.add_theme_constant_override("separation", 12)
	status_banner.add_child(b_hb)

	status_banner_lbl = Label.new()
	status_banner_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	status_banner_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status_banner_lbl.add_theme_font_size_override("font_size", 14)
	status_banner_lbl.add_theme_color_override("font_color", Color(1.0, 0.88, 0.76))
	b_hb.add_child(status_banner_lbl)

	status_retry_btn = Button.new()
	status_retry_btn.text = Loc.rf("ПРОВЕРИТЬ СОЕДИНЕНИЕ")
	status_retry_btn.custom_minimum_size = Vector2(190, 38)
	status_retry_btn.add_theme_font_size_override("font_size", 13)
	_style_btn(status_retry_btn, COL_ACCENT, COL_ACCENT_H, 8)
	status_retry_btn.pressed.connect(func():
		if current_tab == "updates":
			check_updates_now()
		else:
			load_catalog(true)
	)
	b_hb.add_child(status_retry_btn)

	# --- Catalog Filter Bar (Search + Sort + Dynamic Categories) ---
	catalog_controls_box = VBoxContainer.new()
	catalog_controls_box.add_theme_constant_override("separation", 8)
	list_view_root.add_child(catalog_controls_box)

	var filter_row := HBoxContainer.new()
	filter_row.add_theme_constant_override("separation", 8)
	catalog_controls_box.add_child(filter_row)

	search_input = LineEdit.new()
	search_input.name = "ModHubSearchInput"
	search_input.placeholder_text = Loc.rf("Поиск по названию и описанию...")
	search_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	search_input.custom_minimum_size = Vector2(200, 42)
	search_input.add_theme_font_size_override("font_size", 15)
	search_input.text_submitted.connect(func(txt: String):
		current_search = txt.strip_edges()
		load_catalog(true)
	)
	filter_row.add_child(search_input)

	var btn_search := Button.new()
	btn_search.text = Loc.rf("НАЙТИ")
	btn_search.custom_minimum_size = Vector2(96, 42)
	btn_search.add_theme_font_size_override("font_size", 14)
	_style_btn(btn_search, COL_ACCENT, COL_ACCENT_H, 8)
	btn_search.pressed.connect(func():
		current_search = search_input.text.strip_edges()
		load_catalog(true)
	)
	filter_row.add_child(btn_search)

	sort_option = OptionButton.new()
	sort_option.name = "ModHubSortOption"
	sort_option.custom_minimum_size = Vector2(180, 42)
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

	var cat_scroll := ScrollContainer.new()
	cat_scroll.custom_minimum_size = Vector2(0, 42)
	cat_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	catalog_controls_box.add_child(cat_scroll)

	cat_pills_hbox = HBoxContainer.new()
	cat_pills_hbox.add_theme_constant_override("separation", 6)
	cat_scroll.add_child(cat_pills_hbox)
	_rebuild_category_pills()

	# --- Main Scrollable Grid (Catalog / Installed / Updates) ---
	main_scroll = ScrollContainer.new()
	main_scroll.name = "ModHubMainScroll"
	main_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	main_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	list_view_root.add_child(main_scroll)

	var scroll_inner := VBoxContainer.new()
	scroll_inner.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll_inner.add_theme_constant_override("separation", 12)
	main_scroll.add_child(scroll_inner)

	empty_state_lbl = Label.new()
	empty_state_lbl.visible = false
	empty_state_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	empty_state_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	empty_state_lbl.custom_minimum_size = Vector2(0, 80)
	empty_state_lbl.add_theme_font_size_override("font_size", 16)
	empty_state_lbl.add_theme_color_override("font_color", COL_MUTED)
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
	load_more_btn.custom_minimum_size = Vector2(220, 46)
	load_more_btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	load_more_btn.add_theme_font_size_override("font_size", 15)
	_style_btn(load_more_btn, COL_NEUTRAL, COL_NEUTRAL_H, 10)
	load_more_btn.pressed.connect(func():
		if not is_loading_catalog and has_more_pages:
			current_page += 1
			load_catalog(false)
	)
	scroll_inner.add_child(load_more_btn)

	# --- Manual ZIP Import Section (available to ALL users without Dev Mode!) ---
	import_view_box = VBoxContainer.new()
	import_view_box.visible = false
	import_view_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	import_view_box.add_theme_constant_override("separation", 14)
	list_view_root.add_child(import_view_box)

	var imp_card := PanelContainer.new()
	_apply_panel_style(imp_card, COL_CARD, COL_BORDER, 14, 22, 18, 1)
	import_view_box.add_child(imp_card)

	var ivb := VBoxContainer.new()
	ivb.add_theme_constant_override("separation", 12)
	imp_card.add_child(ivb)

	var imp_t := Label.new()
	imp_t.text = Loc.rf("РУЧНОЙ ИМПОРТ .ZIP МОДИФИКАЦИИ")
	imp_t.add_theme_font_size_override("font_size", 18)
	imp_t.add_theme_color_override("font_color", COL_TEXT)
	ivb.add_child(imp_t)

	var imp_d := Label.new()
	imp_d.text = Loc.rf("Выберите архив формата Rigs of Rods (.zip) с устройства. Проверка безопасности архива, конвертация 3D-мешей и текстур выполняются автоматически — транспорт появится в гараже без перезапуска игры и будет доступен офлайн.")
	imp_d.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	imp_d.add_theme_font_size_override("font_size", 14)
	imp_d.add_theme_color_override("font_color", COL_MUTED)
	ivb.add_child(imp_d)

	import_lock_lbl = Label.new()
	import_lock_lbl.text = Loc.rf("Ручной импорт .ZIP заблокирован. Включите «Режим разработчика» в меню ⋮ в правом верхнем углу.")
	import_lock_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	import_lock_lbl.add_theme_font_size_override("font_size", 13)
	import_lock_lbl.add_theme_color_override("font_color", Color(1.0, 0.65, 0.35))
	import_lock_lbl.visible = not dev_mode_enabled
	ivb.add_child(import_lock_lbl)

	var imp_btns := HBoxContainer.new()
	imp_btns.add_theme_constant_override("separation", 12)
	ivb.add_child(imp_btns)

	btn_import_zip = Button.new()
	btn_import_zip.name = "BtnImportZip"
	btn_import_zip.text = Loc.rf("ВЫБРАТЬ .ZIP ФАЙЛ")
	btn_import_zip.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_import_zip.custom_minimum_size = Vector2(200, 52)
	btn_import_zip.add_theme_font_size_override("font_size", 15)
	_style_btn(btn_import_zip, COL_ACCENT, COL_ACCENT_H, 10)
	btn_import_zip.pressed.connect(_on_pick_zip_pressed)
	imp_btns.add_child(btn_import_zip)

	btn_scan_inbox = Button.new()
	btn_scan_inbox.name = "BtnScanInbox"
	btn_scan_inbox.text = Loc.rf("СКАНИРОВАТЬ INBOX")
	btn_scan_inbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_scan_inbox.custom_minimum_size = Vector2(200, 52)
	btn_scan_inbox.add_theme_font_size_override("font_size", 15)
	_style_btn(btn_scan_inbox, COL_NEUTRAL, COL_NEUTRAL_H, 10)
	btn_scan_inbox.pressed.connect(func(): scan_inbox_requested.emit())
	imp_btns.add_child(btn_scan_inbox)

	import_progress_box = PanelContainer.new()
	import_progress_box.visible = false
	_apply_panel_style(import_progress_box, COL_CARD_SUB, COL_BORDER, 10, 16, 12, 1)
	import_view_box.add_child(import_progress_box)

	var ip_vb := VBoxContainer.new()
	ip_vb.add_theme_constant_override("separation", 8)
	import_progress_box.add_child(ip_vb)

	import_status_lbl = Label.new()
	import_status_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	import_status_lbl.add_theme_font_size_override("font_size", 14)
	ip_vb.add_child(import_status_lbl)

	import_progress_bar = ProgressBar.new()
	import_progress_bar.custom_minimum_size = Vector2(0, 12)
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

	detail_content_vbox = VBoxContainer.new()
	detail_content_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	detail_content_vbox.add_theme_constant_override("separation", 14)
	detail_scroll.add_child(detail_content_vbox)

func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED and grid_container != null:
		grid_container.columns = _compute_columns()

func _compute_columns() -> int:
	var w := size.x if size.x > 100.0 else float(DisplayServer.window_get_size().x)
	if w >= 1180.0:
		return 3
	if w >= 660.0:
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
				manual_import_requested.emit(selected_paths[0])
	)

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
				categories_data = (res["data"] as Dictionary).get("items", [])
				_rebuild_category_pills()
		)

	var q := {
		"q": current_search,
		"category": current_category,
		"sort": current_sort,
		"page": current_page,
		"per_page": 18,
	}
	client.fetch_mods(q, func(res: Dictionary):
		is_loading_catalog = false
		if current_tab != "catalog":
			return
		if not bool(res.get("ok", false)):
			# Offline rule: NEVER show stale online catalog as downloadable when offline!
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
		has_more_pages = bool(data.get("has_more", false))
		for it in items:
			if it is Dictionary:
				catalog_items.append(it)
				_append_mod_card(it, false)

		empty_state_lbl.visible = catalog_items.is_empty()
		if catalog_items.is_empty():
			empty_state_lbl.text = Loc.rf("По вашему запросу модификаций пока не найдено.")
		load_more_btn.visible = has_more_pages
	)

func _rebuild_category_pills() -> void:
	if cat_pills_hbox == null:
		return
	for c in cat_pills_hbox.get_children():
		c.queue_free()

	var all_list: Array = [{"slug": "all", "name": Loc.rf("Все категории")}]
	for cat in categories_data:
		if cat is Dictionary:
			all_list.append(cat)

	for cat in all_list:
		var slug := str(cat.get("slug", "all"))
		var cname := Loc.tr_text(str(cat.get("name", slug)))
		var b := Button.new()
		b.text = cname
		b.custom_minimum_size = Vector2(0, 34)
		b.add_theme_font_size_override("font_size", 13)
		var active := (slug == current_category)
		_style_btn(b, COL_ACCENT if active else COL_NEUTRAL, COL_ACCENT_H if active else COL_NEUTRAL_H, 16)
		b.pressed.connect(func():
			current_category = slug
			_rebuild_category_pills()
			load_catalog(true)
		)
		cat_pills_hbox.add_child(b)

func _clear_grid() -> void:
	_card_action_btns.clear()
	_card_status_lbls.clear()
	if grid_container == null:
		return
	for c in grid_container.get_children():
		c.queue_free()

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
	_apply_panel_style(card, COL_CARD, COL_BORDER, 12, 12, 12, 1)

	var vb := VBoxContainer.new()
	vb.mouse_filter = Control.MOUSE_FILTER_PASS
	vb.add_theme_constant_override("separation", 8)
	card.add_child(vb)

	# Cover image (strictly clipped fixed-height frame — never overflows or overlaps adjacent cards!)
	var img_box := PanelContainer.new()
	img_box.name = "CardImageClip"
	img_box.clip_contents = true
	img_box.custom_minimum_size = Vector2(0, 146)
	img_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	img_box.mouse_filter = Control.MOUSE_FILTER_PASS
	_apply_panel_style(img_box, Color(0.07, 0.09, 0.13, 1.0), Color(0.20, 0.25, 0.34, 0.55), 8, 0, 0, 1)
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

	# Category + size + configs line
	var meta_parts: Array[String] = []
	if not cat_name.is_empty():
		meta_parts.append(cat_name)
	if arch_sz > 0:
		meta_parts.append(_fmt_bytes(arch_sz))
	if cfg_cnt > 0:
		meta_parts.append(Loc.rf("%d конф.") % cfg_cnt)

	var meta_lbl := Label.new()
	meta_lbl.text = "  •  ".join(meta_parts)
	meta_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	meta_lbl.add_theme_font_size_override("font_size", 11)
	meta_lbl.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
	vb.add_child(meta_lbl)

	var title_lbl := Label.new()
	title_lbl.text = title
	title_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	title_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title_lbl.add_theme_font_size_override("font_size", 16)
	title_lbl.add_theme_color_override("font_color", COL_TEXT)
	vb.add_child(title_lbl)

	var desc_lbl := Label.new()
	desc_lbl.text = short_d if not short_d.is_empty() else Loc.rf("Транспортная модификация Rigs of Rods")
	desc_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	desc_lbl.max_lines_visible = 2
	desc_lbl.custom_minimum_size = Vector2(0, 34)
	desc_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	desc_lbl.add_theme_font_size_override("font_size", 12)
	desc_lbl.add_theme_color_override("font_color", COL_MUTED)
	vb.add_child(desc_lbl)

	var bottom := HBoxContainer.new()
	bottom.add_theme_constant_override("separation", 8)
	vb.add_child(bottom)

	var st_lbl := Label.new()
	st_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	st_lbl.add_theme_font_size_override("font_size", 12)
	st_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bottom.add_child(st_lbl)

	var btn_open := Button.new()
	btn_open.text = Loc.rf("ПОДРОБНЕЕ")
	btn_open.mouse_filter = Control.MOUSE_FILTER_PASS
	btn_open.custom_minimum_size = Vector2(96, 36)
	btn_open.add_theme_font_size_override("font_size", 12)
	_style_btn(btn_open, COL_NEUTRAL, COL_NEUTRAL_H, 8)
	btn_open.pressed.connect(func():
		if _was_drag():
			return
		open_mod_detail(mod_data, is_offline_installed)
	)
	bottom.add_child(btn_open)

	var btn_act := Button.new()
	btn_act.mouse_filter = Control.MOUSE_FILTER_PASS
	btn_act.custom_minimum_size = Vector2(114, 36)
	btn_act.add_theme_font_size_override("font_size", 12)
	btn_act.pressed.connect(func():
		if _was_drag():
			return
		_handle_mod_action(mod_data, is_offline_installed)
	)
	bottom.add_child(btn_act)

	if not hub_id.is_empty():
		_card_action_btns[hub_id] = btn_act
		_card_status_lbls[hub_id] = st_lbl
	_apply_card_state(hub_id, mod_data, is_offline_installed, btn_act, st_lbl)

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

func _apply_card_state(hub_id: String, mod_data: Dictionary, is_offline_installed: bool, btn: Button, lbl: Label) -> void:
	var st := _resolve_mod_install_state(hub_id, mod_data, is_offline_installed)
	var ts: Dictionary = dl_mgr.get_task_state(hub_id) if (dl_mgr != null and not hub_id.is_empty()) else {}
	match st:
		"queued":
			lbl.text = Loc.rf("В очереди")
			lbl.add_theme_color_override("font_color", Color(0.95, 0.72, 0.30))
			btn.text = Loc.rf("ОТМЕНА")
			_style_btn(btn, COL_NEUTRAL, COL_NEUTRAL_H, 8)
		"downloading":
			var pct := int(round(float(ts.get("progress", 0.0)) * 100.0))
			var srv := str(ts.get("active_server", "")).strip_edges()
			if not srv.is_empty():
				var short_srv := "Yandex KZ" if srv.to_lower().find("yandex") != -1 else (Loc.rf("Европа") if srv.to_lower().find("европ") != -1 or srv.to_lower().find("europe") != -1 else srv)
				lbl.text = (Loc.rf("Скачивание %d%%") % pct) + " • " + short_srv
			else:
				lbl.text = Loc.rf("Скачивание %d%%") % pct
			lbl.add_theme_color_override("font_color", COL_ACCENT_H)
			btn.text = Loc.rf("ОТМЕНА")
			_style_btn(btn, COL_NEUTRAL, COL_NEUTRAL_H, 8)
		"verifying":
			lbl.text = Loc.rf("Проверка SHA-256...")
			lbl.add_theme_color_override("font_color", COL_ACCENT_H)
			btn.text = "..."
			_style_btn(btn, COL_NEUTRAL, COL_NEUTRAL_H, 8)
		"installing":
			lbl.text = Loc.rf("Установка...")
			lbl.add_theme_color_override("font_color", COL_ACCENT_H)
			btn.text = "..."
			_style_btn(btn, COL_NEUTRAL, COL_NEUTRAL_H, 8)
		"installed":
			lbl.text = Loc.rf("Установлено")
			lbl.add_theme_color_override("font_color", Color(0.36, 0.85, 0.58))
			if is_offline_installed:
				btn.visible = true
				btn.disabled = false
				btn.text = Loc.rf("УДАЛИТЬ")
				_style_btn(btn, COL_ERR, COL_ERR.lightened(0.1), 8)
			else:
				btn.visible = true
				btn.disabled = true
				btn.text = Loc.rf("УСТАНОВЛЕНО")
				_style_btn(btn, Color(0.16, 0.42, 0.28, 0.72), Color(0.16, 0.42, 0.28, 0.72), 8)
		"update_available":
			lbl.text = Loc.rf("Доступно обновление")
			lbl.add_theme_color_override("font_color", Color(1.0, 0.65, 0.20))
			btn.visible = true
			btn.disabled = false
			btn.text = Loc.rf("ОБНОВИТЬ")
			_style_btn(btn, COL_ACCENT, COL_ACCENT_H, 8)
		"error":
			lbl.text = Loc.rf("Ошибка")
			lbl.add_theme_color_override("font_color", Color(1.0, 0.45, 0.45))
			btn.visible = true
			btn.disabled = false
			btn.text = Loc.rf("ПОВТОРИТЬ")
			_style_btn(btn, COL_ERR, COL_ERR.lightened(0.1), 8)
		_:
			lbl.text = Loc.rf("Доступно")
			lbl.add_theme_color_override("font_color", COL_MUTED)
			btn.visible = true
			btn.disabled = false
			btn.text = Loc.rf("УСТАНОВИТЬ")
			_style_btn(btn, COL_ACCENT, COL_ACCENT_H, 8)

func _ensure_confirm_dialog() -> void:
	if _confirm_backdrop != null:
		return
	_confirm_backdrop = ColorRect.new()
	_confirm_backdrop.name = "ModDeleteConfirmBackdrop"
	_confirm_backdrop.visible = false
	_confirm_backdrop.color = Color(0.02, 0.03, 0.05, 0.76)
	_confirm_backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	_confirm_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_confirm_backdrop)

	var p := PanelContainer.new()
	p.set_anchors_preset(Control.PRESET_CENTER)
	p.offset_left = -240.0; p.offset_right = 240.0
	p.offset_top = -105.0; p.offset_bottom = 105.0
	_apply_panel_style(p, Color(0.08, 0.11, 0.16, 0.98), COL_BORDER, 14, 22, 18, 1)
	_confirm_backdrop.add_child(p)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	p.add_child(vb)

	var t := Label.new()
	t.text = Loc.rf("УДАЛЕНИЕ МОДИФИКАЦИИ")
	t.add_theme_font_size_override("font_size", 17)
	t.add_theme_color_override("font_color", COL_TEXT)
	vb.add_child(t)

	_confirm_msg_lbl = Label.new()
	_confirm_msg_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_confirm_msg_lbl.add_theme_font_size_override("font_size", 14)
	_confirm_msg_lbl.add_theme_color_override("font_color", COL_MUTED)
	vb.add_child(_confirm_msg_lbl)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 12)
	hb.alignment = BoxContainer.ALIGNMENT_END
	vb.add_child(hb)

	var btn_cancel := Button.new()
	btn_cancel.text = Loc.rf("ОТМЕНА")
	btn_cancel.custom_minimum_size = Vector2(120, 42)
	btn_cancel.add_theme_font_size_override("font_size", 14)
	_style_btn(btn_cancel, COL_NEUTRAL, COL_NEUTRAL_H, 9)
	btn_cancel.pressed.connect(func():
		_confirm_backdrop.visible = false
		_confirm_mod_id = ""
	)
	hb.add_child(btn_cancel)

	var btn_ok := Button.new()
	btn_ok.name = "BtnConfirmDeleteMod"
	btn_ok.text = Loc.rf("УДАЛИТЬ")
	btn_ok.custom_minimum_size = Vector2(126, 42)
	btn_ok.add_theme_font_size_override("font_size", 14)
	_style_btn(btn_ok, COL_ERR, COL_ERR.lightened(0.12), 9)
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
			# Fetch full detail (including configurations & exact SHA-256) if not already loaded, then enqueue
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
func _render_installed_tab() -> void:
	_clear_grid()
	var installed := MOD_IMPORTER_SCRIPT.load_installed_mods()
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
	pass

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
# Full Mod Detail Page (Online & Offline)
# ----------------------------------------------------------------------------
func open_mod_detail(mod_data: Dictionary, is_offline_installed: bool) -> void:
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
		c.queue_free()

	var top_grid := HBoxContainer.new()
	top_grid.add_theme_constant_override("separation", 18)
	detail_content_vbox.add_child(top_grid)

	# Left: Big cover image + loading progress + thumbnails gallery
	var left_vb := VBoxContainer.new()
	left_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_vb.add_theme_constant_override("separation", 8)
	top_grid.add_child(left_vb)

	var big_box := PanelContainer.new()
	big_box.clip_contents = true
	big_box.custom_minimum_size = Vector2(320, 224)
	big_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_apply_panel_style(big_box, Color(0.07, 0.09, 0.13, 1.0), COL_BORDER, 10, 0, 0, 1)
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
	gal_status_lbl.add_theme_font_size_override("font_size", 12)
	gal_status_lbl.add_theme_color_override("font_color", COL_MUTED)
	gal_status_box.add_child(gal_status_lbl)

	var gal_prog := ProgressBar.new()
	gal_prog.custom_minimum_size = Vector2(0, 6)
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

		var gal := HBoxContainer.new()
		gal.add_theme_constant_override("separation", 8)
		left_vb.add_child(gal)
		for im in imgs:
			if im is Dictionary:
				var th_wrap := PanelContainer.new()
				th_wrap.clip_contents = true
				th_wrap.custom_minimum_size = Vector2(92, 54)
				_apply_panel_style(th_wrap, Color(0.08, 0.10, 0.14, 1.0), COL_BORDER, 6, 0, 0, 1)
				var th_btn := TextureButton.new()
				th_btn.set_anchors_preset(Control.PRESET_FULL_RECT)
				th_btn.custom_minimum_size = Vector2(92, 54)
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
		gal_prog.visible = false
		gal_status_lbl.text = Loc.rf("Дополнительных изображений нет") if not is_offline_installed else ""
		gal_status_box.visible = not gal_status_lbl.text.is_empty()

	# Right: Title, metadata, publisher/author/license, Install/Update/Delete buttons
	var right_vb := VBoxContainer.new()
	right_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_vb.add_theme_constant_override("separation", 8)
	top_grid.add_child(right_vb)

	var cat_l := Label.new()
	cat_l.text = "%s  •  v%s  •  %s" % [
		Loc.tr_text(str(m.get("category_name", m.get("category_slug", "")))).to_upper(),
		str(m.get("version", "1.0.0")),
		_fmt_bytes(int(m.get("archive_size", 0))),
	]
	cat_l.add_theme_font_size_override("font_size", 13)
	cat_l.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
	right_vb.add_child(cat_l)

	var t_lbl := Label.new()
	t_lbl.text = str(m.get("title", Loc.rf("Модификация")))
	t_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	t_lbl.add_theme_font_size_override("font_size", 24)
	t_lbl.add_theme_color_override("font_color", COL_TEXT)
	right_vb.add_child(t_lbl)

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
		meta_lines.append(Loc.rf("Опубликовано: %s%s") % [pub_at, (Loc.rf("  •  Обновлено: ") + upd_at) if not upd_at.is_empty() else ""])

	if not meta_lines.is_empty():
		var ml := Label.new()
		ml.text = "\n".join(meta_lines)
		ml.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		ml.add_theme_font_size_override("font_size", 13)
		ml.add_theme_color_override("font_color", COL_MUTED)
		right_vb.add_child(ml)

	_detail_status_lbl = Label.new()
	_detail_status_lbl.add_theme_font_size_override("font_size", 14)
	right_vb.add_child(_detail_status_lbl)

	_detail_progress_bar = ProgressBar.new()
	_detail_progress_bar.visible = false
	_detail_progress_bar.custom_minimum_size = Vector2(0, 10)
	_detail_progress_bar.max_value = 100.0
	_detail_progress_bar.show_percentage = false
	right_vb.add_child(_detail_progress_bar)

	var act_hb := HBoxContainer.new()
	act_hb.add_theme_constant_override("separation", 10)
	right_vb.add_child(act_hb)

	_detail_action_btn = Button.new()
	_detail_action_btn.custom_minimum_size = Vector2(180, 48)
	_detail_action_btn.add_theme_font_size_override("font_size", 15)
	_detail_action_btn.pressed.connect(func(): _handle_mod_action(active_detail_mod, is_offline_installed))
	act_hb.add_child(_detail_action_btn)

	# Delete button if installed (works online & offline) — ALWAYS asks confirmation first!
	var hub_id := str(m.get("id", ""))
	var installed_rec := MOD_IMPORTER_SCRIPT.find_installed_by_hub_id(hub_id)
	var local_mod_id := str(m.get("local_mod_id", installed_rec.get("id", "")))
	if not local_mod_id.is_empty():
		var btn_del := Button.new()
		btn_del.name = "BtnDetailDeleteMod"
		btn_del.text = Loc.rf("УДАЛИТЬ")
		btn_del.custom_minimum_size = Vector2(148, 48)
		btn_del.add_theme_font_size_override("font_size", 14)
		_style_btn(btn_del, COL_ERR, COL_ERR.lightened(0.1), 10)
		var mod_title := str(m.get("title", local_mod_id))
		btn_del.pressed.connect(func():
			_ask_confirm_delete(local_mod_id, mod_title, true)
		)
		act_hb.add_child(btn_del)

	_refresh_detail_action_state()

	# Description
	var desc_txt := str(m.get("description", m.get("short_description", ""))).strip_edges()
	if not desc_txt.is_empty():
		var d_panel := PanelContainer.new()
		_apply_panel_style(d_panel, COL_CARD_SUB, COL_BORDER, 10, 16, 12, 1)
		var dl := Label.new()
		dl.text = desc_txt
		dl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		dl.add_theme_font_size_override("font_size", 14)
		dl.add_theme_color_override("font_color", COL_TEXT)
		d_panel.add_child(dl)
		detail_content_vbox.add_child(d_panel)

	# Player-friendly specs (only authentic extracted values!)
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
		var sp_panel := PanelContainer.new()
		_apply_panel_style(sp_panel, COL_CARD_SUB, COL_BORDER, 10, 16, 12, 1)
		var sp_vb := VBoxContainer.new()
		sp_vb.add_theme_constant_override("separation", 8)
		sp_panel.add_child(sp_vb)
		var sh := Label.new()
		sh.text = Loc.rf("ХАРАКТЕРИСТИКИ")
		sh.add_theme_font_size_override("font_size", 13)
		sh.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
		sp_vb.add_child(sh)
		var sg := GridContainer.new()
		sg.columns = 3
		sg.add_theme_constant_override("h_separation", 18)
		sg.add_theme_constant_override("v_separation", 8)
		sp_vb.add_child(sg)
		for row in player_specs:
			var rvb := VBoxContainer.new()
			var rl := Label.new()
			rl.text = str(row[0])
			rl.add_theme_font_size_override("font_size", 11)
			rl.add_theme_color_override("font_color", COL_MUTED)
			var rv := Label.new()
			rv.text = str(row[1])
			rv.add_theme_font_size_override("font_size", 15)
			rv.add_theme_color_override("font_color", COL_TEXT)
			rvb.add_child(rl)
			rvb.add_child(rv)
			sg.add_child(rvb)
		detail_content_vbox.add_child(sp_panel)

	# Configurations list
	var cfgs: Array = m.get("configurations", [])
	if not cfgs.is_empty():
		var cp := PanelContainer.new()
		_apply_panel_style(cp, COL_CARD_SUB, COL_BORDER, 10, 16, 12, 1)
		var cvb := VBoxContainer.new()
		cvb.add_theme_constant_override("separation", 8)
		cp.add_child(cvb)
		var ch := Label.new()
		ch.text = Loc.rf("ДОСТУПНЫЕ КОНФИГУРАЦИИ (%d)") % cfgs.size()
		ch.add_theme_font_size_override("font_size", 13)
		ch.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
		cvb.add_child(ch)
		for cfg in cfgs:
			if cfg is Dictionary:
				var rhb := HBoxContainer.new()
				rhb.add_theme_constant_override("separation", 10)
				var tr := TextureRect.new()
				tr.custom_minimum_size = Vector2(72, 44)
				tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
				tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
				rhb.add_child(tr)
				_load_config_thumbnail(tr, cfg, m)
				var cl := Label.new()
				var sub_parts: Array[String] = []
				if int(cfg.get("mass_kg", 0)) > 0:
					sub_parts.append(Loc.rf("%d кг") % int(cfg["mass_kg"]))
				if not str(cfg.get("engine_type", "")).is_empty():
					sub_parts.append(str(cfg["engine_type"]))
				if not str(cfg.get("drivetrain", "")).is_empty():
					sub_parts.append(str(cfg["drivetrain"]))
				cl.text = "%s%s" % [str(cfg.get("name", cfg.get("truck_file", ""))), ("  •  " + " / ".join(sub_parts)) if not sub_parts.is_empty() else ""]
				cl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				cl.add_theme_font_size_override("font_size", 14)
				cl.add_theme_color_override("font_color", COL_TEXT)
				rhb.add_child(cl)
				cvb.add_child(rhb)
		detail_content_vbox.add_child(cp)

	# Collapsible Technical Engine Parameters section (so regular players aren't overwhelmed!)
	if int(ts.get("node_count", 0)) > 0 or int(ts.get("beam_count", 0)) > 0 or not str(m.get("license_notes", "")).is_empty():
		var tech_toggle := Button.new()
		tech_toggle.text = Loc.rf("▸ Технические параметры движка и лицензия")
		tech_toggle.alignment = HORIZONTAL_ALIGNMENT_LEFT
		tech_toggle.custom_minimum_size = Vector2(0, 40)
		_style_btn(tech_toggle, COL_NEUTRAL, COL_NEUTRAL_H, 8)
		detail_content_vbox.add_child(tech_toggle)

		var tech_box := PanelContainer.new()
		tech_box.visible = false
		_apply_panel_style(tech_box, COL_CARD_SUB, COL_BORDER, 8, 14, 10, 1)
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
		tech_lbl.add_theme_font_size_override("font_size", 12)
		tech_lbl.add_theme_color_override("font_color", COL_MUTED)
		tech_box.add_child(tech_lbl)
		detail_content_vbox.add_child(tech_box)

		tech_toggle.pressed.connect(func():
			tech_box.visible = not tech_box.visible
			tech_toggle.text = ("▾ " if tech_box.visible else "▸ ") + Loc.rf("Технические параметры движка и лицензия")
		)

func _refresh_detail_action_state() -> void:
	if _detail_action_btn == null or _detail_status_lbl == null or active_detail_mod.is_empty():
		return
	var hub_id := str(active_detail_mod.get("id", ""))
	var is_off := not str(active_detail_mod.get("local_mod_id", "")).is_empty() and str(active_detail_mod.get("download_url", "")).is_empty()
	_apply_card_state(hub_id, active_detail_mod, is_off, _detail_action_btn, _detail_status_lbl)
	# Never show a duplicate Delete button or a dead "Installed" button on Detail Page (single Delete button is separate!)
	var st := _resolve_mod_install_state(hub_id, active_detail_mod, is_off)
	_detail_action_btn.visible = (st != "installed")
	if _detail_progress_bar != null and dl_mgr != null and not hub_id.is_empty():
		var ts := dl_mgr.get_task_state(hub_id)
		var dst := str(ts.get("state", ""))
		_detail_progress_bar.visible = dst in ["downloading", "verifying", "installing"]
		_detail_progress_bar.value = float(ts.get("progress", 0.0)) * 100.0

func _on_download_task_updated(hub_id: String, _ts: Dictionary) -> void:
	_refresh_downloads_badge()
	if _card_action_btns.has(hub_id) and _card_status_lbls.has(hub_id):
		var btn: Button = _card_action_btns[hub_id]
		var lbl: Label = _card_status_lbls[hub_id]
		if is_instance_valid(btn) and is_instance_valid(lbl):
			var found := _find_catalog_item(hub_id)
			_apply_card_state(hub_id, found, current_tab == "installed", btn, lbl)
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
	_style_btn(btn_downloads_hdr, COL_ACCENT if act > 0 else COL_NEUTRAL, COL_ACCENT_H if act > 0 else COL_NEUTRAL_H, 9)

func _update_all_card_states() -> void:
	for hid in _card_action_btns.keys():
		var btn: Button = _card_action_btns[hid]
		var lbl: Label = _card_status_lbls.get(hid, null)
		if is_instance_valid(btn) and is_instance_valid(lbl):
			_apply_card_state(hid, _find_catalog_item(hid), current_tab == "installed", btn, lbl)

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

static func _apply_panel_style(p: PanelContainer, bg: Color, border: Color, rad: int, px: int, py: int, bw: int = 1) -> void:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(bw)
	sb.set_corner_radius_all(rad)
	sb.content_margin_left = px; sb.content_margin_right = px
	sb.content_margin_top = py; sb.content_margin_bottom = py
	p.add_theme_stylebox_override("panel", sb)

static func _style_btn(b: Button, bg: Color, hov: Color, rad: int = 8) -> void:
	for st_name in ["normal", "hover", "pressed", "focus"]:
		var sb := StyleBoxFlat.new()
		sb.bg_color = hov if (st_name == "hover" or st_name == "pressed") else bg
		sb.set_corner_radius_all(rad)
		sb.content_margin_left = 12; sb.content_margin_right = 12
		sb.content_margin_top = 6; sb.content_margin_bottom = 6
		if st_name == "focus":
			sb.border_color = Color(0.42, 0.48, 0.58, 0.85)
			sb.set_border_width_all(2)
		b.add_theme_stylebox_override(st_name, sb)
	b.add_theme_color_override("font_color", COL_TEXT)
	b.add_theme_color_override("font_hover_color", Color(1, 1, 1))
	b.add_theme_color_override("font_pressed_color", Color(1, 1, 1))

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

func refresh_localization() -> void:
	Loc.apply_tree(self)
	_rebuild_category_pills()
	_refresh_downloads_badge()
	_update_all_card_states()
	if detail_view_root != null and detail_view_root.visible:
		_refresh_detail_action_state()
