/*
    This source file is part of Rigs of Rods
    Copyright 2009 Lefteris Stamatogiannakis

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#pragma once

#include "OgreMathCompat.h"
#include "SimConstants.h"
#include <array>
#include <unordered_set>
#include <vector>

namespace RoR {

class Actor;

class PointColDetector
{
public:
    struct pointid_t
    {
        ActorInstanceID_t actorid = ACTORINSTANCEID_INVALID;
        NodeNum_t nodenum = NODENUM_INVALID;
    };

    std::vector<int> hit_list;
    std::unordered_set<ActorInstanceID_t> hit_list_actorset;
    std::vector<pointid_t> hit_pointid_list;

    explicit PointColDetector(Actor* actor) : m_actor(actor), m_object_list_size(-1) {}

    void UpdateIntraPoint(bool contactables = false);
    void query(const Ogre::Vector3& vec1, const Ogre::Vector3& vec2, const Ogre::Vector3& vec3, float enlargeBB);

private:
    struct refelem_t
    {
        int pidrefid = -1;
        std::array<float, 3> point = {0.f, 0.f, 0.f};
        void setPoint(const Ogre::Vector3& pos) { point[0] = pos.x; point[1] = pos.y; point[2] = pos.z; }
    };

    struct kdnode_t
    {
        float min = 0.f;
        int end = 0;
        float max = 0.f;
        int refid = -1;
        float middle = 0.f;
        int begin = 0;
    };

    Actor* m_actor = nullptr;
    std::vector<ActorInstanceID_t> m_collision_partners;
    std::vector<refelem_t> m_ref_list;
    std::vector<kdnode_t> m_kdtree;
    Ogre::Vector3 m_bbmin = Ogre::Vector3::ZERO;
    Ogre::Vector3 m_bbmax = Ogre::Vector3::ZERO;
    int m_object_list_size = -1;

    void queryrec(int kdindex, int axis);
    void build_kdtree_incr(int axis, int index);
    void partintwo(int start, int median, int end, int axis, float& minex, float& maxex);
    void update_structures_for_contacters(bool ignoreinternal);
    void refresh_node_positions();
};

} // namespace RoR
