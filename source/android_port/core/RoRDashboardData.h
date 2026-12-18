/*
    This source file is part of Rigs of Rods (Rixof port)
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2023 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

// Renderer-agnostic port of the data half of upstream DashBoardManager: the named, typed dashboard
// inputs ("rpm", "parkingbrake", ...) that dashboards, 'd' flares and vehicle scripts read and write.
// Link IDs and names match upstream exactly, so a dashboard layout / script written for RoR resolves
// the same IDs here. Custom inputs ('customdashboardinputs' / scripts) are appended after DD_MAX.

#pragma once

#include <string>
#include <vector>

namespace RoR {

enum DashDataType
{
    DC_MIN,
    DC_BOOL,
    DC_INT,
    DC_FLOAT,
    DC_CHAR,
    DC_INVALID,
    DC_MAX
};

enum DashData
{
    DD_ENGINE_RPM,
    DD_ENGINE_SPEEDO_KPH,
    DD_ENGINE_SPEEDO_MPH,
    DD_ENGINE_TURBO,
    DD_ENGINE_IGNITION,
    DD_ENGINE_RUNNING,
    DD_ENGINE_OFF,
    DD_ENGINE_BATTERY,
    DD_ENGINE_CLUTCH_WARNING,
    DD_ENGINE_GEAR,
    DD_ENGINE_NUM_GEAR,
    DD_ENGINE_GEAR_STRING,
    DD_ENGINE_AUTOGEAR_STRING,
    DD_ENGINE_AUTO_GEAR,
    DD_ENGINE_CLUTCH,
    DD_BRAKE,
    DD_ACCELERATOR,
    DD_ROLL,
    DD_ROLL_CORR,
    DD_ROLL_CORR_ACTIVE,
    DD_PITCH,
    DD_PARKINGBRAKE,
    DD_LOCKED,
    DD_LOW_PRESSURE,
    DD_TRACTIONCONTROL_MODE,
    DD_ANTILOCKBRAKE_MODE,
    DD_TIES_MODE,
    DD_CRUISECONTROL_ACTIVE,
    DD_SCREW_THROTTLE_0,
    DD_SCREW_THROTTLE_1,
    DD_SCREW_THROTTLE_2,
    DD_SCREW_THROTTLE_3,
    DD_SCREW_THROTTLE_4,
    DD_SCREW_THROTTLE_5,
    DD_SCREW_STEER_0,
    DD_SCREW_STEER_1,
    DD_SCREW_STEER_2,
    DD_SCREW_STEER_3,
    DD_SCREW_STEER_4,
    DD_SCREW_STEER_5,
    DD_WATER_DEPTH,
    DD_WATER_SPEED,
    DD_AEROENGINE_THROTTLE_0,
    DD_AEROENGINE_THROTTLE_1,
    DD_AEROENGINE_THROTTLE_2,
    DD_AEROENGINE_THROTTLE_3,
    DD_AEROENGINE_THROTTLE_4,
    DD_AEROENGINE_THROTTLE_5,
    DD_AEROENGINE_FAILED_0,
    DD_AEROENGINE_FAILED_1,
    DD_AEROENGINE_FAILED_2,
    DD_AEROENGINE_FAILED_3,
    DD_AEROENGINE_FAILED_4,
    DD_AEROENGINE_FAILED_5,
    DD_AEROENGINE_RPM_0,
    DD_AEROENGINE_RPM_1,
    DD_AEROENGINE_RPM_2,
    DD_AEROENGINE_RPM_3,
    DD_AEROENGINE_RPM_4,
    DD_AEROENGINE_RPM_5,
    DD_AIRSPEED,
    DD_WING_AOA_0,
    DD_WING_AOA_1,
    DD_WING_AOA_2,
    DD_WING_AOA_3,
    DD_WING_AOA_4,
    DD_WING_AOA_5,
    DD_ALTITUDE,
    DD_ALTITUDE_STRING,
    DD_ODOMETER_TOTAL,
    DD_ODOMETER_USER,
    DD_CUSTOM_LIGHT1,
    DD_CUSTOM_LIGHT2,
    DD_CUSTOM_LIGHT3,
    DD_CUSTOM_LIGHT4,
    DD_CUSTOM_LIGHT5,
    DD_CUSTOM_LIGHT6,
    DD_CUSTOM_LIGHT7,
    DD_CUSTOM_LIGHT8,
    DD_CUSTOM_LIGHT9,
    DD_CUSTOM_LIGHT10,
    DD_HEADLIGHTS,
    DD_HIGHBEAMS,
    DD_FOGLIGHTS,
    DD_SIDELIGHTS,
    DD_BRAKE_LIGHTS,
    DD_REVERSE_LIGHT,
    DD_BEACONS,
    DD_LIGHTS_LEGACY,
    DD_SIGNAL_TURNLEFT,
    DD_SIGNAL_TURNRIGHT,
    DD_SIGNAL_WARNING,
    DD_GUISETTING_SPEEDO,
    DD_GUISETTING_TACHO,
    DD_GUISETTING_HELP,
    DD_GUISETTING_SPEEDO_KPH,
    DD_GUISETTING_TACHO_RPM,
    DD_MAX,
};

class DashboardData
{
public:
    struct Entry
    {
        int type = DC_INVALID;
        std::string name;
        bool enabled = false;
        bool vBool = false;
        int vInt = 0;
        float vFloat = 0.f;
        std::string vChar;
    };

    DashboardData();

    /// Returns the new link ID, or -1 on a name conflict / invalid type (upstream semantics).
    int  RegisterCustomInput(const std::string& name, int dataType);
    int  GetLinkIDForName(const std::string& name) const;
    std::string GetLinkNameForID(int id) const;
    int  GetDataType(int id) const { return Valid(id) ? m_data[id].type : DC_INVALID; }
    size_t GetInputCount() const { return m_data.size(); }
    int  GetNumCustomInputs() const { return static_cast<int>(m_data.size()) - DD_MAX; }
    /// Drops custom inputs and zeroes every value (actor reset / reload).
    void Reset();

    bool  GetBool(int id) const { return Valid(id) ? m_data[id].vBool : false; }
    int   GetInt(int id) const { return Valid(id) ? m_data[id].vInt : 0; }
    float GetFloat(int id) const { return Valid(id) ? m_data[id].vFloat : 0.f; }
    const std::string& GetChar(int id) const;
    float GetNumeric(int id) const;
    bool  GetEnabled(int id) const { return Valid(id) ? m_data[id].enabled : false; }

    void SetBool(int id, bool v) { if (Valid(id)) m_data[id].vBool = v; }
    void SetInt(int id, int v) { if (Valid(id)) m_data[id].vInt = v; }
    void SetFloat(int id, float v) { if (Valid(id)) m_data[id].vFloat = v; }
    void SetChar(int id, const std::string& v);
    void SetEnabled(int id, bool v) { if (Valid(id)) m_data[id].enabled = v; }

    const Entry& At(int id) const { return m_data[id]; }

private:
    bool Valid(int id) const { return id >= 0 && id < static_cast<int>(m_data.size()); }
    std::vector<Entry> m_data;
};

} // namespace RoR
