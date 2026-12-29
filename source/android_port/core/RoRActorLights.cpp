/*
    This source file is part of Rigs of Rods (Rixof port)
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2023 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

// Flare light state (upstream Actor::updateFlareStates) and dashboard inputs (upstream
// Actor::updateDashBoards, land-vehicle part). Rendering lives in the Godot client; this file only decides
// which lights are lit and how bright (blinking + 'flares3' inertia), and fills the named dashboard inputs
// that 'd' flares, dashboards and scripts read.

#include "RoRActor.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdio>

using namespace Ogre;
using namespace RoR;

namespace {

std::string LowerAscii(std::string s)
{
    for (char& ch : s) ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
    return s;
}

bool Contains(const std::string& hay, const char* needle) { return hay.find(needle) != std::string::npos; }

constexpr float BEACON_STROBE_PERIOD = 0.42f;
constexpr float DEFAULT_BLINKER_HALF_PERIOD = 0.38f; // Rixof default (upstream: 0.5 s)

} // namespace

bool Actor::HasFrontHeadlightFlares() const
{
    if (ar_num_nodes <= 0) return false;
    const Vector3 center = GetPosition();
    Vector3 fwd = GetDirection().normalisedCopy();
    if (fwd.squaredLength() < 0.01f) fwd = Vector3(-1, 0, 0);
    for (const auto& fl : ar_flares)
    {
        if (fl.type != 'f') continue;
        if (fl.refNode >= ar_num_nodes || fl.xNode >= ar_num_nodes || fl.yNode >= ar_num_nodes) continue;
        const std::string lowMat = LowerAscii(fl.material);
        if (Contains(lowMat, "red") || Contains(lowMat, "tail") || Contains(lowMat, "brake") ||
            Contains(lowMat, "amber") || Contains(lowMat, "blink"))
            continue;
        const Vector3 pRef = ar_nodes[fl.refNode].AbsPosition;
        const Vector3 dx = ar_nodes[fl.xNode].AbsPosition - pRef;
        const Vector3 dy = ar_nodes[fl.yNode].AbsPosition - pRef;
        const Vector3 pos = pRef + fl.offsetX * dx + fl.offsetY * dy;
        if ((pos - center).dotProduct(fwd) > 0.15f)
            return true;
    }
    return false;
}

int Actor::GetHeadlightModeCount() const
{
    if (ar_explicit_headlight_modes == 1 || ar_explicit_headlight_modes == 2)
        return ar_explicit_headlight_modes;
    if (ar_headlight_modes_cached >= 0)
        return ar_headlight_modes_cached;

    int modeCount = 2;
    if (ar_num_nodes > 0 && !ar_flares.empty())
    {
        const Vector3 center = GetPosition();
        Vector3 fwd = GetDirection().normalisedCopy();
        if (fwd.squaredLength() < 0.01f) fwd = Vector3(-1, 0, 0);
        const bool hasMainF = HasFrontHeadlightFlares();

        int frontLow = 0;
        int frontHigh = 0;
        bool hasHighMat = false;
        for (size_t fi = 0; fi < ar_flares.size(); ++fi)
        {
            const auto& fl = ar_flares[fi];
            if (fl.type != 'f' && fl.type != 'h' && fl.type != 'u') continue;
            if (fl.refNode >= ar_num_nodes || fl.xNode >= ar_num_nodes || fl.yNode >= ar_num_nodes) continue;
            const std::string lowMat = LowerAscii(fl.material);
            if (Contains(lowMat, "red") || Contains(lowMat, "tail") || Contains(lowMat, "brake") ||
                Contains(lowMat, "beacon") || Contains(lowMat, "strobe") ||
                Contains(lowMat, "amber") || Contains(lowMat, "blink") || Contains(lowMat, "orange"))
                continue;
            const Vector3 pRef = ar_nodes[fl.refNode].AbsPosition;
            const Vector3 dx = ar_nodes[fl.xNode].AbsPosition - pRef;
            const Vector3 dy = ar_nodes[fl.yNode].AbsPosition - pRef;
            const Vector3 pos = pRef + fl.offsetX * dx + fl.offsetY * dy;
            if ((pos - center).dotProduct(fwd) <= 0.15f) continue;

            if (fl.type == 'h')
            {
                frontHigh++;
            }
            else if (fl.type == 'u')
            {
                const UserFlareRole role = ClassifyUserFlare(fi, hasMainF);
                if (role == UserFlareRole::MAIN_HIGH) frontHigh++;
                else if (role == UserFlareRole::MAIN_LOW) frontLow++;
            }
            else
            {
                frontLow++;
                for (const auto& [idx, mat] : ar_flare_materials)
                {
                    if (idx == static_cast<int>(fi))
                    {
                        const std::string lm = LowerAscii(mat);
                        if (Contains(lm, "highbeam") || Contains(lm, "hibeam") || Contains(lm, "high_beam"))
                            hasHighMat = true;
                    }
                }
            }
        }

        if (frontLow > 0 && (frontHigh > 0 || hasHighMat))
            modeCount = 2; // explicit low + high beam tiers
        else if (frontLow == 0 && frontHigh > 0)
            modeCount = 1; // mod only defines 'h' lights -> single ON/OFF toggle!
        else if (frontLow == 1 && frontHigh == 0 && !hasHighMat)
            modeCount = 1; // single front headlamp (motorcycle/scooter/moped) without high-beam tier -> single ON/OFF!
        else if (frontLow >= 2)
            modeCount = 2; // classic car/truck dual front headlights -> low + high beam
        else
            modeCount = 1; // no front headlights (trailer/unlit rig) -> single toggle
    }
    else
    {
        modeCount = 1;
    }

    ar_headlight_modes_cached = modeCount;
    return modeCount;
}

Actor::UserFlareRole Actor::ClassifyUserFlare(size_t flareIdx, bool hasMainF) const
{
    if (flareIdx >= ar_flares.size()) return UserFlareRole::FOG;
    const FlareDef& fl = ar_flares[flareIdx];
    std::string combined = LowerAscii(fl.material);
    for (const auto& [idx, mat] : ar_flare_materials)
    {
        if (idx == static_cast<int>(flareIdx))
        {
            combined += " ";
            combined += LowerAscii(mat);
        }
    }
    if (Contains(combined, "beacon") || Contains(combined, "strobe") || Contains(combined, "police") ||
        Contains(combined, "emergency") || fl.controlNumber == 4 || fl.controlNumber == 5)
        return UserFlareRole::BEACON;
    if (Contains(combined, "fog") || Contains(combined, "worklight"))
        return UserFlareRole::FOG;
    if (Contains(combined, "highbeam") || Contains(combined, "hibeam") || Contains(combined, "high_beam"))
        return UserFlareRole::MAIN_HIGH;
    // A vehicle with real 'f' headlights uses its 'u' flares as independent auxiliary lights (fog/work toggle).
    // Only legacy trucks without 'f' headlights map u:1 / u:2 onto low / high beam.
    if (hasMainF) return UserFlareRole::FOG;
    if (fl.controlNumber == 1) return UserFlareRole::MAIN_LOW;
    if (fl.controlNumber == 2 || fl.controlNumber == 3) return UserFlareRole::MAIN_HIGH;
    return UserFlareRole::FOG;
}

bool Actor::IsFlareBaseLit(size_t flareIdx, bool hasMainF) const
{
    if (flareIdx >= ar_flares.size()) return false;
    const FlareDef& fl = ar_flares[flareIdx];
    const bool power = HasLightPower();
    if (!power) return false;

    switch (fl.type)
    {
    case 'f':
    case 't':
    case 's': return ar_headlights_on;
    case 'h': return (ar_headlight_mode >= 2) || (ar_headlight_mode >= 1 && !hasMainF);
    case 'g': return ar_fog_lights_on;
    case 'b': return ar_brake > 0.1f;
    case 'R': return ar_engine ? (ar_engine->getGear() < 0) : ar_trailer_reverse_light;
    case 'l':
    case 'r':
    {
        const bool wanted = (fl.type == 'l') ? (ar_blinker_mode == 1 || ar_blinker_mode == 3)
                                             : (ar_blinker_mode == 2 || ar_blinker_mode == 3);
        const bool globalPhase = flareIdx < ar_flare_rt.size() && ar_flare_rt[flareIdx].usesGlobalBlinkPhase;
        return wanted && (!globalPhase || ar_blinker_phase);
    }
    case 'd': return fl.dashLink >= 0 && ar_dashboard.GetBool(fl.dashLink);
    case 'u':
    {
        switch (ClassifyUserFlare(flareIdx, hasMainF))
        {
        case UserFlareRole::BEACON:
        {
            const bool strobe = (fl.controlNumber == 5)
                ? (std::fmod(ar_beacon_timer, BEACON_STROBE_PERIOD) < BEACON_STROBE_PERIOD * 0.5f) : true;
            return ar_beacons_on && strobe;
        }
        case UserFlareRole::MAIN_HIGH: return (ar_headlight_mode >= 2) || (ar_headlight_mode >= 1 && !hasMainF);
        case UserFlareRole::MAIN_LOW:  return ar_headlight_mode >= 1;
        case UserFlareRole::FOG:       return ar_fog_lights_on;
        }
        return false;
    }
    default: return false;
    }
}

void Actor::InitFlareRuntime()
{
    ar_flare_rt.clear();
    ar_flare_rt.resize(ar_flares.size());
    ar_blinker_half_period = DEFAULT_BLINKER_HALF_PERIOD;
    bool blinkPeriodFromFlare = false;
    for (size_t i = 0; i < ar_flares.size(); ++i)
    {
        const FlareDef& fl = ar_flares[i];
        FlareRuntime& rt = ar_flare_rt[i];
        const bool blinker = (fl.type == 'l' || fl.type == 'r');
        int delayMs = fl.blinkDelayMs;
        if (delayMs == -2) delayMs = blinker ? -1 : 0; // upstream backwards compatibility
        if (blinker && delayMs != 0)
        {
            // Blinkers follow the actor-wide blinker phase so left/right/hazard, the dashboard lamp and the
            // tick sound stay in sync. An explicit rate on the vehicle's first blinker flare sets that phase.
            rt.usesGlobalBlinkPhase = true;
            rt.blinkDelay = 0.f;
            if (delayMs > 0 && !blinkPeriodFromFlare)
            {
                ar_blinker_half_period = std::clamp(delayMs / 1000.f, 0.1f, 2.0f);
                blinkPeriodFromFlare = true;
            }
        }
        else
        {
            rt.blinkDelay = (delayMs == -1) ? 0.5f : std::max(0, delayMs) / 1000.f;
        }
        rt.blinkTimer = 0.f;
        rt.blinkState = true;
        rt.intensity = 0.f;
    }
}

void Actor::UpdateFlareRuntime(float dt)
{
    if (ar_flare_rt.size() != ar_flares.size()) InitFlareRuntime();
    if (ar_flares.empty()) return;
    dt = std::max(0.f, dt);

    const bool hasMainF = HasFrontHeadlightFlares();
    bool leftLit = false, rightLit = false;
    for (size_t i = 0; i < ar_flares.size(); ++i)
    {
        FlareRuntime& rt = ar_flare_rt[i];
        // Upstream blink: toggles every `blinkdelay` seconds while the flare exists.
        if (rt.blinkDelay > 0.f)
        {
            rt.blinkTimer -= dt;
            if (rt.blinkTimer <= 0.f)
            {
                rt.blinkTimer = rt.blinkDelay;
                rt.blinkState = !rt.blinkState;
            }
        }
        else
        {
            rt.blinkState = true;
        }

        const bool visible = IsFlareBaseLit(i, hasMainF) && rt.blinkState;
        if (ar_flares[i].type == 'l') leftLit = leftLit || visible;
        if (ar_flares[i].type == 'r') rightLit = rightLit || visible;
        const float vScale = GetLightVoltageScale();
        rt.intensity = (rt.usesInertia ? std::clamp(rt.inertia.CalcSimpleDelay(visible, dt), 0.f, 1.f)
                                       : (visible ? 1.f : 0.f)) * vScale;
    }

    // Upstream: turn-signal dashboard lamps follow the actual blinker flares when the vehicle has any.
    bool hasL = false, hasR = false;
    for (const auto& fl : ar_flares) { hasL = hasL || fl.type == 'l'; hasR = hasR || fl.type == 'r'; }
    if (hasL) ar_dashboard.SetBool(DD_SIGNAL_TURNLEFT, leftLit);
    if (hasR) ar_dashboard.SetBool(DD_SIGNAL_TURNRIGHT, rightLit);
}

void Actor::UpdateDashboardData(float dt)
{
    dt = std::max(0.f, dt);
    DashboardData& dd = ar_dashboard;

    // Odometer (upstream accumulates |wheel speed| * dt)
    const double dist = std::fabs(static_cast<double>(ar_wheel_speed)) * dt;
    m_odometer_total += dist;
    m_odometer_user += dist;

    if (ar_engine)
    {
        const int gear = ar_engine->getGear();
        const int numGears = ar_engine->getNumGears();
        dd.SetInt(DD_ENGINE_GEAR, gear);
        dd.SetInt(DD_ENGINE_NUM_GEAR, numGears);
        if (gear > 0)
            dd.SetChar(DD_ENGINE_GEAR_STRING, std::to_string(gear) + "/" + std::to_string(numGears));
        else
            dd.SetChar(DD_ENGINE_GEAR_STRING, gear == 0 ? "N" : "R");

        const int cg = ar_engine->getAutoShift();
        std::string ag;
        if (cg != Engine::MANUALMODE)
        {
            ag  = std::string(cg == Engine::REAR ? "#ffffff" : "#868686") + "R\n";
            ag += std::string(cg == Engine::NEUTRAL ? "#ff0012" : "#8a000a") + "N\n";
            ag += std::string(cg == Engine::DRIVE ? "#12ff00" : "#248c00") + "D\n";
            ag += std::string(cg == Engine::TWO ? "#ffffff" : "#868686") + "2\n";
            ag += std::string(cg == Engine::ONE ? "#ffffff" : "#868686") + "1";
        }
        else
        {
            ag = "#b8b8b8M\na\nn\nu";
        }
        dd.SetChar(DD_ENGINE_AUTOGEAR_STRING, ag);
        dd.SetInt(DD_ENGINE_AUTO_GEAR, cg);
        dd.SetFloat(DD_ENGINE_CLUTCH, ar_engine->getClutch());
        dd.SetFloat(DD_ACCELERATOR, ar_engine->getAcc());
        const float rpm = ar_engine->getRPM();
        dd.SetFloat(DD_ENGINE_RPM, rpm);
        dd.SetFloat(DD_GUISETTING_TACHO_RPM, rpm);
        const bool running = ar_engine->isRunning();
        dd.SetBool(DD_ENGINE_RUNNING, running);
        dd.SetBool(DD_ENGINE_OFF, !running);
        dd.SetFloat(DD_ENGINE_TURBO, ar_engine->getTurboPSI() * 3.34f); // upstream magic factor
        const bool ign = ar_engine->hasContact() && !running;
        dd.SetBool(DD_ENGINE_IGNITION, ign);
        dd.SetBool(DD_ENGINE_BATTERY, ign || ar_battery_dead || ar_battery_charge < 0.25f);
        dd.SetBool(DD_ENGINE_CLUTCH_WARNING,
                   std::fabs(ar_engine->getTorque()) >= ar_engine->getClutchForce() * 10.0f);
    }

    dd.SetFloat(DD_BRAKE, ar_brake);

    // Speedo: upstream low-pass 0.3 new / 0.7 old (applied per graphics frame there; per update call here)
    const float kph = ar_wheel_speed * 3.6f;
    const float smoothKph = kph * 0.3f + dd.GetFloat(DD_ENGINE_SPEEDO_KPH) * 0.7f;
    dd.SetFloat(DD_ENGINE_SPEEDO_KPH, smoothKph);
    dd.SetFloat(DD_GUISETTING_SPEEDO_KPH, smoothKph);
    const float mph = ar_wheel_speed * 2.23693629f;
    dd.SetFloat(DD_ENGINE_SPEEDO_MPH, mph * 0.3f + dd.GetFloat(DD_ENGINE_SPEEDO_MPH) * 0.7f);

    const Vector3 camDir = GetCameraDir();
    const Vector3 camRoll = GetCameraRoll();
    if (camRoll != Vector3::ZERO)
        dd.SetFloat(DD_ROLL, Radian(std::asin(std::clamp(camRoll.dotProduct(Vector3::UNIT_Y), -1.f, 1.f))).valueDegrees());
    if (ar_has_active_shocks)
    {
        dd.SetFloat(DD_ROLL_CORR, -m_stabilizer_shock_ratio * 10.0f);
        dd.SetBool(DD_ROLL_CORR_ACTIVE, m_stabilizer_shock_request > 0);
    }
    if (camDir != Vector3::ZERO)
        dd.SetFloat(DD_PITCH, Radian(std::asin(std::clamp(camDir.dotProduct(Vector3::UNIT_Y), -1.f, 1.f))).valueDegrees());

    dd.SetBool(DD_PARKINGBRAKE, ar_parking_brake);
    dd.SetBool(DD_LOCKED, ar_dash_locked);
    dd.SetBool(DD_LOW_PRESSURE, !ar_engine_hydraulics_ready);

    // 0 = not present, 1 = off, 2 = on, 3 = active
    dd.SetInt(DD_TRACTIONCONTROL_MODE, tc_mode ? (m_tractioncontrol ? 3 : 2) : 1);
    dd.SetInt(DD_ANTILOCKBRAKE_MODE, alb_mode ? (m_antilockbrake ? 3 : 2) : 1);
    dd.SetInt(DD_TIES_MODE, ar_dash_ties_mode);
    dd.SetBool(DD_CRUISECONTROL_ACTIVE, ar_cc_enabled);

    dd.SetFloat(DD_ODOMETER_TOTAL, static_cast<float>(m_odometer_total));
    dd.SetFloat(DD_ODOMETER_USER, static_cast<float>(m_odometer_user));

    // Lights (upstream mirrors the RoRnet light mask). Rixof's light model: headlight mode 0/1/2, fog toggle,
    // beacons, blinker mode; sidelights are on with the headlights.
    const bool power = HasLightPower();
    const bool reverse = ar_engine ? (ar_engine->getGear() < 0) : ar_trailer_reverse_light;
    dd.SetBool(DD_HEADLIGHTS, power && ar_headlights_on);
    dd.SetBool(DD_HIGHBEAMS, power && ar_headlight_mode >= 2);
    dd.SetBool(DD_FOGLIGHTS, power && ar_fog_lights_on);
    dd.SetBool(DD_SIDELIGHTS, power && ar_headlights_on);
    dd.SetBool(DD_LIGHTS_LEGACY, power && ar_headlights_on);
    dd.SetBool(DD_BRAKE_LIGHTS, power && ar_brake > 0.1f);
    dd.SetBool(DD_REVERSE_LIGHT, power && reverse);
    dd.SetBool(DD_BEACONS, power && ar_beacons_on);
    const bool phase = power && ar_blinker_phase;
    dd.SetBool(DD_SIGNAL_TURNLEFT, phase && (ar_blinker_mode == 1 || ar_blinker_mode == 3));
    dd.SetBool(DD_SIGNAL_TURNRIGHT, phase && (ar_blinker_mode == 2 || ar_blinker_mode == 3));
    dd.SetBool(DD_SIGNAL_WARNING, phase && ar_blinker_mode == 3);

    // custom_light1..10: state of the 'u' flares with that control number
    bool custom[10] = {};
    if (power)
    {
        const bool hasMainF = HasFrontHeadlightFlares();
        for (size_t i = 0; i < ar_flares.size(); ++i)
        {
            const auto& fl = ar_flares[i];
            if (fl.type != 'u' || fl.controlNumber < 1 || fl.controlNumber > 10) continue;
            if (!custom[fl.controlNumber - 1] && IsFlareBaseLit(i, hasMainF)) custom[fl.controlNumber - 1] = true;
        }
    }
    for (int i = 0; i < 10; ++i) dd.SetBool(DD_CUSTOM_LIGHT1 + i, custom[i]);
}
