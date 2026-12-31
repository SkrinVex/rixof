extends RefCounted
## Vehicle visual construction: flexbody/prop/wheel visual slots, RoR material translation,
## light roles, paint sampling, rigid LODs, material quality and per-vehicle customisation.
## Functions moved out of Main.gd verbatim; Main keeps thin forwarding stubs with the same names.
## All scene state still lives on Main and is accessed through `main`.

var main: Main
var _skin_tex_remap: Dictionary = {} # active while a skinned vehicle's materials are built: old texture stem -> new file
const SHADER_SRC := preload("res://scripts/main/ShaderSources.gd")
const TrafficSimplify := preload("res://scripts/main/TrafficSimplify.gd")


## TrafficManager sets this around _build_visual_slot: no instance shader parameters.
var building_traffic := false
## TrafficManager sets this in Simplified Traffic mode: opaque dark-tinted glass, no suspension/dirt/plates/interior meshes.
var building_traffic_simplified := false
var _traffic_tint_glass_mat: StandardMaterial3D = null
var _compat := RenderingServer.get_current_rendering_method() == "gl_compatibility"
var _rigid_lod_cache: Dictionary = {} # "entry_id|mesh_key" -> Mesh (shared across traffic & respawns)
var _dom_body_color_cache: Dictionary = {} # "tex_id:uv_count" -> Dictionary


func _get_traffic_tint_glass_mat() -> StandardMaterial3D:
	if _traffic_tint_glass_mat == null:
		var m := StandardMaterial3D.new()
		m.albedo_color = Color(0.025, 0.032, 0.046, 1.0)
		m.metallic = 0.24
		m.roughness = 0.07
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
		m.transparency = BaseMaterial3D.TRANSPARENCY_DISABLED
		_traffic_tint_glass_mat = m
	return _traffic_tint_glass_mat


static func _is_window_glass_name(low_mesh: String, low_mat: String) -> bool:
	var is_lamp := (
		low_mesh.find("lamp") != -1 or low_mesh.find("headlight") != -1 or low_mesh.find("taillight") != -1 or
		low_mesh.find("brakelight") != -1 or low_mesh.find("blinker") != -1 or low_mesh.find("reverse") != -1 or
		low_mesh.find("fog") != -1 or low_mesh.find("lens") != -1 or low_mesh.find("glass_red") != -1 or
		low_mesh.find("glass_amber") != -1 or
		low_mat.find("lamp") != -1 or low_mat.find("light") != -1 or low_mat.find("lens") != -1 or
		low_mat.find("blinker") != -1 or low_mat.find("brake") != -1 or low_mat.find("reverse") != -1
	)
	if is_lamp:
		return false
	return (
		low_mesh.find("window") != -1 or low_mesh.find("windshield") != -1 or low_mesh.find("cab_glass") != -1 or
		low_mesh.find("door_left_glass") != -1 or low_mesh.find("door_right_glass") != -1 or
		low_mesh.find("trunk_glass") != -1 or low_mesh == "vt_wind" or low_mesh == "svwindows" or
		low_mat.find("window") != -1 or low_mat.find("windshield") != -1 or low_mat.find("glass") != -1
	)


func _init(m: Main) -> void:
	main = m


func _setup_shaders() -> void:
	main.flex_std_shader = Shader.new()
	# Phones: the triplanar scratch path is compiled out (single projection, like MEDIUM). Together with the
	# shadow sampling of the HIGH preset it made the paint program too big for some drivers (Adreno 642L:
	# bodies and rims vanished from the colour pass on HIGH while still casting shadows).
	var ni_code := Main.FLEX_STANDARD_SHADER_CODE.replace("instance uniform vec4 inst_params", "uniform vec4 inst_params")
	var player_code := ni_code if _compat else Main.FLEX_STANDARD_SHADER_CODE
	main.flex_std_shader.code = ("#define FAST_SCRATCH_ONLY\n" if OS.has_feature("mobile") else "") + player_code
	main.flex_std_ni = Shader.new()
	main.flex_std_ni.code = ("#define FAST_SCRATCH_ONLY\n" if OS.has_feature("mobile") else "") + ni_code
	main.flex_std_ni_low = Shader.new()
	main.flex_std_ni_low.code = "#define LOW_DETAIL\n" + ni_code
	main.flex_glass_shader = Shader.new()
	main.flex_glass_shader.code = Main.FLEX_GLASS_SHADER_CODE
	# Separate programs let the driver omit expensive branches entirely on low presets.
	main.flex_std_low = Shader.new()
	main.flex_std_low.code = "#define LOW_DETAIL\n" + player_code
	main.flex_glass_low = Shader.new()
	main.flex_glass_low.code = "#define LOW_DETAIL\n" + Main.FLEX_GLASS_SHADER_CODE
	main.flex_panes_low = Shader.new()
	main.flex_panes_low.code = "#define LOW_DETAIL\n#define PAIRED_PANES\n" + Main.FLEX_GLASS_SHADER_CODE

func _setup_base_materials() -> void:
	var terrain_mat := StandardMaterial3D.new()
	terrain_mat.vertex_color_use_as_albedo = true
	terrain_mat.roughness = 0.98
	terrain_mat.metallic = 0.0
	terrain_mat.metallic_specular = 0.0
	terrain_mat.diffuse_mode = BaseMaterial3D.DIFFUSE_LAMBERT
	terrain_mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	main.terrain_mesh_inst.material_override = terrain_mat

	main.fallback_body_mat = StandardMaterial3D.new()
	main.fallback_body_mat.vertex_color_use_as_albedo = true
	main.fallback_body_mat.roughness = 0.55
	main.fallback_body_mat.metallic = 0.25
	main.fallback_body_mat.cull_mode = BaseMaterial3D.CULL_DISABLED

	main.fallback_wheel_mat = StandardMaterial3D.new()
	main.fallback_wheel_mat.vertex_color_use_as_albedo = true
	main.fallback_wheel_mat.roughness = 0.85
	main.fallback_wheel_mat.metallic = 0.05
	main.fallback_wheel_mat.cull_mode = BaseMaterial3D.CULL_DISABLED

	main.fallback_beam_mat = StandardMaterial3D.new()
	main.fallback_beam_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	main.fallback_beam_mat.vertex_color_use_as_albedo = true

	main.xray_beam_mat = StandardMaterial3D.new()
	main.xray_beam_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	main.xray_beam_mat.vertex_color_use_as_albedo = true
	main.xray_beam_mat.no_depth_test = true
	main.xray_beam_mat.render_priority = 50

## The Mobile renderer has no depth prepass and sorts opaque surfaces by priority and shader, hardly by distance: without
## an order the whole map is shaded first and then covered by the car. So the car comes before the world, from outside its
## panels before what is behind them, from inside the cabin first. For every preset: high ones have the dearest pixels.
func order_draws(slot: Dictionary, inside: bool) -> void:
	slot.seen_from_seat = inside
	for mat: StandardMaterial3D in slot.matte_mats:
		var at := -4 if inside else -1
		if mat.render_priority != at:
			mat.render_priority = at
	for sm: ShaderMaterial in slot.get("shader_mats", []):
		if sm.shader in [main.flex_std_shader, main.flex_std_low, main.flex_std_ni, main.flex_std_ni_low]:
			var at := -2 if (sm in slot.paintable_mats) == inside else -3
			if sm.render_priority != at:
				sm.render_priority = at

func _apply_vehicle_material_quality(slot: Dictionary) -> void:
	var low := main.gfx_preset <= 1
	for rim: MeshInstance3D in slot.rim_instances:
		# Godot chooses indices from projected size, independently for each camera.
		rim.lod_bias = 0.30 if main.gfx_preset == 0 else (0.50 if low else 1.0)
	for prop: MeshInstance3D in slot.prop_instances:
		prop.lod_bias = 0.55 if low else 1.0
	for mat: StandardMaterial3D in slot.matte_mats:
		mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS if low else BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
		mat.diffuse_mode = BaseMaterial3D.DIFFUSE_LAMBERT if low else BaseMaterial3D.DIFFUSE_BURLEY
		mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED if low else BaseMaterial3D.SPECULAR_SCHLICK_GGX
	for sm: ShaderMaterial in slot.get("shader_mats", []):
		var target: Shader
		if sm.shader == main.flex_std_shader or sm.shader == main.flex_std_low or sm.shader == main.flex_std_ni or sm.shader == main.flex_std_ni_low:
			target = main.flex_std_low if low else main.flex_std_shader
			# Traffic: no instance uniforms (shared catalog materials stay as they are: the player's car uses them too).
			if bool(slot.get("no_instance_params", false)) and not main._shared_ror_mat_cache.values().has(sm):
				target = main.flex_std_ni_low if low else main.flex_std_ni
			sm.set_shader_parameter("fast_shading", main.gfx_preset <= 2)
		elif sm.shader == main.flex_glass_shader or sm.shader == main.flex_glass_low or sm.shader == main.flex_panes_low:
			target = main.flex_glass_shader
			if low:
				target = main.flex_panes_low if sm.has_meta("paired_panes") else main.flex_glass_low
		else:
			continue
		# Keep the same material and uniforms (paint, damage textures and lights).
		if sm.shader != target:
			sm.shader = target
		sm.set_shader_parameter("scratches_enabled", 1.0 if main.scratches_enabled else 0.0)
	order_draws(slot, false)             # the view sorts its own car: Main._update_vehicle_lod_visibility()

func _classify_anim_light_role(mat_name: String) -> String:
	var low: String = mat_name.to_lower()
	if low.find("brake") != -1 or low.find("stop") != -1:
		return "brake"
	if low.find("reverse") != -1 or low.find("backup") != -1:
		return "reverse"
	if low.find("left") != -1 or low.find("blinkl") != -1 or low.find("turnl") != -1:
		return "left"
	if low.find("right") != -1 or low.find("blinkr") != -1 or low.find("turnr") != -1:
		return "right"
	if low.find("highbeam") != -1 or low.find("high_beam") != -1 or low.find("hibeam") != -1 or low.find("roof") != -1 or low.find("lightbar") != -1 or low.find("spot") != -1:
		return "highbeam"
	if low.find("fog") != -1 or low.find("worklight") != -1:
		return "fog"
	if low.find("beacon") != -1 or low.find("strobe") != -1:
		return "beacon"
	if low.find("tail") != -1 or low.find("rearlight") != -1:
		return "tail"
	if low.find("side") != -1 or low.find("back") != -1 or low.find("sign") != -1 or low.find("marker") != -1:
		return "marker"
	return "headlight"

## `;rixof_ignition_glow <material> [brightness] [front|rear], ...`: materials that shine while the ignition is on,
## daytime running lights and screens. front, rear: the lamp goes out when that end of the car is smashed.
static func parse_ignition_glow(truck: String) -> Dictionary:
	var out := {}
	for raw: String in truck.split("\n"):
		if not raw.begins_with(";rixof_ignition_glow "):
			continue
		for item: String in raw.substr(21).split(",", false):
			var w := item.strip_edges().split(" ", false)
			if w.is_empty():
				continue
			var g := {"energy": 1.8, "end": ""}
			for k in range(1, w.size()):
				if w[k] in ["front", "rear"]:
					g.end = w[k]
				elif w[k].is_valid_float():
					g.energy = clampf(w[k].to_float(), 0.0, 8.0)
			out[w[0]] = g
	return out

func _resolve_light_role_from_binding(btype: String, low_n: String, has_main_f: bool = true) -> String:
	const ROLES := {"f":"headlight", "t":"tail", "s":"marker", "b":"brake", "R":"reverse", "l":"left", "r":"right"}
	# Explicit material name semantics take precedence (e.g. foglight bound to u:1 or f:0 ALWAYS maps to "fog"!)
	if low_n.find("fog") != -1 or low_n.find("worklight") != -1:
		return "fog"
	if low_n.find("beacon") != -1 or low_n.find("strobe") != -1:
		return "beacon"
	if btype.begins_with("u:"):
		var ctrl_n := int(btype.substr(2))
		if ctrl_n == 4 or ctrl_n == 5:
			return "beacon"
		if low_n.find("highbeam") != -1 or low_n.find("hibeam") != -1 or low_n.find("high_beam") != -1:
			return "highbeam"
		# Authentic RoR 'u' user light: independent Fog/Aux when car already has 'f' headlights!
		if has_main_f:
			return "fog"
		if ctrl_n == 1:
			return "headlight"
		elif ctrl_n == 2 or ctrl_n == 3:
			return "highbeam"
		return "fog"
	var role := str(ROLES.get(btype, "headlight"))
	if btype == "f":
		if low_n.find("highbeam") != -1 or low_n.find("hibeam") != -1 or low_n.find("high_beam") != -1:
			role = "highbeam"
		elif low_n.find("tail") != -1 or low_n.find("rear") != -1:
			role = "tail"
		elif low_n.find("side") != -1 or low_n.find("back") != -1 or low_n.find("sign") != -1 or low_n.find("marker") != -1:
			role = "marker"
	return role

func _default_light_emit_color(role: String, low_n: String) -> Color:
	if role == "left" or role == "right" or role == "beacon":
		return Color(1.0, 0.52, 0.06)
	if role == "fog":
		return Color(1.0, 0.90, 0.68)
	if role == "highbeam":
		return Color(0.94, 0.97, 1.0)
	if role in ["brake", "tail"]:
		return Color(1.0, 0.10, 0.06)
	if role == "reverse":
		return Color(0.96, 0.98, 1.0)
	if role == "marker":
		if low_n.find("sign") != -1:
			return Color(1.0, 0.95, 0.85)
		return Color(1.0, 0.48, 0.12) if (low_n.find("side") != -1 or low_n.find("amber") != -1 or low_n.find("roof") != -1) else Color(0.95, 0.20, 0.12)
	return Color(1.0, 0.95, 0.86)

func _skin_tex_name(tex_name: String) -> String:
	if _skin_tex_remap.is_empty() or tex_name.is_empty():
		return tex_name
	return str(_skin_tex_remap.get(tex_name.get_file().get_basename().to_lower(), tex_name))

func _load_mat_tex_ref(tex_dir: String, ref_path: String) -> Texture2D:
	if ref_path.is_empty():
		return null
	ref_path = _skin_tex_name(ref_path)
	if ref_path.begins_with("res://") or ref_path.begins_with("user://"):
		return main._load_texture(ref_path)
	var direct := main._load_texture(tex_dir.path_join(ref_path))
	if direct != null:
		return direct
	return main._resolve_tex_png(tex_dir, ref_path)

func _build_standard_material_from_def(em_str: String, em: Dictionary, tex_dir: String, bindings_ci: Dictionary, out_anim_lights: Array) -> StandardMaterial3D:
	var low_n: String = em_str.to_lower()
	var std := StandardMaterial3D.new()
	var is_cutout: bool = bool(em.get("alpha_cutout", false))
	var is_additive: bool = bool(em.get("additive", false))
	var is_blend: bool = bool(em.get("alpha_blend", false)) or (low_n.find("window") != -1 or low_n.find("glass") != -1)
	var is_env_chrome: bool = bool(em.get("env_chrome", false))
	std.cull_mode = BaseMaterial3D.CULL_DISABLED if (bool(em.get("double_sided", true)) or is_cutout or is_blend or is_additive) else BaseMaterial3D.CULL_BACK

	var alb_file: String = str(em.get("albedo", ""))
	var alb_on_file: String = str(em.get("albedo_on", ""))
	var tex_off: Texture2D = _load_mat_tex_ref(tex_dir, alb_file)
	var tex_on: Texture2D = _load_mat_tex_ref(tex_dir, alb_on_file)
	if tex_off != null:
		std.albedo_texture = tex_off
		std.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC

	var norm_file: String = str(em.get("normal", ""))
	if not norm_file.is_empty():
		var norm_tex := _load_mat_tex_ref(tex_dir, norm_file)
		if norm_tex != null:
			std.normal_enabled = true
			std.normal_texture = norm_tex

	if tex_off == null and (bool(em.get("is_renderdash", false)) or low_n.find("guage") != -1 or low_n.find("gauge") != -1 or low_n.find("renderdash") != -1):
		var sib_tex := main._resolve_tex_png(tex_dir, em_str + ".png")
		if sib_tex != null:
			tex_off = sib_tex
			std.albedo_texture = sib_tex
			std.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			std.cull_mode = BaseMaterial3D.CULL_DISABLED
		elif main.dash_viewport != null:
			std.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			std.cull_mode = BaseMaterial3D.CULL_DISABLED
			std.albedo_texture = main.dash_viewport.get_texture()
			std.set_meta("is_renderdash", true)

	var has_authored_diffuse := false
	if em.has("diffuse") and em["diffuse"] is Array and (em["diffuse"] as Array).size() >= 4:
		var dv: Array = em["diffuse"]
		std.albedo_color = Color(float(dv[0]), float(dv[1]), float(dv[2]), float(dv[3]))
		has_authored_diffuse = true

	if bool(em.get("unshaded", false)):
		std.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED

	var is_invis: bool = bool(em.get("invisible", false))
	if is_invis:
		std.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		std.albedo_color = Color(0.0, 0.0, 0.0, 0.0)
		std.set_meta("ror_invisible", true)
	elif is_additive:
		std.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		std.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		std.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
		std.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	elif is_cutout:
		std.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
		std.alpha_scissor_threshold = clampf(float(em.get("alpha_threshold", 0.45)), 0.04, 0.90)
	elif is_blend:
		var is_glass_name := (low_n.find("window") != -1 or low_n.find("glass") != -1)
		var tex_alpha_kind := _analyze_texture_alpha(tex_off) if tex_off != null else "none"
		if (tex_off == null and std.albedo_color.a <= 0.02) or _is_ror_transparent_material_name(em_str) or tex_alpha_kind == "empty":
			std.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			std.albedo_color = Color(0.0, 0.0, 0.0, 0.0)
			std.set_meta("ror_invisible", true)
		elif is_glass_name:
			std.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			if not has_authored_diffuse or std.albedo_color.a > 0.92:
				if tex_off != null:
					std.albedo_color = Color(0.32, 0.38, 0.44, 0.44)
				else:
					std.albedo_color = Color(0.50, 0.54, 0.58, 0.40)
			std.roughness = 0.08
			std.metallic = 0.25
			std.metallic_specular = 0.85
		elif std.albedo_color.a >= 0.98 and tex_alpha_kind == "opaque":
			is_blend = false
			std.transparency = BaseMaterial3D.TRANSPARENCY_DISABLED
		elif std.albedo_color.a >= 0.98 and tex_alpha_kind == "cutout":
			is_blend = false
			std.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
			std.alpha_scissor_threshold = clampf(float(em.get("alpha_threshold", 0.45)), 0.04, 0.90)
		else:
			std.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			if not bool(em.get("depth_write", true)):
				std.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED

	if not is_blend and not is_additive:
		if is_env_chrome or low_n.find("chrome") != -1 or low_n.find("alu") != -1 or low_n.find("mirror") != -1:
			std.roughness = 0.14 if is_env_chrome else 0.18
			std.metallic = 0.92 if (is_env_chrome and tex_off == null) else 0.82
			if is_env_chrome and tex_off == null and not has_authored_diffuse:
				std.albedo_color = Color(0.86, 0.88, 0.91, 1.0)
		elif low_n.find("wheel") != -1 or low_n.find("band") != -1 or low_n.find("parlok") != -1 or low_n.find("black") != -1 or low_n.find("rubber") != -1:
			std.roughness = 0.82
			std.metallic = 0.06
		elif low_n.find("inside") != -1 or low_n.find("dirwheel") != -1 or low_n.find("interior") != -1 or low_n.find("seat") != -1:
			std.roughness = 0.72
			std.metallic = 0.05
		else:
			std.roughness = 0.36
			std.metallic = 0.24

	var has_main_f_b: bool = bool(bindings_ci.get("__has_main_f", true))
	var is_bound_light := bindings_ci.has(low_n)
	if tex_on != null or is_bound_light:
		var role := _resolve_light_role_from_binding(str(bindings_ci[low_n]), low_n, has_main_f_b) if is_bound_light else _classify_anim_light_role(em_str)
		var emit_col := _default_light_emit_color(role, low_n)
		var authored: Array = em.get("emissive", [])
		if authored.size() >= 3:
			var tint := Color(authored[0], authored[1], authored[2])
			if tint.v > 0.0 and (role not in ["brake", "tail"] or tint.s > 0.05):
				emit_col = tint
		var em_tex := tex_on if tex_on != null else tex_off
		std.emission_operator = BaseMaterial3D.EMISSION_OP_MULTIPLY if em_tex != null else BaseMaterial3D.EMISSION_OP_ADD
		std.emission_enabled = true
		std.emission_texture = em_tex
		std.emission = emit_col
		std.emission_energy_multiplier = 0.0
		out_anim_lights.append({
			"mat": std,
			"mat_low": low_n,
			"role": role,
			"bound": is_bound_light,
			"tex_off": tex_off,
			"tex_on": em_tex,
			"emit_col": emit_col,
			"last_on": false,
		})
	elif em.has("emissive_tex") and not str(em.get("emissive_tex", "")).is_empty():
		var etex := _load_mat_tex_ref(tex_dir, str(em["emissive_tex"]))
		if etex != null:
			std.emission_enabled = true
			std.emission_texture = etex
			std.emission = Color(1.0, 1.0, 1.0)
			std.emission_energy_multiplier = 1.0
	return std

func _build_managed_materials_for(actor_idx: int, entry: Dictionary, out_anim_lights: Array = []) -> Dictionary:
	var tex_dir: String = str(entry.get("tex_dir", ""))
	var mats: Dictionary = {}
	var bindings := main.sim_node.get_flare_material_types(actor_idx)
	var bindings_ci: Dictionary = {}
	for bk in bindings.keys():
		bindings_ci[str(bk).to_lower()] = str(bindings[bk])
	bindings_ci["__has_main_f"] = bool(main.sim_node.get_light_state_for(actor_idx).get("has_main_f", true))

	# 1. Load any extra .material definitions shipped with the vehicle (supports glass, cutouts, chrome, 2-frame anim_texture lights!)
	var extra_mats: Dictionary = entry.get("extra_materials", {})
	for em_name in extra_mats.keys():
		var em: Dictionary = extra_mats[em_name]
		var em_str: String = str(em_name)
		mats[em_str] = _build_standard_material_from_def(em_str, em, tex_dir, bindings_ci, out_anim_lights)

	# 2. ManagedMaterials parsed from .truck (overrides extra_materials if same name)
	var scr_tex := _get_procedural_scratch_texture()
	var truck_text := FileAccess.get_file_as_string(str(entry.get("path", "")))
	var panel := GaugePanel.parse(truck_text)
	var glows := parse_ignition_glow(truck_text)
	for mm in main.sim_node.get_managed_materials_for(actor_idx):
		var m_name: String = str(mm.get("name", ""))
		var effect: String = str(mm.get("effect", "")).strip_edges().to_lower()
		var tex1 := main._resolve_tex_png(tex_dir, _skin_tex_name(str(mm.get("tex1", ""))))
		var tex2 := main._resolve_tex_png(tex_dir, _skin_tex_name(str(mm.get("tex2", ""))))
		var tex3 := main._resolve_tex_png(tex_dir, _skin_tex_name(str(mm.get("tex3", ""))))

		if not panel.is_empty() and panel.material == m_name and tex1 != null:
			mats[m_name] = GaugePanel.material(tex1, panel.lamps)
			continue
		if effect == "flexmesh_transparent":
			if _is_ror_transparent_material_name(m_name) or _is_texture_fully_transparent(tex1):
				var inv_m := StandardMaterial3D.new()
				inv_m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
				inv_m.albedo_color = Color(0.0, 0.0, 0.0, 0.0)
				inv_m.set_meta("ror_invisible", true)
				mats[m_name] = inv_m
			else:
				var sm := ShaderMaterial.new()
				sm.shader = main.flex_glass_shader
				# Only these bundled windows have opposing inner/outer faces.
				# A mod can use a single sheet or share glass with its lamps.
				if tex_dir.begins_with("res://assets/vehicles/") and m_name in ["kurogane_s86_windows_glass", "kurogane_k250_glass"]:
					sm.set_meta("paired_panes", true)
				if tex1 != null: sm.set_shader_parameter("albedo_tex", tex1)
				if scr_tex != null: sm.set_shader_parameter("scratch_tex", scr_tex)
				sm.set_shader_parameter("scratches_enabled", 1.0 if main.scratches_enabled else 0.0)
				if tex2 != null:
					sm.set_shader_parameter("damage_tex", tex2)
					sm.set_shader_parameter("has_damage", true)
				else:
					sm.set_shader_parameter("has_damage", false)
				mats[m_name] = sm
		elif effect == "flexmesh_standard":
			var sm := ShaderMaterial.new()
			sm.shader = main.flex_std_shader
			if tex1 != null: sm.set_shader_parameter("albedo_tex", tex1)
			if scr_tex != null: sm.set_shader_parameter("scratch_tex", scr_tex)
			sm.set_shader_parameter("scratches_enabled", 1.0 if main.scratches_enabled else 0.0)
			if tex2 != null:
				sm.set_shader_parameter("damage_tex", tex2)
				sm.set_shader_parameter("has_damage", true)
			else:
				sm.set_shader_parameter("has_damage", false)
			if tex3 != null:
				sm.set_shader_parameter("spec_tex", tex3)
				sm.set_shader_parameter("has_spec", true)
			else:
				sm.set_shader_parameter("has_spec", false)
			mats[m_name] = sm
		elif effect == "mesh_transparent":
			var std := StandardMaterial3D.new()
			var low_tm := m_name.to_lower()
			var is_glass_m := (low_tm.find("window") != -1 or low_tm.find("glass") != -1 or low_tm.find("windshield") != -1)
			std.cull_mode = BaseMaterial3D.CULL_DISABLED
			std.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			if tex1 != null and not _is_ror_transparent_material_name(m_name) and not _is_texture_fully_transparent(tex1):
				std.albedo_texture = tex1
				std.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
				if is_glass_m:
					# Legacy RoR `mesh_transparent` glass textures (e.g. Terex-RT-130 windows) often carry 85-95% dark alpha
					# designed for Ogre additive specular reflection; clamp opacity so FPV cabin visibility stays crystal clear!
					std.albedo_color = Color(0.62, 0.70, 0.78, 0.30)
					std.roughness = 0.08
					std.metallic = 0.18
					std.metallic_specular = 0.85
				else:
					std.roughness = 0.25
			else:
				std.albedo_color = Color(1.0, 1.0, 1.0, 0.0)
				std.set_meta("ror_invisible", true)
				std.roughness = 0.25
			mats[m_name] = std
		else:
			var low_n := m_name.to_lower()
			var is_interior_or_rubber := ("dash" in low_n or low_n.find("interior") != -1 or low_n.find("band") != -1 or low_n.find("tacho") != -1 or low_n.find("speedo") != -1 or low_n.find("wheel") != -1 or low_n.find("brake") != -1)
			if effect == "mesh_standard" and not is_interior_or_rubber and tex1 != null:
				# Route exterior painted body materials through unified PBR flex_std_shader for real surface emission!
				var sm := ShaderMaterial.new()
				sm.shader = main.flex_std_shader
				sm.set_shader_parameter("albedo_tex", tex1)
				if scr_tex != null: sm.set_shader_parameter("scratch_tex", scr_tex)
				sm.set_shader_parameter("scratches_enabled", 1.0 if main.scratches_enabled else 0.0)
				sm.set_shader_parameter("has_damage", false)
				if tex2 != null:
					sm.set_shader_parameter("spec_tex", tex2)
					sm.set_shader_parameter("has_spec", true)
				else:
					sm.set_shader_parameter("has_spec", false)
				mats[m_name] = sm
			else:
				var std := StandardMaterial3D.new()
				std.cull_mode = BaseMaterial3D.CULL_DISABLED
				if tex1 != null:
					std.albedo_texture = tex1
					std.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
				if is_interior_or_rubber and tex1 != null:
					std.set_meta("matte_trim", true)
				std.roughness = 0.68 if is_interior_or_rubber else (0.42 if effect == "mesh_standard" else 0.72)
				std.metallic = 0.06 if is_interior_or_rubber else (0.30 if effect == "mesh_standard" else 0.08)
				mats[m_name] = std

		# Authentic RoR materialflarebindings support on managedmaterials too (e.g. pickup headlights/taillights
		# authored via managedmaterials instead of legacy .material files -> true geometry PBR EMISSION!)
		var mm_low := m_name.to_lower()
		if glows.has(m_name) and mats.has(m_name):
			var glow_mat: Material = mats[m_name]
			if glow_mat is ShaderMaterial:
				(glow_mat as ShaderMaterial).set_shader_parameter("has_emission", true)
				(glow_mat as ShaderMaterial).set_shader_parameter("emission_tex", tex1)
				(glow_mat as ShaderMaterial).set_shader_parameter("emission_tint", Color.WHITE)
				(glow_mat as ShaderMaterial).set_shader_parameter("emission_strength", 0.0)
				out_anim_lights.append({"mat": glow_mat, "mat_low": mm_low, "role": "ignition", "bound": true, "tex_off": tex1, "tex_on": tex1, "emit_col": Color.WHITE,
					"last_on": false, "energy": glows[m_name].energy, "end": glows[m_name].end})
		elif bindings_ci.has(mm_low) and mats.has(m_name):
			var mm_mat: Material = mats[m_name]
			if not mm_mat.get_meta("ror_invisible", false):
				var has_mf_mm: bool = bool(main.sim_node.get_light_state_for(actor_idx).get("has_main_f", true)) if main.sim_node != null else true
				var role := _resolve_light_role_from_binding(str(bindings_ci[mm_low]), mm_low, has_mf_mm)
				var emit_col := _default_light_emit_color(role, mm_low)
				if mm_mat is ShaderMaterial:
					var smm := mm_mat as ShaderMaterial
					smm.set_shader_parameter("has_emission", true)
					if tex1 != null and smm.shader == main.flex_std_shader:
						smm.set_shader_parameter("emission_tex", tex1)
					smm.set_shader_parameter("emission_tint", emit_col)
					smm.set_shader_parameter("emission_strength", 0.0)
				elif mm_mat is StandardMaterial3D:
					var stmm := mm_mat as StandardMaterial3D
					stmm.emission_enabled = true
					stmm.emission = emit_col
					stmm.emission_texture = tex1
					stmm.emission_operator = BaseMaterial3D.EMISSION_OP_MULTIPLY if tex1 != null else BaseMaterial3D.EMISSION_OP_ADD
					stmm.emission_energy_multiplier = 0.0
				out_anim_lights.append({
					"mat": mm_mat,
					"mat_low": mm_low,
					"role": role,
					"bound": true,
					"tex_off": tex1,
					"tex_on": tex1,
					"emit_col": emit_col,
					"last_on": false,
				})

	var dash_mat := StandardMaterial3D.new()
	dash_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	dash_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	dash_mat.albedo_texture = main.dash_viewport.get_texture()
	mats["renderdash"] = dash_mat

	# 3. Custom declarative digital instrument screens (`;rixof_dash_screen <material> ...`)
	for ds_cfg: Dictionary in DashScreen.parse(truck_text):
		var ds_name: String = str(ds_cfg.get("material", ""))
		if ds_name.is_empty():
			continue
		var ds_mat := DashScreen.material(ds_cfg)
		mats[ds_name] = ds_mat
		var ds_low := ds_name.to_lower()
		for existing_k in mats.keys():
			if str(existing_k).to_lower() == ds_low and str(existing_k) != ds_name:
				mats[existing_k] = ds_mat
	return mats

func _get_procedural_scratch_texture() -> ImageTexture:
	if main._procedural_scratch_tex != null:
		return main._procedural_scratch_tex
	# Crisp 512x512 RGBA8 multi-scale automotive scratch + paint-chipping map:
	# R = variable-width organic scratches (1px hairlines, 2-3px jagged scrapes, 4-5px heavy metal gouges!)
	# G = mipmap-safe padded per-stroke priority rank [0.16..1.00]
	# B = streaky horizontal scuff cloud («потёртости»)
	# A = sharp-edged fractured paint-chip / peeling islands («сколы и отслоение краски»)!
	const SZ := 512
	var img := Image.create(SZ, SZ, false, Image.FORMAT_RGBA8)
	var shape_buf := PackedFloat32Array()
	var rank_buf := PackedFloat32Array()
	var brk_buf := PackedFloat32Array()
	var chip_buf := PackedFloat32Array()
	shape_buf.resize(SZ * SZ)
	rank_buf.resize(SZ * SZ)
	brk_buf.resize(SZ * SZ)
	chip_buf.resize(SZ * SZ)
	for y in range(SZ):
		var fy := float(y) / float(SZ) * TAU
		for x in range(SZ):
			var fx := float(x) / float(SZ) * TAU
			var cloud := 0.42 + 0.18 * sin(fx * 2.0 + sin(fy * 3.0)) + 0.14 * cos(fy * 3.0 - sin(fx * 2.0)) + 0.10 * sin(fx * 5.0 - fy * 6.0)
			var h_brush := 0.14 * sin(fy * 19.0 + sin(fx * 3.0) * 2.1) + 0.09 * cos(fy * 37.0 - fx * 2.0)
			brk_buf[y * SZ + x] = clampf(cloud + h_brush, 0.0, 1.0)
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261204
	# 1. Variable-thickness organic automotive scratch clusters (48 clusters x 2-4 strokes: fine 1px, medium 2-3px, heavy 4-5px gouges!)
	for cl in range(48):
		var cy0 := rng.randi_range(0, SZ - 1)
		var cx0 := rng.randi_range(0, SZ - 1)
		var c_slope := rng.randf_range(-0.085, 0.085)
		var c_len := rng.randi_range(50, 190)
		var sub_cnt := rng.randi_range(2, 4)
		var base_rank := lerpf(0.18, 0.99, float(cl) / 47.0)
		for sub in range(sub_cnt):
			var y0 := posmod(cy0 + sub * rng.randi_range(7, 13) + rng.randi_range(-3, 3), SZ)
			var x0 := posmod(cx0 + rng.randi_range(-28, 28), SZ)
			var slen := clampi(c_len + rng.randi_range(-28, 40), 24, 210)
			var slope := c_slope + rng.randf_range(-0.025, 0.025)
			var rank := clampf(base_rank + rng.randf_range(-0.10, 0.06) - float(sub) * 0.07, 0.16, 1.0)
			# Authentic mixed thickness: fine 1px clearcoat hairlines, 2-3px medium scrapes, 4-5px deep gouges!
			var base_thick := 1
			if sub == 0 and rank > 0.72:
				base_thick = rng.randi_range(3, 5)
			elif sub == 0 and rank > 0.42:
				base_thick = rng.randi_range(2, 3)
			elif sub == 1 and rank > 0.65:
				base_thick = 2
			var wobble_phase := rng.randf_range(0.0, TAU)
			var chatter_freq := rng.randf_range(9.0, 24.0)
			for k in range(slen):
				var u := float(k) / float(slen)
				var taper := clampf(sin(u * PI) * 1.70, 0.0, 1.0)
				var chatter := 0.58 + 0.42 * sin(u * chatter_freq + wobble_phase)
				if chatter < 0.24:
					continue
				# Organic width pinch/swell along the gouge (thicker in middle, razor-thin at entry/exit!)
				var local_thick := maxi(1, int(round(float(base_thick) * (0.45 + 0.65 * taper) * (0.75 + 0.25 * chatter))))
				var half_t := local_thick / 2
				var s_val := clampf(taper * (0.76 + 0.24 * chatter), 0.0, 1.0)
				var xx := (x0 + k) % SZ
				var wobble := sin(u * 5.5 + wobble_phase) * 0.95
				var yy := posmod(int(round(float(y0) + float(k) * slope + wobble)), SZ)
				for dy in range(-half_t, local_thick - half_t):
					var py := posmod(yy + dy, SZ)
					var idx := py * SZ + xx
					var edge_fall := 1.0 - (absf(float(dy)) / maxf(1.0, float(local_thick) * 0.62)) * 0.38
					var v := s_val * edge_fall
					if v > shape_buf[idx]:
						shape_buf[idx] = v
				for pdy in range(-half_t - 3, local_thick - half_t + 3):
					var rpy := posmod(yy + pdy, SZ)
					var ridx := rpy * SZ + xx
					if rank > rank_buf[ridx]:
						rank_buf[ridx] = rank
				# Directional ragged paint-peeling corridors attached strictly to heavy gouges (NO isolated spots!)
				if base_thick >= 3 and taper > 0.35:
					var peel_w := int(round(float(base_thick) * (1.2 + 0.85 * sin(u * 13.0 + wobble_phase) * sin(u * 7.0))))
					if peel_w >= 2:
						for cdy in range(-peel_w, peel_w + 1):
							var cpy := posmod(yy + cdy, SZ)
							var edge_d := absf(float(cdy)) / maxf(1.0, float(peel_w) + 0.5)
							var cval := rank * clampf((1.12 - edge_d * 0.78) * taper, 0.0, 1.0)
							var cidx := cpy * SZ + xx
							if cval > chip_buf[cidx]:
								chip_buf[cidx] = cval
	# 2. Standalone fine micro-scuffs / gravel chips (short crisp 1px hairlines)
	for _m in range(44):
		var x0 := rng.randi_range(0, SZ - 1)
		var y0 := rng.randi_range(0, SZ - 1)
		var slen := rng.randi_range(12, 46)
		var slope := rng.randf_range(-0.22, 0.22)
		var rank := rng.randf_range(0.32, 0.98)
		for k in range(slen):
			var u := float(k) / float(slen)
			var v := clampf(sin(u * PI) * 1.45, 0.0, 1.0)
			var xx := (x0 + k) % SZ
			var yy := posmod(int(round(float(y0) + float(k) * slope)), SZ)
			var idx := yy * SZ + xx
			if v > shape_buf[idx]:
				shape_buf[idx] = v
			for pdy in range(-2, 3):
				var ridx := posmod(yy + pdy, SZ) * SZ + xx
				if rank > rank_buf[ridx]:
					rank_buf[ridx] = rank
	# 3. Elongated ragged scraping bands in A (tightly aligned along scrape direction, never round spots!)
	for fl in range(22):
		var fx0 := rng.randi_range(0, SZ - 1)
		var fy0 := rng.randi_range(0, SZ - 1)
		var rx := rng.randf_range(18.0, 44.0)
		var ry := rng.randf_range(2.2, 5.2)
		var f_rank := lerpf(0.42, 0.99, float(fl) / 21.0)
		var p1 := rng.randf_range(0.0, TAU)
		var p2 := rng.randf_range(0.0, TAU)
		var irx := int(ceil(rx * 1.30))
		var iry := int(ceil(ry * 1.35))
		for dy in range(-iry, iry + 1):
			var py := posmod(fy0 + dy, SZ)
			for dx in range(-irx, irx + 1):
				var px := posmod(fx0 + dx, SZ)
				var ang := atan2(float(dy) / ry, float(dx) / rx)
				var jag := 1.0 + 0.22 * sin(ang * 5.0 + p1) + 0.14 * cos(ang * 9.0 + p2)
				var nd := sqrt((float(dx) / (rx * jag)) ** 2.0 + (float(dy) / (ry * jag)) ** 2.0)
				if nd < 1.0:
					var cval := f_rank * clampf(1.14 - nd * 0.50, 0.35, 1.0)
					var cidx := py * SZ + px
					if cval > chip_buf[cidx]:
						chip_buf[cidx] = cval
	for y in range(SZ):
		for x in range(SZ):
			var idx := y * SZ + x
			img.set_pixel(x, y, Color(shape_buf[idx], rank_buf[idx], brk_buf[idx], chip_buf[idx]))
	img.generate_mipmaps()
	main._procedural_scratch_tex = ImageTexture.create_from_image(img)
	return main._procedural_scratch_tex

func _sample_vehicle_paint_color(tex: Texture2D) -> Color:
	if tex == null:
		return Color(0.55, 0.57, 0.60, 1.0)
	if tex.has_meta("ror_paint_col"):
		return tex.get_meta("ror_paint_col")
	var img := tex.get_image()
	if img == null or img.is_empty():
		return Color(0.55, 0.57, 0.60, 1.0)
	if img.is_compressed():
		img = img.duplicate()
		img.decompress()
	var w := img.get_width()
	var h := img.get_height()
	if w <= 0 or h <= 0:
		return Color(0.55, 0.57, 0.60, 1.0)
	var sum_r := 0.0
	var sum_g := 0.0
	var sum_b := 0.0
	var sum_w := 0.0
	var step_x := maxi(1, w / 20)
	var step_y := maxi(1, h / 20)
	var y := 0
	while y < h:
		var x := 0
		while x < w:
			var c := img.get_pixel(x, y)
			if c.a > 0.85:
				var lum := c.r * 0.299 + c.g * 0.587 + c.b * 0.114
				var sat := maxf(c.r, maxf(c.g, c.b)) - minf(c.r, minf(c.g, c.b))
				# Skip pure black UV padding / dead-white decals; weight saturated body paint higher!
				if lum > 0.05 and lum < 0.94:
					var wt := 1.0 + sat * 4.5
					sum_r += c.r * wt
					sum_g += c.g * wt
					sum_b += c.b * wt
					sum_w += wt
			x += step_x
		y += step_y
	var col := Color(0.32, 0.34, 0.38, 1.0) if sum_w <= 0.01 else Color(clampf(sum_r / sum_w, 0.06, 0.95), clampf(sum_g / sum_w, 0.06, 0.95), clampf(sum_b / sum_w, 0.06, 0.95), 1.0)
	tex.set_meta("ror_paint_col", col)
	return col

func _analyze_texture_alpha(tex: Texture2D) -> String:
	if tex == null:
		return "none"
	if tex.has_meta("ror_alpha_kind"):
		var cached := str(tex.get_meta("ror_alpha_kind"))
		if not cached.is_empty():
			return cached
	var img := tex.get_image()
	if img == null or img.is_empty():
		tex.set_meta("ror_alpha_kind", "opaque")
		return "opaque"
	var fmt := img.get_format()
	if fmt in [Image.FORMAT_L8, Image.FORMAT_RGB8, Image.FORMAT_R8, Image.FORMAT_RG8, Image.FORMAT_RGBF, Image.FORMAT_RGBH, Image.FORMAT_RGBE9995, Image.FORMAT_DXT1, Image.FORMAT_RGTC_R, Image.FORMAT_RGTC_RG, Image.FORMAT_ETC, Image.FORMAT_ETC2_RGB8]:
		tex.set_meta("ror_alpha_kind", "opaque")
		return "opaque"
	if img.is_compressed():
		img = img.duplicate()
		img.decompress()
	var w := img.get_width()
	var h := img.get_height()
	if w <= 0 or h <= 0:
		tex.set_meta("ror_alpha_kind", "opaque")
		return "opaque"
	var step_x := maxi(1, w / 24)
	var step_y := maxi(1, h / 24)
	var has_opaque := false
	var has_zero := false
	var has_semi := false
	var y := 0
	while y < h:
		var x := 0
		while x < w:
			var a := img.get_pixel(x, y).a
			if a >= 0.96:
				has_opaque = true
			elif a <= 0.04:
				has_zero = true
			else:
				has_semi = true
			x += step_x
		y += step_y
	var kind := "opaque"
	if not has_opaque and not has_semi:
		kind = "empty"
	elif has_semi:
		kind = "translucent"
	elif has_zero:
		kind = "cutout"
	tex.set_meta("ror_alpha_kind", kind)
	return kind

func _is_texture_fully_transparent(tex: Texture2D) -> bool:
	if tex == null:
		return false
	return _analyze_texture_alpha(tex) == "empty"

func _is_ror_transparent_material_name(mat_name: String) -> bool:
	var low := mat_name.strip_edges().to_lower()
	if low.is_empty() or low == "-" or low == "none" or low == "null" or low == "nothing" or low == "blank" or low == "empty" or low == "clear":
		return true
	# Authentic upstream Rigs of Rods built-in invisible/transparent materials:
	# NOTE: `tracks/transred` / `tracks/graytrans` are visible translucent materials, NOT invisible!
	if low == "tracks/trans" or low == "tracks/transparent" or low == "tracks/invisible" or low.ends_with("/trans") or low == "trans" or low.ends_with("_trans") or low.begins_with("trans_"):
		return true
	if low.find("invis") != -1 or low.find("transparent") != -1 or low.find("nodraw") != -1 or low.find("blank") != -1 or low.find("empty") != -1:
		return true
	return false

func _resolve_material(mats: Dictionary, mat_name: String) -> Material:
	if mats.has(mat_name):
		return mats[mat_name]
	var low := mat_name.strip_edges().to_lower()
	for k in mats.keys():
		if str(k).to_lower() == low:
			return mats[k]
	# 2. Authentic upstream RoR shared material catalog (tracks/*, dashboard, dirwheel, seat, beacon, tracks/Chrome, wheel faces/bands, flares!)
	if main._shared_ror_mat_cache.has(low):
		return main._shared_ror_mat_cache[low]
	var shared_cat := ModImporter.get_ror_shared_catalog()
	var shared_mats: Dictionary = shared_cat.get("materials", {})
	if not shared_mats.is_empty():
		var matched_key := ""
		if shared_mats.has(mat_name):
			matched_key = mat_name
		else:
			for sk in shared_mats.keys():
				if str(sk).to_lower() == low:
					matched_key = str(sk)
					break
		if not matched_key.is_empty():
			var sm_def: Dictionary = shared_mats[matched_key]
			var built := _build_standard_material_from_def(matched_key, sm_def, ModImporter.ROR_SHARED_DIR, {}, [])
			main._shared_ror_mat_cache[low] = built
			return built
	var fallback := StandardMaterial3D.new()
	fallback.cull_mode = BaseMaterial3D.CULL_DISABLED
	if _is_ror_transparent_material_name(mat_name):
		fallback.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		fallback.albedo_color = Color(0.0, 0.0, 0.0, 0.0)
		fallback.set_meta("ror_invisible", true)
	elif low.find("chrome") != -1 or low.find("mirror") != -1:
		fallback.albedo_color = Color(0.86, 0.88, 0.91)
		fallback.metallic = 0.92
		fallback.roughness = 0.14
	elif low.find("metal") != -1 or low.find("steel") != -1 or low.find("alu") != -1:
		fallback.albedo_color = Color(0.56, 0.59, 0.63)
		fallback.metallic = 0.72
		fallback.roughness = 0.32
	elif low.find("black") != -1 or low.find("rubber") != -1 or low.find("band") != -1 or low.find("tire") != -1 or low.find("tyre") != -1 or low.find("tread") != -1:
		fallback.albedo_color = Color(0.10, 0.105, 0.115)
		fallback.roughness = 0.88
	elif low.find("white") != -1:
		fallback.albedo_color = Color(0.92, 0.92, 0.93)
		fallback.roughness = 0.42
	elif low.find("renderdash") != -1:
		fallback.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		fallback.albedo_texture = main.dash_viewport.get_texture()
	else:
		fallback.albedo_color = Color(0.35, 0.38, 0.42)
		fallback.roughness = 0.55
	return fallback

func _uses_dashboard_texture(mat: Material) -> bool:
	return mat is StandardMaterial3D and (mat as StandardMaterial3D).albedo_texture == main.dash_viewport.get_texture()

# Only rigid parts. Keep the original vertices and surface order for material overrides.
func _build_rigid_lods(source: Mesh) -> Mesh:
	if not source is ArrayMesh or source.get_surface_count() == 0:
		return source
	var indices := 0
	for i in source.get_surface_count():
		indices += source.surface_get_array_index_len(i)
	# Bound spawn time and scratch memory for very detailed imported models.
	if indices < 3000 or indices > 90000:
		return source
	var builder := ImporterMesh.new()
	for i in source.get_surface_count():
		builder.add_surface(Mesh.PRIMITIVE_TRIANGLES, source.surface_get_arrays(i))
	builder.generate_lods(60.0, 25.0, [])
	return builder.get_mesh()

# GLES allocates a fixed block of 16 global uniform slots per instance.
# Share identical panel settings within the vehicle, keeping paint and LOD updates live.
func _panel_params(mi: MeshInstance3D, params: Vector4, variants: Dictionary, slot: Dictionary) -> void:
	if building_traffic:
		return
	if not _compat:
		mi.set_instance_shader_parameter("inst_params", params)
		return
	var mat := mi.material_override as ShaderMaterial
	if mat == null or not _is_flex_std(mat) or params == Vector4(0, 1, 0, 1):
		return
	for light in slot.anim_light_mats:
		if light.get("mat") == mat:
			return
	if not variants.has(mat):
		variants[mat] = {}
	if not variants[mat].has(params):
		var variant := mat.duplicate() as ShaderMaterial
		variant.set_shader_parameter("inst_params", params)
		variants[mat][params] = variant
		slot.shader_mats.append(variant)
		if slot.paintable_mats.has(mat):
			slot.paintable_mats.append(variant)
	mi.material_override = variants[mat][params]


func _build_visual_slot(actor_idx: int, entry: Dictionary) -> Dictionary:
	# Load-sensitive tyre grip is a Rixof addition. Imported RoR mods (and the official pack made from
	# RoR content) keep upstream handling.
	main.sim_node.set_actor_tyre_load_sensitivity(actor_idx, not (str(entry.get("path", "")).begins_with("user://") or bool(entry.get("ror_handling", false))))
	# Mod particle templates for the truck's 'particles' emitters (built-ins load on first use)
	var mod_dir := str(entry.get("dir", ""))
	if not mod_dir.is_empty():
		OgreParticleTemplates.load_dir(mod_dir.path_join("particles"))
	var root_n := Node3D.new()
	root_n.name = "VehicleSlot_%d" % actor_idx
	main.vehicles_root.add_child(root_n)

	var body_mi := MeshInstance3D.new()
	body_mi.name = "BodyMesh"
	body_mi.extra_cull_margin = 2.5
	body_mi.ignore_occlusion_culling = true
	body_mi.material_override = main.fallback_body_mat
	root_n.add_child(body_mi)

	var wheel_mi := MeshInstance3D.new()
	wheel_mi.name = "WheelMesh"
	wheel_mi.extra_cull_margin = 2.5
	wheel_mi.ignore_occlusion_culling = true
	wheel_mi.material_override = main.fallback_wheel_mat
	root_n.add_child(wheel_mi)

	var beam_mi := MeshInstance3D.new()
	beam_mi.name = "BeamMesh"
	beam_mi.material_override = main.fallback_beam_mat
	root_n.add_child(beam_mi)

	var slot := {
		"root": root_n,
		"entry": entry,
		"flex_instances": [],
		"tire_instances": [],
		"rim_instances": [],
		"prop_instances": [],
		"shader_mats": [],
		"matte_mats": [],
		"paintable_mats": [],
		"anim_light_mats": [],
		"had_lamps": false,
		"body_mesh_inst": body_mi,
		"wheel_mesh_inst": wheel_mi,
		"beam_mesh_inst": beam_mi,
		"custom": {"paint": [1.0, 1.0, 1.0, 0.0], "finish": 0, "hidden_parts": [], "panel_mask": 0},
	}

	slot["traffic_simplified"] = building_traffic_simplified
	var mesh_dir: String = str(entry.get("mesh_dir", ""))
	var tex_dir: String = str(entry.get("tex_dir", ""))
	var mesh_list: Array = entry.get("meshes", [])
	var buffers: Dictionary = {}
	if not mesh_list.is_empty():
		for mname in mesh_list:
			if building_traffic_simplified and (TrafficSimplify.should_strip_flexbody(str(mname)) or TrafficSimplify.should_strip_prop(str(mname))):
				continue
			var stem := str(mname).get_basename()
			var bin_path := mesh_dir.path_join(stem + ".rormesh") if not mesh_dir.is_empty() else ""
			if not bin_path.is_empty() and FileAccess.file_exists(bin_path):
				buffers[str(mname)] = ModImporter.read_bytes(bin_path)
			else:
				var shared_m := ModImporter.find_shared_rormesh_path(str(mname))
				if not shared_m.is_empty():
					buffers[str(mname)] = ModImporter.read_bytes(shared_m)
		if not buffers.is_empty():
			main.sim_node.load_flexbody_meshes_for(actor_idx, buffers)

	slot["has_dashboard"] = false
	var detailed := main.sim_node.has_flexbodies_for(actor_idx)
	var variants := {}
	if _compat and not building_traffic:
		slot["panel_variants"] = variants
	var anim_lights: Array = slot["anim_light_mats"]
	var skin := find_skin(entry, str(entry.get("active_skin", entry.get("default_skin", ""))))
	_skin_tex_remap = skin.get("replace_textures", {}) if skin.get("replace_textures") is Dictionary else {}
	var mats := _build_managed_materials_for(actor_idx, entry, anim_lights)
	_skin_tex_remap = {}
	_apply_skin_material_replacements(mats, skin.get("replace_materials", {}) if skin.get("replace_materials") is Dictionary else {})
	slot["active_skin"] = str(skin.get("name", ""))
	(slot["custom"] as Dictionary)["skin"] = str(skin.get("name", ""))
	slot["mats"] = mats
	slot["mat_bindings"] = [] # [{mi, surf, mat_name}] for live 3D videocamera mirrors!
	var cab_material := main.sim_node.get_cab_material_for(actor_idx)
	body_mi.visible = not _is_ror_transparent_material_name(cab_material) if not cab_material.is_empty() else not detailed
	if body_mi.visible and not cab_material.is_empty():
		body_mi.material_override = _resolve_material(mats, cab_material)
		slot["has_dashboard"] = _uses_dashboard_texture(body_mi.material_override)
	if detailed:
		# Detect whether this vehicle cleanly separates exterior paint from baked headlights/taillights/trim!
		# Monolithic atlases (e.g. accord.dds, mv4.dds) have lights baked into the single body texture,
		# so tinting them would recolor headlights & brake lights — we ONLY enable PAINT when lights are separate!
		var has_separate_light_mat := false
		for mk in mats.keys():
			var ml := str(mk).to_lower()
			if ml.find("light") != -1 or ml.find("lamp") != -1 or ml.find("lens") != -1:
				has_separate_light_mat = true
				break
		for mk in mats.keys():
			var mval = mats[mk]
			if mval is StandardMaterial3D and mval.has_meta("matte_trim"):
				slot.matte_mats.append(mval)
			if mval is ShaderMaterial:
				slot["shader_mats"].append(mval)
				if has_separate_light_mat and (mval as ShaderMaterial).shader == main.flex_std_shader:
					var ml := str(mk).to_lower()
					var is_excluded := (
						ml.find("light") != -1 or ml.find("lamp") != -1 or ml.find("lens") != -1 or
						ml.find("chrome") != -1 or ml.find("frame") != -1 or ml.find("bullbar") != -1 or
						ml.find("deck") != -1 or (ml.find("rim") != -1 and ml.find("primary") == -1 and ml.find("trim") == -1) or ml.find("wheel") != -1 or
						ml.find("tire") != -1 or ml.find("tyre") != -1 or ml.find("band") != -1 or
						ml.find("interior") != -1 or ml.find("inside") != -1 or ml.find("glass") != -1 or
						ml.find("window") != -1 or ml.find("mirror") != -1 or ml.find("dash") != -1 or
						ml.find("black") != -1 or ml.find("rubber") != -1 or ml.find("grill") != -1 or
						ml.find("engine") != -1 or ml.find("exhaust") != -1 or ml.find("plate") != -1 or
						ml.find("chassis_bay") != -1 or ml.find("underbody") != -1 or ml.find("secondary") != -1
					)
					var is_body_paint := (
						ml.find("paint") != -1 or ml.find("body") != -1 or ml.find("cab") != -1 or
						ml.find("skin") != -1 or ml.find("livery") != -1 or ml.find("scaniared") != -1 or
						ml.find("color") != -1 or ml.find("colour") != -1 or ml.find("primary") != -1
					)
					if is_body_paint and not is_excluded and not (slot["paintable_mats"] as Array).has(mval):
						slot["paintable_mats"].append(mval)
		for fb_info in main.sim_node.get_flexbody_infos_for(actor_idx):
			var mi := MeshInstance3D.new()
			var stem_name := str(fb_info.get("mesh", "part")).get_basename()
			mi.name = "Flex_" + stem_name
			mi.set_meta("mesh_stem", stem_name)
			mi.set_meta("wheel_idx", int(fb_info.get("wheel_index", -1)))
			# The extension updates bounds from live flex and tire vertices with 8 cm padding.
			# Another two metres kept wheels behind the cockpit camera in the draw list.
			mi.ignore_occlusion_culling = true
			var fb_mat_name := str(fb_info.get("material", ""))
			var low_m_pre := stem_name.to_lower()
			var low_mat_pre := fb_mat_name.to_lower()
			if building_traffic_simplified and _is_window_glass_name(low_m_pre, low_mat_pre):
				mi.material_override = _get_traffic_tint_glass_mat()
			else:
				mi.material_override = _resolve_material(mats, fb_mat_name)
			if mi.material_override != null and mi.material_override.has_meta("dash_screen"):
				var fb_mesh_name := str(fb_info.get("mesh", ""))
				if buffers.has(fb_mesh_name):
					DashScreen.fit_uv_from_rormesh_bytes(mi.material_override, buffers[fb_mesh_name], fb_mat_name)
				else:
					for bk in buffers.keys():
						if str(bk).get_basename().to_lower() == low_m_pre:
							DashScreen.fit_uv_from_rormesh_bytes(mi.material_override, buffers[bk], fb_mat_name)
							break
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			var fb_widx: int = int(fb_info.get("wheel_index", -1))
			var is_rim_name := (low_m_pre.find("rim") != -1 and low_m_pre.find("primary") == -1 and low_m_pre.find("trim") == -1)
			var is_rim_mat := (low_mat_pre.find("rim") != -1 and low_mat_pre.find("primary") == -1 and low_mat_pre.find("trim") == -1)
			var disable_mesh_scratches: bool = (
				fb_widx >= 0 or
				low_m_pre.find("tire") != -1 or low_m_pre.find("tyre") != -1 or low_m_pre.find("wheel") != -1 or
				is_rim_name or low_m_pre.find("rubber") != -1 or low_m_pre.find("tread") != -1 or
				low_m_pre.find("interior") != -1 or low_m_pre.find("inner_") != -1 or low_m_pre.find("seat") != -1 or low_m_pre.find("dash") != -1 or
				low_m_pre.find("steer") != -1 or low_m_pre.find("pedal") != -1 or low_m_pre.find("gauge") != -1 or
				low_mat_pre.find("tire") != -1 or low_mat_pre.find("tyre") != -1 or low_mat_pre.find("wheel") != -1 or
				is_rim_mat or low_mat_pre.find("band") != -1 or low_mat_pre.find("rubber") != -1
			)
			var ru: Vector3 = fb_info.get("rest_up", Vector3.UP)
			_panel_params(mi, Vector4(ru.x, ru.y, ru.z, 0.0 if disable_mesh_scratches else 1.0), variants, slot)
			if disable_mesh_scratches:
				mi.set_meta("ror_no_scratches", true)
			if bool(mi.material_override.get_meta("ror_invisible", false)):
				mi.visible = false
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			if not fb_mat_name.is_empty():
				slot["mat_bindings"].append({"mi": mi, "surf": -1, "mat_name": fb_mat_name})
			if _uses_dashboard_texture(mi.material_override):
				slot["has_dashboard"] = true
			# Prune shadow passes for interior, glass, underbody, enclosed reflectors & tiny trim (-60..120 shadow DC/car!)
			var low_m := stem_name.to_lower()
			if (
				low_m.find("interior") != -1 or low_m.find("glass") != -1 or low_m.find("windshield") != -1 or
				low_m.find("gauge") != -1 or low_m.find("mirror") != -1 or low_m.find("wind") != -1 or
				low_m.find("lens") != -1 or low_m.find("shock") != -1 or low_m.find("runninggear") != -1 or
				low_m.find("exhaust") != -1 or low_m.find("wiper") != -1 or low_m.find("doorpanel") != -1 or
				low_m.find("light") != -1 or low_m.find("lamp") != -1 or low_m.find("seat") != -1 or
				low_m.find("dash") != -1 or low_m.find("console") != -1 or low_m.find("engine") != -1 or
				low_m.find("radiator") != -1 or low_m.find("pedal") != -1 or low_m.find("badge") != -1 or
				low_m.find("emblem") != -1 or low_m.find("trim") != -1 or
				low_m.find("_ref") != -1 or low_m.find("reflector") != -1 or low_m.find("blinker") != -1 or
				low_m.find("highbeam") != -1 or low_m.find("reverse") != -1 or low_m.find("angel") != -1 or
				low_m.find("__shadow") != -1 or low_m.find("_shadow_0") != -1 or low_m.find("caliper") != -1 or
				low_m.find("licenseplate") != -1 or low_m.find("grille") != -1 or low_m.find("kidney") != -1 or
				low_m.find("mouth") != -1 or low_m.find("intercooler") != -1 or low_m.find("leather") != -1 or
				low_m.find("undercarriage") != -1 or low_m.find("bay__") != -1
			):
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			# A mod may combine structural panels and small details in one flexbody.
			# Never hide the whole mesh based on a substring in its filename.
			var fb_cam_mode := int(fb_info.get("camera_mode", -2))
			if fb_cam_mode != -2:
				mi.set_meta("ror_camera_mode", fb_cam_mode)
			root_n.add_child(mi)
			slot["flex_instances"].append(mi)

		# Mesh names are local to the vehicle. Do not share across mods.
		var rim_meshes := {}
		for wr_info in main.sim_node.get_wheel_rim_infos_for(actor_idx):
			var widx := int(wr_info.get("wheel_idx", 0))
			var band_mat_name := str(wr_info.get("band_material", ""))
			var band_mat := _resolve_material(mats, band_mat_name)
			var tire_mi := MeshInstance3D.new()
			tire_mi.name = "Tire_%d" % widx
			tire_mi.ignore_occlusion_culling = true
			tire_mi.material_override = band_mat
			_panel_params(tire_mi, Vector4(0, 1, 0, 0), variants, slot)
			# A rubber tire band is NEVER transparent glass: hide procedural Tire_N whenever its band material
			# is invisible, alpha-blended, or uses flex_glass_shader (prevents ghost specular shell around 3D tires!)
			var band_is_alpha: bool = (band_mat is StandardMaterial3D and (band_mat as StandardMaterial3D).transparency == BaseMaterial3D.TRANSPARENCY_ALPHA)
			var band_is_glass: bool = (band_mat is ShaderMaterial and (band_mat as ShaderMaterial).shader == main.flex_glass_shader)
			if bool(band_mat.get_meta("ror_invisible", false)) or _is_ror_transparent_material_name(band_mat_name) or band_is_alpha or band_is_glass:
				tire_mi.visible = false
				tire_mi.set_meta("ror_hidden_band", true)
				tire_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			root_n.add_child(tire_mi)
			slot["tire_instances"].append(tire_mi)

			var rim_mi := MeshInstance3D.new()
			rim_mi.name = "Rim_%d" % widx
			rim_mi.extra_cull_margin = 0.05
			rim_mi.ignore_occlusion_culling = true
			# Tire_N already casts the full wheel silhouette shadow; skipping inner Rim shadow saves 4 shadow draws/car!
			rim_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			var static_rim: Mesh = wr_info.get("static_mesh", null)
			if static_rim != null:
				var rim_key := str(wr_info.get("rim_mesh", ""))
				if not rim_meshes.has(rim_key):
					var global_rk := "%s|rim|%s" % [str(entry.get("id", "")), rim_key]
					if not rim_key.is_empty() and _rigid_lod_cache.has(global_rk):
						rim_meshes[rim_key] = _rigid_lod_cache[global_rk]
					else:
						var built_rim := _build_rigid_lods(static_rim)
						rim_meshes[rim_key] = built_rim
						if not rim_key.is_empty():
							if _rigid_lod_cache.size() >= 256:
								_rigid_lod_cache.clear()
							_rigid_lod_cache[global_rk] = built_rim
				rim_mi.mesh = rim_meshes[rim_key]
			var rim_mats: PackedStringArray = wr_info.get("materials", PackedStringArray())
			if rim_mats.size() > 1 and static_rim != null:
				for si in range(mini(rim_mats.size(), static_rim.get_surface_count())):
					rim_mi.set_surface_override_material(si, _resolve_material(mats, rim_mats[si]))
			else:
				rim_mi.material_override = _resolve_material(mats, str(wr_info.get("rim_material", "")))
			root_n.add_child(rim_mi)
			slot["rim_instances"].append(rim_mi)

		# Bound generation work per vehicle. Reuse geometry for repeated prop meshes.
		var prop_meshes := {}
		var lod_budget := 90000
		for p_info in main.sim_node.get_prop_infos_for(actor_idx):
			var prop_mi := MeshInstance3D.new()
			var p_stem: String = str(p_info.get("mesh", "prop")).get_basename()
			prop_mi.name = "Prop_" + p_stem
			prop_mi.extra_cull_margin = 0.05
			prop_mi.ignore_occlusion_culling = true
			var static_prop: Mesh = p_info.get("static_mesh", null)
			if static_prop != null:
				var prop_key := str(p_info.get("mesh", ""))
				if not prop_meshes.has(prop_key):
					var global_pk := "%s|prop|%s" % [str(entry.get("id", "")), prop_key]
					if not prop_key.is_empty() and _rigid_lod_cache.has(global_pk):
						prop_meshes[prop_key] = _rigid_lod_cache[global_pk]
					else:
						var indices := 0
						for surface in static_prop.get_surface_count():
							indices += static_prop.surface_get_array_index_len(surface)
						if indices >= 3000 and indices <= lod_budget:
							static_prop = _build_rigid_lods(static_prop)
							lod_budget -= indices
						prop_meshes[prop_key] = static_prop
						if not prop_key.is_empty():
							if _rigid_lod_cache.size() >= 256:
								_rigid_lod_cache.clear()
							_rigid_lod_cache[global_pk] = static_prop
				prop_mi.mesh = prop_meshes[prop_key]
			var prop_mats: PackedStringArray = p_info.get("materials", PackedStringArray())
			if prop_mats.size() > 1 and static_prop != null:
				for si in range(mini(prop_mats.size(), static_prop.get_surface_count())):
					var surface_mat := _resolve_material(mats, prop_mats[si])
					prop_mi.set_surface_override_material(si, surface_mat)
					if surface_mat != null and surface_mat.has_meta("dash_screen"):
						DashScreen.fit_uv_from_array_mesh(surface_mat, static_prop, si)
						prop_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
					if _uses_dashboard_texture(surface_mat):
						slot["has_dashboard"] = true
					slot["mat_bindings"].append({"mi": prop_mi, "surf": si, "mat_name": str(prop_mats[si])})
			else:
				var pm_name := str(p_info.get("material", ""))
				if pm_name.is_empty() and prop_mats.size() == 1:
					pm_name = str(prop_mats[0])
				prop_mi.material_override = _resolve_material(mats, pm_name)
				if prop_mi.material_override != null and prop_mi.material_override.has_meta("dash_screen") and static_prop != null:
					DashScreen.fit_uv_from_array_mesh(prop_mi.material_override, static_prop, 0)
					prop_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				if _uses_dashboard_texture(prop_mi.material_override):
					slot["has_dashboard"] = true
				if not pm_name.is_empty():
					slot["mat_bindings"].append({"mi": prop_mi, "surf": -1, "mat_name": pm_name})
			var low_p: String = p_stem.to_lower()
			if main.siren != null:
				main.siren.register_prop(slot, prop_mi, p_stem)
			var is_prop_pack: bool = (str(entry.get("category", "")) == "prop")
			var is_structural_prop: bool = (
				is_prop_pack or
				low_p.find("frame") != -1 or low_p.find("ekeri") != -1 or
				low_p.find("door") != -1 or low_p.find("body") != -1 or
				low_p.find("box") != -1 or low_p.find("trailer") != -1 or
				low_p.find("dolly") != -1
			)
			if not is_structural_prop:
				prop_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			# Tag strictly unmistakable interior-only dashboard needles/pedals/shifters so exterior cameras skip wasted draws
			# WITHOUT ever matching exterior crane/truck parts (turntable, fuel_tank, boom_arm, outrigger_arm, etc.)!
			var is_cabin_detail: bool = (
				not is_structural_prop and low_p.find("steer") == -1 and low_p.find("mirror") == -1 and
				low_p.find("beacon") == -1 and low_p.find("light") == -1 and low_p.find("flag") == -1 and
				low_p.find("tank") == -1 and low_p.find("table") == -1 and low_p.find("boom") == -1 and (
					low_p.find("speedo") != -1 or low_p.find("tacho") != -1 or low_p.find("needle") != -1 or
					low_p.find("gauge") != -1 or low_p.find("pedal") != -1 or low_p.find("pbrake") != -1 or
					low_p.find("handbrake") != -1 or low_p.find("clutch") != -1 or low_p.find("shifter") != -1 or
					low_p.find("turnsignal") != -1 or low_p.find("stalk") != -1 or low_p.find("ignition") != -1
				)
			)
			if is_cabin_detail:
				prop_mi.set_meta("is_cabin_detail", true)
			elif not is_structural_prop and low_p.find("boom") == -1 and low_p.find("crane") == -1 and low_p.find("outrigger") == -1 and (
				low_p.find("caliper") != -1 or low_p.find("mv4arm") != -1 or low_p.find("mv4brake") != -1 or
				low_p.find("rotor") != -1 or low_p.find("brakedisc") != -1
			):
				prop_mi.set_meta("is_low_lod_part", true)
			var p_cam_mode := int(p_info.get("camera_mode", -2))
			if p_cam_mode != -2:
				prop_mi.set_meta("ror_camera_mode", p_cam_mode)
			prop_mi.set_meta("mesh_stem", p_stem)
			root_n.add_child(prop_mi)
			slot["prop_instances"].append(prop_mi)


	wheel_mi.visible = main.sim_node.get_wheel_count_for(actor_idx) > slot["tire_instances"].size()
	var base_paint_col := Color(0.42, 0.44, 0.48, 1.0)
	for sm in slot.get("shader_mats", []):
		if sm is ShaderMaterial and (sm as ShaderMaterial).shader == main.flex_std_shader:
			var atex = (sm as ShaderMaterial).get_shader_parameter("albedo_tex")
			if atex is Texture2D:
				base_paint_col = _sample_vehicle_paint_color(atex)
				break
	_apply_vehicle_material_quality(slot)
	slot["base_paint_color"] = base_paint_col
	if building_traffic_simplified:
		slot["suspension_visuals"] = {}
		main.car_parts.apply_to(actor_idx, slot)
		main.plates.hide_old(slot)
	else:
		slot["suspension_visuals"] = preload("res://scripts/main/SuspensionVisuals.gd").build_for_slot(main.sim_node, actor_idx, root_n, entry)
		if main.bulk_cargo != null:
			main.bulk_cargo.register_slot(actor_idx, root_n, entry)
		main.car_parts.apply_to(actor_idx, slot)
		main._dirt.survey(actor_idx, slot)
		main.plates.hide_old(slot)
	if main.tire_effects != null:
		main.tire_effects.set_actor_paint_color(actor_idx, base_paint_col)
	return slot

# ----------------------------------------------------------------------------
# Build 19: BeamNG-Style Vehicle Configurator + Walk Mode + Interactive Panels
# ----------------------------------------------------------------------------
func apply_vehicle_custom_for(actor_idx: int, custom: Dictionary) -> void:
	if actor_idx < 0 or actor_idx >= main.vehicle_slots.size():
		return
	var slot: Dictionary = main.vehicle_slots[actor_idx]
	var cur: Dictionary = slot.get("custom", {"paint": [1.0, 1.0, 1.0, 0.0], "finish": 0, "hidden_parts": [], "panel_mask": 0})
	for k in custom.keys():
		cur[k] = custom[k]
	slot["custom"] = cur
	if custom.has("skin") and str(custom["skin"]) != str(slot.get("active_skin", "")):
		_rebuild_slot_with_skin(actor_idx, str(custom["skin"]), cur)
		return

	var p_arr: Array = cur.get("paint", [1.0, 1.0, 1.0, 0.0])
	var tint := Color(1.0, 1.0, 1.0, 0.0)
	if p_arr.size() >= 4:
		tint = Color(float(p_arr[0]), float(p_arr[1]), float(p_arr[2]), clampf(float(p_arr[3]), 0.0, 1.0))
	var fin := clampi(int(cur.get("finish", 0)), 0, 3)
	var met_add := 0.0
	var rgh_ovr := -1.0
	match fin:
		1: # METALLIC
			met_add = 0.24; rgh_ovr = 0.20
		2: # MATTE
			met_add = -0.15; rgh_ovr = 0.78
		3: # CHROME
			met_add = 0.65; rgh_ovr = 0.08
	for sm in slot.get("paintable_mats", []):
		if sm is ShaderMaterial:
			(sm as ShaderMaterial).set_shader_parameter("paint_tint", tint)
			(sm as ShaderMaterial).set_shader_parameter("paint_metallic_add", met_add)
			(sm as ShaderMaterial).set_shader_parameter("paint_roughness_override", rgh_ovr)
	if (slot.get("paintable_mats", []) as Array).is_empty() and (tint.a > 0.001 or slot.has("mask_paint")):
		if ensure_mask_paint(actor_idx):
			_apply_mask_paint(slot, tint, met_add, rgh_ovr)
	if main.tire_effects != null:
		var eff_col: Color = tint if tint.a > 0.25 else slot.get("base_paint_color", Color(0.42, 0.44, 0.48, 1.0))
		main.tire_effects.set_actor_paint_color(actor_idx, eff_col)

	var hidden_map: Dictionary = {}
	for hp in cur.get("hidden_parts", []):
		hidden_map[str(hp)] = true
	for mi in slot.get("flex_instances", []):
		if not is_instance_valid(mi):
			continue
		if mi.material_override != null and bool(mi.material_override.get_meta("ror_invisible", false)):
			continue
		var is_cfg_hid: bool = hidden_map.has(mi.name)
		mi.set_meta("configurator_hidden", is_cfg_hid)
	main.car_parts.apply_to(actor_idx, slot)
	main._dirt.survey(actor_idx, slot)
	main.cabin_items.apply(actor_idx)
	main.plates.apply(actor_idx)
	main._update_vehicle_lod_visibility()

	if cur.has("panel_mask") and main.sim_node != null:
		main.sim_node.set_panel_open_mask_for(actor_idx, int(cur["panel_mask"]))


# ----------------------------------------------------------------------------
# RoR skins (.skin): texture / material replacement, chosen in the tuning menu (custom["skin"])
# ----------------------------------------------------------------------------
static func find_skin(entry: Dictionary, skin_name: String) -> Dictionary:
	if skin_name.strip_edges().is_empty():
		return {}
	var low := skin_name.strip_edges().to_lower()
	for s in entry.get("skins", []):
		if s is Dictionary and str((s as Dictionary).get("name", "")).strip_edges().to_lower() == low:
			return s
	return {}

func _apply_skin_material_replacements(mats: Dictionary, repl: Dictionary) -> void:
	for old_n in repl.keys():
		var new_mat := _resolve_material(mats, str(repl[old_n]))
		if new_mat == null:
			continue
		var low_old := str(old_n).to_lower()
		var hit := false
		for k in mats.keys():
			if str(k).to_lower() == low_old:
				var use_mat := new_mat
				var old_mat: Material = mats[k]
				# Ogre skins often reuse alpha as a reflection mask: keep the replaced body opaque if it was
				if old_mat is StandardMaterial3D and new_mat is StandardMaterial3D \
						and (old_mat as StandardMaterial3D).transparency == BaseMaterial3D.TRANSPARENCY_DISABLED \
						and (new_mat as StandardMaterial3D).transparency != BaseMaterial3D.TRANSPARENCY_DISABLED:
					use_mat = new_mat.duplicate()
					(use_mat as StandardMaterial3D).transparency = BaseMaterial3D.TRANSPARENCY_DISABLED
					(use_mat as StandardMaterial3D).depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_OPAQUE_ONLY
				mats[k] = use_mat
				hit = true
		if not hit:
			mats[str(old_n)] = new_mat

func _rebuild_slot_with_skin(actor_idx: int, skin_name: String, custom: Dictionary) -> void:
	var slot: Dictionary = main.vehicle_slots[actor_idx]
	var entry: Dictionary = (slot.get("entry", {}) as Dictionary).duplicate()
	entry["active_skin"] = skin_name
	var old_root: Node3D = slot.get("root", null)
	if is_instance_valid(old_root):
		old_root.queue_free()
	var new_slot := _build_visual_slot(actor_idx, entry)
	main.vehicle_slots[actor_idx] = new_slot
	for k: String in ["crew", "driver_away"]:
		if slot.has(k):
			new_slot[k] = slot[k]
	var cust := custom.duplicate(true)
	cust["skin"] = str(new_slot.get("active_skin", ""))
	new_slot["custom"] = cust
	apply_vehicle_custom_for(actor_idx, {})
	main._update_all_vehicle_visuals()

# ----------------------------------------------------------------------------
# Colour-mask paint for atlas-textured mods without a dedicated paint material (e.g. ETK "etki").
# The body material is the largest-area opaque material that is not a light / glass / chrome / interior part;
# its dominant colour drives a hue mask in the flex shader (see ShaderSources: mask_paint / mask_src).
# ----------------------------------------------------------------------------
static func is_paint_excluded_name(ml: String) -> bool:
	for kw in ["light", "lamp", "lens", "chrome", "frame", "bullbar", "deck", "wheel", "tire", "tyre", "band",
			"interior", "inside", "glass", "window", "mirror", "dash", "black", "rubber", "grill", "engine",
			"exhaust", "plate", "chassis", "underbody", "carpet", "seat", "gauge", "needle", "steer", "tacho",
			"speedo", "signal", "flare", "beacon", "emblem", "badge", "letter", "decal", "hitch", "goose"]:
		if ml.find(kw) != -1:
			return true
	return ml.find("rim") != -1 and ml.find("primary") == -1 and ml.find("trim") == -1

## Dominant body colour of a texture. With `uvs` (texture coordinates of the body mesh) only texels the
## body actually uses are counted; otherwise a 40x40 grid over the whole texture is used.
func _sample_dominant_body_color(tex: Texture2D, uvs: PackedVector2Array = PackedVector2Array(), weights: PackedFloat32Array = PackedFloat32Array()) -> Dictionary:
	if tex == null:
		return {}
	var dkey := "%d:%d" % [tex.get_instance_id(), uvs.size()]
	if _dom_body_color_cache.has(dkey):
		return _dom_body_color_cache[dkey]
	var img := tex.get_image()
	if img == null or img.is_empty():
		return {}
	if img.is_compressed():
		img = img.duplicate()
		img.decompress()
	var w := img.get_width()
	var h := img.get_height()
	if w <= 0 or h <= 0:
		return {}
	var hue_w := PackedFloat32Array(); hue_w.resize(12)
	var hue_c: Array = []
	for _i in range(12):
		hue_c.append(Color(0, 0, 0, 0))
	var neu_w := PackedFloat32Array(); neu_w.resize(4)
	var neu_c: Array = [Color(0, 0, 0, 0), Color(0, 0, 0, 0), Color(0, 0, 0, 0), Color(0, 0, 0, 0)]
	var valid := 0.0
	var chromatic := 0.0
	var pts := PackedVector2Array()
	var pw := PackedFloat32Array()
	if uvs.size() >= 16:
		for ui in range(uvs.size()):
			var uv := uvs[ui]
			pts.append(Vector2(clampi(int(fposmod(uv.x, 1.0) * w), 0, w - 1), clampi(int(fposmod(uv.y, 1.0) * h), 0, h - 1)))
			pw.append(weights[ui] if ui < weights.size() else 1.0)
	else:
		var step_x := maxi(1, w / 40)
		var step_y := maxi(1, h / 40)
		for gy in range(step_y / 2, h, step_y):
			for gx in range(step_x / 2, w, step_x):
				pts.append(Vector2(gx, gy))
				pw.append(1.0)
	for pi in range(pts.size()):
		var p := pts[pi]
		var wt := pw[pi]
		var c := img.get_pixel(int(p.x), int(p.y))
		if c.a < 0.85 or c.v < 0.06 or wt <= 0.0:
			continue # UV padding / cut-outs
		valid += wt
		if c.s > 0.28 and c.v > 0.14:
			var b := int(floor(c.h * 12.0)) % 12
			hue_w[b] += wt
			hue_c[b] = Color(hue_c[b].r + c.r * wt, hue_c[b].g + c.g * wt, hue_c[b].b + c.b * wt, 0)
			chromatic += wt
		else: # low-chroma bodies (white, cream, silver, grey, black)
			var nb := clampi(int(c.v * 4.0), 0, 3)
			neu_w[nb] += wt
			neu_c[nb] = Color(neu_c[nb].r + c.r * wt, neu_c[nb].g + c.g * wt, neu_c[nb].b + c.b * wt, 0)
	if pts.size() < 8 or valid <= 0.0:
		return {}
	var best := -1
	var best_w := 0.0
	for i in range(12):
		var tw := hue_w[i] + 0.5 * (hue_w[(i + 1) % 12] + hue_w[(i + 11) % 12])
		if tw > best_w:
			best_w = tw
			best = i
	var res: Dictionary = {}
	if best >= 0 and hue_w[best] > 0.0 and best_w / valid >= 0.12:
		var cc: Color = hue_c[best]
		var n := hue_w[best]
		res = {"color": Color(cc.r / n, cc.g / n, cc.b / n, 1.0), "neutral": false, "coverage": best_w / valid}
	else:
		var nbest := 0
		for i in range(4):
			if neu_w[i] > neu_w[nbest]:
				nbest = i
		if neu_w[nbest] > 0.0:
			var nc: Color = neu_c[nbest]
			var nn := neu_w[nbest]
			res = {"color": Color(nc.r / nn, nc.g / nn, nc.b / nn, 1.0), "neutral": true, "coverage": neu_w[nbest] / valid}
	if _dom_body_color_cache.size() >= 128:
		_dom_body_color_cache.clear()
	_dom_body_color_cache[dkey] = res
	return res

func _is_flex_std(m: Material) -> bool:
	if not (m is ShaderMaterial):
		return false
	var sh: Shader = (m as ShaderMaterial).shader
	return sh == main.flex_std_shader or sh == main.flex_std_low or sh == main.flex_std_ni or sh == main.flex_std_ni_low

func _albedo_of(m: Material) -> Texture2D:
	if _is_flex_std(m):
		var t: Variant = (m as ShaderMaterial).get_shader_parameter("albedo_tex")
		return t as Texture2D if t is Texture2D else null
	if m is StandardMaterial3D:
		return (m as StandardMaterial3D).albedo_texture
	return null

func _mask_paint_eligible(m: Material, mat_name: String, light_mats: Dictionary) -> bool:
	if m == null or bool(m.get_meta("ror_invisible", false)) or light_mats.has(m) or _albedo_of(m) == null:
		return false
	if is_paint_excluded_name(mat_name.to_lower()):
		return false
	if m is StandardMaterial3D:
		var st := m as StandardMaterial3D
		if st.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA or st.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED or st.emission_enabled:
			return false
		return true
	return _is_flex_std(m)

## Prepares colour-mask paint for a vehicle without dedicated paint materials. Returns false when no body
## material can be identified (the tuning menu then explains why painting is unavailable).
func ensure_mask_paint(actor_idx: int) -> bool:
	if actor_idx < 0 or actor_idx >= main.vehicle_slots.size():
		return false
	var slot: Dictionary = main.vehicle_slots[actor_idx]
	if slot.has("mask_paint"):
		return not (slot["mask_paint"] as Dictionary).is_empty()
	slot["mask_paint"] = {}
	var mats: Dictionary = slot.get("mats", {})
	var names_of: Dictionary = {} # Material -> name
	for k in mats.keys():
		if not names_of.has(mats[k]):
			names_of[mats[k]] = str(k)
	# Per-panel GLES materials use the same paint mask as the source atlas.
	var variants: Dictionary = slot.get("panel_variants", {})
	for base in variants:
		if names_of.has(base):
			for panel in variants[base].values():
				names_of[panel] = names_of[base]
	var light_mats: Dictionary = {}
	for al in slot.get("anim_light_mats", []):
		if al is Dictionary and al.get("mat") != null:
			light_mats[al["mat"]] = true
	var score: Dictionary = {}
	var insts: Array = []
	insts.append_array(slot.get("flex_instances", [])) # props (dashboards, axles, interiors) never count as body
	var body_mi: Variant = slot.get("body_mesh_inst", null)
	if body_mi is MeshInstance3D and (body_mi as MeshInstance3D).visible:
		insts.append(body_mi)
	for mi_v in insts:
		var mi := mi_v as MeshInstance3D
		if mi == null or not is_instance_valid(mi) or mi.material_override == null:
			continue
		var m: Material = mi.material_override
		if not names_of.has(m) or not _mask_paint_eligible(m, str(names_of[m]), light_mats):
			continue
		var area := 0.05
		if mi.mesh != null:
			var sz := mi.mesh.get_aabb().size
			area = sz.x * sz.y + sz.y * sz.z + sz.x * sz.z
		score[m] = float(score.get(m, 0.0)) + area
	var best: Material = null
	var best_s := 0.0
	for m in score.keys():
		if float(score[m]) > best_s:
			best_s = float(score[m])
			best = m
	if best == null:
		return false
	# Sample the atlas only where the biggest meshes of the body material map it (atlases also hold trim/lights)
	var uvs := PackedVector2Array()
	var uv_w := PackedFloat32Array()
	var body_insts: Array = []
	for mi_v in insts:
		var mi := mi_v as MeshInstance3D
		if mi != null and is_instance_valid(mi) and mi.material_override == best and mi.mesh != null:
			body_insts.append(mi)
	body_insts.sort_custom(func(a: MeshInstance3D, b: MeshInstance3D) -> bool:
		var sa := a.mesh.get_aabb().size
		var sb := b.mesh.get_aabb().size
		return sa.x * sa.y + sa.y * sa.z + sa.x * sa.z > sb.x * sb.y + sb.y * sb.z + sb.x * sb.z)
	for mi in body_insts.slice(0, 4):
		var am := (mi as MeshInstance3D).mesh
		for si in range(am.get_surface_count()):
			var arr := am.surface_get_arrays(si)
			if arr.size() <= Mesh.ARRAY_INDEX or not (arr[Mesh.ARRAY_TEX_UV] is PackedVector2Array) or not (arr[Mesh.ARRAY_VERTEX] is PackedVector3Array):
				continue
			var suv: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV]
			var sv: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			var sidx: PackedInt32Array = arr[Mesh.ARRAY_INDEX] if arr[Mesh.ARRAY_INDEX] is PackedInt32Array else PackedInt32Array()
			var tri_n := (sidx.size() if not sidx.is_empty() else sv.size()) / 3
			var stride := maxi(1, tri_n / 2000)
			for t in range(0, tri_n, stride):
				var i0 := sidx[t * 3] if not sidx.is_empty() else t * 3
				var i1 := sidx[t * 3 + 1] if not sidx.is_empty() else t * 3 + 1
				var i2 := sidx[t * 3 + 2] if not sidx.is_empty() else t * 3 + 2
				if i2 >= suv.size() or i2 >= sv.size():
					continue
				# Triangle-area weighted texel at the centroid: dense trim geometry must not outvote big panels
				uvs.append((suv[i0] + suv[i1] + suv[i2]) / 3.0)
				uv_w.append((sv[i1] - sv[i0]).cross(sv[i2] - sv[i0]).length() * 0.5)
	var dom := _sample_dominant_body_color(_albedo_of(best), uvs, uv_w)
	if dom.is_empty():
		return false
	var src: Vector4 = SHADER_SRC.mask_src_for(dom["color"])
	var tol: Vector4 = SHADER_SRC.mask_tol_for(dom["color"])
	var atlas := _albedo_of(best)
	var shader_mats: Array = []
	var swaps: Array = []
	for m in score.keys():
		if _albedo_of(m) != atlas:
			continue
		var sm: ShaderMaterial = null
		if _is_flex_std(m):
			sm = m as ShaderMaterial
		else:
			# Opaque Ogre .material body: painted through an equivalent flex-shader copy, swapped in only while painted
			sm = ShaderMaterial.new()
			sm.shader = main.flex_std_shader
			sm.set_shader_parameter("albedo_tex", atlas)
			var scr := _get_procedural_scratch_texture()
			if scr != null:
				sm.set_shader_parameter("scratch_tex", scr)
			sm.set_shader_parameter("scratches_enabled", 1.0 if main.scratches_enabled else 0.0)
			sm.set_shader_parameter("has_damage", false)
			sm.set_shader_parameter("has_spec", false)
			swaps.append({"from": m, "to": sm, "insts": []})
		sm.set_shader_parameter("mask_src", src)
		sm.set_shader_parameter("mask_tol", tol)
		shader_mats.append(sm)
	slot["mask_paint"] = {"mats": shader_mats, "swaps": swaps, "src": src, "body_color": dom["color"], "material": str(names_of[best]), "coverage": dom["coverage"], "active": false}
	return true

func _apply_mask_paint(slot: Dictionary, tint: Color, met_add: float, rgh_ovr: float) -> void:
	var mp: Dictionary = slot.get("mask_paint", {})
	if mp.is_empty():
		return
	var on := tint.a > 0.001
	for sm in mp.get("mats", []):
		(sm as ShaderMaterial).set_shader_parameter("mask_paint", tint if on else Color(1, 1, 1, 0))
		(sm as ShaderMaterial).set_shader_parameter("paint_metallic_add", met_add if on else 0.0)
		(sm as ShaderMaterial).set_shader_parameter("paint_roughness_override", rgh_ovr if on else -1.0)
	if on == bool(mp.get("active", false)):
		return
	mp["active"] = on
	var insts: Array = []
	insts.append_array(slot.get("flex_instances", []))
	insts.append_array(slot.get("prop_instances", []))
	if slot.get("body_mesh_inst") is MeshInstance3D:
		insts.append(slot["body_mesh_inst"])
	for sw in mp.get("swaps", []):
		var from_m: Material = sw["from"]
		var to_m: Material = sw["to"]
		for mi_v in insts:
			var mi := mi_v as MeshInstance3D
			if mi != null and is_instance_valid(mi) and mi.material_override == (from_m if on else to_m):
				mi.material_override = to_m if on else from_m
