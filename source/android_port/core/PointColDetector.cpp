/*
    This source file is part of Rigs of Rods
    Copyright 2009 Lefteris Stamatogiannakis

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#include "PointColDetector.h"
#include "RoRActor.h"

#include <algorithm>
#include <cmath>

using namespace Ogre;
using namespace RoR;

void PointColDetector::UpdateIntraPoint(bool contactables)
{
    int contacters_size = contactables ? m_actor->ar_num_contactable_nodes : m_actor->ar_num_contacters;
    if (contacters_size <= 0)
    {
        m_object_list_size = 0;
        return;
    }

    if (m_object_list_size < 0)
    {
        m_collision_partners.clear();
        m_collision_partners.push_back(m_actor->ar_instance_id);
        m_object_list_size = contacters_size;
        update_structures_for_contacters(contactables);
    }
    else
    {
        refresh_node_positions();
    }

    if (m_object_list_size <= 0) return;

    m_kdtree[0].refid = -1;
    m_kdtree[0].begin = 0;
    m_kdtree[0].end = -m_object_list_size;
}

void PointColDetector::update_structures_for_contacters(bool ignoreinternal)
{
    m_ref_list.clear();
    hit_pointid_list.clear();
    m_ref_list.reserve(m_object_list_size);
    hit_pointid_list.reserve(m_object_list_size);

    int refi = 0;
    for (int i = 0; i < m_actor->ar_num_nodes; i++)
    {
        const node_t& n = m_actor->ar_nodes[i];
        // ResolveIntraActorCollisions unconditionally skips nd_tyre_node; excluding them here
        // halves the k-d tree size and refresh cost with 100% identical collision physics!
        if (n.nd_tyre_node) continue;
        // Upstream PointColDetector::update_structures_for_contacters (lines 109-112):
        // internal_collision = !ignoreinternal -> include nd_contactable ONLY when ignoreinternal == true!
        if (n.nd_contacter || (ignoreinternal && n.nd_contactable))
        {
            if (refi >= m_object_list_size) break;
            hit_pointid_list.push_back({m_actor->ar_instance_id, static_cast<NodeNum_t>(i)});
            refelem_t re;
            re.pidrefid = refi;
            re.setPoint(n.AbsPosition);
            m_ref_list.push_back(re);
            refi++;
        }
    }
    m_object_list_size = refi;
    m_kdtree.resize(static_cast<size_t>(std::max(1.0, std::pow(2.0, std::ceil(std::log2(std::max(1, m_object_list_size))) + 1.0))));
    if (hit_list.capacity() < 64)
        hit_list.reserve(64);
}

void PointColDetector::refresh_node_positions()
{
    const node_t* __restrict nodes = m_actor->ar_nodes;
    const int numNodes = m_actor->ar_num_nodes;
    const pointid_t* __restrict pids = hit_pointid_list.data();
    for (refelem_t& refelem : m_ref_list)
    {
        const NodeNum_t nodenum = pids[refelem.pidrefid].nodenum;
        if (nodenum >= 0 && nodenum < numNodes)
            refelem.setPoint(nodes[nodenum].AbsPosition);
    }
}

void PointColDetector::query(const Vector3& vec1, const Vector3& vec2, const Vector3& vec3, float enlargeBB)
{
    hit_list.clear();
    if (m_object_list_size <= 0 || m_kdtree.empty()) return;

    m_bbmin = vec1;
    m_bbmin.makeFloor(vec2);
    m_bbmin.makeFloor(vec3);
    m_bbmin -= enlargeBB;

    m_bbmax = vec1;
    m_bbmax.makeCeil(vec2);
    m_bbmax.makeCeil(vec3);
    m_bbmax += enlargeBB;

    queryrec(0, 0);
}

void PointColDetector::queryrec(int kdindex, int axis)
{
    const int kdSize = static_cast<int>(m_kdtree.size());
    for (;;)
    {
        if (kdindex < 0 || kdindex >= kdSize) return;
        if (m_kdtree[kdindex].end < 0)
            build_kdtree_incr(axis, kdindex);

        const int refid = m_kdtree[kdindex].refid;
        if (refid != -1)
        {
            const std::array<float, 3>& point = m_ref_list[refid].point;
            if (point[0] >= m_bbmin.x && point[0] <= m_bbmax.x &&
                point[1] >= m_bbmin.y && point[1] <= m_bbmax.y &&
                point[2] >= m_bbmin.z && point[2] <= m_bbmax.z)
            {
                hit_list.push_back(m_ref_list[refid].pidrefid);
            }
            return;
        }

        if (m_bbmax[axis] >= m_kdtree[kdindex].middle)
        {
            if (m_bbmin[axis] > m_kdtree[kdindex].max) return;
            int newaxis = (axis + 1 >= 3) ? 0 : axis + 1;
            int newindex = kdindex + kdindex + 1;
            if (m_bbmin[axis] <= m_kdtree[kdindex].middle)
                queryrec(newindex, newaxis);
            kdindex = newindex + 1;
            axis = newaxis;
        }
        else
        {
            if (m_bbmax[axis] < m_kdtree[kdindex].min) return;
            kdindex = 2 * kdindex + 1;
            axis = (axis + 1 >= 3) ? 0 : axis + 1;
        }
    }
}

void PointColDetector::build_kdtree_incr(int axis, int index)
{
    int end = -m_kdtree[index].end;
    m_kdtree[index].end = end;
    int begin = m_kdtree[index].begin;
    int slice_size = end - begin;
    if (slice_size <= 0) return;

    if (slice_size != 1)
    {
        int newindex = index + index + 1;
        if (slice_size == 2)
        {
            int median = begin + 1;
            if (m_ref_list[begin].point[axis] > m_ref_list[median].point[axis])
                std::swap(m_ref_list[begin], m_ref_list[median]);

            m_kdtree[index].min = m_ref_list[begin].point[axis];
            m_kdtree[index].max = m_ref_list[median].point[axis];
            m_kdtree[index].middle = m_kdtree[index].max;
            m_kdtree[index].refid = -1;

            int nextAxis = (axis + 1 >= 3) ? 0 : axis + 1;
            m_kdtree[newindex].refid = begin;
            m_kdtree[newindex].middle = m_ref_list[begin].point[nextAxis];
            m_kdtree[newindex].min = m_kdtree[newindex].middle;
            m_kdtree[newindex].max = m_kdtree[newindex].middle;
            m_kdtree[newindex].end = median;

            m_kdtree[newindex + 1].refid = median;
            m_kdtree[newindex + 1].middle = m_ref_list[median].point[nextAxis];
            m_kdtree[newindex + 1].min = m_kdtree[newindex + 1].middle;
            m_kdtree[newindex + 1].max = m_kdtree[newindex + 1].middle;
            m_kdtree[newindex + 1].end = end;
            return;
        }
        else
        {
            int median = begin + (slice_size / 2);
            partintwo(begin, median, end, axis, m_kdtree[index].min, m_kdtree[index].max);
            m_kdtree[index].middle = m_ref_list[median].point[axis];
            m_kdtree[index].refid = -1;

            m_kdtree[newindex].begin = begin;
            m_kdtree[newindex].end = -median;
            m_kdtree[newindex + 1].begin = median;
            m_kdtree[newindex + 1].end = -end;
        }
    }
    else
    {
        m_kdtree[index].refid = begin;
        m_kdtree[index].middle = m_ref_list[begin].point[axis];
        m_kdtree[index].min = m_kdtree[index].middle;
        m_kdtree[index].max = m_kdtree[index].middle;
    }
}

void PointColDetector::partintwo(int start, int median, int end, int axis, float& minex, float& maxex)
{
    int k = median;
    int l = start;
    int m = end - 1;
    float x = m_ref_list[k].point[axis];

    while (l < m)
    {
        int i = l;
        int j = m;
        while (!(j < k || k < i))
        {
            while (m_ref_list[i].point[axis] < x) i++;
            while (x < m_ref_list[j].point[axis]) j--;
            std::swap(m_ref_list[i], m_ref_list[j]);
            i++;
            j--;
        }
        if (j < k) l = i;
        if (k < i) m = j;
        x = m_ref_list[k].point[axis];
    }

    minex = x;
    maxex = x;
    for (int i = start; i < median; ++i)
        minex = std::min(m_ref_list[i].point[axis], minex);
    for (int i = median + 1; i < end; ++i)
        maxex = std::max(maxex, m_ref_list[i].point[axis]);
}
