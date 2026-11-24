/*
    This source file is part of Rigs of Rods Android Port
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2024 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#include "FlexBody.h"
#include "RoRActor.h"
#include "ApproxMath.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>

using namespace Ogre;
using namespace RoR;

namespace {

template <typename T>
bool ReadPod(const uint8_t* data, size_t size, size_t& offset, T& outVal)
{
    if (offset + sizeof(T) > size) return false;
    std::memcpy(&outVal, data + offset, sizeof(T));
    offset += sizeof(T);
    return true;
}

} // namespace

bool RoR::ParseRorMeshBinary(const uint8_t* data, size_t size, RawMeshData& outMesh)
{
    outMesh = RawMeshData{};
    if (!data || size < 16) return false;
    if (std::memcmp(data, "RORM", 4) != 0) return false;

    size_t off = 4;
    uint32_t version = 0;
    uint32_t matLen = 0;
    if (!ReadPod(data, size, off, version) || version != 1) return false;
    if (!ReadPod(data, size, off, matLen) || off + matLen > size) return false;

    outMesh.materialName.assign(reinterpret_cast<const char*>(data + off), matLen);
    off += matLen;

    uint32_t vcount = 0;
    uint32_t icount = 0;
    if (!ReadPod(data, size, off, vcount) || !ReadPod(data, size, off, icount)) return false;

    size_t vbytes = static_cast<size_t>(vcount) * 8 * sizeof(float);
    size_t ibytes = static_cast<size_t>(icount) * sizeof(uint32_t);
    if (off + vbytes + ibytes > size) return false;

    outMesh.positions.resize(vcount);
    outMesh.normals.resize(vcount);
    outMesh.uvs.resize(vcount);
    for (uint32_t i = 0; i < vcount; ++i)
    {
        float f[8];
        std::memcpy(f, data + off, sizeof(f));
        off += sizeof(f);
        outMesh.positions[i] = Vector3(f[0], f[1], f[2]);
        outMesh.normals[i] = Vector3(f[3], f[4], f[5]);
        outMesh.uvs[i] = Vector2(f[6], f[7]);
    }

    outMesh.indices.resize(icount);
    if (icount > 0)
    {
        std::memcpy(outMesh.indices.data(), data + off, ibytes);
    }
    return outMesh.IsValid();
}

bool RoR::ComputeNodeFrameTransform(
    const Actor& actor,
    NodeNum_t refNode,
    NodeNum_t xNode,
    NodeNum_t yNode,
    const Vector3& offset,
    const Vector3& rotDeg,
    Vector3& outPos,
    Quaternion& outRot)
{
    if (!actor.ar_nodes || actor.ar_num_nodes <= 0) return false;

    // Exact Euler rotation order from FlexFactory::CreateFlexBody: Z * Y * X
    Quaternion rot = Quaternion(Degree(rotDeg.z), Vector3::UNIT_Z);
    rot = rot * Quaternion(Degree(rotDeg.y), Vector3::UNIT_Y);
    rot = rot * Quaternion(Degree(rotDeg.x), Vector3::UNIT_X);

    if (refNode != NODENUM_INVALID && xNode != NODENUM_INVALID && yNode != NODENUM_INVALID &&
        refNode < actor.ar_num_nodes && xNode < actor.ar_num_nodes && yNode < actor.ar_num_nodes)
    {
        const node_t* nodes = actor.ar_nodes;
        Vector3 diffX = nodes[xNode].AbsPosition - nodes[refNode].AbsPosition;
        Vector3 diffY = nodes[yNode].AbsPosition - nodes[refNode].AbsPosition;
        Vector3 normal = diffY.crossProduct(diffX).normalisedCopy();

        outPos = nodes[refNode].AbsPosition + offset.x * diffX + offset.y * diffY + offset.z * normal;

        Vector3 refX = diffX.normalisedCopy();
        Vector3 refY = refX.crossProduct(normal);
        outRot = Quaternion(refX, normal, refY) * rot;
        return true;
    }

    outPos = actor.ar_nodes[0].AbsPosition + offset;
    outRot = rot;
    return true;
}

bool FlexBodyInstance::Init(const Actor& actor, const FlexBodyDef& def, const RawMeshData& mesh)
{
    if (!mesh.IsValid() || !actor.ar_nodes || actor.ar_num_nodes <= 0)
        return false;

    m_mesh_name = def.meshName;
    m_material_name = mesh.materialName;
    m_uvs = mesh.uvs;
    m_indices = mesh.indices;

    Vector3 position = Vector3::ZERO;
    Quaternion orientation = Quaternion::IDENTITY;
    ComputeNodeFrameTransform(actor, def.refNode, def.xNode, def.yNode, def.offset, def.rotDeg, position, orientation);

    // Gather valid forset node indices
    std::vector<NodeNum_t> nodeIndices;
    if (!def.forsetNodes.empty())
    {
        nodeIndices.reserve(def.forsetNodes.size());
        for (NodeNum_t nid : def.forsetNodes)
        {
            if (nid >= 0 && nid < actor.ar_num_nodes)
                nodeIndices.push_back(nid);
        }
    }
    if (nodeIndices.size() < 3)
    {
        nodeIndices.clear();
        for (int i = 0; i < actor.ar_num_nodes; ++i)
        {
            if (!actor.ar_nodes[i].nd_tyre_node)
                nodeIndices.push_back(static_cast<NodeNum_t>(i));
        }
    }
    if (nodeIndices.size() < 3) return false;

    const node_t* nodes = actor.ar_nodes;
    const size_t vcount = mesh.positions.size();
    m_locators.resize(vcount);
    m_src_normals.resize(vcount);
    m_dst_positions.resize(vcount);
    m_dst_normals.resize(vcount);
    m_damage_alphas.assign(vcount, 0.0f);

    static constexpr float ORTHO_COS_LIMIT = 0.70710678f; // sqrt(2)/2 (45 degrees)

    for (size_t i = 0; i < vcount; ++i)
    {
        Vector3 worldVert = (orientation * mesh.positions[i]) + position;
        FlexLocator& loc = m_locators[i];

        // 1. Nearest node as local origin (ref)
        float bestDist = std::numeric_limits<float>::max();
        NodeNum_t bestNode = nodeIndices[0];
        for (NodeNum_t nid : nodeIndices)
        {
            float d2 = worldVert.squaredDistance(nodes[nid].AbsPosition);
            if (d2 < bestDist)
            {
                bestDist = d2;
                bestNode = nid;
            }
        }
        loc.ref = bestNode;

        // 2. Second nearest node as X axis (nx)
        bestDist = std::numeric_limits<float>::max();
        bestNode = nodeIndices[0];
        for (NodeNum_t nid : nodeIndices)
        {
            if (nid == loc.ref) continue;
            float d2 = worldVert.squaredDistance(nodes[nid].AbsPosition);
            if (d2 < bestDist)
            {
                bestDist = d2;
                bestNode = nid;
            }
        }
        loc.nx = bestNode;

        // 3. Nearest orthogonal node as Y axis (ny)
        bestDist = std::numeric_limits<float>::max();
        NodeNum_t bestOrtho = NODENUM_INVALID;
        Vector3 vx = (nodes[loc.nx].AbsPosition - nodes[loc.ref].AbsPosition).normalisedCopy();
        for (NodeNum_t nid : nodeIndices)
        {
            if (nid == loc.ref || nid == loc.nx) continue;
            float d2 = worldVert.squaredDistance(nodes[nid].AbsPosition);
            if (d2 < bestDist)
            {
                Vector3 vt = (nodes[nid].AbsPosition - nodes[loc.ref].AbsPosition).normalisedCopy();
                if (std::fabs(vx.dotProduct(vt)) > ORTHO_COS_LIMIT) continue;
                bestDist = d2;
                bestOrtho = nid;
            }
        }
        if (bestOrtho == NODENUM_INVALID)
        {
            // Fallback to closest third non-collinear node
            bestDist = std::numeric_limits<float>::max();
            for (NodeNum_t nid : nodeIndices)
            {
                if (nid == loc.ref || nid == loc.nx) continue;
                float d2 = worldVert.squaredDistance(nodes[nid].AbsPosition);
                if (d2 < bestDist)
                {
                    bestDist = d2;
                    bestOrtho = nid;
                }
            }
            if (bestOrtho == NODENUM_INVALID) bestOrtho = loc.nx;
        }
        loc.ny = bestOrtho;

        // Compute local coordinates & normal in the 3-node Euclidean basis
        Vector3 diffX = nodes[loc.nx].AbsPosition - nodes[loc.ref].AbsPosition;
        Vector3 diffY = nodes[loc.ny].AbsPosition - nodes[loc.ref].AbsPosition;
        Vector3 diffZ = diffX.crossProduct(diffY).normalisedCopy();

        Matrix3 mat;
        mat.SetColumn(0, diffX);
        mat.SetColumn(1, diffY);
        mat.SetColumn(2, diffZ);
        Matrix3 invMat = mat.Inverse();

        loc.coords = invMat * (worldVert - nodes[loc.ref].AbsPosition);
        m_src_normals[i] = invMat * (orientation * mesh.normals[i]);
    }

    Compute(actor);
    return true;
}

void FlexBodyInstance::Compute(const Actor& actor)
{
    const node_t* nodes = actor.ar_nodes;
    if (!nodes) return;

    const size_t vcount = m_locators.size();
    for (size_t i = 0; i < vcount; ++i)
    {
        const FlexLocator& loc = m_locators[i];
        const Vector3& pRef = nodes[loc.ref].AbsPosition;
        Vector3 diffX = nodes[loc.nx].AbsPosition - pRef;
        Vector3 diffY = nodes[loc.ny].AbsPosition - pRef;
        Vector3 nCross = fast_normalise(diffX.crossProduct(diffY));

        m_dst_positions[i].x = pRef.x + diffX.x * loc.coords.x + diffY.x * loc.coords.y + nCross.x * loc.coords.z;
        m_dst_positions[i].y = pRef.y + diffX.y * loc.coords.x + diffY.y * loc.coords.y + nCross.y * loc.coords.z;
        m_dst_positions[i].z = pRef.z + diffX.z * loc.coords.x + diffY.z * loc.coords.y + nCross.z * loc.coords.z;

        const Vector3& sn = m_src_normals[i];
        Vector3 dn(
            diffX.x * sn.x + diffY.x * sn.y + nCross.x * sn.z,
            diffX.y * sn.x + diffY.y * sn.y + nCross.y * sn.z,
            diffX.z * sn.x + diffY.z * sn.y + nCross.z * sn.z);
        m_dst_normals[i] = fast_normalise(dn);

        if (m_damage_alphas[i] < 1.0f &&
            (nodes[loc.ref].nd_damaged || nodes[loc.nx].nd_damaged || nodes[loc.ny].nd_damaged))
        {
            m_damage_alphas[i] = 1.0f;
        }
    }
}

void FlexBodyInstance::Reset(const Actor& actor)
{
    std::fill(m_damage_alphas.begin(), m_damage_alphas.end(), 0.0f);
    Compute(actor);
}

// ----------------------------------------------------------------------------
// FlexWheelVisual (exact port of FlexMeshWheel.cpp)
// ----------------------------------------------------------------------------
bool FlexWheelVisual::Init(const Actor& actor, int wheelIndex)
{
    if (wheelIndex < 0 || wheelIndex >= actor.ar_num_wheels) return false;
    const wheel_t& wh = actor.ar_wheels[wheelIndex];
    if (wh.wh_num_nodes < 6 || wh.wh_base_node_idx < 0 || !wh.wh_axis_node_0 || !wh.wh_axis_node_1)
        return false;

    m_wheel_index = wheelIndex;
    m_num_rays = wh.wh_num_nodes / 2;
    m_base_node_idx = wh.wh_base_node_idx;
    m_rim_radius = (wh.wh_rim_radius > 0.01f) ? wh.wh_rim_radius : (wh.wh_radius * 0.55f);
    m_rim_reverse = wh.wh_rim_reverse;
    m_rim_mesh_name = wh.wh_rim_mesh;
    m_band_material_name = wh.wh_band_material;

    const int vcount = 6 * (m_num_rays + 1);
    m_tire_positions.resize(vcount);
    m_tire_normals.resize(vcount);
    m_tire_uvs.resize(vcount);

    for (int i = 0; i <= m_num_rays; ++i)
    {
        float u = static_cast<float>(i) / static_cast<float>(m_num_rays);
        m_tire_uvs[i * 6 + 0] = Vector2(u, 0.00f);
        m_tire_uvs[i * 6 + 1] = Vector2(u, 0.23f);
        m_tire_uvs[i * 6 + 2] = Vector2(u, 0.27f);
        m_tire_uvs[i * 6 + 3] = Vector2(u, 0.73f);
        m_tire_uvs[i * 6 + 4] = Vector2(u, 0.77f);
        m_tire_uvs[i * 6 + 5] = Vector2(u, 1.00f);
    }

    m_tire_indices.resize(3 * 10 * m_num_rays);
    for (int i = 0; i < m_num_rays; ++i)
    {
        uint32_t b = static_cast<uint32_t>(i * 6);
        uint32_t n = static_cast<uint32_t>((i + 1) * 6);
        uint32_t* idx = &m_tire_indices[3 * 10 * i];

        idx[0]  = b + 0; idx[1]  = b + 1; idx[2]  = n + 0;
        idx[3]  = b + 1; idx[4]  = n + 1; idx[5]  = n + 0;

        idx[6]  = b + 1; idx[7]  = b + 2; idx[8]  = n + 1;
        idx[9]  = b + 2; idx[10] = n + 2; idx[11] = n + 1;

        idx[12] = b + 2; idx[13] = b + 3; idx[14] = n + 2;
        idx[15] = b + 3; idx[16] = n + 3; idx[17] = n + 2;

        idx[18] = b + 3; idx[19] = b + 4; idx[20] = n + 3;
        idx[21] = b + 4; idx[22] = n + 4; idx[23] = n + 3;

        idx[24] = b + 4; idx[25] = b + 5; idx[26] = n + 4;
        idx[27] = b + 5; idx[28] = n + 5; idx[29] = n + 4;
    }

    m_norm_y = 1.0f;
    UpdateTire(actor);
    float ny = (m_tire_positions[0] - m_tire_positions[1]).crossProduct(m_tire_positions[1] - m_tire_positions[7]).length();
    if (ny > 1e-6f) m_norm_y = ny;
    UpdateTire(actor);
    return true;
}

void FlexWheelVisual::UpdateTire(const Actor& actor)
{
    if (m_wheel_index < 0 || m_wheel_index >= actor.ar_num_wheels) return;
    const wheel_t& wh = actor.ar_wheels[m_wheel_index];
    const node_t* nodes = actor.ar_nodes;
    if (!nodes || !wh.wh_axis_node_0 || !wh.wh_axis_node_1) return;

    const Vector3& a0 = wh.wh_axis_node_0->AbsPosition;
    const Vector3& a1 = wh.wh_axis_node_1->AbsPosition;
    Vector3 axis = (a0 - a1).normalisedCopy();

    for (int i = 0; i < m_num_rays; ++i)
    {
        const Vector3& pOut = nodes[m_base_node_idx + i * 2].AbsPosition;
        const Vector3& pIn = nodes[m_base_node_idx + i * 2 + 1].AbsPosition;

        Plane pl0(axis, a0);
        Vector3 ray0 = pl0.projectVector(pOut - a0).normalisedCopy();
        m_tire_positions[i * 6 + 0] = a0 + m_rim_radius * ray0;
        m_tire_positions[i * 6 + 1] = pOut - 0.05f * (pOut - a0);
        m_tire_positions[i * 6 + 2] = pOut - 0.10f * (pOut - pIn);
        m_tire_positions[i * 6 + 3] = pIn - 0.10f * (pIn - pOut);
        m_tire_positions[i * 6 + 4] = pIn - 0.05f * (pIn - a1);

        Plane pl1(-axis, a1);
        Vector3 ray1 = pl1.projectVector(pIn - a1).normalisedCopy();
        m_tire_positions[i * 6 + 5] = a1 + m_rim_radius * ray1;
    }

    for (int i = 0; i < m_num_rays; ++i)
    {
        int next = (i + 1) % m_num_rays;
        const Vector3& pIn = nodes[m_base_node_idx + i * 2 + 1].AbsPosition;
        Plane pl1(-axis, a1);
        Vector3 ray = pl1.projectVector(pIn - a1).normalisedCopy();

        m_tire_normals[i * 6 + 0] = axis;
        m_tire_normals[i * 6 + 1] = ((m_tire_positions[i * 6 + 0] - m_tire_positions[i * 6 + 1])
            .crossProduct(m_tire_positions[i * 6 + 0] - m_tire_positions[next * 6 + 1]) / m_norm_y).normalisedCopy();
        m_tire_normals[i * 6 + 2] = ray;
        m_tire_normals[i * 6 + 3] = ray;
        m_tire_normals[i * 6 + 4] = ((m_tire_positions[i * 6 + 4] - m_tire_positions[i * 6 + 5])
            .crossProduct(m_tire_positions[i * 6 + 4] - m_tire_positions[next * 6 + 4]) / m_norm_y).normalisedCopy();
        m_tire_normals[i * 6 + 5] = -axis;
    }

    for (int k = 0; k < 6; ++k)
    {
        m_tire_positions[m_num_rays * 6 + k] = m_tire_positions[k];
        m_tire_normals[m_num_rays * 6 + k] = m_tire_normals[k];
    }
}

bool FlexWheelVisual::ComputeRimTransform(const Actor& actor, Vector3& outPos, Quaternion& outRot) const
{
    if (m_wheel_index < 0 || m_wheel_index >= actor.ar_num_wheels) return false;
    const wheel_t& wh = actor.ar_wheels[m_wheel_index];
    const node_t* nodes = actor.ar_nodes;
    if (!nodes || !wh.wh_axis_node_0 || !wh.wh_axis_node_1 || m_base_node_idx < 0) return false;

    const Vector3& a0 = wh.wh_axis_node_0->AbsPosition;
    const Vector3& a1 = wh.wh_axis_node_1->AbsPosition;
    outPos = (a0 + a1) * 0.5f;

    Vector3 axis = (a0 - a1).normalisedCopy();
    if (m_rim_reverse) axis = -axis;
    Vector3 ray = nodes[m_base_node_idx].AbsPosition - a0;
    Vector3 onormal = axis.crossProduct(ray).normalisedCopy();
    ray = axis.crossProduct(onormal).normalisedCopy();
    outRot = Quaternion(axis, onormal, ray);
    return true;
}
