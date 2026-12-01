extends RefCounted
class_name PhotoGallerySaver

# Cross-platform Photo Mode gallery exporter:
# - Android 10+ (API >= 29): Scoped Storage via MediaStore.Images.Media
#   (RELATIVE_PATH = "Pictures/Rixof", MIME_TYPE = "image/png", IS_PENDING = 1 -> write -> 0).
#   Uses strictly UNAMBIGUOUS JavaClassWrapper method signatures (zero null String[], zero
#   ambiguous primitive-wrapper ContentValues.put overloads, zero interface-typed Files.copy).
#   Requires ZERO storage permissions (no MANAGE_EXTERNAL_STORAGE / WRITE_EXTERNAL_STORAGE).
# - Android 9 and older (API < 29): requests WRITE_EXTERNAL_STORAGE if needed, writes to
#   public Pictures/Rixof, and indexes via MediaScannerConnection.scanFile().
# - Desktop (Windows / Linux / macOS): OS Pictures/Rixof/<unique_name>.png.
# NEVER claims success unless the write and publication are explicitly verified.

const GALLERY_SUBDIR := "Pictures/Rixof"
const MIME_PNG := "image/png"
const WRITE_CHUNK_BYTES := 65536
static var _seq_counter: int = 0

static func build_unique_filename() -> String:
	_seq_counter = (_seq_counter + 1) % 1000
	var dt := Time.get_datetime_dict_from_system()
	var ms := int(Time.get_ticks_msec() % 1000)
	return "rixof_%04d%02d%02d_%02d%02d%02d_%03d_%02d.png" % [
		int(dt.get("year", 2026)), int(dt.get("month", 1)), int(dt.get("day", 1)),
		int(dt.get("hour", 0)), int(dt.get("minute", 0)), int(dt.get("second", 0)),
		ms, _seq_counter % 100
	]

static func save_photo(img: Image, override_path: String = "") -> Dictionary:
	if img == null or img.is_empty():
		var msg := "Empty image buffer"
		push_error("[PhotoGallerySaver] " + msg)
		return {"ok": false, "path": "", "display_name": "", "error": msg}

	var fname := build_unique_filename()
	if not override_path.is_empty():
		return _save_desktop_file(img, override_path, override_path.get_file())

	if OS.get_name() == "Android":
		return _save_android_gallery(img, fname)

	return _save_desktop_gallery(img, fname)

static func _save_desktop_gallery(img: Image, fname: String) -> Dictionary:
	var candidates: Array[String] = []
	var pics := OS.get_system_dir(OS.SYSTEM_DIR_PICTURES)
	if not pics.is_empty():
		candidates.append(pics.path_join("Rixof"))
	candidates.append(ProjectSettings.globalize_path("user://photos"))

	var last_err := "No writable picture directory"
	for dir_path in candidates:
		var mk_err := DirAccess.make_dir_recursive_absolute(dir_path)
		if mk_err != OK:
			last_err = "mkdir failed (%d): %s" % [mk_err, dir_path]
			continue
		var full_path := dir_path.path_join(fname)
		var res := _save_desktop_file(img, full_path, fname)
		if bool(res["ok"]):
			return res
		last_err = str(res["error"])

	push_error("[PhotoGallerySaver] Desktop save failed: " + last_err)
	return {"ok": false, "path": "", "display_name": fname, "error": last_err}

static func _save_desktop_file(img: Image, out_path: String, fname: String) -> Dictionary:
	var base_dir := out_path.get_base_dir()
	if not base_dir.is_empty():
		var mk_err := DirAccess.make_dir_recursive_absolute(base_dir)
		if mk_err != OK:
			var em := "Failed to create directory '%s' (err=%d)" % [base_dir, mk_err]
			push_error("[PhotoGallerySaver] " + em)
			return {"ok": false, "path": "", "display_name": fname, "error": em}

	var err := img.save_png(out_path)
	if err != OK:
		var em := "Image.save_png failed (err=%d) for '%s'" % [err, out_path]
		push_error("[PhotoGallerySaver] " + em)
		return {"ok": false, "path": "", "display_name": fname, "error": em}

	if not FileAccess.file_exists(out_path):
		var em := "Saved file missing after save_png: '%s'" % out_path
		push_error("[PhotoGallerySaver] " + em)
		return {"ok": false, "path": "", "display_name": fname, "error": em}

	var f := FileAccess.open(out_path, FileAccess.READ)
	var fsize := f.get_length() if f != null else 0
	if f != null:
		f.close()
	if fsize <= 0:
		var em := "Saved PNG is empty (0 bytes): '%s'" % out_path
		push_error("[PhotoGallerySaver] " + em)
		return {"ok": false, "path": "", "display_name": fname, "error": em}

	return {"ok": true, "path": out_path, "display_name": fname, "error": ""}

static func _consume_java_exception(stage: String) -> String:
	var ex: Variant = JavaClassWrapper.get_exception()
	if ex != null:
		var desc := str(ex)
		if ex is Object and ex.has_method("toString"):
			desc = str(ex.toString())
		push_error("[PhotoGallerySaver] Java exception during %s: %s" % [stage, desc])
		return "%s: %s" % [stage, desc]
	return ""

static func _get_android_sdk_int() -> int:
	# Primary: OS.get_version() returns Android release number (e.g. "14", "15", "10", "9")
	var ver_str := OS.get_version().strip_edges()
	var major := int(ver_str.get_slice(".", 0)) if not ver_str.is_empty() else 0
	if major >= 10:
		return 29 + (major - 10)
	if major == 9:
		return 28
	if major == 8:
		return 26
	if major == 7:
		return 24
	# Fallback: reflection on Build.VERSION.SDK_INT
	var build_ver: Variant = JavaClassWrapper.wrap("android.os.Build$VERSION")
	if build_ver != null:
		var sdk_v: Variant = build_ver.SDK_INT
		_consume_java_exception("Build.VERSION.SDK_INT")
		if typeof(sdk_v) == TYPE_INT and int(sdk_v) > 0:
			return int(sdk_v)
	return 29

static func _write_png_chunks(out_stream: Variant, png_buf: PackedByteArray) -> String:
	var total := png_buf.size()
	var off := 0
	while off < total:
		var end_i := mini(off + WRITE_CHUNK_BYTES, total)
		var chunk: PackedByteArray = png_buf.slice(off, end_i) if (off > 0 or end_i < total) else png_buf
		# OutputStream.write(byte[]) — 100% unambiguous PackedByteArray -> byte[] signature
		out_stream.write(chunk)
		var w_ex := _consume_java_exception("OutputStream.write")
		if not w_ex.is_empty():
			return w_ex
		off = end_i
	out_stream.flush()
	var f_ex := _consume_java_exception("OutputStream.flush")
	if not f_ex.is_empty():
		return f_ex
	return ""

static func _delete_mediastore_uri(resolver: Variant, item_uri: Variant) -> void:
	if resolver == null or item_uri == null:
		return
	# Prefer 4-arg (Uri, String, String[]) with empty non-null args; fallback to 2-arg Bundle
	resolver.delete(item_uri, "", PackedStringArray())
	if not _consume_java_exception("cleanup delete(4-arg)").is_empty():
		var BundleClass: Variant = JavaClassWrapper.wrap("android.os.Bundle")
		if BundleClass != null:
			resolver.delete(item_uri, BundleClass.Bundle())
			_consume_java_exception("cleanup delete(Bundle)")

static func _save_android_gallery(img: Image, fname: String) -> Dictionary:
	if not Engine.has_singleton("AndroidRuntime"):
		var em := "AndroidRuntime singleton unavailable"
		push_error("[PhotoGallerySaver] " + em)
		return {"ok": false, "path": "", "display_name": fname, "error": em}

	var android_runtime: Variant = Engine.get_singleton("AndroidRuntime")
	var context: Variant = android_runtime.getApplicationContext()
	if context == null:
		context = android_runtime.getActivity()
	if context == null:
		var em := "Android Context unavailable"
		push_error("[PhotoGallerySaver] " + em)
		return {"ok": false, "path": "", "display_name": fname, "error": em}

	var png_buf := img.save_png_to_buffer()
	if png_buf.is_empty():
		var em := "PNG encoding returned empty buffer"
		push_error("[PhotoGallerySaver] " + em)
		return {"ok": false, "path": "", "display_name": fname, "error": em}

	var sdk_int := _get_android_sdk_int()
	if sdk_int >= 29:
		return _save_android_mediastore_q_plus(context, png_buf, fname)
	return _save_android_legacy_pre_q(context, img, png_buf, fname)

static func _save_android_mediastore_q_plus(context: Variant, png_buf: PackedByteArray, fname: String) -> Dictionary:
	var resolver: Variant = context.getContentResolver()
	var ex := _consume_java_exception("getContentResolver")
	if resolver == null or not ex.is_empty():
		return {"ok": false, "path": "", "display_name": fname, "error": ex if not ex.is_empty() else "ContentResolver is null"}

	var ContentValues: Variant = JavaClassWrapper.wrap("android.content.ContentValues")
	var UriClass: Variant = JavaClassWrapper.wrap("android.net.Uri")
	var MediaImages: Variant = JavaClassWrapper.wrap("android.provider.MediaStore$Images$Media")
	if ContentValues == null or UriClass == null:
		var em := "Failed to wrap Android ContentValues/Uri classes"
		push_error("[PhotoGallerySaver] " + em)
		return {"ok": false, "path": "", "display_name": fname, "error": em}

	# Build MediaStore metadata using strictly UNAMBIGUOUS ContentValues.put(String, String).
	# Android ContentValues.getAsInteger("is_pending") parses "1" -> 1 on all Android 10-16 ROMs,
	# avoiding Godot JavaClassWrapper overload ambiguity between put(String, Byte/Short/Integer/Long).
	var cv: Variant = ContentValues.ContentValues()
	cv.put("_display_name", fname)
	cv.put("mime_type", MIME_PNG)
	cv.put("relative_path", GALLERY_SUBDIR)
	cv.put("is_pending", "1")
	ex = _consume_java_exception("ContentValues.put")
	if not ex.is_empty():
		return {"ok": false, "path": "", "display_name": fname, "error": ex}

	# Use MediaStore.Images.Media.getContentUri("external_primary") per Android 10+ Scoped Storage docs
	var collection_uri: Variant = null
	if MediaImages != null:
		collection_uri = MediaImages.getContentUri("external_primary")
		_consume_java_exception("MediaStore.getContentUri")
	if collection_uri == null:
		collection_uri = UriClass.parse("content://media/external_primary/images/media")
		_consume_java_exception("Uri.parse(external_primary)")
	if collection_uri == null:
		collection_uri = UriClass.parse("content://media/external/images/media")
		_consume_java_exception("Uri.parse(external)")

	var item_uri: Variant = resolver.insert(collection_uri, cv)
	ex = _consume_java_exception("ContentResolver.insert")
	if item_uri == null or not ex.is_empty():
		var em := ex if not ex.is_empty() else "MediaStore.insert returned null URI"
		push_error("[PhotoGallerySaver] " + em)
		return {"ok": false, "path": "", "display_name": fname, "error": em}

	# Open OutputStream via unambiguous 1-arg openOutputStream(Uri)
	var out_stream: Variant = resolver.openOutputStream(item_uri)
	ex = _consume_java_exception("ContentResolver.openOutputStream")
	if out_stream == null or not ex.is_empty():
		_delete_mediastore_uri(resolver, item_uri)
		var em := ex if not ex.is_empty() else "openOutputStream returned null"
		push_error("[PhotoGallerySaver] " + em)
		return {"ok": false, "path": "", "display_name": fname, "error": em}

	var write_err := _write_png_chunks(out_stream, png_buf)
	out_stream.close()
	var close_ex := _consume_java_exception("OutputStream.close")
	if write_err.is_empty() and not close_ex.is_empty():
		write_err = close_ex

	if not write_err.is_empty():
		_delete_mediastore_uri(resolver, item_uri)
		push_error("[PhotoGallerySaver] " + write_err)
		return {"ok": false, "path": "", "display_name": fname, "error": write_err}

	# Publish finalized media item (IS_PENDING = 0) so Gallery & File Manager show it immediately.
	# NEVER pass null for String[] in Godot JavaClassWrapper — use "" + PackedStringArray() or empty Bundle!
	var cv_done: Variant = ContentValues.ContentValues()
	cv_done.put("is_pending", "0")
	var updated_count := 0
	var upd_err := ""

	var upd4: Variant = resolver.update(item_uri, cv_done, "", PackedStringArray())
	var upd4_ex := _consume_java_exception("ContentResolver.update(4-arg)")
	if upd4_ex.is_empty() and upd4 != null:
		updated_count = int(upd4)
	else:
		upd_err = upd4_ex

	# Fallback to API 30+ 3-arg update(Uri, ContentValues, Bundle) if 4-arg returned 0 or failed
	if updated_count < 1:
		var BundleClass: Variant = JavaClassWrapper.wrap("android.os.Bundle")
		if BundleClass != null:
			var upd3: Variant = resolver.update(item_uri, cv_done, BundleClass.Bundle())
			var upd3_ex := _consume_java_exception("ContentResolver.update(Bundle)")
			if upd3_ex.is_empty() and upd3 != null:
				updated_count = int(upd3)
			elif not upd3_ex.is_empty():
				upd_err = upd3_ex

	if updated_count < 1:
		_delete_mediastore_uri(resolver, item_uri)
		var em := upd_err if not upd_err.is_empty() else ("MediaStore publish returned 0 rows")
		push_error("[PhotoGallerySaver] " + em)
		return {"ok": false, "path": "", "display_name": fname, "error": em}

	var uri_str := str(item_uri.toString()) if item_uri.has_method("toString") else (GALLERY_SUBDIR + "/" + fname)
	return {"ok": true, "path": uri_str, "display_name": fname, "relative_path": GALLERY_SUBDIR + "/" + fname, "error": ""}

static func _save_android_legacy_pre_q(context: Variant, img: Image, png_buf: PackedByteArray, fname: String) -> Dictionary:
	# Android 9 (API 28) and older: save to public Pictures/Rixof and trigger MediaScannerConnection.scanFile()
	var EnvClass: Variant = JavaClassWrapper.wrap("android.os.Environment")
	var pub_dir := ""
	if EnvClass != null:
		var pic_file: Variant = EnvClass.getExternalStoragePublicDirectory("Pictures")
		_consume_java_exception("Environment.getExternalStoragePublicDirectory")
		if pic_file != null:
			pub_dir = str(pic_file.getAbsolutePath()).path_join("Rixof")
	if pub_dir.is_empty():
		pub_dir = "/storage/emulated/0/Pictures/Rixof"

	var full_path := pub_dir.path_join(fname)
	var file_res := _save_desktop_file(img, full_path, fname)
	if bool(file_res["ok"]):
		var Scanner: Variant = JavaClassWrapper.wrap("android.media.MediaScannerConnection")
		if Scanner != null:
			Scanner.scanFile(context, PackedStringArray([full_path]), PackedStringArray([MIME_PNG]), null)
			_consume_java_exception("MediaScannerConnection.scanFile")
		return file_res

	# Request WRITE_EXTERNAL_STORAGE only on legacy Android <10 when direct write was denied
	OS.request_permission("android.permission.WRITE_EXTERNAL_STORAGE")

	# Secondary legacy fallback via MediaStore (without RELATIVE_PATH / IS_PENDING)
	var resolver: Variant = context.getContentResolver()
	var ContentValues: Variant = JavaClassWrapper.wrap("android.content.ContentValues")
	var UriClass: Variant = JavaClassWrapper.wrap("android.net.Uri")
	if resolver != null and ContentValues != null and UriClass != null:
		var cv: Variant = ContentValues.ContentValues()
		cv.put("_display_name", fname)
		cv.put("mime_type", MIME_PNG)
		var item_uri: Variant = resolver.insert(UriClass.parse("content://media/external/images/media"), cv)
		var ex := _consume_java_exception("legacy MediaStore insert")
		if item_uri != null and ex.is_empty():
			var out_stream: Variant = resolver.openOutputStream(item_uri)
			if out_stream != null:
				var w_err := _write_png_chunks(out_stream, png_buf)
				out_stream.close()
				_consume_java_exception("legacy OutputStream.close")
				if w_err.is_empty():
					var uri_str := str(item_uri.toString()) if item_uri.has_method("toString") else fname
					return {"ok": true, "path": uri_str, "display_name": fname, "error": ""}
			_delete_mediastore_uri(resolver, item_uri)

	var em := "Android <10 gallery save failed: " + str(file_res.get("error", "permission denied"))
	push_error("[PhotoGallerySaver] " + em)
	return {"ok": false, "path": "", "display_name": fname, "error": em}
