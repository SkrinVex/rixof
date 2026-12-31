extends Node
class_name MultiplayerClient

# Rixof Multiplayer Client (RoRnet-style soft-body sync + 5-player rooms + Mod Hub auto-sync + 6-DOF ZIP proxy)
# - Strict 3..10 alphanumeric nickname validation (Latin/Cyrillic/digits, zero special chars)
# - 25 Hz combat/impact/motion sync + immediate event-triggered burst on crash deformation
# - Weak-network detection, 12s silence timeout, and automatic room reconnect
# - Compact 2D screen-space projected nametags (never blow up when cars collide!)

signal rooms_loaded(ok: bool, rooms: Array, error_msg: String)
signal lan_rooms_updated(rooms: Array)
signal server_status_changed(online: bool, players: int, rooms: int, error_msg: String)
signal connecting_state_changed(connecting: bool, message: String)
signal room_entered(room: Dictionary, my_peer_id: int, peers: Array)
signal room_left(reason: String)
signal room_error(code: String, message: String)
signal peers_changed(peers: Dictionary, room: Dictionary)
signal chat_received(peer_id: int, nickname: String, text: String, is_system: bool)
signal ping_updated(rtt_ms: int)
signal connection_quality_changed(state: String, detail: String) # good | weak | reconnecting | offline
signal map_changed(map_id: String, map_name: String, by: String)
signal room_time_changed(time_hours: float, time_flow: bool, by: String, announce: bool)
signal room_weather_changed(weather: Dictionary, by: String, announce: bool, snap_now: bool)

const DEFAULT_SERVER_URL := "https://mp-rixof.nyxora.top"
const PROTOCOL_VERSION := "rixof-mp-1"
const CLIENT_VERSION := "1.7.0"
const BIN_MSG_VEHICLE_STATE := 0x01
const NICK_MIN_LEN := 3
const NICK_MAX_LEN := 10
const MOD_IMPORTER_SCRIPT := preload("res://scripts/ModImporter.gd")
const GEAR := preload("res://scripts/main/PeopleGear.gd")
const ON_FOOT := preload("res://scripts/main/OnFoot.gd")
const LAN_SERVER_SCRIPT := preload("res://scripts/LanMultiplayerServer.gd")

const PEER_COLORS: Array[Color] = [
	Color(1.00, 0.48, 0.22),
	Color(0.26, 0.78, 1.00),
	Color(0.32, 0.90, 0.54),
	Color(0.98, 0.84, 0.26),
	Color(0.80, 0.56, 1.00),
	Color(1.00, 0.48, 0.58),
	Color(0.22, 0.88, 0.78),
	Color(1.00, 0.64, 0.30),
]

static func is_allowed_nick_char(code: int) -> bool:
	# Strictly Latin A-Z/a-z, Cyrillic А-Я/а-я/Ё/ё, and digits 0-9 (zero special symbols or spaces)
	if (code >= 48 and code <= 57): return true       # 0-9
	if (code >= 65 and code <= 90): return true       # A-Z
	if (code >= 97 and code <= 122): return true      # a-z
	if (code >= 0x0410 and code <= 0x044F): return true # А-Я, а-я
	if code == 0x0401 or code == 0x0451: return true  # Ё, ё
	return false

static func filter_nickname(raw: String) -> String:
	var out := ""
	for i in range(raw.length()):
		var cp := raw.unicode_at(i)
		if is_allowed_nick_char(cp):
			out += raw[i]
			if out.length() >= NICK_MAX_LEN:
				break
	return out

static func validate_nickname(raw: String) -> Dictionary:
	var trimmed := raw.strip_edges()
	var filtered := filter_nickname(trimmed)
	if trimmed.length() != filtered.length():
		return {
			"ok": false,
			"clean": filtered,
			"error": Loc.rf("Никнейм может содержать только буквы и цифры (без пробелов и спецсимволов).")
		}
	if filtered.length() < NICK_MIN_LEN:
		return {
			"ok": false,
			"clean": filtered,
			"error": Loc.rf("Никнейм должен быть не короче %d символов (от %d до %d).") % [NICK_MIN_LEN, NICK_MIN_LEN, NICK_MAX_LEN]
		}
	if filtered.length() > NICK_MAX_LEN:
		return {
			"ok": false,
			"clean": filtered.substr(0, NICK_MAX_LEN),
			"error": Loc.rf("Никнейм должен быть не длиннее %d символов.") % NICK_MAX_LEN
		}
	return {"ok": true, "clean": filtered, "error": ""}

var server_url: String = DEFAULT_SERVER_URL
var nickname: String = ""
var client_id: String = ""
var is_server_online: bool = false
var server_players_online: int = 0
var server_rooms_online: int = 0

var in_room: bool = false
var is_host: bool = false
var is_lan_mode: bool = false
var is_connecting: bool = false
var local_paused: bool = false
var my_peer_id: int = 0
var current_room: Dictionary = {}
var remote_peers: Dictionary = {} # int peer_id -> Dictionary
var rtt_ms: int = 0
var net_quality: String = "good"
var lan_server: Node = null
var lan_connect_url: String = ""
var lan_host_display_addr: String = ""
var _lan_udp: PacketPeerUDP = null
var _lan_rooms: Dictionary = {} # "ip:port" -> {"room": Dictionary, "last_ms": int}
var _lan_prune_accum: float = 0.0
var _compact_since_kf: int = 99
var _last_has_tether: bool = false
var _last_cmd_send_count: int = 0
var _pending_room_spawn_id: String = ""
var _pending_room_spawn_name: String = ""
var room_time_hours: float = -1.0
var room_time_flow: bool = false
var _host_time_sync_accum: float = 0.0
var _host_time_debounce_timer: float = 0.0
var _host_time_debounce_pending: bool = false
var _host_time_debounce_announce: bool = false
var room_weather: Dictionary = {}
var _host_weather_debounce_timer: float = 0.0
var _host_weather_debounce_pending: bool = false
var _host_weather_debounce_announce: bool = false

# Bound references from Main.gd
var sim_node: Object = null
var mod_hub_client: ModHubClient = null
var mod_dl_mgr: ModDownloadManager = null
var vehicles_root: Node3D = null
var camera: Camera3D = null
var nametag_layer: Control = null
var vehicle_audio: Node = null
var _remote_tether_ids: Dictionary = {} # "peerMin_peerMax" -> int tether_id
var _impact_send_cooldown_ms: Dictionary = {} # int peer_id -> int last_sent_ms
var get_catalog_fn: Callable = Callable()
var skin_fn: Callable = Callable()      # id -> entry of the catalogue of characters
var get_local_vehicle_info_fn: Callable = Callable()
var spawn_remote_vehicle_fn: Callable = Callable()
var replace_remote_vehicle_fn: Callable = Callable()
var remove_remote_vehicle_fn: Callable = Callable()
var apply_remote_vehicle_custom_fn: Callable = Callable()
var on_remote_reset_fn: Callable = Callable()
var reload_catalogs_fn: Callable = Callable()
var show_toast_fn: Callable = Callable()
var is_loading_fn: Callable = Callable()
var get_local_time_fn: Callable = Callable()
var get_local_weather_fn: Callable = Callable()
var _walk_send_last_ms: int = 0
var _last_walk_on_foot: bool = false
var _last_walk_pos: Vector3 = Vector3.ZERO
var _last_walk_yaw: float = 0.0
var _last_walk_vel: Vector3 = Vector3.ZERO
var _last_walk_grounded: bool = true
var _last_sent_custom: Dictionary = {}
var rejoined := false      # the room was entered again after a lost connection: map and car are still there
var _tick_ms := 0
var walk_skin := ""        # who is seen on foot
var driver_skin := ""      # who is seen at the wheel, "" = nobody; travels in "custom"
var driver_gear := []      # what he wears, at the wheel and on foot; also in "custom"

var _ws: WebSocketPeer = null
var _ws_state_prev: int = WebSocketPeer.STATE_CLOSED
var _hello_sent: bool = false
var _welcomed: bool = false
var _pending_action: Dictionary = {}
var _local_stream_id: int = 1
var _send_accum: float = 0.0
var _ping_accum: float = 0.0
var _last_sent_pos: Vector3 = Vector3.ZERO
var _last_deformed_beams: int = 0
var _last_broken_beams: int = 0
var _impact_burst_timer: float = 0.0
var _requested_hub_downloads: Dictionary = {}
var _failed_hub_downloads: Dictionary = {}

# Network drop / weak connection / auto-reconnect tracking
var _last_server_rx_ms: int = 0
var _connect_start_ms: int = 0
var _auto_reconnect_allowed: bool = false
var _reconnect_room_code: String = ""
var _reconnect_room_password: String = ""
var _reconnect_attempts: int = 0
var _reconnect_wait_timer: float = 0.0
var _is_reconnecting: bool = false
var _world_was_loading: bool = false

func _init() -> void:
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	client_id = "%08x%08x%08x" % [rng.randi(), rng.randi(), rng.randi()]


func setup(deps: Dictionary) -> void:
	sim_node = deps.get("sim_node", null)
	mod_hub_client = deps.get("mod_hub_client", null)
	mod_dl_mgr = deps.get("mod_dl_mgr", null)
	vehicles_root = deps.get("vehicles_root", null)
	camera = deps.get("camera", null)
	nametag_layer = deps.get("nametag_layer", null)
	get_catalog_fn = deps.get("get_catalog_fn", Callable())
	get_local_vehicle_info_fn = deps.get("get_local_vehicle_info_fn", Callable())
	spawn_remote_vehicle_fn = deps.get("spawn_remote_vehicle_fn", Callable())
	skin_fn = deps.get("skin_fn", Callable())
	replace_remote_vehicle_fn = deps.get("replace_remote_vehicle_fn", Callable())
	remove_remote_vehicle_fn = deps.get("remove_remote_vehicle_fn", Callable())
	apply_remote_vehicle_custom_fn = deps.get("apply_remote_vehicle_custom_fn", Callable())
	on_remote_reset_fn = deps.get("on_remote_reset_fn", Callable())
	reload_catalogs_fn = deps.get("reload_catalogs_fn", Callable())
	show_toast_fn = deps.get("show_toast_fn", Callable())
	is_loading_fn = deps.get("is_loading_fn", Callable())
	get_local_time_fn = deps.get("get_local_time_fn", Callable())
	get_local_weather_fn = deps.get("get_local_weather_fn", Callable())

	if mod_dl_mgr != null:
		if not mod_dl_mgr.mod_installed.is_connected(_on_mod_hub_installed):
			mod_dl_mgr.mod_installed.connect(_on_mod_hub_installed)
		if not mod_dl_mgr.task_updated.is_connected(_on_mod_hub_task_updated):
			mod_dl_mgr.task_updated.connect(_on_mod_hub_task_updated)
		if not mod_dl_mgr.mod_failed.is_connected(_on_mod_hub_failed):
			mod_dl_mgr.mod_failed.connect(_on_mod_hub_failed)

func set_nametag_layer(layer: Control) -> void:
	nametag_layer = layer

func set_server_url(url: String) -> void:
	var u := url.strip_edges().trim_suffix("/")
	if u.is_empty():
		u = DEFAULT_SERVER_URL
	server_url = u

func set_nickname(raw_nick: String) -> bool:
	var v := validate_nickname(raw_nick)
	if bool(v["ok"]):
		nickname = str(v["clean"])
		return true
	nickname = str(v["clean"])
	return false

func has_valid_nickname() -> bool:
	return bool(validate_nickname(nickname)["ok"])

func _ws_url() -> String:
	if is_lan_mode and not lan_connect_url.is_empty():
		return lan_connect_url
	if server_url.begins_with("https://"):
		return "wss://" + server_url.substr(8) + "/ws"
	if server_url.begins_with("http://"):
		return "ws://" + server_url.substr(7) + "/ws"
	return "wss://" + server_url + "/ws"

func _set_connecting_state(active: bool, msg: String = "") -> void:
	if is_connecting != active or (active and not msg.is_empty()):
		is_connecting = active
		connecting_state_changed.emit(active, msg)

func cancel_connecting() -> void:
	if not is_connecting:
		return
	_pending_action = {}
	_close_socket_only()
	if lan_server != null and not in_room:
		lan_server.stop_host()
		lan_server.queue_free()
		lan_server = null
		is_lan_mode = false
		lan_connect_url = ""
		lan_host_display_addr = ""
	_set_connecting_state(false, "")

func start_lan_discovery() -> void:
	if _lan_udp != null:
		return
	var udp := PacketPeerUDP.new()
	if udp.bind(LAN_SERVER_SCRIPT.DISCOVERY_PORT) == OK:
		_lan_udp = udp
	else:
		# Fallback if another instance on the same machine already bound 41289
		udp.close()

func stop_lan_discovery() -> void:
	if _lan_udp != null:
		_lan_udp.close()
		_lan_udp = null

func get_discovered_lan_rooms() -> Array:
	var out: Array = []
	for k in _lan_rooms.keys():
		var rec: Dictionary = _lan_rooms[k]
		if rec.get("room") is Dictionary:
			out.append(rec["room"])
	return out

func _poll_lan_discovery(delta: float, now_ms: int) -> void:
	if _lan_udp == null:
		return
	var changed := false
	while _lan_udp.get_available_packet_count() > 0:
		var pkt := _lan_udp.get_packet()
		var sender_ip := _lan_udp.get_packet_ip()
		var parsed: Variant = JSON.parse_string(pkt.get_string_from_utf8())
		if not (parsed is Dictionary):
			continue
		var d: Dictionary = parsed
		if int(d.get("rixof_lan", 0)) != 1:
			continue
		var port := int(d.get("port", LAN_SERVER_SCRIPT.DEFAULT_PORT))
		var ip := sender_ip if not sender_ip.is_empty() else str(d.get("ip", ""))
		if ip.is_empty() or ip.begins_with("127."):
			ip = str(d.get("ip", "127.0.0.1"))
		d["ip"] = ip
		d["port"] = port
		d["is_lan"] = true
		var key := "%s:%d" % [ip, port]
		var prev_room: Dictionary = _lan_rooms[key].get("room", {}) if _lan_rooms.has(key) else {}
		if not _lan_rooms.has(key) or int(prev_room.get("players", -1)) != int(d.get("players", 0)) or str(prev_room.get("map_id", "")) != str(d.get("map_id", "")) or str(prev_room.get("name", "")) != str(d.get("name", "")):
			changed = true
		_lan_rooms[key] = {"room": d, "last_ms": now_ms}
	_lan_prune_accum += delta
	if _lan_prune_accum >= 1.0:
		_lan_prune_accum = 0.0
		var stale: Array = []
		for k in _lan_rooms.keys():
			if now_ms - int(_lan_rooms[k].get("last_ms", 0)) > 4800:
				stale.append(k)
		for k in stale:
			_lan_rooms.erase(k)
			changed = true
	if changed:
		lan_rooms_updated.emit(get_discovered_lan_rooms())

static func parse_lan_ws_url(raw_addr: String) -> String:
	var s := raw_addr.strip_edges()
	if s.is_empty():
		return ""
	if s.begins_with("ws://") or s.begins_with("wss://"):
		return s
	if s.begins_with("http://"):
		return "ws://" + s.substr(7)
	if s.begins_with("https://"):
		return "wss://" + s.substr(8)
	var host := s
	var port := LAN_SERVER_SCRIPT.DEFAULT_PORT
	var colon := s.rfind(":")
	if colon > 0 and colon < s.length() - 1:
		var pstr := s.substr(colon + 1)
		if pstr.is_valid_int():
			host = s.substr(0, colon)
			port = clampi(int(pstr), 1, 65535)
	return "ws://%s:%d" % [host, port]

func _http_get_json(path: String, cb: Callable) -> void:
	var req := HTTPRequest.new()
	req.timeout = 7.0
	req.use_threads = true
	add_child(req)
	var url := server_url + path
	var hdrs := PackedStringArray(["Accept: application/json", "User-Agent: Rixof-MP-Client/1.2"])
	req.request_completed.connect(func(result: int, code: int, _h: PackedStringArray, body: PackedByteArray):
		req.queue_free()
		if result != HTTPRequest.RESULT_SUCCESS or code < 200 or code >= 300:
			var err := Loc.rf("Нет подключения к интернету или сервер недоступен.")
			if result == HTTPRequest.RESULT_TIMEOUT:
				err = Loc.rf("Превышено время ожидания сервера (слабая сеть).")
			elif code >= 400:
				err = Loc.rf("Ошибка сервера (%d).") % code
			if cb.is_valid():
				cb.call(false, {}, err)
			return
		var parsed: Variant = JSON.parse_string(body.get_string_from_utf8())
		if parsed is Dictionary:
			if cb.is_valid():
				cb.call(true, parsed, "")
		else:
			if cb.is_valid():
				cb.call(false, {}, Loc.rf("Некорректный ответ сервера."))
	)
	if req.request(url, hdrs, HTTPClient.METHOD_GET) != OK:
		req.queue_free()
		if cb.is_valid():
			cb.call(false, {}, Loc.rf("Не удалось выполнить сетевой запрос."))

func fetch_health() -> void:
	_http_get_json("/api/v1/health", func(ok: bool, data: Dictionary, err: String):
		is_server_online = ok and str(data.get("status", "")) == "ok"
		if is_server_online:
			server_players_online = int(data.get("players", 0))
			server_rooms_online = int(data.get("rooms", 0))
			server_status_changed.emit(true, server_players_online, server_rooms_online, "")
		else:
			server_players_online = 0
			server_rooms_online = 0
			server_status_changed.emit(false, 0, 0, err)
	)

func fetch_rooms() -> void:
	_http_get_json("/api/v1/rooms", func(ok: bool, data: Dictionary, err: String):
		if ok:
			var arr: Array = data.get("rooms", [])
			is_server_online = true
			server_rooms_online = arr.size()
			rooms_loaded.emit(true, arr, "")
		else:
			is_server_online = false
			rooms_loaded.emit(false, [], err)
	)

func create_room(opts: Dictionary) -> void:
	var nv := validate_nickname(nickname)
	if not bool(nv["ok"]):
		room_error.emit("bad_nickname", str(nv["error"]))
		return
	if bool(opts.get("is_lan", false)):
		host_lan_room(opts)
		return
	is_lan_mode = false
	lan_connect_url = ""
	lan_host_display_addr = ""
	if lan_server != null:
		lan_server.stop_host()
		lan_server.queue_free()
		lan_server = null
	var pw := str(opts.get("password", ""))
	_reconnect_room_password = pw
	var payload := {
		"type": "create_room",
		"client_id": client_id,
		"nickname": str(nv["clean"]),
		"name": str(opts.get("name", "Rixof Room")),
		"map_id": str(opts.get("map_id", "rixof_proving_grounds")),
		"map_name": str(opts.get("map_name", "")),
		"spawn_id": str(opts.get("spawn_id", "")),
		"spawn_name": str(opts.get("spawn_name", "")),
		"max_players": clampi(int(opts.get("max_players", 5)), 2, 5),
		"password": pw,
		"is_private": bool(opts.get("is_private", false)),
		"allow_local_mods": bool(opts.get("allow_local_mods", true)),
	}
	_pending_room_spawn_id = str(opts.get("spawn_id", ""))
	_pending_room_spawn_name = str(opts.get("spawn_name", ""))
	_set_connecting_state(true, Loc.rf("Создание комнаты..."))
	_connect_and_send(payload)

func host_lan_room(opts: Dictionary) -> void:
	var nv := validate_nickname(nickname)
	if not bool(nv["ok"]):
		room_error.emit("bad_nickname", str(nv["error"]))
		return
	if in_room and not _is_reconnecting:
		leave_room("")
	if lan_server != null:
		lan_server.stop_host()
		lan_server.queue_free()
		lan_server = null
	lan_server = LAN_SERVER_SCRIPT.new()
	lan_server.name = "LanMultiplayerServer"
	add_child(lan_server)
	var host_opts := opts.duplicate()
	host_opts["host_name"] = str(nv["clean"])
	if get_local_time_fn.is_valid():
		var lt: Variant = get_local_time_fn.call()
		if lt is Dictionary:
			host_opts["time_hours"] = fposmod(float((lt as Dictionary).get("time_hours", 13.0)), 24.0)
			host_opts["time_flow"] = bool((lt as Dictionary).get("time_flow", false))
	if get_local_weather_fn.is_valid():
		var lw: Variant = get_local_weather_fn.call()
		if lw is Dictionary:
			host_opts["weather"] = (lw as Dictionary).duplicate(true)
	var res: Dictionary = lan_server.start_host(host_opts)
	if not bool(res.get("ok", false)):
		lan_server.queue_free()
		lan_server = null
		room_error.emit("lan_bind_failed", str(res.get("error", Loc.rf("Не удалось запустить локальный сервер."))))
		return
	is_lan_mode = true
	var port := int(res.get("port", LAN_SERVER_SCRIPT.DEFAULT_PORT))
	var ip := str(res.get("ip", "127.0.0.1"))
	lan_connect_url = "ws://127.0.0.1:%d" % port
	lan_host_display_addr = "%s:%d" % [ip, port]
	var pw := str(opts.get("password", ""))
	_reconnect_room_password = pw
	_pending_room_spawn_id = str(opts.get("spawn_id", ""))
	_pending_room_spawn_name = str(opts.get("spawn_name", ""))
	_set_connecting_state(true, Loc.rf("Запуск локальной комнаты (%s)...") % lan_host_display_addr)
	_connect_and_send({
		"type": "create_room",
		"client_id": client_id,
		"nickname": str(nv["clean"]),
		"name": str(opts.get("name", "Rixof LAN")),
		"map_id": str(opts.get("map_id", "rixof_proving_grounds")),
		"map_name": str(opts.get("map_name", "")),
		"spawn_id": _pending_room_spawn_id,
		"spawn_name": _pending_room_spawn_name,
		"max_players": clampi(int(opts.get("max_players", 5)), 2, 5),
		"password": pw,
		"is_private": bool(opts.get("is_private", false)),
		"allow_local_mods": bool(opts.get("allow_local_mods", true)),
	})

func join_lan_room(addr: String, password: String = "") -> void:
	var nv := validate_nickname(nickname)
	if not bool(nv["ok"]):
		room_error.emit("bad_nickname", str(nv["error"]))
		return
	var ws_u := parse_lan_ws_url(addr)
	if ws_u.is_empty():
		room_error.emit("bad_ip", Loc.rf("Введите IP-адрес хоста (например: 192.168.1.42)."))
		return
	if in_room and not _is_reconnecting:
		leave_room("")
	if lan_server != null:
		lan_server.stop_host()
		lan_server.queue_free()
		lan_server = null
	is_lan_mode = true
	lan_connect_url = ws_u
	lan_host_display_addr = addr.strip_edges()
	_reconnect_room_code = "LAN"
	_reconnect_room_password = password
	_pending_room_spawn_id = ""
	_pending_room_spawn_name = ""
	_set_connecting_state(true, Loc.rf("Подключение по Wi-Fi (%s)...") % lan_host_display_addr)
	_connect_and_send({
		"type": "join_room",
		"client_id": client_id,
		"nickname": str(nv["clean"]),
		"code": "LAN",
		"room_id": "LAN",
		"password": password,
	})

func join_room(code_or_id: String, password: String = "") -> void:
	var nv := validate_nickname(nickname)
	if not bool(nv["ok"]):
		room_error.emit("bad_nickname", str(nv["error"]))
		return
	var key := code_or_id.strip_edges()
	if key.is_empty():
		room_error.emit("empty_code", Loc.rf("Введите код комнаты."))
		return
	if not _is_reconnecting:
		is_lan_mode = false
		lan_connect_url = ""
		lan_host_display_addr = ""
		if lan_server != null:
			lan_server.stop_host()
			lan_server.queue_free()
			lan_server = null
	_reconnect_room_code = key.to_upper()
	_reconnect_room_password = password
	_pending_room_spawn_id = ""
	_pending_room_spawn_name = ""
	var payload := {
		"type": "join_room",
		"client_id": client_id,
		"nickname": str(nv["clean"]),
		"code": key.to_upper(),
		"room_id": key,
		"password": password,
	}
	if not _is_reconnecting:
		_set_connecting_state(true, Loc.rf("Подключение к комнате %s...") % key.to_upper())
	_connect_and_send(payload)

func _connect_and_send(action_payload: Dictionary) -> void:
	if in_room and not _is_reconnecting:
		leave_room("")
	_pending_action = action_payload
	if _ws != null:
		var st := _ws.get_ready_state()
		if st == WebSocketPeer.STATE_OPEN and _welcomed:
			_send_json(_pending_action)
			_pending_action = {}
			return
		# Guard against rapid double-taps while a WebSocket handshake is already in flight.
		if st == WebSocketPeer.STATE_CONNECTING or (st == WebSocketPeer.STATE_OPEN and not _welcomed):
			return
	_close_socket_only()
	_ws = WebSocketPeer.new()
	# Nobody reads while a map loads, and what does not fit is dropped, "a player left" as well as old positions.
	_ws.inbound_buffer_size = 1 << 21
	_ws.max_queued_packets = 16384
	_ws.outbound_buffer_size = 65536
	var err := _ws.connect_to_url(_ws_url())
	if err != OK:
		_ws = null
		_pending_action = {}
		_set_connecting_state(false, "")
		if _is_reconnecting:
			_schedule_next_reconnect(Loc.rf("Нет подключения к серверу."))
		else:
			room_error.emit("connect_failed", Loc.rf("Не удалось подключиться к локальному хосту.") if is_lan_mode else Loc.rf("Нет подключения к интернету или сервер недоступен."))
		return
	_ws_state_prev = WebSocketPeer.STATE_CONNECTING
	_connect_start_ms = Time.get_ticks_msec()
	_tick_ms = 0
	_last_server_rx_ms = _connect_start_ms
	_hello_sent = false
	_welcomed = false

func _close_socket_only() -> void:
	if _ws != null:
		if _ws.get_ready_state() == WebSocketPeer.STATE_OPEN or _ws.get_ready_state() == WebSocketPeer.STATE_CONNECTING:
			_ws.close(1000, "client_close")
			_ws.poll()
		_ws = null
	_ws_state_prev = WebSocketPeer.STATE_CLOSED
	_hello_sent = false
	_welcomed = false

func leave_room(reason: String = "") -> void:
	var was_in_room := in_room or _is_reconnecting
	_auto_reconnect_allowed = false
	_is_reconnecting = false
	_reconnect_attempts = 0
	_reconnect_wait_timer = 0.0
	_reconnect_room_code = ""
	_reconnect_room_password = ""
	if _ws != null and _ws.get_ready_state() == WebSocketPeer.STATE_OPEN and in_room:
		_send_json({"type": "leave_room"})
		_ws.poll()
	_cleanup_all_remote_peers()
	_last_sent_custom = {}
	in_room = false
	is_host = false
	local_paused = false
	room_time_hours = -1.0
	room_time_flow = false
	_host_time_sync_accum = 0.0
	_host_time_debounce_timer = 0.0
	_host_time_debounce_pending = false
	_host_time_debounce_announce = false
	room_weather = {}
	_host_weather_debounce_timer = 0.0
	_host_weather_debounce_pending = false
	_host_weather_debounce_announce = false
	my_peer_id = 0
	current_room = {}
	rtt_ms = 0
	_pending_action = {}
	_set_connecting_state(false, "")
	_set_net_quality("good", "")
	_close_socket_only()
	if lan_server != null:
		lan_server.stop_host()
		lan_server.queue_free()
		lan_server = null
	is_lan_mode = false
	lan_connect_url = ""
	lan_host_display_addr = ""
	if was_in_room:
		room_left.emit(reason)

func _set_net_quality(q: String, detail: String) -> void:
	if net_quality != q:
		net_quality = q
		connection_quality_changed.emit(q, detail)

func _trigger_reconnect(reason: String) -> void:
	_close_socket_only()
	_cleanup_all_remote_peers()
	_last_sent_custom = {}
	in_room = false
	if not _auto_reconnect_allowed or _reconnect_room_code.is_empty():
		_is_reconnecting = false
		_set_net_quality("offline", reason)
		room_left.emit(reason)
		return
	_is_reconnecting = true
	_reconnect_attempts = 0
	_schedule_next_reconnect(reason)

func _schedule_next_reconnect(reason: String) -> void:
	_reconnect_attempts += 1
	if _reconnect_attempts > 3:
		_is_reconnecting = false
		_auto_reconnect_allowed = false
		current_room = {}
		is_host = false
		_set_net_quality("offline", Loc.rf("Связь потеряна"))
		room_left.emit(Loc.rf("Соединение с комнатой потеряно (проверьте интернет)."))
		return
	_reconnect_wait_timer = 1.8
	var msg := Loc.rf("Переподключение (%d/3)...") % _reconnect_attempts
	_set_net_quality("reconnecting", msg)
	if show_toast_fn.is_valid():
		show_toast_fn.call("%s %s" % [reason, msg])

func send_chat(text: String) -> void:
	if not in_room or _ws == null or _ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
		return
	var clean := text.strip_edges()
	if clean.is_empty():
		return
	if clean.length() > 240:
		clean = clean.substr(0, 240)
	_send_json({"type": "chat", "text": clean})

func notify_local_reset() -> void:
	if not in_room or _ws == null or _ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
		return
	_impact_burst_timer = 1.0
	_send_json({"type": "vehicle_reset", "stream_id": _local_stream_id})
	_send_local_state_now(true)

func get_spawn_slot_offset() -> Vector3:
	var slot_idx := 0
	for pid in remote_peers.keys():
		if int(pid) < my_peer_id:
			slot_idx += 1
	slot_idx = slot_idx % 5
	var offsets: Array[Vector3] = [
		Vector3(0.0, 0.0, 0.0),
		Vector3(5.0, 0.0, 0.0),
		Vector3(-5.0, 0.0, 0.0),
		Vector3(5.0, 0.0, -8.0),
		Vector3(-5.0, 0.0, -8.0),
	]
	return offsets[slot_idx]

## Finds a collision-free world spawn/respawn position around (base_pos, base_yaw)
## so joining or respawning NEVER overlaps another player's vehicle, a walking player, or steep obstacles.
func find_safe_spawn_pose(base_pos: Vector3, base_yaw: float, ignore_actor_idx: int = -1, min_clearance: float = 5.6) -> Dictionary:
	var occupied: Array[Dictionary] = [] # {"pos": Vector3, "rad": float}
	if sim_node != null:
		var n_veh: int = int(sim_node.get_vehicle_count())
		for ai in range(n_veh):
			if ai == ignore_actor_idx:
				continue
			var vp: Vector3 = sim_node.get_vehicle_position_for(ai)
			var rad := min_clearance
			if sim_node.has_method("get_actor_bounds_for"):
				var ab: AABB = sim_node.get_actor_bounds_for(ai)
				if ab.size.length_squared() > 0.25:
					rad = maxf(min_clearance, maxf(ab.size.x, ab.size.z) * 0.5 + 2.4)
			occupied.append({"pos": vp, "rad": rad})
	for pid in remote_peers.keys():
		var rp: Dictionary = remote_peers[pid]
		var wdict: Variant = rp.get("walk", {})
		if wdict is Dictionary and bool((wdict as Dictionary).get("on_foot", false)):
			var av: Node3D = rp.get("avatar", null)
			if is_instance_valid(av) and av.visible:
				occupied.append({"pos": av.global_position, "rad": 3.4})

	# Oriented parking grid in spawn local space: (right_m, back_m)
	# Note: in RoR/Rixof, local vehicle forward is rotated by base_yaw around +Y.
	var fwd := Vector3(-cos(base_yaw), 0.0, sin(base_yaw)).normalized()
	var right := Vector3(-sin(base_yaw), 0.0, -cos(base_yaw)).normalized()
	var candidates_local: Array[Vector2] = [
		Vector2(0.0, 0.0),
		Vector2(5.2, 0.0),
		Vector2(-5.2, 0.0),
		Vector2(0.0, -8.5),
		Vector2(5.2, -8.5),
		Vector2(-5.2, -8.5),
		Vector2(10.4, 0.0),
		Vector2(-10.4, 0.0),
		Vector2(0.0, 8.5),
		Vector2(5.2, 8.5),
		Vector2(-5.2, 8.5),
		Vector2(10.4, -8.5),
		Vector2(-10.4, -8.5),
		Vector2(0.0, -16.5),
		Vector2(6.5, -16.5),
		Vector2(-6.5, -16.5),
	]
	var base_ground_y := base_pos.y
	if sim_node != null and sim_node.has_method("get_surface_height_at"):
		var bg := float(sim_node.get_surface_height_at(base_pos.x, base_pos.z, base_pos.y + 4.0))
		if is_finite(bg):
			base_ground_y = bg

	var best_pos := Vector3(base_pos.x, base_ground_y, base_pos.z)
	var best_clearance_score := -1e9
	for cand in candidates_local:
		var world_xz := base_pos + right * cand.x + fwd * cand.y
		var gy := base_ground_y
		var ground_ok := true
		if sim_node != null and sim_node.has_method("get_surface_height_at"):
			var h := float(sim_node.get_surface_height_at(world_xz.x, world_xz.z, base_ground_y + 4.0))
			if not is_finite(h) or absf(h - base_ground_y) > 3.2:
				ground_ok = false
			else:
				gy = h
		var candidate_pos := Vector3(world_xz.x, gy, world_xz.z)
		var min_margin := 999.0
		for occ in occupied:
			var op: Vector3 = occ["pos"]
			var req_r: float = float(occ["rad"])
			var d_xz := Vector2(candidate_pos.x - op.x, candidate_pos.z - op.z).length()
			var margin := d_xz - req_r
			if margin < min_margin:
				min_margin = margin
		if ground_ok and min_margin >= 0.0:
			return {"pos": candidate_pos, "yaw": base_yaw, "shifted": cand.length_squared() > 0.01}
		var score := min_margin - (10.0 if not ground_ok else 0.0)
		if score > best_clearance_score:
			best_clearance_score = score
			best_pos = candidate_pos
	return {"pos": best_pos, "yaw": base_yaw, "shifted": best_pos.distance_squared_to(base_pos) > 0.25}

func announce_local_vehicle(spawn_pos: Vector3 = Vector3.ZERO, spawn_yaw: float = 0.0) -> void:
	if not in_room or _ws == null or _ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
		return
	if not get_local_vehicle_info_fn.is_valid() or sim_node == null:
		return
	var info: Dictionary = get_local_vehicle_info_fn.call()
	if info.is_empty():
		return
	var fam: Dictionary = info.get("fam", {})
	var entry: Dictionary = info.get("entry", {})
	if entry.is_empty():
		return

	var active_idx: int = sim_node.get_active_vehicle_index()
	var sig: Dictionary = sim_node.get_actor_net_signature(active_idx)
	var pos := spawn_pos
	if pos == Vector3.ZERO:
		pos = sim_node.get_vehicle_position_for(active_idx)

	var source := "builtin"
	var hub_id := ""
	var hub_version := ""
	var sha256 := ""
	var entry_dir := str(entry.get("dir", ""))

	if bool(fam.get("is_user_mod", false)):
		source = "local_zip"
		for rec in MOD_IMPORTER_SCRIPT.load_installed_mods():
			if str(rec.get("dir", "")) == entry_dir or str(rec.get("id", "")) == str(fam.get("id", "")):
				sha256 = str(rec.get("sha256", "")).to_lower()
				if str(rec.get("source", "")) == "modhub" and not str(rec.get("hub_id", "")).is_empty():
					source = "modhub"
					hub_id = str(rec.get("hub_id", ""))
					hub_version = str(rec.get("version", ""))
				break

	if source == "local_zip" and not bool(current_room.get("allow_local_mods", true)):
		if show_toast_fn.is_valid():
			show_toast_fn.call(Loc.rf("Локальные ZIP-моды запрещены в этой комнате"))
		return

	_local_stream_id = (_local_stream_id % 65000) + 1
	_last_deformed_beams = sim_node.get_deformed_beam_count()
	_last_broken_beams = sim_node.get_broken_beam_count()
	_impact_burst_timer = 1.0
	var truck_path := str(entry.get("path", ""))
	var vdesc := {
		"stream_id": _local_stream_id,
		"source": source,
		"vehicle_id": str(fam.get("id", entry.get("id", ""))),
		"config_id": str(entry.get("id", "")),
		"config_file": truck_path.get_file(),
		"display_name": str(entry.get("label", fam.get("label", "Vehicle"))),
		"category": str(entry.get("category", fam.get("category", "vehicle"))),
		"hub_id": hub_id,
		"hub_version": hub_version,
		"sha256": sha256,
		"node_count": int(sig.get("node_count", 0)),
		"non_tyre_count": int(sig.get("non_tyre_count", 0)),
		"wheel_count": int(sig.get("wheel_count", 0)),
		"spawn_pos": [pos.x, pos.y, pos.z],
		"spawn_yaw": spawn_yaw,
	}
	# RoR sectionconfig variant. Older clients ignore the extra key.
	var sec_cfg := str(info.get("section_config", ""))
	if not sec_cfg.is_empty():
		vdesc["section_config"] = sec_cfg
	_last_sent_custom = {}
	_send_json({"type": "vehicle_spawn", "vehicle": vdesc})
	_send_local_state_now(true)
	if is_host and not str(current_room.get("spawn_id", "")).is_empty():
		send_vehicle_custom({})

func _send_json(obj: Dictionary) -> void:
	if _ws == null or _ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
		return
	_ws.send_text(JSON.stringify(obj))

func _send_local_state_now(force_keyframe: bool = false) -> void:
	if not in_room or _ws == null or _ws.get_ready_state() != WebSocketPeer.STATE_OPEN or sim_node == null:
		return
	if sim_node.get_vehicle_count() <= 0:
		return
	var active_idx: int = sim_node.get_active_vehicle_index()
	if active_idx < 0 or sim_node.is_actor_networked(active_idx):
		return
	# Strict outbound backpressure guard: NEVER queue stale frames behind TCP retransmits (eliminates rising ping / bufferbloat!).
	var out_buf := _ws.get_current_outbound_buffered_amount()
	if not force_keyframe and out_buf > 4096:
		return
	var kf_every := 3 if is_lan_mode else (4 if (rtt_ms < 140 and out_buf < 1500) else 6)
	var need_full := force_keyframe or _impact_burst_timer > 0.0 or _last_has_tether or _compact_since_kf >= kf_every
	var now_ms := Time.get_ticks_msec()
	var payload: PackedByteArray
	if sim_node.has_method("pack_actor_net_state_ex"):
		payload = sim_node.pack_actor_net_state_ex(active_idx, now_ms, not need_full, local_paused)
	else:
		payload = sim_node.pack_actor_net_state(active_idx, now_ms)
	if payload.size() <= 0:
		return
	if need_full:
		_compact_since_kf = 0
	else:
		_compact_since_kf += 1
	var frame := PackedByteArray()
	frame.resize(3)
	frame[0] = BIN_MSG_VEHICLE_STATE
	frame[1] = _local_stream_id & 0xFF
	frame[2] = (_local_stream_id >> 8) & 0xFF
	frame.append_array(payload)
	_ws.send(frame, WebSocketPeer.WRITE_MODE_BINARY)

func set_local_paused(paused: bool) -> void:
	if local_paused == paused:
		return
	local_paused = paused
	if not in_room or _ws == null or _ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
		return
	if is_lan_mode:
		_send_json({"type": "peer_paused", "paused": paused})
	# Mirror in vehicle_custom + NF_PAUSED binary flag so live internet relay servers propagate it immediately!
	var merged := _last_sent_custom.duplicate(true)
	merged["paused"] = paused
	if is_host and not str(current_room.get("spawn_id", "")).is_empty():
		merged["_room_spawn_id"] = str(current_room.get("spawn_id", ""))
	_send_json({
		"type": "vehicle_custom",
		"custom": merged.merged({"driver": driver_skin, "gear": driver_gear}, true),
	})
	_send_local_state_now(false)

func tick(delta: float) -> void:
	var now_ms := Time.get_ticks_msec()
	if lan_server != null and lan_server.is_running:
		lan_server.poll(delta)
	_poll_lan_discovery(delta, now_ms)

	# Handle auto-reconnect backoff timer
	if _is_reconnecting and _ws == null:
		_reconnect_wait_timer -= delta
		if _reconnect_wait_timer <= 0.0:
			if is_lan_mode and not lan_connect_url.is_empty():
				join_lan_room(lan_connect_url, _reconnect_room_password)
			else:
				join_room(_reconnect_room_code, _reconnect_room_password)
		return

	if _ws == null:
		return
	_ws.poll()
	var st := _ws.get_ready_state()
	# A map was loading and nobody listened: that time is not the silence of the server.
	if _tick_ms > 0 and now_ms - _tick_ms > 1500:
		_last_server_rx_ms += now_ms - _tick_ms
		_connect_start_ms += now_ms - _tick_ms
	_tick_ms = now_ms

	if st == WebSocketPeer.STATE_CONNECTING:
		if now_ms - _connect_start_ms > 8000:
			_close_socket_only()
			_set_connecting_state(false, "")
			if _is_reconnecting:
				_schedule_next_reconnect(Loc.rf("Таймаут подключения."))
			else:
				_pending_action = {}
				room_error.emit("timeout", Loc.rf("Локальный хост не отвечает. Проверьте IP и Wi-Fi.") if is_lan_mode else Loc.rf("Сервер не отвечает. Проверьте интернет-соединение."))
			return
	elif st == WebSocketPeer.STATE_OPEN:
		if not _hello_sent:
			_hello_sent = true
			_last_server_rx_ms = now_ms
			_send_json({
				"type": "hello",
				"client_id": client_id,
				"nickname": nickname,
				"client_version": CLIENT_VERSION,
			})
		while _ws != null and _ws.get_ready_state() == WebSocketPeer.STATE_OPEN and _ws.get_available_packet_count() > 0:
			var pkt := _ws.get_packet()
			_last_server_rx_ms = now_ms
			if _ws.was_string_packet():
				_handle_text_packet(pkt.get_string_from_utf8())
			else:
				_handle_binary_packet(pkt)
	elif st == WebSocketPeer.STATE_CLOSED:
		if _ws_state_prev != WebSocketPeer.STATE_CLOSED:
			var close_reason := _ws.get_close_reason() if _ws != null else ""
			var close_code := _ws.get_close_code() if _ws != null else -1
			var was_in := in_room
			var had_pending := not _pending_action.is_empty() or is_connecting
			_pending_action = {}
			_ws = null
			_ws_state_prev = WebSocketPeer.STATE_CLOSED
			_set_connecting_state(false, "")
			if was_in and is_lan_mode and (close_reason == "host_stopped" or close_code == 1000):
				_auto_reconnect_allowed = false
				_is_reconnecting = false
				_cleanup_all_remote_peers()
				in_room = false
				is_host = false
				room_time_hours = -1.0
				room_time_flow = false
				room_weather = {}
				current_room = {}
				room_left.emit(Loc.rf("Хост закрыл локальную комнату."))
			elif was_in:
				_trigger_reconnect(Loc.rf("Связь с сервером прервалась."))
			elif _is_reconnecting:
				_schedule_next_reconnect(Loc.rf("Не удалось подключиться."))
			elif had_pending:
				room_error.emit("disconnected", Loc.rf("Не удалось подключиться к локальному хосту (проверьте IP и порт).") if is_lan_mode else Loc.rf("Нет подключения к серверу мультиплеера."))
			return
	_ws_state_prev = st

	if not in_room or _ws == null or _ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
		return

	# Weak network & silent drop watchdog (handles airplane mode / Wi-Fi drop without TCP FIN!)
	var silence_ms := now_ms - _last_server_rx_ms
	if silence_ms > 12000:
		_trigger_reconnect(Loc.rf("Потеря связи с сервером (таймаут)."))
		return
	elif silence_ms > 4500:
		_set_net_quality("weak", Loc.rf("Слабая сеть..."))
	elif rtt_ms > 280:
		_set_net_quality("weak", Loc.rf("Высокий пинг"))
	else:
		_set_net_quality("good", "")

	# Periodic RTT ping every 2.0s (fast weak-network detection!)
	_ping_accum += delta
	if _ping_accum >= 2.0:
		_ping_accum = 0.0
		_send_json({"type": "ping", "client_time_ms": now_ms})

	# Host authoritative time-of-day sync (debounced slider changes + 15s drift guard when time flow is on)
	if is_host:
		if _host_time_debounce_pending:
			_host_time_debounce_timer -= delta
			if _host_time_debounce_timer <= 0.0:
				_host_time_debounce_pending = false
				var ann := _host_time_debounce_announce
				_host_time_debounce_announce = false
				_flush_room_time_now(ann)
		if _host_weather_debounce_pending:
			_host_weather_debounce_timer -= delta
			if _host_weather_debounce_timer <= 0.0:
				_host_weather_debounce_pending = false
				var wann := _host_weather_debounce_announce
				_host_weather_debounce_announce = false
				_flush_room_weather_now(wann)
		if room_time_flow:
			_host_time_sync_accum += delta
			if _host_time_sync_accum >= 15.0:
				_host_time_sync_accum = 0.0
				if get_local_time_fn.is_valid():
					var lt: Variant = get_local_time_fn.call()
					if lt is Dictionary:
						send_room_time(float((lt as Dictionary).get("time_hours", room_time_hours)), bool((lt as Dictionary).get("time_flow", room_time_flow)), false, true)
		else:
			_host_time_sync_accum = 0.0

	var world_loading: bool = is_loading_fn.is_valid() and bool(is_loading_fn.call())
	if world_loading:
		_world_was_loading = true
		return
	if _world_was_loading:
		_world_was_loading = false
		match_cars_to_peers()

	# Adaptive, backpressure-aware RoRnet state broadcasting:
	# - Compact ROR2 (~100B) on high-frequency motion ticks + full ROR1 soft-body keyframes
	# - Immediate ROR1 burst on impacts / beam deformation
	# - Auto-throttles gracefully on high-RTT / congested Wi-Fi without ever growing ping!
	if sim_node != null and sim_node.get_vehicle_count() > 0:
		var sent_impact := false
		var pending_impacts: Array = sim_node.pop_pending_net_impacts()
		for imp in pending_impacts:
			if not (imp is Dictionary):
				continue
			var target_actor: int = int(imp.get("target_actor_idx", -1))
			var target_pid: int = find_peer_id_for_actor(target_actor)
			if target_pid <= 0:
				continue
			var last_imp_ms: int = int(_impact_send_cooldown_ms.get(target_pid, 0))
			if now_ms - last_imp_ms < 60:
				continue
			_impact_send_cooldown_ms[target_pid] = now_ms
			var ipos: Vector3 = imp.get("pos", Vector3.ZERO)
			var ivec: Vector3 = imp.get("impulse", Vector3.ZERO)
			_send_json({
				"type": "vehicle_impact",
				"target_peer_id": target_pid,
				"pos": [ipos.x, ipos.y, ipos.z],
				"impulse": [ivec.x, ivec.y, ivec.z],
				"speed": float(imp.get("speed", 0.0)),
				"mass": float(imp.get("mass", 1500.0)),
			})
			_impact_burst_timer = 1.6
			sent_impact = true

		var active_idx: int = sim_node.get_active_vehicle_index()
		if active_idx >= 0 and not sim_node.is_actor_networked(active_idx):
			var def_now: int = sim_node.get_deformed_beam_count()
			var brk_now: int = sim_node.get_broken_beam_count()
			var damage_changed := (def_now != _last_deformed_beams or brk_now != _last_broken_beams)
			if damage_changed:
				_last_deformed_beams = def_now
				_last_broken_beams = brk_now
				_impact_burst_timer = 1.6

			if _impact_burst_timer > 0.0:
				_impact_burst_timer = maxf(0.0, _impact_burst_timer - delta)

			var cur_pos: Vector3 = sim_node.get_vehicle_position_for(active_idx)
			var moved := cur_pos.distance_squared_to(_last_sent_pos) > 0.0004
			var has_peers := not remote_peers.is_empty()
			var near_peer := false
			for pid in remote_peers.keys():
				var a_idx: int = int(remote_peers[pid].get("actor_idx", -1))
				if a_idx >= 0 and cur_pos.distance_squared_to(sim_node.get_vehicle_position_for(a_idx)) < 625.0:
					near_peer = true
					break
			var has_active_tether: bool = has_peers and (not (sim_node.get_active_tethers() as Array).is_empty())
			_last_has_tether = has_active_tether
			var out_buf := _ws.get_current_outbound_buffered_amount()
			var weak_link := (not is_lan_mode) and (rtt_ms >= 150 or out_buf >= 1500)

			var send_interval := 0.25
			if has_peers:
				if is_lan_mode:
					send_interval = 0.025 if has_active_tether else (0.033 if (near_peer or moved or _impact_burst_timer > 0.0) else 0.12)
				elif weak_link:
					send_interval = 0.055 if has_active_tether else (0.065 if (_impact_burst_timer > 0.0) else (0.08 if moved else 0.22))
				else:
					send_interval = 0.033 if has_active_tether else (0.04 if (near_peer or _impact_burst_timer > 0.0) else (0.05 if moved else 0.15))

			_send_accum += delta
			if (has_peers and (damage_changed or sent_impact)) or _send_accum >= send_interval:
				_send_accum = 0.0
				_last_sent_pos = cur_pos
				_send_local_state_now(damage_changed or sent_impact)

	# Interpolate all remote soft-body/proxy vehicles, update crisp 2D nametags & 3D spatial remote audio
	if sim_node != null:
		sim_node.update_network_actors(float(now_ms))
		var pause_changed := false
		for pid in remote_peers.keys():
			var rp: Dictionary = remote_peers[pid]
			var a_idx: int = int(rp.get("actor_idx", -1))
			if a_idx >= 0:
				if sim_node.has_method("is_actor_net_paused"):
					var np := bool(sim_node.is_actor_net_paused(a_idx))
					if np != bool(rp.get("paused_bin", false)):
						rp["paused_bin"] = np
						rp["paused"] = np or bool(rp.get("paused_msg", false))
						_refresh_nametag_text(int(pid))
						pause_changed = true
				if vehicle_audio != null and vehicle_audio.has_method("update_remote_peer_audio"):
					var ast: Dictionary = sim_node.get_actor_audio_state_for(a_idx)
					if not ast.is_empty():
						vehicle_audio.update_remote_peer_audio(
							str(pid),
							ast.get("pos", Vector3.ZERO),
							float(ast.get("rpm", 0.0)),
							float(ast.get("max_rpm", 5500.0)),
							float(ast.get("throttle", 0.0)),
							bool(ast.get("running", false)) and not bool(rp.get("paused", false)),
							int(ast.get("deformed", 0)),
							delta,
							1.0
						)
		if pause_changed:
			peers_changed.emit(remote_peers, current_room)
	_update_nametags()

func _handle_text_packet(raw: String) -> void:
	var parsed: Variant = JSON.parse_string(raw)
	if not (parsed is Dictionary):
		return
	var msg: Dictionary = parsed
	var mtype := str(msg.get("type", ""))
	match mtype:
		"welcome":
			_welcomed = true
			my_peer_id = int(msg.get("peer_id", 0))
			if not _pending_action.is_empty():
				_send_json(_pending_action)
				_pending_action = {}
		"pong":
			var sent_ms := int(msg.get("client_time_ms", 0))
			if sent_ms > 0:
				rtt_ms = maxi(1, int(Time.get_ticks_msec()) - sent_ms)
				ping_updated.emit(rtt_ms)
		"room_joined":
			var was_reconnecting := _is_reconnecting
			_is_reconnecting = false
			_reconnect_attempts = 0
			_set_connecting_state(false, "")
			_cleanup_all_remote_peers()
			my_peer_id = int(msg.get("peer_id", my_peer_id))
			current_room = msg.get("room", {})
			if is_lan_mode:
				current_room["is_lan"] = true
				if not lan_host_display_addr.is_empty():
					current_room["lan_addr"] = lan_host_display_addr
			if str(current_room.get("spawn_id", "")).is_empty() and not _pending_room_spawn_id.is_empty():
				current_room["spawn_id"] = _pending_room_spawn_id
				current_room["spawn_name"] = _pending_room_spawn_name
			_reconnect_room_code = str(current_room.get("code", _reconnect_room_code))
			_auto_reconnect_allowed = true
			in_room = true
			is_host = false
			_compact_since_kf = 99
			_set_net_quality("good", "")
			var peers_arr: Array = msg.get("peers", [])
			var seen_pids := {}
			for p in peers_arr:
				if p is Dictionary:
					var pid := int(p.get("peer_id", 0))
					if pid == my_peer_id:
						is_host = bool(p.get("is_host", false))
					elif pid > 0 and not seen_pids.has(pid):
						seen_pids[pid] = true
						_register_remote_peer(p)
						# Fallback spawn_id & time-of-day discovery from host's custom dict on legacy/Internet relay servers
						if bool(p.get("is_host", false)):
							var hc: Variant = p.get("custom", {})
							if hc is Dictionary:
								var hcd := hc as Dictionary
								if str(current_room.get("spawn_id", "")).is_empty() and not str(hcd.get("_room_spawn_id", "")).is_empty():
									current_room["spawn_id"] = str(hcd.get("_room_spawn_id", ""))
								if not current_room.has("time_hours") and hcd.has("_room_time_hours"):
									current_room["time_hours"] = fposmod(float(hcd.get("_room_time_hours", 13.0)), 24.0)
									current_room["time_flow"] = bool(hcd.get("_room_time_flow", false))
								if (not current_room.has("weather") or not (current_room.get("weather") is Dictionary) or (current_room.get("weather") as Dictionary).is_empty()) and hcd.get("_room_weather") is Dictionary:
									current_room["weather"] = (hcd.get("_room_weather") as Dictionary).duplicate(true)
			if is_host:
				if get_local_time_fn.is_valid():
					var lt: Variant = get_local_time_fn.call()
					if lt is Dictionary:
						room_time_hours = fposmod(float((lt as Dictionary).get("time_hours", 13.0)), 24.0)
						room_time_flow = bool((lt as Dictionary).get("time_flow", false))
				elif room_time_hours < 0.0:
					room_time_hours = fposmod(float(current_room.get("time_hours", 13.0)), 24.0)
					room_time_flow = bool(current_room.get("time_flow", false))
				current_room["time_hours"] = room_time_hours
				current_room["time_flow"] = room_time_flow
				if get_local_weather_fn.is_valid():
					var lw: Variant = get_local_weather_fn.call()
					if lw is Dictionary and not (lw as Dictionary).is_empty():
						room_weather = (lw as Dictionary).duplicate(true)
						current_room["weather"] = room_weather
			else:
				if current_room.has("time_hours"):
					room_time_hours = fposmod(float(current_room.get("time_hours", 13.0)), 24.0)
					room_time_flow = bool(current_room.get("time_flow", false))
				else:
					room_time_hours = -1.0
					room_time_flow = false
				if current_room.get("weather") is Dictionary and not (current_room.get("weather") as Dictionary).is_empty():
					room_weather = (current_room.get("weather") as Dictionary).duplicate(true)
				else:
					room_weather = {}
			rejoined = was_reconnecting
			if not was_reconnecting:
				_last_sent_custom = {}
			room_entered.emit(current_room, my_peer_id, peers_arr)
			if is_host:
				if room_time_hours >= 0.0:
					_flush_room_time_now(false)
				if not room_weather.is_empty():
					_flush_room_weather_now(false)
			else:
				if room_time_hours >= 0.0:
					room_time_changed.emit(room_time_hours, room_time_flow, str(current_room.get("host_name", "")), false)
				if not room_weather.is_empty():
					room_weather_changed.emit(room_weather.duplicate(true), str(current_room.get("host_name", "")), false, true)
			if was_reconnecting:
				if not _last_sent_custom.is_empty():
					send_vehicle_custom(_last_sent_custom)
				if _last_walk_on_foot:
					send_walk_state(true, _last_walk_pos, _last_walk_yaw, _last_walk_vel, _last_walk_grounded, true)
			peers_changed.emit(remote_peers, current_room)
			if was_reconnecting:
				chat_received.emit(0, "SYSTEM", Loc.rf("Подключение к комнате восстановлено."), true)
			else:
				chat_received.emit(0, "SYSTEM", Loc.rf("Вы вошли в комнату «%s» (%s)%s.") % [
					str(current_room.get("name", "")),
					str(current_room.get("code", "")),
					Loc.rf(" [Вы хост]") if is_host else ""
				], true)
		"left_room":
			if in_room:
				_auto_reconnect_allowed = false
				_cleanup_all_remote_peers()
				in_room = false
				is_host = false
				room_time_hours = -1.0
				room_time_flow = false
				room_weather = {}
				current_room = {}
				room_left.emit("")
		"peer_joined":
			var p: Dictionary = msg.get("peer", {})
			var pid := int(p.get("peer_id", 0))
			if pid > 0 and pid != my_peer_id:
				_register_remote_peer(p)
				if current_room.has("players"):
					current_room["players"] = int(msg.get("players", remote_peers.size() + 1))
				peers_changed.emit(remote_peers, current_room)
				chat_received.emit(0, "SYSTEM", Loc.rf("%s присоединился к комнате.") % str(p.get("nickname", "Driver")), true)
				if show_toast_fn.is_valid():
					show_toast_fn.call(Loc.rf("%s вошёл в комнату") % str(p.get("nickname", "Driver")))
				# Push exact live time-of-day & weather to newly joined peer so late joiners never lag behind
				if is_host:
					if get_local_time_fn.is_valid():
						var lt: Variant = get_local_time_fn.call()
						if lt is Dictionary:
							send_room_time(float((lt as Dictionary).get("time_hours", 13.0)), bool((lt as Dictionary).get("time_flow", false)), false, true)
					elif room_time_hours >= 0.0:
						_flush_room_time_now(false)
					if get_local_weather_fn.is_valid():
						var lw: Variant = get_local_weather_fn.call()
						if lw is Dictionary and not (lw as Dictionary).is_empty():
							send_room_weather(lw as Dictionary, false, true)
					elif not room_weather.is_empty():
						_flush_room_weather_now(false)
		"peer_left":
			var pid := int(msg.get("peer_id", 0))
			var pname := str(msg.get("nickname", "Driver"))
			_remove_remote_peer(pid)
			if current_room.has("players"):
				current_room["players"] = int(msg.get("players", remote_peers.size() + 1))
			peers_changed.emit(remote_peers, current_room)
			chat_received.emit(0, "SYSTEM", Loc.rf("%s покинул комнату.") % pname, true)
		"host_changed":
			var new_host_id := int(msg.get("host_peer_id", 0))
			var new_host_name := str(msg.get("host_name", ""))
			current_room["host_name"] = new_host_name
			is_host = (new_host_id == my_peer_id)
			for pid in remote_peers.keys():
				remote_peers[pid]["is_host"] = (int(pid) == new_host_id)
			peers_changed.emit(remote_peers, current_room)
			if is_host:
				chat_received.emit(0, "SYSTEM", Loc.rf("Вы стали новым хостом комнаты!"), true)
				if show_toast_fn.is_valid():
					show_toast_fn.call(Loc.rf("Вы стали новым хостом комнаты!"))
				if get_local_time_fn.is_valid():
					var lt: Variant = get_local_time_fn.call()
					if lt is Dictionary:
						send_room_time(float((lt as Dictionary).get("time_hours", 13.0)), bool((lt as Dictionary).get("time_flow", false)), false, true)
				if get_local_weather_fn.is_valid():
					var lw: Variant = get_local_weather_fn.call()
					if lw is Dictionary and not (lw as Dictionary).is_empty():
						send_room_weather(lw as Dictionary, false, true)
			else:
				chat_received.emit(0, "SYSTEM", Loc.rf("Новый хост комнаты: %s.") % new_host_name, true)
		"vehicle_spawned":
			var pid := int(msg.get("peer_id", 0))
			var vdesc: Dictionary = msg.get("vehicle", {})
			if pid > 0 and pid != my_peer_id:
				if not remote_peers.has(pid):
					_register_remote_peer({"peer_id": pid, "nickname": str(msg.get("nickname", "Driver")), "color_idx": pid % 8})
				_spawn_or_replace_peer_vehicle(pid, vdesc)
		"vehicle_removed":
			var pid := int(msg.get("peer_id", 0))
			if remote_peers.has(pid):
				_despawn_peer_actor(pid)
				remote_peers[pid]["vehicle"] = {}
		"vehicle_reset":
			var pid := int(msg.get("peer_id", 0))
			if remote_peers.has(pid):
				var a_idx: int = int(remote_peers[pid].get("actor_idx", -1))
				if a_idx >= 0 and on_remote_reset_fn.is_valid():
					on_remote_reset_fn.call(a_idx)
		"chat":
			chat_received.emit(
				int(msg.get("peer_id", 0)),
				str(msg.get("nickname", "Driver")),
				str(msg.get("text", "")),
				false
			)
		"kicked", "room_closed":
			var default_msg := Loc.rf("Хост закрыл локальную комнату.") if mtype == "room_closed" else Loc.rf("Вы были исключены из комнаты хостом.")
			var kmsg := str(msg.get("message", default_msg))
			_auto_reconnect_allowed = false
			_is_reconnecting = false
			_cleanup_all_remote_peers()
			in_room = false
			is_host = false
			room_time_hours = -1.0
			room_time_flow = false
			room_weather = {}
			current_room = {}
			_close_socket_only()
			room_left.emit(kmsg)
		"map_changed":
			var mid := str(msg.get("map_id", ""))
			var mname := str(msg.get("map_name", mid))
			var sp_id := str(msg.get("spawn_id", ""))
			var sp_name := str(msg.get("spawn_name", ""))
			var by_nick := str(msg.get("by", Loc.rf("Хост")))
			current_room["map_id"] = mid
			current_room["map_name"] = mname
			# Older servers do not return the start point: the host keeps the one it chose, guests learn it from the custom of the host.
			if msg.has("spawn_id") or not is_host:
				current_room["spawn_id"] = sp_id
				current_room["spawn_name"] = sp_name
			for pid in remote_peers.keys():
				_despawn_peer_actor(int(pid))
				remote_peers[pid]["vehicle"] = {}
				remote_peers[pid]["custom"] = {}
				remote_peers[pid]["walk"] = {}
				var av: Node3D = remote_peers[pid].get("avatar", null)
				if is_instance_valid(av):
					av.visible = false
			_remote_tether_ids.clear()
			_last_sent_custom = {}
			_compact_since_kf = 99
			peers_changed.emit(remote_peers, current_room)
			chat_received.emit(0, "SYSTEM", Loc.rf("%s сменил карту на «%s».") % [by_nick, mname], true)
			map_changed.emit(mid, mname, by_nick)
		"peer_paused":
			var pid := int(msg.get("peer_id", 0))
			if remote_peers.has(pid):
				var is_p := bool(msg.get("paused", false))
				remote_peers[pid]["paused_msg"] = is_p
				remote_peers[pid]["paused"] = is_p
				_refresh_nametag_text(pid)
				peers_changed.emit(remote_peers, current_room)
		"room_time":
			if not is_host:
				var th := fposmod(float(msg.get("time_hours", 13.0)), 24.0)
				var tf := bool(msg.get("time_flow", false))
				var ann := bool(msg.get("announce", false))
				var by_nick := str(msg.get("by", current_room.get("host_name", Loc.rf("Хост"))))
				_apply_remote_room_time(th, tf, by_nick, ann)
		"room_weather":
			if not is_host:
				var wd: Variant = msg.get("weather", {})
				if wd is Dictionary and not (wd as Dictionary).is_empty():
					var ann := bool(msg.get("announce", false))
					var by_nick := str(msg.get("by", current_room.get("host_name", Loc.rf("Хост"))))
					_apply_remote_room_weather(wd as Dictionary, by_nick, ann, false)
		"tether_update":
			_handle_remote_tether_update(msg)
		"player_walk":
			var pid := int(msg.get("peer_id", 0))
			var wdict: Variant = msg.get("walk", {})
			if pid > 0 and pid != my_peer_id and wdict is Dictionary:
				if not remote_peers.has(pid):
					_register_remote_peer({"peer_id": pid, "nickname": str(msg.get("nickname", "Driver")), "color_idx": pid % 8})
				_apply_remote_walk(pid, wdict)
		"vehicle_custom":
			var pid := int(msg.get("peer_id", 0))
			var cdict: Variant = msg.get("custom", {})
			if pid > 0 and pid != my_peer_id and cdict is Dictionary:
				if not remote_peers.has(pid):
					_register_remote_peer({"peer_id": pid, "nickname": str(msg.get("nickname", "Driver")), "color_idx": pid % 8})
				_apply_remote_custom(pid, cdict)
		"vehicle_impact":
			_handle_remote_vehicle_impact(msg)
		"error":
			var code := str(msg.get("code", "error"))
			if code == "unknown_type":
				return # an older server does not know a newer message: nothing the player did wrong
			_set_connecting_state(false, "")
			var emsg := str(msg.get("message", Loc.rf("Ошибка сервера.")))
			if _is_reconnecting and (code == "room_not_found" or code == "room_full" or code == "wrong_password"):
				_is_reconnecting = false
				_auto_reconnect_allowed = false
				in_room = false
				is_host = false
				room_time_hours = -1.0
				room_time_flow = false
				room_weather = {}
				current_room = {}
				_last_sent_custom = {}
				_close_socket_only()
				room_left.emit(emsg)
			else:
				room_error.emit(code, emsg)
				if in_room and show_toast_fn.is_valid():
					show_toast_fn.call(emsg)

func _handle_binary_packet(pkt: PackedByteArray) -> void:
	if pkt.size() < 9 or pkt[0] != BIN_MSG_VEHICLE_STATE or sim_node == null:
		return
	if is_loading_fn.is_valid() and bool(is_loading_fn.call()):
		return
	var peer_id := int(pkt[1]) | (int(pkt[2]) << 8)
	var stream_id := int(pkt[3]) | (int(pkt[4]) << 8)
	if not remote_peers.has(peer_id):
		return
	var p: Dictionary = remote_peers[peer_id]
	var a_idx: int = int(p.get("actor_idx", -1))
	if a_idx < 0:
		return
	if int(p.get("stream_id", 0)) != 0 and int(p.get("stream_id", 0)) != stream_id:
		return
	var payload := pkt.slice(5)
	sim_node.push_actor_net_state(a_idx, payload, float(Time.get_ticks_msec()))

func spawn_existing_room_peers() -> void:
	for pid in remote_peers.keys():
		var p: Dictionary = remote_peers[pid]
		p["actor_idx"] = -1
		var vdesc: Variant = p.get("vehicle", null)
		if vdesc is Dictionary and not (vdesc as Dictionary).is_empty():
			_spawn_or_replace_peer_vehicle(int(pid), vdesc)
		var cdict: Variant = p.get("custom", null)
		if cdict is Dictionary and not (cdict as Dictionary).is_empty():
			_apply_remote_custom(int(pid), cdict)
		var wdict: Variant = p.get("walk", null)
		if wdict is Dictionary and bool((wdict as Dictionary).get("on_foot", false)):
			_apply_remote_walk(int(pid), wdict)

## Players come, change cars and leave while the map loads, when no car can be added or removed: afterwards the cars in the
## world are made to match the players in the room.
func match_cars_to_peers() -> void:
	if sim_node == null or not in_room:
		return
	var owned := {}
	for pid in remote_peers.keys():
		owned[int(remote_peers[pid].get("actor_idx", -1))] = true
	for i in range(int(sim_node.get_vehicle_count()) - 1, -1, -1):
		if owned.has(i) or not sim_node.is_actor_networked(i) or not remove_remote_vehicle_fn.is_valid():
			continue
		if remove_remote_vehicle_fn.call(i):
			_shift_actors_after(i)
	for pid in remote_peers.keys():
		var p: Dictionary = remote_peers[pid]
		var vdesc: Variant = p.get("vehicle", null)
		if int(p.get("actor_idx", -1)) < 0 and vdesc is Dictionary and not (vdesc as Dictionary).is_empty():
			_spawn_or_replace_peer_vehicle(int(pid), vdesc)
			var wdict: Variant = p.get("walk", null)
			if wdict is Dictionary and bool((wdict as Dictionary).get("on_foot", false)):
				_apply_remote_walk(int(pid), wdict)

func _shift_actors_after(removed_idx: int) -> void:
	for pid in remote_peers.keys():
		var p: Dictionary = remote_peers[pid]
		if int(p.get("actor_idx", -1)) > removed_idx:
			p["actor_idx"] = int(p["actor_idx"]) - 1

func _register_remote_peer(pinfo: Dictionary) -> void:
	var pid := int(pinfo.get("peer_id", 0))
	if pid <= 0 or pid == my_peer_id:
		return
	if remote_peers.has(pid):
		var ex: Dictionary = remote_peers[pid]
		ex["nickname"] = str(pinfo.get("nickname", ex.get("nickname", "Driver")))
		ex["is_host"] = bool(pinfo.get("is_host", ex.get("is_host", false)))
		if pinfo.get("vehicle") is Dictionary:
			ex["vehicle"] = pinfo["vehicle"]
		if pinfo.get("walk") is Dictionary:
			ex["walk"] = pinfo["walk"]
		if pinfo.get("custom") is Dictionary:
			ex["custom"] = pinfo["custom"]
		return
	remote_peers[pid] = {
		"peer_id": pid,
		"nickname": str(pinfo.get("nickname", "Driver%d" % pid)),
		"color_idx": int(pinfo.get("color_idx", pid % PEER_COLORS.size())),
		"is_host": bool(pinfo.get("is_host", false)),
		"actor_idx": -1,
		"stream_id": 0,
		"vehicle": pinfo.get("vehicle", {}) if pinfo.get("vehicle") is Dictionary else {},
		"walk": pinfo.get("walk", {}) if pinfo.get("walk") is Dictionary else {},
		"custom": pinfo.get("custom", {}) if pinfo.get("custom") is Dictionary else {},
		"avatar": null,
		"is_proxy": false,
		"pending_hub_id": "",
		"status_tag": "",
		"paused": bool(pinfo.get("paused", false)),
		"paused_msg": bool(pinfo.get("paused", false)),
		"paused_bin": false,
		"tag_panel": null,
		"tag_label": null,
	}

func _spawn_or_replace_peer_vehicle(peer_id: int, vdesc: Dictionary) -> void:
	if not remote_peers.has(peer_id):
		return
	var p: Dictionary = remote_peers[peer_id]
	var prev_sid := int(p.get("stream_id", 0))
	var new_sid := int(vdesc.get("stream_id", 1))
	p["vehicle"] = vdesc
	p["stream_id"] = new_sid
	if prev_sid != 0 and new_sid != prev_sid:
		p["custom"] = {}
	if is_loading_fn.is_valid() and bool(is_loading_fn.call()):
		# World/terrain is mid-load: keep metadata only; spawn_existing_room_peers() will spawn cleanly once ready.
		return

	var res := _resolve_vehicle_entry(vdesc)
	var entry: Dictionary = res.get("entry", {})
	if entry.is_empty():
		return

	p["is_proxy"] = bool(res.get("is_proxy", false))
	p["pending_hub_id"] = str(res.get("need_hub_download", ""))
	if not p["is_proxy"]:
		# Same RoR section config as the sender; proxies keep their own default.
		entry = entry.duplicate()
		entry["_section_config"] = str(vdesc.get("section_config", ""))
	p["status_tag"] = str(res.get("status_tag", ""))

	var sp_arr: Array = vdesc.get("spawn_pos", [0.0, 0.0, 0.0])
	var sp := Vector3.ZERO
	if sp_arr.size() >= 3:
		sp = Vector3(float(sp_arr[0]), float(sp_arr[1]), float(sp_arr[2]))
	var syaw := float(vdesc.get("spawn_yaw", 0.0))

	var cur_idx: int = int(p.get("actor_idx", -1))
	if cur_idx >= 0 and replace_remote_vehicle_fn.is_valid():
		if not replace_remote_vehicle_fn.call(cur_idx, entry):
			_despawn_peer_actor(peer_id)
			cur_idx = -1
	if cur_idx < 0 and spawn_remote_vehicle_fn.is_valid():
		var new_idx: int = int(spawn_remote_vehicle_fn.call(entry, sp, syaw))
		p["actor_idx"] = new_idx
	_ensure_nametag(peer_id)
	_refresh_nametag_text(peer_id)
	var cdict: Variant = p.get("custom", null)
	if int(p.get("actor_idx", -1)) >= 0 and cdict is Dictionary and not (cdict as Dictionary).is_empty() and apply_remote_vehicle_custom_fn.is_valid():
		apply_remote_vehicle_custom_fn.call(int(p["actor_idx"]), cdict)

	var need_hid := str(p.get("pending_hub_id", ""))
	if not need_hid.is_empty():
		_enqueue_peer_mod_download(need_hid, str(vdesc.get("display_name", need_hid)))

func _resolve_vehicle_entry(vdesc: Dictionary) -> Dictionary:
	if not get_catalog_fn.is_valid():
		return {}
	var catalog: Array = get_catalog_fn.call()
	if catalog.is_empty():
		return {}

	var source := str(vdesc.get("source", "builtin"))
	var vid := str(vdesc.get("vehicle_id", ""))
	var cid := str(vdesc.get("config_id", ""))
	var cfile := str(vdesc.get("config_file", "")).to_lower()
	var cat := str(vdesc.get("category", "vehicle")).to_lower()
	var dname := str(vdesc.get("display_name", "Mod"))
	var hub_id := str(vdesc.get("hub_id", ""))
	var sha := str(vdesc.get("sha256", "")).to_lower()
	var want_nodes := int(vdesc.get("node_count", 0))

	if source == "builtin":
		var exact := _find_catalog_entry(catalog, vid, cid, cfile, "")
		if not exact.is_empty():
			return {"entry": exact, "is_proxy": false, "need_hub_download": "", "status_tag": ""}

	if source == "modhub" and not hub_id.is_empty():
		var inst := MOD_IMPORTER_SCRIPT.find_installed_by_hub_id(hub_id)
		if not inst.is_empty():
			var mdir := str(inst.get("dir", ""))
			var found := _find_catalog_entry(catalog, str(inst.get("id", "")), cid, cfile, mdir)
			if not found.is_empty():
				return {"entry": found, "is_proxy": false, "need_hub_download": "", "status_tag": ""}
		var proxy := _pick_proxy_entry(catalog, cat)
		var tag := Loc.rf("Загрузка...") if not _failed_hub_downloads.has(hub_id) else "Proxy"
		return {
			"entry": proxy,
			"is_proxy": true,
			"need_hub_download": "" if _failed_hub_downloads.has(hub_id) else hub_id,
			"status_tag": tag,
		}

	if source == "local_zip":
		var mods := MOD_IMPORTER_SCRIPT.load_installed_mods()
		for m in mods:
			var m_sha := str(m.get("sha256", "")).to_lower()
			var mdir := str(m.get("dir", ""))
			if not sha.is_empty() and m_sha == sha:
				var found_sha := _find_catalog_entry(catalog, str(m.get("id", "")), cid, cfile, mdir)
				if not found_sha.is_empty():
					return {"entry": found_sha, "is_proxy": false, "need_hub_download": "", "status_tag": ""}
		if not cfile.is_empty():
			for fam in catalog:
				for cfg in fam.get("configs", []):
					var cf := str(cfg.get("path", "")).get_file().to_lower()
					var nc := int(cfg.get("node_count", 0))
					if cf == cfile and (want_nodes <= 0 or nc <= 0 or abs(nc - want_nodes) <= 2):
						return {"entry": cfg, "is_proxy": false, "need_hub_download": "", "status_tag": ""}
		var proxy_zip := _pick_proxy_entry(catalog, cat)
		return {
			"entry": proxy_zip,
			"is_proxy": true,
			"need_hub_download": "",
			"status_tag": "ZIP: %s" % dname.substr(0, 16),
		}

	return {
		"entry": _pick_proxy_entry(catalog, cat),
		"is_proxy": true,
		"need_hub_download": "",
		"status_tag": "",
	}

func _find_catalog_entry(catalog: Array, vid: String, cid: String, cfile_lower: String, mod_dir: String) -> Dictionary:
	var dir_fallback: Dictionary = {}
	for fam in catalog:
		var fam_id := str(fam.get("id", ""))
		var fam_dir := str(fam.get("dir", ""))
		var fam_match := (not mod_dir.is_empty() and fam_dir == mod_dir) or (not vid.is_empty() and fam_id == vid)
		for cfg in fam.get("configs", []):
			var cfg_id := str(cfg.get("id", ""))
			var cfg_file := str(cfg.get("path", "")).get_file().to_lower()
			if fam_match:
				if dir_fallback.is_empty():
					dir_fallback = cfg
				if (not cid.is_empty() and cfg_id == cid) or (not cfile_lower.is_empty() and cfg_file == cfile_lower):
					return cfg
	if not dir_fallback.is_empty():
		return dir_fallback
	if not cfile_lower.is_empty():
		for fam in catalog:
			for cfg in fam.get("configs", []):
				if str(cfg.get("path", "")).get_file().to_lower() == cfile_lower:
					return cfg
	return {}

func _pick_proxy_entry(catalog: Array, category: String) -> Dictionary:
	var preferred_ids := ["accord", "ror_offroad"]
	if category == "trailer":
		preferred_ids = ["flatbed_trailer", "box_trailer", "accord"]
	elif category == "prop":
		preferred_ids = ["ror_offroad", "accord"]
	for pid in preferred_ids:
		for fam in catalog:
			if bool(fam.get("is_user_mod", false)):
				continue
			if str(fam.get("id", "")).to_lower().find(pid) != -1:
				var cfgs: Array = fam.get("configs", [])
				if not cfgs.is_empty():
					return cfgs[0]
	for fam in catalog:
		if not bool(fam.get("is_user_mod", false)):
			var cfgs: Array = fam.get("configs", [])
			if not cfgs.is_empty():
				return cfgs[0]
	var fallback_cfgs: Array = catalog[0].get("configs", [])
	return fallback_cfgs[0] if not fallback_cfgs.is_empty() else {}

func _enqueue_peer_mod_download(hub_id: String, display_name: String) -> void:
	if mod_hub_client == null or mod_dl_mgr == null:
		return
	if _requested_hub_downloads.has(hub_id) or _failed_hub_downloads.has(hub_id):
		return
	_requested_hub_downloads[hub_id] = true
	if show_toast_fn.is_valid():
		show_toast_fn.call(Loc.rf("Загрузка мода игрока: %s") % display_name)
	mod_hub_client.fetch_mod_detail(hub_id, func(res: Dictionary):
		if not bool(res.get("ok", false)) or not (res.get("data") is Dictionary):
			_requested_hub_downloads.erase(hub_id)
			_failed_hub_downloads[hub_id] = true
			for pid in remote_peers.keys():
				if str(remote_peers[pid].get("pending_hub_id", "")) == hub_id:
					remote_peers[pid]["pending_hub_id"] = ""
					remote_peers[pid]["status_tag"] = "Proxy"
					_refresh_nametag_text(int(pid))
			return
		var mod_meta: Dictionary = res["data"]
		if not mod_meta.has("id"):
			mod_meta["id"] = hub_id
		mod_dl_mgr.enqueue_mod(mod_meta, false)
	)

func _on_mod_hub_task_updated(hub_id: String, task_state: Dictionary) -> void:
	if not in_room:
		return
	var st := str(task_state.get("state", ""))
	var pct := int(round(float(task_state.get("progress", 0.0)) * 100.0))
	for pid in remote_peers.keys():
		var p: Dictionary = remote_peers[pid]
		if str(p.get("pending_hub_id", "")) == hub_id:
			if st == "downloading":
				p["status_tag"] = Loc.rf("Мод %d%%") % pct
			elif st == "installing" or st == "verifying":
				p["status_tag"] = Loc.rf("Установка...")
			_refresh_nametag_text(int(pid))

func _on_mod_hub_installed(hub_id: String, _local_mod_id: String, _result: Dictionary) -> void:
	_requested_hub_downloads.erase(hub_id)
	if not in_room:
		return
	if reload_catalogs_fn.is_valid():
		reload_catalogs_fn.call()
	for pid in remote_peers.keys():
		var p: Dictionary = remote_peers[pid]
		if str(p.get("pending_hub_id", "")) == hub_id:
			var vdesc: Dictionary = p.get("vehicle", {})
			if not vdesc.is_empty():
				_spawn_or_replace_peer_vehicle(int(pid), vdesc)
				if show_toast_fn.is_valid():
					show_toast_fn.call(Loc.rf("Мод синхронизирован: %s") % str(vdesc.get("display_name", hub_id)))

func _on_mod_hub_failed(hub_id: String, _error_msg: String) -> void:
	_requested_hub_downloads.erase(hub_id)
	_failed_hub_downloads[hub_id] = true
	for pid in remote_peers.keys():
		var p: Dictionary = remote_peers[pid]
		if str(p.get("pending_hub_id", "")) == hub_id:
			p["pending_hub_id"] = ""
			p["status_tag"] = "Proxy"
			_refresh_nametag_text(int(pid))

func _despawn_peer_actor(peer_id: int) -> void:
	if not remote_peers.has(peer_id):
		return
	var p: Dictionary = remote_peers[peer_id]
	var a_idx: int = int(p.get("actor_idx", -1))
	var world_loading: bool = is_loading_fn.is_valid() and bool(is_loading_fn.call())
	if a_idx >= 0 and not world_loading and remove_remote_vehicle_fn.is_valid():
		if remove_remote_vehicle_fn.call(a_idx):
			_shift_actors_after(a_idx)
	p["actor_idx"] = -1
	var tp: PanelContainer = p.get("tag_panel", null)
	if is_instance_valid(tp):
		tp.visible = false

func _remove_remote_peer(peer_id: int) -> void:
	if not remote_peers.has(peer_id):
		return
	_despawn_peer_actor(peer_id)
	if vehicle_audio != null and vehicle_audio.has_method("remove_remote_peer_audio"):
		vehicle_audio.remove_remote_peer_audio(str(peer_id))
	var av: Node3D = remote_peers[peer_id].get("avatar", null)
	if is_instance_valid(av):
		av.queue_free()
	var tp: PanelContainer = remote_peers[peer_id].get("tag_panel", null)
	if is_instance_valid(tp):
		tp.queue_free()
	remote_peers.erase(peer_id)

func _cleanup_all_remote_peers() -> void:
	var ids: Array = remote_peers.keys()
	ids.sort_custom(func(a, b): return int(remote_peers[a].get("actor_idx", -1)) > int(remote_peers[b].get("actor_idx", -1)))
	for pid in ids:
		_remove_remote_peer(int(pid))
	remote_peers.clear()
	_remote_tether_ids.clear()
	_impact_send_cooldown_ms.clear()
	if vehicle_audio != null and vehicle_audio.has_method("clear_remote_peer_audio"):
		vehicle_audio.clear_remote_peer_audio()

func set_vehicle_audio(audio_node: Node) -> void:
	vehicle_audio = audio_node

func kick_peer(target_peer_id: int) -> void:
	if not in_room or not is_host or target_peer_id <= 0:
		return
	_send_json({"type": "kick_peer", "target_peer_id": target_peer_id})

func change_map(map_id: String, map_name: String = "", spawn_id: String = "", spawn_name: String = "") -> void:
	if not in_room or not is_host or map_id.is_empty():
		return
	current_room["spawn_id"] = spawn_id
	current_room["spawn_name"] = spawn_name
	_send_json({"type": "change_map", "map_id": map_id, "map_name": map_name, "spawn_id": spawn_id, "spawn_name": spawn_name})

func send_walk_state(on_foot: bool, pos: Vector3, yaw: float, vel: Vector3, grounded: bool, force: bool = false) -> void:
	_last_walk_pos = pos
	_last_walk_yaw = yaw
	_last_walk_vel = vel
	_last_walk_grounded = grounded
	if not in_room or _ws == null or _ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
		_last_walk_on_foot = on_foot
		return
	var now_ms := Time.get_ticks_msec()
	var state_changed := (on_foot != _last_walk_on_foot)
	var min_ms := 40 if is_lan_mode else (65 if rtt_ms < 160 else 95)
	if not force and not state_changed:
		if not on_foot:
			return
		if now_ms - _walk_send_last_ms < min_ms:
			return
		if _ws.get_current_outbound_buffered_amount() > 6144:
			return
	_last_walk_on_foot = on_foot
	_walk_send_last_ms = now_ms
	_send_json({
		"type": "player_walk",
		"walk": {
			"on_foot": on_foot,
			"pos": [pos.x, pos.y, pos.z],
			"yaw": yaw,
			"vel": [vel.x, vel.y, vel.z],
			"grounded": grounded,
			"skin": walk_skin,
		},
	})

func send_vehicle_custom(custom: Dictionary) -> void:
	_last_sent_custom = custom.duplicate(true)
	if not in_room or _ws == null or _ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
		return
	var out := custom.merged({"driver": driver_skin, "gear": driver_gear, "paused": local_paused}, true)
	if is_host:
		if not str(current_room.get("spawn_id", "")).is_empty():
			out["_room_spawn_id"] = str(current_room.get("spawn_id", ""))
		if room_time_hours >= 0.0:
			out["_room_time_hours"] = snappedf(room_time_hours, 0.01)
			out["_room_time_flow"] = room_time_flow
		if not room_weather.is_empty():
			out["_room_weather"] = room_weather.duplicate(true)
	_send_json({
		"type": "vehicle_custom",
		"custom": out,
	})

func send_room_weather(w: Dictionary, announce: bool = false, immediate: bool = true) -> void:
	if not in_room or not is_host or w.is_empty():
		return
	room_weather = w.duplicate(true)
	current_room["weather"] = room_weather
	if not immediate:
		_host_weather_debounce_pending = true
		_host_weather_debounce_timer = 0.14
		_host_weather_debounce_announce = _host_weather_debounce_announce or announce
		return
	_host_weather_debounce_pending = false
	_host_weather_debounce_announce = false
	_flush_room_weather_now(announce)

func _flush_room_weather_now(announce: bool) -> void:
	if not in_room or not is_host or room_weather.is_empty():
		return
	if _ws == null or _ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
		return
	_send_json({
		"type": "room_weather",
		"weather": room_weather,
		"announce": announce,
	})
	# Mirror inside host's vehicle_custom so live Internet relay servers propagate immediately & cache for late joiners!
	send_vehicle_custom(_last_sent_custom)

static func _weather_dicts_equal(a: Dictionary, b: Dictionary) -> bool:
	if a.size() != b.size():
		return false
	for k in a.keys():
		if not b.has(k):
			return false
		var va: Variant = a[k]
		var vb: Variant = b[k]
		if (va is float or va is int) and (vb is float or vb is int):
			if absf(float(va) - float(vb)) > 0.015:
				return false
		elif va != vb:
			return false
	return true

func _apply_remote_room_weather(w: Dictionary, by_nick: String, announce: bool, snap_now: bool) -> void:
	if w.is_empty():
		return
	var changed := room_weather.is_empty() or not _weather_dicts_equal(room_weather, w)
	room_weather = w.duplicate(true)
	current_room["weather"] = room_weather
	if changed:
		room_weather_changed.emit(room_weather.duplicate(true), by_nick, announce, snap_now)

func send_room_time(hours: float, flow: bool, announce: bool = false, immediate: bool = true) -> void:
	if not in_room or not is_host:
		return
	room_time_hours = fposmod(hours, 24.0)
	room_time_flow = flow
	current_room["time_hours"] = room_time_hours
	current_room["time_flow"] = room_time_flow
	if not immediate:
		_host_time_debounce_pending = true
		_host_time_debounce_timer = 0.14
		_host_time_debounce_announce = _host_time_debounce_announce or announce
		return
	_host_time_debounce_pending = false
	_host_time_debounce_announce = false
	_flush_room_time_now(announce)

func _flush_room_time_now(announce: bool) -> void:
	if not in_room or not is_host or room_time_hours < 0.0:
		return
	if _ws == null or _ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
		return
	_send_json({
		"type": "room_time",
		"time_hours": snappedf(room_time_hours, 0.01),
		"time_flow": room_time_flow,
		"announce": announce,
	})
	# Mirror inside host's vehicle_custom so live Internet relay servers propagate immediately & cache for late joiners!
	send_vehicle_custom(_last_sent_custom)

func _apply_remote_room_time(hours: float, flow: bool, by_nick: String, announce: bool) -> void:
	var h := fposmod(hours, 24.0)
	var prev_h := room_time_hours
	var prev_f := room_time_flow
	var h_diff := absf(h - prev_h)
	if h_diff > 12.0:
		h_diff = 24.0 - h_diff
	var changed := (prev_h < 0.0) or (h_diff >= 0.04) or (flow != prev_f)
	room_time_hours = h
	room_time_flow = flow
	current_room["time_hours"] = h
	current_room["time_flow"] = flow
	if changed:
		room_time_changed.emit(h, flow, by_nick, announce)

func _apply_remote_walk(peer_id: int, wdict: Dictionary) -> void:
	if not remote_peers.has(peer_id):
		return
	var p: Dictionary = remote_peers[peer_id]
	p["walk"] = wdict
	var on_foot := bool(wdict.get("on_foot", false))
	var av: Node3D = p.get("avatar", null)
	if on_foot and vehicles_root != null and skin_fn.is_valid():
		# Older versions do not tell the skin: then the one at the wheel, or the dummy.
		var custom: Dictionary = p["custom"] if p.get("custom") is Dictionary else {}
		var skin: Dictionary = skin_fn.call(str(wdict.get("skin", custom.get("driver", ""))))
		if is_instance_valid(av) and av.get_meta("wanted", "") != skin.id:
			av.queue_free()
			av = null
		if not is_instance_valid(av):
			av = ON_FOOT.make(skin, vehicles_root, camera, sim_node)
			if not av.has_model():
				av.free()
				av = ON_FOOT.make(skin_fn.call("crash_dummy"), vehicles_root, camera, sim_node)
			av.name = "MPAvatar_%d" % peer_id
			av.set_meta("wanted", skin.id)
			p["avatar"] = av
	if is_instance_valid(av):
		_dress_avatar(p)
		av.visible = on_foot
		if on_foot:
			var pos_arr: Array = wdict.get("pos", [0.0, 0.0, 0.0])
			var vel_arr: Array = wdict.get("vel", [0.0, 0.0, 0.0])
			var pos := Vector3(float(pos_arr[0]), float(pos_arr[1]), float(pos_arr[2])) if pos_arr.size() >= 3 else Vector3.ZERO
			var vel := Vector3(float(vel_arr[0]), float(vel_arr[1]), float(vel_arr[2])) if vel_arr.size() >= 3 else Vector3.ZERO
			var yaw := float(wdict.get("yaw", 0.0))
			var grounded := bool(wdict.get("grounded", true))
			av.push_network_pose(pos, yaw, vel, grounded)
	_ensure_nametag(peer_id)
	_refresh_nametag_text(peer_id)

## Another player on foot wears what his driver does. Cheap when nothing changed.
func _dress_avatar(p: Dictionary) -> void:
	var av: Node3D = p.get("avatar", null)
	if is_instance_valid(av):
		var gear: Array = GEAR.clean(p.custom.get("gear") if p.get("custom") is Dictionary else null)
		av.wear(GEAR.things(gear), GEAR.accent(gear))

func _apply_remote_custom(peer_id: int, cdict: Dictionary) -> void:
	if not remote_peers.has(peer_id):
		return
	var p: Dictionary = remote_peers[peer_id]
	p["custom"] = cdict
	_dress_avatar(p)
	if cdict.has("paused"):
		var np := bool(cdict.get("paused", false))
		if np != bool(p.get("paused", false)):
			p["paused_msg"] = np
			p["paused"] = np
			_refresh_nametag_text(peer_id)
			peers_changed.emit(remote_peers, current_room)
	if not is_host and bool(p.get("is_host", false)):
		if str(current_room.get("spawn_id", "")).is_empty() and not str(cdict.get("_room_spawn_id", "")).is_empty():
			current_room["spawn_id"] = str(cdict.get("_room_spawn_id", ""))
		if cdict.has("_room_time_hours"):
			var th := fposmod(float(cdict.get("_room_time_hours", 13.0)), 24.0)
			var tf := bool(cdict.get("_room_time_flow", false))
			_apply_remote_room_time(th, tf, str(p.get("nickname", current_room.get("host_name", Loc.rf("Хост")))), false)
		if cdict.get("_room_weather") is Dictionary and not (cdict.get("_room_weather") as Dictionary).is_empty():
			_apply_remote_room_weather(cdict.get("_room_weather") as Dictionary, str(p.get("nickname", current_room.get("host_name", Loc.rf("Хост")))), false, false)
	var a_idx := int(p.get("actor_idx", -1))
	if a_idx >= 0 and apply_remote_vehicle_custom_fn.is_valid():
		apply_remote_vehicle_custom_fn.call(a_idx, cdict)

func is_peer_on_foot(peer_id: int) -> bool:
	if not remote_peers.has(peer_id):
		return false
	var wdict: Variant = remote_peers[peer_id].get("walk", {})
	return (wdict is Dictionary) and bool((wdict as Dictionary).get("on_foot", false))

func get_peer_nametag_world_pos(peer_id: int) -> Vector3:
	if not remote_peers.has(peer_id):
		return Vector3.ZERO
	var p: Dictionary = remote_peers[peer_id]
	var wdict: Variant = p.get("walk", {})
	var on_foot := (wdict is Dictionary) and bool((wdict as Dictionary).get("on_foot", false))
	var av: Node3D = p.get("avatar", null)
	if on_foot and is_instance_valid(av) and av.visible:
		return av.global_position + Vector3(0.0, 2.08, 0.0)
	var a_idx := int(p.get("actor_idx", -1))
	if a_idx >= 0 and sim_node != null:
		return sim_node.get_vehicle_position_for(a_idx) + Vector3(0.0, 2.05, 0.0)
	return Vector3.ZERO

func send_tether_update(action: String, target_peer_id: int, node_a: int, node_b: int, rest_len: float, kind: int = 0) -> void:
	if not in_room:
		return
	_send_json({
		"type": "tether_update",
		"action": action,
		"target_peer_id": target_peer_id,
		"node_a": node_a,
		"node_b": node_b,
		"rest_len": rest_len,
		"kind": kind,
	})

func find_peer_id_for_actor(actor_idx: int) -> int:
	for pid in remote_peers.keys():
		if int(remote_peers[pid].get("actor_idx", -1)) == actor_idx:
			return int(pid)
	return 0

func _handle_remote_vehicle_impact(msg: Dictionary) -> void:
	if sim_node == null or not in_room:
		return
	var active_idx: int = sim_node.get_active_vehicle_index()
	if active_idx < 0 or sim_node.is_actor_networked(active_idx):
		return
	var pos_arr: Variant = msg.get("pos", null)
	var imp_arr: Variant = msg.get("impulse", null)
	if not (pos_arr is Array) or (pos_arr as Array).size() < 3:
		return
	if not (imp_arr is Array) or (imp_arr as Array).size() < 3:
		return
	var p := Vector3(float(pos_arr[0]), float(pos_arr[1]), float(pos_arr[2]))
	var iv := Vector3(float(imp_arr[0]), float(imp_arr[1]), float(imp_arr[2]))
	var spd := float(msg.get("speed", 0.0))
	var mass := float(msg.get("mass", 1500.0))
	if sim_node.apply_remote_impact(active_idx, p, iv, spd, mass):
		_impact_burst_timer = 2.0
		_send_accum = 0.03

func _handle_remote_tether_update(msg: Dictionary) -> void:
	if sim_node == null:
		return
	var from_pid := int(msg.get("peer_id", 0))
	var to_pid := int(msg.get("target_peer_id", 0))
	var act := str(msg.get("action", ""))
	var node_a := int(msg.get("node_a", 0))
	var node_b := int(msg.get("node_b", 0))
	var rest_len := float(msg.get("rest_len", -1.0))
	var kind := int(msg.get("kind", 0))
	var key := "%d_%d" % [mini(from_pid, to_pid), maxi(from_pid, to_pid)]

	if act == "detach":
		if _remote_tether_ids.has(key):
			sim_node.remove_tether(int(_remote_tether_ids[key]))
			_remote_tether_ids.erase(key)
		# Also detach any locally-created tether connecting us to from_pid!
		if remote_peers.has(from_pid):
			var peer_actor: int = int(remote_peers[from_pid].get("actor_idx", -1))
			if peer_actor >= 0:
				for td in sim_node.get_active_tethers():
					var a_i: int = int(td.get("actor_a", -1))
					var b_i: int = int(td.get("actor_b", -1))
					if a_i == peer_actor or b_i == peer_actor:
						sim_node.remove_tether(int(td.get("id", -1)))
		return

	if act == "attach":
		var actor_a: int = int(remote_peers[from_pid].get("actor_idx", -1)) if remote_peers.has(from_pid) else -1
		var actor_b: int = -1
		if to_pid == my_peer_id:
			actor_b = sim_node.get_active_vehicle_index()
		elif remote_peers.has(to_pid):
			actor_b = int(remote_peers[to_pid].get("actor_idx", -1))
		if actor_a >= 0 and actor_b >= 0 and actor_a != actor_b:
			if _remote_tether_ids.has(key):
				sim_node.remove_tether(int(_remote_tether_ids[key]))
			var tid: int = sim_node.add_vehicle_tether(actor_a, node_a, actor_b, node_b, rest_len, kind)
			if tid > 0:
				_remote_tether_ids[key] = tid
				if show_toast_fn.is_valid():
					var nick := str(remote_peers[from_pid].get("nickname", Loc.rf("Игрок"))) if remote_peers.has(from_pid) else Loc.rf("Игрок")
					show_toast_fn.call(Loc.rf("%s прицепил трос") % nick)

func _ensure_nametag(peer_id: int) -> void:
	if not remote_peers.has(peer_id) or nametag_layer == null:
		return
	var p: Dictionary = remote_peers[peer_id]
	var existing: PanelContainer = p.get("tag_panel", null)
	if is_instance_valid(existing):
		return

	var cidx := int(p.get("color_idx", 0)) % PEER_COLORS.size()
	var col := PEER_COLORS[cidx]

	var pill := PanelContainer.new()
	pill.name = "MPTag_%d" % peer_id
	pill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	pill.visible = false
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.05, 0.07, 0.10, 0.78)
	sb.set_border_width_all(0)
	sb.set_corner_radius_all(7)
	sb.content_margin_left = 8; sb.content_margin_right = 8
	sb.content_margin_top = 2; sb.content_margin_bottom = 2
	pill.add_theme_stylebox_override("panel", sb)

	var hb := HBoxContainer.new()
	hb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hb.add_theme_constant_override("separation", 6)
	pill.add_child(hb)

	var dot := ColorRect.new()
	dot.custom_minimum_size = Vector2(7, 7)
	dot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dot.color = col
	hb.add_child(dot)

	var lbl := Label.new()
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lbl.add_theme_font_size_override("font_size", 13)
	lbl.add_theme_color_override("font_color", Color(0.96, 0.98, 1.0))
	hb.add_child(lbl)

	nametag_layer.add_child(pill)
	p["tag_panel"] = pill
	p["tag_label"] = lbl

func _refresh_nametag_text(peer_id: int) -> void:
	if not remote_peers.has(peer_id):
		return
	var p: Dictionary = remote_peers[peer_id]
	var lbl: Label = p.get("tag_label", null)
	if not is_instance_valid(lbl):
		return
	var nick := str(p.get("nickname", "Driver"))
	var parts: PackedStringArray = [nick]
	var is_p := bool(p.get("paused", false))
	if is_p:
		parts.append(Loc.t("PAUSED", "ПАУЗА"))
	var tag := str(p.get("status_tag", ""))
	if not tag.is_empty():
		parts.append(tag)
	lbl.text = " • ".join(parts)
	lbl.add_theme_color_override("font_color", Color(1.0, 0.82, 0.36) if is_p else Color(0.96, 0.98, 1.0))

func _update_nametags() -> void:
	if sim_node == null or camera == null or nametag_layer == null:
		return
	var vp_rect := nametag_layer.get_viewport_rect()
	var cam_pos := camera.global_position
	for pid in remote_peers.keys():
		var p: Dictionary = remote_peers[pid]
		var a_idx := int(p.get("actor_idx", -1))
		var pill: PanelContainer = p.get("tag_panel", null)
		if not is_instance_valid(pill):
			continue
		var wdict: Variant = p.get("walk", {})
		var on_foot := (wdict is Dictionary) and bool((wdict as Dictionary).get("on_foot", false))
		var av: Node3D = p.get("avatar", null)
		var world_pos := Vector3.ZERO
		if on_foot and is_instance_valid(av) and av.visible:
			world_pos = av.global_position + Vector3(0.0, 2.08, 0.0)
		elif a_idx >= 0:
			world_pos = sim_node.get_vehicle_position_for(a_idx) + Vector3(0.0, 2.05, 0.0)
		else:
			pill.visible = false
			continue
		var dist := cam_pos.distance_to(world_pos)
		if dist > 95.0 or camera.is_position_behind(world_pos):
			pill.visible = false
			continue
		var scr := camera.unproject_position(world_pos)
		var sz := pill.get_combined_minimum_size()
		if scr.x < -sz.x or scr.x > vp_rect.size.x + sz.x or scr.y < -sz.y or scr.y > vp_rect.size.y + sz.y:
			pill.visible = false
			continue
		pill.visible = true
		pill.size = sz
		# Position cleanly in nametag_layer local coordinates
		var local_pos := scr - nametag_layer.global_position
		pill.position = Vector2(local_pos.x - sz.x * 0.5, local_pos.y - sz.y)
		pill.modulate.a = clampf(1.0 - maxf(0.0, (dist - 65.0) / 30.0), 0.25, 1.0)
