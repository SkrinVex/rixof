/*
    This source file is part of Rigs of Rods
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2024 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

// Actor: LITE rigid-body physics path for low-end devices.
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
// LITE 120 Hz Rigid-Body + Raycast Wheel + Drift + Zero-Bounce + Minimal Damage
// ============================================================================

void Actor::ResetLiteDamage()
{
    m_lite.dmgFront = 0.0f;
    m_lite.dmgRear = 0.0f;
    m_lite.dmgLeft = 0.0f;
    m_lite.dmgRight = 0.0f;
    m_lite.dmgRoof = 0.0f;
    m_lite.dmgEngine = 0.0f;
    m_lite.hitCooldown = 0.0f;
    m_lite.pendingDents.clear();
    for (auto& pt : m_lite.parts)
    {
        pt.openAngle = 0.0f;
        pt.openAngVel = 0.0f;
        pt.sagAngle = 0.0f;
        pt.detached = false;
        pt.worldVel = Vector3::ZERO;
        pt.worldAngVel = Vector3::ZERO;
    }
    for (auto& cd : m_lite.cmdDoors)
    {
        cd.isOpen = false;
        cd.openAngle = 0.0f;
        cd.openAngVel = 0.0f;
        cd.needsCloseReskin = true;
    }
}

void Actor::BuildLitePhysics()
{
    m_lite.built = true;
    m_lite.active = false;
    m_lite.dirty = true;
    m_lite.partsBuilt = false;
    m_lite.wheels.clear();
    m_lite.hullPointsLocal.clear();
    m_lite.nodeLocalRest.clear();
    m_lite.nodeIsWheel.clear();

    if (ar_num_nodes < 4 || !ar_nodes || ar_initial_node_positions.size() < static_cast<size_t>(ar_num_nodes))
        return;

    // 1. Canonical rest axes from undeformed spawn pose (matches GetDirection() / GetUp())
    Vector3 fwd(-1.0f, 0.0f, 0.0f);
    if (ar_main_camera_node_pos >= 0 && ar_main_camera_node_pos < ar_num_nodes &&
        ar_main_camera_node_dir >= 0 && ar_main_camera_node_dir < ar_num_nodes)
    {
        Vector3 d = ar_main_camera_dir_corr *
            (ar_initial_node_positions[ar_main_camera_node_pos] - ar_initial_node_positions[ar_main_camera_node_dir]);
        d.y = 0.0f;
        if (d.squaredLength() > 1e-4f)
            fwd = d.normalisedCopy();
    }
    Vector3 up = Vector3::UNIT_Y;
    Vector3 right = fwd.crossProduct(up);
    if (right.squaredLength() < 1e-4f) right = Vector3::UNIT_Z;
    else right.normalise();
    up = right.crossProduct(fwd).normalisedCopy();

    m_lite.initFwd = fwd;
    m_lite.initUp = up;
    m_lite.initRight = right;

    // 2. Total mass & center of mass in undeformed spawn space
    double totalM = 0.0;
    double cx = 0.0, cy = 0.0, cz = 0.0;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        // Exclude cockpit cinecam nodes (20 kg off-center driver camera) so they never shift Lite CoM sideways.
        if (ar_nodes[i].nd_cinecam_node)
            continue;
        const double m = std::max(0.5, static_cast<double>(ar_nodes[i].mass));
        const Vector3& p = ar_initial_node_positions[i];
        totalM += m;
        cx += m * p.x;
        cy += m * p.y;
        cz += m * p.z;
    }
    m_lite.mass = static_cast<float>(std::clamp(totalM, 250.0, 90000.0));
    m_lite.invMass = 1.0f / m_lite.mass;
    m_lite.initCm = (totalM > 1.0)
        ? Vector3(static_cast<float>(cx / totalM), static_cast<float>(cy / totalM), static_cast<float>(cz / totalM))
        : Vector3::ZERO;

    // 3. Mark wheel nodes & cache every node's rest position in chassis local (X=fwd, Y=up, Z=right)
    m_lite.nodeIsWheel.assign(ar_num_nodes, 0);
    for (int wi = 0; wi < ar_num_wheels; ++wi)
    {
        const auto& wh = ar_wheels[wi];
        if (wh.wh_axis_node_0) m_lite.nodeIsWheel[wh.wh_axis_node_0->pos] = 1;
        if (wh.wh_axis_node_1) m_lite.nodeIsWheel[wh.wh_axis_node_1->pos] = 1;
        for (int j = 0; j < wh.wh_num_nodes; ++j)
            if (wh.wh_nodes[j]) m_lite.nodeIsWheel[wh.wh_nodes[j]->pos] = 1;
        for (int j = 0; j < wh.wh_num_rim_nodes; ++j)
            if (wh.wh_rim_nodes[j]) m_lite.nodeIsWheel[wh.wh_rim_nodes[j]->pos] = 1;
    }

    m_lite.nodeLocalRest.resize(ar_num_nodes);
    Vector3 bmin(1e9f, 1e9f, 1e9f), bmax(-1e9f, -1e9f, -1e9f);
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        const Vector3 rel = ar_initial_node_positions[i] - m_lite.initCm;
        const Vector3 loc(rel.dotProduct(fwd), rel.dotProduct(up), rel.dotProduct(right));
        m_lite.nodeLocalRest[i] = loc;
        // No-ground-contact ('c') nodes never touch the ground in FULL physics either (e.g. the F-250's 50 kg ballast
        // nodes 1.4 m below the frame), so they must not define the chassis hull / ride height.
        if (!m_lite.nodeIsWheel[i] && !ar_nodes[i].nd_tyre_node && !ar_nodes[i].nd_cinecam_node && !ar_nodes[i].nd_no_ground_contact)
        {
            if (loc.x < bmin.x) bmin.x = loc.x;
            if (loc.x > bmax.x) bmax.x = loc.x;
            if (loc.y < bmin.y) bmin.y = loc.y;
            if (loc.y > bmax.y) bmax.y = loc.y;
            if (loc.z < bmin.z) bmin.z = loc.z;
            if (loc.z > bmax.z) bmax.z = loc.z;
        }
    }
    if (bmin.x > bmax.x)
    {
        bmin = Vector3(-1.8f, -0.4f, -0.8f);
        bmax = Vector3(1.8f, 0.8f, 0.8f);
    }
    m_lite.chassisMin = bmin;
    m_lite.chassisMax = bmax;

    // 4. Clean box-based diagonal inertia tensor in (fwd, up, right) space (stable & crisp roll/pitch/yaw)
    const float len = std::max(1.2f, bmax.x - bmin.x);
    const float hgt = std::max(0.7f, bmax.y - bmin.y);
    const float wid = std::max(m_bike.on ? 0.35f : 0.9f, bmax.z - bmin.z);
    // Roll (around X=fwd), Yaw (around Y=up), Pitch (around Z=right)
    const float Iroll  = std::max(m_bike.on ? 90.0f : 120.0f, m_lite.mass * (hgt * hgt + wid * wid) / 10.0f);
    const float Iyaw   = std::max(m_bike.on ? 110.0f : 220.0f, m_lite.mass * (len * len + wid * wid) / 10.5f);
    const float Ipitch = std::max(m_bike.on ? 110.0f : 220.0f, m_lite.mass * (len * len + hgt * hgt) / 10.5f);
    m_lite.inertiaLocal = Vector3(Iroll, Iyaw, Ipitch);
    m_lite.invInertiaLocal = Vector3(1.0f / Iroll, 1.0f / Iyaw, 1.0f / Ipitch);

    // 5. Build 14 chassis perimeter collision hull points (kept safely above wheel resting bottom so flat ground never snags)
    float lowestWheelHubY = bmin.y;
    float lowestWheelBottomY = 1e9f;
    for (int wi = 0; wi < ar_num_wheels; ++wi)
    {
        const auto& wh = ar_wheels[wi];
        if (!wh.wh_axis_node_0 || !wh.wh_axis_node_1) continue;
        const Vector3 hub = 0.5f * (m_lite.nodeLocalRest[wh.wh_axis_node_0->pos] + m_lite.nodeLocalRest[wh.wh_axis_node_1->pos]);
        if (hub.y < lowestWheelHubY) lowestWheelHubY = hub.y;
        const float r = (wh.wh_radius > 0.08f) ? wh.wh_radius : 0.34f;
        lowestWheelBottomY = std::min(lowestWheelBottomY, hub.y - r);
    }
    if (ar_num_wheels == 0)
    {
        // Wheelless cargo / static load: build exact full-height OBB probes (corners + edge/face midpoints, zero inset!)
        const float xM = 0.5f * (bmin.x + bmax.x);
        const float yM = 0.5f * (bmin.y + bmax.y);
        const float zM = 0.5f * (bmin.z + bmax.z);
        m_lite.hullPointsLocal = {
            Vector3(bmin.x, bmin.y, bmin.z), Vector3(bmax.x, bmin.y, bmin.z),
            Vector3(bmin.x, bmin.y, bmax.z), Vector3(bmax.x, bmin.y, bmax.z),
            Vector3(xM, bmin.y, bmin.z), Vector3(xM, bmin.y, bmax.z),
            Vector3(bmin.x, bmin.y, zM), Vector3(bmax.x, bmin.y, zM), Vector3(xM, bmin.y, zM),
            Vector3(bmin.x, bmax.y, bmin.z), Vector3(bmax.x, bmax.y, bmin.z),
            Vector3(bmin.x, bmax.y, bmax.z), Vector3(bmax.x, bmax.y, bmax.z),
            Vector3(xM, bmax.y, bmin.z), Vector3(xM, bmax.y, bmax.z),
            Vector3(bmin.x, bmax.y, zM), Vector3(bmax.x, bmax.y, zM), Vector3(xM, bmax.y, zM),
            Vector3(bmin.x, yM, bmin.z), Vector3(bmax.x, yM, bmin.z),
            Vector3(bmin.x, yM, bmax.z), Vector3(bmax.x, yM, bmax.z),
            Vector3(xM, yM, bmin.z), Vector3(xM, yM, bmax.z),
            Vector3(bmin.x, yM, zM), Vector3(bmax.x, yM, zM),
        };
    }
    else
    {
    float hullBotY = std::max(bmin.y + 0.22f, lowestWheelHubY + 0.16f);
    // Never let the bumper/sill probes reach down to the tyre contact plane: the hull would carry the chassis and
    // the suspension rays would never reach the ground (no traction).
    if (lowestWheelBottomY < 1e8f)
        hullBotY = std::max(hullBotY, lowestWheelBottomY + 0.08f);
    const float hullMidY = 0.5f * (hullBotY + bmax.y);
    const float hullTopY = bmax.y - 0.04f;
    const float xFront = bmax.x - 0.06f;
    const float xRear  = bmin.x + 0.06f;
    const float xMid   = 0.5f * (xFront + xRear);
    const float zR     = bmax.z - 0.06f;
    const float zL     = bmin.z + 0.06f;
    const float zMid   = 0.5f * (zL + zR);
    const float roofShrinkX = len * 0.18f;
    const float roofShrinkZ = wid * 0.14f;

    const float zQ1 = zL + 0.25f * (zR - zL);
    const float zQ3 = zL + 0.75f * (zR - zL);
    const float xQ1 = xRear + 0.25f * (xFront - xRear);
    const float xQ3 = xRear + 0.75f * (xFront - xRear);

    // 32 dense overlapping perimeter collision probes (prevents thin lampposts/bollards from ever snagging between bumper points!)
    m_lite.hullPointsLocal = {
        // Front bumper bar: 5 lower + 3 mid (spacing ~0.35m < 2*0.21m sphere probe!)
        Vector3(xFront, hullBotY, zL), Vector3(xFront, hullBotY, zQ1), Vector3(xFront, hullBotY, zMid),
        Vector3(xFront, hullBotY, zQ3), Vector3(xFront, hullBotY, zR),
        Vector3(xFront, hullMidY, zL), Vector3(xFront, hullMidY, zMid), Vector3(xFront, hullMidY, zR),
        // Rear bumper bar: 5 lower + 3 mid
        Vector3(xRear, hullBotY, zL), Vector3(xRear, hullBotY, zQ1), Vector3(xRear, hullBotY, zMid),
        Vector3(xRear, hullBotY, zQ3), Vector3(xRear, hullBotY, zR),
        Vector3(xRear, hullMidY, zL), Vector3(xRear, hullMidY, zMid), Vector3(xRear, hullMidY, zR),
        // Left & right body sills: 3 lower + 3 mid per side (prevents side-swipe pole trapping)
        Vector3(xQ1, hullBotY, zL), Vector3(xMid, hullBotY, zL), Vector3(xQ3, hullBotY, zL),
        Vector3(xQ1, hullBotY, zR), Vector3(xMid, hullBotY, zR), Vector3(xQ3, hullBotY, zR),
        Vector3(xQ1, hullMidY, zL), Vector3(xMid, hullMidY, zL), Vector3(xQ3, hullMidY, zL),
        Vector3(xQ1, hullMidY, zR), Vector3(xMid, hullMidY, zR), Vector3(xQ3, hullMidY, zR),
        // 4 roof corners (for rollovers & overhead obstacles)
        Vector3(xFront - roofShrinkX, hullTopY, zL + roofShrinkZ),
        Vector3(xFront - roofShrinkX, hullTopY, zR - roofShrinkZ),
        Vector3(xRear  + roofShrinkX, hullTopY, zL + roofShrinkZ),
        Vector3(xRear  + roofShrinkX, hullTopY, zR - roofShrinkZ),
    };
    }

    // 6. Detect steered hubs from ar_hydros connectivity
    std::vector<uint8_t> nodeSteered(ar_num_nodes, 0);
    for (const auto& hb : ar_hydros)
    {
        if ((hb.hb_flags & (HYDRO_FLAG_DIR | HYDRO_FLAG_SPEED)) && static_cast<int>(hb.hb_beam_index) < ar_num_beams)
        {
            const auto& b = ar_beams[hb.hb_beam_index];
            if (b.p1) nodeSteered[b.p1->pos] = 1;
            if (b.p2) nodeSteered[b.p2->pos] = 1;
        }
    }

    float minWhX = 1e9f, maxWhX = -1e9f;
    for (int wi = 0; wi < ar_num_wheels; ++wi)
    {
        const auto& wh = ar_wheels[wi];
        if (!wh.wh_axis_node_0 || !wh.wh_axis_node_1) continue;
        const int n0 = wh.wh_axis_node_0->pos;
        const int n1 = wh.wh_axis_node_1->pos;
        const Vector3 p0 = m_lite.nodeLocalRest[n0];
        const Vector3 p1 = m_lite.nodeLocalRest[n1];
        const Vector3 hub = 0.5f * (p0 + p1);
        if (hub.x < minWhX) minWhX = hub.x;
        if (hub.x > maxWhX) maxWhX = hub.x;

        LiteWheelState lw;
        lw.wheelIdx = wi;
        lw.axisNode0 = n0;
        lw.axisNode1 = n1;
        lw.baseNodeIdx = wh.wh_base_node_idx;
        lw.numRays = wh.wh_num_nodes / 2;
        lw.restHubLocal = hub;
        Vector3 ax = p0 - p1;
        lw.halfWidth = std::max(0.08f, 0.5f * ax.length());
        lw.restAxisLocal = (ax.squaredLength() > 1e-6f) ? ax.normalisedCopy() : Vector3::UNIT_Z;
        lw.radius = (wh.wh_radius > 0.08f) ? wh.wh_radius : 0.34f;
        lw.isLeft = (hub.z < 0.0f);
        lw.isDriven = (wh.wh_propulsed != WheelPropulsion::NONE);

        bool steered = (nodeSteered[n0] != 0 || nodeSteered[n1] != 0 ||
                        (wh.wh_arm_node && nodeSteered[wh.wh_arm_node->pos] != 0));
        if (!steered)
        {
            // Check 1-hop non-tyre neighbors of hub for hydro steering links
            for (int bid : ar_node_to_beam_connections[n0])
            {
                const auto& b = ar_beams[bid];
                const int other = (b.p1->pos == n0) ? b.p2->pos : b.p1->pos;
                if (nodeSteered[other]) { steered = true; break; }
            }
        }
        lw.isSteered = steered;
        m_lite.wheels.push_back(lw);
    }

    const float midWhX = 0.5f * (minWhX + maxWhX);
    bool anySteered = false;
    bool anyDriven = false;
    for (auto& lw : m_lite.wheels)
    {
        lw.isFront = (lw.restHubLocal.x >= midWhX);
        if (lw.isSteered) anySteered = true;
        if (lw.isDriven) anyDriven = true;
    }
    if (!anySteered)
    {
        for (auto& lw : m_lite.wheels)
            if (lw.isFront) lw.isSteered = true;
    }
    if (!anyDriven && HasEngine())
    {
        for (auto& lw : m_lite.wheels)
            if (!lw.isFront) lw.isDriven = true;
    }

    // 6b. Level unloaded drooped wheel hubs to the vehicle's true flat-ground ride plane!
    // (In RoR .truck files like accord.truck, unloaded rear shocks sit at ~7cm droop below front hubs
    //  so without leveling them to the ride plane, LITE would hold the rear +7cm too high!)
    const int nW = static_cast<int>(m_lite.wheels.size());
    if (nW >= 2)
    {
        float minBotY = 1e9f, maxBotY = -1e9f;
        for (int i = 0; i < nW; ++i)
        {
            const float botY = m_lite.wheels[i].restHubLocal.y - m_lite.wheels[i].radius;
            if (botY < minBotY) minBotY = botY;
            if (botY > maxBotY) maxBotY = botY;
        }
        // Standard road vehicles (within 18cm axle-to-axle droop delta): align static ride bottoms to the level plane
        if (maxBotY - minBotY > 0.008f && maxBotY - minBotY < 0.18f)
        {
            for (int i = 0; i < nW; ++i)
                m_lite.wheels[i].restHubLocal.y = maxBotY + m_lite.wheels[i].radius;
        }
    }

    // 6c. Pair opposite wheels on each axle (for anti-roll bar) & solve EXACT 3-DOF static load equilibrium!
    // Satisfies sum(s_i)=1, sum(s_i * x_i)=0 (zero static pitch), sum(s_i * z_i)=0 (zero static roll)!
    std::vector<float> wheelLoadWeight(nW, (nW > 0) ? (1.0f / static_cast<float>(nW)) : 1.0f);
    if (nW >= 2)
    {
        float meanX = 0.0f, meanZ = 0.0f;
        for (int i = 0; i < nW; ++i)
        {
            meanX += m_lite.wheels[i].restHubLocal.x;
            meanZ += m_lite.wheels[i].restHubLocal.z;
        }
        meanX /= static_cast<float>(nW);
        meanZ /= static_cast<float>(nW);
        float sxx = 0.0f, szz = 0.0f;
        for (int i = 0; i < nW; ++i)
        {
            const float dx = m_lite.wheels[i].restHubLocal.x - meanX;
            const float dz = m_lite.wheels[i].restHubLocal.z - meanZ;
            sxx += dx * dx;
            szz += dz * dz;
        }
        float wSum = 0.0f;
        for (int i = 0; i < nW; ++i)
        {
            float s = 1.0f / static_cast<float>(nW);
            if (sxx > 1e-3f) s -= (meanX / sxx) * (m_lite.wheels[i].restHubLocal.x - meanX);
            if (szz > 1e-3f) s -= (meanZ / szz) * (m_lite.wheels[i].restHubLocal.z - meanZ);
            wheelLoadWeight[i] = Math::Clamp(s, 0.06f, 0.48f);
            wSum += wheelLoadWeight[i];
        }
        if (wSum > 1e-4f)
        {
            for (int i = 0; i < nW; ++i)
                wheelLoadWeight[i] /= wSum;
        }
    }

    for (int i = 0; i < nW; ++i)
    {
        float bestDx = 0.55f;
        for (int j = 0; j < nW; ++j)
        {
            if (i == j || m_lite.wheels[i].isLeft == m_lite.wheels[j].isLeft) continue;
            float dx = std::fabs(m_lite.wheels[i].restHubLocal.x - m_lite.wheels[j].restHubLocal.x);
            if (dx < bestDx)
            {
                bestDx = dx;
                m_lite.wheels[i].pairedWheelIdx = j;
            }
        }
    }

    // Authentic independent suspension setup matching FULL mode:
    // - Plush static sag (10.5cm road car / 11.5cm heavy truck), full 26.5cm travel for curbs & jumps
    // - Asymmetric bump (0.44) & rebound (0.78) damping just like RoR shocks2 -> smooth bump absorption, zero pogo bounce!
    const float compEq = (m_lite.mass > 4500.0f) ? 0.115f : 0.105f;
    for (int i = 0; i < nW; ++i)
    {
        auto& lw = m_lite.wheels[i];
        const float shareMass = m_lite.mass * wheelLoadWeight[i];
        lw.compEq = compEq;
        lw.suspRestLen = 0.28f;
        lw.suspTravel = compEq + 0.16f;
        lw.suspK = (shareMass * 9.81f) / compEq;
        const float critC = 2.0f * std::sqrt(lw.suspK * shareMass);
        lw.suspC = critC * 0.44f;        // plush bump compression
        lw.suspCRebound = critC * 0.78f; // controlled rebound
        lw.compression = compEq;
        lw.prevCompression = compEq;
    }
}

// The command beams belong to the vehicle. Use them as the persistent state
// when meshes are replaced, or a machine forces the world into full physics.
// Read before registering the new hinge, so progress comes from the beams.
void Actor::ReadDoorActuator(LiteCmdDoor& door)
{
    const auto& cp = ar_command_pairs[door.cmdPairIdx];
    const float progress = ComputeCommandPairProgress(cp);
    const int moving = GetCommandPairMovingDir(cp);
    door.openAngle = door.maxAngle() * progress;
    door.isOpen = moving ? moving > 0 : progress > .5f;
    door.openAngVel = 0.f;
    door.needsCloseReskin = !door.isOpen && progress > 0.f;
}

void Actor::WriteDoorActuator(const LiteCmdDoor& door)
{
    const auto& cp = ar_command_pairs[door.cmdPairIdx];
    const float progress = Math::Clamp(door.openAngle / door.maxAngle(), 0.f, 1.f);
    const bool moving = std::abs(door.targetAngle() - door.openAngle) > .004f;
    for (const auto& ref : cp.beamRefs)
    {
        if (ref.beamIdx < 0 || ref.beamIdx >= ar_num_beams) continue;
        auto& beam = ar_beams[ref.beamIdx];
        if (beam.bm_broken || beam.bm_disabled || beam.refL <= 0.f) continue;
        const bool reversed = ref.swapped != cp.contractFromRest;
        const float fraction = reversed ? 1.f - progress : progress;
        beam.L = beam.refL * (ref.shortBound + (ref.longBound - ref.shortBound) * fraction);
    }
    // Both keys reference the same command state. Resume in the requested
    // direction even if the driver changes vehicles halfway through a swing.
    const int openKey = cp.contractFromRest ? cp.shortKey : cp.longKey;
    for (auto& cb : ar_command_key[openKey].beams)
    {
        if (!cb.cmb_state) continue;
        auto& state = *cb.cmb_state;
        state.auto_moving_mode = moving ? ((door.isOpen != cb.cmb_is_contraction) ? 2 : -2) : 0;
        state.has_rest_err = false;
        state.snag_accum = state.swing_vel = 0.f;
    }
}

// A pair of upright hinge nodes with multiple links into the body
// defines the actual pivot. A bounding-box estimate moves the hinge
// itself on split rear doors, stretching the braces on reactivation.
void Actor::FitLiteDoorHinge(LiteCmdDoor& cd, const std::vector<uint8_t>& nodeMark, int seedNode, int anchorNode)
{
    const auto& cp = ar_command_pairs[cd.cmdPairIdx];
    const auto& rest = m_lite.nodeLocalRest;
    // Support beams do not count: the crash skin of a door leans on the body with them, it is not hinged there.
    std::vector<int> links(ar_num_nodes, 0);
    for (int i = 0; i < ar_num_beams; ++i)
    {
        const auto& b = ar_beams[i];
        if (!b.p1 || !b.p2 || b.bounded == SUPPORTBEAM) continue;
        const int p = b.p1->pos, q = b.p2->pos;
        if (p < 0 || q < 0 || p >= ar_num_nodes || q >= ar_num_nodes) continue;
        if (!nodeMark[q]) ++links[p];
        if (!nodeMark[p]) ++links[q];
    }
    int pivot = -1;
    for (int ni : cd.nodeIndices)
    {
        if (ni == seedNode || links[ni] < 2) continue;
        if (pivot < 0) { pivot = ni; continue; }
        const Vector3 axis = rest[ni] - rest[pivot];
        if (std::abs(axis.y) < .15f || axis.x * axis.x + axis.z * axis.z > .0001f) continue;
        const Vector3 origin = .5f * (rest[pivot] + rest[ni]);
        const auto& ref = cp.beamRefs.front();
        const bool contract = cp.contractFromRest != ref.swapped;
        const float target = ar_beams[ref.beamIdx].refL * (contract ? ref.shortBound : ref.longBound);
        const auto length = [&](float angle) {
            const Quaternion rotation(Radian(angle), Vector3::UNIT_Y);
            return (origin + rotation * (rest[seedNode] - origin)).distance(rest[anchorNode]);
        };
        const float sign = (length(.05f) > length(-.05f)) != contract ? 1.f : -1.f;
        float lo = 0.f, hi = 1.8f;
        if ((length(hi * sign) - target) * (contract ? -1.f : 1.f) < 0.f) return;
        for (int step = 0; step < 16; ++step)
        {
            const float mid = .5f * (lo + hi);
            if ((length(mid * sign) < target) != contract) lo = mid;
            else hi = mid;
        }
        if (hi > .1f)
        {
            cd.hingeLocal = origin;
            cd.rotSign = sign;
            cd.travel = hi;
            cd.handleLocal = cd.centerLocal;
        }
        return;
    }
}

void Actor::BuildLitePartTable()
{
    m_lite.partsBuilt = true;
    m_lite.parts.assign(ar_flexbodies.size(), LitePartState{});
    if (ar_flexbodies.empty())
        return;

    // Works identically for FULL 2000Hz, LITE 120Hz, AND NETWORKED_OK remote peers!
    Vector3 chassisPos = m_lite.active ? m_lite.pos : GetOrbitCenter();
    Vector3 curFwd, curUp, curRight;
    if (m_lite.active)
    {
        const Matrix3 Rcur = LiteQuatToMat(m_lite.rot);
        curFwd = Rcur.GetColumn(0);
        curUp = Rcur.GetColumn(1);
        curRight = Rcur.GetColumn(2);
    }
    else
    {
        curFwd = GetDirection();
        if (curFwd.squaredLength() < 1e-4f) curFwd = Vector3(-1.0f, 0.0f, 0.0f);
        else curFwd.normalise();
        curUp = GetUp();
        if (curUp.squaredLength() < 1e-4f) curUp = Vector3::UNIT_Y;
        else curUp.normalise();
        curRight = curFwd.crossProduct(curUp);
        if (curRight.squaredLength() < 1e-4f) curRight = Vector3::UNIT_Z;
        else curRight.normalise();
        curUp = curRight.crossProduct(curFwd).normalisedCopy();
    }

    // Track unified group bounds so sibling meshes (e.g. tailgate + tailgateglass, trunk + trunklens)
    // share the EXACT same hinge pivot and swing open/closed together as one solid assembly!
    bool hasGrp[7] = {};
    Vector3 grpMin[7], grpMax[7];
    for (int g = 0; g < 7; ++g)
    {
        grpMin[g] = Vector3(1e9f, 1e9f, 1e9f);
        grpMax[g] = Vector3(-1e9f, -1e9f, -1e9f);
    }

    for (size_t i = 0; i < ar_flexbodies.size(); ++i)
    {
        auto& fb = ar_flexbodies[i];
        fb.ComputeAdaptive(*this, 0.0f);

        auto& ps = m_lite.parts[i];
        Vector3 pmin, pmax;
        if (!fb.GetRestBoundsInBasis(chassisPos, curFwd, curUp, curRight, pmin, pmax))
            continue;

        ps.centerLocal = 0.5f * (pmin + pmax);
        ps.halfHeight = Math::Clamp(0.5f * (pmax.y - pmin.y), 0.10f, 0.42f);
        ps.halfRadius = Math::Clamp(0.5f * std::max(pmax.x - pmin.x, pmax.z - pmin.z), 0.22f, 0.72f);
        const std::string low = LiteToLower(fb.GetMeshName());

        // Count non-tyre vehicle nodes once to reject full-chassis meshes (e.g. intercarpet_trunk using chassis forset)
        int totalNonTyre = 0;
        for (int ni = 0; ni < ar_num_nodes; ++ni)
            if (!ar_nodes[ni].nd_tyre_node && !ar_nodes[ni].nd_rim_node && !ar_nodes[ni].nd_cinecam_node) totalNonTyre++;
        const bool isChassisSized = (totalNonTyre > 20 && static_cast<int>(fb.GetUsedNodes().size()) > (totalNonTyre * 45) / 100);
        const bool isInteriorFloor = (low.find("carpet") != std::string::npos || low.find("intercarpet") != std::string::npos || low.find("floor") != std::string::npos);

        const int zone = GetPartZone(fb.GetMeshName());
        if (zone >= 0)
            ps.kind = static_cast<LitePartState::Kind>(zone);
        else if (!isChassisSized && !isInteriorFloor)
        {
            if (low.find("hood") != std::string::npos || low.find("bonnet") != std::string::npos)
            {
                ps.kind = LitePartState::PART_HOOD;
            }
            else if (low.find("trunk") != std::string::npos || low.find("tailgate") != std::string::npos ||
                     low.find("boot") != std::string::npos || low.find("hatch") != std::string::npos)
            {
                ps.kind = LitePartState::PART_TRUNK;
            }
            else if (low.find("fbump") != std::string::npos || low.find("frontbump") != std::string::npos ||
                     low.find("f_bump") != std::string::npos || low.find("bumperf") != std::string::npos ||
                     (low.find("bump") != std::string::npos && ps.centerLocal.x > 0.35f))
            {
                ps.kind = LitePartState::PART_FRONT_BUMPER;
            }
            else if (low.find("rbump") != std::string::npos || low.find("rearbump") != std::string::npos ||
                     low.find("r_bump") != std::string::npos || low.find("bumperr") != std::string::npos ||
                     (low.find("bump") != std::string::npos && ps.centerLocal.x < -0.35f))
            {
                ps.kind = LitePartState::PART_REAR_BUMPER;
            }
            else if (low.find("door") != std::string::npos)
            {
                // Only swing single-sided door meshes; combined L+R door meshes use commands2 so they never clip!
                if (!(pmin.z < -0.35f && pmax.z > 0.35f))
                    ps.kind = (ps.centerLocal.z < 0.0f) ? LitePartState::PART_DOOR_LEFT : LitePartState::PART_DOOR_RIGHT;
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

    // Topology forset propagation pass: ANY companion sub-mesh sharing >= 60% of its used nodes with a hinged panel
    // (trunk-mounted taillights, reverse lenses, spoilers, badges, license plates, door glass, mirrors, hood vents)
    // automatically joins that panel so opening the trunk/door NEVER leaves lights or trim floating behind!
    {
        std::vector<std::vector<NodeNum_t>> grpNodes(7);
        int totalNonTyre = 0;
        for (int ni = 0; ni < ar_num_nodes; ++ni)
            if (!ar_nodes[ni].nd_tyre_node && !ar_nodes[ni].nd_rim_node && !ar_nodes[ni].nd_cinecam_node) totalNonTyre++;

        for (size_t i = 0; i < ar_flexbodies.size(); ++i)
        {
            const int k = static_cast<int>(m_lite.parts[i].kind);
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
            if (m_lite.parts[i].kind != LitePartState::PART_BODY || GetPartZone(ar_flexbodies[i].GetMeshName()) >= 0) continue;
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
                {
                    if (std::binary_search(grpNodes[k].begin(), grpNodes[k].end(), nid))
                        overlap++;
                }
                const float frac = static_cast<float>(overlap) / static_cast<float>(u.size());
                if (frac >= 0.60f && frac > bestFrac)
                {
                    bestFrac = frac;
                    bestK = k;
                }
            }
            if (bestK > 0)
            {
                m_lite.parts[i].kind = static_cast<LitePartState::Kind>(bestK);
                hasGrp[bestK] = true;
                const Vector3& cl = m_lite.parts[i].centerLocal;
                grpMin[bestK].x = std::min(grpMin[bestK].x, cl.x); grpMax[bestK].x = std::max(grpMax[bestK].x, cl.x);
                grpMin[bestK].y = std::min(grpMin[bestK].y, cl.y); grpMax[bestK].y = std::max(grpMax[bestK].y, cl.y);
                grpMin[bestK].z = std::min(grpMin[bestK].z, cl.z); grpMax[bestK].z = std::max(grpMax[bestK].z, cl.z);
            }
        }
    }

    for (auto& ps : m_lite.parts)
    {
        const int k = static_cast<int>(ps.kind);
        if (k <= 0 || k >= 7 || !hasGrp[k]) continue;
        const Vector3& mn = grpMin[k];
        const Vector3& mx = grpMax[k];
        const Vector3 mid = 0.5f * (mn + mx);
        if (ps.kind == LitePartState::PART_HOOD)
        {
            ps.hingeLocal  = Vector3(mn.x + 0.04f, mx.y, mid.z);
            ps.handleLocal = Vector3(mx.x - 0.04f, mid.y + 0.08f, mid.z);
        }
        else if (ps.kind == LitePartState::PART_TRUNK)
        {
            ps.hingeLocal  = Vector3(mx.x - 0.04f, mx.y, mid.z);
            ps.handleLocal = Vector3(mn.x + 0.04f, mid.y + 0.06f, mid.z);
        }
        else if (ps.kind == LitePartState::PART_FRONT_BUMPER)
        {
            ps.hingeLocal  = Vector3(mn.x, mx.y, mid.z);
            ps.handleLocal = Vector3(mx.x, mid.y, mid.z);
        }
        else if (ps.kind == LitePartState::PART_REAR_BUMPER)
        {
            ps.hingeLocal  = Vector3(mx.x, mx.y, mid.z);
            ps.handleLocal = Vector3(mn.x, mid.y, mid.z);
        }
        else if (ps.kind == LitePartState::PART_DOOR_LEFT)
        {
            ps.hingeLocal  = Vector3(mx.x - 0.05f, mid.y, mn.z);
            ps.handleLocal = Vector3(mn.x + 0.14f, mid.y + 0.06f, mn.z - 0.04f);
        }
        else if (ps.kind == LitePartState::PART_DOOR_RIGHT)
        {
            ps.hingeLocal  = Vector3(mx.x - 0.05f, mid.y, mx.z);
            ps.handleLocal = Vector3(mn.x + 0.14f, mid.y + 0.06f, mx.z + 0.04f);
        }
    }

    // Build LITE-mode interactive commands2 doors/hatches (e.g. Accord Left_Door / Right_Door)
    // so tapping the 3D walk handles smoothly swings commands2 doors open & closed in LITE mode too!
    m_lite.cmdDoors.clear();
    if (m_lite.built && static_cast<int>(m_lite.nodeLocalRest.size()) >= ar_num_nodes)
    {
        for (size_t ci = 0; ci < ar_command_pairs.size(); ++ci)
        {
            const auto& cp = ar_command_pairs[ci];
            if (cp.isRotator || cp.beamRefs.empty()) continue;
            const std::string lowDesc = LiteToLower(cp.description);
            const bool isDoor = (lowDesc.find("door") != std::string::npos);
            const bool isHoodOrTrunk =
                lowDesc.find("hood") != std::string::npos || lowDesc.find("trunk") != std::string::npos ||
                lowDesc.find("boot") != std::string::npos || lowDesc.find("tail") != std::string::npos ||
                lowDesc.find("hatch") != std::string::npos || lowDesc.find("cab") != std::string::npos ||
                lowDesc.find("ramp") != std::string::npos;
            if (!isDoor && !isHoodOrTrunk) continue;

            // Collect endpoint candidates from the command beams
            std::vector<int> candA, candB;
            for (const auto& br : cp.beamRefs)
            {
                if (br.beamIdx < 0 || br.beamIdx >= ar_num_beams) continue;
                const auto& b = ar_beams[br.beamIdx];
                if (b.p1 && b.p2)
                {
                    candA.push_back(b.p1->pos);
                    candB.push_back(b.p2->pos);
                }
            }
            if (candA.empty()) continue;

            // Identify which endpoint is the moving panel seed (referenced by a door/panel FlexBody, or more exterior)
            auto nodeInPanelFlex = [&](int nid, std::vector<int>& outFbs) -> bool {
                outFbs.clear();
                for (size_t fi = 0; fi < ar_flexbodies.size(); ++fi)
                {
                    const auto& fb = ar_flexbodies[fi];
                    const std::string fl = LiteToLower(fb.GetMeshName());
                    const bool fbLooksPanel =
                        fl.find("door") != std::string::npos || fl.find("hood") != std::string::npos ||
                        fl.find("trunk") != std::string::npos || fl.find("hatch") != std::string::npos ||
                        fl.find("tail") != std::string::npos || fl.find("mirror") != std::string::npos ||
                        fl.find("cab") != std::string::npos || fl.find("ramp") != std::string::npos;
                    const int zone = GetPartZone(fb.GetMeshName());
                    if (zone >= 0 ? zone == LitePartState::PART_BODY : !fbLooksPanel) continue;
                    for (const auto& loc : fb.GetLocators())
                    {
                        if (static_cast<int>(loc.ref) == nid || static_cast<int>(loc.nx) == nid || static_cast<int>(loc.ny) == nid)
                        {
                            outFbs.push_back(static_cast<int>(fi));
                            break;
                        }
                    }
                }
                return !outFbs.empty();
            };

            int seedNode = -1;
            int anchorNode = -1;
            std::vector<int> matchedFbs;
            for (size_t k = 0; k < candA.size(); ++k)
            {
                std::vector<int> fbsA, fbsB;
                const bool inA = nodeInPanelFlex(candA[k], fbsA);
                const bool inB = nodeInPanelFlex(candB[k], fbsB);
                if (inB && !inA) { seedNode = candB[k]; anchorNode = candA[k]; matchedFbs = fbsB; break; }
                if (inA && !inB) { seedNode = candA[k]; anchorNode = candB[k]; matchedFbs = fbsA; break; }
                if (inA && inB)
                {
                    const float zA = std::fabs(m_lite.nodeLocalRest[candA[k]].z);
                    const float zB = std::fabs(m_lite.nodeLocalRest[candB[k]].z);
                    if (zB >= zA) { seedNode = candB[k]; anchorNode = candA[k]; matchedFbs = fbsB; }
                    else          { seedNode = candA[k]; anchorNode = candB[k]; matchedFbs = fbsA; }
                    break;
                }
            }
            if (seedNode < 0 || matchedFbs.empty()) continue;

            const float seedZ = m_lite.nodeLocalRest[seedNode].z;
            const bool splitBySide = isDoor && (std::fabs(seedZ) > 0.15f);
            std::vector<uint8_t> nodeMark(ar_num_nodes, 0);
            LiteCmdDoor cd;
            cd.cmdPairIdx = static_cast<int>(ci);
            cd.flexBodyIndices = matchedFbs;
            cd.isHoodOrTrunk = isHoodOrTrunk;

            Vector3 dmin(1e9f, 1e9f, 1e9f), dmax(-1e9f, -1e9f, -1e9f);
            for (int fi : matchedFbs)
            {
                for (const auto& loc : ar_flexbodies[fi].GetLocators())
                {
                    const int nids[3] = { static_cast<int>(loc.ref), static_cast<int>(loc.nx), static_cast<int>(loc.ny) };
                    for (int ni : nids)
                    {
                        if (ni < 0 || ni >= ar_num_nodes || ni == anchorNode || nodeMark[ni] || m_lite.nodeIsWheel[ni])
                            continue;
                        const Vector3& lp = m_lite.nodeLocalRest[ni];
                        if (splitBySide && (lp.z * seedZ < -0.05f))
                            continue;
                        nodeMark[ni] = 1;
                        cd.nodeIndices.push_back(ni);
                        dmin.x = std::min(dmin.x, lp.x); dmax.x = std::max(dmax.x, lp.x);
                        dmin.y = std::min(dmin.y, lp.y); dmax.y = std::max(dmax.y, lp.y);
                        dmin.z = std::min(dmin.z, lp.z); dmax.z = std::max(dmax.z, lp.z);
                    }
                }
            }
            if (cd.nodeIndices.empty()) continue;

            // A node inside the door that no vertex of the mesh uses belongs to it too: left behind at its place in the
            // shut door, it would pull the open door to on the way back to full physics. All its beams end in the door.
            {
                std::vector<int> inside(ar_num_nodes, 0);
                for (int bi = 0; bi < ar_num_beams; ++bi)
                {
                    const auto& b = ar_beams[bi];
                    if (!b.p1 || !b.p2 || b.bounded == SUPPORTBEAM) continue;
                    const int p = b.p1->pos, q = b.p2->pos;
                    if (p < 0 || q < 0 || p >= ar_num_nodes || q >= ar_num_nodes) continue;
                    if (inside[p] >= 0) inside[p] = nodeMark[q] ? inside[p] + 1 : -1;
                    if (inside[q] >= 0) inside[q] = nodeMark[p] ? inside[q] + 1 : -1;
                }
                for (int ni = 0; ni < ar_num_nodes; ++ni)
                    if (inside[ni] >= 3 && !nodeMark[ni] && ni != anchorNode && !m_lite.nodeIsWheel[ni])
                    {
                        nodeMark[ni] = 1;
                        cd.nodeIndices.push_back(ni);
                    }
            }

            cd.centerLocal = 0.5f * (dmin + dmax);
            if (!isHoodOrTrunk)
            {
                const bool isLeftSide = (cd.centerLocal.z < 0.0f);
                const float outerZ = isLeftSide ? dmin.z : dmax.z;
                cd.hingeLocal  = Vector3(dmax.x - 0.04f, cd.centerLocal.y, outerZ);
                cd.handleLocal = Vector3(dmin.x + 0.16f, cd.centerLocal.y + 0.08f, outerZ + (isLeftSide ? -0.14f : 0.14f));
                const Vector3 lever = cd.centerLocal - cd.hingeLocal;
                const float swingZ = -lever.x; // (0,1,0) x lever has Z = -lever.x
                cd.rotSign = isLeftSide ? ((swingZ < 0.0f) ? 1.0f : -1.0f) : ((swingZ > 0.0f) ? 1.0f : -1.0f);
            }
            else
            {
                const bool isFrontPanel = (cd.centerLocal.x >= 0.0f);
                cd.hingeLocal  = Vector3(isFrontPanel ? (dmin.x + 0.04f) : (dmax.x - 0.04f), dmax.y, cd.centerLocal.z);
                cd.handleLocal = Vector3(isFrontPanel ? (dmax.x - 0.04f) : (dmin.x + 0.04f), cd.centerLocal.y + 0.10f, cd.centerLocal.z);
                const Vector3 lever = cd.centerLocal - cd.hingeLocal;
                cd.rotSign = (lever.x >= 0.0f) ? 1.0f : -1.0f;
            }
            cd.travel = isHoodOrTrunk ? .80f : .96f;
            if (isDoor && !isHoodOrTrunk && cp.beamRefs.size() == 1)
                FitLiteDoorHinge(cd, nodeMark, seedNode, anchorNode);
            ReadDoorActuator(cd);
            m_lite.cmdDoors.push_back(std::move(cd));
        }
    }
}

void Actor::CaptureLitePhysics()
{
    m_lite.dirty = false;
    m_lite.active = false;
    if (!m_lite.built || ar_num_nodes < 4 || !ar_nodes)
        return;

    double totalM = 0.0;
    double cx = 0.0, cy = 0.0, cz = 0.0;
    double vx = 0.0, vy = 0.0, vz = 0.0;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        const double m = std::max(0.5, static_cast<double>(ar_nodes[i].mass));
        const Vector3& p = ar_nodes[i].AbsPosition;
        const Vector3& v = ar_nodes[i].Velocity;
        totalM += m;
        cx += m * p.x; cy += m * p.y; cz += m * p.z;
        vx += m * v.x; vy += m * v.y; vz += m * v.z;
    }
    if (totalM < 10.0)
        return;

    m_lite.pos = Vector3(static_cast<float>(cx / totalM), static_cast<float>(cy / totalM), static_cast<float>(cz / totalM));
    m_lite.vel = Vector3(static_cast<float>(vx / totalM), static_cast<float>(vy / totalM), static_cast<float>(vz / totalM));

    Vector3 curFwd = GetDirection();
    if (curFwd.squaredLength() < 1e-4f) curFwd = m_lite.initFwd;
    else curFwd.normalise();
    Vector3 curUp = GetUp();
    if (curUp.squaredLength() < 1e-4f) curUp = Vector3::UNIT_Y;
    else curUp.normalise();
    Vector3 curRight = curFwd.crossProduct(curUp);
    if (curRight.squaredLength() < 1e-4f) curRight = Vector3::UNIT_Z;
    else curRight.normalise();
    curUp = curRight.crossProduct(curFwd).normalisedCopy();

    m_lite.rot = Quaternion(curFwd, curUp, curRight);
    m_lite.rot.normalise();
    m_lite.angVel = Vector3::ZERO;
    if (m_lite.partsBuilt)
        for (auto& door : m_lite.cmdDoors) ReadDoorActuator(door);
    m_lite.active = true;
    // The first rigid step must already know which nodes belong to open doors.
    if (!m_lite.partsBuilt && !ar_flexbodies.empty()) BuildLitePartTable();
}

void Actor::RecordLiteImpact(const Vector3& localPt, const Vector3& worldPt, const Vector3& worldNormal, float impactSpeed)
{
    if (impactSpeed < 3.4f)
        return;

    // 1. Authentic RoR crash sparks on metal/wall impact
    if (ar_spark_events.size() < 16)
    {
        Vector3 sparkVel = m_lite.vel * 0.45f + worldNormal * std::min(impactSpeed * 0.4f, 6.0f);
        float intensity = Math::Clamp((impactSpeed - 3.2f) * 0.085f, 0.18f, 1.0f);
        ar_spark_events.push_back({worldPt, sparkVel, intensity});
    }

    if (m_lite.hitCooldown > 0.0f)
        return;
    m_lite.hitCooldown = 0.09f;

    const float hit = Math::Clamp((impactSpeed - 3.6f) / 18.0f, 0.05f, 1.0f);
    const float spanF = std::max(0.5f, m_lite.chassisMax.x - m_lite.chassisMin.x);
    const float spanR = std::max(0.5f, m_lite.chassisMax.z - m_lite.chassisMin.z);
    const float spanU = std::max(0.4f, m_lite.chassisMax.y - m_lite.chassisMin.y);
    const float nf = (localPt.x - m_lite.chassisMin.x) / spanF; // 0=rear .. 1=front
    const float nr = (localPt.z - 0.5f * (m_lite.chassisMin.z + m_lite.chassisMax.z)) / (0.5f * spanR);
    const float nu = (localPt.y - m_lite.chassisMin.y) / spanU;

    const bool isFront = (nf > 0.64f);
    const bool isRear  = (nf < 0.34f);
    const bool isRoof  = (nu > 0.78f && !isFront && !isRear);

    if (isFront)
    {
        m_lite.dmgFront = std::min(1.0f, m_lite.dmgFront + hit * 0.72f);
        m_lite.dmgEngine = std::min(1.0f, m_lite.dmgEngine + hit * 0.48f);
    }
    else if (isRear)
    {
        m_lite.dmgRear = std::min(1.0f, m_lite.dmgRear + hit * 0.72f);
    }
    else if (isRoof)
    {
        m_lite.dmgRoof = std::min(1.0f, m_lite.dmgRoof + hit * 0.65f);
    }
    else if (nr < 0.0f)
    {
        m_lite.dmgLeft = std::min(1.0f, m_lite.dmgLeft + hit * 0.68f);
    }
    else
    {
        m_lite.dmgRight = std::min(1.0f, m_lite.dmgRight + hit * 0.68f);
    }

    // 2. Minimal physical part reactions (pop hood/trunk, sag or detach front/rear bumper!)
    const Matrix3 R = LiteQuatToMat(m_lite.rot);
    for (size_t pi = 0; pi < m_lite.parts.size(); ++pi)
    {
        auto& ps = m_lite.parts[pi];
        if (ps.kind == LitePartState::PART_HOOD && isFront && m_lite.dmgFront > 0.24f)
        {
            ps.openAngle = std::max(ps.openAngle, 0.08f);
            ps.openAngVel = std::min(ps.openAngVel + hit * 3.8f, 4.8f);
        }
        else if (ps.kind == LitePartState::PART_TRUNK && isRear && m_lite.dmgRear > 0.28f)
        {
            ps.openAngle = std::max(ps.openAngle, 0.08f);
            ps.openAngVel = std::min(ps.openAngVel + hit * 3.2f, 4.4f);
        }
        else if (ps.kind == LitePartState::PART_FRONT_BUMPER && isFront && !ps.detached)
        {
            ps.sagAngle = std::min(0.24f, m_lite.dmgFront * 0.34f);
            if (m_lite.dmgFront > 0.56f && pi < ar_flexbodies.size())
            {
                ps.detached = true;
                const auto& fb = ar_flexbodies[pi];
                const Matrix3& fbM = fb.GetFrameBasis();
                ps.worldRot = Quaternion(fbM.GetColumn(0), fbM.GetColumn(1), fbM.GetColumn(2));
                ps.worldRot.normalise();
                const Vector3 partCenterWorld = m_lite.pos + R * ps.centerLocal;
                const Vector3 originDiffWorld = fb.GetFrameOrigin() - partCenterWorld;
                // Store offset from geometric center -> FlexBody origin in part's local basis so collisions use TRUE bumper bounds!
                ps.frameOffsetFromCenter = Vector3(
                    fbM.GetColumn(0).dotProduct(originDiffWorld),
                    fbM.GetColumn(1).dotProduct(originDiffWorld),
                    fbM.GetColumn(2).dotProduct(originDiffWorld));
                ps.worldPos = partCenterWorld;
                Vector3 outDir = partCenterWorld - m_lite.pos;
                outDir.y = 0.0f;
                if (outDir.squaredLength() > 1e-4f) outDir.normalise();
                else outDir = R.GetColumn(0);
                ps.worldVel = m_lite.vel * 0.30f + outDir * 2.2f + worldNormal * std::min(impactSpeed * 0.22f, 2.8f) + Vector3(0.0f, 1.45f, 0.0f);
                ps.worldAngVel = Vector3(1.2f, 2.0f, -1.5f);
            }
        }
        else if (ps.kind == LitePartState::PART_REAR_BUMPER && isRear && !ps.detached)
        {
            ps.sagAngle = std::min(0.24f, m_lite.dmgRear * 0.34f);
            if (m_lite.dmgRear > 0.56f && pi < ar_flexbodies.size())
            {
                ps.detached = true;
                const auto& fb = ar_flexbodies[pi];
                const Matrix3& fbM = fb.GetFrameBasis();
                ps.worldRot = Quaternion(fbM.GetColumn(0), fbM.GetColumn(1), fbM.GetColumn(2));
                ps.worldRot.normalise();
                const Vector3 partCenterWorld = m_lite.pos + R * ps.centerLocal;
                const Vector3 originDiffWorld = fb.GetFrameOrigin() - partCenterWorld;
                ps.frameOffsetFromCenter = Vector3(
                    fbM.GetColumn(0).dotProduct(originDiffWorld),
                    fbM.GetColumn(1).dotProduct(originDiffWorld),
                    fbM.GetColumn(2).dotProduct(originDiffWorld));
                ps.worldPos = partCenterWorld;
                Vector3 outDir = partCenterWorld - m_lite.pos;
                outDir.y = 0.0f;
                if (outDir.squaredLength() > 1e-4f) outDir.normalise();
                else outDir = -R.GetColumn(0);
                ps.worldVel = m_lite.vel * 0.30f + outDir * 2.2f + worldNormal * std::min(impactSpeed * 0.22f, 2.8f) + Vector3(0.0f, 1.35f, 0.0f);
                ps.worldAngVel = Vector3(-1.1f, -1.8f, 1.4f);
            }
        }
        else if (ps.kind == LitePartState::PART_DOOR_LEFT && !isFront && !isRear && nr < -0.25f && m_lite.dmgLeft > 0.38f)
        {
            ps.openAngle = std::min(0.42f, ps.openAngle + hit * 0.25f);
        }
        else if (ps.kind == LitePartState::PART_DOOR_RIGHT && !isFront && !isRear && nr > 0.25f && m_lite.dmgRight > 0.38f)
        {
            ps.openAngle = std::min(0.42f, ps.openAngle + hit * 0.25f);
        }
    }

    // 3. Queue ONE bounded minimal body dent (applied ONCE on impact frame, zero per-frame CPU!)
    if (m_lite.pendingDents.size() < 4 && hit > 0.14f)
    {
        const Vector3 rx = R.GetColumn(0), ry = R.GetColumn(1), rz = R.GetColumn(2);
        Vector3 inwardLoc(rx.dotProduct(worldNormal), ry.dotProduct(worldNormal), rz.dotProduct(worldNormal));
        if (inwardLoc.squaredLength() < 1e-5f)
            inwardLoc = (-localPt).normalisedCopy();
        else
            inwardLoc.normalise();
        LitePendingDent dent;
        dent.hitLocal = localPt;
        dent.inwardLocal = inwardLoc;
        dent.radius = 0.68f;
        dent.maxDepth = Math::Clamp(hit * 0.055f, 0.014f, 0.065f);
        dent.intensity = Math::Clamp(hit * 0.85f, 0.18f, 0.90f);
        m_lite.pendingDents.push_back(dent);
    }
}

void Actor::StepLitePhysics(Collisions* collisions, float gravity, bool doUpdate, int num_steps, bool hasWater, float waterLine, float waterTime)
{
    const float dt = m_step_dt;
    if (m_lite.hitCooldown > 0.0f)
        m_lite.hitCooldown = std::max(0.0f, m_lite.hitCooldown - dt);

    UpdateSteering();

    // 2. Engine & transmission step (8x micro-substeps at ~960 Hz -> crisp clutch & torque at <0.001 ms!)
    if (ar_engine)
    {
        UpdateCruiseControl(doUpdate);
        ApplySpeedLimiter();
        const float engDt = dt * 0.125f;
        for (int es = 0; es < 8; ++es)
            ar_engine->UpdateEngine(engDt, (doUpdate && es == 7) ? 1 : 0);
    }

    const Matrix3 R = LiteQuatToMat(m_lite.rot);
    const Vector3 fwd = R.GetColumn(0);
    const Vector3 up = R.GetColumn(1);
    const Vector3 right = R.GetColumn(2);

    const float fwdSpeed = m_lite.vel.dotProduct(fwd);
    const float absFwdSpeed = std::fabs(fwdSpeed);

    // Realistic speed-sensitive steering angle (36 deg low speed -> 20 deg highway, zero artificial drift assist)
    const float maxSteerRad = Math::Clamp(0.62f / (1.0f + absFwdSpeed * 0.018f), 0.34f, 0.62f);
    float targetSteerRad = ar_hydro_dir_state * maxSteerRad * m_handling.steeringLock;
    float bikeAccel = 0.0f;
    if (m_bike.on)
    {
        const Vector3 level = fwd.crossProduct(Vector3::UNIT_Y).normalisedCopy();
        bool grounded = false;
        for (const auto& w : m_lite.wheels) grounded = grounded || w.grounded;
        m_bike.lean = std::atan2(-right.y, up.y);
        m_bike.leanRate = m_lite.angVel.dotProduct(fwd);
        m_bike.yawRate = -m_lite.angVel.y;
        const float slide = absFwdSpeed > 3.0f ? std::atan(m_lite.vel.dotProduct(level) / absFwdSpeed) : 0.0f;
        m_bike.lite = true;
        BikeRider(m_bike.lean, m_bike.leanRate, fwdSpeed, m_bike.yawRate, slide, grounded, bikeAccel);
        targetSteerRad = m_bike.steer * m_bike.steerMax;
    }

    Vector3 fTotal(0.0f, m_lite.mass * gravity, 0.0f);
    Vector3 tauTotal = Vector3::ZERO;

    int numDriven = 0;
    for (const auto& lw : m_lite.wheels)
        if (lw.isDriven) ++numDriven;
    float engineWheelTorque = (ar_engine && ar_engine->isRunning())
        ? ar_engine->getTorque() * m_tune_power_mul * (1.0f - 0.30f * m_lite.dmgEngine)
        : 0.0f;
    if (m_has_axles_section)
        engineWheelTorque *= 2.0f;
    const float perDrivenTorque = (numDriven > 0) ? (engineWheelTorque / static_cast<float>(numDriven)) : 0.0f;
    float brakeWeight = 0.f;
    for (const auto& w : m_lite.wheels)
        brakeWeight += w.isFront ? m_handling.brakeFront : 1.f - m_handling.brakeFront;
    const float totalFootBrakeForce = std::max(m_lite.mass * 10.5f, ar_brake_force * 1.4f);
    const float nWheelsF = std::max(1.0f, static_cast<float>(m_lite.wheels.size()));

    // 3. First pass: 3-point longitudinal tire footprint raycasts (smoothly climbs curbs & speed bumps!)
    for (auto& lw : m_lite.wheels)
    {
        lw.prevCompression = lw.compression;
        lw.steerAngle = lw.isSteered ? targetSteerRad : 0.0f;
        const Vector3 rayStartCenter = m_lite.pos + R * (lw.restHubLocal + Vector3(0.0f, lw.suspRestLen, 0.0f));
        const bool bikeVertRay = m_bike.on && up.y > 0.35f;
        const Vector3 rayDir = bikeVertRay ? (-Vector3::UNIT_Y) : (-up);
        const float distMax = lw.suspRestLen + lw.compEq / m_susp.tuning.spring[lw.isFront ? 0 : 1] + lw.radius + m_susp.tuning.height[lw.isFront ? 0 : 1];
        const float cs0 = std::cos(lw.steerAngle), sn0 = std::sin(lw.steerAngle);
        const Vector3 whFwd = fwd * cs0 + right * sn0;

        // Sample 3 points along tire contact patch: center, front lip (+0.34r), rear lip (-0.34r)
        // Outer lip rays are adjusted by chord height (r - sqrt(r^2 - dx^2) ≈ 0.06*r) so circular tire smoothly rolls up curbs!
        const float offsets[3] = { 0.0f, lw.radius * 0.34f, -lw.radius * 0.34f };
        const float chordLift[3] = { 0.0f, lw.radius * 0.06f, lw.radius * 0.06f };
        bool anyHit = false;
        float bestComp = -1.0f;
        Vector3 bestPos = Vector3::ZERO;
        Vector3 bestN = Vector3::UNIT_Y;
        ground_model_t* bestGm = nullptr;

        if (collisions)
        {
            for (int ri = 0; ri < 3; ++ri)
            {
                const float rMax = distMax - chordLift[ri];
                float hitDist = rMax;
                Vector3 hitN = Vector3::UNIT_Y;
                ground_model_t* hitGm = nullptr;
                const Vector3 rs = rayStartCenter + whFwd * offsets[ri];
                if (collisions->raycastDown(rs, rayDir, rMax, hitDist, hitN, hitGm))
                {
                    const float c = Math::Clamp(rMax - hitDist, 0.0f, lw.suspTravel);
                    if (!anyHit || c > bestComp)
                    {
                        anyHit = true;
                        bestComp = c;
                        bestPos = rs + rayDir * hitDist;
                        bestN = hitN;
                        bestGm = hitGm;
                    }
                }
            }
        }

        if (anyHit)
        {
            lw.grounded = true;
            lw.compression = bestComp;
            lw.contactPos = bestPos;
            lw.contactNormal = bestN;
            // Only the tyre contact is seasonal. Traffic road discovery needs the original surface.
            lw.contactGm = collisions->seasonal(bestGm);
            // Lite uses raycasts, bypassing the full solver's node contacts.
            // Stamp only grounded tyres, never a bridge above the snow.
            float ground, freshTop, top, floorY;
            if (collisions->snowAt(bestPos.x, bestPos.z, ground, freshTop, top, floorY)
                && bestPos.y <= top && bestPos.y >= ground - .1f)
                collisions->pressSnow(bestPos.x, bestPos.z, (bestPos.y - ground) / (freshTop - ground));
        }
        else
        {
            lw.grounded = false;
            lw.compression = std::max(0.0f, lw.compression - dt * 1.4f);
            lw.contactGm = nullptr;
        }
    }

    // 4. Second pass: independent suspension (asymmetric bump/rebound + sway bar) & Pacejka road tires
    float sumWheelSpeed = 0.0f;
    float sumDrivenOmega = 0.0f;
    int groundedDriven = 0;

    for (size_t wi = 0; wi < m_lite.wheels.size(); ++wi)
    {
        auto& lw = m_lite.wheels[wi];
        if (!lw.grounded)
        {
            // Free-spinning airborne wheel with realistic rotational inertia
            const float wheelI = std::max(0.9f, lw.radius * lw.radius * 18.0f);
            if (lw.isDriven && std::fabs(perDrivenTorque) > 1.0f)
                lw.omega += (perDrivenTorque / wheelI) * dt;
            else
                lw.omega *= std::max(0.0f, 1.0f - dt * 1.2f);
            if (ar_brake > 0.05f || (ar_parking_brake && !lw.isFront))
                lw.omega *= std::max(0.0f, 1.0f - dt * 16.0f);
            lw.omega = Math::Clamp(lw.omega, -220.0f, 220.0f);
            lw.spinAngle += lw.omega * dt;
            lw.slipMag = 0.0f;
            lw.avgSlip *= 0.94f;
            // Upstream RoR derives wheel speed from wheel rotation regardless of ground
            // contact, so airborne wheels still count (otherwise jumps report 0).
            sumWheelSpeed += lw.omega * lw.radius;
            continue;
        }

        const SuspensionTuning& setup = m_susp.tuning;
        const int axle = lw.isFront ? 0 : 1;
        const float effK = lw.suspK * setup.spring[axle];
        const float dampScale = std::sqrt(setup.spring[axle]);
        const float compVel = (lw.compression - lw.prevCompression) / dt;
        // Authentic RoR asymmetric shock damping: plush bump compression (0.44), controlled rebound (0.78)!
        const float effC = ((compVel >= 0.0f) ? lw.suspC * setup.bump[axle] : lw.suspCRebound * setup.rebound[axle]) * dampScale;
        float fSusp = effK * lw.compression + effC * compVel;
        // Progressive bump-stop near full compression (prevents bottoming out on hard landings & high curbs)
        if (lw.compression > lw.suspTravel * 0.82f)
            fSusp += effK * 2.8f * (lw.compression - lw.suspTravel * 0.82f);
        // Anti-roll bar across left/right axle pair (natural body roll in corners)
        if (lw.pairedWheelIdx >= 0 && lw.pairedWheelIdx < static_cast<int>(m_lite.wheels.size()))
        {
            const float diffComp = lw.compression - m_lite.wheels[lw.pairedWheelIdx].compression;
            fSusp += diffComp * (effK * 0.36f + lw.suspK * setup.antiroll[axle]);
        }
        fSusp = Math::Clamp(fSusp, 0.0f, m_lite.mass * 24.0f / nWheelsF);

        // Apply suspension force along surface normal at contact point
        const Vector3 rContact = lw.contactPos - m_lite.pos;
        const Vector3 fNormalVec = lw.contactNormal * fSusp;
        fTotal += fNormalVec;
        tauTotal += rContact.crossProduct(fNormalVec);

        // Wheel heading vectors projected onto contact plane
        const float cs = std::cos(lw.steerAngle);
        const float sn = std::sin(lw.steerAngle);
        Vector3 wFwd = fwd * cs + right * sn;
        wFwd -= lw.contactNormal * wFwd.dotProduct(lw.contactNormal);
        if (wFwd.squaredLength() > 1e-5f) wFwd.normalise();
        else wFwd = fwd;
        Vector3 wRight = wFwd.crossProduct(lw.contactNormal);
        if (wRight.squaredLength() > 1e-5f) wRight.normalise();
        else wRight = right;

        const Vector3 vContact = m_lite.vel + m_lite.angVel.crossProduct(rContact);
        const float vLong = vContact.dotProduct(wFwd);
        const float vLat  = vContact.dotProduct(wRight);

        // Surface friction multiplier from RoR ground model (asphalt vs desert sand/dirt/gravel!)
        float muSurf = 1.06f;
        if (lw.contactGm)
        {
            // Snow and ice have their own coefficients, below the dry-road floor.
            if (lw.contactGm->winter_class != 0) muSurf = lw.contactGm->ms;
            else if (lw.contactGm->fx_type == Collisions::FX_DUSTY) muSurf = 0.82f;
            else if (lw.contactGm->fx_type == Collisions::FX_CLUMPY) muSurf = 0.76f;
            else muSurf = Math::Clamp(lw.contactGm->ms * 0.98f, 0.72f, 1.18f);
            muSurf *= TyreSurfaceGrip(static_cast<uint8_t>(m_tyre_kind), lw.contactGm->winter_class);
        }

        const bool isHandbraked = !ar_handbrake_cable_snapped && ar_parking_brake && !lw.isFront;
        muSurf *= lw.isFront ? m_handling.frontGrip : m_handling.rearGrip;
        if (lw.wheelIdx >= 0 && lw.wheelIdx < ar_num_wheels)
            muSurf *= GetTyreTempGripFactor(lw.wheelIdx);
        const float muLong = muSurf * 1.18f * m_tune_grip_mul;
        // Normal planted road tire grip (crisp radial turn-in, planted rear; only slides on handbrake or loose dirt/sand!)
        const float muLat = muSurf * m_tune_grip_mul * (isHandbraked ? 0.58f : (lw.isFront ? 1.34f : 1.12f));

        // Longitudinal force: engine drive + braking + rolling resistance
        float fLong = 0.0f;
        if (lw.isDriven && !isHandbraked)
        {
            // Lite has no dynamic tyre slip solver. Under braking a wheel spinning more
            // slowly than the road must not propel the body from stored flywheel energy.
            // Retain engine drag and intentional throttle/brake overlap in either gear.
            float drive = perDrivenTorque / std::max(0.15f, lw.radius);
            if (ar_brake > 0.01f && (drive * vLong > 0.0f || std::fabs(vLong) < 0.5f))
                drive *= m_user_throttle;
            fLong += drive;
        }

        // Foot brake (dual-circuit hydraulic + disc warp/crack) / handbrake (mechanical cable, snapped if faulted)
        float brakeCap = 0.0f;
        const float discFactor = (lw.wheelIdx >= 0 && lw.wheelIdx < ar_num_wheels) ? GetWheelBrakeDiscFactor(lw.wheelIdx) : 1.0f;
        if (ar_brake > 0.01f)
        {
            const float weight = lw.isFront ? m_handling.brakeFront : 1.f - m_handling.brakeFront;
            brakeCap += totalFootBrakeForce * (weight / brakeWeight) * ar_brake * GetBrakeHydraulicFactor(lw.wheelIdx) * discFactor;
        }
        if (isHandbraked)
            brakeCap += ((m_lite.mass * 14.0f) / std::max(1.0f, nWheelsF * 0.5f)) * discFactor;

        // Rolling resistance + gentle engine drag when off-throttle
        fLong -= vLong * (m_lite.mass * 0.055f / nWheelsF);

        if (brakeCap > 0.0f)
        {
            if (lw.wheelIdx >= 0 && lw.wheelIdx < ar_num_wheels)
                brakeCap *= GetBrakeFadeFactor(lw.wheelIdx);
            const float stopForce = -(vLong * (m_lite.mass / nWheelsF)) / std::max(dt * 3.0f, 0.025f);
            const float appliedBrakeF = Math::Clamp(stopForce, -brakeCap, brakeCap);
            fLong += appliedBrakeF;
            if (lw.wheelIdx >= 0 && lw.wheelIdx < ar_num_wheels && std::fabs(vLong) > 0.35f)
                ar_wheels[lw.wheelIdx].wh_brake_power_acc += std::fabs(appliedBrakeF) * std::fabs(vLong) * dt;
        }

        // Authentic road Pacejka tire curve: crisp radial street-tire cornering (peaks ~11 deg slip angle, zero drift bias!)
        const float speedRef = std::max(std::fabs(vLong), 1.4f);
        const float slipAngle = std::atan2(vLat, speedRef);
        const float B = isHandbraked ? 3.8f : 8.2f;
        const float C = 1.35f;
        float fLat = -fSusp * muLat * std::sin(C * std::atan(B * slipAngle));
        // Low-speed lateral static hold so parked cars don't creep sideways on sloped dunes
        if (std::fabs(vLong) < 1.2f && std::fabs(vLat) < 1.0f)
        {
            const float holdLat = -(vLat * (m_lite.mass / nWheelsF)) / std::max(dt * 4.0f, 0.035f);
            const float latMax = fSusp * muLat;
            fLat = Math::Clamp(holdLat, -latMax, latMax);
        }

        // Combined friction ellipse: preserve steering authority under moderate throttle, allow wheelspin at full power
        const float maxLong = std::max(1.0f, fSusp * muLong);
        const float maxLat  = std::max(1.0f, fSusp * muLat);
        float nx = fLong / (maxLong * 1.15f);
        float ny = fLat / maxLat;
        const float nLen = std::sqrt(nx * nx + ny * ny);
        float wheelSpinExcess = 0.0f;
        if (nLen > 1.0f)
        {
            if (std::fabs(nx) > 1.12f)
                wheelSpinExcess = std::min((std::fabs(nx) - 1.12f) * 3.5f, 4.5f);
            const float invN = 1.0f / nLen;
            fLong *= invN;
            fLat *= invN;
        }

        if (lw.wheelIdx >= 0 && lw.wheelIdx < ar_num_wheels)
        {
            const float slipSpd = std::hypot(vLat, wheelSpinExcess * std::max(0.15f, lw.radius) + (isHandbraked ? std::fabs(vLong) : 0.0f));
            if (slipSpd > 0.70f)
            {
                const float rawSlip = slipSpd - 0.55f;
                const float effSlip = (rawSlip <= 6.0f) ? rawSlip : (6.0f + 4.5f * std::log1p((rawSlip - 6.0f) / 4.5f));
                ar_wheels[lw.wheelIdx].wh_tyre_slip_acc += effSlip * std::min(fSusp, 12000.0f) * dt;
            }
        }

        // Apply tire force at realistic anti-dive/anti-squat roll center height
        const Vector3 tireArm = rContact + up * (lw.radius * 0.46f);
        const Vector3 fTire = wFwd * fLong + wRight * fLat;
        fTotal += fTire;
        tauTotal += tireArm.crossProduct(fTire);

        // Realistic wheel angular inertia & spin-up animation (smooth spin-up on launch, lockup on heavy brake, crisp rolling!)
        const float effR = std::max(0.15f, lw.radius);
        const float rollOmega = vLong / effR;
        if (isHandbraked)
        {
            lw.omega += (0.0f - lw.omega) * std::min(1.0f, dt * 32.0f);
        }
        else if (ar_brake > 0.72f && std::fabs(vLong) > 2.5f)
        {
            // Heavy braking slows wheel slightly below rolling speed (realistic tire lock/skid!)
            const float lockTarget = rollOmega * Math::Clamp(1.0f - (ar_brake - 0.65f) * 1.4f, 0.15f, 1.0f);
            lw.omega += (lockTarget - lw.omega) * std::min(1.0f, dt * 22.0f);
        }
        else
        {
            float targetOmega = rollOmega;
            if (lw.isDriven && wheelSpinExcess > 0.05f)
                targetOmega += ((perDrivenTorque >= 0.0f) ? 1.0f : -1.0f) * (wheelSpinExcess * 1.25f) / effR;
            const float spinRate = (lw.isDriven && wheelSpinExcess > 0.05f) ? 16.0f : 32.0f;
            lw.omega += (targetOmega - lw.omega) * std::min(1.0f, dt * spinRate);
        }
        lw.spinAngle = std::fmod(lw.spinAngle + lw.omega * dt, 6283.1853f);

        const float longSlip = std::fabs(lw.omega * lw.radius - vLong);
        const float latSlip = (std::fabs(vLat) > 1.1f) ? std::fabs(vLat) : 0.0f;
        lw.slipMag = std::sqrt(longSlip * longSlip + latSlip * latSlip);
        lw.avgSlip = lw.avgSlip * 0.88f + lw.slipMag * 0.12f;

        if (lw.isDriven)
        {
            // A visual lockup is not shaft speed. Otherwise the artificial drop feeds
            // back into clutch torque and makes the car accelerate under braking.
            sumDrivenOmega += (ar_brake > 0.72f && !isHandbraked && std::fabs(vLong) > 2.5f)
                ? rollOmega : lw.omega;
            groundedDriven++;
        }
        sumWheelSpeed += lw.omega * lw.radius;
    }

    // Feed wheel speed back to RoR Engine & gauges
    ar_wheel_speed = (m_lite.wheels.empty()) ? fwdSpeed : (sumWheelSpeed / nWheelsF);
    ar_avg_wheel_speed = ar_avg_wheel_speed * 0.92f + ar_wheel_speed * 0.08f;
    if (ar_engine)
    {
        const float avgOmega = (groundedDriven > 0)
            ? (sumDrivenOmega / static_cast<float>(groundedDriven))
            : (m_lite.wheels.empty() ? 0.0f : (ar_wheel_speed / std::max(0.15f, m_lite.wheels[0].radius)));
        ar_engine->setWheelSpin(avgOmega * RAD_PER_SEC_TO_RPM);
    }

    // 5. Aerodynamic drag + subtle yaw/roll stabilization + water buoyancy
    const float spdSq = m_lite.vel.squaredLength();
    if (spdSq > 1e-4f)
    {
        const float spd = std::sqrt(spdSq);
        const float dragCoef = (m_lite.mass > 4500.0f) ? 1.65f : 0.42f;
        fTotal -= m_lite.vel * (dragCoef * spd);
    }
    if (hasWater && m_lite.pos.y < waterLine + 0.6f)
    {
        const float waveY = waterLine + 0.05f * std::sin(m_lite.pos.x * 0.16f + waterTime * 1.4f) * std::cos(m_lite.pos.z * 0.14f + waterTime * 1.1f);
        const float subm = Math::Clamp((waveY - (m_lite.pos.y - 0.55f)) * 0.9f, 0.0f, 1.0f);
        if (subm > 0.01f)
        {
            ar_in_water = true;
            ar_underwater_nodes = static_cast<int>(subm * ar_num_nodes);
            fTotal.y += m_lite.mass * (-gravity) * 0.92f * subm;
            fTotal -= m_lite.vel * (m_lite.mass * 1.8f * subm);
            tauTotal -= m_lite.angVel * (m_lite.mass * 2.2f * subm);
        }
        else
        {
            ar_in_water = false;
            ar_underwater_nodes = 0;
        }
    }
    else
    {
        ar_in_water = false;
        ar_underwater_nodes = 0;
    }

    // 6. Integrate 6-DOF linear & angular motion (semi-implicit Euler)
    m_lite.vel += fTotal * (m_lite.invMass * dt);
    const Vector3 dAngVel = LiteApplyInvInertiaWorld(R, m_lite.invInertiaLocal, tauTotal);
    m_lite.angVel += dAngVel * dt;
    if (m_bike.on) m_lite.angVel += fwd * (bikeAccel * dt);

    // Gentle roll/pitch damping; let tires damp yaw physically (no sluggish artificial yaw drag!)
    const float wFwd = m_lite.angVel.dotProduct(fwd);
    const float wUp  = m_lite.angVel.dotProduct(up);
    const float wRgt = m_lite.angVel.dotProduct(right);
    const float rpDamp = std::max(0.0f, 1.0f - dt * 1.35f);
    const float ywDamp = std::max(0.0f, 1.0f - dt * 0.25f);
    m_lite.angVel = fwd * (wFwd * rpDamp) + up * (wUp * ywDamp) + right * (wRgt * rpDamp);
    const float wSq = m_lite.angVel.squaredLength();
    if (wSq > 100.0f)
        m_lite.angVel *= 10.0f / std::sqrt(wSq);

    m_lite.pos += m_lite.vel * dt;
    const Quaternion wq(0.0f, m_lite.angVel.x, m_lite.angVel.y, m_lite.angVel.z);
    const Quaternion dq = wq * m_lite.rot;
    m_lite.rot.w += 0.5f * dt * dq.w;
    m_lite.rot.x += 0.5f * dt * dq.x;
    m_lite.rot.y += 0.5f * dt * dq.y;
    m_lite.rot.z += 0.5f * dt * dq.z;
    m_lite.rot.normalise();

    // 7. ZERO-BOUNCE Sequential-Impulse Chassis Hull Collisions + Anti-Pole-Snag Deflection (restitution = 0.0!)
    if (collisions)
    {
        const Matrix3 Rnew = LiteQuatToMat(m_lite.rot);
        // At speed one step is longer than a post is thick: look for walls and posts along the way as well
        const Vector3 travel = m_lite.vel * dt;
        const int slices = std::min(8, static_cast<int>(travel.length() / 0.12f) + 1);
        for (int s = 1, found = 0; s < slices && !found; ++s)
        {
            const Vector3 at = m_lite.pos - travel * (1.0f - static_cast<float>(s) / static_cast<float>(slices));
            for (const Vector3& lp : m_lite.hullPointsLocal)
            {
                Vector3 n;
                float pen = 0.0f;
                ground_model_t* gm = nullptr;
                if (collisions->queryPointCollision(at + Rnew * lp, 0.16f, n, pen, gm) &&
                    std::fabs(n.y) < 0.45f && travel.dotProduct(n) < 0.0f)
                {
                    m_lite.pos = at;
                    found = 1;
                    break;
                }
            }
        }
        Vector3 totalPosCorr = Vector3::ZERO;
        Vector3 maxHorizCorr = Vector3::ZERO;
        float maxHorizCorrSq = 0.0f;
        Vector3 impactNormalSum = Vector3::ZERO;
        int hitCount = 0;
        int impactCount = 0;
        for (const Vector3& lp : m_lite.hullPointsLocal)
        {
            const Vector3 rWorld = Rnew * lp;
            const Vector3 wp = m_lite.pos + rWorld;
            Vector3 normal;
            float pen = 0.0f;
            ground_model_t* gm = nullptr;
            if (!collisions->queryPointCollision(wp, 0.16f, normal, pen, gm))
                continue;

            hitCount++;
            const bool isHorizObstacle = (std::fabs(normal.y) < 0.45f);
            // Collect soft positional push-out (applied below — zero velocity injection!)
            const float pushMag = std::min(pen, isHorizObstacle ? 0.22f : 0.12f);
            const Vector3 pushVec = normal * pushMag;
            totalPosCorr += pushVec;
            if (isHorizObstacle && pushVec.squaredLength() > maxHorizCorrSq)
            {
                maxHorizCorrSq = pushVec.squaredLength();
                maxHorizCorr = pushVec;
            }

            const Vector3 vPt = m_lite.vel + m_lite.angVel.crossProduct(rWorld);
            const float vN = vPt.dotProduct(normal);
            if (vN < 0.0f)
            {
                impactCount++;
                impactNormalSum += normal;
                const float impactSpeed = -vN;
                const Vector3 rxn = rWorld.crossProduct(normal);
                const Vector3 invIrxn = LiteApplyInvInertiaWorld(Rnew, m_lite.invInertiaLocal, rxn);
                const float denom = m_lite.invMass + normal.dotProduct(invIrxn.crossProduct(rWorld));
                // Strictly inelastic e = 0.0 -> dead plastic crunch, ZERO rubber-ball bounce!
                const float jn = -vN / std::max(1e-6f, denom);
                const Vector3 impN = normal * jn;
                m_lite.vel += impN * m_lite.invMass;
                m_lite.angVel += invIrxn * jn;

                // Tangential wall-scrape Coulomb friction (lower on thin vertical poles so car glides off instead of snagging!)
                const float wallMu = isHorizObstacle ? 0.28f : 0.48f;
                const Vector3 vPtAfter = m_lite.vel + m_lite.angVel.crossProduct(rWorld);
                Vector3 vTan = vPtAfter - normal * vPtAfter.dotProduct(normal);
                const float vTanLen = vTan.length();
                if (vTanLen > 0.05f)
                {
                    const Vector3 tDir = vTan / vTanLen;
                    const Vector3 rxt = rWorld.crossProduct(tDir);
                    const Vector3 invIrxt = LiteApplyInvInertiaWorld(Rnew, m_lite.invInertiaLocal, rxt);
                    const float denomT = m_lite.invMass + tDir.dotProduct(invIrxt.crossProduct(rWorld));
                    const float jt = Math::Clamp(-vTanLen / std::max(1e-6f, denomT), -jn * wallMu, jn * wallMu);
                    const Vector3 impT = tDir * jt;
                    m_lite.vel += impT * m_lite.invMass;
                    m_lite.angVel += invIrxt * jt;
                }

                // Trigger sparks + minimal damage (hood pop, bumper detach, subtle bounded dent)
                RecordLiteImpact(lp, wp, normal, impactSpeed);
            }
            else if (vPt.squaredLength() > 28.0f && ar_spark_events.size() < 16 &&
                     (isHorizObstacle || !gm || (gm->fx_type == Collisions::FX_HARD && gm->winter_class == 0)))
            {
                // High-speed scraping sparks (hard surfaces or obstacle walls only)
                ar_spark_events.push_back({wp, vPt * 0.5f, 0.32f});
            }
        }
        if (impactCount > 1 && impactNormalSum.squaredLength() > 1e-4f)
        {
            // Prevent multi-probe sequential-impulse over-bounce when 5+ bumper probes hit a flat wall simultaneously!
            const Vector3 avgN = impactNormalSum.normalisedCopy();
            const float vOut = m_lite.vel.dotProduct(avgN);
            if (vOut > 0.85f)
                m_lite.vel -= avgN * (vOut - 0.85f);
        }
        if (hitCount > 0)
        {
            const float invCnt = 1.0f / static_cast<float>(hitCount);
            Vector3 avgCorr = totalPosCorr * (invCnt * 0.72f);
            // Guarantee clean separation from thin vertical poles/bollards even when multiple points touch simultaneously!
            if (maxHorizCorrSq > avgCorr.squaredLength())
                avgCorr = Vector3(maxHorizCorr.x * 0.85f, avgCorr.y, maxHorizCorr.z * 0.85f);
            m_lite.pos += avgCorr;
        }
    }

    // 8. Detached-part rigid-body collision (uses TRUE geometric center, collides against road AND car AABB -> never falls under car!)
    for (auto& ps : m_lite.parts)
    {
        if (!ps.detached)
            continue;
        ps.worldVel.y += gravity * dt;
        ps.worldPos += ps.worldVel * dt;
        const Quaternion pwq(0.0f, ps.worldAngVel.x, ps.worldAngVel.y, ps.worldAngVel.z);
        const Quaternion pdq = pwq * ps.worldRot;
        ps.worldRot.w += 0.5f * dt * pdq.w;
        ps.worldRot.x += 0.5f * dt * pdq.x;
        ps.worldRot.y += 0.5f * dt * pdq.y;
        ps.worldRot.z += 0.5f * dt * pdq.z;
        ps.worldRot.normalise();

        // Keep detached parts cleanly OUTSIDE the car's own body (never clip under the chassis!)
        const Matrix3 Rc = LiteQuatToMat(m_lite.rot);
        const Vector3 dCar = ps.worldPos - m_lite.pos;
        const Vector3 locP(Rc.GetColumn(0).dotProduct(dCar), Rc.GetColumn(1).dotProduct(dCar), Rc.GetColumn(2).dotProduct(dCar));
        const float padX = ps.halfRadius * 0.55f;
        const float padZ = ps.halfRadius * 0.55f;
        if (locP.x > m_lite.chassisMin.x - padX && locP.x < m_lite.chassisMax.x + padX &&
            locP.z > m_lite.chassisMin.z - padZ && locP.z < m_lite.chassisMax.z + padZ &&
            locP.y < m_lite.chassisMax.y + ps.halfHeight)
        {
            const float dFront = (m_lite.chassisMax.x + padX) - locP.x;
            const float dRear  = locP.x - (m_lite.chassisMin.x - padX);
            const float dRight = (m_lite.chassisMax.z + padZ) - locP.z;
            const float dLeft  = locP.z - (m_lite.chassisMin.z - padZ);
            const float mD = std::min(std::min(dFront, dRear), std::min(dRight, dLeft));
            Vector3 pushLocal = Vector3::ZERO;
            if (mD == dFront)      pushLocal.x = dFront;
            else if (mD == dRear)  pushLocal.x = -dRear;
            else if (mD == dRight) pushLocal.z = dRight;
            else                   pushLocal.z = -dLeft;
            const Vector3 pushWorld = Rc * pushLocal;
            ps.worldPos += pushWorld;
            const Vector3 pushN = pushWorld.normalisedCopy();
            const float vn = ps.worldVel.dotProduct(pushN);
            if (vn < 0.0f) ps.worldVel -= pushN * (vn * 1.15f);
        }

        // Rest cleanly ON TOP of asphalt, sidewalks, bridges & terrain (never sinks underground!)
        if (collisions)
        {
            const float gY = collisions->getSurfaceHeightAt(ps.worldPos.x, ps.worldPos.z, ps.worldPos.y + 1.8f);
            const float minY = gY + ps.halfHeight;
            if (ps.worldPos.y < minY)
            {
                ps.worldPos.y = minY;
                if (ps.worldVel.y < 0.0f) ps.worldVel.y = -ps.worldVel.y * 0.16f;
                ps.worldVel.x *= std::max(0.0f, 1.0f - dt * 5.2f);
                ps.worldVel.z *= std::max(0.0f, 1.0f - dt * 5.2f);
                ps.worldAngVel *= std::max(0.0f, 1.0f - dt * 6.5f);
            }
        }
    }

    // 9. Sync ar_nodes ONCE per render frame (keeps cameras, headlights, flares, mirrors, MP Cross-Play & wheels 100% live!)
    if (doUpdate)
    {
        SyncNodesFromLite();
        if (ar_blinker_mode != 0)
        {
            ar_blinker_timer += dt * static_cast<float>(std::max(1, num_steps));
            ar_blinker_phase = (std::fmod(ar_blinker_timer, 2.0f * ar_blinker_half_period) < ar_blinker_half_period);
        }
        else
        {
            ar_blinker_timer = 0.0f;
            ar_blinker_phase = false;
        }
        if (ar_beacons_on)
            ar_beacon_timer += dt * static_cast<float>(std::max(1, num_steps));
        else
            ar_beacon_timer = 0.0f;
        const float frameDt = dt * static_cast<float>(std::max(1, num_steps));
        UpdateEngineAndRadiatorDamage(frameDt);
        UpdateBrakeThermals(collisions, frameDt, hasWater, waterLine);
        UpdateTyreThermals(collisions, frameDt, hasWater, waterLine);
        UpdateBrakeHydraulics(frameDt);
        UpdateClutchThermals(collisions, frameDt, hasWater, waterLine);
        UpdateBattery(frameDt);
        UpdateDashboardData(frameDt);
        UpdateFlareRuntime(frameDt);
    }
}

void Actor::SyncNodesFromLite()
{
    if (!m_lite.active || ar_num_nodes <= 0 || !ar_nodes)
        return;

    const Matrix3 R = LiteQuatToMat(m_lite.rot);
    const Vector3 fwd = R.GetColumn(0);
    const Vector3 up = R.GetColumn(1);

    float minX = 1e30f, minY = 1e30f, minZ = 1e30f;
    float maxX = -1e30f, maxY = -1e30f, maxZ = -1e30f;
    const Vector3 origin = ar_origin;

    // 1. Update all non-wheel chassis nodes cleanly from 6-DOF rigid pose
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (m_lite.nodeIsWheel[i]) continue;
        node_t& n = ar_nodes[i];
        const Vector3 rWorld = R * m_lite.nodeLocalRest[i];
        n.AbsPosition = m_lite.pos + rWorld;
        n.RelPosition = n.AbsPosition - origin;
        n.Velocity = m_lite.vel + m_lite.angVel.crossProduct(rWorld);
        n.nd_has_ground_contact = false;
        n.nd_has_mesh_contact = false;
        const Vector3& ap = n.AbsPosition;
        minX = std::min(minX, ap.x);
        maxX = std::max(maxX, ap.x);
        minY = std::min(minY, ap.y);
        maxY = std::max(maxY, ap.y);
        minZ = std::min(minZ, ap.z);
        maxZ = std::max(maxZ, ap.z);
    }

    // 1b. Swing LITE-mode interactive commands2 doors/hatches around their hinges!
    for (const auto& cd : m_lite.cmdDoors)
    {
        if (cd.openAngle <= 0.002f) continue;
        const Vector3 axisLocal = cd.isHoodOrTrunk ? Vector3::UNIT_Z : Vector3::UNIT_Y;
        const Quaternion qLocal(Radian(cd.rotSign * cd.openAngle), axisLocal);
        for (int ni : cd.nodeIndices)
        {
            if (ni < 0 || ni >= ar_num_nodes) continue;
            const Vector3 relL = m_lite.nodeLocalRest[ni] - cd.hingeLocal;
            const Vector3 swungL = cd.hingeLocal + (qLocal * relL);
            const Vector3 rWorld = R * swungL;
            const Vector3 ap = m_lite.pos + rWorld;
            ar_nodes[ni].AbsPosition = ap;
            ar_nodes[ni].RelPosition = ap - origin;
            // Keep the swept collision bounds conservative while the door swings out.
            minX = std::min(minX, ap.x); maxX = std::max(maxX, ap.x);
            minY = std::min(minY, ap.y); maxY = std::max(maxY, ap.y);
            minZ = std::min(minZ, ap.z); maxZ = std::max(maxZ, ap.z);
        }
    }

    // 2. Update wheel hubs & tyre ring nodes from independent suspension travel + steering + forward-rolling spin!
    for (const auto& lw : m_lite.wheels)
    {
        if (lw.wheelIdx < 0 || lw.wheelIdx >= ar_num_wheels) continue;
        const auto& wh = ar_wheels[lw.wheelIdx];
        const float hubShiftUp = Math::Clamp(lw.compression - lw.compEq / m_susp.tuning.spring[lw.isFront ? 0 : 1] - m_susp.tuning.height[lw.isFront ? 0 : 1], -0.20f, 0.18f);
        const Vector3 hubLocal = lw.restHubLocal + Vector3(0.0f, hubShiftUp, 0.0f);
        const Vector3 hubWorld = m_lite.pos + R * hubLocal;

        // Steer rotation around chassis up: steerAngle > 0 turns RIGHT!
        const Quaternion qSteer(Radian(-lw.steerAngle), up);
        const Vector3 axWorld = (qSteer * (R * lw.restAxisLocal)).normalisedCopy();
        const Vector3 steeredFwd = (qSteer * fwd).normalisedCopy();
        // Strictly orthonormal right-handed wheel spin plane (wUp, wTang, axWorld):
        // wTang = axWorld x wUp guarantees wUp x wTang == +axWorld ALWAYS on BOTH left & right wheels!
        // This matches FlexWheelVisual's fixed triangle winding so tire treads & sidewalls are NEVER inside-out!
        Vector3 wUp = up - axWorld * up.dotProduct(axWorld);
        if (wUp.squaredLength() < 1e-5f) wUp = up;
        else wUp.normalise();
        Vector3 wTang = axWorld.crossProduct(wUp);
        if (wTang.squaredLength() < 1e-5f) wTang = steeredFwd;
        else wTang.normalise();
        const float spinSign = (wTang.dotProduct(steeredFwd) >= 0.0f) ? 1.0f : -1.0f;

        const Vector3 a0Pos = hubWorld + axWorld * lw.halfWidth;
        const Vector3 a1Pos = hubWorld - axWorld * lw.halfWidth;
        const Vector3 hubVel = m_lite.vel + m_lite.angVel.crossProduct(hubWorld - m_lite.pos);

        if (lw.axisNode0 >= 0 && lw.axisNode0 < ar_num_nodes)
        {
            ar_nodes[lw.axisNode0].AbsPosition = a0Pos;
            ar_nodes[lw.axisNode0].RelPosition = a0Pos - origin;
            ar_nodes[lw.axisNode0].Velocity = hubVel;
        }
        if (lw.axisNode1 >= 0 && lw.axisNode1 < ar_num_nodes)
        {
            ar_nodes[lw.axisNode1].AbsPosition = a1Pos;
            ar_nodes[lw.axisNode1].RelPosition = a1Pos - origin;
            ar_nodes[lw.axisNode1].Velocity = hubVel;
        }

        // Update tyre ring nodes so FlexWheelVisual rims & tires spin FORWARD smoothly in 100% exact lockstep!
        const int nRays = lw.numRays;
        int lowestNodeIdx = -1;
        float lowestNodeY = 1e30f;
        if (lw.baseNodeIdx >= 0 && nRays > 0)
        {
            const float stepAng = 6.2831853f / static_cast<float>(nRays);
            const bool hasDualRim = (wh.wh_num_rim_nodes == wh.wh_num_nodes);
            const float rimRad = (wh.wh_rim_radius > 0.04f) ? wh.wh_rim_radius : (lw.radius * 0.6f);
            for (int r = 0; r < nRays; ++r)
            {
                // Keep +r*stepAng strictly around +axWorld for outward triangle winding; spinSign rolls top +steeredFwd!
                const float ang = lw.spinAngle * spinSign + static_cast<float>(r) * stepAng;
                const Vector3 unitRadial = wTang * std::sin(ang) + wUp * std::cos(ang);
                const Vector3 radial = unitRadial * lw.radius;
                const Vector3 pOut = a0Pos + radial;
                const Vector3 pIn  = a1Pos + radial;
                node_t* nOut = (r * 2 < wh.wh_num_nodes) ? wh.wh_nodes[r * 2] : nullptr;
                node_t* nIn  = (r * 2 + 1 < wh.wh_num_nodes) ? wh.wh_nodes[r * 2 + 1] : nullptr;
                if (!nOut || !nIn) break;
                nOut->AbsPosition = pOut;
                nOut->RelPosition = pOut - origin;
                nOut->Velocity = hubVel;
                nOut->nd_has_ground_contact = false;
                nOut->nd_has_mesh_contact = false;
                nIn->AbsPosition = pIn;
                nIn->RelPosition = pIn - origin;
                nIn->Velocity = hubVel;
                nIn->nd_has_ground_contact = false;
                nIn->nd_has_mesh_contact = false;
                if (hasDualRim && wh.wh_rim_nodes[r * 2] && wh.wh_rim_nodes[r * 2 + 1])
                {
                    const Vector3 rimRadial = unitRadial * rimRad;
                    node_t* rOut = wh.wh_rim_nodes[r * 2];
                    node_t* rIn  = wh.wh_rim_nodes[r * 2 + 1];
                    rOut->AbsPosition = a0Pos + rimRadial;
                    rOut->RelPosition = rOut->AbsPosition - origin;
                    rOut->Velocity = hubVel;
                    rIn->AbsPosition = a1Pos + rimRadial;
                    rIn->RelPosition = rIn->AbsPosition - origin;
                    rIn->Velocity = hubVel;
                }
                if (pOut.y < lowestNodeY) { lowestNodeY = pOut.y; lowestNodeIdx = nOut->pos; }
                minX = std::min(minX, pOut.x);
                maxX = std::max(maxX, pOut.x);
                minY = std::min(minY, pOut.y);
                maxY = std::max(maxY, pOut.y);
                minZ = std::min(minZ, pOut.z);
                maxZ = std::max(maxZ, pOut.z);
            }
        }

        ar_wheels[lw.wheelIdx].wh_speed = lw.omega * lw.radius;
        ar_wheels[lw.wheelIdx].wh_avg_speed = lw.omega * lw.radius;
        // Mark contact/slip strictly on the ACTUALLY lowest ring node WITHOUT distorting its vertex position!
        node_t* contactNode = (lowestNodeIdx >= 0 && lowestNodeIdx < ar_num_nodes)
            ? &ar_nodes[lowestNodeIdx]
            : ((wh.wh_num_nodes > 0) ? wh.wh_nodes[0] : nullptr);
        if (contactNode)
        {
            contactNode->nd_has_ground_contact = lw.grounded;
            contactNode->nd_last_collision_gm = lw.contactGm;
            contactNode->nd_last_collision_slip = Vector3(lw.slipMag, 0.0f, 0.0f);
            contactNode->nd_avg_collision_slip = lw.avgSlip;
        }
    }

    m_avg_node_position = m_lite.pos;
    ar_bounding_box = AxisAlignedBox(
        Vector3(minX, minY, minZ) - BOUNDING_BOX_PADDING,
        Vector3(maxX, maxY, maxZ) + BOUNDING_BOX_PADDING);
    UpdatePhysicsOrigin();
}

void Actor::UpdateLiteFlexBodies(float /*dtVis*/)
{
    if (!m_lite.partsBuilt || m_lite.parts.size() != ar_flexbodies.size())
        BuildLitePartTable();

    int reskinned = 0;
    const Matrix3 R = LiteQuatToMat(m_lite.rot);
    const Vector3 right = R.GetColumn(2);

    // Track FlexBodies affected by open/animating LITE commands2 doors (0 CPU cost when closed!)
    std::vector<uint8_t> fbCmdDoorActive(ar_flexbodies.size(), 0);
    for (auto& cd : m_lite.cmdDoors)
    {
        if (cd.openAngle > 0.002f || std::fabs(cd.openAngVel) > 0.005f || cd.needsCloseReskin)
        {
            for (int fi : cd.flexBodyIndices)
            {
                if (fi >= 0 && fi < static_cast<int>(fbCmdDoorActive.size()))
                    fbCmdDoorActive[fi] = 1;
            }
            if (cd.openAngle <= 0.002f && std::fabs(cd.openAngVel) <= 0.005f)
                cd.needsCloseReskin = false;
        }
    }

    // 1. Update rigid anchor transforms (ZERO per-vertex skinning on normal frames!)
    for (size_t i = 0; i < ar_flexbodies.size(); ++i)
    {
        auto& fb = ar_flexbodies[i];
        auto& ps = m_lite.parts[i];

        if (ps.detached)
        {
            const Matrix3 detR = LiteQuatToMat(ps.worldRot);
            fb.SetFrameTransform(ps.worldPos + detR * ps.frameOffsetFromCenter, detR);
            continue;
        }

        // Rigid anchor update (reskin ONLY FlexBodies currently swinging via LITE commands2 doors!)
        const float thresh = fbCmdDoorActive[i] ? 0.0005f : 10.0f;
        if (fb.ComputeAdaptive(*this, thresh))
            ++reskinned;

        // Apply zero-CPU downward sag rotation for damaged bumpers (auto-signed so front & rear always sag DOWNWARD!)
        float sag = 0.0f;
        if ((ps.kind == LitePartState::PART_FRONT_BUMPER || ps.kind == LitePartState::PART_REAR_BUMPER) && ps.sagAngle > 0.005f)
            sag = ((ps.centerLocal.x >= ps.hingeLocal.x) ? -1.0f : 1.0f) * ps.sagAngle;

        if (std::fabs(sag) > 0.005f)
        {
            const Vector3 pivotWorld = m_lite.pos + R * ps.hingeLocal;
            const Quaternion qHinge(Radian(sag), right);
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

    // 2. Apply queued minimal corner dents ONCE per impact (0.000 ms on normal frames!)
    if (!m_lite.pendingDents.empty())
    {
        for (const auto& dent : m_lite.pendingDents)
        {
            const Vector3 hitWorld = m_lite.pos + R * dent.hitLocal;
            const Vector3 inwardWorld = R * dent.inwardLocal;
            for (size_t i = 0; i < ar_flexbodies.size(); ++i)
            {
                if (i < m_lite.parts.size() && m_lite.parts[i].detached)
                    continue;
                if (ar_flexbodies[i].ApplyLiteImpactDent(hitWorld, inwardWorld, dent.radius, dent.maxDepth, dent.intensity))
                    ++reskinned;
            }
        }
        m_lite.pendingDents.clear();
    }

    m_last_flex_reskin_count = reskinned;
    StepPanelHingesAndApply(1.0f / 60.0f);
    for (auto& wv : ar_wheel_visuals)
        wv.UpdateTire(*this);
}

void Actor::ResolveLiteInterActorCollision(Actor& other, float /*dt*/, InterActorImpactAccum* outImpact)
{
    if (!m_lite.active || ar_state != ActorState::LOCAL_SIMULATED)
        return;
    if (!ar_bounding_box.intersects(other.ar_bounding_box))
        return;

    // Build exact Oriented Bounding Box (OBB) of `other` in its live chassis frame (oFwd, oUp, oRight)
    // so rotated vehicles NEVER have a giant world-space AABB "invisible shell" blocking close approach!
    Vector3 oCenter = other.GetOrbitCenter();
    Vector3 oFwd(1.0f, 0.0f, 0.0f);
    Vector3 oUp(0.0f, 1.0f, 0.0f);
    Vector3 oRight(0.0f, 0.0f, 1.0f);
    Vector3 oMinL(1e9f, 1e9f, 1e9f);
    Vector3 oMaxL(-1e9f, -1e9f, -1e9f);

    if (other.m_lite.active)
    {
        const Matrix3 oR = LiteQuatToMat(other.m_lite.rot);
        oCenter = other.m_lite.pos;
        oFwd = oR.GetColumn(0);
        oUp = oR.GetColumn(1);
        oRight = oR.GetColumn(2);
        oMinL = other.m_lite.chassisMin;
        oMaxL = other.m_lite.chassisMax;
    }
    else
    {
        oFwd = other.GetDirection();
        oUp = other.GetUp();
        if (oFwd.squaredLength() < 1e-6f) oFwd = Vector3::UNIT_X; else oFwd.normalise();
        oUp = oUp - oFwd * oUp.dotProduct(oFwd);
        if (oUp.squaredLength() < 1e-6f)
            oUp = (std::fabs(oFwd.y) < 0.9f) ? Vector3::UNIT_Y : Vector3::UNIT_Z;
        oUp.normalise();
        oRight = oFwd.crossProduct(oUp);
        if (oRight.squaredLength() < 1e-6f) oRight = Vector3::UNIT_Z; else oRight.normalise();
        oUp = oRight.crossProduct(oFwd);
        oUp.normalise();

        if (other.ar_nodes && other.ar_num_nodes > 0)
        {
            for (int i = 0; i < other.ar_num_nodes; ++i)
            {
                const node_t& n = other.ar_nodes[i];
                if (n.nd_cinecam_node) continue;
                const Vector3 rel = n.AbsPosition - oCenter;
                // Filter exploded/detached flyaway nodes (> 12.5m from center) so they never bloat OBB
                if (rel.squaredLength() > 156.25f) continue;
                const float lx = rel.dotProduct(oFwd);
                const float ly = rel.dotProduct(oUp);
                const float lz = rel.dotProduct(oRight);
                if (lx < oMinL.x) oMinL.x = lx;
                if (lx > oMaxL.x) oMaxL.x = lx;
                if (ly < oMinL.y) oMinL.y = ly;
                if (ly > oMaxL.y) oMaxL.y = ly;
                if (lz < oMinL.z) oMinL.z = lz;
                if (lz > oMaxL.z) oMaxL.z = lz;
            }
        }
        if (oMinL.x > oMaxL.x || oMinL.y > oMaxL.y || oMinL.z > oMaxL.z)
        {
            // Fallback to tight AABB
            oFwd = Vector3::UNIT_X; oUp = Vector3::UNIT_Y; oRight = Vector3::UNIT_Z;
            oCenter = Vector3::ZERO;
            oMinL = other.ar_bounding_box.getMinimum() + BOUNDING_BOX_PADDING;
            oMaxL = other.ar_bounding_box.getMaximum() - BOUNDING_BOX_PADDING;
        }
    }

    const Vector3 oVel = other.m_lite.active ? other.m_lite.vel :
        (other.ar_num_nodes > 0 ? other.ar_nodes[0].Velocity : Vector3::ZERO);

    // A struck LITE body takes the opposite impulse; without it a parked car stood like a concrete block.
    // (Soft and remote cars get theirs elsewhere: ResolveInterActorCollisions / outImpact.)
    const bool shareImpulse = other.m_lite.active && other.ar_state == ActorState::LOCAL_SIMULATED;
    const Matrix3 otherR = LiteQuatToMat(shareImpulse ? other.m_lite.rot : m_lite.rot);
    // Each car crumples as if it hit a wall at its own share of the closing speed.
    const float invMassSum = m_lite.invMass + (shareImpulse ? other.m_lite.invMass : 0.0f);
    const float ownShare = (invMassSum > 0.0f) ? m_lite.invMass / invMassSum : 1.0f;

    const Matrix3 R = LiteQuatToMat(m_lite.rot);
    Vector3 totalPush = Vector3::ZERO;
    int hits = 0;
    for (const Vector3& lp : m_lite.hullPointsLocal)
    {
        const Vector3 rWorld = R * lp;
        const Vector3 wp = m_lite.pos + rWorld;
        const Vector3 rel = wp - oCenter;
        const float lx = rel.dotProduct(oFwd);
        if (lx < oMinL.x || lx > oMaxL.x) continue;
        const float lz = rel.dotProduct(oRight);
        if (lz < oMinL.z || lz > oMaxL.z) continue;
        const float ly = rel.dotProduct(oUp);
        if (ly < oMinL.y || ly > oMaxL.y) continue;

        float minExit = lx - oMinL.x; Vector3 normal = -oFwd;
        float t = oMaxL.x - lx; if (t < minExit) { minExit = t; normal = oFwd; }
        t = lz - oMinL.z;       if (t < minExit) { minExit = t; normal = -oRight; }
        t = oMaxL.z - lz;       if (t < minExit) { minExit = t; normal = oRight; }
        t = oMaxL.y - ly;       if (t < minExit) { minExit = t; normal = oUp; }
        if (m_lite.pos.y < oCenter.y - 0.45f)
        {
            t = ly - oMinL.y;
            if (t < minExit) { minExit = t; normal = -oUp; }
        }

        hits++;
        totalPush += normal * std::min(minExit, 0.12f);

        const Vector3 otherVel = shareImpulse ? other.m_lite.vel + other.m_lite.angVel.crossProduct(rel) : oVel;
        const Vector3 vRel = (m_lite.vel + m_lite.angVel.crossProduct(rWorld)) - otherVel;
        const float vN = vRel.dotProduct(normal);
        if (vN < 0.0f)
        {
            const Vector3 rxn = rWorld.crossProduct(normal);
            const Vector3 invIrxn = LiteApplyInvInertiaWorld(R, m_lite.invInertiaLocal, rxn);
            float denom = m_lite.invMass + normal.dotProduct(invIrxn.crossProduct(rWorld));
            Vector3 otherInvIrxn = Vector3::ZERO;
            if (shareImpulse)
            {
                otherInvIrxn = LiteApplyInvInertiaWorld(otherR, other.m_lite.invInertiaLocal, rel.crossProduct(normal));
                denom += other.m_lite.invMass + normal.dotProduct(otherInvIrxn.crossProduct(rel));
            }
            const float jn = -vN / std::max(1e-6f, denom); // e = 0.0: zero-bounce vehicle impact!
            m_lite.vel += normal * (jn * m_lite.invMass);
            m_lite.angVel += invIrxn * jn;
            RecordLiteImpact(lp, wp, normal, -vN * ownShare);
            if (shareImpulse)
            {
                other.m_lite.vel -= normal * (jn * other.m_lite.invMass);
                other.m_lite.angVel -= otherInvIrxn * jn;
                const Vector3 surf = rel + normal * minExit;
                other.RecordLiteImpact(Vector3(surf.dotProduct(oFwd), surf.dotProduct(oUp), surf.dotProduct(oRight)),
                    oCenter + surf, -normal, -vN * (1.0f - ownShare));
            }
            if (outImpact && jn > 1e-4f)
            {
                const Vector3 impToOther = -normal * jn;
                outImpact->impulseToOther += impToOther;
                outImpact->impulseToHit -= impToOther;
                outImpact->weightedPos += wp * jn;
                outImpact->weightSum += jn;
                if (-vN > outImpact->maxClosingSpeed)
                    outImpact->maxClosingSpeed = -vN;
                outImpact->hitCount++;
            }
        }
    }
    if (hits > 0)
    {
        const Vector3 push = totalPush * (0.5f / static_cast<float>(hits));
        m_lite.pos += push * ownShare;
        if (shareImpulse)
            other.m_lite.pos -= push * (1.0f - ownShare);
    }
}

void Actor::ApplyLiteExternalForceAtNode(int nodeIdx, const Vector3& force, float dt)
{
    if (!m_lite.active || ar_state != ActorState::LOCAL_SIMULATED || dt <= 0.0f)
        return;
    if (!ar_nodes || nodeIdx < 0 || nodeIdx >= ar_num_nodes)
        return;

    const Vector3 imp = force * dt;
    const float maxImp = m_lite.mass * 1.5f;
    Vector3 clampedImp = imp;
    const float impSq = clampedImp.squaredLength();
    if (impSq > maxImp * maxImp)
        clampedImp *= (maxImp / std::sqrt(impSq));

    const Matrix3 R = LiteQuatToMat(m_lite.rot);
    const Vector3 rWorld = ar_nodes[nodeIdx].AbsPosition - m_lite.pos;
    m_lite.vel += clampedImp * m_lite.invMass;
    const Vector3 angImp = LiteApplyInvInertiaWorld(R, m_lite.invInertiaLocal, rWorld.crossProduct(clampedImp));
    m_lite.angVel += angImp;
    const float wSq = m_lite.angVel.squaredLength();
    if (wSq > 36.0f)
        m_lite.angVel *= (6.0f / std::sqrt(wSq));
}

bool Actor::ApplyRemoteImpactImpulse(const Vector3& worldPos, const Vector3& impulseWorld, float impactSpeed, float attackerMass)
{
    if (ar_state != ActorState::LOCAL_SIMULATED || !ar_nodes || ar_num_nodes <= 0)
        return false;
    if (!std::isfinite(worldPos.x) || !std::isfinite(worldPos.y) || !std::isfinite(worldPos.z) ||
        !std::isfinite(impulseWorld.x) || !std::isfinite(impulseWorld.y) || !std::isfinite(impulseWorld.z) ||
        !std::isfinite(impactSpeed) || !std::isfinite(attackerMass))
        return false;

    const float impMagRaw = impulseWorld.length();
    if (impMagRaw < 50.0f || impactSpeed < 1.5f)
        return false;

    const float clampedSpeed = Math::Clamp(impactSpeed, 1.5f, 45.0f);
    const float myMass = std::max(350.0f, m_lite.active ? m_lite.mass : (ar_total_mass > 100.0f ? ar_total_mass : 1500.0f));
    const float attMass = Math::Clamp(attackerMass, 250.0f, 35000.0f);
    // Physical momentum ceiling: never exceed inelastic collision momentum transfer for (attMass, myMass, clampedSpeed)
    const float reducedMass = (attMass * myMass) / (attMass + myMass);
    const float maxPhysImp = std::min(160000.0f, std::max(myMass * 14.0f, reducedMass * clampedSpeed * 1.45f));
    const float impMag = std::min(impMagRaw, maxPhysImp);
    const Vector3 impDir = impulseWorld / impMagRaw;
    const Vector3 clampedImpulse = impDir * impMag;

    // 1. LITE 120 Hz rigid-body receiver
    if (m_lite.active)
    {
        const float distToCenter = (worldPos - m_lite.pos).length();
        if (distToCenter > 10.5f)
            return false;
        const Matrix3 R = LiteQuatToMat(m_lite.rot);
        const Vector3 rx = R.GetColumn(0), ry = R.GetColumn(1), rz = R.GetColumn(2);
        const Vector3 rel = worldPos - m_lite.pos;
        const Vector3 lp(
            Math::Clamp(rx.dotProduct(rel), m_lite.chassisMin.x, m_lite.chassisMax.x),
            Math::Clamp(ry.dotProduct(rel), m_lite.chassisMin.y, m_lite.chassisMax.y),
            Math::Clamp(rz.dotProduct(rel), m_lite.chassisMin.z, m_lite.chassisMax.z));
        const Vector3 rWorld = R * lp;
        const Vector3 snappedWorld = m_lite.pos + rWorld;

        Vector3 dv = clampedImpulse * m_lite.invMass;
        const float dvSq = dv.squaredLength();
        if (dvSq > 196.0f) // <= 14 m/s
            dv *= (14.0f / std::sqrt(dvSq));
        m_lite.vel += dv;

        const Vector3 angImp = LiteApplyInvInertiaWorld(R, m_lite.invInertiaLocal, rWorld.crossProduct(clampedImpulse * 0.65f));
        m_lite.angVel += angImp;
        const float wSq = m_lite.angVel.squaredLength();
        if (wSq > 36.0f)
            m_lite.angVel *= (6.0f / std::sqrt(wSq));

        RecordLiteImpact(lp, snappedWorld, impDir, clampedSpeed);
        return true;
    }

    // 2. FULL 2000 Hz soft-body receiver: snap contact point to nearest exterior chassis node
    //    so network RTT (~150-220ms) never causes a real hit to miss the body shell!
    int nearestIdx = -1;
    float nearestDistSq = 1e30f;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        const node_t& n = ar_nodes[i];
        if (n.nd_cinecam_node || n.nd_immovable) continue;
        const float d2 = n.AbsPosition.squaredDistance(worldPos);
        if (d2 < nearestDistSq)
        {
            nearestDistSq = d2;
            nearestIdx = i;
        }
    }
    // Reject stale/wildly missed impact packets (> 4.5m from any node)
    if (nearestIdx < 0 || nearestDistSq > 20.25f)
        return false;

    const Vector3 hitCenter = (nearestDistSq > 0.09f) ? ar_nodes[nearestIdx].AbsPosition : worldPos;
    const float deformRadius = 1.35f;
    const float invRadius = 1.0f / deformRadius;

    // Collect localized impact nodes within deformRadius and sum mass-weighted falloff
    float localMassWeightSum = 0.0f;
    float totalDynMass = 0.0f;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        const node_t& n = ar_nodes[i];
        if (n.nd_immovable || n.nd_cinecam_node) continue;
        const float nm = std::max(5.0f, n.mass);
        totalDynMass += nm;
        const float d = n.AbsPosition.distance(hitCenter);
        if (d < deformRadius)
        {
            const float u = 1.0f - d * invRadius;
            const float w = u * u;
            localMassWeightSum += nm * w;
        }
    }
    if (totalDynMass < 10.0f)
        return false;

    // Split impulse into:
    //  - 38% whole-chassis momentum transfer (realistic knockback / spin)
    //  - 62% localized soft-body denting impulse (authentic 2000 Hz beam plastic crumple!)
    const float bodyDvMag = std::min(10.0f, (impMag * 0.38f) / totalDynMass);
    const Vector3 bodyDv = impDir * bodyDvMag;

    // Peak local node delta-V scales with impactSpeed and reduced mass ratio so 55 km/h T-bone
    // produces authentic deep crumpling without ever exploding beams!
    const float massRatio = Math::Clamp(attMass / (attMass + myMass), 0.25f, 0.85f);
    const float targetLocalPeakDv = Math::Clamp(
        std::max(clampedSpeed * massRatio * 1.35f, (localMassWeightSum > 1.0f ? (impMag * 0.62f) / localMassWeightSum : 0.0f)),
        2.0f,
        17.5f);

    for (int i = 0; i < ar_num_nodes; ++i)
    {
        node_t& n = ar_nodes[i];
        if (n.nd_immovable || n.nd_cinecam_node) continue;
        Vector3 dv = bodyDv;
        const float d = n.AbsPosition.distance(hitCenter);
        if (d < deformRadius)
        {
            const float u = 1.0f - d * invRadius;
            const float w = u * u;
            dv += impDir * (targetLocalPeakDv * w);
            if (w > 0.20f && clampedSpeed > 3.5f)
                n.nd_damaged = true;
        }
        n.Velocity += dv;
    }

    return true;
}

void Actor::GetLiteDamageZones(float outZones[9], float& outEngine) const
{
    outZones[0] = m_lite.dmgFront;
    outZones[1] = m_lite.dmgFront * 0.85f;
    outZones[2] = m_lite.dmgRoof;
    outZones[3] = m_lite.dmgRear * 0.85f;
    outZones[4] = m_lite.dmgRear;
    outZones[5] = std::max(m_lite.dmgLeft, m_lite.dmgFront * 0.35f);
    outZones[6] = std::max(m_lite.dmgRight, m_lite.dmgFront * 0.35f);
    outZones[7] = std::max(m_lite.dmgLeft * 0.8f, m_lite.dmgRear * 0.35f);
    outZones[8] = std::max(m_lite.dmgRight * 0.8f, m_lite.dmgRear * 0.35f);
    outEngine = m_lite.dmgEngine;
}

int Actor::GetLiteDetachedPartCount() const
{
    int cnt = 0;
    for (const auto& ps : m_lite.parts)
        if (ps.detached) ++cnt;
    return cnt;
}

bool Actor::IsLiteHoodPopped() const
{
    for (const auto& ps : m_lite.parts)
        if (ps.kind == LitePartState::PART_HOOD && ps.openAngle > 0.10f)
            return true;
    return false;
}
