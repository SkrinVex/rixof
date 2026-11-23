/*
    This source file is part of Rigs of Rods
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#include "Differentials.h"
#include "OgreMathCompat.h"
#include <algorithm>
#include <cmath>

using namespace RoR;

void Differential::ToggleDifferentialMode()
{
    if (m_available_diffs.size() > 1)
    {
        std::rotate(m_available_diffs.begin(), m_available_diffs.begin() + 1, m_available_diffs.end());
    }
}

void Differential::CalcAxleTorque(DifferentialData& diff_data)
{
    if (m_available_diffs.empty())
    {
        CalcSeparateDiff(diff_data);
        return;
    }

    switch (m_available_diffs[0])
    {
    case SPLIT_DIFF:   CalcSeparateDiff(diff_data); break;
    case OPEN_DIFF:    CalcOpenDiff(diff_data); break;
    case VISCOUS_DIFF: CalcViscousDiff(diff_data); break;
    case LOCKED_DIFF:  CalcLockedDiff(diff_data); break;
    default:           CalcSeparateDiff(diff_data); break;
    }
}

std::string Differential::GetDifferentialTypeName()
{
    if (m_available_diffs.empty()) return "Invalid";
    switch (m_available_diffs[0])
    {
    case SPLIT_DIFF:   return "Split";
    case OPEN_DIFF:    return "Open";
    case VISCOUS_DIFF: return "Viscous";
    case LOCKED_DIFF:  return "Locked";
    default:           return "Invalid";
    }
}

void Differential::CalcSeparateDiff(DifferentialData& diff_data)
{
    diff_data.out_torque[0] = diff_data.in_torque * 0.5f;
    diff_data.out_torque[1] = diff_data.out_torque[0];
}

void Differential::CalcOpenDiff(DifferentialData& diff_data)
{
    diff_data.out_torque[0] = diff_data.out_torque[1] = diff_data.in_torque;

    const float sum_of_vel = std::fabs(diff_data.speed[0]) + std::fabs(diff_data.speed[1]);
    const float min_of_vel = std::min(std::fabs(diff_data.speed[0]), std::fabs(diff_data.speed[1]));
    const float power_ratio = (min_of_vel > 1.0f && sum_of_vel > 1e-6f) ? (std::fabs(diff_data.speed[0]) / sum_of_vel) : 0.5f;

    diff_data.out_torque[0] *= Ogre::Math::Clamp(0.0f + power_ratio, 0.1f, 0.9f);
    diff_data.out_torque[1] *= Ogre::Math::Clamp(1.0f - power_ratio, 0.1f, 0.9f);
}

void Differential::CalcViscousDiff(DifferentialData& diff_data)
{
    const float m_torsion_rate = 1000000.0f;
    const float m_torsion_damp = 1000.0f;
    const float delta_speed = diff_data.speed[0] - diff_data.speed[1];

    diff_data.out_torque[0] = diff_data.out_torque[1] = diff_data.in_torque / 2.0f;
    diff_data.delta_rotation += delta_speed * diff_data.dt;

    diff_data.out_torque[0] -= diff_data.delta_rotation * m_torsion_rate;
    diff_data.out_torque[0] -= delta_speed * m_torsion_damp;

    diff_data.out_torque[1] += diff_data.delta_rotation * m_torsion_rate;
    diff_data.out_torque[1] += delta_speed * m_torsion_damp;
}

void Differential::CalcLockedDiff(DifferentialData& diff_data)
{
    const float m_torsion_rate = 1000000.0f;
    const float m_torsion_damp = 1000.0f;
    const float delta_speed = diff_data.speed[0] - diff_data.speed[1];

    diff_data.out_torque[0] = diff_data.out_torque[1] = diff_data.in_torque / 2.0f;
    diff_data.delta_rotation += delta_speed * diff_data.dt;

    diff_data.out_torque[0] -= diff_data.delta_rotation * m_torsion_rate;
    diff_data.out_torque[0] -= delta_speed * m_torsion_damp;

    diff_data.out_torque[1] += diff_data.delta_rotation * m_torsion_rate;
    diff_data.out_torque[1] += delta_speed * m_torsion_damp;
}
