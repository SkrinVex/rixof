shader_type spatial;
render_mode skip_vertex_transform, vertex_lighting, diffuse_lambert_wrap, specular_disabled, shadows_disabled, cull_disabled, depth_draw_never;
// Water in the air. The card flies by itself: where it starts, how fast and when is written into its transform once
// (WaterSpray.gd), so a whole splash costs the processor nothing after that, and the replay only has to turn the clock.

uniform sampler2D atlas : filter_linear_mipmap, repeat_disable;
uniform float elapsed;
uniform vec3 drags;         // of sheet, drops and mist, 1/s
uniform vec3 falls;         // the speed at which each ends up falling, m/s
#include "res://assets/effects/viewed_cabin.gdshaderinc"
varying vec3 v_car;
varying vec4 v_col;
varying float v_thin;      // from this thickness on the water holds together
varying float v_soft;
varying float v_over;      // m above the place it came from

void vertex() {
	vec3 speed = MODEL_MATRIX[0].xyz;
	float life = MODEL_MATRIX[1].y;
	float dice = MODEL_MATRIX[1].z;
	float kind = MODEL_MATRIX[2].z;      // 0 sheet, 1 drops, 2 mist; 4 more: from a nozzle in the air, not off the ground
	bool air = kind > 3.5;
	kind = air ? kind - 4.0 : kind;
	vec3 from = MODEL_MATRIX[3].xyz;
	float age = elapsed - MODEL_MATRIX[1].x;
	float t = age / max(life, 0.01);
	vec2 q = VERTEX.xy * 2.0;
	v_col = COLOR;
	if (t < 0.0 || t >= 1.0) {
		VERTEX = vec3(0.0, 0.0, 1.0);
		v_col.a = 0.0;
	} else {
		bool mist = kind > 1.5;
		int which = int(kind + 0.5);
		float drag = drags[which];
		vec3 fall = vec3(0.0, falls[which], 0.0);
		float left = exp(-drag * age);
		vec3 at = from + (speed - fall) * (1.0 - left) / drag + fall * age;
		vec3 now = (speed - fall) * left + fall;
		float size = mix(MODEL_MATRIX[2].x, MODEL_MATRIX[2].y, mist ? sqrt(t) : 1.0 - (1.0 - t) * (1.0 - t));
		vec3 eye = (VIEW_MATRIX * vec4(at, 1.0)).xyz;
		vec3 way = mat3(VIEW_MATRIX) * now;
		vec2 flat_way = way.xy - eye.xy * (way.z / min(eye.z, -0.3));
		float quick = length(flat_way);
		vec2 up = quick > 0.05 ? flat_way / quick : vec2(0.0, 1.0);
		float stretch = 1.0;
		if (mist) {
			float turn = dice * 6.2832 + age * (dice - 0.5) * 0.8;
			up = vec2(sin(turn), cos(turn));
		} else {
			stretch = 1.0 + min(quick * (kind > 0.5 ? 0.05 : 0.07), 0.9);
			// The threads of a sheet stay with their foot while the drops lead.
			up = normalize(mix(vec2(0.0, 1.0), up, kind > 0.5 || air ? 1.0 : 0.75) + vec2(0.0, 0.001));
		}
		vec2 side = vec2(up.y, -up.x) * (fract(dice * 7.0) > 0.5 ? 1.0 : -1.0);
		VERTEX = eye + vec3(side * q.x * size + up * q.y * size * stretch, 0.0);
		v_car = (viewed_cabin * INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
		v_over = air ? 1.0 : (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).y - from.y;
		NORMAL = normalize(mat3(VIEW_MATRIX) * vec3(0.0, 0.8, 0.0) + vec3(q * 0.35, 0.6));
		v_thin = mist ? 0.04 : mix(kind > 0.5 ? 0.18 : 0.07, 0.80, t * sqrt(t));
		v_soft = mist ? 0.9 : 0.26;
		v_col.a *= smoothstep(0.35, 1.1, -eye.z) * smoothstep(0.0, mist ? 0.18 : 0.05, t) * (mist ? (1.0 - t) : 1.0 - smoothstep(0.80, 1.0, t));
		vec2 cell = mist ? vec2(1.0, 1.0) : kind > 0.5 ? vec2(0.0, 1.0) : vec2(step(0.5, fract(dice * 3.0)), 0.0);
		UV = (UV + cell) * 0.5;
	}
}

void fragment() {
	vec4 t = texture(atlas, UV);
	float a = smoothstep(v_thin, v_thin + v_soft, t.r) * v_col.a * smoothstep(-0.02, 0.07, v_over);
	if (a < 0.004 || in_viewed_cabin(v_car)) {
		discard;
	}
	ALBEDO = v_col.rgb * (0.50 + 0.95 * t.g);
	ALPHA = a;
}
