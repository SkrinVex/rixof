extends Node
## Car radio: plays the player's own music (mp3 / m4a / aac / flac / ogg / opus / wav) from a folder they pick.
##
## - PC: native folder dialog, files listed with DirAccess (sub-folders too).
## - Android: the system folder picker (Storage Access Framework). No storage permission is
##   needed (Google Play friendly): the picked tree is listed through DocumentsContract with
##   JavaClassWrapper, its read grant is made persistent, and tracks are read as content:// URIs.
##   "Add files" (multi-select picker) is the fallback when a folder cannot be listed.
## - Sound: a 3D source in the active vehicle's cabin on its own "Radio" bus. Outside the car
##   it is muffled while the doors are closed and clearer with a door open; inside it is full.
##   Distance roll-off comes from the 3D player itself.

signal library_changed()
signal track_changed()
signal state_changed()

const EXTS := ["mp3", "m4a", "aac", "flac", "ogg", "opus", "wav"]
const BUS := "Radio"
const MAX_TRACKS := 2000
const MAX_DEPTH := 4

enum Repeat { OFF, ALL, ONE }

var main: Node
var source := ""                 # folder path / tree URI, or "" (single files)
var source_name := ""
var tracks: Array = []           # [{name, path}]
var index := -1
var repeat := Repeat.ALL
var shuffle := false
var volume := 0.8                # 0..1.5, heard in the cabin
var volume_out := 0.8            # 0..1.5, heard from outside the car
var listening_inside := true     # last feed: camera in the cabin
var _resume_pos := 0.0           # where the saved song stopped (applied on the first play)
var _save_timer := 0.0
var _resume_track := ""          # path of the saved song (the folder may have changed)
var enabled := true              # radio switched on in the current vehicle

var _player: AudioStreamPlayer3D
var _lpf: AudioEffectLowPassFilter
var _bus_idx := -1
var _loading_path := ""
## Song loads in flight: [{task, path, out}]; each worker writes only its own `out`
## array, and every task is awaited (also on exit), even if the song was skipped meanwhile.
var _loads: Array = []
var _paused_at := 0.0
var _paused := true
var _order: Array = []           # shuffle order of track indices
var _muffle_cut := 20000.0
var _muffle_db := 0.0
var last_error := ""
var _since_feed := 1.0
var _powered := true
var _submerged := 0.0


func setup(m: Node) -> void:
	main = m
	name = "Radio"
	_setup_bus()
	_player = AudioStreamPlayer3D.new()
	_player.name = "CarRadio"
	_player.bus = BUS
	_player.unit_size = 6.0
	_player.max_distance = 90.0
	_player.attenuation_model = AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE
	_player.panning_strength = 0.6
	_player.finished.connect(_on_finished)
	add_child(_player)


func _setup_bus() -> void:
	_bus_idx = AudioServer.get_bus_index(BUS)
	if _bus_idx < 0:
		_bus_idx = AudioServer.bus_count
		AudioServer.add_bus(_bus_idx)
		AudioServer.set_bus_name(_bus_idx, BUS)
		AudioServer.set_bus_send(_bus_idx, "Master")
	_lpf = null
	for i in AudioServer.get_bus_effect_count(_bus_idx):
		if AudioServer.get_bus_effect(_bus_idx, i) is AudioEffectLowPassFilter:
			_lpf = AudioServer.get_bus_effect(_bus_idx, i)
	if _lpf == null:
		_lpf = AudioEffectLowPassFilter.new()
		_lpf.cutoff_hz = 20000.0
		AudioServer.add_bus_effect(_bus_idx, _lpf, 0)


# ----------------------------------------------------------------------------------- settings

func load_cfg(cfg: ConfigFile) -> void:
	source = str(cfg.get_value("radio", "source", ""))
	source_name = str(cfg.get_value("radio", "source_name", ""))
	repeat = clampi(int(cfg.get_value("radio", "repeat", Repeat.ALL)), 0, 2)
	shuffle = bool(cfg.get_value("radio", "shuffle", false))
	volume = clampf(float(cfg.get_value("radio", "volume", 0.8)), 0.0, 1.5)
	volume_out = clampf(float(cfg.get_value("radio", "volume_out", volume)), 0.0, 1.5)
	_resume_pos = maxf(float(cfg.get_value("radio", "pos", 0.0)), 0.0)
	_resume_track = str(cfg.get_value("radio", "track", ""))
	var files: Array = cfg.get_value("radio", "files", [])
	tracks.clear()
	if source.is_empty():
		for f in files:
			tracks.append({"name": _title_of(str(f)), "path": str(f)})
	index = clampi(int(cfg.get_value("radio", "index", 0)), -1, tracks.size() - 1)
	_find_resume_track()
	_rebuild_order()


func save_cfg(cfg: ConfigFile) -> void:
	cfg.set_value("radio", "source", source)
	cfg.set_value("radio", "source_name", source_name)
	cfg.set_value("radio", "repeat", repeat)
	cfg.set_value("radio", "shuffle", shuffle)
	cfg.set_value("radio", "volume", volume)
	cfg.set_value("radio", "volume_out", volume_out)
	cfg.set_value("radio", "pos", saved_pos())
	cfg.set_value("radio", "track", str(tracks[index]["path"]) if index >= 0 and index < tracks.size() else "")
	cfg.set_value("radio", "index", index)
	var files: Array = []
	if source.is_empty():
		for t in tracks:
			files.append(t["path"])
	cfg.set_value("radio", "files", files)


func _save() -> void:
	if main != null and main.has_method("_save_persistent_settings"):
		main._save_persistent_settings()


## After start-up / settings load: list the saved folder again (new songs show up).
func restore_library() -> void:
	if not source.is_empty():
		_scan(source)


# ------------------------------------------------------------------------------------ picking

func pick_folder() -> void:
	var title := Loc.t("Choose a music folder", "Выберите папку с музыкой")
	DisplayServer.file_dialog_show(title, "", "", false, DisplayServer.FILE_DIALOG_MODE_OPEN_DIR, PackedStringArray(),
		func(ok: bool, paths: PackedStringArray, _f: int):
			if ok and not paths.is_empty():
				_on_folder_picked.call_deferred(paths[0]))


func pick_files() -> void:
	var title := Loc.t("Choose music files", "Выберите музыкальные файлы")
	DisplayServer.file_dialog_show(title, "", "", false, DisplayServer.FILE_DIALOG_MODE_OPEN_FILES,
		PackedStringArray(["*.mp3, *.m4a, *.aac, *.flac, *.ogg, *.opus, *.wav ; " + Loc.t("Music", "Музыка")]),
		func(ok: bool, paths: PackedStringArray, _f: int):
			if ok and not paths.is_empty():
				_on_files_picked.call_deferred(paths))


func _on_folder_picked(path: String) -> void:
	if _scan(path):
		source = path
		source_name = _folder_title(path)
		index = 0 if not tracks.is_empty() else -1
		_resume_pos = 0.0
		_rebuild_order()
		_save()
		if enabled and not tracks.is_empty():
			play_index(_order[0] if shuffle else 0)


func _on_files_picked(paths: PackedStringArray) -> void:
	if not source.is_empty():
		source = ""
		source_name = ""
		tracks.clear()
	for p in paths:
		if EXTS.has(_ext_of(p)) or p.begins_with("content://"):
			if OS.get_name() == "Android":
				_android_persist(p)
			tracks.append({"name": _title_of(p), "path": p})
	tracks = tracks.slice(0, MAX_TRACKS)
	_rebuild_order()
	library_changed.emit()
	_save()
	if enabled and index < 0 and not tracks.is_empty():
		play_index(0)


## Songs added to the folder shift the list: find the saved song by its path again.
func _find_resume_track() -> void:
	if _resume_track.is_empty() or tracks.is_empty():
		return   # a folder is listed later (restore_library), match it then
	var at := -1
	for i in tracks.size():
		if str(tracks[i]["path"]) == _resume_track:
			at = i
			break
	if at >= 0:
		index = at
	else:
		_resume_pos = 0.0
	_resume_track = ""


func clear_library() -> void:
	stop()
	source = ""
	source_name = ""
	tracks.clear()
	index = -1
	_rebuild_order()
	library_changed.emit()
	_save()


func _scan(path: String) -> bool:
	var found: Array = []
	last_error = ""
	if path.begins_with("content://"):
		found = _android_list_tree(path)
	else:
		_list_dir(path, "", 0, found)
	if found.is_empty():
		if last_error.is_empty():
			last_error = Loc.t("No audio files (mp3 / m4a / aac / flac / ogg / opus / wav) in this folder", "В этой папке нет аудиофайлов (mp3 / m4a / aac / flac / ogg / opus / wav)")
		library_changed.emit()
		return false
	found.sort_custom(func(a, b): return str(a["name"]).naturalnocasecmp_to(str(b["name"])) < 0)
	tracks = found.slice(0, MAX_TRACKS)
	if index >= tracks.size():
		index = 0
	_find_resume_track()
	_rebuild_order()
	library_changed.emit()
	return true


func _list_dir(dir: String, rel: String, depth: int, out: Array) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		last_error = Loc.t("Cannot open the folder", "Не удалось открыть папку")
		return
	for f in d.get_files():
		if out.size() >= MAX_TRACKS:
			return
		if EXTS.has(f.get_extension().to_lower()):
			out.append({"name": _title_of(f), "path": dir.path_join(f)})
	if depth < MAX_DEPTH:
		for sub in d.get_directories():
			if not sub.begins_with("."):
				_list_dir(dir.path_join(sub), rel.path_join(sub), depth + 1, out)


# ------------------------------------------------------------------- Android (Storage Access)

static func _java_ok(stage: String) -> bool:
	var ex: Variant = JavaClassWrapper.get_exception()
	if ex != null:
		push_warning("[Radio] Java exception in %s: %s" % [stage, str(ex)])
		return false
	return true


func _android_ctx() -> Variant:
	if not Engine.has_singleton("AndroidRuntime"):
		return null
	var rt: Variant = Engine.get_singleton("AndroidRuntime")
	var ctx: Variant = rt.getActivity()
	if ctx == null:
		ctx = rt.getApplicationContext()
	return ctx


## Keep read access to a picked tree / file after the app restarts.
func _android_persist(uri_str: String) -> void:
	var ctx: Variant = _android_ctx()
	if ctx == null:
		return
	var Uri: Variant = JavaClassWrapper.wrap("android.net.Uri")
	var resolver: Variant = ctx.getContentResolver()
	if Uri == null or resolver == null:
		return
	var u: Variant = Uri.parse(uri_str)
	resolver.takePersistableUriPermission(u, 1)   # Intent.FLAG_GRANT_READ_URI_PERMISSION
	_java_ok("takePersistableUriPermission")


## Audio files of a SAF tree (recursively): [{name, path}] with content:// document URIs.
func _android_list_tree(tree_uri: String) -> Array:
	var out: Array = []
	var ctx: Variant = _android_ctx()
	if ctx == null:
		last_error = "AndroidRuntime unavailable"
		return out
	var Uri: Variant = JavaClassWrapper.wrap("android.net.Uri")
	var DC: Variant = JavaClassWrapper.wrap("android.provider.DocumentsContract")
	var resolver: Variant = ctx.getContentResolver()
	if Uri == null or DC == null or resolver == null:
		last_error = "DocumentsContract unavailable"
		return out
	_android_persist(tree_uri)
	var tree: Variant = Uri.parse(tree_uri)
	var root_id: Variant = DC.getTreeDocumentId(tree)
	if not _java_ok("getTreeDocumentId") or root_id == null:
		last_error = Loc.t("Cannot read the folder", "Не удалось прочитать папку")
		return out
	var stack: Array = [[str(root_id), 0]]
	var proj := PackedStringArray(["document_id", "_display_name", "mime_type"])
	while not stack.is_empty() and out.size() < MAX_TRACKS:
		var item: Array = stack.pop_back()
		var kids: Variant = DC.buildChildDocumentsUriUsingTree(tree, str(item[0]))
		if not _java_ok("buildChildDocumentsUriUsingTree"):
			continue
		var cur: Variant = resolver.query(kids, proj, "", PackedStringArray(), "")
		if not _java_ok("query") or cur == null:
			last_error = Loc.t("Cannot read the folder", "Не удалось прочитать папку")
			continue
		while cur.moveToNext():
			var doc_id := str(cur.getString(0))
			var nm := str(cur.getString(1))
			var mime := str(cur.getString(2))
			if mime == "vnd.android.document/directory":
				if int(item[1]) < MAX_DEPTH:
					stack.append([doc_id, int(item[1]) + 1])
			elif EXTS.has(nm.get_extension().to_lower()) or mime.begins_with("audio/"):
				var doc: Variant = DC.buildDocumentUriUsingTree(tree, doc_id)
				if _java_ok("buildDocumentUriUsingTree") and doc != null:
					out.append({"name": _title_of(nm), "path": str(doc.toString()), "ext": nm.get_extension().to_lower()})
		cur.close()
		_java_ok("cursor")
	return out


# ----------------------------------------------------------------------------------- playback

func has_tracks() -> bool:
	return not tracks.is_empty()


func has_power() -> bool:
	return _powered


func set_vehicle_power(powered: bool) -> void:
	if _powered != powered:
		_powered = powered
		state_changed.emit()


func is_playing() -> bool:
	return _powered and not _paused and (_player.playing or _player.stream_paused or not _loading_path.is_empty())      # a paused stream or dead battery does not count as playing


func is_actively_drawing_power() -> bool:
	return _powered and not _paused and _since_feed <= 0.4 and ((_player != null and _player.playing and not _player.stream_paused) or not _loading_path.is_empty())


func current_title() -> String:
	if index < 0 or index >= tracks.size():
		return ""
	return str(tracks[index]["name"])


var _seek_to := 0.0
var _seek_ms := -100000


func play_pos() -> float:
	if _player.stream == null:
		return 0.0
	if _paused:
		return _paused_at
	# The mixer reports the old position for a moment after a seek.
	if Time.get_ticks_msec() - _seek_ms < 250:
		return _seek_to
	return _player.get_playback_position()


func length() -> float:
	return _player.stream.get_length() if _player.stream != null else 0.0


func toggle() -> void:
	if not _powered:
		state_changed.emit()
		return
	if is_playing():
		pause()
	else:
		play()


## Position to remember for the next start: the song continues from here.
func saved_pos() -> float:
	if index < 0:
		return 0.0
	if _player.stream == null:
		return _resume_pos if _loading_path.is_empty() else _paused_at
	return play_pos()


func play() -> void:
	if tracks.is_empty():
		return
	enabled = true
	if _player.stream != null and index >= 0 and _loading_path.is_empty():
		_paused = false
		_player.play(_paused_at)
		state_changed.emit()
	else:
		var at := _resume_pos
		_resume_pos = 0.0
		play_index(maxi(index, 0), at)


func pause() -> void:
	if _player.playing or _player.stream_paused and not _paused:
		_paused_at = _player.get_playback_position()
	_player.stop()
	_paused = true
	_save()
	state_changed.emit()


func stop() -> void:
	_player.stop()
	_player.stream = null
	_paused = true
	_paused_at = 0.0
	_resume_pos = 0.0
	_loading_path = ""
	state_changed.emit()


func next(manual := true) -> void:
	if tracks.is_empty():
		return
	if not manual and repeat == Repeat.ONE:
		play_index(index)
		return
	var pos := _order.find(index)
	pos += 1
	if pos >= _order.size():
		if not manual and repeat == Repeat.OFF:
			stop()
			return
		pos = 0
	play_index(_order[pos])


func prev() -> void:
	if tracks.is_empty():
		return
	# Like every player: past the first few seconds "previous" restarts the song.
	if play_pos() > 4.0:
		seek(0.0)
		return
	var pos := _order.find(index) - 1
	if pos < 0:
		pos = _order.size() - 1
	play_index(_order[pos])


func seek(sec: float) -> void:
	if _player.stream == null:
		return
	sec = clampf(sec, 0.0, maxf(length() - 0.2, 0.0))
	if _paused:
		_paused_at = sec
	else:
		_player.seek(sec)
		_seek_to = sec
		_seek_ms = Time.get_ticks_msec()
	state_changed.emit()


func cycle_repeat() -> void:
	repeat = (repeat + 1) % 3
	_save()
	state_changed.emit()


func toggle_shuffle() -> void:
	shuffle = not shuffle
	_rebuild_order()
	_save()
	state_changed.emit()


func set_volume(v: float, persist := false) -> void:
	volume = clampf(v, 0.0, 1.5)
	if persist:
		_save()


## Volume for where the camera is now: in the cabin or outside the car.
func current_volume() -> float:
	return volume if listening_inside else volume_out


func set_volume_out(v: float, persist := false) -> void:
	volume_out = clampf(v, 0.0, 1.5)
	if persist:
		_save()


func play_index(i: int, start := 0.0) -> void:
	if i < 0 or i >= tracks.size():
		return
	index = i
	enabled = true
	_paused = false
	_paused_at = maxf(start, 0.0)
	_resume_pos = 0.0
	_player.stop()
	_loading_path = str(tracks[i]["path"])
	var ext := str(tracks[i].get("ext", _ext_of(_loading_path)))
	var path := _loading_path
	var sim_ref: Variant = main.sim_node if (main != null and main.get("sim_node") != null) else null
	var cache_dir := OS.get_cache_dir()
	var out: Array = [null]
	# Reading & decoding a song (a few MB, maybe from a content provider) off the main thread.
	var task := WorkerThreadPool.add_task(func(): out[0] = _load_stream(path, ext, sim_ref, cache_dir))
	_loads.append({"task": task, "path": path, "out": out})
	track_changed.emit()
	state_changed.emit()


static func _load_stream(path: String, ext: String, sim_ref: Variant = null, cache_dir: String = "") -> AudioStream:
	var bytes := FileAccess.get_file_as_bytes(path)
	if bytes.is_empty():
		return null
	var sniffed := _sniff_ext(bytes)
	if ext.is_empty():
		ext = sniffed
	elif ext == "ogg" and (sniffed == "opus" or sniffed == "flac"):
		ext = sniffed
	match ext:
		"mp3":
			var mp3 := AudioStreamMP3.load_from_buffer(bytes)
			if mp3 != null:
				return mp3
		"ogg":
			var ogg := AudioStreamOggVorbis.load_from_buffer(bytes)
			if ogg != null:
				return ogg
		"wav":
			var wav := AudioStreamWAV.load_from_buffer(bytes)
			if wav != null:
				return wav
	# Native platform codec fallback for m4a (AAC/ALAC), aac, flac, opus, and non-Vorbis ogg containers
	if sim_ref != null and sim_ref.has_method("decode_audio_to_wav"):
		var wav_bytes: PackedByteArray = sim_ref.decode_audio_to_wav(bytes, ext, cache_dir)
		if not wav_bytes.is_empty():
			return AudioStreamWAV.load_from_buffer(wav_bytes)
	return null


static func _bytes_has_ascii(b: PackedByteArray, needle: String, limit: int = 96) -> bool:
	var n := needle.to_ascii_buffer()
	var end := mini(b.size(), limit) - n.size()
	if end < 0:
		return false
	for i in range(end + 1):
		var match_ok := true
		for j in range(n.size()):
			if b[i + j] != n[j]:
				match_ok = false
				break
		if match_ok:
			return true
	return false


static func _sniff_ext(b: PackedByteArray) -> String:
	if b.size() < 4:
		return ""
	# FLAC: "fLaC"
	if b[0] == 0x66 and b[1] == 0x4C and b[2] == 0x61 and b[3] == 0x43:
		return "flac"
	# WAV: "RIFF"
	if b[0] == 0x52 and b[1] == 0x49 and b[2] == 0x46 and b[3] == 0x46:
		return "wav"
	# Ogg container: distinguish Opus ("OpusHead"), FLAC, or Vorbis
	if b[0] == 0x4F and b[1] == 0x67 and b[2] == 0x67 and b[3] == 0x53:
		if _bytes_has_ascii(b, "OpusHead", 96):
			return "opus"
		if _bytes_has_ascii(b, "FLAC", 96):
			return "flac"
		return "ogg"
	# ISO BMFF / M4A / MP4: "ftyp" at offset 4
	if b.size() >= 8 and b[4] == 0x66 and b[5] == 0x74 and b[6] == 0x79 and b[7] == 0x70:
		return "m4a"
	# Raw ADTS AAC frame sync: 12-bit 0xFFF syncword + layer == 00
	if b[0] == 0xFF and (b[1] & 0xF6) == 0xF0:
		return "aac"
	return "mp3"


func _poll_loading() -> void:
	var i := 0
	while i < _loads.size():
		var ld: Dictionary = _loads[i]
		if not WorkerThreadPool.is_task_completed(int(ld["task"])):
			i += 1
			continue
		WorkerThreadPool.wait_for_task_completion(int(ld["task"]))
		_loads.remove_at(i)
		if _loading_path.is_empty() or str(ld["path"]) != _loading_path:
			continue   # skipped meanwhile
		_loading_path = ""
		var stream: AudioStream = (ld["out"] as Array)[0]
		if stream == null:
			last_error = Loc.t("Cannot play: ", "Не удалось воспроизвести: ") + current_title()
			if main != null and main.has_method("_show_hud_toast"):
				main._show_hud_toast(last_error, 2.0)
			state_changed.emit()
			continue
		_player.stream = stream
		if _paused_at >= stream.get_length() - 0.5:
			_paused_at = 0.0
		if not _paused:
			_player.play(_paused_at)
		_save()
		state_changed.emit()


func _exit_tree() -> void:
	for ld in _loads:
		WorkerThreadPool.wait_for_task_completion(int(ld["task"]))
	_loads.clear()


func _on_finished() -> void:
	if not _paused:
		next(false)


func _rebuild_order() -> void:
	_order = range(tracks.size())
	if shuffle:
		_order.shuffle()
		var at := _order.find(index)
		if at > 0:   # keep the current song first so the next one is a new pick
			_order.remove_at(at)
			_order.insert(0, index)


# ------------------------------------------------------------------------------- per frame

func _process(delta: float) -> void:
	_poll_loading()
	# Main feeds the vehicle every frame while one is driven; no feed (menu, map loading)
	# means there is no car to play in, so the radio goes quiet.
	_since_feed += delta
	# The music belongs to the world: it stops with it (and when the car loses power) and drags in slow motion like a tired tape.
	var rate: float = main.world_rate()
	_player.stream_paused = _since_feed > 0.4 or rate <= 0.0 or not _powered
	if rate > 0.0:
		_player.pitch_scale = move_toward(_player.pitch_scale, rate, delta * 4.0)
	# Remember the spot now and then, so a crash or a killed app still resumes close by.
	if _player.playing and not _player.stream_paused:
		_save_timer += delta
		if _save_timer > 20.0:
			_save_timer = 0.0
			_save()


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_PAUSED or what == NOTIFICATION_WM_CLOSE_REQUEST:
		if index >= 0 and _player != null:
			_save()


## Keeps the radio in the active vehicle and shapes how it sounds from where the camera is:
## closed cars = surround inside, muffled behind closed doors outside (clearer with a door open);
## open vehicles (bikes, e-scooters, open-cockpit mods, carts) = crisp open-air 3D source with no cabin muffling.
func feed(delta: float, vehicle_pos: Vector3, inside: bool, door_open: float, open_air: bool = false, powered: bool = true, submerged: float = 0.0) -> void:
	_since_feed = 0.0
	var pwr_changed := (_powered != powered)
	_powered = powered
	if pwr_changed:
		state_changed.emit()
	_submerged = clampf(submerged, 0.0, 1.0)
	_player.global_position = vehicle_pos + Vector3(0.0, 0.9, 0.0)
	var cut := 20000.0
	var db := 0.0
	if open_air:
		cut = 20000.0
		db = 0.0
	elif not inside:
		var open := clampf(door_open, 0.0, 1.0)
		cut = lerpf(1100.0, 9000.0, open)
		db = lerpf(-7.0, -1.5, open)
	if _submerged > 0.35:
		var uw := clampf((_submerged - 0.35) / 0.45, 0.0, 1.0)
		cut = minf(cut, lerpf(2400.0, 420.0, uw))
		db -= 10.0 * uw
	var a := clampf(delta * 8.0, 0.05, 1.0)
	_muffle_cut = lerpf(_muffle_cut, cut, a)
	_muffle_db = lerpf(_muffle_db, db, a)
	_lpf.cutoff_hz = _muffle_cut
	var surround := inside and not open_air
	listening_inside = surround
	_player.volume_db = linear_to_db(maxf(current_volume(), 0.0001)) + _muffle_db
	# Closed cabin surrounds you; open vehicles & outside views use real 3D open-air distance & panning.
	_player.attenuation_model = AudioStreamPlayer3D.ATTENUATION_DISABLED if surround else AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE
	_player.panning_strength = 0.15 if surround else 0.6


# ------------------------------------------------------------------------------------ helpers

static func _ext_of(p: String) -> String:
	if p.begins_with("content://"):
		return ""
	return p.get_extension().to_lower()


static func _title_of(p: String) -> String:
	var n := p
	if n.begins_with("content://"):
		n = n.uri_decode().get_file()
		if n.contains(":"):
			n = n.get_slice(":", n.get_slice_count(":") - 1).get_file()
	else:
		n = n.get_file()
	return n.get_basename() if EXTS.has(n.get_extension().to_lower()) else n


static func _folder_title(p: String) -> String:
	if p.begins_with("content://"):
		var d := p.uri_decode()
		return d.get_slice(":", d.get_slice_count(":") - 1).get_file() if d.contains(":") else d.get_file()
	return p.trim_suffix("/").get_file()
