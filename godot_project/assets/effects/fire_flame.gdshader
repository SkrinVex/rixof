shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, blend_mix;

global uniform float world_clock;

varying float v_phase;
varying float v_intensity;
varying float v_jet;

void vertex() {
	v_phase = INSTANCE_CUSTOM.r;
	v_jet = INSTANCE_CUSTOM.b;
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

	// Rising turbulent flame licks (or fast pressurized exhaust jet when v_jet > 0.5)
	float speed_mul = mix(5.2, 16.5, v_jet);
	float t = world_clock * speed_mul + v_phase * 23.0;
	vec2 q = vec2(x * mix(2.4, 3.2, v_jet), y * mix(2.8, 2.4, v_jet) - t);
	float n = fbm(q);
	float n2 = fbm(vec2(x * mix(4.5, 5.4, v_jet) + n * 1.6, y * mix(4.2, 4.8, v_jet) - t * 1.45));

	// Tapered flame silhouette:
	// - bonfire: wide base tapering smoothly upward
	// - pressurized exhaust jet: tight pipe-mouth nozzle -> flaring turbulent mid-plume -> jagged roaring tongues!
	float sway = (n - 0.5) * mix(0.55, 0.42, v_jet) * pow(y, 0.85);
	float jet_env = mix(0.24, 0.54, smoothstep(0.0, 0.22, y)) * (1.0 - smoothstep(0.22, 1.0, y) * 0.92);
	float bon_env = mix(0.68, 0.05, pow(y, 0.78));
	float width_env = mix(bon_env, jet_env, v_jet);
	float dx = abs(x + sway);
	float edge_jitter = (n2 - 0.5) * mix(0.18, 0.30, v_jet) * smoothstep(0.06, 0.55, y);
	float base_shape = 1.0 - smoothstep(width_env * 0.20, width_env + 0.12 + edge_jitter, dx);
	float base_round = smoothstep(0.0, mix(0.16, 0.05, v_jet), y);
	float tip_cut = 1.0 - smoothstep(mix(0.55, 0.30, v_jet), 0.98, y + (n2 - 0.5) * mix(0.42, 0.58, v_jet));

	float flame = base_shape * base_round * tip_cut;
	flame = clamp(flame * mix(0.65 + 0.85 * n2, 0.45 + 1.15 * n2, v_jet), 0.0, 1.0);

	// Crisp flame mask — vivid ragged tongues, zero solid white lightsaber rod!
	float mask = smoothstep(mix(0.18, 0.22, v_jet), mix(0.50, 0.62, v_jet), flame);
	if (mask <= 0.005) {
		discard;
	}

	// Rich fiery gradient: deep crimson-red outer licks -> vivid orange flame -> bright golden-yellow core
	// Standard blend_mix keeps fire vivid orange-red even against bright daylight sky (no pale blue-sky washout!)
	float heat = clamp(flame * (1.24 - y * 0.65), 0.0, 1.0);
	vec3 col_red = vec3(0.95, 0.14, 0.01);
	vec3 col_org = vec3(1.00, 0.44, 0.02);
	vec3 col_yel = vec3(1.00, 0.92, 0.36);
	vec3 col = mix(col_red, col_org, smoothstep(0.14, 0.48, heat));
	col = mix(col, col_yel, smoothstep(0.56, 0.88, heat));
	if (v_jet > 0.5) {
		// Tight hot blue-white combustion flash right inside the pipe exit nozzle only
		float nozzle = smoothstep(0.16, 0.02, y) * smoothstep(0.32, 0.75, flame) * (1.0 - smoothstep(0.0, 0.30, abs(x)));
		col = mix(col, vec3(0.65, 0.82, 1.00), nozzle * 0.45);
	}

	ALBEDO = col * (mix(1.35, 1.48, v_jet) * clamp(v_intensity, 0.45, 1.2));
	ALPHA = mask * clamp(v_intensity * mix(1.05, 0.95, v_jet), 0.0, 0.94);
}
