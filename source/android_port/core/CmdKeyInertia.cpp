/*
    This source file is part of Rigs of Rods
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#include "CmdKeyInertia.h"

#include <algorithm>
#include <cmath>
#include <fstream>
#include <sstream>

using namespace RoR;

CmdKeyInertia::CmdKeyInertia()
    : m_start_spline(nullptr)
    , m_stop_spline(nullptr)
    , m_start_delay(0.f)
    , m_stop_delay(0.f)
    , m_last_output(0.f)
    , m_time(0.f)
{}

float CmdKeyInertia::CalcCmdKeyDelay(float cmd_input, float dt)
{
    if (!m_start_spline || !m_stop_spline)
    {
        return cmd_input;
    }

    float calculated_output = m_last_output;
    float last_output = m_last_output;
    float rel_diff = std::fabs(cmd_input) - std::fabs(last_output);
    float abs_diff = cmd_input - last_output;

    if (std::fabs(abs_diff) < 0.002f)
        m_time = 0.0f;

    m_time += dt;

    const float start_factor = m_start_delay * m_time;
    const float stop_factor = m_stop_delay * m_time;

    if (abs_diff > 0.0f)
    {
        if (rel_diff > 0.0f)
            calculated_output = last_output + this->CalculateCmdOutput(start_factor, m_start_spline);
        if (rel_diff < 0.0f)
            calculated_output = last_output + this->CalculateCmdOutput(stop_factor, m_stop_spline);
        if (calculated_output > cmd_input)
            calculated_output = cmd_input;
    }
    if (abs_diff < 0.0f)
    {
        if (rel_diff > 0.0f)
            calculated_output = last_output - this->CalculateCmdOutput(start_factor, m_start_spline);
        if (rel_diff < 0.0f)
            calculated_output = last_output - this->CalculateCmdOutput(stop_factor, m_stop_spline);
        if (calculated_output < cmd_input)
            calculated_output = cmd_input;
    }
    m_last_output = calculated_output;
    return calculated_output;
}

int CmdKeyInertia::SetCmdKeyDelay(CmdKeyInertiaConfig& cfg, float start_delay, float stop_delay, std::string start_function, std::string stop_function)
{
    if (start_delay > 0.0f) m_start_delay = start_delay;
    if (stop_delay > 0.0f) m_stop_delay = stop_delay;

    m_start_function = start_function;
    m_start_spline = cfg.GetSplineByName(start_function);

    m_stop_function = stop_function;
    m_stop_spline = cfg.GetSplineByName(stop_function);

    return 0;
}

float CmdKeyInertia::CalculateCmdOutput(float time, Ogre::SimpleSpline* spline)
{
    time = std::min(time, 1.0f);
    if (spline)
    {
        Ogre::Vector3 output = spline->interpolate(time);
        return output.y * 0.001f;
    }
    return 0.0f;
}

void CmdKeyInertia::ResetCmdKeyDelay()
{
    m_last_output = 0.0f;
    m_time = 0.0f;
}

Ogre::SimpleSpline* CmdKeyInertiaConfig::GetSplineByName(Ogre::String model)
{
    auto itor = m_splines.find(model);
    if (itor != m_splines.end())
        return &itor->second;
    return nullptr;
}

void CmdKeyInertiaConfig::LoadDefaultInertiaModelsFromText(const std::string& content)
{
    std::istringstream iss(content);
    std::string line;
    std::string current_model;
    while (std::getline(iss, line))
    {
        Ogre::StringUtil::trim(line);
        if (line.empty() || line[0] == ';')
            continue;

        Ogre::StringVector args = Ogre::StringUtil::split(line, ",");
        if (args.size() == 1)
        {
            current_model = line;
        }
        else if (args.size() == 2 && !current_model.empty())
        {
            const float point_x = Ogre::StringConverter::parseReal(args[0]);
            const float point_y = Ogre::StringConverter::parseReal(args[1]);
            m_splines[current_model].addPoint(Ogre::Vector3(point_x, point_y, 0.0f));
        }
    }
}

void CmdKeyInertiaConfig::LoadBuiltinDefaults()
{
    // Verbatim copy of resources/skeleton/config/inertia_models.cfg
    static const char* kDefaults =
        "constant\n0,1\n1,1\n"
        "linear\n0,0.0\n1.0,1.0\n"
        "degressiv\n0,0.0\n0.25,0.5\n0.5,0.701\n0.75,0.866\n1.0,1.0\n"
        "progressiv\n0,0.0\n0.25,0.063\n0.5,0.25\n0.75,0.564\n1.0,1.0\n"
        "smooth\n0,0.0\n0.2,0.032\n0.4,0.256\n0.6,0.743\n0.8,0.968\n1.0,1.0\n"
        "revprogressiv\n0,1.0\n0.25,0.564\n0.5,0.25\n0.75,0.163\n1.0,0.1\n"
        "smoothcrane\n0,0.9\n0.05,0.9\n0.1,0.9\n0.15,0.1\n0.2,0.332\n0.4,0.556\n0.6,0.743\n0.8,0.968\n1.0,1.0\n"
        "slow01\n0,0.01\n1,0.01\n"
        "slow02\n0,0.02\n1,0.02\n"
        "slow04\n0,0.04\n1,0.04\n"
        "slow08\n0,0.08\n1,0.08\n"
        "slow10\n0,0.1\n1,0.1\n"
        "slow15\n0,0.15\n1,0.15\n"
        "slow20\n0,0.20\n1,0.20\n"
        "slow25\n0,0.25\n1,0.25\n"
        "slow30\n0,0.30\n1,0.30\n"
        "slow35\n0,0.35\n1,0.35\n"
        "slow40\n0,0.40\n1,0.40\n"
        "slow45\n0,0.45\n1,0.45\n"
        "slow50\n0,0.50\n1,0.50\n"
        "slow60\n0,0.60\n1,0.60\n"
        "slow70\n0,0.70\n1,0.70\n"
        "slow80\n0,0.80\n1,0.80\n"
        "slow90\n0,0.90\n1,0.90\n";
    LoadDefaultInertiaModelsFromText(kDefaults);
}

void CmdKeyInertiaConfig::LoadDefaultInertiaModelsFromFile(const std::string& path)
{
    std::ifstream ifs(path);
    if (!ifs.is_open()) return;
    std::ostringstream oss;
    oss << ifs.rdbuf();
    LoadDefaultInertiaModelsFromText(oss.str());
}

// -------------------------- Simple inertia (upstream port) --------------------------

namespace RoR {

void SimpleInertia::SetSimpleDelay(CmdKeyInertiaConfig& cfg, float start_delay, float stop_delay, std::string start_function, std::string stop_function)
{
    // Upstream keeps 0 for non-positive delays; a 0 delay means "instant" here (upstream would divide by 0).
    m_start_delay = (start_delay > 0.f) ? start_delay : 0.f;
    m_stop_delay = (stop_delay > 0.f) ? stop_delay : 0.f;
    m_start_spline = cfg.GetSplineByName(start_function);
    m_stop_spline = cfg.GetSplineByName(stop_function);
    m_spline_time = 0.f;
}

float SimpleInertia::CalcSimpleDelay(bool input, float dt)
{
    if (input)
    {
        if (m_spline_time < 1.f)
            m_spline_time = (m_start_delay > 0.f) ? std::min(1.f, m_spline_time + dt / m_start_delay) : 1.f;
    }
    else
    {
        if (m_spline_time > 0.f)
            m_spline_time = (m_stop_delay > 0.f) ? std::max(0.f, m_spline_time - dt / m_stop_delay) : 0.f;
    }

    // If a spline isn't set, return plain 0/1 (no inertia) like upstream.
    if (input)
        return m_start_spline ? m_start_spline->interpolate(m_spline_time).y : 1.f;
    return m_stop_spline ? m_stop_spline->interpolate(m_spline_time).y : 0.f;
}

} // namespace RoR
