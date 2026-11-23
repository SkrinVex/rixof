/*
    This source file is part of Rigs of Rods
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2009      Lefteris Stamatogiannakis
    Copyright 2013-2020 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#include "Collisions.h"
#include "ApproxMath.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <fstream>
#include <limits>
#include <sstream>

using namespace Ogre;
using namespace RoR;

static const unsigned int s_sbox[] =
{
    0xF53E1837, 0x5F14C86B, 0x9EE3964C, 0xFA796D53,
    0x32223FC3, 0x4D82BC98, 0xA0C7FA62, 0x63E2C982,
    0x24994A5B, 0x1ECE7BEE, 0x292B38EF, 0xD5CD4E56,
    0x514F4303, 0x7BE12B83, 0x7192F195, 0x82DC7300,
    0x084380B4, 0x480B55D3, 0x5F430471, 0x13F75991,
    0x3F9CF22C, 0x2FE0907A, 0xFD8E1E69, 0x7B1D5DE8,
    0xD575A85C, 0xAD01C50A, 0x7EE00737, 0x3CE981E8,
    0x0E447EFA, 0x23089DD6, 0xB59F149F, 0x13600EC7,
    0xE802C8E6, 0x670921E4, 0x7207EFF0, 0xE74761B0,
    0x69035234, 0xBFA40F19, 0xF63651A0, 0x29E64C26,
    0x1F98CCA7, 0xD957007E, 0xE71DDC75, 0x3E729595,
    0x7580B7CC, 0xD7FAF60B, 0x92484323, 0xA44113EB,
    0xE4CBDE08, 0x346827C9, 0x3CF32AFA, 0x0B29BCF1,
    0x6E29F7DF, 0xB01E71CB, 0x3BFBC0D1, 0x62EDC5B8,
    0xB7DE789A, 0xA4748EC9, 0xE17A4C4F, 0x67E5BD03,
    0xF3B33D1A, 0x97D8D3E9, 0x09121BC0, 0x347B2D2C,
    0x79A1913C, 0x504172DE, 0x7F1F8483, 0x13AC3CF6,
    0x7A2094DB, 0xC778FA12, 0xADF7469F, 0x21786B7B,
    0x71A445D0, 0xA8896C1B, 0x656F62FB, 0x83A059B3,
    0x972DFE6E, 0x4122000C, 0x97D9DA19, 0x17D5947B,
    0xB1AFFD0C, 0x6EF83B97, 0xAF7F780B, 0x4613138A,
    0x7C3E73A6, 0xCF15E03D, 0x41576322, 0x672DF292,
    0xB658588D, 0x33EBEFA9, 0x938CBF06, 0x06B67381,
    0x07F192C6, 0x2BDA5855, 0x348EE0E8, 0x19DBB6E3,
    0x3222184B, 0xB69D5DBA, 0x7E760B88, 0xAF4D8154,
    0x007A51AD, 0x35112500, 0xC9CD2D7D, 0x4F4FB761,
    0x694772E3, 0x694C8351, 0x4A7E3AF5, 0x67D65CE1,
    0x9287DE92, 0x2518DB3C, 0x8CB4EC06, 0xD154D38F,
    0xE19A26BB, 0x295EE439, 0xC50A1104, 0x2153C6A7,
    0x82366656, 0x0713BC2F, 0x6462215A, 0x21D9BFCE,
    0xBA8EACE6, 0xAE2DF4C1, 0x2A8D5E80, 0x3F7E52D1,
    0x29359399, 0xFEA1D19C, 0x18879313, 0x455AFA81,
    0xFADFE838, 0x62609838, 0xD1028839, 0x0736E92F,
    0x3BCA22A3, 0x1485B08A, 0x2DA7900B, 0x852C156D,
    0xE8F24803, 0x00078472, 0x13F0D332, 0x2ACFD0CF,
    0x5F747F5C, 0x87BB1E2F, 0xA7EFCB63, 0x23F432F0,
    0xE6CE7C5C, 0x1F954EF6, 0xB609C91B, 0x3B4571BF,
    0xEED17DC0, 0xE556CDA0, 0xA7846A8D, 0xFF105F94,
    0x52B7CCDE, 0x0E33E801, 0x664455EA, 0xF2C70414,
    0x73E7B486, 0x8F830661, 0x8B59E826, 0xBB8AEDCA,
    0xF3D70AB9, 0xD739F2B9, 0x4A04C34A, 0x88D0F089,
    0xE02191A2, 0xD89D9C78, 0x192C2749, 0xFC43A78F,
    0x0AAC88CB, 0x9438D42D, 0x9E280F7A, 0x36063802,
    0x38E8D018, 0x1C42A9CB, 0x92AAFF6C, 0xA24820C5,
    0x007F077F, 0xCE5BC543, 0x69668D58, 0x10D6FF74,
    0xBE00F621, 0x21300BBE, 0x2E9E8F46, 0x5ACEA629,
    0xFA1F86C7, 0x52F206B8, 0x3EDF1A75, 0x6DA8D843,
    0xCF719928, 0x73E3891F, 0xB4B95DD6, 0xB2A42D27,
    0xEDA20BBF, 0x1A58DBDF, 0xA449AD03, 0x6DDEF22B,
    0x900531E6, 0x3D3BFF35, 0x5B24ABA2, 0x472B3E4C,
    0x387F2D75, 0x4D8DBA36, 0x71CB5641, 0xE3473F3F,
    0xF6CD4B7F, 0xBF7D1428, 0x344B64D0, 0xC5CDFCB6,
    0xFE2E0182, 0x2C37A673, 0xDE4EB7A3, 0x63FDC933,
    0x01DC4063, 0x611F3571, 0xD167BFAF, 0x4496596F,
    0x3DEE0689, 0xD8704910, 0x7052A114, 0x068C9EC5,
    0x75D0E766, 0x4D54CC20, 0xB44ECDE2, 0x4ABC653E,
    0x2C550A21, 0x1A52C0DB, 0xCFED03D0, 0x119BAFE2,
    0x876A6133, 0xBC232088, 0x435BA1B2, 0xAE99BBFA,
    0xBB4F08E4, 0xA62B5F49, 0x1DA4B695, 0x336B84DE,
    0xDC813D31, 0x00C134FB, 0x397A98E6, 0x151F0E64,
    0xD9EB3E69, 0xD3C7DF60, 0xD2F2C336, 0x2DDD067B,
    0xBD122835, 0xB0B3BD3A, 0xB0D54E46, 0x8641F1E4,
    0xA0B38F96, 0x51D39199, 0x37A6AD75, 0xDF84EE41,
    0x3C034CBA, 0xACDA62FC, 0x11923B8B, 0x45EF170A,
};

Collisions::Collisions(Vector3 terrn_size)
    : m_terrain_size(terrn_size)
    , hashtable_height(HASH_SIZE, std::numeric_limits<float>::lowest())
    , hashtable(HASH_SIZE)
{
    hashmask = (1u << HASH_POWER) - 1u;
    initBuiltinDefaultModels();
    defaultgm = getGroundModelByString("concrete");
    defaultgroundgm = getGroundModelByString("asphalt");
    if (!defaultgroundgm) defaultgroundgm = getGroundModelByString("gravel");
}

void Collisions::initBuiltinDefaultModels()
{
    const char* defaultCfg =
        "[general]\nversion = 3\n"
        "[concrete]\nadhesion velocity = 3.0\nstatic friction coefficient = 1.2\nsliding friction coefficient = 0.75\nhydrodynamic friction = 0.01\nstribeck velocity = 6\nalpha = 2\nstrength = 1\n"
        "[asphalt]\nadhesion velocity = 3.0\nstatic friction coefficient = 1.2\nsliding friction coefficient = 0.75\nhydrodynamic friction = 0.01\nstribeck velocity = 6\nalpha = 2\nstrength = 1\n"
        "[gravel]\nadhesion velocity = 3.0\nstatic friction coefficient = 1.2\nsliding friction coefficient = 0.75\nhydrodynamic friction = 0.01\nstribeck velocity = 6\nalpha = 2\nstrength = 1\n"
        "[dirt]\nadhesion velocity = 3.0\nstatic friction coefficient = 1.0\nsliding friction coefficient = 0.7\nhydrodynamic friction = 0.008\nstribeck velocity = 4\nalpha = 2\nstrength = 1\n"
        "[grass]\nadhesion velocity = 3.0\nstatic friction coefficient = 0.95\nsliding friction coefficient = 0.65\nhydrodynamic friction = 0.007\nstribeck velocity = 7\nalpha = 2\nstrength = 1\n"
        "[mud]\nadhesion velocity = 3.0\nstatic friction coefficient = 0.04\nsliding friction coefficient = 0.025\nhydrodynamic friction = 0.0001\nstribeck velocity = 9\nsolid ground level = 0.05\nfluid density = 200\nflow consistency index = 200\nflow behavior index = 0.001\ndrag anisotropy = 0.005\n";
    loadGroundModelsFromText(defaultCfg);
}

void Collisions::parseIniSection(const std::string& content, const std::string& targetModel)
{
    std::istringstream iss(content);
    std::string line;
    std::string secName;

    while (std::getline(iss, line))
    {
        auto semi = line.find(';');
        if (semi != std::string::npos) line = line.substr(0, semi);
        StringUtil::trim(line);
        if (line.empty()) continue;

        if (line.front() == '[' && line.back() == ']')
        {
            secName = line.substr(1, line.size() - 2);
            StringUtil::trim(secName);
            continue;
        }
        if (secName.empty()) continue;
        if (!targetModel.empty() && secName != targetModel) continue;

        auto eq = line.find('=');
        if (eq == std::string::npos) continue;
        String kname = line.substr(0, eq);
        String kvalue = line.substr(eq + 1);
        StringUtil::trim(kname);
        StringUtil::trim(kvalue);

        if (secName == "general" || secName == "config")
        {
            if (kname == "version") collision_version = StringConverter::parseInt(kvalue, 3);
            continue;
        }

        if (ground_models.find(secName) == ground_models.end())
        {
            ground_model_t gm;
            std::strncpy(gm.name, secName.c_str(), 255);
            ground_models[secName] = gm;
        }

        ground_model_t& gm = ground_models[secName];
        if (kname == "adhesion velocity") gm.va = StringConverter::parseReal(kvalue);
        else if (kname == "static friction coefficient") gm.ms = StringConverter::parseReal(kvalue);
        else if (kname == "sliding friction coefficient") gm.mc = StringConverter::parseReal(kvalue);
        else if (kname == "hydrodynamic friction") gm.t2 = StringConverter::parseReal(kvalue);
        else if (kname == "stribeck velocity") gm.vs = StringConverter::parseReal(kvalue);
        else if (kname == "alpha") gm.alpha = StringConverter::parseReal(kvalue);
        else if (kname == "strength") gm.strength = StringConverter::parseReal(kvalue);
        else if (kname == "fluid density") gm.fluid_density = StringConverter::parseReal(kvalue);
        else if (kname == "flow consistency index") gm.flow_consistency_index = StringConverter::parseReal(kvalue);
        else if (kname == "flow behavior index") gm.flow_behavior_index = StringConverter::parseReal(kvalue);
        else if (kname == "solid ground level") gm.solid_ground_level = StringConverter::parseReal(kvalue);
        else if (kname == "drag anisotropy") gm.drag_anisotropy = StringConverter::parseReal(kvalue);
        else if (kname == "base") std::strncpy(gm.basename, kvalue.c_str(), 255);
        else if (kname == "fx_type")
        {
            if (kvalue == "PARTICLE") gm.fx_type = FX_PARTICLE;
            else if (kvalue == "HARD") gm.fx_type = FX_HARD;
            else if (kvalue == "DUSTY") gm.fx_type = FX_DUSTY;
            else if (kvalue == "CLUMPY") gm.fx_type = FX_CLUMPY;
        }
        else if (kname == "fx_particle_name") std::strncpy(gm.particle_name, kvalue.c_str(), 255);
        else if (kname == "fx_colour") gm.fx_colour = StringConverter::parseColourValue(kvalue);
    }
}

int Collisions::loadGroundModelsFromText(const std::string& content)
{
    parseIniSection(content);
    for (auto& kv : ground_models)
    {
        if (kv.second.basename[0] == '\0') continue;
        auto baseIt = ground_models.find(kv.second.basename);
        if (baseIt == ground_models.end()) continue;
        kv.second = baseIt->second;
        std::strncpy(kv.second.name, kv.first.c_str(), 255);
        parseIniSection(content, kv.first);
    }
    defaultgm = getGroundModelByString("concrete");
    defaultgroundgm = getGroundModelByString("asphalt");
    if (!defaultgroundgm) defaultgroundgm = getGroundModelByString("gravel");
    return 0;
}

int Collisions::loadGroundModelsConfigFile(const std::string& filename)
{
    std::ifstream ifs(filename);
    if (!ifs.is_open()) return 1;
    std::ostringstream oss;
    oss << ifs.rdbuf();
    return loadGroundModelsFromText(oss.str());
}

ground_model_t* Collisions::getGroundModelByString(const String& name)
{
    auto it = ground_models.find(name);
    if (it == ground_models.end()) return nullptr;
    return &it->second;
}

unsigned int Collisions::hashfunc(unsigned int cellid) const
{
    unsigned int hash = 0;
    for (int i = 0; i < 4; i++)
    {
        hash ^= s_sbox[(cellid >> (i * 8)) & 0xFFu];
        hash *= 3;
    }
    return hash & hashmask;
}

void Collisions::hash_add(int cell_x, int cell_z, int value, float h)
{
    unsigned int cell_id = (static_cast<unsigned int>(cell_x) << 16) + static_cast<unsigned int>(cell_z);
    unsigned int pos = hashfunc(cell_id);
    hashtable[pos].emplace_back(cell_id, value);
    hashtable_height[pos] = std::max(hashtable_height[pos], h);
}

int Collisions::hash_find(int cell_x, int cell_z) const
{
    unsigned int cell_id = (static_cast<unsigned int>(cell_x) << 16) + static_cast<unsigned int>(cell_z);
    return static_cast<int>(hashfunc(cell_id));
}

int Collisions::addCollisionBox(
    bool rotating,
    bool virt,
    Vector3 pos,
    Vector3 rot,
    Vector3 l,
    Vector3 h,
    Vector3 sr,
    Vector3 sc)
{
    Quaternion rotation = Quaternion(Degree(rot.x), Vector3::UNIT_X) * Quaternion(Degree(rot.y), Vector3::UNIT_Y) * Quaternion(Degree(rot.z), Vector3::UNIT_Z);
    int coll_box_index = static_cast<int>(m_collision_boxes.size());
    collision_box_t coll_box;
    coll_box.enabled = true;
    coll_box.relo = l * sc;
    coll_box.rehi = h * sc;
    coll_box.selfcenter = (coll_box.relo + coll_box.rehi) * 0.5f;
    coll_box.center = pos;
    coll_box.virt = virt;

    if (rotating)
    {
        coll_box.selfrotated = true;
        coll_box.selfrot = Quaternion(Degree(sr.x), Vector3::UNIT_X) * Quaternion(Degree(sr.y), Vector3::UNIT_Y) * Quaternion(Degree(sr.z), Vector3::UNIT_Z);
        coll_box.selfunrot = coll_box.selfrot.Inverse();
    }

    if (std::fabs(rot.x) >= 0.0001f || std::fabs(rot.y) >= 0.0001f || std::fabs(rot.z) >= 0.0001f)
    {
        coll_box.refined = true;
        coll_box.rot = rotation;
        coll_box.unrot = rotation.Inverse();
    }

    if (coll_box.selfrotated || coll_box.refined)
    {
        coll_box.debug_verts[0] = Vector3(l.x, l.y, l.z) * sc;
        coll_box.debug_verts[1] = Vector3(h.x, l.y, l.z) * sc;
        coll_box.debug_verts[2] = Vector3(l.x, h.y, l.z) * sc;
        coll_box.debug_verts[3] = Vector3(h.x, h.y, l.z) * sc;
        coll_box.debug_verts[4] = Vector3(l.x, l.y, h.z) * sc;
        coll_box.debug_verts[5] = Vector3(h.x, l.y, h.z) * sc;
        coll_box.debug_verts[6] = Vector3(l.x, h.y, h.z) * sc;
        coll_box.debug_verts[7] = Vector3(h.x, h.y, h.z) * sc;

        if (coll_box.selfrotated)
        {
            for (int i = 0; i < 8; i++)
                coll_box.debug_verts[i] = coll_box.selfrot * (coll_box.debug_verts[i] - coll_box.selfcenter) + coll_box.selfcenter;
        }
        if (coll_box.refined)
        {
            for (int i = 0; i < 8; i++)
                coll_box.debug_verts[i] = coll_box.rot * coll_box.debug_verts[i];
        }
        coll_box.lo = coll_box.debug_verts[0];
        coll_box.hi = coll_box.debug_verts[0];
        for (int i = 1; i < 8; i++)
        {
            coll_box.lo.makeFloor(coll_box.debug_verts[i]);
            coll_box.hi.makeCeil(coll_box.debug_verts[i]);
        }
        coll_box.lo += pos;
        coll_box.hi += pos;
    }
    else
    {
        coll_box.lo = pos + coll_box.relo;
        coll_box.hi = pos + coll_box.rehi;
        Vector3 d = (coll_box.rehi - coll_box.relo);
        coll_box.debug_verts[0] = coll_box.relo;
        coll_box.debug_verts[1] = coll_box.relo + Vector3(d.x, 0, 0);
        coll_box.debug_verts[2] = coll_box.relo + Vector3(0, d.y, 0);
        coll_box.debug_verts[3] = coll_box.relo + Vector3(d.x, d.y, 0);
        coll_box.debug_verts[4] = coll_box.relo + Vector3(0, 0, d.z);
        coll_box.debug_verts[5] = coll_box.relo + Vector3(d.x, 0, d.z);
        coll_box.debug_verts[6] = coll_box.relo + Vector3(0, d.y, d.z);
        coll_box.debug_verts[7] = coll_box.relo + Vector3(d.x, d.y, d.z);
    }

    int ilo_x = Math::Clamp(static_cast<int>(std::floor(coll_box.lo.x / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL);
    int ilo_z = Math::Clamp(static_cast<int>(std::floor(coll_box.lo.z / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL);
    int ihi_x = Math::Clamp(static_cast<int>(std::floor(coll_box.hi.x / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL);
    int ihi_z = Math::Clamp(static_cast<int>(std::floor(coll_box.hi.z / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL);

    for (int i = ilo_x; i <= ihi_x; i++)
        for (int j = ilo_z; j <= ihi_z; j++)
            hash_add(i, j, coll_box_index, coll_box.hi.y);

    m_collision_aab.merge(AxisAlignedBox(coll_box.lo, coll_box.hi));
    m_collision_boxes.push_back(coll_box);
    return coll_box_index;
}

int Collisions::addCollisionTri(Vector3 p1, Vector3 p2, Vector3 p3, ground_model_t* gm)
{
    int new_tri_index = static_cast<int>(m_collision_tris.size());
    collision_tri_t new_tri;
    new_tri.a = p1;
    new_tri.b = p2;
    new_tri.c = p3;
    new_tri.gm = gm ? gm : defaultgm;
    new_tri.enabled = true;

    Vector3 bx = p2 - p1;
    Vector3 by = p3 - p1;
    Vector3 bz = bx.crossProduct(by);
    bz.normalise();
    new_tri.reverse.SetColumn(0, bx);
    new_tri.reverse.SetColumn(1, by);
    new_tri.reverse.SetColumn(2, bz);
    new_tri.forward = new_tri.reverse.Inverse();

    new_tri.aab.merge(p1);
    new_tri.aab.merge(p2);
    new_tri.aab.merge(p3);
    new_tri.aab.setMinimum(new_tri.aab.getMinimum() - 0.1f);
    new_tri.aab.setMaximum(new_tri.aab.getMaximum() + 0.1f);

    int ilo_x = Math::Clamp(static_cast<int>(std::floor(new_tri.aab.getMinimum().x / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL);
    int ilo_z = Math::Clamp(static_cast<int>(std::floor(new_tri.aab.getMinimum().z / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL);
    int ihi_x = Math::Clamp(static_cast<int>(std::floor(new_tri.aab.getMaximum().x / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL);
    int ihi_z = Math::Clamp(static_cast<int>(std::floor(new_tri.aab.getMaximum().z / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL);

    for (int i = ilo_x; i <= ihi_x; i++)
        for (int j = ilo_z; j <= ihi_z; j++)
            hash_add(i, j, new_tri_index + hash_coll_element_t::ELEMENT_TRI_BASE_INDEX, new_tri.aab.getMaximum().y);

    m_collision_tris.push_back(new_tri);
    return new_tri_index;
}

bool Collisions::groundCollision(node_t* node, float dt)
{
    if (!m_terrain) return false;
    Real v = m_terrain->getHeightAt(node->AbsPosition.x, node->AbsPosition.z);
    if (v > node->AbsPosition.y)
    {
        std::string gmName = m_terrain->getGroundModelNameAt(node->AbsPosition.x, node->AbsPosition.z);
        ground_model_t* ogm = gmName.empty() ? nullptr : getGroundModelByString(gmName);
        if (!ogm) ogm = defaultgroundgm;
        Vector3 normal = m_terrain->getNormalAt(node->AbsPosition.x, v, node->AbsPosition.z);
        node->Forces += primitiveCollision(node, node->Velocity, node->mass, normal, dt, ogm, v - node->AbsPosition.y);
        node->nd_last_collision_gm = ogm;
        return true;
    }
    return false;
}

bool Collisions::nodeCollision(node_t* node, float dt)
{
    int refx = static_cast<int>(std::floor(node->AbsPosition.x / static_cast<float>(CELL_SIZE)));
    int refz = static_cast<int>(std::floor(node->AbsPosition.z / static_cast<float>(CELL_SIZE)));
    if (refx < 0 || refz < 0 || refx > MAXIMUM_CELL || refz > MAXIMUM_CELL)
        return false;

    int hash = hash_find(refx, refz);
    unsigned int cell_id = (static_cast<unsigned int>(refx) << 16) + static_cast<unsigned int>(refz);

    if (node->AbsPosition.y > hashtable_height[hash])
        return false;

    collision_tri_t* minctri = nullptr;
    float minctridist = 100.0f;
    bool contacted = false;

    const size_t num_elements = hashtable[hash].size();
    for (size_t k = 0; k < num_elements; k++)
    {
        if (hashtable[hash][k].cell_id != cell_id)
            continue;

        if (hashtable[hash][k].IsCollisionBox())
        {
            collision_box_t* cbox = &m_collision_boxes[hashtable[hash][k].element_index];
            if (!cbox->enabled || cbox->virt)
                continue;

            if (node->AbsPosition > cbox->lo && node->AbsPosition < cbox->hi)
            {
                if (cbox->refined || cbox->selfrotated)
                {
                    Vector3 Pos = node->AbsPosition - cbox->center;
                    if (cbox->refined) Pos = cbox->unrot * Pos;
                    if (cbox->selfrotated) Pos = cbox->selfunrot * (Pos - cbox->selfcenter) + cbox->selfcenter;

                    if (Pos > cbox->relo && Pos < cbox->rehi)
                    {
                        contacted = true;
                        float t = cbox->rehi.z - Pos.z;
                        float min = Pos.z - cbox->relo.z;
                        Vector3 normal(0, 0, -1);
                        if (t < min) { min = t; normal = Vector3(0, 0, 1); }
                        t = Pos.x - cbox->relo.x;
                        if (t < min) { min = t; normal = Vector3(-1, 0, 0); }
                        t = cbox->rehi.x - Pos.x;
                        if (t < min) { min = t; normal = Vector3(1, 0, 0); }
                        t = Pos.y - cbox->relo.y;
                        if (t < min) { min = t; normal = Vector3(0, -1, 0); }
                        t = cbox->rehi.y - Pos.y;
                        if (t < min) { min = t; normal = Vector3(0, 1, 0); }

                        if (cbox->selfrotated) normal = cbox->selfrot * normal;
                        if (cbox->refined) normal = cbox->rot * normal;

                        node->Forces += primitiveCollision(node, node->Velocity, node->mass, normal, dt, defaultgm, min);
                        node->nd_last_collision_gm = defaultgm;
                    }
                }
                else
                {
                    contacted = true;
                    float t = cbox->hi.z - node->AbsPosition.z;
                    float min = node->AbsPosition.z - cbox->lo.z;
                    Vector3 normal(0, 0, -1);
                    if (t < min) { min = t; normal = Vector3(0, 0, 1); }
                    t = node->AbsPosition.x - cbox->lo.x;
                    if (t < min) { min = t; normal = Vector3(-1, 0, 0); }
                    t = cbox->hi.x - node->AbsPosition.x;
                    if (t < min) { min = t; normal = Vector3(1, 0, 0); }
                    t = node->AbsPosition.y - cbox->lo.y;
                    if (t < min) { min = t; normal = Vector3(0, -1, 0); }
                    t = cbox->hi.y - node->AbsPosition.y;
                    if (t < min) { min = t; normal = Vector3(0, 1, 0); }

                    node->Forces += primitiveCollision(node, node->Velocity, node->mass, normal, dt, defaultgm, min);
                    node->nd_last_collision_gm = defaultgm;
                }
            }
        }
        else
        {
            const int ctri_index = hashtable[hash][k].element_index - hash_coll_element_t::ELEMENT_TRI_BASE_INDEX;
            collision_tri_t* ctri = &m_collision_tris[ctri_index];
            if (!ctri->enabled) continue;
            if (node->AbsPosition.y > ctri->aab.getMaximum().y || node->AbsPosition.y < ctri->aab.getMinimum().y ||
                node->AbsPosition.x > ctri->aab.getMaximum().x || node->AbsPosition.x < ctri->aab.getMinimum().x ||
                node->AbsPosition.z > ctri->aab.getMaximum().z || node->AbsPosition.z < ctri->aab.getMinimum().z)
                continue;

            Vector3 point = ctri->forward * (node->AbsPosition - ctri->a);
            if (point.x >= 0 && point.y >= 0 && (point.x + point.y) <= 1.0f && point.z < 0 && point.z > -0.1f)
            {
                if (-point.z < minctridist)
                {
                    minctri = ctri;
                    minctridist = -point.z;
                }
            }
        }
    }

    if (minctri)
    {
        contacted = true;
        Vector3 normal = minctri->reverse * Vector3::UNIT_Z;
        node->Forces += primitiveCollision(node, node->Velocity, node->mass, normal, dt, minctri->gm, minctridist);
        node->nd_last_collision_gm = minctri->gm;
    }

    return contacted;
}

Vector3 RoR::primitiveCollision(node_t* node, Vector3 velocity, float mass, Vector3 normal, float dt, ground_model_t* gm, float penetration)
{
    if (!gm) return Vector3::ZERO;
    Vector3 force = Vector3::ZERO;
    float Vnormal = velocity.dotProduct(normal);
    float Fnormal = node->Forces.dotProduct(normal);

    if (gm->solid_ground_level != 0.0f && penetration >= 0.0f)
    {
        float Vsquared = velocity.squaredLength();
        float m = gm->flow_consistency_index * approx_pow(Vsquared, (gm->flow_behavior_index - 1.0f) * 0.5f);
        Vector3 Fdrag = velocity * (-m * node->surface_coef);

        if (gm->drag_anisotropy < 1.0f && Vnormal > 0.0f)
        {
            float da_factor = (Vsquared > gm->va * gm->va) ? 1.0f : (Vsquared / std::max(1e-6f, gm->va * gm->va));
            Fdrag += (Vnormal * m * (1.0f - gm->drag_anisotropy) * da_factor) * normal;
        }
        force += Fdrag;

        float Fboyancy = gm->fluid_density * penetration * (-DEFAULT_GRAVITY) * node->volume_coef;
        if (gm->flow_behavior_index < 1.0f && Vnormal >= 0.0f)
        {
            if (Fnormal < 0.0f && Fboyancy > -Fnormal)
                Fboyancy = -Fnormal;
        }
        force += Fboyancy * normal;
    }

    if (penetration >= gm->solid_ground_level)
    {
        float Freaction = -Fnormal;
        if (Vnormal < 0.0f)
        {
            float penetration_depth = gm->solid_ground_level - penetration;
            Freaction -= (0.8f * Vnormal + 0.2f * penetration_depth / dt) * mass / dt;
        }
        if (Freaction > 0.0f)
        {
            Vector3 slipf = node->Forces - Fnormal * normal;
            Vector3 slip = velocity - Vnormal * normal;
            float slipv = slip.normalise();
            float Greaction = Freaction * gm->strength * node->friction_coef;
            float msGreaction = gm->ms * Greaction;

            if (slipv < gm->va && Greaction > 0.0f && slipf.squaredLength() <= msGreaction * msGreaction)
            {
                float ff = -msGreaction * (1.0f - approx_exp(-slipv / std::max(1e-6f, gm->va)));
                force += Freaction * normal + ff * slip - slipf;
            }
            else
            {
                float g = gm->mc + (gm->ms - gm->mc) * approx_exp(-approx_pow(slipv / std::max(1e-6f, gm->vs), gm->alpha));
                float ff = -(g + std::min(gm->t2 * slipv, 5.0f)) * Greaction;
                force += Freaction * normal + ff * slip;
            }
            node->nd_avg_collision_slip = node->nd_avg_collision_slip * 0.995f + slipv * 0.005f;
            node->nd_last_collision_slip = slipv * slip;
            node->nd_last_collision_force = std::min(-Freaction, 0.0f) * normal;
        }
    }

    return force;
}
