extends SceneTree
## Use a fresh profile with RIXOF_TEST_PROFILE=1. The `occupants` section: parser against the reference, seats, wheel, errors.
const DIR := "res://tests/occupants/"
const S86 := "res://assets/vehicles/kurogane_s86/kurogane_s86_drift.truck"

var failures := 0
var sim: RoRSimulationNode


func _initialize() -> void:
	call_deferred("_run")


func check(ok: bool, label: String) -> void:
	print("PASS " if ok else "FAIL ", label)
	if not ok:
		failures += 1


## Reference values, ignoring what it leaves out (null, empty) and float rounding. Prints the first difference.
func same(want: Variant, got: Variant, path := "") -> bool:
	if got is Vector3:
		got = [got.x, got.y, got.z]
	if want is Dictionary:
		for k: String in want:
			if want[k] == null and (got as Dictionary).get(k) == null:
				continue
			if not (got as Dictionary).has(k) or not same(want[k], got[k], path + "/" + k):
				print("  differs: ", path, "/", k)
				return false
		return true
	if want is Array:
		if (got as Array).size() != want.size():
			return false
		for i in want.size():
			if not same(want[i], got[i], path + "/%d" % i):
				return false
		return true
	if want is float or want is int:
		return absf(float(want) - float(got)) < 1e-4
	return want == got


func load_with(section: String, base := S86) -> Dictionary:
	var text := FileAccess.get_file_as_string(base)
	var cut := text.find("\noccupants")
	if cut >= 0:
		text = text.left(cut + 1)
	if not sim.load_vehicle_from_text(text + "\n" + section, base, Vector3.ZERO):
		return {}
	return sim.get_occupants_for(sim.get_active_vehicle_index())


func _run() -> void:
	sim = RoRSimulationNode.new()
	root.add_child(sim)
	await process_frame
	sim.load_custom_terrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81, 2, 2, PackedFloat32Array([0, 0, 0, 0]))

	var plain := load_with("")
	var stats: Dictionary = sim.get_vehicle_compatibility(0).stats
	check(not plain.found and plain.wants_driver, "Vehicle without the section gets a driver by its camera")
	check(sim.get_vehicle_seats_for(0).size() >= 2, "Seats are still guessed without the section")

	var expected: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(DIR + "expected.json"))
	for f: String in expected:
		var got := load_with(FileAccess.get_file_as_string(DIR + f))
		check(got.get("found", false) and got.errors.is_empty() and same(expected[f], got), "%s is read like the reference" % f)
		var seats: Array = sim.get_vehicle_seats_for(0)
		check(seats.size() == expected[f].seats.size(), "%s: %d seats, none invented" % [f, seats.size()])
		check(sim.get_vehicle_compatibility(0).stats == stats, "%s: the vehicle itself is unchanged" % f)
		check(got.wants_driver == (expected[f].driver == "auto"), "%s: driver %s" % [f, expected[f].driver])

	var bad := load_with(FileAccess.get_file_as_string(DIR + "broken.txt"))
	var before := FileAccess.get_file_as_string(S86).split("\noccupants")[0].count("\n") + 2
	check(bad.errors.map(func(e: String) -> int: return int(e) - before) == [4, 5, 7, 8, 9, 10, 11, 12, 13], "Every broken line is reported with its number")
	check(JSON.stringify(sim.get_vehicle_compatibility(0).sections).contains("already a driver"), "The compatibility report shows them")
	check(bad.seats.size() == 1 and bad.seats[0].id == "driver" and bad.seats[0].wheel == null, "Lines of a skipped seat do not reach the seat before it")
	for line: String in ["seat a driver nan, 0, 0, 0, 0, 1", "seat a driver 0, 0, 0, 0, 0, 1.6", "seat a driver 0, 0, 0, 0, 0", "seat a pilot 0, 0, 0, 0, 0, 1", "attach 1 2 99999", "attach 1 1 2"]:
		check(load_with("occupants\n%s\nend\n" % line).errors.size() == 1, "Refused: " + line)
	for line: String in ["wheel auto 0.02", "wheel 0, 0, 0, 20, 0.7, 900", "lever a L 0,0,0, 0,0,0, 0,0,0, 10, 1, 2", "grip L 2", "regrip_time 9 0", "legs 0, 0, 0", "hold L 0,0,0, 1,0,0, 1, 2, 99999", "flag 1", "pedals 0,0,0", "pedals 0,0,0, 0,0,nan"]:
		check(load_with("occupants\nseat a driver 0, 0.5, 0, 10, 0, 0.92\n%s\nend\n" % line).errors.size() == 1, "Refused: " + line)
	check(load_with("occupants\nend\noccupants\nseat a driver 0, 0, 0, 0, 0, 1\nend\n").seats.is_empty(), "A second section is ignored")
	var two: Dictionary = load_with("occupants\nseat a driver 0, 0.5, 0, 10, 0, 0.92\npedals -1, 0.3, 0.1, -1, 0.3, 0.2\nend\n").seats[0].pedals
	var three: Dictionary = load_with("occupants\nseat a driver 0, 0.5, 0, 10, 0, 0.92\npedals -1, 0.3, 0.1, -1, 0.3, 0.2, -1, 0.3, 0.3\nend\n").seats[0].pedals
	check(two.keys() == ["gas", "brake"] and three.keys() == ["gas", "brake", "clutch"] and three.clutch.is_equal_approx(Vector3(-1, 0.3, 0.3)), "Pedals: two for an automatic, three with a clutch")
	quit(1 if failures else 0)

