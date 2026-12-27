shader_type spatial;
render_mode cull_disabled, depth_draw_never;

uniform sampler2D loose_light : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D loose_medium : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D loose_heavy : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D road_light : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D road_medium : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform sampler2D road_heavy : source_color, repeat_enable, filter_linear_mipmap_anisotropic;
uniform float elapsed;
uniform float lifetime;
varying flat int tread;
varying flat float sand;
varying float opacity;

void vertex() {
	float end = UV.y;
	float side = UV.x * 2.0 - 1.0;
	VERTEX = vec3(0.0, end, 0.0) + side * mix(vec3(1.0, 0.0, 0.0), INSTANCE_CUSTOM.xyz, end);
	float repeat_length = max(0.01, length(MODEL_MATRIX[0].xyz) * 2.0);
	UV = vec2(COLOR.r + end * length(MODEL_MATRIX[1].xyz) / repeat_length, UV.x);
	sand = COLOR.g;
	tread = int(round(COLOR.b * 5.0));
	float age_fade = (lifetime <= 0.0) ? 1.0 : (1.0 - smoothstep(lifetime * 0.7, lifetime, elapsed - INSTANCE_CUSTOM.w));
	opacity = COLOR.a * age_fade;
}
void fragment() {
	vec4 mark;
	if (tread == 0) mark = texture(loose_light, UV);
	else if (tread == 1) mark = texture(loose_medium, UV);
	else if (tread == 2) mark = texture(loose_heavy, UV);
	else if (tread == 3) mark = texture(road_light, UV);
	else if (tread == 4) mark = texture(road_medium, UV);
	else mark = texture(road_heavy, UV);
	// Use neutral compacted dark earth on ALL loose terrain (never Box3.png's green grass RGB!)
	// and dark rubber charcoal on hard asphalt/concrete. Lit shading respects shadows, sunset & night!
	bool is_loose_tread = (tread <= 2);
	vec3 dirt_col = mix(vec3(0.10, 0.070, 0.045), vec3(0.13, 0.078, 0.036), sand);
	vec3 rubber_col = vec3(0.032, 0.032, 0.036);
	ALBEDO = is_loose_tread ? dirt_col : rubber_col;
	ROUGHNESS = 0.96;
	METALLIC = 0.0;
	SPECULAR = 0.04;
	float om = 1.0 - mark.a;
	float om2 = om * om;
	float om4 = om2 * om2;
	float coverage = is_loose_tread ? mix(mark.a, 1.0 - om4 * om4, sand) : mark.a;
	ALPHA = coverage * opacity * (is_loose_tread ? 0.78 : 0.90);
}
