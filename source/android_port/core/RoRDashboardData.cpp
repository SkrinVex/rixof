/*
    This source file is part of Rigs of Rods (Rixof port)
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2023 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#include "RoRDashboardData.h"

namespace RoR {

namespace {
struct BuiltinInput { int id; int type; const char* name; };
const BuiltinInput BUILTIN_INPUTS[] = {

    { DD_ENGINE_RPM, DC_FLOAT, "rpm" },
    { DD_ENGINE_SPEEDO_KPH, DC_FLOAT, "speedo_kph" },
    { DD_ENGINE_SPEEDO_MPH, DC_FLOAT, "speedo_mph" },
    { DD_ENGINE_TURBO, DC_FLOAT, "engine_turbo" },
    { DD_ENGINE_IGNITION, DC_BOOL, "engine_ignition" },
    { DD_ENGINE_RUNNING, DC_BOOL, "engine_running" },
    { DD_ENGINE_OFF, DC_BOOL, "engine_off" },
    { DD_ENGINE_BATTERY, DC_BOOL, "engine_battery" },
    { DD_ENGINE_CLUTCH_WARNING, DC_BOOL, "engine_clutch_warning" },
    { DD_ENGINE_GEAR, DC_INT, "engine_gear" },
    { DD_ENGINE_NUM_GEAR, DC_INT, "engine_num_gear" },
    { DD_ENGINE_GEAR_STRING, DC_CHAR, "engine_gear_string" },
    { DD_ENGINE_AUTOGEAR_STRING, DC_CHAR, "engine_autogear_string" },
    { DD_ENGINE_AUTO_GEAR, DC_INT, "engine_auto_gear" },
    { DD_ENGINE_CLUTCH, DC_FLOAT, "engine_clutch" },
    { DD_BRAKE, DC_FLOAT, "brake" },
    { DD_ACCELERATOR, DC_FLOAT, "accelerator" },
    { DD_ROLL, DC_FLOAT, "roll" },
    { DD_ROLL_CORR, DC_FLOAT, "roll_corr" },
    { DD_ROLL_CORR_ACTIVE, DC_BOOL, "roll_corr_active" },
    { DD_PITCH, DC_FLOAT, "pitch" },
    { DD_PARKINGBRAKE, DC_BOOL, "parkingbrake" },
    { DD_LOCKED, DC_BOOL, "locked" },
    { DD_LOW_PRESSURE, DC_BOOL, "low_pressure" },
    { DD_TRACTIONCONTROL_MODE, DC_INT, "tractioncontrol_mode" },
    { DD_ANTILOCKBRAKE_MODE, DC_INT, "antilockbrake_mode" },
    { DD_TIES_MODE, DC_INT, "ties_mode" },
    { DD_CRUISECONTROL_ACTIVE, DC_BOOL, "cruisecontrol_active" },
    { DD_SCREW_THROTTLE_0, DC_FLOAT, "screw_throttle_0" },
    { DD_SCREW_THROTTLE_1, DC_FLOAT, "screw_throttle_1" },
    { DD_SCREW_THROTTLE_2, DC_FLOAT, "screw_throttle_2" },
    { DD_SCREW_THROTTLE_3, DC_FLOAT, "screw_throttle_3" },
    { DD_SCREW_THROTTLE_4, DC_FLOAT, "screw_throttle_4" },
    { DD_SCREW_THROTTLE_5, DC_FLOAT, "screw_throttle_5" },
    { DD_SCREW_STEER_0, DC_FLOAT, "screw_steer_0" },
    { DD_SCREW_STEER_1, DC_FLOAT, "screw_steer_1" },
    { DD_SCREW_STEER_2, DC_FLOAT, "screw_steer_2" },
    { DD_SCREW_STEER_3, DC_FLOAT, "screw_steer_3" },
    { DD_SCREW_STEER_4, DC_FLOAT, "screw_steer_4" },
    { DD_SCREW_STEER_5, DC_FLOAT, "screw_steer_5" },
    { DD_WATER_DEPTH, DC_FLOAT, "water_depth" },
    { DD_WATER_SPEED, DC_FLOAT, "water_speed" },
    { DD_AEROENGINE_THROTTLE_0, DC_FLOAT, "aeroengine_throttle_0" },
    { DD_AEROENGINE_THROTTLE_1, DC_FLOAT, "aeroengine_throttle_1" },
    { DD_AEROENGINE_THROTTLE_2, DC_FLOAT, "aeroengine_throttle_2" },
    { DD_AEROENGINE_THROTTLE_3, DC_FLOAT, "aeroengine_throttle_3" },
    { DD_AEROENGINE_THROTTLE_4, DC_FLOAT, "aeroengine_throttle_4" },
    { DD_AEROENGINE_THROTTLE_5, DC_FLOAT, "aeroengine_throttle_5" },
    { DD_AEROENGINE_FAILED_0, DC_BOOL, "aeroengine_failed_0" },
    { DD_AEROENGINE_FAILED_1, DC_BOOL, "aeroengine_failed_1" },
    { DD_AEROENGINE_FAILED_2, DC_BOOL, "aeroengine_failed_2" },
    { DD_AEROENGINE_FAILED_3, DC_BOOL, "aeroengine_failed_3" },
    { DD_AEROENGINE_FAILED_4, DC_BOOL, "aeroengine_failed_4" },
    { DD_AEROENGINE_FAILED_5, DC_BOOL, "aeroengine_failed_5" },
    { DD_AEROENGINE_RPM_0, DC_FLOAT, "aeroengine_rpm_0" },
    { DD_AEROENGINE_RPM_1, DC_FLOAT, "aeroengine_rpm_1" },
    { DD_AEROENGINE_RPM_2, DC_FLOAT, "aeroengine_rpm_2" },
    { DD_AEROENGINE_RPM_3, DC_FLOAT, "aeroengine_rpm_3" },
    { DD_AEROENGINE_RPM_4, DC_FLOAT, "aeroengine_rpm_4" },
    { DD_AEROENGINE_RPM_5, DC_FLOAT, "aeroengine_rpm_5" },
    { DD_AIRSPEED, DC_FLOAT, "airspeed" },
    { DD_WING_AOA_0, DC_FLOAT, "wing_aoa_0" },
    { DD_WING_AOA_1, DC_FLOAT, "wing_aoa_1" },
    { DD_WING_AOA_2, DC_FLOAT, "wing_aoa_2" },
    { DD_WING_AOA_3, DC_FLOAT, "wing_aoa_3" },
    { DD_WING_AOA_4, DC_FLOAT, "wing_aoa_4" },
    { DD_WING_AOA_5, DC_FLOAT, "wing_aoa_5" },
    { DD_ALTITUDE, DC_FLOAT, "altitude" },
    { DD_ALTITUDE_STRING, DC_CHAR, "altitude_string" },
    { DD_ODOMETER_TOTAL, DC_FLOAT, "odometer_total" },
    { DD_ODOMETER_USER, DC_FLOAT, "odometer_user" },
    { DD_CUSTOM_LIGHT1, DC_BOOL, "custom_light1" },
    { DD_CUSTOM_LIGHT2, DC_BOOL, "custom_light2" },
    { DD_CUSTOM_LIGHT3, DC_BOOL, "custom_light3" },
    { DD_CUSTOM_LIGHT4, DC_BOOL, "custom_light4" },
    { DD_CUSTOM_LIGHT5, DC_BOOL, "custom_light5" },
    { DD_CUSTOM_LIGHT6, DC_BOOL, "custom_light6" },
    { DD_CUSTOM_LIGHT7, DC_BOOL, "custom_light7" },
    { DD_CUSTOM_LIGHT8, DC_BOOL, "custom_light8" },
    { DD_CUSTOM_LIGHT9, DC_BOOL, "custom_light9" },
    { DD_CUSTOM_LIGHT10, DC_BOOL, "custom_light10" },
    { DD_HEADLIGHTS, DC_BOOL, "headlights" },
    { DD_HIGHBEAMS, DC_BOOL, "highbeams" },
    { DD_FOGLIGHTS, DC_BOOL, "foglights" },
    { DD_SIDELIGHTS, DC_BOOL, "sidelights" },
    { DD_BRAKE_LIGHTS, DC_BOOL, "brake_lights" },
    { DD_REVERSE_LIGHT, DC_BOOL, "reverse_light" },
    { DD_BEACONS, DC_BOOL, "beacons" },
    { DD_LIGHTS_LEGACY, DC_BOOL, "lights" },
    { DD_SIGNAL_TURNLEFT, DC_BOOL, "signal_turnleft" },
    { DD_SIGNAL_TURNRIGHT, DC_BOOL, "signal_turnright" },
    { DD_SIGNAL_WARNING, DC_BOOL, "signal_warning" },
    { DD_GUISETTING_SPEEDO, DC_CHAR, "guisetting_speedo_tex" },
    { DD_GUISETTING_TACHO, DC_CHAR, "guisetting_tacho_tex" },
    { DD_GUISETTING_HELP, DC_CHAR, "guisetting_help" },
    { DD_GUISETTING_SPEEDO_KPH, DC_FLOAT, "guisetting_speedo_kph" },
    { DD_GUISETTING_TACHO_RPM, DC_FLOAT, "guisetting_tacho_rpm" },
};
constexpr size_t DD_CHAR_MAX = 254; // upstream DD_MAXCHAR - 1 (strncpy into char[255])
} // namespace

DashboardData::DashboardData()
{
    Reset();
}

void DashboardData::Reset()
{
    m_data.clear();
    m_data.resize(DD_MAX);
    for (const auto& b : BUILTIN_INPUTS)
    {
        m_data[b.id].type = b.type;
        m_data[b.id].name = b.name;
        m_data[b.id].enabled = true;
    }
}

int DashboardData::RegisterCustomInput(const std::string& name, int dataType)
{
    if (name.empty() || GetLinkIDForName(name) != -1) return -1;
    if (dataType <= DC_MIN || dataType >= DC_INVALID) return -1;
    Entry e;
    e.type = dataType;
    e.name = name;
    e.enabled = true;
    m_data.push_back(e);
    return static_cast<int>(m_data.size()) - 1;
}

int DashboardData::GetLinkIDForName(const std::string& name) const
{
    for (size_t i = 0; i < m_data.size(); ++i)
        if (m_data[i].name == name) return static_cast<int>(i);
    return -1;
}

std::string DashboardData::GetLinkNameForID(int id) const
{
    return Valid(id) ? m_data[id].name : std::string();
}

const std::string& DashboardData::GetChar(int id) const
{
    static const std::string empty;
    return Valid(id) ? m_data[id].vChar : empty;
}

void DashboardData::SetChar(int id, const std::string& v)
{
    if (!Valid(id)) return;
    m_data[id].vChar = (v.size() > DD_CHAR_MAX) ? v.substr(0, DD_CHAR_MAX) : v;
}

float DashboardData::GetNumeric(int id) const
{
    if (!Valid(id)) return 0.f;
    switch (m_data[id].type)
    {
    case DC_BOOL:  return m_data[id].vBool ? 1.f : 0.f;
    case DC_INT:   return static_cast<float>(m_data[id].vInt);
    case DC_FLOAT: return m_data[id].vFloat;
    default:       return 0.f;
    }
}

} // namespace RoR
