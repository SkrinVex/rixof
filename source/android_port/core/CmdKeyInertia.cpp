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

void CmdKeyInertiaConfig::LoadDefaultInertiaModelsFromFile(const std::string& path)
{
    std::ifstream ifs(path);
    if (!ifs.is_open()) return;
    std::ostringstream oss;
    oss << ifs.rdbuf();
    LoadDefaultInertiaModelsFromText(oss.str());
}
