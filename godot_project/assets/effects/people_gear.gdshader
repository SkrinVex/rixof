shader_type spatial;
// Hard and soft things people wear, see main/GearShapes.gd. COLOR.rgb: the colour (linear), COLOR.a: 0.25 / 0.5 knitted, 0.75 two racing
// stripes along the head, 1 ribbed; UV: metres; UV2: roughness, metal. Roughness above 1.5: the colour is a shade of `accent`.
render_mode diffuse_burley, specular_schlick_ggx;

uniform vec3 accent : source_color = vec3(0.7, 0.05, 0.04);

varying float kind;

void vertex() {
	kind = COLOR.a;
}

void fragment() {
	vec3 tone = COLOR.rgb;
	float rough = UV2.x;
	if (rough > 1.5) {
		rough -= 2.0;
		tone *= accent;
		if (kind > 0.65 && kind < 0.85) {
			float d = abs(abs(UV.x) - 0.019);
			float edge = max(fwidth(UV.x), 0.0004);
			tone = mix(vec3(0.80), tone, smoothstep(0.0085 - edge, 0.0085 + edge, d));
		}
	} else if (kind > 0.1) {
		vec2 q = UV * vec2(160.0, 130.0);
		float leg = abs(fract(q.x) - 0.5) * 2.0;
		float v = fract(q.y + leg * 0.5);
		float far = clamp(1.6 - length(fwidth(q)) * 1.6, 0.0, 1.0);
		float knit = smoothstep(0.0, 0.35, v) * (1.0 - smoothstep(0.65, 1.0, v)) * (0.35 + 0.65 * smoothstep(0.02, 0.35, leg));
		if (kind > 0.9) {
			knit = smoothstep(0.1, 0.6, abs(fract(UV.x * 110.0) - 0.5) * 2.0);
			far = clamp(1.6 - fwidth(UV.x * 110.0) * 1.6, 0.0, 1.0);
		}
		tone *= mix(0.80, 0.50 + 0.62 * knit, far);
	}
	ALBEDO = tone;
	METALLIC = UV2.y;
	ROUGHNESS = clamp(rough, 0.04, 1.0);
	SPECULAR = 0.5;
}
