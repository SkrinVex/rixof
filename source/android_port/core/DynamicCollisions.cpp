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

using namespace Ogre;
using namespace RoR;

static bool InsideTriangleTest(const CartesianToTriangleTransform::TriangleCoord& local, float margin)
{
    const auto coord = local.barycentric;
    const auto distance = local.distance;
    return (coord.alpha >= 0) && (coord.beta >= 0) && (coord.gamma >= 0) && (std::abs(distance) <= margin);
}

static void ResolveCollisionForces(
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
    ground_model_t& submesh_ground_model)
{
    const auto velocity = hitnode.Velocity - (na.Velocity * alpha + nb.Velocity * beta + no.Velocity * gamma);
    const float tr_mass = na.mass * alpha + nb.mass * beta + no.mass * gamma;
    const float denom = hitnode.mass + tr_mass;
    const float mass = (denom > 1e-6f) ? ((hitnode.mass * tr_mass) / denom) : hitnode.mass;

    auto forcevec = primitiveCollision(&hitnode, velocity, mass, normal, dt, &submesh_ground_model, penetration_depth);

    hitnode.Forces += forcevec;
    na.Forces -= forcevec * alpha;
    nb.Forces -= forcevec * beta;
    no.Forces -= forcevec * gamma;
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
    ground_model_t& submesh_ground_model)
{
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

        int tmpv = collcabs[i] * 3;
        node_t* no = &nodes[cabs[tmpv]];
        node_t* na = &nodes[cabs[tmpv + 1]];
        node_t* nb = &nodes[cabs[tmpv + 2]];

        intraPointCD.query(no->AbsPosition, na->AbsPosition, nb->AbsPosition, collrange);

        bool collision = false;
        if (!intraPointCD.hit_list.empty())
        {
            const Triangle triangle(na->AbsPosition, nb->AbsPosition, no->AbsPosition);
            const CartesianToTriangleTransform transform(triangle);

            for (int h : intraPointCD.hit_list)
            {
                NodeNum_t hitnode_num = intraPointCD.hit_pointid_list[h].nodenum;
                node_t& hitnode = nodes[hitnode_num];

                if (hitnode.nd_tyre_node) continue;
                if (no == &hitnode || na == &hitnode || nb == &hitnode) continue;

                const auto local_point = transform(hitnode.AbsPosition);
                if (InsideTriangleTest(local_point, collrange))
                {
                    collision = true;
                    const auto coord = local_point.barycentric;
                    auto distance = local_point.distance;
                    auto normal = triangle.normal();

                    if (distance < 0.0f)
                    {
                        normal = -normal;
                        distance = -distance;
                    }

                    const auto penetration_depth = collrange - distance;
                    ResolveCollisionForces(
                        penetration_depth, hitnode, *na, *nb, *no,
                        coord.alpha, coord.beta, coord.gamma,
                        normal, dt, submesh_ground_model);
                }
            }
        }

        if (collision)
            intra_collcabrate[i].rate = -20000;
        else
            intra_collcabrate[i].rate++;
    }
}
