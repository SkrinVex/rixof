class_name DashScreen
extends RefCounted
## Custom modular digital instrument screen for vehicles and mods.
##
## Declared in any `.truck` file with one or more lines:
##   ;rixof_dash_screen <material> [preset=scooter|sport|ev|compact] [accent=#rrggbb]
##     [bg=#rrggbb] [max_speed=45] [max_rpm=8000] [redline=6500] [units=kmh|mph]
##     [uv=u0,v0,u1,v1] [rotate=0|90|180|270] [flip_x=0|1] [flip_y=0|1]
##
## Renders purely via a resolution-independent SDF fragment shader (1 draw call, 0 SubViewports,
## 0 extra VRAM) that stays razor-sharp in Cockpit, Free Cam, Photo Mode, and Replays.
## When `uv=` is omitted, the submesh's UV bounding box is auto-fitted to [0..1]x[0..1], so
## even legacy Ogre meshes with cropped `renderdash` UVs render at full vector sharpness.

const PRESETS := {
	"scooter": 0,
	"ebike": 0,
	"sport": 1,
	"moto": 1,
	"digital": 1,
	"ev": 2,
	"modern": 2,
	"compact": 3,
	"minimal": 3,
}

const ACCENT_COLORS := [
	Color("38d9ff"), # Cyan
	Color("ffb830"), # Amber
	Color("2ef2d6"), # Mint / Teal
	Color("a6f740"), # Neon Lime
	Color("ff4238"), # Sport Red
	Color("eef4ff"), # Ice White
]

const PRESET_CHOICES := [
	[-1, "STOCK", "СТОК"],
	[0, "SCOOTER", "САМОКАТ"],
	[1, "SPORT", "СПОРТ"],
	[2, "EV", "ЭЛЕКТРО"],
	[3, "COMPACT", "МИНИМАЛ"],
]

# Standard 7-segment bitmasks: bit0=top, 1=top-right, 2=bot-right, 3=bot, 4=bot-left, 5=top-left, 6=mid
const SEG_DIGITS := [63, 6, 91, 79, 102, 109, 125, 7, 127, 111]
const SEG_P := 115     # top, tr, tl, bl, mid
const SEG_R := 80      # bl, mid (r)
const SEG_N := 84      # bl, br, mid (n)
const SEG_D := 94      # tr, br, bot, bl, mid (d)
const SEG_S := 109     # S
const SEG_E := 121     # E
const SEG_DASH := 64   # -

const LAMP_LEFT := 1 << 0
const LAMP_RIGHT := 1 << 1
const LAMP_LOW := 1 << 2
const LAMP_HIGH := 1 << 3
const LAMP_FOG := 1 << 4
const LAMP_PARK := 1 << 5
const LAMP_BRAKE := 1 << 6
const LAMP_WARN_BATT := 1 << 7
const LAMP_WARN_TEMP := 1 << 8
const LAMP_WARN_OIL := 1 << 9
const LAMP_SHIFT := 1 << 10

const SHADER := """
shader_type spatial;
render_mode unshaded, cull_disabled, shadows_disabled;

uniform int preset = 0;               // 0=scooter, 1=sport, 2=ev, 3=compact
uniform vec4 uv_rect = vec4(0.0, 0.0, 1.0, 1.0); // xy=uv_min, zw=uv_span
uniform vec4 xform = vec4(0.0, 0.0, 0.0, 0.0);   // x=rot(0..3), y=flip_x, z=flip_y, w=mph(0/1)
uniform vec3 accent : source_color = vec3(0.22, 0.85, 1.0);
uniform vec3 bg_col : source_color = vec3(0.012, 0.016, 0.024);

uniform ivec4 digits_a = ivec4(0, 0, 63, 94);    // xyz=speed masks, w=gear/mode 7-seg mask
uniform ivec4 digits_b = ivec4(1, 6, 63, 63);    // x=speed_len(1..3), yzw=battery% masks
uniform vec4 meters = vec4(0.0, 1.0, 0.45, 1.0); // x=power/rpm (-1..1), y=batt, z=temp, w=fuel
uniform float power_bright = 1.0;
uniform int lamps = 0;
uniform int mode_id = 0;              // 0=D, 1=S+(unlocked), 2=R, 3=P, 4=N
uniform bool is_ev = false;

const vec2 SEG_AT[7] = vec2[7](
	vec2(0.0, -2.0), vec2(1.0, -1.0), vec2(1.0, 1.0),
	vec2(0.0, 2.0), vec2(-1.0, 1.0), vec2(-1.0, -1.0), vec2(0.0, 0.0)
);

float aa_mask(float d) {
	float w = max(fwidth(d), 0.0012);
	return 1.0 - smoothstep(-w * 0.65, w * 0.65, d);
}

float sd_rbox(vec2 p, vec2 c, vec2 h, float r) {
	vec2 q = abs(p - c) - (h - vec2(r));
	return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

float sd_seg(vec2 p, vec2 a, vec2 b, float r) {
	vec2 pa = p - a;
	vec2 ba = b - a;
	float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
	return length(pa - ba * h) - r;
}

float sd_circle(vec2 p, vec2 c, float r) {
	return length(p - c) - r;
}

// Crisp rounded 7-segment digit centered at origin, local box ~[-1.0..1.0] x [-2.0..2.0] scaled by `sc`
vec2 draw_7seg(vec2 p, vec2 c, vec2 sc, int mask, float slant) {
	vec2 q = (p - c) / sc;
	q.x += q.y * slant;
	float on_v = 0.0;
	float off_v = 0.0;
	for (int i = 0; i < 7; i++) {
		vec2 pos = SEG_AT[i];
		bool horiz = (abs(pos.x) < 0.5);
		vec2 half_sz = horiz ? vec2(0.76, 0.24) : vec2(0.24, 0.76);
		float d = sd_rbox(q, pos, half_sz, 0.13);
		float m = aa_mask(d);
		if ((mask & (1 << i)) != 0) {
			on_v = max(on_v, m);
		} else {
			off_v = max(off_v, m);
		}
	}
	return vec2(on_v, off_v);
}

// Crisp minimal vector glyphs for units (KM/H, MPH, %, +) in local box [-0.5..0.5]^2
float glyph_letter(vec2 q, int ch) {
	float d = 1e5;
	float t = 0.11;
	if (ch == 0) { // K
		d = min(d, sd_seg(q, vec2(-0.34, -0.42), vec2(-0.34, 0.42), t));
		d = min(d, sd_seg(q, vec2(0.32, -0.42), vec2(-0.24, 0.02), t));
		d = min(d, sd_seg(q, vec2(-0.14, -0.04), vec2(0.34, 0.42), t));
	} else if (ch == 1) { // M
		d = min(d, sd_seg(q, vec2(-0.38, 0.42), vec2(-0.38, -0.42), t));
		d = min(d, sd_seg(q, vec2(-0.38, -0.42), vec2(0.0, 0.10), t));
		d = min(d, sd_seg(q, vec2(0.0, 0.10), vec2(0.38, -0.42), t));
		d = min(d, sd_seg(q, vec2(0.38, -0.42), vec2(0.38, 0.42), t));
	} else if (ch == 2) { // /
		d = min(d, sd_seg(q, vec2(-0.22, 0.42), vec2(0.22, -0.42), t * 0.9));
	} else if (ch == 3) { // H
		d = min(d, sd_seg(q, vec2(-0.32, -0.42), vec2(-0.32, 0.42), t));
		d = min(d, sd_seg(q, vec2(0.32, -0.42), vec2(0.32, 0.42), t));
		d = min(d, sd_seg(q, vec2(-0.32, 0.0), vec2(0.32, 0.0), t));
	} else if (ch == 4) { // P
		d = min(d, sd_seg(q, vec2(-0.30, -0.42), vec2(-0.30, 0.42), t));
		d = min(d, sd_seg(q, vec2(-0.30, -0.42), vec2(0.22, -0.42), t));
		d = min(d, sd_seg(q, vec2(0.22, -0.42), vec2(0.28, -0.22), t));
		d = min(d, sd_seg(q, vec2(0.28, -0.22), vec2(0.22, 0.02), t));
		d = min(d, sd_seg(q, vec2(-0.30, 0.02), vec2(0.22, 0.02), t));
	} else if (ch == 5) { // %
		d = min(d, sd_seg(q, vec2(-0.28, 0.38), vec2(0.28, -0.38), t * 0.85));
		d = min(d, abs(sd_circle(q, vec2(-0.24, -0.24), 0.14)) - t * 0.72);
		d = min(d, abs(sd_circle(q, vec2(0.24, 0.24), 0.14)) - t * 0.72);
	} else if (ch == 6) { // +
		d = min(d, sd_seg(q, vec2(-0.30, 0.0), vec2(0.30, 0.0), t));
		d = min(d, sd_seg(q, vec2(0.0, -0.30), vec2(0.0, 0.30), t));
	} else if (ch == 7) { // S
		d = min(d, sd_seg(q, vec2(0.28, -0.40), vec2(-0.26, -0.40), t));
		d = min(d, sd_seg(q, vec2(-0.26, -0.40), vec2(-0.26, -0.02), t));
		d = min(d, sd_seg(q, vec2(-0.26, -0.02), vec2(0.28, -0.02), t));
		d = min(d, sd_seg(q, vec2(0.28, -0.02), vec2(0.28, 0.40), t));
		d = min(d, sd_seg(q, vec2(0.28, 0.40), vec2(-0.28, 0.40), t));
	} else if (ch == 8) { // D
		d = min(d, sd_seg(q, vec2(-0.30, -0.42), vec2(-0.30, 0.42), t));
		d = min(d, sd_seg(q, vec2(-0.30, -0.42), vec2(0.16, -0.42), t));
		d = min(d, sd_seg(q, vec2(0.16, -0.42), vec2(0.32, -0.18), t));
		d = min(d, sd_seg(q, vec2(0.32, -0.18), vec2(0.32, 0.18), t));
		d = min(d, sd_seg(q, vec2(0.32, 0.18), vec2(0.16, 0.42), t));
		d = min(d, sd_seg(q, vec2(0.16, 0.42), vec2(-0.30, 0.42), t));
	} else if (ch == 9) { // R
		d = min(d, sd_seg(q, vec2(-0.30, -0.42), vec2(-0.30, 0.42), t));
		d = min(d, sd_seg(q, vec2(-0.30, -0.42), vec2(0.20, -0.42), t));
		d = min(d, sd_seg(q, vec2(0.20, -0.42), vec2(0.28, -0.20), t));
		d = min(d, sd_seg(q, vec2(0.28, -0.20), vec2(0.20, 0.02), t));
		d = min(d, sd_seg(q, vec2(-0.30, 0.02), vec2(0.20, 0.02), t));
		d = min(d, sd_seg(q, vec2(0.02, 0.02), vec2(0.32, 0.42), t));
	} else if (ch == 10) { // N
		d = min(d, sd_seg(q, vec2(-0.30, 0.42), vec2(-0.30, -0.42), t));
		d = min(d, sd_seg(q, vec2(-0.30, -0.42), vec2(0.30, 0.42), t));
		d = min(d, sd_seg(q, vec2(0.30, 0.42), vec2(0.30, -0.42), t));
	}
	return aa_mask(d);
}

float draw_unit_label(vec2 p, vec2 c, vec2 sc, bool mph) {
	vec2 q = (p - c) / sc;
	float m = 0.0;
	if (mph) {
		m = max(m, glyph_letter(q - vec2(-1.15, 0.0), 1)); // M
		m = max(m, glyph_letter(q - vec2( 0.00, 0.0), 4)); // P
		m = max(m, glyph_letter(q - vec2( 1.15, 0.0), 3)); // H
	} else {
		m = max(m, glyph_letter(q - vec2(-1.55, 0.0), 0)); // K
		m = max(m, glyph_letter(q - vec2(-0.48, 0.0), 1)); // M
		m = max(m, glyph_letter(q - vec2( 0.48, 0.0), 2)); // /
		m = max(m, glyph_letter(q - vec2( 1.42, 0.0), 3)); // H
	}
	return m;
}

// Headlight icon centered at c, radius r
float icon_headlight(vec2 p, vec2 c, float r, bool high_beam) {
	vec2 q = (p - c) / r;
	float body = max(sd_circle(q, vec2(-0.10, 0.0), 0.62), -(q.x + 0.14));
	float shell = abs(body) - 0.12;
	float slant = high_beam ? 0.0 : 0.22;
	float rays = sd_seg(q, vec2(-0.42, -0.42), vec2(-0.98, -0.42 + slant), 0.09);
	rays = min(rays, sd_seg(q, vec2(-0.42, 0.0), vec2(-0.98, slant), 0.09));
	rays = min(rays, sd_seg(q, vec2(-0.42, 0.42), vec2(-0.98, 0.42 + slant), 0.09));
	return aa_mask(min(shell, rays));
}

// Brake / parking circle icon centered at c, radius r
float icon_brake(vec2 p, vec2 c, float r) {
	vec2 q = (p - c) / r;
	float ring = abs(sd_circle(q, vec2(0.0), 0.72)) - 0.12;
	float dot_c = sd_circle(q, vec2(0.0), 0.24);
	return aa_mask(min(ring, dot_c));
}

// Battery silhouette icon centered at c, half-size (w, h)
float icon_battery(vec2 p, vec2 c, vec2 sz) {
	vec2 q = (p - c) / sz;
	float body = abs(sd_rbox(q, vec2(-0.08, 0.0), vec2(0.76, 0.56), 0.12)) - 0.11;
	float cap = sd_rbox(q, vec2(0.84, 0.0), vec2(0.14, 0.28), 0.05);
	return aa_mask(min(body, cap));
}

// Turn arrow centered at c, dir = -1 left / +1 right
float icon_arrow(vec2 p, vec2 c, float r, float dir) {
	vec2 q = (p - c) / r;
	q.x *= dir;
	float stem = sd_rbox(q, vec2(-0.28, 0.0), vec2(0.45, 0.22), 0.04);
	float tip_d = max(q.x - 0.78, max(abs(q.y) - (0.78 - q.x) * 0.92, -0.02 - q.x));
	return aa_mask(min(stem, tip_d));
}

vec3 draw_speed_number(vec2 p, vec2 center, vec2 digit_sc, float step_x, float slant, vec3 col_on, vec3 col_ghost) {
	int len = clamp(digits_b.x, 1, 3);
	vec3 out_c = vec3(0.0);
	if (len == 1) {
		vec2 d0 = draw_7seg(p, center, digit_sc, digits_a.z, slant);
		out_c += col_on * d0.x + col_ghost * d0.y;
	} else if (len == 2) {
		vec2 d0 = draw_7seg(p, center - vec2(step_x * 0.5, 0.0), digit_sc, digits_a.y, slant);
		vec2 d1 = draw_7seg(p, center + vec2(step_x * 0.5, 0.0), digit_sc, digits_a.z, slant);
		out_c += col_on * max(d0.x, d1.x) + col_ghost * max(d0.y, d1.y);
	} else {
		vec2 d0 = draw_7seg(p, center - vec2(step_x, 0.0), digit_sc, digits_a.x, slant);
		vec2 d1 = draw_7seg(p, center, digit_sc, digits_a.y, slant);
		vec2 d2 = draw_7seg(p, center + vec2(step_x, 0.0), digit_sc, digits_a.z, slant);
		out_c += col_on * max(max(d0.x, d1.x), d2.x) + col_ghost * max(max(d0.y, d1.y), d2.y);
	}
	return out_c;
}

vec3 draw_batt_pct(vec2 p, vec2 right_pos, vec2 digit_sc, float step_x, vec3 col) {
	vec3 out_c = vec3(0.0);
	// Percent sign on the far right
	float pct_m = glyph_letter((p - right_pos) / (digit_sc * vec2(2.6, 3.2)), 5);
	out_c += col * pct_m;
	// 1..3 digits to the left of '%'
	int m0 = digits_b.y;
	int m1 = digits_b.z;
	int m2 = digits_b.w;
	vec2 d2 = draw_7seg(p, right_pos - vec2(step_x * 1.15, 0.0), digit_sc, m2, 0.0);
	out_c += col * d2.x;
	if (m1 != 0 || m0 != 0) {
		vec2 d1 = draw_7seg(p, right_pos - vec2(step_x * 2.15, 0.0), digit_sc, m1, 0.0);
		out_c += col * d1.x;
	}
	if (m0 != 0) {
		vec2 d0 = draw_7seg(p, right_pos - vec2(step_x * 3.15, 0.0), digit_sc, m0, 0.0);
		out_c += col * d0.x;
	}
	return out_c;
}

void fragment() {
	vec2 uv = (UV - uv_rect.xy) / max(uv_rect.zw, vec2(1e-5));
	if (xform.y > 0.5) uv.x = 1.0 - uv.x;
	if (xform.z > 0.5) uv.y = 1.0 - uv.y;
	int rot = int(round(xform.x)) & 3;
	if (rot == 1) uv = vec2(uv.y, 1.0 - uv.x);
	else if (rot == 2) uv = vec2(1.0 - uv.x, 1.0 - uv.y);
	else if (rot == 3) uv = vec2(1.0 - uv.y, uv.x);

	vec3 c = bg_col;
	bool mph = xform.w > 0.5;
	float pb = clamp(power_bright, 0.0, 1.2);
	float blink = step(0.45, fract(TIME * 2.2));
	float fast_blink = step(0.5, fract(TIME * 7.0));

	// Subtle outer glass bezel border
	float frame_outer = sd_rbox(uv, vec2(0.5), vec2(0.485, 0.485), 0.05);
	float frame_inner = sd_rbox(uv, vec2(0.5), vec2(0.468, 0.468), 0.042);
	float border_m = aa_mask(max(frame_outer, -frame_inner));
	c += mix(vec3(0.035, 0.042, 0.055), accent * 0.28, pb > 0.05 ? 0.55 : 0.0) * border_m;

	if (pb > 0.02) {
		vec3 col_white = vec3(0.95, 0.97, 1.0);
		vec3 col_dim = vec3(0.10, 0.13, 0.18);
		vec3 col_ghost = vec3(0.038, 0.046, 0.062);
		vec3 col_green = vec3(0.16, 0.94, 0.42);
		vec3 col_blue = vec3(0.20, 0.62, 1.0);
		vec3 col_amber = vec3(1.0, 0.64, 0.10);
		vec3 col_red = vec3(1.0, 0.18, 0.14);

		bool hl_low = (lamps & 4) != 0;
		bool hl_high = (lamps & 8) != 0;
		bool park_on = (lamps & 32) != 0;
		bool brake_on = (lamps & 64) != 0;
		bool left_on = (lamps & 1) != 0;
		bool right_on = (lamps & 2) != 0;
		bool warn_batt = (lamps & 128) != 0;
		bool warn_temp = (lamps & 256) != 0;
		bool warn_oil = (lamps & 512) != 0;
		bool shift_on = (lamps & 1024) != 0;

		float batt = clamp(meters.y, 0.0, 1.0);
		vec3 batt_col = (batt < 0.16 || warn_batt) ? col_red * (0.45 + 0.55 * blink) : (batt < 0.36 ? col_amber : col_green);

		if (preset == 0) {
			// === PRESET 0: SCOOTER / E-BIKE OLED (Square / Vertical, ultra-legible!) ===
			// 1. Top status row (y = 0.13): Headlight + Brake on left, Drive Mode badge on right
			float hl_m = icon_headlight(uv, vec2(0.18, 0.135), 0.062, hl_high);
			vec3 hl_c = hl_high ? col_blue : (hl_low ? col_green : col_dim);
			c = mix(c, hl_c, hl_m * (hl_high || hl_low ? 1.0 : 0.45));

			float br_m = icon_brake(uv, vec2(0.37, 0.135), 0.056);
			bool br_lit = brake_on || park_on;
			c = mix(c, br_lit ? col_red : col_dim, br_m * (br_lit ? 1.0 : 0.42));

			// Drive Mode pill on top-right [0.58..0.89, 0.075..0.195]
			float pill_d = sd_rbox(uv, vec2(0.735, 0.135), vec2(0.155, 0.062), 0.025);
			vec3 mode_bg = mode_id == 1 ? col_amber : (mode_id == 2 ? col_amber : (mode_id == 3 ? col_red : accent));
			float pill_fill = aa_mask(pill_d);
			c = mix(c, mode_bg * 0.24, pill_fill);
			float pill_ring = aa_mask(abs(pill_d) - 0.006);
			c = mix(c, mode_bg, pill_ring);
			if (mode_id == 1) {
				// S+ (Unlocked / Sport)
				float gm1 = glyph_letter((uv - vec2(0.690, 0.135)) / vec2(0.078, 0.082), 7);
				float gm2 = glyph_letter((uv - vec2(0.785, 0.135)) / vec2(0.068, 0.072), 6);
				c = mix(c, col_amber * 1.15, max(gm1, gm2));
			} else {
				int mch = mode_id == 2 ? 9 : (mode_id == 3 ? 4 : (mode_id == 4 ? 10 : 8));
				float gm = glyph_letter((uv - vec2(0.735, 0.135)) / vec2(0.082, 0.084), mch);
				c = mix(c, mode_bg * 1.15, gm);
			}

			// Thin top divider
			c = mix(c, accent * 0.35, aa_mask(sd_rbox(uv, vec2(0.5, 0.232), vec2(0.41, 0.004), 0.002)));

			// 2. Hero Speedometer (y = 0.435) — huge crisp centered digits!
			float spd_step = digits_b.x >= 3 ? 0.255 : 0.305;
			vec2 spd_sc = digits_b.x >= 3 ? vec2(0.082, 0.060) : vec2(0.094, 0.066);
			c += draw_speed_number(uv, vec2(0.50, 0.435), spd_sc, spd_step, 0.05, col_white, col_ghost);

			// Crisp KM/H or MPH unit label directly beneath digits (y = 0.635)
			float unit_m = draw_unit_label(uv, vec2(0.50, 0.632), vec2(0.062, 0.052), mph);
			c = mix(c, accent * 0.92, unit_m);

			// 3. Live Power / Regen segmented bar (12 cells, y = 0.735)
			float pwr = clamp(meters.x, -1.0, 1.0);
			float pwr_abs = abs(pwr);
			bool regen = pwr < -0.04;
			if (uv.x > 0.09 && uv.x < 0.91 && uv.y > 0.695 && uv.y < 0.775) {
				float u_bar = (uv.x - 0.10) / 0.80;
				float seg_f = u_bar * 12.0;
				int seg_i = int(floor(seg_f));
				float cell_x = fract(seg_f) - 0.5;
				float cell_y = (uv.y - 0.735) / 0.028;
				if (seg_i >= 0 && seg_i < 12) {
					float m = aa_mask(sd_rbox(vec2(cell_x, cell_y), vec2(0.0), vec2(0.36, 0.92), 0.12));
					float frac = (float(seg_i) + 0.5) / 12.0;
					bool lit = pwr_abs >= frac - 0.04 && pwr_abs > 0.02;
					vec3 seg_c = regen ? col_blue : (seg_i >= 10 ? col_red : (seg_i >= 8 ? col_amber : accent));
					c = mix(c, lit ? seg_c : col_dim * 0.75, m);
				}
			}

			// 4. Bottom Battery row (y = 0.865): Icon + 8-cell segmented bar + crisp %
			float b_icon = icon_battery(uv, vec2(0.145, 0.868), vec2(0.050, 0.045));
			c = mix(c, batt_col, b_icon);

			if (uv.x > 0.21 && uv.x < 0.64 && uv.y > 0.82 && uv.y < 0.92) {
				float u_b = (uv.x - 0.22) / 0.41;
				float sf = u_b * 8.0;
				int si = int(floor(sf));
				float cx = fract(sf) - 0.5;
				float cy = (uv.y - 0.868) / 0.032;
				if (si >= 0 && si < 8) {
					float m = aa_mask(sd_rbox(vec2(cx, cy), vec2(0.0), vec2(0.36, 0.92), 0.12));
					bool filled = batt > 0.01 && batt >= (float(si) + 0.45) / 8.0;
					c = mix(c, filled ? batt_col : col_dim * 0.75, m);
				}
			}
			c += draw_batt_pct(uv, vec2(0.885, 0.868), vec2(0.023, 0.018), 0.062, batt_col);
		} else if (preset == 1) {
			// === PRESET 1: SPORT / MOTO / RACE DIGITAL TFT ===
			// 1. Top 16-segment RPM bar (y = 0.15)
			float rpm_f = clamp(meters.x, 0.0, 1.0);
			if (uv.x > 0.06 && uv.x < 0.94 && uv.y > 0.08 && uv.y < 0.23) {
				float u_r = (uv.x - 0.07) / 0.86;
				float sf = u_r * 16.0;
				int si = int(floor(sf));
				float cx = fract(sf) - 0.5;
				float cy = (uv.y - 0.155) / 0.052;
				if (si >= 0 && si < 16) {
					float m = aa_mask(sd_rbox(vec2(cx, cy), vec2(0.0), vec2(0.36, 0.92), 0.10));
					bool lit = (rpm_f >= (float(si) + 0.35) / 16.0) || shift_on;
					vec3 sc = si >= 13 ? col_red : (si >= 10 ? col_amber : accent);
					if (shift_on) sc = col_red * fast_blink;
					c = mix(c, lit ? sc : col_dim * 0.70, m);
				}
			}

			// 2. Center-left Speed (x = 0.36, y = 0.49) + KM/H (y = 0.69)
			float s_step = digits_b.x >= 3 ? 0.190 : 0.220;
			vec2 s_sc = digits_b.x >= 3 ? vec2(0.060, 0.056) : vec2(0.070, 0.062);
			c += draw_speed_number(uv, vec2(0.355, 0.485), s_sc, s_step, 0.05, col_white, col_ghost);
			c = mix(c, accent * 0.90, draw_unit_label(uv, vec2(0.355, 0.680), vec2(0.050, 0.044), mph));

			// 3. Center-right Gear Box (x = 0.79, y = 0.51)
			float gbox = sd_rbox(uv, vec2(0.79, 0.505), vec2(0.135, 0.195), 0.03);
			c = mix(c, accent * 0.14, aa_mask(gbox));
			c = mix(c, accent * 0.85, aa_mask(abs(gbox) - 0.008));
			vec2 gd = draw_7seg(uv, vec2(0.79, 0.505), vec2(0.076, 0.064), digits_a.w, 0.04);
			c += accent * 1.15 * gd.x + col_ghost * gd.y;

			// 4. Bottom Telltales & Energy Bar (y = 0.85)
			c = mix(c, left_on ? col_green : col_dim * 0.45, icon_arrow(uv, vec2(0.12, 0.86), 0.048, -1.0));
			c = mix(c, right_on ? col_green : col_dim * 0.45, icon_arrow(uv, vec2(0.24, 0.86), 0.048, 1.0));
			c = mix(c, hl_high ? col_blue : (hl_low ? col_green : col_dim * 0.45), icon_headlight(uv, vec2(0.38, 0.86), 0.050, hl_high));
			c = mix(c, (brake_on || park_on) ? col_red : col_dim * 0.45, icon_brake(uv, vec2(0.50, 0.86), 0.046));
			// Fuel or Battery bar [0.60..0.92]
			float energy = is_ev ? batt : clamp(meters.w, 0.0, 1.0);
			vec3 e_col = energy < 0.16 ? col_red : (energy < 0.32 ? col_amber : (is_ev ? col_green : accent));
			float eb_bg = aa_mask(sd_rbox(uv, vec2(0.76, 0.86), vec2(0.16, 0.036), 0.012));
			c = mix(c, col_dim * 0.8, eb_bg);
			if (energy > 0.01) {
				float fw = 0.152 * energy;
				float eb_fg = aa_mask(sd_rbox(uv, vec2(0.608 + fw, 0.86), vec2(fw, 0.026), 0.008));
				c = mix(c, e_col, eb_fg);
			}
		} else if (preset == 2) {
			// === PRESET 2: EV / MODERN AUTOMOTIVE DIGITAL CLUSTER ===
			// Top icons (y = 0.13)
			c = mix(c, left_on ? col_green : col_dim * 0.4, icon_arrow(uv, vec2(0.14, 0.135), 0.046, -1.0));
			c = mix(c, hl_high ? col_blue : (hl_low ? col_green : col_dim * 0.4), icon_headlight(uv, vec2(0.42, 0.135), 0.050, hl_high));
			c = mix(c, (brake_on || park_on) ? col_red : col_dim * 0.4, icon_brake(uv, vec2(0.58, 0.135), 0.046));
			c = mix(c, right_on ? col_green : col_dim * 0.4, icon_arrow(uv, vec2(0.86, 0.135), 0.046, 1.0));

			// Center Speed + KM/H
			float e_step = digits_b.x >= 3 ? 0.205 : 0.240;
			vec2 e_sc = digits_b.x >= 3 ? vec2(0.065, 0.058) : vec2(0.074, 0.064);
			c += draw_speed_number(uv, vec2(0.40, 0.44), e_sc, e_step, 0.05, col_white, col_ghost);
			c = mix(c, accent * 0.90, draw_unit_label(uv, vec2(0.40, 0.635), vec2(0.052, 0.045), mph));

			// Right P R N D selector column (x = 0.82)
			for (int k = 0; k < 4; k++) {
				int ch_id = k == 0 ? 4 : (k == 1 ? 9 : (k == 2 ? 10 : 8));
				bool active_m = (k == 0 && mode_id == 3) || (k == 1 && mode_id == 2) || (k == 2 && mode_id == 4) || (k == 3 && (mode_id == 0 || mode_id == 1));
				float yy = 0.28 + float(k) * 0.125;
				if (active_m) {
					c = mix(c, accent * 0.26, aa_mask(sd_rbox(uv, vec2(0.82, yy), vec2(0.095, 0.052), 0.02)));
				}
				float gm = glyph_letter((uv - vec2(0.82, yy)) / vec2(0.068, 0.068), ch_id);
				c = mix(c, active_m ? accent * 1.15 : col_dim, gm);
			}

			// Power/Regen bar (y = 0.74)
			float pwr2 = clamp(meters.x, -1.0, 1.0);
			float p_bg = aa_mask(sd_rbox(uv, vec2(0.50, 0.745), vec2(0.40, 0.024), 0.01));
			c = mix(c, col_dim * 0.75, p_bg);
			if (abs(pwr2) > 0.02) {
				float hw = 0.195 * abs(pwr2);
				float cx2 = pwr2 >= 0.0 ? (0.50 + hw) : (0.50 - hw);
				c = mix(c, pwr2 >= 0.0 ? accent : col_green, aa_mask(sd_rbox(uv, vec2(cx2, 0.745), vec2(hw, 0.020), 0.008)));
			}

			// Bottom Battery bar + % (y = 0.87)
			c = mix(c, batt_col, icon_battery(uv, vec2(0.13, 0.87), vec2(0.045, 0.040)));
			float b_bg2 = aa_mask(sd_rbox(uv, vec2(0.43, 0.87), vec2(0.22, 0.032), 0.012));
			c = mix(c, col_dim * 0.8, b_bg2);
			if (batt > 0.01) {
				float bw2 = 0.212 * batt;
				c = mix(c, batt_col, aa_mask(sd_rbox(uv, vec2(0.218 + bw2, 0.87), vec2(bw2, 0.024), 0.008)));
			}
			c += draw_batt_pct(uv, vec2(0.885, 0.87), vec2(0.022, 0.018), 0.060, batt_col);
		} else {
			// === PRESET 3: COMPACT / MINIMAL POD ===
			float c_step = digits_b.x >= 3 ? 0.230 : 0.275;
			vec2 c_sc = digits_b.x >= 3 ? vec2(0.074, 0.062) : vec2(0.085, 0.070);
			c += draw_speed_number(uv, vec2(0.39, 0.42), c_sc, c_step, 0.05, col_white, col_ghost);
			c = mix(c, accent * 0.9, draw_unit_label(uv, vec2(0.39, 0.64), vec2(0.058, 0.048), mph));

			vec2 gd3 = draw_7seg(uv, vec2(0.83, 0.44), vec2(0.072, 0.060), digits_a.w, 0.04);
			c += accent * 1.15 * gd3.x + col_ghost * gd3.y;

			float e3 = is_ev ? batt : clamp(meters.w, 0.0, 1.0);
			vec3 ec3 = e3 < 0.16 ? col_red : (e3 < 0.35 ? col_amber : accent);
			c = mix(c, col_dim * 0.8, aa_mask(sd_rbox(uv, vec2(0.50, 0.84), vec2(0.40, 0.042), 0.015)));
			if (e3 > 0.01) {
				float fw3 = 0.39 * e3;
				c = mix(c, ec3, aa_mask(sd_rbox(uv, vec2(0.11 + fw3, 0.84), vec2(fw3, 0.032), 0.010)));
			}
		}

		// Subtle warning tint pulse if temp/oil critical
		if ((warn_temp || warn_oil) && blink > 0.5) {
			c = mix(c, col_red, border_m * 0.85);
		}
		c *= pb;
	}

	ALBEDO = c;
}
"""

static var _shader: Shader


static func parse(truck: String) -> Array:
	## Parses all `;rixof_dash_screen <material> [key=val ...]` directives from a `.truck` file.
	var out: Array = []
	for raw: String in truck.split("\n"):
		var s := raw.strip_edges()
		if not s.to_lower().begins_with(";rixof_dash_screen "):
			continue
		var tokens := s.substr(19).strip_edges().split(" ", false)
		if tokens.is_empty():
			continue
		var cfg := {
			"material": tokens[0].strip_edges(),
			"preset": 0,
			"preset_name": "scooter",
			"accent": Color("38d9ff"),
			"bg": Color(0.012, 0.016, 0.024),
			"max_speed": 0.0,
			"max_rpm": 0.0,
			"redline": 0.0,
			"units": "kmh",
			"uv": Vector4(0.0, 0.0, 1.0, 1.0),
			"has_uv": false,
			"rotate": 0,
			"flip_x": false,
			"flip_y": false,
		}
		for i in range(1, tokens.size()):
			var tok := tokens[i].strip_edges()
			var eq := tok.find("=")
			if eq <= 0:
				# Positional preset shorthand e.g. `;rixof_dash_screen imRenderDash scooter`
				var pl := tok.to_lower()
				if PRESETS.has(pl):
					cfg["preset"] = int(PRESETS[pl])
					cfg["preset_name"] = pl
				continue
			var k := tok.substr(0, eq).strip_edges().to_lower()
			var v := tok.substr(eq + 1).strip_edges()
			match k:
				"preset", "style", "mode":
					var vl := v.to_lower()
					if PRESETS.has(vl):
						cfg["preset"] = int(PRESETS[vl])
						cfg["preset_name"] = vl
				"accent", "color":
					if Color.html_is_valid(v):
						cfg["accent"] = Color(v)
				"bg", "background":
					if Color.html_is_valid(v):
						cfg["bg"] = Color(v)
				"max_speed", "vmax":
					if v.is_valid_float():
						cfg["max_speed"] = maxf(10.0, v.to_float())
				"max_rpm":
					if v.is_valid_float():
						cfg["max_rpm"] = maxf(1000.0, v.to_float())
				"redline":
					if v.is_valid_float():
						cfg["redline"] = maxf(1000.0, v.to_float())
				"units", "unit":
					cfg["units"] = "mph" if v.to_lower() == "mph" else "kmh"
				"rotate", "rot":
					if v.is_valid_int():
						var deg := posmod(v.to_int(), 360)
						cfg["rotate"] = (deg / 90) & 3
				"flip_x", "flipx":
					cfg["flip_x"] = (v.to_lower() in ["1", "true", "on", "yes"])
				"flip_y", "flipy":
					cfg["flip_y"] = (v.to_lower() in ["1", "true", "on", "yes"])
				"uv":
					var p := v.split(",", false)
					if p.size() == 4 and p[0].is_valid_float() and p[1].is_valid_float() and p[2].is_valid_float() and p[3].is_valid_float():
						var u0 := p[0].to_float()
						var v0 := p[1].to_float()
						var u1 := p[2].to_float()
						var v1 := p[3].to_float()
						if absf(u1 - u0) > 1e-4 and absf(v1 - v0) > 1e-4:
							cfg["uv"] = Vector4(minf(u0, u1), minf(v0, v1), absf(u1 - u0), absf(v1 - v0))
							cfg["has_uv"] = true
		out.append(cfg)
	return out


static func material(cfg: Dictionary) -> ShaderMaterial:
	if _shader == null:
		_shader = Shader.new()
		_shader.code = SHADER
	var m := ShaderMaterial.new()
	m.shader = _shader
	m.set_shader_parameter("preset", int(cfg.get("preset", 0)))
	m.set_shader_parameter("uv_rect", cfg.get("uv", Vector4(0.0, 0.0, 1.0, 1.0)))
	m.set_shader_parameter("xform", Vector4(
		float(int(cfg.get("rotate", 0)) & 3),
		1.0 if bool(cfg.get("flip_x", false)) else 0.0,
		1.0 if bool(cfg.get("flip_y", false)) else 0.0,
		1.0 if str(cfg.get("units", "kmh")) == "mph" else 0.0
	))
	m.set_shader_parameter("accent", cfg.get("accent", Color("38d9ff")))
	m.set_shader_parameter("bg_col", cfg.get("bg", Color(0.012, 0.016, 0.024)))
	m.set_shader_parameter("digits_a", Vector4i(0, 0, SEG_DIGITS[0], SEG_N))
	m.set_shader_parameter("digits_b", Vector4i(1, SEG_DIGITS[1], SEG_DIGITS[0], SEG_DIGITS[0]))
	m.set_shader_parameter("meters", Vector4(0.0, 1.0, 0.45, 1.0))
	m.set_shader_parameter("power_bright", 0.0)
	m.set_shader_parameter("lamps", 0)
	m.set_shader_parameter("mode_id", 0)
	m.set_shader_parameter("is_ev", false)
	m.set_meta("dash_screen", cfg.duplicate(true))
	m.set_meta("dash_screen_base", cfg.duplicate(true))
	m.set_meta("dash_screen_uv_fitted", bool(cfg.get("has_uv", false)))
	return m


## Cleans a user/save override dict (`preset`, `accent`, `units`). Returns {} when everything is stock.
static func clean_override(raw: Variant) -> Dictionary:
	if not (raw is Dictionary) or (raw as Dictionary).is_empty():
		return {}
	var d := raw as Dictionary
	var out := {}
	if d.has("preset"):
		var pv: Variant = d["preset"]
		if (pv is int or pv is float) and is_finite(float(pv)):
			var pi := int(pv)
			if pi >= 0 and pi <= 3:
				out["preset"] = pi
	if d.has("accent"):
		var ah := str(d["accent"]).strip_edges()
		if not ah.is_empty() and Color.html_is_valid(ah):
			out["accent"] = "#" + Color(ah).to_html(false).to_lower()
	if d.has("units"):
		var u := str(d["units"]).strip_edges().to_lower()
		if u in ["kmh", "mph"]:
			out["units"] = u
	return out


static func default_info(slot: Dictionary) -> Dictionary:
	var screens := of(slot)
	if screens.is_empty():
		return {"has_screen": false, "base_preset": 0, "base_accent": Color("38d9ff"), "base_units": "kmh"}
	var sm: ShaderMaterial = screens[0]
	var base: Dictionary = sm.get_meta("dash_screen_base", sm.get_meta("dash_screen", {}))
	return {
		"has_screen": true,
		"base_preset": int(base.get("preset", 0)),
		"base_accent": base.get("accent", Color("38d9ff")),
		"base_units": str(base.get("units", "kmh")),
	}


static func apply_override(slot: Dictionary, raw_override: Variant) -> void:
	var screens := of(slot)
	if screens.is_empty():
		return
	var ov := clean_override(raw_override)
	for sm: ShaderMaterial in screens:
		var base: Dictionary = sm.get_meta("dash_screen_base", sm.get_meta("dash_screen", {})).duplicate(true)
		if ov.has("preset"):
			base["preset"] = int(ov["preset"])
		if ov.has("accent"):
			base["accent"] = Color(str(ov["accent"]))
		if ov.has("units"):
			base["units"] = str(ov["units"])
		sm.set_meta("dash_screen", base)
		sm.set_shader_parameter("preset", int(base.get("preset", 0)))
		sm.set_shader_parameter("accent", base.get("accent", Color("38d9ff")))
		sm.set_shader_parameter("xform", Vector4(
			float(int(base.get("rotate", 0)) & 3),
			1.0 if bool(base.get("flip_x", false)) else 0.0,
			1.0 if bool(base.get("flip_y", false)) else 0.0,
			1.0 if str(base.get("units", "kmh")) == "mph" else 0.0
		))
	if slot.has("dash_screen_states"):
		(slot["dash_screen_states"] as Dictionary).clear()


static func fit_uv_from_rormesh_bytes(mat: Material, data: PackedByteArray, target_mat_name: String) -> bool:
	## Auto-fits `uv_rect` from a `.rormesh` binary buffer for `target_mat_name` when `uv=` was not authored.
	if not (mat is ShaderMaterial) or not mat.has_meta("dash_screen"):
		return false
	if bool(mat.get_meta("dash_screen_uv_fitted", false)):
		return true
	if data.size() < 12 or data.slice(0, 4).get_string_from_ascii() != "RORM":
		return false
	var ver := data.decode_u32(4)
	var sc := data.decode_u32(8) if ver == 3 else ver
	var off := 12 if ver == 3 else 8
	var want := target_mat_name.to_lower()
	var min_u := 1e9
	var min_v := 1e9
	var max_u := -1e9
	var max_v := -1e9
	var found := false
	for _s in range(sc):
		if off + 4 > data.size():
			break
		var ml := data.decode_u32(off)
		off += 4
		if off + ml + 8 > data.size():
			break
		var mname := data.slice(off, off + ml).get_string_from_utf8()
		off += ml
		var vc := data.decode_u32(off)
		var ic := data.decode_u32(off + 4)
		off += 8
		var vbytes := vc * 32
		var ibytes := ic * 4
		if off + vbytes + ibytes > data.size():
			break
		if mname.to_lower() == want and vc > 0:
			for i in range(vc):
				var u := data.decode_float(off + i * 32 + 24)
				var v := data.decode_float(off + i * 32 + 28)
				if is_finite(u) and is_finite(v):
					min_u = minf(min_u, u)
					min_v = minf(min_v, v)
					max_u = maxf(max_u, u)
					max_v = maxf(max_v, v)
					found = true
		off += vbytes + ibytes
	if found and (max_u - min_u) > 1e-4 and (max_v - min_v) > 1e-4:
		(mat as ShaderMaterial).set_shader_parameter("uv_rect", Vector4(min_u, min_v, max_u - min_u, max_v - min_v))
		mat.set_meta("dash_screen_uv_fitted", true)
		return true
	return false


static func fit_uv_from_array_mesh(mat: Material, mesh: Mesh, surf_idx: int) -> bool:
	if not (mat is ShaderMaterial) or not mat.has_meta("dash_screen"):
		return false
	if bool(mat.get_meta("dash_screen_uv_fitted", false)) or mesh == null:
		return true
	if surf_idx < 0 or surf_idx >= mesh.get_surface_count():
		return false
	var arrs := mesh.surface_get_arrays(surf_idx)
	if arrs.size() <= Mesh.ARRAY_TEX_UV or not (arrs[Mesh.ARRAY_TEX_UV] is PackedVector2Array):
		return false
	var uvs: PackedVector2Array = arrs[Mesh.ARRAY_TEX_UV]
	if uvs.is_empty():
		return false
	var min_uv := Vector2(1e9, 1e9)
	var max_uv := Vector2(-1e9, -1e9)
	for uv in uvs:
		if is_finite(uv.x) and is_finite(uv.y):
			min_uv = min_uv.min(uv)
			max_uv = max_uv.max(uv)
	var span := max_uv - min_uv
	if span.x > 1e-4 and span.y > 1e-4:
		(mat as ShaderMaterial).set_shader_parameter("uv_rect", Vector4(min_uv.x, min_uv.y, span.x, span.y))
		mat.set_meta("dash_screen_uv_fitted", true)
		return true
	return false


static func of(slot: Dictionary) -> Array:
	if not slot.has("dash_screens"):
		var found: Array = []
		var seen := {}
		for list_name: String in ["flex_instances", "prop_instances"]:
			for mi: Variant in slot.get(list_name, []):
				if not is_instance_valid(mi) or not (mi is MeshInstance3D):
					continue
				var m3 := mi as MeshInstance3D
				if m3.material_override != null and m3.material_override.has_meta("dash_screen"):
					var id := m3.material_override.get_instance_id()
					if not seen.has(id):
						seen[id] = true
						found.append(m3.material_override)
				if m3.mesh != null:
					for si in range(m3.mesh.get_surface_count()):
						var sm := m3.get_surface_override_material(si)
						if sm != null and sm.has_meta("dash_screen"):
							var sid := sm.get_instance_id()
							if not seen.has(sid):
								seen[sid] = true
								found.append(sm)
		slot["dash_screens"] = found
	return slot["dash_screens"]


static func _gear_mask(gear_str: String, park_on: bool, speed_kmh: float) -> int:
	if park_on and speed_kmh < 1.0:
		return SEG_P
	var g := gear_str.strip_edges().to_upper()
	if g == "R" or g.begins_with("-"):
		return SEG_R
	if g == "N" or g == "0" or g.is_empty():
		return SEG_N
	if g == "D":
		return SEG_D
	if g == "P":
		return SEG_P
	var tail := g.right(1)
	if tail.is_valid_int():
		return SEG_DIGITS[clampi(tail.to_int(), 0, 9)]
	return SEG_DASH


static func _encode_speed(spd: int) -> Array:
	var s := clampi(spd, 0, 999)
	if s >= 100:
		return [SEG_DIGITS[s / 100], SEG_DIGITS[(s / 10) % 10], SEG_DIGITS[s % 10], 3]
	if s >= 10:
		return [0, SEG_DIGITS[s / 10], SEG_DIGITS[s % 10], 2]
	return [0, 0, SEG_DIGITS[s], 1]


static func _encode_pct(pct: int) -> Array:
	var p := clampi(pct, 0, 100)
	if p >= 100:
		return [SEG_DIGITS[1], SEG_DIGITS[0], SEG_DIGITS[0]]
	if p >= 10:
		return [0, SEG_DIGITS[p / 10], SEG_DIGITS[p % 10]]
	return [0, 0, SEG_DIGITS[p]]


static func tick(main: Node, _delta: float) -> void:
	var sim: Object = main.sim_node
	if sim == null:
		return
	var active: int = sim.get_active_vehicle_index()
	for i in range(main.vehicle_slots.size()):
		var slot: Dictionary = main.vehicle_slots[i]
		var screens := of(slot)
		if screens.is_empty():
			continue
		var lst: Dictionary = sim.get_light_state_for(i) if sim.has_method("get_light_state_for") else {}
		var dash_mask: int = sim.get_dash_lamps_for(i) if sim.has_method("get_dash_lamps_for") else 0
		var v_scale: float = clampf(float(lst.get("battery_voltage_scale", 1.0)), 0.0, 1.0)
		var has_elec := v_scale > 0.05
		var is_active := (i == active)
		var has_contact: bool = sim.has_ignition_contact() if is_active else false
		var powered := is_active and has_contact and has_elec

		var spd_kmh := absf(float(sim.get_speed_kmh())) if is_active else 0.0
		var rpm := float(sim.get_engine_rpm()) if is_active else 0.0
		var redline := maxf(1000.0, float(sim.get_engine_redline_rpm())) if is_active else 6000.0
		var gear_s := str(sim.get_gear_string()) if is_active else "N"
		var park_on := bool(sim.is_parking_brake_on()) if is_active else false

		var batt := 1.0
		var temp_c := 82.0
		var fuel := 1.0
		var oil_low := false
		var batt_dead := false
		var throttle_in := 0.0
		var brake_in := 0.0
		var ev_unlocked := false
		var batt_temp_c := 22.0
		var batt_cutoff := false
		var has_ice := true
		if is_active and sim.has_method("get_telemetry_dict"):
			var t: Dictionary = sim.get_telemetry_dict()
			batt_dead = bool(t.get("battery_dead", false))
			batt = 0.0 if batt_dead else clampf(float(t.get("battery_charge", 1.0)), 0.0, 1.0)
			batt_temp_c = float(t.get("battery_temp_c", 22.0))
			batt_cutoff = bool(t.get("battery_thermal_cutoff", false))
			temp_c = float(t.get("engine_temp_c", 82.0))
			fuel = clampf(float(t.get("fuel_level", 1.0)), 0.0, 1.0)
			oil_low = bool(t.get("oil_pressure_low", false))
			throttle_in = clampf(float(t.get("throttle", 0.0)), 0.0, 1.0)
			brake_in = clampf(float(t.get("brake", 0.0)), 0.0, 1.0)
			has_ice = bool(t.get("has_ice_engine", true))
		var is_ev: bool = (not has_ice) and bool(sim.has_engine()) if is_active else false
		if is_active and is_ev and sim.has_method("get_vehicle_tuning"):
			var vt: Dictionary = sim.get_vehicle_tuning()
			var h_dict: Variant = vt.get("handling", {})
			if h_dict is Dictionary:
				ev_unlocked = bool((h_dict as Dictionary).get("ev_unlock", false))
		if batt_dead:
			powered = false

		var lamps_bits := 0
		if (dash_mask & 1) != 0: lamps_bits |= LAMP_LEFT
		if (dash_mask & 2) != 0: lamps_bits |= LAMP_RIGHT
		if (dash_mask & 4) != 0 or int(lst.get("headlight_mode", 0)) >= 1: lamps_bits |= LAMP_LOW
		if (dash_mask & 8) != 0 or int(lst.get("headlight_mode", 0)) >= 2: lamps_bits |= LAMP_HIGH
		if (dash_mask & 16) != 0 or bool(lst.get("fog_on", false)): lamps_bits |= LAMP_FOG
		if park_on: lamps_bits |= LAMP_PARK
		if brake_in > 0.08 or bool(lst.get("brake_on", false)): lamps_bits |= LAMP_BRAKE
		if batt_dead or batt < 0.16 or batt_cutoff: lamps_bits |= LAMP_WARN_BATT
		if (not is_ev) and temp_c >= 112.0: lamps_bits |= LAMP_WARN_TEMP
		if is_ev and batt_temp_c >= 72.0: lamps_bits |= LAMP_WARN_TEMP
		if (not is_ev) and oil_low: lamps_bits |= LAMP_WARN_OIL

		var mode_id := 0
		if park_on and spd_kmh < 1.0:
			mode_id = 3
		elif gear_s.strip_edges().to_upper() == "R" or (is_active and int(sim.get_current_gear()) < 0):
			mode_id = 2
		elif gear_s.strip_edges().to_upper() == "N" and not is_ev:
			mode_id = 4
		elif ev_unlocked or (is_ev and spd_kmh > 44.0):
			mode_id = 1

		var states: Dictionary = slot.get_or_add("dash_screen_states", {})
		for sm: ShaderMaterial in screens:
			var cfg: Dictionary = sm.get_meta("dash_screen", {})
			var is_mph := str(cfg.get("units", "kmh")) == "mph"
			var disp_spd := roundi(spd_kmh * (0.621371 if is_mph else 1.0))
			var sp_enc := _encode_speed(disp_spd)
			var pct_enc := _encode_pct(roundi(batt * 100.0))
			var g_mask := _gear_mask(gear_s, park_on, spd_kmh)

			var preset_id := int(cfg.get("preset", 0))
			var cfg_redline := float(cfg.get("redline", 0.0))
			var cfg_max_rpm := float(cfg.get("max_rpm", 0.0))
			var eff_redline := cfg_redline if cfg_redline > 0.0 else redline
			var eff_max_rpm := cfg_max_rpm if cfg_max_rpm > 0.0 else maxf(eff_redline * 1.12, 3000.0)
			var meter_x := 0.0
			var shift_now := false
			if preset_id == 0 or preset_id == 2 or is_ev:
				if brake_in > 0.10 and spd_kmh > 2.0:
					meter_x = -clampf(brake_in * 0.85, 0.0, 1.0)
				else:
					var vmax := float(cfg.get("max_speed", 0.0))
					if vmax <= 0.0:
						vmax = 78.0 if ev_unlocked else 45.0
					meter_x = clampf(maxf(throttle_in * 0.92, spd_kmh / maxf(vmax, 15.0) * 0.85), 0.0, 1.0)
			else:
				meter_x = clampf(rpm / maxf(eff_max_rpm, 1000.0), 0.0, 1.0)
				shift_now = powered and (rpm >= eff_redline * 0.96)

			var eff_lamps := lamps_bits | (LAMP_SHIFT if shift_now else 0)
			var pwr_bright := clampf(0.45 + 0.55 * v_scale, 0.0, 1.0) if powered else 0.0
			var temp_f := clampf((batt_temp_c - 22.0) / 76.0, 0.0, 1.0) if is_ev else clampf((temp_c - 45.0) / 85.0, 0.0, 1.0)

			var key := [
				disp_spd, g_mask, roundi(batt * 100.0), roundi(meter_x * 24.0),
				roundi(temp_f * 20.0), roundi(fuel * 50.0), eff_lamps, mode_id,
				roundi(pwr_bright * 20.0), is_ev
			]
			var mid := sm.get_instance_id()
			if states.get(mid) == key:
				continue
			states[mid] = key
			sm.set_shader_parameter("digits_a", Vector4i(sp_enc[0], sp_enc[1], sp_enc[2], g_mask))
			sm.set_shader_parameter("digits_b", Vector4i(sp_enc[3], pct_enc[0], pct_enc[1], pct_enc[2]))
			sm.set_shader_parameter("meters", Vector4(meter_x, batt, temp_f, fuel))
			sm.set_shader_parameter("power_bright", pwr_bright)
			sm.set_shader_parameter("lamps", eff_lamps)
			sm.set_shader_parameter("mode_id", mode_id)
			sm.set_shader_parameter("is_ev", is_ev)


static func show_replay(main: Node, frame: Dictionary) -> void:
	for i in range(main.vehicle_slots.size()):
		var slot: Dictionary = main.vehicle_slots[i]
		var screens := of(slot)
		if screens.is_empty():
			continue
		var mine := (i == int(frame.get("focus", -1)))
		var powered := mine and bool(frame.get("has_contact", false))
		var spd_kmh := absf(float(frame.get("speed", 0.0))) if mine else 0.0
		var rpm := float(frame.get("rpm", 0.0)) if mine else 0.0
		var gear := int(frame.get("gear", 0)) if mine else 0
		var park_on := bool(frame.get("handbrake", false)) if mine else false
		var gear_s := "R" if gear < 0 else ("N" if gear == 0 else str(gear))
		var lamps_d: Dictionary = frame.get("lamps", {}) if frame.get("lamps") is Dictionary else {}
		var lamps_bits := 0
		if park_on: lamps_bits |= LAMP_PARK
		if int(lamps_d.get("headlight_mode", 0)) >= 1: lamps_bits |= LAMP_LOW
		if int(lamps_d.get("headlight_mode", 0)) >= 2: lamps_bits |= LAMP_HIGH
		if bool(lamps_d.get("brake_on", false)): lamps_bits |= LAMP_BRAKE
		var states: Dictionary = slot.get_or_add("dash_screen_states", {})
		for sm: ShaderMaterial in screens:
			var cfg: Dictionary = sm.get_meta("dash_screen", {})
			var is_mph := str(cfg.get("units", "kmh")) == "mph"
			var disp_spd := roundi(spd_kmh * (0.621371 if is_mph else 1.0))
			var sp_enc := _encode_speed(disp_spd)
			var pct_enc := _encode_pct(100)
			var g_mask := _gear_mask(gear_s, park_on, spd_kmh)
			var vmax := float(cfg.get("max_speed", 45.0))
			var meter_x := clampf(spd_kmh / maxf(vmax, 15.0), 0.0, 1.0) if int(cfg.get("preset", 0)) == 0 else clampf(rpm / 7000.0, 0.0, 1.0)
			var mode_id := 3 if (park_on and spd_kmh < 1.0) else (2 if gear < 0 else (4 if gear == 0 else 0))
			var pwr_b := 1.0 if powered else 0.0
			var key := ["R", disp_spd, g_mask, roundi(meter_x * 24.0), lamps_bits, mode_id, pwr_b]
			var mid := sm.get_instance_id()
			if states.get(mid) == key:
				continue
			states[mid] = key
			sm.set_shader_parameter("digits_a", Vector4i(sp_enc[0], sp_enc[1], sp_enc[2], g_mask))
			sm.set_shader_parameter("digits_b", Vector4i(sp_enc[3], pct_enc[0], pct_enc[1], pct_enc[2]))
			sm.set_shader_parameter("meters", Vector4(meter_x, 1.0, 0.45, 1.0))
			sm.set_shader_parameter("power_bright", pwr_b)
			sm.set_shader_parameter("lamps", lamps_bits)
			sm.set_shader_parameter("mode_id", mode_id)
