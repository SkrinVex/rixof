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
const OBJ_KEY_VERSION := 1

var main: Node
var _noise: Texture2D = null
var _obj_shaders: Dictionary = {}       # variant key -> Shader
var _terrain_shaders: Dictionary = {}   # source Shader instance id -> winter Shader
var _converted: Dictionary = {}         # source material instance id -> winter ShaderMaterial (current map)
var _swaps: Array = []                  # [kind, target, index, original] for restoring
var _hidden_grass: Array = []
var _snowfall: GPUParticles3D = null
var applied := false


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
	float c = up * mix(1.0, 0.55 + 0.40 * big, road) * mix(1.0, 0.55 + 0.25 * fine, foliage);
	return clamp(c * snow_amount, 0.0, 1.0);
}

vec3 snow_albedo(vec3 base, float road, float fine) {
	vec3 s = mix(vec3(0.66, 0.70, 0.76), vec3(0.80, 0.83, 0.88), fine);
	// Rolled road snow: grey, the road showing through a little.
	return mix(s, mix(s * 0.86, base, 0.18), road);
}

// Grey, unsaturated, not-bright ground reads as road / gravel / concrete.
float snow_auto_road(vec3 c) {
	float sat = max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b));
	float lum = dot(c, vec3(0.299, 0.587, 0.114));
	return (1.0 - smoothstep(0.025, 0.07, sat)) * (1.0 - smoothstep(0.30, 0.55, lum));
}
"""

## Appended to the end of the terrain fragment() (ALBEDO already final there).
const TERRAIN_SNOW_BLOCK := """
	{
		vec3 sw_n = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
		vec3 sw_p = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
		float sw_road = snow_auto_road(ALBEDO);
		float sw_fine;
		float sw_c = snow_mask(sw_n, sw_p, sw_road, 0.0, sw_fine);
		ALBEDO = mix(ALBEDO, snow_albedo(ALBEDO, sw_road, sw_fine), sw_c);
		ROUGHNESS = mix(ROUGHNESS, 0.62, sw_c);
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
	code = code.substr(0, line_end + 1) + SNOW_GLSL + code.substr(line_end + 1)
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
	code += SNOW_GLSL
	code += """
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
	float road = snow_road_auto ? snow_auto_road(c.rgb) : snow_road;
	float fine;
	float cov = snow_mask(wn, wp, road, snow_foliage, fine);
	ALBEDO = mix(c.rgb, snow_albedo(c.rgb, road, fine), cov);
	ROUGHNESS = mix(roughness, 0.62, cov);
	METALLIC = metallic * (1.0 - cov);
	SPECULAR = mix(specular, 0.35, cov);
}
"""
	var sh := Shader.new()
	sh.code = code
	_obj_shaders[key] = sh
	return sh


# ------------------------------------------------------------------------------------- materials

const ROAD_WORDS := ["road", "asphalt", "tarmac", "street", "pavement", "parking", "sidewalk", "concrete", "runway", "highway"]
const SKIP_WORDS := ["glass", "window", "water", "ice", "mud", "agua", "vidrio", "ventana", "cristal", "light", "lamp", "neon", "sky"]

func _eligible(mat: Material) -> bool:
	if not (mat is BaseMaterial3D):
		return false
	var b := mat as BaseMaterial3D
	if b.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED and b.transparency != BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR:
		return false
	if b.shading_mode != BaseMaterial3D.SHADING_MODE_PER_PIXEL or b.blend_mode != BaseMaterial3D.BLEND_MODE_MIX:
		return false
	if b.emission_enabled or b.normal_enabled or b.albedo_color.a < 0.99 or b.roughness < 0.30:
		return false
	if b.has_meta("uv_scroll"):
		return false
	var nm := str(b.get_meta("ror_name", "")).to_lower()
	for w in SKIP_WORDS:
		if nm.find(w) != -1:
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
	sm.set_shader_parameter("snow_road_auto", src.vertex_color_use_as_albedo and src.albedo_texture == null)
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
	if _snowfall.amount != amount:
		_snowfall.amount = amount
	var pm := _snowfall.process_material as ParticleProcessMaterial
	pm.initial_velocity_min = 0.2 if level == 1 else 0.6
	pm.initial_velocity_max = 0.8 if level == 1 else 2.4
	_snowfall.emitting = true


func _make_snowfall() -> GPUParticles3D:
	var p := GPUParticles3D.new()
	p.name = "WinterSnowfall"
	p.local_coords = false
	p.lifetime = 10.0
	p.preprocess = 10.0
	p.fixed_fps = 30
	p.visibility_aabb = AABB(Vector3(-60, -60, -60), Vector3(120, 120, 120))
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
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.albedo_color = Color(0.97, 0.98, 1.0, 1.0)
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
	mat.albedo_texture = gt
	mat.disable_receive_shadows = true
	q.material = mat
	p.draw_pass_1 = q
	return p


## Per frame: keep the snow volume above the camera.
func update(_delta: float) -> void:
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
