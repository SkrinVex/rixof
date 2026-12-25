extends SceneTree
## Engine loops cut to be in step (tools/audio): whole engine cycles long, start together, keep the same revs, none left out.

const VehicleAudio := preload("res://scripts/VehicleAudio.gd")

var failures := 0


func check(ok: bool, what: String) -> void:
	print("  [%s] %s" % ["PASS" if ok else "FAIL", what])
	if not ok:
		failures += 1


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var audio := VehicleAudio.new()
	root.add_child(audio)
	await process_frame
	for car: String in ["kurogane_f82", "kurogane_e36", "kurogane_s13", "kurogane_k250"]:
		var dir := "res://assets/vehicles/" + car
		var entry: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(dir + "/vehicle.json"))
		entry["dir"] = dir
		audio.load_vehicle_sounds(entry)
		audio.set_paused(false)
		var layers: Array = audio._engine_players
		check(layers.size() >= 6 and bool(audio._engine_cfg.get("in_step", false)), "%s: %d loops of its own engine" % [car, layers.size()])
		var off := 0.0
		for l: Dictionary in layers:
			var st: AudioStreamWAV = l.player.stream
			var cycles: float = st.loop_end / float(st.mix_rate) * float(l.ref_pitch) / 120.0
			off = maxf(off, absf(cycles - roundf(cycles)))
		check(off < 0.01, "%s: every loop is a whole number of engine cycles (off by %.4f)" % [car, off])
		var together := true
		var spread := 0.0
		var quiet := 1.0
		for i in 40:                                     # the starter and the fade-in
			audio.update_from_telemetry({"rpm": 900.0, "throttle": 1.0}, 1.0, 0.1)
		for i in 60:
			var rpm := 900.0 + 6000.0 * absf(sin(i * 0.13))
			audio.update_from_telemetry({"rpm": rpm, "throttle": 1.0}, 1.0, 0.1)
			var sum := 0.0
			for l: Dictionary in layers:
				var p: AudioStreamPlayer = l.player
				together = together and p.playing
				spread = maxf(spread, absf(p.pitch_scale * float(l.ref_pitch) / rpm - 1.0))
				sum += db_to_linear(p.volume_db)
			quiet = minf(quiet, sum)
			await process_frame
		check(together, "%s: all loops go on together, heard or not" % car)
		check(spread < 0.001, "%s: all at the same revs (%.5f)" % [car, spread])
		check(quiet > 0.7, "%s: no gap between two loops (%.2f)" % [car, quiet])
		audio.update_from_telemetry({"rpm": 0.0, "engine_running": false}, 1.0, 0.1)
		check(layers.all(func(l): return not l.player.playing), "%s: silent with the engine off" % car)
	print("failures: ", failures)
	quit(1 if failures else 0)
