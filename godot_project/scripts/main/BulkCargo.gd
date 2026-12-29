extends Node
## Realistic, mobile-optimized 3-layer bulk cargo dumping & compaction system (Sand & Crushed Gravel / Щебень).
##
## Configured per vehicle via 1 directive in the .truck / .trailer file:
##   ;rixof_bulk_cargo <sand|gravel> <front_l> <front_r> <rear_l> <rear_r> <gate_top> <wall_h> [mass_kg]
##
## Architecture:
##   1. Dynamic bed cargo mesh (1 MeshInstance3D per loaded actor) anchored to the 4 bed corner nodes,
##      heaped naturally inside walls, sliding aft as the bed tilts and depleting smoothly as material pours.
##   2. GPU-instanced pouring curtain (faceted angular stones for gravel; dense fine flowing sand stream)
##      + rising mineral dust clouds (MultiMeshInstance3D) with analytical gravity & terrain/pile collision.
##   3. Volume-conserving persistent terrain-conformed ground mounds & spreadable windrows (29x29 grids,
##      0.30m resolution, up to 16 seamless overlapping chunks) with angle-of-repose avalanching,
##      3D scattered gravel pebbles (MultiMeshInstance3D), real wheel compaction with lateral berms,
##      and directional tire tread/lug tracks baked into vertex colors + crisp procedural albedo/normal maps!

const MAX_GRAINS := 360
const MAX_DUST := 56
const MAX_PEBBLES := 360
const MAX_PILES := 16
const PILE_GRID := 29
const PILE_HALF := 4.2
const PILE_STEP := (PILE_HALF * 2.0) / float(PILE_GRID - 1) # ~0.30m
const REPOSE_SLOPE_SAND := 0.62   # ~32 deg natural dry sand repose
const REPOSE_SLOPE_GRAVEL := 0.78 # ~38 deg angular crushed gravel talus

const SAND_DUST_COL := Color(0.81, 0.71, 0.51)
const GRAVEL_DUST_COL := Color(0.56, 0.55, 0.53)

var main: Node = null
var sim: Node = null

var _rng := RandomNumberGenerator.new()
var _slots: Dictionary = {}   # actor_idx -> bulk slot state
var _piles: Array = []        # persistent ground mounds / windrow chunks
var _grains: Array = []       # active pouring particles
var _dust: Array = []         # active dust puffs
var _pebbles: Array = []      # persistent scattered 3D angular gravel stones on ground piles

var _mm_sand: MultiMeshInstance3D = null
var _mm_gravel: MultiMeshInstance3D = null
var _mm_pebbles: MultiMeshInstance3D = null
var _mm_dust: MultiMeshInstance3D = null
var _mat_sand: ShaderMaterial = null
var _mat_gravel: ShaderMaterial = null
var _mat_pebble: StandardMaterial3D = null
var _mat_dust: StandardMaterial3D = null
var _grain_mesh_sand: Mesh = null
var _grain_mesh_gravel: Mesh = null
var _rut_frame := 0
var _pebbles_dirty := false
var _prev_wheel_pos: Dictionary = {} # "ai_wi" -> Vector3


func setup(m: Node) -> void:
	main = m
	sim = m.sim_node
	name = "BulkCargo"
	_rng.randomize()


static func parse_directive(entry: Dictionary) -> Dictionary:
	var path := str(entry.get("path", ""))
	if path.is_empty():
		var truck_file := str(entry.get("truck_file", ""))
		var vdir := str(entry.get("dir", ""))
		if not truck_file.is_empty() and not vdir.is_empty():
			path = vdir.path_join(truck_file)
	if path.is_empty() or not FileAccess.file_exists(path):
		return {}
	var txt := FileAccess.get_file_as_string(path)
	for raw_line in txt.split("\n"):
		var s := raw_line.strip_edges()
		if s.to_lower().begins_with(";rixof_bulk_cargo"):
			var parts := s.split(" ", false)
			if parts.size() >= 8:
				var kind := parts[1].to_lower()
				if kind != "sand" and kind != "gravel":
					kind = "sand"
				return {
					"kind": kind,
					"fl": int(parts[2]),
					"fr": int(parts[3]),
					"rl": int(parts[4]),
					"rr": int(parts[5]),
					"gate_top": int(parts[6]),
					"wall_h": maxf(0.25, float(parts[7])),
					"mass_kg": float(parts[8]) if parts.size() >= 9 else 4200.0,
				}
	return {}


func register_slot(actor_idx: int, root_n: Node3D, entry: Dictionary) -> void:
	unregister_slot(actor_idx)
	var cfg := parse_directive(entry)
	if cfg.is_empty():
		return
	_ensure_shared_resources()
	var kind: String = cfg["kind"]
	var mi := MeshInstance3D.new()
	mi.name = "BulkBedCargo_%s" % kind
	mi.mesh = _build_bed_mound_mesh(kind)
	mi.material_override = _mat_sand if kind == "sand" else _mat_gravel
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	root_n.add_child(mi)
	_slots[actor_idx] = {
		"actor": actor_idx,
		"kind": kind,
		"nodes": PackedInt32Array([int(cfg["fl"]), int(cfg["fr"]), int(cfg["rl"]), int(cfg["rr"]), int(cfg["gate_top"])]),
		"wall_h": float(cfg["wall_h"]),
		"mass_kg": float(cfg["mass_kg"]),
		"mesh": mi,
		"fill": 1.0,
		"slide": 0.0,
		"pour_accum": 0.0,
		"dust_accum": 0.0,
		"last_tilt": 0.0,
		"last_gate": 0.0,
		"prev_rear": Vector3.ZERO,
		"has_prev": false,
	}


func unregister_slot(actor_idx: int) -> void:
	if _slots.has(actor_idx):
		var st: Dictionary = _slots[actor_idx]
		var mi = st.get("mesh")
		if is_instance_valid(mi):
			mi.queue_free()
		_slots.erase(actor_idx)


func on_actor_removed(actor_idx: int) -> void:
	unregister_slot(actor_idx)
	_prev_wheel_pos.clear()
	if _slots.is_empty():
		return
	var shifted: Dictionary = {}
	for k in _slots.keys():
		var idx := int(k)
		var st: Dictionary = _slots[k]
		if idx > actor_idx:
			idx -= 1
			st["actor"] = idx
		shifted[idx] = st
	_slots = shifted


func refill_actor(actor_idx: int) -> void:
	if _slots.has(actor_idx):
		var st: Dictionary = _slots[actor_idx]
		st["fill"] = 1.0
		st["slide"] = 0.0
		st["has_prev"] = false
		var mi = st.get("mesh")
		if is_instance_valid(mi):
			mi.visible = true


func clear_piles() -> void:
	for p in _piles:
		var mi = p.get("mesh")
		if is_instance_valid(mi):
			mi.queue_free()
	_piles.clear()
	_grains.clear()
	_dust.clear()
	_pebbles.clear()
	_pebbles_dirty = true
	_prev_wheel_pos.clear()
	_sync_multimeshes()


func clear_all() -> void:
	for ai in _slots.keys():
		unregister_slot(ai)
	clear_piles()


func get_fill_for(actor_idx: int) -> float:
	if _slots.has(actor_idx):
		return float(_slots[actor_idx]["fill"])
	return -1.0


func get_pile_count() -> int:
	return _piles.size()


func get_total_dumped_volume() -> float:
	var vol := 0.0
	for p in _piles:
		vol += float(p.get("volume", 0.0))
	return vol


func get_compacted_cell_count() -> int:
	var cnt := 0
	for p in _piles:
		var comp: PackedFloat32Array = p["compact"]
		for v in comp:
			if v > 0.08:
				cnt += 1
	return cnt


func get_pebble_count() -> int:
	return _pebbles.size()


func tick(dt: float) -> void:
	if sim == null or (_slots.is_empty() and _grains.is_empty() and _dust.is_empty() and _piles.is_empty()):
		return
	var step_dt := clampf(dt, 0.0, 0.05)

	# 1. Update loaded trailer bed cargo meshes & emit dense realistic pouring streams
	var dead_actors: Array = []
	for ai in _slots.keys():
		var st: Dictionary = _slots[ai]
		var mi: MeshInstance3D = st["mesh"]
		if not is_instance_valid(mi) or ai >= sim.get_vehicle_count():
			dead_actors.append(ai)
			continue
		var live: Dictionary = sim.get_suspension_live_for(ai, st["nodes"], PackedInt32Array())
		var pts: PackedVector3Array = live.get("pos", PackedVector3Array())
		if pts.size() < 5:
			continue
		var p_fl := pts[0]
		var p_fr := pts[1]
		var p_rl := pts[2]
		var p_rr := pts[3]
		var p_gate := pts[4]

		var front_mid := (p_fl + p_fr) * 0.5
		var rear_mid := (p_rl + p_rr) * 0.5
		var bed_center := (front_mid + rear_mid) * 0.5
		var bed_back_v := rear_mid - front_mid
		var bed_len := bed_back_v.length()
		var bed_right_v := p_fr - p_fl
		var bed_w := bed_right_v.length()
		if bed_len < 0.5 or bed_w < 0.5:
			continue
		var bed_back := bed_back_v / bed_len
		var bed_right := bed_right_v / bed_w
		var bed_up := bed_back.cross(bed_right).normalized()
		if bed_up.y < 0.0:
			bed_up = -bed_up
			bed_right = -bed_right
		bed_right = bed_up.cross(bed_back).normalized()

		# Trailer rear lip velocity (essential for spreading a clean windrow while driving forward!)
		var rear_vel := Vector3.ZERO
		if st["has_prev"] and step_dt > 0.0005:
			rear_vel = (rear_mid - (st["prev_rear"] as Vector3)) / step_dt
			if rear_vel.length() > 45.0:
				rear_vel = Vector3.ZERO
		st["prev_rear"] = rear_mid
		st["has_prev"] = true

		# Tilt angle: positive when front rises and rear drops toward ground
		var tilt_rad := asin(clampf(-bed_back.y, -1.0, 1.0))
		var tilt_deg := rad_to_deg(tilt_rad)
		var side_deg := rad_to_deg(asin(clampf(absf(bed_right.y), 0.0, 1.0)))

		var wall_h: float = float(st["wall_h"])
		var gate_h := (p_gate - rear_mid).dot(bed_up)
		var gate_open := clampf(1.0 - (gate_h / maxf(wall_h, 0.2)), 0.0, 1.0)
		st["last_tilt"] = tilt_deg
		st["last_gate"] = gate_open

		# Physical loose bed volume in m^3 (SV-420 4.2t..4.5t holds ~3.2..3.6 m^3 of loose bulk!)
		var bed_vol_m3 := clampf(bed_len * bed_w * wall_h * 0.85, 2.2, 6.5)

		var fill: float = float(st["fill"])
		var pour_rate := 0.0
		var side_spill := 0.0
		if step_dt > 0.0001 and fill > 0.0:
			if tilt_deg > 11.0 and gate_open > 0.14:
				var tilt_f := smoothstep(11.0, 42.0, tilt_deg)
				var gate_f := smoothstep(0.14, 0.68, gate_open)
				# Realistic steady flow (~5.5-9 seconds to empty a full 4.2t bed at full tilt, ideal for spreading!)
				pour_rate = (0.065 + 0.145 * tilt_f) * gate_f
			elif tilt_deg > 34.0:
				pour_rate = smoothstep(34.0, 52.0, tilt_deg) * 0.065
			if side_deg > 40.0:
				side_spill = smoothstep(40.0, 74.0, side_deg) * 0.20

			var total_rate := maxf(pour_rate, side_spill)
			if total_rate > 0.001:
				var drained := minf(fill, total_rate * step_dt)
				fill = maxf(0.0, fill - drained)
				st["fill"] = fill
				st["slide"] = minf(1.0, float(st["slide"]) + step_dt * (0.55 + total_rate * 2.0))

				var drained_m3 := drained * bed_vol_m3
				var is_sand: bool = (st["kind"] == "sand")
				var rate_scale := clampf(total_rate * 5.2, 0.35, 1.85)
				st["pour_accum"] = float(st["pour_accum"]) + step_dt * (125.0 if is_sand else 82.0) * rate_scale
				var emit_n := mini(int(st["pour_accum"]), 14)
				if emit_n == 0 and drained_m3 > 0.0:
					emit_n = 1
				st["pour_accum"] = maxf(0.0, float(st["pour_accum"]) - float(emit_n))
				var vol_each := drained_m3 / float(maxi(1, emit_n))

				for _e in range(emit_n):
					if side_spill > pour_rate:
						var side_dir := bed_right if bed_right.y < 0.0 else -bed_right
						var spawn_p := bed_center + side_dir * (bed_w * 0.45) + bed_back * _rng.randf_range(-bed_len * 0.40, bed_len * 0.40) + bed_up * (wall_h * 0.45)
						var v0 := rear_vel * 0.45 + side_dir * _rng.randf_range(0.7, 2.0) + Vector3(0.0, -0.5, 0.0)
						_spawn_grain(st["kind"], spawn_p, v0, vol_each)
					else:
						# Wide uniform curtain across the entire tailgate opening so driving forward lays an even road layer!
						var lat := _rng.randf_range(-bed_w * 0.44, bed_w * 0.44)
						var h_off := _rng.randf_range(0.03, maxf(0.10, wall_h * 0.48 * sqrt(fill)))
						var spawn_p := rear_mid + bed_right * lat + bed_up * h_off - bed_back * 0.05
						var slide_spd := _rng.randf_range(0.85, 2.25) * (0.60 + 0.70 * smoothstep(12.0, 44.0, tilt_deg))
						var v0 := rear_vel * 0.38 + bed_back * slide_spd + bed_right * _rng.randf_range(-0.22, 0.22)
						_spawn_grain(st["kind"], spawn_p, v0, vol_each)
			else:
				st["slide"] = maxf(0.0, float(st["slide"]) - step_dt * 0.25)

		# Position & deform dynamic bed mound mesh cleanly inside the walls
		if fill <= 0.01:
			mi.visible = false
		else:
			mi.visible = true
			var slide_shift := float(st["slide"]) * 0.30 * bed_len * (1.0 - fill * 0.55)
			var mound_h := wall_h * (0.24 + 0.90 * pow(fill, 0.65))
			var mound_len := bed_len * (0.94 - float(st["slide"]) * 0.18 * (1.0 - fill))
			var mound_w := bed_w * 0.93
			var bx := Basis(bed_right * mound_w, bed_up * mound_h, bed_back * mound_len)
			var anchor := bed_center + bed_back * (slide_shift * 0.35) + bed_up * 0.025
			mi.global_transform = Transform3D(bx, anchor)

	for ai in dead_actors:
		_slots.erase(ai)

	# 2. Step pouring grains/stones & deposit true cubic volume onto ground piles
	if step_dt > 0.0001 and not _grains.is_empty():
		var i := _grains.size() - 1
		while i >= 0:
			var g: Dictionary = _grains[i]
			var gp: Vector3 = g["pos"]
			var gv: Vector3 = g["vel"]
			gv.y -= 9.81 * step_dt
			gp += gv * step_dt
			g["age"] = float(g["age"]) + step_dt
			g["rot"] = (g["rot"] as Vector3) + (g["rot_v"] as Vector3) * step_dt

			var ground_y: float = sim.get_terrain_height_at(gp.x, gp.z) + _sample_pile_height(gp.x, gp.z)
			if gp.y <= ground_y + 0.03:
				var bounces: int = int(g["bounces"])
				if bounces == 0 and g["kind"] == "gravel" and absf(gv.y) > 1.6:
					gp.y = ground_y + 0.04
					gv.y = absf(gv.y) * _rng.randf_range(0.16, 0.34)
					gv.x = gv.x * 0.58 + _rng.randf_range(-0.75, 0.75)
					gv.z = gv.z * 0.58 + _rng.randf_range(-0.75, 0.75)
					g["bounces"] = 1
					g["pos"] = gp
					g["vel"] = gv
				else:
					_deposit_at(g["kind"], Vector3(gp.x, ground_y, gp.z), float(g["vol"]))
					if g["kind"] == "gravel" and _rng.randf() < 0.36:
						_scatter_pebble(Vector3(gp.x, ground_y, gp.z))
					if _rng.randf() < (0.26 if g["kind"] == "sand" else 0.16):
						_spawn_dust(g["kind"], Vector3(gp.x, ground_y + 0.08, gp.z), gv)
					_grains.remove_at(i)
			elif float(g["age"]) > 4.5:
				_grains.remove_at(i)
			else:
				g["pos"] = gp
				g["vel"] = gv
			i -= 1

	# 3. Step rising dust puffs
	if step_dt > 0.0001 and not _dust.is_empty():
		var j := _dust.size() - 1
		while j >= 0:
			var d: Dictionary = _dust[j]
			d["age"] = float(d["age"]) + step_dt
			if float(d["age"]) >= float(d["life"]):
				_dust.remove_at(j)
			else:
				var dv: Vector3 = d["vel"]
				dv = dv.lerp(Vector3(0.0, 0.42, 0.0), clampf(step_dt * 2.4, 0.0, 1.0))
				d["vel"] = dv
				d["pos"] = (d["pos"] as Vector3) + dv * step_dt
			j -= 1

	# 4. Wheel compaction + directional tire tread tracks (every 2 frames for crisp unbroken tracks!)
	_rut_frame += 1
	if step_dt > 0.0001 and not _piles.is_empty() and (_rut_frame % 2 == 0):
		_compact_piles_under_vehicles()

	# 5. Rebuild dirty ground pile meshes (budget: max 1 pile mesh rebuild per frame -> zero frame-time hitches!)
	var rebuilt := 0
	for p in _piles:
		if bool(p["dirty"]):
			_rebuild_pile_mesh(p)
			p["dirty"] = false
			rebuilt += 1
			if rebuilt >= 1:
				break

	_sync_multimeshes()


func _spawn_grain(kind: String, pos: Vector3, vel: Vector3, vol_m3: float) -> void:
	if _grains.size() >= MAX_GRAINS:
		# Merge evicted grain volume into oldest so total cubic volume stays conserved!
		var evicted: Dictionary = _grains[0]
		_grains.remove_at(0)
		if not _grains.is_empty():
			_grains[0]["vol"] = float(_grains[0]["vol"]) + float(evicted["vol"])
	var is_sand := (kind == "sand")
	var base_sc := _rng.randf_range(0.032, 0.072) if is_sand else _rng.randf_range(0.045, 0.098)
	# Sand clumps stretch slightly along flow direction; gravel stones are angular irregular rock chips
	var sc := (Vector3(base_sc * _rng.randf_range(0.75, 1.25), base_sc * _rng.randf_range(1.15, 1.85), base_sc * _rng.randf_range(0.75, 1.25))
		if is_sand else Vector3(base_sc * _rng.randf_range(0.70, 1.40), base_sc * _rng.randf_range(0.55, 1.05), base_sc * _rng.randf_range(0.75, 1.35)))
	_grains.append({
		"kind": kind,
		"pos": pos,
		"vel": vel,
		"scale": sc,
		"rot": Vector3(_rng.randf_range(0.0, TAU), _rng.randf_range(0.0, TAU), _rng.randf_range(0.0, TAU)),
		"rot_v": Vector3(_rng.randf_range(-11.0, 11.0), _rng.randf_range(-11.0, 11.0), _rng.randf_range(-11.0, 11.0)),
		"vol": maxf(vol_m3, 0.0025),
		"age": 0.0,
		"bounces": 0,
	})


func _scatter_pebble(world_pos: Vector3) -> void:
	if _pebbles.size() >= MAX_PEBBLES:
		_pebbles.remove_at(0)
	var ox := _rng.randf_range(-0.55, 0.55)
	var oz := _rng.randf_range(-0.55, 0.55)
	var px := world_pos.x + ox
	var pz := world_pos.z + oz
	var py: float = sim.get_terrain_height_at(px, pz) + _sample_pile_height(px, pz) + 0.015
	var s := _rng.randf_range(0.038, 0.088)
	var sc := Vector3(s * _rng.randf_range(0.75, 1.45), s * _rng.randf_range(0.45, 0.85), s * _rng.randf_range(0.75, 1.40))
	var b := Basis.from_euler(Vector3(_rng.randf_range(0.0, TAU), _rng.randf_range(0.0, TAU), _rng.randf_range(0.0, TAU))).scaled(sc)
	var shade := _rng.randf_range(0.32, 0.62)
	var tint := Color(shade * _rng.randf_range(0.95, 1.06), shade * _rng.randf_range(0.96, 1.03), shade * _rng.randf_range(0.94, 1.02), 1.0)
	_pebbles.append({"xf": Transform3D(b, Vector3(px, py, pz)), "col": tint})
	_pebbles_dirty = true


func _spawn_dust(kind: String, pos: Vector3, impact_vel: Vector3) -> void:
	if _dust.size() >= MAX_DUST:
		_dust.remove_at(0)
	_dust.append({
		"kind": kind,
		"pos": pos + Vector3(_rng.randf_range(-0.28, 0.28), 0.0, _rng.randf_range(-0.28, 0.28)),
		"vel": Vector3(_rng.randf_range(-0.75, 0.75) + impact_vel.x * 0.14, _rng.randf_range(0.45, 1.25), _rng.randf_range(-0.75, 0.75) + impact_vel.z * 0.14),
		"age": 0.0,
		"life": _rng.randf_range(0.85, 1.75),
		"size": _rng.randf_range(0.30, 0.72),
	})


func _find_or_create_pile(kind: String, world_pos: Vector3) -> Dictionary:
	# Prefer a pile whose safe inner area covers world_pos (allows seamless overlapping windrow ribbons!)
	var best: Dictionary = {}
	var best_d2 := INF
	var inner_lim := PILE_HALF - 0.95
	for p in _piles:
		if p["kind"] == kind:
			var c: Vector3 = p["center"]
			var dx := absf(world_pos.x - c.x)
			var dz := absf(world_pos.z - c.z)
			if dx < inner_lim and dz < inner_lim:
				var d2 := dx * dx + dz * dz
				if d2 < best_d2:
					best_d2 = d2
					best = p
	if not best.is_empty():
		return best
	if _piles.size() >= MAX_PILES:
		var oldest: Dictionary = _piles.pop_front()
		var omi = oldest.get("mesh")
		if is_instance_valid(omi):
			omi.queue_free()
	var mi := MeshInstance3D.new()
	mi.name = "BulkGroundPile_%s_%d" % [kind, _piles.size()]
	mi.material_override = _mat_sand if kind == "sand" else _mat_gravel
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	add_child(mi)
	var n_cells := PILE_GRID * PILE_GRID
	var h := PackedFloat32Array()
	h.resize(n_cells)
	h.fill(0.0)
	var comp := PackedFloat32Array()
	comp.resize(n_cells)
	comp.fill(0.0)
	var tdir := PackedVector2Array()
	tdir.resize(n_cells)
	tdir.fill(Vector2(0.0, 1.0))
	var base_y := PackedFloat32Array()
	base_y.resize(n_cells)
	var cx := world_pos.x
	var cz := world_pos.z
	for gz in range(PILE_GRID):
		for gx in range(PILE_GRID):
			var wx := cx - PILE_HALF + float(gx) * PILE_STEP
			var wz := cz - PILE_HALF + float(gz) * PILE_STEP
			base_y[gz * PILE_GRID + gx] = sim.get_terrain_height_at(wx, wz)
	var pile := {
		"kind": kind,
		"center": Vector3(cx, world_pos.y, cz),
		"heights": h,
		"compact": comp,
		"track_dir": tdir,
		"base_y": base_y,
		"mesh": mi,
		"dirty": true,
		"volume": 0.0,
	}
	_piles.append(pile)
	return pile


func _sample_pile_height(wx: float, wz: float) -> float:
	var best := 0.0
	for p in _piles:
		var c: Vector3 = p["center"]
		var fx := (wx - (c.x - PILE_HALF)) / PILE_STEP
		var fz := (wz - (c.z - PILE_HALF)) / PILE_STEP
		var gx := int(round(fx))
		var gz := int(round(fz))
		if gx >= 0 and gx < PILE_GRID and gz >= 0 and gz < PILE_GRID:
			var h: float = (p["heights"] as PackedFloat32Array)[gz * PILE_GRID + gx]
			if h > best:
				best = h
	return best


func _deposit_at(kind: String, world_pos: Vector3, vol_m3: float) -> void:
	var p := _find_or_create_pile(kind, world_pos)
	var c: Vector3 = p["center"]
	var fx := (world_pos.x - (c.x - PILE_HALF)) / PILE_STEP
	var fz := (world_pos.z - (c.z - PILE_HALF)) / PILE_STEP
	var cx := clampi(int(round(fx)), 1, PILE_GRID - 2)
	var cz := clampi(int(round(fz)), 1, PILE_GRID - 2)
	var hs: PackedFloat32Array = p["heights"]
	var comp: PackedFloat32Array = p["compact"]

	# Volume-conserving height deposition with round 3x3 Gaussian kernel (zero diamond/staircase artifacts!)
	var cell_area := PILE_STEP * PILE_STEP
	var total_dh := clampf(vol_m3 / cell_area, 0.015, 0.14)
	var idx_c := cz * PILE_GRID + cx
	hs[idx_c] = minf(1.45, hs[idx_c] + total_dh * 0.24)
	comp[idx_c] = maxf(0.0, comp[idx_c] - 0.18) # fresh loose material covers old tire tracks
	for off: Vector2i in [Vector2i(-1, 0), Vector2i(1, 0), Vector2i(0, -1), Vector2i(0, 1)]:
		var nx: int = cx + off.x
		var nz: int = cz + off.y
		if nx >= 1 and nx < PILE_GRID - 1 and nz >= 1 and nz < PILE_GRID - 1:
			var nidx := nz * PILE_GRID + nx
			hs[nidx] = minf(1.42, hs[nidx] + total_dh * 0.12)
			comp[nidx] = maxf(0.0, comp[nidx] - 0.10)
	for off: Vector2i in [Vector2i(-1, -1), Vector2i(1, -1), Vector2i(-1, 1), Vector2i(1, 1)]:
		var nx: int = cx + off.x
		var nz: int = cz + off.y
		if nx >= 1 and nx < PILE_GRID - 1 and nz >= 1 and nz < PILE_GRID - 1:
			var nidx := nz * PILE_GRID + nx
			hs[nidx] = minf(1.40, hs[nidx] + total_dh * 0.07)
			comp[nidx] = maxf(0.0, comp[nidx] - 0.06)

	# 2-pass natural angle-of-repose relaxation (flows into realistic smooth cone or spread windrow!)
	var slope := REPOSE_SLOPE_SAND if kind == "sand" else REPOSE_SLOPE_GRAVEL
	var max_diff := slope * PILE_STEP
	var max_diag := max_diff * 1.414
	for _pass in range(2):
		for dz in range(-4, 5):
			for dx in range(-4, 5):
				var gx := cx + dx
				var gz := cz + dz
				if gx < 1 or gx >= PILE_GRID - 1 or gz < 1 or gz >= PILE_GRID - 1:
					continue
				var idx := gz * PILE_GRID + gx
				var h0 := hs[idx]
				if h0 <= 0.015:
					continue
				for off: Vector2i in [Vector2i(-1, 0), Vector2i(1, 0), Vector2i(0, -1), Vector2i(0, 1)]:
					var nidx: int = (gz + off.y) * PILE_GRID + (gx + off.x)
					var diff := h0 - hs[nidx]
					if diff > max_diff:
						var transfer := (diff - max_diff) * 0.32
						hs[idx] -= transfer
						hs[nidx] += transfer
						h0 = hs[idx]
				for off: Vector2i in [Vector2i(-1, -1), Vector2i(1, -1), Vector2i(-1, 1), Vector2i(1, 1)]:
					var nidx: int = (gz + off.y) * PILE_GRID + (gx + off.x)
					var diff := h0 - hs[nidx]
					if diff > max_diag:
						var transfer := (diff - max_diag) * 0.20
						hs[idx] -= transfer
						hs[nidx] += transfer
						h0 = hs[idx]
	p["heights"] = hs
	p["compact"] = comp
	p["volume"] = float(p["volume"]) + vol_m3
	p["dirty"] = true


func _compact_piles_under_vehicles() -> void:
	var n_veh: int = sim.get_vehicle_count()
	for ai in range(n_veh):
		var ws: Array = sim.get_wheel_contacts_for(ai)
		if ws.is_empty():
			continue
		var vpos: Vector3 = sim.get_vehicle_position_for(ai)
		var vfwd: Vector3 = sim.get_vehicle_direction_for(ai)
		var fallback_dir := Vector2(vfwd.x, vfwd.z)
		fallback_dir = fallback_dir.normalized() if fallback_dir.length_squared() > 1e-4 else Vector2(0.0, 1.0)

		for p in _piles:
			var c: Vector3 = p["center"]
			var max_r := PILE_HALF + 4.5
			if vpos.distance_squared_to(c) > max_r * max_r:
				continue
			var hs: PackedFloat32Array = p["heights"]
			var comp: PackedFloat32Array = p["compact"]
			var tdir: PackedVector2Array = p["track_dir"]
			var changed := false

			for wi in range(ws.size()):
				var w = ws[wi]
				var wp_raw = w.get("pos", null)
				if not (wp_raw is Vector3):
					continue
				var wp: Vector3 = wp_raw
				var wkey := "%d_%d" % [ai, int(w.get("wheel_idx", wi))]
				var wdir := fallback_dir
				var wvel_raw = w.get("vel", null)
				if wvel_raw is Vector3:
					var vel2 := Vector2((wvel_raw as Vector3).x, (wvel_raw as Vector3).z)
					if vel2.length_squared() > 0.04:
						wdir = vel2.normalized()
				elif _prev_wheel_pos.has(wkey):
					var prev_p: Vector3 = _prev_wheel_pos[wkey]
					var delta2 := Vector2(wp.x - prev_p.x, wp.z - prev_p.z)
					if delta2.length_squared() > 0.0004:
						wdir = delta2.normalized()
				_prev_wheel_pos[wkey] = wp

				var fx := (wp.x - (c.x - PILE_HALF)) / PILE_STEP
				var fz := (wp.z - (c.z - PILE_HALF)) / PILE_STEP
				var gx0 := int(round(fx))
				var gz0 := int(round(fz))
				if gx0 < 1 or gx0 >= PILE_GRID - 1 or gz0 < 1 or gz0 >= PILE_GRID - 1:
					continue

				# Wheel perpendicular vector for realistic side-berm push (works for cars, tractors & rollers!)
				var wright := Vector2(-wdir.y, wdir.x)
				var w_width := clampf(float(w.get("width", 0.28)), 0.18, 0.90)
				var patch_w := clampf(w_width * 1.15 + 0.14, 0.34, 0.95)
				var stamp_r := maxi(1, int(ceil(patch_w / PILE_STEP)))

				for dz in range(-stamp_r, stamp_r + 1):
					for dx in range(-stamp_r, stamp_r + 1):
						var gx := gx0 + dx
						var gz := gz0 + dz
						if gx < 1 or gx >= PILE_GRID - 1 or gz < 1 or gz >= PILE_GRID - 1:
							continue
						var d_cell := Vector2(float(gx) - fx, float(gz) - fz).length() * PILE_STEP
						if d_cell > patch_w:
							continue
						var idx := gz * PILE_GRID + gx
						if hs[idx] <= 0.025:
							continue
						var falloff := 1.0 - (d_cell / patch_w) * 0.65
						# Compact loose height smoothly (up to ~42% compaction on thick mounds, creating real ruts!)
						var target_floor := maxf(0.03, hs[idx] * 0.58)
						var loose_left := maxf(0.0, hs[idx] - target_floor)
						var push := minf(loose_left, (0.045 if p["kind"] == "sand" else 0.032) * falloff)
						if push > 0.002:
							hs[idx] -= push
							# Displace 35% of pushed volume into side berms left & right of the tire!
							var bx1 := clampi(gx + int(round(wright.x)), 1, PILE_GRID - 2)
							var bz1 := clampi(gz + int(round(wright.y)), 1, PILE_GRID - 2)
							var bx2 := clampi(gx - int(round(wright.x)), 1, PILE_GRID - 2)
							var bz2 := clampi(gz - int(round(wright.y)), 1, PILE_GRID - 2)
							hs[bz1 * PILE_GRID + bx1] += push * 0.18
							hs[bz2 * PILE_GRID + bx2] += push * 0.18
						# Stamp compaction + wheel travel heading for crisp tread ribs in shader
						var new_c := minf(1.0, comp[idx] + 0.55 * falloff)
						if new_c > comp[idx] + 0.01 or push > 0.002:
							comp[idx] = new_c
							tdir[idx] = wdir
							changed = true

			if changed:
				p["heights"] = hs
				p["compact"] = comp
				p["track_dir"] = tdir
				p["dirty"] = true


func _rebuild_pile_mesh(p: Dictionary) -> void:
	var hs: PackedFloat32Array = p["heights"]
	var comp: PackedFloat32Array = p["compact"]
	var tdir: PackedVector2Array = p["track_dir"]
	var by: PackedFloat32Array = p["base_y"]
	var c: Vector3 = p["center"]
	var n_cells := PILE_GRID * PILE_GRID
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var cols := PackedColorArray()
	var idxs := PackedInt32Array()
	verts.resize(n_cells)
	norms.resize(n_cells)
	uvs.resize(n_cells)
	cols.resize(n_cells)

	# Light 3x3 visual smoothing of heights so pile perimeters curve organically into the terrain with zero grid sawtooth
	var hs_vis := PackedFloat32Array()
	hs_vis.resize(n_cells)
	for gz in range(PILE_GRID):
		for gx in range(PILE_GRID):
			var idx := gz * PILE_GRID + gx
			var h0 := hs[idx]
			if gx == 0 or gx == PILE_GRID - 1 or gz == 0 or gz == PILE_GRID - 1:
				hs_vis[idx] = h0
			else:
				var sum_n := (
					hs[idx - 1] + hs[idx + 1] + hs[idx - PILE_GRID] + hs[idx + PILE_GRID]
				) * 0.10 + (
					hs[idx - PILE_GRID - 1] + hs[idx - PILE_GRID + 1] + hs[idx + PILE_GRID - 1] + hs[idx + PILE_GRID + 1]
				) * 0.05
				hs_vis[idx] = h0 * 0.40 + sum_n

	for gz in range(PILE_GRID):
		for gx in range(PILE_GRID):
			var idx := gz * PILE_GRID + gx
			var wx := c.x - PILE_HALF + float(gx) * PILE_STEP
			var wz := c.z - PILE_HALF + float(gz) * PILE_STEP
			var h := hs_vis[idx]
			# Continuous skirt taper below terrain plane so edges intersect ground smoothly without abrupt drops
			var skirt := -0.016 * (1.0 - clampf(h / 0.032, 0.0, 1.0))
			var wy := by[idx] + h + skirt
			verts[idx] = Vector3(wx, wy, wz)
			uvs[idx] = Vector2(wx * 0.5, wz * 0.5)
			var td := tdir[idx]
			var edge_a := clampf(smoothstep(0.006, 0.065, h), 0.0, 1.0)
			cols[idx] = Color(clampf(comp[idx], 0.0, 1.0), td.x * 0.5 + 0.5, td.y * 0.5 + 0.5, edge_a)

	for gz in range(PILE_GRID):
		for gx in range(PILE_GRID):
			var idx := gz * PILE_GRID + gx
			var xl := maxi(gx - 1, 0)
			var xr := mini(gx + 1, PILE_GRID - 1)
			var zd := maxi(gz - 1, 0)
			var zu := mini(gz + 1, PILE_GRID - 1)
			var dx := verts[gz * PILE_GRID + xr] - verts[gz * PILE_GRID + xl]
			var dz := verts[zu * PILE_GRID + gx] - verts[zd * PILE_GRID + gx]
			var n := dz.cross(dx).normalized()
			if n.y < 0.0:
				n = -n
			norms[idx] = n

	for gz in range(PILE_GRID - 1):
		for gx in range(PILE_GRID - 1):
			var i0 := gz * PILE_GRID + gx
			var i1 := i0 + 1
			var i2 := i0 + PILE_GRID
			var i3 := i2 + 1
			var h_max := maxf(maxf(hs_vis[i0], hs_vis[i1]), maxf(hs_vis[i2], hs_vis[i3]))
			if h_max > 0.004:
				idxs.append(i0); idxs.append(i1); idxs.append(i3)
				idxs.append(i0); idxs.append(i3); idxs.append(i2)

	var mi: MeshInstance3D = p["mesh"]
	if idxs.is_empty():
		mi.visible = false
		return
	mi.visible = true
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = norms
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_COLOR] = cols
	arr[Mesh.ARRAY_INDEX] = idxs
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	mi.mesh = am


func _sync_multimeshes() -> void:
	if _mm_sand == null or _mm_gravel == null or _mm_dust == null:
		return
	var s_idx := 0
	var g_idx := 0
	var ms := _mm_sand.multimesh
	var mg := _mm_gravel.multimesh
	for g in _grains:
		var b := Basis.from_euler(g["rot"]).scaled(g["scale"])
		var xf := Transform3D(b, g["pos"])
		if g["kind"] == "sand":
			if s_idx < MAX_GRAINS:
				ms.set_instance_transform(s_idx, xf)
				s_idx += 1
		else:
			if g_idx < MAX_GRAINS:
				mg.set_instance_transform(g_idx, xf)
				g_idx += 1
	ms.visible_instance_count = s_idx
	mg.visible_instance_count = g_idx
	_mm_sand.visible = s_idx > 0
	_mm_gravel.visible = g_idx > 0

	if _pebbles_dirty and _mm_pebbles != null:
		_pebbles_dirty = false
		var mp := _mm_pebbles.multimesh
		var p_cnt := mini(_pebbles.size(), MAX_PEBBLES)
		for k in range(p_cnt):
			var pb: Dictionary = _pebbles[k]
			mp.set_instance_transform(k, pb["xf"])
			mp.set_instance_color(k, pb["col"])
		mp.visible_instance_count = p_cnt
		_mm_pebbles.visible = p_cnt > 0

	var md := _mm_dust.multimesh
	var d_idx := 0
	for d in _dust:
		if d_idx >= MAX_DUST:
			break
		var t := clampf(float(d["age"]) / maxf(float(d["life"]), 0.01), 0.0, 1.0)
		var sc := float(d["size"]) * (0.55 + t * 2.05)
		var alpha := (1.0 - t) * smoothstep(0.0, 0.16, t) * 0.40
		var col := (SAND_DUST_COL if d["kind"] == "sand" else GRAVEL_DUST_COL)
		col.a = alpha
		md.set_instance_transform(d_idx, Transform3D(Basis.IDENTITY.scaled(Vector3(sc, sc * 0.78, sc)), d["pos"]))
		md.set_instance_color(d_idx, col)
		d_idx += 1
	md.visible_instance_count = d_idx
	_mm_dust.visible = d_idx > 0


func _build_rock_mesh() -> ArrayMesh:
	# Faceted irregular angular crushed rock stone (12 verts / 20 flat-shaded faces) — looks like real gravel!
	var phi := (1.0 + sqrt(5.0)) * 0.5
	var raw_v := [
		Vector3(-1, phi, 0), Vector3(1, phi, 0), Vector3(-1, -phi, 0), Vector3(1, -phi, 0),
		Vector3(0, -1, phi), Vector3(0, 1, phi), Vector3(0, -1, -phi), Vector3(0, 1, -phi),
		Vector3(phi, 0, -1), Vector3(phi, 0, 1), Vector3(-phi, 0, -1), Vector3(-phi, 0, 1),
	]
	var scales := [0.92, 1.08, 0.85, 1.12, 0.96, 1.04, 0.88, 1.06, 0.94, 1.10, 0.86, 1.02]
	var pts: Array[Vector3] = []
	for i in range(raw_v.size()):
		pts.append((raw_v[i] as Vector3).normalized() * 0.52 * float(scales[i]))
	var faces := [
		[0, 11, 5], [0, 5, 1], [0, 1, 7], [0, 7, 10], [0, 10, 11],
		[1, 5, 9], [5, 11, 4], [11, 10, 2], [10, 7, 6], [7, 1, 8],
		[3, 9, 4], [3, 4, 2], [3, 2, 6], [3, 6, 8], [3, 8, 9],
		[4, 9, 5], [2, 4, 11], [6, 2, 10], [8, 6, 7], [9, 8, 1],
	]
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	for f in faces:
		var a := pts[f[0]]
		var b := pts[f[1]]
		var c := pts[f[2]]
		var n := (c - a).cross(b - a).normalized()
		if n.dot(a) < 0.0:
			n = -n
		verts.append(a); verts.append(b); verts.append(c)
		norms.append(n); norms.append(n); norms.append(n)
		uvs.append(Vector2(0, 0)); uvs.append(Vector2(1, 0)); uvs.append(Vector2(0.5, 1))
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = norms
	arr[Mesh.ARRAY_TEX_UV] = uvs
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return am


func _ensure_shared_resources() -> void:
	if _mat_sand != null:
		return
	var sand_tex := _generate_sand_textures()
	var grav_tex := _generate_gravel_textures()
	_mat_sand = _make_bulk_shader_mat("sand", sand_tex["albedo"], sand_tex["normal"])
	_mat_gravel = _make_bulk_shader_mat("gravel", grav_tex["albedo"], grav_tex["normal"])

	var sm := SphereMesh.new()
	sm.radius = 0.48
	sm.height = 0.92
	sm.radial_segments = 6
	sm.rings = 3
	_grain_mesh_sand = sm
	_grain_mesh_gravel = _build_rock_mesh()

	_mm_sand = MultiMeshInstance3D.new()
	_mm_sand.name = "BulkSandStream"
	var mms := MultiMesh.new()
	mms.transform_format = MultiMesh.TRANSFORM_3D
	mms.mesh = _grain_mesh_sand
	mms.instance_count = MAX_GRAINS
	mms.visible_instance_count = 0
	_mm_sand.multimesh = mms
	_mm_sand.material_override = _mat_sand
	_mm_sand.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_mm_sand.visible = false
	add_child(_mm_sand)

	_mm_gravel = MultiMeshInstance3D.new()
	_mm_gravel.name = "BulkGravelStream"
	var mmg := MultiMesh.new()
	mmg.transform_format = MultiMesh.TRANSFORM_3D
	mmg.mesh = _grain_mesh_gravel
	mmg.instance_count = MAX_GRAINS
	mmg.visible_instance_count = 0
	_mm_gravel.multimesh = mmg
	_mm_gravel.material_override = _mat_gravel
	_mm_gravel.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_mm_gravel.visible = false
	add_child(_mm_gravel)

	_mat_pebble = StandardMaterial3D.new()
	_mat_pebble.vertex_color_use_as_albedo = true
	_mat_pebble.roughness = 0.90
	_mat_pebble.metallic = 0.0
	_mm_pebbles = MultiMeshInstance3D.new()
	_mm_pebbles.name = "BulkGravelPebbles"
	var mmp := MultiMesh.new()
	mmp.transform_format = MultiMesh.TRANSFORM_3D
	mmp.use_colors = true
	mmp.mesh = _grain_mesh_gravel
	mmp.instance_count = MAX_PEBBLES
	mmp.visible_instance_count = 0
	_mm_pebbles.multimesh = mmp
	_mm_pebbles.material_override = _mat_pebble
	_mm_pebbles.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_mm_pebbles.visible = false
	add_child(_mm_pebbles)

	_mat_dust = StandardMaterial3D.new()
	_mat_dust.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_mat_dust.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_mat_dust.vertex_color_use_as_albedo = true
	_mat_dust.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	_mat_dust.roughness = 1.0
	var dm := SphereMesh.new()
	dm.radius = 0.5
	dm.height = 1.0
	dm.radial_segments = 8
	dm.rings = 4
	_mm_dust = MultiMeshInstance3D.new()
	_mm_dust.name = "BulkDustCloud"
	var mmd := MultiMesh.new()
	mmd.transform_format = MultiMesh.TRANSFORM_3D
	mmd.use_colors = true
	mmd.mesh = dm
	mmd.instance_count = MAX_DUST
	mmd.visible_instance_count = 0
	_mm_dust.multimesh = mmd
	_mm_dust.material_override = _mat_dust
	_mm_dust.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_mm_dust.visible = false
	add_child(_mm_dust)


func _tile_hash(ix: int, iy: int, period: int, seed_v: int) -> float:
	var x := ((ix % period) + period) % period
	var y := ((iy % period) + period) % period
	var h: int = (x * 374761393 + y * 668265263 + seed_v * 1442695041) & 0x7FFFFFFF
	h = ((h ^ (h >> 13)) * 1274126177) & 0x7FFFFFFF
	return float(h & 0xFFFF) / 65535.0


func _tile_noise(u: float, v: float, period: int, seed_v: int) -> float:
	var fu := u * float(period)
	var fv := v * float(period)
	var x0 := int(floor(fu))
	var y0 := int(floor(fv))
	var tx := fu - float(x0)
	var ty := fv - float(y0)
	tx = tx * tx * (3.0 - 2.0 * tx)
	ty = ty * ty * (3.0 - 2.0 * ty)
	var a := _tile_hash(x0, y0, period, seed_v)
	var b := _tile_hash(x0 + 1, y0, period, seed_v)
	var c := _tile_hash(x0, y0 + 1, period, seed_v)
	var d := _tile_hash(x0 + 1, y0 + 1, period, seed_v)
	return lerpf(lerpf(a, b, tx), lerpf(c, d, tx), ty)


func _height_to_normal_img(hbuf: PackedFloat32Array, sz: int, strength: float) -> Image:
	var img := Image.create(sz, sz, false, Image.FORMAT_RGB8)
	for y in range(sz):
		var ym := (y - 1 + sz) % sz
		var yp := (y + 1) % sz
		for x in range(sz):
			var xm := (x - 1 + sz) % sz
			var xp := (x + 1) % sz
			var dx := (hbuf[y * sz + xp] - hbuf[y * sz + xm]) * strength
			var dy := (hbuf[yp * sz + x] - hbuf[ym * sz + x]) * strength
			var n := Vector3(-dx, -dy, 1.0).normalized()
			img.set_pixel(x, y, Color(n.x * 0.5 + 0.5, n.y * 0.5 + 0.5, n.z * 0.5 + 0.5, 1.0))
	return img


func _generate_sand_textures() -> Dictionary:
	# 128x128 seamless quartz quarry sand with wind micro-ripples, fine quartz grains & dark mineral flecks
	const SZ := 128
	var alb := Image.create(SZ, SZ, false, Image.FORMAT_RGB8)
	var hbuf := PackedFloat32Array()
	hbuf.resize(SZ * SZ)
	for y in range(SZ):
		var v := float(y) / float(SZ)
		for x in range(SZ):
			var u := float(x) / float(SZ)
			var macro := _tile_noise(u, v, 6, 11)
			var mid := _tile_noise(u, v, 18, 23)
			var fine := _tile_noise(u, v, 48, 37)
			var grain := _tile_hash(x, y, SZ, 59)
			var sparkle := 1.0 if grain > 0.94 else 0.0
			var dark_speck := 1.0 if grain < 0.08 else 0.0
			# Subtle wind-blown sand ripples
			var ripple := 0.5 + 0.5 * sin((u * 3.0 + v * 0.5 + macro * 0.28) * TAU)
			var h := macro * 0.30 + ripple * 0.24 + mid * 0.18 + fine * 0.16 + grain * 0.12
			hbuf[y * SZ + x] = h
			var base := Color(0.76, 0.64, 0.44).lerp(Color(0.84, 0.74, 0.55), clampf(macro * 0.55 + ripple * 0.25 + mid * 0.20, 0.0, 1.0))
			var col := base * (0.91 + 0.17 * fine)
			col += Color(0.11, 0.10, 0.08) * sparkle
			col -= Color(0.18, 0.15, 0.11) * dark_speck
			alb.set_pixel(x, y, Color(clampf(col.r, 0.05, 0.96), clampf(col.g, 0.05, 0.96), clampf(col.b, 0.05, 0.96)))
	alb.generate_mipmaps()
	var nrm := _height_to_normal_img(hbuf, SZ, 3.2)
	nrm.generate_mipmaps()
	return {"albedo": ImageTexture.create_from_image(alb), "normal": ImageTexture.create_from_image(nrm)}


func _generate_gravel_textures() -> Dictionary:
	# 128x128 seamless Voronoi angular crushed granite/limestone gravel (crisp stone facets + dark crevices!)
	const SZ := 128
	const CELLS := 14
	var alb := Image.create(SZ, SZ, false, Image.FORMAT_RGB8)
	var hbuf := PackedFloat32Array()
	hbuf.resize(SZ * SZ)
	var pts_x := PackedFloat32Array()
	var pts_y := PackedFloat32Array()
	var cell_tone := PackedFloat32Array()
	var cell_warm := PackedFloat32Array()
	pts_x.resize(CELLS * CELLS)
	pts_y.resize(CELLS * CELLS)
	cell_tone.resize(CELLS * CELLS)
	cell_warm.resize(CELLS * CELLS)
	for cy in range(CELLS):
		for cx in range(CELLS):
			var ci := cy * CELLS + cx
			pts_x[ci] = float(cx) + 0.15 + 0.70 * _tile_hash(cx, cy, CELLS, 101)
			pts_y[ci] = float(cy) + 0.15 + 0.70 * _tile_hash(cx, cy, CELLS, 211)
			cell_tone[ci] = _tile_hash(cx, cy, CELLS, 307)
			cell_warm[ci] = _tile_hash(cx, cy, CELLS, 409)

	for y in range(SZ):
		var fy := float(y) / float(SZ) * float(CELLS)
		var iy := int(floor(fy))
		for x in range(SZ):
			var fx := float(x) / float(SZ) * float(CELLS)
			var ix := int(floor(fx))
			var d1 := 99.0
			var d2 := 99.0
			var best_ci := 0
			for oy in range(-1, 2):
				var ny := (iy + oy + CELLS) % CELLS
				for ox in range(-1, 2):
					var nx := (ix + ox + CELLS) % CELLS
					var ci := ny * CELLS + nx
					var px := pts_x[ci] + float(ix + ox - nx)
					var py := pts_y[ci] + float(iy + oy - ny)
					var d := Vector2(fx - px, fy - py).length()
					if d < d1:
						d2 = d1
						d1 = d
						best_ci = ci
					elif d < d2:
						d2 = d
			# Crevice depth between adjacent stones + beveled flat stone top!
			var edge := clampf((d2 - d1) * 2.8, 0.0, 1.0)
			var bevel := smoothstep(0.0, 0.36, edge)
			var micro := _tile_hash(x, y, SZ, 521)
			var h := bevel * (0.68 + 0.24 * cell_tone[best_ci]) + micro * 0.08
			hbuf[y * SZ + x] = h
			# Granite/limestone color palette: light grey, slate, warm beige-grey stone chips, dark shadow gaps
			var tone := lerpf(0.30, 0.62, cell_tone[best_ci])
			var warm := (cell_warm[best_ci] - 0.5) * 0.07
			var r := tone + warm
			var g := tone + warm * 0.45
			var b := tone - warm * 0.55
			var ao := lerpf(0.32, 1.04, bevel) * (0.92 + 0.14 * micro)
			alb.set_pixel(x, y, Color(clampf(r * ao, 0.04, 0.92), clampf(g * ao, 0.04, 0.92), clampf(b * ao, 0.04, 0.92)))
	alb.generate_mipmaps()
	var nrm := _height_to_normal_img(hbuf, SZ, 5.5)
	nrm.generate_mipmaps()
	return {"albedo": ImageTexture.create_from_image(alb), "normal": ImageTexture.create_from_image(nrm)}


func _build_bed_mound_mesh(kind: String) -> ArrayMesh:
	var nx := 11
	var nz := 17
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var cols := PackedColorArray()
	var idxs := PackedInt32Array()
	verts.resize(nx * nz)
	norms.resize(nx * nz)
	uvs.resize(nx * nz)
	cols.resize(nx * nz)

	var is_gravel := (kind == "gravel")
	for iz in range(nz):
		var tz := float(iz) / float(nz - 1)
		var z := tz - 0.5
		var edge_z := sin(tz * PI)
		for ix in range(nx):
			var tx := float(ix) / float(nx - 1)
			var x := tx - 0.5
			var edge_x := sin(tx * PI)
			var crown := pow(edge_x, 0.55) * pow(edge_z, 0.45)
			var base_h := 0.58 if (ix > 0 and ix < nx - 1 and iz > 0 and iz < nz - 1) else 0.02
			var ripple := sin(tx * 17.3 + tz * 11.7) * cos(tz * 19.1 - tx * 13.4) * (0.085 if is_gravel else 0.030)
			var y := maxf(0.0, base_h * 0.55 + crown * 0.88 + ripple * crown)
			if ix == 0 or ix == nx - 1 or iz == 0 or iz == nz - 1:
				y = 0.0
			var idx := iz * nx + ix
			verts[idx] = Vector3(x, y, z)
			uvs[idx] = Vector2(tx * 3.0, tz * 5.0)
			cols[idx] = Color(0.0, 0.5, 1.0, 1.0)

	for iz in range(nz):
		for ix in range(nx):
			var idx := iz * nx + ix
			var xl := maxi(ix - 1, 0)
			var xr := mini(ix + 1, nx - 1)
			var zd := maxi(iz - 1, 0)
			var zu := mini(iz + 1, nz - 1)
			var dx := verts[iz * nx + xr] - verts[iz * nx + xl]
			var dz := verts[zu * nx + ix] - verts[zd * nx + ix]
			var n := dz.cross(dx).normalized()
			if n.y < 0.0:
				n = -n
			norms[idx] = n

	for iz in range(nz - 1):
		for ix in range(nx - 1):
			var i0 := iz * nx + ix
			var i1 := i0 + 1
			var i2 := i0 + nx
			var i3 := i2 + 1
			idxs.append(i0); idxs.append(i1); idxs.append(i3)
			idxs.append(i0); idxs.append(i3); idxs.append(i2)

	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = norms
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_COLOR] = cols
	arr[Mesh.ARRAY_INDEX] = idxs
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return am


func _make_bulk_shader_mat(kind: String, alb_tex: Texture2D, nrm_tex: Texture2D) -> ShaderMaterial:
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode cull_disabled;

uniform sampler2D albedo_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D normal_tex : hint_normal, filter_linear_mipmap, repeat_enable;
uniform float uv_scale = 0.72;
uniform float detail_scale = 2.6;
uniform float base_rough = 0.91;
uniform float normal_depth = 1.0;
uniform float track_darken = 0.28;
uniform float is_gravel = 0.0;

varying vec3 v_wpos;
varying vec4 v_col;

void vertex() {
	v_wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_col = COLOR;
}

void fragment() {
	vec2 uv0 = v_wpos.xz * uv_scale + vec2(v_wpos.y * 0.28);
	vec2 uv1 = v_wpos.xz * detail_scale + vec2(0.37, 0.71);
	vec3 c0 = texture(albedo_tex, uv0).rgb;
	vec3 c1 = texture(albedo_tex, uv1).rgb;
	vec3 col = mix(c0, c0 * (0.62 + 0.76 * c1), 0.55);

	// Directional tire tread / compactor tracks stamped into vertex COLOR (r=compaction, gb=heading)
	float comp = clamp(v_col.r, 0.0, 1.0);
	float tread_rib = 0.0;
	if (comp > 0.02) {
		vec2 td = normalize(v_col.gb * 2.0 - 1.0 + vec2(1e-4, 0.0));
		vec2 tr = vec2(-td.y, td.x);
		float along = dot(v_wpos.xz, td);
		float across = dot(v_wpos.xz, tr);
		// Chevron / tractor-lug tread pattern running along the wheel travel direction
		float chev = sin((along * 26.0 + abs(fract(across * 2.4) - 0.5) * 6.5));
		float groove = smoothstep(-0.15, 0.55, chev);
		float center_rib = smoothstep(0.15, 0.65, sin(across * 36.0) * 0.5 + 0.5);
		tread_rib = mix(groove, groove * 0.72 + center_rib * 0.28, 1.0 - is_gravel);
		float shade = 1.0 - comp * (track_darken * (0.55 + 0.65 * (1.0 - tread_rib)));
		col *= shade;
	}

	vec3 n0 = texture(normal_tex, uv0).rgb;
	vec3 n1 = texture(normal_tex, uv1).rgb;
	vec3 n_mix = normalize(vec3((n0.xy * 2.0 - 1.0) * 0.65 + (n1.xy * 2.0 - 1.0) * 0.45, 1.0));
	// Emboss tread groove slightly into normal map!
	if (comp > 0.05) {
		n_mix.x += (tread_rib - 0.5) * 0.35 * comp;
		n_mix = normalize(n_mix);
	}

	ALBEDO = clamp(col, 0.02, 0.96);
	NORMAL_MAP = n_mix * 0.5 + 0.5;
	NORMAL_MAP_DEPTH = normal_depth * (1.0 - comp * 0.22);
	ROUGHNESS = clamp(base_rough - comp * 0.14, 0.58, 0.98);
	METALLIC = 0.0;
}
"""
	var mat := ShaderMaterial.new()
	mat.shader = sh
	mat.set_shader_parameter("albedo_tex", alb_tex)
	mat.set_shader_parameter("normal_tex", nrm_tex)
	if kind == "sand":
		mat.set_shader_parameter("uv_scale", 0.62)
		mat.set_shader_parameter("detail_scale", 2.85)
		mat.set_shader_parameter("base_rough", 0.91)
		mat.set_shader_parameter("normal_depth", 0.95)
		mat.set_shader_parameter("track_darken", 0.38)
		mat.set_shader_parameter("is_gravel", 0.0)
	else:
		mat.set_shader_parameter("uv_scale", 0.78)
		mat.set_shader_parameter("detail_scale", 2.20)
		mat.set_shader_parameter("base_rough", 0.93)
		mat.set_shader_parameter("normal_depth", 1.35)
		mat.set_shader_parameter("track_darken", 0.30)
		mat.set_shader_parameter("is_gravel", 1.0)
	return mat
