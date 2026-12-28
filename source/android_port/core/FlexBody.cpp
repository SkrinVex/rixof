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
#include <tuple>
#include <unordered_map>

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

bool ReadSurface(const uint8_t* data, size_t size, size_t& off, bool hasUv2, bool hasColor, RawMeshData& outMesh)
{
    uint32_t matLen = 0;
    if (!ReadPod(data, size, off, matLen) || off + matLen > size) return false;

    outMesh.materialName.assign(reinterpret_cast<const char*>(data + off), matLen);
    off += matLen;

    uint32_t vcount = 0;
    uint32_t icount = 0;
    if (!ReadPod(data, size, off, vcount) || !ReadPod(data, size, off, icount)) return false;

    const size_t stride = (hasUv2 ? 10 : 8) * sizeof(float);
    size_t vbytes = static_cast<size_t>(vcount) * (stride + (hasColor ? 4 : 0));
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
    if (hasColor)
    {
        outMesh.colors.resize(vcount);
        if (vcount > 0) std::memcpy(outMesh.colors.data(), data + off, static_cast<size_t>(vcount) * 4);
        off += static_cast<size_t>(vcount) * 4;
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
    if (!ReadPod(data, size, off, version) || version < 1 || version > 4) return false;
    if (version >= 3 && !ReadPod(data, size, off, count)) return false;
    std::vector<RawMeshData> decoded;
    for (uint32_t i = 0; i < count; ++i)
    {
        RawMeshData surface;
        if (!ReadSurface(data, size, off, version == 2, version == 4, surface)) return false;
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

namespace {

/// Cuts edges longer than `longest`. A panel made of a few big triangles stays flat between its corners and pokes
/// through the paint that bends over it. Neighbours see the same edge, so they cut it alike and no gaps appear.
void RefineMesh(RawMeshData& mesh, float longest)
{
    const size_t vertexLimit = mesh.positions.size() + 8000;
    for (int pass = 0; pass < 6; ++pass)
    {
        std::unordered_map<uint64_t, uint32_t> middles;
        const auto cut = [&](uint32_t a, uint32_t b) -> uint32_t {
            if (mesh.positions[a].squaredDistance(mesh.positions[b]) <= longest * longest) return UINT32_MAX;
            const auto [it, fresh] = middles.try_emplace((uint64_t(std::min(a, b)) << 32) | std::max(a, b), static_cast<uint32_t>(mesh.positions.size()));
            if (fresh)
            {
                const Vector3 at = (mesh.positions[a] + mesh.positions[b]) * 0.5f;
                const Vector3 normal = (mesh.normals[a] + mesh.normals[b]).normalisedCopy();
                mesh.positions.push_back(at);
                mesh.normals.push_back(normal);
                for (auto* uv : {&mesh.uvs, &mesh.uvs2})
                    if (uv->size() > std::max(a, b))
                    {
                        const Ogre::Vector2 p = (*uv)[a], q = (*uv)[b];
                        uv->push_back(Ogre::Vector2((p.x + q.x) * 0.5f, (p.y + q.y) * 0.5f));
                    }
            }
            return it->second;
        };
        std::vector<uint32_t> out;
        out.reserve(mesh.indices.size());
        const auto add = [&out](uint32_t a, uint32_t b, uint32_t c) { out.insert(out.end(), {a, b, c}); };
        for (size_t t = 0; t + 2 < mesh.indices.size(); t += 3)
        {
            uint32_t v[3] = {mesh.indices[t], mesh.indices[t + 1], mesh.indices[t + 2]};
            uint32_t m[3] = {cut(v[0], v[1]), cut(v[1], v[2]), cut(v[2], v[0])};
            const int cuts = (m[0] != UINT32_MAX) + (m[1] != UINT32_MAX) + (m[2] != UINT32_MAX);
            if (cuts == 0) { add(v[0], v[1], v[2]); continue; }
            if (cuts == 3)
            {
                add(v[0], m[0], m[2]); add(m[0], v[1], m[1]); add(m[2], m[1], v[2]); add(m[0], m[1], m[2]);
                continue;
            }
            // Turn the triangle: one cut goes to the first edge; with two cuts the whole edge is the last one.
            while (cuts == 1 ? m[0] == UINT32_MAX : m[2] != UINT32_MAX)
            {
                std::rotate(v, v + 1, v + 3);
                std::rotate(m, m + 1, m + 3);
            }
            if (cuts == 1) { add(v[0], m[0], v[2]); add(m[0], v[1], v[2]); }
            else { add(m[0], v[1], m[1]); add(v[0], m[0], m[1]); add(v[0], m[1], v[2]); }
        }
        const bool changed = !middles.empty();
        mesh.indices = std::move(out);
        if (!changed || mesh.positions.size() > vertexLimit) break;
    }
}

} // namespace

bool FlexBodyInstance::Init(const Actor& actor, const FlexBodyDef& def, const RawMeshData& source)
{
    if (!source.IsValid() || !actor.ar_nodes || actor.ar_num_nodes <= 0)
        return false;

    RawMeshData refined;
    bool glass = false;     // panes keep their shape, see FindHardPieces()
    for (const ManagedMaterialDef& mat : actor.ar_managed_materials)
        glass = glass || (mat.name == source.materialName && mat.effect.find("transparent") != std::string::npos);
    if (actor.ar_smooth_body >= 0.0f && !glass && source.normals.size() == source.positions.size())
    {
        refined = source;
        RefineMesh(refined, 0.2f);
    }
    const RawMeshData& mesh = refined.IsValid() ? refined : source;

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
    std::vector<Vector3> worldVerts;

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
            // A long flat part (a door) may have no node at a good angle. The closest one that is not in line with the
            // other two: three nodes in a row give no plane, and the normals of the vertex come out at random.
            for (const float limit : {0.90f, 0.98f, 2.0f})
            {
                bestDist = std::numeric_limits<float>::max();
                for (NodeNum_t nid : nodeIndices)
                {
                    if (nid == loc.ref || nid == loc.nx) continue;
                    const float d2 = worldVert.squaredDistance(nodes[nid].AbsPosition);
                    const Vector3 vt = (nodes[nid].AbsPosition - nodes[loc.ref].AbsPosition).normalisedCopy();
                    if (d2 < bestDist && std::fabs(vx.dotProduct(vt)) <= limit)
                    {
                        bestDist = d2;
                        bestOrtho = nid;
                    }
                }
                if (bestOrtho != NODENUM_INVALID) break;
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
        if (actor.ar_smooth_body >= 0.0f) worldVerts.push_back(worldVert);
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
    if (actor.ar_smooth_body >= 0.0f) m_used_nodes.insert(m_used_nodes.end(), nodeIndices.begin(), nodeIndices.end());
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

    if (actor.ar_smooth_body >= 0.0f)
    {
        m_wrinkle = actor.ar_smooth_body;
        InitSmooth(actor, nodeIndices, worldVerts);
    }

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

// ----------------------------------------------------------------------------
// Smooth body. Every node carries a frame of its own: its position and a rotation fitted to the nodes around it.
// A vertex takes the weighted mean of what its nearest nodes say, with weights that fade to nothing at the edge of
// their reach, so neighbouring vertices can never part company the way they do with one node triangle each.
// ----------------------------------------------------------------------------
namespace
{
constexpr int SMOOTH_LINKS = 8;

Matrix3 Transposed(const Matrix3& m)
{
    const Vector3 x = m.GetColumn(0), y = m.GetColumn(1), z = m.GetColumn(2);
    Matrix3 out;
    out.SetColumn(0, Vector3(x.x, y.x, z.x));
    out.SetColumn(1, Vector3(x.y, y.y, z.y));
    out.SetColumn(2, Vector3(x.z, y.z, z.z));
    return out;
}

/// The rotation closest to a 3 x 3 sum of (now * rest) products (Mueller et al. 2016): stable for flat panels, never mirrored.
void FitTurn(const Vector3 (&col)[3], Quaternion& turn)
{
    Quaternion q = turn;
    for (int it = 0; it < 12; ++it)
    {
        const Vector3 r0 = q * Vector3::UNIT_X, r1 = q * Vector3::UNIT_Y, r2 = q * Vector3::UNIT_Z;
        const Vector3 om = (r0.crossProduct(col[0]) + r1.crossProduct(col[1]) + r2.crossProduct(col[2]))
            / (std::fabs(r0.dotProduct(col[0]) + r1.dotProduct(col[1]) + r2.dotProduct(col[2])) + 1e-7f);
        const float w = om.length();
        if (w < 1e-4f) break;
        q = Quaternion(Radian(std::min(w, 1.5f)), om / w) * q;
        q.normalise();
    }
    turn = q;
}

/// Smooth noise in -1..1 of about one bump per unit.
float WrinkleNoise(const Vector3& p)
{
    const auto lattice = [](int x, int y, int z) {
        uint32_t h = static_cast<uint32_t>(x) * 374761393u + static_cast<uint32_t>(y) * 668265263u + static_cast<uint32_t>(z) * 2147483647u;
        h = (h ^ (h >> 13)) * 1274126177u;
        return static_cast<float>((h ^ (h >> 16)) & 0xffffu) / 32767.5f - 1.0f;
    };
    const float fx = std::floor(p.x), fy = std::floor(p.y), fz = std::floor(p.z);
    const int ix = static_cast<int>(fx), iy = static_cast<int>(fy), iz = static_cast<int>(fz);
    const auto ease = [](float t) { return t * t * (3.0f - 2.0f * t); };
    const float tx = ease(p.x - fx), ty = ease(p.y - fy), tz = ease(p.z - fz);
    float out = 0.0f;
    for (int c = 0; c < 8; ++c)
        out += lattice(ix + (c & 1), iy + ((c >> 1) & 1), iz + (c >> 2))
             * ((c & 1) ? tx : 1.0f - tx) * (((c >> 1) & 1) ? ty : 1.0f - ty) * ((c >> 2) ? tz : 1.0f - tz);
    return out;
}
} // namespace

void FlexBodyInstance::InitSmooth(const Actor& actor, const std::vector<NodeNum_t>& nodeIndices, const std::vector<Vector3>& worldVerts)
{
    const node_t* nodes = actor.ar_nodes;
    Vector3 origin;
    Matrix3 basis;
    if (std::any_of(nodeIndices.begin(), nodeIndices.end(), [&](NodeNum_t n) { return nodes[n].nd_tyre_node; }) ||
        !ComputeAnchorFrame(actor, origin, basis))
    {
        m_wrinkle = -1.0f;
        return;
    }
    const Matrix3 toLocal = Transposed(basis);
    std::vector<NodeNum_t> ids = nodeIndices;
    std::sort(ids.begin(), ids.end());
    ids.erase(std::unique(ids.begin(), ids.end()), ids.end());
    const int count = static_cast<int>(ids.size());
    m_smooth_nodes.assign(count, SmoothNode{});
    for (int k = 0; k < count; ++k)
    {
        m_smooth_nodes[k].node = ids[k];
        m_smooth_nodes[k].rest = toLocal * (nodes[ids[k]].AbsPosition - origin);
    }

    std::vector<std::pair<float, int>> near;
    const auto nearest = [&](const Vector3& p, int skip) {
        near.clear();
        for (int j = 0; j < count; ++j)
            if (j != skip) near.emplace_back(p.distance(m_smooth_nodes[j].rest), j);
        std::sort(near.begin(), near.end());
    };
    m_smooth_links.clear();
    for (int k = 0; k < count; ++k)
    {
        SmoothNode& sn = m_smooth_nodes[k];
        nearest(sn.rest, k);
        sn.first = static_cast<int>(m_smooth_links.size());
        sn.count = std::min<int>(SMOOTH_LINKS, static_cast<int>(near.size()));
        float sum = 0.0f;
        for (int j = 0; j < sn.count; ++j)
        {
            const float w = 1.0f / (0.01f + near[j].first * near[j].first);
            m_smooth_links.push_back({near[j].second, w, m_smooth_nodes[near[j].second].rest - sn.rest});
            sn.spacing += near[j].first / static_cast<float>(sn.count);
            sum += w;
        }
        for (int j = 0; j < sn.count; ++j) m_smooth_links[sn.first + j].weight /= sum;
    }

    const size_t vcount = worldVerts.size();
    m_smooth_binds.assign(vcount, SmoothBind{});
    m_smooth_rest.resize(vcount);
    m_smooth_rest_normal.resize(vcount);
    m_smooth_noise.resize(vcount);
    m_smooth_weld.resize(vcount);
    std::vector<uint32_t> order(vcount);
    for (size_t i = 0; i < vcount; ++i)
    {
        const Vector3 v = toLocal * (worldVerts[i] - origin);
        m_smooth_rest[i] = v;
        order[i] = static_cast<uint32_t>(i);
        // m_src_normals is in the frame of the locator; this one is in the frame of the part.
        const FlexLocator& loc = m_locators[i];
        const Vector3 dx = nodes[loc.nx].AbsPosition - nodes[loc.ref].AbsPosition, dy = nodes[loc.ny].AbsPosition - nodes[loc.ref].AbsPosition;
        const Vector3& sn = m_src_normals[i];
        m_smooth_rest_normal[i] = toLocal * (dx * sn.x + dy * sn.y + dx.crossProduct(dy).normalisedCopy() * sn.z).normalisedCopy();
        // By place, not along the normal: the two skins of a hood must not wrinkle into each other.
        const auto wave = [&v](float shift) {
            const Vector3 at = v + Vector3(shift, shift * 0.7f, shift * 1.3f);
            return 0.65f * WrinkleNoise(at * 5.0f) + 0.35f * WrinkleNoise(at * 11.0f);
        };
        m_smooth_noise[i] = Vector3(wave(3.7f), wave(11.3f), wave(23.9f));

        nearest(v, -1);
        const int use = std::min<int>(SmoothBind::MAX_NODES, count);
        // The first node left out sets the reach: its weight is 0 there, so nothing jumps where the choice changes.
        const float reach = (count > use) ? std::max(near[use].first, near[0].first + 0.05f) : near[use - 1].first * 1.5f + 0.1f;
        float sum = 0.0f;
        for (int j = 0; j < use; ++j)
        {
            const float d = near[j].first + 0.03f;
            const float w = std::max(0.0f, reach - near[j].first) / (reach * d);
            m_smooth_binds[i].slot[j] = static_cast<uint16_t>(near[j].second);
            m_smooth_binds[i].weight[j] = w * w;
            sum += w * w;
        }
        for (int j = 0; j < use; ++j) m_smooth_binds[i].weight[j] /= sum;
    }

    // Vertices at one place (hard edges, seams of the texture) must move and wrinkle as one.
    const auto cell = [&](uint32_t i) {
        const Vector3& p = m_smooth_rest[i];
        return std::make_tuple(std::lround(p.x * 5000.0f), std::lround(p.y * 5000.0f), std::lround(p.z * 5000.0f));
    };
    std::sort(order.begin(), order.end(), [&](uint32_t a, uint32_t b) {
        const auto ca = cell(a), cb = cell(b);
        return ca != cb ? ca < cb : a < b;
    });
    for (size_t k = 0; k < vcount; ++k)
        m_smooth_weld[order[k]] = (k > 0 && cell(order[k]) == cell(order[k - 1])) ? m_smooth_weld[order[k - 1]] : order[k];
    m_smooth_rest_geo.assign(vcount, Vector3::ZERO);
    for (size_t t = 0; t + 2 < m_indices.size(); t += 3)
    {
        const uint32_t a = m_indices[t], b = m_indices[t + 1], c = m_indices[t + 2];
        const Vector3 n = (m_smooth_rest[b] - m_smooth_rest[a]).crossProduct(m_smooth_rest[c] - m_smooth_rest[a]);
        for (uint32_t i : {a, b, c}) m_smooth_rest_geo[m_smooth_weld[i]] += n;
    }
    for (Vector3& n : m_smooth_rest_geo) n = n.normalisedCopy();
    FindHardPieces(actor);
}

void FlexBodyInstance::FindHardPieces(const Actor& actor)
{
    m_hard_pieces.clear();
    bool glass = false;
    for (const ManagedMaterialDef& mat : actor.ar_managed_materials)
        glass = glass || (mat.name == m_material_name && mat.effect.find("transparent") != std::string::npos);

    // Triangles that share a place belong to one piece.
    std::vector<uint32_t> root = m_smooth_weld;
    const auto find = [&root](uint32_t i) {
        while (root[i] != i) i = root[i] = root[root[i]];
        return i;
    };
    for (size_t t = 0; t + 2 < m_indices.size(); t += 3)
        for (int c = 1; c < 3; ++c) root[find(m_indices[t + c])] = find(m_indices[t]);
    std::unordered_map<uint32_t, HardPiece> pieces;
    for (uint32_t i = 0; i < root.size(); ++i) pieces[find(i)].verts.push_back(i);
    for (auto& [id, piece] : pieces)
    {
        Vector3 lo(1e9f, 1e9f, 1e9f), hi(-1e9f, -1e9f, -1e9f);
        for (uint32_t i : piece.verts)
        {
            lo.makeFloor(m_smooth_rest[i]);
            hi.makeCeil(m_smooth_rest[i]);
            piece.center += m_smooth_rest[i] / static_cast<float>(piece.verts.size());
        }
        // Lamps, handles, mirrors and badges are small. A grille or a trim may give a little; a wing is sheet metal.
        const Vector3 size = hi - lo;
        const float longest = std::max(size.x, std::max(size.y, size.z));
        Vector3 out = Vector3::ZERO;
        for (uint32_t i : piece.verts) out += m_smooth_rest_normal[i] / static_cast<float>(piece.verts.size());
        if (!glass && out.length() > 0.75f) piece.outward = out.normalisedCopy();
        piece.hardness = glass ? 1.0f : Math::Clamp((0.90f - longest) / 0.50f, 0.0f, 1.0f);
        // A large flat panel (the lining of a door, a badge plate on its gasket) bends with the metal it lies on,
        // or one would poke through the other.
        const float thin = std::min(size.x, std::min(size.y, size.z)), across = size.x + size.y + size.z - longest - thin;
        if (!glass && longest > 0.40f && thin < 0.12f * longest && across > 0.25f * longest) piece.hardness = 0.0f;
        if (piece.verts.size() >= 3 && piece.hardness > 0.0f) m_hard_pieces.push_back(std::move(piece));
    }
}

void FlexBodyInstance::SolveHardPieces()
{
    for (HardPiece& piece : m_hard_pieces)
    {
        bool tornPiece = false;
        for (uint32_t i : piece.verts)
        {
            if (i < m_vert_torn.size() && m_vert_torn[i])
            {
                tornPiece = true;
                break;
            }
        }
        if (tornPiece) continue;
        Vector3 mid = Vector3::ZERO;
        for (uint32_t i : piece.verts) mid += m_dst_positions[i] / static_cast<float>(piece.verts.size());
        Vector3 col[3] = {Vector3::ZERO, Vector3::ZERO, Vector3::ZERO};
        for (uint32_t i : piece.verts)
        {
            const Vector3 rest = m_smooth_rest[i] - piece.center, now = m_dst_positions[i] - mid;
            col[0] += now * rest.x;
            col[1] += now * rest.y;
            col[2] += now * rest.z;
        }
        FitTurn(col, piece.turn);
        // A flat thing screwed onto the metal (a number plate, a lens) must lie on top of the dent, not sink into it.
        if (piece.outward.squaredLength() > 0.5f)
        {
            const Vector3 out = piece.turn * piece.outward;
            float sunk = 0.0f;
            for (uint32_t i : piece.verts)
                sunk = std::max(sunk, (m_dst_positions[i] - mid - piece.turn * (m_smooth_rest[i] - piece.center)).dotProduct(out));
            mid += out * std::min(sunk, 0.05f);
        }
        const float h = piece.hardness;
        for (uint32_t i : piece.verts)
            m_dst_positions[i] = m_dst_positions[i] * (1.0f - h) + (mid + piece.turn * (m_smooth_rest[i] - piece.center)) * h;
    }
}

void FlexBodyInstance::SolveSmoothNodes(const Actor& actor, const Vector3& origin, const Matrix3& basis)
{
    const node_t* nodes = actor.ar_nodes;
    const Matrix3 toLocal = Transposed(basis);
    for (SmoothNode& sn : m_smooth_nodes)
    {
        const Vector3 p = toLocal * (nodes[sn.node].AbsPosition - origin);
        if (std::isfinite(p.x) && std::isfinite(p.y) && std::isfinite(p.z)) sn.pos = p;
        sn.damaged = nodes[sn.node].nd_damaged ? 1.0f : 0.0f;
    }

    // Rotation of the neighbourhood (ignoring stretched links across torn/exploded gaps).
    const auto fit = [&](SmoothNode& sn) {
        Vector3 col[3] = {Vector3::ZERO, Vector3::ZERO, Vector3::ZERO};
        for (int j = 0; j < sn.count; ++j)
        {
            const SmoothLink& l = m_smooth_links[sn.first + j];
            const Vector3 delta = m_smooth_nodes[l.slot].pos - sn.pos;
            const float restLen = l.rest.length();
            const float linkLim = std::max(restLen * 2.0f, restLen + 0.35f);
            if (delta.squaredLength() > linkLim * linkLim)
                continue;
            const Vector3 now = delta * l.weight;
            col[0] += now * l.rest.x;
            col[1] += now * l.rest.y;
            col[2] += now * l.rest.z;
        }
        FitTurn(col, sn.turn);
    };
    for (SmoothNode& sn : m_smooth_nodes) fit(sn);

    // A node torn off its neighbours must not pull a spike out of the panel: it may stray only so far from where they expect it.
    // Ignore links already torn across separated panels/debris so intact flying chunks aren't yanked back to the carcass.
    bool moved = false;
    std::vector<Vector3> held(m_smooth_nodes.size());
    for (size_t k = 0; k < m_smooth_nodes.size(); ++k)
    {
        const SmoothNode& sn = m_smooth_nodes[k];
        Vector3 want = Vector3::ZERO;
        float wSum = 0.0f;
        for (int j = 0; j < sn.count; ++j)
        {
            const SmoothLink& l = m_smooth_links[sn.first + j];
            const float restLen = l.rest.length();
            const float linkLim = std::max(restLen * 2.0f, restLen + 0.35f);
            if ((m_smooth_nodes[l.slot].pos - sn.pos).squaredLength() > linkLim * linkLim)
                continue;
            want += (m_smooth_nodes[l.slot].pos - m_smooth_nodes[l.slot].turn * l.rest) * l.weight;
            wSum += l.weight;
        }
        held[k] = sn.pos;
        if (wSum > 1e-4f)
        {
            want /= wSum;
            const Vector3 off = sn.pos - want;
            const float dist = off.length(), limit = std::max(0.08f, sn.spacing * 0.45f);
            if (dist > limit)
            {
                held[k] = want + off * (limit / dist);
                moved = true;
            }
        }
    }
    if (moved)
    {
        for (size_t k = 0; k < m_smooth_nodes.size(); ++k) m_smooth_nodes[k].pos = held[k];
        for (SmoothNode& sn : m_smooth_nodes) fit(sn);
    }

    for (SmoothNode& sn : m_smooth_nodes)
    {
        sn.strain = 0.0f;
        sn.squeeze = 0.0f;
        for (int j = 0; j < sn.count; ++j)
        {
            const SmoothLink& l = m_smooth_links[sn.first + j];
            const float rest = l.rest.length();
            const float dist = sn.pos.distance(m_smooth_nodes[l.slot].pos);
            const float linkLim = std::max(rest * 2.0f, rest + 0.35f);
            if (dist > linkLim) continue;
            const float change = (dist - rest) / std::max(0.28f, rest);
            sn.strain = std::max(sn.strain, std::fabs(change));
            sn.squeeze = std::max(sn.squeeze, -change);
        }
    }
}

void FlexBodyInstance::ComputeSmooth(const Actor& actor, const Vector3& origin, const Matrix3& basis)
{
    SolveSmoothNodes(actor, origin, basis);
    const size_t nodeCount = m_smooth_nodes.size(), vcount = m_smooth_binds.size();
    struct Frame { float m[12]; float strain, squeeze, damaged; };
    std::vector<Frame> frames(nodeCount);
    for (size_t k = 0; k < nodeCount; ++k)
    {
        const SmoothNode& sn = m_smooth_nodes[k];
        const Vector3 cx = sn.turn * Vector3::UNIT_X, cy = sn.turn * Vector3::UNIT_Y, cz = sn.turn * Vector3::UNIT_Z;
        const Vector3 t = sn.pos - (cx * sn.rest.x + cy * sn.rest.y + cz * sn.rest.z);
        frames[k] = {{cx.x, cx.y, cx.z, cy.x, cy.y, cy.z, cz.x, cz.y, cz.z, t.x, t.y, t.z}, sn.strain, sn.squeeze, sn.damaged};
    }

    // Sheet metal that gets shorter has to go somewhere: it buckles, a couple of centimetres at most.
    const float buckle = 0.055f * m_wrinkle;
    for (size_t i = 0; i < vcount; ++i)
    {
        const SmoothBind& b = m_smooth_binds[i];
        // Detect if active bound nodes separated far beyond rest spacing (e.g. exploded/disassembled panels)
        bool tornVert = false;
        const int primarySlot = b.slot[0];
        const SmoothNode& sn0 = m_smooth_nodes[primarySlot];
        for (int j = 1; j < SmoothBind::MAX_NODES; ++j)
        {
            if (b.weight[j] <= 0.05f) continue;
            const SmoothNode& snj = m_smooth_nodes[b.slot[j]];
            const float restPair = sn0.rest.distance(snj.rest);
            const float tornLim = std::max(restPair * 2.10f, restPair + 0.34f);
            if (sn0.pos.squaredDistance(snj.pos) > tornLim * tornLim)
            {
                tornVert = true;
                break;
            }
        }
        float m[12] = {};
        float strain = 0.0f, squeeze = 0.0f, damaged = 0.0f;
        if (tornVert)
        {
            const Frame& f0 = frames[primarySlot];
            for (int e = 0; e < 12; ++e) m[e] = f0.m[e];
            strain = f0.strain;
            squeeze = f0.squeeze;
            damaged = f0.damaged;
        }
        else
        {
            for (int j = 0; j < SmoothBind::MAX_NODES; ++j)
            {
                const float w = b.weight[j];
                if (w <= 0.0f) continue;
                const Frame& f = frames[b.slot[j]];
                for (int e = 0; e < 12; ++e) m[e] += f.m[e] * w;
                strain += f.strain * w;
                squeeze += f.squeeze * w;
                damaged += f.damaged * w;
            }
        }
        const auto turn = [&m](const Vector3& v) {
            return Vector3(m[0] * v.x + m[3] * v.y + m[6] * v.z, m[1] * v.x + m[4] * v.y + m[7] * v.z, m[2] * v.x + m[5] * v.y + m[8] * v.z);
        };
        const Vector3& geo = m_smooth_rest_geo[m_smooth_weld[i]];
        Vector3 p = turn(m_smooth_rest[i]) + Vector3(m[9], m[10], m[11]);
        const float bump = buckle * Math::Clamp((squeeze - 0.04f) / 0.30f, 0.0f, 1.0f);
        if (bump > 0.0f) p += turn(m_smooth_noise[i]) * bump;
        m_dst_positions[i] = p;
        m_dst_normals[i] = turn(m_smooth_rest_normal[i]) - turn(geo);       // finished below
        m_vert_torn[i] = tornVert ? 1u : 0u;

        const float hit = Math::Clamp((damaged - 0.25f) / 0.5f, 0.0f, 1.0f);
        m_damage_alphas[i] = std::max(Math::Clamp((strain - 0.035f) / 0.115f, 0.0f, 1.0f), 0.9f * hit * hit * (3.0f - 2.0f * hit));
        m_scrape_alphas[i] = m_vertex_scrape[i];
        m_scrape_dirs[i] = m_vertex_scrape_dir[i];
    }

    SolveHardPieces();

    // The light must show the dents: take the authored normal and turn it as much as the surface itself has turned.
    m_smooth_geo.assign(vcount, Vector3::ZERO);
    for (size_t t = 0; t + 2 < m_indices.size(); t += 3)
    {
        const uint32_t a = m_indices[t], b = m_indices[t + 1], c = m_indices[t + 2];
        const Vector3 n = (m_dst_positions[b] - m_dst_positions[a]).crossProduct(m_dst_positions[c] - m_dst_positions[a]);
        for (uint32_t i : {a, b, c}) m_smooth_geo[m_smooth_weld[i]] += n;
    }
    Vector3 lo(1e9f, 1e9f, 1e9f), hi(-1e9f, -1e9f, -1e9f);
    for (size_t i = 0; i < vcount; ++i)
    {
        if (m_smooth_weld[i] == i) m_smooth_geo[i] = m_smooth_geo[i].normalisedCopy();
        lo.makeFloor(m_dst_positions[i]);
        hi.makeCeil(m_dst_positions[i]);
    }
    for (size_t i = 0; i < vcount; ++i)
        m_dst_normals[i] = (m_dst_normals[i] + m_smooth_geo[m_smooth_weld[i]]).normalisedCopy();
    m_local_aabb_min = lo;
    m_local_aabb_max = hi;
    UpdateTornTriangles();
}

void FlexBodyInstance::ComputeLocal(const Actor& actor, const Vector3& origin, const Matrix3& basis)
{
    const node_t* nodes = actor.ar_nodes;
    if (!nodes) return;
    if (m_wrinkle >= 0.0f && m_wheel_index < 0)
    {
        ComputeSmooth(actor, origin, basis);
        return;
    }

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

std::vector<Vector3> FlexBodyInstance::RestPositions(const Actor& actor) const
{
    const auto& rest = actor.ar_initial_node_positions;
    std::vector<Vector3> out;
    out.reserve(m_locators.size());
    for (const FlexLocator& l : m_locators)
    {
        const Vector3 x = rest[l.nx] - rest[l.ref], y = rest[l.ny] - rest[l.ref];
        out.push_back(rest[l.ref] + x * l.coords.x + y * l.coords.y + x.crossProduct(y).normalisedCopy() * l.coords.z);
    }
    return out;
}

void FlexBodyInstance::KeepTriangles(const std::vector<uint8_t>& keep)
{
    size_t n = 0;
    for (size_t t = 0; t < m_tri_rest_max_edge.size() && t < keep.size(); ++t)
    {
        if (!keep[t]) continue;
        for (int c = 0; c < 3; ++c) m_indices[3 * n + c] = m_indices[3 * t + c];
        m_tri_rest_max_edge[n++] = m_tri_rest_max_edge[t];
    }
    if (n == 0) { m_indices[0] = m_indices[1] = m_indices[2] = 0; n = 1; }     // a surface needs one
    m_indices.resize(3 * n);
    m_tri_rest_max_edge.resize(n);
    m_tri_torn.assign(n, 0);
    m_active_indices = m_indices;
    ++m_mesh_revision;
    ++m_index_revision;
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
    ++m_scrape_revision;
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
    for (SmoothNode& sn : m_smooth_nodes) sn.turn = Quaternion::IDENTITY;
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
    if (modified) { ++m_mesh_revision; ++m_scrape_revision; }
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
        ++m_scrape_revision;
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
    if (changed) { ++m_mesh_revision; ++m_scrape_revision; }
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
    m_has_last_pose = false;
    m_tire_revision = 0;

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
    const node_t* ray0Node = (wh.wh_num_nodes > 0 && wh.wh_nodes[0]) ? wh.wh_nodes[0] : &nodes[m_base_node_idx];
    const int halfIdx = (m_num_rays / 2) * 2;
    const node_t* rayHalfNode = (halfIdx < wh.wh_num_nodes && wh.wh_nodes[halfIdx]) ? wh.wh_nodes[halfIdx] : &nodes[m_base_node_idx + halfIdx];
    const Vector3 ray0Pos = ray0Node->AbsPosition;
    const Vector3 rayHalfPos = rayHalfNode->AbsPosition;
    if (m_has_last_pose)
    {
        const float maxD2 = std::max(
            std::max(hub[0].squaredDistance(m_last_hub0), hub[1].squaredDistance(m_last_hub1)),
            std::max(ray0Pos.squaredDistance(m_last_ray0), rayHalfPos.squaredDistance(m_last_ray_half)));
        if (maxD2 <= 1e-10f)
            return;
    }
    m_last_hub0 = hub[0];
    m_last_hub1 = hub[1];
    m_last_ray0 = ray0Pos;
    m_last_ray_half = rayHalfPos;
    m_has_last_pose = true;
    ++m_tire_revision;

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
