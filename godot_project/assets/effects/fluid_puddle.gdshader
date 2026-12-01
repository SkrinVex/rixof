shader_type spatial;
render_mode cull_disabled, depth_draw_never;

uniform float elapsed = 0.0;
uniform float lifetime = 45.0;

varying flat float v_kind;
varying flat float v_seed;
varying float v_opacity;

float hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	float a = hash21(i);
	float b = hash21(i + vec2(1.0, 0.0));
	float c = hash21(i + vec2(0.0, 1.0));
	float d = hash21(i + vec2(1.0, 1.0));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float fbm(vec2 p) {
	float v = 0.0;
	float amp = 0.55;
	for (int i = 0; i < 3; i++) {
		v += amp * vnoise(p);
		p = p * 2.07 + vec2(13.1, 7.7);
		amp *= 0.45;
	}
	return v;
}

void vertex() {
	v_kind = INSTANCE_CUSTOM.r;
	v_seed = INSTANCE_CUSTOM.g;
	float age_fade = (lifetime <= 0.0) ? 1.0 : (1.0 - smoothstep(lifetime * 0.75, lifetime, elapsed - INSTANCE_CUSTOM.a));
	v_opacity = INSTANCE_CUSTOM.b * age_fade;
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	vec2 seed_off = vec2(v_seed * 17.3, fract(v_seed * 31.7) * 19.1);

	// Organic multi-octave irregular liquid edge (realistic spread on asphalt — zero spirals!)
	float edge_noise = fbm(p * 2.6 + seed_off);
	float fine_noise = fbm(p * 6.2 - seed_off * 0.7);
	float radius_limit = 0.58 + (edge_noise - 0.5) * 0.42 + (fine_noise - 0.5) * 0.12;

	float mask = 1.0 - smoothstep(radius_limit - 0.12, radius_limit + 0.02, r);
	if (mask <= 0.004) {
		discard;
	}
	float core = 1.0 - smoothstep(0.0, max(0.15, radius_limit * 0.82), r);
	float thickness = clamp(core * 0.85 + (edge_noise - 0.35) * 0.35, 0.0, 1.0);
	float film_var = fbm(p * 4.0 + seed_off * 1.3);

	if (v_kind < 0.25) {
		// Realistic Used Engine Oil: glossy jet-black core thinning to dark espresso-amber at outer rim
		vec3 oil_core = vec3(0.011, 0.009, 0.007);
		vec3 oil_edge = vec3(0.062, 0.038, 0.014);
		// Very subtle dark petrol/violet thin-film reflection only near outer wet fringe (zero cartoon spirals)
		vec3 subtle_film = vec3(0.016, 0.013, 0.022) * smoothstep(0.42, 0.78, film_var) * (1.0 - core);
		ALBEDO = mix(oil_edge, oil_core, smoothstep(0.08, 0.72, thickness)) + subtle_film;
		ROUGHNESS = mix(0.08, 0.035, thickness);
		METALLIC = 0.06;
		SPECULAR = 0.94;
		ALPHA = mask * v_opacity * mix(0.72, 0.96, thickness);
	} else if (v_kind < 0.75) {
		// Radiator Coolant: translucent emerald-teal antifreeze with soft feathered wet edge
		vec3 cool_edge = vec3(0.09, 0.56, 0.34);
		vec3 cool_core = vec3(0.035, 0.38, 0.22);
		ALBEDO = mix(cool_edge, cool_core, thickness);
		ROUGHNESS = mix(0.09, 0.04, thickness);
		METALLIC = 0.03;
		SPECULAR = 0.90;
		ALPHA = mask * v_opacity * mix(0.45, 0.78, thickness);
	} else {
		// Fuel (Petrol / Diesel): thin dark wet-asphalt stain with organic hydrocarbon sheen (no spirals)
		vec3 fuel_base = mix(vec3(0.11, 0.085, 0.045), vec3(0.055, 0.042, 0.022), thickness);
		vec3 film_tint = vec3(
			0.055 * smoothstep(0.30, 0.75, film_var),
			0.048 * smoothstep(0.45, 0.85, 1.0 - film_var),
			0.065 * smoothstep(0.35, 0.80, fine_noise)
		) * (0.45 + 0.55 * (1.0 - core));
		ALBEDO = fuel_base + film_tint;
		ROUGHNESS = 0.04;
		METALLIC = 0.08;
		SPECULAR = 0.92;
		ALPHA = mask * v_opacity * mix(0.38, 0.68, thickness);
	}
}
