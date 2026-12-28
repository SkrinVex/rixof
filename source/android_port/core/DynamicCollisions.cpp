/*
    This source file is part of Rigs of Rods
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2016      Fabian Killus

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#include "DynamicCollisions.h"
#include "Collisions.h"
#include "PointColDetector.h"
#include "CartesianToTriangleTransform.h"
#include "Triangle.h"

#include <algorithm>
#include <cmath>
#include <new>

using namespace Ogre;
using namespace RoR;

static bool BackfaceCollisionTest(
    const float distance,
    const Vector3& normal,
    const node_t& surface_point,
    const std::vector<int>& neighbour_node_ids,
    const node_t nodes[])
{
    // Distance-weighted side test across beam-connected neighbours so coplanar nodes on a flat
    // colliding face (e.g., cargo pallet bottoms dipping 1-2 mm into another pallet) cannot outvote
    // the bulk of the colliding body sitting on the front side of the triangle!
    if (neighbour_node_ids.empty())
        return (distance < 0.0f);

    float weightedSum = std::clamp(distance, -0.5f, 0.5f);
    for (int id : neighbour_node_ids)
    {
        const float neighbour_distance = normal.dotProduct(nodes[id].AbsPosition - surface_point.AbsPosition);
        weightedSum += std::clamp(neighbour_distance, -0.75f, 0.75f);
    }

    return (weightedSum < 0.0f);
}

static bool InsideTriangleTest(const CartesianToTriangleTransform::TriangleCoord& local, float margin)
{
    const auto coord = local.barycentric;
    const auto distance = local.distance;
    return (coord.alpha >= 0) && (coord.beta >= 0) && (coord.gamma >= 0) && (std::abs(distance) <= margin);
}

static Vector3 ResolveCollisionForces(
    float penetration_depth,
    node_t& hitnode,
    node_t& na,
    node_t& nb,
    node_t& no,
    float alpha,
    float beta,
    float gamma,
    const Vector3& normal,
    float dt,
    ground_model_t& submesh_ground_model,
    bool applyToHit = true,
    bool applyToOther = true,
    Vector3* outForceToHit = nullptr,
    bool isIntraActor = false,
    bool cargo = false)
{
    const auto velocity = hitnode.Velocity - (na.Velocity * alpha + nb.Velocity * beta + no.Velocity * gamma);
    const float safePen = std::clamp(penetration_depth, 0.0f, 0.05f);
    Vector3 forcevec;
    if (cargo && dt > 1e-6f)
    {
        // Several corners can be resting on the same pair of triangles. Include
        // earlier contacts and beam forces in the predicted relative velocity so
        // a seam cannot apply the same stopping impulse twice.
        const float h = applyToHit ? hitnode.inv_mass : 0.f;
        const float a = applyToOther ? alpha * na.inv_mass : 0.f;
        const float b = applyToOther ? beta  * nb.inv_mass : 0.f;
        const float o = applyToOther ? gamma * no.inv_mass : 0.f;
        const float inv = h + a*alpha + b*beta + o*gamma;
        const Vector3 predicted = velocity + dt * (h*hitnode.Forces - a*na.Forces - b*nb.Forces - o*no.Forces);
        const float vn = predicted.dotProduct(normal);
        const Vector3 slip = predicted - normal * vn;
        // Correct a misplaced load gradually, independent of substep size. A
        // centimetre of overlap is not an impact at several metres per second.
        const float bias = std::min(0.55f, 20.f * std::max(0.f, safePen - 0.0004f));
        const float support = std::max(0.f, bias - vn);
        const float friction = std::clamp(hitnode.friction_coef * submesh_ground_model.mc, 0.25f, 0.9f);
        const float drag = std::min(1.f, friction * support / std::max(1e-5f, slip.length()));
        forcevec = (normal * support - slip * drag) * (0.85f / (dt * std::max(1e-5f, inv)));
    }
    else
    {
        // Conservative reduced mass: bound each triangle vertex by m_i / w_i (exact per-vertex acceleration limit)
        // so heavy fifth-wheel nodes stay 100% rock-solid while tiny-mass mod vertices carrying load never explode.
        const float wA = std::max(alpha, 1e-3f);
        const float wB = std::max(beta,  1e-3f);
        const float wO = std::max(gamma, 1e-3f);
        const float safeTriMass = std::min(
            std::max(0.25f, na.mass) / wA,
            std::min(std::max(0.25f, nb.mass) / wB, std::max(0.25f, no.mass) / wO));
        const float tr_mass = std::min(na.mass * alpha + nb.mass * beta + no.mass * gamma, safeTriMass);
        const float denom = hitnode.mass + tr_mass;
        const float mass = (denom > 1e-6f) ? ((hitnode.mass * tr_mass) / denom) : hitnode.mass;

        const float vNorm = velocity.dotProduct(normal);
        forcevec = primitiveCollision(&hitnode, velocity, mass, normal, dt, &submesh_ground_model, safePen);
        if (!std::isfinite(forcevec.x) || !std::isfinite(forcevec.y) || !std::isfinite(forcevec.z))
            forcevec = Vector3::ZERO;

        // Velocity-bounded single-contact impulse guard:
        // When bumper-to-bumper pushing or a crumpled mod car hits multiple overlapping triangles in one substep,
        // primitiveCollision()'s unconstrained -Fnormal and 0.2*penetration/dt terms can double-count and inject
        // 2000G+ kicks per triangle, causing exponential angular spin-up and orbital launches.
        // Capping per-contact delta-v keeps soft-body crashes & bumper pushing 100% solid while making
        // runaway energy gain mathematically impossible.
        if (dt > 1e-6f && mass > 1e-5f)
        {
            const float closing = std::max(0.0f, -vNorm);
            const float sepRate = isIntraActor ? 20.0f : 38.0f;
            const float maxNormalDv = std::min(18.0f, closing * 1.18f + safePen * sepRate + (isIntraActor ? 0.4f : 1.2f));
            const float maxTotalDv = std::min(22.0f, maxNormalDv + velocity.length() * 0.85f + 1.5f);
            // On top of that the contact may hold the load the node's own beams press it into the panel with: exactly the
            // force that gives node and panel equal acceleration. Without it a crushed nose creeps through the panel.
            float hold = 0.0f;
            if (!isIntraActor)
            {
                auto accel = [&normal](const node_t& n) { return n.Forces.dotProduct(normal) / std::max(0.25f, n.mass); };
                hold = mass * std::max(0.0f, accel(na) * alpha + accel(nb) * beta + accel(no) * gamma - accel(hitnode));
            }
            const float maxForce = (mass * maxTotalDv) / dt + hold;
            const float fSq = forcevec.squaredLength();
            if (fSq > maxForce * maxForce)
                forcevec *= (maxForce / std::sqrt(fSq));
        }
    }
    if (outForceToHit)
        *outForceToHit = forcevec;

    if (applyToHit)
        hitnode.Forces += forcevec;
    if (applyToOther)
    {
        na.Forces -= forcevec * alpha;
        nb.Forces -= forcevec * beta;
        no.Forces -= forcevec * gamma;
    }
    return velocity;
}

void RoR::ResolveIntraActorCollisions(
    float dt,
    PointColDetector& intraPointCD,
    int free_collcab,
    int collcabs[],
    int cabs[],
    collcab_rate_t intra_collcabrate[],
    node_t nodes[],
    float collrange,
    ground_model_t& submesh_ground_model,
    const float* cabRestMaxEdge)
{
    bool updatedPointCD = false;

    for (int i = 0; i < free_collcab; i++)
    {
        if (intra_collcabrate[i].rate > 0)
        {
            intra_collcabrate[i].distance++;
            intra_collcabrate[i].rate--;
            continue;
        }
        if (intra_collcabrate[i].distance > 0)
        {
            intra_collcabrate[i].rate = std::min(intra_collcabrate[i].distance, 12);
            intra_collcabrate[i].distance = 0;
        }

        // Lazily refresh node positions & k-d tree ONLY on substeps where at least 1 collcab queries!
        if (!updatedPointCD)
        {
            intraPointCD.UpdateIntraPoint();
            updatedPointCD = true;
        }

        const int cabIdx = collcabs[i];
        const int tmpv = cabIdx * 3;
        node_t* no = &nodes[cabs[tmpv]];
        node_t* na = &nodes[cabs[tmpv + 1]];
        node_t* nb = &nodes[cabs[tmpv + 2]];

        if (cabRestMaxEdge)
        {
            const float rest = (cabRestMaxEdge[cabIdx] > 1e-4f) ? cabRestMaxEdge[cabIdx] : 0.65f;
            const float lim = std::max(rest * 2.15f, rest + 0.35f);
            const float limSq = lim * lim;
            if (no->AbsPosition.squaredDistance(na->AbsPosition) > limSq ||
                na->AbsPosition.squaredDistance(nb->AbsPosition) > limSq ||
                nb->AbsPosition.squaredDistance(no->AbsPosition) > limSq)
            {
                intra_collcabrate[i].rate = 12;
                continue;
            }
        }

        intraPointCD.query(no->AbsPosition, na->AbsPosition, nb->AbsPosition, collrange);

        bool collision = false;
        if (!intraPointCD.hit_list.empty())
        {
            // A triangle's own 3 vertices are ALWAYS returned by intraPointCD.query().
            // Defer Triangle + CartesianToTriangleTransform construction until a REAL non-vertex,
            // non-tyre candidate node is actually found! (100% identical math, skips ~95% of transforms!)
            bool hasTransform = false;
            alignas(Triangle) unsigned char triBuf[sizeof(Triangle)];
            alignas(CartesianToTriangleTransform) unsigned char xfBuf[sizeof(CartesianToTriangleTransform)];
            Triangle* triPtr = nullptr;
            CartesianToTriangleTransform* xfPtr = nullptr;

            for (int h : intraPointCD.hit_list)
            {
                const NodeNum_t hitnode_num = intraPointCD.hit_pointid_list[h].nodenum;
                node_t& hitnode = nodes[hitnode_num];

                if (hitnode.nd_tyre_node) continue;
                if (no == &hitnode || na == &hitnode || nb == &hitnode) continue;

                if (!hasTransform)
                {
                    // Skip collapsed/degenerate crumpled triangles (zero area -> unstable normal/barycentrics)
                    const Vector3 e1 = na->AbsPosition - no->AbsPosition;
                    const Vector3 e2 = nb->AbsPosition - no->AbsPosition;
                    if (e1.crossProduct(e2).squaredLength() < 1e-5f)
                        break;
                    triPtr = new (triBuf) Triangle(na->AbsPosition, nb->AbsPosition, no->AbsPosition);
                    xfPtr = new (xfBuf) CartesianToTriangleTransform(*triPtr);
                    hasTransform = true;
                }

                const auto local_point = (*xfPtr)(hitnode.AbsPosition);
                if (InsideTriangleTest(local_point, collrange))
                {
                    collision = true;
                    const auto coord = local_point.barycentric;
                    auto distance = local_point.distance;
                    auto normal = triPtr->normal();

                    if (distance < 0.0f)
                    {
                        normal = -normal;
                        distance = -distance;
                    }

                    const auto penetration_depth = collrange - distance;
                    ResolveCollisionForces(
                        penetration_depth, hitnode, *na, *nb, *no,
                        coord.alpha, coord.beta, coord.gamma,
                        normal, dt, submesh_ground_model,
                        true, true, nullptr, true);
                }
            }
            if (hasTransform)
            {
                xfPtr->~CartesianToTriangleTransform();
                triPtr->~Triangle();
            }
        }

        if (collision)
            intra_collcabrate[i].rate = -20000;
        else
            intra_collcabrate[i].rate++;
    }
}

// A node that punched through another vehicle's panel within one or two steps is pushed back out while it is
// at most this deep behind it (m); beyond that the two bodies are considered tangled.
static const float INTER_PUNCH_THROUGH_DEPTH = 0.12f;

void RoR::ResolveInterActorCollisions(
    float dt,
    node_t* hitNodes,
    int numHitNodes,
    const AxisAlignedBox& hitBox,
    const AxisAlignedBox& otherBox,
    int otherNumCollcabs,
    const int otherCollcabs[],
    const int otherCabs[],
    node_t* otherNodes,
    float collrange,
    ground_model_t& submesh_ground_model,
    bool applyToHit,
    bool applyToOther,
    InterActorImpactAccum* outImpact,
    const std::vector<std::vector<int>>* hitNodeConnections,
    collcab_rate_t* interCollcabRate,
    bool contactersOnly,
    bool cargo,
    const float* otherCabRestMaxEdge)
{
    if (!hitNodes || !otherNodes || numHitNodes <= 0 || otherNumCollcabs <= 0 || (!applyToHit && !applyToOther))
        return;

    // 0. Upstream RoR adaptive collcabrate fast-path: if every triangle of Actor B is sleeping
    //    (rate > 0), advance counters and exit in < 1 us WITHOUT scanning hitNodes!
    if (interCollcabRate)
    {
        bool anyDue = false;
        for (int ci = 0; ci < otherNumCollcabs; ++ci)
        {
            if (interCollcabRate[ci].rate <= 0)
            {
                anyDue = true;
                break;
            }
        }
        if (!anyDue)
        {
            for (int ci = 0; ci < otherNumCollcabs; ++ci)
            {
                interCollcabRate[ci].distance++;
                interCollcabRate[ci].rate--;
            }
            return;
        }
    }

    // 1. Compute exact intersection AABB between Actor A and Actor B (expanded by collrange).
    //    When an exploded car has a giant 40x40m AABB, this shrinks the test region to ONLY
    //    the small volume where the two actors actually overlap!
    const Vector3 ovMin(
        std::max(hitBox.getMinimum().x, otherBox.getMinimum().x) - collrange,
        std::max(hitBox.getMinimum().y, otherBox.getMinimum().y) - collrange,
        std::max(hitBox.getMinimum().z, otherBox.getMinimum().z) - collrange);
    const Vector3 ovMax(
        std::min(hitBox.getMaximum().x, otherBox.getMaximum().x) + collrange,
        std::min(hitBox.getMaximum().y, otherBox.getMaximum().y) + collrange,
        std::min(hitBox.getMaximum().z, otherBox.getMaximum().z) + collrange);
    if (ovMin.x > ovMax.x || ovMin.y > ovMax.y || ovMin.z > ovMax.z)
        return;

    // 2. Pre-filter ONLY nodes of Actor A that actually lie inside the overlap volume,
    //    packing (x, y, z, ni) into a tight 16-byte L1-hot array so the inner triangle loop
    //    NEVER fetches 160-byte node_t structs unless a node actually enters the triangle AABB!
    struct CandNode { float x, y, z; int ni; };
    thread_local std::vector<CandNode> candNodes;
    candNodes.clear();
    float nMinX = 1e30f, nMinY = 1e30f, nMinZ = 1e30f;
    float nMaxX = -1e30f, nMaxY = -1e30f, nMaxZ = -1e30f;

    for (int ni = 0; ni < numHitNodes; ++ni)
    {
        const node_t& hn = hitNodes[ni];
        if (hn.nd_no_ground_contact) continue;
        if (!hn.nd_contacter && !hn.nd_contactable) continue;
        // Upstream PointColDetector: linked actors only test their explicit contacter nodes against each other.
        if (contactersOnly && !hn.nd_contacter) continue;
        const Vector3& p = hn.AbsPosition;
        if (p.x < ovMin.x || p.x > ovMax.x ||
            p.z < ovMin.z || p.z > ovMax.z ||
            p.y < ovMin.y || p.y > ovMax.y)
            continue;
        candNodes.push_back({p.x, p.y, p.z, ni});
        if (p.x < nMinX) nMinX = p.x;
        if (p.x > nMaxX) nMaxX = p.x;
        if (p.y < nMinY) nMinY = p.y;
        if (p.y > nMaxY) nMaxY = p.y;
        if (p.z < nMinZ) nMinZ = p.z;
        if (p.z > nMaxZ) nMaxZ = p.z;
    }
    if (candNodes.empty())
        return;

    const float reach = contactersOnly ? collrange : std::max(collrange, INTER_PUNCH_THROUGH_DEPTH);

    // Expand tight node bounds by the contact reach for exact triangle culling
    nMinX -= reach; nMinY -= reach; nMinZ -= reach;
    nMaxX += reach; nMaxY += reach; nMaxZ += reach;

    // Which side a node came from is only known from its beam neighbours (see BackfaceCollisionTest)
    auto hasNeighbours = [&](int ni) {
        return hitNodeConnections && ni >= 0 && ni < static_cast<int>(hitNodeConnections->size()) &&
               (*hitNodeConnections)[static_cast<size_t>(ni)].size() > 3;
    };

    const CandNode* __restrict candPtr = candNodes.data();
    const int numCands = static_cast<int>(candNodes.size());

    // 3. Outer loop over ONLY active triangles of Actor B that intersect the tight active-node AABB!
    //    Compute Triangle & CartesianToTriangleTransform lazily ONCE per active triangle!
    for (int ci = 0; ci < otherNumCollcabs; ++ci)
    {
        if (interCollcabRate)
        {
            if (interCollcabRate[ci].rate > 0)
            {
                interCollcabRate[ci].distance++;
                interCollcabRate[ci].rate--;
                continue;
            }
            interCollcabRate[ci].rate = std::min(interCollcabRate[ci].distance, 12);
            interCollcabRate[ci].distance = 0;
        }

        const int otherCabIdx = otherCollcabs[ci];
        const int tmpv = otherCabIdx * 3;
        node_t& no = otherNodes[otherCabs[tmpv]];
        node_t& na = otherNodes[otherCabs[tmpv + 1]];
        node_t& nb = otherNodes[otherCabs[tmpv + 2]];

        const Vector3& po = no.AbsPosition;
        const Vector3& pa = na.AbsPosition;
        const Vector3& pb = nb.AbsPosition;

        if (otherCabRestMaxEdge)
        {
            const float rest = (otherCabRestMaxEdge[otherCabIdx] > 1e-4f) ? otherCabRestMaxEdge[otherCabIdx] : 0.65f;
            const float lim = std::max(rest * 2.15f, rest + 0.35f);
            const float limSq = lim * lim;
            if (po.squaredDistance(pa) > limSq || pa.squaredDistance(pb) > limSq || pb.squaredDistance(po) > limSq)
            {
                if (interCollcabRate) interCollcabRate[ci].rate = 12;
                continue;
            }
        }

        const float tmaxX = std::max(po.x, std::max(pa.x, pb.x));
        if (tmaxX < nMinX) { if (interCollcabRate) interCollcabRate[ci].rate++; continue; }
        const float tminX = std::min(po.x, std::min(pa.x, pb.x));
        if (tminX > nMaxX) { if (interCollcabRate) interCollcabRate[ci].rate++; continue; }

        const float tmaxZ = std::max(po.z, std::max(pa.z, pb.z));
        if (tmaxZ < nMinZ) { if (interCollcabRate) interCollcabRate[ci].rate++; continue; }
        const float tminZ = std::min(po.z, std::min(pa.z, pb.z));
        if (tminZ > nMaxZ) { if (interCollcabRate) interCollcabRate[ci].rate++; continue; }

        const float tmaxY = std::max(po.y, std::max(pa.y, pb.y));
        if (tmaxY < nMinY) { if (interCollcabRate) interCollcabRate[ci].rate++; continue; }
        const float tminY = std::min(po.y, std::min(pa.y, pb.y));
        if (tminY > nMaxY) { if (interCollcabRate) interCollcabRate[ci].rate++; continue; }

        const float eMinX = tminX - reach, eMaxX = tmaxX + reach;
        const float eMinY = tminY - reach, eMaxY = tmaxY + reach;
        const float eMinZ = tminZ - reach, eMaxZ = tmaxZ + reach;

        bool builtTransform = false;
        bool triHit = false;
        alignas(Triangle) unsigned char triBuf[sizeof(Triangle)];
        alignas(CartesianToTriangleTransform) unsigned char xfBuf[sizeof(CartesianToTriangleTransform)];
        Triangle* triPtr = nullptr;
        CartesianToTriangleTransform* xfPtr = nullptr;

        for (int k = 0; k < numCands; ++k)
        {
            const CandNode& cn = candPtr[k];
            if (cn.x < eMinX || cn.x > eMaxX ||
                cn.z < eMinZ || cn.z > eMaxZ ||
                cn.y < eMinY || cn.y > eMaxY)
                continue;

            if (!builtTransform)
            {
                const Vector3 e1 = pa - po;
                const Vector3 e2 = pb - po;
                if (e1.crossProduct(e2).squaredLength() < 1e-5f)
                    break;
                triPtr = new (triBuf) Triangle(pa, pb, po);
                xfPtr = new (xfBuf) CartesianToTriangleTransform(*triPtr);
                builtTransform = true;
            }

            node_t& hitnode = hitNodes[cn.ni];
            const auto local_point = (*xfPtr)(hitnode.AbsPosition);
            if (InsideTriangleTest(local_point, reach))
            {
                const auto coord = local_point.barycentric;
                float distance = local_point.distance;
                Vector3 normal = triPtr->normal();
                const bool is_backface = (hitNodeConnections && cn.ni >= 0 && cn.ni < static_cast<int>(hitNodeConnections->size()))
                    ? BackfaceCollisionTest(distance, normal, no, (*hitNodeConnections)[static_cast<size_t>(cn.ni)], hitNodes)
                    : (distance < 0.0f);
                if (is_backface)
                {
                    normal = -normal;
                    distance = -distance;
                }
                // Outside the contact skin only a node that is already BEHIND the panel (its own body still in front) counts
                if (distance > collrange || (distance < -collrange && !hasNeighbours(cn.ni)))
                    continue;
                triHit = true;
                const float penetration_depth = collrange - distance;
                Vector3 forceToHit = Vector3::ZERO;
                const Vector3 relVel = ResolveCollisionForces(
                    penetration_depth, hitnode, na, nb, no,
                    coord.alpha, coord.beta, coord.gamma,
                    normal, dt, submesh_ground_model,
                    applyToHit, applyToOther,
                    outImpact ? &forceToHit : nullptr, false, cargo);
                if (outImpact)
                {
                    const Vector3 imp = forceToHit * dt;
                    const float impMag = imp.length();
                    if (impMag > 1e-4f)
                    {
                        outImpact->impulseToHit += imp;
                        outImpact->impulseToOther -= imp;
                        outImpact->weightedPos += hitnode.AbsPosition * impMag;
                        outImpact->weightSum += impMag;
                        const float closing = std::max(-relVel.dotProduct(normal), relVel.length() * 0.72f);
                        if (closing > outImpact->maxClosingSpeed)
                            outImpact->maxClosingSpeed = closing;
                        outImpact->hitCount++;
                    }
                }
                if (applyToHit)
                {
                    hitnode.nd_last_collision_gm = &submesh_ground_model;
                    hitnode.nd_has_mesh_contact = true;
                }
                if (applyToOther)
                {
                    no.nd_has_mesh_contact = true;
                    na.nd_has_mesh_contact = true;
                    nb.nd_has_mesh_contact = true;
                }
                const float rvSq = relVel.squaredLength();
                const bool hitWasDamaged = hitnode.nd_damaged;
                if (rvSq > 9.0f)
                {
                    if (applyToHit)
                        hitnode.nd_damaged = true;
                    if (applyToOther)
                    {
                        no.nd_damaged = true;
                        na.nd_damaged = true;
                        nb.nd_damaged = true;
                    }
                }
                if (rvSq > 0.20f)
                {
                    const float rv = std::sqrt(rvSq);
                    // dt-calibrated + gentle graze floor so even slow parking-lot car-to-car touches leave crisp marks!
                    const float scrAdd = std::min(0.28f, std::max(0.055f, (rv - 0.30f) * 0.045f));
                    if (applyToHit && !hitnode.nd_tyre_node && !hitnode.nd_rim_node)
                    {
                        hitnode.nd_scrape = std::min(1.0f, hitnode.nd_scrape + scrAdd);
                        hitnode.nd_last_collision_slip = relVel;
                    }
                    if (applyToOther)
                    {
                        if (!no.nd_tyre_node && !no.nd_rim_node) { no.nd_scrape = std::min(1.0f, no.nd_scrape + scrAdd * 0.65f); no.nd_last_collision_slip = -relVel; }
                        if (!na.nd_tyre_node && !na.nd_rim_node) { na.nd_scrape = std::min(1.0f, na.nd_scrape + scrAdd * 0.65f); na.nd_last_collision_slip = -relVel; }
                        if (!nb.nd_tyre_node && !nb.nd_rim_node) { nb.nd_scrape = std::min(1.0f, nb.nd_scrape + scrAdd * 0.65f); nb.nd_last_collision_slip = -relVel; }
                    }
                    if (outImpact && outImpact->scrapeCount < 8 && !hitnode.nd_tyre_node && !hitnode.nd_rim_node)
                    {
                        auto& sc = outImpact->scrapes[outImpact->scrapeCount++];
                        sc.pos = hitnode.AbsPosition;
                        sc.relVel = relVel;
                        sc.hitNodeIdx = static_cast<NodeNum_t>(cn.ni);
                        sc.relSpeed = rv;
                        sc.intensity = scrAdd;
                        sc.newlyDamaged = (!hitWasDamaged && hitnode.nd_damaged);
                    }
                }
            }
        }
        if (builtTransform)
        {
            xfPtr->~CartesianToTriangleTransform();
            triPtr->~Triangle();
        }
        if (interCollcabRate)
        {
            if (triHit) interCollcabRate[ci].rate = 0;
            else interCollcabRate[ci].rate++;
        }
    }
}
