/*
    This source file is part of Rigs of Rods Android Port (Rixof)
    Native C++17 Ogre binary .mesh (v1.30 / v1.40 / v1.41) -> .rormesh converter.
*/

#include "OgreMeshConverter.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <set>
#include <string>
#include <unordered_map>

namespace RoR {

namespace {

struct Vec3f { float x = 0.0f, y = 0.0f, z = 0.0f; };
struct Vec2f { float u = 0.0f, v = 0.0f; };

struct GeomData
{
    std::vector<Vec3f> positions;
    std::vector<Vec3f> normals;
    std::vector<Vec2f> uvs0;
    std::vector<Vec2f> uvs1;
    bool hasNormals = false;
    bool valid = false;
};

static void ComputeSmoothNormals(GeomData& g, const std::vector<uint32_t>& indices)
{
    const size_t vc = g.positions.size();
    if (vc == 0 || indices.size() < 3) return;
    std::vector<Vec3f> acc(vc, Vec3f{0.0f, 0.0f, 0.0f});
    for (size_t i = 0; i + 2 < indices.size(); i += 3)
    {
        uint32_t i0 = indices[i + 0], i1 = indices[i + 1], i2 = indices[i + 2];
        if (i0 >= vc || i1 >= vc || i2 >= vc) continue;
        const Vec3f& p0 = g.positions[i0];
        const Vec3f& p1 = g.positions[i1];
        const Vec3f& p2 = g.positions[i2];
        const float e1x = p1.x - p0.x, e1y = p1.y - p0.y, e1z = p1.z - p0.z;
        const float e2x = p2.x - p0.x, e2y = p2.y - p0.y, e2z = p2.z - p0.z;
        const float nx = e1y * e2z - e1z * e2y;
        const float ny = e1z * e2x - e1x * e2z;
        const float nz = e1x * e2y - e1y * e2x;
        acc[i0].x += nx; acc[i0].y += ny; acc[i0].z += nz;
        acc[i1].x += nx; acc[i1].y += ny; acc[i1].z += nz;
        acc[i2].x += nx; acc[i2].y += ny; acc[i2].z += nz;
    }
    g.normals.resize(vc);
    for (size_t i = 0; i < vc; ++i)
    {
        float len = std::sqrt(acc[i].x * acc[i].x + acc[i].y * acc[i].y + acc[i].z * acc[i].z);
        if (len > 1e-6f)
            g.normals[i] = Vec3f{acc[i].x / len, acc[i].y / len, acc[i].z / len};
        else
            g.normals[i] = Vec3f{0.0f, 1.0f, 0.0f};
    }
    g.hasNormals = true;
}

struct SubmeshData
{
    std::string matName;
    bool useShared = false;
    std::vector<uint32_t> indices;
    GeomData geom;
};

struct VertElem
{
    uint16_t source = 0;
    uint16_t vtype = 0;
    uint16_t semantic = 0;
    uint16_t offset = 0;
    uint16_t index = 0;
};

struct VertBuf
{
    uint16_t stride = 0;
    size_t dataOffset = 0;
    size_t dataSize = 0;
};

inline bool ReadU16(const uint8_t* data, size_t size, size_t pos, uint16_t& out)
{
    if (pos + 2 > size) return false;
    std::memcpy(&out, data + pos, 2);
    return true;
}

inline bool ReadU32(const uint8_t* data, size_t size, size_t pos, uint32_t& out)
{
    if (pos + 4 > size) return false;
    std::memcpy(&out, data + pos, 4);
    return true;
}

inline bool ReadF32(const uint8_t* data, size_t size, size_t pos, float& out)
{
    if (pos + 4 > size) return false;
    std::memcpy(&out, data + pos, 4);
    return true;
}

inline void AppendU32(std::vector<uint8_t>& buf, uint32_t v)
{
    const uint8_t* p = reinterpret_cast<const uint8_t*>(&v);
    buf.insert(buf.end(), p, p + 4);
}

inline void AppendF32(std::vector<uint8_t>& buf, float v)
{
    const uint8_t* p = reinterpret_cast<const uint8_t*>(&v);
    buf.insert(buf.end(), p, p + 4);
}

bool ParseGeometry(const uint8_t* data, size_t size, size_t& pos, GeomData& outGeom)
{
    uint32_t vc = 0;
    if (!ReadU32(data, size, pos, vc)) return false;
    pos += 4;
    if (vc == 0 || vc > 500000u) return false;

    std::vector<VertElem> elems;
    std::unordered_map<uint16_t, VertBuf> vbufs;

    while (pos + 6 <= size)
    {
        uint16_t cid = 0;
        uint32_t clen = 0;
        if (!ReadU16(data, size, pos, cid) || !ReadU32(data, size, pos + 2, clen)) break;

        if (cid == 0x5100) // M_GEOMETRY_VERTEX_DECLARATION
        {
            size_t q = pos + 6;
            while (q + 6 <= size)
            {
                uint16_t ec = 0;
                uint32_t el = 0;
                if (!ReadU16(data, size, q, ec) || !ReadU32(data, size, q + 2, el)) break;
                if (ec == 0x5110) // M_GEOMETRY_VERTEX_ELEMENT
                {
                    if (q + 16 > size) return false;
                    VertElem ve;
                    ReadU16(data, size, q + 6, ve.source);
                    ReadU16(data, size, q + 8, ve.vtype);
                    ReadU16(data, size, q + 10, ve.semantic);
                    ReadU16(data, size, q + 12, ve.offset);
                    ReadU16(data, size, q + 14, ve.index);
                    elems.push_back(ve);
                    q += 16;
                }
                else
                {
                    break;
                }
            }
            pos = q;
        }
        else if (cid == 0x5200) // M_GEOMETRY_VERTEX_BUFFER
        {
            if (pos + 16 > size) return false;
            uint16_t bind = 0, vsize = 0;
            ReadU16(data, size, pos + 6, bind);
            ReadU16(data, size, pos + 8, vsize);
            size_t q = pos + 10;
            uint16_t dc = 0;
            uint32_t dl = 0;
            ReadU16(data, size, q, dc);
            ReadU32(data, size, q + 2, dl);
            if (dc == 0x5210) // M_GEOMETRY_VERTEX_BUFFER_DATA
            {
                const size_t nbytes = static_cast<size_t>(vc) * static_cast<size_t>(vsize);
                if (q + 6 + nbytes > size) return false;
                vbufs[bind] = VertBuf{vsize, q + 6, nbytes};
                pos = q + 6 + nbytes;
            }
            else
            {
                pos += std::max<size_t>(clen, 6);
            }
        }
        else
        {
            break;
        }
    }

    const VertElem* posElem = nullptr;
    const VertElem* normElem = nullptr;
    const VertElem* uv0Elem = nullptr;
    const VertElem* uv1Elem = nullptr;

    for (const auto& e : elems)
    {
        if (e.semantic == 1 && !posElem) posElem = &e; // VES_POSITION
        else if (e.semantic == 4 && !normElem) normElem = &e; // VES_NORMAL
        else if (e.semantic == 7) // VES_TEXTURE_COORDINATES
        {
            if (e.index == 0 && !uv0Elem) uv0Elem = &e;
            else if (e.index == 1 && !uv1Elem) uv1Elem = &e;
            else if (!uv0Elem) uv0Elem = &e;
        }
    }

    if (!posElem || vbufs.find(posElem->source) == vbufs.end())
        return false;

    const VertBuf& pbuf = vbufs[posElem->source];
    if (pbuf.stride < posElem->offset + 12) return false;

    outGeom.positions.resize(vc);
    for (uint32_t i = 0; i < vc; ++i)
    {
        const size_t base = pbuf.dataOffset + static_cast<size_t>(i) * pbuf.stride + posElem->offset;
        ReadF32(data, size, base + 0, outGeom.positions[i].x);
        ReadF32(data, size, base + 4, outGeom.positions[i].y);
        ReadF32(data, size, base + 8, outGeom.positions[i].z);
    }

    outGeom.normals.assign(vc, Vec3f{0.0f, 1.0f, 0.0f});
    outGeom.hasNormals = false;
    if (normElem && vbufs.find(normElem->source) != vbufs.end())
    {
        const VertBuf& nbuf = vbufs[normElem->source];
        if (nbuf.stride >= normElem->offset + 12)
        {
            for (uint32_t i = 0; i < vc; ++i)
            {
                const size_t base = nbuf.dataOffset + static_cast<size_t>(i) * nbuf.stride + normElem->offset;
                ReadF32(data, size, base + 0, outGeom.normals[i].x);
                ReadF32(data, size, base + 4, outGeom.normals[i].y);
                ReadF32(data, size, base + 8, outGeom.normals[i].z);
            }
            outGeom.hasNormals = true;
        }
    }

    auto readUVs = [&](const VertElem* elem, std::vector<Vec2f>& dst) {
        if (!elem || vbufs.find(elem->source) == vbufs.end()) return;
        const VertBuf& ubuf = vbufs[elem->source];
        const size_t need = (elem->vtype == 2) ? 12 : 8;
        if ((elem->vtype != 1 && elem->vtype != 2) || ubuf.stride < elem->offset + need) return;
        dst.resize(vc);
        for (uint32_t i = 0; i < vc; ++i)
        {
            const size_t base = ubuf.dataOffset + static_cast<size_t>(i) * ubuf.stride + elem->offset;
            ReadF32(data, size, base + 0, dst[i].u);
            ReadF32(data, size, base + 4, dst[i].v);
        }
    };

    readUVs(uv0Elem, outGeom.uvs0);
    if (outGeom.uvs0.empty())
        outGeom.uvs0.assign(vc, Vec2f{0.0f, 0.0f});
    readUVs(uv1Elem, outGeom.uvs1);

    outGeom.valid = true;
    return true;
}

} // namespace

bool ConvertOgreMeshBytesToRorMesh(
    const uint8_t* data,
    size_t size,
    std::vector<uint8_t>& outRorMesh,
    bool preserveSubmeshes)
{
    outRorMesh.clear();
    if (!data || size < 16) return false;

    uint16_t hdrId = 0;
    if (!ReadU16(data, size, 0, hdrId) || hdrId != 0x1000)
        return false;

    size_t pos = 2;
    while (pos < size && data[pos] != '\n') pos++;
    if (pos >= size) return false;
    pos++; // skip '\n'

    uint16_t mcid = 0;
    uint32_t mlen = 0;
    if (!ReadU16(data, size, pos, mcid) || !ReadU32(data, size, pos + 2, mlen) || mcid != 0x3000)
        return false;
    pos += 6;
    if (pos >= size) return false;
    pos += 1; // skeletallyAnimated

    GeomData sharedGeom;
    std::vector<SubmeshData> rawSubmeshes;

    while (pos + 6 <= size)
    {
        uint16_t cid = 0;
        uint32_t clen = 0;
        if (!ReadU16(data, size, pos, cid) || !ReadU32(data, size, pos + 2, clen)) break;

        if (cid == 0x5000) // M_GEOMETRY (shared)
        {
            size_t q = pos + 6;
            if (!ParseGeometry(data, size, q, sharedGeom)) break;
            pos = q;
        }
        else if (cid == 0x4000) // M_SUBMESH
        {
            size_t q = pos + 6;
            size_t nl = q;
            while (nl < size && data[nl] != '\n') nl++;
            if (nl >= size) break;

            SubmeshData sm;
            sm.matName.assign(reinterpret_cast<const char*>(data + q), nl - q);
            while (!sm.matName.empty() && (sm.matName.back() == '\r' || sm.matName.back() == ' ' || sm.matName.back() == '\t'))
                sm.matName.pop_back();
            q = nl + 1;
            if (q + 6 > size) break;

            sm.useShared = (data[q] != 0);
            q += 1;
            uint32_t idxCount = 0;
            ReadU32(data, size, q, idxCount);
            q += 4;
            bool idx32 = (data[q] != 0);
            q += 1;

            const size_t ibytes = static_cast<size_t>(idxCount) * (idx32 ? 4u : 2u);
            if (idxCount > 2000000u || q + ibytes > size) break;

            sm.indices.resize(idxCount);
            if (idx32)
            {
                std::memcpy(sm.indices.data(), data + q, ibytes);
            }
            else
            {
                for (uint32_t i = 0; i < idxCount; ++i)
                {
                    uint16_t v = 0;
                    std::memcpy(&v, data + q + static_cast<size_t>(i) * 2u, 2);
                    sm.indices[i] = static_cast<uint32_t>(v);
                }
            }
            q += ibytes;

            while (q + 6 <= size)
            {
                uint16_t sc = 0;
                uint32_t sl = 0;
                if (!ReadU16(data, size, q, sc) || !ReadU32(data, size, q + 2, sl)) break;
                if (sc == 0x5000)
                {
                    size_t gq = q + 6;
                    if (!ParseGeometry(data, size, gq, sm.geom)) break;
                    q = gq;
                }
                else if (sc == 0x4010) // M_SUBMESH_OPERATION
                {
                    q += 8;
                }
                else if (sc == 0x4100 || sc == 0x4200)
                {
                    if (sl < 6 || q + sl > size) break;
                    q += sl;
                }
                else
                {
                    break;
                }
            }

            rawSubmeshes.push_back(std::move(sm));
            pos = q;
        }
        else if (cid == 0x6000 || cid == 0x7000 || cid == 0x8000 || cid == 0x8100 ||
                 cid == 0x9000 || cid == 0xA000 || cid == 0xB000 || cid == 0xC000 || cid == 0xD000)
        {
            if (clen >= 6 && pos + clen <= size) pos += clen;
            else break;
        }
        else
        {
            break;
        }
    }

    struct ResolvedSub
    {
        std::string matName;
        const GeomData* g = nullptr;
        const std::vector<uint32_t>* indices = nullptr;
    };
    std::vector<ResolvedSub> validSubs;
    std::set<std::string> distinctMats;
    // Compute smooth area-weighted vertex normals for legacy Ogre .mesh files omitting VES_NORMAL
    if (sharedGeom.valid && !sharedGeom.hasNormals)
    {
        std::vector<uint32_t> sharedIdx;
        for (const auto& sm : rawSubmeshes)
            if (sm.useShared) sharedIdx.insert(sharedIdx.end(), sm.indices.begin(), sm.indices.end());
        ComputeSmoothNormals(sharedGeom, sharedIdx);
    }
    for (auto& sm : rawSubmeshes)
    {
        if (!sm.useShared && sm.geom.valid && !sm.geom.hasNormals)
            ComputeSmoothNormals(sm.geom, sm.indices);
        const GeomData* g = sm.useShared ? &sharedGeom : &sm.geom;
        if (!g->valid || g->positions.empty() || sm.indices.empty()) continue;
        validSubs.push_back(ResolvedSub{sm.matName, g, &sm.indices});
        distinctMats.insert(sm.matName);
    }
    if (validSubs.empty()) return false;

    outRorMesh.reserve(size / 2 + 256);
    const char magic[4] = {'R', 'O', 'R', 'M'};
    outRorMesh.insert(outRorMesh.end(), magic, magic + 4);

    if (preserveSubmeshes && validSubs.size() > 1 && distinctMats.size() > 1)
    {
        AppendU32(outRorMesh, 3u);
        AppendU32(outRorMesh, static_cast<uint32_t>(validSubs.size()));
        for (const auto& rs : validSubs)
        {
            AppendU32(outRorMesh, static_cast<uint32_t>(rs.matName.size()));
            outRorMesh.insert(outRorMesh.end(), rs.matName.begin(), rs.matName.end());
            const uint32_t vc = static_cast<uint32_t>(rs.g->positions.size());
            const uint32_t ic = static_cast<uint32_t>(rs.indices->size());
            AppendU32(outRorMesh, vc);
            AppendU32(outRorMesh, ic);
            for (uint32_t i = 0; i < vc; ++i)
            {
                AppendF32(outRorMesh, rs.g->positions[i].x);
                AppendF32(outRorMesh, rs.g->positions[i].y);
                AppendF32(outRorMesh, rs.g->positions[i].z);
                AppendF32(outRorMesh, rs.g->normals[i].x);
                AppendF32(outRorMesh, rs.g->normals[i].y);
                AppendF32(outRorMesh, rs.g->normals[i].z);
                AppendF32(outRorMesh, rs.g->uvs0[i].u);
                AppendF32(outRorMesh, rs.g->uvs0[i].v);
            }
            for (uint32_t ix : *rs.indices)
                AppendU32(outRorMesh, ix);
        }
        return true;
    }

    // Merge into v1 (UV0) or v2 (UV0 + UV1)
    bool hasUV1 = false;
    for (const auto& rs : validSubs)
    {
        if (rs.g->uvs1.size() == rs.g->positions.size() && !rs.g->uvs1.empty())
            hasUV1 = true;
    }

    std::vector<Vec3f> allPos, allNrm;
    std::vector<Vec2f> allUv0, allUv1;
    std::vector<uint32_t> allIdx;
    for (const auto& rs : validSubs)
    {
        const uint32_t base = static_cast<uint32_t>(allPos.size());
        allPos.insert(allPos.end(), rs.g->positions.begin(), rs.g->positions.end());
        allNrm.insert(allNrm.end(), rs.g->normals.begin(), rs.g->normals.end());
        allUv0.insert(allUv0.end(), rs.g->uvs0.begin(), rs.g->uvs0.end());
        if (hasUV1)
        {
            if (rs.g->uvs1.size() == rs.g->positions.size())
                allUv1.insert(allUv1.end(), rs.g->uvs1.begin(), rs.g->uvs1.end());
            else
                allUv1.insert(allUv1.end(), rs.g->positions.size(), Vec2f{0.0f, 0.0f});
        }
        for (uint32_t ix : *rs.indices)
            allIdx.push_back(base + ix);
    }

    const uint32_t version = hasUV1 ? 2u : 1u;
    const std::string& mat0 = validSubs[0].matName;
    AppendU32(outRorMesh, version);
    AppendU32(outRorMesh, static_cast<uint32_t>(mat0.size()));
    outRorMesh.insert(outRorMesh.end(), mat0.begin(), mat0.end());
    AppendU32(outRorMesh, static_cast<uint32_t>(allPos.size()));
    AppendU32(outRorMesh, static_cast<uint32_t>(allIdx.size()));

    for (size_t i = 0; i < allPos.size(); ++i)
    {
        AppendF32(outRorMesh, allPos[i].x);
        AppendF32(outRorMesh, allPos[i].y);
        AppendF32(outRorMesh, allPos[i].z);
        AppendF32(outRorMesh, allNrm[i].x);
        AppendF32(outRorMesh, allNrm[i].y);
        AppendF32(outRorMesh, allNrm[i].z);
        AppendF32(outRorMesh, allUv0[i].u);
        AppendF32(outRorMesh, allUv0[i].v);
        if (hasUV1)
        {
            AppendF32(outRorMesh, allUv1[i].u);
            AppendF32(outRorMesh, allUv1[i].v);
        }
    }
    for (uint32_t ix : allIdx)
        AppendU32(outRorMesh, ix);
    return true;
}

} // namespace RoR
