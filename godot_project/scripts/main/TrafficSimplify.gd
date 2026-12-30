extends RefCounted
## Surgical exterior-only simplifier for Simplified Traffic Mode.
##
## Strips interior, cockpit, engine-bay, underbody, brake-caliper flexbodies, cockpit animated
## props (steering wheel, pedals, shifter, needles, cluster), and cabin-only Rixof directives
## BEFORE the vehicle is parsed by C++.
##
## Physics (nodes, beams, shocks, hydros, meshwheels2, cab, submesh, axles, brakes, flares)
## is left 100% UNTOUCHED so crash deformation and soft-body damage remain fully authentic!

const _SECTION_HEADERS := [
	"nodes", "nodes2", "beams", "shocks", "shocks2", "shocks3", "hydros", "commands", "commands2",
	"rotators", "rotators2", "meshwheels", "meshwheels2", "flexbodywheels", "wheels", "wheels2",
	"submesh", "cab", "cameras", "cinecam", "axles", "engine", "engoption", "torquecurve",
	"brakes", "flares", "flares2", "flares3", "flexbodies", "props", "managedmaterials",
	"soundsources", "soundsources2", "guisettings", "slidenodes", "railgroups", "contacters",
	"wings", "exhausts", "particles", "hooks", "ties", "ropes", "fixes", "fusedrag",
	"wheeldetachers", "globals", "author", "fileinfo", "description", "help", "end",
	"sectionconfig", "section", "end_section", "set_skeleton_settings", "minimass",
]

const _STRIP_DIRECTIVES := [
	";rixof_wiper",
	";rixof_cabin_light",
	";rixof_parking_sensors",
	";rixof_gauge_panel",
	";rixof_dash_screen",
	";rixof_plate",
	";rixof_suspension",
]

## Never strip main exterior panels, glass, or lighting reflectors/lenses.
static func _is_protected_exterior(low: String) -> bool:
	# Open pickup bed / tailgate inner face & chassis are visible from the outside
	if low.find("tailgate") != -1 or low.find("k250_undercarriage") != -1 or low.find("bed_") != -1:
		return true
	if (
		low.find("primary") != -1 or low.find("body_paint") != -1 or low.find("_paint") != -1 or
		low.find("svcarbody") != -1 or low.find("svhood") != -1 or low.find("svtrunk") != -1 or
		low.find("vt_body") != -1 or low.find("vt_face") != -1 or low.find("vt_wind") != -1 or
		low.find("bumper") != -1 or low.find("hood") != -1 or low.find("trunk") != -1 or
		low.find("roof") != -1 or low.find("fender") != -1 or low.find("spoiler") != -1 or
		low.find("skirt") != -1 or low.find("grille") != -1 or low.find("kidney") != -1 or
		low.find("window") != -1 or low.find("windshield") != -1 or low.find("glass") != -1 or
		low.find("lamp") != -1 or low.find("light") != -1 or low.find("blinker") != -1 or
		low.find("lens") != -1 or low.find("head") != -1 or low.find("tail") != -1 or
		low.find("brake") != -1 or low.find("reverse") != -1 or low.find("angel") != -1 or
		low.find("reflector") != -1 or low.find("_ref") != -1
	):
		# Exception: door inner liners, interior trim/carbon/chrome/leather, engine bay shadow/carpet
		if (
			low.find("interior") != -1 or low.find("_inner") != -1 or low.find("inner_") != -1 or
			low.find("bay__") != -1 or low.find("floor__") != -1 or low.find("caliper") != -1 or
			low.find("pedal") != -1 or low.find("dash") != -1 or low.find("seat") != -1 or
			low.find("leather") != -1 or low.find("carpet") != -1 or low.find("liner") != -1
		):
			return false
		return true
	return false


static func should_strip_flexbody(mesh_name: String) -> bool:
	var low := mesh_name.to_lower()
	if _is_protected_exterior(low):
		return false
	return (
		low.find("interior") != -1 or
		low.find("inner_") != -1 or
		low.find("_inner") != -1 or
		low.find("seat") != -1 or
		low.find("leather") != -1 or
		low.find("carpet") != -1 or
		low.find("liner") != -1 or
		low.find("climate") != -1 or
		low.find("__screen") != -1 or
		low.find("dash") != -1 or
		low.find("console") != -1 or
		low.find("steering") != -1 or
		low.find("pedal") != -1 or
		low.find("gearlever") != -1 or
		low.find("shifter") != -1 or
		low.find("gauge") != -1 or
		low.find("cluster") != -1 or
		low.find("needle") != -1 or
		low.find("rollcage") != -1 or
		low.find("bay__") != -1 or
		low.find("svbayparts") != -1 or
		low.find("__engine") != -1 or
		low.find("intercooler") != -1 or
		low.find("radiator") != -1 or
		low.find("floor__") != -1 or
		low.find("svbottom") != -1 or
		low.find("undercarriage") != -1 or
		low.find("_susp_") != -1 or
		low.find("caliper") != -1 or
		low.find("vt_buckets") != -1 or
		low.find("vt_screenplate") != -1 or
		low.find("licenseplate") != -1
	)


static func should_strip_prop(mesh_name: String) -> bool:
	var low := mesh_name.to_lower()
	# Keep large structural props (trailers/boxes/doors/frames on mod trucks)
	if (
		low.find("frame") != -1 or low.find("ekeri") != -1 or
		low.find("door") != -1 or low.find("body") != -1 or
		low.find("box") != -1 or low.find("trailer") != -1 or
		low.find("dolly") != -1 or low.find("beacon") != -1
	):
		return false
	return (
		low.find("steer") != -1 or
		low.find("gear") != -1 or
		low.find("lever") != -1 or
		low.find("shifter") != -1 or
		low.find("pedal") != -1 or
		low.find("needle") != -1 or
		low.find("cluster") != -1 or
		low.find("gauge") != -1 or
		low.find("smallhand") != -1 or
		low.find("handbrake") != -1 or
		low.find("pbrake") != -1 or
		low.find("stalk") != -1 or
		low.find("turnsignal") != -1 or
		low.find("ignition") != -1 or
		low.find("dash") != -1 or
		low.find("seat") != -1 or
		low.find("interior") != -1 or
		low.find("caliper") != -1 or
		low.find("rotor") != -1 or
		low.find("brakedisc") != -1 or
		low.find("vt_beam") != -1
	)


static func _extract_mesh_name(line: String) -> String:
	var low := line.to_lower()
	var idx := low.find(".mesh")
	if idx < 0:
		return ""
	var start := idx
	while start > 0:
		var ch := line[start - 1]
		if ch == " " or ch == "\t" or ch == ",":
			break
		start -= 1
	return line.substr(start, idx + 5 - start)


const _CarParts := preload("res://scripts/main/CarParts.gd")


## Computes the set of non-stock optional tuning mesh stems (;rixof_part not chosen by ;rixof_fitted / default)
## so simplified traffic never loads, skins, or overlaps unselected tuning bumpers, hoods, wings, or roofs.
static func _unfitted_part_stems(truck_text: String) -> Dictionary:
	var specs := _CarParts.parse(truck_text)
	if specs.is_empty():
		return {}
	var shown := {}
	var optional := {}
	for spec: Dictionary in specs:
		var stock_part := _CarParts.chosen(spec, {})
		for p: Dictionary in spec.parts:
			for m: String in p.meshes:
				optional[m.get_basename().to_lower()] = true
		for m: String in stock_part.meshes:
			shown[m.get_basename().to_lower()] = true
	var hidden := {}
	for stem in optional.keys():
		if not shown.has(stem):
			hidden[stem] = true
	return hidden


## Returns a simplified copy of `truck_text` for traffic spawning.
## Keeps 100% of nodes/beams/wheels/suspension/flares so collision & crash deformation are identical.
static func simplify_truck_text(truck_text: String) -> String:
	if truck_text.is_empty():
		return truck_text
	var hidden_parts := _unfitted_part_stems(truck_text)
	var lines := truck_text.split("\n")
	var out := PackedStringArray()
	var sec := ""
	var skip_flex := false
	var skip_prop := false

	for raw_line in lines:
		var s := raw_line.strip_edges()
		if s.is_empty():
			out.append(raw_line)
			continue
		if s.begins_with(";"):
			var low_c := s.to_lower()
			var drop_dir := false
			for d in _STRIP_DIRECTIVES:
				if low_c.begins_with(d):
					drop_dir = true
					break
			if not drop_dir:
				out.append(raw_line)
			continue

		var first_tok := s.get_slice(" ", 0).get_slice("\t", 0).get_slice(",", 0).to_lower()
		if _SECTION_HEADERS.has(first_tok):
			sec = first_tok
			skip_flex = false
			skip_prop = false
			out.append(raw_line)
			continue

		if sec == "flexbodies":
			if first_tok == "forset":
				if not skip_flex:
					out.append(raw_line)
				continue
			if first_tok == "disablemeshwheels" or first_tok.begins_with("set_"):
				out.append(raw_line)
				continue
			var mname := _extract_mesh_name(s)
			if not mname.is_empty():
				skip_flex = hidden_parts.has(mname.get_basename().to_lower()) or should_strip_flexbody(mname)
				if skip_flex:
					continue
			else:
				skip_flex = false
			out.append(raw_line)
			continue

		if sec == "props":
			if first_tok == "add_animation":
				if not skip_prop:
					out.append(raw_line)
				continue
			var pname := _extract_mesh_name(s)
			if not pname.is_empty():
				skip_prop = hidden_parts.has(pname.get_basename().to_lower()) or should_strip_prop(pname)
				if skip_prop:
					continue
			else:
				skip_prop = false
			out.append(raw_line)
			continue

		out.append(raw_line)

	return "\n".join(out)
