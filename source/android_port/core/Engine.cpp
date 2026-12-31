/*
    This source file is part of Rigs of Rods
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2023 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#include "Engine.h"
#include "RoRActor.h"
#include "ApproxMath.h"

#include <algorithm>
#include <cmath>

using namespace Ogre;
using namespace RoR;

Engine::Engine(float _min_rpm, float _max_rpm, float torque, float reverse_gear, float neutral_gear, std::vector<float> forward_gears, float diff_ratio, Actor* actor)
    : m_actor(actor)
    , m_num_gears(static_cast<int>(forward_gears.size()))
    , m_braking_torque(-torque / 5.0f)
    , m_diff_ratio(diff_ratio)
    , m_engine_torque(torque)
    , m_stock_max_rpm(std::abs(_max_rpm))
    , m_engine_max_rpm(std::abs(_max_rpm))
    , m_engine_min_rpm(std::abs(_min_rpm))
    , m_engine_idle_rpm(std::min(std::abs(_min_rpm), 800.0f))
    , m_torque_curve(new TorqueCurve())
{
    m_full_rpm_range = (m_engine_max_rpm - m_engine_min_rpm);
    m_one_third_rpm_range = m_full_rpm_range / 3.0f;
    m_half_rpm_range = m_full_rpm_range / 2.0f;

    m_gear_ratios.push_back(-reverse_gear * diff_ratio);
    m_gear_ratios.push_back(neutral_gear * diff_ratio);
    for (float gear : forward_gears)
        m_gear_ratios.push_back(gear * diff_ratio);
    m_stock_ratios = m_gear_ratios;
    m_stock_diff_ratio = diff_ratio;
}

Engine::~Engine()
{
    delete m_torque_curve;
    m_torque_curve = nullptr;
}

void Engine::SetTurboOptions(int type, float tinertiaFactor, int nturbos, float param1, float param2, float param3, float param4, float param5, float param6, float param7, float param8, float param9, float param10, float param11)
{
    m_engine_has_turbo = true;
    m_engine_turbo_mode = NEW;
    m_num_turbos = std::min(nturbos, MAXTURBO);
    m_turbo_ver = type;
    m_turbo_inertia_factor = tinertiaFactor;

    if (param2 != 9999)
        m_turbo_engine_rpm_operation = param2;

    if (m_turbo_ver == 1)
    {
        for (int i = 0; i < m_num_turbos; i++)
            m_engine_addi_torque[i] = param1 / static_cast<float>(m_num_turbos);
    }
    else
    {
        float turbo_max_psi = param1;
        m_max_turbo_rpm = turbo_max_psi * 10000.0f;
        m_turbo_has_bov = (param3 == 1);
        if (param3 != 9999) m_min_bov_psi = param4;
        m_turbo_has_wastegate = (param5 == 1);
        if (param6 != 9999) m_min_wastegate_psi = param6 * 10000.0f;
        if (param7 != 9999)
        {
            m_turbo_wg_threshold_n = 1.0f - param7;
            m_turbo_wg_threshold_p = 1.0f + param7;
        }
        m_turbo_has_antilag = (param8 == 1);
        if (param9 != 9999) m_antilag_rand_chance = param9;
        if (param10 != 9999) m_antilag_min_rpm = param10;
        if (param11 != 9999) m_antilag_power_factor = param11;
    }
}

void Engine::SetEngineOptions(float einertia, char etype, float eclutch, float ctime, float stime, float pstime, float irpm, float srpm, float maximix, float minimix, float ebraking)
{
    m_engine_inertia = einertia;
    m_engine_type = etype;
    m_clutch_force = eclutch;

    if (ctime > 0) m_clutch_time = ctime;
    if (stime > 0) m_shift_time = stime;
    if (pstime > 0) m_post_shift_time = pstime;
    if (irpm > 0) m_engine_idle_rpm = irpm;
    if (srpm > 0) m_engine_stall_rpm = srpm;
    if (maximix > 0) m_max_idle_mixture = maximix;
    if (minimix > 0) m_min_idle_mixture = minimix;
    if (ebraking > 0) m_braking_torque = -ebraking;

    m_shift_time = std::max(0.0f, m_shift_time);
    m_post_shift_time = std::max(0.0f, m_post_shift_time);
    m_clutch_time = Math::Clamp(m_clutch_time, 0.0f, 0.9f * m_shift_time);
    m_engine_stall_rpm = Math::Clamp(m_engine_stall_rpm, 0.0f, 0.9f * m_engine_idle_rpm);

    if (etype == 'c')
    {
        m_engine_has_air = false;
        m_engine_has_turbo = false;
        m_engine_is_electric = false;
        if (m_clutch_force < 0.0f) m_clutch_force = 5000.0f;
    }
    else if (etype == 'e')
    {
        m_engine_is_electric = true;
        m_engine_has_air = false;
        m_engine_has_turbo = false;
        if (m_clutch_force < 0.0f) m_clutch_force = 5000.0f;
    }
    else
    {
        m_engine_is_electric = false;
        if (m_clutch_force < 0.0f) m_clutch_force = 10000.0f;
    }
}

void Engine::UpdateEngine(float dt, int doUpdate)
{
    // Speed limiter ceiling: cap the throttle while it is active; once it lifts (and no gear change is
    // shaping the throttle) hand the requested throttle back instead of waiting for the next input event.
    if (m_cur_acc > m_acc_limit)
    {
        m_cur_acc = std::max(0.0f, m_acc_limit);
        m_acc_limited = true;
    }
    else if (m_acc_limited && !m_shifting && !m_post_shifting)
    {
        m_cur_acc = std::min(m_auto_cur_acc, m_acc_limit);
        if (m_acc_limit >= 1.0f) m_acc_limited = false;
    }
    float acc = m_cur_acc;
    acc = std::max(getIdleMixture(), acc);
    acc = std::max(getPrimeMixture(), acc);
    if (m_runaway && m_engine_is_running && !m_engine_destroyed)
    {
        // Uncontrolled crankcase-oil combustion pins effective fueling wide open regardless of pedal/key!
        acc = std::max(acc, 0.86f + 0.14f * m_runaway_intensity);
    }

    if (m_engine_has_air)
    {
        m_air_pressure += dt * m_cur_engine_rpm;
        if (m_air_pressure > 50000.0f)
            m_air_pressure = 0.0f;
    }

    if (m_engine_has_turbo)
    {
        if (m_engine_turbo_mode == OLD)
        {
            float turbotorque = -m_cur_turbo_rpm[0] / 200000.0f;
            float turboInertia = 0.000003f;
            if (m_cur_turbo_rpm[0] < 200000.0f && m_engine_is_running && m_cur_acc > 0.06f)
                turbotorque += 1.5f * m_cur_acc * (m_cur_engine_rpm / std::max(1.0f, m_engine_max_rpm));
            else
                turbotorque += 0.1f * (m_cur_engine_rpm / std::max(1.0f, m_engine_max_rpm));
            m_cur_turbo_rpm[0] += dt * turbotorque / turboInertia;
        }
        else
        {
            for (int i = 0; i < m_num_turbos; i++)
            {
                float turbotorque = -m_cur_turbo_rpm[i] / std::max(1.0f, m_max_turbo_rpm);
                float turboBOVtorque = -m_turbo_bov_rpm[i] / std::max(1.0f, m_max_turbo_rpm);
                float turboInertia = 0.000003f * m_turbo_inertia_factor;

                float denom = std::max(1.0f, m_engine_max_rpm - m_turbo_engine_rpm_operation);
                if (m_cur_engine_rpm >= m_turbo_engine_rpm_operation)
                {
                    if (m_cur_turbo_rpm[i] <= m_max_turbo_rpm && m_engine_is_running && acc > 0.06f)
                    {
                        if (m_turbo_has_wastegate)
                        {
                            if (m_cur_turbo_rpm[i] < m_min_wastegate_psi * m_turbo_wg_threshold_p && !m_turbo_flutters)
                            {
                                turbotorque += 1.5f * acc * ((m_cur_engine_rpm - m_turbo_engine_rpm_operation) / denom);
                            }
                            else
                            {
                                m_turbo_flutters = true;
                                turbotorque -= (m_cur_turbo_rpm[i] / std::max(1.0f, m_max_turbo_rpm)) * 1.5f;
                            }
                            if (m_turbo_flutters && m_cur_turbo_rpm[i] < m_min_wastegate_psi * m_turbo_wg_threshold_n)
                                m_turbo_flutters = false;
                        }
                        else
                        {
                            turbotorque += 1.5f * acc * ((m_cur_engine_rpm - m_turbo_engine_rpm_operation) / denom);
                        }
                    }
                    else
                    {
                        turbotorque += 0.1f * ((m_cur_engine_rpm - m_turbo_engine_rpm_operation) / denom);
                    }

                    if (m_turbo_has_wastegate)
                    {
                        if (m_cur_turbo_rpm[i] > m_min_wastegate_psi * 0.95f)
                            turboInertia *= 0.7f;
                        else
                            turboInertia *= 1.3f;
                    }
                }

                if (!m_turbo_has_bov && m_cur_turbo_rpm[i] > 130000.0f && m_cur_acc < 0.06f)
                    turbotorque += turbotorque * 2.5f;

                if (m_turbo_has_antilag && m_cur_acc < 0.5f)
                {
                    float f = frand();
                    if (m_cur_engine_rpm > m_antilag_min_rpm && f > m_antilag_rand_chance)
                    {
                        if (m_cur_turbo_rpm[i] > m_max_turbo_rpm * 0.35f && m_cur_turbo_rpm[i] < m_max_turbo_rpm)
                            turbotorque -= turbotorque * (f * m_antilag_power_factor);
                    }
                }

                m_cur_turbo_rpm[i] += dt * turbotorque / std::max(1e-9f, turboInertia);

                if (m_turbo_has_bov)
                {
                    if (m_turbo_bov_rpm[i] < m_cur_turbo_rpm[i])
                        turboBOVtorque += 1.5f * acc * (m_cur_engine_rpm / std::max(1.0f, m_engine_max_rpm));
                    else
                        turboBOVtorque += 0.07f * (m_cur_engine_rpm / std::max(1.0f, m_engine_max_rpm));

                    if (m_cur_acc < 0.06f && m_cur_turbo_rpm[i] > m_min_bov_psi * 10000.0f)
                        m_turbo_bov_rpm[i] += dt * turboBOVtorque / (turboInertia * 0.1f);
                    else if (m_turbo_bov_rpm[i] < m_cur_turbo_rpm[i])
                        m_turbo_bov_rpm[i] += dt * turboBOVtorque / (turboInertia * 0.05f);
                    else
                        m_turbo_bov_rpm[i] += dt * turboBOVtorque / turboInertia;
                }
            }
        }
    }

    float totaltorque = 0.0f;
    const bool powered = (m_contact || m_runaway);

    if (m_engine_is_running && powered)
        totaltorque += m_braking_torque * m_cur_engine_rpm / std::max(1.0f, m_engine_max_rpm) * (1.0f - (m_runaway ? acc : m_cur_acc));
    else if (!powered || !m_starter)
        totaltorque += m_braking_torque;

    // Thick cold oil viscosity adds realistic viscous drag on sub-zero blocks until warmed up
    if (!m_engine_is_electric && m_cold_oil_viscosity > 0.01f && m_cur_engine_rpm > 50.0f)
    {
        totaltorque -= std::abs(m_braking_torque) * 0.24f * m_cold_oil_viscosity * (m_cur_engine_rpm / std::max(1.0f, m_engine_max_rpm));
    }

    if (m_cur_engine_rpm > 100.0f)
        totaltorque -= 8.0f * m_hydropump_state / (m_cur_engine_rpm * 0.105f * dt);

    // Dead traction battery immediately cuts power on electric motors (cannot drive at 0V!)
    if (m_engine_is_electric && m_battery_crank_factor <= 0.05f)
    {
        if (m_engine_is_running)
            this->stopEngine();
        m_cur_engine_torque = 0.0f;
    }

    const float rpmCeiling = m_runaway ? (m_engine_max_rpm * 1.32f) : (m_engine_max_rpm * 1.25f);
    if (m_engine_is_running && powered && m_cur_engine_rpm < rpmCeiling)
    {
        float coldPowerMul = 1.0f;
        if (!m_engine_is_electric && m_block_temp_c < 45.0f)
        {
            const float chill = Math::Clamp((45.0f - m_block_temp_c) / 80.0f, 0.0f, 1.0f);
            coldPowerMul = 1.0f - 0.16f * chill;
        }
        // Subtle post-start cold rough idle / cylinder misfire flutter (decays cleanly over ~10s)
        if (!m_engine_is_electric && m_cold_roughness > 0.01f)
        {
            const float decay = (0.075f + 0.12f * m_cur_acc + 0.08f * Math::Clamp((m_block_temp_c + 10.0f) / 40.0f, 0.0f, 1.0f));
            m_cold_roughness = std::max(0.0f, m_cold_roughness - dt * decay);
            m_misfire_phase += dt * (11.0f + 7.0f * m_cold_roughness);
            const float wave = std::sin(m_misfire_phase) * std::sin(m_misfire_phase * 2.37f + 0.8f);
            const float lowLoad = Math::Clamp(1.0f - m_cur_acc * 1.4f, 0.15f, 1.0f);
            m_cold_misfire = (wave > 0.42f) ? Math::Clamp((wave - 0.42f) * 1.8f * m_cold_roughness * lowLoad, 0.0f, 0.75f) : 0.0f;
            coldPowerMul *= (1.0f - 0.45f * m_cold_misfire);
        }
        else
        {
            m_cold_misfire = 0.0f;
        }
        const float runBoost = m_runaway ? (1.0f + 1.45f * m_runaway_intensity) : 1.0f;
        m_cur_engine_torque = getEnginePower() * acc * m_damage_power_scale * coldPowerMul * runBoost;
        totaltorque += m_cur_engine_torque;
    }
    else
    {
        m_cold_misfire = 0.0f;
    }

    if (!m_engine_is_electric && m_engine_is_running && m_cur_engine_rpm < m_engine_stall_rpm)
    {
        // Automatic transmission with torque converter never stalls solely from braking/drivetrain drag
        // (including during diesel runaway — to snuff runaway under load, use Manual/Semi-Auto gear + brake!)
        if (m_auto_mode == SimGearboxMode::AUTO && (m_contact || m_runaway) && !m_engine_destroyed)
        {
            m_cur_clutch = 0.0f;
            m_cur_clutch_torque = 0.0f;
            m_cur_engine_rpm = std::max(m_cur_engine_rpm, m_engine_stall_rpm + 120.0f);
        }
        else if (m_runaway)
        {
            // Authentic runaway snuff-out under high-gear brake load!
            m_runaway = false;
            m_runaway_intensity = 0.0f;
            this->stopEngine();
        }
        else
        {
            this->stopEngine();
        }
    }

    if (m_contact && !m_engine_is_running && !m_engine_destroyed)
    {
        if (m_starter && m_battery_crank_factor <= 0.05f)
        {
            // Dead battery: starter solenoid cannot turn engine over
            m_starter = 0;
            m_crank_timer = 0.0f;
            m_crank_cough = 0.0f;
        }
        else if (m_engine_is_electric)
        {
            if (m_starter) m_engine_is_running = true;
            m_crank_cough = 0.0f;
        }
        else
        {
            const float battCrank = Math::Clamp(m_battery_crank_factor, 0.05f, 1.0f);
            if (m_ignition_blocked)
            {
                // Flooded: the starter spins the engine at cranking speed, it never fires
                m_crank_cough = 0.0f;
                if (m_starter && m_cur_engine_rpm < 0.55f * m_engine_idle_rpm * battCrank)
                    totaltorque += m_engine_torque * battCrank * std::exp(-2.7f * m_cur_engine_rpm / std::max(1.0f, m_engine_idle_rpm)) - m_braking_torque;
            }
            else if (m_cold_factor > 0.02f || battCrank < 0.72f)
            {
                // Realistic cold / low-battery start: thick oil + weak battery slow cranking, compression-stroke chugging,
                // sporadic cylinder coughs, and multi-second catch time (light throttle helps!).
                const float cold = std::max(m_cold_factor, (1.0f - battCrank) * 0.65f);
                m_crank_cough = std::max(0.0f, m_crank_cough - dt * 4.2f);
                m_cough_cooldown = std::max(0.0f, m_cough_cooldown - dt);
                if (m_starter)
                {
                    if (m_crank_timer <= 1e-4f && m_cold_factor > 0.16f)
                        m_cold_start_event = 1; // cold cranking started
                    m_crank_timer += dt;
                    // Viscous cold oil + weaker battery caps cranking speed (140..420 RPM) with rhythmic compression pulses
                    const float coldPow = std::pow(cold, 1.15f);
                    const float crankCap = m_engine_idle_rpm * (0.58f - 0.36f * coldPow) * (0.45f + 0.55f * battCrank);
                    m_crank_phase += dt * std::max(70.0f, m_cur_engine_rpm) * (6.2831853f / 60.0f) * 2.0f;
                    const float compPulse = 1.0f + 0.30f * cold * std::sin(m_crank_phase);
                    const float starterScale = (1.0f - 0.62f * coldPow) * (0.45f + 0.55f * battCrank) * compPulse;
                    const float coldViscDrag = -m_braking_torque * (0.55f * m_cold_factor);
                    if (m_cur_engine_rpm < crankCap)
                    {
                        totaltorque += (m_engine_torque * starterScale * std::exp(-2.1f * m_cur_engine_rpm / std::max(1.0f, m_engine_idle_rpm)) - m_braking_torque) - coldViscDrag;
                    }
                    else
                    {
                        // Hold steady chugging cranking RPM near crankCap
                        totaltorque -= (m_cur_engine_rpm - crankCap) * 0.008f * m_engine_torque;
                    }

                    // Build catch progress (0°C ~1.4s, -15°C ~3.3s, -25°C ~4.8s, -35°C ~6.5s / 2nd attempt)
                    float throttleAssist = 1.0f;
                    if (m_cur_acc >= 0.08f && m_cur_acc <= 0.60f)
                        throttleAssist = 1.35f; // gentle throttle helps atomize / clear cold mix
                    else if (m_cur_acc > 0.85f && m_engine_type != 't')
                        throttleAssist = 0.82f; // flooring cold petrol slightly over-riches plugs
                    // The times above already hold a battery weakened by the frost: only its charge and wear count here.
                    const float needSec = (0.85f + 5.65f * std::pow(cold, 1.45f)) / std::max(0.35f, m_battery_charge_factor);
                    const float rpmReady = Math::Clamp(m_cur_engine_rpm / std::max(80.0f, crankCap * 0.72f), 0.35f, 1.15f);
                    m_cold_catch_progress += (dt * throttleAssist * rpmReady) / needSec;

                    // Sputtering cylinder coughs as combustion begins catching
                    if (m_cold_catch_progress > 0.34f && m_cough_cooldown <= 0.0f && std::sin(m_crank_phase) > 0.82f)
                    {
                        const float cStr = Math::Clamp((m_cold_catch_progress - 0.25f) * 1.25f, 0.30f, 1.0f);
                        m_crank_cough = cStr;
                        m_cough_cooldown = 0.26f + 0.28f * (1.0f - std::min(1.0f, m_cold_catch_progress));
                        totaltorque += m_engine_torque * (0.45f * cStr);
                    }

                    if (m_cold_catch_progress >= 1.0f)
                    {
                        m_engine_is_running = true;
                        m_starter = 0;
                        m_crank_timer = 0.0f;
                        m_cold_catch_progress = 0.0f;
                        m_crank_cough = 0.0f;
                        m_cur_engine_rpm = std::max(m_cur_engine_rpm, getEffectiveIdleRPM() * 0.90f);
                        m_cold_roughness = Math::Clamp(0.28f + 0.72f * m_cold_factor, 0.0f, 1.0f);
                        if (m_cold_factor > 0.16f) m_cold_start_event = 3; // caught cold & warming up
                    }
                    else if (m_crank_timer >= 5.2f)
                    {
                        // Starter thermal/battery duty pause — retains 62% progress so 2nd attempt fires up!
                        m_starter = 0;
                        m_crank_timer = 0.0f;
                        m_cold_catch_progress *= 0.62f;
                        m_cold_start_event = 2; // failed catch
                    }
                }
                else
                {
                    m_crank_timer = 0.0f;
                    m_cold_catch_progress = std::max(0.0f, m_cold_catch_progress - dt / 18.0f);
                }
            }
            else if (m_cur_engine_rpm < m_engine_idle_rpm)
            {
                m_crank_cough = 0.0f;
                if (m_starter)
                {
                    totaltorque += m_engine_torque * battCrank * std::exp(-2.7f * m_cur_engine_rpm / std::max(1.0f, m_engine_idle_rpm)) - m_braking_torque;
                    // A heavy flywheel takes long to reach the idle revs: a warm engine fires before, never later than a cold one.
                    m_cold_catch_progress += dt * std::max(0.35f, m_battery_charge_factor) / 0.85f;
                    if (m_cold_catch_progress >= 1.0f)
                    {
                        m_engine_is_running = true;
                        m_starter = 0;
                        m_cold_catch_progress = 0.0f;
                        m_cur_engine_rpm = std::max(m_cur_engine_rpm, getEffectiveIdleRPM() * 0.90f);
                    }
                }
                else
                    m_cold_catch_progress = std::max(0.0f, m_cold_catch_progress - dt / 18.0f);
            }
            else
            {
                m_engine_is_running = true;
                m_starter = 0;
                m_crank_cough = 0.0f;
            }
        }
    }
    else if (m_engine_is_running && m_starter)
    {
        m_starter = 0;
        m_crank_timer = 0.0f;
        m_crank_cough = 0.0f;
    }

    if (m_cur_gear != 0 && std::abs(m_gear_ratios[m_cur_gear + 1]) > 1e-6f)
    {
        totaltorque -= m_cur_clutch_torque / m_gear_ratios[m_cur_gear + 1];
    }

    m_cur_engine_rpm += dt * totaltorque / std::max(0.005f, m_engine_inertia);

    if (m_cur_gear != 0 && std::abs(m_gear_ratios[m_cur_gear + 1]) > 1e-6f)
    {
        const float gearRatio = m_gear_ratios[m_cur_gear + 1];
        // Torque converter protection on AUTO/SEMI-AUTO: smoothly declutch under hard braking before wheels can stall the engine
        if (m_auto_mode < SimGearboxMode::MANUAL && m_engine_is_running && !m_engine_is_electric)
        {
            const float wheelEquivRpm = m_cur_wheel_revolutions * gearRatio;
            const float tcReleaseRpm = std::max(m_engine_idle_rpm * 1.15f, m_engine_min_rpm * 0.90f);
            if (wheelEquivRpm < tcReleaseRpm && m_cur_acc < 0.08f)
            {
                const float slip = Math::Clamp((wheelEquivRpm - m_engine_stall_rpm) / std::max(100.0f, tcReleaseRpm - m_engine_stall_rpm), 0.0f, 1.0f);
                m_cur_clutch = std::min(m_cur_clutch, slip * slip);
            }
        }
        const float clutchGrip = Math::Clamp(m_clutch_grip_scale, 0.20f, 1.0f);
        float gear2 = (m_gear_ratios.size() > 2) ? std::abs(m_gear_ratios[2]) : std::abs(gearRatio);
        float force_threshold = 1.5f * std::max(m_engine_torque, getEnginePower()) * gear2 * clutchGrip;
        float gearboxspinner = m_cur_engine_rpm / gearRatio;
        float clutchForce = m_clutch_force * clutchGrip;
        if (dt > PHYSICS_DT)
        {
            // Keep explicit-Euler clutch-engine coupling numerically stable at coarse steps
            // without softening healthy clutches or altering 2000 Hz FULL/LIGHT behavior.
            const float g2I = gearRatio * gearRatio * std::max(0.005f, m_engine_inertia);
            const float maxAlpha = std::min(1.65f, std::max(1.50f, PHYSICS_DT * clutchForce / g2I));
            if (dt * clutchForce > maxAlpha * g2I)
                clutchForce = maxAlpha * g2I / dt;
        }
        m_cur_clutch_torque = (gearboxspinner - m_cur_wheel_revolutions) * m_cur_clutch * clutchForce;
        m_cur_clutch_torque = Math::Clamp(m_cur_clutch_torque, -force_threshold, +force_threshold);
        m_cur_clutch_torque *= 1.0f - approx_exp(-std::abs(gearboxspinner - m_cur_wheel_revolutions));

        // Physical clutch disc slip power (Watts = T_wheel * omega_wheel_slip == T_engine * omega_engine_slip).
        // Ignore normal elastic spring compliance of a fully-engaged clutch during donuts / full-throttle driving!
        if (m_engine_is_running && !m_engine_is_electric && m_cur_clutch > 0.03f)
        {
            const float rpmDiff = std::fabs(gearboxspinner - m_cur_wheel_revolutions);
            const float wheelTorque = std::fabs(m_cur_clutch_torque);
            const bool halfClutch = (m_cur_clutch < 0.94f) || (m_clutch_grip_scale < 0.92f);
            const float elasticRpm = wheelTorque / std::max(1.0f, m_cur_clutch * clutchForce);
            const float excessRpm = halfClutch ? rpmDiff : std::max(0.0f, rpmDiff - elasticRpm * 1.40f - 120.0f);
            const float excessOmega = excessRpm * (6.2831853f / 60.0f);
            if (excessOmega > 1.8f && wheelTorque > 25.0f)
            {
                const float slipScale = halfClutch ? 0.55f : 0.30f;
                m_clutch_slip_power_acc += wheelTorque * excessOmega * dt * slipScale;
                const float targetSlip = Math::Clamp((excessOmega - 1.8f) / 40.0f, 0.0f, 1.0f);
                m_clutch_slip_ratio += (targetSlip - m_clutch_slip_ratio) * Math::Clamp(dt * 10.0f, 0.0f, 1.0f);
            }
            else
            {
                m_clutch_slip_ratio *= std::max(0.0f, 1.0f - dt * 10.0f);
            }
        }
        else
        {
            m_clutch_slip_ratio *= std::max(0.0f, 1.0f - dt * 10.0f);
        }
    }
    else
    {
        m_cur_clutch_torque = 0.0f;
        m_clutch_slip_ratio *= std::max(0.0f, 1.0f - dt * 10.0f);
    }

    m_cur_engine_rpm = std::max(0.0f, m_cur_engine_rpm);

    if (m_auto_mode < SimGearboxMode::MANUAL)
    {
        if (m_shifting)
        {
            m_shift_clock += dt;
            if (m_shift_val)
            {
                float declutchTime = std::min(m_shift_time - m_clutch_time, m_clutch_time);
                if (declutchTime > 1e-6f && m_shift_clock <= declutchTime)
                {
                    float ratio = std::pow(1.0f - (m_shift_clock / declutchTime), 2.0f);
                    m_cur_clutch = std::min(ratio, m_cur_clutch);
                    m_cur_acc = std::min(ratio, m_auto_cur_acc);
                }
                else
                {
                    if (m_autoselect != NEUTRAL)
                    {
                        m_cur_gear += m_shift_val;
                        m_cur_gear = Math::Clamp(m_cur_gear, -1, m_num_gears);
                    }
                    m_shift_val = 0;
                }
            }

            if (m_shift_clock > m_shift_time)
            {
                setAcc(m_auto_cur_acc);
                m_shifting = 0;
                m_post_shifting = 1;
                m_post_shift_clock = 0.0f;
            }
            else if (!m_shift_val && m_cur_gear && m_clutch_time > 1e-6f && m_shift_clock >= (m_shift_time - m_clutch_time))
            {
                float timer = m_shift_clock - (m_shift_time - m_clutch_time);
                float ratio = std::sqrt(std::max(0.0f, timer / m_clutch_time));
                m_cur_acc = (m_auto_cur_acc / 2.0f) * ratio;
            }
        }

        if (m_post_shifting)
        {
            m_post_shift_clock += dt;
            if (m_post_shift_clock > m_post_shift_time || m_post_shift_time <= 1e-6f)
            {
                m_post_shifting = 0;
            }
            else if (m_auto_cur_acc > 0.0f)
            {
                float ratio = m_post_shift_clock / m_post_shift_time;
                m_cur_acc = (m_auto_cur_acc / 2.0f) + (m_auto_cur_acc / 2.0f) * ratio;
            }
            else if (m_cur_gear != 0 && std::abs(m_gear_ratios[m_cur_gear + 1]) > 1e-6f)
            {
                float gearboxspinner = m_cur_engine_rpm / m_gear_ratios[m_cur_gear + 1];
                if (m_cur_wheel_revolutions > gearboxspinner)
                {
                    float ratio = std::sqrt(m_post_shift_clock / m_post_shift_time);
                    m_cur_clutch = std::max(m_cur_clutch, ratio);
                }
            }
        }
    }

    if (m_auto_mode < SimGearboxMode::MANUAL || !m_has_manual_clutch_input)
    {
        // Auto clutch (also active in MANUAL mode when no manual clutch pedal is connected)
        float declutchRPM = m_engine_min_rpm * 0.75f + m_engine_stall_rpm * 0.25f;
        const bool runawayParked = m_runaway && m_auto_mode == SimGearboxMode::AUTO && m_actor && (m_actor->HasEffectiveParkingBrake() || m_actor->ar_brake > 0.35f);
        if (m_cur_gear == 0 || m_cur_engine_rpm < declutchRPM || runawayParked)
        {
            m_cur_clutch = 0.0f;
        }
        else if (m_cur_engine_rpm < m_engine_min_rpm && m_engine_min_rpm > declutchRPM)
        {
            float clutch = (m_cur_engine_rpm - declutchRPM) / (m_engine_min_rpm - declutchRPM);
            m_cur_clutch = std::min(clutch * clutch, m_cur_clutch);
        }
        else if (!m_shift_val && m_cur_engine_rpm > m_engine_min_rpm && m_cur_clutch < 1.0f && m_cur_gear != 0)
        {
            float gearRatio = m_gear_ratios[m_cur_gear + 1];
            float gear2 = (m_gear_ratios.size() > 2) ? std::abs(m_gear_ratios[2]) : std::abs(gearRatio);
            float threshold = 1.5f * getEnginePower(m_cur_engine_rpm) * gear2;
            float gearboxspinner = m_cur_engine_rpm / gearRatio;
            float clutchTorque = (gearboxspinner - m_cur_wheel_revolutions) * m_clutch_force;
            float reTorque = Math::Clamp(clutchTorque, -threshold, +threshold) / gearRatio;

            float range = std::max(1.0f, (m_engine_max_rpm - m_engine_min_rpm) * 0.4f * std::sqrt(std::max(0.2f, acc)));
            float powerRatio = std::min((m_cur_engine_rpm - m_engine_min_rpm) / range, 1.0f);
            float engineTorque = getEnginePower() * std::min(m_cur_acc, 0.9f) * powerRatio;

            float torqueDiff = std::min(engineTorque, std::abs(reTorque));
            float clutch = (std::abs(reTorque) > 1e-5f) ? (torqueDiff / std::abs(reTorque)) : 1.0f;
            m_cur_clutch = std::max(m_cur_clutch, clutch);
        }

        m_cur_clutch = Math::Clamp(m_cur_clutch, 0.0f, 1.0f);
    }

    if (doUpdate && !m_shifting && !m_post_shifting && m_actor)
    {
        float velocity = m_actor->ar_nodes[0].Velocity.length();
        Vector3 hdir = m_actor->GetCameraDir();
        if (hdir != Vector3::ZERO)
            velocity = hdir.dotProduct(m_actor->ar_nodes[0].Velocity);

        if (m_actor->ar_num_wheels > 0 && m_actor->ar_wheels[0].wh_radius != 0.0f)
            m_ref_wheel_revolutions = velocity / m_actor->ar_wheels[0].wh_radius * RAD_PER_SEC_TO_RPM;

        if (!m_engine_is_electric && m_auto_mode == SimGearboxMode::AUTO && (m_autoselect == DRIVE || m_autoselect == TWO) && m_cur_gear > 0)
        {
            // Hold 2nd/3rd gear during an active drift (>14 deg slip angle) so AUTO doesn't prematurely upshift
            // into 4th/5th mid-slide and kill torque; never interfere with straight-line acceleration!
            const float driftBeta = std::fabs(m_actor->GetSlipAngleDeg());
            const float gndSpd = m_actor->GetSpeedMs();
            const bool wheelspinDrift = (m_cur_gear >= 2 && m_cur_gear <= 3 && gndSpd > 5.0f && driftBeta > 14.0f);
            const bool groundNeedsUpshift = (m_ref_wheel_revolutions * m_gear_ratios[m_cur_gear + 1] > m_engine_max_rpm * 0.94f);
            if ((!wheelspinDrift || groundNeedsUpshift) &&
                ((m_cur_engine_rpm > m_engine_max_rpm - 100.0f && m_cur_gear > 1) ||
                 m_cur_wheel_revolutions * m_gear_ratios[m_cur_gear + 1] > m_engine_max_rpm - 100.0f))
            {
                if ((m_autoselect == DRIVE && m_cur_gear < m_num_gears && m_cur_clutch > 0.99f) ||
                    (m_autoselect == TWO && m_cur_gear < std::min(2, m_num_gears)))
                {
                    m_kickdown_delay_counter = 100;
                    shift(1);
                }
            }
            else if (m_cur_gear > 1 && m_ref_wheel_revolutions * m_gear_ratios[m_cur_gear] < m_engine_max_rpm &&
                (m_cur_engine_rpm < m_engine_min_rpm ||
                 (m_cur_engine_rpm < m_engine_min_rpm + m_shift_behaviour * m_half_rpm_range / 2.0f &&
                  getEnginePower(m_cur_wheel_revolutions * m_gear_ratios[m_cur_gear]) >
                  getEnginePower(m_cur_wheel_revolutions * m_gear_ratios[m_cur_gear + 1]))))
            {
                shift(-1);
            }

            int newGear = m_cur_gear;
            m_rpms.push_front(m_cur_engine_rpm);
            m_accs.push_front(acc);
            m_brakes.push_front(m_actor->ar_brake);

            float avgRPM200 = 0, avgAcc50 = 0, avgAcc200 = 0, avgBrake50 = 0, avgBrake200 = 0;
            for (unsigned int i = 0; i < m_accs.size(); i++)
            {
                if (i < 50)
                {
                    avgAcc50 += m_accs[i];
                    avgBrake50 += m_brakes[i];
                }
                avgRPM200 += m_rpms[i];
                avgAcc200 += m_accs[i];
                avgBrake200 += m_brakes[i];
            }

            avgAcc50 /= static_cast<float>(std::min<size_t>(m_accs.size(), 50));
            avgBrake50 /= static_cast<float>(std::min<size_t>(m_brakes.size(), 50));
            avgRPM200 /= static_cast<float>(m_rpms.size());
            avgAcc200 /= static_cast<float>(m_accs.size());
            avgBrake200 /= static_cast<float>(m_brakes.size());

            if (avgAcc50 > 0.8f || avgAcc200 > 0.8f || avgBrake50 > 0.8f || avgBrake200 > 0.8f)
                m_shift_behaviour = std::min(m_shift_behaviour + 0.01f, 1.0f);
            else if (acc < 0.5f && avgAcc50 < 0.5f && avgAcc200 < 0.5f && m_actor->ar_brake < 0.5f && avgBrake50 < 0.5f && avgBrake200 < 0.5f)
                m_shift_behaviour /= 1.01f;

            if (avgAcc50 > 0.8f && m_cur_engine_rpm < m_engine_max_rpm - m_one_third_rpm_range)
            {
                while (newGear > 1 && m_cur_wheel_revolutions * m_gear_ratios[newGear] < m_engine_max_rpm - m_one_third_rpm_range &&
                       getEnginePower(m_cur_wheel_revolutions * m_gear_ratios[newGear]) * m_gear_ratios[newGear] >
                       getEnginePower(m_cur_wheel_revolutions * m_gear_ratios[newGear + 1]) * m_gear_ratios[newGear + 1])
                {
                    newGear--;
                }
            }
            // Kickdown on part throttle: pressing the pedal further than lately drops one gear
            else if (avgAcc50 > 0.4f && acc < 0.8f && acc > avgAcc50 + 0.1f && m_cur_engine_rpm < m_engine_min_rpm + m_half_rpm_range)
            {
                const float reach = avgAcc50 > 0.6f ? m_half_rpm_range : m_one_third_rpm_range;
                if (newGear > 1 && m_cur_wheel_revolutions * m_gear_ratios[newGear] < m_engine_min_rpm + reach &&
                    getEnginePower(m_cur_wheel_revolutions * m_gear_ratios[newGear]) * m_gear_ratios[newGear] >
                    getEnginePower(m_cur_wheel_revolutions * m_gear_ratios[newGear + 1]) * m_gear_ratios[newGear + 1])
                {
                    newGear--;
                }
            }
            else if (m_cur_gear < (m_autoselect == TWO ? std::min(2, m_num_gears) : m_num_gears) &&
                     avgBrake200 < 0.2f && acc < std::min(avgAcc200 + 0.1f, 1.0f) && m_cur_engine_rpm > avgRPM200 - m_full_rpm_range / 20.0f)
            {
                if (avgAcc200 < 0.6f && avgAcc200 > 0.4f && m_cur_engine_rpm > m_engine_min_rpm + m_one_third_rpm_range && m_cur_engine_rpm < m_engine_max_rpm - m_one_third_rpm_range)
                {
                    if (newGear + 2 < static_cast<int>(m_gear_ratios.size()) &&
                        m_cur_wheel_revolutions * m_gear_ratios[newGear + 2] > m_engine_min_rpm + m_one_third_rpm_range)
                        newGear++;
                }
                else if (avgAcc200 < 0.4f && avgAcc200 > 0.2f && m_cur_engine_rpm > m_engine_min_rpm + m_one_third_rpm_range)
                {
                    if (newGear + 2 < static_cast<int>(m_gear_ratios.size()) &&
                        m_cur_wheel_revolutions * m_gear_ratios[newGear + 2] > m_engine_min_rpm + m_one_third_rpm_range / 2.0f)
                        newGear++;
                }
                else if (avgAcc200 < 0.2f && m_cur_engine_rpm > m_engine_min_rpm + m_one_third_rpm_range / 2.0f && m_cur_engine_rpm < m_engine_min_rpm + m_half_rpm_range)
                {
                    if (newGear + 2 < static_cast<int>(m_gear_ratios.size()) &&
                        m_cur_wheel_revolutions * m_gear_ratios[newGear + 2] > m_engine_min_rpm + m_one_third_rpm_range / 2.0f)
                        newGear++;
                }

                if (newGear > m_cur_gear)
                {
                    m_upshift_delay_counter++;
                    if (m_upshift_delay_counter <= 100 * m_shift_behaviour)
                        newGear = m_cur_gear;
                }
                else
                {
                    m_upshift_delay_counter = 0;
                }
            }

            if (newGear < m_cur_gear && m_kickdown_delay_counter > 0)
                newGear = m_cur_gear;
            m_kickdown_delay_counter = std::max(0, m_kickdown_delay_counter - 1);

            if ((newGear < m_cur_gear && std::abs(m_cur_wheel_revolutions * (m_gear_ratios[newGear + 1] - m_gear_ratios[m_cur_gear + 1])) > m_one_third_rpm_range / 6.0f) ||
                (newGear > m_cur_gear && std::abs(m_cur_wheel_revolutions * (m_gear_ratios[newGear + 1] - m_gear_ratios[m_cur_gear + 1])) > m_one_third_rpm_range / 3.0f))
            {
                if (std::abs(m_actor->GetGForces().y) < 0.25f)
                    shiftTo(newGear);
            }

            if (m_accs.size() > 200)
            {
                m_rpms.pop_back();
                m_accs.pop_back();
                m_brakes.pop_back();
            }

            if (m_auto_mode <= SimGearboxMode::SEMI_AUTO && m_cur_gear != 0)
            {
                if (std::abs(m_cur_wheel_revolutions * m_gear_ratios[m_cur_gear + 1]) > m_engine_max_rpm * 1.25f)
                {
                    float clutch = 1.0f / (1.0f + std::abs(m_cur_wheel_revolutions * m_gear_ratios[m_cur_gear + 1] - m_engine_max_rpm * 1.25f) / 2.0f);
                    m_cur_clutch = std::min(clutch, m_cur_clutch);
                }
                if (m_cur_gear * m_cur_wheel_revolutions < -10.0f)
                {
                    float clutch = 1.0f / (1.0f + std::abs(-10.0f - m_cur_gear * m_cur_wheel_revolutions) / 2.0f);
                    m_cur_clutch = std::min(clutch, m_cur_clutch);
                }
            }
        }
    }
}

void Engine::toggleAutoMode()
{
    if (m_engine_is_electric)
    {
        setAutoMode(SimGearboxMode::AUTO);
        return;
    }
    m_auto_mode = static_cast<SimGearboxMode>((static_cast<int>(m_auto_mode) + 1) % 3); // AUTO -> SEMI_AUTO -> MANUAL -> AUTO
    if (m_auto_mode == SimGearboxMode::AUTO)
    {
        if (m_cur_gear > 0) m_autoselect = DRIVE;
        else if (m_cur_gear < 0) m_autoselect = REAR;
        else m_autoselect = NEUTRAL;
    }
    else
    {
        m_autoselect = MANUALMODE;
    }
}

void Engine::setAutoMode(SimGearboxMode mode)
{
    if (m_engine_is_electric)
        mode = SimGearboxMode::AUTO;
    if (m_shifting)
    {
        if (m_shift_val && m_autoselect != NEUTRAL)
            m_cur_gear = Math::Clamp(m_cur_gear + m_shift_val, -1, m_num_gears);
        m_shifting = 0;
        m_shift_val = 0;
        m_post_shifting = 0;
        setAcc(m_auto_cur_acc);
    }
    m_auto_mode = mode;
    if (m_auto_mode == SimGearboxMode::AUTO)
    {
        m_has_manual_clutch_input = false;
        if (m_cur_gear < 0)
        {
            m_autoselect = REAR;
        }
        else
        {
            // Never trap an AUTOMATIC gearbox in NEUTRAL when switching back from MANUAL!
            m_autoselect = DRIVE;
            if (m_cur_gear == 0)
                m_cur_gear = 1;
        }
    }
    else
    {
        m_autoselect = MANUALMODE;
        if (m_auto_mode >= SimGearboxMode::MANUAL)
        {
            m_has_manual_clutch_input = true;
            // Clutch pedal defaults to released (engaged = 1.0) in hardcore manual until pressed
            m_cur_clutch = 1.0f;
            // If switching to hardcore manual while nearly stopped, put in Neutral so it doesn't instantly stall
            if (std::fabs(m_cur_wheel_revolutions) < 8.0f)
                m_cur_gear = 0;
        }
        else
        {
            m_has_manual_clutch_input = false;
        }
    }
}

void Engine::setAcc(float val) { m_cur_acc = val; }
float Engine::getAcc() { return m_cur_acc; }

float Engine::getTurboPSI()
{
    if (m_engine_turbo_mode == OLD) return m_cur_turbo_rpm[0] / 10000.0f;
    float turboPSI = 0.0f;
    for (int i = 0; i < m_num_turbos; i++)
        turboPSI += (m_turbo_has_bov ? m_turbo_bov_rpm[i] : m_cur_turbo_rpm[i]) / 10000.0f;
    return turboPSI;
}

float Engine::getSmoke()
{
    if (m_engine_is_electric)
        return -1.0f;
    if (m_engine_is_running)
        return m_cur_acc * (1.0f - m_cur_turbo_rpm[0] / std::max(1.0f, m_max_turbo_rpm));
    return -1.0f;
}

void Engine::setRPM(float rpm) { m_cur_engine_rpm = rpm; }
void Engine::setPrime(bool p) { m_engine_is_priming = p; }
void Engine::setHydroPump(float work) { m_hydropump_state = work; }
void Engine::setWheelSpin(float rpm) { m_cur_wheel_revolutions = rpm; }

void Engine::setFinalDriveMultiplier(float multiplier)
{
    // Rebuild from the truck file, keeping any transfer case reduction.
    m_diff_ratio = m_stock_diff_ratio * multiplier;
    for (size_t i = 0; i < m_stock_ratios.size(); ++i)
        m_gear_ratios[i] = m_stock_ratios[i] * multiplier * m_tcase_ratio;
}

void Engine::setElectricUnlock(bool on)
{
    m_ev_unlock = on && m_engine_is_electric;
    m_engine_max_rpm = m_ev_unlock ? (m_stock_max_rpm * 2.22f) : m_stock_max_rpm;
    m_full_rpm_range = std::max(100.0f, m_engine_max_rpm - m_engine_min_rpm);
    m_one_third_rpm_range = m_full_rpm_range / 3.0f;
    m_half_rpm_range = m_full_rpm_range / 2.0f;
}

void Engine::setTCaseRatio(float ratio)
{
    if (ratio < 1.0f) return;
    for (float& g : m_gear_ratios) g /= m_tcase_ratio;
    m_tcase_ratio = ratio;
    for (float& g : m_gear_ratios) g *= m_tcase_ratio;
}

float Engine::getGearRatio(int pos)
{
    if (pos < -1 || pos > m_num_gears) return 0.f;
    return (m_gear_ratios[pos + 1] / m_tcase_ratio) / m_diff_ratio;
}

float Engine::getCrankFactor()
{
    float minWorkingRPM = m_engine_idle_rpm * 1.1f;
    float denom = std::max(1.0f, m_engine_max_rpm - minWorkingRPM);
    float rpmRatio = Math::Clamp((m_cur_engine_rpm - minWorkingRPM) / denom, 0.0f, 1.0f);
    return 5.0f * rpmRatio;
}

void Engine::toggleContact()
{
    setContact(!m_contact);
}

void Engine::setContact(bool on)
{
    if (!on)
    {
        if (m_runaway)
        {
            // Cutting ignition cannot shut down an engine running away on its own crankcase oil!
            m_contact = false;
            return;
        }
        this->offStart();
    }
    else
    {
        m_contact = true;
    }
}

void Engine::setStarter(bool on)
{
    if (on && m_contact && !m_engine_is_running && !m_engine_destroyed && m_battery_crank_factor > 0.05f)
    {
        m_starter = 1;
    }
    else
    {
        m_starter = 0;
        m_crank_timer = 0.0f;
    }
}

void Engine::setThermalState(float blockTempC, float ambientC)
{
    m_block_temp_c = blockTempC;
    m_ambient_temp_c = ambientC;
    if (m_engine_is_electric)
    {
        m_cold_factor = 0.0f;
        return;
    }
    float c = Math::Clamp((10.0f - blockTempC) / 45.0f, 0.0f, 1.0f);
    if (m_engine_type == 't')
        c = std::min(1.0f, c * 1.15f); // diesels are slightly harder to light in deep frost
    m_cold_factor = c;
}

void Engine::resetColdStart()
{
    m_cold_catch_progress = 0.0f;
    m_crank_timer = 0.0f;
    m_crank_cough = 0.0f;
    m_cough_cooldown = 0.0f;
    m_cold_roughness = 0.0f;
    m_cold_misfire = 0.0f;
    m_cold_start_event = 0;
}

float Engine::getEffectiveIdleRPM() const
{
    if (m_engine_is_electric || m_block_temp_c >= 55.0f)
        return m_engine_idle_rpm;
    const float warmNeed = Math::Clamp((55.0f - m_block_temp_c) / 75.0f, 0.0f, 1.0f);
    return m_engine_idle_rpm * (1.0f + 0.38f * warmNeed);
}

void Engine::setUseManualClutch(bool enabled)
{
    m_has_manual_clutch_input = enabled;
}

void Engine::startEngine()
{
    if (m_engine_destroyed || m_ignition_blocked || m_battery_crank_factor <= 0.05f) return;
    this->offStart();
    m_contact = true;
    m_cur_engine_rpm = m_engine_idle_rpm;
    m_engine_is_running = true;
    if (m_auto_mode <= SimGearboxMode::SEMI_AUTO || !m_has_manual_clutch_input)
        m_cur_gear = 1;
    else
        m_cur_clutch = 1.0f;
    if (m_auto_mode == SimGearboxMode::AUTO)
        m_autoselect = DRIVE;
}

void Engine::offStart()
{
    m_air_pressure = 0.0f;
    m_autoselect = MANUALMODE;
    m_contact = false;
    m_cur_acc = 0.0f;
    m_cur_clutch = 0.0f;
    m_cur_clutch_torque = 0.0f;
    m_cur_engine_rpm = 0.0f;
    m_cur_gear = 0;
    m_post_shifting = 0;
    m_engine_is_running = false;
    m_shifting = 0;
    m_shift_val = 0;
    m_shift_behaviour = 0.0f;
    m_upshift_delay_counter = 0;
    m_kickdown_delay_counter = 0;
    m_rpms.clear();
    m_accs.clear();
    m_brakes.clear();
    if (m_auto_mode == SimGearboxMode::AUTO) m_autoselect = NEUTRAL;
    for (int i = 0; i < m_num_turbos; i++)
    {
        m_cur_turbo_rpm[i] = 0.0f;
        m_turbo_bov_rpm[i] = 0.0f;
    }
}

void Engine::setGear(int v) { m_cur_gear = Math::Clamp(v, -1, m_num_gears); }
void Engine::setGearRange(int v) { m_cur_gear_range = v; }
void Engine::stopEngine() { m_engine_is_running = false; }

float Engine::getAccToHoldRPM()
{
    float p = std::max(1.0f, getEnginePower());
    return (-m_braking_torque * std::pow(m_cur_engine_rpm / std::max(1.0f, m_engine_max_rpm), 2.0f)) / p;
}

float Engine::getZeroTorqueAcc()
{
    const float drag = -m_braking_torque * m_cur_engine_rpm / std::max(1.0f, m_engine_max_rpm);
    const float p = getEnginePower();
    if (drag <= 0.0f || p + drag <= 1e-3f) return 0.0f;
    return Math::Clamp(drag / (p + drag), 0.0f, 1.0f);
}

void Engine::autoSetAcc(float val)
{
    m_auto_cur_acc = val;
    if (m_auto_mode == SimGearboxMode::AUTO && m_engine_is_running && m_autoselect == NEUTRAL && val > 0.05f)
    {
        m_autoselect = DRIVE;
        if (m_cur_gear == 0)
            m_cur_gear = 1;
    }
    if (!m_shifting) setAcc(val);
}

void Engine::shift(int val)
{
    if (!val)
        return;
    if (m_auto_mode < SimGearboxMode::MANUAL)
    {
        int targetGear = Math::Clamp(m_cur_gear + (m_shifting ? m_shift_val : 0) + val, -1, getNumGears());
        int newShiftVal = targetGear - m_cur_gear;
        if (newShiftVal == 0)
            return;
        m_shift_val = newShiftVal;
        if (!m_shifting)
        {
            m_shifting = 1;
            m_shift_clock = 0.0f;
        }
    }
    else
    {
        int targetGear = m_cur_gear + val;
        if (targetGear < -1 || targetGear > getNumGears())
            return;
        // Hardcore manual gearbox: require clutch pressed (>60%) to engage any gear (shifting into Neutral always allowed)
        if (m_auto_mode >= SimGearboxMode::MANUAL && m_has_manual_clutch_input && targetGear != 0 && m_cur_clutch > 0.40f)
            return;
        m_cur_gear = targetGear;
    }
}

void Engine::shiftTo(int newGear)
{
    shift(newGear - m_cur_gear);
}

void Engine::updateShifts()
{
    if (m_autoselect == MANUALMODE) return;

    if (m_autoselect == REAR) m_cur_gear = -1;
    else if (m_autoselect == NEUTRAL) m_cur_gear = 0;
    else if (m_autoselect == ONE) m_cur_gear = 1;
    else
    {
        int newGear = 1;
        while (newGear < m_num_gears && m_cur_wheel_revolutions > 0.0f &&
               m_cur_wheel_revolutions * m_gear_ratios[newGear + 1] > m_engine_max_rpm - 100.0f)
        {
            newGear++;
        }
        m_cur_gear = newGear;
        if (m_autoselect == TWO) m_cur_gear = std::min(m_cur_gear, 2);
    }
}

void Engine::autoShiftSet(int mode)
{
    m_autoselect = static_cast<autoswitch>(mode);
    if (m_engine_is_electric && m_autoselect > DRIVE)
        m_autoselect = DRIVE;
    updateShifts();
}

void Engine::autoShiftUp()
{
    if (m_autoselect == MANUALMODE) return;
    if (m_autoselect != REAR)
    {
        m_autoselect = static_cast<autoswitch>(m_autoselect - 1);
        updateShifts();
    }
}

void Engine::autoShiftDown()
{
    if (m_autoselect == MANUALMODE) return;
    if ((m_engine_is_electric && m_autoselect != DRIVE) ||
        (!m_engine_is_electric && m_autoselect != ONE))
    {
        m_autoselect = static_cast<autoswitch>(m_autoselect + 1);
        updateShifts();
    }
}

void Engine::setManualClutch(float val)
{
    m_has_manual_clutch_input = true;
    if (m_auto_mode >= SimGearboxMode::MANUAL)
    {
        val = Math::Clamp(val, 0.0f, 1.0f);
        m_cur_clutch = 1.0f - val;
    }
}

float Engine::getTurboPower()
{
    if (!m_engine_has_turbo || m_engine_turbo_mode != NEW) return 0.0f;
    float atValue = 0.0f;
    if (m_turbo_ver == 1)
    {
        for (int i = 0; i < m_num_turbos; i++)
            atValue += m_engine_addi_torque[i] * (m_cur_turbo_rpm[i] / std::max(1.0f, m_max_turbo_rpm));
    }
    else
    {
        atValue = (((getTurboPSI() * 6.8f) * m_engine_torque) / 100.0f);
    }
    return atValue;
}

float Engine::getEnginePower(float rpm)
{
    if (m_ev_unlock && m_engine_is_electric)
    {
        // Unlocked EV controller: field-weakening extends RPM band (~2.22x) & lifts phase current limit (~75-80 km/h on e-scooter!)
        float tqValue = 1.0f;
        if (m_torque_curve)
            tqValue = m_torque_curve->getEngineTorque(rpm * 0.44f);
        return (m_engine_torque * 2.65f * tqValue) + getTurboPower();
    }
    float tqValue = 1.0f;
    if (m_torque_curve)
        tqValue = m_torque_curve->getEngineTorque(rpm);
    if (m_runaway)
    {
        // Uncontrolled crankcase-oil combustion bypasses the mechanical diesel fuel governor!
        tqValue = std::max(tqValue, 0.72f + 0.28f * m_runaway_intensity);
    }
    return (m_engine_torque * tqValue) + getTurboPower();
}

float Engine::getIdleMixture()
{
    const float targetIdle = getEffectiveIdleRPM();
    if (m_cur_engine_rpm <= targetIdle)
    {
        const float coldBoost = (!m_engine_is_electric && m_block_temp_c < 45.0f)
            ? (1.0f + 0.35f * Math::Clamp((45.0f - m_block_temp_c) / 65.0f, 0.0f, 1.0f))
            : 1.0f;
        return std::min(0.45f, m_max_idle_mixture * coldBoost);
    }
    return m_min_idle_mixture;
}

float Engine::getPrimeMixture()
{
    if (m_engine_is_priming)
    {
        float crankfactor = getCrankFactor();
        if (crankfactor < 0.9f) return 1.0f;
        else if (crankfactor < 1.0f) return 10.0f * (1.0f - crankfactor);
    }
    return 0.0f;
}
