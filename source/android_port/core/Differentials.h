/*
    This source file is part of Rigs of Rods
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#pragma once

#include <string>
#include <vector>

namespace RoR {

struct DifferentialData
{
    float speed[2];
    float delta_rotation;
    float out_torque[2];
    float in_torque;
    float dt;
    // mass * radius of the lighter coupled wheel (0 = unknown). Lets the locked diff cap its coupling torque at
    // the value that equalises both wheel speeds within one step, so light wheels can't be over-corrected.
    float wheel_mass_radius = 0.0f;
};

class TransferCase
{
public:
    TransferCase(int a1, int a2, bool has_2wd, bool has_2wd_lo, std::vector<float> grs)
        : tr_ax_1(a1), tr_ax_2(a2), tr_2wd(has_2wd), tr_2wd_lo(has_2wd_lo), tr_4wd_mode(false), tr_gear_ratios(std::move(grs)) {}

    int   tr_ax_1;
    int   tr_ax_2;
    bool  tr_2wd;
    bool  tr_2wd_lo;
    bool  tr_4wd_mode;
    std::vector<float> tr_gear_ratios;
};

enum DiffType
{
    SPLIT_DIFF = 0,
    OPEN_DIFF,
    VISCOUS_DIFF,
    LOCKED_DIFF,
    INVALID_DIFF
};

class Differential
{
public:
    Differential() : di_idx_1(0), di_idx_2(0), di_delta_rotation(0.0f) {}

    int   di_idx_1;
    int   di_idx_2;
    float di_delta_rotation;

    void        AddDifferentialType(DiffType diff) { m_available_diffs.push_back(diff); }
    void        ToggleDifferentialMode();
    void        CalcAxleTorque(DifferentialData& diff_data);
    std::string GetDifferentialTypeName();
    DiffType    GetActiveDiffType() const { return m_available_diffs.empty() ? INVALID_DIFF : m_available_diffs[0]; }
    int         GetNumDiffTypes() const { return static_cast<int>(m_available_diffs.size()); }

    static void CalcSeparateDiff(DifferentialData& diff_data);
    static void CalcOpenDiff(DifferentialData& diff_data);
    static void CalcViscousDiff(DifferentialData& diff_data);
    static void CalcLockedDiff(DifferentialData& diff_data);

private:
    std::vector<DiffType> m_available_diffs;
};

} // namespace RoR
