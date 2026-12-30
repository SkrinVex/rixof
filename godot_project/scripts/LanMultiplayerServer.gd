extends Node
class_name LanMultiplayerServer

## Embedded Rixof LAN / Wi-Fi Direct Multiplayer Server.
## Speaks the exact same `rixof-mp-1` JSON + binary WebSocket protocol as rixof-mp,
## so host & clients share 100% of MultiplayerClient logic with ~1-5 ms local latency,
## automatic UDP LAN room discovery (port 41289), and direct IP:port join (default 41288).

const DEFAULT_PORT := 41288
const DISCOVERY_PORT := 41289
const PROTOCOL_VERSION := "rixof-mp-1"
const BIN_MSG_VEHICLE_STATE := 0x01
const MAX_OUTBOUND_DROP_BYTES := 8192

var is_running: bool = false
var listen_port: int = DEFAULT_PORT
var room: Dictionary = {}
var _tcp: TCPServer = null
var _udp_beacon: PacketPeerUDP = null
var _beacon_accum: float = 0.0
var _next_peer_id: int = 1
var _peers: Dictionary = {} # int peer_id -> Dictionary

static func get_local_lan_ips() -> PackedStringArray:
	var out: PackedStringArray = []
	var seen := {}
	for addr in IP.get_local_addresses():
		var s := str(addr).strip_edges()
		if s.find(":") != -1:
			continue # Skip IPv6 for compact Wi-Fi display
		if s.begins_with("127.") or s.begins_with("169.254.") or s == "0.0.0.0":
			continue
		if not seen.has(s):
			seen[s] = true
			out.append(s)
	# Prefer 192.168.x.x / 10.x.x.x / 172.16-31.x.x first
	var prio: PackedStringArray = []
	var rest: PackedStringArray = []
	for ip in out:
		if ip.begins_with("192.168.") or ip.begins_with("10.") or ip.begins_with("172."):
			prio.append(ip)
		else:
			rest.append(ip)
	for ip in rest:
		prio.append(ip)
	return prio

static func get_primary_lan_ip() -> String:
	var ips := get_local_lan_ips()
	return ips[0] if not ips.is_empty() else "127.0.0.1"

func start_host(opts: Dictionary) -> Dictionary:
	stop_host()
	_tcp = TCPServer.new()
	var bound := false
	for p in range(DEFAULT_PORT, DEFAULT_PORT + 8):
		if _tcp.listen(p, "*") == OK:
			listen_port = p
			bound = true
			break
	if not bound:
		_tcp = null
		return {"ok": false, "error": Loc.rf("Не удалось открыть локальный порт (41288–41295 заняты).")}

	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var alpha := "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
	var code := "LAN-"
	for _i in range(4):
		code += alpha[rng.randi() % alpha.length()]

	room = {
		"room_id": "lan_%06x" % (rng.randi() & 0xFFFFFF),
		"code": code,
		"name": str(opts.get("name", "Rixof LAN")).strip_edges(),
		"map_id": str(opts.get("map_id", "rixof_proving_grounds")),
		"map_name": str(opts.get("map_name", "Rixof Proving Grounds")),
		"spawn_id": str(opts.get("spawn_id", "")),
		"spawn_name": str(opts.get("spawn_name", "")),
		"max_players": clampi(int(opts.get("max_players", 5)), 2, 5),
		"password": str(opts.get("password", "")),
		"is_private": bool(opts.get("is_private", false)),
		"allow_local_mods": bool(opts.get("allow_local_mods", true)),
		"host_peer_id": 0,
		"host_name": str(opts.get("host_name", "Host")),
		"is_lan": true,
		"port": listen_port,
		"time_hours": fposmod(float(opts.get("time_hours", 13.0)), 24.0),
		"time_flow": bool(opts.get("time_flow", false)),
		"weather": (opts.get("weather", {}) as Dictionary).duplicate(true) if opts.get("weather") is Dictionary else {},
	}
	if str(room["name"]).is_empty():
		room["name"] = "Rixof LAN"

	_udp_beacon = PacketPeerUDP.new()
	_udp_beacon.set_broadcast_enabled(true)
	_beacon_accum = 0.0
	_next_peer_id = 1
	_peers.clear()
	is_running = true
	return {
		"ok": true,
		"port": listen_port,
		"ip": get_primary_lan_ip(),
		"code": code,
	}

func stop_host() -> void:
	is_running = false
	var closed_raw := JSON.stringify({"type": "room_closed", "message": Loc.rf("Хост закрыл локальную комнату.")})
	for pid in _peers.keys():
		var ws: WebSocketPeer = _peers[pid].get("ws", null)
		if ws != null:
			if ws.get_ready_state() == WebSocketPeer.STATE_OPEN:
				ws.send_text(closed_raw)
				ws.poll()
			ws.close(1000, "host_stopped")
			ws.poll()
	_peers.clear()
	if _tcp != null:
		_tcp.stop()
		_tcp = null
	if _udp_beacon != null:
		_udp_beacon.close()
		_udp_beacon = null
	room = {}

func _exit_tree() -> void:
	stop_host()

func poll(delta: float) -> void:
	if not is_running or _tcp == null:
		return

	# 1. Accept incoming TCP connections and upgrade to WebSocket
	while _tcp.is_connection_available():
		var conn := _tcp.take_connection()
		if conn == null:
			break
		conn.set_no_delay(true) # Zero Nagle delay on Wi-Fi!
		var ws := WebSocketPeer.new()
		ws.inbound_buffer_size = 65536
		ws.outbound_buffer_size = 65536
		if ws.accept_stream(conn) == OK:
			var pid := _next_peer_id
			_next_peer_id += 1
			_peers[pid] = {
				"peer_id": pid,
				"client_id": "",
				"nickname": "Driver%d" % pid,
				"color_idx": pid % 8,
				"ws": ws,
				"in_room": false,
				"vehicle": {},
				"walk": {},
				"custom": {},
				"paused": false,
				"last_chat_ms": 0,
			}

	# 2. Poll all connected peers
	var to_remove: Array[int] = []
	for pid in _peers.keys():
		if not _peers.has(pid):
			continue
		var p: Dictionary = _peers[pid]
		var ws: WebSocketPeer = p["ws"]
		ws.poll()
		var st := ws.get_ready_state()
		if st == WebSocketPeer.STATE_OPEN:
			while ws.get_ready_state() == WebSocketPeer.STATE_OPEN and ws.get_available_packet_count() > 0:
				var pkt := ws.get_packet()
				if ws.was_string_packet():
					_handle_text(pid, pkt.get_string_from_utf8())
				else:
					_handle_binary(pid, pkt)
		elif st == WebSocketPeer.STATE_CLOSED:
			to_remove.append(int(pid))

	for pid in to_remove:
		_disconnect_peer(pid)

	# 3. Broadcast UDP LAN discovery beacon every 1.4s (unless private room)
	if _udp_beacon != null and not bool(room.get("is_private", false)):
		_beacon_accum += delta
		if _beacon_accum >= 1.4:
			_beacon_accum = 0.0
			_broadcast_beacon()

func _broadcast_beacon() -> void:
	if _udp_beacon == null or room.is_empty():
		return
	var summary := _room_summary()
	summary["rixof_lan"] = 1
	summary["port"] = listen_port
	summary["ip"] = get_primary_lan_ip()
	var bytes := JSON.stringify(summary).to_utf8_buffer()
	_udp_beacon.set_dest_address("255.255.255.255", DISCOVERY_PORT)
	_udp_beacon.put_packet(bytes)
	# Also send directed /24 subnet broadcasts for routers that drop 255.255.255.255
	for ip in get_local_lan_ips():
		var parts := ip.split(".")
		if parts.size() == 4:
			var bcast := "%s.%s.%s.255" % [parts[0], parts[1], parts[2]]
			_udp_beacon.set_dest_address(bcast, DISCOVERY_PORT)
			_udp_beacon.put_packet(bytes)

func _room_summary() -> Dictionary:
	var pcount := 0
	for pid in _peers.keys():
		if bool(_peers[pid].get("in_room", false)):
			pcount += 1
	return {
		"room_id": str(room.get("room_id", "")),
		"code": str(room.get("code", "LAN")),
		"name": str(room.get("name", "Rixof LAN")),
		"map_id": str(room.get("map_id", "")),
		"map_name": str(room.get("map_name", "")),
		"spawn_id": str(room.get("spawn_id", "")),
		"spawn_name": str(room.get("spawn_name", "")),
		"players": pcount,
		"max_players": int(room.get("max_players", 5)),
		"has_password": not str(room.get("password", "")).is_empty(),
		"is_private": bool(room.get("is_private", false)),
		"allow_local_mods": bool(room.get("allow_local_mods", true)),
		"host_name": str(room.get("host_name", "")),
		"is_lan": true,
		"port": listen_port,
		"ip": get_primary_lan_ip(),
		"time_hours": fposmod(float(room.get("time_hours", 13.0)), 24.0),
		"time_flow": bool(room.get("time_flow", false)),
		"weather": room.get("weather", {}),
	}

func _peer_infos() -> Array:
	var out: Array = []
	var host_id := int(room.get("host_peer_id", 0))
	var ids := _peers.keys()
	ids.sort()
	for pid in ids:
		var p: Dictionary = _peers[pid]
		if not bool(p.get("in_room", false)):
			continue
		var info := {
			"peer_id": int(pid),
			"nickname": str(p.get("nickname", "Driver")),
			"color_idx": int(p.get("color_idx", 0)),
			"is_host": int(pid) == host_id,
			"paused": bool(p.get("paused", false)),
		}
		if p.get("vehicle") is Dictionary and not (p["vehicle"] as Dictionary).is_empty():
			info["vehicle"] = p["vehicle"]
		if p.get("walk") is Dictionary and not (p["walk"] as Dictionary).is_empty():
			info["walk"] = p["walk"]
		if p.get("custom") is Dictionary and not (p["custom"] as Dictionary).is_empty():
			info["custom"] = p["custom"]
		out.append(info)
	return out

func _send_json(pid: int, msg: Dictionary) -> void:
	if not _peers.has(pid):
		return
	var ws: WebSocketPeer = _peers[pid].get("ws", null)
	if ws != null and ws.get_ready_state() == WebSocketPeer.STATE_OPEN:
		ws.send_text(JSON.stringify(msg))

func _broadcast_json(sender_pid: int, include_sender: bool, msg: Dictionary) -> void:
	var raw := JSON.stringify(msg)
	for pid in _peers.keys():
		if not bool(_peers[pid].get("in_room", false)):
			continue
		if not include_sender and int(pid) == sender_pid:
			continue
		var ws: WebSocketPeer = _peers[pid].get("ws", null)
		if ws != null and ws.get_ready_state() == WebSocketPeer.STATE_OPEN:
			ws.send_text(raw)

func _handle_binary(sender_pid: int, data: PackedByteArray) -> void:
	if not _peers.has(sender_pid) or not bool(_peers[sender_pid].get("in_room", false)):
		return
	if data.size() < 3 or data[0] != BIN_MSG_VEHICLE_STATE:
		return
	var out := PackedByteArray()
	out.resize(data.size() + 2)
	out[0] = BIN_MSG_VEHICLE_STATE
	out[1] = sender_pid & 0xFF
	out[2] = (sender_pid >> 8) & 0xFF
	out[3] = data[1]
	out[4] = data[2]
	for i in range(3, data.size()):
		out[i + 2] = data[i]
	for pid in _peers.keys():
		if int(pid) == sender_pid or not bool(_peers[pid].get("in_room", false)):
			continue
		var ws: WebSocketPeer = _peers[pid].get("ws", null)
		if ws == null or ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
			continue
		# Drop discardable state frames for temporarily congested peers (prevents LAN bufferbloat!)
		if ws.get_current_outbound_buffered_amount() > MAX_OUTBOUND_DROP_BYTES:
			continue
		ws.send(out, WebSocketPeer.WRITE_MODE_BINARY)

func _handle_text(pid: int, raw: String) -> void:
	if not _peers.has(pid):
		return
	var parsed: Variant = JSON.parse_string(raw)
	if not (parsed is Dictionary):
		return
	var msg: Dictionary = parsed
	var p: Dictionary = _peers[pid]
	var mtype := str(msg.get("type", ""))
	match mtype:
		"hello":
			var nick := MultiplayerClient.filter_nickname(str(msg.get("nickname", "")))
			if nick.length() >= MultiplayerClient.NICK_MIN_LEN:
				p["nickname"] = nick
			p["client_id"] = str(msg.get("client_id", ""))
			_send_json(pid, {
				"type": "welcome",
				"peer_id": pid,
				"nickname": p["nickname"],
				"protocol": PROTOCOL_VERSION,
				"max_players": int(room.get("max_players", 5)),
				"server_time_ms": Time.get_ticks_msec(),
			})
		"ping":
			_send_json(pid, {
				"type": "pong",
				"client_time_ms": int(msg.get("client_time_ms", 0)),
				"server_time_ms": Time.get_ticks_msec(),
			})
		"create_room", "join_room":
			var nick := MultiplayerClient.filter_nickname(str(msg.get("nickname", "")))
			if nick.length() >= MultiplayerClient.NICK_MIN_LEN:
				p["nickname"] = nick
			if mtype == "join_room":
				var req_pw := str(msg.get("password", ""))
				var room_pw := str(room.get("password", ""))
				if not room_pw.is_empty() and req_pw != room_pw:
					_send_json(pid, {"type": "error", "code": "wrong_password", "message": Loc.rf("Неверный пароль комнаты.")})
					return
			var cur_players := 0
			for other_id in _peers.keys():
				if bool(_peers[other_id].get("in_room", false)) and int(other_id) != pid:
					cur_players += 1
			if cur_players >= int(room.get("max_players", 5)):
				_send_json(pid, {"type": "error", "code": "room_full", "message": Loc.rf("Комната заполнена.")})
				return
			p["in_room"] = true
			if int(room.get("host_peer_id", 0)) == 0:
				room["host_peer_id"] = pid
				room["host_name"] = str(p["nickname"])
			var summary := _room_summary()
			_send_json(pid, {
				"type": "room_joined",
				"peer_id": pid,
				"room": summary,
				"peers": _peer_infos(),
			})
			_broadcast_json(pid, false, {
				"type": "peer_joined",
				"peer": {
					"peer_id": pid,
					"nickname": str(p["nickname"]),
					"color_idx": int(p["color_idx"]),
					"is_host": pid == int(room.get("host_peer_id", 0)),
					"paused": bool(p.get("paused", false)),
				},
				"players": int(summary["players"]),
			})
			_broadcast_beacon()
		"leave_room":
			_leave_room(pid)
			_send_json(pid, {"type": "left_room"})
		"vehicle_spawn":
			var v: Variant = msg.get("vehicle", {})
			if v is Dictionary:
				p["vehicle"] = v
				_broadcast_json(pid, false, {
					"type": "vehicle_spawned",
					"peer_id": pid,
					"nickname": str(p["nickname"]),
					"vehicle": v,
				})
		"vehicle_remove":
			p["vehicle"] = {}
			_broadcast_json(pid, false, {"type": "vehicle_removed", "peer_id": pid})
		"vehicle_reset":
			_broadcast_json(pid, false, {"type": "vehicle_reset", "peer_id": pid, "stream_id": int(msg.get("stream_id", 0))})
		"chat":
			var now_ms := Time.get_ticks_msec()
			if now_ms - int(p.get("last_chat_ms", 0)) < 250:
				return
			p["last_chat_ms"] = now_ms
			var txt := str(msg.get("text", "")).strip_edges().substr(0, 240)
			if not txt.is_empty():
				_broadcast_json(pid, true, {
					"type": "chat",
					"peer_id": pid,
					"nickname": str(p["nickname"]),
					"text": txt,
				})
		"kick_peer":
			if pid != int(room.get("host_peer_id", 0)):
				return
			var tid := int(msg.get("target_peer_id", 0))
			if tid > 0 and tid != pid and _peers.has(tid):
				_send_json(tid, {"type": "kicked", "message": Loc.rf("Вы были исключены из комнаты хостом.")})
				_disconnect_peer(tid)
		"change_map":
			if pid != int(room.get("host_peer_id", 0)):
				return
			var mid := str(msg.get("map_id", "")).strip_edges()
			var mname := str(msg.get("map_name", mid)).strip_edges()
			var sp_id := str(msg.get("spawn_id", "")).strip_edges()
			var sp_name := str(msg.get("spawn_name", "")).strip_edges()
			if mid.is_empty():
				return
			room["map_id"] = mid
			room["map_name"] = mname
			room["spawn_id"] = sp_id
			room["spawn_name"] = sp_name
			for other_id in _peers.keys():
				_peers[other_id]["vehicle"] = {}
				_peers[other_id]["walk"] = {}
			_broadcast_json(pid, true, {
				"type": "map_changed",
				"map_id": mid,
				"map_name": mname,
				"spawn_id": sp_id,
				"spawn_name": sp_name,
				"by": str(p["nickname"]),
			})
			_broadcast_beacon()
		"tether_update":
			var out := msg.duplicate()
			out["peer_id"] = pid
			_broadcast_json(pid, false, out)
		"player_walk":
			var w: Variant = msg.get("walk", {})
			if w is Dictionary:
				p["walk"] = w
				_broadcast_json(pid, false, {
					"type": "player_walk",
					"peer_id": pid,
					"nickname": str(p["nickname"]),
					"walk": w,
				})
		"vehicle_custom":
			var c: Variant = msg.get("custom", {})
			if c is Dictionary:
				p["custom"] = c
				if (c as Dictionary).has("paused"):
					p["paused"] = bool((c as Dictionary).get("paused", false))
				_broadcast_json(pid, false, {
					"type": "vehicle_custom",
					"peer_id": pid,
					"nickname": str(p["nickname"]),
					"custom": c,
				})
		"peer_paused":
			var is_p := bool(msg.get("paused", false))
			p["paused"] = is_p
			_broadcast_json(pid, false, {
				"type": "peer_paused",
				"peer_id": pid,
				"paused": is_p,
			})
		"room_time":
			if pid != int(room.get("host_peer_id", 0)):
				return
			var th := fposmod(float(msg.get("time_hours", room.get("time_hours", 13.0))), 24.0)
			var tf := bool(msg.get("time_flow", room.get("time_flow", false)))
			var ann := bool(msg.get("announce", false))
			room["time_hours"] = th
			room["time_flow"] = tf
			_broadcast_json(pid, false, {
				"type": "room_time",
				"time_hours": th,
				"time_flow": tf,
				"announce": ann,
				"by": str(p.get("nickname", "Host")),
			})
		"room_weather":
			if pid != int(room.get("host_peer_id", 0)):
				return
			var w: Variant = msg.get("weather", {})
			if w is Dictionary:
				room["weather"] = (w as Dictionary).duplicate(true)
				_broadcast_json(pid, false, {
					"type": "room_weather",
					"weather": room["weather"],
					"announce": bool(msg.get("announce", false)),
					"by": str(p.get("nickname", "Host")),
				})
		"vehicle_impact":
			var tid := int(msg.get("target_peer_id", 0))
			if tid > 0 and _peers.has(tid) and bool(_peers[tid].get("in_room", false)):
				var out := msg.duplicate()
				out["peer_id"] = pid
				_send_json(tid, out)

func _leave_room(pid: int) -> void:
	if not _peers.has(pid):
		return
	var p: Dictionary = _peers[pid]
	if not bool(p.get("in_room", false)):
		return
	p["in_room"] = false
	p["vehicle"] = {}
	p["walk"] = {}
	p["custom"] = {}
	var summary := _room_summary()
	_broadcast_json(pid, false, {
		"type": "peer_left",
		"peer_id": pid,
		"nickname": str(p.get("nickname", "Driver")),
		"players": int(summary["players"]),
	})
	if int(room.get("host_peer_id", 0)) == pid:
		var next_host := 0
		for oid in _peers.keys():
			if bool(_peers[oid].get("in_room", false)):
				next_host = int(oid)
				break
		room["host_peer_id"] = next_host
		if next_host > 0:
			room["host_name"] = str(_peers[next_host].get("nickname", "Host"))
			_broadcast_json(0, true, {
				"type": "host_changed",
				"host_peer_id": next_host,
				"host_name": room["host_name"],
			})
	_broadcast_beacon()

func _disconnect_peer(pid: int) -> void:
	if not _peers.has(pid):
		return
	_leave_room(pid)
	var ws: WebSocketPeer = _peers[pid].get("ws", null)
	if ws != null:
		ws.close(1000, "disconnect")
	_peers.erase(pid)
