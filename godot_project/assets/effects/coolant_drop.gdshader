shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never;

// Mobile-friendly procedural antifreeze stream & droplet shader (0 texture fetches, 1 GPU draw call).
// Quad +Y axis aligns with world velocity so droplets stretch naturally into pressurized jets!

varying vec4 v_col;
varying float v_steam_mix;

void vertex() {
	v_col = COLOR;
	v_steam_mix = INSTANCE_CUSTOM.r;
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	// Slight teardrop taper: fuller head at bottom/leading edge, sleek tapered tail
	float taper = mix(0.68, 1.05, clamp(UV.y, 0.0, 1.0));
	float dx = p.x / max(taper, 0.15);
	float d = length(vec2(dx, p.y));
	float mask = 1.0 - smoothstep(0.58, 0.98, d);
	if (mask <= 0.005) {
		discard;
	}
	float core = 1.0 - smoothstep(0.0, 0.62, d);
	// Bright wet specular ridge along left-center of droplet
	float spec = exp(-pow((dx + 0.22) * 3.8, 2.0) - pow(p.y * 1.4, 2.0)) * 0.48;
	vec3 antifreeze = mix(vec3(0.07, 0.50, 0.30), vec3(0.18, 0.80, 0.49), core) + vec3(0.45, 0.95, 0.72) * spec;
	// Hot boiling coolant slightly aerates / turns frothy pale mint-white
	vec3 col = mix(antifreeze, vec3(0.76, 0.94, 0.86), v_steam_mix * 0.48);
	ALBEDO = col * v_col.rgb;
	ALPHA = mask * v_col.a;
}
