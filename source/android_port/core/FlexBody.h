/*
    This source file is part of Rigs of Rods Android Port
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2024 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#pragma once

#include "OgreMathCompat.h"
#include "SimConstants.h"

#include <cstdint>
#include <string>
#include <vector>

namespace RoR {

class Actor;

struct RawMeshData
{
    std::string materialName;
    std::vector<Ogre::Vector3> positions;
    std::vector<Ogre::Vector3> normals;
    std::vector<Ogre::Vector2> uvs;
    std::vector<Ogre::Vector2> uvs2;
    std::vector<uint32_t> colors;           // v4: RGBA8, sRGB; none otherwise
    std::vector<uint32_t> indices;

    bool IsValid() const { return !positions.empty() && !indices.empty(); }
};

bool ParseRorMeshBinary(const uint8_t* data, size_t size, RawMeshData& outMesh);

bool ParseRorMeshMulti(const uint8_t* data, size_t size, std::vector<RawMeshData>& surfaces);

struct ManagedMaterialDef
{
    std::string name;
    std::string effect; // flexmesh_standard, flexmesh_transparent, mesh_standard, etc.
    std::string tex1;   // albedo / diffuse
    std::string tex2;   // damage or specular
    std::string tex3;   // specular (for flexmesh_*)
};

struct FlexBodyDef
{
    NodeNum_t refNode = NODENUM_INVALID;
    NodeNum_t xNode = NODENUM_INVALID;
    NodeNum_t yNode = NODENUM_INVALID;
    Ogre::Vector3 offset = Ogre::Vector3::ZERO;
    Ogre::Vector3 rotDeg = Ogre::Vector3::ZERO;
    std::string meshName;
    std::vector<NodeNum_t> forsetNodes;
    int cameraMode = -2; // flexbody_camera_mode: -2 always, -1 exterior only, >=0 cinecam index
};

struct PropDef
{
    NodeNum_t refNode = NODENUM_INVALID;
    NodeNum_t xNode = NODENUM_INVALID;
    NodeNum_t yNode = NODENUM_INVALID;
    Ogre::Vector3 offset = Ogre::Vector3::ZERO;
    Ogre::Vector3 rotDeg = Ogre::Vector3::ZERO;
    std::string meshName;
    bool isSteeringWheel = false;
    std::string steerMeshName;
    Ogre::Vector3 steerOffset = Ogre::Vector3::ZERO;
    float steerMaxAngle = 450.0f;
    int cameraMode = -2; // prop_camera_mode: -2 always, -1 exterior only, >=0 cinecam index
};

struct FlexLocator
{
    NodeNum_t ref = 0;
    NodeNum_t nx = 0;
    NodeNum_t ny = 0;
    Ogre::Vector3 coords = Ogre::Vector3::ZERO;
    float restLenX = 0.0f;
    float restLenY = 0.0f;
    float restOffsetLen = 0.0f;
};

/// Smooth body (`;rixof_smooth_body`): a vertex follows its nearest nodes together, not one triangle of nodes.
struct SmoothBind
{
    static constexpr int MAX_NODES = 8;
    uint16_t slot[MAX_NODES] = {};      // index into FlexBodyInstance::m_smooth_nodes
    float weight[MAX_NODES] = {};       // add up to 1; 0 = unused
};

struct ScrapeStamp
{
    NodeNum_t nodeIdx = NODENUM_INVALID;
    Ogre::Vector3 worldPos = Ogre::Vector3::ZERO;
    Ogre::Vector3 worldVel = Ogre::Vector3::ZERO;
    float radius = 0.20f;
    float intensity = 0.0f;
};

class FlexBodyInstance
{
public:
    bool Init(const Actor& actor, const FlexBodyDef& def, const RawMeshData& mesh);
    void Compute(const Actor& actor);
    bool ComputeAdaptive(const Actor& actor, float deformThreshold = 0.0025f);
    // Lite dents are baked into the live mesh. Change only its rigid frame
    // while reviewing history, without consuming a dent or a hinge animation.
    void ComputeReplay(const Actor& actor, bool lite) {
        Ogre::Vector3 origin;
        Ogre::Matrix3 basis;
        if (lite && m_mesh_baked && ComputeAnchorFrame(actor, origin, basis))
            SetFrameTransform(origin, basis);
        else
            ComputeAdaptive(actor, 0.0025f);
    }
    void Reset(const Actor& actor);

    const std::string& GetMeshName() const { return m_mesh_name; }
    const std::string& GetMaterialName() const { return m_material_name; }
    const std::vector<Ogre::Vector3>& GetPositions() const { return m_dst_positions; }
    const std::vector<Ogre::Vector3>& GetNormals() const { return m_dst_normals; }
    const std::vector<Ogre::Vector2>& GetUVs() const { return m_uvs; }
    const std::vector<Ogre::Vector2>& GetUV2s() const { return m_uvs2; }
    /// Leaves out triangles for good: one flag each, 0 = gone. Before the vehicle is used.
    void KeepTriangles(const std::vector<uint8_t>& keep);
    /// Where the vertices were when the vehicle was built, in the coordinates of ar_initial_node_positions
    std::vector<Ogre::Vector3> RestPositions(const Actor& actor) const;
    /// Two per vertex, before and behind it: 0 = open to the outside, 255 = shut in. None = all of it is open. See BodyShell.
    const std::vector<uint8_t>& GetShelter() const { return m_shelter; }
    void SetShelter(std::vector<uint8_t> s) { if (s.size() == 2 * m_dst_positions.size()) { m_shelter = std::move(s); ++m_mesh_revision; ++m_index_revision; } }
    void SetUV2s(std::vector<Ogre::Vector2> uv) { if (uv.size() == m_dst_positions.size()) { m_uvs2 = std::move(uv); ++m_mesh_revision; } }
    const std::vector<float>& GetDamageAlphas() const { return m_damage_alphas; }
    const std::vector<float>& GetScrapeAlphas() const { return m_scrape_alphas; }
    const std::vector<Ogre::Vector2>& GetScrapeDirs() const { return m_scrape_dirs; }
    const std::vector<uint32_t>& GetIndices() const { return m_active_indices.empty() ? m_indices : m_active_indices; }
    const std::vector<FlexLocator>& GetLocators() const { return m_locators; }
    const Ogre::Vector3& GetFrameOrigin() const { return m_frame_origin; }
    const Ogre::Matrix3& GetFrameBasis() const { return m_frame_basis; }
    const Ogre::Vector3& GetRestUp() const { return m_rest_up; }
    uint64_t ScrapeRevision() const { return m_scrape_revision; }
    uint64_t GetMeshRevision() const { return m_mesh_revision; }
    uint64_t GetIndexRevision() const { return m_index_revision; }
    bool IsAnchored() const { return m_has_anchor; }
    int GetWheelIndex() const { return m_wheel_index; }
    void SetWheelIndex(int wi) { m_wheel_index = wi; }
    int GetCameraMode() const { return m_camera_mode; }   // flexbody_camera_mode (see FlexBodyDef)
    const std::vector<NodeNum_t>& GetUsedNodes() const { return m_used_nodes; }

    void SetFrameTransform(const Ogre::Vector3& origin, const Ogre::Matrix3& basis)
    {
        m_frame_origin = origin;
        m_frame_basis = basis;
    }
    bool GetRestBoundsInBasis(
        const Ogre::Vector3& cm,
        const Ogre::Vector3& fwd,
        const Ogre::Vector3& up,
        const Ogre::Vector3& right,
        Ogre::Vector3& outMin,
        Ogre::Vector3& outMax) const;
    bool ApplyLiteImpactDent(
        const Ogre::Vector3& hitWorld,
        const Ogre::Vector3& inwardWorld,
        float radius,
        float maxDepth,
        float intensity);
    bool ApplyLocalizedScrapes(const Actor& actor, const std::vector<ScrapeStamp>& stamps);
    bool DecayLocalizedScrapes(float delta);

private:
    bool ComputeAnchorFrame(const Actor& actor, Ogre::Vector3& outOrigin, Ogre::Matrix3& outBasis) const;
    void ComputeLocal(const Actor& actor, const Ogre::Vector3& origin, const Ogre::Matrix3& basis);
    void UpdateTornTriangles();
    void InitSmooth(const Actor& actor, const std::vector<NodeNum_t>& nodeIndices, const std::vector<Ogre::Vector3>& worldVerts);
    void SolveSmoothNodes(const Actor& actor, const Ogre::Vector3& origin, const Ogre::Matrix3& basis);
    void ComputeSmooth(const Actor& actor, const Ogre::Vector3& origin, const Ogre::Matrix3& basis);
    void FindHardPieces(const Actor& actor);
    void SolveHardPieces();

    struct SmoothNode
    {
        NodeNum_t node = 0;
        Ogre::Vector3 rest = Ogre::Vector3::ZERO;       // in the anchor frame, like everything below
        int first = 0, count = 0;                       // range in m_smooth_links
        float spacing = 0.0f;                           // mean distance to the neighbours
        Ogre::Quaternion turn = Ogre::Quaternion::IDENTITY;
        Ogre::Vector3 pos = Ogre::Vector3::ZERO;
        float strain = 0.0f, squeeze = 0.0f, damaged = 0.0f;
    };
    struct SmoothLink { int slot = 0; float weight = 0.0f; Ogre::Vector3 rest = Ogre::Vector3::ZERO; };
    float m_wrinkle = -1.0f;                            // < 0: not a smooth body
    std::vector<SmoothNode> m_smooth_nodes;
    std::vector<SmoothLink> m_smooth_links;
    std::vector<SmoothBind> m_smooth_binds;
    std::vector<Ogre::Vector3> m_smooth_rest, m_smooth_rest_normal;     // vertices of the undamaged body
    std::vector<uint32_t> m_smooth_weld;                // vertices at one place share the first one's index
    std::vector<Ogre::Vector3> m_smooth_rest_geo, m_smooth_geo;         // normals of the shape itself, per weld
    std::vector<Ogre::Vector3> m_smooth_noise;
    /// A separate piece of the mesh made of something hard: a lamp, a handle, a pane. It moves with the metal around it
    /// and keeps its shape.
    struct HardPiece
    {
        std::vector<uint32_t> verts;
        Ogre::Vector3 center = Ogre::Vector3::ZERO;
        Ogre::Quaternion turn = Ogre::Quaternion::IDENTITY;
        Ogre::Vector3 outward = Ogre::Vector3::ZERO;    // of a flat piece on the skin; 0 = not flat
        float hardness = 1.0f;                          // 1 = keeps its shape, 0 = bends like sheet metal
    };
    std::vector<HardPiece> m_hard_pieces;

    std::string m_mesh_name;
    std::string m_material_name;
    std::vector<FlexLocator> m_locators;
    std::vector<Ogre::Vector3> m_src_normals;
    std::vector<Ogre::Vector2> m_uvs, m_uvs2;
    std::vector<uint8_t> m_shelter;
    std::vector<uint32_t> m_indices;
    std::vector<uint32_t> m_active_indices;
    std::vector<float> m_tri_rest_max_edge;
    std::vector<uint8_t> m_tri_torn;
    std::vector<uint8_t> m_vert_torn;

    std::vector<Ogre::Vector3> m_dst_positions;
    std::vector<Ogre::Vector3> m_dst_normals;
    std::vector<float> m_damage_alphas;
    std::vector<float> m_scrape_alphas;
    std::vector<Ogre::Vector2> m_scrape_dirs;
    std::vector<float> m_vertex_scrape;
    std::vector<Ogre::Vector2> m_vertex_scrape_dir;
    Ogre::Vector3 m_local_aabb_min = Ogre::Vector3(1e9f, 1e9f, 1e9f);
    Ogre::Vector3 m_local_aabb_max = Ogre::Vector3(-1e9f, -1e9f, -1e9f);
    bool m_scrape_dirty = false;
    uint64_t m_scrape_revision = 0;

    bool m_has_anchor = false;
    NodeNum_t m_anchor_ref = 0;
    NodeNum_t m_anchor_x = 0;
    NodeNum_t m_anchor_y = 0;
    std::vector<NodeNum_t> m_used_nodes;
    std::vector<Ogre::Vector3> m_cached_local_nodes;
    std::vector<uint8_t> m_cached_damaged;
    std::vector<uint8_t> m_cached_scrape;
    Ogre::Vector3 m_frame_origin = Ogre::Vector3::ZERO;
    Ogre::Matrix3 m_frame_basis{};
    Ogre::Vector3 m_rest_up = Ogre::Vector3::UNIT_Y;
    bool m_mesh_baked = false;
    uint64_t m_mesh_revision = 0;
    uint64_t m_index_revision = 0;
    int m_camera_mode = -2;
    int m_wheel_index = -1;
};

class FlexWheelVisual
{
public:
    bool Init(const Actor& actor, int wheelIndex);
    void UpdateTire(const Actor& actor);
    bool ComputeRimTransform(const Actor& actor, Ogre::Vector3& outPos, Ogre::Quaternion& outRot) const;

    int GetWheelIndex() const { return m_wheel_index; }
    const std::string& GetRimMeshName() const { return m_rim_mesh_name; }
    const std::string& GetBandMaterialName() const { return m_band_material_name; }
    const std::vector<Ogre::Vector3>& GetTirePositions() const { return m_tire_positions; }
    const std::vector<Ogre::Vector3>& GetTireNormals() const { return m_tire_normals; }
    const std::vector<Ogre::Vector2>& GetTireUVs() const { return m_tire_uvs; }
    const std::vector<uint32_t>& GetTireIndices() const { return m_tire_indices; }
    uint64_t GetTireRevision() const { return m_tire_revision; }

private:
    int m_wheel_index = -1;
    int m_num_rays = 0;
    int m_base_node_idx = -1;
    float m_rim_radius = 0.2f;
    bool m_rim_reverse = false;
    int m_smooth = 1; // drawn segments per wheel ray
    std::string m_rim_mesh_name;
    std::string m_band_material_name;
    uint64_t m_tire_revision = 0;
    Ogre::Vector3 m_last_hub0 = Ogre::Vector3::ZERO;
    Ogre::Vector3 m_last_hub1 = Ogre::Vector3::ZERO;
    Ogre::Vector3 m_last_ray0 = Ogre::Vector3::ZERO;
    Ogre::Vector3 m_last_ray_half = Ogre::Vector3::ZERO;
    bool m_has_last_pose = false;

    std::vector<Ogre::Vector3> m_tire_rays;      // tyre profile at every wheel ray
    std::vector<Ogre::Vector3> m_tire_positions;
    std::vector<Ogre::Vector3> m_tire_normals;
    std::vector<Ogre::Vector2> m_tire_uvs;
    std::vector<uint32_t> m_tire_indices;
};

bool ComputeNodeFrameTransform(
    const Actor& actor,
    NodeNum_t refNode,
    NodeNum_t xNode,
    NodeNum_t yNode,
    const Ogre::Vector3& offset,
    const Ogre::Vector3& rotDeg,
    Ogre::Vector3& outPos,
    Ogre::Quaternion& outRot);

} // namespace RoR
