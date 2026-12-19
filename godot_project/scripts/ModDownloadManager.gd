extends Node
class_name ModDownloadManager

# Global non-blocking download & installation manager for Rixof Mod Hub.
# - Runs independently of active UI screen (background streaming over HTTPClient in worker threads)
# - Concurrency limit (MAX_CONCURRENT = 2) + FIFO queue
# - Supports HTTP Range Requests (206 Partial Content resume on interrupted downloads)
# - Verifies file size, SHA-256 checksum, and ZIP security before handing off to ModImporter.gd
# - Atomic safe updates (keeps old version intact on failure)
# - Renders a compact global circular progress indicator + expandable Downloads Panel

signal task_updated(hub_id: String, task_state: Dictionary)
signal mod_installed(hub_id: String, local_mod_id: String, result: Dictionary)
signal mod_failed(hub_id: String, error_msg: String)
signal local_import_progress(task_id: String, pct: float, status_text: String)

const MAX_CONCURRENT := 2
const DOWNLOAD_DIR := "user://mods_inbox/_hub_dl"
const MOD_IMPORTER_SCRIPT := preload("res://scripts/ModImporter.gd")

var client: ModHubClient = null
var sim_node: Object = null
var on_mod_installed_cb: Callable = Callable()

# hub_id -> task Dictionary
var tasks: Dictionary = {}
var task_order: Array[String] = []
var _active_threads: Dictionary = {} # hub_id -> Thread
var _cancel_flags: Dictionary = {}   # hub_id -> bool (protected by _mutex)
var _mutex := Mutex.new()

# Global floating circular indicator + Downloads drawer UI
var indicator_root: Control = null
var indicator_btn: Control = null
var drawer_panel: PanelContainer = null
var drawer_list_vbox: VBoxContainer = null
var drawer_summary_lbl: Label = null
var _ui_refresh_accum := 0.0

class _CircularIndicator extends Control:
	var progress: float = 0.0
	var active_count: int = 0
	var clicked_cb: Callable = Callable()

	func _init() -> void:
		custom_minimum_size = Vector2(58, 58)
		mouse_filter = Control.MOUSE_FILTER_STOP

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseButton and (event as InputEventMouseButton).pressed and (event as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
			if clicked_cb.is_valid():
				clicked_cb.call()
			accept_event()
		elif event is InputEventScreenTouch and (event as InputEventScreenTouch).pressed:
			if clicked_cb.is_valid():
				clicked_cb.call()
			accept_event()

	func _draw() -> void:
		var c := size * 0.5
		var r := minf(size.x, size.y) * 0.44
		draw_circle(c, r + 3.0, Color(0.07, 0.09, 0.13, 0.94))
		draw_arc(c, r, 0.0, TAU, 48, Color(0.24, 0.30, 0.40, 0.85), 4.5, true)
		var sweep := clampf(progress, 0.02, 1.0) * TAU
		draw_arc(c, r, -PI * 0.5, -PI * 0.5 + sweep, 48, Color(0.95, 0.44, 0.14, 1.0), 4.5, true)
		var font := ThemeDB.fallback_font
		var txt := "%d%%" % int(round(progress * 100.0))
		var tsize := font.get_string_size(txt, HORIZONTAL_ALIGNMENT_CENTER, -1, 13)
		draw_string(font, c + Vector2(-tsize.x * 0.5, 4.0), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Color(0.96, 0.98, 1.0))
		if active_count > 1:
			draw_circle(Vector2(size.x - 10.0, 10.0), 9.0, Color(0.92, 0.40, 0.12, 1.0))
			var btxt := str(active_count)
			var bs := font.get_string_size(btxt, HORIZONTAL_ALIGNMENT_CENTER, -1, 11)
			draw_string(font, Vector2(size.x - 10.0 - bs.x * 0.5, 14.0), btxt, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(1, 1, 1))

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	DirAccess.make_dir_recursive_absolute(DOWNLOAD_DIR)
	_cleanup_stale_temp_files()

func _exit_tree() -> void:
	_mutex.lock()
	for k in _cancel_flags.keys():
		_cancel_flags[k] = true
	_mutex.unlock()
	for th in _active_threads.values():
		if th is Thread and (th as Thread).is_started():
			(th as Thread).wait_to_finish()
	_active_threads.clear()

func _cleanup_stale_temp_files() -> void:
	# Clean leftover completed .zip staging files from previous crashes; keep .part only if tiny? Actually remove old orphans >24h
	var da := DirAccess.open(DOWNLOAD_DIR)
	if da == null:
		return
	var now := Time.get_unix_time_from_system()
	da.list_dir_begin()
	var fn := da.get_next()
	while not fn.is_empty():
		if not da.current_is_dir():
			var full := DOWNLOAD_DIR.path_join(fn)
			var mtime := FileAccess.get_modified_time(full)
			if now - mtime > 86400:
				DirAccess.remove_absolute(full)
		fn = da.get_next()
	da.list_dir_end()

func build_global_ui(ui_layer: CanvasLayer) -> void:
	indicator_root = Control.new()
	indicator_root.name = "ModDownloadsGlobalUI"
	indicator_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	indicator_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui_layer.add_child(indicator_root)

	var circ := _CircularIndicator.new()
	circ.name = "DownloadsCircularIndicator"
	circ.visible = false
	circ.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	circ.clicked_cb = toggle_drawer
	indicator_root.add_child(circ)
	indicator_btn = circ
	_apply_safe_area_layout()
	if get_viewport() != null and not get_viewport().size_changed.is_connected(_apply_safe_area_layout):
		get_viewport().size_changed.connect(_apply_safe_area_layout)

	drawer_panel = PanelContainer.new()
	drawer_panel.name = "DownloadsDrawerPanel"
	drawer_panel.visible = false
	drawer_panel.set_anchors_preset(Control.PRESET_CENTER)
	drawer_panel.offset_left = -360.0; drawer_panel.offset_right = 360.0
	drawer_panel.offset_top = -230.0; drawer_panel.offset_bottom = 230.0
	drawer_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.94), 2, 20, 20, 16, 16))
	RixofUI.add_edge_accent(drawer_panel, "top", RixofUI.COL_ACCENT, 3.0)
	indicator_root.add_child(drawer_panel)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	drawer_panel.add_child(vb)

	var hdr := HBoxContainer.new()
	hdr.add_theme_constant_override("separation", 10)
	vb.add_child(hdr)

	drawer_summary_lbl = Label.new()
	drawer_summary_lbl.text = Loc.rf("ЗАГРУЗКИ")
	drawer_summary_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	drawer_summary_lbl.add_theme_font_size_override("font_size", 19)
	drawer_summary_lbl.add_theme_color_override("font_color", Color(0.96, 0.98, 1.0))
	hdr.add_child(drawer_summary_lbl)

	var btn_clr := Button.new()
	btn_clr.text = Loc.rf("ОЧИСТИТЬ")
	btn_clr.custom_minimum_size = Vector2(106, 38)
	btn_clr.pressed.connect(clear_finished)
	hdr.add_child(btn_clr)

	var btn_x := Button.new()
	btn_x.text = Loc.rf("ЗАКРЫТЬ")
	btn_x.custom_minimum_size = Vector2(96, 38)
	btn_x.pressed.connect(func(): drawer_panel.visible = false)
	hdr.add_child(btn_x)

	var sc := ScrollContainer.new()
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	vb.add_child(sc)

	drawer_list_vbox = VBoxContainer.new()
	drawer_list_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	drawer_list_vbox.add_theme_constant_override("separation", 10)
	sc.add_child(drawer_list_vbox)

func _compute_safe_insets() -> Dictionary:
	var left := 18.0
	var right := 18.0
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
			left = maxf(left, float(safe.position.x) * sx + 16.0)
			top = maxf(top, float(safe.position.y) * sy + 16.0)
			right = maxf(right, float(maxi(0, win_sz.x - (safe.position.x + safe.size.x))) * sx + 16.0)
			bottom = maxf(bottom, float(maxi(0, win_sz.y - (safe.position.y + safe.size.y))) * sy + 16.0)
	return {"left": left, "right": right, "top": top, "bottom": bottom}

func _apply_safe_area_layout() -> void:
	if indicator_btn == null or not is_instance_valid(indicator_btn):
		return
	var ins := _compute_safe_insets()
	var l: float = float(ins["left"])
	var b: float = float(ins["bottom"])
	# Place floating download progress badge safely inside the display safe area (never under punch-hole camera/notch!)
	indicator_btn.offset_left = l
	indicator_btn.offset_right = l + 58.0
	indicator_btn.offset_bottom = -b
	indicator_btn.offset_top = -(b + 58.0)

func _fetch_small_bytes_sync(full_url: String, redirects_left: int = 3) -> PackedByteArray:
	var u := _parse_url(full_url)
	if u.is_empty():
		return PackedByteArray()
	var hc := HTTPClient.new()
	var tls: TLSOptions = TLSOptions.client() if bool(u["tls"]) else null
	if hc.connect_to_host(str(u["host"]), int(u["port"]), tls) != OK:
		return PackedByteArray()
	var t0 := Time.get_ticks_msec()
	while hc.get_status() in [HTTPClient.STATUS_CONNECTING, HTTPClient.STATUS_RESOLVING]:
		if Time.get_ticks_msec() - t0 > 6000:
			hc.close()
			return PackedByteArray()
		hc.poll()
		OS.delay_msec(15)
	if hc.get_status() != HTTPClient.STATUS_CONNECTED:
		hc.close()
		return PackedByteArray()
	if hc.request(HTTPClient.METHOD_GET, str(u["path"]), PackedStringArray(["User-Agent: Rixof-ModHub-Client/1.0"])) != OK:
		hc.close()
		return PackedByteArray()
	t0 = Time.get_ticks_msec()
	while hc.get_status() == HTTPClient.STATUS_REQUESTING:
		if Time.get_ticks_msec() - t0 > 6000:
			hc.close()
			return PackedByteArray()
		hc.poll()
		OS.delay_msec(15)
	if not hc.has_response():
		hc.close()
		return PackedByteArray()
	var code := hc.get_response_code()
	if code in [301, 302, 303, 307, 308] and redirects_left > 0:
		var hdrs := hc.get_response_headers_as_dictionary()
		var loc := ""
		for hk in hdrs.keys():
			if str(hk).to_lower() == "location":
				loc = str(hdrs[hk]).strip_edges()
				break
		hc.close()
		if not loc.is_empty():
			if loc.begins_with("/") and client != null:
				loc = client.resolve_url(loc)
			return _fetch_small_bytes_sync(loc, redirects_left - 1)
		return PackedByteArray()
	if code != 200:
		hc.close()
		return PackedByteArray()
	var out := PackedByteArray()
	t0 = Time.get_ticks_msec()
	while hc.get_status() == HTTPClient.STATUS_BODY:
		if Time.get_ticks_msec() - t0 > 8000 or out.size() > 6 * 1024 * 1024:
			break
		hc.poll()
		var ch := hc.read_response_body_chunk()
		if ch.size() > 0:
			out.append_array(ch)
		else:
			OS.delay_msec(10)
	hc.close()
	return out

func toggle_drawer() -> void:
	if drawer_panel != null:
		drawer_panel.visible = not drawer_panel.visible
		if drawer_panel.visible:
			_refresh_drawer_ui()

func enqueue_mod(mod_meta: Dictionary, is_update: bool = false) -> void:
	var hub_id := str(mod_meta.get("id", "")).strip_edges()
	if hub_id.is_empty():
		return
	if tasks.has(hub_id):
		var st := str(tasks[hub_id].get("state", ""))
		if st in ["queued", "downloading", "verifying", "installing"]:
			return

	var candidates: Array = []
	if client != null:
		candidates = client.build_download_candidates(mod_meta)
	var dl_url := ""
	if not candidates.is_empty():
		dl_url = str((candidates[0] as Dictionary).get("url", ""))
	else:
		dl_url = client.resolve_url(str(mod_meta.get("download_url", "/api/v1/mods/" + hub_id + "/download"))) if client != null else str(mod_meta.get("download_url", ""))
		candidates = [{"id": "primary", "name": "Основной (Европа)", "name_en": "Primary (Europe)", "region": "eu", "url": dl_url}]
	var part_path := DOWNLOAD_DIR.path_join(hub_id + ".zip.part")
	var t := {
		"hub_id": hub_id,
		"title": str(mod_meta.get("title", hub_id)),
		"version": str(mod_meta.get("version", mod_meta.get("latest_version", "1.0.0"))),
		"download_url": dl_url,
		"download_candidates": candidates,
		"active_server": "",
		"failover_used": false,
		"expected_size": int(mod_meta.get("archive_size", 0)),
		"expected_sha256": str(mod_meta.get("archive_sha256", "")).to_lower(),
		"part_path": part_path,
		"mod_meta": mod_meta.duplicate(true),
		"is_update": is_update,
		"state": "queued",
		"progress": 0.0,
		"downloaded_bytes": 0,
		"total_bytes": int(mod_meta.get("archive_size", 0)),
		"speed_bps": 0.0,
		"eta_seconds": -1.0,
		"error": "",
		"install_step": "",
	}
	tasks[hub_id] = t
	if not task_order.has(hub_id):
		task_order.append(hub_id)
	_mutex.lock()
	_cancel_flags[hub_id] = false
	_mutex.unlock()
	task_updated.emit(hub_id, t.duplicate())
	_pump_queue()
	_refresh_indicator()

func enqueue_local_zip(zip_path: String, quiet: bool = false) -> String:
	var clean_p := zip_path.strip_edges()
	if clean_p.is_empty():
		return ""
	for hid in task_order:
		var ex: Dictionary = tasks.get(hid, {})
		if bool(ex.get("is_local_zip", false)) and str(ex.get("zip_path", "")) == clean_p:
			var st := str(ex.get("state", ""))
			if st in ["queued", "installing"]:
				return hid
	var display_name := clean_p.get_file()
	if display_name.is_empty() or display_name.begins_with("document:") or display_name.find("%") != -1:
		var dec := clean_p.uri_decode()
		var sep_i := maxi(dec.rfind("/"), dec.rfind(":"))
		if sep_i != -1 and sep_i + 1 < dec.length():
			display_name = dec.substr(sep_i + 1)
	if display_name.is_empty():
		display_name = "archive.zip"
	var task_id := "local_zip_%d" % Time.get_ticks_msec()
	while tasks.has(task_id):
		task_id += "_1"
	var t := {
		"hub_id": task_id,
		"is_local_zip": true,
		"quiet": quiet,
		"zip_path": clean_p,
		"title": display_name,
		"version": "",
		"download_url": "",
		"download_candidates": [],
		"active_server": "",
		"failover_used": false,
		"expected_size": 0,
		"expected_sha256": "",
		"part_path": "",
		"mod_meta": {},
		"is_update": false,
		"state": "queued",
		"progress": 0.03,
		"downloaded_bytes": 0,
		"total_bytes": 0,
		"speed_bps": 0.0,
		"eta_seconds": -1.0,
		"error": "",
		"install_step": Loc.rf("Подготовка архива..."),
	}
	tasks[task_id] = t
	task_order.append(task_id)
	_mutex.lock()
	_cancel_flags[task_id] = false
	_mutex.unlock()
	task_updated.emit(task_id, t.duplicate())
	_pump_queue()
	_refresh_indicator()
	return task_id

func cancel_task(hub_id: String) -> void:
	if not tasks.has(hub_id):
		return
	_mutex.lock()
	_cancel_flags[hub_id] = true
	_mutex.unlock()
	var t: Dictionary = tasks[hub_id]
	if str(t.get("state", "")) == "queued":
		t["state"] = "cancelled"
		t["error"] = Loc.rf("Загрузка отменена")
		task_updated.emit(hub_id, t.duplicate())
		_refresh_indicator()
		_refresh_drawer_ui()

func retry_task(hub_id: String) -> void:
	if not tasks.has(hub_id):
		return
	var t: Dictionary = tasks[hub_id]
	if client != null and t.get("mod_meta") is Dictionary:
		var cands := client.build_download_candidates(t["mod_meta"] as Dictionary)
		if not cands.is_empty():
			t["download_candidates"] = cands
			t["download_url"] = str((cands[0] as Dictionary).get("url", t.get("download_url", "")))
	t["state"] = "queued"
	t["error"] = ""
	t["active_server"] = ""
	t["failover_used"] = false
	t["speed_bps"] = 0.0
	t["eta_seconds"] = -1.0
	_mutex.lock()
	_cancel_flags[hub_id] = false
	_mutex.unlock()
	task_updated.emit(hub_id, t.duplicate())
	_pump_queue()
	_refresh_indicator()

func clear_finished() -> void:
	var keep: Array[String] = []
	for hid in task_order:
		var st := str(tasks.get(hid, {}).get("state", ""))
		if st in ["queued", "downloading", "verifying", "installing"]:
			keep.append(hid)
		else:
			tasks.erase(hid)
	task_order = keep
	_refresh_indicator()
	_refresh_drawer_ui()

func get_task_state(hub_id: String) -> Dictionary:
	return tasks.get(hub_id, {})

func get_active_count() -> int:
	var n := 0
	for t in tasks.values():
		if str(t.get("state", "")) in ["queued", "downloading", "verifying", "installing"]:
			n += 1
	return n

func _process(delta: float) -> void:
	_ui_refresh_accum += delta
	if _ui_refresh_accum >= 0.2:
		_ui_refresh_accum = 0.0
		if get_active_count() > 0 or (indicator_btn != null and indicator_btn.visible):
			_refresh_indicator()
			if drawer_panel != null and drawer_panel.visible:
				_refresh_drawer_ui()

func _pump_queue() -> void:
	while _active_threads.size() < MAX_CONCURRENT:
		var next_id := ""
		for hid in task_order:
			if str(tasks.get(hid, {}).get("state", "")) == "queued":
				next_id = hid
				break
		if next_id.is_empty():
			break
		if bool(tasks.get(next_id, {}).get("is_local_zip", false)):
			_start_local_zip_worker(next_id)
		else:
			_start_download_worker(next_id)

func _start_local_zip_worker(task_id: String) -> void:
	var t: Dictionary = tasks[task_id]
	t["state"] = "installing"
	t["progress"] = 0.05
	t["error"] = ""
	t["install_step"] = Loc.rf("Обработка архива...")
	task_updated.emit(task_id, t.duplicate())
	_refresh_indicator()

	var th := Thread.new()
	_active_threads[task_id] = th
	var zip_path := str(t.get("zip_path", ""))
	th.start(_local_zip_thread_fn.bind(task_id, zip_path))

func _local_zip_thread_fn(task_id: String, zip_path: String) -> void:
	var importer = MOD_IMPORTER_SCRIPT.new()
	importer.progress_changed.connect(func(pct: float, txt: String):
		call_deferred("_on_local_zip_progress", task_id, pct, txt)
	)
	var res: Dictionary = importer.import_zip_with_options(zip_path, sim_node, {})
	res["is_local_zip"] = true
	call_deferred("_on_install_complete", task_id, res)

func _on_local_zip_progress(task_id: String, pct: float, _txt: String) -> void:
	if not tasks.has(task_id):
		return
	var t: Dictionary = tasks[task_id]
	t["progress"] = clampf(pct / 100.0, 0.03, 0.99)
	var clean_step := Loc.rf("Установка «%s»... %d%%") % [str(t.get("title", "mod.zip")), clampi(int(round(pct)), 1, 99)]
	t["install_step"] = clean_step
	task_updated.emit(task_id, t.duplicate())
	local_import_progress.emit(task_id, pct, clean_step)
	_refresh_indicator()

func _start_download_worker(hub_id: String) -> void:
	var t: Dictionary = tasks[hub_id]
	t["state"] = "downloading"
	t["error"] = ""
	task_updated.emit(hub_id, t.duplicate())

	var th := Thread.new()
	_active_threads[hub_id] = th
	var cands: Array = t.get("download_candidates", [])
	if cands.is_empty():
		cands = [{"id": "primary", "name": "Основной (Европа)", "name_en": "Primary (Europe)", "region": "eu", "url": str(t["download_url"])}]
	var cfg := {
		"hub_id": hub_id,
		"url": str(t["download_url"]),
		"candidates": cands.duplicate(true),
		"part_path": str(t["part_path"]),
		"expected_size": int(t["expected_size"]),
		"expected_sha256": str(t["expected_sha256"]),
		"is_ru": Loc.is_ru(),
	}
	th.start(_download_thread_fn.bind(cfg))

func _is_cancelled(hub_id: String) -> bool:
	_mutex.lock()
	var c := bool(_cancel_flags.get(hub_id, false))
	_mutex.unlock()
	return c

func _parse_url(raw: String) -> Dictionary:
	var use_tls := raw.begins_with("https://")
	var rest := raw.substr(8) if use_tls else (raw.substr(7) if raw.begins_with("http://") else raw)
	var slash := rest.find("/")
	var host_port := rest if slash == -1 else rest.substr(0, slash)
	var path := "/" if slash == -1 else rest.substr(slash)
	var host := host_port
	var port := 443 if use_tls else 80
	var colon := host_port.rfind(":")
	if colon != -1 and host_port.find("]") == -1:
		host = host_port.substr(0, colon)
		port = int(host_port.substr(colon + 1))
	return {"tls": use_tls, "host": host, "port": port, "path": path}

func _resolve_redirect_url(base_url: String, loc: String) -> String:
	var l := loc.strip_edges()
	if l.is_empty():
		return ""
	if l.begins_with("http://") or l.begins_with("https://"):
		return l
	var p := _parse_url(base_url)
	var scheme := "https" if bool(p["tls"]) else "http"
	var def_port := 443 if bool(p["tls"]) else 80
	var port_part := (":%d" % int(p["port"])) if int(p["port"]) != def_port else ""
	var origin := "%s://%s%s" % [scheme, str(p["host"]), port_part]
	if l.begins_with("/"):
		return origin + l
	return origin + "/" + l

func _download_single_attempt(hub_id: String, raw_url: String, part_path: String, exp_sz: int, redirects_left: int = 5) -> Dictionary:
	var parsed := _parse_url(raw_url)
	if str(parsed.get("host", "")).is_empty():
		return {"ok": false, "retryable": false, "downloaded": 0, "progressed": false, "error": Loc.rf("Некорректный URL загрузки.")}

	# Check existing partial file for HTTP Range resume
	var existing_bytes: int = 0
	if FileAccess.file_exists(part_path):
		var ef := FileAccess.open(part_path, FileAccess.READ)
		if ef != null:
			existing_bytes = ef.get_length()
			ef.close()
	if exp_sz > 0 and existing_bytes > exp_sz:
		DirAccess.remove_absolute(part_path)
		existing_bytes = 0

	var hc := HTTPClient.new()
	var tls_opts := TLSOptions.client() if bool(parsed["tls"]) else null
	var cerr := hc.connect_to_host(str(parsed["host"]), int(parsed["port"]), tls_opts)
	if cerr != OK:
		return {"ok": false, "retryable": true, "downloaded": existing_bytes, "progressed": false, "error": Loc.rf("Не удалось подключиться к серверу загрузки.")}

	var start_ms := Time.get_ticks_msec()
	while hc.get_status() == HTTPClient.STATUS_CONNECTING or hc.get_status() == HTTPClient.STATUS_RESOLVING:
		if _is_cancelled(hub_id):
			hc.close()
			return {"ok": false, "cancelled": true, "downloaded": existing_bytes}
		hc.poll()
		if Time.get_ticks_msec() - start_ms > 15000:
			hc.close()
			return {"ok": false, "retryable": true, "downloaded": existing_bytes, "progressed": false, "error": Loc.rf("Таймаут подключения к серверу.")}
		OS.delay_msec(15)

	if hc.get_status() != HTTPClient.STATUS_CONNECTED:
		hc.close()
		return {"ok": false, "retryable": true, "downloaded": existing_bytes, "progressed": false, "error": Loc.rf("Соединение с сервером не установлено.")}

	var headers := PackedStringArray(["User-Agent: Rixof-ModHub-Client/1.0"])
	if existing_bytes > 0:
		headers.append("Range: bytes=%d-" % existing_bytes)

	if hc.request(HTTPClient.METHOD_GET, str(parsed["path"]), headers) != OK:
		hc.close()
		return {"ok": false, "retryable": true, "downloaded": existing_bytes, "progressed": false, "error": Loc.rf("Ошибка отправки запроса скачивания.")}

	var req_ms := Time.get_ticks_msec()
	while hc.get_status() == HTTPClient.STATUS_REQUESTING:
		if _is_cancelled(hub_id):
			hc.close()
			return {"ok": false, "cancelled": true, "downloaded": existing_bytes}
		hc.poll()
		if Time.get_ticks_msec() - req_ms > 15000:
			hc.close()
			return {"ok": false, "retryable": true, "downloaded": existing_bytes, "progressed": false, "error": Loc.rf("Превышено время ожидания ответа сервера.")}
		OS.delay_msec(10)

	if not hc.has_response():
		hc.close()
		return {"ok": false, "retryable": true, "downloaded": existing_bytes, "progressed": false, "error": Loc.rf("Сервер не вернул ответ.")}

	var code := hc.get_response_code()
	if code in [301, 302, 303, 307, 308] and redirects_left > 0:
		var hdrs := hc.get_response_headers_as_dictionary()
		var loc := ""
		for hk in hdrs.keys():
			if str(hk).to_lower() == "location":
				loc = str(hdrs[hk]).strip_edges()
				break
		hc.close()
		var next_url := _resolve_redirect_url(raw_url, loc)
		if not next_url.is_empty():
			return _download_single_attempt(hub_id, next_url, part_path, exp_sz, redirects_left - 1)
		return {"ok": false, "retryable": false, "downloaded": existing_bytes, "progressed": false, "error": Loc.rf("Сервер вернул некорректное перенаправление.")}

	var resp_len := hc.get_response_body_length()
	var resume_ok := (code == 206 and existing_bytes > 0)
	if code == 416 and existing_bytes > 0 and exp_sz > 0 and existing_bytes == exp_sz:
		# Already fully downloaded on disk — proceed directly to verification!
		hc.close()
		return {"ok": true, "downloaded": existing_bytes}
	if code != 200 and code != 206:
		hc.close()
		return {"ok": false, "retryable": (code >= 500 or code == 429 or code == 408), "downloaded": existing_bytes, "progressed": false, "error": Loc.rf("Сервер вернул ошибку загрузки (%d).") % code}

	var out_fa: FileAccess = null
	var downloaded := 0
	var total := exp_sz
	if resume_ok:
		out_fa = FileAccess.open(part_path, FileAccess.READ_WRITE)
		if out_fa != null:
			out_fa.seek_end()
			downloaded = existing_bytes
			if resp_len > 0:
				total = existing_bytes + resp_len
	if out_fa == null:
		out_fa = FileAccess.open(part_path, FileAccess.WRITE)
		downloaded = 0
		if resp_len > 0:
			total = resp_len
	if out_fa == null:
		hc.close()
		return {"ok": false, "retryable": false, "downloaded": 0, "progressed": false, "error": Loc.rf("Недостаточно прав или места для записи файла.")}

	var dl_start_ms := Time.get_ticks_msec()
	var session_bytes := 0
	var last_emit_ms := dl_start_ms
	var last_data_ms := dl_start_ms
	var stalled := false

	while hc.get_status() == HTTPClient.STATUS_BODY:
		if _is_cancelled(hub_id):
			out_fa.close()
			hc.close()
			return {"ok": false, "cancelled": true, "downloaded": downloaded}
		hc.poll()
		var chunk := hc.read_response_body_chunk()
		var now_ms := Time.get_ticks_msec()
		if chunk.size() > 0:
			out_fa.store_buffer(chunk)
			downloaded += chunk.size()
			session_bytes += chunk.size()
			last_data_ms = now_ms
			if now_ms - last_emit_ms >= 120:
				last_emit_ms = now_ms
				var elapsed := maxf(0.05, float(now_ms - dl_start_ms) / 1000.0)
				var speed := float(session_bytes) / elapsed
				call_deferred("_on_download_progress", hub_id, downloaded, total, speed)
		else:
			if now_ms - last_data_ms > 15000:
				stalled = true
				break
			OS.delay_msec(8)

	out_fa.flush()
	out_fa.close()
	var end_status := hc.get_status()
	hc.close()

	if stalled:
		return {"ok": false, "retryable": true, "downloaded": downloaded, "progressed": session_bytes > 0, "error": Loc.rf("Загрузка зависла (таймаут потока данных).")}
	if end_status != HTTPClient.STATUS_CONNECTED and end_status != HTTPClient.STATUS_DISCONNECTED:
		return {"ok": false, "retryable": true, "downloaded": downloaded, "progressed": session_bytes > 0, "error": Loc.rf("Соединение прервано во время скачивания.")}
	if total > 0 and downloaded < total:
		return {"ok": false, "retryable": true, "downloaded": downloaded, "progressed": session_bytes > 0, "error": Loc.rf("Загрузка прервалась (%d / %d байт). Нажмите «Повторить» для докачки.") % [downloaded, total]}

	return {"ok": true, "downloaded": downloaded}

func _download_thread_fn(cfg: Dictionary) -> void:
	var hub_id: String = cfg["hub_id"]
	var part_path: String = cfg["part_path"]
	var exp_sz: int = int(cfg["expected_size"])
	var is_ru: bool = bool(cfg.get("is_ru", true))
	var candidates: Array = cfg.get("candidates", [])
	if candidates.is_empty():
		candidates = [{"id": "primary", "name": "Основной (Европа)", "name_en": "Primary (Europe)", "url": str(cfg["url"])}]

	var last_err := Loc.rf("Не удалось скачать модификацию.")
	var last_downloaded := 0

	for ci in range(candidates.size()):
		var cand: Dictionary = candidates[ci] if candidates[ci] is Dictionary else {"url": str(candidates[ci])}
		var cand_url := str(cand.get("url", "")).strip_edges()
		if cand_url.is_empty():
			continue
		var srv_name := str(cand.get("name", "")) if is_ru else str(cand.get("name_en", cand.get("name", "")))
		if srv_name.is_empty():
			srv_name = str(cand.get("id", "mirror"))
		call_deferred("_on_download_server_changed", hub_id, srv_name, ci > 0)

		# Try up to 3 automatic attempts per mirror (seamless HTTP Range resume on mid-stream drops),
		# then immediately failover to the next mirror preserving already downloaded bytes in .part!
		var max_attempts := 3
		for attempt in range(max_attempts):
			if _is_cancelled(hub_id):
				call_deferred("_on_download_finished", hub_id, false, "__cancelled__", last_downloaded)
				return
			if attempt > 0:
				var wait_ms := 800 if attempt == 1 else 1600
				var waited := 0
				while waited < wait_ms:
					if _is_cancelled(hub_id):
						call_deferred("_on_download_finished", hub_id, false, "__cancelled__", last_downloaded)
						return
					OS.delay_msec(50)
					waited += 50

			var res := _download_single_attempt(hub_id, cand_url, part_path, exp_sz, 5)
			last_downloaded = int(res.get("downloaded", last_downloaded))
			if bool(res.get("cancelled", false)):
				call_deferred("_on_download_finished", hub_id, false, "__cancelled__", last_downloaded)
				return
			if bool(res.get("ok", false)):
				call_deferred("_on_download_finished", hub_id, true, "", last_downloaded)
				return
			last_err = str(res.get("error", last_err))
			var retryable := bool(res.get("retryable", false))
			var progressed := bool(res.get("progressed", false))
			# If a secondary mirror exists and this mirror didn't make progress at all (connect fail / 404 / instant stall),
			# failover immediately after 1 retry instead of stalling the user!
			if not retryable:
				break
			if ci + 1 < candidates.size() and not progressed and attempt >= 1:
				break

	call_deferred("_on_download_finished", hub_id, false, last_err, last_downloaded)

func _on_download_server_changed(hub_id: String, server_name: String, is_failover: bool) -> void:
	if not tasks.has(hub_id):
		return
	var t: Dictionary = tasks[hub_id]
	t["active_server"] = server_name
	if is_failover:
		t["failover_used"] = true
	task_updated.emit(hub_id, t.duplicate())

func _on_download_progress(hub_id: String, downloaded: int, total: int, speed_bps: float) -> void:
	if not tasks.has(hub_id):
		return
	var t: Dictionary = tasks[hub_id]
	t["downloaded_bytes"] = downloaded
	if total > 0:
		t["total_bytes"] = total
		t["progress"] = clampf(float(downloaded) / float(total), 0.0, 0.99)
	t["speed_bps"] = speed_bps
	if speed_bps > 100.0 and total > downloaded:
		t["eta_seconds"] = float(total - downloaded) / speed_bps
	else:
		t["eta_seconds"] = -1.0
	task_updated.emit(hub_id, t.duplicate())

func _on_download_finished(hub_id: String, ok: bool, err_msg: String, downloaded: int) -> void:
	if _active_threads.has(hub_id):
		var th: Thread = _active_threads[hub_id]
		if th.is_started():
			th.wait_to_finish()
		_active_threads.erase(hub_id)

	if not tasks.has(hub_id):
		_pump_queue()
		return
	var t: Dictionary = tasks[hub_id]
	t["downloaded_bytes"] = downloaded

	if not ok:
		if err_msg == "__cancelled__":
			t["state"] = "cancelled"
			t["error"] = Loc.rf("Загрузка отменена")
			if FileAccess.file_exists(str(t["part_path"])):
				DirAccess.remove_absolute(str(t["part_path"]))
		else:
			t["state"] = "error"
			t["error"] = err_msg
			mod_failed.emit(hub_id, err_msg)
		task_updated.emit(hub_id, t.duplicate())
		_pump_queue()
		_refresh_indicator()
		return

	# Step 3-4: Verify SHA-256 & ZIP security in worker thread, then install through existing ModImporter.gd!
	t["state"] = "verifying"
	t["progress"] = 0.92
	t["speed_bps"] = 0.0
	t["eta_seconds"] = -1.0
	task_updated.emit(hub_id, t.duplicate())

	var th_inst := Thread.new()
	_active_threads[hub_id] = th_inst
	th_inst.start(_verify_and_install_thread.bind(t.duplicate(true)))

func _verify_and_install_thread(t_copy: Dictionary) -> void:
	var hub_id: String = t_copy["hub_id"]
	var part_path: String = t_copy["part_path"]
	var exp_sha: String = str(t_copy.get("expected_sha256", "")).to_lower()

	var actual_sha := MOD_IMPORTER_SCRIPT.compute_file_sha256(part_path)
	if not exp_sha.is_empty() and actual_sha != exp_sha:
		DirAccess.remove_absolute(part_path)
		call_deferred("_on_install_complete", hub_id, {"ok": false, "error": Loc.rf("Контрольная сумма SHA-256 не совпала. Повторите загрузку.")})
		return

	call_deferred("_on_install_stage", hub_id, "installing", 0.96)

	var importer = MOD_IMPORTER_SCRIPT.new()
	var mod_meta: Dictionary = t_copy.get("mod_meta", {})
	var cover_bytes := PackedByteArray()
	if client != null:
		var cover_urls: Array[String] = []
		for u in client.pick_image_urls(str(mod_meta.get("primary_image_url", "")), str(mod_meta.get("primary_image_mirror_url", ""))):
			if not cover_urls.has(u):
				cover_urls.append(u)
		for u in client.pick_image_urls(str(mod_meta.get("thumbnail_url", "")), str(mod_meta.get("thumbnail_mirror_url", ""))):
			if not cover_urls.has(u):
				cover_urls.append(u)
		for img_item in mod_meta.get("images", []):
			if img_item is Dictionary:
				var idict := img_item as Dictionary
				for u in client.pick_image_urls(str(idict.get("url", idict.get("image_url", ""))), str(idict.get("mirror_url", ""))):
					if not cover_urls.has(u):
						cover_urls.append(u)
				for u in client.pick_image_urls(str(idict.get("thumb_url", "")), str(idict.get("thumb_mirror_url", ""))):
					if not cover_urls.has(u):
						cover_urls.append(u)
		for cu in cover_urls:
			cover_bytes = client.get_cached_image_bytes(cu)
			if cover_bytes.size() >= 16:
				break
		if cover_bytes.size() < 16:
			for cu in cover_urls:
				var fetch_u := client.resolve_url(cu)
				if not fetch_u.is_empty():
					cover_bytes = _fetch_small_bytes_sync(fetch_u)
					if cover_bytes.size() >= 16:
						break

	var opts := {
		"hub_id": hub_id,
		"version": str(t_copy.get("version", "1.0.0")),
		"expected_sha256": exp_sha,
		"hub_meta": mod_meta,
		"cover_image_bytes": cover_bytes,
	}
	var existing := MOD_IMPORTER_SCRIPT.find_installed_by_hub_id(hub_id)
	if not existing.is_empty():
		opts["target_mod_id"] = str(existing.get("id", ""))

	var res: Dictionary = importer.import_zip_with_options(part_path, sim_node, opts)
	# Always clean temporary archive after install attempt
	if FileAccess.file_exists(part_path):
		DirAccess.remove_absolute(part_path)
	call_deferred("_on_install_complete", hub_id, res)

func _on_install_stage(hub_id: String, st: String, prog: float) -> void:
	if not tasks.has(hub_id):
		return
	var t: Dictionary = tasks[hub_id]
	t["state"] = st
	t["progress"] = prog
	task_updated.emit(hub_id, t.duplicate())

func _on_install_complete(hub_id: String, res: Dictionary) -> void:
	if _active_threads.has(hub_id):
		var th: Thread = _active_threads[hub_id]
		if th.is_started():
			th.wait_to_finish()
		_active_threads.erase(hub_id)

	if tasks.has(hub_id):
		var t: Dictionary = tasks[hub_id]
		res["quiet"] = bool(t.get("quiet", false))
		if bool(res.get("ok", false)):
			t["state"] = "installed"
			t["progress"] = 1.0
			t["error"] = ""
			task_updated.emit(hub_id, t.duplicate())
			# Compatibility analysis runs here, on the main thread, after the worker finished:
			# RoRSimulationNode calls are not thread-safe. Result is cached in vehicle.json.
			var cat := str(res.get("category", "")).to_lower()
			if cat not in ["map", "assetpack"] and not str(res.get("dir", "")).is_empty():
				res["compat_summary"] = ModImporter.analyze_installed_vehicle_mod(str(res.get("dir", "")), sim_node)
			if on_mod_installed_cb.is_valid():
				on_mod_installed_cb.call(res)
			mod_installed.emit(hub_id, str(res.get("id", "")), res)
		else:
			t["state"] = "error"
			t["error"] = str(res.get("error", Loc.rf("Ошибка установки модификации")))
			task_updated.emit(hub_id, t.duplicate())
			mod_failed.emit(hub_id, t["error"])

	_pump_queue()
	_refresh_indicator()
	if drawer_panel != null and drawer_panel.visible:
		_refresh_drawer_ui()

func _refresh_indicator() -> void:
	if indicator_btn == null:
		return
	var active := 0
	var sum_prog := 0.0
	for t in tasks.values():
		var st := str(t.get("state", ""))
		if st in ["queued", "downloading", "verifying", "installing"]:
			active += 1
			sum_prog += float(t.get("progress", 0.0))
	var circ := indicator_btn as _CircularIndicator
	circ.active_count = active
	circ.progress = (sum_prog / float(active)) if active > 0 else 0.0
	circ.visible = active > 0
	circ.queue_redraw()

func _refresh_drawer_ui() -> void:
	if drawer_list_vbox == null:
		return
	for c in drawer_list_vbox.get_children():
		c.queue_free()

	var active := get_active_count()
	if drawer_summary_lbl != null:
		drawer_summary_lbl.text = Loc.rf("ЗАГРУЗКИ  (%d активн. / %d всего)") % [active, task_order.size()]

	if task_order.is_empty():
		var empty := Label.new()
		empty.text = Loc.rf("Активных загрузок нет.")
		empty.add_theme_color_override("font_color", Color(0.72, 0.78, 0.86))
		drawer_list_vbox.add_child(empty)
		return

	for hid in task_order:
		var t: Dictionary = tasks.get(hid, {})
		if t.is_empty():
			continue
		var card := PanelContainer.new()
		card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_ASPHALT, 2, 14, 14, 10, 10))

		var vb := VBoxContainer.new()
		vb.add_theme_constant_override("separation", 6)
		card.add_child(vb)

		var top := HBoxContainer.new()
		top.add_theme_constant_override("separation", 8)
		vb.add_child(top)

		var tl := Label.new()
		tl.text = str(t.get("title", hid))
		tl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tl.add_theme_font_size_override("font_size", 15)
		tl.add_theme_color_override("font_color", Color(0.96, 0.98, 1.0))
		top.add_child(tl)

		var st := str(t.get("state", ""))
		var st_lbl := Label.new()
		st_lbl.text = _state_label_ru(st)
		st_lbl.add_theme_font_size_override("font_size", 13)
		st_lbl.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24) if st != "error" else Color(1.0, 0.45, 0.45))
		top.add_child(st_lbl)

		if st in ["queued", "downloading"]:
			var bcan := Button.new()
			bcan.text = Loc.rf("Отмена")
			bcan.custom_minimum_size = Vector2(78, 30)
			bcan.pressed.connect(cancel_task.bind(hid))
			top.add_child(bcan)
		elif st in ["error", "cancelled"]:
			var bret := Button.new()
			bret.text = Loc.rf("Повторить")
			bret.custom_minimum_size = Vector2(92, 30)
			bret.pressed.connect(retry_task.bind(hid))
			top.add_child(bret)

		var pb := ProgressBar.new()
		pb.custom_minimum_size = Vector2(0, 8)
		pb.max_value = 100.0
		pb.value = float(t.get("progress", 0.0)) * 100.0
		pb.show_percentage = false
		vb.add_child(pb)

		var info := Label.new()
		var dl_mb := float(t.get("downloaded_bytes", 0)) / 1048576.0
		var tot_mb := float(t.get("total_bytes", 0)) / 1048576.0
		var spd_mb := float(t.get("speed_bps", 0.0)) / 1048576.0
		var eta := float(t.get("eta_seconds", -1.0))
		if not str(t.get("error", "")).is_empty():
			info.text = str(t.get("error", ""))
			info.add_theme_color_override("font_color", Color(1.0, 0.56, 0.52))
		else:
			var parts: Array[String] = []
			var step_s := str(t.get("install_step", "")).strip_edges()
			if st == "installing" and not step_s.is_empty():
				parts.append(step_s)
			var srv_nm := str(t.get("active_server", "")).strip_edges()
			if not srv_nm.is_empty():
				parts.append(srv_nm)
			if tot_mb > 0.0:
				parts.append(Loc.rf("%.1f / %.1f МБ") % [dl_mb, tot_mb])
			elif dl_mb > 0.0:
				parts.append(Loc.rf("%.1f МБ") % dl_mb)
			if spd_mb > 0.01:
				parts.append(Loc.rf("%.2f МБ/с") % spd_mb)
			if eta >= 1.0:
				parts.append(Loc.rf("осталось ~%d сек") % int(round(eta)))
			info.text = "  •  ".join(parts)
			info.add_theme_color_override("font_color", Color(0.72, 0.78, 0.86))
		info.add_theme_font_size_override("font_size", 12)
		vb.add_child(info)

		drawer_list_vbox.add_child(card)

static func _state_label_ru(st: String) -> String:
	match st:
		"queued": return Loc.rf("В очереди")
		"downloading": return Loc.rf("Скачивание")
		"verifying": return Loc.rf("Проверка")
		"installing": return Loc.rf("Установка")
		"installed": return Loc.rf("Установлено")
		"update_available": return Loc.rf("Доступно обновление")
		"cancelled": return Loc.rf("Отменено")
		"error": return Loc.rf("Ошибка")
	return st
