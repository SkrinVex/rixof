extends SceneTree
## Mechanism panel direction check on terrain (local mod fleet, skipped when absent):
## for every machine in test-mods/hub and test-mods/ror-repo, builds the adaptive panel layout from the native
## get_vehicle_commands() (with the kinematic probe), presses every hold button on flat terrain with the engine
## running and checks that the mechanism really moves the way the caption says. Prints one table row per button.
##
##   godot4 --headless --path . -s tests/test_mechanism_directions.gd

const ML := preload("res://scripts/MechanismLayout.gd")
const MODS_DIR := "/home/komari/projects/rixof/test-mods"
const MACHINES := [
	"hub/terex-rt-130/Terex-RT-130.truck",
	"hub/komatsu-pc450lc8-grapple-poli/Komatsu-PC450LC-8-grapple-PoLi2.truck",
	"hub/komatsu-pc450lc8-grapple-poli/Komatsu-PC450LC-8-grapple.truck",
	"hub/komatsu-pc450lc8-grapple-poli/Komatsu-PC450LC-8.truck",
	"hub/reachstacker-hrs-50/6r49UID_reachstacker.truck",
	"hub/komatsu-gd655/komatsu-GD655.truck",
	"hub/neg-boom-18-ton-trailer/Neg-Boom-18ton.load",
	"ror-repo/atego-rollback/f719UID-Ategowrecker.truck",
	"ror-repo/dump-trailer/Dump-Trailer.load",
	"ror-repo/ford-wrecker-ramp/1992fordwrecker.truck",
	"ror-repo/ford-wrecker-ramp/1992fordflatdeck.truck",
	"ror-repo/kenworth-t800-wrecker/T800_Wrecker.truck",
	"ror-repo/kirovets-k700/k700.truck",
	"ror-repo/kodiak-woodchip-dump/1990ChevyKodiak-forestry-dump.truck",
	"ror-repo/toyota-8fd-forklift/Toyota-8FD.truck",
	"ror-repo/zetor-16245/zetor.truck",
	"ror-repo/hyundai-hl940-loader/HYUNDAI HL940TM.truck",
]
const PRESS_SECONDS := 0.6

var passed := 0
var failed := 0
var unverified := 0


func check(cond: bool, msg: String) -> void:
	if cond:
		passed += 1
	else:
		failed += 1
		printerr("  [FAIL] ", msg)


func _initialize() -> void:
	call_deferred("_run")


func _read(path: String) -> String:
	return FileAccess.get_file_as_string(path)


# Physical value of a measurement along the caption's metric (+ = what the positive caption promises)
static func _metric(cls: Dictionary, vtype: String) -> Array:
	# Arm "out / in" is checked as the stick's rotation (pose independent): with the stick already pointing
	# forward, "out" lifts the tip and its horizontal reach shrinks although the arm still swings outward.
	if str(cls.get("aspect", "")) == "reach":
		return ["pitch", 1.0]
	return ML._probe_metric_for(cls, vtype)


static func _value(meas: Dictionary, cls: Dictionary, vtype: String) -> float:
	var met: Array = _metric(cls, vtype)
	if met.is_empty():
		return 0.0
	var name := str(met[0])
	var v := float(meas.get(name, 0.0))
	if name == "drive":
		v = float(meas.get("world_forward", 0.0)) # the machine itself rolls on its tracks
	return v * float(met[1])


static func _thr(cls: Dictionary, vtype: String) -> float:
	var met: Array = _metric(cls, vtype)
	if met.is_empty():
		return 1e9
	return 0.3 if str(met[0]) in ["yaw", "pitch"] else 0.015


func _run() -> void:
	print("=== Mechanism panel directions on terrain ===")
	if not DirAccess.dir_exists_absolute(MODS_DIR):
		print("  [SKIP] test mods directory not found: ", MODS_DIR)
		print("RESULT: 0 PASSED, 0 FAILED")
		quit(0)
		return
	var sim: Node = ClassDB.instantiate("RoRSimulationNode")
	root.add_child(sim)
	sim.init_world(_read("res://assets/config/simple2_groundmodel.cfg"), _read("res://assets/config/torque_models.cfg"), _read("res://assets/config/inertia_models.cfg"))
	var hm := PackedFloat32Array()
	hm.resize(33 * 33)
	hm.fill(0.0)
	sim.load_custom_terrain(1024.0, 0.0, 1024.0, Vector3(512.0, 1.0, 512.0), -9.81, 33, 33, hm)

	print("  %-34s %-24s %-5s %-4s %-9s %s" % ["machine", "button", "key", "dir", "measured", "verdict (metric, key source)"])
	var probe_ms_max := 0.0
	for rel in MACHINES:
		var path: String = MODS_DIR.path_join(str(rel))
		if not FileAccess.file_exists(path):
			print("  [SKIP] missing ", rel)
			continue
		var mname: String = str(rel).get_file().get_basename()
		if not sim.load_vehicle_from_text(_read(path), path):
			check(false, "%s loads" % mname)
			continue
		var dt_ms := 0.0
		var cmds: Array = []
		var info: Dictionary = {}
		# A busy machine can hold up any single measurement: the best of three counts.
		for attempt in 3:
			if attempt > 0:
				sim.load_vehicle_from_text(_read(path), path)
			sim.set_parking_brake(true)
			sim.step_exact_substeps(3000)
			sim.set_engine_running(true)
			sim.step_exact_substeps(1000)
			var t0 := Time.get_ticks_usec()
			cmds = sim.get_vehicle_commands()
			dt_ms = (Time.get_ticks_usec() - t0) / 1000.0
			info = sim.get_mechanism_probe_info()
			if float(info.get("ms", 1e9)) < 150.0 or not bool(info.get("ok", false)):
				break
		probe_ms_max = maxf(probe_ms_max, float(info.get("ms", 0.0)))
		check(bool(info.get("ok", false)), "%s: kinematic probe ran (ok)" % mname)
		check(float(info.get("ms", 1e9)) < 150.0, "%s: probe cost %.1f ms < 150 ms" % [mname, float(info.get("ms", 0.0))])
		var lay: Dictionary = ML.build_layout(cmds, true, mname)
		var vtype := str(lay["vehicle_type"])
		# Pair the hold cells of each command: [pos_cell, neg_cell]
		var by_cmd: Dictionary = {}
		for g in lay["groups"]:
			for row in g["rows"]:
				for cell in row:
					if str(cell.get("kind", "")) != "hold":
						continue
					var ci := int(cell["cmd"])
					if not by_cmd.has(ci):
						by_cmd[ci] = {}
					by_cmd[ci]["pos" if bool(cell["positive"]) else "neg"] = cell
		var cls_by_cmd: Dictionary = {}
		for e in lay["entries"]:
			cls_by_cmd[int(e["cmd"])] = e["cls"]
		for ci in by_cmd.keys():
			var cells: Dictionary = by_cmd[ci]
			if not cells.has("pos") or not cells.has("neg"):
				continue
			var cls: Dictionary = cls_by_cmd[ci]
			var met: Array = _metric(cls, vtype)
			if met.is_empty():
				continue
			var thr := _thr(cls, vtype)
			# pos, neg, pos, neg: a mechanism parked at one end only moves after the other button was used. The verdict
			# is differential (sum of the "+" presses minus the "-" presses): settling, a swinging hook or the
			# machine rocking on its tyres affect both buttons alike and cancel out.
			var sums := {"pos": 0.0, "neg": 0.0}
			for attempt in range(4):
				var which := "pos" if attempt % 2 == 0 else "neg"
				sim.step_exact_substeps(1000) # let swinging tools / hooks settle between presses
				# Arm: measured on the stick's own cylinder joints (a dangling grapple swings on its pin)
				var secs := PRESS_SECONDS * (2.5 if str(cls.get("aspect", "")) == "rotation" else 1.0) # slews start slowly
				if str(met[0]) in ["drive", "lateral"]:
					secs = maxf(secs, 3.0) # tracks and blade shifts creep: in a short press the rocking machine hides them
				var m: Dictionary = sim.measure_command_key(int(cells[which]["key"]), secs, str(cls.get("aspect", "")) == "reach")
				sums[which] = float(sums[which]) + _value(m, cls, vtype) * 0.5
			var d := float(sums["pos"]) - float(sums["neg"])
			var verdict := "OK"
			if absf(d) < thr:
				verdict = "no motion"
				unverified += 2
			elif d < 0.0:
				verdict = "WRONG"
			for which in ["pos", "neg"]:
				var cell: Dictionary = cells[which]
				var src := "probe" if bool(cell.get("probe", false)) else "conv."
				# Flag buttons whose key differs from the old naming convention (= were inverted before)
				var conv_pos := ML.convention_positive_key(cmds[ci], cls)
				if (int(cell["key"]) == conv_pos) != (which == "pos"):
					src += ", was inverted"
				print("  %-34s %-24s %-5d %-4s %+9.3f %s (%s, %s)" % [mname.substr(0, 34), str(cell["text"]).substr(0, 24), int(cell["key"]),
					which, float(sums[which]), verdict, str(met[0]), src])
			check(verdict != "WRONG", "%s: '%s' / '%s' (keys %d / %d) move %s + / -" % [mname, str(cells["pos"]["text"]), str(cells["neg"]["text"]),
				int(cells["pos"]["key"]), int(cells["neg"]["key"]), str(met[0])])
		print("  %s: %d commands, layout %s, probe %.1f ms (get_vehicle_commands %.1f ms)" % [mname, cmds.size(), vtype, float(info.get("ms", 0.0)), dt_ms])
	print("  max probe cost: %.1f ms" % probe_ms_max)
	print("  buttons without measurable motion on terrain (blocked / not driven): %d" % unverified)
	print("RESULT: %d PASSED, %d FAILED" % [passed, failed])
	quit(0 if failed == 0 else 1)
