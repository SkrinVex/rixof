extends RefCounted
## Small, local JSON files. Keep the previous version until the new bytes are on disk.

static func write(path: String, data: Dictionary, indent := "") -> bool:
	var tmp := path + ".tmp"
	var file := FileAccess.open(tmp, FileAccess.WRITE)
	if file == null:
		return false
	var bytes := JSON.stringify(data, indent).to_utf8_buffer()
	var ok := file.store_buffer(bytes)
	file.close()
	if not ok or FileAccess.get_file_as_bytes(tmp) != bytes or DirAccess.rename_absolute(tmp, path) != OK:
		DirAccess.remove_absolute(tmp)
		return false
	return true
