shader_type spatial;
// What snowmen wear, see SnowmanShapes.gd. COLOR.rgb: the colour (linear), COLOR.a: 0.25 / 0.5 knitted, 1 ribbed; UV: metres along the
// yarn; UV2: roughness, metal.
render_mode diffuse_burley, specular_schlick_ggx;

uniform float thaw : hint_range(0.0, 1.0) = 0.0;

varying float stitch;

void vertex() {
	stitch = COLOR.a;
}

void fragment() {
	vec3 tone = COLOR.rgb;
	float rough = UV2.x;
	if (stitch > 0.1) {
		// Rows of little V, as far as they can be told apart
		vec2 q = UV * vec2(95.0, 75.0);
		float leg = abs(fract(q.x) - 0.5) * 2.0;
		float v = fract(q.y + leg * 0.5);
		float far = clamp(1.6 - length(fwidth(q)) * 1.6, 0.0, 1.0);
		float knit = smoothstep(0.0, 0.35, v) * (1.0 - smoothstep(0.65, 1.0, v)) * (0.35 + 0.65 * smoothstep(0.02, 0.35, leg) * (1.0 - 0.6 * smoothstep(0.75, 1.0, leg)));
		if (stitch > 0.75) {
			knit = 0.25 + 0.75 * smoothstep(0.1, 0.6, abs(fract(UV.x * 52.0) - 0.5) * 2.0);
			far = clamp(1.6 - fwidth(UV.x * 52.0) * 1.6, 0.0, 1.0);
		}
		tone *= mix(0.80, 0.50 + 0.62 * knit, far);
	}
	ALBEDO = tone;
	METALLIC = UV2.y;
	ROUGHNESS = mix(rough, rough * 0.75, thaw);
	SPECULAR = 0.5;
}
