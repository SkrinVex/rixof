extends RefCounted
## Procedural winter for any map, without touching the map's files.
##
## - Ground physics: the simulation remaps every contact to snow / packed_snow (RoRSimulationNode
##   set_winter_mode, see Collisions::setWinterMode).
## - Terrain: the terrain splat shaders get a snow block appended to their fragment (separate
##   shader variant, like the existing TERRAIN_LOW one) — upward-facing ground goes white by a
##   noise pattern; grey, unsaturated ground (roads, gravel) gets thinner, rolled, greyish snow.
## - Map objects: their StandardMaterial3Ds (from the .material importer) are swapped for an
##   equivalent shader (same texture / tint / AO / cutout / culling / gloss) with the same snow on
##   top. Glass, water, ice, glowing, scrolling and transparent materials are left alone.
## - Grass is hidden (it would be under the snow); snowfall particles follow the camera;
##   the atmosphere gets colder light, a white ground horizon and a little more haze.
## Everything is reversible: originals are kept and restored when winter is switched off.

const SNOWFALL_LAYER := 32
const OBJ_KEY_VERSION := 2

var main: Node
var _noise: Texture2D = null
var _obj_shaders: Dictionary = {}       # variant key -> Shader
var _terrain_shaders: Dictionary = {}   # source Shader instance id -> winter Shader
var _converted: Dictionary = {}         # source material instance id -> winter ShaderMaterial (current map)
var _swaps: Array = []                  # [kind, target, index, original] for restoring
var _hidden_grass: Array = []
var _snowfall: GPUParticles3D = null
var applied := false

## Deep snow depth per level (Main.snow_depth_level): none, thin, medium, deep drifts.
const DEPTHS := [0.0, 0.10, 0.25, 0.50]
var _deep_info := PackedFloat32Array()   # SnowField base info (empty = no deep snow)
var _base_tex: ImageTexture = null
var _surface: MeshInstance3D = null
var _surface_mat: ShaderMaterial = null
var _win_tex: ImageTexture = null
# Last actual grid refresh. Upload measures CPU submission, not GPU completion.
var grid_ms := 0.0
var upload_ms := 0.0
var _win_n := 0
var _win_origin := Vector2(INF, INF)
var _win_rev := -1
var _win_t := 0.0


func _init(m: Node) -> void:
	main = m


# ------------------------------------------------------------------------------------------ GLSL

const SNOW_GLSL := """
uniform sampler2D snow_noise : filter_linear_mipmap, repeat_enable;
uniform float snow_amount = 1.0;

// Coverage of an upward-facing surface. road: rolled thin snow; foliage: patchy on leaves.
float snow_mask(vec3 wn, vec3 wp, float road, float foliage, out float fine) {
	float big = texture(snow_noise, wp.xz * 0.019).r;
	fine = texture(snow_noise, wp.xz * 0.33 + vec2(0.37, 0.71)).r;
	float up = smoothstep(0.42, 0.80, wn.y + (big - 0.5) * 0.36 + (fine - 0.5) * 0.12);
	// Leaves / needles are mostly crossed vertical cards: their normals say nothing about "top",
	// so they get small clumps of snow everywhere, a little more on the upward-facing ones.
	// The clump pattern is 3D (three projections averaged): a 2D one smeared into long diagonal
	// streaks on the vertical cards. Far away, where it would shimmer, it evens out to a light
	// dusting.
	vec3 cp = wp * 0.32;
	float clump = (texture(snow_noise, cp.xz).r + texture(snow_noise, cp.xy + vec2(0.31, 0.17)).r
		+ texture(snow_noise, cp.zy + vec2(0.63, 0.41)).r) * (1.0 / 3.0);
	float clump_cov = smoothstep(0.50, 0.58, clump + abs(wn.y) * 0.08);
	float far_f = smoothstep(0.12, 0.45, length(fwidth(cp)));
	clump_cov = mix(clump_cov, 0.38, far_f);
	up = mix(up, max(up * 0.8, clump_cov), foliage);
	// Roads: rolled, dirty crust with the asphalt showing through in patches (wheel-worn), not a
	// clean white sheet.
	float worn = smoothstep(0.35, 0.70, big * 0.65 + fine * 0.55);
	float c = up * mix(1.0, mix(0.85, 0.30, worn), road) * mix(1.0, 0.75, foliage);
	return clamp(c * snow_amount, 0.0, 1.0);
}

vec3 snow_albedo(vec3 base, float road, float fine) {
	vec3 s = mix(vec3(0.66, 0.70, 0.76), vec3(0.80, 0.83, 0.88), fine);
	// Rolled road snow: matte, slightly warm off-white with grit from the road under it; not the
	// smooth blue-grey that reads as ice.
	vec3 rolled = s * vec3(0.86, 0.84, 0.80) * (0.82 + 0.16 * fine);
	return mix(s, mix(rolled, base, 0.30), road);
}

// Grey, unsaturated, not-bright ground reads as road / gravel / concrete.
float snow_auto_road(vec3 c) {
	float sat = max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b));
	float lum = dot(c, vec3(0.299, 0.587, 0.114));
	return (1.0 - smoothstep(0.025, 0.07, sat)) * (1.0 - smoothstep(0.30, 0.55, lum));
}
"""

## Deep snow on the ground (C++ SnowField): the fresh depth over the whole map raises the terrain;
## inside the window around the car the SnowSurface mesh draws the surface (with ruts) instead and
## the terrain stays just under it.
const SNOW_DEEP_GLSL := """
uniform sampler2D snow_base_tex : filter_linear;
uniform vec4 snow_base = vec4(0.0, 0.0, 1.0, 0.0);   // origin x, z, cell size, max depth (0 = none)
uniform vec2 snow_base_size = vec2(1.0);
uniform vec4 snow_win = vec4(0.0, 0.0, 1.0, 0.0);    // window origin x, z, size, active
varying float v_snow_depth;

float snow_fresh(vec2 xz) {
	if (snow_base.w <= 0.0) {
		return 0.0;
	}
	vec2 uv = ((xz - snow_base.xy) / snow_base.z + 0.5) / snow_base_size;
	if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) {
		return 0.0;
	}
	return textureLod(snow_base_tex, uv, 0.0).r * snow_base.w;
}

// Vertex offset for ground at world xz: up by the snow, or just under the window's surface mesh.
float snow_ground_offset(vec2 xz, out float d) {
	d = snow_fresh(xz);
	vec2 q = (xz - snow_win.xy) / snow_win.z;
	float m = 1.5 / snow_win.z;
	float inner = snow_win.w * step(m, q.x) * step(q.x, 1.0 - m) * step(m, q.y) * step(q.y, 1.0 - m);
	return mix(d, -0.04, inner);
}
"""

## Start of the terrain vertex(): deep snow raises it.
const TERRAIN_SNOW_VERTEX := """
	{
		vec3 sv_wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
		float sv_d;
		VERTEX.y += snow_ground_offset(sv_wp.xz, sv_d);
		v_snow_depth = sv_d;
	}
"""

## Appended to the end of the terrain fragment() (ALBEDO already final there).
const TERRAIN_SNOW_BLOCK := """
	{
		vec3 sw_n = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
		vec3 sw_p = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
		float sw_deep = smoothstep(0.015, 0.06, v_snow_depth);
		float sw_road = snow_auto_road(ALBEDO) * (1.0 - sw_deep);
		float sw_fine;
		float sw_c = max(snow_mask(sw_n, sw_p, sw_road, 0.0, sw_fine), sw_deep);
		ALBEDO = mix(ALBEDO, snow_albedo(ALBEDO, sw_road, sw_fine), sw_c);
		ROUGHNESS = mix(ROUGHNESS, mix(0.62, 0.92, sw_road), sw_c);
	}
"""


## Winter copy of a terrain shader: snow uniforms after the render_mode line, snow block at the
## end of fragment() (the last function in the terrain shaders).
func _winter_terrain_shader(src: Shader) -> Shader:
	var key := src.get_instance_id()
	if _terrain_shaders.has(key):
		return _terrain_shaders[key]
	var code := src.code
	var rm := code.find("render_mode")
	var line_end := code.find("\n", rm if rm >= 0 else code.find("shader_type"))
	code = code.substr(0, line_end + 1) + SNOW_GLSL + SNOW_DEEP_GLSL + code.substr(line_end + 1)
	var vtx := code.find("void vertex()")
	var vtx_open := code.find("{", vtx) if vtx >= 0 else -1
	if vtx_open < 0:
		return src
	code = code.substr(0, vtx_open + 1) + TERRAIN_SNOW_VERTEX + code.substr(vtx_open + 1)
	var frag := code.find("void fragment()")
	var close := code.rfind("}")
	if frag < 0 or close < frag:
		return src
	code = code.substr(0, close) + TERRAIN_SNOW_BLOCK + code.substr(close)
	var sh := Shader.new()
	sh.code = code
	_terrain_shaders[key] = sh
	return sh


## StandardMaterial3D look (the subset the map importer produces) + snow.
func _object_shader(std: BaseMaterial3D) -> Shader:
	var modes := PackedStringArray(["depth_draw_opaque"])
	modes.append("cull_disabled" if std.cull_mode == BaseMaterial3D.CULL_DISABLED else ("cull_front" if std.cull_mode == BaseMaterial3D.CULL_FRONT else "cull_back"))
	if std.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED:
		modes.append("unshaded")
	if std.diffuse_mode == BaseMaterial3D.DIFFUSE_LAMBERT:
		modes.append("diffuse_lambert")
	if std.specular_mode == BaseMaterial3D.SPECULAR_DISABLED:
		modes.append("specular_disabled")
	var scissor := std.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	var aniso := std.texture_filter == BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	var key := "%s|%s|%s|%d" % [",".join(modes), scissor, aniso, OBJ_KEY_VERSION]
	if _obj_shaders.has(key):
		return _obj_shaders[key]
	var filt := "filter_linear_mipmap_anisotropic" if aniso else "filter_linear_mipmap"
	var code := "shader_type spatial;\nrender_mode %s;\n" % ", ".join(modes)
	code += SNOW_GLSL + SNOW_DEEP_GLSL
	code += """
uniform bool snow_displace = false;
uniform vec4 albedo : source_color = vec4(1.0);
uniform sampler2D albedo_tex : source_color, %s, repeat_enable;
uniform bool has_albedo_tex = false;
uniform bool use_vcol = false;
uniform bool vcol_srgb = false;
uniform sampler2D ao_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform bool has_ao = false;
uniform vec3 uv1_scale = vec3(1.0);
uniform vec3 uv1_offset = vec3(0.0);
uniform float roughness = 1.0;
uniform float metallic = 0.0;
uniform float specular = 0.5;
uniform float alpha_scissor = 0.5;
uniform float snow_road = 0.0;
uniform float snow_foliage = 0.0;
uniform bool snow_road_auto = false;

void vertex() {
	UV = UV * uv1_scale.xy + uv1_offset.xy;
	v_snow_depth = 0.0;
	if (snow_displace) {
		float sd;
		VERTEX.y += snow_ground_offset((MODEL_MATRIX * vec4(VERTEX, 1.0)).xz, sd);
		v_snow_depth = sd;
	}
}

void fragment() {
	vec4 c = albedo;
	if (has_albedo_tex) {
		c *= texture(albedo_tex, UV);
	}
	if (use_vcol) {
		vec4 vc = COLOR;
		if (vcol_srgb) {
			vc.rgb = mix(pow((vc.rgb + vec3(0.055)) * (1.0 / 1.055), vec3(2.4)), vc.rgb * (1.0 / 12.92), lessThan(vc.rgb, vec3(0.04045)));
		}
		c *= vc;
	}
	if (has_ao) {
		c.rgb *= texture(ao_tex, UV2).rgb;
	}
""" % filt
	if scissor:
		code += "\tALPHA = c.a;\n\tALPHA_SCISSOR_THRESHOLD = alpha_scissor;\n"
	code += """
	vec3 wn = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
	vec3 wp = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float deep = smoothstep(0.015, 0.06, v_snow_depth);
	float road = (snow_road_auto ? snow_auto_road(c.rgb) : snow_road) * (1.0 - deep);
	float fine;
	float cov = max(snow_mask(wn, wp, road, snow_foliage, fine), deep);
	ALBEDO = mix(c.rgb, snow_albedo(c.rgb, road, fine), cov);
	ROUGHNESS = mix(roughness, mix(0.62, 0.92, road), cov);
	METALLIC = metallic * (1.0 - cov);
	SPECULAR = mix(specular, mix(0.35, 0.15, road), cov);
}
"""
	var sh := Shader.new()
	sh.code = code
	_obj_shaders[key] = sh
	return sh


# ------------------------------------------------------------------------------------- materials

const ROAD_WORDS := ["road", "asphalt", "tarmac", "street", "pavement", "parking", "sidewalk", "concrete", "runway", "way", "lane", "path", "trail", "cross", "drive", "gravel", "pave"]
const SKIP_WORDS := ["glass", "window", "water", "mud", "agua", "vidrio", "ventana", "cristal", "light", "lamp", "neon", "sky"]

static var _ICE_RE := RegEx.create_from_string("(^|[^a-z])ice([^a-z]|$)")

## The words in a map material's name that winter looks at (see _eligible and _winter_material).
func name_look(mname: String) -> String:
	var low := mname.to_lower()
	var out := ""
	for w in SKIP_WORDS:
		if low.contains(w):
			out = "skip"
	for w in ROAD_WORDS:
		if low.contains(w):
			out += "road"
			break
	if _ICE_RE.search(low) != null:
		out += "ice"
	return out

func _eligible(mat: Material) -> bool:
	if not (mat is BaseMaterial3D):
		return false
	var b := mat as BaseMaterial3D
	if b.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED and b.transparency != BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR:
		return false
	if b.shading_mode == BaseMaterial3D.SHADING_MODE_PER_VERTEX or b.blend_mode != BaseMaterial3D.BLEND_MODE_MIX:
		return false
	if b.emission_enabled or b.normal_enabled or b.albedo_color.a < 0.99 or b.roughness < 0.30:
		return false
	if b.has_meta("uv_scroll"):
		return false
	var nm := str(b.get_meta("ror_name", "")).to_lower()
	for w in SKIP_WORDS:
		if nm.find(w) != -1:
			return false
	# "ice" only as a word of its own ("police", "office" are fine).
	if _ICE_RE.search(nm) != null:
		return false
	return true


func _winter_material(src: BaseMaterial3D) -> ShaderMaterial:
	var key := src.get_instance_id()
	if _converted.has(key):
		return _converted[key]
	var sm := ShaderMaterial.new()
	sm.shader = _object_shader(src)
	sm.set_shader_parameter("albedo", src.albedo_color)
	sm.set_shader_parameter("has_albedo_tex", src.albedo_texture != null)
	if src.albedo_texture != null:
		sm.set_shader_parameter("albedo_tex", src.albedo_texture)
	sm.set_shader_parameter("use_vcol", src.vertex_color_use_as_albedo)
	sm.set_shader_parameter("vcol_srgb", src.vertex_color_is_srgb)
	var ao_ok := src.detail_enabled and src.detail_albedo != null and src.detail_uv_layer == BaseMaterial3D.DETAIL_UV_2
	sm.set_shader_parameter("has_ao", ao_ok)
	if ao_ok:
		sm.set_shader_parameter("ao_tex", src.detail_albedo)
	sm.set_shader_parameter("uv1_scale", src.uv1_scale)
	sm.set_shader_parameter("uv1_offset", src.uv1_offset)
	sm.set_shader_parameter("roughness", src.roughness)
	sm.set_shader_parameter("metallic", src.metallic)
	sm.set_shader_parameter("specular", src.metallic_specular)
	sm.set_shader_parameter("alpha_scissor", src.alpha_scissor_threshold)
	var nm := str(src.get_meta("ror_name", "")).to_lower()
	var road := 0.0
	for w in ROAD_WORDS:
		if nm.find(w) != -1:
			road = 1.0
	sm.set_shader_parameter("snow_road", road)
	# Untextured vertex-colour ground (proving ground, flat maps): pick roads from the colour.
	sm.set_shader_parameter("snow_road_auto", src.vertex_color_use_as_albedo and src.albedo_texture == null and not src.has_meta("flat_batch"))
	sm.set_shader_parameter("snow_foliage", 1.0 if src.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR else 0.0)
	_set_snow_params(sm)
	sm.set_meta("winter_of", src)
	_converted[key] = sm
	return sm


func _set_snow_params(sm: ShaderMaterial) -> void:
	sm.set_shader_parameter("snow_noise", _noise_texture())
	sm.set_shader_parameter("snow_amount", 1.0)


func _noise_texture() -> Texture2D:
	if _noise != null:
		return _noise
	var n := FastNoiseLite.new()
	n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	n.frequency = 0.012
	n.fractal_octaves = 4
	n.seed = 7
	var img := n.get_seamless_image(256, 256)
	img.convert(Image.FORMAT_L8)
	img.generate_mipmaps()
	_noise = ImageTexture.create_from_image(img)
	return _noise


## Winter variant for a terrain ShaderMaterial's current shader (used by GraphicsSettings when it
## picks the low / full terrain shader).
func terrain_variant(sm: ShaderMaterial, base: Shader) -> Shader:
	if not applied or base == null:
		return base
	_set_snow_params(sm)
	return _winter_terrain_shader(base)


# ----------------------------------------------------------------------------------- apply/undo

## Switch the current map into / out of winter. Safe to call repeatedly (and on every map load).
func apply(on: bool) -> void:
	if main.sim_node != null and main.sim_node.has_method("set_winter_mode"):
		main.sim_node.set_winter_mode(on)
	_restore()
	applied = on
	if on:
		_apply_materials()
		_hide_grass()
	_refresh_terrain_shaders()
	refresh_deep()
	_update_snowfall_node()
	main._reapply_current_atmosphere()


## A new map was loaded: forget the previous map's converted materials (they are freed with it).
func on_map_loaded() -> void:
	_swaps.clear()
	_hidden_grass.clear()
	_converted.clear()
	applied = false
	apply(bool(main.winter_mode))


func _restore() -> void:
	for i in range(_swaps.size() - 1, -1, -1):
		var s: Array = _swaps[i]
		var target = s[1]
		if not is_instance_valid(target):
			continue
		match s[0]:
			"override":
				(target as GeometryInstance3D).material_override = s[3]
			"surface":
				(target as ArrayMesh).surface_set_material(int(s[2]), s[3])
	_swaps.clear()
	for g in _hidden_grass:
		if is_instance_valid(g):
			(g as Node3D).visible = true
	_hidden_grass.clear()


func _apply_materials() -> void:
	var nodes: Array = []
	if main.terrain_mesh_inst != null:
		nodes.append(main.terrain_mesh_inst)
	for root_name in ["terrain_chunks_root", "terrain_objects_root"]:
		var r: Node = main.get(root_name)
		if r != null:
			nodes.append_array(r.get_children())
	var seen_meshes := {}
	for n in nodes:
		if not (n is GeometryInstance3D) or n.has_meta("is_grass"):
			continue
		var gi := n as GeometryInstance3D
		if gi.material_override != null and _eligible(gi.material_override):
			_swaps.append(["override", gi, 0, gi.material_override])
			gi.material_override = _winter_material(gi.material_override)
		var mesh: Mesh = null
		if gi is MeshInstance3D:
			mesh = (gi as MeshInstance3D).mesh
		elif gi is MultiMeshInstance3D and (gi as MultiMeshInstance3D).multimesh != null:
			mesh = (gi as MultiMeshInstance3D).multimesh.mesh
		if mesh is ArrayMesh and not seen_meshes.has(mesh.get_instance_id()):
			seen_meshes[mesh.get_instance_id()] = true
			var am := mesh as ArrayMesh
			for si in am.get_surface_count():
				var m := am.surface_get_material(si)
				if m != null and _eligible(m):
					_swaps.append(["surface", am, si, m])
					am.surface_set_material(si, _winter_material(m))


func _hide_grass() -> void:
	var r: Node = main.terrain_objects_root
	if r == null:
		return
	for ch in r.get_children():
		if ch.has_meta("is_grass") and (ch as Node3D).visible:
			(ch as Node3D).visible = false
			_hidden_grass.append(ch)


func _refresh_terrain_shaders() -> void:
	# Terrain splat materials carry shader_full / shader_low; GraphicsSettings picks the variant
	# (and asks terrain_variant() for the winter one).
	var tm = main.terrain_mesh_inst.material_override if main.terrain_mesh_inst != null else null
	if tm is ShaderMaterial and tm.has_meta("shader_full"):
		main._gfx_settings._select_shader_variant(tm)


# ------------------------------------------------------------------------------------ deep snow

const SURFACE_SHADER := """
uniform sampler2D win_tex : filter_nearest;
uniform int win_n = 128;
uniform float base_y = 0.0;
varying float v_left;
varying float v_cover;
varying vec3 v_wp;

float win_h(ivec2 c) {
	return texelFetch(win_tex, clamp(c, ivec2(0), ivec2(win_n - 1)), 0).r;
}

void vertex() {
	ivec2 c = ivec2(round(UV * float(win_n - 1)));
	vec3 t = texelFetch(win_tex, c, 0).rgb;
	// The last metre dives under the terrain, so the window's edge never shows.
	float edge = float(min(min(c.x, c.y), min(win_n - 1 - c.x, win_n - 1 - c.y))) * 0.25;
	VERTEX.y = base_y + t.r - (1.0 - clamp(edge, 0.0, 1.0)) * 0.45;
	NORMAL = normalize(vec3(win_h(c - ivec2(1, 0)) - win_h(c + ivec2(1, 0)), 0.5, win_h(c - ivec2(0, 1)) - win_h(c + ivec2(0, 1))));
	v_left = t.g;
	v_cover = t.b;
	v_wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	if (v_cover < 0.5) {
		discard;
	}
	float fine = texture(snow_noise, v_wp.xz * 0.33 + vec2(0.37, 0.71)).r;
	vec3 s = snow_albedo(vec3(0.0), 0.0, fine);
	// Packed snow in the ruts: a little darker and bluer.
	float packed = clamp((1.0 - v_left) / 0.7, 0.0, 1.0);
	ALBEDO = mix(s, s * vec3(0.86, 0.87, 0.90), packed);
	ROUGHNESS = mix(0.62, 0.80, packed);
	SPECULAR = 0.35;
}
"""


## (Re)build deep snow for the current map and level: physics field, terrain lift, rut surface.
func refresh_deep() -> void:
	var depth := 0.0
	if applied:
		depth = float(DEPTHS[clampi(int(main.get("snow_depth_level")), 0, DEPTHS.size() - 1)])
	var sim = main.sim_node
	if sim == null or not sim.has_method("set_snow_depth"):
		return
	sim.set_snow_depth(depth)
	_deep_info = sim.get_snow_base_info() if depth > 0.0 else PackedFloat32Array()
	_base_tex = null
	if _deep_info.size() >= 7:
		var img: Image = sim.get_snow_base_image()
		if img != null:
			_base_tex = ImageTexture.create_from_image(img)
	if _base_tex == null:
		_deep_info = PackedFloat32Array()
	_set_surface(_base_tex != null)
	_push_ground_params()


func deep_active() -> bool:
	return _base_tex != null


func _window_cells() -> int:
	if OS.has_feature("mobile") or int(main.gfx_preset) <= 1:
		return 129    # 32 m
	return 257        # 64 m: the terrain mesh beyond it is too coarse for small drifts


func _set_surface(on: bool) -> void:
	grid_ms = 0.0
	upload_ms = 0.0
	if not on:
		if _surface != null and is_instance_valid(_surface):
			_surface.queue_free()
		_surface = null
		_win_tex = null
		return
	var n := _window_cells()
	if _surface != null and is_instance_valid(_surface) and _win_n == n:
		_win_origin = Vector2(INF, INF)
		return
	if _surface != null and is_instance_valid(_surface):
		_surface.queue_free()
	_win_n = n
	_win_tex = null
	_win_origin = Vector2(INF, INF)
	_surface = MeshInstance3D.new()
	_surface.name = "SnowSurface"
	_surface.mesh = _grid_mesh(n)
	_surface.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var size := (n - 1) * 0.25
	_surface.custom_aabb = AABB(Vector3(-1.0, -2000.0, -1.0), Vector3(size + 2.0, 4000.0, size + 2.0))
	_surface.visible = false   # until the first window is in
	var sh := Shader.new()
	sh.code = "shader_type spatial;\nrender_mode diffuse_lambert;\n" + SNOW_GLSL + SURFACE_SHADER
	_surface_mat = ShaderMaterial.new()
	_surface_mat.shader = sh
	_surface_mat.set_shader_parameter("win_n", n)
	_set_snow_params(_surface_mat)
	_surface.material_override = _surface_mat
	main.add_child(_surface)


## n x n vertices, 0.25 m apart, from the origin along +x / +z; UV = grid index / (n - 1).
func _grid_mesh(n: int) -> ArrayMesh:
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	verts.resize(n * n)
	uvs.resize(n * n)
	var inv := 1.0 / float(n - 1)
	for j in n:
		for i in n:
			verts[j * n + i] = Vector3(i * 0.25, 0.0, j * 0.25)
			uvs[j * n + i] = Vector2(i * inv, j * inv)
	var idx := PackedInt32Array()
	idx.resize((n - 1) * (n - 1) * 6)
	var k := 0
	for j in n - 1:
		for i in n - 1:
			var a := j * n + i
			idx[k] = a; idx[k + 1] = a + 1; idx[k + 2] = a + n
			idx[k + 3] = a + 1; idx[k + 4] = a + n + 1; idx[k + 5] = a + n
			k += 6
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return m


## Materials that draw the ground: the terrain material (shared by its chunks).
func _ground_materials() -> Array:
	var out: Array = []
	var cands: Array = []
	if main.terrain_mesh_inst != null:
		cands.append(main.terrain_mesh_inst.material_override)
	if main.terrain_chunks_root != null:
		for c in main.terrain_chunks_root.get_children():
			if c is GeometryInstance3D:
				cands.append((c as GeometryInstance3D).material_override)
	for m in cands:
		if m is ShaderMaterial and not out.has(m):
			out.append(m)
	return out


func _push_ground_params() -> void:
	var on := _base_tex != null
	for m in _ground_materials():
		var sm := m as ShaderMaterial
		if sm.has_meta("winter_of"):
			sm.set_shader_parameter("snow_displace", on)
		if on:
			sm.set_shader_parameter("snow_base_tex", _base_tex)
			sm.set_shader_parameter("snow_base", Vector4(_deep_info[0], _deep_info[1], _deep_info[2], _deep_info[5]))
			sm.set_shader_parameter("snow_base_size", Vector2(_deep_info[3], _deep_info[4]))
		else:
			sm.set_shader_parameter("snow_base", Vector4(0.0, 0.0, 1.0, 0.0))
		sm.set_shader_parameter("snow_win", Vector4(_win_origin.x, _win_origin.y, (_win_n - 1) * 0.25, 1.0 if (on and _surface != null and _surface.visible) else 0.0))


## Per frame: keep the rut surface around the car, refreshed when it moves or new ruts appear.
func restore_live_snow() -> void:
	_win_rev = -1
	_update_deep(0.06)


func _update_deep(delta: float, seconds := -1.0, replay_focus := Vector3.ZERO) -> void:
	if _surface == null or not is_instance_valid(_surface):
		return
	_win_t += delta
	if _win_t < 0.05:
		return
	_win_t = 0.0
	var sim = main.sim_node
	var focus: Vector3
	if seconds >= 0.0:
		focus = replay_focus
	elif bool(main.get("is_walking")):
		focus = main.walk_pos
	elif sim.get_vehicle_count() > 0:
		focus = sim.get_vehicle_position()
	elif main.camera != null:
		focus = main.camera.global_position
	else:
		return
	var size := (_win_n - 1) * 0.25
	var origin := Vector2(floorf(focus.x - size * 0.5), floorf(focus.z - size * 0.5))
	var rev: int = sim.get_snow_revision() if seconds < 0 else -2 - floori(seconds * 20.0)
	if origin == _win_origin and rev == _win_rev:
		return
	var base_y := floorf(focus.y)
	var t0 := Time.get_ticks_usec()
	var img: Image = sim.get_snow_window(origin.x, origin.y, _win_n, base_y, seconds)
	if img == null:
		return
	var t1 := Time.get_ticks_usec()
	grid_ms = (t1 - t0) * 0.001
	if _win_tex == null:
		_win_tex = ImageTexture.create_from_image(img)
		_surface_mat.set_shader_parameter("win_tex", _win_tex)
	else:
		_win_tex.update(img)
	upload_ms = (Time.get_ticks_usec() - t1) * 0.001
	_surface_mat.set_shader_parameter("base_y", base_y)
	_surface.global_position = Vector3(origin.x, 0.0, origin.y)
	_win_rev = rev
	var moved := origin != _win_origin
	_win_origin = origin
	if moved or not _surface.visible:
		_surface.visible = true
		_push_ground_params()


# ------------------------------------------------------------------------------------- snowfall

func refresh_snowfall() -> void:
	_update_snowfall_node()


## 0 off, 1 light, 2 heavy (main.snowfall_level); only while winter is on.
func _update_snowfall_node() -> void:
	var level := int(main.get("snowfall_level")) if applied else 0
	if level <= 0:
		if _snowfall != null and is_instance_valid(_snowfall):
			_snowfall.queue_free()
		_snowfall = null
		return
	var mobile := OS.has_feature("mobile")
	var amount := (1800 if mobile else 4000) if level == 1 else (4000 if mobile else 10000)
	if main.gfx_preset <= 1:
		amount = int(amount * 0.5)
	if _snowfall == null or not is_instance_valid(_snowfall):
		_snowfall = _make_snowfall()
		main.add_child(_snowfall)
	if main._gpu_relief:
		amount = maxi(1, amount / 2)
	if _snowfall.amount != amount:
		_snowfall.amount = amount
	var pm := _snowfall.process_material as ParticleProcessMaterial
	pm.initial_velocity_min = 0.2 if level == 1 else 0.6
	pm.initial_velocity_max = 0.8 if level == 1 else 2.4
	_snowfall.emitting = true


## Flakes live in a box around the camera: each one is drawn at its position wrapped into that
## box, so the snowfall surrounds the camera at any speed (a car at 150 km/h never leaves the
## flakes behind) while each flake still drifts and falls in the world. Flakes fade near the box
## faces so the wrap is not visible.
const SNOWFALL_BOX := Vector3(22.0, 14.0, 22.0)
const SNOWFALL_SHADER := """
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;
uniform sampler2D flake_tex : filter_linear;
uniform vec3 box = vec3(22.0, 14.0, 22.0);
varying float v_fade;
void vertex() {
	vec3 cam = INV_VIEW_MATRIX[3].xyz;
	vec3 rel = MODEL_MATRIX[3].xyz - cam;
	rel = mod(rel + box, 2.0 * box) - box;
	float sc = length(MODEL_MATRIX[0].xyz);
	vec3 world = cam + rel + (INV_VIEW_MATRIX[0].xyz * VERTEX.x + INV_VIEW_MATRIX[1].xyz * VERTEX.y) * sc;
	POSITION = PROJECTION_MATRIX * (VIEW_MATRIX * vec4(world, 1.0));
	vec3 e = abs(rel) / box;
	v_fade = 1.0 - smoothstep(0.75, 1.0, max(e.x, max(e.y, e.z)));
}
void fragment() {
	ALBEDO = vec3(0.97, 0.98, 1.0);
	ALPHA = texture(flake_tex, UV).a * COLOR.a * v_fade;
}
"""

func _make_snowfall() -> GPUParticles3D:
	var p := GPUParticles3D.new()
	p.name = "WinterSnowfall"
	p.local_coords = false
	p.lifetime = 10.0
	p.preprocess = 10.0
	p.fixed_fps = 30
	# Drawn positions are wrapped around the camera (shader), so never cull the system.
	p.visibility_aabb = AABB(Vector3(-5000, -5000, -5000), Vector3(10000, 10000, 10000))
	p.layers = SNOWFALL_LAYER
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	pm.emission_box_extents = Vector3(22.0, 2.0, 22.0)
	pm.direction = Vector3(0.35, -1.0, 0.15)
	pm.spread = 25.0
	pm.gravity = Vector3(0.25, -2.4, 0.1)
	pm.damping_min = 0.6
	pm.damping_max = 1.2
	pm.scale_min = 0.6
	pm.scale_max = 1.4
	p.process_material = pm
	var q := QuadMesh.new()
	q.size = Vector2(0.12, 0.12)
	var g := Gradient.new()
	g.set_color(0, Color(1, 1, 1, 1))
	g.set_color(1, Color(1, 1, 1, 0))
	g.add_point(0.45, Color(1, 1, 1, 0.9))
	var gt := GradientTexture2D.new()
	gt.gradient = g
	gt.fill = GradientTexture2D.FILL_RADIAL
	gt.fill_from = Vector2(0.5, 0.5)
	gt.fill_to = Vector2(0.5, 0.0)
	gt.width = 32
	gt.height = 32
	var sh := Shader.new()
	sh.code = SNOWFALL_SHADER
	var mat := ShaderMaterial.new()
	mat.shader = sh
	mat.set_shader_parameter("flake_tex", gt)
	mat.set_shader_parameter("box", SNOWFALL_BOX)
	q.material = mat
	p.draw_pass_1 = q
	return p


## Per frame: keep the snow volume above the camera.
## Flakes hang in the air while the world is paused and sink slowly in slow motion.
func set_rate(rate: float) -> void:
	if is_instance_valid(_snowfall) and _snowfall.speed_scale != rate:
		_snowfall.speed_scale = rate


func update(delta: float) -> void:
	_update_deep(delta)
	if _snowfall == null or not is_instance_valid(_snowfall) or main.camera == null:
		return
	_snowfall.global_position = main.camera.global_position + Vector3(0.0, 12.0, 0.0)


# ----------------------------------------------------------------------------------- atmosphere

## After the normal daylight / time-of-day lighting: colder light, white ground horizon, haze.
## day: 1 at noon .. ~0.1 at night, so the night sky stays dark.
func apply_atmosphere(env: Environment, sky_mat: ProceduralSkyMaterial, sun: DirectionalLight3D, day: float = 1.0) -> void:
	if not applied:
		return
	var k := clampf(day, 0.0, 1.0)
	if sky_mat != null:
		var snow_ground := Color(0.80, 0.83, 0.88)
		sky_mat.ground_bottom_color = sky_mat.ground_bottom_color.lerp(snow_ground * 0.75, 0.8 * k)
		sky_mat.ground_horizon_color = sky_mat.ground_horizon_color.lerp(snow_ground, 0.7 * k)
		sky_mat.sky_horizon_color = sky_mat.sky_horizon_color.lerp(Color(0.82, 0.85, 0.90), 0.45 * k)
		sky_mat.sky_top_color = sky_mat.sky_top_color.lerp(Color(0.52, 0.60, 0.72), 0.35 * k)
	if sun != null:
		sun.light_color = sun.light_color.lerp(Color(0.92, 0.95, 1.0), 0.6 * k)
		sun.light_energy *= lerpf(1.0, 0.88, k)
	if env != null:
		env.fog_light_color = env.fog_light_color.lerp(Color(0.80, 0.84, 0.90), 0.6 * k)
		env.ambient_light_color = env.ambient_light_color.lerp(Color(0.80, 0.86, 0.95), 0.35 * k)
