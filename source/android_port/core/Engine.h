/*
    This source file is part of Rigs of Rods
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2023 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#pragma once

#include "OgreMathCompat.h"
#include "SimConstants.h"
#include "TorqueCurve.h"

#include <algorithm>
#include <deque>
#include <vector>

namespace RoR {

class Actor;

class Engine
{
    friend class Actor;

public:
    Engine(float min_rpm, float max_rpm, float torque, float reverse_gear, float neutral_gear, std::vector<float> gears, float dratio, Actor* actor);
    ~Engine();

    void SetEngineOptions(float einertia, char etype, float eclutch, float ctime, float stime, float pstime, float irpm, float srpm, float maximix, float minimix, float ebraking);
    void SetTurboOptions(int type, float tinertiaFactor, int nturbos, float param1, float param2, float param3, float param4, float param5, float param6, float param7, float param8, float param9, float param10, float param11);

    float getShiftDownRPM() const { return m_engine_min_rpm; }
    float getShiftUpRPM() const { return m_engine_max_rpm; }
    float getEngineTorque() const { return m_engine_torque; }
    float getDiffRatio() const { return m_diff_ratio; }
    float getGearRatio(int pos);
    int   getNumGears() const { return m_num_gears; }
    int   getNumGearsRanges() const { return getNumGears() / 6 + 1; }

    float getEngineInertia() const { return m_engine_inertia; }
    char  getEngineType() const { return m_engine_type; }
    bool  isElectric() const { return m_engine_is_electric; }
    bool  hasAir() const { return m_engine_has_air; }
    bool  hasTurbo() const { return m_engine_has_turbo; }
    float getClutchForce() const { return m_clutch_force; }
    float getShiftTime() const { return m_shift_time; }
    float getClutchTime() const { return m_clutch_time; }
    float getPostShiftTime() const { return m_post_shift_time; }
    float getStallRPM() const { return m_engine_stall_rpm; }
    float getIdleRPM() const { return m_engine_idle_rpm; }
    float getMaxIdleMixture() const { return m_max_idle_mixture; }
    float getMinIdleMixture() const { return m_min_idle_mixture; }
    float getBrakingTorque() const { return m_braking_torque; }

    TorqueCurve* getTorqueCurve() { return m_torque_curve; }

    float getAcc();
    float getClutch() const { return m_cur_clutch; }
    float getCrankFactor();
    float getRPM() const { return m_cur_engine_rpm; }
    float getSmoke();
    float getTorque() const { return m_cur_clutch_torque; }
    float getTurboPSI();
    SimGearboxMode getAutoMode() const { return m_auto_mode; }
    int   getGear() const { return m_cur_gear; }
    int   getTargetGear() const { return m_cur_gear + (m_shifting ? m_shift_val : 0); } //!< where a running shift ends
    int   getGearRange() const { return m_cur_gear_range; }
    bool  isRunning() const { return m_engine_is_running; }
    bool  hasContact() const { return m_contact; }
    bool  isStarterActive() const { return m_starter != 0; }
    bool  usesManualClutch() const { return m_has_manual_clutch_input; }
    float getCurEngineTorque() const { return m_cur_engine_torque; }
    float getInputShaftRPM() const { return m_cur_wheel_revolutions * m_gear_ratios[m_cur_gear + 1]; }
    float getDriveRatio() const { return m_gear_ratios[m_cur_gear + 1]; }
    float getEnginePower() { return getEnginePower(m_cur_engine_rpm); }
    float getEnginePower(float rpm);
    float getTurboPower();
    float getIdleMixture();
    float getPrimeMixture();
    int   getAutoShift() const { return static_cast<int>(m_autoselect); }
    float getAccToHoldRPM();
    float getZeroTorqueAcc(); //!< Throttle at which engine power cancels engine braking at the current RPM
    float getWheelSpin() const { return m_cur_wheel_revolutions; }

    void setAcc(float val);
    // Speed limiter ceiling for the throttle (1 = no limit), re-applied at the start of every engine update.
    void  setAccLimit(float lim) { m_acc_limit = lim; }
    float getAccLimit() const { return m_acc_limit; }
    bool  isNewTurbo() const { return m_engine_has_turbo && m_engine_turbo_mode == NEW; }
    // Like upstream SS_MOD_TURBO: the speed of the last turbo (upstream modulates the sound once per turbo, the last one wins).
    float getTurboRPM() const
    {
        if (!m_engine_has_turbo) return 0.0f;
        const int n = (m_engine_turbo_mode == NEW) ? std::clamp(m_num_turbos, 1, MAXTURBO) : 1;
        return m_cur_turbo_rpm[n - 1];
    }
    void autoSetAcc(float val);
    void setClutch(float clutch) { m_cur_clutch = clutch; }
    void setRPM(float rpm);
    void setWheelSpin(float rpm);
    void setAutoMode(SimGearboxMode mode);
    void setPrime(bool p);
    void setHydroPump(float work);
    void setManualClutch(float val);
    void setUseManualClutch(bool enabled);
    void setTCaseRatio(float ratio);
    void setFinalDriveMultiplier(float multiplier);
    void toggleContact();
    void setContact(bool on);
    void setStarter(bool on);
    void offStart();
    void startEngine();
    void stopEngine();
    void setDamagePowerScale(float s) { m_damage_power_scale = Ogre::Math::Clamp(s, 0.0f, 1.0f); }
    float getDamagePowerScale() const { return m_damage_power_scale; }
    void  setClutchGripScale(float s) { m_clutch_grip_scale = Ogre::Math::Clamp(s, 0.20f, 1.0f); }
    float getClutchGripScale() const { return m_clutch_grip_scale; }
    float getClutchSlipRatio() const { return m_clutch_slip_ratio; }
    float consumeClutchSlipEnergy() { const float e = m_clutch_slip_power_acc; m_clutch_slip_power_acc = 0.0f; return e; }
    void setEngineDestroyed(bool d) { m_engine_destroyed = d; if (d) { m_starter = 0; m_runaway = false; m_runaway_intensity = 0.0f; if (m_engine_is_running) stopEngine(); } }
    bool isEngineDestroyed() const { return m_engine_destroyed; }
    void setRunaway(bool on, float intensity = 1.0f) { m_runaway = on && !m_engine_is_electric && !m_engine_destroyed; m_runaway_intensity = m_runaway ? Ogre::Math::Clamp(intensity, 0.0f, 1.0f) : 0.0f; }
    bool isRunaway() const { return m_runaway; }
    float getRunawayIntensity() const { return m_runaway_intensity; }
    void setColdOilViscosity(float v) { m_cold_oil_viscosity = m_engine_is_electric ? 0.0f : Ogre::Math::Clamp(v, 0.0f, 1.0f); }
    float getColdOilViscosity() const { return m_cold_oil_viscosity; }
    void setElectricUnlock(bool on);
    bool isElectricUnlocked() const { return m_ev_unlock; }
    /// Water in the intake/cylinders: the starter still cranks but the engine does not catch.
    void setIgnitionBlocked(bool b) { m_ignition_blocked = b; }
    bool isIgnitionBlocked() const { return m_ignition_blocked; }
    /// Cold-start thermodynamics (block & ambient temp in deg C; electric motors ignore).
    void setThermalState(float blockTempC, float ambientC);
    // factor: strength of the starter now, frost included. charge: the battery without the frost (charge and wear only).
    void setBatteryCrankFactor(float factor, float charge = 1.0f)
    {
        m_battery_crank_factor = Ogre::Math::Clamp(factor, 0.0f, 1.0f);
        m_battery_charge_factor = Ogre::Math::Clamp(charge, 0.0f, 1.0f);
    }
    float getBatteryCrankFactor() const { return m_battery_crank_factor; }
    void resetColdStart();
    float getColdFactor() const { return m_cold_factor; }
    float getCrankCough() const { return m_crank_cough; }
    float getColdMisfire() const { return m_cold_misfire; }
    float getColdCatchProgress() const { return m_cold_catch_progress; }
    float getEffectiveIdleRPM() const;
    int   popColdStartEvent() { const int e = m_cold_start_event; m_cold_start_event = 0; return e; }

    void toggleAutoMode();
    void autoShiftDown();
    void autoShiftSet(int mode);
    void autoShiftUp();
    void setGear(int v);
    void setGearRange(int v);
    void shift(int val);
    void shiftTo(int val);

    void updateShifts();
    void UpdateEngine(float dt, int doUpdate);
    void pushNetworkState(float rpm, float acc, int gear, bool running, bool contact)
    {
        m_cur_engine_rpm = std::max(0.0f, rpm);
        m_cur_acc = acc;
        m_cur_gear = std::max(-1, std::min(gear, m_num_gears));
        m_engine_is_running = running;
        m_contact = contact;
    }

    enum autoswitch
    {
        REAR,
        NEUTRAL,
        DRIVE,
        TWO,
        ONE,
        MANUALMODE
    };

    enum turbomode
    {
        OLD,
        NEW
    };

private:
    Actor* m_actor = nullptr;

    float m_ref_wheel_revolutions = 0.0f;
    float m_cur_wheel_revolutions = 0.0f;
    int   m_cur_gear = 0;
    int   m_cur_gear_range = 0;
    int   m_num_gears = 0;
    std::vector<float> m_gear_ratios;

    float m_clutch_force = 10000.0f;
    float m_clutch_time = 0.2f;
    float m_cur_clutch = 0.0f;
    float m_cur_clutch_torque = 0.0f;

    bool  m_engine_is_electric = false;
    bool  m_engine_has_air = true;
    bool  m_engine_has_turbo = true;
    int   m_engine_turbo_mode = OLD;
    bool  m_engine_is_running = false;
    bool  m_engine_destroyed = false;
    bool  m_ignition_blocked = false;
    bool  m_runaway = false;
    float m_runaway_intensity = 0.0f;
    float m_cold_oil_viscosity = 0.0f;
    float m_damage_power_scale = 1.0f;
    char  m_engine_type = 't';
    float m_braking_torque = 0.0f;
    float m_cur_acc = 0.0f;
    float m_acc_limit = 1.0f;
    bool  m_acc_limited = false;
    float m_cur_engine_rpm = 0.0f;
    float m_cur_engine_torque = 0.0f;
    std::vector<float> m_stock_ratios;
    float m_stock_diff_ratio = 1.0f;
    float m_diff_ratio = 1.0f;
    float m_tcase_ratio = 1.0f;
    float m_engine_torque = 0.0f;
    float m_hydropump_state = 0.0f;
    float m_min_idle_mixture = 0.0f;
    float m_max_idle_mixture = 0.1f;
    float m_engine_inertia = 10.0f;
    float m_stock_max_rpm = 0.0f;
    float m_engine_max_rpm = 0.0f;
    bool  m_ev_unlock = false;
    float m_engine_min_rpm = 0.0f;
    float m_engine_idle_rpm = 800.0f;
    float m_engine_stall_rpm = 300.0f;
    bool  m_engine_is_priming = false;
    TorqueCurve* m_torque_curve = nullptr;
    float m_air_pressure = 0.0f;
    NodeNum_t m_air_intake_node = NODENUM_INVALID;

    bool  m_contact = false;
    int   m_starter = 0;
    float m_battery_crank_factor = 1.0f;
    float m_battery_charge_factor = 1.0f;
    float m_block_temp_c = 82.0f;
    float m_ambient_temp_c = 22.0f;
    float m_cold_factor = 0.0f;
    float m_cold_catch_progress = 0.0f;
    float m_crank_timer = 0.0f;
    float m_crank_phase = 0.0f;
    float m_crank_cough = 0.0f;
    float m_cough_cooldown = 0.0f;
    float m_cold_roughness = 0.0f;
    float m_cold_misfire = 0.0f;
    float m_misfire_phase = 0.0f;
    int   m_cold_start_event = 0;

    float m_clutch_grip_scale = 1.0f;
    float m_clutch_slip_power_acc = 0.0f;
    float m_clutch_slip_ratio = 0.0f;

    float m_post_shift_time = 0.2f;
    float m_post_shift_clock = 0.0f;
    float m_shift_time = 0.5f;
    float m_shift_clock = 0.0f;
    int   m_post_shifting = 0;
    int   m_shifting = 0;
    int   m_shift_val = 0;

    SimGearboxMode m_auto_mode = SimGearboxMode::AUTO;
    bool  m_has_manual_clutch_input = false;
    autoswitch m_autoselect = DRIVE;
    float m_auto_cur_acc = 0.0f;
    float m_full_rpm_range = 0.0f;
    float m_one_third_rpm_range = 0.0f;
    float m_half_rpm_range = 0.0f;
    float m_shift_behaviour = 0.0f;
    int   m_upshift_delay_counter = 0;
    int   m_kickdown_delay_counter = 0;
    std::deque<float> m_rpms;
    std::deque<float> m_accs;
    std::deque<float> m_brakes;

    static constexpr int MAXTURBO = 4;
    int   m_turbo_ver = 1;
    float m_cur_turbo_rpm[MAXTURBO] = {};
    float m_turbo_inertia_factor = 1.0f;
    int   m_num_turbos = 1;
    float m_max_turbo_rpm = 200000.0f;
    float m_engine_addi_torque[MAXTURBO] = {};
    float m_turbo_engine_rpm_operation = 0.0f;
    bool  m_turbo_has_bov = false;
    float m_turbo_bov_rpm[MAXTURBO] = {};
    float m_min_bov_psi = 11.0f;
    bool  m_turbo_has_wastegate = false;
    float m_min_wastegate_psi = 20.0f;
    bool  m_turbo_flutters = false;
    float m_turbo_wg_threshold_p = 0.0f;
    float m_turbo_wg_threshold_n = 0.0f;
    bool  m_turbo_has_antilag = false;
    float m_antilag_min_rpm = 3000.0f;
    float m_antilag_rand_chance = 0.9975f;
    float m_antilag_power_factor = 170.0f;
};

} // namespace RoR
