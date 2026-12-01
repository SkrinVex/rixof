extends PanelContainer
class_name MultiplayerUI

# Native Rixof Multiplayer Lobby + In-Game Room HUD & Chat.
# 100% custom Rixof styling: ZERO stock Godot OptionButtons, CheckButtons, or unstyled LineEdits!
# - Welcome Nickname prompt modal (strict 3..10 chars, letters & digits only, zero special symbols)
# - Custom styled map selector cards, segmented 2..5 player pills, custom pill toggles, styled inputs
# - Row-2 Top-Right compact in-game HUD pill (zero overlap with StatusPill/ActionPill/DamagePanel!)
# - Weak-network / reconnecting status & host badge

signal back_requested
signal nickname_changed(new_nick: String, explicit_save: bool)

const COL_BG := Color(0.07, 0.09, 0.12, 0.96)
const COL_CARD := Color(0.11, 0.14, 0.20, 0.95)
const COL_CARD_SUB := Color(0.09, 0.11, 0.16, 0.95)
const COL_INPUT_BG := Color(0.06, 0.08, 0.13, 0.98)
const COL_BORDER := Color(0.24, 0.30, 0.40, 0.80)
const COL_ACCENT := Color(0.92, 0.40, 0.12, 0.96)
const COL_ACCENT_H := Color(1.0, 0.49, 0.19, 1.0)
const COL_NEUTRAL := Color(0.16, 0.19, 0.25, 0.94)
const COL_NEUTRAL_H := Color(0.23, 0.28, 0.36, 0.98)
const COL_TEXT := Color(0.96, 0.98, 1.0)
const COL_MUTED := Color(0.68, 0.75, 0.85)
const COL_OK := Color(0.20, 0.70, 0.45, 0.95)
const COL_WARN := Color(0.95, 0.70, 0.18, 0.96)
const COL_ERR := Color(0.80, 0.24, 0.24, 0.95)

var mp_client: MultiplayerClient = null
var terrains: Array = []
var nickname_configured: bool = false

var current_tab: String = "rooms" # rooms | create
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

# Create Room custom-styled widgets (ZERO stock Godot OptionButton/CheckButton!)
var create_view: ScrollContainer = null
var room_name_input: LineEdit = null
var map_cards_grid: GridContainer = null
var _map_card_btns: Array[Button] = []
var selected_map_idx: int = 0
var _player_cnt_btns: Dictionary = {} # int -> Button
var selected_max_players: int = 5
var room_pass_input: LineEdit = null
var private_room_on: bool = false
var allow_local_mods_on: bool = true
var btn_toggle_private: Button = null
var btn_toggle_local_mods: Button = null
var btn_create_go: Button = null

# Modals
var _nick_backdrop: ColorRect = null
var _nick_modal_input: LineEdit = null
var _nick_modal_err: Label = null
var _nick_modal_count: Label = null
var _nick_modal_ok: Button = null

var _pw_backdrop: ColorRect = null
var _pw_title_lbl: Label = null
var _pw_input: LineEdit = null
var _pw_target_code: String = ""

# In-game HUD overlay (Row 2 Top-Right — zero overlap with StatusPill/ActionPill/DamagePanel!)
var nametag_layer: Control = null
var ingame_bar: PanelContainer = null
var ingame_dot: ColorRect = null
var ingame_host_badge: Label = null
var ingame_info_lbl: Label = null
var ingame_ping_lbl: Label = null
var btn_copy_code: Button = null
var btn_players_toggle: Button = null
var btn_chat_toggle: Button = null
var btn_leave_room: Button = null
var players_panel: PanelContainer = null
var players_list_vbox: VBoxContainer = null
var host_maps_section: VBoxContainer = null
var host_maps_grid: GridContainer = null
var chat_panel: PanelContainer = null
var chat_log: RichTextLabel = null
var chat_input: LineEdit = null
var btn_chat_send: Button = null
var _unread_chat: int = 0
var _filtering_nick: bool = false

func setup(p_client: MultiplayerClient, p_terrains: Array) -> void:
	mp_client = p_client
	terrains = p_terrains
	_build_lobby_ui()
	if mp_client != null:
		mp_client.rooms_loaded.connect(_on_rooms_loaded)
		mp_client.server_status_changed.connect(_on_server_status_changed)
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

func set_nickname_configured(configured: bool) -> void:
	nickname_configured = configured

func on_opened() -> void:
	if nick_input != null and mp_client != null:
		_filtering_nick = true
		nick_input.text = mp_client.nickname
		_filtering_nick = false
		_update_toolbar_nick_hint()
	_hide_error()
	if _pw_backdrop != null:
		_pw_backdrop.visible = false
	_rebuild_map_cards()
	if mp_client != null:
		mp_client.fetch_health()
		mp_client.fetch_rooms()
		# Prompt for nickname if player hasn't chosen a valid 3..10 char nickname yet!
		if not nickname_configured or not mp_client.has_valid_nickname():
			_open_nickname_modal()

func get_active_scroll() -> ScrollContainer:
	return rooms_scroll if current_tab == "rooms" else create_view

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

	# 2. Compact Row-2 Top-Right Pill (below ActionPill, ZERO overlap with StatusPill/ActionPill/DamagePanel!)
	ingame_bar = PanelContainer.new()
	ingame_bar.name = "MultiplayerHUDPill"
	ingame_bar.visible = false
	ingame_bar.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	ingame_bar.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	ingame_bar.offset_top = 62.0
	ingame_bar.offset_bottom = 98.0
	ingame_bar.offset_right = 0.0
	ingame_bar.offset_left = -410.0
	_apply_panel_style(ingame_bar, Color(0.06, 0.08, 0.11, 0.88), COL_BORDER, 10, 10, 4, 1)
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

	ingame_host_badge = Label.new()
	ingame_host_badge.text = Loc.rf("ХОСТ")
	ingame_host_badge.visible = false
	ingame_host_badge.add_theme_font_size_override("font_size", 11)
	ingame_host_badge.add_theme_color_override("font_color", COL_WARN)
	hb.add_child(ingame_host_badge)

	ingame_info_lbl = Label.new()
	ingame_info_lbl.text = "RX-0000 • 1/5"
	ingame_info_lbl.add_theme_font_size_override("font_size", 13)
	ingame_info_lbl.add_theme_color_override("font_color", COL_TEXT)
	hb.add_child(ingame_info_lbl)

	ingame_ping_lbl = Label.new()
	ingame_ping_lbl.text = "-- ms"
	ingame_ping_lbl.add_theme_font_size_override("font_size", 12)
	ingame_ping_lbl.add_theme_color_override("font_color", COL_MUTED)
	hb.add_child(ingame_ping_lbl)

	btn_copy_code = Button.new()
	btn_copy_code.text = Loc.rf("КОД")
	btn_copy_code.custom_minimum_size = Vector2(50, 28)
	btn_copy_code.focus_mode = Control.FOCUS_NONE
	btn_copy_code.add_theme_font_size_override("font_size", 12)
	_style_btn(btn_copy_code, COL_NEUTRAL, COL_NEUTRAL_H, 7, 8, 2)
	btn_copy_code.pressed.connect(_on_copy_code_pressed)
	hb.add_child(btn_copy_code)

	btn_players_toggle = Button.new()
	btn_players_toggle.name = "BtnMPPlayersPanel"
	btn_players_toggle.text = Loc.rf("ИГРОКИ")
	btn_players_toggle.custom_minimum_size = Vector2(68, 28)
	btn_players_toggle.focus_mode = Control.FOCUS_NONE
	btn_players_toggle.add_theme_font_size_override("font_size", 12)
	_style_btn(btn_players_toggle, COL_NEUTRAL, COL_NEUTRAL_H, 7, 8, 2)
	btn_players_toggle.pressed.connect(toggle_players_panel)
	hb.add_child(btn_players_toggle)

	btn_chat_toggle = Button.new()
	btn_chat_toggle.text = Loc.rf("ЧАТ")
	btn_chat_toggle.custom_minimum_size = Vector2(56, 28)
	btn_chat_toggle.focus_mode = Control.FOCUS_NONE
	btn_chat_toggle.add_theme_font_size_override("font_size", 12)
	_style_btn(btn_chat_toggle, COL_NEUTRAL, COL_NEUTRAL_H, 7, 8, 2)
	btn_chat_toggle.pressed.connect(toggle_chat)
	hb.add_child(btn_chat_toggle)

	btn_leave_room = Button.new()
	btn_leave_room.text = Loc.rf("ВЫЙТИ")
	btn_leave_room.custom_minimum_size = Vector2(64, 28)
	btn_leave_room.focus_mode = Control.FOCUS_NONE
	btn_leave_room.add_theme_font_size_override("font_size", 12)
	_style_btn(btn_leave_room, COL_ERR, COL_ERR.lightened(0.12), 7, 8, 2)
	btn_leave_room.pressed.connect(func():
		if mp_client != null:
			mp_client.leave_room(Loc.rf("Вы покинули комнату."))
	)
	hb.add_child(btn_leave_room)

	# 3. Compact styled Chat Drawer directly below the Row-2 Top-Right MP pill (zero overlap!)
	chat_panel = PanelContainer.new()
	chat_panel.name = "MultiplayerChatPanel"
	chat_panel.visible = false
	chat_panel.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	chat_panel.offset_right = 0.0
	chat_panel.offset_left = -350.0
	chat_panel.offset_top = 106.0
	chat_panel.offset_bottom = 306.0
	_apply_panel_style(chat_panel, Color(0.06, 0.08, 0.12, 0.92), COL_BORDER, 12, 10, 10, 1)
	hud_root.add_child(chat_panel)

	var cvb := VBoxContainer.new()
	cvb.add_theme_constant_override("separation", 6)
	chat_panel.add_child(cvb)

	chat_log = RichTextLabel.new()
	chat_log.bbcode_enabled = true
	chat_log.scroll_following = true
	chat_log.size_flags_vertical = Control.SIZE_EXPAND_FILL
	chat_log.add_theme_font_size_override("normal_font_size", 13)
	chat_log.add_theme_color_override("default_color", COL_TEXT)
	cvb.add_child(chat_log)

	var cin_hb := HBoxContainer.new()
	cin_hb.add_theme_constant_override("separation", 6)
	cvb.add_child(cin_hb)

	chat_input = LineEdit.new()
	chat_input.placeholder_text = Loc.rf("Сообщение...")
	chat_input.max_length = 200
	chat_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	chat_input.custom_minimum_size = Vector2(0, 34)
	_style_input(chat_input, 8)
	chat_input.text_submitted.connect(func(_t: String): _send_chat_from_input())
	cin_hb.add_child(chat_input)

	btn_chat_send = Button.new()
	btn_chat_send.text = Loc.rf("ОТПР.")
	btn_chat_send.custom_minimum_size = Vector2(68, 34)
	btn_chat_send.focus_mode = Control.FOCUS_NONE
	_style_btn(btn_chat_send, COL_ACCENT, COL_ACCENT_H, 8, 8, 4)
	btn_chat_send.pressed.connect(_send_chat_from_input)
	cin_hb.add_child(btn_chat_send)

	# 4. Room Players & Host Management Drawer (clean dark-graphite panel, ZERO colored borders!)
	players_panel = PanelContainer.new()
	players_panel.name = "MultiplayerPlayersPanel"
	players_panel.visible = false
	players_panel.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	players_panel.offset_right = 0.0
	players_panel.offset_left = -360.0
	players_panel.offset_top = 106.0
	players_panel.offset_bottom = 420.0
	_apply_panel_style(players_panel, Color(0.06, 0.08, 0.12, 0.94), COL_BORDER, 12, 12, 12, 1)
	hud_root.add_child(players_panel)

	var p_scroll := ScrollContainer.new()
	p_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	p_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	players_panel.add_child(p_scroll)

	var p_root := VBoxContainer.new()
	p_root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	p_root.add_theme_constant_override("separation", 10)
	p_scroll.add_child(p_root)

	var p_hdr := Label.new()
	p_hdr.text = Loc.rf("УЧАСТНИКИ КОМНАТЫ")
	p_hdr.add_theme_font_size_override("font_size", 12)
	p_hdr.add_theme_color_override("font_color", COL_MUTED)
	p_root.add_child(p_hdr)

	players_list_vbox = VBoxContainer.new()
	players_list_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	players_list_vbox.add_theme_constant_override("separation", 6)
	p_root.add_child(players_list_vbox)

	host_maps_section = VBoxContainer.new()
	host_maps_section.visible = false
	host_maps_section.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	host_maps_section.add_theme_constant_override("separation", 6)
	p_root.add_child(host_maps_section)

	var m_hdr := Label.new()
	m_hdr.text = Loc.rf("СМЕНА КАРТЫ (ХОСТ)")
	m_hdr.add_theme_font_size_override("font_size", 12)
	m_hdr.add_theme_color_override("font_color", COL_MUTED)
	host_maps_section.add_child(m_hdr)

	host_maps_grid = GridContainer.new()
	host_maps_grid.columns = 2
	host_maps_grid.add_theme_constant_override("h_separation", 6)
	host_maps_grid.add_theme_constant_override("v_separation", 6)
	host_maps_section.add_child(host_maps_grid)

func toggle_players_panel() -> void:
	if players_panel == null:
		return
	players_panel.visible = not players_panel.visible
	if players_panel.visible:
		if chat_panel != null and chat_panel.visible:
			toggle_chat()
		_rebuild_players_panel()
		_style_btn(btn_players_toggle, COL_ACCENT, COL_ACCENT_H, 7, 8, 2)
	else:
		_style_btn(btn_players_toggle, COL_NEUTRAL, COL_NEUTRAL_H, 7, 8, 2)

func _rebuild_players_panel() -> void:
	if players_list_vbox == null or mp_client == null:
		return
	for c in players_list_vbox.get_children():
		c.queue_free()

	# Local player row
	var self_card := PanelContainer.new()
	_apply_panel_style(self_card, COL_CARD_SUB, COL_BORDER, 8, 10, 6, 1)
	var shb := HBoxContainer.new()
	shb.add_theme_constant_override("separation", 8)
	self_card.add_child(shb)
	var slbl := Label.new()
	slbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slbl.text = Loc.rf("%s  (Вы)%s") % [mp_client.nickname, Loc.rf("  • ХОСТ") if mp_client.is_host else ""]
	slbl.add_theme_font_size_override("font_size", 13)
	slbl.add_theme_color_override("font_color", COL_TEXT)
	shb.add_child(slbl)
	players_list_vbox.add_child(self_card)

	# Remote peers
	var pids := mp_client.remote_peers.keys()
	pids.sort()
	for pid in pids:
		var rp: Dictionary = mp_client.remote_peers[pid]
		var card := PanelContainer.new()
		_apply_panel_style(card, COL_CARD_SUB, COL_BORDER, 8, 10, 6, 1)
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 8)
		card.add_child(hb)

		var vb := VBoxContainer.new()
		vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		vb.add_theme_constant_override("separation", 1)
		hb.add_child(vb)

		var nlbl := Label.new()
		nlbl.text = "%s%s" % [str(rp.get("nickname", "Driver")), Loc.rf("  • ХОСТ") if bool(rp.get("is_host", false)) else ""]
		nlbl.add_theme_font_size_override("font_size", 13)
		nlbl.add_theme_color_override("font_color", COL_TEXT)
		vb.add_child(nlbl)

		var vdesc: Variant = rp.get("vehicle", {})
		var vname := str((vdesc as Dictionary).get("display_name", "—")) if vdesc is Dictionary else "—"
		var vlbl := Label.new()
		vlbl.text = vname
		vlbl.add_theme_font_size_override("font_size", 11)
		vlbl.add_theme_color_override("font_color", COL_MUTED)
		vb.add_child(vlbl)

		if mp_client.is_host:
			var bkick := Button.new()
			bkick.text = Loc.rf("КИК")
			bkick.custom_minimum_size = Vector2(54, 28)
			bkick.focus_mode = Control.FOCUS_NONE
			bkick.add_theme_font_size_override("font_size", 11)
			_style_btn(bkick, COL_ERR, COL_ERR.lightened(0.12), 7, 8, 2)
			var target_id := int(pid)
			bkick.pressed.connect(func():
				if mp_client != null:
					mp_client.kick_peer(target_id)
			)
			hb.add_child(bkick)
		players_list_vbox.add_child(card)

	# Host-only Map Switcher Grid
	if host_maps_section != null and host_maps_grid != null:
		host_maps_section.visible = mp_client.is_host
		for c in host_maps_grid.get_children():
			c.queue_free()
		if mp_client.is_host:
			var cur_mid := str(mp_client.current_room.get("map_id", ""))
			for t in terrains:
				var tid := str(t.get("id", ""))
				var tname := str(t.get("name", tid))
				var mb := Button.new()
				mb.text = tname
				mb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				mb.custom_minimum_size = Vector2(0, 34)
				mb.focus_mode = Control.FOCUS_NONE
				mb.add_theme_font_size_override("font_size", 12)
				var is_cur := (tid == cur_mid)
				_style_btn(mb, COL_ACCENT if is_cur else COL_NEUTRAL, COL_ACCENT_H if is_cur else COL_NEUTRAL_H, 8, 8, 4)
				mb.disabled = is_cur
				mb.pressed.connect(func():
					if mp_client != null:
						mp_client.change_map(tid, tname)
						toggle_players_panel()
				)
				host_maps_grid.add_child(mb)

func toggle_chat() -> void:
	if chat_panel == null:
		return
	chat_panel.visible = not chat_panel.visible
	if chat_panel.visible:
		if players_panel != null and players_panel.visible:
			toggle_players_panel()
		_unread_chat = 0
		btn_chat_toggle.text = Loc.rf("ЧАТ")
		_style_btn(btn_chat_toggle, COL_ACCENT, COL_ACCENT_H, 7, 8, 2)
	else:
		_style_btn(btn_chat_toggle, COL_NEUTRAL, COL_NEUTRAL_H, 7, 8, 2)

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
	var code := str(mp_client.current_room.get("code", ""))
	if not code.is_empty():
		DisplayServer.clipboard_set(code)
		if mp_client.show_toast_fn.is_valid():
			mp_client.show_toast_fn.call(Loc.rf("Код скопирован: %s") % code)

func _build_lobby_ui() -> void:
	name = "MultiplayerPanel"
	visible = false
	set_anchors_preset(Control.PRESET_FULL_RECT)
	_apply_safe_area_margins()
	if get_viewport() != null and not get_viewport().size_changed.is_connected(_apply_safe_area_margins):
		get_viewport().size_changed.connect(_apply_safe_area_margins)
	_apply_panel_style(self, COL_BG, COL_BORDER, 16, 20, 16, 2)

	var root_vb := VBoxContainer.new()
	root_vb.add_theme_constant_override("separation", 12)
	add_child(root_vb)

	# Header
	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 10)
	root_vb.add_child(hdr)

	var accent_bar := ColorRect.new()
	accent_bar.custom_minimum_size = Vector2(5, 32)
	accent_bar.color = COL_ACCENT
	hdr.add_child(accent_bar)

	var title_lbl := Label.new()
	title_lbl.text = Loc.rf("МУЛЬТИПЛЕЕР")
	title_lbl.add_theme_font_size_override("font_size", 22)
	title_lbl.add_theme_color_override("font_color", COL_TEXT)
	hdr.add_child(title_lbl)

	var beta_pill := PanelContainer.new()
	beta_pill.name = "MultiplayerBetaBadge"
	beta_pill.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var beta_sb := StyleBoxFlat.new()
	beta_sb.bg_color = Color(0.95, 0.62, 0.12, 0.22)
	beta_sb.border_color = Color(0.98, 0.68, 0.18, 0.88)
	beta_sb.set_border_width_all(1)
	beta_sb.set_corner_radius_all(6)
	beta_sb.content_margin_left = 7
	beta_sb.content_margin_right = 7
	beta_sb.content_margin_top = 2
	beta_sb.content_margin_bottom = 2
	beta_pill.add_theme_stylebox_override("panel", beta_sb)
	var beta_lbl := Label.new()
	beta_lbl.text = "BETA"
	beta_lbl.add_theme_font_size_override("font_size", 11)
	beta_lbl.add_theme_color_override("font_color", Color(1.0, 0.78, 0.28))
	beta_pill.add_child(beta_lbl)
	hdr.add_child(beta_pill)

	var tabs_hb := HBoxContainer.new()
	tabs_hb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tabs_hb.add_theme_constant_override("separation", 8)
	hdr.add_child(tabs_hb)

	for spec in [["rooms", Loc.rf("КОМНАТЫ")], ["create", Loc.rf("СОЗДАТЬ КОМНАТУ")]]:
		var tb := Button.new()
		tb.name = "BtnMPTab_" + str(spec[0])
		tb.text = str(spec[1])
		tb.custom_minimum_size = Vector2(146, 42)
		tb.add_theme_font_size_override("font_size", 14)
		_style_btn(tb, COL_ACCENT if spec[0] == "rooms" else COL_NEUTRAL, COL_ACCENT_H if spec[0] == "rooms" else COL_NEUTRAL_H, 9)
		tb.pressed.connect(switch_tab.bind(str(spec[0])))
		tabs_hb.add_child(tb)
		tab_buttons[str(spec[0])] = tb

	status_pill_lbl = Label.new()
	status_pill_lbl.text = Loc.rf("ПРОВЕРКА...")
	status_pill_lbl.add_theme_font_size_override("font_size", 13)
	status_pill_lbl.add_theme_color_override("font_color", COL_MUTED)
	hdr.add_child(status_pill_lbl)

	var btn_back := Button.new()
	btn_back.name = "BtnMPBack"
	btn_back.text = Loc.rf("НАЗАД")
	btn_back.custom_minimum_size = Vector2(106, 42)
	btn_back.add_theme_font_size_override("font_size", 14)
	_style_btn(btn_back, COL_NEUTRAL, COL_NEUTRAL_H, 9)
	btn_back.pressed.connect(func(): back_requested.emit())
	hdr.add_child(btn_back)

	# Profile + Join-by-code toolbar (all custom styled inputs!)
	var bar := PanelContainer.new()
	_apply_panel_style(bar, COL_CARD_SUB, COL_BORDER, 10, 12, 8, 1)
	root_vb.add_child(bar)

	var bar_hb := HBoxContainer.new()
	bar_hb.add_theme_constant_override("separation", 10)
	bar.add_child(bar_hb)

	var nick_lbl := Label.new()
	nick_lbl.text = Loc.rf("НИК:")
	nick_lbl.add_theme_font_size_override("font_size", 13)
	nick_lbl.add_theme_color_override("font_color", COL_MUTED)
	bar_hb.add_child(nick_lbl)

	nick_input = LineEdit.new()
	nick_input.name = "MPNickInput"
	nick_input.placeholder_text = Loc.rf("3–10 символов")
	nick_input.max_length = MultiplayerClient.NICK_MAX_LEN
	nick_input.custom_minimum_size = Vector2(165, 38)
	_style_input(nick_input, 8)
	nick_input.text_changed.connect(_on_toolbar_nick_changed)
	bar_hb.add_child(nick_input)

	nick_hint_lbl = Label.new()
	nick_hint_lbl.text = Loc.rf("3–10 букв/цифр")
	nick_hint_lbl.add_theme_font_size_override("font_size", 11)
	nick_hint_lbl.add_theme_color_override("font_color", COL_MUTED)
	bar_hb.add_child(nick_hint_lbl)

	var sp := Control.new()
	sp.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar_hb.add_child(sp)

	code_input = LineEdit.new()
	code_input.name = "MPCodeInput"
	code_input.placeholder_text = Loc.rf("Код (RX-XXXX)")
	code_input.max_length = 12
	code_input.custom_minimum_size = Vector2(160, 38)
	_style_input(code_input, 8)
	bar_hb.add_child(code_input)

	btn_join_code = Button.new()
	btn_join_code.name = "BtnMPJoinCode"
	btn_join_code.text = Loc.rf("ВОЙТИ ПО КОДУ")
	btn_join_code.custom_minimum_size = Vector2(138, 38)
	btn_join_code.add_theme_font_size_override("font_size", 13)
	_style_btn(btn_join_code, COL_ACCENT, COL_ACCENT_H, 8)
	btn_join_code.pressed.connect(func():
		if not _ensure_valid_nick_before_action():
			return
		_hide_error()
		mp_client.join_room(code_input.text, "")
	)
	bar_hb.add_child(btn_join_code)

	btn_refresh = Button.new()
	btn_refresh.name = "BtnMPRefresh"
	btn_refresh.text = Loc.rf("ОБНОВИТЬ")
	btn_refresh.custom_minimum_size = Vector2(100, 38)
	btn_refresh.add_theme_font_size_override("font_size", 13)
	_style_btn(btn_refresh, COL_NEUTRAL, COL_NEUTRAL_H, 8)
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
	_apply_panel_style(error_banner, Color(0.24, 0.11, 0.12, 0.94), COL_BORDER, 9, 12, 8, 1)
	root_vb.add_child(error_banner)

	error_banner_lbl = Label.new()
	error_banner_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	error_banner_lbl.add_theme_font_size_override("font_size", 14)
	error_banner_lbl.add_theme_color_override("font_color", Color(1.0, 0.85, 0.85))
	error_banner.add_child(error_banner_lbl)

	# Tab 1: Public Rooms List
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
	rooms_list_vbox.add_theme_constant_override("separation", 8)
	rooms_scroll.add_child(rooms_list_vbox)

	empty_rooms_lbl = Label.new()
	empty_rooms_lbl.text = Loc.rf("Активных публичных комнат пока нет.\nНажмите «СОЗДАТЬ КОМНАТУ», чтобы начать сессию до 5 игроков!")
	empty_rooms_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	empty_rooms_lbl.add_theme_font_size_override("font_size", 15)
	empty_rooms_lbl.add_theme_color_override("font_color", COL_MUTED)
	rooms_list_vbox.add_child(empty_rooms_lbl)

	# Tab 2: Create Room Form (100% custom Rixof styling — ZERO stock Godot widgets!)
	create_view = ScrollContainer.new()
	create_view.visible = false
	create_view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	create_view.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	root_vb.add_child(create_view)

	var form_card := PanelContainer.new()
	form_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_apply_panel_style(form_card, COL_CARD, COL_BORDER, 12, 20, 18, 1)
	create_view.add_child(form_card)

	var fvb := VBoxContainer.new()
	fvb.add_theme_constant_override("separation", 14)
	form_card.add_child(fvb)

	# Room name (styled LineEdit)
	room_name_input = LineEdit.new()
	room_name_input.name = "MPRoomNameInput"
	room_name_input.placeholder_text = Loc.rf("Название комнаты (например: Rixof Drift)")
	room_name_input.text = "Rixof Room"
	room_name_input.max_length = 40
	room_name_input.custom_minimum_size = Vector2(0, 44)
	_style_input(room_name_input, 9)
	fvb.add_child(_make_form_row(Loc.rf("НАЗВАНИЕ КОМНАТЫ"), room_name_input))

	# Custom stylized Map Selector Card Grid (replaces Godot OptionButton!)
	map_cards_grid = GridContainer.new()
	map_cards_grid.name = "MPMapCardsGrid"
	map_cards_grid.columns = 2
	map_cards_grid.add_theme_constant_override("h_separation", 10)
	map_cards_grid.add_theme_constant_override("v_separation", 10)
	fvb.add_child(_make_form_row(Loc.rf("ВЫБОР КАРТЫ"), map_cards_grid))

	# Custom segmented Max Players pill selector (2..5, replaces Godot OptionButton!)
	var max_hb := HBoxContainer.new()
	max_hb.name = "MPMaxPlayersBar"
	max_hb.add_theme_constant_override("separation", 8)
	for n in [2, 3, 4, 5]:
		var pb := Button.new()
		pb.name = "BtnMPMax_%d" % n
		pb.text = Loc.rf("%d ИГР.") % n
		pb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		pb.custom_minimum_size = Vector2(0, 42)
		pb.add_theme_font_size_override("font_size", 14)
		pb.pressed.connect(_select_max_players.bind(n))
		max_hb.add_child(pb)
		_player_cnt_btns[n] = pb
	_select_max_players(5)
	fvb.add_child(_make_form_row(Loc.rf("МАКС. ИГРОКОВ"), max_hb))

	# Password (styled LineEdit)
	room_pass_input = LineEdit.new()
	room_pass_input.name = "MPRoomPassInput"
	room_pass_input.placeholder_text = Loc.rf("Необязательно — оставьте пустым для открытой комнаты")
	room_pass_input.secret = true
	room_pass_input.max_length = 32
	room_pass_input.custom_minimum_size = Vector2(0, 44)
	_style_input(room_pass_input, 9)
	fvb.add_child(_make_form_row(Loc.rf("ПАРОЛЬ КОМНАТЫ"), room_pass_input))

	# Custom styled Pill Toggle Cards (replaces stock Godot CheckButton!)
	var toggles_grid := GridContainer.new()
	toggles_grid.columns = 2
	toggles_grid.add_theme_constant_override("h_separation", 12)
	toggles_grid.add_theme_constant_override("v_separation", 10)
	fvb.add_child(toggles_grid)

	var priv_res := _make_styled_toggle_card(Loc.rf("ПРИВАТНАЯ КОМНАТА"), Loc.rf("Скрыта из списка, вход только по коду"), private_room_on, func():
		private_room_on = not private_room_on
		_refresh_toggle_visual(btn_toggle_private, private_room_on)
	)
	btn_toggle_private = priv_res["btn"]
	btn_toggle_private.name = "BtnMPTogglePrivate"
	toggles_grid.add_child(priv_res["card"])

	var zip_res := _make_styled_toggle_card(Loc.rf("ЛОКАЛЬНЫЕ ZIP-МОДЫ"), Loc.rf("У других игроков прокси или свой архив"), allow_local_mods_on, func():
		allow_local_mods_on = not allow_local_mods_on
		_refresh_toggle_visual(btn_toggle_local_mods, allow_local_mods_on)
	)
	btn_toggle_local_mods = zip_res["btn"]
	btn_toggle_local_mods.name = "BtnMPToggleLocalMods"
	toggles_grid.add_child(zip_res["card"])

	var hint := Label.new()
	hint.text = Loc.rf("Моды из Rixof Mod Hub синхронизируются автоматически в фоне. При выходе хоста права автоматически передаются следующему игроку.")
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_font_size_override("font_size", 13)
	hint.add_theme_color_override("font_color", COL_MUTED)
	fvb.add_child(hint)

	btn_create_go = Button.new()
	btn_create_go.name = "BtnMPCreateGo"
	btn_create_go.text = Loc.rf("СОЗДАТЬ И ВОЙТИ")
	btn_create_go.custom_minimum_size = Vector2(240, 48)
	btn_create_go.add_theme_font_size_override("font_size", 16)
	_style_btn(btn_create_go, COL_ACCENT, COL_ACCENT_H, 10)
	btn_create_go.pressed.connect(_on_create_submit)
	fvb.add_child(btn_create_go)

	# Modals (Welcome Nickname + Password)
	_build_password_modal()
	_build_nickname_modal()
	_rebuild_map_cards()

func _make_form_row(label_txt: String, ctrl: Control) -> VBoxContainer:
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 6)
	var lbl := Label.new()
	lbl.text = label_txt
	lbl.add_theme_font_size_override("font_size", 12)
	lbl.add_theme_color_override("font_color", COL_MUTED)
	vb.add_child(lbl)
	vb.add_child(ctrl)
	return vb

func _make_styled_toggle_card(title: String, subtitle: String, initial_on: bool, on_toggle: Callable) -> Dictionary:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_apply_panel_style(card, COL_CARD_SUB, COL_BORDER, 10, 12, 10, 1)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 10)
	card.add_child(hb)

	var tvb := VBoxContainer.new()
	tvb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tvb.add_theme_constant_override("separation", 2)
	hb.add_child(tvb)

	var tlbl := Label.new()
	tlbl.text = title
	tlbl.add_theme_font_size_override("font_size", 13)
	tlbl.add_theme_color_override("font_color", COL_TEXT)
	tvb.add_child(tlbl)

	var slbl := Label.new()
	slbl.text = subtitle
	slbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	slbl.add_theme_font_size_override("font_size", 11)
	slbl.add_theme_color_override("font_color", COL_MUTED)
	tvb.add_child(slbl)

	var btn := Button.new()
	btn.custom_minimum_size = Vector2(78, 36)
	btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	btn.add_theme_font_size_override("font_size", 13)
	btn.pressed.connect(on_toggle)
	_refresh_toggle_visual(btn, initial_on)
	hb.add_child(btn)
	return {"card": card, "btn": btn}

func _refresh_toggle_visual(btn: Button, is_on: bool) -> void:
	if btn == null:
		return
	btn.text = Loc.rf("ВКЛ") if is_on else Loc.rf("ВЫКЛ")
	_style_btn(btn, COL_OK if is_on else COL_NEUTRAL, COL_OK.lightened(0.1) if is_on else COL_NEUTRAL_H, 8, 10, 5)

func _select_max_players(n: int) -> void:
	selected_max_players = clampi(n, 2, 5)
	for k in _player_cnt_btns.keys():
		var b: Button = _player_cnt_btns[k]
		var act := (int(k) == selected_max_players)
		_style_btn(b, COL_ACCENT if act else COL_NEUTRAL, COL_ACCENT_H if act else COL_NEUTRAL_H, 8)

func _rebuild_map_cards() -> void:
	if map_cards_grid == null:
		return
	for ch in map_cards_grid.get_children():
		ch.queue_free()
	_map_card_btns.clear()
	if terrains.is_empty():
		return
	selected_map_idx = clampi(selected_map_idx, 0, terrains.size() - 1)
	for i in range(terrains.size()):
		var t: Dictionary = terrains[i]
		var mname := str(t.get("name", t.get("id", "Map")))
		var b := Button.new()
		b.name = "BtnMPMap_%d" % i
		b.text = mname
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.custom_minimum_size = Vector2(0, 46)
		b.add_theme_font_size_override("font_size", 14)
		b.pressed.connect(_select_map_idx.bind(i))
		map_cards_grid.add_child(b)
		_map_card_btns.append(b)
	_select_map_idx(selected_map_idx)

func _select_map_idx(idx: int) -> void:
	if terrains.is_empty():
		return
	selected_map_idx = clampi(idx, 0, terrains.size() - 1)
	for i in range(_map_card_btns.size()):
		var b := _map_card_btns[i]
		var act := (i == selected_map_idx)
		_style_btn(b, COL_ACCENT if act else COL_CARD_SUB, COL_ACCENT_H if act else COL_NEUTRAL_H, 9, 12, 8)

func _build_nickname_modal() -> void:
	_nick_backdrop = ColorRect.new()
	_nick_backdrop.name = "MPNicknameModal"
	_nick_backdrop.visible = false
	_nick_backdrop.color = Color(0.0, 0.0, 0.0, 0.72)
	_nick_backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(_nick_backdrop)

	var card := PanelContainer.new()
	card.set_anchors_preset(Control.PRESET_CENTER)
	card.offset_left = -230.0; card.offset_right = 230.0
	card.offset_top = -132.0; card.offset_bottom = 132.0
	_apply_panel_style(card, COL_CARD, COL_BORDER, 14, 22, 18, 1)
	_nick_backdrop.add_child(card)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 10)
	card.add_child(vb)

	var title := Label.new()
	title.text = Loc.rf("ВАШ НИКНЕЙМ В МУЛЬТИПЛЕЕРЕ")
	title.add_theme_font_size_override("font_size", 17)
	title.add_theme_color_override("font_color", COL_TEXT)
	vb.add_child(title)

	var sub := Label.new()
	sub.text = Loc.rf("От 3 до 10 символов. Только буквы и цифры — без пробелов и спецсимволов.")
	sub.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	sub.add_theme_font_size_override("font_size", 13)
	sub.add_theme_color_override("font_color", COL_MUTED)
	vb.add_child(sub)

	var in_hb := HBoxContainer.new()
	in_hb.add_theme_constant_override("separation", 8)
	vb.add_child(in_hb)

	_nick_modal_input = LineEdit.new()
	_nick_modal_input.name = "MPNickModalInput"
	_nick_modal_input.placeholder_text = Loc.rf("Например: Racer77")
	_nick_modal_input.max_length = MultiplayerClient.NICK_MAX_LEN
	_nick_modal_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_nick_modal_input.custom_minimum_size = Vector2(0, 44)
	_style_input(_nick_modal_input, 9)
	_nick_modal_input.text_changed.connect(_on_modal_nick_changed)
	_nick_modal_input.text_submitted.connect(func(_t: String): _confirm_nickname_modal())
	in_hb.add_child(_nick_modal_input)

	_nick_modal_count = Label.new()
	_nick_modal_count.text = "0/10"
	_nick_modal_count.custom_minimum_size = Vector2(44, 0)
	_nick_modal_count.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_nick_modal_count.add_theme_font_size_override("font_size", 13)
	_nick_modal_count.add_theme_color_override("font_color", COL_MUTED)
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
	btn_back.text = Loc.rf("НАЗАД")
	btn_back.custom_minimum_size = Vector2(104, 40)
	_style_btn(btn_back, COL_NEUTRAL, COL_NEUTRAL_H, 8)
	btn_back.pressed.connect(func():
		_nick_backdrop.visible = false
		if not nickname_configured:
			back_requested.emit()
	)
	hb.add_child(btn_back)

	_nick_modal_ok = Button.new()
	_nick_modal_ok.name = "BtnMPNickConfirm"
	_nick_modal_ok.text = Loc.rf("ПРОДОЛЖИТЬ")
	_nick_modal_ok.custom_minimum_size = Vector2(142, 40)
	_style_btn(_nick_modal_ok, COL_ACCENT, COL_ACCENT_H, 8)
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
	_nick_modal_count.add_theme_color_override("font_color", COL_OK if bool(v["ok"]) else COL_MUTED)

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
	nick_hint_lbl.add_theme_color_override("font_color", COL_OK if ok else COL_WARN)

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
	_pw_backdrop.color = Color(0.0, 0.0, 0.0, 0.68)
	_pw_backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(_pw_backdrop)

	var card := PanelContainer.new()
	card.set_anchors_preset(Control.PRESET_CENTER)
	card.offset_left = -210.0; card.offset_right = 210.0
	card.offset_top = -105.0; card.offset_bottom = 105.0
	_apply_panel_style(card, COL_CARD, COL_BORDER, 14, 18, 16, 1)
	_pw_backdrop.add_child(card)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 10)
	card.add_child(vb)

	_pw_title_lbl = Label.new()
	_pw_title_lbl.text = Loc.rf("ПАРОЛЬ КОМНАТЫ")
	_pw_title_lbl.add_theme_font_size_override("font_size", 17)
	_pw_title_lbl.add_theme_color_override("font_color", COL_TEXT)
	vb.add_child(_pw_title_lbl)

	_pw_input = LineEdit.new()
	_pw_input.placeholder_text = Loc.rf("Введите пароль")
	_pw_input.secret = true
	_pw_input.custom_minimum_size = Vector2(0, 42)
	_style_input(_pw_input, 9)
	vb.add_child(_pw_input)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 10)
	hb.alignment = BoxContainer.ALIGNMENT_END
	vb.add_child(hb)

	var btn_cancel := Button.new()
	btn_cancel.text = Loc.rf("ОТМЕНА")
	btn_cancel.custom_minimum_size = Vector2(100, 38)
	_style_btn(btn_cancel, COL_NEUTRAL, COL_NEUTRAL_H, 8)
	btn_cancel.pressed.connect(func(): _pw_backdrop.visible = false)
	hb.add_child(btn_cancel)

	var btn_ok := Button.new()
	btn_ok.text = Loc.rf("ВОЙТИ")
	btn_ok.custom_minimum_size = Vector2(100, 38)
	_style_btn(btn_ok, COL_ACCENT, COL_ACCENT_H, 8)
	btn_ok.pressed.connect(func():
		_pw_backdrop.visible = false
		if _ensure_valid_nick_before_action():
			mp_client.join_room(_pw_target_code, _pw_input.text)
	)
	hb.add_child(btn_ok)

func switch_tab(tab_key: String) -> void:
	current_tab = tab_key
	for k in tab_buttons.keys():
		var b: Button = tab_buttons[k]
		_style_btn(b, COL_ACCENT if k == tab_key else COL_NEUTRAL, COL_ACCENT_H if k == tab_key else COL_NEUTRAL_H, 9)
	rooms_view.visible = (tab_key == "rooms")
	create_view.visible = (tab_key == "create")
	if tab_key == "rooms" and mp_client != null:
		mp_client.fetch_rooms()

func _on_create_submit() -> void:
	if not _ensure_valid_nick_before_action():
		return
	_hide_error()
	var map_id := "nlabs_cm05"
	var map_name := "N-Labs 0.5"
	if selected_map_idx >= 0 and selected_map_idx < terrains.size():
		map_id = str(terrains[selected_map_idx].get("id", map_id))
		map_name = str(terrains[selected_map_idx].get("name", map_name))
	mp_client.create_room({
		"name": room_name_input.text.strip_edges(),
		"map_id": map_id,
		"map_name": map_name,
		"max_players": selected_max_players,
		"password": room_pass_input.text,
		"is_private": private_room_on,
		"allow_local_mods": allow_local_mods_on,
	})

func _on_server_status_changed(online: bool, players: int, rooms: int, err: String) -> void:
	if status_pill_lbl == null:
		return
	if online:
		status_pill_lbl.text = Loc.rf("ОНЛАЙН • %d игр. • %d комн.") % [players, rooms]
		status_pill_lbl.add_theme_color_override("font_color", COL_OK)
	else:
		status_pill_lbl.text = Loc.rf("ОФЛАЙН")
		status_pill_lbl.add_theme_color_override("font_color", COL_ERR)
		if not err.is_empty():
			_show_error(err)

func _on_rooms_loaded(ok: bool, rooms: Array, err: String) -> void:
	if rooms_list_vbox == null:
		return
	for ch in rooms_list_vbox.get_children():
		if ch != empty_rooms_lbl:
			ch.queue_free()
	if not ok:
		empty_rooms_lbl.visible = true
		empty_rooms_lbl.text = err if not err.is_empty() else Loc.rf("Нет подключения к серверу. Нажмите «ОБНОВИТЬ».")
		return
	if rooms.is_empty():
		empty_rooms_lbl.visible = true
		empty_rooms_lbl.text = Loc.rf("Активных публичных комнат пока нет.\nНажмите «СОЗДАТЬ КОМНАТУ», чтобы начать сессию до 5 игроков!")
		return
	empty_rooms_lbl.visible = false
	for r in rooms:
		if r is Dictionary:
			rooms_list_vbox.add_child(_build_room_card(r))

func _build_room_card(r: Dictionary) -> PanelContainer:
	var card := PanelContainer.new()
	_apply_panel_style(card, COL_CARD, COL_BORDER, 11, 14, 12, 1)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 12)
	card.add_child(hb)

	var info_vb := VBoxContainer.new()
	info_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	info_vb.add_theme_constant_override("separation", 4)
	hb.add_child(info_vb)

	var rname := str(r.get("name", "Room"))
	var rcode := str(r.get("code", ""))
	var has_pw := bool(r.get("has_password", false))
	var allow_zip := bool(r.get("allow_local_mods", true))
	var cur_p := int(r.get("players", 0))
	var max_p := int(r.get("max_players", 5))
	var mname := str(r.get("map_name", r.get("map_id", "")))
	var hname := str(r.get("host_name", ""))

	var title := Label.new()
	title.text = "%s   [%s]%s" % [rname, rcode, Loc.rf("   • ПАРОЛЬ") if has_pw else ""]
	title.add_theme_font_size_override("font_size", 16)
	title.add_theme_color_override("font_color", COL_TEXT)
	info_vb.add_child(title)

	var sub := Label.new()
	sub.text = Loc.rf("Карта: %s   •   Хост: %s   •   %s") % [
		mname,
		hname if not hname.is_empty() else "—",
		Loc.rf("ZIP-моды: ДА") if allow_zip else Loc.rf("Только Mod Hub")
	]
	sub.add_theme_font_size_override("font_size", 13)
	sub.add_theme_color_override("font_color", COL_MUTED)
	info_vb.add_child(sub)

	var cnt_lbl := Label.new()
	cnt_lbl.text = "%d / %d" % [cur_p, max_p]
	cnt_lbl.add_theme_font_size_override("font_size", 17)
	cnt_lbl.add_theme_color_override("font_color", COL_ERR if cur_p >= max_p else COL_OK)
	hb.add_child(cnt_lbl)

	var btn_join := Button.new()
	btn_join.text = Loc.rf("ПОЛНАЯ") if cur_p >= max_p else Loc.rf("ВОЙТИ")
	btn_join.disabled = (cur_p >= max_p)
	btn_join.custom_minimum_size = Vector2(110, 42)
	btn_join.add_theme_font_size_override("font_size", 14)
	_style_btn(btn_join, COL_ACCENT, COL_ACCENT_H, 9)
	btn_join.pressed.connect(func():
		if not _ensure_valid_nick_before_action():
			return
		_hide_error()
		if has_pw:
			_pw_target_code = rcode
			_pw_title_lbl.text = Loc.rf("ПАРОЛЬ: %s") % rname
			_pw_input.text = ""
			_pw_backdrop.visible = true
			_pw_input.grab_focus()
		else:
			mp_client.join_room(rcode, "")
	)
	hb.add_child(btn_join)
	return card

func _on_room_error(code: String, message: String) -> void:
	if code == "wrong_password" and not _pw_target_code.is_empty():
		_pw_backdrop.visible = true
	_show_error(message)

func _on_room_entered(room: Dictionary, _my_id: int, _peers: Array) -> void:
	_hide_error()
	if chat_log != null:
		chat_log.clear()
	_unread_chat = 0
	if ingame_bar != null:
		ingame_bar.visible = true
	_refresh_ingame_header(room)

func _on_room_left(_reason: String) -> void:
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
	if ingame_host_badge != null:
		ingame_host_badge.visible = mp_client.is_host
	# Re-fit compact pill cleanly against right edge
	if ingame_bar != null:
		var min_w := maxf(290.0, ingame_bar.get_combined_minimum_size().x + 4.0)
		ingame_bar.offset_right = 0.0
		ingame_bar.offset_left = -min_w

func _on_connection_quality_changed(state: String, detail: String) -> void:
	if ingame_dot == null or ingame_ping_lbl == null:
		return
	match state:
		"good":
			ingame_dot.color = COL_OK
		"weak":
			ingame_dot.color = COL_WARN
			if not detail.is_empty():
				ingame_ping_lbl.text = detail
				ingame_ping_lbl.add_theme_color_override("font_color", COL_WARN)
		"reconnecting":
			ingame_dot.color = COL_WARN
			ingame_ping_lbl.text = detail if not detail.is_empty() else Loc.rf("ПЕРЕПОДКЛ...")
			ingame_ping_lbl.add_theme_color_override("font_color", COL_WARN)
		"offline":
			ingame_dot.color = COL_ERR
			ingame_ping_lbl.text = Loc.rf("ОФЛАЙН")
			ingame_ping_lbl.add_theme_color_override("font_color", COL_ERR)

func _on_ping_updated(rtt: int) -> void:
	if ingame_ping_lbl != null and (mp_client == null or mp_client.net_quality != "reconnecting"):
		ingame_ping_lbl.text = "%d ms" % rtt
		var col := COL_OK if rtt < 100 else (COL_WARN if rtt < 220 else COL_ERR)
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
			btn_chat_toggle.text = Loc.rf("ЧАТ (%d)") % _unread_chat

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

func _apply_panel_style(p: PanelContainer, bg: Color, border: Color, rad: int, pad_h: int, pad_v: int, bw: int = 1) -> void:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(bw)
	sb.set_corner_radius_all(rad)
	sb.content_margin_left = pad_h; sb.content_margin_right = pad_h
	sb.content_margin_top = pad_v; sb.content_margin_bottom = pad_v
	p.add_theme_stylebox_override("panel", sb)

func _style_input(le: LineEdit, rad: int = 9) -> void:
	var n := StyleBoxFlat.new()
	n.bg_color = COL_INPUT_BG
	n.border_color = COL_BORDER
	n.set_border_width_all(1)
	n.set_corner_radius_all(rad)
	n.content_margin_left = 12; n.content_margin_right = 12
	n.content_margin_top = 6; n.content_margin_bottom = 6

	var f := n.duplicate()
	f.border_color = Color(0.36, 0.43, 0.54, 0.88)
	f.set_border_width_all(1)

	var ro := n.duplicate()
	ro.bg_color = Color(0.08, 0.10, 0.14, 0.65)

	le.add_theme_stylebox_override("normal", n)
	le.add_theme_stylebox_override("focus", f)
	le.add_theme_stylebox_override("read_only", ro)
	le.add_theme_color_override("font_color", COL_TEXT)
	le.add_theme_color_override("font_placeholder_color", Color(0.45, 0.52, 0.63))
	le.add_theme_color_override("caret_color", COL_ACCENT)
	le.add_theme_color_override("selection_color", Color(0.92, 0.40, 0.12, 0.42))
	le.add_theme_font_size_override("font_size", 14)

func _style_btn(b: Button, bg: Color, hover: Color, rad: int = 9, pad_h: int = 12, pad_v: int = 7) -> void:
	var n := StyleBoxFlat.new()
	n.bg_color = bg
	n.border_color = Color(0.24, 0.29, 0.38, 0.45)
	n.set_border_width_all(1)
	n.set_corner_radius_all(rad)
	n.content_margin_left = pad_h; n.content_margin_right = pad_h
	n.content_margin_top = pad_v; n.content_margin_bottom = pad_v
	var h := n.duplicate(); h.bg_color = hover
	var p := n.duplicate(); p.bg_color = Color(bg.r * 0.80, bg.g * 0.80, bg.b * 0.80, 0.98)
	var d := n.duplicate(); d.bg_color = Color(0.11, 0.13, 0.17, 0.50)
	b.add_theme_stylebox_override("normal", n)
	b.add_theme_stylebox_override("hover", h)
	b.add_theme_stylebox_override("pressed", p)
	b.add_theme_stylebox_override("disabled", d)
	b.add_theme_color_override("font_color", COL_TEXT)
	b.add_theme_color_override("font_disabled_color", Color(0.45, 0.49, 0.56))

func refresh_localization() -> void:
	Loc.apply_tree(self)
	_rebuild_map_cards()
	if btn_chat_toggle != null:
		btn_chat_toggle.text = (Loc.rf("ЧАТ (%d)") % _unread_chat) if _unread_chat > 0 else Loc.rf("ЧАТ")
	if players_panel != null and players_panel.visible:
		_rebuild_players_panel()
