extends Node
class_name ModHubClient

# Native Godot HTTP client + disk/LRU image & metadata cache for Rixof Mod Hub.
# Zero WebView, non-blocking async requests, friendly localized error messages,
# strict offline handling (never presents stale online catalog as downloadable).

signal connectivity_changed(online: bool, message: String)
signal mirrors_updated(mirrors: Array)
signal mirror_mode_changed(mode: String)

const DEFAULT_API_BASE_URL := "https://repo-rixof.nyxora.top"
const CACHE_ROOT := "user://modhub_cache"
const CACHE_IMAGES_DIR := "user://modhub_cache/images"
const CACHE_META_DIR := "user://modhub_cache/meta"
const PREFS_PATH := "user://modhub_cache/prefs.cfg"
const MIRROR_MODES := ["auto", "yandex_kz", "primary"]
const MAX_MEM_TEXTURES := 48
const REQUEST_TIMEOUT_SEC := 12.0

var api_base_url: String = DEFAULT_API_BASE_URL
var is_online: bool = false
var last_error: String = ""
var mirror_mode: String = "auto" # "auto", "yandex_kz", "primary"
var available_mirrors: Array = []

var _tex_cache: Dictionary = {} # url_key -> ImageTexture
var _tex_lru: Array[String] = []
var _inflight_imgs: Dictionary = {} # url_key -> Array[Callable]
var _placeholder_tex: ImageTexture = null

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	DirAccess.make_dir_recursive_absolute(CACHE_IMAGES_DIR)
	DirAccess.make_dir_recursive_absolute(CACHE_META_DIR)
	_load_prefs()

func _load_prefs() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(PREFS_PATH) == OK:
		var m := str(cfg.get_value("network", "mirror_mode", "auto")).strip_edges().to_lower()
		if MIRROR_MODES.has(m):
			mirror_mode = m

func _save_prefs() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("network", "mirror_mode", mirror_mode)
	cfg.save(PREFS_PATH)

func set_mirror_mode(mode: String) -> void:
	var m := mode.strip_edges().to_lower()
	if not MIRROR_MODES.has(m):
		m = "auto"
	if mirror_mode == m:
		return
	mirror_mode = m
	_save_prefs()
	mirror_mode_changed.emit(mirror_mode)

func cycle_mirror_mode() -> String:
	var idx := MIRROR_MODES.find(mirror_mode)
	var next_mode: String = MIRROR_MODES[(idx + 1) % MIRROR_MODES.size()]
	set_mirror_mode(next_mode)
	return mirror_mode

func is_cis_region_preferred() -> bool:
	if Loc.is_ru():
		return true
	var loc := OS.get_locale().to_lower()
	for pref in ["ru", "kk", "be", "uk", "uz", "ky", "az", "hy", "tg"]:
		if loc.begins_with(pref):
			return true
	return false

func has_active_secondary_mirror() -> bool:
	for m in available_mirrors:
		if m is Dictionary and str((m as Dictionary).get("id", "")) != "primary" and bool((m as Dictionary).get("active", true)):
			return true
	return false

func get_mirror_mode_label(mode_override: String = "") -> String:
	var m := mode_override if not mode_override.is_empty() else mirror_mode
	match m:
		"yandex_kz":
			return Loc.rf("YANDEX CLOUD (СНГ / KZ)")
		"primary":
			return Loc.rf("ОСНОВНОЙ (ЕВРОПА)")
		_:
			return Loc.rf("АВТО (ПО РЕГИОНУ)")

func format_server_display_name(srv: Dictionary) -> String:
	var nm := str(srv.get("name", "")) if Loc.is_ru() else str(srv.get("name_en", srv.get("name", "")))
	if nm.is_empty():
		var sid := str(srv.get("id", "primary"))
		if sid == "primary":
			return Loc.rf("Основной (Европа)")
		return "Yandex Cloud (KZ)"
	return nm

func build_download_candidates(mod_meta: Dictionary) -> Array:
	var hub_id := str(mod_meta.get("id", "")).strip_edges()
	var primary_entry: Dictionary = {}
	var secondary_entries: Array = []
	var seen_urls: Dictionary = {}

	var raw_mirrors = mod_meta.get("download_mirrors", [])
	if raw_mirrors is Array:
		for item in raw_mirrors:
			if not (item is Dictionary):
				continue
			var d := item as Dictionary
			var u := resolve_url(str(d.get("url", "")))
			if u.is_empty() or seen_urls.has(u):
				continue
			seen_urls[u] = true
			var entry := {
				"id": str(d.get("id", "primary")),
				"name": str(d.get("name", "")),
				"name_en": str(d.get("name_en", d.get("name", ""))),
				"region": str(d.get("region", "")),
				"url": u,
			}
			if str(entry["id"]) == "primary":
				primary_entry = entry
			else:
				secondary_entries.append(entry)

	if primary_entry.is_empty():
		var fallback_path := str(mod_meta.get("download_url", ""))
		if fallback_path.is_empty() and not hub_id.is_empty():
			fallback_path = "/api/v1/mods/" + hub_id + "/download"
		var pu := resolve_url(fallback_path)
		if not pu.is_empty() and not seen_urls.has(pu):
			seen_urls[pu] = true
			primary_entry = {
				"id": "primary",
				"name": "Основной (Европа)",
				"name_en": "Primary (Europe)",
				"region": "eu",
				"url": pu,
			}

	var prefer_secondary := false
	if mirror_mode == "yandex_kz":
		prefer_secondary = true
	elif mirror_mode == "primary":
		prefer_secondary = false
	else:
		# Auto: RU/CIS locale prefers CIS/KZ mirror first, EU/Global prefers Primary first;
		# both always keep the other server as automatic failover!
		prefer_secondary = is_cis_region_preferred()

	var ordered: Array = []
	if prefer_secondary:
		for s in secondary_entries:
			ordered.append(s)
		if not primary_entry.is_empty():
			ordered.append(primary_entry)
	else:
		if not primary_entry.is_empty():
			ordered.append(primary_entry)
		for s in secondary_entries:
			ordered.append(s)
	return ordered

func pick_image_urls(primary_url: String, mirror_url: String = "") -> Array[String]:
	var p := resolve_url(primary_url)
	var m := resolve_url(mirror_url)
	var out: Array[String] = []
	var prefer_mirror := (mirror_mode == "yandex_kz") or (mirror_mode == "auto" and is_cis_region_preferred())
	if prefer_mirror:
		if not m.is_empty():
			out.append(m)
		if not p.is_empty() and not out.has(p):
			out.append(p)
	else:
		if not p.is_empty():
			out.append(p)
		if not m.is_empty() and not out.has(m):
			out.append(m)
	return out

func set_base_url(url: String) -> void:
	var u := url.strip_edges().trim_suffix("/")
	if u.is_empty():
		u = DEFAULT_API_BASE_URL
	api_base_url = u

func resolve_url(path_or_url: String) -> String:
	var s := path_or_url.strip_edges()
	if s.is_empty():
		return ""
	if s.begins_with("http://") or s.begins_with("https://"):
		return s
	if s.begins_with("/"):
		return api_base_url + s
	return api_base_url + "/" + s

func _friendly_http_error(result: int, code: int) -> String:
	if result == HTTPRequest.RESULT_CANT_RESOLVE or result == HTTPRequest.RESULT_CANT_CONNECT or result == HTTPRequest.RESULT_NO_RESPONSE:
		return Loc.rf("Нет подключения к серверу Mod Hub. Проверьте интернет или повторите позже.")
	if result == HTTPRequest.RESULT_TIMEOUT:
		return Loc.rf("Превышено время ожидания ответа сервера.")
	if result == HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR:
		return Loc.rf("Ошибка защищённого соединения (TLS) с сервером.")
	if result != HTTPRequest.RESULT_SUCCESS:
		return Loc.rf("Сетевая ошибка при обращении к Mod Hub.")
	if code == 404:
		return Loc.rf("Запрошенная модификация не найдена на сервере.")
	if code == 429:
		return Loc.rf("Слишком много запросов. Подождите немного.")
	if code >= 500:
		return Loc.rf("Сервер Mod Hub временно недоступен.")
	if code >= 400:
		return Loc.rf("Ошибка запроса к каталогу (%d).") % code
	return ""

func _json_request(method: int, endpoint: String, body_dict: Variant = null, callback: Callable = Callable()) -> void:
	var req := HTTPRequest.new()
	req.timeout = REQUEST_TIMEOUT_SEC
	req.use_threads = true
	add_child(req)

	var url := resolve_url(endpoint)
	var headers := PackedStringArray(["Accept: application/json", "User-Agent: Rixof-ModHub-Client/1.0"])
	var payload := ""
	if body_dict != null:
		headers.append("Content-Type: application/json")
		payload = JSON.stringify(body_dict)

	req.request_completed.connect(func(result: int, code: int, _hdrs: PackedStringArray, body: PackedByteArray):
		req.queue_free()
		var err_msg := _friendly_http_error(result, code)
		if not err_msg.is_empty():
			var was_online := is_online
			if result != HTTPRequest.RESULT_SUCCESS or code >= 500:
				is_online = false
				last_error = err_msg
				if was_online:
					connectivity_changed.emit(false, err_msg)
			var server_msg := ""
			if body.size() > 0:
				var body_str := body.get_string_from_utf8().strip_edges()
				if body_str.begins_with("{") or body_str.begins_with("["):
					var parsed_err: Variant = JSON.parse_string(body_str)
					if parsed_err is Dictionary and parsed_err.get("error") is Dictionary:
						server_msg = str((parsed_err["error"] as Dictionary).get("message", ""))
			if callback.is_valid():
				callback.call({"ok": false, "status": code, "offline": (result != HTTPRequest.RESULT_SUCCESS), "error": server_msg if not server_msg.is_empty() else err_msg})
			return

		var txt := body.get_string_from_utf8()
		var parsed: Variant = JSON.parse_string(txt)
		if parsed == null:
			if callback.is_valid():
				callback.call({"ok": false, "status": code, "offline": false, "error": Loc.rf("Некорректный ответ сервера каталога.")})
			return

		if not is_online:
			is_online = true
			last_error = ""
			connectivity_changed.emit(true, "")
		if callback.is_valid():
			callback.call({"ok": true, "status": code, "data": parsed})
	)

	var err := req.request(url, headers, method, payload)
	if err != OK:
		req.queue_free()
		is_online = false
		last_error = Loc.rf("Не удалось выполнить сетевой запрос.")
		connectivity_changed.emit(false, last_error)
		if callback.is_valid():
			callback.call({"ok": false, "status": 0, "offline": true, "error": last_error})

func check_health(callback: Callable) -> void:
	_json_request(HTTPClient.METHOD_GET, "/api/v1/health", null, func(res: Dictionary):
		if bool(res.get("ok", false)) and res.get("data") is Dictionary:
			var d := res["data"] as Dictionary
			if d.get("mirrors") is Array:
				available_mirrors = d["mirrors"]
				mirrors_updated.emit(available_mirrors)
		if callback.is_valid():
			callback.call(res)
	)

func fetch_mirrors(callback: Callable = Callable()) -> void:
	_json_request(HTTPClient.METHOD_GET, "/api/v1/mirrors", null, func(res: Dictionary):
		if bool(res.get("ok", false)) and res.get("data") is Dictionary:
			var d := res["data"] as Dictionary
			if d.get("mirrors") is Array:
				available_mirrors = d["mirrors"]
				mirrors_updated.emit(available_mirrors)
		if callback.is_valid():
			callback.call(res)
	)

func fetch_categories(callback: Callable) -> void:
	_json_request(HTTPClient.METHOD_GET, "/api/v1/categories", null, callback)

func build_mods_endpoint(query: Dictionary) -> String:
	var parts: Array[String] = []
	var q_txt := str(query.get("q", "")).strip_edges()
	if not q_txt.is_empty():
		parts.append("q=" + q_txt.uri_encode())
	var cat := str(query.get("category", "")).strip_edges()
	var official_only := bool(query.get("official", false))
	if cat == "official":
		official_only = true
		cat = ""
	if not cat.is_empty() and cat != "all":
		parts.append("category=" + cat.uri_encode())
	if official_only:
		parts.append("official=1")
	var sort_by := str(query.get("sort", "popular")).strip_edges()
	if not sort_by.is_empty():
		parts.append("sort=" + sort_by.uri_encode())
	var page := maxi(1, int(query.get("page", 1)))
	var per_page := clampi(int(query.get("per_page", 18)), 1, 60)
	parts.append("page=%d" % page)
	parts.append("per_page=%d" % per_page)
	return "/api/v1/mods?" + "&".join(parts)

func fetch_mods(query: Dictionary, callback: Callable) -> void:
	_json_request(HTTPClient.METHOD_GET, build_mods_endpoint(query), null, callback)

func fetch_mod_detail(mod_id: String, callback: Callable) -> void:
	_json_request(HTTPClient.METHOD_GET, "/api/v1/mods/" + mod_id.uri_encode(), null, callback)

func fetch_mod_configs(mod_id: String, callback: Callable) -> void:
	_json_request(HTTPClient.METHOD_GET, "/api/v1/mods/" + mod_id.uri_encode() + "/configurations", null, callback)

func check_updates(installed_items: Array, callback: Callable) -> void:
	_json_request(HTTPClient.METHOD_POST, "/api/v1/mods/check-updates", {"installed": installed_items}, callback)

# ----------------------------------------------------------------------------
# Stylized Fallback Placeholder + Async Disk/LRU Image Cache
# ----------------------------------------------------------------------------
func get_placeholder_texture() -> ImageTexture:
	if _placeholder_tex != null:
		return _placeholder_tex
	var w := 384
	var h := 216
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	for y in range(h):
		var ty := float(y) / float(h)
		var base_c := Color(0.09 + 0.04 * (1.0 - ty), 0.11 + 0.05 * (1.0 - ty), 0.16 + 0.06 * (1.0 - ty), 1.0)
		for x in range(w):
			var c := base_c
			# Subtle diagonal grid lines + bottom orange Rixof accent bar
			if y >= h - 5:
				c = Color(0.92, 0.40, 0.12, 1.0)
			elif ((x + y) % 36 == 0):
				c = base_c.lightened(0.06)
			img.set_pixel(x, y, c)
	# Minimal geometric vehicle silhouette in the center so missing images look intentional & clean
	var sil := Color(0.24, 0.30, 0.40, 1.0)
	var rim := Color(0.92, 0.40, 0.12, 0.9)
	for y in range(96, 136):
		for x in range(118, 266):
			img.set_pixel(x, y, sil)
	for y in range(74, 98):
		for x in range(148, 232):
			img.set_pixel(x, y, sil)
	for cx in [150, 234]:
		for dy in range(-18, 19):
			for dx in range(-18, 19):
				var d2 := dx * dx + dy * dy
				if d2 <= 324:
					img.set_pixel(cx + dx, 136 + dy, rim if d2 <= 81 else Color(0.07, 0.09, 0.12, 1.0))
	_placeholder_tex = ImageTexture.create_from_image(img)
	return _placeholder_tex

func load_local_texture(path: String) -> Texture2D:
	if path.is_empty() or not FileAccess.file_exists(path):
		return null
	if _tex_cache.has(path):
		_touch_lru(path)
		return _tex_cache[path]
	var bytes := FileAccess.get_file_as_bytes(path)
	var tex := _decode_bytes_to_texture(bytes)
	if tex != null:
		_put_lru(path, tex)
	return tex

func fetch_image_async(url_or_path: String, callback: Callable, fallback_url_or_path: String = "") -> void:
	var full_url := resolve_url(url_or_path)
	var fallback_url := resolve_url(fallback_url_or_path)
	if fallback_url == full_url:
		fallback_url = ""
	if full_url.is_empty():
		if not fallback_url.is_empty():
			fetch_image_async(fallback_url, callback, "")
			return
		if callback.is_valid():
			callback.call(get_placeholder_texture())
		return
	if _tex_cache.has(full_url):
		_touch_lru(full_url)
		if callback.is_valid():
			callback.call(_tex_cache[full_url])
		return
	if not fallback_url.is_empty() and _tex_cache.has(fallback_url):
		_touch_lru(fallback_url)
		if callback.is_valid():
			callback.call(_tex_cache[fallback_url])
		return

	# Disk cache hit
	var cache_file := _disk_cache_path(full_url)
	if FileAccess.file_exists(cache_file):
		var bytes := FileAccess.get_file_as_bytes(cache_file)
		var tex := _decode_bytes_to_texture(bytes)
		if tex != null:
			_put_lru(full_url, tex)
			if callback.is_valid():
				callback.call(tex)
			return

	# Coalesce duplicate concurrent fetches for the same URL
	if _inflight_imgs.has(full_url):
		(_inflight_imgs[full_url] as Array).append({"cb": callback, "fb": fallback_url})
		return
	_inflight_imgs[full_url] = [{"cb": callback, "fb": fallback_url}]

	var req := HTTPRequest.new()
	req.timeout = 10.0
	req.use_threads = true
	add_child(req)
	req.request_completed.connect(func(result: int, code: int, _hdrs: PackedStringArray, body: PackedByteArray):
		req.queue_free()
		var waiters: Array = _inflight_imgs.get(full_url, [])
		_inflight_imgs.erase(full_url)
		var dec: ImageTexture = null
		if result == HTTPRequest.RESULT_SUCCESS and code == 200 and body.size() > 32 and body.size() < 8 * 1024 * 1024:
			dec = _decode_bytes_to_texture(body)
			if dec != null:
				_put_lru(full_url, dec)
				var fa := FileAccess.open(cache_file, FileAccess.WRITE)
				if fa != null:
					fa.store_buffer(body)
					fa.close()
		for w in waiters:
			var cb: Callable = w.get("cb", Callable()) if w is Dictionary else Callable()
			var fb: String = str(w.get("fb", "")) if w is Dictionary else ""
			if dec != null:
				if cb.is_valid():
					cb.call(dec)
			elif not fb.is_empty():
				fetch_image_async(fb, cb, "")
			elif cb.is_valid():
				cb.call(get_placeholder_texture())
	)
	if req.request(full_url, PackedStringArray(["User-Agent: Rixof-ModHub-Client/1.0"])) != OK:
		req.queue_free()
		var waiters: Array = _inflight_imgs.get(full_url, [])
		_inflight_imgs.erase(full_url)
		for w in waiters:
			var cb: Callable = w.get("cb", Callable()) if w is Dictionary else Callable()
			var fb: String = str(w.get("fb", "")) if w is Dictionary else ""
			if not fb.is_empty():
				fetch_image_async(fb, cb, "")
			elif cb.is_valid():
				cb.call(get_placeholder_texture())

func get_cached_image_bytes(url_or_path: String) -> PackedByteArray:
	var full_url := resolve_url(url_or_path)
	if full_url.is_empty():
		return PackedByteArray()
	var cache_file := _disk_cache_path(full_url)
	if FileAccess.file_exists(cache_file):
		return FileAccess.get_file_as_bytes(cache_file)
	return PackedByteArray()

func _disk_cache_path(url: String) -> String:
	return CACHE_IMAGES_DIR.path_join(url.sha256_text().substr(0, 24) + ".img")

func _decode_bytes_to_texture(bytes: PackedByteArray) -> ImageTexture:
	if bytes.size() < 16:
		return null
	var img := Image.new()
	var err := ERR_FILE_UNRECOGNIZED
	if bytes[0] == 0x89 and bytes[1] == 0x50: # PNG
		err = img.load_png_from_buffer(bytes)
	elif bytes[0] == 0xFF and bytes[1] == 0xD8: # JPEG
		err = img.load_jpg_from_buffer(bytes)
	elif bytes[0] == 0x52 and bytes[1] == 0x49: # RIFF/WebP
		err = img.load_webp_from_buffer(bytes)
	else:
		err = img.load_png_from_buffer(bytes)
		if err != OK:
			err = img.load_jpg_from_buffer(bytes)
		if err != OK:
			err = img.load_webp_from_buffer(bytes)
	if err != OK or img.is_empty():
		return null
	if img.get_width() > 960 or img.get_height() > 960:
		var s := 960.0 / float(maxi(img.get_width(), img.get_height()))
		img.resize(maxi(1, int(round(img.get_width() * s))), maxi(1, int(round(img.get_height() * s))), Image.INTERPOLATE_BILINEAR)
	return ImageTexture.create_from_image(img)

func _touch_lru(key: String) -> void:
	_tex_lru.erase(key)
	_tex_lru.append(key)

func _put_lru(key: String, tex: ImageTexture) -> void:
	_tex_cache[key] = tex
	_touch_lru(key)
	while _tex_lru.size() > MAX_MEM_TEXTURES:
		var evict: String = _tex_lru.pop_front()
		_tex_cache.erase(evict)

func clear_memory_cache() -> void:
	_tex_cache.clear()
	_tex_lru.clear()
