#pragma once
// Deep snow for the procedural winter mode; the same field holds the mud of a map (Collisions::m_mud).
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
#include <mutex>
#include <vector>

namespace RoR {

class SnowField
{
public:
    static constexpr float FINE = 0.25f;     // packing grid cell (m)
    static constexpr int   TILE = 64;        // packing tile = 64 x 64 cells = 16 m
    static constexpr float FLOOR = 0.30f;    // packed snow is hard below this fraction of the fresh depth

    struct Change { int x, z; uint8_t before; };
    // Called at the frame barrier, outside the parallel vehicle step.
    void recordChanges(bool on) {
        m_record = on;
        if (!on) m_changes.clear();
    }
    void drainChanges(std::vector<Change>& out) {
        out.insert(out.end(), m_changes.begin(), m_changes.end());
        m_changes.clear();
    }

    // Sparse packing only. Terrain and fresh snow are rebuilt by map load.
    // Tile indices must be strictly ordered so a save cannot allocate duplicates.
    static constexpr int TILE_BYTES = TILE * TILE;
    static constexpr int RECORD_BYTES = 4 + TILE_BYTES;
    static constexpr int MAX_PACKING = 32 * 1024 * 1024;

    std::vector<uint8_t> savePacking() const {
        std::vector<uint8_t> bytes;
        if (!m_active) return bytes;
        auto put = [&](uint32_t n) {
            for (int j = 0; j < 4; ++j) bytes.push_back(uint8_t(n >> (8*j)));
        };
        put(m_tw); put(m_th);
        for (int i = 0; i < m_tw*m_th; ++i) {
            const auto* t = m_tiles[i].load(std::memory_order_acquire);
            if (!t) continue;
            if (bytes.size() + RECORD_BYTES > MAX_PACKING) return {};
            put(i);
            bytes.insert(bytes.end(), t, t + TILE_BYTES);
        }
        return bytes;
    }

    static uint32_t read32(const uint8_t* v) {
        return uint32_t(v[0]) | uint32_t(v[1]) << 8 | uint32_t(v[2]) << 16 | uint32_t(v[3]) << 24;
    }

    static bool validPacking(const uint8_t* bytes, size_t size, float floor = FLOOR) {
        if (size < 8 || size > MAX_PACKING || (size - 8) % RECORD_BYTES) return false;
        const uint64_t count = uint64_t(read32(bytes)) * read32(bytes + 4);
        if (!count || count > INT32_MAX) return false;
        int64_t previous = -1;
        for (size_t off = 8; off < size; off += RECORD_BYTES) {
            const uint32_t i = read32(bytes + off);
            if (i >= count || int64_t(i) <= previous) return false;
            previous = i;
            for (int j = 0; j < TILE_BYTES; ++j)
                if (bytes[off + 4 + j] < uint8_t(floor * 255)) return false;
        }
        return true;
    }

    bool restorePacking(const uint8_t* bytes, size_t size) {
        if (!active() || !validPacking(bytes, size, m_floor) || int(read32(bytes)) != m_tw || int(read32(bytes+4)) != m_th)
            return false;
        for (int i = 0; i < m_tw*m_th; ++i) delete[] m_tiles[i].exchange(nullptr);
        for (size_t off = 8; off < size; off += RECORD_BYTES) {
            auto* t = new uint8_t[TILE_BYTES];
            std::memcpy(t, bytes + off + 4, TILE_BYTES);
            m_tiles[read32(bytes + off)].store(t, std::memory_order_release);
        }
        m_changes.clear();
        m_revision.fetch_add(1, std::memory_order_relaxed);
        return true;
    }

    ~SnowField() { reset(); }

    bool  active() const { return m_active; }
    float depth() const { return m_depth; }       // nominal depth (m)
    float maxDepth() const { return m_max; }      // deepest drift (m)
    float floor() const { return m_floor; }       // hard below this fraction of the fresh depth
    uint32_t revision() const { return m_revision.load(std::memory_order_relaxed); }

    void reset()
    {
        m_active = false;
        m_changes.clear();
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
    /// The mud gives its own floor, its own deepest place and the cell of its depth grid.
    void configure(float x0, float z0, float sx, float sz, float depth, float floor = FLOOR, float deepest = 0.0f, float cell = 0.0f)
    {
        reset();
        if (depth <= 0.0f || sx <= 0.0f || sz <= 0.0f)
            return;
        m_x0 = x0; m_z0 = z0; m_sx = sx; m_sz = sz;
        m_depth = depth;
        m_floor = floor;
        m_max = deepest > 0.0f ? deepest : depth * 1.6f;
        m_cell = cell > 0.0f ? cell : std::max(1.0f, std::max(sx, sz) / 2048.0f);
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

    /// left() of nx x nz cells from (x, z) on, 255 = untouched.
    void copyLeft(float x, float z, int nx, int nz, uint8_t* out) const
    {
        std::memset(out, 255, static_cast<size_t>(nx) * nz);
        const int x0 = static_cast<int>(std::floor((x - m_x0) / FINE + 0.5f)), z0 = static_cast<int>(std::floor((z - m_z0) / FINE + 0.5f));
        for (int j = 0; j < nz; ++j)
        {
            const int cz = z0 + j;
            if (cz < 0 || cz >= m_th * TILE) continue;
            for (int i = 0; i < nx;)
            {
                const int cx = x0 + i;
                if (cx < 0) { ++i; continue; }
                if (cx >= m_tw * TILE) break;
                const int run = std::min(nx - i, TILE - cx % TILE);
                if (const uint8_t* t = m_tiles[(cz / TILE) * m_tw + cx / TILE].load(std::memory_order_acquire))
                    std::memcpy(out + static_cast<size_t>(j) * nx + i, t + (cz % TILE) * TILE + cx % TILE, run);
                i += run;
            }
        }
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
        const uint8_t v = static_cast<uint8_t>(std::clamp(frac, m_floor, 1.0f) * 255.0f);
        // Preserve the order of writes to the same cell by different actors.
        std::unique_lock<std::mutex> lock(m_change_mutex, std::defer_lock);
        if (m_record) lock.lock();
        if (v + 3 < c)
        {
            if (m_record && m_changes.size() < 32768) m_changes.push_back({cx, cz, c});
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

    bool m_record = false;
    std::mutex m_change_mutex;
    std::vector<Change> m_changes;
    bool  m_active = false;
    float m_x0 = 0.0f, m_z0 = 0.0f, m_sx = 0.0f, m_sz = 0.0f;
    float m_depth = 0.0f, m_max = 0.0f, m_cell = 1.0f, m_floor = FLOOR;
    int   m_bw = 0, m_bh = 0;
    std::vector<uint8_t> m_base;
    int   m_tw = 0, m_th = 0;
    std::unique_ptr<std::atomic<uint8_t*>[]> m_tiles;
    std::atomic<uint32_t> m_revision{0};
};

} // namespace RoR
