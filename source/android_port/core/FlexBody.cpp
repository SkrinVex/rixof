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

bool ReadSurface(const uint8_t* data, size_t size, size_t& off, bool hasUv2, RawMeshData& outMesh)
{
    uint32_t matLen = 0;
    if (!ReadPod(data, size, off, matLen) || off + matLen > size) return false;

    outMesh.materialName.assign(reinterpret_cast<const char*>(data + off), matLen);
    off += matLen;

    uint32_t vcount = 0;
    uint32_t icount = 0;
    if (!ReadPod(data, size, off, vcount) || !ReadPod(data, size, off, icount)) return false;

    const size_t stride = (hasUv2 ? 10 : 8) * sizeof(float);
    size_t vbytes = static_cast<size_t>(vcount) * stride;
    size_t ibytes = static_cast<size_t>(icount) * sizeof(uint32_t);
    if (off + vbytes + ibytes > size) return false;

    outMesh.positions.resize(vcount);
    outMesh.normals.resize(vcount);
    outMesh.uvs.resize(vcount);
    if (hasUv2) outMesh.uvs2.resize(vcount);
    for (uint32_t i = 0; i < vcount; ++i)
    {
        float f[10];
        std::memcpy(f, data + off, stride);
        off += stride;
        outMesh.positions[i] = Vector3(f[0], f[1], f[2]);
        outMesh.normals[i] = Vector3(f[3], f[4], f[5]);
        outMesh.uvs[i] = Vector2(f[6], f[7]);
        if (hasUv2) outMesh.uvs2[i] = Vector2(f[8], f[9]);
    }

    outMesh.indices.resize(icount);
    if (icount > 0)
    {
        std::memcpy(outMesh.indices.data(), data + off, ibytes);
        off += ibytes;
    }
    return std::all_of(outMesh.indices.begin(), outMesh.indices.end(),
        [vcount](uint32_t index) { return index < vcount; });
}

} // namespace

bool RoR::ParseRorMeshMulti(const uint8_t* data, size_t size, std::vector<RawMeshData>& surfaces)
{
    surfaces.clear();
    if (!data || size < 12 || std::memcmp(data, "RORM", 4) != 0) return false;
    size_t off = 4;
    uint32_t version, count = 1;
    if (!ReadPod(data, size, off, version) || version < 1 || version > 3) return false;
    if (version == 3 && !ReadPod(data, size, off, count)) return false;
    std::vector<RawMeshData> decoded;
    for (uint32_t i = 0; i < count; ++i)
    {
        RawMeshData surface;
        if (!ReadSurface(data, size, off, version == 2, surface)) return false;
        if (surface.IsValid()) decoded.push_back(std::move(surface));
    }
    surfaces.swap(decoded);
    return !surfaces.empty();
}

bool RoR::ParseRorMeshBinary(const uint8_t* data, size_t size, RawMeshData& outMesh)
{
    std::vector<RawMeshData> surfaces;
    if (!ParseRorMeshMulti(data, size, surfaces) || surfaces.size() != 1) return false;
    outMesh = std::move(surfaces.front());
    return true;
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
    m_camera_mode = def.cameraMode;
    m_material_name = mesh.materialName;
    m_uvs = mesh.uvs;
    m_uvs2 = mesh.uvs2;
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
    m_scrape_alphas.assign(vcount, 0.0f);
    m_scrape_dirs.assign(vcount, Ogre::Vector2(1.0f, 0.0f));
    m_vertex_scrape.assign(vcount, 0.0f);
    m_vertex_scrape_dir.assign(vcount, Ogre::Vector2(1.0f, 0.0f));
    m_vert_torn.assign(vcount, 0);
    m_scrape_dirty = false;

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
        loc.restLenX = diffX.length();
        loc.restLenY = diffY.length();
        Vector3 diffZ = diffX.crossProduct(diffY).normalisedCopy();

        Matrix3 mat;
        mat.SetColumn(0, diffX);
        mat.SetColumn(1, diffY);
        mat.SetColumn(2, diffZ);
        Matrix3 invMat = mat.Inverse();

        loc.coords = invMat * (worldVert - nodes[loc.ref].AbsPosition);
        loc.restOffsetLen = (worldVert - nodes[loc.ref].AbsPosition).length();
        m_src_normals[i] = invMat * (orientation * mesh.normals[i]);
    }

    // Collect deduplicated locator nodes and pick a stable orthonormal rigid anchor frame.
    // Prefer the authored (refNode, xNode, yNode) when they belong to this part's own locator set;
    // otherwise pick 3 well-spaced non-collinear nodes from m_used_nodes (handles doors, wheels,
    // booms, and custom mods whose authored ref/x/y lie on the main chassis).
    m_used_nodes.clear();
    m_used_nodes.reserve(nodeIndices.size());
    for (const auto& loc : m_locators)
    {
        m_used_nodes.push_back(loc.ref);
        m_used_nodes.push_back(loc.nx);
        m_used_nodes.push_back(loc.ny);
    }
    std::sort(m_used_nodes.begin(), m_used_nodes.end());
    m_used_nodes.erase(std::unique(m_used_nodes.begin(), m_used_nodes.end()), m_used_nodes.end());

    auto validAnchor = [&](NodeNum_t r, NodeNum_t x, NodeNum_t y) -> bool {
        if (r == NODENUM_INVALID || x == NODENUM_INVALID || y == NODENUM_INVALID) return false;
        if (r >= actor.ar_num_nodes || x >= actor.ar_num_nodes || y >= actor.ar_num_nodes) return false;
        if (r == x || r == y || x == y) return false;
        const Vector3 e1 = nodes[x].AbsPosition - nodes[r].AbsPosition;
        const Vector3 e2 = nodes[y].AbsPosition - nodes[r].AbsPosition;
        if (e1.squaredLength() < 1e-6f || e2.squaredLength() < 1e-6f) return false;
        return e1.crossProduct(e2).squaredLength() > 1e-7f;
    };

    auto inUsed = [&](NodeNum_t nid) -> bool {
        return std::binary_search(m_used_nodes.begin(), m_used_nodes.end(), nid);
    };

    m_has_anchor = false;
    if (inUsed(def.refNode) && inUsed(def.xNode) && inUsed(def.yNode) &&
        validAnchor(def.refNode, def.xNode, def.yNode))
    {
        m_anchor_ref = def.refNode;
        m_anchor_x = def.xNode;
        m_anchor_y = def.yNode;
        m_has_anchor = true;
    }
    else if (m_used_nodes.size() >= 3)
    {
        Vector3 centroid = Vector3::ZERO;
        for (NodeNum_t nid : m_used_nodes) centroid += nodes[nid].AbsPosition;
        centroid /= static_cast<float>(m_used_nodes.size());

        NodeNum_t a0 = m_used_nodes[0];
        float bestD0 = 1e30f;
        for (NodeNum_t nid : m_used_nodes)
        {
            float d2 = nodes[nid].AbsPosition.squaredDistance(centroid);
            if (d2 < bestD0) { bestD0 = d2; a0 = nid; }
        }
        NodeNum_t a1 = a0;
        float bestD1 = -1.0f;
        for (NodeNum_t nid : m_used_nodes)
        {
            float d2 = nodes[nid].AbsPosition.squaredDistance(nodes[a0].AbsPosition);
            if (d2 > bestD1) { bestD1 = d2; a1 = nid; }
        }
        const Vector3 edge01 = nodes[a1].AbsPosition - nodes[a0].AbsPosition;
        NodeNum_t a2 = a0;
        float bestAreaSq = -1.0f;
        for (NodeNum_t nid : m_used_nodes)
        {
            if (nid == a0 || nid == a1) continue;
            float areaSq = edge01.crossProduct(nodes[nid].AbsPosition - nodes[a0].AbsPosition).squaredLength();
            if (areaSq > bestAreaSq) { bestAreaSq = areaSq; a2 = nid; }
        }
        if (validAnchor(a0, a1, a2))
        {
            m_anchor_ref = a0;
            m_anchor_x = a1;
            m_anchor_y = a2;
            m_has_anchor = true;
        }
    }

    // Precompute rest-pose max edge length per triangle for clean mesh tearing (anti-spike guard)
    const size_t nTris = m_indices.size() / 3;
    m_tri_rest_max_edge.resize(nTris);
    m_tri_torn.assign(nTris, 0);
    for (size_t t = 0; t < nTris; ++t)
    {
        const uint32_t i0 = m_indices[t * 3 + 0];
        const uint32_t i1 = m_indices[t * 3 + 1];
        const uint32_t i2 = m_indices[t * 3 + 2];
        const Vector3& p0 = mesh.positions[i0];
        const Vector3& p1 = mesh.positions[i1];
        const Vector3& p2 = mesh.positions[i2];
        const float e01 = p0.distance(p1);
        const float e12 = p1.distance(p2);
        const float e20 = p2.distance(p0);
        m_tri_rest_max_edge[t] = std::max(e01, std::max(e12, e20));
    }
    m_active_indices = m_indices;
    m_index_revision = 1;

    m_cached_local_nodes.assign(m_used_nodes.size(), Vector3::ZERO);
    m_cached_damaged.assign(m_used_nodes.size(), 0);
    m_cached_scrape.assign(m_used_nodes.size(), 0);
    m_mesh_baked = false;
    m_mesh_revision = 0;

    ComputeAdaptive(actor, 0.0f);
    {
        // Store world +Y expressed in this FlexBody's rest anchor frame so procedural scratches ALWAYS align
        // horizontally along doors/fenders/bumpers regardless of arbitrary .truck ref/x/y node orientation!
        Vector3 upLoc(
            m_frame_basis.GetColumn(0).y,
            m_frame_basis.GetColumn(1).y,
            m_frame_basis.GetColumn(2).y);
        m_rest_up = (upLoc.squaredLength() > 1e-4f) ? upLoc.normalisedCopy() : Vector3::UNIT_Y;
    }
    return true;
}

bool FlexBodyInstance::ComputeAnchorFrame(const Actor& actor, Vector3& outOrigin, Matrix3& outBasis) const
{
    if (!m_has_anchor || !actor.ar_nodes) return false;
    const node_t* nodes = actor.ar_nodes;
    const Vector3& p0 = nodes[m_anchor_ref].AbsPosition;
    const Vector3& p1 = nodes[m_anchor_x].AbsPosition;
    const Vector3& p2 = nodes[m_anchor_y].AbsPosition;
    Vector3 vx = p1 - p0;
    const float lxSq = vx.squaredLength();
    if (lxSq < 1e-8f) return false;
    vx /= std::sqrt(lxSq);
    Vector3 vz = vx.crossProduct(p2 - p0);
    const float lzSq = vz.squaredLength();
    if (lzSq < 1e-8f) return false;
    vz /= std::sqrt(lzSq);
    Vector3 vy = vz.crossProduct(vx);
    outOrigin = p0;
    outBasis.SetColumn(0, vx);
    outBasis.SetColumn(1, vy);
    outBasis.SetColumn(2, vz);
    return true;
}

void FlexBodyInstance::ComputeLocal(const Actor& actor, const Vector3& origin, const Matrix3& basis)
{
    const node_t* nodes = actor.ar_nodes;
    if (!nodes) return;

    const Vector3 bx = basis.GetColumn(0);
    const Vector3 by = basis.GetColumn(1);
    const Vector3 bz = basis.GetColumn(2);

    const size_t vcount = m_locators.size();
    if (m_vert_torn.size() != vcount) m_vert_torn.assign(vcount, 0);
    Vector3 aMin(1e9f, 1e9f, 1e9f);
    Vector3 aMax(-1e9f, -1e9f, -1e9f);
    for (size_t i = 0; i < vcount; ++i)
    {
        const FlexLocator& loc = m_locators[i];
        const Vector3& pRef = nodes[loc.ref].AbsPosition;
        const Vector3& pNx = nodes[loc.nx].AbsPosition;
        const Vector3& pNy = nodes[loc.ny].AbsPosition;
        const bool finiteNodes =
            std::isfinite(pRef.x) && std::isfinite(pRef.y) && std::isfinite(pRef.z) &&
            std::isfinite(pNx.x) && std::isfinite(pNx.y) && std::isfinite(pNx.z) &&
            std::isfinite(pNy.x) && std::isfinite(pNy.y) && std::isfinite(pNy.z);
        if (!finiteNodes)
        {
            m_vert_torn[i] = 1;
            m_dst_positions[i] = Vector3::ZERO;
            m_dst_normals[i] = Vector3::UNIT_Y;
            continue;
        }
        Vector3 diffX = pNx - pRef;
        Vector3 diffY = pNy - pRef;
        const float lenXSq = diffX.squaredLength();
        const float lenYSq = diffY.squaredLength();
        const float tornX = std::max(loc.restLenX * 2.10f, loc.restLenX + 0.34f);
        const float tornY = std::max(loc.restLenY * 2.10f, loc.restLenY + 0.34f);
        m_vert_torn[i] = (lenXSq > tornX * tornX || lenYSq > tornY * tornY) ? 1u : 0u;

        const bool isWheelTire = (m_wheel_index >= 0 && m_wheel_index < actor.ar_num_wheels &&
            actor.ar_wheels[m_wheel_index].wh_axis_node_0 && actor.ar_wheels[m_wheel_index].wh_axis_node_1);
        const float maxX = isWheelTire
            ? std::min(loc.restLenX * 1.45f, loc.restLenX + 0.10f)
            : std::min(loc.restLenX * 1.55f, loc.restLenX + 0.18f);
        if (lenXSq > maxX * maxX)
            diffX *= (maxX / std::sqrt(lenXSq));
        const float maxY = isWheelTire
            ? std::min(loc.restLenY * 1.45f, loc.restLenY + 0.10f)
            : std::min(loc.restLenY * 1.55f, loc.restLenY + 0.18f);
        if (lenYSq > maxY * maxY)
            diffY *= (maxY / std::sqrt(lenYSq));
        const Vector3 rawCross = diffX.crossProduct(diffY);
        const float rawCrossSq = rawCross.squaredLength();
        Vector3 nCross = fast_normalise(rawCross);
        // On deformed tire FlexBodies, prevent collapsed/inverted locator triangles from firing normal spikes!
        float zCoord = loc.coords.z;
        if (isWheelTire)
        {
            const float restArea = std::max(1e-5f, loc.restLenX * loc.restLenY);
            if (rawCrossSq < restArea * restArea * 0.04f)
                zCoord = 0.0f;
        }

        // Clamp extrapolated locator offset so sparse mod forset vertices (large |loc.coords|) NEVER spike!
        Vector3 vOff(
            diffX.x * loc.coords.x + diffY.x * loc.coords.y + nCross.x * zCoord,
            diffX.y * loc.coords.x + diffY.y * loc.coords.y + nCross.y * zCoord,
            diffX.z * loc.coords.x + diffY.z * loc.coords.y + nCross.z * zCoord);
        const float maxOff = isWheelTire
            ? std::min(loc.restOffsetLen * 1.35f, loc.restOffsetLen + 0.08f)
            : std::min(loc.restOffsetLen * 1.58f, loc.restOffsetLen + 0.20f);
        const float offSq = vOff.squaredLength();
        if (offSq > maxOff * maxOff)
            vOff *= (maxOff / std::sqrt(offSq));

        Vector3 wPos(pRef.x + vOff.x, pRef.y + vOff.y, pRef.z + vOff.z);
        // Hard cylindrical envelope clamp for tire FlexBody vertices: guarantees ZERO stretched spikes sticking out of tires!
        if (isWheelTire)
        {
            const wheel_t& wh = actor.ar_wheels[m_wheel_index];
            if (wh.wh_radius > 0.12f)
            {
                const Vector3& wa0 = wh.wh_axis_node_0->AbsPosition;
                const Vector3& wa1 = wh.wh_axis_node_1->AbsPosition;
                Vector3 wax = wa1 - wa0;
                const float waxLen = wax.normalise();
                if (waxLen > 0.04f)
                {
                    const Vector3 wRel = wPos - wa0;
                    const float wAlong = wRel.dotProduct(wax);
                    const Vector3 wRad = wRel - wax * wAlong;
                    const float wRLen = wRad.length();
                    const float maxTireVisR = wh.wh_radius * 1.16f;
                    const float clampedAlong = Math::Clamp(wAlong, -0.18f, waxLen + 0.18f);
                    if (wRLen > maxTireVisR || clampedAlong != wAlong)
                    {
                        const Vector3 rClamped = (wRLen > maxTireVisR && wRLen > 1e-5f)
                            ? (wRad * (maxTireVisR / wRLen)) : wRad;
                        wPos = wa0 + wax * clampedAlong + rClamped;
                    }
                }
            }
        }
        const Vector3 rel(
            wPos.x - origin.x,
            wPos.y - origin.y,
            wPos.z - origin.z);
        const Vector3 lp(bx.dotProduct(rel), by.dotProduct(rel), bz.dotProduct(rel));
        m_dst_positions[i] = lp;
        if (lp.x < aMin.x) aMin.x = lp.x;
        if (lp.y < aMin.y) aMin.y = lp.y;
        if (lp.z < aMin.z) aMin.z = lp.z;
        if (lp.x > aMax.x) aMax.x = lp.x;
        if (lp.y > aMax.y) aMax.y = lp.y;
        if (lp.z > aMax.z) aMax.z = lp.z;

        const Vector3& sn = m_src_normals[i];
        const Vector3 wn = fast_normalise(Vector3(
            diffX.x * sn.x + diffY.x * sn.y + nCross.x * sn.z,
            diffX.y * sn.x + diffY.y * sn.y + nCross.y * sn.z,
            diffX.z * sn.x + diffY.z * sn.y + nCross.z * sn.z));
        m_dst_normals[i] = Vector3(bx.dotProduct(wn), by.dotProduct(wn), bz.dotProduct(wn));

        // Progressive strain-based damage alpha: light bumper bumps NEVER shatter half the windshield!
        // Only real structural distortion of the vertex's own locator triangle (>3.5% strain) or direct heavy impact cracks glass.
        const float curLenX = std::sqrt(lenXSq);
        const float curLenY = std::sqrt(lenYSq);
        const float strainX = std::fabs(curLenX - loc.restLenX) / std::max(0.28f, loc.restLenX);
        const float strainY = std::fabs(curLenY - loc.restLenY) / std::max(0.28f, loc.restLenY);
        const float locStrain = std::max(strainX, strainY);
        float dmgAlpha = Math::Clamp((locStrain - 0.035f) / 0.115f, 0.0f, 1.0f);
        const int dmgNodes = (nodes[loc.ref].nd_damaged ? 1 : 0)
                           + (nodes[loc.nx].nd_damaged ? 1 : 0)
                           + (nodes[loc.ny].nd_damaged ? 1 : 0);
        if (nodes[loc.ref].nd_damaged && dmgNodes >= 2)
            dmgAlpha = std::max(dmgAlpha, 0.90f);
        else if (nodes[loc.ref].nd_damaged)
            dmgAlpha = std::max(dmgAlpha, 0.52f);
        else if (dmgNodes >= 2)
            dmgAlpha = std::max(dmgAlpha, 0.45f);
        m_damage_alphas[i] = dmgAlpha;
        // True localized per-vertex scratch map (zero whole-door smearing from sparse structural nodes!)
        m_scrape_alphas[i] = (i < m_vertex_scrape.size()) ? m_vertex_scrape[i] : 0.0f;
        m_scrape_dirs[i] = (i < m_vertex_scrape_dir.size()) ? m_vertex_scrape_dir[i] : Ogre::Vector2(1.0f, 0.0f);
    }
    m_local_aabb_min = aMin;
    m_local_aabb_max = aMax;
    UpdateTornTriangles();
}

void FlexBodyInstance::UpdateTornTriangles()
{
    const size_t nTris = m_tri_rest_max_edge.size();
    if (nTris == 0 || m_dst_positions.empty())
        return;

    const bool hasVertTorn = (m_vert_torn.size() == m_dst_positions.size());
    bool changed = false;
    size_t intactCount = 0;
    for (size_t t = 0; t < nTris; ++t)
    {
        const uint32_t i0 = m_indices[t * 3 + 0];
        const uint32_t i1 = m_indices[t * 3 + 1];
        const uint32_t i2 = m_indices[t * 3 + 2];
        const Vector3& p0 = m_dst_positions[i0];
        const Vector3& p1 = m_dst_positions[i1];
        const Vector3& p2 = m_dst_positions[i2];
        const float lim = std::max(m_tri_rest_max_edge[t] * 2.05f, m_tri_rest_max_edge[t] + 0.30f);
        const float limSq = lim * lim;
        const bool vTorn = hasVertTorn && (m_vert_torn[i0] || m_vert_torn[i1] || m_vert_torn[i2]);
        const bool torn = vTorn ||
                          (p0.squaredDistance(p1) > limSq) ||
                          (p1.squaredDistance(p2) > limSq) ||
                          (p2.squaredDistance(p0) > limSq);
        const uint8_t newFlag = torn ? 1u : 0u;
        if (newFlag != m_tri_torn[t])
        {
            m_tri_torn[t] = newFlag;
            changed = true;
        }
        if (!torn)
            ++intactCount;
    }

    if (!changed)
        return;

    m_active_indices.clear();
    if (intactCount == 0)
    {
        // Keep one zero-area degenerate triangle so Godot ArrayMesh surface remains valid
        m_active_indices.push_back(0);
        m_active_indices.push_back(0);
        m_active_indices.push_back(0);
    }
    else
    {
        m_active_indices.reserve(intactCount * 3);
        for (size_t t = 0; t < nTris; ++t)
        {
            if (!m_tri_torn[t])
            {
                m_active_indices.push_back(m_indices[t * 3 + 0]);
                m_active_indices.push_back(m_indices[t * 3 + 1]);
                m_active_indices.push_back(m_indices[t * 3 + 2]);
            }
        }
    }
    ++m_index_revision;
}

bool FlexBodyInstance::ComputeAdaptive(const Actor& actor, float deformThreshold)
{
    const node_t* nodes = actor.ar_nodes;
    if (!nodes) return false;

    Vector3 origin;
    Matrix3 basis;
    if (!ComputeAnchorFrame(actor, origin, basis))
    {
        // Degenerate or unanchored flexbody: fall back to exact world-space skinning.
        m_frame_origin = Vector3::ZERO;
        m_frame_basis = Matrix3();
        Compute(actor);
        m_mesh_baked = false;
        ++m_mesh_revision;
        return true;
    }

    m_frame_origin = origin;
    m_frame_basis = basis;

    const Vector3 bx = basis.GetColumn(0);
    const Vector3 by = basis.GetColumn(1);
    const Vector3 bz = basis.GetColumn(2);

    bool needsReskin = !m_mesh_baked || m_scrape_dirty || deformThreshold <= 0.0f;
    if (!needsReskin)
    {
        const float threshSq = deformThreshold * deformThreshold;
        const size_t nUsed = m_used_nodes.size();
        for (size_t k = 0; k < nUsed; ++k)
        {
            const node_t& nd = nodes[m_used_nodes[k]];
            const uint8_t dmg = nd.nd_damaged ? 1u : 0u;
            if (dmg != m_cached_damaged[k])
            {
                needsReskin = true;
                break;
            }
            const Vector3 rel = nd.AbsPosition - origin;
            const Vector3 loc(bx.dotProduct(rel), by.dotProduct(rel), bz.dotProduct(rel));
            if (loc.squaredDistance(m_cached_local_nodes[k]) > threshSq)
            {
                needsReskin = true;
                break;
            }
        }
    }

    if (!needsReskin)
        return false;

    ComputeLocal(actor, origin, basis);
    m_scrape_dirty = false;
    const size_t nUsed = m_used_nodes.size();
    for (size_t k = 0; k < nUsed; ++k)
    {
        const node_t& nd = nodes[m_used_nodes[k]];
        const Vector3 rel = nd.AbsPosition - origin;
        m_cached_local_nodes[k] = Vector3(bx.dotProduct(rel), by.dotProduct(rel), bz.dotProduct(rel));
        m_cached_damaged[k] = nd.nd_damaged ? 1u : 0u;
        m_cached_scrape[k] = static_cast<uint8_t>(std::clamp(nd.nd_scrape, 0.0f, 1.0f) * 32.0f + 0.5f);
    }
    m_mesh_baked = true;
    ++m_mesh_revision;
    return true;
}

void FlexBodyInstance::Compute(const Actor& actor)
{
    const node_t* nodes = actor.ar_nodes;
    if (!nodes) return;

    const size_t vcount = m_locators.size();
    if (m_vert_torn.size() != vcount) m_vert_torn.assign(vcount, 0);
    for (size_t i = 0; i < vcount; ++i)
    {
        const FlexLocator& loc = m_locators[i];
        const Vector3& pRef = nodes[loc.ref].AbsPosition;
        const Vector3& pNx = nodes[loc.nx].AbsPosition;
        const Vector3& pNy = nodes[loc.ny].AbsPosition;
        const bool finiteNodes =
            std::isfinite(pRef.x) && std::isfinite(pRef.y) && std::isfinite(pRef.z) &&
            std::isfinite(pNx.x) && std::isfinite(pNx.y) && std::isfinite(pNx.z) &&
            std::isfinite(pNy.x) && std::isfinite(pNy.y) && std::isfinite(pNy.z);
        if (!finiteNodes)
        {
            m_vert_torn[i] = 1;
            m_dst_positions[i] = Vector3::ZERO;
            m_dst_normals[i] = Vector3::UNIT_Y;
            continue;
        }
        Vector3 diffX = pNx - pRef;
        Vector3 diffY = pNy - pRef;
        const float lenXSq = diffX.squaredLength();
        const float lenYSq = diffY.squaredLength();
        const float tornX = std::max(loc.restLenX * 2.10f, loc.restLenX + 0.34f);
        const float tornY = std::max(loc.restLenY * 2.10f, loc.restLenY + 0.34f);
        m_vert_torn[i] = (lenXSq > tornX * tornX || lenYSq > tornY * tornY) ? 1u : 0u;

        const float maxX = std::max(loc.restLenX * 1.75f, loc.restLenX + 0.24f);
        if (lenXSq > maxX * maxX)
            diffX *= (maxX / std::sqrt(lenXSq));
        const float maxY = std::max(loc.restLenY * 1.75f, loc.restLenY + 0.24f);
        if (lenYSq > maxY * maxY)
            diffY *= (maxY / std::sqrt(lenYSq));
        Vector3 nCross = fast_normalise(diffX.crossProduct(diffY));

        Vector3 vOff(
            diffX.x * loc.coords.x + diffY.x * loc.coords.y + nCross.x * loc.coords.z,
            diffX.y * loc.coords.x + diffY.y * loc.coords.y + nCross.y * loc.coords.z,
            diffX.z * loc.coords.x + diffY.z * loc.coords.y + nCross.z * loc.coords.z);
        const float maxOff = std::max(loc.restOffsetLen * 1.80f, loc.restOffsetLen + 0.24f);
        const float offSq = vOff.squaredLength();
        if (offSq > maxOff * maxOff)
            vOff *= (maxOff / std::sqrt(offSq));

        m_dst_positions[i].x = pRef.x + vOff.x;
        m_dst_positions[i].y = pRef.y + vOff.y;
        m_dst_positions[i].z = pRef.z + vOff.z;

        const Vector3& sn = m_src_normals[i];
        Vector3 dn(
            diffX.x * sn.x + diffY.x * sn.y + nCross.x * sn.z,
            diffX.y * sn.x + diffY.y * sn.y + nCross.y * sn.z,
            diffX.z * sn.x + diffY.z * sn.y + nCross.z * sn.z);
        m_dst_normals[i] = fast_normalise(dn);

        // Progressive strain-based damage alpha: light bumper bumps NEVER shatter half the windshield!
        // Only real structural distortion of the vertex's own locator triangle (>3.5% strain) or direct heavy impact cracks glass.
        const float curLenX = std::sqrt(lenXSq);
        const float curLenY = std::sqrt(lenYSq);
        const float strainX = std::fabs(curLenX - loc.restLenX) / std::max(0.28f, loc.restLenX);
        const float strainY = std::fabs(curLenY - loc.restLenY) / std::max(0.28f, loc.restLenY);
        const float locStrain = std::max(strainX, strainY);
        float dmgAlpha = Math::Clamp((locStrain - 0.035f) / 0.115f, 0.0f, 1.0f);
        const int dmgNodes = (nodes[loc.ref].nd_damaged ? 1 : 0)
                           + (nodes[loc.nx].nd_damaged ? 1 : 0)
                           + (nodes[loc.ny].nd_damaged ? 1 : 0);
        if (nodes[loc.ref].nd_damaged && dmgNodes >= 2)
            dmgAlpha = std::max(dmgAlpha, 0.90f);
        else if (nodes[loc.ref].nd_damaged)
            dmgAlpha = std::max(dmgAlpha, 0.52f);
        else if (dmgNodes >= 2)
            dmgAlpha = std::max(dmgAlpha, 0.45f);
        m_damage_alphas[i] = dmgAlpha;
        m_scrape_alphas[i] = (i < m_vertex_scrape.size()) ? m_vertex_scrape[i] : 0.0f;
        m_scrape_dirs[i] = (i < m_vertex_scrape_dir.size()) ? m_vertex_scrape_dir[i] : Ogre::Vector2(1.0f, 0.0f);
    }
    UpdateTornTriangles();
}

void FlexBodyInstance::Reset(const Actor& actor)
{
    std::fill(m_damage_alphas.begin(), m_damage_alphas.end(), 0.0f);
    std::fill(m_scrape_alphas.begin(), m_scrape_alphas.end(), 0.0f);
    std::fill(m_scrape_dirs.begin(), m_scrape_dirs.end(), Ogre::Vector2(1.0f, 0.0f));
    std::fill(m_vertex_scrape.begin(), m_vertex_scrape.end(), 0.0f);
    std::fill(m_vertex_scrape_dir.begin(), m_vertex_scrape_dir.end(), Ogre::Vector2(1.0f, 0.0f));
    std::fill(m_cached_scrape.begin(), m_cached_scrape.end(), 0);
    std::fill(m_vert_torn.begin(), m_vert_torn.end(), 0);
    m_scrape_dirty = false;
    if (m_active_indices.size() != m_indices.size())
    {
        m_active_indices = m_indices;
        std::fill(m_tri_torn.begin(), m_tri_torn.end(), 0);
        ++m_index_revision;
    }
    m_mesh_baked = false;
    ComputeAdaptive(actor, 0.0f);
}

bool FlexBodyInstance::GetRestBoundsInBasis(
    const Vector3& cm,
    const Vector3& fwd,
    const Vector3& up,
    const Vector3& right,
    Vector3& outMin,
    Vector3& outMax) const
{
    if (m_dst_positions.empty())
        return false;
    outMin = Vector3(1e9f, 1e9f, 1e9f);
    outMax = Vector3(-1e9f, -1e9f, -1e9f);
    for (const Vector3& lp : m_dst_positions)
    {
        const Vector3 wp = m_frame_origin + m_frame_basis * lp;
        const Vector3 rel = wp - cm;
        const float f = rel.dotProduct(fwd);
        const float u = rel.dotProduct(up);
        const float r = rel.dotProduct(right);
        if (f < outMin.x) outMin.x = f;
        if (f > outMax.x) outMax.x = f;
        if (u < outMin.y) outMin.y = u;
        if (u > outMax.y) outMax.y = u;
        if (r < outMin.z) outMin.z = r;
        if (r > outMax.z) outMax.z = r;
    }
    return true;
}

bool FlexBodyInstance::ApplyLiteImpactDent(
    const Vector3& hitWorld,
    const Vector3& inwardWorld,
    float radius,
    float maxDepth,
    float intensity)
{
    if (m_dst_positions.empty() || radius <= 0.01f || maxDepth <= 1e-4f)
        return false;

    const Vector3 bx = m_frame_basis.GetColumn(0);
    const Vector3 by = m_frame_basis.GetColumn(1);
    const Vector3 bz = m_frame_basis.GetColumn(2);
    const Vector3 hitRel = hitWorld - m_frame_origin;
    const Vector3 hitLoc(bx.dotProduct(hitRel), by.dotProduct(hitRel), bz.dotProduct(hitRel));
    Vector3 dirLoc(bx.dotProduct(inwardWorld), by.dotProduct(inwardWorld), bz.dotProduct(inwardWorld));
    if (dirLoc.squaredLength() < 1e-6f)
        return false;
    dirLoc.normalise();

    const float radSq = radius * radius;
    const float invRad = 1.0f / radius;
    bool modified = false;
    const size_t n = m_dst_positions.size();
    for (size_t i = 0; i < n; ++i)
    {
        Vector3& p = m_dst_positions[i];
        const float dSq = p.squaredDistance(hitLoc);
        if (dSq >= radSq)
            continue;
        const float t = 1.0f - std::sqrt(dSq) * invRad;
        const float w = t * t * (3.0f - 2.0f * t);
        // Subtle bounded dent + gentle deterministic metallic crease
        const float crease = std::sin(p.x * 21.0f + p.z * 27.0f + p.y * 17.0f) * 0.009f * w;
        p += dirLoc * (w * maxDepth + crease);
        if (i < m_damage_alphas.size())
        {
            const float newDmg = std::min(1.0f, m_damage_alphas[i] + w * intensity * 1.15f);
            m_damage_alphas[i] = newDmg;
        }
        if (i < m_scrape_alphas.size())
        {
            const float newScr = std::min(1.0f, m_scrape_alphas[i] + w * intensity * 1.05f);
            m_scrape_alphas[i] = newScr;
            if (i < m_vertex_scrape.size())
                m_vertex_scrape[i] = newScr;
            if (i < m_scrape_dirs.size())
            {
                Ogre::Vector2 sd(dirLoc.z, dirLoc.y);
                float sl = std::sqrt(sd.x * sd.x + sd.y * sd.y);
                m_scrape_dirs[i] = (sl > 0.05f) ? Ogre::Vector2(sd.x / sl, sd.y / sl) : Ogre::Vector2(1.0f, 0.0f);
                if (i < m_vertex_scrape_dir.size())
                    m_vertex_scrape_dir[i] = m_scrape_dirs[i];
            }
        }
        modified = true;
    }
    if (modified)
        ++m_mesh_revision;
    return modified;
}

bool FlexBodyInstance::ApplyLocalizedScrapes(const Actor& actor, const std::vector<ScrapeStamp>& stamps)
{
    if (stamps.empty() || m_dst_positions.empty() || m_wheel_index >= 0)
        return false;
    if (m_vertex_scrape.size() != m_dst_positions.size())
    {
        m_vertex_scrape.assign(m_dst_positions.size(), 0.0f);
        m_vertex_scrape_dir.assign(m_dst_positions.size(), Ogre::Vector2(1.0f, 0.0f));
    }

    const Vector3 bx = m_frame_basis.GetColumn(0);
    const Vector3 by = m_frame_basis.GetColumn(1);
    const Vector3 bz = m_frame_basis.GetColumn(2);
    const size_t n = m_dst_positions.size();
    bool modified = false;

    for (const auto& st : stamps)
    {
        if (st.intensity <= 1e-4f || st.radius <= 0.02f)
            continue;
        // Anchor contact position to the exact current physics node so high-speed scrapes & multi-step frames NEVER miss!
        const Vector3 contactWorld = (st.nodeIdx >= 0 && st.nodeIdx < actor.ar_num_nodes && actor.ar_nodes)
            ? actor.ar_nodes[st.nodeIdx].AbsPosition
            : st.worldPos;
        const Vector3 hitRel = contactWorld - m_frame_origin;
        const Vector3 hitLoc(bx.dotProduct(hitRel), by.dotProduct(hitRel), bz.dotProduct(hitRel));
        const float r = st.radius;
        // Fast AABB reject: untouched panels skip in nanoseconds!
        if (hitLoc.x < m_local_aabb_min.x - r || hitLoc.x > m_local_aabb_max.x + r ||
            hitLoc.y < m_local_aabb_min.y - r || hitLoc.y > m_local_aabb_max.y + r ||
            hitLoc.z < m_local_aabb_min.z - r || hitLoc.z > m_local_aabb_max.z + r)
        {
            continue;
        }

        // Project sliding velocity into FlexBody local plane (mild vertical tilt so wall swipes streak horizontally!)
        const Vector3 velLoc(bx.dotProduct(st.worldVel), by.dotProduct(st.worldVel), bz.dotProduct(st.worldVel));
        float dx = (std::fabs(velLoc.x) >= std::fabs(velLoc.z)) ? velLoc.x : velLoc.z;
        float dy = velLoc.y * 0.30f;
        if (std::fabs(dx) < 0.25f) dx = (dx >= 0.0f ? 0.45f : -0.45f);
        const float dl = std::sqrt(dx * dx + dy * dy);
        if (dl > 1e-4f) { dx /= dl; dy /= dl; }
        else { dx = 1.0f; dy = 0.0f; }

        const float radSq = r * r;
        const float invR = 1.0f / r;
        for (size_t i = 0; i < n; ++i)
        {
            const float dSq = m_dst_positions[i].squaredDistance(hitLoc);
            if (dSq >= radSq)
                continue;
            const float t = 1.0f - std::sqrt(dSq) * invR;
            const float w = t * t * (3.0f - 2.0f * t);
            const float add = st.intensity * w;
            if (add <= 0.0004f)
                continue;
            const float prev = m_vertex_scrape[i];
            const float next = std::min(1.0f, prev + add);
            if (next > prev + 0.001f)
            {
                m_vertex_scrape[i] = next;
                m_scrape_alphas[i] = next;
                const float blend = std::clamp(add * 2.5f, 0.20f, 0.85f);
                float nx = m_vertex_scrape_dir[i].x * (1.0f - blend) + dx * blend;
                float ny = m_vertex_scrape_dir[i].y * (1.0f - blend) + dy * blend;
                const float nl = std::sqrt(nx * nx + ny * ny);
                if (nl > 0.05f)
                {
                    m_vertex_scrape_dir[i] = Ogre::Vector2(nx / nl, ny / nl);
                    m_scrape_dirs[i] = m_vertex_scrape_dir[i];
                }
                modified = true;
            }
        }
    }

    if (modified)
    {
        m_scrape_dirty = false;
        ++m_mesh_revision;
    }
    return modified;
}

bool FlexBodyInstance::DecayLocalizedScrapes(float delta)
{
    if (delta <= 0.0f || m_vertex_scrape.empty())
        return false;
    bool changed = false;
    for (size_t i = 0; i < m_vertex_scrape.size(); ++i)
    {
        if (m_vertex_scrape[i] > 0.0f)
        {
            m_vertex_scrape[i] = std::max(0.0f, m_vertex_scrape[i] - delta);
            if (i < m_scrape_alphas.size())
                m_scrape_alphas[i] = m_vertex_scrape[i];
            changed = true;
        }
    }
    if (changed)
        ++m_mesh_revision;
    return changed;
}

// ----------------------------------------------------------------------------
// FlexWheelVisual: FlexMeshWheel.cpp of upstream with a rounder tyre. Upstream draws one flat facet per wheel ray
// and ends the tyre flush with the rim edge, which leaves a see-through slit beside any rim with a rounded lip.
// ----------------------------------------------------------------------------
namespace
{
// Rings across the tyre: tucked bead, bead, sidewall, shoulder, tread edge, and the same back to the other side.
constexpr int TYRE_RINGS = 10;
constexpr float TYRE_V[TYRE_RINGS] = {0.f, 0.02f, 0.115f, 0.23f, 0.27f, 0.73f, 0.77f, 0.885f, 0.98f, 1.f};
}

bool FlexWheelVisual::Init(const Actor& actor, int wheelIndex)
{
    if (wheelIndex < 0 || wheelIndex >= actor.ar_num_wheels) return false;
    const wheel_t& wh = actor.ar_wheels[wheelIndex];
    if (wh.wh_num_nodes < 6 || wh.wh_base_node_idx < 0 || !wh.wh_axis_node_0 || !wh.wh_axis_node_1)
        return false;

    m_wheel_index = wheelIndex;
    m_num_rays = wh.wh_num_nodes / 2;
    m_smooth = m_num_rays < 16 ? 3 : m_num_rays < 32 ? 2 : 1;
    m_base_node_idx = wh.wh_base_node_idx;
    m_rim_radius = (wh.wh_rim_radius > 0.01f) ? wh.wh_rim_radius : (wh.wh_radius * 0.55f);
    m_rim_reverse = wh.wh_rim_reverse;
    m_rim_mesh_name = wh.wh_rim_mesh;
    m_band_material_name = wh.wh_band_material;

    const int segs = m_num_rays * m_smooth;
    const size_t vcount = TYRE_RINGS * (segs + 1);
    m_tire_rays.resize(TYRE_RINGS * m_num_rays);
    m_tire_positions.resize(vcount);
    m_tire_normals.resize(vcount);
    m_tire_uvs.resize(vcount);
    for (int i = 0; i <= segs; ++i)
        for (int k = 0; k < TYRE_RINGS; ++k)
            m_tire_uvs[i * TYRE_RINGS + k] = Vector2(static_cast<float>(i) / static_cast<float>(segs), TYRE_V[k]);

    m_tire_indices.clear();
    m_tire_indices.reserve(6 * (TYRE_RINGS - 1) * segs);
    for (int i = 0; i < segs; ++i)
        for (int k = 0; k + 1 < TYRE_RINGS; ++k)
        {
            const uint32_t b = static_cast<uint32_t>(i * TYRE_RINGS + k), n = b + TYRE_RINGS;
            for (uint32_t v : {b, b + 1, n, b + 1, n + 1, n}) m_tire_indices.push_back(v);
        }
    UpdateTire(actor);
    return true;
}

void FlexWheelVisual::UpdateTire(const Actor& actor)
{
    if (m_wheel_index < 0 || m_wheel_index >= actor.ar_num_wheels) return;
    const wheel_t& wh = actor.ar_wheels[m_wheel_index];
    const node_t* nodes = actor.ar_nodes;
    if (!nodes || !wh.wh_axis_node_0 || !wh.wh_axis_node_1) return;

    const Vector3 hub[2] = {wh.wh_axis_node_0->AbsPosition, wh.wh_axis_node_1->AbsPosition};
    const Vector3 axis = (hub[0] - hub[1]).normalisedCopy();
    const float width = (hub[0] - hub[1]).length();
    const float maxTireSpan = std::max(wh.wh_radius * 1.16f, m_rim_radius + 0.06f);
    const float tuck = std::min(0.015f, width * 0.1f);

    for (int i = 0; i < m_num_rays; ++i)
    {
        Vector3 edge[2];
        for (int side = 0; side < 2; ++side)
        {
            const int n = i * 2 + side;
            const node_t* node = (n < wh.wh_num_nodes && wh.wh_nodes[n]) ? wh.wh_nodes[n] : &nodes[m_base_node_idx + n];
            const Vector3 d = node->AbsPosition - hub[side];
            const float along = d.dotProduct(axis);
            Vector3 rad = d - axis * along;
            const float len = rad.length();
            if (len > maxTireSpan && len > 1e-5f) rad *= maxTireSpan / len;
            edge[side] = hub[side] + axis * Math::Clamp(along, -0.14f, 0.14f) + rad;
        }
        for (int side = 0; side < 2; ++side)
        {
            const Vector3 out = side ? -axis : axis;
            const Vector3 arm = edge[side] - hub[side];
            const Vector3 ray = (arm - axis * arm.dotProduct(axis)).normalisedCopy();
            const Vector3 bead = hub[side] + m_rim_radius * ray;
            const Vector3 shoulder = edge[side] - 0.05f * arm;
            Vector3* r = &m_tire_rays[i * TYRE_RINGS];
            const auto at = [&](int k) -> Vector3& { return r[side ? TYRE_RINGS - 1 - k : k]; };
            at(0) = hub[side] + (m_rim_radius * 0.965f) * ray - out * tuck;
            at(1) = bead - out * (tuck * 0.3f);
            at(2) = 0.5f * (bead + shoulder) + out * std::min(0.05f * width, 0.12f * (shoulder - bead).length());
            at(3) = shoulder;
            at(4) = edge[side] - 0.10f * (edge[side] - edge[1 - side]);
        }
    }

    const int segs = m_num_rays * m_smooth;
    for (int i = 0; i < m_num_rays; ++i)
    {
        const Vector3* p[4];
        for (int j = 0; j < 4; ++j)
            p[j] = &m_tire_rays[((i + j - 1 + m_num_rays) % m_num_rays) * TYRE_RINGS];
        for (int s = 0; s < m_smooth; ++s)
        {
            Vector3* q = &m_tire_positions[(i * m_smooth + s) * TYRE_RINGS];
            const float t = static_cast<float>(s) / static_cast<float>(m_smooth), t2 = t * t, t3 = t2 * t;
            const float w0 = 0.5f * (2.f * t2 - t - t3), w1 = 0.5f * (3.f * t3 - 5.f * t2 + 2.f);
            const float w2 = 0.5f * (4.f * t2 - 3.f * t3 + t), w3 = 0.5f * (t3 - t2);
            for (int k = 0; k < TYRE_RINGS; ++k)
                q[k] = s ? p[0][k] * w0 + p[1][k] * w1 + p[2][k] * w2 + p[3][k] * w3 : p[1][k];
        }
    }
    for (int i = 0; i < segs; ++i)
    {
        const Vector3* q = &m_tire_positions[i * TYRE_RINGS];
        const Vector3* prev = &m_tire_positions[((i + segs - 1) % segs) * TYRE_RINGS];
        const Vector3* next = &m_tire_positions[((i + 1) % segs) * TYRE_RINGS];
        Vector3* n = &m_tire_normals[i * TYRE_RINGS];
        for (int k = 0; k < TYRE_RINGS; ++k)
        {
            const Vector3 across = q[std::min(k + 1, TYRE_RINGS - 1)] - q[std::max(k - 1, 0)];
            n[k] = across.crossProduct(next[k] - prev[k]);
        }
        // Which way is outside depends on the order of the wheel's nodes.
        const Vector3 mid = 0.5f * (hub[0] + hub[1]);
        const bool flip = n[4].dotProduct(q[4] - mid) < 0.f;
        for (int k = 0; k < TYRE_RINGS; ++k)
            n[k] = (flip ? -n[k] : n[k]).normalisedCopy();
    }
    for (int k = 0; k < TYRE_RINGS; ++k)
    {
        m_tire_positions[segs * TYRE_RINGS + k] = m_tire_positions[k];
        m_tire_normals[segs * TYRE_RINGS + k] = m_tire_normals[k];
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
