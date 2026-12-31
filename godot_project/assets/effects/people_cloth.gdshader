shader_type spatial;
// Clothes made of the body's own surface moved outwards, see main/GearShapes.gd: they fit any character and bend with it. Where they end is
// cut here, by the place on the body at rest. CUSTOM0: that place in metres, x to the left, y up, z ahead; w: how far the surface faces up.
render_mode diffuse_burley, specular_schlick_ggx, cull_disabled;

uniform int kind = 0;                                  // 0 high visibility vest, 1 jacket of the body armour, 2 gloves
uniform vec3 accent : source_color = vec3(0.7, 0.05, 0.04);
uniform vec4 body = vec4(1.03, 1.44, 0.01, 0.18);      // waist, base of the neck: height and depth, half width between the shoulders
uniform vec2 arm = vec2(0.38, 0.75);                   // where a sleeve ends, middle of the back of the hand
uniform float pull = 0.0;                               // m

varying vec4 rest;

// Clothes under a thing touch it in the folds: it is drawn a little nearer to the camera than it is.
vec4 nearer(vec3 at, vec3 out_of, float by, mat4 view, mat4 lens) {
	vec3 v = (view * vec4(at, 1.0)).xyz;
	float far = max(length(v), 0.001);
	float faces = clamp(0.5 - 2.5 * dot(normalize(mat3(view) * out_of), v / far), 0.0, 1.0);
	return lens * vec4(v * (1.0 - min(by * faces / far, 0.1)), 1.0);
}

void vertex() {
	rest = CUSTOM0;
	POSITION = nearer(VERTEX, NORMAL, IN_SHADOW_PASS ? 0.0 : pull, MODELVIEW_MATRIX, PROJECTION_MATRIX);
}

float weave(vec2 p) {
	vec2 q = p * 210.0;
	float far = clamp(1.5 - length(fwidth(q)) * 1.2, 0.0, 1.0);
	return mix(0.8, 0.55 + 0.45 * abs(sin(q.x * 3.14159) * sin(q.y * 3.14159)) * 2.0, far);
}

void fragment() {
	vec3 p = rest.xyz;
	float x = abs(p.x);
	vec3 tone = vec3(0.02);
	float rough = 0.9;
	float left;                                        // metres to the edge
	if (kind == 2) {
		left = x - arm.x;
		tone = vec3(0.022) * weave(p.xz);
		float pad = max(abs(x - arm.y) - 0.012, abs(p.z - body.z) - 0.034);
		if (rest.w > 0.25 && pad < 0.0) {
			tone = accent * (pad > -0.0025 ? 0.35 : 0.9);
			rough = 0.45;
		}
		if (left < 0.026) {
			tone = accent * 0.6;
			rough = 0.8;
		}
		if (left < 0.004) tone = vec3(0.01);
	} else {
		float ring = length(vec2(p.x, (p.z - body.z) * 0.9)) - (kind == 1 ? 0.100 : 0.090);
		left = min(p.y - body.x, p.y < body.y - 0.03 ? 1.0 : ring);
		if (kind == 0) {
			float hole = body.w - 0.022 - x + 0.018 * smoothstep(body.y - 0.10, body.y - 0.24, p.y);
			left = min(left, hole);
			if (p.z > body.z) left = min(left, max(x - max(p.y - (body.y - 0.20), 0.0) * 0.42, (body.y - 0.20) - p.y));
			tone = vec3(0.47, 0.80, 0.02) * (0.85 + 0.15 * weave(p.xy));
			float low = p.y - body.x;
			float band = min(abs(low - 0.085) - 0.022, abs(low - 0.185) - 0.022);
			float brace = low > 0.185 ? abs(x - 0.108) - 0.020 : 1.0;
			float tape = min(band, brace);
			if (tape < 0.006) tone = vec3(0.85, 0.22, 0.01);
			if (tape < 0.0) {
				tone = vec3(0.66, 0.68, 0.70);
				rough = 0.32;
			}
			if (p.z > body.z && x < 0.004) tone = vec3(0.03);
			if (left < 0.007) tone = vec3(0.85, 0.22, 0.01);
		} else {
			left = min(left, arm.x - x);
			tone = vec3(0.026, 0.027, 0.030) * weave(p.xy + p.zz * 0.7);
			if (left < 0.010) tone = accent * 0.7;
			if (left < 0.003) tone = vec3(0.01);
		}
	}
	if (left < 0.0) discard;
	ALBEDO = tone;
	ROUGHNESS = rough;
	SPECULAR = 0.35;
	if (!FRONT_FACING) {
		NORMAL = -NORMAL;
		ALBEDO *= 0.3;
	}
}
