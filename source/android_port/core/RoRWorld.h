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

#include "Collisions.h"
#include "RoRActor.h"

#include <memory>
#include <string>
#include <vector>

namespace RoR {

struct RenderVertex
{
    float px, py, pz;
    float nx, ny, nz;
    float r, g, b, a;
    float u, v;
};

struct RenderLineVertex
{
    float px, py, pz;
    float r, g, b, a;
};

enum class BeamOverlayMode : int
{
    ALL_STRESS = 0,
    SHOCKS_AND_HYDROS = 1,
    HIDDEN = 2
};

class ProvingGroundTerrain final : public TerrainHeightQuery
{
public:
    ProvingGroundTerrain();

    float getHeightAt(float x, float z) const override;
    Ogre::Vector3 getNormalAt(float x, float y, float z) const override;
    std::string getGroundModelNameAt(float x, float z) const override;

    static constexpr float WORLD_SIZE = 1024.0f;
    static constexpr float SPAWN_X = 512.0f;
    static constexpr float SPAWN_Z = 512.0f;
};

class RoRWorld
{
public:
    RoRWorld();
    ~RoRWorld() = default;

    bool Initialize(
        const std::string& groundModelsCfgText,
        const std::string& torqueModelsCfgText,
        const std::string& inertiaModelsCfgText);

    bool LoadVehicleFromText(const std::string& truckText, const std::string& filename, const Ogre::Vector3& spawnOffset = Ogre::Vector3::ZERO);
    bool LoadVehicleFromFile(const std::string& filePath, const Ogre::Vector3& spawnOffset = Ogre::Vector3::ZERO);
    void LoadFlexBodyMeshes(const std::unordered_map<std::string, std::vector<uint8_t>>& meshBuffers);

    void StepFrame(float frameDeltaSeconds);
    void StepExactSubsteps(int numSteps);
    void ResetVehicle();

    Actor* GetActor() { return m_actor.get(); }
    const Actor* GetActor() const { return m_actor.get(); }
    Collisions* GetCollisions() { return m_collisions.get(); }
    const Collisions* GetCollisions() const { return m_collisions.get(); }
    const ProvingGroundTerrain& GetTerrain() const { return m_terrain; }

    // Deformable geometry builders from live soft-body state
    void BuildDeformableBodyTriangles(std::vector<RenderVertex>& outVerts) const;
    void BuildDeformableWheelTriangles(std::vector<RenderVertex>& outVerts) const;
    void BuildBeamSkeletonLines(std::vector<RenderLineVertex>& outLines, BeamOverlayMode mode) const;
    void BuildTerrainTriangles(std::vector<RenderVertex>& outVerts, float minX = 432.0f, float maxX = 592.0f, float minZ = 432.0f, float maxZ = 592.0f, float step = 2.0f) const;

    double GetPhysicsStepTimeMs() const { return m_physics_step_time_ms; }
    double GetSubstepTimeUs() const { return m_substep_time_us; }
    int    GetLastSubstepCount() const { return m_last_substep_count; }
    float  GetGravity() const { return m_gravity; }

private:
    void SetupObstacles();

    ProvingGroundTerrain m_terrain;
    std::unique_ptr<Collisions> m_collisions;
    std::unique_ptr<Actor> m_actor;

    std::string m_torque_models_text;
    std::string m_inertia_models_text;

    float  m_gravity = DEFAULT_GRAVITY;
    float  m_accumulator = 0.0f;
    double m_physics_step_time_ms = 0.0;
    double m_substep_time_us = 0.0;
    int    m_last_substep_count = 0;
    Ogre::Vector3 m_last_spawn_pos{ProvingGroundTerrain::SPAWN_X, 0.65f, ProvingGroundTerrain::SPAWN_Z};
};

} // namespace RoR
