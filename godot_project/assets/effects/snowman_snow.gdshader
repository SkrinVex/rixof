shader_type spatial;
// Snow rolled by hand, see Snowmen.gd. UV + UV2.x: the place in the ball (radius 1), UV2.y: how deep inside of it, COLOR.rgb: the
// normal before the bone turned it, COLOR.a: 0 the lowest ball .. 1 the head.
render_mode diffuse_burley, specular_schlick_ggx;

uniform sampler2D noise_tex : repeat_enable, filter_linear_mipmap;
uniform float thaw : hint_range(0.0, 1.0) = 0.0;       // 1 = it melts: wet, grey and smooth

varying vec3 place;
varying vec3 side;
varying float deep;
varying float ball;

void vertex() {
	place = vec3(UV, UV2.x);
	deep = UV2.y;
	side = COLOR.rgb * 2.0 - 1.0;
	ball = COLOR.a;
}

// Height and how it changes along the three axes, from three sides
vec4 grain(vec3 p, vec3 w) {
	vec3 x = texture(noise_tex, p.yz).rgb, y = texture(noise_tex, p.zx + vec2(0.37, 0.11)).rgb, z = texture(noise_tex, p.xy + vec2(0.71, 0.53)).rgb;
	vec2 gx = x.gb * 2.0 - 1.0, gy = y.gb * 2.0 - 1.0, gz = z.gb * 2.0 - 1.0;
	return vec4(x.r * w.x + y.r * w.y + z.r * w.z, gy.y * w.y + gz.x * w.z, gx.x * w.x + gz.y * w.z, gx.y * w.x + gy.x * w.y);
}

void fragment() {
	vec3 w = abs(normalize(side));
	w = w * w * w;
	w /= w.x + w.y + w.z;
	vec4 lumps = grain(place * 0.42 + ball * 0.31, w);
	vec4 fine = grain(place * 1.9 + ball * 0.17, w);
	vec3 slope = lumps.yzw * 0.050 + fine.yzw * mix(0.030, 0.055, deep) * (1.0 - 0.7 * thaw);

	// The normal from the change of the height over the screen: needs no tangents, and the bones may turn as they like.
	vec3 dx = dFdx(VERTEX), dy = dFdy(VERTEX);
	vec3 r1 = cross(dy, NORMAL), r2 = cross(NORMAL, dx);
	float det = dot(dx, r1);
	vec3 grad = sign(det) * (dot(slope, dFdx(place)) * r1 + dot(slope, dFdy(place)) * r2);
	NORMAL = normalize(abs(det) * NORMAL - grad);

	vec3 snow = mix(vec3(0.68, 0.72, 0.78), vec3(0.84, 0.865, 0.90), smoothstep(0.30, 0.62, fine.x * 0.5 + lumps.x * 0.5));
	// Broken open it is coarser and a little blue.
	snow = mix(snow, snow * vec3(0.88, 0.94, 1.0) * (0.84 + 0.30 * fine.x), deep * 0.85);
	// It was rolled over the ground: a few bits of it stuck.
	float bits = smoothstep(0.79, 0.84, grain(place * 1.05 + 4.7 + ball, w).x) * (1.0 - ball) * (1.0 - 0.6 * deep);
	snow = mix(snow, vec3(0.24, 0.19, 0.13), bits * 0.45);
	ALBEDO = snow * mix(vec3(1.0), vec3(0.82, 0.86, 0.90), thaw);
	ROUGHNESS = mix(0.88, 0.36, thaw * smoothstep(0.30, 0.55, lumps.x + 0.1));
	SPECULAR = mix(0.3, 0.5, thaw);
	// Light goes some way through it: the side turned away from the sun is not that dark.
	BACKLIGHT = vec3(0.05, 0.06, 0.08);
}
