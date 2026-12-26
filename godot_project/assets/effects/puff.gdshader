shader_type spatial;
render_mode unshaded, shadows_disabled, cull_disabled, depth_draw_never;
// A puff of smoke or dust: a picture on a card, the colour comes with the instance.
#include "res://assets/effects/viewed_cabin.gdshaderinc"

uniform sampler2D albedo : source_color, filter_linear_mipmap, repeat_enable;
varying vec3 v_car;

void vertex() {
	v_car = (viewed_cabin * MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	if (in_viewed_cabin(v_car)) {
		discard;
	}
	vec4 c = texture(albedo, UV) * COLOR;
	ALBEDO = c.rgb;
	ALPHA = c.a;
}
