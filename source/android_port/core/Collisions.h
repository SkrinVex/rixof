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

#include <array>
#include <functional>
#include <map>
#include <string>
#include <vector>

namespace RoR {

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

    void setTerrainQuery(TerrainHeightQuery* query) { m_terrain = query; }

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
        Ogre::Vector3 sc = Ogre::Vector3::UNIT_SCALE);

    int addCollisionTri(Ogre::Vector3 p1, Ogre::Vector3 p2, Ogre::Vector3 p3, ground_model_t* gm = nullptr);

    bool groundCollision(node_t* node, float dt);
    bool nodeCollision(node_t* node, float dt);

    const std::vector<collision_box_t>& getCollisionBoxes() const { return m_collision_boxes; }
    const std::vector<collision_tri_t>& getCollisionTriangles() const { return m_collision_tris; }

    ground_model_t* defaultgm = nullptr;
    ground_model_t* defaultgroundgm = nullptr;

private:
    struct hash_coll_element_t
    {
        static constexpr int ELEMENT_TRI_BASE_INDEX = 1000000;
        hash_coll_element_t(unsigned int cell_id_, int value) : cell_id(cell_id_), element_index(value) {}
        bool IsCollisionBox() const { return element_index < ELEMENT_TRI_BASE_INDEX; }
        bool IsCollisionTri() const { return element_index >= ELEMENT_TRI_BASE_INDEX; }
        unsigned int cell_id;
        int element_index;
    };

    static constexpr int HASH_POWER = 16;
    static constexpr int HASH_SIZE = 1 << HASH_POWER;
    static constexpr int CELL_SIZE = 2;
    static constexpr int MAXIMUM_CELL = 0x7FFF;

    void initBuiltinDefaultModels();
    void parseIniSection(const std::string& content, const std::string& targetModel = "");
    void hash_add(int cell_x, int cell_z, int value, float h);
    int  hash_find(int cell_x, int cell_z) const;
    unsigned int hashfunc(unsigned int cellid) const;

    TerrainHeightQuery* m_terrain = nullptr;
    Ogre::Vector3 m_terrain_size;
    int collision_version = 3;
    unsigned int hashmask = 0;

    std::vector<float> hashtable_height;
    std::vector<std::vector<hash_coll_element_t>> hashtable;
    std::vector<collision_box_t> m_collision_boxes;
    std::vector<collision_tri_t> m_collision_tris;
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
    float penetration = 0.0f);

} // namespace RoR
