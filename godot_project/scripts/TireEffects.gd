extends Node3D

# Tracks are pooled GPU instances. Smoke and dust each share one billboard batch.

const SMOKE_QUALITY_NAMES := ["OFF", "LOW", "MEDIUM", "HIGH", "ULTRA"]
const SMOKE_ULTRA := 4
const BLAST_SMOKE_MIN := 24
const EXHAUST_TIPS := 4
const OIL_SMOKE := Color(0.35, 0.47, 0.65)
const EXHAUST_STEAM := Color(0.94, 0.96, 1.0)
const PETROL_VAPOR := Color(0.76, 0.78, 0.82)
const SKID_MAX_BY_Q := [0, 160, 360, 720]
const SKID_LIFE_BY_Q := [0.0, 12.0, 24.0, 45.0]
# Up to ~206 tyre puffs at 116/s with a mean lifetime of 1.775 s, plus exhaust.
const SMOKE_MAX_BY_Q := [0, 32, 72, 140, 256]
const SMOKE_RATE_BY_Q := [0.0, 12.0, 24.0, 42.0, 116.0]
const PUDDLE_MAX_BY_Q := [0, 48, 96, 220]
const COOLANT_MAX_BY_Q := [0, 28, 60, 108]
const COOLANT_CULL_DIST_BY_Q := [0.0, 32.0, 48.0, 68.0]
const DEBRIS_MAX_BY_Q := [0, 48, 96, 160]
const TRACK_LIFETIME_OPTIONS := [30.0, 60.0, 180.0, 0.0] # 0.0 = INFINITE (never fade!)
const TRACK_LIFETIME_LABELS := ["30s", "60s", "3m", "INF"]

var skid_quality: int = 2
var smoke_quality: int = 2
var _aux_quality: int = 2 # Dust, coolant, exhaust and debris stay at HIGH on Ultra.
var _road_sources: Array[Dictionary] = []
var _road_acc := 0.0
var _road_next := 0
var tracks_lifetime_idx: int = 1 # default 60s (user can switch up to INF!)

const TREAD_TEXTURES := {
	"loose_light": "Box1", "loose_medium": "Box2", "loose_heavy": "Box3",
	"road_light": "BoxA1", "road_medium": "BoxA2", "road_heavy": "BoxA3",
}
var _tracks: MultiMesh
var _tracks_inst: MultiMeshInstance3D
var _track_material := ShaderMaterial.new()
var _track_time := 0.0
var _track_write := 0
var _track_count := 0
var _expires := PackedFloat64Array()
var _wheel_prev_pts := {}
var _particles: Array[MultiMesh] = []
var _particle_insts: Array[MultiMeshInstance3D] = []
var _puffs: Array = []
var _smoke_spawn_acc := 0.0
var _exhaust_acc := 0.0
var _oil_tint := OIL_SMOKE
var _steam_acc := 0.0
var _brake_fx_acc := 0.0
var _cparticle_acc := {} # "actor:emitter" -> fractional puffs owed
var _spark_batch: MultiMesh
var _spark_inst: MultiMeshInstance3D
var _sparks: Array = []
const MAX_SPARKS := 96
var _debris_batch: MultiMesh
var _debris_inst: MultiMeshInstance3D
var _debris: Array = []
var _debris_write := 0
var _actor_paint_colors := {} # actor_idx -> Color (sampled from vehicle albedo or Configurator paint!)
var _puddle_batch: MultiMesh
var _puddle_inst: MultiMeshInstance3D
var _puddle_material := ShaderMaterial.new()
var _puddle_write := 0
var _puddle_count := 0
var _puddle_active_by_key := {}
var _fluid_acc := 0.0
var _clod_batch: MultiMesh
var _clod_inst: MultiMeshInstance3D
var _clods: Array = []
var _clod_acc := {}       # "actor:wheel" -> fractional clods owed
const CLOD_MAX_BY_Q: Array = [0, 70, 150, 240, 240]
const CLOD_DRAG := 0.35    # 1/s
const CLOD_LIFE := 2.5     # s
const CLOD_TRIES := 3      # ways to throw each
var _coolant_batch: MultiMesh
var _coolant_inst: MultiMeshInstance3D
var mud_near := false      # the map has soft mud
var pool := Callable()     # MudField.water_over() of a map with water standing in the mud
var spray := WaterSpray.new()
var _coolant_drops: Array = []
var _coolant_acc_by_actor := {}
var _flame_batch: MultiMesh
var _flame_inst: MultiMeshInstance3D
var _flames: Array = []
var _burst: Dictionary = {}
var _emitting_burst := false
const MAX_FLAMES := 96
var _fire_acc := 0.0
var _fire_light: OmniLight3D = null
var _blast_flash_timer := 0.0
var log: ReplayEffects = null       # what the replay shows later; only the live effects write it
var _quiet := false                 # move the particles, do not draw them
var _played := -1.0                 # play(): up to here
var _next := [0, 0, 0, 0]           # play(): next event, skid mark, puddle, splinter
var _fire := {"int": 0.0, "pos": Vector3.ZERO, "age": 1.0}
var _blast_flash_pos := Vector3.ZERO

func _make_batch(label: String, material: Material, with_custom: bool) -> Dictionary:
	var batch := MultiMesh.new()
	batch.transform_format = MultiMesh.TRANSFORM_3D
	batch.use_colors = true
	batch.use_custom_data = with_custom
	batch.mesh = QuadMesh.new()
	var inst := MultiMeshInstance3D.new()
	inst.name = label
	inst.multimesh = batch
	inst.material_override = material
	inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	inst.extra_cull_margin = 4.0
	inst.layers = 4 # Minor FX layer: visible to main camera (1|2|4), excluded from ReflectionProbe (layer 1)!
	inst.visible = false
	add_child(inst)
	return {"batch": batch, "inst": inst}

func _ready() -> void:
	# MultiMesh COLOR is passed through to the unshaded puff shader.
	if RenderingServer.get_current_rendering_method() != "gl_compatibility":
		_oil_tint = OIL_SMOKE.srgb_to_linear()
	_track_material.shader = preload("res://assets/effects/skidmarks.gdshader")
	for key in TREAD_TEXTURES:
		_track_material.set_shader_parameter(key, load("res://assets/effects/%s.png" % TREAD_TEXTURES[key]))
	var tr_res := _make_batch("Skidmarks", _track_material, true)
	_tracks = tr_res["batch"]
	_tracks_inst = tr_res["inst"]
	for label in ["smoke", "dust"]:
		var mat := ShaderMaterial.new()
		mat.shader = preload("res://assets/effects/puff.gdshader")
		mat.set_shader_parameter("albedo", load("res://assets/effects/%s.png" % label))
		var pr_res := _make_batch(label, mat, false)
		_particles.append(pr_res["batch"])
		_particle_insts.append(pr_res["inst"])

	# Authentic Rigs of Rods crash sparks GPU MultiMesh (tracks/SparkMat: flaretrail.png + additive blend, 1 draw call!)
	var sp_mat := StandardMaterial3D.new()
	sp_mat.albedo_texture = load("res://assets/effects/flaretrail.png")
	sp_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	sp_mat.vertex_color_use_as_albedo = true
	sp_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	sp_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	sp_mat.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	sp_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	var sp_res := _make_batch("CrashSparks", sp_mat, false)
	_spark_batch = sp_res["batch"]
	_spark_inst = sp_res["inst"]
	_spark_batch.instance_count = MAX_SPARKS
	_spark_batch.visible_instance_count = 0

	# GPU-batched 3D crash debris (thin jagged paint chips, muted tempered glass crumbs & matte dark trim flakes — 1 draw call!)
	var db_mat := StandardMaterial3D.new()
	db_mat.vertex_color_use_as_albedo = true
	db_mat.roughness = 0.48
	db_mat.metallic = 0.14
	db_mat.metallic_specular = 0.45
	db_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	var db_res := _make_batch("CrashDebris", db_mat, false)
	_debris_batch = db_res["batch"]
	_debris_inst = db_res["inst"]
	_debris_batch.mesh = _build_debris_shard_mesh()
	_debris_batch.instance_count = DEBRIS_MAX_BY_Q[_aux_quality]
	_debris_batch.visible_instance_count = 0

	# Ground-vehicle fluid puddles (Engine Oil / Radiator Coolant / Fuel) — 1 GPU draw call!
	_puddle_material.shader = preload("res://assets/effects/fluid_puddle.gdshader")
	var pd_res := _make_batch("FluidPuddles", _puddle_material, true)
	_puddle_batch = pd_res["batch"]
	_puddle_inst = pd_res["inst"]
	var pq := PlaneMesh.new()
	pq.size = Vector2(1.0, 1.0)
	_puddle_batch.mesh = pq

	# Mud thrown by the wheels
	var md_mat := ShaderMaterial.new()
	md_mat.shader = preload("res://assets/effects/clod.gdshader")
	var md_res := _make_batch("MudClods", md_mat, false)
	_clod_batch = md_res["batch"]
	_clod_inst = md_res["inst"]
	var lump := SphereMesh.new()
	lump.radius = 0.5
	lump.height = 0.8
	lump.radial_segments = 5
	lump.rings = 2
	_clod_batch.mesh = lump
	_clod_batch.instance_count = 240
	_clod_batch.visible_instance_count = 0

	# Radiator coolant leak jet & droplets (pooled GPU MultiMesh, 1 draw call, distance-culled!)
	var cl_mat := ShaderMaterial.new()
	cl_mat.shader = preload("res://assets/effects/coolant_drop.gdshader")
	var cl_res := _make_batch("CoolantStream", cl_mat, true)
	_coolant_batch = cl_res["batch"]
	_coolant_inst = cl_res["inst"]

	# Vehicle fire & explosion flames (procedural licking fire shader, 1 pooled GPU MultiMesh draw call!)
	var fl_mat := ShaderMaterial.new()
	fl_mat.shader = preload("res://assets/effects/fire_flame.gdshader")
	var fl_res := _make_batch("VehicleFlames", fl_mat, true)
	_flame_batch = fl_res["batch"]
	_flame_inst = fl_res["inst"]
	_flame_batch.instance_count = MAX_FLAMES
	_flame_batch.visible_instance_count = 0

	add_child(spray)

	_fire_light = OmniLight3D.new()
	_fire_light.name = "VehicleFireLight"
	_fire_light.light_color = Color(1.0, 0.52, 0.14)
	_fire_light.light_energy = 0.0
	_fire_light.omni_range = 10.0
	_fire_light.shadow_enabled = false
	_fire_light.visible = false
	add_child(_fire_light)

	set_skid_quality(skid_quality)
	set_smoke_quality(smoke_quality)
	set_tracks_lifetime_idx(tracks_lifetime_idx)

func set_tracks_lifetime_idx(idx: int) -> void:
	tracks_lifetime_idx = clampi(idx, 0, TRACK_LIFETIME_OPTIONS.size() - 1)
	var life: float = TRACK_LIFETIME_OPTIONS[tracks_lifetime_idx]
	_track_material.set_shader_parameter("lifetime", life)
	_puddle_material.set_shader_parameter("lifetime", life)

func set_skid_quality(q: int) -> void:
	skid_quality = clampi(q, 0, 3)
	if not _tracks or _tracks.instance_count == SKID_MAX_BY_Q[skid_quality]:
		return
	_tracks.instance_count = SKID_MAX_BY_Q[skid_quality]
	_tracks.visible_instance_count = 0
	if _tracks_inst: _tracks_inst.visible = false
	var life: float = TRACK_LIFETIME_OPTIONS[tracks_lifetime_idx]
	_track_material.set_shader_parameter("lifetime", life)
	_expires.resize(_tracks.instance_count)
	_track_count = 0
	_track_write = 0
	_wheel_prev_pts.clear()
	if _puddle_batch:
		var pcap: int = PUDDLE_MAX_BY_Q[skid_quality]
		_puddle_batch.instance_count = pcap
		_puddle_batch.visible_instance_count = 0
		if _puddle_inst: _puddle_inst.visible = false
		_puddle_material.set_shader_parameter("lifetime", life)
		_puddle_write = 0
		_puddle_count = 0
		_puddle_active_by_key.clear()

func set_smoke_quality(q: int) -> void:
	smoke_quality = clampi(q, 0, SMOKE_ULTRA)
	_aux_quality = mini(smoke_quality, 3)
	spray.set_quality(smoke_quality)
	_road_acc = 0.0
	_road_next = 0
	_exhaust_acc = 0.0
	_smoke_spawn_acc = 0.0
	var cap: int = SMOKE_MAX_BY_Q[smoke_quality]
	if _puffs.size() > cap: _puffs.resize(cap)
	for bi in range(_particles.size()):
		var batch := _particles[bi]
		# Explosion bursts and replay use the same batch even with tyre smoke off.
		var slots := maxi(BLAST_SMOKE_MIN, cap) if bi == 0 else cap
		if bi == 0 and cap > 0:
			slots += EXHAUST_TIPS * 3 # short jets, separate from the travelling puff budget
		if batch.instance_count != slots:
			batch.instance_count = slots
			batch.visible_instance_count = 0
			if bi < _particle_insts.size() and _particle_insts[bi]:
				_particle_insts[bi].visible = false
	if _coolant_batch:
		var cl_cap: int = COOLANT_MAX_BY_Q[_aux_quality]
		if _coolant_drops.size() > cl_cap:
			_coolant_drops.resize(cl_cap)
		if _coolant_batch.instance_count != cl_cap:
			_coolant_batch.instance_count = cl_cap
			_coolant_batch.visible_instance_count = 0
			if _coolant_inst:
				_coolant_inst.visible = false
	if _debris_batch:
		var db_cap: int = DEBRIS_MAX_BY_Q[_aux_quality]
		if _debris.size() > db_cap:
			_debris.resize(db_cap)
			_debris_write = 0
		if _debris_batch.instance_count != db_cap:
			_debris_batch.instance_count = db_cap
			_debris_batch.visible_instance_count = 0
			if _debris_inst:
				_debris_inst.visible = false

func set_actor_paint_color(actor_idx: int, col: Color) -> void:
	_actor_paint_colors[actor_idx] = Color(col.r, col.g, col.b, 1.0)

func get_active_debris_count() -> int:
	return _debris.size()

func clear_all() -> void:
	if log != null:
		log.clear()
	_track_count = 0
	_track_write = 0
	_track_time = 0
	_wheel_prev_pts.clear()
	if _tracks: _tracks.visible_instance_count = 0
	if _tracks_inst: _tracks_inst.visible = false
	_puffs.clear()
	_exhaust_acc = 0.0
	_smoke_spawn_acc = 0.0
	_road_acc = 0.0
	_road_next = 0
	_road_sources.clear()
	for bi in range(_particles.size()):
		_particles[bi].visible_instance_count = 0
		if bi < _particle_insts.size() and _particle_insts[bi]:
			_particle_insts[bi].visible = false
	_sparks.clear()
	if _spark_batch: _spark_batch.visible_instance_count = 0
	if _spark_inst: _spark_inst.visible = false
	_debris.clear()
	_debris_write = 0
	if _debris_batch: _debris_batch.visible_instance_count = 0
	if _debris_inst: _debris_inst.visible = false
	_puddle_write = 0
	_puddle_count = 0
	_puddle_active_by_key.clear()
	if _puddle_batch: _puddle_batch.visible_instance_count = 0
	if _puddle_inst: _puddle_inst.visible = false
	spray.clear()
	_clods.clear()
	_clod_acc.clear()
	if _clod_batch: _clod_batch.visible_instance_count = 0
	if _clod_inst: _clod_inst.visible = false
	_coolant_drops.clear()
	_coolant_acc_by_actor.clear()
	if _coolant_batch: _coolant_batch.visible_instance_count = 0
	if _coolant_inst: _coolant_inst.visible = false
	_flames.clear()
	if _flame_batch: _flame_batch.visible_instance_count = 0
	if _flame_inst: _flame_inst.visible = false
	_blast_flash_timer = 0.0
	if _fire_light:
		_fire_light.visible = false
		_fire_light.light_energy = 0.0

func get_active_skid_count() -> int:
	return _track_count

func get_active_smoke_count() -> int:
	var c := 0
	for p in _puffs:
		if not bool(p.get("is_exhaust", false)):
			c += 1
	return c

func get_active_exhaust_count() -> int:
	var c := 0
	for p in _puffs:
		if bool(p.get("is_exhaust", false)):
			c += 1
	return c

func update_effects(sim_node: RoRSimulationNode, delta: float) -> void:
	if delta <= 0.0001 or sim_node == null:
		return
	if log != null:
		log.tick()

	var max_skids: int = SKID_MAX_BY_Q[skid_quality]
	var max_smoke: int = SMOKE_MAX_BY_Q[smoke_quality]
	var smoke_rate: float = SMOKE_RATE_BY_Q[_aux_quality]
	var skid_life: float = TRACK_LIFETIME_OPTIONS[tracks_lifetime_idx]

	_track_time += delta
	_track_material.set_shader_parameter("elapsed", _track_time)
	_puddle_material.set_shader_parameter("elapsed", _track_time)
	if skid_life > 0.0:
		while _track_count > 0 and _expires[posmod(_track_write - _track_count, max_skids)] <= _track_time:
			_track_count -= 1
		if _track_count == 0:
			_track_write = 0
			_tracks.visible_instance_count = 0
			if _tracks_inst: _tracks_inst.visible = false
	var n_actors := sim_node.get_vehicle_count()
	var active_keys: Dictionary = {}

	if max_skids > 0 or max_smoke > 0:
		_smoke_spawn_acc = minf(_smoke_spawn_acc + delta * smoke_rate, 4.0)

		for ai in range(n_actors):
			if sim_node.is_actor_networked(ai):
				continue
			var contacts: Array = sim_node.get_wheel_contacts_for(ai)
			var mud: PackedFloat32Array = sim_node.get_wheel_mud_for(ai) if mud_near else PackedFloat32Array()
			if not mud.is_empty():
				_throw_mud(sim_node, ai, mud, delta, max_smoke)
			for c in contacts:
				var wi: int = int(c.get("wheel_idx", 0))
				if smoke_quality > 0:
					_splash("%d:%d" % [ai, wi], c, delta)
				if wi * 8 < mud.size() and mud[wi * 8] > 0.03:
					continue       # its rut is in the mud itself
				var pos: Vector3 = c.get("pos", Vector3.ZERO)
				var vel: Vector3 = c.get("vel", Vector3.ZERO)
				var width: float = float(c.get("width", 0.22))
				var slip: float = float(c.get("slip", 0.0))
				var avg_slip: float = float(c.get("avg_slip", slip))
				var spd: float = float(c.get("speed_ms", 0.0))
				var wh_spd: float = float(c.get("wheel_speed_ms", 0.0))
				var n_force: float = float(c.get("normal_force", 2000.0))
				var veh_thr: float = float(c.get("throttle", 0.0))
				var fx_type: int = int(c.get("fx_type", 1)) # 0=NONE, 1=HARD, 2=DUSTY, 3=CLUMPY
				var fx_col: Color = c.get("fx_color", Color(0.75, 0.65, 0.50, 1.0))

				var key := "%d_%d" % [ai, wi]
				var is_loose := (fx_type == 2 or fx_type == 3)
				# Authentic upstream RoR thresholds:
				# - On HARD asphalt/concrete/rock: rubber marks from 2.6 m/s of slip (upstream: 4.4), faint at first.
				#   Ordinary cornering stays below ~2.3; a drift leaves marks from about 10 degrees at 60 km/h.
				# - On DUSTY/CLUMPY sand/dirt/gravel/grass: natural tire tracks when rolling/turning off-road!
				var leave_track := false
				var track_alpha := 0.0
				if fx_type == 0:
					continue
				if is_loose:
					leave_track = spd > 2.2 or (slip > 1.4 and wh_spd > 2.0)
					track_alpha = 0.85
				else:
					leave_track = slip > 2.6 and (spd > 1.2 or wh_spd > 2.5)
					track_alpha = clampf((slip - 2.2) * 0.4, 0.15, 1.0)
				var sand: bool = c.get("gm_name", "") == "sand"
				var tread := (0 if is_loose else 3) + (0 if slip < 0.1 else 1 if slip < (3.5 if is_loose else 3.3) else 2)

				if sand: tread = maxi(tread, 1) # Rolling tires also compress loose sand.

				if max_skids > 0 and leave_track:
					active_keys[key] = true
					var lift_pos := pos + Vector3(0.0, 0.022, 0.0)
					var hw := maxf(width * 0.5, 0.01)

					if _wheel_prev_pts.has(key):
						var prev: Dictionary = _wheel_prev_pts[key]
						var prev_c: Vector3 = prev["center"]
						var move_v := Vector3(lift_pos.x - prev_c.x, 0.0, lift_pos.z - prev_c.z)
						var dist := move_v.length()
						var connected := dist <= maxf(2.2, spd * delta * 1.8)
						if dist >= 0.16 and connected:
							# Ribbon perpendicular to actual wheel travel path = laser-smooth curved drift tracks!
							var lat := move_v.normalized().cross(Vector3.UP).normalized()
							var cur_l := lift_pos - lat * hw
							var cur_r := lift_pos + lat * hw
							var p_l: Vector3 = prev["left"]
							var p_r: Vector3 = prev["right"]
							# If previous point was a fresh start, orient its edges cleanly along the first segment
							if bool(prev.get("fresh", false)):
								p_l = prev_c - lat * hw
								p_r = prev_c + lat * hw
							var phase := float(prev.get("phase", 0.0))
							_add_skid_segment(p_l, p_r, cur_l, cur_r, track_alpha, skid_life, tread, phase, sand)
							_wheel_prev_pts[key] = {"left": cur_l, "right": cur_r, "center": lift_pos, "fresh": false, "phase": fposmod(phase + dist / (2 * hw), 1)}
						elif not connected:
							_wheel_prev_pts[key] = {"left": lift_pos, "right": lift_pos, "center": lift_pos, "fresh": true}
					else:
						_wheel_prev_pts[key] = {"left": lift_pos, "right": lift_pos, "center": lift_pos, "fresh": true}

				# The denser road profile only affects tyre smoke, never dust or snow.
				if smoke_quality == SMOKE_ULTRA and fx_type == 1 and c.get("gm_name", "") in ["concrete", "asphalt"]:
					if not c.is_front and (avg_slip > 4.6 or slip > 4.6) and _can_smoke(spd, wh_spd, n_force, veh_thr):
						_road_sources.append(c)
					continue
				# Surface-aware particles:
				# - On DUSTY/CLUMPY sand/dirt/gravel: kick up surface-colored desert dust/dirt clouds at speed or wheelspin!
				# - On HARD asphalt/rock: white-grey tire smoke on heavy slip, thin at first
				if max_smoke > 0 and _smoke_spawn_acc >= 1.0:
					if is_loose and ((spd > 4.2) or (slip > 2.4 and wh_spd > 2.5)):
						_smoke_spawn_acc -= 1.0
						var dust_int := clampf(0.18 + (spd - 3.5) * 0.026 + slip * 0.04, 0.20, 0.52)
						var dust_col := Color(
							clampf(fx_col.r * 0.86, 0.30, 0.82),
							clampf(fx_col.g * 0.82, 0.26, 0.74),
							clampf(fx_col.b * 0.76, 0.20, 0.62),
							1.0
						)
						if "snow" in c.get("gm_name", ""):
							dust_col = Color(0.93, 0.95, 0.99)
						_spawn_smoke_puff(pos + Vector3(0.0, 0.18, 0.0), vel, dust_int, max_smoke, dust_col, 1)
					elif (not is_loose) and (avg_slip > 5.0 or slip > 4.6) and _can_smoke(spd, wh_spd, n_force, veh_thr):
						# Perched / unloaded wheels grazing a rock hands-free NEVER smoke; genuine burnouts & hard lockup/drift smoke cleanly!
						var cost := 1.0 if spd > 1.2 else 2.2
						if _smoke_spawn_acc >= cost:
							_smoke_spawn_acc -= cost
							var intensity := clampf((maxf(avg_slip, slip) - 3.4) * 0.12, 0.18, 0.95)
							_spawn_smoke_puff(pos + Vector3(0.0, 0.16, 0.0), vel, intensity, max_smoke, Color(0.95, 0.96, 0.99, 1.0))

	if not _road_sources.is_empty():
		_emit_road_smoke(delta, max_smoke)
		_road_sources.clear()

	# Break ribbon continuity for wheels no longer slipping
	for k in _wheel_prev_pts.keys():
		if not active_keys.has(k):
			_wheel_prev_pts.erase(k)

	# Exhaust smoke puffs (diesel soot vs petrol vapor, scaled by RPM & throttle, OFF when smoke_quality == 0!)
	var live_pipes: Array = []
	if max_smoke > 0:
		var active := sim_node.get_active_vehicle_index()
		if active >= 0:
			live_pipes = sim_node.get_exhaust_emitters_for(active)
		_exhaust_acc = minf(_exhaust_acc + delta * (7.0 + float(_aux_quality) * 4.5), 4.0)
		if _exhaust_acc >= 1.0:
			_exhaust_acc -= 1.0
			for ai in range(n_actors):
				var emitters: Array = live_pipes if ai == active else sim_node.get_exhaust_emitters_for(ai)
				for em in emitters:
					var e_pos: Vector3 = em.get("pos", Vector3.ZERO)
					var e_dir: Vector3 = (em.get("dir", Vector3.BACK) as Vector3).normalized()
					var rpm_r: float = float(em.get("rpm_ratio", 0.2))
					var thr: float = float(em.get("throttle", 0.0))
					var is_diesel: bool = bool(em.get("is_diesel", false))
					var eng_t: float = float(em.get("engine_temp_c", 82.0))
					var amb_t: float = float(em.get("ambient_temp_c", 22.0))
					var cranking: bool = bool(em.get("cranking", false))
					var cough: float = float(em.get("cough", 0.0))
					var misfire: float = float(em.get("misfire", 0.0))
					var oil_burn: float = float(em.get("oil_burn", 0.0))
					var head_gasket: float = float(em.get("head_gasket", 0.0))
					var coolant_lvl: float = float(em.get("coolant_level", 1.0))
					var runaway: bool = bool(em.get("runaway", false))
					var runaway_int: float = float(em.get("runaway_int", 0.0))
					var exh_flame: float = float(em.get("exhaust_flame", 0.0))
					if cranking:
						# Cold cranking: puff raw unburnt fuel vapor (thick dark soot bursts on diesels!)
						if cough < 0.14 and randf() > 0.34:
							continue
						var c_col := Color(0.10, 0.10, 0.11, 1.0) if is_diesel else Color(0.70, 0.74, 0.80, 1.0)
						var c_alpha := clampf((0.42 if is_diesel else 0.18) + cough * 0.46, 0.18, 0.88)
						_spawn_exhaust_puff(em, e_dir * (1.5 + cough * 2.8) + Vector3(0.0, 0.55, 0.0), c_alpha, max_smoke, c_col, is_diesel)
						continue
					# Diesel runaway: massive billowing black/blue-grey oil-smoke column + live licking flames shooting out of the exhaust stack!
					# On mobile/low quality (_aux_quality <= 1), emit fewer overlapping sprites to protect GPU fill-rate.
					if runaway:
						var r_col := Color(0.04, 0.045, 0.06, 1.0).lerp(Color(0.24, 0.28, 0.36, 1.0), 0.28 + 0.22 * sin(_track_time * 9.0))
						var r_vel := e_dir * (4.2 + runaway_int * 4.8) + Vector3(randf_range(-0.4, 0.4), 1.3 + runaway_int * 1.4, randf_range(-0.4, 0.4))
						_spawn_exhaust_puff(em, r_vel, clampf(0.78 + runaway_int * 0.20, 0.74, 0.98), max_smoke, r_col, true)
						if _aux_quality >= 2:
							_spawn_exhaust_puff(em, r_vel * 0.72 + Vector3(0.0, 1.2, 0.0), 0.84, max_smoke, Color(0.025, 0.025, 0.032, 1.0), true, 0.22)
						if exh_flame > 0.12:
							# Focused, directional pressurized diesel exhaust flame jet anchored FLUSH at the pipe mouth along e_dir!
							var car_v: Vector3 = em.velocity
							_spawn_flame_puff(e_pos - e_dir * 0.04, car_v, clampf(0.62 + exh_flame * 0.35, 0.58, 0.96), 0.62 + exh_flame * 0.42, e_dir)
							if _aux_quality >= 2 and randf() < 0.65:
								_spawn_flame_puff(e_pos + e_dir * 0.04, car_v, clampf(0.46 + exh_flame * 0.36, 0.42, 0.84), 0.42 + exh_flame * 0.32, e_dir)
							if randf() < (0.35 + exh_flame * 0.40):
								var sp_v := car_v + e_dir * randf_range(5.5, 11.0) + Vector3(randf_range(-1.4, 1.4), randf_range(-1.0, 1.4), randf_range(-1.4, 1.4))
								_spawn_spark(e_pos + e_dir * 0.08, sp_v, 0.85)
						continue
					# Blown head gasket: thick white steam plume pouring out of tailpipe while coolant remains!
					if head_gasket > 0.18 and coolant_lvl > 0.02:
						var hg_a := clampf(0.36 + head_gasket * 0.46 + thr * 0.18, 0.35, 0.92)
						var hg_vel := e_dir * (2.2 + thr * 3.8 + rpm_r * 1.8) + Vector3(0.0, 0.75 + head_gasket * 0.65, 0.0)
						_spawn_exhaust_puff(em, hg_vel, hg_a, max_smoke, EXHAUST_STEAM, true)
						continue
					# Worn piston rings / oil burning: distinct blue-grey oily exhaust smoke (heaviest on revs/load!)
					if oil_burn > 0.18:
						var ob_col := _oil_smoke_color(is_diesel, thr)
						var ob_a := clampf(0.18 + oil_burn * 0.37 + thr * 0.26, 0.24, 0.88)
						var ob_vel := e_dir * (2.0 + thr * 4.0 + rpm_r * 2.0) + Vector3(0.0, 0.50 + oil_burn * 0.45, 0.0)
						_spawn_exhaust_puff(em, ob_vel, ob_a, max_smoke, ob_col, is_diesel or oil_burn > 0.55)
						continue
					# Cold-air white condensation steam plumes (heaviest below 0 C and while block is warming up!)
					var cold_air := clampf((8.0 - amb_t) / 28.0, 0.0, 1.0)
					var cold_block := clampf((65.0 - eng_t) / 80.0, 0.0, 1.0)
					var cond_strength := cold_air * (0.42 + 0.58 * cold_block)
					if cond_strength > 0.15 and (not is_diesel or thr < 0.22):
						var vapor_col := Color(0.92, 0.95, 0.99, 1.0)
						if is_diesel:
							vapor_col = vapor_col.lerp(Color(0.14, 0.15, 0.17, 1.0), 0.58 + thr * 0.35)
						var v_alpha := clampf(0.22 + cond_strength * 0.34 + thr * 0.22 + misfire * 0.18, 0.20, 0.74)
						_spawn_exhaust_puff(em, e_dir * (1.5 + thr * 2.8 + rpm_r * 1.4) + Vector3(0.0, 0.45 + cond_strength * 0.45, 0.0), v_alpha, max_smoke, vapor_col, is_diesel)
						continue
					if not is_diesel and thr < 0.25 and randf() > 0.35:
						continue
					if is_diesel:
						# Rich, heavy rolling-coal diesel soot (Kolos 80 D-240 & diesel trucks)
						var load_f := clampf(thr * 0.82 + rpm_r * 0.35, 0.0, 1.0)
						var soot_col := Color(0.11, 0.11, 0.12, 1.0).lerp(Color(0.025, 0.025, 0.03, 1.0), load_f)
						var alpha_base := clampf(0.46 + thr * 0.42 + rpm_r * 0.16, 0.44, 0.94)
						var jet_vel := e_dir * (2.2 + thr * 4.4 + rpm_r * 2.4) + Vector3(0.0, 0.55 + thr * 0.65, 0.0)
						_spawn_exhaust_puff(em, jet_vel, alpha_base, max_smoke, soot_col, true)
						# Under load / throttle, emit a second thick billowing soot core for authentic heavy diesel plumes!
						if thr > 0.35 or rpm_r > 0.55:
							var plume_vel := e_dir * (1.4 + thr * 2.6) + Vector3(randf_range(-0.35, 0.35), 0.95 + thr * 0.75, randf_range(-0.35, 0.35))
							_spawn_exhaust_puff(em, plume_vel, clampf(alpha_base * 0.92, 0.48, 0.92), max_smoke, Color(0.02, 0.02, 0.025, 1.0), true, 0.12)
					else:
						var petrol_col := PETROL_VAPOR
						var alpha_base := 0.14 + thr * 0.24
						_spawn_exhaust_puff(em, e_dir * (1.8 + thr * 3.8 + rpm_r * 2.0), alpha_base, max_smoke, petrol_col, false)

		# Mod 'particles' emitters (upstream custom particles, toggled by the player)
		_update_custom_particles(sim_node, n_actors, delta, max_smoke)

		# Radiator steam / overheating vapor after hard front crash (reuses pooled smoke batch = 0 extra draw calls!)
		# Wispy translucent steam rising cleanly from the hood — never an opaque white wall blocking the car or tanking FPS!
		_steam_acc = minf(_steam_acc + delta * (3.2 + float(_aux_quality) * 1.4), 2.0)
		if _steam_acc >= 1.0:
			_steam_acc -= 1.0
			for ai in range(n_actors):
				var st: Dictionary = sim_node.get_radiator_steam_for(ai)
				if bool(st.get("active", false)):
					var s_pos: Vector3 = st.get("pos", Vector3.ZERO)
					var s_vel: Vector3 = st.get("vel", Vector3.ZERO)
					var s_int: float = float(st.get("intensity", 0.5))
					var destroyed: bool = bool(st.get("engine_destroyed", false))
					var steam_col := Color(0.36, 0.37, 0.40, 1.0) if destroyed else Color(0.90, 0.93, 0.96, 1.0)
					_spawn_steam_puff(s_pos, s_vel * 0.30 + Vector3(0.0, 1.85, 0.0), clampf(0.18 + s_int * 0.26, 0.18, 0.44), max_smoke, steam_col)

		# Overheated brake pad smoke & water/puddle/snow quench steam (0 extra draw calls — reuses pooled smoke batch!)
		_brake_fx_acc = minf(_brake_fx_acc + delta * (5.0 + float(_aux_quality) * 2.2), 2.5)
		if _brake_fx_acc >= 1.0 and sim_node.has_method("get_brake_fx_for"):
			_brake_fx_acc -= 1.0
			for ai in range(n_actors):
				var bfx: Array = sim_node.get_brake_fx_for(ai)
				for bf in bfx:
					var bp: Vector3 = bf.get("pos", Vector3.ZERO) + Vector3(0.0, 0.08, 0.0)
					var bv: Vector3 = bf.get("vel", Vector3.ZERO)
					var btemp: float = float(bf.get("temp_c", 22.0))
					var bstm: float = float(bf.get("steam", 0.0))
					if bstm >= 0.06:
						# Hot brakes quenched by puddle, river, rain spray, or deep snow -> dense white steam cloud!
						var s_int := clampf(0.18 + bstm * 0.42, 0.18, 0.58)
						_spawn_steam_puff(bp, bv * 0.25 + Vector3(0.0, 1.65 + bstm * 0.9, 0.0), s_int, max_smoke, Color(0.92, 0.95, 1.0, 1.0))
					elif btemp >= 310.0:
						# Overheated brake pads -> wispy bluish-grey acrid smoke (most prominent as car slows/stops!)
						var heat_t := clampf((btemp - 310.0) / 360.0, 0.0, 1.0)
						var slow_boost := clampf(1.25 - bv.length() * 0.045, 0.45, 1.25)
						if heat_t * slow_boost > 0.12:
							var p_int := clampf((0.12 + heat_t * 0.30) * slow_boost, 0.12, 0.46)
							_spawn_steam_puff(bp, bv * 0.22 + Vector3(0.0, 0.95 + heat_t * 0.6, 0.0), p_int, max_smoke, Color(0.54, 0.57, 0.63, 1.0))

	# Ground-vehicle fluid puddles & pressurized radiator coolant leak stream (Oil / Coolant / Fuel)
	# Runs for BOTH local and multiplayer NETWORKED_OK vehicles (1 pooled GPU MultiMesh each, distance-culled!)
	var max_puddles: int = PUDDLE_MAX_BY_Q[skid_quality]
	var max_coolant: int = COOLANT_MAX_BY_Q[_aux_quality]
	var cull_dist_sq: float = COOLANT_CULL_DIST_BY_Q[_aux_quality] * COOLANT_CULL_DIST_BY_Q[_aux_quality]
	var cam_for_lod := get_viewport().get_camera_3d()
	var cam_lod_pos := cam_for_lod.global_position if cam_for_lod else Vector3.ZERO
	var has_cam_lod := cam_for_lod != null
	if (max_puddles > 0 or max_coolant > 0) and sim_node.has_method("get_fluid_leaks_for"):
		_fluid_acc = minf(_fluid_acc + delta * 10.0, 2.0)
		var do_puddle_tick := _fluid_acc >= 1.0
		if do_puddle_tick:
			_fluid_acc -= 1.0
		var active_pkeys: Dictionary = {}
		var active_coolant_actors: Dictionary = {}
		for ai in range(n_actors):
			var leaks: Array = sim_node.get_fluid_leaks_for(ai)
			for lk in leaks:
				var kind: int = int(lk.get("kind", 0)) # 0=oil, 1=coolant, 2=fuel
				var src_pos: Vector3 = lk.get("pos", Vector3.ZERO)
				var gy: float = float(lk.get("ground_y", src_pos.y - 0.35))
				var rate: float = float(lk.get("rate", 0.5))
				var can_puddle: bool = bool(lk.get("can_puddle", true))
				if do_puddle_tick and max_puddles > 0 and _puddle_batch and can_puddle:
					var g_pos := Vector3(src_pos.x, gy + 0.016 + float(kind) * 0.004, src_pos.z)
					var pkey := "%d_%d" % [ai, kind]
					active_pkeys[pkey] = true
					_emit_fluid_puddle(pkey, kind, g_pos, rate, max_puddles)
				if kind == 1 and max_coolant > 0 and _coolant_batch:
					var flow: float = float(lk.get("flow", rate))
					var level: float = float(lk.get("level", 1.0))
					if flow > 0.008 and level > 0.001:
						# Distance culling for mobile GPU performance (skip distant cars cleanly)
						if has_cam_lod and src_pos.distance_squared_to(cam_lod_pos) > cull_dist_sq:
							continue
						active_coolant_actors[ai] = true
						var ldir: Vector3 = (lk.get("dir", Vector3.DOWN) as Vector3).normalized()
						var cvel: Vector3 = lk.get("vel", Vector3.ZERO)
						var pressure: float = float(lk.get("pressure", flow))
						var temp_c: float = float(lk.get("temp_c", 82.0))
						# Spawn rate strictly reflects actual physical coolant outflow (5 drops/s mild drip -> 75 drops/s pressurized jet)
						var q_mul := 0.55 if smoke_quality == 1 else (0.82 if smoke_quality == 2 else 1.0)
						var spawn_hz := (5.0 + flow * 72.0) * q_mul
						var acc: float = float(_coolant_acc_by_actor.get(ai, 0.0)) + delta * spawn_hz
						var emit_n := mini(int(floor(acc)), 5)
						_coolant_acc_by_actor[ai] = minf(acc - float(emit_n), 2.0)
						for _ei in range(emit_n):
							_spawn_coolant_drop(src_pos, ldir, cvel, gy, flow, pressure, temp_c, max_coolant)
		if do_puddle_tick:
			for pk in _puddle_active_by_key.keys():
				if not active_pkeys.has(pk):
					_puddle_active_by_key.erase(pk)
		for ck in _coolant_acc_by_actor.keys():
			if not active_coolant_actors.has(ck):
				_coolant_acc_by_actor.erase(ck)

	# Authentic Rigs of Rods crash sparks + color-matched paint flakes, glass shards & plastic trim chips!
	var spark_evts: Array = sim_node.drain_spark_events()
	var max_debris: int = DEBRIS_MAX_BY_Q[_aux_quality]
	if max_smoke > 0 and not spark_evts.is_empty():
		for ev in spark_evts:
			var sp_pos: Vector3 = ev.get("pos", Vector3.ZERO)
			var sp_vel: Vector3 = ev.get("vel", Vector3.ZERO)
			var sp_int: float = float(ev.get("intensity", 0.5))
			var sp_ai: int = int(ev.get("actor_idx", 0))
			var sp_kind: int = int(ev.get("kind", 0)) # 0=metal+sparks, 1=paint/plastic impact, 2=glass shatter+paint
			var ground_y: float = sim_node.get_terrain_height_at(sp_pos.x, sp_pos.z)
			if sp_kind == 0 or (sp_kind == 2 and sp_int > 0.45):
				var burst := clampi(int(round(1.0 + sp_int * 2.0)), 1, 3)
				for _b in range(burst):
					_spawn_spark(sp_pos, sp_vel, sp_int)
			if max_debris > 0:
				var paint_col: Color = _actor_paint_colors.get(sp_ai, Color(0.32, 0.34, 0.36, 1.0))
				var n_paint := clampi(int(round(0.6 + sp_int * 1.6)), 1, 2)
				for _p in range(n_paint):
					_spawn_debris_shard(sp_pos, sp_vel, ground_y, paint_col, 0, sp_int, max_debris)
				if sp_kind == 2:
					var n_glass := clampi(int(round(1.5 + sp_int * 2.0)), 2, 3)
					for _g in range(n_glass):
						_spawn_debris_shard(sp_pos, sp_vel, ground_y, Color(0.68, 0.71, 0.73, 1.0), 1, sp_int, max_debris)
				if sp_int > 0.35:
					_spawn_debris_shard(sp_pos, sp_vel, ground_y, Color(0.11, 0.11, 0.12, 1.0), 2, sp_int, max_debris)

	# Vehicle fire & black smoke plumes (local + multiplayer NETWORKED_OK cars, 1 pooled additive flame batch!)
	var max_fire_int := 0.0
	var fire_light_pos := Vector3.ZERO
	if sim_node.has_method("get_fire_state_for"):
		_fire_acc = minf(_fire_acc + delta * 26.0, 4.0)
		var do_spawn_fire := _fire_acc >= 1.0
		if do_spawn_fire:
			_fire_acc -= 1.0
		for ai in range(n_actors):
			var fs: Dictionary = sim_node.get_fire_state_for(ai)
			if bool(fs.get("active", false)):
				var f_int: float = float(fs.get("intensity", 0.5))
				var f_zone: int = int(fs.get("zone", 1))
				var e_pos: Vector3 = fs.get("engine_pos", Vector3.ZERO)
				var t_pos: Vector3 = fs.get("tank_pos", e_pos)
				var f_vel: Vector3 = fs.get("vel", Vector3.ZERO)
				if f_int > max_fire_int:
					max_fire_int = f_int
					fire_light_pos = (t_pos if f_zone == 2 else e_pos) + Vector3(0.0, 0.85, 0.0)
				if do_spawn_fire:
					if f_zone == 1 or f_zone == 3:
						_spawn_flame_puff(e_pos + Vector3(0.0, 0.34, 0.0), f_vel, f_int, 1.15)
						_spawn_flame_puff(e_pos + Vector3(randf_range(-0.35, 0.35), 0.28, randf_range(-0.35, 0.35)), f_vel, f_int, 0.90)
						if max_smoke > 0 and randf() < 0.55:
							_spawn_smoke_puff(e_pos + Vector3(0.0, 1.15, 0.0), f_vel * 0.25 + Vector3(0.0, 2.4, 0.0), clampf(0.55 + f_int * 0.32, 0.55, 0.90), max_smoke, Color(0.08, 0.08, 0.09, 1.0), 0)
					if f_zone == 2 or f_zone == 3:
						_spawn_flame_puff(t_pos + Vector3(0.0, 0.38, 0.0), f_vel, f_int, 1.15)
						_spawn_flame_puff(t_pos + Vector3(randf_range(-0.35, 0.35), 0.30, randf_range(-0.35, 0.35)), f_vel, f_int, 0.90)
						if max_smoke > 0 and randf() < 0.55:
							_spawn_smoke_puff(t_pos + Vector3(0.0, 1.20, 0.0), f_vel * 0.25 + Vector3(0.0, 2.6, 0.0), clampf(0.58 + f_int * 0.32, 0.58, 0.92), max_smoke, Color(0.07, 0.07, 0.08, 1.0), 0)

	if max_fire_int > 0.02:
		_note(ReplayEffects.Kind.FIRE, {"int": max_fire_int, "pos": fire_light_pos})
	_flush_spray(sim_node)
	_update_flames(delta, max_fire_int, fire_light_pos)
	_update_coolant_drops(delta)
	_update_clods(delta, sim_node)
	_update_smoke_puffs(delta, live_pipes)
	_update_sparks(delta)
	_update_debris(delta, sim_node)

## Water under a wheel: rain that stands in the hollows of the road, or a pool in the mud.
func _splash(key: String, c: Dictionary, delta: float) -> void:
	var water := float(c.get("puddle", 0.0))
	var hard := int(c.get("fx_type", 1)) == 1
	var name_: String = c.get("gm_name", "")
	var tint := WaterSpray.CLEAR_WATER if hard else WaterSpray.MUDDY_WATER
	if "grass" in name_:
		water *= 0.4       # it soaks in
	var deep: float = pool.call(c.pos) if pool.is_valid() else 0.0
	if deep > 0.015:
		water = maxf(water, clampf(deep / 0.12, 0.25, 1.0))
		tint = WaterSpray.MUDDY_WATER
		c = c.duplicate()
		c.pos.y += deep
	elif "snow" in name_ or "ice" in name_:
		return
	var eye := get_viewport().get_camera_3d()
	if eye != null and eye.global_position.distance_squared_to(c.pos) > WaterSpray.FAR * WaterSpray.FAR:
		return
	spray.wheel(key, c, water, float(c.get("wet", 0.0)) * (1.0 if hard else 0.0), tint, delta)


## Draws the water born in this frame and writes it down.
func _flush_spray(sim_node: RoRSimulationNode) -> void:
	spray.show_at(_track_time)
	if spray.fresh.is_empty():
		return
	var pieces := spray.flush(sim_node)
	_note(ReplayEffects.Kind.SPLASH, {"pieces": pieces})
	spray.put(pieces, _track_time)


## Clods off the tread, eight numbers per wheel from get_wheel_mud_for(); a wheel that spins throws far more than one that rolls.
func _throw_mud(sim_node: RoRSimulationNode, ai: int, mud: PackedFloat32Array, delta: float, max_smoke: int) -> void:
	if _clod_cap() <= 0:
		return
	var clods: Array[Dictionary] = []
	var thrown := PackedFloat32Array()
	var middle := sim_node.get_vehicle_position_for(ai)
	var along := sim_node.get_vehicle_direction_for(ai).normalized()
	for w in mud.size() / 8:
		var deep := mud[w * 8]
		var slip := mud[w * 8 + 1]
		var vel := Vector3(mud[w * 8 + 5], mud[w * 8 + 6], mud[w * 8 + 7])
		if deep < 0.03 or vel.y < 0.8:
			continue
		var key := "%d:%d" % [ai, w]
		var owed: float = float(_clod_acc.get(key, 0.0)) + delta * clampf(slip * 10.0 + vel.y * 3.5, 0.0, 70.0) * clampf(deep / 0.15, 0.2, 1.0)
		var at := Vector3(mud[w * 8 + 2], mud[w * 8 + 3], mud[w * 8 + 4])
		var aside := (at - middle).slide(along)
		aside.y = 0.0
		aside = aside.normalized()
		for k in mini(int(owed), 6):
			var size := randf_range(0.018, 0.045) * (1.0 if randf() < 0.85 else 1.9)
			clods.append({"age": 0.0,
				"basis": Basis.from_euler(Vector3(randf() * TAU, randf() * TAU, randf() * TAU)).scaled(Vector3(size, size * randf_range(0.6, 1.5), size)),
				"shade": randf_range(0.75, 1.15)})
			for tries in CLOD_TRIES:       # straight off the tread, then more and more off its outer shoulder
				var from := at + Vector3(randf_range(-0.09, 0.09), deep * 0.6, randf_range(-0.09, 0.09)) + aside * 0.06 * tries
				var way := (vel.normalized() + Vector3(randf_range(-0.28, 0.28), randf_range(-0.10, 0.42), randf_range(-0.28, 0.28)) + aside * 0.45 * tries).normalized() * minf(vel.length(), 13.0) * randf_range(0.35, 0.85)
				thrown.append_array([0.0, from.x, from.y, from.z, way.x, way.y, way.z, CLOD_LIFE, CLOD_DRAG, -9.8 / CLOD_DRAG])
		if owed >= 1.0 and slip > 3.0 and randf() < 0.25 * float(mini(int(owed), 4)):
			_spawn_smoke_puff(at + Vector3(0.0, deep, 0.0), vel * 0.25, clampf(0.10 + slip * 0.012, 0.1, 0.30), max_smoke, Color(0.27, 0.20, 0.14, 1.0), 1)
		_clod_acc[key] = minf(owed - floorf(owed), 1.0)
	# Most of it stays in the wheel arch, see BodyDirt. What is shown is what gets out, or the one that comes furthest.
	var lives := sim_node.stop_at_vehicles(thrown)
	for k in clods.size():
		var best := k * CLOD_TRIES
		for t in range(best + 1, (k + 1) * CLOD_TRIES):
			if lives[t] > lives[best]:
				best = t
		clods[k].pos = Vector3(thrown[best * 10 + 1], thrown[best * 10 + 2], thrown[best * 10 + 3])
		clods[k].vel = Vector3(thrown[best * 10 + 4], thrown[best * 10 + 5], thrown[best * 10 + 6])
		clods[k].life = lives[best]
		_add_clod(clods[k])


## Snow knocked off something: `count` crumbs out of a place `size` metres wide and a cloud of it.
func throw_snow(at: Vector3, vel: Vector3, size: float, count: int, cloud: float) -> void:
	for k in (roundi(count * [0.0, 0.4, 0.7, 1.0, 1.0][smoke_quality]) if _clod_cap() > 0 else 0):
		var way := Vector3(randf_range(-1.0, 1.0), randf_range(-0.3, 1.2), randf_range(-1.0, 1.0))
		var big := randf_range(0.14, 0.46) * maxf(size, 0.06) * (1.0 if randf() < 0.8 else 1.6)
		_add_clod({"pos": at + way * size * 0.6, "vel": vel * randf_range(0.35, 1.05) + way * (0.8 + vel.length() * 0.16), "age": 0.0, "snow": randf_range(2.5, 6.0),
			"basis": Basis.from_euler(Vector3(randf() * TAU, randf() * TAU, randf() * TAU)).scaled(Vector3(big, big * randf_range(0.6, 1.3), big)),
			"shade": randf_range(0.86, 1.10)})
	var room: int = _particles[0].instance_count if not _particles.is_empty() else 0
	if cloud > 0.12 and smoke_quality > 0:
		for k in 1 if cloud < 0.5 else 2:
			_spawn_smoke_puff(at + Vector3.UP * 0.25 * k, vel * (2.2 + 1.2 * k), cloud, room, Color(0.95, 0.97, 1.0))


func _clod_cap() -> int:
	return mini(CLOD_MAX_BY_Q[smoke_quality], _clod_batch.instance_count)


func _add_clod(clod: Dictionary) -> void:
	_note(ReplayEffects.Kind.CLOD, clod)
	_queue(_clods, clod, _clod_cap())


## Past the limit the oldest one goes: no chance in it, so the replay is left with the same ones.
static func _queue(list: Array, item: Dictionary, cap: int) -> void:
	while list.size() >= cap and not list.is_empty():
		list.remove_at(0)
	if cap > 0:
		list.append(item)


func _update_clods(delta: float, sim_node: Node) -> void:
	if _clods.is_empty():
		if _clod_inst and _clod_inst.visible:
			_clod_inst.visible = false
		return
	var n := 0
	for c in _clods:
		c.age += delta
		c.vel.y -= 9.8 * delta
		c.vel *= 1.0 - minf(CLOD_DRAG * delta, 0.5)
		c.pos += c.vel * delta
		if c.has("snow"):       # crumbs lie where they fell for a while
			var floor_y: float = sim_node.get_surface_height_at(c.pos.x, c.pos.z) if not c.has("lies") else 0.0
			if c.has("lies") or (c.vel.y < 0.0 and c.pos.y < floor_y + 0.01):
				c.vel = Vector3.ZERO
				c.lies = true
			if c.age > c.snow:
				continue
		elif c.age > float(c.get("life", CLOD_LIFE)) or (c.vel.y < 0.0 and c.pos.y < sim_node.get_mud_height_at(c.pos.x, c.pos.z) - 0.03):
			continue
		_clods[n] = c
		var basis: Basis = c.basis
		var tone := Color(0.22, 0.15, 0.10)
		if c.has("snow"):
			tone = Color(0.80, 0.84, 0.90)
			basis = basis.scaled(Vector3.ONE * clampf((c.snow - c.age) / 0.8, 0.01, 1.0))
		_clod_batch.set_instance_transform(n, Transform3D(basis, c.pos))
		_clod_batch.set_instance_color(n, Color(tone.r * c.shade, tone.g * c.shade, tone.b * c.shade))
		n += 1
	_clods.resize(n)
	_clod_batch.visible_instance_count = n
	_clod_inst.visible = n > 0


func _emit_fluid_puddle(pkey: String, kind: int, g_pos: Vector3, rate: float, cap: int) -> void:
	if cap <= 0 or not _puddle_batch:
		return
	var kind_f := float(kind) * 0.5 # 0.0=oil, 0.5=coolant, 1.0=fuel
	# If the leak point stayed near the current puddle, smoothly grow that puddle instead of stacking!
	if _puddle_active_by_key.has(pkey):
		var cur: Dictionary = _puddle_active_by_key[pkey]
		var prev_pos: Vector3 = cur["pos"]
		var dx := g_pos.x - prev_pos.x
		var dz := g_pos.z - prev_pos.z
		if (dx * dx + dz * dz) < 0.22 * 0.22:
			var idx: int = int(cur["idx"])
			# Realistic automotive puddle spread on asphalt:
			# Oil (kind 0, 4-5 L viscous sump) ~0.8-1.1m visible, Coolant (kind 1, 6-8 L) ~1.0-1.35m, Fuel (kind 2, 45-60 L thin) ~1.3-1.75m
			var max_rad := (1.35 + rate * 0.40) if kind == 0 else ((1.65 + rate * 0.50) if kind == 1 else (2.15 + rate * 0.65))
			var grow := (0.028 + rate * 0.045) if kind == 0 else ((0.042 + rate * 0.065) if kind == 1 else (0.058 + rate * 0.085))
			var sz: float = minf(max_rad, float(cur["size"]) + grow)
			cur["size"] = sz
			var ang: float = float(cur["ang"])
			var seed_v: float = float(cur["seed"])
			var basis := Basis(Vector3.UP, ang).scaled(Vector3(sz, 1.0, sz * float(cur["aspect"])))
			_write_puddle(idx, Transform3D(basis, prev_pos), Color(kind_f, seed_v, clampf(0.80 + rate * 0.20, 0.80, 1.0), _track_time))
			return

	# Spawn a new organic puddle (or moving drip trail patch)
	var idx := _puddle_write
	var base_min := 0.36 if kind == 0 else (0.42 if kind == 1 else 0.48)
	var base_max := 0.50 if kind == 0 else (0.58 if kind == 1 else 0.66)
	var sz0 := randf_range(base_min, base_max) * (0.90 + rate * 0.25)
	var aspect := randf_range(0.75, 1.32)
	var ang := randf_range(0.0, TAU)
	var seed_v := randf()
	# Slight lateral offset per fluid kind so oil (0) and coolant (1) form distinct overlapping pools
	var jitter := Vector3(randf_range(-0.22, 0.22), 0.0, randf_range(-0.28, 0.28) + (0.28 if kind == 1 else -0.22 if kind == 0 else 0.0))
	var p_pos := g_pos + jitter
	var basis := Basis(Vector3.UP, ang).scaled(Vector3(sz0, 1.0, sz0 * aspect))
	_write_puddle(idx, Transform3D(basis, p_pos), Color(kind_f, seed_v, clampf(0.55 + rate * 0.40, 0.55, 0.96), _track_time))
	_puddle_active_by_key[pkey] = {"idx": idx, "pos": p_pos, "size": sz0, "ang": ang, "aspect": aspect, "seed": seed_v}
	_puddle_write = (_puddle_write + 1) % cap
	_puddle_count = mini(cap, _puddle_count + 1)

func _write_puddle(idx: int, xf: Transform3D, custom: Color) -> void:
	if log != null and log.now >= 0.0:
		log.puddles.append([log.now, idx, xf, custom])
	_puddle_batch.set_instance_transform(idx, xf)
	_puddle_batch.set_instance_custom_data(idx, custom)
	_puddle_batch.visible_instance_count = maxi(_puddle_batch.visible_instance_count, idx + 1)
	if _puddle_inst and not _puddle_inst.visible:
		_puddle_inst.visible = true


func _add_skid_segment(pl: Vector3, pr: Vector3, left: Vector3, right: Vector3, alpha: float, life: float, tread: int, phase: float, sand: bool) -> void:
	var start := (pr + pl) * 0.5
	var edge := (pr - pl) * 0.5
	var travel := (right + left) * 0.5 - start
	var normal := edge.cross(travel)
	if normal.length_squared() < 1e-10:
		return
	var basis := Basis(edge, travel, normal.normalized())
	var end_edge := basis.inverse() * ((right - left) * 0.5)
	var xf := Transform3D(basis, start)
	var end := Color(end_edge.x, end_edge.y, end_edge.z)
	var look := Color(phase, float(sand), tread / 5.0, alpha)
	if log != null and log.now >= 0.0:
		log.skids.append([log.now, xf, end, look])
	_write_skid(xf, end, look, _track_time)
	_expires[_track_write] = _track_time + life
	_track_write = (_track_write + 1) % _tracks.instance_count
	_track_count = mini(_tracks.instance_count, _track_count + 1)


func _write_skid(xf: Transform3D, end: Color, look: Color, born: float) -> void:
	_tracks.set_instance_transform(_track_write, xf)
	_tracks.set_instance_custom_data(_track_write, Color(end.r, end.g, end.b, born))
	_tracks.set_instance_color(_track_write, look)
	_tracks.visible_instance_count = maxi(_tracks.visible_instance_count, _track_write + 1)
	if _tracks_inst and not _tracks_inst.visible:
		_tracks_inst.visible = true

func _can_smoke(speed: float, wheel_speed: float, load_n: float, throttle: float) -> bool:
	return speed > 1.2 or (wheel_speed > 2.5 and load_n >= 650.0 and (throttle > 0.05 or wheel_speed > 6.0))


# One shared rate across all cars. Spread the samples along the wheel path,
# including multiple emissions per wheel on a 30 FPS phone.
func _emit_road_smoke(delta: float, cap: int) -> void:
	var rate: float = SMOKE_RATE_BY_Q[SMOKE_ULTRA]
	_road_acc += minf(delta, 0.05) * rate
	while _road_acc >= 1.0:
		_road_next %= _road_sources.size()
		var contact := _road_sources[_road_next]
		var cost := 1.0 if float(contact.speed_ms) > 1.2 else 2.2
		if _road_acc < cost:
			break
		_road_acc -= cost
		_road_next += 1
		var vel: Vector3 = contact.vel
		var pos: Vector3 = contact.pos + Vector3.UP * 0.16 - vel.slide(Vector3.UP) * (_road_acc / rate)
		var intensity := clampf((maxf(contact.avg_slip, contact.slip) - 3.2) * 0.072, 0.27, 0.82)
		_spawn_smoke_puff(pos, vel, intensity, cap, Color(0.95, 0.96, 0.99), 0, true)


func _spawn_smoke_puff(pos: Vector3, car_vel: Vector3, intensity: float, cap: int, base_col: Color = Color(0.95, 0.96, 0.99, 1.0), kind: int = 0, road_ultra: bool = false) -> void:
	if cap <= 0:
		return
	var jitter := Vector3(randf_range(-0.14, 0.14), randf_range(0.0, 0.08), randf_range(-0.14, 0.14))
	var puff := {
		"kind": kind,
		"pos": pos + jitter,
		"vel": car_vel * (0.135 if road_ultra else 0.22) + Vector3(randf_range(-0.55, 0.55), randf_range(0.65, 1.35), randf_range(-0.55, 0.55)),
		"size": randf_range(0.75, 1.01) if road_ultra else randf_range(0.42, 0.64),
		"grow": randf_range(1.04, 1.57) if road_ultra else randf_range(0.90, 1.38),
		"rot": randf_range(0.0, TAU),
		"rot_v": randf_range(-1.1, 1.1),
		"age": 0.0,
		"max_age": randf_range(1.40, 2.15),
		"alpha": clampf(intensity * 0.85, 0.36, 0.68) if road_ultra else clampf(intensity * 0.78, 0.32, 0.64),
		"col": base_col,
	}
	if _emitting_burst:
		_burst.smoke.append(puff)
	_push_puff(puff, cap)

func _push_puff(puff: Dictionary, cap: int) -> void:
	_note(ReplayEffects.Kind.PUFF, puff)
	if _puffs.size() < cap:
		_puffs.append(puff)
		return
	# Recycle the oldest one
	var oldest_i := 0
	var oldest_a := -1.0
	for i in range(_puffs.size()):
		var pa := float(_puffs[i]["age"]) / float(_puffs[i]["max_age"])
		if pa > oldest_a:
			oldest_a = pa
			oldest_i = i
	_puffs[oldest_i] = puff


## The blast of an explosion is recorded as a whole (burst_state).
func _note(kind: ReplayEffects.Kind, item: Dictionary) -> void:
	if log != null and not _emitting_burst:
		log.add(kind, item)


func _spawn_steam_puff(pos: Vector3, emit_vel: Vector3, intensity: float, cap: int, base_col: Color) -> void:
	if cap <= 0:
		return
	var jitter := Vector3(randf_range(-0.18, 0.18), randf_range(0.0, 0.08), randf_range(-0.18, 0.18))
	var puff := {
		"kind": 0,
		"pos": pos + jitter,
		"vel": emit_vel + Vector3(randf_range(-0.35, 0.35), randf_range(0.45, 0.95), randf_range(-0.35, 0.35)),
		"size": randf_range(0.24, 0.42),
		"grow": randf_range(0.62, 1.02),
		"rot": randf_range(0.0, TAU),
		"rot_v": randf_range(-0.9, 0.9),
		"age": 0.0,
		"max_age": randf_range(1.25, 1.95),
		"alpha": clampf(intensity, 0.16, 0.42),
		"col": base_col,
	}
	_push_puff(puff, cap)

func _oil_smoke_color(diesel: bool, throttle: float) -> Color:
	# Soot darkens the oil plume under load, but the blue tint remains.
	return _oil_tint.darkened(0.15 + 0.25 * throttle) if diesel else _oil_tint


# Keep the first few cm of flow attached between emission ticks (up to 1.7 m
# of travel at 72 km/h). Use the same smoke draw call and no per-frame events.
func _draw_exhaust_tips(pipes: Array, facing: Basis, index: int) -> int:
	var batch := _particles[0]
	for i in mini(EXHAUST_TIPS, pipes.size()):
		var em: Dictionary = pipes[i]
		if em.cranking or index + 3 > batch.instance_count:
			continue
		var thr: float = em.throttle
		var tint := PETROL_VAPOR
		var density := 0.13 + 0.18 * thr
		if em.runaway:
			tint = Color(0.04, 0.045, 0.06)
			density = 0.87
		elif em.head_gasket > 0.18 and em.coolant_level > 0.02:
			tint = EXHAUST_STEAM
			density = 0.74
		elif em.oil_burn > 0.18:
			tint = _oil_smoke_color(em.is_diesel, thr)
			density = 0.26 + 0.43 * em.oil_burn + 0.15 * thr
		elif em.is_diesel:
			tint = Color(0.08, 0.08, 0.09)
			density = 0.42 + 0.37 * thr
		elif em.ambient_temp_c < 0.0:
			tint = EXHAUST_STEAM
			density += 0.16
		var axis: Vector3 = em.dir
		for j in 3:
			var width := 0.11 + 0.081 * j
			var center: Vector3 = em.pos + axis * (0.014 + 0.047 * j * j)
			tint.a = density * (0.96 - 0.25 * j)
			batch.set_instance_transform(index, Transform3D(facing.scaled(Vector3.ONE * width), center))
			batch.set_instance_color(index, tint)
			index += 1
	return index


func _update_smoke_puffs(delta: float, live_pipes: Array = []) -> void:
	if _particles.is_empty():
		return
	var decay := exp(-5.0 * delta)
	var i := _puffs.size() - 1
	while i >= 0:
		var p: Dictionary = _puffs[i]
		p["age"] = float(p["age"]) + delta
		if float(p["age"]) >= float(p["max_age"]):
			_puffs.remove_at(i)
		else:
			var vel: Vector3 = p["vel"]
			if p.has("carry") and p.age > delta:
				# Exhaust starts at the speed of its own mount, then mixes with still air.
				var carry: Vector3 = p.carry
				p.pos += carry * ((1.0 - decay) / 5.0)
				p.carry = carry * decay
			if p.has("force"):
				# Mod 'particles' puff: Ogre LinearForce + ColourFader semantics
				vel += (p["force"] as Vector3) * delta
				var fade: Color = p["fade"]
				var pc: Color = p["col"]
				p["col"] = Color(clampf(pc.r + fade.r * delta, 0, 1), clampf(pc.g + fade.g * delta, 0, 1), clampf(pc.b + fade.b * delta, 0, 1), 1.0)
				p["alpha"] = clampf(float(p["alpha"]) + fade.a * delta, 0.0, 1.0)
			else:
				vel.x *= maxf(0.0, 1.0 - delta * 1.6)
				vel.z *= maxf(0.0, 1.0 - delta * 1.6)
				vel.y = lerpf(vel.y, 0.45, clampf(delta * 1.2, 0.0, 1.0))
			p["vel"] = vel
			p["pos"] = (p["pos"] as Vector3) + vel * delta
			p["size"] = float(p["size"]) + float(p["grow"]) * delta
			p["rot"] = float(p["rot"]) + float(p["rot_v"]) * delta
		i -= 1
	if _quiet:
		return

	var cam := get_viewport().get_camera_3d()
	var facing := cam.global_basis if cam else Basis.IDENTITY
	var counts := [0, 0]
	for puff in _puffs:
		var kind := int(puff.kind)
		var t := float(puff.age) / float(puff.max_age)
		var col: Color = puff.col
		var fade_in := 1.0 if puff.has("carry") else clampf(t / 0.10, 0, 1)
		col.a = float(puff.alpha) * fade_in * pow(1.0 - t, 1.15)
		var basis := facing * Basis(Vector3.BACK, float(puff.rot))
		basis = basis.scaled(Vector3.ONE * float(puff.size))
		_particles[kind].set_instance_transform(counts[kind], Transform3D(basis, puff.pos))
		_particles[kind].set_instance_color(counts[kind], col)
		counts[kind] += 1
	if not live_pipes.is_empty():
		counts[0] = _draw_exhaust_tips(live_pipes, facing, counts[0])
	for kind in range(2):
		_particles[kind].visible_instance_count = counts[kind]
		if kind < _particle_insts.size() and _particle_insts[kind]:
			_particle_insts[kind].visible = (counts[kind] > 0)

const CPARTICLE_RATE_SCALE_BY_Q := [0.0, 0.12, 0.2, 0.3] # puff budget vs. Ogre emission_rate

func _update_custom_particles(sim_node: RoRSimulationNode, n_actors: int, delta: float, cap: int) -> void:
	var seen := {}
	for ai in range(n_actors):
		var emitters: Array = sim_node.get_custom_particle_emitters_for(ai)
		for ei in range(emitters.size()):
			var em: Dictionary = emitters[ei]
			if not bool(em.get("active", false)):
				continue
			var tpl := OgreParticleTemplates.get_template(str(em.get("system", "")))
			if tpl.is_empty():
				continue
			var key := "%d:%d" % [ai, ei]
			seen[key] = true
			for e in (tpl.get("emitters", []) as Array):
				var acc: float = float(_cparticle_acc.get(key, 0.0)) + float(e["rate"]) * delta * float(CPARTICLE_RATE_SCALE_BY_Q[_aux_quality])
				var n := mini(int(acc), 6)
				_cparticle_acc[key] = minf(acc - float(n), 6.0)
				for _k in range(n):
					_spawn_custom_puff(em, tpl, e, cap)
	for k in _cparticle_acc.keys():
		if not seen.has(k):
			_cparticle_acc.erase(k)

## One puff from an Ogre emitter description; direction = emitter - reference node (upstream UpdateCParticles).
func _spawn_custom_puff(em: Dictionary, tpl: Dictionary, e: Dictionary, cap: int) -> void:
	if cap <= 0:
		return
	var dir: Vector3 = (em.get("dir", Vector3.UP) as Vector3).normalized()
	var ang := deg_to_rad(float(e["angle_deg"]))
	if ang > 0.0001:
		var perp := dir.cross(Vector3.UP if absf(dir.y) < 0.95 else Vector3.RIGHT).normalized()
		dir = dir.rotated(perp, randf_range(0.0, ang)).rotated(dir, randf_range(0.0, TAU)).normalized()
	var box: Vector3 = e["box"]
	var off := Vector3(randf_range(-0.5, 0.5) * box.x, randf_range(-0.5, 0.5) * box.y, randf_range(-0.5, 0.5) * box.z)
	var c0: Color = e["col_start"]
	var c1: Color = e["col_end"]
	var col := c0.lerp(c1, randf())
	var size := maxf(0.05, (float(tpl["width"]) + float(tpl["height"])) * 0.5)
	var puff := {
		"kind": OgreParticleTemplates.puff_kind(tpl),
		"pos": (em.get("pos", Vector3.ZERO) as Vector3) + off,
		"vel": dir * randf_range(float(e["vel_min"]), float(e["vel_max"])),
		"size": size,
		"grow": float(tpl["scaler"]) * size,
		"rot": randf_range(0.0, TAU),
		"rot_v": randf_range(-0.4, 0.4),
		"age": 0.0,
		# long Ogre lifetimes (e.g. tracks/Smoke 22-50 s) are capped to keep the pooled batch responsive
		"max_age": clampf(randf_range(float(e["ttl_min"]), float(e["ttl_max"])), 0.3, 8.0),
		"alpha": clampf(col.a, 0.02, 1.0),
		"col": Color(col.r, col.g, col.b, 1.0),
		"force": tpl["force"],
		"fade": tpl["fade"],
	}
	_push_puff(puff, cap)

func _spawn_exhaust_puff(em: Dictionary, emit_vel: Vector3, intensity: float, cap: int, base_col: Color, is_diesel: bool, offset := 0.0) -> void:
	if cap <= 0:
		return
	var puff := {
		"kind": 0,
		"is_exhaust": true,
		"pos": em.pos + em.dir * offset,
		"carry": em.velocity,
		"vel": emit_vel + Vector3(randf_range(-0.15, 0.15), randf_range(0.05, 0.25), randf_range(-0.15, 0.15)),
		"size": randf_range(0.22, 0.32) if is_diesel else randf_range(0.13, 0.20),
		"grow": randf_range(1.45, 2.35) if is_diesel else randf_range(0.65, 1.05),
		"rot": randf_range(0.0, TAU),
		"rot_v": randf_range(-1.4, 1.4),
		"age": 0.0,
		"max_age": randf_range(1.55, 2.55) if is_diesel else randf_range(0.55, 1.05),
		"alpha": clampf(intensity, 0.14, 0.94 if is_diesel else 0.78),
		"col": base_col,
	}
	_push_puff(puff, cap)

func _spawn_spark(pos: Vector3, car_vel: Vector3, intensity: float) -> void:
	# Authentic upstream RoR tracks/Sparks (resources/particles/dust.particle:64-119):
	# Box emitter (0.5x0.3x0.5), TTL ~0.3s, Rotator (-180..180, spin -60..60 deg/s), Scaler (+2.6/s), DeflectorPlane (bounce 0.2)
	var jitter := Vector3(randf_range(-0.18, 0.18), randf_range(0.02, 0.16), randf_range(-0.18, 0.18))
	var dir_rand := Vector3(randf_range(-2.6, 2.6), randf_range(1.2, 4.2), randf_range(-2.6, 2.6))
	var sp := {
		"pos": pos + jitter,
		"ground_y": pos.y,
		"vel": -car_vel * randf_range(0.18, 0.42) + dir_rand * (0.65 + intensity * 0.65),
		"age": 0.0,
		"max_age": randf_range(0.24, 0.42),
		"size": randf_range(0.24, 0.36) * (0.85 + intensity * 0.35),
		"grow": randf_range(2.2, 3.0),
		"rot": randf_range(-PI, PI),
		"rot_v": deg_to_rad(randf_range(-60.0, 60.0)),
	}
	if _emitting_burst:
		_burst.sparks.append(sp)
	_note(ReplayEffects.Kind.SPARK, sp)
	_queue(_sparks, sp, MAX_SPARKS)

func _update_sparks(delta: float) -> void:
	if _spark_batch == null:
		return
	var dt := minf(delta, 0.05)
	var i := _sparks.size() - 1
	while i >= 0:
		var sp: Dictionary = _sparks[i]
		sp["age"] = float(sp["age"]) + dt
		if float(sp["age"]) >= float(sp["max_age"]):
			_sparks.remove_at(i)
		else:
			var vel: Vector3 = sp["vel"]
			vel.y -= 11.5 * dt
			vel.x *= maxf(0.0, 1.0 - dt * 1.4)
			vel.z *= maxf(0.0, 1.0 - dt * 1.4)
			var next_pos: Vector3 = (sp["pos"] as Vector3) + vel * dt
			var gy: float = float(sp.get("ground_y", next_pos.y - 1.0))
			if next_pos.y < gy + 0.03 and vel.y < 0.0:
				next_pos.y = gy + 0.03
				vel.y = -vel.y * 0.22 # RoR DeflectorPlane bounce 0.2
			sp["vel"] = vel
			sp["pos"] = next_pos
			sp["size"] = float(sp["size"]) + float(sp["grow"]) * dt
			sp["rot"] = float(sp["rot"]) + float(sp["rot_v"]) * dt
		i -= 1
	if _quiet:
		return

	var cam := get_viewport().get_camera_3d()
	var facing := cam.global_basis if cam else Basis.IDENTITY
	var cnt := mini(_sparks.size(), MAX_SPARKS)
	for k in range(cnt):
		var sp: Dictionary = _sparks[k]
		var age: float = float(sp["age"])
		var t: float = clampf(age / float(sp["max_age"]), 0.0, 1.0)
		var pos: Vector3 = sp["pos"]
		var sz: float = float(sp["size"])
		var basis := facing * Basis(Vector3.BACK, float(sp["rot"]))
		basis = basis.scaled(Vector3.ONE * sz)
		# Authentic RoR ColourFader: starts bright white-gold (1.0,1.0,1.0,0.85), cools R:-0.25/s G:-1.0/s B:-2.0/s -> fiery orange!
		var fade_out := pow(1.0 - t, 1.35)
		var r := clampf(1.0 - 0.25 * age, 0.55, 1.0) * fade_out
		var g := clampf(1.0 - 1.35 * age, 0.20, 1.0) * fade_out
		var b := clampf(1.0 - 2.60 * age, 0.02, 1.0) * fade_out
		var a := clampf((0.88 - 0.05 * age) * fade_out, 0.0, 1.0)
		_spark_batch.set_instance_transform(k, Transform3D(basis, pos))
		_spark_batch.set_instance_color(k, Color(r, g, b, a))
	_spark_batch.visible_instance_count = cnt
	if _spark_inst:
		_spark_inst.visible = (cnt > 0)

func get_active_spark_count() -> int:
	return _sparks.size()

func get_active_flame_count() -> int:
	return _flames.size()

func get_active_coolant_drop_count() -> int:
	return _coolant_drops.size()

func _spawn_coolant_drop(src_pos: Vector3, emit_dir: Vector3, car_vel: Vector3, ground_y: float, flow: float, pressure: float, temp_c: float, cap: int) -> void:
	if cap <= 0:
		return
	var is_jet := flow >= 0.20
	var jet_speed := (0.25 + flow * 0.85) if not is_jet else (1.35 + flow * 2.40 + clampf(pressure, 0.0, 1.5) * 1.05)
	var spread := 0.12 if not is_jet else (0.16 + flow * 0.20)
	var rnd := Vector3(randf_range(-spread, spread), randf_range(-spread * 0.35, spread * 0.45), randf_range(-spread, spread))
	# Low pressure: drips nearly straight down; pressurized jet: arcs cleanly outward & slightly upward from busted radiator!
	var horiz_dir := Vector3(emit_dir.x, 0.0, emit_dir.z)
	if horiz_dir.length_squared() > 1e-4:
		horiz_dir = horiz_dir.normalized()
	else:
		horiz_dir = Vector3(1.0, 0.0, 0.0)
	var jet_dir := (horiz_dir * 0.92 + Vector3(0.0, -0.18 + clampf(pressure, 0.0, 1.4) * 0.24, 0.0)).normalized()
	var dir_use := Vector3(0.0, -1.0, 0.0).lerp(jet_dir, clampf(flow * 1.55, 0.10, 1.0)).normalized()
	var init_vel := car_vel * 0.72 + (dir_use + rnd) * jet_speed
	var jitter := Vector3(randf_range(-0.06, 0.06), randf_range(-0.03, 0.04), randf_range(-0.06, 0.06)) * (0.6 + flow * 0.7)
	var steam_mix := clampf((temp_c - 96.0) / 28.0, 0.0, 1.0)
	var drop := {
		"pos": src_pos + jitter,
		"vel": init_vel,
		"ground_y": ground_y,
		"width": randf_range(0.038, 0.060) * (0.85 + flow * 0.55),
		"age": 0.0,
		"max_age": randf_range(0.45, 0.78),
		"alpha": clampf(0.68 + flow * 0.28, 0.65, 0.96),
		"steam_mix": steam_mix,
		"splashed": false,
	}
	_note(ReplayEffects.Kind.DROP, drop)
	_queue(_coolant_drops, drop, cap)

func _update_coolant_drops(delta: float) -> void:
	if _coolant_batch == null:
		return
	var dt := minf(delta, 0.05)
	var i := _coolant_drops.size() - 1
	while i >= 0:
		var dr: Dictionary = _coolant_drops[i]
		dr["age"] = float(dr["age"]) + dt
		if float(dr["age"]) >= float(dr["max_age"]):
			_coolant_drops.remove_at(i)
		else:
			var vel: Vector3 = dr["vel"]
			vel.y -= 9.81 * dt
			vel.x *= maxf(0.0, 1.0 - dt * 0.85)
			vel.z *= maxf(0.0, 1.0 - dt * 0.85)
			var next_pos: Vector3 = (dr["pos"] as Vector3) + vel * dt
			var gy: float = float(dr["ground_y"])
			if next_pos.y <= gy + 0.025:
				next_pos.y = gy + 0.025
				if not bool(dr["splashed"]):
					dr["splashed"] = true
					dr["vel"] = Vector3(vel.x * 0.35 + randf_range(-0.4, 0.4), maxf(0.25, absf(vel.y) * 0.16), vel.z * 0.35 + randf_range(-0.4, 0.4))
					dr["age"] = maxf(float(dr["age"]), float(dr["max_age"]) - 0.10)
				else:
					dr["age"] = float(dr["max_age"])
			else:
				dr["vel"] = vel
			dr["pos"] = next_pos
		i -= 1
	if _quiet:
		return

	var cam := get_viewport().get_camera_3d()
	var cam_pos := cam.global_position if cam else Vector3(0.0, 2.0, 5.0)
	var cap := _coolant_batch.instance_count
	var cnt := mini(_coolant_drops.size(), cap)
	for k in range(cnt):
		var dr: Dictionary = _coolant_drops[k]
		var pos: Vector3 = dr["pos"]
		var vel: Vector3 = dr["vel"]
		var spd := vel.length()
		var t: float = clampf(float(dr["age"]) / float(dr["max_age"]), 0.0, 1.0)
		# Velocity-aligned cylindrical billboard: stretches along falling/spraying direction into a continuous jet!
		var up_axis := (-vel / spd) if spd > 0.12 else Vector3.UP
		var to_cam := cam_pos - pos
		var right_axis := up_axis.cross(to_cam)
		if right_axis.length_squared() < 1e-4:
			right_axis = Vector3.RIGHT
		else:
			right_axis = right_axis.normalized()
		var fwd_axis := right_axis.cross(up_axis).normalized()
		var w: float = float(dr["width"]) * (1.35 if bool(dr["splashed"]) else 1.0)
		var h: float = w * (1.15 if bool(dr["splashed"]) else clampf(1.35 + spd * 0.95, 1.35, 5.6))
		var basis := Basis(right_axis * w, up_axis * h, fwd_axis * w)
		var fade := clampf(t / 0.08, 0.0, 1.0) * (1.0 - smoothstep(0.70, 1.0, t))
		_coolant_batch.set_instance_transform(k, Transform3D(basis, pos))
		_coolant_batch.set_instance_color(k, Color(1.0, 1.0, 1.0, float(dr["alpha"]) * fade))
		_coolant_batch.set_instance_custom_data(k, Color(float(dr["steam_mix"]), 0.0, 0.0, 0.0))
	_coolant_batch.visible_instance_count = cnt
	if _coolant_inst:
		_coolant_inst.visible = (cnt > 0)

func _spawn_flame_puff(pos: Vector3, car_vel: Vector3, intensity: float, size_mul: float = 1.0, jet_dir: Vector3 = Vector3.ZERO) -> void:
	var is_jet := jet_dir.length_squared() > 0.01
	var j_axis := jet_dir.normalized() if is_jet else Vector3.ZERO
	var jitter := (Vector3(randf_range(-0.04, 0.04), randf_range(-0.04, 0.04), randf_range(-0.04, 0.04)) * size_mul) if is_jet else (Vector3(randf_range(-0.34, 0.34), randf_range(-0.02, 0.18), randf_range(-0.34, 0.34)) * size_mul)
	var fl := {
		"pos": pos + jitter,
		"vel": (car_vel * 0.92 + j_axis * randf_range(0.30, 0.95)) if is_jet else (car_vel * 0.18 + Vector3(randf_range(-0.32, 0.32), randf_range(0.65, 1.45), randf_range(-0.32, 0.32)) * size_mul),
		"dir": j_axis,
		"size": (randf_range(0.82, 1.18) * (0.82 + intensity * 0.42) * size_mul) if is_jet else (randf_range(0.85, 1.35) * (0.80 + intensity * 0.45) * size_mul),
		"grow": (randf_range(0.45, 0.85) * size_mul) if is_jet else (randf_range(0.45, 0.95) * size_mul),
		"phase": randf(),
		"age": 0.0,
		"max_age": randf_range(0.09, 0.15) if is_jet else (randf_range(0.36, 0.62) * (0.85 + 0.25 * size_mul)),
		"alpha": clampf(0.62 + intensity * 0.22, 0.56, 0.86) if is_jet else clampf(0.80 + intensity * 0.20, 0.72, 1.0),
	}
	if _emitting_burst:
		_burst.flames.append(fl)
	_note(ReplayEffects.Kind.FLAME, fl)
	_queue(_flames, fl, MAX_FLAMES)

func _build_debris_shard_mesh() -> ArrayMesh:
	# Thin jagged 5-vertex polygonal flake (sharp automotive paint/glass/plastic splinter — zero boxy cubes!)
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var p0 := Vector3(-0.017, 0.0, -0.008)
	var p1 := Vector3(0.004, 0.001, -0.013)
	var p2 := Vector3(0.018, 0.0, 0.002)
	var p3 := Vector3(0.005, -0.001, 0.012)
	var p4 := Vector3(-0.013, 0.0, 0.009)
	st.set_normal(Vector3.UP)
	st.add_vertex(p0); st.add_vertex(p1); st.add_vertex(p2)
	st.add_vertex(p0); st.add_vertex(p2); st.add_vertex(p3)
	st.add_vertex(p0); st.add_vertex(p3); st.add_vertex(p4)
	return st.commit()

func _spawn_debris_shard(pos: Vector3, car_vel: Vector3, ground_y: float, base_col: Color, shard_type: int, intensity: float, cap: int) -> void:
	if cap <= 0 or _debris_batch == null:
		return
	# shard_type: 0=thin muted paint chip, 1=tiny smoky glass crumb, 2=matte charcoal bumper/trim splinter
	var jitter := Vector3(randf_range(-0.18, 0.18), randf_range(0.02, 0.20), randf_range(-0.18, 0.18))
	var spread := Vector3(randf_range(-2.8, 2.8), randf_range(1.0, 3.8), randf_range(-2.8, 2.8)) * (0.50 + intensity * 0.55)
	var scale_v := Vector3(randf_range(0.45, 0.95), randf_range(0.12, 0.22), randf_range(0.40, 0.88))
	var col := base_col
	if shard_type == 0:
		# Subtly desaturated realistic paint chip + primer tone (never neon confetti!)
		var muted := base_col.lerp(Color(0.22, 0.23, 0.25, 1.0), 0.34)
		var shade := randf_range(0.76, 1.04)
		col = Color(clampf(muted.r * shade, 0.05, 0.88), clampf(muted.g * shade, 0.05, 0.88), clampf(muted.b * shade, 0.05, 0.88), 1.0)
	elif shard_type == 1:
		# Tiny flat pale smoky grey-white tempered glass crumbs (no bright cyan/blue cubes!)
		scale_v = Vector3(randf_range(0.24, 0.54), randf_range(0.14, 0.24), randf_range(0.22, 0.50))
		var glint := randf_range(0.82, 1.0)
		col = Color(0.68 * glint, 0.71 * glint, 0.73 * glint, 1.0)
	else:
		# Dark matte charcoal plastic/underbody trim fragments
		scale_v = Vector3(randf_range(0.42, 0.92), randf_range(0.14, 0.24), randf_range(0.36, 0.82))
		var dk := randf_range(0.08, 0.15)
		col = Color(dk, dk, dk * 1.03, 1.0)
	var shard := {
		"pos": pos + jitter,
		"vel": car_vel * randf_range(0.15, 0.42) + spread,
		"ground_y": ground_y,
		"rot": Vector3(randf_range(0.0, TAU), randf_range(0.0, TAU), randf_range(0.0, TAU)),
		"rot_v": Vector3(randf_range(-12.0, 12.0), randf_range(-10.0, 10.0), randf_range(-12.0, 12.0)),
		"scale": scale_v,
		"col": col,
		"drag": 2.4 if shard_type == 0 else 0.9,
		"settled": false,
		"dirty": true,
	}
	if log != null and log.now >= 0.0:
		log.shards.append([log.now, shard.duplicate(), shard])
	_put_shard(shard, cap)


func _put_shard(shard: Dictionary, cap: int) -> void:
	var idx := 0
	if _debris.size() < cap:
		idx = _debris.size()
		_debris.append(shard)
	else:
		idx = _debris_write % cap
		_debris[idx] = shard
		_debris_write = (idx + 1) % cap
	_debris_batch.set_instance_color(idx, shard["col"])
	var basis := Basis.from_euler(shard["rot"]).scaled(shard["scale"])
	_debris_batch.set_instance_transform(idx, Transform3D(basis, shard["pos"]))
	_debris_batch.visible_instance_count = _debris.size()
	if _debris_inst and not _debris_inst.visible:
		_debris_inst.visible = true

func _update_debris(delta: float, sim_node: Node) -> void:
	if _debris_batch == null or _debris.is_empty():
		return
	var dt := minf(delta, 0.05)
	var cnt := mini(_debris.size(), _debris_batch.instance_count)
	for k in range(cnt):
		var sh: Dictionary = _debris[k]
		if bool(sh["settled"]):
			continue
		var vel: Vector3 = sh["vel"]
		var drag: float = float(sh["drag"])
		vel.y -= 13.8 * dt
		vel.x *= maxf(0.0, 1.0 - dt * drag)
		vel.z *= maxf(0.0, 1.0 - dt * drag)
		var pos: Vector3 = (sh["pos"] as Vector3) + vel * dt
		var rot: Vector3 = (sh["rot"] as Vector3) + (sh["rot_v"] as Vector3) * dt
		var gy: float = float(sh["ground_y"])
		if pos.y <= gy + 0.012:
			gy = sim_node.get_terrain_height_at(pos.x, pos.z)
			sh["ground_y"] = gy
		if pos.y <= gy + 0.010 and vel.y < 0.0:
			pos.y = gy + 0.008
			vel.y = -vel.y * 0.24
			vel.x *= 0.52
			vel.z *= 0.52
			sh["rot_v"] = (sh["rot_v"] as Vector3) * 0.40
			if absf(vel.y) < 0.32 and (vel.x * vel.x + vel.z * vel.z) < 0.12:
				# Settle flat on asphalt: zero physics CPU cost from this point onward!
				sh["settled"] = true
				vel = Vector3.ZERO
				rot = Vector3(0.0, rot.y, 0.0)
		sh["pos"] = pos
		sh["vel"] = vel
		sh["rot"] = rot
		var basis := Basis.from_euler(rot).scaled(sh["scale"] as Vector3)
		_debris_batch.set_instance_transform(k, Transform3D(basis, pos))
	_debris_batch.visible_instance_count = cnt
	if _debris_inst:
		_debris_inst.visible = (cnt > 0)

func spawn_explosion_burst(pos: Vector3, radius: float = 5.5, actor_idx: int = 0) -> void:
	var sc := clampf(radius / 5.5, 0.75, 1.5)
	_blast_flash_timer = 0.42
	_blast_flash_pos = pos + Vector3(0.0, 0.9, 0.0)
	_burst = {"flames": [], "smoke": [], "sparks": [], "flash": _blast_flash_pos}
	_emitting_burst = true
	for _i in range(20):
		var dir := Vector3(randf_range(-1.0, 1.0), randf_range(0.2, 1.15), randf_range(-1.0, 1.0)).normalized()
		_spawn_flame_puff(pos + dir * randf_range(0.2, 1.1) * sc + Vector3(0.0, 0.35, 0.0), dir * randf_range(2.5, 6.5) * sc, 1.0, 1.75 * sc)
	var max_smoke: int = maxi(BLAST_SMOKE_MIN, SMOKE_MAX_BY_Q[smoke_quality])
	for _s in range(14):
		var sdir := Vector3(randf_range(-1.0, 1.0), randf_range(0.45, 1.35), randf_range(-1.0, 1.0)).normalized()
		_spawn_smoke_puff(pos + sdir * randf_range(0.4, 1.6) * sc + Vector3(0.0, 0.85, 0.0), sdir * randf_range(3.5, 8.0) * sc, 0.94, max_smoke, Color(0.07, 0.07, 0.08, 1.0), 0)
	for _k in range(14):
		_spawn_spark(pos + Vector3(0.0, 0.4, 0.0), Vector3(randf_range(-8.0, 8.0), randf_range(-3.0, 2.0), randf_range(-8.0, 8.0)), 1.0)
	_emitting_burst = false
	var max_debris: int = DEBRIS_MAX_BY_Q[_aux_quality]
	if max_debris > 0:
		var paint_col: Color = _actor_paint_colors.get(actor_idx, Color(0.55, 0.58, 0.62, 1.0))
		for _dp in range(16):
			_spawn_debris_shard(pos + Vector3(0.0, 0.7, 0.0), Vector3(randf_range(-7.5, 7.5), randf_range(2.5, 7.5), randf_range(-7.5, 7.5)), pos.y - 0.5, paint_col, 0, 1.0, max_debris)
		for _dg in range(12):
			_spawn_debris_shard(pos + Vector3(0.0, 0.9, 0.0), Vector3(randf_range(-6.5, 6.5), randf_range(2.0, 6.5), randf_range(-6.5, 6.5)), pos.y - 0.5, Color(0.68, 0.71, 0.73, 1.0), 1, 1.0, max_debris)
		for _dt in range(10):
			_spawn_debris_shard(pos + Vector3(0.0, 0.5, 0.0), Vector3(randf_range(-6.0, 6.0), randf_range(2.0, 6.0), randf_range(-6.0, 6.0)), pos.y - 0.5, Color(0.11, 0.11, 0.13, 1.0), 2, 1.0, max_debris)

# Capture the particles just emitted by spawn_explosion_burst, including
# their random velocities. A separate renderer advances these during replay.
func burst_state() -> Dictionary:
	return _burst.duplicate(true)


## Draws the effects as they were at that time of the recording. Going on from the last call it only adds what is new.
func play(rec: ReplayEffects, time: float, sim_node: RoRSimulationNode) -> void:
	const CATCH_UP := 2.2          # s; hardly any particle lives longer
	const STEP := 0.05
	var from := _played
	if from < 0.0 or time < from or time - from > 0.6:
		from = time - CATCH_UP
		_start_over(rec, from, time, sim_node)
	_track_time = time
	spray.show_at(time)
	_track_material.set_shader_parameter("elapsed", time)
	_puddle_material.set_shader_parameter("elapsed", time)
	while _next[1] < rec.skids.size() and rec.skids[_next[1]][0] <= time and _tracks.instance_count > 0:
		var e: Array = rec.skids[_next[1]]
		_write_skid(e[1], e[2], e[3], e[0])
		_track_write = (_track_write + 1) % _tracks.instance_count
		_next[1] += 1
	while _next[2] < rec.puddles.size() and rec.puddles[_next[2]][0] <= time and _puddle_batch.instance_count > 0:
		var e: Array = rec.puddles[_next[2]]
		var custom: Color = e[3]
		custom.a = e[0]
		_write_puddle(e[1] % _puddle_batch.instance_count, e[2], custom)
		_next[2] += 1
	var t := from
	while true:
		var step := minf(time - t, STEP)
		t += step
		_quiet = time - t > 0.00001
		while _next[0] < rec.events.size() and rec.events[_next[0]][0] <= t + 0.00001:
			if rec.events[_next[0]][1] == ReplayEffects.Kind.SPLASH:
				spray.put(rec.events[_next[0]][2].pieces, rec.events[_next[0]][0])
			else:
				_bring_back(rec.events[_next[0]][1], rec.events[_next[0]][2].duplicate())
			_next[0] += 1
		while _next[3] < rec.shards.size() and rec.shards[_next[3]][0] <= t + 0.00001:
			if _debris_batch.instance_count > 0:
				_put_shard(rec.shards[_next[3]][1].duplicate(), _debris_batch.instance_count)
			_next[3] += 1
		_fire.age += step
		_update_flames(step, _fire.int if _fire.age < 0.12 else 0.0, _fire.pos)
		_update_coolant_drops(step)
		_update_clods(step, sim_node)
		_update_smoke_puffs(step)
		_update_sparks(step)
		_update_debris(step, sim_node)
		if not _quiet:
			break
	spray.show_at(time)
	_played = time


func _bring_back(kind: ReplayEffects.Kind, item: Dictionary) -> void:
	match kind:
		ReplayEffects.Kind.PUFF:
			_push_puff(item, _particles[0].instance_count)
		ReplayEffects.Kind.SPARK:
			_queue(_sparks, item, MAX_SPARKS)
		ReplayEffects.Kind.CLOD:
			_queue(_clods, item, _clod_cap())
		ReplayEffects.Kind.DROP:
			_queue(_coolant_drops, item, _coolant_batch.instance_count)
		ReplayEffects.Kind.FLAME:
			_queue(_flames, item, MAX_FLAMES)
		ReplayEffects.Kind.FIRE:
			_fire = {"int": item.int, "pos": item.pos, "age": 0.0}


## Somewhere else in the recording: particles from a little earlier, what lies on the ground from much earlier.
func _start_over(rec: ReplayEffects, from: float, time: float, sim_node: RoRSimulationNode) -> void:
	clear_all()
	_fire.age = 1.0
	for i in _puddle_batch.instance_count:
		_puddle_batch.set_instance_transform(i, Transform3D(Basis.from_scale(Vector3.ONE * 0.0001), Vector3.ZERO))
	_next = [ReplayEffects.first_after(rec.events, from), maxi(0, ReplayEffects.first_after(rec.skids, time) - _tracks.instance_count), 0,
		ReplayEffects.first_after(rec.shards, from)]
	for k in range(maxi(0, _next[3] - _debris_batch.instance_count), _next[3]):
		var born: Dictionary = rec.shards[k][1]
		var live: Dictionary = rec.shards[k][2]
		if bool(live.settled):
			born = live
		_put_shard(born.duplicate(), _debris_batch.instance_count)
	for k in 60 if _debris.any(func(sh: Dictionary) -> bool: return not sh.settled) else 0:
		_update_debris(0.05, sim_node)


func seek_burst(state: Dictionary, age: float, previous: float) -> void:
	if previous < 0 or age < previous:
		_flames = state.flames.duplicate(true)
		_puffs = state.smoke.duplicate(true)
		_sparks = state.sparks.duplicate(true)
		_blast_flash_timer = 0.42
		_blast_flash_pos = state.flash
		previous = 0.0
	var remaining := age - previous
	while true:
		var step := minf(remaining, 0.05)
		_update_flames(step, 0, Vector3.ZERO)
		_update_smoke_puffs(step)
		_update_sparks(step)
		remaining -= step
		if remaining <= 0.00001:
			break


func _update_flames(delta: float, max_fire_int: float, light_pos: Vector3) -> void:
	if _flame_batch == null:
		return
	var dt := minf(delta, 0.05)
	var i := _flames.size() - 1
	while i >= 0:
		var fl: Dictionary = _flames[i]
		fl["age"] = float(fl["age"]) + dt
		if float(fl["age"]) >= float(fl["max_age"]):
			_flames.remove_at(i)
		else:
			var vel: Vector3 = fl["vel"]
			var jdir: Vector3 = fl.get("dir", Vector3.ZERO)
			if jdir.length_squared() > 0.01:
				vel *= maxf(0.0, 1.0 - dt * 4.5)
			else:
				vel.y += 1.8 * dt
				vel.x *= maxf(0.0, 1.0 - dt * 2.4)
				vel.z *= maxf(0.0, 1.0 - dt * 2.4)
			fl["vel"] = vel
			fl["pos"] = (fl["pos"] as Vector3) + vel * dt
			fl["size"] = float(fl["size"]) + float(fl["grow"]) * dt
		i -= 1
	if _quiet:
		return

	var cam := get_viewport().get_camera_3d()
	var cam_pos := cam.global_position if cam else Vector3(0.0, 2.0, 5.0)
	var cnt := mini(_flames.size(), MAX_FLAMES)
	for k in range(cnt):
		var fl: Dictionary = _flames[k]
		var t: float = clampf(float(fl["age"]) / float(fl["max_age"]), 0.0, 1.0)
		var fpos: Vector3 = fl["pos"]
		var jdir: Vector3 = fl.get("dir", Vector3.ZERO)
		var is_jet := jdir.length_squared() > 0.01
		var sz: float = float(fl["size"])
		var basis: Basis
		var draw_pos := fpos
		if is_jet:
			# Directional cylindrical billboard strictly aligned with exhaust pipe axis jdir (even upside-down/sideways!)
			var axis := jdir.normalized()
			var to_cam := cam_pos - fpos
			var perp := to_cam - axis * to_cam.dot(axis)
			if perp.length_squared() < 1e-4:
				perp = axis.cross(Vector3.UP)
				if perp.length_squared() < 1e-4:
					perp = axis.cross(Vector3.RIGHT)
			perp = perp.normalized()
			var right := axis.cross(perp).normalized()
			var jet_len := sz * 1.48
			var jet_w := sz * 0.58
			basis = Basis(right * jet_w, axis * jet_len, perp * sz)
			# Anchor jet flame base flush inside the exhaust pipe rim so it shoots seamlessly OUT of the pipe!
			draw_pos = fpos + axis * (jet_len * 0.44)
		else:
			# Upright Y-axis cylindrical billboard so bonfire flame tongues rise vertically toward the sky!
			var to_cam := Vector3(cam_pos.x - fpos.x, 0.0, cam_pos.z - fpos.z)
			if to_cam.length_squared() < 1e-4:
				to_cam = Vector3.BACK
			else:
				to_cam = to_cam.normalized()
			var right := Vector3.UP.cross(to_cam).normalized()
			basis = Basis(right * (sz * 0.82), Vector3.UP * (sz * 1.38), to_cam * sz)
		var fade := clampf(t / 0.14, 0.0, 1.0) * pow(1.0 - t, 1.15)
		_flame_batch.set_instance_transform(k, Transform3D(basis, draw_pos))
		_flame_batch.set_instance_color(k, Color(1.0, 1.0, 1.0, float(fl["alpha"]) * fade))
		_flame_batch.set_instance_custom_data(k, Color(float(fl.get("phase", 0.0)), t, 1.0 if is_jet else 0.0, 0.0))
	_flame_batch.visible_instance_count = cnt
	if _flame_inst:
		_flame_inst.visible = (cnt > 0)

	if _fire_light != null:
		if _blast_flash_timer > 0.0:
			_blast_flash_timer = maxf(0.0, _blast_flash_timer - dt)
			var bt := _blast_flash_timer / 0.42
			_fire_light.visible = true
			_fire_light.global_position = _blast_flash_pos
			_fire_light.omni_range = 24.0
			_fire_light.light_color = Color(1.0, 0.72, 0.30)
			_fire_light.light_energy = 12.0 * bt * bt
		elif max_fire_int > 0.02:
			_fire_light.visible = true
			_fire_light.global_position = light_pos
			_fire_light.omni_range = 8.5 + max_fire_int * 4.5
			_fire_light.light_color = Color(1.0, 0.46, 0.10)
			var flicker := 0.82 + 0.36 * sin(_track_time * 27.0) * cos(_track_time * 17.0)
			_fire_light.light_energy = (1.6 + max_fire_int * 3.2) * flicker
		else:
			_fire_light.visible = false
			_fire_light.light_energy = 0.0
