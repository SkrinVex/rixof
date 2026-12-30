extends PanelContainer
class_name MultiplayerUI

## Native Rixof Multiplayer Lobby + LAN (Wi-Fi Direct IP) + In-Game Room HUD & Chat.
## 100% unified RixofUI borderless matte palette (identical to Garage, Map Selector & ModHub):
## - Styled Room Cards with 16:9 Map Covers, LAN/Internet badges, password pills & player counts
## - Create Room with Internet / Wi-Fi LAN toggle, 16:9 Map Cover cards & 3D Spawn Point Cover cards
## - Dedicated LAN / Wi-Fi tab with UDP auto-discovery + manual Direct IP:port connection
## - Instant Connecting Overlay (zero frozen UI on join/create)
## - In-game Players Panel with Pause / On-Foot badges & LAN IP copy (map switching via Pause Menu!)

signal back_requested
signal nickname_changed(new_nick: String, explicit_save: bool)

const LAN_SERVER_SCRIPT := preload("res://scripts/LanMultiplayerServer.gd")
const COL_OK := Color(0.24, 0.78, 0.48, 0.96)

var mp_client: MultiplayerClient = null
var terrains: Array = []
var load_texture_fn: Callable = Callable()
var nickname_configured: bool = false

var current_tab: String = "rooms" # rooms | create | lan
var tab_buttons: Dictionary = {}

# Lobby widgets
var status_pill_lbl: Label = null
var nick_input: LineEdit = null
var nick_hint_lbl: Label = null
var code_input: LineEdit = null
var btn_join_code: Button = null
var btn_refresh: Button = null
var error_banner: PanelContainer = null
var error_banner_lbl: Label = null

var rooms_view: VBoxContainer = null
var rooms_scroll: ScrollContainer = null
var rooms_list_vbox: VBoxContainer = null
var empty_rooms_lbl: Label = null
var _online_rooms_cache: Array = []
var _lan_rooms_cache: Array = []
var _online_rooms_ok: bool = true
var _online_rooms_err: String = ""

# Create Room widgets (3-screen flow: Form -> Map Picker (searchable) -> Spawn Picker -> Form)
var create_view: VBoxContainer = null
var create_subscreen: String = "form" # form | map | spawn
var create_form_scroll: ScrollContainer = null
var create_map_picker: VBoxContainer = null
var create_map_scroll: ScrollContainer = null
var create_spawn_picker: VBoxContainer = null
var create_spawn_scroll: ScrollContainer = null
var _summary_thumb: TextureRect = null
var _summary_map_lbl: Label = null
var _summary_spawn_lbl: Label = null
var _summary_meta_lbl: Label = null
var _btn_choose_map: Button = null
var _btn_choose_spawn: Button = null
var _map_search_input: LineEdit = null
var _map_count_lbl: Label = null
var _spawn_picker_title: Label = null
var _map_search_query: String = ""
var room_name_input: LineEdit = null
var create_lan_mode: bool = false
var _mode_btn_net: Button = null
var _mode_btn_lan: Button = null
var _lan_ip_banner: PanelContainer = null
var _lan_ip_banner_lbl: Label = null
var map_cards_grid: GridContainer = null
var _map_card_panels: Array[PanelContainer] = []
var selected_map_idx: int = 0
var spawn_cards_section: VBoxContainer = null
var spawn_cards_grid: GridContainer = null
var _spawn_card_panels: Array[PanelContainer] = []
var selected_spawn_idx: int = 0
var _player_cnt_btns: Dictionary = {} # int -> Button
var selected_max_players: int = 5
var room_pass_input: LineEdit = null
var private_room_on: bool = false
var allow_local_mods_on: bool = true
var btn_toggle_private: Button = null
var btn_toggle_local_mods: Button = null
var btn_create_go: Button = null

# LAN / Wi-Fi Direct tab widgets
var lan_view: ScrollContainer = null
var lan_ip_input: LineEdit = null
var lan_pass_input: LineEdit = null
var btn_lan_connect: Button = null
var lan_rooms_vbox: VBoxContainer = null
var lan_empty_lbl: Label = null
var lan_my_ip_lbl: Label = null

# Modals & Connecting Overlay
var _nick_backdrop: ColorRect = null
var _nick_modal_input: LineEdit = null
var _nick_modal_err: Label = null
var _nick_modal_count: Label = null
var _nick_modal_ok: Button = null

var _pw_backdrop: ColorRect = null
var _pw_title_lbl: Label = null
var _pw_input: LineEdit = null
var _pw_target_code: String = ""
var _pw_target_lan_addr: String = ""

var _conn_backdrop: ColorRect = null
var _conn_msg_lbl: Label = null
var _conn_dots_accum: float = 0.0
var _conn_base_msg: String = ""

# In-game HUD overlay (Row 2 Top-Right — zero overlap with StatusPill/ActionPill/DamagePanel!)
var nametag_layer: Control = null
var ingame_bar: PanelContainer = null
var ingame_dot: ColorRect = null
var ingame_lan_badge: Label = null
var ingame_host_badge: Label = null
var ingame_info_lbl: Label = null
var ingame_ping_lbl: Label = null
var btn_copy_code: Button = null
var btn_players_toggle: Button = null
var btn_chat_toggle: Button = null
var btn_leave_room: Button = null
var players_panel: PanelContainer = null
var players_list_vbox: VBoxContainer = null
var chat_panel: PanelContainer = null
var chat_log: RichTextLabel = null
var chat_input: LineEdit = null
var btn_chat_send: Button = null
var _unread_chat: int = 0
var _filtering_nick: bool = false
var _loc_bindings: Array = []

func _lt(ctrl: Object, en: String, ru: String) -> void:
	if ctrl == null:
		return
	ctrl.set("text", Loc.t(en, ru))
	_loc_bindings.append([ctrl, "text", en, ru])

func _lph(ctrl: Object, en: String, ru: String) -> void:
	if ctrl == null:
		return
	ctrl.set("placeholder_text", Loc.t(en, ru))
	_loc_bindings.append([ctrl, "placeholder_text", en, ru])

func setup(p_client: MultiplayerClient, p_terrains: Array, p_load_tex: Callable = Callable()) -> void:
	mp_client = p_client
	terrains = p_terrains
	load_texture_fn = p_load_tex
	_build_lobby_ui()
	if mp_client != null:
		mp_client.rooms_loaded.connect(_on_rooms_loaded)
		mp_client.lan_rooms_updated.connect(_on_lan_rooms_updated)
		mp_client.server_status_changed.connect(_on_server_status_changed)
		mp_client.connecting_state_changed.connect(_on_connecting_state_changed)
		mp_client.room_error.connect(_on_room_error)
		mp_client.room_entered.connect(_on_room_entered)
		mp_client.room_left.connect(_on_room_left)
		mp_client.peers_changed.connect(_on_peers_changed)
		mp_client.chat_received.connect(_on_chat_received)
		mp_client.ping_updated.connect(_on_ping_updated)
		mp_client.connection_quality_changed.connect(_on_connection_quality_changed)

func set_terrains(p_terrains: Array) -> void:
	terrains = p_terrains
	_rebuild_map_cards()
	_rebuild_all_room_cards()

func set_nickname_configured(configured: bool) -> void:
	nickname_configured = configured

func on_opened() -> void:
	if nick_input != null and mp_client != null:
		_filtering_nick = true
		nick_input.text = mp_client.nickname
		_filtering_nick = false
		_update_toolbar_nick_hint()
	_hide_error()
	refresh_localization()
	if _pw_backdrop != null:
		_pw_backdrop.visible = false
	if _conn_backdrop != null:
		_conn_backdrop.visible = (mp_client != null and mp_client.is_connecting)
	_refresh_lan_ip_labels()
	_map_search_query = ""
	if _map_search_input != null:
		_map_search_input.text = ""
	_rebuild_map_cards()
	_set_create_subscreen("form")
	if mp_client != null:
		_lan_rooms_cache = mp_client.get_discovered_lan_rooms()
		_rebuild_lan_tab_rooms()
		mp_client.fetch_health()
		mp_client.fetch_rooms()
		if not nickname_configured or not mp_client.has_valid_nickname():
			_open_nickname_modal()

func get_active_scroll() -> ScrollContainer:
	if current_tab == "create":
		if create_subscreen == "map" and create_map_scroll != null:
			return create_map_scroll
		if create_subscreen == "spawn" and create_spawn_scroll != null:
			return create_spawn_scroll
		return create_form_scroll
	if current_tab == "lan":
		return lan_view
	return rooms_scroll

func _process(delta: float) -> void:
	if _conn_backdrop != null and _conn_backdrop.visible and _conn_msg_lbl != null:
		_conn_dots_accum += delta * 2.5
		var n := int(_conn_dots_accum) % 4
		_conn_msg_lbl.text = _conn_base_msg.trim_suffix("...") + ".".repeat(n)

func _load_tex(path: String) -> Texture2D:
	if path.is_empty():
		return null
	if load_texture_fn.is_valid():
		var t: Variant = load_texture_fn.call(path)
		if t is Texture2D:
			return t
	if ResourceLoader.exists(path):
		var r := ResourceLoader.load(path)
		if r is Texture2D:
			return r
	if FileAccess.file_exists(path):
		var img := Image.load_from_file(path)
		if img != null and not img.is_empty():
			return ImageTexture.create_from_image(img)
	return null

func _find_terrain_by_id(map_id: String) -> Dictionary:
	for t in terrains:
		if str(t.get("id", "")) == map_id:
			return t
	return {}

func _terrain_title(t: Dictionary) -> String:
	if Loc.is_ru():
		var nr := str(t.get("name_ru", "")).strip_edges()
		if not nr.is_empty():
			return nr
	return str(t.get("name", t.get("id", "Map")))

func _spawn_title(sp: Dictionary) -> String:
	if Loc.is_ru():
		var nr := str(sp.get("name_ru", "")).strip_edges()
		if not nr.is_empty():
			return nr
	return str(sp.get("name", Loc.t("Spawn", "Точка спавна")))

func build_ingame_hud(hud_root: Control) -> void:
	# 1. Dedicated 2D Nametag projection layer BEHIND all HUD buttons/pills
	nametag_layer = Control.new()
	nametag_layer.name = "MultiplayerNametagLayer"
	nametag_layer.set_anchors_preset(Control.PRESET_FULL_RECT)
	nametag_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud_root.add_child(nametag_layer)
	hud_root.move_child(nametag_layer, 0)
	if mp_client != null:
		mp_client.set_nametag_layer(nametag_layer)

	# 2. Compact Row-2 Top-Right Pill (native RixofUI borderless graphite)
	ingame_bar = PanelContainer.new()
	ingame_bar.name = "MultiplayerHUDPill"
	ingame_bar.visible = false
	ingame_bar.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	ingame_bar.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	ingame_bar.offset_top = 62.0
	ingame_bar.offset_bottom = 98.0
	ingame_bar.offset_right = 0.0
	ingame_bar.offset_left = -430.0
	ingame_bar.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.90), 12, 10, 10, 4, 4))
	hud_root.add_child(ingame_bar)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 7)
	hb.alignment = BoxContainer.ALIGNMENT_END
	ingame_bar.add_child(hb)

	ingame_dot = ColorRect.new()
	ingame_dot.custom_minimum_size = Vector2(9, 9)
	ingame_dot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	ingame_dot.color = COL_OK
	hb.add_child(ingame_dot)

	ingame_lan_badge = Label.new()
	ingame_lan_badge.text = "LAN"
	ingame_lan_badge.visible = false
	ingame_lan_badge.add_theme_font_override("font", RixofUI.mono_bold_font())
	ingame_lan_badge.add_theme_font_size_override("font_size", 11)
	ingame_lan_badge.add_theme_color_override("font_color", COL_OK)
	hb.add_child(ingame_lan_badge)

	ingame_host_badge = Label.new()
	ingame_host_badge.text = Loc.t("HOST", "ХОСТ")
	ingame_host_badge.visible = false
	ingame_host_badge.add_theme_font_override("font", RixofUI.ui_bold_font())
	ingame_host_badge.add_theme_font_size_override("font_size", 11)
	ingame_host_badge.add_theme_color_override("font_color", RixofUI.accent_text())
	hb.add_child(ingame_host_badge)

	ingame_info_lbl = Label.new()
	ingame_info_lbl.text = "RX-0000 • 1/5"
	ingame_info_lbl.add_theme_font_override("font", RixofUI.mono_bold_font())
	ingame_info_lbl.add_theme_font_size_override("font_size", 13)
	ingame_info_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	hb.add_child(ingame_info_lbl)

	ingame_ping_lbl = Label.new()
	ingame_ping_lbl.text = "-- ms"
	ingame_ping_lbl.add_theme_font_override("font", RixofUI.mono_bold_font())
	ingame_ping_lbl.add_theme_font_size_override("font_size", 12)
	ingame_ping_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	hb.add_child(ingame_ping_lbl)

	btn_copy_code = Button.new()
	btn_copy_code.text = Loc.t("CODE", "КОД")
	btn_copy_code.custom_minimum_size = Vector2(52, 28)
	btn_copy_code.focus_mode = Control.FOCUS_NONE
	btn_copy_code.add_theme_font_size_override("font_size", 12)
	RixofUI.style_button(btn_copy_code, RixofUI.asphalt(0.95), RixofUI.COL_ASPHALT_HOVER, 8, 8, 2, false)
	btn_copy_code.pressed.connect(_on_copy_code_pressed)
	hb.add_child(btn_copy_code)

	btn_players_toggle = Button.new()
	btn_players_toggle.name = "BtnMPPlayersPanel"
	btn_players_toggle.text = Loc.t("PLAYERS", "ИГРОКИ")
	btn_players_toggle.custom_minimum_size = Vector2(70, 28)
	btn_players_toggle.focus_mode = Control.FOCUS_NONE
	btn_players_toggle.add_theme_font_size_override("font_size", 12)
	RixofUI.style_button(btn_players_toggle, RixofUI.asphalt(0.95), RixofUI.COL_ASPHALT_HOVER, 8, 8, 2, false)
	btn_players_toggle.pressed.connect(toggle_players_panel)
	hb.add_child(btn_players_toggle)

	btn_chat_toggle = Button.new()
	btn_chat_toggle.text = Loc.t("CHAT", "ЧАТ")
	btn_chat_toggle.custom_minimum_size = Vector2(56, 28)
	btn_chat_toggle.focus_mode = Control.FOCUS_NONE
	btn_chat_toggle.add_theme_font_size_override("font_size", 12)
	RixofUI.style_button(btn_chat_toggle, RixofUI.asphalt(0.95), RixofUI.COL_ASPHALT_HOVER, 8, 8, 2, false)
	btn_chat_toggle.pressed.connect(toggle_chat)
	hb.add_child(btn_chat_toggle)

	btn_leave_room = Button.new()
	btn_leave_room.text = Loc.t("LEAVE", "ВЫЙТИ")
	btn_leave_room.custom_minimum_size = Vector2(64, 28)
	btn_leave_room.focus_mode = Control.FOCUS_NONE
	btn_leave_room.add_theme_font_size_override("font_size", 12)
	RixofUI.style_button(btn_leave_room, RixofUI.COL_RED, RixofUI.COL_RED.lightened(0.12), 8, 8, 2, false)
	btn_leave_room.pressed.connect(func():
		if mp_client != null:
			mp_client.leave_room(Loc.rf("Вы покинули комнату."))
	)
	hb.add_child(btn_leave_room)

	# 3. Chat Drawer
	chat_panel = PanelContainer.new()
	chat_panel.name = "MultiplayerChatPanel"
	chat_panel.visible = false
	chat_panel.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	chat_panel.offset_right = 0.0
	chat_panel.offset_left = -356.0
	chat_panel.offset_top = 106.0
	chat_panel.offset_bottom = 312.0
	chat_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.94), 14, 12, 12, 12, 12))
	hud_root.add_child(chat_panel)

	var cvb := VBoxContainer.new()
	cvb.add_theme_constant_override("separation", 8)
	chat_panel.add_child(cvb)

	chat_log = RichTextLabel.new()
	chat_log.bbcode_enabled = true
	chat_log.scroll_following = true
	chat_log.size_flags_vertical = Control.SIZE_EXPAND_FILL
	chat_log.add_theme_font_size_override("normal_font_size", 13)
	chat_log.add_theme_color_override("default_color", RixofUI.COL_TEXT)
	cvb.add_child(chat_log)

	var cin_hb := HBoxContainer.new()
	cin_hb.add_theme_constant_override("separation", 6)
	cvb.add_child(cin_hb)

	chat_input = LineEdit.new()
	chat_input.placeholder_text = Loc.t("Message...", "Сообщение...")
	chat_input.max_length = 200
	chat_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	chat_input.custom_minimum_size = Vector2(0, 36)
	RixofUI.style_input(chat_input)
	chat_input.text_submitted.connect(func(_t: String): _send_chat_from_input())
	cin_hb.add_child(chat_input)

	btn_chat_send = Button.new()
	btn_chat_send.text = Loc.t("SEND", "ОТПР.")
	btn_chat_send.custom_minimum_size = Vector2(72, 36)
	btn_chat_send.focus_mode = Control.FOCUS_NONE
	RixofUI.style_accent_button(btn_chat_send, 10, 10, 4)
	btn_chat_send.pressed.connect(_send_chat_from_input)
	cin_hb.add_child(btn_chat_send)

	# 4. Players Panel (clean roster + pause/walk status + LAN IP + host kick; map switching lives in Pause Menu!)
	players_panel = PanelContainer.new()
	players_panel.name = "MultiplayerPlayersPanel"
	players_panel.visible = false
	players_panel.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	players_panel.offset_right = 0.0
	players_panel.offset_left = -364.0
	players_panel.offset_top = 106.0
	players_panel.offset_bottom = 390.0
	players_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.95), 14, 14, 14, 12, 12))
	hud_root.add_child(players_panel)

	var p_scroll := ScrollContainer.new()
	p_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	p_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	players_panel.add_child(p_scroll)

	var p_root := VBoxContainer.new()
	p_root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	p_root.add_theme_constant_override("separation", 8)
	p_scroll.add_child(p_root)

	var p_hdr := Label.new()
	p_hdr.text = Loc.t("ROOM PLAYERS", "УЧАСТНИКИ КОМНАТЫ")
	p_hdr.add_theme_font_override("font", RixofUI.ui_bold_font())
	p_hdr.add_theme_font_size_override("font_size", 12)
	p_hdr.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	p_root.add_child(p_hdr)

	players_list_vbox = VBoxContainer.new()
	players_list_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	players_list_vbox.add_theme_constant_override("separation", 6)
	p_root.add_child(players_list_vbox)

func toggle_players_panel() -> void:
	if players_panel == null:
		return
	players_panel.visible = not players_panel.visible
	if players_panel.visible:
		if chat_panel != null and chat_panel.visible:
			toggle_chat()
		_rebuild_players_panel()
		RixofUI.style_accent_button(btn_players_toggle, 8, 8, 2)
	else:
		RixofUI.style_button(btn_players_toggle, RixofUI.asphalt(0.95), RixofUI.COL_ASPHALT_HOVER, 8, 8, 2, false)

func _make_badge_pill(txt: String, bg: Color, fg: Color, mono: bool = false) -> PanelContainer:
	var pill := PanelContainer.new()
	pill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	pill.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	pill.add_theme_stylebox_override("panel", RixofUI.box(bg, 7, 8, 8, 2, 2))
	var lbl := Label.new()
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lbl.text = txt
	lbl.add_theme_font_override("font", RixofUI.mono_bold_font() if mono else RixofUI.ui_bold_font())
	lbl.add_theme_font_size_override("font_size", 10)
	lbl.add_theme_color_override("font_color", fg)
	pill.add_child(lbl)
	return pill

func _rebuild_players_panel() -> void:
	if players_list_vbox == null or mp_client == null:
		return
	for c in players_list_vbox.get_children():
		c.queue_free()

	# If in LAN mode, show direct Wi-Fi IP banner so friends can connect anytime!
	if mp_client.is_lan_mode and not mp_client.lan_host_display_addr.is_empty():
		var lan_card := PanelContainer.new()
		lan_card.add_theme_stylebox_override("panel", RixofUI.box(Color(0.10, 0.24, 0.16, 0.92), 10, 10, 10, 7, 7))
		var lhb := HBoxContainer.new()
		lhb.add_theme_constant_override("separation", 8)
		lan_card.add_child(lhb)
		var llbl := Label.new()
		llbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		llbl.text = "Wi-Fi IP: %s" % mp_client.lan_host_display_addr
		llbl.add_theme_font_override("font", RixofUI.mono_bold_font())
		llbl.add_theme_font_size_override("font_size", 12)
		llbl.add_theme_color_override("font_color", Color(0.75, 1.0, 0.84))
		lhb.add_child(llbl)
		var bcp := Button.new()
		bcp.text = Loc.t("COPY", "КОПИР.")
		bcp.custom_minimum_size = Vector2(64, 26)
		bcp.focus_mode = Control.FOCUS_NONE
		bcp.add_theme_font_size_override("font_size", 11)
		RixofUI.style_button(bcp, RixofUI.asphalt(0.95), RixofUI.COL_ASPHALT_HOVER, 7, 8, 2, false)
		bcp.pressed.connect(func():
			DisplayServer.clipboard_set(mp_client.lan_host_display_addr)
			if mp_client.show_toast_fn.is_valid():
				mp_client.show_toast_fn.call(Loc.rf("LAN IP скопирован: %s") % mp_client.lan_host_display_addr)
		)
		lhb.add_child(bcp)
		players_list_vbox.add_child(lan_card)

	# Local player row
	var self_card := PanelContainer.new()
	self_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.96), 10, 10, 10, 8, 8))
	var shb := HBoxContainer.new()
	shb.add_theme_constant_override("separation", 6)
	self_card.add_child(shb)
	var slbl := Label.new()
	slbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slbl.text = "%s (%s)" % [mp_client.nickname, Loc.t("You", "Вы")]
	slbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	slbl.add_theme_font_size_override("font_size", 13)
	slbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	shb.add_child(slbl)
	if mp_client.is_host:
		shb.add_child(_make_badge_pill(Loc.t("HOST", "ХОСТ"), RixofUI.accent(0.22), RixofUI.accent_text()))
	if mp_client.local_paused:
		shb.add_child(_make_badge_pill(Loc.t("PAUSED", "В ПАУЗЕ"), Color(0.95, 0.65, 0.14, 0.22), Color(1.0, 0.80, 0.34)))
	players_list_vbox.add_child(self_card)

	# Remote peers
	var pids := mp_client.remote_peers.keys()
	pids.sort()
	for pid in pids:
		var rp: Dictionary = mp_client.remote_peers[pid]
		var card := PanelContainer.new()
		card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.96), 10, 10, 10, 8, 8))
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 8)
		card.add_child(hb)

		var cidx := int(rp.get("color_idx", 0)) % MultiplayerClient.PEER_COLORS.size()
		var dot := ColorRect.new()
		dot.custom_minimum_size = Vector2(8, 8)
		dot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		dot.color = MultiplayerClient.PEER_COLORS[cidx]
		hb.add_child(dot)

		var vb := VBoxContainer.new()
		vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		vb.add_theme_constant_override("separation", 3)
		hb.add_child(vb)

		var top_r := HBoxContainer.new()
		top_r.add_theme_constant_override("separation", 6)
		vb.add_child(top_r)

		var nlbl := Label.new()
		nlbl.text = str(rp.get("nickname", "Driver"))
		nlbl.add_theme_font_override("font", RixofUI.ui_bold_font())
		nlbl.add_theme_font_size_override("font_size", 13)
		nlbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
		top_r.add_child(nlbl)

		if bool(rp.get("is_host", false)):
			top_r.add_child(_make_badge_pill(Loc.t("HOST", "ХОСТ"), RixofUI.accent(0.22), RixofUI.accent_text()))
		if bool(rp.get("paused", false)):
			top_r.add_child(_make_badge_pill(Loc.t("PAUSED", "В ПАУЗЕ"), Color(0.95, 0.65, 0.14, 0.22), Color(1.0, 0.80, 0.34)))
		var wdict: Variant = rp.get("walk", {})
		if wdict is Dictionary and bool((wdict as Dictionary).get("on_foot", false)):
			top_r.add_child(_make_badge_pill(Loc.t("ON FOOT", "ПЕШКОМ"), Color(0.22, 0.72, 0.96, 0.20), Color(0.54, 0.86, 1.0)))

		var vdesc: Variant = rp.get("vehicle", {})
		var vname := str((vdesc as Dictionary).get("display_name", "—")) if vdesc is Dictionary else "—"
		var vlbl := Label.new()
		vlbl.text = vname
		vlbl.add_theme_font_size_override("font_size", 11)
		vlbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		vb.add_child(vlbl)

		if mp_client.is_host:
			var bkick := Button.new()
			bkick.text = Loc.t("KICK", "КИК")
			bkick.custom_minimum_size = Vector2(54, 28)
			bkick.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			bkick.focus_mode = Control.FOCUS_NONE
			bkick.add_theme_font_size_override("font_size", 11)
			RixofUI.style_button(bkick, RixofUI.COL_RED, RixofUI.COL_RED.lightened(0.12), 8, 8, 2, false)
			var target_id := int(pid)
			bkick.pressed.connect(func():
				if mp_client != null:
					mp_client.kick_peer(target_id)
			)
			hb.add_child(bkick)
		players_list_vbox.add_child(card)

	if mp_client.is_host:
		var hint := Label.new()
		hint.text = Loc.t("Tip: change map & spawn point anytime via Pause → Maps.", "Совет: сменить карту и точку спавна можно через меню паузы → Карты.")
		hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		hint.add_theme_font_size_override("font_size", 11)
		hint.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		players_list_vbox.add_child(hint)

func toggle_chat() -> void:
	if chat_panel == null:
		return
	chat_panel.visible = not chat_panel.visible
	if chat_panel.visible:
		if players_panel != null and players_panel.visible:
			toggle_players_panel()
		_unread_chat = 0
		btn_chat_toggle.text = Loc.t("CHAT", "ЧАТ")
		RixofUI.style_accent_button(btn_chat_toggle, 8, 8, 2)
	else:
		RixofUI.style_button(btn_chat_toggle, RixofUI.asphalt(0.95), RixofUI.COL_ASPHALT_HOVER, 8, 8, 2, false)

func is_point_inside_ingame_ui(pos: Vector2) -> bool:
	if ingame_bar != null and ingame_bar.visible and ingame_bar.get_global_rect().has_point(pos):
		return true
	if chat_panel != null and chat_panel.visible and chat_panel.get_global_rect().has_point(pos):
		return true
	if players_panel != null and players_panel.visible and players_panel.get_global_rect().has_point(pos):
		return true
	return false

func _send_chat_from_input() -> void:
	if chat_input == null or mp_client == null:
		return
	var t := chat_input.text.strip_edges()
	if t.is_empty():
		return
	mp_client.send_chat(t)
	chat_input.text = ""

func _on_copy_code_pressed() -> void:
	if mp_client == null or mp_client.current_room.is_empty():
		return
	var to_copy := mp_client.lan_host_display_addr if (mp_client.is_lan_mode and not mp_client.lan_host_display_addr.is_empty()) else str(mp_client.current_room.get("code", ""))
	if not to_copy.is_empty():
		DisplayServer.clipboard_set(to_copy)
		if mp_client.show_toast_fn.is_valid():
			mp_client.show_toast_fn.call((Loc.rf("LAN IP скопирован: %s") if mp_client.is_lan_mode else Loc.rf("Код скопирован: %s")) % to_copy)

func _build_lobby_ui() -> void:
	name = "MultiplayerPanel"
	visible = false
	set_anchors_preset(Control.PRESET_FULL_RECT)
	_apply_safe_area_margins()
	if get_viewport() != null and not get_viewport().size_changed.is_connected(_apply_safe_area_margins):
		get_viewport().size_changed.connect(_apply_safe_area_margins)
	add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.97), 20, 22, 22, 18, 18))

	var root_vb := VBoxContainer.new()
	root_vb.add_theme_constant_override("separation", 12)
	add_child(root_vb)

	# Header (NO BETA badge!)
	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 10)
	root_vb.add_child(hdr)

	var accent_bar := ColorRect.new()
	accent_bar.custom_minimum_size = Vector2(5, 32)
	accent_bar.color = RixofUI.COL_ACCENT
	hdr.add_child(accent_bar)

	var title_lbl := Label.new()
	_lt(title_lbl, "MULTIPLAYER", "МУЛЬТИПЛЕЕР")
	title_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	title_lbl.add_theme_font_size_override("font_size", 22)
	title_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	hdr.add_child(title_lbl)

	var tabs_hb := HBoxContainer.new()
	tabs_hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tabs_hb.add_theme_constant_override("separation", 8)
	hdr.add_child(tabs_hb)

	for spec in [
		["rooms", "ROOMS", "КОМНАТЫ"],
		["create", "CREATE ROOM", "СОЗДАТЬ КОМНАТУ"],
		["lan", "WI-FI / LAN", "WI-FI / LAN"],
	]:
		var tb := Button.new()
		tb.name = "BtnMPTab_" + str(spec[0])
		_lt(tb, str(spec[1]), str(spec[2]))
		tb.custom_minimum_size = Vector2(126, 42)
		tb.add_theme_font_override("font", RixofUI.ui_bold_font())
		tb.add_theme_font_size_override("font_size", 13)
		if spec[0] == "rooms":
			RixofUI.style_accent_button(tb, 12, 14, 8)
		else:
			RixofUI.style_button(tb, RixofUI.asphalt(0.95), RixofUI.COL_ASPHALT_HOVER, 12, 14, 8, false)
		tb.pressed.connect(switch_tab.bind(str(spec[0])))
		tabs_hb.add_child(tb)
		tab_buttons[str(spec[0])] = tb

	status_pill_lbl = Label.new()
	status_pill_lbl.text = Loc.t("CHECKING...", "ПРОВЕРКА...")
	status_pill_lbl.add_theme_font_override("font", RixofUI.mono_bold_font())
	status_pill_lbl.add_theme_font_size_override("font_size", 12)
	status_pill_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	hdr.add_child(status_pill_lbl)

	var btn_back := Button.new()
	btn_back.name = "BtnMPBack"
	_lt(btn_back, "BACK", "НАЗАД")
	btn_back.custom_minimum_size = Vector2(104, 42)
	btn_back.add_theme_font_override("font", RixofUI.ui_bold_font())
	btn_back.add_theme_font_size_override("font_size", 14)
	RixofUI.style_button(btn_back, RixofUI.asphalt(0.95), RixofUI.COL_ASPHALT_HOVER, 12, 14, 8, false)
	btn_back.pressed.connect(func(): back_requested.emit())
	hdr.add_child(btn_back)

	# Profile + Join-by-code toolbar
	var bar := PanelContainer.new()
	bar.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.96), 14, 14, 14, 10, 10))
	root_vb.add_child(bar)

	var bar_hb := HBoxContainer.new()
	bar_hb.add_theme_constant_override("separation", 10)
	bar.add_child(bar_hb)

	var nick_lbl := Label.new()
	_lt(nick_lbl, "NICK:", "НИК:")
	nick_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	nick_lbl.add_theme_font_size_override("font_size", 12)
	nick_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	bar_hb.add_child(nick_lbl)

	nick_input = LineEdit.new()
	nick_input.name = "MPNickInput"
	_lph(nick_input, "3–10 chars", "3–10 символов")
	nick_input.max_length = MultiplayerClient.NICK_MAX_LEN
	nick_input.custom_minimum_size = Vector2(158, 38)
	RixofUI.style_input(nick_input)
	nick_input.text_changed.connect(_on_toolbar_nick_changed)
	bar_hb.add_child(nick_input)

	nick_hint_lbl = Label.new()
	nick_hint_lbl.text = Loc.t("3–10 letters/digits", "3–10 букв/цифр")
	nick_hint_lbl.add_theme_font_override("font", RixofUI.mono_font())
	nick_hint_lbl.add_theme_font_size_override("font_size", 11)
	nick_hint_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	bar_hb.add_child(nick_hint_lbl)

	var sp := Control.new()
	sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar_hb.add_child(sp)

	code_input = LineEdit.new()
	code_input.name = "MPCodeInput"
	_lph(code_input, "Code (RX-XXXX)", "Код (RX-XXXX)")
	code_input.max_length = 12
	code_input.custom_minimum_size = Vector2(156, 38)
	RixofUI.style_input(code_input)
	bar_hb.add_child(code_input)

	btn_join_code = Button.new()
	btn_join_code.name = "BtnMPJoinCode"
	_lt(btn_join_code, "JOIN BY CODE", "ВОЙТИ ПО КОДУ")
	btn_join_code.custom_minimum_size = Vector2(138, 38)
	btn_join_code.add_theme_font_override("font", RixofUI.ui_bold_font())
	btn_join_code.add_theme_font_size_override("font_size", 13)
	RixofUI.style_accent_button(btn_join_code, 10, 12, 6)
	btn_join_code.pressed.connect(func():
		if not _ensure_valid_nick_before_action():
			return
		_hide_error()
		mp_client.join_room(code_input.text, "")
	)
	bar_hb.add_child(btn_join_code)

	btn_refresh = Button.new()
	btn_refresh.name = "BtnMPRefresh"
	_lt(btn_refresh, "REFRESH", "ОБНОВИТЬ")
	btn_refresh.custom_minimum_size = Vector2(104, 38)
	btn_refresh.add_theme_font_override("font", RixofUI.ui_bold_font())
	btn_refresh.add_theme_font_size_override("font_size", 13)
	RixofUI.style_button(btn_refresh, RixofUI.asphalt(0.95), RixofUI.COL_ASPHALT_HOVER, 10, 12, 6, false)
	btn_refresh.pressed.connect(func():
		if mp_client != null:
			_hide_error()
			mp_client.fetch_health()
			mp_client.fetch_rooms()
	)
	bar_hb.add_child(btn_refresh)

	# Error banner
	error_banner = PanelContainer.new()
	error_banner.visible = false
	error_banner.add_theme_stylebox_override("panel", RixofUI.box(Color(0.32, 0.11, 0.12, 0.94), 12, 14, 14, 10, 10))
	root_vb.add_child(error_banner)

	error_banner_lbl = Label.new()
	error_banner_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	error_banner_lbl.add_theme_font_size_override("font_size", 14)
	error_banner_lbl.add_theme_color_override("font_color", Color(1.0, 0.86, 0.86))
	error_banner.add_child(error_banner_lbl)

	# ------------------------------------------------------------------
	# Tab 1: Rooms List (Styled RixofUI cards with 16:9 Map Covers + LAN rooms!)
	# ------------------------------------------------------------------
	rooms_view = VBoxContainer.new()
	rooms_view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	rooms_view.add_theme_constant_override("separation", 8)
	root_vb.add_child(rooms_view)

	rooms_scroll = ScrollContainer.new()
	rooms_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	rooms_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	rooms_view.add_child(rooms_scroll)

	rooms_list_vbox = VBoxContainer.new()
	rooms_list_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rooms_list_vbox.add_theme_constant_override("separation", 10)
	rooms_scroll.add_child(rooms_list_vbox)

	empty_rooms_lbl = Label.new()
	empty_rooms_lbl.text = Loc.t(
		"No public rooms yet.\nTap «CREATE ROOM» to host up to 5 players (Internet or local Wi-Fi)!",
		"Активных публичных комнат пока нет.\nНажмите «СОЗДАТЬ КОМНАТУ», чтобы начать сессию до 5 игроков (Интернет или локальный Wi-Fi)!"
	)
	empty_rooms_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	empty_rooms_lbl.add_theme_font_size_override("font_size", 15)
	empty_rooms_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	rooms_list_vbox.add_child(empty_rooms_lbl)

	# ------------------------------------------------------------------
	# Tab 2: Create Room (Multi-Screen: Form -> Map Picker -> Spawn Picker)
	# Scales effortlessly even with 1,000+ installed maps!
	# ------------------------------------------------------------------
	create_view = VBoxContainer.new()
	create_view.visible = false
	create_view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	create_view.add_theme_constant_override("separation", 0)
	root_vb.add_child(create_view)

	# --- Sub-screen 2A: Compact Create Room Form ---
	create_form_scroll = ScrollContainer.new()
	create_form_scroll.name = "MPCreateFormScreen"
	create_form_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	create_form_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	create_view.add_child(create_form_scroll)

	var form_card := PanelContainer.new()
	form_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	form_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.96), 16, 20, 20, 18, 18))
	create_form_scroll.add_child(form_card)

	var fvb := VBoxContainer.new()
	fvb.add_theme_constant_override("separation", 14)
	form_card.add_child(fvb)

	# Connection mode: Internet vs Local Wi-Fi (LAN)
	var mode_hb := HBoxContainer.new()
	mode_hb.add_theme_constant_override("separation", 10)
	_mode_btn_net = Button.new()
	_mode_btn_net.name = "BtnMPModeInternet"
	_lt(_mode_btn_net, "INTERNET (SERVER)", "ИНТЕРНЕТ (СЕРВЕР)")
	_mode_btn_net.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mode_btn_net.custom_minimum_size = Vector2(0, 44)
	_mode_btn_net.add_theme_font_override("font", RixofUI.ui_bold_font())
	_mode_btn_net.add_theme_font_size_override("font_size", 14)
	_mode_btn_net.pressed.connect(_set_create_lan_mode.bind(false))
	mode_hb.add_child(_mode_btn_net)

	_mode_btn_lan = Button.new()
	_mode_btn_lan.name = "BtnMPModeLAN"
	_lt(_mode_btn_lan, "LOCAL WI-FI (LAN • DIRECT IP)", "ЛОКАЛЬНАЯ СЕТЬ (WI-FI / LAN)")
	_mode_btn_lan.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mode_btn_lan.custom_minimum_size = Vector2(0, 44)
	_mode_btn_lan.add_theme_font_override("font", RixofUI.ui_bold_font())
	_mode_btn_lan.add_theme_font_size_override("font_size", 14)
	_mode_btn_lan.pressed.connect(_set_create_lan_mode.bind(true))
	mode_hb.add_child(_mode_btn_lan)
	fvb.add_child(_make_form_row_loc("CONNECTION MODE", "РЕЖИМ СОЕДИНЕНИЯ", mode_hb))

	_lan_ip_banner = PanelContainer.new()
	_lan_ip_banner.visible = false
	_lan_ip_banner.add_theme_stylebox_override("panel", RixofUI.box(Color(0.10, 0.24, 0.16, 0.92), 12, 14, 14, 10, 10))
	_lan_ip_banner_lbl = Label.new()
	_lan_ip_banner_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_lan_ip_banner_lbl.add_theme_font_override("font", RixofUI.mono_bold_font())
	_lan_ip_banner_lbl.add_theme_font_size_override("font_size", 13)
	_lan_ip_banner_lbl.add_theme_color_override("font_color", Color(0.76, 1.0, 0.84))
	_lan_ip_banner.add_child(_lan_ip_banner_lbl)
	fvb.add_child(_lan_ip_banner)

	# Room name
	room_name_input = LineEdit.new()
	room_name_input.name = "MPRoomNameInput"
	_lph(room_name_input, "Room name (e.g. Rixof Drift)", "Название комнаты (например: Rixof Drift)")
	room_name_input.text = "Rixof Room"
	room_name_input.max_length = 40
	room_name_input.custom_minimum_size = Vector2(0, 44)
	RixofUI.style_input(room_name_input)
	fvb.add_child(_make_form_row_loc("ROOM NAME", "НАЗВАНИЕ КОМНАТЫ", room_name_input))

	# Compact Selected Map & Spawn Summary Card (opens full-screen Map / Spawn sub-screens!)
	var sum_card := PanelContainer.new()
	sum_card.name = "MPSelectedMapCard"
	sum_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.96), 14, 12, 14, 10, 10))
	var sum_hb := HBoxContainer.new()
	sum_hb.add_theme_constant_override("separation", 14)
	sum_card.add_child(sum_hb)

	var thumb_wrap := PanelContainer.new()
	thumb_wrap.clip_children = CanvasItem.CLIP_CHILDREN_AND_DRAW
	thumb_wrap.custom_minimum_size = Vector2(156, 88)
	thumb_wrap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	thumb_wrap.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_GRAPHITE, 10, 0, 0, 0, 0))
	_summary_thumb = TextureRect.new()
	_summary_thumb.set_anchors_preset(Control.PRESET_FULL_RECT)
	_summary_thumb.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_summary_thumb.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	thumb_wrap.add_child(_summary_thumb)
	sum_hb.add_child(thumb_wrap)

	var sum_info := VBoxContainer.new()
	sum_info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sum_info.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	sum_info.add_theme_constant_override("separation", 4)
	sum_hb.add_child(sum_info)

	_summary_map_lbl = Label.new()
	_summary_map_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_summary_map_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	_summary_map_lbl.add_theme_font_size_override("font_size", 16)
	_summary_map_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	sum_info.add_child(_summary_map_lbl)

	_summary_spawn_lbl = Label.new()
	_summary_spawn_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_summary_spawn_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	_summary_spawn_lbl.add_theme_font_size_override("font_size", 13)
	_summary_spawn_lbl.add_theme_color_override("font_color", RixofUI.accent_text())
	sum_info.add_child(_summary_spawn_lbl)

	_summary_meta_lbl = Label.new()
	_summary_meta_lbl.add_theme_font_size_override("font_size", 12)
	_summary_meta_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	sum_info.add_child(_summary_meta_lbl)

	var sum_btns := VBoxContainer.new()
	sum_btns.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	sum_btns.add_theme_constant_override("separation", 6)
	sum_hb.add_child(sum_btns)

	_btn_choose_map = Button.new()
	_btn_choose_map.name = "BtnMPChooseMap"
	_lt(_btn_choose_map, "CHOOSE MAP", "ВЫБРАТЬ КАРТУ")
	_btn_choose_map.custom_minimum_size = Vector2(162, 38)
	_btn_choose_map.add_theme_font_override("font", RixofUI.ui_bold_font())
	_btn_choose_map.add_theme_font_size_override("font_size", 13)
	RixofUI.style_accent_button(_btn_choose_map, 10, 14, 6)
	_btn_choose_map.pressed.connect(func(): _set_create_subscreen("map"))
	sum_btns.add_child(_btn_choose_map)

	_btn_choose_spawn = Button.new()
	_btn_choose_spawn.name = "BtnMPChooseSpawn"
	_lt(_btn_choose_spawn, "SPAWN POINT", "ТОЧКА СПАВНА")
	_btn_choose_spawn.custom_minimum_size = Vector2(162, 36)
	_btn_choose_spawn.add_theme_font_override("font", RixofUI.ui_bold_font())
	_btn_choose_spawn.add_theme_font_size_override("font_size", 12)
	RixofUI.style_button(_btn_choose_spawn, RixofUI.graphite(0.95), RixofUI.COL_ASPHALT_HOVER, 10, 12, 6, false)
	_btn_choose_spawn.pressed.connect(func(): _set_create_subscreen("spawn"))
	sum_btns.add_child(_btn_choose_spawn)

	fvb.add_child(_make_form_row_loc("MAP & SPAWN POINT", "КАРТА И ТОЧКА СПАВНА", sum_card))

	# Segmented Max Players selector (2..5)
	var max_hb := HBoxContainer.new()
	max_hb.name = "MPMaxPlayersBar"
	max_hb.add_theme_constant_override("separation", 8)
	for n in [2, 3, 4, 5]:
		var pb := Button.new()
		pb.name = "BtnMPMax_%d" % n
		_lt(pb, "%d PLR" % n, "%d ИГР." % n)
		pb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		pb.custom_minimum_size = Vector2(0, 42)
		pb.add_theme_font_override("font", RixofUI.ui_bold_font())
		pb.add_theme_font_size_override("font_size", 14)
		pb.pressed.connect(_select_max_players.bind(n))
		max_hb.add_child(pb)
		_player_cnt_btns[n] = pb
	_select_max_players(5)
	fvb.add_child(_make_form_row_loc("MAX PLAYERS", "МАКС. ИГРОКОВ", max_hb))

	# Password
	room_pass_input = LineEdit.new()
	room_pass_input.name = "MPRoomPassInput"
	_lph(room_pass_input, "Optional — leave empty for an open room", "Необязательно — оставьте пустым для открытой комнаты")
	room_pass_input.secret = true
	room_pass_input.max_length = 32
	room_pass_input.custom_minimum_size = Vector2(0, 44)
	RixofUI.style_input(room_pass_input)
	fvb.add_child(_make_form_row_loc("ROOM PASSWORD", "ПАРОЛЬ КОМНАТЫ", room_pass_input))

	# Styled Toggle Cards
	var toggles_grid := GridContainer.new()
	toggles_grid.columns = 2
	toggles_grid.add_theme_constant_override("h_separation", 12)
	toggles_grid.add_theme_constant_override("v_separation", 10)
	fvb.add_child(toggles_grid)

	var priv_res := _make_styled_toggle_card(
		"PRIVATE ROOM", "ПРИВАТНАЯ КОМНАТА",
		"Hidden from list, join by code / IP only", "Скрыта из списка, вход только по коду / IP",
		private_room_on,
		func():
			private_room_on = not private_room_on
			_refresh_toggle_visual(btn_toggle_private, private_room_on)
	)
	btn_toggle_private = priv_res["btn"]
	btn_toggle_private.name = "BtnMPTogglePrivate"
	toggles_grid.add_child(priv_res["card"])

	var zip_res := _make_styled_toggle_card(
		"LOCAL ZIP MODS", "ЛОКАЛЬНЫЕ ZIP-МОДЫ",
		"Other players see proxy or own archive", "У других игроков прокси или свой архив",
		allow_local_mods_on,
		func():
			allow_local_mods_on = not allow_local_mods_on
			_refresh_toggle_visual(btn_toggle_local_mods, allow_local_mods_on)
	)
	btn_toggle_local_mods = zip_res["btn"]
	btn_toggle_local_mods.name = "BtnMPToggleLocalMods"
	toggles_grid.add_child(zip_res["card"])

	btn_create_go = Button.new()
	btn_create_go.name = "BtnMPCreateGo"
	_lt(btn_create_go, "CREATE & ENTER", "СОЗДАТЬ И ВОЙТИ")
	btn_create_go.custom_minimum_size = Vector2(260, 50)
	btn_create_go.add_theme_font_override("font", RixofUI.ui_bold_font())
	btn_create_go.add_theme_font_size_override("font_size", 16)
	RixofUI.style_accent_button(btn_create_go, 14, 20, 10)
	btn_create_go.pressed.connect(_on_create_submit)
	fvb.add_child(btn_create_go)

	# --- Sub-screen 2B: Dedicated Full-Screen Map Picker (with instant Search for 1,000+ maps!) ---
	create_map_picker = VBoxContainer.new()
	create_map_picker.name = "MPMapPickerScreen"
	create_map_picker.visible = false
	create_map_picker.size_flags_vertical = Control.SIZE_EXPAND_FILL
	create_map_picker.add_theme_constant_override("separation", 12)
	create_view.add_child(create_map_picker)

	var mp_hdr_card := PanelContainer.new()
	mp_hdr_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.96), 14, 14, 14, 10, 10))
	create_map_picker.add_child(mp_hdr_card)
	var mp_hdr := HBoxContainer.new()
	mp_hdr.add_theme_constant_override("separation", 12)
	mp_hdr_card.add_child(mp_hdr)

	var btn_map_back := Button.new()
	btn_map_back.name = "BtnMPMapPickerBack"
	_lt(btn_map_back, "← BACK", "← НАЗАД")
	btn_map_back.custom_minimum_size = Vector2(108, 40)
	btn_map_back.add_theme_font_override("font", RixofUI.ui_bold_font())
	btn_map_back.add_theme_font_size_override("font_size", 13)
	RixofUI.style_button(btn_map_back, RixofUI.asphalt(0.95), RixofUI.COL_ASPHALT_HOVER, 10, 12, 6, false)
	btn_map_back.pressed.connect(func(): _set_create_subscreen("form"))
	mp_hdr.add_child(btn_map_back)

	var mp_title := Label.new()
	_lt(mp_title, "STEP 1 • SELECT MAP", "ШАГ 1 • ВЫБЕРИТЕ КАРТУ")
	mp_title.add_theme_font_override("font", RixofUI.ui_bold_font())
	mp_title.add_theme_font_size_override("font_size", 15)
	mp_title.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	mp_hdr.add_child(mp_title)

	_map_search_input = LineEdit.new()
	_map_search_input.name = "MPMapSearchInput"
	_lph(_map_search_input, "Search maps...", "Поиск карты...")
	_map_search_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_map_search_input.custom_minimum_size = Vector2(160, 40)
	RixofUI.style_input(_map_search_input)
	_map_search_input.text_changed.connect(func(q: String):
		_map_search_query = q.strip_edges().to_lower()
		_rebuild_map_cards()
	)
	mp_hdr.add_child(_map_search_input)

	_map_count_lbl = Label.new()
	_map_count_lbl.add_theme_font_override("font", RixofUI.mono_bold_font())
	_map_count_lbl.add_theme_font_size_override("font_size", 13)
	_map_count_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	mp_hdr.add_child(_map_count_lbl)

	create_map_scroll = ScrollContainer.new()
	create_map_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	create_map_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	create_map_picker.add_child(create_map_scroll)

	map_cards_grid = GridContainer.new()
	map_cards_grid.name = "MPMapCardsGrid"
	map_cards_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	map_cards_grid.columns = 3
	map_cards_grid.add_theme_constant_override("h_separation", 12)
	map_cards_grid.add_theme_constant_override("v_separation", 12)
	create_map_scroll.add_child(map_cards_grid)

	# --- Sub-screen 2C: Dedicated Full-Screen Spawn Point Picker ---
	create_spawn_picker = VBoxContainer.new()
	create_spawn_picker.name = "MPSpawnPickerScreen"
	create_spawn_picker.visible = false
	create_spawn_picker.size_flags_vertical = Control.SIZE_EXPAND_FILL
	create_spawn_picker.add_theme_constant_override("separation", 12)
	create_view.add_child(create_spawn_picker)
	spawn_cards_section = create_spawn_picker

	var sp_hdr_card := PanelContainer.new()
	sp_hdr_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.96), 14, 14, 14, 10, 10))
	create_spawn_picker.add_child(sp_hdr_card)
	var sp_hdr_row := HBoxContainer.new()
	sp_hdr_row.add_theme_constant_override("separation", 12)
	sp_hdr_card.add_child(sp_hdr_row)

	var btn_sp_back := Button.new()
	btn_sp_back.name = "BtnMPSpawnPickerBack"
	_lt(btn_sp_back, "← MAPS", "← КАРТЫ")
	btn_sp_back.custom_minimum_size = Vector2(114, 40)
	btn_sp_back.add_theme_font_override("font", RixofUI.ui_bold_font())
	btn_sp_back.add_theme_font_size_override("font_size", 13)
	RixofUI.style_button(btn_sp_back, RixofUI.asphalt(0.95), RixofUI.COL_ASPHALT_HOVER, 10, 12, 6, false)
	btn_sp_back.pressed.connect(func(): _set_create_subscreen("map"))
	sp_hdr_row.add_child(btn_sp_back)

	_spawn_picker_title = Label.new()
	_spawn_picker_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_spawn_picker_title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_spawn_picker_title.add_theme_font_override("font", RixofUI.ui_bold_font())
	_spawn_picker_title.add_theme_font_size_override("font_size", 15)
	_spawn_picker_title.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	sp_hdr_row.add_child(_spawn_picker_title)

	var btn_sp_done := Button.new()
	btn_sp_done.name = "BtnMPSpawnPickerDone"
	_lt(btn_sp_done, "CONFIRM", "ГОТОВО")
	btn_sp_done.custom_minimum_size = Vector2(124, 40)
	btn_sp_done.add_theme_font_override("font", RixofUI.ui_bold_font())
	btn_sp_done.add_theme_font_size_override("font_size", 13)
	RixofUI.style_accent_button(btn_sp_done, 10, 14, 6)
	btn_sp_done.pressed.connect(func(): _set_create_subscreen("form"))
	sp_hdr_row.add_child(btn_sp_done)

	create_spawn_scroll = ScrollContainer.new()
	create_spawn_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	create_spawn_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	create_spawn_picker.add_child(create_spawn_scroll)

	spawn_cards_grid = GridContainer.new()
	spawn_cards_grid.name = "MPSpawnCardsGrid"
	spawn_cards_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spawn_cards_grid.columns = 3
	spawn_cards_grid.add_theme_constant_override("h_separation", 12)
	spawn_cards_grid.add_theme_constant_override("v_separation", 12)
	create_spawn_scroll.add_child(spawn_cards_grid)

	# ------------------------------------------------------------------
	# Tab 3: Wi-Fi / LAN Direct Connect & Auto-Discovery
	# ------------------------------------------------------------------
	lan_view = ScrollContainer.new()
	lan_view.visible = false
	lan_view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	lan_view.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	root_vb.add_child(lan_view)

	var lan_vb := VBoxContainer.new()
	lan_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lan_vb.add_theme_constant_override("separation", 14)
	lan_view.add_child(lan_vb)

	# Direct IP connection card
	var ip_card := PanelContainer.new()
	ip_card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.96), 16, 18, 18, 16, 16))
	lan_vb.add_child(ip_card)

	var ip_vb := VBoxContainer.new()
	ip_vb.add_theme_constant_override("separation", 10)
	ip_card.add_child(ip_vb)

	var ip_hdr := Label.new()
	_lt(ip_hdr, "DIRECT WI-FI / LAN CONNECTION (BYPASSES SERVERS)", "ПРЯМОЕ ПОДКЛЮЧЕНИЕ ПО WI-FI / LAN (В ОБХОД СЕРВЕРОВ)")
	ip_hdr.add_theme_font_override("font", RixofUI.ui_bold_font())
	ip_hdr.add_theme_font_size_override("font_size", 14)
	ip_hdr.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	ip_vb.add_child(ip_hdr)

	var ip_sub := Label.new()
	_lt(ip_sub,
		"Connect directly over the same Wi-Fi router or hotspot with ~1–5 ms latency. Enter the host IP shown on their screen.",
		"Играйте напрямую по одному Wi-Fi роутеру или точке доступа с пингом ~1–5 мс. Введите IP-адрес хоста или выберите найденную комнату ниже."
	)
	ip_sub.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	ip_sub.add_theme_font_size_override("font_size", 13)
	ip_sub.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	ip_vb.add_child(ip_sub)

	var ip_row := HBoxContainer.new()
	ip_row.add_theme_constant_override("separation", 10)
	ip_vb.add_child(ip_row)

	lan_ip_input = LineEdit.new()
	lan_ip_input.name = "MPLANIPInput"
	_lph(lan_ip_input, "Host IP (e.g. 192.168.1.42)", "IP хоста (например: 192.168.1.42)")
	lan_ip_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lan_ip_input.custom_minimum_size = Vector2(0, 44)
	RixofUI.style_input(lan_ip_input)
	ip_row.add_child(lan_ip_input)

	lan_pass_input = LineEdit.new()
	lan_pass_input.name = "MPLANPassInput"
	_lph(lan_pass_input, "Password (opt.)", "Пароль")
	lan_pass_input.secret = true
	lan_pass_input.custom_minimum_size = Vector2(180, 44)
	RixofUI.style_input(lan_pass_input)
	ip_row.add_child(lan_pass_input)

	btn_lan_connect = Button.new()
	btn_lan_connect.name = "BtnMPLANConnect"
	_lt(btn_lan_connect, "CONNECT", "ПОДКЛЮЧИТЬСЯ")
	btn_lan_connect.custom_minimum_size = Vector2(160, 44)
	btn_lan_connect.add_theme_font_override("font", RixofUI.ui_bold_font())
	btn_lan_connect.add_theme_font_size_override("font_size", 14)
	RixofUI.style_accent_button(btn_lan_connect, 12, 16, 8)
	btn_lan_connect.pressed.connect(func():
		if not _ensure_valid_nick_before_action():
			return
		_hide_error()
		mp_client.join_lan_room(lan_ip_input.text, lan_pass_input.text)
	)
	ip_row.add_child(btn_lan_connect)

	var host_row := HBoxContainer.new()
	host_row.add_theme_constant_override("separation", 12)
	ip_vb.add_child(host_row)

	lan_my_ip_lbl = Label.new()
	lan_my_ip_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lan_my_ip_lbl.add_theme_font_override("font", RixofUI.mono_bold_font())
	lan_my_ip_lbl.add_theme_font_size_override("font_size", 13)
	lan_my_ip_lbl.add_theme_color_override("font_color", COL_OK)
	host_row.add_child(lan_my_ip_lbl)

	var btn_host_lan := Button.new()
	btn_host_lan.name = "BtnMPQuickHostLAN"
	_lt(btn_host_lan, "HOST LOCAL ROOM (WI-FI)", "СОЗДАТЬ ЛОКАЛЬНУЮ КОМНАТУ")
	btn_host_lan.custom_minimum_size = Vector2(230, 40)
	btn_host_lan.add_theme_font_override("font", RixofUI.ui_bold_font())
	btn_host_lan.add_theme_font_size_override("font_size", 13)
	RixofUI.style_button(btn_host_lan, RixofUI.asphalt(0.95), RixofUI.COL_ASPHALT_HOVER, 10, 14, 6, false)
	btn_host_lan.pressed.connect(func():
		_set_create_lan_mode(true)
		switch_tab("create")
	)
	host_row.add_child(btn_host_lan)

	var lan_list_hdr := Label.new()
	_lt(lan_list_hdr, "DISCOVERED ROOMS IN YOUR WI-FI NETWORK", "НАЙДЕННЫЕ КОМНАТЫ В ВАШЕЙ СЕТИ WI-FI")
	lan_list_hdr.add_theme_font_override("font", RixofUI.ui_bold_font())
	lan_list_hdr.add_theme_font_size_override("font_size", 12)
	lan_list_hdr.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	lan_vb.add_child(lan_list_hdr)

	lan_rooms_vbox = VBoxContainer.new()
	lan_rooms_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lan_rooms_vbox.add_theme_constant_override("separation", 10)
	lan_vb.add_child(lan_rooms_vbox)

	lan_empty_lbl = Label.new()
	_lt(lan_empty_lbl,
		"Scanning local Wi-Fi network (UDP 41289)...\nRooms hosted on another PC or phone on the same Wi-Fi will appear here automatically.",
		"Поиск комнат в локальной сети Wi-Fi...\nКомнаты, созданные на другом ПК или телефоне в том же Wi-Fi, появятся здесь автоматически."
	)
	lan_empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lan_empty_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lan_empty_lbl.add_theme_font_size_override("font_size", 14)
	lan_empty_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	lan_rooms_vbox.add_child(lan_empty_lbl)

	# Modals + Instant Connecting Overlay
	_build_password_modal()
	_build_nickname_modal()
	_build_connecting_overlay()
	_set_create_lan_mode(false)
	_refresh_lan_ip_labels()
	_map_search_query = ""
	if _map_search_input != null:
		_map_search_input.text = ""
	_rebuild_map_cards()
	_set_create_subscreen("form")

func _refresh_lan_ip_labels() -> void:
	var ip: String = LAN_SERVER_SCRIPT.get_primary_lan_ip()
	var addr := "%s:%d" % [ip, LAN_SERVER_SCRIPT.DEFAULT_PORT]
	if lan_my_ip_lbl != null:
		lan_my_ip_lbl.text = Loc.t("Your Wi-Fi IP: %s", "Ваш Wi-Fi IP: %s") % addr
	if _lan_ip_banner_lbl != null:
		_lan_ip_banner_lbl.text = Loc.t(
			"Local Wi-Fi Host — friends on the same Wi-Fi will see this room automatically or can connect to %s",
			"Локальный Wi-Fi хост — друзья в том же Wi-Fi увидят комнату автоматически или смогут зайти по адресу %s"
		) % addr

func _set_create_lan_mode(enabled: bool) -> void:
	create_lan_mode = enabled
	if _mode_btn_net != null:
		if not enabled:
			RixofUI.style_accent_button(_mode_btn_net, 12, 14, 8)
		else:
			RixofUI.style_button(_mode_btn_net, RixofUI.asphalt(0.95), RixofUI.COL_ASPHALT_HOVER, 12, 14, 8, false)
	if _mode_btn_lan != null:
		if enabled:
			RixofUI.style_accent_button(_mode_btn_lan, 12, 14, 8)
		else:
			RixofUI.style_button(_mode_btn_lan, RixofUI.asphalt(0.95), RixofUI.COL_ASPHALT_HOVER, 12, 14, 8, false)
	if _lan_ip_banner != null:
		_lan_ip_banner.visible = enabled
	if btn_create_go != null:
		btn_create_go.text = Loc.t("START WI-FI ROOM", "ЗАПУСТИТЬ WI-FI КОМНАТУ") if enabled else Loc.t("CREATE & ENTER", "СОЗДАТЬ И ВОЙТИ")

func _make_form_row_loc(en_txt: String, ru_txt: String, ctrl: Control) -> VBoxContainer:
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 6)
	var lbl := Label.new()
	_lt(lbl, en_txt, ru_txt)
	lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	lbl.add_theme_font_size_override("font_size", 12)
	lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	vb.add_child(lbl)
	vb.add_child(ctrl)
	return vb

func _make_form_row(label_txt: String, ctrl: Control) -> VBoxContainer:
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 6)
	var lbl := Label.new()
	lbl.text = label_txt
	lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	lbl.add_theme_font_size_override("font_size", 12)
	lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	vb.add_child(lbl)
	vb.add_child(ctrl)
	return vb

func _make_styled_toggle_card(title_en: String, title_ru: String, sub_en: String, sub_ru: String, initial_on: bool, on_toggle: Callable) -> Dictionary:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.94), 12, 14, 14, 10, 10))

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 10)
	card.add_child(hb)

	var tvb := VBoxContainer.new()
	tvb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tvb.add_theme_constant_override("separation", 2)
	hb.add_child(tvb)

	var tlbl := Label.new()
	_lt(tlbl, title_en, title_ru)
	tlbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	tlbl.add_theme_font_size_override("font_size", 13)
	tlbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	tvb.add_child(tlbl)

	var slbl := Label.new()
	_lt(slbl, sub_en, sub_ru)
	slbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	slbl.add_theme_font_size_override("font_size", 11)
	slbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	tvb.add_child(slbl)

	var btn := Button.new()
	btn.custom_minimum_size = Vector2(78, 36)
	btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	btn.add_theme_font_override("font", RixofUI.ui_bold_font())
	btn.add_theme_font_size_override("font_size", 13)
	btn.pressed.connect(on_toggle)
	_refresh_toggle_visual(btn, initial_on)
	hb.add_child(btn)
	return {"card": card, "btn": btn}

func _refresh_toggle_visual(btn: Button, is_on: bool) -> void:
	if btn == null:
		return
	btn.text = Loc.t("ON", "ВКЛ") if is_on else Loc.t("OFF", "ВЫКЛ")
	if is_on:
		RixofUI.style_button(btn, COL_OK, COL_OK.lightened(0.10), 10, 10, 5, false)
	else:
		RixofUI.style_button(btn, RixofUI.graphite(0.95), RixofUI.COL_ASPHALT_HOVER, 10, 10, 5, false)

func _select_max_players(n: int) -> void:
	selected_max_players = clampi(n, 2, 5)
	for k in _player_cnt_btns.keys():
		var b: Button = _player_cnt_btns[k]
		if int(k) == selected_max_players:
			RixofUI.style_accent_button(b, 10, 10, 6)
		else:
			RixofUI.style_button(b, RixofUI.asphalt(0.95), RixofUI.COL_ASPHALT_HOVER, 10, 10, 6, false)

func _create_visual_picker_card(title: String, subtitle: String, preview_path: String, badge_txt: String, on_click: Callable) -> PanelContainer:
	var card := PanelContainer.new()
	card.custom_minimum_size = Vector2(0, 162)
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.96), 14, 8, 8, 8, 8))

	var btn := Button.new()
	btn.flat = true
	btn.focus_mode = Control.FOCUS_NONE
	btn.set_anchors_preset(Control.PRESET_FULL_RECT)
	btn.pressed.connect(on_click)
	card.add_child(btn)

	var vb := VBoxContainer.new()
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_theme_constant_override("separation", 6)
	card.add_child(vb)

	var img_wrap := PanelContainer.new()
	img_wrap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	img_wrap.clip_children = CanvasItem.CLIP_CHILDREN_AND_DRAW
	img_wrap.custom_minimum_size = Vector2(0, 102)
	img_wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	img_wrap.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_GRAPHITE, 10, 0, 0, 0, 0))
	vb.add_child(img_wrap)

	var tex_rect := TextureRect.new()
	tex_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	tex_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	tex_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tex_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	var tex := _load_tex(preview_path)
	if tex != null:
		tex_rect.texture = tex
	img_wrap.add_child(tex_rect)

	var ov := MarginContainer.new()
	ov.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ov.set_anchors_preset(Control.PRESET_FULL_RECT)
	ov.add_theme_constant_override("margin_left", 6)
	ov.add_theme_constant_override("margin_right", 6)
	ov.add_theme_constant_override("margin_top", 6)
	img_wrap.add_child(ov)

	var brow := HBoxContainer.new()
	brow.mouse_filter = Control.MOUSE_FILTER_IGNORE
	brow.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	ov.add_child(brow)

	if not badge_txt.is_empty():
		brow.add_child(_make_badge_pill(badge_txt, RixofUI.graphite(0.86), RixofUI.accent_text()))

	var flx := Control.new()
	flx.mouse_filter = Control.MOUSE_FILTER_IGNORE
	flx.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	brow.add_child(flx)

	var sel_pill := _make_badge_pill("✓", RixofUI.COL_ACCENT, RixofUI.COL_TEXT_DARK)
	sel_pill.visible = false
	brow.add_child(sel_pill)
	card.set_meta("selected_badge", sel_pill)

	var tlbl := Label.new()
	tlbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	tlbl.text = title
	tlbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	tlbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	tlbl.add_theme_font_size_override("font_size", 14)
	tlbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	vb.add_child(tlbl)

	if not subtitle.is_empty():
		var slbl := Label.new()
		slbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		slbl.text = subtitle
		slbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		slbl.add_theme_font_size_override("font_size", 11)
		slbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
		vb.add_child(slbl)
	return card

func _set_create_subscreen(screen: String) -> void:
	create_subscreen = screen
	if create_form_scroll != null:
		create_form_scroll.visible = (screen == "form")
	if create_map_picker != null:
		create_map_picker.visible = (screen == "map")
	if create_spawn_picker != null:
		create_spawn_picker.visible = (screen == "spawn")
	if screen == "map":
		_rebuild_map_cards()
		if create_map_scroll != null:
			create_map_scroll.scroll_vertical = 0
	elif screen == "spawn":
		_rebuild_spawn_cards()
		if create_spawn_scroll != null:
			create_spawn_scroll.scroll_vertical = 0
	else:
		_refresh_selected_map_summary()

func _refresh_selected_map_summary() -> void:
	if terrains.is_empty():
		return
	var t: Dictionary = terrains[clampi(selected_map_idx, 0, terrains.size() - 1)]
	var mname := _terrain_title(t)
	var prev_path := str(t.get("preview", ""))
	var sps: Array = t.get("spawn_points", [])
	var sp_title := Loc.t("Default Start", "Стартовая точка")
	if not sps.is_empty():
		var sp: Dictionary = sps[clampi(selected_spawn_idx, 0, sps.size() - 1)]
		sp_title = _spawn_title(sp)
		var sp_prev := str(sp.get("preview", ""))
		if not sp_prev.is_empty():
			prev_path = sp_prev
	if _summary_thumb != null:
		var tex := _load_tex(prev_path)
		if tex != null:
			_summary_thumb.texture = tex
	if _summary_map_lbl != null:
		_summary_map_lbl.text = mname
	if _summary_spawn_lbl != null:
		_summary_spawn_lbl.text = Loc.t("Spawn: %s", "Точка спавна: %s") % sp_title
	if _summary_meta_lbl != null:
		var ws_arr: Array = t.get("world_size", [512, 1, 512])
		var sp_cnt := sps.size()
		var sp_info := ("%d %s" % [sp_cnt, Loc.ru_plural(sp_cnt, "точка", "точки", "точек")] if Loc.is_ru() else "%d spawns" % sp_cnt) if sp_cnt > 1 else Loc.t("1 spawn", "1 точка")
		_summary_meta_lbl.text = "%d×%d %s  •  %s" % [int(ws_arr[0]), int(ws_arr[2]), Loc.t("m", "м"), sp_info]
	if _btn_choose_spawn != null:
		_btn_choose_spawn.visible = sps.size() > 1

func _rebuild_map_cards() -> void:
	if map_cards_grid == null:
		return
	for ch in map_cards_grid.get_children():
		map_cards_grid.remove_child(ch)
		ch.queue_free()
	_map_card_panels.clear()
	if terrains.is_empty():
		return
	selected_map_idx = clampi(selected_map_idx, 0, terrains.size() - 1)
	var shown := 0
	for i in range(terrains.size()):
		var t: Dictionary = terrains[i]
		var mname := _terrain_title(t)
		var id_low := str(t.get("id", "")).to_lower()
		var en_low := str(t.get("name", "")).to_lower()
		var ru_low := str(t.get("name_ru", "")).to_lower()
		if not _map_search_query.is_empty() and mname.to_lower().find(_map_search_query) == -1 and en_low.find(_map_search_query) == -1 and ru_low.find(_map_search_query) == -1 and id_low.find(_map_search_query) == -1:
			continue
		var sp_cnt := (t.get("spawn_points", []) as Array).size()
		var badge := ("%d %s" % [sp_cnt, Loc.ru_plural(sp_cnt, "ТОЧКА", "ТОЧКИ", "ТОЧЕК")] if Loc.is_ru() else "%d SPAWNS" % sp_cnt) if sp_cnt > 1 else ""
		var ws_arr: Array = t.get("world_size", [512, 1, 512])
		var sub := "%d×%d %s" % [int(ws_arr[0]), int(ws_arr[2]), Loc.t("m", "м")]
		var card := _create_visual_picker_card(mname, sub, str(t.get("preview", "")), badge, _on_map_card_picked.bind(i))
		card.name = "MPMapCard_%d" % i
		card.set_meta("terrain_idx", i)
		map_cards_grid.add_child(card)
		_map_card_panels.append(card)
		shown += 1
	if _map_count_lbl != null:
		_map_count_lbl.text = "%d / %d" % [shown, terrains.size()] if not _map_search_query.is_empty() else str(terrains.size())
	_refresh_map_card_highlights()
	_rebuild_spawn_cards()
	_refresh_selected_map_summary()

func _refresh_map_card_highlights() -> void:
	for card in _map_card_panels:
		var act := (int(card.get_meta("terrain_idx", -1)) == selected_map_idx)
		card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.accent(0.24) if act else RixofUI.asphalt(0.96), 14, 8, 8, 8, 8))
		var sb: Control = card.get_meta("selected_badge", null)
		if sb != null:
			sb.visible = act

func _on_map_card_picked(idx: int) -> void:
	_select_map_idx(idx)
	var t: Dictionary = terrains[clampi(selected_map_idx, 0, terrains.size() - 1)]
	var sps: Array = t.get("spawn_points", [])
	if sps.size() > 1:
		_set_create_subscreen("spawn")
	else:
		_set_create_subscreen("form")

func _select_map_idx(idx: int) -> void:
	if terrains.is_empty():
		return
	var clamped := clampi(idx, 0, terrains.size() - 1)
	if clamped != selected_map_idx:
		selected_spawn_idx = -1
	selected_map_idx = clamped
	_refresh_map_card_highlights()
	_rebuild_spawn_cards()
	_refresh_selected_map_summary()

func _rebuild_spawn_cards() -> void:
	if spawn_cards_grid == null or terrains.is_empty():
		return
	for ch in spawn_cards_grid.get_children():
		spawn_cards_grid.remove_child(ch)
		ch.queue_free()
	_spawn_card_panels.clear()
	var t: Dictionary = terrains[clampi(selected_map_idx, 0, terrains.size() - 1)]
	if _spawn_picker_title != null:
		_spawn_picker_title.text = Loc.t("STEP 2 • %s — SPAWN POINT", "ШАГ 2 • %s — ТОЧКА СПАВНА") % _terrain_title(t)
	var sps: Array = t.get("spawn_points", [])
	if sps.is_empty():
		selected_spawn_idx = 0
		_refresh_selected_map_summary()
		return
	if selected_spawn_idx < 0 or selected_spawn_idx >= sps.size():
		selected_spawn_idx = 0
		for si in range(sps.size()):
			if bool((sps[si] as Dictionary).get("default", false)):
				selected_spawn_idx = si
				break
	for si in range(sps.size()):
		var sp: Dictionary = sps[si]
		var sname := _spawn_title(sp)
		var sdesc := str(sp.get("description_ru", "") if Loc.is_ru() else sp.get("description", "")).strip_edges()
		var badge := Loc.t("★ DEFAULT", "★ СТАРТ") if bool(sp.get("default", false)) else ""
		var card := _create_visual_picker_card(sname, sdesc, str(sp.get("preview", t.get("preview", ""))), badge, _on_spawn_card_picked.bind(si))
		card.custom_minimum_size = Vector2(0, 162)
		card.name = "MPSpawnCard_%d" % si
		spawn_cards_grid.add_child(card)
		_spawn_card_panels.append(card)
	_select_spawn_idx(selected_spawn_idx)

func _on_spawn_card_picked(idx: int) -> void:
	_select_spawn_idx(idx)
	_set_create_subscreen("form")

func _select_spawn_idx(idx: int) -> void:
	selected_spawn_idx = clampi(idx, 0, max(0, _spawn_card_panels.size() - 1))
	for i in range(_spawn_card_panels.size()):
		var card := _spawn_card_panels[i]
		var act := (i == selected_spawn_idx)
		card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.accent(0.24) if act else RixofUI.asphalt(0.96), 14, 8, 8, 8, 8))
		var sb: Control = card.get_meta("selected_badge", null)
		if sb != null:
			sb.visible = act
	_refresh_selected_map_summary()

func _build_connecting_overlay() -> void:
	_conn_backdrop = ColorRect.new()
	_conn_backdrop.name = "MPConnectingOverlay"
	_conn_backdrop.visible = false
	_conn_backdrop.color = Color(0.03, 0.04, 0.06, 0.78)
	_conn_backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(_conn_backdrop)

	var card := PanelContainer.new()
	card.set_anchors_preset(Control.PRESET_CENTER)
	card.offset_left = -220.0; card.offset_right = 220.0
	card.offset_top = -90.0; card.offset_bottom = 90.0
	card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.98), 18, 24, 24, 20, 20))
	_conn_backdrop.add_child(card)

	var vb := VBoxContainer.new()
	vb.alignment = BoxContainer.ALIGNMENT_CENTER
	vb.add_theme_constant_override("separation", 14)
	card.add_child(vb)

	var title := Label.new()
	title.text = Loc.t("MULTIPLAYER", "МУЛЬТИПЛЕЕР")
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_override("font", RixofUI.ui_bold_font())
	title.add_theme_font_size_override("font_size", 13)
	title.add_theme_color_override("font_color", RixofUI.accent_text())
	vb.add_child(title)

	_conn_msg_lbl = Label.new()
	_conn_msg_lbl.text = Loc.t("Connecting...", "Подключение...")
	_conn_msg_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_conn_msg_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_conn_msg_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	_conn_msg_lbl.add_theme_font_size_override("font_size", 16)
	_conn_msg_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	vb.add_child(_conn_msg_lbl)

	var btn_cancel := Button.new()
	btn_cancel.text = Loc.t("CANCEL", "ОТМЕНА")
	btn_cancel.custom_minimum_size = Vector2(140, 40)
	btn_cancel.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	btn_cancel.add_theme_font_override("font", RixofUI.ui_bold_font())
	btn_cancel.add_theme_font_size_override("font_size", 13)
	RixofUI.style_button(btn_cancel, RixofUI.asphalt(0.95), RixofUI.COL_ASPHALT_HOVER, 10, 14, 6, false)
	btn_cancel.pressed.connect(func():
		if mp_client != null:
			mp_client.cancel_connecting()
	)
	vb.add_child(btn_cancel)

func _on_connecting_state_changed(connecting: bool, message: String) -> void:
	if _conn_backdrop == null:
		return
	_conn_backdrop.visible = connecting
	if connecting:
		_conn_base_msg = message if not message.is_empty() else Loc.t("Connecting...", "Подключение...")
		_conn_dots_accum = 0.0
		if _conn_msg_lbl != null:
			_conn_msg_lbl.text = _conn_base_msg

func _build_nickname_modal() -> void:
	_nick_backdrop = ColorRect.new()
	_nick_backdrop.name = "MPNicknameModal"
	_nick_backdrop.visible = false
	_nick_backdrop.color = Color(0.0, 0.0, 0.0, 0.74)
	_nick_backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(_nick_backdrop)

	var card := PanelContainer.new()
	card.set_anchors_preset(Control.PRESET_CENTER)
	card.offset_left = -236.0; card.offset_right = 236.0
	card.offset_top = -138.0; card.offset_bottom = 138.0
	card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.98), 18, 24, 24, 20, 20))
	_nick_backdrop.add_child(card)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 10)
	card.add_child(vb)

	var title := Label.new()
	title.text = Loc.t("YOUR MULTIPLAYER NICKNAME", "ВАШ НИКНЕЙМ В МУЛЬТИПЛЕЕРЕ")
	title.add_theme_font_override("font", RixofUI.ui_bold_font())
	title.add_theme_font_size_override("font_size", 17)
	title.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	vb.add_child(title)

	var sub := Label.new()
	sub.text = Loc.t("3 to 10 characters. Letters and digits only.", "От 3 до 10 символов. Только буквы и цифры — без пробелов и спецсимволов.")
	sub.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	sub.add_theme_font_size_override("font_size", 13)
	sub.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	vb.add_child(sub)

	var in_hb := HBoxContainer.new()
	in_hb.add_theme_constant_override("separation", 8)
	vb.add_child(in_hb)

	_nick_modal_input = LineEdit.new()
	_nick_modal_input.name = "MPNickModalInput"
	_nick_modal_input.placeholder_text = Loc.t("e.g. Racer77", "Например: Racer77")
	_nick_modal_input.max_length = MultiplayerClient.NICK_MAX_LEN
	_nick_modal_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_nick_modal_input.custom_minimum_size = Vector2(0, 44)
	RixofUI.style_input(_nick_modal_input)
	_nick_modal_input.text_changed.connect(_on_modal_nick_changed)
	_nick_modal_input.text_submitted.connect(func(_t: String): _confirm_nickname_modal())
	in_hb.add_child(_nick_modal_input)

	_nick_modal_count = Label.new()
	_nick_modal_count.text = "0/10"
	_nick_modal_count.custom_minimum_size = Vector2(46, 0)
	_nick_modal_count.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_nick_modal_count.add_theme_font_override("font", RixofUI.mono_bold_font())
	_nick_modal_count.add_theme_font_size_override("font_size", 13)
	_nick_modal_count.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	in_hb.add_child(_nick_modal_count)

	_nick_modal_err = Label.new()
	_nick_modal_err.text = ""
	_nick_modal_err.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_nick_modal_err.add_theme_font_size_override("font_size", 12)
	_nick_modal_err.add_theme_color_override("font_color", Color(1.0, 0.55, 0.50))
	vb.add_child(_nick_modal_err)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 10)
	hb.alignment = BoxContainer.ALIGNMENT_END
	vb.add_child(hb)

	var btn_back := Button.new()
	btn_back.text = Loc.t("BACK", "НАЗАД")
	btn_back.custom_minimum_size = Vector2(104, 42)
	RixofUI.style_button(btn_back, RixofUI.asphalt(0.95), RixofUI.COL_ASPHALT_HOVER, 10, 14, 6, false)
	btn_back.pressed.connect(func():
		_nick_backdrop.visible = false
		if not nickname_configured:
			back_requested.emit()
	)
	hb.add_child(btn_back)

	_nick_modal_ok = Button.new()
	_nick_modal_ok.name = "BtnMPNickConfirm"
	_nick_modal_ok.text = Loc.t("CONTINUE", "ПРОДОЛЖИТЬ")
	_nick_modal_ok.custom_minimum_size = Vector2(146, 42)
	RixofUI.style_accent_button(_nick_modal_ok, 10, 14, 6)
	_nick_modal_ok.pressed.connect(_confirm_nickname_modal)
	hb.add_child(_nick_modal_ok)

func _open_nickname_modal() -> void:
	if _nick_backdrop == null:
		return
	_filtering_nick = true
	var init_txt := mp_client.nickname if (mp_client != null and nickname_configured) else ""
	_nick_modal_input.text = MultiplayerClient.filter_nickname(init_txt)
	_filtering_nick = false
	_refresh_modal_nick_state()
	_nick_backdrop.visible = true
	_nick_modal_input.grab_focus()

func _on_modal_nick_changed(raw: String) -> void:
	if _filtering_nick:
		return
	var clean := MultiplayerClient.filter_nickname(raw)
	if clean != raw:
		_filtering_nick = true
		var cp := _nick_modal_input.caret_column
		_nick_modal_input.text = clean
		_nick_modal_input.caret_column = mini(cp, clean.length())
		_filtering_nick = false
		_nick_modal_err.text = Loc.rf("Спецсимволы и пробелы запрещены — только буквы и цифры.")
	else:
		_nick_modal_err.text = ""
	_refresh_modal_nick_state()

func _refresh_modal_nick_state() -> void:
	var txt := _nick_modal_input.text
	_nick_modal_count.text = "%d/%d" % [txt.length(), MultiplayerClient.NICK_MAX_LEN]
	var v := MultiplayerClient.validate_nickname(txt)
	_nick_modal_ok.disabled = not bool(v["ok"])
	_nick_modal_count.add_theme_color_override("font_color", COL_OK if bool(v["ok"]) else RixofUI.COL_TEXT_MUTED)

func _confirm_nickname_modal() -> void:
	var v := MultiplayerClient.validate_nickname(_nick_modal_input.text)
	if not bool(v["ok"]):
		_nick_modal_err.text = str(v["error"])
		return
	var clean := str(v["clean"])
	nickname_configured = true
	if mp_client != null:
		mp_client.set_nickname(clean)
	_filtering_nick = true
	if nick_input != null:
		nick_input.text = clean
	_filtering_nick = false
	_update_toolbar_nick_hint()
	_nick_backdrop.visible = false
	nickname_changed.emit(clean, true)

func _on_toolbar_nick_changed(raw: String) -> void:
	if _filtering_nick:
		return
	var clean := MultiplayerClient.filter_nickname(raw)
	if clean != raw:
		_filtering_nick = true
		var cp := nick_input.caret_column
		nick_input.text = clean
		nick_input.caret_column = mini(cp, clean.length())
		_filtering_nick = false
	if mp_client != null:
		mp_client.set_nickname(clean)
	var ok := bool(MultiplayerClient.validate_nickname(clean)["ok"])
	if ok:
		nickname_configured = true
		nickname_changed.emit(clean, true)
	_update_toolbar_nick_hint()

func _update_toolbar_nick_hint() -> void:
	if nick_hint_lbl == null or nick_input == null:
		return
	var l := nick_input.text.length()
	var ok := bool(MultiplayerClient.validate_nickname(nick_input.text)["ok"])
	nick_hint_lbl.text = "%d/10" % l if ok else Loc.rf("%d/10 (мин. 3)") % l
	nick_hint_lbl.add_theme_color_override("font_color", COL_OK if ok else RixofUI.accent_text())

func _ensure_valid_nick_before_action() -> bool:
	if mp_client == null:
		return false
	var v := MultiplayerClient.validate_nickname(nick_input.text if nick_input != null else mp_client.nickname)
	if not bool(v["ok"]):
		_show_error(str(v["error"]))
		_open_nickname_modal()
		return false
	mp_client.set_nickname(str(v["clean"]))
	nickname_configured = true
	nickname_changed.emit(str(v["clean"]), true)
	return true

func _build_password_modal() -> void:
	_pw_backdrop = ColorRect.new()
	_pw_backdrop.visible = false
	_pw_backdrop.color = Color(0.0, 0.0, 0.0, 0.72)
	_pw_backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(_pw_backdrop)

	var card := PanelContainer.new()
	card.set_anchors_preset(Control.PRESET_CENTER)
	card.offset_left = -216.0; card.offset_right = 216.0
	card.offset_top = -108.0; card.offset_bottom = 108.0
	card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.98), 18, 22, 22, 18, 18))
	_pw_backdrop.add_child(card)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	card.add_child(vb)

	_pw_title_lbl = Label.new()
	_pw_title_lbl.text = Loc.t("ROOM PASSWORD", "ПАРОЛЬ КОМНАТЫ")
	_pw_title_lbl.add_theme_font_override("font", RixofUI.ui_bold_font())
	_pw_title_lbl.add_theme_font_size_override("font_size", 17)
	_pw_title_lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	vb.add_child(_pw_title_lbl)

	_pw_input = LineEdit.new()
	_pw_input.placeholder_text = Loc.t("Enter password", "Введите пароль")
	_pw_input.secret = true
	_pw_input.custom_minimum_size = Vector2(0, 44)
	RixofUI.style_input(_pw_input)
	vb.add_child(_pw_input)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 10)
	hb.alignment = BoxContainer.ALIGNMENT_END
	vb.add_child(hb)

	var btn_cancel := Button.new()
	btn_cancel.text = Loc.t("CANCEL", "ОТМЕНА")
	btn_cancel.custom_minimum_size = Vector2(104, 40)
	RixofUI.style_button(btn_cancel, RixofUI.asphalt(0.95), RixofUI.COL_ASPHALT_HOVER, 10, 12, 6, false)
	btn_cancel.pressed.connect(func(): _pw_backdrop.visible = false)
	hb.add_child(btn_cancel)

	var btn_ok := Button.new()
	btn_ok.text = Loc.t("JOIN", "ВОЙТИ")
	btn_ok.custom_minimum_size = Vector2(104, 40)
	RixofUI.style_accent_button(btn_ok, 10, 12, 6)
	btn_ok.pressed.connect(func():
		_pw_backdrop.visible = false
		if _ensure_valid_nick_before_action():
			if not _pw_target_lan_addr.is_empty():
				mp_client.join_lan_room(_pw_target_lan_addr, _pw_input.text)
			else:
				mp_client.join_room(_pw_target_code, _pw_input.text)
	)
	hb.add_child(btn_ok)

func switch_tab(tab_key: String) -> void:
	current_tab = tab_key
	for k in tab_buttons.keys():
		var b: Button = tab_buttons[k]
		if k == tab_key:
			RixofUI.style_accent_button(b, 12, 14, 8)
		else:
			RixofUI.style_button(b, RixofUI.asphalt(0.95), RixofUI.COL_ASPHALT_HOVER, 12, 14, 8, false)
	rooms_view.visible = (tab_key == "rooms")
	create_view.visible = (tab_key == "create")
	if lan_view != null:
		lan_view.visible = (tab_key == "lan")
	if tab_key == "create":
		_set_create_subscreen("form")
	elif tab_key == "rooms" and mp_client != null:
		mp_client.fetch_rooms()
	elif tab_key == "lan":
		_refresh_lan_ip_labels()
		_rebuild_lan_tab_rooms()

func _on_create_submit() -> void:
	if not _ensure_valid_nick_before_action():
		return
	_hide_error()
	var map_id := "rixof_proving_grounds"
	var map_name := "Rixof Proving Grounds"
	var spawn_id := ""
	var spawn_name := ""
	if selected_map_idx >= 0 and selected_map_idx < terrains.size():
		var t: Dictionary = terrains[selected_map_idx]
		map_id = str(t.get("id", map_id))
		map_name = _terrain_title(t)
		var sps: Array = t.get("spawn_points", [])
		if not sps.is_empty():
			var sp: Dictionary = sps[clampi(selected_spawn_idx, 0, sps.size() - 1)]
			spawn_id = str(sp.get("id", ""))
			spawn_name = _spawn_title(sp)
	mp_client.create_room({
		"name": room_name_input.text.strip_edges(),
		"map_id": map_id,
		"map_name": map_name,
		"spawn_id": spawn_id,
		"spawn_name": spawn_name,
		"max_players": selected_max_players,
		"password": room_pass_input.text,
		"is_private": private_room_on,
		"allow_local_mods": allow_local_mods_on,
		"is_lan": create_lan_mode,
	})

func _on_server_status_changed(online: bool, players: int, rooms: int, err: String) -> void:
	if status_pill_lbl == null:
		return
	if online:
		status_pill_lbl.text = Loc.rf("ОНЛАЙН • %d игр. • %d комн.") % [players, rooms]
		status_pill_lbl.add_theme_color_override("font_color", COL_OK)
	else:
		status_pill_lbl.text = Loc.t("OFFLINE (LAN OK)", "ОФЛАЙН (LAN ДОСТУПЕН)")
		status_pill_lbl.add_theme_color_override("font_color", RixofUI.accent_text())
		if not err.is_empty() and current_tab == "rooms":
			_show_error(err)

func _on_lan_rooms_updated(rooms: Array) -> void:
	_lan_rooms_cache = rooms
	_rebuild_all_room_cards()
	_rebuild_lan_tab_rooms()

func _on_rooms_loaded(ok: bool, rooms: Array, err: String) -> void:
	_online_rooms_ok = ok
	_online_rooms_cache = rooms
	_online_rooms_err = err
	_rebuild_all_room_cards()

func _rebuild_lan_tab_rooms() -> void:
	if lan_rooms_vbox == null:
		return
	for ch in lan_rooms_vbox.get_children():
		if ch != lan_empty_lbl:
			ch.queue_free()
	if _lan_rooms_cache.is_empty():
		lan_empty_lbl.visible = true
		return
	lan_empty_lbl.visible = false
	for r in _lan_rooms_cache:
		if r is Dictionary:
			lan_rooms_vbox.add_child(_build_room_card(r))

func _rebuild_all_room_cards() -> void:
	if rooms_list_vbox == null:
		return
	for ch in rooms_list_vbox.get_children():
		if ch != empty_rooms_lbl:
			ch.queue_free()
	var total := 0
	# Show local Wi-Fi rooms first (lowest latency!)
	for r in _lan_rooms_cache:
		if r is Dictionary:
			rooms_list_vbox.add_child(_build_room_card(r))
			total += 1
	for r in _online_rooms_cache:
		if r is Dictionary:
			rooms_list_vbox.add_child(_build_room_card(r))
			total += 1
	if total == 0:
		empty_rooms_lbl.visible = true
		if not _online_rooms_ok and not _online_rooms_err.is_empty():
			empty_rooms_lbl.text = _online_rooms_err + "\n" + Loc.t("Tip: use the WI-FI / LAN tab to play on local Wi-Fi without servers!", "Совет: используйте вкладку «WI-FI / LAN» для игры по локальной сети без серверов!")
		else:
			empty_rooms_lbl.text = Loc.t(
				"No active rooms yet.\nTap «CREATE ROOM» to host up to 5 players!",
				"Активных комнат пока нет.\nНажмите «СОЗДАТЬ КОМНАТУ», чтобы начать сессию до 5 игроков!"
			)
	else:
		empty_rooms_lbl.visible = false

func _build_room_card(r: Dictionary) -> PanelContainer:
	var card := PanelContainer.new()
	card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.card(0.96), 16, 12, 14, 10, 10))

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 14)
	card.add_child(hb)

	var mid := str(r.get("map_id", ""))
	var t_entry := _find_terrain_by_id(mid)
	var prev_path := str(t_entry.get("preview", ""))
	var r_spawn_id := str(r.get("spawn_id", ""))
	var r_spawn_name := str(r.get("spawn_name", ""))
	if not t_entry.is_empty() and not r_spawn_id.is_empty():
		for sp in t_entry.get("spawn_points", []):
			if sp is Dictionary and str((sp as Dictionary).get("id", "")) == r_spawn_id:
				if r_spawn_name.is_empty():
					r_spawn_name = _spawn_title(sp)
				var sp_prev := str((sp as Dictionary).get("preview", ""))
				if not sp_prev.is_empty():
					prev_path = sp_prev
				break

	# Left 16:9 Map / Spawn Cover Thumbnail
	var thumb_wrap := PanelContainer.new()
	thumb_wrap.clip_children = CanvasItem.CLIP_CHILDREN_AND_DRAW
	thumb_wrap.custom_minimum_size = Vector2(128, 74)
	thumb_wrap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	thumb_wrap.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_GRAPHITE, 10, 0, 0, 0, 0))
	var tex_rect := TextureRect.new()
	tex_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	tex_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tex_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	var tex := _load_tex(prev_path)
	if tex != null:
		tex_rect.texture = tex
	thumb_wrap.add_child(tex_rect)
	hb.add_child(thumb_wrap)

	var info_vb := VBoxContainer.new()
	info_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	info_vb.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	info_vb.add_theme_constant_override("separation", 5)
	hb.add_child(info_vb)

	var rname := str(r.get("name", "Room"))
	var rcode := str(r.get("code", ""))
	var is_lan := bool(r.get("is_lan", false))
	var lan_ip := str(r.get("ip", ""))
	var lan_port := int(r.get("port", LAN_SERVER_SCRIPT.DEFAULT_PORT))
	var lan_addr := "%s:%d" % [lan_ip, lan_port] if not lan_ip.is_empty() else ""
	var has_pw := bool(r.get("has_password", false))
	var allow_zip := bool(r.get("allow_local_mods", true))
	var cur_p := int(r.get("players", 0))
	var max_p := int(r.get("max_players", 5))
	var mname := _terrain_title(t_entry) if not t_entry.is_empty() else str(r.get("map_name", mid))
	var hname := str(r.get("host_name", ""))

	var title_row := HBoxContainer.new()
	title_row.add_theme_constant_override("separation", 8)
	info_vb.add_child(title_row)

	var title := Label.new()
	title.text = rname
	title.add_theme_font_override("font", RixofUI.ui_bold_font())
	title.add_theme_font_size_override("font_size", 16)
	title.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	title_row.add_child(title)

	if is_lan:
		title_row.add_child(_make_badge_pill("WI-FI LAN", Color(0.14, 0.42, 0.24, 0.90), Color(0.75, 1.0, 0.84), true))
	if not rcode.is_empty():
		title_row.add_child(_make_badge_pill(rcode, RixofUI.asphalt(0.95), RixofUI.COL_TEXT_MUTED, true))
	if has_pw:
		title_row.add_child(_make_badge_pill(Loc.t("LOCKED", "ПАРОЛЬ"), Color(0.95, 0.62, 0.14, 0.22), RixofUI.accent_text()))

	var sub_parts: PackedStringArray = [mname]
	if not r_spawn_name.is_empty():
		sub_parts.append(r_spawn_name)
	if not hname.is_empty():
		sub_parts.append(Loc.t("Host: %s", "Хост: %s") % hname)
	if is_lan and not lan_addr.is_empty():
		sub_parts.append(lan_addr)
	elif not allow_zip:
		sub_parts.append(Loc.t("Mod Hub only", "Только Mod Hub"))

	var sub := Label.new()
	sub.text = "  •  ".join(sub_parts)
	sub.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	sub.add_theme_font_size_override("font_size", 13)
	sub.add_theme_color_override("font_color", RixofUI.COL_TEXT_MUTED)
	info_vb.add_child(sub)

	var cnt_pill := PanelContainer.new()
	cnt_pill.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	cnt_pill.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.asphalt(0.95), 10, 12, 12, 6, 6))
	var cnt_lbl := Label.new()
	cnt_lbl.text = "%d / %d" % [cur_p, max_p]
	cnt_lbl.add_theme_font_override("font", RixofUI.mono_bold_font())
	cnt_lbl.add_theme_font_size_override("font_size", 15)
	cnt_lbl.add_theme_color_override("font_color", RixofUI.COL_RED if cur_p >= max_p else COL_OK)
	cnt_pill.add_child(cnt_lbl)
	hb.add_child(cnt_pill)

	var btn_join := Button.new()
	btn_join.text = Loc.t("FULL", "ПОЛНАЯ") if cur_p >= max_p else Loc.t("JOIN", "ВОЙТИ")
	btn_join.disabled = (cur_p >= max_p)
	btn_join.custom_minimum_size = Vector2(114, 44)
	btn_join.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	btn_join.add_theme_font_override("font", RixofUI.ui_bold_font())
	btn_join.add_theme_font_size_override("font_size", 14)
	RixofUI.style_accent_button(btn_join, 12, 14, 8)
	btn_join.pressed.connect(func():
		if not _ensure_valid_nick_before_action():
			return
		_hide_error()
		if has_pw:
			_pw_target_code = rcode
			_pw_target_lan_addr = lan_addr if is_lan else ""
			_pw_title_lbl.text = Loc.rf("ПАРОЛЬ: %s") % rname
			_pw_input.text = ""
			_pw_backdrop.visible = true
			_pw_input.grab_focus()
		elif is_lan and not lan_addr.is_empty():
			mp_client.join_lan_room(lan_addr, "")
		else:
			mp_client.join_room(rcode, "")
	)
	hb.add_child(btn_join)
	return card

func _on_room_error(code: String, message: String) -> void:
	if _conn_backdrop != null:
		_conn_backdrop.visible = false
	if code == "wrong_password" and (not _pw_target_code.is_empty() or not _pw_target_lan_addr.is_empty()):
		_pw_backdrop.visible = true
	_show_error(message)

func _on_room_entered(room: Dictionary, _my_id: int, _peers: Array) -> void:
	_hide_error()
	if _conn_backdrop != null:
		_conn_backdrop.visible = false
	if chat_log != null:
		chat_log.clear()
	_unread_chat = 0
	if ingame_bar != null:
		ingame_bar.visible = true
	_refresh_ingame_header(room)

func _on_room_left(_reason: String) -> void:
	if _conn_backdrop != null:
		_conn_backdrop.visible = false
	if ingame_bar != null:
		ingame_bar.visible = false
	if chat_panel != null:
		chat_panel.visible = false
	if players_panel != null:
		players_panel.visible = false

func _on_peers_changed(_peers: Dictionary, room: Dictionary) -> void:
	_refresh_ingame_header(room)
	if players_panel != null and players_panel.visible:
		_rebuild_players_panel()

func _refresh_ingame_header(room: Dictionary) -> void:
	if ingame_info_lbl == null or mp_client == null:
		return
	var rcode := str(room.get("code", ""))
	var cur_p := mp_client.remote_peers.size() + 1
	var max_p := int(room.get("max_players", 5))
	ingame_info_lbl.text = "%s • %d/%d" % [rcode, cur_p, max_p]
	if ingame_lan_badge != null:
		ingame_lan_badge.visible = mp_client.is_lan_mode
	if ingame_host_badge != null:
		ingame_host_badge.visible = mp_client.is_host
	if btn_copy_code != null:
		btn_copy_code.text = "IP" if mp_client.is_lan_mode else Loc.t("CODE", "КОД")
	if ingame_bar != null:
		var min_w := maxf(300.0, ingame_bar.get_combined_minimum_size().x + 6.0)
		ingame_bar.offset_right = 0.0
		ingame_bar.offset_left = -min_w

func _on_connection_quality_changed(state: String, detail: String) -> void:
	if ingame_dot == null or ingame_ping_lbl == null:
		return
	match state:
		"good":
			ingame_dot.color = COL_OK
		"weak":
			ingame_dot.color = RixofUI.COL_ACCENT
			if not detail.is_empty():
				ingame_ping_lbl.text = detail
				ingame_ping_lbl.add_theme_color_override("font_color", RixofUI.accent_text())
		"reconnecting":
			ingame_dot.color = RixofUI.COL_ACCENT
			ingame_ping_lbl.text = detail if not detail.is_empty() else Loc.t("RECONN...", "ПЕРЕПОДКЛ...")
			ingame_ping_lbl.add_theme_color_override("font_color", RixofUI.accent_text())
		"offline":
			ingame_dot.color = RixofUI.COL_RED
			ingame_ping_lbl.text = Loc.t("OFFLINE", "ОФЛАЙН")
			ingame_ping_lbl.add_theme_color_override("font_color", RixofUI.COL_RED)

func _on_ping_updated(rtt: int) -> void:
	if ingame_ping_lbl != null and (mp_client == null or mp_client.net_quality != "reconnecting"):
		ingame_ping_lbl.text = "%d ms" % rtt
		var col := COL_OK if rtt < 100 else (RixofUI.accent_text() if rtt < 220 else RixofUI.COL_RED)
		ingame_ping_lbl.add_theme_color_override("font_color", col)

func _on_chat_received(peer_id: int, sender: String, text: String, is_system: bool) -> void:
	if chat_log == null:
		return
	var safe_s := sender.replace("[", "(").replace("]", ")")
	var safe_t := text.replace("[", "(").replace("]", ")")
	if is_system:
		chat_log.append_text("[color=#94a3b8]• %s[/color]\n" % safe_t)
	else:
		var hex := "#fb923c" if (mp_client != null and peer_id == mp_client.my_peer_id) else "#38bdf8"
		chat_log.append_text("[color=%s][b]%s:[/b][/color] %s\n" % [hex, safe_s, safe_t])
	if chat_panel != null and not chat_panel.visible and not is_system:
		_unread_chat += 1
		if btn_chat_toggle != null:
			btn_chat_toggle.text = Loc.t("CHAT (%d)", "ЧАТ (%d)") % _unread_chat

func _show_error(msg: String) -> void:
	if error_banner != null and error_banner_lbl != null:
		error_banner_lbl.text = msg
		error_banner.visible = true

func _hide_error() -> void:
	if error_banner != null:
		error_banner.visible = false

func _apply_safe_area_margins() -> void:
	var left := 24.0; var right := 24.0; var top := 18.0; var bottom := 18.0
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
	offset_left = left; offset_right = -right; offset_top = top; offset_bottom = -bottom

func refresh_localization() -> void:
	for b in _loc_bindings:
		if b.size() >= 4 and is_instance_valid(b[0]):
			b[0].set(str(b[1]), Loc.t(str(b[2]), str(b[3])))
	Loc.apply_tree(self)
	_set_create_lan_mode(create_lan_mode)
	_refresh_toggle_visual(btn_toggle_private, private_room_on)
	_refresh_toggle_visual(btn_toggle_local_mods, allow_local_mods_on)
	_rebuild_map_cards()
	_rebuild_all_room_cards()
	_rebuild_lan_tab_rooms()
	_refresh_lan_ip_labels()
	if btn_chat_toggle != null:
		btn_chat_toggle.text = (Loc.t("CHAT (%d)", "ЧАТ (%d)") % _unread_chat) if _unread_chat > 0 else Loc.t("CHAT", "ЧАТ")
	if players_panel != null and players_panel.visible:
		_rebuild_players_panel()
