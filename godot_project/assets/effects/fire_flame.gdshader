shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, blend_add;

global uniform float world_clock;

varying float v_phase;
varying float v_intensity;

void vertex() {
	v_phase = INSTANCE_CUSTOM.r;
	v_intensity = COLOR.a;
}

float hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

float noise2d(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	float a = hash21(i);
	float b = hash21(i + vec2(1.0, 0.0));
	float c = hash21(i + vec2(0.0, 1.0));
	float d = hash21(i + vec2(1.0, 1.0));
	return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

float fbm(vec2 p) {
	float v = 0.0;
	v += 0.55 * noise2d(p);
	v += 0.30 * noise2d(p * 2.1 + vec2(1.7, -3.1));
	v += 0.15 * noise2d(p * 4.3 + vec2(-2.4, 5.2));
	return v;
}

void fragment() {
	// UV.y = 0 at top of quad, 1 at bottom in Godot QuadMesh -> flip so y=0 is base, y=1 is flame tip!
	float y = 1.0 - UV.y;
	float x = UV.x * 2.0 - 1.0;

	// Rising turbulent flame licks
	float t = world_clock * 5.2 + v_phase * 23.0;
	vec2 q = vec2(x * 2.4, y * 2.8 - t);
	float n = fbm(q);
	float n2 = fbm(vec2(x * 4.5 + n * 1.4, y * 4.2 - t * 1.35));

	// Tapered flame silhouette with sharp licking tongues upward
	float sway = (n - 0.5) * 0.55 * pow(y, 0.75);
	float width_env = mix(0.68, 0.05, pow(y, 0.78));
	float dx = abs(x + sway);
	float base_shape = 1.0 - smoothstep(width_env * 0.35, width_env + 0.14, dx);
	float base_round = smoothstep(0.0, 0.16, y);
	float tip_cut = 1.0 - smoothstep(0.55, 0.98, y + (n2 - 0.5) * 0.42);

	float flame = base_shape * base_round * tip_cut;
	flame = clamp(flame * (0.65 + 0.85 * n2), 0.0, 1.0);

	// Crisp flame mask — vivid licks, zero muddy fog!
	float mask = smoothstep(0.18, 0.52, flame);
	if (mask <= 0.005) {
		discard;
	}

	// Realistic gasoline fire temperature gradient: white-yellow hot core -> rich orange -> deep red tongues
	float heat = clamp(flame * (1.25 - y * 0.55), 0.0, 1.0);
	vec3 col_red = vec3(0.95, 0.14, 0.01);
	vec3 col_org = vec3(1.00, 0.48, 0.04);
	vec3 col_yel = vec3(1.00, 0.94, 0.58);
	vec3 col = mix(col_red, col_org, smoothstep(0.20, 0.55, heat));
	col = mix(col, col_yel, smoothstep(0.58, 0.90, heat));

	ALBEDO = col * (1.45 * v_intensity);
	ALPHA = mask * clamp(v_intensity * 1.25, 0.0, 1.0);
}
