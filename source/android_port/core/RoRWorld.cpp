#include <cstdlib>
/*
    This source file is part of Rigs of Rods Android Port
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2024 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#include "BodyDirt.h"
#include "BodyShell.h"
#include "Windscreen.h"
#include "RoRWorld.h"
#include "DynamicCollisions.h"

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

const char* ProvingGroundTerrain::getGroundModelCStringAt(float x, float z) const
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

std::string ProvingGroundTerrain::getGroundModelNameAt(float x, float z) const
{
    return getGroundModelCStringAt(x, z);
}

void HeightmapTerrain::Configure(
    float worldSizeX, float worldSizeY, float worldSizeZ,
    int gridW, int gridH, const std::vector<float>& heights,
    const std::string& defaultGroundModel)
{
    m_world_x = std::max(16.0f, worldSizeX);
    m_world_y = std::max(0.0f, worldSizeY);
    m_world_z = std::max(16.0f, worldSizeZ);
    m_grid_w = gridW;
    m_grid_h = gridH;
    m_heights = heights;
    if (m_heights.empty())
    {
        m_is_flat = true;
        m_flat_height = 0.0f;
        m_max_height = 0.0f;
    }
    else
    {
        float minH = m_heights[0];
        float maxH = m_heights[0];
        for (float h : m_heights)
        {
            if (h < minH) minH = h;
            if (h > maxH) maxH = h;
        }
        m_flat_height = minH * m_world_y;
        m_max_height = maxH * m_world_y;
        m_is_flat = ((m_max_height - m_flat_height) <= 1e-4f);
    }
    m_default_gm = defaultGroundModel.empty() ? "asphalt" : defaultGroundModel;
    m_gm_w = 0;
    m_gm_h = 0;
    m_gm_map.clear();
    m_gm_palette.clear();
}

void HeightmapTerrain::SetGroundModelMap(
    int mapW, int mapH, const std::vector<uint8_t>& data,
    const std::vector<std::string>& palette)
{
    if (mapW <= 0 || mapH <= 0 || static_cast<int>(data.size()) < mapW * mapH || palette.empty())
    {
        m_gm_w = 0;
        m_gm_h = 0;
        m_gm_map.clear();
        m_gm_palette.clear();
        return;
    }
    m_gm_w = mapW;
    m_gm_h = mapH;
    m_gm_map = data;
    m_gm_palette = palette;
}

float HeightmapTerrain::getHeightAt(float x, float z) const
{
    if (m_grid_w < 2 || m_grid_h < 2 || static_cast<int>(m_heights.size()) < m_grid_w * m_grid_h)
        return 0.0f;
    float u = Math::Clamp(x / m_world_x, 0.0f, 1.0f) * static_cast<float>(m_grid_w - 1);
    float v = Math::Clamp(z / m_world_z, 0.0f, 1.0f) * static_cast<float>(m_grid_h - 1);
    int ix0 = Math::Clamp(static_cast<int>(std::floor(u)), 0, m_grid_w - 1);
    int iz0 = Math::Clamp(static_cast<int>(std::floor(v)), 0, m_grid_h - 1);
    int ix1 = std::min(ix0 + 1, m_grid_w - 1);
    int iz1 = std::min(iz0 + 1, m_grid_h - 1);
    float fx = u - static_cast<float>(ix0);
    float fz = v - static_cast<float>(iz0);
    float h00 = m_heights[iz0 * m_grid_w + ix0];
    float h10 = m_heights[iz0 * m_grid_w + ix1];
    float h01 = m_heights[iz1 * m_grid_w + ix0];
    float h11 = m_heights[iz1 * m_grid_w + ix1];
    // Exact triangle-diagonal interpolation matching build_terrain_chunks ((i00,i10,i11) & (i00,i11,i01))
    // so visual ground triangles match physics terrain height to 0.000mm on steep slopes & ridges!
    float h = (fx >= fz)
        ? (h00 + fx * (h10 - h00) + fz * (h11 - h10))
        : (h00 + fx * (h11 - h01) + fz * (h01 - h00));
    return h * m_world_y;
}

Vector3 HeightmapTerrain::getNormalAt(float x, float /*y*/, float z) const
{
    const float epsX = (m_grid_w > 1) ? std::max(0.25f, m_world_x / static_cast<float>(m_grid_w - 1)) : 0.5f;
    const float epsZ = (m_grid_h > 1) ? std::max(0.25f, m_world_z / static_cast<float>(m_grid_h - 1)) : 0.5f;
    float hL = getHeightAt(x - epsX, z);
    float hR = getHeightAt(x + epsX, z);
    float hD = getHeightAt(x, z - epsZ);
    float hU = getHeightAt(x, z + epsZ);
    Vector3 n((hL - hR) / (2.0f * epsX), 1.0f, (hD - hU) / (2.0f * epsZ));
    n.normalise();
    return n;
}

const char* HeightmapTerrain::getGroundModelCStringAt(float x, float z) const
{
    if (m_gm_w > 0 && m_gm_h > 0 && !m_gm_palette.empty())
    {
        int ix = Math::Clamp(static_cast<int>((x / m_world_x) * static_cast<float>(m_gm_w)), 0, m_gm_w - 1);
        int iz = Math::Clamp(static_cast<int>((z / m_world_z) * static_cast<float>(m_gm_h)), 0, m_gm_h - 1);
        uint8_t idx = m_gm_map[static_cast<size_t>(iz * m_gm_w + ix)];
        if (idx < m_gm_palette.size())
            return m_gm_palette[idx].c_str();
    }
    return m_default_gm.c_str();
}

std::string HeightmapTerrain::getGroundModelNameAt(float x, float z) const
{
    return getGroundModelCStringAt(x, z);
}

RoRWorld::RoRWorld()
{
    StartWorkerPool();
}

RoRWorld::~RoRWorld()
{
    StopWorkerPool();
}

void RoRWorld::StartWorkerPool()
{
    if (!m_workers.empty()) return;
    const unsigned int hw = std::thread::hardware_concurrency();
    const int nWorkers = std::min(MAX_WORKERS, std::max(1, static_cast<int>(hw) - 1));
    m_pool_stop = false;
    m_workers.reserve(static_cast<size_t>(nWorkers));
    for (int w = 0; w < nWorkers; ++w)
    {
        m_workers.emplace_back([this]() {
            uint64_t myGen = 0;
            for (;;)
            {
                {
                    std::unique_lock<std::mutex> lk(m_pool_mutex);
                    m_pool_cv.wait(lk, [&]() { return m_pool_stop || m_pool_gen != myGen; });
                    if (m_pool_stop) return;
                    myGen = m_pool_gen;
                }
                for (;;)
                {
                    int idx = m_pool_next_task.fetch_add(1, std::memory_order_relaxed);
                    if (idx >= m_pool_task_count) break;
                    m_pool_fn(idx);
                    if (m_pool_remaining.fetch_sub(1, std::memory_order_acq_rel) == 1)
                    {
                        std::lock_guard<std::mutex> lk(m_pool_mutex);
                        m_pool_done_cv.notify_one();
                    }
                }
            }
        });
    }
}

void RoRWorld::StopWorkerPool()
{
    if (m_workers.empty()) return;
    {
        std::lock_guard<std::mutex> lk(m_pool_mutex);
        m_pool_stop = true;
    }
    m_pool_cv.notify_all();
    for (auto& t : m_workers)
        if (t.joinable()) t.join();
    m_workers.clear();
}

void RoRWorld::DispatchParallel(int count, const std::function<void(int)>& fn)
{
    if (count <= 1 || m_workers.empty())
    {
        for (int i = 0; i < count; ++i) fn(i);
        return;
    }
    {
        std::lock_guard<std::mutex> lk(m_pool_mutex);
        m_pool_fn = fn;
        m_pool_task_count = count;
        m_pool_next_task.store(0, std::memory_order_relaxed);
        m_pool_remaining.store(count, std::memory_order_release);
        m_pool_gen++;
    }
    m_pool_cv.notify_all();

    // Main thread participates in work too!
    for (;;)
    {
        int idx = m_pool_next_task.fetch_add(1, std::memory_order_relaxed);
        if (idx >= count) break;
        fn(idx);
        if (m_pool_remaining.fetch_sub(1, std::memory_order_acq_rel) == 1)
            break;
    }

    if (m_pool_remaining.load(std::memory_order_acquire) > 0)
    {
        std::unique_lock<std::mutex> lk(m_pool_mutex);
        m_pool_done_cv.wait(lk, [&]() { return m_pool_remaining.load(std::memory_order_acquire) == 0; });
    }
}

void RoRWorld::RebuildCollisions(const Vector3& worldSize)
{
    WakeParkedActors();
    m_collisions = std::make_unique<Collisions>(worldSize);
    m_collisions->setTerrainQuery(m_use_custom_terrain ? static_cast<TerrainHeightQuery*>(&m_custom_terrain)
                                                       : static_cast<TerrainHeightQuery*>(&m_terrain));
    m_collisions->setWinterMode(m_winter);
    SetWeather(m_weather);
    if (!m_ground_models_text.empty())
        m_collisions->loadGroundModelsFromText(m_ground_models_text);
}

void RoRWorld::SetWinterMode(bool on)
{
    WakeParkedActors();
    m_winter = on;
    if (m_collisions)
        m_collisions->setWinterMode(on);
    for (auto& a : m_actors)
        if (a) a->ar_winter_mode = on;
}

void RoRWorld::SetWeather(const Weather& w)
{
    const float keepTemp = m_weather.ambient_temp_c;
    m_weather = w;
    if (std::isnan(m_weather.ambient_temp_c))
        m_weather.ambient_temp_c = keepTemp;
    const float rainC = Math::Clamp(w.rain, 0.f, 1.f);
    const float wetC = Math::Clamp(w.wet, 0.f, 1.f);
    const float snowC = Math::Clamp(w.snow, 0.f, 1.f);
    for (auto& a : m_actors)
    {
        if (!a) continue;
        a->ar_weather_rain = rainC;
        a->ar_weather_wet = wetC;
        a->ar_weather_snow = snowC;
        a->ar_winter_mode = m_winter;
    }
    if (!m_collisions) return;
    GroundWeather& g = m_collisions->weather();
    // Parked cars sleep on dry and on wet ground alike: they stood still on it.
    g.wet = wetC;
    g.puddles = Math::Clamp(w.puddles, 0.f, 1.f);
    g.ice = Math::Clamp(w.ice, 0.f, 1.f);
    if (g.noise.size() != m_weather_noise.size()) g.noise = m_weather_noise;
}

void RoRWorld::SetAmbientTempC(float tempC)
{
    m_weather.ambient_temp_c = Math::Clamp(tempC, -40.0f, 45.0f);
    for (auto& a : m_actors)
    {
        if (!a) continue;
        a->ar_ambient_temp_c = m_weather.ambient_temp_c;
        if (a->ar_engine)
            a->ar_engine->setThermalState(a->ar_engine_temp_c, a->ar_ambient_temp_c);
    }
}

void RoRWorld::SetWeatherNoise(std::vector<uint8_t> texels)
{
    if (texels.size() != static_cast<size_t>(GroundWeather::NOISE) * GroundWeather::NOISE) return;
    m_weather_noise = std::move(texels);
    if (m_collisions) m_collisions->weather().noise = m_weather_noise;
}

void RoRWorld::FeelWeather(float batchTime)
{
    const bool falling = m_weather.rain > 0.f || m_weather.snow > 0.f;
    const bool windy = m_weather.wind.squaredLength() > 0.25f;
    for (auto& a : m_actors)
    {
        if (!a) continue;
        a->ar_windy = false;
        if (!falling && !windy) { a->ar_open_sky = 1.f; continue; }
        const auto box = a->ar_bounding_box;
        const Vector3 mid = (box.getMinimum() + box.getMaximum()) * 0.5f;
        const bool roofed = m_collisions->coverHeightAt(mid.x, mid.z) > box.getMaximum().y - 0.3f;
        a->ar_open_sky += ((roofed ? 0.f : 1.f) - a->ar_open_sky) * std::min(1.f, batchTime * 4.f);
        BodyDirt::Pose pose;
        if (!windy || a->m_traffic || a->ar_num_nodes < 8 || !BodyDirt::PoseOf(*a, pose)) continue;
        if (a->ar_body_size.x <= 0.f)
        {
            Vector3 lo(1e9f, 1e9f, 1e9f), hi(-1e9f, -1e9f, -1e9f);
            for (int i = 0; i < a->ar_num_nodes; ++i)
            {
                const Vector3 q = pose.ToLocal(a->ar_nodes[i].AbsPosition);
                lo.x = std::min(lo.x, q.x); lo.y = std::min(lo.y, q.y); lo.z = std::min(lo.z, q.z);
                hi.x = std::max(hi.x, q.x); hi.y = std::max(hi.y, q.y); hi.z = std::max(hi.z, q.z);
            }
            a->ar_body_size = hi - lo;
        }
        // Air against the body with the wind, less what it already feels from its own speed.
        const Vector3 size = a->ar_body_size;
        const auto press = [&](const Vector3& flow) {
            const float v = flow.length();
            if (v < 0.1f) return Vector3::ZERO;
            const float nose = std::fabs(flow.dotProduct(pose.along)) / v, flank = std::fabs(flow.dotProduct(pose.side)) / v;
            return flow * (0.6f * v * (nose * 0.38f * size.z * size.y + flank * 0.85f * size.x * size.y));
        };
        const Vector3 wind = m_weather.wind * (0.15f + 0.85f * a->ar_open_sky);
        a->ar_wind_push = (press(wind - pose.velocity) - press(-pose.velocity)) / static_cast<float>(a->ar_num_nodes);
        a->ar_wind_push.y = 0.f;
        a->ar_windy = std::isfinite(a->ar_wind_push.x + a->ar_wind_push.z);
    }
}

void RoRWorld::SetSnowDepth(float depth)
{
    if (!m_collisions)
        return;
    float sx = ProvingGroundTerrain::WORLD_SIZE, sz = ProvingGroundTerrain::WORLD_SIZE;
    if (m_use_custom_terrain)
    {
        sx = m_custom_terrain.GetWorldSizeX();
        sz = m_custom_terrain.GetWorldSizeZ();
    }
    WakeParkedActors();
    m_collisions->buildSnowField(depth, 0.0f, 0.0f, sx, sz, m_has_water, m_water_line);
}

void RoRWorld::SetMud(const std::vector<MudZone>& zones)
{
    if (!m_collisions)
        return;
    WakeParkedActors();
    constexpr float CELL = 1.0f;
    float lx = 1e30f, lz = 1e30f, hx = -1e30f, hz = -1e30f;
    for (const auto& q : zones)
    {
        lx = std::min(lx, q.x - q.rx); hx = std::max(hx, q.x + q.rx);
        lz = std::min(lz, q.z - q.rz); hz = std::max(hz, q.z + q.rz);
    }
    lx = std::floor(std::max(lx, 0.0f)); lz = std::floor(std::max(lz, 0.0f));
    const int w = zones.empty() ? 0 : static_cast<int>(std::ceil(hx - lx)) + 2, h = zones.empty() ? 0 : static_cast<int>(std::ceil(hz - lz)) + 2;
    if (w < 3 || h < 3 || static_cast<int64_t>(w) * h > 4000000)
    {
        m_collisions->setMud(0, 0, 0, 0, CELL, {});
        return;
    }
    std::vector<float> depth(static_cast<size_t>(w) * h, 0.0f);
    for (int j = 0; j < h; ++j)
        for (int i = 0; i < w; ++i)
        {
            const float x = lx + i * CELL, z = lz + j * CELL;
            for (const auto& q : zones)
            {
                const float dx = (x - q.x) / std::max(q.rx, 0.1f), dz = (z - q.z) / std::max(q.rz, 0.1f);
                const float in = 1.0f - std::sqrt(dx * dx + dz * dz);
                if (in <= 0.0f) continue;
                // Never as flat as water
                const float lumps = 0.08f * (Collisions::mudFirmness(x * 0.45f, z * 0.45f) - 1.0f);
                const float d = std::min({ q.level + lumps - GetGroundHeightAt(x, z), q.deepest, in * std::min(q.rx, q.rz) * 0.25f });
                depth[static_cast<size_t>(j) * w + i] = std::max(depth[static_cast<size_t>(j) * w + i], d);
            }
        }
    m_collisions->setMud(lx, lz, w, h, CELL, depth);
}

void RoRWorld::SetMudDepth(float x0, float z0, int nx, int nz, float cell, const std::vector<float>& depth, float water)
{
    if (!m_collisions)
        return;
    WakeParkedActors();
    m_collisions->setMud(x0, z0, nx, nz, cell, depth);
    m_collisions->setMudWater(water);
}

float RoRWorld::GetGroundHeightAt(float x, float z) const
{
    return m_use_custom_terrain ? m_custom_terrain.getHeightAt(x, z) : m_terrain.getHeightAt(x, z);
}

bool RoRWorld::Initialize(
    const std::string& groundModelsCfgText,
    const std::string& torqueModelsCfgText,
    const std::string& inertiaModelsCfgText)
{
    if (const char* fi = std::getenv("RIXOF_FULL_INTER"))
        m_full_inter_checks = (fi[0] == '1');
    m_ground_models_text = groundModelsCfgText;
    m_torque_models_text = torqueModelsCfgText;
    m_inertia_models_text = inertiaModelsCfgText;
    return LoadProvingGround();
}

bool RoRWorld::LoadProvingGround()
{
    m_use_custom_terrain = false;
    m_gravity = DEFAULT_GRAVITY;
    m_has_water = false;
    m_water_line = 0.0f;
    m_water_time = 0.0f;
    m_terrain_start_pos = Vector3(ProvingGroundTerrain::SPAWN_X, 0.55f, ProvingGroundTerrain::SPAWN_Z);
    RebuildCollisions(Vector3(ProvingGroundTerrain::WORLD_SIZE, 256.0f, ProvingGroundTerrain::WORLD_SIZE));
    SetupObstacles();
    m_accumulator = 0.0f;
    return true;
}

bool RoRWorld::LoadCustomTerrain(
    float worldSizeX,
    float worldSizeY,
    float worldSizeZ,
    const Vector3& startPos,
    float gravity,
    int hmWidth,
    int hmHeight,
    const std::vector<float>& hmHeights)
{
    m_use_custom_terrain = true;
    m_gravity = (gravity < -0.1f) ? gravity : DEFAULT_GRAVITY;
    m_has_water = false;
    m_water_line = 0.0f;
    m_water_time = 0.0f;
    m_custom_terrain.Configure(worldSizeX, worldSizeY, worldSizeZ, hmWidth, hmHeight, hmHeights, "asphalt");
    m_terrain_start_pos = startPos;
    RebuildCollisions(Vector3(worldSizeX, std::max(256.0f, worldSizeY + 64.0f), worldSizeZ));
    m_accumulator = 0.0f;
    return true;
}

bool RoRWorld::LoadCustomTerrainR16(
    float worldSizeX,
    float worldSizeY,
    float worldSizeZ,
    const Vector3& startPos,
    float gravity,
    int hmWidth,
    int hmHeight,
    const uint16_t* raw16,
    size_t sampleCount)
{
    std::vector<float> hvec;
    const size_t expected = (hmWidth > 0 && hmHeight > 0) ? static_cast<size_t>(hmWidth) * static_cast<size_t>(hmHeight) : 0;
    if (raw16 && expected > 0 && sampleCount >= expected)
    {
        hvec.resize(expected);
        constexpr float inv65535 = 1.0f / 65535.0f;
        for (size_t i = 0; i < expected; ++i)
            hvec[i] = static_cast<float>(raw16[i]) * inv65535;
    }
    return LoadCustomTerrain(worldSizeX, worldSizeY, worldSizeZ, startPos, gravity, hmWidth, hmHeight, hvec);
}

void RoRWorld::SetTerrainGroundMap(
    int mapW,
    int mapH,
    const std::vector<uint8_t>& data,
    const std::vector<std::string>& palette)
{
    WakeParkedActors();
    m_custom_terrain.SetGroundModelMap(mapW, mapH, data, palette);
}

void RoRWorld::SetWaterLevel(bool enabled, float waterLine)
{
    WakeParkedActors();
    m_has_water = enabled;
    m_water_line = waterLine;
}

namespace {

static bool ParseTerrainCollisionRorMesh(const uint8_t* data, size_t size, RawMeshData& outMesh)
{
    outMesh = RawMeshData{};
    if (!data || size < 16 || std::memcmp(data, "RORM", 4) != 0) return false;
    uint32_t version = 0;
    std::memcpy(&version, data + 4, 4);
    if (version == 1)
        return ParseRorMeshBinary(data, size, outMesh);

    size_t off = 8;
    if (version == 2)
    {
        uint32_t matLen = 0, vcount = 0, icount = 0;
        if (off + 4 > size) return false;
        std::memcpy(&matLen, data + off, 4); off += 4;
        if (off + matLen + 8 > size) return false;
        outMesh.materialName.assign(reinterpret_cast<const char*>(data + off), matLen);
        off += matLen;
        std::memcpy(&vcount, data + off, 4); off += 4;
        std::memcpy(&icount, data + off, 4); off += 4;
        const size_t vbytes = static_cast<size_t>(vcount) * 10 * sizeof(float);
        const size_t ibytes = static_cast<size_t>(icount) * sizeof(uint32_t);
        if (off + vbytes + ibytes > size) return false;
        outMesh.positions.resize(vcount);
        outMesh.normals.resize(vcount);
        outMesh.uvs.resize(vcount);
        for (uint32_t i = 0; i < vcount; ++i)
        {
            float f[10];
            std::memcpy(f, data + off, 10 * sizeof(float));
            off += 10 * sizeof(float);
            outMesh.positions[i] = Vector3(f[0], f[1], f[2]);
            outMesh.normals[i] = Vector3(f[3], f[4], f[5]);
            outMesh.uvs[i] = Vector2(f[6], f[7]);
        }
        outMesh.indices.resize(icount);
        if (icount > 0) std::memcpy(outMesh.indices.data(), data + off, ibytes);
        return outMesh.IsValid();
    }
    if (version == 3)
    {
        uint32_t numSubs = 0;
        if (off + 4 > size) return false;
        std::memcpy(&numSubs, data + off, 4); off += 4;
        for (uint32_t si = 0; si < numSubs; ++si)
        {
            uint32_t matLen = 0, vcount = 0, icount = 0;
            if (off + 4 > size) return false;
            std::memcpy(&matLen, data + off, 4); off += 4;
            if (off + matLen + 8 > size) return false;
            off += matLen;
            std::memcpy(&vcount, data + off, 4); off += 4;
            std::memcpy(&icount, data + off, 4); off += 4;
            const size_t vbytes = static_cast<size_t>(vcount) * 8 * sizeof(float);
            const size_t ibytes = static_cast<size_t>(icount) * sizeof(uint32_t);
            if (off + vbytes + ibytes > size) return false;
            const uint32_t baseV = static_cast<uint32_t>(outMesh.positions.size());
            outMesh.positions.reserve(outMesh.positions.size() + vcount);
            outMesh.normals.reserve(outMesh.normals.size() + vcount);
            outMesh.uvs.reserve(outMesh.uvs.size() + vcount);
            for (uint32_t i = 0; i < vcount; ++i)
            {
                float f[8];
                std::memcpy(f, data + off, 8 * sizeof(float));
                off += 8 * sizeof(float);
                outMesh.positions.emplace_back(f[0], f[1], f[2]);
                outMesh.normals.emplace_back(f[3], f[4], f[5]);
                outMesh.uvs.emplace_back(f[6], f[7]);
            }
            outMesh.indices.reserve(outMesh.indices.size() + icount);
            for (uint32_t i = 0; i < icount; ++i)
            {
                uint32_t ix = 0;
                std::memcpy(&ix, data + off, 4);
                off += 4;
                outMesh.indices.push_back(baseV + ix);
            }
        }
        return outMesh.IsValid();
    }
    return false;
}

} // namespace

int RoRWorld::AddTerrainCollisionMesh(
    const uint8_t* rormeshData,
    size_t rormeshSize,
    const Vector3& pos,
    const Vector3& rotDeg,
    const Vector3& scale,
    bool modeStandard,
    const std::string& groundModelName)
{
    if (!m_collisions || !rormeshData || rormeshSize == 0) return 0;
    RawMeshData rm;
    if (!ParseTerrainCollisionRorMesh(rormeshData, rormeshSize, rm)) return 0;

    // Exact upstream TerrainObjectManager::LoadTerrainObject orientation:
    // rotation = Rx(rot.x) * Ry(rot.y) * Rz(rot.z), followed by pitch(-90 deg) unless mode_standard!
    Quaternion q = Quaternion(Degree(rotDeg.x), Vector3::UNIT_X)
                 * Quaternion(Degree(rotDeg.y), Vector3::UNIT_Y)
                 * Quaternion(Degree(rotDeg.z), Vector3::UNIT_Z);
    if (!modeStandard)
        q = q * Quaternion(Degree(-90.0f), Vector3::UNIT_X);

    ground_model_t* gm = groundModelName.empty() ? nullptr : m_collisions->getGroundModelByString(groundModelName);
    return m_collisions->addCollisionMeshFromRaw(rm.positions, rm.indices, pos, q, scale, gm);
}

int RoRWorld::AddTerrainCollisionBox(
    const Vector3& pos,
    const Vector3& rotDeg,
    const Vector3& lo,
    const Vector3& hi,
    const Vector3& boxRotDeg,
    bool isRotating,
    bool isVirtual,
    const Vector3& scale,
    const std::string& groundModelName)
{
    if (!m_collisions) return -1;
    // Exact upstream TerrainObjectManager::ProcessODefCollisionBoxes:
    // collision boxes use raw TOBJ rotation (NO -90 deg pitch!) + optional boxrot + scale + ground_model!
    ground_model_t* gm = groundModelName.empty() ? nullptr : m_collisions->getGroundModelByString(groundModelName);
    return m_collisions->addCollisionBox(isRotating, isVirtual, pos, rotDeg, lo, hi, boxRotDeg, scale, gm);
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

std::unique_ptr<Actor> RoRWorld::CreateGroundedActor(
    const std::string& truckText,
    const std::string& filename,
    float worldX,
    float worldZ,
    float yOffset,
    Vector3& outSpawnPos)
{
    auto actor = std::make_unique<Actor>();
    actor->ar_instance_id = m_next_actor_id++;
    const float maxCheckY = std::max(m_terrain_start_pos.y, 1.0f) + yOffset + 4.0f;
    float groundY = m_collisions ? m_collisions->getSurfaceHeightAt(worldX, worldZ, maxCheckY)
                                 : (m_use_custom_terrain ? m_custom_terrain.getHeightAt(worldX, worldZ) : m_terrain.getHeightAt(worldX, worldZ));
    Vector3 spawnPos(worldX, groundY + 0.55f + yOffset, worldZ);

    const std::string sectionConfig = m_pending_section_config;
    m_pending_section_config.clear();
    if (!actor->LoadFromTruckText(truckText, filename, spawnPos, Quaternion::IDENTITY, m_torque_models_text, m_inertia_models_text, sectionConfig))
        return nullptr;

    // Bind actor's submesh ground model from terrain Collisions (matches upstream ActorSpawner.cpp:390 & submesh_groundmodel)
    if (m_collisions)
    {
        ground_model_t* smGm = nullptr;
        if (!actor->ar_submesh_ground_model_name.empty())
            smGm = m_collisions->getGroundModelByString(actor->ar_submesh_ground_model_name);
        if (!smGm)
            smGm = m_collisions->defaultgm;
        if (smGm)
            actor->ar_submesh_ground_model = *smGm;
    }

    // Auto-place lowest node cleanly 8cm above terrain/floor surface so every vehicle settles gently
    if (actor->ar_num_nodes > 0)
    {
        // Upstream Actor::getMinHeight(skip_virtual_nodes=true): no-ground-contact ('c') and cinecam nodes may sit
        // below the wheels by design (tow truck booms, chains) and must not lift the spawn.
        const float minY = actor->GetMinGroundContactHeight();
        float desiredBottomY = groundY + 0.08f + yOffset;
        spawnPos.y += (desiredBottomY - minY);
        actor->ResetPosition(spawnPos, Quaternion::IDENTITY);
    }
    actor->ar_physics_paused = m_world_paused;
    actor->ar_ambient_temp_c = m_weather.ambient_temp_c;
    actor->ar_weather_rain = Math::Clamp(m_weather.rain, 0.f, 1.f);
    actor->ar_weather_wet = Math::Clamp(m_weather.wet, 0.f, 1.f);
    actor->ar_weather_snow = Math::Clamp(m_weather.snow, 0.f, 1.f);
    actor->ar_winter_mode = m_winter;
    actor->ResetBrakeThermals();
    actor->ResetTyreThermals();
    actor->ResetBrakeHydraulics();
    actor->ResetClutchThermals();
    actor->ResetBattery();
    if (actor->ar_engine)
        actor->ar_engine->setThermalState(actor->ar_engine_temp_c, actor->ar_ambient_temp_c);
    outSpawnPos = spawnPos;
    return actor;
}

bool RoRWorld::LoadVehicleFromText(const std::string& truckText, const std::string& filename, const Vector3& spawnOffset)
{
    Vector3 spawnPos;
    auto actor = CreateGroundedActor(
        truckText, filename,
        m_terrain_start_pos.x + spawnOffset.x,
        m_terrain_start_pos.z + spawnOffset.z,
        spawnOffset.y,
        spawnPos);
    if (!actor) return false;

    m_actors.clear();
    m_actor_spawn_positions.clear();
    m_actor_spawn_rotations.clear();
    m_coupler_locks.clear();
    m_hook_locks.clear();
    m_tethers.clear();
    m_dummies.clear();
    m_loose_plates.clear();
    m_dummy_accumulator = 0.0;
    ClearNodeGrab();
    m_actors.push_back(std::move(actor));
    m_actor_spawn_positions.push_back(spawnPos);
    m_actor_spawn_rotations.push_back(Quaternion::IDENTITY);
    m_active_actor_idx = 0;
    m_accumulator = 0.0f;
    return true;
}

int RoRWorld::SpawnAdditionalVehicleFromText(const std::string& truckText, const std::string& filename)
{
    if (static_cast<int>(m_actors.size()) >= MAX_WORLD_ACTORS)
        return -1;

    float sx = m_terrain_start_pos.x;
    float sz = m_terrain_start_pos.z;
    if (auto* cur = GetActor())
    {
        // Park the previous active car cleanly while switching to the newly spawned car
        cur->SetThrottle(0.0f);
        cur->SetSteering(0.0f);
        Vector3 p = cur->GetPosition();
        Vector3 fwd = cur->GetDirection();
        Vector3 right = fwd.crossProduct(Vector3::UNIT_Y);
        if (right.squaredLength() < 0.01f) right = Vector3::UNIT_Z;
        else right.normalise();

        // Pick a non-overlapping side offset near the active vehicle (4.4m clears AABBs cleanly)
        float offsetMag = 4.4f;
        for (int attempt = 0; attempt < 6; ++attempt)
        {
            float sign = (attempt % 2 == 0) ? 1.0f : -1.0f;
            float ring = 1.0f + static_cast<float>(attempt / 2);
            float candX = p.x + right.x * sign * offsetMag * ring;
            float candZ = p.z + right.z * sign * offsetMag * ring;
            bool overlaps = false;
            for (const auto& other : m_actors)
            {
                Vector3 op = other->GetPosition();
                float dx = candX - op.x;
                float dz = candZ - op.z;
                if (dx * dx + dz * dz < 11.0f) { overlaps = true; break; }
            }
            if (!overlaps) { sx = candX; sz = candZ; break; }
        }
    }

    Vector3 spawnPos;
    auto actor = CreateGroundedActor(truckText, filename, sx, sz, 0.0f, spawnPos);
    if (!actor) return -1;

    m_actors.push_back(std::move(actor));
    m_actor_spawn_positions.push_back(spawnPos);
    m_actor_spawn_rotations.push_back(Quaternion::IDENTITY);
    m_active_actor_idx = static_cast<int>(m_actors.size()) - 1;
    return m_active_actor_idx;
}

int RoRWorld::SpawnAdditionalVehicleAt(const std::string& truckText, const std::string& filename, const Vector3& worldPos, float yawRad)
{
    if (static_cast<int>(m_actors.size()) >= MAX_WORLD_ACTORS)
        return -1;

    if (auto* cur = GetActor())
    {
        cur->SetThrottle(0.0f);
        cur->SetSteering(0.0f);
    }

    Vector3 dummyPos;
    auto actor = CreateGroundedActor(truckText, filename, worldPos.x, worldPos.z, 0.0f, dummyPos);
    if (!actor) return -1;

    const float surfY = GetSurfaceHeightAt(worldPos.x, worldPos.z, worldPos.y + 4.0f);
    const Vector3 targetGround(worldPos.x, std::max(worldPos.y, surfY), worldPos.z);
    const Quaternion q(Radian(yawRad), Vector3::UNIT_Y);
    const Vector3 sp = actor->ComputeSpawnPosForTarget(targetGround, q);
    actor->ResetPosition(sp, q);

    m_actors.push_back(std::move(actor));
    m_actor_spawn_positions.push_back(sp);
    m_actor_spawn_rotations.push_back(q);
    m_active_actor_idx = static_cast<int>(m_actors.size()) - 1;
    return m_active_actor_idx;
}

int RoRWorld::SpawnRemoteVehicleAt(const std::string& truckText, const std::string& filename, const Vector3& worldPos, float yawRad)
{
    if (static_cast<int>(m_actors.size()) >= MAX_WORLD_ACTORS)
        return -1;

    Vector3 dummyPos;
    auto actor = CreateGroundedActor(truckText, filename, worldPos.x, worldPos.z, 0.0f, dummyPos);
    if (!actor) return -1;

    const float surfY = GetSurfaceHeightAt(worldPos.x, worldPos.z, worldPos.y + 4.0f);
    const Vector3 targetGround(worldPos.x, std::max(worldPos.y, surfY), worldPos.z);
    const Quaternion q(Radian(yawRad), Vector3::UNIT_Y);
    const Vector3 sp = actor->ComputeSpawnPosForTarget(targetGround, q);
    actor->ResetPosition(sp, q);
    actor->SetNetworked(true);

    m_actors.push_back(std::move(actor));
    m_actor_spawn_positions.push_back(sp);
    m_actor_spawn_rotations.push_back(q);
    return static_cast<int>(m_actors.size()) - 1;
}

bool RoRWorld::ReplaceActiveVehicleFromText(const std::string& truckText, const std::string& filename)
{
    if (m_actors.empty())
        return LoadVehicleFromText(truckText, filename, Vector3::ZERO);

    Vector3 prevPos = m_actors[m_active_actor_idx]->GetPosition();
    Vector3 spawnPos;
    auto actor = CreateGroundedActor(truckText, filename, prevPos.x, prevPos.z, 0.0f, spawnPos);
    if (!actor) return false;

    ClearCouplerLocksForActor(m_active_actor_idx, false);
    ClearHookLocksForActor(m_active_actor_idx, false);
    ClearTethersForActor(m_active_actor_idx, false);
    ClearDummiesForActor(m_active_actor_idx, false);
    if (m_node_grab.active && m_node_grab.actorIdx == m_active_actor_idx) ClearNodeGrab();
    m_actors[m_active_actor_idx] = std::move(actor);
    m_actor_spawn_positions[m_active_actor_idx] = spawnPos;
    if (m_active_actor_idx < static_cast<int>(m_actor_spawn_rotations.size()))
        m_actor_spawn_rotations[m_active_actor_idx] = Quaternion::IDENTITY;
    return true;
}

bool RoRWorld::ReplaceVehicleAtFromText(int actorIdx, const std::string& truckText, const std::string& filename)
{
    if (actorIdx < 0 || actorIdx >= static_cast<int>(m_actors.size())) return false;
    const bool wasNetworked = m_actors[actorIdx]->IsNetworked();
    const Vector3 prevPos = m_actors[actorIdx]->GetPosition();
    Vector3 spawnPos;
    auto actor = CreateGroundedActor(truckText, filename, prevPos.x, prevPos.z, 0.0f, spawnPos);
    if (!actor) return false;
    if (wasNetworked) actor->SetNetworked(true);

    ClearCouplerLocksForActor(actorIdx, false);
    ClearHookLocksForActor(actorIdx, false);
    ClearTethersForActor(actorIdx, false);
    ClearDummiesForActor(actorIdx, false);
    if (m_node_grab.active && m_node_grab.actorIdx == actorIdx) ClearNodeGrab();
    m_actors[actorIdx] = std::move(actor);
    m_actor_spawn_positions[actorIdx] = spawnPos;
    if (actorIdx < static_cast<int>(m_actor_spawn_rotations.size()))
        m_actor_spawn_rotations[actorIdx] = Quaternion::IDENTITY;
    return true;
}

bool RoRWorld::RemoveVehicleAt(int actorIdx)
{
    if (m_actors.size() <= 1 || actorIdx < 0 || actorIdx >= static_cast<int>(m_actors.size()))
        return false;
    ClearCouplerLocksForActor(actorIdx, true);
    ClearHookLocksForActor(actorIdx, true);
    ClearTethersForActor(actorIdx, true);
    ClearDummiesForActor(actorIdx, true);
    if (m_node_grab.active)
    {
        if (m_node_grab.actorIdx == actorIdx) ClearNodeGrab();
        else if (m_node_grab.actorIdx > actorIdx) m_node_grab.actorIdx--;
    }
    m_actors.erase(m_actors.begin() + actorIdx);
    m_actor_spawn_positions.erase(m_actor_spawn_positions.begin() + actorIdx);
    if (actorIdx < static_cast<int>(m_actor_spawn_rotations.size()))
        m_actor_spawn_rotations.erase(m_actor_spawn_rotations.begin() + actorIdx);
    if (m_active_actor_idx == actorIdx)
    {
        m_active_actor_idx = 0;
        for (int i = 0; i < static_cast<int>(m_actors.size()); ++i)
        {
            if (!m_actors[i]->IsNetworked() && !m_actors[i]->m_traffic) { m_active_actor_idx = i; break; }
        }
    }
    else if (m_active_actor_idx > actorIdx)
    {
        m_active_actor_idx--;
    }
    if (m_active_actor_idx >= static_cast<int>(m_actors.size()))
        m_active_actor_idx = static_cast<int>(m_actors.size()) - 1;
    return true;
}

bool RoRWorld::SetActorNetworked(int actorIdx, bool networked)
{
    Actor* a = GetActorAt(actorIdx);
    if (!a) return false;
    a->SetNetworked(networked);
    return true;
}

std::vector<uint8_t> RoRWorld::PackActorNetworkState(int actorIdx, uint32_t timestampMs) const
{
    const Actor* a = GetActorAt(actorIdx);
    if (!a) return {};
    return a->PackNetworkState(timestampMs);
}

bool RoRWorld::PushActorNetworkState(int actorIdx, const uint8_t* data, size_t size, double localNowMs)
{
    Actor* a = GetActorAt(actorIdx);
    if (!a) return false;
    return a->PushNetworkState(data, size, localNowMs);
}

void RoRWorld::UpdateNetworkActors(double localNowMs)
{
    for (auto& a : m_actors)
    {
        if (a && a->IsNetworked() && !a->m_traffic)
            a->UpdateNetworkInterpolation(localNowMs);
    }
}

std::vector<RoRWorld::PendingNetImpact> RoRWorld::PopPendingNetImpacts()
{
    std::lock_guard<std::mutex> lk(m_net_impact_mutex);
    std::vector<PendingNetImpact> out;
    out.swap(m_pending_net_impacts);
    return out;
}

bool RoRWorld::ApplyRemoteImpact(int actorIdx, const Vector3& worldPos, const Vector3& impulse, float impactSpeed, float attackerMass)
{
    Actor* a = GetActorAt(actorIdx);
    if (!a) return false;
    a->WakeParked();
    return a->ApplyRemoteImpactImpulse(worldPos, impulse, impactSpeed, attackerMass);
}

bool RoRWorld::RemoveActiveVehicle()
{
    if (m_actors.size() <= 1) return false;
    ClearCouplerLocksForActor(m_active_actor_idx, true);
    ClearHookLocksForActor(m_active_actor_idx, true);
    ClearTethersForActor(m_active_actor_idx, true);
    ClearDummiesForActor(m_active_actor_idx, true);
    if (m_node_grab.active)
    {
        if (m_node_grab.actorIdx == m_active_actor_idx) ClearNodeGrab();
        else if (m_node_grab.actorIdx > m_active_actor_idx) m_node_grab.actorIdx--;
    }
    m_actors.erase(m_actors.begin() + m_active_actor_idx);
    m_actor_spawn_positions.erase(m_actor_spawn_positions.begin() + m_active_actor_idx);
    if (m_active_actor_idx < static_cast<int>(m_actor_spawn_rotations.size()))
        m_actor_spawn_rotations.erase(m_actor_spawn_rotations.begin() + m_active_actor_idx);
    if (m_active_actor_idx >= static_cast<int>(m_actors.size()))
        m_active_actor_idx = static_cast<int>(m_actors.size()) - 1;
    return true;
}

bool RoRWorld::SetActiveActor(int idx)
{
    if (idx < 0 || idx >= static_cast<int>(m_actors.size())) return false;
    if (idx != m_active_actor_idx && GetActor())
    {
        GetActor()->SetThrottle(0.0f);
        GetActor()->SetSteering(0.0f);
        GetActor()->SetBrake(0.0f);
    }
    m_active_actor_idx = idx;
    m_actors[idx]->WakeParked();
    return true;
}

int RoRWorld::SwitchNextActor()
{
    if (m_actors.empty()) return -1;
    const int n = static_cast<int>(m_actors.size());
    for (int step = 1; step <= n; ++step)
    {
        int nextIdx = (m_active_actor_idx + step) % n;
        if (!m_actors[nextIdx]->IsNetworked() && !m_actors[nextIdx]->m_traffic)
        {
            SetActiveActor(nextIdx);
            return m_active_actor_idx;
        }
    }
    return m_active_actor_idx;
}

Actor* RoRWorld::GetActorAt(int idx)
{
    if (idx < 0 || idx >= static_cast<int>(m_actors.size())) return nullptr;
    return m_actors[idx].get();
}

const Actor* RoRWorld::GetActorAt(int idx) const
{
    if (idx < 0 || idx >= static_cast<int>(m_actors.size())) return nullptr;
    return m_actors[idx].get();
}

void RoRWorld::SetPaused(bool paused)
{
    m_world_paused = paused;
    for (auto& a : m_actors)
        if (a) a->ar_physics_paused = paused;
}

void RoRWorld::LoadFlexBodyMeshes(const std::unordered_map<std::string, std::vector<uint8_t>>& meshBuffers)
{
    LoadFlexBodyMeshesFor(m_active_actor_idx, meshBuffers);
}

void RoRWorld::StopAtVehicles(std::vector<Throw>& thrown) const
{
    if (thrown.empty()) return;
    for (const auto& a : m_actors)
    {
        BodyDirt::Pose now;
        if (!a || !a->ar_shell || !BodyDirt::PoseOf(*a, now)) continue;
        for (Throw& t : thrown)
            if (now.center.squaredDistance(t.from) < 400.f)
                t.life = a->ar_shell->Flight(now, t.from, t.speed, t.late, t.life, t.drag, t.fall);
    }
}

void RoRWorld::LoadFlexBodyMeshesFor(int actorIdx, const std::unordered_map<std::string, std::vector<uint8_t>>& meshBuffers)
{
    auto* a = GetActorAt(actorIdx);
    if (!a) return;
    // Flexbody locators must bind to the undamaged rig, even on a saved wreck.
    if (!a->m_restored_pose || int(a->ar_initial_node_positions.size()) != a->ar_num_nodes)
        return a->LoadFlexBodyMeshes(meshBuffers);
    std::vector<Vector3> pose(a->ar_num_nodes);
    for (int i = 0; i < a->ar_num_nodes; ++i) {
        pose[i] = a->ar_nodes[i].AbsPosition;
        a->ar_nodes[i].AbsPosition = a->ar_initial_node_positions[i] + a->ar_origin;
    }
    a->LoadFlexBodyMeshes(meshBuffers);
    for (int i = 0; i < a->ar_num_nodes; ++i)
        a->ar_nodes[i].AbsPosition = pose[i];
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
    if (auto* a = GetActor())
    {
        ClearCouplerLocksForActor(m_active_actor_idx, false);
        ClearHookLocksForActor(m_active_actor_idx, false);
        ClearTethersForActor(m_active_actor_idx, false);
        if (m_node_grab.active && m_node_grab.actorIdx == m_active_actor_idx) ClearNodeGrab();
        const Vector3& sp = m_actor_spawn_positions[m_active_actor_idx];
        const Quaternion sr = (m_active_actor_idx < static_cast<int>(m_actor_spawn_rotations.size()))
                                  ? m_actor_spawn_rotations[m_active_actor_idx]
                                  : Quaternion::IDENTITY;
        a->ResetPosition(sp, sr);
        ResetDummiesForActor(m_active_actor_idx);
        m_accumulator = 0.0f;
    }
}

float RoRWorld::GetSurfaceHeightAt(float x, float z, float maxCheckY) const
{
    if (m_collisions)
        return m_collisions->getSurfaceHeightAt(x, z, maxCheckY);
    return GetTerrainHeightAt(x, z);
}

float RoRWorld::GetTerrainHeightAt(float x, float z) const
{
    return m_use_custom_terrain ? m_custom_terrain.getHeightAt(x, z) : m_terrain.getHeightAt(x, z);
}

bool RoRWorld::SetActiveVehicleSpawnPoint(const Vector3& worldPos, float yawRad)
{
    auto* a = GetActor();
    if (!a || m_active_actor_idx < 0 || m_active_actor_idx >= static_cast<int>(m_actor_spawn_positions.size()))
        return false;
    const float surfY = GetSurfaceHeightAt(worldPos.x, worldPos.z, worldPos.y + 1.5f);
    const Vector3 targetGround(worldPos.x, std::max(worldPos.y, surfY), worldPos.z);
    const Quaternion q(Radian(yawRad), Vector3::UNIT_Y);
    const Vector3 sp = a->ComputeSpawnPosForTarget(targetGround, q);
    m_actor_spawn_positions[m_active_actor_idx] = sp;
    if (m_active_actor_idx >= static_cast<int>(m_actor_spawn_rotations.size()))
        m_actor_spawn_rotations.resize(m_actors.size(), Quaternion::IDENTITY);
    m_actor_spawn_rotations[m_active_actor_idx] = q;
    a->m_spawn_position = sp;
    a->m_spawn_rotation = q;
    return true;
}

bool RoRWorld::TeleportActiveVehicle(const Vector3& worldPos, float yawRad, bool resetDamage)
{
    auto* a = GetActor();
    if (!a) return false;
    ClearCouplerLocksForActor(m_active_actor_idx, false);
    ClearHookLocksForActor(m_active_actor_idx, false);
    ClearTethersForActor(m_active_actor_idx, false);
    if (m_node_grab.active && m_node_grab.actorIdx == m_active_actor_idx) ClearNodeGrab();
    const float surfY = GetSurfaceHeightAt(worldPos.x, worldPos.z, worldPos.y + 1.5f);
    const Vector3 targetGround(worldPos.x, std::max(worldPos.y, surfY), worldPos.z);
    a->TeleportTo(targetGround, yawRad, resetDamage);
    ResetDummiesForActor(m_active_actor_idx);
    m_accumulator = 0.0f;
    return true;
}

bool RoRWorld::MoveActiveVehicleInPlace(const Vector3& deltaPos, float deltaYawRad, bool levelUpright)
{
    auto* a = GetActor();
    if (!a) return false;
    ClearCouplerLocksForActor(m_active_actor_idx, false);
    ClearHookLocksForActor(m_active_actor_idx, false);
    a->TranslateAndRotateInPlace(deltaPos, deltaYawRad, levelUpright);
    return true;
}

void RoRWorld::DisassembleActiveVehicle()
{
    if (auto* a = GetActor())
    {
        ClearCouplerLocksForActor(m_active_actor_idx, false);
        ClearHookLocksForActor(m_active_actor_idx, false);
        a->Disassemble();
    }
}

void RoRWorld::ExplodeActiveVehicle()
{
    auto* active = GetActor();
    if (!active) return;
    ClearCouplerLocksForActor(m_active_actor_idx, false);
    ClearHookLocksForActor(m_active_actor_idx, false);
    active->CalculateAveragePosition();
    const Vector3 blastOrigin = active->GetPosition() - Vector3(0.0f, 0.35f, 0.0f);
    active->Explode();

    // Propagate radial blast shockwave to all other nearby vehicles (like BeamNG / RoR)
    for (size_t i = 0; i < m_actors.size(); ++i)
    {
        if (static_cast<int>(i) == m_active_actor_idx || !m_actors[i]) continue;
        m_actors[i]->ApplyExternalBlastImpulse(blastOrigin, 18.0f, 28.0f);
    }
}

void RoRWorld::ClearCouplerLocksForActor(int actorIdx, bool reindexAfterRemove)
{
    std::vector<int> releasedTrailers;
    auto it = m_coupler_locks.begin();
    while (it != m_coupler_locks.end())
    {
        if (it->actorA == actorIdx || it->actorB == actorIdx)
        {
            if (it->locked)
            {
                if (it->actorA >= 0 && it->actorA != actorIdx) releasedTrailers.push_back(it->actorA);
                if (it->actorB >= 0 && it->actorB != actorIdx) releasedTrailers.push_back(it->actorB);
            }
            it = m_coupler_locks.erase(it);
        }
        else
        {
            if (reindexAfterRemove)
            {
                if (it->actorA > actorIdx) it->actorA--;
                if (it->actorB > actorIdx) it->actorB--;
            }
            ++it;
        }
    }
    for (int tid : releasedTrailers)
    {
        int adj = (reindexAfterRemove && tid > actorIdx) ? (tid - 1) : tid;
        if (auto* tr = GetActorAt(adj); tr && !tr->HasEngine() && !IsActorCoupled(adj))
        {
            tr->SetParkingBrake(true);
            tr->SetLandingLegsExtended(true);
            tr->ar_trailer_has_power = false;
            tr->ar_trailer_reverse_light = false;
            tr->ar_blinker_mode = 0;
            tr->ar_blinker_phase = false;
            tr->ar_headlights_on = false;
            tr->ar_brake = 0.0f;
        }
    }
}

bool RoRWorld::IsActorCoupled(int actorIdx) const
{
    for (const auto& lk : m_coupler_locks)
    {
        if (lk.locked && (lk.actorA == actorIdx || lk.actorB == actorIdx))
            return true;
    }
    return false;
}

bool RoRWorld::FindNearestCompatibleCoupler(int actorIdx, int couplerIdx, int& outActor, int& outCoupler, float& outDist) const
{
    outActor = -1;
    outCoupler = -1;
    outDist = 1e9f;
    const auto* a = GetActorAt(actorIdx);
    if (!a || couplerIdx < 0 || couplerIdx >= static_cast<int>(a->ar_couplers.size()))
        return false;

    const auto& cA = a->ar_couplers[static_cast<size_t>(couplerIdx)];
    const Vector3 pA = a->GetCouplerWorldPos(couplerIdx);

    auto isCouplerBusy = [&](int ai, int ci) -> bool {
        for (const auto& lk : m_coupler_locks)
        {
            if (!lk.locked) continue;
            if ((lk.actorA == ai && lk.couplerA == ci) || (lk.actorB == ai && lk.couplerB == ci))
                return true;
        }
        return false;
    };

    const int nActors = static_cast<int>(m_actors.size());
    for (int oi = 0; oi < nActors; ++oi)
    {
        if (oi == actorIdx || !m_actors[oi]) continue;
        const auto& b = *m_actors[oi];
        for (int ci = 0; ci < static_cast<int>(b.ar_couplers.size()); ++ci)
        {
            const auto& cB = b.ar_couplers[static_cast<size_t>(ci)];
            if (!((cA.isHook && cB.isPin) || (cA.isPin && cB.isHook)))
                continue;
            if (isCouplerBusy(oi, ci))
                continue;
            const Vector3 pB = b.GetCouplerWorldPos(ci);
            const float d = pA.distance(pB);
            if (d < outDist)
            {
                outDist = d;
                outActor = oi;
                outCoupler = ci;
            }
        }
    }
    return (outActor >= 0);
}

bool RoRWorld::ToggleCoupler(int actorIdx, int couplerIdx)
{
    auto* a = GetActorAt(actorIdx);
    if (!a || couplerIdx < 0 || couplerIdx >= static_cast<int>(a->ar_couplers.size()))
        return false;

    // 1. If already locked or armed, unlock/disarm it cleanly!
    for (auto it = m_coupler_locks.begin(); it != m_coupler_locks.end(); ++it)
    {
        if ((it->actorA == actorIdx && it->couplerA == couplerIdx) ||
            (it->locked && it->actorB == actorIdx && it->couplerB == couplerIdx))
        {
            const int otherA = it->actorA;
            const int otherB = it->actorB;
            const bool wasLocked = it->locked;
            m_coupler_locks.erase(it);
            if (wasLocked)
            {
                for (int idx : {otherA, otherB})
                {
                    if (auto* tr = GetActorAt(idx); tr && !tr->HasEngine() && !IsActorCoupled(idx))
                    {
                        tr->SetParkingBrake(true);
                        tr->SetLandingLegsExtended(true);
                        tr->ar_trailer_has_power = false;
                        tr->ar_trailer_reverse_light = false;
                        tr->ar_blinker_mode = 0;
                        tr->ar_blinker_phase = false;
                        tr->ar_headlights_on = false;
                        tr->ar_brake = 0.0f;
                    }
                }
            }
            return true;
        }
    }

    // 2. Try to lock immediately onto nearest compatible coupler in range
    int bestActor = -1, bestCoupler = -1;
    float bestDist = 1e9f;
    const float maxRange = a->ar_couplers[static_cast<size_t>(couplerIdx)].lockRange;
    if (FindNearestCompatibleCoupler(actorIdx, couplerIdx, bestActor, bestCoupler, bestDist) && bestDist <= maxRange)
    {
        // Clear any stale armed state on the target coupler
        for (auto it = m_coupler_locks.begin(); it != m_coupler_locks.end(); )
        {
            if (it->armed && ((it->actorA == bestActor && it->couplerA == bestCoupler) ||
                              (it->actorA == actorIdx && it->couplerA == couplerIdx)))
                it = m_coupler_locks.erase(it);
            else
                ++it;
        }
        CouplerLock lk;
        lk.actorA = actorIdx;
        lk.couplerA = couplerIdx;
        lk.actorB = bestActor;
        lk.couplerB = bestCoupler;
        lk.locked = true;
        lk.armed = false;
        lk.restDist = bestDist;
        m_coupler_locks.push_back(lk);

        if (!a->HasEngine()) { a->SetParkingBrake(false); a->SetLandingLegsExtended(false); }
        if (auto* b = GetActorAt(bestActor); b && !b->HasEngine()) { b->SetParkingBrake(false); b->SetLandingLegsExtended(false); }
        return true;
    }

    // 3. Otherwise arm/pre-lock so driving into range automatically latches!
    CouplerLock armLk;
    armLk.actorA = actorIdx;
    armLk.couplerA = couplerIdx;
    armLk.actorB = -1;
    armLk.couplerB = -1;
    armLk.locked = false;
    armLk.armed = true;
    armLk.restDist = 0.0f;
    m_coupler_locks.push_back(armLk);
    return true;
}

int RoRWorld::ArmOrLockAllCouplers(int actorIdx)
{
    auto* a = GetActorAt(actorIdx);
    if (!a) return 0;
    int changed = 0;
    for (int ci = 0; ci < static_cast<int>(a->ar_couplers.size()); ++ci)
    {
        bool alreadyLockedOrArmed = false;
        for (const auto& lk : m_coupler_locks)
        {
            if ((lk.actorA == actorIdx && lk.couplerA == ci) ||
                (lk.locked && lk.actorB == actorIdx && lk.couplerB == ci))
            {
                alreadyLockedOrArmed = true;
                break;
            }
        }
        if (!alreadyLockedOrArmed && ToggleCoupler(actorIdx, ci))
            changed++;
    }
    return changed;
}

int RoRWorld::UnlockAllCouplers(int actorIdx)
{
    int removed = 0;
    std::vector<int> touched;
    auto it = m_coupler_locks.begin();
    while (it != m_coupler_locks.end())
    {
        if (it->actorA == actorIdx || (it->locked && it->actorB == actorIdx))
        {
            if (it->locked)
            {
                touched.push_back(it->actorA);
                touched.push_back(it->actorB);
            }
            it = m_coupler_locks.erase(it);
            removed++;
        }
        else
        {
            ++it;
        }
    }
    for (int idx : touched)
    {
        if (auto* tr = GetActorAt(idx); tr && !tr->HasEngine() && !IsActorCoupled(idx))
        {
            tr->SetParkingBrake(true);
            tr->SetLandingLegsExtended(true);
            tr->ar_trailer_has_power = false;
            tr->ar_trailer_reverse_light = false;
            tr->ar_blinker_mode = 0;
            tr->ar_blinker_phase = false;
            tr->ar_headlights_on = false;
            tr->ar_brake = 0.0f;
        }
    }
    return removed;
}

void RoRWorld::UpdateArmedCouplersAndTrailerSync()
{
    const int nActors = static_cast<int>(m_actors.size());
    if (nActors <= 0) return;

    // 1. Check any ARMED (pre-locked) couplers for automatic proximity latching!
    for (size_t li = 0; li < m_coupler_locks.size(); ++li)
    {
        auto& lk = m_coupler_locks[li];
        if (!lk.armed || lk.locked) continue;
        auto* a = GetActorAt(lk.actorA);
        if (!a || lk.couplerA < 0 || lk.couplerA >= static_cast<int>(a->ar_couplers.size())) continue;
        int bestActor = -1, bestCoupler = -1;
        float bestDist = 1e9f;
        const float autoLatchRange = std::min(1.40f, a->ar_couplers[static_cast<size_t>(lk.couplerA)].lockRange);
        if (FindNearestCompatibleCoupler(lk.actorA, lk.couplerA, bestActor, bestCoupler, bestDist) && bestDist <= autoLatchRange)
        {
            lk.actorB = bestActor;
            lk.couplerB = bestCoupler;
            lk.locked = true;
            lk.armed = false;
            lk.restDist = bestDist;
            if (!a->HasEngine()) { a->SetParkingBrake(false); a->SetLandingLegsExtended(false); }
            if (auto* b = GetActorAt(bestActor); b && !b->HasEngine()) { b->SetParkingBrake(false); b->SetLandingLegsExtended(false); }
        }
    }

    // 2. Propagate brakes, parking brake, headlights, blinkers & reverse lights from powered trucks
    //    across the entire coupled chain (supports 3-unit Road Trains: Semi -> Semi-Trailer -> Drawbar Trailer!)
    int grp[MAX_WORLD_ACTORS];
    for (int i = 0; i < nActors; ++i)
    {
        grp[i] = i;
        if (m_actors[i] && !m_actors[i]->HasEngine())
        {
            m_actors[i]->ar_trailer_has_power = false;
            m_actors[i]->ar_trailer_reverse_light = false;
        }
    }
    auto findG = [&](int x) {
        while (grp[x] != x) { grp[x] = grp[grp[x]]; x = grp[x]; }
        return x;
    };
    for (const auto& lk : m_coupler_locks)
    {
        if (lk.locked && lk.actorA >= 0 && lk.actorA < nActors && lk.actorB >= 0 && lk.actorB < nActors)
        {
            int ra = findG(lk.actorA);
            int rb = findG(lk.actorB);
            if (ra != rb) grp[rb] = ra;
        }
    }
    for (int i = 0; i < nActors; ++i)
    {
        if (!m_actors[i] || m_actors[i]->HasEngine()) continue;
        const int myRoot = findG(i);
        Actor* poweredTruck = nullptr;
        for (int j = 0; j < nActors; ++j)
        {
            if (m_actors[j] && m_actors[j]->HasEngine() && findG(j) == myRoot)
            {
                poweredTruck = m_actors[j].get();
                if (j == m_active_actor_idx) break;
            }
        }
        if (poweredTruck)
        {
            auto& tr = *m_actors[i];
            tr.ar_brake = poweredTruck->ar_brake;
            tr.ar_parking_brake = poweredTruck->ar_parking_brake;
            tr.ar_headlights_on = poweredTruck->ar_headlights_on;
            tr.ar_headlight_mode = poweredTruck->ar_headlight_mode;
            tr.ar_fog_lights_on = poweredTruck->ar_fog_lights_on;
            tr.ar_blinker_mode = poweredTruck->ar_blinker_mode;
            tr.ar_blinker_phase = poweredTruck->ar_blinker_phase;
            tr.ar_blinker_timer = poweredTruck->ar_blinker_timer;
            tr.ar_blinker_half_period = poweredTruck->ar_blinker_half_period;
            tr.ar_trailer_has_power = poweredTruck->HasIgnitionContact();
            tr.ar_trailer_reverse_light = (poweredTruck->ar_engine && poweredTruck->ar_engine->getGear() < 0);

            // Auto-retract semi-trailer landing gear smoothly while coupled to a truck so legs never drag on the road!
            for (const auto& cp : tr.ar_command_pairs)
            {
                if (cp.description == "Landing Gear" && cp.shortKey >= 1 && cp.shortKey <= MAX_COMMANDS)
                {
                    if (tr.ComputeCommandPairProgress(cp) > 0.08f)
                    {
                        for (auto& cb : tr.ar_command_key[cp.shortKey].beams)
                        {
                            if (cb.cmb_state)
                                cb.cmb_state->auto_moving_mode = static_cast<int8_t>(cb.cmb_is_contraction ? -2 : 2);
                        }
                    }
                }
            }

            // Upstream RoR `forwardcommands` / `importcommands`: forward active command keys from tractor to trailer
            if (poweredTruck->ar_forward_commands && tr.ar_import_commands)
            {
                for (int k = 1; k <= MAX_COMMANDS; ++k)
                {
                    const float pv = poweredTruck->ar_command_key[k].playerInputValue;
                    if (pv > 0.01f)
                        tr.ar_command_key[k].triggerInputValue = std::max(tr.ar_command_key[k].triggerInputValue, pv);
                }
            }
        }
    }

    // Dashboard lamps that depend on world-owned link state (upstream Actor::isLocked() / isTied()).
    for (int i = 0; i < nActors; ++i)
    {
        if (!m_actors[i]) continue;
        bool locked = false;
        for (const auto& hl : m_hook_locks)
            if (hl.actorA == i && hl.state == 2) { locked = true; break; }
        int tiesMode = 0;
        for (const auto& t : m_tethers)
        {
            if (!t.active || t.broken || t.kind != 1 || t.actorA != i) continue;
            tiesMode = std::max(tiesMode, t.tying ? 1 : 2);
        }
        m_actors[i]->ar_dash_locked = locked;
        m_actors[i]->ar_dash_ties_mode = tiesMode;
    }
}

void RoRWorld::CalcCouplerLocksForActors(const int* actorIds, int count)
{
    if (m_coupler_locks.empty() || count < 2) return;
    auto inComp = [&](int idx) -> bool {
        for (int i = 0; i < count; ++i)
            if (actorIds[i] == idx) return true;
        return false;
    };

    for (auto& lk : m_coupler_locks)
    {
        if (!lk.locked) continue;
        if (!inComp(lk.actorA) || !inComp(lk.actorB) || lk.failed) continue;
        auto* a = GetActorAt(lk.actorA);
        auto* b = GetActorAt(lk.actorB);
        if (!a || !b) continue;

        const Vector3 pA = a->GetCouplerWorldPos(lk.couplerA);
        const Vector3 pB = b->GetCouplerWorldPos(lk.couplerB);
        const Vector3 vA = a->GetCouplerVelocity(lk.couplerA);
        const Vector3 vB = b->GetCouplerVelocity(lk.couplerB);

        // Smooth pull-in over ~0.35s so locking from up to 1.6m away joins smoothly with ZERO shock!
        if (lk.restDist > 0.0f)
            lk.restDist = std::max(0.0f, lk.restDist - 2.6f * m_step_dt);

        const Vector3 delta = pB - pA;
        const float dist = delta.length();
        const Vector3 relVel = vB - vA;

        const bool aLocal = (a->ar_state == ActorState::LOCAL_SIMULATED);
        const bool bLocal = (b->ar_state == ActorState::LOCAL_SIMULATED);
        if (!aLocal && !bLocal) continue;

        const float mA = std::max(25.0f, a->GetCouplerEffectiveMass(lk.couplerA));
        const float mB = std::max(25.0f, b->GetCouplerEffectiveMass(lk.couplerB));
        const float mu = (aLocal && bLocal) ? ((mA * mB) / (mA + mB)) : (aLocal ? mA : mB);

        // Stability-clamped 2000 Hz ball-joint spring-damper (zero numerical oscillation!)
        const float kMax = 0.055f * mu / (m_step_dt * m_step_dt);
        const float k = std::min(1800000.0f, kMax);
        const float d = 1.05f * std::sqrt(k * mu);

        Vector3 force = Vector3::ZERO;
        if (lk.restDist <= 0.001f)
        {
            // Full 3D ball-joint constraint (free pitch/roll/yaw articulation around the kingpin/hitch!)
            force = delta * k + relVel * d;
        }
        else if (dist > 1e-6f)
        {
            const Vector3 dir = delta / dist;
            const float ext = std::max(0.0f, dist - lk.restDist);
            const float vRad = relVel.dotProduct(dir);
            force = dir * (ext * k + vRad * d);
        }

        // Trailer drawbars can fail under a sustained shock. Ignore the initial
        // pull-in, remote actors and attachments between powered vehicles.
        if (aLocal && bLocal && ((!a->HasEngine() && a->ar_num_wheels > 0) ||
                                 (!b->HasEngine() && b->ar_num_wheels > 0)))
        {
            if (lk.restDist > 0.001f) lk.age = 0.f;
            else if ((lk.age += m_step_dt) > 0.30f)
            {
                const float load = std::max(120.f, std::min(a->ar_total_mass, b->ar_total_mass));
                // Integrate the excess impulse per kg, dissipating brief spikes
                // from bumps or slack in the joint over roughly 60 ms.
                const float excess = std::max(0.f, force.length()/load - 45.f);
                lk.overload += m_step_dt * (excess - lk.overload / 0.060f);
                if (lk.overload > 2.4f || dist > 0.20f)
                {
                    lk.failed = true;
                    continue;
                }
            }
        }

        if (aLocal)
        {
            if (a->IsLitePhysicsActive())
            {
                const auto& cd = a->ar_couplers[static_cast<size_t>(lk.couplerA)];
                a->ApplyLiteExternalForceAtNode(cd.nodeA, force, m_step_dt);
            }
            else
            {
                a->AddCouplerForce(lk.couplerA, force);
            }
        }
        if (bLocal)
        {
            if (b->IsLitePhysicsActive())
            {
                const auto& cd = b->ar_couplers[static_cast<size_t>(lk.couplerB)];
                b->ApplyLiteExternalForceAtNode(cd.nodeA, -force, m_step_dt);
            }
            else
            {
                b->AddCouplerForce(lk.couplerB, -force);
            }
        }
    }
}

bool RoRWorld::PickNearestNode(const Vector3& rayOrigin, const Vector3& rayDir, float maxRayDist,
                               int& outActorIdx, NodeNum_t& outNodeIdx, Vector3& outNodePos) const
{
    outActorIdx = -1;
    outNodeIdx = NODENUM_INVALID;
    outNodePos = Vector3::ZERO;

    const float dirLen = rayDir.length();
    if (dirLen < 1e-6f) return false;
    const Vector3 d = rayDir / dirLen;

    float bestScore = 1e9f;
    const int nActors = static_cast<int>(m_actors.size());
    for (int ai = 0; ai < nActors; ++ai)
    {
        const Actor* a = m_actors[ai].get();
        if (!a || a->ar_num_nodes <= 0 || !a->ar_nodes) continue;
        // Fast AABB rejection
        const Vector3 ctr = 0.5f * (a->ar_bounding_box.getMinimum() + a->ar_bounding_box.getMaximum());
        const float tCtr = (ctr - rayOrigin).dotProduct(d);
        if (tCtr < -15.0f || tCtr > maxRayDist + 15.0f) continue;

        for (int ni = 0; ni < a->ar_num_nodes; ++ni)
        {
            const node_t& n = a->ar_nodes[ni];
            if (n.nd_cinecam_node) continue;
            const Vector3 rel = n.AbsPosition - rayOrigin;
            const float t = rel.dotProduct(d);
            if (t < 0.25f || t > maxRayDist) continue;
            const Vector3 closest = rayOrigin + d * t;
            const float perpDist = (n.AbsPosition - closest).length();
            const float maxPerp = Math::Clamp(0.35f + t * 0.045f, 0.35f, 1.8f);
            if (perpDist > maxPerp) continue;
            const float score = perpDist + t * 0.015f;
            if (score < bestScore)
            {
                bestScore = score;
                outActorIdx = ai;
                outNodeIdx = static_cast<NodeNum_t>(ni);
                outNodePos = n.AbsPosition;
            }
        }
    }
    for (const LoosePlate& plate : m_loose_plates)
        for (int ai = 0; ai < nActors; ++ai)
        {
            if (!m_actors[ai] || m_actors[ai]->ar_instance_id != plate.owner) continue;
            for (int c = 0; c < 4; ++c)
            {
                const float t = (plate.pos[c] - rayOrigin).dotProduct(d);
                if (t < 0.25f || t > maxRayDist) continue;
                const float perpDist = (plate.pos[c] - rayOrigin - d * t).length();
                if (perpDist > Math::Clamp(0.25f + t * 0.03f, 0.25f, 1.0f)) continue;
                const float score = perpDist * 0.8f + t * 0.015f;      // small: it wins over a node just as near
                if (score < bestScore)
                {
                    bestScore = score;
                    outActorIdx = ai;
                    outNodeIdx = PlateNode(plate.end, c);
                    outNodePos = plate.pos[c];
                }
            }
        }
    return (outActorIdx >= 0 && outNodeIdx != NODENUM_INVALID);
}

bool RoRWorld::SetNodeGrab(int actorIdx, NodeNum_t nodeIdx, const Vector3& targetPos, float strength)
{
    Actor* a = GetActorAt(actorIdx);
    if (a && nodeIdx <= PlateNode(0, 0))
    {
        const int part = PlateNode(0, 0) - nodeIdx;
        if (part >= 8 || !FindLoosePlate(a->ar_instance_id, part / 4)) return false;
    }
    else if (!a || nodeIdx < 0 || nodeIdx >= a->ar_num_nodes) return false;
    else a->WakeParked();
    m_node_grab.active = true;
    m_node_grab.actorIdx = actorIdx;
    m_node_grab.nodeIdx = nodeIdx;
    m_node_grab.targetPos = targetPos;
    m_node_grab.strength = Math::Clamp(strength, 0.1f, 4.0f);
    return true;
}

LoosePlate* RoRWorld::GrabbedPlate()
{
    const int part = PlateNode(0, 0) - m_node_grab.nodeIdx;
    const Actor* a = m_node_grab.active && part >= 0 && part < 8 ? GetActorAt(m_node_grab.actorIdx) : nullptr;
    for (LoosePlate& plate : m_loose_plates)
        if (a && plate.owner == a->ar_instance_id && plate.end == part / 4) return &plate;
    return nullptr;
}

void RoRWorld::RemoveLoosePlate(ActorInstanceID_t owner, int end)
{
    m_loose_plates.erase(std::remove_if(m_loose_plates.begin(), m_loose_plates.end(),
        [&](const LoosePlate& p) { return p.owner == owner && p.end == end; }), m_loose_plates.end());
}

const LoosePlate* RoRWorld::FindLoosePlate(ActorInstanceID_t owner, int end) const
{
    for (const LoosePlate& p : m_loose_plates)
        if (p.owner == owner && p.end == end) return &p;
    return nullptr;
}

void RoRWorld::ClearNodeGrab()
{
    m_node_grab.active = false;
    m_node_grab.actorIdx = -1;
    m_node_grab.nodeIdx = NODENUM_INVALID;
}

void RoRWorld::StepSnowmen(float dt)
{
    Snowmen::Around around;
    around.ground = m_use_custom_terrain ? static_cast<const TerrainHeightQuery*>(&m_custom_terrain) : static_cast<const TerrainHeightQuery*>(&m_terrain);
    around.collisions = m_collisions.get();
    around.gravity = m_gravity;
    around.melt = m_winter ? 0.f : m_warmth;
    around.water = m_has_water && !m_winter;
    around.waterLine = m_water_line;
    m_snowmen.Step(m_actors, around, dt);
    for (const Snowmen::Push& p : m_snowmen.Pushes())
        if (Actor* a = GetActorAt(p.actor); a && a->ar_state == ActorState::LOCAL_SIMULATED) a->PushLite(p.force * dt);
}

void RoRWorld::PushBySnow(int actorIdx)
{
    Actor* a = m_actors[actorIdx].get();
    if (a->ar_state != ActorState::LOCAL_SIMULATED || a->IsLitePhysicsActive()) return;
    for (const Snowmen::Push& p : m_snowmen.Pushes())
        if (p.actor == actorIdx && p.node < a->ar_num_nodes && !a->ar_nodes[p.node].nd_immovable) a->ar_nodes[p.node].Forces += p.force;
}

void RoRWorld::CalcNodeGrabForceForActors(const int* actorIds, int count)
{
    if (!m_node_grab.active) return;
    bool present = false;
    for (int i = 0; i < count; ++i)
        if (actorIds[i] == m_node_grab.actorIdx) { present = true; break; }
    if (!present) return;

    Actor* a = GetActorAt(m_node_grab.actorIdx);
    if (!a || a->ar_state != ActorState::LOCAL_SIMULATED ||
        m_node_grab.nodeIdx < 0 || m_node_grab.nodeIdx >= a->ar_num_nodes)
        return;

    node_t& n = a->ar_nodes[m_node_grab.nodeIdx];
    if (n.nd_immovable) return;

    const float effMass = std::max(8.0f, n.mass);
    const float kMax = 0.048f * effMass / (m_step_dt * m_step_dt);
    const float k = std::min(72000.0f * m_node_grab.strength, kMax);
    const float d = 1.15f * std::sqrt(k * effMass);

    Vector3 disp = m_node_grab.targetPos - n.AbsPosition;
    const float dispLen = disp.length();
    if (dispLen > 4.5f)
        disp *= (4.5f / dispLen);

    Vector3 force = disp * k - n.Velocity * d;
    const float maxForce = 180000.0f * m_node_grab.strength;
    const float fSq = force.squaredLength();
    if (fSq > maxForce * maxForce)
        force *= (maxForce / std::sqrt(fSq));

    n.Forces += force;
}

int RoRWorld::AddWorldPinTether(int actorIdx, NodeNum_t nodeIdx, const Vector3& anchorPos)
{
    Actor* a = GetActorAt(actorIdx);
    if (!a || nodeIdx < 0 || nodeIdx >= a->ar_num_nodes) return -1;
    WorldTether t;
    t.id = m_next_tether_id++;
    t.actorA = actorIdx;
    t.nodeA = nodeIdx;
    t.actorB = -1;
    t.nodeB = NODENUM_INVALID;
    t.worldAnchorB = anchorPos;
    t.restLength = std::max(0.05f, (anchorPos - a->ar_nodes[nodeIdx].AbsPosition).length());
    t.minLength = 0.05f;
    t.maxLength = std::max(10.0f, t.restLength + 10.0f);
    t.spring = 140000.0f;
    t.damp = 1600.0f;
    t.breakForce = 450000.0f;
    t.kind = 3; // world pin
    t.active = true;
    t.broken = false;
    m_tethers.push_back(t);
    return t.id;
}

int RoRWorld::AddVehicleTether(int actorA, NodeNum_t nodeA, int actorB, NodeNum_t nodeB,
                               float customRestLen, int kind, float breakForce, int group)
{
    Actor* a = GetActorAt(actorA);
    Actor* b = GetActorAt(actorB);
    if (!a || !b || actorA == actorB) return -1;
    if (nodeA < 0 || nodeA >= a->ar_num_nodes || nodeB < 0 || nodeB >= b->ar_num_nodes) return -1;

    WorldTether t;
    t.id = m_next_tether_id++;
    t.actorA = actorA;
    t.nodeA = nodeA;
    t.actorB = actorB;
    t.nodeB = nodeB;
    const float curDist = (b->ar_nodes[nodeB].AbsPosition - a->ar_nodes[nodeA].AbsPosition).length();
    t.restLength = (customRestLen > 0.05f) ? customRestLen : std::max(0.35f, curDist);
    t.minLength = (kind == 2) ? 0.02f : 0.35f;
    t.maxLength = std::max(35.0f, t.restLength + 10.0f);
    t.spring = (kind == 2) ? 350000.0f : ((kind == 0) ? 75000.0f : 180000.0f);
    t.damp = (kind == 2) ? 2800.0f : 1800.0f;
    t.breakForce = std::max(50000.0f, breakForce);
    t.kind = kind;
    t.group = group;
    t.active = true;
    t.broken = false;
    m_tethers.push_back(t);
    return t.id;
}

bool RoRWorld::AdjustTetherLength(int tetherId, float deltaMeters)
{
    for (auto& t : m_tethers)
    {
        if (t.id == tetherId && t.active && !t.broken)
        {
            t.restLength = Math::Clamp(t.restLength + deltaMeters, t.minLength, t.maxLength);
            return true;
        }
    }
    return false;
}

bool RoRWorld::RemoveTether(int tetherId)
{
    for (auto it = m_tethers.begin(); it != m_tethers.end(); ++it)
    {
        if (it->id == tetherId)
        {
            m_tethers.erase(it);
            return true;
        }
    }
    return false;
}

void RoRWorld::ClearTethersForActor(int actorIdx, bool reindexAfterRemove)
{
    auto it = m_tethers.begin();
    while (it != m_tethers.end())
    {
        if (it->actorA == actorIdx || it->actorB == actorIdx)
        {
            it = m_tethers.erase(it);
        }
        else
        {
            if (reindexAfterRemove)
            {
                if (it->actorA > actorIdx) it->actorA--;
                if (it->actorB > actorIdx) it->actorB--;
            }
            ++it;
        }
    }
}

RoRWorld::TieStatusInfo RoRWorld::GetTieStatusForActor(int actorIdx) const
{
    TieStatusInfo info;
    const Actor* a = GetActorAt(actorIdx);
    if (!a || a->ar_ties.empty()) return info;
    info.totalCount = static_cast<int>(a->ar_ties.size());
    for (const auto& t : m_tethers)
    {
        if (t.active && !t.broken && t.kind == 1 && (t.actorA == actorIdx || t.actorB == actorIdx))
            info.tiedCount++;
    }
    // Distinguish crane hook slings (e.g. Terex-RT-130: 4 ties sharing a hook node, or crane/machine rig)
    bool sharedRoot = false;
    if (a->ar_ties.size() >= 2)
    {
        const NodeNum_t r0 = a->ar_ties[0].rootNode;
        int same = 0;
        for (const auto& td : a->ar_ties)
            if (td.rootNode == r0) same++;
        sharedRoot = (same >= 2);
    }
    info.isCraneTies = (sharedRoot || a->RequiresFullPhysics());
    info.sharedRoot = sharedRoot;
    return info;
}

int RoRWorld::ToggleTiesForActor(int actorIdx, int group)
{
    Actor* a = GetActorAt(actorIdx);
    if (!a || a->ar_ties.empty()) return 0;

    // If any tie tether for this actor/group exists, release them all (exact upstream RoR `O` toggle)
    int removed = 0;
    for (auto it = m_tethers.begin(); it != m_tethers.end(); )
    {
        if (it->kind == 1 && (it->actorA == actorIdx || it->actorB == actorIdx) &&
            (group < 0 || it->group == group))
        {
            it = m_tethers.erase(it);
            removed++;
        }
        else
        {
            ++it;
        }
    }
    if (removed > 0) return -removed;

    // Track already-used target nodes so 4 crane slings (e.g. Terex-RT-130 node 189) attach to 4 DISTINCT
    // ropables OR 4 spread-out corners of any car/object instead of piling onto one single node!
    std::vector<std::pair<int, NodeNum_t>> usedTargets;
    auto isTargetUsed = [&](int oi, NodeNum_t ni) -> bool {
        for (const auto& ut : usedTargets)
            if (ut.first == oi && ut.second == ni) return true;
        return false;
    };

    int preferredActor = -1;
    int added = 0;
    const int nActors = static_cast<int>(m_actors.size());
    // Cargo ties (each tie on its own root, e.g. a flatbed's tie-down points) only reach objects standing ON
    // the owner: the target's centre must lie inside the owner's footprint. The coupled tractor is never a
    // target either - so an empty trailer cannot pull in its tug or a loading ramp leaning on its edge.
    // Crane slings (several ties sharing one hook root) keep the upstream nearest-object behaviour.
    bool sharedRootTies = false;
    for (size_t ti = 1; ti < a->ar_ties.size() && !sharedRootTies; ++ti)
        sharedRootTies = (a->ar_ties[ti].rootNode == a->ar_ties[0].rootNode);
    const AxisAlignedBox ownBox = a->ar_bounding_box;
    auto tieTargetAllowed = [&](int oi) -> bool {
        if (oi == actorIdx || oi < 0 || oi >= nActors || !m_actors[oi]) return false;
        for (const auto& lk : m_coupler_locks)
            if (lk.locked && ((lk.actorA == actorIdx && lk.actorB == oi) || (lk.actorA == oi && lk.actorB == actorIdx)))
                return false;
        if (sharedRootTies) return true;
        // A powered tow vehicle with one or two leads can reach authored tow
        // points behind it. Never extend the generic chassis fallback or a
        // platform's multi-point straps beyond its deck.
        if (a->ar_engine && a->ar_ties.size() <= 2 && !m_actors[oi]->ar_ropables.empty())
            return true;
        const Vector3 c = m_actors[oi]->GetOrbitCenter();
        return c.x >= ownBox.getMinimum().x && c.x <= ownBox.getMaximum().x &&
               c.z >= ownBox.getMinimum().z && c.z <= ownBox.getMaximum().z &&
               c.y >= ownBox.getMinimum().y;
    };
    for (const auto& td : a->ar_ties)
    {
        if (group >= 0 && td.group != group) continue;
        if (td.rootNode < 0 || td.rootNode >= a->ar_num_nodes) continue;
        const Vector3 rootPos = a->ar_nodes[td.rootNode].AbsPosition;

        int bestActor = -1;
        NodeNum_t bestNode = NODENUM_INVALID;
        float bestDist = td.maxReachLength;

        // Pass 1: Authentic RoR `ropables` (each tie picks a distinct well-separated free ropable unless multilock!)
        for (int oi = 0; oi < nActors; ++oi)
        {
            if (!tieTargetAllowed(oi)) continue;
            const Actor* b = m_actors[oi].get();
            if (b->ar_ropables.empty()) continue;
            for (const auto& r : b->ar_ropables)
            {
                if (r.node < 0 || r.node >= b->ar_num_nodes) continue;
                if (!r.multilock && isTargetUsed(oi, r.node)) continue;
                // (upstream Actor::tieToggle: nearest free ropable within reach, no other filtering)
                const float d = (b->ar_nodes[r.node].AbsPosition - rootPos).length();
                if (d < bestDist)
                {
                    bestDist = d;
                    bestActor = oi;
                    bestNode = r.node;
                }
            }
        }

        // Pass 2 (Rixof extension): objects WITHOUT any authored ropables (crates, cars converted without tow points)
        // can still be lifted - distribute slings across strong well-separated chassis corners. Actors that have
        // ropables are only tied at their ropables, like upstream (ties never grab bumpers or roof skins).
        if (bestActor < 0)
        {
            int targetActor = preferredActor;
            if (targetActor >= 0 && targetActor < nActors && m_actors[targetActor] && !m_actors[targetActor]->ar_ropables.empty())
                targetActor = -2; // preferred target has ropables but none is free/in reach: leave this tie untied
            if (targetActor >= 0 && !tieTargetAllowed(targetActor))
                targetActor = -1;
            if (targetActor == -1 || targetActor >= nActors || targetActor == actorIdx || (targetActor >= 0 && !m_actors[targetActor]))
            {
                float nearestActDist = td.maxReachLength;
                targetActor = -1;
                for (int oi = 0; oi < nActors; ++oi)
                {
                    if (!tieTargetAllowed(oi)) continue;
                    const Actor* b = m_actors[oi].get();
                    if (!b->ar_ropables.empty()) continue;
                    NodeNum_t cand = b->FindNearestNodeTo(rootPos, nearestActDist, true);
                    if (cand != NODENUM_INVALID)
                    {
                        float d = (b->ar_nodes[cand].AbsPosition - rootPos).length();
                        if (d < nearestActDist)
                        {
                            nearestActDist = d;
                            targetActor = oi;
                        }
                    }
                }
            }

            if (targetActor >= 0)
            {
                const Actor* b = m_actors[targetActor].get();
                // Collect already-picked positions on this target actor to spread 4 slings into a balanced lifting pyramid
                std::vector<Vector3> usedPositions;
                for (const auto& ut : usedTargets)
                {
                    if (ut.first == targetActor && ut.second >= 0 && ut.second < b->ar_num_nodes)
                        usedPositions.push_back(b->ar_nodes[ut.second].AbsPosition);
                }

                // Compute target actor vertical bounds so we pick solid upper/mid chassis nodes (not flimsy roof skin or loose flaps)
                float minY = 1e9f, maxY = -1e9f;
                Vector3 bCenter = b->GetOrbitCenter();
                for (int ni = 0; ni < b->ar_num_nodes; ++ni)
                {
                    const node_t& nb = b->ar_nodes[ni];
                    if (nb.nd_cinecam_node || nb.nd_tyre_node || nb.nd_rim_node) continue;
                    if (nb.AbsPosition.y < minY) minY = nb.AbsPosition.y;
                    if (nb.AbsPosition.y > maxY) maxY = nb.AbsPosition.y;
                }
                const float midY = minY + (maxY - minY) * 0.45f;

                float bestScore = -1e9f;
                for (int ni = 0; ni < b->ar_num_nodes; ++ni)
                {
                    if (isTargetUsed(targetActor, static_cast<NodeNum_t>(ni))) continue;
                    const node_t& nb = b->ar_nodes[ni];
                    if (nb.nd_cinecam_node || nb.nd_tyre_node || nb.nd_rim_node) continue;
                    if (nb.nd_lockgroup == 9999) continue;
                    const float dRoot = (nb.AbsPosition - rootPos).length();
                    if (dRoot > td.maxReachLength) continue;

                    // Prefer well-braced structural nodes (>= 4 active beams) so lifting never tears a thin body panel!
                    const int conn = b->GetNumActiveConnectedBeams(ni);
                    if (conn < 3) continue;

                    float score = 0.0f;
                    // Reward strong structural connectivity & balanced height around beltline/upper-chassis
                    score += std::min(8, conn) * 0.18f;
                    score -= std::fabs(nb.AbsPosition.y - midY) * 0.55f;
                    // Reward reasonable radius from center (corners, not dead center!)
                    const Vector3 flatOff(nb.AbsPosition.x - bCenter.x, 0.0f, nb.AbsPosition.z - bCenter.z);
                    const float horizR = flatOff.length();
                    score += std::min(horizR, 2.2f) * 0.85f;
                    // Slight preference for being reachable without extreme slack
                    score -= dRoot * 0.20f;

                    if (!usedPositions.empty())
                    {
                        float minSep = 1e9f;
                        for (const auto& up : usedPositions)
                            minSep = std::min(minSep, (nb.AbsPosition - up).length());
                        // Strongly enforce spread between slings (>= 1.2m apart -> balanced 4-corner lift!)
                        if (minSep < 1.15f)
                            score -= 10.0f;
                        else
                            score += std::min(minSep, 3.2f) * 2.6f;
                    }

                    if (score > bestScore)
                    {
                        bestScore = score;
                        bestActor = targetActor;
                        bestNode = static_cast<NodeNum_t>(ni);
                        bestDist = dRoot;
                    }
                }
            }
        }

        if (bestActor >= 0 && bestNode != NODENUM_INVALID)
        {
            if (preferredActor < 0) preferredActor = bestActor;
            usedTargets.push_back({bestActor, bestNode});

            // upstream Actor::tieToggle/CalcTies: the tie rope starts at L = refL = max_reach_length and contracts at
            // auto_shorten_rate (m/s) while L/refL > min_length (a RATIO of max reach) and |stress| <= max_stress.
            // A slack rope (L > current distance) exerts no force, so starting at the current distance is equivalent
            // to upstream minus the dead time; it is clamped so it never exceeds refL or undercuts the ratio limit.
            const float minLenM = std::max(0.0f, td.minLength) * td.maxReachLength;
            const float startLen = std::min(td.maxReachLength, std::max(minLenM, bestDist));
            const float breakF = std::max(1.0f, td.beamBreak); // upstream: SetBeamStrength(breaking_threshold)
            int tid = AddVehicleTether(actorIdx, td.rootNode, bestActor, bestNode, startLen, 1, breakF, td.group);
            if (tid > 0 && !m_tethers.empty())
            {
                WorldTether& wt = m_tethers.back();
                wt.breakForce = breakF; // (AddVehicleTether floors at 50 kN; ties use the beam threshold verbatim)
                wt.minLength = std::min(minLenM, startLen);
                wt.maxLength = td.maxReachLength;
                wt.autoShrinkRate = std::max(0.0f, td.autoShrinkRate);
                wt.tying = (wt.autoShrinkRate > 0.0f && startLen > minLenM);
                wt.invisible = td.invisible;
                // beam_defaults spring (stability-capped by the reduced-mass limit in CalcTethersForActors)
                wt.spring = std::max(1000.0f, td.beamSpring);
                wt.tieMaxStress = td.maxStress;
                added++;
            }
        }
    }
    return added;
}

int RoRWorld::ToggleLockGroupsForActor(int actorIdx, int group)
{
    Actor* a = GetActorAt(actorIdx);
    if (!a || a->ar_lockgroups.empty()) return 0;

    int removed = 0;
    for (auto it = m_tethers.begin(); it != m_tethers.end(); )
    {
        if (it->kind == 2 && (it->actorA == actorIdx || it->actorB == actorIdx) &&
            (group < 0 || it->group == group))
        {
            it = m_tethers.erase(it);
            removed++;
        }
        else
        {
            ++it;
        }
    }
    if (removed > 0) return -removed;

    int added = 0;
    const int nActors = static_cast<int>(m_actors.size());
    for (const auto& lg : a->ar_lockgroups)
    {
        if (group >= 0 && lg.group != group) continue;
        if (lg.node < 0 || lg.node >= a->ar_num_nodes) continue;
        const Vector3 pA = a->ar_nodes[lg.node].AbsPosition;

        int bestActor = -1;
        NodeNum_t bestNode = NODENUM_INVALID;
        float bestDist = 1.6f;
        for (int oi = 0; oi < nActors; ++oi)
        {
            if (oi == actorIdx || !m_actors[oi]) continue;
            const Actor* b = m_actors[oi].get();
            if (!b->ar_lockgroups.empty())
            {
                for (const auto& olg : b->ar_lockgroups)
                {
                    if (olg.group != lg.group && lg.group >= 0 && olg.group >= 0) continue;
                    if (olg.node < 0 || olg.node >= b->ar_num_nodes) continue;
                    float d = (b->ar_nodes[olg.node].AbsPosition - pA).length();
                    if (d < bestDist)
                    {
                        bestDist = d;
                        bestActor = oi;
                        bestNode = olg.node;
                    }
                }
            }
            else if (!b->ar_lockgroup_default_nolock)
            {
                NodeNum_t cand = b->FindNearestNodeTo(pA, bestDist, true);
                if (cand != NODENUM_INVALID)
                {
                    float d = (b->ar_nodes[cand].AbsPosition - pA).length();
                    if (d < bestDist)
                    {
                        bestDist = d;
                        bestActor = oi;
                        bestNode = cand;
                    }
                }
            }
        }
        if (bestActor >= 0 && bestNode != NODENUM_INVALID)
        {
            if (AddVehicleTether(actorIdx, lg.node, bestActor, bestNode, 0.05f, 2, 700000.0f, lg.group) > 0)
                added++;
        }
    }
    return added;
}

int RoRWorld::ToggleQuickTowRope(int actorIdx)
{
    Actor* a = GetActorAt(actorIdx);
    if (!a) return 0;

    // First check if this actor already has any tow rope (kind == 0) — if so, detach them!
    int removed = 0;
    for (auto it = m_tethers.begin(); it != m_tethers.end(); )
    {
        if (it->kind == 0 && (it->actorA == actorIdx || it->actorB == actorIdx))
        {
            it = m_tethers.erase(it);
            removed++;
        }
        else
        {
            ++it;
        }
    }
    if (removed > 0) return -removed;

    // Find nearest other vehicle within 18m and link bumper-to-bumper!
    const Vector3 posA = a->GetOrbitCenter();
    int bestOther = -1;
    float bestDist = 18.0f;
    for (int oi = 0; oi < static_cast<int>(m_actors.size()); ++oi)
    {
        if (oi == actorIdx || !m_actors[oi]) continue;
        float d = (m_actors[oi]->GetOrbitCenter() - posA).length();
        if (d < bestDist)
        {
            bestDist = d;
            bestOther = oi;
        }
    }
    if (bestOther < 0) return 0;

    Actor* b = m_actors[bestOther].get();
    const Vector3 toB = (b->GetOrbitCenter() - posA).normalisedCopy();
    const bool useRearA = (toB.dotProduct(a->GetDirection()) < 0.0f);
    const bool useRearB = ((-toB).dotProduct(b->GetDirection()) < 0.0f);
    const NodeNum_t nA = a->FindFrontOrRearTowNode(useRearA);
    const NodeNum_t nB = b->FindFrontOrRearTowNode(useRearB);
    if (nA == NODENUM_INVALID || nB == NODENUM_INVALID) return 0;

    // Automatically release parking brake on a locally simulated towed vehicle so it rolls freely!
    if (b->ar_state == ActorState::LOCAL_SIMULATED)
        b->SetParkingBrake(false);

    return AddVehicleTether(actorIdx, nA, bestOther, nB, -1.0f, 0, 650000.0f, -1);
}

void RoRWorld::CalcTethersForActors(const int* actorIds, int count)
{
    if (m_tethers.empty()) return;
    auto inComp = [&](int idx) -> bool {
        for (int i = 0; i < count; ++i)
            if (actorIds[i] == idx) return true;
        return false;
    };

    for (auto& t : m_tethers)
    {
        if (!t.active || t.broken) continue;
        if (!inComp(t.actorA)) continue;
        Actor* a = GetActorAt(t.actorA);
        if (!a || t.nodeA < 0 || t.nodeA >= a->ar_num_nodes) continue;

        node_t& nA = a->ar_nodes[t.nodeA];
        const bool aLocal = (a->ar_state == ActorState::LOCAL_SIMULATED) && !nA.nd_immovable;

        if (t.actorB < 0)
        {
            // World pin tether (kind 3)
            if (!aLocal) continue;
            const Vector3 delta = t.worldAnchorB - nA.AbsPosition;
            const float dist = delta.length();
            if (dist <= t.restLength || dist < 1e-6f) continue;

            const float mA = std::max(10.0f, nA.mass);
            const float kMax = 0.048f * mA / (m_step_dt * m_step_dt);
            const float k = std::min(t.spring, kMax);
            const float d = 1.05f * std::sqrt(k * mA);
            const Vector3 dir = delta / dist;
            const float ext = dist - t.restLength;
            const float vRad = (-nA.Velocity).dotProduct(dir);
            const float mag = std::max(0.0f, ext * k + vRad * d);
            if (mag > t.breakForce) { t.broken = true; continue; }
            if (a->IsLitePhysicsActive())
                a->ApplyLiteExternalForceAtNode(t.nodeA, dir * mag, m_step_dt);
            else
                nA.Forces += dir * mag;
        }
        else
        {
            if (!inComp(t.actorB)) continue;
            Actor* b = GetActorAt(t.actorB);
            if (!b || t.nodeB < 0 || t.nodeB >= b->ar_num_nodes) continue;
            node_t& nB = b->ar_nodes[t.nodeB];
            const bool bLocal = (b->ar_state == ActorState::LOCAL_SIMULATED) && !nB.nd_immovable;
            if (!aLocal && !bLocal) continue;

            const Vector3 delta = nB.AbsPosition - nA.AbsPosition;
            const float dist = delta.length();
            if (dist < 1e-6f) continue;

            const float mA = std::max(10.0f, nA.mass);
            const float mB = std::max(10.0f, nB.mass);
            const bool isNetTether = (aLocal != bLocal);
            const float mu = (aLocal && bLocal) ? ((mA * mB) / (mA + mB)) : (aLocal ? mA : mB);
            const float kMax = 0.048f * mu / (m_step_dt * m_step_dt);
            const float baseSpring = (isNetTether && t.kind == 0) ? 16000.0f : t.spring;
            const float k = std::min(baseSpring, kMax);
            const float dampMul = (isNetTether && t.kind == 0) ? 1.55f : 1.25f;
            const float d = dampMul * std::sqrt(k * mu);

            const Vector3 relVel = nB.Velocity - nA.Velocity;
            Vector3 force = Vector3::ZERO;
            if (t.kind == 2)
            {
                // Lockgroup rigid pin (bidirectional 3D spring-damper)
                force = delta * k + relVel * d;
                if (force.squaredLength() > t.breakForce * t.breakForce) { t.broken = true; continue; }
            }
            else
            {
                // Tow rope / winch / tie-down / crane sling: tension-only cable!
                if (t.kind == 1 && t.tying && t.autoShrinkRate > 0.0f)
                {
                    t.restLength = std::max(t.minLength, t.restLength - t.autoShrinkRate * m_step_dt);
                    if (t.restLength <= t.minLength + 0.005f)
                        t.tying = false;
                }
                if (dist <= t.restLength) continue;
                const Vector3 dir = delta / dist;
                const float ext = dist - t.restLength;
                const float vRad = relVel.dotProduct(dir);
                float mag = std::max(0.0f, ext * k + vRad * d);
                // upstream Actor::CalcTies: tying stops once the tie stress exceeds the tie's max_stress
                // The stability cap (kMax) softens the rope on light nodes, so judge the stop against the stress the
                // UNCAPPED tie beam (beam_defaults spring, ~1 cm stretch at 100 kN) would report, like upstream does.
                if (t.kind == 1 && t.tying && std::max(0.0f, ext * std::max(k, t.spring) + vRad * d) > t.tieMaxStress)
                    t.tying = false;
                if (isNetTether && t.kind == 0)
                {
                    // Cap latency-induced tether spikes against a remote peer's delayed snapshot so
                    // towing a lightweight car never feels like hitting a 5-ton brick wall!
                    const Actor* remoteAct = aLocal ? b : a;
                    const float remoteMass = std::max(800.0f, remoteAct->ar_total_mass);
                    const float maxNetPull = std::min(t.breakForce, remoteMass * 7.5f);
                    mag = std::min(mag, maxNetPull);
                }
                if (mag > t.breakForce) { t.broken = true; continue; }
                force = dir * mag;
            }
            if (aLocal)
            {
                if (a->IsLitePhysicsActive())
                    a->ApplyLiteExternalForceAtNode(t.nodeA, force, m_step_dt);
                else
                    nA.Forces += force;
            }
            if (bLocal)
            {
                if (b->IsLitePhysicsActive())
                    b->ApplyLiteExternalForceAtNode(t.nodeB, -force, m_step_dt);
                else
                    nB.Forces -= force;
            }
        }
    }
}

void RoRWorld::ClearHookLocksForActor(int actorIdx, bool reindexAfterRemove)
{
    for (auto it = m_hook_locks.begin(); it != m_hook_locks.end(); )
    {
        if (it->actorA == actorIdx || it->actorB == actorIdx)
        {
            it = m_hook_locks.erase(it);
        }
        else
        {
            if (reindexAfterRemove)
            {
                if (it->actorA > actorIdx) it->actorA--;
                if (it->actorB > actorIdx) it->actorB--;
            }
            ++it;
        }
    }
}

namespace {
static bool IsNodeAlreadyHooked(const std::vector<RoRWorld::ActiveHookLock>& locks, int actorIdx, NodeNum_t nodeIdx)
{
    for (const auto& lk : locks)
    {
        if (lk.state >= 1 && lk.actorB == actorIdx && lk.targetNode == nodeIdx)
            return true;
    }
    return false;
}
} // namespace

RoRWorld::ActiveHookLock* RoRWorld::FindHookLock(int actorIdx, int hookIdx)
{
    for (auto& lk : m_hook_locks)
        if (lk.actorA == actorIdx && lk.hookIdx == hookIdx)
            return &lk;
    return nullptr;
}

bool RoRWorld::TryLockHook(int actorIdx, int hi, bool manual)
{
    Actor* a = GetActorAt(actorIdx);
    if (!a || hi < 0 || hi >= static_cast<int>(a->ar_hooks.size())) return false;
    const auto& hd = a->ar_hooks[static_cast<size_t>(hi)];
    if (hd.node < 0 || hd.node >= a->ar_num_nodes) return false;

    const Vector3 pHook = a->ar_nodes[hd.node].AbsPosition;
    // Authentic RoR lockRange: bare 'h' nodes (e.g. Terex boom-tip jib locks 178-180) strictly stay at 0.4m
    // so they NEVER grab a car roof from meters away; explicit `hooks` section entries keep their authored hookrange
    // (manual L-toggle gives them a little extra reach for touch controls).
    const float maxRange = (manual && hd.fromHooksSection) ? std::max(hd.lockRange, 1.2f) : hd.lockRange;
    // Upstream Actor::hookToggle: a hook with a lockgroup (!= -1) only locks to nodes of the same lockgroup;
    // nodes with lockgroup 9999 (lockgroup_default_nolock) never accept hooks.
    auto nodeAccepted = [&](const node_t& nb) {
        if (nb.nd_lockgroup == 9999) return false;
        if (hd.lockGroup != -1 && nb.nd_lockgroup != hd.lockGroup) return false;
        return true;
    };

    const int nActors = static_cast<int>(m_actors.size());
    int bestActor = -1;
    NodeNum_t bestNode = NODENUM_INVALID;
    float bestDist = maxRange;

    // Pass 1: explicit RoR `ropables` first (Rixof UX priority: cables grab the authored tow points)
    for (int oi = 0; oi < nActors; ++oi)
    {
        if (oi == actorIdx && !hd.selfLock) continue;
        const Actor* b = GetActorAt(oi);
        if (!b || b->ar_ropables.empty() || b->ar_state == ActorState::LOCAL_SLEEPING) continue;
        for (const auto& r : b->ar_ropables)
        {
            if (r.node < 0 || r.node >= b->ar_num_nodes) continue;
            if (oi == actorIdx && r.node == hd.node) continue;
            if (!nodeAccepted(b->ar_nodes[r.node])) continue;
            if (!r.multilock && IsNodeAlreadyHooked(m_hook_locks, oi, r.node)) continue;
            const float d = (b->ar_nodes[r.node].AbsPosition - pHook).length();
            if (d < bestDist)
            {
                bestDist = d;
                bestActor = oi;
                bestNode = r.node;
            }
        }
    }

    // Pass 2: upstream semantics - nearest node of any actor (body nodes first, then tyre/rim nodes)
    for (int pass = 0; pass < 2 && bestActor < 0; ++pass)
    {
        const bool skipTyres = (pass == 0);
        for (int oi = 0; oi < nActors; ++oi)
        {
            if (oi == actorIdx && !hd.selfLock) continue;
            const Actor* b = GetActorAt(oi);
            if (!b || !b->ar_nodes || b->ar_state == ActorState::LOCAL_SLEEPING) continue;
            for (int ni = 0; ni < b->ar_num_nodes; ++ni)
            {
                if (oi == actorIdx && ni == hd.node) continue;
                const node_t& nb = b->ar_nodes[ni];
                if (nb.nd_cinecam_node) continue;
                if (skipTyres && (nb.nd_tyre_node || nb.nd_rim_node)) continue;
                if (!nodeAccepted(nb)) continue;
                if (IsNodeAlreadyHooked(m_hook_locks, oi, static_cast<NodeNum_t>(ni))) continue;
                const float d = (nb.AbsPosition - pHook).length();
                if (d < bestDist)
                {
                    bestDist = d;
                    bestActor = oi;
                    bestNode = static_cast<NodeNum_t>(ni);
                }
            }
        }
    }

    if (bestActor < 0 || bestNode == NODENUM_INVALID) return false;

    ActiveHookLock* slot = FindHookLock(actorIdx, hi);
    if (!slot)
    {
        m_hook_locks.emplace_back();
        slot = &m_hook_locks.back();
    }
    slot->actorA = actorIdx;
    slot->hookIdx = hi;
    slot->hookNode = hd.node;
    slot->actorB = bestActor;
    slot->targetNode = bestNode;
    slot->currentLength = bestDist;
    slot->state = (bestDist <= std::max(0.08f, hd.minLength + 0.05f)) ? 2 : 1;
    slot->timer = 0.0f;
    return true;
}

void RoRWorld::UnlockHook(ActiveHookLock& lk, const Actor::HookDef& hd)
{
    lk.state = 0;
    lk.actorB = -1;
    lk.targetNode = NODENUM_INVALID;
    // Upstream: only trigger/autolock hooks (group <= -2) restart their relock delay
    lk.timer = (hd.hookGroup <= -2) ? hd.timerPreset : 0.0f;
}

void RoRWorld::PruneIdleHookLocks()
{
    for (auto it = m_hook_locks.begin(); it != m_hook_locks.end(); )
    {
        if (it->state == 0 && it->timer <= 0.0f) it = m_hook_locks.erase(it);
        else ++it;
    }
}

int RoRWorld::ToggleHooksForActor(int actorIdx, int group)
{
    // Upstream Actor::hookToggle(group, HOOK_TOGGLE): every matching hook toggles on its own (locked/prelocked ->
    // unlocked, unlocked -> lock attempt). The keyboard toggle (group -1) skips trigger/autolock-only hooks (group <= -2).
    // Rixof API extension: any other group value toggles exactly that hook group.
    Actor* a = GetActorAt(actorIdx);
    if (!a || a->ar_hooks.empty()) return 0;

    int unlocked = 0, locked = 0;
    for (int hi = 0; hi < static_cast<int>(a->ar_hooks.size()); ++hi)
    {
        const auto& hd = a->ar_hooks[static_cast<size_t>(hi)];
        if (group == -1 ? (hd.hookGroup <= -2) : (hd.hookGroup != group)) continue;
        ActiveHookLock* lk = FindHookLock(actorIdx, hi);
        if (lk && lk->state >= 1)
        {
            UnlockHook(*lk, hd);
            unlocked++;
        }
        else if (TryLockHook(actorIdx, hi, true))
        {
            locked++;
        }
    }
    PruneIdleHookLocks();
    if (locked > 0) return locked;
    return -unlocked;
}

int RoRWorld::LockHooksForActor(int actorIdx, int group)
{
    // Upstream Actor::hookToggle(group, HOOK_LOCK): group -2 = autolock pass (autolock hooks of group <= -2),
    // group <= -3 = trigger lock of exactly that group. Hooks still in their relock delay are skipped.
    Actor* a = GetActorAt(actorIdx);
    if (!a || a->ar_hooks.empty() || group >= -1) return 0;
    int locked = 0;
    for (int hi = 0; hi < static_cast<int>(a->ar_hooks.size()); ++hi)
    {
        const auto& hd = a->ar_hooks[static_cast<size_t>(hi)];
        if (group == -2 ? (hd.hookGroup >= -1 || !hd.autoLock) : (hd.hookGroup != group)) continue;
        const ActiveHookLock* lk = FindHookLock(actorIdx, hi);
        if (lk && (lk->state >= 1 || lk->timer > 0.0f)) continue;
        if (TryLockHook(actorIdx, hi, false)) locked++;
    }
    return locked;
}

int RoRWorld::UnlockHooksForActor(int actorIdx, int group)
{
    // Upstream Actor::hookToggle(group, HOOK_UNLOCK): group -2 = all autolock hooks, group <= -3 = that trigger group.
    Actor* a = GetActorAt(actorIdx);
    if (!a || a->ar_hooks.empty() || group >= -1) return 0;
    int unlocked = 0;
    for (int hi = 0; hi < static_cast<int>(a->ar_hooks.size()); ++hi)
    {
        const auto& hd = a->ar_hooks[static_cast<size_t>(hi)];
        if (group == -2 ? (hd.hookGroup >= -1 || !hd.autoLock) : (hd.hookGroup != group)) continue;
        ActiveHookLock* lk = FindHookLock(actorIdx, hi);
        if (lk && lk->state >= 1)
        {
            UnlockHook(*lk, hd);
            unlocked++;
        }
    }
    PruneIdleHookLocks();
    return unlocked;
}

std::vector<RoRWorld::HookStatusInfo> RoRWorld::GetHookInfosForActor(int actorIdx) const
{
    std::vector<HookStatusInfo> out;
    const Actor* a = GetActorAt(actorIdx);
    if (!a || a->ar_hooks.empty()) return out;

    out.reserve(a->ar_hooks.size());
    for (int hi = 0; hi < static_cast<int>(a->ar_hooks.size()); ++hi)
    {
        const auto& hd = a->ar_hooks[static_cast<size_t>(hi)];
        HookStatusInfo info;
        info.hookIdx = hi;
        info.hookGroup = hd.hookGroup;
        info.hookNode = hd.node;
        info.autoLock = hd.autoLock;
        info.visible = hd.visible;
        for (const auto& lk : m_hook_locks)
        {
            if (lk.actorA == actorIdx && lk.hookIdx == hi && lk.state >= 1)
            {
                info.state = lk.state;
                info.targetActor = lk.actorB;
                info.targetNode = lk.targetNode;
                break;
            }
        }
        out.push_back(info);
    }
    return out;
}

std::vector<RoRWorld::RopeCableVisual> RoRWorld::GetActiveRopeCables() const
{
    std::vector<RopeCableVisual> out;
    for (const auto& act : m_actors)
    {
        if (!act || !act->ar_beams || !act->ar_nodes || !act->ar_has_visual_cables) continue;
        const size_t visSz = act->ar_beams_visual_cable.size();
        const size_t diamSz = act->ar_beams_diameter.size();
        for (int bi = 0; bi < act->ar_num_beams; ++bi)
        {
            if (static_cast<size_t>(bi) >= visSz || !act->ar_beams_visual_cable[static_cast<size_t>(bi)])
                continue;
            const beam_t& b = act->ar_beams[bi];
            if (b.bm_disabled || !b.p1 || !b.p2) continue;
            RopeCableVisual cv;
            cv.posA = b.p1->AbsPosition;
            cv.posB = b.p2->AbsPosition;
            cv.kind = 0;
            cv.owner = act->ar_instance_id;
            cv.element = bi;
            const float diam = (static_cast<size_t>(bi) < diamSz) ? act->ar_beams_diameter[static_cast<size_t>(bi)] : 0.02f;
            cv.radius = Math::Clamp(diam * 0.5f, 0.007f, 0.028f);
            out.push_back(cv);
        }
    }
    for (const auto& lk : m_hook_locks)
    {
        if (lk.state < 1) continue;
        const Actor* a = GetActorAt(lk.actorA);
        const Actor* b = GetActorAt(lk.actorB);
        if (!a || !b || lk.hookNode < 0 || lk.hookNode >= a->ar_num_nodes ||
            lk.targetNode < 0 || lk.targetNode >= b->ar_num_nodes) continue;
        bool vis = true;
        if (lk.hookIdx >= 0 && lk.hookIdx < static_cast<int>(a->ar_hooks.size()))
            vis = a->ar_hooks[static_cast<size_t>(lk.hookIdx)].visible;
        if (!vis) continue;
        const Vector3 pA = a->ar_nodes[lk.hookNode].AbsPosition;
        const Vector3 pB = b->ar_nodes[lk.targetNode].AbsPosition;
        if (pA.squaredDistance(pB) < 0.0004f) continue;
        RopeCableVisual cv;
        cv.posA = pA;
        cv.posB = pB;
        cv.kind = 1;
        cv.owner = a->ar_instance_id;
        cv.target = b->ar_instance_id;
        cv.element = lk.hookIdx;
        cv.radius = 0.012f;
        out.push_back(cv);
    }
    return out;
}

void RoRWorld::UpdateAutoLockHooks(float frameDt)
{
    // Decrement relock delay timers (upstream hk_timer) and prune expired unlocked entries
    for (auto it = m_hook_locks.begin(); it != m_hook_locks.end(); )
    {
        if (it->state == 0)
        {
            it->timer = std::max(0.0f, it->timer - frameDt);
            if (it->timer <= 0.0f)
            {
                it = m_hook_locks.erase(it);
                continue;
            }
        }
        ++it;
    }

    const int nActors = static_cast<int>(m_actors.size());
    for (int ai = 0; ai < nActors; ++ai)
    {
        Actor* a = GetActorAt(ai);
        if (!a || a->ar_hooks.empty())
        {
            if (a) a->m_pending_hook_requests.clear();
            continue;
        }
        // 'H'/'h' trigger requests collected during the last physics batch (upstream MSG_SIM_ACTOR_LINKING_REQUESTED)
        if (!a->m_pending_hook_requests.empty())
        {
            const auto reqs = a->m_pending_hook_requests;
            a->m_pending_hook_requests.clear();
            for (const auto& rq : reqs)
            {
                if (rq.lock) LockHooksForActor(ai, rq.group);
                else UnlockHooksForActor(ai, rq.group);
            }
        }
        // Upstream CalcForcesEulerPrepare: hookToggle(-2, HOOK_LOCK) every frame for local actors
        if (a->ar_state == ActorState::LOCAL_SIMULATED)
            LockHooksForActor(ai, -2);
    }
}

void RoRWorld::CalcHooksForActors(const int* actorIds, int count)
{
    if (m_hook_locks.empty()) return;
    auto inComp = [&](int idx) -> bool {
        for (int i = 0; i < count; ++i)
            if (actorIds[i] == idx) return true;
        return false;
    };

    for (auto& lk : m_hook_locks)
    {
        if (lk.state < 1) continue;
        if (!inComp(lk.actorA) || !inComp(lk.actorB)) continue;

        Actor* a = GetActorAt(lk.actorA);
        Actor* b = GetActorAt(lk.actorB);
        if (!a || !b ||
            lk.hookIdx < 0 || lk.hookIdx >= static_cast<int>(a->ar_hooks.size()) ||
            lk.hookNode < 0 || lk.hookNode >= a->ar_num_nodes ||
            lk.targetNode < 0 || lk.targetNode >= b->ar_num_nodes)
        {
            lk.state = 0;
            continue;
        }

        const auto& hd = a->ar_hooks[static_cast<size_t>(lk.hookIdx)];
        node_t& nA = a->ar_nodes[lk.hookNode];
        node_t& nB = b->ar_nodes[lk.targetNode];
        const bool aLocal = (a->ar_state == ActorState::LOCAL_SIMULATED) && !nA.nd_immovable;
        const bool bLocal = (b->ar_state == ActorState::LOCAL_SIMULATED) && !nB.nd_immovable;
        if (!aLocal && !bLocal) continue;

        const Vector3 delta = nB.AbsPosition - nA.AbsPosition;
        const float dist = delta.length();
        const Vector3 relVel = nB.Velocity - nA.Velocity;

        const float mA = std::max(10.0f, nA.mass);
        const float mB = std::max(10.0f, nB.mass);
        const float mu = (aLocal && bLocal) ? ((mA * mB) / (mA + mB)) : (aLocal ? mA : mB);
        const float kMax = 0.045f * mu / (m_step_dt * m_step_dt);
        const float k = std::min(180000.0f, kMax);
        const float d = 1.35f * std::sqrt(k * mu);

        Vector3 force = Vector3::ZERO;
        if (lk.state == 1)
        {
            // PRELOCK: smoothly reel target node toward hook node until minLength
            lk.currentLength = std::max(hd.minLength, lk.currentLength - hd.speedCoef * 0.8f * m_step_dt);
            if (dist > 1e-5f)
            {
                if (hd.noRope)
                {
                    const Vector3 targetDelta = delta * (1.0f - std::min(1.0f, lk.currentLength / dist));
                    force = targetDelta * k + relVel * d;
                }
                else if (dist > lk.currentLength)
                {
                    const Vector3 dir = delta / dist;
                    const float ext = dist - lk.currentLength;
                    const float vRad = relVel.dotProduct(dir);
                    const float mag = std::max(0.0f, ext * k + vRad * d);
                    force = dir * mag;
                }
            }
            if (lk.currentLength <= hd.minLength + 0.02f && dist <= hd.minLength + 0.25f)
            {
                lk.currentLength = hd.minLength;
                lk.state = 2;
            }
        }
        else
        {
            // LOCKED: rigid ball-joint spring-damper if norope or minLength <= 0.05m, else tension-only sling
            if (hd.noRope || hd.minLength <= 0.05f)
            {
                force = delta * k + relVel * d;
            }
            else if (dist > hd.minLength && dist > 1e-5f)
            {
                const Vector3 dir = delta / dist;
                const float ext = dist - hd.minLength;
                const float vRad = relVel.dotProduct(dir);
                const float mag = std::max(0.0f, ext * k + vRad * d);
                force = dir * mag;
            }
        }

        if (!hd.noDisable && hd.maxForce > 0.0f && force.squaredLength() > hd.maxForce * hd.maxForce)
        {
            lk.state = 0;
            lk.timer = hd.autoLock ? hd.timerPreset : 0.0f;
            continue;
        }

        if (aLocal)
        {
            if (a->IsLitePhysicsActive())
                a->ApplyLiteExternalForceAtNode(lk.hookNode, force, m_step_dt);
            else
                nA.Forces += force;
        }
        if (bLocal)
        {
            if (b->IsLitePhysicsActive())
                b->ApplyLiteExternalForceAtNode(lk.targetNode, -force, m_step_dt);
            else
                nB.Forces -= force;
        }
    }
}

int RoRWorld::FullPhysicsActor() const
{
    for (int i = 0; i < GetActorCount(); ++i)
    {
        const auto& a = m_actors[i];
        if (a && a->ar_state == ActorState::LOCAL_SIMULATED && a->RequiresFullPhysics())
            return i;
    }
    return -1;
}

int RoRWorld::SleepingCount() const
{
    int n = 0;
    for (auto& a : m_actors) if (a && a->parked.sleeping) ++n;
    return n;
}

void RoRWorld::WakeParkedActors()
{
    for (auto& a : m_actors) if (a) a->WakeParked();
}

// Only called for isolated components, after swept bounds and attachments have
// been checked. The sleeping car remains in broad phase with its full geometry.
bool RoRWorld::CanSkipParked(int index, float seconds)
{
    auto& a = *m_actors[index];
    auto& park = a.parked;
    const auto wake = [&a] { a.WakeParked(); return false; };
    if (index == m_active_actor_idx || a.m_traffic || !a.ar_parking_brake || !a.ar_engine ||
        a.IsEngineRunning() || a.IsStarterActive() || a.ar_num_wheels < 3 || a.RequiresFullPhysics() ||
        a.ar_fire_intensity > 0 || a.ar_fire_risk > 0 || a.ar_fire_burn_rem > 0 || a.ar_exploded ||
        a.ar_in_water || (m_has_water && a.ar_bounding_box.getMinimum().y <= m_water_line + .1f) ||
        a.m_user_throttle > .001f || a.m_user_brake > .001f || a.ar_blinker_mode || a.ar_beacons_on ||
        std::abs(a.ar_hydro_dir_command) > .001f || (m_node_grab.active && m_node_grab.actorIdx == index) ||
        !m_collisions || m_collisions->snowField().active() || seconds > .051f)
        return wake();
    for (const auto& t : m_tethers)
        if (t.active && !t.broken && (t.actorA == index || t.actorB == index)) return wake();
    for (const auto& l : m_coupler_locks)
        if ((l.armed || l.locked) && (l.actorA == index || l.actorB == index)) return wake();
    for (const auto& h : m_hook_locks)
        if (h.actorA == index || h.actorB == index) return wake();
    if (a.HasMovingParts()) return wake();
    if (a.GetSpeedMs() > .045f || a.GetUp().y < .98f) return wake();
    // A settled soft tyre can have individual tread nodes oscillating at 1 m/s.
    // Reject chassis motion independently and bound the whole rig's RMS speed.
    float motion = 0;
    for (int n = 0; n < a.ar_num_nodes; ++n)
    {
        const auto& node = a.ar_nodes[n];
        const float v2 = node.Velocity.squaredLength();
        if (v2 > (node.nd_tyre_node || node.nd_rim_node ? 4.f : .81f)) return wake();
        motion += v2;
    }
    if (motion > .0225f * a.ar_num_nodes) return wake();

    // Check support under every tyre, including removable collision boxes.
    // A material/terrain rebuild also explicitly wakes all cars.
    float supportY = 0;
    for (int i = 0; i < a.ar_num_wheels; ++i)
    {
        const auto& w = a.ar_wheels[i];
        if (w.wh_is_detached || !w.wh_axis_node_0 || !w.wh_axis_node_1 ||
            std::abs(w.wh_speed) > .15f || (i < int(a.ar_wheel_punctured.size()) && a.ar_wheel_punctured[i]))
            return wake();
        const auto hub = .5f * (w.wh_axis_node_0->AbsPosition + w.wh_axis_node_1->AbsPosition);
        Vector3 normal;
        float dist = 0;
        ground_model_t* gm = nullptr;
        if (!m_collisions->raycastDown(hub, -Vector3::UNIT_Y, w.wh_radius + .12f, dist, normal, gm) ||
            normal.y < .9998f || dist < .60f * w.wh_radius) return wake();
        // The one tread node a tyre stands on can leave the ground for a step: 1 cm above it still counts as standing
        bool contact = false;
        for (int k = 0; k < w.wh_num_nodes && !contact; ++k)
            contact = w.wh_nodes[k] && (w.wh_nodes[k]->nd_has_ground_contact || w.wh_nodes[k]->AbsPosition.y < hub.y - dist + .01f);
        if (!contact) return wake();
        if (!i) supportY = hub.y - dist;
        if (std::abs(hub.y - dist - supportY) > .025f ||
            (park.sleeping && std::abs(hub.y - dist - park.supportY) > .025f)) return wake();
    }
    const Vector3 pos = a.ar_nodes[0].AbsPosition;
    if (!park.quietSeconds || (pos - park.anchor).squaredLength() > .0004f)
    {
        park.anchor = pos;
        park.quietSeconds = 0;
        park.supportY = supportY;
        park.sleeping = false;
    }
    if (!park.sleeping)
    {
        park.quietSeconds += seconds;
        park.sleeping = park.quietSeconds >= 1.0f;
    }
    return park.sleeping;
}

void RoRWorld::RefreshEffectiveStepDt()
{
    const bool forceFull = FullPhysicsActor() >= 0;
    if (forceFull != m_force_full_physics) WakeParkedActors();
    m_force_full_physics = forceFull;
    m_step_dt = (m_physics_detail == 0 || m_force_full_physics) ? PHYSICS_DT : (1.0f / 120.0f);
}

bool RoRWorld::RepairActorInPlaceStep(int actorIdx, float dtSec)
{
    Actor* a = GetActorAt(actorIdx);
    if (!a || a->ar_state != ActorState::LOCAL_SIMULATED) return false;
    a->WakeParked();
    return a->RepairInPlaceStep(dtSec);
}

void RoRWorld::SetPhysicsDetail(int level)
{
    // Two clear modes: 0 = FULL (2000 Hz authentic soft-body), 1 = LITE (120 Hz rigid-body + raycast drift + minimal damage).
    // Legacy saved values 1..4 map cleanly to LITE (1).
    const int next = (level > 0) ? 1 : 0;
    if (next != m_physics_detail)
    {
        WakeParkedActors();
        m_accumulator = 0.0;
    }
    m_physics_detail = next;
    RefreshEffectiveStepDt();
    const bool useLite = (m_physics_detail != 0) && !m_force_full_physics;
    for (auto& act : m_actors)
    {
        if (act && act->ar_state == ActorState::LOCAL_SIMULATED)
            act->SetPhysicsStep(m_step_dt, useLite, useLite);
    }
}

void RoRWorld::StepFrame(float frameDeltaSeconds)
{
    if (m_actors.empty() || m_world_paused)
    {
        m_last_substep_count = 0;
        m_physics_step_time_ms = 0.0;
        m_substep_time_us = 0.0;
        if (!m_world_paused) StepSnowmen(Math::Clamp(frameDeltaSeconds, 0.0f, 0.05f));
        return;
    }

    RefreshEffectiveStepDt();
    // Clamp frame delta to max 50 ms (100 substeps) to prevent simulation spiral of death on mobile
    float clampedDelta = Math::Clamp(frameDeltaSeconds, 0.0f, 0.05f);
    m_accumulator += clampedDelta;

    int numSteps = static_cast<int>(m_accumulator / m_step_dt);
    if (numSteps <= 0)
    {
        m_last_substep_count = 0;
        m_physics_step_time_ms = 0.0;
        return;
    }
    m_accumulator -= static_cast<double>(numSteps) * m_step_dt;
    RunSubsteps(numSteps);
}

void RoRWorld::StepExactSubsteps(int numSteps)
{
    if (numSteps <= 0 || m_actors.empty()) return;
    RefreshEffectiveStepDt();
    if (m_step_dt == PHYSICS_DT) { RunSubsteps(numSteps); return; }
    m_accumulator += static_cast<double>(numSteps) * PHYSICS_DT;
    const int steps = static_cast<int>(m_accumulator / m_step_dt);
    m_accumulator -= static_cast<double>(steps) * m_step_dt;
    RunSubsteps(steps);
}

void RoRWorld::RunSubsteps(int numSteps)
{
    if (m_actors.empty() || numSteps <= 0) return;

    auto t0 = std::chrono::steady_clock::now();
    RefreshEffectiveStepDt();
    const int nActors = static_cast<int>(m_actors.size());
    const float batchTime = static_cast<float>(numSteps) * m_step_dt;

    FeelWeather(batchTime);

    // Traffic cars hit during the last LITE batch become soft bodies now (before SetPhysicsStep
    // below captures their rigid body from the node positions).
    for (int i = 0; i < nActors; ++i)
    {
        Actor* ta = m_actors[i].get();
        if (ta->m_traffic && ta->m_traffic_wake_pending)
        {
            ta->m_traffic_wake_pending = false;
            if (ta->ar_state == ActorState::NETWORKED_OK)
            {
                ta->TrafficWake();
                std::lock_guard<std::mutex> lk(m_traffic_mutex);
                m_traffic_wake_events.push_back(i);
            }
        }
    }

    // Auto-latch armed couplers & auto-lock hooks in range, and sync brakes/lights from trucks to coupled trailer chains
    UpdateArmedCouplersAndTrailerSync();
    UpdateAutoLockHooks(batchTime);

    // Partition actors into connected components of potentially colliding or coupled pairs (nActors <= MAX_WORLD_ACTORS).
    // Independent vehicles AND separate crash/road-train clusters run in parallel across CPU cores with
    // ONE single thread-pool dispatch per frame — zero per-substep futex overhead and 100% bit-exact physics!
    int parent[MAX_WORLD_ACTORS];
    float actorSpeed[MAX_WORLD_ACTORS];
    for (int i = 0; i < nActors; ++i)
    {
        parent[i] = i;
        actorSpeed[i] = m_actors[i]->GetSpeedMs();
        if (m_actors[i]->ar_state == ActorState::LOCAL_SIMULATED)
        {
            const bool useLite = (m_physics_detail != 0) && !m_force_full_physics;
            m_actors[i]->SetPhysicsStep(m_step_dt, useLite, useLite);
            const float pad = std::max(actorSpeed[i] * 1.5f, 15.0f) * batchTime + 0.75f;
            const Vector3 aMin = m_actors[i]->ar_bounding_box.getMinimum();
            const Vector3 aMax = m_actors[i]->ar_bounding_box.getMaximum();
            AxisAlignedBox safeBox(
                Vector3(aMin.x - pad, aMin.y - pad, aMin.z - pad),
                Vector3(aMax.x + pad, aMax.y + pad, aMax.z + pad));
            float staticMaxY = -1e30f;
            const bool hasStatic = (m_collisions != nullptr) && m_collisions->getStaticCollisionInfoInBox(safeBox, staticMaxY);
            m_actors[i]->SetStaticBroadphase(safeBox, !hasStatic, hasStatic ? staticMaxY : -1e30f);
        }
        else
        {
            m_actors[i]->SetPhysicsStep(m_step_dt, false, false);
        }
    }
    auto findRoot = [&](int x) {
        while (parent[x] != x) { parent[x] = parent[parent[x]]; x = parent[x]; }
        return x;
    };

    if (nActors > 1)
    {
        for (const auto& lk : m_coupler_locks)
        {
            if (lk.locked && lk.actorA >= 0 && lk.actorA < nActors && lk.actorB >= 0 && lk.actorB < nActors)
            {
                int ri = findRoot(lk.actorA);
                int rj = findRoot(lk.actorB);
                if (ri != rj) parent[rj] = ri;
            }
        }
        for (const auto& t : m_tethers)
        {
            if (t.active && !t.broken && t.actorA >= 0 && t.actorA < nActors && t.actorB >= 0 && t.actorB < nActors)
            {
                int ri = findRoot(t.actorA);
                int rj = findRoot(t.actorB);
                if (ri != rj) parent[rj] = ri;
            }
        }
        for (const auto& lk : m_hook_locks)
        {
            if (lk.state >= 1 && lk.actorA >= 0 && lk.actorA < nActors && lk.actorB >= 0 && lk.actorB < nActors)
            {
                int ri = findRoot(lk.actorA);
                int rj = findRoot(lk.actorB);
                if (ri != rj) parent[rj] = ri;
            }
        }
        const float batchTime = static_cast<float>(numSteps) * m_step_dt;
        for (int i = 0; i < nActors; ++i)
        {
            const Vector3 iMin = m_actors[i]->ar_bounding_box.getMinimum();
            const Vector3 iMax = m_actors[i]->ar_bounding_box.getMaximum();
            for (int j = i + 1; j < nActors; ++j)
            {
                if (m_actors[i]->m_traffic_ghost || m_actors[j]->m_traffic_ghost)
                    continue;
                const float pad = (actorSpeed[i] + actorSpeed[j]) * batchTime + 0.35f;
                const Vector3 bMin = m_actors[j]->ar_bounding_box.getMinimum();
                const Vector3 bMax = m_actors[j]->ar_bounding_box.getMaximum();
                if (iMax.x + pad >= bMin.x && iMin.x - pad <= bMax.x &&
                    iMax.y + pad >= bMin.y && iMin.y - pad <= bMax.y &&
                    iMax.z + pad >= bMin.z && iMin.z - pad <= bMax.z)
                {
                    int ri = findRoot(i);
                    int rj = findRoot(j);
                    if (ri != rj) parent[rj] = ri;
                }
            }
        }
    }

    int compCount = 0;
    int compIds[MAX_WORLD_ACTORS][MAX_WORLD_ACTORS];
    int compSize[MAX_WORLD_ACTORS] = {};
    int rootToComp[MAX_WORLD_ACTORS];
    for (int i = 0; i < nActors; ++i) rootToComp[i] = -1;
    for (int i = 0; i < nActors; ++i)
    {
        int r = findRoot(i);
        int ci = rootToComp[r];
        if (ci < 0)
        {
            ci = compCount++;
            rootToComp[r] = ci;
        }
        compIds[ci][compSize[ci]++] = i;
    }

    int activeCompList[MAX_WORLD_ACTORS];
    int activeCompCount = 0;
    for (int ci = 0; ci < compCount; ++ci)
    {
        // Never skip an actor sharing a swept component, even on the first
        // frame of an impact. Static pins are checked by CanSkipParked.
        if (compSize[ci] == 1)
        {
            const int id = compIds[ci][0];
            Actor& a = *m_actors[id];
            if (a.ar_state == ActorState::LOCAL_SIMULATED && CanSkipParked(id, batchTime))
                continue;
            if (a.ar_state != ActorState::LOCAL_SIMULATED) a.WakeParked();
        }
        else
            for (int k = 0; k < compSize[ci]; ++k) m_actors[compIds[ci][k]]->WakeParked();
        bool hasLocal = false;
        for (int k = 0; k < compSize[ci]; ++k)
        {
            if (m_actors[compIds[ci][k]]->ar_state == ActorState::LOCAL_SIMULATED)
            {
                hasLocal = true;
                break;
            }
        }
        if (hasLocal)
            activeCompList[activeCompCount++] = ci;
    }

    const int updateInterval = std::max(1, static_cast<int>(std::lround(33.f * PHYSICS_DT / m_step_dt)));
    const float waterBaseTime = m_water_time;
    m_water_time += m_step_dt * static_cast<float>(numSteps);

    DispatchParallel(activeCompCount, [&](int activeIdx) {
        const int ci = activeCompList[activeIdx];
        const int sz = compSize[ci];
        if (sz == 1)
        {
            Actor* act = m_actors[compIds[ci][0]].get();
            const bool hasGrab = m_node_grab.active && m_node_grab.actorIdx == compIds[ci][0];
            bool hasWorldTether = false;
            for (const auto& t : m_tethers)
            {
                if (t.active && !t.broken && t.actorA == compIds[ci][0] && t.actorB < 0)
                {
                    hasWorldTether = true;
                    break;
                }
            }
            int subCounter = 0;
            for (int s = 0; s < numSteps; ++s)
            {
                subCounter++;
                const bool doUpdate = (subCounter >= updateInterval) || (s == numSteps - 1);
                act->StepPhysics(m_collisions.get(), m_gravity, doUpdate, subCounter,
                    m_has_water, m_water_line, waterBaseTime + m_step_dt * static_cast<float>(s));
                if (hasGrab)
                    CalcNodeGrabForceForActors(compIds[ci], sz);
                if (!m_snowmen.Pushes().empty()) PushBySnow(compIds[ci][0]);
                if (hasWorldTether)
                    CalcTethersForActors(compIds[ci], sz);
                if (!m_hook_locks.empty())
                    CalcHooksForActors(compIds[ci], sz);
                if (doUpdate) subCounter = 0;
            }
        }
        else
        {
            struct CompImpactRec
            {
                int sourceActor = -1;
                Vector3 impulse = Vector3::ZERO;
                Vector3 weightedPos = Vector3::ZERO;
                float weightSum = 0.0f;
                float maxClosingSpeed = 0.0f;
                float attackerMass = 1500.0f;
                int hitCount = 0;
            };
            CompImpactRec compImpacts[MAX_WORLD_ACTORS];

            int subCounter = 0;
            for (int s = 0; s < numSteps; ++s)
            {
                subCounter++;
                const bool doUpdate = (subCounter >= updateInterval) || (s == numSteps - 1);
                const float wt = waterBaseTime + m_step_dt * static_cast<float>(s);
                for (int k = 0; k < sz; ++k)
                    m_actors[compIds[ci][k]]->StepPhysics(m_collisions.get(), m_gravity, doUpdate, subCounter,
                        m_has_water, m_water_line, wt);

                CalcCouplerLocksForActors(compIds[ci], sz);
                if (!m_hook_locks.empty())
                    CalcHooksForActors(compIds[ci], sz);
                if (!m_tethers.empty())
                    CalcTethersForActors(compIds[ci], sz);
                if (m_node_grab.active)
                    CalcNodeGrabForceForActors(compIds[ci], sz);
                if (!m_snowmen.Pushes().empty())
                    for (int k = 0; k < sz; ++k) PushBySnow(compIds[ci][k]);

                for (int ki = 0; ki < sz; ++ki)
                {
                    const int idA = compIds[ci][ki];
                    Actor& a = *m_actors[idA];
                    for (int kj = ki + 1; kj < sz; ++kj)
                    {
                        const int idB = compIds[ci][kj];
                        Actor& b = *m_actors[idB];
                        if (!a.ar_bounding_box.intersects(b.ar_bounding_box))
                            continue;
                        if (a.m_traffic_ghost || b.m_traffic_ghost)
                            continue;
                        // Upstream `collisionboxes`: when defined, only the listed node groups' boxes can start a contact pair
                        if ((a.HasCollisionBoxes() || b.HasCollisionBoxes()) && !Actor::CheckCollAabbIntersect(a, b))
                            continue;
                        // Directly coupled truck/trailer pairs: like upstream PointColDetector for linked actors, only
                        // contacter nodes (wheels, "contacters" section) collide, so the 5th-wheel / drawbar saddle rests on
                        // its joint instead of fighting the tractor's rear cab, while a jackknifed trailer still hits it.
                        bool directlyCoupled = false;
                        for (const auto& lk : m_coupler_locks)
                        {
                            if (lk.locked && ((lk.actorA == idA && lk.actorB == idB) || (lk.actorA == idB && lk.actorB == idA)) && !lk.failed)
                            {
                                directlyCoupled = true;
                                break;
                            }
                        }
                        const bool isPropPair = (a.ar_driveable == NOT_DRIVEABLE && a.ar_num_wheels == 0) ||
                                                (b.ar_driveable == NOT_DRIVEABLE && b.ar_num_wheels == 0);
                        const bool cargo = isPropPair && !a.HasEngine() && !b.HasEngine();
                        auto margin = [cargo, isPropPair](float range) {
                            if (cargo) return std::clamp(range, 0.022f, 0.032f);
                            return isPropPair ? std::max(range, 0.045f) : range;
                        };
                        const float interRangeB = margin(b.ar_collision_range);
                        const float interRangeA = margin(a.ar_collision_range);
                        const bool aLocal = (a.ar_state == ActorState::LOCAL_SIMULATED);
                        const bool bLocal = (b.ar_state == ActorState::LOCAL_SIMULATED);
                        const bool aNet = (a.ar_state == ActorState::NETWORKED_OK);
                        const bool bNet = (b.ar_state == ActorState::NETWORKED_OK);
                        const bool recordToB = aLocal && bNet;
                        const bool recordToA = bLocal && aNet;

                        if (aLocal && a.IsLitePhysicsActive() && !directlyCoupled)
                        {
                            InterActorImpactAccum liteImp;
                            a.ResolveLiteInterActorCollision(b, m_step_dt, recordToB ? &liteImp : nullptr);
                            if (recordToB && liteImp.hitCount > 0 && idB >= 0 && idB < MAX_WORLD_ACTORS)
                            {
                                auto& rec = compImpacts[idB];
                                rec.sourceActor = idA;
                                rec.impulse += liteImp.impulseToOther;
                                rec.weightedPos += liteImp.weightedPos;
                                rec.weightSum += liteImp.weightSum;
                                rec.maxClosingSpeed = std::max(rec.maxClosingSpeed, liteImp.maxClosingSpeed);
                                rec.attackerMass = std::max(350.0f, a.ar_total_mass);
                                rec.hitCount += liteImp.hitCount;
                            }
                        }
                        if (bLocal && b.IsLitePhysicsActive() && !directlyCoupled)
                        {
                            InterActorImpactAccum liteImp;
                            b.ResolveLiteInterActorCollision(a, m_step_dt, recordToA ? &liteImp : nullptr);
                            if (recordToA && liteImp.hitCount > 0 && idA >= 0 && idA < MAX_WORLD_ACTORS)
                            {
                                auto& rec = compImpacts[idA];
                                rec.sourceActor = idB;
                                rec.impulse += liteImp.impulseToOther;
                                rec.weightedPos += liteImp.weightedPos;
                                rec.weightSum += liteImp.weightSum;
                                rec.maxClosingSpeed = std::max(rec.maxClosingSpeed, liteImp.maxClosingSpeed);
                                rec.attackerMass = std::max(350.0f, b.ar_total_mass);
                                rec.hitCount += liteImp.hitCount;
                            }
                        }
                        const bool aSoft = aLocal && !a.IsLitePhysicsActive();
                        const bool bSoft = bLocal && !b.IsLitePhysicsActive();
                        if (aSoft || bSoft)
                        {
                            // Upstream PointColDetector::UpdateInterPoint (lines 63-75):
                            // On high relative speed (> 4 m/s), wake all collcabs immediately for full 2000 Hz precision!
                            // Skip counters are per directed pair: B's triangles vs A's nodes, A's vs B's.
                            collcab_rate_t* rateB = m_full_inter_checks ? nullptr : b.InterCollcabRatesFor(a, directlyCoupled);
                            collcab_rate_t* rateA = m_full_inter_checks ? nullptr : a.InterCollcabRatesFor(b, directlyCoupled);
                            if (cargo) rateA = rateB = nullptr;
                            if (a.ar_num_nodes > 0 && b.ar_num_nodes > 0 &&
                                a.ar_nodes[0].Velocity.squaredDistance(b.ar_nodes[0].Velocity) > 16.0f)
                            {
                                for (int ci2 = 0; rateA && ci2 < a.ar_num_collcabs; ++ci2)
                                    rateA[ci2].rate = 0;
                                for (int ci2 = 0; rateB && ci2 < b.ar_num_collcabs; ++ci2)
                                    rateB[ci2].rate = 0;
                            }
                            InterActorImpactAccum impAB, impBA;
                            ResolveInterActorCollisions(
                                m_step_dt,
                                a.ar_nodes, a.ar_num_nodes,
                                a.ar_bounding_box, b.ar_bounding_box,
                                b.ar_num_collcabs, b.ar_collcabs, b.ar_cabs, b.ar_nodes,
                                interRangeB, b.ar_submesh_ground_model,
                                aSoft, bSoft,
                                &impAB,
                                &a.ar_node_to_node_connections,
                                rateB,
                                directlyCoupled, cargo, b.ar_cab_rest_max_edge);
                            ResolveInterActorCollisions(
                                m_step_dt,
                                b.ar_nodes, b.ar_num_nodes,
                                b.ar_bounding_box, a.ar_bounding_box,
                                a.ar_num_collcabs, a.ar_collcabs, a.ar_cabs, a.ar_nodes,
                                interRangeA, a.ar_submesh_ground_model,
                                bSoft, aSoft,
                                &impBA,
                                &b.ar_node_to_node_connections,
                                rateA,
                                directlyCoupled, cargo, a.ar_cab_rest_max_edge);
                            // Stamp EXACT 3D contact scratches & emit paint/glass/spark crash debris onto BOTH vehicles!
                            auto applyCarContacts = [](Actor& hitAct, Actor& otherAct, const InterActorImpactAccum& imp, bool hitSoft, bool otherSoft) {
                                for (int si = 0; si < imp.scrapeCount; ++si)
                                {
                                    const auto& sc = imp.scrapes[si];
                                    const float rad = Math::Clamp(0.20f + sc.relSpeed * 0.015f, 0.20f, 0.36f);
                                    if (hitSoft)
                                        hitAct.RecordLocalScrape(sc.hitNodeIdx, sc.pos, sc.relVel, sc.intensity, rad);
                                    if (otherSoft)
                                        otherAct.RecordLocalScrape(NODENUM_INVALID, sc.pos, -sc.relVel, sc.intensity, rad);
                                    if (sc.relSpeed > 2.6f || sc.newlyDamaged)
                                    {
                                        const float spInt = Math::Clamp((sc.relSpeed - 2.0f) * 0.11f, 0.22f, 1.0f);
                                        const uint8_t kind = sc.newlyDamaged ? 2u : ((sc.relSpeed > 5.2f) ? 0u : 1u);
                                        if (hitSoft && hitAct.ar_spark_events.size() < 20)
                                            hitAct.ar_spark_events.push_back({sc.pos, sc.relVel, spInt, kind});
                                        if (otherSoft && otherAct.ar_spark_events.size() < 20)
                                            otherAct.ar_spark_events.push_back({sc.pos, -sc.relVel, spInt * 0.90f, kind});
                                    }
                                }
                            };
                            if (impAB.scrapeCount > 0) applyCarContacts(a, b, impAB, aSoft, bSoft);
                            if (impBA.scrapeCount > 0) applyCarContacts(b, a, impBA, bSoft, aSoft);
                            if (recordToB && (impAB.hitCount > 0 || impBA.hitCount > 0) && idB >= 0 && idB < MAX_WORLD_ACTORS)
                            {
                                auto& rec = compImpacts[idB];
                                rec.sourceActor = idA;
                                rec.impulse += impAB.impulseToOther + impBA.impulseToHit;
                                rec.weightedPos += impAB.weightedPos + impBA.weightedPos;
                                rec.weightSum += impAB.weightSum + impBA.weightSum;
                                rec.maxClosingSpeed = std::max(rec.maxClosingSpeed, std::max(impAB.maxClosingSpeed, impBA.maxClosingSpeed));
                                rec.attackerMass = std::max(350.0f, a.ar_total_mass);
                                rec.hitCount += impAB.hitCount + impBA.hitCount;
                            }
                            else if (recordToA && (impAB.hitCount > 0 || impBA.hitCount > 0) && idA >= 0 && idA < MAX_WORLD_ACTORS)
                            {
                                auto& rec = compImpacts[idA];
                                rec.sourceActor = idB;
                                rec.impulse += impAB.impulseToHit + impBA.impulseToOther;
                                rec.weightedPos += impAB.weightedPos + impBA.weightedPos;
                                rec.weightSum += impAB.weightSum + impBA.weightSum;
                                rec.maxClosingSpeed = std::max(rec.maxClosingSpeed, std::max(impAB.maxClosingSpeed, impBA.maxClosingSpeed));
                                rec.attackerMass = std::max(350.0f, b.ar_total_mass);
                                rec.hitCount += impAB.hitCount + impBA.hitCount;
                            }
                        }
                    }
                }
                // Traffic: a kinematic car that got hit wakes up as a real soft body. At the full
                // 2000 Hz step it can switch right away; at the LITE step its rigid body has to be
                // captured first, which happens at the start of the next batch.
                for (int k = 0; k < sz; ++k)
                {
                    const int tid = compIds[ci][k];
                    Actor& ta = *m_actors[tid];
                    if (!ta.m_traffic || ta.ar_state != ActorState::NETWORKED_OK || ta.m_traffic_wake_pending)
                        continue;
                    if (compImpacts[tid].hitCount <= 0)
                        continue;
                    if (m_step_dt == PHYSICS_DT)
                    {
                        ta.TrafficWake();
                        std::lock_guard<std::mutex> lk(m_traffic_mutex);
                        m_traffic_wake_events.push_back(tid);
                    }
                    else
                    {
                        ta.m_traffic_wake_pending = true;
                    }
                }
                if (doUpdate) subCounter = 0;
            }

            // Flush accumulated local->remote crash impulses for multiplayer relay
            for (int tid = 0; tid < MAX_WORLD_ACTORS; ++tid)
            {
                const auto& rec = compImpacts[tid];
                if (tid < static_cast<int>(m_actors.size()) && m_actors[tid] && m_actors[tid]->m_traffic)
                    continue;
                if (rec.hitCount > 0 && rec.weightSum > 350.0f && rec.maxClosingSpeed > 2.0f && rec.impulse.squaredLength() > 40000.0f)
                {
                    PendingNetImpact ev;
                    ev.sourceActorIdx = rec.sourceActor;
                    ev.targetActorIdx = tid;
                    ev.worldPos = rec.weightedPos / rec.weightSum;
                    ev.impulse = rec.impulse;
                    ev.impactSpeed = rec.maxClosingSpeed;
                    ev.attackerMass = rec.attackerMass;
                    std::lock_guard<std::mutex> lk(m_net_impact_mutex);
                    if (m_pending_net_impacts.size() < 16)
                        m_pending_net_impacts.push_back(ev);
                }
            }
        }
    });
    // A worker only marks its own link. Remove it here, after the component
    // jobs finish. A runaway trailer coasts, with its jack still retracted.
    for (auto it = m_coupler_locks.begin(); it != m_coupler_locks.end(); )
    {
        if (!it->failed) { ++it; continue; }
        const int a = it->actorA, b = it->actorB;
        it = m_coupler_locks.erase(it);
        for (int id : {a, b})
        {
            auto* tr = GetActorAt(id);
            if (!tr || tr->HasEngine() || IsActorCoupled(id)) continue;
            tr->ar_trailer_has_power = tr->ar_trailer_reverse_light = false;
            tr->ar_headlights_on = tr->ar_fog_lights_on = tr->ar_blinker_phase = false;
            tr->ar_blinker_mode = 0;
            tr->ar_brake = 0.f;
            tr->SetParkingBrake(false);
        }
    }
    // Prune any hooks broken by overload during parallel substeps (thread-safe on main thread)
    for (auto it = m_hook_locks.begin(); it != m_hook_locks.end(); )
    {
        if (it->state == 0 && it->timer <= 0.0f) it = m_hook_locks.erase(it);
        else ++it;
    }

    if (!m_loose_plates.empty() && batchTime > 0.0f)
    {
        const TerrainHeightQuery* ground = m_use_custom_terrain
            ? static_cast<const TerrainHeightQuery*>(&m_custom_terrain)
            : static_cast<const TerrainHeightQuery*>(&m_terrain);
        m_loose_plates.erase(std::remove_if(m_loose_plates.begin(), m_loose_plates.end(), [&](const LoosePlate& p) {
            return std::none_of(m_actors.begin(), m_actors.end(), [&](const auto& a) { return a && a->ar_instance_id == p.owner; });
        }), m_loose_plates.end());
        const LoosePlate* held = GrabbedPlate();
        for (LoosePlate& p : m_loose_plates)
        {
            p.held = &p == held ? (PlateNode(0, 0) - m_node_grab.nodeIdx) % 4 : -1;
            p.target = m_node_grab.targetPos;
            p.strength = m_node_grab.strength;
            p.Step(m_actors, ground, m_collisions.get(), m_gravity, batchTime);
        }
    }

    StepSnowmen(batchTime);

    // Mud and snow that stick to the vehicles
    const bool snowing = m_weather.snow > 0.f && m_winter;
    const bool dirtyPlace = m_collisions->isMudSoft() || m_collisions->snowField().active() || snowing;
    const bool pools = !m_winter && (m_collisions->hasMudWater() || m_weather.puddles > 0.f);
    for (auto& a : m_actors)
    {
        if (a && a->ar_wash > 0.f) a->ar_wash = std::max(0.f, a->ar_wash - batchTime);
        if (!a || a->m_traffic) continue;
        const BodyDirt::Surroundings around{ m_collisions.get(), m_has_water, m_winter, m_water_line, m_weather.rain * a->ar_open_sky, snowing ? m_weather.snow * a->ar_open_sky : 0.f,
                                             m_winter ? 0.f : m_collisions->weather().wet, a->ar_wash > 0.f ? 1.f : 0.f };
        // At speed a puddle is over sooner than the next look at the dirt.
        if (pools || (m_has_water && a->ar_in_water))
        {
            if (!a->ar_dirt && BodyDirt::Splashes(*a, around)) a->ar_dirt = std::make_shared<BodyDirt>(*a);
            if (a->ar_dirt) a->ar_dirt->Wade(*a, around, batchTime);
        }
        if (!dirtyPlace && !a->ar_dirt) continue;
        a->ar_dirt_wait += batchTime;
        if (a->ar_dirt_wait < BodyDirt::INTERVAL) continue;
        if (!a->ar_dirt) a->ar_dirt = std::make_shared<BodyDirt>(*a);
        a->ar_dirt->Step(*a, around, a->ar_dirt_wait);
        a->ar_dirt_wait = 0.f;
        a->ar_dirt->ShadeLamps(*a, a->ar_dirt->Shown().get());
        if (!dirtyPlace && a->ar_dirt->Clean() && !a->ar_dirt->Pending()) a->ar_dirt.reset();
    }
    // Their windscreens and wipers
    for (auto& a : m_actors)
    {
        if (!a || !a->ar_windscreen) continue;
        Windscreen::Air air;
        air.rain = std::max(m_weather.rain * a->ar_open_sky, a->ar_wash > 0.f ? 0.9f : 0.f);
        air.snow = snowing ? m_weather.snow * a->ar_open_sky : 0.f;
        const int fits = air.rain > 0.75f ? Windscreen::FAST : air.rain > 0.02f || air.snow > 0.1f ? Windscreen::SLOW : Windscreen::OFF;
        if (a->m_traffic)
        {
            // No two cars wipe in step.
            const float pace = 0.90f + 0.02f * static_cast<float>(static_cast<uint32_t>(a->ar_instance_id) * 7u % 11u);
            a->ar_windscreen->SetMode(fits);
            a->ar_windscreen->Swing(batchTime * pace);
            continue;
        }
        air.speed = std::max(0.f, a->GetDirection().dotProduct(a->ar_nodes[0].Velocity));
        const auto& box = a->ar_bounding_box;
        air.under = m_has_water && m_water_line > box.getMaximum().y - 0.3f;
        // The switch of a remote driver is not sent: theirs do what the weather asks for.
        if (a->IsNetworked()) a->ar_windscreen->SetMode(fits);
        a->ar_windscreen->Step(*a, air, a->HasIgnitionContact() || a->IsNetworked(), batchTime);
    }

    if (batchTime > 0.f)
        for (int i = 0; i < GetActorCount(); ++i)
            if (auto* a = GetActorAt(i); a && !a->ar_occupants.airbags.modules.empty())
                StepAirbags(*a, i, m_dummies, batchTime);

    // Step Crash-Test Dummies ONCE per exact simulation batch (0.000 mm lag while seated, 120 Hz Verlet when crashed/rolled/ejected!)
    if (!m_dummies.empty() && batchTime > 0.0f)
    {
        const TerrainHeightQuery* activeTerrain = m_use_custom_terrain
            ? static_cast<const TerrainHeightQuery*>(&m_custom_terrain)
            : static_cast<const TerrainHeightQuery*>(&m_terrain);
        for (auto& d : m_dummies)
        {
            const Actor* host = GetActorAt(d.actorIdx);
            StepCrashDummy(d, host, m_actors, activeTerrain, m_collisions.get(), m_gravity, batchTime);
        }
    }
    auto t1 = std::chrono::steady_clock::now();

    double totalUs = std::chrono::duration<double, std::micro>(t1 - t0).count();
    m_physics_step_time_ms = totalUs * 0.001;
    m_substep_time_us = totalUs / static_cast<double>(numSteps);
    m_last_substep_count = numSteps;
    m_clock += double(m_step_dt) * numSteps;
}

void RoRWorld::UpdateAllFlexBodiesParallel(const std::vector<FlexRenderOptions>& options)
{
    const int nActors = static_cast<int>(m_actors.size());
    if (nActors <= 0) return;
    DispatchParallel(nActors, [&](int ai) {
        const auto* opt = static_cast<size_t>(ai) < options.size() ? &options[ai] : nullptr;
        if ((!opt || !opt->skip) && m_actors[ai] && m_actors[ai]->HasFlexBodies())
            m_actors[ai]->UpdateFlexBodies(opt);
    });
}

void RoRWorld::BuildDeformableBodyTriangles(std::vector<RenderVertex>& outVerts, int actorIdx, bool texturedOnly) const
{
    outVerts.clear();
    const Actor* actor = (actorIdx < 0) ? GetActor() : GetActorAt(actorIdx);
    if (!actor) return;

    const auto& tris = actor->ar_submesh_tris;
    const node_t* nodes = actor->ar_nodes;
    if (!nodes) return;

    if (!tris.empty())
    {
        outVerts.reserve(tris.size() * 6);
        for (const auto& t : tris)
        {
            if (texturedOnly && !t.has_texcoords) continue;
            const Vector3& p0 = nodes[t.nodes[0]].AbsPosition;
            const Vector3& p1 = nodes[t.nodes[1]].AbsPosition;
            const Vector3& p2 = nodes[t.nodes[2]].AbsPosition;
            if (!std::isfinite(p0.x) || !std::isfinite(p0.y) || !std::isfinite(p0.z) ||
                !std::isfinite(p1.x) || !std::isfinite(p1.y) || !std::isfinite(p1.z) ||
                !std::isfinite(p2.x) || !std::isfinite(p2.y) || !std::isfinite(p2.z))
                continue;
            // Anti-spike torn-triangle guard for submesh/cab mod vehicles (e.g. exploded panels separating!)
            if (t.rest_max_edge > 1e-4f)
            {
                const float lim = std::max(t.rest_max_edge * 2.15f, t.rest_max_edge + 0.34f);
                const float limSq = lim * lim;
                if (p0.squaredDistance(p1) > limSq ||
                    p1.squaredDistance(p2) > limSq ||
                    p2.squaredDistance(p0) > limSq)
                    continue;
            }
            Vector3 n = (p1 - p0).crossProduct(p2 - p0).normalisedCopy();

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

void RoRWorld::BuildDeformableWheelTriangles(std::vector<RenderVertex>& outVerts, int actorIdx, bool skipMeshWheels) const
{
    outVerts.clear();
    const Actor* actor = (actorIdx < 0) ? GetActor() : GetActorAt(actorIdx);
    if (!actor) return;

    for (int w = 0; w < actor->ar_num_wheels; ++w)
    {
        if (skipMeshWheels && std::any_of(actor->ar_wheel_visuals.begin(), actor->ar_wheel_visuals.end(),
            [w](const FlexWheelVisual& visual) { return visual.GetWheelIndex() == w; }))
            continue;
        const wheel_t& wh = actor->ar_wheels[w];
        if (wh.wh_num_nodes < 4 || !wh.wh_axis_node_0 || !wh.wh_axis_node_1) continue;

        int numRays = wh.wh_num_nodes / 2;
        const Vector3& ax0 = wh.wh_axis_node_0->AbsPosition;
        const Vector3& ax1 = wh.wh_axis_node_1->AbsPosition;

        const float maxWheelEdge = std::max(wh.wh_radius * 2.6f, 1.4f);
        const float maxWheelEdgeSq = maxWheelEdge * maxWheelEdge;
        auto pushTri = [&](const Vector3& a, const Vector3& b, const Vector3& c, float cr, float cg, float cb)
        {
            if (a.squaredDistance(b) > maxWheelEdgeSq ||
                b.squaredDistance(c) > maxWheelEdgeSq ||
                c.squaredDistance(a) > maxWheelEdgeSq)
                return;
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

            pushTri(o0, in0, in1, 0.14f, 0.15f, 0.17f);
            pushTri(o0, in1, o1, 0.14f, 0.15f, 0.17f);
            pushTri(o0, in1, in0, 0.14f, 0.15f, 0.17f);
            pushTri(o0, o1, in1, 0.14f, 0.15f, 0.17f);

            float hubR = (i % 2 == 0) ? 0.34f : 0.44f;
            pushTri(ax0, o0, o1, hubR, hubR + 0.02f, hubR + 0.04f);
            pushTri(ax0, o1, o0, hubR, hubR + 0.02f, hubR + 0.04f);
            pushTri(ax1, in1, in0, hubR, hubR + 0.02f, hubR + 0.04f);
            pushTri(ax1, in0, in1, hubR, hubR + 0.02f, hubR + 0.04f);
        }
    }
}

void RoRWorld::BuildBeamSkeletonLines(std::vector<RenderLineVertex>& outLines, BeamOverlayMode mode, int actorIdx) const
{
    outLines.clear();
    const Actor* actor = (actorIdx < 0) ? GetActor() : GetActorAt(actorIdx);
    if (!actor || mode == BeamOverlayMode::HIDDEN) return;

    std::vector<uint8_t> isCmdBeam(static_cast<size_t>(std::max(0, actor->ar_num_beams)), 0);
    for (int k = 1; k <= MAX_COMMANDS; ++k)
    {
        const auto& cmd = actor->ar_command_key[k];
        for (const auto& cb : cmd.beams)
        {
            if (cb.cmb_beam_index < static_cast<size_t>(actor->ar_num_beams))
                isCmdBeam[cb.cmb_beam_index] = 1;
        }
    }

    auto pushCross = [&](const Vector3& c, float rad, float r, float g, float b)
    {
        outLines.push_back({c.x - rad, c.y, c.z, r, g, b, 1.0f});
        outLines.push_back({c.x + rad, c.y, c.z, r, g, b, 1.0f});
        outLines.push_back({c.x, c.y - rad, c.z, r, g, b, 1.0f});
        outLines.push_back({c.x, c.y + rad, c.z, r, g, b, 1.0f});
        outLines.push_back({c.x, c.y, c.z - rad, r, g, b, 1.0f});
        outLines.push_back({c.x, c.y, c.z + rad, r, g, b, 1.0f});
    };

    outLines.reserve(static_cast<size_t>(actor->ar_num_beams) * 2 + 128);
    for (int i = 0; i < actor->ar_num_beams; ++i)
    {
        const beam_t& b = actor->ar_beams[i];
        if (b.bm_broken || b.bm_disabled || !b.p1 || !b.p2) continue;
        if (b.bm_type == BEAM_VIRTUAL) continue;

        const bool isShock = (b.bounded == SHOCK1 || b.bounded == SHOCK2 || b.bounded == SHOCK3);
        const bool isHydro = (b.bm_type == BEAM_HYDRO);
        const bool isCmd = (isCmdBeam[static_cast<size_t>(i)] != 0);
        const bool isWheel = (b.p1->nd_tyre_node || b.p2->nd_tyre_node || b.p1->nd_rim_node || b.p2->nd_rim_node);

        if (mode == BeamOverlayMode::SHOCKS_AND_HYDROS && !(isShock || isHydro || isCmd))
            continue;

        float r = 0.26f, g = 0.62f, bl = 0.96f;
        if (isShock)
        {
            r = 0.14f; g = 0.96f; bl = 0.36f; // Emerald green suspension shocks
        }
        else if (isHydro)
        {
            r = 0.12f; g = 0.88f; bl = 1.0f;  // Bright cyan steering hydros
        }
        else if (isCmd)
        {
            r = 1.0f; g = 0.60f; bl = 0.14f;  // Vivid orange command actuators (doors/hood/trunk/popups)
        }
        else if (isWheel)
        {
            r = 0.56f; g = 0.66f; bl = 0.98f; // Soft sky-violet wheel rim/tire rays
        }
        else
        {
            // Stress + plastic deformation colormap: cool steel-blue -> yellow yield -> vivid crimson deform
            float ratio = (b.minmaxposnegstress > 1.0f) ? Math::Clamp(std::abs(b.stress) / b.minmaxposnegstress, 0.0f, 1.0f) : 0.0f;
            float defAmt = Math::Clamp(std::fabs(b.L - b.refL) / 0.015f, 0.0f, 1.0f);
            if (defAmt > 0.15f)
            {
                r = 1.0f;
                g = Math::Clamp(0.45f * (1.0f - defAmt), 0.10f, 0.45f);
                bl = 0.12f;
            }
            else if (ratio > 0.25f)
            {
                float t = Math::Clamp((ratio - 0.25f) / 0.75f, 0.0f, 1.0f);
                r = Math::Clamp(0.28f + 0.72f * t, 0.0f, 1.0f);
                g = Math::Clamp(0.68f + 0.24f * t, 0.0f, 1.0f);
                bl = Math::Clamp(0.95f * (1.0f - t), 0.10f, 1.0f);
            }
        }

        const Vector3& p1 = b.p1->AbsPosition;
        const Vector3& p2 = b.p2->AbsPosition;
        outLines.push_back({p1.x, p1.y, p1.z, r, g, bl, 1.0f});
        outLines.push_back({p2.x, p2.y, p2.z, r, g, bl, 1.0f});
    }

    // Center of Mass crosshair (bright gold)
    if (actor->ar_nodes && actor->ar_num_nodes > 0)
    {
        Vector3 com = Vector3::ZERO;
        float totalM = 0.0f;
        for (int ni = 0; ni < actor->ar_num_nodes; ++ni)
        {
            const float m = std::max(0.0f, actor->ar_nodes[ni].mass);
            com += actor->ar_nodes[ni].AbsPosition * m;
            totalM += m;
        }
        if (totalM > 1e-3f)
            pushCross(com / totalM, 0.24f, 1.0f, 0.86f, 0.12f);
    }

    // Wheel axis center markers (bright cyan)
    for (int wi = 0; wi < actor->ar_num_wheels; ++wi)
    {
        const auto& wh = actor->ar_wheels[wi];
        if (!wh.wh_is_detached && wh.wh_axis_node_0 && wh.wh_axis_node_1)
        {
            const Vector3 wc = 0.5f * (wh.wh_axis_node_0->AbsPosition + wh.wh_axis_node_1->AbsPosition);
            pushCross(wc, 0.12f, 0.10f, 0.96f, 1.0f);
        }
    }

    // Cinecam eye markers (bright lime)
    for (NodeNum_t cn : actor->ar_cinecam_nodes)
    {
        if (actor->ar_nodes && cn < actor->ar_num_nodes)
            pushCross(actor->ar_nodes[cn].AbsPosition, 0.10f, 0.35f, 1.0f, 0.45f);
    }
}

void RoRWorld::BuildTerrainTriangles(std::vector<RenderVertex>& outVerts, float minX, float maxX, float minZ, float maxZ, float step) const
{
    outVerts.clear();
    if (m_use_custom_terrain)
    {
        float wx = m_custom_terrain.GetWorldSizeX();
        float wz = m_custom_terrain.GetWorldSizeZ();
        float cstep = std::max(8.0f, wx / 32.0f);
        int nx = static_cast<int>(wx / cstep);
        int nz = static_cast<int>(wz / cstep);
        outVerts.reserve(static_cast<size_t>(nx * nz * 6));
        for (int ix = 0; ix < nx; ++ix)
        {
            float x0 = static_cast<float>(ix) * cstep;
            float x1 = x0 + cstep;
            for (int iz = 0; iz < nz; ++iz)
            {
                float z0 = static_cast<float>(iz) * cstep;
                float z1 = z0 + cstep;
                float y00 = m_custom_terrain.getHeightAt(x0, z0);
                float y10 = m_custom_terrain.getHeightAt(x1, z0);
                float y01 = m_custom_terrain.getHeightAt(x0, z1);
                float y11 = m_custom_terrain.getHeightAt(x1, z1);
                Vector3 n00 = m_custom_terrain.getNormalAt(x0, y00, z0);
                Vector3 n10 = m_custom_terrain.getNormalAt(x1, y10, z0);
                Vector3 n01 = m_custom_terrain.getNormalAt(x0, y01, z1);
                Vector3 n11 = m_custom_terrain.getNormalAt(x1, y11, z1);
                float cr = 0.24f, cg = 0.26f, cb = 0.28f;
                outVerts.push_back({x0, y00, z0, n00.x, n00.y, n00.z, cr, cg, cb, 1.0f, x0 / wx, z0 / wz});
                outVerts.push_back({x1, y10, z0, n10.x, n10.y, n10.z, cr, cg, cb, 1.0f, x1 / wx, z0 / wz});
                outVerts.push_back({x1, y11, z1, n11.x, n11.y, n11.z, cr, cg, cb, 1.0f, x1 / wx, z1 / wz});
                outVerts.push_back({x0, y00, z0, n00.x, n00.y, n00.z, cr, cg, cb, 1.0f, x0 / wx, z0 / wz});
                outVerts.push_back({x1, y11, z1, n11.x, n11.y, n11.z, cr, cg, cb, 1.0f, x1 / wx, z1 / wz});
                outVerts.push_back({x0, y01, z1, n01.x, n01.y, n01.z, cr, cg, cb, 1.0f, x0 / wx, z1 / wz});
            }
        }
        return;
    }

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

// ============================================================================
// Crash-Test Dummies (120 Hz Ragdoll Drivers & Passengers)
// ============================================================================

std::vector<VehicleSeatInfo> RoRWorld::GetVehicleSeatsFor(int actorIdx) const
{
    const Actor* a = GetActorAt(actorIdx);
    if (!a) return {};
    return DetectVehicleSeats(*a);
}

int RoRWorld::SpawnDummy(int actorIdx, int seatSlot, bool stayInCabin)
{
    const Actor* a = GetActorAt(actorIdx);
    if (!a) return -1;

    // Replace whoever sits there. Places the vehicle does not have (4 and up) are set by hand and may repeat.
    const auto seats = DetectVehicleSeats(*a);
    const bool known = std::any_of(seats.begin(), seats.end(), [&](const VehicleSeatInfo& s) { return s.slot == seatSlot; });
    if (known || (seatSlot >= 0 && seatSlot < 4))
    {
        for (auto it = m_dummies.begin(); it != m_dummies.end(); )
        {
            if (it->actorIdx == actorIdx && it->seatSlot == seatSlot)
                it = m_dummies.erase(it);
            else
                ++it;
        }
    }

    if (m_dummies.size() >= CrashDummy::MAX_COUNT)
        return -1;

    VehicleSeatInfo chosen;
    bool found = false;
    for (const auto& s : seats)
    {
        if (s.slot == seatSlot) { chosen = s; found = true; break; }
    }
    if (!found)
    {
        if (!seats.empty())
        {
            chosen = seats[0];
            chosen.slot = seatSlot;
            chosen.hasSteeringWheel = false;
            chosen.isDriver = false;
            chosen.hasFeet = false;
            if (seatSlot == 1)
            {
                chosen.label = "Passenger";
                chosen.localPos.x = (std::abs(chosen.localPos.x) > 0.12f) ? -chosen.localPos.x : 0.42f;
            }
            else if (seatSlot == 2)
            {
                chosen.label = "Rear Left";
                chosen.localPos.z -= 0.84f;
            }
            else if (seatSlot == 3)
            {
                chosen.label = "Rear Right";
                chosen.localPos.x = -chosen.localPos.x;
                chosen.localPos.z -= 0.84f;
            }
            else
            {
                chosen.label = "Custom";
                chosen.localPos.y += 0.65f; // starts neatly on top/roof ready for user placement
            }
        }
        else
        {
            chosen.slot = seatSlot;
            chosen.label = (seatSlot == 0) ? "Driver" : "Custom";
            chosen.localPos = Ogre::Vector3(0.0f, 0.4f, 0.0f);
        }
    }

    CrashDummy d;
    d.id = m_next_dummy_id++;
    d.actorIdx = actorIdx;
    d.seatSlot = seatSlot;
    d.seatLabel = chosen.label;
    d.baseSeatLocal = chosen.localPos;
    d.manualOffset = Ogre::Vector3::ZERO;
    d.hasSteeringWheel = chosen.hasSteeringWheel;
    d.steerLocal = chosen.steerLocal;
    d.stayInCabin = stayInCabin;
    d.isDriver = chosen.isDriver;
    d.customSeat = !known && seatSlot >= 4;
    d.anchorHip = chosen.fromSection;
    d.yawDeg = chosen.yawDeg;
    d.reclineDeg = chosen.reclineDeg;
    d.bodyScale = chosen.scale;
    d.hasFeet = chosen.hasFeet;
    d.feetLocal[0] = chosen.feetLocal[0];
    d.feetLocal[1] = chosen.feetLocal[1];
    SeatCrashDummy(d, *a);
    m_dummies.push_back(d);
    return d.id;
}

bool RoRWorld::RemoveDummy(int dummyId)
{
    for (auto it = m_dummies.begin(); it != m_dummies.end(); ++it)
    {
        if (it->id == dummyId)
        {
            m_dummies.erase(it);
            return true;
        }
    }
    return false;
}

void RoRWorld::ClearDummiesForActor(int actorIdx, bool reindexAfterRemove)
{
    for (auto it = m_dummies.begin(); it != m_dummies.end(); )
    {
        if (it->actorIdx == actorIdx)
        {
            it = m_dummies.erase(it);
        }
        else
        {
            if (reindexAfterRemove && it->actorIdx > actorIdx)
                it->actorIdx--;
            ++it;
        }
    }
}

bool RoRWorld::SetDummyStayInCabin(int dummyId, bool stayInCabin)
{
    for (auto& d : m_dummies)
    {
        if (d.id == dummyId)
        {
            d.stayInCabin = stayInCabin;      // the belt: one lying outside stays where he is
            return true;
        }
    }
    return false;
}

void RoRWorld::SetVehicleDummiesStayInCabin(int actorIdx, bool stayInCabin)
{
    for (auto& d : m_dummies)
    {
        if (d.actorIdx == actorIdx)
        {
            d.stayInCabin = stayInCabin;      // the belt: one lying outside stays where he is
        }
    }
}

bool RoRWorld::SetDummySeatOffset(int dummyId, const Ogre::Vector3& localOffset)
{
    for (auto& d : m_dummies)
    {
        if (d.id == dummyId)
        {
            d.manualOffset = Ogre::Vector3(
                std::clamp(localOffset.x, -2.5f, 2.5f),
                std::clamp(localOffset.y, -1.5f, 2.5f),
                std::clamp(localOffset.z, -3.0f, 3.0f));
            if (const Actor* a = GetActorAt(d.actorIdx))
                SeatCrashDummy(d, *a);
            return true;
        }
    }
    return false;
}

bool RoRWorld::SetDummyBody(int dummyId, float scale, float reclineDeg, const Ogre::Vector3& seatShift)
{
    for (auto& d : m_dummies)
    {
        if (d.id != dummyId) continue;
        const Actor* a = GetActorAt(d.actorIdx);
        if (!a) return false;
        const auto seats = DetectVehicleSeats(*a);
        for (const auto& s : seats)
            if (s.slot == d.seatSlot && !d.customSeat) d.baseSeatLocal = s.localPos + seatShift;
        d.bodyScale = std::clamp(scale, 0.4f, 1.5f);
        d.reclineDeg = std::clamp(reclineDeg, -90.0f, 90.0f);
        if (!d.ejected && !d.ragdollInCabin) SeatCrashDummy(d, *a);
        return true;
    }
    return false;
}

void RoRWorld::ResetDummiesForActor(int actorIdx)
{
    const Actor* a = GetActorAt(actorIdx);
    if (!a) return;
    for (auto& d : m_dummies)
    {
        if (d.actorIdx == actorIdx)
            SeatCrashDummy(d, *a);
    }
}


int RoRWorld::DebugPairSkippedTriangles(int owner, int other) const
{
    const Actor* o = GetActorAt(owner);
    const Actor* t = GetActorAt(other);
    if (!o || !t)
        return -1;
    int best = -1;
    for (int linked = 0; linked < 2; ++linked)
    {
        auto it = o->m_inter_pair_rates.find(t->m_collision_serial * 2u + static_cast<uint64_t>(linked));
        if (it == o->m_inter_pair_rates.end() || it->second.otherGen != t->m_collision_gen)
            continue;
        int n = 0;
        for (const auto& r : it->second.rates)
            n += r.rate > 0 ? 1 : 0;
        best = std::max(best, n);
    }
    return best;
}
