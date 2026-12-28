extends Node
## Ultra-optimized 3-layer bulk cargo dumping system (Sand & Gravel / Щебень) for tipper trailers & dump trucks.
##
## Configured per vehicle via 1 directive in the .truck / .trailer file:
##   ;rixof_bulk_cargo <sand|gravel> <front_l> <front_r> <rear_l> <rear_r> <gate_top> <wall_h> [mass_kg]
##
## Architecture (mobile-friendly, minimal draw calls):
##   1. Dynamic bed cargo mesh (1 MeshInstance3D per loaded actor) anchored to the 4 bed corner nodes,
##      deforming & sliding cleanly as the bed tips and depleting as material pours out.
##   2. GPU-instanced pouring cascade & tumbling stones (1 MultiMeshInstance3D per material kind) +
##      rising dust cloud (1 MultiMeshInstance3D) with analytical gravity & terrain-height collision.
##   3. Persistent terrain-conformed ground mounds / windrows (19x19 height-grid MeshInstance3D with
##      natural ~34 deg angle-of-repose relaxation & subtle tire rutting when driven over).

const MAX_GRAINS := 220
const MAX_DUST := 48
const MAX_PILES := 8
const PILE_GRID := 19
const PILE_HALF := 3.2
const PILE_STEP := (PILE_HALF * 2.0) / float(PILE_GRID - 1)
const REPOSE_SLOPE := 0.66 # tan(~33.5 deg)

const SAND_COLOR_A := Color(0.79, 0.67, 0.45)
const SAND_COLOR_B := Color(0.66, 0.54, 0.34)
const GRAVEL_COLOR_A := Color(0.47, 0.46, 0.44)
const GRAVEL_COLOR_B := Color(0.31, 0.30, 0.29)

var main: Node = null
var sim: Node = null

var _rng := RandomNumberGenerator.new()
var _slots: Dictionary = {}   # actor_idx -> bulk slot state
var _piles: Array = []        # persistent ground mounds
var _grains: Array = []       # active pouring particles
var _dust: Array = []         # active dust puffs

var _mm_sand: MultiMeshInstance3D = null
var _mm_gravel: MultiMeshInstance3D = null
var _mm_dust: MultiMeshInstance3D = null
var _mat_sand: ShaderMaterial = null
var _mat_gravel: ShaderMaterial = null
var _mat_dust: StandardMaterial3D = null
var _grain_mesh_sand: Mesh = null
var _grain_mesh_gravel: Mesh = null
var _rut_frame := 0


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
					"mass_kg": float(parts[8]) if parts.size() >= 9 else 4000.0,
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


func tick(dt: float) -> void:
	if sim == null or (_slots.is_empty() and _grains.is_empty() and _dust.is_empty() and _piles.is_empty()):
		return
	var step_dt := clampf(dt, 0.0, 0.05)

	# 1. Update loaded trailer bed cargo meshes & emit pouring streams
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
		# Re-orthogonalize cleanly
		bed_right = bed_up.cross(bed_back).normalized()

		# Compute trailer velocity at rear lip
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

		# Tailgate openness: closed when gate_top is ~wall_h above rear_mid along bed_up
		var wall_h: float = float(st["wall_h"])
		var gate_h := (p_gate - rear_mid).dot(bed_up)
		var gate_open := clampf(1.0 - (gate_h / maxf(wall_h, 0.2)), 0.0, 1.0)
		st["last_tilt"] = tilt_deg
		st["last_gate"] = gate_open

		var fill: float = float(st["fill"])
		var pour_rate := 0.0
		var side_spill := 0.0
		if step_dt > 0.0001 and fill > 0.0:
			if tilt_deg > 13.0 and gate_open > 0.18:
				var tilt_f := smoothstep(13.0, 44.0, tilt_deg)
				var gate_f := smoothstep(0.18, 0.72, gate_open)
				pour_rate = (0.09 + 0.17 * tilt_f) * gate_f
			elif tilt_deg > 35.0:
				# High tilt spills slightly over a closed rear gate
				pour_rate = smoothstep(35.0, 52.0, tilt_deg) * 0.07
			if side_deg > 42.0:
				side_spill = smoothstep(42.0, 75.0, side_deg) * 0.22

			var total_rate := maxf(pour_rate, side_spill)
			if total_rate > 0.001:
				var drained := minf(fill, total_rate * step_dt)
				fill = maxf(0.0, fill - drained)
				st["fill"] = fill
				st["slide"] = minf(1.0, float(st["slide"]) + step_dt * (0.45 + total_rate * 1.8))

				# Spawn pouring grains/stones from rear lip (or tipped side)
				var rate_scale := clampf(total_rate * 4.5, 0.25, 1.6)
				st["pour_accum"] = float(st["pour_accum"]) + step_dt * (68.0 if st["kind"] == "sand" else 48.0) * rate_scale
				var emit_n := mini(int(st["pour_accum"]), 10)
				st["pour_accum"] = float(st["pour_accum"]) - float(emit_n)
				for _e in range(emit_n):
					if side_spill > pour_rate:
						var side_dir := bed_right if bed_right.y < 0.0 else -bed_right
						var spawn_p := bed_center + side_dir * (bed_w * 0.45) + bed_back * _rng.randf_range(-bed_len * 0.40, bed_len * 0.40) + bed_up * (wall_h * 0.45)
						var v0 := rear_vel * 0.5 + side_dir * _rng.randf_range(0.8, 2.2) + Vector3(0.0, -0.5, 0.0)
						_spawn_grain(st["kind"], spawn_p, v0, drained / maxf(float(emit_n), 1.0))
					else:
						var lat := _rng.randf_range(-bed_w * 0.41, bed_w * 0.41)
						var h_off := _rng.randf_range(0.06, maxf(0.12, wall_h * 0.55 * fill))
						var spawn_p := rear_mid + bed_right * lat + bed_up * h_off - bed_back * 0.06
						var slide_spd := _rng.randf_range(1.1, 2.6) * (0.65 + 0.65 * smoothstep(14.0, 45.0, tilt_deg))
						var v0 := rear_vel * 0.45 + bed_back * slide_spd + bed_right * _rng.randf_range(-0.32, 0.32)
						_spawn_grain(st["kind"], spawn_p, v0, drained / maxf(float(emit_n), 1.0))
			else:
				st["slide"] = maxf(0.0, float(st["slide"]) - step_dt * 0.25)

		# Position & deform dynamic bed mound mesh cleanly inside the walls
		if fill <= 0.01:
			mi.visible = false
		else:
			mi.visible = true
			var slide_shift := float(st["slide"]) * 0.28 * bed_len * (1.0 - fill * 0.55)
			var mound_h := wall_h * (0.28 + 0.88 * pow(fill, 0.68))
			var mound_len := bed_len * (0.94 - float(st["slide"]) * 0.16 * (1.0 - fill))
			var mound_w := bed_w * 0.93
			var bx := Basis(bed_right * mound_w, bed_up * mound_h, bed_back * mound_len)
			var anchor := bed_center + bed_back * (slide_shift * 0.35) + bed_up * 0.025
			mi.global_transform = Transform3D(bx, anchor)

	for ai in dead_actors:
		_slots.erase(ai)

	# 2. Step pouring particles & deposit into ground mounds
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
			if gp.y <= ground_y + 0.04:
				var bounces: int = int(g["bounces"])
				if bounces == 0 and g["kind"] == "gravel" and absf(gv.y) > 1.8:
					gp.y = ground_y + 0.05
					gv.y = absf(gv.y) * _rng.randf_range(0.18, 0.34)
					gv.x = gv.x * 0.62 + _rng.randf_range(-0.65, 0.65)
					gv.z = gv.z * 0.62 + _rng.randf_range(-0.65, 0.65)
					g["bounces"] = 1
					g["pos"] = gp
					g["vel"] = gv
				else:
					_deposit_at(g["kind"], Vector3(gp.x, ground_y, gp.z), float(g["vol"]))
					if _rng.randf() < (0.28 if g["kind"] == "sand" else 0.18):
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
				dv = dv.lerp(Vector3(0.0, 0.45, 0.0), clampf(step_dt * 2.5, 0.0, 1.0))
				d["vel"] = dv
				d["pos"] = (d["pos"] as Vector3) + dv * step_dt
			j -= 1

	# 4. Subtle tire rutting when vehicles drive through dumped piles (throttled every 6 frames)
	_rut_frame += 1
	if step_dt > 0.0001 and not _piles.is_empty() and (_rut_frame % 6 == 0):
		_depress_piles_under_vehicles()

	# 5. Rebuild dirty ground pile meshes (at most 1-2 per frame)
	for p in _piles:
		if bool(p["dirty"]):
			_rebuild_pile_mesh(p)
			p["dirty"] = false

	_sync_multimeshes()


func _spawn_grain(kind: String, pos: Vector3, vel: Vector3, vol_share: float) -> void:
	if _grains.size() >= MAX_GRAINS:
		_grains.remove_at(0)
	var base_sc := _rng.randf_range(0.045, 0.095) if kind == "sand" else _rng.randf_range(0.055, 0.115)
	_grains.append({
		"kind": kind,
		"pos": pos,
		"vel": vel,
		"scale": Vector3(base_sc * _rng.randf_range(0.85, 1.25), base_sc * _rng.randf_range(0.75, 1.15), base_sc * _rng.randf_range(0.85, 1.25)),
		"rot": Vector3(_rng.randf_range(0.0, TAU), _rng.randf_range(0.0, TAU), _rng.randf_range(0.0, TAU)),
		"rot_v": Vector3(_rng.randf_range(-9.0, 9.0), _rng.randf_range(-9.0, 9.0), _rng.randf_range(-9.0, 9.0)),
		"vol": maxf(vol_share, 0.0022),
		"age": 0.0,
		"bounces": 0,
	})


func _spawn_dust(kind: String, pos: Vector3, impact_vel: Vector3) -> void:
	if _dust.size() >= MAX_DUST:
		_dust.remove_at(0)
	_dust.append({
		"kind": kind,
		"pos": pos + Vector3(_rng.randf_range(-0.22, 0.22), 0.0, _rng.randf_range(-0.22, 0.22)),
		"vel": Vector3(_rng.randf_range(-0.7, 0.7) + impact_vel.x * 0.15, _rng.randf_range(0.55, 1.35), _rng.randf_range(-0.7, 0.7) + impact_vel.z * 0.15),
		"age": 0.0,
		"life": _rng.randf_range(0.85, 1.65),
		"size": _rng.randf_range(0.32, 0.72),
	})


func _find_or_create_pile(kind: String, world_pos: Vector3) -> Dictionary:
	for p in _piles:
		if p["kind"] == kind:
			var c: Vector3 = p["center"]
			if absf(world_pos.x - c.x) < (PILE_HALF - 0.65) and absf(world_pos.z - c.z) < (PILE_HALF - 0.65):
				return p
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
	var h := PackedFloat32Array()
	h.resize(PILE_GRID * PILE_GRID)
	h.fill(0.0)
	var base_y := PackedFloat32Array()
	base_y.resize(PILE_GRID * PILE_GRID)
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


func _deposit_at(kind: String, world_pos: Vector3, vol: float) -> void:
	var p := _find_or_create_pile(kind, world_pos)
	var c: Vector3 = p["center"]
	var fx := (world_pos.x - (c.x - PILE_HALF)) / PILE_STEP
	var fz := (world_pos.z - (c.z - PILE_HALF)) / PILE_STEP
	var cx := clampi(int(round(fx)), 1, PILE_GRID - 2)
	var cz := clampi(int(round(fz)), 1, PILE_GRID - 2)
	var hs: PackedFloat32Array = p["heights"]
	var add_h := clampf(vol * 14.5, 0.012, 0.065)
	hs[cz * PILE_GRID + cx] = minf(1.15, hs[cz * PILE_GRID + cx] + add_h * 0.56)
	# Spread softly to 4 immediate neighbors
	for off: Vector2i in [Vector2i(-1, 0), Vector2i(1, 0), Vector2i(0, -1), Vector2i(0, 1)]:
		var nx: int = cx + off.x
		var nz: int = cz + off.y
		if nx >= 1 and nx < PILE_GRID - 1 and nz >= 1 and nz < PILE_GRID - 1:
			hs[nz * PILE_GRID + nx] = minf(1.10, hs[nz * PILE_GRID + nx] + add_h * 0.11)
	# Local angle-of-repose relaxation around deposition point
	var max_diff := REPOSE_SLOPE * PILE_STEP
	for dz in range(-2, 3):
		for dx in range(-2, 3):
			var gx := cx + dx
			var gz := cz + dz
			if gx < 1 or gx >= PILE_GRID - 1 or gz < 1 or gz >= PILE_GRID - 1:
				continue
			var idx := gz * PILE_GRID + gx
			var h0 := hs[idx]
			if h0 <= 0.02:
				continue
			for off: Vector2i in [Vector2i(-1, 0), Vector2i(1, 0), Vector2i(0, -1), Vector2i(0, 1)]:
				var nidx: int = (gz + off.y) * PILE_GRID + (gx + off.x)
				var diff := h0 - hs[nidx]
				if diff > max_diff:
					var transfer := (diff - max_diff) * 0.35
					hs[idx] -= transfer
					hs[nidx] += transfer
					h0 = hs[idx]
	p["heights"] = hs
	p["volume"] = float(p["volume"]) + vol
	p["dirty"] = true


func _depress_piles_under_vehicles() -> void:
	var n_veh: int = sim.get_vehicle_count()
	for ai in range(n_veh):
		var ws: Array = sim.get_wheel_states_for(ai)
		if ws.is_empty():
			continue
		var vpos: Vector3 = sim.get_vehicle_position_for(ai)
		for p in _piles:
			var c: Vector3 = p["center"]
			if vpos.distance_squared_to(c) > 64.0:
				continue
			var hs: PackedFloat32Array = p["heights"]
			var changed := false
			for w in ws:
				var wp = w.get("pos", null)
				if not (wp is Vector3):
					continue
				var gx := int(round((wp.x - (c.x - PILE_HALF)) / PILE_STEP))
				var gz := int(round((wp.z - (c.z - PILE_HALF)) / PILE_STEP))
				if gx >= 1 and gx < PILE_GRID - 1 and gz >= 1 and gz < PILE_GRID - 1:
					var idx := gz * PILE_GRID + gx
					if hs[idx] > 0.08:
						var push := minf(hs[idx] - 0.04, 0.045)
						hs[idx] -= push
						# Tiny side berm displacement
						hs[idx - 1] += push * 0.25
						hs[idx + 1] += push * 0.25
						changed = true
			if changed:
				p["heights"] = hs
				p["dirty"] = true


func _rebuild_pile_mesh(p: Dictionary) -> void:
	var hs: PackedFloat32Array = p["heights"]
	var by: PackedFloat32Array = p["base_y"]
	var c: Vector3 = p["center"]
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var idxs := PackedInt32Array()
	verts.resize(PILE_GRID * PILE_GRID)
	norms.resize(PILE_GRID * PILE_GRID)
	uvs.resize(PILE_GRID * PILE_GRID)

	for gz in range(PILE_GRID):
		for gx in range(PILE_GRID):
			var idx := gz * PILE_GRID + gx
			var wx := c.x - PILE_HALF + float(gx) * PILE_STEP
			var wz := c.z - PILE_HALF + float(gz) * PILE_STEP
			var h := hs[idx]
			# Smooth feather into ground: vertices with near-zero height tuck cleanly just under terrain
			var wy := by[idx] + (h if h > 0.004 else -0.018)
			verts[idx] = Vector3(wx, wy, wz)
			uvs[idx] = Vector2(float(gx) * 0.35, float(gz) * 0.35)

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
			# Emit quads where the cell center actually rises above ground (avoids jagged single-corner spikes)
			var h_avg := (hs[i0] + hs[i1] + hs[i2] + hs[i3]) * 0.25
			if h_avg > 0.012:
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

	var md := _mm_dust.multimesh
	var d_idx := 0
	for d in _dust:
		if d_idx >= MAX_DUST:
			break
		var t := clampf(float(d["age"]) / maxf(float(d["life"]), 0.01), 0.0, 1.0)
		var sc := float(d["size"]) * (0.55 + t * 1.95)
		var alpha := (1.0 - t) * smoothstep(0.0, 0.16, t) * 0.42
		var col := (SAND_COLOR_A if d["kind"] == "sand" else GRAVEL_COLOR_A)
		col.a = alpha
		md.set_instance_transform(d_idx, Transform3D(Basis.IDENTITY.scaled(Vector3(sc, sc * 0.8, sc)), d["pos"]))
		md.set_instance_color(d_idx, col)
		d_idx += 1
	md.visible_instance_count = d_idx
	_mm_dust.visible = d_idx > 0


func _ensure_shared_resources() -> void:
	if _mat_sand != null:
		return
	_mat_sand = _make_bulk_shader_mat("sand")
	_mat_gravel = _make_bulk_shader_mat("gravel")

	var sm := SphereMesh.new()
	sm.radius = 0.5
	sm.height = 0.85
	sm.radial_segments = 6
	sm.rings = 3
	_grain_mesh_sand = sm

	var gm := SphereMesh.new()
	gm.radius = 0.5
	gm.height = 0.82
	gm.radial_segments = 5
	gm.rings = 2
	_grain_mesh_gravel = gm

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


func _build_bed_mound_mesh(kind: String) -> ArrayMesh:
	var nx := 9
	var nz := 15
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var idxs := PackedInt32Array()
	verts.resize(nx * nz)
	norms.resize(nx * nz)
	uvs.resize(nx * nz)

	var is_gravel := (kind == "gravel")
	for iz in range(nz):
		var tz := float(iz) / float(nz - 1) # 0..1 front..rear
		var z := tz - 0.5
		var edge_z := sin(tz * PI)
		for ix in range(nx):
			var tx := float(ix) / float(nx - 1) # 0..1 left..right
			var x := tx - 0.5
			var edge_x := sin(tx * PI)
			# Natural heaped bulk profile: flat contact along walls, crowned ridge down the center
			var crown := pow(edge_x, 0.55) * pow(edge_z, 0.45)
			var base_h := 0.55 if (ix > 0 and ix < nx - 1 and iz > 0 and iz < nz - 1) else 0.02
			var ripple := sin(tx * 17.3 + tz * 11.7) * cos(tz * 19.1 - tx * 13.4) * (0.075 if is_gravel else 0.032)
			var y := maxf(0.0, base_h * 0.55 + crown * 0.85 + ripple * crown)
			if ix == 0 or ix == nx - 1 or iz == 0 or iz == nz - 1:
				y = 0.0
			var idx := iz * nx + ix
			verts[idx] = Vector3(x, y, z)
			uvs[idx] = Vector2(tx * 3.0, tz * 5.0)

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
	arr[Mesh.ARRAY_INDEX] = idxs
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return am


func _make_bulk_shader_mat(kind: String) -> ShaderMaterial:
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode cull_disabled;

uniform vec3 col_a : source_color = vec3(0.79, 0.67, 0.45);
uniform vec3 col_b : source_color = vec3(0.60, 0.48, 0.30);
uniform float grain_scale = 38.0;
uniform float stone_contrast = 0.22;
uniform float base_rough = 0.92;

varying vec3 v_wpos;

float hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	float a = hash21(i);
	float b = hash21(i + vec2(1.0, 0.0));
	float c = hash21(i + vec2(0.0, 1.0));
	float d = hash21(i + vec2(1.0, 1.0));
	return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

void vertex() {
	v_wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 p = v_wpos.xz * grain_scale + vec2(v_wpos.y * grain_scale * 0.55);
	float n1 = vnoise(p);
	float n2 = vnoise(p * 2.9 + 7.1);
	float n3 = vnoise(p * 0.42 + 1.9);
	float pebbles = vnoise(p * 1.15 + 3.7);
	float mix_f = clamp(n1 * 0.44 + n2 * 0.34 + n3 * 0.22, 0.0, 1.0);
	float flecks = step(0.76, n2) * stone_contrast;
	float dark_pit = smoothstep(0.32, 0.06, pebbles) * stone_contrast * 0.55;
	ALBEDO = clamp(mix(col_b, col_a, mix_f) + vec3(flecks * 0.32) - vec3(dark_pit), 0.02, 0.96);
	ROUGHNESS = clamp(base_rough - flecks * 0.30, 0.58, 0.98);
	METALLIC = 0.0;
}
"""
	var m := ShaderMaterial.new()
	m.shader = sh
	if kind == "sand":
		m.set_shader_parameter("col_a", SAND_COLOR_A)
		m.set_shader_parameter("col_b", SAND_COLOR_B)
		m.set_shader_parameter("grain_scale", 36.0)
		m.set_shader_parameter("stone_contrast", 0.20)
		m.set_shader_parameter("base_rough", 0.93)
	else:
		m.set_shader_parameter("col_a", GRAVEL_COLOR_A)
		m.set_shader_parameter("col_b", GRAVEL_COLOR_B)
		m.set_shader_parameter("grain_scale", 14.0)
		m.set_shader_parameter("stone_contrast", 0.42)
		m.set_shader_parameter("base_rough", 0.88)
	return m
