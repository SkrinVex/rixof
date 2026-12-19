extends Node
## Missions mode: AngelScript missions (.as) run by the RoRScriptEngine GDExtension class.
##
## Missions are only active when MISSIONS is picked on the map selector; free roam shows no
## markers, no HUD and runs no scripts. Sources, all listed on the mission board:
##   res://missions/*.as                 built-in, work on any map (routes are generated)
##   <map folder>/missions/*.as           shipped with a map mod
##   user://missions/*.as                 the player's / modder's own, any map
##   user://missions/<map id>/*.as        the player's own, for one map
## Every script gets the API bound in _bind_api() (see docs/MISSIONS.md) and is called back:
##   void onStart()   void onUpdate(float dt)   void onCheckpoint(int id)

const BUILTIN_DIR := "res://missions"
const USER_DIR := "user://missions"
const PROGRESS_FILE := "user://missions_progress.json"
const MAX_SCRIPT_BYTES := 512 * 1024
const MEDAL_NAMES := ["", "BRONZE", "SILVER", "GOLD"]
const MEDAL_NAMES_RU := ["", "БРОНЗА", "СЕРЕБРО", "ЗОЛОТО"]
const MEDAL_COLORS := [Color(0.6, 0.65, 0.7), Color(0.80, 0.52, 0.30), Color(0.78, 0.82, 0.88), Color(1.0, 0.80, 0.22)]

signal mission_finished(success: bool, result: float)

var main: Node
var mode_enabled := false          # MISSIONS mode for the loaded map
var catalog: Array = []            # [{key, path, title, title_ru, desc, desc_ru, order, source}]
var progress: Dictionary = {}      # key -> {best, medal, done, plays}

var engine: RefCounted = null
var active: Dictionary = {}        # catalog entry of the running mission
var running := false
var finished := false
var mission_t := 0.0
var _timer_on := false
var _timer_t := 0.0
var _countdown := -1.0
var _score := -1.0
var _show_score := false
var _medals := {}                  # {gold, silver, bronze, lower}
var _objective := ""
var _status := ""
var _start_pos := Vector3.ZERO
var _start_yaw := 0.0
var _damage_base := 0
var _prev_pos := Vector3.ZERO
var _vel := Vector3.ZERO
var _have_prev := false
var _rng := RandomNumberGenerator.new()

var checkpoints := {}              # id -> {pos, radius, node, next}
var _next_cp := -1
var _cp_seq := 1

# UI
var hud: PanelContainer
var _lbl_title: Label
var _lbl_obj: Label
var _lbl_status: Label
var _lbl_timer: Label
var _arrow: Control
var _msg_panel: PanelContainer
var _msg_lbl: Label
var _msg_t := 0.0
var board: PanelContainer
var _board_list: VBoxContainer
var _board_title: Label
var _board_abort: Button
var result_panel: PanelContainer
var _res_title: Label
var _res_text: Label
var _res_medal: Label
var _res_best: Label
var _cp_material: ShaderMaterial
var _cp_root: Node3D


func setup(m: Node) -> void:
	main = m
	name = "MissionManager"
	_rng.randomize()
	_load_progress()
	_build_ui()


# ============================================================================ catalog

## Map loaded (or reloaded): pick up the mode from the map selector and list the missions.
func on_map_loaded(missions_on: bool) -> void:
	abort(false)
	mode_enabled = missions_on
	scan_catalog()
	if main.has_method("_refresh_quick_missions_btn"):
		main._refresh_quick_missions_btn()
	if mode_enabled:
		open_board()


func scan_catalog() -> void:
	catalog.clear()
	_scan_dir(BUILTIN_DIR, "builtin")
	var t_entry: Dictionary = _terrain_entry()
	var tdir := str(t_entry.get("dir", ""))
	if not tdir.is_empty():
		_scan_dir(tdir.path_join("missions"), "map")
	_scan_dir(USER_DIR, "user")
	var tid := str(t_entry.get("id", ""))
	if not tid.is_empty():
		_scan_dir(USER_DIR.path_join(tid.validate_filename()), "user")
	catalog.sort_custom(func(a, b):
		if int(a["order"]) != int(b["order"]):
			return int(a["order"]) < int(b["order"])
		return str(a["key"]) < str(b["key"]))


func _terrain_entry() -> Dictionary:
	if main.TERRAIN_CATALOG.is_empty():
		return {}
	return main.TERRAIN_CATALOG[clampi(int(main.selected_terrain_idx), 0, main.TERRAIN_CATALOG.size() - 1)]


func _scan_dir(dir: String, source: String) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	for f in d.get_files():
		# Exported builds list "x.as.remap"/".import" style names for some resources; .as is plain text.
		var fname := f.trim_suffix(".remap")
		if fname.get_extension().to_lower() != "as":
			continue
		var path := dir.path_join(fname)
		var meta := read_header(path)
		if meta.is_empty():
			continue
		meta["path"] = path
		meta["source"] = source
		meta["key"] = source + ":" + fname.get_basename() + ("" if source == "builtin" else "@" + str(_terrain_entry().get("id", "")))
		catalog.append(meta)


## Reads the `// @key: value` header of a mission script. {} when it is not a mission.
static func read_header(path: String) -> Dictionary:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {}
	var meta := {"title": path.get_file().get_basename(), "title_ru": "", "desc": "", "desc_ru": "", "order": 100, "mission": false}
	var n := 0
	while not f.eof_reached() and n < 40:
		var line := f.get_line().strip_edges()
		n += 1
		if not line.begins_with("//"):
			if not line.is_empty():
				break
			continue
		var body := line.trim_prefix("//").strip_edges()
		if not body.begins_with("@"):
			continue
		var sep := body.find(":")
		var key := (body.substr(1, sep - 1) if sep > 0 else body.substr(1)).strip_edges().to_lower()
		var val := body.substr(sep + 1).strip_edges() if sep > 0 else ""
		match key:
			"mission": meta["mission"] = true
			"title", "title_ru", "desc", "desc_ru": meta[key] = val
			"order": meta["order"] = int(val)
	return meta if bool(meta["mission"]) else {}


func title_of(m: Dictionary) -> String:
	return str(m["title_ru"]) if Loc.is_ru() and not str(m.get("title_ru", "")).is_empty() else str(m.get("title", ""))


func desc_of(m: Dictionary) -> String:
	return str(m["desc_ru"]) if Loc.is_ru() and not str(m.get("desc_ru", "")).is_empty() else str(m.get("desc", ""))


# ============================================================================ run

func start(m: Dictionary) -> bool:
	abort(false)
	var f := FileAccess.open(str(m["path"]), FileAccess.READ)
	if f == null or f.get_length() > MAX_SCRIPT_BYTES:
		main._show_hud_toast(Loc.t("Cannot read the mission script", "Не удалось прочитать скрипт задания"), 2.4)
		return false
	var src := f.get_as_text()
	if not ClassDB.class_exists("RoRScriptEngine"):
		main._show_hud_toast(Loc.t("Scripting is not available in this build", "В этой сборке нет поддержки скриптов"), 2.4)
		return false
	engine = ClassDB.instantiate("RoRScriptEngine")
	engine.set_host(self)
	engine.set_budget_ms(60)
	_bind_api()
	if not engine.compile(str(m["path"]).get_file().get_basename(), src):
		var err: String = engine.get_last_error()
		printerr("[Missions] compile failed: %s\n%s" % [m["path"], "\n".join(engine.get_messages())])
		push_warning("[Missions] compile failed: %s\n%s" % [m["path"], "\n".join(engine.get_messages())])
		main._show_hud_toast(Loc.t("Mission script error: ", "Ошибка в скрипте задания: ") + err, 5.0)
		engine = null
		return false
	active = m
	running = true
	finished = false
	mission_t = 0.0
	_timer_on = false
	_timer_t = 0.0
	_countdown = -1.0
	_score = -1.0
	_show_score = false
	_medals = {}
	_objective = ""
	_status = ""
	_have_prev = false
	var sim: Node = main.sim_node
	# Every attempt starts with a whole, standing car where the player is now.
	_start_pos = sim.get_vehicle_position()
	var fwd: Vector3 = sim.get_vehicle_direction()
	_start_yaw = atan2(fwd.x, fwd.z)
	_reset_car()
	_damage_base = _damage_now()
	board.visible = false
	result_panel.visible = false
	hud.visible = true
	_lbl_title.text = title_of(m).to_upper()
	_place.call_deferred(hud, Control.PRESET_CENTER_TOP, 72.0)
	var key := str(m["key"])
	var p: Dictionary = progress.get(key, {})
	p["plays"] = int(p.get("plays", 0)) + 1
	progress[key] = p
	_save_progress()
	_call("onStart")
	return true


func retry() -> void:
	if active.is_empty():
		return
	var m := active
	var sim: Node = main.sim_node
	sim.teleport_active_vehicle(_start_pos + Vector3(0, 0.3, 0), _start_yaw, true)
	await get_tree().process_frame
	start(m)


## Stops the running mission (markers and HUD go away). `to_board` reopens the list.
func abort(to_board := false) -> void:
	if engine != null and running and not finished and engine.has_function("onAbort"):
		engine.call_function("onAbort", [])
	running = false
	finished = false
	engine = null
	active = {}
	_clear_checkpoints()
	if hud != null:
		hud.visible = false
		result_panel.visible = false
		_msg_panel.visible = false
	main.mission_map_points = []
	if to_board:
		open_board()


func _reset_car() -> void:
	var sim: Node = main.sim_node
	sim.teleport_active_vehicle(_start_pos + Vector3(0, 0.3, 0), _start_yaw, true)


func _call(fn: String, args: Array = []) -> Variant:
	if engine == null or not engine.has_function(fn):
		return null
	var r: Variant = engine.call_function(fn, args)
	var err: String = engine.get_last_error()
	if not err.is_empty():
		push_warning("[Missions] " + err)
		main._show_hud_toast(Loc.t("Mission script error: ", "Ошибка в скрипте задания: ") + err, 5.0)
		engine.clear_messages()
	return r


func tick(delta: float) -> void:
	if _msg_t > 0.0:
		_msg_t -= delta
		if _msg_t <= 0.0:
			_msg_panel.visible = false
	if not running or finished or engine == null:
		return
	var playing: bool = main.app_state == main.AppState.PLAYING and not bool(main.physics_frozen)
	var dt: float = delta * float(main.time_scale) if playing else 0.0
	var sim: Node = main.sim_node
	if sim.get_vehicle_count() <= 0:
		return
	var pos: Vector3 = sim.get_vehicle_position()
	if _have_prev and delta > 0.0:
		var v: Vector3 = (pos - _prev_pos) / delta
		if v.length() < 150.0:   # teleports are not speed
			_vel = _vel.lerp(v, clampf(delta * 8.0, 0.0, 1.0))
	_prev_pos = pos
	_have_prev = true
	if dt <= 0.0:
		_update_hud()
		return
	mission_t += dt
	if _timer_on:
		_timer_t += dt
	# Checkpoints the car drove through (only the "next" one when the script set one).
	for id in checkpoints.keys():
		if not checkpoints.has(id):
			continue
		if _next_cp >= 0 and id != _next_cp:
			continue
		var cp: Dictionary = checkpoints[id]
		var c: Vector3 = cp["pos"]
		var r: float = cp["radius"]
		if Vector2(pos.x - c.x, pos.z - c.z).length() <= r and absf(pos.y - c.y) <= r + 6.0:
			_call("onCheckpoint", [id])
			if finished or engine == null:
				return
	_call("onUpdate", [dt])
	_update_hud()


# ============================================================================ script API

func _bind_api() -> void:
	var api := [
		["void print(const string &in)", "api_log"],
		["string t(const string &in, const string &in)", "api_t"],
		["bool isRussian()", "api_is_ru"],
		["void message(const string &in, float)", "api_message"],
		["void setObjective(const string &in)", "api_objective"],
		["void setStatus(const string &in)", "api_status"],
		["float missionTime()", "api_time"],
		["void startTimer()", "api_start_timer"],
		["void stopTimer()", "api_stop_timer"],
		["float timer()", "api_timer"],
		["void showCountdown(float)", "api_countdown"],
		["void setScore(float)", "api_set_score"],
		["void setMedals(float, float, float, bool)", "api_set_medals"],
		["float bestResult()", "api_best"],
		["void finish(bool, float, const string &in)", "api_finish"],
		["vector3 playerPos()", "api_player_pos"],
		["vector3 playerDir()", "api_player_dir"],
		["vector3 playerVelocity()", "api_player_vel"],
		["float speedKmh()", "api_speed"],
		["float driftAngle()", "api_drift"],
		["int damage()", "api_damage"],
		["bool isWinter()", "api_is_winter"],
		["float groundY(float, float)", "api_ground_y"],
		["bool isRoad(const vector3 &in)", "api_is_road"],
		["float waterLevel()", "api_water"],
		["array<vector3>@ makeRoute(const vector3 &in, const vector3 &in, int, float)", "api_make_route"],
		["vector3 findHighPoint(const vector3 &in, float)", "api_high_point"],
		["int addCheckpoint(const vector3 &in, float)", "api_add_cp"],
		["void setNextCheckpoint(int)", "api_set_next"],
		["void removeCheckpoint(int)", "api_remove_cp"],
		["void clearCheckpoints()", "api_clear_cps"],
		["float random(float, float)", "api_random"],
		["void resetCar()", "api_reset_car"],
	]
	for b in api:
		if not engine.bind(b[0], b[1]):
			push_warning("[Missions] cannot bind " + str(b[0]))


func api_log(s: String) -> void:
	print("[Mission] ", s)


func api_t(en: String, ru: String) -> String:
	return ru if Loc.is_ru() and not ru.is_empty() else en


func api_is_ru() -> bool:
	return Loc.is_ru()


func api_message(s: String, sec: float) -> void:
	var changed := _msg_lbl.text != s or not _msg_panel.visible
	_msg_lbl.text = s
	_msg_panel.visible = not s.is_empty()
	if changed:
		_place.call_deferred(_msg_panel, Control.PRESET_CENTER_TOP, 190.0)
	_msg_t = clampf(sec, 0.5, 30.0)


func api_objective(s: String) -> void:
	_objective = s


func api_status(s: String) -> void:
	_status = s


func api_time() -> float:
	return mission_t


func api_start_timer() -> void:
	_timer_on = true
	_timer_t = 0.0


func api_stop_timer() -> void:
	_timer_on = false


func api_timer() -> float:
	return _timer_t


func api_countdown(limit: float) -> void:
	_countdown = limit


func api_set_score(v: float) -> void:
	_score = v
	_show_score = true


func api_set_medals(gold: float, silver: float, bronze: float, lower_is_better: bool) -> void:
	_medals = {"gold": gold, "silver": silver, "bronze": bronze, "lower": lower_is_better}


func api_best() -> float:
	var p: Dictionary = progress.get(str(active.get("key", "")), {})
	return float(p.get("best", -1.0))


func api_finish(success: bool, result: float, text: String) -> void:
	if finished:
		return
	finished = true
	_timer_on = false
	_clear_checkpoints()
	main.mission_map_points = []
	var medal := medal_for(result) if success else 0
	var key := str(active.get("key", ""))
	var p: Dictionary = progress.get(key, {})
	var lower := bool(_medals.get("lower", true))
	var old_best := float(p.get("best", -1.0))
	var new_record := false
	if success:
		p["done"] = true
		if old_best < 0.0 or (result < old_best if lower else result > old_best):
			p["best"] = result
			new_record = old_best >= 0.0
		p["medal"] = maxi(int(p.get("medal", 0)), medal)
	progress[key] = p
	_save_progress()
	_show_result(success, result, text, medal, new_record)
	mission_finished.emit(success, result)


func medal_for(result: float) -> int:
	if _medals.is_empty():
		return 0
	var lower := bool(_medals["lower"])
	for i in 3:
		var lim: float = [float(_medals["gold"]), float(_medals["silver"]), float(_medals["bronze"])][i]
		if (result <= lim) if lower else (result >= lim):
			return 3 - i
	return 0


func api_player_pos() -> Vector3:
	return main.sim_node.get_vehicle_position()


func api_player_dir() -> Vector3:
	return main.sim_node.get_vehicle_direction()


func api_player_vel() -> Vector3:
	return _vel


func api_speed() -> float:
	return float(main.sim_node.get_telemetry_dict().get("speed_kmh", 0.0))


## Angle between where the car points and where it goes (degrees); 0 when slow.
func api_drift() -> float:
	var v := Vector2(_vel.x, _vel.z)
	if v.length() < 3.0:
		return 0.0
	var d: Vector3 = main.sim_node.get_vehicle_direction()
	var f := Vector2(d.x, d.z)
	if f.length() < 0.1:
		return 0.0
	var a := rad_to_deg(absf(f.normalized().angle_to(v.normalized())))
	return 180.0 - a if a > 90.0 else a


func api_damage() -> int:
	return maxi(_damage_now() - _damage_base, 0)


func _damage_now() -> int:
	var t: Dictionary = main.sim_node.get_telemetry_dict()
	return int(t.get("deformed_beams", 0)) + int(t.get("broken_beams", 0)) * 3


func api_is_winter() -> bool:
	return bool(main.winter_mode)


func api_ground_y(x: float, z: float) -> float:
	return float(main.sim_node.get_surface_height_at(x, z))


func api_is_road(p: Vector3) -> bool:
	return road_weight(p) >= 0.9


func api_water() -> float:
	var sim: Node = main.sim_node
	return float(sim.get_water_level()) if sim.has_water() else -1.0e6


static func _road_kind(gm: String) -> float:
	gm = gm.to_lower()
	if gm.contains("asphalt") or gm.contains("concrete") or gm.contains("road") or gm.contains("tarmac"):
		return 1.0
	if gm.contains("gravel") or gm.contains("cobble") or gm.contains("paved"):
		return 0.6
	return 0.0


func road_weight(p: Vector3) -> float:
	return _road_kind(str(main.sim_node.get_ground_model_name_at(p.x, p.z)))


## A drivable route of `count` points about `spacing` metres apart, heading roughly along
## `dir`: no water, no buildings, no steep slopes; roads are preferred when the map has them.
func api_make_route(from: Vector3, dir: Vector3, count: int, spacing: float) -> Array:
	count = clampi(count, 1, 40)
	spacing = clampf(spacing, 20.0, 600.0)
	var out: Array = []
	var cur := from
	var heading := atan2(dir.x, dir.z)
	for i in count:
		var best := _route_step(cur, heading, spacing, out, deg_to_rad(60.0))
		if best.is_empty():
			best = _route_step(cur, heading, spacing, out, PI)
		if best.is_empty():
			break
		var p: Vector3 = best["pos"]
		out.append(p)
		heading = float(best["heading"])
		cur = p
	return out


func _route_step(cur: Vector3, heading: float, spacing: float, prev: Array, spread: float) -> Dictionary:
	var best := {}
	var best_score := -1.0e9
	var rect: Rect2 = _world_rect()
	for k in 28:
		var ang := heading + _rng.randf_range(-spread, spread)
		var dist := spacing * _rng.randf_range(0.8, 1.2)
		var p := cur + Vector3(sin(ang), 0.0, cos(ang)) * dist
		if rect.size.x > 1.0 and not rect.grow(-25.0).has_point(Vector2(p.x, p.z)):
			continue
		var seg := _segment_score(cur, p)
		if seg <= -1.0e8:
			continue
		var too_close := false
		for q in prev:
			if Vector2(q.x - p.x, q.z - p.z).length() < spacing * 0.6:
				too_close = true
				break
		if too_close:
			continue
		var score := seg - absf(wrapf(ang - heading, -PI, PI)) * 0.8
		if score > best_score:
			best_score = score
			p.y = api_ground_y(p.x, p.z)
			best = {"pos": p, "heading": ang}
	return best


## Drivability of a straight segment: -1e9 when blocked, else road share minus roughness.
func _segment_score(a: Vector3, b: Vector3) -> float:
	var sim: Node = main.sim_node
	var water := api_water()
	var steps := 10
	var road := 0.0
	var last_y := NAN
	var rough := 0.0
	var step_len := Vector2(b.x - a.x, b.z - a.z).length() / float(steps)
	for i in range(1, steps + 1):
		var p := a.lerp(b, float(i) / float(steps))
		var ground := float(sim.get_terrain_height_at(p.x, p.z))
		var surf := float(sim.get_surface_height_at(p.x, p.z))
		if surf - ground > 1.2:
			return -1.0e9     # a building / wall / big object
		if surf < water + 0.4:
			return -1.0e9
		if not is_nan(last_y):
			var grade := absf(surf - last_y) / maxf(step_len, 1.0)
			if grade > 0.28:
				return -1.0e9
			rough += grade
		last_y = surf
		road += road_weight(p)
	return road / float(steps) * 3.0 - rough


func _world_rect() -> Rect2:
	var sim: Node = main.sim_node
	if sim.has_method("get_terrain_world_rect"):
		var r: Variant = sim.get_terrain_world_rect()
		if r is Rect2:
			return r
		if r is Dictionary and r.has("x"):
			return Rect2(float(r["x"]), float(r["z"]), float(r.get("w", r.get("width", 0.0))), float(r.get("h", r.get("depth", 0.0))))
	return Rect2()


## Highest reachable-looking ground within `radius` of `from` (a hill top or a ridge).
func api_high_point(from: Vector3, radius: float) -> Vector3:
	radius = clampf(radius, 50.0, 3000.0)
	var best := from
	var best_y := -1.0e9
	var rect := _world_rect()
	var water := api_water()
	for ring in range(1, 9):
		var r := radius * float(ring) / 8.0
		var n := 8 + ring * 6
		for k in n:
			var ang := TAU * float(k) / float(n)
			var p := from + Vector3(sin(ang), 0.0, cos(ang)) * r
			if rect.size.x > 1.0 and not rect.grow(-30.0).has_point(Vector2(p.x, p.z)):
				continue
			var ground := float(main.sim_node.get_terrain_height_at(p.x, p.z))
			var surf := float(main.sim_node.get_surface_height_at(p.x, p.z))
			if surf - ground > 1.2 or surf < water + 0.4:
				continue
			if surf > best_y:
				best_y = surf
				best = Vector3(p.x, surf, p.z)
	return best


func api_add_cp(pos: Vector3, radius: float) -> int:
	var id := _cp_seq
	_cp_seq += 1
	radius = clampf(radius, 2.0, 60.0)
	checkpoints[id] = {"pos": pos, "radius": radius, "node": _make_cp_node(pos, radius), "next": false}
	_refresh_cp_visuals()
	return id


func api_set_next(id: int) -> void:
	_next_cp = id if checkpoints.has(id) else -1
	_refresh_cp_visuals()


func api_remove_cp(id: int) -> void:
	if not checkpoints.has(id):
		return
	var n: Node = checkpoints[id]["node"]
	if is_instance_valid(n):
		n.queue_free()
	checkpoints.erase(id)
	if _next_cp == id:
		_next_cp = -1
	_refresh_cp_visuals()


func api_clear_cps() -> void:
	_clear_checkpoints()


func api_random(a: float, b: float) -> float:
	return _rng.randf_range(a, b)


func api_reset_car() -> void:
	_reset_car()
	_have_prev = false
	_vel = Vector3.ZERO


func _clear_checkpoints() -> void:
	for id in checkpoints:
		var n: Node = checkpoints[id]["node"]
		if is_instance_valid(n):
			n.queue_free()
	checkpoints.clear()
	_next_cp = -1
	if main != null:
		main.mission_map_points = []


# ============================================================================ 3D markers

const CP_SHADER := """
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, blend_mix, shadows_disabled;
uniform vec4 tint : source_color = vec4(1.0, 0.55, 0.1, 1.0);
uniform float strength = 1.0;
varying float h;
void vertex() { h = UV.y; }
void fragment() {
	// A light column: bright at the ground, fading up; soft vertical streaks.
	float fade = pow(1.0 - h, 1.3);
	float streak = 0.8 + 0.2 * sin(UV.x * 6.2831 * 12.0 + TIME * 1.5);
	ALBEDO = tint.rgb * (1.2 + 0.6 * fade);
	ALPHA = clamp((0.15 + fade * 0.6) * streak * strength, 0.0, 1.0);
}
"""


func _make_cp_node(pos: Vector3, radius: float) -> Node3D:
	if _cp_root == null or not is_instance_valid(_cp_root):
		_cp_root = Node3D.new()
		_cp_root.name = "MissionMarkers"
		main.add_child(_cp_root)
	if _cp_material == null:
		var sh := Shader.new()
		sh.code = CP_SHADER
		_cp_material = ShaderMaterial.new()
		_cp_material.shader = sh
	var root := Node3D.new()
	root.position = pos
	var col := MeshInstance3D.new()
	var cyl := CylinderMesh.new()
	cyl.top_radius = radius
	cyl.bottom_radius = radius
	cyl.height = 40.0
	cyl.cap_top = false
	cyl.cap_bottom = false
	cyl.radial_segments = 40
	cyl.rings = 1
	col.mesh = cyl
	col.position = Vector3(0, 20.0 - 1.0, 0)
	col.material_override = _cp_material.duplicate()
	col.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	col.name = "Column"
	root.add_child(col)
	var ring := MeshInstance3D.new()
	var tor := TorusMesh.new()
	tor.inner_radius = radius - 0.35
	tor.outer_radius = radius
	tor.rings = 48
	ring.mesh = tor
	ring.position = Vector3(0, 0.25, 0)
	var rm := StandardMaterial3D.new()
	rm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	rm.albedo_color = Color(1.0, 0.6, 0.15)
	ring.material_override = rm
	ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	ring.name = "Ring"
	root.add_child(ring)
	_cp_root.add_child(root)
	return root


func _refresh_cp_visuals() -> void:
	var pts: Array = []
	var n := 0
	for id in checkpoints:
		var cp: Dictionary = checkpoints[id]
		var is_next: bool = _next_cp < 0 or id == _next_cp
		cp["next"] = is_next
		var node: Node3D = cp["node"]
		if is_instance_valid(node):
			var col := node.get_node("Column") as MeshInstance3D
			var mat := col.material_override as ShaderMaterial
			mat.set_shader_parameter("strength", 1.0 if is_next else 0.28)
			mat.set_shader_parameter("tint", Color(1.0, 0.55, 0.1) if is_next else Color(1.0, 0.85, 0.6))
			(node.get_node("Ring") as MeshInstance3D).visible = is_next
		n += 1
		pts.append({"pos": cp["pos"], "next": is_next, "label": ""})
	main.mission_map_points = pts


func next_target() -> Variant:
	if _next_cp >= 0 and checkpoints.has(_next_cp):
		return checkpoints[_next_cp]["pos"]
	if checkpoints.size() == 1:
		return checkpoints.values()[0]["pos"]
	return null


# ============================================================================ progress

func _load_progress() -> void:
	progress = {}
	if not FileAccess.file_exists(PROGRESS_FILE):
		return
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(PROGRESS_FILE))
	if d is Dictionary and d.get("missions") is Dictionary:
		progress = d["missions"]


func _save_progress() -> void:
	var f := FileAccess.open(PROGRESS_FILE, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify({"version": 1, "missions": progress}, "\t"))


static func fmt_time(sec: float) -> String:
	sec = maxf(sec, 0.0)
	var m := int(sec) / 60
	var s := fmod(sec, 60.0)
	return "%d:%04.1f" % [m, s]


func fmt_result(m: Dictionary, v: float) -> String:
	if v < 0.0:
		return "—"
	var key := str(m.get("key", ""))
	var unit := str(progress.get(key, {}).get("unit", ""))
	return fmt_time(v) if unit != "score" else str(int(round(v)))


# ============================================================================ UI

func _build_ui() -> void:
	# Inside the HUD root: hidden with the rest of the HUD in menus and photo mode.
	var layer: Node = main.hud_root
	# --- in-mission HUD: top centre
	hud = PanelContainer.new()
	hud.name = "MissionHud"
	hud.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud.custom_minimum_size = Vector2(340, 0)
	RixofUI.style_panel(hud, Color(0.06, 0.07, 0.09, 0.78), 2, 14, 8)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 2)
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud.add_child(vb)
	var top := HBoxContainer.new()
	top.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_child(top)
	_lbl_title = _mk_label(11, RixofUI.COL_ACCENT)
	_lbl_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top.add_child(_lbl_title)
	_lbl_timer = _mk_label(22, RixofUI.COL_TEXT)
	RixofUI.apply_mono(_lbl_timer, true)
	_lbl_timer.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	top.add_child(_lbl_timer)
	_lbl_obj = _mk_label(15, RixofUI.COL_TEXT)
	_lbl_obj.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_lbl_obj.custom_minimum_size = Vector2(320, 0)
	vb.add_child(_lbl_obj)
	var row := HBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vb.add_child(row)
	_arrow = Control.new()
	_arrow.custom_minimum_size = Vector2(26, 26)
	_arrow.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_arrow.draw.connect(_draw_arrow)
	row.add_child(_arrow)
	_lbl_status = _mk_label(13, Color(0.78, 0.84, 0.90))
	_lbl_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(_lbl_status)
	hud.visible = false
	layer.add_child(hud)

	# --- big centre message
	_msg_panel = PanelContainer.new()
	_msg_panel.name = "MissionMessage"
	_msg_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	RixofUI.style_panel(_msg_panel, Color(0.06, 0.07, 0.09, 0.72), 2, 22, 10)
	_msg_lbl = _mk_label(24, RixofUI.COL_TEXT)
	_msg_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_msg_panel.add_child(_msg_lbl)
	_msg_panel.visible = false
	layer.add_child(_msg_panel)

	# --- mission board
	board = _modal_panel("MissionBoard", Vector2(620, 0))
	var bv := VBoxContainer.new()
	bv.add_theme_constant_override("separation", 10)
	board.add_child(bv)
	var head := HBoxContainer.new()
	bv.add_child(head)
	_board_title = _mk_label(20, RixofUI.COL_TEXT)
	RixofUI.apply_mono(_board_title, true)
	_board_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(_board_title)
	var bclose := _mk_button(Loc.t("CLOSE", "ЗАКРЫТЬ"), "MissionBoardClose", false)
	bclose.pressed.connect(func(): board.visible = false)
	head.add_child(bclose)
	var hint := _mk_label(12, RixofUI.COL_TEXT_MUTED)
	hint.text = Loc.t("Missions start where your car stands. Add your own: AngelScript files in the missions folder (see docs).",
		"Задание начинается там, где стоит машина. Свои задания — файлы AngelScript в папке missions (см. документацию).")
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.custom_minimum_size = Vector2(580, 0)
	bv.add_child(hint)
	var sc := ScrollContainer.new()
	sc.custom_minimum_size = Vector2(0, 330)
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	bv.add_child(sc)
	_board_list = VBoxContainer.new()
	_board_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_board_list.add_theme_constant_override("separation", 6)
	sc.add_child(_board_list)
	_board_abort = _mk_button(Loc.t("ABORT MISSION", "ПРЕРВАТЬ ЗАДАНИЕ"), "MissionAbort", false)
	RixofUI.style_danger_button(_board_abort)
	_board_abort.pressed.connect(func(): abort(true))
	bv.add_child(_board_abort)
	layer.add_child(board)

	# --- result
	result_panel = _modal_panel("MissionResult", Vector2(440, 0))
	var rv := VBoxContainer.new()
	rv.add_theme_constant_override("separation", 8)
	result_panel.add_child(rv)
	_res_title = _mk_label(24, RixofUI.COL_TEXT)
	RixofUI.apply_mono(_res_title, true)
	_res_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	rv.add_child(_res_title)
	_res_medal = _mk_label(18, RixofUI.COL_ACCENT)
	_res_medal.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	rv.add_child(_res_medal)
	_res_text = _mk_label(15, RixofUI.COL_TEXT)
	_res_text.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_res_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	# A wrapped label needs a width, or its minimum height is one character per line.
	_res_text.custom_minimum_size = Vector2(400, 0)
	rv.add_child(_res_text)
	_res_best = _mk_label(13, RixofUI.COL_TEXT_MUTED)
	_res_best.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	rv.add_child(_res_best)
	var br := HBoxContainer.new()
	br.add_theme_constant_override("separation", 8)
	rv.add_child(br)
	var b_retry := _mk_button(Loc.t("RETRY", "ЕЩЁ РАЗ"), "MissionRetry", true)
	b_retry.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b_retry.pressed.connect(func(): retry())
	br.add_child(b_retry)
	var b_list := _mk_button(Loc.t("MISSIONS", "К ЗАДАНИЯМ"), "MissionToBoard", false)
	b_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b_list.pressed.connect(func(): abort(true))
	br.add_child(b_list)
	var b_free := _mk_button(Loc.t("DRIVE", "ПОКАТАТЬСЯ"), "MissionResultClose", false)
	b_free.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b_free.pressed.connect(func(): abort(false))
	br.add_child(b_free)
	layer.add_child(result_panel)


## Size a panel to its content and pin it (centre / top centre), `dy` pixels down.
func _place(p: Control, preset: int, dy: float) -> void:
	if not is_instance_valid(p):
		return
	p.size = Vector2.ZERO
	p.reset_size()
	p.set_anchors_and_offsets_preset(preset, Control.PRESET_MODE_MINSIZE)
	p.offset_top += dy
	p.offset_bottom += dy
	# Wrapped labels settle one layout pass later: fit once more on the next frame.
	if not p.has_meta("placed_twice"):
		p.set_meta("placed_twice", true)
		await get_tree().process_frame
		_place(p, preset, dy)
	else:
		p.remove_meta("placed_twice")


func _modal_panel(n: String, min_size: Vector2) -> PanelContainer:
	var p := PanelContainer.new()
	p.name = n
	p.custom_minimum_size = min_size
	p.mouse_filter = Control.MOUSE_FILTER_STOP
	RixofUI.style_panel(p, Color(0.07, 0.08, 0.10, 0.96), 2, 20, 16)
	p.visible = false
	return p


func _mk_label(fs: int, col: Color) -> Label:
	var l := Label.new()
	l.add_theme_font_size_override("font_size", fs)
	l.add_theme_color_override("font_color", col)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l


func _mk_button(t: String, n: String, accent: bool) -> Button:
	var b := Button.new()
	b.name = n
	b.text = t
	b.custom_minimum_size = Vector2(0, 44)
	b.add_theme_font_size_override("font_size", 14)
	if accent:
		RixofUI.style_accent_button(b)
	else:
		RixofUI.style_button(b)
	return b


func open_board() -> void:
	if not mode_enabled:
		return
	result_panel.visible = false
	var t_entry := _terrain_entry()
	_board_title.text = Loc.t("MISSIONS", "ЗАДАНИЯ") + "  ·  " + str(main._terrain_display_name(t_entry)).to_upper()
	for c in _board_list.get_children():
		c.queue_free()
	for m in catalog:
		_board_list.add_child(_mission_card(m))
	if catalog.is_empty():
		var l := _mk_label(14, RixofUI.COL_TEXT_MUTED)
		l.text = Loc.t("No missions found.", "Задания не найдены.")
		_board_list.add_child(l)
	_board_abort.visible = running and not finished
	board.visible = true
	_place.call_deferred(board, Control.PRESET_CENTER, 0.0)


func toggle_board() -> void:
	if board.visible:
		board.visible = false
	else:
		open_board()


func _mission_card(m: Dictionary) -> Control:
	var card := PanelContainer.new()
	card.name = "Mission_" + str(m["key"]).validate_node_name()
	RixofUI.style_panel(card, Color(0.12, 0.13, 0.16, 0.95), 2, 14, 10)
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 12)
	card.add_child(h)
	var v := VBoxContainer.new()
	v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	v.add_theme_constant_override("separation", 2)
	h.add_child(v)
	var t := _mk_label(16, RixofUI.COL_TEXT)
	t.text = title_of(m)
	if str(m["source"]) != "builtin":
		t.text += "   " + (Loc.t("[MAP]", "[КАРТА]") if str(m["source"]) == "map" else Loc.t("[CUSTOM]", "[СВОЁ]"))
	v.add_child(t)
	var d := _mk_label(12, Color(0.70, 0.76, 0.82))
	d.text = desc_of(m)
	d.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	d.custom_minimum_size = Vector2(380, 0)
	v.add_child(d)
	var p: Dictionary = progress.get(str(m["key"]), {})
	if p.has("best"):
		var medal := int(p.get("medal", 0))
		var bl := _mk_label(12, MEDAL_COLORS[medal])
		var unit := str(p.get("unit", "time"))
		var best_txt := fmt_time(float(p["best"])) if unit == "time" else str(int(round(float(p["best"]))))
		bl.text = Loc.t("Best: ", "Рекорд: ") + best_txt + ("   " + (MEDAL_NAMES_RU[medal] if Loc.is_ru() else MEDAL_NAMES[medal]) if medal > 0 else "")
		v.add_child(bl)
	var go := _mk_button(Loc.t("START", "НАЧАТЬ"), "MissionStart", true)
	go.custom_minimum_size = Vector2(120, 44)
	go.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	go.pressed.connect(func(): start(m))
	h.add_child(go)
	return card


func _show_result(success: bool, result: float, text: String, medal: int, new_record: bool) -> void:
	hud.visible = false
	_msg_panel.visible = false
	_res_title.text = Loc.t("MISSION COMPLETE", "ЗАДАНИЕ ВЫПОЛНЕНО") if success else Loc.t("MISSION FAILED", "НЕ ВЫПОЛНЕНО")
	_res_title.add_theme_color_override("font_color", RixofUI.COL_ACCENT if success else RixofUI.COL_RED)
	_res_medal.text = (MEDAL_NAMES_RU[medal] if Loc.is_ru() else MEDAL_NAMES[medal]) if medal > 0 else ""
	_res_medal.add_theme_color_override("font_color", MEDAL_COLORS[medal])
	_res_medal.visible = medal > 0
	_res_text.text = text
	var p: Dictionary = progress.get(str(active.get("key", "")), {})
	var unit := "time" if bool(_medals.get("lower", true)) else "score"
	p["unit"] = unit
	progress[str(active.get("key", ""))] = p
	_save_progress()
	if p.has("best"):
		var bt := fmt_time(float(p["best"])) if unit == "time" else str(int(round(float(p["best"]))))
		_res_best.text = (Loc.t("NEW RECORD! ", "НОВЫЙ РЕКОРД! ") if new_record else "") + Loc.t("Best: ", "Рекорд: ") + bt
	else:
		_res_best.text = ""
	result_panel.visible = true
	_place.call_deferred(result_panel, Control.PRESET_CENTER, 0.0)


func _update_hud() -> void:
	if not hud.visible:
		return
	_lbl_obj.text = _objective
	var st := _status
	if _show_score:
		st = (st + "   " if not st.is_empty() else "") + Loc.t("SCORE ", "ОЧКИ ") + str(int(round(_score)))
	var tgt: Variant = next_target()
	if tgt != null:
		var d := Vector2(tgt.x - _prev_pos.x, tgt.z - _prev_pos.z).length()
		st = (st + "   " if not st.is_empty() else "") + (("%.1f " + Loc.t("km", "км")) % (d / 1000.0) if d >= 1000.0 else ("%d " + Loc.t("m", "м")) % int(d))
	_lbl_status.text = st
	if _countdown > 0.0:
		var left := _countdown - _timer_t
		_lbl_timer.text = fmt_time(left)
		_lbl_timer.add_theme_color_override("font_color", RixofUI.COL_RED if left < 10.0 else RixofUI.COL_TEXT)
	elif _timer_on or _timer_t > 0.0:
		_lbl_timer.text = fmt_time(_timer_t)
		_lbl_timer.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	else:
		_lbl_timer.text = ""
	_arrow.visible = tgt != null
	_arrow.queue_redraw()


## Arrow towards the next checkpoint, relative to where the camera looks.
func _draw_arrow() -> void:
	var tgt: Variant = next_target()
	var cam := main.get_viewport().get_camera_3d()
	if tgt == null or cam == null:
		return
	var to := Vector2(tgt.x - _prev_pos.x, tgt.z - _prev_pos.z)
	var f := -cam.global_basis.z
	var cf := Vector2(f.x, f.z)
	if to.length() < 0.1 or cf.length() < 0.01:
		return
	var ang := cf.angle_to(to)
	var c := _arrow.size * 0.5
	var s := _arrow.size.x * 0.45
	var pts := PackedVector2Array([Vector2(0, -s), Vector2(s * 0.7, s * 0.8), Vector2(0, s * 0.35), Vector2(-s * 0.7, s * 0.8)])
	for i in pts.size():
		pts[i] = c + pts[i].rotated(ang)
	_arrow.draw_colored_polygon(pts, RixofUI.COL_ACCENT)
