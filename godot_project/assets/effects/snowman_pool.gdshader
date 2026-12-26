shader_type spatial;
// The puddle a snowman leaves. UV: metres from its middle.
render_mode blend_mix, depth_draw_never, cull_disabled, specular_schlick_ggx;

uniform sampler2D noise_tex : repeat_enable, filter_linear_mipmap;
uniform float radius = 0.5;
uniform float wet = 0.0;

varying vec3 spot;

void vertex() {
	spot = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	float n = texture(noise_tex, spot.xz * 0.23).r * 0.7 + texture(noise_tex, spot.xz * 0.9 + 0.3).r * 0.3;
	float r = radius * (0.55 + 0.9 * n);
	float d = length(UV);
	float damp = 1.0 - smoothstep(r * 0.80, r * 1.12 + 0.05, d);
	float pool = (1.0 - smoothstep(r * 0.62, r * 0.74, d + (1.0 - wet) * radius)) * smoothstep(0.15, 0.5, wet);
	ALBEDO = mix(vec3(0.030, 0.027, 0.024), vec3(0.018, 0.021, 0.024), pool);
	ROUGHNESS = mix(0.55, 0.06, pool);
	SPECULAR = 0.5;
	ALPHA = clamp(damp * smoothstep(0.0, 0.35, wet) * 0.52 + pool * 0.22, 0.0, 0.8);
}
