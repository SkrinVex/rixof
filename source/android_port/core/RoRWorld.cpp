/*
    This source file is part of Rigs of Rods Android Port
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2024 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#include "RoRWorld.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <fstream>

using namespace Ogre;
using namespace RoR;

ProvingGroundTerrain::ProvingGroundTerrain() = default;

float ProvingGroundTerrain::getHeightAt(float x, float z) const
{
    // Local offsets from proving-ground origin (512, 512)
    const float lx = x - SPAWN_X;
    const float lz = z - SPAWN_Z;

    float h = 0.0f;

    // 1. Flat central asphalt proving ground: lx in [-45, 70], lz in [-45, 45]
    if (lx >= -45.0f && lx <= 70.0f && lz >= -45.0f && lz <= 45.0f)
    {
        // Washboard suspension test strip: lx in [-35, -10], lz in [10, 20]
        if (lx >= -35.0f && lx <= -10.0f && lz >= 10.0f && lz <= 20.0f)
        {
            float fadeX = std::sin(Math::Clamp((lx + 35.0f) / 25.0f, 0.0f, 1.0f) * Math::PI);
            float fadeZ = std::sin(Math::Clamp((lz - 10.0f) / 10.0f, 0.0f, 1.0f) * Math::PI);
            float wave = 0.5f * (1.0f - std::cos((lx + 35.0f) * 2.2f));
            h = std::max(h, 0.22f * wave * fadeX * fadeZ);
        }

        // Smooth jump ramp: lx in [-35, -18], lz in [-20, -10]
        if (lx >= -35.0f && lx <= -18.0f && lz >= -20.0f && lz <= -10.0f)
        {
            if (lx >= -30.0f)
            {
                float rampT = (-18.0f - lx) / 12.0f;
                float edgeZ = std::min(1.0f, std::min(lz + 20.0f, -10.0f - lz));
                h = std::max(h, 1.35f * Math::Clamp(rampT, 0.0f, 1.0f) * Math::Clamp(edgeZ, 0.0f, 1.0f));
            }
            else
            {
                float backT = (lx + 35.0f) / 5.0f;
                float edgeZ = std::min(1.0f, std::min(lz + 20.0f, -10.0f - lz));
                h = std::max(h, 1.35f * Math::Clamp(backT, 0.0f, 1.0f) * Math::Clamp(edgeZ, 0.0f, 1.0f));
            }
        }
        return h;
    }

    // 2. Gentle rolling terrain hills outside the proving pad
    float dx = std::max(0.0f, std::max(-45.0f - lx, lx - 70.0f));
    float dz = std::max(0.0f, std::max(-45.0f - lz, lz - 45.0f));
    float dist = std::sqrt(dx * dx + dz * dz);
    float blend = Math::Clamp(dist / 16.0f, 0.0f, 1.0f);
    float hills = (1.6f * std::sin(lx * 0.055f) * std::cos(lz * 0.055f) + 1.6f) +
                  0.8f * std::sin(lx * 0.11f + lz * 0.08f);
    return std::max(0.0f, blend * hills);
}

Vector3 ProvingGroundTerrain::getNormalAt(float x, float /*y*/, float z) const
{
    constexpr float eps = 0.25f;
    float hL = getHeightAt(x - eps, z);
    float hR = getHeightAt(x + eps, z);
    float hD = getHeightAt(x, z - eps);
    float hU = getHeightAt(x, z + eps);
    Vector3 n(hL - hR, 2.0f * eps, hD - hU);
    n.normalise();
    return n;
}

std::string ProvingGroundTerrain::getGroundModelNameAt(float x, float z) const
{
    const float lx = x - SPAWN_X;
    const float lz = z - SPAWN_Z;
    if (lx >= -45.0f && lx <= 70.0f && lz >= -45.0f && lz <= 45.0f)
    {
        if (lx >= -35.0f && lx <= -10.0f && lz >= 10.0f && lz <= 20.0f)
            return "concrete";
        return "asphalt";
    }
    return "gravel";
}

RoRWorld::RoRWorld() = default;

bool RoRWorld::Initialize(
    const std::string& groundModelsCfgText,
    const std::string& torqueModelsCfgText,
    const std::string& inertiaModelsCfgText)
{
    m_torque_models_text = torqueModelsCfgText;
    m_inertia_models_text = inertiaModelsCfgText;

    m_collisions = std::make_unique<Collisions>(Vector3(ProvingGroundTerrain::WORLD_SIZE, 256.0f, ProvingGroundTerrain::WORLD_SIZE));
    m_collisions->setTerrainQuery(&m_terrain);
    if (!groundModelsCfgText.empty())
        m_collisions->loadGroundModelsFromText(groundModelsCfgText);

    SetupObstacles();
    return true;
}

void RoRWorld::SetupObstacles()
{
    if (!m_collisions) return;
    // Concrete crash barrier straight ahead (-X direction from spawn at x=512, z=512) at lx = -36 (36 meters ahead)
    m_collisions->addCollisionBox(
        false, false,
        Vector3(ProvingGroundTerrain::SPAWN_X - 36.0f, 0.0f, ProvingGroundTerrain::SPAWN_Z),
        Vector3::ZERO,
        Vector3(-1.2f, -0.5f, -6.0f),
        Vector3(1.2f, 2.0f, 6.0f));

    // Nearby offset crash pillar for quick frontal-offset deformation testing
    m_collisions->addCollisionBox(
        false, false,
        Vector3(ProvingGroundTerrain::SPAWN_X - 20.0f, 0.0f, ProvingGroundTerrain::SPAWN_Z - 4.2f),
        Vector3::ZERO,
        Vector3(-1.1f, -0.5f, -1.1f),
        Vector3(1.1f, 1.6f, 1.1f));

    // Side concrete blocks for obstacle/slalom testing
    m_collisions->addCollisionBox(
        false, false,
        Vector3(ProvingGroundTerrain::SPAWN_X - 18.0f, 0.0f, ProvingGroundTerrain::SPAWN_Z - 28.0f),
        Vector3::ZERO,
        Vector3(-1.5f, -0.5f, -1.5f),
        Vector3(1.5f, 1.4f, 1.5f));

    m_collisions->addCollisionBox(
        false, false,
        Vector3(ProvingGroundTerrain::SPAWN_X + 25.0f, 0.0f, ProvingGroundTerrain::SPAWN_Z + 18.0f),
        Vector3::ZERO,
        Vector3(-1.5f, -0.5f, -2.5f),
        Vector3(1.5f, 1.2f, 2.5f));

    m_collisions->addCollisionBox(
        false, false,
        Vector3(ProvingGroundTerrain::SPAWN_X - 24.0f, 0.0f, ProvingGroundTerrain::SPAWN_Z + 22.0f),
        Vector3::ZERO,
        Vector3(-1.5f, -0.5f, -1.5f),
        Vector3(1.5f, 1.4f, 1.5f));

    m_collisions->addCollisionBox(
        false, false,
        Vector3(ProvingGroundTerrain::SPAWN_X + 14.0f, 0.0f, ProvingGroundTerrain::SPAWN_Z - 16.0f),
        Vector3::ZERO,
        Vector3(-2.5f, -0.5f, -2.5f),
        Vector3(2.5f, 0.35f, 2.5f));
}

bool RoRWorld::LoadVehicleFromText(const std::string& truckText, const std::string& filename, const Vector3& spawnOffset)
{
    auto actor = std::make_unique<Actor>();
    float groundY = m_terrain.getHeightAt(ProvingGroundTerrain::SPAWN_X + spawnOffset.x, ProvingGroundTerrain::SPAWN_Z + spawnOffset.z);
    Vector3 spawnPos(
        ProvingGroundTerrain::SPAWN_X + spawnOffset.x,
        groundY + 0.55f + spawnOffset.y,
        ProvingGroundTerrain::SPAWN_Z + spawnOffset.z);

    if (!actor->LoadFromTruckText(truckText, filename, spawnPos, Quaternion::IDENTITY, m_torque_models_text, m_inertia_models_text))
        return false;

    // Auto-place lowest node cleanly 8cm above terrain height so every vehicle settles gently
    if (actor->ar_num_nodes > 0)
    {
        float minY = actor->ar_nodes[0].AbsPosition.y;
        for (int i = 1; i < actor->ar_num_nodes; ++i)
            if (actor->ar_nodes[i].AbsPosition.y < minY)
                minY = actor->ar_nodes[i].AbsPosition.y;
        float desiredBottomY = groundY + 0.08f + spawnOffset.y;
        spawnPos.y += (desiredBottomY - minY);
        actor->ResetPosition(spawnPos, Quaternion::IDENTITY);
    }

    m_last_spawn_pos = spawnPos;
    m_actor = std::move(actor);
    m_accumulator = 0.0f;
    return true;
}

void RoRWorld::LoadFlexBodyMeshes(const std::unordered_map<std::string, std::vector<uint8_t>>& meshBuffers)
{
    if (m_actor)
        m_actor->LoadFlexBodyMeshes(meshBuffers);
}

bool RoRWorld::LoadVehicleFromFile(const std::string& filePath, const Vector3& spawnOffset)
{
    std::ifstream ifs(filePath);
    if (!ifs.is_open()) return false;
    std::ostringstream oss;
    oss << ifs.rdbuf();
    return LoadVehicleFromText(oss.str(), filePath, spawnOffset);
}

void RoRWorld::ResetVehicle()
{
    if (m_actor)
    {
        m_actor->ResetPosition(m_last_spawn_pos, Quaternion::IDENTITY);
        m_accumulator = 0.0f;
    }
}

void RoRWorld::StepFrame(float frameDeltaSeconds)
{
    if (!m_actor || m_actor->ar_physics_paused)
    {
        m_last_substep_count = 0;
        m_physics_step_time_ms = 0.0;
        m_substep_time_us = 0.0;
        return;
    }

    // Clamp frame delta to max 50 ms (100 substeps) to prevent simulation spiral of death on mobile
    float clampedDelta = Math::Clamp(frameDeltaSeconds, 0.0f, 0.05f);
    m_accumulator += clampedDelta;

    int numSteps = static_cast<int>(m_accumulator / PHYSICS_DT);
    if (numSteps <= 0)
    {
        m_last_substep_count = 0;
        m_physics_step_time_ms = 0.0;
        return;
    }
    m_accumulator -= static_cast<float>(numSteps) * PHYSICS_DT;
    StepExactSubsteps(numSteps);
}

void RoRWorld::StepExactSubsteps(int numSteps)
{
    if (!m_actor || numSteps <= 0) return;

    auto t0 = std::chrono::steady_clock::now();
    int subCounter = 0;
    for (int s = 0; s < numSteps; ++s)
    {
        subCounter++;
        bool doUpdate = (subCounter >= 33) || (s == numSteps - 1);
        m_actor->StepPhysics(m_collisions.get(), m_gravity, doUpdate, subCounter);
        if (doUpdate) subCounter = 0;
    }
    auto t1 = std::chrono::steady_clock::now();

    double totalUs = std::chrono::duration<double, std::micro>(t1 - t0).count();
    m_physics_step_time_ms = totalUs * 0.001;
    m_substep_time_us = totalUs / static_cast<double>(numSteps);
    m_last_substep_count = numSteps;
}

void RoRWorld::BuildDeformableBodyTriangles(std::vector<RenderVertex>& outVerts) const
{
    outVerts.clear();
    if (!m_actor) return;

    const auto& tris = m_actor->ar_submesh_tris;
    const node_t* nodes = m_actor->ar_nodes;
    if (!nodes) return;

    if (!tris.empty())
    {
        outVerts.reserve(tris.size() * 6);
        for (const auto& t : tris)
        {
            const Vector3& p0 = nodes[t.nodes[0]].AbsPosition;
            const Vector3& p1 = nodes[t.nodes[1]].AbsPosition;
            const Vector3& p2 = nodes[t.nodes[2]].AbsPosition;
            Vector3 n = (p1 - p0).crossProduct(p2 - p0).normalisedCopy();

            // Subtle stress tinting per triangle vertex based on collision/contact
            float r = 0.78f, g = 0.80f, b = 0.84f;
            if (nodes[t.nodes[0]].nd_has_mesh_contact || nodes[t.nodes[1]].nd_has_mesh_contact || nodes[t.nodes[2]].nd_has_mesh_contact)
            {
                r = 0.90f; g = 0.65f; b = 0.45f;
            }

            outVerts.push_back({p0.x, p0.y, p0.z, n.x, n.y, n.z, r, g, b, 1.0f, t.u[0], t.v[0]});
            outVerts.push_back({p1.x, p1.y, p1.z, n.x, n.y, n.z, r, g, b, 1.0f, t.u[1], t.v[1]});
            outVerts.push_back({p2.x, p2.y, p2.z, n.x, n.y, n.z, r, g, b, 1.0f, t.u[2], t.v[2]});

            if (t.backmesh)
            {
                Vector3 bn = -n;
                outVerts.push_back({p0.x, p0.y, p0.z, bn.x, bn.y, bn.z, r * 0.72f, g * 0.72f, b * 0.75f, 1.0f, t.u[0], t.v[0]});
                outVerts.push_back({p2.x, p2.y, p2.z, bn.x, bn.y, bn.z, r * 0.72f, g * 0.72f, b * 0.75f, 1.0f, t.u[2], t.v[2]});
                outVerts.push_back({p1.x, p1.y, p1.z, bn.x, bn.y, bn.z, r * 0.72f, g * 0.72f, b * 0.75f, 1.0f, t.u[1], t.v[1]});
            }
        }
    }
}

void RoRWorld::BuildDeformableWheelTriangles(std::vector<RenderVertex>& outVerts) const
{
    outVerts.clear();
    if (!m_actor) return;

    for (int w = 0; w < m_actor->ar_num_wheels; ++w)
    {
        const wheel_t& wh = m_actor->ar_wheels[w];
        if (wh.wh_num_nodes < 4 || !wh.wh_axis_node_0 || !wh.wh_axis_node_1) continue;

        int numRays = wh.wh_num_nodes / 2;
        const Vector3& ax0 = wh.wh_axis_node_0->AbsPosition;
        const Vector3& ax1 = wh.wh_axis_node_1->AbsPosition;

        auto pushTri = [&](const Vector3& a, const Vector3& b, const Vector3& c, float cr, float cg, float cb)
        {
            Vector3 n = (b - a).crossProduct(c - a).normalisedCopy();
            outVerts.push_back({a.x, a.y, a.z, n.x, n.y, n.z, cr, cg, cb, 1.0f, 0.0f, 0.0f});
            outVerts.push_back({b.x, b.y, b.z, n.x, n.y, n.z, cr, cg, cb, 1.0f, 1.0f, 0.0f});
            outVerts.push_back({c.x, c.y, c.z, n.x, n.y, n.z, cr, cg, cb, 1.0f, 0.5f, 1.0f});
        };

        for (int i = 0; i < numRays; ++i)
        {
            int next = (i + 1) % numRays;
            const Vector3& o0 = wh.wh_nodes[i * 2]->AbsPosition;
            const Vector3& in0 = wh.wh_nodes[i * 2 + 1]->AbsPosition;
            const Vector3& o1 = wh.wh_nodes[next * 2]->AbsPosition;
            const Vector3& in1 = wh.wh_nodes[next * 2 + 1]->AbsPosition;

            // Tire tread (dark rubber)
            pushTri(o0, in0, in1, 0.14f, 0.15f, 0.17f);
            pushTri(o0, in1, o1, 0.14f, 0.15f, 0.17f);
            // Reverse winding for double-sided visibility
            pushTri(o0, in1, in0, 0.14f, 0.15f, 0.17f);
            pushTri(o0, o1, in1, 0.14f, 0.15f, 0.17f);

            // Outer & inner sidewalls (lighter steel/rubber hub)
            float hubR = (i % 2 == 0) ? 0.34f : 0.44f;
            pushTri(ax0, o0, o1, hubR, hubR + 0.02f, hubR + 0.04f);
            pushTri(ax0, o1, o0, hubR, hubR + 0.02f, hubR + 0.04f);
            pushTri(ax1, in1, in0, hubR, hubR + 0.02f, hubR + 0.04f);
            pushTri(ax1, in0, in1, hubR, hubR + 0.02f, hubR + 0.04f);
        }
    }
}

void RoRWorld::BuildBeamSkeletonLines(std::vector<RenderLineVertex>& outLines, BeamOverlayMode mode) const
{
    outLines.clear();
    if (!m_actor || mode == BeamOverlayMode::HIDDEN) return;

    outLines.reserve(static_cast<size_t>(m_actor->ar_num_beams) * 2);
    for (int i = 0; i < m_actor->ar_num_beams; ++i)
    {
        const beam_t& b = m_actor->ar_beams[i];
        if (b.bm_broken || b.bm_disabled || !b.p1 || !b.p2) continue;
        if (b.bm_type == BEAM_VIRTUAL) continue;

        bool isShockOrHydro = (b.bounded == SHOCK1 || b.bounded == SHOCK2 || b.bounded == SHOCK3 || b.bm_type == BEAM_HYDRO);
        if (mode == BeamOverlayMode::SHOCKS_AND_HYDROS && !isShockOrHydro)
            continue;

        float r = 0.42f, g = 0.46f, bl = 0.52f;
        if (b.bounded == SHOCK1 || b.bounded == SHOCK2 || b.bounded == SHOCK3)
        {
            r = 0.25f; g = 0.85f; bl = 0.35f; // Green suspension shocks
        }
        else if (b.bm_type == BEAM_HYDRO)
        {
            r = 0.25f; g = 0.78f; bl = 0.92f; // Cyan steering hydros
        }
        else
        {
            // Stress + plastic deformation colormap
            float ratio = (b.minmaxposnegstress > 1.0f) ? Math::Clamp(std::abs(b.stress) / b.minmaxposnegstress, 0.0f, 1.0f) : 0.0f;
            float deformed = std::fabs(b.L - b.refL) > 0.002f ? 1.0f : 0.0f;
            r = Math::Clamp(0.35f + 0.65f * std::max(ratio, deformed), 0.0f, 1.0f);
            g = Math::Clamp(0.55f - 0.35f * ratio - 0.25f * deformed, 0.0f, 1.0f);
            bl = Math::Clamp(0.65f - 0.55f * std::max(ratio, deformed), 0.0f, 1.0f);
        }

        const Vector3& p1 = b.p1->AbsPosition;
        const Vector3& p2 = b.p2->AbsPosition;
        outLines.push_back({p1.x, p1.y, p1.z, r, g, bl, 1.0f});
        outLines.push_back({p2.x, p2.y, p2.z, r, g, bl, 1.0f});
    }
}

void RoRWorld::BuildTerrainTriangles(std::vector<RenderVertex>& outVerts, float minX, float maxX, float minZ, float maxZ, float step) const
{
    outVerts.clear();
    int nx = static_cast<int>((maxX - minX) / step);
    int nz = static_cast<int>((maxZ - minZ) / step);
    outVerts.reserve(static_cast<size_t>(nx * nz * 6));

    auto colorForPos = [&](float x, float z, float y) -> std::array<float, 3>
    {
        float lx = x - ProvingGroundTerrain::SPAWN_X;
        float lz = z - ProvingGroundTerrain::SPAWN_Z;
        if (lx >= -45.0f && lx <= 70.0f && lz >= -45.0f && lz <= 45.0f)
        {
            if (lx >= -35.0f && lx <= -10.0f && lz >= 10.0f && lz <= 20.0f)
                return {0.42f, 0.43f, 0.40f}; // Concrete washboard
            if (lx >= -35.0f && lx <= -18.0f && lz >= -20.0f && lz <= -10.0f)
                return {0.45f, 0.38f, 0.28f}; // Ramp
            // Subtle asphalt grid lines every 10 m
            bool grid = (std::fabs(std::fmod(lx + 100.0f, 10.0f)) < 0.35f || std::fabs(std::fmod(lz + 100.0f, 10.0f)) < 0.35f);
            return grid ? std::array<float, 3>{0.29f, 0.31f, 0.35f} : std::array<float, 3>{0.20f, 0.22f, 0.25f};
        }
        float hillTint = Math::Clamp(y * 0.12f, 0.0f, 0.15f);
        return {0.23f + hillTint, 0.28f + hillTint, 0.21f};
    };

    for (int ix = 0; ix < nx; ++ix)
    {
        float x0 = minX + static_cast<float>(ix) * step;
        float x1 = x0 + step;
        for (int iz = 0; iz < nz; ++iz)
        {
            float z0 = minZ + static_cast<float>(iz) * step;
            float z1 = z0 + step;

            float y00 = m_terrain.getHeightAt(x0, z0);
            float y10 = m_terrain.getHeightAt(x1, z0);
            float y01 = m_terrain.getHeightAt(x0, z1);
            float y11 = m_terrain.getHeightAt(x1, z1);

            Vector3 n00 = m_terrain.getNormalAt(x0, y00, z0);
            Vector3 n10 = m_terrain.getNormalAt(x1, y10, z0);
            Vector3 n01 = m_terrain.getNormalAt(x0, y01, z1);
            Vector3 n11 = m_terrain.getNormalAt(x1, y11, z1);

            auto c00 = colorForPos(x0, z0, y00);
            auto c10 = colorForPos(x1, z0, y10);
            auto c01 = colorForPos(x0, z1, y01);
            auto c11 = colorForPos(x1, z1, y11);

            // Triangle 1: (x0,z0) -> (x1,z0) -> (x1,z1)
            outVerts.push_back({x0, y00, z0, n00.x, n00.y, n00.z, c00[0], c00[1], c00[2], 1.0f, 0.f, 0.f});
            outVerts.push_back({x1, y10, z0, n10.x, n10.y, n10.z, c10[0], c10[1], c10[2], 1.0f, 1.f, 0.f});
            outVerts.push_back({x1, y11, z1, n11.x, n11.y, n11.z, c11[0], c11[1], c11[2], 1.0f, 1.f, 1.f});

            // Triangle 2: (x0,z0) -> (x1,z1) -> (x0,z1)
            outVerts.push_back({x0, y00, z0, n00.x, n00.y, n00.z, c00[0], c00[1], c00[2], 1.0f, 0.f, 0.f});
            outVerts.push_back({x1, y11, z1, n11.x, n11.y, n11.z, c11[0], c11[1], c11[2], 1.0f, 1.f, 1.f});
            outVerts.push_back({x0, y01, z1, n01.x, n01.y, n01.z, c01[0], c01[1], c01[2], 1.0f, 0.f, 1.f});
        }
    }
}
