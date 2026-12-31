/*
    This source file is part of Rigs of Rods
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2024 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#include "RoRActor.h"
#include "ApproxMath.h"
#include "Collisions.h"
#include "DynamicCollisions.h"
#include "BodyShell.h"
#include "Windscreen.h"

#include <algorithm>
#include <cstring>
#include <cctype>
#include <charconv>
#include <cmath>
#include <fstream>
#include <sstream>

using namespace Ogre;
using namespace RoR;


void Actor::CleanDirt()
{
    ar_dirt.reset();
    if (ar_windscreen) ar_windscreen->Clean();
    if (ar_rear_windscreen) ar_rear_windscreen->Clean();
    ar_windscreen_kept.cells.clear();
    for (auto& lamp : ar_flare_rt) lamp.clarity = 1.f;
}

void Actor::ResetPosition(const Vector3& spawnPos, const Quaternion& spawnRot)
{
    m_spawn_position = spawnPos;
    m_spawn_rotation = spawnRot;
    SoftReset();
}

void Actor::SoftReset()
{
    ar_airbag_sensor = {};
    ar_airbags = {};
    ar_ongoing_reset = true;
    ResetBrakeThermals();
    ResetTyreThermals();
    ResetBrakeHydraulics();
    ResetClutchThermals();
    ResetBattery();
    m_crush_time = 0.0f;
    m_crush_strain.clear();
    WakeParked();
    ar_origin = m_spawn_position;
    m_bike.fallen = m_bike.lifting = false;
    m_bike.lean = m_bike.leanRate = m_bike.target = m_bike.yawRate = m_bike.steer = m_bike.wait = m_bike.air = m_bike.trim = m_bike.deeper = m_bike.input = m_bike.slowYaw = 0.0f;
    m_bike.wheelieCmd = m_bike.pitch = m_bike.pitchRate = 0.0f;
    m_bike.hold = m_bike.maxLean;
    m_bike.steerMax = m_bike.baseSteerMax;
    for (int i = 0; i < ar_num_nodes; i++)
    {
        ar_nodes[i].AbsPosition = m_spawn_position + (m_spawn_rotation * ar_initial_node_positions[i]);
        ar_nodes[i].RelPosition = ar_nodes[i].AbsPosition - ar_origin;
        ar_nodes[i].Velocity = Vector3::ZERO;
        ar_nodes[i].Forces = Vector3::ZERO;
        ar_nodes[i].nd_has_ground_contact = false;
        ar_nodes[i].nd_has_mesh_contact = false;
        ar_nodes[i].nd_damaged = false;
        ar_nodes[i].nd_under_water = false;
        if (i < static_cast<int>(ar_initial_node_no_ground_contact.size()))
            ar_nodes[i].nd_no_ground_contact = (ar_initial_node_no_ground_contact[i] != 0);
        ar_nodes[i].nd_avg_collision_slip = 0.0f;
        ar_nodes[i].nd_last_collision_slip = Vector3::ZERO;
        ar_nodes[i].nd_last_collision_force = Vector3::ZERO;
    }
    for (int i = 0; i < ar_num_beams; i++)
    {
        ar_beams[i].L = ar_initial_beam_lengths[i];
        ar_beams[i].refL = ar_initial_beam_lengths[i];
        ar_beams[i].strength = ar_initial_beam_strengths[i];
        ar_beams[i].maxposstress = ar_initial_beam_maxposstress[i];
        ar_beams[i].maxnegstress = ar_initial_beam_maxnegstress[i];
        ar_beams[i].minmaxposnegstress = ar_initial_beam_minmaxstress[i];
        ar_beams[i].stress = 0.0f;
        ar_beams[i].bm_broken = false;
        ar_beams[i].bm_disabled = false;
        ar_beams[i].bm_disassembled = false;
    }
    for (int i = 0; i < ar_num_wheels; i++)
    {
        ar_wheels[i].wh_speed = 0.0f;
        ar_wheels[i].wh_avg_speed = 0.0f;
        ar_wheels[i].wh_torque = 0.0f;
        ar_wheels[i].wh_last_torque = 0.0f;
        ar_wheels[i].wh_last_retorque = 0.0f;
        ar_wheels[i].wh_is_detached = false;
        ar_wheels[i].wh_tc_coef = 1.f;
        ar_wheels[i].wh_alb_coef = 1.f;
    }
    for (int i = 0; i < m_num_wheel_diffs; ++i)
        m_wheel_diffs[i]->di_delta_rotation = 0.f;
    for (int i = 0; i < m_num_axle_diffs; ++i)
        m_axle_diffs[i]->di_delta_rotation = 0.f;
    if (ar_engine)
    {
        ar_engine->setWheelSpin(0.f);
        ar_engine->setDamagePowerScale(1.0f);
        ar_engine->setEngineDestroyed(false);
    }
    ar_engine_damage = 0.0f;
    ar_radiator_damage = 0.0f;
    ar_fuel_tank_damage = 0.0f;
    ar_oil_level = 1.0f;
    ar_coolant_level = 1.0f;
    ar_fuel_level = 1.0f;
    ar_engine_temp_c = HasIceEngine() ? s_thermal_cfg.normal_temp_c : ar_ambient_temp_c;
    if (ar_engine)
    {
        ar_engine->resetColdStart();
        ar_engine->setThermalState(ar_engine_temp_c, ar_ambient_temp_c);
    }
    ar_residual_heat = 0.0f;
    ar_coolant_pressure = 0.0f;
    ar_coolant_leak_flow = 0.0f;
    ar_thermal_wear = 0.0f;
    ar_oil_seize_progress = 0.0f;
    ar_oil_pressure_low = false;
    ar_engine_seized = false;
    ar_seize_sound_pending = false;
    ar_oil_burn_wear = 0.0f;
    ar_head_gasket_dmg = 0.0f;
    ar_cold_oil_viscosity = 0.0f;
    ar_diesel_runaway = false;
    ar_runaway_intensity = 0.0f;
    ar_rollover_oil_timer = 0.0f;
    ar_oil_event = 0;
    ar_radio_load_on = false;
    if (ar_engine)
    {
        ar_engine->setRunaway(false, 0.0f);
        ar_engine->setColdOilViscosity(0.0f);
    }
    ar_fire_intensity = 0.0f;
    ar_fire_risk = 0.0f;
    ar_fuel_tank_heat = 0.0f;
    ar_fire_timer = 0.0f;
    ar_fire_burn_rem = 0.0f;
    ar_fire_zone = 0;
    ar_exploded = false;
    ar_disassembled = false;
    m_recent_impact_heat = 0.0f;
    m_prev_broken_for_fire = 0;
    m_prev_deformed_for_fire = 0;
    ar_explosion_events.clear();
    ResetFloodState();
    std::fill_n(ar_intra_collcabrate, MAX_CABS, collcab_rate_t{});
    std::fill_n(ar_inter_collcabrate, MAX_CABS, collcab_rate_t{});
    InvalidateInterCollisionRates();
    SetSteering(0.0f);
    ar_hydro_dir_state = 0.0f;
    ar_brake = 0.0f;
    ar_cc_enabled = false;
    ar_cc_integral = 0.0f;
    m_cc_brake = 0.0f;
    m_user_throttle = 0.0f;
    m_user_brake = 0.0f;
    if (ar_engine) ar_engine->setAccLimit(1.0f);
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        ar_nodes[i].nd_scrape = 0.0f;
        ar_nodes[i].nd_scrape_dir_x = 1.0f;
        ar_nodes[i].nd_scrape_dir_y = 0.0f;
    }
    m_pending_scrapes.clear();
    CleanDirt();
    RepairTyres();
    ar_spark_events.clear();
    m_rigid_dirty = true;
    m_susp.height[0] = m_susp.height[1] = 0.0f;
    m_susp.airTankPsi = 145.0f;
    m_susp.airVentRate = 0.0f;
    m_susp.airCompressorOn = false;
    ApplySuspension(); // the lengths above are stock again
    m_panel_open_mask = 0;
    for (auto& ps : m_parts) { ps.openAngle = 0.0f; ps.openAngVel = 0.0f; ps.detached = false; }
    ar_wheel_speed = 0.0f;
    ar_wheel_spin = 0.0f;
    ar_avg_wheel_speed = 0.0f;
    ar_fusedrag = Vector3::ZERO;
    ar_underwater_nodes = 0;
    ar_in_water = false;
    tc_timer = 0.0f;
    alb_timer = 0.0f;
    for (int i = 1; i <= MAX_COMMANDS; ++i)
    {
        ar_command_key[i].playerInputValue = 0.0f;
        ar_command_key[i].triggerInputValue = 0.0f;
        ar_command_key[i].commandValue = 0.0f;
        ar_command_key[i].commandValueState = 0;
        for (auto& cb : ar_command_key[i].beams)
        {
            if (cb.cmb_state)
            {
                cb.cmb_state->auto_moving_mode = 0;
                cb.cmb_state->pressed_center_mode = false;
                cb.cmb_state->auto_move_lock = false;
            }
        }
    }
    for (int i = 0; i < ar_num_rotators; ++i)
    {
        ar_rotators[i].angle = 0.0f;
        ar_rotators[i].debug_rate = 0.0f;
        ar_rotators[i].debug_aerror = 0.0f;
    }
    for (auto& sn : ar_slidenodes)
        sn.broken = false;
    if (ar_engine) ar_engine->startEngine();
    CalculateAveragePosition();
    UpdateBoundingBoxes();
    for (auto& fb : ar_flexbodies) fb.Reset(*this);
    for (auto& wv : ar_wheel_visuals) wv.UpdateTire(*this);
    ar_ongoing_reset = false;
}

Actor::EngineThermalConfig Actor::s_thermal_cfg{};

void Actor::LoadThermalConfig(const std::string& cfgText)
{
    EngineThermalConfig cfg{};
    std::istringstream iss(cfgText);
    std::string line;
    auto trim = [](std::string s) {
        size_t a = s.find_first_not_of(" \t\r\n");
        if (a == std::string::npos) return std::string();
        size_t b = s.find_last_not_of(" \t\r\n");
        return s.substr(a, b - a + 1);
    };
    while (std::getline(iss, line))
    {
        size_t hash = line.find('#');
        if (hash != std::string::npos) line = line.substr(0, hash);
        size_t eq = line.find('=');
        if (eq == std::string::npos) continue;
        std::string key = trim(line.substr(0, eq));
        std::string valStr = trim(line.substr(eq + 1));
        if (key.empty() || valStr.empty()) continue;
        char* endPtr = nullptr;
        float v = std::strtof(valStr.c_str(), &endPtr);
        if (endPtr == valStr.c_str()) continue;

        if (key == "ambient_temp_c") cfg.ambient_temp_c = v;
        else if (key == "normal_temp_c") cfg.normal_temp_c = v;
        else if (key == "thermostat_open_c") cfg.thermostat_open_c = v;
        else if (key == "thermostat_full_c") cfg.thermostat_full_c = v;
        else if (key == "steam_temp_c") cfg.steam_temp_c = v;
        else if (key == "boil_temp_c") cfg.boil_temp_c = v;
        else if (key == "overheat_power_start_c") cfg.overheat_power_start_c = v;
        else if (key == "overheat_wear_start_c") cfg.overheat_wear_start_c = v;
        else if (key == "max_temp_c") cfg.max_temp_c = v;
        else if (key == "heat_idle_c_per_s") cfg.heat_idle_c_per_s = v;
        else if (key == "heat_load_c_per_s") cfg.heat_load_c_per_s = v;
        else if (key == "heat_rpm2_c_per_s") cfg.heat_rpm2_c_per_s = v;
        else if (key == "heat_low_oil_mult") cfg.heat_low_oil_mult = v;
        else if (key == "heat_eng_dmg_mult") cfg.heat_eng_dmg_mult = v;
        else if (key == "heat_fire_c_per_s") cfg.heat_fire_c_per_s = v;
        else if (key == "residual_heat_charge_rate") cfg.residual_heat_charge_rate = v;
        else if (key == "residual_heat_release_rate") cfg.residual_heat_release_rate = v;
        else if (key == "residual_heat_max_c_per_s") cfg.residual_heat_max_c_per_s = v;
        else if (key == "rad_cool_coeff") cfg.rad_cool_coeff = v;
        else if (key == "rad_cool_engine_off_factor") cfg.rad_cool_engine_off_factor = v;
        else if (key == "passive_cool_running") cfg.passive_cool_running = v;
        else if (key == "passive_cool_off") cfg.passive_cool_off = v;
        else if (key == "airflow_base") cfg.airflow_base = v;
        else if (key == "airflow_speed_gain") cfg.airflow_speed_gain = v;
        else if (key == "airflow_ref_speed_ms") cfg.airflow_ref_speed_ms = std::max(1.0f, v);
        else if (key == "rad_beam_strain_thresh") cfg.rad_beam_strain_thresh = v;
        else if (key == "rad_beam_strain_scale") cfg.rad_beam_strain_scale = v;
        else if (key == "rad_damage_leak_thresh") cfg.rad_damage_leak_thresh = v;
        else if (key == "coolant_pump_idle_pressure") cfg.coolant_pump_idle_pressure = v;
        else if (key == "coolant_pump_rpm_pressure") cfg.coolant_pump_rpm_pressure = v;
        else if (key == "coolant_thermal_pressure_gain") cfg.coolant_thermal_pressure_gain = v;
        else if (key == "coolant_pressure_rise_rate") cfg.coolant_pressure_rise_rate = v;
        else if (key == "coolant_pressure_decay_rate") cfg.coolant_pressure_decay_rate = v;
        else if (key == "coolant_leak_min_rate") cfg.coolant_leak_min_rate = v;
        else if (key == "coolant_leak_max_rate") cfg.coolant_leak_max_rate = v;
        else if (key == "coolant_boil_rate") cfg.coolant_boil_rate = v;
        else if (key == "oil_damage_leak_thresh") cfg.oil_damage_leak_thresh = v;
        else if (key == "oil_leak_min_rate") cfg.oil_leak_min_rate = v;
        else if (key == "oil_leak_max_rate") cfg.oil_leak_max_rate = v;
        else if (key == "fuel_damage_leak_thresh") cfg.fuel_damage_leak_thresh = v;
        else if (key == "fuel_leak_min_rate") cfg.fuel_leak_min_rate = v;
        else if (key == "fuel_leak_max_rate") cfg.fuel_leak_max_rate = v;
        else if (key == "overheat_power_drop_max") cfg.overheat_power_drop_max = v;
        else if (key == "thermal_wear_power_drop_max") cfg.thermal_wear_power_drop_max = v;
        else if (key == "thermal_wear_base_rate") cfg.thermal_wear_base_rate = v;
        else if (key == "thermal_wear_temp_gain") cfg.thermal_wear_temp_gain = v;
        else if (key == "thermal_wear_rpm_gain") cfg.thermal_wear_rpm_gain = v;
        else if (key == "oil_seize_idle_rate") cfg.oil_seize_idle_rate = v;
        else if (key == "oil_seize_rpm2_rate") cfg.oil_seize_rpm2_rate = v;
        else if (key == "fire_hot_surface_c") cfg.fire_hot_surface_c = v;
        else if (key == "fire_oil_leak_dmg_thresh") cfg.fire_oil_leak_dmg_thresh = v;
        else if (key == "fire_fuel_leak_dmg_thresh") cfg.fire_fuel_leak_dmg_thresh = v;
        else if (key == "fire_risk_temp_rate") cfg.fire_risk_temp_rate = v;
        else if (key == "fire_risk_impact_thresh") cfg.fire_risk_impact_thresh = v;
        else if (key == "fire_risk_decay_rate") cfg.fire_risk_decay_rate = v;
        else if (key == "fire_engine_only_burnout_sec") cfg.fire_engine_only_burnout_sec = v;
        else if (key == "explosion_tank_dmg_thresh") cfg.explosion_tank_dmg_thresh = v;
        else if (key == "explosion_heat_rate_tank_zone") cfg.explosion_heat_rate_tank_zone = v;
        else if (key == "explosion_heat_rate_spread") cfg.explosion_heat_rate_spread = v;
        else if (key == "explosion_min_fuel") cfg.explosion_min_fuel = v;
    }
    s_thermal_cfg = cfg;
}

void Actor::InitEngineBayDamageZones()
{
    m_radiator_beams.clear();
    m_engine_beams.clear();
    m_fuel_tank_beams.clear();
    m_radiator_nodes.clear();
    m_engine_bay_nodes.clear();
    m_oil_sump_nodes.clear();
    m_fuel_tank_nodes.clear();
    ar_engine_damage = 0.0f;
    ar_radiator_damage = 0.0f;
    ar_fuel_tank_damage = 0.0f;
    ar_oil_level = 1.0f;
    ar_coolant_level = 1.0f;
    ar_fuel_level = 1.0f;
    ar_engine_temp_c = HasIceEngine() ? s_thermal_cfg.normal_temp_c : ar_ambient_temp_c;
    if (ar_engine)
    {
        ar_engine->resetColdStart();
        ar_engine->setThermalState(ar_engine_temp_c, ar_ambient_temp_c);
    }
    ar_residual_heat = 0.0f;
    ar_coolant_pressure = 0.0f;
    ar_coolant_leak_flow = 0.0f;
    ar_thermal_wear = 0.0f;
    ar_oil_seize_progress = 0.0f;
    ar_oil_pressure_low = false;
    ar_engine_seized = false;
    ar_seize_sound_pending = false;
    ar_oil_burn_wear = 0.0f;
    ar_head_gasket_dmg = 0.0f;
    ar_cold_oil_viscosity = 0.0f;
    ar_diesel_runaway = false;
    ar_runaway_intensity = 0.0f;
    ar_rollover_oil_timer = 0.0f;
    ar_oil_event = 0;
    ar_radio_load_on = false;
    if (ar_engine)
    {
        ar_engine->setRunaway(false, 0.0f);
        ar_engine->setColdOilViscosity(0.0f);
    }
    ar_fire_intensity = 0.0f;
    ar_fire_risk = 0.0f;
    ar_fuel_tank_heat = 0.0f;
    ar_fire_timer = 0.0f;
    ar_fire_burn_rem = 0.0f;
    ar_fire_zone = 0;
    ar_exploded = false;
    ar_disassembled = false;
    m_recent_impact_heat = 0.0f;
    m_prev_broken_for_fire = 0;
    m_prev_deformed_for_fire = 0;
    ar_explosion_events.clear();
    ResetFloodState();
    m_intake_node = -1;
    ar_has_snorkel = false;

    // Only combustion vehicles (cars 'c', trucks 't') have oil/coolant/fuel reservoirs; EVs & trailers skip cleanly.
    if (!ar_engine || ar_engine->isElectric() || ar_num_nodes < 8 ||
        ar_initial_node_positions.size() < static_cast<size_t>(ar_num_nodes))
        return;

    Vector3 fwd(-1.0f, 0.0f, 0.0f);
    if (ar_main_camera_node_pos >= 0 && ar_main_camera_node_pos < ar_num_nodes &&
        ar_main_camera_node_dir >= 0 && ar_main_camera_node_dir < ar_num_nodes)
    {
        Vector3 d = ar_initial_node_positions[ar_main_camera_node_pos] - ar_initial_node_positions[ar_main_camera_node_dir];
        if (d.squaredLength() > 1e-4f) fwd = d.normalisedCopy();
    }
    Vector3 up = Vector3::UNIT_Y;
    Vector3 right = fwd.crossProduct(up);
    if (right.squaredLength() < 1e-4f) right = Vector3::UNIT_Z;
    else right.normalise();
    up = right.crossProduct(fwd).normalisedCopy();

    float minF = 1e9f, maxF = -1e9f, minR = 1e9f, maxR = -1e9f, minU = 1e9f, maxU = -1e9f;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (ar_nodes[i].nd_tyre_node || ar_nodes[i].nd_rim_node || ar_nodes[i].nd_cinecam_node) continue;
        const Vector3& p = ar_initial_node_positions[i];
        float pf = p.dotProduct(fwd);
        float pr = p.dotProduct(right);
        float pu = p.dotProduct(up);
        minF = std::min(minF, pf); maxF = std::max(maxF, pf);
        minR = std::min(minR, pr); maxR = std::max(maxR, pr);
        minU = std::min(minU, pu); maxU = std::max(maxU, pu);
    }
    const float spanF = std::max(0.5f, maxF - minF);
    const float midR = 0.5f * (minR + maxR);
    const float halfW = std::max(0.35f, 0.5f * (maxR - minR));
    const float spanU = std::max(0.4f, maxU - minU);

    // 1. Inspect authentic RoR rig clues: soundsources (engine block node), props/flexbodies, nodes2 names!
    bool hasEngineAnchor = false;
    Vector3 engineAnchor = Vector3::ZERO;
    for (const auto& ss : ar_soundsources)
    {
        if (ss.node < 0 || ss.node >= ar_num_nodes) continue;
        std::string low = ss.scriptName;
        StringUtil::toLowerCase(low);
        if (low.find("engine") != std::string::npos || low.find("motor") != std::string::npos ||
            low.find("diesel") != std::string::npos || low.find("v8") != std::string::npos ||
            low.find("v6") != std::string::npos || low.find("i4") != std::string::npos)
        {
            engineAnchor = ar_initial_node_positions[ss.node];
            hasEngineAnchor = true;
            break;
        }
    }

    bool hasFuelAnchor = false;
    Vector3 fuelAnchor = Vector3::ZERO;
    auto checkNamedHint = [&](const std::string& name, NodeNum_t refNode) {
        if (refNode < 0 || refNode >= ar_num_nodes) return;
        std::string low = name;
        StringUtil::toLowerCase(low);
        if (!hasFuelAnchor &&
            (low.find("fuel") != std::string::npos || low.find("tank") != std::string::npos ||
             low.find("gas") != std::string::npos))
        {
            fuelAnchor = ar_initial_node_positions[refNode];
            hasFuelAnchor = true;
        }
        if (!hasEngineAnchor &&
            (low.find("engine") != std::string::npos || low.find("motor") != std::string::npos))
        {
            engineAnchor = ar_initial_node_positions[refNode];
            hasEngineAnchor = true;
        }
    };
    for (const auto& pd : ar_prop_defs) checkNamedHint(pd.meshName, pd.refNode);
    for (const auto& fd : ar_flexbody_defs) checkNamedHint(fd.meshName, fd.refNode);
    for (int i = 0; i < ar_num_nodes && i < static_cast<int>(ar_nodes_name.size()); ++i)
    {
        if (!ar_nodes_name[i].empty())
            checkNamedHint(ar_nodes_name[i], static_cast<NodeNum_t>(i));
    }

    // 2. Measure actual front & rear wheel axle positions from RoR wheels (for accurate fuel tank placement!)
    float rearAxleNF = 0.24f;
    float frontAxleNF = 0.78f;
    if (ar_num_wheels >= 2)
    {
        float minWhF = 1e9f, maxWhF = -1e9f;
        for (int wi = 0; wi < ar_num_wheels; ++wi)
        {
            const wheel_t& wh = ar_wheels[wi];
            if (!wh.wh_axis_node_0 || !wh.wh_axis_node_1) continue;
            Vector3 hp = 0.5f * (ar_initial_node_positions[wh.wh_axis_node_0->pos] +
                                 ar_initial_node_positions[wh.wh_axis_node_1->pos]);
            float nf = (hp.dotProduct(fwd) - minF) / spanF;
            minWhF = std::min(minWhF, nf);
            maxWhF = std::max(maxWhF, nf);
        }
        if (maxWhF > minWhF + 0.1f)
        {
            rearAxleNF = minWhF;
            frontAxleNF = maxWhF;
        }
    }
    const bool isTruck = (ar_engine->getEngineType() != 'c');

    std::vector<uint8_t> radMark(static_cast<size_t>(ar_num_nodes), 0);
    std::vector<uint8_t> oilMark(static_cast<size_t>(ar_num_nodes), 0);
    std::vector<uint8_t> fuelMark(static_cast<size_t>(ar_num_nodes), 0);

    for (int bi = 0; bi < ar_num_beams; ++bi)
    {
        const beam_t& b = ar_beams[bi];
        if (!b.p1 || !b.p2 || b.bm_type != BEAM_NORMAL || b.bounded != NOSHOCK || b.refL < 1e-4f) continue;
        if (b.p1->nd_tyre_node || b.p2->nd_tyre_node || b.p1->nd_rim_node || b.p2->nd_rim_node) continue;
        if (b.p1->nd_cinecam_node || b.p2->nd_cinecam_node) continue;

        const Vector3 mid = 0.5f * (ar_initial_node_positions[b.p1->pos] + ar_initial_node_positions[b.p2->pos]);
        const float nf = (mid.dotProduct(fwd) - minF) / spanF;
        const float nr = std::fabs(mid.dotProduct(right) - midR) / halfW;
        const float nu = (mid.dotProduct(up) - minU) / spanU;

        // A. Radiator core zone: recessed behind the outer bumper skin (nf 0.76..0.93, central 48% width, main chassis)
        if (nf >= 0.76f && nf <= 0.93f && nr <= 0.48f && b.detacher_group == DEFAULT_DETACHER_GROUP)
        {
            m_radiator_beams.push_back(bi);
            if (!radMark[b.p1->pos]) { radMark[b.p1->pos] = 1; m_engine_bay_nodes.push_back(b.p1->pos); m_radiator_nodes.push_back(b.p1->pos); }
            if (!radMark[b.p2->pos]) { radMark[b.p2->pos] = 1; m_engine_bay_nodes.push_back(b.p2->pos); m_radiator_nodes.push_back(b.p2->pos); }
        }

        // B. Engine block / oil sump zone: anchored to RoR engine sound node when available, else front bay
        bool inEngine = false;
        if (hasEngineAnchor)
        {
            inEngine = (mid.squaredDistance(engineAnchor) <= 0.85f * 0.85f) &&
                       (b.detacher_group == DEFAULT_DETACHER_GROUP);
        }
        else
        {
            inEngine = (nf >= 0.64f && nf <= 0.90f && nr <= 0.46f &&
                        b.detacher_group == DEFAULT_DETACHER_GROUP);
        }
        if (inEngine)
        {
            m_engine_beams.push_back(bi);
            if (nu <= 0.52f)
            {
                if (!oilMark[b.p1->pos]) { oilMark[b.p1->pos] = 1; m_oil_sump_nodes.push_back(b.p1->pos); }
                if (!oilMark[b.p2->pos]) { oilMark[b.p2->pos] = 1; m_oil_sump_nodes.push_back(b.p2->pos); }
            }
        }

        // C. Fuel tank zone:
        //    - Explicit RoR fuel/tank mesh/node name if present
        //    - Cars ('c'): rear underbody tank near/just ahead of rear axle
        //    - Trucks ('t'): low side-chassis saddle tanks between front and rear axles
        bool inFuel = false;
        if (hasFuelAnchor)
        {
            inFuel = (mid.squaredDistance(fuelAnchor) <= 0.80f * 0.80f);
        }
        else if (isTruck)
        {
            inFuel = (nf >= rearAxleNF + 0.08f && nf <= frontAxleNF - 0.10f &&
                      nr >= 0.22f && nr <= 0.95f && nu <= 0.46f);
        }
        else
        {
            inFuel = (nf >= std::max(0.08f, rearAxleNF - 0.10f) && nf <= std::min(0.55f, rearAxleNF + 0.16f) &&
                      nr <= 0.58f && nu <= 0.46f && b.detacher_group == DEFAULT_DETACHER_GROUP);
        }
        if (inFuel)
        {
            m_fuel_tank_beams.push_back(bi);
            if (!fuelMark[b.p1->pos]) { fuelMark[b.p1->pos] = 1; m_fuel_tank_nodes.push_back(b.p1->pos); }
            if (!fuelMark[b.p2->pos]) { fuelMark[b.p2->pos] = 1; m_fuel_tank_nodes.push_back(b.p2->pos); }
        }
    }

    // Fallbacks so every combustion rig has valid structural zones
    if (m_radiator_beams.size() < 4)
    {
        for (int bi = 0; bi < ar_num_beams; ++bi)
        {
            const beam_t& b = ar_beams[bi];
            if (!b.p1 || !b.p2 || b.bm_type != BEAM_NORMAL || b.bounded != NOSHOCK || b.refL < 1e-4f) continue;
            if (b.p1->nd_tyre_node || b.p2->nd_tyre_node || b.p1->nd_rim_node || b.p2->nd_rim_node) continue;
            if (b.p1->nd_cinecam_node || b.p2->nd_cinecam_node) continue;
            const Vector3 mid = 0.5f * (ar_initial_node_positions[b.p1->pos] + ar_initial_node_positions[b.p2->pos]);
            const float nf = (mid.dotProduct(fwd) - minF) / spanF;
            const float nr = std::fabs(mid.dotProduct(right) - midR) / halfW;
            if (nf >= 0.78f && nr <= 0.55f)
            {
                if (std::find(m_radiator_beams.begin(), m_radiator_beams.end(), bi) == m_radiator_beams.end())
                    m_radiator_beams.push_back(bi);
                if (!radMark[b.p1->pos]) { radMark[b.p1->pos] = 1; m_engine_bay_nodes.push_back(b.p1->pos); m_radiator_nodes.push_back(b.p1->pos); }
                if (!radMark[b.p2->pos]) { radMark[b.p2->pos] = 1; m_engine_bay_nodes.push_back(b.p2->pos); m_radiator_nodes.push_back(b.p2->pos); }
            }
        }
    }
    if (m_engine_beams.size() < 4)
        m_engine_beams = m_radiator_beams;
    if (m_oil_sump_nodes.empty())
        m_oil_sump_nodes = m_engine_bay_nodes;
    if (m_fuel_tank_beams.empty())
    {
        for (int bi = 0; bi < ar_num_beams; ++bi)
        {
            const beam_t& b = ar_beams[bi];
            if (!b.p1 || !b.p2 || b.bm_type != BEAM_NORMAL || b.bounded != NOSHOCK || b.refL < 1e-4f) continue;
            if (b.p1->nd_tyre_node || b.p2->nd_tyre_node || b.p1->nd_rim_node || b.p2->nd_rim_node) continue;
            const Vector3 mid = 0.5f * (ar_initial_node_positions[b.p1->pos] + ar_initial_node_positions[b.p2->pos]);
            const float nf = (mid.dotProduct(fwd) - minF) / spanF;
            if (nf <= 0.36f)
            {
                m_fuel_tank_beams.push_back(bi);
                if (!fuelMark[b.p1->pos]) { fuelMark[b.p1->pos] = 1; m_fuel_tank_nodes.push_back(b.p1->pos); }
            }
        }
    }

    // Air intake: a body node just under the hood line over the engine (no RoR keyword exists for it).
    // A snorkel prop/flexbody (mesh name) moves it to the top of the snorkel.
    auto bodyNode = [&](int i) {
        return !(ar_nodes[i].nd_tyre_node || ar_nodes[i].nd_rim_node || ar_nodes[i].nd_cinecam_node);
    };
    for (const auto& pd : ar_prop_defs)
    {
        std::string low = pd.meshName;
        StringUtil::toLowerCase(low);
        if (low.find("snorkel") != std::string::npos && pd.refNode >= 0 && pd.refNode < ar_num_nodes)
        {
            ar_has_snorkel = true;
            engineAnchor = ar_initial_node_positions[pd.refNode];
            break;
        }
    }
    if (!ar_has_snorkel)
    {
        for (const auto& fd : ar_flexbody_defs)
        {
            std::string low = fd.meshName;
            StringUtil::toLowerCase(low);
            if (low.find("snorkel") != std::string::npos && fd.refNode >= 0 && fd.refNode < ar_num_nodes)
            {
                ar_has_snorkel = true;
                engineAnchor = ar_initial_node_positions[fd.refNode];
                break;
            }
        }
    }
    if (ar_has_snorkel)
    {
        // Highest body node near the snorkel mount
        float bestU = -1e9f;
        for (int i = 0; i < ar_num_nodes; ++i)
        {
            if (!bodyNode(i)) continue;
            const Vector3 d = ar_initial_node_positions[i] - engineAnchor;
            const float horiz = (d - up * d.dotProduct(up)).length();
            const float pu = ar_initial_node_positions[i].dotProduct(up);
            if (horiz <= 0.9f && pu > bestU) { bestU = pu; m_intake_node = static_cast<NodeNum_t>(i); }
        }
    }
    if (m_intake_node < 0)
    {
        // Engine zone: around the engine sound node when known, else the front of the body
        auto inZone = [&](const Vector3& p) {
            if (hasEngineAnchor)
            {
                const Vector3 d = p - engineAnchor;
                return (d - up * d.dotProduct(up)).length() <= 1.2f;
            }
            const float nf = (p.dotProduct(fwd) - minF) / spanF;
            const float nr = std::fabs(p.dotProduct(right) - midR) / halfW;
            return nf >= 0.66f && nf <= 0.98f && nr <= 0.62f;
        };
        float topU = -1e9f;
        for (int i = 0; i < ar_num_nodes; ++i)
            if (bodyNode(i) && inZone(ar_initial_node_positions[i]))
                topU = std::max(topU, ar_initial_node_positions[i].dotProduct(up));
        if (topU > -1e8f)
        {
            const float target = minU + 0.68f * (topU - minU);
            float best = 1e9f;
            for (int i = 0; i < ar_num_nodes; ++i)
            {
                const Vector3& p = ar_initial_node_positions[i];
                if (!bodyNode(i) || !inZone(p)) continue;
                const float score = std::fabs(p.dotProduct(up) - target);
                if (score < best) { best = score; m_intake_node = static_cast<NodeNum_t>(i); }
            }
        }
    }
    (void)isTruck;
}

void Actor::ResetFloodState()
{
    ar_intake_water = 0.0f;
    ar_intake_depth = -9.0f;
    ar_engine_flooded = false;
    ar_hydrolocked = false;
    ar_flood_event = 0;
    ar_lava_nodes = 0;
    ar_in_lava = false;
    ar_lava_exposure = 0.0f;
    m_lava_warned = false;
    if (ar_engine) ar_engine->setIgnitionBlocked(false);
}

void Actor::UpdateLavaHazard(float dtUpdate)
{
    if (ar_state != ActorState::LOCAL_SIMULATED || ar_ongoing_reset || ar_num_nodes <= 0 || !ar_nodes)
        return;
    dtUpdate = Math::Clamp(dtUpdate, 0.0f, 0.1f);
    if (dtUpdate <= 1e-6f)
        return;

    const bool inLava = (ar_lava_nodes >= 2);
    const float lavaFrac = Math::Clamp(static_cast<float>(ar_lava_nodes) / static_cast<float>(std::max(1, ar_num_nodes)), 0.0f, 1.0f);

    if (inLava)
    {
        if (!m_lava_warned && !ar_exploded)
        {
            ar_flood_event = 4;
            m_lava_warned = true;
        }

        // Rapidly heat submerged tyres & brakes so rubber smokes and bursts within ~1.8-2.2s in magma
        if (ar_num_wheels > 0)
        {
            if (static_cast<int>(ar_wheel_punctured.size()) < ar_num_wheels || static_cast<int>(ar_wheel_heat_timer.size()) < ar_num_wheels)
                RepairTyres();
            bool needTyreRefresh = false;
            for (int w = 0; w < ar_num_wheels; ++w)
            {
                wheel_t& wh = ar_wheels[w];
                if (wh.wh_is_detached) continue;
                bool wheelInLava = false;
                for (int k = 0; k < wh.wh_num_nodes && !wheelInLava; ++k)
                    if (wh.wh_nodes[k] && wh.wh_nodes[k]->nd_in_lava) wheelInLava = true;
                for (int k = 0; k < wh.wh_num_rim_nodes && !wheelInLava; ++k)
                    if (wh.wh_rim_nodes[k] && wh.wh_rim_nodes[k]->nd_in_lava) wheelInLava = true;
                if (!wheelInLava) continue;

                if (HasPneumaticTyres())
                {
                    wh.wh_tyre_temp_c = std::min(650.0f, wh.wh_tyre_temp_c + 165.0f * dtUpdate);
                    const size_t wi = static_cast<size_t>(w);
                    if (!ar_wheel_shredded[wi])
                    {
                        ar_wheel_heat_timer[wi] += dtUpdate * 1.60f;
                        if (ar_wheel_heat_timer[wi] > 3.0f)
                        {
                            ShredWheel(w);
                            needTyreRefresh = true;
                        }
                    }
                }
                if (HasHydraulicBrakes())
                    wh.wh_brake_temp_c = std::min(850.0f, wh.wh_brake_temp_c + 140.0f * dtUpdate);
            }
            if (needTyreRefresh)
                SetTyrePressure(ar_tyre_pressure);
        }

        // Sizzling magma embers rising from submerged nodes
        if (ar_spark_events.size() < 16)
        {
            int emitted = 0;
            const int stride = std::max(1, ar_num_nodes / 12);
            for (int i = 0; i < ar_num_nodes && emitted < 2 && ar_spark_events.size() < 16; i += stride)
            {
                const node_t& nd = ar_nodes[i];
                if (!nd.nd_in_lava) continue;
                SparkEvent sev;
                sev.pos = nd.AbsPosition + Vector3(0.0f, 0.12f, 0.0f);
                sev.vel = Vector3(0.0f, 2.2f + 1.4f * lavaFrac, 0.0f);
                sev.intensity = 0.85f;
                sev.kind = 0;
                ar_spark_events.push_back(sev);
                emitted++;
            }
        }

        // Heat engine block/coolant & ignite vehicle after ~1.6s; cook off tank only on fueled ICE vehicles!
        if (HasIceEngine())
            ar_engine_temp_c = std::min(220.0f, ar_engine_temp_c + 52.0f * dtUpdate);
        ar_lava_exposure += dtUpdate * (0.75f + 0.65f * std::min(1.0f, lavaFrac * 3.5f));
        if (HasElectricMotor() && ar_lava_exposure >= 1.2f && !ar_battery_dead)
        {
            ar_battery_dead = true;
            ar_battery_charge = 0.0f;
            ar_battery_health = 0.0f;
            ar_battery_dead_notified = true;
            ar_battery_event = 2;
            ar_engine->setBatteryCrankFactor(0.0f);
            ar_engine->setDamagePowerScale(0.0f);
            ar_engine->stopEngine();
        }
        if (!ar_exploded && ar_fire_enabled)
        {
            if (ar_lava_exposure >= 1.5f && ar_fire_intensity < 0.38f && (HasIceEngine() || HasElectricMotor()))
            {
                // Use zone 1 (chassis/engine fire) so pulling the vehicle out in time stops tank cook-off!
                ar_fire_zone = (ar_fire_zone == 0) ? 1 : ar_fire_zone;
                ar_fire_intensity = std::max(ar_fire_intensity, 0.45f);
            }
            if (ar_fire_intensity > 0.01f)
                ar_fire_intensity = std::min(1.0f, ar_fire_intensity + 0.25f * dtUpdate);

            // ~7.5-8.5 seconds continuous lava submersion -> fuel-tank explosion on fueled ICE vehicles only!
            if (HasIceEngine() && ar_fuel_level > 0.01f)
            {
                ar_fuel_tank_heat += (0.115f + 0.045f * std::min(1.0f, lavaFrac * 3.0f)) * dtUpdate;
                if (ar_fuel_tank_heat >= 1.0f)
                    TriggerFuelExplosion();
            }
        }
    }
    else
    {
        if (ar_lava_exposure > 0.0f)
        {
            ar_lava_exposure = std::max(0.0f, ar_lava_exposure - 0.35f * dtUpdate);
            if (ar_lava_exposure <= 0.01f)
                m_lava_warned = false;
        }
        // Rescue window: if pulled out of lava while fuel tank is intact, tank heat cools down instead of detonating!
        if (!ar_exploded && ar_fire_zone == 1 && ar_fuel_tank_damage < 0.30f && ar_fuel_tank_heat > 0.0f)
            ar_fuel_tank_heat = std::max(0.0f, ar_fuel_tank_heat - 0.12f * dtUpdate);
    }
}

void Actor::UpdateEngineFlooding(float dt, bool engRunning, float rpmFrac, float throttle)
{
    if (m_intake_node < 0 || m_intake_node >= ar_num_nodes || !m_water_present)
    {
        ar_intake_depth = -9.0f;
        if (ar_intake_water > 0.0f)
            ar_intake_water = std::max(0.0f, ar_intake_water - (ar_engine->isStarterActive() ? 0.22f : 0.03f) * dt);
    }
    else
    {
        const Vector3 intake = ar_nodes[m_intake_node].AbsPosition;
        float depth = GetWaterDepthAt(intake);
        // Bow wave: driving through water pushes it up in front of the car (a slow ford stays below the
        // intake, a fast one floods it). Only counts while the front of the body is actually in water.
        if (depth > -1.2f)
        {
            Vector3 fwd = GetDirection();
            fwd.y = 0.0f;
            const float fl = fwd.length();
            if (fl > 1e-3f)
            {
                fwd /= fl;
                const Vector3 v = ar_nodes[m_intake_node].Velocity;
                const float vf = std::max(0.0f, v.x * fwd.x + v.z * fwd.z);
                // Water depth over the lowest point of the vehicle (a 30 cm+ ford counts fully)
                const float fordDepth = m_water_line - ar_bounding_box.getMinimum().y;
                const float inWater = Math::Clamp(fordDepth / 0.30f, 0.0f, 1.0f);
                depth += std::min(0.55f, 0.016f * vf * vf) * inWater;
            }
        }
        ar_intake_depth = depth;
        if (depth > 0.0f)
        {
            if (engRunning)
            {
                // A running engine sucks water in fast, more at high revs and throttle
                const float rate = (1.1f + 30.0f * std::min(depth, 0.3f)) * (0.35f + 0.65f * std::max(rpmFrac, throttle));
                ar_intake_water = std::min(1.0f, ar_intake_water + rate * dt);
            }
            else
            {
                // A stopped engine fills slowly through the open intake
                ar_intake_water = std::min(1.0f, ar_intake_water + 0.35f * dt);
            }
        }
        else if (ar_intake_water > 0.0f)
        {
            // Out of the water: cranking pumps it out of the cylinders; a running engine burns off a little
            const float drain = ar_engine->isStarterActive() ? 0.22f : (engRunning ? 0.20f : 0.03f);
            ar_intake_water = std::max(0.0f, ar_intake_water - drain * dt);
        }
    }

    if (engRunning && ar_intake_water >= 1.0f && !ar_engine_seized)
    {
        if (rpmFrac > 0.52f || (throttle > 0.5f && ar_engine->getRPM() > 1.8f * std::max(500.0f, ar_engine->getIdleRPM())))
        {
            // Hydrolock at speed: incompressible water bends the rods
            ar_hydrolocked = true;
            ar_engine_seized = true;
            ar_seize_sound_pending = true;
            ar_flood_event = 2;
            ar_engine->setDamagePowerScale(0.0f);
            ar_engine->setEngineDestroyed(true);
        }
        else
        {
            ar_flood_event = 1;
            ar_engine->stopEngine();
        }
    }
    // Wet engine (or intake still under water) will not fire
    const bool blocked = (ar_intake_water > 0.25f) || (ar_intake_depth > 0.0f);
    if (blocked != ar_engine_flooded || blocked != ar_engine->isIgnitionBlocked())
    {
        ar_engine_flooded = blocked;
        ar_engine->setIgnitionBlocked(blocked);
    }
}

namespace {
static std::vector<int> BuildNodePanelGroups(const Actor& actor);
static bool IsPanelAttachment(const Actor& actor, const beam_t& beam, int firstGroup, int secondGroup);
}

void Actor::Ignite(uint8_t zone, float initialIntensity)
{
    if (!ar_fire_enabled || ar_exploded) return;
    if (!ar_engine || ar_engine->isElectric()) return;
    ar_fire_zone = (zone == 0) ? 2 : zone;
    ar_fire_intensity = std::max(ar_fire_intensity, Math::Clamp(initialIntensity, 0.15f, 1.0f));
}

void Actor::TriggerFuelExplosion()
{
    if (ar_exploded || !ar_nodes || !ar_beams || ar_num_nodes <= 0) return;
    ar_exploded = true;
    ar_fuel_level = 0.0f;
    ar_fire_zone = 3;
    ar_fire_intensity = 1.0f;
    ar_fire_burn_rem = 15.0f;
    ar_engine_seized = true;
    ar_battery_dead = true;
    ar_battery_charge = 0.0f;
    ar_battery_health = 0.0f;
    if (ar_engine)
    {
        ar_engine->setAcc(0.0f);
        ar_engine->setRPM(0.0f);
        ar_engine->setDamagePowerScale(0.0f);
        ar_engine->setBatteryCrankFactor(0.0f);
        ar_engine->setContact(false);
        ar_engine->setEngineDestroyed(true);
    }
    for (int w = 0; w < ar_num_wheels; ++w)
    {
        ar_wheels[w].wh_is_detached = true;
        ar_wheels[w].wh_torque = 0.0f;
        ar_wheels[w].wh_speed = 0.0f;
        ar_wheels[w].wh_avg_speed = 0.0f;
        ar_wheels[w].wh_last_torque = 0.0f;
        ar_wheels[w].wh_last_retorque = 0.0f;
    }

    CalculateAveragePosition();
    const Vector3 blastOrigin = (!m_fuel_tank_nodes.empty())
        ? GetFuelTankPosition()
        : (m_avg_node_position - Vector3(0.0f, 0.25f, 0.0f));

    // Authentic soft-body fuel-tank detonation: rips open nearby panels (trunk/hood/doors)
    // and imparts a strong outward blast impulse while keeping the main chassis grounded!
    const std::vector<int> panelGroup = BuildNodePanelGroups(*this);
    for (int i = 0; i < ar_num_beams; ++i)
    {
        beam_t& b = ar_beams[i];
        if (b.bm_disabled || !b.p1 || !b.p2) continue;
        const int g1 = panelGroup[static_cast<size_t>(b.p1->pos)];
        const int g2 = panelGroup[static_cast<size_t>(b.p2->pos)];
        if (IsPanelAttachment(*this, b, g1, g2))
        {
            const Vector3 mid = (b.p1->AbsPosition + b.p2->AbsPosition) * 0.5f;
            if (mid.squaredDistance(blastOrigin) < 11.0f)
            {
                b.bm_broken = true;
                b.bm_disabled = true;
            }
        }
    }

    std::unordered_map<int, Vector3> groupCenters;
    std::unordered_map<int, int> groupCounts;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        int g = panelGroup[static_cast<size_t>(i)];
        groupCenters[g] += ar_nodes[i].AbsPosition;
        groupCounts[g] += 1;
        if (ar_nodes[i].nd_no_ground_contact && !ar_nodes[i].nd_cinecam_node &&
            (GetNumActiveConnectedBeams(i) == 0 || g != 1))
        {
            ar_nodes[i].nd_no_ground_contact = false;
        }
    }
    for (auto& kv : groupCenters)
        kv.second /= static_cast<float>(std::max(1, groupCounts[kv.first]));

    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (ar_nodes[i].nd_immovable) continue;
        ar_nodes[i].nd_damaged = true;
        int g = panelGroup[static_cast<size_t>(i)];
        const Vector3 delta = ar_nodes[i].AbsPosition - blastOrigin;
        const float dist = delta.length();
        const float falloff = Math::Clamp(1.0f - dist / 4.8f, 0.12f, 1.0f);
        if (g == 1)
        {
            // Main chassis jumps & shudders realistically without flying across the map
            const Vector3 dir = (dist > 0.05f) ? (delta / dist) : Vector3(0.0f, 1.0f, 0.0f);
            ar_nodes[i].Velocity += dir * (2.6f * falloff) + Vector3(0.0f, 3.8f * falloff, 0.0f);
            continue;
        }
        const Vector3 gDelta = groupCenters[g] - blastOrigin;
        const float gDist = gDelta.length();
        const Vector3 gDir = (gDist > 0.05f) ? (gDelta / gDist) : Vector3(0.0f, 1.0f, 0.0f);
        const bool isWheelGroup = (g >= 1000);
        const float baseSpeed = isWheelGroup
            ? Math::Clamp(6.8f / (gDist + 0.65f), 3.8f, 6.8f)
            : Math::Clamp(11.0f / (gDist + 0.65f), 5.0f, 11.5f);
        const Vector3 relPanel = ar_nodes[i].AbsPosition - groupCenters[g];
        Vector3 spinAxis = gDir.crossProduct(Vector3::UNIT_Y);
        if (spinAxis.squaredLength() < 0.01f) spinAxis = Vector3::UNIT_X;
        else spinAxis.normalise();
        if (isWheelGroup)
            ar_nodes[i].Velocity *= 0.25f;
        ar_nodes[i].Velocity += gDir * baseSpeed + Vector3(0.0f, isWheelGroup ? 2.8f : 4.4f, 0.0f) + spinAxis.crossProduct(relPanel) * (isWheelGroup ? 0.65f : 3.4f);
    }

    ar_explosion_events.push_back(ExplosionEvent{blastOrigin, 6.0f});
}

void Actor::CoolEngineToAmbient()
{
    ar_engine_temp_c = Math::Clamp(ar_ambient_temp_c, -40.0f, 45.0f);
    ar_battery_temp_c = ar_engine_temp_c;
    ar_battery_thermal_cutoff = false;
    ar_battery_overheat_notified = false;
    ar_battery_cutoff_notified = false;
    ar_residual_heat = 0.0f;
    ar_coolant_pressure = 0.0f;
    ResetBrakeThermals();
    ResetTyreThermals(true);
    ResetBrakeHydraulics();
    ResetClutchThermals(true);
    if (ar_engine)
    {
        ar_engine->resetColdStart();
        if (!ar_engine->isElectric())
        {
            ar_engine->stopEngine();
            ar_engine->setStarter(false);
            ar_engine->setRPM(0.0f);
            ar_engine->setContact(true);
        }
        ar_engine->setThermalState(ar_engine_temp_c, ar_ambient_temp_c);
    }
}

bool Actor::ShutOffAirIntake()
{
    if (!ar_engine || !ar_diesel_runaway || !ar_engine->isRunning())
        return false;
    // Realistic emergency air-intake shutoff: cuts oxygen supply to smother crankcase-oil
    // runaway without resetting engine block temperature or repairing damage/oil loss.
    ar_diesel_runaway = false;
    ar_runaway_intensity = 0.0f;
    ar_rollover_oil_timer = 0.0f;
    ar_engine->setRunaway(false, 0.0f);
    ar_engine->stopEngine();
    ar_engine->setStarter(false);
    ar_engine->setRPM(0.0f);
    ar_oil_event = 4; // successfully smothered/snuffed!
    return true;
}

void Actor::ResetBrakeThermals()
{
    const float ambC = Math::Clamp(ar_ambient_temp_c, -40.0f, 45.0f);
    for (int i = 0; i < ar_num_wheels; ++i)
    {
        ar_wheels[i].wh_brake_temp_c = ambC;
        ar_wheels[i].wh_brake_steam = 0.0f;
        ar_wheels[i].wh_brake_power_acc = 0.0f;
        ar_wheels[i].wh_disc_warp = 0.0f;
        ar_wheels[i].wh_disc_cracked = false;
    }
    ar_disc_warp_notified = false;
    ar_disc_crack_notified = false;
}

float Actor::GetBrakeFadeFactor(int wheelIdx) const
{
    if (wheelIdx < 0 || wheelIdx >= ar_num_wheels)
        return 1.0f;
    const auto& wh = ar_wheels[wheelIdx];
    if (wh.wh_disc_cracked)
        return 0.04f;
    const float t = wh.wh_brake_temp_c;
    // Below 360 C street/sport pads keep 100% bite; above 360 C pad outgassing fades braking smoothly down to 42%.
    float fade = 1.0f;
    if (t > 360.0f)
    {
        const float u = Math::Clamp((t - 360.0f) / 420.0f, 0.0f, 1.0f);
        fade = 1.0f - 0.58f * u * (0.45f + 0.55f * u);
    }
    // Irreversible thermal disc warping also degrades usable pad contact area
    if (wh.wh_disc_warp > 0.05f)
        fade *= (1.0f - 0.34f * wh.wh_disc_warp);
    return Math::Clamp(fade, 0.04f, 1.0f);
}

float Actor::GetWheelBrakeDiscFactor(int wheelIdx) const
{
    if (wheelIdx < 0 || wheelIdx >= ar_num_wheels)
        return 1.0f;
    const auto& wh = ar_wheels[wheelIdx];
    if (wh.wh_disc_cracked)
        return 0.04f;
    float f = GetBrakeFadeFactor(wheelIdx);
    // Warped rotor causes unmistakable twice-per-revolution braking pulsation (pedal/wheel shudder!)
    if (wh.wh_disc_warp > 0.05f)
    {
        const float pulse = 1.0f - 0.38f * wh.wh_disc_warp * (0.5f + 0.5f * std::sin(wh.wh_net_rp * 2.0f));
        f *= Math::Clamp(pulse, 0.35f, 1.0f);
    }
    return Math::Clamp(f, 0.04f, 1.0f);
}

float Actor::GetMaxDiscWarp() const
{
    float m = 0.0f;
    for (int i = 0; i < ar_num_wheels; ++i)
    {
        if (!ar_wheels[i].wh_is_detached && ar_wheels[i].wh_disc_warp > m)
            m = ar_wheels[i].wh_disc_warp;
    }
    return m;
}

bool Actor::HasCrackedDisc() const
{
    for (int i = 0; i < ar_num_wheels; ++i)
    {
        if (!ar_wheels[i].wh_is_detached && ar_wheels[i].wh_disc_cracked)
            return true;
    }
    return false;
}

float Actor::GetMaxBrakeTempC() const
{
    float m = Math::Clamp(ar_ambient_temp_c, -40.0f, 45.0f);
    for (int i = 0; i < ar_num_wheels; ++i)
    {
        if (!ar_wheels[i].wh_is_detached && ar_wheels[i].wh_brake_temp_c > m)
            m = ar_wheels[i].wh_brake_temp_c;
    }
    return m;
}

float Actor::GetMaxBrakeSteam() const
{
    float m = 0.0f;
    for (int i = 0; i < ar_num_wheels; ++i)
    {
        if (!ar_wheels[i].wh_is_detached && ar_wheels[i].wh_brake_steam > m)
            m = ar_wheels[i].wh_brake_steam;
    }
    return m;
}

void Actor::UpdateBrakeThermals(Collisions* collisions, float dtUpdate, bool hasWater, float waterLine)
{
    if (ar_state != ActorState::LOCAL_SIMULATED || ar_ongoing_reset || ar_num_wheels <= 0 || dtUpdate <= 0.0f)
        return;

    const float ambC = Math::Clamp(ar_ambient_temp_c, -40.0f, 45.0f);
    const float speedMs = GetSpeedMs();
    const float massScale = Math::Clamp(ar_total_mass / 1400.0f, 0.35f, 3.2f);
    const bool hasPools = !ar_winter_mode && collisions && collisions->hasMudWater();
    const bool hasPuddles = !ar_winter_mode && collisions && collisions->weather().puddles > 0.01f;

    for (int i = 0; i < ar_num_wheels; ++i)
    {
        auto& wh = ar_wheels[i];
        if (wh.wh_is_detached || !wh.wh_axis_node_0 || !wh.wh_axis_node_1)
        {
            wh.wh_brake_power_acc = 0.0f;
            wh.wh_brake_steam = 0.0f;
            wh.wh_brake_temp_c += (ambC - wh.wh_brake_temp_c) * (1.0f - std::exp(-0.04f * dtUpdate));
            continue;
        }

        // Effective rotor + caliper thermal mass (J/K): front rotors are slightly heavier (~1.06x) but absorb ~64%
        // of straight-line stopping energy, so front brakes heat hotter and faster than rears under normal braking.
        const float baseCap = m_bike.on ? 220.0f : 520.0f;
        const float cTh = baseCap * massScale * Math::Clamp(0.84f + 0.18f * wh.wh_brake_scale, 0.84f, 1.12f);
        const float dT_heat = (wh.wh_brake_power_acc > 0.0f) ? (wh.wh_brake_power_acc / cTh) : 0.0f;
        wh.wh_brake_power_acc = 0.0f;

        // Per-wheel environmental moisture / quench: water fords, mud pools, rain puddles, snow, and wet road spray.
        const Vector3 hub = 0.5f * (wh.wh_axis_node_0->AbsPosition + wh.wh_axis_node_1->AbsPosition);
        const float r = std::max(wh.wh_radius, 0.14f);
        const float bottom = hub.y - r;
        float quench = 0.0f;

        if (hasWater && waterLine > bottom)
            quench = std::max(quench, Math::Clamp((waterLine - bottom) / std::max(0.14f, r * 0.55f), 0.25f, 1.0f));
        if (hasPools)
        {
            const float deep = collisions->poolOver(hub.x, hub.z, bottom);
            if (deep > 0.01f)
                quench = std::max(quench, Math::Clamp(deep / 0.12f, 0.35f, 1.0f));
        }

        // Inspect surface under wheel (snow / puddles)
        const ground_model_t* gm = nullptr;
        for (int j = 0; j < wh.wh_num_nodes; ++j)
        {
            const node_t* n = wh.wh_nodes[j];
            if (!n || !n->nd_last_collision_gm || !(n->nd_has_ground_contact || n->nd_has_mesh_contact))
                continue;
            if (n->nd_last_collision_gm == &ar_submesh_ground_model)
                continue;
            gm = n->nd_last_collision_gm;
            if (gm->winter_class != 0 || gm->fx_type == Collisions::FX_HARD)
                break;
        }

        if (gm)
        {
            if (hasPuddles)
            {
                const bool soft = (gm->fx_type != Collisions::FX_HARD);
                const float pWater = collisions->weather().puddle(hub.x, hub.z, soft) * (std::strstr(gm->name, "grass") ? 0.4f : 1.0f);
                if (pWater > 0.03f)
                    quench = std::max(quench, pWater * Math::Clamp((speedMs + 1.0f) / 6.0f, 0.35f, 1.0f));
            }
            if (gm->winter_class != 0 || std::strstr(gm->name, "snow") != nullptr)
                quench = std::max(quench, 0.45f * Math::Clamp((speedMs + 1.0f) / 8.0f, 0.30f, 1.0f));
        }
        if (ar_weather_wet > 0.05f && speedMs > 1.5f)
            quench = std::max(quench, ar_weather_wet * 0.24f * Math::Clamp(speedMs / 16.0f, 0.15f, 1.0f));
        if (ar_weather_rain > 0.10f && ar_open_sky > 0.20f)
            quench = std::max(quench, ar_weather_rain * 0.10f * ar_open_sky);

        // Air convection (faster at speed & in freezing air) + thermal radiation at glow temps + water/snow quench.
        const float deltaT = wh.wh_brake_temp_c - ambC;
        const float radBoost = (wh.wh_brake_temp_c > 300.0f) ? (0.000045f * (wh.wh_brake_temp_c - 300.0f)) : 0.0f;
        const float airCoolRate = 0.014f + 0.0034f * std::min(speedMs, 45.0f) + radBoost;
        const float waterCoolRate = quench * 0.58f;
        const float rate = (deltaT > 0.0f) ? (airCoolRate + waterCoolRate) : 0.05f;
        const float prevTempC = wh.wh_brake_temp_c;
        const float dT_cool = deltaT * (1.0f - std::exp(-rate * dtUpdate));
        wh.wh_brake_temp_c = Math::Clamp(wh.wh_brake_temp_c + dT_heat - dT_cool, ambC, 850.0f);

        // Irreversible brake rotor warping & cracking:
        // 1) Prolonged extreme overheat (>560 C) softens & distorts cast-iron/steel rotor slowly.
        // 2) Thermal quench shock: plunging glowing rotors (>420 C) into puddles, water, or deep snow warps rapidly!
        // 3) Extreme warp (>=0.92) under continued red-hot stress or cold-water quench cracks/shatters the disc!
        if (wh.wh_braking != WheelBraking::NONE)
        {
            float warpAdd = 0.0f;
            if (prevTempC > 560.0f)
                warpAdd += dtUpdate * 0.022f * Math::Clamp((prevTempC - 560.0f) / 220.0f, 0.0f, 1.3f);
            if (prevTempC > 420.0f && quench > 0.18f)
                warpAdd += dtUpdate * 0.24f * quench * Math::Clamp((prevTempC - 420.0f) / 250.0f, 0.0f, 1.4f);
            if (warpAdd > 0.0f)
            {
                wh.wh_disc_warp = Math::Clamp(wh.wh_disc_warp + warpAdd, 0.0f, 1.0f);
                if (wh.wh_disc_warp >= 0.35f && !ar_disc_warp_notified)
                {
                    ar_disc_warp_notified = true;
                    if (ar_brake_fail_event == 0) ar_brake_fail_event = 4; // disc warped
                }
                if (wh.wh_disc_warp >= 0.92f && !wh.wh_disc_cracked && (prevTempC > 640.0f || quench > 0.35f))
                {
                    wh.wh_disc_cracked = true;
                    wh.wh_disc_warp = 1.0f;
                    if (!ar_disc_crack_notified)
                    {
                        ar_disc_crack_notified = true;
                        ar_brake_fail_event = 5; // disc cracked / brake lost on wheel
                    }
                }
            }
        }

        const float targetSteam = (quench > 0.02f && wh.wh_brake_temp_c > 115.0f)
            ? Math::Clamp((wh.wh_brake_temp_c - 115.0f) / 260.0f, 0.0f, 1.0f) * Math::Clamp(quench * 1.45f, 0.0f, 1.0f)
            : 0.0f;
        const float steamAlpha = Math::Clamp(dtUpdate * (targetSteam > wh.wh_brake_steam ? 10.0f : 3.5f), 0.0f, 1.0f);
        wh.wh_brake_steam += (targetSteam - wh.wh_brake_steam) * steamAlpha;
    }
}

namespace {
bool ContainsAsciiCI(const char* hay, const char* needle)
{
    if (!hay || !needle || !*needle)
        return false;
    for (const char* p = hay; *p; ++p)
    {
        const char* a = p;
        const char* b = needle;
        while (*a && *b && std::tolower(static_cast<unsigned char>(*a)) == std::tolower(static_cast<unsigned char>(*b)))
        {
            ++a;
            ++b;
        }
        if (!*b)
            return true;
    }
    return false;
}

// Fraction of tyre contact slip work that actually heats the rubber tread vs shearing soil/grass/gravel/snow.
// Dry asphalt/concrete = 1.00; loose grass/dirt/gravel absorb 70-85% into turf/soil; snow/mud/water barely heat at all.
float GetSurfaceTyreHeatFactor(const ground_model_t* gm, bool winterMode, float weatherWet, float wetCool)
{
    if (wetCool >= 0.45f)
        return 0.08f;
    if (!gm)
    {
        if (winterMode)
            return 0.10f;
        const float wetMul = Math::Clamp(1.0f - std::max(weatherWet * 0.55f, wetCool * 0.80f), 0.25f, 1.0f);
        return 1.00f * wetMul;
    }
    const char* gname = gm->name;
    if (gm->winter_class != 0 || ContainsAsciiCI(gname, "snow") || ContainsAsciiCI(gname, "ice"))
        return 0.06f;
    if (gm->fluid_density > 0.1f || ContainsAsciiCI(gname, "mud") || gm->fx_type == Collisions::FX_CLUMPY)
        return 0.08f;
    if (ContainsAsciiCI(gname, "grass") || ContainsAsciiCI(gname, "turf") || ContainsAsciiCI(gname, "meadow") || ContainsAsciiCI(gname, "field"))
        return 0.13f;
    if (ContainsAsciiCI(gname, "dirt") || ContainsAsciiCI(gname, "earth") || ContainsAsciiCI(gname, "soil") || ContainsAsciiCI(gname, "sand"))
        return 0.19f;
    if (ContainsAsciiCI(gname, "gravel") || gm->fx_type == Collisions::FX_DUSTY)
        return 0.25f;
    if (ContainsAsciiCI(gname, "metal"))
        return 0.55f;
    if (ContainsAsciiCI(gname, "rock"))
        return 0.75f;
    // Hard paved surface (asphalt, concrete, FX_HARD)
    const float wetMul = Math::Clamp(1.0f - std::max(weatherWet * 0.55f, wetCool * 0.80f), 0.22f, 1.0f);
    return 1.00f * wetMul;
}
} // namespace

bool Actor::IsSportDriftTyre() const
{
    static const char* const kSportTokens[] = {
        "drift", "clubsport", "race", "racing", "track", "slick", "rally", "_gt", " gt", "_sport", " sport"
    };
    const char* fn = ar_filename.c_str();
    const char* dn = ar_design_name.c_str();
    for (const char* tok : kSportTokens)
    {
        if (ContainsAsciiCI(fn, tok) || ContainsAsciiCI(dn, tok))
            return true;
    }
    return false;
}

bool Actor::IsHeavyOffroadTyre() const
{
    if (ar_total_mass >= 2500.0f)
        return true;
    static const char* const kHeavyTokens[] = {
        "offroad", "crawler", "mud", "4x4", "uaz", "buhanka", "ural", "kamaz", "zil"
    };
    const char* fn = ar_filename.c_str();
    const char* dn = ar_design_name.c_str();
    for (const char* tok : kHeavyTokens)
    {
        if (ContainsAsciiCI(fn, tok) || ContainsAsciiCI(dn, tok))
            return true;
    }
    return false;
}

void Actor::ResetTyreThermals(bool exactAmbient)
{
    const float ambC = Math::Clamp(ar_ambient_temp_c, -40.0f, 45.0f);
    const float startC = exactAmbient ? ambC : Math::Clamp(ambC + 6.0f, -35.0f, 48.0f);
    for (int i = 0; i < ar_num_wheels; ++i)
    {
        auto& wh = ar_wheels[i];
        wh.wh_tyre_temp_c = startC;
        wh.wh_tyre_wear = 0.0f;
        wh.wh_tyre_slip_acc = 0.0f;
        if (wh.wh_base_axle_grip > 0.0f)
        {
            for (int k = 0; k < wh.wh_num_nodes; ++k)
                if (wh.wh_nodes[k] && wh.wh_nodes[k]->nd_tyre_node)
                    wh.wh_nodes[k]->nd_axle_grip = wh.wh_base_axle_grip;
        }
    }
}

float Actor::GetTyreTempGripFactor(int wheelIdx) const
{
    if (wheelIdx < 0 || wheelIdx >= ar_num_wheels)
        return 1.0f;
    const float t = ar_wheels[wheelIdx].wh_tyre_temp_c;
    const bool isWinterTyre = (m_tyre_kind == TYRE_WINTER || m_tyre_kind == TYRE_STUDDED);
    const bool isSportDrift = !isWinterTyre && IsSportDriftTyre();

    // Cold rubber (< 30 C): winter compounds stay supple; sport/drift tyres prefer warmth before peaking.
    if (t < 30.0f)
    {
        const float u = Math::Clamp((30.0f - t) / 50.0f, 0.0f, 1.0f);
        const float coldLoss = isWinterTyre ? 0.05f : (isSportDrift ? 0.14f : 0.12f);
        return 1.0f - u * coldLoss;
    }
    if (isSportDrift)
    {
        // High-temp drift/track compound: wide 30..135 C operating window (peaks +7% around 82 C), resists greasing up!
        if (t <= 135.0f)
        {
            const float u = 1.0f - std::fabs(t - 82.0f) / 55.0f;
            return 1.0f + 0.07f * Math::Clamp(u, 0.0f, 1.0f);
        }
        const float over = Math::Clamp((t - 135.0f) / 85.0f, 0.0f, 1.0f);
        return 1.0f - 0.24f * over * (0.45f + 0.55f * over);
    }
    // Street/offroad operating window (30..95 C): warm rubber peaks at +6% grip around 68 C.
    if (t <= 95.0f)
    {
        const float u = 1.0f - std::fabs(t - 68.0f) / 38.0f;
        return 1.0f + 0.06f * Math::Clamp(u, 0.0f, 1.0f);
    }
    // Overheating street tread (> 95..175 C): blistering tread gradually loses grip down to 0.72.
    const float over = Math::Clamp((t - 95.0f) / 80.0f, 0.0f, 1.0f);
    return 1.0f - 0.28f * over * (0.45f + 0.55f * over);
}

float Actor::GetMaxTyreTempC() const
{
    float m = Math::Clamp(ar_ambient_temp_c, -40.0f, 45.0f);
    for (int i = 0; i < ar_num_wheels; ++i)
    {
        if (!ar_wheels[i].wh_is_detached && ar_wheels[i].wh_tyre_temp_c > m)
            m = ar_wheels[i].wh_tyre_temp_c;
    }
    return m;
}

void Actor::UpdateTyreThermals(Collisions* collisions, float dtUpdate, bool hasWater, float waterLine)
{
    if (ar_state != ActorState::LOCAL_SIMULATED || ar_ongoing_reset || ar_num_wheels <= 0 || dtUpdate <= 0.0f)
        return;

    const float ambC = Math::Clamp(ar_ambient_temp_c, -40.0f, 45.0f);
    const float speedMs = GetSpeedMs();
    const float massScale = Math::Clamp(ar_total_mass / 1400.0f, 0.35f, 2.8f);
    const bool hasPools = !ar_winter_mode && collisions && collisions->hasMudWater();
    const bool hasPuddles = !ar_winter_mode && collisions && collisions->weather().puddles > 0.01f;
    const bool isSportDrift = (m_tyre_kind != TYRE_WINTER && m_tyre_kind != TYRE_STUDDED) && IsSportDriftTyre();
    const bool isHeavyOffroad = IsHeavyOffroadTyre();
    const float compCapScale = isSportDrift ? 1.65f : (isHeavyOffroad ? 1.45f : 1.0f);
    const float wearStartC = isSportDrift ? 195.0f : (isHeavyOffroad ? 172.0f : 160.0f);
    const float wearRateScale = isSportDrift ? 0.014f : (isHeavyOffroad ? 0.024f : 0.036f);
    const float maxTyreC = isSportDrift ? 235.0f : 215.0f;

    for (int i = 0; i < ar_num_wheels; ++i)
    {
        auto& wh = ar_wheels[i];
        if (wh.wh_base_axle_grip < 0.0f)
        {
            wh.wh_base_axle_grip = 1.0f;
            for (int k = 0; k < wh.wh_num_nodes; ++k)
            {
                if (wh.wh_nodes[k] && wh.wh_nodes[k]->nd_tyre_node)
                {
                    wh.wh_base_axle_grip = wh.wh_nodes[k]->nd_axle_grip;
                    break;
                }
            }
        }
        if (wh.wh_is_detached || !wh.wh_axis_node_0 || !wh.wh_axis_node_1)
        {
            wh.wh_tyre_slip_acc = 0.0f;
            wh.wh_tyre_temp_c += (ambC - wh.wh_tyre_temp_c) * (1.0f - std::exp(-0.03f * dtUpdate));
            continue;
        }

        // Inspect contact surface under this wheel (prioritize active contact; fall back to last ground model so bumps on grass don't read as asphalt)
        const ground_model_t* gm = nullptr;
        const ground_model_t* lastGm = nullptr;
        for (int j = 0; j < wh.wh_num_nodes; ++j)
        {
            const node_t* n = wh.wh_nodes[j];
            if (!n || !n->nd_last_collision_gm || n->nd_last_collision_gm == &ar_submesh_ground_model)
                continue;
            if (!lastGm)
                lastGm = n->nd_last_collision_gm;
            if (n->nd_has_ground_contact || n->nd_has_mesh_contact)
            {
                gm = n->nd_last_collision_gm;
                if (gm->winter_class != 0 || gm->fx_type != Collisions::FX_HARD)
                    break;
            }
        }
        if (!gm)
            gm = lastGm;

        // Environmental cooling (air convection + water/puddle/snow/rain quench)
        const Vector3 hub = 0.5f * (wh.wh_axis_node_0->AbsPosition + wh.wh_axis_node_1->AbsPosition);
        const float r = std::max(wh.wh_radius, 0.14f);
        const float bottom = hub.y - r;
        float wetCool = 0.0f;
        if (hasWater && waterLine > bottom)
            wetCool = std::max(wetCool, Math::Clamp((waterLine - bottom) / std::max(0.14f, r * 0.5f), 0.30f, 1.0f));
        if (hasPools && collisions->poolOver(hub.x, hub.z, bottom) > 0.01f)
            wetCool = std::max(wetCool, 0.85f);
        if (hasPuddles && collisions->weather().puddle(hub.x, hub.z, gm && gm->fx_type != Collisions::FX_HARD) > 0.04f)
            wetCool = std::max(wetCool, 0.55f);
        if (gm && (gm->winter_class != 0 || ContainsAsciiCI(gm->name, "snow") || ContainsAsciiCI(gm->name, "ice")))
            wetCool = std::max(wetCool, 0.45f);
        if (ar_winter_mode && collisions && collisions->snowField().active() && collisions->snowField().fresh(hub.x, hub.z) > 0.03f)
            wetCool = std::max(wetCool, 0.50f);
        if (ar_weather_wet > 0.05f && speedMs > 1.5f)
            wetCool = std::max(wetCool, ar_weather_wet * 0.25f);

        // Realistic surface-weighted tyre tread thermal capacity (J/K):
        // Street tyres require ~20-35s of sustained smoky asphalt burnout to blow out;
        // drift/sport tyres reach a natural thermal equilibrium (~110-150 C) during linked drifting on concrete/asphalt;
        // sliding on grass/dirt/gravel dumps most slip energy into tearing up turf/soil.
        const float surfHeat = GetSurfaceTyreHeatFactor(gm, ar_winter_mode, ar_weather_wet, wetCool);
        const float tyreCap = (m_bike.on ? 1050.0f : 2350.0f) * massScale * compCapScale;
        float dT_heat = (wh.wh_tyre_slip_acc > 0.0f) ? ((wh.wh_tyre_slip_acc * surfHeat) / tyreCap) : 0.0f;
        wh.wh_tyre_slip_acc = 0.0f;

        // Gentle rolling hysteresis warms cold tyres smoothly into the optimal window (~55-64 C) at road speed.
        if (speedMs > 2.0f && wh.wh_tyre_temp_c < 64.0f)
            dT_heat += 0.036f * std::min(speedMs, 42.0f) * Math::Clamp((64.0f - wh.wh_tyre_temp_c) / 38.0f, 0.0f, 1.0f) * dtUpdate;

        // Radiant heat soak from glowing brake rotors into the tyre bead/carcass.
        if (wh.wh_brake_temp_c > 340.0f && wh.wh_tyre_temp_c < 130.0f)
            dT_heat += (wh.wh_brake_temp_c - 340.0f) * 0.006f * dtUpdate;

        const float deltaT = wh.wh_tyre_temp_c - ambC;
        // Air convection from vehicle speed + spinning tread pumping air + high-temp smoke/radiation dissipation
        const float spinAir = std::min(std::fabs(wh.wh_speed), 40.0f);
        const float hotRad = (wh.wh_tyre_temp_c > 95.0f) ? (0.00028f * (wh.wh_tyre_temp_c - 95.0f)) : 0.0f;
        const float coolRate = 0.015f + 0.0020f * std::min(speedMs, 45.0f) + 0.0014f * spinAir + hotRad + wetCool * 0.40f;
        const float dT_cool = deltaT * (1.0f - std::exp(-coolRate * dtUpdate));
        wh.wh_tyre_temp_c = Math::Clamp(wh.wh_tyre_temp_c + dT_heat - dT_cool, ambC, maxTyreC);

        // Sustained severe overheat carcass wear -> blowout (street >155 C, heavy >170 C, drift/track >190 C).
        const bool isFlat = (static_cast<size_t>(i) < ar_wheel_punctured.size()) && ar_wheel_punctured[static_cast<size_t>(i)];
        if (!isFlat && wh.wh_tyre_temp_c > wearStartC)
        {
            const float over = (wh.wh_tyre_temp_c - wearStartC) / 35.0f;
            wh.wh_tyre_wear = std::min(1.0f, wh.wh_tyre_wear + over * over * wearRateScale * dtUpdate);
            if (wh.wh_tyre_wear >= 1.0f)
                ShredWheel(i);
        }

        // Apply thermal grip scaling to FULL-mode tyre nodes (zero overhead inside 2 kHz loop!)
        const float gripMul = GetTyreTempGripFactor(i);
        const float targetGrip = wh.wh_base_axle_grip * gripMul;
        for (int k = 0; k < wh.wh_num_nodes; ++k)
        {
            if (wh.wh_nodes[k] && wh.wh_nodes[k]->nd_tyre_node)
                wh.wh_nodes[k]->nd_axle_grip = targetGrip;
        }
    }
}

void Actor::AssignBrakeCircuits()
{
    if (ar_num_wheels <= 0 || !ar_nodes)
        return;
    if (ar_num_wheels <= 2)
    {
        for (int i = 0; i < ar_num_wheels; ++i)
            ar_wheels[i].wh_brake_circuit = static_cast<uint8_t>(i & 1);
        return;
    }
    // Classify wheels into authentic diagonal dual circuits (0 = FL+RR, 1 = FR+RL)
    Vector3 fwd = GetDirection();
    if (fwd.squaredLength() < 1e-4f) fwd = Vector3(-1, 0, 0);
    fwd.normalise();
    Vector3 up = GetUp();
    if (up.squaredLength() < 1e-4f) up = Vector3::UNIT_Y;
    up.normalise();
    Vector3 right = fwd.crossProduct(up);
    if (right.squaredLength() < 1e-4f) right = Vector3::UNIT_Z;
    right.normalise();

    Vector3 avgHub = Vector3::ZERO;
    int validCnt = 0;
    for (int i = 0; i < ar_num_wheels; ++i)
    {
        const auto& wh = ar_wheels[i];
        if (wh.wh_axis_node_0 && wh.wh_axis_node_1)
        {
            avgHub += 0.5f * (wh.wh_axis_node_0->AbsPosition + wh.wh_axis_node_1->AbsPosition);
            validCnt++;
        }
    }
    if (validCnt > 0) avgHub /= static_cast<float>(validCnt);

    for (int i = 0; i < ar_num_wheels; ++i)
    {
        const auto& wh = ar_wheels[i];
        if (wh.wh_axis_node_0 && wh.wh_axis_node_1)
        {
            const Vector3 rel = 0.5f * (wh.wh_axis_node_0->AbsPosition + wh.wh_axis_node_1->AbsPosition) - avgHub;
            const bool isFront = (rel.dotProduct(fwd) >= 0.0f);
            const bool isRight = (rel.dotProduct(right) >= 0.0f);
            // Diagonal split: Circuit 0 = FL + RR (isFront != isRight), Circuit 1 = FR + RL (isFront == isRight)
            ar_wheels[i].wh_brake_circuit = (isFront != isRight) ? 0 : 1;
        }
        else
        {
            ar_wheels[i].wh_brake_circuit = static_cast<uint8_t>(i & 1);
        }
    }
}

void Actor::ResetBrakeHydraulics()
{
    for (int c = 0; c < 2; ++c)
    {
        ar_brake_circuit_damage[c] = 0.0f;
        ar_brake_circuit_fluid[c] = 1.0f;
        ar_brake_circuit_pressure[c] = 1.0f;
        ar_brake_circuit_leak_wheel[c] = -1;
        ar_brake_circuit_empty_notified[c] = false;
    }
    ar_handbrake_cable_snapped = false;
    ar_brake_line_damage = 0.0f;
    ar_brake_fluid_level = 1.0f;
    ar_brake_line_pressure = 1.0f;
    ar_brake_leak_wheel = -1;
    ar_brake_fail_event = 0;
    ar_brake_leak_notified = false;
    ar_brake_empty_notified = false;
    AssignBrakeCircuits();
}

float Actor::GetBrakeHydraulicFactor(int wheelIdx) const
{
    // True dual-circuit hydraulics: an emptied circuit drops all the way to 0.0f (zero pedal braking on that circuit!).
    // If ONE circuit fails, the intact diagonal still delivers 100% on its 2 wheels (~50% overall + pull).
    // If BOTH circuits fail, foot brake hits 0.0% — leaving only mechanical handbrake & engine braking!
    float f = 1.0f;
    float refTemp = GetMaxBrakeTempC();
    if (wheelIdx >= 0 && wheelIdx < ar_num_wheels)
    {
        const uint8_t c = (ar_wheels[wheelIdx].wh_brake_circuit < 2) ? ar_wheels[wheelIdx].wh_brake_circuit : 0;
        f = Math::Clamp(ar_brake_circuit_pressure[c], 0.0f, 1.0f);
        refTemp = ar_wheels[wheelIdx].wh_brake_temp_c;
    }
    else
    {
        f = Math::Clamp(0.5f * (ar_brake_circuit_pressure[0] + ar_brake_circuit_pressure[1]), 0.0f, 1.0f);
    }
    if (f <= 0.001f)
        return 0.0f;
    if (refTemp > 560.0f)
    {
        const float boil = Math::Clamp((refTemp - 560.0f) / 160.0f, 0.0f, 1.0f);
        f *= (1.0f - 0.52f * boil);
    }
    if (ar_ambient_temp_c < -15.0f && refTemp < 5.0f)
    {
        const float chill = Math::Clamp((-15.0f - ar_ambient_temp_c) / 25.0f, 0.0f, 1.0f);
        f *= (1.0f - 0.08f * chill);
    }
    return Math::Clamp(f, 0.0f, 1.0f);
}

Ogre::Vector3 Actor::GetBrakeLeakPosition(int circuit) const
{
    int lw = ar_brake_leak_wheel;
    if (circuit == 0 || circuit == 1)
        lw = ar_brake_circuit_leak_wheel[circuit];
    if (lw >= 0 && lw < ar_num_wheels)
    {
        const auto& wh = ar_wheels[lw];
        if (wh.wh_axis_node_0 && wh.wh_axis_node_1)
            return 0.5f * (wh.wh_axis_node_0->AbsPosition + wh.wh_axis_node_1->AbsPosition) - Ogre::Vector3(0.0f, 0.12f, 0.0f);
    }
    return GetOilSumpPosition();
}

void Actor::UpdateBrakeHydraulics(float dtUpdate)
{
    if (ar_state != ActorState::LOCAL_SIMULATED || ar_ongoing_reset || !HasHydraulicBrakes() || dtUpdate <= 0.0f)
        return;

    // 1. Detect per-circuit hydraulic line rupture from detached braked wheels, deformed wheel-hub beams, or frontal master-cylinder crush.
    for (int i = 0; i < ar_num_wheels; ++i)
    {
        if (ar_wheels[i].wh_is_detached && ar_wheels[i].wh_braking != WheelBraking::NONE)
        {
            const uint8_t c = (ar_wheels[i].wh_brake_circuit < 2) ? ar_wheels[i].wh_brake_circuit : 0;
            ar_brake_circuit_damage[c] = std::max(ar_brake_circuit_damage[c], 0.92f);
            if (ar_brake_circuit_leak_wheel[c] < 0) ar_brake_circuit_leak_wheel[c] = i;
        }
    }

    // Check physical beam damage on braked wheel hubs (brake hose/caliper line crush during hard impacts!)
    if (ar_beams && ar_num_beams > 0)
    {
        for (int i = 0; i < ar_num_wheels; ++i)
        {
            const auto& wh = ar_wheels[i];
            if (wh.wh_braking == WheelBraking::NONE || !wh.wh_axis_node_0 || !wh.wh_axis_node_1)
                continue;
            const uint8_t c = (wh.wh_brake_circuit < 2) ? wh.wh_brake_circuit : 0;
            if (ar_brake_circuit_damage[c] >= 0.85f)
                continue;
            const int n0 = wh.wh_axis_node_0->pos;
            const int n1 = wh.wh_axis_node_1->pos;
            float hubScore = 0.0f;
            for (int bi = 0; bi < ar_num_beams; ++bi)
            {
                const beam_t& b = ar_beams[bi];
                if (!b.p1 || !b.p2) continue;
                if (b.p1->pos != n0 && b.p2->pos != n0 && b.p1->pos != n1 && b.p2->pos != n1)
                    continue;
                if (b.bm_broken)
                    hubScore += 0.45f;
                else if (b.refL > 1e-4f)
                {
                    const float strain = std::fabs(b.L - b.refL) / b.refL;
                    if (strain > 0.045f)
                        hubScore += std::min(0.40f, (strain - 0.045f) * 3.6f);
                }
            }
            if (hubScore > 0.24f)
            {
                const float wheelLineDmg = Math::Clamp((hubScore - 0.18f) * 1.15f, 0.22f, 0.90f);
                if (wheelLineDmg > ar_brake_circuit_damage[c])
                {
                    ar_brake_circuit_damage[c] = wheelLineDmg;
                    ar_brake_circuit_leak_wheel[c] = i;
                }
            }
        }
    }

    // Severe frontal/engine-bay crush can rupture the master cylinder / ABS pump / front hardlines.
    const float radOver = (ar_radiator_damage > 0.11f)
        ? Math::Clamp((ar_radiator_damage - 0.08f) * 2.8f, 0.0f, 1.0f)
        : 0.0f;
    const float engOver = (ar_engine_damage > 0.18f)
        ? Math::Clamp((ar_engine_damage - 0.14f) * 2.2f, 0.0f, 1.0f)
        : 0.0f;
    const float crushDmg = std::max(radOver, engOver) * 0.92f;
    if (crushDmg > 0.12f)
    {
        ar_brake_circuit_damage[0] = std::max(ar_brake_circuit_damage[0], crushDmg);
        // Heavy frontal impact (>0.45) breaches master cylinder / both circuits -> risk of total 0% brake loss!
        if (crushDmg > 0.45f)
            ar_brake_circuit_damage[1] = std::max(ar_brake_circuit_damage[1], Math::Clamp((crushDmg - 0.35f) * 1.55f, 0.0f, 1.0f));
    }

    // 2. Drain each ruptured circuit independently (cold air thickens fluid; pumping pedal forces fluid out fast!)
    const float ambC = Math::Clamp(ar_ambient_temp_c, -40.0f, 45.0f);
    const float coldVisc = (ambC < -5.0f)
        ? (1.0f - 0.35f * Math::Clamp((-5.0f - ambC) / 30.0f, 0.0f, 1.0f))
        : 1.0f;

    for (int c = 0; c < 2; ++c)
    {
        if (ar_brake_circuit_damage[c] > 0.12f)
        {
            if (!ar_brake_leak_notified)
            {
                ar_brake_leak_notified = true;
                if (ar_brake_fail_event == 0) ar_brake_fail_event = 1;
            }
            if (ar_brake_circuit_fluid[c] > 0.0f)
            {
                const float passiveDrip = 0.012f * ar_brake_circuit_damage[c];
                const float pedalPump = 0.28f * ar_brake_circuit_damage[c] * Math::Clamp(ar_brake, 0.0f, 1.0f);
                ar_brake_circuit_fluid[c] = std::max(0.0f, ar_brake_circuit_fluid[c] - (passiveDrip + pedalPump) * coldVisc * dtUpdate);
            }
        }
        // True zero floor: an empty circuit drops all the way to 0.00 pressure!
        const float targetP = (ar_brake_circuit_fluid[c] <= 0.005f)
            ? 0.0f
            : Math::Clamp(std::pow(ar_brake_circuit_fluid[c], 0.72f) * (1.0f - 0.42f * ar_brake_circuit_damage[c]), 0.0f, 1.0f);
        ar_brake_circuit_pressure[c] += (targetP - ar_brake_circuit_pressure[c]) * (1.0f - std::exp(-6.0f * dtUpdate));
        if (ar_brake_circuit_pressure[c] < 0.008f && targetP <= 0.001f)
            ar_brake_circuit_pressure[c] = 0.0f;

        if (ar_brake_circuit_fluid[c] <= 0.03f && ar_brake_circuit_damage[c] > 0.12f && !ar_brake_circuit_empty_notified[c])
        {
            ar_brake_circuit_empty_notified[c] = true;
            const bool bothEmpty = (ar_brake_circuit_fluid[0] <= 0.03f && ar_brake_circuit_fluid[1] <= 0.03f);
            if (bothEmpty)
            {
                ar_brake_empty_notified = true;
                ar_brake_fail_event = 2; // total foot brake failure (0%)
            }
            else if (ar_brake_fail_event == 0)
            {
                ar_brake_fail_event = 3; // single circuit lost (~50% braking left)
            }
        }
    }

    // 3. Mirror aggregates for backward-compatible HUD/telemetry
    ar_brake_line_damage = std::max(ar_brake_circuit_damage[0], ar_brake_circuit_damage[1]);
    ar_brake_fluid_level = 0.5f * (ar_brake_circuit_fluid[0] + ar_brake_circuit_fluid[1]);
    ar_brake_line_pressure = 0.5f * (ar_brake_circuit_pressure[0] + ar_brake_circuit_pressure[1]);
    ar_brake_leak_wheel = (ar_brake_circuit_damage[0] >= ar_brake_circuit_damage[1])
        ? ar_brake_circuit_leak_wheel[0]
        : ar_brake_circuit_leak_wheel[1];
}

void Actor::ResetBattery()
{
    ar_battery_charge = 1.0f;
    ar_battery_health = 1.0f;
    ar_battery_temp_c = Math::Clamp(ar_ambient_temp_c, -40.0f, 45.0f);
    ar_battery_dead = false;
    ar_battery_thermal_cutoff = false;
    ar_battery_jump_bypass = false;
    ar_battery_low_notified = false;
    ar_battery_dead_notified = false;
    ar_battery_overheat_notified = false;
    ar_battery_cutoff_notified = false;
    ar_battery_event = 0;
    if (ar_engine)
        ar_engine->setBatteryCrankFactor(1.0f);
}

float Actor::GetBatteryVoltage() const
{
    if (!ar_engine || ar_exploded)
        return 0.0f;
    const bool isEv = ar_engine->isElectric();
    if (ar_battery_dead || ar_battery_health <= 0.05f)
    {
        if (!isEv && ar_engine->isRunning() && ar_engine_damage < 0.85f)
            return 13.6f * (1.0f - 0.3f * ar_engine_damage);
        return 0.0f;
    }
    if (!isEv && ar_engine->isRunning() && ar_engine_damage < 0.78f)
    {
        const float rpmFrac = Math::Clamp(ar_engine->getRPM() / std::max(1.0f, ar_engine->getIdleRPM()), 0.5f, 1.3f);
        return Math::Clamp(13.2f + 1.1f * Math::Clamp(rpmFrac, 0.5f, 1.0f) - 0.8f * ar_engine_damage, 12.2f, 14.4f);
    }
    // Resting voltage curve (10.4V deeply discharged .. 12.7V full)
    float v = 10.4f + 2.3f * Math::Clamp(ar_battery_charge, 0.0f, 1.0f);
    if (!isEv && ar_engine->isStarterActive())
        v -= 1.8f + 1.1f * (1.0f - ar_battery_charge);
    return Math::Clamp(v, 0.0f, 14.5f);
}

float Actor::GetBatteryCrankFactor() const
{
    if (!ar_engine || ar_exploded || ar_battery_dead || ar_battery_charge <= 0.03f || ar_battery_health <= 0.08f)
        return 0.0f;
    // Cold sub-zero temperatures reduce chemical output authentically
    const float ambC = Math::Clamp(ar_ambient_temp_c, -40.0f, 45.0f);
    const float coldMul = (ambC < -5.0f)
        ? (1.0f - 0.38f * Math::Clamp((-5.0f - ambC) / 35.0f, 0.0f, 1.0f))
        : 1.0f;
    return Math::Clamp(GetBatteryChargeFactor() * coldMul, 0.0f, 1.0f);
}

float Actor::GetBatteryChargeFactor() const
{
    const float socMul = Math::Clamp(0.28f + 0.72f * std::pow(ar_battery_charge, 0.72f), 0.15f, 1.0f);
    return Math::Clamp(socMul * ar_battery_health, 0.0f, 1.0f);
}

float Actor::GetLightVoltageScale() const
{
    if (!HasLightPower())
        return 0.0f;
    if (!ar_engine)
        return 1.0f;
    if (!ar_engine->isElectric() && ar_engine->isRunning() && ar_engine_damage < 0.80f)
        return 1.0f;
    float s = Math::Clamp(0.40f + 0.60f * std::pow(ar_battery_charge, 0.65f), 0.35f, 1.0f);
    if (!ar_engine->isElectric() && ar_engine->isStarterActive())
        s *= 0.62f; // classic headlight dim while starter cranks!
    return s;
}

void Actor::UpdateBattery(float dtUpdate)
{
    if (ar_state != ActorState::LOCAL_SIMULATED || ar_ongoing_reset || !ar_engine || dtUpdate <= 0.0f)
        return;

    const bool isEv = ar_engine->isElectric();
    const bool running = ar_engine->isRunning();
    const bool contact = ar_engine->hasContact();
    const bool cranking = ar_engine->isStarterActive();
    const float ambC = Math::Clamp(ar_ambient_temp_c, -40.0f, 45.0f);
    const float coldDrainMul = (ambC < 0.0f)
        ? (1.0f + 0.75f * Math::Clamp(-ambC / 35.0f, 0.0f, 1.0f))
        : 1.0f;

    // 1. Water submersion short-circuit (for EVs measure at chassis/deck center, not nonexistent front engine bay!)
    const Vector3 battPos = isEv ? GetPosition() : GetEngineBayPosition();
    const float bayWater = GetWaterDepthAt(battPos);
    if (bayWater > 0.16f && !ar_battery_dead)
    {
        const float sub = Math::Clamp((bayWater - 0.16f) / 0.45f, 0.25f, 1.5f);
        ar_battery_charge = std::max(0.0f, ar_battery_charge - 0.22f * sub * dtUpdate);
        ar_battery_health = std::max(0.0f, ar_battery_health - 0.14f * sub * dtUpdate);
        if ((ar_battery_charge <= 0.04f || ar_battery_health <= 0.10f) && !ar_battery_dead_notified)
        {
            ar_battery_dead = true;
            ar_battery_dead_notified = true;
            ar_battery_event = 3; // water short!
        }
    }

    // 2. Extreme frontal engine-block crush can sever ICE battery terminal (unless freshly jump-started).
    //    A punctured radiator alone must NOT kill the 12V battery so rear hazards & taillights keep working after a front wall hit!
    if (!isEv && !ar_battery_jump_bypass && ar_engine_damage > 0.86f)
    {
        const float targetHealth = Math::Clamp(1.0f - (ar_engine_damage - 0.84f) * 5.0f, 0.20f, 1.0f);
        if (targetHealth < ar_battery_health)
            ar_battery_health = targetHealth;
        if (ar_battery_charge > ar_battery_health)
            ar_battery_charge = ar_battery_health;
    }

    // 3. Normal electrical load vs alternator charging (ICE) or traction discharge + regen (EV)
    if (!ar_battery_dead)
    {
        if (isEv)
        {
            float drain = 0.0f;
            if (contact)
            {
                drain += 0.00025f; // controller idle draw
                if (ar_headlight_mode >= 2) drain += 0.0014f;
                else if (ar_headlight_mode == 1 || ar_headlights_on) drain += 0.0008f;
                if (ar_radio_load_on) drain += 0.00035f; // in-car audio draw
                if (running)
                {
                    const float thr = Math::Clamp(ar_engine->getAcc(), 0.0f, 1.0f);
                    const float rpmFrac = Math::Clamp(ar_engine->getRPM() / std::max(500.0f, ar_engine->getShiftUpRPM()), 0.0f, 1.2f);
                    // ~12-18 min continuous full-throttle range (faster drain when unlocked or freezing!)
                    const float unlockMul = ar_engine->isElectricUnlocked() ? 1.55f : 1.0f;
                    drain += (0.0003f + 0.0022f * thr * (0.35f + 0.65f * rpmFrac)) * unlockMul * coldDrainMul;
                    // Mild regenerative braking when coasting/braking at speed
                    if (thr < 0.05f && GetSpeedMs() > 2.5f && ar_brake > 0.15f && ar_battery_charge < ar_battery_health)
                        ar_battery_charge = std::min(ar_battery_health, ar_battery_charge + 0.0012f * dtUpdate);
                }
            }
            if (drain > 0.0f)
            {
                // Hot lithium cells suffer higher internal resistance & accelerated discharge
                const float hotDrainMul = (ar_battery_temp_c > 72.0f)
                    ? (1.0f + 0.45f * Math::Clamp((ar_battery_temp_c - 72.0f) / 30.0f, 0.0f, 1.0f))
                    : 1.0f;
                ar_battery_charge = std::max(0.0f, ar_battery_charge - drain * hotDrainMul * dtUpdate);
            }

            // 3b. Authentic EV traction pack thermal model (Joule I^2*R heating vs passive + airflow cooling):
            //     - Stock (locked) controller stays safely warm (~34-46 C).
            //     - Unlocked S+ mode sustained at high/top speed drives heavy phase current & field-weakening heat:
            //       warning & BMS thermal derating at >= 72 C, deck vapor/smoke at >= 82 C, BMS cutoff at >= 96 C!
            const float spdMs = GetSpeedMs();
            const float spdKmh = spdMs * 3.6f;
            const bool unlocked = ar_engine->isElectricUnlocked();
            const float thr = (contact && running && !ar_battery_thermal_cutoff)
                ? Math::Clamp(ar_engine->getAcc(), 0.0f, 1.0f) : 0.0f;
            const float rpmFrac = (contact && running && !ar_battery_thermal_cutoff)
                ? Math::Clamp(ar_engine->getRPM() / std::max(500.0f, ar_engine->getShiftUpRPM()), 0.0f, 1.25f) : 0.0f;

            float heatRate = 0.0f;
            if (thr > 0.05f)
            {
                if (unlocked)
                {
                    // Mild heat at low speeds; heavy I^2*R heat when pushing unlocked S+ near max speed (>36 km/h)
                    // for a sustained stretch (~35s to 72C warning, ~55s to 96C BMS cutoff).
                    const float hiSpeedFactor = Math::Clamp((spdKmh - 36.0f) / 30.0f, 0.0f, 1.35f);
                    const float loadPow = thr * thr * (0.45f + 0.55f * rpmFrac);
                    const float hotResMul = 1.0f + 0.50f * Math::Clamp((ar_battery_temp_c - 68.0f) / 28.0f, 0.0f, 1.0f);
                    heatRate = (0.48f * loadPow + 1.85f * thr * (0.45f + 0.55f * hiSpeedFactor) * hiSpeedFactor) * hotResMul;
                }
                else
                {
                    // Locked stock controller limits current strictly -> stays well under 45 C
                    heatRate = 0.28f * thr * (0.40f + 0.60f * rpmFrac);
                }
            }
            const float coolCoeff = 0.012f + 0.00055f * std::min(spdMs, 24.0f) + (bayWater > 0.03f ? 0.08f : 0.0f);
            const float coolRate = (ar_battery_temp_c - ambC) * coolCoeff;
            ar_battery_temp_c = Math::Clamp(ar_battery_temp_c + (heatRate - coolRate) * dtUpdate, ambC, 125.0f);

            // Mild cell wear if repeatedly baked above 90 C
            if (ar_battery_temp_c > 90.0f)
                ar_battery_health = std::max(0.25f, ar_battery_health - 0.0045f * Math::Clamp((ar_battery_temp_c - 90.0f) / 20.0f, 0.0f, 1.5f) * dtUpdate);

            if (ar_battery_temp_c >= 72.0f && !ar_battery_overheat_notified)
            {
                ar_battery_overheat_notified = true;
                if (ar_battery_event == 0) ar_battery_event = 5; // EV battery overheating
            }
            else if (ar_battery_temp_c < 62.0f)
            {
                ar_battery_overheat_notified = false;
            }

            if (ar_battery_temp_c >= 96.0f && !ar_battery_thermal_cutoff)
            {
                ar_battery_thermal_cutoff = true;
                if (!ar_battery_cutoff_notified)
                {
                    ar_battery_cutoff_notified = true;
                    ar_battery_event = 6; // BMS thermal cutoff!
                }
            }
            else if (ar_battery_thermal_cutoff && ar_battery_temp_c <= 70.0f)
            {
                ar_battery_thermal_cutoff = false;
                ar_battery_cutoff_notified = false;
                if (ar_battery_event == 0) ar_battery_event = 7; // cooled down, power restored
            }
        }
        else if (running)
        {
            // Alternator charges battery while ICE engine runs (weakened if front/engine belt heavily damaged)
            if (ar_engine_damage < 0.75f && ar_battery_charge < ar_battery_health)
            {
                const float rpmFrac = Math::Clamp(ar_engine->getRPM() / std::max(1.0f, ar_engine->getIdleRPM()), 0.5f, 2.2f);
                const float altRate = (0.022f + 0.025f * std::min(rpmFrac, 1.8f)) * (1.0f - 0.65f * ar_engine_damage);
                ar_battery_charge = std::min(ar_battery_health, ar_battery_charge + altRate * dtUpdate);
            }
        }
        else
        {
            float drain = 0.0f;
            if (cranking)
                drain += 0.036f * coldDrainMul; // ~16-28s of sustained cranking drains battery
            if (contact)
            {
                drain += 0.0005f; // ignition/ECU parasitic draw
                if (ar_headlight_mode >= 2) drain += 0.0042f;
                else if (ar_headlight_mode == 1 || ar_headlights_on) drain += 0.0026f;
                if (ar_fog_lights_on) drain += 0.0014f;
                if (ar_beacons_on) drain += 0.0014f;
                if (ar_blinker_mode != 0) drain += 0.0006f;
                if (ar_radio_load_on) drain += 0.0018f; // car radio playing with engine off drains 12V battery
            }
            if (drain > 0.0f)
                ar_battery_charge = std::max(0.0f, ar_battery_charge - drain * dtUpdate);
        }

        if (ar_battery_charge <= 0.22f && !ar_battery_low_notified)
        {
            ar_battery_low_notified = true;
            if (ar_battery_event == 0) ar_battery_event = 1; // low battery
        }
        else if (ar_battery_charge > 0.35f)
        {
            ar_battery_low_notified = false;
        }

        if (ar_battery_charge <= 0.03f || ar_battery_health <= 0.08f)
        {
            ar_battery_dead = true;
            if (!ar_battery_dead_notified)
            {
                ar_battery_dead_notified = true;
                if (ar_battery_event == 0) ar_battery_event = 2; // battery dead
            }
        }
    }

    const float battFactor = GetBatteryCrankFactor();
    ar_engine->setBatteryCrankFactor(battFactor, GetBatteryChargeFactor());
    if (isEv)
    {
        if (ar_battery_dead || battFactor <= 0.05f || ar_exploded)
        {
            ar_engine->setDamagePowerScale(0.0f);
            if (ar_engine->isRunning())
                ar_engine->stopEngine();
        }
        else if (ar_battery_thermal_cutoff)
        {
            // BMS thermal protection: traction output cut to 0% until pack cools below 70 C (lights & dash stay alive!)
            ar_engine->setDamagePowerScale(0.0f);
        }
        else
        {
            // Authentic EV voltage sag at low SoC (<25%), sub-zero frost, or BMS thermal derating (>=72 C)
            const float lowSag = (ar_battery_charge < 0.25f)
                ? Math::Clamp(0.42f + 0.58f * (ar_battery_charge / 0.25f), 0.42f, 1.0f)
                : 1.0f;
            const float coldSag = (ambC < -2.0f)
                ? (1.0f - 0.26f * Math::Clamp((-2.0f - ambC) / 33.0f, 0.0f, 1.0f))
                : 1.0f;
            const float thermalDerate = (ar_battery_temp_c >= 72.0f)
                ? Math::Clamp(1.0f - 0.58f * ((ar_battery_temp_c - 72.0f) / 24.0f), 0.42f, 1.0f)
                : 1.0f;
            ar_engine->setDamagePowerScale(Math::Clamp(lowSag * coldSag * thermalDerate * ar_battery_health, 0.20f, 1.0f));
        }
    }
    if (ar_battery_dead && !running && ar_engine->isStarterActive())
        ar_engine->setStarter(false);
}

bool Actor::TriggerFault(const std::string& faultId)
{
    if (faultId == "repair_all")
    {
        ar_engine_damage = 0.0f;
        ar_radiator_damage = 0.0f;
        ar_fuel_tank_damage = 0.0f;
        ar_oil_level = 1.0f;
        ar_coolant_level = 1.0f;
        ar_fuel_level = 1.0f;
        ar_engine_temp_c = HasIceEngine() ? s_thermal_cfg.normal_temp_c : ar_ambient_temp_c;
        ar_residual_heat = 0.0f;
        ar_coolant_pressure = 0.0f;
        ar_coolant_leak_flow = 0.0f;
        ar_thermal_wear = 0.0f;
        ar_oil_seize_progress = 0.0f;
        ar_oil_pressure_low = false;
        ar_engine_seized = false;
        ar_seize_sound_pending = false;
        ar_oil_burn_wear = 0.0f;
        ar_head_gasket_dmg = 0.0f;
        ar_cold_oil_viscosity = 0.0f;
        ar_diesel_runaway = false;
        ar_runaway_intensity = 0.0f;
        ar_rollover_oil_timer = 0.0f;
        ar_oil_event = 0;
        ar_fire_intensity = 0.0f;
        ar_fire_risk = 0.0f;
        ar_fuel_tank_heat = 0.0f;
        ar_fire_timer = 0.0f;
        ar_fire_burn_rem = 0.0f;
        ar_fire_zone = 0;
        ar_airbags = {};
        ar_airbag_sensor = {};
        m_recent_impact_heat = 0.0f;
        ar_explosion_events.clear();
        m_susp.airTankPsi = 145.0f;
        if (GetBrokenBeamCount() == 0)
        {
            ar_exploded = false;
            ar_disassembled = false;
        }
        ResetFloodState();
        ResetBrakeThermals();
        ResetBrakeHydraulics();
        ResetClutchThermals();
        ResetBattery();
        RepairTyres();
        if (ar_engine)
        {
            ar_engine->setDamagePowerScale(1.0f);
            ar_engine->setEngineDestroyed(false);
            ar_engine->setIgnitionBlocked(false);
            ar_engine->setBatteryCrankFactor(1.0f);
            ar_engine->setRunaway(false, 0.0f);
            ar_engine->setColdOilViscosity(0.0f);
            if (!ar_exploded)
            {
                ar_engine->setContact(true);
                if (!ar_engine->isRunning())
                    ar_engine->startEngine();
            }
        }
        return true;
    }

    auto findCornerWheel = [&](bool wantFront, bool wantRight) -> int {
        if (ar_num_wheels <= 0 || !ar_nodes) return -1;
        Vector3 fwd = GetDirection();
        if (fwd.squaredLength() < 1e-4f) fwd = Vector3(-1, 0, 0);
        fwd.normalise();
        Vector3 up = GetUp();
        if (up.squaredLength() < 1e-4f) up = Vector3::UNIT_Y;
        up.normalise();
        Vector3 right = fwd.crossProduct(up);
        if (right.squaredLength() < 1e-4f) right = Vector3::UNIT_Z;
        right.normalise();
        Vector3 avgHub = Vector3::ZERO;
        int cnt = 0;
        for (int i = 0; i < ar_num_wheels; ++i)
            if (ar_wheels[i].wh_axis_node_0 && ar_wheels[i].wh_axis_node_1)
                { avgHub += 0.5f * (ar_wheels[i].wh_axis_node_0->AbsPosition + ar_wheels[i].wh_axis_node_1->AbsPosition); cnt++; }
        if (cnt > 0) avgHub /= static_cast<float>(cnt);
        int best = -1;
        float bestScore = -1e9f;
        for (int i = 0; i < ar_num_wheels; ++i)
        {
            if (ar_wheels[i].wh_is_detached || !ar_wheels[i].wh_axis_node_0 || !ar_wheels[i].wh_axis_node_1) continue;
            const Vector3 rel = 0.5f * (ar_wheels[i].wh_axis_node_0->AbsPosition + ar_wheels[i].wh_axis_node_1->AbsPosition) - avgHub;
            const float score = (wantFront ? 1.0f : -1.0f) * rel.dotProduct(fwd) + (wantRight ? 1.0f : -1.0f) * rel.dotProduct(right);
            if (score > bestScore) { bestScore = score; best = i; }
        }
        return best;
    };

    if (faultId == "brake_circuit_a")
    {
        if (!HasHydraulicBrakes()) return false;
        AssignBrakeCircuits();
        ar_brake_circuit_damage[0] = 1.0f;
        ar_brake_circuit_fluid[0] = 0.0f;
        ar_brake_circuit_pressure[0] = 0.0f;
        ar_brake_circuit_empty_notified[0] = true;
        ar_brake_leak_notified = true;
        ar_brake_circuit_leak_wheel[0] = findCornerWheel(true, false);
        ar_brake_line_damage = std::max(ar_brake_circuit_damage[0], ar_brake_circuit_damage[1]);
        ar_brake_fluid_level = 0.5f * (ar_brake_circuit_fluid[0] + ar_brake_circuit_fluid[1]);
        ar_brake_line_pressure = 0.5f * (ar_brake_circuit_pressure[0] + ar_brake_circuit_pressure[1]);
        ar_brake_fail_event = 3;
        return true;
    }
    if (faultId == "brake_total_fail")
    {
        if (!HasHydraulicBrakes()) return false;
        AssignBrakeCircuits();
        for (int c = 0; c < 2; ++c)
        {
            ar_brake_circuit_damage[c] = 1.0f;
            ar_brake_circuit_fluid[c] = 0.0f;
            ar_brake_circuit_pressure[c] = 0.0f;
            ar_brake_circuit_empty_notified[c] = true;
        }
        ar_brake_circuit_leak_wheel[0] = findCornerWheel(true, false);
        ar_brake_circuit_leak_wheel[1] = findCornerWheel(true, true);
        ar_brake_line_damage = 1.0f;
        ar_brake_fluid_level = 0.0f;
        ar_brake_line_pressure = 0.0f;
        ar_brake_leak_notified = true;
        ar_brake_empty_notified = true;
        ar_brake_fail_event = 2;
        return true;
    }
    if (faultId == "brake_warp_discs")
    {
        if (!HasHydraulicBrakes()) return false;
        for (int i = 0; i < ar_num_wheels; ++i)
        {
            if (ar_wheels[i].wh_braking == WheelBraking::NONE) continue;
            ar_wheels[i].wh_brake_temp_c = std::max(ar_wheels[i].wh_brake_temp_c, 640.0f);
            ar_wheels[i].wh_disc_warp = 0.88f;
        }
        ar_disc_warp_notified = true;
        ar_brake_fail_event = 4;
        return true;
    }
    if (faultId == "brake_crack_discs")
    {
        if (!HasHydraulicBrakes()) return false;
        for (int i = 0; i < ar_num_wheels; ++i)
        {
            if (ar_wheels[i].wh_braking == WheelBraking::NONE) continue;
            ar_wheels[i].wh_brake_temp_c = std::max(ar_wheels[i].wh_brake_temp_c, 710.0f);
            ar_wheels[i].wh_disc_warp = 1.0f;
            ar_wheels[i].wh_disc_cracked = true;
        }
        ar_disc_warp_notified = true;
        ar_disc_crack_notified = true;
        ar_brake_fail_event = 5;
        return true;
    }
    if (faultId == "handbrake_snap")
    {
        if (!HasHydraulicBrakes()) return false;
        ar_handbrake_cable_snapped = true;
        ar_parking_brake = false;
        return true;
    }
    if (faultId == "radiator_leak")
    {
        if (!HasIceEngine()) return false;
        ar_radiator_damage = 0.88f;
        ar_coolant_level = std::min(ar_coolant_level, 0.22f);
        ar_engine_temp_c = std::max(ar_engine_temp_c, 114.0f);
        return true;
    }
    if (faultId == "engine_overheat")
    {
        if (!HasIceEngine()) return false;
        ar_radiator_damage = std::max(ar_radiator_damage, 0.65f);
        ar_coolant_level = std::min(ar_coolant_level, 0.08f);
        ar_engine_temp_c = 132.0f;
        ar_thermal_wear = std::max(ar_thermal_wear, 0.68f);
        return true;
    }
    if (faultId == "engine_hydrolock")
    {
        if (!HasIceEngine()) return false;
        ar_hydrolocked = true;
        ar_engine_flooded = true;
        ar_intake_water = 1.0f;
        ar_flood_event = 2;
        if (ar_engine)
        {
            ar_engine->setIgnitionBlocked(true);
            ar_engine->setEngineDestroyed(true);
        }
        return true;
    }
    if (faultId == "clutch_burn")
    {
        if (!HasIceEngine()) return false;
        ar_clutch_temp_c = 345.0f;
        ar_clutch_wear = 0.88f;
        ar_clutch_smoke = 0.90f;
        ar_clutch_burn_notified = true;
        ar_clutch_event = 2;
        if (ar_engine)
            ar_engine->setClutchGripScale(GetClutchGripFactor());
        return true;
    }
    if (faultId == "battery_low")
    {
        if (!HasBattery()) return false;
        ar_battery_dead = false;
        ar_battery_health = std::max(ar_battery_health, 0.70f);
        ar_battery_charge = 0.14f;
        ar_battery_low_notified = true;
        ar_battery_event = 1;
        if (ar_engine)
            ar_engine->setBatteryCrankFactor(GetBatteryCrankFactor(), GetBatteryChargeFactor());
        return true;
    }
    if (faultId == "battery_dead")
    {
        if (!HasBattery()) return false;
        ar_battery_charge = 0.0f;
        ar_battery_health = 0.0f;
        ar_battery_dead = true;
        ar_battery_dead_notified = true;
        ar_battery_event = 2;
        if (ar_engine)
        {
            ar_engine->setBatteryCrankFactor(0.0f);
            ar_engine->setStarter(false);
            if (ar_engine->isElectric())
            {
                ar_engine->setDamagePowerScale(0.0f);
                ar_engine->stopEngine();
            }
        }
        return true;
    }
    if (faultId == "battery_overheat")
    {
        if (!HasElectricMotor()) return false;
        ar_battery_dead = false;
        ar_battery_temp_c = 98.0f;
        ar_battery_thermal_cutoff = true;
        ar_battery_overheat_notified = true;
        ar_battery_cutoff_notified = true;
        ar_battery_event = 6;
        if (ar_engine)
            ar_engine->setDamagePowerScale(0.0f);
        return true;
    }
    if (faultId == "battery_jump")
    {
        if (!HasBattery()) return false;
        ResetBattery();
        ar_battery_jump_bypass = true;
        ar_battery_event = 4;
        if (ar_engine && ar_engine->isElectric() && !ar_exploded)
        {
            ar_engine->setDamagePowerScale(1.0f);
            if (!ar_engine->isRunning() && ar_engine->hasContact())
                ar_engine->startEngine();
        }
        return true;
    }
    if (faultId == "fuel_empty")
    {
        if (!HasIceEngine()) return false;
        ar_fuel_level = 0.0f;
        if (ar_engine && ar_engine->isRunning())
            ar_engine->stopEngine();
        return true;
    }
    if (faultId == "oil_pan_leak")
    {
        if (!HasIceEngine()) return false;
        ar_engine_damage = std::max(ar_engine_damage, 0.54f);
        ar_oil_level = std::min(ar_oil_level, 0.45f);
        return true;
    }
    if (faultId == "oil_burn")
    {
        if (!HasIceEngine()) return false;
        ar_oil_burn_wear = 0.88f;
        ar_oil_event = 1;
        return true;
    }
    if (faultId == "head_gasket")
    {
        if (!HasIceEngine()) return false;
        ar_head_gasket_dmg = 0.90f;
        ar_engine_temp_c = std::max(ar_engine_temp_c, 108.0f);
        ar_oil_event = 2;
        return true;
    }
    if (faultId == "diesel_runaway")
    {
        if (!IsDieselEngine() || ar_engine_seized)
            return false;
        ar_oil_level = std::max(ar_oil_level, 0.72f);
        ar_oil_burn_wear = std::max(ar_oil_burn_wear, 0.85f);
        if (!ar_engine->isRunning())
            ar_engine->startEngine();
        ar_diesel_runaway = true;
        ar_runaway_intensity = 0.40f;
        ar_oil_event = 3;
        ar_engine->setRunaway(true, ar_runaway_intensity);
        return true;
    }
    if (faultId == "puncture_fl" || faultId == "puncture_fr" || faultId == "puncture_rl" || faultId == "puncture_rr")
    {
        if (!HasPneumaticTyres()) return false;
        const bool isF = (faultId == "puncture_fl" || faultId == "puncture_fr");
        const bool isR = (faultId == "puncture_fr" || faultId == "puncture_rr");
        const int wi = findCornerWheel(isF, isR);
        return (wi >= 0) ? PunctureWheel(wi) : false;
    }
    return false;
}

void Actor::ResetClutchThermals(bool exactAmbient)
{
    const float ambC = Math::Clamp(ar_ambient_temp_c, -40.0f, 45.0f);
    ar_clutch_temp_c = exactAmbient ? ambC : std::max(ambC, 22.0f);
    ar_clutch_wear = 0.0f;
    ar_clutch_wet = 0.0f;
    ar_clutch_smoke = 0.0f;
    ar_clutch_event = 0;
    ar_clutch_hot_notified = false;
    ar_clutch_burn_notified = false;
    if (ar_engine)
    {
        ar_engine->setClutchGripScale(1.0f);
        ar_engine->consumeClutchSlipEnergy();
    }
}

float Actor::GetClutchGripFactor() const
{
    float grip = 1.0f;
    if (ar_clutch_temp_c > 220.0f)
    {
        const float t = Math::Clamp((ar_clutch_temp_c - 220.0f) / 200.0f, 0.0f, 1.0f);
        grip *= (1.0f - 0.74f * t * t); // 1.00 -> 0.26 slipping when severely overheated
    }
    grip *= (1.0f - 0.35f * Math::Clamp(ar_clutch_wear, 0.0f, 1.0f));
    grip *= (1.0f - 0.18f * Math::Clamp(ar_clutch_wet, 0.0f, 1.0f));
    return Math::Clamp(grip, 0.20f, 1.0f);
}

Ogre::Vector3 Actor::GetClutchPosition() const
{
    const Ogre::Vector3 sump = GetOilSumpPosition();
    const Ogre::Vector3 mid = GetPosition();
    // Bellhousing sits between the engine block and chassis midpoint, low in the tunnel
    Ogre::Vector3 p = sump * 0.65f + mid * 0.35f;
    p.y = std::min(sump.y, mid.y) - 0.08f;
    return p;
}

void Actor::UpdateClutchThermals(Collisions* collisions, float dtUpdate, bool hasWater, float waterLine)
{
    if (ar_state != ActorState::LOCAL_SIMULATED || ar_ongoing_reset || dtUpdate <= 0.0f)
        return;

    const float ambC = Math::Clamp(ar_ambient_temp_c, -40.0f, 45.0f);
    if (!ar_engine || ar_engine->isElectric())
    {
        ar_clutch_temp_c = ambC;
        ar_clutch_smoke = 0.0f;
        ar_clutch_wet = 0.0f;
        return;
    }

    const float speedMs = GetSpeedMs();
    const bool isHeavyTruck = (ar_engine->getEngineType() == 't') || (ar_total_mass > 4800.0f);
    const float massScale = Math::Clamp(ar_total_mass / 1400.0f, 0.50f, 2.8f);
    const float clutchCap = (isHeavyTruck ? 1800.0f : (m_bike.on ? 420.0f : 780.0f)) * massScale;

    // 1. Heat from physical clutch disc slip energy + sustained high-load bogging (e.g. stuck in deep snow/mud/hill)
    float slipEnergy = ar_engine->consumeClutchSlipEnergy();
    const bool engRunning = ar_engine->isRunning();
    const float throttle = engRunning ? Math::Clamp(ar_engine->getAcc(), 0.0f, 1.0f) : 0.0f;
    const float rpmFrac = engRunning ? Math::Clamp(ar_engine->getRPM() / std::max(1500.0f, ar_engine->getShiftUpRPM()), 0.0f, 1.25f) : 0.0f;
    float maxDrivenWhSpd = 0.0f;
    for (int wi = 0; wi < ar_num_wheels; ++wi)
    {
        if (ar_wheels[wi].wh_propulsed != WheelPropulsion::NONE && !ar_wheels[wi].wh_is_detached)
            maxDrivenWhSpd = std::max(maxDrivenWhSpd, std::fabs(ar_wheels[wi].wh_speed));
    }
    if (engRunning && ar_engine->getGear() != 0 && throttle > 0.65f && rpmFrac > 0.45f && speedMs < 2.2f && maxDrivenWhSpd < 4.5f)
    {
        // High-load stall / snow-drift / steep-hill lugging (ONLY when wheels are genuinely bogged, NEVER during donuts/burnouts!)
        const float bogScale = (ar_winter_mode && collisions && collisions->snowField().active()) ? 1.45f : 1.0f;
        const float stallPowerW = ar_engine->getEngineTorque() * 14.0f * (throttle - 0.55f) * rpmFrac * bogScale;
        slipEnergy += stallPowerW * dtUpdate;
    }
    const float dT_heat = (slipEnergy > 0.0f) ? (slipEnergy / clutchCap) : 0.0f;

    // 2. Environmental interaction: cold winter air cools bellhousing faster; deep water/mud pools quench & wet the disc!
    const Ogre::Vector3 cPos = GetClutchPosition();
    float waterQuench = 0.0f;
    if (hasWater && waterLine > cPos.y - 0.12f)
        waterQuench = std::max(waterQuench, Math::Clamp((waterLine - (cPos.y - 0.12f)) / 0.35f, 0.30f, 1.0f));
    if (!ar_winter_mode && collisions && collisions->hasMudWater())
    {
        const float deep = collisions->poolOver(cPos.x, cPos.z, cPos.y - 0.12f);
        if (deep > 0.06f)
            waterQuench = std::max(waterQuench, Math::Clamp(deep / 0.25f, 0.35f, 0.90f));
    }

    if (waterQuench > 0.10f)
    {
        ar_clutch_wet = std::min(1.0f, ar_clutch_wet + (0.85f * waterQuench) * dtUpdate);
    }
    else if (ar_clutch_wet > 0.0f)
    {
        // Dry off faster when warm or slipping
        const float dryRate = 0.14f + 0.004f * std::max(0.0f, ar_clutch_temp_c - 40.0f) + ar_engine->getClutchSlipRatio() * 0.55f;
        ar_clutch_wet = std::max(0.0f, ar_clutch_wet - dryRate * dtUpdate);
    }

    const float coldAirBoost = 1.0f + Math::Clamp(-ambC / 45.0f, 0.0f, 0.65f);
    const float coolRate = (0.015f + 0.0014f * std::min(speedMs, 42.0f)) * coldAirBoost + waterQuench * 0.52f;
    const float dT_cool = (ar_clutch_temp_c - ambC) * (1.0f - std::exp(-coolRate * dtUpdate));
    ar_clutch_temp_c = Math::Clamp(ar_clutch_temp_c + dT_heat - dT_cool, ambC, 460.0f);

    // 3. Heat glazing wear (> 330 C), burn smoke / water quench steam, and one-shot HUD events
    if (ar_clutch_temp_c > 330.0f)
    {
        const float over = (ar_clutch_temp_c - 330.0f) / 70.0f;
        ar_clutch_wear = std::min(1.0f, ar_clutch_wear + over * over * 0.075f * dtUpdate);
        if (ar_clutch_wear >= 0.40f && !ar_clutch_burn_notified)
        {
            ar_clutch_burn_notified = true;
            ar_clutch_event = 2;
        }
    }

    const float burnSmoke = Math::Clamp((ar_clutch_temp_c - 240.0f) / 140.0f, 0.0f, 1.0f);
    const float quenchSteam = (waterQuench > 0.10f && ar_clutch_temp_c > 110.0f)
        ? Math::Clamp((ar_clutch_temp_c - 110.0f) / 120.0f * waterQuench, 0.0f, 1.0f)
        : 0.0f;
    ar_clutch_smoke = std::max(burnSmoke, quenchSteam);

    if (ar_clutch_temp_c >= 255.0f && !ar_clutch_hot_notified)
    {
        ar_clutch_hot_notified = true;
        if (ar_clutch_event == 0) ar_clutch_event = 1;
    }
    else if (ar_clutch_temp_c < 185.0f)
    {
        ar_clutch_hot_notified = false;
    }

    ar_engine->setClutchGripScale(GetClutchGripFactor());
}

void Actor::UpdateEngineAndRadiatorDamage(float dtUpdate)
{
    // Strictly simulate on authoritative local actor only; remote MP peers receive state via "DM" trailer.
    if (ar_state != ActorState::LOCAL_SIMULATED || ar_ongoing_reset) return;
    dtUpdate = Math::Clamp(dtUpdate, 0.0f, 0.1f);
    // Fire burnout and water extinguishing MUST run for ALL actors (EVs, carts, chairs, trailers, props), not just ICE!
    if (!HasIceEngine())
    {
        if (ar_fire_intensity > 0.001f || ar_fire_burn_rem > 0.0f)
        {
            const bool wet = m_water_present && (GetWaterDepthAt(GetPosition()) > 0.0f);
            if (wet)
            {
                ar_fire_burn_rem = std::max(0.0f, ar_fire_burn_rem - 8.0f * dtUpdate);
                ar_fire_intensity = std::max(0.0f, ar_fire_intensity - 1.6f * dtUpdate);
                if (ar_fire_intensity <= 0.005f)
                {
                    ar_fire_intensity = 0.0f;
                    ar_fire_zone = 0;
                    ar_fire_timer = 0.0f;
                    ar_fire_burn_rem = 0.0f;
                    ar_flood_event = 3;
                }
            }
            else if (ar_lava_nodes < 2)
            {
                ar_fire_burn_rem = std::max(0.0f, ar_fire_burn_rem - dtUpdate);
                ar_fire_intensity = std::max(0.0f, ar_fire_intensity - 0.14f * dtUpdate);
                if (ar_fire_intensity <= 0.005f && ar_fire_burn_rem <= 0.001f)
                {
                    ar_fire_intensity = 0.0f;
                    ar_fire_zone = 0;
                    ar_fire_timer = 0.0f;
                }
            }
        }
        return;
    }
    const EngineThermalConfig& cfg = s_thermal_cfg;

    // Measure actual structural damage in radiator, engine block, and fuel tank beam zones
    if (!m_radiator_beams.empty())
    {
        float radScore = 0.0f;
        int radHitBeams = 0;
        int radBroken = 0;
        for (int bi : m_radiator_beams)
        {
            const beam_t& b = ar_beams[bi];
            if (b.bm_disassembled) continue;
            if (b.bm_broken)
            {
                radScore += 1.0f;
                radHitBeams++;
                radBroken++;
            }
            else if (b.refL > 1e-4f)
            {
                float strain = std::fabs(b.L - b.refL) / b.refL;
                if (strain > cfg.rad_beam_strain_thresh)
                {
                    radScore += std::min(1.0f, (strain - cfg.rad_beam_strain_thresh) * cfg.rad_beam_strain_scale);
                    radHitBeams++;
                }
            }
        }
        if (radHitBeams >= 2 || radBroken >= 1)
        {
            float rad = Math::Clamp((radScore / static_cast<float>(m_radiator_beams.size())) * 2.0f, 0.0f, 1.0f);
            if (rad > ar_radiator_damage)
                ar_radiator_damage = rad;
        }
    }

    if (!m_engine_beams.empty())
    {
        float engScore = 0.0f;
        for (int bi : m_engine_beams)
        {
            const beam_t& b = ar_beams[bi];
            if (b.bm_disassembled) continue;
            if (b.bm_broken)
            {
                engScore += 1.0f;
            }
            else if (b.refL > 1e-4f)
            {
                float strain = std::fabs(b.L - b.refL) / b.refL;
                if (strain > 0.065f)
                    engScore += std::min(1.0f, (strain - 0.065f) * 4.5f);
            }
        }
        float eng = Math::Clamp((engScore / static_cast<float>(m_engine_beams.size())) * 2.4f, 0.0f, 1.0f);
        if (eng > ar_engine_damage)
            ar_engine_damage = eng;
    }

    if (!m_fuel_tank_beams.empty())
    {
        float fuelScore = 0.0f;
        for (int bi : m_fuel_tank_beams)
        {
            const beam_t& b = ar_beams[bi];
            if (b.bm_disassembled) continue;
            if (b.bm_broken)
            {
                fuelScore += 1.0f;
            }
            else if (b.refL > 1e-4f)
            {
                float strain = std::fabs(b.L - b.refL) / b.refL;
                if (strain > 0.055f)
                    fuelScore += std::min(1.0f, (strain - 0.055f) * 4.8f);
            }
        }
        float fd = Math::Clamp((fuelScore / static_cast<float>(m_fuel_tank_beams.size())) * 2.5f, 0.0f, 1.0f);
        if (fd > ar_fuel_tank_damage)
            ar_fuel_tank_damage = fd;
    }

    const bool engRunning = ar_engine->isRunning();
    const bool isHeavyTruck = (ar_engine->getEngineType() == 't') || (ar_total_mass > 4800.0f);
    const float maxRpm = std::max(1500.0f, ar_engine->getShiftUpRPM());
    const float rpmFrac = engRunning ? Math::Clamp(ar_engine->getRPM() / maxRpm, 0.0f, isHeavyTruck ? 1.15f : 1.25f) : 0.0f;
    const float throttle = engRunning ? Math::Clamp(ar_engine->getAcc(), 0.0f, 1.0f) : 0.0f;
    const float speedMs = GetSpeedMs();

    // 1. Cooling circuit pressure (water pump RPM + thermal expansion + gradual residual decay on engine stop)
    const float radLeakSeverity = Math::Clamp(
        (ar_radiator_damage - cfg.rad_damage_leak_thresh) / std::max(0.05f, 1.0f - cfg.rad_damage_leak_thresh),
        0.0f, 1.0f);
    if (ar_coolant_level <= 0.001f)
    {
        ar_coolant_pressure = std::max(0.0f, ar_coolant_pressure - 2.5f * dtUpdate);
        ar_coolant_leak_flow = 0.0f;
    }
    else
    {
        const float thermalP = cfg.coolant_thermal_pressure_gain *
            Math::Clamp((ar_engine_temp_c - 84.0f) / 36.0f, 0.0f, 1.35f);
        const float pumpP = engRunning
            ? (cfg.coolant_pump_idle_pressure + cfg.coolant_pump_rpm_pressure * rpmFrac)
            : 0.0f;
        const float targetP = Math::Clamp((pumpP + thermalP) * (0.35f + 0.65f * ar_coolant_level), 0.0f, 1.5f);
        if (targetP > ar_coolant_pressure)
        {
            ar_coolant_pressure = std::min(targetP, ar_coolant_pressure + cfg.coolant_pressure_rise_rate * dtUpdate);
        }
        else
        {
            // Residual pressure bleeds off gradually after engine shutoff (faster when radiator puncture is large)
            const float bleedRate = cfg.coolant_pressure_decay_rate * (1.0f + radLeakSeverity * 1.45f);
            ar_coolant_pressure = std::max(targetP, ar_coolant_pressure - bleedRate * dtUpdate);
        }

        if (radLeakSeverity > 0.0f)
        {
            // Flow scales with actual radiator puncture severity AND current cooling circuit pressure
            // (gravity drip baseline 0.16 even at zero pressure, surging strongly with pump RPM & boil pressure)
            const float pressFactor = Math::Clamp(0.16f + ar_coolant_pressure * 0.72f, 0.16f, 1.25f);
            ar_coolant_leak_flow = Math::Clamp(radLeakSeverity * pressFactor, 0.0f, 1.0f);
            const float drainRate = cfg.coolant_leak_min_rate +
                (cfg.coolant_leak_max_rate - cfg.coolant_leak_min_rate) * ar_coolant_leak_flow;
            ar_coolant_level = std::max(0.0f, ar_coolant_level - drainRate * dtUpdate);
            if (ar_coolant_level <= 0.001f)
            {
                ar_coolant_level = 0.0f;
                ar_coolant_leak_flow = 0.0f;
            }
        }
        else
        {
            ar_coolant_leak_flow = 0.0f;
        }
    }

    // Cold-oil viscosity (thick oil in frost slows spin-up; hard revving on a frozen block wears rings!)
    ar_cold_oil_viscosity = Math::Clamp((22.0f - ar_engine_temp_c) / 45.0f, 0.0f, 1.0f);
    ar_engine->setColdOilViscosity(ar_cold_oil_viscosity);
    if (engRunning && !ar_engine_seized)
    {
        if (ar_engine_temp_c < 15.0f && rpmFrac > 0.68f && throttle > 0.65f)
        {
            const float chill = Math::Clamp((15.0f - ar_engine_temp_c) / 35.0f, 0.15f, 1.0f);
            const float prevBurn = ar_oil_burn_wear;
            ar_oil_burn_wear = std::min(1.0f, ar_oil_burn_wear + (0.022f + 0.025f * chill) * dtUpdate);
            if (prevBurn < 0.25f && ar_oil_burn_wear >= 0.25f)
                ar_oil_event = 1;
        }
        if (ar_engine_temp_c > 114.0f)
            ar_oil_burn_wear = std::min(1.0f, ar_oil_burn_wear + 0.012f * dtUpdate);
        if (ar_engine_damage > 0.35f)
            ar_oil_burn_wear = std::max(ar_oil_burn_wear, Math::Clamp((ar_engine_damage - 0.35f) * 1.15f, 0.0f, 0.85f));
        if (ar_engine_temp_c > 122.0f && ar_thermal_wear > 0.45f)
        {
            const float prevHg = ar_head_gasket_dmg;
            ar_head_gasket_dmg = std::min(1.0f, ar_head_gasket_dmg + 0.032f * dtUpdate);
            if (prevHg < 0.30f && ar_head_gasket_dmg >= 0.30f)
                ar_oil_event = 2;
        }
        // Oil consumption from worn rings ("oil burning")
        if (ar_oil_burn_wear > 0.15f && ar_oil_level > 0.0f)
        {
            const float burnOilRate = ar_oil_burn_wear * (0.0022f + 0.0075f * rpmFrac * (0.35f + 0.65f * throttle));
            ar_oil_level = std::max(0.0f, ar_oil_level - burnOilRate * dtUpdate);
        }
        // Coolant burned into cylinders when head gasket is blown
        if (ar_head_gasket_dmg > 0.15f && ar_coolant_level > 0.0f)
        {
            ar_coolant_level = std::max(0.0f, ar_coolant_level - ar_head_gasket_dmg * (0.004f + 0.009f * rpmFrac) * dtUpdate);
        }
    }

    // Diesel runaway: natural onset on heavily damaged / overheated oil-burning diesels,
    // rollover breather oil-flood (>72 deg tilt for >3.2s on any running diesel), or via Faults menu!
    const bool isDieselEng = IsDieselEngine();
    if (!ar_diesel_runaway && engRunning && !ar_engine_seized && isDieselEng && ar_oil_level > 0.22f)
    {
        if (GetUp().y < 0.30f)
            ar_rollover_oil_timer += dtUpdate;
        else
            ar_rollover_oil_timer = std::max(0.0f, ar_rollover_oil_timer - dtUpdate * 0.6f);
    }
    else
    {
        ar_rollover_oil_timer = 0.0f;
    }
    const bool overheatRunaway = (ar_engine_damage > 0.45f && ar_oil_burn_wear > 0.55f && ar_oil_level > 0.18f &&
                                  ar_engine_temp_c > 106.0f && rpmFrac > 0.80f);
    const bool rolloverRunaway = (ar_rollover_oil_timer >= 3.2f);
    if (!ar_diesel_runaway && engRunning && !ar_engine_seized && isDieselEng && (overheatRunaway || rolloverRunaway))
    {
        ar_diesel_runaway = true;
        ar_runaway_intensity = 0.35f;
        ar_rollover_oil_timer = 0.0f;
        ar_oil_burn_wear = std::max(ar_oil_burn_wear, 0.70f);
        ar_oil_event = 3;
        ar_engine->setRunaway(true, ar_runaway_intensity);
    }
    if (ar_diesel_runaway)
    {
        if (ar_engine_seized || ar_oil_level <= 0.008f || !ar_engine->isRunning())
        {
            if (!ar_engine_seized && ar_oil_level > 0.02f && !ar_engine->isRunning())
                ar_oil_event = 4; // successfully stalled/snuffed under load!
            ar_diesel_runaway = false;
            ar_runaway_intensity = 0.0f;
            ar_engine->setRunaway(false, 0.0f);
        }
        else
        {
            ar_runaway_intensity = std::min(1.0f, ar_runaway_intensity + dtUpdate * 0.42f);
            ar_engine->setRunaway(true, ar_runaway_intensity);
            // ~30-35s of screaming runaway so player has tense time to try key & stall under high-gear brake load!
            const float runOilBurn = (0.017f + 0.013f * ar_runaway_intensity);
            ar_oil_level = std::max(0.0f, ar_oil_level - runOilBurn * dtUpdate);
            ar_thermal_wear = std::min(1.0f, ar_thermal_wear + 0.022f * ar_runaway_intensity * dtUpdate);
            ar_oil_seize_progress = std::min(1.0f, ar_oil_seize_progress + 0.025f * ar_runaway_intensity * dtUpdate);
        }
    }

    // Oil & fuel reservoir leaks + normal driving fuel consumption
    if (ar_engine_damage > cfg.oil_damage_leak_thresh && ar_oil_level > 0.0f)
    {
        float t = Math::Clamp((ar_engine_damage - cfg.oil_damage_leak_thresh) / std::max(0.05f, 1.0f - cfg.oil_damage_leak_thresh), 0.0f, 1.0f);
        float rate = cfg.oil_leak_min_rate + (cfg.oil_leak_max_rate - cfg.oil_leak_min_rate) * t;
        ar_oil_level = std::max(0.0f, ar_oil_level - rate * dtUpdate);
    }
    if (ar_fuel_tank_damage > cfg.fuel_damage_leak_thresh && ar_fuel_level > 0.0f)
    {
        float t = Math::Clamp((ar_fuel_tank_damage - cfg.fuel_damage_leak_thresh) / std::max(0.05f, 1.0f - cfg.fuel_damage_leak_thresh), 0.0f, 1.0f);
        float rate = cfg.fuel_leak_min_rate + (cfg.fuel_leak_max_rate - cfg.fuel_leak_min_rate) * t;
        ar_fuel_level = std::max(0.0f, ar_fuel_level - rate * dtUpdate);
    }
    if (engRunning && ar_fuel_level > 0.0f)
    {
        // Semi trucks carry 600-1000L diesel tanks (~50 min highway cruise, ~23 min nonstop redline pulling)
        const float tankScale = isHeavyTruck ? 0.34f : 0.65f;
        float burnRate = (0.00014f + 0.00175f * rpmFrac * (0.25f + 0.75f * throttle)) * tankScale;
        ar_fuel_level = std::max(0.0f, ar_fuel_level - burnRate * dtUpdate);
    }

    // 2. Realistic Engine Thermodynamics (active combustion + residual heat soak + cooling efficiency)
    float heatIn = 0.0f;
    if (engRunning)
    {
        const float lowOilFactor = 1.0f - Math::Clamp(ar_oil_level / 0.45f, 0.0f, 1.0f);
        const float frictionMul = 1.0f + lowOilFactor * cfg.heat_low_oil_mult + ar_engine_damage * cfg.heat_eng_dmg_mult;
        // Dry/low coolant block heats noticeably faster because thermal mass of coolant is gone
        const float dryMassMul = 1.0f + (1.0f - Math::Clamp(ar_coolant_level, 0.0f, 1.0f)) * 0.42f;
        const float loadFrac = rpmFrac * (0.28f + 0.72f * throttle);
        // Heavy diesel trucks have massive cast-iron thermal inertia & lower peak heat-per-kg than high-revving gas cars
        const float truckHeatScale = isHeavyTruck ? 0.76f : 1.0f;
        heatIn = (cfg.heat_idle_c_per_s + cfg.heat_load_c_per_s * loadFrac + cfg.heat_rpm2_c_per_s * rpmFrac * rpmFrac)
            * frictionMul * dryMassMul * truckHeatScale;
        if (ar_head_gasket_dmg > 0.15f)
            heatIn += 2.6f * ar_head_gasket_dmg;
        if (ar_diesel_runaway)
            heatIn += 18.5f * ar_runaway_intensity;
        const float targetResidual = Math::Clamp(
            0.22f + loadFrac * 0.58f + Math::Clamp((ar_engine_temp_c - 85.0f) / 50.0f, 0.0f, 0.40f),
            0.0f, 1.0f);
        ar_residual_heat += (targetResidual - ar_residual_heat) * Math::Clamp(cfg.residual_heat_charge_rate * dtUpdate, 0.0f, 1.0f);
    }
    else if (ar_residual_heat > 0.001f)
    {
        // Engine OFF: active combustion stops, but hot iron/exhaust block releases residual heat soak gradually
        heatIn += ar_residual_heat * cfg.residual_heat_max_c_per_s;
        ar_residual_heat = std::max(0.0f, ar_residual_heat - cfg.residual_heat_release_rate * dtUpdate);
    }
    if (ar_fire_intensity > 0.01f)
        heatIn += cfg.heat_fire_c_per_s * ar_fire_intensity;

    const float radHealth = Math::Clamp(1.0f - ar_radiator_damage * 0.88f, 0.05f, 1.0f);
    const float coolEff = radHealth * Math::Clamp(ar_coolant_level * 1.12f, 0.0f, 1.0f);
    // Heavy trucks have high-CFM viscous cooling fans that pull strong airflow even during slow heavy towing
    const float fanBoost = (ar_engine_temp_c > 94.0f && engRunning)
        ? Math::Clamp((ar_engine_temp_c - 94.0f) / 10.0f, 0.0f, 1.0f) * (isHeavyTruck ? 0.52f : 0.24f)
        : 0.0f;
    const float baseAirflow = (isHeavyTruck ? std::max(cfg.airflow_base, 0.90f) : cfg.airflow_base) + fanBoost;
    const float airflow = baseAirflow + cfg.airflow_speed_gain * Math::Clamp(speedMs / cfg.airflow_ref_speed_ms, 0.0f, 1.35f);
    const float ambC = Math::Clamp(ar_ambient_temp_c, -40.0f, 45.0f);
    const float thermSpan = std::max(2.0f, cfg.thermostat_full_c - cfg.thermostat_open_c);
    const float thermostat = Math::Clamp((ar_engine_temp_c - cfg.thermostat_open_c) / thermSpan, 0.06f, 1.0f);
    const float pumpCirc = engRunning ? 1.0f : cfg.rad_cool_engine_off_factor;
    const float deltaAmb = std::max(0.0f, ar_engine_temp_c - ambC);
    const float radCoeff = cfg.rad_cool_coeff * (isHeavyTruck ? 1.35f : 1.0f);
    const float radCool = deltaAmb * (radCoeff * coolEff * airflow * thermostat * pumpCirc);
    const float passiveCool = deltaAmb * (engRunning ? cfg.passive_cool_running : cfg.passive_cool_off);
    // Cold block below 50 C warms up noticeably faster while thermostat is closed so players feel the warm-up!
    const float coldWarmBoost = (engRunning && ar_engine_temp_c < 50.0f)
        ? (1.0f + 0.85f * Math::Clamp((50.0f - ar_engine_temp_c) / 70.0f, 0.0f, 1.0f))
        : 1.0f;
    // Heavy truck blocks have higher thermal capacity so temperatures evolve smoothly instead of spiking
    const float thermalInertia = isHeavyTruck ? 0.70f : 1.0f;
    ar_engine_temp_c = Math::Clamp(ar_engine_temp_c + (heatIn * coldWarmBoost - radCool - passiveCool) * thermalInertia * dtUpdate, ambC, cfg.max_temp_c);
    ar_engine->setThermalState(ar_engine_temp_c, ambC);

    // Boiling coolant evaporates when above boil_temp_c
    if (ar_engine_temp_c > cfg.boil_temp_c && ar_coolant_level > 0.0f)
    {
        float boilFrac = Math::Clamp((ar_engine_temp_c - cfg.boil_temp_c) / 26.0f, 0.0f, 1.0f);
        float boilRate = cfg.coolant_boil_rate * (0.35f + 0.95f * boilFrac);
        ar_coolant_level = std::max(0.0f, ar_coolant_level - boilRate * dtUpdate);
        if (ar_coolant_level <= 0.001f)
        {
            ar_coolant_level = 0.0f;
            ar_coolant_leak_flow = 0.0f;
        }
    }

    // Irreversible thermal damage accumulates on critical overheat (NEVER auto-heals when cooled!)
    if (engRunning && ar_engine_temp_c > cfg.overheat_wear_start_c)
    {
        const float overT = Math::Clamp((ar_engine_temp_c - cfg.overheat_wear_start_c) / 24.0f, 0.0f, 1.3f);
        const float rpmWearMul = 0.55f + cfg.thermal_wear_rpm_gain * rpmFrac;
        const float twRunawayMul = ar_diesel_runaway ? 0.16f : 1.0f;
        const float twRate = (cfg.thermal_wear_base_rate + cfg.thermal_wear_temp_gain * overT) * rpmWearMul * twRunawayMul;
        ar_thermal_wear = std::min(1.0f, ar_thermal_wear + twRate * dtUpdate);
    }

    UpdateEngineFlooding(dtUpdate, ar_engine->isRunning(), rpmFrac, throttle);

    // 3. Oil Pressure Warning, Progressive Power Loss & Irreversible Seizure
    ar_oil_pressure_low = (ar_oil_level < 0.28f) || (ar_engine_damage > 0.62f);
    if (engRunning && !ar_engine_seized && ar_oil_level < 0.16f)
    {
        float seizeRate = cfg.oil_seize_idle_rate + cfg.oil_seize_rpm2_rate * rpmFrac * rpmFrac;
        ar_oil_seize_progress = std::min(1.0f, ar_oil_seize_progress + seizeRate * dtUpdate);
    }

    const bool fuelEmpty = (ar_fuel_level <= 0.001f);
    const bool nowSeized = ar_engine_seized || (ar_engine_damage >= 0.78f) ||
                           (ar_oil_seize_progress >= 1.0f) || (ar_thermal_wear >= 1.0f);
    if (nowSeized)
    {
        if (!ar_engine_seized)
        {
            ar_engine_seized = true;
            ar_seize_sound_pending = true;
        }
        ar_engine->setDamagePowerScale(0.0f);
        ar_engine->setEngineDestroyed(true);
    }
    else if (fuelEmpty)
    {
        ar_engine->setDamagePowerScale(0.0f);
        ar_engine->setEngineDestroyed(true);
    }
    else
    {
        float powerMul = 1.0f;
        if (ar_engine_damage > 0.25f)
        {
            float t = Math::Clamp((ar_engine_damage - 0.25f) / 0.53f, 0.0f, 1.0f);
            powerMul *= (1.0f - 0.55f * t);
        }
        if (ar_oil_level < 0.22f)
        {
            powerMul *= (0.55f + 0.45f * (ar_oil_level / 0.22f));
        }
        if (ar_oil_seize_progress > 0.18f)
        {
            powerMul *= (1.0f - 0.45f * ar_oil_seize_progress);
        }
        // Gradual power degradation from live critical overheat temperature
        if (ar_engine_temp_c > cfg.overheat_power_start_c)
        {
            float ht = Math::Clamp((ar_engine_temp_c - cfg.overheat_power_start_c) / 26.0f, 0.0f, 1.0f);
            powerMul *= (1.0f - cfg.overheat_power_drop_max * ht);
        }
        // Some water still in the cylinders: misfires until it is burnt off
        if (ar_intake_water > 0.02f)
        {
            powerMul *= (1.0f - 0.7f * Math::Clamp(ar_intake_water, 0.0f, 1.0f));
        }
        // Permanent power degradation from accumulated irreversible thermal wear (persists even after cooling!)
        if (ar_thermal_wear > 0.05f)
        {
            powerMul *= (1.0f - cfg.thermal_wear_power_drop_max * ar_thermal_wear);
        }
        ar_engine->setDamagePowerScale(Math::Clamp(powerMul, 0.12f, 1.0f));
    }

    // 4. Realistic Vehicle Fire Ignition (requires combustible leak + ignition source; NEVER bare overheat!)
    //    and Optional Fuel Tank Explosion (engine-only fires with intact tank burn out without exploding!)
    const int curBroken = GetBrokenBeamCount();
    const int curDeformed = GetDeformedBeamCount();
    const int dBroken = std::max(0, curBroken - m_prev_broken_for_fire);
    const int dDeformed = std::max(0, curDeformed - m_prev_deformed_for_fire);
    m_prev_broken_for_fire = curBroken;
    m_prev_deformed_for_fire = curDeformed;

    m_recent_impact_heat = std::max(0.0f, m_recent_impact_heat - dtUpdate * 0.45f);
    if (dBroken > 0 || dDeformed > 0)
        m_recent_impact_heat = std::min(2.5f, m_recent_impact_heat + dBroken * 0.055f + dDeformed * 0.008f);
    if (!ar_spark_events.empty())
        m_recent_impact_heat = std::min(2.5f, m_recent_impact_heat + 0.18f);
    const bool rolledOver = (GetUp().y < 0.12f);
    if (rolledOver && (ar_fuel_tank_damage > cfg.fire_fuel_leak_dmg_thresh || ar_engine_damage > 0.40f))
        m_recent_impact_heat = std::min(2.5f, m_recent_impact_heat + 0.35f * dtUpdate);

    const bool hasFuelLeak = (ar_fuel_tank_damage > cfg.fire_fuel_leak_dmg_thresh && ar_fuel_level > cfg.explosion_min_fuel);
    const bool hasOilLeak = (ar_engine_damage > cfg.fire_oil_leak_dmg_thresh && ar_oil_level > 0.04f);

    // Water puts the fire out: share of the burning zones (engine bay / fuel tank) under water
    float douse = 0.0f;
    if (m_water_present)
    {
        const bool engWet = GetWaterDepthAt(GetEngineBayPosition()) > 0.0f;
        const bool tankWet = GetWaterDepthAt(GetFuelTankPosition()) > 0.0f;
        if (ar_fire_zone == 1) douse = engWet ? 1.0f : 0.0f;
        else if (ar_fire_zone == 2) douse = tankWet ? 1.0f : 0.0f;
        else douse = 0.5f * ((engWet ? 1.0f : 0.0f) + (tankWet ? 1.0f : 0.0f));
        if (ar_fire_intensity <= 0.001f && (engWet || tankWet))
            douse = 1.0f;
    }
    if (douse > 0.0f && (ar_fire_intensity > 0.001f || ar_fire_burn_rem > 0.0f))
    {
        ar_fire_risk = 0.0f;
        ar_fuel_tank_heat = std::max(0.0f, ar_fuel_tank_heat - 0.6f * douse * dtUpdate);
        ar_fire_burn_rem = std::max(0.0f, ar_fire_burn_rem - 8.0f * douse * dtUpdate);
        ar_fire_intensity = std::max(0.0f, ar_fire_intensity - 1.6f * douse * dtUpdate);
        if (ar_fire_intensity <= 0.005f)
        {
            ar_fire_intensity = 0.0f;
            ar_fire_zone = 0;
            ar_fire_timer = 0.0f;
            ar_fire_burn_rem = 0.0f;
            ar_flood_event = 3;
        }
    }
    else if (douse >= 1.0f)
    {
        // Submerged hot parts cannot ignite
        ar_fire_risk = 0.0f;
    }

    if (ar_fire_enabled && !ar_exploded && douse < 1.0f)
    {
        if (ar_fire_intensity <= 0.001f)
        {
            if (ar_disassembled)
            {
                ar_fire_risk = 0.0f;
            }
            else if (hasFuelLeak && m_recent_impact_heat > cfg.fire_risk_impact_thresh)
            {
                Ignite(2, 0.34f);
            }
            else if (hasOilLeak && ar_engine_damage > 0.50f && m_recent_impact_heat > (cfg.fire_risk_impact_thresh + 0.08f))
            {
                Ignite(1, 0.28f);
            }
            else if (dBroken >= 24 && hasFuelLeak && (ar_fuel_tank_damage > 0.28f || ar_engine_damage > 0.45f))
            {
                // Extreme high-speed smash with ruptured fuel tank: intense blaze
                Ignite(3, 0.72f);
                ar_fuel_tank_heat = 0.52f;
            }
            else if (ar_engine_temp_c >= cfg.fire_hot_surface_c && (hasOilLeak || hasFuelLeak))
            {
                // Hot exhaust/block ignites leaking combustible oil or fuel progressively (NEVER bare coolant overheat!)
                const float tempExcess = Math::Clamp((ar_engine_temp_c - cfg.fire_hot_surface_c) / 18.0f, 0.25f, 1.5f);
                const float leakFactor = hasFuelLeak ? 1.35f : Math::Clamp((ar_engine_damage - cfg.fire_oil_leak_dmg_thresh) * 1.8f, 0.35f, 1.15f);
                ar_fire_risk = std::min(1.0f, ar_fire_risk + cfg.fire_risk_temp_rate * tempExcess * leakFactor * dtUpdate);
                if (ar_fire_risk >= 1.0f)
                {
                    Ignite(hasFuelLeak ? 2 : 1, 0.26f);
                    ar_fire_risk = 0.0f;
                }
            }
            else
            {
                ar_fire_risk = std::max(0.0f, ar_fire_risk - cfg.fire_risk_decay_rate * dtUpdate);
            }
        }
        else
        {
            ar_fire_timer += dtUpdate;
            if (ar_fire_timer > 1.8f && !ar_engine_seized)
            {
                ar_engine_seized = true;
                ar_engine->setDamagePowerScale(0.0f);
                ar_engine->setEngineDestroyed(true);
            }

            // Can this fire reach / detonate the fuel tank?
            // Tank detonates ONLY if tank zone is burning OR tank is damaged/leaking AND has fuel!
            const bool tankAtRisk = (ar_fuel_level > cfg.explosion_min_fuel) &&
                (ar_fire_zone == 2 || ar_fire_zone == 3 || ar_fuel_tank_damage >= cfg.explosion_tank_dmg_thresh);

            if (tankAtRisk)
            {
                ar_fire_intensity = std::min(1.0f, ar_fire_intensity + 0.22f * dtUpdate);
                if (ar_fire_timer > 2.4f && ar_fuel_tank_damage >= cfg.explosion_tank_dmg_thresh)
                    ar_fire_zone = 3;
                const float heatRate = (ar_fire_zone == 2 || ar_fire_zone == 3)
                    ? cfg.explosion_heat_rate_tank_zone
                    : cfg.explosion_heat_rate_spread;
                ar_fuel_tank_heat += heatRate * (0.75f + 0.50f * ar_fire_intensity) * dtUpdate;
                if (ar_fuel_tank_heat >= 1.0f)
                {
                    TriggerFuelExplosion();
                }
            }
            else
            {
                // Engine-only fire with intact fuel tank (or empty tank): burns & destroys engine, then burns out WITHOUT exploding!
                if (ar_fire_timer < cfg.fire_engine_only_burnout_sec * 0.65f)
                {
                    ar_fire_intensity = std::min(0.85f, ar_fire_intensity + 0.20f * dtUpdate);
                }
                else
                {
                    ar_fire_intensity = std::max(0.0f, ar_fire_intensity - 0.16f * dtUpdate);
                    if (ar_fire_intensity <= 0.005f)
                    {
                        ar_fire_intensity = 0.0f;
                        ar_fire_zone = 0;
                        ar_fire_timer = 0.0f;
                    }
                }
            }
        }
    }
    else if (ar_exploded && ar_fire_burn_rem > 0.0f)
    {
        ar_fire_burn_rem = std::max(0.0f, ar_fire_burn_rem - dtUpdate);
        ar_fire_intensity = Math::Clamp(ar_fire_burn_rem / 6.0f, 0.0f, 0.85f);
        if (ar_fire_burn_rem <= 0.001f)
        {
            ar_fire_intensity = 0.0f;
            ar_fire_zone = 0;
        }
    }
}

static Vector3 AverageIntactNodes(const Actor& actor, const std::vector<NodeNum_t>& list, const Vector3& fallback, float yBias)
{
    if (!actor.ar_nodes || actor.ar_num_nodes <= 0) return fallback;
    const Vector3 anchor = (actor.ar_main_camera_node_pos >= 0 && actor.ar_main_camera_node_pos < actor.ar_num_nodes)
        ? actor.ar_nodes[actor.ar_main_camera_node_pos].AbsPosition
        : actor.GetPosition();
    Vector3 sum = Vector3::ZERO;
    int cnt = 0;
    for (NodeNum_t nid : list)
    {
        if (nid < 0 || nid >= actor.ar_num_nodes) continue;
        if (actor.ar_nodes[nid].AbsPosition.squaredDistance(anchor) > 16.0f) continue;
        sum += actor.ar_nodes[nid].AbsPosition;
        cnt++;
    }
    if (cnt > 0)
        return sum / static_cast<float>(cnt) + Vector3(0.0f, yBias, 0.0f);
    return fallback;
}

Vector3 Actor::GetEngineBayPosition() const
{
    Vector3 fb = m_avg_node_position + GetDirection().normalisedCopy() * 1.4f + Vector3(0.0f, 0.35f, 0.0f);
    return AverageIntactNodes(*this, m_engine_bay_nodes, fb, 0.18f);
}

Vector3 Actor::GetOilSumpPosition() const
{
    Vector3 fb = m_avg_node_position + GetDirection().normalisedCopy() * 1.15f + Vector3(0.0f, -0.15f, 0.0f);
    return AverageIntactNodes(*this, m_oil_sump_nodes, fb, -0.08f);
}

Vector3 Actor::GetFuelTankPosition() const
{
    Vector3 fb = m_avg_node_position - GetDirection().normalisedCopy() * 1.25f + Vector3(0.0f, -0.15f, 0.0f);
    return AverageIntactNodes(*this, m_fuel_tank_nodes, fb, -0.06f);
}

void Actor::GetRadiatorLeakSource(Vector3& outPos, Vector3& outDir) const
{
    Vector3 fwd = GetDirection();
    if (fwd.squaredLength() < 1e-4f) fwd = Vector3(-1.0f, 0.0f, 0.0f);
    else fwd.normalise();
    Vector3 up = GetUp();
    if (up.squaredLength() < 1e-4f) up = Vector3::UNIT_Y;
    else up.normalise();

    // Ejection direction follows live deformed front radiator face: angled forward & downward
    outDir = (fwd * 0.58f - up * 0.81f);
    if (outDir.squaredLength() > 1e-4f) outDir.normalise();
    else outDir = Vector3(0.0f, -1.0f, 0.0f);

    const Vector3 fallback = m_avg_node_position + fwd * 1.45f - up * 0.12f;
    if (!ar_nodes || ar_num_nodes <= 0)
    {
        outPos = fallback;
        return;
    }

    const Vector3 anchor = (ar_main_camera_node_pos >= 0 && ar_main_camera_node_pos < ar_num_nodes)
        ? ar_nodes[ar_main_camera_node_pos].AbsPosition
        : GetPosition();

    // Prefer the ACTUAL damaged/deformed radiator beams so the leak follows crumpled radiator geometry!
    Vector3 wSum = Vector3::ZERO;
    float wTotal = 0.0f;
    if (ar_beams && !m_radiator_beams.empty())
    {
        const float thresh = s_thermal_cfg.rad_beam_strain_thresh;
        const float scale = s_thermal_cfg.rad_beam_strain_scale;
        for (int bi : m_radiator_beams)
        {
            if (bi < 0 || bi >= ar_num_beams) continue;
            const beam_t& b = ar_beams[bi];
            if (!b.p1 || !b.p2) continue;
            float w = 0.0f;
            if (b.bm_broken)
            {
                w = 1.0f;
            }
            else if (b.refL > 1e-4f)
            {
                float strain = std::fabs(b.L - b.refL) / b.refL;
                if (strain > thresh)
                    w = Math::Clamp((strain - thresh) * scale, 0.0f, 1.0f);
            }
            if (w <= 0.02f) continue;
            Vector3 mid = 0.5f * (b.p1->AbsPosition + b.p2->AbsPosition);
            if (mid.squaredDistance(anchor) > 16.0f) continue;
            wSum += mid * w;
            wTotal += w;
        }
    }

    if (wTotal > 0.01f)
    {
        outPos = (wSum / wTotal) - up * 0.08f;
        return;
    }

    // Fallback to live deformed radiator zone nodes (remote MP peers or uniform radiator damage)
    const std::vector<NodeNum_t>& list = !m_radiator_nodes.empty() ? m_radiator_nodes : m_engine_bay_nodes;
    outPos = AverageIntactNodes(*this, list, fallback, -0.06f);
}

float Actor::GetMinGroundContactHeight() const
{
    // Upstream Actor::getMinHeight(skip_virtual_nodes = true), also skipping cinecam nodes
    float h = std::numeric_limits<float>::max();
    float hAll = std::numeric_limits<float>::max();
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        const node_t& n = ar_nodes[i];
        hAll = std::min(hAll, n.AbsPosition.y);
        if (!n.nd_no_ground_contact && !n.nd_cinecam_node)
            h = std::min(h, n.AbsPosition.y);
    }
    return (h < std::numeric_limits<float>::max()) ? h : hAll;
}

Vector3 Actor::ComputeSpawnPosForTarget(const Vector3& targetGroundPos, const Quaternion& targetRot) const
{
    if (ar_num_nodes <= 0 || ar_initial_node_positions.empty())
        return targetGroundPos + Vector3(0.0f, 0.5f, 0.0f);

    Vector3 rotSum = Vector3::ZERO;
    float rotMinY = std::numeric_limits<float>::max();
    float rotMinYAll = std::numeric_limits<float>::max();
    const int n = std::min(ar_num_nodes, static_cast<int>(ar_initial_node_positions.size()));
    for (int i = 0; i < n; ++i)
    {
        Vector3 rp = targetRot * ar_initial_node_positions[i];
        rotSum += rp;
        rotMinYAll = std::min(rotMinYAll, rp.y);
        // upstream getMinHeight(skip_virtual_nodes): ignore no-ground-contact and cinecam nodes
        if (!ar_nodes[i].nd_no_ground_contact && !ar_nodes[i].nd_cinecam_node && rp.y < rotMinY) rotMinY = rp.y;
    }
    if (rotMinY == std::numeric_limits<float>::max()) rotMinY = rotMinYAll;
    Vector3 rotCenter = rotSum / static_cast<float>(n);
    return Vector3(
        targetGroundPos.x - rotCenter.x,
        targetGroundPos.y + 0.03f - rotMinY,
        targetGroundPos.z - rotCenter.z);
}

void Actor::TranslateAndRotateInPlace(const Vector3& deltaPos, float deltaYawRad, bool levelUpright)
{
    ar_airbag_sensor = {};
    if (ar_num_nodes <= 0 || !ar_nodes)
        return;

    CalculateAveragePosition();
    const Vector3 center = m_avg_node_position;

    Quaternion rot = Quaternion::IDENTITY;
    if (levelUpright)
    {
        Vector3 curFwd = GetDirection();
        if (curFwd.squaredLength() < 1e-4f) curFwd = Vector3(-1.0f, 0.0f, 0.0f);
        else curFwd.normalise();
        Vector3 curUp = GetUp();
        if (curUp.squaredLength() < 1e-4f) curUp = Vector3::UNIT_Y;
        else curUp.normalise();

        // Shortest-arc quaternion aligning current Up -> world +Y (flips upside-down cars cleanly!)
        Vector3 tiltAxis = curUp.crossProduct(Vector3::UNIT_Y);
        float cosAng = Math::Clamp(curUp.dotProduct(Vector3::UNIT_Y), -1.0f, 1.0f);
        if (tiltAxis.squaredLength() > 1e-6f)
        {
            tiltAxis.normalise();
            rot = Quaternion(Radian(std::acos(cosAng)), tiltAxis);
        }
        else if (cosAng < -0.5f)
        {
            Vector3 rollAxis(curFwd.x, 0.0f, curFwd.z);
            if (rollAxis.squaredLength() < 1e-4f) rollAxis = Vector3::UNIT_X;
            else rollAxis.normalise();
            rot = Quaternion(Radian(3.14159265f), rollAxis);
        }
        rot.normalise();
    }
    if (std::fabs(deltaYawRad) > 1e-6f)
    {
        rot = Quaternion(Radian(deltaYawRad), Vector3::UNIT_Y) * rot;
        rot.normalise();
    }

    const Vector3 newCenter = center + deltaPos;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        ar_nodes[i].AbsPosition = newCenter + rot * (ar_nodes[i].AbsPosition - center);
        ar_nodes[i].Velocity = Vector3::ZERO;
        ar_nodes[i].Forces = Vector3::ZERO;
        ar_nodes[i].nd_has_ground_contact = false;
        ar_nodes[i].nd_has_mesh_contact = false;
    }
    ar_origin = ar_nodes[0].AbsPosition;
    for (int i = 0; i < ar_num_nodes; ++i)
        ar_nodes[i].RelPosition = ar_nodes[i].AbsPosition - ar_origin;

    for (int i = 0; i < ar_num_wheels; ++i)
    {
        ar_wheels[i].wh_speed = 0.0f;
        ar_wheels[i].wh_avg_speed = 0.0f;
        ar_wheels[i].wh_torque = 0.0f;
        ar_wheels[i].wh_last_torque = 0.0f;
        ar_wheels[i].wh_last_retorque = 0.0f;
    }
    ar_wheel_speed = 0.0f;
    ar_wheel_spin = 0.0f;
    ar_avg_wheel_speed = 0.0f;

    CalculateAveragePosition();
    InvalidateInterCollisionRates();
    UpdateBoundingBoxes();
    m_rigid_dirty = true;
    for (auto& wv : ar_wheel_visuals) wv.UpdateTire(*this);
}

void Actor::TeleportTo(const Vector3& targetGroundPos, float targetYawRad, bool resetDamage)
{
    if (ar_num_nodes <= 0 || !ar_nodes)
        return;

    if (resetDamage)
    {
        const Vector3 savedPos = m_spawn_position;
        const Quaternion savedRot = m_spawn_rotation;
        Quaternion q(Radian(targetYawRad), Vector3::UNIT_Y);
        Vector3 sp = ComputeSpawnPosForTarget(targetGroundPos, q);
        ResetPosition(sp, q);
        // Preserve the actor's saved respawn point so Teleport doesn't overwrite Set Spawn Point!
        m_spawn_position = savedPos;
        m_spawn_rotation = savedRot;
        return;
    }

    // Preserve current deformation while uprighting & placing lowest node cleanly 8cm above targetGroundPos
    Vector3 curFwd = GetDirection();
    float curYaw = std::atan2(curFwd.z, -curFwd.x);
    float deltaYaw = targetYawRad - curYaw;
    TranslateAndRotateInPlace(Vector3::ZERO, deltaYaw, true);

    const float minY = GetMinGroundContactHeight();
    Vector3 geomCenter = Vector3::ZERO;
    for (int i = 0; i < ar_num_nodes; ++i)
        geomCenter += ar_nodes[i].AbsPosition;
    geomCenter /= static_cast<float>(ar_num_nodes);

    Vector3 delta(
        targetGroundPos.x - geomCenter.x,
        (targetGroundPos.y + 0.03f) - minY,
        targetGroundPos.z - geomCenter.z);
    TranslateAndRotateInPlace(delta, 0.0f, false);
}

void Actor::LoadFlexBodyMeshes(const std::unordered_map<std::string, std::vector<uint8_t>>& meshBuffers)
{
    ar_loaded_meshes.clear();
    ar_loaded_submeshes.clear();
    ar_flexbodies.clear();
    ar_wheel_visuals.clear();
    m_parts_built = false;
    m_parts.clear();

    for (const auto& kv : meshBuffers)
    {
        std::vector<RawMeshData> subs;
        if (ParseRorMeshMulti(kv.second.data(), kv.second.size(), subs) && !subs.empty())
        {
            ar_loaded_meshes[kv.first] = subs[0];
            ar_loaded_submeshes[kv.first] = std::move(subs);
        }
    }

    std::vector<int> tyreNodeToWheel(static_cast<size_t>(std::max(0, ar_num_nodes)), -1);
    for (int wi = 0; wi < ar_num_wheels; ++wi)
    {
        const wheel_t& wh = ar_wheels[wi];
        for (int k = 0; k < wh.wh_num_nodes; ++k)
            if (wh.wh_nodes[k] && wh.wh_nodes[k]->pos >= 0 && wh.wh_nodes[k]->pos < ar_num_nodes)
                tyreNodeToWheel[static_cast<size_t>(wh.wh_nodes[k]->pos)] = wi;
    }

    for (const auto& def : ar_flexbody_defs)
    {
        auto it = ar_loaded_submeshes.find(def.meshName);
        if (it == ar_loaded_submeshes.end()) continue;
        for (const auto& sub : it->second)
        {
            FlexBodyInstance inst;
            if (inst.Init(*this, def, sub))
            {
                // Auto-detect tyre FlexBodies (works universally for flexbodywheels & manual flextires like mv4tireF.mesh!)
                const auto& used = inst.GetUsedNodes();
                if (!used.empty() && ar_num_wheels > 0)
                {
                    std::vector<int> counts(static_cast<size_t>(ar_num_wheels), 0);
                    int bestW = -1, bestCnt = 0;
                    for (NodeNum_t nid : used)
                    {
                        if (nid >= 0 && nid < ar_num_nodes && ar_nodes[nid].nd_tyre_node)
                        {
                            int w = tyreNodeToWheel[static_cast<size_t>(nid)];
                            if (w >= 0 && ++counts[static_cast<size_t>(w)] > bestCnt)
                            {
                                bestCnt = counts[static_cast<size_t>(w)];
                                bestW = w;
                            }
                        }
                    }
                    if (bestW >= 0 && bestCnt * 2 >= static_cast<int>(used.size()))
                        inst.SetWheelIndex(bestW);
                }
                CutPieces(*this, inst);
                ar_flexbodies.push_back(std::move(inst));
            }
        }
    }

    for (int wi = 0; wi < ar_num_wheels; ++wi)
    {
        if (!ar_wheels[wi].wh_rim_mesh.empty())
        {
            FlexWheelVisual wv;
            if (wv.Init(*this, wi))
                ar_wheel_visuals.push_back(std::move(wv));
        }
    }
    auto& kept = ar_windscreen_kept;
    if (const Windscreen* w = ar_windscreen.get()) kept = { w->GetMode(), w->Phase(), w->Idle() ? std::vector<uint8_t>() : ar_windscreen->Keep()->cells };
    ar_windscreen = Windscreen::Make(*this, ar_windscreen_def, false);
    if (ar_windscreen)
    {
        ar_windscreen->SetMode(kept.mode);
        ar_windscreen->SetPhase(kept.phase);
        if (!kept.cells.empty())
        {
            const Windscreen::Picture glass{ 0, kept.cells };
            ar_windscreen->Restore(&glass);
        }
        kept = {};
    }
    ar_rear_windscreen = Windscreen::Make(*this, ar_rear_windscreen_def, true);
    if (ar_rear_windscreen && ar_windscreen)
    {
        ar_rear_windscreen->SetMode(ar_windscreen->GetMode());
    }
    ar_shell.reset();
}

void Actor::UpdateFlexBodies(const FlexRenderOptions* options)
{
    // Remote networked actors use float16 relative node compression (~2-4mm quantization):
    // 4.0mm threshold ensures even subtle crash deformation appears promptly on remote vehicles
    // while avoiding idle per-frame reskinning now that remote nodes interpolate cleanly in [0, 1].
    const float deformThresh = (ar_state == ActorState::NETWORKED_OK)
        ? 0.0040f
        : (ar_simplified_physics ? 0.006f : 0.0025f);
    // Scrape stamps need current local coordinates even on hidden parts.
    const bool allowHide = options && m_pending_scrapes.empty();
    const bool adaptive = allowHide && m_panel_open_mask == 0;
    int reskinned = 0;
    for (size_t i = 0; i < ar_flexbodies.size(); ++i)
    {
        auto& fb = ar_flexbodies[i];
        const bool nonWheel = fb.GetWheelIndex() < 0;
        if (allowHide && nonWheel && i < options->hidden.size() && options->hidden[i]) continue;
        const bool panel = adaptive && nonWheel;
        const float threshold = panel ? std::max(deformThresh, options->tolerance) : deformThresh;
        if (fb.ComputeAdaptive(*this, threshold))
            ++reskinned;
    }
    if (!m_pending_scrapes.empty())
    {
        for (auto& fb : ar_flexbodies)
        {
            if (fb.ApplyLocalizedScrapes(*this, m_pending_scrapes))
                ++reskinned;
        }
        m_pending_scrapes.clear();
    }
    m_last_flex_reskin_count = reskinned;
    if (m_panel_open_mask != 0)
        StepPanelHingesAndApply(1.0f / 60.0f);
    else
    {
        // Finish smooth closing swing even after mask returns to 0
        bool anyOpen = false;
        for (const auto& ps : m_parts)
            if (!ps.detached && ps.openAngle > 0.004f) { anyOpen = true; break; }
        if (anyOpen)
            StepPanelHingesAndApply(1.0f / 60.0f);
    }
    for (auto& wv : ar_wheel_visuals)
        wv.UpdateTire(*this);
}

void Actor::SetThrottle(float throttle)
{
    m_user_throttle = Math::Clamp(throttle, 0.0f, 1.0f);
    if (ar_engine && !ar_cc_enabled)
        ar_engine->autoSetAcc(m_user_throttle);
}

void Actor::SetBrake(float brake)
{
    m_user_brake = Math::Clamp(brake, 0.0f, 1.0f);
    ar_brake = std::max(m_user_brake, m_cc_brake);
}

void Actor::SetSteering(float steer, SteerInput src)
{
    ar_hydro_dir_command = Math::Clamp(steer, -1.0f, 1.0f);
    // Partial deflection always requires an axis, while full lock can come
    // from any source.
    const bool partial = ar_hydro_dir_command != 0.0f && std::abs(ar_hydro_dir_command) < 1.0f;
    if (partial || (src != SteerInput::Touch && src != SteerInput::Keyboard))
        src = SteerInput::Analog;
    ar_steer_input = src;
    ar_hydro_speed_coupling_active = src != SteerInput::Analog;
}

void Actor::SetParkingBrake(bool engaged)
{
    if (!engaged) WakeParked();
    ar_parking_brake = engaged;
}

void Actor::ToggleParkingBrake()
{
    SetParkingBrake(!ar_parking_brake);
}

void Actor::SetReverse(bool reverse)
{
    if (!ar_engine) return;
    if (reverse)
    {
        if (ar_engine->getAutoMode() == SimGearboxMode::AUTO)
            ar_engine->autoShiftSet(Engine::REAR);
        else
            ar_engine->setGear(-1);
    }
    else
    {
        if (ar_engine->getAutoMode() == SimGearboxMode::AUTO)
            ar_engine->autoShiftSet(Engine::DRIVE);
        else
            ar_engine->setGear(1);
    }
}

void Actor::ToggleReverse()
{
    if (!ar_engine) return;
    SetReverse(ar_engine->getGear() >= 0);
}

void Actor::ShiftGearUp()
{
    if (ar_engine) ar_engine->shift(1);
}

void Actor::ShiftGearDown()
{
    if (ar_engine) ar_engine->shift(-1);
}

void Actor::ToggleGearboxMode()
{
    if (ar_engine) ar_engine->toggleAutoMode();
}

void Actor::SetCommandInput(int cmdIndex, float val)
{
    if (cmdIndex >= 1 && cmdIndex <= MAX_COMMANDS)
    {
        if (val > 0) WakeParked();
        ar_command_key[cmdIndex].playerInputValue = Math::Clamp(val, 0.0f, 1.0f);
    }
}

float Actor::ComputeCommandPairProgress(const CommandPairInfo& cp) const
{
    if (cp.isRotator && cp.rotatorIndex >= 0 && cp.rotatorIndex < ar_num_rotators)
    {
        float deg = std::fmod(ar_rotators[cp.rotatorIndex].angle * (180.0f / Math::PI), 360.0f);
        if (deg < 0.0f) deg += 360.0f;
        return deg / 360.0f;
    }
    float avgProgress = 0.0f;
    int validCount = 0;
    if (!cp.beamRefs.empty())
    {
        for (const auto& br : cp.beamRefs)
        {
            if (br.beamIdx < 0 || br.beamIdx >= ar_num_beams || ar_beams[br.beamIdx].refL <= 1e-5f)
                continue;
            const float clen = ar_beams[br.beamIdx].L / ar_beams[br.beamIdx].refL;
            const float span = std::max(1e-4f, br.longBound - br.shortBound);
            float p = Math::Clamp((clen - br.shortBound) / span, 0.0f, 1.0f);
            // Align inverted beams (reversed key pair) and contraction-from-rest pairs (0% at spawn, 100% open!)
            if (br.swapped) p = 1.0f - p;
            if (cp.contractFromRest) p = 1.0f - p;
            avgProgress += p;
            validCount++;
        }
    }
    else
    {
        const float span = std::max(1e-4f, cp.longBound - cp.shortBound);
        for (int bi : cp.beamIndices)
        {
            if (bi >= 0 && bi < ar_num_beams && ar_beams[bi].refL > 1e-5f)
            {
                float clen = ar_beams[bi].L / ar_beams[bi].refL;
                float p = Math::Clamp((clen - cp.shortBound) / span, 0.0f, 1.0f);
                if (cp.contractFromRest) p = 1.0f - p;
                avgProgress += p;
                validCount++;
            }
        }
    }
    return (validCount > 0) ? (avgProgress / static_cast<float>(validCount)) : 0.0f;
}

int Actor::GetCommandPairMovingDir(const CommandPairInfo& cp) const
{
    if (cp.isRotator)
    {
        if (cp.longKey >= 1 && cp.longKey <= MAX_COMMANDS && ar_command_key[cp.longKey].commandValue > 0.1f)
            return 1;
        if (cp.shortKey >= 1 && cp.shortKey <= MAX_COMMANDS && ar_command_key[cp.shortKey].commandValue > 0.1f)
            return -1;
        return 0;
    }
    const int openKey = cp.contractFromRest ? cp.shortKey : cp.longKey;
    if (openKey < 1 || openKey > MAX_COMMANDS) return 0;
    const auto& ck = ar_command_key[openKey];
    for (const auto& cb : ck.beams)
    {
        if (cb.cmb_state && cb.cmb_state->auto_moving_mode != 0)
        {
            const int openDir = cb.cmb_is_contraction ? -1 : 1;
            return (openDir * cb.cmb_state->auto_moving_mode > 0) ? 1 : -1;
        }
    }
    return 0;
}

void Actor::ToggleCommandPair(int shortKey, int longKey)
{
    if (shortKey < 1 || shortKey > MAX_COMMANDS || longKey < 1 || longKey > MAX_COMMANDS)
        return;

    const CommandPairInfo* found = nullptr;
    for (const auto& cp : ar_command_pairs)
    {
        if ((cp.shortKey == shortKey && cp.longKey == longKey) ||
            (cp.shortKey == longKey && cp.longKey == shortKey))
        {
            found = &cp;
            break;
        }
    }

    WakeParked();
    float avgProgress = found ? ComputeCommandPairProgress(*found) : 0.0f;
    int movingDir = found ? GetCommandPairMovingDir(*found) : 0;
    const bool contractFromRest = found ? found->contractFromRest : false;
    const int openKey = contractFromRest ? shortKey : longKey;
    const int closeKey = contractFromRest ? longKey : shortKey;

    const bool shouldClose = (movingDir > 0) || (movingDir == 0 && avgProgress > 0.5f);
    const int activeKey = shouldClose ? closeKey : openKey;

    // Activate EVERY beam bound to activeKey in its own authentic RoR direction (handles counter-acting beams!)
    for (auto& cb : ar_command_key[activeKey].beams)
    {
        if (cb.cmb_state)
            cb.cmb_state->auto_moving_mode = static_cast<int8_t>(cb.cmb_is_contraction ? -2 : 2);
    }
}

namespace {

// Generically assign each node a panel group ID derived purely from flexbody forsets (zero hardcode).
// Nodes belonging to the same flexbody panel share a group ID so breaking inter-panel beams detaches
// doors, hood, bumpers, tailgate, and wheels cleanly without tearing FlexBody triangles into stretched strips!
static std::vector<int> BuildNodePanelGroups(const Actor& actor)
{
    // Zero distinguishes unassigned nodes from explicit members of the chassis forset.
    std::vector<int> group(static_cast<size_t>(actor.ar_num_nodes), 0);
    // Assign smaller/more-specific forsets later so sub-panels (doors, hood, bumpers, tailgate)
    // override the main chassis group if they ever overlap.
    std::vector<size_t> order(actor.ar_flexbody_defs.size());
    for (size_t i = 0; i < order.size(); ++i) order[i] = i;
    std::sort(order.begin(), order.end(), [&](size_t a, size_t b) {
        return actor.ar_flexbody_defs[a].forsetNodes.size() > actor.ar_flexbody_defs[b].forsetNodes.size();
    });

    int nextGroup = 1;
    std::unordered_map<size_t, int> sigToGroup;
    for (size_t idx : order)
    {
        const auto& fsn = actor.ar_flexbody_defs[idx].forsetNodes;
        if (fsn.empty()) continue;
        size_t sig = fsn.size() * 1315423911u;
        for (NodeNum_t nid : fsn) sig ^= static_cast<size_t>(nid) + 0x9e3779b9u + (sig << 6) + (sig >> 2);
        int gid = 0;
        auto it = sigToGroup.find(sig);
        if (it != sigToGroup.end()) gid = it->second;
        else { gid = nextGroup++; sigToGroup[sig] = gid; }
        for (NodeNum_t nid : fsn)
        {
            if (nid >= 0 && nid < actor.ar_num_nodes && !actor.ar_nodes[nid].nd_cinecam_node)
                group[static_cast<size_t>(nid)] = gid;
        }
    }
    // Give each wheel assembly (outer tire nodes + both hub axis nodes) its own distinct group ID
    // so the entire wheel + rim + tire detaches cleanly as one intact unit with ZERO tire stretching!
    for (int w = 0; w < actor.ar_num_wheels; ++w)
    {
        int wgid = 1000 + w;
        const wheel_t& wh = actor.ar_wheels[w];
        for (int j = 0; j < wh.wh_num_nodes; ++j)
        {
            if (wh.wh_nodes[j] && wh.wh_nodes[j]->pos >= 0 && wh.wh_nodes[j]->pos < actor.ar_num_nodes)
                group[static_cast<size_t>(wh.wh_nodes[j]->pos)] = wgid;
        }
        for (int j = 0; j < wh.wh_num_rim_nodes; ++j)
        {
            if (wh.wh_rim_nodes[j] && wh.wh_rim_nodes[j]->pos >= 0 && wh.wh_rim_nodes[j]->pos < actor.ar_num_nodes)
                group[static_cast<size_t>(wh.wh_rim_nodes[j]->pos)] = wgid;
        }
        if (wh.wh_axis_node_0 && wh.wh_axis_node_0->pos >= 0 && wh.wh_axis_node_0->pos < actor.ar_num_nodes)
            group[static_cast<size_t>(wh.wh_axis_node_0->pos)] = wgid;
        if (wh.wh_axis_node_1 && wh.wh_axis_node_1->pos >= 0 && wh.wh_axis_node_1->pos < actor.ar_num_nodes)
            group[static_cast<size_t>(wh.wh_axis_node_1->pos)] = wgid;
    }

    // For non-cinecam nd_no_ground_contact nodes (mirrors, door handles, trim) not directly
    // in a sub-panel forset, inherit the majority panel group of their connected neighbor nodes
    // so they stay attached to their door/panel instead of being orphaned and falling through the floor!
    for (int i = 0; i < actor.ar_num_nodes; ++i)
    {
        if (!actor.ar_nodes[i].nd_no_ground_contact || actor.ar_nodes[i].nd_cinecam_node)
            continue;
        if (group[static_cast<size_t>(i)] != 0)
            continue;
        if (i >= static_cast<int>(actor.ar_node_to_node_connections.size()))
            continue;
        int bestG = 1, bestCount = 0;
        std::unordered_map<int, int> counts;
        for (int nb : actor.ar_node_to_node_connections[static_cast<size_t>(i)])
        {
            if (nb >= 0 && nb < actor.ar_num_nodes && !actor.ar_nodes[nb].nd_no_ground_contact)
            {
                int ng = group[static_cast<size_t>(nb)];
                if (ng == 0) continue;
                int c = ++counts[ng];
                if (c > bestCount) { bestCount = c; bestG = ng; }
            }
        }
        if (bestCount > 0)
            group[static_cast<size_t>(i)] = bestG;
    }

    std::replace(group.begin(), group.end(), 0, 1);

    // Split disconnected sub-panels sharing one flexbody forset (e.g. Left Door + Right Door)
    // via connected components, while keeping ALL group==1 chassis/cinecam nodes unified!
    std::vector<int> splitGroup(group.size(), 0);
    int nextSplit = 2;
    std::vector<int> q;
    q.reserve(group.size());
    for (int i = 0; i < actor.ar_num_nodes; ++i)
    {
        if (splitGroup[static_cast<size_t>(i)] != 0) continue;
        const int origG = group[static_cast<size_t>(i)];
        if (origG == 1)
        {
            splitGroup[static_cast<size_t>(i)] = 1;
            continue;
        }
        const int myId = (origG >= 1000) ? origG : nextSplit++;
        splitGroup[static_cast<size_t>(i)] = myId;
        q.clear();
        q.push_back(i);
        for (size_t head = 0; head < q.size(); ++head)
        {
            int u = q[head];
            if (u < 0 || u >= static_cast<int>(actor.ar_node_to_node_connections.size())) continue;
            for (int v : actor.ar_node_to_node_connections[static_cast<size_t>(u)])
            {
                if (v >= 0 && v < actor.ar_num_nodes &&
                    splitGroup[static_cast<size_t>(v)] == 0 &&
                    group[static_cast<size_t>(v)] == origG)
                {
                    splitGroup[static_cast<size_t>(v)] = myId;
                    q.push_back(v);
                }
            }
        }
    }
    return splitGroup;
}

static bool IsPanelAttachment(const Actor& actor, const beam_t& beam, int firstGroup, int secondGroup)
{
    if (firstGroup != secondGroup) return true;
    if (!actor.ar_flexbody_defs.empty() || firstGroup >= 1000) return false;
    // Classic rigs without panel node sets declare their attachments in the beam definitions.
    return beam.detacher_group != 0 || beam.bm_type == BEAM_HYDRO ||
        beam.bounded == SHOCK1 || beam.bounded == SHOCK2 || beam.bounded == SHOCK3;
}

} // namespace

void Actor::TearOffPanelForBeam(int cmdBeamIdx)
{
    if (!ar_nodes || !ar_beams || cmdBeamIdx < 0 || cmdBeamIdx >= ar_num_beams)
        return;
    beam_t& cb = ar_beams[cmdBeamIdx];
    if (!cb.p1 || !cb.p2)
        return;

    const std::vector<int> panelGroup = BuildNodePanelGroups(*this);
    const int n1 = cb.p1->pos;
    const int n2 = cb.p2->pos;
    int g1 = (n1 >= 0 && n1 < ar_num_nodes) ? panelGroup[static_cast<size_t>(n1)] : 1;
    int g2 = (n2 >= 0 && n2 < ar_num_nodes) ? panelGroup[static_cast<size_t>(n2)] : 1;
    // Pick the non-chassis detachable panel group (g != 1, not a wheel group < 1000)
    int doorG = (g2 != 1 && g2 < 1000) ? g2 : ((g1 != 1 && g1 < 1000) ? g1 : -1);

    // Break this command beam and mark endpoints damaged
    cb.bm_broken = true;
    cb.bm_disabled = true;
    cb.p1->nd_damaged = true;
    cb.p2->nd_damaged = true;

    // Emit crisp hinge snap sparks + paint chips right at the torn door!
    if (ar_spark_events.size() < 20)
        ar_spark_events.push_back({cb.p2->AbsPosition, cb.p2->Velocity, 0.85f, 2u});

    if (doorG > 1 && doorG < 1000)
    {
        // Strict safety guard: verify doorG is an actual small isolated door/hatch sub-panel
        // (NEVER a shared cab/body flexbody, NEVER contains cinecam/wheel/chassis core nodes!).
        int doorNodeCount = 0;
        bool hasCriticalNode = false;
        for (int i = 0; i < ar_num_nodes; ++i)
        {
            if (panelGroup[static_cast<size_t>(i)] == doorG)
            {
                ++doorNodeCount;
                if (ar_nodes[i].nd_cinecam_node || ar_nodes[i].nd_tyre_node ||
                    i == ar_main_camera_node_pos || i == ar_main_camera_node_dir || i == ar_main_camera_node_roll)
                {
                    hasCriticalNode = true;
                    break;
                }
            }
        }
        const int maxIsolatedPanelNodes = std::min(36, std::max(12, ar_num_nodes / 5));
        if (!hasCriticalNode && doorNodeCount >= 2 && doorNodeCount <= maxIsolatedPanelNodes)
        {
            // Only shear beams directly attaching this isolated door panel to the body
            // (NEVER cascade-shear unrelated vehicle detacher_group beams!).
            for (int i = 0; i < ar_num_beams; ++i)
            {
                beam_t& b = ar_beams[i];
                if (b.bm_disabled || !b.p1 || !b.p2) continue;
                const int bg1 = panelGroup[static_cast<size_t>(b.p1->pos)];
                const int bg2 = panelGroup[static_cast<size_t>(b.p2->pos)];
                if ((bg1 == doorG && bg2 != doorG) || (bg2 == doorG && bg1 != doorG))
                {
                    b.bm_broken = true;
                    b.bm_disabled = true;
                    b.p1->nd_damaged = true;
                    b.p2->nd_damaged = true;
                }
            }
            // Ensure every node of the torn-off door collides cleanly with the ground instead of falling through!
            for (int i = 0; i < ar_num_nodes; ++i)
            {
                if (panelGroup[static_cast<size_t>(i)] == doorG)
                {
                    ar_nodes[i].nd_no_ground_contact = false;
                    ar_nodes[i].nd_damaged = true;
                }
            }
        }
    }
}

void Actor::Disassemble()
{
    if (!ar_nodes || !ar_beams || ar_num_nodes <= 0) return;
    CalculateAveragePosition();
    const Vector3 center = m_avg_node_position;
    const std::vector<int> panelGroup = BuildNodePanelGroups(*this);

    ar_disassembled = true;

    // 1. Detach all wheels cleanly
    for (int w = 0; w < ar_num_wheels; ++w)
        ar_wheels[w].wh_is_detached = true;

    // Retain the beams that give each detached panel and wheel its shape.
    for (int i = 0; i < ar_num_beams; ++i)
    {
        beam_t& b = ar_beams[i];
        if (b.bm_disabled || !b.p1 || !b.p2) continue;

        const int g1 = panelGroup[static_cast<size_t>(b.p1->pos)];
        const int g2 = panelGroup[static_cast<size_t>(b.p2->pos)];
        // Bounded wheel spokes, hydros and shocks may be structural members of one panel.
        if (IsPanelAttachment(*this, b, g1, g2))
        {
            b.bm_broken = true;
            b.bm_disabled = true;
            b.bm_disassembled = true;
            b.p1->nd_damaged = true;
            b.p2->nd_damaged = true;
        }
    }

    // Disassembly is clean mechanical unbolting, never a crash impact or fuel-tank rupture.
    m_prev_broken_for_fire = GetBrokenBeamCount();
    m_prev_deformed_for_fire = GetDeformedBeamCount();
    m_recent_impact_heat = 0.0f;
    ar_fire_risk = 0.0f;

    // Ensure no detached non-cinecam node can ever fall endlessly through the floor!
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (ar_nodes[i].nd_no_ground_contact && !ar_nodes[i].nd_cinecam_node)
        {
            if (GetNumActiveConnectedBeams(i) == 0 || panelGroup[static_cast<size_t>(i)] != 1)
                ar_nodes[i].nd_no_ground_contact = false;
        }
    }

    // 3. Coherent per-panel gentle outward nudge so detached panels separate cleanly onto the ground
    std::unordered_map<int, Vector3> groupCenters;
    std::unordered_map<int, int> groupCounts;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        int g = panelGroup[static_cast<size_t>(i)];
        groupCenters[g] += ar_nodes[i].AbsPosition;
        groupCounts[g] += 1;
    }
    for (auto& kv : groupCenters)
        kv.second /= static_cast<float>(std::max(1, groupCounts[kv.first]));

    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (ar_nodes[i].nd_immovable) continue;
        int g = panelGroup[static_cast<size_t>(i)];
        if (g == 1) continue; // Keep main chassis grounded while sub-panels pop off cleanly
        Vector3 dir = groupCenters[g] - center;
        float dist = dir.length();
        if (dist > 0.05f) dir /= dist;
        else dir = Vector3(0.0f, 1.0f, 0.0f);
        ar_nodes[i].Velocity += dir * 2.2f + Vector3(0.0f, 1.2f, 0.0f);
    }
}

void Actor::Explode()
{
    if (!ar_nodes || !ar_beams || ar_num_nodes <= 0) return;
    CalculateAveragePosition();
    const Vector3 blastOrigin = m_avg_node_position - Vector3(0.0f, 0.35f, 0.0f);
    const std::vector<int> panelGroup = BuildNodePanelGroups(*this);

    // 1. Detach all wheels cleanly and kill residual drive torque/spin
    for (int w = 0; w < ar_num_wheels; ++w)
    {
        ar_wheels[w].wh_is_detached = true;
        ar_wheels[w].wh_torque = 0.0f;
        ar_wheels[w].wh_speed = 0.0f;
        ar_wheels[w].wh_avg_speed = 0.0f;
        ar_wheels[w].wh_last_torque = 0.0f;
        ar_wheels[w].wh_last_retorque = 0.0f;
    }

    // Surviving beams deform under impact through the normal soft-body solver.
    for (int i = 0; i < ar_num_beams; ++i)
    {
        beam_t& b = ar_beams[i];
        if (b.bm_disabled || !b.p1 || !b.p2) continue;

        const int g1 = panelGroup[static_cast<size_t>(b.p1->pos)];
        const int g2 = panelGroup[static_cast<size_t>(b.p2->pos)];

        if (IsPanelAttachment(*this, b, g1, g2))
        {
            b.bm_broken = true;
            b.bm_disabled = true;
        }

    }

    // Ensure no detached non-cinecam node ever falls endlessly through the floor (which also prevented
    // exploded_AABB from expanding to -80m below the map and falsely overlapping neighboring cars!)
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (ar_nodes[i].nd_no_ground_contact && !ar_nodes[i].nd_cinecam_node)
        {
            if (GetNumActiveConnectedBeams(i) == 0 || panelGroup[static_cast<size_t>(i)] != 1)
                ar_nodes[i].nd_no_ground_contact = false;
        }
    }

    // 3. Compute coherent per-panel blast velocity + subtle per-node crumple impulse
    std::unordered_map<int, Vector3> groupCenters;
    std::unordered_map<int, int> groupCounts;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        int g = panelGroup[static_cast<size_t>(i)];
        groupCenters[g] += ar_nodes[i].AbsPosition;
        groupCounts[g] += 1;
    }
    for (auto& kv : groupCenters)
        kv.second /= static_cast<float>(std::max(1, groupCounts[kv.first]));

    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (ar_nodes[i].nd_immovable) continue;
        ar_nodes[i].nd_damaged = true;

        int g = panelGroup[static_cast<size_t>(i)];
        if (g == 1)
        {
            // BeamNG-style in-place detonation: main chassis stays grounded on its position
            // with a realistic vertical blast shudder & crumple (never flies away across the map!)
            float micro = 0.8f + 0.4f * static_cast<float>((i * 29) % 100) * 0.01f;
            ar_nodes[i].Velocity += Vector3(0.0f, 1.8f * micro, 0.0f);
            continue;
        }

        // Detachable panels (hood, doors, bumpers, tailgate) and wheels blast violently outward
        // relative to the car's own position!
        Vector3 gDelta = groupCenters[g] - blastOrigin;
        float gDist = gDelta.length();
        Vector3 gDir = (gDist > 0.05f) ? (gDelta / gDist) : Vector3(0.0f, 1.0f, 0.0f);

        const bool isWheelGroup = (g >= 1000);
        float baseSpeed = isWheelGroup
            ? Math::Clamp(7.2f / (gDist + 0.65f), 4.0f, 7.2f)
            : Math::Clamp(12.5f / (gDist + 0.55f), 6.5f, 12.5f);
        float upBoost = isWheelGroup ? 2.9f : 4.6f;

        Vector3 relPanel = ar_nodes[i].AbsPosition - groupCenters[g];
        Vector3 spinAxis = gDir.crossProduct(Vector3::UNIT_Y);
        if (spinAxis.squaredLength() < 0.01f) spinAxis = Vector3::UNIT_X;
        else spinAxis.normalise();
        // Low tumble spin on detached wheels so they settle naturally instead of driving away upright!
        Vector3 spinVel = spinAxis.crossProduct(relPanel) * (isWheelGroup ? 0.65f : 3.8f);

        if (isWheelGroup)
            ar_nodes[i].Velocity *= 0.25f;
        ar_nodes[i].Velocity += gDir * baseSpeed + Vector3(0.0f, upBoost, 0.0f) + spinVel;
    }

    ar_exploded = true;
    ar_fuel_level = 0.0f;
    ar_fire_zone = 3;
    ar_fire_intensity = 0.95f;
    ar_fire_burn_rem = 12.0f;
    ar_engine_seized = true;
    ar_battery_dead = true;
    ar_battery_charge = 0.0f;
    ar_battery_health = 0.0f;
    if (ar_engine)
    {
        ar_engine->setAcc(0.0f);
        ar_engine->setRPM(0.0f);
        ar_engine->setDamagePowerScale(0.0f);
        ar_engine->setBatteryCrankFactor(0.0f);
        ar_engine->setContact(false);
        ar_engine->setEngineDestroyed(true);
    }
    ar_explosion_events.push_back(ExplosionEvent{blastOrigin, 6.5f});
}

void Actor::ApplyExternalBlastImpulse(const Vector3& blastOrigin, float blastRadius, float blastStrength)
{
    if (!ar_nodes || ar_num_nodes <= 0) return;
    CalculateAveragePosition();
    const float centerDist = m_avg_node_position.distance(blastOrigin);
    if (centerDist > blastRadius + 3.5f) return;

    // If very close to an exploding vehicle (< 6m), shatter facing glass/panels and dent body
    const bool closeRange = (centerDist < 6.5f);
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (ar_nodes[i].nd_immovable) continue;
        Vector3 delta = ar_nodes[i].AbsPosition - blastOrigin;
        float dist = delta.length();
        if (dist > blastRadius) continue;

        Vector3 dir = (dist > 0.05f) ? (delta / dist) : Vector3(0.0f, 1.0f, 0.0f);
        float falloff = (1.0f - dist / blastRadius);
        float dv = Math::Clamp(blastStrength * falloff * falloff / (dist * 0.45f + 0.8f), 0.0f, 16.0f);
        ar_nodes[i].Velocity += dir * dv + Vector3(0.0f, dv * 0.32f, 0.0f);
        if (closeRange && dist < 6.0f)
            ar_nodes[i].nd_damaged = true;
    }
}

std::string Actor::GetDrivetrainString() const
{
    if (!ar_engine) return "TRAILER";
    if (ar_num_wheels <= 0 || !ar_nodes) return "N/A";
    Vector3 fwd = GetDirection();
    Vector3 center = m_avg_node_position;
    bool hasFront = false;
    bool hasRear = false;
    for (int i = 0; i < ar_num_wheels; ++i)
    {
        if (ar_wheels[i].wh_propulsed == WheelPropulsion::NONE) continue;
        if (!ar_wheels[i].wh_axis_node_0 || !ar_wheels[i].wh_axis_node_1) continue;
        Vector3 wpos = 0.5f * (ar_wheels[i].wh_axis_node_0->AbsPosition + ar_wheels[i].wh_axis_node_1->AbsPosition);
        float proj = (wpos - center).dotProduct(fwd);
        if (proj >= 0.0f) hasFront = true;
        else hasRear = true;
    }
    if (hasFront && hasRear) return "AWD";
    if (hasFront) return "FWD";
    if (hasRear) return "RWD";
    return "2WD";
}

Ogre::Vector3 Actor::GetCouplerWorldPos(int idx) const
{
    if (!ar_nodes || idx < 0 || idx >= static_cast<int>(ar_couplers.size()))
        return m_avg_node_position;
    const auto& cd = ar_couplers[static_cast<size_t>(idx)];
    if (cd.nodeA == NODENUM_INVALID || cd.nodeA >= ar_num_nodes)
        return m_avg_node_position;
    if (cd.nodeB != NODENUM_INVALID && cd.nodeB < ar_num_nodes)
        return 0.5f * (ar_nodes[cd.nodeA].AbsPosition + ar_nodes[cd.nodeB].AbsPosition);
    return ar_nodes[cd.nodeA].AbsPosition;
}

Ogre::Vector3 Actor::GetCouplerVelocity(int idx) const
{
    if (!ar_nodes || idx < 0 || idx >= static_cast<int>(ar_couplers.size()))
        return Ogre::Vector3::ZERO;
    const auto& cd = ar_couplers[static_cast<size_t>(idx)];
    if (cd.nodeA == NODENUM_INVALID || cd.nodeA >= ar_num_nodes)
        return Ogre::Vector3::ZERO;
    if (cd.nodeB != NODENUM_INVALID && cd.nodeB < ar_num_nodes)
        return 0.5f * (ar_nodes[cd.nodeA].Velocity + ar_nodes[cd.nodeB].Velocity);
    return ar_nodes[cd.nodeA].Velocity;
}

float Actor::GetCouplerEffectiveMass(int idx) const
{
    if (!ar_nodes || idx < 0 || idx >= static_cast<int>(ar_couplers.size()))
        return 100.0f;
    const auto& cd = ar_couplers[static_cast<size_t>(idx)];
    if (cd.nodeA == NODENUM_INVALID || cd.nodeA >= ar_num_nodes)
        return 100.0f;
    if (cd.nodeB != NODENUM_INVALID && cd.nodeB < ar_num_nodes)
        return std::max(10.0f, ar_nodes[cd.nodeA].mass + ar_nodes[cd.nodeB].mass);
    return std::max(10.0f, ar_nodes[cd.nodeA].mass);
}

void Actor::AddCouplerForce(int idx, const Ogre::Vector3& force)
{
    if (!ar_nodes || idx < 0 || idx >= static_cast<int>(ar_couplers.size()))
        return;
    const auto& cd = ar_couplers[static_cast<size_t>(idx)];
    if (cd.nodeA == NODENUM_INVALID || cd.nodeA >= ar_num_nodes)
        return;
    if (cd.nodeB != NODENUM_INVALID && cd.nodeB < ar_num_nodes)
    {
        ar_nodes[cd.nodeA].Forces += force * 0.5f;
        ar_nodes[cd.nodeB].Forces += force * 0.5f;
    }
    else
    {
        ar_nodes[cd.nodeA].Forces += force;
    }
}

void Actor::CalcTriggersAndAnimators()
{
    // 1. Evaluate RoR triggers (authentic upstream Actor::CalcTriggers boundary semantics!)
    //    shortbound = contraction delta fraction (fires when curLen - restLen < -contractionLimit * restLen)
    //    longbound  = expansion delta fraction   (fires when curLen - restLen >  expansionLimit  * restLen)
    for (auto& tr : ar_triggers)
    {
        if (tr.blocker || tr.autoLock || tr.engineTrigger)
            continue;
        if (tr.nodeA < 0 || tr.nodeA >= ar_num_nodes || tr.nodeB < 0 || tr.nodeB >= ar_num_nodes)
            continue;
        if (tr.hookToggle)
        {
            // Upstream Actor::CalcTriggers: 'H'/'h' triggers request HOOK_LOCK / HOOK_UNLOCK of the hook group given as
            // long-bound (past longbound) or short-bound (past shortbound) action. Processed by RoRWorld once per frame.
            if (tr.nodeA >= static_cast<int>(ar_initial_node_positions.size()) ||
                tr.nodeB >= static_cast<int>(ar_initial_node_positions.size()))
                continue;
            const float restLenH = (ar_initial_node_positions[tr.nodeA] - ar_initial_node_positions[tr.nodeB]).length();
            if (restLenH < 1e-4f) continue;
            const float diffH = (ar_nodes[tr.nodeA].RelPosition - ar_nodes[tr.nodeB].RelPosition).length() - restLenH;
            const bool longH = diffH > tr.expansionLimit * restLenH;
            const bool shortH = !longH && diffH < -tr.contractionLimit * restLenH;
            tr.triggered = longH || shortH;
            if (tr.triggered)
            {
                const int grp = longH ? tr.longBoundKey : tr.shortBoundKey;
                const bool lock = tr.hookLock; // 'h' takes precedence upstream (checked first)
                const bool unlock = tr.hookUnlock;
                PendingHookRequest rq{grp, unlock ? false : lock};
                if (std::find(m_pending_hook_requests.begin(), m_pending_hook_requests.end(), rq) == m_pending_hook_requests.end())
                    m_pending_hook_requests.push_back(rq);
            }
            continue;
        }
        if (tr.nodeA >= static_cast<int>(ar_initial_node_positions.size()) ||
            tr.nodeB >= static_cast<int>(ar_initial_node_positions.size()))
            continue;
        const float restLen = (ar_initial_node_positions[tr.nodeA] - ar_initial_node_positions[tr.nodeB]).length();
        if (restLen < 1e-4f) continue;
        const float curLen = (ar_nodes[tr.nodeA].RelPosition - ar_nodes[tr.nodeB].RelPosition).length();
        const float diffToL = curLen - restLen;

        // Upstream RoR: difftoBeamL > longbound * L (past expansion) or difftoBeamL < -shortbound * L (past contraction)
        // Small 0.002 tolerance on expansion ensures command-driven triggers whose beam maxes right at (1+longbound) still fire when commanded.
        const bool longHit  = (tr.expansionLimit > 0.0f) && (diffToL > (tr.expansionLimit - 0.002f) * restLen);
        const bool shortHit = (!longHit) && (tr.contractionLimit > 0.0f) && (diffToL < -tr.contractionLimit * restLen);
        tr.triggered = (shortHit || longHit);
        if (shortHit && tr.shortBoundKey >= 1 && tr.shortBoundKey <= MAX_COMMANDS)
            ar_command_key[tr.shortBoundKey].triggerInputValue = 1.0f;
        if (longHit && tr.longBoundKey >= 1 && tr.longBoundKey <= MAX_COMMANDS)
            ar_command_key[tr.longBoundKey].triggerInputValue = 1.0f;
    }

    // Animators run as hydros with animation flags (Actor::CalcAnimators, called from CalcHydros).
}


// Upstream Actor::CalcAnimators (land-vehicle sources ported 1:1; aero/boat sources evaluate to their idle
// values because Rixof vehicles have no aeroengines, wings or screwprops).
void Actor::CalcAnimators(const hydrobeam_t& hydrobeam, float& cstate, int& div)
{
    const BitMask_t f = hydrobeam.hb_anim_flags;
    const float param = hydrobeam.hb_anim_param;

    // boat rudder / throttle (no screwprops -> 0)
    if (f & ANIM_FLAG_BRUDDER) { cstate = 0.0f; div++; }
    if (f & ANIM_FLAG_BTHROTTLE) { cstate = 0.0f; div++; }

    if (ar_engine && (f & ANIM_FLAG_TORQUE))
    {
        float torque = ar_engine->getCrankFactor();
        if (torque <= 0.0f) torque = 0.0f;
        if (torque >= m_anim_previous_crank) cstate -= torque / 10.0f;
        else cstate = 0.0f;
        if (cstate <= -1.0f) cstate = -1.0f;
        m_anim_previous_crank = torque;
        div++;
    }

    if (ar_engine && (f & ANIM_FLAG_SHIFTER) && param == 3.0f) // sequential
    {
        const int shifter = ar_engine->getGear();
        if (shifter > m_anim_previous_gear) { cstate = 1.0f; m_anim_shift_timer = 0.2f; }
        if (shifter < m_anim_previous_gear) { cstate = -1.0f; m_anim_shift_timer = -0.2f; }
        m_anim_previous_gear = shifter;
        if (m_anim_shift_timer > 0.0f)
        {
            cstate = 1.0f;
            m_anim_shift_timer = std::max(0.0f, m_anim_shift_timer - m_step_dt);
        }
        if (m_anim_shift_timer < 0.0f)
        {
            cstate = -1.0f;
            m_anim_shift_timer = std::min(0.0f, m_anim_shift_timer + m_step_dt);
        }
        div++;
    }
    if (ar_engine && (f & ANIM_FLAG_SHIFTER) && param == 1.0f) // shifterman1, left/right
    {
        const int shifter = ar_engine->getGear();
        if (!shifter) cstate = -0.5f;
        else if (shifter < 0) cstate = 1.0f;
        else cstate -= static_cast<int>((shifter - 1.0) / 2.0);
        div++;
    }
    if (ar_engine && (f & ANIM_FLAG_SHIFTER) && param == 2.0f) // shifterman2, up/down
    {
        const int shifter = ar_engine->getGear();
        cstate = 0.5f;
        if (shifter < 0) cstate = 1.0f;
        if (shifter > 0) cstate = static_cast<float>(shifter % 2);
        div++;
    }
    if (ar_engine && (f & ANIM_FLAG_SHIFTER) && param == 4.0f) // shifterlin
    {
        const int shifter = ar_engine->getGear();
        const int numgears = ar_engine->getNumGears();
        cstate -= (shifter + 2.0f) / (numgears + 2.0f);
        div++;
    }
    if (f & ANIM_FLAG_PBRAKE) { cstate -= ar_parking_brake ? 1.0f : 0.0f; div++; }
    if (f & ANIM_FLAG_SPEEDO)
    {
        // upstream divides the wheel speed (m/s) by the speedo max (km/h) - kept as-is for identical motion
        cstate -= ar_wheel_speed / ar_speedo_max_kph * 3.0f;
        div++;
    }
    if (ar_engine && (f & ANIM_FLAG_TACHO)) { cstate -= ar_engine->getRPM() / ar_engine->getShiftUpRPM(); div++; }
    if (ar_engine && (f & ANIM_FLAG_TURBO)) { cstate -= ar_engine->getTurboPSI() * 3.34f / 67.0f; div++; }
    if (f & ANIM_FLAG_BRAKE) { cstate -= ar_brake; div++; }
    if (ar_engine && (f & ANIM_FLAG_ACCEL)) { cstate -= ar_engine->getAcc() + 0.06f; div++; }
    if (ar_engine && (f & ANIM_FLAG_CLUTCH)) { cstate -= std::fabs(1.0f - ar_engine->getClutch()); div++; }
    // aeroengine sources (ANIM_FLAG_RPM/THROTTLE/AETORQUE/AEPITCH/AESTATUS) need an aeroengine: none here

    const Vector3 n0vel = ar_nodes[0].Velocity;
    const float n0y = ar_nodes[0].AbsPosition.y;
    if (f & ANIM_FLAG_AIRSPEED)
    {
        const float groundKt = n0vel.length() * 1.9438f;
        const float airpressure = 101325.0f * std::pow(1.0f - 0.0065f * n0y / 288.15f, 5.24947f);
        const float airdensity = airpressure * 0.0000120896f;
        cstate -= groundKt * std::sqrt(airdensity / 1.225f) / 100.0f;
        div++;
    }
    if (f & ANIM_FLAG_VVI)
    {
        cstate -= n0vel.y * 196.85f / 6000.0f;
        cstate = Math::Clamp(cstate, -1.0f, 1.0f);
        div++;
    }
    if (f & ANIM_FLAG_ALTIMETER)
    {
        if (param == 3.0f)
        {
            const float alt = (n0y * 1.1811f) / 360.0f;
            cstate -= alt - static_cast<int>(alt);
        }
        if (param == 2.0f)
        {
            const float alt = n0y * 1.1811f / 3600.0f;
            cstate -= alt - static_cast<int>(alt);
            if (cstate <= -1.0f) cstate = -1.0f;
        }
        if (param == 1.0f)
        {
            cstate -= n0y * 1.1811f / 36000.0f;
            if (cstate <= -1.0f) cstate = -1.0f;
        }
        div++;
    }
    if (f & ANIM_FLAG_AOA) { cstate = Math::Clamp(cstate, -1.0f, 1.0f); div++; } // no wings -> aoa 0
    if (f & ANIM_FLAG_ROLL)
    {
        const Vector3 rollv = GetCameraRoll();
        const Vector3 dirv = GetCameraDir();
        const Vector3 upv = dirv.crossProduct(-rollv);
        float rollangle = Radian(std::asin(Math::Clamp(rollv.dotProduct(Vector3::UNIT_Y), -1.0f, 1.0f))).valueDegrees();
        if (upv.y < 0) rollangle = 180.0f - rollangle;
        cstate = rollangle / 180.0f;
        if (cstate >= 1.0f) cstate = cstate - 2.0f;
        div++;
    }
    if (f & ANIM_FLAG_PITCH)
    {
        const Vector3 dirv = GetCameraDir();
        cstate = Radian(std::asin(Math::Clamp(dirv.dotProduct(Vector3::UNIT_Y), -1.0f, 1.0f))).valueDegrees() / 90.0f;
        div++;
    }
    if (f & ANIM_FLAG_AIRBRAKE) { div++; }               // airbrake intensity 0
    if (f & ANIM_FLAG_FLAP) { cstate = 0.0f; div++; }   // FLAP_ANGLES[0]
}

void Actor::RecordLocalScrape(NodeNum_t nodeIdx, const Vector3& worldPos, const Vector3& worldVel, float intensity, float radius)
{
    if (intensity <= 1e-4f)
        return;
    // Coalesce stamps by nodeIdx (or within 10cm fallback) so 2000 Hz contacts stay O(1) and NEVER miss due to motion!
    constexpr float MERGE_SQ = 0.10f * 0.10f;
    for (auto& st : m_pending_scrapes)
    {
        const bool sameNode = (nodeIdx != NODENUM_INVALID && st.nodeIdx == nodeIdx);
        if (sameNode || (nodeIdx == NODENUM_INVALID && st.worldPos.squaredDistance(worldPos) < MERGE_SQ))
        {
            st.intensity = std::min(1.0f, st.intensity + intensity);
            st.radius = std::max(st.radius, radius);
            st.worldPos = worldPos;
            st.worldVel = st.worldVel * 0.65f + worldVel * 0.35f;
            return;
        }
    }
    if (m_pending_scrapes.size() < 128)
    {
        ScrapeStamp st;
        st.nodeIdx = nodeIdx;
        st.worldPos = worldPos;
        st.worldVel = worldVel;
        st.radius = Math::Clamp(radius, 0.20f, 0.42f);
        st.intensity = Math::Clamp(intensity, 0.0f, 1.0f);
        m_pending_scrapes.push_back(st);
    }
}

void Actor::UpdateSurfaceScratches(float dtUpdate)
{
    if (ar_state != ActorState::LOCAL_SIMULATED || ar_ongoing_reset || !ar_nodes || ar_num_nodes <= 0)
        return;
    dtUpdate = Math::Clamp(dtUpdate, 0.0f, 0.1f);
    const Vector3 fwd = GetDirection();
    const Vector3 up = GetUp();
    const Vector3 right = fwd.crossProduct(up).normalisedCopy();

    for (int i = 0; i < ar_num_nodes; ++i)
    {
        node_t& n = ar_nodes[i];
        if (n.nd_tyre_node || n.nd_rim_node || n.nd_cinecam_node)
            continue;

        // 1. Sliding abrasion against asphalt, walls, guardrails, rocks, or another vehicle
        const bool softGroundOnly = (!n.nd_has_mesh_contact && n.nd_last_collision_gm &&
            (n.nd_last_collision_gm->winter_class != 0 ||
             n.nd_last_collision_gm->fx_type == Collisions::FX_CLUMPY ||
             n.nd_last_collision_gm->fx_type == Collisions::FX_NONE));
        if ((n.nd_has_ground_contact || n.nd_has_mesh_contact) && !softGroundOnly)
        {
            const Vector3& slip = n.nd_last_collision_slip;
            const float slipLen = slip.length();
            if (slipLen > 0.75f)
            {
                const float forceMag = n.nd_last_collision_force.length();
                const float rate = (slipLen - 0.65f) * (0.12f + std::min(0.24f, forceMag * 0.000018f));
                const float add = Math::Clamp(rate * dtUpdate, 0.0f, 0.22f);
                if (add > 0.0005f)
                {
                    n.nd_scrape = std::min(1.0f, n.nd_scrape + add);
                    const float stampRad = Math::Clamp(0.24f + (slipLen - 1.0f) * 0.015f, 0.24f, 0.40f);
                    RecordLocalScrape(static_cast<NodeNum_t>(i), n.AbsPosition, slip, add * 1.35f, stampRad);
                    const float sf = slip.dotProduct(fwd);
                    const float su = slip.dotProduct(up);
                    const float sr = slip.dotProduct(right);
                    float dx = (std::fabs(sf) >= std::fabs(sr)) ? sf : sr;
                    float dy = su * 0.35f;
                    if (std::fabs(dx) < 0.20f) dx = (dx >= 0.0f ? 0.35f : -0.35f);
                    const float dl = std::sqrt(dx * dx + dy * dy);
                    if (dl > 0.05f)
                    {
                        dx /= dl; dy /= dl;
                        const float blend = Math::Clamp(add * 3.5f, 0.18f, 0.85f);
                        float nx = n.nd_scrape_dir_x * (1.0f - blend) + dx * blend;
                        float ny = n.nd_scrape_dir_y * (1.0f - blend) + dy * blend;
                        const float nl = std::sqrt(nx * nx + ny * ny);
                        if (nl > 0.05f) { n.nd_scrape_dir_x = nx / nl; n.nd_scrape_dir_y = ny / nl; }
                    }
                }
            }
        }
        // 2. Structural crumple folds chip & flake paint along real sheet-metal creases (~22cm radius)
        if (n.nd_damaged && n.nd_scrape < 0.56f)
        {
            const float creaseAdd = std::min(0.56f - n.nd_scrape, 0.42f * dtUpdate);
            n.nd_scrape += creaseAdd;
            if (creaseAdd > 0.002f)
                RecordLocalScrape(static_cast<NodeNum_t>(i), n.AbsPosition, fwd, creaseAdd * 1.05f, 0.22f);
        }
    }
}

void Actor::SetTyreKind(int kind)
{
    m_tyre_kind = (GetRunningGear() == 1) ? std::clamp(kind, 0, 2) : 0;
    for (int i = 0; i < ar_num_nodes; ++i)
        ar_nodes[i].nd_tyre_kind = static_cast<uint8_t>(m_tyre_kind);
}

int Actor::GetRunningGear() const
{
    if (ar_num_wheels <= 0)
        return 0;
    float r = 0.0f;
    for (int i = 0; i < ar_num_wheels; ++i)
        r += ar_wheels[i].wh_radius;
    r /= static_cast<float>(ar_num_wheels);
    // Tracked machines are built from rows of small road wheels.
    return (ar_num_wheels >= 8 && r < 0.33f) ? 2 : 1;
}

void Actor::SetTyrePressure(float psi)
{
    ar_tyre_pressure = Math::Clamp(psi, 10.0f, 100.0f);
    for (size_t w = 0; w < ar_wheel_pressure.size(); ++w)
    {
        if (w < ar_wheel_punctured.size() && !ar_wheel_punctured[w])
            ar_wheel_pressure[w] = ar_tyre_pressure;
    }
    ApplyWheelTyrePressures();
}

void Actor::SetWheelTyrePressure(int wheelIdx, float psi)
{
    if (wheelIdx < 0 || wheelIdx >= static_cast<int>(ar_wheel_pressure.size()))
        return;
    if (wheelIdx < static_cast<int>(ar_wheel_punctured.size()) && ar_wheel_punctured[static_cast<size_t>(wheelIdx)])
        return;
    ar_wheel_pressure[static_cast<size_t>(wheelIdx)] = Math::Clamp(psi, 10.0f, 100.0f);
    float sum = 0.0f;
    int cnt = 0;
    for (size_t w = 0; w < ar_wheel_pressure.size(); ++w)
    {
        if (w < ar_wheel_punctured.size() && ar_wheel_punctured[w]) continue;
        sum += ar_wheel_pressure[w];
        cnt++;
    }
    if (cnt > 0)
        ar_tyre_pressure = Math::Clamp(sum / static_cast<float>(cnt), 10.0f, 100.0f);
    ApplyWheelTyrePressures();
}

void Actor::ApplyWheelTyrePressures()
{
    const bool isHeavyTruck = (ar_engine && ar_engine->getEngineType() == 't') || (ar_total_mass > 4800.0f);
    const float refPsi = isHeavyTruck ? 75.0f : 34.0f;

    if (!m_wheel_tyre_beams.empty())
    {
        for (const auto& ref : m_wheel_tyre_beams)
        {
            if (ref.beamIdx < 0 || ref.beamIdx >= ar_num_beams) continue;
            beam_t& b = ar_beams[ref.beamIdx];
            if (!b.p1 || !b.p2 || b.bm_broken) continue;
            const int wi = ref.wheelIdx;
            const float wPsi = (wi >= 0 && wi < static_cast<int>(ar_wheel_pressure.size())) ? ar_wheel_pressure[static_cast<size_t>(wi)] : ar_tyre_pressure;
            const float defl = (wi >= 0 && wi < static_cast<int>(ar_wheel_deflation.size())) ? ar_wheel_deflation[static_cast<size_t>(wi)] : 0.0f;
            const bool shredded = (wi >= 0 && wi < static_cast<int>(ar_wheel_shredded.size())) ? ar_wheel_shredded[static_cast<size_t>(wi)] : false;
            const bool dualRing = (wi >= 0 && wi < ar_num_wheels && ar_wheels[wi].wh_num_rim_nodes > 0);
            const float ratio = Math::Clamp(wPsi / refPsi, 0.25f, 2.2f);
            float kScale = Math::Clamp(0.38f + 0.62f * ratio, 0.32f, 1.60f);
            float dScale = 1.0f;
            // Intact wheel pressure gently expands/compresses ALL tyre beams consistently around nominal radius
            float targetL = ref.baseL * (ref.isRadial ? Math::Clamp(0.955f + 0.045f * ratio, 0.945f, 1.028f) : 1.0f);
            if (defl > 0.001f || shredded)
            {
                // Always interpolate beam rest-length gradually via ar_wheel_deflation (never a 1-step explosive snap
                // that can catapult the rear wheel into the truck bed and launch the vehicle airborne!)
                const float effDefl = Math::Clamp(defl, 0.0f, 1.0f);
                const float geomTarget = (ref.rimTargetL > 0.005f) ? ref.rimTargetL : (ref.baseL * 0.72f);
                targetL = targetL * (1.0f - effDefl) + geomTarget * effDefl;
                if (shredded)
                {
                    // Bare metal rim rolling directly on concrete: keep dual-ring carcass moderately taut (>=0.28)
                    // so loose outer tyre nodes never flail/explode outward into stretched polygon spikes!
                    kScale = dualRing ? 0.28f : 0.92f;
                    dScale = dualRing ? 0.65f : 0.72f;
                }
                else if (dualRing)
                {
                    // Dual-ring flat tyre: soft sidewall & limp tread collapse cleanly onto inner steel rim
                    kScale = kScale * (1.0f - effDefl) + (ref.isRadial ? 0.08f : 0.14f) * effDefl;
                    dScale = 1.0f * (1.0f - effDefl) + 0.38f * effDefl;
                }
                else
                {
                    // Single-ring flat tyre: drops full sidewall height onto rim_radius with soft squishy flat-rubber compliance
                    kScale = kScale * (1.0f - effDefl) + (ref.isRadial ? 0.34f : 0.48f) * effDefl;
                    dScale = 1.0f * (1.0f - effDefl) + 0.45f * effDefl;
                }
            }
            const float minMass = std::max(1.0f, std::min(b.p1->mass, b.p2->mass));
            const float maxSafeK = std::max(ref.baseK, 0.085f * minMass / (PHYSICS_DT * PHYSICS_DT));
            b.k = std::min(ref.baseK * kScale, maxSafeK);
            b.d = ref.baseD * dScale;
            b.L = std::max(0.01f, targetL);
            b.refL = b.L;
        }
        return;
    }
    const float scale = 0.45f + 0.55f * (ar_tyre_pressure / 50.0f);
    for (const auto& kv : m_wheel_beam_base_k)
    {
        const int bi = kv.first;
        if (bi < 0 || bi >= ar_num_beams) continue;
        beam_t& b = ar_beams[bi];
        if (!b.p1 || !b.p2) continue;
        const float minMass = std::max(1.0f, std::min(b.p1->mass, b.p2->mass));
        const float maxSafeK = 0.085f * minMass / (PHYSICS_DT * PHYSICS_DT);
        b.k = std::min(kv.second * scale, maxSafeK);
    }
}

void Actor::AdjustTyrePressure(float deltaPsi)
{
    SetTyrePressure(ar_tyre_pressure + deltaPsi);
}

bool Actor::PunctureWheel(int wheelIdx)
{
    if (ar_num_wheels <= 0) return false;
    if (static_cast<int>(ar_wheel_punctured.size()) < ar_num_wheels)
    {
        ar_wheel_pressure.assign(static_cast<size_t>(ar_num_wheels), ar_tyre_pressure);
        ar_wheel_punctured.assign(static_cast<size_t>(ar_num_wheels), false);
        ar_wheel_shredded.assign(static_cast<size_t>(ar_num_wheels), false);
        ar_wheel_deflation.assign(static_cast<size_t>(ar_num_wheels), 0.0f);
        ar_wheel_heat_timer.assign(static_cast<size_t>(ar_num_wheels), 0.0f);
        ar_wheel_flat_run_timer.assign(static_cast<size_t>(ar_num_wheels), 0.0f);
    }
    if (wheelIdx < 0 || wheelIdx >= ar_num_wheels)
    {
        for (int w = 0; w < ar_num_wheels; ++w)
        {
            if (!ar_wheel_punctured[static_cast<size_t>(w)]) { wheelIdx = w; break; }
        }
        if (wheelIdx < 0 || wheelIdx >= ar_num_wheels) return false;
    }
    const size_t wi = static_cast<size_t>(wheelIdx);
    if (ar_wheel_punctured[wi]) return false;
    ar_wheel_punctured[wi] = true;
    ar_wheel_pressure[wi] = 0.0f;
    ar_wheel_deflation[wi] = std::max(ar_wheel_deflation[wi], 0.50f);
    ar_puncture_event_count++;
    ar_last_punctured_wheel = wheelIdx;
    // Lower flat tyre grip slightly so the vehicle pulls & squirms noticeably toward the flat side
    const wheel_t& wh = ar_wheels[wheelIdx];
    const float baseFric = (wi < ar_wheel_base_friction.size()) ? ar_wheel_base_friction[wi] : 1.0f;
    for (int k = 0; k < wh.wh_num_nodes; ++k)
        if (wh.wh_nodes[k]) wh.wh_nodes[k]->friction_coef = baseFric * 0.72f;
    SetTyrePressure(ar_tyre_pressure);
    return true;
}

bool Actor::ShredWheel(int wheelIdx)
{
    if (ar_num_wheels <= 0) return false;
    if (static_cast<int>(ar_wheel_shredded.size()) < ar_num_wheels)
    {
        ar_wheel_pressure.assign(static_cast<size_t>(ar_num_wheels), ar_tyre_pressure);
        ar_wheel_punctured.assign(static_cast<size_t>(ar_num_wheels), false);
        ar_wheel_shredded.assign(static_cast<size_t>(ar_num_wheels), false);
        ar_wheel_deflation.assign(static_cast<size_t>(ar_num_wheels), 0.0f);
        ar_wheel_heat_timer.assign(static_cast<size_t>(ar_num_wheels), 0.0f);
        ar_wheel_flat_run_timer.assign(static_cast<size_t>(ar_num_wheels), 0.0f);
    }
    if (wheelIdx < 0 || wheelIdx >= ar_num_wheels)
    {
        for (int w = 0; w < ar_num_wheels; ++w)
        {
            if (!ar_wheel_shredded[static_cast<size_t>(w)]) { wheelIdx = w; break; }
        }
        if (wheelIdx < 0 || wheelIdx >= ar_num_wheels) return false;
    }
    const size_t wi = static_cast<size_t>(wheelIdx);
    if (ar_wheel_shredded[wi]) return false;
    if (!ar_wheel_punctured[wi])
    {
        ar_wheel_punctured[wi] = true;
        ar_puncture_event_count++;
    }
    ar_wheel_shredded[wi] = true;
    ar_wheel_pressure[wi] = 0.0f;
    // Start at >= 0.42 deflation and collapse smoothly over ~0.14s (zero explosive 1-frame beam-snap launch!)
    ar_wheel_deflation[wi] = std::max(ar_wheel_deflation[wi], 0.42f);
    ar_last_punctured_wheel = wheelIdx;

    // Expose bare metal rim physically: drop grip to steel-on-asphalt (0.42); on dual-ring wheels disable outer rubber ground contact so inner steel rim rolls directly!
    const wheel_t& wh = ar_wheels[wheelIdx];
    const bool dualRing = (wh.wh_num_rim_nodes > 0);
    for (int k = 0; k < wh.wh_num_nodes; ++k)
    {
        if (!wh.wh_nodes[k]) continue;
        wh.wh_nodes[k]->friction_coef = 0.42f;
        if (dualRing)
            wh.wh_nodes[k]->nd_no_ground_contact = true;
    }
    for (int k = 0; k < wh.wh_num_rim_nodes; ++k)
    {
        if (wh.wh_rim_nodes[k])
            wh.wh_rim_nodes[k]->friction_coef = 0.42f;
    }
    SetTyrePressure(ar_tyre_pressure);
    return true;
}

bool Actor::IsWheelShredded(int wheelIdx) const
{
    if (wheelIdx < 0 || wheelIdx >= static_cast<int>(ar_wheel_shredded.size())) return false;
    return ar_wheel_shredded[static_cast<size_t>(wheelIdx)];
}

int Actor::GetShreddedWheelCount() const
{
    int cnt = 0;
    for (bool s : ar_wheel_shredded)
        if (s) ++cnt;
    return cnt;
}

void Actor::RepairTyres()
{
    const bool isHeavyTruck = (ar_engine && ar_engine->getEngineType() == 't') || (ar_total_mass > 4800.0f);
    const float defPsi = isHeavyTruck ? 75.0f : 34.0f;
    if (ar_tyre_pressure < 15.0f) ar_tyre_pressure = defPsi;
    ar_wheel_pressure.assign(static_cast<size_t>(std::max(0, ar_num_wheels)), ar_tyre_pressure);
    ar_wheel_punctured.assign(static_cast<size_t>(std::max(0, ar_num_wheels)), false);
    ar_wheel_shredded.assign(static_cast<size_t>(std::max(0, ar_num_wheels)), false);
    ar_wheel_deflation.assign(static_cast<size_t>(std::max(0, ar_num_wheels)), 0.0f);
    ar_wheel_heat_timer.assign(static_cast<size_t>(std::max(0, ar_num_wheels)), 0.0f);
    ar_wheel_flat_run_timer.assign(static_cast<size_t>(std::max(0, ar_num_wheels)), 0.0f);
    ar_puncture_event_count = 0;
    ar_last_punctured_wheel = -1;
    ResetTyreThermals();
    // Restore original rubber grip, re-enable tyre node ground contact & repair broken tyre beams
    for (int w = 0; w < ar_num_wheels; ++w)
    {
        const wheel_t& wh = ar_wheels[w];
        const float baseFric = (static_cast<size_t>(w) < ar_wheel_base_friction.size()) ? ar_wheel_base_friction[static_cast<size_t>(w)] : 1.0f;
        for (int k = 0; k < wh.wh_num_nodes; ++k)
        {
            if (!wh.wh_nodes[k]) continue;
            wh.wh_nodes[k]->friction_coef = baseFric;
            wh.wh_nodes[k]->nd_no_ground_contact = false;
        }
    }
    for (const auto& ref : m_wheel_tyre_beams)
    {
        if (ref.beamIdx >= 0 && ref.beamIdx < ar_num_beams)
        {
            beam_t& b = ar_beams[ref.beamIdx];
            if (b.bm_broken)
            {
                b.bm_broken = false;
                b.bm_disabled = false;
            }
        }
    }
    SetTyrePressure(ar_tyre_pressure);
}

int Actor::GetPuncturedWheelCount() const
{
    int cnt = 0;
    for (bool p : ar_wheel_punctured)
        if (p) ++cnt;
    return cnt;
}

void Actor::UpdateTyrePressureAndPunctures(float dtUpdate)
{
    if (ar_state != ActorState::LOCAL_SIMULATED || ar_ongoing_reset || ar_exploded || ar_num_wheels <= 0 || m_wheel_tyre_beams.empty())
        return;
    dtUpdate = Math::Clamp(dtUpdate, 0.0f, 0.1f);
    if (static_cast<int>(ar_wheel_punctured.size()) < ar_num_wheels || static_cast<int>(ar_wheel_shredded.size()) < ar_num_wheels)
        RepairTyres();

    const float speedMs = GetSpeedMs();
    const bool isHeavyTruck = (ar_engine && ar_engine->getEngineType() == 't') || (ar_total_mass > 4800.0f);
    const float refPsi = isHeavyTruck ? 75.0f : 34.0f;
    bool needsBeamRefresh = false;

    // 1. Detect genuine severe sidewall pinch-flats, multi-beam tyre failure, overinflation blowouts & fire blowouts
    //    (Calibrated so stock-pressure pickups & semi trucks easily survive curbs < half-wheel at 50-70 km/h and 1.5m+ ramp jumps!)
    std::vector<int> brokenBeams(static_cast<size_t>(ar_num_wheels), 0);
    for (const auto& ref : m_wheel_tyre_beams)
    {
        if (ref.beamIdx < 0 || ref.beamIdx >= ar_num_beams || ref.wheelIdx < 0 || ref.wheelIdx >= ar_num_wheels) continue;
        if (ar_beams[ref.beamIdx].bm_broken)
            brokenBeams[static_cast<size_t>(ref.wheelIdx)]++;
    }

    for (int w = 0; w < ar_num_wheels; ++w)
    {
        const size_t wi = static_cast<size_t>(w);
        const wheel_t& wh = ar_wheels[w];
        if (wh.wh_is_detached || !wh.wh_axis_node_0 || !wh.wh_axis_node_1)
            continue;

        // Measure true geometric sidewall crush directly from tread nodes to wheel axis (immune to dual-ring short sidewall beam length!)
        // Require >= 2 tread nodes crushed simultaneously so a single glitching node NEVER blows a healthy tyre!
        float top1Crush = 0.0f, top2Crush = 0.0f;
        const Vector3 a0 = wh.wh_axis_node_0->RelPosition;
        Vector3 ax = wh.wh_axis_node_1->RelPosition - a0;
        const float axLen = ax.normalise();
        const float rawRimR = (wh.wh_rim_radius > 0.04f && wh.wh_rim_radius < wh.wh_radius * 0.92f)
            ? wh.wh_rim_radius : (wh.wh_radius * 0.62f);
        const float sidewallH = std::max(0.08f, wh.wh_radius - rawRimR);
        if (axLen > 0.04f && wh.wh_radius > 0.14f)
        {
            for (int k = 0; k < wh.wh_num_nodes; ++k)
            {
                const node_t* nd = wh.wh_nodes[k];
                if (!nd) continue;
                const Vector3 rel = nd->RelPosition - a0;
                const Vector3 radVec = rel - ax * rel.dotProduct(ax);
                const float rNow = radVec.length();
                const float crush = (wh.wh_radius - rNow) / sidewallH; // 0.0 = round, 1.0 = crushed completely flat to rim metal!
                if (crush > top1Crush)
                {
                    top2Crush = top1Crush;
                    top1Crush = crush;
                }
                else if (crush > top2Crush)
                {
                    top2Crush = crush;
                }
            }
        }
        const float effSidewallCrush = top2Crush;
        const float crushDelta = effSidewallCrush - ar_wheels[w].wh_prev_crush;
        ar_wheels[w].wh_prev_crush = effSidewallCrush;

        if (!ar_wheel_punctured[wi])
        {
            const float psi = ar_wheel_pressure[wi];
            const float psiRatio = Math::Clamp(psi / refPsi, 0.25f, 3.0f);
            // Pressure-dependent durability curve (relative to each vehicle's nominal PSI — 34 PSI cars/pickups, 75 PSI semis!):
            //  - Stock pressure (0.80..1.25x): highest resilience — survives 50-70 km/h curb hits & 1.5-2m ramp jumps cleanly!
            //  - Underinflated (< 0.70x): softer compliance on small bumps, slightly easier rim pinch-flat on brutal high-speed slams
            //  - Overinflated (> 1.35x, e.g. 65-100 PSI on a car/pickup): taut/brittle casing blows noticeably easier on hard impacts!
            float crushThresh = 0.92f;
            float minBurstSpeedMs = 18.5f; // ~67 km/h at stock pressure
            if (psiRatio > 1.35f)
            {
                const float over = psiRatio - 1.35f;
                crushThresh = Math::Clamp(0.92f - over * 0.24f, 0.56f, 0.92f);
                minBurstSpeedMs = Math::Clamp(18.5f - over * 5.0f, 11.0f, 18.5f);
            }
            else if (psiRatio < 0.70f)
            {
                const float under = 0.70f - psiRatio;
                crushThresh = Math::Clamp(0.92f - under * 0.18f, 0.80f, 0.92f);
            }

            const bool structuralRip = (brokenBeams[wi] >= 3);
            // Require a genuine curb/impact shock (rapid crush spike, sharp hub vertical hit, or extreme rim bottom-out)
            // so smooth flat-asphalt cornering weight transfer NEVER causes phantom punctures!
            const Vector3 hubVel = 0.5f * (wh.wh_axis_node_0->Velocity + wh.wh_axis_node_1->Velocity);
            const bool shockImpulse = (crushDelta > 0.22f) || (std::fabs(hubVel.y) > 2.8f) || (effSidewallCrush > crushThresh + 0.24f);
            const bool severePinch = (speedMs > minBurstSpeedMs && effSidewallCrush > crushThresh && shockImpulse);
            bool fireBlew = false;
            if (ar_fire_intensity > 0.50f)
            {
                ar_wheel_heat_timer[wi] += dtUpdate * ar_fire_intensity;
                if (ar_wheel_heat_timer[wi] > 3.0f) fireBlew = true;
            }

            if (structuralRip || fireBlew || (severePinch && (effSidewallCrush > crushThresh + 0.18f || speedMs > 28.0f)))
            {
                ShredWheel(w);
                needsBeamRefresh = true;
            }
            else if (severePinch)
            {
                PunctureWheel(w);
                needsBeamRefresh = true;
            }
        }
        else
        {
            if (ar_wheel_deflation[wi] < 1.0f)
            {
                const float rate = ar_wheel_shredded[wi] ? 4.5f : 2.2f;
                ar_wheel_deflation[wi] = std::min(1.0f, ar_wheel_deflation[wi] + dtUpdate * rate);
                needsBeamRefresh = true;
            }
            // Driving fast (>30 km/h) on a flat tyre tears the carcass off the rim after ~2.2s!
            if (!ar_wheel_shredded[wi] && (brokenBeams[wi] >= 3 || speedMs > 8.5f))
            {
                ar_wheel_flat_run_timer[wi] += (brokenBeams[wi] >= 3) ? 3.0f : (dtUpdate * (speedMs / 10.0f));
                if (ar_wheel_flat_run_timer[wi] > 2.2f)
                {
                    ShredWheel(w);
                    needsBeamRefresh = true;
                }
            }
            // Rolling fast on a flat/bare rim throws realistic rim-scrape sparks on hard non-snow surfaces!
            if ((ar_wheel_shredded[wi] || ar_wheel_deflation[wi] > 0.80f) && speedMs > 6.5f && ar_spark_events.size() < 16)
            {
                bool onHardSurface = false;
                for (int k = 0; k < wh.wh_num_nodes && !onHardSurface; ++k)
                {
                    const node_t* nd = wh.wh_nodes[k];
                    if (!nd || !(nd->nd_has_ground_contact || nd->nd_has_mesh_contact)) continue;
                    const ground_model_t* gm = nd->nd_last_collision_gm;
                    if (nd->nd_has_mesh_contact || !gm || (gm->fx_type == Collisions::FX_HARD && gm->winter_class == 0))
                        onHardSurface = true;
                }
                for (int k = 0; k < wh.wh_num_rim_nodes && !onHardSurface; ++k)
                {
                    const node_t* nd = wh.wh_rim_nodes[k];
                    if (!nd || !(nd->nd_has_ground_contact || nd->nd_has_mesh_contact)) continue;
                    const ground_model_t* gm = nd->nd_last_collision_gm;
                    if (nd->nd_has_mesh_contact || !gm || (gm->fx_type == Collisions::FX_HARD && gm->winter_class == 0))
                        onHardSurface = true;
                }
                if (onHardSurface && wh.wh_axis_node_0 && wh.wh_axis_node_1)
                {
                    Vector3 rimPos = 0.5f * (wh.wh_axis_node_0->AbsPosition + wh.wh_axis_node_1->AbsPosition);
                    rimPos.y -= std::max(0.12f, wh.wh_rim_radius * 0.90f);
                    SparkEvent sev;
                    sev.pos = rimPos;
                    sev.vel = -GetDirection() * speedMs * 0.4f + Vector3(0.0f, 1.5f, 0.0f);
                    sev.intensity = Math::Clamp(speedMs / (ar_wheel_shredded[wi] ? 18.0f : 25.0f), 0.30f, 1.0f);
                    ar_spark_events.push_back(sev);
                }
            }
        }
    }

    if (needsBeamRefresh)
        SetTyrePressure(ar_tyre_pressure);
}

void Actor::Refuel(float amountFrac)
{
    if (!HasIceEngine()) return;
    ar_fuel_level = Math::Clamp(ar_fuel_level + std::max(0.0f, amountFrac), 0.0f, 1.0f);
    // If engine only stopped because tank ran dry (NOT mechanical seizure or hydrolock), allow immediate restart!
    if (ar_fuel_level > 0.01f && !ar_engine_seized && !ar_hydrolocked && ar_engine_damage < 0.78f && ar_thermal_wear < 1.0f && ar_oil_seize_progress < 1.0f)
    {
        ar_engine->setEngineDestroyed(false);
        ar_engine->setDamagePowerScale(1.0f);
    }
}

std::vector<Actor::LandingLegPair> Actor::FindLandingLegPairs() const
{
    std::vector<LandingLegPair> out;
    for (int i = 0; i < static_cast<int>(ar_command_pairs.size()); ++i)
    {
        const auto& cp = ar_command_pairs[static_cast<size_t>(i)];
        std::string low = cp.description;
        StringUtil::toLowerCase(low);
        if (low.find("leg") != std::string::npos || low.find("feet") != std::string::npos ||
            low.find("foot") != std::string::npos || low.find("support") != std::string::npos ||
            low.find("stand") != std::string::npos || low.find("jack") != std::string::npos ||
            low.find("landing") != std::string::npos)
        {
            // described pairs: shortKey retracts (progress -> 0), longKey extends (matches RoRWorld coupling code)
            out.push_back({i, cp.shortKey, cp.longKey});
            return out;
        }
    }

    // Geometric fallback for undescribed commands (old `commands` format, e.g. the DAF semitrailers): only for
    // non-driveable actors so crane outriggers / tipper beds of trucks are never touched.
    if (ar_driveable != NOT_DRIVEABLE || ar_num_nodes <= 0 ||
        static_cast<int>(ar_initial_node_positions.size()) < ar_num_nodes)
        return out;
    float minGC = std::numeric_limits<float>::max();
    for (int i = 0; i < ar_num_nodes; ++i)
        if (!ar_nodes[i].nd_no_ground_contact && !ar_nodes[i].nd_cinecam_node)
            minGC = std::min(minGC, ar_initial_node_positions[i].y);
    if (minGC == std::numeric_limits<float>::max()) return out;
    std::vector<uint8_t> isWheelNode(static_cast<size_t>(ar_num_nodes), 0);
    for (int wi = 0; wi < ar_num_wheels; ++wi)
    {
        const auto& wh = ar_wheels[wi];
        if (wh.wh_axis_node_0) isWheelNode[wh.wh_axis_node_0->pos] = 1;
        if (wh.wh_axis_node_1) isWheelNode[wh.wh_axis_node_1->pos] = 1;
    }
    auto isFoot = [&](const node_t* n) {
        return n && !n->nd_tyre_node && !n->nd_rim_node && !n->nd_no_ground_contact && !n->nd_cinecam_node &&
               !isWheelNode[static_cast<size_t>(n->pos)] && ar_initial_node_positions[n->pos].y <= minGC + 0.25f;
    };
    for (int i = 0; i < static_cast<int>(ar_command_pairs.size()); ++i)
    {
        const auto& cp = ar_command_pairs[static_cast<size_t>(i)];
        if (cp.isRotator) continue;
        for (int bi : cp.beamIndices)
        {
            if (bi < 0 || bi >= ar_num_beams) continue;
            const beam_t& b = ar_beams[bi];
            const bool f1 = isFoot(b.p1), f2 = isFoot(b.p2);
            if (f1 == f2) continue;
            const node_t* foot = f1 ? b.p1 : b.p2;
            const node_t* other = f1 ? b.p2 : b.p1;
            const float rise = ar_initial_node_positions[other->pos].y - ar_initial_node_positions[foot->pos].y;
            if (std::fabs(rise) < 0.3f) continue;
            // the key that contracts this beam lifts the foot when the other node sits above it
            int contractKey = 0, extendKey = 0;
            for (int k : {cp.shortKey, cp.longKey})
            {
                if (k < 1 || k > MAX_COMMANDS) continue;
                for (const auto& cb : ar_command_key[k].beams)
                    if (cb.cmb_beam_index == bi) (cb.cmb_is_contraction ? contractKey : extendKey) = k;
            }
            if (!contractKey || !extendKey) continue;
            out.push_back(rise > 0.0f ? LandingLegPair{i, contractKey, extendKey} : LandingLegPair{i, extendKey, contractKey});
            break;
        }
    }
    return out;
}

int Actor::FindLandingLegCommandPair() const
{
    const auto legs = FindLandingLegPairs();
    return legs.empty() ? -1 : legs.front().pairIdx;
}

bool Actor::SetLandingLegsExtended(bool extended)
{
    const auto legs = FindLandingLegPairs();
    if (legs.empty())
        return false;
    for (const auto& leg : legs)
    {
        const int targetKey = extended ? leg.extendKey : leg.retractKey;
        const int otherKey = extended ? leg.retractKey : leg.extendKey;
        if (otherKey >= 1 && otherKey <= MAX_COMMANDS)
        {
            ar_command_key[otherKey].playerInputValue = 0.0f;
            for (auto& cb : ar_command_key[otherKey].beams)
                if (cb.cmb_state) cb.cmb_state->auto_moving_mode = 0;
        }
        if (targetKey >= 1 && targetKey <= MAX_COMMANDS)
        {
            for (auto& cb : ar_command_key[targetKey].beams)
            {
                if (cb.cmb_state)
                    cb.cmb_state->auto_moving_mode = static_cast<int8_t>(cb.cmb_is_contraction ? -2 : 2);
            }
        }
    }
    return true;
}

bool Actor::AreLandingLegsExtended() const
{
    const auto legs = FindLandingLegPairs();
    if (legs.empty())
        return false;
    const auto& leg = legs.front();
    const auto& cp = ar_command_pairs[static_cast<size_t>(leg.pairIdx)];
    const float progress = ComputeCommandPairProgress(cp); // 0 at shortBound .. 1 at longBound
    return ((leg.retractKey == cp.shortKey) ? progress : 1.0f - progress) > 0.55f;
}

void Actor::ToggleCruiseControl()
{
    if (!ar_engine || !ar_engine->isRunning())
    {
        ar_cc_enabled = false;
        ar_cc_integral = 0.0f;
        return;
    }
    if (ar_cc_enabled)
    {
        ar_cc_enabled = false;
        ar_cc_integral = 0.0f;
        ar_engine->autoSetAcc(m_user_throttle);
    }
    else
    {
        const float curSpeed = std::max(GetSpeedMs(), std::fabs(ar_wheel_speed));
        // Default: at least 30 km/h; a 'cruisecontrol' directive lets it engage down to its min speed.
        const float floorMs = ar_cc_has_directive ? CruiseMinSpeedMs() : 8.333f;
        ar_cc_target_speed_ms = Math::Clamp(std::max(curSpeed, floorMs), CruiseMinSpeedMs(), CruiseMaxSpeedMs());
        ar_cc_integral = 0.0f;
        ar_cc_enabled = true;
    }
}

void Actor::SetCruiseControl(bool enabled, float targetSpeedMs)
{
    if (!enabled || !ar_engine || !ar_engine->isRunning())
    {
        ar_cc_enabled = false;
        ar_cc_integral = 0.0f;
        if (ar_engine) ar_engine->autoSetAcc(m_user_throttle);
        return;
    }
    const float curSpeed = std::max(GetSpeedMs(), std::fabs(ar_wheel_speed));
    const float floorMs = ar_cc_has_directive ? CruiseMinSpeedMs() : 8.333f;
    if (targetSpeedMs > 0.0f)
        ar_cc_target_speed_ms = Math::Clamp(targetSpeedMs, CruiseMinSpeedMs(), CruiseMaxSpeedMs());
    else if (ar_cc_target_speed_ms < CruiseMinSpeedMs())
        ar_cc_target_speed_ms = Math::Clamp(std::max(curSpeed, floorMs), CruiseMinSpeedMs(), CruiseMaxSpeedMs());
    ar_cc_integral = 0.0f;
    ar_cc_enabled = true;
}

void Actor::AdjustCruiseSpeed(float deltaKmh)
{
    const float curKmh = ar_cc_target_speed_ms * 3.6f;
    ar_cc_target_speed_ms = Math::Clamp((curKmh + deltaKmh) / 3.6f, CruiseMinSpeedMs(), CruiseMaxSpeedMs());
}

bool Actor::RepairInPlaceStep(float dtSec)
{
    if (ar_num_nodes <= 0 || !ar_nodes || ar_num_beams <= 0 || !ar_beams)
        return false;

    const float alpha = Math::Clamp(dtSec * 4.0f, 0.02f, 0.45f);
    bool stillDamaged = false;

    // 1. Heal broken/deformed beams smoothly back toward initial lengths & strengths
    for (int i = 0; i < ar_num_beams; ++i)
    {
        beam_t& b = ar_beams[i];
        if (b.bm_broken || b.bm_disabled)
        {
            b.bm_broken = false;
            b.bm_disabled = false;
            stillDamaged = true;
        }
        if (i < static_cast<int>(ar_initial_beam_strengths.size()))
        {
            b.strength = ar_initial_beam_strengths[i];
            b.maxposstress = ar_initial_beam_maxposstress[i];
            b.maxnegstress = ar_initial_beam_maxnegstress[i];
            b.minmaxposnegstress = ar_initial_beam_minmaxstress[i];
        }
        if (i < static_cast<int>(ar_initial_beam_lengths.size()) &&
            b.bm_type == BEAM_NORMAL && b.bounded == NOSHOCK)
        {
            const float targetL = ar_initial_beam_lengths[i];
            const float diff = targetL - b.L;
            if (std::fabs(diff) > 0.0015f)
            {
                b.L += diff * alpha;
                if (std::fabs(targetL - b.L) > 0.002f) stillDamaged = true;
                else b.L = targetL;
            }
            else
            {
                b.L = targetL;
            }
            b.refL = targetL;
        }
        b.stress = 0.0f;
        b.bm_disassembled = false;
    }

    // 2. Smoothly pull badly displaced chassis nodes back toward the current chassis orientation
    if (ar_initial_node_positions.size() >= static_cast<size_t>(ar_num_nodes))
    {
        const Vector3 fwd = GetDirection();
        const Vector3 up = GetUp();
        Vector3 right = fwd.crossProduct(up);
        if (right.squaredLength() < 1e-4f) right = Vector3::UNIT_Z;
        else right.normalise();
        const Vector3 orthoUp = right.crossProduct(fwd).normalisedCopy();

        // Build rest-pose chassis frame from initial node positions
        Vector3 restFwd(-1.0f, 0.0f, 0.0f);
        if (ar_main_camera_node_pos >= 0 && ar_main_camera_node_pos < ar_num_nodes &&
            ar_main_camera_node_dir >= 0 && ar_main_camera_node_dir < ar_num_nodes)
        {
            Vector3 d = ar_initial_node_positions[ar_main_camera_node_pos] - ar_initial_node_positions[ar_main_camera_node_dir];
            if (d.squaredLength() > 1e-4f) restFwd = d.normalisedCopy();
        }
        Vector3 restUp = Vector3::UNIT_Y;
        Vector3 restRight = restFwd.crossProduct(restUp);
        if (restRight.squaredLength() < 1e-4f) restRight = Vector3::UNIT_Z;
        else restRight.normalise();
        restUp = restRight.crossProduct(restFwd).normalisedCopy();

        Vector3 curCtr = Vector3::ZERO;
        Vector3 restCtr = Vector3::ZERO;
        int restCnt = 0;
        for (int i = 0; i < ar_num_nodes; ++i)
        {
            if (ar_nodes[i].nd_tyre_node || ar_nodes[i].nd_cinecam_node) continue;
            curCtr += ar_nodes[i].AbsPosition;
            restCtr += ar_initial_node_positions[i];
            restCnt++;
        }
        if (restCnt > 0)
        {
            curCtr /= static_cast<float>(restCnt);
            restCtr /= static_cast<float>(restCnt);
        }
        else
        {
            curCtr = GetOrbitCenter();
        }

        for (int i = 0; i < ar_num_nodes; ++i)
        {
            node_t& n = ar_nodes[i];
            if (n.nd_damaged)
            {
                if (alpha >= 0.2f || !stillDamaged) n.nd_damaged = false;
                else stillDamaged = true;
            }
            if (n.nd_scrape > 0.0f)
            {
                n.nd_scrape = std::max(0.0f, n.nd_scrape - alpha * 1.6f);
                if (n.nd_scrape > 0.02f) stillDamaged = true;
            }
            if (n.nd_immovable) continue;
            const Vector3 rel = ar_initial_node_positions[i] - restCtr;
            const Vector3 idealWorld = curCtr + fwd * rel.dotProduct(restFwd)
                                              + right * rel.dotProduct(restRight)
                                              + orthoUp * rel.dotProduct(restUp);
            const Vector3 err = idealWorld - n.AbsPosition;
            if (err.squaredLength() > 0.0004f)
            {
                n.AbsPosition += err * (alpha * 0.65f);
                n.RelPosition = n.AbsPosition - ar_origin;
                n.Velocity *= 0.82f;
                if (err.squaredLength() > 0.0025f) stillDamaged = true;
            }
        }
    }

    for (int i = 0; i < ar_num_wheels; ++i)
        ar_wheels[i].wh_is_detached = false;
    for (auto& sn : ar_slidenodes)
        sn.broken = false;

    for (auto& fb : ar_flexbodies)
    {
        if (fb.DecayLocalizedScrapes(alpha * 1.6f))
            stillDamaged = true;
    }

    if (!stillDamaged)
    {
        ar_airbags = {};
        ar_airbag_sensor = {};
        RepairTyres();
        CleanDirt();
        m_pending_scrapes.clear();
        for (int i = 0; i < ar_num_nodes; ++i)
            ar_nodes[i].nd_scrape = 0.0f;
        for (auto& fb : ar_flexbodies)
            fb.DecayLocalizedScrapes(1.0f);
        ar_engine_damage = 0.0f;
        ar_radiator_damage = 0.0f;
        ar_fuel_tank_damage = 0.0f;
        ar_oil_level = 1.0f;
        ar_coolant_level = 1.0f;
        ar_fuel_level = 1.0f;
        ar_engine_temp_c = HasIceEngine() ? s_thermal_cfg.normal_temp_c : ar_ambient_temp_c;
        ar_residual_heat = 0.0f;
        ar_coolant_pressure = 0.0f;
        ar_coolant_leak_flow = 0.0f;
        ar_thermal_wear = 0.0f;
        ar_oil_seize_progress = 0.0f;
        ar_oil_pressure_low = false;
        ar_engine_seized = false;
        ar_seize_sound_pending = false;
        ar_oil_burn_wear = 0.0f;
        ar_head_gasket_dmg = 0.0f;
        ar_cold_oil_viscosity = 0.0f;
        ar_diesel_runaway = false;
        ar_runaway_intensity = 0.0f;
        ar_rollover_oil_timer = 0.0f;
        ar_oil_event = 0;
        ar_fire_intensity = 0.0f;
        ar_fire_risk = 0.0f;
        ar_fuel_tank_heat = 0.0f;
        ar_fire_timer = 0.0f;
        ar_fire_burn_rem = 0.0f;
        ar_fire_zone = 0;
        ar_exploded = false;
        ar_disassembled = false;
        m_recent_impact_heat = 0.0f;
        m_prev_broken_for_fire = 0;
        m_prev_deformed_for_fire = 0;
        m_bike.fallen = m_bike.lifting = false;
        m_bike.wheelieCmd = m_bike.pitch = m_bike.pitchRate = 0.0f;
        m_susp.airTankPsi = 145.0f;
        ResetFloodState();
        ResetBrakeThermals();
        ResetBrakeHydraulics();
        ResetClutchThermals();
        ResetBattery();
        if (ar_engine)
        {
            ar_engine->setDamagePowerScale(1.0f);
            ar_engine->setEngineDestroyed(false);
            ar_engine->setRunaway(false, 0.0f);
            ar_engine->setColdOilViscosity(0.0f);
        }
    }
    else
    {
        ar_engine_damage *= (1.0f - alpha);
        ar_radiator_damage *= (1.0f - alpha);
        ar_fuel_tank_damage *= (1.0f - alpha);
        ar_oil_level = Math::Clamp(ar_oil_level + (1.0f - ar_oil_level) * alpha, 0.0f, 1.0f);
        ar_coolant_level = Math::Clamp(ar_coolant_level + (1.0f - ar_coolant_level) * alpha, 0.0f, 1.0f);
        ar_fuel_level = Math::Clamp(ar_fuel_level + (1.0f - ar_fuel_level) * alpha, 0.0f, 1.0f);
        const float targetTemp = HasIceEngine() ? s_thermal_cfg.normal_temp_c : ar_ambient_temp_c;
        ar_engine_temp_c += (targetTemp - ar_engine_temp_c) * alpha;
        ar_residual_heat *= (1.0f - alpha);
        ar_coolant_leak_flow *= (1.0f - alpha);
        ar_thermal_wear *= (1.0f - alpha);
        ar_oil_seize_progress *= (1.0f - alpha);
        ar_oil_burn_wear *= (1.0f - alpha);
        ar_head_gasket_dmg *= (1.0f - alpha);
        ar_diesel_runaway = false;
        ar_runaway_intensity = 0.0f;
        ar_rollover_oil_timer = 0.0f;
        ar_fire_intensity = std::max(0.0f, ar_fire_intensity - alpha * 1.5f);
        ar_fire_risk *= (1.0f - alpha);
        ar_fuel_tank_heat *= (1.0f - alpha);
        ar_fire_timer = 0.0f;
        ar_fire_burn_rem = 0.0f;
        if (ar_fire_intensity <= 0.01f) ar_fire_zone = 0;
        ar_exploded = false;
        ar_disassembled = false;
        ar_oil_pressure_low = (ar_oil_level < 0.28f) || (ar_engine_damage > 0.62f);
        ResetBrakeHydraulics();
        ResetBattery();
        if (ar_engine)
        {
            const bool stillDead = (ar_engine_damage >= 0.78f);
            if (!stillDead) { ar_engine_seized = false; ar_hydrolocked = false; }
            ar_intake_water *= (1.0f - alpha);
            ar_engine->setEngineDestroyed(stillDead);
            ar_engine->setRunaway(false, 0.0f);
            float pScale = (ar_engine_damage > 0.25f)
                ? (1.0f - 0.58f * Math::Clamp((ar_engine_damage - 0.25f) / 0.53f, 0.0f, 1.0f))
                : 1.0f;
            ar_engine->setDamagePowerScale(pScale);
        }
    }

    m_rigid_dirty = true;
    UpdateBoundingBoxes();
    CalculateAveragePosition();
    return stillDamaged;
}

NodeNum_t Actor::FindNearestNodeTo(const Vector3& worldPos, float maxDist, bool excludeTyres) const
{
    if (ar_num_nodes <= 0 || !ar_nodes) return NODENUM_INVALID;
    NodeNum_t best = NODENUM_INVALID;
    float bestDistSq = maxDist * maxDist;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (ar_nodes[i].nd_cinecam_node) continue;
        if (excludeTyres && ar_nodes[i].nd_tyre_node) continue;
        const float dSq = (ar_nodes[i].AbsPosition - worldPos).squaredLength();
        if (dSq < bestDistSq)
        {
            bestDistSq = dSq;
            best = static_cast<NodeNum_t>(i);
        }
    }
    return best;
}

NodeNum_t Actor::FindFrontOrRearTowNode(bool rear) const
{
    if (ar_num_nodes <= 0 || !ar_nodes) return NODENUM_INVALID;
    if (!rear && ar_explicit_tow_front >= 0 && ar_explicit_tow_front < ar_num_nodes)
        return static_cast<NodeNum_t>(ar_explicit_tow_front);
    if (rear && ar_explicit_tow_rear >= 0 && ar_explicit_tow_rear < ar_num_nodes)
        return static_cast<NodeNum_t>(ar_explicit_tow_rear);

    Vector3 fwd = GetDirection().normalisedCopy();
    if (fwd.squaredLength() < 0.01f) fwd = Vector3(-1, 0, 0);
    Vector3 up = GetUp().normalisedCopy();
    if (up.squaredLength() < 0.01f) up = Vector3::UNIT_Y;
    Vector3 right = fwd.crossProduct(up);
    if (right.squaredLength() < 0.01f) right = Vector3(0, 0, -1);
    right.normalise();
    const Vector3 targetDir = rear ? -fwd : fwd;

    // Exclude ALL wheel assembly nodes (tires, rims, AND hub axis nodes!) so tow ropes
    // never grab spinning hubs or steering knuckles.
    std::vector<uint8_t> wheelNode(static_cast<size_t>(ar_num_nodes), 0);
    for (int wi = 0; wi < ar_num_wheels; ++wi)
    {
        const wheel_t& w = ar_wheels[wi];
        if (w.wh_axis_node_0 && w.wh_axis_node_0->pos >= 0 && w.wh_axis_node_0->pos < ar_num_nodes)
            wheelNode[static_cast<size_t>(w.wh_axis_node_0->pos)] = 1;
        if (w.wh_axis_node_1 && w.wh_axis_node_1->pos >= 0 && w.wh_axis_node_1->pos < ar_num_nodes)
            wheelNode[static_cast<size_t>(w.wh_axis_node_1->pos)] = 1;
        for (int k = 0; k < w.wh_num_nodes; ++k)
            if (w.wh_nodes[k] && w.wh_nodes[k]->pos >= 0 && w.wh_nodes[k]->pos < ar_num_nodes)
                wheelNode[static_cast<size_t>(w.wh_nodes[k]->pos)] = 1;
        for (int k = 0; k < w.wh_num_rim_nodes; ++k)
            if (w.wh_rim_nodes[k] && w.wh_rim_nodes[k]->pos >= 0 && w.wh_rim_nodes[k]->pos < ar_num_nodes)
                wheelNode[static_cast<size_t>(w.wh_rim_nodes[k]->pos)] = 1;
    }

    // Core permanent chassis mask (BFS over permanent detacher_group==0 structural beams).
    // Unlike panelGroup==1, this KEEPS rigidly welded steel bumpers, crossmembers and rear hitches
    // that live in sub-panel flexbodies (e.g. Bukhanka, Sever 107, MTZ-80), while excluding
    // detachable plastic bumpers, doors, hoods and wheels!
    std::vector<uint8_t> inCoreChassis(static_cast<size_t>(ar_num_nodes), 0);
    for (int nid : ar_chassis_center_nodes)
    {
        if (nid >= 0 && nid < ar_num_nodes)
            inCoreChassis[static_cast<size_t>(nid)] = 1;
    }
    const bool hasCoreMask = (ar_chassis_center_nodes.size() >= 4);

    // Measure structural beam strength & permanent degree per node
    std::vector<int> beamDeg(static_cast<size_t>(ar_num_nodes), 0);
    std::vector<int> permDeg(static_cast<size_t>(ar_num_nodes), 0);
    std::vector<float> sumBreak(static_cast<size_t>(ar_num_nodes), 0.0f);
    if (ar_beams && ar_num_beams > 0)
    {
        for (int bi = 0; bi < ar_num_beams; ++bi)
        {
            const beam_t& b = ar_beams[bi];
            if (b.bm_disabled || b.bm_broken || !b.p1 || !b.p2) continue;
            if (b.bm_type != BEAM_NORMAL) continue;
            const int i1 = b.p1->pos;
            const int i2 = b.p2->pos;
            if (i1 < 0 || i1 >= ar_num_nodes || i2 < 0 || i2 >= ar_num_nodes) continue;
            beamDeg[static_cast<size_t>(i1)]++;
            beamDeg[static_cast<size_t>(i2)]++;
            if (b.detacher_group == 0)
            {
                permDeg[static_cast<size_t>(i1)]++;
                permDeg[static_cast<size_t>(i2)]++;
            }
            sumBreak[static_cast<size_t>(i1)] += b.strength;
            sumBreak[static_cast<size_t>(i2)] += b.strength;
        }
    }

    // Compute true geometric symmetry center of the permanent chassis bounding box along fwd/right/up
    // (immune to off-center camera anchors like Bukhanka's left-rail node 50 at z=-0.34!).
    float minF = 1e9f, maxF = -1e9f, minR = 1e9f, maxR = -1e9f, minU = 1e9f, maxU = -1e9f;
    int boxCnt = 0;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        const size_t si = static_cast<size_t>(i);
        if (ar_nodes[i].nd_tyre_node || ar_nodes[i].nd_rim_node || ar_nodes[i].nd_cinecam_node || wheelNode[si]) continue;
        if (beamDeg[si] < 3) continue;
        if (hasCoreMask && !inCoreChassis[si]) continue;
        const Vector3& p = ar_nodes[i].AbsPosition;
        const float pf = p.dotProduct(fwd);
        const float pr = p.dotProduct(right);
        const float pu = p.dotProduct(up);
        if (pf < minF) minF = pf;
        if (pf > maxF) maxF = pf;
        if (pr < minR) minR = pr;
        if (pr > maxR) maxR = pr;
        if (pu < minU) minU = pu;
        if (pu > maxU) maxU = pu;
        ++boxCnt;
    }
    const Vector3 ctr = (boxCnt >= 4)
        ? (fwd * (0.5f * (minF + maxF)) + right * (0.5f * (minR + maxR)) + up * (0.5f * (minU + maxU)))
        : GetPosition();

    float maxAlong = 0.0f;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        const size_t si = static_cast<size_t>(i);
        if (ar_nodes[i].nd_tyre_node || ar_nodes[i].nd_rim_node || ar_nodes[i].nd_cinecam_node || wheelNode[si]) continue;
        if (beamDeg[si] < 3) continue;
        const float al = (ar_nodes[i].AbsPosition - ctr).dotProduct(targetDir);
        if (al > maxAlong) maxAlong = al;
    }

    auto pickBest = [&](bool strictCore) -> NodeNum_t {
        NodeNum_t best = NODENUM_INVALID;
        float bestScore = -1e9f;
        const float minAlong = std::min(0.25f, maxAlong * 0.35f);
        for (int i = 0; i < ar_num_nodes; ++i)
        {
            const size_t si = static_cast<size_t>(i);
            if (ar_nodes[i].nd_tyre_node || ar_nodes[i].nd_rim_node || ar_nodes[i].nd_cinecam_node || wheelNode[si]) continue;
            if (strictCore)
            {
                if (beamDeg[si] < 3) continue;
                if (hasCoreMask && !inCoreChassis[si] && permDeg[si] < 4) continue;
            }
            const Vector3 rel = ar_nodes[i].AbsPosition - ctr;
            const float along = rel.dotProduct(targetDir);
            if (strictCore && along < minAlong) continue;

            // Strong lateral centering keeps ropes on centered front/rear tow points, NEVER on headlights or corners!
            const float lateral = std::fabs(rel.dotProduct(right));
            const float latPenalty = lateral * 4.2f + (lateral > 0.12f ? (lateral - 0.12f) * 4.5f : 0.0f);

            // Prefer bumper/frame height (~0.2m below center of mass); strongly penalize high hood/headlight/roof nodes
            const float relUp = rel.dotProduct(up);
            float upPenalty = 0.0f;
            if (relUp > 0.08f)
                upPenalty = (relUp - 0.08f) * 2.8f;
            else if (relUp < -0.75f)
                upPenalty = (-0.75f - relUp) * 1.0f;
            else
                upPenalty = std::fabs(relUp + 0.20f) * 0.22f;

            const float avgStr = (beamDeg[si] > 0) ? (sumBreak[si] / static_cast<float>(beamDeg[si])) : 0.0f;
            const float structuralBonus = std::min(avgStr / 400000.0f, 1.0f) * 0.18f
                                        + std::min(ar_nodes[i].mass / 30.0f, 1.0f) * 0.10f
                                        + (inCoreChassis[si] ? 0.08f : 0.0f);

            const float score = along - latPenalty - upPenalty + structuralBonus;
            if (score > bestScore)
            {
                bestScore = score;
                best = static_cast<NodeNum_t>(i);
            }
        }
        return best;
    };

    NodeNum_t best = pickBest(true);
    if (best == NODENUM_INVALID)
        best = pickBest(false);
    return (best != NODENUM_INVALID) ? best : static_cast<NodeNum_t>(0);
}
