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
    ground_model_t& submesh_ground_model);

} // namespace RoR
