shader_type spatial;
render_mode cull_disabled, depth_draw_never;

uniform float elapsed = 0.0;
uniform float lifetime = 45.0;

varying flat float v_kind;
varying flat float v_seed;
varying float v_opacity;

void vertex() {
	v_kind = INSTANCE_CUSTOM.r;
	v_seed = INSTANCE_CUSTOM.g;
	float age_fade = (lifetime <= 0.0) ? 1.0 : (1.0 - smoothstep(lifetime * 0.75, lifetime, elapsed - INSTANCE_CUSTOM.a));
	v_opacity = INSTANCE_CUSTOM.b * age_fade;
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	float ang = atan(p.y, p.x);

	// Organic multi-lobe puddle silhouette (zero texture fetches, sharp at any distance!)
	float s = v_seed * 6.2831853;
	float lobe = 0.70
		+ 0.13 * sin(ang * 3.0 + s)
		+ 0.08 * cos(ang * 5.0 - s * 1.7)
		+ 0.05 * sin(ang * 7.0 + s * 2.9);

	float mask = 1.0 - smoothstep(lobe - 0.16, lobe, r);
	if (mask <= 0.004) {
		discard;
	}
	float core = 1.0 - smoothstep(0.0, lobe * 0.85, r);
	float sheen_wave = 0.5 + 0.5 * sin(r * 18.0 + ang * 2.0 + s);

	if (v_kind < 0.25) {
		// Engine Oil: deep glossy pitch-black with subtle iridescent oil-film sheen
		vec3 irid = vec3(0.06, 0.04, 0.09) * sheen_wave * (1.0 - core * 0.55);
		ALBEDO = vec3(0.014, 0.012, 0.011) + irid;
		ROUGHNESS = 0.03;
		METALLIC = 0.22;
		SPECULAR = 1.0;
		ALPHA = mask * v_opacity * mix(0.84, 0.97, core);
	} else if (v_kind < 0.75) {
		// Radiator Coolant: vivid translucent emerald-teal antifreeze puddle
		ALBEDO = mix(vec3(0.10, 0.68, 0.40), vec3(0.04, 0.42, 0.25), core);
		ROUGHNESS = 0.04;
		METALLIC = 0.06;
		SPECULAR = 0.92;
		ALPHA = mask * v_opacity * mix(0.68, 0.88, core);
	} else {
		// Fuel (Petrol / Diesel): translucent wet amber with rainbow hydrocarbon sheen
		vec3 petrol_irid = vec3(0.10 * sheen_wave, 0.07 * (1.0 - sheen_wave), 0.11 * sheen_wave);
		ALBEDO = mix(vec3(0.22, 0.15, 0.05), vec3(0.10, 0.07, 0.03), core) + petrol_irid * 0.65;
		ROUGHNESS = 0.03;
		METALLIC = 0.14;
		SPECULAR = 0.95;
		ALPHA = mask * v_opacity * mix(0.58, 0.78, core);
	}
}
