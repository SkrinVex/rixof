// SPDX-License-Identifier: GPL-3.0-or-later
#include "RoRSimulationNode.h"
#include "BodyShell.h"
#include <cmath>

using namespace godot;

/// Works out which places of a vehicle are open to the outside: once its meshes are there, and again when other parts are fitted.
/// absent: indices of the flexbodies that are not on it, in rising order.
void RoRSimulationNode::build_shell_for(int actor_idx, const PackedInt32Array& absent)
{
    sync_step();
    auto* a = m_world.GetActorAt(actor_idx);
    if (!a || a->m_traffic || !a->HasFlexBodies()) return;
    const std::vector<int> list(absent.ptr(), absent.ptr() + absent.size());
    if (!a->ar_shell || a->ar_shell->Absent() != list) a->ar_shell = RoR::BodyShell::Make(*a, list);
}

/// Ten numbers for each thing thrown: s from now, place, speed, how long it flies, drag (1/s) and the speed at which it ends up falling (m/s,
/// negative). Gives back how long each really flies: until it hits a vehicle.
PackedFloat32Array RoRSimulationNode::stop_at_vehicles(const PackedFloat32Array& thrown) const
{
    sync_step();
    std::vector<RoR::RoRWorld::Throw> list(static_cast<size_t>(thrown.size() / 10));
    const float* p = thrown.ptr();
    for (auto& t : list)
    {
        t.late = p[0];
        t.from = Ogre::Vector3(p[1], p[2], p[3]);
        t.speed = Ogre::Vector3(p[4], p[5], p[6]);
        t.life = p[7]; t.drag = p[8]; t.fall = p[9];
        p += 10;
    }
    m_world.StopAtVehicles(list);
    PackedFloat32Array out;
    out.resize(static_cast<int64_t>(list.size()));
    float* w = out.ptrw();
    for (const auto& t : list) *w++ = t.life;
    return out;
}

/// How open places on a vehicle are to the outside, 0..1 (BodyShell::Reach); points and normals in the world. For parts that are no flexbodies.
PackedFloat32Array RoRSimulationNode::get_reach_for(int actor_idx, const PackedVector3Array& points, const PackedVector3Array& normals) const
{
    sync_step();
    PackedFloat32Array out;
    const auto* a = m_world.GetActorAt(actor_idx);
    RoR::BodyDirt::Pose now;
    if (!a || !a->ar_shell || points.size() != normals.size() || !RoR::BodyDirt::PoseOf(*a, now)) return out;
    for (int64_t i = 0; i < points.size(); ++i)
    {
        const Vector3 p = points[i], n = normals[i];
        const Ogre::Vector3 w(static_cast<float>(n.x), static_cast<float>(n.y), static_cast<float>(n.z));
        out.push_back(a->ar_shell->Reach(now.ToLocal(Ogre::Vector3(static_cast<float>(p.x), static_cast<float>(p.y), static_cast<float>(p.z))),
            Ogre::Vector3(w.dotProduct(now.along), w.dotProduct(now.up), w.dotProduct(now.side)).normalisedCopy()));
    }
    return out;
}
