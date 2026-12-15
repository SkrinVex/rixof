extends Node3D

enum View { ORBIT, COCKPIT, RAIL, FREE, DUMMY }
const OVERLAY_MODES := ["All + Stress", "Shocks & Hydros", "Hidden", "X-Ray + Telemetry", "Skeleton + Telemetry"]
const MAX_VEHICLES := 10 # must match RoRWorld::MAX_WORLD_ACTORS
const TOUCH_JOYSTICK_SCRIPT := preload("res://scripts/TouchJoystick.gd")
const MOD_IMPORTER_SCRIPT := preload("res://scripts/ModImporter.gd")
const MOD_HUB_CLIENT_SCRIPT := preload("res://scripts/ModHubClient.gd")
const MOD_DL_MGR_SCRIPT := preload("res://scripts/ModDownloadManager.gd")
const MOD_HUB_UI_SCRIPT := preload("res://scripts/ModHubUI.gd")
const MULTIPLAYER_CLIENT_SCRIPT := preload("res://scripts/MultiplayerClient.gd")
const MULTIPLAYER_UI_SCRIPT := preload("res://scripts/MultiplayerUI.gd")
const ABOUT_UI_SCRIPT := preload("res://scripts/AboutUI.gd")
const LIGHTING := preload("res://scripts/LightingController.gd")
const CONFIGURATOR_UI_SCRIPT := preload("res://scripts/ConfiguratorUI.gd")
const CRASH_DUMMY_RIG_SCRIPT := preload("res://scripts/CrashDummyRig.gd")
const HUD_LAYOUT_EDITOR_SCRIPT := preload("res://scripts/HudLayoutEditor.gd")
const SETTINGS_CFG_PATH := "user://rixof_settings.cfg"

# Build 19: BeamNG-style Vehicle Configurator & Walk Mode state
var configurator_ui: PanelContainer = null
var is_walking: bool = false
var walk_pos: Vector3 = Vector3.ZERO
var walk_vel: Vector3 = Vector3.ZERO
var walk_yaw: float = 0.0
var walk_pitch: float = -0.06
var walk_grounded: bool = true
var walk_sprint: bool = false
var _walk_jump_queued: bool = false
var _walk_bob_phase: float = 0.0
var _walk_nearest_car_idx: int = -1
var _walk_nearest_car_dist: float = 999.0
var walk_overlay: Control = null
var walk_joystick: Control = null
var walk_right_pad: Control = null
var walk_btn_jump: PanelContainer = null
var walk_btn_sprint: Button = null
var walk_btn_enter: Button = null
var walk_handles_layer: Control = null
var _walk_handle_buttons: Array[Button] = []

const FLEX_STANDARD_SHADER_CODE := """
shader_type spatial;
render_mode cull_disabled;

uniform sampler2D albedo_tex : source_color;
uniform sampler2D damage_tex : source_color;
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
instance uniform float allow_scratches = 1.0;
uniform bool fast_shading = false;
instance uniform vec3 rest_up = vec3(0.0, 1.0, 0.0);
uniform vec4 paint_tint : source_color = vec4(1.0, 1.0, 1.0, 0.0);
uniform float paint_metallic_add = 0.0;
uniform float paint_roughness_override = -1.0;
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
	vec3 up_a = length(rest_up) > 0.1 ? normalize(rest_up) : vec3(0.0, 1.0, 0.0);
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
		vec3 tinted = paint_tint.rgb * shade_w;
		col = mix(col, tinted, paint_tint.a * body_mask);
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
	if (scratches_enabled > 0.5 && allow_scratches > 0.5 && scr_strength > 0.025) {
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
		if (fast_shading) {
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
				float d = distance(v_world_pos, lamp_pos_rad[li].xyz);
				if (d < rad) {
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
	METALLIC = clamp(max(base_met + paint_metallic_add * (1.0 - scuff * 0.20), scr_metal), 0.02, 0.96);
	ROUGHNESS = paint_roughness_override >= 0.0 ? clamp(paint_roughness_override + scuff * 0.32, 0.06, 0.94) : base_rgh;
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
uniform sampler2D damage_tex : source_color;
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
	vec4 dmg_c = has_damage ? texture(damage_tex, UV) : base_c;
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
	vec3 dmg_tint = mix(dmg_c.rgb, base_c.rgb * 0.62 + dmg_c.rgb * 0.38, tinted_lens * 0.75);
	vec3 clean_albedo = mix(mix(tint_clean, vec3(0.76, 0.80, 0.84), glass_scuff * 0.55), dmg_tint, dmg_w);
	ALBEDO = mix(clean_albedo, clamp(lamp_emit * 0.45 + clean_albedo * 0.55, 0.0, 1.0), tinted_glow * 0.18);
	vec3 mat_emit = (has_emission && emission_strength > 0.001) ? (max(base_c.rgb, vec3(0.35)) * emission_tint * emission_strength) : vec3(0.0);
	EMISSION = (lamp_emit + mat_emit) * (1.0 - dmg_w * tinted_lens * 0.55);
	float lit_alpha = alpha_clean * (1.0 - clear_hl_scatter * 0.82);
	// Keep broken windows nearly opaque and colored lenses translucent.
	// Medium and High also use this alpha for their depth prepass.
	float target_dmg_alpha = mix(0.995, 0.62, tinted_lens);
	float shattered_alpha = mix(lit_alpha, target_dmg_alpha, smoothstep(0.25, 0.65, dmg_w));
	ALPHA = clamp(shattered_alpha + tinted_glow * 0.12, 0.04, 1.0);
#ifndef LOW_DETAIL
	ROUGHNESS = mix(mix(0.05, 0.02, probe_reflect_boost) + glass_scuff * 0.42, 0.58, dmg_w);
	// Dielectric automotive glass (NEVER 0.42 metallic, which makes clear headlamp covers look cloudy grey in daytime!)
	METALLIC = mix(mix(0.04, 0.10, probe_reflect_boost), 0.02, dmg_w);
	SPECULAR = 0.95;
	CLEARCOAT = mix(0.95 * (1.0 - glass_scuff * 0.6) * (1.0 - clear_hl_scatter * 0.65), 0.0, dmg_w);
	CLEARCOAT_ROUGHNESS = 0.03 + glass_scuff * 0.25;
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
	VERTEX.y += wave_height(wp.xz, TIME);
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 p = v_world_pos.xz;
	float t = TIME;
	float cam_d = length(CAMERA_POSITION_WORLD - v_world_pos);
	float mid_fade = 1.0 - smoothstep(90.0, 520.0, cam_d);
	float detail_fade = 1.0 - smoothstep(28.0, 180.0, cam_d);

	// Distance-filtered multi-octave analytical wave normal (zero far-horizon moire, crisp close-up RoR ripples!)
	float dx = 0.0;
	float dz = 0.0;
	float ph1 = p.x * 0.21 + p.y * 0.13 + t * 1.25;
	dx += cos(ph1) * 0.024 * mid_fade; dz += cos(ph1) * 0.015 * mid_fade;
	float ph2 = p.x * -0.17 + p.y * 0.29 - t * 1.05;
	dx += cos(ph2) * -0.020 * mid_fade; dz += cos(ph2) * 0.026 * mid_fade;
	float ph3 = p.x * 0.67 - p.y * 0.51 + t * 1.85;
	dx += cos(ph3) * 0.022 * detail_fade; dz += cos(ph3) * -0.017 * detail_fade;
	float ph4 = p.x * 1.38 + p.y * 1.19 - t * 2.40;
	dx += cos(ph4) * 0.014 * detail_fade; dz += cos(ph4) * 0.012 * detail_fade;

	vec3 wn = normalize(vec3(-dx, 1.0, -dz));
	NORMAL = normalize((VIEW_MATRIX * vec4(wn, 0.0)).xyz);

	vec3 w_view = normalize(CAMERA_POSITION_WORLD - v_world_pos);
	float ndv = clamp(abs(dot(wn, w_view)), 0.0, 1.0);
	float om = 1.0 - ndv;
	float fresnel = 0.04 + 0.96 * (om * om * om * om);

	// Reflected sky gradient matching map sky atmosphere
	vec3 refl_dir = reflect(-w_view, wn);
	float sky_elev = clamp(refl_dir.y, 0.0, 1.0);
	vec3 sky_refl = mix(sky_horizon_col, sky_top_col, pow(sky_elev, 0.65));

	// Natural depth/viewing-angle transition from deep navy-blue to sunlit coastal turquoise
	float wave_crest = clamp(0.5 + (dx + dz) * 3.2, 0.0, 1.0);
	vec3 water_body = mix(deep_color, shallow_color, clamp(ndv * 0.55 + wave_crest * 0.18, 0.0, 1.0));
	vec3 col = mix(water_body, sky_refl, clamp(fresnel * 0.78, 0.08, 0.84));

	// Subtle crisp sunlit specular glints across ripples
	vec3 h_vec = normalize(normalize(sun_dir) + w_view);
	float sun_spec = pow(max(dot(wn, h_vec), 0.0), 160.0) * (0.45 + 0.55 * detail_fade);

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
	vec3 col = texture(layer_0, v_world_xz / max(tile_sizes_0.x, 0.5)).rgb;

	if (has_mask_0 && layer_count > 1) {
		vec4 m0 = texture(mask_0, UV);
		if (m0.r > cut) {
			col = mix(col, textureGrad(layer_1, v_world_xz / max(tile_sizes_0.y, 0.5), gdx / max(tile_sizes_0.y, 0.5), gdy / max(tile_sizes_0.y, 0.5)).rgb, m0.r);
		}
		if (layer_count > 2 && m0.g > cut) {
			col = mix(col, textureGrad(layer_2, v_world_xz / max(tile_sizes_0.z, 0.5), gdx / max(tile_sizes_0.z, 0.5), gdy / max(tile_sizes_0.z, 0.5)).rgb, m0.g);
		}
		if (layer_count > 3 && m0.b > cut) {
			col = mix(col, textureGrad(layer_3, v_world_xz / max(tile_sizes_0.w, 0.5), gdx / max(tile_sizes_0.w, 0.5), gdy / max(tile_sizes_0.w, 0.5)).rgb, m0.b);
		}
		if (layer_count > 4 && m0.a > cut) {
			col = mix(col, textureGrad(layer_4, v_world_xz / max(tile_sizes_1.x, 0.5), gdx / max(tile_sizes_1.x, 0.5), gdy / max(tile_sizes_1.x, 0.5)).rgb, m0.a);
		}
	}
	if (has_mask_1 && layer_count > 5) {
		vec4 m1 = texture(mask_1, UV);
		if (m1.r > cut) {
			col = mix(col, textureGrad(layer_5, v_world_xz / max(tile_sizes_1.y, 0.5), gdx / max(tile_sizes_1.y, 0.5), gdy / max(tile_sizes_1.y, 0.5)).rgb, m1.r);
		}
		if (layer_count > 6 && m1.g > cut) {
			col = mix(col, textureGrad(layer_6, v_world_xz / max(tile_sizes_1.z, 0.5), gdx / max(tile_sizes_1.z, 0.5), gdy / max(tile_sizes_1.z, 0.5)).rgb, m1.g);
		}
		if (layer_count > 7 && m1.b > cut) {
			col = mix(col, textureGrad(layer_7, v_world_xz / max(tile_sizes_1.w, 0.5), gdx / max(tile_sizes_1.w, 0.5), gdy / max(tile_sizes_1.w, 0.5)).rgb, m1.b);
		}
	}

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

varying vec3 v_tint;
varying float v_cam_d;

void vertex() {
	vec3 inst_world = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	float tip = clamp(1.0 - UV.y, 0.0, 1.0);
	float phase = TIME * (1.2 + sway_speed * 2.5) + inst_world.x * 0.27 + inst_world.z * 0.31;
	float bend = sin(phase) * sway_length * tip * tip;
	VERTEX.x += bend;
	VERTEX.z += bend * 0.6;
	v_tint = COLOR.rgb;
	vec3 wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_cam_d = length(CAMERA_POSITION_WORLD - wp);
	NORMAL = vec3(0.0, 1.0, 0.0);
}

void fragment() {
	vec4 tc = texture(grass_tex, UV);
	float dist_fade = 1.0 - smoothstep(fade_dist * 0.68, fade_dist, v_cam_d);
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
	if (w.r > cut) { detail_col += textureGrad(layer_r, v_uv_r, dx_r, dy_r).rgb * w.r; w_acc += w.r; }
	if (w.g > cut) { detail_col += textureGrad(layer_g, v_uv_g, dx_g, dy_g).rgb * w.g; w_acc += w.g; }
	vec3 cb = vec3(0.48, 0.42, 0.36);
	if (w.b > cut || v_cliff_mask > 0.03) {
		cb = textureGrad(layer_b, v_uv_b, dx_b, dy_b).rgb;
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

enum AppState { MENU, MAP_SELECT, VEHICLE_SELECT, MODS, MULTIPLAYER, SETTINGS, PLAYING, PAUSED, ABOUT }

@onready var sim_node: RoRSimulationNode = $RoRSimulationNode
@onready var world_env: WorldEnvironment = $WorldEnvironment
@onready var sun_light: DirectionalLight3D = $DirectionalLight3D
@onready var camera: Camera3D = $Camera3D
@onready var terrain_mesh_inst: MeshInstance3D = $TerrainMesh
@onready var terrain_objects_root: Node3D = $TerrainObjectsRoot
@onready var obstacles_root: Node3D = $ObstaclesRoot
@onready var vehicles_root: Node3D = $VehiclesRoot
@onready var effects_root: Node3D = $EffectsRoot
@onready var tire_effects: Node3D = $TireEffects
@onready var vehicle_audio: Node = $VehicleAudio
@onready var dash_viewport: SubViewport = $DashViewport
@onready var dash_gauges: Control = $DashViewport/DashGauges

# UI Panels
@onready var ui_layer: CanvasLayer = $UILayer
@onready var main_menu_panel: PanelContainer = $UILayer/MainMenuPanel
@onready var map_selector_panel: PanelContainer = $UILayer/MapSelectorPanel
@onready var vehicle_selector_panel: PanelContainer = $UILayer/VehicleSelectorPanel
@onready var settings_panel: PanelContainer = $UILayer/SettingsPanel
@onready var pause_panel: PanelContainer = $UILayer/PausePanel
@onready var hud_root: Control = $UILayer/HUDRoot
@onready var radial_menu: Control = $UILayer/RadialMenu
@onready var boot_splash: Control = $UILayer/BootSplashOverlay
@onready var hardware_notice: Control = $UILayer/HardwareNoticeOverlay
@onready var btn_menu_garage: Button = $UILayer/MainMenuPanel/VBox/BtnGarage

# Map selector
@onready var map_scroll: ScrollContainer = $UILayer/MapSelectorPanel/VBox/Scroll
@onready var map_grid: GridContainer = $UILayer/MapSelectorPanel/VBox/Scroll/Grid
@onready var map_selected_info: Label = $UILayer/MapSelectorPanel/VBox/Footer/SelectedInfo
@onready var btn_map_load: Button = $UILayer/MapSelectorPanel/VBox/Footer/BtnMapLoad
@onready var btn_map_back: Button = $UILayer/MapSelectorPanel/VBox/Header/BtnMapBack

# BeamNG-style Vehicle Selector (Models -> Configurations) + Specs Inspector
@onready var vehicle_heading: Label = $UILayer/VehicleSelectorPanel/VBox/Header/Heading
@onready var vehicle_scroll: ScrollContainer = $UILayer/VehicleSelectorPanel/VBox/BodySplit/Scroll
@onready var vehicle_grid: GridContainer = $UILayer/VehicleSelectorPanel/VBox/BodySplit/Scroll/Grid
@onready var vehicle_slot_count_label: Label = $UILayer/VehicleSelectorPanel/VBox/Header/SlotCountLabel
@onready var btn_vehicle_back: Button = $UILayer/VehicleSelectorPanel/VBox/Header/BtnVehicleBack
@onready var specs_panel: PanelContainer = $UILayer/VehicleSelectorPanel/VBox/BodySplit/SpecsPanel
@onready var specs_preview: TextureRect = $UILayer/VehicleSelectorPanel/VBox/BodySplit/SpecsPanel/VBox/PreviewImage
@onready var specs_title: Label = $UILayer/VehicleSelectorPanel/VBox/BodySplit/SpecsPanel/VBox/TitleLabel
@onready var specs_list: VBoxContainer = $UILayer/VehicleSelectorPanel/VBox/BodySplit/SpecsPanel/VBox/SpecsList
@onready var btn_vehicle_replace: Button = $UILayer/VehicleSelectorPanel/VBox/BodySplit/SpecsPanel/VBox/ActionButtons/BtnVehicleReplace
@onready var btn_vehicle_spawn_new: Button = $UILayer/VehicleSelectorPanel/VBox/BodySplit/SpecsPanel/VBox/ActionButtons/BtnVehicleSpawnNew

# Floating Vehicle Commands Panel (opened via Radial Menu -> COMMANDS)
@onready var commands_panel: PanelContainer = $UILayer/HUDRoot/CommandsPanel
@onready var commands_scroll: ScrollContainer = $UILayer/HUDRoot/CommandsPanel/VBox/Scroll
@onready var commands_list: VBoxContainer = $UILayer/HUDRoot/CommandsPanel/VBox/Scroll/CmdList
@onready var commands_bulk_row: HBoxContainer = $UILayer/HUDRoot/CommandsPanel/VBox/BulkRow
@onready var btn_cmd_close: Button = $UILayer/HUDRoot/CommandsPanel/VBox/Header/BtnClose
@onready var btn_cmd_all_open: Button = $UILayer/HUDRoot/CommandsPanel/VBox/BulkRow/BtnAllOpen
@onready var btn_cmd_all_close: Button = $UILayer/HUDRoot/CommandsPanel/VBox/BulkRow/BtnAllClose

# BeamNG-style Live Vehicle Damage Illustration Widget + Signals Pull-Out Drawer + Floating Vehicle Panel
@onready var damage_panel: PanelContainer = $UILayer/HUDRoot/DamagePanel
@onready var damage_diagram: Control = $UILayer/HUDRoot/DamagePanel/DamageDiagram
@onready var signals_dropdown: PanelContainer = $UILayer/HUDRoot/SignalsDropdown
@onready var btn_headlights: Button = $UILayer/HUDRoot/SignalsDropdown/HBox/Headlights
@onready var btn_sig_left: Button = $UILayer/HUDRoot/SignalsDropdown/HBox/BtnSigLeft
@onready var btn_sig_hazard: Button = $UILayer/HUDRoot/SignalsDropdown/HBox/BtnSigHazard
@onready var btn_sig_right: Button = $UILayer/HUDRoot/SignalsDropdown/HBox/BtnSigRight
@onready var vehicle_panel: PanelContainer = $UILayer/HUDRoot/VehiclePanel
@onready var btn_veh_close: Button = $UILayer/HUDRoot/VehiclePanel/VBox/Header/BtnClose
@onready var lbl_power_status: Label = $UILayer/HUDRoot/VehiclePanel/VBox/PowerRow/LblPower
@onready var btn_power_toggle: Button = $UILayer/HUDRoot/VehiclePanel/VBox/PowerRow/BtnPowerToggle
@onready var lbl_engine_status: Label = $UILayer/HUDRoot/VehiclePanel/VBox/EngineRow/LblEngine
@onready var btn_engine_toggle: Button = $UILayer/HUDRoot/VehiclePanel/VBox/EngineRow/BtnEngineToggle

# HUD TopBar (Floating BeamNG Pills, zero emojis)
@onready var top_bar: Control = $UILayer/HUDRoot/TopBar
@onready var status_pill: PanelContainer = $UILayer/HUDRoot/TopBar/StatusPill
@onready var action_pill: PanelContainer = $UILayer/HUDRoot/TopBar/ActionPill
@onready var telemetry_label: Label = $UILayer/HUDRoot/TopBar/StatusPill/HBox/TelemetryLabel
@onready var damage_badge: Label = $UILayer/HUDRoot/TopBar/StatusPill/HBox/DamageBadge
@onready var radial_btn: Button = $UILayer/HUDRoot/TopBar/ActionPill/HBox/BtnRadial
@onready var cam_btn: Button = $UILayer/HUDRoot/TopBar/ActionPill/HBox/BtnCam
@onready var switch_car_btn: Button = $UILayer/HUDRoot/TopBar/ActionPill/HBox/BtnSwitchCar
@onready var slowmo_btn: Button = $UILayer/HUDRoot/TopBar/ActionPill/HBox/BtnSlowMo
@onready var signals_btn: Button = $UILayer/HUDRoot/TopBar/ActionPill/HBox/BtnSignals
@onready var slowmo_dropdown: PanelContainer = $UILayer/HUDRoot/SlowMoDropdown
@onready var slowmo_label: Label = $UILayer/HUDRoot/SlowMoDropdown/VBox/TitleLabel
@onready var slowmo_slider: HSlider = $UILayer/HUDRoot/SlowMoDropdown/VBox/Slider
@onready var reset_btn: Button = $UILayer/HUDRoot/TopBar/ActionPill/HBox/BtnReset
@onready var pause_btn: Button = $UILayer/HUDRoot/TopBar/ActionPill/HBox/BtnPause
@onready var menu_btn: Button = $UILayer/HUDRoot/TopBar/ActionPill/HBox/BtnMenu
@onready var gauge_cluster: Control = $UILayer/HUDRoot/BottomControls/GaugeCluster

# Driving controls (ergonomic two-thumb layout: Left = Steer + Analog Clutch, Right = Gas/Brake + Gears + Handbrake)
@onready var left_controls_group: Control = $UILayer/HUDRoot/BottomControls/LeftControlsGroup
@onready var right_controls_group: Control = $UILayer/HUDRoot/BottomControls/RightControlsGroup
@onready var left_pad: Control = $UILayer/HUDRoot/BottomControls/LeftControlsGroup/LeftPad
@onready var right_pad: Control = $UILayer/HUDRoot/BottomControls/RightControlsGroup/RightPad
@onready var btn_steer_left: Control = $UILayer/HUDRoot/BottomControls/LeftControlsGroup/LeftPad/BtnSteerLeft
@onready var btn_steer_right: Control = $UILayer/HUDRoot/BottomControls/LeftControlsGroup/LeftPad/BtnSteerRight
@onready var btn_handbrake: Control = $UILayer/HUDRoot/BottomControls/RightControlsGroup/BtnHandbrake
@onready var btn_clutch: Control = $UILayer/HUDRoot/BottomControls/LeftControlsGroup/BtnClutch
@onready var analog_clutch_pedal: Control = $UILayer/HUDRoot/BottomControls/LeftControlsGroup/BtnClutch/AnalogClutch
@onready var btn_gas: Control = $UILayer/HUDRoot/BottomControls/RightControlsGroup/RightPad/BtnGas
@onready var btn_brake: Control = $UILayer/HUDRoot/BottomControls/RightControlsGroup/RightPad/BtnBrake
@onready var btn_reverse: Control = $UILayer/HUDRoot/BottomControls/RightControlsGroup/BtnReverse
@onready var btn_gear_up: Button = $UILayer/HUDRoot/BottomControls/RightControlsGroup/ManualGears/BtnGearUp
@onready var btn_gear_down: Button = $UILayer/HUDRoot/BottomControls/RightControlsGroup/ManualGears/BtnGearDown
@onready var manual_gears_box: Control = $UILayer/HUDRoot/BottomControls/RightControlsGroup/ManualGears

# Tabbed Settings widgets (GAMEPAD tab appears dynamically when a controller is connected!)
@onready var btn_tab_gameplay: Button = $UILayer/SettingsPanel/VBox/TabsBar/BtnTabGameplay
@onready var btn_tab_graphics: Button = $UILayer/SettingsPanel/VBox/TabsBar/BtnTabGraphics
@onready var btn_tab_audio: Button = $UILayer/SettingsPanel/VBox/TabsBar/BtnTabAudio
@onready var btn_tab_gamepad: Button = $UILayer/SettingsPanel/VBox/TabsBar/BtnTabGamepad
@onready var tab_gameplay: Control = $UILayer/SettingsPanel/VBox/TabGameplay
@onready var tab_graphics: Control = $UILayer/SettingsPanel/VBox/TabGraphics
@onready var tab_audio: Control = $UILayer/SettingsPanel/VBox/TabAudio
@onready var tab_gamepad: ScrollContainer = $UILayer/SettingsPanel/VBox/TabGamepad
@onready var lbl_gp_device: Label = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/LblGamepadDevice
@onready var btn_dz_down: Button = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/DeadzoneRow/BtnDzDown
@onready var lbl_dz_val: Label = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/DeadzoneRow/LblDzVal
@onready var btn_dz_up: Button = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/DeadzoneRow/BtnDzUp
@onready var btn_lin_down: Button = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/LinRow/BtnLinDown
@onready var lbl_lin_val: Label = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/LinRow/LblLinVal
@onready var btn_lin_up: Button = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/LinRow/BtnLinUp
@onready var btn_gp_layout: Button = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/BtnGpLayout
@onready var btn_gp_autohide: Button = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/BtnGpAutoHide
@onready var btn_gp_rumble: Button = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/BtnGpRumble
@onready var gp_guide_card: PanelContainer = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/GuideCard
@onready var lbl_gp_guide: Label = $UILayer/SettingsPanel/VBox/TabGamepad/VBox/GuideCard/GuideVBox/LblGpGuide
@onready var btn_sens_down: Button = $UILayer/SettingsPanel/VBox/TabGameplay/SensRow/BtnSensDown
@onready var sens_val_label: Label = $UILayer/SettingsPanel/VBox/TabGameplay/SensRow/LblSensVal
@onready var btn_sens_up: Button = $UILayer/SettingsPanel/VBox/TabGameplay/SensRow/BtnSensUp
@onready var btn_scale_down: Button = $UILayer/SettingsPanel/VBox/TabGameplay/UiScaleRow/BtnScaleDown
@onready var scale_val_label: Label = $UILayer/SettingsPanel/VBox/TabGameplay/UiScaleRow/LblScaleVal
@onready var btn_scale_up: Button = $UILayer/SettingsPanel/VBox/TabGameplay/UiScaleRow/BtnScaleUp
@onready var btn_gearbox_mode: Button = $UILayer/SettingsPanel/VBox/TabGameplay/BtnGearbox
@onready var btn_auto_start: Button = $UILayer/SettingsPanel/VBox/TabGameplay/BtnAutoStart
@onready var btn_gfx_preset: Button = $UILayer/SettingsPanel/VBox/TabGraphics/BtnGfxPreset
@onready var btn_render_scale: Button = $UILayer/SettingsPanel/VBox/TabGraphics/BtnRenderScale
@onready var btn_dynamic_resolution: Button = $UILayer/SettingsPanel/VBox/TabGraphics/BtnDynamicResolution
@onready var btn_anti_aliasing: Button = $UILayer/SettingsPanel/VBox/TabGraphics/BtnAntiAliasing
@onready var btn_shadows: Button = $UILayer/SettingsPanel/VBox/TabGraphics/BtnShadows
@onready var btn_view_dist: Button = $UILayer/SettingsPanel/VBox/TabGraphics/BtnViewDist
@onready var btn_beam_mode: Button = $UILayer/SettingsPanel/VBox/TabGraphics/BtnBeamOverlay
@onready var btn_tire_smoke: Button = $UILayer/SettingsPanel/VBox/TabGraphics/BtnTireSmoke
@onready var btn_skidmarks: Button = $UILayer/SettingsPanel/VBox/TabGraphics/BtnSkidmarks
@onready var vol_slider: HSlider = $UILayer/SettingsPanel/VBox/TabAudio/VolRow/VolSlider
@onready var vol_val_label: Label = $UILayer/SettingsPanel/VBox/TabAudio/VolRow/LblVolVal
@onready var settings_back_btn: Button = $UILayer/SettingsPanel/VBox/BtnBack

# Dynamically discovered catalogs (zero hardcode!)
var VEHICLE_CATALOG: Array = []
var TERRAIN_CATALOG: Array = []

var app_state: AppState = AppState.MENU
var return_state: AppState = AppState.MENU
var selected_terrain_idx: int = 0
var pending_terrain_idx: int = 0
var selected_vehicle_idx: int = 0
var selected_config_idx: int = 0
var pending_vehicle_idx: int = 0
var pending_config_idx: int = 0
var garage_showing_configs: bool = false
var garage_category_filter: String = "all" # "all", "vehicle", "trailer", "prop"
var garage_filter_bar: HBoxContainer = null
var garage_filter_btns: Dictionary = {}
var garage_visible_vehicle_indices: Array = []

# Mod Hub + Global Download Manager + Developer Mode (persisted in user://rixof_settings.cfg)
var developer_mode: bool = false
var _fetching_mod_covers: Dictionary = {}
var modhub_api_url: String = "https://repo-rixof.nyxora.top"
var mod_hub_client: ModHubClient = null
var mod_download_manager: ModDownloadManager = null
var mod_hub_ui: ModHubUI = null
var btn_menu_mods: Button = null
var mods_panel: PanelContainer = null
var mods_list_vbox: VBoxContainer = null
var mods_dev_popup: PanelContainer = null
var btn_mods_dev_toggle: Button = null
var btn_mods_import_zip: Button = null
var lbl_mods_dev_hint: Label = null
var mods_progress_box: PanelContainer = null
var mods_progress_bar: ProgressBar = null
var mods_status_label: Label = null
var _mod_importer: RefCounted = null

# Multiplayer (5-player rooms, RoRnet soft-body sync, Mod Hub auto-sync + local ZIP proxy)
var mp_server_url: String = "https://mp-rixof.nyxora.top"
var mp_nickname: String = ""
var mp_nickname_set: bool = false
var mp_client: MultiplayerClient = null
var mp_ui: MultiplayerUI = null
var about_ui: ABOUT_UI_SCRIPT = null
var btn_menu_about: Button = null
var btn_menu_multiplayer: Button = null

var loaded_terrain_idx: int = -1
var command_row_widgets: Array = []
var couplers_panel: PanelContainer = null
var couplers_scroll: ScrollContainer = null
var couplers_list: VBoxContainer = null
var coupler_row_widgets: Array = []
var couplers_viz_root: Node3D = null
var _coupler_marker_pool: Array = []
var _coupler_link_pool: Array = []
var _coupler_pulse_t: float = 0.0
var _coupler_last_sig: String = ""
var sound_volume: float = 0.80
var _damage_poll_counter: int = 0
var mods_scroll: ScrollContainer = null
var _ui_scroll_target: ScrollContainer = null
var _ui_scroll_touch_id: int = -999
var _ui_scroll_accum: float = 0.0
var _cmd_scroll_touch_id: int = -999
var _cmd_scroll_accum: float = 0.0

# Desktop PC Controls tab & auto-hide touch HUD + Camera Zoom state
var pc_show_touch_hud: bool = false
var _force_desktop_mode: bool = false
var btn_tab_controls: Button = null
var tab_controls: ScrollContainer = null
var btn_pc_touch_hud: Button = null
var pad_guide: VBoxContainer
var pad_guide_layout := -1
const CAM_DIST_MIN := 2.4
const CAM_DIST_MAX := 38.0
var _orbit_touch_positions: Dictionary = {}
var _pinch_prev_dist: float = 0.0

var steering_sensitivity: float = 1.0
var ui_scale_auto: bool = true
var ui_scale_manual: float = 1.0
var ui_scale_effective: float = 1.0
var gearbox_mode: int = 0 # 0=AUTO, 2=MANUAL
var auto_start_engine: bool = true
# 0 = VSync (display refresh rate, no tearing, lowest power on phones)
const FRAME_LIMITS := [0, 30, 60, 120, 240]
var frame_limit := 60
var gauge_anchor := Vector2(0.5, 1.0)
var gauge_zoom := 1.0
var hud_edge_margin := 0.0
var hud_custom_layout: Dictionary = {} # item_id -> {"anchor": Vector2, "scale": float}
var hud_free_layer: Control = null
var _hud_controls_detached: bool = false
var _edge_margin_lbl: Label = null
var gauge_editor: Control

const HUD_LAYOUT_BASE_SIZES := {
	"steer_left": Vector2(158, 126),
	"steer_right": Vector2(158, 126),
	"wheel": Vector2(236, 236),
	"clutch": Vector2(158, 138),
	"gas": Vector2(122, 156),
	"brake": Vector2(134, 124),
	"handbrake": Vector2(122, 68),
	"reverse": Vector2(134, 70),
	"gears": Vector2(134, 138),
	"gauges": Vector2(284, 126),
}
var menu_nav := preload("res://scripts/MenuNavigation.gd").new()

var active_settings_tab: int = 0 # 0=GAMEPLAY, 1=GRAPHICS, 2=AUDIO
var overlay_mode: int = 2
var camera_mode: int = View.ORBIT
var cockpit_index := 0
var rail_position := 0.5
var physics_frozen := false
const PHYSICS_MODES := ["Full", "Lite"]
const PHYSICS_HINTS := [
	"Full 2000 Hz soft-body physics and crash deformation.",
	"Beta: 120 Hz rigid physics with minimal visual damage for weak devices (Cross-Play compatible).",
]
var physics_detail := 0
var _physics_mode_buttons: Array = []
var _physics_mode_hint: Label = null
var btn_gauge_editor: Button = null
var lite_prompt_dismissed: bool = false
var _lite_prompt_panel: PanelContainer = null
var _low_fps_timer: float = 0.0
var _play_warmup_timer: float = 0.0
var keyboard_handbrake := false
var saved_parking_brake := false
var time_scale: float = 1.0
var _startup_ready: bool = false
var _hook_toggle_btn: Button = null
var _hook_last_locked: int = -1
var _tie_toggle_btn: Button = null
var _tie_last_count: int = -1

var cam_orbit_yaw: float = 0.55
var cam_orbit_pitch: float = 0.20
var cam_orbit_dist: float = 5.2
var orbit_heading := 0.0
var orbit_velocity := Vector3.ZERO
var smoothed_cam_target: Vector3 = Vector3.ZERO
var camera_static: bool = true # Static Orbit only (dynamic drift-sway camera permanently removed!)
var btn_camera_style: Button = null
var cam_auto_return: bool = true
var cam_reverse_look: bool = true
var btn_cam_auto_return: Button = null
var btn_cam_reverse_look: Button = null
var _cam_manual_hold: float = 0.0
var _cam_reverse_active: bool = false


# Per-actor visual slots (supports up to 5 simultaneous vehicles!)
var vehicle_slots: Array = []
var texture_cache: Dictionary = {}
var flex_std_shader: Shader
var flex_glass_shader: Shader
var flex_std_low: Shader
var flex_glass_low: Shader
var flex_panes_low: Shader
var _lod_in_cockpit := false
var fallback_body_mat: StandardMaterial3D
var fallback_wheel_mat: StandardMaterial3D
var fallback_beam_mat: StandardMaterial3D
var xray_beam_mat: StandardMaterial3D
var xray_telemetry_panel: PanelContainer = null
var xray_telemetry_label: Label = null

# Lightweight explosion flash effects (zero Light3D light sources!)
var active_blasts: Array = []
var terrain_chunks_root: Node3D = null
var _terrain_chunk_records: Array = [] # [{node, mesh_hi, mesh_lo, center, is_hi}]
var _terrain_lod_counter: int = 0
var water_mesh_inst: MeshInstance3D = null
var _terrain_chunk_radius: float = 360.0
var _is_large_terrain: bool = false
var _terrain_uv_scroll_mats: Array = [] # [{mat: StandardMaterial3D, u: float, v: float}]
# Built-in Live Performance Profiler HUD (visible when Developer Mode is enabled or toggled via F3!)
var profiler_panel: PanelContainer = null
var profiler_label: Label = null
var profiler_overlay_enabled: bool = false
var _prof_phys_ms: float = 0.0
# Physics runs on a worker thread between frames: _process queues the step and kicks it off as the
# last thing in the frame, so it overlaps rendering. Visuals show the previous step's result.
var async_physics := true
var _pending_sim_dt := -1.0
var _prof_vis_ms: float = 0.0
var _prof_fx_ms: float = 0.0
var _prof_hud_ms: float = 0.0
var _prof_frame_ms: float = 16.7
var _prof_measure_enabled: bool = false
const DYNAMIC_TARGETS := [0, 30, 60]
var dynamic_target_fps := 0
var _scale_pressure := 0.0
var _prof_hi_chunks: int = 0
# Graphics settings (zero impact on 2000 Hz soft-body physics!)
const RENDER_SCALE_VALUES := [0.50, 0.65, 0.75, 0.85, 1.00]
const RENDER_SCALE_LABELS := ["50%", "65%", "75%", "85%", "100%"]
const SHADOW_LABELS := ["OFF", "LOW", "HIGH"]
const VIEW_DIST_LABELS := ["VERY NEAR", "NEAR", "MEDIUM", "FAR"]
const VIEW_DIST_FAR := [200.0, 320.0, 420.0, 880.0]
const VIEW_DIST_OBJ_SCALE := [0.35, 0.60, 0.78, 1.00]
const GFX_SCHEMA_VERSION := 2
const GFX_PRESET_LABELS := ["VERY LOW", "LOW", "MEDIUM", "HIGH", "CUSTOM"]
var gfx_preset: int = 3 # 0=VERY LOW, 1=LOW, 2=MEDIUM, 3=HIGH, 4=CUSTOM
var render_scale_idx: int = 4 # 0=50%, 1=65%, 2=75%, 3=85%, 4=100%
var shadow_quality: int = 2 # 0=OFF, 1=LOW, 2=HIGH
const AA_LABELS := ["AUTO", "OFF", "FXAA", "MSAA 2X", "MSAA 4X"]
var aa_mode: int = 0 # 0=AUTO (by preset), 1=OFF, 2=FXAA, 3=MSAA 2X, 4=MSAA 4X
var view_distance_idx: int = 3 # 0=VERY NEAR, 1=NEAR, 2=MEDIUM, 3=FAR
var _has_saved_gfx_settings: bool = false
var tire_smoke_quality: int = 2 # 0=OFF, 1=LOW, 2=MEDIUM, 3=HIGH
var skidmarks_quality: int = 2  # 0=OFF, 1=LOW, 2=MEDIUM, 3=HIGH
const TIME_OF_DAY_LABELS := ["DAY", "SUNSET", "NIGHT"]
const REFLECT_MIRROR_LABELS := ["OFF", "LOW", "MEDIUM", "HIGH"]
var time_of_day: int = 0 # derived phase of time_hours: 0=DAY, 1=SUNSET/DAWN, 2=NIGHT
var time_hours: float = 13.0 # clock time driving the sun, sky and headlights
var time_flow_enabled: bool = false # let the clock run (1 game hour per 2 real minutes)
var _tod_weights: Dictionary = {"dusk": 0.0, "night": 0.0}
var _time_flow_accum: float = 0.0
var slider_time_of_day: HSlider = null
var lbl_time_of_day: Label = null
var btn_time_flow: Button = null
var reflections_quality: int = 2 # 0=OFF, 1=LOW, 2=MEDIUM, 3=HIGH
var mirrors_quality: int = 2 # 0=OFF, 1=LOW, 2=MEDIUM, 3=HIGH
var btn_reflections: Button = null
var btn_mirrors: Button = null
var btn_frame_limit: Button = null
var btn_fog_lights: Button = null
var btn_beacons: Button = null
var _tab_gameplay_scroll: ScrollContainer = null
var _tab_graphics_scroll: ScrollContainer = null
var _tab_audio_scroll: ScrollContainer = null
var _car_reflection_probe: ReflectionProbe = null
var _probe_last_pos: Vector3 = Vector3(1e9, 1e9, 1e9)
var _probe_refresh_timer: float = 0.0
var _probe_force_refresh: bool = true
var _mirror_shader: Shader = null
var _active_videocams: Array = [] # [{vp, cam, mat_name, is_mirror, mat_shader, orig_mats: [{mi, surf, mat}]}]
var _mirror_refresh_accum: float = 0.0
var live_repair_enabled: bool = false # Gameplay toggle: OFF by default!
var _live_repair_holding: bool = false
var _live_repair_auto_timer: float = 0.0
var btn_live_repair: Button = null
var btn_time_of_day: Button = null
const TOUCH_WHEEL_SCRIPT = preload("res://scripts/TouchSteeringWheel.gd")
const PHOTO_WATERMARK_SCRIPT = preload("res://scripts/PhotoWatermarkOverlay.gd")
const STEERING_MODE_LABELS := ["BUTTONS", "WHEEL", "TILT"]
var steering_mode: int = 0 # 0=BUTTONS, 1=WHEEL, 2=TILT
var touch_steering_wheel: Control = null
var _wheel_touch_id: int = -999
var tilt_indicator_panel: PanelContainer = null
var tilt_indicator_bar: ColorRect = null
var _tilt_steer_smooth: float = 0.0
var _sim_tilt_override: float = -99.0
var fire_enabled: bool = true
var show_cockpit_hud_gauges: bool = true
var show_fps_counter: bool = false
var show_vehicle_name: bool = false
var show_damage_counter: bool = true
var btn_show_fps: Button = null
var btn_show_vehicle_name: Button = null
var btn_show_damage_counter: Button = null
var photo_watermark_enabled: bool = true
var tracks_lifetime_idx: int = 1 # 0=30s, 1=60s, 2=3m, 3=INF
var saved_slowmo_scale: float = 0.50 # Quick slow-mo toggle target (defaults to half-speed 0.5x!)
var language_code: String = "en" # "en" or "ru" (auto-detected from OS locale on first launch)
var quick_slowmo_btn: Button = null
var btn_language: Button = null
var btn_steering_mode: Button = null
var btn_fire_enabled: Button = null
var btn_cockpit_gauges: Button = null
var btn_photo_watermark: Button = null
var btn_tracks_lifetime: Button = null
var fc_btn_photo: Button = null
var photo_mode_active: bool = false
var photo_overlay: Control = null
var photo_btn_capture: Button = null
var photo_btn_pause: Button = null
var photo_btn_wm: Button = null
var photo_btn_close: Button = null
var _photo_prev_frozen: bool = false
var photo_watermark_overlay: Control = null
var photo_flash_rect: ColorRect = null
var _photo_flash_timer: float = 0.0
var last_saved_photo_path: String = ""

# 1.2 Features: Live FOV, Advanced Lighting, 3D Acoustics, Procedural Scratches, Tyres & Refuel, Gas Stations
var camera_fov_exterior: float = 65.0
var camera_fov_cockpit: float = 76.0
var light_exposure_scale: float = 1.0 # 0.70..1.35
var light_shadow_dist_idx: int = 1 # 0=NEAR (40m), 1=MEDIUM (75m), 2=FAR (130m)
var light_dynamic_headlights: bool = true
var light_bloom_enabled: bool = true
var scratches_enabled: bool = true
var audio_acoustics_enabled: bool = true
var _last_fpv_window_open: float = 0.0
var _last_cam_dist: float = 5.0
var _last_puncture_events: int = 0
var _procedural_scratch_tex: ImageTexture = null

# Dedicated Camera Settings Tab + Advanced Lighting + Audio Acoustics controls
var btn_tab_camera: Button = null
var tab_camera: VBoxContainer = null
var _tab_camera_scroll: ScrollContainer = null
var lbl_fov_ext: Label = null
var slider_fov_ext: HSlider = null
var lbl_fov_fpv: Label = null
var slider_fov_fpv: HSlider = null
var btn_light_shadow_dist: Button = null
var btn_light_headlights: Button = null
var btn_light_bloom: Button = null
var btn_gfx_scratches: Button = null
var lbl_light_exposure: Label = null
var slider_light_exposure: HSlider = null
var btn_audio_acoustics: Button = null
var btn_slowmo_pause: Button = null

# VehiclePanel Refuel UI + Floating TyresPanel + Map Gas Stations
var _veh_fuel_lbl: Label = null
var _veh_fuel_bar: ProgressBar = null
var _veh_refuel_box: VBoxContainer = null
var tyres_panel: PanelContainer = null
var tyres_scroll: ScrollContainer = null
var tyres_psi_lbl: Label = null
var tyres_psi_slider: HSlider = null
var tyres_wheels_box: VBoxContainer = null
var _tyre_row_widgets: Array[Dictionary] = []

# Crash-Test Dummies (120 Hz C++ Ragdoll Drivers/Passengers, Seatbelt & 6-DOF Dummy Head-Cam)
var dummies_panel: PanelContainer = null
var _dummy_root: Node3D = null
var _dummy_rigs: Dictionary = {} # dummy_id: int -> CrashDummyRig
var _dummy_cached_states: Array = []
var _dummy_cam_id: int = -1
var _selected_dummy_id: int = -1
var _vehicle_dummy_stay_in_cabin: Dictionary = {} # actor_idx: int -> bool (default true = stays inside cabin!)
var _dummy_info_lbl: Label = null
var _dummy_seat_box: VBoxContainer = null
var _dummy_mode_btn: Button = null
var _dummy_cam_btn: Button = null
var _dummy_next_btn: Button = null
var _dummy_sl_x: HSlider = null
var _dummy_sl_y: HSlider = null
var _dummy_sl_z: HSlider = null
var _dummy_off_lbl: Label = null
var _dummy_ui_syncing: bool = false
var _gas_station_positions: Array[Vector3] = []
var _at_gas_station: bool = false
var _gas_prompt_panel: PanelContainer = null
var _gas_prompt_lbl: Label = null
var _headlight_spots: Array[SpotLight3D] = []
var _other_headlight_spots: Array[SpotLight3D] = []
var _tether_mesh_inst: MeshInstance3D = null
var _cable_mesh_inst: MeshInstance3D = null
var _cable_imm: ImmediateMesh = null
var _tether_imm: ImmediateMesh = null
var node_grab_mode: bool = false
var node_grab_mesh_visible: bool = true
var btn_node_grab_mesh: Button = null
var _grab_active: bool = false
var _grab_actor_idx: int = -1
var _grab_node_idx: int = -1
var _grab_dist: float = 6.0
var _grab_touch_id: int = -999
var _grab_strength_pct: int = 100
var _grab_hud_pill: PanelContainer = null
var _grab_hud_lbl: Label = null
var _grab_ctrl_override: bool = false
var _status_feed_box: VBoxContainer = null
var _status_feed_extras: Array[Dictionary] = []
var _horn_key_held: bool = false
var _last_blinker_ui_state: int = -1
var _hud_frame_counter: int = 0
var _last_hud_spd: float = -999.0
var _last_hud_rpm: float = -999.0
var _last_hud_gear: String = ""
var _last_clutch_ui: float = -1.0
var _last_gas_ui: float = -1.0
var _last_gas_ui_active: bool = false
var _last_brake_ui: float = -1.0
var _last_brake_ui_active: bool = false
var analog_pedals: bool = false
var btn_analog_pedals: Button = null
var analog_gas_pedal: Control = null
var analog_brake_pedal: Control = null
var _touch_gas_id: int = -999
var _touch_gas_val: float = 0.0
var _touch_brake_id: int = -999
var _touch_brake_val: float = 0.0
var _last_clutch_ui_active: bool = false

# Card button references for BeamNG selector highlight
var map_card_panels: Array = []
var vehicle_card_panels: Array = []

# Multi-touch + Analog Clutch + Gamepad state
var active_touches: Dictionary = {}
var _gear_touch_ids: Dictionary = {}
var _touch_clutch_id: int = -999
var _touch_clutch_val: float = 0.0
var _gp_clutch_val: float = 0.0
var gamepad_deadzone: float = 0.10
var gamepad_linearity: float = 1.4
var gamepad_layout: int = 0 # 0=STANDARD (B/X Gears, LB Clutch), 1=BUMPERS (RB/LB Gears, R-Stick Y Clutch)
var gamepad_auto_hide_touch: bool = true
var gamepad_rumble: bool = true
var using_gamepad_hud: bool = false
var _sim_gamepad_connected: bool = false
var _sim_gamepad_name: String = ""
var _last_impact_broken: int = 0
var is_reverse_engaged: bool = false
var last_frame_time_ms: float = 0.0

# Free Camera (camera_mode == View.FREE) + Precision Vehicle Lift / Place (RoR Backspace-style)
const FREECAM_SPEEDS := [12.0, 36.0, 95.0]
const FREECAM_SPEED_LABELS := ["1x", "3x", "8x"]
var freecam_pos: Vector3 = Vector3.ZERO
var freecam_yaw: float = 0.0
var freecam_pitch: float = -0.15
var freecam_speed_idx: int = 1
var _pending_spawn_at_freecam: bool = false
var _pending_spawn_pos: Vector3 = Vector3.ZERO
var _pending_spawn_yaw: float = 0.0

var move_vehicle_mode: bool = false
var _move_car_saved_pos: Vector3 = Vector3.ZERO
var _move_car_saved_yaw: float = 0.0
var _move_car_fine_mode: bool = false
var _joystick_touch_id: int = -999

# Dynamically built sandbox overlays (Free Cam + Lift/Place + HUD Toast)
var freecam_overlay: Control = null
var fc_joystick: Control = null
var fc_right_pad: Control = null
var fc_btn_tp_car: Button = null
var fc_btn_up: PanelContainer = null
var fc_btn_down: PanelContainer = null
var fc_btn_speed: Button = null
var fc_btn_return: Button = null

var move_car_overlay: Control = null
var mv_joystick: Control = null
var mv_right_grid: Control = null
var mv_btn_up: PanelContainer = null
var mv_btn_down: PanelContainer = null
var mv_btn_rot_l: PanelContainer = null
var mv_btn_rot_r: PanelContainer = null
var mv_btn_fine: Button = null
var mv_action_bar: PanelContainer = null

var hud_toast_panel: PanelContainer = null
var hud_toast_label: Label = null
var _hud_toast_timer: float = 0.0

func _read_asset_text(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_warning("Missing asset: " + path)
		return ""
	return f.get_as_text()

func _read_json_dict(path: String) -> Dictionary:
	var txt := _read_asset_text(path)
	if txt.is_empty():
		return {}
	var parsed = JSON.parse_string(txt)
	return parsed if parsed is Dictionary else {}

func _load_texture(path: String) -> Texture2D:
	if path.is_empty():
		return null
	if texture_cache.has(path):
		return texture_cache[path]
	var tex: Texture2D = null
	if ResourceLoader.exists(path):
		var res := ResourceLoader.load(path)
		if res is Texture2D:
			tex = res
	if tex == null and FileAccess.file_exists(path):
		var bytes := FileAccess.get_file_as_bytes(path)
		if not bytes.is_empty():
			var img := Image.new()
			var ok := ERR_CANT_OPEN
			var low := path.to_lower()
			if low.ends_with(".png"):
				ok = img.load_png_from_buffer(bytes)
			elif low.ends_with(".jpg") or low.ends_with(".jpeg"):
				ok = img.load_jpg_from_buffer(bytes)
			if ok == OK:
				img.generate_mipmaps()
				tex = ImageTexture.create_from_image(img)
	if tex != null:
		texture_cache[path] = tex
	return tex

func _resolve_tex_png(tex_dir: String, raw_name: String) -> Texture2D:
	var clean := raw_name.strip_edges()
	if clean.is_empty() or clean == "-":
		return null
	if clean.begins_with("res://") or clean.begins_with("user://"):
		return _load_texture(clean)
	var stem := clean.get_basename()
	var direct := tex_dir.path_join(stem + ".png")
	var tex := _load_texture(direct)
	if tex != null:
		return tex
	# Case-insensitive lookup inside vehicle tex_dir (Linux/Android filesystems are case-sensitive)
	if not tex_dir.is_empty() and DirAccess.dir_exists_absolute(tex_dir):
		var want_low := (stem + ".png").to_lower()
		var da := DirAccess.open(tex_dir)
		if da != null:
			da.list_dir_begin()
			var fn := da.get_next()
			while not fn.is_empty():
				if not da.current_is_dir() and fn.to_lower() == want_low:
					da.list_dir_end()
					return _load_texture(tex_dir.path_join(fn))
				fn = da.get_next()
			da.list_dir_end()
	# Fallback to bundled upstream RoR shared textures (res://assets/ror_shared/textures/)
	var shared_p := ModImporter.find_shared_texture_path(clean)
	if not shared_p.is_empty():
		return _load_texture(shared_p)
	return null

func _discover_catalogs() -> void:
	VEHICLE_CATALOG.clear()
	TERRAIN_CATALOG.clear()

	var idx := _read_json_dict("res://assets/catalog_index.json")

	var append_vehicle_manifest := func(mpath: String, vdir: String, fallback_id: String, is_user: bool) -> void:
		var m := _read_json_dict(mpath)
		if m.is_empty():
			return
		# Some bundled models are licensed for official builds only and are not in the public
		# repository; skip the vehicle when they were not supplied at build time.
		var req_file := str(m.get("requires_file", ""))
		if not req_file.is_empty() and not (FileAccess.file_exists(vdir.path_join(req_file)) or ResourceLoader.exists(vdir.path_join(req_file))):
			print("[Catalog] %s skipped: %s not present (official builds only)" % [str(m.get("id", fallback_id)), req_file])
			return
		var extra_mats: Dictionary = m.get("extra_materials", {})
		var raw_configs: Array = m.get("configs", [])
		var configs_list: Array = []
		if raw_configs.is_empty():
			raw_configs = [m]
		for cfg in raw_configs:
			var prev_rel: String = str(cfg.get("preview", m.get("preview", "")))
			if prev_rel.is_empty() or not (FileAccess.file_exists(vdir.path_join(prev_rel)) or ResourceLoader.exists(vdir.path_join(prev_rel))):
				prev_rel = str(m.get("preview", ""))
			var dt_s: String = str(cfg.get("drivetrain", m.get("drivetrain", "2WD")))
			var cfg_cat_raw: String = str(cfg.get("category", m.get("category", ""))).to_lower()
			var cfg_cat: String = "vehicle"
			if cfg_cat_raw == "prop" or dt_s == "PROP":
				cfg_cat = "prop"
			elif cfg_cat_raw == "trailer" or dt_s == "TRAILER":
				cfg_cat = "trailer"
			configs_list.append({
				"id": str(cfg.get("id", m.get("id", "cfg"))),
				"label": str(cfg.get("name", m.get("name", "RoR Vehicle"))),
				"description": str(cfg.get("description", m.get("description", ""))),
				"description_ru": str(cfg.get("description_ru", m.get("description_ru", ""))),
				"category": cfg_cat,
				"dir": vdir,
				"path": vdir.path_join(str(cfg.get("truck_file", m.get("truck_file", "")))),
				"mesh_dir": vdir.path_join("meshes"),
				"tex_dir": vdir.path_join("textures"),
				"meshes": cfg.get("meshes", m.get("meshes", [])),
				"extra_materials": extra_mats,
				"submesh_material": str(cfg.get("submesh_material", m.get("submesh_material", ""))),
				"preview": vdir.path_join(prev_rel) if not prev_rel.is_empty() else "",
				"has_flexbodies": bool(cfg.get("has_flexbodies", m.get("has_flexbodies", false))),
				"engine_type": str(cfg.get("engine_type", m.get("engine_type", "Gasoline"))),
				"engine_type_ru": str(cfg.get("engine_type_ru", m.get("engine_type_ru", ""))),
				"drivetrain": dt_s,
				"torque_nm": float(cfg.get("torque_nm", m.get("torque_nm", 200.0))),
				"idle_rpm": int(cfg.get("idle_rpm", m.get("idle_rpm", 800))),
				"max_rpm": int(cfg.get("max_rpm", m.get("max_rpm", 5500))),
				"gears": int(cfg.get("gears", m.get("gears", 5))),
				"est_top_speed_kmh": int(cfg.get("est_top_speed_kmh", m.get("est_top_speed_kmh", 180))),
				"approx_mass_kg": int(cfg.get("approx_mass_kg", m.get("approx_mass_kg", 1500))),
				"node_count": int(cfg.get("node_count", m.get("node_count", 0))),
				"beam_count": int(cfg.get("beam_count", m.get("beam_count", 0))),
				"command_count": int(cfg.get("command_count", m.get("command_count", 0))),
				"sounds": cfg.get("sounds", m.get("sounds", {})),
				"cam_dist": float(cfg.get("cam_dist", m.get("cam_dist", 5.5))),
				"cam_height": float(cfg.get("cam_height", m.get("cam_height", 1.7))),
				"default_overlay": int(cfg.get("default_overlay", m.get("default_overlay", 2))),
			})
		var fam_prev: String = str(m.get("preview", ""))
		var fam_cat_raw: String = str(m.get("category", "")).to_lower()
		var fam_cat: String = str(configs_list[0].get("category", "vehicle"))
		if fam_cat_raw == "prop":
			fam_cat = "prop"
		elif fam_cat_raw == "trailer":
			fam_cat = "trailer"
		elif fam_cat_raw == "vehicle":
			fam_cat = "vehicle"
		var fam_label: String = str(m.get("name", "RoR Vehicle"))
		if is_user:
			# Auto-clean legacy '.zip.part' download names from older installs using modhub_meta title or first config name!
			if fam_label.to_lower().find(".part") != -1 or fam_label.to_lower().find(".zip") != -1 or fam_label.to_lower().begins_with("mod "):
				var hm_n := _read_json_dict(vdir.path_join("modhub_meta.json"))
				var better_name := str(hm_n.get("title", "")).strip_edges()
				if better_name.is_empty() and not configs_list.is_empty():
					better_name = str(configs_list[0].get("label", "")).strip_edges()
				if not better_name.is_empty():
					fam_label = better_name
			# Prefer real curated ModHub cover (hub_cover.png), or upgrade old 384x256 white 3D stubs to crisp drawn placeholder!
			var hc_path := vdir.path_join("hub_cover.png")
			if FileAccess.file_exists(hc_path) and (fam_prev.is_empty() or fam_prev == "preview.png"):
				fam_prev = "hub_cover.png"
			elif not FileAccess.file_exists(hc_path) and FileAccess.file_exists(vdir.path_join("modhub_meta.json")) and mod_hub_client != null and DisplayServer.get_name() != "headless":
				var cap_id := str(m.get("id", fallback_id))
				if not _fetching_mod_covers.has(cap_id):
					var hm_dict := _read_json_dict(vdir.path_join("modhub_meta.json"))
					var hm_url := str(hm_dict.get("primary_image_url", hm_dict.get("thumbnail_url", "")))
					if not hm_url.is_empty():
						_fetching_mod_covers[cap_id] = true
						var cap_dir := vdir
						mod_hub_client.fetch_image_async(hm_url, func(tex: Texture2D):
							if tex != null and tex.get_image() != null and not tex.get_image().is_empty():
								var himg := tex.get_image().duplicate()
								if himg.save_png(cap_dir.path_join("hub_cover.png")) == OK:
									texture_cache.erase(cap_dir.path_join("hub_cover.png"))
									_save_mod_preview_image(himg, cap_dir, cap_id)
									reload_catalogs_live()
						)
			elif fam_prev == "preview.png" and not FileAccess.file_exists(hc_path):
				# Retroactively upgrade legacy 384x256 untextured white 3D stubs into the sleek 512x288 drawn Rixof placeholder!
				var p_full := vdir.path_join("preview.png")
				if FileAccess.file_exists(p_full) and int(m.get("preview_v", 0)) < 2:
					var old_img := Image.load_from_file(p_full)
					if old_img != null and old_img.get_width() == 384 and old_img.get_height() == 256:
						_save_mod_preview_image(_render_procedural_fallback_preview(fam_label, fam_cat), vdir, str(m.get("id", fallback_id)))
		VEHICLE_CATALOG.append({
			"id": str(m.get("id", fallback_id)),
			"label": fam_label,
			"category": fam_cat,
			"is_user_mod": is_user,
			"dir": vdir,
			"preview": vdir.path_join(fam_prev) if not fam_prev.is_empty() else str(configs_list[0].get("preview", "")),
			"configs": configs_list,
		})

	var append_terrain_manifest := func(mpath: String, tdir: String, fallback_id: String, is_user: bool) -> void:
		var m := _read_json_dict(mpath)
		if m.is_empty():
			return
		var prev_rel := str(m.get("preview", ""))
		if is_user and FileAccess.file_exists(tdir.path_join("hub_cover.png")):
			prev_rel = "hub_cover.png"
		TERRAIN_CATALOG.append({
			"id": str(m.get("id", fallback_id)),
			"name": str(m.get("name", "RoR Terrain")),
			"name_ru": str(m.get("name_ru", "")),
			"author": str(m.get("author", "Rigs of Rods")),
			"description": str(m.get("description", "")),
			"description_ru": str(m.get("description_ru", "")),
			"type": str(m.get("type", "proving_ground")),
			"is_user_mod": is_user,
			"dir": tdir,
			"world_size": m.get("world_size", [512.0, 1.0, 512.0]),
			"start_pos": m.get("start_pos", [256.0, 5.0, 256.0]),
			"gravity": float(m.get("gravity", -9.807)),
			"has_water": bool(m.get("has_water", false)),
			"water_line": float(m.get("water_line", 0.0)),
			"water_bottom_line": float(m.get("water_bottom_line", -9999.0)),
			"ambient_color": m.get("ambient_color", []),
			"sky_color": m.get("sky_color", []),
			"caelum_cfg": str(m.get("caelum_cfg", "")),
			"sandstorm_cubemap": str(m.get("sandstorm_cubemap", "")),
			"sight_range": float(m.get("sight_range", 2500.0)),
			"heightmap": tdir.path_join(str(m.get("heightmap", ""))) if not str(m.get("heightmap", "")).is_empty() else "",
			"heightmap_r16": tdir.path_join(str(m.get("heightmap_r16", ""))) if not str(m.get("heightmap_r16", "")).is_empty() else "",
			"heightmap_size": m.get("heightmap_size", [0, 0]),
			"ground_map": tdir.path_join(str(m.get("ground_map", ""))) if not str(m.get("ground_map", "")).is_empty() else "",
			"ground_map_size": m.get("ground_map_size", [0, 0]),
			"ground_palette": m.get("ground_palette", []),
			"terrain_splat": m.get("terrain_splat", {}),
			"grass_layers": m.get("grass_layers", []),
			"map_bounds": m.get("map_bounds", []),
			"scripts": m.get("scripts", []),
			"preview": tdir.path_join(prev_rel) if not prev_rel.is_empty() else "",
			"materials": m.get("materials", {}),
			"objects": m.get("objects", []),
			"entities": m.get("entities", []),
		})

	for vref in idx.get("vehicles", []):
		append_vehicle_manifest.call(str(vref.get("manifest", "")), str(vref.get("dir", "")), str(vref.get("id", "vehicle")), false)

	for tref in idx.get("terrains", []):
		append_terrain_manifest.call(str(tref.get("manifest", "")), str(tref.get("dir", "")), str(tref.get("id", "terrain")), false)

	# Also discover all user-imported mods (vehicles AND maps!) from user://mods/installed_mods.json (live without restart!)
	for umod in MOD_IMPORTER_SCRIPT.load_installed_mods():
		var u_man: String = str(umod.get("manifest", ""))
		var u_dir: String = str(umod.get("dir", ""))
		var u_cat: String = str(umod.get("category", "")).to_lower()
		var is_map := (u_cat == "map") or u_man.ends_with("terrain.json") or (not u_dir.is_empty() and FileAccess.file_exists(u_dir.path_join("terrain.json")))
		if is_map:
			var t_man := u_man if not u_man.is_empty() and FileAccess.file_exists(u_man) else u_dir.path_join("terrain.json")
			if FileAccess.file_exists(t_man):
				append_terrain_manifest.call(t_man, u_dir, str(umod.get("id", "user_map")), true)
		elif not u_man.is_empty() and FileAccess.file_exists(u_man):
			append_vehicle_manifest.call(u_man, u_dir, str(umod.get("id", "user_mod")), true)

func _ready() -> void:
	terrain_chunks_root = Node3D.new()
	terrain_chunks_root.name = "TerrainChunksRoot"
	add_child(terrain_chunks_root)
	_setup_shaders()
	_load_persistent_settings()
	_apply_safe_area_and_theme()
	_build_sandbox_overlays()
	_build_garage_filters_and_mods_ui()
	_build_multiplayer_ui()
	_build_about_ui()
	_build_pc_controls_tab()
	_build_display_controls()
	_build_profiler_overlay()
	_setup_base_materials()
	_connect_ui_signals()
	_init_free_hud_layout_controls()
	Input.joy_connection_changed.connect(_on_joy_connection_changed)
	get_viewport().size_changed.connect(_apply_hud_scale)
	_refresh_gamepad_presence()
	_apply_hud_scale()
	Loc.apply_tree(self)
	if boot_splash != null and hardware_notice != null:
		boot_splash.finished.connect(func(): hardware_notice.show_notice(), CONNECT_ONE_SHOT)
	_set_app_state(AppState.MENU)

	# On headless test runs, finish startup synchronously so scene tests can query sim_node immediately.
	# On Android / Desktop UI, defer heavy world & vehicle initialization until after frame 1 renders
	# so the OS / Godot boot splash dismisses immediately and never hangs on splash_rixof.png.
	if DisplayServer.get_name() == "headless":
		_complete_deferred_startup()
	else:
		call_deferred("_complete_deferred_startup")

func _complete_deferred_startup() -> void:
	if _startup_ready:
		return
	_discover_catalogs()

	# Default to MEDIUM preset on Android (85% 3D render scale, crisp native HUD, single-pass 42m shadows)
	# and HIGH preset on Desktop unless the user saved custom graphics settings.
	if _has_saved_gfx_settings:
		if tire_effects != null:
			tire_effects.set_smoke_quality(tire_smoke_quality)
			tire_effects.set_skid_quality(skidmarks_quality)
		_apply_graphics_settings()
	else:
		_apply_graphics_preset(2 if OS.get_name() == "Android" else 3)

	if sim_node == null or not sim_node.has_method("init_world"):
		push_error("Rixof: RoRSimulationNode GDExtension failed to load!")
		_show_hud_toast("PHYSICS LIBRARY LOAD ERROR — REINSTALL APK", 8.0)
		_startup_ready = true
		return

	var gm_cfg := _read_asset_text("res://assets/config/ground_models.cfg")
	if gm_cfg.is_empty():
		gm_cfg = _read_asset_text("res://assets/config/simple2_groundmodel.cfg")
	var tq_cfg := _read_asset_text("res://assets/config/torque_models.cfg")
	var in_cfg := _read_asset_text("res://assets/config/inertia_models.cfg")
	sim_node.init_world(gm_cfg, tq_cfg, in_cfg)
	var th_cfg := _read_asset_text("res://assets/config/engine_thermal.cfg")
	if not th_cfg.is_empty() and sim_node.has_method("load_thermal_config"):
		sim_node.load_thermal_config(th_cfg)

	selected_terrain_idx = clampi(selected_terrain_idx, 0, max(0, TERRAIN_CATALOG.size() - 1))
	_load_selected_terrain()
	selected_vehicle_idx = clampi(selected_vehicle_idx, 0, max(0, VEHICLE_CATALOG.size() - 1))
	_load_initial_vehicle()
	if sim_node.get_vehicle_count() <= 0 and not VEHICLE_CATALOG.is_empty():
		# Fallback to default built-in vehicle if saved user mod failed to parse
		selected_vehicle_idx = 0
		selected_config_idx = 0
		_load_initial_vehicle()
	if sim_node.get_vehicle_count() > 0:
		sim_node.step_exact_substeps(700)
		_update_all_vehicle_visuals()

	_build_selector_cards()
	_refresh_settings_labels()
	Loc.apply_tree(self)
	_startup_ready = true
	_set_app_state(AppState.MENU)

func _setup_shaders() -> void:
	flex_std_shader = Shader.new()
	flex_std_shader.code = FLEX_STANDARD_SHADER_CODE
	flex_glass_shader = Shader.new()
	flex_glass_shader.code = FLEX_GLASS_SHADER_CODE
	# Separate programs let the driver omit expensive branches entirely on low presets.
	flex_std_low = Shader.new()
	flex_std_low.code = "#define LOW_DETAIL\n" + FLEX_STANDARD_SHADER_CODE
	flex_glass_low = Shader.new()
	flex_glass_low.code = "#define LOW_DETAIL\n" + FLEX_GLASS_SHADER_CODE
	flex_panes_low = Shader.new()
	flex_panes_low.code = "#define LOW_DETAIL\n#define PAIRED_PANES\n" + FLEX_GLASS_SHADER_CODE

func _apply_vehicle_material_quality(slot: Dictionary) -> void:
	var low := gfx_preset <= 1
	for rim: MeshInstance3D in slot.rim_instances:
		# Godot chooses indices from projected size, independently for each camera.
		rim.lod_bias = 0.30 if gfx_preset == 0 else (0.50 if low else 1.0)
	for mat: StandardMaterial3D in slot.matte_mats:
		mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS if low else BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
		mat.diffuse_mode = BaseMaterial3D.DIFFUSE_LAMBERT if low else BaseMaterial3D.DIFFUSE_BURLEY
		mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED if low else BaseMaterial3D.SPECULAR_SCHLICK_GGX
	for sm: ShaderMaterial in slot.get("shader_mats", []):
		var target: Shader
		if sm.shader == flex_std_shader or sm.shader == flex_std_low:
			target = flex_std_low if low else flex_std_shader
			# Mobile has no opaque depth prepass. Fill depth with the outer panels first.
			sm.render_priority = (-3 if sm in slot.paintable_mats else -2) if low else 0
			sm.set_shader_parameter("fast_shading", gfx_preset <= 2)
		elif sm.shader == flex_glass_shader or sm.shader == flex_glass_low or sm.shader == flex_panes_low:
			target = flex_glass_shader
			if low:
				target = flex_panes_low if sm.has_meta("paired_panes") else flex_glass_low
		else:
			continue
		# Keep the same material and uniforms (paint, damage textures and lights).
		if sm.shader != target:
			sm.shader = target
		sm.set_shader_parameter("scratches_enabled", 1.0 if scratches_enabled else 0.0)

func _style_panel(panel: PanelContainer, bg: Color, _border: Color, radius: int = 2, pad_h: int = 18, pad_v: int = 14, _border_w: int = 0) -> void:
	var use_bg := bg
	if bg.a > 0.01:
		# Unify onto strict Graphite (#14161A) / Asphalt (#1E2228) industrial palette
		var lum := bg.r * 0.299 + bg.g * 0.587 + bg.b * 0.114
		use_bg = RixofUI.asphalt(clampf(bg.a, 0.84, 0.96)) if lum >= 0.105 else RixofUI.graphite(clampf(bg.a, 0.82, 0.94))
	panel.add_theme_stylebox_override("panel", RixofUI.box(use_bg, clampi(radius, 0, 3), pad_h, pad_h, pad_v, pad_v))

func _style_button(btn: Button, bg: Color, _hover: Color, radius: int = 2, pad_h: int = 14, pad_v: int = 8) -> void:
	var is_accent := (bg.r > 0.72 and bg.g > 0.30 and bg.b < 0.26)
	var is_danger := (bg.r > 0.55 and bg.g < 0.30 and bg.b < 0.30)
	var use_bg := RixofUI.COL_ACCENT if is_accent else (RixofUI.COL_RED if is_danger else RixofUI.COL_ASPHALT)
	var use_h := RixofUI.COL_ACCENT_HOVER if is_accent else (RixofUI.COL_RED_HOVER if is_danger else RixofUI.COL_ASPHALT_HOVER)
	if bg.a <= 0.05:
		use_bg = Color(0.0, 0.0, 0.0, 0.0)
	elif not is_accent and not is_danger and bg.a < 0.55:
		use_bg = RixofUI.graphite(bg.a)
	RixofUI.style_button(btn, use_bg, use_h, clampi(radius, 0, 3), pad_h, pad_v, is_accent)
	btn.focus_mode = Control.FOCUS_NONE if btn in [cam_btn, radial_btn, reset_btn, pause_btn, menu_btn, switch_car_btn, slowmo_btn, signals_btn, quick_slowmo_btn] else Control.FOCUS_ALL

func _style_topbar_btn(btn: Button, active: bool = false, is_radial: bool = false) -> void:
	if btn == null:
		return
	var tl := 3 if is_radial else 0
	var bl := 3 if is_radial else 0
	var pad_h := 10 if is_radial else 11
	var bg := RixofUI.COL_ACCENT if (is_radial or active) else Color(0.0, 0.0, 0.0, 0.0)
	var hov := RixofUI.COL_ACCENT_HOVER if (is_radial or active) else RixofUI.COL_ASPHALT
	var prs := RixofUI.COL_ACCENT_PRESSED if (is_radial or active) else RixofUI.COL_ASPHALT_HOVER
	var dis := Color(0.0, 0.0, 0.0, 0.0)
	btn.add_theme_stylebox_override("normal", RixofUI.box_corners(bg, tl, 0, 0, bl, pad_h, pad_h, 4, 4))
	btn.add_theme_stylebox_override("hover", RixofUI.box_corners(hov, tl, 0, 0, bl, pad_h, pad_h, 4, 4))
	btn.add_theme_stylebox_override("pressed", RixofUI.box_corners(prs, tl, 0, 0, bl, pad_h, pad_h, 4, 4))
	btn.add_theme_stylebox_override("focus", RixofUI.box_corners(hov, tl, 0, 0, bl, pad_h, pad_h, 4, 4))
	btn.add_theme_stylebox_override("disabled", RixofUI.box_corners(dis, tl, 0, 0, bl, pad_h, pad_h, 4, 4))
	var fg := RixofUI.COL_TEXT_DARK if (is_radial or active) else RixofUI.COL_TEXT
	btn.add_theme_color_override("font_color", fg)
	btn.add_theme_color_override("font_hover_color", fg)
	btn.add_theme_color_override("font_pressed_color", fg)
	btn.add_theme_color_override("font_disabled_color", RixofUI.COL_TEXT_MUTED)
	var ic := btn.get_node_or_null("Icon")
	if ic != null and "icon_color" in ic:
		ic.icon_color = fg
		ic.queue_redraw()
	btn.focus_mode = Control.FOCUS_NONE

func _rebuild_topbar_separators() -> void:
	if action_pill == null:
		return
	var ahb := action_pill.get_node_or_null("HBox") as HBoxContainer
	if ahb == null:
		return
	ahb.add_theme_constant_override("separation", 0)
	for ch in ahb.get_children():
		if ch is VSeparator:
			ahb.remove_child(ch)
			ch.queue_free()
	var btns: Array[Control] = []
	for ch in ahb.get_children():
		if ch is Button:
			btns.append(ch as Control)
	for i in range(btns.size() - 1):
		var sep := RixofUI.make_vsep(0.12)
		sep.name = "Sep_%d" % i
		ahb.add_child(sep)
		ahb.move_child(sep, btns[i].get_index() + 1)
		# Keep separator hidden when its adjacent button is hidden (e.g. BtnSwitchCar with 1 car)
		sep.visible = btns[i].visible and btns[i + 1].visible

func _sync_topbar_separators_visibility() -> void:
	if action_pill == null:
		return
	var ahb := action_pill.get_node_or_null("HBox") as HBoxContainer
	if ahb == null:
		return
	var children := ahb.get_children()
	var seen_visible_btn := false
	for i in range(children.size()):
		var ch := children[i] as Control
		if ch is Button:
			if ch.visible:
				seen_visible_btn = true
		elif ch is VSeparator:
			var has_next_visible := false
			for j in range(i + 1, children.size()):
				var nxt := children[j] as Control
				if nxt is Button and nxt.visible:
					has_next_visible = true
					break
				elif nxt is VSeparator:
					break
			ch.visible = seen_visible_btn and has_next_visible

func _style_pad(pad: PanelContainer, radius: int = 3, _border_col: Color = Color(0, 0, 0, 0)) -> void:
	# Light translucent mobile touch pad (0.34 alpha idle, zero perimeter borders!)
	pad.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.34), clampi(radius, 0, 3), 6, 6, 6, 6))

func _apply_safe_area_margins() -> void:
	# Respect Android display cutouts (camera notch / punch-hole / rounded corners / gesture bar)
	# using the REAL expanded viewport size so 20:9 / 21:9 phones map cutout insets accurately!
	var safe := DisplayServer.get_display_safe_area()
	var win_sz := DisplayServer.window_get_size()
	var vp_sz := get_viewport().get_visible_rect().size
	if vp_sz.x < 100.0 or vp_sz.y < 100.0:
		vp_sz = Vector2(1280.0, 720.0)
	var left_m := 18.0
	var right_m := 18.0
	var top_m := 14.0
	var bottom_m := 18.0
	var safe_right_inset := 0.0
	var safe_left_inset := 0.0
	if win_sz.x > 0 and win_sz.y > 0 and safe.size.x > 0 and safe.size.y > 0:
		var scale_x := vp_sz.x / float(win_sz.x)
		var scale_y := vp_sz.y / float(win_sz.y)
		safe_left_inset = maxf(0.0, float(safe.position.x) * scale_x)
		safe_right_inset = maxf(0.0, float(win_sz.x - (safe.position.x + safe.size.x)) * scale_x)
		left_m = maxf(left_m, safe_left_inset + 12.0)
		right_m = maxf(right_m, safe_right_inset + 12.0)
		top_m = maxf(top_m, float(safe.position.y) * scale_y + 12.0)
		bottom_m = maxf(bottom_m, float(win_sz.y - (safe.position.y + safe.size.y)) * scale_y + 14.0)

	hud_root.offset_left = left_m + hud_edge_margin
	hud_root.offset_right = -(right_m + hud_edge_margin)
	hud_root.offset_top = top_m
	hud_root.offset_bottom = -(bottom_m + hud_edge_margin * 0.75)

	# Pin TopBar strictly flush to the RIGHT viewport edge (offset_right = 0 relative to viewport)
	# with neat top margin (14px + safe top) and internal safe-area right padding on notched screens!
	if top_bar != null:
		top_bar.offset_left = 0.0
		top_bar.offset_right = right_m + hud_edge_margin
	if action_pill != null:
		var r_pad := int(round(safe_right_inset))
		action_pill.add_theme_stylebox_override("panel", RixofUI.box_corners(RixofUI.graphite(0.88), 3, 0, 0, 3, 0, r_pad, 0, 0))
	for right_drawer in [slowmo_dropdown, signals_dropdown, vehicle_panel, commands_panel, couplers_panel]:
		if right_drawer != null and right_drawer is Control:
			(right_drawer as Control).offset_right = right_m + hud_edge_margin
	# MainMenuPanel flush to LEFT edge from top to bottom (0px radius, safe-area aware inner padding)
	if main_menu_panel != null:
		var m_pad_l := int(round(28.0 + safe_left_inset))
		main_menu_panel.offset_left = 0.0
		main_menu_panel.offset_top = 0.0
		main_menu_panel.offset_bottom = 0.0
		main_menu_panel.offset_right = 348.0 + safe_left_inset
		main_menu_panel.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.88), 0, m_pad_l, 24, 24, 24))

func _apply_safe_area_and_theme() -> void:
	# Apply global industrial theme across UILayer (excluding BootSplashOverlay!)
	var ui_theme := RixofUI.get_theme()
	for child in ui_layer.get_children():
		if child is Control and child.name != "BootSplashOverlay":
			(child as Control).theme = ui_theme

	_apply_safe_area_margins()

	_style_panel(gp_guide_card, RixofUI.COL_ASPHALT, Color.TRANSPARENT, 2, 12, 10, 0)
	_style_panel(map_selector_panel, RixofUI.graphite(0.92), Color.TRANSPARENT, 2, 22, 18, 0)
	_style_panel(vehicle_selector_panel, RixofUI.graphite(0.92), Color.TRANSPARENT, 2, 22, 18, 0)
	_style_panel(specs_panel, RixofUI.COL_ASPHALT, Color.TRANSPARENT, 2, 14, 12, 0)
	_style_panel(settings_panel, RixofUI.graphite(0.92), Color.TRANSPARENT, 2, 24, 20, 0)
	_style_panel(pause_panel, RixofUI.graphite(0.92), Color.TRANSPARENT, 2, 24, 20, 0)
	for modal_p in [map_selector_panel, vehicle_selector_panel, settings_panel, pause_panel]:
		RixofUI.add_edge_accent(modal_p, "top", RixofUI.COL_ACCENT, 3.0)

	# Industrial HUD TopBar: flat graphite StatusPill + monolithic right-docked ActionPill
	status_pill.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.84), 2, 10, 14, 6, 6))
	damage_panel.add_theme_stylebox_override("panel", RixofUI.box(Color(0, 0, 0, 0), 0, 0, 0, 0, 0))
	for drawer in [slowmo_dropdown, signals_dropdown, vehicle_panel, commands_panel]:
		drawer.add_theme_stylebox_override("panel", RixofUI.box_corners(RixofUI.graphite(0.92), 2, 0, 0, 2, 14, 14, 12, 12))
		RixofUI.add_edge_accent(drawer, "top", RixofUI.COL_ACCENT, 3.0)

	# Tabular monospace typography on all live numeric HUD readouts
	RixofUI.apply_mono(telemetry_label, false)
	RixofUI.apply_mono(damage_badge, true)
	RixofUI.apply_mono(slowmo_btn, true)
	RixofUI.apply_mono(switch_car_btn, true)
	RixofUI.apply_mono(slowmo_label, true)
	var author_badge := main_menu_panel.get_node_or_null("VBox/AuthorBadge") as Control
	if author_badge != null:
		RixofUI.apply_mono(author_badge, true)

	var accent := RixofUI.COL_ACCENT
	var accent_h := RixofUI.COL_ACCENT_HOVER
	var neutral := RixofUI.COL_ASPHALT
	var neutral_h := RixofUI.COL_ASPHALT_HOVER

	# Main Menu: primary amber PLAY + frameless transparent sidebar items with 3px hover accent bar
	RixofUI.style_accent_button($UILayer/MainMenuPanel/VBox/BtnPlay, 2, 18, 12)
	RixofUI.style_sidebar_item(btn_menu_garage, false)
	RixofUI.style_sidebar_item($UILayer/MainMenuPanel/VBox/BtnSettings, false)
	RixofUI.style_sidebar_item($UILayer/MainMenuPanel/VBox/BtnExit, true)

	RixofUI.style_accent_button(btn_map_load, 2)
	_style_button(btn_map_back, neutral, neutral_h, 2)
	RixofUI.style_accent_button(btn_vehicle_spawn_new, 2)
	_style_button(btn_vehicle_replace, neutral, neutral_h, 2)
	_style_button(btn_vehicle_back, neutral, neutral_h, 2)

	for b in [
		btn_tab_gameplay, btn_tab_graphics, btn_tab_audio, btn_tab_gamepad,
		btn_sens_down, btn_sens_up, btn_scale_down, btn_scale_up, btn_gearbox_mode, btn_auto_start,
		btn_gfx_preset, btn_render_scale, btn_dynamic_resolution, btn_anti_aliasing, btn_shadows, btn_view_dist,
		btn_beam_mode, btn_tire_smoke, btn_skidmarks,
		btn_dz_down, btn_dz_up, btn_lin_down, btn_lin_up,
		btn_gp_layout, btn_gp_autohide, btn_gp_rumble,
		settings_back_btn
	]:
		_style_button(b, neutral, neutral_h, 2)
	RixofUI.style_accent_button($UILayer/PausePanel/VBox/BtnResume, 2)
	for b in [
		$UILayer/PausePanel/VBox/BtnPauseReset,
		$UILayer/PausePanel/VBox/BtnPauseVehicles,
		$UILayer/PausePanel/VBox/BtnPauseMaps,
		$UILayer/PausePanel/VBox/BtnPauseSettings,
	]:
		_style_button(b, neutral, neutral_h, 2)
	RixofUI.style_danger_button($UILayer/PausePanel/VBox/BtnPauseMenu, 2)

	# Monolithic right-docked TopBar buttons + thin low-alpha vertical dividers
	_style_topbar_btn(radial_btn, false, true)
	for b in [cam_btn, switch_car_btn, slowmo_btn, signals_btn, reset_btn, pause_btn, menu_btn]:
		_style_topbar_btn(b, false, false)
	_rebuild_topbar_separators()
	for b in [
		$UILayer/HUDRoot/SlowMoDropdown/VBox/Presets/Btn01,
		$UILayer/HUDRoot/SlowMoDropdown/VBox/Presets/Btn025,
		$UILayer/HUDRoot/SlowMoDropdown/VBox/Presets/Btn05,
		$UILayer/HUDRoot/SlowMoDropdown/VBox/Presets/Btn10,
		btn_sig_left,
		btn_sig_hazard,
		btn_sig_right,
		btn_veh_close,
		btn_power_toggle,
		btn_engine_toggle,
		btn_cmd_close,
		btn_cmd_all_close,
	]:
		_style_button(b, neutral, neutral_h, 2, 6, 4)
	RixofUI.style_accent_button(btn_cmd_all_open, 2, 6, 4)
	# Translucent borderless mobile touch controls (34% idle alpha, 85% amber/red pressed)
	_style_button(btn_gear_up, RixofUI.graphite(0.36), RixofUI.accent(0.85), 3, 6, 4)
	_style_button(btn_gear_down, RixofUI.graphite(0.36), RixofUI.accent(0.85), 3, 6, 4)

	_style_pad(btn_steer_left, 3)
	_style_pad(btn_steer_right, 3)
	_style_pad(btn_handbrake, 3)
	_style_pad(btn_clutch, 3)
	_style_pad(btn_reverse, 3)
	_style_pad(btn_brake, 3)
	_style_pad(btn_gas, 3)
	for rib_parent in [btn_brake.get_node_or_null("VBox"), btn_gas.get_node_or_null("VBox")]:
		if rib_parent != null:
			for r in rib_parent.get_children():
				if r is ColorRect:
					(r as ColorRect).color = Color(RixofUI.COL_TEXT_MUTED.r, RixofUI.COL_TEXT_MUTED.g, RixofUI.COL_TEXT_MUTED.b, 0.62)
	_select_settings_tab(0)

func _setup_base_materials() -> void:
	var terrain_mat := StandardMaterial3D.new()
	terrain_mat.vertex_color_use_as_albedo = true
	terrain_mat.roughness = 0.98
	terrain_mat.metallic = 0.0
	terrain_mat.metallic_specular = 0.0
	terrain_mat.diffuse_mode = BaseMaterial3D.DIFFUSE_LAMBERT
	terrain_mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	terrain_mesh_inst.material_override = terrain_mat

	fallback_body_mat = StandardMaterial3D.new()
	fallback_body_mat.vertex_color_use_as_albedo = true
	fallback_body_mat.roughness = 0.55
	fallback_body_mat.metallic = 0.25
	fallback_body_mat.cull_mode = BaseMaterial3D.CULL_DISABLED

	fallback_wheel_mat = StandardMaterial3D.new()
	fallback_wheel_mat.vertex_color_use_as_albedo = true
	fallback_wheel_mat.roughness = 0.85
	fallback_wheel_mat.metallic = 0.05
	fallback_wheel_mat.cull_mode = BaseMaterial3D.CULL_DISABLED

	fallback_beam_mat = StandardMaterial3D.new()
	fallback_beam_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	fallback_beam_mat.vertex_color_use_as_albedo = true

	xray_beam_mat = StandardMaterial3D.new()
	xray_beam_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	xray_beam_mat.vertex_color_use_as_albedo = true
	xray_beam_mat.no_depth_test = true
	xray_beam_mat.render_priority = 50

func _build_obstacles() -> void:
	for c in obstacles_root.get_children():
		c.queue_free()
	var obs_mat := StandardMaterial3D.new()
	obs_mat.albedo_color = Color(0.54, 0.56, 0.59)
	obs_mat.roughness = 0.88

	for b in sim_node.get_obstacle_boxes():
		var mi := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = b["size"]
		mi.mesh = bm
		mi.position = b["center"]
		mi.material_override = obs_mat
		obstacles_root.add_child(mi)

func _clear_terrain_objects() -> void:
	_terrain_uv_scroll_mats.clear()
	for c in terrain_objects_root.get_children():
		terrain_objects_root.remove_child(c)
		c.queue_free()
	_terrain_chunk_records.clear()
	_prof_hi_chunks = 0
	if terrain_chunks_root != null:
		for c in terrain_chunks_root.get_children():
			terrain_chunks_root.remove_child(c)
			c.queue_free()
	if water_mesh_inst != null and is_instance_valid(water_mesh_inst):
		if water_mesh_inst.get_parent() != null:
			water_mesh_inst.get_parent().remove_child(water_mesh_inst)
		water_mesh_inst.queue_free()
		water_mesh_inst = null
	_clear_gas_stations()

func _clear_gas_stations() -> void:
	_gas_station_positions.clear()
	_at_gas_station = false
	if _gas_prompt_panel != null and is_instance_valid(_gas_prompt_panel):
		_gas_prompt_panel.visible = false

func _extract_local_fuel_pump_positions(am: ArrayMesh, smats: PackedStringArray) -> Array[Vector3]:
	var pumps: Array[Vector3] = []
	if am == null:
		return pumps
	var clusters: Array = [] # [{sum: Vector3, cnt: int}]
	for si in range(am.get_surface_count()):
		var sm_low := (smats[si] if si < smats.size() else "").to_lower()
		if sm_low.find("bombadegasolinera") == -1 and sm_low.find("gaspump") == -1 and sm_low.find("fuelpump") == -1 and sm_low.find("dispenser") == -1:
			continue
		var arr := am.surface_get_arrays(si)
		if arr.is_empty() or not (arr[Mesh.ARRAY_VERTEX] is PackedVector3Array):
			continue
		var vs: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		# Sample vertices cleanly to cluster each physical pump island (~8m cluster radius)
		var step := maxi(1, vs.size() / 2400)
		var vi := 0
		while vi < vs.size():
			var v: Vector3 = vs[vi]
			var merged := false
			for c in clusters:
				var ctr: Vector3 = c["sum"] / float(c["cnt"])
				if Vector2(v.x - ctr.x, v.z - ctr.z).length() < 8.0:
					c["sum"] += v
					c["cnt"] += 1
					merged = true
					break
			if not merged:
				clusters.append({"sum": v, "cnt": 1})
			vi += step
	for c in clusters:
		pumps.append(c["sum"] / float(c["cnt"]))
	return pumps

func _ensure_gas_prompt_ui() -> void:
	if _gas_prompt_panel != null or hud_root == null:
		return
	_gas_prompt_panel = PanelContainer.new()
	_gas_prompt_panel.name = "GasStationPrompt"
	_gas_prompt_panel.visible = false
	_gas_prompt_panel.anchor_left = 0.5
	_gas_prompt_panel.anchor_right = 0.5
	_gas_prompt_panel.anchor_top = 1.0
	_gas_prompt_panel.anchor_bottom = 1.0
	_gas_prompt_panel.offset_left = -205.0
	_gas_prompt_panel.offset_right = 205.0
	_gas_prompt_panel.offset_top = -232.0
	_gas_prompt_panel.offset_bottom = -178.0
	# Strictly unified Rixof graphite panel with neutral 1px border (zero colored borders!)
	_style_panel(_gas_prompt_panel, Color(0.07, 0.09, 0.13, 0.94), Color(0.24, 0.30, 0.38, 0.72), 12, 14, 8, 1)
	hud_root.add_child(_gas_prompt_panel)

	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 12)
	hb.alignment = BoxContainer.ALIGNMENT_CENTER
	_gas_prompt_panel.add_child(hb)

	_gas_prompt_lbl = Label.new()
	_gas_prompt_lbl.text = "FUEL STATION • 100%"
	_gas_prompt_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_gas_prompt_lbl.add_theme_font_size_override("font_size", 13)
	_gas_prompt_lbl.add_theme_color_override("font_color", Color(0.92, 0.95, 0.99))
	hb.add_child(_gas_prompt_lbl)

	var btn_ref := Button.new()
	btn_ref.name = "BtnGasStationRefuel"
	btn_ref.text = "REFUEL 100% [G]"
	btn_ref.focus_mode = Control.FOCUS_NONE
	btn_ref.custom_minimum_size = Vector2(142, 36)
	btn_ref.add_theme_font_size_override("font_size", 12)
	_style_button(btn_ref, Color(0.92, 0.40, 0.12, 0.96), Color(1.0, 0.49, 0.19, 1.0), 8, 10, 4)
	btn_ref.pressed.connect(func(): _refuel_active_vehicle(1.0))
	hb.add_child(btn_ref)
	Loc.apply_tree(_gas_prompt_panel)

func _update_gas_station_proximity() -> void:
	if sim_node == null or sim_node.get_vehicle_count() <= 0 or _gas_station_positions.is_empty() or app_state != AppState.PLAYING or photo_mode_active or is_walking or camera_mode == View.FREE or move_vehicle_mode:
		_at_gas_station = false
		if _gas_prompt_panel != null:
			_gas_prompt_panel.visible = false
		return
	var vpos := sim_node.get_vehicle_position()
	var near := false
	for sp in _gas_station_positions:
		var dx := vpos.x - sp.x
		var dz := vpos.z - sp.z
		if (dx * dx + dz * dz) <= 81.0: # 9m pump bay trigger radius
			near = true
			break
	_at_gas_station = near
	if near:
		_ensure_gas_prompt_ui()
		if _gas_prompt_panel != null:
			_gas_prompt_panel.visible = true
			var td: Dictionary = sim_node.get_telemetry_dict()
			var fpct: int = int(round(clampf(float(td.get("fuel_level", 1.0)), 0.0, 1.0) * 100.0))
			if _gas_prompt_lbl != null:
				_gas_prompt_lbl.text = Loc.tr_text("FUEL STATION") + " • %d%%" % fpct
	elif _gas_prompt_panel != null:
		_gas_prompt_panel.visible = false

func _make_ror_object_basis(rot_deg: Vector3, mode_standard: bool) -> Basis:
	var qx := Quaternion(Vector3.RIGHT, deg_to_rad(rot_deg.x))
	var qy := Quaternion(Vector3.UP, deg_to_rad(rot_deg.y))
	var qz := Quaternion(Vector3.BACK, deg_to_rad(rot_deg.z))
	var q := qx * qy * qz
	if not mode_standard:
		q = q * Quaternion(Vector3.RIGHT, deg_to_rad(-90.0))
	return Basis(q.normalized())

func _apply_terrain_atmosphere(t_entry: Dictionary) -> void:
	# Lighting lives in LightingController.gd: terrain daylight first, then the time-of-day layer.
	if world_env == null or world_env.environment == null or sun_light == null:
		return
	var env := world_env.environment
	var sky_mat := env.sky.sky_material as ProceduralSkyMaterial if env.sky != null else null
	_is_large_terrain = LIGHTING.apply_terrain_daylight(env, sky_mat, sun_light, t_entry)
	_tod_weights = LIGHTING.apply_time_of_day(env, sky_mat, sun_light, time_hours)
	time_of_day = LIGHTING.phase(_tod_weights)
	_apply_env_quality()
	_sync_water_shader_atmosphere()

func _sync_water_shader_atmosphere() -> void:
	if water_mesh_inst == null or not is_instance_valid(water_mesh_inst):
		return
	var wmat := water_mesh_inst.material_override as ShaderMaterial
	if wmat == null:
		return
	var env := world_env.environment if world_env != null else null
	var sky_mat := env.sky.sky_material as ProceduralSkyMaterial if (env != null and env.sky != null) else null
	if sky_mat != null:
		wmat.set_shader_parameter("sky_top_col", sky_mat.sky_top_color)
		wmat.set_shader_parameter("sky_horizon_col", sky_mat.sky_horizon_color)
	if sun_light != null:
		var sdir := (sun_light.global_transform.basis.z).normalized()
		wmat.set_shader_parameter("sun_dir", sdir)

func set_time_of_day(mode: int) -> void:
	set_time_hours(LIGHTING.hour_for_mode(mode))

func _time_of_day_text() -> String:
	return "%s %s" % [TIME_OF_DAY_LABELS[clampi(time_of_day, 0, 2)], LIGHTING.format_clock(time_hours)]

func set_time_hours(hours: float, persist: bool = true) -> void:
	time_hours = fposmod(hours, 24.0)
	_tod_weights = LIGHTING.tod_weights(time_hours)
	time_of_day = LIGHTING.phase(_tod_weights)
	if not persist:
		# Running clock: only re-light the scene, skip settings I/O and probe refresh.
		_reapply_current_atmosphere()
		return
	_reapply_current_atmosphere()
	_probe_force_refresh = true
	_apply_graphics_settings()
	_save_persistent_settings()
	_refresh_settings_labels()

func _reapply_current_atmosphere() -> void:
	if not TERRAIN_CATALOG.is_empty():
		var idx := clampi(loaded_terrain_idx if loaded_terrain_idx >= 0 else selected_terrain_idx, 0, TERRAIN_CATALOG.size() - 1)
		_apply_terrain_atmosphere(TERRAIN_CATALOG[idx])

func _process_time_flow(delta: float) -> void:
	if not time_flow_enabled or app_state != AppState.PLAYING:
		return
	_time_flow_accum += delta
	if _time_flow_accum < 1.0:
		return
	# 1 game hour per 120 s; re-light once per second (sky radiance updates are not free on phones).
	var step := _time_flow_accum / 120.0
	_time_flow_accum = 0.0
	var prev_phase := time_of_day
	set_time_hours(time_hours + step, false)
	if time_of_day != prev_phase:
		_apply_graphics_settings()
	if lbl_time_of_day != null:
		lbl_time_of_day.text = Loc.tr_text("CLOCK: " + LIGHTING.format_clock(time_hours))
	if slider_time_of_day != null:
		slider_time_of_day.set_value_no_signal(time_hours)

func _load_selected_terrain() -> void:
	if TERRAIN_CATALOG.is_empty():
		return
	selected_terrain_idx = clampi(selected_terrain_idx, 0, TERRAIN_CATALOG.size() - 1)
	pending_terrain_idx = selected_terrain_idx
	loaded_terrain_idx = selected_terrain_idx
	var t_entry: Dictionary = TERRAIN_CATALOG[selected_terrain_idx]
	_clear_terrain_objects()
	_apply_terrain_atmosphere(t_entry)
	if tire_effects != null:
		tire_effects.clear_all()
	if vehicle_audio != null and vehicle_audio.has_method("reset_world_damage_baseline"):
		vehicle_audio.reset_world_damage_baseline()

	var t_type: String = str(t_entry.get("type", "proving_ground"))
	if t_type == "proving_ground":
		sim_node.load_proving_ground()
		terrain_mesh_inst.visible = true
		terrain_mesh_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var pg_mat := StandardMaterial3D.new()
		pg_mat.vertex_color_use_as_albedo = true
		pg_mat.roughness = 0.98
		pg_mat.metallic = 0.0
		pg_mat.metallic_specular = 0.0
		pg_mat.diffuse_mode = BaseMaterial3D.DIFFUSE_LAMBERT
		pg_mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
		terrain_mesh_inst.material_override = pg_mat
		terrain_mesh_inst.mesh = sim_node.build_terrain_mesh()
		_build_obstacles()
		return

	# Generic RoR .terrn2 map loader (zero hardcode! Supports 16-bit .r16 heightmaps, splat shaders & per-pixel ground_models!)
	var ws: Array = t_entry.get("world_size", [512.0, 1.0, 512.0])
	var sp: Array = t_entry.get("start_pos", [256.0, 5.0, 256.0])
	var grav := float(t_entry.get("gravity", -9.807))

	var r16_path: String = str(t_entry.get("heightmap_r16", ""))
	var hm_sz: Array = t_entry.get("heightmap_size", [0, 0])
	if not r16_path.is_empty() and FileAccess.file_exists(r16_path) and hm_sz.size() >= 2 and int(hm_sz[0]) > 1:
		var raw16 := FileAccess.get_file_as_bytes(r16_path)
		sim_node.load_custom_terrain_r16(
			float(ws[0]), float(ws[1]), float(ws[2]),
			Vector3(float(sp[0]), float(sp[1]), float(sp[2])),
			grav, int(hm_sz[0]), int(hm_sz[1]), raw16
		)
	else:
		var hm_w := 0
		var hm_h := 0
		var hm_floats := PackedFloat32Array()
		var hm_path: String = str(t_entry.get("heightmap", ""))
		if not hm_path.is_empty() and FileAccess.file_exists(hm_path):
			var hm_bytes := FileAccess.get_file_as_bytes(hm_path)
			var hm_img := Image.new()
			if hm_img.load_png_from_buffer(hm_bytes) == OK:
				hm_w = hm_img.get_width()
				hm_h = hm_img.get_height()
				hm_floats.resize(hm_w * hm_h)
				for iz in range(hm_h):
					for ix in range(hm_w):
						hm_floats[iz * hm_w + ix] = hm_img.get_pixel(ix, iz).r

		sim_node.load_custom_terrain(
			float(ws[0]), float(ws[1]), float(ws[2]),
			Vector3(float(sp[0]), float(sp[1]), float(sp[2])),
			grav, hm_w, hm_h, hm_floats
		)

	# Load per-pixel RoR ground material map (sand / gravel / rock / dirt / grass / mud) if provided
	var gm_path: String = str(t_entry.get("ground_map", ""))
	var gm_sz: Array = t_entry.get("ground_map_size", [0, 0])
	var gm_pal_arr: Array = t_entry.get("ground_palette", [])
	if not gm_path.is_empty() and FileAccess.file_exists(gm_path) and gm_sz.size() >= 2 and not gm_pal_arr.is_empty():
		var gm_bytes := FileAccess.get_file_as_bytes(gm_path)
		var pal := PackedStringArray()
		for p in gm_pal_arr:
			pal.append(str(p))
		sim_node.set_terrain_ground_map(int(gm_sz[0]), int(gm_sz[1]), gm_bytes, pal)

	var tdir: String = str(t_entry.get("dir", ""))
	var mesh_dir := tdir.path_join("meshes")
	var tex_dir := tdir.path_join("textures")

	# Apply multi-layer Terrain Splat Shader (1:1 Ogre 8-layer sequential OR legacy 3-layer RGB mask)
	var splat_cfg: Dictionary = t_entry.get("terrain_splat", {})
	var is_ogre_multi_splat := (str(splat_cfg.get("mode", "")) == "ogre_multi")
	if is_ogre_multi_splat and splat_cfg.get("layers", []) is Array and not (splat_cfg.get("layers", []) as Array).is_empty():
		var sh8 := Shader.new()
		sh8.code = TERRAIN_SPLAT_8_SHADER_CODE
		var smat8 := ShaderMaterial.new()
		smat8.shader = sh8
		smat8.set_shader_parameter("world_size", Vector2(float(ws[0]), float(ws[2])))
		var layers_arr: Array = splat_cfg.get("layers", [])
		var lcount := mini(8, layers_arr.size())
		smat8.set_shader_parameter("layer_count", lcount)
		var ts := [8.0, 8.0, 8.0, 8.0, 8.0, 8.0, 8.0, 8.0]
		for li in range(lcount):
			var ld: Dictionary = layers_arr[li]
			ts[li] = maxf(0.5, float(ld.get("tile_m", 8.0)))
			var ltex := _load_texture(tex_dir.path_join(str(ld.get("albedo", ""))))
			if ltex != null:
				smat8.set_shader_parameter("layer_%d" % li, ltex)
		smat8.set_shader_parameter("tile_sizes_0", Vector4(ts[0], ts[1], ts[2], ts[3]))
		smat8.set_shader_parameter("tile_sizes_1", Vector4(ts[4], ts[5], ts[6], ts[7]))
		var m0_name := str(splat_cfg.get("mask_0", ""))
		if not m0_name.is_empty():
			var m0_tex := _load_texture(tex_dir.path_join(m0_name))
			if m0_tex != null:
				smat8.set_shader_parameter("mask_0", m0_tex)
				smat8.set_shader_parameter("has_mask_0", true)
		var m1_name := str(splat_cfg.get("mask_1", ""))
		if not m1_name.is_empty():
			var m1_tex := _load_texture(tex_dir.path_join(m1_name))
			if m1_tex != null:
				smat8.set_shader_parameter("mask_1", m1_tex)
				smat8.set_shader_parameter("has_mask_1", true)
		var macro_name8 := str(splat_cfg.get("macro", ""))
		if not macro_name8.is_empty():
			var mac_tex8 := _load_texture(tex_dir.path_join(macro_name8))
			if mac_tex8 != null:
				smat8.set_shader_parameter("macro_tex", mac_tex8)
				smat8.set_shader_parameter("has_macro", true)
		terrain_mesh_inst.material_override = smat8
	elif not splat_cfg.is_empty() and splat_cfg.has("mask"):
		var sh := Shader.new()
		sh.code = TERRAIN_SPLAT_SHADER_CODE
		var smat := ShaderMaterial.new()
		smat.shader = sh
		smat.set_shader_parameter("world_size", Vector2(float(ws[0]), float(ws[2])))
		smat.set_shader_parameter("desert_tint", bool(splat_cfg.get("desert_tint", true)))
		smat.set_shader_parameter("tile_sizes", Vector3(
			float(splat_cfg.get("tile_r", 8.0)),
			float(splat_cfg.get("tile_g", 8.0)),
			float(splat_cfg.get("tile_b", 8.0))
		))
		var m_tex := _load_texture(tex_dir.path_join(str(splat_cfg.get("mask", ""))))
		var lr_tex := _load_texture(tex_dir.path_join(str(splat_cfg.get("layer_r", ""))))
		var lg_tex := _load_texture(tex_dir.path_join(str(splat_cfg.get("layer_g", ""))))
		var lb_tex := _load_texture(tex_dir.path_join(str(splat_cfg.get("layer_b", ""))))
		if m_tex != null: smat.set_shader_parameter("mask_tex", m_tex)
		if lr_tex != null: smat.set_shader_parameter("layer_r", lr_tex)
		if lg_tex != null: smat.set_shader_parameter("layer_g", lg_tex)
		if lb_tex != null: smat.set_shader_parameter("layer_b", lb_tex)
		var macro_name := str(splat_cfg.get("macro", ""))
		if not macro_name.is_empty():
			var mac_tex := _load_texture(tex_dir.path_join(macro_name))
			if mac_tex != null:
				smat.set_shader_parameter("macro_tex", mac_tex)
				smat.set_shader_parameter("has_macro", true)
		terrain_mesh_inst.material_override = smat
	else:
		var flat_mat := StandardMaterial3D.new()
		flat_mat.vertex_color_use_as_albedo = true
		flat_mat.roughness = 0.98
		flat_mat.metallic = 0.0
		flat_mat.metallic_specular = 0.0
		flat_mat.diffuse_mode = BaseMaterial3D.DIFFUSE_LAMBERT
		flat_mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
		terrain_mesh_inst.material_override = flat_mat

	var t_mats: Dictionary = {}
	var raw_mats: Dictionary = t_entry.get("materials", {})
	for mname in raw_mats.keys():
		var mdef: Dictionary = raw_mats[mname]
		var std := StandardMaterial3D.new()
		var is_invis := bool(mdef.get("invisible", false))
		var is_alpha := bool(mdef.get("alpha_cutout", false))
		var is_blend := bool(mdef.get("alpha_blend", false))
		var is_add := bool(mdef.get("additive", false))
		var is_unshaded := bool(mdef.get("unshaded", false))
		var no_dw := bool(mdef.get("depth_write_off", false))
		std.cull_mode = BaseMaterial3D.CULL_DISABLED if (bool(mdef.get("double_sided", false)) or is_alpha or is_blend or is_add) else BaseMaterial3D.CULL_BACK
		if is_invis:
			std.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			std.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
			std.albedo_color = Color(0.0, 0.0, 0.0, 0.0)
			t_mats[str(mname)] = std
			continue
		if is_add:
			std.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
			std.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
			std.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		elif is_blend:
			std.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			if no_dw:
				std.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
		elif is_alpha:
			std.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
			std.alpha_scissor_threshold = clampf(float(mdef.get("alpha_threshold", 0.45)), 0.05, 0.95)
		if is_unshaded:
			std.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		var alb_file: String = str(mdef.get("albedo", ""))
		var ao_file: String = str(mdef.get("ao", ""))
		var low_mname: String = str(mname).to_lower()
		var is_glossy_env: bool = (low_mname.find("ice") != -1 or low_mname.find("mud") != -1 or low_mname.find("water") != -1 or low_mname.find("agua") != -1 or low_mname.find("glass") != -1 or low_mname.find("vidrio") != -1 or low_mname.find("ventana") != -1 or low_mname.find("cristal") != -1)
		var spec_arr: Variant = mdef.get("specular", null)
		var has_ogre_spec := false
		if spec_arr is Array and (spec_arr as Array).size() >= 3:
			var sp_max := maxf(float(spec_arr[0]), maxf(float(spec_arr[1]), float(spec_arr[2])))
			if sp_max > 0.12:
				has_ogre_spec = true
				var shininess := float(spec_arr[3]) if (spec_arr as Array).size() >= 4 else 24.0
				std.roughness = clampf(1.0 - (shininess / 128.0) * 0.72, 0.22, 0.88)
				std.metallic = 0.04
				std.metallic_specular = clampf(sp_max * 0.45, 0.12, 0.55)
				std.diffuse_mode = BaseMaterial3D.DIFFUSE_LAMBERT
				std.specular_mode = BaseMaterial3D.SPECULAR_SCHLICK_GGX
		if is_glossy_env:
			std.roughness = 0.22
			std.metallic = 0.10
			std.metallic_specular = 0.65
		elif not has_ogre_spec:
			# Roads, asphalt, sidewalks, grass, concrete & buildings stay naturally matte (crisp Lambert, zero mirror shine!)
			std.roughness = 0.95
			std.metallic = 0.0
			std.metallic_specular = 0.0
			std.diffuse_mode = BaseMaterial3D.DIFFUSE_LAMBERT
			std.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
		if not alb_file.is_empty():
			var tex := _load_texture(tex_dir.path_join(alb_file))
			if tex != null:
				std.albedo_texture = tex
				# Anisotropic filtering on ALL terrain/road/building textures eliminates distance shimmer & grainy surfaces!
				std.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
				# Opaque RGB/L8 textures have NO alpha channel: strip bogus RoR alpha_blend/alpha_cutout so solid meshes keep early-Z!
				if (is_blend or is_alpha) and not is_add and tex is ImageTexture:
					var ti := (tex as ImageTexture).get_image()
					if ti != null and ti.get_format() in [Image.FORMAT_RGB8, Image.FORMAT_L8, Image.FORMAT_RG8]:
						std.transparency = BaseMaterial3D.TRANSPARENCY_DISABLED
						std.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_OPAQUE_ONLY
						if not bool(mdef.get("double_sided", false)):
							std.cull_mode = BaseMaterial3D.CULL_BACK
		# Apply Ogre diffuse tint even when albedo_texture is present (Ogre multiplies diffuse * texture!)
		if mdef.has("diffuse") and mdef["diffuse"] is Array and (mdef["diffuse"] as Array).size() >= 3:
			var df: Array = mdef["diffuse"]
			var da := float(df[3]) if df.size() >= 4 else 1.0
			var dcol := Color(float(df[0]), float(df[1]), float(df[2]), da)
			if std.albedo_texture == null or not dcol.is_equal_approx(Color(1.0, 1.0, 1.0, 1.0)):
				std.albedo_color = dcol
		if mdef.has("uv_scale") and mdef["uv_scale"] is Array and (mdef["uv_scale"] as Array).size() >= 2:
			var uvs: Array = mdef["uv_scale"]
			var sx := float(uvs[0])
			var sy := float(uvs[1])
			if absf(sx) > 1e-4 and absf(sy) > 1e-4:
				# Ogre `scale sx sy` divides UVs by (sx, sy)
				std.uv1_scale = Vector3(1.0 / sx, 1.0 / sy, 1.0)
		if mdef.has("uv_scroll") and mdef["uv_scroll"] is Array and (mdef["uv_scroll"] as Array).size() >= 2:
			var uvsc: Array = mdef["uv_scroll"]
			var su := float(uvsc[0])
			var sv := float(uvsc[1])
			if absf(su) > 1e-5 or absf(sv) > 1e-5:
				_terrain_uv_scroll_mats.append({"mat": std, "u": su, "v": sv})
		if not ao_file.is_empty():
			var ao_tex := _load_texture(tex_dir.path_join(ao_file))
			if ao_tex != null:
				# Authentic RoR 2-UV modulation: UV0 = tiled diffuse, UV1 (DETAIL_UV_2) = baked AO
				std.detail_enabled = true
				std.detail_blend_mode = BaseMaterial3D.BLEND_MODE_MUL
				std.detail_uv_layer = BaseMaterial3D.DETAIL_UV_2
				std.detail_albedo = ao_tex
				if not is_glossy_env and not has_ogre_spec:
					std.roughness = 0.95
		if low_mname.find("ice") != -1:
			std.roughness = 0.08
			std.metallic = 0.06
			std.metallic_specular = 0.85
			std.albedo_color = Color(0.86, 0.95, 1.0)
		elif low_mname.find("mud") != -1:
			std.roughness = 0.28
			std.metallic = 0.0
			std.metallic_specular = 0.55
		elif not is_ogre_multi_splat and not splat_cfg.is_empty() and bool(splat_cfg.get("desert_tint", false)):
			std.albedo_color = Color(0.84, 0.80, 0.76)
		if mdef.has("emissive") and mdef["emissive"] is Array and (mdef["emissive"] as Array).size() >= 3:
			var ef: Array = mdef["emissive"]
			if float(ef[0]) + float(ef[1]) + float(ef[2]) > 0.05:
				std.emission_enabled = true
				std.emission = Color(float(ef[0]), float(ef[1]), float(ef[2]))
				std.emission_energy_multiplier = 0.85
		t_mats[str(mname)] = std

	var mesh_bytes_cache: Dictionary = {}
	var static_mesh_cache: Dictionary = {}
	var static_mesh_multi: Dictionary = {}
	var static_fuel_pumps_local: Dictionary = {}
	var fallback_terrain_mat := StandardMaterial3D.new()
	fallback_terrain_mat.albedo_color = Color(0.55, 0.48, 0.40)
	fallback_terrain_mat.roughness = 0.96
	fallback_terrain_mat.metallic = 0.0
	fallback_terrain_mat.metallic_specular = 0.0
	fallback_terrain_mat.diffuse_mode = BaseMaterial3D.DIFFUSE_LAMBERT
	fallback_terrain_mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED

	var resolve_tmat := func(m_str: String) -> Material:
		if t_mats.has(m_str):
			return t_mats[m_str]
		var ml := m_str.to_lower()
		for k in t_mats.keys():
			if str(k).to_lower() == ml:
				return t_mats[k]
		return fallback_terrain_mat

	var total_objs: int = (t_entry.get("objects", []) as Array).size()
	var is_mobile_opt: bool = (OS.get_name() == "Android" or OS.get_name() == "iOS" or gfx_preset <= 1)
	var use_multimesh_batching: bool = (total_objs > 16 or is_mobile_opt)
	# Spatial-chunked MultiMesh buckets: key -> {mesh, mat, is_multi, cast_shadow, vis_end, name, transforms: Array[Transform3D]}
	var mm_buckets: Dictionary = {}
	const CHUNK_SIZE := 1000.0

	for obj in t_entry.get("objects", []):
		var p_arr: Array = obj.get("pos", [0.0, 0.0, 0.0])
		var r_arr: Array = obj.get("rot", [0.0, 0.0, 0.0])
		var s_arr: Array = obj.get("scale", [1.0, 1.0, 1.0])
		var pos := Vector3(float(p_arr[0]), float(p_arr[1]), float(p_arr[2]))
		var rot_deg := Vector3(float(r_arr[0]), float(r_arr[1]), float(r_arr[2]))
		var scl := Vector3(float(s_arr[0]), float(s_arr[1]), float(s_arr[2]))
		var mode_std := bool(obj.get("mode_standard", false))

		var vis_file: String = str(obj.get("visual_mesh", ""))
		if not vis_file.is_empty():
			if not static_mesh_cache.has(vis_file):
				var vp := mesh_dir.path_join(vis_file)
				if FileAccess.file_exists(vp):
					var vb := FileAccess.get_file_as_bytes(vp)
					mesh_bytes_cache[vis_file] = vb
					var minfo: Dictionary = sim_node.build_static_rormesh_info(vb)
					var built_m: ArrayMesh = minfo.get("mesh", null)
					var smats: PackedStringArray = minfo.get("materials", PackedStringArray())
					var is_multi := (built_m != null and built_m.get_surface_count() > 1)
					if built_m != null and built_m.get_surface_count() >= 1:
						for si in range(built_m.get_surface_count()):
							var sm_name := smats[si] if si < smats.size() else ""
							if is_multi or not sm_name.is_empty():
								built_m.surface_set_material(si, resolve_tmat.call(sm_name))
					static_mesh_cache[vis_file] = built_m
					static_mesh_multi[vis_file] = is_multi
					var local_pumps := _extract_local_fuel_pump_positions(built_m, smats)
					if not local_pumps.is_empty():
						static_fuel_pumps_local[vis_file] = local_pumps
			var am: Mesh = static_mesh_cache.get(vis_file, null)
			var am_is_multi: bool = bool(static_mesh_multi.get(vis_file, false))
			if am != null:
				var obj_name: String = str(obj.get("name", "Obj"))
				var low_obj: String = obj_name.to_lower()
				var mat_name: String = str(obj.get("material", ""))
				var has_embedded_mat := (am.get_surface_count() >= 1 and am.surface_get_material(0) != null)
				var mat_res: Material = null if (am_is_multi or (mat_name.is_empty() and has_embedded_mat)) else resolve_tmat.call(mat_name)
				var basis := _make_ror_object_basis(rot_deg, mode_std).scaled_local(scl)
				var xform := Transform3D(basis, pos)

				# Register authentic map-authored fuel pump trigger zones directly on the real pump geometry!
				if static_fuel_pumps_local.has(vis_file):
					for lp in static_fuel_pumps_local[vis_file]:
						_gas_station_positions.append(xform * (lp as Vector3))
				elif low_obj == "rockcrawlshop":
					# Wild West authored gas-pump awning on the side of RockCrawlShop
					_gas_station_positions.append(xform * Vector3(-2.5, -6.0, 1.2))

				var cast_sh := bool(obj.get("cast_shadows", true))
				if (
					not cast_sh or
					low_obj.find("floor") != -1 or low_obj.find("ice") != -1 or
					low_obj.find("road") != -1 or low_obj.find("grass") != -1 or
					low_obj.find("scenery") != -1 or low_obj.find("braking") != -1 or
					low_obj.find("flat") != -1 or low_obj.find("testtrack") != -1
				):
					cast_sh = false
				elif total_objs > 100:
					# On large open-world maps, cast shadows ONLY for major opaque landmarks (buildings, bridges, arches, ramps)
					# Never cast alpha-scissor shadows from hundreds of trees/bushes on mobile GPUs!
					var is_major_landmark: bool = (
						low_obj.find("bbq") != -1 or low_obj.find("shack") != -1 or
						low_obj.find("shop") != -1 or
						low_obj.find("bridge") != -1 or low_obj.find("arch") != -1 or
						low_obj.find("bigobstacle") != -1 or low_obj.find("building") != -1 or
						low_obj.find("house") != -1 or low_obj.find("tower") != -1 or
						low_obj.find("ramp") != -1 or low_obj.find("edificio") != -1 or
						low_obj.find("aeropuerto") != -1 or low_obj.find("estadio") != -1 or
						low_obj.find("puente") != -1 or low_obj.find("distribuidor") != -1 or
						low_obj.find("plaza") != -1 or low_obj.find("prision") != -1
					)
					cast_sh = is_major_landmark

				var vis_end: float = 0.0
				var is_minor_decor: bool = false
				if total_objs > 100:
					if (
						low_obj.find("bush") != -1 or low_obj.find("cactus") != -1 or low_obj.find("grass") != -1 or
						low_obj.find("sign") != -1 or low_obj.find("tire") != -1 or low_obj.find("shrub") != -1 or
						low_obj.find("weed") != -1 or low_obj.find("flower") != -1 or
						low_obj.find("luminaria") != -1 or low_obj.find("poste") != -1 or low_obj.find("letrero") != -1 or
						low_obj.find("semaforo") != -1 or low_obj.find("banca") != -1 or low_obj.find("astabandera") != -1 or
						low_obj.find("basura") != -1 or low_obj.find("parabus") != -1 or low_obj.find("mapa") != -1
					):
						vis_end = 120.0 if (low_obj.find("bush") != -1 or low_obj.find("cactus") != -1 or low_obj.find("shrub") != -1) else 145.0
						is_minor_decor = true
					elif low_obj.find("tree") != -1 or low_obj.find("arbol") != -1 or low_obj.find("bosque") != -1:
						vis_end = 195.0
						is_minor_decor = true
					else:
						# Roads, highways, intersections, bridges, buildings & city blocks NEVER distance-cull by origin
						# (prevents giant road/highway meshes from disappearing while driving on them; camera.far + fog clips cleanly!)
						vis_end = 0.0

				if use_multimesh_batching:
					# Tight 200m chunks for minor decor/streetlights/traffic lights (8x better culling, zero 1000m AABB popout!)
					var c_sz: float = 200.0 if is_minor_decor else 420.0
					var cx: int = int(floorf(pos.x / c_sz))
					var cz: int = int(floorf(pos.z / c_sz))
					var bkey: String = "%s|%s|%d|%d|%d|%d" % [vis_file, mat_name, 1 if cast_sh else 0, 1 if is_minor_decor else 0, cx, cz]
					if not mm_buckets.has(bkey):
						mm_buckets[bkey] = {
							"mesh": am,
							"mat": mat_res,
							"cast_shadow": cast_sh,
							"vis_end": vis_end,
							"is_minor_decor": is_minor_decor,
							"name": obj_name,
							"transforms": [],
						}
					(mm_buckets[bkey]["transforms"] as Array).append(xform)
				else:
					var mi := MeshInstance3D.new()
					mi.name = obj_name
					mi.mesh = am
					if mat_res != null:
						mi.material_override = mat_res
					mi.transform = xform
					mi.set_meta("base_cast_shadow", cast_sh)
					if not cast_sh:
						mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
					var arad := am.get_aabb().size.length() * 0.5
					mi.set_meta("aabb_radius", arad)
					if vis_end > 0.0 and arad < 180.0:
						mi.set_meta("base_vis_end", vis_end)
						mi.visibility_range_end = arad + vis_end
					if is_minor_decor:
						mi.set_meta("is_minor_decor", true)
						mi.layers = 4
					terrain_objects_root.add_child(mi)

		for cm in obj.get("collision_meshes", []):
			var cfile: String = str(cm.get("file", ""))
			var gm_name: String = str(cm.get("ground_model", "concrete"))
			if cfile.is_empty():
				continue
			var cb: PackedByteArray
			if mesh_bytes_cache.has(cfile):
				cb = mesh_bytes_cache[cfile]
			else:
				var cp := mesh_dir.path_join(cfile)
				if FileAccess.file_exists(cp):
					cb = FileAccess.get_file_as_bytes(cp)
					mesh_bytes_cache[cfile] = cb
			if not cb.is_empty():
				sim_node.add_terrain_collision_mesh(cb, pos, rot_deg, scl, mode_std, gm_name)

		for cbox in obj.get("collision_boxes", []):
			if not (cbox is Dictionary):
				continue
			var lo_a: Array = cbox.get("lo", [])
			var hi_a: Array = cbox.get("hi", [])
			var brot_a: Array = cbox.get("rot", [0.0, 0.0, 0.0])
			if lo_a.size() >= 3 and hi_a.size() >= 3:
				var lo_v := Vector3(float(lo_a[0]), float(lo_a[1]), float(lo_a[2]))
				var hi_v := Vector3(float(hi_a[0]), float(hi_a[1]), float(hi_a[2]))
				var brot_v := Vector3(float(brot_a[0]), float(brot_a[1]), float(brot_a[2])) if brot_a.size() >= 3 else Vector3.ZERO
				var is_rot := bool(cbox.get("rotating", false))
				var gm_b := str(cbox.get("ground_model", "concrete"))
				sim_node.add_terrain_collision_box(pos, rot_deg, lo_v, hi_v, brot_v, is_rot, false, scl, gm_b)

	if use_multimesh_batching:
		# C++17 Triangle-Level Spatial Material Super-Batching for ALL non-decor static architecture:
		# - Tighter 240m cells on Android/mobile (380m on PC) so ANY map (even giant single-mesh arenas/tracks!)
		#   automatically splits into frustum-culled spatial chunks (-65..80% triangles & draw calls on mobile!)
		# - NEVER splits minor decor (keeps traffic light poles + 3-color panels 100% united!)
		# - ZERO visibility_range_end on roads/buildings so roads NEVER vanish!
		var super_cell: float = 240.0 if is_mobile_opt else 380.0
		var super_entries: Array = []
		var mat_id_to_res: Dictionary = {}
		for bkey in mm_buckets.keys():
			var b: Dictionary = mm_buckets[bkey]
			var xforms: Array = b["transforms"]
			var cnt: int = xforms.size()
			var b_mesh: Mesh = b["mesh"]
			var b_mat: Material = b["mat"]
			var b_sh: bool = bool(b["cast_shadow"])
			var b_vis: float = float(b["vis_end"])
			var b_decor: bool = bool(b.get("is_minor_decor", false))
			var mesh_rad: float = b_mesh.get_aabb().size.length() * 0.5
			var is_giant_mesh: bool = (mesh_rad > 90.0)
			var is_giant_forest: bool = (b_decor and cnt <= 2 and mesh_rad > 180.0)
			var merge_lowpoly_static: bool = false
			if not b_decor and cnt > 2 and cnt <= 64 and b_mesh is ArrayMesh and (total_objs > 100 or is_mobile_opt):
				var am_chk := b_mesh as ArrayMesh
				var tot_v := 0
				for si_c in range(am_chk.get_surface_count()):
					var arr_c := am_chk.surface_get_arrays(si_c)
					if arr_c.size() > Mesh.ARRAY_VERTEX and arr_c[Mesh.ARRAY_VERTEX] is PackedVector3Array:
						tot_v += (arr_c[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
				if tot_v > 0 and tot_v * cnt <= 24000:
					merge_lowpoly_static = true
			if ((cnt <= 2 and not b_decor and (total_objs > 100 or is_giant_mesh or is_mobile_opt)) or merge_lowpoly_static or is_giant_forest) and b_mesh is ArrayMesh:
				var am_src := b_mesh as ArrayMesh
				var sc := am_src.get_surface_count()
				for ti in range(cnt):
					var xf: Transform3D = xforms[ti]
					for si in range(sc):
						var smat: Material = b_mat if b_mat != null else am_src.surface_get_material(si)
						if smat == null:
							smat = fallback_terrain_mat
						var mid := smat.get_instance_id()
						mat_id_to_res[mid] = smat
						super_entries.append({
							"mesh": am_src,
							"surf": si,
							"xform": xf,
							"mat_id": mid,
							"cast_shadow": b_sh,
						})
			elif cnt == 1:
				var mi := MeshInstance3D.new()
				mi.name = str(b["name"])
				mi.mesh = b_mesh
				if b_mat != null:
					mi.material_override = b_mat
				mi.transform = xforms[0]
				mi.set_meta("base_cast_shadow", b_sh)
				if not b_sh:
					mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				mi.set_meta("aabb_radius", mesh_rad)
				if b_vis > 0.0 and mesh_rad < 180.0:
					mi.set_meta("base_vis_end", b_vis)
					mi.visibility_range_end = mesh_rad + b_vis
				if b_decor:
					mi.set_meta("is_minor_decor", true)
					mi.layers = 4
				terrain_objects_root.add_child(mi)
			else:
				var mmi := MultiMeshInstance3D.new()
				mmi.name = "Batch_" + str(b["name"])
				var mm := MultiMesh.new()
				mm.transform_format = MultiMesh.TRANSFORM_3D
				mm.mesh = b_mesh
				mm.instance_count = cnt
				var base_aabb: AABB = b_mesh.get_aabb()
				var mm_aabb := AABB()
				for ti in range(cnt):
					var xf_i: Transform3D = xforms[ti]
					mm.set_instance_transform(ti, xf_i)
					var inst_aabb: AABB = xf_i * base_aabb
					mm_aabb = inst_aabb if ti == 0 else mm_aabb.merge(inst_aabb)
				mmi.multimesh = mm
				mmi.custom_aabb = mm_aabb
				if b_mat != null:
					mmi.material_override = b_mat
				mmi.set_meta("base_cast_shadow", b_sh)
				if not b_sh:
					mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				var mm_rad: float = mm_aabb.size.length() * 0.5
				mmi.set_meta("aabb_radius", mm_rad)
				if b_vis > 0.0 and mm_rad < 220.0:
					mmi.set_meta("base_vis_end", b_vis)
					mmi.visibility_range_end = mm_rad + b_vis
				if b_decor:
					mmi.set_meta("is_minor_decor", true)
					mmi.layers = 4
				terrain_objects_root.add_child(mmi)

		# Materialize C++ triangle-level spatial Super-Batches (tight frustum-culled cells, unlimited vis_range!)
		if not super_entries.is_empty():
			var built_batches: Array = sim_node.build_spatial_super_batches(super_entries, super_cell)
			var sg_idx := 0
			for item in built_batches:
				if not (item is Dictionary):
					continue
				var merged_mesh: Mesh = item.get("mesh", null)
				if merged_mesh == null or merged_mesh.get_surface_count() <= 0:
					continue
				var smi := MeshInstance3D.new()
				smi.name = "SuperBatch_%d" % sg_idx
				sg_idx += 1
				smi.mesh = merged_mesh
				var mid: int = int(item.get("mat_id", 0))
				smi.material_override = mat_id_to_res.get(mid, fallback_terrain_mat)
				smi.position = item.get("cell_origin", Vector3.ZERO)
				var b_sh: bool = bool(item.get("cast_shadow", false))
				smi.set_meta("base_cast_shadow", b_sh)
				if not b_sh:
					smi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				smi.set_meta("aabb_radius", merged_mesh.get_aabb().size.length() * 0.5)
				terrain_objects_root.add_child(smi)

	# Split heightmap & flat arenas into frustum-culled chunks aligned 1:1 with physics heightmap vertices!
	# Skip base terrain chunks ONLY on flat arenas that have no splat terrain and provide their own CMFloor mesh.
	var cm_floor_node := terrain_objects_root.get_node_or_null("CMFloor") if terrain_objects_root != null else null
	var has_cm_floor := splat_cfg.is_empty() and cm_floor_node != null and not cm_floor_node.is_queued_for_deletion()
	var hm_w_chk: int = int(hm_sz[0]) if (hm_sz is Array and hm_sz.size() >= 1) else 0
	var chunk_grid_div: int = 16 if hm_w_chk >= 1025 else 8
	var terrain_chunks: Array = [] if has_cm_floor else sim_node.build_terrain_chunks(chunk_grid_div)
	if not terrain_chunks.is_empty() and terrain_chunks_root != null:
		terrain_mesh_inst.visible = false
		terrain_mesh_inst.mesh = null
		var shared_tmat: Material = terrain_mesh_inst.material_override
		for ci in range(terrain_chunks.size()):
			var cinfo: Dictionary = terrain_chunks[ci]
			var m_hi: Mesh = cinfo["mesh"]
			var m_lo: Mesh = cinfo.get("mesh_lod", m_hi)
			var cpos: Vector3 = cinfo["position"]
			var cmi := MeshInstance3D.new()
			cmi.name = "TerrainChunk_%02d" % ci
			cmi.mesh = m_lo
			cmi.position = cpos
			cmi.material_override = shared_tmat
			cmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			_terrain_chunk_radius = float(cinfo.get("chunk_radius", 360.0))
			terrain_chunks_root.add_child(cmi)
			_terrain_chunk_records.append({
				"node": cmi,
				"mesh_hi": m_hi,
				"mesh_lo": m_lo,
				"center": cpos,
				"is_hi": false,
			})
		_update_terrain_chunk_lod(true)
	else:
		terrain_mesh_inst.visible = not has_cm_floor
		terrain_mesh_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if not has_cm_floor:
			terrain_mesh_inst.mesh = sim_node.build_terrain_mesh()
		else:
			terrain_mesh_inst.mesh = null

	# Authentic Rigs of Rods Water Surface + Buoyancy/Drag Physics (from .terrn2 Water=1 & WaterLine)
	var has_w: bool = bool(t_entry.get("has_water", false))
	var water_y: float = float(t_entry.get("water_line", 0.0))
	sim_node.set_water_level(has_w, water_y)
	if has_w:
		_build_terrain_water_surface(float(ws[0]), float(ws[2]), water_y)

	# Authentic Rigs of Rods Paged Grass Layers (from .tobj grass / grass2 directives)
	var grass_layers_arr: Array = t_entry.get("grass_layers", [])
	if not grass_layers_arr.is_empty():
		_build_terrain_grass_layers(t_entry, float(ws[0]), float(ws[2]), has_w, water_y)

	# Register any map-authored gas/fuel event entities into interactive refuel stations!
	for ent in t_entry.get("entities", []):
		if ent is Dictionary:
			var ekind := str(ent.get("kind", "")).to_lower()
			var ev_s := str(ent.get("event", "")).to_lower()
			var en_s := str(ent.get("name", "")).to_lower()
			if ekind == "event" and (ev_s.find("gas") != -1 or ev_s.find("fuel") != -1 or en_s.find("gas") != -1 or en_s.find("pemex") != -1):
				var ep: Array = ent.get("pos", [])
				if ep.size() >= 3:
					_gas_station_positions.append(Vector3(float(ep[0]), float(ep[1]), float(ep[2])))

	# Clear any proving-ground debug obstacle boxes (terrn2 maps provide their own visual meshes!)
	for oc in obstacles_root.get_children():
		oc.queue_free()
	_apply_graphics_settings()
	# Map AngelScript (races, missions, triggers) is not executed; say so instead of failing silently.
	var map_scripts: Array = t_entry.get("scripts", []) if t_entry.get("scripts", []) is Array else []
	if not map_scripts.is_empty():
		_show_hud_toast(Loc.tr_text("MAP SCRIPTS ARE NOT SUPPORTED YET"), 4.5)

func _update_terrain_chunk_lod(force: bool = false) -> void:
	if _terrain_chunk_records.is_empty():
		return
	if not force:
		_terrain_lod_counter += 1
		if (_terrain_lod_counter % 6) != 0:
			return
	var ref_pos := sim_node.get_vehicle_position() if (sim_node != null and sim_node.get_vehicle_count() > 0) else (camera.global_position if camera != null else Vector3.ZERO)
	# Always keep the chunk under the vehicle + all immediate neighbors at 1:1 native heightmap density so tires NEVER sink or hover!
	var min_hi_r := _terrain_chunk_radius * 1.45
	var hi_radius: float
	if gfx_preset == 0:
		hi_radius = min_hi_r
	else:
		var lod_dist := 95.0 if gfx_preset == 1 else (160.0 if gfx_preset == 2 else 280.0)
		hi_radius = maxf(min_hi_r, lod_dist + _terrain_chunk_radius * 0.85)
	var hi_dist_sq := hi_radius * hi_radius
	var hi_cnt := 0
	for rec in _terrain_chunk_records:
		var cpos: Vector3 = rec["center"]
		var dx := cpos.x - ref_pos.x
		var dz := cpos.z - ref_pos.z
		var want_hi := (dx * dx + dz * dz) <= hi_dist_sq
		if want_hi:
			hi_cnt += 1
		if want_hi != bool(rec["is_hi"]) or force:
			rec["is_hi"] = want_hi
			var mi: MeshInstance3D = rec["node"]
			if is_instance_valid(mi):
				mi.mesh = rec["mesh_hi"] if want_hi else rec["mesh_lo"]
	_prof_hi_chunks = hi_cnt

func _build_terrain_water_surface(world_x: float, world_z: float, water_y: float) -> void:
	if water_mesh_inst != null and is_instance_valid(water_mesh_inst):
		water_mesh_inst.queue_free()
	water_mesh_inst = MeshInstance3D.new()
	water_mesh_inst.name = "WaterSurface"
	var pm := PlaneMesh.new()
	var span_x := world_x + 2400.0
	var span_z := world_z + 2400.0
	pm.size = Vector2(span_x, span_z)
	pm.subdivide_width = 64
	pm.subdivide_depth = 64
	water_mesh_inst.mesh = pm
	water_mesh_inst.position = Vector3(world_x * 0.5, water_y, world_z * 0.5)
	water_mesh_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var wsh := Shader.new()
	wsh.code = WATER_SHADER_CODE
	var wmat := ShaderMaterial.new()
	wmat.shader = wsh
	water_mesh_inst.material_override = wmat
	add_child(water_mesh_inst)
	_sync_water_shader_atmosphere()

func _make_grass_tuft_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var add_quad := func(cx: float, cz: float, ax: float, az: float, h_scale: float) -> void:
		var v0 := Vector3(cx - ax, 0.0, cz - az)
		var v1 := Vector3(cx + ax, 0.0, cz + az)
		var v2 := Vector3(cx + ax, h_scale, cz + az)
		var v3 := Vector3(cx - ax, h_scale, cz - az)
		st.set_normal(Vector3.UP); st.set_uv(Vector2(0.0, 1.0)); st.add_vertex(v0)
		st.set_normal(Vector3.UP); st.set_uv(Vector2(1.0, 1.0)); st.add_vertex(v1)
		st.set_normal(Vector3.UP); st.set_uv(Vector2(1.0, 0.0)); st.add_vertex(v2)
		st.set_normal(Vector3.UP); st.set_uv(Vector2(0.0, 1.0)); st.add_vertex(v0)
		st.set_normal(Vector3.UP); st.set_uv(Vector2(1.0, 0.0)); st.add_vertex(v2)
		st.set_normal(Vector3.UP); st.set_uv(Vector2(0.0, 0.0)); st.add_vertex(v3)
	# Lush 3-tuft crossed-blade cluster per MultiMesh instance (3x meadow fullness at zero extra draw calls!)
	add_quad.call(0.0, 0.0, 0.55, 0.0, 1.0)
	add_quad.call(0.0, 0.0, 0.0, 0.55, 1.0)
	add_quad.call(0.42, 0.28, 0.42, 0.22, 0.85)
	add_quad.call(0.42, 0.28, -0.22, 0.42, 0.85)
	add_quad.call(-0.38, -0.32, 0.40, -0.26, 0.90)
	add_quad.call(-0.38, -0.32, 0.26, 0.40, 0.90)
	return st.commit()

func _build_terrain_grass_layers(t_entry: Dictionary, world_x: float, world_z: float, has_w: bool, water_y: float) -> void:
	if terrain_objects_root == null or sim_node == null:
		return
	var layers: Array = t_entry.get("grass_layers", [])
	if layers.is_empty():
		return
	var tex_dir: String = str(t_entry.get("dir", "")).path_join("textures")
	# Grass density/colour maps cover the original RoR map rectangle, which on stitched
	# multi-page terrains is only part of the terrain (see ModImporter "map_bounds").
	var bx0 := 0.0
	var bz0 := 0.0
	var bx1 := world_x
	var bz1 := world_z
	var mb: Array = t_entry.get("map_bounds", []) if t_entry.get("map_bounds", []) is Array else []
	if mb.size() >= 4 and float(mb[2]) > float(mb[0]) and float(mb[3]) > float(mb[1]):
		bx0 = float(mb[0])
		bz0 = float(mb[1])
		bx1 = float(mb[2])
		bz1 = float(mb[3])
	var tuft_mesh := _make_grass_tuft_mesh()
	var grass_sh := Shader.new()
	grass_sh.code = GRASS_TUFT_SHADER_CODE

	for li in range(layers.size()):
		var gl: Dictionary = layers[li]
		var gtex_file := str(gl.get("texture", ""))
		if gtex_file.is_empty():
			continue
		var gtex := _load_texture(tex_dir.path_join(gtex_file))
		if gtex == null:
			continue
		var g_range := clampf(float(gl.get("range", 80.0)), 25.0, 220.0)
		var g_sway_s := float(gl.get("sway_speed", 0.4))
		var g_sway_l := float(gl.get("sway_length", 0.1))
		var g_dens := clampf(float(gl.get("density", 0.6)), 0.05, 5.0)
		var min_x := maxf(0.18, float(gl.get("min_x", 0.5)))
		var min_y := maxf(0.18, float(gl.get("min_y", 0.4)))
		var max_x := maxf(min_x, float(gl.get("max_x", 1.1)))
		var max_y := maxf(min_y, float(gl.get("max_y", 0.9)))
		var min_h := float(gl.get("min_h", -9999.0))
		var max_h := float(gl.get("max_h", 9999.0))

		var dimg: Image = null
		var dmap_f := str(gl.get("density_map", ""))
		if not dmap_f.is_empty() and FileAccess.file_exists(tex_dir.path_join(dmap_f)):
			dimg = Image.load_from_file(tex_dir.path_join(dmap_f))
		var cimg: Image = null
		var cmap_f := str(gl.get("color_map", ""))
		if not cmap_f.is_empty() and FileAccess.file_exists(tex_dir.path_join(cmap_f)):
			cimg = Image.load_from_file(tex_dir.path_join(cmap_f))

		var gmat := ShaderMaterial.new()
		gmat.shader = grass_sh
		gmat.set_shader_parameter("grass_tex", gtex)
		gmat.set_shader_parameter("sway_speed", g_sway_s)
		gmat.set_shader_parameter("sway_length", g_sway_l)
		gmat.set_shader_parameter("fade_dist", g_range)

		# Deterministic spatial-chunked MultiMesh scatter (100m cells, capped for smooth 60-90 FPS on mobile!)
		var area_m2 := maxf(1.0, (bx1 - bx0) * (bz1 - bz0))
		var max_tufts := 20000
		var desired := mini(max_tufts, int(round(clampf(area_m2 * 0.014 * g_dens, 800.0, float(max_tufts)))))
		var grid_n := clampi(int(round(sqrt(float(desired)))), 28, 142)
		var cell_sz := 110.0
		var chunk_xforms: Dictionary = {}
		var chunk_colors: Dictionary = {}

		for gz in range(grid_n):
			for gx in range(grid_n):
				var h1 := float(((gx * 73856093 ^ gz * 19349663 ^ (li + 1) * 83492791) & 0xFFFF)) / 65535.0
				var h2 := float(((gx * 2971215073 ^ gz * 4806199 ^ (li + 7) * 15485863) & 0xFFFF)) / 65535.0
				var h3 := float(((gx * 1299709 ^ gz * 49979687 ^ (li + 13) * 32452843) & 0xFFFF)) / 65535.0
				var u := clampf((float(gx) + 0.15 + h1 * 0.70) / float(grid_n), 0.001, 0.999)
				var v := clampf((float(gz) + 0.15 + h2 * 0.70) / float(grid_n), 0.001, 0.999)
				if dimg != null:
					var dp := dimg.get_pixel(mini(dimg.get_width() - 1, int(u * float(dimg.get_width()))), mini(dimg.get_height() - 1, int(v * float(dimg.get_height()))))
					var dval := maxf(dp.r, maxf(dp.g, dp.b))
					if dval < 0.14 or h3 > dval:
						continue
				var wx := lerpf(bx0, bx1, u)
				var wz := lerpf(bz0, bz1, v)
				if wx < 0.0 or wz < 0.0 or wx > world_x or wz > world_z:
					continue
				var wy := float(sim_node.get_terrain_height_at(wx, wz))
				if wy < min_h or wy > max_h:
					continue
				if has_w and wy < water_y + 0.15:
					continue
				var sx := lerpf(min_x, max_x, h1)
				var sy := lerpf(min_y, max_y, h2)
				var yaw := h3 * TAU
				var basis := Basis(Vector3.UP, yaw).scaled(Vector3(sx, sy, sx))
				var xf := Transform3D(basis, Vector3(wx, wy - 0.04, wz))
				var tint := Color(1.0, 1.0, 1.0, 1.0)
				if cimg != null:
					tint = cimg.get_pixel(mini(cimg.get_width() - 1, int(u * float(cimg.get_width()))), mini(cimg.get_height() - 1, int(v * float(cimg.get_height()))))
					tint.a = 1.0
				var ck := "%d_%d" % [int(floorf(wx / cell_sz)), int(floorf(wz / cell_sz))]
				if not chunk_xforms.has(ck):
					chunk_xforms[ck] = []
					chunk_colors[ck] = []
				(chunk_xforms[ck] as Array).append(xf)
				(chunk_colors[ck] as Array).append(tint)

		for ck in chunk_xforms.keys():
			var xfs: Array = chunk_xforms[ck]
			var cols: Array = chunk_colors[ck]
			var cnt := xfs.size()
			if cnt <= 0:
				continue
			var mmi := MultiMeshInstance3D.new()
			mmi.name = "GrassL%d_%s" % [li, str(ck)]
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_colors = true
			mm.mesh = tuft_mesh
			mm.instance_count = cnt
			var min_p := Vector3(1e9, 1e9, 1e9)
			var max_p := Vector3(-1e9, -1e9, -1e9)
			for i in range(cnt):
				var xf_i: Transform3D = xfs[i]
				mm.set_instance_transform(i, xf_i)
				mm.set_instance_color(i, cols[i] as Color)
				min_p = min_p.min(xf_i.origin)
				max_p = max_p.max(xf_i.origin + Vector3(0.0, max_y, 0.0))
			mmi.multimesh = mm
			mmi.custom_aabb = AABB(min_p - Vector3(max_x, 0.2, max_x), (max_p - min_p) + Vector3(max_x * 2.0, 0.4, max_x * 2.0))
			mmi.material_override = gmat
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			var arad := mmi.custom_aabb.size.length() * 0.5
			mmi.set_meta("aabb_radius", arad)
			mmi.set_meta("base_vis_end", g_range)
			mmi.visibility_range_end = arad + g_range
			mmi.set_meta("is_minor_decor", true)
			mmi.layers = 4
			terrain_objects_root.add_child(mmi)

# ----------------------------------------------------------------------------
# Multi-Vehicle Visual Slots (1..5 simultaneous vehicles!)
# ----------------------------------------------------------------------------
func _clear_all_vehicle_slots() -> void:
	_clear_active_mirrors()
	for s in vehicle_slots:
		var r: Node3D = s.get("root", null)
		if is_instance_valid(r):
			r.queue_free()
	vehicle_slots.clear()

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

func _load_mat_tex_ref(tex_dir: String, ref_path: String) -> Texture2D:
	if ref_path.is_empty():
		return null
	if ref_path.begins_with("res://") or ref_path.begins_with("user://"):
		return _load_texture(ref_path)
	var direct := _load_texture(tex_dir.path_join(ref_path))
	if direct != null:
		return direct
	return _resolve_tex_png(tex_dir, ref_path)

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
		var sib_tex := _resolve_tex_png(tex_dir, em_str + ".png")
		if sib_tex != null:
			tex_off = sib_tex
			std.albedo_texture = sib_tex
			std.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			std.cull_mode = BaseMaterial3D.CULL_DISABLED
		elif dash_viewport != null:
			std.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			std.cull_mode = BaseMaterial3D.CULL_DISABLED
			std.albedo_texture = dash_viewport.get_texture()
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
	var bindings := sim_node.get_flare_material_types(actor_idx)
	var bindings_ci: Dictionary = {}
	for bk in bindings.keys():
		bindings_ci[str(bk).to_lower()] = str(bindings[bk])
	bindings_ci["__has_main_f"] = bool(sim_node.get_light_state_for(actor_idx).get("has_main_f", true))

	# 1. Load any extra .material definitions shipped with the vehicle (supports glass, cutouts, chrome, 2-frame anim_texture lights!)
	var extra_mats: Dictionary = entry.get("extra_materials", {})
	for em_name in extra_mats.keys():
		var em: Dictionary = extra_mats[em_name]
		var em_str: String = str(em_name)
		mats[em_str] = _build_standard_material_from_def(em_str, em, tex_dir, bindings_ci, out_anim_lights)

	# 2. ManagedMaterials parsed from .truck (overrides extra_materials if same name)
	var scr_tex := _get_procedural_scratch_texture()
	for mm in sim_node.get_managed_materials_for(actor_idx):
		var m_name: String = str(mm.get("name", ""))
		var effect: String = str(mm.get("effect", "")).strip_edges().to_lower()
		var tex1 := _resolve_tex_png(tex_dir, str(mm.get("tex1", "")))
		var tex2 := _resolve_tex_png(tex_dir, str(mm.get("tex2", "")))
		var tex3 := _resolve_tex_png(tex_dir, str(mm.get("tex3", "")))

		if effect == "flexmesh_transparent":
			if _is_ror_transparent_material_name(m_name) or _is_texture_fully_transparent(tex1):
				var inv_m := StandardMaterial3D.new()
				inv_m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
				inv_m.albedo_color = Color(0.0, 0.0, 0.0, 0.0)
				inv_m.set_meta("ror_invisible", true)
				mats[m_name] = inv_m
			else:
				var sm := ShaderMaterial.new()
				sm.shader = flex_glass_shader
				# Only these bundled windows have opposing inner/outer faces.
				# A mod can use a single sheet or share glass with its lamps.
				if tex_dir.begins_with("res://assets/vehicles/") and m_name in ["kurogane_s86_windows_glass", "kurogane_k250_glass"]:
					sm.set_meta("paired_panes", true)
				if tex1 != null: sm.set_shader_parameter("albedo_tex", tex1)
				if scr_tex != null: sm.set_shader_parameter("scratch_tex", scr_tex)
				sm.set_shader_parameter("scratches_enabled", 1.0 if scratches_enabled else 0.0)
				if tex2 != null:
					sm.set_shader_parameter("damage_tex", tex2)
					sm.set_shader_parameter("has_damage", true)
				else:
					sm.set_shader_parameter("has_damage", false)
				mats[m_name] = sm
		elif effect == "flexmesh_standard":
			var sm := ShaderMaterial.new()
			sm.shader = flex_std_shader
			if tex1 != null: sm.set_shader_parameter("albedo_tex", tex1)
			if scr_tex != null: sm.set_shader_parameter("scratch_tex", scr_tex)
			sm.set_shader_parameter("scratches_enabled", 1.0 if scratches_enabled else 0.0)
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
				sm.shader = flex_std_shader
				sm.set_shader_parameter("albedo_tex", tex1)
				if scr_tex != null: sm.set_shader_parameter("scratch_tex", scr_tex)
				sm.set_shader_parameter("scratches_enabled", 1.0 if scratches_enabled else 0.0)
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
		if bindings_ci.has(mm_low) and mats.has(m_name):
			var mm_mat: Material = mats[m_name]
			if not mm_mat.get_meta("ror_invisible", false):
				var has_mf_mm: bool = bool(sim_node.get_light_state_for(actor_idx).get("has_main_f", true)) if sim_node != null else true
				var role := _resolve_light_role_from_binding(str(bindings_ci[mm_low]), mm_low, has_mf_mm)
				var emit_col := _default_light_emit_color(role, mm_low)
				if mm_mat is ShaderMaterial:
					var smm := mm_mat as ShaderMaterial
					smm.set_shader_parameter("has_emission", true)
					if tex1 != null and smm.shader == flex_std_shader:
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
	dash_mat.albedo_texture = dash_viewport.get_texture()
	mats["renderdash"] = dash_mat
	return mats

func _get_procedural_scratch_texture() -> ImageTexture:
	if _procedural_scratch_tex != null:
		return _procedural_scratch_tex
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
	_procedural_scratch_tex = ImageTexture.create_from_image(img)
	return _procedural_scratch_tex

func _sample_vehicle_paint_color(tex: Texture2D) -> Color:
	if tex == null:
		return Color(0.55, 0.57, 0.60, 1.0)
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
	if sum_w <= 0.01:
		return Color(0.32, 0.34, 0.38, 1.0)
	return Color(clampf(sum_r / sum_w, 0.06, 0.95), clampf(sum_g / sum_w, 0.06, 0.95), clampf(sum_b / sum_w, 0.06, 0.95), 1.0)

func _analyze_texture_alpha(tex: Texture2D) -> String:
	if tex == null:
		return "none"
	var img := tex.get_image()
	if img == null or img.is_empty():
		return "opaque"
	var fmt := img.get_format()
	if fmt in [Image.FORMAT_L8, Image.FORMAT_RGB8, Image.FORMAT_R8, Image.FORMAT_RG8, Image.FORMAT_RGBF, Image.FORMAT_RGBH, Image.FORMAT_RGBE9995, Image.FORMAT_DXT1, Image.FORMAT_RGTC_R, Image.FORMAT_RGTC_RG, Image.FORMAT_ETC, Image.FORMAT_ETC2_RGB8]:
		return "opaque"
	if img.is_compressed():
		img = img.duplicate()
		img.decompress()
	var w := img.get_width()
	var h := img.get_height()
	if w <= 0 or h <= 0:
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
	if not has_opaque and not has_semi:
		return "empty"
	if has_semi:
		return "translucent"
	if has_zero:
		return "cutout"
	return "opaque"

func _is_texture_fully_transparent(tex: Texture2D) -> bool:
	if tex == null:
		return false
	var img := tex.get_image()
	if img == null or img.is_empty():
		return false
	if img.is_compressed():
		img = img.duplicate()
		img.decompress()
	var w := img.get_width()
	var h := img.get_height()
	if w <= 0 or h <= 0:
		return false
	var step_x := maxi(1, w / 8)
	var step_y := maxi(1, h / 8)
	var y := 0
	while y < h:
		var x := 0
		while x < w:
			if img.get_pixel(x, y).a > 0.03:
				return false
			x += step_x
		y += step_y
	return true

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

var _shared_ror_mat_cache: Dictionary = {}

func _resolve_material(mats: Dictionary, mat_name: String) -> Material:
	if mats.has(mat_name):
		return mats[mat_name]
	var low := mat_name.strip_edges().to_lower()
	for k in mats.keys():
		if str(k).to_lower() == low:
			return mats[k]
	# 2. Authentic upstream RoR shared material catalog (tracks/*, dashboard, dirwheel, seat, beacon, tracks/Chrome, wheel faces/bands, flares!)
	if _shared_ror_mat_cache.has(low):
		return _shared_ror_mat_cache[low]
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
			_shared_ror_mat_cache[low] = built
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
		fallback.albedo_texture = dash_viewport.get_texture()
	else:
		fallback.albedo_color = Color(0.35, 0.38, 0.42)
		fallback.roughness = 0.55
	return fallback

func _uses_dashboard_texture(mat: Material) -> bool:
	return mat is StandardMaterial3D and (mat as StandardMaterial3D).albedo_texture == dash_viewport.get_texture()

# Rims are rigid. Keep the original vertices and surface order for per-wheel material
# overrides. Never simplify flexbodies, tire bands or other deformable geometry.
func _build_rim_lods(source: Mesh) -> Mesh:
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

func _build_visual_slot(actor_idx: int, entry: Dictionary) -> Dictionary:
	var root_n := Node3D.new()
	root_n.name = "VehicleSlot_%d" % actor_idx
	vehicles_root.add_child(root_n)

	var body_mi := MeshInstance3D.new()
	body_mi.name = "BodyMesh"
	body_mi.extra_cull_margin = 2.5
	body_mi.ignore_occlusion_culling = true
	body_mi.material_override = fallback_body_mat
	root_n.add_child(body_mi)

	var wheel_mi := MeshInstance3D.new()
	wheel_mi.name = "WheelMesh"
	wheel_mi.extra_cull_margin = 2.5
	wheel_mi.ignore_occlusion_culling = true
	wheel_mi.material_override = fallback_wheel_mat
	root_n.add_child(wheel_mi)

	var beam_mi := MeshInstance3D.new()
	beam_mi.name = "BeamMesh"
	beam_mi.material_override = fallback_beam_mat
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

	var mesh_dir: String = str(entry.get("mesh_dir", ""))
	var tex_dir: String = str(entry.get("tex_dir", ""))
	var mesh_list: Array = entry.get("meshes", [])
	if not mesh_list.is_empty():
		var buffers: Dictionary = {}
		for mname in mesh_list:
			var stem := str(mname).get_basename()
			var bin_path := mesh_dir.path_join(stem + ".rormesh") if not mesh_dir.is_empty() else ""
			if not bin_path.is_empty() and FileAccess.file_exists(bin_path):
				buffers[str(mname)] = FileAccess.get_file_as_bytes(bin_path)
			else:
				var shared_m := ModImporter.find_shared_rormesh_path(str(mname))
				if not shared_m.is_empty():
					buffers[str(mname)] = FileAccess.get_file_as_bytes(shared_m)
		if not buffers.is_empty():
			sim_node.load_flexbody_meshes_for(actor_idx, buffers)

	slot["has_dashboard"] = false
	var detailed := sim_node.has_flexbodies_for(actor_idx)
	var anim_lights: Array = slot["anim_light_mats"]
	var mats := _build_managed_materials_for(actor_idx, entry, anim_lights)
	slot["mats"] = mats
	slot["mat_bindings"] = [] # [{mi, surf, mat_name}] for live 3D videocamera mirrors!
	var cab_material := sim_node.get_cab_material_for(actor_idx)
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
				if has_separate_light_mat and (mval as ShaderMaterial).shader == flex_std_shader:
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
					if is_body_paint and not is_excluded:
						slot["paintable_mats"].append(mval)
		for fb_info in sim_node.get_flexbody_infos_for(actor_idx):
			var mi := MeshInstance3D.new()
			var stem_name := str(fb_info.get("mesh", "part")).get_basename()
			mi.name = "Flex_" + stem_name
			# The extension updates bounds from live flex and tire vertices with 35 cm padding.
			# Another two metres kept wheels behind the cockpit camera in the draw list.
			mi.ignore_occlusion_culling = true
			var fb_mat_name := str(fb_info.get("material", ""))
			mi.material_override = _resolve_material(mats, fb_mat_name)
			if fb_info.has("rest_up"):
				mi.set_instance_shader_parameter("rest_up", fb_info["rest_up"])
			var fb_widx: int = int(fb_info.get("wheel_index", -1))
			var low_m_pre := stem_name.to_lower()
			var low_mat_pre := fb_mat_name.to_lower()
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
			mi.set_instance_shader_parameter("allow_scratches", 0.0 if disable_mesh_scratches else 1.0)
			if disable_mesh_scratches:
				mi.set_meta("ror_no_scratches", true)
			if bool(mi.material_override.get_meta("ror_invisible", false)):
				mi.visible = false
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			if not fb_mat_name.is_empty():
				slot["mat_bindings"].append({"mi": mi, "surf": -1, "mat_name": fb_mat_name})
			if _uses_dashboard_texture(mi.material_override):
				slot["has_dashboard"] = true
			# Prune shadow passes for interior, glass, underbody & tiny trim (-7..10 shadow DC & -18K shadow tris/car!)
			var low_m := stem_name.to_lower()
			if (
				low_m.find("interior") != -1 or low_m.find("glass") != -1 or low_m.find("windshield") != -1 or
				low_m.find("gauge") != -1 or low_m.find("mirror") != -1 or low_m.find("wind") != -1 or
				low_m.find("lens") != -1 or low_m.find("shock") != -1 or low_m.find("runninggear") != -1 or
				low_m.find("exhaust") != -1 or low_m.find("wiper") != -1 or low_m.find("doorpanel") != -1 or
				low_m.find("light") != -1 or low_m.find("lamp") != -1 or low_m.find("seat") != -1 or
				low_m.find("dash") != -1 or low_m.find("console") != -1 or low_m.find("engine") != -1 or
				low_m.find("radiator") != -1 or low_m.find("pedal") != -1 or low_m.find("badge") != -1 or
				low_m.find("emblem") != -1 or low_m.find("trim") != -1
			):
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			# A mod may combine structural panels and small details in one flexbody.
			# Never hide the whole mesh based on a substring in its filename.
			root_n.add_child(mi)
			slot["flex_instances"].append(mi)

		# Mesh names are local to the vehicle. Do not share across mods.
		var rim_meshes := {}
		for wr_info in sim_node.get_wheel_rim_infos_for(actor_idx):
			var widx := int(wr_info.get("wheel_idx", 0))
			var band_mat_name := str(wr_info.get("band_material", ""))
			var band_mat := _resolve_material(mats, band_mat_name)
			var tire_mi := MeshInstance3D.new()
			tire_mi.name = "Tire_%d" % widx
			tire_mi.ignore_occlusion_culling = true
			tire_mi.material_override = band_mat
			tire_mi.set_instance_shader_parameter("allow_scratches", 0.0)
			# A rubber tire band is NEVER transparent glass: hide procedural Tire_N whenever its band material
			# is invisible, alpha-blended, or uses flex_glass_shader (prevents ghost specular shell around 3D tires!)
			var band_is_alpha: bool = (band_mat is StandardMaterial3D and (band_mat as StandardMaterial3D).transparency == BaseMaterial3D.TRANSPARENCY_ALPHA)
			var band_is_glass: bool = (band_mat is ShaderMaterial and (band_mat as ShaderMaterial).shader == flex_glass_shader)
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
					rim_meshes[rim_key] = _build_rim_lods(static_rim)
				rim_mi.mesh = rim_meshes[rim_key]
			var rim_mats: PackedStringArray = wr_info.get("materials", PackedStringArray())
			if rim_mats.size() > 1 and static_rim != null:
				for si in range(mini(rim_mats.size(), static_rim.get_surface_count())):
					rim_mi.set_surface_override_material(si, _resolve_material(mats, rim_mats[si]))
			else:
				rim_mi.material_override = _resolve_material(mats, str(wr_info.get("rim_material", "")))
			root_n.add_child(rim_mi)
			slot["rim_instances"].append(rim_mi)

		for p_info in sim_node.get_prop_infos_for(actor_idx):
			var prop_mi := MeshInstance3D.new()
			var p_stem: String = str(p_info.get("mesh", "prop")).get_basename()
			prop_mi.name = "Prop_" + p_stem
			prop_mi.extra_cull_margin = 0.05
			prop_mi.ignore_occlusion_culling = true
			var static_prop: Mesh = p_info.get("static_mesh", null)
			if static_prop != null:
				prop_mi.mesh = static_prop
			var prop_mats: PackedStringArray = p_info.get("materials", PackedStringArray())
			if prop_mats.size() > 1 and static_prop != null:
				for si in range(mini(prop_mats.size(), static_prop.get_surface_count())):
					var surface_mat := _resolve_material(mats, prop_mats[si])
					prop_mi.set_surface_override_material(si, surface_mat)
					if _uses_dashboard_texture(surface_mat):
						slot["has_dashboard"] = true
					slot["mat_bindings"].append({"mi": prop_mi, "surf": si, "mat_name": str(prop_mats[si])})
			else:
				var pm_name := str(p_info.get("material", ""))
				if pm_name.is_empty() and prop_mats.size() == 1:
					pm_name = str(prop_mats[0])
				prop_mi.material_override = _resolve_material(mats, pm_name)
				if _uses_dashboard_texture(prop_mi.material_override):
					slot["has_dashboard"] = true
				if not pm_name.is_empty():
					slot["mat_bindings"].append({"mi": prop_mi, "surf": -1, "mat_name": pm_name})
			var low_p: String = p_stem.to_lower()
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
			root_n.add_child(prop_mi)
			slot["prop_instances"].append(prop_mi)


	wheel_mi.visible = sim_node.get_wheel_count_for(actor_idx) > slot["tire_instances"].size()
	var base_paint_col := Color(0.42, 0.44, 0.48, 1.0)
	for sm in slot.get("shader_mats", []):
		if sm is ShaderMaterial and (sm as ShaderMaterial).shader == flex_std_shader:
			var atex = (sm as ShaderMaterial).get_shader_parameter("albedo_tex")
			if atex is Texture2D:
				base_paint_col = _sample_vehicle_paint_color(atex)
				break
	_apply_vehicle_material_quality(slot)
	slot["base_paint_color"] = base_paint_col
	if tire_effects != null:
		tire_effects.set_actor_paint_color(actor_idx, base_paint_col)
	return slot

func _update_vehicle_lod_visibility() -> void:
	if sim_node == null:
		return
	var active_idx := sim_node.get_active_vehicle_index()
	var in_cockpit := (camera_mode == View.COCKPIT) and not is_walking
	_lod_in_cockpit = in_cockpit
	var show_dash := in_cockpit and active_idx >= 0 and active_idx < vehicle_slots.size() and bool(vehicle_slots[active_idx].get("has_dashboard", false))
	dash_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS if show_dash else SubViewport.UPDATE_DISABLED
	for i in range(vehicle_slots.size()):
		var s: Dictionary = vehicle_slots[i]
		# The dashboard is in front of the body only in the active cockpit.
		for mat: StandardMaterial3D in s.matte_mats:
			mat.render_priority = (-4 if in_cockpit and i == active_idx else -1) if gfx_preset <= 1 else 0
		var show_skin := not (overlay_mode == 4 and i == active_idx)
		var show_cabin := (i == active_idx) and (in_cockpit or camera_mode == View.FREE or is_walking or gfx_preset >= 2)
		for mi: MeshInstance3D in s.get("prop_instances", []):
			if not is_instance_valid(mi):
				continue
			var show_prop := show_skin and not bool(mi.get_meta("configurator_hidden", false))
			if mi.has_meta("is_cabin_detail"):
				show_prop = show_prop and show_cabin
			elif mi.has_meta("is_low_lod_part"):
				show_prop = show_prop and (gfx_preset >= 2 or (i == active_idx and in_cockpit))
			mi.visible = show_prop
		for mi: MeshInstance3D in s.get("flex_instances", []):
			if not is_instance_valid(mi):
				continue
			# Recompute both ways on spawn, preset/camera changes and leaving X-ray.
			mi.visible = (show_skin
				and not bool(mi.get_meta("configurator_hidden", false))
				and not bool(mi.get_meta("ror_shred_hidden", false))
				and not (mi.material_override != null and bool(mi.material_override.get_meta("ror_invisible", false))))

func _sync_active_vehicle_settings(play_starter: bool = false) -> void:
	var active_idx := sim_node.get_active_vehicle_index()
	if active_idx < 0 or active_idx >= vehicle_slots.size():
		return
	var entry: Dictionary = vehicle_slots[active_idx]["entry"]
	_sync_vehicle_reflection_layers()
	_probe_force_refresh = true
	_rebuild_active_mirrors()
	sim_node.set_steering_sensitivity(steering_sensitivity)
	sim_node.set_gearbox_mode(gearbox_mode)
	_apply_overlay_mode()
	is_reverse_engaged = (sim_node.get_current_gear() < 0)

	var redline := float(sim_node.get_engine_redline_rpm())
	var max_disp := maxf(3000.0, ceilf((redline * 1.25) / 1000.0) * 1000.0)
	gauge_cluster.redline_rpm = redline
	gauge_cluster.max_rpm = max_disp
	dash_gauges.redline_rpm = redline
	dash_gauges.max_rpm = max_disp

	cam_orbit_dist = float(entry.get("cam_dist", 5.5))
	cockpit_index = 0
	if camera_mode == View.RAIL and sim_node.get_camera_rail().is_empty(): camera_mode = View.ORBIT
	rail_position = 0.5
	orbit_velocity = Vector3.ZERO
	smoothed_cam_target = sim_node.get_orbit_center()
	var forward := sim_node.get_vehicle_direction()
	orbit_heading = atan2(-forward.x, -forward.z)
	_cam_manual_hold = 0.0
	_cam_reverse_active = false
	var has_eng: bool = sim_node.has_engine()
	if not has_eng:
		vehicle_audio.load_vehicle_sounds(entry, false)
		vehicle_audio.stop_engine_audio()
	elif not auto_start_engine:
		sim_node.set_ignition_contact(false)
		vehicle_audio.load_vehicle_sounds(entry, false)
		vehicle_audio.stop_engine_audio()
	else:
		vehicle_audio.load_vehicle_sounds(entry, play_starter)
	damage_diagram.set_damage_zones(sim_node.get_damage_zones())
	_last_impact_broken = sim_node.get_broken_beam_count()
	_last_puncture_events = int(sim_node.get_telemetry_dict().get("puncture_event_count", 0))
	_update_status_pill_display()
	_refresh_settings_labels()
	if couplers_panel != null and couplers_panel.visible:
		_rebuild_couplers_panel()
	if dummies_panel != null and dummies_panel.visible:
		_refresh_dummies_panel()

func _get_config_entry(v_idx: int, c_idx: int) -> Dictionary:
	if VEHICLE_CATALOG.is_empty():
		return {}
	var fam: Dictionary = VEHICLE_CATALOG[clampi(v_idx, 0, VEHICLE_CATALOG.size() - 1)]
	var cfgs: Array = fam.get("configs", [])
	if cfgs.is_empty():
		return {}
	return cfgs[clampi(c_idx, 0, cfgs.size() - 1)]

func _load_initial_vehicle() -> void:
	if VEHICLE_CATALOG.is_empty():
		return
	selected_vehicle_idx = clampi(selected_vehicle_idx, 0, VEHICLE_CATALOG.size() - 1)
	var cfgs: Array = VEHICLE_CATALOG[selected_vehicle_idx].get("configs", [])
	selected_config_idx = clampi(selected_config_idx, 0, max(0, cfgs.size() - 1))
	pending_vehicle_idx = selected_vehicle_idx
	pending_config_idx = selected_config_idx
	var entry := _get_config_entry(selected_vehicle_idx, selected_config_idx)
	if entry.is_empty():
		return
	var truck_text := _read_asset_text(entry["path"])
	if truck_text.is_empty():
		return
	_clear_all_vehicle_slots()
	if not sim_node.load_vehicle_from_text(truck_text, entry["path"], Vector3.ZERO):
		return
	overlay_mode = int(entry.get("default_overlay", 2))
	vehicle_slots.append(_build_visual_slot(0, entry))
	_sync_active_vehicle_settings()
	_update_all_vehicle_visuals()

func _spawn_additional_vehicle(v_idx: int, c_idx: int = 0) -> bool:
	if mp_client != null and mp_client.in_room:
		_show_hud_toast(Loc.rf("В мультиплеере используйте ЗАМЕНИТЬ для смены машины"))
		return false
	if VEHICLE_CATALOG.is_empty() or sim_node.get_vehicle_count() >= MAX_VEHICLES:
		return false
	var idx := clampi(v_idx, 0, VEHICLE_CATALOG.size() - 1)
	var cfgs: Array = VEHICLE_CATALOG[idx].get("configs", [])
	var cidx := clampi(c_idx, 0, max(0, cfgs.size() - 1))
	var entry := _get_config_entry(idx, cidx)
	if entry.is_empty():
		return false
	var truck_text := _read_asset_text(entry["path"])
	if truck_text.is_empty():
		return false
	var new_actor_idx: int = -1
	if _pending_spawn_at_freecam:
		new_actor_idx = sim_node.spawn_additional_vehicle_at(truck_text, entry["path"], _pending_spawn_pos, _pending_spawn_yaw)
		_pending_spawn_at_freecam = false
	else:
		new_actor_idx = sim_node.spawn_additional_vehicle(truck_text, entry["path"])
	if new_actor_idx < 0:
		return false
	selected_vehicle_idx = idx
	selected_config_idx = cidx
	vehicle_slots.append(_build_visual_slot(new_actor_idx, entry))
	_sync_active_vehicle_settings(true)
	sim_node.step_exact_substeps(500)
	_last_puncture_events = int(sim_node.get_telemetry_dict().get("puncture_event_count", 0))
	_update_all_vehicle_visuals()
	if mp_client != null and mp_client.in_room:
		mp_client.announce_local_vehicle(sim_node.get_vehicle_position(), 0.0)
	return true

func _replace_active_vehicle(v_idx: int, c_idx: int = 0) -> bool:
	if VEHICLE_CATALOG.is_empty():
		return false
	var idx := clampi(v_idx, 0, VEHICLE_CATALOG.size() - 1)
	if _is_vehicle_blocked_in_current_room(idx):
		_show_hud_toast(Loc.rf("Локальные ZIP-моды запрещены в этой комнате"))
		return false
	var cfgs: Array = VEHICLE_CATALOG[idx].get("configs", [])
	var cidx := clampi(c_idx, 0, max(0, cfgs.size() - 1))
	var entry := _get_config_entry(idx, cidx)
	if entry.is_empty():
		return false
	var truck_text := _read_asset_text(entry["path"])
	if truck_text.is_empty():
		return false
	if not sim_node.replace_active_vehicle(truck_text, entry["path"]):
		return false
	var a_idx := sim_node.get_active_vehicle_index()
	if a_idx >= 0 and a_idx < vehicle_slots.size():
		var old_r: Node3D = vehicle_slots[a_idx].get("root", null)
		if is_instance_valid(old_r):
			old_r.queue_free()
		vehicle_slots[a_idx] = _build_visual_slot(a_idx, entry)
	else:
		vehicle_slots.append(_build_visual_slot(a_idx, entry))
	selected_vehicle_idx = idx
	selected_config_idx = cidx
	_sync_active_vehicle_settings(true)
	sim_node.step_exact_substeps(500)
	_last_puncture_events = int(sim_node.get_telemetry_dict().get("puncture_event_count", 0))
	_update_all_vehicle_visuals()
	if mp_client != null and mp_client.in_room:
		mp_client.announce_local_vehicle(sim_node.get_vehicle_position(), 0.0)
	return true

func _remove_active_vehicle() -> bool:
	if sim_node.get_vehicle_count() <= 1:
		return false
	var a_idx := sim_node.get_active_vehicle_index()
	if not sim_node.remove_active_vehicle():
		return false
	if a_idx >= 0 and a_idx < vehicle_slots.size():
		var old_r: Node3D = vehicle_slots[a_idx].get("root", null)
		if is_instance_valid(old_r):
			old_r.queue_free()
		vehicle_slots.remove_at(a_idx)
	_sync_active_vehicle_settings()
	_update_all_vehicle_visuals()
	return true

func _switch_next_vehicle() -> void:
	if sim_node.get_vehicle_count() <= 1:
		return
	sim_node.switch_next_vehicle()
	_sync_active_vehicle_settings()

func _apply_overlay_mode() -> void:
	var cpp_mode: int = 2
	if overlay_mode == 0 or overlay_mode == 3 or overlay_mode == 4:
		cpp_mode = 0
	elif overlay_mode == 1:
		cpp_mode = 1
	if sim_node != null:
		sim_node.set_beam_overlay_mode(cpp_mode)
	var active_idx := sim_node.get_active_vehicle_index() if sim_node != null else -1
	var is_xray := (overlay_mode == 3 or overlay_mode == 4)
	for i in range(vehicle_slots.size()):
		var s: Dictionary = vehicle_slots[i]
		var beam_mi: MeshInstance3D = s["beam_mesh_inst"]
		if beam_mi != null:
			beam_mi.material_override = xray_beam_mat if (is_xray and i == active_idx) else fallback_beam_mat
	_update_vehicle_lod_visibility()
	if xray_telemetry_panel != null:
		xray_telemetry_panel.visible = is_xray and (app_state == AppState.PLAYING) and (not photo_mode_active)

func set_xray_mode(mode: int) -> void:
	# 0 = Off (Hidden), 1 = X-Ray + Live Telemetry, 2 = Skeleton Only + Live Telemetry
	if mode <= 0:
		overlay_mode = 2
	elif mode == 1:
		overlay_mode = 3
	else:
		overlay_mode = 4
	_apply_overlay_mode()
	_update_all_vehicle_visuals()
	_update_xray_telemetry_hud()
	_refresh_settings_labels()

func get_xray_mode() -> int:
	if overlay_mode == 3:
		return 1
	elif overlay_mode == 4:
		return 2
	return 0

func _update_xray_telemetry_hud() -> void:
	if xray_telemetry_panel == null or xray_telemetry_label == null or sim_node == null:
		return
	var is_xray := (overlay_mode == 3 or overlay_mode == 4) and (app_state == AppState.PLAYING) and (not photo_mode_active)
	xray_telemetry_panel.visible = is_xray
	if not is_xray or sim_node.get_vehicle_count() <= 0:
		return
	var aidx := sim_node.get_active_vehicle_index()
	var ct: Dictionary = sim_node.get_chassis_telemetry_for(aidx)
	if ct.is_empty():
		return
	var mode_tag := "X-RAY + TELEMETRY" if overlay_mode == 3 else "SKELETON + TELEMETRY"
	var lines: PackedStringArray = PackedStringArray()
	lines.append("%s   [F4]" % mode_tag)
	lines.append("MASS: %.0f kg | F/R: %.0f%% / %.0f%% | RIDE: %.0f mm" % [
		float(ct.get("mass_kg", 0.0)),
		float(ct.get("front_weight_pct", 50.0)),
		float(ct.get("rear_weight_pct", 50.0)),
		float(ct.get("ride_height_m", 0.0)) * 1000.0,
	])
	lines.append("SPD: %.1f km/h | RPM: %.0f | GEAR: %s | TRQ: %.0f Nm" % [
		float(ct.get("speed_kmh", 0.0)),
		float(ct.get("rpm", 0.0)),
		str(ct.get("gear_str", "N")),
		float(ct.get("torque_nm", 0.0)),
	])
	lines.append("PITCH: %+.1f° | ROLL: %+.1f° | SURF: %s" % [
		float(ct.get("pitch_deg", 0.0)),
		float(ct.get("roll_deg", 0.0)),
		str(ct.get("active_ground_model", "air")),
	])
	lines.append("BEAMS: %d | DEF: %d | BRK: %d | MAX STRESS: %.0f%%" % [
		int(ct.get("num_beams", 0)),
		int(ct.get("deformed_beams", 0)),
		int(ct.get("broken_beams", 0)),
		minf(999.0, float(ct.get("max_stress_ratio", 0.0)) * 100.0),
	])
	var whs: Array = ct.get("wheels", [])
	for wi in range(mini(whs.size(), 6)):
		var w: Dictionary = whs[wi]
		var st_tag := "DET" if bool(w.get("detached", false)) else ("SHR" if bool(w.get("shredded", false)) else ("FLT" if bool(w.get("punctured", false)) else "OK"))
		lines.append("%-3s %5.0fN | str %+5.1f° | slp %.2f | %.0fpsi | %s (%s)" % [
			str(w.get("label", "W")),
			float(w.get("normal_load_n", 0.0)),
			float(w.get("steer_deg", 0.0)),
			float(w.get("slip", 0.0)),
			float(w.get("pressure_psi", 34.0)),
			str(w.get("ground_model", "air")),
			st_tag,
		])
	var shks: Array = ct.get("shocks", [])
	if not shks.is_empty():
		var sh_parts: PackedStringArray = PackedStringArray()
		for si in range(mini(shks.size(), 4)):
			var sh: Dictionary = shks[si]
			sh_parts.append("S%d:%+.0fmm" % [si + 1, float(sh.get("compression_mm", 0.0))])
		lines.append("SHOCKS: " + "  ".join(sh_parts))
	lines.append("LEGEND: BLUE=Struct  GREEN=Shock  CYAN=Hydro  ORG=Cmd  RED=Deform  GOLD=CoM")
	xray_telemetry_label.text = "\n".join(lines)

func _update_all_vehicle_visuals() -> void:
	var n_actors := sim_node.get_vehicle_count()
	var active_idx := sim_node.get_active_vehicle_index()
	if n_actors > 1:
		sim_node.prepare_all_flexbodies_parallel()
	var is_xray := (overlay_mode == 3 or overlay_mode == 4)
	for i in range(mini(n_actors, vehicle_slots.size())):
		var s: Dictionary = vehicle_slots[i]
		var body_mi: MeshInstance3D = s["body_mesh_inst"]
		var wheel_mi: MeshInstance3D = s["wheel_mesh_inst"]
		var beam_mi: MeshInstance3D = s["beam_mesh_inst"]
		if sim_node.has_flexbodies_for(i):
			sim_node.update_flexbody_visuals_for(i, s["flex_instances"], s["tire_instances"], s["rim_instances"], s["prop_instances"])
		var show_grab_wire := node_grab_mode and node_grab_mesh_visible and (app_state == AppState.PLAYING) and (not photo_mode_active)
		beam_mi.visible = (overlay_mode != 2 and i == active_idx) or show_grab_wire
		if beam_mi.visible:
			beam_mi.material_override = xray_beam_mat if (is_xray and i == active_idx) else fallback_beam_mat
		if body_mi.visible or wheel_mi.visible or beam_mi.visible:
			sim_node.update_vehicle_meshes_for(i, body_mi if body_mi.visible else null, wheel_mi if wheel_mi.visible else null, beam_mi if beam_mi.visible else null)
		_update_vehicle_lamp_emission_for(i, s)
	_update_all_dummy_visuals()

func _update_all_dummy_visuals() -> void:
	if sim_node == null:
		return
	_dummy_cached_states = sim_node.get_dummy_states()
	if _dummy_cached_states.is_empty():
		if not _dummy_rigs.is_empty():
			for rig in _dummy_rigs.values():
				if is_instance_valid(rig):
					rig.queue_free()
			_dummy_rigs.clear()
		if camera_mode == View.DUMMY:
			camera_mode = View.ORBIT
			_refresh_settings_labels()
		return
	if _dummy_root == null:
		_dummy_root = Node3D.new()
		_dummy_root.name = "CrashDummiesRoot"
		add_child(_dummy_root)
	var active_ai: int = sim_node.get_active_vehicle_index()
	var seen_ids := {}
	for st in _dummy_cached_states:
		var did: int = int(st.get("id", -1))
		if did < 0:
			continue
		seen_ids[did] = true
		var rig: Node3D = _dummy_rigs.get(did, null)
		if rig == null or not is_instance_valid(rig):
			rig = CRASH_DUMMY_RIG_SCRIPT.new()
			rig.name = "CrashDummy_%d" % did
			rig.dummy_id = did
			_dummy_root.add_child(rig)
			_dummy_rigs[did] = rig
		rig.actor_idx = int(st.get("actor_idx", 0))
		rig.seat_slot = int(st.get("seat_slot", 0))
		rig.apply_state(st)
		var hide_head := false
		if camera_mode == View.DUMMY and did == _dummy_cam_id and not is_walking and not photo_mode_active:
			hide_head = true
		elif camera_mode == View.COCKPIT and not is_walking and not photo_mode_active and rig.actor_idx == active_ai and rig.seat_slot == 0 and not bool(st.get("ejected", false)):
			hide_head = true
		rig.set_head_visible(not hide_head)
	for old_id in _dummy_rigs.keys():
		if not seen_ids.has(old_id):
			var old_rig: Node3D = _dummy_rigs[old_id]
			if is_instance_valid(old_rig):
				old_rig.queue_free()
			_dummy_rigs.erase(old_id)

func _update_vehicle_lamp_emission_for(actor_idx: int, slot: Dictionary) -> void:
	# 1. Update authentic RoR 2-frame anim_texture light materials (blinkers, brake, reverse, markers, dash indicators!)
	#    Uses C++ get_light_state_for(actor_idx) so coupled trailers sync lights live with their towing truck!
	var anim_lights: Array = slot.get("anim_light_mats", [])
	var smats: Array = slot.get("shader_mats", [])
	if anim_lights.is_empty() and smats.is_empty():
		return
	var lst: Dictionary = sim_node.get_light_state_for(actor_idx)
	var has_pwr: bool = bool(lst.get("has_power", false))
	var bm: int = int(lst.get("blinker_mode", 0))
	var bp: bool = bool(lst.get("blinker_phase", false))
	var braking: bool = bool(lst.get("braking", false))
	var reversing: bool = bool(lst.get("reversing", false))
	var head_mode: int = int(lst.get("headlight_mode", 1 if bool(lst.get("headlights", false)) else 0))
	var head_on: bool = head_mode >= 1
	var high_on: bool = head_mode >= 2
	var fog_on: bool = bool(lst.get("fog_lights", false))
	var beacon_on: bool = bool(lst.get("beacons", false))
	var left_on: bool = ((bm == 1 or bm == 3) and bp)
	var right_on: bool = ((bm == 2 or bm == 3) and bp)
	var mat_health: Dictionary = lst.get("mat_health", {})
	var front_health: float = float(lst.get("front_health", 1.0))
	var rear_health: float = float(lst.get("rear_health", 1.0))
	if not anim_lights.is_empty():
		for al in anim_lights:
			var role: String = str(al.get("role", ""))
			var mlow: String = str(al.get("mat_low", ""))
			var is_gauge_or_dash := (mlow.find("gauge") != -1 or mlow.find("dash") != -1 or mlow.find("gps") != -1 or mlow.find("screen") != -1)
			var want_on: bool = false
			if role == "left":
				want_on = left_on
			elif role == "right":
				want_on = right_on
			elif role == "brake":
				want_on = braking
			elif role == "reverse":
				want_on = reversing
			elif role == "marker":
				want_on = (head_on or fog_on) if bool(al.get("bound", false)) else has_pwr
			elif role == "headlight":
				want_on = head_on
			elif role == "highbeam":
				want_on = high_on
			elif role == "fog":
				want_on = fog_on
			elif role == "beacon":
				want_on = beacon_on
			elif role == "tail":
				want_on = head_on or fog_on
			# Real crash light failure: smashed lamp housings extinguish/flicker their lens mesh too!
			var lamp_h := 1.0
			if want_on and not is_gauge_or_dash:
				if not mlow.is_empty() and mat_health.has(mlow):
					lamp_h = float(mat_health[mlow])
				elif role in ["headlight", "highbeam", "fog"]:
					lamp_h = front_health
				elif role in ["tail", "brake", "reverse"]:
					lamp_h = rear_health
				if lamp_h <= 0.05:
					want_on = false
			var want_energy := 0.0
			if want_on:
				if role in ["left", "right", "beacon"]:
					want_energy = 3.2
				elif role == "brake":
					want_energy = 3.0
				elif role == "highbeam":
					want_energy = 2.6
				elif role == "headlight":
					want_energy = 2.35 if high_on else 1.75
				elif role == "reverse":
					want_energy = 2.4
				else:
					want_energy = 1.85
				want_energy *= lamp_h
			if want_on != bool(al.get("last_on", false)) or absf(want_energy - float(al.get("last_energy", -1.0))) > 0.05:
				al["last_on"] = want_on
				al["last_energy"] = want_energy
				var mat_any: Material = al["mat"]
				if mat_any is StandardMaterial3D:
					var smat := mat_any as StandardMaterial3D
					if al["tex_on"] != al["tex_off"] and al["tex_off"] != null:
						smat.albedo_texture = al["tex_on"] if want_on else al["tex_off"]
					# Keep emission_enabled=true permanently and ONLY adjust energy -> ZERO shader pipeline stalls on hazard blink!
					smat.emission_energy_multiplier = want_energy
				elif mat_any is ShaderMaterial:
					(mat_any as ShaderMaterial).set_shader_parameter("emission_strength", want_energy)

	if smats.is_empty():
		return
	var any_lamp_on: bool = head_on or fog_on or beacon_on or braking or reversing or left_on or right_on
	if not any_lamp_on:
		if bool(slot.get("had_lamps", false)):
			slot["had_lamps"] = false
			slot["last_lamp_frame"] = -1
			for sm in smats:
				(sm as ShaderMaterial).set_shader_parameter("lamp_count", 0)
		return
	# Throttle lamp emitter uniform uploads when parked or unchanged (avoids 60fps C++->GDScript Dictionary churn during hazards!)
	var cur_frame := Engine.get_physics_frames()
	var state_sig := (1 if head_on else 0) | (2 if high_on else 0) | (4 if fog_on else 0) | (8 if beacon_on else 0) | (16 if braking else 0) | (32 if reversing else 0) | (64 if left_on else 0) | (128 if right_on else 0)
	var vpos := sim_node.get_vehicle_position_for(actor_idx)
	var last_vpos: Vector3 = slot.get("last_lamp_vpos", Vector3(1e9, 1e9, 1e9))
	if int(slot.get("last_lamp_sig", -1)) == state_sig and vpos.distance_squared_to(last_vpos) < 0.0004 and (cur_frame - int(slot.get("last_lamp_frame", -99))) < 6:
		return
	slot["last_lamp_sig"] = state_sig
	slot["last_lamp_vpos"] = vpos
	slot["last_lamp_frame"] = cur_frame

	var emitters: Array = sim_node.get_lamp_emitters_for(actor_idx)
	# Skip shader-space lamp emitters for light roles already rendered via authentic RoR materialflarebindings / anim_texture EMISSION!
	if not anim_lights.is_empty() and not emitters.is_empty():
		var bound_roles := {}
		for al in anim_lights:
			if bool(al.get("bound", false)) or al.get("tex_on") != al.get("tex_off"):
				bound_roles[str(al.get("role", ""))] = true
		if not bound_roles.is_empty():
			var filtered: Array = []
			for em in emitters:
				var et := str(em.get("type", ""))
				if (et == "f" and (bound_roles.has("headlight") or bound_roles.has("highbeam"))) \
					or (et == "u" and bound_roles.has("fog")) \
					or (et == "s" and (bound_roles.has("marker") or bound_roles.has("beacon"))) \
					or (et == "b" and bound_roles.has("brake")) \
					or (et == "t" and bound_roles.has("tail")) \
					or (et == "R" and bound_roles.has("reverse")) \
					or (et == "l" and bound_roles.has("left")) \
					or (et == "r" and bound_roles.has("right")):
					continue
				filtered.append(em)
			emitters = filtered
	var cnt := mini(emitters.size(), 16)
	if cnt == 0:
		if bool(slot.get("had_lamps", false)):
			slot["had_lamps"] = false
			for sm in smats:
				(sm as ShaderMaterial).set_shader_parameter("lamp_count", 0)
		return

	slot["had_lamps"] = true
	var pos_arr: Array[Vector4]
	var col_arr: Array[Vector4]
	var dir_arr: Array[Vector4]
	if slot.has("lamp_pos_arr"):
		pos_arr = slot["lamp_pos_arr"]
		col_arr = slot["lamp_col_arr"]
		dir_arr = slot["lamp_dir_arr"]
	else:
		pos_arr = []
		col_arr = []
		dir_arr = []
		pos_arr.resize(16)
		col_arr.resize(16)
		dir_arr.resize(16)
		slot["lamp_pos_arr"] = pos_arr
		slot["lamp_col_arr"] = col_arr
		slot["lamp_dir_arr"] = dir_arr
	for k in range(16):
		if k < cnt:
			var em: Dictionary = emitters[k]
			var p: Vector3 = em.get("pos", Vector3.ZERO)
			var rad: float = float(em.get("radius", 0.18))
			var c: Color = em.get("color", Color(1.0, 0.44, 0.0, 1.0))
			var en: float = float(em.get("energy", 2.8))
			var dv: Vector3 = em.get("dir", Vector3.ZERO)
			pos_arr[k] = Vector4(p.x, p.y, p.z, rad)
			col_arr[k] = Vector4(c.r, c.g, c.b, en)
			dir_arr[k] = Vector4(dv.x, dv.y, dv.z, 0.0)
		else:
			pos_arr[k] = Vector4.ZERO
			col_arr[k] = Vector4.ZERO
			dir_arr[k] = Vector4.ZERO
	for sm in smats:
		var mat := sm as ShaderMaterial
		mat.set_shader_parameter("lamp_count", cnt)
		mat.set_shader_parameter("lamp_pos_rad", pos_arr)
		mat.set_shader_parameter("lamp_col", col_arr)
		mat.set_shader_parameter("lamp_dir", dir_arr)

# ----------------------------------------------------------------------------
# Lightweight Explosion Visual Effect (pure shader/unshaded sphere, zero lights)
# ----------------------------------------------------------------------------
func _spawn_explosion_fx(world_pos: Vector3) -> void:
	var mi := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = 0.65
	sm.height = 1.30
	sm.radial_segments = 16
	sm.rings = 10
	mi.mesh = sm
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	mat.albedo_color = Color(1.0, 0.52, 0.14, 0.92)
	mi.material_override = mat
	effects_root.add_child(mi)
	mi.global_position = world_pos + Vector3(0.0, 0.4, 0.0)
	active_blasts.append({"node": mi, "mat": mat, "age": 0.0, "dur": 0.48})

func _update_explosion_fx(delta: float) -> void:
	var i := active_blasts.size() - 1
	while i >= 0:
		var b: Dictionary = active_blasts[i]
		b["age"] = float(b["age"]) + delta
		var t := float(b["age"]) / float(b["dur"])
		var mi: MeshInstance3D = b["node"]
		if t >= 1.0 or not is_instance_valid(mi):
			if is_instance_valid(mi):
				mi.queue_free()
			active_blasts.remove_at(i)
		else:
			var sc := 1.0 + t * 7.5
			mi.scale = Vector3.ONE * sc
			var mat: StandardMaterial3D = b["mat"]
			mat.albedo_color = Color(1.0, lerpf(0.68, 0.22, t), lerpf(0.24, 0.05, t), (1.0 - t) * (1.0 - t) * 0.92)
		i -= 1

# ----------------------------------------------------------------------------
# BeamNG-Style Map & Vehicle Selectors + Full Specs Inspector
# ----------------------------------------------------------------------------
func _terrain_display_name(t: Dictionary) -> String:
	if Loc.is_ru():
		var nr := str(t.get("name_ru", "")).strip_edges()
		if not nr.is_empty():
			return nr
	return str(t.get("name", "Map"))

func _terrain_display_desc(t: Dictionary) -> String:
	if Loc.is_ru():
		var dr := str(t.get("description_ru", "")).strip_edges()
		if not dr.is_empty():
			return dr
	return str(t.get("description", ""))

func _build_selector_cards() -> void:
	if map_selected_info != null:
		map_selected_info.custom_minimum_size = Vector2(120, 40)
		map_selected_info.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		map_selected_info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		map_selected_info.clip_text = false
		map_selected_info.max_lines_visible = 2
		map_selected_info.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS

	for c in map_grid.get_children():
		c.queue_free()
	map_card_panels.clear()

	for i in range(TERRAIN_CATALOG.size()):
		var t: Dictionary = TERRAIN_CATALOG[i]
		var ws_arr: Array = t.get("world_size", [512, 1, 512])
		var map_sub := ""
		var author_lbl := str(t.get("author", "Rixof"))
		if Loc.is_ru() and author_lbl == "Rixof Team":
			author_lbl = "Команда Rixof"
		if str(t.get("type", "")) == "proving_ground":
			map_sub = Loc.t(
				"%s  |  %dx%dm  |  Test Track & Barrier",
				"%s  |  %dx%d м  |  Полигон и краш-тест"
			) % [author_lbl, int(ws_arr[0]), int(ws_arr[2])]
		else:
			map_sub = Loc.t(
				"%s  |  %dx%dm  |  %d objects",
				"%s  |  %dx%d м  |  %d объектов"
			) % [author_lbl, int(ws_arr[0]), int(ws_arr[2]), (t.get("objects", []) as Array).size()]
		var card := _create_preview_card(
			_terrain_display_name(t),
			map_sub,
			str(t.get("preview", "")),
			Vector2(360, 190),
			124,
			func(): _on_map_card_selected(i)
		)
		map_grid.add_child(card)
		map_card_panels.append(card)

	_rebuild_vehicle_grid()
	_refresh_selector_highlights()

func _rebuild_vehicle_grid() -> void:
	for c in vehicle_grid.get_children():
		vehicle_grid.remove_child(c)
		c.queue_free()
	vehicle_card_panels.clear()

	if VEHICLE_CATALOG.is_empty():
		return

	if not garage_showing_configs:
		# BeamNG Step 1: Select Vehicle / Trailer / Prop Model (filtered by category tab!)
		vehicle_heading.text = Loc.t("VEHICLES  |  SELECT MODEL", "ТРАНСПОРТ  |  ВЫБОР МОДЕЛИ")
		btn_vehicle_back.text = Loc.t("CLOSE", "ЗАКРЫТЬ")
		specs_panel.visible = false
		if garage_filter_bar != null:
			garage_filter_bar.visible = true
		vehicle_grid.columns = 2
		garage_visible_vehicle_indices.clear()
		var mp_block_zip := _is_mp_local_zip_blocked()
		var modhub_lookup := _build_modhub_lookup() if mp_block_zip else {}
		for i in range(VEHICLE_CATALOG.size()):
			var fam: Dictionary = VEHICLE_CATALOG[i]
			var fcat := str(fam.get("category", "vehicle"))
			if garage_category_filter != "all" and fcat != garage_category_filter:
				continue
			garage_visible_vehicle_indices.append(i)
			var is_blocked := mp_block_zip and _is_vehicle_family_local_zip(fam, modhub_lookup)
			var cfgs: Array = fam.get("configs", [])
			var dts: Array = []
			for cfg in cfgs:
				var dt := str(cfg.get("drivetrain", ""))
				if not dt.is_empty() and not dts.has(dt):
					dts.append(dt)
			var dt_joined := "/".join(dts) if not dts.is_empty() else "2WD"
			var sub := Loc.rf("Локальный ZIP  |  Недоступно в комнате") if is_blocked else (
				("%d КОНФИГ.  |  %s" % [cfgs.size(), dt_joined]) if Loc.is_ru()
				else ("%d CONFIG%s  |  %s" % [cfgs.size(), "S" if cfgs.size() != 1 else "", dt_joined])
			)
			var card := _create_preview_card(
				str(fam.get("label", "Vehicle")),
				sub,
				str(fam.get("preview", "")),
				Vector2(360, 200),
				136,
				func(): _on_vehicle_model_clicked(i),
				is_blocked,
				Loc.rf("ZIP ЗАПРЕЩЁН В КОМНАТЕ") if is_blocked else ""
			)
			vehicle_grid.add_child(card)
			vehicle_card_panels.append(card)
	else:
		# BeamNG Step 2: Select Configuration + Live Specs Inspector
		pending_vehicle_idx = clampi(pending_vehicle_idx, 0, VEHICLE_CATALOG.size() - 1)
		var fam: Dictionary = VEHICLE_CATALOG[pending_vehicle_idx]
		var cfgs: Array = fam.get("configs", [])
		pending_config_idx = clampi(pending_config_idx, 0, max(0, cfgs.size() - 1))
		vehicle_heading.text = Loc.t("%s  |  %d CONFIGS", "%s  |  %d КОНФИГ.") % [str(fam.get("label", "VEHICLE")).to_upper(), cfgs.size()]
		btn_vehicle_back.text = Loc.t("MODELS", "МОДЕЛИ")
		specs_panel.visible = true
		if garage_filter_bar != null:
			garage_filter_bar.visible = false
		vehicle_grid.columns = 2
		for ci in range(cfgs.size()):
			var v: Dictionary = cfgs[ci]
			var dt_v: String = str(v.get("drivetrain", "2WD"))
			var is_non_eng: bool = (dt_v == "TRAILER" or dt_v == "PROP")
			var dt_disp: String = ("ПРИЦЕП" if dt_v == "TRAILER" else ("ОБЪЕКТ" if dt_v == "PROP" else dt_v)) if Loc.is_ru() else dt_v
			var cfg_sub: String = (
				Loc.t("%s  |  %d kg", "%s  |  %d кг") % [dt_disp, int(v.get("approx_mass_kg", 500))]
			) if is_non_eng else (
				Loc.t("%s  |  %.0f Nm  |  %d-Spd", "%s  |  %.0f Н·м  |  %d-ст.") % [
					dt_disp,
					float(v.get("torque_nm", 200.0)),
					int(v.get("gears", 5)),
				]
			)
			var card := _create_preview_card(
				str(v.get("label", "Config")),
				cfg_sub,
				str(v.get("preview", "")),
				Vector2(230, 166),
				104,
				func(): _on_vehicle_config_selected(ci)
			)
			vehicle_grid.add_child(card)
			vehicle_card_panels.append(card)

func _create_preview_card(title: String, subtitle: String, preview_path: String, min_sz: Vector2, thumb_h: int, on_click: Callable, is_disabled: bool = false, disabled_badge: String = "") -> PanelContainer:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.custom_minimum_size = min_sz
	card.mouse_filter = Control.MOUSE_FILTER_PASS
	card.set_meta("mp_disabled", is_disabled)

	var vbox := VBoxContainer.new()
	vbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vbox.add_theme_constant_override("separation", 5)
	card.add_child(vbox)

	var tex_rect := TextureRect.new()
	tex_rect.custom_minimum_size = Vector2(0, thumb_h)
	tex_rect.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tex_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tex_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	tex_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var tex := _load_texture(preview_path)
	if tex != null:
		tex_rect.texture = tex
	else:
		var ph := ColorRect.new()
		ph.color = Color(0.13, 0.16, 0.21, 1.0)
		ph.set_anchors_preset(Control.PRESET_FULL_RECT)
		ph.mouse_filter = Control.MOUSE_FILTER_IGNORE
		tex_rect.add_child(ph)
	if is_disabled:
		tex_rect.modulate = Color(0.42, 0.44, 0.47, 0.58)
		var dim := ColorRect.new()
		dim.color = Color(0.06, 0.07, 0.09, 0.52)
		dim.set_anchors_preset(Control.PRESET_FULL_RECT)
		dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
		tex_rect.add_child(dim)
		if not disabled_badge.is_empty():
			var badge_wrap := CenterContainer.new()
			badge_wrap.set_anchors_preset(Control.PRESET_FULL_RECT)
			badge_wrap.mouse_filter = Control.MOUSE_FILTER_IGNORE
			var badge_panel := PanelContainer.new()
			badge_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
			_style_panel(badge_panel, Color(0.08, 0.09, 0.12, 0.90), Color(0.24, 0.28, 0.35, 0.72), 6, 10, 4, 1)
			var badge_lbl := Label.new()
			badge_lbl.text = disabled_badge
			badge_lbl.add_theme_font_size_override("font_size", 11)
			badge_lbl.add_theme_color_override("font_color", Color(0.62, 0.66, 0.72, 0.92))
			badge_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
			badge_panel.add_child(badge_lbl)
			badge_wrap.add_child(badge_panel)
			tex_rect.add_child(badge_wrap)
	vbox.add_child(tex_rect)

	var lbl_title := Label.new()
	lbl_title.text = title
	lbl_title.custom_minimum_size = Vector2(10, 0)
	lbl_title.clip_text = true
	lbl_title.add_theme_font_size_override("font_size", 14)
	lbl_title.add_theme_color_override("font_color", Color(0.46, 0.49, 0.54, 0.85) if is_disabled else Color(0.96, 0.98, 1.0))
	lbl_title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	lbl_title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vbox.add_child(lbl_title)

	var lbl_sub := Label.new()
	lbl_sub.text = subtitle
	lbl_sub.custom_minimum_size = Vector2(10, 0)
	lbl_sub.clip_text = true
	lbl_sub.add_theme_font_size_override("font_size", 11)
	lbl_sub.add_theme_color_override("font_color", Color(0.38, 0.41, 0.46, 0.80) if is_disabled else Color(0.65, 0.72, 0.80))
	lbl_sub.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	lbl_sub.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vbox.add_child(lbl_sub)

	var click_btn := Button.new()
	click_btn.name = "CardClickBtn"
	click_btn.flat = true
	click_btn.disabled = is_disabled
	click_btn.mouse_filter = Control.MOUSE_FILTER_IGNORE if is_disabled else Control.MOUSE_FILTER_PASS
	click_btn.set_anchors_preset(Control.PRESET_FULL_RECT)
	click_btn.focus_mode = Control.FOCUS_NONE if is_disabled else Control.FOCUS_ALL
	if not is_disabled:
		click_btn.pressed.connect(func():
			if using_gamepad_hud or _ui_scroll_accum < 14.0:
				on_click.call()
		)
	card.add_child(click_btn)
	return card

func _add_spec_row(key_text: String, val_text: String) -> void:
	var row := HBoxContainer.new()
	var k := Label.new()
	k.text = key_text
	k.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	k.add_theme_font_size_override("font_size", 12)
	k.add_theme_color_override("font_color", Color(0.60, 0.67, 0.76))
	var v := Label.new()
	v.text = val_text
	v.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	v.add_theme_font_size_override("font_size", 12)
	v.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0))
	row.add_child(k)
	row.add_child(v)
	specs_list.add_child(row)

func _refresh_vehicle_specs_panel() -> void:
	if VEHICLE_CATALOG.is_empty():
		return
	var v_cnt := sim_node.get_vehicle_count()
	var in_mp_room := (mp_client != null and mp_client.in_room)
	var cur_blocked := _is_vehicle_blocked_in_current_room(pending_vehicle_idx)
	vehicle_slot_count_label.text = Loc.t("ACTIVE VEHICLES: %d / %d", "АКТИВНЫЙ ТРАНСПОРТ: %d / %d") % [v_cnt, MAX_VEHICLES]
	btn_vehicle_spawn_new.text = Loc.rf("1 АВТО В MP") if in_mp_room else (Loc.t("SPAWN NEW (%d/%d)", "ДОБАВИТЬ (%d/%d)") % [v_cnt, MAX_VEHICLES])
	btn_vehicle_spawn_new.disabled = (v_cnt >= MAX_VEHICLES) or in_mp_room or cur_blocked
	btn_vehicle_replace.text = Loc.rf("ZIP ЗАПРЕЩЁН") if cur_blocked else Loc.t("REPLACE", "ЗАМЕНИТЬ")
	btn_vehicle_replace.disabled = cur_blocked

	if not garage_showing_configs:
		return

	var v := _get_config_entry(pending_vehicle_idx, pending_config_idx)
	if v.is_empty():
		return
	specs_title.text = str(v.get("label", "Vehicle"))
	specs_preview.texture = _load_texture(str(v.get("preview", "")))

	for c in specs_list.get_children():
		c.queue_free()

	var dt_spec: String = str(v.get("drivetrain", "2WD"))
	var is_non_eng_spec: bool = (dt_spec == "TRAILER" or dt_spec == "PROP")
	var dt_val_lbl: String = ("ПРИЦЕП" if dt_spec == "TRAILER" else ("ОБЪЕКТ" if dt_spec == "PROP" else dt_spec)) if Loc.is_ru() else dt_spec
	_add_spec_row(
		Loc.t("TYPE", "ТИП") if is_non_eng_spec else Loc.t("DRIVETRAIN", "ПРИВОД"),
		dt_val_lbl
	)
	if not is_non_eng_spec:
		var eng_name := str(v.get("engine_type", "Gasoline"))
		if Loc.is_ru():
			var eng_ru := str(v.get("engine_type_ru", "")).strip_edges()
			if not eng_ru.is_empty():
				eng_name = eng_ru
		_add_spec_row(
			Loc.t("ENGINE", "ДВИГАТЕЛЬ"),
			Loc.t("%s  |  %.0f Nm", "%s  |  %.0f Н·м") % [eng_name, float(v.get("torque_nm", 0.0))]
		)
		_add_spec_row(
			Loc.t("RPM RANGE", "ОБОРОТЫ"),
			Loc.t("%d - %d RPM", "%d - %d об/мин") % [int(v.get("idle_rpm", 800)), int(v.get("max_rpm", 5500))]
		)
		_add_spec_row(
			Loc.t("TRANSMISSION", "КПП"),
			Loc.t("%d-Speed Auto / Manual", "%d-ст. Автомат / Механика") % int(v.get("gears", 5))
		)
		_add_spec_row(
			Loc.t("TOP SPEED (EST.)", "МАКС. СКОРОСТЬ"),
			Loc.t("~%d km/h", "~%d км/ч") % int(v.get("est_top_speed_kmh", 180))
		)
	elif dt_spec == "TRAILER":
		_add_spec_row(Loc.t("COUPLING", "СЦЕПКА"), Loc.t("5th Wheel / Drawbar / Road-Train", "Седло / Дышло / Автопоезд"))
	else:
		_add_spec_row(Loc.t("PHYSICS", "ФИЗИКА"), Loc.t("Deformable Soft-Body Prop", "Деформируемый объект"))
	_add_spec_row(Loc.t("WEIGHT", "МАССА"), Loc.t("%d kg", "%d кг") % int(v.get("approx_mass_kg", 1000)))
	var cmd_cnt := int(v.get("command_count", 0))
	if cmd_cnt > 0:
		_add_spec_row(Loc.t("COMMANDS", "КОМАНДЫ"), Loc.t("%d Interactive Controls", "%d интеракт. элементов") % cmd_cnt)
	var struct_str := ("FlexBody" if bool(v.get("has_flexbodies", false)) else Loc.t("Node-Beam", "Узлы-балки"))
	if int(v.get("node_count", 0)) > 0:
		struct_str += Loc.t(" (%d n / %d b)", " (%d узл. / %d бал.)") % [int(v.get("node_count", 0)), int(v.get("beam_count", 0))]
	_add_spec_row(Loc.t("STRUCTURE", "СТРУКТУРА"), struct_str)

func _refresh_selector_highlights() -> void:
	for i in range(map_card_panels.size()):
		var sel := (i == pending_terrain_idx)
		map_card_panels[i].add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_ASPHALT_HOVER if sel else RixofUI.COL_ASPHALT, 2, 10, 10, 8, 8))
		RixofUI.set_left_indicator(map_card_panels[i], sel, RixofUI.COL_ACCENT, 3.0)
	if not TERRAIN_CATALOG.is_empty():
		var t: Dictionary = TERRAIN_CATALOG[clampi(pending_terrain_idx, 0, TERRAIN_CATALOG.size() - 1)]
		map_selected_info.text = "%s — %s" % [_terrain_display_name(t), _terrain_display_desc(t)]

	for i in range(vehicle_card_panels.size()):
		var card: PanelContainer = vehicle_card_panels[i]
		if bool(card.get_meta("mp_disabled", false)):
			card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.graphite(0.72), 2, 10, 10, 8, 8))
			RixofUI.set_left_indicator(card, false)
			continue
		var sel := false
		if garage_showing_configs:
			sel = (i == pending_config_idx)
		elif i < garage_visible_vehicle_indices.size():
			sel = (int(garage_visible_vehicle_indices[i]) == pending_vehicle_idx)
		card.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_ASPHALT_HOVER if sel else RixofUI.COL_ASPHALT, 2, 10, 10, 8, 8))
		RixofUI.set_left_indicator(card, sel, RixofUI.COL_ACCENT, 3.0)
	_refresh_vehicle_specs_panel()

# ----------------------------------------------------------------------------
# Persistent Settings + Garage Category Filters + Universal On-Device MODS UI
# ----------------------------------------------------------------------------
func _load_persistent_settings() -> void:
	language_code = Loc.detect_system_language()
	var cfg := ConfigFile.new()
	if cfg.load(SETTINGS_CFG_PATH) == OK:
		if cfg.has_section_key("general", "language"):
			var saved_lang := str(cfg.get_value("general", "language", language_code)).to_lower()
			language_code = "ru" if saved_lang.begins_with("ru") else "en"
		var previous := 1 if bool(cfg.get_value("gameplay", "simplified_physics", false)) else 0
		var saved: Variant = cfg.get_value("gameplay", "physics_detail", previous)
		physics_detail = (1 if int(saved) > 0 else 0) if typeof(saved) == TYPE_INT else 0
		lite_prompt_dismissed = bool(cfg.get_value("gameplay", "lite_prompt_dismissed", false))
		camera_static = true
		cam_auto_return = bool(cfg.get_value("gameplay", "cam_auto_return", true))
		cam_reverse_look = bool(cfg.get_value("gameplay", "cam_reverse_look", true))
		node_grab_mesh_visible = bool(cfg.get_value("gameplay", "node_grab_mesh_visible", true))
		live_repair_enabled = bool(cfg.get_value("gameplay", "live_repair_enabled", false))
		fire_enabled = bool(cfg.get_value("gameplay", "fire_enabled", true))
		show_cockpit_hud_gauges = bool(cfg.get_value("gameplay", "show_cockpit_hud_gauges", true))
		photo_watermark_enabled = bool(cfg.get_value("gameplay", "photo_watermark_enabled", true))
		steering_mode = clampi(int(cfg.get_value("controls", "steering_mode", 0)), 0, 2)
		saved_slowmo_scale = clampf(float(cfg.get_value("gameplay", "saved_slowmo_scale", 0.50)), 0.05, 0.90)
		camera_fov_exterior = clampf(float(cfg.get_value("camera", "fov_exterior", 65.0)), 45.0, 110.0)
		camera_fov_cockpit = clampf(float(cfg.get_value("camera", "fov_cockpit", 76.0)), 50.0, 115.0)
		audio_acoustics_enabled = bool(cfg.get_value("audio", "acoustics_enabled", true))
		tracks_lifetime_idx = clampi(int(cfg.get_value("graphics", "tracks_lifetime_idx", 1)), 0, 3)
		dynamic_target_fps = int(cfg.get_value("graphics", "dynamic_target_fps", 0))
		if dynamic_target_fps not in DYNAMIC_TARGETS:
			dynamic_target_fps = 0
		frame_limit = int(cfg.get_value("graphics", "frame_limit", 60))
		time_hours = fposmod(float(cfg.get_value("graphics", "time_hours", LIGHTING.hour_for_mode(int(cfg.get_value("graphics", "time_of_day", 0))))), 24.0)
		time_flow_enabled = bool(cfg.get_value("graphics", "time_flow_enabled", false))
		_tod_weights = LIGHTING.tod_weights(time_hours)
		time_of_day = LIGHTING.phase(_tod_weights)
		light_exposure_scale = clampf(float(cfg.get_value("graphics", "light_exposure_scale", 1.0)), 0.70, 1.35)
		light_shadow_dist_idx = clampi(int(cfg.get_value("graphics", "light_shadow_dist_idx", 1)), 0, 2)
		light_dynamic_headlights = bool(cfg.get_value("graphics", "light_dynamic_headlights", true))
		light_bloom_enabled = bool(cfg.get_value("graphics", "light_bloom_enabled", OS.get_name() != "Android"))
		scratches_enabled = bool(cfg.get_value("graphics", "scratches_enabled", true))
		if not FRAME_LIMITS.has(frame_limit):
			frame_limit = 60
		aa_mode = clampi(int(cfg.get_value("graphics", "aa_mode", 0)), 0, AA_LABELS.size() - 1)
		if cfg.has_section_key("graphics", "gfx_preset"):
			_has_saved_gfx_settings = true
			var saved_schema := int(cfg.get_value("graphics", "gfx_schema_v", 1))
			gfx_preset = clampi(int(cfg.get_value("graphics", "gfx_preset", 3)), 0, GFX_PRESET_LABELS.size() - 1)
			if saved_schema < GFX_SCHEMA_VERSION and gfx_preset <= 3:
				# Upgrade stale pre-1.1 preset values (e.g. old MEDIUM 85%/mirrors ON) to the optimized 1.1 preset table
				_load_preset_defaults_only(gfx_preset)
				cfg.set_value("graphics", "gfx_schema_v", GFX_SCHEMA_VERSION)
				cfg.set_value("graphics", "render_scale_idx", render_scale_idx)
				cfg.set_value("graphics", "shadow_quality", shadow_quality)
				cfg.set_value("graphics", "view_distance_idx", view_distance_idx)
				cfg.set_value("graphics", "tire_smoke_quality", tire_smoke_quality)
				cfg.set_value("graphics", "skidmarks_quality", skidmarks_quality)
				cfg.set_value("graphics", "reflections_quality", reflections_quality)
				cfg.set_value("graphics", "mirrors_quality", mirrors_quality)
				cfg.save(SETTINGS_CFG_PATH)
			else:
				render_scale_idx = clampi(int(cfg.get_value("graphics", "render_scale_idx", 4)), 0, RENDER_SCALE_VALUES.size() - 1)
				shadow_quality = clampi(int(cfg.get_value("graphics", "shadow_quality", 2)), 0, 2)
				view_distance_idx = clampi(int(cfg.get_value("graphics", "view_distance_idx", 3)), 0, VIEW_DIST_FAR.size() - 1)
				tire_smoke_quality = clampi(int(cfg.get_value("graphics", "tire_smoke_quality", 2)), 0, 3)
				skidmarks_quality = clampi(int(cfg.get_value("graphics", "skidmarks_quality", 2)), 0, 3)
				reflections_quality = clampi(int(cfg.get_value("graphics", "reflections_quality", 2)), 0, 3)
				mirrors_quality = clampi(int(cfg.get_value("graphics", "mirrors_quality", 2)), 0, 3)
		var anchor: Variant = cfg.get_value("hud", "gauge_anchor", gauge_anchor)
		if anchor is Vector2 and anchor.is_finite():
			gauge_anchor = anchor.clamp(Vector2.ZERO, Vector2.ONE)
		gauge_zoom = clampf(float(cfg.get_value("hud", "gauge_zoom", 1.0)), 0.6, 1.6)
		var def_edge := 20.0 if (OS.get_name() in ["Android", "iOS"]) else 0.0
		hud_edge_margin = clampf(float(cfg.get_value("hud", "edge_margin", def_edge)), 0.0, 80.0)
		hud_custom_layout.clear()
		if cfg.has_section("hud_layout"):
			for item_id in HUD_LAYOUT_BASE_SIZES.keys():
				if cfg.has_section_key("hud_layout", item_id + "_anchor") or cfg.has_section_key("hud_layout", item_id + "_scale"):
					var a_v: Variant = cfg.get_value("hud_layout", item_id + "_anchor", Vector2(0.5, 1.0))
					var s_v: float = clampf(float(cfg.get_value("hud_layout", item_id + "_scale", 1.0)), 0.55, 1.85)
					if a_v is Vector2 and a_v.is_finite():
						hud_custom_layout[item_id] = {"anchor": (a_v as Vector2).clamp(Vector2.ZERO, Vector2.ONE), "scale": s_v}
		show_fps_counter = bool(cfg.get_value("hud", "show_fps_counter", false))
		show_vehicle_name = bool(cfg.get_value("hud", "show_vehicle_name", false))
		show_damage_counter = bool(cfg.get_value("hud", "show_damage_counter", true))
		developer_mode = bool(cfg.get_value("mods", "developer_mode", false))
		var saved_url := str(cfg.get_value("mods", "api_base_url", "https://repo-rixof.nyxora.top")).strip_edges().trim_suffix("/")
		if saved_url.is_empty() or saved_url == "https://mods.skrinvex.com":
			saved_url = "https://repo-rixof.nyxora.top"
			cfg.set_value("mods", "api_base_url", saved_url)
			cfg.save(SETTINGS_CFG_PATH)
		modhub_api_url = saved_url
		pc_show_touch_hud = bool(cfg.get_value("controls", "pc_show_touch_hud", false))
		analog_pedals = bool(cfg.get_value("controls", "analog_pedals", false))
		mp_nickname = MULTIPLAYER_CLIENT_SCRIPT.filter_nickname(str(cfg.get_value("multiplayer", "nickname", "")))
		mp_nickname_set = bool(cfg.get_value("multiplayer", "nickname_set", false)) and bool(MULTIPLAYER_CLIENT_SCRIPT.validate_nickname(mp_nickname)["ok"])
		var saved_mp_url := str(cfg.get_value("multiplayer", "server_url", MULTIPLAYER_CLIENT_SCRIPT.DEFAULT_SERVER_URL)).strip_edges().trim_suffix("/")
		mp_server_url = saved_mp_url if not saved_mp_url.is_empty() else MULTIPLAYER_CLIENT_SCRIPT.DEFAULT_SERVER_URL
	Loc.set_lang(language_code)

func _save_persistent_settings() -> void:
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS_CFG_PATH)
	cfg.set_value("general", "language", language_code)
	cfg.set_value("gameplay", "physics_detail", physics_detail)
	cfg.set_value("gameplay", "lite_prompt_dismissed", lite_prompt_dismissed)
	cfg.set_value("gameplay", "camera_static", camera_static)
	cfg.set_value("gameplay", "cam_auto_return", cam_auto_return)
	cfg.set_value("gameplay", "cam_reverse_look", cam_reverse_look)
	cfg.set_value("gameplay", "node_grab_mesh_visible", node_grab_mesh_visible)
	cfg.set_value("gameplay", "live_repair_enabled", live_repair_enabled)
	cfg.set_value("gameplay", "fire_enabled", fire_enabled)
	cfg.set_value("gameplay", "show_cockpit_hud_gauges", show_cockpit_hud_gauges)
	cfg.set_value("hud", "show_fps_counter", show_fps_counter)
	cfg.set_value("hud", "show_vehicle_name", show_vehicle_name)
	cfg.set_value("hud", "show_damage_counter", show_damage_counter)
	cfg.set_value("gameplay", "photo_watermark_enabled", photo_watermark_enabled)
	cfg.set_value("gameplay", "saved_slowmo_scale", saved_slowmo_scale)
	cfg.set_value("camera", "fov_exterior", camera_fov_exterior)
	cfg.set_value("camera", "fov_cockpit", camera_fov_cockpit)
	cfg.set_value("audio", "acoustics_enabled", audio_acoustics_enabled)
	cfg.set_value("controls", "steering_mode", steering_mode)
	cfg.set_value("graphics", "tracks_lifetime_idx", tracks_lifetime_idx)
	cfg.set_value("graphics", "light_exposure_scale", light_exposure_scale)
	cfg.set_value("graphics", "light_shadow_dist_idx", light_shadow_dist_idx)
	cfg.set_value("graphics", "light_dynamic_headlights", light_dynamic_headlights)
	cfg.set_value("graphics", "light_bloom_enabled", light_bloom_enabled)
	cfg.set_value("graphics", "scratches_enabled", scratches_enabled)
	if cfg.has_section_key("gameplay", "simplified_physics"):
		cfg.erase_section_key("gameplay", "simplified_physics")
	cfg.set_value("graphics", "frame_limit", frame_limit)
	cfg.set_value("graphics", "dynamic_target_fps", dynamic_target_fps)
	cfg.set_value("graphics", "time_of_day", time_of_day)
	cfg.set_value("graphics", "time_hours", time_hours)
	cfg.set_value("graphics", "time_flow_enabled", time_flow_enabled)
	cfg.set_value("graphics", "gfx_schema_v", GFX_SCHEMA_VERSION)
	cfg.set_value("graphics", "gfx_preset", gfx_preset)
	cfg.set_value("graphics", "render_scale_idx", render_scale_idx)
	cfg.set_value("graphics", "aa_mode", aa_mode)
	cfg.set_value("graphics", "shadow_quality", shadow_quality)
	cfg.set_value("graphics", "view_distance_idx", view_distance_idx)
	cfg.set_value("graphics", "tire_smoke_quality", tire_smoke_quality)
	cfg.set_value("graphics", "skidmarks_quality", skidmarks_quality)
	cfg.set_value("graphics", "reflections_quality", reflections_quality)
	cfg.set_value("graphics", "mirrors_quality", mirrors_quality)
	cfg.set_value("hud", "gauge_anchor", gauge_anchor)
	cfg.set_value("hud", "gauge_zoom", gauge_zoom)
	cfg.set_value("hud", "edge_margin", hud_edge_margin)
	if cfg.has_section("hud_layout"):
		cfg.erase_section("hud_layout")
	for item_id in hud_custom_layout.keys():
		var ent: Dictionary = hud_custom_layout[item_id]
		if ent.has("anchor") and ent["anchor"] is Vector2:
			cfg.set_value("hud_layout", str(item_id) + "_anchor", ent["anchor"])
		if ent.has("scale"):
			cfg.set_value("hud_layout", str(item_id) + "_scale", float(ent["scale"]))
	cfg.set_value("mods", "developer_mode", developer_mode)
	cfg.set_value("mods", "api_base_url", modhub_api_url)
	cfg.set_value("controls", "pc_show_touch_hud", pc_show_touch_hud)
	cfg.set_value("controls", "analog_pedals", analog_pedals)
	cfg.set_value("multiplayer", "nickname", mp_nickname)
	cfg.set_value("multiplayer", "nickname_set", mp_nickname_set)
	cfg.set_value("multiplayer", "server_url", mp_server_url)
	cfg.save(SETTINGS_CFG_PATH)

func set_modhub_api_url(url: String) -> void:
	modhub_api_url = url.strip_edges().trim_suffix("/")
	if modhub_api_url.is_empty():
		modhub_api_url = ModHubClient.DEFAULT_API_BASE_URL
	if mod_hub_client != null:
		mod_hub_client.set_base_url(modhub_api_url)
	_save_persistent_settings()

func set_developer_mode(enabled: bool) -> void:
	developer_mode = enabled
	_save_persistent_settings()
	if mod_hub_ui != null:
		mod_hub_ui.set_developer_mode(enabled)
	if profiler_panel != null and app_state == AppState.PLAYING:
		profiler_panel.visible = profiler_overlay_enabled or developer_mode
	_refresh_mods_ui()

func _set_garage_category(cat: String) -> void:
	garage_category_filter = cat
	garage_showing_configs = false
	var accent := Color(0.92, 0.40, 0.12, 0.96)
	var accent_h := Color(1.0, 0.49, 0.19, 1.0)
	var neutral := Color(0.15, 0.18, 0.24, 0.92)
	var neutral_h := Color(0.23, 0.28, 0.36, 0.98)
	for k in garage_filter_btns.keys():
		var b: Button = garage_filter_btns[k]
		if str(k) == cat:
			_style_button(b, accent, accent_h, 8, 12, 5)
		else:
			_style_button(b, neutral, neutral_h, 8, 12, 5)
	_rebuild_vehicle_grid()
	_refresh_selector_highlights()

func reload_catalogs_live() -> void:
	var prev_loaded_id := ""
	if loaded_terrain_idx >= 0 and loaded_terrain_idx < TERRAIN_CATALOG.size():
		prev_loaded_id = str(TERRAIN_CATALOG[loaded_terrain_idx].get("id", ""))
	var prev_sel_id := ""
	if selected_terrain_idx >= 0 and selected_terrain_idx < TERRAIN_CATALOG.size():
		prev_sel_id = str(TERRAIN_CATALOG[selected_terrain_idx].get("id", ""))
	_discover_catalogs()
	if not prev_loaded_id.is_empty():
		var found_l := -1
		for i in range(TERRAIN_CATALOG.size()):
			if str(TERRAIN_CATALOG[i].get("id", "")) == prev_loaded_id:
				found_l = i
				break
		loaded_terrain_idx = found_l if found_l >= 0 else 0
	if not prev_sel_id.is_empty():
		var found_s := -1
		for i in range(TERRAIN_CATALOG.size()):
			if str(TERRAIN_CATALOG[i].get("id", "")) == prev_sel_id:
				found_s = i
				break
		selected_terrain_idx = found_s if found_s >= 0 else 0
	selected_terrain_idx = clampi(selected_terrain_idx, 0, max(0, TERRAIN_CATALOG.size() - 1))
	pending_terrain_idx = clampi(pending_terrain_idx, 0, max(0, TERRAIN_CATALOG.size() - 1))
	_build_selector_cards()
	_refresh_mods_ui()
	if mp_ui != null:
		mp_ui.set_terrains(TERRAIN_CATALOG)

func _build_garage_filters_and_mods_ui() -> void:
	var accent := Color(0.92, 0.40, 0.12, 0.96)
	var accent_h := Color(1.0, 0.49, 0.19, 1.0)
	var neutral := Color(0.16, 0.19, 0.25, 0.92)
	var neutral_h := Color(0.23, 0.28, 0.36, 0.98)

	# 1. Category filter tabs in Garage Step 1 (ALL | VEHICLES | TRAILERS | PROPS)
	var veh_vbox := vehicle_selector_panel.get_node_or_null("VBox") as VBoxContainer
	if veh_vbox != null:
		garage_filter_bar = HBoxContainer.new()
		garage_filter_bar.name = "CategoryFilterBar"
		garage_filter_bar.add_theme_constant_override("separation", 10)
		veh_vbox.add_child(garage_filter_bar)
		veh_vbox.move_child(garage_filter_bar, 1)
		for pair in [["all", "ALL"], ["vehicle", "CARS"], ["trailer", "TRAILERS"], ["prop", "PROPS"]]:
			var cid: String = pair[0]
			var clbl: String = pair[1]
			var fb := Button.new()
			fb.text = clbl
			fb.custom_minimum_size = Vector2(116, 42)
			fb.add_theme_font_size_override("font_size", 14)
			fb.pressed.connect(func(): _set_garage_category(cid))
			garage_filter_bar.add_child(fb)
			garage_filter_btns[cid] = fb
		_set_garage_category("all")

	# 2. MODS button on Main Menu — frameless industrial sidebar item matching Garage & Settings!
	var menu_vbox := main_menu_panel.get_node_or_null("VBox") as VBoxContainer
	if menu_vbox != null:
		btn_menu_mods = Button.new()
		btn_menu_mods.name = "BtnMods"
		btn_menu_mods.text = "MODS"
		btn_menu_mods.custom_minimum_size = Vector2(0, 52)
		btn_menu_mods.add_theme_font_size_override("font_size", 18)
		RixofUI.style_sidebar_item(btn_menu_mods, false)
		btn_menu_mods.pressed.connect(func():
			return_state = AppState.MENU
			_refresh_mods_ui()
			_set_app_state(AppState.MODS)
		)
		menu_vbox.add_child(btn_menu_mods)
		var gar_idx := btn_menu_garage.get_index()
		menu_vbox.move_child(btn_menu_mods, gar_idx + 1)

	# 3. Native Rixof MOD HUB (Catalog, Installed, Updates, Manual ZIP Import — no Dev Mode required!)
	mod_hub_client = MOD_HUB_CLIENT_SCRIPT.new()
	mod_hub_client.name = "ModHubClient"
	mod_hub_client.set_base_url(modhub_api_url)
	add_child(mod_hub_client)

	mod_download_manager = MOD_DL_MGR_SCRIPT.new()
	mod_download_manager.name = "ModDownloadManager"
	mod_download_manager.client = mod_hub_client
	mod_download_manager.sim_node = sim_node
	mod_download_manager.on_mod_installed_cb = func(res: Dictionary):
		var is_map := str(res.get("category", "")).to_lower() == "map"
		if bool(res.get("needs_preview", false)):
			var mdir: String = str(res.get("dir", ""))
			var mid: String = str(res.get("id", ""))
			var hurl: String = str(res.get("hub_cover_url", ""))
			if not mdir.is_empty():
				if not hurl.is_empty() and mod_hub_client != null and DisplayServer.get_name() != "headless":
					mod_hub_client.fetch_image_async(hurl, func(tex: Texture2D):
						if tex != null and tex.get_image() != null and not tex.get_image().is_empty():
							var himg := tex.get_image().duplicate()
							himg.save_png(mdir.path_join("hub_cover.png"))
							_save_mod_preview_image(himg, mdir, mid)
							reload_catalogs_live()
						elif not is_map:
							generate_missing_mod_previews(mdir, mid)
					)
				elif not is_map:
					generate_missing_mod_previews(mdir, mid)
		reload_catalogs_live()
		if bool(res.get("is_local_zip", false)):
			var done_msg := (
				Loc.rf("Карта «%s» установлена!") % str(res.get("name", ""))
				if is_map else
				Loc.rf("Мод «%s» установлен!") % str(res.get("name", ""))
			)
			if mod_hub_ui != null:
				mod_hub_ui.set_import_progress(100.0, done_msg, false)
			_show_hud_toast(done_msg)
	mod_download_manager.local_import_progress.connect(func(_tid: String, pct: float, txt: String):
		if mod_hub_ui != null:
			mod_hub_ui.set_import_progress(pct, txt, false)
	)
	mod_download_manager.mod_failed.connect(func(hid: String, err_msg: String):
		if hid.begins_with("local_zip_"):
			var fail_txt := Loc.rf("ОШИБКА: ") + err_msg
			if mod_hub_ui != null:
				mod_hub_ui.set_import_progress(0.0, fail_txt, true)
			_show_hud_toast(fail_txt)
	)
	add_child(mod_download_manager)

	mod_hub_ui = MOD_HUB_UI_SCRIPT.new()
	mod_hub_ui.setup(mod_hub_client, mod_download_manager, func() -> float: return _ui_scroll_accum)
	mod_hub_ui.back_requested.connect(func(): _set_app_state(return_state))
	mod_hub_ui.manual_import_requested.connect(start_background_zip_import)
	mod_hub_ui.delete_mod_requested.connect(delete_installed_mod_safely)
	mod_hub_ui.open_downloads_requested.connect(func(): mod_download_manager.toggle_drawer())
	mod_hub_ui.developer_mode_toggled.connect(set_developer_mode)
	mod_hub_ui.set_developer_mode(developer_mode)
	ui_layer.add_child(mod_hub_ui)

	# Mount global floating downloads indicator & drawer above all UI panels
	mod_download_manager.build_global_ui(ui_layer)

	# Keep existing field bindings so universal touch scrolling & scripts stay seamless
	mods_panel = mod_hub_ui
	mods_scroll = mod_hub_ui.main_scroll
	mods_dev_popup = mod_hub_ui.dev_popup
	btn_mods_dev_toggle = mod_hub_ui.btn_dev_toggle
	btn_mods_import_zip = mod_hub_ui.btn_import_zip
	mods_progress_box = mod_hub_ui.import_progress_box
	mods_progress_bar = mod_hub_ui.import_progress_bar
	mods_status_label = mod_hub_ui.import_status_lbl

	_mod_importer = MOD_IMPORTER_SCRIPT.new()
	_mod_importer.progress_changed.connect(func(pct: float, txt: String):
		if mod_hub_ui != null:
			mod_hub_ui.set_import_progress(pct, txt, false)
	)
	_refresh_mods_ui()

func _refresh_mods_ui() -> void:
	if mod_hub_ui != null:
		mod_hub_ui.refresh_installed_view()

func _attach_beta_badge(btn: Button, badge_text: String = "BETA") -> void:
	if btn == null:
		return
	var pill := PanelContainer.new()
	pill.name = "BetaBadge"
	pill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	pill.set_anchors_preset(Control.PRESET_CENTER_RIGHT)
	pill.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	pill.grow_vertical = Control.GROW_DIRECTION_BOTH
	pill.offset_right = -12.0
	pill.offset_left = -54.0
	pill.offset_top = -9.0
	pill.offset_bottom = 9.0
	# Compact solid borderless amber plate (0px border, 2px radius)
	pill.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_ACCENT, 2, 6, 6, 1, 1))
	var lbl := Label.new()
	lbl.text = badge_text
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lbl.add_theme_font_size_override("font_size", 10)
	lbl.add_theme_color_override("font_color", RixofUI.COL_TEXT_DARK)
	RixofUI.apply_mono(lbl, true)
	pill.add_child(lbl)
	btn.add_child(pill)

func _build_about_ui() -> void:
	about_ui = ABOUT_UI_SCRIPT.new()
	about_ui.back_requested.connect(func(): _set_app_state(AppState.MENU))
	ui_layer.add_child(about_ui)
	var menu_vbox := main_menu_panel.get_node_or_null("VBox") as VBoxContainer
	if menu_vbox != null:
		btn_menu_about = Button.new()
		btn_menu_about.name = "BtnAbout"
		btn_menu_about.text = "ABOUT"
		btn_menu_about.custom_minimum_size = Vector2(0, 52)
		btn_menu_about.add_theme_font_size_override("font_size", 18)
		RixofUI.style_sidebar_item(btn_menu_about, false)
		btn_menu_about.pressed.connect(func(): _set_app_state(AppState.ABOUT))
		menu_vbox.add_child(btn_menu_about)
		var exit_btn := menu_vbox.get_node_or_null("BtnExit")
		if exit_btn != null:
			menu_vbox.move_child(btn_menu_about, exit_btn.get_index())

func _build_multiplayer_ui() -> void:
	# Add MULTIPLAYER button to Main Menu right below PLAY (frameless sidebar item + solid BETA plate)
	var menu_vbox := main_menu_panel.get_node_or_null("VBox") as VBoxContainer
	if menu_vbox != null:
		btn_menu_multiplayer = Button.new()
		btn_menu_multiplayer.name = "BtnMultiplayer"
		btn_menu_multiplayer.text = "MULTIPLAYER"
		btn_menu_multiplayer.custom_minimum_size = Vector2(0, 52)
		btn_menu_multiplayer.add_theme_font_size_override("font_size", 18)
		RixofUI.style_sidebar_item(btn_menu_multiplayer, false)
		_attach_beta_badge(btn_menu_multiplayer, "BETA")
		btn_menu_multiplayer.pressed.connect(func():
			return_state = AppState.MENU
			_set_app_state(AppState.MULTIPLAYER)
		)
		menu_vbox.add_child(btn_menu_multiplayer)
		var play_btn := menu_vbox.get_node_or_null("BtnPlay")
		if play_btn != null:
			menu_vbox.move_child(btn_menu_multiplayer, play_btn.get_index() + 1)

	mp_client = MULTIPLAYER_CLIENT_SCRIPT.new()
	mp_client.name = "MultiplayerClient"
	mp_client.set_server_url(mp_server_url)
	mp_client.set_nickname(mp_nickname)
	mp_client.setup({
		"sim_node": sim_node,
		"mod_hub_client": mod_hub_client,
		"mod_dl_mgr": mod_download_manager,
		"vehicles_root": vehicles_root,
		"camera": camera,
		"get_catalog_fn": func() -> Array: return VEHICLE_CATALOG,
		"get_local_vehicle_info_fn": _mp_get_local_vehicle_info,
		"spawn_remote_vehicle_fn": _mp_spawn_remote_vehicle,
		"replace_remote_vehicle_fn": _mp_replace_remote_vehicle,
		"remove_remote_vehicle_fn": _mp_remove_remote_vehicle,
		"apply_remote_vehicle_custom_fn": apply_vehicle_custom_for,
		"reload_catalogs_fn": reload_catalogs_live,
		"show_toast_fn": _show_hud_toast,
	})
	mp_client.room_entered.connect(_on_mp_room_entered)
	mp_client.room_left.connect(_on_mp_room_left)
	mp_client.map_changed.connect(_on_mp_map_changed)
	mp_client.set_vehicle_audio(vehicle_audio)
	add_child(mp_client)

	mp_ui = MULTIPLAYER_UI_SCRIPT.new()
	mp_ui.setup(mp_client, TERRAIN_CATALOG)
	mp_ui.set_nickname_configured(mp_nickname_set)
	mp_ui.back_requested.connect(func(): _set_app_state(return_state))
	mp_ui.nickname_changed.connect(func(n: String, explicit_save: bool):
		var v: Dictionary = MULTIPLAYER_CLIENT_SCRIPT.validate_nickname(n)
		if bool(v["ok"]):
			mp_nickname = str(v["clean"])
			if explicit_save:
				mp_nickname_set = true
			_save_persistent_settings()
	)
	ui_layer.add_child(mp_ui)
	mp_ui.build_ingame_hud(hud_root)
	_enforce_mp_neutral_borders(mp_ui)
	if mp_ui.ingame_bar != null:
		_enforce_mp_neutral_borders(mp_ui.ingame_bar)
	if mp_ui.chat_panel != null:
		_enforce_mp_neutral_borders(mp_ui.chat_panel)
	if mp_ui.players_panel != null:
		_enforce_mp_neutral_borders(mp_ui.players_panel)

func _enforce_mp_neutral_borders(node: Node) -> void:
	# Unify MultiplayerUI onto the strict zero-border industrial palette (#14161A, #1E2228, #FF9500)
	if node == null:
		return
	if node is PanelContainer:
		var pc := node as PanelContainer
		if pc.name == "MultiplayerBetaBadge":
			pc.add_theme_stylebox_override("panel", RixofUI.box(RixofUI.COL_ACCENT, 2, 7, 7, 2, 2))
			for ch in pc.get_children():
				if ch is Label:
					(ch as Label).add_theme_color_override("font_color", RixofUI.COL_TEXT_DARK)
					RixofUI.apply_mono(ch as Control, true)
		else:
			var sb := pc.get_theme_stylebox("panel")
			if sb is StyleBoxFlat:
				var f := sb as StyleBoxFlat
				var lum := f.bg_color.r * 0.299 + f.bg_color.g * 0.587 + f.bg_color.b * 0.114
				var use_bg := RixofUI.COL_ASPHALT if lum >= 0.105 else RixofUI.graphite(clampf(f.bg_color.a, 0.88, 0.94))
				pc.add_theme_stylebox_override("panel", RixofUI.box(use_bg, 2, int(f.content_margin_left), int(f.content_margin_right), int(f.content_margin_top), int(f.content_margin_bottom)))
	elif node is LineEdit:
		RixofUI.style_input(node as LineEdit)
	elif node is Button:
		var btn := node as Button
		var sb := btn.get_theme_stylebox("normal")
		if sb is StyleBoxFlat:
			var bg := (sb as StyleBoxFlat).bg_color
			_style_button(btn, bg, RixofUI.COL_ASPHALT_HOVER, 2, int((sb as StyleBoxFlat).content_margin_left), int((sb as StyleBoxFlat).content_margin_top))
	elif node is Label and (node.name.to_lower().find("ping") != -1 or (node as Label).text.find("ms") != -1):
		RixofUI.apply_mono(node as Control, true)
	for ch in node.get_children():
		_enforce_mp_neutral_borders(ch)

func _is_mp_local_zip_blocked() -> bool:
	return mp_client != null and mp_client.in_room and not bool(mp_client.current_room.get("allow_local_mods", true))

func _build_modhub_lookup() -> Dictionary:
	var lookup := {}
	for rec in MOD_IMPORTER_SCRIPT.load_installed_mods():
		if rec is Dictionary and str(rec.get("source", "")) == "modhub" and not str(rec.get("hub_id", "")).is_empty():
			var d := str(rec.get("dir", ""))
			var mid := str(rec.get("id", ""))
			if not d.is_empty():
				lookup[d] = true
			if not mid.is_empty():
				lookup[mid] = true
	return lookup

func _is_vehicle_family_local_zip(fam: Dictionary, modhub_lookup: Dictionary = {}) -> bool:
	if not bool(fam.get("is_user_mod", false)):
		return false
	var ed := str(fam.get("dir", ""))
	var fid := str(fam.get("id", ""))
	if not modhub_lookup.is_empty():
		return not (modhub_lookup.has(ed) or modhub_lookup.has(fid))
	var lookup := _build_modhub_lookup()
	return not (lookup.has(ed) or lookup.has(fid))

func _is_vehicle_blocked_in_current_room(v_idx: int, modhub_lookup: Dictionary = {}) -> bool:
	if not _is_mp_local_zip_blocked():
		return false
	if v_idx < 0 or v_idx >= VEHICLE_CATALOG.size():
		return false
	return _is_vehicle_family_local_zip(VEHICLE_CATALOG[v_idx], modhub_lookup)

func _mp_get_local_vehicle_info() -> Dictionary:
	if VEHICLE_CATALOG.is_empty():
		return {}
	var v_idx := clampi(selected_vehicle_idx, 0, VEHICLE_CATALOG.size() - 1)
	var fam: Dictionary = VEHICLE_CATALOG[v_idx]
	var entry := _get_config_entry(v_idx, selected_config_idx)
	var a_idx := sim_node.get_active_vehicle_index()
	if a_idx >= 0 and a_idx < vehicle_slots.size():
		var slot_entry: Dictionary = vehicle_slots[a_idx].get("entry", {})
		if not slot_entry.is_empty():
			entry = slot_entry
			var ed := str(slot_entry.get("dir", ""))
			for f in VEHICLE_CATALOG:
				if str(f.get("dir", "")) == ed:
					fam = f
					break
	return {"fam": fam, "entry": entry}

func _on_mp_room_entered(room: Dictionary, _my_peer_id: int, _peers: Array) -> void:
	# Find requested map in TERRAIN_CATALOG
	var target_map_id := str(room.get("map_id", ""))
	var map_idx := 0
	for i in range(TERRAIN_CATALOG.size()):
		if str(TERRAIN_CATALOG[i].get("id", "")) == target_map_id:
			map_idx = i
			break
	selected_terrain_idx = map_idx
	pending_terrain_idx = map_idx
	_load_selected_terrain()

	# If room disallows local ZIP mods and current car is a manual local ZIP, switch to built-in vehicle 0
	if not bool(room.get("allow_local_mods", true)):
		var info := _mp_get_local_vehicle_info()
		var fam: Dictionary = info.get("fam", {})
		if _is_vehicle_family_local_zip(fam):
			for vi in range(VEHICLE_CATALOG.size()):
				if not bool(VEHICLE_CATALOG[vi].get("is_user_mod", false)):
					selected_vehicle_idx = vi
					selected_config_idx = 0
					break
			_show_hud_toast(Loc.rf("В комнате запрещены локальные ZIP-моды — выбрана базовая машина"))

	# Load local player's vehicle at slight slot offset so players don't overlap on spawn
	var entry := _get_config_entry(selected_vehicle_idx, selected_config_idx)
	if not entry.is_empty():
		var truck_text := _read_asset_text(entry["path"])
		if not truck_text.is_empty():
			_clear_all_vehicle_slots()
			var offset: Vector3 = mp_client.get_spawn_slot_offset() if mp_client != null else Vector3.ZERO
			if sim_node.load_vehicle_from_text(truck_text, entry["path"], offset):
				overlay_mode = int(entry.get("default_overlay", 2))
				vehicle_slots.append(_build_visual_slot(0, entry))
				_sync_active_vehicle_settings()
				sim_node.step_exact_substeps(400)
				_update_all_vehicle_visuals()

	if mp_client != null:
		mp_client.announce_local_vehicle(sim_node.get_vehicle_position(), 0.0)
		mp_client.spawn_existing_room_peers()

	cam_orbit_yaw = 0.0
	cam_orbit_pitch = 0.22
	garage_showing_configs = false
	_rebuild_vehicle_grid()
	_refresh_selector_highlights()
	_set_app_state(AppState.PLAYING)
	_show_hud_toast(Loc.rf("Комната: %s [%s]") % [str(room.get("name", "")), str(room.get("code", ""))])

func _on_mp_room_left(reason: String) -> void:
	garage_showing_configs = false
	_rebuild_vehicle_grid()
	_refresh_selector_highlights()
	if not reason.is_empty():
		_show_hud_toast(reason)

func _on_mp_map_changed(map_id: String, map_name: String, by: String) -> void:
	var map_idx := -1
	for i in range(TERRAIN_CATALOG.size()):
		if str(TERRAIN_CATALOG[i].get("id", "")) == map_id:
			map_idx = i
			break
	if map_idx < 0:
		return
	selected_terrain_idx = map_idx
	pending_terrain_idx = map_idx
	_load_selected_terrain()
	var entry := _get_config_entry(selected_vehicle_idx, selected_config_idx)
	if not entry.is_empty():
		var truck_text := _read_asset_text(entry["path"])
		if not truck_text.is_empty():
			_clear_all_vehicle_slots()
			var offset: Vector3 = mp_client.get_spawn_slot_offset() if mp_client != null else Vector3.ZERO
			if sim_node.load_vehicle_from_text(truck_text, entry["path"], offset):
				overlay_mode = int(entry.get("default_overlay", 2))
				vehicle_slots.append(_build_visual_slot(0, entry))
				_sync_active_vehicle_settings()
				sim_node.step_exact_substeps(400)
				_update_all_vehicle_visuals()
	if mp_client != null:
		mp_client.announce_local_vehicle(sim_node.get_vehicle_position(), 0.0)
	_show_hud_toast(Loc.rf("Карта изменена (%s): %s") % [by, map_name])

func _mp_spawn_remote_vehicle(entry: Dictionary, spawn_pos: Vector3, spawn_yaw: float) -> int:
	if entry.is_empty() or sim_node.get_vehicle_count() >= MAX_VEHICLES:
		return -1
	var truck_text := _read_asset_text(entry["path"])
	if truck_text.is_empty():
		return -1
	var sp := spawn_pos
	if sp.length_squared() < 0.01:
		sp = sim_node.get_vehicle_position() + Vector3(6.0, 0.0, 0.0)
	var new_idx: int = sim_node.spawn_remote_vehicle_at(truck_text, entry["path"], sp, spawn_yaw)
	if new_idx < 0:
		return -1
	vehicle_slots.append(_build_visual_slot(new_idx, entry))
	_update_all_vehicle_visuals()
	return new_idx

func _mp_replace_remote_vehicle(actor_idx: int, entry: Dictionary) -> bool:
	if entry.is_empty() or actor_idx < 0 or actor_idx >= sim_node.get_vehicle_count():
		return false
	var truck_text := _read_asset_text(entry["path"])
	if truck_text.is_empty():
		return false
	if not sim_node.replace_vehicle_at_from_text(actor_idx, truck_text, entry["path"]):
		return false
	if actor_idx < vehicle_slots.size():
		var old_r: Node3D = vehicle_slots[actor_idx].get("root", null)
		if is_instance_valid(old_r):
			old_r.queue_free()
		vehicle_slots[actor_idx] = _build_visual_slot(actor_idx, entry)
	_update_all_vehicle_visuals()
	return true

func _mp_remove_remote_vehicle(actor_idx: int) -> bool:
	if actor_idx < 0 or actor_idx >= sim_node.get_vehicle_count():
		return false
	if not sim_node.remove_vehicle_at(actor_idx):
		return false
	if actor_idx < vehicle_slots.size():
		var old_r: Node3D = vehicle_slots[actor_idx].get("root", null)
		if is_instance_valid(old_r):
			old_r.queue_free()
		vehicle_slots.remove_at(actor_idx)
	_update_all_vehicle_visuals()
	return true

func delete_installed_mod_safely(local_mod_id: String) -> bool:
	if local_mod_id.is_empty():
		return false
	# Ensure deleting a mod currently spawned in the 3D world never leaves dangling slots or crashes!
	var used_indices: Array[int] = []
	for si in range(vehicle_slots.size()):
		var ent: Dictionary = vehicle_slots[si].get("entry", {})
		var eid := str(ent.get("id", ""))
		var mdir := str(ent.get("mesh_dir", ""))
		if eid == local_mod_id or mdir.find("/" + local_mod_id + "/") != -1:
			used_indices.append(si)
	if not used_indices.is_empty():
		var fallback_idx := 0
		for vi in range(VEHICLE_CATALOG.size()):
			var v: Dictionary = VEHICLE_CATALOG[vi]
			if not bool(v.get("is_user_mod", false)):
				fallback_idx = vi
				break
		if vehicle_slots.size() == 1:
			_replace_active_vehicle(fallback_idx, 0)
		else:
			used_indices.reverse()
			for slot_i in used_indices:
				if vehicle_slots.size() > 1:
					sim_node.set_active_vehicle(slot_i)
					_remove_active_vehicle()
				else:
					_replace_active_vehicle(fallback_idx, 0)

	var deleting_active_map := false
	if loaded_terrain_idx >= 0 and loaded_terrain_idx < TERRAIN_CATALOG.size():
		var cur_t: Dictionary = TERRAIN_CATALOG[loaded_terrain_idx]
		if str(cur_t.get("id", "")) == local_mod_id or str(cur_t.get("dir", "")).find("/" + local_mod_id) != -1:
			deleting_active_map = true

	var ok := MOD_IMPORTER_SCRIPT.delete_installed_mod(local_mod_id)
	reload_catalogs_live()
	if deleting_active_map and not TERRAIN_CATALOG.is_empty():
		selected_terrain_idx = 0
		pending_terrain_idx = 0
		_load_selected_terrain()
		_load_initial_vehicle()
		if sim_node.get_vehicle_count() > 0:
			sim_node.step_exact_substeps(300)
			_update_all_vehicle_visuals()
	return ok

func _on_import_zip_pressed() -> void:
	DisplayServer.file_dialog_show(
		"Select Rixof / RoR Mod Archive (.zip)",
		"",
		"",
		false,
		DisplayServer.FILE_DIALOG_MODE_OPEN_FILE,
		PackedStringArray(["*.zip ; Rixof / RoR Mod Archive"]),
		func(status: bool, selected_paths: PackedStringArray, _filter_idx: int):
			if status and not selected_paths.is_empty():
				import_mod_zip(selected_paths[0])
	)

func start_background_zip_import(zip_path: String) -> String:
	if zip_path.strip_edges().is_empty():
		return ""
	if mod_download_manager == null:
		import_mod_zip(zip_path)
		return ""
	var task_id := mod_download_manager.enqueue_local_zip(zip_path)
	var zname := str((mod_download_manager.get_task_state(task_id)).get("title", zip_path.get_file()))
	var start_msg := Loc.rf("Установка «%s» запущена в фоне...") % zname
	if mod_hub_ui != null:
		mod_hub_ui.set_import_progress(4.0, start_msg, false)
	if app_state == AppState.MODS and return_state == AppState.PLAYING:
		_set_app_state(AppState.PLAYING)
	_show_hud_toast(start_msg)
	return task_id

func import_mod_zip(zip_path: String) -> Dictionary:
	if _mod_importer == null:
		_mod_importer = MOD_IMPORTER_SCRIPT.new()
	var res: Dictionary = _mod_importer.import_zip(zip_path, sim_node)
	if bool(res.get("ok", false)):
		var is_map := str(res.get("category", "")).to_lower() == "map"
		if not is_map and bool(res.get("needs_preview", false)):
			var mdir: String = str(res.get("dir", ""))
			var mid: String = str(res.get("id", ""))
			if not mdir.is_empty():
				generate_missing_mod_previews(mdir, mid)
		reload_catalogs_live()
		var missing_packs: Array = res.get("missing_assetpacks", []) if res.get("missing_assetpacks", []) is Array else []
		if mod_hub_ui != null:
			if str(res.get("category", "")) == "assetpack":
				mod_hub_ui.set_import_progress(100.0, Loc.rf("Пакет ресурсов '%s' установлен. Карты, которым он нужен, импортируйте после него.") % str(res.get("name", "")), false)
			elif is_map and not missing_packs.is_empty():
				mod_hub_ui.set_import_progress(100.0, Loc.rf("Карта '%s' установлена, но не найдены пакеты ресурсов: %s. Установите их и импортируйте карту заново.") % [str(res.get("name", "")), ", ".join(PackedStringArray(missing_packs))], true)
			elif is_map:
				mod_hub_ui.set_import_progress(100.0, Loc.rf("Карта '%s' установлена (%d объектов) — доступна в выборе карты без перезапуска!") % [str(res.get("name", "")), int(res.get("objects", 0))], false)
			else:
				mod_hub_ui.set_import_progress(100.0, Loc.rf("Установлено '%s' (%d конф.) — доступно в гараже без перезапуска!") % [str(res.get("name", "")), int(res.get("configs", 1))], false)
	else:
		if mod_hub_ui != null:
			mod_hub_ui.set_import_progress(0.0, Loc.rf("ОШИБКА: ") + str(res.get("error", Loc.rf("Некорректный архив модификации"))), true)
	return res

func _save_mod_preview_image(img: Image, dst_dir: String, mod_id: String) -> void:
	if img == null or img.is_empty():
		return
	var prev_path := dst_dir.path_join("preview.png")
	if img.save_png(prev_path) != OK:
		return
	texture_cache.erase(prev_path)
	var mpath := dst_dir.path_join("terrain.json") if FileAccess.file_exists(dst_dir.path_join("terrain.json")) else dst_dir.path_join("vehicle.json")
	var mdict := _read_json_dict(mpath)
	if not mdict.is_empty():
		mdict["preview_v"] = 2
		if str(mdict.get("preview", "")).is_empty():
			mdict["preview"] = "preview.png"
		var cfgs: Array = mdict.get("configs", [])
		for c in cfgs:
			if c is Dictionary and str(c.get("preview", "")).is_empty():
				c["preview"] = "preview.png"
		var fa := FileAccess.open(mpath, FileAccess.WRITE)
		if fa != null:
			fa.store_string(JSON.stringify(mdict, "\t"))
			fa.close()
	var mods := MOD_IMPORTER_SCRIPT.load_installed_mods()
	for m in mods:
		if m is Dictionary and str(m.get("id", "")) == mod_id:
			m["preview"] = prev_path
	MOD_IMPORTER_SCRIPT.save_installed_mods(mods)

func _render_procedural_fallback_preview(_title_hint: String, category: String = "vehicle") -> Image:
	# Clean 16:9 dark-graphite Rixof studio cover placeholder (zero stretched/white 3D stub models!)
	var w := 512
	var h := 288
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	var cat := category.to_lower()

	# 1. Dark-graphite studio backdrop + subtle blueprint grid + warm soft center spotlight + bottom accent bar
	for y in range(h):
		var ty := float(y) / float(h)
		var base := Color(0.085, 0.105, 0.145).lerp(Color(0.115, 0.140, 0.190), ty)
		var is_grid_y := (y % 28 == 0)
		for x in range(w):
			var dx := (float(x) / float(w) - 0.5) * 2.0
			var dy := (float(y) / float(h) - 0.52) * 2.0
			var r2 := dx * dx * 0.65 + dy * dy * 1.15
			var vig := clampf(1.0 - r2 * 0.30, 0.68, 1.0)
			var c := Color(base.r * vig, base.g * vig, base.b * vig, 1.0)
			if is_grid_y or (x % 28 == 0):
				c = c.lerp(Color(0.20, 0.25, 0.33, 1.0), 0.16)
			# Subtle floor reflection line beneath silhouette
			if y >= 214 and y <= 216 and absf(dx) < 0.72:
				var fl := (1.0 - absf(dx) / 0.72) * 0.35
				c = c.lerp(Color(0.95, 0.46, 0.16, 1.0), fl)
			if y >= h - 5:
				c = Color(0.92, 0.42, 0.14, 1.0)
			img.set_pixel(x, y, c)

	var blend_px := func(px: int, py: int, col: Color, a: float) -> void:
		if px < 0 or px >= w or py < 0 or py >= h or a <= 0.001:
			return
		var dst := img.get_pixel(px, py)
		img.set_pixel(px, py, dst.lerp(col, clampf(a, 0.0, 1.0)))

	var fill_rrect := func(x0: float, y0: float, x1: float, y1: float, rad: float, col: Color, alpha: float = 1.0) -> void:
		var cx := 0.5 * (x0 + x1)
		var cy := 0.5 * (y0 + y1)
		var hx := 0.5 * (x1 - x0) - rad
		var hy := 0.5 * (y1 - y0) - rad
		for py in range(maxi(0, int(y0) - 2), mini(h, int(y1) + 3)):
			for px in range(maxi(0, int(x0) - 2), mini(w, int(x1) + 3)):
				var qx := absf(float(px) - cx) - hx
				var qy := absf(float(py) - cy) - hy
				var d := Vector2(maxf(qx, 0.0), maxf(qy, 0.0)).length() + minf(maxf(qx, qy), 0.0) - rad
				if d < 1.0:
					blend_px.call(px, py, col, clampf(1.0 - d, 0.0, 1.0) * alpha)

	var fill_circle := func(cx: float, cy: float, rad: float, col: Color, alpha: float = 1.0) -> void:
		for py in range(maxi(0, int(cy - rad) - 2), mini(h, int(cy + rad) + 3)):
			for px in range(maxi(0, int(cx - rad) - 2), mini(w, int(cx + rad) + 3)):
				var d := Vector2(float(px) - cx, float(py) - cy).length() - rad
				if d < 1.0:
					blend_px.call(px, py, col, clampf(1.0 - d, 0.0, 1.0) * alpha)

	var sil_body := Color(0.24, 0.29, 0.38, 1.0)
	var sil_hi := Color(0.32, 0.38, 0.49, 1.0)
	var sil_glass := Color(0.11, 0.14, 0.19, 1.0)
	var sil_tire := Color(0.07, 0.08, 0.10, 1.0)
	var sil_rim := Color(0.56, 0.62, 0.72, 1.0)
	var sil_accent := Color(0.95, 0.46, 0.16, 1.0)

	if cat == "trailer":
		# Crisp box semi-trailer silhouette
		fill_rrect.call(98.0, 96.0, 414.0, 184.0, 8.0, sil_body)
		fill_rrect.call(106.0, 104.0, 406.0, 114.0, 4.0, sil_hi, 0.45)
		# Subtle vertical container ribs
		for rx in range(132, 400, 34):
			fill_rrect.call(float(rx), 112.0, float(rx) + 4.0, 174.0, 1.5, sil_glass, 0.35)
		# Chassis beam + landing gear
		fill_rrect.call(108.0, 184.0, 404.0, 194.0, 3.0, Color(0.16, 0.20, 0.27))
		fill_rrect.call(148.0, 192.0, 160.0, 212.0, 2.0, sil_hi, 0.85)
		fill_rrect.call(402.0, 168.0, 414.0, 178.0, 2.0, sil_accent)
		for wx in [318.0, 372.0]:
			fill_circle.call(wx, 194.0, 22.0, sil_tire)
			fill_circle.call(wx, 194.0, 11.5, sil_rim)
			fill_circle.call(wx, 194.0, 4.5, sil_tire)
	elif cat == "prop":
		# Crisp industrial crate / cargo prop silhouette
		fill_rrect.call(166.0, 92.0, 346.0, 206.0, 10.0, sil_body)
		fill_rrect.call(180.0, 106.0, 332.0, 192.0, 6.0, sil_glass, 0.55)
		for rx in range(196, 326, 28):
			fill_rrect.call(float(rx), 114.0, float(rx) + 10.0, 184.0, 3.0, sil_hi, 0.65)
		# Orange industrial hazard corner stripes
		fill_rrect.call(172.0, 98.0, 208.0, 108.0, 3.0, sil_accent)
		fill_rrect.call(304.0, 190.0, 340.0, 200.0, 3.0, sil_accent)
	else:
		# Sleek modern car/vehicle side silhouette (clean anti-aliased geometry)
		# Lower body
		fill_rrect.call(98.0, 146.0, 414.0, 194.0, 12.0, sil_body)
		# Upper beltline highlight
		fill_rrect.call(106.0, 150.0, 404.0, 159.0, 4.0, sil_hi, 0.45)
		# Sloped greenhouse / cabin roof (trapezoid with smooth edges)
		for py in range(104, 152):
			var t := float(py - 104) / 48.0
			var lx := lerpf(192.0, 144.0, t)
			var rx := lerpf(324.0, 368.0, t)
			for px in range(int(lx) - 1, int(rx) + 2):
				var a := minf(clampf(float(px) - lx + 0.5, 0.0, 1.0), clampf(rx - float(px) + 0.5, 0.0, 1.0))
				blend_px.call(px, py, sil_body, a)
		# Dark side window cutouts (front + rear glass)
		for py in range(114, 145):
			var t := float(py - 114) / 31.0
			var lx := lerpf(198.0, 162.0, t)
			var rx := lerpf(318.0, 348.0, t)
			for px in range(int(lx), int(rx) + 1):
				if absf(float(px) - 256.0) > 4.5: # B-pillar
					blend_px.call(px, py, sil_glass, 0.92)
		# Orange headlight + taillight accents
		fill_rrect.call(396.0, 156.0, 413.0, 168.0, 3.0, Color(0.96, 0.88, 0.68), 0.92)
		fill_rrect.call(99.0, 156.0, 114.0, 168.0, 3.0, sil_accent, 0.96)
		# Wheel wells & alloy wheels
		for wx in [168.0, 344.0]:
			fill_circle.call(wx, 192.0, 29.0, Color(0.08, 0.10, 0.14))
			fill_circle.call(wx, 192.0, 24.0, sil_tire)
			fill_circle.call(wx, 192.0, 13.0, sil_rim)
			fill_circle.call(wx, 192.0, 5.0, sil_tire)
	return img

func generate_missing_mod_previews(mod_dir: String, mod_id: String) -> void:
	if mod_dir.is_empty():
		return
	var mdict := _read_json_dict(mod_dir.path_join("vehicle.json"))
	if mdict.is_empty():
		return
	# Always generate our clean drawn 16:9 Rixof studio cover placeholder instead of untextured white 3D meshes!
	var cat := str(mdict.get("category", "vehicle"))
	_save_mod_preview_image(_render_procedural_fallback_preview(str(mdict.get("name", "Mod")), cat), mod_dir, mod_id)

func _render_3d_mod_preview_async(mod_dir: String, mod_id: String, mdict: Dictionary) -> void:
	var vp := SubViewport.new()
	vp.size = Vector2i(384, 256)
	vp.own_world_3d = true
	vp.transparent_bg = false
	vp.render_target_update_mode = SubViewport.UPDATE_ONCE
	vp.msaa_3d = Viewport.MSAA_2X

	var env_node := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.11, 0.14, 0.19, 1.0)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.75, 0.80, 0.88, 1.0)
	env.ambient_light_energy = 0.85
	env_node.environment = env
	vp.add_child(env_node)

	var key_light := DirectionalLight3D.new()
	key_light.rotation_degrees = Vector3(-36.0, 38.0, 0.0)
	key_light.light_energy = 1.35
	vp.add_child(key_light)

	var fill_light := DirectionalLight3D.new()
	fill_light.rotation_degrees = Vector3(-18.0, -135.0, 0.0)
	fill_light.light_energy = 0.55
	fill_light.light_color = Color(0.78, 0.86, 1.0)
	vp.add_child(fill_light)

	var model_root := Node3D.new()
	vp.add_child(model_root)

	var mesh_dir := mod_dir.path_join("meshes")
	var tex_dir := mod_dir.path_join("textures")
	var extra_mats: Dictionary = mdict.get("extra_materials", {})
	var mat_cache: Dictionary = {}
	for em_name in extra_mats.keys():
		var em: Dictionary = extra_mats[em_name]
		var std := StandardMaterial3D.new()
		std.cull_mode = BaseMaterial3D.CULL_DISABLED
		var alb := str(em.get("albedo", ""))
		if not alb.is_empty():
			var tx := _load_texture(tex_dir.path_join(alb))
			if tx != null:
				std.albedo_texture = tx
		if em.has("diffuse") and em["diffuse"] is Array and (em["diffuse"] as Array).size() >= 4:
			var dv: Array = em["diffuse"]
			std.albedo_color = Color(float(dv[0]), float(dv[1]), float(dv[2]), float(dv[3]))
		if bool(em.get("alpha_blend", false)):
			std.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		std.roughness = 0.42
		std.metallic = 0.22
		mat_cache[str(em_name).to_lower()] = std

	# Also parse managedmaterials from primary .truck/.car/.load so 3D fallback preview renders WITH real textures (never white)!
	var primary_truck_f := str(mdict.get("truck_file", ""))
	if not primary_truck_f.is_empty() and FileAccess.file_exists(mod_dir.path_join(primary_truck_f)):
		var in_mm := false
		for raw_ln in FileAccess.get_file_as_string(mod_dir.path_join(primary_truck_f)).split("\n"):
			var s := raw_ln.strip_edges()
			if s.is_empty() or s.begins_with(";"):
				continue
			if s.to_lower() == "managedmaterials":
				in_mm = true
				continue
			if in_mm:
				var toks := s.replace("\t", " ").split(" ", false)
				if toks.size() == 1 and not s.begins_with("set_"):
					in_mm = false
					continue
				if toks.size() >= 3:
					var mm_name := toks[0].to_lower()
					if not mat_cache.has(mm_name):
						var tx := _resolve_tex_png(tex_dir, toks[2])
						if tx != null:
							var std := StandardMaterial3D.new()
							std.cull_mode = BaseMaterial3D.CULL_DISABLED
							std.albedo_texture = tx
							std.roughness = 0.40
							std.metallic = 0.20
							if toks[1].to_lower().find("transparent") != -1:
								std.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
							mat_cache[mm_name] = std

	var meshes_arr: Array = mdict.get("meshes", [])
	if meshes_arr.is_empty():
		var cfgs: Array = mdict.get("configs", [])
		if not cfgs.is_empty() and cfgs[0] is Dictionary:
			meshes_arr = (cfgs[0] as Dictionary).get("meshes", [])

	var combined_aabb := AABB()
	var has_aabb := false
	var added_meshes := 0
	for mname in meshes_arr:
		if added_meshes >= 16:
			break
		var stem := str(mname).get_basename()
		var rpath := mesh_dir.path_join(stem + ".rormesh")
		if not FileAccess.file_exists(rpath):
			continue
		var minfo: Dictionary = sim_node.build_static_rormesh_info(FileAccess.get_file_as_bytes(rpath))
		var am: ArrayMesh = minfo.get("mesh", null)
		if am == null or am.get_surface_count() == 0:
			continue
		var smats: PackedStringArray = minfo.get("materials", PackedStringArray())
		for si in range(am.get_surface_count()):
			var smn := smats[si].to_lower() if si < smats.size() else ""
			if mat_cache.has(smn):
				am.surface_set_material(si, mat_cache[smn])
		var mi := MeshInstance3D.new()
		mi.mesh = am
		model_root.add_child(mi)
		var ab := am.get_aabb()
		if ab.size.length_squared() > 1e-4:
			combined_aabb = ab if not has_aabb else combined_aabb.merge(ab)
			has_aabb = true
		added_meshes += 1

	if not has_aabb:
		vp.queue_free()
		_save_mod_preview_image(_render_procedural_fallback_preview(str(mdict.get("name", "Mod"))), mod_dir, mod_id)
		reload_catalogs_live()
		return

	var center := combined_aabb.get_center()
	var radius := maxf(0.8, combined_aabb.size.length() * 0.52)
	var cam := Camera3D.new()
	cam.fov = 38.0
	cam.near = 0.05
	cam.far = maxf(100.0, radius * 14.0)
	var cam_dir := Vector3(0.76, 0.34, 0.72).normalized()
	var cam_pos := center + cam_dir * (radius * 2.55)
	vp.add_child(cam)
	add_child(vp)
	cam.look_at_from_position(cam_pos, center, Vector3.UP)

	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	if is_instance_valid(vp) and vp.get_texture() != null:
		var shot := vp.get_texture().get_image()
		if shot != null and not shot.is_empty():
			_save_mod_preview_image(shot, mod_dir, mod_id)
	if is_instance_valid(vp):
		vp.queue_free()
	reload_catalogs_live()

func _on_map_card_selected(idx: int) -> void:
	pending_terrain_idx = idx
	_refresh_selector_highlights()

func _on_vehicle_model_clicked(v_idx: int) -> void:
	if _is_vehicle_blocked_in_current_room(v_idx):
		_show_hud_toast(Loc.rf("Локальные ZIP-моды запрещены в этой комнате"))
		return
	pending_vehicle_idx = v_idx
	pending_config_idx = selected_config_idx if (v_idx == selected_vehicle_idx) else 0
	garage_showing_configs = true
	_rebuild_vehicle_grid()
	if using_gamepad_hud: _focus_menu_entry.call_deferred()
	_refresh_selector_highlights()

func _on_vehicle_config_selected(c_idx: int) -> void:
	pending_config_idx = c_idx
	_refresh_selector_highlights()
	if using_gamepad_hud: btn_vehicle_replace.grab_focus()

# ----------------------------------------------------------------------------
# Floating RoR Vehicle Commands Panel (doors, hood, trunk, crane booms, etc.)
# ----------------------------------------------------------------------------
func _rebuild_commands_panel() -> void:
	for c in commands_list.get_children():
		c.queue_free()
	command_row_widgets.clear()
	_hook_toggle_btn = null
	_hook_last_locked = -1
	_tie_toggle_btn = null
	_tie_last_count = -1

	var tie_st: Dictionary = sim_node.get_tie_status() if (sim_node != null and sim_node.has_method("get_tie_status")) else {}
	var has_crane_ties := bool(tie_st.get("is_crane_ties", false)) and int(tie_st.get("total", 0)) > 0
	var tied_cnt := int(tie_st.get("tied", 0))

	if has_crane_ties:
		var tie_panel := PanelContainer.new()
		tie_panel.mouse_filter = Control.MOUSE_FILTER_PASS
		_style_panel(tie_panel, Color(0.14, 0.17, 0.23, 0.95), Color(0.94, 0.48, 0.14, 0.80), 10, 12, 9, 1)
		var trow := HBoxContainer.new()
		trow.mouse_filter = Control.MOUSE_FILTER_PASS
		trow.add_theme_constant_override("separation", 8)
		tie_panel.add_child(trow)

		var tlbl := Label.new()
		tlbl.text = "Crane Slings (O / L)"
		tlbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tlbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		tlbl.add_theme_font_size_override("font_size", 15)
		tlbl.add_theme_color_override("font_color", Color(0.98, 0.92, 0.80))
		trow.add_child(tlbl)

		var tbtn := Button.new()
		tbtn.custom_minimum_size = Vector2(126, 44)
		tbtn.mouse_filter = Control.MOUSE_FILTER_PASS
		tbtn.add_theme_font_size_override("font_size", 14)
		tbtn.text = ("RELEASE (%d)" % tied_cnt) if tied_cnt > 0 else "ATTACH (O)"
		if tied_cnt > 0:
			_style_button(tbtn, Color(0.88, 0.36, 0.12, 0.98), Color(1.0, 0.46, 0.18, 1.0), 8, 12, 5)
		else:
			_style_button(tbtn, Color(0.18, 0.25, 0.34, 0.96), Color(0.28, 0.38, 0.50, 1.0), 8, 12, 5)
		tbtn.pressed.connect(func():
			if _cmd_scroll_accum < 12.0:
				_trigger_ties_or_slings()
		)
		trow.add_child(tbtn)
		commands_list.add_child(tie_panel)
		_tie_toggle_btn = tbtn
		_tie_last_count = tied_cnt

	var hook_infos: Array = sim_node.get_hook_infos() if (sim_node != null and sim_node.has_method("get_hook_infos")) else []
	var has_crane_hook := false
	var locked_hooks := 0
	for hi in hook_infos:
		if bool(hi.get("is_crane_hook", false)):
			has_crane_hook = true
		if bool(hi.get("locked", false)):
			locked_hooks += 1

	if has_crane_hook:
		var hook_panel := PanelContainer.new()
		hook_panel.mouse_filter = Control.MOUSE_FILTER_PASS
		_style_panel(hook_panel, Color(0.14, 0.17, 0.23, 0.95), Color(0.94, 0.48, 0.14, 0.80), 10, 12, 9, 1)
		var hrow := HBoxContainer.new()
		hrow.mouse_filter = Control.MOUSE_FILTER_PASS
		hrow.add_theme_constant_override("separation", 8)
		hook_panel.add_child(hrow)

		var hlbl := Label.new()
		hlbl.text = "Crane Hook (L)"
		hlbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		hlbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		hlbl.add_theme_font_size_override("font_size", 15)
		hlbl.add_theme_color_override("font_color", Color(0.98, 0.92, 0.80))
		hrow.add_child(hlbl)

		var hbtn := Button.new()
		hbtn.custom_minimum_size = Vector2(126, 44)
		hbtn.mouse_filter = Control.MOUSE_FILTER_PASS
		hbtn.add_theme_font_size_override("font_size", 14)
		hbtn.text = ("RELEASE (%d)" % locked_hooks) if locked_hooks > 0 else "HOOK (L)"
		if locked_hooks > 0:
			_style_button(hbtn, Color(0.88, 0.36, 0.12, 0.98), Color(1.0, 0.46, 0.18, 1.0), 8, 12, 5)
		else:
			_style_button(hbtn, Color(0.18, 0.25, 0.34, 0.96), Color(0.28, 0.38, 0.50, 1.0), 8, 12, 5)
		hbtn.pressed.connect(func():
			if _cmd_scroll_accum < 12.0:
				_trigger_hooks_or_ropes()
		)
		hrow.add_child(hbtn)
		commands_list.add_child(hook_panel)
		_hook_toggle_btn = hbtn
		_hook_last_locked = locked_hooks

	var cmds: Array = sim_node.get_vehicle_commands()
	if cmds.is_empty():
		commands_bulk_row.visible = false
		if not has_crane_hook and not has_crane_ties:
			var empty_lbl := Label.new()
			empty_lbl.text = "No interactive commands on this vehicle"
			empty_lbl.add_theme_font_size_override("font_size", 12)
			empty_lbl.add_theme_color_override("font_color", Color(0.62, 0.68, 0.76))
			commands_list.add_child(empty_lbl)
		return

	var one_press_count := 0
	for cmd in cmds:
		var sk: int = int(cmd.get("short_key", 0))
		var lk: int = int(cmd.get("long_key", 0))
		var lbl_txt: String = str(cmd.get("label", "Command"))
		var is_1p: bool = bool(cmd.get("is_1press", false))
		var prog: float = float(cmd.get("progress", 0.0))
		if is_1p:
			one_press_count += 1

		var row_panel := PanelContainer.new()
		row_panel.mouse_filter = Control.MOUSE_FILTER_PASS
		_style_panel(row_panel, Color(0.11, 0.14, 0.19, 0.92), Color(0.22, 0.28, 0.36, 0.68), 10, 12, 9, 1)

		var vbx := VBoxContainer.new()
		vbx.mouse_filter = Control.MOUSE_FILTER_PASS
		vbx.add_theme_constant_override("separation", 6)
		row_panel.add_child(vbx)

		var top_r := HBoxContainer.new()
		top_r.mouse_filter = Control.MOUSE_FILTER_PASS
		top_r.add_theme_constant_override("separation", 8)
		vbx.add_child(top_r)

		var lbl := Label.new()
		lbl.text = lbl_txt
		lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		lbl.add_theme_font_size_override("font_size", 15)
		lbl.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0))
		lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		top_r.add_child(lbl)

		var toggle_btn: Button = null
		if is_1p:
			toggle_btn = Button.new()
			toggle_btn.custom_minimum_size = Vector2(102, 44)
			toggle_btn.mouse_filter = Control.MOUSE_FILTER_PASS
			toggle_btn.add_theme_font_size_override("font_size", 14)
			toggle_btn.text = "CLOSE" if prog > 0.5 else "OPEN"
			_style_button(toggle_btn, Color(0.16, 0.21, 0.28, 0.95), Color(0.24, 0.32, 0.42, 1.0), 8, 12, 5)
			toggle_btn.pressed.connect(func():
				if _cmd_scroll_accum < 12.0:
					sim_node.toggle_command_pair(sk, lk)
			)
			top_r.add_child(toggle_btn)
		else:
			var btn_m := Button.new()
			btn_m.custom_minimum_size = Vector2(56, 44)
			btn_m.mouse_filter = Control.MOUSE_FILTER_PASS
			btn_m.text = "-"
			btn_m.add_theme_font_size_override("font_size", 22)
			_style_button(btn_m, Color(0.16, 0.21, 0.28, 0.95), Color(0.24, 0.32, 0.42, 1.0), 8, 6, 3)
			btn_m.button_down.connect(func(): sim_node.set_command_key(sk, 1.0))
			btn_m.button_up.connect(func(): sim_node.set_command_key(sk, 0.0))
			top_r.add_child(btn_m)

			var btn_p := Button.new()
			btn_p.custom_minimum_size = Vector2(56, 44)
			btn_p.mouse_filter = Control.MOUSE_FILTER_PASS
			btn_p.text = "+"
			btn_p.add_theme_font_size_override("font_size", 22)
			_style_button(btn_p, Color(0.92, 0.40, 0.12, 0.96), Color(1.0, 0.49, 0.19, 1.0), 8, 6, 3)
			btn_p.button_down.connect(func(): sim_node.set_command_key(lk, 1.0))
			btn_p.button_up.connect(func(): sim_node.set_command_key(lk, 0.0))
			top_r.add_child(btn_p)

		var pb := ProgressBar.new()
		pb.custom_minimum_size = Vector2(0, 7)
		pb.mouse_filter = Control.MOUSE_FILTER_IGNORE
		pb.min_value = 0.0
		pb.max_value = 100.0
		pb.value = prog * 100.0
		pb.show_percentage = false
		vbx.add_child(pb)

		commands_list.add_child(row_panel)
		command_row_widgets.append({"sk": sk, "lk": lk, "is_1p": is_1p, "btn": toggle_btn, "pb": pb, "last_open": prog > 0.5})

	commands_bulk_row.visible = (one_press_count >= 2)

func _update_commands_panel_live() -> void:
	if not commands_panel.visible:
		return
	if is_instance_valid(_tie_toggle_btn) and sim_node != null and sim_node.has_method("get_tie_status"):
		var tie_st: Dictionary = sim_node.get_tie_status()
		var tied_cnt := int(tie_st.get("tied", 0))
		if tied_cnt != _tie_last_count:
			_tie_last_count = tied_cnt
			_tie_toggle_btn.text = ("RELEASE (%d)" % tied_cnt) if tied_cnt > 0 else "ATTACH (O)"
			if tied_cnt > 0:
				_style_button(_tie_toggle_btn, Color(0.88, 0.36, 0.12, 0.98), Color(1.0, 0.46, 0.18, 1.0), 8, 12, 5)
			else:
				_style_button(_tie_toggle_btn, Color(0.18, 0.25, 0.34, 0.96), Color(0.28, 0.38, 0.50, 1.0), 8, 12, 5)
	if is_instance_valid(_hook_toggle_btn) and sim_node != null and sim_node.has_method("get_hook_infos"):
		var hook_infos: Array = sim_node.get_hook_infos()
		var locked_hooks := 0
		for hi in hook_infos:
			if bool(hi.get("locked", false)):
				locked_hooks += 1
		if locked_hooks != _hook_last_locked:
			_hook_last_locked = locked_hooks
			_hook_toggle_btn.text = ("RELEASE (%d)" % locked_hooks) if locked_hooks > 0 else "HOOK (L)"
			if locked_hooks > 0:
				_style_button(_hook_toggle_btn, Color(0.88, 0.36, 0.12, 0.98), Color(1.0, 0.46, 0.18, 1.0), 8, 12, 5)
			else:
				_style_button(_hook_toggle_btn, Color(0.18, 0.25, 0.34, 0.96), Color(0.28, 0.38, 0.50, 1.0), 8, 12, 5)
	if command_row_widgets.is_empty():
		return
	var cmds: Array = sim_node.get_vehicle_commands()
	if cmds.size() != command_row_widgets.size():
		_rebuild_commands_panel()
		return
	for i in range(cmds.size()):
		var prog: float = float(cmds[i].get("progress", 0.0))
		var moving: int = int(cmds[i].get("moving", 0))
		var w: Dictionary = command_row_widgets[i]
		var pb: ProgressBar = w["pb"]
		if is_instance_valid(pb):
			pb.value = prog * 100.0
		if bool(w["is_1p"]) and is_instance_valid(w["btn"]):
			var btn: Button = w["btn"]
			var is_open := (moving > 0) or (moving == 0 and prog > 0.5)
			btn.text = "CLOSE" if is_open else "OPEN"
			if is_open != bool(w["last_open"]):
				w["last_open"] = is_open
				if is_open:
					_style_button(btn, Color(0.88, 0.40, 0.12, 0.96), Color(0.98, 0.48, 0.18, 1.0), 6, 8, 3)
				else:
					_style_button(btn, Color(0.16, 0.21, 0.28, 0.95), Color(0.24, 0.32, 0.42, 1.0), 6, 8, 3)

func _set_all_onepress_commands(open_all: bool) -> void:
	for cmd in sim_node.get_vehicle_commands():
		if not bool(cmd.get("is_1press", false)):
			continue
		var sk: int = int(cmd.get("short_key", 0))
		var lk: int = int(cmd.get("long_key", 0))
		var prog: float = float(cmd.get("progress", 0.0))
		var moving: int = int(cmd.get("moving", 0))
		var cur_open := (moving > 0) or (moving == 0 and prog > 0.5)
		if cur_open != open_all:
			sim_node.toggle_command_pair(sk, lk)

# ----------------------------------------------------------------------------
# Radial Menu Actions
# ----------------------------------------------------------------------------
func _toggle_physics_freeze() -> void:
	physics_frozen = not physics_frozen
	sim_node.set_paused(physics_frozen or move_vehicle_mode)
	vehicle_audio.set_paused(physics_frozen)
	_set_time_scale(time_scale)
	_refresh_photo_pause_btn()

func _set_time_scale(val: float) -> void:
	time_scale = clampf(val, 0.05, 1.0)
	if time_scale < 0.98:
		saved_slowmo_scale = time_scale
	if absf(slowmo_slider.value - time_scale) > 0.005:
		slowmo_slider.value = time_scale
	slowmo_label.text = Loc.tr_text("TIME SCALE  |  %.2fx" % time_scale) if not physics_frozen else Loc.tr_text("TIME SCALE  |  PAUSED (0.00x)")
	slowmo_btn.text = "%.2fx" % time_scale if time_scale < 0.99 else "1.0x"
	if physics_frozen:
		slowmo_btn.text = "PAUSED" if language_code == "en" else "ПАУЗА"
	_style_topbar_btn(slowmo_btn, physics_frozen or time_scale < 0.99, false)
	if btn_slowmo_pause != null:
		btn_slowmo_pause.text = ("ПРОДОЛЖИТЬ ФИЗИКУ" if physics_frozen else "ПАУЗА ФИЗИКИ (0x)") if language_code == "ru" else ("RESUME PHYSICS" if physics_frozen else "PAUSE PHYSICS (0x)")
		if physics_frozen:
			RixofUI.style_accent_button(btn_slowmo_pause, 2, 8, 5)
		else:
			_style_button(btn_slowmo_pause, RixofUI.COL_ASPHALT, RixofUI.COL_ASPHALT_HOVER, 2, 8, 5)
	if quick_slowmo_btn != null:
		var q_active := (not physics_frozen) and (time_scale < 0.99)
		quick_slowmo_btn.text = "SLO"
		_style_topbar_btn(quick_slowmo_btn, q_active, false)

func toggle_quick_slowmo() -> void:
	if physics_frozen:
		_toggle_physics_freeze()
	if time_scale >= 0.98:
		_set_time_scale(clampf(saved_slowmo_scale, 0.05, 0.90))
	else:
		_set_time_scale(1.0)

func _sync_radial_state() -> void:
	radial_menu.set_freecam_mode(camera_mode == View.FREE)
	radial_menu.set_drivetrain_state(sim_node.get_drivetrain_state())
	var cpls: Array = sim_node.get_coupler_infos()
	var my_cpl_cnt := 0
	var locked_cnt := 0
	for c in cpls:
		if bool(c.get("is_active_actor", false)):
			my_cpl_cnt += 1
		if str(c.get("state", "")) == "locked":
			locked_cnt += 1
	radial_menu.set_vehicle_state(
		sim_node.get_vehicle_count(),
		sim_node.get_active_vehicle_index(),
		sim_node.get_vehicle_commands().size(),
		sim_node.is_engine_running(),
		sim_node.has_engine(),
		cpls.size() if cpls.size() > 0 else my_cpl_cnt,
		locked_cnt / 2
	)
	var cc_st: Dictionary = sim_node.get_cruise_control_state()
	var act_lst: Dictionary = sim_node.get_light_state_for(sim_node.get_active_vehicle_index())
	radial_menu.set_extra_vehicle_features(
		live_repair_enabled,
		node_grab_mode,
		bool(cc_st.get("enabled", false)),
		float(cc_st.get("target_kmh", 0.0)),
		sim_node.get_tyre_pressure(),
		_time_of_day_text(),
		sim_node.get_active_tethers().size(),
		sim_node.get_headlight_mode(),
		bool(act_lst.get("fog_lights", false)),
		bool(act_lst.get("beacons", false)),
		sim_node.get_blinker_mode() == 3,
		bool(act_lst.get("has_fog_lights", false)),
		bool(act_lst.get("has_beacons", false))
	)
	var active_ai_r: int = sim_node.get_active_vehicle_index()
	var act_dum_cnt := 0
	for dst_r in _dummy_cached_states:
		if int(dst_r.get("actor_idx", -1)) == active_ai_r:
			act_dum_cnt += 1
	radial_menu.set_dummies_active_count(act_dum_cnt)

func _is_gamepad_connected() -> bool:
	return _sim_gamepad_connected or (not Input.get_connected_joypads().is_empty())

func _get_gamepad_device_id() -> int:
	var pads := Input.get_connected_joypads()
	return pads[0] if not pads.is_empty() else -1

func _get_gamepad_name() -> String:
	if _sim_gamepad_connected and not _sim_gamepad_name.is_empty():
		return _sim_gamepad_name
	var dev_id := _get_gamepad_device_id()
	if dev_id >= 0:
		var nm := Input.get_joy_name(dev_id).strip_edges()
		return nm if not nm.is_empty() else ("Controller #%d" % (dev_id + 1))
	return "None"

func set_simulated_gamepad(connected: bool, dev_name: String = "Xbox Wireless Controller") -> void:
	_sim_gamepad_connected = connected
	_sim_gamepad_name = dev_name if connected else ""
	_refresh_gamepad_presence()

func _on_joy_connection_changed(_device: int, _connected: bool) -> void:
	_refresh_gamepad_presence()

func _refresh_gamepad_presence() -> void:
	var has_gp := _is_gamepad_connected()
	btn_tab_gamepad.visible = has_gp
	if not has_gp:
		if active_settings_tab == 3:
			_select_settings_tab(0)
		if using_gamepad_hud:
			_set_using_gamepad_hud(false)
	_refresh_gamepad_labels()

func _set_using_gamepad_hud(active: bool) -> void:
	if using_gamepad_hud == active:
		return
	using_gamepad_hud = active
	if active:
		active_touches.clear()
		_touch_clutch_id = -999
		_touch_clutch_val = 0.0
		_touch_gas_id = -999
		_touch_gas_val = 0.0
		_touch_brake_id = -999
		_touch_brake_val = 0.0
	_update_touch_controls_visibility()

func _is_desktop_platform() -> bool:
	if _force_desktop_mode:
		return true
	var os_n := OS.get_name()
	return os_n == "Linux" or os_n == "Windows" or os_n == "macOS"

func _apply_frame_limit() -> void:
	if frame_limit <= 0:
		Engine.max_fps = 0
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED)
	else:
		Engine.max_fps = frame_limit
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)

func _frame_limit_label() -> String:
	return "FPS LIMIT: VSYNC" if frame_limit <= 0 else "FPS LIMIT: %d FPS" % frame_limit

func _build_display_controls() -> void:
	_apply_frame_limit()
	btn_frame_limit = Button.new()
	btn_frame_limit.name = "BtnFrameLimit"
	btn_frame_limit.custom_minimum_size = Vector2(0, 44)
	btn_frame_limit.add_theme_font_size_override("font_size", 14)
	btn_frame_limit.text = _frame_limit_label()
	_style_button(btn_frame_limit, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
	btn_frame_limit.pressed.connect(func():
		var idx := FRAME_LIMITS.find(frame_limit)
		frame_limit = FRAME_LIMITS[(idx + 1) % FRAME_LIMITS.size()]
		_apply_frame_limit()
		_save_persistent_settings()
		_refresh_settings_labels()
	)
	tab_graphics.add_child(btn_frame_limit)
	sim_node.set_physics_detail(physics_detail)
	var row := HBoxContainer.new()
	row.name = "PhysicsDetail"
	row.add_theme_constant_override("separation", 8)
	tab_gameplay.add_child(row)
	var title := Label.new()
	title.text = "PHYSICS"
	title.add_theme_font_size_override("font_size", 13)
	title.add_theme_color_override("font_color", Color(0.84, 0.88, 0.94))
	row.add_child(title)
	var hint := Label.new()
	hint.text = PHYSICS_HINTS[physics_detail]
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_font_size_override("font_size", 12)
	hint.add_theme_color_override("font_color", Color(0.66, 0.72, 0.80))
	tab_gameplay.add_child(hint)
	_physics_mode_hint = hint
	_physics_mode_buttons.clear()
	var group := ButtonGroup.new()
	for i in PHYSICS_MODES.size():
		var button := Button.new()
		button.name = PHYSICS_MODES[i]
		button.text = PHYSICS_MODES[i].to_upper()
		button.toggle_mode = true
		button.button_group = group
		button.button_pressed = i == physics_detail
		button.custom_minimum_size.y = 42
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.add_theme_font_size_override("font_size", 13)
		_style_button(button, RixofUI.COL_ASPHALT, RixofUI.COL_ASPHALT_HOVER, 2, 6, 4)
		var selected := RixofUI.box(RixofUI.COL_ACCENT, 2, 6, 6, 4, 4)
		button.add_theme_stylebox_override("pressed", selected)
		button.add_theme_stylebox_override("hover_pressed", selected)
		button.add_theme_color_override("font_pressed_color", RixofUI.COL_TEXT_DARK)
		button.add_theme_color_override("font_hover_pressed_color", RixofUI.COL_TEXT_DARK)
		button.pressed.connect(func():
			set_physics_mode(i)
		)
		if i == 1:
			_attach_beta_badge(button, "BETA")
		row.add_child(button)
		_physics_mode_buttons.append(button)
	# Screen Edge Margin / Android Corner Gesture Safe Inset row
	var edge_row := HBoxContainer.new()
	edge_row.name = "EdgeMarginRow"
	edge_row.add_theme_constant_override("separation", 8)
	var edge_title := Label.new()
	edge_title.name = "LblEdgeMarginTitle"
	edge_title.text = "SCREEN EDGE MARGIN"
	edge_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	edge_title.add_theme_font_size_override("font_size", 13)
	edge_title.add_theme_color_override("font_color", Color(0.84, 0.88, 0.94))
	edge_row.add_child(edge_title)
	var btn_em_m := Button.new()
	btn_em_m.name = "BtnEdgeMarginDown"
	btn_em_m.text = "−"
	btn_em_m.custom_minimum_size = Vector2(46, 40)
	_style_button(btn_em_m, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
	btn_em_m.pressed.connect(func():
		hud_edge_margin = clampf(snappedf(hud_edge_margin - 8.0, 4.0), 0.0, 80.0)
		_apply_hud_scale()
		_save_persistent_settings()
		_refresh_settings_labels()
	)
	edge_row.add_child(btn_em_m)
	_edge_margin_lbl = Label.new()
	_edge_margin_lbl.name = "LblEdgeMarginVal"
	_edge_margin_lbl.custom_minimum_size = Vector2(58, 0)
	_edge_margin_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_edge_margin_lbl.add_theme_font_size_override("font_size", 13)
	_edge_margin_lbl.add_theme_color_override("font_color", Color(0.96, 0.72, 0.28))
	edge_row.add_child(_edge_margin_lbl)
	var btn_em_p := Button.new()
	btn_em_p.name = "BtnEdgeMarginUp"
	btn_em_p.text = "+"
	btn_em_p.custom_minimum_size = Vector2(46, 40)
	_style_button(btn_em_p, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
	btn_em_p.pressed.connect(func():
		hud_edge_margin = clampf(snappedf(hud_edge_margin + 8.0, 4.0), 0.0, 80.0)
		_apply_hud_scale()
		_save_persistent_settings()
		_refresh_settings_labels()
	)
	edge_row.add_child(btn_em_p)
	tab_gameplay.add_child(edge_row)

	var edit := Button.new()
	edit.name = "BtnAdjustGauges"
	edit.text = "CUSTOMIZE HUD & BUTTONS"
	edit.custom_minimum_size = Vector2(0, 44)
	edit.add_theme_font_size_override("font_size", 14)
	_style_button(edit, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
	edit.pressed.connect(_open_gauge_editor)
	tab_gameplay.add_child(edit)
	btn_gauge_editor = edit
	_build_lite_physics_prompt()

func set_physics_mode(mode_idx: int) -> void:
	physics_detail = clampi(mode_idx, 0, PHYSICS_MODES.size() - 1)
	if _physics_mode_hint != null:
		_physics_mode_hint.text = PHYSICS_HINTS[physics_detail]
	for idx in range(_physics_mode_buttons.size()):
		var b: Button = _physics_mode_buttons[idx]
		if is_instance_valid(b):
			b.set_pressed_no_signal(idx == physics_detail)
	sim_node.set_physics_detail(physics_detail)
	_low_fps_timer = 0.0
	_save_persistent_settings()

func _build_lite_physics_prompt() -> void:
	if _lite_prompt_panel != null and is_instance_valid(_lite_prompt_panel):
		return
	var ui_layer := get_node_or_null("UILayer")
	if ui_layer == null:
		return
	var p := PanelContainer.new()
	p.name = "LitePhysicsPrompt"
	p.visible = false
	p.anchor_left = 0.5
	p.anchor_top = 0.5
	p.anchor_right = 0.5
	p.anchor_bottom = 0.5
	p.offset_left = -215.0
	p.offset_top = -112.0
	p.offset_right = 215.0
	p.offset_bottom = 112.0
	_style_panel(p, Color(0.07, 0.09, 0.12, 0.96), Color(0.26, 0.31, 0.39, 0.78), 14, 22, 18, 1)
	ui_layer.add_child(p)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 12)
	p.add_child(vb)

	var hdr := Label.new()
	hdr.text = "LOW FPS DETECTED"
	hdr.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hdr.add_theme_font_size_override("font_size", 16)
	hdr.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0))
	vb.add_child(hdr)

	var body := Label.new()
	body.text = "Switch to LITE (BETA) physics (120 Hz rigid + minimal damage) for smoother 60 FPS on this device?\nMultiplayer Cross-Play stays 100% compatible."
	body.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body.add_theme_font_size_override("font_size", 13)
	body.add_theme_color_override("font_color", Color(0.76, 0.81, 0.88))
	vb.add_child(body)

	var btn_row := HBoxContainer.new()
	btn_row.add_theme_constant_override("separation", 10)
	vb.add_child(btn_row)

	var btn_lite := Button.new()
	btn_lite.name = "BtnSwitchLite"
	btn_lite.text = "SWITCH TO LITE"
	btn_lite.custom_minimum_size = Vector2(0, 44)
	btn_lite.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_lite.add_theme_font_size_override("font_size", 13)
	_style_button(btn_lite, Color(0.86, 0.35, 0.09, 0.96), Color(0.95, 0.43, 0.15, 1.0), 8)
	btn_lite.pressed.connect(func():
		p.visible = false
		lite_prompt_dismissed = true
		set_physics_mode(1)
		_show_hud_toast("LITE PHYSICS ENABLED")
	)
	btn_row.add_child(btn_lite)

	var btn_keep := Button.new()
	btn_keep.name = "BtnKeepFull"
	btn_keep.text = "KEEP FULL"
	btn_keep.custom_minimum_size = Vector2(0, 44)
	btn_keep.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_keep.add_theme_font_size_override("font_size", 13)
	_style_button(btn_keep, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
	btn_keep.pressed.connect(func():
		p.visible = false
		lite_prompt_dismissed = true
		_save_persistent_settings()
	)
	btn_row.add_child(btn_keep)

	_lite_prompt_panel = p

func show_lite_physics_prompt() -> void:
	if _lite_prompt_panel == null or not is_instance_valid(_lite_prompt_panel):
		_build_lite_physics_prompt()
	if _lite_prompt_panel != null:
		_lite_prompt_panel.visible = true

func _monitor_low_fps_for_lite_prompt(delta: float, fps: float) -> void:
	if physics_detail != 0 or lite_prompt_dismissed or physics_frozen:
		_low_fps_timer = 0.0
		return
	if DisplayServer.get_name() == "headless":
		return
	if _lite_prompt_panel != null and _lite_prompt_panel.visible:
		return
	if app_state != AppState.PLAYING or settings_panel.visible or pause_panel.visible:
		_low_fps_timer = 0.0
		return
	_play_warmup_timer += delta
	if _play_warmup_timer < 4.5:
		return
	if fps > 1.0 and fps < 26.0:
		_low_fps_timer += delta
		if _low_fps_timer >= 5.5:
			_low_fps_timer = 0.0
			show_lite_physics_prompt()
	else:
		_low_fps_timer = maxf(0.0, _low_fps_timer - delta * 1.5)

func _clear_all_touch_inputs() -> void:
	active_touches.clear()
	_orbit_touch_positions.clear()
	_gear_touch_ids.clear()
	_pinch_prev_dist = 0.0
	_wheel_touch_id = -999
	if touch_steering_wheel != null:
		touch_steering_wheel.release_touch()
	_touch_clutch_id = -999
	_touch_clutch_val = 0.0
	_touch_gas_id = -999
	_touch_gas_val = 0.0
	_touch_brake_id = -999
	_touch_brake_val = 0.0
	_joystick_touch_id = -999
	if fc_joystick != null: fc_joystick.release()
	if mv_joystick != null: mv_joystick.release()
	if walk_joystick != null: walk_joystick.release()
	_cmd_scroll_touch_id = -999
	if _grab_active:
		_end_node_grab()

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_WM_WINDOW_FOCUS_OUT or what == NOTIFICATION_APPLICATION_PAUSED:
		_clear_all_touch_inputs()

func _init_free_hud_layout_controls() -> void:
	if _hud_controls_detached or hud_root == null:
		return
	_hud_controls_detached = true
	hud_free_layer = Control.new()
	hud_free_layer.name = "HudFreeControlsLayer"
	hud_free_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	hud_free_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud_root.add_child(hud_free_layer)
	# Keep free controls underneath TopBar and floating panels so menus/dropdowns always draw on top!
	var top_bar := hud_root.get_node_or_null("TopBar")
	if top_bar != null:
		hud_root.move_child(hud_free_layer, top_bar.get_index())

	for item_id in ["steer_left", "steer_right", "wheel", "clutch", "gas", "brake", "handbrake", "reverse", "gears"]:
		var ctrl := _get_hud_item_control(item_id)
		if ctrl == null:
			continue
		var old_p := ctrl.get_parent()
		if old_p != null and old_p != hud_free_layer:
			old_p.remove_child(ctrl)
			hud_free_layer.add_child(ctrl)
		ctrl.set_anchors_preset(Control.PRESET_TOP_LEFT)
		ctrl.pivot_offset = Vector2.ZERO
		ctrl.size = HUD_LAYOUT_BASE_SIZES[item_id]

func _get_hud_item_control(id: String) -> Control:
	match id:
		"steer_left": return btn_steer_left
		"steer_right": return btn_steer_right
		"wheel": return touch_steering_wheel
		"clutch": return btn_clutch
		"gas": return btn_gas
		"brake": return btn_brake
		"handbrake": return btn_handbrake
		"reverse": return btn_reverse
		"gears": return manual_gears_box
		"gauges": return gauge_cluster
	return null

func _get_hud_item_scale(id: String) -> float:
	if id == "gauges":
		return gauge_zoom
	if hud_custom_layout.has(id):
		return clampf(float((hud_custom_layout[id] as Dictionary).get("scale", 1.0)), 0.55, 1.85)
	return 1.0

func _get_default_hud_item_pos(id: String, area: Rect2, base_sz: Vector2, factor: float) -> Vector2:
	var s := clampf(ui_scale_effective, 0.80, 1.22)
	var sw := base_sz.x * factor
	var sh := base_sz.y * factor
	var bl := Vector2(area.position.x, area.position.y + area.size.y)
	var br := Vector2(area.position.x + area.size.x, area.position.y + area.size.y)
	match id:
		"steer_left":  return Vector2(bl.x, bl.y - sh)
		"steer_right": return Vector2(bl.x + 174.0 * s, bl.y - sh)
		"wheel":       return Vector2(bl.x, bl.y - sh)
		"clutch":
			var left_top := (HUD_LAYOUT_BASE_SIZES["wheel"].y * _get_hud_item_scale("wheel") + 16.0) * s if steering_mode == 1 else (142.0 * s)
			return Vector2(bl.x, bl.y - left_top - sh)
		"gas":         return Vector2(br.x - sw, br.y - sh)
		"brake":       return Vector2(br.x - 138.0 * s - sw, br.y - sh)
		"handbrake":   return Vector2(br.x - sw, br.y - 170.0 * s - sh)
		"reverse":     return Vector2(br.x - 138.0 * s - sw, br.y - 138.0 * s - sh)
		"gears":       return Vector2(br.x - 138.0 * s - sw, br.y - 138.0 * s - sh)
		"gauges":      return area.position + (area.size - base_sz * factor).max(Vector2.ZERO) * gauge_anchor
	return area.position

func _place_hud_item(id: String, area: Rect2) -> void:
	var ctrl := _get_hud_item_control(id)
	if ctrl == null:
		return
	if id == "gauges":
		_place_gauges(ctrl, area)
		return
	var base_sz: Vector2 = HUD_LAYOUT_BASE_SIZES.get(id, ctrl.size)
	var item_sc := _get_hud_item_scale(id)
	var factor := clampf(ui_scale_effective, 0.78, 1.25) * item_sc
	factor = minf(factor, minf(area.size.x / maxf(base_sz.x, 1.0), area.size.y / maxf(base_sz.y, 1.0)))
	ctrl.pivot_offset = Vector2.ZERO
	ctrl.size = base_sz
	ctrl.scale = Vector2.ONE * factor
	var scaled_sz := base_sz * factor
	var room := (area.size - scaled_sz).max(Vector2.ZERO)
	if hud_custom_layout.has(id) and (hud_custom_layout[id] as Dictionary).has("anchor"):
		var a: Vector2 = ((hud_custom_layout[id] as Dictionary)["anchor"] as Vector2).clamp(Vector2.ZERO, Vector2.ONE)
		ctrl.global_position = area.position + room * a
	else:
		var def_p := _get_default_hud_item_pos(id, area, base_sz, factor)
		ctrl.global_position = Vector2(
			clampf(def_p.x, area.position.x, area.position.x + room.x),
			clampf(def_p.y, area.position.y, area.position.y + room.y))

func _apply_all_hud_item_layouts() -> void:
	if hud_root == null:
		return
	var area := hud_root.get_global_rect()
	if area.size.x < 100.0 or area.size.y < 100.0:
		return
	for id in HUD_LAYOUT_BASE_SIZES.keys():
		_place_hud_item(id, area)

func _set_hud_item_scale(id: String, sc: float) -> void:
	var clamped := clampf(sc, 0.55, 1.85)
	if id == "gauges":
		gauge_zoom = clampf(clamped, 0.6, 1.6)
		_place_gauges(gauge_cluster, hud_root.get_global_rect())
		return
	if not hud_custom_layout.has(id):
		var area := hud_root.get_global_rect()
		var ctrl := _get_hud_item_control(id)
		var room := (area.size - ctrl.get_global_rect().size).max(Vector2.ONE) if ctrl != null else Vector2.ONE
		var cur_a := ((ctrl.global_position - area.position) / room).clamp(Vector2.ZERO, Vector2.ONE) if ctrl != null else Vector2(0.5, 1.0)
		hud_custom_layout[id] = {"anchor": cur_a, "scale": clamped}
	else:
		(hud_custom_layout[id] as Dictionary)["scale"] = clamped
	_place_hud_item(id, hud_root.get_global_rect())

func _set_hud_item_from_global_pos(id: String, global_top_left: Vector2) -> void:
	var area := hud_root.get_global_rect()
	var ctrl := _get_hud_item_control(id)
	if ctrl == null:
		return
	var scaled_sz := ctrl.size * ctrl.scale
	var room := (area.size - scaled_sz).max(Vector2.ONE)
	var a := ((global_top_left - area.position) / room).clamp(Vector2.ZERO, Vector2.ONE)
	if id == "gauges":
		gauge_anchor = a
		_place_gauges(gauge_cluster, area)
		return
	var cur_sc := _get_hud_item_scale(id)
	hud_custom_layout[id] = {"anchor": a, "scale": cur_sc}
	_place_hud_item(id, area)

func _reset_custom_hud_layout() -> void:
	hud_custom_layout.clear()
	gauge_zoom = 1.0
	gauge_anchor = Vector2(0.5, 1.0)
	hud_edge_margin = 20.0 if (OS.get_name() in ["Android", "iOS"]) else 0.0
	_apply_hud_scale()

func _place_gauges(cluster: Control, area: Rect2) -> void:
	var factor := clampf(ui_scale_effective, 0.80, 1.22) * gauge_zoom
	factor = minf(factor, minf(area.size.x / cluster.size.x, area.size.y / cluster.size.y))
	cluster.pivot_offset = Vector2.ZERO
	cluster.scale = Vector2.ONE * factor
	cluster.global_position = area.position + (area.size - cluster.size * factor) * gauge_anchor

func _open_gauge_editor() -> void:
	if is_instance_valid(gauge_editor):
		return
	_clear_all_touch_inputs()
	var editor: Control = HUD_LAYOUT_EDITOR_SCRIPT.new()
	editor.setup(self)
	gauge_editor = editor
	settings_panel.hide()
	hud_root.show()
	var top_bar := hud_root.get_node_or_null("TopBar") as Control
	if top_bar != null:
		top_bar.hide()
	gauge_cluster.show()
	_update_touch_controls_visibility()
	_apply_hud_scale()
	$UILayer.add_child(editor)

func _close_hud_layout_editor() -> void:
	_clear_all_touch_inputs()
	_apply_hud_scale()
	_save_persistent_settings()
	var ed := gauge_editor
	gauge_editor = null
	if is_instance_valid(ed):
		ed.queue_free()
	var top_bar := hud_root.get_node_or_null("TopBar") as Control
	if top_bar != null:
		top_bar.show()
	settings_panel.show()
	hud_root.hide()
	_update_touch_controls_visibility()
	_refresh_settings_labels()

func _build_pc_controls_tab() -> void:
	var tabs_bar := settings_panel.get_node_or_null("VBox/TabsBar") as HBoxContainer
	var settings_vbox := settings_panel.get_node_or_null("VBox") as VBoxContainer
	if tabs_bar == null or settings_vbox == null:
		return

	var neutral := Color(0.13, 0.16, 0.21, 0.90)
	var neutral_h := Color(0.19, 0.23, 0.30, 0.96)

	btn_tab_controls = Button.new()
	btn_tab_controls.name = "BtnTabControls"
	btn_tab_controls.text = "PC CONTROLS"
	btn_tab_controls.custom_minimum_size = Vector2(0, 38)
	btn_tab_controls.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_tab_controls.add_theme_font_size_override("font_size", 12)
	btn_tab_controls.visible = _is_desktop_platform()
	_style_button(btn_tab_controls, neutral, neutral_h, 8)
	btn_tab_controls.pressed.connect(func(): _select_settings_tab(4))
	tabs_bar.add_child(btn_tab_controls)

	tab_controls = ScrollContainer.new()
	tab_controls.name = "TabControls"
	tab_controls.visible = false
	tab_controls.size_flags_vertical = Control.SIZE_EXPAND_FILL
	tab_controls.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	settings_vbox.add_child(tab_controls)
	settings_vbox.move_child(tab_controls, settings_back_btn.get_index())

	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 10)
	tab_controls.add_child(vb)

	var hdr := Label.new()
	hdr.text = "KEYBOARD & MOUSE"
	hdr.add_theme_font_size_override("font_size", 13)
	hdr.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
	vb.add_child(hdr)

	btn_pc_touch_hud = Button.new()
	btn_pc_touch_hud.name = "BtnPcTouchHud"
	btn_pc_touch_hud.custom_minimum_size = Vector2(0, 42)
	btn_pc_touch_hud.add_theme_font_size_override("font_size", 13)
	_style_button(btn_pc_touch_hud, Color(0.16, 0.19, 0.25, 0.92), Color(0.23, 0.28, 0.36, 0.98), 8)
	btn_pc_touch_hud.pressed.connect(func():
		pc_show_touch_hud = not pc_show_touch_hud
		_save_persistent_settings()
		_refresh_pc_controls_labels()
		_update_touch_controls_visibility()
	)
	vb.add_child(btn_pc_touch_hud)

	var guide_card := PanelContainer.new()
	_style_panel(guide_card, Color(0.10, 0.12, 0.17, 0.90), Color(0.22, 0.27, 0.34, 0.55), 10, 14, 12, 1)
	vb.add_child(guide_card)

	var guide := VBoxContainer.new()
	guide_card.add_child(guide)
	_binding_rows(guide, "Driving", [
		["↑ / ↓ or W / S", "Accelerate / brake"], ["← / → or A / D", "Steer"],
		["B or Z (Auto)", "Toggle reverse in automatic"],
		["Shift", "Clutch"], ["X / Z", "Shift up / down in manual"], ["Q", "Change gearbox mode"],
		["Space", "Hold parking brake"], ["P", "Toggle parking brake"], ["V", "Ignition / starter"],
		["N", "Headlights"], ["H", "Horn"], ["K", "Cruise control"],
		["T", "Tow rope / cargo ties"], ["L", "Live repair (hold)"],
		[", / .", "Left / right indicator"], ["/", "Hazard lights"]])
	_binding_rows(guide, "Time and cameras", [
		["J", "Freeze / resume physics"], ["Alt + ↑ / ↓", "Toggle slow motion"],
		["Alt + ← / →", "Slower / faster"], ["C", "Orbit / cockpit / vehicle cameras"],
		["Mouse drag", "Look around / move along camera rail"], ["Mouse Wheel or + / −", "Zoom"], ["Shift + C", "Free camera"]])
	_binding_rows(guide, "Vehicles and menus", [
		["R", "Reset vehicle"], ["Tab", "Next vehicle"], ["Ctrl + E", "Open garage"], ["E or M", "Radial menu"],
		["Esc", "Pause / back"], ["Arrows / Enter", "Navigate / select"], ["F3", "Performance display"],
		["Backspace", "Lift / place vehicle"], ["WASD, R / F, Q / E", "Move, raise / lower, rotate"],
		["L, Enter, Esc", "Level, place, cancel"], ["WASD, E / Q", "Fly free camera"]])
	_refresh_pc_controls_labels()

func _binding_rows(parent: VBoxContainer, title: String, entries: Array) -> void:
	var heading := Label.new()
	heading.text = title.to_upper()
	heading.add_theme_color_override("font_color", Color(1, 0.57, 0.27))
	parent.add_child(heading)
	for entry in entries:
		var row := HBoxContainer.new()
		parent.add_child(row)
		for col in range(2):
			var label := Label.new()
			label.text = entry[col]
			label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			label.size_flags_stretch_ratio = 0.9 if col == 0 else 1.1
			label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			label.add_theme_font_size_override("font_size", 14)
			row.add_child(label)

func _refresh_pc_controls_labels() -> void:
	if btn_tab_controls != null:
		btn_tab_controls.visible = _is_desktop_platform()
	if btn_pc_touch_hud != null:
		btn_pc_touch_hud.text = "ON-SCREEN TOUCH BUTTONS (PC): " + ("ON" if pc_show_touch_hud else "OFF (AUTO-HIDDEN)")

func adjust_camera_zoom(scale_factor: float) -> void:
	if camera_mode == View.COCKPIT:
		return
	cam_orbit_dist = clampf(cam_orbit_dist * scale_factor, CAM_DIST_MIN, CAM_DIST_MAX)

func _build_profiler_overlay() -> void:
	profiler_panel = PanelContainer.new()
	profiler_panel.name = "ProfilerPanel"
	profiler_panel.visible = false
	profiler_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	profiler_panel.anchor_left = 0.0
	profiler_panel.anchor_top = 0.0
	profiler_panel.anchor_right = 0.0
	profiler_panel.anchor_bottom = 0.0
	profiler_panel.offset_left = 14.0
	profiler_panel.offset_top = 60.0
	profiler_panel.offset_right = 700.0
	profiler_panel.offset_bottom = 102.0
	_style_panel(profiler_panel, Color(0.05, 0.07, 0.10, 0.86), Color(0.26, 0.34, 0.44, 0.72), 8, 10, 4, 1)
	hud_root.add_child(profiler_panel)

	profiler_label = Label.new()
	profiler_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	profiler_label.add_theme_font_size_override("font_size", 11)
	profiler_label.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	RixofUI.apply_mono(profiler_label, false)
	profiler_label.text = "PROF"
	profiler_panel.add_child(profiler_label)

	xray_telemetry_panel = PanelContainer.new()
	xray_telemetry_panel.name = "XRayTelemetryPanel"
	xray_telemetry_panel.visible = false
	xray_telemetry_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	xray_telemetry_panel.anchor_left = 0.0
	xray_telemetry_panel.anchor_top = 0.0
	xray_telemetry_panel.anchor_right = 0.0
	xray_telemetry_panel.anchor_bottom = 0.0
	xray_telemetry_panel.offset_left = 108.0
	xray_telemetry_panel.offset_top = 62.0
	xray_telemetry_panel.offset_right = 576.0
	xray_telemetry_panel.offset_bottom = 286.0
	_style_panel(xray_telemetry_panel, RixofUI.graphite(0.88), Color.TRANSPARENT, 2, 14, 10, 0)
	RixofUI.add_edge_accent(xray_telemetry_panel, "left", RixofUI.COL_ACCENT, 3.0)
	hud_root.add_child(xray_telemetry_panel)

	xray_telemetry_label = Label.new()
	xray_telemetry_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	xray_telemetry_label.add_theme_font_size_override("font_size", 11)
	xray_telemetry_label.add_theme_color_override("font_color", RixofUI.COL_TEXT)
	RixofUI.apply_mono(xray_telemetry_label, false)
	xray_telemetry_label.text = "X-RAY + TELEMETRY"
	xray_telemetry_panel.add_child(xray_telemetry_label)

func _update_gauge_cluster_visibility() -> void:
	if gauge_cluster == null:
		return
	if photo_mode_active or is_walking or camera_mode == View.FREE or move_vehicle_mode:
		gauge_cluster.visible = false
		return
	if camera_mode == View.COCKPIT:
		gauge_cluster.visible = show_cockpit_hud_gauges
	else:
		gauge_cluster.visible = true

func _update_touch_controls_visibility() -> void:
	var in_sandbox_mode: bool = (camera_mode == View.FREE or move_vehicle_mode or is_walking or photo_mode_active)
	var hide_for_pc: bool = _is_desktop_platform() and (not pc_show_touch_hud)
	var show_touch := (not photo_mode_active) and (is_instance_valid(gauge_editor) or (not hide_for_pc) and (not (using_gamepad_hud and gamepad_auto_hide_touch)) and (not in_sandbox_mode))
	left_pad.visible = show_touch
	if btn_steer_left != null: btn_steer_left.visible = show_touch and (steering_mode == 0)
	if btn_steer_right != null: btn_steer_right.visible = show_touch and (steering_mode == 0)
	if touch_steering_wheel != null: touch_steering_wheel.visible = show_touch and (steering_mode == 1)
	if tilt_indicator_panel != null: tilt_indicator_panel.visible = show_touch and (steering_mode == 2)
	right_pad.visible = show_touch
	if btn_gas != null: btn_gas.visible = show_touch
	if btn_brake != null: btn_brake.visible = show_touch
	btn_handbrake.visible = show_touch
	manual_gears_box.visible = show_touch and (gearbox_mode == 2)
	btn_clutch.visible = show_touch and (gearbox_mode == 2)
	btn_reverse.visible = show_touch and (gearbox_mode != 2)
	_update_gauge_cluster_visibility()
	_update_status_pill_display()
	if freecam_overlay != null:
		freecam_overlay.visible = (camera_mode == View.FREE and not move_vehicle_mode and not is_walking and not photo_mode_active)
		if fc_joystick != null:
			fc_joystick.visible = not hide_for_pc
		if fc_right_pad != null:
			fc_right_pad.visible = not hide_for_pc
	if move_car_overlay != null:
		move_car_overlay.visible = move_vehicle_mode and not is_walking and not photo_mode_active
		if mv_joystick != null:
			mv_joystick.visible = not hide_for_pc
		if mv_right_grid != null:
			mv_right_grid.visible = not hide_for_pc
	if walk_overlay != null:
		walk_overlay.visible = is_walking and camera_mode != View.FREE and not move_vehicle_mode and not photo_mode_active
		if walk_joystick != null:
			walk_joystick.visible = not hide_for_pc
		if walk_right_pad != null:
			walk_right_pad.visible = not hide_for_pc
	if _gas_prompt_panel != null and (camera_mode == View.FREE or move_vehicle_mode or is_walking or photo_mode_active):
		_gas_prompt_panel.visible = false
	if _status_feed_box != null:
		_status_feed_box.visible = (camera_mode != View.FREE and not photo_mode_active)
	if camera_mode == View.FREE or photo_mode_active:
		for hb in _walk_handle_buttons:
			if is_instance_valid(hb):
				hb.visible = false
	if damage_diagram != null:
		var dmg_parent := damage_diagram.get_parent()
		if dmg_parent is Control:
			(dmg_parent as Control).visible = not in_sandbox_mode
		else:
			damage_diagram.visible = not in_sandbox_mode
	if status_pill != null:
		_update_status_pill_display()
	if action_pill != null:
		action_pill.visible = not photo_mode_active
	if profiler_panel != null:
		profiler_panel.visible = (profiler_overlay_enabled or developer_mode) and (app_state == AppState.PLAYING) and (not photo_mode_active) and (camera_mode != View.FREE)
	if xray_telemetry_panel != null:
		xray_telemetry_panel.visible = (overlay_mode == 3 or overlay_mode == 4) and (app_state == AppState.PLAYING) and (not photo_mode_active)
	if mp_ui != null:
		if mp_ui.ingame_bar != null:
			mp_ui.ingame_bar.visible = (mp_client != null and mp_client.in_room) and (not photo_mode_active)
		if photo_mode_active:
			if mp_ui.chat_panel != null:
				mp_ui.chat_panel.visible = false
			if mp_ui.players_panel != null:
				mp_ui.players_panel.visible = false
	if photo_overlay != null:
		photo_overlay.visible = photo_mode_active
	if (photo_mode_active or camera_mode == View.FREE) and dummies_panel != null:
		dummies_panel.visible = false

func _update_status_pill_display(vname: String = "", fps: int = -1, def_b: int = -1, brk_b: int = -1) -> void:
	if status_pill == null:
		return
	if vname.is_empty() and sim_node != null and sim_node.get_vehicle_count() > 0:
		vname = sim_node.get_vehicle_name()
	if fps < 0:
		fps = Engine.get_frames_per_second()
	if (def_b < 0 or brk_b < 0) and sim_node != null and sim_node.get_vehicle_count() > 0:
		var td := sim_node.get_telemetry_dict()
		def_b = int(td.get("deformed_beams", 0))
		brk_b = int(td.get("broken_beams", 0))
	var parts: Array[String] = []
	if show_vehicle_name and not vname.is_empty():
		parts.append(vname)
	if show_fps_counter:
		parts.append("%d FPS" % fps)
	var has_telemetry := not parts.is_empty()
	if telemetry_label != null:
		telemetry_label.visible = has_telemetry
		if has_telemetry:
			telemetry_label.text = "  |  ".join(parts)
	var integrity: float = float(damage_diagram.overall_integrity) if damage_diagram != null else 1.0
	var dmg_pct := clampi(int(round((1.0 - integrity) * 100.0)), 0, 100)
	if (def_b > 0 or brk_b > 0) and dmg_pct == 0:
		dmg_pct = 1
	var show_dmg := show_damage_counter and (dmg_pct > 0)
	var dmg_col := Color(0.98, 0.84, 0.24, 1.0)
	if dmg_pct >= 60:
		dmg_col = Color(1.0, 0.28, 0.24, 1.0)
	elif dmg_pct >= 25:
		dmg_col = Color(1.0, 0.52, 0.16, 1.0)
	if damage_badge != null:
		damage_badge.visible = show_dmg
		if show_dmg:
			var dmg_prefix := "ПОВРЕЖДЕНИЯ" if language_code == "ru" else "DAMAGE"
			damage_badge.text = "%s: %d%%" % [dmg_prefix, dmg_pct]
			damage_badge.add_theme_color_override("font_color", dmg_col)
	var accent := status_pill.get_node_or_null("HBox/AccentBar") as ColorRect
	if accent != null:
		accent.color = dmg_col if (show_dmg and not has_telemetry) else Color(1.0, 0.44, 0.12, 1.0)
	status_pill.visible = (not photo_mode_active) and (camera_mode != View.FREE) and (has_telemetry or show_dmg)

func _refresh_gamepad_labels() -> void:
	lbl_gp_device.text = "CONNECTED: " + _get_gamepad_name()
	lbl_dz_val.text = "%d%%" % int(round(gamepad_deadzone * 100.0))
	lbl_lin_val.text = "%.1fx" % gamepad_linearity
	btn_gp_layout.text = "LAYOUT: STANDARD" if gamepad_layout == 0 else "LAYOUT: BUMPERS"
	if pad_guide_layout != gamepad_layout:
		pad_guide_layout = gamepad_layout
		lbl_gp_guide.hide()
		if pad_guide:
			pad_guide.get_parent().remove_child(pad_guide)
			pad_guide.queue_free()
		pad_guide = VBoxContainer.new()
		lbl_gp_guide.get_parent().add_child(pad_guide)
		var standard := gamepad_layout == 0
		_binding_rows(pad_guide, "Driving", [
			["Left stick", "Steer"], ["RT / LT", "Accelerate / brake"], ["A / Cross", "Parking brake"],
			["B / X" if standard else "RB / LB", "Shift up / down in manual"],
			["LB" if standard else "Right stick down", "Clutch"], ["X", "Reverse in automatic"],
			["D-pad ← / →", "Turn signals"], ["D-pad ↑ / ↓", "Hazards / ignition"], ["R3", "Reset vehicle"]])
		_binding_rows(pad_guide, "Camera and time", [
			["Y / Triangle", "Cycle cameras"], ["Right stick", "Look / move along camera rail"],
			["LB + D-pad ↑ / ↓", "Zoom"], ["Hold Select + Start", "Freeze / resume physics"], ["Start", "Pause menu"]])
		_binding_rows(pad_guide, "Menus and garage", [
			["Select or L3", "Radial menu"], ["Left stick / D-pad", "Navigate"], ["A / Cross or X", "Select"],
			["B / Circle", "Back"], ["Right stick ↑ / ↓", "Scroll list"], ["LB / RB", "Focus Replace / Spawn in garage"], ["Vehicle → Lights / Time", "Lighting and simulation speed"], ["Right stick in HUD editor", "Position gauges"]])
		_binding_rows(pad_guide, "Free camera and placement", [
			["Left stick / RT / LT", "Move / raise / lower"], ["Right stick", "Look or rotate vehicle"],
			["A / B", "Teleport here or place / return or cancel"], ["X / Y", "Change speed / upright vehicle"]])
	btn_gp_autohide.text = "AUTO-HIDE TOUCH HUD: " + ("ON" if gamepad_auto_hide_touch else "OFF")
	btn_gp_rumble.text = "VIBRATION / RUMBLE: " + ("ON" if gamepad_rumble else "OFF")

func _compute_auto_hud_scale() -> float:
	# Smart physical-screen-aware UI scale for Android phones, phablets, tablets & desktop
	var win_sz := DisplayServer.window_get_size()
	var dpi := float(DisplayServer.screen_get_dpi())
	if win_sz.x > 0 and win_sz.y > 0 and dpi >= 120.0:
		var diag_in := sqrt(float(win_sz.x * win_sz.x + win_sz.y * win_sz.y)) / dpi
		if diag_in < 5.8:
			return 1.12 # Compact phone: boost buttons for comfortable thumbs
		elif diag_in < 6.4:
			return 1.05 # Standard phone
		elif diag_in > 9.0:
			return 0.88 # Large tablet: crisp, non-giant controls
	# Also ensure controls never crowd gauges on narrow aspect ratios (< 16:9)
	var vp_sz := get_viewport().get_visible_rect().size
	if vp_sz.x > 100.0 and vp_sz.y > 100.0:
		var aspect := vp_sz.x / vp_sz.y
		if aspect < 1.60:
			return 0.90
	return 1.0

func _apply_hud_scale() -> void:
	_apply_safe_area_margins()
	ui_scale_effective = _compute_auto_hud_scale() if ui_scale_auto else clampf(ui_scale_manual, 0.75, 1.35)
	_apply_hud_scale_now()
	call_deferred("_apply_hud_scale_now")

func _apply_hud_scale_now() -> void:
	var s := Vector2(ui_scale_effective, ui_scale_effective)
	if left_controls_group != null:
		left_controls_group.pivot_offset = Vector2(0.0, left_controls_group.size.y)
		left_controls_group.scale = s
	if right_controls_group != null:
		right_controls_group.pivot_offset = Vector2(right_controls_group.size.x, right_controls_group.size.y)
		right_controls_group.scale = s
	if gauge_cluster != null:
		_place_gauges(gauge_cluster, hud_root.get_global_rect())
	if _hud_controls_detached:
		_apply_all_hud_item_layouts()

	# Uniformly scale ALL top-bar & floating HUD panels (TopBar pills, Commands, Couplers, Vehicle, SlowMo, Signals, Damage!)
	var top_s := clampf(ui_scale_effective, 0.85, 1.30)
	var drop_s := clampf(ui_scale_effective, 0.85, 1.25)
	var drop_v := Vector2(drop_s, drop_s)
	var top_btn_h := roundf(44.0 * top_s)
	var top_font := maxi(12, int(round(14.0 * top_s)))
	var status_font := maxi(13, int(round(15.0 * top_s)))
	var drop_top := top_btn_h + 22.0

	# TopBar is an HBoxContainer (Godot Containers reset child .scale), so scale real button/font sizes natively!
	if status_pill != null:
		status_pill.scale = Vector2.ONE
	if action_pill != null:
		action_pill.scale = Vector2.ONE
	if telemetry_label != null:
		telemetry_label.add_theme_font_size_override("font_size", status_font)
	if damage_badge != null:
		damage_badge.add_theme_font_size_override("font_size", top_font)
	if radial_btn != null:
		radial_btn.custom_minimum_size = Vector2(roundf(54.0 * top_s), top_btn_h)
	if cam_btn != null:
		cam_btn.custom_minimum_size = Vector2(roundf(88.0 * top_s), top_btn_h)
		cam_btn.add_theme_font_size_override("font_size", top_font)
	if switch_car_btn != null:
		switch_car_btn.custom_minimum_size = Vector2(roundf(84.0 * top_s), top_btn_h)
		switch_car_btn.add_theme_font_size_override("font_size", top_font)
	if quick_slowmo_btn != null:
		quick_slowmo_btn.custom_minimum_size = Vector2(roundf(54.0 * top_s), top_btn_h)
		quick_slowmo_btn.add_theme_font_size_override("font_size", top_font)
	if slowmo_btn != null:
		slowmo_btn.custom_minimum_size = Vector2(roundf(68.0 * top_s), top_btn_h)
		slowmo_btn.add_theme_font_size_override("font_size", top_font)
	for icon_btn in [signals_btn, reset_btn, pause_btn, menu_btn]:
		if icon_btn != null:
			(icon_btn as Button).custom_minimum_size = Vector2(roundf(48.0 * top_s), top_btn_h)
	if damage_panel != null:
		damage_panel.offset_top = drop_top
		damage_panel.pivot_offset = Vector2.ZERO
		damage_panel.scale = drop_v
	for right_panel in [commands_panel, couplers_panel, vehicle_panel, slowmo_dropdown, signals_dropdown]:
		if right_panel != null and right_panel is Control:
			var rp: Control = right_panel as Control
			var prev_h: float = rp.offset_bottom - rp.offset_top
			rp.offset_top = drop_top
			if prev_h > 20.0:
				rp.offset_bottom = drop_top + prev_h
			rp.pivot_offset = Vector2(rp.size.x, 0.0)
			rp.scale = drop_v

	var sb_s := clampf(ui_scale_effective, 0.85, 1.28)
	var sb_v := Vector2(sb_s, sb_s)
	if fc_joystick != null:
		fc_joystick.pivot_offset = Vector2(0.0, fc_joystick.size.y)
		fc_joystick.scale = sb_v
	if fc_right_pad != null:
		fc_right_pad.pivot_offset = Vector2(fc_right_pad.size.x, fc_right_pad.size.y)
		fc_right_pad.scale = sb_v
	if mv_joystick != null:
		mv_joystick.pivot_offset = Vector2(0.0, mv_joystick.size.y)
		mv_joystick.scale = sb_v
	if mv_right_grid != null:
		mv_right_grid.pivot_offset = Vector2(mv_right_grid.size.x, mv_right_grid.size.y)
		mv_right_grid.scale = sb_v
	if mv_action_bar != null:
		mv_action_bar.pivot_offset = Vector2(mv_action_bar.size.x * 0.5, 0.0)
		mv_action_bar.scale = Vector2(clampf(ui_scale_effective, 0.85, 1.20), clampf(ui_scale_effective, 0.85, 1.20))

func _setup_settings_scroll() -> void:
	if settings_panel == null:
		return
	# Comfortable centered height that fits cleanly on both 720p PC and narrow mobile displays
	settings_panel.offset_top = -270.0
	settings_panel.offset_bottom = 270.0
	var vbox := settings_panel.get_node_or_null("VBox")
	if vbox == null:
		return
	var wrap_tab := func(tab_ctrl: Control, scroll_name: String) -> ScrollContainer:
		if tab_ctrl == null:
			return null
		if tab_ctrl.get_parent() is ScrollContainer:
			return tab_ctrl.get_parent() as ScrollContainer
		var idx := tab_ctrl.get_index()
		var sc := ScrollContainer.new()
		sc.name = scroll_name
		sc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
		sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		sc.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
		sc.follow_focus = true
		var pad := MarginContainer.new()
		pad.name = "Pad"
		pad.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		pad.add_theme_constant_override("margin_right", 8)
		pad.add_theme_constant_override("margin_bottom", 4)
		sc.add_child(pad)
		vbox.add_child(sc)
		vbox.move_child(sc, idx)
		vbox.remove_child(tab_ctrl)
		tab_ctrl.visible = true
		tab_ctrl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tab_ctrl.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
		pad.add_child(tab_ctrl)
		return sc
	_tab_gameplay_scroll = wrap_tab.call(tab_gameplay, "TabGameplayScroll")
	_tab_camera_scroll = wrap_tab.call(tab_camera, "TabCameraScroll")
	_tab_graphics_scroll = wrap_tab.call(tab_graphics, "TabGraphicsScroll")
	_tab_audio_scroll = wrap_tab.call(tab_audio, "TabAudioScroll")

func _select_settings_tab(tab_idx: int) -> void:
	if tab_idx == 3 and not _is_gamepad_connected():
		tab_idx = 0
	if tab_idx == 4 and not _is_desktop_platform():
		tab_idx = 0
	active_settings_tab = clampi(tab_idx, 0, 5)
	tab_gameplay.visible = (active_settings_tab == 0)
	tab_graphics.visible = (active_settings_tab == 1)
	tab_audio.visible = (active_settings_tab == 2)
	if tab_camera != null:
		tab_camera.visible = (active_settings_tab == 5)
	if _tab_gameplay_scroll != null:
		_tab_gameplay_scroll.visible = (active_settings_tab == 0)
		if active_settings_tab == 0: _tab_gameplay_scroll.scroll_vertical = 0
	if _tab_camera_scroll != null:
		_tab_camera_scroll.visible = (active_settings_tab == 5)
		if active_settings_tab == 5: _tab_camera_scroll.scroll_vertical = 0
	if _tab_graphics_scroll != null:
		_tab_graphics_scroll.visible = (active_settings_tab == 1)
		if active_settings_tab == 1: _tab_graphics_scroll.scroll_vertical = 0
	if _tab_audio_scroll != null:
		_tab_audio_scroll.visible = (active_settings_tab == 2)
		if active_settings_tab == 2: _tab_audio_scroll.scroll_vertical = 0
	tab_gamepad.visible = (active_settings_tab == 3)
	if tab_controls != null:
		tab_controls.visible = (active_settings_tab == 4)
	var act_bg := RixofUI.COL_ASPHALT_HOVER
	var act_h := RixofUI.COL_ASPHALT_HOVER
	var idle_bg := RixofUI.COL_ASPHALT
	var idle_h := RixofUI.COL_ASPHALT_HOVER
	var tab_pairs := [
		[btn_tab_gameplay, 0],
		[btn_tab_camera, 5],
		[btn_tab_graphics, 1],
		[btn_tab_audio, 2],
		[btn_tab_gamepad, 3],
		[btn_tab_controls, 4],
	]
	for tp in tab_pairs:
		var tb: Button = tp[0]
		var ti: int = tp[1]
		if tb != null:
			var is_sel := (active_settings_tab == ti)
			_style_button(tb, act_bg if is_sel else idle_bg, act_h if is_sel else idle_h, 2)
			RixofUI.set_left_indicator(tb, is_sel, RixofUI.COL_ACCENT, 3.0)
	# Slightly translucent settings backdrop when previewing Camera/Graphics live in-game!
	if settings_panel != null and app_state == AppState.SETTINGS and return_state in [AppState.PLAYING, AppState.PAUSED]:
		var bg_a: float = 0.78 if active_settings_tab in [1, 5] else 0.92
		_style_panel(settings_panel, RixofUI.graphite(bg_a), Color.TRANSPARENT, 2, 24, 20, 0)

func _ensure_vehicle_refuel_ui() -> void:
	if _veh_refuel_box != null or vehicle_panel == null:
		return
	var vb := vehicle_panel.get_node_or_null("VBox") as VBoxContainer
	if vb == null:
		return
	var sep := HSeparator.new()
	vb.add_child(sep)
	_veh_refuel_box = VBoxContainer.new()
	_veh_refuel_box.name = "RefuelBox"
	_veh_refuel_box.add_theme_constant_override("separation", 6)
	vb.add_child(_veh_refuel_box)

	_veh_fuel_lbl = Label.new()
	_veh_fuel_lbl.text = "FUEL: 100%"
	_veh_fuel_lbl.add_theme_font_size_override("font_size", 12)
	_veh_fuel_lbl.add_theme_color_override("font_color", Color(0.88, 0.92, 0.98))
	_veh_refuel_box.add_child(_veh_fuel_lbl)

	_veh_fuel_bar = ProgressBar.new()
	_veh_fuel_bar.custom_minimum_size = Vector2(0, 10)
	_veh_fuel_bar.min_value = 0.0
	_veh_fuel_bar.max_value = 100.0
	_veh_fuel_bar.value = 100.0
	_veh_fuel_bar.show_percentage = false
	var fbg := StyleBoxFlat.new()
	fbg.bg_color = Color(0.13, 0.16, 0.22, 0.96)
	fbg.set_corner_radius_all(5)
	var ffill := StyleBoxFlat.new()
	ffill.bg_color = Color(0.92, 0.40, 0.12, 0.98)
	ffill.set_corner_radius_all(5)
	_veh_fuel_bar.add_theme_stylebox_override("background", fbg)
	_veh_fuel_bar.add_theme_stylebox_override("fill", ffill)
	_veh_refuel_box.add_child(_veh_fuel_bar)

	var r_hb := HBoxContainer.new()
	r_hb.add_theme_constant_override("separation", 6)
	_veh_refuel_box.add_child(r_hb)
	for pair in [[0.25, "+25%"], [0.50, "+50%"], [1.00, "100%"]]:
		var amt: float = float(pair[0])
		var lbl: String = str(pair[1])
		var b := Button.new()
		b.name = "BtnRefuel_" + lbl.replace("%", "").replace("+", "")
		b.text = lbl
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.custom_minimum_size = Vector2(0, 32)
		b.add_theme_font_size_override("font_size", 12)
		if amt >= 0.99:
			_style_button(b, Color(0.92, 0.40, 0.12, 0.96), Color(1.0, 0.49, 0.19, 1.0), 6, 6, 3)
		else:
			_style_button(b, Color(0.16, 0.19, 0.25, 0.95), Color(0.23, 0.28, 0.36, 1.0), 6, 6, 3)
		b.pressed.connect(func():
			_refuel_active_vehicle(amt)
		)
		r_hb.add_child(b)

func _refuel_active_vehicle(amount_frac: float) -> void:
	if sim_node == null or not sim_node.has_engine():
		return
	sim_node.refuel_vehicle(amount_frac)
	var td := sim_node.get_telemetry_dict()
	var pct := int(round(float(td.get("fuel_level", 1.0)) * 100.0))
	_show_hud_toast(("ЗАПРАВЛЕНО: %d%%" if language_code == "ru" else "REFUELED: %d%%") % pct, 2.0)
	_refresh_vehicle_panel()

func _ensure_tyres_panel() -> void:
	if tyres_panel != null or hud_root == null:
		return
	tyres_panel = PanelContainer.new()
	tyres_panel.name = "TyresPanel"
	tyres_panel.visible = false
	tyres_panel.anchor_left = 1.0
	tyres_panel.anchor_right = 1.0
	tyres_panel.anchor_top = 0.0
	tyres_panel.anchor_bottom = 0.0
	tyres_panel.offset_left = -316.0
	tyres_panel.offset_right = -14.0
	tyres_panel.offset_top = 66.0
	tyres_panel.offset_bottom = 350.0
	_style_panel(tyres_panel, Color(0.07, 0.09, 0.13, 0.94), Color(0.24, 0.30, 0.38, 0.72), 12, 12, 10, 1)
	hud_root.add_child(tyres_panel)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 8)
	tyres_panel.add_child(vb)

	var hdr_hb := HBoxContainer.new()
	vb.add_child(hdr_hb)
	tyres_psi_lbl = Label.new()
	tyres_psi_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tyres_psi_lbl.text = "TYRES  •  34 PSI"
	tyres_psi_lbl.add_theme_font_size_override("font_size", 14)
	tyres_psi_lbl.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0))
	hdr_hb.add_child(tyres_psi_lbl)

	var btn_x := Button.new()
	btn_x.text = "X"
	btn_x.custom_minimum_size = Vector2(32, 28)
	_style_button(btn_x, Color(0.16, 0.19, 0.25, 0.95), Color(0.23, 0.28, 0.36, 1.0), 6, 4, 2)
	btn_x.pressed.connect(func(): tyres_panel.visible = false)
	hdr_hb.add_child(btn_x)

	tyres_psi_slider = HSlider.new()
	tyres_psi_slider.min_value = 10.0
	tyres_psi_slider.max_value = 100.0
	tyres_psi_slider.step = 1.0
	tyres_psi_slider.value = 34.0
	tyres_psi_slider.value_changed.connect(func(v: float):
		sim_node.set_tyre_pressure(v)
		_refresh_tyres_panel()
	)
	vb.add_child(tyres_psi_slider)

	var p_hb := HBoxContainer.new()
	p_hb.add_theme_constant_override("separation", 6)
	vb.add_child(p_hb)
	for pr in [[18.0, "18 PSI"], [34.0, "34 PSI"], [55.0, "55 PSI"], [80.0, "80 PSI"]]:
		var pv: float = float(pr[0])
		var pb := Button.new()
		pb.text = str(pr[1])
		pb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		pb.custom_minimum_size = Vector2(0, 28)
		pb.add_theme_font_size_override("font_size", 11)
		_style_button(pb, Color(0.16, 0.19, 0.25, 0.95), Color(0.23, 0.28, 0.36, 1.0), 6, 4, 2)
		pb.pressed.connect(func():
			sim_node.set_tyre_pressure(pv)
			_refresh_tyres_panel()
		)
		p_hb.add_child(pb)

	tyres_scroll = ScrollContainer.new()
	tyres_scroll.name = "TyresScroll"
	tyres_scroll.custom_minimum_size = Vector2(0, 128)
	tyres_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	tyres_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	vb.add_child(tyres_scroll)

	tyres_wheels_box = VBoxContainer.new()
	tyres_wheels_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tyres_wheels_box.mouse_filter = Control.MOUSE_FILTER_PASS
	tyres_wheels_box.add_theme_constant_override("separation", 5)
	tyres_scroll.add_child(tyres_wheels_box)

	var btn_rep := Button.new()
	btn_rep.name = "BtnRepairTyres"
	btn_rep.text = "ПОЧИНИТЬ ШИНЫ" if language_code == "ru" else "REPAIR ALL TYRES"
	btn_rep.custom_minimum_size = Vector2(0, 36)
	btn_rep.add_theme_font_size_override("font_size", 12)
	_style_button(btn_rep, Color(0.92, 0.40, 0.12, 0.96), Color(1.0, 0.49, 0.19, 1.0), 7, 8, 4)
	btn_rep.pressed.connect(func():
		sim_node.repair_tyres()
		_show_hud_toast("ШИНЫ ВОССТАНОВЛЕНЫ" if language_code == "ru" else "TYRES REPAIRED", 1.8)
		_refresh_tyres_panel()
	)
	vb.add_child(btn_rep)

func _refresh_tyres_panel() -> void:
	_ensure_tyres_panel()
	if tyres_panel == null or sim_node == null:
		return
	var cur_psi: float = sim_node.get_tyre_pressure()
	var bar_v := cur_psi * 0.0689476
	tyres_psi_lbl.text = ("%s  •  %d PSI (%.1f BAR)" % ["ШИНЫ" if language_code == "ru" else "TYRES", int(round(cur_psi)), bar_v])
	if absf(tyres_psi_slider.value - cur_psi) > 0.5:
		tyres_psi_slider.set_value_no_signal(cur_psi)
	var btn_rep := tyres_panel.find_child("BtnRepairTyres", true, false) as Button
	if btn_rep != null:
		btn_rep.text = "ПОЧИНИТЬ ШИНЫ" if language_code == "ru" else "REPAIR ALL TYRES"
	var ws: Array = sim_node.get_wheel_states()
	# Rebuild row widgets ONLY when wheel count changes (NEVER queue_free buttons every 8 frames, which kills clicks mid-press!)
	if _tyre_row_widgets.size() != ws.size():
		_tyre_row_widgets.clear()
		for c in tyres_wheels_box.get_children():
			c.queue_free()
		for idx in range(ws.size()):
			var row_card := PanelContainer.new()
			row_card.mouse_filter = Control.MOUSE_FILTER_PASS
			_style_panel(row_card, Color(0.11, 0.14, 0.19, 0.90), Color(0.22, 0.27, 0.34, 0.55), 7, 8, 5, 1)
			var row := HBoxContainer.new()
			row.mouse_filter = Control.MOUSE_FILTER_PASS
			row.add_theme_constant_override("separation", 6)
			row_card.add_child(row)
			var l := Label.new()
			l.mouse_filter = Control.MOUSE_FILTER_IGNORE
			l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			l.add_theme_font_size_override("font_size", 11)
			row.add_child(l)
			var pb := Button.new()
			pb.mouse_filter = Control.MOUSE_FILTER_PASS
			pb.custom_minimum_size = Vector2(96, 26)
			pb.add_theme_font_size_override("font_size", 11)
			var cap_slot := idx
			pb.pressed.connect(func():
				if _ui_scroll_accum > 12.0 or sim_node == null:
					return
				var cur_ws: Array = sim_node.get_wheel_states()
				if cap_slot < 0 or cap_slot >= cur_ws.size():
					return
				var wdict: Dictionary = cur_ws[cap_slot]
				var wid: int = int(wdict.get("index", cap_slot))
				var is_flat: bool = bool(wdict.get("punctured", false))
				var ok: bool = sim_node.shred_wheel(wid) if is_flat else sim_node.puncture_wheel(wid)
				if ok:
					vehicle_audio.play_tyre_puncture()
					_refresh_tyres_panel()
			)
			row.add_child(pb)
			tyres_wheels_box.add_child(row_card)
			_tyre_row_widgets.append({"card": row_card, "label": l, "btn": pb, "sig": ""})

	for idx in range(ws.size()):
		var w: Dictionary = ws[idx]
		var wi: int = int(w.get("index", idx))
		var wlbl: String = str(w.get("label", "W%d" % (wi + 1)))
		var wpsi: int = int(round(float(w.get("pressure", cur_psi))))
		var wflat: bool = bool(w.get("punctured", false))
		var wshred: bool = bool(w.get("shredded", false))
		var sig := "%s|%d|%d|%d|%s" % [wlbl, wpsi, 1 if wflat else 0, 1 if wshred else 0, language_code]
		var wd: Dictionary = _tyre_row_widgets[idx]
		if str(wd.get("sig", "")) == sig:
			continue
		wd["sig"] = sig
		var l: Label = wd["label"]
		var pb: Button = wd["btn"]
		if wshred:
			l.text = "%s  •  %s" % [wlbl, "ГОЛЫЙ ДИСК" if language_code == "ru" else "BARE RIM"]
			l.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
		elif wflat:
			l.text = "%s  •  %s" % [wlbl, "СПУЩЕНО (0 PSI)" if language_code == "ru" else "FLAT (0 PSI)"]
			l.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
		else:
			l.text = "%s  •  %d PSI" % [wlbl, wpsi]
			l.add_theme_color_override("font_color", Color(0.88, 0.92, 0.98))
		pb.disabled = wshred
		if wshred:
			pb.text = "РАЗОРВАНО" if language_code == "ru" else "BLOWN"
			_style_button(pb, Color(0.12, 0.14, 0.18, 0.80), Color(0.12, 0.14, 0.18, 0.80), 6, 6, 2)
		elif wflat:
			pb.text = "СОРВАТЬ" if language_code == "ru" else "SHRED"
			_style_button(pb, Color(0.26, 0.18, 0.14, 0.95), Color(0.36, 0.24, 0.16, 1.0), 6, 6, 2)
		else:
			pb.text = "ПРОКОЛОТЬ" if language_code == "ru" else "PUNCTURE"
			_style_button(pb, Color(0.16, 0.19, 0.25, 0.95), Color(0.23, 0.28, 0.36, 1.0), 6, 6, 2)

func _get_dummy_state_by_id(did: int) -> Dictionary:
	for st in _dummy_cached_states:
		if int(st.get("id", -1)) == did:
			return st
	return {}

func _find_first_dummy_for_active() -> int:
	if sim_node == null:
		return -1
	var ai: int = sim_node.get_active_vehicle_index()
	for st in _dummy_cached_states:
		if int(st.get("actor_idx", -1)) == ai:
			return int(st.get("id", -1))
	return -1

func _is_vehicle_dummy_stay_in_cabin(actor_idx: int) -> bool:
	return bool(_vehicle_dummy_stay_in_cabin.get(actor_idx, true))

func _toggle_vehicle_dummy_stay_in_cabin() -> void:
	if sim_node == null:
		return
	var ai: int = sim_node.get_active_vehicle_index()
	var next_stay := not _is_vehicle_dummy_stay_in_cabin(ai)
	_vehicle_dummy_stay_in_cabin[ai] = next_stay
	sim_node.set_vehicle_dummies_stay_in_cabin(ai, next_stay)
	_update_all_dummy_visuals()
	if dummies_panel != null and dummies_panel.visible:
		_refresh_dummies_panel()
	if language_code == "ru":
		_show_hud_toast("ПРИ ДТП: ОСТАЁТСЯ В САЛОНЕ" if next_stay else "ПРИ ДТП: ВЫЛЕТАЕТ ИЗ АВТО", 1.8)
	else:
		_show_hud_toast("ON CRASH: STAY IN CABIN" if next_stay else "ON CRASH: EJECT FROM CAR", 1.8)

func _enter_dummy_camera() -> void:
	if sim_node == null:
		return
	if is_walking:
		exit_walk_mode()
	if camera_mode == View.FREE:
		_exit_freecam()
	var ai: int = sim_node.get_active_vehicle_index()
	var did := _selected_dummy_id
	if _get_dummy_state_by_id(did).is_empty() or int(_get_dummy_state_by_id(did).get("actor_idx", -1)) != ai:
		did = _find_first_dummy_for_active()
	if did < 0:
		did = sim_node.spawn_dummy(ai, 0, _is_vehicle_dummy_stay_in_cabin(ai))
		_update_all_dummy_visuals()
	if did < 0:
		return
	_dummy_cam_id = did
	_selected_dummy_id = did
	camera_mode = View.DUMMY
	cam_orbit_yaw = 0.0
	cam_orbit_pitch = 0.0
	_update_all_dummy_visuals()
	_refresh_settings_labels()
	if dummies_panel != null and dummies_panel.visible:
		_refresh_dummies_panel()

func _cycle_dummy_camera_target() -> void:
	if sim_node == null:
		return
	var ai: int = sim_node.get_active_vehicle_index()
	var ids: Array[int] = []
	for st in _dummy_cached_states:
		if int(st.get("actor_idx", -1)) == ai:
			ids.append(int(st.get("id", -1)))
	if ids.is_empty():
		return
	var pos_i := ids.find(_dummy_cam_id)
	_dummy_cam_id = ids[(pos_i + 1) % ids.size()]
	_selected_dummy_id = _dummy_cam_id
	camera_mode = View.DUMMY
	cam_orbit_yaw = 0.0
	cam_orbit_pitch = 0.0
	_update_all_dummy_visuals()
	_refresh_settings_labels()
	if dummies_panel != null and dummies_panel.visible:
		_refresh_dummies_panel()

func _apply_selected_dummy_offset_from_sliders() -> void:
	if _dummy_ui_syncing or sim_node == null or _selected_dummy_id < 0:
		return
	var off := Vector3(_dummy_sl_x.value, _dummy_sl_y.value, _dummy_sl_z.value)
	sim_node.set_dummy_seat_offset(_selected_dummy_id, off)
	_update_all_dummy_visuals()
	if _dummy_off_lbl != null:
		_dummy_off_lbl.text = ("ПОЗИЦИЯ: X %.2f  Y %.2f  Z %.2f" if language_code == "ru" else "OFFSET: X %.2f  Y %.2f  Z %.2f") % [off.x, off.y, off.z]

func _ensure_dummies_panel() -> void:
	if dummies_panel != null or hud_root == null:
		return
	dummies_panel = PanelContainer.new()
	dummies_panel.name = "DummiesPanel"
	dummies_panel.visible = false
	dummies_panel.anchor_left = 1.0
	dummies_panel.anchor_right = 1.0
	dummies_panel.anchor_top = 0.0
	dummies_panel.anchor_bottom = 0.0
	dummies_panel.offset_left = -332.0
	dummies_panel.offset_right = -14.0
	dummies_panel.offset_top = 66.0
	dummies_panel.offset_bottom = 532.0
	_style_panel(dummies_panel, Color(0.07, 0.09, 0.13, 0.94), Color(0.24, 0.30, 0.38, 0.72), 12, 12, 10, 1)
	hud_root.add_child(dummies_panel)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 7)
	dummies_panel.add_child(vb)

	var hdr := HBoxContainer.new()
	var ttl := Label.new()
	ttl.name = "LblTitle"
	ttl.text = "МАНЕКЕНЫ" if language_code == "ru" else "CRASH DUMMIES"
	ttl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ttl.add_theme_font_size_override("font_size", 14)
	ttl.add_theme_color_override("font_color", Color(0.96, 0.78, 0.18))
	hdr.add_child(ttl)
	var btn_x := Button.new()
	btn_x.text = "X"
	btn_x.custom_minimum_size = Vector2(30, 28)
	_style_button(btn_x, Color(0.16, 0.19, 0.25, 0.95), Color(0.26, 0.31, 0.40, 1.0), 6, 4, 2)
	btn_x.pressed.connect(func(): dummies_panel.visible = false)
	hdr.add_child(btn_x)
	vb.add_child(hdr)

	_dummy_info_lbl = Label.new()
	_dummy_info_lbl.add_theme_font_size_override("font_size", 11)
	_dummy_info_lbl.add_theme_color_override("font_color", Color(0.68, 0.75, 0.84))
	vb.add_child(_dummy_info_lbl)

	# Crash behavior mode toggle (Stay in cabin vs Eject with solid car collision)
	_dummy_mode_btn = Button.new()
	_dummy_mode_btn.name = "BtnCrashMode"
	_dummy_mode_btn.custom_minimum_size = Vector2(0, 34)
	_dummy_mode_btn.add_theme_font_size_override("font_size", 12)
	_dummy_mode_btn.pressed.connect(func(): _toggle_vehicle_dummy_stay_in_cabin())
	vb.add_child(_dummy_mode_btn)

	# Dummy Head-Cam row
	var cam_row := HBoxContainer.new()
	cam_row.add_theme_constant_override("separation", 6)
	_dummy_cam_btn = Button.new()
	_dummy_cam_btn.name = "BtnDummyCam"
	_dummy_cam_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_dummy_cam_btn.custom_minimum_size = Vector2(0, 34)
	_dummy_cam_btn.add_theme_font_size_override("font_size", 12)
	_dummy_cam_btn.pressed.connect(func():
		if camera_mode == View.DUMMY:
			camera_mode = View.ORBIT
			_update_all_dummy_visuals()
			_refresh_settings_labels()
			_refresh_dummies_panel()
		else:
			_enter_dummy_camera()
	)
	cam_row.add_child(_dummy_cam_btn)

	_dummy_next_btn = Button.new()
	_dummy_next_btn.name = "BtnDummyNext"
	_dummy_next_btn.custom_minimum_size = Vector2(68, 34)
	_dummy_next_btn.add_theme_font_size_override("font_size", 11)
	_style_button(_dummy_next_btn, Color(0.16, 0.19, 0.25, 0.95), Color(0.24, 0.30, 0.38, 1.0), 7, 6, 4)
	_dummy_next_btn.pressed.connect(func(): _cycle_dummy_camera_target())
	cam_row.add_child(_dummy_next_btn)
	vb.add_child(cam_row)

	# Scrollable seat buttons + manual position sliders
	var sc := ScrollContainer.new()
	sc.name = "DummiesScroll"
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	vb.add_child(sc)

	var inner := VBoxContainer.new()
	inner.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	inner.add_theme_constant_override("separation", 6)
	sc.add_child(inner)

	_dummy_seat_box = VBoxContainer.new()
	_dummy_seat_box.add_theme_constant_override("separation", 5)
	inner.add_child(_dummy_seat_box)

	# Manual 3-axis seat offset sliders (for any custom mod, crane, pickup bed, roof!)
	_dummy_off_lbl = Label.new()
	_dummy_off_lbl.add_theme_font_size_override("font_size", 11)
	_dummy_off_lbl.add_theme_color_override("font_color", Color(0.76, 0.82, 0.90))
	inner.add_child(_dummy_off_lbl)

	var make_off_row := func(lbl_txt: String, min_v: float, max_v: float) -> HSlider:
		var r := HBoxContainer.new()
		r.add_theme_constant_override("separation", 6)
		var l := Label.new()
		l.text = lbl_txt
		l.custom_minimum_size = Vector2(54, 0)
		l.add_theme_font_size_override("font_size", 11)
		l.add_theme_color_override("font_color", Color(0.78, 0.84, 0.92))
		r.add_child(l)
		var sl := HSlider.new()
		sl.min_value = min_v
		sl.max_value = max_v
		sl.step = 0.04
		sl.value = 0.0
		sl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		sl.value_changed.connect(func(_v: float): _apply_selected_dummy_offset_from_sliders())
		r.add_child(sl)
		inner.add_child(r)
		return sl

	_dummy_sl_z = make_off_row.call("Z (Впер)", -1.6, 1.6)
	_dummy_sl_x = make_off_row.call("X (Бок)", -1.4, 1.4)
	_dummy_sl_y = make_off_row.call("Y (Выс)", -0.8, 1.6)

	var act_row := HBoxContainer.new()
	act_row.add_theme_constant_override("separation", 6)
	var btn_reseat := Button.new()
	btn_reseat.name = "BtnReseatDummies"
	btn_reseat.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_reseat.custom_minimum_size = Vector2(0, 32)
	btn_reseat.add_theme_font_size_override("font_size", 11)
	_style_button(btn_reseat, Color(0.16, 0.22, 0.30, 0.95), Color(0.24, 0.32, 0.44, 1.0), 7, 6, 4)
	btn_reseat.pressed.connect(func():
		if sim_node == null: return
		var ai: int = sim_node.get_active_vehicle_index()
		if _selected_dummy_id >= 0:
			sim_node.set_dummy_seat_offset(_selected_dummy_id, Vector3.ZERO)
		sim_node.reset_dummies_for(ai)
		_update_all_dummy_visuals()
		_refresh_dummies_panel()
	)
	act_row.add_child(btn_reseat)

	var btn_clear := Button.new()
	btn_clear.name = "BtnClearDummies"
	btn_clear.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_clear.custom_minimum_size = Vector2(0, 32)
	btn_clear.add_theme_font_size_override("font_size", 11)
	_style_button(btn_clear, Color(0.32, 0.14, 0.14, 0.95), Color(0.46, 0.18, 0.18, 1.0), 7, 6, 4)
	btn_clear.pressed.connect(func():
		if sim_node == null: return
		var ai: int = sim_node.get_active_vehicle_index()
		sim_node.clear_dummies_for(ai)
		_selected_dummy_id = -1
		_dummy_cam_id = -1
		_update_all_dummy_visuals()
		_refresh_dummies_panel()
	)
	act_row.add_child(btn_clear)
	vb.add_child(act_row)

func _refresh_dummies_panel() -> void:
	_ensure_dummies_panel()
	if dummies_panel == null or sim_node == null:
		return
	var is_ru := (language_code == "ru")
	var ai: int = sim_node.get_active_vehicle_index()
	var seats: Array = sim_node.get_vehicle_seats_for(ai)
	_dummy_cached_states = sim_node.get_dummy_states()

	var ttl := dummies_panel.find_child("LblTitle", true, false) as Label
	if ttl != null:
		ttl.text = "МАНЕКЕНЫ" if is_ru else "CRASH DUMMIES"

	var is_single := (seats.size() == 1 and bool(seats[0].get("is_single_seat", false)))
	var active_for_car: Dictionary = {} # slot -> state dict
	var active_ids_for_car: Array[int] = []
	for st in _dummy_cached_states:
		if int(st.get("actor_idx", -1)) == ai:
			var sl_i: int = int(st.get("seat_slot", 0))
			active_for_car[sl_i] = st
			active_ids_for_car.append(int(st.get("id", -1)))

	if _dummy_info_lbl != null:
		if is_single:
			_dummy_info_lbl.text = ("1 место (спецтехника) • Активно: %d" if is_ru else "1-seat cab (special) • Active: %d") % active_ids_for_car.size()
		else:
			_dummy_info_lbl.text = ("Мест в салоне: %d • Активно: %d" if is_ru else "Cabin seats: %d • Active: %d") % [seats.size(), active_ids_for_car.size()]

	var stay_in := _is_vehicle_dummy_stay_in_cabin(ai)
	if _dummy_mode_btn != null:
		_dummy_mode_btn.text = ("ПРИ ДТП: В САЛОНЕ" if stay_in else "ПРИ ДТП: ВЫЛЕТАЕТ") if is_ru else ("ON CRASH: STAY IN CABIN" if stay_in else "ON CRASH: EJECT")
		if stay_in:
			_style_button(_dummy_mode_btn, Color(0.14, 0.34, 0.22, 0.96), Color(0.18, 0.44, 0.28, 1.0), 8, 8, 4)
		else:
			_style_button(_dummy_mode_btn, Color(0.42, 0.20, 0.12, 0.96), Color(0.56, 0.26, 0.14, 1.0), 8, 8, 4)

	if _dummy_cam_btn != null:
		var in_dcam := (camera_mode == View.DUMMY)
		_dummy_cam_btn.text = ("ВЫЙТИ ИЗ КАМ. МАНЕКЕНА" if in_dcam else "КАМЕРА ОТ МАНЕКЕНА") if is_ru else ("EXIT DUMMY CAM" if in_dcam else "DUMMY HEAD CAM")
		if in_dcam:
			_style_button(_dummy_cam_btn, Color(0.90, 0.46, 0.12, 0.98), Color(1.0, 0.56, 0.18, 1.0), 8, 8, 4)
		else:
			_style_button(_dummy_cam_btn, Color(0.16, 0.24, 0.34, 0.96), Color(0.24, 0.36, 0.48, 1.0), 8, 8, 4)
	if _dummy_next_btn != null:
		_dummy_next_btn.text = "СЛЕД." if is_ru else "NEXT"
		_dummy_next_btn.disabled = (active_ids_for_car.size() < 2)

	for ch in _dummy_seat_box.get_children():
		ch.queue_free()

	var seat_label_ru := {
		"Driver": "Водитель",
		"Passenger": "Пассажир",
		"Rear Left": "Задний левый",
		"Rear Right": "Задний правый",
		"Custom": "Своё место",
	}
	for s in seats:
		var slot_i: int = int(s.get("slot", 0))
		var raw_lbl: String = str(s.get("label", "Driver"))
		var disp_lbl: String = seat_label_ru.get(raw_lbl, raw_lbl) if is_ru else raw_lbl
		var is_present := active_for_car.has(slot_i)
		var b := Button.new()
		b.custom_minimum_size = Vector2(0, 32)
		b.add_theme_font_size_override("font_size", 12)
		b.text = ("✓ " + disp_lbl + (" (Убрать)" if is_ru else " (Remove)")) if is_present else ("+ " + disp_lbl)
		if is_present:
			_style_button(b, Color(0.28, 0.24, 0.10, 0.96), Color(0.38, 0.32, 0.14, 1.0), 7, 8, 4)
		else:
			_style_button(b, Color(0.13, 0.16, 0.21, 0.94), Color(0.20, 0.26, 0.34, 1.0), 7, 8, 4)
		var cap_slot := slot_i
		b.pressed.connect(func():
			if sim_node == null: return
			var cur_ai: int = sim_node.get_active_vehicle_index()
			var existing_id := -1
			for st2 in sim_node.get_dummy_states():
				if int(st2.get("actor_idx", -1)) == cur_ai and int(st2.get("seat_slot", -1)) == cap_slot:
					existing_id = int(st2.get("id", -1))
					break
			if existing_id >= 0:
				sim_node.remove_dummy(existing_id)
				if _selected_dummy_id == existing_id:
					_selected_dummy_id = -1
			else:
				var new_id: int = sim_node.spawn_dummy(cur_ai, cap_slot, _is_vehicle_dummy_stay_in_cabin(cur_ai))
				if new_id >= 0:
					_selected_dummy_id = new_id
			_update_all_dummy_visuals()
			_refresh_dummies_panel()
		)
		_dummy_seat_box.add_child(b)

	# Always allow spawning a custom/manual dummy (for roof/hood/bed or any weird mod!)
	var btn_cust := Button.new()
	btn_cust.custom_minimum_size = Vector2(0, 30)
	btn_cust.add_theme_font_size_override("font_size", 11)
	btn_cust.text = "+ Посадить вручную (крыша / мод)" if is_ru else "+ Spawn Custom Dummy (Roof / Mod)"
	_style_button(btn_cust, Color(0.12, 0.18, 0.24, 0.92), Color(0.18, 0.26, 0.34, 1.0), 7, 8, 4)
	btn_cust.pressed.connect(func():
		if sim_node == null: return
		var cur_ai: int = sim_node.get_active_vehicle_index()
		var new_id: int = sim_node.spawn_dummy(cur_ai, 4, _is_vehicle_dummy_stay_in_cabin(cur_ai))
		if new_id >= 0:
			_selected_dummy_id = new_id
		_update_all_dummy_visuals()
		_refresh_dummies_panel()
	)
	_dummy_seat_box.add_child(btn_cust)

	# Sync manual offset sliders to selected dummy
	if _selected_dummy_id < 0 or _get_dummy_state_by_id(_selected_dummy_id).is_empty() or int(_get_dummy_state_by_id(_selected_dummy_id).get("actor_idx", -1)) != ai:
		_selected_dummy_id = active_ids_for_car[0] if not active_ids_for_car.is_empty() else -1
	var sel_st := _get_dummy_state_by_id(_selected_dummy_id)
	var has_sel := not sel_st.is_empty()
	_dummy_ui_syncing = true
	var off: Vector3 = sel_st.get("manual_offset", Vector3.ZERO) if has_sel else Vector3.ZERO
	if _dummy_sl_x != null: _dummy_sl_x.editable = has_sel; _dummy_sl_x.value = off.x
	if _dummy_sl_y != null: _dummy_sl_y.editable = has_sel; _dummy_sl_y.value = off.y
	if _dummy_sl_z != null: _dummy_sl_z.editable = has_sel; _dummy_sl_z.value = off.z
	_dummy_ui_syncing = false
	if _dummy_off_lbl != null:
		if has_sel:
			_dummy_off_lbl.text = ("ПОЗИЦИЯ: X %.2f  Y %.2f  Z %.2f" if is_ru else "OFFSET: X %.2f  Y %.2f  Z %.2f") % [off.x, off.y, off.z]
		else:
			_dummy_off_lbl.text = "Добавьте манекена для подгонки позиции" if is_ru else "Spawn a dummy to adjust seat position"

	var btn_rs := dummies_panel.find_child("BtnReseatDummies", true, false) as Button
	if btn_rs != null: btn_rs.text = "ПОСАДИТЬ / СБРОС" if is_ru else "RE-SEAT / RESET"
	var btn_cl := dummies_panel.find_child("BtnClearDummies", true, false) as Button
	if btn_cl != null: btn_cl.text = "УБРАТЬ ВСЕХ" if is_ru else "CLEAR ALL"

func _refresh_vehicle_panel() -> void:
	_ensure_vehicle_refuel_ui()
	if not sim_node.has_engine():
		if _veh_refuel_box != null:
			_veh_refuel_box.visible = false
		lbl_power_status.text = "TRAILER  •  NO ENGINE"
		lbl_power_status.add_theme_color_override("font_color", Color(0.68, 0.74, 0.82))
		btn_power_toggle.text = "N/A"
		btn_power_toggle.disabled = true
		_style_button(btn_power_toggle, Color(0.12, 0.14, 0.18, 0.75), Color(0.12, 0.14, 0.18, 0.75), 6, 8, 4)
		lbl_engine_status.text = "ENGINE: NONE (TOWED)"
		lbl_engine_status.add_theme_color_override("font_color", Color(0.54, 0.60, 0.68))
		btn_engine_toggle.text = "N/A"
		btn_engine_toggle.disabled = true
		_style_button(btn_engine_toggle, Color(0.12, 0.14, 0.18, 0.75), Color(0.12, 0.14, 0.18, 0.75), 6, 8, 4)
		return
	btn_power_toggle.disabled = false
	var has_pwr: bool = sim_node.has_ignition_contact()
	var eng_on: bool = sim_node.is_engine_running()
	var cranking: bool = sim_node.is_starter_active() or vehicle_audio.is_starter_cranking()

	lbl_power_status.text = "POWER: ON" if has_pwr else "POWER: OFF"
	lbl_power_status.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0) if has_pwr else Color(0.58, 0.64, 0.72))
	btn_power_toggle.text = "TURN OFF" if has_pwr else "TURN ON"
	_style_button(btn_power_toggle, Color(0.20, 0.24, 0.30, 0.96) if has_pwr else Color(0.92, 0.40, 0.12, 0.96), Color(0.28, 0.33, 0.41, 1.0) if has_pwr else Color(1.0, 0.49, 0.19, 1.0), 6, 8, 4)

	if not has_pwr:
		lbl_engine_status.text = "ENGINE: NO POWER"
		lbl_engine_status.add_theme_color_override("font_color", Color(0.58, 0.64, 0.72))
		btn_engine_toggle.text = "NO POWER"
		btn_engine_toggle.disabled = true
		_style_button(btn_engine_toggle, Color(0.12, 0.14, 0.18, 0.75), Color(0.12, 0.14, 0.18, 0.75), 6, 8, 4)
	elif cranking and not eng_on:
		lbl_engine_status.text = "ENGINE: CRANKING..."
		lbl_engine_status.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
		btn_engine_toggle.text = "CRANKING..."
		btn_engine_toggle.disabled = true
		_style_button(btn_engine_toggle, Color(0.22, 0.26, 0.33, 0.92), Color(0.22, 0.26, 0.33, 0.92), 6, 8, 4)
	elif eng_on:
		lbl_engine_status.text = "ENGINE: RUNNING"
		lbl_engine_status.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
		btn_engine_toggle.text = "STOP ENGINE"
		btn_engine_toggle.disabled = false
		_style_button(btn_engine_toggle, Color(0.18, 0.22, 0.28, 0.95), Color(0.26, 0.31, 0.39, 1.0), 6, 8, 4)
	else:
		lbl_engine_status.text = "ENGINE: OFF"
		lbl_engine_status.add_theme_color_override("font_color", Color(0.84, 0.88, 0.94))
		btn_engine_toggle.text = "START ENGINE"
		btn_engine_toggle.disabled = false
		_style_button(btn_engine_toggle, Color(0.92, 0.40, 0.12, 0.96), Color(1.0, 0.49, 0.19, 1.0), 6, 8, 4)
	if _veh_refuel_box != null:
		_veh_refuel_box.visible = true
		var td := sim_node.get_telemetry_dict()
		var fpct := clampf(float(td.get("fuel_level", 1.0)) * 100.0, 0.0, 100.0)
		var station_tag := ("  •  АЗС" if language_code == "ru" else "  •  GAS STATION") if _at_gas_station else ""
		_veh_fuel_lbl.text = ("%s: %d%%%s" % ["ТОПЛИВО / ЗАПРАВИТЬ" if language_code == "ru" else "FUEL / REFUEL", int(round(fpct)), station_tag])
		_veh_fuel_lbl.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24) if (_at_gas_station or fpct < 18.0) else Color(0.88, 0.92, 0.98))
		_veh_fuel_bar.value = fpct
	if vehicle_panel != null:
		Loc.apply_tree(vehicle_panel)

func _refresh_signals_ui() -> void:
	var bm := sim_node.get_blinker_mode()
	var ph := sim_node.get_blinker_phase()
	var lst: Dictionary = sim_node.get_light_state_for(sim_node.get_active_vehicle_index())
	var hl_m := sim_node.get_headlight_mode()
	var has_fog := bool(lst.get("has_fog_lights", false))
	var has_bcn := bool(lst.get("has_beacons", false))
	var fog_on := has_fog and sim_node.get_fog_lights_on()
	var bcn_on := has_bcn and sim_node.get_beacons_on()
	var st_key := bm * 256 + (1 if ph else 0) + hl_m * 2 + (8 if fog_on else 0) + (16 if bcn_on else 0) + (32 if has_fog else 0) + (64 if has_bcn else 0)
	if st_key == _last_blinker_ui_state:
		return
	_last_blinker_ui_state = st_key

	var idle_bg := Color(0.14, 0.17, 0.22, 0.90)
	var idle_h := Color(0.24, 0.30, 0.38, 1.0)
	var low_on := Color(0.18, 0.62, 0.34, 0.96)
	var high_on := Color(0.16, 0.44, 0.86, 0.98)
	var amb_on := Color(0.92, 0.48, 0.08, 0.98)
	var amb_dim := Color(0.42, 0.24, 0.08, 0.92)
	var haz_on := Color(0.90, 0.22, 0.14, 0.98)
	var haz_dim := Color(0.44, 0.14, 0.12, 0.92)

	if bm != 0:
		_style_topbar_btn(signals_btn, ph, false)
	elif hl_m >= 1 or fog_on or bcn_on:
		_style_topbar_btn(signals_btn, true, false)
	else:
		_style_topbar_btn(signals_btn, false, false)

	btn_headlights.set_pressed_no_signal(hl_m > 0)
	btn_headlights.text = "HIGH" if hl_m >= 2 else ("LOW" if hl_m == 1 else "LIGHTS")
	_style_button(btn_headlights, high_on if hl_m >= 2 else (low_on if hl_m == 1 else idle_bg), idle_h, 6, 6, 3)
	if btn_fog_lights != null:
		btn_fog_lights.visible = has_fog
		_style_button(btn_fog_lights, amb_on if fog_on else idle_bg, idle_h, 6, 6, 3)
	if btn_beacons != null:
		btn_beacons.visible = has_bcn
		_style_button(btn_beacons, amb_on if bcn_on else idle_bg, idle_h, 6, 6, 3)
	if signals_dropdown != null:
		var extra_w := (64.0 if has_fog else 0.0) + (64.0 if has_bcn else 0.0)
		signals_dropdown.offset_left = -(260.0 + extra_w)
	_style_button(btn_sig_left, (amb_on if ph else amb_dim) if bm == 1 else idle_bg, amb_on if bm == 1 else idle_h, 6, 6, 3)
	_style_button(btn_sig_hazard, (haz_on if ph else haz_dim) if bm == 3 else idle_bg, haz_on if bm == 3 else idle_h, 6, 6, 3)
	_style_button(btn_sig_right, (amb_on if ph else amb_dim) if bm == 2 else idle_bg, amb_on if bm == 2 else idle_h, 6, 6, 3)

func _reset_active_vehicle() -> void:
	sim_node.reset_vehicle()
	smoothed_cam_target = sim_node.get_orbit_center()
	orbit_velocity = Vector3.ZERO
	if camera_mode == View.ORBIT:
		var fwd_r := sim_node.get_vehicle_direction()
		if Vector2(fwd_r.x, fwd_r.z).length_squared() > 0.04:
			orbit_heading = atan2(-fwd_r.x, -fwd_r.z)
		cam_orbit_yaw = 0.0
		_cam_manual_hold = 0.0
		_cam_reverse_active = false
	sim_node.set_blinker_mode(0)
	sim_node.set_gearbox_mode(gearbox_mode)
	is_reverse_engaged = false
	if not sim_node.has_engine() or not auto_start_engine:
		if sim_node.has_engine():
			sim_node.set_ignition_contact(false)
		vehicle_audio.stop_engine_audio()
	else:
		vehicle_audio.play_starter()
	_update_all_vehicle_visuals()
	_update_vehicle_lod_visibility()
	damage_diagram.set_damage_zones(sim_node.get_damage_zones())
	_last_puncture_events = 0
	_update_status_pill_display()
	if commands_panel.visible:
		_rebuild_commands_panel()
	if couplers_panel != null and couplers_panel.visible:
		_rebuild_couplers_panel()
	if dummies_panel != null and dummies_panel.visible:
		_refresh_dummies_panel()
	if vehicle_panel.visible:
		_refresh_vehicle_panel()
	_last_blinker_ui_state = -1
	if mp_client != null and mp_client.in_room:
		mp_client.notify_local_reset()
	_refresh_signals_ui()

func _toggle_radial_menu(show_menu: bool) -> void:
	radial_menu.visible = show_menu
	if show_menu:
		slowmo_dropdown.visible = false
		signals_dropdown.visible = false
		active_touches.clear()
		radial_menu.reset_to_root()
		_sync_radial_state()

func _on_radial_action(action_id: String) -> void:
	if action_id in ["drive_mode", "drive_range", "drive_wheels", "drive_axles"]:
		match action_id:
			"drive_mode": sim_node.toggle_transfer_mode()
			"drive_range": sim_node.toggle_transfer_range()
			_: sim_node.cycle_differentials(action_id == "drive_axles")
		radial_menu.set_drivetrain_state(sim_node.get_drivetrain_state())
		return
	if action_id in ["light_low", "light_high", "light_fog", "light_beacon", "light_hazard"]:
		match action_id:
			"light_low":
				sim_node.set_headlight_mode(0 if sim_node.get_headlight_mode() >= 1 else 1)
			"light_high":
				sim_node.set_headlight_mode(1 if sim_node.get_headlight_mode() >= 2 else 2)
			"light_fog":
				sim_node.toggle_fog_lights()
			"light_beacon":
				sim_node.toggle_beacons()
			"light_hazard":
				sim_node.toggle_blinker_mode(3)
		_update_all_vehicle_visuals()
		_update_road_headlights()
		_last_blinker_ui_state = -1
		_refresh_signals_ui()
		_sync_radial_state()
		return
	_toggle_radial_menu(false)
	match action_id:
		"respawn":
			_reset_active_vehicle()
		"configurator":
			if configurator_ui != null and configurator_ui.visible:
				close_configurator()
			else:
				open_configurator()
		"walk_mode":
			if is_walking:
				exit_walk_mode()
			else:
				enter_walk_mode()
		"dummies":
			slowmo_dropdown.visible = false
			signals_dropdown.visible = false
			commands_panel.visible = false
			vehicle_panel.visible = false
			if couplers_panel != null:
				couplers_panel.visible = false
			if tyres_panel != null:
				tyres_panel.visible = false
			_ensure_dummies_panel()
			if dummies_panel != null:
				dummies_panel.visible = not dummies_panel.visible
				if dummies_panel.visible:
					_refresh_dummies_panel()
		"vehicle_panel":
			slowmo_dropdown.visible = false
			signals_dropdown.visible = false
			commands_panel.visible = false
			if couplers_panel != null:
				couplers_panel.visible = false
			vehicle_panel.visible = not vehicle_panel.visible
			if vehicle_panel.visible:
				_refresh_vehicle_panel()
		"couplers":
			slowmo_dropdown.visible = false
			signals_dropdown.visible = false
			commands_panel.visible = false
			vehicle_panel.visible = false
			if couplers_panel != null:
				couplers_panel.visible = not couplers_panel.visible
				if couplers_panel.visible:
					_rebuild_couplers_panel()
				_update_couplers_panel_and_3d_markers(0.0)
		"garage":
			_pending_spawn_at_freecam = false
			return_state = AppState.PLAYING
			pending_vehicle_idx = selected_vehicle_idx
			pending_config_idx = selected_config_idx
			garage_showing_configs = false
			_rebuild_vehicle_grid()
			_refresh_selector_highlights()
			_set_app_state(AppState.VEHICLE_SELECT)
		"lift_car", "fc_lift_car":
			_enter_move_vehicle_mode()
		"free_cam":
			_enter_freecam()
		"photo_mode":
			if not is_walking:
				_enter_photo_mode()
		"fc_teleport_car":
			var tgt: Dictionary = _get_freecam_target()
			sim_node.teleport_active_vehicle(tgt["pos"], float(tgt["yaw"]), false)
			_update_all_vehicle_visuals()
			_show_hud_toast("VEHICLE MOVED TO CROSSHAIR")
		"fc_set_spawn":
			var tgt2: Dictionary = _get_freecam_target()
			sim_node.set_vehicle_spawn_point(tgt2["pos"], float(tgt2["yaw"]))
			_show_hud_toast("SPAWN POINT SAVED  •  CAR %d" % (sim_node.get_active_vehicle_index() + 1))
		"fc_spawn_here":
			var tgt3: Dictionary = _get_freecam_target()
			_pending_spawn_at_freecam = true
			_pending_spawn_pos = tgt3["pos"]
			_pending_spawn_yaw = float(tgt3["yaw"])
			return_state = AppState.PLAYING
			pending_vehicle_idx = selected_vehicle_idx
			pending_config_idx = selected_config_idx
			garage_showing_configs = false
			_rebuild_vehicle_grid()
			_refresh_selector_highlights()
			_set_app_state(AppState.VEHICLE_SELECT)
		"fc_switch_car":
			_switch_next_vehicle()
			_show_hud_toast("ACTIVE CAR %d/%d" % [sim_node.get_active_vehicle_index() + 1, sim_node.get_vehicle_count()])
		"lights":
			signals_btn.pressed.emit()
			if using_gamepad_hud: menu_nav.focus_first(signals_dropdown)
		"fc_slowmo":
			slowmo_btn.pressed.emit()
			if using_gamepad_hud: menu_nav.focus_first(slowmo_dropdown)
		"fc_return_car":
			_exit_freecam()
		"commands":
			slowmo_dropdown.visible = false
			signals_dropdown.visible = false
			vehicle_panel.visible = false
			if couplers_panel != null:
				couplers_panel.visible = false
			commands_panel.visible = not commands_panel.visible
			if commands_panel.visible:
				_rebuild_commands_panel()
		"switch_car":
			_switch_next_vehicle()
			if commands_panel.visible:
				_rebuild_commands_panel()
			if couplers_panel != null and couplers_panel.visible:
				_rebuild_couplers_panel()
		"disassemble":
			sim_node.disassemble_vehicle()
		"explode":
			var pos := sim_node.get_vehicle_position()
			sim_node.explode_vehicle()
			_spawn_explosion_fx(pos)
		"delete_car":
			_remove_active_vehicle()
			if commands_panel.visible:
				_rebuild_commands_panel()
			if couplers_panel != null and couplers_panel.visible:
				_rebuild_couplers_panel()
		"maps":
			return_state = AppState.PLAYING
			pending_terrain_idx = selected_terrain_idx
			_refresh_selector_highlights()
			_set_app_state(AppState.MAP_SELECT)
		"tow_ties":
			_trigger_tow_or_ties()
		"node_grab":
			node_grab_mode = not node_grab_mode
			if not node_grab_mode:
				_end_node_grab()
			_show_hud_toast("NODE GRABBER: ON (Drag car to pull)" if node_grab_mode else "NODE GRABBER: OFF")
		"cruise":
			sim_node.toggle_cruise_control()
			var cc: Dictionary = sim_node.get_cruise_control_state()
			if bool(cc.get("enabled", false)):
				_show_hud_toast("CRUISE CONTROL: %d km/h" % int(round(float(cc.get("target_kmh", 30.0)))))
			else:
				_show_hud_toast("CRUISE CONTROL: OFF")
		"tyre_psi":
			_ensure_tyres_panel()
			slowmo_dropdown.visible = false
			signals_dropdown.visible = false
			vehicle_panel.visible = false
			commands_panel.visible = false
			if couplers_panel != null:
				couplers_panel.visible = false
			tyres_panel.visible = not tyres_panel.visible
			if tyres_panel.visible:
				_refresh_tyres_panel()
		"pause_physics":
			_toggle_physics_freeze()
			_show_hud_toast(("ФИЗИКА НА ПАУЗЕ" if physics_frozen else "ФИЗИКА ПРОДОЛЖЕНА") if language_code == "ru" else ("PHYSICS PAUSED" if physics_frozen else "PHYSICS RESUMED"))
		"time_of_day":
			set_time_of_day((time_of_day + 1) % 3)
			_show_hud_toast("TIME OF DAY: %s" % _time_of_day_text())
		"live_repair":
			if live_repair_enabled:
				_live_repair_auto_timer = 1.6
				_show_hud_toast("LIVE REPAIRING IN PLACE...")
			else:
				_show_hud_toast("Enable LIVE REPAIR in Settings -> Gameplay")

# ----------------------------------------------------------------------------
# Free Camera + Precision Vehicle Lift / Place (RoR Backspace-style)
# ----------------------------------------------------------------------------
func _make_hold_pad(label_txt: String, min_sz: Vector2, font_sz: int = 13) -> PanelContainer:
	var pc := PanelContainer.new()
	pc.custom_minimum_size = min_sz
	pc.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_style_pad(pc, 12, Color(0.26, 0.30, 0.36, 0.55))
	var lbl := Label.new()
	lbl.text = label_txt
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lbl.add_theme_font_size_override("font_size", font_sz)
	lbl.add_theme_color_override("font_color", Color(0.92, 0.95, 0.99, 0.96))
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	pc.add_child(lbl)
	return pc

func _build_sandbox_overlays() -> void:
	var accent := Color(0.92, 0.40, 0.12, 0.96)
	var accent_h := Color(1.0, 0.49, 0.19, 1.0)
	var neutral := Color(0.14, 0.17, 0.22, 0.92)
	var neutral_h := Color(0.24, 0.30, 0.38, 1.0)

	# 1. BeamNG-style Status Feed & Toast Stack (left side directly under DamageDiagram — never overlaps top gauges!)
	_status_feed_box = VBoxContainer.new()
	_status_feed_box.name = "StatusFeedUnderDiagram"
	_status_feed_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_status_feed_box.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_status_feed_box.offset_left = 10.0
	_status_feed_box.offset_top = 266.0
	_status_feed_box.offset_right = 316.0
	_status_feed_box.offset_bottom = 520.0
	_status_feed_box.add_theme_constant_override("separation", 5)
	hud_root.add_child(_status_feed_box)

	hud_toast_panel = PanelContainer.new()
	hud_toast_panel.name = "HudToast"
	hud_toast_panel.visible = false
	hud_toast_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud_toast_panel.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	hud_toast_panel.custom_minimum_size = Vector2(180.0, 0.0)
	_style_panel(hud_toast_panel, Color(0.05, 0.07, 0.10, 0.80), Color(0.0, 0.0, 0.0, 0.0), 8, 12, 6, 0)
	hud_toast_label = Label.new()
	hud_toast_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	hud_toast_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	hud_toast_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hud_toast_label.custom_minimum_size = Vector2(220.0, 0.0)
	hud_toast_label.add_theme_font_size_override("font_size", 12)
	hud_toast_label.add_theme_color_override("font_color", Color(0.94, 0.96, 0.99, 0.96))
	hud_toast_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud_toast_panel.add_child(hud_toast_label)
	_status_feed_box.add_child(hud_toast_panel)

	# 2. Free Camera Overlay (Left analog fly joystick, center crosshair, Right UP/DOWN/SPEED/TO CAR)
	freecam_overlay = Control.new()
	freecam_overlay.name = "FreeCamOverlay"
	freecam_overlay.visible = false
	freecam_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	freecam_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	hud_root.add_child(freecam_overlay)

	# Subtle center crosshair reticle
	var cross_h := ColorRect.new()
	cross_h.color = Color(1.0, 1.0, 1.0, 0.70)
	cross_h.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cross_h.set_anchors_preset(Control.PRESET_CENTER)
	cross_h.offset_left = -8.0; cross_h.offset_right = 8.0
	cross_h.offset_top = -1.0; cross_h.offset_bottom = 1.0
	freecam_overlay.add_child(cross_h)
	var cross_v := ColorRect.new()
	cross_v.color = Color(1.0, 1.0, 1.0, 0.70)
	cross_v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cross_v.set_anchors_preset(Control.PRESET_CENTER)
	cross_v.offset_left = -1.0; cross_v.offset_right = 1.0
	cross_v.offset_top = -8.0; cross_v.offset_bottom = 8.0
	freecam_overlay.add_child(cross_v)

	fc_joystick = TOUCH_JOYSTICK_SCRIPT.new()
	fc_joystick.name = "FreeCamJoystick"
	fc_joystick.label_text = "FLY"
	fc_joystick.custom_minimum_size = Vector2(204, 204)
	fc_joystick.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	fc_joystick.offset_left = 14.0; fc_joystick.offset_right = 218.0
	fc_joystick.offset_top = -218.0; fc_joystick.offset_bottom = -14.0
	freecam_overlay.add_child(fc_joystick)

	var fc_right := VBoxContainer.new()
	fc_right.name = "FreeCamRightPad"
	fc_right.mouse_filter = Control.MOUSE_FILTER_IGNORE
	fc_right.add_theme_constant_override("separation", 7)
	fc_right.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	fc_right.grow_vertical = Control.GROW_DIRECTION_BEGIN
	fc_right.offset_left = -162.0; fc_right.offset_right = -14.0
	fc_right.offset_top = -384.0; fc_right.offset_bottom = -36.0
	freecam_overlay.add_child(fc_right)
	fc_right_pad = fc_right

	fc_btn_speed = Button.new()
	fc_btn_speed.text = "SPEED 3x"
	fc_btn_speed.custom_minimum_size = Vector2(148, 42)
	fc_btn_speed.add_theme_font_size_override("font_size", 14)
	_style_button(fc_btn_speed, neutral, neutral_h, 10, 10, 6)
	fc_btn_speed.pressed.connect(func():
		freecam_speed_idx = (freecam_speed_idx + 1) % FREECAM_SPEEDS.size()
		fc_btn_speed.text = "SPEED " + FREECAM_SPEED_LABELS[freecam_speed_idx]
	)
	fc_right.add_child(fc_btn_speed)

	fc_btn_photo = Button.new()
	fc_btn_photo.name = "BtnFreeCamPhoto"
	fc_btn_photo.text = "PHOTO"
	fc_btn_photo.custom_minimum_size = Vector2(148, 42)
	fc_btn_photo.add_theme_font_size_override("font_size", 14)
	_style_button(fc_btn_photo, Color(0.72, 0.48, 0.14, 0.94), Color(0.86, 0.58, 0.18, 1.0), 10, 10, 6)
	fc_btn_photo.pressed.connect(func(): _enter_photo_mode())
	fc_right.add_child(fc_btn_photo)

	fc_btn_tp_car = Button.new()
	fc_btn_tp_car.name = "BtnFreeCamTpCar"
	fc_btn_tp_car.text = "TP CAR"
	fc_btn_tp_car.custom_minimum_size = Vector2(148, 48)
	fc_btn_tp_car.add_theme_font_size_override("font_size", 14)
	_style_button(fc_btn_tp_car, neutral, neutral_h, 10, 10, 6)
	fc_btn_tp_car.pressed.connect(func():
		# Teleport active vehicle directly to current Free Cam position & look heading WITHOUT repairing damage!
		var fwd_v: Vector3 = -camera.global_transform.basis.z
		var cam_yaw: float = atan2(fwd_v.z, -fwd_v.x)
		var surf_y: float = float(sim_node.get_surface_height_at(freecam_pos.x, freecam_pos.z))
		var drop_y: float = maxf(freecam_pos.y - 0.85, surf_y)
		sim_node.teleport_active_vehicle(Vector3(freecam_pos.x, drop_y, freecam_pos.z), cam_yaw, false)
		_update_all_vehicle_visuals()
		_show_hud_toast("TP CAR  •  MOVED HERE (NO REPAIR)")
	)
	fc_right.add_child(fc_btn_tp_car)

	fc_btn_up = _make_hold_pad("UP", Vector2(148, 58), 15)
	fc_btn_down = _make_hold_pad("DOWN", Vector2(148, 58), 15)
	fc_right.add_child(fc_btn_up)
	fc_right.add_child(fc_btn_down)

	fc_btn_return = Button.new()
	fc_btn_return.text = "TO CAR"
	fc_btn_return.custom_minimum_size = Vector2(148, 46)
	fc_btn_return.add_theme_font_size_override("font_size", 14)
	_style_button(fc_btn_return, accent, accent_h, 10, 10, 6)
	fc_btn_return.pressed.connect(func(): _exit_freecam())
	fc_right.add_child(fc_btn_return)

	# 3. Precision Vehicle Lift / Place Overlay (RoR Backspace-style multi-touch!)
	move_car_overlay = Control.new()
	move_car_overlay.name = "MoveCarOverlay"
	move_car_overlay.visible = false
	move_car_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	move_car_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	hud_root.add_child(move_car_overlay)

	mv_action_bar = PanelContainer.new()
	mv_action_bar.name = "MoveActionBar"
	mv_action_bar.set_anchors_preset(Control.PRESET_CENTER_TOP)
	mv_action_bar.offset_left = -336.0; mv_action_bar.offset_right = 336.0
	mv_action_bar.offset_top = 60.0; mv_action_bar.offset_bottom = 122.0
	_style_panel(mv_action_bar, Color(0.07, 0.09, 0.13, 0.92), Color(0.24, 0.29, 0.36, 0.65), 12, 10, 7, 1)
	move_car_overlay.add_child(mv_action_bar)

	var mv_hb := HBoxContainer.new()
	mv_hb.add_theme_constant_override("separation", 8)
	mv_action_bar.add_child(mv_hb)

	var btn_mv_level := Button.new()
	btn_mv_level.text = "UPRIGHT"
	btn_mv_level.custom_minimum_size = Vector2(0, 48)
	btn_mv_level.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_mv_level.add_theme_font_size_override("font_size", 14)
	_style_button(btn_mv_level, neutral, neutral_h, 8, 10, 6)
	btn_mv_level.pressed.connect(func():
		sim_node.move_active_vehicle(Vector3.ZERO, 0.0, true)
		_update_all_vehicle_visuals()
		_show_hud_toast("VEHICLE UPRIGHTED (NO REPAIR)")
	)
	mv_hb.add_child(btn_mv_level)

	mv_btn_fine = Button.new()
	mv_btn_fine.text = "FAST"
	mv_btn_fine.custom_minimum_size = Vector2(0, 48)
	mv_btn_fine.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mv_btn_fine.add_theme_font_size_override("font_size", 14)
	_style_button(mv_btn_fine, neutral, neutral_h, 8, 10, 6)
	mv_btn_fine.pressed.connect(func():
		_move_car_fine_mode = not _move_car_fine_mode
		mv_btn_fine.text = "FINE" if _move_car_fine_mode else "FAST"
	)
	mv_hb.add_child(mv_btn_fine)

	var btn_mv_spawn := Button.new()
	btn_mv_spawn.text = "SET SPAWN"
	btn_mv_spawn.custom_minimum_size = Vector2(0, 48)
	btn_mv_spawn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_mv_spawn.add_theme_font_size_override("font_size", 14)
	_style_button(btn_mv_spawn, neutral, neutral_h, 8, 10, 6)
	btn_mv_spawn.pressed.connect(func():
		var p: Vector3 = sim_node.get_vehicle_position()
		var d: Vector3 = sim_node.get_vehicle_direction()
		var yaw: float = atan2(d.z, -d.x)
		sim_node.set_vehicle_spawn_point(p, yaw)
		_show_hud_toast("SPAWN POINT SAVED  •  CAR %d" % (sim_node.get_active_vehicle_index() + 1))
	)
	mv_hb.add_child(btn_mv_spawn)

	var btn_mv_drop := Button.new()
	btn_mv_drop.text = "DROP HERE"
	btn_mv_drop.custom_minimum_size = Vector2(0, 48)
	btn_mv_drop.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_mv_drop.add_theme_font_size_override("font_size", 14)
	_style_button(btn_mv_drop, accent, accent_h, 8, 12, 6)
	btn_mv_drop.pressed.connect(func(): _exit_move_vehicle_mode(false))
	mv_hb.add_child(btn_mv_drop)

	var btn_mv_cancel := Button.new()
	btn_mv_cancel.text = "CANCEL"
	btn_mv_cancel.custom_minimum_size = Vector2(0, 48)
	btn_mv_cancel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_mv_cancel.add_theme_font_size_override("font_size", 14)
	_style_button(btn_mv_cancel, Color(0.18, 0.14, 0.16, 0.92), Color(0.32, 0.20, 0.22, 0.98), 8, 10, 6)
	btn_mv_cancel.pressed.connect(func(): _exit_move_vehicle_mode(true))
	mv_hb.add_child(btn_mv_cancel)

	mv_joystick = TOUCH_JOYSTICK_SCRIPT.new()
	mv_joystick.name = "MoveCarJoystick"
	mv_joystick.label_text = "MOVE"
	mv_joystick.custom_minimum_size = Vector2(204, 204)
	mv_joystick.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	mv_joystick.offset_left = 14.0; mv_joystick.offset_right = 218.0
	mv_joystick.offset_top = -218.0; mv_joystick.offset_bottom = -14.0
	move_car_overlay.add_child(mv_joystick)

	var mv_grid := GridContainer.new()
	mv_grid.name = "MoveRightGrid"
	mv_grid.columns = 2
	mv_grid.mouse_filter = Control.MOUSE_FILTER_IGNORE
	mv_grid.add_theme_constant_override("h_separation", 12)
	mv_grid.add_theme_constant_override("v_separation", 12)
	mv_grid.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	mv_grid.offset_left = -254.0; mv_grid.offset_right = -14.0
	mv_grid.offset_top = -198.0; mv_grid.offset_bottom = -14.0
	move_car_overlay.add_child(mv_grid)
	mv_right_grid = mv_grid

	mv_btn_rot_l = _make_hold_pad("ROT L", Vector2(114, 86), 16)
	mv_btn_rot_r = _make_hold_pad("ROT R", Vector2(114, 86), 16)
	mv_btn_up = _make_hold_pad("UP +", Vector2(114, 86), 16)
	mv_btn_down = _make_hold_pad("DOWN -", Vector2(114, 86), 16)
	mv_grid.add_child(mv_btn_rot_l)
	mv_grid.add_child(mv_btn_rot_r)
	mv_grid.add_child(mv_btn_up)
	mv_grid.add_child(mv_btn_down)

	# 4. BeamNG-Style Floating Couplers Panel + Glowing 3D Lock Markers
	couplers_viz_root = Node3D.new()
	couplers_viz_root.name = "CouplersVizRoot"
	add_child(couplers_viz_root)

	couplers_panel = PanelContainer.new()
	couplers_panel.name = "CouplersPanel"
	couplers_panel.visible = false
	couplers_panel.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	couplers_panel.offset_left = -396.0
	couplers_panel.offset_right = 0.0
	couplers_panel.offset_top = 68.0
	couplers_panel.offset_bottom = 410.0
	_style_panel(couplers_panel, Color(0.07, 0.09, 0.13, 0.92), Color(0.24, 0.29, 0.36, 0.65), 12, 12, 10, 1)
	hud_root.add_child(couplers_panel)

	var cp_vbox := VBoxContainer.new()
	cp_vbox.add_theme_constant_override("separation", 10)
	couplers_panel.add_child(cp_vbox)

	var cp_hdr := HBoxContainer.new()
	cp_hdr.add_theme_constant_override("separation", 8)
	cp_vbox.add_child(cp_hdr)

	var cp_title := Label.new()
	cp_title.text = "COUPLERS"
	cp_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cp_title.add_theme_font_size_override("font_size", 16)
	cp_title.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0))
	cp_hdr.add_child(cp_title)

	var cp_close := Button.new()
	cp_close.text = "X"
	cp_close.custom_minimum_size = Vector2(42, 36)
	cp_close.add_theme_font_size_override("font_size", 15)
	_style_button(cp_close, neutral, neutral_h, 6, 6, 2)
	cp_close.pressed.connect(func():
		couplers_panel.visible = false
		_update_couplers_panel_and_3d_markers(0.0)
	)
	cp_hdr.add_child(cp_close)

	var cp_hint := Label.new()
	cp_hint.text = "Glowing markers show hitches & lock pins in 3D"
	cp_hint.add_theme_font_size_override("font_size", 11)
	cp_hint.add_theme_color_override("font_color", Color(0.62, 0.69, 0.78))
	cp_vbox.add_child(cp_hint)

	var cp_scroll := ScrollContainer.new()
	cp_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	cp_scroll.custom_minimum_size = Vector2(0, 175)
	cp_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	cp_vbox.add_child(cp_scroll)
	couplers_scroll = cp_scroll

	couplers_list = VBoxContainer.new()
	couplers_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	couplers_list.add_theme_constant_override("separation", 6)
	cp_scroll.add_child(couplers_list)

	var cp_bulk := HBoxContainer.new()
	cp_bulk.add_theme_constant_override("separation", 8)
	cp_vbox.add_child(cp_bulk)

	var btn_cpl_arm_all := Button.new()
	btn_cpl_arm_all.text = "LOCK / ARM ALL"
	btn_cpl_arm_all.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_cpl_arm_all.custom_minimum_size = Vector2(0, 32)
	btn_cpl_arm_all.add_theme_font_size_override("font_size", 11)
	_style_button(btn_cpl_arm_all, accent, accent_h, 7, 8, 4)
	btn_cpl_arm_all.pressed.connect(func():
		sim_node.arm_or_lock_all_couplers()
		_rebuild_couplers_panel()
		_update_couplers_panel_and_3d_markers(0.0)
		_show_hud_toast("COUPLERS ARMED / LOCKED")
	)
	cp_bulk.add_child(btn_cpl_arm_all)

	var btn_cpl_unlock_all := Button.new()
	btn_cpl_unlock_all.text = "UNLOCK ALL"
	btn_cpl_unlock_all.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_cpl_unlock_all.custom_minimum_size = Vector2(0, 32)
	btn_cpl_unlock_all.add_theme_font_size_override("font_size", 11)
	_style_button(btn_cpl_unlock_all, neutral, neutral_h, 7, 8, 4)
	btn_cpl_unlock_all.pressed.connect(func():
		sim_node.unlock_all_couplers()
		_rebuild_couplers_panel()
		_update_couplers_panel_and_3d_markers(0.0)
		_show_hud_toast("COUPLERS UNLOCKED")
	)
	cp_bulk.add_child(btn_cpl_unlock_all)

	# 5. Build 19: BeamNG-style Vehicle Configurator Drawer
	configurator_ui = CONFIGURATOR_UI_SCRIPT.new()
	configurator_ui.config_selected.connect(func(c_idx: int):
		if _replace_active_vehicle(selected_vehicle_idx, c_idx):
			open_configurator()
	)
	configurator_ui.open_garage_requested.connect(func():
		_on_radial_action("garage")
	)
	configurator_ui.paint_changed.connect(func(rgba: Array, finish_idx: int):
		var ai: int = sim_node.get_active_vehicle_index()
		if ai >= 0 and ai < vehicle_slots.size():
			var cust: Dictionary = vehicle_slots[ai].get("custom", {}).duplicate(true)
			cust["paint"] = rgba
			cust["finish"] = finish_idx
			apply_vehicle_custom_for(ai, cust)
			if mp_client != null and mp_client.in_room:
				mp_client.send_vehicle_custom(cust)
	)
	configurator_ui.parts_changed.connect(func(hidden_parts: Array):
		var ai: int = sim_node.get_active_vehicle_index()
		if ai >= 0 and ai < vehicle_slots.size():
			var cust: Dictionary = vehicle_slots[ai].get("custom", {}).duplicate(true)
			cust["hidden_parts"] = hidden_parts
			apply_vehicle_custom_for(ai, cust)
			if mp_client != null and mp_client.in_room:
				mp_client.send_vehicle_custom(cust)
	)
	configurator_ui.tuning_changed.connect(func(pwr: float, grip: float, susp: float, ride_h: float, psi: float):
		sim_node.set_vehicle_tuning(pwr, grip, susp, ride_h)
		sim_node.set_tyre_pressure(psi)
	)
	configurator_ui.drivetrain_action.connect(func(act: String):
		match act:
			"drive_mode": sim_node.toggle_transfer_mode()
			"drive_range": sim_node.toggle_transfer_range()
			"drive_wheels": sim_node.cycle_differentials(false)
			"drive_axles": sim_node.cycle_differentials(true)
		configurator_ui.refresh_drivetrain(sim_node.get_drivetrain_state())
		radial_menu.set_drivetrain_state(sim_node.get_drivetrain_state())
	)
	hud_root.add_child(configurator_ui)

	# 6. Build 19: BeamNG-style Walk Mode Overlay + Floating 3D Door/Hood/Trunk Handle Buttons
	walk_overlay = Control.new()
	walk_overlay.name = "WalkOverlay"
	walk_overlay.visible = false
	walk_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	walk_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud_root.add_child(walk_overlay)

	walk_handles_layer = Control.new()
	walk_handles_layer.name = "WalkHandlesLayer"
	walk_handles_layer.set_anchors_preset(Control.PRESET_FULL_RECT)
	walk_handles_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	# Parented directly under hud_root so interactive 3D door triggers work BOTH in Walk Mode AND First-Person (COCKPIT / DUMMY)!
	hud_root.add_child(walk_handles_layer)

	_walk_handle_buttons.clear()
	for hi in range(12):
		var hbtn := Button.new()
		hbtn.name = "WalkHandle_%d" % hi
		hbtn.visible = false
		hbtn.text = ""
		hbtn.focus_mode = Control.FOCUS_NONE
		hbtn.custom_minimum_size = Vector2(38, 38)
		var dot := Panel.new()
		dot.name = "Dot"
		dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
		dot.set_anchors_preset(Control.PRESET_CENTER)
		dot.offset_left = -6.0; dot.offset_right = 6.0
		dot.offset_top = -6.0; dot.offset_bottom = 6.0
		hbtn.add_child(dot)
		_style_walk_trigger(hbtn, false)
		hbtn.set_meta("styled_open", false)
		var cap_btn := hbtn
		hbtn.pressed.connect(func():
			var a_i: int = int(cap_btn.get_meta("actor_idx", -1))
			var pid: String = str(cap_btn.get_meta("part_id", ""))
			if a_i >= 0 and not pid.is_empty():
				if sim_node.toggle_interactive_part(a_i, pid):
					var pmask: int = sim_node.get_panel_open_mask_for(a_i)
					if a_i < vehicle_slots.size():
						var cust: Dictionary = vehicle_slots[a_i].get("custom", {}).duplicate(true)
						cust["panel_mask"] = pmask
						vehicle_slots[a_i]["custom"] = cust
						if mp_client != null and mp_client.in_room and a_i == sim_node.get_active_vehicle_index():
							mp_client.send_vehicle_custom(cust)
		)
		walk_handles_layer.add_child(hbtn)
		_walk_handle_buttons.append(hbtn)

	walk_joystick = TOUCH_JOYSTICK_SCRIPT.new()
	walk_joystick.name = "WalkJoystick"
	walk_joystick.label_text = "WALK"
	walk_joystick.custom_minimum_size = Vector2(204, 204)
	walk_joystick.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	walk_joystick.offset_left = 16.0; walk_joystick.offset_right = 220.0
	walk_joystick.offset_top = -220.0; walk_joystick.offset_bottom = -16.0
	walk_overlay.add_child(walk_joystick)

	walk_right_pad = VBoxContainer.new()
	walk_right_pad.name = "WalkRightPad"
	walk_right_pad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	walk_right_pad.add_theme_constant_override("separation", 10)
	walk_right_pad.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	walk_right_pad.offset_left = -138.0; walk_right_pad.offset_right = -16.0
	walk_right_pad.offset_top = -196.0; walk_right_pad.offset_bottom = -16.0
	walk_overlay.add_child(walk_right_pad)

	walk_btn_sprint = Button.new()
	walk_btn_sprint.name = "WalkSprintBtn"
	walk_btn_sprint.text = "SPRINT"
	walk_btn_sprint.focus_mode = Control.FOCUS_NONE
	walk_btn_sprint.custom_minimum_size = Vector2(122, 48)
	walk_btn_sprint.add_theme_font_size_override("font_size", 14)
	_style_button(walk_btn_sprint, neutral, neutral_h, 10, 10, 6)
	walk_btn_sprint.pressed.connect(func():
		walk_sprint = not walk_sprint
		_style_button(walk_btn_sprint, accent if walk_sprint else neutral, accent_h if walk_sprint else neutral_h, 10, 10, 6)
	)
	walk_right_pad.add_child(walk_btn_sprint)

	walk_btn_jump = _make_hold_pad("JUMP", Vector2(122, 92), 16)
	walk_right_pad.add_child(walk_btn_jump)

	walk_btn_enter = Button.new()
	walk_btn_enter.name = "WalkEnterCarBtn"
	walk_btn_enter.text = "ENTER CAR (F)"
	walk_btn_enter.focus_mode = Control.FOCUS_NONE
	walk_btn_enter.custom_minimum_size = Vector2(180, 48)
	walk_btn_enter.add_theme_font_size_override("font_size", 14)
	walk_btn_enter.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	walk_btn_enter.offset_left = -96.0; walk_btn_enter.offset_right = 96.0
	walk_btn_enter.offset_top = -66.0; walk_btn_enter.offset_bottom = -18.0
	_style_button(walk_btn_enter, accent, accent_h, 10, 14, 8)
	walk_btn_enter.pressed.connect(func(): exit_walk_mode())
	walk_overlay.add_child(walk_btn_enter)

func _ensure_coupler_marker(idx: int) -> Dictionary:
	while _coupler_marker_pool.size() <= idx:
		var root_m := Node3D.new()
		root_m.visible = false
		couplers_viz_root.add_child(root_m)

		# Inner bright glowing core sphere (visible through body panels like BeamNG couplers!)
		var core_mi := MeshInstance3D.new()
		var core_sm := SphereMesh.new()
		core_sm.radius = 0.13
		core_sm.height = 0.26
		core_sm.radial_segments = 16
		core_sm.rings = 10
		core_mi.mesh = core_sm
		core_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var core_mat := StandardMaterial3D.new()
		core_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		core_mat.no_depth_test = true
		core_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		core_mat.render_priority = 14
		core_mi.material_override = core_mat
		root_m.add_child(core_mi)

		# Outer pulsing additive halo sphere
		var halo_mi := MeshInstance3D.new()
		var halo_sm := SphereMesh.new()
		halo_sm.radius = 0.26
		halo_sm.height = 0.52
		halo_sm.radial_segments = 16
		halo_sm.rings = 10
		halo_mi.mesh = halo_sm
		halo_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var halo_mat := StandardMaterial3D.new()
		halo_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		halo_mat.no_depth_test = true
		halo_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		halo_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		halo_mat.render_priority = 13
		halo_mi.material_override = halo_mat
		root_m.add_child(halo_mi)

		_coupler_marker_pool.append({
			"root": root_m,
			"core": core_mi,
			"core_mat": core_mat,
			"halo": halo_mi,
			"halo_mat": halo_mat,
		})
	return _coupler_marker_pool[idx]

func _ensure_coupler_link(idx: int) -> Dictionary:
	while _coupler_link_pool.size() <= idx:
		var mi := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = Vector3(0.08, 0.08, 1.0)
		mi.mesh = bm
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.no_depth_test = true
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		mat.render_priority = 12
		mat.albedo_color = Color(1.0, 0.48, 0.12, 0.86)
		mi.material_override = mat
		mi.visible = false
		couplers_viz_root.add_child(mi)
		_coupler_link_pool.append({"node": mi, "mat": mat})
	return _coupler_link_pool[idx]

func _rebuild_couplers_panel() -> void:
	if couplers_list == null:
		return
	for c in couplers_list.get_children():
		c.queue_free()
	coupler_row_widgets.clear()

	var infos: Array = sim_node.get_coupler_infos()
	if infos.is_empty():
		var empty_lbl := Label.new()
		empty_lbl.text = "No hitches / couplers on current vehicles"
		empty_lbl.add_theme_font_size_override("font_size", 12)
		empty_lbl.add_theme_color_override("font_color", Color(0.62, 0.68, 0.76))
		couplers_list.add_child(empty_lbl)
		return

	# Show active vehicle couplers first, followed by other vehicles (so you can chain 2 trailers directly!)
	var ordered: Array = []
	for info in infos:
		if bool(info.get("is_active_actor", false)):
			ordered.append(info)
	for info in infos:
		if not bool(info.get("is_active_actor", false)):
			ordered.append(info)

	for info in ordered:
		var a_idx: int = int(info.get("actor_idx", 0))
		var c_idx: int = int(info.get("coupler_idx", 0))
		var is_act: bool = bool(info.get("is_active_actor", false))
		var lbl_txt: String = str(info.get("label", "Coupler"))
		var veh_name: String = str(info.get("actor_name", "Vehicle"))
		var st: String = str(info.get("state", "open"))

		var row_panel := PanelContainer.new()
		row_panel.mouse_filter = Control.MOUSE_FILTER_PASS
		_style_panel(row_panel, Color(0.11, 0.14, 0.19, 0.90), Color(0.22, 0.28, 0.36, 0.65), 8, 9, 7, 1)

		var hb := HBoxContainer.new()
		hb.mouse_filter = Control.MOUSE_FILTER_PASS
		hb.add_theme_constant_override("separation", 8)
		row_panel.add_child(hb)

		var vb := VBoxContainer.new()
		vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
		vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		vb.add_theme_constant_override("separation", 2)
		hb.add_child(vb)

		var title_l := Label.new()
		title_l.text = lbl_txt if is_act else ("%s  •  %s" % [lbl_txt, veh_name])
		title_l.mouse_filter = Control.MOUSE_FILTER_IGNORE
		title_l.add_theme_font_size_override("font_size", 12)
		title_l.add_theme_color_override("font_color", Color(0.95, 0.97, 1.0) if is_act else Color(0.80, 0.85, 0.92))
		title_l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		vb.add_child(title_l)

		var sub_l := Label.new()
		sub_l.mouse_filter = Control.MOUSE_FILTER_IGNORE
		sub_l.add_theme_font_size_override("font_size", 10)
		sub_l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		vb.add_child(sub_l)

		var act_btn := Button.new()
		act_btn.custom_minimum_size = Vector2(78, 30)
		act_btn.mouse_filter = Control.MOUSE_FILTER_PASS
		act_btn.add_theme_font_size_override("font_size", 11)
		act_btn.pressed.connect(func():
			if _ui_scroll_accum >= 14.0:
				return
			sim_node.toggle_coupler(a_idx, c_idx)
			_rebuild_couplers_panel()
			_update_couplers_panel_and_3d_markers(0.0)
			if radial_menu.visible:
				_sync_radial_state()
		)
		hb.add_child(act_btn)

		if bool(info.get("has_landing_legs", false)):
			var legs_btn := Button.new()
			legs_btn.custom_minimum_size = Vector2(72, 30)
			legs_btn.mouse_filter = Control.MOUSE_FILTER_PASS
			legs_btn.add_theme_font_size_override("font_size", 11)
			var ext_now: bool = bool(info.get("legs_extended", false))
			legs_btn.text = ("ОПОРЫ ▲" if ext_now else "ОПОРЫ ▼") if language_code == "ru" else ("LEGS UP" if ext_now else "LEGS DN")
			if ext_now:
				_style_button(legs_btn, Color(0.92, 0.40, 0.12, 0.96), Color(1.0, 0.49, 0.19, 1.0), 6, 6, 3)
			else:
				_style_button(legs_btn, Color(0.16, 0.19, 0.25, 0.95), Color(0.23, 0.28, 0.36, 1.0), 6, 6, 3)
			legs_btn.pressed.connect(func():
				if _ui_scroll_accum >= 14.0:
					return
				sim_node.toggle_trailer_legs(a_idx)
				_rebuild_couplers_panel()
			)
			hb.add_child(legs_btn)

		couplers_list.add_child(row_panel)
		var rec := {"actor_idx": a_idx, "coupler_idx": c_idx, "sub": sub_l, "btn": act_btn, "last_state": ""}
		_apply_coupler_row_state(rec, info)
		coupler_row_widgets.append(rec)

func _apply_coupler_row_state(rec: Dictionary, info: Dictionary) -> void:
	var st: String = str(info.get("state", "open"))
	var sub_l: Label = rec["sub"]
	var btn: Button = rec["btn"]
	var ndist: float = float(info.get("nearest_dist", -1.0))
	# Strictly unified Rixof graphite + orange accent palette
	var orange_txt := Color(0.98, 0.56, 0.24)
	var bright_txt := Color(0.90, 0.93, 0.98)
	var muted_txt := Color(0.68, 0.74, 0.82)
	var accent_bg := Color(0.92, 0.40, 0.12, 0.96)
	var accent_h := Color(1.0, 0.49, 0.19, 1.0)
	var active_slate_bg := Color(0.24, 0.30, 0.39, 0.98)
	var active_slate_h := Color(0.30, 0.37, 0.47, 1.0)
	var slate_bg := Color(0.16, 0.19, 0.25, 0.95)
	var slate_h := Color(0.23, 0.28, 0.36, 1.0)
	if st == "locked":
		var tgt_name: String = str(info.get("locked_name", "Trailer"))
		sub_l.text = "LOCKED  ->  %s" % tgt_name
		sub_l.add_theme_color_override("font_color", orange_txt)
		btn.text = "UNLOCK"
		if rec["last_state"] != st:
			_style_button(btn, active_slate_bg, active_slate_h, 6, 8, 3)
	elif st == "armed":
		sub_l.text = ("ARMED  •  %.1fm to lock" % ndist) if ndist >= 0.0 else "ARMED  •  Waiting for hitch"
		sub_l.add_theme_color_override("font_color", orange_txt)
		btn.text = "DISARM"
		if rec["last_state"] != st:
			_style_button(btn, active_slate_bg, active_slate_h, 6, 8, 3)
	elif st == "ready":
		var nname: String = str(info.get("nearest_name", "Target"))
		sub_l.text = "IN RANGE (%.1fm)  •  %s" % [ndist, nname]
		sub_l.add_theme_color_override("font_color", bright_txt)
		btn.text = "LOCK"
		if rec["last_state"] != st:
			_style_button(btn, accent_bg, accent_h, 6, 8, 3)
	else:
		sub_l.text = ("UNLOCKED  •  Nearest %.1fm" % ndist) if ndist >= 0.0 else "UNLOCKED  •  Open hitch"
		sub_l.add_theme_color_override("font_color", muted_txt)
		btn.text = "ARM LOCK"
		if rec["last_state"] != st:
			_style_button(btn, slate_bg, slate_h, 6, 8, 3)
	rec["last_state"] = st

func _update_couplers_panel_and_3d_markers(delta: float) -> void:
	if couplers_viz_root == null:
		return
	_coupler_pulse_t += maxf(0.0, delta)
	var panel_open: bool = (app_state == AppState.PLAYING) and (couplers_panel != null and couplers_panel.visible)
	if not panel_open:
		for m in _coupler_marker_pool:
			(m["root"] as Node3D).visible = false
		for l in _coupler_link_pool:
			(l["node"] as MeshInstance3D).visible = false
		return

	var infos: Array = sim_node.get_coupler_infos()

	# Detect structure or state changes to keep CouplersPanel live without churning widgets
	var sig := ""
	for info in infos:
		sig += "%d:%d|" % [int(info.get("actor_idx", -1)), int(info.get("coupler_idx", -1))]
	if sig != _coupler_last_sig:
		_coupler_last_sig = sig
		_rebuild_couplers_panel()
	else:
		for rec in coupler_row_widgets:
			var ai: int = int(rec["actor_idx"])
			var ci: int = int(rec["coupler_idx"])
			for info in infos:
				if int(info.get("actor_idx", -1)) == ai and int(info.get("coupler_idx", -1)) == ci:
					_apply_coupler_row_state(rec, info)
					break

	if infos.is_empty():
		for m in _coupler_marker_pool:
			(m["root"] as Node3D).visible = false
		for l in _coupler_link_pool:
			(l["node"] as MeshInstance3D).visible = false
		return

	var pulse := 0.5 + 0.5 * sin(_coupler_pulse_t * 5.2)
	var m_idx := 0
	var l_idx := 0
	for info in infos:
		var pos: Vector3 = info.get("pos", Vector3.ZERO)
		var st: String = str(info.get("state", "open"))
		var is_act: bool = bool(info.get("is_active_actor", false))

		# Distinct unambiguous state colors:
		# UNLOCKED / OPEN = Bright Cyan | READY = Golden Yellow | ARMED = Vivid Orange | LOCKED = Vivid Emerald Green
		var core_col := Color(0.24, 0.80, 0.98, 0.94) if is_act else Color(0.42, 0.78, 0.94, 0.85)
		var halo_col := Color(0.16, 0.72, 0.98, 0.44) if is_act else Color(0.24, 0.68, 0.92, 0.30)
		var scale_mul := (0.94 if is_act else 0.84) + 0.14 * pulse
		if st == "locked":
			core_col = Color(0.18, 0.92, 0.46, 0.98)
			halo_col = Color(0.12, 0.84, 0.38, 0.58)
			scale_mul = 0.98 + 0.14 * pulse
		elif st == "armed":
			core_col = Color(1.0, 0.52, 0.12, 0.98)
			halo_col = Color(1.0, 0.44, 0.08, 0.62)
			scale_mul = 1.06 + 0.24 * pulse
		elif st == "ready":
			core_col = Color(1.0, 0.84, 0.18, 0.98)
			halo_col = Color(1.0, 0.76, 0.10, 0.64)
			scale_mul = 1.12 + 0.26 * pulse

		var mk := _ensure_coupler_marker(m_idx)
		m_idx += 1
		var rnode: Node3D = mk["root"]
		rnode.visible = true
		rnode.global_position = pos
		(mk["core"] as MeshInstance3D).scale = Vector3.ONE * (0.90 + 0.12 * pulse)
		(mk["halo"] as MeshInstance3D).scale = Vector3.ONE * scale_mul
		(mk["core_mat"] as StandardMaterial3D).albedo_color = core_col
		(mk["halo_mat"] as StandardMaterial3D).albedo_color = halo_col

		# Draw vivid emerald connector beam between locked pairs (once per pair)
		if st == "locked" and int(info.get("actor_idx", 0)) < int(info.get("locked_actor", -1)):
			var p2: Vector3 = info.get("locked_pos", pos)
			var dist := pos.distance_to(p2)
			var lk := _ensure_coupler_link(l_idx)
			l_idx += 1
			var lnode: MeshInstance3D = lk["node"]
			(lk["mat"] as StandardMaterial3D).albedo_color = Color(0.18, 0.92, 0.46, 0.88)
			if dist > 0.02:
				lnode.visible = true
				lnode.global_position = (pos + p2) * 0.5
				var up_ref := Vector3.UP if absf((p2 - pos).normalized().dot(Vector3.UP)) < 0.95 else Vector3.RIGHT
				lnode.look_at(p2, up_ref)
				lnode.scale = Vector3(1.0, 1.0, dist)
			else:
				lnode.visible = false

	for k in range(m_idx, _coupler_marker_pool.size()):
		(_coupler_marker_pool[k]["root"] as Node3D).visible = false
	for k in range(l_idx, _coupler_link_pool.size()):
		(_coupler_link_pool[k]["node"] as MeshInstance3D).visible = false

func _show_hud_toast(msg: String, duration: float = 2.6) -> void:
	if hud_toast_panel == null or hud_toast_label == null:
		return
	var tr_msg := Loc.tr_text(msg)
	# Stack previous live status notification below (BeamNG-style feed under damage diagram)
	if hud_toast_panel.visible and _hud_toast_timer > 0.25 and hud_toast_label.text != tr_msg and _status_feed_box != null:
		var ep := PanelContainer.new()
		ep.mouse_filter = Control.MOUSE_FILTER_IGNORE
		ep.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		_style_panel(ep, Color(0.05, 0.07, 0.10, 0.68), Color(0.0, 0.0, 0.0, 0.0), 8, 12, 5, 0)
		var el := Label.new()
		el.text = hud_toast_label.text
		el.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
		el.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		el.custom_minimum_size = Vector2(220.0, 0.0)
		el.add_theme_font_size_override("font_size", 12)
		el.add_theme_color_override("font_color", Color(0.82, 0.86, 0.92, 0.88))
		el.mouse_filter = Control.MOUSE_FILTER_IGNORE
		ep.add_child(el)
		_status_feed_box.add_child(ep)
		_status_feed_box.move_child(ep, mini(1, _status_feed_box.get_child_count() - 1))
		_status_feed_extras.push_front({"panel": ep, "timer": minf(_hud_toast_timer, 3.0)})
		while _status_feed_extras.size() > 3:
			var old_e: Dictionary = _status_feed_extras.pop_back()
			var old_p: Control = old_e.get("panel", null)
			if is_instance_valid(old_p):
				old_p.queue_free()
	hud_toast_label.text = tr_msg
	hud_toast_panel.visible = true
	_hud_toast_timer = duration

func _enter_freecam() -> void:
	var start_pos: Vector3 = camera.global_position
	var start_fwd: Vector3 = -camera.global_transform.basis.z
	if is_walking:
		is_walking = false
		walk_sprint = false
		_walk_jump_queued = false
		if walk_joystick != null:
			walk_joystick.release()
		if walk_overlay != null:
			walk_overlay.visible = false
		for it in radial_menu.driving_items:
			if str(it.get("id", "")) == "walk_mode":
				it["label"] = "WALK / EXIT"
		if mp_client != null and mp_client.in_room:
			mp_client.send_walk_state(false, walk_pos, walk_yaw, Vector3.ZERO, true, true)
	if move_vehicle_mode:
		_exit_move_vehicle_mode(false)
	close_configurator()
	_toggle_radial_menu(false)
	for panel_to_hide in [vehicle_panel, commands_panel, couplers_panel, dummies_panel, slowmo_dropdown, signals_dropdown, _gas_prompt_panel]:
		if panel_to_hide != null and is_instance_valid(panel_to_hide):
			panel_to_hide.visible = false
	for hb in _walk_handle_buttons:
		if is_instance_valid(hb):
			hb.visible = false
	active_touches.clear()
	_joystick_touch_id = -999
	if fc_joystick != null:
		fc_joystick.release()
	freecam_pos = start_pos
	freecam_yaw = atan2(-start_fwd.x, -start_fwd.z)
	freecam_pitch = clampf(asin(clampf(start_fwd.y, -0.99, 0.99)), -1.45, 1.45)
	camera_mode = View.FREE
	# Stop throttle/steer while flying Free Cam
	sim_node.set_throttle(0.0)
	sim_node.set_brake(0.0)
	sim_node.set_steering(0.0)
	_update_touch_controls_visibility()
	_refresh_settings_labels()
	_show_hud_toast("FREE CAM  •  Radial Menu: Move / Spawn / Set Spawn")

func _exit_freecam() -> void:
	active_touches.clear()
	_joystick_touch_id = -999
	if fc_joystick != null:
		fc_joystick.release()
	camera_mode = View.ORBIT
	cam_orbit_yaw = 0.0
	cam_orbit_pitch = 0.22
	_update_touch_controls_visibility()
	_update_gas_station_proximity()
	_refresh_settings_labels()

func _get_freecam_target() -> Dictionary:
	var fwd: Vector3 = -camera.global_transform.basis.z
	if fwd.length_squared() < 1e-4:
		fwd = Vector3(-1, 0, 0)
	fwd = fwd.normalized()
	var target_yaw: float = atan2(fwd.z, -fwd.x)
	var origin: Vector3 = camera.global_position
	var prev_d: float = 4.0
	for step_i in range(1, 30):
		var d: float = 4.0 + float(step_i) * 2.5
		var pt: Vector3 = origin + fwd * d
		var surf_y: float = float(sim_node.get_surface_height_at(pt.x, pt.z))
		if pt.y <= surf_y + 0.15:
			# Refine exact intersection with 5 binary-search steps
			var lo: float = prev_d
			var hi: float = d
			for _b in range(5):
				var mid: float = (lo + hi) * 0.5
				var mp: Vector3 = origin + fwd * mid
				var my: float = float(sim_node.get_surface_height_at(mp.x, mp.z))
				if mp.y <= my + 0.15:
					hi = mid
				else:
					lo = mid
			var hit: Vector3 = origin + fwd * hi
			var hit_y: float = float(sim_node.get_surface_height_at(hit.x, hit.z))
			return {"pos": Vector3(hit.x, hit_y, hit.z), "yaw": target_yaw}
		prev_d = d
	# Fallback when looking horizontally/skyward: 12m ahead snapped onto ground
	var fb: Vector3 = origin + fwd * 12.0
	var fb_y: float = float(sim_node.get_surface_height_at(fb.x, fb.z))
	return {"pos": Vector3(fb.x, fb_y, fb.z), "yaw": target_yaw}

func _enter_move_vehicle_mode() -> void:
	if camera_mode == View.FREE:
		camera_mode = View.ORBIT
		cam_orbit_yaw = 0.35
		cam_orbit_pitch = 0.26
	active_touches.clear()
	_joystick_touch_id = -999
	if mv_joystick != null:
		mv_joystick.release()
	_move_car_saved_pos = sim_node.get_vehicle_position()
	var d: Vector3 = sim_node.get_vehicle_direction()
	_move_car_saved_yaw = atan2(d.z, -d.x)
	move_vehicle_mode = true
	sim_node.set_paused(true)
	# Lift gently 25cm off ground on entry so tires clear surface cleanly
	sim_node.move_active_vehicle(Vector3(0.0, 0.25, 0.0), 0.0, false)
	_update_all_vehicle_visuals()
	_refresh_settings_labels()
	_show_hud_toast("LIFT / PLACE MODE  •  Drag screen to orbit camera")

func _exit_move_vehicle_mode(cancel: bool = false) -> void:
	if not move_vehicle_mode:
		return
	active_touches.clear()
	_joystick_touch_id = -999
	if mv_joystick != null:
		mv_joystick.release()
	if cancel:
		sim_node.teleport_active_vehicle(_move_car_saved_pos, _move_car_saved_yaw, false)
		_update_all_vehicle_visuals()
	move_vehicle_mode = false
	if app_state == AppState.PLAYING:
		sim_node.set_paused(physics_frozen)
	_refresh_settings_labels()
	_show_hud_toast("PLACEMENT CANCELLED" if cancel else "VEHICLE DROPPED")

func _step_freecam(delta: float) -> void:
	var spd: float = float(FREECAM_SPEEDS[clampi(freecam_speed_idx, 0, FREECAM_SPEEDS.size() - 1)])
	if Input.is_key_pressed(KEY_SHIFT):
		spd *= 2.4
	var move_fwd: float = 0.0
	var move_right: float = 0.0
	var move_up: float = 0.0
	var pad := _get_gamepad_device_id()
	if pad >= 0 and not radial_menu.visible:
		move_fwd -= _apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_LEFT_Y), gamepad_deadzone, 1.2)
		move_right += _apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_LEFT_X), gamepad_deadzone, 1.2)
		move_up += Input.get_joy_axis(pad, JOY_AXIS_TRIGGER_RIGHT) - Input.get_joy_axis(pad, JOY_AXIS_TRIGGER_LEFT)
		_apply_camera_drag(Vector2(_apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_RIGHT_X), gamepad_deadzone, 1.2) * 360, _apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_RIGHT_Y), gamepad_deadzone, 1.2) * 280) * delta)
	if fc_joystick != null:
		move_fwd += fc_joystick.stick_vec.y
		move_right += fc_joystick.stick_vec.x
	for role in active_touches.values():
		if role == "fc_up": move_up += 1.0
		elif role == "fc_down": move_up -= 1.0
	if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP): move_fwd += 1.0
	if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN): move_fwd -= 1.0
	if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT): move_right += 1.0
	if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT): move_right -= 1.0
	if Input.is_key_pressed(KEY_E) or Input.is_key_pressed(KEY_SPACE): move_up += 1.0
	if Input.is_key_pressed(KEY_Q) or Input.is_key_pressed(KEY_C): move_up -= 1.0

	var basis := Basis.from_euler(Vector3(freecam_pitch, freecam_yaw, 0.0), EULER_ORDER_YXZ)
	var fwd := -basis.z
	var right := basis.x
	freecam_pos += (fwd * move_fwd + right * move_right + Vector3.UP * move_up) * (spd * delta)
	var ground_y: float = float(sim_node.get_surface_height_at(freecam_pos.x, freecam_pos.z))
	if freecam_pos.y < ground_y + 0.35:
		freecam_pos.y = ground_y + 0.35

	_highlight_pad(fc_btn_up, move_up > 0.1, Color(0.24, 0.30, 0.40, 0.94))
	_highlight_pad(fc_btn_down, move_up < -0.1, Color(0.24, 0.30, 0.40, 0.94))

func _step_move_vehicle(delta: float) -> void:
	var spd: float = 2.2 if _move_car_fine_mode else 9.0
	var rot_spd: float = 0.65 if _move_car_fine_mode else 1.65
	var move_fwd: float = 0.0
	var move_right: float = 0.0
	var move_up: float = 0.0
	var rot_yaw: float = 0.0
	var pad := _get_gamepad_device_id()
	if pad >= 0 and not radial_menu.visible:
		move_fwd -= _apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_LEFT_Y), gamepad_deadzone, 1.2)
		move_right += _apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_LEFT_X), gamepad_deadzone, 1.2)
		move_up += Input.get_joy_axis(pad, JOY_AXIS_TRIGGER_RIGHT) - Input.get_joy_axis(pad, JOY_AXIS_TRIGGER_LEFT)
		rot_yaw -= _apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_RIGHT_X), gamepad_deadzone, 1.2)
	if mv_joystick != null:
		move_fwd += mv_joystick.stick_vec.y
		move_right += mv_joystick.stick_vec.x
	for role in active_touches.values():
		if role == "mv_up": move_up += 1.0
		elif role == "mv_down": move_up -= 1.0
		elif role == "mv_rot_l": rot_yaw += 1.0
		elif role == "mv_rot_r": rot_yaw -= 1.0
	if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP): move_fwd += 1.0
	if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN): move_fwd -= 1.0
	if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT): move_right += 1.0
	if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT): move_right -= 1.0
	if Input.is_key_pressed(KEY_R): move_up += 1.0
	if Input.is_key_pressed(KEY_F): move_up -= 1.0
	if Input.is_key_pressed(KEY_Q): rot_yaw += 1.0
	if Input.is_key_pressed(KEY_E): rot_yaw -= 1.0

	var cam_fwd := -camera.global_transform.basis.z
	cam_fwd.y = 0.0
	if cam_fwd.length_squared() < 1e-4:
		cam_fwd = Vector3(-1, 0, 0)
	else:
		cam_fwd = cam_fwd.normalized()
	var cam_right := cam_fwd.cross(Vector3.UP).normalized()
	var dpos: Vector3 = (cam_fwd * move_fwd + cam_right * move_right + Vector3.UP * move_up * 0.75) * (spd * delta)
	var dyaw: float = rot_yaw * rot_spd * delta
	if dpos.length_squared() > 1e-10 or absf(dyaw) > 1e-6:
		sim_node.move_active_vehicle(dpos, dyaw, false)
		_update_all_vehicle_visuals()

	_highlight_pad(mv_btn_up, move_up > 0.1, Color(0.24, 0.30, 0.40, 0.94))
	_highlight_pad(mv_btn_down, move_up < -0.1, Color(0.24, 0.30, 0.40, 0.94))
	_highlight_pad(mv_btn_rot_l, rot_yaw > 0.1, Color(0.24, 0.30, 0.40, 0.94))
	_highlight_pad(mv_btn_rot_r, rot_yaw < -0.1, Color(0.24, 0.30, 0.40, 0.94))

func _connect_ui_signals() -> void:
	# BeamNG Main Menu flow: PLAY -> Map Selector -> Load & Drive!
	$UILayer/MainMenuPanel/VBox/BtnPlay.pressed.connect(func():
		return_state = AppState.MENU
		pending_terrain_idx = selected_terrain_idx
		_refresh_selector_highlights()
		_set_app_state(AppState.MAP_SELECT)
	)
	btn_menu_garage.pressed.connect(func():
		return_state = AppState.MENU
		pending_vehicle_idx = selected_vehicle_idx
		pending_config_idx = selected_config_idx
		garage_showing_configs = false
		_rebuild_vehicle_grid()
		_refresh_selector_highlights()
		_set_app_state(AppState.VEHICLE_SELECT)
	)
	$UILayer/MainMenuPanel/VBox/BtnSettings.pressed.connect(func():
		return_state = AppState.MENU
		_refresh_gamepad_presence()
		_set_app_state(AppState.SETTINGS)
	)
	$UILayer/MainMenuPanel/VBox/BtnExit.pressed.connect(func(): get_tree().quit())

	# Map selector actions
	btn_map_back.pressed.connect(func(): _set_app_state(return_state))
	btn_map_load.pressed.connect(func():
		var need_reload := (pending_terrain_idx != loaded_terrain_idx) or (sim_node.get_vehicle_count() == 0)
		selected_terrain_idx = pending_terrain_idx
		if need_reload:
			_load_selected_terrain()
			_load_initial_vehicle()
			sim_node.step_exact_substeps(700)
			_update_all_vehicle_visuals()
		cam_orbit_yaw = 0.0
		cam_orbit_pitch = 0.22
		_set_app_state(AppState.PLAYING)
	)

	# Vehicle selector actions (BeamNG 2-step Garage: Models -> Configurations -> Replace / Spawn New!)
	btn_vehicle_back.pressed.connect(func():
		if garage_showing_configs:
			garage_showing_configs = false
			_rebuild_vehicle_grid()
			_refresh_selector_highlights()
		else:
			_set_app_state(return_state)
	)
	btn_vehicle_replace.pressed.connect(func():
		if _replace_active_vehicle(pending_vehicle_idx, pending_config_idx):
			cam_orbit_yaw = 0.0
			cam_orbit_pitch = 0.22
			_set_app_state(AppState.PLAYING)
	)
	btn_vehicle_spawn_new.pressed.connect(func():
		var was_fc_spawn: bool = _pending_spawn_at_freecam
		if _spawn_additional_vehicle(pending_vehicle_idx, pending_config_idx):
			if not was_fc_spawn:
				cam_orbit_yaw = 0.0
				cam_orbit_pitch = 0.22
			_set_app_state(AppState.PLAYING)
			if was_fc_spawn:
				_show_hud_toast("VEHICLE SPAWNED AT CROSSHAIR")
	)

	# Floating Commands & Vehicle Panels + Pull-Out Signals Bar actions
	btn_cmd_close.pressed.connect(func(): commands_panel.visible = false)
	btn_cmd_all_open.pressed.connect(func(): _set_all_onepress_commands(true))
	btn_cmd_all_close.pressed.connect(func(): _set_all_onepress_commands(false))

	btn_veh_close.pressed.connect(func(): vehicle_panel.visible = false)
	btn_power_toggle.pressed.connect(func():
		var next_pwr: bool = not sim_node.has_ignition_contact()
		sim_node.set_ignition_contact(next_pwr)
		if not next_pwr:
			vehicle_audio.stop_engine_audio()
		_last_blinker_ui_state = -1
		_refresh_signals_ui()
		_refresh_vehicle_panel()
	)
	btn_engine_toggle.pressed.connect(func():
		if not sim_node.has_ignition_contact():
			return
		if sim_node.is_engine_running():
			sim_node.stop_engine_keep_power()
			vehicle_audio.stop_engine_audio()
		else:
			# Authentic RoR 2-stage starter crank (spins real m_starter torque until RPM catches idle!)
			sim_node.set_starter(true)
			vehicle_audio.play_starter()
		_refresh_vehicle_panel()
	)

	signals_btn.pressed.connect(func():
		signals_dropdown.visible = not signals_dropdown.visible
		if signals_dropdown.visible:
			slowmo_dropdown.visible = false
			commands_panel.visible = false
			vehicle_panel.visible = false
			radial_menu.visible = false
			_last_blinker_ui_state = -1
			_refresh_signals_ui()
	)
	btn_headlights.pressed.connect(func():
		sim_node.cycle_headlight_mode()
		_update_all_vehicle_visuals()
		_update_road_headlights()
		_last_blinker_ui_state = -1
		_refresh_signals_ui()
	)
	if btn_fog_lights == null and signals_dropdown != null:
		var sig_hbox := signals_dropdown.get_node_or_null("HBox")
		if sig_hbox != null:
			signals_dropdown.offset_left = -388.0
			btn_headlights.custom_minimum_size = Vector2(72, 44)
			btn_fog_lights = Button.new()
			btn_fog_lights.name = "BtnFogLights"
			btn_fog_lights.custom_minimum_size = Vector2(56, 44)
			btn_fog_lights.add_theme_font_size_override("font_size", 12)
			btn_fog_lights.text = "FOG"
			btn_fog_lights.pressed.connect(func():
				sim_node.toggle_fog_lights()
				_update_all_vehicle_visuals()
				_update_road_headlights()
				_last_blinker_ui_state = -1
				_refresh_signals_ui()
			)
			sig_hbox.add_child(btn_fog_lights)
			sig_hbox.move_child(btn_fog_lights, 1)

			btn_beacons = Button.new()
			btn_beacons.name = "BtnBeacons"
			btn_beacons.custom_minimum_size = Vector2(56, 44)
			btn_beacons.add_theme_font_size_override("font_size", 12)
			btn_beacons.text = "BCN"
			btn_beacons.pressed.connect(func():
				sim_node.toggle_beacons()
				_update_all_vehicle_visuals()
				_last_blinker_ui_state = -1
				_refresh_signals_ui()
			)
			sig_hbox.add_child(btn_beacons)
			sig_hbox.move_child(btn_beacons, 2)
	btn_sig_left.pressed.connect(func():
		sim_node.toggle_blinker_mode(1)
		_update_all_vehicle_visuals()
		_last_blinker_ui_state = -1
		_refresh_signals_ui()
	)
	btn_sig_hazard.pressed.connect(func():
		sim_node.toggle_blinker_mode(3)
		_update_all_vehicle_visuals()
		_last_blinker_ui_state = -1
		_refresh_signals_ui()
	)
	btn_sig_right.pressed.connect(func():
		sim_node.toggle_blinker_mode(2)
		_update_all_vehicle_visuals()
		_last_blinker_ui_state = -1
		_refresh_signals_ui()
	)

	# Settings tabs & options
	btn_tab_gameplay.pressed.connect(func(): _select_settings_tab(0))
	btn_tab_graphics.pressed.connect(func(): _select_settings_tab(1))
	btn_tab_audio.pressed.connect(func(): _select_settings_tab(2))
	btn_tab_gamepad.pressed.connect(func(): _select_settings_tab(3))
	btn_dz_down.pressed.connect(func():
		gamepad_deadzone = clampf(gamepad_deadzone - 0.02, 0.02, 0.35)
		_refresh_gamepad_labels()
	)
	btn_dz_up.pressed.connect(func():
		gamepad_deadzone = clampf(gamepad_deadzone + 0.02, 0.02, 0.35)
		_refresh_gamepad_labels()
	)
	btn_lin_down.pressed.connect(func():
		gamepad_linearity = clampf(gamepad_linearity - 0.1, 0.6, 2.2)
		_refresh_gamepad_labels()
	)
	btn_lin_up.pressed.connect(func():
		gamepad_linearity = clampf(gamepad_linearity + 0.1, 0.6, 2.2)
		_refresh_gamepad_labels()
	)
	btn_gp_layout.pressed.connect(func():
		gamepad_layout = (gamepad_layout + 1) % 2
		_refresh_gamepad_labels()
	)
	btn_gp_autohide.pressed.connect(func():
		gamepad_auto_hide_touch = not gamepad_auto_hide_touch
		_refresh_gamepad_labels()
		_update_touch_controls_visibility()
	)
	btn_gp_rumble.pressed.connect(func():
		gamepad_rumble = not gamepad_rumble
		_refresh_gamepad_labels()
	)
	btn_auto_start.pressed.connect(func():
		auto_start_engine = not auto_start_engine
		_refresh_settings_labels()
	)
	_build_analog_pedals_ui_and_toggle()
	btn_sens_down.pressed.connect(func():
		steering_sensitivity = clampf(steering_sensitivity - 0.1, 0.5, 2.0)
		sim_node.set_steering_sensitivity(steering_sensitivity)
		_refresh_settings_labels()
	)
	btn_sens_up.pressed.connect(func():
		steering_sensitivity = clampf(steering_sensitivity + 0.1, 0.5, 2.0)
		sim_node.set_steering_sensitivity(steering_sensitivity)
		_refresh_settings_labels()
	)
	btn_scale_down.pressed.connect(func():
		if ui_scale_auto:
			ui_scale_auto = false
			ui_scale_manual = clampf(snappedf(ui_scale_effective - 0.05, 0.05), 0.75, 1.35)
		else:
			var next_s := snappedf(ui_scale_manual - 0.05, 0.05)
			if next_s < 0.75:
				ui_scale_auto = true
			else:
				ui_scale_manual = next_s
		_apply_hud_scale()
		_refresh_settings_labels()
	)
	btn_scale_up.pressed.connect(func():
		if ui_scale_auto:
			ui_scale_auto = false
			ui_scale_manual = clampf(snappedf(ui_scale_effective + 0.05, 0.05), 0.75, 1.35)
		else:
			var next_s := snappedf(ui_scale_manual + 0.05, 0.05)
			if next_s > 1.35:
				ui_scale_auto = true
			else:
				ui_scale_manual = next_s
		_apply_hud_scale()
		_refresh_settings_labels()
	)
	vol_slider.value_changed.connect(func(v: float):
		sound_volume = clampf(v / 100.0, 0.0, 1.0)
		vehicle_audio.set_master_volume(sound_volume)
		vol_val_label.text = "%d%%" % int(round(sound_volume * 100.0))
	)
	btn_gearbox_mode.pressed.connect(func():
		gearbox_mode = 2 if gearbox_mode == 0 else 0
		sim_node.set_gearbox_mode(gearbox_mode)
		_refresh_settings_labels()
	)
	btn_gfx_preset.pressed.connect(func():
		var next_preset: int = (gfx_preset + 1) % 4 if gfx_preset < 4 else 2
		_apply_graphics_preset(next_preset)
		_save_persistent_settings()
		_refresh_settings_labels()
	)
	btn_render_scale.pressed.connect(func():
		render_scale_idx = (render_scale_idx + 1) % RENDER_SCALE_VALUES.size()
		_sync_gfx_preset_state()
		_apply_graphics_settings()
		_save_persistent_settings()
		_refresh_settings_labels()
	)
	btn_dynamic_resolution.pressed.connect(func():
		var idx := DYNAMIC_TARGETS.find(dynamic_target_fps)
		dynamic_target_fps = DYNAMIC_TARGETS[(idx + 1) % DYNAMIC_TARGETS.size()]
		_reset_dynamic_resolution()
		_save_persistent_settings()
		_refresh_settings_labels()
	)
	btn_anti_aliasing.pressed.connect(func():
		aa_mode = (aa_mode + 1) % AA_LABELS.size()
		_apply_graphics_settings()
		_save_persistent_settings()
		_refresh_settings_labels()
	)
	btn_shadows.pressed.connect(func():
		shadow_quality = (shadow_quality + 1) % 3
		_sync_gfx_preset_state()
		_apply_graphics_settings()
		_save_persistent_settings()
		_refresh_settings_labels()
	)
	btn_view_dist.pressed.connect(func():
		view_distance_idx = (view_distance_idx + 1) % VIEW_DIST_FAR.size()
		_sync_gfx_preset_state()
		_apply_graphics_settings()
		_save_persistent_settings()
		_refresh_settings_labels()
	)
	btn_beam_mode.pressed.connect(func():
		overlay_mode = (overlay_mode + 1) % OVERLAY_MODES.size()
		_apply_overlay_mode()
		_update_all_vehicle_visuals()
		_update_xray_telemetry_hud()
		_refresh_settings_labels()
	)
	btn_tire_smoke.pressed.connect(func():
		tire_smoke_quality = (tire_smoke_quality + 1) % 4
		tire_effects.set_smoke_quality(tire_smoke_quality)
		_sync_gfx_preset_state()
		_save_persistent_settings()
		_refresh_settings_labels()
	)
	btn_skidmarks.pressed.connect(func():
		skidmarks_quality = (skidmarks_quality + 1) % 4
		tire_effects.set_skid_quality(skidmarks_quality)
		_sync_gfx_preset_state()
		_save_persistent_settings()
		_refresh_settings_labels()
	)
	settings_back_btn.pressed.connect(func(): _set_app_state(return_state))

	# Radial menu signals
	radial_menu.action_selected.connect(_on_radial_action)
	radial_menu.menu_closed.connect(func(): _toggle_radial_menu(false))

	# HUD TopBar buttons (Vehicle & Map spawning live inside Radial Menu!)
	radial_btn.pressed.connect(func(): _toggle_radial_menu(not radial_menu.visible))
	cam_btn.pressed.connect(_cycle_camera)
	switch_car_btn.pressed.connect(func(): _switch_next_vehicle())
	slowmo_btn.pressed.connect(func():
		slowmo_dropdown.visible = not slowmo_dropdown.visible
		if slowmo_dropdown.visible:
			radial_menu.visible = false
	)
	slowmo_slider.value_changed.connect(func(v: float): _set_time_scale(v))
	$UILayer/HUDRoot/SlowMoDropdown/VBox/Presets/Btn01.pressed.connect(func(): _set_time_scale(0.10))
	$UILayer/HUDRoot/SlowMoDropdown/VBox/Presets/Btn025.pressed.connect(func(): _set_time_scale(0.25))
	$UILayer/HUDRoot/SlowMoDropdown/VBox/Presets/Btn05.pressed.connect(func(): _set_time_scale(0.50))
	$UILayer/HUDRoot/SlowMoDropdown/VBox/Presets/Btn10.pressed.connect(func(): _set_time_scale(1.00))
	var sm_vbox := $UILayer/HUDRoot/SlowMoDropdown/VBox as VBoxContainer
	if sm_vbox != null and btn_slowmo_pause == null:
		btn_slowmo_pause = Button.new()
		btn_slowmo_pause.name = "BtnSlowMoPause"
		btn_slowmo_pause.custom_minimum_size = Vector2(0, 34)
		btn_slowmo_pause.add_theme_font_size_override("font_size", 12)
		btn_slowmo_pause.text = "ПАУЗА ФИЗИКИ (0x)" if language_code == "ru" else "PAUSE PHYSICS (0x)"
		_style_button(btn_slowmo_pause, Color(0.18, 0.22, 0.29, 0.96), Color(0.26, 0.32, 0.42, 1.0), 7, 8, 5)
		btn_slowmo_pause.pressed.connect(func(): _toggle_physics_freeze())
		sm_vbox.add_child(btn_slowmo_pause)
	reset_btn.pressed.connect(func():
		_reset_active_vehicle()
	)
	pause_btn.pressed.connect(func():
		_toggle_radial_menu(false)
		slowmo_dropdown.visible = false
		_set_app_state(AppState.PAUSED if app_state == AppState.PLAYING else AppState.PLAYING)
	)
	menu_btn.pressed.connect(func():
		_toggle_radial_menu(false)
		slowmo_dropdown.visible = false
		if mp_client != null and mp_client.in_room:
			mp_client.leave_room("")
		_set_app_state(AppState.MENU)
	)

	# Pause menu
	$UILayer/PausePanel/VBox/BtnResume.pressed.connect(func(): _set_app_state(AppState.PLAYING))
	$UILayer/PausePanel/VBox/BtnPauseReset.pressed.connect(func():
		_set_app_state(AppState.PLAYING)
		_reset_active_vehicle()
	)
	$UILayer/PausePanel/VBox/BtnPauseVehicles.pressed.connect(func():
		return_state = AppState.PAUSED
		pending_vehicle_idx = selected_vehicle_idx
		pending_config_idx = selected_config_idx
		garage_showing_configs = false
		_rebuild_vehicle_grid()
		_refresh_selector_highlights()
		_set_app_state(AppState.VEHICLE_SELECT)
	)
	$UILayer/PausePanel/VBox/BtnPauseMaps.pressed.connect(func():
		return_state = AppState.PAUSED
		pending_terrain_idx = selected_terrain_idx
		_refresh_selector_highlights()
		_set_app_state(AppState.MAP_SELECT)
	)
	$UILayer/PausePanel/VBox/BtnPauseSettings.pressed.connect(func():
		return_state = AppState.PAUSED
		_set_app_state(AppState.SETTINGS)
	)
	$UILayer/PausePanel/VBox/BtnPauseMenu.pressed.connect(func():
		if mp_client != null and mp_client.in_room:
			mp_client.leave_room("")
		_set_app_state(AppState.MENU)
	)

	btn_gear_up.pressed.connect(func():
		sim_node.shift_up()
		is_reverse_engaged = (sim_node.get_current_gear() < 0)
	)
	btn_gear_down.pressed.connect(func():
		sim_node.shift_down()
		is_reverse_engaged = (sim_node.get_current_gear() < 0)
	)

func _load_preset_defaults_only(preset_idx: int) -> void:
	gfx_preset = clampi(preset_idx, 0, 3)
	if gfx_preset == 0: # VERY LOW: Maximum FPS for low-end GPUs (50% 3D scale, no shadows/FX/clutter, tight LOD)
		render_scale_idx = 0 # 50%
		shadow_quality = 0   # OFF
		view_distance_idx = 0 # VERY NEAR (200m)
		tire_smoke_quality = 0
		skidmarks_quality = 0
		reflections_quality = 0
		mirrors_quality = 0
		light_shadow_dist_idx = 0
		light_dynamic_headlights = false
		light_bloom_enabled = false
	elif gfx_preset == 1: # LOW: High mobile FPS, crisp 65% 3D, shadows & reflections OFF
		render_scale_idx = 1 # 65%
		shadow_quality = 0   # OFF
		view_distance_idx = 1 # NEAR (320m)
		tire_smoke_quality = 1
		skidmarks_quality = 1
		reflections_quality = 0
		mirrors_quality = 0
		light_shadow_dist_idx = 0
		light_dynamic_headlights = true
		light_bloom_enabled = false
	elif gfx_preset == 2: # MEDIUM: Smooth mobile default (crisp native HUD + 75% 3D + vehicle shadow, zero 6-face probe stalls)
		render_scale_idx = 2 # 75%
		shadow_quality = 1   # LOW
		view_distance_idx = 2 # MEDIUM (420m)
		tire_smoke_quality = 1
		skidmarks_quality = 2
		reflections_quality = 0
		mirrors_quality = 0
		light_shadow_dist_idx = 1
		light_dynamic_headlights = true
		light_bloom_enabled = false
	else: # HIGH: Full resolution + extended shadows & far view distance + real-time reflections & mirrors
		render_scale_idx = 4 # 100%
		shadow_quality = 2   # HIGH
		view_distance_idx = 3 # FAR (880m)
		tire_smoke_quality = 2
		skidmarks_quality = 2
		reflections_quality = 3
		mirrors_quality = 2
		light_shadow_dist_idx = 1 if OS.get_name() == "Android" else 2
		light_dynamic_headlights = true
		light_bloom_enabled = (OS.get_name() != "Android")

func _apply_graphics_preset(preset_idx: int) -> void:
	_load_preset_defaults_only(preset_idx)
	if tire_effects != null:
		tire_effects.set_smoke_quality(tire_smoke_quality)
		tire_effects.set_skid_quality(skidmarks_quality)
	_probe_force_refresh = true
	_apply_graphics_settings()

func _sync_gfx_preset_state() -> void:
	if render_scale_idx == 0 and shadow_quality == 0 and view_distance_idx == 0 and tire_smoke_quality == 0 and skidmarks_quality == 0 and reflections_quality == 0 and mirrors_quality == 0:
		gfx_preset = 0
	elif render_scale_idx == 1 and shadow_quality == 0 and view_distance_idx == 1 and tire_smoke_quality == 1 and skidmarks_quality == 1 and reflections_quality == 0 and mirrors_quality == 0:
		gfx_preset = 1
	elif render_scale_idx == 2 and shadow_quality == 1 and view_distance_idx == 2 and tire_smoke_quality == 1 and skidmarks_quality == 2 and reflections_quality == 0 and mirrors_quality == 0:
		gfx_preset = 2
	elif render_scale_idx == 4 and shadow_quality == 2 and view_distance_idx == 3 and tire_smoke_quality == 2 and skidmarks_quality == 2 and reflections_quality == 3 and mirrors_quality == 2:
		gfx_preset = 3
	else:
		gfx_preset = 4 # CUSTOM

## Preset-dependent environment values. Runs after every atmosphere update, so the running clock
## cannot undo them (fog range, ambient level, skipped post-process pass) between two settings changes.
func _apply_env_quality() -> void:
	var far_q: float = float(VIEW_DIST_FAR[clampi(view_distance_idx, 0, VIEW_DIST_FAR.size() - 1)])
	if world_env != null and world_env.environment != null:
		var env := world_env.environment
		env.fog_depth_end = far_q * 0.98
		# Like upstream initFog, the fog only covers the last stretch before the far plane instead of hazing the whole map.
		env.fog_depth_begin = far_q * 0.58 if far_q >= 400.0 else (far_q * 0.45)
		env.glow_enabled = light_bloom_enabled
		env.fog_enabled = (gfx_preset >= 1)
		# CRITICAL MOBILE GPU WIN: skip full-screen HDR color-adjustment post-process pass on VERY LOW / LOW / MEDIUM
		# unless the player explicitly moved the Exposure slider away from 100%!
		var exp_val := clampf(light_exposure_scale, 0.70, 1.35)
		env.adjustment_brightness = exp_val
		env.adjustment_enabled = (gfx_preset >= 3) or (absf(exp_val - 1.0) > 0.015)
		# Skip heavy per-pixel Sky IBL radiance cubemap lookups on VERY LOW / LOW when reflections are OFF!
		if gfx_preset <= 1 and reflections_quality <= 0:
			env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
			env.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
			LIGHTING.apply_tonemap(env, gfx_preset)
			# Compensate for disabled sky radiance IBL so shaded sides of dark cars stay crisp & readable
			env.ambient_light_energy = LIGHTING.blend(_tod_weights, 0.74, 0.58, 0.24)
		else:
			env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
			env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
			LIGHTING.apply_tonemap(env, gfx_preset)
			env.ambient_light_energy = LIGHTING.blend(_tod_weights, 0.48, 0.46, 0.22)

func _reset_dynamic_resolution() -> void:
	_scale_pressure = 0.0
	get_viewport().scaling_3d_scale = RENDER_SCALE_VALUES[render_scale_idx]

# Only react to sustained GPU pressure. Resizing the render targets is expensive,
# so require longer headroom for recovery and allow for the next step's pixel cost.
func _sample_dynamic_resolution(delta: float, gpu_ms: float) -> void:
	if dynamic_target_fps == 0 or not is_finite(gpu_ms) or gpu_ms <= 0.0:
		_scale_pressure = 0.0
		return
	var vp := get_viewport()
	var ceiling: float = RENDER_SCALE_VALUES[render_scale_idx]
	var floor_scale := maxf(0.40, ceiling - 0.20)
	var current := vp.scaling_3d_scale
	var target := mini(dynamic_target_fps, frame_limit) if frame_limit > 0 else dynamic_target_fps
	var budget := 1000.0 / target
	var step_time := minf(delta, 0.10)
	if gpu_ms > budget * 1.07 and current > floor_scale + 0.001:
		_scale_pressure = maxf(0.0, _scale_pressure) + step_time
	elif current < ceiling - 0.001 and gpu_ms * (current + 0.05) ** 2 < budget * 0.90 * current * current:
		_scale_pressure = minf(0.0, _scale_pressure) - step_time
	else:
		_scale_pressure = move_toward(_scale_pressure, 0.0, step_time)
	if _scale_pressure >= 1.25 or _scale_pressure <= -3.50:
		var next := current - 0.05 if _scale_pressure > 0.0 else current + 0.05
		vp.scaling_3d_scale = clampf(next, floor_scale, ceiling)
		_scale_pressure = 0.0

func _update_render_timing(delta: float) -> void:
	var playing := app_state == AppState.PLAYING and not photo_mode_active
	var adaptive := playing and dynamic_target_fps > 0
	var measure := adaptive or (playing and (profiler_overlay_enabled or developer_mode))
	if measure != _prof_measure_enabled:
		RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), measure)
		_prof_measure_enabled = measure
	if adaptive:
		_sample_dynamic_resolution(delta, RenderingServer.viewport_get_measured_render_time_gpu(get_viewport().get_viewport_rid()))

func _apply_graphics_settings() -> void:
	_scale_pressure = 0.0
	# 1. 3D Viewport Render Scale (2D HUD stays 100% crisp native resolution!)
	var vp := get_viewport()
	if vp != null:
		var is_mob_vp := (OS.get_name() == "Android" or OS.get_name() == "iOS")
		var rs: float = float(RENDER_SCALE_VALUES[clampi(render_scale_idx, 0, RENDER_SCALE_VALUES.size() - 1)])
		# FSR 1 is only available in Forward+, including on desktop.
		vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR if (rs < 0.999 and not is_mob_vp and RenderingServer.get_current_rendering_method() == "forward_plus") else Viewport.SCALING_3D_MODE_BILINEAR
		vp.scaling_3d_scale = rs
		# Anti-aliasing: without it every edge, fence and distant tree crawls and reads as grain.
		var aa := aa_mode
		if aa == 0:
			if gfx_preset == 0:
				aa = 1
			elif gfx_preset == 1:
				aa = 2
			elif gfx_preset <= 3:
				aa = 3 # 2x MSAA costs next to nothing; 4x stays a manual choice
			else:
				aa = 2 if rs < 0.999 else 3
		vp.msaa_3d = Viewport.MSAA_4X if aa == 4 else (Viewport.MSAA_2X if aa == 3 else Viewport.MSAA_DISABLED)
		vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA if aa == 2 else Viewport.SCREEN_SPACE_AA_DISABLED
		vp.use_debanding = (gfx_preset >= 1)

	# 2. Directional Sun Shadows (ZERO effect on physics or vehicle sky reflections!)
	var is_mob_sh := (OS.get_name() == "Android" or OS.get_name() == "iOS")
	# Desktop HIGH follows Rigs of Rods PSSM: the whole visible scene is shadowed, not only the car's surroundings.
	var sh_dist_values: Array = [40.0, 75.0, 130.0]
	if shadow_quality >= 2 and not is_mob_sh:
		sh_dist_values = [70.0, 150.0, 320.0]
	var sh_dist_base: float = float(sh_dist_values[clampi(light_shadow_dist_idx, 0, 2)])
	if sun_light != null:
		if shadow_quality <= 0:
			sun_light.shadow_enabled = false
		elif shadow_quality == 1:
			# LOW: one tight vehicle-focused orthogonal map. Mobile keeps the 1-tap hard filter; the desktop uses
			# enough PCF taps that the per-pixel sample rotation no longer shows as noise.
			RenderingServer.directional_shadow_atlas_set_size(768 if is_mob_sh else 2048, true)
			RenderingServer.directional_soft_shadow_filter_set_quality(
				RenderingServer.SHADOW_QUALITY_HARD if is_mob_sh else RenderingServer.SHADOW_QUALITY_SOFT_MEDIUM
			)
			sun_light.shadow_enabled = true
			sun_light.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
			sun_light.directional_shadow_blend_splits = false
			sun_light.directional_shadow_max_distance = clampf(sh_dist_base * (0.45 if is_mob_sh else 0.55), 22.0, 65.0)
			sun_light.directional_shadow_fade_start = 0.78
			sun_light.shadow_bias = 0.12
			sun_light.shadow_normal_bias = 1.75
			sun_light.shadow_blur = 0.9 if is_mob_sh else 0.8
		elif is_mob_sh:
			# HIGH on mobile: 2048 2-split cascades. A narrow penumbra keeps the 4-tap filter from looking grainy.
			RenderingServer.directional_shadow_atlas_set_size(2048, true)
			RenderingServer.directional_soft_shadow_filter_set_quality(RenderingServer.SHADOW_QUALITY_SOFT_LOW)
			sun_light.shadow_enabled = true
			sun_light.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
			sun_light.directional_shadow_split_1 = 0.18
			sun_light.directional_shadow_blend_splits = true
			sun_light.directional_shadow_max_distance = sh_dist_base * 0.80
			sun_light.directional_shadow_fade_start = 0.80
			sun_light.shadow_bias = 0.12
			sun_light.shadow_normal_bias = 1.75
			sun_light.shadow_blur = 0.7
		else:
			# HIGH on desktop: 4096 atlas, 4 cascades, 16-tap filter.
			RenderingServer.directional_shadow_atlas_set_size(4096, false)
			RenderingServer.directional_soft_shadow_filter_set_quality(RenderingServer.SHADOW_QUALITY_SOFT_HIGH)
			sun_light.shadow_enabled = true
			sun_light.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
			sun_light.directional_shadow_split_1 = 0.06
			sun_light.directional_shadow_split_2 = 0.17
			sun_light.directional_shadow_split_3 = 0.42
			sun_light.directional_shadow_blend_splits = true
			sun_light.directional_shadow_max_distance = sh_dist_base
			sun_light.directional_shadow_fade_start = 0.85
			sun_light.shadow_bias = 0.10
			sun_light.shadow_normal_bias = 1.6
			sun_light.shadow_blur = 1.0

	# 3. View Distance: Camera far plane, depth fog, terrain chunk culling & terrain object culling
	var vidx := clampi(view_distance_idx, 0, VIEW_DIST_FAR.size() - 1)
	var far_d: float = float(VIEW_DIST_FAR[vidx])
	var obj_scale: float = float(VIEW_DIST_OBJ_SCALE[vidx])
	if camera != null:
		camera.far = far_d
	_apply_env_quality()
	for s in vehicle_slots:
		_apply_vehicle_material_quality(s)
	_update_vehicle_lod_visibility()
	var use_fast_t: bool = (gfx_preset <= 2)
	var use_mac_t: bool = (gfx_preset >= 2)
	if terrain_mesh_inst != null and terrain_mesh_inst.material_override is ShaderMaterial:
		var tmi_sm := terrain_mesh_inst.material_override as ShaderMaterial
		tmi_sm.set_shader_parameter("fast_terrain", use_fast_t)
		tmi_sm.set_shader_parameter("use_macro", use_mac_t)
	if terrain_chunks_root != null:
		var chunk_vis_end: float = far_d + _terrain_chunk_radius
		# All chunks share the material configured above.
		for ch in terrain_chunks_root.get_children():
			if ch is GeometryInstance3D:
				(ch as GeometryInstance3D).visibility_range_end = chunk_vis_end
		_update_terrain_chunk_lod(true)
	if water_mesh_inst != null and is_instance_valid(water_mesh_inst):
		water_mesh_inst.visibility_range_end = far_d + 1600.0
	if terrain_objects_root != null:
		var hide_decor: bool = (gfx_preset == 0)
		var decor_shadows: bool = (shadow_quality >= 2 and not _is_large_terrain)
		# Keep MEDIUM (shadow_quality == 1) fast with crisp vehicle-only shadows (no 14-150 map building shadow passes!)
		var env_building_shadows: bool = (shadow_quality >= 2)
		for ch in terrain_objects_root.get_children():
			if ch is GeometryInstance3D:
				var gi := ch as GeometryInstance3D
				var is_dec := ch.has_meta("is_minor_decor") and bool(ch.get_meta("is_minor_decor"))
				if is_dec:
					gi.visible = not hide_decor
					gi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if decor_shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				elif ch.has_meta("base_cast_shadow"):
					var want_sh := bool(ch.get_meta("base_cast_shadow")) and env_building_shadows
					gi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if want_sh else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				if ch.has_meta("base_vis_end"):
					var base_v: float = float(ch.get_meta("base_vis_end"))
					var arad: float = float(ch.get_meta("aabb_radius")) if ch.has_meta("aabb_radius") else 0.0
					if base_v > 0.0:
						gi.visibility_range_end = arad + base_v * obj_scale
	_apply_reflection_and_mirror_settings()

func _build_analog_pedals_ui_and_toggle() -> void:
	var analog_script := preload("res://scripts/AnalogPedal.gd")

	# Create analog overlay inside BtnGas & BtnBrake (clean neutral graphite, zero text/colored borders)
	if analog_gas_pedal == null and btn_gas != null:
		analog_gas_pedal = analog_script.new()
		analog_gas_pedal.name = "AnalogGas"
		analog_gas_pedal.rib_count = 6
		analog_gas_pedal.set_anchors_preset(Control.PRESET_FULL_RECT)
		analog_gas_pedal.visible = false
		btn_gas.add_child(analog_gas_pedal)

	if analog_brake_pedal == null and btn_brake != null:
		analog_brake_pedal = analog_script.new()
		analog_brake_pedal.name = "AnalogBrake"
		analog_brake_pedal.rib_count = 5
		analog_brake_pedal.set_anchors_preset(Control.PRESET_FULL_RECT)
		analog_brake_pedal.visible = false
		btn_brake.add_child(analog_brake_pedal)

	# Add toggle button in Settings -> GAMEPLAY right next to AUTO-START ENGINE
	if btn_analog_pedals == null and tab_gameplay != null:
		btn_analog_pedals = Button.new()
		btn_analog_pedals.name = "BtnAnalogPedals"
		btn_analog_pedals.custom_minimum_size = Vector2(0, 44)
		btn_analog_pedals.add_theme_font_size_override("font_size", 14)
		btn_analog_pedals.text = "ANALOG GAS & BRAKE: " + ("ON" if analog_pedals else "OFF")
		_style_button(btn_analog_pedals, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_analog_pedals.pressed.connect(func():
			analog_pedals = not analog_pedals
			_touch_gas_id = -999
			_touch_gas_val = 0.0
			_touch_brake_id = -999
			_touch_brake_val = 0.0
			_save_persistent_settings()
			_refresh_settings_labels()
		)
		tab_gameplay.add_child(btn_analog_pedals)
	if btn_live_repair == null and tab_gameplay != null:
		btn_live_repair = Button.new()
		btn_live_repair.name = "BtnLiveRepair"
		btn_live_repair.custom_minimum_size = Vector2(0, 44)
		btn_live_repair.add_theme_font_size_override("font_size", 14)
		btn_live_repair.text = "LIVE REPAIR: " + ("ON" if live_repair_enabled else "OFF")
		_style_button(btn_live_repair, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_live_repair.pressed.connect(func():
			live_repair_enabled = not live_repair_enabled
			if not live_repair_enabled:
				_live_repair_holding = false
				_live_repair_auto_timer = 0.0
			_save_persistent_settings()
			_refresh_settings_labels()
		)
		tab_gameplay.add_child(btn_live_repair)
	# Dedicated CAMERA Settings Tab (tab_idx == 5) positioned right after GAMEPLAY for instant live FOV & camera tuning!
	if btn_tab_camera == null and settings_panel != null:
		var tabs_bar := settings_panel.get_node_or_null("VBox/TabsBar") as HBoxContainer
		var settings_vbox := settings_panel.get_node_or_null("VBox") as VBoxContainer
		if tabs_bar != null and settings_vbox != null:
			btn_tab_camera = Button.new()
			btn_tab_camera.name = "BtnTabCamera"
			btn_tab_camera.text = "CAMERA"
			btn_tab_camera.custom_minimum_size = Vector2(0, 38)
			btn_tab_camera.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			btn_tab_camera.add_theme_font_size_override("font_size", 12)
			_style_button(btn_tab_camera, Color(0.13, 0.16, 0.21, 0.90), Color(0.19, 0.23, 0.30, 0.96), 8)
			btn_tab_camera.pressed.connect(func(): _select_settings_tab(5))
			tabs_bar.add_child(btn_tab_camera)
			if btn_tab_gameplay != null and btn_tab_gameplay.get_parent() == tabs_bar:
				tabs_bar.move_child(btn_tab_camera, btn_tab_gameplay.get_index() + 1)

			tab_camera = VBoxContainer.new()
			tab_camera.name = "TabCamera"
			tab_camera.visible = false
			tab_camera.add_theme_constant_override("separation", 10)
			settings_vbox.add_child(tab_camera)
			settings_vbox.move_child(tab_camera, settings_back_btn.get_index())

			var fov_hdr := Label.new()
			fov_hdr.text = "FIELD OF VIEW (LIVE)"
			fov_hdr.add_theme_font_size_override("font_size", 13)
			fov_hdr.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
			tab_camera.add_child(fov_hdr)

			# Exterior FOV slider (45..110 deg) — updates live while playing!
			var ext_card := PanelContainer.new()
			_style_panel(ext_card, Color(0.11, 0.14, 0.19, 0.90), Color(0.24, 0.30, 0.38, 0.55), 10, 14, 10, 1)
			tab_camera.add_child(ext_card)
			var ext_vb := VBoxContainer.new()
			ext_vb.add_theme_constant_override("separation", 6)
			ext_card.add_child(ext_vb)
			lbl_fov_ext = Label.new()
			lbl_fov_ext.text = "EXTERIOR FOV: %d°" % int(round(camera_fov_exterior))
			lbl_fov_ext.add_theme_font_size_override("font_size", 14)
			ext_vb.add_child(lbl_fov_ext)
			slider_fov_ext = HSlider.new()
			slider_fov_ext.name = "SliderFovExterior"
			slider_fov_ext.min_value = 45.0
			slider_fov_ext.max_value = 110.0
			slider_fov_ext.step = 1.0
			slider_fov_ext.value = camera_fov_exterior
			slider_fov_ext.custom_minimum_size = Vector2(0, 28)
			slider_fov_ext.value_changed.connect(func(v: float):
				camera_fov_exterior = clampf(v, 45.0, 110.0)
				if camera != null and camera_mode != View.COCKPIT:
					camera.fov = camera_fov_exterior
				_update_camera(0.0)
				_save_persistent_settings()
				_refresh_settings_labels()
			)
			ext_vb.add_child(slider_fov_ext)

			# Cockpit / FPV FOV slider (50..115 deg, default 76 deg) — updates live while sitting in cab!
			var fpv_card := PanelContainer.new()
			_style_panel(fpv_card, Color(0.11, 0.14, 0.19, 0.90), Color(0.24, 0.30, 0.38, 0.55), 10, 14, 10, 1)
			tab_camera.add_child(fpv_card)
			var fpv_vb := VBoxContainer.new()
			fpv_vb.add_theme_constant_override("separation", 6)
			fpv_card.add_child(fpv_vb)
			lbl_fov_fpv = Label.new()
			lbl_fov_fpv.text = "COCKPIT (FPV) FOV: %d°" % int(round(camera_fov_cockpit))
			lbl_fov_fpv.add_theme_font_size_override("font_size", 14)
			fpv_vb.add_child(lbl_fov_fpv)
			slider_fov_fpv = HSlider.new()
			slider_fov_fpv.name = "SliderFovCockpit"
			slider_fov_fpv.min_value = 50.0
			slider_fov_fpv.max_value = 115.0
			slider_fov_fpv.step = 1.0
			slider_fov_fpv.value = camera_fov_cockpit
			slider_fov_fpv.custom_minimum_size = Vector2(0, 28)
			slider_fov_fpv.value_changed.connect(func(v: float):
				camera_fov_cockpit = clampf(v, 50.0, 115.0)
				if camera != null and camera_mode == View.COCKPIT:
					camera.fov = camera_fov_cockpit
				_update_camera(0.0)
				_save_persistent_settings()
				_refresh_settings_labels()
			)
			fpv_vb.add_child(slider_fov_fpv)

			var btn_fov_reset := Button.new()
			btn_fov_reset.name = "BtnResetFov"
			btn_fov_reset.text = "RESET DEFAULT FOV (65° / 76°)"
			btn_fov_reset.custom_minimum_size = Vector2(0, 40)
			btn_fov_reset.add_theme_font_size_override("font_size", 13)
			_style_button(btn_fov_reset, Color(0.15, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
			btn_fov_reset.pressed.connect(func():
				camera_fov_exterior = 65.0
				camera_fov_cockpit = 76.0
				if slider_fov_ext != null: slider_fov_ext.value = 65.0
				if slider_fov_fpv != null: slider_fov_fpv.value = 76.0
				_update_camera(0.0)
				_save_persistent_settings()
				_refresh_settings_labels()
			)
			tab_camera.add_child(btn_fov_reset)

			var cam_beh_hdr := Label.new()
			cam_beh_hdr.text = "CAMERA BEHAVIOR & PHOTO"
			cam_beh_hdr.add_theme_font_size_override("font_size", 13)
			cam_beh_hdr.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
			tab_camera.add_child(cam_beh_hdr)

	var cam_target: VBoxContainer = tab_camera if tab_camera != null else (tab_gameplay as VBoxContainer)
	if btn_cam_auto_return == null and cam_target != null:
		btn_cam_auto_return = Button.new()
		btn_cam_auto_return.name = "BtnCamAutoReturn"
		btn_cam_auto_return.custom_minimum_size = Vector2(0, 44)
		btn_cam_auto_return.add_theme_font_size_override("font_size", 14)
		btn_cam_auto_return.text = "CAMERA AUTO-RETURN: " + ("ON" if cam_auto_return else "OFF")
		_style_button(btn_cam_auto_return, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_cam_auto_return.pressed.connect(func():
			cam_auto_return = not cam_auto_return
			_save_persistent_settings()
			_refresh_settings_labels()
		)
		cam_target.add_child(btn_cam_auto_return)
	if btn_cam_reverse_look == null and cam_target != null:
		btn_cam_reverse_look = Button.new()
		btn_cam_reverse_look.name = "BtnCamReverseLook"
		btn_cam_reverse_look.custom_minimum_size = Vector2(0, 44)
		btn_cam_reverse_look.add_theme_font_size_override("font_size", 14)
		btn_cam_reverse_look.text = "REVERSE LOOK CAMERA: " + ("ON" if cam_reverse_look else "OFF")
		_style_button(btn_cam_reverse_look, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_cam_reverse_look.pressed.connect(func():
			cam_reverse_look = not cam_reverse_look
			if not cam_reverse_look:
				_cam_reverse_active = false
			_save_persistent_settings()
			_refresh_settings_labels()
		)
		cam_target.add_child(btn_cam_reverse_look)
	if btn_node_grab_mesh == null and tab_gameplay != null:
		btn_node_grab_mesh = Button.new()
		btn_node_grab_mesh.name = "BtnNodeGrabMesh"
		btn_node_grab_mesh.custom_minimum_size = Vector2(0, 44)
		btn_node_grab_mesh.add_theme_font_size_override("font_size", 14)
		btn_node_grab_mesh.text = "NODE GRABBER MESH: " + ("ON" if node_grab_mesh_visible else "OFF")
		_style_button(btn_node_grab_mesh, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_node_grab_mesh.pressed.connect(func():
			node_grab_mesh_visible = not node_grab_mesh_visible
			_save_persistent_settings()
			_refresh_settings_labels()
		)
		tab_gameplay.add_child(btn_node_grab_mesh)
	if btn_language == null and tab_gameplay != null:
		btn_language = Button.new()
		btn_language.name = "BtnLanguage"
		btn_language.custom_minimum_size = Vector2(0, 44)
		btn_language.add_theme_font_size_override("font_size", 14)
		_style_button(btn_language, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_language.pressed.connect(func():
			set_language("ru" if language_code == "en" else "en")
		)
		tab_gameplay.add_child(btn_language)
		tab_gameplay.move_child(btn_language, 0)
	if btn_steering_mode == null and tab_gameplay != null:
		btn_steering_mode = Button.new()
		btn_steering_mode.name = "BtnSteeringMode"
		btn_steering_mode.custom_minimum_size = Vector2(0, 44)
		btn_steering_mode.add_theme_font_size_override("font_size", 14)
		_style_button(btn_steering_mode, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_steering_mode.pressed.connect(func():
			steering_mode = (steering_mode + 1) % STEERING_MODE_LABELS.size()
			_wheel_touch_id = -999
			if touch_steering_wheel != null:
				touch_steering_wheel.release_touch()
			_save_persistent_settings()
			_refresh_settings_labels()
		)
		tab_gameplay.add_child(btn_steering_mode)
	if btn_fire_enabled == null and tab_gameplay != null:
		btn_fire_enabled = Button.new()
		btn_fire_enabled.name = "BtnFireEnabled"
		btn_fire_enabled.custom_minimum_size = Vector2(0, 44)
		btn_fire_enabled.add_theme_font_size_override("font_size", 14)
		_style_button(btn_fire_enabled, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_fire_enabled.pressed.connect(func():
			fire_enabled = not fire_enabled
			sim_node.set_fire_enabled(fire_enabled)
			_save_persistent_settings()
			_refresh_settings_labels()
		)
		tab_gameplay.add_child(btn_fire_enabled)
	if btn_show_fps == null and tab_gameplay != null:
		var hud_hdr := Label.new()
		hud_hdr.text = "HUD & INDICATORS"
		hud_hdr.add_theme_font_size_override("font_size", 13)
		hud_hdr.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
		tab_gameplay.add_child(hud_hdr)

		btn_show_fps = Button.new()
		btn_show_fps.name = "BtnShowFps"
		btn_show_fps.custom_minimum_size = Vector2(0, 44)
		btn_show_fps.add_theme_font_size_override("font_size", 14)
		_style_button(btn_show_fps, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_show_fps.pressed.connect(func():
			show_fps_counter = not show_fps_counter
			_save_persistent_settings()
			_refresh_settings_labels()
			_update_status_pill_display()
		)
		tab_gameplay.add_child(btn_show_fps)

		btn_show_vehicle_name = Button.new()
		btn_show_vehicle_name.name = "BtnShowVehicleName"
		btn_show_vehicle_name.custom_minimum_size = Vector2(0, 44)
		btn_show_vehicle_name.add_theme_font_size_override("font_size", 14)
		_style_button(btn_show_vehicle_name, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_show_vehicle_name.pressed.connect(func():
			show_vehicle_name = not show_vehicle_name
			_save_persistent_settings()
			_refresh_settings_labels()
			_update_status_pill_display()
		)
		tab_gameplay.add_child(btn_show_vehicle_name)

		btn_show_damage_counter = Button.new()
		btn_show_damage_counter.name = "BtnShowDamageCounter"
		btn_show_damage_counter.custom_minimum_size = Vector2(0, 44)
		btn_show_damage_counter.add_theme_font_size_override("font_size", 14)
		_style_button(btn_show_damage_counter, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_show_damage_counter.pressed.connect(func():
			show_damage_counter = not show_damage_counter
			_save_persistent_settings()
			_refresh_settings_labels()
			_update_status_pill_display()
		)
		tab_gameplay.add_child(btn_show_damage_counter)
	if btn_cockpit_gauges == null and cam_target != null:
		btn_cockpit_gauges = Button.new()
		btn_cockpit_gauges.name = "BtnCockpitGauges"
		btn_cockpit_gauges.custom_minimum_size = Vector2(0, 44)
		btn_cockpit_gauges.add_theme_font_size_override("font_size", 14)
		_style_button(btn_cockpit_gauges, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_cockpit_gauges.pressed.connect(func():
			show_cockpit_hud_gauges = not show_cockpit_hud_gauges
			_save_persistent_settings()
			_refresh_settings_labels()
		)
		cam_target.add_child(btn_cockpit_gauges)
	if btn_photo_watermark == null and cam_target != null:
		btn_photo_watermark = Button.new()
		btn_photo_watermark.name = "BtnPhotoWatermark"
		btn_photo_watermark.custom_minimum_size = Vector2(0, 44)
		btn_photo_watermark.add_theme_font_size_override("font_size", 14)
		_style_button(btn_photo_watermark, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_photo_watermark.pressed.connect(func():
			photo_watermark_enabled = not photo_watermark_enabled
			_save_persistent_settings()
			_refresh_settings_labels()
		)
		cam_target.add_child(btn_photo_watermark)
	if btn_tracks_lifetime == null and tab_graphics != null:
		btn_tracks_lifetime = Button.new()
		btn_tracks_lifetime.name = "BtnTracksLifetime"
		btn_tracks_lifetime.custom_minimum_size = Vector2(0, 44)
		btn_tracks_lifetime.add_theme_font_size_override("font_size", 14)
		_style_button(btn_tracks_lifetime, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_tracks_lifetime.pressed.connect(func():
			tracks_lifetime_idx = (tracks_lifetime_idx + 1) % tire_effects.TRACK_LIFETIME_OPTIONS.size()
			tire_effects.set_tracks_lifetime_idx(tracks_lifetime_idx)
			_save_persistent_settings()
			_refresh_settings_labels()
		)
		tab_graphics.add_child(btn_tracks_lifetime)

	# Quick 1-tap Slow-Mo toggle right beside SlowMo selector in monolithic TopBar
	if quick_slowmo_btn == null and slowmo_btn != null and slowmo_btn.get_parent() != null:
		quick_slowmo_btn = Button.new()
		quick_slowmo_btn.name = "BtnQuickSlowMo"
		quick_slowmo_btn.text = "SLO"
		quick_slowmo_btn.focus_mode = Control.FOCUS_NONE
		quick_slowmo_btn.custom_minimum_size = Vector2(54, 44)
		quick_slowmo_btn.add_theme_font_size_override("font_size", 14)
		RixofUI.apply_mono(quick_slowmo_btn, true)
		_style_topbar_btn(quick_slowmo_btn, false, false)
		quick_slowmo_btn.pressed.connect(func(): toggle_quick_slowmo())
		var ahb := slowmo_btn.get_parent()
		ahb.add_child(quick_slowmo_btn)
		ahb.move_child(quick_slowmo_btn, slowmo_btn.get_index())
		_rebuild_topbar_separators()

	# Touch Steering Wheel + Tilt indicator inside left_pad (swapped cleanly by steering_mode!)
	if touch_steering_wheel == null and left_pad != null:
		touch_steering_wheel = TOUCH_WHEEL_SCRIPT.new()
		touch_steering_wheel.name = "TouchSteeringWheel"
		touch_steering_wheel.custom_minimum_size = Vector2(236, 236)
		touch_steering_wheel.visible = false
		left_pad.add_child(touch_steering_wheel)
	if tilt_indicator_panel == null and left_pad != null:
		tilt_indicator_panel = PanelContainer.new()
		tilt_indicator_panel.name = "TiltIndicatorPanel"
		tilt_indicator_panel.custom_minimum_size = Vector2(176, 44)
		tilt_indicator_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
		tilt_indicator_panel.visible = false
		_style_panel(tilt_indicator_panel, Color(0.07, 0.09, 0.13, 0.86), Color(0.28, 0.34, 0.44, 0.72), 10, 10, 6, 1)
		var tvb := VBoxContainer.new()
		tvb.mouse_filter = Control.MOUSE_FILTER_IGNORE
		tvb.add_theme_constant_override("separation", 4)
		tilt_indicator_panel.add_child(tvb)
		var tlbl := Label.new()
		tlbl.text = "TILT STEER"
		tlbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		tlbl.add_theme_font_size_override("font_size", 10)
		tlbl.add_theme_color_override("font_color", Color(0.76, 0.82, 0.90))
		tlbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		tvb.add_child(tlbl)
		var track_c := Control.new()
		track_c.custom_minimum_size = Vector2(150, 10)
		track_c.mouse_filter = Control.MOUSE_FILTER_IGNORE
		tvb.add_child(track_c)
		var track_bg := ColorRect.new()
		track_bg.color = Color(0.16, 0.20, 0.26, 0.95)
		track_bg.set_anchors_preset(Control.PRESET_FULL_RECT)
		track_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
		track_c.add_child(track_bg)
		tilt_indicator_bar = ColorRect.new()
		tilt_indicator_bar.color = Color(0.95, 0.44, 0.14, 0.98)
		tilt_indicator_bar.size = Vector2(14, 10)
		tilt_indicator_bar.position = Vector2(68, 0)
		tilt_indicator_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
		track_c.add_child(tilt_indicator_bar)
		left_pad.add_child(tilt_indicator_panel)

	_build_photo_mode_overlay()
	sim_node.set_fire_enabled(fire_enabled)
	tire_effects.set_tracks_lifetime_idx(tracks_lifetime_idx)
	if btn_time_of_day == null and tab_graphics != null:
		btn_time_of_day = Button.new()
		btn_time_of_day.name = "BtnTimeOfDay"
		btn_time_of_day.custom_minimum_size = Vector2(0, 44)
		btn_time_of_day.add_theme_font_size_override("font_size", 14)
		btn_time_of_day.text = "TIME OF DAY: " + _time_of_day_text()
		_style_button(btn_time_of_day, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_time_of_day.pressed.connect(func():
			set_time_of_day((time_of_day + 1) % 3)
		)
		tab_graphics.add_child(btn_time_of_day)
	if btn_reflections == null and tab_graphics != null:
		btn_reflections = Button.new()
		btn_reflections.name = "BtnReflections"
		btn_reflections.custom_minimum_size = Vector2(0, 44)
		btn_reflections.add_theme_font_size_override("font_size", 14)
		btn_reflections.text = "REFLECTIONS: " + REFLECT_MIRROR_LABELS[clampi(reflections_quality, 0, 3)]
		_style_button(btn_reflections, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_reflections.pressed.connect(func():
			reflections_quality = (reflections_quality + 1) % 4
			_probe_force_refresh = true
			_sync_gfx_preset_state()
			_apply_graphics_settings()
			_save_persistent_settings()
			_refresh_settings_labels()
		)
		tab_graphics.add_child(btn_reflections)
	if btn_mirrors == null and tab_graphics != null:
		btn_mirrors = Button.new()
		btn_mirrors.name = "BtnMirrors"
		btn_mirrors.custom_minimum_size = Vector2(0, 44)
		btn_mirrors.add_theme_font_size_override("font_size", 14)
		btn_mirrors.text = "MIRRORS: " + REFLECT_MIRROR_LABELS[clampi(mirrors_quality, 0, 3)]
		_style_button(btn_mirrors, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_mirrors.pressed.connect(func():
			mirrors_quality = (mirrors_quality + 1) % 4
			_sync_gfx_preset_state()
			_apply_graphics_settings()
			_save_persistent_settings()
			_refresh_settings_labels()
		)
		tab_graphics.add_child(btn_mirrors)
	if btn_light_shadow_dist == null and tab_graphics != null:
		var lhdr := Label.new()
		lhdr.text = "ADVANCED LIGHTING"
		lhdr.add_theme_font_size_override("font_size", 13)
		lhdr.add_theme_color_override("font_color", Color(0.98, 0.56, 0.24))
		tab_graphics.add_child(lhdr)

		btn_light_shadow_dist = Button.new()
		btn_light_shadow_dist.name = "BtnLightShadowDist"
		btn_light_shadow_dist.custom_minimum_size = Vector2(0, 44)
		btn_light_shadow_dist.add_theme_font_size_override("font_size", 14)
		_style_button(btn_light_shadow_dist, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_light_shadow_dist.pressed.connect(func():
			light_shadow_dist_idx = (light_shadow_dist_idx + 1) % 3
			_apply_graphics_settings()
			_save_persistent_settings()
			_refresh_settings_labels()
		)
		tab_graphics.add_child(btn_light_shadow_dist)

		btn_light_headlights = Button.new()
		btn_light_headlights.name = "BtnLightHeadlights"
		btn_light_headlights.custom_minimum_size = Vector2(0, 44)
		btn_light_headlights.add_theme_font_size_override("font_size", 14)
		_style_button(btn_light_headlights, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_light_headlights.pressed.connect(func():
			light_dynamic_headlights = not light_dynamic_headlights
			_update_road_headlights()
			_save_persistent_settings()
			_refresh_settings_labels()
		)
		tab_graphics.add_child(btn_light_headlights)

		btn_light_bloom = Button.new()
		btn_light_bloom.name = "BtnLightBloom"
		btn_light_bloom.custom_minimum_size = Vector2(0, 44)
		btn_light_bloom.add_theme_font_size_override("font_size", 14)
		_style_button(btn_light_bloom, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_light_bloom.pressed.connect(func():
			light_bloom_enabled = not light_bloom_enabled
			_apply_graphics_settings()
			_save_persistent_settings()
			_refresh_settings_labels()
		)
		tab_graphics.add_child(btn_light_bloom)

		btn_gfx_scratches = Button.new()
		btn_gfx_scratches.name = "BtnGfxScratches"
		btn_gfx_scratches.custom_minimum_size = Vector2(0, 44)
		btn_gfx_scratches.add_theme_font_size_override("font_size", 14)
		_style_button(btn_gfx_scratches, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		_attach_beta_badge(btn_gfx_scratches, "BETA")
		btn_gfx_scratches.pressed.connect(func():
			scratches_enabled = not scratches_enabled
			_apply_graphics_settings()
			_save_persistent_settings()
			_refresh_settings_labels()
		)
		tab_graphics.add_child(btn_gfx_scratches)

		var tod_card := PanelContainer.new()
		_style_panel(tod_card, Color(0.11, 0.14, 0.19, 0.90), Color(0.24, 0.30, 0.38, 0.55), 10, 14, 10, 1)
		tab_graphics.add_child(tod_card)
		var tod_vb := VBoxContainer.new()
		tod_vb.add_theme_constant_override("separation", 6)
		tod_card.add_child(tod_vb)
		lbl_time_of_day = Label.new()
		lbl_time_of_day.text = Loc.tr_text("CLOCK: " + LIGHTING.format_clock(time_hours))
		lbl_time_of_day.add_theme_font_size_override("font_size", 14)
		tod_vb.add_child(lbl_time_of_day)
		slider_time_of_day = HSlider.new()
		slider_time_of_day.name = "SliderTimeOfDay"
		slider_time_of_day.min_value = 0.0
		slider_time_of_day.max_value = 23.75
		slider_time_of_day.step = 0.25
		slider_time_of_day.value = time_hours
		slider_time_of_day.custom_minimum_size = Vector2(0, 28)
		slider_time_of_day.value_changed.connect(func(v: float):
			set_time_hours(v)
		)
		tod_vb.add_child(slider_time_of_day)
		btn_time_flow = Button.new()
		btn_time_flow.name = "BtnTimeFlow"
		btn_time_flow.custom_minimum_size = Vector2(0, 40)
		btn_time_flow.add_theme_font_size_override("font_size", 14)
		btn_time_flow.text = Loc.tr_text("TIME FLOW: " + ("ON" if time_flow_enabled else "OFF"))
		_style_button(btn_time_flow, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_time_flow.pressed.connect(func():
			time_flow_enabled = not time_flow_enabled
			_time_flow_accum = 0.0
			_save_persistent_settings()
			_refresh_settings_labels()
		)
		tod_vb.add_child(btn_time_flow)

		var exp_card := PanelContainer.new()
		_style_panel(exp_card, Color(0.11, 0.14, 0.19, 0.90), Color(0.24, 0.30, 0.38, 0.55), 10, 14, 10, 1)
		tab_graphics.add_child(exp_card)
		var exp_vb := VBoxContainer.new()
		exp_vb.add_theme_constant_override("separation", 6)
		exp_card.add_child(exp_vb)
		lbl_light_exposure = Label.new()
		lbl_light_exposure.text = "EXPOSURE / BRIGHTNESS: %d%%" % int(round(light_exposure_scale * 100.0))
		lbl_light_exposure.add_theme_font_size_override("font_size", 14)
		exp_vb.add_child(lbl_light_exposure)
		slider_light_exposure = HSlider.new()
		slider_light_exposure.name = "SliderLightExposure"
		slider_light_exposure.min_value = 0.70
		slider_light_exposure.max_value = 1.35
		slider_light_exposure.step = 0.05
		slider_light_exposure.value = light_exposure_scale
		slider_light_exposure.custom_minimum_size = Vector2(0, 28)
		slider_light_exposure.value_changed.connect(func(v: float):
			light_exposure_scale = clampf(v, 0.70, 1.35)
			_apply_graphics_settings()
			_save_persistent_settings()
			_refresh_settings_labels()
		)
		exp_vb.add_child(slider_light_exposure)

	if btn_audio_acoustics == null and tab_audio != null:
		btn_audio_acoustics = Button.new()
		btn_audio_acoustics.name = "BtnAudioAcoustics"
		btn_audio_acoustics.custom_minimum_size = Vector2(0, 44)
		btn_audio_acoustics.add_theme_font_size_override("font_size", 14)
		_style_button(btn_audio_acoustics, Color(0.16, 0.19, 0.25, 0.94), Color(0.23, 0.28, 0.36, 0.98), 8)
		btn_audio_acoustics.pressed.connect(func():
			audio_acoustics_enabled = not audio_acoustics_enabled
			if vehicle_audio != null and not audio_acoustics_enabled and vehicle_audio.has_method("update_acoustics"):
				vehicle_audio.update_acoustics(false, 0.0, 0.0, 5.0, 1.0)
			_save_persistent_settings()
			_refresh_settings_labels()
		)
		tab_audio.add_child(btn_audio_acoustics)

	_setup_settings_scroll()
	_select_settings_tab(active_settings_tab)
	_apply_analog_pedals_mode()

func _apply_analog_pedals_mode() -> void:
	if btn_gas != null:
		var gv := btn_gas.get_node_or_null("VBox")
		if gv != null:
			gv.visible = not analog_pedals
	if btn_brake != null:
		var bv := btn_brake.get_node_or_null("VBox")
		if bv != null:
			bv.visible = not analog_pedals
	if analog_gas_pedal != null:
		analog_gas_pedal.visible = analog_pedals
	if analog_brake_pedal != null:
		analog_brake_pedal.visible = analog_pedals

func set_language(code: String) -> void:
	language_code = "ru" if code.to_lower().begins_with("ru") else "en"
	_save_persistent_settings()
	apply_language_live()

func apply_language_live() -> void:
	Loc.set_lang(language_code)
	_refresh_settings_labels()
	if not TERRAIN_CATALOG.is_empty() or not VEHICLE_CATALOG.is_empty():
		_build_selector_cards()
	if has_method("_refresh_vehicle_panel"):
		_refresh_vehicle_panel()
	if has_method("_refresh_signals_ui"):
		_refresh_signals_ui()
	if slowmo_label != null:
		slowmo_label.text = Loc.tr_text("TIME SCALE  |  %.2fx" % time_scale)
	Loc.apply_tree(self)
	if radial_menu != null:
		radial_menu.queue_redraw()
	if mod_hub_ui != null and mod_hub_ui.has_method("refresh_localization"):
		mod_hub_ui.refresh_localization()
	if mp_ui != null and mp_ui.has_method("refresh_localization"):
		mp_ui.refresh_localization()
	if about_ui != null:
		about_ui.refresh_localization()
	if configurator_ui != null:
		Loc.apply_tree(configurator_ui)

func _refresh_settings_labels() -> void:
	sens_val_label.text = "%.1fx" % steering_sensitivity
	scale_val_label.text = ("AUTO (%.2fx)" % ui_scale_effective) if ui_scale_auto else ("%.2fx" % ui_scale_manual)
	vol_val_label.text = "%d%%" % int(round(sound_volume * 100.0))
	if absf(vol_slider.value - sound_volume * 100.0) > 0.5:
		vol_slider.value = sound_volume * 100.0
	if btn_language != null:
		btn_language.text = "ЯЗЫК: РУССКИЙ" if language_code == "ru" else "LANGUAGE: ENGLISH"
	btn_gearbox_mode.text = "GEARBOX: " + ("MANUAL + CLUTCH" if gearbox_mode == 2 else "AUTOMATIC")
	btn_auto_start.text = "AUTO-START ENGINE: " + ("ON" if auto_start_engine else "OFF")
	if btn_analog_pedals != null:
		btn_analog_pedals.text = "ANALOG GAS & BRAKE: " + ("ON" if analog_pedals else "OFF")
	if _edge_margin_lbl != null:
		_edge_margin_lbl.text = "%d px" % int(round(hud_edge_margin))
	if btn_camera_style != null:
		btn_camera_style.text = "CAMERA: " + ("STATIC" if camera_static else "DYNAMIC")
	if btn_cam_auto_return != null:
		btn_cam_auto_return.text = "CAMERA AUTO-RETURN: " + ("ON" if cam_auto_return else "OFF")
	if btn_cam_reverse_look != null:
		btn_cam_reverse_look.text = "REVERSE LOOK CAMERA: " + ("ON" if cam_reverse_look else "OFF")
	if btn_node_grab_mesh != null:
		btn_node_grab_mesh.text = "NODE GRABBER MESH: " + ("ON" if node_grab_mesh_visible else "OFF")
	if btn_live_repair != null:
		btn_live_repair.text = "LIVE REPAIR: " + ("ON" if live_repair_enabled else "OFF")
	if btn_steering_mode != null:
		btn_steering_mode.text = "STEERING: " + STEERING_MODE_LABELS[clampi(steering_mode, 0, STEERING_MODE_LABELS.size() - 1)]
	if btn_fire_enabled != null:
		btn_fire_enabled.text = "VEHICLE FIRE & EXPLOSIONS: " + ("ON" if fire_enabled else "OFF")
	if btn_show_fps != null:
		btn_show_fps.text = "FPS COUNTER: " + ("ON" if show_fps_counter else "OFF")
	if btn_show_vehicle_name != null:
		btn_show_vehicle_name.text = "VEHICLE NAME HUD: " + ("ON" if show_vehicle_name else "OFF")
	if btn_show_damage_counter != null:
		btn_show_damage_counter.text = "DAMAGE COUNTER: " + ("ON" if show_damage_counter else "OFF")
	if btn_cockpit_gauges != null:
		btn_cockpit_gauges.text = "COCKPIT HUD GAUGES: " + ("ON" if show_cockpit_hud_gauges else "OFF")
	if btn_photo_watermark != null:
		btn_photo_watermark.text = "PHOTO WATERMARK: " + ("ON" if photo_watermark_enabled else "OFF")
	if btn_tracks_lifetime != null:
		btn_tracks_lifetime.text = "TRACKS & FLUIDS LIFETIME: " + tire_effects.TRACK_LIFETIME_LABELS[clampi(tracks_lifetime_idx, 0, tire_effects.TRACK_LIFETIME_LABELS.size() - 1)]
	if photo_btn_wm != null:
		photo_btn_wm.text = "WATERMARK: " + ("ON" if photo_watermark_enabled else "OFF")
	if btn_time_of_day != null:
		btn_time_of_day.text = "TIME OF DAY: " + _time_of_day_text()
	if lbl_time_of_day != null:
		lbl_time_of_day.text = Loc.tr_text("CLOCK: " + LIGHTING.format_clock(time_hours))
	if slider_time_of_day != null and absf(slider_time_of_day.value - time_hours) > 0.01:
		slider_time_of_day.set_value_no_signal(time_hours)
	if btn_time_flow != null:
		btn_time_flow.text = Loc.tr_text("TIME FLOW: " + ("ON" if time_flow_enabled else "OFF"))
	if btn_reflections != null:
		btn_reflections.text = "REFLECTIONS: " + REFLECT_MIRROR_LABELS[clampi(reflections_quality, 0, 3)]
	if btn_mirrors != null:
		btn_mirrors.text = "MIRRORS: " + REFLECT_MIRROR_LABELS[clampi(mirrors_quality, 0, 3)]
	if lbl_fov_ext != null:
		lbl_fov_ext.text = "EXTERIOR FOV: %d°" % int(round(camera_fov_exterior))
	if slider_fov_ext != null and absf(slider_fov_ext.value - camera_fov_exterior) > 0.5:
		slider_fov_ext.set_value_no_signal(camera_fov_exterior)
	if lbl_fov_fpv != null:
		lbl_fov_fpv.text = "COCKPIT (FPV) FOV: %d°" % int(round(camera_fov_cockpit))
	if slider_fov_fpv != null and absf(slider_fov_fpv.value - camera_fov_cockpit) > 0.5:
		slider_fov_fpv.set_value_no_signal(camera_fov_cockpit)
	if btn_light_shadow_dist != null:
		const SD_LABELS := ["NEAR", "MEDIUM", "FAR"]
		btn_light_shadow_dist.text = "SHADOW DISTANCE: " + SD_LABELS[clampi(light_shadow_dist_idx, 0, 2)]
	if btn_light_headlights != null:
		btn_light_headlights.text = "DYNAMIC HEADLIGHTS: " + ("ON" if light_dynamic_headlights else "OFF")
	if btn_light_bloom != null:
		btn_light_bloom.text = "BLOOM / GLOW: " + ("ON" if light_bloom_enabled else "OFF")
	if btn_gfx_scratches != null:
		btn_gfx_scratches.text = "UNIVERSAL SCRATCHES: " + ("ON" if scratches_enabled else "OFF")
	if lbl_light_exposure != null:
		lbl_light_exposure.text = "EXPOSURE / BRIGHTNESS: %d%%" % int(round(light_exposure_scale * 100.0))
	if slider_light_exposure != null and absf(slider_light_exposure.value - light_exposure_scale) > 0.01:
		slider_light_exposure.set_value_no_signal(light_exposure_scale)
	if btn_audio_acoustics != null:
		btn_audio_acoustics.text = "3D CABIN & DISTANCE ACOUSTICS: " + ("ON" if audio_acoustics_enabled else "OFF")
	if btn_frame_limit != null:
		btn_frame_limit.text = _frame_limit_label()
	_apply_analog_pedals_mode()
	btn_gfx_preset.text = "QUALITY PRESET: " + GFX_PRESET_LABELS[clampi(gfx_preset, 0, GFX_PRESET_LABELS.size() - 1)]
	btn_render_scale.text = "RENDER SCALE: " + RENDER_SCALE_LABELS[clampi(render_scale_idx, 0, RENDER_SCALE_LABELS.size() - 1)]
	btn_dynamic_resolution.text = "DYNAMIC RESOLUTION: " + ("OFF" if dynamic_target_fps == 0 else "%d FPS" % dynamic_target_fps)
	btn_anti_aliasing.text = "ANTI-ALIASING: " + AA_LABELS[clampi(aa_mode, 0, AA_LABELS.size() - 1)]
	btn_shadows.text = "SHADOWS: " + SHADOW_LABELS[clampi(shadow_quality, 0, SHADOW_LABELS.size() - 1)]
	btn_view_dist.text = "VIEW DISTANCE: " + VIEW_DIST_LABELS[clampi(view_distance_idx, 0, VIEW_DIST_LABELS.size() - 1)]
	btn_beam_mode.text = "SKELETON: " + OVERLAY_MODES[overlay_mode]
	const QNAMES := ["OFF", "LOW", "MEDIUM", "HIGH"]
	btn_tire_smoke.text = "TIRE SMOKE: " + QNAMES[clampi(tire_smoke_quality, 0, 3)]
	btn_skidmarks.text = "SKIDMARKS: " + QNAMES[clampi(skidmarks_quality, 0, 3)]
	_update_touch_controls_visibility()
	_refresh_gamepad_labels()
	_refresh_pc_controls_labels()
	cam_btn.text = "ORBIT" if camera_mode == View.ORBIT else "FREE CAM"
	if camera_mode == View.COCKPIT:
		cam_btn.text = "FPV" if cockpit_index == 0 else "CAM %d" % (cockpit_index + 1)
	elif camera_mode == View.DUMMY:
		cam_btn.text = "DUMMY"
	elif camera_mode == View.RAIL:
		cam_btn.text = "RAIL"

	var v_cnt := sim_node.get_vehicle_count()
	var a_idx := sim_node.get_active_vehicle_index()
	switch_car_btn.visible = (v_cnt > 1)
	switch_car_btn.text = "CAR %d/%d" % [a_idx + 1, v_cnt]
	_sync_topbar_separators_visibility()

	_update_gauge_cluster_visibility()
	_update_status_pill_display()
	_update_vehicle_lod_visibility()
	if radial_menu.visible:
		_sync_radial_state()
	if commands_panel.visible:
		_rebuild_commands_panel()
	if settings_panel != null:
		Loc.apply_tree(settings_panel)
	if hud_root != null:
		Loc.apply_tree(hud_root)

func _set_app_state(new_state: AppState) -> void:
	app_state = new_state
	if dynamic_target_fps > 0 and app_state != AppState.PLAYING:
		_reset_dynamic_resolution()
	active_touches.clear()
	_orbit_touch_positions.clear()
	_pinch_prev_dist = 0.0
	_ui_scroll_target = null
	_ui_scroll_touch_id = -999
	_ui_scroll_accum = 0.0
	_touch_clutch_id = -999
	_touch_clutch_val = 0.0
	_touch_gas_id = -999
	_touch_gas_val = 0.0
	_touch_brake_id = -999
	_touch_brake_val = 0.0
	_joystick_touch_id = -999
	if fc_joystick != null: fc_joystick.release()
	if mv_joystick != null: mv_joystick.release()
	radial_menu.visible = false
	slowmo_dropdown.visible = false
	signals_dropdown.visible = false
	if app_state != AppState.PLAYING:
		commands_panel.visible = false
		vehicle_panel.visible = false
		if couplers_panel != null:
			couplers_panel.visible = false
		if tyres_panel != null:
			tyres_panel.visible = false
		if _gas_prompt_panel != null:
			_gas_prompt_panel.visible = false
		_update_couplers_panel_and_3d_markers(0.0)
	menu_nav.clear()
	get_viewport().gui_release_focus()
	main_menu_panel.visible = (app_state == AppState.MENU)
	map_selector_panel.visible = (app_state == AppState.MAP_SELECT)
	vehicle_selector_panel.visible = (app_state == AppState.VEHICLE_SELECT)
	if mods_panel != null:
		var opening_mods := (app_state == AppState.MODS) and not mods_panel.visible
		mods_panel.visible = (app_state == AppState.MODS)
		if opening_mods and mod_hub_ui != null:
			mod_hub_ui.on_opened()
	if mp_ui != null:
		var opening_mp: bool = (app_state == AppState.MULTIPLAYER) and not mp_ui.visible
		mp_ui.visible = (app_state == AppState.MULTIPLAYER)
		if opening_mp:
			mp_ui.set_terrains(TERRAIN_CATALOG)
			mp_ui.on_opened()
			call_deferred("_enforce_mp_neutral_borders", mp_ui)
	if about_ui != null:
		var opening_about := (app_state == AppState.ABOUT) and not about_ui.visible
		about_ui.visible = (app_state == AppState.ABOUT)
		if opening_about:
			about_ui.on_opened()
	settings_panel.visible = (app_state == AppState.SETTINGS)
	if app_state == AppState.SETTINGS and settings_panel != null:
		var bg_a: float = 0.78 if (return_state in [AppState.PLAYING, AppState.PAUSED] and active_settings_tab in [1, 5]) else 0.92
		_style_panel(settings_panel, RixofUI.graphite(bg_a), Color.TRANSPARENT, 2, 24, 20, 0)
	pause_panel.visible = (app_state == AppState.PAUSED)
	hud_root.visible = (app_state == AppState.PLAYING)
	var is_paused := (app_state != AppState.PLAYING) or move_vehicle_mode or physics_frozen
	sim_node.set_paused(is_paused)
	vehicle_audio.set_paused(is_paused)
	_refresh_settings_labels()
	_update_node_grab_hud_pill()
	if using_gamepad_hud:
		_focus_menu_entry.call_deferred()

func _focus_menu_entry() -> void:
	var scope := _menu_scope()
	if not scope: return
	var grid: GridContainer = vehicle_grid if scope == vehicle_selector_panel else map_grid if scope == map_selector_panel else null
	if grid and grid.get_child_count():
		menu_nav.focus_first(grid)
	else:
		menu_nav.focus_first(scope)

func _hit_pad(pos: Vector2) -> String:
	if is_walking:
		if walk_joystick != null and walk_joystick.visible and walk_joystick.get_global_rect().has_point(pos): return "walk_stick"
		if walk_btn_jump != null and walk_btn_jump.visible and walk_btn_jump.get_global_rect().has_point(pos): return "walk_jump"
		return "orbit"
	if move_vehicle_mode:
		if mv_joystick != null and mv_joystick.get_global_rect().has_point(pos): return "mv_stick"
		if mv_btn_up != null and mv_btn_up.get_global_rect().has_point(pos): return "mv_up"
		if mv_btn_down != null and mv_btn_down.get_global_rect().has_point(pos): return "mv_down"
		if mv_btn_rot_l != null and mv_btn_rot_l.get_global_rect().has_point(pos): return "mv_rot_l"
		if mv_btn_rot_r != null and mv_btn_rot_r.get_global_rect().has_point(pos): return "mv_rot_r"
		return "orbit"
	if camera_mode == View.FREE:
		if fc_joystick != null and fc_joystick.get_global_rect().has_point(pos): return "fc_stick"
		if fc_btn_up != null and fc_btn_up.get_global_rect().has_point(pos): return "fc_up"
		if fc_btn_down != null and fc_btn_down.get_global_rect().has_point(pos): return "fc_down"
		return "orbit"
	if left_pad.visible:
		if steering_mode == 1 and touch_steering_wheel != null and touch_steering_wheel.visible and touch_steering_wheel.get_global_rect().has_point(pos):
			return "wheel"
		if btn_steer_left.visible and btn_steer_left.get_global_rect().has_point(pos): return "left"
		if btn_steer_right.visible and btn_steer_right.get_global_rect().has_point(pos): return "right"
	if btn_handbrake.visible and btn_handbrake.get_global_rect().has_point(pos): return "handbrake"
	if btn_clutch.visible and btn_clutch.get_global_rect().has_point(pos): return "clutch"
	if right_pad.visible:
		if btn_gas.get_global_rect().has_point(pos): return "gas"
		if btn_brake.get_global_rect().has_point(pos): return "brake"
	if btn_reverse.visible and btn_reverse.get_global_rect().has_point(pos): return "reverse"
	return "orbit"

func _point_in_top_pills(pos: Vector2) -> bool:
	if configurator_ui != null and configurator_ui.visible and configurator_ui.get_global_rect().has_point(pos):
		return true
	if is_walking and walk_overlay != null and walk_overlay.visible:
		if walk_btn_enter != null and walk_btn_enter.visible and walk_btn_enter.get_global_rect().has_point(pos): return true
		if walk_btn_sprint != null and walk_btn_sprint.visible and walk_btn_sprint.get_global_rect().has_point(pos): return true
		for hb in _walk_handle_buttons:
			if is_instance_valid(hb) and hb.visible and hb.get_global_rect().has_point(pos):
				return true
	if slowmo_dropdown.visible and slowmo_dropdown.get_global_rect().has_point(pos):
		return true
	if signals_dropdown.visible and signals_dropdown.get_global_rect().has_point(pos):
		return true
	if vehicle_panel.visible and vehicle_panel.get_global_rect().has_point(pos):
		return true
	if commands_panel.visible and commands_panel.get_global_rect().has_point(pos):
		return true
	if couplers_panel != null and couplers_panel.visible and couplers_panel.get_global_rect().has_point(pos):
		return true
	if tyres_panel != null and tyres_panel.visible and tyres_panel.get_global_rect().has_point(pos):
		return true
	if dummies_panel != null and dummies_panel.visible and dummies_panel.get_global_rect().has_point(pos):
		return true
	if _gas_prompt_panel != null and _gas_prompt_panel.visible and _gas_prompt_panel.get_global_rect().has_point(pos):
		return true
	if move_vehicle_mode and mv_action_bar != null and mv_action_bar.get_global_rect().has_point(pos):
		return true
	if photo_mode_active and photo_overlay != null and photo_overlay.visible:
		var bar := photo_overlay.get_node_or_null("PhotoBar") as Control
		if bar != null and bar.get_global_rect().has_point(pos):
			return true
	if camera_mode == View.FREE and freecam_overlay != null and freecam_overlay.visible:
		if fc_btn_speed != null and fc_btn_speed.get_global_rect().has_point(pos): return true
		if fc_btn_photo != null and fc_btn_photo.get_global_rect().has_point(pos): return true
		if fc_btn_tp_car != null and fc_btn_tp_car.get_global_rect().has_point(pos): return true
		if fc_btn_return != null and fc_btn_return.get_global_rect().has_point(pos): return true
	if mp_ui != null and mp_ui.is_point_inside_ingame_ui(pos):
		return true
	return (status_pill.visible and status_pill.get_global_rect().has_point(pos)) or (action_pill.visible and action_pill.get_global_rect().has_point(pos))

func _handle_gamepad_ignition_button() -> void:
	var has_pwr: bool = sim_node.has_ignition_contact()
	var eng_on: bool = sim_node.is_engine_running()
	if not has_pwr:
		sim_node.set_ignition_contact(true)
	elif not eng_on:
		sim_node.set_starter(true)
		vehicle_audio.play_starter()
	else:
		sim_node.stop_engine_keep_power()
		vehicle_audio.stop_engine_audio()
	if vehicle_panel.visible:
		_refresh_vehicle_panel()

func _find_scroll_container_at(pos: Vector2) -> ScrollContainer:
	var cands: Array = []
	if app_state == AppState.VEHICLE_SELECT and vehicle_selector_panel.visible:
		cands.append(vehicle_scroll)
	elif app_state == AppState.MAP_SELECT and map_selector_panel.visible:
		cands.append(map_scroll)
	elif app_state == AppState.MODS and mods_panel != null and mods_panel.visible:
		if mod_hub_ui != null:
			var msc := mod_hub_ui.get_active_scroll()
			if msc != null:
				cands.append(msc)
		elif mods_scroll != null:
			cands.append(mods_scroll)
	elif app_state == AppState.MULTIPLAYER and mp_ui != null and mp_ui.visible:
		var mpsc: ScrollContainer = mp_ui.get_active_scroll()
		if mpsc != null:
			cands.append(mpsc)
	elif app_state == AppState.ABOUT and about_ui != null and about_ui.visible:
		cands.append(about_ui.get_active_scroll())
	elif app_state == AppState.SETTINGS and settings_panel.visible:
		if _tab_gameplay_scroll != null and _tab_gameplay_scroll.visible:
			cands.append(_tab_gameplay_scroll)
		if _tab_camera_scroll != null and _tab_camera_scroll.visible:
			cands.append(_tab_camera_scroll)
		if _tab_graphics_scroll != null and _tab_graphics_scroll.visible:
			cands.append(_tab_graphics_scroll)
		if _tab_audio_scroll != null and _tab_audio_scroll.visible:
			cands.append(_tab_audio_scroll)
		if tab_gamepad != null and tab_gamepad.visible:
			cands.append(tab_gamepad)
		if tab_controls != null and tab_controls.visible:
			cands.append(tab_controls)
	elif app_state == AppState.PLAYING:
		if commands_panel.visible:
			cands.append(commands_scroll)
		if couplers_panel != null and couplers_panel.visible:
			cands.append(couplers_scroll)
		if tyres_panel != null and tyres_panel.visible and tyres_scroll != null:
			cands.append(tyres_scroll)
	for sc in cands:
		if sc != null and is_instance_valid(sc) and (sc as ScrollContainer).is_visible_in_tree():
			if (sc as ScrollContainer).get_global_rect().has_point(pos):
				return sc as ScrollContainer
	return null

func _menu_scope() -> Control:
	if is_instance_valid(gauge_editor):
		return gauge_editor
	if mod_download_manager and mod_download_manager.drawer_panel and mod_download_manager.drawer_panel.is_visible_in_tree():
		return mod_download_manager.drawer_panel
	match app_state:
		AppState.MENU: return main_menu_panel
		AppState.MAP_SELECT: return map_selector_panel
		AppState.VEHICLE_SELECT: return vehicle_selector_panel
		AppState.PAUSED: return pause_panel
		AppState.SETTINGS: return settings_panel
		AppState.ABOUT: return about_ui
		AppState.MODS:
			if mod_hub_ui._confirm_backdrop and mod_hub_ui._confirm_backdrop.visible:
				return mod_hub_ui._confirm_backdrop
			return mods_panel
		AppState.MULTIPLAYER:
			if mp_ui != null and mp_ui._nick_backdrop and mp_ui._nick_backdrop.visible:
				return mp_ui._nick_backdrop
			if mp_ui != null and mp_ui._pw_backdrop and mp_ui._pw_backdrop.visible:
				return mp_ui._pw_backdrop
			return mp_ui
	if not radial_menu.visible:
		for panel in [commands_panel, vehicle_panel, couplers_panel, slowmo_dropdown, signals_dropdown]:
			if is_instance_valid(panel) and panel.is_visible_in_tree():
				return panel
	return null

func _menu_back(scope: Control) -> void:
	if scope == gauge_editor:
		_close_hud_layout_editor()
	elif mod_download_manager and scope == mod_download_manager.drawer_panel:
		mod_download_manager.toggle_drawer()
	elif app_state == AppState.MODS:
		if scope == mod_hub_ui._confirm_backdrop: scope.hide()
		elif mod_hub_ui.detail_view_root.visible: mod_hub_ui._show_list_view()
		else: _set_app_state(return_state)
	elif app_state == AppState.MULTIPLAYER:
		if mp_ui != null and scope == mp_ui._nick_backdrop:
			scope.hide()
			if not mp_nickname_set: _set_app_state(return_state)
		elif mp_ui != null and scope == mp_ui._pw_backdrop: scope.hide()
		else: _set_app_state(return_state)
	elif app_state == AppState.VEHICLE_SELECT: btn_vehicle_back.pressed.emit()
	elif app_state == AppState.MAP_SELECT: btn_map_back.pressed.emit()
	elif app_state == AppState.SETTINGS: settings_back_btn.pressed.emit()
	elif app_state == AppState.ABOUT: _set_app_state(AppState.MENU)
	elif app_state == AppState.PAUSED: _set_app_state(AppState.PLAYING)
	elif app_state == AppState.PLAYING: scope.hide()

func _menu_input(event: InputEvent) -> bool:
	if not (event is InputEventJoypadMotion or event is InputEventJoypadButton or event is InputEventKey):
		return false
	var scope := _menu_scope()
	if not scope:
		return false
	if event is InputEventKey:
		if event.keycode == KEY_ESCAPE and event.pressed and not event.echo:
			_menu_back(scope)
			return true
		if event.pressed and event.keycode in [KEY_LEFT, KEY_RIGHT, KEY_UP, KEY_DOWN, KEY_TAB, KEY_ENTER]:
			var owner := get_viewport().gui_get_focus_owner()
			if owner == null or not scope.is_ancestor_of(owner):
				_focus_menu_entry()
				return true
		return false
	if event is InputEventJoypadMotion:
		if absf(event.axis_value) > 0.35: _set_using_gamepad_hud(true)
		menu_nav.motion(scope, event)
		return true
	if scope == mods_panel and event.button_index in [JOY_BUTTON_LEFT_SHOULDER, JOY_BUTTON_RIGHT_SHOULDER]:
		return false
	_set_using_gamepad_hud(true)
	_ui_scroll_accum = 0
	if event.button_index in [JOY_BUTTON_A, JOY_BUTTON_X]:
		menu_nav.accept(scope, event.pressed)
	elif event.pressed:
		match event.button_index:
			JOY_BUTTON_DPAD_UP: menu_nav.move(scope, Vector2.UP)
			JOY_BUTTON_DPAD_DOWN: menu_nav.move(scope, Vector2.DOWN)
			JOY_BUTTON_DPAD_LEFT: menu_nav.move(scope, Vector2.LEFT)
			JOY_BUTTON_DPAD_RIGHT: menu_nav.move(scope, Vector2.RIGHT)
			JOY_BUTTON_B: _menu_back(scope)
			JOY_BUTTON_START:
				if app_state == AppState.PAUSED: _set_app_state(AppState.PLAYING)
			JOY_BUTTON_LEFT_SHOULDER, JOY_BUTTON_RIGHT_SHOULDER:
				if app_state == AppState.VEHICLE_SELECT and garage_showing_configs:
					var action := btn_vehicle_spawn_new if event.button_index == JOY_BUTTON_RIGHT_SHOULDER else btn_vehicle_replace
					action.grab_focus()
	return true

func _input(event: InputEvent) -> void:
	if not _startup_ready:
		return
	if event is InputEventKey and event.keycode == KEY_SPACE and not event.pressed and keyboard_handbrake:
		sim_node.set_parking_brake(saved_parking_brake)
		keyboard_handbrake = false
		return
	if event is InputEventKey and not event.pressed:
		if event.keycode == KEY_H and _horn_key_held:
			_horn_key_held = false
			if vehicle_audio != null and vehicle_audio.has_method("set_horn_active"):
				vehicle_audio.set_horn_active(false)
		elif event.keycode == KEY_L:
			_live_repair_holding = false
	if (boot_splash != null and boot_splash.visible) or (hardware_notice != null and hardware_notice.visible):
		return
	if _menu_input(event):
		get_viewport().set_input_as_handled()
		return
	if is_instance_valid(gauge_editor):
		return

	# Universal smooth touch/drag scrolling for ALL ScrollContainers (Garage, Maps, Mods, Settings, Commands, Couplers!)
	if event is InputEventScreenTouch:
		var ust := event as InputEventScreenTouch
		if ust.pressed:
			var sc := _find_scroll_container_at(ust.position)
			if sc != null:
				_ui_scroll_target = sc
				_ui_scroll_touch_id = ust.index
				_ui_scroll_accum = 0.0
				_cmd_scroll_accum = 0.0
				if sc == commands_scroll:
					_cmd_scroll_touch_id = ust.index
				return
		else:
			if ust.index == _ui_scroll_touch_id:
				_ui_scroll_touch_id = -999
				_ui_scroll_target = null
				if ust.index == _cmd_scroll_touch_id:
					_cmd_scroll_touch_id = -999
				return
	elif event is InputEventScreenDrag:
		var usd := event as InputEventScreenDrag
		if usd.index == _ui_scroll_touch_id and _ui_scroll_target != null and is_instance_valid(_ui_scroll_target) and _ui_scroll_target.is_visible_in_tree():
			_ui_scroll_accum += absf(usd.relative.y)
			_cmd_scroll_accum = _ui_scroll_accum
			_ui_scroll_target.scroll_vertical = maxi(0, _ui_scroll_target.scroll_vertical - int(round(usd.relative.y)))
			return
	elif event is InputEventMouseButton:
		var umb := event as InputEventMouseButton
		if umb.device != InputEvent.DEVICE_ID_EMULATION and umb.button_index == MOUSE_BUTTON_LEFT:
			if umb.pressed:
				var sc := _find_scroll_container_at(umb.position)
				if sc != null:
					_ui_scroll_target = sc
					_ui_scroll_touch_id = -1
					_ui_scroll_accum = 0.0
					_cmd_scroll_accum = 0.0
					if sc == commands_scroll:
						_cmd_scroll_touch_id = -1
					return
			elif _ui_scroll_touch_id == -1:
				_ui_scroll_touch_id = -999
				_ui_scroll_target = null
				if _cmd_scroll_touch_id == -1:
					_cmd_scroll_touch_id = -999
				return
	elif event is InputEventMouseMotion:
		var umm := event as InputEventMouseMotion
		if umm.device != InputEvent.DEVICE_ID_EMULATION and _ui_scroll_touch_id == -1 and _ui_scroll_target != null and is_instance_valid(_ui_scroll_target) and _ui_scroll_target.is_visible_in_tree():
			_ui_scroll_accum += absf(umm.relative.y)
			_cmd_scroll_accum = _ui_scroll_accum
			_ui_scroll_target.scroll_vertical = maxi(0, _ui_scroll_target.scroll_vertical - int(round(umm.relative.y)))
			return

	# Keyboard & Gamepad navigation inside Mod Hub (Esc/B = back, LB/RB = switch sections)
	if app_state == AppState.MODS and mod_hub_ui != null and mod_hub_ui.visible:
		if event is InputEventKey and (event as InputEventKey).pressed and (event as InputEventKey).keycode == KEY_ESCAPE:
			if mod_hub_ui.detail_view_root.visible:
				mod_hub_ui._show_list_view()
			else:
				_set_app_state(return_state)
			return
		elif event is InputEventJoypadButton and (event as InputEventJoypadButton).pressed:
			var jbm := (event as InputEventJoypadButton).button_index
			if jbm == JOY_BUTTON_B:
				if mod_hub_ui.detail_view_root.visible:
					mod_hub_ui._show_list_view()
				else:
					_set_app_state(return_state)
				return
			elif jbm == JOY_BUTTON_LEFT_SHOULDER or jbm == JOY_BUTTON_RIGHT_SHOULDER:
				var order := ["catalog", "installed", "updates", "import"]
				var cur_i := order.find(mod_hub_ui.current_tab)
				var nxt := (cur_i + (1 if jbm == JOY_BUTTON_RIGHT_SHOULDER else -1) + order.size()) % order.size()
				mod_hub_ui.switch_tab(order[nxt])
				return

	# Allow Start button on gamepad to unpause from Pause screen
	if app_state == AppState.PAUSED and event is InputEventJoypadButton:
		var jb_p := event as InputEventJoypadButton
		if jb_p.pressed and (jb_p.button_index == JOY_BUTTON_START or jb_p.button_index == JOY_BUTTON_B):
			_set_app_state(AppState.PLAYING)
			return

	if app_state != AppState.PLAYING:
		return

	# Gamepad button events (also auto-hide touch HUD when enabled)
	if event is InputEventJoypadButton:
		var jb := event as InputEventJoypadButton
		get_viewport().set_input_as_handled()
		if jb.pressed:
			_set_using_gamepad_hud(true)
			if jb.button_index == JOY_BUTTON_START and Input.is_joy_button_pressed(jb.device, JOY_BUTTON_BACK):
				_toggle_radial_menu(false)
				_toggle_physics_freeze()
				get_viewport().set_input_as_handled()
				return
			if jb.button_index == JOY_BUTTON_START:
				_toggle_radial_menu(false)
				_set_app_state(AppState.PAUSED)
				return
			if jb.button_index == JOY_BUTTON_BACK or jb.button_index == JOY_BUTTON_LEFT_STICK:
				_toggle_radial_menu(not radial_menu.visible)
				return
			if radial_menu.visible:
				get_viewport().set_input_as_handled()
				if jb.button_index in [JOY_BUTTON_A, JOY_BUTTON_X]:
					radial_menu.confirm_hovered()
				elif jb.button_index in [JOY_BUTTON_DPAD_LEFT, JOY_BUTTON_DPAD_RIGHT, JOY_BUTTON_DPAD_UP, JOY_BUTTON_DPAD_DOWN]:
					radial_menu.select_relative(-1 if jb.button_index in [JOY_BUTTON_DPAD_LEFT, JOY_BUTTON_DPAD_UP] else 1)
				elif jb.button_index == JOY_BUTTON_B:
					radial_menu.back()
				return
			if move_vehicle_mode:
				match jb.button_index:
					JOY_BUTTON_A: _exit_move_vehicle_mode(false)
					JOY_BUTTON_B: _exit_move_vehicle_mode(true)
					JOY_BUTTON_Y: sim_node.move_active_vehicle(Vector3.ZERO, 0.0, true)
					JOY_BUTTON_X: mv_btn_fine.pressed.emit()
				return
			if camera_mode == View.FREE:
				match jb.button_index:
					JOY_BUTTON_B: _exit_freecam()
					JOY_BUTTON_X: fc_btn_speed.pressed.emit()
					JOY_BUTTON_A: fc_btn_tp_car.pressed.emit()
				return
			var dev_id_btn := _get_gamepad_device_id()
			var lb_held := (dev_id_btn >= 0 and Input.is_joy_button_pressed(dev_id_btn, JOY_BUTTON_LEFT_SHOULDER))
			match jb.button_index:
				JOY_BUTTON_A:
					sim_node.toggle_parking_brake()
				JOY_BUTTON_Y:
					_cycle_camera()
				JOY_BUTTON_B:
					if gamepad_layout == 0 and gearbox_mode == 2:
						sim_node.shift_up()
						is_reverse_engaged = (sim_node.get_current_gear() < 0)
				JOY_BUTTON_X:
					if gearbox_mode == 2 and gamepad_layout == 0:
						sim_node.shift_down()
						is_reverse_engaged = (sim_node.get_current_gear() < 0)
					elif gearbox_mode != 2:
						is_reverse_engaged = !is_reverse_engaged
						sim_node.set_reverse(is_reverse_engaged)
				JOY_BUTTON_RIGHT_SHOULDER:
					if gearbox_mode == 2:
						sim_node.shift_up()
						is_reverse_engaged = (sim_node.get_current_gear() < 0)
				JOY_BUTTON_LEFT_SHOULDER:
					if gearbox_mode == 2 and gamepad_layout == 1:
						sim_node.shift_down()
						is_reverse_engaged = (sim_node.get_current_gear() < 0)
				JOY_BUTTON_DPAD_LEFT:
					sim_node.toggle_blinker_mode(1)
					_last_blinker_ui_state = -1
					_refresh_signals_ui()
				JOY_BUTTON_DPAD_RIGHT:
					sim_node.toggle_blinker_mode(2)
					_last_blinker_ui_state = -1
					_refresh_signals_ui()
				JOY_BUTTON_DPAD_UP:
					if lb_held:
						adjust_camera_zoom(0.86)
					else:
						sim_node.toggle_blinker_mode(3)
						_last_blinker_ui_state = -1
						_refresh_signals_ui()
				JOY_BUTTON_DPAD_DOWN:
					if lb_held:
						adjust_camera_zoom(1.16)
					else:
						_handle_gamepad_ignition_button()
				JOY_BUTTON_RIGHT_STICK:
					_reset_active_vehicle()
		return
	elif event is InputEventJoypadMotion:
		var jm := event as InputEventJoypadMotion
		if absf(jm.axis_value) > maxf(gamepad_deadzone + 0.12, 0.25):
			_set_using_gamepad_hud(true)
		return

	if radial_menu.visible:
		if event is InputEventKey and event.pressed:
			match event.keycode:
				KEY_ESCAPE: radial_menu.back()
				KEY_LEFT, KEY_UP: radial_menu.select_relative(-1)
				KEY_RIGHT, KEY_DOWN: radial_menu.select_relative(1)
				KEY_ENTER, KEY_KP_ENTER, KEY_SPACE:
					if not event.echo: radial_menu.confirm_hovered()
				_: return
			get_viewport().set_input_as_handled()
		return

	# Gear buttons are driven by InputEventScreenTouch below. Godot also synthesizes a mouse event from every touch
	# (input_devices/pointing/emulate_mouse_from_touch), which would reach BtnGearUp/BtnGearDown and fire `pressed`
	# a second time -> N to 2, 2 to 4. Swallow those emulated mouse clicks; real desktop mouse clicks still work.
	if event is InputEventMouseButton and event.device == InputEvent.DEVICE_ID_EMULATION \
			and manual_gears_box.visible and manual_gears_box.get_global_rect().has_point(event.position):
		get_viewport().set_input_as_handled()
		return

	if event is InputEventScreenTouch:
		var st := event as InputEventScreenTouch
		if st.pressed:
			# Touching the screen immediately restores touch HUD if hidden by gamepad mode!
			if using_gamepad_hud:
				_set_using_gamepad_hud(false)
				return
			if _point_in_top_pills(st.position):
				return
			if manual_gears_box.visible and manual_gears_box.get_global_rect().has_point(st.position):
				# Handle ALL touch fingers exclusively here & consume event so Button.pressed NEVER double-fires!
				if btn_gear_up.get_global_rect().has_point(st.position):
					sim_node.shift_up()
					is_reverse_engaged = (sim_node.get_current_gear() < 0)
				elif btn_gear_down.get_global_rect().has_point(st.position):
					sim_node.shift_down()
					is_reverse_engaged = (sim_node.get_current_gear() < 0)
				_gear_touch_ids[st.index] = true
				get_viewport().set_input_as_handled()
				return
			var role := _hit_pad(st.position)
			if role == "walk_stick" and walk_joystick != null:
				_joystick_touch_id = st.index
				walk_joystick.update_from_global_pos(st.position)
			elif role == "walk_jump":
				_walk_jump_queued = true
			elif role == "fc_stick" and fc_joystick != null:
				_joystick_touch_id = st.index
				fc_joystick.update_from_global_pos(st.position)
			elif role == "mv_stick" and mv_joystick != null:
				_joystick_touch_id = st.index
				mv_joystick.update_from_global_pos(st.position)
			elif role == "reverse":
				is_reverse_engaged = !is_reverse_engaged
				sim_node.set_reverse(is_reverse_engaged)
			elif role == "handbrake":
				sim_node.toggle_parking_brake()
			elif role == "wheel" and touch_steering_wheel != null:
				_wheel_touch_id = st.index
				touch_steering_wheel.begin_touch(st.position)
			elif role == "clutch":
				_touch_clutch_id = st.index
				_touch_clutch_val = analog_clutch_pedal.compute_value_from_global_y(st.position.y)
			elif role == "gas" and analog_pedals and analog_gas_pedal != null:
				_touch_gas_id = st.index
				_touch_gas_val = analog_gas_pedal.compute_value_from_global_y(st.position.y)
			elif role == "brake" and analog_pedals and analog_brake_pedal != null:
				_touch_brake_id = st.index
				_touch_brake_val = analog_brake_pedal.compute_value_from_global_y(st.position.y)
			elif role == "orbit":
				if node_grab_mode and _begin_node_grab(st.position, st.index):
					return
				_orbit_touch_positions[st.index] = st.position
				if _orbit_touch_positions.size() == 2:
					var pts := _orbit_touch_positions.values()
					_pinch_prev_dist = (pts[0] as Vector2).distance_to(pts[1] as Vector2)
			active_touches[st.index] = role
		else:
			if _grab_active and st.index == _grab_touch_id:
				_end_node_grab()
				return
			if _gear_touch_ids.has(st.index):
				_gear_touch_ids.erase(st.index)
				get_viewport().set_input_as_handled()
				return
			if st.index == _cmd_scroll_touch_id:
				_cmd_scroll_touch_id = -999
			if st.index == _wheel_touch_id:
				_wheel_touch_id = -999
				if touch_steering_wheel != null:
					touch_steering_wheel.release_touch()
			if st.index == _touch_clutch_id:
				_touch_clutch_id = -999
				_touch_clutch_val = 0.0
			if st.index == _touch_gas_id:
				_touch_gas_id = -999
				_touch_gas_val = 0.0
			if st.index == _touch_brake_id:
				_touch_brake_id = -999
				_touch_brake_val = 0.0
			if st.index == _joystick_touch_id:
				_joystick_touch_id = -999
				if fc_joystick != null: fc_joystick.release()
				if mv_joystick != null: mv_joystick.release()
				if walk_joystick != null: walk_joystick.release()
			_orbit_touch_positions.erase(st.index)
			if _orbit_touch_positions.size() < 2:
				_pinch_prev_dist = 0.0
			active_touches.erase(st.index)
	elif event is InputEventKey:
		if get_viewport().gui_get_focus_owner() is LineEdit:
			return
		var ke := event as InputEventKey
		if ke.pressed and not ke.echo:
			if ke.keycode == KEY_F3:
				profiler_overlay_enabled = not profiler_overlay_enabled
				if profiler_panel != null:
					profiler_panel.visible = profiler_overlay_enabled or developer_mode
			elif ke.keycode == KEY_F4:
				set_xray_mode((get_xray_mode() + 1) % 3)
				_show_hud_toast("DEBUG VIEW: " + OVERLAY_MODES[overlay_mode])
			elif ke.keycode == KEY_EQUAL or ke.keycode == KEY_KP_ADD:
				adjust_camera_zoom(0.86)
			elif ke.keycode == KEY_MINUS or ke.keycode == KEY_KP_SUBTRACT:
				adjust_camera_zoom(1.16)
			elif ke.keycode == KEY_BACKSPACE:
				if move_vehicle_mode:
					_exit_move_vehicle_mode(false)
				else:
					_enter_move_vehicle_mode()
			elif move_vehicle_mode and (ke.keycode == KEY_ENTER or ke.keycode == KEY_SPACE):
				_exit_move_vehicle_mode(false)
			elif move_vehicle_mode and ke.keycode == KEY_ESCAPE:
				_exit_move_vehicle_mode(true)
			elif move_vehicle_mode and ke.keycode == KEY_L:
				sim_node.move_active_vehicle(Vector3.ZERO, 0.0, true)
				_update_all_vehicle_visuals()
			elif ke.keycode == KEY_C and ke.shift_pressed:
				if camera_mode == View.FREE:
					_exit_freecam()
				else:
					_enter_freecam()
			elif ke.keycode == KEY_J:
				_toggle_physics_freeze()
			elif ke.alt_pressed and ke.keycode in [KEY_UP, KEY_DOWN, KEY_LEFT, KEY_RIGHT]:
				if ke.keycode == KEY_LEFT: _set_time_scale(time_scale * 0.5)
				elif ke.keycode == KEY_RIGHT: _set_time_scale(time_scale * 2)
				else: _set_time_scale(0.25 if time_scale >= 0.99 else 1.0)
			elif ke.keycode == KEY_C and not move_vehicle_mode:
				_cycle_camera()
			elif ke.keycode == KEY_R and not move_vehicle_mode:
				_reset_active_vehicle()
			elif ke.keycode == KEY_ESCAPE:
				if photo_mode_active:
					_exit_photo_mode()
				else:
					_set_app_state(AppState.PAUSED)
			elif ke.keycode == KEY_E and ke.ctrl_pressed:
				_on_radial_action("garage")
			elif ke.keycode == KEY_TAB:
				_switch_next_vehicle()
			elif ke.keycode == KEY_F and not move_vehicle_mode and camera_mode != View.FREE:
				if is_walking:
					exit_walk_mode()
				else:
					enter_walk_mode()
			elif ke.keycode == KEY_G and _at_gas_station and not is_walking and not photo_mode_active:
				_refuel_active_vehicle(1.0)
			elif ke.keycode in [KEY_M, KEY_E] and not move_vehicle_mode and camera_mode != View.FREE:
				_toggle_radial_menu(true)
			elif ke.keycode == KEY_SPACE and is_walking:
				_walk_jump_queued = true
			elif ke.keycode == KEY_SPACE and camera_mode != View.FREE:
				saved_parking_brake = sim_node.is_parking_brake_on()
				keyboard_handbrake = true
				sim_node.set_parking_brake(true)
			elif ke.keycode == KEY_P:
				sim_node.toggle_parking_brake()
			elif ke.keycode == KEY_N:
				sim_node.toggle_headlights()
			elif ke.keycode == KEY_H:
				_horn_key_held = true
				if vehicle_audio != null and vehicle_audio.has_method("set_horn_active"):
					vehicle_audio.set_horn_active(true)
			elif ke.keycode == KEY_T:
				_trigger_tow_or_ties()
			elif ke.keycode == KEY_K:
				_on_radial_action("cruise")
			elif ke.keycode == KEY_Y:
				set_time_of_day((time_of_day + 1) % 3)
				_show_hud_toast("TIME OF DAY: %s" % _time_of_day_text())
			elif ke.keycode == KEY_O:
				_trigger_ties_or_slings()
			elif ke.keycode == KEY_L:
				if _trigger_hooks_or_ropes(false):
					pass
				elif live_repair_enabled:
					_live_repair_holding = true
				else:
					_show_hud_toast("Live Repair is OFF (enable in Settings -> Gameplay)")
			elif ke.keycode == KEY_V:
				_handle_gamepad_ignition_button()
			elif ke.keycode in [KEY_COMMA, KEY_PERIOD, KEY_SLASH]:
				sim_node.toggle_blinker_mode([KEY_COMMA, KEY_PERIOD, KEY_SLASH].find(ke.keycode) + 1)
				_refresh_signals_ui()
			elif ke.keycode == KEY_Q and not move_vehicle_mode and camera_mode != View.FREE:
				btn_gearbox_mode.pressed.emit()
			elif gearbox_mode != 2 and camera_mode != View.FREE and not move_vehicle_mode and (ke.keycode == KEY_B or ke.keycode == KEY_Z):
				is_reverse_engaged = !is_reverse_engaged
				sim_node.set_reverse(is_reverse_engaged)
				_show_hud_toast("REVERSE GEAR (R)" if is_reverse_engaged else "DRIVE GEAR (D)", 1.1)
			elif gearbox_mode == 2 and camera_mode != View.FREE and not move_vehicle_mode and ke.keycode == KEY_X:
				sim_node.shift_up()
				is_reverse_engaged = (sim_node.get_current_gear() < 0)
			elif gearbox_mode == 2 and camera_mode != View.FREE and not move_vehicle_mode and ke.keycode == KEY_Z:
				sim_node.shift_down()
				is_reverse_engaged = (sim_node.get_current_gear() < 0)
	elif event is InputEventScreenDrag:
		var sd := event as InputEventScreenDrag
		if _grab_active and sd.index == _grab_touch_id:
			_update_node_grab_pos(sd.position)
			return
		if sd.index == _joystick_touch_id:
			if is_walking and walk_joystick != null:
				walk_joystick.update_from_global_pos(sd.position)
			elif move_vehicle_mode and mv_joystick != null:
				mv_joystick.update_from_global_pos(sd.position)
			elif camera_mode == View.FREE and fc_joystick != null:
				fc_joystick.update_from_global_pos(sd.position)
			return
		if sd.index == _wheel_touch_id and touch_steering_wheel != null:
			touch_steering_wheel.update_touch(sd.position)
			return
		if sd.index == _touch_clutch_id:
			_touch_clutch_val = analog_clutch_pedal.compute_value_from_global_y(sd.position.y)
			return
		if sd.index == _touch_gas_id and analog_pedals and analog_gas_pedal != null:
			_touch_gas_val = analog_gas_pedal.compute_value_from_global_y(sd.position.y)
			return
		if sd.index == _touch_brake_id and analog_pedals and analog_brake_pedal != null:
			_touch_brake_val = analog_brake_pedal.compute_value_from_global_y(sd.position.y)
			return
		if active_touches.get(sd.index, "") == "orbit":
			_orbit_touch_positions[sd.index] = sd.position
			if _orbit_touch_positions.size() >= 2:
				var pts := _orbit_touch_positions.values()
				var cur_dist := (pts[0] as Vector2).distance_to(pts[1] as Vector2)
				if _pinch_prev_dist > 12.0 and cur_dist > 12.0:
					adjust_camera_zoom(clampf(_pinch_prev_dist / cur_dist, 0.78, 1.28))
				_pinch_prev_dist = cur_dist
			else:
				_apply_camera_drag(sd.relative)
	elif event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.device == InputEvent.DEVICE_ID_EMULATION:
			return
		if mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			if mb.ctrl_pressed or Input.is_key_pressed(KEY_CTRL) or _grab_active:
				if mb.shift_pressed and _grab_active:
					_grab_dist = clampf(_grab_dist + 0.6, 1.5, 35.0)
					_update_node_grab_pos(mb.position)
				else:
					adjust_node_grab_strength(10)
				return
			if not _point_in_top_pills(mb.position):
				adjust_camera_zoom(0.88)
			return
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			if mb.ctrl_pressed or Input.is_key_pressed(KEY_CTRL) or _grab_active:
				if mb.shift_pressed and _grab_active:
					_grab_dist = clampf(_grab_dist - 0.6, 1.5, 35.0)
					_update_node_grab_pos(mb.position)
				else:
					adjust_node_grab_strength(-10)
				return
			if not _point_in_top_pills(mb.position):
				adjust_camera_zoom(1.14)
			return
		elif mb.pressed and mb.button_index == MOUSE_BUTTON_MIDDLE and _grab_active:
			_pin_current_grab_node()
			return
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				if using_gamepad_hud:
					_set_using_gamepad_hud(false)
					return
				if _point_in_top_pills(mb.position):
					return
				if manual_gears_box.visible and manual_gears_box.get_global_rect().has_point(mb.position):
					return
				if (mb.ctrl_pressed or node_grab_mode) and _begin_node_grab(mb.position, -1):
					return
				var role := _hit_pad(mb.position)
				if role == "walk_stick" and walk_joystick != null:
					_joystick_touch_id = -1
					walk_joystick.update_from_global_pos(mb.position)
				elif role == "walk_jump":
					_walk_jump_queued = true
				elif role == "fc_stick" and fc_joystick != null:
					_joystick_touch_id = -1
					fc_joystick.update_from_global_pos(mb.position)
				elif role == "mv_stick" and mv_joystick != null:
					_joystick_touch_id = -1
					mv_joystick.update_from_global_pos(mb.position)
				elif role == "reverse":
					is_reverse_engaged = !is_reverse_engaged
					sim_node.set_reverse(is_reverse_engaged)
				elif role == "handbrake":
					sim_node.toggle_parking_brake()
				elif role == "wheel" and touch_steering_wheel != null:
					_wheel_touch_id = -1
					touch_steering_wheel.begin_touch(mb.position)
				elif role == "clutch":
					_touch_clutch_id = -1
					_touch_clutch_val = analog_clutch_pedal.compute_value_from_global_y(mb.position.y)
				elif role == "gas" and analog_pedals and analog_gas_pedal != null:
					_touch_gas_id = -1
					_touch_gas_val = analog_gas_pedal.compute_value_from_global_y(mb.position.y)
				elif role == "brake" and analog_pedals and analog_brake_pedal != null:
					_touch_brake_id = -1
					_touch_brake_val = analog_brake_pedal.compute_value_from_global_y(mb.position.y)
				active_touches[-1] = role
			else:
				if _grab_active and _grab_touch_id == -1:
					_end_node_grab()
				if _cmd_scroll_touch_id == -1:
					_cmd_scroll_touch_id = -999
				if _wheel_touch_id == -1:
					_wheel_touch_id = -999
					if touch_steering_wheel != null:
						touch_steering_wheel.release_touch()
				if _touch_clutch_id == -1:
					_touch_clutch_id = -999
					_touch_clutch_val = 0.0
				if _touch_gas_id == -1:
					_touch_gas_id = -999
					_touch_gas_val = 0.0
				if _touch_brake_id == -1:
					_touch_brake_id = -999
					_touch_brake_val = 0.0
				if _joystick_touch_id == -1:
					_joystick_touch_id = -999
					if fc_joystick != null: fc_joystick.release()
					if mv_joystick != null: mv_joystick.release()
					if walk_joystick != null: walk_joystick.release()
				active_touches.erase(-1)
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if mm.device == InputEvent.DEVICE_ID_EMULATION:
			return
		if _joystick_touch_id == -1:
			if is_walking and walk_joystick != null:
				walk_joystick.update_from_global_pos(mm.position)
			elif move_vehicle_mode and mv_joystick != null:
				mv_joystick.update_from_global_pos(mm.position)
			elif camera_mode == View.FREE and fc_joystick != null:
				fc_joystick.update_from_global_pos(mm.position)
			return
		if _wheel_touch_id == -1 and touch_steering_wheel != null:
			touch_steering_wheel.update_touch(mm.position)
			return
		if _touch_clutch_id == -1:
			_touch_clutch_val = analog_clutch_pedal.compute_value_from_global_y(mm.position.y)
			return
		if _touch_gas_id == -1 and analog_pedals and analog_gas_pedal != null:
			_touch_gas_val = analog_gas_pedal.compute_value_from_global_y(mm.position.y)
			return
		if _touch_brake_id == -1 and analog_pedals and analog_brake_pedal != null:
			_touch_brake_val = analog_brake_pedal.compute_value_from_global_y(mm.position.y)
			return
		if _grab_active and _grab_touch_id == -1:
			_update_node_grab_pos(mm.position)
			return
		if active_touches.get(-1, "") == "orbit":
			_apply_camera_drag(mm.relative)

func _apply_camera_drag(rel: Vector2) -> void:
	if is_walking and app_state == AppState.PLAYING:
		walk_yaw -= rel.x * 0.0055
		walk_pitch = clampf(walk_pitch - rel.y * 0.0050, -1.35, 1.35)
	elif camera_mode == View.FREE and app_state == AppState.PLAYING:
		freecam_yaw -= rel.x * 0.0055
		freecam_pitch = clampf(freecam_pitch - rel.y * 0.0050, -1.45, 1.45)
	elif camera_mode == View.RAIL:
		var points := sim_node.get_camera_rail()
		var position_on_rail := rail_position + rel.x * 0.002
		var closed := points.size() > 2 and points[0].distance_to(points[-1]) < 1.0
		rail_position = fposmod(position_on_rail, 1.0) if closed else clampf(position_on_rail, 0.0, 1.0)
		cam_orbit_pitch = clampf(cam_orbit_pitch + rel.y * 0.0055, -0.35, 1.48)
	elif camera_mode == View.COCKPIT or camera_mode == View.DUMMY:
		# FPV cockpit / Dummy Head-Cam look: full vertical pitch + realistic yaw
		cam_orbit_yaw = clampf(cam_orbit_yaw - rel.x * 0.0055, -3.05, 3.05)
		cam_orbit_pitch = clampf(cam_orbit_pitch + rel.y * 0.0050, -0.85, 0.95)
	else:
		# Full 360-degree horizontal + full vertical orbit (low wheel angle to top-down bird's-eye!)
		cam_orbit_yaw = wrapf(cam_orbit_yaw - rel.x * 0.0055, -PI, PI)
		cam_orbit_pitch = clampf(cam_orbit_pitch + rel.y * 0.0055, -0.35, 1.48)
		_cam_manual_hold = 1.6

func _apply_deadzone(val: float, dz: float, power: float = 1.0) -> float:
	var a := absf(val)
	if a <= dz:
		return 0.0
	var norm := clampf((a - dz) / maxf(0.05, 1.0 - dz), 0.0, 1.0)
	return signf(val) * pow(norm, power)

func _gather_driving_inputs(delta: float) -> void:
	var steer := 0.0
	var gas := 0.0
	var brake := 0.0
	var clutch := 0.0

	var dev_id := _get_gamepad_device_id()
	var m_scope := _menu_scope()
	var is_hud_popup := m_scope != null and m_scope in [commands_panel, vehicle_panel, couplers_panel, tyres_panel, dummies_panel, slowmo_dropdown, signals_dropdown]
	# Never block touch/keyboard driving while compact HUD popups (Lights, Engine, SlowMo, Commands, Couplers) are open!
	if photo_mode_active or (m_scope != null and (not is_hud_popup or using_gamepad_hud)) or (get_viewport().gui_get_focus_owner() is LineEdit):
		sim_node.set_throttle(0.0)
		sim_node.set_brake(0.0)
		sim_node.set_steering(0.0)
		return

	if not radial_menu.visible:
		for role in active_touches.values():
			if role == "left": steer -= 1.0
			elif role == "right": steer += 1.0
			elif role == "gas": gas = maxf(gas, _touch_gas_val if analog_pedals else 1.0)
			elif role == "brake": brake = maxf(brake, _touch_brake_val if analog_pedals else 1.0)
			elif role == "clutch": clutch = maxf(clutch, _touch_clutch_val)

		if steering_mode == 1 and touch_steering_wheel != null:
			touch_steering_wheel.step_return(delta)
			if absf(touch_steering_wheel.steer_value) > 0.001:
				steer = clampf(steer + touch_steering_wheel.steer_value, -1.0, 1.0)
		elif steering_mode == 2:
			var raw_tilt := 0.0
			if _sim_tilt_override > -50.0:
				raw_tilt = clampf(_sim_tilt_override, -1.0, 1.0)
			else:
				var grav := Input.get_gravity()
				if grav.length_squared() < 0.01:
					grav = Input.get_accelerometer()
				# Landscape device tilt along screen-X axis (gravity ~9.8 m/s^2, full lock at ~38 deg)
				raw_tilt = clampf(grav.x / 6.0, -1.0, 1.0)
			var tgt_tilt := _apply_deadzone(raw_tilt, 0.06, 1.15)
			_tilt_steer_smooth = lerpf(_tilt_steer_smooth, tgt_tilt, clampf(delta * 14.0, 0.0, 1.0))
			if absf(_tilt_steer_smooth) > 0.001:
				steer = clampf(steer + _tilt_steer_smooth, -1.0, 1.0)
			if tilt_indicator_bar != null:
				tilt_indicator_bar.position.x = 68.0 + _tilt_steer_smooth * 64.0

		if Input.is_key_pressed(KEY_A) or (Input.is_key_pressed(KEY_LEFT) and not Input.is_key_pressed(KEY_ALT)): steer -= 1.0
		if Input.is_key_pressed(KEY_D) or (Input.is_key_pressed(KEY_RIGHT) and not Input.is_key_pressed(KEY_ALT)): steer += 1.0
		if Input.is_key_pressed(KEY_W) or (Input.is_key_pressed(KEY_UP) and not Input.is_key_pressed(KEY_ALT)): gas = 1.0
		if Input.is_key_pressed(KEY_S) or (Input.is_key_pressed(KEY_DOWN) and not Input.is_key_pressed(KEY_ALT)): brake = 1.0
		if Input.is_key_pressed(KEY_SHIFT): clutch = 1.0

		# Native Bluetooth / USB Gamepad analog driving & camera axes
		if dev_id >= 0:
			var gp_steer := _apply_deadzone(Input.get_joy_axis(dev_id, JOY_AXIS_LEFT_X), gamepad_deadzone, gamepad_linearity)
			var gp_gas := clampf(Input.get_joy_axis(dev_id, JOY_AXIS_TRIGGER_RIGHT), 0.0, 1.0)
			var gp_brake := clampf(Input.get_joy_axis(dev_id, JOY_AXIS_TRIGGER_LEFT), 0.0, 1.0)
			if absf(gp_steer) > 0.001:
				steer = clampf(steer + gp_steer, -1.0, 1.0)
			gas = maxf(gas, gp_gas)
			brake = maxf(brake, gp_brake)

			var rx := _apply_deadzone(Input.get_joy_axis(dev_id, JOY_AXIS_RIGHT_X), gamepad_deadzone, 1.2)
			var ry := _apply_deadzone(Input.get_joy_axis(dev_id, JOY_AXIS_RIGHT_Y), gamepad_deadzone, 1.2)
			if gamepad_layout == 0:
				# Standard layout: LB smooth clutch + Right Stick full camera orbit/look
				var lb_pressed := Input.is_joy_button_pressed(dev_id, JOY_BUTTON_LEFT_SHOULDER)
				var rate := 9.0 if lb_pressed else 3.8
				_gp_clutch_val = move_toward(_gp_clutch_val, 1.0 if lb_pressed else 0.0, delta * rate)
				clutch = maxf(clutch, _gp_clutch_val)
				if absf(rx) > 0.01 or absf(ry) > 0.01:
					_apply_camera_drag(Vector2(rx * 360.0 * delta, ry * 280.0 * delta))
			else:
				# Bumpers layout: Right Stick Down = true analog clutch, Right Stick X = camera yaw
				var analog_gp_c := clampf((Input.get_joy_axis(dev_id, JOY_AXIS_RIGHT_Y) - gamepad_deadzone) / maxf(0.1, 1.0 - gamepad_deadzone), 0.0, 1.0)
				_gp_clutch_val = analog_gp_c
				clutch = maxf(clutch, analog_gp_c)
				if absf(rx) > 0.01:
					_apply_camera_drag(Vector2(rx * 360.0 * delta, 0.0))

	sim_node.set_steering(clampf(steer, -1.0, 1.0))
	sim_node.set_throttle(gas)
	sim_node.set_brake(brake)
	if gearbox_mode == 2:
		sim_node.set_clutch(clutch)
	var clutch_active: bool = (_touch_clutch_id != -999 or clutch > 0.01)
	if absf(clutch - _last_clutch_ui) > 0.005 or clutch_active != _last_clutch_ui_active:
		_last_clutch_ui = clutch
		_last_clutch_ui_active = clutch_active
		analog_clutch_pedal.set_clutch_level(clutch, clutch_active)

	if analog_pedals:
		var gas_active: bool = (_touch_gas_id != -999 or gas > 0.01)
		if analog_gas_pedal != null and (absf(gas - _last_gas_ui) > 0.005 or gas_active != _last_gas_ui_active):
			_last_gas_ui = gas
			_last_gas_ui_active = gas_active
			analog_gas_pedal.set_level(gas, gas_active)
		var brake_active: bool = (_touch_brake_id != -999 or brake > 0.01)
		if analog_brake_pedal != null and (absf(brake - _last_brake_ui) > 0.005 or brake_active != _last_brake_ui_active):
			_last_brake_ui = brake
			_last_brake_ui_active = brake_active
			analog_brake_pedal.set_level(brake, brake_active)

	_highlight_pad(btn_steer_left, steer < -0.1, RixofUI.accent(0.85))
	_highlight_pad(btn_steer_right, steer > 0.1, RixofUI.accent(0.85))
	_highlight_pad(btn_clutch, clutch > 0.05, RixofUI.accent(0.82))
	_highlight_pad(btn_handbrake, sim_node.is_parking_brake_on(), RixofUI.red(0.85))
	_highlight_pad(btn_gas, gas > 0.05, RixofUI.graphite(0.46) if analog_pedals else RixofUI.accent(0.85))
	_highlight_pad(btn_brake, brake > 0.05, RixofUI.graphite(0.46) if analog_pedals else RixofUI.red(0.85))
	_highlight_pad(btn_reverse, is_reverse_engaged, RixofUI.accent(0.85))

func _highlight_pad(pad: Control, active: bool, active_col: Color = Color(1.0, 0.5843, 0.0, 0.85)) -> void:
	if pad is PanelContainer:
		var col := active_col if active else RixofUI.graphite(0.34)
		var sb: StyleBoxFlat = pad.get_theme_stylebox("panel")
		if sb != null and sb.bg_color != col:
			sb.bg_color = col

func _cycle_camera() -> void:
	if camera_mode == View.FREE:
		_exit_freecam()
		return
	if camera_mode == View.ORBIT:
		camera_mode = View.COCKPIT
		cockpit_index = 0
	elif camera_mode == View.COCKPIT and cockpit_index + 1 < sim_node.get_cockpit_camera_count():
		cockpit_index += 1
	elif camera_mode == View.COCKPIT and _find_first_dummy_for_active() >= 0:
		camera_mode = View.DUMMY
		_dummy_cam_id = _find_first_dummy_for_active()
	elif (camera_mode == View.COCKPIT or camera_mode == View.DUMMY) and not sim_node.get_camera_rail().is_empty():
		camera_mode = View.RAIL
		rail_position = 0.5
	else:
		camera_mode = View.ORBIT
		orbit_velocity = Vector3.ZERO
		smoothed_cam_target = sim_node.get_orbit_center()
	cam_orbit_yaw = 0.0
	cam_orbit_pitch = 0.04 if (camera_mode == View.COCKPIT or camera_mode == View.DUMMY) else 0.22
	_cam_manual_hold = 0.0
	_cam_reverse_active = false
	_refresh_settings_labels()

func _update_camera(delta: float) -> void:
	if is_walking and app_state == AppState.PLAYING:
		var hspd := Vector2(walk_vel.x, walk_vel.z).length()
		if walk_grounded and hspd > 0.35:
			_walk_bob_phase += delta * (10.5 if walk_sprint else 7.6)
		var bob := sin(_walk_bob_phase) * (0.036 if walk_sprint else 0.022) if (walk_grounded and hspd > 0.35) else 0.0
		camera.fov = 68.0
		camera.global_position = walk_pos + Vector3(0.0, 1.66 + bob, 0.0)
		camera.global_basis = Basis.from_euler(Vector3(walk_pitch, walk_yaw, 0.0), EULER_ORDER_YXZ)
		_last_fpv_window_open = 1.0
		_last_cam_dist = camera.global_position.distance_to(sim_node.get_vehicle_position())
		return
	if camera_mode == View.FREE and app_state == AppState.PLAYING and not move_vehicle_mode:
		camera.fov = 68.0
		camera.global_position = freecam_pos
		camera.global_basis = Basis.from_euler(Vector3(freecam_pitch, freecam_yaw, 0.0), EULER_ORDER_YXZ)
		_last_fpv_window_open = 1.0
		_last_cam_dist = freecam_pos.distance_to(sim_node.get_vehicle_position())
		return

	var pos := sim_node.get_vehicle_position()
	var dir := sim_node.get_vehicle_direction().normalized()
	if dir.length_squared() < 0.01:
		dir = Vector3(-1, 0, 0)

	if camera_mode == View.DUMMY and (app_state == AppState.PLAYING or (app_state == AppState.SETTINGS and return_state in [AppState.PLAYING, AppState.PAUSED])):
		var dst := _get_dummy_state_by_id(_dummy_cam_id)
		if dst.is_empty():
			var fallback_id := _find_first_dummy_for_active()
			if fallback_id >= 0:
				_dummy_cam_id = fallback_id
				dst = _get_dummy_state_by_id(_dummy_cam_id)
		if not dst.is_empty():
			var h_pos: Vector3 = dst.get("head_pos", pos + Vector3(0.0, 1.1, 0.0))
			var h_fwd: Vector3 = Vector3(dst.get("head_fwd", dir)).normalized()
			var h_up: Vector3 = Vector3(dst.get("head_up", Vector3.UP)).normalized()
			if h_fwd.length_squared() < 0.01: h_fwd = dir
			if h_up.length_squared() < 0.01: h_up = Vector3.UP
			var h_right := h_fwd.cross(h_up)
			if h_right.length_squared() < 0.01: h_right = Vector3.RIGHT
			else: h_right = h_right.normalized()
			h_up = h_right.cross(h_fwd).normalized()

			# True 6-DOF ragdoll head camera: zero artificial horizon dampening so every bump, turn G-force,
			# crash whiplash & unbuckled airborne tumble is felt directly through the dummy's eyes!
			var look_yaw := clampf(cam_orbit_yaw, -2.35, 2.35)
			var look_pitch := clampf(cam_orbit_pitch, -1.15, 0.95)
			var eye_pos := h_pos + h_fwd * 0.095 + h_up * 0.025
			var look_dir := h_fwd.rotated(h_up, look_yaw)
			var look_right := look_dir.cross(h_up)
			if look_right.length_squared() < 0.01: look_right = h_right
			else: look_right = look_right.normalized()
			look_dir = look_dir.rotated(look_right, -look_pitch).normalized()

			var is_ej := bool(dst.get("ejected", false))
			_last_fpv_window_open = 1.0 if is_ej else 0.0
			_last_cam_dist = 1.2 if not is_ej else eye_pos.distance_to(pos)
			camera.fov = clampf(camera_fov_cockpit, 55.0, 115.0)
			eye_pos.y = maxf(eye_pos.y, sim_node.get_terrain_height_at(eye_pos.x, eye_pos.z) + 0.14)
			camera.global_position = eye_pos
			camera.look_at(eye_pos + look_dir * 10.0, h_up)
			return
		else:
			camera_mode = View.ORBIT

	if camera_mode == View.COCKPIT and (app_state == AppState.PLAYING or (app_state == AppState.SETTINGS and return_state in [AppState.PLAYING, AppState.PAUSED])): # First Person cockpit camera (BeamNG Driver camera: horizon-stabilized upright head + lean-out-window!)
		var fpv: Dictionary = sim_node.get_first_person_camera(cockpit_index)
		var eye_pos: Vector3 = fpv.get("pos", pos + Vector3(0.0, 1.1, 0.0))
		var fwd: Vector3 = Vector3(fpv.get("forward", dir)).normalized()
		var car_up: Vector3 = Vector3(fpv.get("up", Vector3.UP)).normalized()
		if fwd.length_squared() < 0.01: fwd = Vector3(-1, 0, 0)
		if car_up.length_squared() < 0.01: car_up = Vector3.UP
		var car_right := fwd.cross(car_up).normalized()
		if car_right.length_squared() < 0.01: car_right = Vector3(0, 0, -1)
		car_up = car_right.cross(fwd).normalized()

		# BeamNG-style Driver head horizon stabilization:
		# When upright (car_up.y > 0.30), blend head_up ~78% toward world UP so turning your head left/right
		# or cornering body roll NEVER feels like lying on your side ("боком"), while smoothly yielding to
		# car_up during rollovers / upside-down flips!
		var upright_w := smoothstep(0.20, 0.68, car_up.y)
		var head_up := car_up.lerp(Vector3.UP, 0.78 * upright_w)
		if head_up.length_squared() < 0.01:
			head_up = car_up
		else:
			head_up = head_up.normalized()
		# Project forward cleanly onto the stabilized head plane (preserving subtle 45% road-slope pitch)
		var fwd_horiz := fwd - head_up * fwd.dot(head_up)
		if fwd_horiz.length_squared() < 0.01:
			fwd_horiz = fwd
		else:
			fwd_horiz = fwd_horiz.normalized()
		var base_fwd := fwd_horiz.lerp(fwd, 0.45 + 0.55 * (1.0 - upright_w)).normalized()
		var right_vec := base_fwd.cross(head_up).normalized()
		if right_vec.length_squared() < 0.01: right_vec = car_right

		# Auto-detect LHD vs RHD driver side purely from cinecam seat position relative to vehicle center!
		var seat_lateral := (eye_pos - pos).dot(car_right)
		var driver_is_left := (seat_lateral <= 0.0)
		var min_yaw := -2.18 if driver_is_left else -3.05
		var max_yaw := 3.05 if driver_is_left else 2.18
		cam_orbit_yaw = clampf(cam_orbit_yaw, min_yaw, max_yaw)
		var look_yaw := cam_orbit_yaw
		var look_pitch := clampf(cam_orbit_pitch, -0.85, 0.95)

		# BeamNG-style lean out driver side window ONLY when turning far back past ~85 deg toward the window!
		var window_yaw := look_yaw if driver_is_left else -look_yaw
		var lean_t := 0.0
		if cockpit_index == 0 and window_yaw > 1.50:
			lean_t = smoothstep(1.50, 2.35, window_yaw)
			var out_dir := -car_right if driver_is_left else car_right
			eye_pos += out_dir * (0.44 * lean_t) + head_up * (0.04 * lean_t) - fwd * (0.06 * lean_t)
		# Authentic closed-cabin acoustics: turning your head inside the closed cabin NEVER un-muffles audio!
		# Exterior sound opens ONLY when actually leaning out the window (or when doors/glass open/break via door_open_frac).
		_last_fpv_window_open = smoothstep(0.45, 0.95, lean_t)
		_last_cam_dist = 1.6

		var look_dir := base_fwd.rotated(head_up, look_yaw)
		var look_right := look_dir.cross(head_up).normalized()
		if look_right.length_squared() < 0.01: look_right = right_vec
		look_dir = look_dir.rotated(look_right, -look_pitch)

		camera.near = 0.025
		camera.fov = clampf(camera_fov_cockpit, 50.0, 115.0)
		eye_pos.y = maxf(eye_pos.y, sim_node.get_terrain_height_at(eye_pos.x, eye_pos.z) + 0.16)
		camera.global_position = eye_pos
		camera.look_at(eye_pos + look_dir * 10.0, head_up)
		return

	_last_fpv_window_open = 0.0
	camera.near = 0.15
	camera.fov = clampf(camera_fov_exterior, 45.0, 110.0)
	var is_orbit_dragging := false
	for role in active_touches.values():
		if role == "orbit":
			is_orbit_dragging = true
			break
	if is_orbit_dragging and camera_mode == View.ORBIT and app_state == AppState.PLAYING:
		_cam_manual_hold = maxf(_cam_manual_hold, 0.25)
	elif _cam_manual_hold > 0.0 and delta > 0.0:
		_cam_manual_hold = maxf(0.0, _cam_manual_hold - delta)
	var target := sim_node.get_orbit_center()
	var sim_dt := delta * (0.0 if (physics_frozen or app_state != AppState.PLAYING) else time_scale)
	if delta <= 0.0 or delta > 0.25 or target.distance_squared_to(smoothed_cam_target) > 100.0:
		smoothed_cam_target = target
		orbit_velocity = Vector3.ZERO
	else:
		# BeamNG.drive-style Orbit pivot: directly lock onto the vehicle's smoothed center of mass!
		# Zero velocity prediction/overshoot -> zero car shoot-ahead or rubber-banding in slow-motion!
		if sim_dt > 0.0001:
			var raw_vel := (target - smoothed_cam_target) / sim_dt
			orbit_velocity = orbit_velocity.lerp(raw_vel, 1.0 - exp(-12.0 * minf(delta, 0.05)))
		smoothed_cam_target = target

		var fwd_2d := Vector2(dir.x, dir.z)
		if app_state == AppState.PLAYING and sim_dt > 0.0 and fwd_2d.length_squared() > 0.04:
			var nose_heading := atan2(-fwd_2d.x, -fwd_2d.y)
			var up_y := sim_node.get_vehicle_up().y
			var horiz_spd := Vector2(orbit_velocity.x, orbit_velocity.z).length()
			var fwd_speed := orbit_velocity.dot(dir)
			var in_reverse_gear := (sim_node.get_current_gear() < 0) or is_reverse_engaged
			if not cam_reverse_look or up_y <= 0.5:
				_cam_reverse_active = false
			elif _cam_reverse_active:
				if fwd_speed > 0.35 or (not in_reverse_gear and fwd_speed > -0.35):
					_cam_reverse_active = false
			else:
				# Only engage reverse-look when reverse gear is actually engaged (never during a forward-gear spinout!)
				if in_reverse_gear and fwd_speed < -0.9:
					_cam_reverse_active = true
			var desired_heading := wrapf(nose_heading + PI, -PI, PI) if _cam_reverse_active else nose_heading
			if _cam_manual_hold > 0.0:
				# Preserve the exact world yaw while the player drags/holds the camera so turning the car
				# during manual look never causes a delayed jump sideways when the hold expires.
				var prev_world_yaw := orbit_heading + cam_orbit_yaw
				orbit_heading = desired_heading
				cam_orbit_yaw = wrapf(prev_world_yaw - orbit_heading, -PI, PI)
			else:
				# Smoothly follow the chassis heading (and gently swing around for reverse look when enabled).
				var heading_diff := absf(angle_difference(orbit_heading, desired_heading))
				var heading_rate := 4.2 if (_cam_reverse_active or heading_diff > 2.0) else 6.0
				orbit_heading = lerp_angle(orbit_heading, desired_heading, 1.0 - exp(-heading_rate * sim_dt))
				# When driving upright with auto-return enabled, smoothly recenter manual orbit offset to 0.
				if cam_auto_return and horiz_spd > 0.8 and up_y > 0.5 and absf(cam_orbit_yaw) > 0.0005:
					var recenter_rate := clampf(2.4 + horiz_spd * 0.25, 2.4, 5.5)
					cam_orbit_yaw = lerp_angle(cam_orbit_yaw, 0.0, 1.0 - exp(-recenter_rate * sim_dt))
	target = smoothed_cam_target
	if camera_mode == View.RAIL and app_state == AppState.PLAYING:
		var points := sim_node.get_camera_rail()
		if points.size() > 1:
			var t := rail_position * (points.size() - 1)
			var index := mini(floori(t), points.size() - 2)
			var closed := points.size() > 2 and points[0].distance_to(points[-1]) < 1.0
			var prev := posmod(index - 1, points.size() - 1) if closed else maxi(0, index - 1)
			var next := (index + 2) % (points.size() - 1) if closed else mini(index + 2, points.size() - 1)
			target = points[index].cubic_interpolate(points[index + 1], points[prev], points[next], t - index)
		elif points.size() == 1:
			target = points[0]
	var yaw := orbit_heading + cam_orbit_yaw
	var pitch := 0.20 if app_state == AppState.MENU else cam_orbit_pitch
	var dist := cam_orbit_dist * (1.06 if app_state == AppState.MENU else 1.0)
	var horiz := cos(pitch) * dist
	var vert := sin(pitch) * dist
	var cam_offset := Vector3(sin(yaw) * horiz, vert, cos(yaw) * horiz)
	var cam_pos := target + cam_offset
	cam_pos.y = maxf(cam_pos.y, sim_node.get_terrain_height_at(cam_pos.x, cam_pos.z) + 0.18)
	_last_cam_dist = cam_pos.distance_to(target)
	camera.global_position = cam_pos
	var look_target := target
	if app_state == AppState.MENU:
		# Frame the rotating showcase vehicle cleanly in the open right 2/3 beside the left sidebar
		var view_fwd := (look_target - cam_pos).normalized()
		var view_right := view_fwd.cross(Vector3.UP).normalized()
		look_target -= view_right * 1.15
	camera.look_at(look_target, Vector3.UP)

func _process(delta: float) -> void:
	if not _startup_ready:
		return
	_process_time_flow(delta)
	_update_render_timing(delta)
	var menu_scope := _menu_scope()
	if menu_scope and using_gamepad_hud:
		menu_nav.tick(menu_scope, delta)
		if menu_scope == gauge_editor:
			var pad := _get_gamepad_device_id()
			if pad >= 0:
				var offset := Vector2(Input.get_joy_axis(pad, JOY_AXIS_RIGHT_X), Input.get_joy_axis(pad, JOY_AXIS_RIGHT_Y))
				if offset.length() > gamepad_deadzone:
					gauge_anchor = (gauge_anchor + offset * delta * 0.55).clamp(Vector2.ZERO, Vector2.ONE)
					if gauge_editor.has_method("_sync_all_handles"):
						gauge_editor._sync_all_handles()
	var frame_t0 := Time.get_ticks_usec()
	if not _terrain_uv_scroll_mats.is_empty():
		for sc_item in _terrain_uv_scroll_mats:
			var sc_mat: StandardMaterial3D = sc_item["mat"]
			if sc_mat != null:
				sc_mat.uv1_offset.x = fmod(sc_mat.uv1_offset.x + float(sc_item["u"]) * delta, 100.0)
				sc_mat.uv1_offset.y = fmod(sc_mat.uv1_offset.y + float(sc_item["v"]) * delta, 100.0)
	if mp_client != null:
		mp_client.tick(delta)

	if app_state == AppState.PLAYING:
		if radial_menu.visible:
			var pad := _get_gamepad_device_id()
			if pad >= 0:
				radial_menu.set_gamepad_aim(Vector2(Input.get_joy_axis(pad, JOY_AXIS_LEFT_X), Input.get_joy_axis(pad, JOY_AXIS_LEFT_Y)))
		if move_vehicle_mode:
			_step_move_vehicle(delta)
			_update_couplers_panel_and_3d_markers(delta)
		elif is_walking:
			var sim_dt_wk := delta * (0.0 if physics_frozen else time_scale)
			sim_node.set_throttle(0.0)
			sim_node.set_brake(0.0)
			sim_node.set_steering(0.0)
			var pt0 := Time.get_ticks_usec()
			_queue_sim_step(sim_dt_wk)
			var pt1 := Time.get_ticks_usec()
			_update_all_vehicle_visuals()
			var pt2 := Time.get_ticks_usec()
			tire_effects.update_effects(sim_node, sim_dt_wk)
			var pt3 := Time.get_ticks_usec()
			_prof_phys_ms = lerpf(_prof_phys_ms, _phys_step_ms(pt1 - pt0), 0.25)
			_prof_vis_ms = lerpf(_prof_vis_ms, float(pt2 - pt1) * 0.001, 0.25)
			_prof_fx_ms = lerpf(_prof_fx_ms, float(pt3 - pt2) * 0.001, 0.25)
			_step_walk_mode(delta)
			_update_explosion_fx(sim_dt_wk)
		elif camera_mode == View.FREE:
			_step_freecam(delta)
			var sim_dt_fc := delta * (0.0 if physics_frozen else time_scale)
			var pt0 := Time.get_ticks_usec()
			_queue_sim_step(sim_dt_fc)
			var pt1 := Time.get_ticks_usec()
			_update_all_vehicle_visuals()
			var pt2 := Time.get_ticks_usec()
			tire_effects.update_effects(sim_node, sim_dt_fc)
			var pt3 := Time.get_ticks_usec()
			_prof_phys_ms = lerpf(_prof_phys_ms, _phys_step_ms(pt1 - pt0), 0.25)
			_prof_vis_ms = lerpf(_prof_vis_ms, float(pt2 - pt1) * 0.001, 0.25)
			_prof_fx_ms = lerpf(_prof_fx_ms, float(pt3 - pt2) * 0.001, 0.25)
			_update_explosion_fx(sim_dt_fc)
			_update_couplers_panel_and_3d_markers(delta)
		else:
			_gather_driving_inputs(delta)
			var sim_dt := delta * (0.0 if physics_frozen else time_scale)
			var pt0 := Time.get_ticks_usec()
			_queue_sim_step(sim_dt)
			var pt1 := Time.get_ticks_usec()
			_update_all_vehicle_visuals()
			var pt2 := Time.get_ticks_usec()
			tire_effects.update_effects(sim_node, sim_dt)
			var pt3 := Time.get_ticks_usec()
			_prof_phys_ms = lerpf(_prof_phys_ms, _phys_step_ms(pt1 - pt0), 0.25)
			_prof_vis_ms = lerpf(_prof_vis_ms, float(pt2 - pt1) * 0.001, 0.25)
			_prof_fx_ms = lerpf(_prof_fx_ms, float(pt3 - pt2) * 0.001, 0.25)
			_update_explosion_fx(sim_dt)
			_update_commands_panel_live()
			_update_couplers_panel_and_3d_markers(delta)
			_refresh_signals_ui()
			if live_repair_enabled and (_live_repair_holding or _live_repair_auto_timer > 0.0):
				if _live_repair_auto_timer > 0.0:
					_live_repair_auto_timer = maxf(0.0, _live_repair_auto_timer - delta)
				var still_dmg: bool = sim_node.repair_active_vehicle_step(delta)
				if not still_dmg and _live_repair_auto_timer > 0.0:
					_live_repair_auto_timer = 0.0
					_show_hud_toast("VEHICLE REPAIRED IN PLACE")
	elif app_state == AppState.MENU or app_state == AppState.MAP_SELECT or app_state == AppState.VEHICLE_SELECT:
		cam_orbit_yaw += delta * 0.14

	if _hud_toast_timer > 0.0:
		_hud_toast_timer -= delta
		if _hud_toast_timer <= 0.0 and hud_toast_panel != null:
			hud_toast_panel.visible = false
	if not _status_feed_extras.is_empty():
		var ei := _status_feed_extras.size() - 1
		while ei >= 0:
			var entry: Dictionary = _status_feed_extras[ei]
			entry["timer"] = float(entry["timer"]) - delta
			if float(entry["timer"]) <= 0.0:
				var ep: Control = entry.get("panel", null)
				if is_instance_valid(ep):
					ep.queue_free()
				_status_feed_extras.remove_at(ei)
			ei -= 1

	_update_camera(delta)
	if app_state == AppState.PLAYING:
		_update_walk_interactive_handles()
	elif walk_handles_layer != null:
		for hb in _walk_handle_buttons:
			if is_instance_valid(hb):
				hb.visible = false
	_update_road_headlights()
	_update_other_headlights()
	_update_dynamic_reflections(delta)
	_update_mirrors(delta)
	_update_tether_and_grab_visuals()
	_update_terrain_chunk_lod(false)

	last_frame_time_ms = float(Time.get_ticks_usec() - frame_t0) * 0.001
	_prof_frame_ms = lerpf(_prof_frame_ms, clampf(delta * 1000.0, 0.1, 200.0), 0.15)

	if hud_root.visible:
		var hud_t0 := Time.get_ticks_usec()
		var t: Dictionary = sim_node.get_telemetry_dict()
		var fps := Engine.get_frames_per_second()
		_monitor_low_fps_for_lite_prompt(delta, float(fps))
		var vname := str(t.get("name", "Vehicle"))
		var spd := float(t.get("speed_kmh", 0.0))
		var rpm := float(t.get("rpm", 0.0))
		var gear := str(t.get("gear_str", "N"))
		var def_b := int(t.get("deformed_beams", 0))
		var brk_b := int(t.get("broken_beams", 0))
		is_reverse_engaged = (int(t.get("gear", 0)) < 0)
		_hud_frame_counter += 1
		var hud_changed: bool = (absf(spd - _last_hud_spd) > 0.20 or absf(rpm - _last_hud_rpm) > 14.0 or gear != _last_hud_gear)
		if hud_changed or (_hud_frame_counter % 4 == 0):
			_last_hud_spd = spd
			_last_hud_rpm = rpm
			_last_hud_gear = gear
			var brake_on := bool(t.get("parking_brake", false))
			var signals := int(t.get("blinker_mode", 0)) if bool(t.get("blinker_phase", false)) else 0
			var hl_mode := int(t.get("headlight_mode", 0))
			var fog_on := bool(t.get("fog_lights", false))
			var bcn_on := bool(t.get("beacons", false))
			var eng_temp := float(t.get("engine_temp_c", 82.0))
			var fuel_lvl := float(t.get("fuel_level", 1.0))
			var oil_low := bool(t.get("oil_pressure_low", false))
			var eng_szd := bool(t.get("engine_seized", false))
			var is_ice := bool(t.get("has_ice_engine", true))
			gauge_cluster.set_indicators(brake_on, signals, hl_mode, fog_on, bcn_on)
			gauge_cluster.set_engine_vitals(eng_temp, fuel_lvl, oil_low, eng_szd, is_ice)
			gauge_cluster.set_values(spd, rpm, gear)
			if dash_viewport.render_target_update_mode != SubViewport.UPDATE_DISABLED:
				dash_gauges.set_indicators(brake_on, signals, hl_mode, fog_on, bcn_on)
				dash_gauges.set_engine_vitals(eng_temp, fuel_lvl, oil_low, eng_szd, is_ice)
				dash_gauges.set_values(spd, rpm, gear)
		# Drain physical fuel-tank explosion events (local + multiplayer) & engine seizure audio
		var exp_evts: Array = sim_node.drain_explosion_events()
		for ev in exp_evts:
			var epos: Vector3 = ev.get("pos", Vector3.ZERO)
			var erad: float = float(ev.get("radius", 6.0))
			var eai: int = int(ev.get("actor_idx", sim_node.get_active_vehicle_index()))
			tire_effects.spawn_explosion_burst(epos, erad, eai)
			_spawn_explosion_fx(epos)
			vehicle_audio.play_explosion(1.0)
		if sim_node.pop_engine_seize_event():
			vehicle_audio.play_engine_seize()
			_show_hud_toast("ENGINE SEIZED!")
		var fire_int := float(t.get("fire_intensity", 0.0))
		vehicle_audio.update_fire_audio(fire_int)
		if _photo_flash_timer > 0.0 and photo_flash_rect != null:
			_photo_flash_timer = maxf(0.0, _photo_flash_timer - delta)
			photo_flash_rect.color.a = clampf(_photo_flash_timer / 0.28, 0.0, 1.0) * 0.85
			photo_flash_rect.visible = _photo_flash_timer > 0.005
		if _lod_in_cockpit != (camera_mode == View.COCKPIT and not is_walking):
			_update_vehicle_lod_visibility()
		vehicle_audio.update_from_telemetry(t, time_scale, delta, camera_mode == View.COCKPIT)
		# Dynamic 3D Acoustics: cabin muffling, turning toward driver window, open doors & exterior camera distance rolloff!
		var cam_d := camera.global_position.distance_to(sim_node.get_vehicle_position()) if camera != null else 5.0
		_last_cam_dist = cam_d
		var open_door_frac := 0.0
		if camera_mode == View.COCKPIT:
			var pmask := sim_node.get_panel_open_mask_for(sim_node.get_active_vehicle_index())
			if pmask != 0:
				open_door_frac = 0.85
			else:
				for cmd in sim_node.get_vehicle_commands():
					var clbl := str(cmd.get("label", "")).to_lower()
					if clbl.find("door") != -1 or clbl.find("window") != -1 or clbl.find("двер") != -1:
						open_door_frac = maxf(open_door_frac, float(cmd.get("progress", 0.0)))
		vehicle_audio.acoustics_enabled = audio_acoustics_enabled
		vehicle_audio.update_acoustics(camera_mode == View.COCKPIT and not is_walking, _last_fpv_window_open, open_door_frac, cam_d, delta)
		# Detect new physical tyre punctures / blowouts!
		var p_evts := int(t.get("puncture_event_count", 0))
		if p_evts > _last_puncture_events:
			_last_puncture_events = p_evts
			var p_wheel := int(t.get("last_punctured_wheel", -1))
			if p_wheel >= 0:
				vehicle_audio.play_tyre_puncture()
				_show_hud_toast(Loc.rf("ПРОКОЛ ШИНЫ! Колесо #%d" if language_code == "ru" else "TYRE PUNCTURE! Wheel #%d") % (p_wheel + 1), 2.6)
			if tyres_panel != null and tyres_panel.visible:
				_refresh_tyres_panel()
		elif p_evts < _last_puncture_events:
			_last_puncture_events = p_evts
		if tyres_panel != null and tyres_panel.visible and (_hud_frame_counter % 8 == 0):
			_refresh_tyres_panel()
		if _hud_frame_counter % 10 == 0:
			_update_gas_station_proximity()
		if gamepad_rumble:
			var gp_id := _get_gamepad_device_id()
			if gp_id >= 0:
				var slip_v := float(t.get("wheel_slip", 0.0))
				if brk_b > _last_impact_broken:
					Input.start_joy_vibration(gp_id, 0.55, 0.75, 0.16)
				elif slip_v > 5.0:
					Input.start_joy_vibration(gp_id, clampf((slip_v - 4.5) * 0.08, 0.08, 0.35), 0.0, 0.08)
		_last_impact_broken = brk_b
		if vehicle_panel.visible and (_hud_frame_counter % 4 == 0):
			_refresh_vehicle_panel()
		_damage_poll_counter += 1
		if _damage_poll_counter >= 6:
			_damage_poll_counter = 0
			damage_diagram.set_damage_zones(sim_node.get_damage_zones())
			_update_status_pill_display(vname, fps, def_b, brk_b)
			_update_xray_telemetry_hud()
			if profiler_panel != null:
				var show_prof := (profiler_overlay_enabled or developer_mode) and (not photo_mode_active)
				profiler_panel.visible = show_prof
				var vp := get_viewport()
				if show_prof and profiler_label != null:
					var dc := int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME))
					var objs := int(Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME))
					var prims := Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME) / 1000.0
					var gpu_ms := 0.0
					var rcpu_ms := 0.0
					var vp_w := 0
					var vp_h := 0
					var r_sc := 1.0
					if vp != null:
						var vrid := vp.get_viewport_rid()
						gpu_ms = RenderingServer.viewport_get_measured_render_time_gpu(vrid)
						rcpu_ms = RenderingServer.viewport_get_measured_render_time_cpu(vrid) + RenderingServer.get_frame_setup_time_cpu()
						vp_w = int(vp.size.x)
						vp_h = int(vp.size.y)
						r_sc = vp.scaling_3d_scale
					var shd_str := "OFF"
					if sun_light != null and sun_light.shadow_enabled:
						shd_str = "ORTH" if sun_light.directional_shadow_mode == DirectionalLight3D.SHADOW_ORTHOGONAL else ("4SPL" if sun_light.directional_shadow_mode == DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS else "2SPL")
					var glow_i := 1 if (world_env != null and world_env.environment != null and world_env.environment.glow_enabled) else 0
					var p_names: PackedStringArray = PackedStringArray(["VL", "LOW", "MED", "HI", "CST"])
					var p_lbl: String = p_names[clampi(gfx_preset, 0, 4)]
					var phys_lbl := "LITE" if physics_detail > 0 else "FULL"
					var main_ms := last_frame_time_ms + _prof_hud_ms
					profiler_label.text = "Frame %.1fms | CPU %.1f (Phys %.1f • Vis %.1f • FX %.1f • HUD %.1f) | RCPU %.1f • GPU %.1fms\n%d DC • %.0fK tris • %d obj | %dx%d (%.0f%%) • %s • Shd:%s • Ref:%d • Mir:%d • Glow:%d • %s • Lim:%d" % [
						_prof_frame_ms, main_ms, _prof_phys_ms, _prof_vis_ms, _prof_fx_ms, _prof_hud_ms, rcpu_ms, gpu_ms,
						dc, prims, objs, vp_w, vp_h, r_sc * 100.0, p_lbl, shd_str, reflections_quality, mirrors_quality, glow_i, phys_lbl, frame_limit
					]
		_prof_hud_ms = lerpf(_prof_hud_ms, float(Time.get_ticks_usec() - hud_t0) * 0.001, 0.25)

	# Must stay the last simulation call of the frame (any later call would wait for the worker).
	if _pending_sim_dt >= 0.0:
		sim_node.step_simulation_async(_pending_sim_dt)
		_pending_sim_dt = -1.0

func _queue_sim_step(dt: float) -> void:
	if async_physics and sim_node.has_method("step_simulation_async"):
		_pending_sim_dt = dt
	else:
		sim_node.step_simulation(dt)

func _phys_step_ms(inline_us: int) -> float:
	if async_physics:
		return float(sim_node.get_physics_step_time_ms())
	return float(inline_us) * 0.001

# ----------------------------------------------------------------------------
# Build 11 Systems: Road Headlights (SpotLight3D), Node Grabber, Tow Ropes/Ties
# ----------------------------------------------------------------------------
func _trigger_ties_or_slings() -> bool:
	if sim_node == null:
		return false
	var ties_res: int = sim_node.toggle_ties(-1)
	if ties_res > 0:
		_show_hud_toast("SLINGS ATTACHED (%d)" % ties_res)
		_update_commands_panel_live()
		return true
	elif ties_res < 0:
		_show_hud_toast("SLINGS RELEASED")
		_update_commands_panel_live()
		return true
	if sim_node.has_method("get_tie_status"):
		var st: Dictionary = sim_node.get_tie_status()
		if int(st.get("total", 0)) > 0:
			_show_hud_toast("NO TARGET WITHIN SLING REACH")
			return true
	return false

func _trigger_hooks_or_ropes(always_toast_empty: bool = true) -> bool:
	if sim_node == null or not sim_node.has_method("get_hook_infos"):
		return false
	var hooks: Array = sim_node.get_hook_infos()
	var has_crane_hook := false
	for hi in hooks:
		if bool(hi.get("is_crane_hook", false)):
			has_crane_hook = true
			break
	# On cranes that attach cargo via RoR `ties` slings (e.g. Terex-RT-130), prefer slings on L/O!
	var tie_st: Dictionary = sim_node.get_tie_status() if sim_node.has_method("get_tie_status") else {}
	var has_crane_ties := bool(tie_st.get("is_crane_ties", false)) and int(tie_st.get("total", 0)) > 0
	if has_crane_ties and not has_crane_hook:
		return _trigger_ties_or_slings()
	if not hooks.is_empty():
		var res: int = sim_node.toggle_hooks(-1)
		if res > 0:
			_show_hud_toast("HOOK LOCKED (%d)" % res if res > 1 else "HOOK LOCKED")
			_update_commands_panel_live()
			return true
		elif res < 0:
			_show_hud_toast("HOOK RELEASED")
			_update_commands_panel_live()
			return true
	if has_crane_ties:
		return _trigger_ties_or_slings()
	if always_toast_empty or has_crane_hook:
		_show_hud_toast("NO TARGET NEAR HOOK (MOVE CLOSER & PRESS L)")
		return true
	return false

func _trigger_tow_or_ties() -> void:
	if sim_node == null:
		return
	var ties_res: int = sim_node.toggle_ties(-1)
	if ties_res != 0:
		_show_hud_toast("SLINGS ATTACHED (%d)" % ties_res if ties_res > 0 else "SLINGS RELEASED")
		_update_commands_panel_live()
		return
	if sim_node.has_method("get_hook_infos"):
		var hooks: Array = sim_node.get_hook_infos()
		var has_crane_hook := false
		for hi in hooks:
			if bool(hi.get("is_crane_hook", false)):
				has_crane_hook = true
				break
		if has_crane_hook:
			_trigger_hooks_or_ropes(true)
			return
	var lg_res: int = sim_node.toggle_lockgroups(-1)
	if lg_res != 0:
		_show_hud_toast("LOCKGROUPS LOCKED (%d)" % lg_res if lg_res > 0 else "LOCKGROUPS RELEASED")
		return
	var prev_tethers: Array = sim_node.get_active_tethers()
	var res: int = sim_node.toggle_quick_tow_rope()
	if res > 0:
		_show_hud_toast("TOW ROPE ATTACHED")
		if mp_client != null and mp_client.in_room:
			var cur_tethers: Array = sim_node.get_active_tethers()
			for td in cur_tethers:
				if int(td.get("id", -1)) == res:
					var target_actor := int(td.get("actor_b", -1))
					var target_pid: int = mp_client.find_peer_id_for_actor(target_actor)
					if target_pid > 0:
						mp_client.send_tether_update("attach", target_pid, int(td.get("node_a", 0)), int(td.get("node_b", 0)), float(td.get("rest_len", -1.0)), 0)
					break
	elif res < 0:
		_show_hud_toast("TOW ROPE DETACHED")
		if mp_client != null and mp_client.in_room:
			for td in prev_tethers:
				var target_pid: int = mp_client.find_peer_id_for_actor(int(td.get("actor_b", -1)))
				if target_pid <= 0:
					target_pid = mp_client.find_peer_id_for_actor(int(td.get("actor_a", -1)))
				if target_pid > 0:
					mp_client.send_tether_update("detach", target_pid, 0, 0, 0.0, 0)
	else:
		_show_hud_toast("NO NEARBY VEHICLE FOR TOW ROPE (<18m)")

func _is_node_grab_overlay_active() -> bool:
	return (app_state == AppState.PLAYING) and (not photo_mode_active) and (
		node_grab_mode or _grab_active or _grab_ctrl_override or Input.is_key_pressed(KEY_CTRL)
	)

func adjust_node_grab_strength(delta_pct: int) -> void:
	_grab_strength_pct = clampi(_grab_strength_pct + delta_pct, 10, 300)
	if _grab_active and sim_node != null:
		var info: Dictionary = sim_node.get_node_grab_info()
		var tpos: Vector3 = info.get("target_pos", Vector3.ZERO)
		sim_node.set_node_grab(_grab_actor_idx, _grab_node_idx, tpos, float(_grab_strength_pct) / 100.0)
	_update_node_grab_hud_pill()

func _update_node_grab_hud_pill() -> void:
	var show_pill := _is_node_grab_overlay_active()
	if not show_pill:
		if _grab_hud_pill != null:
			_grab_hud_pill.visible = false
		return
	if _grab_hud_pill == null and hud_root != null:
		_grab_hud_pill = PanelContainer.new()
		_grab_hud_pill.name = "NodeGrabStrengthPill"
		_grab_hud_pill.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_grab_hud_pill.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		# Clean minimalist dark glass card with ZERO colored border, placed under DamageDiagram on the left
		_style_panel(_grab_hud_pill, Color(0.05, 0.07, 0.10, 0.84), Color(0.0, 0.0, 0.0, 0.0), 8, 12, 7, 0)
		_grab_hud_lbl = Label.new()
		_grab_hud_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
		_grab_hud_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		_grab_hud_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_grab_hud_lbl.add_theme_font_size_override("font_size", 12)
		_grab_hud_lbl.add_theme_color_override("font_color", Color(0.94, 0.96, 0.99, 0.96))
		_grab_hud_pill.add_child(_grab_hud_lbl)
		if _status_feed_box != null:
			_status_feed_box.add_child(_grab_hud_pill)
			_status_feed_box.move_child(_grab_hud_pill, 0)
		else:
			_grab_hud_pill.set_anchors_preset(Control.PRESET_TOP_LEFT)
			_grab_hud_pill.offset_left = 10.0
			_grab_hud_pill.offset_top = 266.0
			hud_root.add_child(_grab_hud_pill)
	if _grab_hud_pill != null and _grab_hud_lbl != null:
		if _grab_active:
			_grab_hud_lbl.text = (
				"Захват узла  •  Сила: %d%%\nКолесо: сила  •  Shift+колесо: дистанция  •  СКМ: закрепить"
				if language_code == "ru"
				else "Node Grab  •  Force: %d%%\nWheel: Force  •  Shift+Wheel: Dist  •  MMB: Pin"
			) % _grab_strength_pct
		else:
			_grab_hud_lbl.text = (
				"Захват узлов  •  Сила: %d%%\nЛКМ: тянуть узел  •  Колесо: сила"
				if language_code == "ru"
				else "Node Grab  •  Force: %d%%\nLMB: Pull Node  •  Wheel: Force"
			) % _grab_strength_pct
		_grab_hud_pill.visible = true

func _begin_node_grab(screen_pos: Vector2, touch_id: int) -> bool:
	if camera == null or sim_node == null:
		return false
	var ray_o := camera.project_ray_origin(screen_pos)
	var ray_d := camera.project_ray_normal(screen_pos)
	var hit: Dictionary = sim_node.pick_nearest_node(ray_o, ray_d, 45.0)
	if not bool(hit.get("found", false)):
		return false
	_grab_active = true
	_grab_actor_idx = int(hit.get("actor_idx", -1))
	_grab_node_idx = int(hit.get("node_idx", -1))
	var npos: Vector3 = hit.get("pos", Vector3.ZERO)
	_grab_dist = clampf(ray_o.distance_to(npos), 1.5, 35.0)
	_grab_touch_id = touch_id
	sim_node.set_node_grab(_grab_actor_idx, _grab_node_idx, npos, float(_grab_strength_pct) / 100.0)
	_update_node_grab_hud_pill()
	return true

func _update_node_grab_pos(screen_pos: Vector2) -> void:
	if not _grab_active or camera == null or sim_node == null:
		return
	var ray_o := camera.project_ray_origin(screen_pos)
	var ray_d := camera.project_ray_normal(screen_pos)
	var target_pos := ray_o + ray_d * _grab_dist
	sim_node.set_node_grab(_grab_actor_idx, _grab_node_idx, target_pos, float(_grab_strength_pct) / 100.0)

func _end_node_grab() -> void:
	_grab_active = false
	_grab_actor_idx = -1
	_grab_node_idx = -1
	_grab_touch_id = -999
	if sim_node != null:
		sim_node.clear_node_grab()
	_update_node_grab_hud_pill()

func _pin_current_grab_node() -> void:
	if not _grab_active or sim_node == null:
		return
	var info: Dictionary = sim_node.get_node_grab_info()
	var tpos: Vector3 = info.get("target_pos", Vector3.ZERO)
	var tid: int = sim_node.add_world_pin_tether(_grab_actor_idx, _grab_node_idx, tpos)
	_end_node_grab()
	if tid > 0:
		_show_hud_toast("NODE PINNED TO WORLD")

func _ensure_headlight_spots() -> void:
	if _headlight_spots.size() >= 4:
		return
	for i in range(_headlight_spots.size(), 4):
		var sp := SpotLight3D.new()
		sp.name = "RoadHeadlightSpot_%d" % i
		sp.shadow_enabled = false # Shadowless -> zero extra shadow pass cost!
		sp.light_color = Color(1.0, 0.96, 0.86)
		sp.light_energy = 5.0
		sp.spot_range = 64.0
		sp.spot_angle = 36.0
		sp.spot_angle_attenuation = 1.4
		sp.spot_attenuation = 1.25
		sp.visible = false
		add_child(sp)
		_headlight_spots.append(sp)

# Road beams for the other vehicles in the scene: one shadowless spot per vehicle (centred between
# its headlights), only at dusk/night and only for the nearest few, so the cost stays flat on phones.
func _update_other_headlights() -> void:
	var max_spots := 2 if OS.get_name() in ["Android", "iOS"] else 4
	var cands: Array = []
	if sim_node != null and light_dynamic_headlights and time_of_day != 0 and app_state == AppState.PLAYING:
		var cam := get_viewport().get_camera_3d()
		var cam_pos := cam.global_position if cam != null else Vector3.ZERO
		var active_idx: int = sim_node.get_active_vehicle_index()
		for vi in range(int(sim_node.get_vehicle_count())):
			if vi == active_idx:
				continue
			var xfs: Array = sim_node.get_headlight_transforms_for(vi)
			if xfs.is_empty():
				continue
			var p := Vector3.ZERO
			var n := mini(2, xfs.size())
			for k in range(n):
				p += (xfs[k] as Transform3D).origin
			p /= float(n)
			var d2 := p.distance_squared_to(cam_pos)
			if d2 > 160.0 * 160.0:
				continue
			cands.append([d2, p, (xfs[0] as Transform3D).basis])
	cands.sort_custom(func(a: Array, b: Array) -> bool: return float(a[0]) < float(b[0]))
	while _other_headlight_spots.size() < mini(max_spots, cands.size()):
		var sp := SpotLight3D.new()
		sp.name = "OtherHeadlightSpot_%d" % _other_headlight_spots.size()
		sp.shadow_enabled = false
		sp.light_color = Color(1.0, 0.95, 0.84)
		sp.spot_angle = 42.0
		sp.spot_angle_attenuation = 1.4
		sp.spot_attenuation = 1.25
		add_child(sp)
		_other_headlight_spots.append(sp)
	var energy := maxf(6.5, LIGHTING.headlight_energy(_tod_weights))
	for i in range(_other_headlight_spots.size()):
		var sp := _other_headlight_spots[i]
		if i >= cands.size() or i >= max_spots:
			sp.visible = false
			continue
		var b: Basis = cands[i][2]
		var fwd := -b.z.normalized()
		var up := b.y.normalized()
		var pos: Vector3 = cands[i][1] + fwd * 0.12
		sp.visible = true
		# Two lamps merged into one light: roughly double energy, a bit wider.
		sp.light_energy = energy * 1.6
		sp.spot_range = 64.0
		sp.global_position = pos
		sp.look_at(pos + (fwd - up * 0.13).normalized() * 18.0, up)

func _update_road_headlights() -> void:
	if sim_node == null or sim_node.get_vehicle_count() <= 0:
		for sp in _headlight_spots:
			if is_instance_valid(sp): sp.visible = false
		return
	var active_idx: int = sim_node.get_active_vehicle_index()
	var lst: Dictionary = sim_node.get_light_state_for(active_idx)
	var hl_mode: int = int(lst.get("headlight_mode", 1 if bool(lst.get("headlights", false)) else 0))
	var fog_on: bool = bool(lst.get("fog_lights", false))
	var beam_active: bool = (hl_mode > 0 or fog_on) and light_dynamic_headlights
	if not beam_active:
		for sp in _headlight_spots:
			if is_instance_valid(sp): sp.visible = false
		return
	_ensure_headlight_spots()
	var base_energy := LIGHTING.headlight_energy(_tod_weights)
	var energy := base_energy * (1.50 if hl_mode >= 2 else (1.0 if hl_mode == 1 else 0.72))
	if fog_on and hl_mode >= 1:
		energy *= 1.15
	var sp_range := 112.0 if hl_mode >= 2 else (64.0 if hl_mode == 1 else 36.0)
	var sp_angle := 44.0 if (hl_mode >= 2 or fog_on) else 36.0
	var sp_col := Color(0.95, 0.97, 1.0) if hl_mode >= 2 else (Color(1.0, 0.91, 0.72) if (fog_on and hl_mode == 0) else Color(1.0, 0.96, 0.86))
	var fwd := sim_node.get_vehicle_direction().normalized()
	if fwd.length_squared() < 0.01:
		fwd = Vector3(-1.0, 0.0, 0.0)
	var up := sim_node.get_vehicle_up().normalized()
	if up.length_squared() < 0.01:
		up = Vector3.UP
	var right := fwd.cross(up).normalized()
	if right.length_squared() < 0.01:
		right = Vector3(0.0, 0.0, -1.0)
	up = right.cross(fwd).normalized()

	var hl_xforms: Array = sim_node.get_headlight_transforms()
	var aim_pitch := 0.05 if hl_mode >= 2 else (0.20 if (fog_on and hl_mode == 0) else 0.13)
	var aim_dir := (fwd - up * aim_pitch).normalized()
	var positions: Array[Vector3] = []
	for xf in hl_xforms:
		if xf is Transform3D and positions.size() < 4:
			positions.append((xf as Transform3D).origin + fwd * 0.12)
	var aux_scale := 0.68 if positions.size() > 2 else 1.0
	for i in range(_headlight_spots.size()):
		var sp := _headlight_spots[i]
		if i >= positions.size():
			sp.visible = false
			continue
		var is_aux := (i >= 2)
		sp.visible = true
		sp.light_energy = energy * (0.62 if is_aux else aux_scale)
		sp.light_color = Color(0.95, 0.98, 1.0) if (is_aux and hl_mode >= 2) else sp_col
		sp.spot_range = sp_range * (1.15 if (is_aux and hl_mode >= 2) else 1.0)
		sp.spot_angle = sp_angle * (0.85 if is_aux else 1.0)
		sp.global_position = positions[i]
		sp.look_at(positions[i] + aim_dir * 18.0, up)

func _update_tether_and_grab_visuals() -> void:
	if sim_node == null:
		return
	var tethers: Array = sim_node.get_active_tethers()
	var rope_cables: Array = sim_node.get_active_rope_cables() if sim_node.has_method("get_active_rope_cables") else []
	var grab_info: Dictionary = sim_node.get_node_grab_info()
	var has_grab := bool(grab_info.get("active", false))
	var ctrl_held := _grab_ctrl_override or Input.is_key_pressed(KEY_CTRL)
	var show_grab_nodes := (app_state == AppState.PLAYING) and (not photo_mode_active) and (ctrl_held or (node_grab_mode and node_grab_mesh_visible))
	_update_node_grab_hud_pill()

	# 1. Realistic 3D cylindrical shaded metallic cables, crane hoist wires & slings (authentic RoR look, ZERO yellow dots!)
	var has_cables := (not tethers.is_empty()) or (not rope_cables.is_empty())
	if not has_cables:
		if _cable_mesh_inst != null:
			_cable_mesh_inst.visible = false
	else:
		if _cable_mesh_inst == null:
			_cable_imm = ImmediateMesh.new()
			_cable_mesh_inst = MeshInstance3D.new()
			_cable_mesh_inst.name = "SteelCableMesh"
			_cable_mesh_inst.mesh = _cable_imm
			_cable_mesh_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			var cmat := StandardMaterial3D.new()
			cmat.vertex_color_use_as_albedo = true
			cmat.metallic = 0.65
			cmat.roughness = 0.40
			cmat.cull_mode = BaseMaterial3D.CULL_BACK
			_cable_mesh_inst.material_override = cmat
			add_child(_cable_mesh_inst)

		var cable_verts := [0]
		_cable_imm.clear_surfaces()
		var add_3d_cable := func(pa: Vector3, pb: Vector3, col: Color, rad: float) -> void:
			var seg := pb - pa
			var seg_len_sq := seg.length_squared()
			if seg_len_sq < 0.0004:
				return
			if cable_verts[0] == 0:
				_cable_imm.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
			var dir := seg / sqrt(seg_len_sq)
			var up_ref := Vector3.UP if absf(dir.y) < 0.92 else Vector3.RIGHT
			var u := dir.cross(up_ref).normalized()
			var v := dir.cross(u).normalized()
			const SIDES := 6
			for si in range(SIDES):
				var a0 := TAU * float(si) / float(SIDES)
				var a1 := TAU * float((si + 1) % SIDES) / float(SIDES)
				var n0 := u * cos(a0) + v * sin(a0)
				var n1 := u * cos(a1) + v * sin(a1)
				var p0a := pa + n0 * rad
				var p1a := pa + n1 * rad
				var p0b := pb + n0 * rad
				var p1b := pb + n1 * rad
				_cable_imm.surface_set_color(col)
				_cable_imm.surface_set_normal(n0)
				_cable_imm.surface_add_vertex(p0a)
				_cable_imm.surface_set_color(col)
				_cable_imm.surface_set_normal(n1)
				_cable_imm.surface_add_vertex(p1a)
				_cable_imm.surface_set_color(col)
				_cable_imm.surface_set_normal(n1)
				_cable_imm.surface_add_vertex(p1b)
				_cable_imm.surface_set_color(col)
				_cable_imm.surface_set_normal(n0)
				_cable_imm.surface_add_vertex(p0a)
				_cable_imm.surface_set_color(col)
				_cable_imm.surface_set_normal(n1)
				_cable_imm.surface_add_vertex(p1b)
				_cable_imm.surface_set_color(col)
				_cable_imm.surface_set_normal(n0)
				_cable_imm.surface_add_vertex(p0b)
				cable_verts[0] += 6

		for rc in rope_cables:
			var pa: Vector3 = rc.get("pos_a", Vector3.ZERO)
			var pb: Vector3 = rc.get("pos_b", Vector3.ZERO)
			var kind: int = int(rc.get("kind", 0))
			var rad: float = clampf(float(rc.get("radius", 0.011)), 0.007, 0.028)
			var col := Color(0.26, 0.29, 0.33) if kind == 0 else Color(0.36, 0.40, 0.45)
			add_3d_cable.call(pa, pb, col, rad)

		for td in tethers:
			var pa: Vector3 = td.get("pos_a", Vector3.ZERO)
			var pb: Vector3 = td.get("pos_b", Vector3.ZERO)
			var kind: int = int(td.get("kind", 0))
			if kind == 2 and pa.distance_squared_to(pb) < 0.0225:
				continue
			var col := Color(0.52, 0.56, 0.62) # braided steel tow rope
			var rad := 0.014
			if kind == 1:
				col = Color(0.32, 0.36, 0.42) # heavy steel crane sling / cargo tie wire
				rad = 0.013
			elif kind == 2:
				col = Color(0.42, 0.46, 0.52)
				rad = 0.011
			elif kind == 3:
				col = Color(0.68, 0.46, 0.24)
				rad = 0.012
			add_3d_cable.call(pa, pb, col, rad)

		if cable_verts[0] > 0:
			_cable_imm.surface_end()
			_cable_mesh_inst.visible = true
		else:
			_cable_mesh_inst.visible = false

	# 2. Unshaded Node Grabber overlay (ONLY visible when Node Grabber is active!)
	if not has_grab and not show_grab_nodes:
		if _tether_mesh_inst != null:
			_tether_mesh_inst.visible = false
		return
	if _tether_mesh_inst == null:
		_tether_imm = ImmediateMesh.new()
		_tether_mesh_inst = MeshInstance3D.new()
		_tether_mesh_inst.name = "TetherCableOverlay"
		_tether_mesh_inst.mesh = _tether_imm
		_tether_mesh_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.vertex_color_use_as_albedo = true
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.no_depth_test = true
		mat.render_priority = 12
		mat.cull_mode = BaseMaterial3D.CULL_DISABLED
		_tether_mesh_inst.material_override = mat
		add_child(_tether_mesh_inst)

	var grab_verts := [0]
	_tether_imm.clear_surfaces()
	var cam_pos := camera.global_position if camera != null else Vector3.ZERO
	var cam_right := camera.global_basis.x if camera != null else Vector3.RIGHT
	var cam_up := camera.global_basis.y if camera != null else Vector3.UP
	var add_node_dot := func(p: Vector3, col: Color, rad: float) -> void:
		if grab_verts[0] == 0:
			_tether_imm.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
		var rx := cam_right * rad
		var ry := cam_up * rad
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(p - rx - ry)
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(p + rx - ry)
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(p + rx + ry)
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(p - rx - ry)
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(p + rx + ry)
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(p - rx + ry)
		grab_verts[0] += 6
	var add_ribbon := func(pa: Vector3, pb: Vector3, col: Color, half_w: float) -> void:
		var seg := pb - pa
		if seg.length_squared() < 1e-6:
			return
		if grab_verts[0] == 0:
			_tether_imm.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
		var mid := (pa + pb) * 0.5
		var view_d := (cam_pos - mid).normalized()
		var side := seg.normalized().cross(view_d)
		if side.length_squared() < 1e-4:
			side = Vector3.UP
		else:
			side = side.normalized()
		var off := side * half_w
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(pa - off)
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(pa + off)
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(pb + off)
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(pa - off)
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(pb + off)
		_tether_imm.surface_set_color(col)
		_tether_imm.surface_add_vertex(pb - off)
		grab_verts[0] += 6

	if show_grab_nodes:
		var n_actors: int = sim_node.get_vehicle_count()
		var active_ai: int = sim_node.get_active_vehicle_index()
		for ai in range(n_actors):
			if sim_node.is_actor_networked(ai):
				continue
			if ai != active_ai and cam_pos.distance_squared_to(sim_node.get_vehicle_position_for(ai)) > 1600.0:
				continue
			var pts: PackedVector3Array = sim_node.get_grabbable_nodes_for(ai)
			for idx_p in range(pts.size()):
				var p := pts[idx_p]
				var dist_r := clampf(cam_pos.distance_to(p) * 0.0085, 0.024, 0.085)
				add_node_dot.call(p, Color(0.24, 0.88, 1.0, 0.85), dist_r)
		if (not has_grab) and camera != null:
			var mpos := get_viewport().get_mouse_position()
			var hover_hit: Dictionary = sim_node.pick_nearest_node(
				camera.project_ray_origin(mpos),
				camera.project_ray_normal(mpos),
				45.0
			)
			if bool(hover_hit.get("found", false)):
				var hp: Vector3 = hover_hit.get("pos", Vector3.ZERO)
				var hrad := clampf(cam_pos.distance_to(hp) * 0.016, 0.048, 0.14)
				add_node_dot.call(hp, Color(1.0, 0.72, 0.14, 1.0), hrad)

	if has_grab and grab_info.has("node_pos"):
		var np: Vector3 = grab_info.get("node_pos", Vector3.ZERO)
		var tp: Vector3 = grab_info.get("target_pos", np)
		add_ribbon.call(np, tp, Color(1.0, 0.52, 0.14, 0.96), 0.022)
		add_node_dot.call(np, Color(0.22, 0.96, 0.44, 1.0), 0.068)
		add_node_dot.call(tp, Color(1.0, 0.40, 0.12, 0.95), 0.052)
	if grab_verts[0] > 0:
		_tether_imm.surface_end()
		_tether_mesh_inst.visible = true
	else:
		_tether_mesh_inst.visible = false

# ----------------------------------------------------------------------------
# Build 12 Systems: Configurable Dynamic Reflections (ReflectionProbe) +
# Working 3D RoR `videocamera` Mirrors + Universal Cockpit Rearview Mirror
# ----------------------------------------------------------------------------
func _ensure_reflection_probe() -> void:
	if _car_reflection_probe != null and is_instance_valid(_car_reflection_probe):
		return
	_car_reflection_probe = ReflectionProbe.new()
	_car_reflection_probe.name = "VehicleReflectionProbe"
	# Generous volume so the car stays inside the cached cubemap between refreshes without moving the probe every frame!
	# (Moving a ReflectionProbe transform every frame in Godot 4 forces a full 6-face cubemap re-bake EVEN in UPDATE_ONCE!)
	_car_reflection_probe.size = Vector3(44.0, 18.0, 44.0)
	_car_reflection_probe.box_projection = false
	_car_reflection_probe.interior = false
	_car_reflection_probe.enable_shadows = false
	_car_reflection_probe.mesh_lod_threshold = 4.0
	_car_reflection_probe.ambient_mode = ReflectionProbe.AMBIENT_DISABLED
	_car_reflection_probe.cull_mask = 1
	_car_reflection_probe.update_mode = ReflectionProbe.UPDATE_ONCE
	_car_reflection_probe.visible = false
	add_child(_car_reflection_probe)

func _set_subtree_layers(node: Node, mask: int) -> void:
	if node is VisualInstance3D:
		(node as VisualInstance3D).layers = mask
	for ch in node.get_children():
		_set_subtree_layers(ch, mask)

func _sync_vehicle_reflection_layers() -> void:
	if sim_node == null:
		return
	var active_idx := sim_node.get_active_vehicle_index()
	for i in range(vehicle_slots.size()):
		var root_n: Node3D = vehicle_slots[i].get("root", null)
		if is_instance_valid(root_n):
			_set_subtree_layers(root_n, 2 if i == active_idx else 1)

func _apply_reflection_and_mirror_settings() -> void:
	var boost := 0.0 if reflections_quality == 0 else (0.65 if reflections_quality == 1 else (0.85 if reflections_quality == 2 else 1.0))
	for s in vehicle_slots:
		for sm in s.get("shader_mats", []):
			if sm is ShaderMaterial:
				(sm as ShaderMaterial).set_shader_parameter("probe_reflect_boost", boost)
	if _car_reflection_probe != null and is_instance_valid(_car_reflection_probe):
		_car_reflection_probe.visible = (reflections_quality > 0)
	_probe_force_refresh = true
	_rebuild_active_mirrors()

func _update_dynamic_reflections(delta: float) -> void:
	if sim_node == null or sim_node.get_vehicle_count() <= 0:
		return
	if reflections_quality <= 0:
		if _car_reflection_probe != null and is_instance_valid(_car_reflection_probe):
			_car_reflection_probe.visible = false
		return

	_ensure_reflection_probe()
	_car_reflection_probe.visible = true
	var day_scale: float = LIGHTING.blend(_tod_weights, 0.62, 1.0, 1.0)
	var center := sim_node.get_orbit_center() + Vector3(0.0, 0.85, 0.0)

	if reflections_quality >= 3 and OS.get_name() != "Android":
		# Desktop HIGH: true real-time 60 FPS dynamic reflections
		_car_reflection_probe.global_position = center
		_car_reflection_probe.intensity = 1.05 * day_scale
		_car_reflection_probe.max_distance = 220.0
		_car_reflection_probe.update_mode = ReflectionProbe.UPDATE_ALWAYS
		_probe_last_pos = center
		_probe_force_refresh = false
	else:
		# CRITICAL MOBILE OPTIMIZATION: NEVER write global_position on cached frames!
		# Moving ReflectionProbe.global_position every frame marks it dirty in Godot 4 Vulkan and forces
		# a full 6-face cubemap + GGX radiance bake on 100% of frames (~10ms/frame) even in UPDATE_ONCE!
		# Only move & re-bake when the vehicle ACTUALLY traveled >= move_thresh (or on forced scene/setting change).
		var want_int := (0.78 if reflections_quality == 1 else (0.92 if reflections_quality == 2 else 1.05)) * day_scale
		var want_dist := 55.0 if reflections_quality == 1 else (85.0 if reflections_quality == 2 else 120.0)
		if absf(_car_reflection_probe.intensity - want_int) > 0.01:
			_car_reflection_probe.intensity = want_int
		if absf(_car_reflection_probe.max_distance - want_dist) > 0.5:
			_car_reflection_probe.max_distance = want_dist
		_probe_refresh_timer += delta
		var min_interval := 6.0 if reflections_quality == 1 else (2.0 if reflections_quality == 2 else 0.70)
		var move_thresh := 60.0 if reflections_quality == 1 else (24.0 if reflections_quality == 2 else 14.0)
		var moved_far := center.distance_to(_probe_last_pos) >= move_thresh
		if _probe_force_refresh or (moved_far and _probe_refresh_timer >= min_interval):
			var was_forced := _probe_force_refresh
			_probe_refresh_timer = 0.0
			_probe_last_pos = center
			_probe_force_refresh = false
			_car_reflection_probe.global_position = center
			if was_forced:
				_car_reflection_probe.update_mode = ReflectionProbe.UPDATE_ALWAYS
				_car_reflection_probe.set_deferred("update_mode", ReflectionProbe.UPDATE_ONCE)
			else:
				_car_reflection_probe.update_mode = ReflectionProbe.UPDATE_ONCE

func _clear_active_mirrors() -> void:
	for rec in _active_videocams:
		for ob in rec.get("orig_mats", []):
			var mi: MeshInstance3D = ob.get("mi", null)
			if is_instance_valid(mi):
				var surf: int = int(ob.get("surf", -1))
				var mat: Material = ob.get("mat", null)
				if surf >= 0:
					mi.set_surface_override_material(surf, mat)
				else:
					mi.material_override = mat
		var vp: SubViewport = rec.get("vp", null)
		if is_instance_valid(vp):
			vp.queue_free()
	_active_videocams.clear()

func _rebuild_active_mirrors() -> void:
	_clear_active_mirrors()
	if sim_node == null or sim_node.get_vehicle_count() <= 0:
		return
	var active_idx := sim_node.get_active_vehicle_index()
	if active_idx < 0 or active_idx >= vehicle_slots.size():
		return
	if mirrors_quality <= 0:
		return

	if _mirror_shader == null:
		_mirror_shader = Shader.new()
		_mirror_shader.code = MIRROR_SURFACE_SHADER_CODE

	var slot: Dictionary = vehicle_slots[active_idx]
	var bindings: Array = slot.get("mat_bindings", [])
	var vcams: Array = sim_node.get_videocameras_for(active_idx)
	var max_dim := 128 if mirrors_quality == 1 else (256 if mirrors_quality == 2 else 512)
	var far_clip := 95.0 if mirrors_quality == 1 else (165.0 if mirrors_quality == 2 else 260.0)

	for vi in range(mini(vcams.size(), 4)):
		var vc: Dictionary = vcams[vi]
		var mat_name: String = str(vc.get("material", ""))
		var mat_low := mat_name.to_lower()
		if mat_low.is_empty():
			continue

		var raw_w := maxi(64, int(vc.get("tex_w", 128)))
		var raw_h := maxi(64, int(vc.get("tex_h", 128)))
		var scale_f := minf(1.0, float(max_dim) / float(maxi(raw_w, raw_h)))
		var vp_w := maxi(64, int(round(float(raw_w) * scale_f)))
		var vp_h := maxi(64, int(round(float(raw_h) * scale_f)))

		var vp := SubViewport.new()
		vp.name = "MirrorVP_%d" % vi
		vp.size = Vector2i(vp_w, vp_h)
		vp.msaa_3d = Viewport.MSAA_DISABLED
		vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS if mirrors_quality >= 3 else SubViewport.UPDATE_ONCE
		vp.world_3d = get_viewport().world_3d
		add_child(vp)

		var cam := Camera3D.new()
		cam.name = "MirrorCam_%d" % vi
		cam.fov = clampf(float(vc.get("fov", 60.0)), 25.0, 110.0)
		cam.near = maxf(0.10, float(vc.get("min_clip", 0.10)))
		cam.far = minf(far_clip, maxf(40.0, float(vc.get("max_clip", 120.0))))
		cam.cull_mask = 7 # See world (1), truck/trailer body (2), and roadside decor/trees (4)!
		vp.add_child(cam)

		var mmat := ShaderMaterial.new()
		mmat.shader = _mirror_shader
		mmat.set_shader_parameter("mirror_tex", vp.get_texture())
		mmat.set_shader_parameter("flip_x", bool(vc.get("is_mirror", true)))
		mmat.set_shader_parameter("brightness", 1.0)

		var orig_mats: Array = []
		for b in bindings:
			var bn := str(b.get("mat_name", "")).to_lower()
			if bn == mat_low or bn.begins_with(mat_low):
				var mi: MeshInstance3D = b.get("mi", null)
				if not is_instance_valid(mi):
					continue
				var surf: int = int(b.get("surf", -1))
				var old_m: Material = mi.get_surface_override_material(surf) if surf >= 0 else mi.material_override
				orig_mats.append({"mi": mi, "surf": surf, "mat": old_m})
				if surf >= 0:
					mi.set_surface_override_material(surf, mmat)
				else:
					mi.material_override = mmat

		_active_videocams.append({
			"idx": vi,
			"vp": vp,
			"cam": cam,
			"mat_name": mat_name,
			"is_mirror": bool(vc.get("is_mirror", true)),
			"mat_shader": mmat,
			"orig_mats": orig_mats,
		})

func _update_mirrors(delta: float) -> void:
	if mirrors_quality <= 0 or sim_node == null or sim_node.get_vehicle_count() <= 0 or _active_videocams.is_empty():
		return
	# Mirrors are only visible inside COCKPIT view: completely pause all mirror SubViewports in ORBIT/WALK/FREE!
	if camera_mode != View.COCKPIT:
		for rec in _active_videocams:
			var vp_off: SubViewport = rec.get("vp", null)
			if is_instance_valid(vp_off) and vp_off.render_target_update_mode != SubViewport.UPDATE_DISABLED:
				vp_off.render_target_update_mode = SubViewport.UPDATE_DISABLED
		return

	var always_live := (mirrors_quality >= 3 and OS.get_name() != "Android")
	var tick_due := always_live
	if not tick_due:
		_mirror_refresh_accum += delta
		var interval := 0.066 if mirrors_quality == 1 else (0.042 if OS.get_name() == "Android" else 0.033)
		if _mirror_refresh_accum >= interval:
			_mirror_refresh_accum = 0.0
			tick_due = true

	var active_idx := sim_node.get_active_vehicle_index()
	var vcams: Array = sim_node.get_videocameras_for(active_idx)
	for rec in _active_videocams:
		var idx: int = int(rec["idx"])
		if idx < 0 or idx >= vcams.size():
			continue
		var vc: Dictionary = vcams[idx]
		var cam: Camera3D = rec["cam"]
		var vp: SubViewport = rec["vp"]
		if not is_instance_valid(cam) or not is_instance_valid(vp):
			continue
		var p: Vector3 = vc.get("pos", Vector3.ZERO)
		var f: Vector3 = (vc.get("forward", Vector3.BACK) as Vector3).normalized()
		var u: Vector3 = (vc.get("up", Vector3.UP) as Vector3).normalized()
		if f.length_squared() > 0.01:
			cam.global_position = p
			cam.look_at(p + f * 10.0, u if u.length_squared() > 0.01 else Vector3.UP)
		if always_live:
			vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		elif tick_due:
			vp.render_target_update_mode = SubViewport.UPDATE_ONCE

# ----------------------------------------------------------------------------
# Build 19: BeamNG-Style Vehicle Configurator + Walk Mode + Interactive Panels
# ----------------------------------------------------------------------------
func apply_vehicle_custom_for(actor_idx: int, custom: Dictionary) -> void:
	if actor_idx < 0 or actor_idx >= vehicle_slots.size():
		return
	var slot: Dictionary = vehicle_slots[actor_idx]
	var cur: Dictionary = slot.get("custom", {"paint": [1.0, 1.0, 1.0, 0.0], "finish": 0, "hidden_parts": [], "panel_mask": 0})
	for k in custom.keys():
		cur[k] = custom[k]
	slot["custom"] = cur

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
	if tire_effects != null:
		var eff_col: Color = tint if tint.a > 0.25 else slot.get("base_paint_color", Color(0.42, 0.44, 0.48, 1.0))
		tire_effects.set_actor_paint_color(actor_idx, eff_col)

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
	_update_vehicle_lod_visibility()

	if cur.has("panel_mask") and sim_node != null:
		sim_node.set_panel_open_mask_for(actor_idx, int(cur["panel_mask"]))

func open_configurator() -> void:
	if configurator_ui == null or sim_node == null or sim_node.get_vehicle_count() <= 0:
		return
	if is_walking:
		exit_walk_mode()
	slowmo_dropdown.visible = false
	signals_dropdown.visible = false
	vehicle_panel.visible = false
	commands_panel.visible = false
	if couplers_panel != null:
		couplers_panel.visible = false

	var ai: int = sim_node.get_active_vehicle_index()
	var fam: Dictionary = VEHICLE_CATALOG[selected_vehicle_idx] if (selected_vehicle_idx >= 0 and selected_vehicle_idx < VEHICLE_CATALOG.size()) else {}
	var cfgs: Array = fam.get("configs", [])
	var parts: Array = []
	var custom: Dictionary = {}
	if ai >= 0 and ai < vehicle_slots.size():
		custom = vehicle_slots[ai].get("custom", {})
		for mi in vehicle_slots[ai].get("flex_instances", []):
			if not is_instance_valid(mi):
				continue
			if mi.material_override != null and bool(mi.material_override.get_meta("ror_invisible", false)):
				continue
			var low_n: String = mi.name.to_lower()
			if low_n.find("dash") != -1 or low_n.find("needle") != -1 or low_n.find("gauge") != -1 or low_n.find("steer") != -1:
				continue
			parts.append(mi.name)

	var tune: Dictionary = sim_node.get_vehicle_tuning()
	tune["tyre_psi"] = sim_node.get_tyre_pressure()
	var can_paint: bool = (ai >= 0 and ai < vehicle_slots.size() and not (vehicle_slots[ai].get("paintable_mats", []) as Array).is_empty())
	configurator_ui.open_for_vehicle({
		"vehicle_name": sim_node.get_vehicle_name(),
		"configs": cfgs,
		"active_config_idx": selected_config_idx,
		"parts": parts,
		"custom": custom,
		"tuning": tune,
		"drivetrain": sim_node.get_drivetrain_state(),
		"supports_paint": can_paint,
	})

func close_configurator() -> void:
	if configurator_ui != null:
		configurator_ui.visible = false

var _pre_walk_camera_mode: int = View.ORBIT

func enter_walk_mode() -> void:
	if is_walking or sim_node == null or sim_node.get_vehicle_count() <= 0:
		return
	_pre_walk_camera_mode = camera_mode
	if camera_mode == View.FREE:
		_exit_freecam()
		_pre_walk_camera_mode = View.ORBIT
	if move_vehicle_mode:
		_exit_move_vehicle_mode(false)
	close_configurator()
	_toggle_radial_menu(false)
	slowmo_dropdown.visible = false
	signals_dropdown.visible = false
	vehicle_panel.visible = false
	commands_panel.visible = false
	if couplers_panel != null:
		couplers_panel.visible = false
	if _gas_prompt_panel != null:
		_gas_prompt_panel.visible = false
	if hud_toast_panel != null:
		hud_toast_panel.visible = false
	active_touches.clear()
	_joystick_touch_id = -999
	if walk_joystick != null:
		walk_joystick.release()

	var ai: int = sim_node.get_active_vehicle_index()
	var cpos: Vector3 = sim_node.get_vehicle_position_for(ai)
	var cfwd: Vector3 = sim_node.get_vehicle_direction().normalized()
	if cfwd.length_squared() < 0.01:
		cfwd = Vector3(-1, 0, 0)
	var cright: Vector3 = cfwd.cross(Vector3.UP).normalized()
	if cright.length_squared() < 0.01:
		cright = Vector3(0, 0, -1)
	var side_offset := 1.65 if (_pre_walk_camera_mode == View.COCKPIT or _pre_walk_camera_mode == View.DUMMY) else 2.05
	var exit_pt: Vector3 = cpos - cright * side_offset
	var gy: float = float(sim_node.get_surface_height_at(exit_pt.x, exit_pt.z))
	walk_pos = Vector3(exit_pt.x, gy + 0.02, exit_pt.z)
	walk_vel = Vector3.ZERO
	walk_grounded = true
	walk_sprint = false
	_walk_jump_queued = false
	# Look directly toward the vehicle upon exiting!
	var to_car: Vector3 = (cpos - walk_pos)
	walk_yaw = atan2(-to_car.x, -to_car.z)
	walk_pitch = -0.22
	is_walking = true

	sim_node.set_throttle(0.0)
	sim_node.set_brake(0.0)
	sim_node.set_steering(0.0)
	_update_touch_controls_visibility()
	for it in radial_menu.driving_items:
		if str(it.get("id", "")) == "walk_mode":
			it["label"] = "ENTER CAR"
	if mp_client != null and mp_client.in_room:
		mp_client.send_walk_state(true, walk_pos, walk_yaw, walk_vel, walk_grounded, true)
	_show_hud_toast("WALK MODE  •  Tap doors/hood to open  •  F to enter car")

func exit_walk_mode(target_actor_idx: int = -1) -> void:
	if not is_walking:
		return
	is_walking = false
	walk_sprint = false
	_walk_jump_queued = false
	active_touches.clear()
	_joystick_touch_id = -999
	if walk_joystick != null:
		walk_joystick.release()
	for hb in _walk_handle_buttons:
		if is_instance_valid(hb):
			hb.visible = false
	var chosen := target_actor_idx if target_actor_idx >= 0 else _walk_nearest_car_idx
	if chosen >= 0 and chosen < sim_node.get_vehicle_count() and not sim_node.is_actor_networked(chosen):
		if chosen != sim_node.get_active_vehicle_index():
			sim_node.set_active_vehicle(chosen)
			_sync_active_vehicle_settings()
	if _pre_walk_camera_mode == View.COCKPIT and sim_node.get_cockpit_camera_count() > 0:
		camera_mode = View.COCKPIT
		cam_orbit_yaw = 0.0
		cam_orbit_pitch = 0.04
	elif _pre_walk_camera_mode == View.DUMMY and _find_first_dummy_for_active() >= 0:
		camera_mode = View.DUMMY
		cam_orbit_yaw = 0.0
		cam_orbit_pitch = 0.04
	else:
		camera_mode = View.ORBIT
		cam_orbit_yaw = 0.0
		cam_orbit_pitch = 0.22
	_update_touch_controls_visibility()
	for it in radial_menu.driving_items:
		if str(it.get("id", "")) == "walk_mode":
			it["label"] = "WALK / EXIT"
	if mp_client != null and mp_client.in_room:
		mp_client.send_walk_state(false, walk_pos, walk_yaw, Vector3.ZERO, true, true)
	_show_hud_toast("ENTERED VEHICLE")

func _step_walk_mode(delta: float) -> void:
	var dt := minf(maxf(delta, 0.001), 0.05)
	var move_2d := Vector2.ZERO
	var sprint_now := walk_sprint

	if _menu_scope() == null and not (get_viewport().gui_get_focus_owner() is LineEdit) and not radial_menu.visible:
		if walk_joystick != null:
			move_2d.x += walk_joystick.stick_vec.x
			move_2d.y -= walk_joystick.stick_vec.y
		if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP): move_2d.y -= 1.0
		if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN): move_2d.y += 1.0
		if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT): move_2d.x -= 1.0
		if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT): move_2d.x += 1.0
		if Input.is_key_pressed(KEY_SHIFT): sprint_now = true
		var pad := _get_gamepad_device_id()
		if pad >= 0:
			var lx := _apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_LEFT_X), gamepad_deadzone, 1.1)
			var ly := _apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_LEFT_Y), gamepad_deadzone, 1.1)
			move_2d += Vector2(lx, ly)
			var rx := _apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_RIGHT_X), gamepad_deadzone, 1.2)
			var ry := _apply_deadzone(Input.get_joy_axis(pad, JOY_AXIS_RIGHT_Y), gamepad_deadzone, 1.2)
			if absf(rx) > 0.01 or absf(ry) > 0.01:
				_apply_camera_drag(Vector2(rx * 340.0 * dt, ry * 260.0 * dt))
			if Input.is_joy_button_pressed(pad, JOY_BUTTON_LEFT_STICK):
				sprint_now = true

	if move_2d.length() > 1.0:
		move_2d = move_2d.normalized()

	var fwd := Vector3(-sin(walk_yaw), 0.0, -cos(walk_yaw))
	var right := Vector3(cos(walk_yaw), 0.0, -sin(walk_yaw))
	var speed := 6.8 if sprint_now else 3.9
	var wish_vel := (fwd * (-move_2d.y) + right * move_2d.x) * speed
	var jump_req := _walk_jump_queued
	_walk_jump_queued = false

	var wres: Dictionary = sim_node.step_walker(walk_pos, walk_vel, wish_vel, jump_req, dt)
	walk_pos = wres.get("pos", walk_pos)
	walk_vel = wres.get("vel", walk_vel)
	walk_grounded = bool(wres.get("grounded", true))

	if mp_client != null and mp_client.in_room:
		mp_client.send_walk_state(true, walk_pos, walk_yaw, walk_vel, walk_grounded, false)

	# Nearest local drivable vehicle lookup for ENTER CAR button
	_walk_nearest_car_idx = -1
	_walk_nearest_car_dist = 999.0
	var n_veh: int = sim_node.get_vehicle_count()
	for i in range(n_veh):
		if sim_node.is_actor_networked(i):
			continue
		var d := walk_pos.distance_to(sim_node.get_vehicle_position_for(i))
		if d < _walk_nearest_car_dist:
			_walk_nearest_car_dist = d
			_walk_nearest_car_idx = i
	if walk_btn_enter != null:
		if _walk_nearest_car_dist <= 5.0:
			walk_btn_enter.text = "ENTER CAR (F)"
		else:
			walk_btn_enter.text = "RETURN TO CAR (F)"

func _style_walk_trigger(btn: Button, is_open: bool) -> void:
	var n_sb := RixofUI.box(RixofUI.accent(0.86) if is_open else RixofUI.graphite(0.76), 2, 0, 0, 0, 0)
	var h_sb := RixofUI.box(RixofUI.COL_ACCENT_HOVER if is_open else RixofUI.accent(0.90), 2, 0, 0, 0, 0)
	var p_sb := RixofUI.box(RixofUI.COL_ACCENT_PRESSED, 2, 0, 0, 0, 0)
	btn.add_theme_stylebox_override("normal", n_sb)
	btn.add_theme_stylebox_override("hover", h_sb)
	btn.add_theme_stylebox_override("pressed", p_sb)
	btn.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	var dot := btn.get_node_or_null("Dot") as Panel
	if dot != null:
		var d_sb := RixofUI.box(RixofUI.COL_TEXT_DARK if is_open else RixofUI.COL_ACCENT, 2, 0, 0, 0, 0)
		dot.add_theme_stylebox_override("panel", d_sb)

func _is_fpv_cabin_door_part(pid: String, plbl: String) -> bool:
	var s := (pid + " " + plbl).to_lower()
	if s.find("hood") != -1 or s.find("bonnet") != -1 or s.find("trunk") != -1 or s.find("tailgate") != -1 or s.find("bed") != -1 or s.find("ramp") != -1 or s.find("lift") != -1:
		return false
	# Exclude rear doors from front driver-seat FPV so rear-door handles never clutter the front passenger dash!
	if s.find("back") != -1 or s.find("rear") != -1 or s.find("_rl") != -1 or s.find("_rr") != -1 or s.find("задн") != -1:
		return false
	return (s.find("door") != -1 or s.find("двер") != -1 or s.find("cab") != -1 or s.find("window") != -1)

func _update_walk_interactive_handles() -> void:
	var fpv_mode: bool = (not is_walking and (camera_mode == View.COCKPIT or camera_mode == View.DUMMY) and app_state == AppState.PLAYING and not photo_mode_active and _menu_scope() == null and not radial_menu.visible and not move_vehicle_mode)
	if (not is_walking and not fpv_mode) or sim_node == null or camera == null or walk_handles_layer == null:
		for hb in _walk_handle_buttons:
			if is_instance_valid(hb):
				hb.visible = false
		return
	var vp_rect := walk_handles_layer.get_viewport_rect()
	var eye_pos := camera.global_position
	var cam_fwd := -camera.global_transform.basis.z
	var used := 0
	var n_veh: int = sim_node.get_vehicle_count()
	var active_ai: int = sim_node.get_active_vehicle_index()
	for ai in range(n_veh):
		if used >= _walk_handle_buttons.size():
			break
		if fpv_mode and ai != active_ai:
			continue
		var car_c := sim_node.get_vehicle_position_for(ai)
		if is_walking and walk_pos.distance_to(car_c) > 8.5:
			continue
		var to_player_xz := Vector2(walk_pos.x - car_c.x, walk_pos.z - car_c.z)
		var player_r := to_player_xz.length()
		var player_dir_xz := (to_player_xz / player_r) if player_r > 0.35 else Vector2.ZERO
		var parts: Array = sim_node.get_interactive_parts_for(ai)
		for pt in parts:
			if used >= _walk_handle_buttons.size():
				break
			var pid := str(pt.get("id", ""))
			var plbl := str(pt.get("label", "PART"))
			if fpv_mode and not _is_fpv_cabin_door_part(pid, plbl):
				continue
			var ppos: Vector3 = pt.get("world_pos", pt.get("pos", Vector3.ZERO))
			if fpv_mode:
				# Keep authentic 3D door panel position without shifting handles onto the dashboard;
				# only gently lift floor-level hinges to armrest height so they stay cleanly on the door!
				ppos.y = maxf(ppos.y, eye_pos.y - 0.24)
			var dist := eye_pos.distance_to(ppos)
			var max_dist := 2.35 if fpv_mode else 2.95
			if dist > max_dist or camera.is_position_behind(ppos):
				continue
			# Require player to actually face the door/hood/trunk (BeamNG look-cone; stays 100% hidden when looking straight ahead driving!)
			var to_part_dir := (ppos - eye_pos) / maxf(dist, 0.001)
			if fpv_mode:
				var cf_xz := Vector2(cam_fwd.x, cam_fwd.z)
				var tp_xz := Vector2(to_part_dir.x, to_part_dir.z)
				var h_dot := cf_xz.normalized().dot(tp_xz.normalized()) if (cf_xz.length_squared() > 1e-4 and tp_xz.length_squared() > 1e-4) else 0.0
				if h_dot < 0.32 or cam_fwd.dot(to_part_dir) < 0.22:
					continue
			else:
				if cam_fwd.dot(to_part_dir) < 0.38:
					continue
			# Side-aware occlusion in Walk Mode only (in FPV player sits INSIDE the cabin looking outward at the inner door!)
			if is_walking:
				var to_part_xz := Vector2(ppos.x - car_c.x, ppos.z - car_c.z)
				if player_r > 0.35 and to_part_xz.length() > 0.30:
					var side_dot := player_dir_xz.dot(to_part_xz.normalized())
					if side_dot < 0.22:
						continue
			var scr := camera.unproject_position(ppos)
			if scr.x < 16.0 or scr.x > vp_rect.size.x - 16.0 or scr.y < 44.0 or scr.y > vp_rect.size.y - 24.0:
				continue
			var btn: Button = _walk_handle_buttons[used]
			var is_open := bool(pt.get("is_open", false))
			btn.text = ""
			btn.set_meta("actor_idx", ai)
			btn.set_meta("part_id", pid)
			btn.set_meta("part_label", plbl)
			if bool(btn.get_meta("styled_open", not is_open)) != is_open:
				_style_walk_trigger(btn, is_open)
				btn.set_meta("styled_open", is_open)
			var sz := Vector2(36.0, 36.0) if fpv_mode else Vector2(38.0, 38.0)
			btn.size = sz
			var local_p := scr - walk_handles_layer.global_position
			btn.position = Vector2(local_p.x - sz.x * 0.5, local_p.y - sz.y * 0.5)
			btn.modulate = Color(1.0, 1.0, 1.0, clampf(inverse_lerp(max_dist, max_dist * 0.68, dist), 0.32, 1.0))
			btn.visible = true
			used += 1
	for i in range(used, _walk_handle_buttons.size()):
		if is_instance_valid(_walk_handle_buttons[i]):
			_walk_handle_buttons[i].visible = false

func get_visible_walk_handles() -> Array:
	var out: Array = []
	for hb in _walk_handle_buttons:
		if is_instance_valid(hb) and hb.visible:
			out.append({
				"actor_idx": int(hb.get_meta("actor_idx", -1)),
				"part_id": str(hb.get_meta("part_id", "")),
				"text": hb.text,
			})
	return out

# ----------------------------------------------------------------------------
# Photo Mode + Optional RIXOF Watermark Frame + Gallery Export
# ----------------------------------------------------------------------------
func _build_photo_mode_overlay() -> void:
	if photo_overlay != null or hud_root == null:
		return
	photo_overlay = Control.new()
	photo_overlay.name = "PhotoModeOverlay"
	photo_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	photo_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	photo_overlay.visible = false
	hud_root.add_child(photo_overlay)

	var bar := PanelContainer.new()
	bar.name = "PhotoBar"
	bar.anchor_left = 0.5
	bar.anchor_right = 0.5
	bar.anchor_top = 1.0
	bar.anchor_bottom = 1.0
	bar.offset_left = -250.0
	bar.offset_right = 250.0
	bar.grow_horizontal = Control.GROW_DIRECTION_BOTH
	bar.offset_top = -74.0
	bar.offset_bottom = -16.0
	_style_panel(bar, Color(0.06, 0.08, 0.12, 0.88), Color(0.32, 0.38, 0.48, 0.72), 14, 12, 8, 1)
	photo_overlay.add_child(bar)

	var hb := HBoxContainer.new()
	hb.alignment = BoxContainer.ALIGNMENT_CENTER
	hb.add_theme_constant_override("separation", 10)
	bar.add_child(hb)

	photo_btn_capture = Button.new()
	photo_btn_capture.name = "BtnPhotoCapture"
	photo_btn_capture.text = "CAPTURE PHOTO"
	photo_btn_capture.custom_minimum_size = Vector2(160, 42)
	photo_btn_capture.add_theme_font_size_override("font_size", 14)
	_style_button(photo_btn_capture, Color(0.92, 0.42, 0.12, 0.96), Color(1.0, 0.50, 0.18, 1.0), 9, 10, 5)
	photo_btn_capture.pressed.connect(func(): capture_photo())
	hb.add_child(photo_btn_capture)

	photo_btn_pause = Button.new()
	photo_btn_pause.name = "BtnPhotoPauseToggle"
	photo_btn_pause.text = "RESUME" if physics_frozen else "PAUSE"
	photo_btn_pause.custom_minimum_size = Vector2(118, 42)
	photo_btn_pause.add_theme_font_size_override("font_size", 13)
	_style_button(photo_btn_pause, Color(0.15, 0.19, 0.26, 0.94), Color(0.24, 0.30, 0.40, 1.0), 9, 8, 5)
	photo_btn_pause.pressed.connect(func():
		_toggle_physics_freeze()
	)
	hb.add_child(photo_btn_pause)

	photo_btn_wm = Button.new()
	photo_btn_wm.name = "BtnPhotoWatermarkToggle"
	photo_btn_wm.text = "WATERMARK: " + ("ON" if photo_watermark_enabled else "OFF")
	photo_btn_wm.custom_minimum_size = Vector2(168, 42)
	photo_btn_wm.add_theme_font_size_override("font_size", 13)
	_style_button(photo_btn_wm, Color(0.15, 0.19, 0.26, 0.94), Color(0.24, 0.30, 0.40, 1.0), 9, 8, 5)
	photo_btn_wm.pressed.connect(func():
		photo_watermark_enabled = not photo_watermark_enabled
		_save_persistent_settings()
		_refresh_settings_labels()
	)
	hb.add_child(photo_btn_wm)

	photo_btn_close = Button.new()
	photo_btn_close.name = "BtnPhotoExit"
	photo_btn_close.text = "EXIT"
	photo_btn_close.custom_minimum_size = Vector2(96, 42)
	photo_btn_close.add_theme_font_size_override("font_size", 13)
	_style_button(photo_btn_close, Color(0.20, 0.23, 0.30, 0.94), Color(0.32, 0.36, 0.44, 1.0), 9, 8, 5)
	photo_btn_close.pressed.connect(func(): _exit_photo_mode())
	hb.add_child(photo_btn_close)

	photo_watermark_overlay = PHOTO_WATERMARK_SCRIPT.new()
	photo_watermark_overlay.name = "PhotoWatermarkOverlay"
	photo_watermark_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	photo_watermark_overlay.visible = false
	hud_root.add_child(photo_watermark_overlay)

	photo_flash_rect = ColorRect.new()
	photo_flash_rect.name = "PhotoFlash"
	photo_flash_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	photo_flash_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	photo_flash_rect.color = Color(1.0, 1.0, 1.0, 0.0)
	photo_flash_rect.visible = false
	hud_root.add_child(photo_flash_rect)

func _refresh_photo_pause_btn() -> void:
	if photo_btn_pause == null:
		return
	if language_code == "ru":
		photo_btn_pause.text = "ПЛЕЙ" if physics_frozen else "ПАУЗА"
	else:
		photo_btn_pause.text = "RESUME" if physics_frozen else "PAUSE"
	_style_button(
		photo_btn_pause,
		Color(0.92, 0.42, 0.12, 0.96) if physics_frozen else Color(0.15, 0.19, 0.26, 0.94),
		Color(1.0, 0.50, 0.18, 1.0) if physics_frozen else Color(0.24, 0.30, 0.40, 1.0),
		9, 8, 5
	)

func _enter_photo_mode() -> void:
	if is_walking or app_state != AppState.PLAYING:
		return
	photo_mode_active = true
	if dynamic_target_fps > 0:
		_reset_dynamic_resolution()
	_photo_prev_frozen = physics_frozen
	if not physics_frozen:
		physics_frozen = true
		sim_node.set_paused(true)
		vehicle_audio.set_paused(true)
		_set_time_scale(time_scale)
	radial_menu.visible = false
	slowmo_dropdown.visible = false
	signals_dropdown.visible = false
	vehicle_panel.visible = false
	commands_panel.visible = false
	if tyres_panel != null:
		tyres_panel.visible = false
	if couplers_panel != null:
		couplers_panel.visible = false
	if _gas_prompt_panel != null:
		_gas_prompt_panel.visible = false
	if hud_toast_panel != null:
		hud_toast_panel.visible = false
	active_touches.clear()
	_refresh_photo_pause_btn()
	_refresh_settings_labels()
	_update_touch_controls_visibility()

func _exit_photo_mode() -> void:
	photo_mode_active = false
	if physics_frozen != _photo_prev_frozen:
		physics_frozen = _photo_prev_frozen
		sim_node.set_paused(physics_frozen or move_vehicle_mode)
		vehicle_audio.set_paused(physics_frozen)
		_set_time_scale(time_scale)
	_refresh_photo_pause_btn()
	_update_touch_controls_visibility()

func _resolve_gallery_photo_path() -> String:
	var dt := Time.get_datetime_dict_from_system()
	var fname := "rixof_%04d%02d%02d_%02d%02d%02d.png" % [
		int(dt.get("year", 2026)), int(dt.get("month", 1)), int(dt.get("day", 1)),
		int(dt.get("hour", 0)), int(dt.get("minute", 0)), int(dt.get("second", 0))
	]
	var candidates: Array[String] = []
	if OS.get_name() == "Android":
		candidates.append("/storage/emulated/0/Pictures/Rixof")
		candidates.append("/storage/emulated/0/DCIM/Rixof")
	var pics := OS.get_system_dir(OS.SYSTEM_DIR_PICTURES)
	if not pics.is_empty():
		candidates.append(pics.path_join("Rixof"))
	candidates.append(ProjectSettings.globalize_path("user://photos"))

	for dir_path in candidates:
		if DirAccess.make_dir_recursive_absolute(dir_path) == OK:
			var test_path := dir_path.path_join(fname)
			var f := FileAccess.open(test_path, FileAccess.WRITE)
			if f != null:
				f.close()
				return test_path
	return ProjectSettings.globalize_path("user://photos").path_join(fname)

func _draw_img_rect(img: Image, x0: int, y0: int, w: int, h: int, col: Color) -> void:
	var iw := img.get_width()
	var ih := img.get_height()
	var sx := clampi(x0, 0, iw)
	var sy := clampi(y0, 0, ih)
	var ex := clampi(x0 + w, 0, iw)
	var ey := clampi(y0 + h, 0, ih)
	if ex <= sx or ey <= sy:
		return
	var a := col.a
	if a >= 0.995:
		img.fill_rect(Rect2i(sx, sy, ex - sx, ey - sy), col)
		return
	var inv_a := 1.0 - a
	for y in range(sy, ey):
		for x in range(sx, ex):
			var dst := img.get_pixel(x, y)
			img.set_pixel(x, y, Color(
				dst.r * inv_a + col.r * a,
				dst.g * inv_a + col.g * a,
				dst.b * inv_a + col.b * a,
				1.0
			))

func _draw_pixel_word_rixof(img: Image, ox: int, oy: int, px: int, col: Color) -> void:
	# Crisp 5x7 pixel-art bitmap font for "RIXOF" (zero external font rasterizer dependencies!)
	const GLYPHS := {
		"R": ["11110", "10001", "10001", "11110", "10100", "10010", "10001"],
		"I": ["11111", "00100", "00100", "00100", "00100", "00100", "11111"],
		"X": ["10001", "10001", "01010", "00100", "01010", "10001", "10001"],
		"O": ["01110", "10001", "10001", "10001", "10001", "10001", "01110"],
		"F": ["11111", "10000", "10000", "11110", "10000", "10000", "10000"],
	}
	var cx := ox
	for ch in ["R", "I", "X", "O", "F"]:
		var rows: Array = GLYPHS[ch]
		for r in range(rows.size()):
			var line: String = rows[r]
			for c in range(line.length()):
				if line[c] == "1":
					_draw_img_rect(img, cx + c * px, oy + r * px, px, px, col)
		cx += 6 * px

func _apply_photo_watermark(img: Image) -> void:
	if img == null or img.is_empty():
		return
	if img.get_format() != Image.FORMAT_RGBA8:
		img.convert(Image.FORMAT_RGBA8)
	var w := img.get_width()
	var h := img.get_height()
	var m := maxi(14, int(round(minf(float(w), float(h)) * 0.022)))
	var bw := maxi(2, int(round(minf(float(w), float(h)) * 0.003)))

	# Subtle cinematic outer frame (semi-transparent white hairline + dark drop border)
	var frame_col := Color(0.96, 0.97, 1.0, 0.72)
	var shadow_col := Color(0.03, 0.04, 0.06, 0.45)
	_draw_img_rect(img, m - 1, m - 1, w - 2 * m + 2, bw + 2, shadow_col)
	_draw_img_rect(img, m - 1, h - m - bw - 1, w - 2 * m + 2, bw + 2, shadow_col)
	_draw_img_rect(img, m - 1, m - 1, bw + 2, h - 2 * m + 2, shadow_col)
	_draw_img_rect(img, w - m - bw - 1, m - 1, bw + 2, h - 2 * m + 2, shadow_col)
	_draw_img_rect(img, m, m, w - 2 * m, bw, frame_col)
	_draw_img_rect(img, m, h - m - bw, w - 2 * m, bw, frame_col)
	_draw_img_rect(img, m, m, bw, h - 2 * m, frame_col)
	_draw_img_rect(img, w - m - bw, m, bw, h - 2 * m, frame_col)

	# Bottom-right RIXOF logo + wordmark badge inside the frame
	var px := clampi(int(round(float(h) / 210.0)), 2, 5)
	var icon_sz := px * 9
	var word_w := 29 * px
	var badge_pad := px * 3
	var badge_w := badge_pad * 2 + icon_sz + px * 3 + word_w
	var badge_h := icon_sz + badge_pad * 2
	var bx := w - m - bw - badge_w - px * 3
	var by := h - m - bw - badge_h - px * 3

	_draw_img_rect(img, bx, by, badge_w, badge_h, Color(0.05, 0.07, 0.11, 0.80))
	_draw_img_rect(img, bx, by, px, badge_h, Color(0.95, 0.44, 0.14, 0.96))

	# Blend official Rixof app icon if available
	var icon_tex: Texture2D = load("res://icon.png")
	if icon_tex != null:
		var icon_img := icon_tex.get_image()
		if icon_img != null and not icon_img.is_empty():
			if icon_img.is_compressed():
				icon_img.decompress()
			icon_img.convert(Image.FORMAT_RGBA8)
			icon_img.resize(icon_sz, icon_sz, Image.INTERPOLATE_LANCZOS)
			img.blend_rect(icon_img, Rect2i(0, 0, icon_sz, icon_sz), Vector2i(bx + badge_pad, by + badge_pad))

	var tx := bx + badge_pad + icon_sz + px * 3
	var ty := by + badge_pad + px
	_draw_pixel_word_rixof(img, tx + 1, ty + 1, px, Color(0.0, 0.0, 0.0, 0.65))
	_draw_pixel_word_rixof(img, tx, ty, px, Color(0.97, 0.98, 1.0, 0.98))

func capture_photo(override_path: String = "") -> String:
	var prev_overlay_vis := (photo_overlay != null and photo_overlay.visible)
	var prev_toast_vis := (hud_toast_panel != null and hud_toast_panel.visible)
	var prev_feed_vis := (_status_feed_box != null and _status_feed_box.visible)
	var prev_prof_vis := (profiler_panel != null and profiler_panel.visible)
	if photo_overlay != null:
		photo_overlay.visible = false
	if hud_toast_panel != null:
		hud_toast_panel.visible = false
	if _status_feed_box != null:
		_status_feed_box.visible = false
	if profiler_panel != null:
		profiler_panel.visible = false
	if photo_flash_rect != null:
		photo_flash_rect.visible = false
	if photo_watermark_overlay != null:
		photo_watermark_overlay.visible = photo_watermark_enabled
		if photo_watermark_enabled:
			photo_watermark_overlay.queue_redraw()

	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var img: Image = get_viewport().get_texture().get_image()

	if photo_watermark_overlay != null:
		photo_watermark_overlay.visible = false
	if photo_overlay != null:
		photo_overlay.visible = prev_overlay_vis
	if hud_toast_panel != null:
		hud_toast_panel.visible = prev_toast_vis
	if _status_feed_box != null:
		_status_feed_box.visible = prev_feed_vis
	if profiler_panel != null:
		profiler_panel.visible = prev_prof_vis and (not photo_mode_active)

	if img == null or img.is_empty():
		push_error("[Main] capture_photo failed: viewport image is empty")
		_show_hud_toast("PHOTO SAVE FAILED")
		return ""

	var save_res: Dictionary = PhotoGallerySaver.save_photo(img, override_path)
	if bool(save_res.get("ok", false)):
		var saved_path := str(save_res.get("path", ""))
		var disp_name := str(save_res.get("display_name", saved_path.get_file()))
		last_saved_photo_path = saved_path
		_photo_flash_timer = 0.28
		if photo_flash_rect != null:
			photo_flash_rect.visible = true
			photo_flash_rect.color = Color(1.0, 1.0, 1.0, 0.85)
		_show_hud_toast("PHOTO SAVED TO GALLERY: " + disp_name)
		return saved_path
	var err_detail := str(save_res.get("error", "unknown error"))
	push_error("[Main] capture_photo failed: " + err_detail)
	_show_hud_toast(Loc.tr_text("PHOTO SAVE FAILED") + ": " + err_detail.left(72))
	return ""
