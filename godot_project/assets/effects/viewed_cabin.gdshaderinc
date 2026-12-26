// The cabin of the vehicle that is looked at (WeatherFx.follow_cabin()): neither rain nor spray, mud or smoke is drawn in there.
global uniform mat4 viewed_cabin;           // world -> the vehicle: along, up, to the side
global uniform vec4 viewed_cabin_lo;        // w: the height of its floor
global uniform vec4 viewed_cabin_hi;
global uniform vec4 viewed_cabin_pane;      // the windscreen: inside is behind it

bool in_viewed_cabin(vec3 q) {
	return q.y > viewed_cabin_lo.w && all(greaterThan(q, viewed_cabin_lo.xyz)) && all(lessThan(q, viewed_cabin_hi.xyz)) && dot(q, viewed_cabin_pane.xyz) < viewed_cabin_pane.w;
}
