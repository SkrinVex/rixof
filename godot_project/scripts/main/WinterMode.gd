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
## - Grass is hidden (it would be under the snow); the atmosphere gets colder light, a white ground horizon and a little
##   more haze. What falls from the sky is Weather.gd's.
## - Rain uses the same way in: set_wet() gives the ground shaders that get dark and glossy, hold puddles, and freeze over in
##   winter. How wet, how icy: global uniform weather_ground, and the noise says where (GroundWeather in Collisions.h).
## Everything is reversible: originals are kept and restored when winter is switched off.

const OBJ_KEY_VERSION := 5

var main: Node
var _noise: Texture2D = null
var _obj_shaders: Dictionary = {}       # variant key -> Shader
var _terrain_shaders: Dictionary = {}   # source Shader instance id -> winter Shader
var _converted: Dictionary = {}         # source material instance id -> winter ShaderMaterial (current map)
var _swaps: Array = []                  # [kind, target, index, original] for restoring
var _hidden_grass: Array = []
var applied := false
var wet_on := false                     # the ground shaders know rain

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
	// Skip all 3 triplanar fetches + fwidth on non-foliage (terrain, roads, buildings, cars)!
	if (foliage > 0.001) {
		vec3 cp = wp * 0.32;
		float clump = (texture(snow_noise, cp.xz).r + texture(snow_noise, cp.xy + vec2(0.31, 0.17)).r
			+ texture(snow_noise, cp.zy + vec2(0.63, 0.41)).r) * (1.0 / 3.0);
		float clump_cov = smoothstep(0.50, 0.58, clump + abs(wn.y) * 0.08);
		float far_f = smoothstep(0.12, 0.45, length(fwidth(cp)));
		clump_cov = mix(clump_cov, 0.38, far_f);
		up = mix(up, max(up * 0.8, clump_cov), foliage);
	}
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

// A road by its name may still be a dirt track, with the grass beside it in the same picture. What the ground is there,
// from the picture seen through half-closed eyes. x: 0 = asphalt, concrete, gravel .. 1 = soil; y: grass; z: the wheels' ruts.
float road_colour(vec3 c) {
	float mx = max(c.r, max(c.g, c.b));
	return (mx - min(c.r, min(c.g, c.b))) / max(mx, 0.02);
}

vec3 road_kind(vec3 near, vec3 wide, bool srgb) {
	if (srgb) {                        // the Compatibility renderer works with the colours as they are in the file
		near *= near * (near * 0.32 + 0.68);
		wide *= wide * (wide * 0.32 + 0.68);
	}
	float soft = smoothstep(0.40, 0.52, 0.5 * (road_colour(near) + road_colour(wide)));
	float green = soft * smoothstep(0.75, 0.85, near.g / max(near.r, 0.01));
	float rut = smoothstep(0.92, 0.66, dot(near, vec3(0.299, 0.587, 0.114)) / max(dot(wide, vec3(0.299, 0.587, 0.114)), 0.01));
	return vec3(soft, green, rut);
}
"""

## Water and ice on the ground.
const WET_GLSL := """
global uniform vec4 weather_ground;     // wet, puddles, ice, rain that falls
global uniform vec4 weather_low;        // what a puddle mirrors at the horizon; w: 1 = the renderer mirrors no sky itself
global uniform vec4 weather_top;
global uniform float world_clock;

// The same patches as GroundWeather::patch() in the physics.
float wet_patch(vec2 xz, float amount) {
	float edge = 0.86 - 0.42 * amount;
	return amount > 0.0 ? smoothstep(edge, edge + 0.07, texture(snow_noise, xz * 0.019).r) : 0.0;
}

float wet_luck(vec2 c) {
	return fract(52.9829189 * fract(dot(mod(c, 289.0), vec2(0.06711056, 0.00583715))));
}

// Rings of the drops that fall into it: a slope.
vec2 wet_rings(vec2 xz, float rain) {
	vec2 sum = vec2(0.0);
	for (int i = 0; i < 2; i++) {
		vec2 q = xz * (3.1 + 1.7 * float(i)) + vec2(17.3, 5.1) * float(i);
		vec2 c = floor(q);
		float l = wet_luck(c + float(i) * 31.0);
		float beat = world_clock * (1.3 + 0.4 * l) + l * 9.0;
		float t = fract(beat);
		vec2 mid = c + 0.3 + 0.4 * vec2(wet_luck(c + floor(beat)), wet_luck(c.yx + floor(beat) + 7.0));
		vec2 d = q - mid;
		float r = length(d);
		float off = r - t * 0.42;
		float on = step(wet_luck(c + 3.0 + floor(beat)), rain * 1.1);
		sum += d / max(r, 0.02) * sin(off * 55.0) * smoothstep(0.13, 0.0, abs(off)) * (1.0 - t) * on;
	}
	return sum;
}

vec3 wet_sky(vec3 n, vec3 eye, float rough) {
	if (weather_low.w <= 0.001) {
		return vec3(0.0);
	}
	vec3 to = reflect(-eye, n);
	float om = 1.0 - clamp(dot(n, eye), 0.0, 1.0);
	float om2 = om * om;
	float f = 0.02 + 0.98 * (om2 * om2 * om);
	return mix(weather_low.rgb, weather_top.rgb, sqrt(clamp(to.y, 0.0, 1.0))) * f * (1.0 - 0.7 * rough) * weather_low.w;
}

// Asphalt, concrete and stone are grey, light or dark; soil, sand and grass have a colour.
float wet_hard(vec3 c) {
	float mx = max(c.r, max(c.g, c.b));
	return 1.0 - smoothstep(0.14, 0.30, (mx - min(c.r, min(c.g, c.b))) / max(mx, 0.02));
}

// The puddles of a dirt road: in the ruts, few and small beside them, none in the grass.
float wet_ruts(vec2 xz, float amount, vec3 kind) {
	float edge = 0.86 - 0.42 * amount;
	float fine = texture(snow_noise, xz * 0.16 + vec2(0.21, 0.67)).r;
	float level = texture(snow_noise, xz * 0.019).r + (fine - 0.5) * 0.30 + mix(-0.15, 0.10, kind.z) - 0.6 * kind.y;
	return amount > 0.0 ? smoothstep(edge, edge + 0.05, level) : 0.0;
}

// hard: 1 = asphalt, concrete, stone. They shine and hold puddles; soil and grass only get darker.
// murk: the colour of the brown water on a dirt road, and how much of it stands here; -1 = not such a road.
void wet_look(vec3 cam, vec3 wp, float hard, vec4 murk, inout vec3 n, inout vec3 albedo, inout float rough, inout float spec, out vec3 glow) {
	if (weather_ground.x <= 0.001 && weather_ground.y <= 0.001 && murk.a <= 0.0) {
		glow = vec3(0.0);
		return;
	}
	float up = smoothstep(0.15, 0.75, n.y);
	float wet = weather_ground.x * mix(0.45, 1.0, up);
	float flat_f = smoothstep(0.90, 0.97, n.y);
	float p_in = (murk.a < -0.5 && weather_ground.y > 0.001 && flat_f > 0.001) ? wet_patch(wp.xz, weather_ground.y) * mix(0.12, 1.0, hard) : 0.0;
	float pool = max(p_in, murk.a) * flat_f;
	vec3 to_cam = cam - wp;
	float dist = length(to_cam);
	vec3 eye = to_cam / max(dist, 0.001);
	albedo *= mix(1.0, mix(0.68, 0.64, hard), wet);
	rough = mix(rough, mix(0.80, 0.34, hard), wet);
	spec = mix(spec, mix(0.20, 0.50, hard), wet);
	albedo = mix(albedo * mix(1.0, 0.62, pool), murk.rgb, max(murk.a, 0.0) * flat_f * 0.8);
	rough = mix(rough, 0.05, pool);
	spec = mix(spec, 0.5, pool);
	n = normalize(mix(n, vec3(0.0, 1.0, 0.0), pool * 0.9));
	if (weather_ground.w > 0.0 && pool > 0.05 && dist < 14.0) {
		vec2 s = wet_rings(wp.xz, weather_ground.w) * pool * (1.0 - smoothstep(3.0, 14.0, dist)) * 0.16;
		n = normalize(n + vec3(s.x, 0.0, s.y));
	}
	float sky_w = max(pool, wet * hard * 0.45);
	glow = (sky_w > 0.001) ? wet_sky(n, eye, rough) * sky_w : vec3(0.0);
}

// Rain that froze: a clear dark sheet over the road, a shining crust on the snow beside it.
void ice_look(vec3 cam, vec3 wp, float road, vec3 bare, inout vec3 n, inout vec3 albedo, inout float rough, inout float spec, out vec3 glow) {
	if (weather_ground.z <= 0.001) {
		glow = vec3(0.0);
		return;
	}
	float ice = wet_patch(wp.xz, weather_ground.z) * max(smoothstep(0.90, 0.97, n.y), 0.35 * step(0.5, n.y));
	if (ice <= 0.001) {
		glow = vec3(0.0);
		return;
	}
	vec3 eye = normalize(cam - wp);
	float fine = texture(snow_noise, wp.xz * 0.21 + vec2(0.11, 0.53)).r;
	float veins = smoothstep(0.035, 0.0, abs(texture(snow_noise, wp.xz * 0.09).r - 0.5)) * 0.35;
	vec3 sheet = mix(bare * 0.55 + vec3(0.035, 0.055, 0.075), vec3(0.42, 0.50, 0.58), 0.20 + 0.35 * fine * fine + veins);
	albedo = mix(albedo, mix(albedo * vec3(0.88, 0.93, 0.98), sheet, road), ice);
	rough = mix(rough, mix(0.30, 0.09, road), ice);
	spec = mix(spec, 0.5, ice);
	n = normalize(mix(n, vec3(0.0, 1.0, 0.0), ice * road * 0.8));
	glow = wet_sky(n, eye, rough) * ice * mix(0.4, 1.0, road);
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
		vec3 sw_bare = ALBEDO;
		float sw_road = snow_auto_road(ALBEDO) * (1.0 - sw_deep);
		float sw_fine;
		float sw_c = max(snow_mask(sw_n, sw_p, sw_road, 0.0, sw_fine), sw_deep);
		ALBEDO = mix(ALBEDO, snow_albedo(ALBEDO, sw_road, sw_fine), sw_c);
		ROUGHNESS = mix(ROUGHNESS, mix(0.62, 0.92, sw_road), sw_c);
%s	}
"""

const TERRAIN_ICE_BLOCK := """
		vec3 ic_n = sw_n;
		vec3 ic_glow;
		ice_look(CAMERA_POSITION_WORLD, sw_p, sw_road, sw_bare, ic_n, ALBEDO, ROUGHNESS, SPECULAR, ic_glow);
		NORMAL = normalize((VIEW_MATRIX * vec4(ic_n, 0.0)).xyz);
		EMISSION += ic_glow;
"""

const TERRAIN_WET_BLOCK := """
	{
		vec3 wt_n = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
		vec3 wt_glow;
		wet_look(CAMERA_POSITION_WORLD, (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz, wet_hard(ALBEDO), vec4(-1.0), wt_n, ALBEDO, ROUGHNESS, SPECULAR, wt_glow);
		NORMAL = normalize((VIEW_MATRIX * vec4(wt_n, 0.0)).xyz);
		EMISSION += wt_glow;
	}
"""


## Copy of a terrain shader for the season and the weather: uniforms after the render_mode line, the block at the end of
## fragment() (the last function in the terrain shaders).
func _ground_shader(src: Shader) -> Shader:
	var key := "%d|%s|%s" % [src.get_instance_id(), applied, wet_on]
	if _terrain_shaders.has(key):
		return _terrain_shaders[key]
	var code := src.code
	if wet_on:
		code = code.replace("specular_disabled, ", "")
	var rm := code.find("render_mode")
	var line_end := code.find("\n", rm if rm >= 0 else code.find("shader_type"))
	code = code.substr(0, line_end + 1) + SNOW_GLSL + (SNOW_DEEP_GLSL if applied else "") + (WET_GLSL if wet_on else "") + code.substr(line_end + 1)
	if applied:
		var vtx := code.find("void vertex()")
		var vtx_open := code.find("{", vtx) if vtx >= 0 else -1
		if vtx_open < 0:
			return src
		code = code.substr(0, vtx_open + 1) + TERRAIN_SNOW_VERTEX + code.substr(vtx_open + 1)
	var frag := code.find("void fragment()")
	var close := code.rfind("}")
	if frag < 0 or close < frag:
		return src
	code = code.substr(0, close) + (TERRAIN_SNOW_BLOCK % (TERRAIN_ICE_BLOCK if wet_on else "") if applied else TERRAIN_WET_BLOCK) + code.substr(close)
	var sh := Shader.new()
	sh.code = code
	_terrain_shaders[key] = sh
	return sh


## A picture on the ground is as far away as the ground: this much closer to the eye it wins at any distance.
const DECAL_VERTEX := """
	vec4 view = MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
	POSITION = PROJECTION_MATRIX * vec4(view.xyz * 0.997, 1.0);
"""


## StandardMaterial3D look (the subset the map importer produces) + snow.
func _object_shader(std: BaseMaterial3D) -> Shader:
	var decal := std.has_meta("ground_decal")
	var modes := PackedStringArray(["depth_draw_never" if decal else "depth_draw_opaque"])
	modes.append("cull_disabled" if std.cull_mode == BaseMaterial3D.CULL_DISABLED else ("cull_front" if std.cull_mode == BaseMaterial3D.CULL_FRONT else "cull_back"))
	if std.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED:
		modes.append("unshaded")
	if std.diffuse_mode == BaseMaterial3D.DIFFUSE_LAMBERT:
		modes.append("diffuse_lambert")
	if std.specular_mode == BaseMaterial3D.SPECULAR_DISABLED and not wet_on:
		modes.append("specular_disabled")
	var scissor := std.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	var aniso := std.texture_filter == BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	var key := "%s|%s|%s|%s|%s|%s|%d" % [",".join(modes), scissor, decal, aniso, applied, wet_on, OBJ_KEY_VERSION]
	if _obj_shaders.has(key):
		return _obj_shaders[key]
	var filt := "filter_linear_mipmap_anisotropic" if aniso else "filter_linear_mipmap"
	var code := "shader_type spatial;\nrender_mode %s;\n" % ", ".join(modes)
	code += SNOW_GLSL + SNOW_DEEP_GLSL + (WET_GLSL if wet_on else "")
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
uniform float road_lod = 0.0;            // mipmap of a road's picture that is 32 texels wide

void vertex() {
	UV = UV * uv1_scale.xy + uv1_offset.xy;
	v_snow_depth = 0.0;
	if (snow_displace) {
		float sd;
		VERTEX.y += snow_ground_offset((MODEL_MATRIX * vec4(VERTEX, 1.0)).xz, sd);
		v_snow_depth = sd;
	}
%s}

void fragment() {
	vec4 c = albedo;
	if (has_albedo_tex) {
		c *= texture(albedo_tex, UV);
	}
	if (use_vcol) {
		vec4 vc = COLOR;
		if (vcol_srgb && !OUTPUT_IS_SRGB) {
			vc.rgb = mix(pow((vc.rgb + vec3(0.055)) * (1.0 / 1.055), vec3(2.4)), vc.rgb * (1.0 / 12.92), lessThan(vc.rgb, vec3(0.04045)));
		}
		c *= vc;
	}
	if (has_ao) {
		c.rgb *= texture(ao_tex, UV2).rgb;
	}
""" % [filt, DECAL_VERTEX if decal else ""]
	if scissor:
		code += "\tALPHA = c.a;\n\tALPHA_SCISSOR_THRESHOLD = alpha_scissor;\n"
	elif decal:
		code += "\tALPHA = c.a;\n"
	code += """
	vec3 wn = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
	vec3 wp = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 look = c.rgb;
	float rgh = roughness;
	float spc = specular;
	METALLIC = metallic;
	vec3 kind = vec3(0.0);
	vec3 wide = c.rgb;
	if (snow_road > 0.0 && has_albedo_tex) {
		vec2 q = fract(UV);
		wide = textureLod(albedo_tex, clamp(q, vec2(0.09), vec2(0.91)), road_lod + 2.5).rgb;
		kind = road_kind(textureLod(albedo_tex, clamp(q, vec2(0.016), vec2(0.984)), road_lod).rgb, wide, OUTPUT_IS_SRGB);
	}
"""
	if applied:
		code += """
	float deep = smoothstep(0.015, 0.06, v_snow_depth);
	float road = (snow_road_auto ? snow_auto_road(c.rgb) : snow_road * (1.0 - kind.y)) * (1.0 - deep);
	float fine;
	float cov = max(snow_mask(wn, wp, road, snow_foliage, fine), deep);
	look = mix(c.rgb, snow_albedo(c.rgb, road, fine), cov);
	rgh = mix(roughness, mix(0.62, 0.92, road), cov);
	METALLIC = metallic * (1.0 - cov);
	spc = mix(specular, mix(0.35, 0.15, road), cov);
"""
	if wet_on:
		code += "\tvec3 glow;\n"
		if applied:
			code += "\tice_look(CAMERA_POSITION_WORLD, wp, road, c.rgb, wn, look, rgh, spc, glow);\n"
		else:
			code += "\tfloat hard = mix(max(snow_road, wet_hard(c.rgb)), 0.22 * (1.0 - kind.y), kind.x);\n"
			code += "\tfloat ruts = kind.x > 0.5 ? wet_ruts(wp.xz, weather_ground.y, kind) : -1.0;\n"
			code += "\twet_look(CAMERA_POSITION_WORLD, wp, hard * (1.0 - snow_foliage), vec4(wide * albedo.rgb, ruts), wn, look, rgh, spc, glow);\n"
		code += "\tif (snow_foliage < 0.5) {\n\t\tNORMAL = normalize((VIEW_MATRIX * vec4(wn, 0.0)).xyz);\n\t\tEMISSION = glow;\n\t}\n"
	code += "\tALBEDO = look;\n\tROUGHNESS = rgh;\n\tSPECULAR = spc;\n}\n"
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
	if b.has_meta("ground_decal"):
		return true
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


func _wanted(mat: Material, only_decals: bool) -> bool:
	return mat.has_meta("ground_decal") if only_decals else _eligible(mat)


func _winter_material(src: BaseMaterial3D) -> ShaderMaterial:
	var key := src.get_instance_id()
	if _converted.has(key):
		return _converted[key]
	var sm := ShaderMaterial.new()
	sm.shader = _object_shader(src)
	sm.render_priority = src.render_priority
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
	if road > 0.0 and src.albedo_texture != null:
		sm.set_shader_parameter("road_lod", maxf(0.0, log(maxf(src.albedo_texture.get_width(), 1.0)) / log(2.0) - 5.0))
	# Untextured vertex-colour ground (proving ground, flat maps): pick roads from the colour.
	sm.set_shader_parameter("snow_road_auto", src.vertex_color_use_as_albedo and src.albedo_texture == null and not src.has_meta("flat_batch") and not src.has_meta("baked_light"))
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
	if not (applied or wet_on) or base == null:
		return base
	_set_snow_params(sm)
	return _ground_shader(base)


# ----------------------------------------------------------------------------------- apply/undo

## Switch the current map into / out of winter. Safe to call repeatedly (and on every map load).
func apply(on: bool) -> void:
	if main.sim_node != null and main.sim_node.has_method("set_winter_mode"):
		main.sim_node.set_winter_mode(on)
	_restore()
	applied = on
	_converted.clear()
	_apply_materials(not (on or wet_on))
	if on:
		_hide_grass()
	_refresh_terrain_shaders()
	refresh_deep()
	main._reapply_current_atmosphere()


## Ground that can get wet or freeze over; costs a little, so only while there is a reason (Weather.gd).
func set_wet(on: bool) -> void:
	if wet_on == on:
		return
	wet_on = on
	if main.terrain_objects_root != null or main.terrain_mesh_inst != null:
		apply(applied)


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


## Pictures on the ground have their shader in dry summer too.
func _apply_materials(only_decals: bool) -> void:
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
		if gi.material_override != null and _wanted(gi.material_override, only_decals):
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
				if m != null and _wanted(m, only_decals):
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
	if (weather_ground.z > 0.0) {
		vec3 n = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
		vec3 glow;
		ice_look(CAMERA_POSITION_WORLD, v_wp, 0.0, s, n, ALBEDO, ROUGHNESS, SPECULAR, glow);
		EMISSION = glow;
	}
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
	sh.code = "shader_type spatial;\nrender_mode diffuse_lambert;\n" + SNOW_GLSL + WET_GLSL + SURFACE_SHADER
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


func update(delta: float) -> void:
	_update_deep(delta)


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
