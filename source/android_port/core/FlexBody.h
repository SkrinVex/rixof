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
    std::vector<uint32_t> indices;

    bool IsValid() const { return !positions.empty() && !indices.empty(); }
};

bool ParseRorMeshBinary(const uint8_t* data, size_t size, RawMeshData& outMesh);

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
};

struct FlexLocator
{
    NodeNum_t ref = 0;
    NodeNum_t nx = 0;
    NodeNum_t ny = 0;
    Ogre::Vector3 coords = Ogre::Vector3::ZERO;
};

class FlexBodyInstance
{
public:
    bool Init(const Actor& actor, const FlexBodyDef& def, const RawMeshData& mesh);
    void Compute(const Actor& actor);
    void Reset(const Actor& actor);

    const std::string& GetMeshName() const { return m_mesh_name; }
    const std::string& GetMaterialName() const { return m_material_name; }
    const std::vector<Ogre::Vector3>& GetPositions() const { return m_dst_positions; }
    const std::vector<Ogre::Vector3>& GetNormals() const { return m_dst_normals; }
    const std::vector<Ogre::Vector2>& GetUVs() const { return m_uvs; }
    const std::vector<float>& GetDamageAlphas() const { return m_damage_alphas; }
    const std::vector<uint32_t>& GetIndices() const { return m_indices; }

private:
    std::string m_mesh_name;
    std::string m_material_name;
    std::vector<FlexLocator> m_locators;
    std::vector<Ogre::Vector3> m_src_normals;
    std::vector<Ogre::Vector2> m_uvs;
    std::vector<uint32_t> m_indices;

    std::vector<Ogre::Vector3> m_dst_positions;
    std::vector<Ogre::Vector3> m_dst_normals;
    std::vector<float> m_damage_alphas;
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

private:
    int m_wheel_index = -1;
    int m_num_rays = 0;
    int m_base_node_idx = -1;
    float m_rim_radius = 0.2f;
    bool m_rim_reverse = false;
    float m_norm_y = 1.0f;
    std::string m_rim_mesh_name;
    std::string m_band_material_name;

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
