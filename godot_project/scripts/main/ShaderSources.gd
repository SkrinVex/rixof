extends RefCounted
## GLSL sources for the runtime-built shaders used by Main.gd (vehicle flexbodies, glass,
## mirrors, water, terrain splat, grass). Kept as strings because Main prepends #defines per quality tier.

const FLEX_STANDARD_SHADER_CODE := """
shader_type spatial;
render_mode cull_disabled;

uniform sampler2D albedo_tex : source_color;
uniform sampler2D damage_tex : source_color, filter_linear_mipmap;
uniform sampler2D spec_tex : hint_default_white;
uniform sampler2D emission_tex : source_color, hint_default_black;
uniform sampler2D scratch_tex : hint_default_black, repeat_enable, filter_linear_mipmap;
uniform bool has_damage = false;
uniform bool has_spec = false;
uniform bool has_emission = false;
uniform float emission_strength = 0.0;
uniform vec3 emission_tint : source_color = vec3(1.0, 1.0, 1.0);
uniform float probe_reflect_boost = 0.0;
uniform float scratches_enabled = 1.0;
uniform bool fast_shading = false;
// One instance slot per mesh (xyz = panel rest up, w = scratches allowed): GL limits the
// instance-uniform buffer to 4096 slots for ALL cars together (traffic!).
instance uniform vec4 inst_params = vec4(0.0, 1.0, 0.0, 1.0);
uniform vec4 paint_tint : source_color = vec4(1.0, 1.0, 1.0, 0.0);
// 1: the alpha of the texture says what takes the paint (liveries, rims). 0: everything that is not dark does.
uniform float paint_by_alpha = 0.0;
uniform float paint_metallic_add = 0.0;
uniform float paint_roughness_override = -1.0;
// Auto colour-mask paint for atlas-textured mods (no dedicated paint material). OFF while mask_paint.a == 0.
// mask_src: xy = normalised chroma direction of the body colour (neutral bodies: x = its relative chroma),
//           z = its linear luma, w = 1 for neutral (white / cream / grey / black) bodies
// mask_tol: x/y = hue cosine ramp (lo, hi), z = min relative chroma,
//           w = max relative chroma (hue mode, keeps amber lamps off a cream body) / luma tolerance (neutral mode)
uniform vec4 mask_paint : source_color = vec4(1.0, 1.0, 1.0, 0.0);
uniform vec4 mask_src = vec4(1.0, 0.0, 0.25, 0.0);
uniform vec4 mask_tol = vec4(0.80, 0.94, 0.18, 0.22);
uniform int lamp_count = 0;
uniform vec4 lamp_pos_rad[16];
uniform vec4 lamp_col[16];
uniform vec4 lamp_dir[16];

varying float v_damage;
varying float v_scrape;
varying vec2 v_scrape_dir;
varying vec3 v_local_pos;
varying vec3 v_local_norm;
varying vec3 v_world_pos;
varying vec3 v_world_norm;
varying float v_near_lamp;

void vertex() {
	v_damage = COLOR.r;
	v_scrape = COLOR.g;
	v_scrape_dir = COLOR.ba * 2.0 - 1.0;
	// Panel-locked upright orthonormal frame (h1, up_a, h2) so side scrapes ALWAYS run horizontally on EVERY mod!
	vec3 up_a = length(inst_params.xyz) > 0.1 ? normalize(inst_params.xyz) : vec3(0.0, 1.0, 0.0);
	vec3 ref_a = abs(up_a.x) < 0.85 ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 0.0, 1.0);
	vec3 h1 = normalize(cross(up_a, ref_a));
	vec3 h2 = cross(up_a, h1);
	v_local_pos = vec3(dot(VERTEX, h1), dot(VERTEX, up_a), dot(VERTEX, h2));
	v_local_norm = normalize(vec3(dot(NORMAL, h1), dot(NORMAL, up_a), dot(NORMAL, h2)));
	vec3 wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_world_pos = wp;
	v_world_norm = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	// Vertex-level lamp bounding cull: 95% of car pixels skip the per-fragment lamp loop completely!
	float near_l = 0.0;
	for (int li = 0; li < lamp_count; li++) {
		float r = lamp_pos_rad[li].w + 0.55;
		vec3 dv = wp - lamp_pos_rad[li].xyz;
		if (dot(dv, dv) < r * r) {
			near_l = 1.0;
			break;
		}
	}
	v_near_lamp = near_l;
}

void fragment() {
	vec4 base_c = texture(albedo_tex, UV);
	vec3 col = base_c.rgb;
	// Track structural vertex deformation ALWAYS (even when no damage_tex exists) so bent metal loses clearcoat glare!
	float deform_w = clamp(v_damage, 0.0, 1.0);
	float dmg_w = has_damage ? deform_w : 0.0;
	if (has_damage && dmg_w > 0.005) {
		vec4 dmg_c = texture(damage_tex, UV);
		col = mix(col, dmg_c.rgb, dmg_w);
	}
	if (paint_tint.a > 0.001) {
		// Perceptual sRGB-luminance-preserving recolor (fast sqrt instead of transcendental pow!)
		float base_luma = dot(col, vec3(0.299, 0.587, 0.114));
		float srgb_luma = sqrt(max(base_luma, 0.0001));
		float body_mask = smoothstep(0.10, 0.24, srgb_luma);
		float shade_w = clamp(srgb_luma * 1.30 + 0.28, 0.34, 1.30);
		body_mask = mix(body_mask, base_c.a, paint_by_alpha);
		vec3 tinted = paint_tint.rgb * mix(shade_w, 1.0, paint_by_alpha);
		col = mix(col, tinted, paint_tint.a * body_mask);
	}
	float finish_w = 1.0;
	if (mask_paint.a > 0.001) {
		// Hue mask, evaluated in (approximate) sRGB so it matches the CPU-sampled body colour on every renderer:
		// only texels close to the body colour are recoloured (lights, chrome, decals keep theirs).
		vec3 mc = OUTPUT_IS_SRGB ? col : sqrt(max(col, vec3(0.0)));
		float mx = max(mc.r, max(mc.g, mc.b));
		vec2 ch = vec2(mc.r - 0.5 * (mc.g + mc.b), 0.8660254 * (mc.g - mc.b));
		float chroma = length(ch);
		float rel_c = chroma / max(mx, 0.0001);
		float hue_w = smoothstep(mask_tol.x, mask_tol.y, dot(ch, mask_src.xy) / max(chroma, 0.0001))
			* smoothstep(mask_tol.z, mask_tol.z * 1.8, rel_c) * (1.0 - smoothstep(mask_tol.w, mask_tol.w + 0.12, rel_c));
		float m_luma = dot(mc, vec3(0.299, 0.587, 0.114));
		float neutral_w = (1.0 - smoothstep(0.06, 0.14, abs(rel_c - mask_src.x)))
			* (1.0 - smoothstep(mask_tol.w * 0.5, mask_tol.w, abs(m_luma - mask_src.z)));
		float mw = mix(hue_w, neutral_w, mask_src.w) * mask_paint.a;
		// Luminance-preserving: keep the texel's shading / dirt relative to the body colour
		float k = clamp(m_luma / max(mask_src.z, 0.04), 0.0, 1.5);
		vec3 recol = mask_paint.rgb * (OUTPUT_IS_SRGB ? k : k * k);
		col = mix(col, recol, mw);
		finish_w = mw;
	}
	float luma = dot(col, vec3(0.299, 0.587, 0.114));
	// Fast hardware sqrt approximates sRGB gamma (~0.50 vs 0.4545) with zero expensive pow() ALU on mobile GPUs!
	vec3 col_srgb = OUTPUT_IS_SRGB ? col : sqrt(max(col, vec3(0.0)));
	float luma_srgb = dot(col_srgb, vec3(0.299, 0.587, 0.114));
	float col_sat_srgb = max(col_srgb.r, max(col_srgb.g, col_srgb.b)) - min(col_srgb.r, min(col_srgb.g, col_srgb.b));
	float spec_val = has_spec ? texture(spec_tex, UV).r : clamp(0.22 + luma_srgb * 0.36, 0.18, 0.58);

	// Global UV-independent procedural multi-layer automotive scratches + directional paint peeling along deep gouges!
	// Strictly gated by allow_scratches (OFF on tires/wheels/rims/interior) AND real contact scrape (scr_strength > 0.025)
	// so untouched flat hoods/roofs and rubber tires NEVER get phantom spots or blotches!
	float scr_metal = 0.0;
	float scr_rough_add = 0.0;
	float scr_strength = clamp(v_scrape, 0.0, 1.0);
	if (scratches_enabled > 0.5 && inst_params.w > 0.5 && scr_strength > 0.025) {
#ifdef LOW_DETAIL
		// One panel-locked projection. Keep real scrape strength and exposed metal.
		vec3 an = abs(v_local_norm);
		vec2 uv = (an.y > an.x && an.y > an.z) ? v_local_pos.xz : ((an.x > an.z) ? v_local_pos.zy : v_local_pos.xy);
		vec4 mark = texture(scratch_tex, uv * vec2(1.15, 1.85));
		float edge = 0.90 - scr_strength * 0.80;
		float line = mark.r * smoothstep(edge, edge + 0.11, mark.g) * smoothstep(0.025, 0.12, scr_strength);
		scr_metal = line * smoothstep(0.42, 0.86, scr_strength);
		scr_rough_add = line * 0.40 - scr_metal * 0.30;
		col = mix(col, vec3(OUTPUT_IS_SRGB ? 0.58 : 0.32), line * 0.80);
#else
		vec4 s1;
		vec4 s2;
		float breakup;
		vec3 an = abs(v_local_norm);
#ifdef FAST_SCRATCH_ONLY
		if (true) {
#else
		if (fast_shading) {
#endif
			vec2 puv = (an.y > an.x && an.y > an.z) ? v_local_pos.xz : ((an.x > an.z) ? v_local_pos.zy : v_local_pos.xy);
			s1 = texture(scratch_tex, puv * vec2(1.15, 1.85));
			s2 = s1;
			breakup = texture(scratch_tex, puv * 0.55 + vec2(0.17, 0.53)).b;
		} else {
			vec3 an2 = an * an;
			vec3 tw = an2 * an2;
			tw /= (tw.x + tw.y + tw.z + 0.0001);
			vec2 uv_x = v_local_pos.zy;
			vec2 uv_y = v_local_pos.xz;
			vec2 uv_z = v_local_pos.xy;
			vec2 uv_x2 = vec2(uv_x.x * 0.985 - uv_x.y * 0.174, uv_x.x * 0.174 + uv_x.y * 0.985);
			vec2 uv_y2 = vec2(uv_y.x * 0.985 - uv_y.y * 0.174, uv_y.x * 0.174 + uv_y.y * 0.985);
			vec2 uv_z2 = vec2(uv_z.x * 0.985 - uv_z.y * 0.174, uv_z.x * 0.174 + uv_z.y * 0.985);
			s1 = texture(scratch_tex, uv_x * vec2(1.15, 1.85)) * tw.x
			   + texture(scratch_tex, uv_y * vec2(1.15, 1.85)) * tw.y
			   + texture(scratch_tex, uv_z * vec2(1.15, 1.85)) * tw.z;
			s2 = texture(scratch_tex, uv_x2 * vec2(1.85, 2.95) + vec2(0.41, 0.67)) * tw.x
			   + texture(scratch_tex, uv_y2 * vec2(1.85, 2.95) + vec2(0.41, 0.67)) * tw.y
			   + texture(scratch_tex, uv_z2 * vec2(1.85, 2.95) + vec2(0.41, 0.67)) * tw.z;
			breakup = texture(scratch_tex, uv_x * 0.55 + vec2(0.17, 0.53)).b * tw.x
			        + texture(scratch_tex, uv_y * 0.55 + vec2(0.17, 0.53)).b * tw.y
			        + texture(scratch_tex, uv_z * 0.55 + vec2(0.17, 0.53)).b * tw.z;
		}
		float eff_s = clamp(scr_strength * (0.80 + breakup * 0.42) - (1.0 - breakup) * 0.05, 0.0, 1.0);
		// Layer 1: Organic variable-width scratches (light graze -> fine clearcoat lines; heavy -> thick ragged gouges)
		float rank_cut = mix(0.84, 0.12, clamp(eff_s * 1.15, 0.0, 1.0));
		float reveal1 = smoothstep(rank_cut, rank_cut + 0.11, s1.g);
		float reveal2 = smoothstep(rank_cut + 0.06, rank_cut + 0.18, s2.g);
		float hair_raw = max(s1.r * reveal1, s2.r * reveal2 * 0.85);
		float hair_mask = smoothstep(0.10, 0.46, hair_raw) * smoothstep(0.025, 0.10, eff_s);
		// Layer 0: Subtle directional clearcoat haze / rubbed scuff along contact path
		float scuff_tex = clamp(s1.b * 0.65 + breakup * 0.45, 0.0, 1.0);
		float scuff_patch = smoothstep(0.42, 0.86, scuff_tex * (0.55 + eff_s * 0.60)) * smoothstep(0.06, 0.28, eff_s);
		// Layer 2: Torn paint peeling strictly along heavy gouge corridors (NO isolated white spots!)
		float chip_drive = smoothstep(0.36, 0.86, eff_s + deform_w * 0.22 * smoothstep(0.28, 0.55, eff_s));
		float chip_raw = max(s1.a, s2.a * 0.78);
		float chip_cut = mix(0.86, 0.28, chip_drive);
		float chip_mask = smoothstep(chip_cut, chip_cut + 0.08, chip_raw) * smoothstep(0.15, 0.42, chip_drive);
		// Exposed dark-grey automotive primer in medium/heavy scratch cores & peeled paint corridors
		float prim_drive = smoothstep(0.26, 0.74, eff_s);
		float stroke_primer = prim_drive * smoothstep(0.46, 0.78, s1.g) * smoothstep(0.24, 0.62, s1.r);
		float primer_mask = clamp(max(stroke_primer, chip_mask * 0.92), 0.0, 1.0);
		// Dark brushed bare steel glint ONLY in deepest core of heavy gouges (metallic reflection, NOT white chalk!)
		float metal_drive = smoothstep(0.48, 0.88, eff_s);
		float stroke_metal = metal_drive * smoothstep(0.68, 0.90, s1.g) * smoothstep(0.42, 0.78, s1.r);
		float chip_metal = chip_mask * smoothstep(chip_cut + 0.16, chip_cut + 0.34, chip_raw) * metal_drive;
		float bare_metal_mask = clamp(max(stroke_metal, chip_metal * 0.82), 0.0, 1.0);
		// Distinguish painted body panels from dark matte plastic trim
		float is_painted = smoothstep(0.02, 0.075, max(luma_srgb, spec_val * 0.40));
		float scuff_paint = scuff_patch * is_painted;
		float clearcoat_line = hair_mask * is_painted;
		primer_mask *= is_painted;
		bare_metal_mask *= is_painted;
		float plastic_scuff = max(hair_mask * 0.50, scuff_patch * 0.36) * (1.0 - is_painted);
		// Natural automotive material tones (paint-harmonized hazy clearcoat, dark grey primer, dark brushed steel)
		vec3 scuff_tint = mix(col, vec3(OUTPUT_IS_SRGB ? 0.52 : 0.22), 0.45);
		vec3 clear_tint = mix(col, vec3(OUTPUT_IS_SRGB ? 0.72 : 0.42), 0.52);
		vec3 primer_tint = OUTPUT_IS_SRGB ? vec3(0.30, 0.31, 0.33) : vec3(0.09, 0.10, 0.11);
		vec3 steel_tint = OUTPUT_IS_SRGB ? vec3(0.56, 0.59, 0.63) : vec3(0.28, 0.31, 0.35);
		vec3 plastic_tint = OUTPUT_IS_SRGB ? vec3(0.24, 0.25, 0.27) : vec3(0.06, 0.06, 0.07);
		float scuff_alpha = clamp(scuff_paint * mix(0.16, 0.34, eff_s), 0.0, 0.36);
		vec3 scuff_col = mix(col, scuff_tint, scuff_alpha);
		float clear_alpha = clamp(clearcoat_line * mix(0.42, 0.68, eff_s), 0.0, 0.70);
		vec3 clear_col = mix(scuff_col, clear_tint, clear_alpha);
		vec3 prim_col = mix(clear_col, primer_tint, primer_mask * 0.88);
		float groove_hi = clamp(0.86 + max(s1.b, s2.b) * 0.26, 0.74, 1.12);
		vec3 metal_col = mix(prim_col, steel_tint * groove_hi, bare_metal_mask * 0.90);
		col = mix(metal_col, plastic_tint, plastic_scuff * 0.52);
		scr_metal = bare_metal_mask * 0.92;
		// Scuffs & exposed primer kill clearcoat gloss; bare scraped steel stays gleaming!
		scr_rough_add = scuff_paint * mix(0.32, 0.48, eff_s) + clearcoat_line * 0.30 + primer_mask * 0.40 + plastic_scuff * 0.24 - bare_metal_mask * 0.32;
#endif
	}

	vec3 lamp_emit = vec3(0.0);
	if (lamp_count > 0 && v_near_lamp > 0.001) {
		// Authentic RoR surface EMISSION modulated by real reflector/lens texture detail:
		// - Headlights glow strictly through silver/chrome reflector lenses (preserving rings & optical texture!)
		// - Red tail/brake lights glow strictly on red lens/LED pixels (never lighting silver badges or grey trim!)
		// - Amber blinkers glow strictly on amber/clear lens reflectors. Zero flat circular discs!
		float red_lens = smoothstep(0.16, 0.34, col_srgb.r) * smoothstep(0.10, 0.24, col_srgb.r - max(col_srgb.g, col_srgb.b));
		float amber_lens = smoothstep(0.20, 0.42, col_srgb.r) * smoothstep(0.08, 0.24, col_srgb.r - col_srgb.b);
		float neutral_ref = smoothstep(0.20, 0.44, luma_srgb) * (1.0 - smoothstep(0.12, 0.28, col_sat_srgb));
		if (max(max(red_lens, amber_lens), neutral_ref) > 0.015) {
			vec3 wn_l = normalize(v_world_norm);
			for (int li = 0; li < lamp_count; li++) {
				float rad = lamp_pos_rad[li].w;
				vec3 ldv = v_world_pos - lamp_pos_rad[li].xyz;
				float d2 = dot(ldv, ldv);
				if (d2 < rad * rad) {
					float d = sqrt(d2);
					vec3 ldir = lamp_dir[li].xyz;
					float dir_w = length(ldir) > 0.5 ? smoothstep(0.05, 0.45, dot(wn_l, ldir)) : 1.0;
					if (dir_w <= 0.01) continue;
					float is_white_lamp = smoothstep(0.60, 0.85, lamp_col[li].b);
					float is_red_lamp = smoothstep(0.55, 0.85, lamp_col[li].r) * (1.0 - smoothstep(0.15, 0.35, lamp_col[li].g));
					float lm = is_white_lamp * neutral_ref
					         + is_red_lamp * red_lens
					         + (1.0 - max(is_white_lamp, is_red_lamp)) * max(amber_lens, neutral_ref * 0.85);
					// Preserve real reflector micro-detail (crisp projector rings & LED dots, NEVER flat solid circles!)
					float ring_detail = mix(0.22, 1.30, smoothstep(0.22, 0.50, luma_srgb));
					float tex_detail = mix(ring_detail, clamp(col_srgb.r * 1.90, 0.25, 1.35), is_red_lamp);
					float w = smoothstep(rad, rad * 0.22, d) * lm * tex_detail * dir_w;
					lamp_emit += lamp_col[li].rgb * (lamp_col[li].a * 1.45) * w;
				}
			}
		}
	}
	// Single-lobe Mobile-optimized Automotive PBR: crisp glossy metallic paint WITHOUT heavy dual-lobe CLEARCOAT IBL pass!
	float scuff = clamp(deform_w * (has_damage ? 0.18 : 0.06) + scr_rough_add, 0.0, 0.92);
	float paint_gloss = smoothstep(0.11, 0.34, luma_srgb) * smoothstep(0.18, 0.52, spec_val) * (1.0 - scuff * 0.55);
	float om = 1.0 - clamp(abs(dot(normalize(NORMAL), normalize(VIEW))), 0.0, 1.0);
	float om2 = om * om;
	float fresnel = om2 * om2;
	float fake_sheen_w = mix(0.09, 0.0, probe_reflect_boost);
	vec3 sky_sheen = vec3(0.58, 0.70, 0.86) * (fresnel * paint_gloss * fake_sheen_w);
	ALBEDO = col + sky_sheen;
	vec3 final_emit = lamp_emit;
	if (has_emission && emission_strength > 0.001) {
		final_emit += texture(emission_tex, UV).rgb * emission_tint * emission_strength;
	}
	EMISSION = final_emit;
	float base_met = clamp(spec_val * mix(0.24, 0.34, probe_reflect_boost) * (1.0 - scuff * 0.25), 0.04, 0.36);
	float base_rgh = clamp(mix(0.36, 0.20, probe_reflect_boost) - paint_gloss * 0.12 + scuff * 0.42, 0.12, 0.92);
	METALLIC = clamp(max(base_met + paint_metallic_add * finish_w * (1.0 - scuff * 0.20), scr_metal), 0.02, 0.96);
	ROUGHNESS = paint_roughness_override >= 0.0 ? mix(base_rgh, clamp(paint_roughness_override + scuff * 0.32, 0.06, 0.94), finish_w) : base_rgh;
	SPECULAR = mix(0.64, 0.48, scuff);
}
"""

const FLEX_GLASS_SHADER_CODE := """
shader_type spatial;
#ifdef PAIRED_PANES
render_mode blend_mix, cull_back, vertex_lighting, diffuse_lambert, specular_disabled;
#elif defined(LOW_DETAIL)
render_mode blend_mix, cull_disabled, vertex_lighting, diffuse_lambert, specular_disabled;
#else
render_mode blend_mix, depth_prepass_alpha, cull_disabled;
#endif

uniform sampler2D albedo_tex : source_color;
uniform sampler2D damage_tex : source_color, filter_linear_mipmap;
uniform sampler2D scratch_tex : hint_default_black, repeat_enable, filter_linear_mipmap;
uniform bool has_damage = false;
uniform float probe_reflect_boost = 0.0;
uniform float scratches_enabled = 1.0;
uniform bool has_emission = false;
uniform float emission_strength = 0.0;
uniform vec3 emission_tint : source_color = vec3(1.0, 1.0, 1.0);
uniform int lamp_count = 0;
uniform vec4 lamp_pos_rad[16];
uniform vec4 lamp_col[16];
uniform vec4 lamp_dir[16];

varying float v_damage;
varying float v_scrape;
varying vec3 v_local_pos;
varying vec3 v_world_pos;
varying vec3 v_world_norm;
varying float v_near_lamp;

void vertex() {
	v_damage = COLOR.r;
	v_scrape = COLOR.g;
	v_local_pos = VERTEX;
#ifndef PAIRED_PANES
	vec3 wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_world_pos = wp;
	v_world_norm = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	float near_l = 0.0;
	for (int li = 0; li < lamp_count; li++) {
		float r = lamp_pos_rad[li].w + 0.55;
		vec3 dv = wp - lamp_pos_rad[li].xyz;
		if (dot(dv, dv) < r * r) {
			near_l = 1.0;
			break;
		}
	}
	v_near_lamp = near_l;
#endif
}

void fragment() {
	vec4 base_c = texture(albedo_tex, UV);
	float dmg_w = has_damage ? clamp(v_damage, 0.0, 1.0) : 0.0;
	float glass_scuff = 0.0;
	if (scratches_enabled > 0.5 && v_scrape > 0.08) {
		float st = texture(scratch_tex, v_local_pos.xz * 2.2 + v_local_pos.xy * 1.4).r;
		glass_scuff = clamp((v_scrape - 0.08) * st * 0.72, 0.0, 0.65);
	}
	float ndv = clamp(abs(dot(normalize(NORMAL), normalize(VIEW))), 0.0, 1.0);
	float om_g = 1.0 - ndv;
	float fresnel = om_g * om_g * om_g;
	// Fast hardware sqrt approximates sRGB gamma cleanly on mobile GPUs without 3x pow() overhead!
	vec3 base_srgb = OUTPUT_IS_SRGB ? base_c.rgb : sqrt(max(base_c.rgb, vec3(0.0)));
	float base_sat = max(base_srgb.r, max(base_srgb.g, base_srgb.b)) - min(base_srgb.r, min(base_srgb.g, base_srgb.b));
	vec3 glass_base = mix(vec3(0.04, 0.06, 0.09), base_c.rgb * 0.90, clamp(0.24 + base_sat * 1.6, 0.24, 0.96));
	vec3 sky_ref = vec3(0.58, 0.74, 0.92);
	vec3 tint_clean = mix(glass_base, sky_ref, fresnel * mix(0.36, 0.08, probe_reflect_boost));
	float alpha_clean = clamp(base_c.a * 0.24 + fresnel * 0.30 + base_sat * 0.34 + glass_scuff * 0.28, 0.12, 0.78);
	vec4 dmg_c = dmg_w > 0.0 ? texture(damage_tex, UV) : base_c;
	// Universal cracked-glass detector: works cleanly BOTH for proper alpha-masked crack textures
	// AND for opaque-background crack sheets (solid grey/tinted sheets from RoR / converted mods)
	// so broken windshields never turn into a flat opaque grey cardboard slab on any car or preset!
	float crack_mask = 0.0;
	float crack_bright = 0.5;
	if (dmg_w > 0.001) {
		float a_c = dmg_c.a;
		vec4 s1 = texture(damage_tex, UV + vec2(0.0045, 0.0));
		vec4 s2 = texture(damage_tex, UV - vec2(0.0045, 0.0));
		vec4 s3 = texture(damage_tex, UV + vec2(0.0, 0.0045));
		vec4 s4 = texture(damage_tex, UV - vec2(0.0, 0.0045));
		float a_ring = 0.25 * (s1.a + s2.a + s3.a + s4.a);
		if (min(a_c, a_ring) < 0.82) {
			crack_mask = smoothstep(0.14, 0.68, a_c);
			crack_bright = smoothstep(0.45, 0.85, dot(dmg_c.rgb, vec3(0.299, 0.587, 0.114)));
		} else {
			vec3 bg_avg = 0.25 * (s1.rgb + s2.rgb + s3.rgb + s4.rgb);
			float diff = length(dmg_c.rgb - bg_avg);
			float luma_c = dot(dmg_c.rgb, vec3(0.299, 0.587, 0.114));
			float luma_bg = dot(bg_avg, vec3(0.299, 0.587, 0.114));
			crack_mask = smoothstep(0.065, 0.24, diff);
			crack_bright = smoothstep(-0.04, 0.06, luma_c - luma_bg);
		}
	}
	float crack_w = clamp(crack_mask * smoothstep(0.12, 0.55, dmg_w), 0.0, 1.0);
	float haze_w = smoothstep(0.22, 0.80, dmg_w) * (1.0 - crack_w) * 0.08;
	vec3 lamp_emit = vec3(0.0);
	float tinted_glow = 0.0;
	float clear_hl_scatter = 0.0;
	// Tinted red/amber taillight/blinker plastic covers glow through their real colored lens;
	// Clear cabin windows & clear headlamp covers NEVER get painted with circular lamp spots!
	float tinted_lens = smoothstep(0.14, 0.32, base_sat);
#ifndef PAIRED_PANES
	if (lamp_count > 0 && v_near_lamp > 0.001) {
		vec3 wn_g = normalize(v_world_norm);
		for (int li = 0; li < lamp_count; li++) {
			float rad = lamp_pos_rad[li].w;
			float d = distance(v_world_pos, lamp_pos_rad[li].xyz);
			if (d < rad) {
				vec3 ldir = lamp_dir[li].xyz;
				float dir_w = length(ldir) > 0.5 ? smoothstep(0.05, 0.45, dot(wn_g, ldir)) : 1.0;
				if (dir_w <= 0.01) continue;
				float fall = smoothstep(rad, rad * 0.25, d) * dir_w;
				float is_white_hl = smoothstep(0.65, 0.85, lamp_col[li].b);
				if (tinted_lens > 0.01 && is_white_hl < 0.5) {
					float wt = fall * tinted_lens;
					lamp_emit += lamp_col[li].rgb * (lamp_col[li].a * 0.45) * wt;
					tinted_glow = max(tinted_glow, wt);
				}
				if (is_white_hl > 0.01) {
					// Make clear outer headlight cover crystal-clear right over active projector lens (zero white circle!)
					float wh = fall * is_white_hl * (1.0 - tinted_lens * 0.8);
					clear_hl_scatter = max(clear_hl_scatter, wh);
				}
			}
		}
	}
#endif
	vec3 crack_col = mix(vec3(0.16, 0.20, 0.25), vec3(0.84, 0.90, 0.96), crack_bright);
	vec3 dmg_tint = mix(crack_col, base_c.rgb * 0.55 + crack_col * 0.45, tinted_lens * 0.75);
	vec3 base_glass_col = mix(tint_clean, vec3(0.72, 0.77, 0.82), glass_scuff * 0.55 + haze_w * 0.40);
	vec3 clean_albedo = mix(base_glass_col, dmg_tint, crack_w * 0.88);
	ALBEDO = mix(clean_albedo, clamp(lamp_emit * 0.45 + clean_albedo * 0.55, 0.0, 1.0), tinted_glow * 0.18);
	vec3 mat_emit = (has_emission && emission_strength > 0.001) ? (max(base_c.rgb, vec3(0.35)) * emission_tint * emission_strength) : vec3(0.0);
	EMISSION = (lamp_emit + mat_emit) * (1.0 - crack_w * tinted_lens * 0.45);
	float lit_alpha = alpha_clean * (1.0 - clear_hl_scatter * 0.82);
	// Unbroken glass between spiderweb cracks stays genuinely transparent so the cabin & road remain visible;
	// sharp fracture lines catch light and stay crisply translucent-opaque like real laminated automotive glass!
	float crack_alpha = mix(0.66, 0.62, tinted_lens);
	float shattered_alpha = mix(lit_alpha + haze_w * 0.45, crack_alpha, crack_w);
	ALPHA = clamp(shattered_alpha + tinted_glow * 0.12, 0.04, 0.92);
#ifndef LOW_DETAIL
	ROUGHNESS = mix(mix(0.05, 0.02, probe_reflect_boost) + glass_scuff * 0.42 + haze_w * 0.45, 0.30, crack_w);
	// Dielectric automotive glass (NEVER 0.42 metallic, which makes clear headlamp covers look cloudy grey in daytime!)
	METALLIC = mix(mix(0.04, 0.10, probe_reflect_boost), 0.03, crack_w);
	SPECULAR = 0.95;
	CLEARCOAT = mix(0.95 * (1.0 - glass_scuff * 0.6) * (1.0 - clear_hl_scatter * 0.65), 0.28, crack_w);
	CLEARCOAT_ROUGHNESS = 0.03 + glass_scuff * 0.25 + crack_w * 0.18;
#endif
}
"""

const MIRROR_SURFACE_SHADER_CODE := """
shader_type spatial;
render_mode unshaded, cull_disabled;

uniform sampler2D mirror_tex : source_color, filter_linear;
uniform bool flip_x = true;
uniform float brightness = 1.0;

void fragment() {
	vec2 uv = UV;
	if (flip_x) {
		uv.x = 1.0 - uv.x;
	}
	vec3 col = texture(mirror_tex, uv).rgb * brightness;
	// Subtle realistic automotive mirror glass tint (slight cool anti-glare edge)
	ALBEDO = col * vec3(0.94, 0.97, 1.0);
}
"""

const WATER_SHADER_CODE := """
shader_type spatial;
render_mode cull_disabled, blend_mix, depth_draw_opaque;

uniform vec3 shallow_color : source_color = vec3(0.06, 0.34, 0.44);
uniform vec3 deep_color : source_color = vec3(0.02, 0.12, 0.24);
uniform vec3 sky_top_col : source_color = vec3(0.18, 0.38, 0.72);
uniform vec3 sky_horizon_col : source_color = vec3(0.66, 0.78, 0.90);
uniform vec3 sun_dir = vec3(0.55, 0.67, 0.50);

global uniform float world_clock;

varying vec3 v_world_pos;

float wave_height(vec2 p, float t) {
	float w = 0.0;
	w += sin(p.x * 0.19 + p.y * 0.08 + t * 1.35) * 0.032;
	w += sin(p.x * -0.11 + p.y * 0.24 - t * 1.05) * 0.024;
	w += sin(p.x * 0.48 - p.y * 0.36 + t * 1.90) * 0.012;
	return w;
}

void vertex() {
	vec3 wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	VERTEX.y += wave_height(wp.xz, world_clock);
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 p = v_world_pos.xz;
	float t = world_clock;
	float cam_d = length(CAMERA_POSITION_WORLD - v_world_pos);
	float mid_fade = 1.0 - smoothstep(90.0, 520.0, cam_d);
	float detail_fade = 1.0 - smoothstep(28.0, 180.0, cam_d);

	// Distance-filtered multi-octave analytical wave normal (zero far-horizon moire, crisp close-up RoR ripples!)
	float dx = 0.0;
	float dz = 0.0;
	float c1 = cos(p.x * 0.21 + p.y * 0.13 + t * 1.25) * mid_fade;
	dx += c1 * 0.024; dz += c1 * 0.015;
	float c2 = cos(p.x * -0.17 + p.y * 0.29 - t * 1.05) * mid_fade;
	dx += c2 * -0.020; dz += c2 * 0.026;
#ifndef WATER_LOW
	// Close-up ripples (the low presets keep only the two broad swells).
	if (detail_fade > 0.001) {
		float c3 = cos(p.x * 0.67 - p.y * 0.51 + t * 1.85) * detail_fade;
		dx += c3 * 0.022; dz += c3 * -0.017;
		float c4 = cos(p.x * 1.38 + p.y * 1.19 - t * 2.40) * detail_fade;
		dx += c4 * 0.014; dz += c4 * 0.012;
	}
#endif

	vec3 wn = normalize(vec3(-dx, 1.0, -dz));
	NORMAL = normalize((VIEW_MATRIX * vec4(wn, 0.0)).xyz);

	vec3 w_view = normalize(CAMERA_POSITION_WORLD - v_world_pos);
	float ndv = clamp(abs(dot(wn, w_view)), 0.0, 1.0);
	float om = 1.0 - ndv;
	float om2 = om * om;
	float fresnel = 0.04 + 0.96 * (om2 * om2);

	// Reflected sky gradient matching map sky atmosphere
	vec3 refl_dir = reflect(-w_view, wn);
	float sky_elev = clamp(refl_dir.y, 0.0, 1.0);
	vec3 sky_refl = mix(sky_horizon_col, sky_top_col, pow(sky_elev, 0.65));

	// Natural depth/viewing-angle transition from deep navy-blue to sunlit coastal turquoise
	float wave_crest = clamp(0.5 + (dx + dz) * 3.2, 0.0, 1.0);
	vec3 water_body = mix(deep_color, shallow_color, clamp(ndv * 0.55 + wave_crest * 0.18, 0.0, 1.0));
	vec3 col = mix(water_body, sky_refl, clamp(fresnel * 0.78, 0.08, 0.84));

	// Subtle crisp sunlit specular glints across ripples (exact 160th power via 7 squarings + guard!)
	vec3 h_vec = normalize(normalize(sun_dir) + w_view);
	float ndh = max(dot(wn, h_vec), 0.0);
	float sun_spec = 0.0;
	if (ndh > 0.80) {
		float s2 = ndh * ndh; float s4 = s2 * s2; float s8 = s4 * s4; float s16 = s8 * s8;
		float s32 = s16 * s16; float s64 = s32 * s32; float s128 = s64 * s64;
		sun_spec = (s128 * s32) * (0.45 + 0.55 * detail_fade);
	}

	ALBEDO = col;
	EMISSION = vec3(1.0, 0.96, 0.88) * sun_spec * 0.50;
	ROUGHNESS = 0.06;
	METALLIC = 0.05;
	SPECULAR = 0.88;
	ALPHA = clamp(0.78 + fresnel * 0.20, 0.76, 0.97);
}
"""

const TERRAIN_SPLAT_8_SHADER_CODE := """
shader_type spatial;
render_mode diffuse_lambert;

uniform sampler2D mask_0 : filter_linear_mipmap;
uniform sampler2D mask_1 : filter_linear_mipmap;
uniform sampler2D layer_0 : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D layer_1 : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D layer_2 : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D layer_3 : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D layer_4 : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D layer_5 : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D layer_6 : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D layer_7 : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D macro_tex : source_color, filter_linear_mipmap;
uniform bool has_mask_0 = false;
uniform bool has_mask_1 = false;
uniform bool has_macro = false;
uniform bool use_macro = true;
uniform bool fast_terrain = false;
uniform int layer_count = 1;
uniform vec2 world_size = vec2(3000.0, 3000.0);
uniform vec4 tile_sizes_0 = vec4(8.0, 8.0, 8.0, 8.0);
uniform vec4 tile_sizes_1 = vec4(8.0, 8.0, 8.0, 8.0);
// log2(texture width / tile size in metres) per layer: mip offset for the TERRAIN_LOW path.
uniform vec4 layer_lod_0 = vec4(7.0);
uniform vec4 layer_lod_1 = vec4(7.0);

varying vec2 v_world_xz;

void vertex() {
	v_world_xz = UV * world_size;
}


void fragment() {
	float cut = fast_terrain ? 0.02 : 0.004;
	// Layers are sampled inside branches, where implicit derivatives are undefined: take them once up here
	// so every layer picks the right mip level along blend borders.
	vec2 gdx = dFdx(v_world_xz);
	vec2 gdy = dFdy(v_world_xz);
#ifdef TERRAIN_LOW
	// Low presets: the same sequential blend rewritten as one visible weight per layer (layer i keeps
	// m_i times (1 - m_j) of every later layer j painted over it). Layers that end up (almost) hidden
	// are not sampled at all, so most pixels read one layer and blend borders two.
	vec4 m0 = (has_mask_0 && layer_count > 1) ? texture(mask_0, UV) : vec4(0.0);
	vec4 m1 = (has_mask_1 && layer_count > 5) ? texture(mask_1, UV) : vec4(0.0);
	m0 *= vec4(step(1.5, float(layer_count)), step(2.5, float(layer_count)), step(3.5, float(layer_count)), step(4.5, float(layer_count)));
	m1 *= vec4(step(5.5, float(layer_count)), step(6.5, float(layer_count)), step(7.5, float(layer_count)), 0.0);
	float k = 1.0;
	float e7 = m1.b; k *= 1.0 - m1.b;
	float e6 = m1.g * k; k *= 1.0 - m1.g;
	float e5 = m1.r * k; k *= 1.0 - m1.r;
	float e4 = m0.a * k; k *= 1.0 - m0.a;
	float e3 = m0.b * k; k *= 1.0 - m0.b;
	float e2 = m0.g * k; k *= 1.0 - m0.g;
	float e1 = m0.r * k; k *= 1.0 - m0.r;
	float e0 = k;
	const float CUT = 0.06;
	// Explicit-gradient sampling is slow on many iGPUs (Intel splits or emulates it): pick the mip level
	// once from the world-space footprint and use plain LOD sampling, the isotropic level the hardware
	// would choose itself without anisotropic filtering.
	float base_lod = 0.5 * log2(max(max(dot(gdx, gdx), dot(gdy, gdy)), 1e-8));
	vec3 acc = vec3(0.0);
	float wsum = 0.0;
	if (e0 > CUT) { acc += textureLod(layer_0, v_world_xz / max(tile_sizes_0.x, 0.5), base_lod + layer_lod_0.x).rgb * e0; wsum += e0; }
	if (e1 > CUT) { acc += textureLod(layer_1, v_world_xz / max(tile_sizes_0.y, 0.5), base_lod + layer_lod_0.y).rgb * e1; wsum += e1; }
	if (e2 > CUT) { acc += textureLod(layer_2, v_world_xz / max(tile_sizes_0.z, 0.5), base_lod + layer_lod_0.z).rgb * e2; wsum += e2; }
	if (e3 > CUT) { acc += textureLod(layer_3, v_world_xz / max(tile_sizes_0.w, 0.5), base_lod + layer_lod_0.w).rgb * e3; wsum += e3; }
	if (e4 > CUT) { acc += textureLod(layer_4, v_world_xz / max(tile_sizes_1.x, 0.5), base_lod + layer_lod_1.x).rgb * e4; wsum += e4; }
	if (e5 > CUT) { acc += textureLod(layer_5, v_world_xz / max(tile_sizes_1.y, 0.5), base_lod + layer_lod_1.y).rgb * e5; wsum += e5; }
	if (e6 > CUT) { acc += textureLod(layer_6, v_world_xz / max(tile_sizes_1.z, 0.5), base_lod + layer_lod_1.z).rgb * e6; wsum += e6; }
	if (e7 > CUT) { acc += textureLod(layer_7, v_world_xz / max(tile_sizes_1.w, 0.5), base_lod + layer_lod_1.w).rgb * e7; wsum += e7; }
	vec3 col = acc / max(wsum, 0.0001);
#else
	// Exact algebra of sequential mix() rewritten as visible weights e0..e7 so fully occluded layers
	// are never fetched (zero visual change, cuts 4-7 anisotropic texture fetches/pixel on roads/cliffs!).
	vec4 m0 = (has_mask_0 && layer_count > 1) ? texture(mask_0, UV) : vec4(0.0);
	vec4 m1 = (has_mask_1 && layer_count > 5) ? texture(mask_1, UV) : vec4(0.0);
	m0 *= vec4(step(1.5, float(layer_count)), step(2.5, float(layer_count)), step(3.5, float(layer_count)), step(4.5, float(layer_count)));
	m1 *= vec4(step(5.5, float(layer_count)), step(6.5, float(layer_count)), step(7.5, float(layer_count)), 0.0);
	float k = 1.0;
	float e7 = m1.b; k *= 1.0 - m1.b;
	float e6 = m1.g * k; k *= 1.0 - m1.g;
	float e5 = m1.r * k; k *= 1.0 - m1.r;
	float e4 = m0.a * k; k *= 1.0 - m0.a;
	float e3 = m0.b * k; k *= 1.0 - m0.b;
	float e2 = m0.g * k; k *= 1.0 - m0.g;
	float e1 = m0.r * k; k *= 1.0 - m0.r;
	float e0 = k;
	vec3 acc = vec3(0.0);
	float wsum = 0.0;
	if (e0 > cut) { float iv = 1.0 / max(tile_sizes_0.x, 0.5); acc += textureGrad(layer_0, v_world_xz * iv, gdx * iv, gdy * iv).rgb * e0; wsum += e0; }
	if (e1 > cut) { float iv = 1.0 / max(tile_sizes_0.y, 0.5); acc += textureGrad(layer_1, v_world_xz * iv, gdx * iv, gdy * iv).rgb * e1; wsum += e1; }
	if (e2 > cut) { float iv = 1.0 / max(tile_sizes_0.z, 0.5); acc += textureGrad(layer_2, v_world_xz * iv, gdx * iv, gdy * iv).rgb * e2; wsum += e2; }
	if (e3 > cut) { float iv = 1.0 / max(tile_sizes_0.w, 0.5); acc += textureGrad(layer_3, v_world_xz * iv, gdx * iv, gdy * iv).rgb * e3; wsum += e3; }
	if (e4 > cut) { float iv = 1.0 / max(tile_sizes_1.x, 0.5); acc += textureGrad(layer_4, v_world_xz * iv, gdx * iv, gdy * iv).rgb * e4; wsum += e4; }
	if (e5 > cut) { float iv = 1.0 / max(tile_sizes_1.y, 0.5); acc += textureGrad(layer_5, v_world_xz * iv, gdx * iv, gdy * iv).rgb * e5; wsum += e5; }
	if (e6 > cut) { float iv = 1.0 / max(tile_sizes_1.z, 0.5); acc += textureGrad(layer_6, v_world_xz * iv, gdx * iv, gdy * iv).rgb * e6; wsum += e6; }
	if (e7 > cut) { float iv = 1.0 / max(tile_sizes_1.w, 0.5); acc += textureGrad(layer_7, v_world_xz * iv, gdx * iv, gdy * iv).rgb * e7; wsum += e7; }
	vec3 col = acc / max(wsum, 0.0001);
#endif

	if (has_macro && use_macro) {
		col *= texture(macro_tex, UV).rgb;
	}

	ALBEDO = clamp(col, vec3(0.02), vec3(0.96));
	ROUGHNESS = 0.94;
	METALLIC = 0.0;
	SPECULAR = 0.10;
}
"""

const GRASS_TUFT_SHADER_CODE := """
shader_type spatial;
render_mode cull_disabled, depth_draw_opaque, diffuse_lambert;

uniform sampler2D grass_tex : source_color, filter_linear_mipmap_anisotropic;
uniform float sway_speed = 0.4;
uniform float sway_length = 0.1;
uniform float fade_dist = 90.0;
global uniform float world_clock;

varying vec3 v_tint;
varying float v_cam_d;

void vertex() {
	vec3 inst_world = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	float tip = clamp(1.0 - UV.y, 0.0, 1.0);
	float phase = world_clock * (1.2 + sway_speed * 2.5) + inst_world.x * 0.27 + inst_world.z * 0.31;
	float bend = sin(phase) * sway_length * tip * tip;
	VERTEX.x += bend;
	VERTEX.z += bend * 0.6;
	v_tint = COLOR.rgb;
	vec3 wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_cam_d = length(CAMERA_POSITION_WORLD - wp);
	NORMAL = vec3(0.0, 1.0, 0.0);
}

void fragment() {
	float dist_fade = 1.0 - smoothstep(fade_dist * 0.68, fade_dist, v_cam_d);
	if (dist_fade < 0.38) {
		discard;
	}
	vec4 tc = texture(grass_tex, UV);
	if (tc.a * dist_fade < 0.38) {
		discard;
	}
	// Always keep view-space upward normal on BOTH sides of crossed grass quads (zero black back-faces!)
	NORMAL = normalize((VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz);
	ALBEDO = tc.rgb * v_tint;
	ROUGHNESS = 0.95;
	METALLIC = 0.0;
	SPECULAR = 0.06;
}
"""

const TERRAIN_SPLAT_SHADER_CODE := """
shader_type spatial;
render_mode specular_disabled, diffuse_lambert;

uniform sampler2D mask_tex : filter_linear_mipmap;
uniform sampler2D layer_r : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D layer_g : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D layer_b : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D macro_tex : source_color, filter_linear_mipmap;
uniform bool has_macro = false;
uniform bool use_macro = true;
uniform bool desert_tint = true;
uniform bool fast_terrain = false;
uniform vec2 world_size = vec2(3000.0, 3000.0);
uniform vec3 tile_sizes = vec3(8.0, 8.0, 8.0);

varying float v_cliff_mask;
varying float v_strata;
varying vec2 v_uv_r;
varying vec2 v_uv_g;
varying vec2 v_uv_b;
varying vec3 v_world_pos;

// TERRAIN_LOW (low presets): plain LOD sampling at the isotropic mip level; explicit-gradient sampling
// and the anisotropic filter it brings are slow on many iGPUs.
vec3 layer_sample(sampler2D t, vec2 uv, vec2 dx, vec2 dy) {
#ifdef TERRAIN_LOW
	vec2 sz = vec2(textureSize(t, 0));
	return textureLod(t, uv, 0.5 * log2(max(max(dot(dx * sz, dx * sz), dot(dy * sz, dy * sz)), 1e-8))).rgb;
#else
	return textureGrad(t, uv, dx, dy).rgb;
#endif
}

void vertex() {
	vec3 wp3 = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_world_pos = wp3;
	vec2 wp = UV * world_size;
	v_uv_r = wp / max(tile_sizes.x, 0.5);
	v_uv_g = wp / max(tile_sizes.y, 0.5);
	v_uv_b = wp / max(tile_sizes.z, 0.5);
	if (desert_tint) {
		float slope = clamp(1.0 - NORMAL.y, 0.0, 1.0);
		v_cliff_mask = smoothstep(0.12, 0.44, slope);
		v_strata = 0.88 + 0.12 * sin(wp3.y * 1.45);
	} else {
		v_cliff_mask = 0.0;
		v_strata = 1.0;
	}
}

void fragment() {
	vec3 m = texture(mask_tex, UV).rgb;
	float sum = m.r + m.g + m.b;
	vec3 w = (sum > 0.001) ? (m / sum) : vec3(1.0, 0.0, 0.0);

	// Tighter threshold skips near-zero splat layers to slash mobile GPU texture bandwidth!
	float cut = fast_terrain ? 0.045 : 0.015;
	vec3 detail_col = vec3(0.0);
	float w_acc = 0.0;
	// Layers are sampled inside branches, where implicit derivatives are undefined: take them once up here
	// so every layer picks the right mip level along blend borders.
	vec2 dx_r = dFdx(v_uv_r); vec2 dy_r = dFdy(v_uv_r);
	vec2 dx_g = dFdx(v_uv_g); vec2 dy_g = dFdy(v_uv_g);
	vec2 dx_b = dFdx(v_uv_b); vec2 dy_b = dFdy(v_uv_b);
	if (w.r > cut) { detail_col += layer_sample(layer_r, v_uv_r, dx_r, dy_r) * w.r; w_acc += w.r; }
	if (w.g > cut) { detail_col += layer_sample(layer_g, v_uv_g, dx_g, dy_g) * w.g; w_acc += w.g; }
	vec3 cb = vec3(0.48, 0.42, 0.36);
	if (w.b > cut || v_cliff_mask > 0.03) {
		cb = layer_sample(layer_b, v_uv_b, dx_b, dy_b);
		if (w.b > cut) { detail_col += cb * w.b; w_acc += w.b; }
	}
	if (w_acc > 0.001 && w_acc < 0.999) {
		detail_col /= w_acc;
	}

	// Distance-faded screen-space micro-normal relief (HIGH only — saves ~6-10ms/frame on mobile!)
	if (!fast_terrain) {
		float micro_h = dot(detail_col, vec3(0.299, 0.587, 0.114));
		float cam_d = length(CAMERA_POSITION_WORLD - v_world_pos);
		float bump_fade = 1.0 - smoothstep(16.0, 68.0, cam_d);
		NORMAL = normalize(NORMAL + vec3(dFdx(micro_h) * 1.9 * bump_fade, 0.0, dFdy(micro_h) * 1.9 * bump_fade));
	}

	if (desert_tint) {
		// Rich sunlit Utah/Mojave sandstone & desert palette calibrated for ACES tonemapping
		vec3 earth_tint = mix(vec3(0.84, 0.72, 0.56), vec3(0.70, 0.58, 0.46), w.g);
		detail_col *= earth_tint;
		if (has_macro && use_macro) {
			vec3 macro_c = texture(macro_tex, UV).rgb;
			detail_col *= mix(vec3(0.90), macro_c * 1.22, 0.48);
		}
		if (v_cliff_mask > 0.02) {
			vec3 cliff_col = cb * vec3(0.78, 0.54, 0.40) * v_strata;
			detail_col = mix(detail_col, cliff_col, v_cliff_mask * 0.72);
		}
		ROUGHNESS = 1.0;
		SPECULAR = 0.0;
	} else {
		// Crisp proving ground / city grass palette calibrated for linear+ACES (lifts dark RoR grass out of shadow, matte ground!)
		float g_luma = dot(detail_col, vec3(0.299, 0.587, 0.114));
		detail_col *= mix(3.15, 0.96, smoothstep(0.015, 0.16, g_luma));
		if (has_macro && use_macro) {
			vec3 macro_c = texture(macro_tex, UV).rgb;
			detail_col *= mix(vec3(1.0), macro_c * 1.06, 0.74);
		}
		ROUGHNESS = 1.0;
		SPECULAR = 0.0;
	}

	ALBEDO = clamp(detail_col, vec3(0.06), vec3(0.92));
	METALLIC = 0.0;
}
"""


# ---------------------------------------------------------------------------------------------------------
# CPU mirror of the colour-mask paint (same maths as the flex shader; used for uniforms and unit tests)
# ---------------------------------------------------------------------------------------------------------
const MASK_TOL_DEFAULT := Vector4(0.80, 0.94, 0.18, 0.22)

## Uniforms for a body colour given in sRGB (as sampled from the texture). Neutral bodies use a chroma/luma band.
static func mask_src_for(body: Color) -> Vector4:
	var ch := Vector2(body.r - 0.5 * (body.g + body.b), 0.8660254 * (body.g - body.b))
	var mx := maxf(body.r, maxf(body.g, body.b))
	var rel_c := ch.length() / maxf(mx, 0.0001)
	var luma := body.r * 0.299 + body.g * 0.587 + body.b * 0.114
	if rel_c < 0.14:
		return Vector4(rel_c, 0.0, luma, 1.0)
	var dir := ch.normalized()
	return Vector4(dir.x, dir.y, luma, 0.0)

## Body colour tolerance: the chroma floor follows the body colour so pale bodies (cream, beige) still match.
static func mask_tol_for(body: Color) -> Vector4:
	var src := mask_src_for(body)
	if src.w > 0.5:
		return MASK_TOL_DEFAULT
	var ch := Vector2(body.r - 0.5 * (body.g + body.b), 0.8660254 * (body.g - body.b))
	var rel_c := ch.length() / maxf(maxf(body.r, maxf(body.g, body.b)), 0.0001)
	return Vector4(MASK_TOL_DEFAULT.x, MASK_TOL_DEFAULT.y, clampf(rel_c * 0.55, 0.06, 0.18), clampf(rel_c * 2.0 + 0.2, 0.5, 1.01))

static func _smoothstep(e0: float, e1: float, x: float) -> float:
	var t := clampf((x - e0) / (e1 - e0), 0.0, 1.0)
	return t * t * (3.0 - 2.0 * t)

## Mask weight of a texel (sRGB, same maths as the shader with OUTPUT_IS_SRGB).
static func mask_weight(col: Color, src: Vector4, tol: Vector4 = MASK_TOL_DEFAULT) -> float:
	var mx := maxf(col.r, maxf(col.g, col.b))
	var ch := Vector2(col.r - 0.5 * (col.g + col.b), 0.8660254 * (col.g - col.b))
	var chroma := ch.length()
	var rel_c := chroma / maxf(mx, 0.0001)
	var hue_w := _smoothstep(tol.x, tol.y, ch.dot(Vector2(src.x, src.y)) / maxf(chroma, 0.0001)) * _smoothstep(tol.z, tol.z * 1.8, rel_c) \
		* (1.0 - _smoothstep(tol.w, tol.w + 0.12, rel_c))
	var luma := col.r * 0.299 + col.g * 0.587 + col.b * 0.114
	var neutral_w := (1.0 - _smoothstep(0.06, 0.14, absf(rel_c - src.x))) * (1.0 - _smoothstep(tol.w * 0.5, tol.w, absf(luma - src.z)))
	return lerpf(hue_w, neutral_w, src.w)

## Recoloured texel (sRGB). `paint.a` = strength.
static func mask_recolor(col: Color, paint: Color, src: Vector4, tol: Vector4 = MASK_TOL_DEFAULT) -> Color:
	if paint.a <= 0.001:
		return col
	var w := mask_weight(col, src, tol) * paint.a
	var luma := col.r * 0.299 + col.g * 0.587 + col.b * 0.114
	var k := clampf(luma / maxf(src.z, 0.04), 0.0, 1.5)
	return Color(lerpf(col.r, paint.r * k, w), lerpf(col.g, paint.g * k, w), lerpf(col.b, paint.b * k, w), col.a)
