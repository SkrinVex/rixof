class_name GaugePanel
extends RefCounted
## Instrument panel of a car: `;rixof_gauge_panel <material>: lamp, lamp ...` in the .truck file, made by
## tools/vehicles/gauge_panel.py. One texture and one draw call: the upper half is the face, below it are 16 lamps
## (8 x 2 cells), the characters of the displays and a black row where the displays take their places from.

## The order of the bits of get_dash_lamps_for().
const LAMPS := ["left", "right", "low", "high", "fog", "parking", "abs", "abs_works", "tc", "tc_works", "engine", "oil", "battery", "temp", "fuel", "door", "4wd", "4lo"]
const GLYPHS := "0123456789.PRND-"
const CHECK := 1.6          # seconds all warning lamps stay lit after the ignition is switched on

const SHADER := """
shader_type spatial;
render_mode cull_disabled, shadows_disabled;
uniform sampler2D tex : source_color, filter_linear_mipmap_anisotropic;
uniform int lit = 0;
uniform float glow = 0.0;
uniform float batt_charge = 1.0;
uniform float batt_power = 1.0;
uniform int chars[8];

float sd_rect(vec2 p, vec2 lo, vec2 hi) {
	return step(lo.x, p.x) * step(p.x, hi.x) * step(lo.y, p.y) * step(p.y, hi.y);
}

void fragment() {
	vec3 c = vec3(0.0);
	float light = glow;
	vec2 dx = dFdx(UV);
	vec2 dy = dFdy(UV);
	if (UV.y < 0.5) {
		c = texture(tex, UV).rgb;
		ALBEDO = c;
		// Live segmented automotive battery charge bar in the open bottom-center LCD bay (zero extra draw calls)
		if (UV.x >= 0.416 && UV.x <= 0.584 && UV.y >= 0.356 && UV.y <= 0.396) {
			float outer_b = sd_rect(UV, vec2(0.418, 0.358), vec2(0.582, 0.394));
			float inner_b = sd_rect(UV, vec2(0.421, 0.361), vec2(0.579, 0.391));
			if (outer_b > 0.5) {
				ALBEDO = vec3(0.008, 0.010, 0.014);
				c = ALBEDO;
				light = 0.0;
				if (outer_b - inner_b > 0.5 && batt_power > 0.02) {
					c = vec3(0.24, 0.28, 0.34);
					light = 0.42 * batt_power;
				}
				// Crisp automotive battery icon on left [0.426..0.448]
				vec2 bp = (UV - vec2(0.437, 0.377)) / vec2(0.0105, 0.0110);
				float body_out = sd_rect(bp, vec2(-1.0, -0.72), vec2(1.0, 0.86));
				float body_in = sd_rect(bp, vec2(-0.72, -0.42), vec2(0.72, 0.56));
				float posts = max(sd_rect(bp, vec2(-0.72, -1.06), vec2(-0.28, -0.70)), sd_rect(bp, vec2(0.28, -1.06), vec2(0.72, -0.70)));
				float plus_h = sd_rect(bp, vec2(0.08, -0.04), vec2(0.56, 0.20));
				float plus_v = sd_rect(bp, vec2(0.22, -0.28), vec2(0.42, 0.44));
				float minus_h = sd_rect(bp, vec2(-0.56, -0.04), vec2(-0.10, 0.20));
				float icon_m = max(max(body_out - body_in, posts), max(max(plus_h, plus_v), minus_h));
				vec3 batt_col = batt_charge < 0.16 ? vec3(1.0, 0.22, 0.16) : (batt_charge < 0.36 ? vec3(1.0, 0.68, 0.16) : vec3(0.88, 0.94, 1.0));
				if (icon_m > 0.5 && batt_power > 0.02) {
					c = batt_col;
					light = 1.55 * batt_power;
				}
				// 8 crisp segmented charge bars [0.456..0.574]
				if (UV.x >= 0.456 && UV.x <= 0.574 && UV.y >= 0.366 && UV.y <= 0.386) {
					float u_norm = (UV.x - 0.456) / (0.574 - 0.456);
					float seg_f = u_norm * 8.0;
					int seg_i = int(floor(seg_f));
					float seg_frac = fract(seg_f);
					if (seg_frac > 0.14 && seg_frac < 0.86 && seg_i >= 0 && seg_i < 8) {
						float thresh = (float(seg_i) + 0.5) / 8.0;
						bool filled = (batt_charge > 0.01) && (batt_charge >= thresh - 0.05);
						if (filled && batt_power > 0.02) {
							c = batt_col;
							light = 1.65 * batt_power;
						} else if (batt_power > 0.02) {
							c = vec3(0.16, 0.20, 0.26);
							light = 0.38 * batt_power;
						}
					}
				}
			}
		}
	} else if (UV.y < 0.75) {
		int cell = int(UV.x * 8.0) + 8 * int((UV.y - 0.5) * 8.0);
		c = textureGrad(tex, UV, dx, dy).rgb;
		light = ((lit >> cell) & 1) == 1 ? 1.5 : 0.0;
		ALBEDO = c * 0.05 + vec3(0.003);
	} else {
		int ch = chars[clamp(int(UV.x * 8.0), 0, 7)];
		if (ch >= 0) {
			float across = fract(UV.x * 8.0);
			vec2 at = vec2((float(ch) + across) / 16.0, 0.75 + clamp(UV.y - 0.875, 0.0, 0.124));
			c = textureGrad(tex, at, dx * vec2(0.25, 0.5), dy * vec2(0.25, 0.5)).rgb;
			light = across > 0.1 && across < 0.9 ? 1.2 : 0.0;      // nothing of the character next to it
		}
		ALBEDO = vec3(0.004);
	}
	EMISSION = c * light;
	ROUGHNESS = 0.55;
	SPECULAR = 0.25;
}
"""

static var _shader: Shader


static func parse(truck: String) -> Dictionary:
	var at := truck.find(";rixof_gauge_panel ")
	if at < 0:
		return {}
	var line := truck.substr(at + 19, truck.find("\n", at) - at - 19)
	var lamps := []
	for word in line.get_slice(":", 1).split(",", false):
		lamps.append(word.strip_edges().to_lower())
	return {"material": line.get_slice(":", 0).strip_edges(), "lamps": lamps}


static func material(tex: Texture2D, lamps: Array) -> ShaderMaterial:
	if _shader == null:
		_shader = Shader.new()
		_shader.code = SHADER
	var m := ShaderMaterial.new()
	m.shader = _shader
	m.set_shader_parameter("tex", tex)
	m.set_shader_parameter("chars", PackedInt32Array([-1, -1, -1, -1, -1, -1, -1, -1]))
	m.set_meta("gauge_panel", lamps)
	return m


static func of(slot: Dictionary) -> ShaderMaterial:
	if not slot.has("gauge_panel"):
		slot["gauge_panel"] = null
		for list: String in ["prop_instances", "flex_instances"]:
			for mi: Variant in slot.get(list, []):
				if is_instance_valid(mi) and mi is MeshInstance3D and mi.material_override != null and mi.material_override.has_meta("gauge_panel"):
					slot["gauge_panel"] = mi.material_override
	return slot["gauge_panel"]


## Bits of `mask` in the order this panel has its lamps in.
static func cells(lamps: Array, mask: int, flash: bool) -> int:
	var out := 0
	for i in lamps.size():
		var name := str(lamps[i])
		var bit := LAMPS.find(name)
		var on := bit >= 0 and (mask >> bit) & 1 == 1
		if name in ["abs", "tc"] and not on:
			on = flash and (mask >> (bit + 1)) & 1 == 1
		if on:
			out |= 1 << i
	return out


static func tick(main: Node, delta: float) -> void:
	var sim: Object = main.sim_node
	var active: int = sim.get_active_vehicle_index()
	for i in main.vehicle_slots.size():
		var slot: Dictionary = main.vehicle_slots[i]
		var m := of(slot)
		if m == null:
			continue
		var mask: int = sim.get_dash_lamps_for(i)
		var lst: Dictionary = sim.get_light_state_for(i) if sim.has_method("get_light_state_for") else {}
		var v_scale: float = clampf(float(lst.get("battery_voltage_scale", 1.0)), 0.0, 1.0)
		var has_elec: bool = v_scale > 0.05
		var power: bool = i == active and sim.has_ignition_contact() and has_elec
		var state: Dictionary = slot.get_or_add("gauge_state", {"check": 0.0, "power": power, "trip": 0.0, "shown": []})
		if power and not state.power:
			state.check = CHECK
		state.power = power
		state.check = maxf(0.0, float(state.check) - delta)
		var chars := PackedInt32Array([-1, -1, -1, -1, -1, -1, -1, -1])
		if i == active and not sim.is_paused():
			state.trip = float(state.trip) + absf(sim.get_speed_kmh()) * delta / 3600.0
		var batt_chg := 1.0
		if i == active and sim.has_method("get_telemetry_dict"):
			var t: Dictionary = sim.get_telemetry_dict()
			batt_chg = 0.0 if bool(t.get("battery_dead", false)) else clampf(float(t.get("battery_charge", 1.0)), 0.0, 1.0)
		if power:
			var gear := "P" if sim.is_parking_brake_on() and absf(sim.get_speed_kmh()) < 1.0 else str(sim.get_gear_string()).strip_edges().right(1).to_upper()
			chars[0] = GLYPHS.find(gear) if gear != "" else -1
			var trip := "%6.1f" % fmod(float(state.trip), 1000.0)
			for k in 6:
				chars[1 + k] = GLYPHS.find(trip[k])
		_draw(m, state, mask, power, chars, state.check > 0.0, batt_chg, v_scale if power else 0.0)


static func _draw(m: ShaderMaterial, state: Dictionary, mask: int, power: bool, chars: PackedInt32Array, check: bool, batt_chg: float = 1.0, batt_pwr: float = 1.0) -> void:
	var lamps: Array = m.get_meta("gauge_panel")
	var lit := cells(lamps, mask, Time.get_ticks_msec() % 240 < 120)
	if check:
		for k in lamps.size():
			if str(lamps[k]) in ["abs", "tc", "engine", "oil", "battery", "temp", "fuel"]:
				lit |= 1 << k
	var glow := 0.0
	if power or mask != 0:
		glow = (0.85 if mask & (4 | 8) else 0.22) * maxf(0.25, batt_pwr)
	var bq := roundi(batt_chg * 100.0)
	var bp := roundi(batt_pwr * 20.0)
	var shown := [lit, glow, chars, bq, bp]
	if shown != state.shown:
		state.shown = shown
		m.set_shader_parameter("lit", lit)
		m.set_shader_parameter("glow", glow)
		m.set_shader_parameter("chars", chars)
		m.set_shader_parameter("batt_charge", batt_chg)
		m.set_shader_parameter("batt_power", batt_pwr)


## The panels at a moment of the replay.
static func show_replay(main: Node, frame: Dictionary) -> void:
	for i in main.vehicle_slots.size():
		var slot: Dictionary = main.vehicle_slots[i]
		var m := of(slot)
		if m == null:
			continue
		var state: Dictionary = slot.get_or_add("gauge_state", {"check": 0.0, "power": false, "trip": 0.0, "shown": []})
		var mine: bool = i == int(frame.get("focus", -1))
		var power: bool = mine and bool(frame.get("has_contact", false))
		var chars := PackedInt32Array([-1, -1, -1, -1, -1, -1, -1, -1])
		if power:
			var gear := int(frame.get("gear", 0))
			var ch := "P" if frame.get("handbrake", false) and float(frame.get("speed", 0.0)) < 1.0 else "R" if gear < 0 else "N" if gear == 0 else str(gear)
			chars[0] = GLYPHS.find(ch)
			var trip := "%6.1f" % fmod(float(state.trip), 1000.0)
			for k in 6:
				chars[1 + k] = GLYPHS.find(trip[k])
		_draw(m, state, main.sim_node.get_dash_lamps_for(i), power, chars, false)
