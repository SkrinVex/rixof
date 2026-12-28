/*
    This source file is part of Rigs of Rods
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2016      Fabian Killus

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#pragma once

#include "SimData.h"

#include <vector>

namespace RoR {

class PointColDetector;

void ResolveIntraActorCollisions(
    float dt,
    PointColDetector& intraPointCD,
    int free_collcab,
    int collcabs[],
    int cabs[],
    collcab_rate_t intra_collcabrate[],
    node_t nodes[],
    float collrange,
    ground_model_t& submesh_ground_model,
    const float* cabRestMaxEdge = nullptr);

struct InterActorImpactAccum
{
    struct ScrapeContact
    {
        Ogre::Vector3 pos = Ogre::Vector3::ZERO;
        Ogre::Vector3 relVel = Ogre::Vector3::ZERO;
        NodeNum_t hitNodeIdx = NODENUM_INVALID;
        float relSpeed = 0.0f;
        float intensity = 0.0f;
        bool newlyDamaged = false;
    };
    Ogre::Vector3 impulseToOther = Ogre::Vector3::ZERO; // Total impulse (N*s) exerted ONTO the 'other' (triangle) actor
    Ogre::Vector3 impulseToHit = Ogre::Vector3::ZERO;   // Total impulse (N*s) exerted ONTO the 'hit' (node) actor
    Ogre::Vector3 weightedPos = Ogre::Vector3::ZERO;    // Contact position weighted by |impulse|
    float weightSum = 0.0f;
    float maxClosingSpeed = 0.0f;
    int hitCount = 0;
    ScrapeContact scrapes[8];
    int scrapeCount = 0;
};

void ResolveInterActorCollisions(
    float dt,
    node_t* hitNodes,
    int numHitNodes,
    const Ogre::AxisAlignedBox& hitBox,
    const Ogre::AxisAlignedBox& otherBox,
    int otherNumCollcabs,
    const int otherCollcabs[],
    const int otherCabs[],
    node_t* otherNodes,
    float collrange,
    ground_model_t& submesh_ground_model,
    bool applyToHit = true,
    bool applyToOther = true,
    InterActorImpactAccum* outImpact = nullptr,
    const std::vector<std::vector<int>>* hitNodeConnections = nullptr,
    collcab_rate_t* interCollcabRate = nullptr,
    bool contactersOnly = false,
    bool cargo = false,
    const float* otherCabRestMaxEdge = nullptr);

} // namespace RoR
