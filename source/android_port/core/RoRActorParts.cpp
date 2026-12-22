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
// Live Configurator Tuning + Universal Hinged Interactive Panels (FULL & LITE)
// ============================================================================
void Actor::AddPartZone(const std::string& spec)
{
    static const std::pair<const char*, int> KINDS[] = {
        {"body", LitePartState::PART_BODY}, {"hood", LitePartState::PART_HOOD}, {"trunk", LitePartState::PART_TRUNK},
        {"front_bumper", LitePartState::PART_FRONT_BUMPER}, {"rear_bumper", LitePartState::PART_REAR_BUMPER},
        {"door_left", LitePartState::PART_DOOR_LEFT}, {"door_right", LitePartState::PART_DOOR_RIGHT}};
    const size_t colon = spec.find(':');
    if (colon == std::string::npos) return;
    const auto clean = [](std::string s) {
        const char* const blank = " \t\r";
        const size_t a = s.find_first_not_of(blank);
        return a == std::string::npos ? std::string() : LiteToLower(s.substr(a, s.find_last_not_of(blank) - a + 1));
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
    const std::string low = LiteToLower(meshName);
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
    if (ar_engine) ar_engine->setFinalDriveMultiplier(h.finalDrive);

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
    m_tune_susp_mul = Math::Clamp(suspStiffMul, 0.60f, 1.80f);
    m_tune_ride_height = Math::Clamp(rideHeightMeters, -0.08f, 0.12f);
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
        m_tune_base_shocks.clear();
        for (int i = 0; i < ar_num_beams; ++i)
        {
            const auto& b = ar_beams[i];
            if (b.bounded == SHOCK1 || b.bounded == SHOCK2 || b.bounded == SHOCK3)
                m_tune_base_shocks.push_back({i, b.k, b.d, b.refL});
        }
    }

    // Apply live grip & suspension tuning to FULL 2000 Hz soft-body nodes & shock beams!
    if (ar_nodes)
    {
        for (const auto& kv : m_tune_base_tyre_fric)
            if (kv.first >= 0 && kv.first < ar_num_nodes)
                ar_nodes[kv.first].friction_coef = kv.second * m_tune_grip_mul;
    }
    if (ar_beams)
    {
        const float dampScale = std::sqrt(m_tune_susp_mul);
        for (const auto& sb : m_tune_base_shocks)
        {
            if (sb.beamIdx < 0 || sb.beamIdx >= ar_num_beams) continue;
            auto& b = ar_beams[sb.beamIdx];
            if (b.bm_broken || b.bm_disabled) continue;
            b.k = sb.k * m_tune_susp_mul;
            b.d = sb.d * dampScale;
            // Adjust suspension shock rest length cleanly for ride height (clamped safely within shock bounds!)
            if (sb.refL > 0.05f && b.p1 && b.p2)
            {
                const float dy = std::fabs(b.p1->RelPosition.y - b.p2->RelPosition.y);
                const float len = (b.p1->RelPosition - b.p2->RelPosition).length();
                if (len > 1e-4f && (dy / len) > 0.35f)
                {
                    const float targetL = Math::Clamp(sb.refL + m_tune_ride_height, sb.refL * 0.72f, sb.refL * 1.35f);
                    b.L = targetL;
                }
            }
        }
    }
}

void Actor::StepPanelHingesAndApply(float dtVis)
{
    if (ar_flexbodies.empty())
        return;
    if (!m_lite.partsBuilt || m_lite.parts.size() != ar_flexbodies.size())
        BuildLitePartTable();

    Vector3 chassisPos, fwd, up, right, curVel;
    if (m_lite.active)
    {
        chassisPos = m_lite.pos;
        const Matrix3 R = LiteQuatToMat(m_lite.rot);
        fwd = R.GetColumn(0);
        up = R.GetColumn(1);
        right = R.GetColumn(2);
        curVel = m_lite.vel;
    }
    else
    {
        chassisPos = GetOrbitCenter();
        fwd = GetDirection();
        if (fwd.squaredLength() < 1e-4f) fwd = Vector3(-1.0f, 0.0f, 0.0f);
        else fwd.normalise();
        up = GetUp();
        if (up.squaredLength() < 1e-4f) up = Vector3::UNIT_Y;
        else up.normalise();
        right = fwd.crossProduct(up);
        if (right.squaredLength() < 1e-4f) right = Vector3::UNIT_Z;
        else right.normalise();
        up = right.crossProduct(fwd).normalisedCopy();
        curVel = (ar_num_nodes > 0 && ar_nodes) ? ar_nodes[0].Velocity : Vector3::ZERO;
    }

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

    for (size_t i = 0; i < ar_flexbodies.size() && i < m_lite.parts.size(); ++i)
    {
        auto& ps = m_lite.parts[i];
        if (ps.detached)
            continue;

        bool wantOpen = false;
        bool crashPopped = false;
        float targetOpen = 0.0f;
        float maxOpen = 0.85f;
        float dynTorque = 0.0f;
        Vector3 hingeAxis = right;
        float rotSign = 1.0f;

        const Vector3 leverLocal = ps.centerLocal - ps.hingeLocal;
        if (ps.kind == LitePartState::PART_HOOD)
        {
            wantOpen = (m_panel_open_mask & 1u) != 0;
            const bool poppedByCrash = (m_lite.active && m_lite.dmgFront > 0.24f);
            if (wantOpen)
            {
                targetOpen = Math::Clamp(0.76f + fwdSpd * 0.008f, 0.72f, 0.96f);
                dynTorque = fwdAccel * 0.08f + fwdSpd * 0.03f;
            }
            else if (poppedByCrash)
            {
                // Popped latch bounces up on impact, then GRAVITY drops the hood back down onto the engine bay!
                // Only stays barely ajar (~2-4 deg) when stopped; wind lifts gently at speed and gravity lowers it on braking/stop.
                crashPopped = true;
                const float windLift = std::max(0.0f, fwdSpd - 9.0f) * 0.011f;
                targetOpen = Math::Clamp(0.03f + m_lite.dmgFront * 0.04f + windLift, 0.03f, 0.36f);
                dynTorque = -fwdAccel * 0.04f;
            }
            maxOpen = 1.02f;
            hingeAxis = right;
            // Right-hand rule around +right (0,0,1): +angle lifts lever.x > 0 UPWARD (+Y), -angle lifts lever.x < 0 UPWARD (+Y)!
            rotSign = (leverLocal.x >= 0.0f) ? 1.0f : -1.0f;
        }
        else if (ps.kind == LitePartState::PART_TRUNK)
        {
            wantOpen = (m_panel_open_mask & 2u) != 0;
            const bool poppedByCrash = (m_lite.active && m_lite.dmgRear > 0.28f);
            if (wantOpen)
            {
                targetOpen = 0.82f;
                dynTorque = -fwdAccel * 0.07f;
            }
            else if (poppedByCrash)
            {
                crashPopped = true;
                targetOpen = Math::Clamp(0.03f + m_lite.dmgRear * 0.045f, 0.03f, 0.12f);
            }
            maxOpen = 1.05f;
            hingeAxis = right;
            rotSign = (leverLocal.x >= 0.0f) ? 1.0f : -1.0f;
        }
        else if (ps.kind == LitePartState::PART_DOOR_LEFT)
        {
            wantOpen = (m_panel_open_mask & 4u) != 0;
            if (wantOpen)
            {
                targetOpen = 0.96f;
                dynTorque = -fwdAccel * 0.09f - latAccel * 0.08f;
            }
            maxOpen = 1.15f;
            hingeAxis = up;
            // Auto-verify outward swing (-Z for left door): (0,1,0) x leverLocal has Z = -leverLocal.x
            const float swingZ = -leverLocal.x;
            rotSign = (swingZ < 0.0f) ? 1.0f : -1.0f;
        }
        else if (ps.kind == LitePartState::PART_DOOR_RIGHT)
        {
            wantOpen = (m_panel_open_mask & 8u) != 0;
            if (wantOpen)
            {
                targetOpen = 0.96f;
                dynTorque = -fwdAccel * 0.09f + latAccel * 0.08f;
            }
            maxOpen = 1.15f;
            hingeAxis = up;
            // Auto-verify outward swing (+Z for right door)
            const float swingZ = -leverLocal.x;
            rotSign = (swingZ > 0.0f) ? 1.0f : -1.0f;
        }
        else
        {
            continue;
        }

        if (targetOpen > 0.005f || ps.openAngle > 0.004f || std::fabs(ps.openAngVel) > 0.01f)
        {
            // Smooth gas-strut / hydraulic damping (critically damped — zero snappy jump when opening hoods/trunks/doors in Walk Mode!)
            const float stiffness = crashPopped ? 14.0f : (wantOpen ? 10.5f : 15.0f);
            const float damping = crashPopped ? 3.2f : (wantOpen ? 6.4f : 7.8f);
            const float acc = (targetOpen - ps.openAngle) * stiffness - ps.openAngVel * damping + dynTorque;
            ps.openAngVel += acc * dt;
            ps.openAngle += ps.openAngVel * dt;
            if (crashPopped && ps.openAngle < targetOpen)
            {
                ps.openAngle = targetOpen;
                ps.openAngVel = (ps.openAngVel < -0.35f) ? (-ps.openAngVel * 0.22f) : 0.0f;
            }
            else if (ps.openAngle < 0.0f)
            {
                ps.openAngle = 0.0f;
                ps.openAngVel = 0.0f;
            }
            else if (ps.openAngle > maxOpen)
            {
                ps.openAngle = maxOpen;
                ps.openAngVel *= -0.15f;
            }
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
            const Matrix3 Rh = LiteQuatToMat(qHinge);
            const Vector3 newOrigin = pivotWorld + Rh * (fb.GetFrameOrigin() - pivotWorld);
            const Matrix3& fbB = fb.GetFrameBasis();
            Matrix3 newBasis;
            newBasis.SetColumn(0, Rh * fbB.GetColumn(0));
            newBasis.SetColumn(1, Rh * fbB.GetColumn(1));
            newBasis.SetColumn(2, Rh * fbB.GetColumn(2));
            fb.SetFrameTransform(newOrigin, newBasis);
        }
    }

    // Advance LITE-mode commands2 doors/hatches spring-damper animation
    if (m_lite.active)
    {
        bool anyDoorMoved = false;
        for (auto& cd : m_lite.cmdDoors)
        {
            const float target = cd.targetAngle();
            if (target != cd.openAngle || cd.openAngVel != 0.f)
            {
                const float stiffness = cd.isOpen ? 24.0f : 34.0f;
                const float damping = cd.isOpen ? 5.2f : 7.2f;
                const float acc = (target - cd.openAngle) * stiffness - cd.openAngVel * damping;
                cd.openAngVel += acc * dt;
                cd.openAngle += cd.openAngVel * dt;
                if (cd.openAngle < 0.0f) { cd.openAngle = 0.0f; cd.openAngVel = 0.0f; cd.needsCloseReskin = true; }
                else if (cd.openAngle > cd.maxAngle()) { cd.openAngle = cd.maxAngle(); cd.openAngVel = 0.f; }
                if (!cd.isOpen && cd.openAngle < 0.012f && std::fabs(cd.openAngVel) < 0.25f)
                {
                    cd.openAngle = 0.0f;
                    cd.openAngVel = 0.0f;
                    cd.needsCloseReskin = true;
                }
                WriteDoorActuator(cd);
                anyDoorMoved = true;
            }
        }
        if (anyDoorMoved)
            SyncNodesFromLite();
    }
}

std::vector<Actor::InteractivePartInfo> Actor::GetInteractiveParts() const
{
    std::vector<InteractivePartInfo> out;
    if (ar_num_nodes <= 0 || !ar_nodes)
        return out;

    // Ensure part table exists even in FULL mode!
    if (!m_lite.partsBuilt && !ar_flexbodies.empty())
        const_cast<Actor*>(this)->BuildLitePartTable();

    Vector3 chassisPos, fwd, up, right;
    if (m_lite.active)
    {
        chassisPos = m_lite.pos;
        const Matrix3 R = LiteQuatToMat(m_lite.rot);
        fwd = R.GetColumn(0); up = R.GetColumn(1); right = R.GetColumn(2);
    }
    else
    {
        chassisPos = GetOrbitCenter();
        fwd = GetDirection();
        if (fwd.squaredLength() < 1e-4f) fwd = Vector3(-1.0f, 0.0f, 0.0f);
        else fwd.normalise();
        up = GetUp();
        if (up.squaredLength() < 1e-4f) up = Vector3::UNIT_Y;
        else up.normalise();
        right = fwd.crossProduct(up);
        if (right.squaredLength() < 1e-4f) right = Vector3::UNIT_Z;
        else right.normalise();
        up = right.crossProduct(fwd).normalisedCopy();
    }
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
        std::string lowDesc = LiteToLower(cp.description);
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
            for (size_t i = 0; i < ar_flexbodies.size() && i < m_lite.parts.size(); ++i)
            {
                const auto kind = m_lite.parts[i].kind;
                if (kind != LitePartState::PART_DOOR_LEFT && kind != LitePartState::PART_DOOR_RIGHT) continue;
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
            cmdCoveredKind[static_cast<int>(LitePartState::PART_HOOD)] = true;
        if (lowDesc.find("trunk") != std::string::npos || lowDesc.find("boot") != std::string::npos ||
            lowDesc.find("tail") != std::string::npos || lowDesc.find("gate") != std::string::npos ||
            lowDesc.find("hatch") != std::string::npos || lowDesc.find("bed") != std::string::npos ||
            lowDesc.find("ramp") != std::string::npos ||
            (lowDesc.find("rear") != std::string::npos && lowDesc.find("door") == std::string::npos))
            cmdCoveredKind[static_cast<int>(LitePartState::PART_TRUNK)] = true;
        if (lowDesc.find("door") != std::string::npos)
        {
            const bool isLeftName = (lowDesc.find("left") != std::string::npos || lowDesc.find("driver") != std::string::npos || lowDesc.find("_l") != std::string::npos || lowDesc.find("fl") != std::string::npos || lowDesc.find("rl") != std::string::npos);
            const bool isRightName = (lowDesc.find("right") != std::string::npos || lowDesc.find("pass") != std::string::npos || lowDesc.find("_r") != std::string::npos || lowDesc.find("fr") != std::string::npos || lowDesc.find("rr") != std::string::npos);
            if (isLeftName && !isRightName)
                cmdCoveredKind[static_cast<int>(LitePartState::PART_DOOR_LEFT)] = true;
            else if (isRightName && !isLeftName)
                cmdCoveredKind[static_cast<int>(LitePartState::PART_DOOR_RIGHT)] = true;
            else if (sideDot < -0.10f)
                cmdCoveredKind[static_cast<int>(LitePartState::PART_DOOR_LEFT)] = true;
            else if (sideDot > 0.10f)
                cmdCoveredKind[static_cast<int>(LitePartState::PART_DOOR_RIGHT)] = true;
            else
            {
                cmdCoveredKind[static_cast<int>(LitePartState::PART_DOOR_LEFT)] = true;
                cmdCoveredKind[static_cast<int>(LitePartState::PART_DOOR_RIGHT)] = true;
            }
        }
        else if (fwdDot > 0.65f && std::fabs(sideDot) < 0.45f)
            cmdCoveredKind[static_cast<int>(LitePartState::PART_HOOD)] = true;
        else if (fwdDot < -0.65f && std::fabs(sideDot) < 0.45f)
            cmdCoveredKind[static_cast<int>(LitePartState::PART_TRUNK)] = true;

        InteractivePartInfo info;
        info.id = "cmd_" + std::to_string(ci);
        info.label = cp.description.empty() ? ("Door " + std::to_string(ci + 1)) : cp.description;
        info.worldPos = handlePos;
        info.isOpen = (cmdProgress > 0.35f);
        if (m_lite.active)
        {
            for (const auto& cd : m_lite.cmdDoors)
            {
                if (cd.cmdPairIdx == static_cast<int>(ci))
                {
                    info.isOpen = cd.isOpen;
                    const Vector3 axis = cd.isHoodOrTrunk ? Vector3::UNIT_Z : Vector3::UNIT_Y;
                    const Quaternion swing(Radian(cd.rotSign * cd.openAngle), axis);
                    info.worldPos = chassisPos + R * (cd.hingeLocal + swing * (cd.handleLocal - cd.hingeLocal));
                    break;
                }
            }
        }
        info.isCommand = true;
        info.cmdShortKey = cp.shortKey;
        info.cmdLongKey = cp.longKey;
        cmdHandlePositions.push_back(info.worldPos);
        out.push_back(info);
    }

    // 2. Universal Hinged Panels fallback (ONLY for hoods/trunks/doors NOT already driven by real commands2!)
    bool addedKind[7] = {};
    for (size_t i = 0; i < m_lite.parts.size(); ++i)
    {
        const auto& ps = m_lite.parts[i];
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
        if (ps.kind == LitePartState::PART_HOOD)
        {
            info.id = "panel_hood";
            info.label = "Hood";
            info.isOpen = (m_panel_open_mask & 1u) != 0;
        }
        else if (ps.kind == LitePartState::PART_TRUNK)
        {
            info.id = "panel_trunk";
            info.label = "Trunk";
            info.isOpen = (m_panel_open_mask & 2u) != 0;
        }
        else if (ps.kind == LitePartState::PART_DOOR_LEFT)
        {
            info.id = "panel_door_l";
            info.label = "Left Door";
            info.isOpen = (m_panel_open_mask & 4u) != 0;
        }
        else if (ps.kind == LitePartState::PART_DOOR_RIGHT)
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

const Actor::LiteCmdDoor* Actor::FindLiteDoor(const CommandPairInfo& cp) const
{
    if (m_lite.active && m_lite.partsBuilt)
        for (const auto& door : m_lite.cmdDoors)
            if (door.cmdPairIdx >= 0 && door.cmdPairIdx < static_cast<int>(ar_command_pairs.size()) &&
                &ar_command_pairs[door.cmdPairIdx] == &cp)
                return &door;
    return nullptr;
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
    for (const auto& part : m_lite.parts)
    {
        if (part.detached)
        {
            if (part.worldVel.squaredLength() > .001f || part.worldAngVel.squaredLength() > .001f) return true;
        }
        else if (std::abs(part.openAngVel) > .01f) return true;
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
    LitePartState::Kind targetKind = LitePartState::PART_BODY;
    if (partId == "panel_hood")        { bit = 1u; targetKind = LitePartState::PART_HOOD; }
    else if (partId == "panel_trunk")  { bit = 2u; targetKind = LitePartState::PART_TRUNK; }
    else if (partId == "panel_door_l") { bit = 4u; targetKind = LitePartState::PART_DOOR_LEFT; }
    else if (partId == "panel_door_r") { bit = 8u; targetKind = LitePartState::PART_DOOR_RIGHT; }
    else return false;

    if (!m_lite.partsBuilt && !ar_flexbodies.empty())
        BuildLitePartTable();

    WakeParked();
    m_panel_open_mask ^= bit;
    const bool nowOpen = (m_panel_open_mask & bit) != 0;
    for (auto& ps : m_lite.parts)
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
    if (!m_lite.partsBuilt && !ar_flexbodies.empty())
        BuildLitePartTable();
    for (auto& ps : m_lite.parts)
    {
        if (ps.detached) continue;
        uint8_t bit = 0;
        if (ps.kind == LitePartState::PART_HOOD) bit = 1u;
        else if (ps.kind == LitePartState::PART_TRUNK) bit = 2u;
        else if (ps.kind == LitePartState::PART_DOOR_LEFT) bit = 4u;
        else if (ps.kind == LitePartState::PART_DOOR_RIGHT) bit = 8u;
        if (bit != 0 && (diff & bit) != 0)
            ps.openAngVel = ((mask & bit) != 0) ? 3.0f : -3.5f;
    }
}
