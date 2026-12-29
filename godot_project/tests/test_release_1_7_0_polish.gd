extends SceneTree

var _passed: int = 0
var _failed: int = 0

func _check(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
		print("  [PASS] ", msg)
	else:
		_failed += 1
		push_error("  [FAIL] " + msg)
		print("  [FAIL] ", msg)

const TINY_HELPER := """TinyHelper
globals
100, 10, default
nodes
0, 0, 0, 0
1, 1, 0, 0
2, 0, 0, 1
3, 0, 1, 0
beams
0, 1
0, 2
0, 3
1, 2
1, 3
2, 3
cameras
0, 1, 2
end
"""

const HIGH_ONLY_MOD := """HighOnlyMod
globals
400, 20, default
engine
800, 4500, 200, 3.0, 4.0, 2.0, -1
nodes
0, -1.0, 0.5, 0.0
1, 1.0, 0.5, 0.0
2, -1.0, 0.5, 0.5
3, 0.0, 1.2, 0.0
beams
0, 1
0, 2
0, 3
1, 2
1, 3
2, 3
cameras
0, 1, 2
flares2
0, 1, 2, 0.0, 0.0, 0.1, h, -1, 0, 0.1, tracks/flare
end
"""

func _init() -> void:
	var sim = ClassDB.instantiate("RoRSimulationNode")
	var base := "/home/komari/projects/rixof/rigs-of-rods/godot_project/assets"

	print("=== 1. Headlights: Single-Mode & Roof-Split Fix ===")
	# 1a. Impulse 12E: low beam (mode 1) MUST emit road light immediately + mode 2 emits 2 beams
	var imp_txt := FileAccess.get_file_as_string(base + "/official/vehicles/impulse12e/impulse0.truck")
	_check(sim.load_vehicle_from_text(imp_txt, "impulse0.truck", Vector3(0, 1.0, 0)), "Load Impulse 12E")
	sim.step_simulation(0.05)
	var imp_lst: Dictionary = sim.get_light_state_for(0)
	_check(int(imp_lst.get("headlight_modes", 0)) == 2, "Impulse 12E has 2 headlight modes (imHead + imHi)")
	sim.cycle_headlight_mode()
	_check(sim.get_headlight_mode() == 1, "Impulse 12E 1st press -> mode 1")
	var imp_b1: int = (sim.get_headlight_beams_for(0).get("transforms", []) as Array).size()
	_check(imp_b1 >= 1, "Impulse 12E mode 1 emits road SpotLight3D (count=%d)" % imp_b1)
	sim.cycle_headlight_mode()
	_check(sim.get_headlight_mode() == 2, "Impulse 12E 2nd press -> mode 2")
	var imp_b2: int = (sim.get_headlight_beams_for(0).get("transforms", []) as Array).size()
	_check(imp_b2 >= 1, "Impulse 12E mode 2 emits road SpotLight3D (count=%d)" % imp_b2)
	sim.cycle_headlight_mode()
	_check(sim.get_headlight_mode() == 0, "Impulse 12E 3rd press -> OFF")

	# 1b. Vega 350: single front headlamp -> 1 mode (OFF <-> ON directly, emits road light on 1st press)
	var vega_txt := FileAccess.get_file_as_string(base + "/official/vehicles/vega350/vega350.truck")
	_check(sim.load_vehicle_from_text(vega_txt, "vega350.truck", Vector3(0, 1.0, 0)), "Load Vega 350")
	sim.step_simulation(0.05)
	var vega_lst: Dictionary = sim.get_light_state_for(0)
	_check(int(vega_lst.get("headlight_modes", 0)) == 1, "Vega 350 auto-detected as single-mode headlight (modes=1)")
	sim.cycle_headlight_mode()
	_check(sim.get_headlight_mode() == 1, "Vega 350 1st press -> ON (mode 1)")
	var vega_b1: int = (sim.get_headlight_beams_for(0).get("transforms", []) as Array).size()
	_check(vega_b1 >= 1, "Vega 350 mode 1 emits road SpotLight3D (count=%d)" % vega_b1)
	sim.cycle_headlight_mode()
	_check(sim.get_headlight_mode() == 0, "Vega 350 2nd press -> OFF directly (no empty high-beam step)")

	# 1c. Synthetic 'h'-only mod -> 1 mode (OFF <-> ON directly, 'h' flare lights on mode 1!)
	_check(sim.load_vehicle_from_text(HIGH_ONLY_MOD, "high_only.truck", Vector3(0, 1.0, 0)), "Load synthetic h-only mod")
	sim.step_simulation(0.05)
	_check(int(sim.get_light_state_for(0).get("headlight_modes", 0)) == 1, "h-only mod auto-detected as single-mode (modes=1)")
	sim.cycle_headlight_mode()
	_check(sim.get_headlight_mode() == 1, "h-only mod 1st press -> ON (mode 1)")
	var hmod_b1: int = (sim.get_headlight_beams_for(0).get("transforms", []) as Array).size()
	_check(hmod_b1 >= 1, "h-only mod mode 1 immediately emits road SpotLight3D (count=%d)" % hmod_b1)
	sim.cycle_headlight_mode()
	_check(sim.get_headlight_mode() == 0, "h-only mod 2nd press -> OFF directly")

	print("=== 2. Electrical System: EV Load + Radio Battery Drain + Dead Battery Cut ===")
	# 2a. EV drain comparison (idle vs headlights + radio + unlocked controller throttle)
	_check(sim.load_vehicle_from_text(imp_txt, "impulse0.truck", Vector3(0, 1.0, 0)), "Reload Impulse 12E for EV drain test")
	sim.step_simulation(0.1)
	var soc0: float = float(sim.get_telemetry_dict().get("battery_charge", 1.0))
	for _i in range(60):
		sim.step_simulation(0.05)
	var soc_idle: float = float(sim.get_telemetry_dict().get("battery_charge", 1.0))
	var drain_idle: float = soc0 - soc_idle

	sim.load_vehicle_from_text(imp_txt, "impulse0.truck", Vector3(0, 1.0, 0))
	sim.step_simulation(0.1)
	var soc1: float = float(sim.get_telemetry_dict().get("battery_charge", 1.0))
	sim.set_headlight_mode_for(0, 2)
	sim.set_radio_load_for(0, true)
	if sim.has_method("set_handling_tuning"):
		sim.set_handling_tuning({"ev_unlock": true})
	sim.set_throttle(1.0)
	for _i in range(60):
		sim.step_simulation(0.05)
	var soc_heavy: float = float(sim.get_telemetry_dict().get("battery_charge", 1.0))
	var drain_heavy: float = soc1 - soc_heavy
	_check(drain_heavy > drain_idle * 3.0, "EV battery drain increases significantly with lights+radio+unlocked throttle (idle=%.5f, heavy=%.5f)" % [drain_idle, drain_heavy])

	# 2b. ICE radio drain when engine off + dead battery cuts light/radio power
	var s86_txt := FileAccess.get_file_as_string(base + "/vehicles/kurogane_s86/kurogane_s86_gt.truck")
	_check(sim.load_vehicle_from_text(s86_txt, "kurogane_s86_gt.truck", Vector3(0, 1.0, 0)), "Load Kurogane S86 for ICE radio drain test")
	sim.step_simulation(0.05)
	sim.stop_engine_keep_power()
	sim.set_ignition_contact(true)
	sim.step_simulation(0.05)
	var ice_soc0: float = float(sim.get_telemetry_dict().get("battery_charge", 1.0))
	sim.set_radio_load_for(0, false)
	for _i in range(40):
		sim.step_simulation(0.05)
	var ice_soc_quiet: float = float(sim.get_telemetry_dict().get("battery_charge", 1.0))
	var ice_drain_quiet: float = ice_soc0 - ice_soc_quiet

	var ice_soc1: float = ice_soc_quiet
	sim.set_radio_load_for(0, true)
	for _i in range(40):
		sim.step_simulation(0.05)
	var ice_soc_radio: float = float(sim.get_telemetry_dict().get("battery_charge", 1.0))
	var ice_drain_radio: float = ice_soc1 - ice_soc_radio
	_check(ice_drain_radio > ice_drain_quiet * 2.5, "ICE radio playing with engine off drains battery faster (quiet=%.5f, radio=%.5f)" % [ice_drain_quiet, ice_drain_radio])

	# Trigger battery_dead fault -> has_light_power must be false when engine is off!
	sim.trigger_vehicle_fault("battery_dead")
	sim.step_simulation(0.05)
	var dead_td: Dictionary = sim.get_telemetry_dict()
	_check(bool(dead_td.get("battery_dead", false)), "battery_dead fault active")
	_check(not bool(dead_td.get("has_light_power", true)), "has_light_power is false when battery dead and engine off")
	_check(not bool(sim.get_light_state_for(0).get("has_power", true)), "light_state.has_power is false when battery dead and engine off")

	print("=== 3. Diesel Runaway Emergency Air-Intake Shutoff ===")
	var mtz_txt := FileAccess.get_file_as_string(base + "/official/vehicles/kolos80/mtz80.truck")
	_check(sim.load_vehicle_from_text(mtz_txt, "mtz80.truck", Vector3(0, 1.0, 0)), "Load MTZ-80 tractor")
	sim.step_simulation(0.1)
	_check(sim.trigger_vehicle_fault("diesel_runaway"), "Trigger diesel_runaway fault on MTZ-80")
	for _i in range(20):
		sim.step_simulation(0.05)
	var td_run: Dictionary = sim.get_telemetry_dict()
	_check(bool(td_run.get("diesel_runaway", false)), "MTZ-80 is in active diesel runaway")
	var temp_before: float = float(td_run.get("engine_temp_c", 0.0))
	_check(sim.shut_off_air_intake(), "shut_off_air_intake() returns true during runaway")
	sim.step_simulation(0.1)
	var td_after: Dictionary = sim.get_telemetry_dict()
	_check(not bool(td_after.get("diesel_runaway", true)), "diesel_runaway cleared after shutting off air intake")
	_check(not sim.is_engine_running(), "engine stopped after shutting off air intake")
	var temp_after: float = float(td_after.get("engine_temp_c", 0.0))
	_check(absf(temp_after - temp_before) < 5.0 and temp_after > 50.0, "engine stays realistically hot after air-intake shutoff (before=%.1fC, after=%.1fC)" % [temp_before, temp_after])
	_check(not sim.shut_off_air_intake(), "shut_off_air_intake() returns false when not in runaway")

	print("=== 4. Tow Rope Attachment Centering & Anchor Infos Across Official Fleet ===")
	var fleet := [
		"official/vehicles/furgon4x4/field_1.truck",
		"official/vehicles/furgon4x4/field_2.truck",
		"official/vehicles/furgon4x4/field_3.truck",
		"official/vehicles/sever107/sever107.truck",
		"official/vehicles/sever107/sever107police.truck",
		"official/vehicles/sever107/sever107tow.truck",
		"official/vehicles/kolos80/mtz80.truck",
		"official/vehicles/buran650/buran.truck",
		"official/vehicles/buran650/buran_c.truck",
		"official/vehicles/impulse12e/impulse0.truck",
		"official/vehicles/vega350/vega350.truck",
		"vehicles/kurogane_s86/kurogane_s86_gt.truck",
		"vehicles/kurogane_k250/kurogane_k250_stock.truck",
		"vehicles/kurogane_e36/kurogane_e36_street.truck",
		"vehicles/kurogane_s13/kurogane_s13_street.truck",
		"vehicles/kurogane_f82/kurogane_f82_street.truck",
	]
	for rel in fleet:
		var txt := FileAccess.get_file_as_string(base + "/" + rel)
		sim.load_vehicle_from_text(txt, rel.get_file(), Vector3(0, 1.0, 0))
		sim.step_simulation(0.03)
		var pos0: Vector3 = sim.get_vehicle_position_for(0)
		var fwd: Vector3 = sim.get_vehicle_direction().normalized()
		var right: Vector3 = fwd.cross(Vector3.UP).normalized()

		# Front anchor check + get_tow_anchor_infos preview
		sim.spawn_additional_vehicle_at(TINY_HELPER, "tiny.truck", pos0 + fwd * 7.5, 0.0)
		sim.set_active_vehicle(0)
		var tinf_pre: Dictionary = sim.get_tow_anchor_infos()
		_check(bool(tinf_pre.get("has_target", false)) and not bool(tinf_pre.get("attached", true)), "%s front preview has_target=true" % rel.get_file())
		var rf: int = sim.toggle_quick_tow_rope()
		var lat_f := 99.0
		if rf > 0:
			for td in sim.get_active_tethers():
				if int(td.get("id", -1)) == rf:
					lat_f = absf((td.get("pos_a", Vector3.ZERO) - pos0).dot(right))
			var tinf_att: Dictionary = sim.get_tow_anchor_infos()
			_check(bool(tinf_att.get("attached", false)), "%s front tow anchor info reports attached=true" % rel.get_file())
			sim.toggle_quick_tow_rope()
		sim.remove_vehicle_at(1)

		# Rear anchor check
		sim.spawn_additional_vehicle_at(TINY_HELPER, "tiny.truck", pos0 - fwd * 7.5, 0.0)
		sim.set_active_vehicle(0)
		var rr: int = sim.toggle_quick_tow_rope()
		var lat_r := 99.0
		if rr > 0:
			for td in sim.get_active_tethers():
				if int(td.get("id", -1)) == rr:
					lat_r = absf((td.get("pos_a", Vector3.ZERO) - pos0).dot(right))
			sim.toggle_quick_tow_rope()
		sim.remove_vehicle_at(1)

		var max_lat := 0.16 if rel.find("buran_c") != -1 else 0.10
		_check(lat_f <= max_lat and lat_r <= max_lat, "%s tow points centered (|latF|=%.2fm, |latR|=%.2fm <= %.2fm)" % [rel.get_file(), lat_f, lat_r, max_lat])

	print("=== 5. F82 Side Mirrors Clean (No Bogus White Blinker Pane) & Gearbox Persistence ===")
	_check(not FileAccess.file_exists(base + "/vehicles/kurogane_f82/meshes/kurogane_f82_door_left__blinker_l_ref.rormesh"), "F82 door_left bogus mirror blinker mesh removed")
	_check(not FileAccess.file_exists(base + "/vehicles/kurogane_f82/meshes/kurogane_f82_door_right__blinker_r_ref.rormesh"), "F82 door_right bogus mirror blinker mesh removed")
	_check(FileAccess.file_exists(base + "/vehicles/kurogane_f82/meshes/kurogane_f82_door_left__mirror_left.rormesh"), "F82 door_left live mirror glass mesh present")
	_check(FileAccess.file_exists(base + "/vehicles/kurogane_f82/meshes/kurogane_f82_door_right__mirror_right.rormesh"), "F82 door_right live mirror glass mesh present")
	var f82_txt := FileAccess.get_file_as_string(base + "/vehicles/kurogane_f82/kurogane_f82_street.truck")
	_check(f82_txt.find("door_left__blinker_l_ref") == -1 and f82_txt.find("door_right__blinker_r_ref") == -1, "F82 .truck has no bogus door mirror blinker flexbody")
	_check(f82_txt.find("carbody__blinker_l_ref") != -1 and f82_txt.find("carbody__blinker_r_ref") != -1, "F82 .truck keeps real front fender blinkers")

	# Gearbox mode persistence across replace, switch, and reset
	sim.load_vehicle_from_text(s86_txt, "kurogane_s86_gt.truck", Vector3(0, 1.0, 0))
	sim.set_gearbox_mode(2) # MANUAL + CLUTCH
	_check(sim.get_gearbox_mode() == 2, "Gearbox set to MANUAL (2)")
	sim.replace_active_vehicle(f82_txt, "kurogane_f82_street.truck")
	_check(sim.get_gearbox_mode() == 2, "Gearbox stays MANUAL (2) after replace_active_vehicle")
	sim.spawn_additional_vehicle_at(s86_txt, "kurogane_s86_gt.truck", Vector3(12, 1.0, 0), 0.0)
	sim.switch_next_vehicle()
	_check(sim.get_gearbox_mode() == 2, "Gearbox stays MANUAL (2) after switch_next_vehicle")
	sim.set_gearbox_mode(1) # SEMI-AUTO
	sim.replace_vehicle_at_from_text(sim.get_active_vehicle_index(), f82_txt, "kurogane_f82_street.truck")
	_check(sim.get_gearbox_mode() == 1, "Gearbox stays SEMI-AUTO (1) after replace_vehicle_at_from_text")
	sim.set_gearbox_mode(0)

	# Verify Zhiguli (sever107) STOP ENGINE button (stop_engine_keep_power) genuinely stops a warm engine and keeps it stopped!
	var sev_txt := FileAccess.get_file_as_string(base + "/official/vehicles/sever107/sever107.truck")
	_check(sim.load_vehicle_from_text(sev_txt, "sever107.truck", Vector3(0, 1.0, 0)), "Load Sever 107 (Zhiguli) for stop-engine test")
	for _i in range(20):
		sim.step_simulation(0.05)
	_check(sim.is_engine_running(), "Sever 107 engine running after spawn")
	sim.stop_engine_keep_power()
	for _i in range(20):
		sim.step_simulation(0.05)
	_check(not sim.is_engine_running(), "Sever 107 engine stays STOPPED after stop_engine_keep_power() (no warm auto-restart)")
	_check(sim.has_ignition_contact(), "Sever 107 keeps ignition power ON after stop_engine_keep_power()")

	sim.free()
	print("\n=== SUMMARY: %d passed, %d failed ===" % [_passed, _failed])
	quit(0 if _failed == 0 else 1)
