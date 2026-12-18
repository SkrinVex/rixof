/*
    This source file is part of Rigs of Rods
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#pragma once

#include "OgreMathCompat.h"
#include <map>
#include <string>

namespace RoR {

class CmdKeyInertiaConfig
{
public:
    Ogre::SimpleSpline* GetSplineByName(Ogre::String model);
    void LoadDefaultInertiaModelsFromText(const std::string& content);
    void LoadDefaultInertiaModelsFromFile(const std::string& path);
    // Built-in copy of RoR's config/inertia_models.cfg (used when no cfg text was supplied)
    void LoadBuiltinDefaults();
    bool IsEmpty() const { return m_splines.empty(); }
    bool HasModel(const std::string& model) const { return m_splines.count(model) != 0; }

private:
    std::map<Ogre::String, Ogre::SimpleSpline> m_splines;
};

class CmdKeyInertia
{
public:
    CmdKeyInertia();

    float CalcCmdKeyDelay(float cmd_input, float dt);
    int   SetCmdKeyDelay(CmdKeyInertiaConfig& cfg, float start_delay, float stop_delay, std::string start_function, std::string stop_function);
    void  ResetCmdKeyDelay();
    bool  IsActive() const { return m_start_spline != nullptr && m_stop_spline != nullptr; }
    float GetStartDelay() const { return m_start_delay; }
    float GetStopDelay() const { return m_stop_delay; }

private:
    float CalculateCmdOutput(float time, Ogre::SimpleSpline* spline);

    Ogre::SimpleSpline* m_start_spline = nullptr;
    Ogre::SimpleSpline* m_stop_spline = nullptr;
    float m_start_delay = 0.0f;
    float m_stop_delay = 0.0f;
    float m_last_output = 0.0f;
    float m_time = 0.0f;
    std::string m_start_function;
    std::string m_stop_function;
};

/// Upstream SimpleInertia: smooths an on/off input through start/stop splines (used by 'flares3'
/// for incandescent-bulb fade). Without valid splines it degrades to a plain 0/1 output.
class SimpleInertia
{
public:
    void  SetSimpleDelay(CmdKeyInertiaConfig& cfg, float start_delay, float stop_delay, std::string start_function, std::string stop_function);
    float CalcSimpleDelay(bool input, float dt);
    void  Reset() { m_spline_time = 0.f; }
    bool  IsConfigured() const { return m_start_spline != nullptr || m_stop_spline != nullptr; }

private:
    float               m_start_delay = 0.f;
    float               m_stop_delay = 0.f;
    float               m_spline_time = 0.f;
    Ogre::SimpleSpline* m_start_spline = nullptr;
    Ogre::SimpleSpline* m_stop_spline = nullptr;
};

} // namespace RoR
