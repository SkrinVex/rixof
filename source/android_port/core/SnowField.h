#pragma once
// Deep snow for the procedural winter mode.
//
// Two layers, both in world XZ (RoR coordinates):
//  * fresh depth: a coarse grid (>= 1 m) over the whole map, generated once per map from the
//    terrain (slope, water, roads, collision meshes) and a drift noise; read bilinearly.
//  * packing: a fine 0.25 m grid of "how much of the fresh depth is left" (1 = untouched),
//    allocated lazily in 16 m tiles wherever something has driven. Wheels write it -> ruts.
// Snow is soft down to FLOOR of its fresh depth (packed snow below that is hard ground).
// Writes come from the physics threads (one per vehicle cluster): tiles are published with an
// atomic compare-exchange, cells are plain bytes (a lost race only loses one rut sample).

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <memory>
#include <vector>

namespace RoR {

class SnowField
{
public:
    static constexpr float FINE = 0.25f;     // packing grid cell (m)
    static constexpr int   TILE = 64;        // packing tile = 64 x 64 cells = 16 m
    static constexpr float FLOOR = 0.30f;    // packed snow is hard below this fraction of the fresh depth

    ~SnowField() { reset(); }

    bool  active() const { return m_active; }
    float depth() const { return m_depth; }       // nominal depth (m)
    float maxDepth() const { return m_max; }      // deepest drift (m)
    uint32_t revision() const { return m_revision.load(std::memory_order_relaxed); }

    void reset()
    {
        m_active = false;
        if (m_tiles)
        {
            for (int i = 0; i < m_tw * m_th; ++i)
                delete[] m_tiles[i].load(std::memory_order_relaxed);
        }
        m_tiles.reset();
        m_base.clear();
        m_tw = m_th = m_bw = m_bh = 0;
        m_revision.fetch_add(1, std::memory_order_relaxed);
    }

    /// Allocate an empty field over [x0, x0+sx] x [z0, z0+sz]. depth <= 0 disables deep snow.
    void configure(float x0, float z0, float sx, float sz, float depth)
    {
        reset();
        if (depth <= 0.0f || sx <= 0.0f || sz <= 0.0f)
            return;
        m_x0 = x0; m_z0 = z0; m_sx = sx; m_sz = sz;
        m_depth = depth;
        m_max = depth * 1.6f;
        m_cell = std::max(1.0f, std::max(sx, sz) / 2048.0f);
        m_bw = static_cast<int>(std::ceil(sx / m_cell)) + 1;
        m_bh = static_cast<int>(std::ceil(sz / m_cell)) + 1;
        m_base.assign(static_cast<size_t>(m_bw) * m_bh, 0);
        const float tileM = FINE * TILE;
        m_tw = static_cast<int>(std::ceil(sx / tileM)) + 1;
        m_th = static_cast<int>(std::ceil(sz / tileM)) + 1;
        m_tiles.reset(new std::atomic<uint8_t*>[static_cast<size_t>(m_tw) * m_th]);
        for (int i = 0; i < m_tw * m_th; ++i)
            m_tiles[i].store(nullptr, std::memory_order_relaxed);
        m_active = true;
    }

    // ---- fresh-depth grid (filled by Collisions::buildSnowField) ----
    int   baseW() const { return m_bw; }
    int   baseH() const { return m_bh; }
    float baseCell() const { return m_cell; }
    float originX() const { return m_x0; }
    float originZ() const { return m_z0; }
    float sizeX() const { return m_sx; }
    float sizeZ() const { return m_sz; }
    std::vector<uint8_t>& baseData() { return m_base; }
    const std::vector<uint8_t>& baseData() const { return m_base; }
    float baseCellX(int i) const { return m_x0 + i * m_cell; }
    float baseCellZ(int j) const { return m_z0 + j * m_cell; }
    void  setBase(int i, int j, float d) { m_base[static_cast<size_t>(j) * m_bw + i] = static_cast<uint8_t>(std::clamp(d / m_max, 0.0f, 1.0f) * 255.0f + 0.5f); }
    float baseAt(int i, int j) const { return m_base[static_cast<size_t>(j) * m_bw + i] * (m_max / 255.0f); }

    /// Fresh (undisturbed) snow depth at a point, metres.
    float fresh(float x, float z) const
    {
        const float fx = (x - m_x0) / m_cell;
        const float fz = (z - m_z0) / m_cell;
        if (!(fx >= 0.0f && fz >= 0.0f && fx < m_bw - 1 && fz < m_bh - 1))
            return 0.0f;
        const int i = static_cast<int>(fx), j = static_cast<int>(fz);
        const float tx = fx - i, tz = fz - j;
        const uint8_t* r0 = &m_base[static_cast<size_t>(j) * m_bw + i];
        const uint8_t* r1 = r0 + m_bw;
        const float a = r0[0] + (r0[1] - r0[0]) * tx;
        const float b = r1[0] + (r1[1] - r1[0]) * tx;
        return (a + (b - a) * tz) * (m_max / 255.0f);
    }

    // ---- packing grid ----
    /// Fraction of the fresh depth still there (1 untouched .. FLOOR fully packed).
    float left(float x, float z) const
    {
        int cx, cz;
        if (!fineCell(x, z, cx, cz))
            return 1.0f;
        const uint8_t* t = m_tiles[(cz / TILE) * m_tw + (cx / TILE)].load(std::memory_order_acquire);
        if (t == nullptr)
            return 1.0f;
        return t[(cz % TILE) * TILE + (cx % TILE)] * (1.0f / 255.0f);
    }

    /// Pack the snow at a point down to `frac` of its fresh depth (never raises it).
    void press(float x, float z, float frac)
    {
        int cx, cz;
        if (!fineCell(x, z, cx, cz))
            return;
        std::atomic<uint8_t*>& slot = m_tiles[(cz / TILE) * m_tw + (cx / TILE)];
        uint8_t* t = slot.load(std::memory_order_acquire);
        if (t == nullptr)
        {
            uint8_t* fresh = new uint8_t[TILE * TILE];
            std::memset(fresh, 255, TILE * TILE);
            if (slot.compare_exchange_strong(t, fresh, std::memory_order_acq_rel))
                t = fresh;
            else
                delete[] fresh;   // another thread won; t now holds its tile
        }
        uint8_t& c = t[(cz % TILE) * TILE + (cx % TILE)];
        const uint8_t v = static_cast<uint8_t>(std::clamp(frac, FLOOR, 1.0f) * 255.0f);
        if (v + 3 < c)
        {
            c = v;
            m_revision.fetch_add(1, std::memory_order_relaxed);
        }
    }

private:
    bool fineCell(float x, float z, int& cx, int& cz) const
    {
        const float fx = (x - m_x0) / FINE;
        const float fz = (z - m_z0) / FINE;
        if (!(fx >= 0.0f && fz >= 0.0f))
            return false;
        cx = static_cast<int>(fx);
        cz = static_cast<int>(fz);
        return cx < m_tw * TILE && cz < m_th * TILE;
    }

    bool  m_active = false;
    float m_x0 = 0.0f, m_z0 = 0.0f, m_sx = 0.0f, m_sz = 0.0f;
    float m_depth = 0.0f, m_max = 0.0f, m_cell = 1.0f;
    int   m_bw = 0, m_bh = 0;
    std::vector<uint8_t> m_base;
    int   m_tw = 0, m_th = 0;
    std::unique_ptr<std::atomic<uint8_t*>[]> m_tiles;
    std::atomic<uint32_t> m_revision{0};
};

} // namespace RoR
