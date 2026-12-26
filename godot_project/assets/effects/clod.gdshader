shader_type spatial;
// Lumps of mud and crumbs of snow in the air
#include "res://assets/effects/viewed_cabin.gdshaderinc"

void vertex() {
	if (in_viewed_cabin((viewed_cabin * MODEL_MATRIX[3]).xyz)) {
		VERTEX = vec3(0.0);
	}
}

void fragment() {
	ALBEDO = COLOR.rgb;
	ROUGHNESS = 0.6;
	SPECULAR = 0.3;
}
