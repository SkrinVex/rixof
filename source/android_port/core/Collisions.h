/*
    This source file is part of Rigs of Rods
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2009      Lefteris Stamatogiannakis
    Copyright 2013-2022 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#pragma once

#include "OgreMathCompat.h"
#include "SimConstants.h"
#include "SimData.h"
#include "SnowField.h"

#include <array>
#include <functional>
#include <map>
#include <string>
#include <unordered_map>
#include <vector>

namespace RoR {

/// What the weather does to the ground. All zero = dry, and then nothing changes anywhere.
struct GroundWeather
{
    static constexpr int NOISE = 256;           // texels each way, repeats
    static constexpr float SCALE = 0.019f;      // repeats per metre; as in the shaders of the ground (WinterMode.gd)
    float wet = 0.f;        // 0..1: how soaked it is
    float puddles = 0.f;    // 0..1
    float ice = 0.f;        // 0..1: glaze on hard ground, in winter
    std::vector<uint8_t> noise;

    bool active() const { return wet > 0.f || puddles > 0.f || ice > 0.f; }
    float at(float x, float z) const;
    /// Where the water stands: the same places the shaders draw. amount: puddles or ice
    static float edge(float amount) { return 0.86f - 0.42f * amount; }
    float patch(float x, float z, float amount) const;
    /// How much rain water stands there. soft: a dirt track, where it stands in the ruts (wet_ruts() in the shaders).
    float puddle(float x, float z, bool soft) const;
};

struct collision_tri_t
{
    Ogre::Vector3 a;
    Ogre::Vector3 b;
    Ogre::Vector3 c;
    Ogre::AxisAlignedBox aab;
    Ogre::Matrix3 forward;
    Ogre::Matrix3 reverse;
    ground_model_t* gm = nullptr;
    bool enabled = true;
};

class TerrainHeightQuery
{
public:
    virtual ~TerrainHeightQuery() = default;
    virtual float getHeightAt(float x, float z) const = 0;
    virtual Ogre::Vector3 getNormalAt(float x, float y, float z) const = 0;
    virtual std::string getGroundModelNameAt(float x, float z) const = 0;
    // Zero-allocation hot-path variant for 2000 Hz groundCollision()
    virtual const char* getGroundModelCStringAt(float x, float z) const { (void)x; (void)z; return nullptr; }
    // Optional terrain height bounds for 2000 Hz fast rejection of airborne/chassis nodes
    virtual bool isFlatTerrain(float& outHeight) const { (void)outHeight; return false; }
    virtual float getMaxTerrainHeight() const { return 1e30f; }
};

class Collisions
{
public:
    enum SurfaceType
    {
        FX_NONE = 0,
        FX_HARD = 1,
        FX_DUSTY = 2,
        FX_CLUMPY = 3,
        FX_PARTICLE = 4
    };

    explicit Collisions(Ogre::Vector3 terrn_size);
    ~Collisions() = default;

    void setTerrainQuery(TerrainHeightQuery* query)
    {
        m_terrain = query;
        m_terrain_is_flat = false;
        m_terrain_flat_height = 0.0f;
        m_terrain_max_height = 1e30f;
        if (m_terrain)
        {
            float flatH = 0.0f;
            if (m_terrain->isFlatTerrain(flatH))
            {
                m_terrain_is_flat = true;
                m_terrain_flat_height = flatH;
                m_terrain_max_height = flatH;
            }
            else
            {
                m_terrain_max_height = m_terrain->getMaxTerrainHeight();
            }
        }
    }

    int loadGroundModelsFromText(const std::string& content);
    int loadGroundModelsConfigFile(const std::string& filename);
    ground_model_t* getGroundModelByString(const Ogre::String& name);
    std::map<Ogre::String, ground_model_t>* getGroundModels() { return &ground_models; }

    int addCollisionBox(
        bool rotating,
        bool virt,
        Ogre::Vector3 pos,
        Ogre::Vector3 rot,
        Ogre::Vector3 l,
        Ogre::Vector3 h,
        Ogre::Vector3 sr = Ogre::Vector3::ZERO,
        Ogre::Vector3 sc = Ogre::Vector3::UNIT_SCALE,
        ground_model_t* gm = nullptr);

    int addCollisionTri(Ogre::Vector3 p1, Ogre::Vector3 p2, Ogre::Vector3 p3, ground_model_t* gm = nullptr);
    int addCollisionMeshFromRaw(
        const std::vector<Ogre::Vector3>& positions,
        const std::vector<uint32_t>& indices,
        const Ogre::Vector3& pos,
        const Ogre::Quaternion& q,
        const Ogre::Vector3& scale,
        ground_model_t* gm = nullptr);

    bool groundCollision(node_t* node, float dt);
    inline bool groundCollisionFast(node_t* node, float dt)
    {
        if (__builtin_expect(!m_terrain, 0))
            return false;
        const float py = node->AbsPosition.y;
        if (m_terrain_is_flat)
        {
            if (__builtin_expect(py >= m_terrain_flat_height + m_snow_pad + m_mud_pad, 1))
                return false;
        }
        else if (__builtin_expect(py >= m_terrain_max_height + m_snow_pad + m_mud_pad, 0))
        {
            return false;
        }
        return groundCollision(node, dt);
    }
    /// A wheel that a fence, a board or its end has got into, with nodes on either side: they press on it like a vice and the
    /// car cannot leave. The side of the hub is the right one, the walls let the nodes on the other one back.
    void freeWheel(node_t* const* nodes, int count, const Ogre::Vector3& hub) const;
    /// The same for the body: a thing it has closed around does not hold it by friction, so the car can be driven off.
    void loosen(node_t* nodes, int count) const;
    bool nodeCollision(node_t* node, float dt);

    /// Appends every enabled post that touches the area (each one once).
    void collectPosts(const Ogre::AxisAlignedBox& area, std::vector<static_post_t>& out) const;
    bool hasStaticCollisionInBox(const Ogre::AxisAlignedBox& box) const;
    bool getStaticCollisionInfoInBox(const Ogre::AxisAlignedBox& box, float& outMaxY) const;
    float getSurfaceHeightAt(float x, float z, float maxY = 1000.0f) const;
    bool raycastDown(
        const Ogre::Vector3& startPos,
        const Ogre::Vector3& rayDir,
        float maxDist,
        float& outDist,
        Ogre::Vector3& outNormal,
        ground_model_t*& outGm) const;
    bool queryPointCollision(
        const Ogre::Vector3& pos,
        float radius,
        Ogre::Vector3& outNormal,
        float& outPenetration,
        ground_model_t*& outGm) const;
    /// What a bumper sensor sees: `at` its position, `dir` where it looks, `up` the vehicle's vertical.
    struct SensorView
    {
        Ogre::Vector3 at, dir, up;
        float range = 1.5f;
        float below = 0.28f, above = 0.7f;   // obstacles reaching neither band are driven over / under
        float min_cos = 0.5f;                // half angle of the cone
        /// Shortens `best` when this point of an obstacle is seen and nearer.
        void see(const Ogre::Vector3& point, float& best) const
        {
            const Ogre::Vector3 v = point - at;
            const float h = v.dotProduct(up), d = v.length();
            if (d < best && h > -below && h < above && (d < 0.02f || v.dotProduct(dir) > d * min_cos))
                best = d;
        }
    };
    /// Distance from a parking sensor to the nearest wall, post, box or steep bank; view.range when clear.
    float sensorClearance(const SensorView& view) const;
    ground_model_t* resolveTerrainGroundModel(float x, float z) const;

    const std::vector<collision_box_t>& getCollisionBoxes() const { return m_collision_boxes; }
    const std::vector<collision_tri_t>& getCollisionTriangles() const { return m_collision_tris; }

    ground_model_t* defaultgm = nullptr;
    ground_model_t* defaultgroundgm = nullptr;
    ground_model_t* m_gm_asphalt = nullptr;
    ground_model_t* m_gm_concrete = nullptr;
    ground_model_t* m_gm_gravel = nullptr;
    ground_model_t* m_gm_sand = nullptr;
    ground_model_t* m_gm_rock = nullptr;
    ground_model_t* m_gm_dirt = nullptr;
    ground_model_t* m_gm_grass = nullptr;
    ground_model_t* m_gm_mud = nullptr;
    ground_model_t* m_gm_lava = nullptr;
    bool hasLava() const { return !m_lava_tris.empty(); }
    float lavaMaxY() const { return m_lava_tris.empty() ? -1e30f : m_lava_aab.getMaximum().y; }
    ground_model_t* lavaModel() const { return m_gm_lava; }
    bool sampleLavaSurface(float x, float z, float& outSurfaceY) const;

    /// Winter (procedural snow) mode: every contact uses a snow ground model instead of the
    /// map's own (roads -> packed_snow, open ground -> snow; ice/metal/water/snow unchanged).
    /// Maps are not modified; the remap is rebuilt whenever ground models are (re)loaded.
    void setWinterMode(bool on);
    bool isWinterMode() const { return m_winter; }
    ground_model_t* seasonal(ground_model_t* gm) const
    {
        if (!m_winter || gm == nullptr)
            return gm;
        auto it = m_winter_remap.find(gm);
        return it != m_winter_remap.end() ? it->second : gm;
    }

    GroundWeather& weather() { return m_weather; }
    const GroundWeather& weather() const { return m_weather; }
    /// Grip of this contact against the same ground without the weather: 1 in dry weather
    float weatherGrip(const ground_model_t* gm, float x, float z, float normalY, float speed, bool tyre, uint8_t tyreKind) const;
    /// The highest thing at (x, z), whichever way it faces: what keeps the rain off. Never under the ground.
    float coverHeightAt(float x, float z) const;

    /// Deep snow (winter mode): soft fresh snow over a packed floor, ruts written by contacts.
    /// depth <= 0 removes it. Call after the map's collision meshes are loaded (they clear it).
    void buildSnowField(float depth, float x0, float z0, float sx, float sz, bool hasWater, float waterY);
    float terrainHeight(float x, float z) const { return m_terrain ? m_terrain->getHeightAt(x, z) : 0.0f; }
    SnowField& snowField() { return m_snow; }
    const SnowField& snowField() const { return m_snow; }
    /// Pack the snow at (x,z) down to `frac` of its fresh depth (footprints).
    void pressSnow(float x, float z, float frac) { m_snow.press(x, z, frac); }
    /// Deep snow at (x,z): false when there is none; else ground height, fresh-snow top,
    /// current top (after ruts) and the packed floor.
    bool snowAt(float x, float z, float& ground, float& freshTop, float& top, float& floorY) const
    {
        if (!m_terrain || !m_snow.active())
            return false;
        const float d0 = m_snow.fresh(x, z);
        if (d0 <= 0.01f)
            return false;
        ground = m_terrain->getHeightAt(x, z);
        freshTop = ground + d0;
        top = ground + d0 * m_snow.left(x, z);
        floorY = ground + d0 * SnowField::FLOOR;
        return true;
    }

    /// Mud of the map: soft down to the ground under it. depth: metres on a w x h grid of `cell` metres from (x0, z0),
    /// empty = none. Frozen hard in winter, when only the ground counts.
    void setMud(float x0, float z0, int w, int h, float cell, const std::vector<float>& depth);
    SnowField& mudField() { return m_mud; }
    const SnowField& mudField() const { return m_mud; }
    bool isMudSoft() const { return m_mud.active() && !m_winter; }
    /// As snowAt(), for the mud.
    bool mudAt(float x, float z, float& ground, float& freshTop, float& top, float& floorY) const
    {
        if (!m_terrain || !isMudSoft())
            return false;
        const float d0 = m_mud.fresh(x, z);
        if (d0 <= 0.01f)
            return false;
        ground = m_terrain->getHeightAt(x, z);
        freshTop = ground + d0;
        top = ground + d0 * m_mud.left(x, z);
        floorY = ground + d0 * m_mud.floor();
        return true;
    }
    /// Height of the water that stands in the hollows of the mud. setMud() takes it away.
    void setMudWater(float y) { m_mud_water = y; }
    bool hasMudWater() const { return m_mud_water > NO_WATER && isMudSoft(); }
    /// How deep the water is there over the mud, or over `y` if that is higher; 0 = none
    float poolOver(float x, float z, float y) const
    {
        float ground, fresh, top, floorY;
        if (!hasMudWater() || y >= m_mud_water || !mudAt(x, z, ground, fresh, top, floorY)) return 0.f;
        return std::max(0.f, m_mud_water - std::max(top, y));
    }
    static constexpr float NO_WATER = -1e8f;
    /// It is never the same everywhere: 0.55 where the wheel falls through .. 1.45 on a lump
    static float mudFirmness(float x, float z);
    /// The bottom under the mud
    ground_model_t* mudFloorModel() const { return m_gm_mud_floor; }
    static constexpr float MUD_FLOOR = 0.06f;
    static constexpr float MUD_BEARING = 26000.0f;   // Pa: what a slowly sinking wheel or belly finds under it
    static constexpr float MUD_COHESION = 7000.0f;   // Pa: what the tread can push against
    static constexpr float MUD_BELLY = 2000.0f;      // Pa: carries the underside once it lies on the mud
    static constexpr float MUD_CREEP = 0.008f;       // m/s: how fast it gives way under all it can just bear
    static constexpr float MUD_STICK = 1300.0f;      // Pa: holds the underside that slides over it
    static constexpr float MUD_WALL = 6500.0f;       // N per m2 of mud pushed ahead of the body

    static constexpr float SNOW_WHEEL_K = 150000.0f;  // N per (m of snow ahead)^2 per m of tyre width: compaction grows ~ with depth squared
    /// Horizontal drag per metre of soft snow a node pushes through (1/(m*s) * mass).
    static constexpr float SNOW_DRAG = 7.0f;
    static constexpr float SNOW_PLOUGH = 90.0f;   // m/s^2 per metre of fresh snow ahead (deep-snow resistance)
    static constexpr float SNOW_LOOK = 0.30f;     // how far ahead of a node its snow is sampled (m)

private:
    float contactGrip(const node_t* node, const ground_model_t* gm, const Ogre::Vector3& normal) const
    {
        return m_weather.active() ? weatherGrip(gm, node->AbsPosition.x, node->AbsPosition.z, normal.y, node->nd_hub_speed,
                                                node->nd_tyre_node, node->nd_tyre_kind) : 1.f;
    }
    GroundWeather m_weather;
    bool mudContact(node_t* node, float ground, float dt, float& floorY);
    SnowField m_mud;
    float m_mud_pad = 0.0f;
    float m_mud_water = -1e9f;
    ground_model_t* m_gm_mud_floor = nullptr;
    SnowField m_snow;
    float m_snow_pad = 0.0f;   // added to the fast "above all terrain" rejection while deep snow is on
    bool m_winter = false;
    std::unordered_map<const ground_model_t*, ground_model_t*> m_winter_remap;

    struct hash_coll_element_t
    {
        static constexpr int ELEMENT_TRI_BASE_INDEX = 1000000;
        hash_coll_element_t(unsigned int cell_id_, int value) : cell_id(cell_id_), element_index(value) {}
        bool IsCollisionBox() const { return element_index < ELEMENT_TRI_BASE_INDEX; }
        bool IsCollisionTri() const { return element_index >= ELEMENT_TRI_BASE_INDEX; }
        unsigned int cell_id;
        int element_index;
    };

    static constexpr int HASH_POWER = 18;
    static constexpr int HASH_SIZE = 1 << HASH_POWER;
    static constexpr int CELL_SIZE = 2;
    static constexpr int MAXIMUM_CELL = 0x7FFF;

    void initBuiltinDefaultModels();
    void parseIniSection(const std::string& content, const std::string& targetModel = "");
    void hash_add(int cell_x, int cell_z, int value, float h);
    void findPosts(const std::vector<Ogre::Vector3>& world, const std::vector<uint32_t>& indices, ground_model_t* gm);
    static int keepSide(int wall, int box, int side);
    bool wallFace(int wall, Ogre::Vector3& normal, float& offset, float& top) const;
    int  hash_find(int cell_x, int cell_z) const;
    unsigned int hashfunc(unsigned int cellid) const;

    TerrainHeightQuery* m_terrain = nullptr;
    bool m_terrain_is_flat = false;
    float m_terrain_flat_height = 0.0f;
    float m_terrain_max_height = 1e30f;
    Ogre::Vector3 m_terrain_size;
    int collision_version = 3;
    unsigned int hashmask = 0;

    std::vector<float> hashtable_height;
    std::vector<std::vector<hash_coll_element_t>> hashtable;
    struct LavaTri
    {
        Ogre::Vector3 a, b, c;
        float minX, maxX, minZ, maxZ, maxY;
    };
    std::vector<LavaTri> m_lava_tris;
    Ogre::AxisAlignedBox m_lava_aab;
    std::vector<collision_box_t> m_collision_boxes;
    std::vector<collision_tri_t> m_collision_tris;
    std::vector<static_post_t> m_mesh_posts;                              // upright thin pieces of the meshes
    std::unordered_map<unsigned int, std::vector<int>> m_mesh_post_cells;
    std::map<Ogre::String, ground_model_t> ground_models;
    Ogre::AxisAlignedBox m_collision_aab;
};

Ogre::Vector3 primitiveCollision(
    node_t* node,
    Ogre::Vector3 velocity,
    float mass,
    Ogre::Vector3 normal,
    float dt,
    ground_model_t* gm,
    float penetration = 0.0f,
    float grip = 1.0f);

} // namespace RoR
