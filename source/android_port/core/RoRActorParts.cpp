/*
    This source file is part of Rigs of Rods
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2024 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

// Actor: Live configurator tuning and hinged interactive panels.
// Split out of RoRActor.cpp; shared declarations live in RoRActor.h.

#include "RoRActor.h"
#include "RoRActorInternal.h"
#include "ApproxMath.h"
#include "Collisions.h"
#include "DynamicCollisions.h"

#include <algorithm>
#include <cstring>
#include <cctype>
#include <charconv>
#include <cmath>
#include <fstream>
#include <sstream>

using namespace Ogre;
using namespace RoR;


// ============================================================================
// Live Configurator Tuning + Universal Hinged Interactive Panels
// ============================================================================
void Actor::AddPartZone(const std::string& spec)
{
    static const std::pair<const char*, int> KINDS[] = {
        {"body", PanelPartState::PART_BODY}, {"hood", PanelPartState::PART_HOOD}, {"trunk", PanelPartState::PART_TRUNK},
        {"front_bumper", PanelPartState::PART_FRONT_BUMPER}, {"rear_bumper", PanelPartState::PART_REAR_BUMPER},
        {"door_left", PanelPartState::PART_DOOR_LEFT}, {"door_right", PanelPartState::PART_DOOR_RIGHT}};
    const size_t colon = spec.find(':');
    if (colon == std::string::npos) return;
    const auto clean = [](std::string s) {
        const char* const blank = " \t\r";
        const size_t a = s.find_first_not_of(blank);
        return a == std::string::npos ? std::string() : ToLowerStr(s.substr(a, s.find_last_not_of(blank) - a + 1));
    };
    const std::string name = clean(spec.substr(0, colon));
    for (const auto& kind : KINDS)
    {
        if (name != kind.first) continue;
        std::istringstream meshes(spec.substr(colon + 1));
        for (std::string mesh; std::getline(meshes, mesh, ',');)
            if (!(mesh = clean(mesh)).empty()) ar_part_zones.emplace_back(mesh, kind.second);
    }
}

int Actor::GetPartZone(const std::string& meshName) const
{
    if (ar_part_zones.empty()) return -1;
    const std::string low = ToLowerStr(meshName);
    for (const auto& zone : ar_part_zones)
    {
        const std::string& z = zone.first;
        if (z.back() == '*' ? low.compare(0, z.size() - 1, z, 0, z.size() - 1) == 0 : low == z) return zone.second;
    }
    return -1;
}

void Actor::SetHandling(Handling h)
{
    auto limit = [](float x, float lo, float hi, float stock = 1.f) {
        return std::isfinite(x) ? Math::Clamp(x, lo, hi) : stock;
    };
    h.frontGrip = limit(h.frontGrip, .7f, 1.3f);
    h.rearGrip = limit(h.rearGrip, .7f, 1.3f);
    h.steeringLock = limit(h.steeringLock, .7f, 1.2f);
    h.steeringReturn = limit(h.steeringReturn, .5f, 2.f);
    h.brakeFront = limit(h.brakeFront, .3f, .8f, .5f);
    h.finalDrive = limit(h.finalDrive, .75f, 1.35f);
    WakeParked();
    m_handling = h;
    if (ar_engine)
    {
        ar_engine->setFinalDriveMultiplier(h.finalDrive);
        ar_engine->setElectricUnlock(h.evUnlock);
    }

    // Use the rest pose, so steering, deformation and wheel order in mods do not
    // change the axle assignment. Grip stays separate from puncture/repair.
    if (!ar_num_wheels || ar_initial_node_positions.size() != size_t(ar_num_nodes)) return;
    Vector3 fwd(-1, 0, 0);
    if (ar_main_camera_node_pos >= 0 && ar_main_camera_node_pos < ar_num_nodes &&
        ar_main_camera_node_dir >= 0 && ar_main_camera_node_dir < ar_num_nodes)
    {
        auto d = ar_main_camera_dir_corr * (ar_initial_node_positions[ar_main_camera_node_pos] -
                                          ar_initial_node_positions[ar_main_camera_node_dir]);
        d.y = 0;
        if (d.squaredLength() > 1e-4f) fwd = d.normalisedCopy();
    }
    float hub[MAX_WHEELS] = {};
    float lo = 1e20f, hi = -1e20f;
    for (int i = 0; i < ar_num_wheels; ++i)
    {
        auto& w = ar_wheels[i];
        if (!w.wh_axis_node_0 || !w.wh_axis_node_1) continue;
        hub[i] = .5f * fwd.dotProduct(ar_initial_node_positions[w.wh_axis_node_0->pos] +
                                      ar_initial_node_positions[w.wh_axis_node_1->pos]);
        lo = std::min(lo, hub[i]);
        hi = std::max(hi, hub[i]);
    }
    float total = 0;
    int braked = 0;
    for (int i = 0; i < ar_num_wheels; ++i)
    {
        auto& w = ar_wheels[i];
        const bool front = hub[i] >= (lo + hi) * .5f;
        for (int k = 0; k < w.wh_num_nodes; ++k)
            if (w.wh_nodes[k]) w.wh_nodes[k]->nd_axle_grip = front ? h.frontGrip : h.rearGrip;
        if (w.wh_braking == WheelBraking::NONE) continue;
        w.wh_brake_scale = front ? h.brakeFront : 1.f - h.brakeFront;
        total += w.wh_brake_scale;
        ++braked;
    }
    // Preserve total foot-brake torque including on multi-axle vehicles.
    if (total > 0)
        for (int i = 0; i < ar_num_wheels; ++i)
            if (ar_wheels[i].wh_braking != WheelBraking::NONE)
                ar_wheels[i].wh_brake_scale *= float(braked) / total;
}

void Actor::SetTuning(float powerMul, float gripMul, float suspStiffMul, float rideHeightMeters)
{
    m_tune_power_mul = Math::Clamp(powerMul, 0.50f, 2.50f);
    m_tune_grip_mul = Math::Clamp(gripMul, 0.60f, 1.60f);
    m_step_limits_dirty = true;

    if (!m_tune_bases_captured && ar_nodes && ar_beams)
    {
        m_tune_bases_captured = true;
        m_tune_base_tyre_fric.clear();
        for (int i = 0; i < ar_num_nodes; ++i)
        {
            if (ar_nodes[i].nd_tyre_node)
                m_tune_base_tyre_fric.push_back({i, ar_nodes[i].friction_coef});
        }
    }

    // Apply live grip tuning to FULL 2000 Hz soft-body nodes
    if (ar_nodes)
    {
        for (const auto& kv : m_tune_base_tyre_fric)
            if (kv.first >= 0 && kv.first < ar_num_nodes)
                ar_nodes[kv.first].friction_coef = kv.second * m_tune_grip_mul;
    }
    if (std::isfinite(suspStiffMul) && std::isfinite(rideHeightMeters))
    {
        SuspensionTuning t = m_susp.tuning;
        for (int a = 0; a < 2; ++a)
        {
            t.spring[a] = suspStiffMul;
            t.height[a] = rideHeightMeters;
        }
        SetSuspension(t);
    }
}

void Actor::BuildPanelTable()
{
    m_parts_built = true;
    m_parts.assign(ar_flexbodies.size(), PanelPartState{});
    if (ar_flexbodies.empty())
        return;

    const Vector3 chassisPos = GetOrbitCenter();
    Vector3 curFwd = GetDirection();
    if (curFwd.squaredLength() < 1e-4f) curFwd = Vector3(-1.0f, 0.0f, 0.0f);
    else curFwd.normalise();
    Vector3 curUp = GetUp();
    if (curUp.squaredLength() < 1e-4f) curUp = Vector3::UNIT_Y;
    else curUp.normalise();
    Vector3 curRight = curFwd.crossProduct(curUp);
    if (curRight.squaredLength() < 1e-4f) curRight = Vector3::UNIT_Z;
    else curRight.normalise();
    curUp = curRight.crossProduct(curFwd).normalisedCopy();

    bool hasGrp[7] = {};
    Vector3 grpMin[7], grpMax[7];
    for (int g = 0; g < 7; ++g)
    {
        grpMin[g] = Vector3(1e9f, 1e9f, 1e9f);
        grpMax[g] = Vector3(-1e9f, -1e9f, -1e9f);
    }

    int totalNonTyre = 0;
    for (int ni = 0; ni < ar_num_nodes; ++ni)
        if (!ar_nodes[ni].nd_tyre_node && !ar_nodes[ni].nd_rim_node && !ar_nodes[ni].nd_cinecam_node) totalNonTyre++;

    for (size_t i = 0; i < ar_flexbodies.size(); ++i)
    {
        auto& fb = ar_flexbodies[i];
        fb.ComputeAdaptive(*this, 0.0f);

        auto& ps = m_parts[i];
        Vector3 pmin, pmax;
        if (!fb.GetRestBoundsInBasis(chassisPos, curFwd, curUp, curRight, pmin, pmax))
            continue;

        ps.centerLocal = 0.5f * (pmin + pmax);
        ps.halfHeight = Math::Clamp(0.5f * (pmax.y - pmin.y), 0.10f, 0.42f);
        ps.halfRadius = Math::Clamp(0.5f * std::max(pmax.x - pmin.x, pmax.z - pmin.z), 0.22f, 0.72f);
        const std::string low = ToLowerStr(fb.GetMeshName());

        const bool isChassisSized = (totalNonTyre > 20 && static_cast<int>(fb.GetUsedNodes().size()) > (totalNonTyre * 45) / 100);
        const bool isInteriorFloor = (low.find("carpet") != std::string::npos || low.find("intercarpet") != std::string::npos || low.find("floor") != std::string::npos);

        const int zone = GetPartZone(fb.GetMeshName());
        if (zone >= 0)
            ps.kind = static_cast<PanelPartState::Kind>(zone);
        else if (!isChassisSized && !isInteriorFloor)
        {
            if (low.find("hood") != std::string::npos || low.find("bonnet") != std::string::npos)
                ps.kind = PanelPartState::PART_HOOD;
            else if (low.find("trunk") != std::string::npos || low.find("tailgate") != std::string::npos ||
                     low.find("boot") != std::string::npos || low.find("hatch") != std::string::npos)
                ps.kind = PanelPartState::PART_TRUNK;
            else if (low.find("fbump") != std::string::npos || low.find("frontbump") != std::string::npos ||
                     low.find("f_bump") != std::string::npos || low.find("bumperf") != std::string::npos ||
                     (low.find("bump") != std::string::npos && ps.centerLocal.x > 0.35f))
                ps.kind = PanelPartState::PART_FRONT_BUMPER;
            else if (low.find("rbump") != std::string::npos || low.find("rearbump") != std::string::npos ||
                     low.find("r_bump") != std::string::npos || low.find("bumperr") != std::string::npos ||
                     (low.find("bump") != std::string::npos && ps.centerLocal.x < -0.35f))
                ps.kind = PanelPartState::PART_REAR_BUMPER;
            else if (low.find("door") != std::string::npos)
            {
                if (!(pmin.z < -0.35f && pmax.z > 0.35f))
                    ps.kind = (ps.centerLocal.z < 0.0f) ? PanelPartState::PART_DOOR_LEFT : PanelPartState::PART_DOOR_RIGHT;
            }
        }

        const int k = static_cast<int>(ps.kind);
        if (k > 0 && k < 7)
        {
            hasGrp[k] = true;
            grpMin[k].x = std::min(grpMin[k].x, pmin.x); grpMax[k].x = std::max(grpMax[k].x, pmax.x);
            grpMin[k].y = std::min(grpMin[k].y, pmin.y); grpMax[k].y = std::max(grpMax[k].y, pmax.y);
            grpMin[k].z = std::min(grpMin[k].z, pmin.z); grpMax[k].z = std::max(grpMax[k].z, pmax.z);
        }
    }

    // Topology forset propagation pass so companion trim/glass/lights swing with their panel
    {
        std::vector<std::vector<NodeNum_t>> grpNodes(7);
        for (size_t i = 0; i < ar_flexbodies.size(); ++i)
        {
            const int k = static_cast<int>(m_parts[i].kind);
            if (k <= 0 || k >= 7) continue;
            const auto& u = ar_flexbodies[i].GetUsedNodes();
            grpNodes[k].insert(grpNodes[k].end(), u.begin(), u.end());
        }
        for (int k = 1; k < 7; ++k)
        {
            std::sort(grpNodes[k].begin(), grpNodes[k].end());
            grpNodes[k].erase(std::unique(grpNodes[k].begin(), grpNodes[k].end()), grpNodes[k].end());
        }
        for (size_t i = 0; i < ar_flexbodies.size(); ++i)
        {
            if (m_parts[i].kind != PanelPartState::PART_BODY || GetPartZone(ar_flexbodies[i].GetMeshName()) >= 0) continue;
            const auto& u = ar_flexbodies[i].GetUsedNodes();
            if (u.empty()) continue;
            if (totalNonTyre > 20 && static_cast<int>(u.size()) > (totalNonTyre * 40) / 100) continue;
            int bestK = 0;
            float bestFrac = 0.0f;
            for (int k = 1; k < 7; ++k)
            {
                if (grpNodes[k].empty()) continue;
                int overlap = 0;
                for (NodeNum_t nid : u)
                    if (std::binary_search(grpNodes[k].begin(), grpNodes[k].end(), nid)) overlap++;
                const float frac = static_cast<float>(overlap) / static_cast<float>(u.size());
                if (frac >= 0.60f && frac > bestFrac) { bestFrac = frac; bestK = k; }
            }
            if (bestK > 0)
            {
                m_parts[i].kind = static_cast<PanelPartState::Kind>(bestK);
                hasGrp[bestK] = true;
                const Vector3& cl = m_parts[i].centerLocal;
                grpMin[bestK].x = std::min(grpMin[bestK].x, cl.x); grpMax[bestK].x = std::max(grpMax[bestK].x, cl.x);
                grpMin[bestK].y = std::min(grpMin[bestK].y, cl.y); grpMax[bestK].y = std::max(grpMax[bestK].y, cl.y);
                grpMin[bestK].z = std::min(grpMin[bestK].z, cl.z); grpMax[bestK].z = std::max(grpMax[bestK].z, cl.z);
            }
        }
    }

    for (auto& ps : m_parts)
    {
        const int k = static_cast<int>(ps.kind);
        if (k <= 0 || k >= 7 || !hasGrp[k]) continue;
        const Vector3& mn = grpMin[k];
        const Vector3& mx = grpMax[k];
        const Vector3 mid = 0.5f * (mn + mx);
        if (ps.kind == PanelPartState::PART_HOOD)
        {
            ps.hingeLocal  = Vector3(mn.x + 0.04f, mx.y, mid.z);
            ps.handleLocal = Vector3(mx.x - 0.04f, mid.y + 0.08f, mid.z);
        }
        else if (ps.kind == PanelPartState::PART_TRUNK)
        {
            ps.hingeLocal  = Vector3(mx.x - 0.04f, mx.y, mid.z);
            ps.handleLocal = Vector3(mn.x + 0.04f, mid.y + 0.06f, mid.z);
        }
        else if (ps.kind == PanelPartState::PART_FRONT_BUMPER)
        {
            ps.hingeLocal  = Vector3(mn.x, mx.y, mid.z);
            ps.handleLocal = Vector3(mx.x, mid.y, mid.z);
        }
        else if (ps.kind == PanelPartState::PART_REAR_BUMPER)
        {
            ps.hingeLocal  = Vector3(mx.x, mx.y, mid.z);
            ps.handleLocal = Vector3(mn.x, mid.y, mid.z);
        }
        else if (ps.kind == PanelPartState::PART_DOOR_LEFT)
        {
            ps.hingeLocal  = Vector3(mx.x - 0.05f, mid.y, mn.z);
            ps.handleLocal = Vector3(mn.x + 0.14f, mid.y + 0.06f, mn.z - 0.04f);
        }
        else if (ps.kind == PanelPartState::PART_DOOR_RIGHT)
        {
            ps.hingeLocal  = Vector3(mx.x - 0.05f, mid.y, mx.z);
            ps.handleLocal = Vector3(mn.x + 0.14f, mid.y + 0.06f, mx.z + 0.04f);
        }
    }
}

void Actor::StepPanelHingesAndApply(float dtVis)
{
    if (ar_flexbodies.empty())
        return;
    if (!m_parts_built || m_parts.size() != ar_flexbodies.size())
        BuildPanelTable();

    const Vector3 chassisPos = GetOrbitCenter();
    Vector3 fwd = GetDirection();
    if (fwd.squaredLength() < 1e-4f) fwd = Vector3(-1.0f, 0.0f, 0.0f);
    else fwd.normalise();
    Vector3 up = GetUp();
    if (up.squaredLength() < 1e-4f) up = Vector3::UNIT_Y;
    else up.normalise();
    Vector3 right = fwd.crossProduct(up);
    if (right.squaredLength() < 1e-4f) right = Vector3::UNIT_Z;
    else right.normalise();
    up = right.crossProduct(fwd).normalisedCopy();
    const Vector3 curVel = (ar_num_nodes > 0 && ar_nodes) ? ar_nodes[0].Velocity : Vector3::ZERO;

    const float dt = Math::Clamp(dtVis, 0.004f, 0.05f);
    const Vector3 accel = (curVel - m_prev_panel_vel) / dt;
    m_prev_panel_vel = curVel;
    const float fwdAccel = Math::Clamp(accel.dotProduct(fwd), -25.0f, 25.0f);
    const float latAccel = Math::Clamp(accel.dotProduct(right), -25.0f, 25.0f);
    const float fwdSpd = std::max(0.0f, curVel.dotProduct(fwd));

    Matrix3 R;
    R.SetColumn(0, fwd);
    R.SetColumn(1, up);
    R.SetColumn(2, right);

    for (size_t i = 0; i < ar_flexbodies.size() && i < m_parts.size(); ++i)
    {
        auto& ps = m_parts[i];
        if (ps.detached)
            continue;

        bool wantOpen = false;
        float targetOpen = 0.0f;
        float maxOpen = 0.85f;
        float dynTorque = 0.0f;
        Vector3 hingeAxis = right;
        float rotSign = 1.0f;

        const Vector3 leverLocal = ps.centerLocal - ps.hingeLocal;
        if (ps.kind == PanelPartState::PART_HOOD)
        {
            wantOpen = (m_panel_open_mask & 1u) != 0;
            if (wantOpen)
            {
                targetOpen = Math::Clamp(0.76f + fwdSpd * 0.008f, 0.72f, 0.96f);
                dynTorque = fwdAccel * 0.08f + fwdSpd * 0.03f;
            }
            maxOpen = 1.02f;
            hingeAxis = right;
            rotSign = (leverLocal.x >= 0.0f) ? 1.0f : -1.0f;
        }
        else if (ps.kind == PanelPartState::PART_TRUNK)
        {
            wantOpen = (m_panel_open_mask & 2u) != 0;
            if (wantOpen)
            {
                targetOpen = 0.82f;
                dynTorque = -fwdAccel * 0.07f;
            }
            maxOpen = 1.05f;
            hingeAxis = right;
            rotSign = (leverLocal.x >= 0.0f) ? 1.0f : -1.0f;
        }
        else if (ps.kind == PanelPartState::PART_DOOR_LEFT)
        {
            wantOpen = (m_panel_open_mask & 4u) != 0;
            if (wantOpen)
            {
                targetOpen = 0.96f;
                dynTorque = -fwdAccel * 0.09f - latAccel * 0.08f;
            }
            maxOpen = 1.15f;
            hingeAxis = up;
            const float swingZ = -leverLocal.x;
            rotSign = (swingZ < 0.0f) ? 1.0f : -1.0f;
        }
        else if (ps.kind == PanelPartState::PART_DOOR_RIGHT)
        {
            wantOpen = (m_panel_open_mask & 8u) != 0;
            if (wantOpen)
            {
                targetOpen = 0.96f;
                dynTorque = -fwdAccel * 0.09f + latAccel * 0.08f;
            }
            maxOpen = 1.15f;
            hingeAxis = up;
            const float swingZ = -leverLocal.x;
            rotSign = (swingZ > 0.0f) ? 1.0f : -1.0f;
        }
        else
        {
            continue;
        }

        if (targetOpen > 0.005f || ps.openAngle > 0.004f || std::fabs(ps.openAngVel) > 0.01f)
        {
            const float stiffness = wantOpen ? 10.5f : 15.0f;
            const float damping = wantOpen ? 6.4f : 7.8f;
            const float acc = (targetOpen - ps.openAngle) * stiffness - ps.openAngVel * damping + dynTorque;
            ps.openAngVel += acc * dt;
            ps.openAngle += ps.openAngVel * dt;
            if (ps.openAngle < 0.0f) { ps.openAngle = 0.0f; ps.openAngVel = 0.0f; }
            else if (ps.openAngle > maxOpen) { ps.openAngle = maxOpen; ps.openAngVel *= -0.15f; }
            if (!wantOpen && targetOpen <= 0.005f && ps.openAngle < 0.012f && std::fabs(ps.openAngVel) < 0.25f)
            {
                ps.openAngle = 0.0f;
                ps.openAngVel = 0.0f;
            }
        }

        if (ps.openAngle > 0.004f)
        {
            auto& fb = ar_flexbodies[i];
            const Vector3 pivotWorld = chassisPos + R * ps.hingeLocal;
            const Quaternion qHinge(Radian(rotSign * ps.openAngle), hingeAxis);
            const Matrix3 Rh = QuatToMat(qHinge);
            const Vector3 newOrigin = pivotWorld + Rh * (fb.GetFrameOrigin() - pivotWorld);
            const Matrix3& fbB = fb.GetFrameBasis();
            Matrix3 newBasis;
            newBasis.SetColumn(0, Rh * fbB.GetColumn(0));
            newBasis.SetColumn(1, Rh * fbB.GetColumn(1));
            newBasis.SetColumn(2, Rh * fbB.GetColumn(2));
            fb.SetFrameTransform(newOrigin, newBasis);
        }
    }
}

std::vector<Actor::InteractivePartInfo> Actor::GetInteractiveParts() const
{
    std::vector<InteractivePartInfo> out;
    if (ar_num_nodes <= 0 || !ar_nodes)
        return out;

    if (!m_parts_built && !ar_flexbodies.empty())
        const_cast<Actor*>(this)->BuildPanelTable();

    const Vector3 chassisPos = GetOrbitCenter();
    Vector3 fwd = GetDirection();
    if (fwd.squaredLength() < 1e-4f) fwd = Vector3(-1.0f, 0.0f, 0.0f);
    else fwd.normalise();
    Vector3 up = GetUp();
    if (up.squaredLength() < 1e-4f) up = Vector3::UNIT_Y;
    else up.normalise();
    Vector3 right = fwd.crossProduct(up);
    if (right.squaredLength() < 1e-4f) right = Vector3::UNIT_Z;
    else right.normalise();
    up = right.crossProduct(fwd).normalisedCopy();
    Matrix3 R;
    R.SetColumn(0, fwd);
    R.SetColumn(1, up);
    R.SetColumn(2, right);

    // 1. Existing commands2 interactive door/hatch/cab pairs (in FULL mode, with real 3D handle positions!)
    //    Track which body zones are already controlled by real commands2 so section #2 NEVER spawns duplicate
    //    synthetic panel_* triggers that tear inner panels apart or flip pickup tailgates upward!
    bool cmdCoveredKind[7] = {};
    std::vector<Vector3> cmdHandlePositions;
    for (size_t ci = 0; ci < ar_command_pairs.size(); ++ci)
    {
        const auto& cp = ar_command_pairs[ci];
        if (cp.isRotator || cp.beamRefs.empty()) continue;
        std::string lowDesc = ToLowerStr(cp.description);
        // Only show body access controls (doors, hood, trunk, tailgate, cab, hatch, ramp) as 3D walk handles!
        const bool isBodyAccess =
            lowDesc.find("door") != std::string::npos || lowDesc.find("hood") != std::string::npos ||
            lowDesc.find("bonnet") != std::string::npos ||
            lowDesc.find("trunk") != std::string::npos || lowDesc.find("boot") != std::string::npos ||
            lowDesc.find("tail") != std::string::npos || lowDesc.find("gate") != std::string::npos ||
            lowDesc.find("hatch") != std::string::npos || lowDesc.find("bed") != std::string::npos ||
            lowDesc.find("cab") != std::string::npos || lowDesc.find("ramp") != std::string::npos;
        if (!isBodyAccess) continue;

        Vector3 handlePos = Vector3::ZERO;
        int cnt = 0;
        // A command actuator may be anchored farther from the centre than the
        // door latch. Prefer the actual panel over the radial-distance fallback.
        std::vector<int> movingNodes;
        const auto onDoor = [this](NodeNum_t node) {
            for (size_t i = 0; i < ar_flexbodies.size() && i < m_parts.size(); ++i)
            {
                const auto kind = m_parts[i].kind;
                if (kind != PanelPartState::PART_DOOR_LEFT && kind != PanelPartState::PART_DOOR_RIGHT) continue;
                const auto& nodes = ar_flexbodies[i].GetUsedNodes();
                if (std::binary_search(nodes.begin(), nodes.end(), node)) return true;
            }
            return false;
        };
        for (const auto& br : cp.beamRefs)
        {
            if (br.beamIdx >= 0 && br.beamIdx < ar_num_beams)
            {
                const auto& b = ar_beams[br.beamIdx];
                if (b.p1 && b.p2)
                {
                    const float d1 = b.p1->AbsPosition.squaredDistance(chassisPos);
                    const float d2 = b.p2->AbsPosition.squaredDistance(chassisPos);
                    const node_t* outer = (d2 >= d1) ? b.p2 : b.p1;
                    if (lowDesc.find("door") != std::string::npos && !onDoor(outer->pos))
                    {
                        const node_t* other = outer == b.p1 ? b.p2 : b.p1;
                        if (onDoor(other->pos)) outer = other;
                    }
                    movingNodes.push_back(outer->pos);
                    handlePos += outer->AbsPosition;
                    cnt++;
                }
            }
        }
        const float cmdProgress = ComputeCommandPairProgress(cp);
        if (cnt <= 0) continue;
        handlePos /= static_cast<float>(cnt);
        // Refine handlePos using the actual panel FlexBody nodes attached to movingNodes (if any non-chassis FlexBody owns them!)
        if (!movingNodes.empty() && !ar_flexbodies.empty())
        {
            int totalNonTyre = 0;
            for (int ni = 0; ni < ar_num_nodes; ++ni)
                if (!ar_nodes[ni].nd_tyre_node && !ar_nodes[ni].nd_rim_node && !ar_nodes[ni].nd_cinecam_node) totalNonTyre++;
            Vector3 fbSum = Vector3::ZERO;
            int fbCnt = 0;
            for (const auto& fb : ar_flexbodies)
            {
                const auto& u = fb.GetUsedNodes();
                if (u.empty() || (totalNonTyre > 20 && static_cast<int>(u.size()) > (totalNonTyre * 35) / 100)) continue;
                bool matched = false;
                for (int mn : movingNodes)
                {
                    if (std::binary_search(u.begin(), u.end(), static_cast<NodeNum_t>(mn))) { matched = true; break; }
                }
                if (matched)
                {
                    for (NodeNum_t nid : u)
                    {
                        if (nid < ar_num_nodes) { fbSum += ar_nodes[nid].AbsPosition; fbCnt++; }
                    }
                }
            }
            if (fbCnt > 0)
                handlePos = fbSum / static_cast<float>(fbCnt);
        }
        // Push slightly outward toward nearest side so handle floats cleanly just outside the door surface!
        Vector3 rel = handlePos - chassisPos;
        const float fwdDot = rel.dotProduct(fwd);
        const float sideDot = rel.dotProduct(right);
        if (std::fabs(sideDot) > 0.25f)
            handlePos += right * ((sideDot > 0.0f ? 1.0f : -1.0f) * 0.14f);

        // Classify which panel kind this authentic commands2 pair owns
        if (lowDesc.find("hood") != std::string::npos || lowDesc.find("bonnet") != std::string::npos)
            cmdCoveredKind[static_cast<int>(PanelPartState::PART_HOOD)] = true;
        if (lowDesc.find("trunk") != std::string::npos || lowDesc.find("boot") != std::string::npos ||
            lowDesc.find("tail") != std::string::npos || lowDesc.find("gate") != std::string::npos ||
            lowDesc.find("hatch") != std::string::npos || lowDesc.find("bed") != std::string::npos ||
            lowDesc.find("ramp") != std::string::npos ||
            (lowDesc.find("rear") != std::string::npos && lowDesc.find("door") == std::string::npos))
            cmdCoveredKind[static_cast<int>(PanelPartState::PART_TRUNK)] = true;
        if (lowDesc.find("door") != std::string::npos)
        {
            const bool isLeftName = (lowDesc.find("left") != std::string::npos || lowDesc.find("driver") != std::string::npos || lowDesc.find("_l") != std::string::npos || lowDesc.find("fl") != std::string::npos || lowDesc.find("rl") != std::string::npos);
            const bool isRightName = (lowDesc.find("right") != std::string::npos || lowDesc.find("pass") != std::string::npos || lowDesc.find("_r") != std::string::npos || lowDesc.find("fr") != std::string::npos || lowDesc.find("rr") != std::string::npos);
            if (isLeftName && !isRightName)
                cmdCoveredKind[static_cast<int>(PanelPartState::PART_DOOR_LEFT)] = true;
            else if (isRightName && !isLeftName)
                cmdCoveredKind[static_cast<int>(PanelPartState::PART_DOOR_RIGHT)] = true;
            else if (sideDot < -0.10f)
                cmdCoveredKind[static_cast<int>(PanelPartState::PART_DOOR_LEFT)] = true;
            else if (sideDot > 0.10f)
                cmdCoveredKind[static_cast<int>(PanelPartState::PART_DOOR_RIGHT)] = true;
            else
            {
                cmdCoveredKind[static_cast<int>(PanelPartState::PART_DOOR_LEFT)] = true;
                cmdCoveredKind[static_cast<int>(PanelPartState::PART_DOOR_RIGHT)] = true;
            }
        }
        else if (fwdDot > 0.65f && std::fabs(sideDot) < 0.45f)
            cmdCoveredKind[static_cast<int>(PanelPartState::PART_HOOD)] = true;
        else if (fwdDot < -0.65f && std::fabs(sideDot) < 0.45f)
            cmdCoveredKind[static_cast<int>(PanelPartState::PART_TRUNK)] = true;

        InteractivePartInfo info;
        info.id = "cmd_" + std::to_string(ci);
        info.label = cp.description.empty() ? ("Door " + std::to_string(ci + 1)) : cp.description;
        info.worldPos = handlePos;
        info.isOpen = (cmdProgress > 0.35f);
        info.isCommand = true;
        info.cmdShortKey = cp.shortKey;
        info.cmdLongKey = cp.longKey;
        cmdHandlePositions.push_back(info.worldPos);
        out.push_back(info);
    }

    // 2. Universal Hinged Panels fallback (ONLY for hoods/trunks/doors NOT already driven by real commands2!)
    bool addedKind[7] = {};
    for (size_t i = 0; i < m_parts.size(); ++i)
    {
        const auto& ps = m_parts[i];
        if (ps.detached) continue;
        if ((i < 64) && ((m_hidden_flex_mask & (uint64_t(1) << i)) != 0)) continue;
        const int k = static_cast<int>(ps.kind);
        if (k <= 0 || k >= 7 || addedKind[k] || cmdCoveredKind[k]) continue;

        const Vector3 candPos = chassisPos + R * ps.handleLocal;
        bool overlapsRealCmd = false;
        for (const auto& cpPos : cmdHandlePositions)
        {
            if (cpPos.squaredDistance(candPos) < 0.85f * 0.85f)
            {
                overlapsRealCmd = true;
                break;
            }
        }
        if (overlapsRealCmd) continue;

        InteractivePartInfo info;
        if (ps.kind == PanelPartState::PART_HOOD)
        {
            info.id = "panel_hood";
            info.label = "Hood";
            info.isOpen = (m_panel_open_mask & 1u) != 0;
        }
        else if (ps.kind == PanelPartState::PART_TRUNK)
        {
            info.id = "panel_trunk";
            info.label = "Trunk";
            info.isOpen = (m_panel_open_mask & 2u) != 0;
        }
        else if (ps.kind == PanelPartState::PART_DOOR_LEFT)
        {
            info.id = "panel_door_l";
            info.label = "Left Door";
            info.isOpen = (m_panel_open_mask & 4u) != 0;
        }
        else if (ps.kind == PanelPartState::PART_DOOR_RIGHT)
        {
            info.id = "panel_door_r";
            info.label = "Right Door";
            info.isOpen = (m_panel_open_mask & 8u) != 0;
        }
        else
        {
            continue;
        }
        addedKind[k] = true;
        info.worldPos = candPos;
        info.isCommand = false;
        out.push_back(info);
    }
    return out;
}

// A parked chassis says nothing about a moving fork, door or loose body panel.
bool Actor::HasMovingParts() const
{
    for (const auto& cp : ar_command_pairs)
    {
        if (GetCommandPairMovingDir(cp) != 0) return true;
        for (int key : {cp.shortKey, cp.longKey})
        {
            if (key < 1 || key > MAX_COMMANDS) continue;
            const auto& input = ar_command_key[key];
            if (input.playerInputValue > .001f || input.triggerInputValue > .001f) return true;
        }
    }
    for (const auto& part : m_parts)
    {
        if (!part.detached && std::abs(part.openAngVel) > .01f) return true;
    }
    return false;
}

bool Actor::ToggleInteractivePart(const std::string& partId)
{
    if (partId.rfind("cmd_", 0) == 0)
    {
        const int ci = std::atoi(partId.c_str() + 4);
        if (ci >= 0 && ci < static_cast<int>(ar_command_pairs.size()))
        {
            const auto& cp = ar_command_pairs[ci];
            ToggleCommandPair(cp.shortKey, cp.longKey);
            return true;
        }
        return false;
    }

    uint8_t bit = 0;
    PanelPartState::Kind targetKind = PanelPartState::PART_BODY;
    if (partId == "panel_hood")        { bit = 1u; targetKind = PanelPartState::PART_HOOD; }
    else if (partId == "panel_trunk")  { bit = 2u; targetKind = PanelPartState::PART_TRUNK; }
    else if (partId == "panel_door_l") { bit = 4u; targetKind = PanelPartState::PART_DOOR_LEFT; }
    else if (partId == "panel_door_r") { bit = 8u; targetKind = PanelPartState::PART_DOOR_RIGHT; }
    else return false;

    if (!m_parts_built && !ar_flexbodies.empty())
        BuildPanelTable();

    WakeParked();
    m_panel_open_mask ^= bit;
    const bool nowOpen = (m_panel_open_mask & bit) != 0;
    for (auto& ps : m_parts)
    {
        if (ps.kind == targetKind && !ps.detached)
            ps.openAngVel = nowOpen ? 0.65f : -0.85f;
    }
    return true;
}

void Actor::SetPanelOpenMask(uint8_t mask)
{
    const uint8_t diff = m_panel_open_mask ^ mask;
    m_panel_open_mask = mask;
    if (diff == 0) return;
    WakeParked();
    if (!m_parts_built && !ar_flexbodies.empty())
        BuildPanelTable();
    for (auto& ps : m_parts)
    {
        if (ps.detached) continue;
        uint8_t bit = 0;
        if (ps.kind == PanelPartState::PART_HOOD) bit = 1u;
        else if (ps.kind == PanelPartState::PART_TRUNK) bit = 2u;
        else if (ps.kind == PanelPartState::PART_DOOR_LEFT) bit = 4u;
        else if (ps.kind == PanelPartState::PART_DOOR_RIGHT) bit = 8u;
        if (bit != 0 && (diff & bit) != 0)
            ps.openAngVel = ((mask & bit) != 0) ? 3.0f : -3.5f;
    }
}
