/*
    This source file is part of Rigs of Rods
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2024 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

// Actor: Soft-body physics step: nodes, beams, wheels, drivetrain, hydros, commands.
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

namespace {
inline bool IsSoftNonAbrasiveGround(const ground_model_t* gm)
{
    return gm && (gm->winter_class != 0 || gm->fx_type == Collisions::FX_CLUMPY || gm->fx_type == Collisions::FX_NONE);
}

inline bool IsSparkingGround(const ground_model_t* gm)
{
    return !gm || (gm->fx_type == Collisions::FX_HARD && gm->winter_class == 0);
}
} // namespace


void Actor::RecalculateNodeMasses()
{
    m_step_limits_dirty = true;
    m_wheel_connectivity_dirty = false;
    ar_masscount = 0;
    for (int i = 0; i < ar_num_nodes; i++)
    {
        if (!ar_nodes[i].nd_tyre_node && ar_nodes[i].nd_loaded_mass && !ar_nodes[i].nd_override_mass)
            ar_masscount++;
    }

    for (int i = 0; i < ar_num_nodes; i++)
    {
        if (!ar_nodes[i].nd_tyre_node)
        {
            if (!ar_nodes[i].nd_loaded_mass)
                ar_nodes[i].mass = 0.0f;
            else if (!ar_nodes[i].nd_override_mass && ar_masscount > 0)
                ar_nodes[i].mass = ar_load_mass / static_cast<float>(ar_masscount);
            else if (ar_nodes[i].nd_override_mass)
                ar_nodes[i].mass = ar_nodes_override_loadweights[i];
        }
    }

    Real len = 0.0f;
    for (int i = 0; i < ar_num_beams; i++)
    {
        if (ar_beams[i].bm_type != BEAM_VIRTUAL)
        {
            Real half_newlen = ar_beams[i].refL / 2.0f;
            if (!ar_beams[i].p1->nd_tyre_node) len += half_newlen;
            if (!ar_beams[i].p2->nd_tyre_node) len += half_newlen;
        }
    }

    if (len > 1e-6f)
    {
        for (int i = 0; i < ar_num_beams; i++)
        {
            if (ar_beams[i].bm_type != BEAM_VIRTUAL)
            {
                Real half_mass = ar_beams[i].refL * ar_dry_mass / len / 2.0f;
                if (!ar_beams[i].p1->nd_tyre_node) ar_beams[i].p1->mass += half_mass;
                if (!ar_beams[i].p2->nd_tyre_node) ar_beams[i].p2->mass += half_mass;
            }
        }
    }

    for (NodeNum_t cn : ar_cinecam_nodes)
        ar_nodes[cn].mass = 20.0f;

    for (int i = 0; i < ar_num_nodes; i++)
    {
        if (!ar_nodes[i].nd_tyre_node && !ar_nodes[i].nd_cinecam_node &&
            !(ar_minimass_skip_loaded_nodes && ar_nodes[i].nd_loaded_mass) &&
            ar_nodes[i].mass < ar_minimass[i])
        {
            ar_nodes[i].mass = ar_minimass[i];
        }
    }

    ar_total_mass = 0.0f;
    for (int i = 0; i < ar_num_nodes; i++)
    {
        ar_total_mass += ar_nodes[i].mass;
        ar_nodes[i].inv_mass = 1.0f / std::max(1e-4f, ar_nodes[i].mass);
    }
}

void Actor::CalcNodeConnectivityGraph()
{
    ar_node_to_node_connections.assign(ar_num_nodes, {});
    ar_node_to_beam_connections.assign(ar_num_nodes, {});
    for (int i = 0; i < ar_num_beams; i++)
    {
        if (ar_beams[i].p1 && ar_beams[i].p2 && ar_beams[i].p1->pos >= 0 && ar_beams[i].p2->pos >= 0)
        {
            ar_node_to_node_connections[ar_beams[i].p1->pos].push_back(ar_beams[i].p2->pos);
            ar_node_to_beam_connections[ar_beams[i].p1->pos].push_back(i);
            ar_node_to_node_connections[ar_beams[i].p2->pos].push_back(ar_beams[i].p1->pos);
            ar_node_to_beam_connections[ar_beams[i].p2->pos].push_back(i);
        }
    }
}

int Actor::GetNumActiveConnectedBeams(int nodeid) const
{
    int totallivebeams = 0;
    for (int bi : ar_node_to_beam_connections[nodeid])
    {
        if (!ar_beams[bi].bm_disabled && !ar_beams[bi].bounded)
            totallivebeams++;
    }
    return totallivebeams;
}

void Actor::BuildRigidChassisPartition()
{
    m_rigid_partition_built = true;
    m_rigid_active = false;
    m_rigid_dirty = true;
    m_node_is_rigid.assign(ar_num_nodes, 0);
    m_rigid_nodes.clear();
    m_free_nodes.clear();
    m_rigid_local_offsets.clear();
    m_rigid_active_beams.clear();

    if (ar_num_nodes < 6 || !ar_nodes)
        return;

    std::vector<uint8_t> isDynamic(ar_num_nodes, 0);
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (ar_nodes[i].nd_tyre_node || ar_nodes[i].nd_immovable)
            isDynamic[i] = 1;
    }
    for (int i = 0; i < ar_num_wheels; ++i)
    {
        const auto& wh = ar_wheels[i];
        auto markWheelHubAndNeighbors = [&](const node_t* hub) {
            if (!hub) return;
            const int hpos = hub->pos;
            isDynamic[hpos] = 1;
            // Keep steering knuckles, kingpins, solid axle ends, and suspension spindles free
            // (1-hop non-tyre neighbors of every wheel axis node).
            for (int bid : ar_node_to_beam_connections[hpos])
            {
                const auto& b = ar_beams[bid];
                if (b.bm_broken || b.bm_disabled) continue;
                const int other = (b.p1->pos == hpos) ? b.p2->pos : b.p1->pos;
                if (!ar_nodes[other].nd_tyre_node)
                    isDynamic[other] = 1;
            }
        };
        markWheelHubAndNeighbors(wh.wh_axis_node_0);
        markWheelHubAndNeighbors(wh.wh_axis_node_1);
        if (wh.wh_arm_node) isDynamic[wh.wh_arm_node->pos] = 1;
    }
    for (int i = 0; i < ar_num_beams; ++i)
    {
        const auto& b = ar_beams[i];
        if (b.p1->nd_tyre_node || b.p2->nd_tyre_node) continue;
        if (b.bm_type == BEAM_HYDRO ||
            b.bounded == SHOCK1 || b.bounded == SHOCK2 || b.bounded == SHOCK3 ||
            b.bounded == ROPE)
        {
            isDynamic[b.p1->pos] = 1;
            isDynamic[b.p2->pos] = 1;
        }
    }
    for (int ci = 0; ci <= MAX_COMMANDS; ++ci)
    {
        for (const auto& cb : ar_command_key[ci].beams)
        {
            const int bi = static_cast<int>(cb.cmb_beam_index);
            if (bi >= 0 && bi < ar_num_beams)
            {
                const auto& b = ar_beams[bi];
                isDynamic[b.p1->pos] = 1;
                isDynamic[b.p2->pos] = 1;
            }
        }
    }
    for (const auto& sn : ar_slidenodes)
    {
        if (sn.slideNode >= 0 && sn.slideNode < ar_num_nodes) isDynamic[sn.slideNode] = 1;
        for (NodeNum_t rn : sn.railNodes)
            if (rn >= 0 && rn < ar_num_nodes) isDynamic[rn] = 1;
    }
    for (int i = 0; i < ar_num_rotators; ++i)
    {
        const auto& r = ar_rotators[i];
        for (int k = 0; k < 4; ++k)
        {
            if (r.nodes1[k] >= 0 && r.nodes1[k] < ar_num_nodes) isDynamic[r.nodes1[k]] = 1;
            if (r.nodes2[k] >= 0 && r.nodes2[k] < ar_num_nodes) isDynamic[r.nodes2[k]] = 1;
        }
    }

    // Find the largest connected component of non-dynamic structural nodes via BFS.
    std::vector<int> comp(ar_num_nodes, -1);
    std::vector<int> bfs;
    bfs.reserve(ar_num_nodes);
    int bestComp = -1;
    int bestSize = 0;
    int cid = 0;
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (isDynamic[i] || comp[i] != -1) continue;
        bfs.clear();
        bfs.push_back(i);
        comp[i] = cid;
        size_t head = 0;
        while (head < bfs.size())
        {
            const int u = bfs[head++];
            for (int bid : ar_node_to_beam_connections[u])
            {
                const auto& b = ar_beams[bid];
                if (b.bm_broken || b.bm_disabled) continue;
                const int v = (b.p1->pos == u) ? b.p2->pos : b.p1->pos;
                if (!isDynamic[v] && comp[v] == -1)
                {
                    comp[v] = cid;
                    bfs.push_back(v);
                }
            }
        }
        if (static_cast<int>(bfs.size()) > bestSize)
        {
            bestSize = static_cast<int>(bfs.size());
            bestComp = cid;
        }
        ++cid;
    }

    if (bestComp < 0 || bestSize < 6)
        return;

    m_rigid_nodes.reserve(bestSize);
    m_free_nodes.reserve(ar_num_nodes - bestSize);
    for (int i = 0; i < ar_num_nodes; ++i)
    {
        if (comp[i] == bestComp)
        {
            m_node_is_rigid[i] = 1;
            m_rigid_nodes.push_back(i);
        }
        else
        {
            m_free_nodes.push_back(i);
        }
    }

    m_rigid_active_beams.reserve(ar_num_beams);
    for (int i = 0; i < ar_num_beams; ++i)
    {
        const auto& b = ar_beams[i];
        if (!(m_node_is_rigid[b.p1->pos] && m_node_is_rigid[b.p2->pos]))
            m_rigid_active_beams.push_back(i);
    }

    CaptureRigidChassisState();
}

void Actor::CaptureRigidChassisState()
{
    m_rigid_dirty = false;
    m_rigid_active = false;
    if (m_rigid_nodes.size() < 6 || !ar_nodes)
        return;

    double totalMass = 0.0;
    double cx = 0.0, cy = 0.0, cz = 0.0;
    double vx = 0.0, vy = 0.0, vz = 0.0;
    for (int nid : m_rigid_nodes)
    {
        const node_t& n = ar_nodes[nid];
        const double m = std::max(0.1, static_cast<double>(n.mass));
        totalMass += m;
        cx += m * n.RelPosition.x;
        cy += m * n.RelPosition.y;
        cz += m * n.RelPosition.z;
        vx += m * n.Velocity.x;
        vy += m * n.Velocity.y;
        vz += m * n.Velocity.z;
    }
    if (totalMass < 10.0)
        return;

    m_rigid_mass = static_cast<float>(totalMass);
    m_rigid_inv_mass = static_cast<float>(1.0 / totalMass);
    m_rigid_cm = Vector3(static_cast<float>(cx / totalMass), static_cast<float>(cy / totalMass), static_cast<float>(cz / totalMass));
    m_rigid_vel = Vector3(static_cast<float>(vx / totalMass), static_cast<float>(vy / totalMass), static_cast<float>(vz / totalMass));
    m_rigid_rot = Quaternion::IDENTITY;

    m_rigid_local_offsets.resize(m_rigid_nodes.size());
    double ixx = 0.0, iyy = 0.0, izz = 0.0, ixy = 0.0, ixz = 0.0, iyz = 0.0;
    Vector3 angMom = Vector3::ZERO;
    for (size_t k = 0; k < m_rigid_nodes.size(); ++k)
    {
        const node_t& n = ar_nodes[m_rigid_nodes[k]];
        const Vector3 r = n.RelPosition - m_rigid_cm;
        m_rigid_local_offsets[k] = r;
        const double m = std::max(0.1, static_cast<double>(n.mass));
        const double rx = r.x, ry = r.y, rz = r.z;
        ixx += m * (ry * ry + rz * rz);
        iyy += m * (rx * rx + rz * rz);
        izz += m * (rx * rx + ry * ry);
        ixy -= m * rx * ry;
        ixz -= m * rx * rz;
        iyz -= m * ry * rz;
        angMom += r.crossProduct(n.Velocity - m_rigid_vel) * static_cast<float>(m);
    }

    // Small diagonal regularization ensures a well-conditioned inverse even on thin frames.
    const double reg = std::max(0.05, totalMass * 1e-4);
    m_rigid_inertia = Matrix3(
        static_cast<float>(ixx + reg), static_cast<float>(ixy), static_cast<float>(ixz),
        static_cast<float>(ixy), static_cast<float>(iyy + reg), static_cast<float>(iyz),
        static_cast<float>(ixz), static_cast<float>(iyz), static_cast<float>(izz + reg));

    const float det =
        m_rigid_inertia.m[0][0] * (m_rigid_inertia.m[1][1] * m_rigid_inertia.m[2][2] - m_rigid_inertia.m[1][2] * m_rigid_inertia.m[2][1]) -
        m_rigid_inertia.m[0][1] * (m_rigid_inertia.m[1][0] * m_rigid_inertia.m[2][2] - m_rigid_inertia.m[1][2] * m_rigid_inertia.m[2][0]) +
        m_rigid_inertia.m[0][2] * (m_rigid_inertia.m[1][0] * m_rigid_inertia.m[2][1] - m_rigid_inertia.m[1][1] * m_rigid_inertia.m[2][0]);
    if (det <= 1e-2f)
        return;

    m_rigid_inv_inertia = m_rigid_inertia.Inverse();
    m_rigid_angvel = m_rigid_inv_inertia * angMom;
    m_rigid_active = true;
}

void Actor::SetPhysicsStep(float dt, bool simplified)
{
    ar_simplified_physics = simplified;
    ar_rigid_chassis = false;
    m_rigid_active = false;

    if (m_step_dt == dt && !m_step_limits_dirty) return;
    m_step_dt = dt;
    m_step_limits_dirty = false;
    m_beam_step_scale.clear();
    m_beam_step_cap.clear();
    const bool fullRate = (dt == PHYSICS_DT);

    // Bound the highest spring/damper frequencies at each node for semi-implicit Euler.
    // Coarse (LITE) step: retain the original 2000 Hz stability margin for rigs already above the conservative
    // bound, and prioritize wheels, steering hydros, and suspension links before softening body panels.
    // Full 2000 Hz step: upstream RoR integrates every beam explicitly as `-k*diff - d*v`. The limiter only
    // touches nodes whose summed load dt*(dt*k + 2*d) exceeds 4*m (single-DOF explicit stability edge), e.g.
    // sub-kilogram meshwheels2 tyre nodes with stiff rims (Kurogane K-250 free-floating energy 7 J -> 27 kJ without
    // it). Regular chassis nodes stay bit-exact upstream; upstream-stable mods (e.g. 1988 Accord) keep the same
    // energy behaviour as pure upstream integration.
    const double nodeBudget = fullRate ? 4.0 : 1.8;
    m_beam_step_scale.assign(ar_num_beams, Vector2(1.f, 1.f));
    m_beam_step_cap.assign(ar_num_beams, 0.f);
    auto isDynamicShock = [](const beam_t& beam) {
        return beam.bounded == SHOCK1 || beam.bounded == SHOCK2 || beam.bounded == SHOCK3;
    };
    std::vector<uint8_t> isWheelHubNode(ar_num_nodes, 0);
    for (int w = 0; w < ar_num_wheels; ++w)
    {
        const auto& wh = ar_wheels[w];
        if (wh.wh_axis_node_0) isWheelHubNode[wh.wh_axis_node_0->pos] = 1;
        if (wh.wh_axis_node_1) isWheelHubNode[wh.wh_axis_node_1->pos] = 1;
        if (wh.wh_arm_node) isWheelHubNode[wh.wh_arm_node->pos] = 1;
    }
    std::vector<uint8_t> isPriorityBeam(ar_num_beams, 0);
    for (int i = 0; i < ar_num_beams; ++i)
    {
        const auto& beam = ar_beams[i];
        if (beam.bm_type == BEAM_HYDRO ||
            beam.p1->nd_tyre_node || beam.p2->nd_tyre_node ||
            isWheelHubNode[beam.p1->pos] || isWheelHubNode[beam.p2->pos])
        {
            isPriorityBeam[i] = 1;
        }
        if (!isDynamicShock(beam)) continue;
        const float m1 = beam.p1->mass, m2 = beam.p2->mass;
        const float mu = (m1 + m2 > 0.f) ? (m1 * m2 / (m1 + m2)) : 0.f;
        m_beam_step_cap[i] = std::max(1e-4f, static_cast<float>(nodeBudget) * mu);
    }

    auto computeWaterFillCap = [](std::vector<double>& vals, double budget) -> double {
        if (vals.empty()) return budget;
        std::sort(vals.begin(), vals.end());
        double rem = std::max(0.0, budget);
        double cap = 0.0;
        for (size_t i = 0; i < vals.size(); ++i)
        {
            cap = rem / static_cast<double>(vals.size() - i);
            if (vals[i] >= cap) break;
            rem -= vals[i];
        }
        return std::max(1e-4, cap);
    };

    auto applyBeamCap = [&](int id, double cap) {
        const auto& beam = ar_beams[id];
        if (isDynamicShock(beam))
        {
            m_beam_step_cap[id] = std::min(m_beam_step_cap[id], static_cast<float>(std::max(1e-4, cap)));
            return;
        }
        const double elastic = dt * dt * std::abs(beam.k);
        const double damping = 2.0 * dt * std::abs(beam.d);
        if (elastic + damping <= cap) return;
        const double elasticBudget = cap - std::min(0.25 * cap, damping);
        const double ks = elastic > elasticBudget ? elasticBudget / elastic : 1.0;
        auto& scale = m_beam_step_scale[id];
        scale.x = std::min(scale.x, static_cast<float>(ks));
        if (damping > 0.0)
            scale.y = std::min(scale.y, static_cast<float>((cap - ks * elastic) / damping));
    };

    std::vector<double> demands;
    std::vector<double> prioDemands;
    std::vector<double> bodyDemands;
    for (int n = 0; n < ar_num_nodes; ++n)
    {
        const auto& links = ar_node_to_beam_connections[n];
        if (links.empty()) continue;
        // Rigid chassis nodes move as part of the massive 6-DOF core; internal rigid-rigid
        // beams are skipped so interface suspension/steering beams keep full crisp stiffness.
        const bool nodeIsRigid = (ar_rigid_chassis && m_rigid_active &&
                                  n < static_cast<int>(m_node_is_rigid.size()) && m_node_is_rigid[n] != 0);
        demands.clear();
        prioDemands.clear();
        bodyDemands.clear();
        double total = 0.0, reference = 0.0;
        for (int id : links)
        {
            const auto& beam = ar_beams[id];
            if (nodeIsRigid)
            {
                const int other = (beam.p1->pos == n) ? beam.p2->pos : beam.p1->pos;
                if (other < static_cast<int>(m_node_is_rigid.size()) && m_node_is_rigid[other] != 0)
                    continue;
            }
            const double k = std::abs(beam.k), d = std::abs(beam.d);
            const double cost = dt * (dt * k + 2.0 * d);
            total += cost;
            reference += PHYSICS_DT * (PHYSICS_DT * k + 2.0 * d);
            demands.push_back(cost);
            if (isPriorityBeam[id])
                prioDemands.push_back(cost);
            else
                bodyDemands.push_back(cost);
        }
        if (demands.empty()) continue;
        const double effMass = nodeIsRigid ? std::max<double>(ar_nodes[n].mass, 0.25 * m_rigid_mass) : static_cast<double>(ar_nodes[n].mass);
        double available = fullRate ? (nodeBudget * effMass) : std::max(nodeBudget * effMass, reference);
        if (total <= available)
        {
            for (int id : links)
            {
                const auto& beam = ar_beams[id];
                if (!isDynamicShock(beam)) continue;
                const double cost = dt * (dt * std::abs(beam.k) + 2.0 * std::abs(beam.d));
                const double room = std::max(1e-4, available - (total - cost));
                m_beam_step_cap[id] = std::min(m_beam_step_cap[id], static_cast<float>(room));
            }
            continue;
        }
        if (!prioDemands.empty() && !bodyDemands.empty())
        {
            // Give steering/wheel/hub links a gentle priority (+25% over uniform share)
            // without starving adjacent structural/support beams that carry suspension load.
            const double uniformCap = computeWaterFillCap(demands, available);
            const double prioCap = uniformCap * 1.25;
            double prioUsed = 0.0;
            for (double c : prioDemands) prioUsed += std::min(c, prioCap);
            const double bodyBudget = std::max(0.50 * available, available - prioUsed);
            const double bodyCap = computeWaterFillCap(bodyDemands, bodyBudget);
            for (int id : links)
                applyBeamCap(id, isPriorityBeam[id] ? prioCap : bodyCap);
        }
        else
        {
            const double cap = computeWaterFillCap(demands, available);
            for (int id : links)
                applyBeamCap(id, cap);
        }
    }

    if (fullRate)
    {
        // Keep the exact upstream fast path when no static beam needed limiting and no node is anywhere near its
        // budget (dynamic shock caps then could never engage either).
        bool anyScaled = false;
        for (const auto& sc : m_beam_step_scale)
            if (sc.x < 1.f || sc.y < 1.f) { anyScaled = true; break; }
        bool anyTightShock = false;
        for (int i = 0; i < ar_num_beams && !anyTightShock; ++i)
        {
            if (!isDynamicShock(ar_beams[i])) continue;
            const float m1 = ar_beams[i].p1->mass, m2 = ar_beams[i].p2->mass;
            const float mu = (m1 + m2 > 0.f) ? (m1 * m2 / (m1 + m2)) : 0.f;
            if (m_beam_step_cap[i] < static_cast<float>(nodeBudget) * mu * 0.999f) anyTightShock = true;
        }
        if (!anyScaled && !anyTightShock)
        {
            m_beam_step_scale.clear();
            m_beam_step_cap.clear();
        }
    }
}

void Actor::StepPhysics(Collisions* collisions, float gravity, bool doUpdate, int num_steps, bool hasWater, float waterLine, float waterTime)
{
    if (ar_physics_paused || ar_ongoing_reset)
        return;

    if (ar_state == ActorState::NETWORKED_OK)
    {
        // Advance remote car nodes continuously at 2000 Hz along interpolated velocity so fast
        // remote vehicles never tunnel through thin 4 cm triangle shells between render frames!
        if (ar_num_nodes > 0 && ar_nodes)
        {
            const float dt = m_step_dt;
            Vector3 bmin(1e30f, 1e30f, 1e30f), bmax(-1e30f, -1e30f, -1e30f);
            for (int i = 0; i < ar_num_nodes; ++i)
            {
                node_t& nd = ar_nodes[i];
                nd.AbsPosition += nd.Velocity * dt;
                nd.RelPosition = nd.AbsPosition - ar_origin;
                const Vector3& p = nd.AbsPosition;
                if (p.x < bmin.x) bmin.x = p.x;
                if (p.x > bmax.x) bmax.x = p.x;
                if (p.y < bmin.y) bmin.y = p.y;
                if (p.y > bmax.y) bmax.y = p.y;
                if (p.z < bmin.z) bmin.z = p.z;
                if (p.z > bmax.z) bmax.z = p.z;
            }
            ar_bounding_box = AxisAlignedBox(bmin - BOUNDING_BOX_PADDING, bmax + BOUNDING_BOX_PADDING);
        }
        return;
    }

    if (ar_state != ActorState::LOCAL_SIMULATED)
        return;

    m_water_present = hasWater;
    m_water_line = waterLine;

    // A tyre node represents a strip of the tread. Estimate its area from
    // the circumference and physical hub width (wh_width can be normalized).
    // Project hub velocity onto the axle to exclude spin and forward braking.
    // Sample all hubs before integration so node order cannot affect grip.
    constexpr float pascalsPerPsi = 6894.757f;
    const Vector3 heading = ar_side_slide[2] > 0.f ? GetDirection() : Vector3::ZERO;
    for (int i = 0; i < ar_num_wheels; ++i)
    {
        const auto& w = ar_wheels[i];
        if (!w.wh_axis_node_0 || !w.wh_axis_node_1 || w.wh_num_nodes <= 0) continue;
        const float psi = static_cast<size_t>(i) < ar_wheel_pressure.size() ? ar_wheel_pressure[i] : ar_tyre_pressure;
        const float area = 6.2831853f * w.wh_radius * w.wh_phys_width / w.wh_num_nodes;
        const float treadLoad = !ar_tyre_load_sensitivity || w.wh_is_detached || ar_exploded ? 0.f : area * psi * pascalsPerPsi;
        const Vector3 axle = (w.wh_axis_node_1->RelPosition - w.wh_axis_node_0->RelPosition).normalisedCopy();
        const Vector3 hub = w.wh_axis_node_0->Velocity.midPoint(w.wh_axis_node_1->Velocity);
        const float lateral = std::fabs(hub.dotProduct(axle));
        const float pace = collisions && collisions->weather().active() ? hub.length() : 0.f;
        float keep = 1.f;
        if (ar_side_slide[2] > 0.f)
        {
            // Across the car and not across the wheel: a front wheel turned to full lock is still doing its work.
            const float along = hub.dotProduct(heading);
            const float t = Math::Clamp((std::sqrt(std::max(hub.squaredLength() - along * along, 0.f)) - ar_side_slide[0]) / (ar_side_slide[1] - ar_side_slide[0]), 0.f, 1.f);
            keep = 1.f - ar_side_slide[2] * t * t * (3.f - 2.f * t);
        }
        for (int j = 0; j < w.wh_num_nodes; ++j)
        {
            w.wh_nodes[j]->nd_tread_load = treadLoad;
            w.wh_nodes[j]->nd_lateral_speed = lateral;
            w.wh_nodes[j]->nd_hub_speed = pace;
            w.wh_nodes[j]->nd_side_keep = keep;
            w.wh_nodes[j]->nd_ror_tyre = ar_ror_tyres;
        }
    }

    // CalcNodes fuses UpdateBoundingBoxes() in the same L1-hot pass over ar_nodes!
    this->CalcNodes(collisions, gravity, hasWater, waterLine, waterTime);
    this->CalcFuseDrag();
    this->CalcDifferentials();
    this->CalcWheels(doUpdate, num_steps);
    this->CalcSnowResistance(collisions);
    this->CalcMudWheels(collisions);
    this->CalcShocks(doUpdate, num_steps);
    this->CalcHydros();
    this->CalcCommands(doUpdate);
    this->CalcTruckEngine(doUpdate);
    this->CalcSlideNodes();
    if (ar_rigid_chassis)
    {
        if (m_beam_step_scale.empty()) CalcBeams<false, true>(doUpdate);
        else CalcBeams<true, true>(doUpdate);
    }
    else
    {
        if (m_beam_step_scale.empty()) CalcBeams<false, false>(doUpdate);
        else CalcBeams<true, false>(doUpdate);
    }
    this->CalcSuspensionExtras();
    this->CalcCabCollisions();
    this->CalcPostCollisions(collisions, doUpdate);

    if (doUpdate)
    {
        Vector3 camDir = GetCameraDir();
        Vector3 camRoll = GetCameraRoll();
        Vector3 camUp = camDir.crossProduct(camRoll);
        if (num_steps > 0)
        {
            Vector3 avgG = m_camera_gforces_accu / static_cast<float>(num_steps);
            m_camera_local_gforces_cur = Vector3(avgG.dotProduct(camDir), avgG.dotProduct(camRoll), avgG.dotProduct(camUp) + gravity);
        }
        m_camera_gforces_accu = Vector3::ZERO;
        CalculateAveragePosition();
        UpdatePhysicsOrigin();
        const float frameDt = m_step_dt * static_cast<float>(std::max(1, num_steps));
        UpdateEngineAndRadiatorDamage(frameDt);
        UpdateLavaHazard(frameDt);
        UpdateBrakeThermals(collisions, frameDt, hasWater, waterLine);
        UpdateTyreThermals(collisions, frameDt, hasWater, waterLine);
        UpdateBrakeHydraulics(frameDt);
        UpdateClutchThermals(collisions, frameDt, hasWater, waterLine);
        UpdateBattery(frameDt);
        UpdateSurfaceScratches(frameDt);
        UpdateTyrePressureAndPunctures(frameDt);

        if (ar_blinker_mode != 0)
        {
            ar_blinker_timer += m_step_dt * static_cast<float>(std::max(1, num_steps));
            ar_blinker_phase = (std::fmod(ar_blinker_timer, 2.0f * ar_blinker_half_period) < ar_blinker_half_period);
        }
        else
        {
            ar_blinker_timer = 0.0f;
            ar_blinker_phase = false;
        }
        if (ar_beacons_on)
            ar_beacon_timer += m_step_dt * static_cast<float>(std::max(1, num_steps));
        else
            ar_beacon_timer = 0.0f;
        UpdateDashboardData(frameDt);
        UpdateFlareRuntime(frameDt);
    }
}

void Actor::CalcNodes(Collisions* collisions, float gravity, bool hasWater, float waterLine, float waterTime)
{
    node_t* __restrict nodes = ar_nodes;
    const int numNodes = ar_num_nodes;
    const bool hasFusedrag = m_has_fusedrag;
    const bool aeroDrag = !hasFusedrag && !ar_disable_aerodyn_turbulent_drag;
    const Vector3 fusedrag = ar_fusedrag;
    // Unlocked lightweight electric scooter/bike without fusedrag uses realistic standing-rider Cd*A (~0.62 m^2)
    // instead of 89-node fallback semi-truck drag so unlocked controller reaches 75-80 km/h cleanly.
    const Real nodeDefaultDrag = (m_handling.evUnlock && m_bike.on && ar_engine && ar_engine->isElectric())
        ? (DEFAULT_DRAG * 0.065f)
        : DEFAULT_DRAG;
    const bool windy = ar_windy;
    const Vector3 gust = ar_wind_push;
    const Vector3 origin = ar_origin;
    const NodeNum_t camNode = ar_main_camera_node_pos;
    constexpr float MAX_SPEED_SQ = 6860.0f * 6860.0f;
    int underwaterNodes = 0;
    int lavaNodes = 0;
    const bool hasLava = (collisions && collisions->hasLava());
    const float lavaMaxY = hasLava ? collisions->lavaMaxY() : -1e30f;
    ground_model_t* lavaGm = hasLava ? collisions->lavaModel() : nullptr;

    float minX = 1e30f, minY = 1e30f, minZ = 1e30f;
    float maxX = -1e30f, maxY = -1e30f, maxZ = -1e30f;

    const Vector3 safeMin = m_static_safe_box.getMinimum();
    const Vector3 safeMax = m_static_safe_box.getMaximum();
    bool hasSafeBox = !m_static_safe_box.isNull();
    bool skipStatic = m_skip_static_collisions && hasSafeBox;
    float staticMaxY = hasSafeBox ? m_static_max_y : 1e30f;

    if (collisions && !skipStatic && (++m_wall_step & 3) == 0)
    {
        for (int w = 0; w < ar_num_wheels; ++w)
        {
            wheel_t& wh = ar_wheels[w];
            if (wh.wh_axis_node_0 && wh.wh_axis_node_1)
                collisions->freeWheel(wh.wh_nodes, wh.wh_num_nodes, (wh.wh_axis_node_0->AbsPosition + wh.wh_axis_node_1->AbsPosition) * 0.5f);
        }
        collisions->loosen(ar_nodes, ar_num_nodes);
    }

    if (ar_rigid_chassis && m_rigid_active)
    {
        if (m_rigid_dirty)
            CaptureRigidChassisState();
        if (m_rigid_active)
        {
            // 1. Integrate free dynamic nodes (wheels, tires, suspension hubs, steering, actuators)
            for (int nid : m_free_nodes)
            {
                node_t& n = nodes[nid];
                if (!n.nd_no_ground_contact && collisions)
                {
                    const Vector3 oripos = n.AbsPosition;
                    const bool gContact = collisions->groundCollisionFast(&n, m_step_dt);
                    bool mContact = false;
                    if (hasSafeBox && __builtin_expect(
                            oripos.x < safeMin.x || oripos.x > safeMax.x ||
                            oripos.y < safeMin.y || oripos.y > safeMax.y ||
                            oripos.z < safeMin.z || oripos.z > safeMax.z, 0))
                    {
                        hasSafeBox = false;
                        skipStatic = false;
                        m_skip_static_collisions = false;
                        staticMaxY = 1e30f;
                        m_static_max_y = 1e30f;
                    }
                    if (!skipStatic && oripos.y <= staticMaxY)
                        mContact = collisions->nodeCollision(&n, m_step_dt);
                    n.nd_has_ground_contact = (gContact || mContact);
                    if (__builtin_expect(gContact || mContact, 0) && !n.nd_tyre_node && !n.nd_rim_node && !n.nd_cinecam_node)
                    {
                        const bool softGroundOnly = (!mContact && IsSoftNonAbrasiveGround(n.nd_last_collision_gm));
                        if (!softGroundOnly)
                        {
                            const float vSqC = n.Velocity.squaredLength();
                            const bool wasDmg = n.nd_damaged;
                            if (mContact && vSqC > 48.0f)
                                n.nd_damaged = true;
                            if (vSqC > 0.14f)
                            {
                                const float spd = approx_sqrt(vSqC);
                                // Gentle wall brush (>= 1.4 km/h) reliably leaves light clearcoat marks right at contact;
                                // heavy grind builds deep gouges & peeled paint!
                                float scrAdd = Math::Clamp((spd - 0.30f) * (mContact ? 7.2f : 2.6f) * m_step_dt, 0.0f, 0.10f);
                                if (mContact && n.nd_scrape < 0.12f)
                                    scrAdd = std::max(scrAdd, 0.045f);
                                if (scrAdd > 1e-5f)
                                {
                                    n.nd_scrape = std::min(1.0f, n.nd_scrape + scrAdd);
                                    const float stampRad = Math::Clamp(0.22f + (spd - 1.0f) * 0.015f, 0.22f, 0.38f);
                                    RecordLocalScrape(static_cast<NodeNum_t>(nid), n.AbsPosition, n.Velocity, scrAdd * 1.45f, stampRad);
                                }
                                const bool canSpark = mContact || IsSparkingGround(n.nd_last_collision_gm);
                                const bool wantGlass = (!wasDmg && n.nd_damaged);
                                const bool wantMetal = canSpark && (vSqC > 24.0f);
                                const bool wantDebris = (mContact && vSqC > 7.5f);
                                if ((wantMetal || wantDebris || wantGlass) && ar_spark_events.size() < 20)
                                {
                                    const uint8_t kind = wantGlass ? 2u : (wantMetal ? 0u : 1u);
                                    ar_spark_events.push_back({n.AbsPosition, n.Velocity, Math::Clamp((spd - 2.4f) * 0.10f, 0.20f, 1.0f), kind});
                                }
                            }
                        }
                    }
                    if (n.nd_has_ground_contact || n.nd_has_mesh_contact)
                        n.RelPosition += n.AbsPosition - oripos;
                }

                const float invMass = n.inv_mass;
                if (__builtin_expect(nid == camNode, 0))
                    m_camera_gforces_accu += n.Forces * invMass;

                if (__builtin_expect(!n.nd_immovable, 1))
                {
                    n.Velocity += n.Forces * (invMass * m_step_dt);
                    n.RelPosition += n.Velocity * m_step_dt;
                    n.AbsPosition = origin + n.RelPosition;
                }

                const Vector3& ap = n.AbsPosition;
                if (ap.x < minX) minX = ap.x;
                if (ap.x > maxX) maxX = ap.x;
                if (ap.y < minY) minY = ap.y;
                if (ap.y > maxY) maxY = ap.y;
                if (ap.z < minZ) minZ = ap.z;
                if (ap.z > maxZ) maxZ = ap.z;

                n.Forces = Vector3(0.0f, n.mass * gravity, 0.0f);
                const float vSq = n.Velocity.squaredLength();
                if (__builtin_expect(vSq > MAX_SPEED_SQ && !ar_ongoing_reset, 0))
                {
                    SoftReset();
                    return;
                }
                const Real approx_speed = approx_sqrt(vSq);
                if (hasFusedrag)
                    n.Forces += fusedrag;
                else if (aeroDrag)
                    n.Forces -= (nodeDefaultDrag * approx_speed) * n.Velocity;
                if (windy)
                    n.Forces += gust;

                // Detached wheels from an exploded vehicle experience natural rolling/tumble drag on ground
                // so blown-off tyres come to a realistic stop instead of endlessly rolling & crashing into cars!
                if (__builtin_expect(ar_exploded && n.nd_tyre_node && n.nd_has_ground_contact, 0))
                    n.Forces -= n.Velocity * (n.mass * 3.8f);

                if (hasWater && ap.y < waterLine + 0.055f)
                {
                    const float waveY = waterLine + 0.05f * std::sin(ap.x * 0.16f + waterTime * 1.4f) * std::cos(ap.z * 0.14f + waterTime * 1.1f);
                    if (ap.y < waveY)
                    {
                        n.nd_under_water = true;
                        underwaterNodes++;
                        const float subm = Math::Clamp((waveY - ap.y) * 4.0f, 0.0f, 1.0f);
                        n.Forces -= ((DEFAULT_WATERDRAG * approx_speed + 12.0f) * subm) * n.Velocity;
                        float buoyForce = n.buoyancy + (n.nd_tyre_node ? n.mass * 4.5f : 0.0f);
                        n.Forces.y += buoyForce * subm;
                    }
                    else
                    {
                        n.nd_under_water = false;
                    }
                }
                else
                {
                    n.nd_under_water = false;
                }

                n.nd_in_lava = false;
                if (__builtin_expect(hasLava && ap.y < lavaMaxY, 0))
                {
                    float lavaY = 0.0f;
                    if (collisions->sampleLavaSurface(ap.x, ap.z, lavaY) && ap.y < lavaY)
                    {
                        n.nd_in_lava = true;
                        lavaNodes++;
                        if (lavaGm) n.nd_last_collision_gm = lavaGm;
                        const float subm = Math::Clamp((lavaY - ap.y) * 2.5f, 0.0f, 1.0f);
                        n.Forces -= n.Velocity * (n.mass * (16.0f + 10.0f * approx_speed) * subm);
                        n.Forces.y += n.mass * (-gravity) * 0.52f * subm;
                    }
                }
                else if (__builtin_expect(n.nd_has_ground_contact && n.nd_last_collision_gm && n.nd_last_collision_gm->is_lava, 0))
                {
                    n.nd_in_lava = true;
                    lavaNodes++;
                }
            }

            // 2. Accumulate forces & torques on the 6-DOF rigid chassis core
            Vector3 fBody(0.0f, m_rigid_mass * gravity, 0.0f);
            Vector3 tauBody = Vector3::ZERO;
            const size_t nRigid = m_rigid_nodes.size();
            for (size_t k = 0; k < nRigid; ++k)
            {
                const int nid = m_rigid_nodes[k];
                node_t& n = nodes[nid];
                if (!n.nd_no_ground_contact && collisions)
                {
                    const Vector3 oripos = n.AbsPosition;
                    const bool gContact = collisions->groundCollisionFast(&n, m_step_dt);
                    bool mContact = false;
                    if (hasSafeBox && __builtin_expect(
                            oripos.x < safeMin.x || oripos.x > safeMax.x ||
                            oripos.y < safeMin.y || oripos.y > safeMax.y ||
                            oripos.z < safeMin.z || oripos.z > safeMax.z, 0))
                    {
                        hasSafeBox = false;
                        skipStatic = false;
                        m_skip_static_collisions = false;
                        staticMaxY = 1e30f;
                        m_static_max_y = 1e30f;
                    }
                    if (!skipStatic && oripos.y <= staticMaxY)
                        mContact = collisions->nodeCollision(&n, m_step_dt);
                    n.nd_has_ground_contact = (gContact || mContact);
                    if (__builtin_expect(gContact || mContact, 0) && !n.nd_tyre_node && !n.nd_rim_node && !n.nd_cinecam_node)
                    {
                        const bool softGroundOnly = (!mContact && IsSoftNonAbrasiveGround(n.nd_last_collision_gm));
                        if (!softGroundOnly)
                        {
                            const float vSqC = n.Velocity.squaredLength();
                            const bool wasDmg = n.nd_damaged;
                            if (mContact && vSqC > 48.0f)
                                n.nd_damaged = true;
                            if (vSqC > 0.14f)
                            {
                                const float spd = approx_sqrt(vSqC);
                                // Gentle wall brush (>= 1.4 km/h) reliably leaves light clearcoat marks right at contact;
                                // heavy grind builds deep gouges & peeled paint!
                                float scrAdd = Math::Clamp((spd - 0.30f) * (mContact ? 7.2f : 2.6f) * m_step_dt, 0.0f, 0.10f);
                                if (mContact && n.nd_scrape < 0.12f)
                                    scrAdd = std::max(scrAdd, 0.045f);
                                if (scrAdd > 1e-5f)
                                {
                                    n.nd_scrape = std::min(1.0f, n.nd_scrape + scrAdd);
                                    const float stampRad = Math::Clamp(0.22f + (spd - 1.0f) * 0.015f, 0.22f, 0.38f);
                                    RecordLocalScrape(static_cast<NodeNum_t>(nid), n.AbsPosition, n.Velocity, scrAdd * 1.45f, stampRad);
                                }
                                const bool canSpark = mContact || IsSparkingGround(n.nd_last_collision_gm);
                                const bool wantGlass = (!wasDmg && n.nd_damaged);
                                const bool wantMetal = canSpark && (vSqC > 24.0f);
                                const bool wantDebris = (mContact && vSqC > 7.5f);
                                if ((wantMetal || wantDebris || wantGlass) && ar_spark_events.size() < 20)
                                {
                                    const uint8_t kind = wantGlass ? 2u : (wantMetal ? 0u : 1u);
                                    ar_spark_events.push_back({n.AbsPosition, n.Velocity, Math::Clamp((spd - 2.4f) * 0.10f, 0.20f, 1.0f), kind});
                                }
                            }
                        }
                    }
                }
                if (hasWater)
                {
                    const Vector3& ap = n.AbsPosition;
                    const float waveY = waterLine + 0.05f * std::sin(ap.x * 0.16f + waterTime * 1.4f) * std::cos(ap.z * 0.14f + waterTime * 1.1f);
                    if (ap.y < waveY)
                    {
                        n.nd_under_water = true;
                        underwaterNodes++;
                        const float subm = Math::Clamp((waveY - ap.y) * 4.0f, 0.0f, 1.0f);
                        const float spd = approx_sqrt(n.Velocity.squaredLength());
                        n.Forces -= ((DEFAULT_WATERDRAG * spd + 12.0f) * subm) * n.Velocity;
                        n.Forces.y += n.buoyancy * subm;
                    }
                    else
                    {
                        n.nd_under_water = false;
                    }
                }
                else
                {
                    n.nd_under_water = false;
                }

                n.nd_in_lava = false;
                if (__builtin_expect(hasLava && n.AbsPosition.y < lavaMaxY, 0))
                {
                    const Vector3& lap = n.AbsPosition;
                    float lavaY = 0.0f;
                    if (collisions->sampleLavaSurface(lap.x, lap.z, lavaY) && lap.y < lavaY)
                    {
                        n.nd_in_lava = true;
                        lavaNodes++;
                        if (lavaGm) n.nd_last_collision_gm = lavaGm;
                        const float subm = Math::Clamp((lavaY - lap.y) * 2.5f, 0.0f, 1.0f);
                        const float spd = approx_sqrt(n.Velocity.squaredLength());
                        n.Forces -= n.Velocity * (n.mass * (16.0f + 10.0f * spd) * subm);
                        n.Forces.y += n.mass * (-gravity) * 0.52f * subm;
                    }
                }
                else if (__builtin_expect(n.nd_has_ground_contact && n.nd_last_collision_gm && n.nd_last_collision_gm->is_lava, 0))
                {
                    n.nd_in_lava = true;
                    lavaNodes++;
                }

                if (n.Forces.squaredLength() > 0.0f)
                {
                    fBody += n.Forces;
                    tauBody += (n.RelPosition - m_rigid_cm).crossProduct(n.Forces);
                    n.Forces = Vector3::ZERO;
                }
            }

            // Aerodynamic drag once for the whole rigid chassis
            const float bodyVelSq = m_rigid_vel.squaredLength();
            if (__builtin_expect(bodyVelSq > MAX_SPEED_SQ && !ar_ongoing_reset, 0))
            {
                SoftReset();
                return;
            }
            if (hasFusedrag)
                fBody += fusedrag * static_cast<float>(nRigid);
            else if (aeroDrag)
                fBody -= (nodeDefaultDrag * approx_sqrt(bodyVelSq) * static_cast<float>(nRigid)) * m_rigid_vel;
            if (windy)
                fBody += gust * static_cast<float>(nRigid);

            if (camNode >= 0 && camNode < ar_num_nodes && m_node_is_rigid[camNode])
                m_camera_gforces_accu += fBody * m_rigid_inv_mass;

            auto quatToMat = [](const Quaternion& q) -> Matrix3 {
                const float xx = q.x * q.x, yy = q.y * q.y, zz = q.z * q.z;
                const float xy = q.x * q.y, xz = q.x * q.z, yz = q.y * q.z;
                const float wx = q.w * q.x, wy = q.w * q.y, wz = q.w * q.z;
                return Matrix3(
                    1.f - 2.f * (yy + zz), 2.f * (xy - wz),       2.f * (xz + wy),
                    2.f * (xy + wz),       1.f - 2.f * (xx + zz), 2.f * (yz - wx),
                    2.f * (xz - wy),       2.f * (yz + wx),       1.f - 2.f * (xx + yy));
            };

            const Matrix3 R = quatToMat(m_rigid_rot);
            const Vector3 rx = R.GetColumn(0), ry = R.GetColumn(1), rz = R.GetColumn(2);
            const Vector3 localTau(rx.dotProduct(tauBody), ry.dotProduct(tauBody), rz.dotProduct(tauBody));
            const Vector3 localW(rx.dotProduct(m_rigid_angvel), ry.dotProduct(m_rigid_angvel), rz.dotProduct(m_rigid_angvel));
            const Vector3 dWLocal = m_rigid_inv_inertia * (localTau - localW.crossProduct(m_rigid_inertia * localW));
            m_rigid_angvel += (R * dWLocal) * m_step_dt;
            const float wSq = m_rigid_angvel.squaredLength();
            if (wSq > 625.0f)
                m_rigid_angvel *= 25.0f * fast_invSqrt(wSq);

            m_rigid_vel += fBody * (m_rigid_inv_mass * m_step_dt);
            m_rigid_cm += m_rigid_vel * m_step_dt;

            const Quaternion wq(0.0f, m_rigid_angvel.x, m_rigid_angvel.y, m_rigid_angvel.z);
            const Quaternion dq = wq * m_rigid_rot;
            m_rigid_rot.w += 0.5f * m_step_dt * dq.w;
            m_rigid_rot.x += 0.5f * m_step_dt * dq.x;
            m_rigid_rot.y += 0.5f * m_step_dt * dq.y;
            m_rigid_rot.z += 0.5f * m_step_dt * dq.z;
            m_rigid_rot.normalise();

            const Matrix3 Rnew = quatToMat(m_rigid_rot);
            for (size_t k = 0; k < nRigid; ++k)
            {
                node_t& n = nodes[m_rigid_nodes[k]];
                const Vector3 rWorld = Rnew * m_rigid_local_offsets[k];
                n.RelPosition = m_rigid_cm + rWorld;
                n.AbsPosition = origin + n.RelPosition;
                n.Velocity = m_rigid_vel + m_rigid_angvel.crossProduct(rWorld);

                const Vector3& ap = n.AbsPosition;
                if (ap.x < minX) minX = ap.x;
                if (ap.x > maxX) maxX = ap.x;
                if (ap.y < minY) minY = ap.y;
                if (ap.y > maxY) maxY = ap.y;
                if (ap.z < minZ) minZ = ap.z;
                if (ap.z > maxZ) maxZ = ap.z;
            }

            ar_underwater_nodes = underwaterNodes;
            ar_in_water = (underwaterNodes > 0);
            ar_lava_nodes = lavaNodes;
            ar_in_lava = (lavaNodes > 0);
            ar_bounding_box = AxisAlignedBox(
                Vector3(minX - BOUNDING_BOX_PADDING, minY - BOUNDING_BOX_PADDING, minZ - BOUNDING_BOX_PADDING),
                Vector3(maxX + BOUNDING_BOX_PADDING, maxY + BOUNDING_BOX_PADDING, maxZ + BOUNDING_BOX_PADDING));
            return;
        }
    }

    const float dt = m_step_dt;
    for (NodeNum_t i = 0; i < numNodes; i++)
    {
        node_t& n = nodes[i];
        if (!n.nd_no_ground_contact && collisions)
        {
            const Vector3 oripos = n.AbsPosition;
            const bool gContact = collisions->groundCollisionFast(&n, dt);
            bool mContact = false;
            if (hasSafeBox && __builtin_expect(
                    oripos.x < safeMin.x || oripos.x > safeMax.x ||
                    oripos.y < safeMin.y || oripos.y > safeMax.y ||
                    oripos.z < safeMin.z || oripos.z > safeMax.z, 0))
            {
                hasSafeBox = false;
                skipStatic = false;
                m_skip_static_collisions = false;
                staticMaxY = 1e30f;
                m_static_max_y = 1e30f;
            }
            if (!skipStatic && oripos.y <= staticMaxY)
                mContact = collisions->nodeCollision(&n, dt);
            n.nd_has_ground_contact = (gContact || mContact);
            const bool wasDmg = n.nd_damaged;
            if (__builtin_expect(mContact, 0) && n.Velocity.squaredLength() > 48.0f)
                n.nd_damaged = true;
            if (__builtin_expect(gContact || mContact, 0) && !n.nd_tyre_node && !n.nd_rim_node && !n.nd_cinecam_node)
            {
                const bool softGroundOnly = (!mContact && IsSoftNonAbrasiveGround(n.nd_last_collision_gm));
                if (!softGroundOnly)
                {
                    const float vSqC = n.Velocity.squaredLength();
                    if (vSqC > 0.14f)
                    {
                        const float spd = approx_sqrt(vSqC);
                        float scrAdd = Math::Clamp((spd - 0.30f) * (mContact ? 7.2f : 2.6f) * dt, 0.0f, 0.10f);
                        if (mContact && n.nd_scrape < 0.12f)
                            scrAdd = std::max(scrAdd, 0.045f);
                        if (scrAdd > 1e-5f)
                        {
                            n.nd_scrape = std::min(1.0f, n.nd_scrape + scrAdd);
                            const float stampRad = Math::Clamp(0.22f + (spd - 1.0f) * 0.015f, 0.22f, 0.38f);
                            RecordLocalScrape(static_cast<NodeNum_t>(i), n.AbsPosition, n.Velocity, scrAdd * 1.45f, stampRad);
                        }
                        const bool canSpark = mContact || IsSparkingGround(n.nd_last_collision_gm);
                        const bool wantGlass = (!wasDmg && n.nd_damaged);
                        const bool wantMetal = canSpark && (vSqC > 24.0f);
                        const bool wantDebris = (mContact && vSqC > 7.5f);
                        if ((wantMetal || wantDebris || wantGlass) && ar_spark_events.size() < 20)
                        {
                            const uint8_t kind = wantGlass ? 2u : (wantMetal ? 0u : 1u);
                            ar_spark_events.push_back({n.AbsPosition, n.Velocity, Math::Clamp((spd - 2.4f) * 0.10f, 0.20f, 1.0f), kind});
                        }
                    }
                }
            }
            if (__builtin_expect(n.nd_has_ground_contact || n.nd_has_mesh_contact, 0))
                n.RelPosition += n.AbsPosition - oripos;
        }

        const float invMass = n.inv_mass;
        if (__builtin_expect(i == camNode, 0))
            m_camera_gforces_accu += n.Forces * invMass;

        if (__builtin_expect(!n.nd_immovable, 1))
        {
            Vector3 dv = n.Forces * (invMass * dt);
            if (__builtin_expect(!std::isfinite(dv.x) || !std::isfinite(dv.y) || !std::isfinite(dv.z), 0))
            {
                dv = Vector3::ZERO;
            }
            else
            {
                // Per-substep delta-v guard (45 m/s in 0.5ms = 9,000 G): invisible to normal driving and
                // 300 km/h head-on crashes, while making mod-beam/contact runaway spikes mathematically impossible.
                constexpr float MAX_DV_SQ = 45.0f * 45.0f;
                const float dvSq = dv.squaredLength();
                if (__builtin_expect(dvSq > MAX_DV_SQ, 0))
                    dv *= 45.0f * fast_invSqrt(dvSq);
            }
            n.Velocity += dv;
            // Bleed extreme super-sonic numerical spin velocities (> 165 m/s = 594 km/h) so a snagged/damaged
            // mod vehicle can never gain infinite momentum and launch into orbit.
            const float postVSq = n.Velocity.squaredLength();
            if (__builtin_expect(postVSq > 165.0f * 165.0f, 0))
            {
                if (!std::isfinite(postVSq))
                    n.Velocity = Vector3::ZERO;
                else
                    n.Velocity *= std::max(0.88f, 165.0f * fast_invSqrt(postVSq));
            }
            n.RelPosition += n.Velocity * dt;
            n.AbsPosition = origin + n.RelPosition;
        }

        // Fused AABB update on the already-loaded L1 cache line!
        const Vector3& ap = n.AbsPosition;
        if (ap.x < minX) minX = ap.x;
        if (ap.x > maxX) maxX = ap.x;
        if (ap.y < minY) minY = ap.y;
        if (ap.y > maxY) maxY = ap.y;
        if (ap.z < minZ) minZ = ap.z;
        if (ap.z > maxZ) maxZ = ap.z;

        n.Forces = Vector3(0.0f, n.mass * gravity, 0.0f);

        const float vSq = n.Velocity.squaredLength();
        if (__builtin_expect(vSq > MAX_SPEED_SQ && !ar_ongoing_reset, 0))
        {
            SoftReset();
            return;
        }

        if (hasFusedrag)
        {
            n.Forces += fusedrag;
        }
        else if (aeroDrag && vSq > 1e-6f)
        {
            const Real approx_speed = approx_sqrt(vSq);
            const Real defdragxspeed = nodeDefaultDrag * approx_speed;
            Vector3 drag = -defdragxspeed * n.Velocity;
            if (!ar_simplified_physics && vSq > 0.25f)
            {
                const Real maxtur = defdragxspeed * approx_speed * 0.005f;
                drag += maxtur * Vector3(frand_11(), frand_11(), frand_11());
            }
            n.Forces += drag;
        }
        if (windy)
            n.Forces += gust;

        // Authentic upstream Rigs of Rods water buoyancy & hydrodynamic drag (ActorForcesEuler.cpp:1675-1691)
        if (hasWater && ap.y < waterLine + 0.055f)
        {
            const float waveY = waterLine + 0.05f * std::sin(ap.x * 0.16f + waterTime * 1.4f) * std::cos(ap.z * 0.14f + waterTime * 1.1f);
            if (ap.y < waveY)
            {
                n.nd_under_water = true;
                underwaterNodes++;
                const float depth = waveY - ap.y;
                const float subm = Math::Clamp(depth * 4.0f, 0.0f, 1.0f);
                const Real approx_speed = approx_sqrt(vSq);
                // Turbulent + viscous water drag
                n.Forces -= ((DEFAULT_WATERDRAG * approx_speed + 12.0f) * subm) * n.Velocity;
                // Authentic RoR node buoyancy (dry_mass/15 or 'b' 10000N + tire air displacement)
                float buoyForce = n.buoyancy;
                if (n.nd_tyre_node)
                    buoyForce += n.mass * 4.5f;
                n.Forces.y += buoyForce * subm;
            }
            else
            {
                n.nd_under_water = false;
            }
        }
        else
        {
            n.nd_under_water = false;
        }

        n.nd_in_lava = false;
        if (__builtin_expect(hasLava && ap.y < lavaMaxY, 0))
        {
            float lavaY = 0.0f;
            if (collisions->sampleLavaSurface(ap.x, ap.z, lavaY) && ap.y < lavaY)
            {
                n.nd_in_lava = true;
                lavaNodes++;
                if (lavaGm) n.nd_last_collision_gm = lavaGm;
                const float subm = Math::Clamp((lavaY - ap.y) * 2.5f, 0.0f, 1.0f);
                const Real approx_speed = approx_sqrt(vSq);
                n.Forces -= n.Velocity * (n.mass * (16.0f + 10.0f * approx_speed) * subm);
                n.Forces.y += n.mass * (-gravity) * 0.52f * subm;
            }
        }
        else if (__builtin_expect(n.nd_has_ground_contact && n.nd_last_collision_gm && n.nd_last_collision_gm->is_lava, 0))
        {
            n.nd_in_lava = true;
            lavaNodes++;
        }
    }
    ar_underwater_nodes = underwaterNodes;
    ar_in_water = (underwaterNodes > 0);
    ar_lava_nodes = lavaNodes;
    ar_in_lava = (lavaNodes > 0);

    if (numNodes > 0)
    {
        ar_bounding_box = AxisAlignedBox(
            Vector3(minX - BOUNDING_BOX_PADDING, minY - BOUNDING_BOX_PADDING, minZ - BOUNDING_BOX_PADDING),
            Vector3(maxX + BOUNDING_BOX_PADDING, maxY + BOUNDING_BOX_PADDING, maxZ + BOUNDING_BOX_PADDING));
    }
    else
    {
        ar_bounding_box = AxisAlignedBox::BOX_NULL;
    }
}

float Actor::EstimateTopSpeedKmh() const
{
    float radius = 0.0f;
    int driven = 0;
    for (int i = 0; i < ar_num_wheels; ++i)
        if (ar_wheels[i].wh_propulsed != WheelPropulsion::NONE && ar_wheels[i].wh_radius > 0.02f)
        {
            radius += ar_wheels[i].wh_radius;
            ++driven;
        }
    if (!ar_engine || driven == 0) return 0.0f;
    radius /= static_cast<float>(driven);

    // The rolling losses are measured on the built-in cars, the drag is the one of the simulation.
    const float w = m_fusealge_width;
    const float aero = m_has_fusedrag ? 0.5f * 1.225f * (0.5f * w * w) : DEFAULT_DRAG * static_cast<float>(ar_num_nodes);
    float best = 0.0f;
    for (int gear = 1; gear <= ar_engine->getNumGears(); ++gear)
    {
        const float ratio = ar_engine->getGearRatio(gear) * ar_engine->getDiffRatio();
        if (ratio <= 0.0f) continue;
        for (float rpm = ar_engine->getIdleRPM(); rpm <= ar_engine->getShiftUpRPM() * 1.08f; rpm += 25.0f)
        {
            const float v = rpm / ratio * 0.10472f * radius;
            const float pull = 0.95f * ar_engine->getEnginePower(rpm) * ratio / radius;
            // The boost is not known at a standstill: a turbo engine is taken to be limited by its gears.
            if (ar_engine->isNewTurbo() || pull >= aero * v * v + ar_total_mass * (0.1f + 0.006f * v))
                best = std::max(best, v);
        }
    }
    best *= 3.6f;
    return ar_sl_enabled ? std::min(best, GetSpeedLimitKmh()) : best;
}

void Actor::CalcFuseDrag()
{
    if (m_has_fusedrag && m_fusealge_front && m_fusealge_back && m_fusealge_width > 0.0f && ar_num_nodes > 0)
    {
        Vector3 wind = -m_fusealge_front->Velocity;
        float wspeed = wind.length();
        if (wspeed < 1e-4f)
        {
            ar_fusedrag = Vector3::ZERO;
            return;
        }
        Vector3 axis = m_fusealge_front->RelPosition - m_fusealge_back->RelPosition;
        float s = axis.length() * m_fusealge_width;
        float aoa = 0.0f;
        if (!axis.isZeroLength())
        {
            float cosA = Math::Clamp(axis.normalisedCopy().dotProduct(wind / wspeed), -1.0f, 1.0f);
            aoa = std::acos(cosA);
        }
        // Symmetric NACA0009 airfoil drag polar approximation (cd0 ~ 0.0052, peak ~ 1.4 at 90 deg)
        float sinA = std::sin(aoa);
        float cx = 0.0052f + 1.4f * sinA * sinA;

        float altitude = std::max(0.0f, m_fusealge_front->AbsPosition.y);
        float airpressure = 101325.0f * approx_pow(std::max(0.01f, 1.0f - 0.0065f * altitude / 288.1f), 5.24947f);
        float airdensity = airpressure * 0.0000120896f;

        ar_fusedrag = ((cx * s + m_fusealge_width * m_fusealge_width * 0.5f) * 0.5f * airdensity * wspeed / static_cast<float>(ar_num_nodes)) * wind;
    }
    else
    {
        ar_fusedrag = Vector3::ZERO;
    }
}

int Actor::GetInterAxleCount() const
{
    return m_num_axle_diffs - int(m_transfer_case && m_transfer_case->tr_ax_2 >= 0);
}

void Actor::CycleDifferentials(bool between_axles)
{
    const int count = between_axles ? GetInterAxleCount() : m_num_wheel_diffs;
    for (int i = 0; i < count; ++i)
        (between_axles ? m_axle_diffs[i] : m_wheel_diffs[i])->ToggleDifferentialMode();
}

bool Actor::CanToggleTransferMode() const
{
    return ar_engine && m_transfer_case && m_transfer_case->tr_2wd && m_transfer_case->tr_ax_2 >= 0;
}

bool Actor::CanToggleTransferRange() const
{
    return ar_engine && m_transfer_case && m_transfer_case->tr_gear_ratios.size() > 1 &&
           (m_transfer_case->tr_4wd_mode || m_transfer_case->tr_2wd_lo);
}

void Actor::ApplyTransferDrive()
{
    for (int i = 0; i < ar_num_wheels; ++i) ar_wheels[i].wh_propulsed = WheelPropulsion::NONE;
    auto driveAxle = [&](int axle) {
        const auto& diff = *m_wheel_diffs[axle];
        ar_wheels[diff.di_idx_1].wh_propulsed = WheelPropulsion::FORWARD;
        ar_wheels[diff.di_idx_2].wh_propulsed = WheelPropulsion::FORWARD;
    };
    driveAxle(m_transfer_case->tr_ax_1);
    if (m_transfer_case->tr_4wd_mode) driveAxle(m_transfer_case->tr_ax_2);
    m_num_proped_wheels = 0;
    for (int i = 0; i < ar_num_wheels; ++i)
        if (ar_wheels[i].wh_propulsed != WheelPropulsion::NONE) m_proped_wheel_pairs[m_num_proped_wheels++] = i;
}

void Actor::ToggleTractionControl()
{
    if (!CanToggleTractionControl()) return;
    tc_mode = !tc_mode;
}

void Actor::ToggleAntiLockBrake()
{
    if (!CanToggleAntiLockBrake()) return;
    alb_mode = !alb_mode;
    if (alb_mode && alb_ratio <= 1.0f)
    {
        alb_ratio = 3.5f;
        alb_minspeed = 12.0f / 3.6f;
        alb_pulse_time = 1.0f / 1500.0f;
    }
}

void Actor::ToggleTransferMode()
{
    if (!CanToggleTransferMode()) return;
    auto& tc = *m_transfer_case;
    if (tc.tr_4wd_mode && !tc.tr_2wd_lo && tc.tr_gear_ratios.front() != 1.f)
    {
        auto& ratios = tc.tr_gear_ratios;
        std::rotate(ratios.begin(), std::find(ratios.begin(), ratios.end(), 1.f), ratios.end());
        ar_engine->setTCaseRatio(1.f);
    }
    tc.tr_4wd_mode = !tc.tr_4wd_mode;
    m_axle_diffs[GetInterAxleCount()]->di_delta_rotation = 0.f;
    ApplyTransferDrive();
}

void Actor::ToggleTransferRange()
{
    if (!CanToggleTransferRange()) return;
    auto& ratios = m_transfer_case->tr_gear_ratios;
    std::rotate(ratios.begin(), ratios.begin() + 1, ratios.end());
    ar_engine->setTCaseRatio(ratios.front());
}

void Actor::CalcDifferentials()
{
    if (ar_exploded)
    {
        for (int i = 0; i < ar_num_wheels; i++)
        {
            ar_wheels[i].wh_torque = 0.0f;
            ar_wheels[i].wh_speed = 0.0f;
            ar_wheels[i].wh_avg_speed = 0.0f;
        }
        return;
    }
    if (ar_engine && m_num_proped_wheels > 0)
    {
        float torque = (ar_engine->getTorque() * m_tune_power_mul) / static_cast<float>(m_num_proped_wheels);
        if (m_has_axles_section) torque *= 2.0f;
        for (int i = 0; i < ar_num_wheels; i++)
        {
            if (ar_wheels[i].wh_propulsed != WheelPropulsion::NONE && !ar_wheels[i].wh_is_detached)
                ar_wheels[i].wh_torque += torque;
        }
    }

    const int activeAxleDiffs = GetInterAxleCount() + int(m_transfer_case && m_transfer_case->tr_4wd_mode);
    for (int i = 0; i < activeAxleDiffs; ++i)
    {
        const auto& a = *m_wheel_diffs[m_axle_diffs[i]->di_idx_1];
        const auto& b = *m_wheel_diffs[m_axle_diffs[i]->di_idx_2];
        if (ar_wheels[a.di_idx_1].wh_is_detached && ar_wheels[a.di_idx_2].wh_is_detached)
        {
            ar_wheels[a.di_idx_1].wh_speed = ar_wheels[b.di_idx_1].wh_speed;
            ar_wheels[a.di_idx_2].wh_speed = ar_wheels[b.di_idx_2].wh_speed;
        }
        if (ar_wheels[b.di_idx_1].wh_is_detached && ar_wheels[b.di_idx_2].wh_is_detached)
        {
            ar_wheels[b.di_idx_1].wh_speed = ar_wheels[a.di_idx_1].wh_speed;
            ar_wheels[b.di_idx_2].wh_speed = ar_wheels[a.di_idx_2].wh_speed;
        }
    }
    for (int i = 0; i < m_num_wheel_diffs; i++)
    {
        wheel_t* axle_wheels[2] = {&ar_wheels[m_wheel_diffs[i]->di_idx_1], &ar_wheels[m_wheel_diffs[i]->di_idx_2]};
        if (axle_wheels[0]->wh_is_detached) axle_wheels[0]->wh_speed = axle_wheels[1]->wh_speed;
        if (axle_wheels[1]->wh_is_detached) axle_wheels[1]->wh_speed = axle_wheels[0]->wh_speed;
    }

    for (int i = 0; i < activeAxleDiffs; i++)
    {
        int a_1 = m_axle_diffs[i]->di_idx_1;
        int a_2 = m_axle_diffs[i]->di_idx_2;
        DifferentialData diff_data = {
            {(ar_wheels[m_wheel_diffs[a_1]->di_idx_1].wh_speed + ar_wheels[m_wheel_diffs[a_1]->di_idx_2].wh_speed) * 0.5f,
             (ar_wheels[m_wheel_diffs[a_2]->di_idx_1].wh_speed + ar_wheels[m_wheel_diffs[a_2]->di_idx_2].wh_speed) * 0.5f},
            m_axle_diffs[i]->di_delta_rotation,
            {0.0f, 0.0f},
            ar_wheels[m_wheel_diffs[a_1]->di_idx_1].wh_torque + ar_wheels[m_wheel_diffs[a_1]->di_idx_2].wh_torque +
            ar_wheels[m_wheel_diffs[a_2]->di_idx_1].wh_torque + ar_wheels[m_wheel_diffs[a_2]->di_idx_2].wh_torque,
            m_step_dt
        };
        m_axle_diffs[i]->CalcAxleTorque(diff_data);
        m_axle_diffs[i]->di_delta_rotation = diff_data.delta_rotation;
        ar_wheels[m_wheel_diffs[a_1]->di_idx_1].wh_torque = diff_data.out_torque[0] * 0.5f;
        ar_wheels[m_wheel_diffs[a_1]->di_idx_2].wh_torque = diff_data.out_torque[0] * 0.5f;
        ar_wheels[m_wheel_diffs[a_2]->di_idx_1].wh_torque = diff_data.out_torque[1] * 0.5f;
        ar_wheels[m_wheel_diffs[a_2]->di_idx_2].wh_torque = diff_data.out_torque[1] * 0.5f;
    }

    for (int i = 0; i < m_num_wheel_diffs; i++)
    {
        wheel_t* axle_wheels[2] = {&ar_wheels[m_wheel_diffs[i]->di_idx_1], &ar_wheels[m_wheel_diffs[i]->di_idx_2]};
        DifferentialData diff_data = {
            {axle_wheels[0]->wh_speed, axle_wheels[1]->wh_speed},
            m_wheel_diffs[i]->di_delta_rotation,
            {0.0f, 0.0f},
            axle_wheels[0]->wh_torque + axle_wheels[1]->wh_torque,
            m_step_dt,
            std::min(axle_wheels[0]->wh_mass * axle_wheels[0]->wh_radius, axle_wheels[1]->wh_mass * axle_wheels[1]->wh_radius)
        };
        m_wheel_diffs[i]->CalcAxleTorque(diff_data);
        m_wheel_diffs[i]->di_delta_rotation = diff_data.delta_rotation;
        ar_wheels[m_wheel_diffs[i]->di_idx_1].wh_torque = diff_data.out_torque[0];
        ar_wheels[m_wheel_diffs[i]->di_idx_2].wh_torque = diff_data.out_torque[1];
    }
}

// Deep snow: a wheel rolling through fresh snow has to push the snow ahead of it down and aside.
// Its tread nodes cannot feel that (at the contact patch a rolling tyre stands still on the
// ground), so the wheel as a whole gets a force against its hub's horizontal motion, in
// proportion to the height of snow in front of it (from the tyre bottom / packed floor up to the
// snow top) and the tyre width. In a rut the snow ahead is already packed, so following tracks is
// easy; the belly / bumpers plough through node contacts in Collisions::groundCollision.
void Actor::CalcSnowResistance(Collisions* collisions)
{
    if (!collisions || !collisions->snowField().active() || ar_num_wheels <= 0)
        return;
    for (int i = 0; i < ar_num_wheels; i++)
    {
        wheel_t& w = ar_wheels[i];
        if (w.wh_is_detached || w.wh_num_nodes <= 0 || !w.wh_axis_node_0 || !w.wh_axis_node_1)
            continue;
        const Vector3 hub = (w.wh_axis_node_0->AbsPosition + w.wh_axis_node_1->AbsPosition) * 0.5f;
        const Vector3 vel = (w.wh_axis_node_0->Velocity + w.wh_axis_node_1->Velocity) * 0.5f;
        const float sp = std::sqrt(vel.x * vel.x + vel.z * vel.z);
        if (sp < 0.05f)
            continue;
        const float dx = vel.x / sp, dz = vel.z / sp;
        const float r = std::max(w.wh_radius, 0.15f);
        float ground, freshTop, top, floorY;
        if (!collisions->snowAt(hub.x + dx * r * 1.25f, hub.z + dz * r * 1.25f, ground, freshTop, top, floorY))
            continue;

        const float bottom = std::max(hub.y - r, floorY);
        const float h = std::clamp(top - bottom, 0.0f, 2.0f * r);
        if (h <= 0.005f)
            continue;
        const float width = std::clamp(w.wh_phys_width > 0.04f ? w.wh_phys_width : 0.2f, 0.1f, 0.8f);
        float force = Collisions::SNOW_WHEEL_K * h * h * width * (0.6f + 0.06f * std::min(sp, 25.0f)) * std::min(sp / 0.5f, 1.0f);
        // Applied at the hub (axle nodes): a clean push against the wheel's travel. On the tread
        // nodes it fights the tyre contact model and acts like a brake.
        node_t* a0 = w.wh_axis_node_0;
        node_t* a1 = w.wh_axis_node_1;
        const float mass = a0->mass + a1->mass;
        if (mass <= 0.0f)
            continue;
        force = std::min(force, 0.5f * sp * mass / std::max(m_step_dt, 1e-5f));   // never reverses it
        const float fx = dx * force * 0.5f, fz = dz * force * 0.5f;
        a0->Forces.x -= fx; a0->Forces.z -= fz;
        a1->Forces.x -= fx; a1->Forces.z -= fz;
    }
}

// Mud: a wheel sinks until its footprint carries the load, has to press a rut in front of it, and pushes itself along by
// what the tread can shear off. Spinning, it throws the mud out from under itself and digs down to the hard bottom, where
// the ordinary tyre contact takes over. A track that was driven before is lower, so following it costs less.
void Actor::CalcMudWheels(Collisions* collisions)
{
    if (!collisions || !collisions->isMudSoft())
    {
        // The map or the season changed with a wheel in it.
        if (m_mud_tick != 0)
            for (int i = 0; i < ar_num_wheels; i++) ar_wheels[i].wh_mud = ar_wheels[i].wh_mud_slip = 0.f;
        m_mud_tick = 0;
        return;
    }
    const float dt = std::max(m_step_dt, 1e-5f);
    ++m_mud_tick;
    for (int i = 0; i < ar_num_wheels; i++)
    {
        wheel_t& w = ar_wheels[i];
        w.wh_mud = w.wh_mud_slip = 0.f;
        if (w.wh_is_detached || w.wh_num_nodes <= 0 || !w.wh_axis_node_0 || !w.wh_axis_node_1)
            continue;
        node_t* a0 = w.wh_axis_node_0;
        node_t* a1 = w.wh_axis_node_1;
        const Vector3 hub = (a0->AbsPosition + a1->AbsPosition) * 0.5f;
        const Vector3 vel = (a0->Velocity + a1->Velocity) * 0.5f;
        const float r = std::max(w.wh_radius, 0.12f);
        float ground, fresh, top, floorY;
        const float bottom = hub.y - r;
        if (!collisions->mudAt(hub.x, hub.z, ground, fresh, top, floorY) || bottom >= fresh)
        {
            w.wh_mud_dug = 0.f;
            w.wh_mud_bed = -1e9f;
            continue;
        }

        const Vector3 axle = (a1->AbsPosition - a0->AbsPosition).normalisedCopy();
        Vector3 ahead(-axle.z, 0.f, axle.x);        // the way the wheel points
        if (ahead.normalise() < 0.3f)
            continue;                               // lies on its side
        const Vector3 side(ahead.z, 0.f, -ahead.x);

        // Spin about the axle: positive drives it along `ahead`.
        float spin = 0.f;
        for (int j = 0; j < w.wh_num_nodes; ++j)
        {
            const Vector3 arm = w.wh_nodes[j]->AbsPosition - hub;
            const Vector3 tangent = axle.crossProduct(arm);
            const float sq = tangent.squaredLength();
            if (sq > 1e-4f) spin += tangent.dotProduct(w.wh_nodes[j]->Velocity - vel) / sq;
        }
        spin /= w.wh_num_nodes;
        const float tread = spin * r;               // m/s
        const float along = vel.dotProduct(ahead), across = vel.dotProduct(side);
        const float sp = std::sqrt(along * along + across * across);
        const float slipAlong = along - tread;      // of the footprint over the ground
        const float slip = std::sqrt(slipAlong * slipAlong + across * across);
        const Vector3 way = sp > 0.3f ? Vector3(vel.x, 0.f, vel.z) / sp : ahead * (tread < 0.f ? -1.f : 1.f);

        const float width = std::clamp(w.wh_phys_width > 0.04f ? w.wh_phys_width : 0.2f, 0.08f, 0.8f);
        const float in = std::clamp(top - bottom, 0.f, 2.f * r);
        const float print = std::min(2.f * std::sqrt(2.f * r * in + 4e-4f), 2.f * r) * width;   // m2
        const float excess = std::max(0.f, std::fabs(tread) - std::fabs(along));
        const float firm = Collisions::mudFirmness(hub.x, hub.z);

        // 1. The rut it has to press, and what carries it: the mud gives way for good under more than it can bear, creeps
        // away under a wheel that stands, and is as high as before where the wheel rolls on to. Spun, it is stirred soft.
        float g2, f2, t2, b2;
        const bool more = collisions->mudAt(hub.x + way.x * r * 1.15f, hub.z + way.z * r * 1.15f, g2, f2, t2, b2);
        const float wall = more ? std::clamp(t2 - bottom, 0.f, 2.f * r) : 0.f;
        const float mass = a0->mass + a1->mass;
        float lift = 0.f;
        if (in > 0.f)
        {
            const float bears = Collisions::MUD_BEARING * firm * print * (1.f + 0.07f * std::min(sp, 25.f)) / (1.f + 0.30f * std::min(excess, 12.f));
            const float stiff = std::min(bears / 0.03f, 0.02f * mass / (dt * dt));
            if (w.wh_mud_bed < bottom - 0.3f || w.wh_mud_bed > fresh) w.wh_mud_bed = top;
            if (more) w.wh_mud_bed += (t2 - w.wh_mud_bed) * std::min(1.f, sp * dt / std::max(0.15f, std::sqrt(2.f * r * in)));
            w.wh_mud_bed = std::min(w.wh_mud_bed, bottom + bears / stiff);
            lift = std::clamp(stiff * (w.wh_mud_bed - bottom) - 0.5f * std::sqrt(stiff * mass) * vel.y, 0.f, bears);
            w.wh_mud_bed -= Collisions::MUD_CREEP * lift / bears * dt;
        }
        else
            w.wh_mud_bed = top;
        Vector3 force(0.f, lift, 0.f);
        if (sp > 0.02f)
        {
            float hold = Collisions::MUD_BEARING * 0.62f * width * wall * (1.f + 0.045f * std::min(sp, 30.f))
                       + 1500.f * in * r * (1.f + 0.25f * std::min(sp, 30.f));
            hold *= std::min(sp / 0.25f, 1.f);
            hold = std::min(hold, 0.4f * sp * mass / dt);       // never pushes it back
            force -= Vector3(vel.x, 0.f, vel.z) * (hold / sp);
            const float push = std::min(Collisions::MUD_BEARING * 0.30f * in * r * std::min(std::fabs(across) / 0.4f, 1.f), 0.4f * std::fabs(across) * mass / dt);
            force -= side * (across < 0.f ? -push : push);
        }

        // 3. The tread shears the mud: this is all that drives, brakes and steers it here.
        const float grip = (Collisions::MUD_COHESION * firm * print + 0.10f * lift) * w.wh_nodes[0]->nd_axle_grip * ar_mud_tyres;
        const float pull = grip * slip / (slip + 0.45f);
        float turn = 0.f;                                       // on the rim, along the tread
        if (slip > 1e-3f)
        {
            force -= ahead * (pull * slipAlong / slip) + side * (pull * across / slip);
            turn = pull * slipAlong / slip;
        }
        // Stirring it costs power too.
        const float churn = std::min((900.f + 160.f * std::min(std::fabs(tread), 25.f)) * in * r * 2.f, 4000.f) * std::min(std::fabs(tread) / 0.5f, 1.f);
        turn -= tread < 0.f ? -churn : churn;

        a0->Forces += force * 0.5f;
        a1->Forces += force * 0.5f;
        const float each = turn / w.wh_num_nodes;
        for (int j = 0; j < w.wh_num_nodes; ++j)
        {
            const Vector3 arm = w.wh_nodes[j]->AbsPosition - hub;
            Vector3 tangent = axle.crossProduct(arm);
            if (tangent.normalise() > 1e-3f) w.wh_nodes[j]->Forces += tangent * each;
        }

        w.wh_mud = std::max(in, wall);
        w.wh_mud_slip = slip;

        // 4. The rut stays behind it; a wheel that spins on the spot digs.
        SnowField& field = collisions->mudField();
        if (excess > 0.8f && in > 0.f)
            w.wh_mud_dug += 0.016f * (excess - 0.8f) * dt;
        else
            w.wh_mud_dug = std::max(0.f, w.wh_mud_dug - 0.02f * dt);
        auto lower = [&](float x, float z, float y) {
            // Every point of the field within the print; the walls of the rut lean, so it runs straight at any angle to the grid.
            constexpr float FINE = SnowField::FINE;
            const float half = 0.5f * width, reach = half + FINE;
            float g, f, t, b;
            for (float pz = std::round((z - reach) / FINE) * FINE; pz <= z + reach; pz += FINE)
                for (float px = std::round((x - reach) / FINE) * FINE; px <= x + reach; px += FINE)
                {
                    const float dx = px - x, dz = pz - z;
                    const float edge = std::min(std::min(1.f, (reach - std::fabs(dx * side.x + dz * side.z)) / FINE), (0.32f - std::fabs(dx * ahead.x + dz * ahead.z)) / 0.2f);
                    if (edge <= 0.f || !collisions->mudAt(px, pz, g, f, t, b)) continue;
                    const float to = f - (f - y) * edge;
                    if (to < t) field.press(px, pz, (to - g) / (f - g));
                }
        };
        if (w.wh_mud_dug > 0.012f)
        {
            lower(hub.x, hub.z, top - w.wh_mud_dug);
            w.wh_mud_dug = 0.f;
        }
        if (sp > 0.2f && ((m_mud_tick + i) & 3u) == 0u)
        {
            const float back = 0.5f * std::sqrt(2.f * r * in + 1e-3f) + 0.16f;
            lower(hub.x - way.x * back, hub.z - way.z * back, bottom + 0.01f);
        }
    }
}

void Actor::CutVirtualBeamsForWheel(int wheelIdx)
{
    if (wheelIdx < 0 || wheelIdx >= ar_num_wheels || ar_num_nodes <= 0)
        return;
    const wheel_t& w = ar_wheels[wheelIdx];
    std::vector<uint8_t> inWheel(static_cast<size_t>(ar_num_nodes), 0);
    if (w.wh_axis_node_0 && w.wh_axis_node_0->pos >= 0 && w.wh_axis_node_0->pos < ar_num_nodes)
        inWheel[static_cast<size_t>(w.wh_axis_node_0->pos)] = 1;
    if (w.wh_axis_node_1 && w.wh_axis_node_1->pos >= 0 && w.wh_axis_node_1->pos < ar_num_nodes)
        inWheel[static_cast<size_t>(w.wh_axis_node_1->pos)] = 1;
    for (int j = 0; j < w.wh_num_nodes; ++j)
    {
        if (w.wh_nodes[j] && w.wh_nodes[j]->pos >= 0 && w.wh_nodes[j]->pos < ar_num_nodes)
            inWheel[static_cast<size_t>(w.wh_nodes[j]->pos)] = 1;
    }
    for (int j = 0; j < w.wh_num_rim_nodes; ++j)
    {
        if (w.wh_rim_nodes[j] && w.wh_rim_nodes[j]->pos >= 0 && w.wh_rim_nodes[j]->pos < ar_num_nodes)
            inWheel[static_cast<size_t>(w.wh_rim_nodes[j]->pos)] = 1;
    }
    for (int bi = 0; bi < ar_num_beams; ++bi)
    {
        beam_t& b = ar_beams[bi];
        if (b.bm_disabled || b.bm_type != BEAM_VIRTUAL || !b.p1 || !b.p2)
            continue;
        const int i1 = b.p1->pos;
        const int i2 = b.p2->pos;
        if (i1 < 0 || i1 >= ar_num_nodes || i2 < 0 || i2 >= ar_num_nodes)
            continue;
        if (inWheel[static_cast<size_t>(i1)] != inWheel[static_cast<size_t>(i2)])
        {
            b.bm_broken = true;
            b.bm_disabled = true;
        }
    }
}

void Actor::CheckWheelMounts()
{
    // A pole can drive the hub back into the footwell while the reinforced
    // links are still below their axial breaking load. Measure setback along
    // the cabin, excluding vertical suspension travel and wheel rotation.
    if (ar_wheeldetachers.empty() || ar_initial_node_positions.size() < static_cast<size_t>(ar_num_nodes))
        return;
    const auto& rest = ar_initial_node_positions;
    const auto ref = ar_main_camera_node_pos;
    const Vector3 restDir = (rest[ref] - rest[ar_main_camera_node_dir]).normalisedCopy();
    const Vector3 dir = GetCameraDir();
    for (const auto& wd : ar_wheeldetachers)
    {
        const auto& w = ar_wheels[wd.wd_wheel_id];
        if (wd.wd_detacher_group <= 0 || w.wh_is_detached || !w.wh_axis_node_0 || !w.wh_axis_node_1)
            continue;
        const auto& left = *w.wh_axis_node_0;
        const auto& right = *w.wh_axis_node_1;
        const Vector3 hub = left.RelPosition.midPoint(right.RelPosition) - ar_nodes[ref].RelPosition;
        const Vector3 home = rest[left.pos].midPoint(rest[right.pos]) - rest[ref];
        const float setback = home.dotProduct(restDir) - hub.dotProduct(dir);
        if (std::fabs(setback) < std::max(0.21f, 0.5f * w.wh_radius))
            continue;

        // Only a direct strike on this wheel can shear the mount. The
        // normal reaction is nearly horizontal at a wall, vertical on a
        // landing. Reject secondary chassis flex under the opposite wheel.
        bool struck = false;
        for (int j = 0; j < w.wh_num_nodes; ++j)
        {
            const node_t& node = *w.wh_nodes[j];
            if (!node.nd_has_ground_contact) continue;
            const Vector3& force = node.nd_last_collision_force;
            const float axial = std::fabs(force.dotProduct(dir));
            if (axial > 10000.f && axial > std::fabs(force.y))
            {
                struck = true;
                break;
            }
        }
        if (!struck) continue;

        // Require a simultaneous structural collapse, not just cabin motion.
        // Count only the primary links, never shocks or negative followers.
        int strained = 0;
        float worst = 0.f;
        for (int i = 0; i < ar_num_beams; ++i)
        {
            const auto& b = ar_beams[i];
            if (b.detacher_group != wd.wd_detacher_group || b.bm_disabled || b.bm_broken ||
                b.bm_type != BEAM_NORMAL || b.bounded != NOSHOCK || b.refL <= MIN_BEAM_LENGTH)
                continue;
            const float length = (b.p1->RelPosition - b.p2->RelPosition).length();
            const float strain = std::fabs(length - b.refL) / b.refL;
            if (strain > 0.04f) ++strained;
            worst = std::max(worst, strain);
        }
        if (strained >= 3 && worst > 0.12f)
            BreakDetacherGroup(wd.wd_detacher_group, true);
    }
}

void Actor::BreakDetacherGroup(int group, bool mountSheared)
{
    // Body panels keep the original single-trigger behavior. A wheel must
    // lose three independent links or its mount. A fully disconnected axle
    // is also handled by UpdateWheelConnectivity on the next step.
    if (!mountSheared)
    {
        for (const auto& wd : ar_wheeldetachers)
        {
            if (wd.wd_detacher_group != group)
                continue;
            int broken = 0;
            for (int i = 0; i < ar_num_beams && broken < 3; ++i)
                if (ar_beams[i].detacher_group == group && ar_beams[i].bm_broken)
                    ++broken;
            if (broken < 3) return;
            break;
        }
    }

    m_wheel_connectivity_dirty = true;
    for (int i = 0; i < ar_num_beams; ++i)
    {
        beam_t& b = ar_beams[i];
        if (b.detacher_group == group || b.detacher_group == -group)
        {
            b.bm_broken = true;
            b.bm_disabled = true;
        }
    }
    for (const auto& wd : ar_wheeldetachers)
    {
        if (wd.wd_detacher_group == group)
        {
            ar_wheels[wd.wd_wheel_id].wh_is_detached = true;
            CutVirtualBeamsForWheel(wd.wd_wheel_id);
        }
    }
}

void Actor::UpdateWheelConnectivity()
{
    m_wheel_connectivity_dirty = false;
    if (ar_num_wheels <= 0 || ar_num_nodes < 4 || ar_num_beams <= 0)
        return;

    // Pick a solid chassis root node (camera ref node, fallback 0)
    int root = (ar_main_camera_node_pos >= 0 && ar_main_camera_node_pos < ar_num_nodes)
        ? ar_main_camera_node_pos : 0;

    // Build lightweight adjacency over active non-virtual beams and BFS from chassis root.
    // Runs ONLY on the rare physics tick a beam breaks (zero steady-state overhead).
    std::vector<std::vector<int>> adj(static_cast<size_t>(ar_num_nodes));
    for (int bi = 0; bi < ar_num_beams; ++bi)
    {
        const beam_t& b = ar_beams[bi];
        if (b.bm_disabled || b.bm_broken || b.bm_type == BEAM_VIRTUAL || !b.p1 || !b.p2)
            continue;
        const int u = b.p1->pos;
        const int v = b.p2->pos;
        if (u >= 0 && u < ar_num_nodes && v >= 0 && v < ar_num_nodes && u != v)
        {
            adj[static_cast<size_t>(u)].push_back(v);
            adj[static_cast<size_t>(v)].push_back(u);
        }
    }
    // If the chosen camera node is isolated (e.g. snapped roof camera), fall back to node 0
    if (adj[static_cast<size_t>(root)].empty() && root != 0 && !adj[0].empty())
        root = 0;

    std::vector<uint8_t> visited(static_cast<size_t>(ar_num_nodes), 0);
    std::vector<int> queue;
    queue.reserve(static_cast<size_t>(ar_num_nodes));
    visited[static_cast<size_t>(root)] = 1;
    queue.push_back(root);
    for (size_t head = 0; head < queue.size(); ++head)
    {
        const int cur = queue[head];
        for (int nxt : adj[static_cast<size_t>(cur)])
        {
            if (!visited[static_cast<size_t>(nxt)])
            {
                visited[static_cast<size_t>(nxt)] = 1;
                queue.push_back(nxt);
            }
        }
    }

    for (int i = 0; i < ar_num_wheels; ++i)
    {
        wheel_t& w = ar_wheels[i];
        if (w.wh_is_detached || !w.wh_axis_node_0 || !w.wh_axis_node_1)
            continue;
        const int n0 = w.wh_axis_node_0->pos;
        const int n1 = w.wh_axis_node_1->pos;
        if (n0 < 0 || n0 >= ar_num_nodes || n1 < 0 || n1 >= ar_num_nodes)
            continue;
        if (!visited[static_cast<size_t>(n0)] && !visited[static_cast<size_t>(n1)])
        {
            w.wh_is_detached = true;
            CutVirtualBeamsForWheel(i);
        }
    }
}

void Actor::CalcWheels(bool doUpdate, int num_steps)
{
    tc_timer += m_step_dt;
    alb_timer += m_step_dt;
    if (alb_timer >= alb_pulse_time) { alb_timer = 0.0f; alb_pulse_state = !alb_pulse_state; }
    if (tc_timer >= tc_pulse_time) { tc_timer = 0.0f; tc_pulse_state = !tc_pulse_state; }

    m_antilockbrake = false;
    m_tractioncontrol = false;
    ar_wheel_spin = 0.0f;
    ar_wheel_speed = 0.0f;
    if (ar_exploded)
        return;

    CheckWheelMounts();
    Vector3 dirVec = GetDirection();

    for (int i = 0; i < ar_num_wheels; i++)
    {
        if (doUpdate)
        {
            ar_wheels[i].debug_rpm = 0.0f;
            ar_wheels[i].debug_torque = 0.0f;
            ar_wheels[i].debug_vel = Vector3::ZERO;
            ar_wheels[i].debug_slip = Vector3::ZERO;
            ar_wheels[i].debug_force = Vector3::ZERO;
            ar_wheels[i].debug_scaled_cforce = Vector3::ZERO;
        }
        if (ar_wheels[i].wh_num_nodes <= 0 || !ar_wheels[i].wh_axis_node_0 || !ar_wheels[i].wh_axis_node_1)
            continue;

        Vector3 axisRaw = ar_wheels[i].wh_axis_node_1->RelPosition - ar_wheels[i].wh_axis_node_0->RelPosition;
        float axisLen = axisRaw.length();

        if (m_wheel_connectivity_dirty)
            UpdateWheelConnectivity();

        // Detect physically sheared hub / torn axle half-shaft (mod vehicles without explicit detacher_group):
        // Compare live axis length against TRUE physical hub width (wh_phys_width, NOT normalized wh_width=1.0!)
        // so narrow flexbodywheels/wheels2 (< 0.42m wide) NEVER falsely detach!
        bool hubSheared = (axisLen < 0.04f);
        const float refHubWidth = (ar_wheels[i].wh_phys_width > 0.04f) ? ar_wheels[i].wh_phys_width : ar_wheels[i].wh_width;
        if (!hubSheared && refHubWidth > 0.06f &&
            (axisLen < refHubWidth * 0.42f || axisLen > refHubWidth * 1.85f))
        {
            hubSheared = true;
        }
        if (hubSheared && !ar_wheels[i].wh_is_detached)
        {
            ar_wheels[i].wh_is_detached = true;
            CutVirtualBeamsForWheel(i);
        }

        if (ar_wheels[i].wh_is_detached || axisLen < 0.04f)
        {
            // Detached or sheared-hub wheel: cut engine torque & let cleanly detached wheels roll freely!
            ar_wheels[i].wh_torque = 0.0f;
            ar_wheels[i].wh_last_torque = 0.0f;
            ar_wheels[i].wh_last_retorque = 0.0f;
            const bool crushedHub = ar_exploded || (axisLen < 0.04f) || (refHubWidth > 0.06f && axisLen < refHubWidth * 0.42f);
            const float spinDamp = crushedHub ? 3.2f : 0.22f;
            const float speedDecay = crushedHub ? 0.988f : 0.9992f;
            ar_wheels[i].wh_speed *= speedDecay;
            ar_wheels[i].wh_avg_speed *= speedDecay;
            if (axisLen >= 0.01f)
            {
                const Vector3 dAxis = axisRaw / axisLen;
                for (int j = 0; j < ar_wheels[i].wh_num_nodes; j++)
                {
                    node_t* outer_node = ar_wheels[i].wh_nodes[j];
                    node_t* inner_node = (j % 2) ? ar_wheels[i].wh_axis_node_1 : ar_wheels[i].wh_axis_node_0;
                    Vector3 rad = outer_node->RelPosition - inner_node->RelPosition;
                    float rl = rad.length();
                    if (rl > 1e-4f)
                    {
                        Vector3 dDir = dAxis.crossProduct(rad) * (1.0f / rl);
                        float vTan = (outer_node->Velocity - inner_node->Velocity).dotProduct(dDir);
                        const Vector3 dampVec = dDir * (outer_node->mass * vTan * (spinDamp / (1.0f + spinDamp * m_step_dt)));
                        outer_node->Forces -= dampVec;
                        inner_node->Forces += dampVec;
                    }
                }
            }
            continue;
        }

        const Vector3 axis = axisRaw / axisLen;
        float relspeed = ar_nodes[0].Velocity.dotProduct(dirVec);
        float curspeed = std::fabs(relspeed);
        float wheel_slip = std::fabs(ar_wheels[i].wh_speed - relspeed) / std::max(1.0f, curspeed);

        // High-speed steering-knuckle yaw shimmy damper (pure Newton's 3rd Law force couple on wheel axis nodes):
        // Eliminates violent FWD / high-speed wheel hop & steering wobble during 60+ km/h turns without slowing steering!
        // Skip on two-wheelers: their dedicated steering damper shocks + BikeRider handle fork damping cleanly without phase lag.
        if (!m_bike.on && curspeed > 4.5f && m_step_dt > 1e-6f && ar_num_nodes > 2)
        {
            const Vector3 upVec = GetUp();
            Vector3 yawDir = upVec.crossProduct(axis);
            const float ydLen = yawDir.normalise();
            if (ydLen > 0.25f)
            {
                float chassisYawRate = 0.0f;
                const int nF = (ar_main_camera_node_pos >= 0 && ar_main_camera_node_pos < ar_num_nodes) ? ar_main_camera_node_pos : 0;
                const int nB = (ar_main_camera_node_dir >= 0 && ar_main_camera_node_dir < ar_num_nodes && ar_main_camera_node_dir != nF) ? ar_main_camera_node_dir : 1;
                const Vector3 dCh = ar_nodes[nF].RelPosition - ar_nodes[nB].RelPosition;
                const float dChLen = dCh.length();
                if (dChLen > 0.25f)
                {
                    Vector3 rCh = dCh.crossProduct(upVec);
                    if (rCh.normalise() > 0.25f)
                        chassisYawRate = -(ar_nodes[nF].Velocity - ar_nodes[nB].Velocity).dotProduct(rCh) / dChLen;
                }
                const Vector3 vAxRel = ar_wheels[i].wh_axis_node_1->Velocity - ar_wheels[i].wh_axis_node_0->Velocity;
                const float vShimmy = vAxRel.dotProduct(yawDir) - chassisYawRate * axisLen;
                const float speedBlend = Math::Clamp((curspeed - 4.5f) / 11.0f, 0.0f, 1.0f);
                const float m0 = std::max(1.0f, ar_wheels[i].wh_axis_node_0->mass);
                const float m1 = std::max(1.0f, ar_wheels[i].wh_axis_node_1->mass);
                const float mEff = (m0 * m1) / (m0 + m1);
                // Safe viscous couple rate (well below explicit Euler stability ceiling 0.5 * mEff / dt)
                const float cShimmy = speedBlend * (0.14f * mEff / m_step_dt);
                const float fShimmy = Math::Clamp(cShimmy * vShimmy, -0.22f * mEff * std::fabs(vShimmy) / m_step_dt, 0.22f * mEff * std::fabs(vShimmy) / m_step_dt);
                const Vector3 fCouple = yawDir * fShimmy;
                ar_wheels[i].wh_axis_node_0->Forces += fCouple;
                ar_wheels[i].wh_axis_node_1->Forces -= fCouple;
            }
        }

        const float curThrottle = ar_engine ? ar_engine->getAcc() : 0.0f;
        const bool severelyWreckedIdle = (curThrottle < 0.02f) &&
            (ar_radiator_damage > 0.45f || ar_engine_damage > 0.50f || IsWheelShredded(i) ||
             (GetUp().y < 0.35f) || (curspeed < 2.2f && std::fabs(ar_wheels[i].wh_speed) > 2.6f));
        // Detect perched / airborne wheel spinning freely on a stationary or damaged vehicle with no gas!
        bool wheelHasTerrainGround = false;
        for (int j = 0; j < ar_wheels[i].wh_num_nodes; ++j)
        {
            const node_t* wn = ar_wheels[i].wh_nodes[j];
            if (wn && (wn->nd_has_ground_contact || (wn->nd_has_mesh_contact && wn->nd_last_collision_gm != &ar_submesh_ground_model)))
            {
                wheelHasTerrainGround = true;
                break;
            }
        }
        const bool perchedIdleSpin = (curThrottle < 0.02f) && (curspeed < 1.8f) &&
            (!wheelHasTerrainGround || ar_wheels[i].debug_force.length() < 320.0f) &&
            (std::fabs(ar_wheels[i].wh_speed) > 1.2f);
        // Cut residual automatic idle creep torque when:
        // 1) Foot brake is held with no throttle on a stopped/crawling car, OR
        // 2) Vehicle suffered a heavy wreck / rollover / shredded tyre and driver is NOT pressing gas, OR
        // 3) One wheel is perched/airborne on a bump/rock while stationary with no throttle (prevents endless free-spin + smoke!).
        if ((ar_brake > 0.20f && curThrottle < 0.05f && curspeed < 2.0f) || severelyWreckedIdle || perchedIdleSpin)
        {
            ar_wheels[i].wh_torque = 0.0f;
        }
        // Guard against runaway high-RPM wheel spin (> 120 m/s ~ 432 km/h tangential)
        if (std::fabs(ar_wheels[i].wh_speed) > 120.0f)
        {
            if (ar_wheels[i].wh_torque * ar_wheels[i].wh_speed > 0.0f)
                ar_wheels[i].wh_torque = 0.0f;
        }

        if (tc_mode && std::fabs(ar_wheels[i].wh_torque) > 0.0f && std::fabs(ar_wheels[i].wh_speed) > curspeed &&
            (tc_slip_floor > 0.0f ? std::fabs(ar_wheels[i].wh_speed) - curspeed > tc_wheelslip_constant * (curspeed + tc_slip_floor) : wheel_slip > tc_wheelslip_constant))
        {
            if (tc_pulse_state)
                ar_wheels[i].wh_tc_coef = std::pow((curspeed + tc_slip_floor) / std::max(0.01f, std::fabs(ar_wheels[i].wh_speed) + tc_slip_floor), tc_ratio);
            float tc_coef = std::pow(ar_wheels[i].wh_tc_coef, std::min(std::abs(ar_wheels[i].wh_speed) / 5.0f, 1.0f));
            ar_wheels[i].wh_torque *= tc_coef;
            m_tractioncontrol = true;
        }
        else
        {
            ar_wheels[i].wh_tc_coef = 1.0f;
        }

        bool brakeApplied = false;
        float totalBrakeCap = 0.0f;
        const float driveTorqueBeforeBrake = ar_wheels[i].wh_torque;
        if (ar_wheels[i].wh_braking != WheelBraking::NONE)
        {
            const float hydFactor = GetBrakeHydraulicFactor(i);
            const float discFactor = GetWheelBrakeDiscFactor(i);
            float abrake = ar_brake_force * ar_brake * ar_wheels[i].wh_brake_scale * hydFactor;
            float hbrake = (!ar_handbrake_cable_snapped && ar_parking_brake && ar_wheels[i].wh_braking != WheelBraking::FOOT_ONLY) ? m_handbrake_force : 0.0f;
            float dbrake = 0.0f;
            if ((ar_wheels[i].wh_speed < 20.0f) &&
                (((ar_wheels[i].wh_braking == WheelBraking::FOOT_HAND_SKID_LEFT) && (ar_hydro_dir_state > 0.0f)) ||
                 ((ar_wheels[i].wh_braking == WheelBraking::FOOT_HAND_SKID_RIGHT) && (ar_hydro_dir_state < 0.0f))))
            {
                dbrake = ar_brake_force * std::abs(ar_hydro_dir_state);
            }
            // Severely warped rotor causes subtle pulsating parasitic pad rub even off-brake
            const float warpDrag = (ar_wheels[i].wh_disc_warp > 0.18f && !ar_wheels[i].wh_disc_cracked && std::fabs(ar_wheels[i].wh_speed) > 0.25f)
                ? (ar_brake_force * 0.038f * ar_wheels[i].wh_disc_warp * (0.45f + 0.55f * std::sin(ar_wheels[i].wh_net_rp * 2.0f)))
                : 0.0f;

            if (abrake != 0.0f || dbrake != 0.0f || hbrake != 0.0f || warpDrag > 0.0f)
            {
                brakeApplied = (abrake != 0.0f || dbrake != 0.0f || hbrake != 0.0f);
                float adbrake = abrake + dbrake;
                if (alb_mode && curspeed > alb_minspeed && curspeed > std::fabs(ar_wheels[i].wh_speed) && adbrake > 0.0f && wheel_slip > 0.25f)
                {
                    if (alb_pulse_state)
                        ar_wheels[i].wh_alb_coef = std::pow(std::fabs(ar_wheels[i].wh_speed) / std::max(0.01f, curspeed), alb_ratio);
                    adbrake *= ar_wheels[i].wh_alb_coef;
                    m_antilockbrake = true;
                }

                totalBrakeCap = (adbrake + hbrake) * discFactor + warpDrag;
                const float absWhSpd = std::fabs(ar_wheels[i].wh_speed);

                // Critically-damped Coulomb static-hold near 0 m/s (eliminates 10x-lagged wh_avg_speed overshoot,
                // rear-wheel handbrake tremor, body rocking, and phantom brake heating on high-grip/low-profile tyres!)
                const float effOuterMass = ar_wheels[i].wh_mass * 0.38f;
                const float critStopTorque = -ar_wheels[i].wh_speed * ar_wheels[i].wh_radius * effOuterMass / m_step_dt;
                const float staticHoldTorque = Math::Clamp(critStopTorque - driveTorqueBeforeBrake, -totalBrakeCap, +totalBrakeCap);

                // Kinetic Coulomb braking at rolling speeds (smoothly blended across 0.6..1.2 m/s)
                float appliedBrakeTorque = staticHoldTorque;
                if (absWhSpd > 0.6f)
                {
                    const float effBrakeSpd = (ar_wheels[i].wh_speed * ar_wheels[i].wh_avg_speed >= 0.0f)
                        ? ar_wheels[i].wh_avg_speed
                        : ar_wheels[i].wh_speed;
                    const float maxRetorque = std::max(5000.0f, totalBrakeCap * 2.0f);
                    const float safeRetorque = Math::Clamp(ar_wheels[i].wh_last_retorque, -maxRetorque, maxRetorque);
                    float kinForce = -effBrakeSpd * ar_wheels[i].wh_radius * ar_wheels[i].wh_mass / m_step_dt - safeRetorque;
                    const float kinTorque = (ar_wheels[i].wh_speed > 0.0f)
                        ? Math::Clamp(kinForce, -totalBrakeCap, 0.0f)
                        : Math::Clamp(kinForce, 0.0f, +totalBrakeCap);
                    const float blend = Math::Clamp((absWhSpd - 0.6f) / 0.6f, 0.0f, 1.0f);
                    appliedBrakeTorque = staticHoldTorque + blend * (kinTorque - staticHoldTorque);
                }

                ar_wheels[i].wh_torque += appliedBrakeTorque;
                // Only integrate real mechanical brake work (steady rotation or slipping against engine torque,
                // NOT zero-mean sub-millimeter node vibration while parked!).
                const float smoothWhSpd = std::fabs(ar_wheels[i].wh_avg_speed) * 0.12f;
                const float effThermSpd = std::min(absWhSpd, smoothWhSpd);
                if (effThermSpd > 0.35f)
                {
                    const float omega = effThermSpd / std::max(0.12f, ar_wheels[i].wh_radius);
                    ar_wheels[i].wh_brake_power_acc += std::fabs(appliedBrakeTorque) * omega * m_step_dt;
                }
            }
            else
            {
                ar_wheels[i].wh_alb_coef = 1.0f;
            }
        }

        if (num_steps > 0)
            ar_wheels[i].debug_torque += ar_wheels[i].wh_torque / static_cast<float>(num_steps);

        // Emergency viscous brake assist when firmly braking a stationary/crashed vehicle with a runaway wheel
        // (also catches quirky mod wheels with wh_braking == NONE that got kicked into endless spin during a wreck).
        const bool stationaryRunawayBrake = (ar_brake > 0.25f || HasEffectiveParkingBrake()) && (curspeed < 1.5f) && (std::fabs(ar_wheels[i].wh_speed) > 1.5f);
        // Passive Newton-3rd-law per-node tread stiction damping when a braked wheel is holding static
        // (kills internal rim-to-tread micro-oscillation & parking-brake rocking while still letting full throttle overpower the brake!).
        const bool staticBrakeHold = brakeApplied && (totalBrakeCap > 100.0f) && (curspeed < 1.2f) &&
            (std::fabs(ar_wheels[i].wh_speed) < 0.85f) && (std::fabs(driveTorqueBeforeBrake) < totalBrakeCap * 0.90f);
        const float maxNodeBrakeForce = (ar_wheels[i].wh_num_nodes > 0)
            ? (totalBrakeCap / (static_cast<float>(ar_wheels[i].wh_num_nodes) * std::max(0.12f, ar_wheels[i].wh_radius)))
            : 0.0f;
        const float minSafeR = std::max(0.08f, ar_wheels[i].wh_radius * 0.35f);
        const float axis_precalc = ar_wheels[i].wh_torque / static_cast<Real>(ar_wheels[i].wh_num_nodes);
        float expected_wheel_speed = ar_wheels[i].wh_speed;
        ar_wheels[i].wh_speed = 0.0f;

        Real contact_counter = 0.0f;
        Vector3 slip = Vector3::ZERO;
        Vector3 force = Vector3::ZERO;
        float radiusSum = 0.0f;

        for (int j = 0; j < ar_wheels[i].wh_num_nodes; j++)
        {
            node_t* outer_node = ar_wheels[i].wh_nodes[j];
            node_t* inner_node = (j % 2) ? ar_wheels[i].wh_axis_node_1 : ar_wheels[i].wh_axis_node_0;

            Vector3 radius = outer_node->RelPosition - inner_node->RelPosition;
            float rlen = radius.length();
            radiusSum += rlen;
            if (rlen < 1e-4f)
                continue;
            const float invDirLen = 1.0f / rlen;
            const float safeTorqueInvR = 1.0f / std::max(rlen, minSafeR);
            if (ar_wheels[i].wh_propulsed == WheelPropulsion::BACKWARD)
                radius = -radius;

            Vector3 dir = axis.crossProduct(radius) * invDirLen;
            outer_node->Forces += dir * (axis_precalc * safeTorqueInvR);
            const float vTan = (outer_node->Velocity - inner_node->Velocity).dotProduct(dir);
            ar_wheels[i].wh_speed += vTan;

            // Zero drag during normal driving/idle; ONLY damp extreme runaway spin (> 125 m/s),
            // actively braked stationary/crashed wheels, or a perched/wrecked wheel spinning hands-free!
            float spinDampRate = 0.0f;
            float dampCapN = 1e9f;
            if (std::fabs(vTan) > 125.0f)
                spinDampRate = 25.0f;
            else if (stationaryRunawayBrake)
                spinDampRate = (brakeApplied ? 14.0f : 8.0f);
            else if (staticBrakeHold)
            {
                spinDampRate = 48.0f;
                dampCapN = maxNodeBrakeForce;
            }
            else if ((severelyWreckedIdle && std::fabs(vTan) > 1.8f) || (perchedIdleSpin && std::fabs(vTan) > 0.8f))
                spinDampRate = 9.0f;
            if (spinDampRate > 0.0f && std::fabs(vTan) > (staticBrakeHold ? 0.001f : 0.02f))
            {
                const float fMag = std::min(dampCapN, outer_node->mass * std::fabs(vTan) * (spinDampRate / (1.0f + spinDampRate * m_step_dt)));
                const Vector3 dampVec = dir * ((vTan >= 0.0f ? 1.0f : -1.0f) * fMag);
                outer_node->Forces -= dampVec;
                inner_node->Forces += dampVec;
            }

            // Tire carcass envelope containment (prevents individual tread nodes from inverting inside the rim
            // or jetting outward into stretched polygon spikes on hard ramp landings / blowouts!)
            if (!ar_wheels[i].wh_is_detached && ar_wheels[i].wh_radius > 0.14f)
            {
                const float maxAllowedR = ar_wheels[i].wh_radius * 1.24f;
                const float minAllowedR = std::max(0.06f, (ar_wheels[i].wh_rim_radius > 0.05f ? ar_wheels[i].wh_rim_radius : ar_wheels[i].wh_radius * 0.55f) * 0.70f);
                if (rlen > maxAllowedR || rlen < minAllowedR)
                {
                    const Vector3 radUnit = radius * invDirLen;
                    const float targetR = Math::Clamp(rlen, minAllowedR, maxAllowedR);
                    const Vector3 corr = radUnit * (targetR - rlen) * 0.35f;
                    outer_node->RelPosition += corr;
                    outer_node->AbsPosition += corr;
                    const float vRad = (outer_node->Velocity - inner_node->Velocity).dotProduct(radUnit);
                    if ((rlen > maxAllowedR && vRad > 0.0f) || (rlen < minAllowedR && vRad < 0.0f))
                        outer_node->Velocity -= radUnit * (vRad * 0.55f);
                }
            }

            if (outer_node->nd_has_ground_contact || outer_node->nd_has_mesh_contact)
            {
                contact_counter += 1.0f;
                float force_ratio = outer_node->nd_last_collision_force.length();
                slip += outer_node->nd_last_collision_slip * force_ratio;
                force += outer_node->nd_last_collision_force;
            }
        }
        // If wheel geometry collapsed catastrophically in a crash, disconnect half-shaft so it never spins up the car!
        const float avgR = radiusSum / static_cast<float>(ar_wheels[i].wh_num_nodes);
        if (ar_wheels[i].wh_radius > 0.12f && (avgR < ar_wheels[i].wh_radius * 0.62f || avgR > ar_wheels[i].wh_radius * 1.55f))
        {
            ar_wheels[i].wh_is_detached = true;
            ar_wheels[i].wh_torque = 0.0f;
            ar_wheels[i].wh_speed *= 0.90f;
        }

        if (contact_counter > 0.0f && !force.isZeroLength() && num_steps > 0)
        {
            const float totalForceMag = force.length();
            slip /= totalForceMag;
            slip /= contact_counter;
            force /= contact_counter;
            Vector3 normal = force.normalisedCopy();
            Vector3 v = ar_wheels[i].wh_axis_node_0->Velocity.midPoint(ar_wheels[i].wh_axis_node_1->Velocity);
            Vector3 vel = v - v.dotProduct(normal) * normal;
            const float avgWhSpd = ar_wheels[i].wh_speed / static_cast<Real>(std::max(1, ar_wheels[i].wh_num_nodes));
            const float longSlip = std::fabs(std::fabs(avgWhSpd) - vel.length());
            const float slipSpd = std::max(slip.length(), longSlip);
            if (slipSpd > 0.85f)
            {
                // Stribeck / molten-rubber saturation: above 6 m/s sliding speed friction drops and energy goes into smoke,
                // preventing redline drift wheelspin from dumping unphysical linear heat into the carcass.
                const float rawSlip = slipSpd - 0.65f;
                const float effSlip = (rawSlip <= 6.0f) ? rawSlip : (6.0f + 4.5f * std::log1p((rawSlip - 6.0f) / 4.5f));
                ar_wheels[i].wh_tyre_slip_acc += effSlip * std::min(totalForceMag, 12000.0f) * m_step_dt;
            }
            ar_wheels[i].debug_vel += vel / static_cast<float>(num_steps);
            ar_wheels[i].debug_slip += slip / static_cast<float>(num_steps);
            ar_wheels[i].debug_force += force / static_cast<float>(num_steps);
        }

        ar_wheels[i].wh_speed /= static_cast<Real>(ar_wheels[i].wh_num_nodes);
        ar_wheels[i].wh_net_rp += (ar_wheels[i].wh_speed / std::max(0.05f, ar_wheels[i].wh_radius)) * m_step_dt;
        // Exact upstream Rigs of Rods (ActorForcesEuler.cpp:494-495):
        // Intentionally overestimate average wheel speed (~10x at steady state) so braking & handbrake
        // force reaches full clamping torque cleanly down to 0 km/h without creeping!
        ar_wheels[i].wh_avg_speed = ar_wheels[i].wh_avg_speed * 0.99f + ar_wheels[i].wh_speed * 0.1f;
        if (num_steps > 0)
            ar_wheels[i].debug_rpm += RAD_PER_SEC_TO_RPM * ar_wheels[i].wh_speed / std::max(0.05f, ar_wheels[i].wh_radius) / static_cast<float>(num_steps);

        if (ar_wheels[i].wh_propulsed == WheelPropulsion::FORWARD && m_num_proped_wheels > 0)
        {
            float speedacc = ar_wheels[i].wh_speed / static_cast<float>(m_num_proped_wheels);
            ar_wheel_speed += speedacc;
            ar_wheel_spin += speedacc / std::max(0.05f, ar_wheels[i].wh_radius);
        }

        expected_wheel_speed += ((ar_wheels[i].wh_last_torque / std::max(0.05f, ar_wheels[i].wh_radius)) / std::max(1.0f, ar_wheels[i].wh_mass)) * m_step_dt;
        const float maxRetorqueStore = std::max(10000.0f, (ar_brake_force + m_handbrake_force) * 2.5f);
        ar_wheels[i].wh_last_retorque = Math::Clamp(
            ar_wheels[i].wh_mass * (ar_wheels[i].wh_speed - expected_wheel_speed) / m_step_dt,
            -maxRetorqueStore, maxRetorqueStore);

        Vector3 rradius = ar_wheels[i].wh_arm_node->RelPosition - ar_wheels[i].wh_near_attach_node->RelPosition;
        Vector3 radius = Plane(axis, ar_wheels[i].wh_near_attach_node->RelPosition).projectVector(rradius);
        float offset = (rradius - radius).length();
        Real rlen = radius.normalise();
        if (rlen > 0.08f && offset * 2.0f < rlen && std::fabs(ar_wheels[i].wh_torque) > 0.01f)
        {
            Vector3 cforce = axis.crossProduct(radius);
            cforce *= (0.5f * ar_wheels[i].wh_torque / rlen) * (1.0f - ((offset * 2.0f) / rlen));
            ar_wheels[i].wh_arm_node->Forces -= cforce;
            ar_wheels[i].wh_near_attach_node->Forces += cforce;
        }

        ar_wheels[i].wh_last_torque = ar_wheels[i].wh_torque;
        ar_wheels[i].wh_torque = 0.0f;
    }

    ar_avg_wheel_speed = ar_avg_wheel_speed * 0.995f + ar_wheel_speed * 0.005f;
    if (ar_engine)
        ar_engine->setWheelSpin(ar_wheel_spin * RAD_PER_SEC_TO_RPM);
}

void Actor::CalcShocks(bool doUpdate, int num_steps)
{
    if (ar_has_active_shocks && m_stabilizer_shock_request)
    {
        if ((m_stabilizer_shock_request == 1 && m_stabilizer_shock_ratio < 0.1f) ||
            (m_stabilizer_shock_request == -1 && m_stabilizer_shock_ratio > -0.1f))
            m_stabilizer_shock_ratio += static_cast<float>(m_stabilizer_shock_request) * m_step_dt * STAB_RATE;

        for (int i = 0; i < ar_num_shocks; i++)
        {
            if (ar_shocks[i].flags & SHOCK_FLAG_RACTIVE)
                ar_beams[ar_shocks[i].beamid].L = ar_beams[ar_shocks[i].beamid].refL * (1.0f + m_stabilizer_shock_ratio);
            else if (ar_shocks[i].flags & SHOCK_FLAG_LACTIVE)
                ar_beams[ar_shocks[i].beamid].L = ar_beams[ar_shocks[i].beamid].refL * (1.0f - m_stabilizer_shock_ratio);
        }
    }
    if (ar_has_active_shocks && doUpdate)
    {
        m_stabilizer_shock_sleep -= m_step_dt * static_cast<float>(num_steps);
        float roll = std::asin(Math::Clamp(GetCameraRoll().dotProduct(Vector3::UNIT_Y), -1.0f, 1.0f));
        if (std::fabs(roll) > 0.2f) m_stabilizer_shock_sleep = -1.0f;
        if (std::fabs(roll) > 0.01f && m_stabilizer_shock_sleep < 0.0f)
        {
            if (roll > 0.0f && m_stabilizer_shock_request != -1) m_stabilizer_shock_request = 1;
            else if (roll < 0.0f && m_stabilizer_shock_request != 1) m_stabilizer_shock_request = -1;
            else { m_stabilizer_shock_request = 0; m_stabilizer_shock_sleep = 3.0f; }
        }
        else
        {
            m_stabilizer_shock_request = 0;
        }
    }
}

// Body slip angle (deg, + = ground-plane velocity to the right of the heading).
float Actor::GetSlipAngleDeg() const
{
    const Actor& a = *this;
    Vector3 vel = Vector3::ZERO;
    for (int i = 0; i < a.ar_num_nodes; ++i) vel += a.ar_nodes[i].Velocity;
    if (a.ar_num_nodes > 0) vel /= static_cast<float>(a.ar_num_nodes);
    const Vector3 fwd = a.GetDirection();
    const Vector3 up = a.GetUp();
    const Vector3 right = fwd.crossProduct(up);
    const Vector3 vg = vel - up * vel.dotProduct(up);
    const float betaDeg = (vg.length() > 1.0f) ? std::atan2(vg.dotProduct(right), vg.dotProduct(fwd)) * 57.29578f : 0.0f;
    return std::isfinite(betaDeg) ? betaDeg : 0.0f;
}

// Same input response in both solvers. Button steering couples to actual ground speed (not rear wheelspin!)
// and applies realistic front caster self-alignment + speed-sensitive turn-in lock while preserving 100% full countersteer lock.
void Actor::UpdateSteering()
{
    const float target = ar_hydro_dir_command;
    const float state = ar_hydro_dir_state;

    const float sensitivity = Math::Clamp(ar_steering_sensitivity, 0.5f, 2.0f);
    const float returnRate = (target == 0.f) ? m_handling.steeringReturn : 1.f;
    const float planarSpd = (ar_num_wheels > 0 && ar_num_nodes > 0)
        ? std::hypot(ar_nodes[0].Velocity.x, ar_nodes[0].Velocity.z)
        : 0.0f;
    const float fwdSpd = (ar_num_wheels > 0 && ar_num_nodes > 0) ? ar_nodes[0].Velocity.dotProduct(GetCameraDir()) : 0.0f;
    const float betaDeg = (ar_tyre_load_sensitivity && !m_bike.on && fwdSpd > 5.0f) ? GetSlipAngleDeg() : 0.0f;
    const bool inDrift = (ar_tyre_load_sensitivity && !m_bike.on && fwdSpd > 5.0f && std::fabs(betaDeg) > 10.0f);
    // Exact verified sign: RIGHT steer is negative (-1), tail swinging LEFT gives betaDeg < 0 -> countersteer LEFT (+)!
    const float counterTarget = inDrift ? Math::Clamp(-betaDeg / 38.0f, -0.82f, 0.82f) : 0.0f;

    if (ar_steer_input == SteerInput::Touch)
    {
        // Mobile screen buttons & PC fast keyboard:
        // - Turning INTO a high-speed corner caps digital lock smoothly with ground speed (prevents 43 deg snap-rollover at 120 km/h!).
        // - COUNTERSTEERING an active drift unlocks 100% full rack travel + fast countersteer speed!
        // - Releasing buttons during an active drift (>10 deg slip) relaxes along natural front caster trail instead of snapping to 0 deg!
        float next = state;
        if (target != 0.0f)
        {
            const bool isCounterSteer = inDrift && (target * counterTarget > 0.0f);
            float effTarget = target;
            float rate = 3.4f;
            if (isCounterSteer)
            {
                rate = 4.6f;
            }
            else if (ar_hydro_speed_coupling_enabled)
            {
                rate = std::max(1.85f, 3.4f / (1.0f + planarSpd * 0.032f));
                if (ar_tyre_load_sensitivity && !m_bike.on && planarSpd > 11.0f)
                {
                    const float hiSpdT = Math::Clamp((planarSpd - 11.0f) / 26.0f, 0.0f, 1.0f);
                    const float minTurnInLock = IsSportDriftTyre() ? 0.38f : 0.48f;
                    const float maxLock = 1.0f - hiSpdT * (1.0f - minTurnInLock);
                    effTarget = Math::Clamp(target, -maxLock, maxLock);
                }
            }
            const float step = m_step_dt * rate * sensitivity;
            next = effTarget > state ? std::min(state + step, effTarget) : std::max(state - step, effTarget);
        }
        else
        {
            const float restTarget = inDrift ? (counterTarget * (IsSportDriftTyre() ? 0.78f : 0.58f)) : 0.0f;
            const float restRate = inDrift ? 3.8f : (2.4f * returnRate);
            const float step = m_step_dt * restRate * sensitivity;
            const float diff = restTarget - state;
            next = std::abs(diff) <= step ? restTarget : state + std::copysign(step, diff);
        }
        ar_hydro_dir_state = Math::Clamp(next, -1.0f, 1.0f);
        return;
    }

    if (ar_steer_input == SteerInput::Analog)
    {
        // RoR limits the analog response to protect the steering hydros; when wheel/stick is released mid-drift,
        // subtle caster self-alignment helps hold the slide naturally while keeping instant 100% direct manual control.
        const float effTarget = (target == 0.0f && inDrift) ? (counterTarget * (IsSportDriftTyre() ? 0.55f : 0.35f)) : target;
        if (state == effTarget)
            return;
        const float diff = effTarget - state;
        const float gain = 10.0f * m_step_dt * returnRate * std::exp(-std::min(std::abs(diff), 1.0f) / sensitivity);
        ar_hydro_dir_state += std::min(gain, 1.0f) * diff;
        return;
    }

    if (state == target)
        return;

    // RoR applies self-centering even with a key held. Scale both terms
    // together so low sensitivity still permits steering at high speed.
    const float step = m_step_dt * sensitivity * returnRate;
    float next = state;
    if (target != 0.0f)
    {
        const float speed = ar_hydro_speed_coupling_enabled ? planarSpd : 0.0f;
        const float rate = std::max(1.2f, 30.0f / (10.0f + speed * 0.5f));
        next += std::copysign(step * rate, target - state);
    }
    next -= Math::Clamp(next, -step, step);
    // Stop at the command instead of oscillating across it on successive steps.
    ar_hydro_dir_state = target > state ? std::min(next, target) : std::max(next, target);
}

void Actor::CalcHydros()
{
    UpdateSteering();
    if (m_bike.on) UpdateBike();
    const float steering = m_bike.on ? m_bike.steer : ar_hydro_dir_state;

    for (auto& hydrobeam : ar_hydros)
    {
        float cstate = 0.0f;
        int div = 0;
        if (hydrobeam.hb_flags & HYDRO_FLAG_SPEED)
        {
            if (m_bike.on)
                cstate += steering;
            else if (ar_wheel_speed < 12.0f)
                cstate += steering * (12.0f - ar_wheel_speed) / 12.0f;
            div++;
        }
        if (hydrobeam.hb_flags & HYDRO_FLAG_DIR)
        {
            cstate += steering;
            div++;
        }
        if (hydrobeam.hb_flags & HYDRO_FLAG_AILERON) { cstate += ar_hydro_aileron_state; div++; }
        if (hydrobeam.hb_flags & HYDRO_FLAG_RUDDER) { cstate += ar_hydro_rudder_state; div++; }
        if (hydrobeam.hb_flags & HYDRO_FLAG_ELEVATOR) { cstate += ar_hydro_elevator_state; div++; }
        if (hydrobeam.hb_flags & HYDRO_FLAG_REV_AILERON) { cstate -= ar_hydro_aileron_state; div++; }
        if (hydrobeam.hb_flags & HYDRO_FLAG_REV_RUDDER) { cstate -= ar_hydro_rudder_state; div++; }
        if (hydrobeam.hb_flags & HYDRO_FLAG_REV_ELEVATOR) { cstate -= ar_hydro_elevator_state; div++; }

        cstate = Math::Clamp(cstate, -1.0f, 1.0f);
        // Animators (upstream: hydros with animation flags)
        if (hydrobeam.hb_anim_flags)
            CalcAnimators(hydrobeam, cstate, div);
        if (div)
        {
            cstate /= static_cast<float>(div);
            cstate = hydrobeam.hb_inertia.CalcCmdKeyDelay(cstate, m_step_dt);
            if (!(hydrobeam.hb_flags & HYDRO_FLAG_SPEED) && !hydrobeam.hb_anim_flags)
                ar_hydro_dir_wheel_display = cstate;
            float travel = cstate * hydrobeam.hb_speed;
            // Do not scale mixed aviation controls or animated instruments.
            if (!hydrobeam.hb_anim_flags && (hydrobeam.hb_flags & (HYDRO_FLAG_DIR | HYDRO_FLAG_SPEED))
                && div == 1 && m_handling.steeringLock != 1.f)
                travel = Math::Clamp(travel * m_handling.steeringLock, -.85f, .85f);
            float factor = 1.0f - travel;
            beam_t& b = ar_beams[hydrobeam.hb_beam_index];
            // check and apply animator limits
            if (hydrobeam.hb_anim_flags)
            {
                if (factor < 1.0f - b.shortbound) factor = 1.0f - b.shortbound;
                if (factor > 1.0f + b.longbound) factor = 1.0f + b.longbound;
            }
            const float prevL = b.L;
            const float newL = hydrobeam.hb_ref_length * factor;
            b.L = newL;

            // Physical hydraulic steering damper (Newton's 3rd Law) for steering hydros:
            // Many classic RoR cars (e.g. Accord FWD: k=20M, d=750 -> zeta=0.024) are severely underdamped,
            // causing violent front-wheel steering shimmy/oscillation when turning at 60+ km/h.
            // Damping ONLY (vRel - vCmd) adds ZERO resistance to intentional steering while killing shimmy!
            if ((hydrobeam.hb_flags & (HYDRO_FLAG_DIR | HYDRO_FLAG_SPEED)) &&
                !b.bm_broken && !b.bm_disabled && b.p1 && b.p2 && m_step_dt > 1e-6f)
            {
                const Vector3 dv = b.p2->RelPosition - b.p1->RelPosition;
                const float lenSq = dv.squaredLength();
                if (lenSq > 1e-6f)
                {
                    const float invLen = 1.0f / std::sqrt(lenSq);
                    const Vector3 uDir = dv * invLen;
                    const float vRel = (b.p2->Velocity - b.p1->Velocity).dotProduct(uDir);
                    const float vCmd = (newL - prevL) / m_step_dt;
                    const float vErr = vRel - vCmd;
                    if (std::fabs(vErr) > 1e-4f)
                    {
                        const float m1 = std::max(0.5f, b.p1->mass);
                        const float m2 = std::max(0.5f, b.p2->mass);
                        const float mEff = (m1 * m2) / (m1 + m2);
                        const float dCrit = 2.0f * std::sqrt(std::max(1.0f, b.k * mEff));
                        const float dSafeCap = 0.24f * mEff / m_step_dt;
                        const float dTarget = std::min(0.45f * dCrit, dSafeCap);
                        const float extraD = std::max(0.0f, dTarget - b.d);
                        if (extraD > 1.0f)
                        {
                            const float maxF = 0.28f * mEff * std::fabs(vErr) / m_step_dt;
                            const float fDamp = Math::Clamp(extraD * vErr, -maxF, maxF);
                            const Vector3 fVec = uDir * fDamp;
                            b.p1->Forces += fVec;
                            b.p2->Forces -= fVec;
                        }
                    }
                }
            }
        }
    }
}

void Actor::CalcCommands(bool /*doUpdate*/)
{
    if (!ar_triggers.empty() || !ar_animators.empty())
        CalcTriggersAndAnimators();
    if (!m_has_command_beams) return;

    // Track smooth chassis forward velocity & acceleration for realistic open-door inertial & airflow closing!
    const Vector3 chassisFwd = GetDirection();
    const Vector3 chassisUp = GetUp();
    const Vector3 chassisVel = (ar_nodes && ar_num_nodes > 0)
        ? ar_nodes[ar_main_camera_node_pos < ar_num_nodes ? ar_main_camera_node_pos : 0].Velocity
        : Vector3::ZERO;
    const float curFwdVel = chassisVel.dotProduct(chassisFwd);
    const float rawFwdAccel = (m_step_dt > 1e-6f) ? ((curFwdVel - m_prev_fwd_vel) / m_step_dt) : 0.0f;
    m_prev_fwd_vel = curFwdVel;
    m_smooth_fwd_accel += (Math::Clamp(rawFwdAccel, -35.0f, 35.0f) - m_smooth_fwd_accel) * std::min(1.0f, m_step_dt * 12.0f);

    if (ar_engine)
        ar_engine_hydraulics_ready = ar_engine->getRPM() > ar_engine->getIdleRPM() * 0.95f;
    else
        ar_engine_hydraulics_ready = true;

    float crankfactor = 1.0f;
    if (ar_engine)
        crankfactor = ar_engine->getCrankFactor();
    if (ar_driveable == MACHINE)
        crankfactor = 2.0f;

    // 1. Reset auto_move_lock and update command values/edge states (exact upstream RoR)
    for (int i = 1; i <= MAX_COMMANDS; i++)
    {
        for (auto& cmd_beam : ar_command_key[i].beams)
            if (cmd_beam.cmb_state) cmd_beam.cmb_state->auto_move_lock = false;
    }

    for (int i = 1; i <= MAX_COMMANDS; i++)
    {
        auto& ck = ar_command_key[i];
        if (ck.beams.empty() && ck.rotators.empty()) continue;

        float oldValue = ck.commandValue;
        ck.commandValue = std::max(ck.playerInputValue, ck.triggerInputValue);
        ck.triggerInputValue = 0.0f;

        if (ck.commandValue > 0.01f && oldValue < 0.01f) ck.commandValueState = 1;
        else if (ck.commandValue < 0.01f && oldValue > 0.01f) ck.commandValueState = -1;

        for (auto& cmd_beam : ck.beams)
        {
            if (ck.commandValue >= 0.5f && cmd_beam.cmb_state)
            {
                cmd_beam.cmb_state->auto_move_lock = true;
                if (cmd_beam.cmb_is_autocentering)
                    cmd_beam.cmb_state->auto_moving_mode = 0;
                // Rixof: a scripted auto move of a normal (non-1press) command (Actor::SetLandingLegsExtended) is
                // cancelled as soon as the player drives that command himself.
                if (!cmd_beam.cmb_is_1press && !cmd_beam.cmb_is_1press_center && !cmd_beam.cmb_is_autocentering)
                    cmd_beam.cmb_state->auto_moving_mode = 0;
            }
        }
    }

    // 2. Process command beams & rotators with authentic upstream RoR physics
    // Upstream ActorForcesEuler.cpp:1032-1061: any driven engine-coupled command/rotator primes the engine
    // (raises RPM above idle via Engine::getPrimeMixture) and loads the hydraulic pump with the work done.
    bool requested = false;
    float work = 0.0f;
    for (int i = 1; i <= MAX_COMMANDS; i++)
    {
        auto& ck = ar_command_key[i];
        if (ck.beams.empty() && ck.rotators.empty()) continue;
        bool requestpower = false;

        for (auto& cmd_beam : ck.beams)
        {
            const int bbeam = cmd_beam.cmb_beam_index;
            if (bbeam < 0 || bbeam >= ar_num_beams || ar_beams[bbeam].bm_disabled || !cmd_beam.cmb_state)
                continue;
            if (ar_beams[bbeam].refL <= 1e-5f || ar_beams[bbeam].L <= 1e-5f)
                continue;

            const int bbeam_dir = cmd_beam.cmb_is_contraction ? -1 : 1;
            float cf_local = cmd_beam.cmb_is_force_restricted ? std::min(crankfactor, 1.0f) : crankfactor;
            float v = ck.commandValue;

            if (cmd_beam.cmb_is_autocentering && !cmd_beam.cmb_state->auto_move_lock)
            {
                float current = ar_beams[bbeam].L / ar_beams[bbeam].refL;
                if (std::fabs(current - cmd_beam.cmb_center_length) < 0.0005f)
                {
                    cmd_beam.cmb_state->auto_moving_mode = 0;
                }
                else
                {
                    int prevMode = cmd_beam.cmb_state->auto_moving_mode;
                    cmd_beam.cmb_state->auto_moving_mode = (current > cmd_beam.cmb_center_length) ? -1 : 1;
                    if (prevMode != 0 && prevMode != cmd_beam.cmb_state->auto_moving_mode)
                    {
                        ar_beams[bbeam].L = cmd_beam.cmb_center_length * ar_beams[bbeam].refL;
                        cmd_beam.cmb_state->auto_moving_mode = 0;
                    }
                }
            }

            float clen = ar_beams[bbeam].L / ar_beams[bbeam].refL;
            const bool withinLimit = (bbeam_dir > 0 && clen < cmd_beam.cmb_boundary_length) ||
                                     (bbeam_dir < 0 && clen > cmd_beam.cmb_boundary_length);
            if (withinLimit)
            {
                if (cmd_beam.cmb_is_1press_center)
                {
                    if (bbeam_dir * cmd_beam.cmb_state->auto_moving_mode > 0 &&
                        bbeam_dir * clen > bbeam_dir * cmd_beam.cmb_center_length &&
                        !cmd_beam.cmb_state->pressed_center_mode)
                    {
                        cmd_beam.cmb_state->pressed_center_mode = true;
                        cmd_beam.cmb_state->auto_moving_mode = 0;
                    }
                    else if (bbeam_dir * cmd_beam.cmb_state->auto_moving_mode < 0 &&
                             bbeam_dir * clen > bbeam_dir * cmd_beam.cmb_center_length &&
                             cmd_beam.cmb_state->pressed_center_mode)
                    {
                        cmd_beam.cmb_state->pressed_center_mode = false;
                    }
                }

                if (cmd_beam.cmb_is_1press || cmd_beam.cmb_is_1press_center)
                {
                    const bool key = (v > 0.5f);
                    if (bbeam_dir * cmd_beam.cmb_state->auto_moving_mode <= 0 && key)
                        cmd_beam.cmb_state->auto_moving_mode = static_cast<int8_t>(bbeam_dir * 1);
                    else if (cmd_beam.cmb_state->auto_moving_mode == bbeam_dir * 1 && !key)
                        cmd_beam.cmb_state->auto_moving_mode = static_cast<int8_t>(bbeam_dir * 2);
                    else if (cmd_beam.cmb_state->auto_moving_mode == bbeam_dir * 2 && key)
                        cmd_beam.cmb_state->auto_moving_mode = static_cast<int8_t>(bbeam_dir * 3);
                    else if (cmd_beam.cmb_state->auto_moving_mode == bbeam_dir * 3 && !key)
                        cmd_beam.cmb_state->auto_moving_mode = 0;
                }

                v = ck.command_inertia.CalcCmdKeyDelay(v, m_step_dt);
                if (bbeam_dir * cmd_beam.cmb_state->auto_moving_mode > 0)
                    v = 1.0f;

                if (cmd_beam.cmb_needs_engine && ((ar_engine && !ar_engine->isRunning()) || !ar_engine_hydraulics_ready))
                    continue;

                if (v > 0.0f && cmd_beam.cmb_engine_coupling > 0.0f)
                    requestpower = true;

                if (v > 0.0f)
                {
                    const float dl0 = ar_beams[bbeam].L;
                    float cf = (cmd_beam.cmb_engine_coupling > 0.0f) ? cf_local : 1.0f;
                    ar_beams[bbeam].L *= (1.0f + static_cast<float>(bbeam_dir) * cmd_beam.cmb_speed * v * cf * m_step_dt / ar_beams[bbeam].L);
                    ar_beams[bbeam].L = std::max(MIN_BEAM_LENGTH, ar_beams[bbeam].L);
                    if (requestpower)
                        work += std::fabs(ar_beams[bbeam].stress) * std::fabs(dl0 - ar_beams[bbeam].L) * cmd_beam.cmb_engine_coupling;
                }
            }
            else if (bbeam_dir * cmd_beam.cmb_state->auto_moving_mode > 0 &&
                     (cmd_beam.cmb_is_1press || cmd_beam.cmb_is_1press_center || !cmd_beam.cmb_is_autocentering))
            {
                // beyond length: upstream ends 1-press moves here; Rixof scripted moves of normal commands end too
                cmd_beam.cmb_state->auto_moving_mode = 0;
            }

            // Realistic soft-body physics for open automotive doors / panels (1press non-hydraulic panels):
            // 1. Forward acceleration inertia + aerodynamic airflow + rollover tilt smoothly swing & slam open doors shut!
            // 2. Direct impact forces exceeding resting preload push open doors closed.
            // 3. Catching/wedging an open door against a wall, pillar, or car cleanly rips the door off its hinges
            //    (with sparks & paint chips!) so the vehicle NEVER gets stuck!
            if ((cmd_beam.cmb_is_1press || cmd_beam.cmb_is_1press_center) &&
                !cmd_beam.cmb_needs_engine &&
                ar_driveable != MACHINE &&
                !cmd_beam.cmb_is_contraction)
            {
                beam_t& pb = ar_beams[bbeam];
                auto& st = *cmd_beam.cmb_state;
                const float openOffset = pb.L - pb.refL;
                const bool isActivelyDriven = (st.auto_moving_mode != 0) || st.auto_move_lock || (ck.commandValue >= 0.05f);
                // A panel often has two actuators that stop at different moments, and it sways a little when they do.
                // That is not a push from outside: without the pause a door swung shut right after it had opened.
                bool pairDriven = isActivelyDriven;
                for (const auto& other : ck.beams)
                    pairDriven = pairDriven || (other.cmb_state && other.cmb_state->auto_moving_mode != 0);
                st.rest_time = pairDriven ? 0.0f : std::min(st.rest_time + m_step_dt, 1.0f);
                if (st.rest_time < 0.4f || std::fabs(openOffset) <= 0.03f * pb.refL)
                {
                    st.swing_vel = 0.0f;
                    st.snag_accum = 0.0f;
                    if (pb.p1 && pb.p2)
                    {
                        st.rest_err_smooth = pb.p1->RelPosition.distance(pb.p2->RelPosition) - pb.L;
                        st.has_rest_err = true;
                    }
                }
                else if (pb.p1 && pb.p2)
                {
                    const Vector3 bVec = pb.p2->RelPosition - pb.p1->RelPosition;
                    const float curL = bVec.length();
                    const Vector3 bDir = (curL > 1e-4f) ? (bVec / curL) : Vector3::UNIT_X;
                    const float relVelAlong = (pb.p2->Velocity - pb.p1->Velocity).dotProduct(bDir);
                    const float err = curL - pb.L;
                    if (!st.has_rest_err)
                    {
                        st.rest_err_smooth = err;
                        st.has_rest_err = true;
                    }
                    // Only check genuine external mesh/wall contact on the smaller/movable door endpoint
                    // (NEVER treat chassis ground contact or parked static preload as a door snag!).
                    node_t* doorNode = pb.p2;
                    if (pb.p1->pos >= 0 && pb.p2->pos >= 0 &&
                        pb.p1->pos < static_cast<int>(ar_node_to_node_connections.size()) &&
                        pb.p2->pos < static_cast<int>(ar_node_to_node_connections.size()))
                    {
                        const size_t deg1 = ar_node_to_node_connections[static_cast<size_t>(pb.p1->pos)].size();
                        const size_t deg2 = ar_node_to_node_connections[static_cast<size_t>(pb.p2->pos)].size();
                        if (deg1 < deg2 && !pb.p1->nd_tyre_node)
                            doorNode = pb.p1;
                    }
                    bool doorWallHit = doorNode->nd_has_mesh_contact;
                    if (!doorWallHit && doorNode->pos >= 0 && doorNode->pos < static_cast<int>(ar_node_to_node_connections.size()))
                    {
                        for (int nb : ar_node_to_node_connections[static_cast<size_t>(doorNode->pos)])
                        {
                            if (nb >= 0 && nb < ar_num_nodes && nb != pb.p1->pos && nb != pb.p2->pos && !ar_nodes[nb].nd_tyre_node)
                            {
                                if (ar_nodes[nb].nd_has_mesh_contact)
                                {
                                    doorWallHit = true;
                                    break;
                                }
                            }
                        }
                    }
                    if (!doorWallHit && std::fabs(curFwdVel) < 0.6f && std::fabs(m_smooth_fwd_accel) < 0.8f && std::fabs(relVelAlong) < 0.25f)
                        st.rest_err_smooth += (err - st.rest_err_smooth) * std::min(1.0f, m_step_dt * 3.5f);

                    const float dynErr = err - st.rest_err_smooth;
                    const float dynForceN = std::fabs(dynErr) * pb.k;
                    const float openSign = (openOffset > 0.0f) ? 1.0f : -1.0f;
                    const float relCloseVel = -relVelAlong * openSign; // > 0 when door is moving toward closed
                    const float relOpenVel  =  relVelAlong * openSign; // > 0 when door is forced further open
                    const bool pushingClosed = (dynErr * openSign) < 0.0f;
                    const bool pryingOpen = (dynErr * openSign) > 0.0f;
                    const float minLimCheck = std::min(1.0f, cmd_beam.cmb_boundary_length) * pb.refL;
                    const float maxLimCheck = std::max(1.0f, cmd_beam.cmb_boundary_length) * pb.refL;
                    const bool hyperExtended = (openSign > 0.0f) ? (curL > maxLimCheck + 0.020f) : (curL < minLimCheck - 0.020f);

                    // --- A. Genuine wall/pillar snag or violent outward pry past open stop -> rip ONLY isolated door off hinges ---
                    // Never tear doors while parked, entering the vehicle, or under normal static beam preload!
                    bool shouldTear = false;
                    const float absCarSpd = std::fabs(curFwdVel);
                    if (absCarSpd > 2.2f && doorWallHit && pryingOpen && dynForceN > 9500.0f && hyperExtended)
                        st.snag_accum += (4.5f + dynForceN / 4000.0f) * m_step_dt;
                    else if (relOpenVel > 2.6f || (pryingOpen && dynForceN > 9500.0f && (hyperExtended || relOpenVel > 1.2f)))
                        st.snag_accum += 0.48f;
                    else
                        st.snag_accum = std::max(0.0f, st.snag_accum - 2.5f * m_step_dt);

                    if (st.snag_accum >= 0.45f || pb.bm_broken)
                        shouldTear = true;

                    if (shouldTear)
                    {
                        TearOffPanelForBeam(bbeam);
                        st.swing_vel = 0.0f;
                        st.snag_accum = 0.0f;
                    }
                    else
                    {
                        // --- B. Forward acceleration inertia + aerodynamic airflow + rollover tilt + Newtonian impact slamming shut! ---
                        // Direct Newtonian impact momentum transfer: hitting an open door inward transfers its real closing velocity!
                        if (relCloseVel > 0.85f && (pushingClosed || dynForceN > 900.0f))
                            st.swing_vel = std::max(st.swing_vel, std::min(relCloseVel * 0.72f, 1.85f));

                        float closeAccel = 0.0f;
                        // Brisk forward acceleration swings front-hinged open door backward = CLOSED!
                        if (m_smooth_fwd_accel > 1.5f)
                            closeAccel += (m_smooth_fwd_accel - 1.5f) * 0.55f;
                        // Aerodynamic ram-air pressure past ~12 km/h (3.3 m/s) pushes open door closed!
                        if (curFwdVel > 3.3f)
                            closeAccel += (curFwdVel - 3.3f) * curFwdVel * 0.022f;
                        // Rollover / strong side tilt gravity
                        if (chassisUp.y < 0.84f)
                            closeAccel += (0.84f - chassisUp.y) * 2.8f;
                        // Sustained inward push exceeding check-strap detent
                        const float impactThresh = (std::fabs(curFwdVel) >= 1.8f || chassisUp.y < 0.88f) ? 650.0f : 1550.0f;
                        if (pushingClosed && dynForceN > impactThresh)
                            closeAccel += std::min((dynForceN - impactThresh) / 420.0f, 10.0f);

                        if (closeAccel > 0.30f)
                        {
                            st.swing_vel += (closeAccel - 0.25f) * m_step_dt;
                        }
                        else if (st.swing_vel > 0.0f)
                        {
                            st.swing_vel = std::max(0.0f, st.swing_vel - 1.45f * m_step_dt);
                        }
                        // Realistic actuator closing speed cap (<= 1.65 m/s) + smooth cushion near latch so
                        // slamming open doors shut NEVER shock-loads or breaks hinge/pillar beams!
                        st.swing_vel = Math::Clamp(st.swing_vel, 0.0f, 1.65f);

                        if (st.swing_vel > 0.01f)
                        {
                            const float minLim = std::min(1.0f, cmd_beam.cmb_boundary_length) * pb.refL;
                            const float maxLim = std::max(1.0f, cmd_beam.cmb_boundary_length) * pb.refL;
                            const float distToLatch = std::fabs(pb.L - pb.refL);
                            const float latchScale = (distToLatch < 0.08f * pb.refL) ? Math::Clamp(distToLatch / (0.08f * pb.refL), 0.25f, 1.0f) : 1.0f;
                            pb.L = Math::Clamp(pb.L - openSign * st.swing_vel * latchScale * m_step_dt, minLim, maxLim);
                            if (std::fabs(pb.L - pb.refL) <= 0.005f * pb.refL)
                            {
                                pb.L = pb.refL;
                                st.swing_vel = 0.0f;
                                st.snag_accum = 0.0f;
                            }
                        }
                    }
                }
            }
        }

        // Authentic upstream RoR rotator angle integration (ActorForcesEuler.cpp:1024-1051)
        for (int rotRef : ck.rotators)
        {
            const int rota = std::abs(rotRef) - 1;
            if (rota < 0 || rota >= ar_num_rotators) continue;
            if (ar_rotators[rota].needs_engine && ((ar_engine && !ar_engine->isRunning()) || !ar_engine_hydraulics_ready))
                continue;
            float v = ck.rotator_inertia.CalcCmdKeyDelay(ck.commandValue, m_step_dt);
            if (v > 0.0f && ar_rotators[rota].engine_coupling > 0.0f)
                requestpower = true;
            float cf = (ar_rotators[rota].engine_coupling > 0.0f) ? crankfactor : 1.0f;
            if (rotRef > 0)
                ar_rotators[rota].angle += ar_rotators[rota].rate * v * cf * m_step_dt;
            else
                ar_rotators[rota].angle -= ar_rotators[rota].rate * v * cf * m_step_dt;
            ar_rotators[rota].debug_rate = ar_rotators[rota].rate * v * cf;
        }
        if (requestpower)
            requested = true;
    }

    if (ar_engine)
    {
        ar_engine->setHydroPump(work);
        ar_engine->setPrime(requested);
    }

    // 3. Authentic upstream RoR rotator torque forces (ActorForcesEuler.cpp:1078-1118)
    for (int i = 0; i < ar_num_rotators; ++i)
    {
        rotator_t& rot = ar_rotators[i];
        Vector3 ax1 = ar_nodes[rot.axis1].RelPosition;
        Vector3 ax2 = ar_nodes[rot.axis2].RelPosition;
        Vector3 axis = ax1 - ax2;
        if (axis.squaredLength() < 1e-8f) continue;
        axis.normalise();
        rot.debug_aerror = 0.0f;
        for (int k = 0; k < 2; ++k)
        {
            Vector3 d1 = ax1 - ar_nodes[rot.nodes1[k]].RelPosition;
            Vector3 d2 = ax2 - ar_nodes[rot.nodes2[k]].RelPosition;
            Vector3 ref1 = d1 - axis * d1.dotProduct(axis);
            Vector3 ref2 = d2 - axis * d2.dotProduct(axis);
            float ref1len = ref1.normalise();
            float ref2len = ref2.normalise();
            if (ref1len <= 1e-6f || ref2len <= 1e-6f) continue;
            Vector3 th1 = Quaternion(Radian(rot.angle + Math::HALF_PI), axis) * ref1;
            float dp = Math::Clamp(th1.dotProduct(ref2), -1.0f, 1.0f);
            float aerror = std::asin(dp);
            rot.debug_aerror += 0.5f * aerror;
            float rigidity = rot.force;
            Vector3 dir1 = ref1.crossProduct(axis);
            Vector3 dir2 = ref2.crossProduct(axis);
            if (ref1len <= rot.tolerance) ref1len = 0.0f;
            if (ref2len <= rot.tolerance) ref2len = 0.0f;
            ar_nodes[rot.nodes1[k    ]].Forces += (aerror * ref1len * rigidity) * dir1;
            ar_nodes[rot.nodes2[k    ]].Forces -= (aerror * ref2len * rigidity) * dir2;
            ar_nodes[rot.nodes1[k + 2]].Forces -= (aerror * ref1len * rigidity) * dir1;
            ar_nodes[rot.nodes2[k + 2]].Forces += (aerror * ref2len * rigidity) * dir2;
        }
    }
}

void Actor::CalcSlideNodes()
{
    if (ar_slidenodes.empty() || !ar_nodes) return;

    for (auto& sn : ar_slidenodes)
    {
        if (sn.broken || sn.slideNode < 0 || sn.slideNode >= ar_num_nodes || sn.railNodes.size() < 2)
            continue;
        node_t& snode = ar_nodes[sn.slideNode];

        // Find closest point on polyline rail
        float bestDistSq = std::numeric_limits<float>::max();
        Vector3 bestClosest = snode.RelPosition;
        NodeNum_t bestA = sn.railNodes[0];
        NodeNum_t bestB = sn.railNodes[1];
        float bestT = 0.0f;

        for (size_t ri = 0; ri + 1 < sn.railNodes.size(); ++ri)
        {
            NodeNum_t na = sn.railNodes[ri];
            NodeNum_t nb = sn.railNodes[ri + 1];
            if (na < 0 || na >= ar_num_nodes || nb < 0 || nb >= ar_num_nodes) continue;
            const Vector3& pa = ar_nodes[na].RelPosition;
            const Vector3& pb = ar_nodes[nb].RelPosition;
            const Vector3 ab = pb - pa;
            const float abLenSq = ab.squaredLength();
            if (abLenSq < 1e-8f) continue;
            float t = Math::Clamp((snode.RelPosition - pa).dotProduct(ab) / abLenSq, 0.0f, 1.0f);
            Vector3 q = pa + ab * t;
            float dSq = (snode.RelPosition - q).squaredLength();
            if (dSq < bestDistSq)
            {
                bestDistSq = dSq;
                bestClosest = q;
                bestA = na;
                bestB = nb;
                bestT = t;
            }
        }

        if (bestDistSq == std::numeric_limits<float>::max()) continue;
        node_t& nA = ar_nodes[bestA];
        node_t& nB = ar_nodes[bestB];

        // Stability-clamped stiff spring-damper keeping slide node constrained onto the rail segment.
        // Uses true 2-body reduced mass so light door/rail nodes (~10 kg with concurrent structural beams)
        // never hit explicit-Euler oscillation while still holding <1 mm deflection under load.
        const float railMass = std::max(5.0f, nA.mass * (1.0f - bestT) + nB.mass * bestT);
        const float nodeMass = std::max(5.0f, snode.mass);
        const float reducedMass = (nodeMass * railMass) / std::max(1.0f, nodeMass + railMass);
        const float maxStableK = 0.06f * reducedMass / (m_step_dt * m_step_dt);
        const float k = std::min(sn.spring, maxStableK);
        const float d = 0.90f * std::sqrt(k * reducedMass);

        const Vector3 disp = bestClosest - snode.RelPosition;
        const Vector3 railVel = nA.Velocity * (1.0f - bestT) + nB.Velocity * bestT;
        const Vector3 relVel = railVel - snode.Velocity;
        // Project relative velocity perpendicular to rail tangent so node slides freely along rail!
        Vector3 railDir = nB.RelPosition - nA.RelPosition;
        const float rLenSq = railDir.squaredLength();
        Vector3 perpRelVel = relVel;
        if (rLenSq > 1e-8f)
        {
            railDir *= fast_invSqrt(rLenSq);
            perpRelVel -= railDir * relVel.dotProduct(railDir);
        }

        const Vector3 force = disp * k + perpRelVel * d;
        if (sn.breakForce > 0.0f && force.squaredLength() > sn.breakForce * sn.breakForce)
        {
            sn.broken = true;
            continue;
        }
        snode.Forces += force;
        nA.Forces -= force * (1.0f - bestT);
        nB.Forces -= force * bestT;
    }
}

void Actor::CalcTruckEngine(bool doUpdate)
{
    if (ar_engine)
    {
        UpdateCruiseControl(doUpdate);
        ApplySpeedLimiter();
        ar_engine->UpdateEngine(m_step_dt, doUpdate ? 1 : 0);
    }
}

// Set-speed bounds: 20..200 km/h by default; a .truck 'cruisecontrol' line sets the lower bound (upstream
// cc_target_speed_lower_limit) and a 'speedlimiter' caps the upper one (upstream clamps the set speed to it).
float Actor::CruiseMinSpeedMs() const
{
    return ar_cc_has_directive ? Math::Clamp(ar_cc_min_speed_ms, 0.5f, 55.556f) : 5.556f;
}

float Actor::CruiseMaxSpeedMs() const
{
    float hi = 55.556f;
    if (ar_sl_enabled && ar_sl_speed_limit_ms > 0.0f) hi = std::min(hi, ar_sl_speed_limit_ms);
    return std::max(hi, CruiseMinSpeedMs());
}

void Actor::UpdateCruiseControl(bool doUpdate)
{
    if (!ar_cc_enabled)
    {
        if (m_cc_brake > 0.0f)
        {
            m_cc_brake = 0.0f;
            ar_brake = m_user_brake;
        }
        return;
    }
    // The player's own brake input cancels it (the autobrake share of ar_brake does not).
    if (!ar_engine->isRunning() || m_user_brake > 0.12f || ar_parking_brake || ar_engine->getGear() < 0)
    {
        ar_cc_enabled = false;
        ar_cc_integral = 0.0f;
        m_cc_brake = 0.0f;
        ar_brake = m_user_brake;
        ar_engine->autoSetAcc(m_user_throttle);
        return;
    }
    if (!doUpdate)
        return;
    ar_cc_target_speed_ms = Math::Clamp(ar_cc_target_speed_ms, CruiseMinSpeedMs(), CruiseMaxSpeedMs());
    const float curSpeed = std::max(GetSpeedMs(), std::fabs(ar_wheel_speed));
    const float err = ar_cc_target_speed_ms - curSpeed;
    ar_cc_integral = Math::Clamp(ar_cc_integral + err * 0.012f, -0.22f, 0.58f);
    const float ccAcc = Math::Clamp(0.14f + err * 0.42f + ar_cc_integral, 0.0f, 1.0f);
    ar_engine->autoSetAcc(std::max(m_user_throttle, ccAcc));
    // Autobrake (upstream Actor::UpdateCruiseControl): more than 0.5 m/s over the set speed with the
    // throttle released -> brake in proportion to the excess.
    float ccBrake = 0.0f;
    if (ar_cc_can_brake && m_user_throttle < 0.05f && ar_engine->getGear() > 0 && curSpeed > ar_cc_target_speed_ms + 0.5f)
        ccBrake = std::min((curSpeed - ar_cc_target_speed_ms) * 0.5f, 1.0f);
    m_cc_brake = ccBrake;
    ar_brake = std::max(m_user_brake, m_cc_brake);
}

// Upstream ActorManager::UpdateTruckFeatures: in gear, the throttle is capped at (limit - |wheel speed| / 1.02) * 2.
// Applied as a ceiling inside the engine so it is re-evaluated every step and never sticks once speed drops.
void Actor::ApplySpeedLimiter()
{
    float lim = 1.0f;
    if (ar_sl_enabled && ar_engine->getGear() != 0)
        lim = Math::Clamp((ar_sl_speed_limit_ms - std::fabs(ar_wheel_speed) / 1.02f) * 2.0f, 0.0f, 1.0f);
    ar_engine->setAccLimit(lim);
}

template<bool coarse, bool rigidMode>
void Actor::CalcBeams(bool trigger_hooks)
{
    beam_t* __restrict beams = ar_beams;
    const int numBeams = ar_num_beams;
    const bool useActiveList = rigidMode && m_rigid_active;
    const int iterCount = useActiveList ? static_cast<int>(m_rigid_active_beams.size()) : numBeams;
    // Crushed metal does not spring back. While an impact bends the body, a beam on its way back to its length lets go
    // of its strain down to CRUSH_KEEP of the yield load, and gets its shape back slowly afterwards. Otherwise the
    // whole frame, bent or not, stores the hit like a spring and the car flies off a wall with a third of the speed it
    // came with. A weaker return force is no use here: light nodes shake, and half of the time their beams push with
    // the full force.
    constexpr float CRUSH_TIME = 0.2f;      // s, after the last beam bent by the impact
    constexpr float RECOVER_TIME = 1.5f;    // s, after that
    constexpr float CRUSH_SPEED = 1.0f;     // m/s, a beam that yields slower than this is not an impact
    constexpr float CRUSH_KEEP = 0.1f;
    constexpr float CRUSH_BENT = 0.05f;     // a beam changed by more than this part of its length is bent for good
    constexpr float CRUSH_TAU = 0.003f;     // s, how fast the strain is let go
    constexpr float RECOVER_TAU = 0.3f;     // s, how fast the shape comes back
    float* crushStrain = nullptr;
    if (!rigidMode && m_crush_time > 0.0f)
    {
        m_crush_time -= m_step_dt;
        if (m_crush_time <= 0.0f)
            m_crush_strain.clear();
        else
        {
            m_crush_strain.resize(numBeams, 0.0f);
            crushStrain = m_crush_strain.data();
        }
    }
    const bool crushing = crushStrain && m_crush_time > RECOVER_TIME;
    const float crushStep = std::min(1.0f, m_step_dt / CRUSH_TAU);
    const float recoverKeep = 1.0f - std::min(1.0f, m_step_dt / RECOVER_TAU);

    for (int idx = 0; idx < iterCount; idx++)
    {
        if (!useActiveList && idx + 4 < iterCount)
            __builtin_prefetch(&beams[idx + 4], 0, 1);
        const int i = useActiveList ? m_rigid_active_beams[idx] : idx;
        beam_t& b = beams[i];
        if (__builtin_expect(b.bm_disabled || b.bm_inter_actor, 0))
            continue;

        node_t* p1 = b.p1;
        node_t* p2 = b.p2;
        const Vector3 dis = p1->RelPosition - p2->RelPosition;
        Real dislen = dis.squaredLength();
        if (__builtin_expect(dislen < 1e-10f, 0))
            continue;
        const Real inverted_dislen = fast_invSqrt(dislen);
        dislen *= inverted_dislen;

        Real difftoBeamL = dislen - b.L;
        Real k = b.k;
        Real d = b.d;
        const float v = (p1->Velocity - p2->Velocity).dotProduct(dis) * inverted_dislen;

        if (__builtin_expect(b.bounded != NOSHOCK, 0))
        {
            if (b.bounded == SHOCK1)
            {
                float interp_ratio = 0.0f;
                if (difftoBeamL > b.longbound * b.L)
                    interp_ratio = difftoBeamL - b.longbound * b.L;
                else if (difftoBeamL < -b.shortbound * b.L)
                    interp_ratio = -difftoBeamL - b.shortbound * b.L;

                if (interp_ratio != 0.0f)
                {
                    float tspring = DEFAULT_SPRING;
                    float tdamp = DEFAULT_DAMP;
                    if (b.bm_type == BEAM_HYDRO && b.shock)
                    {
                        tspring = b.shock->sbd_spring;
                        tdamp = b.shock->sbd_damp;
                    }
                    k += (tspring - k) * interp_ratio;
                    d += (tdamp - d) * interp_ratio;
                }
            }
            else if (b.bounded == SHOCK2)
            {
                this->CalcShocks2(i, difftoBeamL, k, d, v);
            }
            else if (b.bounded == SHOCK3)
            {
                this->CalcShocks3(i, difftoBeamL, k, d, v);
            }
            else if (b.bounded == SUPPORTBEAM)
            {
                if (difftoBeamL > 0.0f)
                {
                    k = 0.0f;
                    d *= 0.1f;
                    float break_limit = (b.longbound > 0.0f) ? b.longbound : SUPPORT_BEAM_LIMIT_DEFAULT;
                    if constexpr (!rigidMode)
                    {
                        if (difftoBeamL > b.L * break_limit)
                        {
                            b.bm_broken = true;
                            b.bm_disabled = true;
                            m_wheel_connectivity_dirty = true;
                        }
                    }
                }
            }
            else if (b.bounded == ROPE)
            {
                if (difftoBeamL < 0.0f)
                {
                    k = 0.0f;
                    d *= 0.1f;
                }
            }

            if (trigger_hooks && b.bm_type == BEAM_HYDRO)
            {
                b.debug_k = k * std::abs(difftoBeamL);
                b.debug_d = d * std::abs(v);
                b.debug_v = std::abs(v);
            }
        }

        if constexpr (coarse)
        {
            const float cap = m_beam_step_cap[i];
            if (__builtin_expect(cap > 0.0f, 0))
            {
                const float elastic = m_step_dt * m_step_dt * std::abs(k);
                const float damping = 2.0f * m_step_dt * std::abs(d);
                if (elastic + damping > cap)
                {
                    const float elasticBudget = cap - std::min(0.25f * cap, damping);
                    const float ks = (elastic > elasticBudget && elastic > 0.0f) ? (elasticBudget / elastic) : 1.0f;
                    k *= ks;
                    if (damping > 0.0f)
                        d *= std::min(1.0f, (cap - ks * elastic) / damping);
                }
            }
            else
            {
                k *= m_beam_step_scale[i].x;
                d *= m_beam_step_scale[i].y;
            }
        }
        // Stability guards for pathological mod beams ONLY (very high k / d on very light node pairs).
        // Regular beams use the exact upstream RoR force `-k * diff - d * v` (ActorForcesEuler.cpp CalcBeams).
        //  - spring: symplectic-Euler CFL ceiling, k <= 0.85 / (invMu * dt^2)
        //  - damper: explicit damping over-corrects (reverses the relative velocity within one step) once
        //    d * dt * invMu > 1, so d is capped at the per-step critical value there. Default beams
        //    (d = 12000, nodes >= minimass 50 kg) sit at d*dt*invMu = 0.24 and are never touched.
        //  Whole-node overload (many stiff beams on one light node) is handled by the per-node limiter built in
        //  SetPhysicsStep() (m_beam_step_scale / m_beam_step_cap).
        const float invMu = (p1->nd_immovable ? 0.0f : p1->inv_mass) + (p2->nd_immovable ? 0.0f : p2->inv_mass);
        float dEff = d;
        if (invMu > 1e-6f)
        {
            const float invMuDt = invMu * m_step_dt;
            const float invMuDt2 = invMuDt * m_step_dt;
            if (__builtin_expect(k * invMuDt2 > 0.85f, 0))
                k = 0.85f / invMuDt2;
            if (__builtin_expect(dEff * invMuDt > 1.0f, 0))
                dEff = 1.0f / invMuDt;
        }
        if (__builtin_expect(crushStrain != nullptr, 0) && b.bm_type == BEAM_NORMAL && b.bounded == NOSHOCK &&
            !p1->nd_tyre_node && !p2->nd_tyre_node)
        {
            float& held = crushStrain[i];
            held *= recoverKeep;
            difftoBeamL -= held;
            if (crushing && difftoBeamL * v < 0.0f && k * std::fabs(difftoBeamL) > CRUSH_KEEP * b.minmaxposnegstress)
            {
                const float let = difftoBeamL * crushStep;
                // Metal that is clearly bent already keeps it for good
                if (std::fabs(b.L - b.refL) > CRUSH_BENT * b.refL)
                    b.L = std::max(MIN_BEAM_LENGTH, b.L + let);
                else
                    held += let;
                difftoBeamL -= let;
            }
        }
        float slen = -k * difftoBeamL - dEff * v;
        if (__builtin_expect(trigger_hooks, 0))
            b.stress = slen;

        if constexpr (!rigidMode)
        {
            float len = std::abs(slen);
            if (__builtin_expect(len > b.minmaxposnegstress, 0))
        {
            if (b.bm_type == BEAM_NORMAL && b.bounded != SHOCK1 && k != 0.0f)
            {
                if (std::fabs(v) > CRUSH_SPEED) m_crush_time = CRUSH_TIME + RECOVER_TIME;
                // Bent metal keeps what it has let go of
                if (crushStrain && crushStrain[i] != 0.0f)
                {
                    b.L = std::max(MIN_BEAM_LENGTH, b.L + crushStrain[i]);
                    crushStrain[i] = 0.0f;
                }
                if (slen > b.maxposstress && difftoBeamL < 0.0f)
                {
                    Real yield_length = b.maxposstress / k;
                    Real deform = difftoBeamL + yield_length * (1.0f - b.plastic_coef);
                    Real Lold = b.L;
                    b.L += deform;
                    b.L = std::max(MIN_BEAM_LENGTH, b.L);
                    if (std::fabs(b.L - b.refL) > 0.055f)
                    {
                        p1->nd_damaged = true;
                        p2->nd_damaged = true;
                    }
                    slen = slen - (slen - b.maxposstress) * 0.5f;
                    len = slen;
                    if (b.L > 0.0f && Lold > b.L)
                    {
                        b.maxposstress *= Lold / b.L;
                        b.minmaxposnegstress = std::min(b.maxposstress, -b.maxnegstress);
                        b.minmaxposnegstress = std::min(b.minmaxposnegstress, b.strength);
                    }
                }
                else if (slen < b.maxnegstress && difftoBeamL > 0.0f)
                {
                    Real yield_length = b.maxnegstress / k;
                    Real deform = difftoBeamL + yield_length * (1.0f - b.plastic_coef);
                    Real Lold = b.L;
                    b.L += deform;
                    if (std::fabs(b.L - b.refL) > 0.055f)
                    {
                        p1->nd_damaged = true;
                        p2->nd_damaged = true;
                    }
                    slen = slen - (slen - b.maxnegstress) * 0.5f;
                    len = -slen;
                    if (Lold > 0.0f && b.L > Lold)
                    {
                        b.maxnegstress *= b.L / Lold;
                        b.minmaxposnegstress = std::min(b.maxposstress, -b.maxnegstress);
                        b.minmaxposnegstress = std::min(b.minmaxposnegstress, b.strength);
                    }
                    b.strength -= deform * k;
                }
            }

            if (len > b.strength)
            {
                if (!((p1->nd_cab_node && GetNumActiveConnectedBeams(p1->pos) < 3) ||
                      (p2->nd_cab_node && GetNumActiveConnectedBeams(p2->pos) < 3)))
                {
                    slen = 0.0f;
                    b.bm_broken = true;
                    b.bm_disabled = true;
                    m_wheel_connectivity_dirty = true;
                    p1->nd_damaged = true;
                    p2->nd_damaged = true;

                    if (b.detacher_group > 0)
                        BreakDetacherGroup(b.detacher_group);
                }
                else
                {
                    b.strength = 2.0f * b.minmaxposnegstress;
                }
            }
            }
        }

        const Vector3 f = dis * (slen * inverted_dislen);
        p1->Forces += f;
        p2->Forces -= f;
    }
}

void Actor::CalcShocks2(int i, Real difftoBeamL, Real& k, Real& d, Real v)
{
    if (!ar_beams[i].shock) return;
    shock_t* sh = ar_beams[i].shock;
    // Each way has its own travel for the progression, whichever side of its rest length the shock is on. Compressed on
    // a short rebound travel, the spring would push back harder than it was pushed in, and a standing car bobs for ever.
    const auto rise = [&](float bound) {
        if (bound == 0.0f) return 1.0f;
        const float x = difftoBeamL / (bound * ar_beams[i].L);
        return std::min(x * x, 1.0f);
    };
    const float riseIn = sh->sprogin * rise(ar_beams[i].shortbound), riseOut = sh->sprogout * rise(ar_beams[i].longbound);
    if (v > 0.0f)
    {
        k = sh->springout;
        d = sh->dampout;
        float logafactor = 1.0f;
        if (ar_beams[i].longbound != 0.0f)
        {
            logafactor = difftoBeamL / (ar_beams[i].longbound * ar_beams[i].L);
            logafactor = std::min(logafactor * logafactor, 1.0f);
        }
        k += k * (difftoBeamL < 0.0f ? std::min(riseOut, riseIn) : riseOut);
        d += sh->dprogout * d * logafactor;
    }
    else
    {
        k = sh->springin;
        d = sh->dampin;
        float logafactor = 1.0f;
        if (ar_beams[i].shortbound != 0.0f)
        {
            logafactor = difftoBeamL / (ar_beams[i].shortbound * ar_beams[i].L);
            logafactor = std::min(logafactor * logafactor, 1.0f);
        }
        k += k * (difftoBeamL > 0.0f ? std::min(riseIn, riseOut) : riseIn);
        d += sh->dprogin * d * logafactor;
    }

    if (sh->flags & SHOCK_FLAG_SOFTBUMP)
    {
        float beamsLep = ar_beams[i].L * 0.8f;
        float longboundprelimit = ar_beams[i].longbound * beamsLep;
        float shortboundprelimit = -ar_beams[i].shortbound * beamsLep;
        if (difftoBeamL > longboundprelimit)
        {
            k = sh->springout; d = sh->dampout;
            float logafactor = (ar_beams[i].longbound != 0.0f) ? std::min(std::pow(difftoBeamL / (ar_beams[i].longbound * ar_beams[i].L), 2.0f), 1.0f) : 1.0f;
            k += sh->sprogout * k * logafactor; d += sh->dprogout * d * logafactor;
            float sbFactor = (ar_beams[i].longbound != 0.0f) ? std::min(std::pow(((difftoBeamL - longboundprelimit) * 5.0f) / (ar_beams[i].longbound * ar_beams[i].L), 2.0f), 1.0f) : 1.0f;
            k += (k + 100.0f) * sh->sprogout * sbFactor; d += (d + 100.0f) * sh->dprogout * sbFactor;
            if (v < 0.0f) { k = sh->springin; d = sh->dampin; }
        }
        else if (difftoBeamL < shortboundprelimit)
        {
            k = sh->springin; d = sh->dampin;
            float logafactor = (ar_beams[i].shortbound != 0.0f) ? std::min(std::pow(difftoBeamL / (ar_beams[i].shortbound * ar_beams[i].L), 2.0f), 1.0f) : 1.0f;
            k += sh->sprogin * k * logafactor; d += sh->dprogin * d * logafactor;
            float sbFactor = (ar_beams[i].shortbound != 0.0f) ? std::min(std::pow(((difftoBeamL - shortboundprelimit) * 5.0f) / (ar_beams[i].shortbound * ar_beams[i].L), 2.0f), 1.0f) : 1.0f;
            k += (k + 100.0f) * sh->sprogout * sbFactor; d += (d + 100.0f) * sh->dprogout * sbFactor;
            if (v > 0.0f) { k = sh->springout; d = sh->dampout; }
        }
        if (difftoBeamL > ar_beams[i].longbound * ar_beams[i].L || difftoBeamL < -ar_beams[i].shortbound * ar_beams[i].L)
        {
            k = std::max(k, sh->sbd_spring);
            d = std::max(d, sh->sbd_damp);
        }
    }
    else if (difftoBeamL > ar_beams[i].longbound * ar_beams[i].L || difftoBeamL < -ar_beams[i].shortbound * ar_beams[i].L)
    {
        k = sh->sbd_spring;
        d = sh->sbd_damp;
    }
}

void Actor::CalcShocks3(int i, Real difftoBeamL, Real& k, Real& d, Real v)
{
    if (!ar_beams[i].shock) return;
    shock_t* sh = ar_beams[i].shock;
    if (difftoBeamL > ar_beams[i].longbound * ar_beams[i].L)
    {
        float interp_ratio = difftoBeamL - ar_beams[i].longbound * ar_beams[i].L;
        k += (sh->sbd_spring - k) * interp_ratio;
        d += (sh->sbd_damp - d) * interp_ratio;
    }
    else if (difftoBeamL < -ar_beams[i].shortbound * ar_beams[i].L)
    {
        float interp_ratio = -difftoBeamL - ar_beams[i].shortbound * ar_beams[i].L;
        k += (sh->sbd_spring - k) * interp_ratio;
        d += (sh->sbd_damp - d) * interp_ratio;
    }
    else if (v > 0.0f)
    {
        v = Math::Clamp(std::abs(v), 0.15f, 20.0f);
        k = sh->springout;
        d = (sh->dampout * sh->dslowout * std::min(v, sh->splitout) +
             sh->dampout * sh->dfastout * std::max(0.0f, v - sh->splitout)) / v;
    }
    else if (v < 0.0f)
    {
        v = Math::Clamp(std::abs(v), 0.15f, 20.0f);
        k = sh->springin;
        d = (sh->dampin * sh->dslowin * std::min(v, sh->splitin) +
             sh->dampin * sh->dfastin * std::max(0.0f, v - sh->splitin)) / v;
    }
}

void Actor::CalcCabCollisions()
{
    for (int i = 0; i < ar_num_nodes; i++)
        ar_nodes[i].nd_has_mesh_contact = false;

    if (!ar_simplified_physics && m_intra_point_col_detector)
    {
        // UpdateIntraPoint() is invoked lazily inside ResolveIntraActorCollisions()
        // ONLY on substeps where at least 1 collcab actually executes a query!
        ResolveIntraActorCollisions(
            m_step_dt,
            *m_intra_point_col_detector,
            ar_num_collcabs,
            ar_collcabs,
            ar_cabs,
            ar_intra_collcabrate,
            ar_nodes,
            ar_collision_range,
            ar_submesh_ground_model,
            ar_cab_rest_max_edge);
    }
}

void Actor::CalcPostCollisions(Collisions* collisions, bool doUpdate)
{
    if (!collisions || ar_num_collcabs <= 0)
        return;
    if (doUpdate)
    {
        // Once per frame: the posts nearby and the parts of the car that can reach them before the next frame
        m_near_posts.clear();
        const float speed = ar_num_nodes > 0 ? ar_nodes[0].Velocity.length() : 0.0f;
        const float margin = Math::Clamp(speed * 0.06f, 0.3f, 6.0f);
        const Vector3 pad(margin, margin, margin);
        std::vector<static_post_t> posts;
        collisions->collectPosts(AxisAlignedBox(ar_bounding_box.getMinimum() - pad, ar_bounding_box.getMaximum() + pad), posts);
        for (const static_post_t& post : posts)
        {
            NearPost near;
            near.post = post;
            // Across the post only; its length does not matter for picking candidates
            const float level = std::sqrt(std::max(0.0f, 1.0f - post.axis.y * post.axis.y));
            const float reach = post.radius + 0.02f + margin + post.halfLength * level;
            const bool lies = level > 0.6f;
            const Vector3 across = lies ? Vector3(-post.axis.z / level, 0.0f, post.axis.x / level) : Vector3::ZERO;
            auto close = [&](node_t* const* n, int count) {
                if (lies)
                {
                    // A rail is long: what counts is how near it is sideways and in height, where the part of the car is
                    const float room = post.radius + 0.02f + margin;
                    float s0 = 1e30f, s1 = -1e30f, h0 = 1e30f, h1 = -1e30f, l0 = 1e30f, l1 = -1e30f;
                    for (int k = 0; k < count; ++k)
                    {
                        const Vector3 rel = n[k]->AbsPosition - post.center;
                        const float l = rel.dotProduct(post.axis), s = rel.dotProduct(across), h = rel.y - l * post.axis.y;
                        s0 = std::min(s0, s); s1 = std::max(s1, s);
                        h0 = std::min(h0, h); h1 = std::max(h1, h);
                        l0 = std::min(l0, l); l1 = std::max(l1, l);
                    }
                    return s0 < room && s1 > -room && h0 < room && h1 > -room && l0 < post.halfLength + margin && l1 > -post.halfLength - margin;
                }
                float x0 = 1e30f, x1 = -1e30f, z0 = 1e30f, z1 = -1e30f;
                for (int k = 0; k < count; ++k)
                {
                    const Vector3& p = n[k]->AbsPosition;
                    x0 = std::min(x0, p.x); x1 = std::max(x1, p.x);
                    z0 = std::min(z0, p.z); z1 = std::max(z1, p.z);
                }
                return x0 < post.center.x + reach && x1 > post.center.x - reach &&
                       z0 < post.center.z + reach && z1 > post.center.z - reach;
            };
            for (int c = 0; c < ar_num_collcabs; ++c)
            {
                const int cabIdx = ar_collcabs[c];
                if (IsCabTriangleStretched(cabIdx)) continue;
                const int* tri = &ar_cabs[cabIdx * 3];
                node_t* const n[3] = { &ar_nodes[tri[0]], &ar_nodes[tri[1]], &ar_nodes[tri[2]] };
                if (close(n, 3)) near.panels.push_back(c);
            }
            for (int i = 0; i < ar_num_beams; ++i)
            {
                const beam_t& beam = ar_beams[i];
                node_t* const n[2] = { beam.p1, beam.p2 };
                if (beam.bm_type != BEAM_NORMAL || beam.bounded != NOSHOCK || beam.bm_broken || beam.bm_disabled ||
                    n[0]->nd_tyre_node || n[1]->nd_tyre_node || n[0]->nd_rim_node || n[1]->nd_rim_node ||
                    n[0]->nd_no_ground_contact || n[1]->nd_no_ground_contact)
                    continue;
                if (close(n, 2)) near.beams.push_back(i);
            }
            if (!near.panels.empty() || !near.beams.empty())
                m_near_posts.push_back(std::move(near));
        }
    }

    const float dt = m_step_dt;
    for (const NearPost& near : m_near_posts)
    {
        const static_post_t& post = near.post;
        const Vector3 reach(post.radius + 0.02f, post.radius + 0.02f + std::fabs(post.axis.y) * post.halfLength, post.radius + 0.02f);
        const Vector3 lean(std::fabs(post.axis.x) * post.halfLength, 0.0f, std::fabs(post.axis.z) * post.halfLength);
        const AxisAlignedBox area(post.center - reach - lean, post.center + reach + lean);
        if (!area.intersects(ar_bounding_box))
            continue;
        const Vector3& lo = area.getMinimum();
        const Vector3& hi = area.getMaximum();
        const float skin = post.radius + 0.02f;

        // Two nodes are a beam of the body, three a panel
        auto touch = [&](node_t* const* n, int count) {
            Vector3 mn = n[0]->AbsPosition, mx = mn;
            for (int k = 1; k < count; ++k)
            {
                mn.makeFloor(n[k]->AbsPosition);
                mx.makeCeil(n[k]->AbsPosition);
            }
            if (mx.x < lo.x || mn.x > hi.x || mx.z < lo.z || mn.z > hi.z || mx.y < lo.y || mn.y > hi.y)
                return;

            // Seen along the post it is a circle and the panel three edges. Every edge that reaches into the circle
            // adds its nearest point, so an upright panel is pushed at the middle of its height.
            Vector3 flat[3];
            float along[3];
            for (int k = 0; k < count; ++k)
            {
                const Vector3 rel = n[k]->AbsPosition - post.center;
                along[k] = rel.dotProduct(post.axis);
                flat[k] = rel - post.axis * along[k];
            }
            float w[3] = { 0.0f, 0.0f, 0.0f };
            float sum = 0.0f;
            const int edges = (count == 3) ? 3 : 1;
            for (int k = 0; k < edges; ++k)
            {
                const int m = (k + 1) % count;
                const Vector3 edge = flat[m] - flat[k];
                const float lenSq = edge.squaredLength();
                const float t = lenSq > 1e-8f ? Math::Clamp(-flat[k].dotProduct(edge) / lenSq, 0.0f, 1.0f) : 0.5f;
                if (std::fabs(along[k] + (along[m] - along[k]) * t) > post.halfLength)
                    continue;
                const float depth = skin - (flat[k] + edge * t).length();
                if (depth <= 0.0f)
                    continue;
                w[k] += depth * (1.0f - t);
                w[m] += depth * t;
                sum += depth;
            }
            if (sum <= 0.0f)
                return;
            Vector3 normal = Vector3::ZERO;
            for (int k = 0; k < count; ++k)
            {
                w[k] /= sum;
                normal += flat[k] * w[k];
            }
            if (normal.normalise() < 0.01f)
                return; // the post stands right in the panel: no side to push to

            // One sequential impulse on the velocity this step would end with: it stops the panel, never throws it back
            Vector3 v = Vector3::ZERO;
            float invMass = 0.0f;
            for (int k = 0; k < count; ++k)
            {
                const float im = 1.0f / std::max(0.25f, n[k]->mass);
                v += (n[k]->Velocity + n[k]->Forces * (dt * im)) * w[k];
                invMass += w[k] * w[k] * im;
            }
            const float vn = v.dotProduct(normal);
            if (vn >= 0.0f || invMass <= 0.0f || !std::isfinite(vn))
                return;
            const float jn = -vn / invMass;
            Vector3 force = normal * (jn / dt);
            Vector3 slide = v - normal * vn;
            const float vt = slide.normalise();
            if (vt > 1e-3f)
                force -= slide * (std::min(vt / invMass, 0.4f * jn) / dt);
            for (int k = 0; k < count; ++k)
            {
                n[k]->Forces += force * w[k];
                n[k]->nd_has_mesh_contact = true;
                n[k]->nd_last_collision_gm = post.gm;
                if (vn < -3.0f) n[k]->nd_damaged = true;
            }
        };

        for (int c : near.panels)
        {
            const int cabIdx = ar_collcabs[c];
            if (IsCabTriangleStretched(cabIdx)) continue;
            const int* tri = &ar_cabs[cabIdx * 3];
            node_t* const n[3] = { &ar_nodes[tri[0]], &ar_nodes[tri[1]], &ar_nodes[tri[2]] };
            touch(n, 3);
        }
        for (int i : near.beams)
        {
            const beam_t& beam = ar_beams[i];
            if (beam.bm_broken || beam.bm_disabled)
                continue;
            node_t* const n[2] = { beam.p1, beam.p2 };
            touch(n, 2);
        }
    }
}

void Actor::CalculateAveragePosition()
{
    if (ar_num_nodes == 0) return;
    // Use the fixed load-time chassis node set so flexing chassis nodes NEVER pop in/out of a radius
    // threshold and cause forward/backward camera jitter on long heavy machines (graders, dozers, semis).
    // Only exclude nodes that broke away far (> 25m) from the primary camera frame during a crash!
    Vector3 aposition = Vector3::ZERO;
    int count = 0;
    if (!ar_chassis_center_nodes.empty() && ar_main_camera_node_pos >= 0 && ar_main_camera_node_pos < ar_num_nodes)
    {
        const Vector3 camRef = ar_nodes[ar_main_camera_node_pos].AbsPosition;
        constexpr float DETACH_LIMIT_SQ = 25.0f * 25.0f;
        for (NodeNum_t n : ar_chassis_center_nodes)
        {
            if (n < 0 || n >= ar_num_nodes) continue;
            if (ar_nodes[n].AbsPosition.squaredDistance(camRef) <= DETACH_LIMIT_SQ)
            {
                aposition += ar_nodes[n].AbsPosition;
                count++;
            }
        }
    }
    if (count == 0)
    {
        for (int n = 0; n < ar_num_nodes; n++)
        {
            if (ar_nodes[n].nd_no_ground_contact) continue;
            aposition += ar_nodes[n].AbsPosition;
            count++;
        }
    }
    if (count > 0)
        m_avg_node_position = aposition / static_cast<float>(count);
    else
        m_avg_node_position = ar_nodes[0].AbsPosition;
}

void Actor::UpdateBoundingBoxes()
{
    ar_bounding_box = AxisAlignedBox::BOX_NULL;
    for (int i = 0; i < ar_num_nodes; i++)
        ar_bounding_box.merge(ar_nodes[i].AbsPosition);
    ar_bounding_box.setMinimum(ar_bounding_box.getMinimum() - BOUNDING_BOX_PADDING);
    ar_bounding_box.setMaximum(ar_bounding_box.getMaximum() + BOUNDING_BOX_PADDING);
}

void Actor::UpdatePhysicsOrigin()
{
    if (ar_num_nodes > 0 && ar_nodes[0].RelPosition.squaredLength() > 10000.0f)
    {
        Vector3 offset = ar_nodes[0].RelPosition;
        ar_origin += offset;
        for (int i = 0; i < ar_num_nodes; i++)
            ar_nodes[i].RelPosition -= offset;
        if (m_rigid_active)
            m_rigid_cm -= offset;
    }
}

Vector3 Actor::GetOrbitCenter() const
{
    if (ar_orbit_nodes.empty()) return GetPosition();
    float x[9]{}, y[9]{}, z[9]{};
    const int count = static_cast<int>(std::min(ar_orbit_nodes.size(), std::size(x)));
    for (int i = 0; i < count; ++i)
    {
        const auto& p = ar_nodes[ar_orbit_nodes[i]].AbsPosition;
        x[i] = p.x; y[i] = p.y; z[i] = p.z;
    }
    auto median = [count](float* v) {
        float* mid = v + count / 2;
        std::nth_element(v, mid, v + count);
        return count % 2 ? *mid : 0.5f * (*mid + *std::max_element(v, mid));
    };
    return Vector3(median(x), median(y), median(z));
}

Vector3 Actor::GetCameraDir() const
{
    if (ar_num_nodes == 0) return Vector3::UNIT_X;
    return (ar_nodes[ar_main_camera_node_pos].RelPosition - ar_nodes[ar_main_camera_node_dir].RelPosition).normalisedCopy();
}

Vector3 Actor::GetCameraRoll() const
{
    if (ar_num_nodes == 0) return Vector3::UNIT_Z;
    return (ar_nodes[ar_main_camera_node_pos].RelPosition - ar_nodes[ar_main_camera_node_roll].RelPosition).normalisedCopy();
}

Vector3 Actor::GetDirection() const
{
    return ar_main_camera_dir_corr * this->GetCameraDir();
}

Vector3 Actor::GetUp() const
{
    Vector3 dir = GetDirection();
    Vector3 roll = ar_main_camera_dir_corr * GetCameraRoll();
    Vector3 up = dir.crossProduct(roll);
    return ar_camera_up_sign * up.normalisedCopy();
}

float Actor::GetRotation() const
{
    Vector3 dir = GetDirection();
    return std::atan2(dir.dotProduct(Vector3::UNIT_X), dir.dotProduct(-Vector3::UNIT_Z));
}

float Actor::GetSpeedMs() const
{
    if (ar_num_nodes == 0) return 0.0f;
    Vector3 vsum = Vector3::ZERO;
    for (int i = 0; i < ar_num_nodes; i++) vsum += ar_nodes[i].Velocity;
    return (vsum / static_cast<float>(ar_num_nodes)).length();
}

int Actor::GetBrokenBeamCount() const
{
    int count = 0;
    for (int i = 0; i < ar_num_beams; i++)
        if (ar_beams[i].bm_broken) count++;
    return count;
}

int Actor::GetDeformedBeamCount() const
{
    int count = 0;
    for (int i = 0; i < ar_num_beams; i++)
    {
        if (ar_beams[i].bm_type == BEAM_NORMAL && ar_beams[i].bounded == NOSHOCK &&
            std::fabs(ar_beams[i].L - ar_beams[i].refL) > 0.002f)
        {
            count++;
        }
    }
    return count;
}

int Actor::GetActiveGroundContacts() const
{
    int count = 0;
    for (int i = 0; i < ar_num_nodes; i++)
        if (ar_nodes[i].nd_has_ground_contact || ar_nodes[i].nd_has_mesh_contact) count++;
    return count;
}
