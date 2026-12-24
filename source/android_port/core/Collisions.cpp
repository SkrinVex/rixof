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
#include <array>
#include <cmath>
#include <cstring>
#include <fstream>
#include <limits>
#include <sstream>
#include <thread>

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
    m_gm_asphalt = getGroundModelByString("asphalt");
    m_gm_concrete = getGroundModelByString("concrete");
    m_gm_gravel = getGroundModelByString("gravel");
}

void Collisions::initBuiltinDefaultModels()
{
    // Exact upstream Rigs of Rods ground_models.cfg defaults (+ dirt & mud for off-road maps)
    const char* defaultCfg =
        "[general]\nversion = 3\n"
        "[concrete]\nadhesion velocity = 3.0\nstatic friction coefficient = 1.2\nsliding friction coefficient = 0.75\nhydrodynamic friction = 0.01\nstribeck velocity = 6\nalpha = 2\nstrength = 1\nfx_type = HARD\nfx_particle_name = tracks/Dust\n"
        "[asphalt]\nadhesion velocity = 3.0\nstatic friction coefficient = 1.2\nsliding friction coefficient = 0.75\nhydrodynamic friction = 0.01\nstribeck velocity = 6\nalpha = 2\nstrength = 1\nfx_type = HARD\nfx_particle_name = tracks/Dust\n"
        "[gravel]\nadhesion velocity = 3.0\nstatic friction coefficient = 0.85\nsliding friction coefficient = 0.6\nhydrodynamic friction = 0.006\nstribeck velocity = 3\nalpha = 2\nstrength = 1\nfx_type = DUSTY\nfx_particle_name = tracks/Dust\nfx_colour = 0.83, 0.71, 0.64\n"
        "[rock]\nadhesion velocity = 3.0\nstatic friction coefficient = 0.95\nsliding friction coefficient = 0.7\nhydrodynamic friction = 0.007\nstribeck velocity = 8\nalpha = 2\nstrength = 1\nfx_type = HARD\nfx_particle_name = tracks/Dust\nfx_colour = 0.83, 0.71, 0.64\n"
        "[sand]\nadhesion velocity = 3.0\nstatic friction coefficient = 0.7\nsliding friction coefficient = 0.55\nhydrodynamic friction = 0.0001\nstribeck velocity = 9\nalpha = 2\nstrength = 1\nfx_type = DUSTY\nfx_particle_name = tracks/Dust\nfx_colour = 0.93, 0.81, 0.64\n"
        "[dirt]\nadhesion velocity = 3.0\nstatic friction coefficient = 0.88\nsliding friction coefficient = 0.62\nhydrodynamic friction = 0.008\nstribeck velocity = 4\nalpha = 2\nstrength = 1\nfx_type = DUSTY\nfx_particle_name = tracks/Dust\nfx_colour = 0.73, 0.61, 0.54\n"
        "[dirt_road]\nadhesion velocity = 3.0\nstatic friction coefficient = 1.0\nsliding friction coefficient = 0.68\nhydrodynamic friction = 0.008\nstribeck velocity = 4\nalpha = 2\nstrength = 1\nfx_type = DUSTY\nfx_particle_name = tracks/Dust\nfx_colour = 0.73, 0.61, 0.54\n"
        "[grass]\nadhesion velocity = 3.0\nstatic friction coefficient = 0.8\nsliding friction coefficient = 0.55\nhydrodynamic friction = 0.005\nstribeck velocity = 7\nalpha = 2\nstrength = 1\nfx_type = DUSTY\nfx_particle_name = tracks/Dust\nfx_colour = 0.83, 0.71, 0.64\n"
        "[ice]\nadhesion velocity = 1.0\nstatic friction coefficient = 0.3\nsliding friction coefficient = 0.2\nhydrodynamic friction = 0.0001\nstribeck velocity = 3\nalpha = 2\nstrength = 1\nfx_type = NONE\n"
        "[snow]\nadhesion velocity = 2.0\nstatic friction coefficient = 0.65\nsliding friction coefficient = 0.4\nhydrodynamic friction = 0.004\nstribeck velocity = 6\nalpha = 2\nstrength = 1\nfx_type = CLUMPY\nfx_particle_name = tracks/Clump\nfx_colour = 1, 1, 1\n"
        "[metal]\nadhesion velocity = 3.0\nstatic friction coefficient = 0.7\nsliding friction coefficient = 0.4\nhydrodynamic friction = 0.001\nstribeck velocity = 3\nalpha = 2\nstrength = 1\nfx_type = HARD\nfx_particle_name = tracks/Sparks\n"
        "[mud]\nadhesion velocity = 3.0\nstatic friction coefficient = 0.04\nsliding friction coefficient = 0.025\nhydrodynamic friction = 0.0001\nstribeck velocity = 9\nfx_type = CLUMPY\nfx_particle_name = tracks/Clump\nfx_colour = 0.42, 0.32, 0.22\nsolid ground level = 0.05\nfluid density = 200\nflow consistency index = 200\nflow behavior index = 0.001\ndrag anisotropy = 0.005\n"
        "[mud_bottom]\nadhesion velocity = 2.0\nstatic friction coefficient = 0.34\nsliding friction coefficient = 0.26\nhydrodynamic friction = 0.0001\nstribeck velocity = 4\nalpha = 2\nstrength = 1\nfx_type = CLUMPY\nfx_particle_name = tracks/Clump\nfx_colour = 0.30, 0.22, 0.15\n"
        "[lava]\nadhesion velocity = 2.0\nstatic friction coefficient = 0.25\nsliding friction coefficient = 0.16\nhydrodynamic friction = 0.005\nstribeck velocity = 4\nalpha = 2\nstrength = 0.65\nfx_type = CLUMPY\nfx_particle_name = tracks/Sparks\nfx_colour = 1.0, 0.35, 0.05\n";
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
            else if (kvalue == "NONE") gm.fx_type = 0;
        }
        else if (kname == "fx_particle_name") std::strncpy(gm.particle_name, kvalue.c_str(), 255);
        else if (kname == "fx_colour") gm.fx_colour = StringConverter::parseColourValue(kvalue);
        else if (kname == "fx_particle_amount") gm.fx_particle_amount = StringConverter::parseInt(kvalue, 20);
        else if (kname == "fx_particle_min_velo") gm.fx_particle_min_velo = StringConverter::parseReal(kvalue);
        else if (kname == "fx_particle_max_velo") gm.fx_particle_max_velo = StringConverter::parseReal(kvalue);
        else if (kname == "fx_particle_fade") gm.fx_particle_fade = StringConverter::parseReal(kvalue);
        else if (kname == "fx_particle_timedelta") gm.fx_particle_timedelta = StringConverter::parseReal(kvalue);
        else if (kname == "fx_particle_velo_factor") gm.fx_particle_velo_factor = StringConverter::parseReal(kvalue);
        else if (kname == "fx_particle_ttl") gm.fx_particle_ttl = StringConverter::parseReal(kvalue);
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
    m_gm_asphalt = getGroundModelByString("asphalt");
    m_gm_concrete = getGroundModelByString("concrete");
    m_gm_gravel = getGroundModelByString("gravel");
    m_gm_sand = getGroundModelByString("sand");
    m_gm_rock = getGroundModelByString("rock");
    m_gm_dirt = getGroundModelByString("dirt");
    m_gm_grass = getGroundModelByString("grass");
    m_gm_mud = getGroundModelByString("mud");
    m_gm_mud_floor = getGroundModelByString("mud_bottom");
    m_gm_lava = getGroundModelByString("lava");
    for (auto& kv : ground_models)
    {
        String n = kv.first;
        StringUtil::toLowerCase(n);
        kv.second.winter_class = n.find("ice") != String::npos ? 3
                               : n.find("packed") != String::npos ? 2
                               : n.find("snow") != String::npos ? 1 : 0;
        // Wet against dry, sliding tyres on real roads: asphalt loses about a quarter, grass and clay more, sand gains.
        const auto has = [&](const char* s) { return n.find(s) != String::npos; };
        kv.second.is_lava = has("lava") || has("magma");
        const bool hard = has("asphalt") || has("concrete") || (has("road") && !has("dirt")) || has("tarmac") || has("pavement");
        kv.second.holds_water = hard && !kv.second.is_lava;
        kv.second.wet_grip = kv.second.winter_class || kv.second.is_lava || has("water") || has("mud") ? 1.f
                           : hard ? 0.74f : has("metal") ? 0.55f : has("rock") ? 0.70f : has("grass") ? 0.66f
                           : has("sand") ? 1.05f : has("gravel") ? 0.88f : has("dirt") ? (has("road") ? 0.76f : 0.68f) : 0.80f;
    }
    setWinterMode(m_winter);
    return 0;
}

void Collisions::setWinterMode(bool on)
{
    m_winter = on;
    m_winter_remap.clear();
    if (!on)
        return;
    ground_model_t* snow = getGroundModelByString("snow");
    ground_model_t* packed = getGroundModelByString("packed_snow");
    if (!packed)
        packed = snow;
    if (!snow)
        return;
    for (auto& kv : ground_models)
    {
        String n = kv.first;
        StringUtil::toLowerCase(n);
        const auto has = [&](const char* s) { return n.find(s) != String::npos; };
        if (has("snow") || has("ice") || has("metal") || has("water") || has("lava") || has("magma"))
            continue;
        const bool road = has("asphalt") || has("concrete") || has("road") || has("tarmac") || has("pavement");
        m_winter_remap[&kv.second] = road ? packed : snow;
    }
}

float GroundWeather::at(float x, float z) const
{
    if (noise.size() != static_cast<size_t>(NOISE) * NOISE) return 0.5f;
    // As the graphics card reads it: between the middles of the texels, over the edge on the other side.
    const float u = x * SCALE * NOISE - 0.5f, v = z * SCALE * NOISE - 0.5f;
    const float fu = std::floor(u), fv = std::floor(v);
    const int i = static_cast<int>(fu) & (NOISE - 1), j = static_cast<int>(fv) & (NOISE - 1);
    const int i1 = (i + 1) & (NOISE - 1), j1 = (j + 1) & (NOISE - 1);
    const float a = u - fu, b = v - fv;
    const float top = noise[j * NOISE + i] * (1.f - a) + noise[j * NOISE + i1] * a;
    const float low = noise[j1 * NOISE + i] * (1.f - a) + noise[j1 * NOISE + i1] * a;
    return (top * (1.f - b) + low * b) * (1.f / 255.f);
}

float GroundWeather::patch(float x, float z, float amount) const
{
    if (amount <= 0.f) return 0.f;
    const float t = std::clamp((at(x, z) - edge(amount)) / 0.07f, 0.f, 1.f);
    return t * t * (3.f - 2.f * t);
}

float GroundWeather::puddle(float x, float z, bool soft) const
{
    if (!soft || puddles <= 0.f) return patch(x, z, puddles);
    // The wheels are in the ruts. The fine pattern is the same picture, read closer.
    const float fine = at(x * (0.16f / SCALE) + 0.21f / SCALE, z * (0.16f / SCALE) + 0.67f / SCALE);
    const float t = std::clamp((at(x, z) + (fine - 0.5f) * 0.30f + 0.06f - edge(puddles)) / 0.05f, 0.f, 1.f);
    return t * t * (3.f - 2.f * t);
}

float Collisions::weatherGrip(const ground_model_t* gm, float x, float z, float normalY, float speed, bool tyre, uint8_t kind) const
{
    if (!gm || normalY < 0.5f) return 1.f;
    const float flat = std::clamp((normalY - 0.90f) / 0.07f, 0.f, 1.f);
    if (m_winter)
    {
        // Rain on frozen ground: a glaze that lies in patches, on roads much more than on loose snow.
        if (m_weather.ice <= 0.f || (gm->winter_class != 1 && gm->winter_class != 2)) return 1.f;
        const float glaze = m_weather.patch(x, z, m_weather.ice) * std::max(flat, 0.35f) * (gm->winter_class == 2 ? 1.f : 0.45f);
        if (glaze <= 0.f) return 1.f;
        constexpr float ICE = 0.24f;
        float slick = ICE / std::max(gm->ms, 0.1f);
        if (tyre) slick *= TyreSurfaceGrip(kind, 3) / TyreSurfaceGrip(kind, gm->winter_class);
        return 1.f + glaze * (std::min(slick, 1.f) - 1.f);
    }
    float g = 1.f + m_weather.wet * (gm->wet_grip - 1.f);
    if (tyre && gm->holds_water && m_weather.puddles > 0.f)
    {
        // In standing water a tyre starts to float, the faster the more.
        const float pool = m_weather.patch(x, z, m_weather.puddles) * flat;
        const float t = std::clamp((speed - 15.f) / 20.f, 0.f, 1.f);
        g *= 1.f - pool * (0.06f + 0.50f * t * t * (3.f - 2.f * t));
    }
    return g;
}

float Collisions::coverHeightAt(float x, float z) const
{
    float best = m_terrain ? m_terrain->getHeightAt(x, z) : 0.0f;
    const int refx = static_cast<int>(std::floor(x / static_cast<float>(CELL_SIZE)));
    const int refz = static_cast<int>(std::floor(z / static_cast<float>(CELL_SIZE)));
    if (refx < 0 || refz < 0 || refx > MAXIMUM_CELL || refz > MAXIMUM_CELL) return best;
    const unsigned int cell_id = (static_cast<unsigned int>(refx) << 16) + static_cast<unsigned int>(refz);
    for (const auto& elem : hashtable[hash_find(refx, refz)])
    {
        if (elem.cell_id != cell_id) continue;
        if (elem.IsCollisionBox())
        {
            const collision_box_t& box = m_collision_boxes[elem.element_index];
            if (box.enabled && !box.virt && x >= box.lo.x && x <= box.hi.x && z >= box.lo.z && z <= box.hi.z) best = std::max(best, box.hi.y);
            continue;
        }
        const collision_tri_t& tri = m_collision_tris[elem.element_index - hash_coll_element_t::ELEMENT_TRI_BASE_INDEX];
        if (!tri.enabled || tri.aab.getMaximum().y <= best) continue;
        const Vector3 e1 = tri.b - tri.a, e2 = tri.c - tri.a;
        const float denom = e1.x * e2.z - e1.z * e2.x;
        if (std::fabs(denom) < 1e-5f) continue;
        const float px = x - tri.a.x, pz = z - tri.a.z;
        const float u = (px * e2.z - pz * e2.x) / denom, v = (e1.x * pz - e1.z * px) / denom;
        if (u >= -1e-4f && v >= -1e-4f && u + v <= 1.0001f) best = std::max(best, tri.a.y + u * e1.y + v * e2.y);
    }
    return best;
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
    if (it != ground_models.end()) return &it->second;
    String low = name;
    StringUtil::toLowerCase(low);
    it = ground_models.find(low);
    if (it != ground_models.end()) return &it->second;
    return nullptr;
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
    Vector3 sc,
    ground_model_t* gm)
{
    Quaternion rotation = Quaternion(Degree(rot.x), Vector3::UNIT_X) * Quaternion(Degree(rot.y), Vector3::UNIT_Y) * Quaternion(Degree(rot.z), Vector3::UNIT_Z);
    int coll_box_index = static_cast<int>(m_collision_boxes.size());
    collision_box_t coll_box;
    coll_box.enabled = true;
    coll_box.relo = l * sc;
    coll_box.rehi = h * sc;
    // Ensure lo <= hi per axis even if negative scale flips bounds
    if (coll_box.relo.x > coll_box.rehi.x) std::swap(coll_box.relo.x, coll_box.rehi.x);
    if (coll_box.relo.y > coll_box.rehi.y) std::swap(coll_box.relo.y, coll_box.rehi.y);
    if (coll_box.relo.z > coll_box.rehi.z) std::swap(coll_box.relo.z, coll_box.rehi.z);
    coll_box.selfcenter = (coll_box.relo + coll_box.rehi) * 0.5f;
    coll_box.center = pos;
    coll_box.virt = virt;
    coll_box.gm = gm ? gm : defaultgm;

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
    ground_model_t* effGm = gm ? gm : defaultgm;
    if (effGm && effGm->is_lava)
    {
        LavaTri lt;
        lt.a = p1; lt.b = p2; lt.c = p3;
        lt.minX = std::min({p1.x, p2.x, p3.x});
        lt.maxX = std::max({p1.x, p2.x, p3.x});
        lt.minZ = std::min({p1.z, p2.z, p3.z});
        lt.maxZ = std::max({p1.z, p2.z, p3.z});
        lt.maxY = std::max({p1.y, p2.y, p3.y});
        m_lava_tris.push_back(lt);
        m_lava_aab.merge(AxisAlignedBox(
            Vector3(lt.minX, std::min({p1.y, p2.y, p3.y}) - 12.0f, lt.minZ),
            Vector3(lt.maxX, lt.maxY + 0.10f, lt.maxZ)));
        return -1;
    }

    int new_tri_index = static_cast<int>(m_collision_tris.size());
    collision_tri_t new_tri;
    new_tri.a = p1;
    new_tri.b = p2;
    new_tri.c = p3;
    new_tri.gm = effGm;
    new_tri.enabled = true;

    Vector3 bx = p2 - p1;
    Vector3 by = p3 - p1;
    Vector3 bz = bx.crossProduct(by);
    if (bz.squaredLength() < 1e-10f)
        return -1;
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

    m_collision_aab.merge(new_tri.aab);
    m_collision_tris.push_back(new_tri);
    return new_tri_index;
}

bool Collisions::sampleLavaSurface(float x, float z, float& outSurfaceY) const
{
    if (m_lava_tris.empty() || m_lava_aab.isNull())
        return false;
    const Vector3& mn = m_lava_aab.getMinimum();
    const Vector3& mx = m_lava_aab.getMaximum();
    if (x < mn.x || x > mx.x || z < mn.z || z > mx.z)
        return false;

    bool hit = false;
    float bestY = -1e30f;
    for (const auto& lt : m_lava_tris)
    {
        if (x < lt.minX - 0.05f || x > lt.maxX + 0.05f || z < lt.minZ - 0.05f || z > lt.maxZ + 0.05f)
            continue;
        const float x0 = lt.a.x, z0 = lt.a.z;
        const float v0x = lt.c.x - x0, v0z = lt.c.z - z0;
        const float v1x = lt.b.x - x0, v1z = lt.b.z - z0;
        const float v2x = x - x0,      v2z = z - z0;
        const float det = v0x * v1z - v1x * v0z;
        if (std::fabs(det) < 1e-6f) continue;
        const float invDet = 1.0f / det;
        const float u = (v2x * v1z - v1x * v2z) * invDet;
        const float v = (v0x * v2z - v2x * v0z) * invDet;
        if (u >= -0.02f && v >= -0.02f && (u + v) <= 1.02f)
        {
            const float uc = Math::Clamp(u, 0.0f, 1.0f);
            const float vc = Math::Clamp(v, 0.0f, 1.0f - uc);
            const float y = lt.a.y + uc * (lt.c.y - lt.a.y) + vc * (lt.b.y - lt.a.y);
            if (!hit || y > bestY)
            {
                bestY = y;
                hit = true;
            }
        }
    }
    if (hit)
        outSurfaceY = bestY;
    return hit;
}

int Collisions::addCollisionMeshFromRaw(
    const std::vector<Vector3>& positions,
    const std::vector<uint32_t>& indices,
    const Vector3& pos,
    const Quaternion& q,
    const Vector3& scale,
    ground_model_t* gm)
{
    if (!gm) gm = defaultgm;
    int added = 0;
    const size_t nVerts = positions.size();
    const bool flipWinding = (scale.x * scale.y * scale.z) < 0.0f;
    std::vector<Vector3> world(nVerts);
    for (size_t i = 0; i < nVerts; ++i) world[i] = pos + q * (positions[i] * scale);
    if (!gm->is_lava)
        findPosts(world, indices, gm);
    for (size_t i = 0; i + 2 < indices.size(); i += 3)
    {
        uint32_t i0 = indices[i];
        uint32_t i1 = indices[i + 1];
        uint32_t i2 = indices[i + 2];
        if (i0 >= nVerts || i1 >= nVerts || i2 >= nVerts) continue;
        Vector3 v0 = world[i0], v1 = world[i1], v2 = world[i2];
        if (flipWinding) std::swap(v1, v2);
        if (addCollisionTri(v0, v1, v2, gm) >= 0)
            added++;
    }
    return added;
}

/// Poles, trunks, fence posts and rails that are modelled as meshes: every piece of its own that is long and thin is a post
/// for the body of a car, like the thin collision boxes are. The triangles alone only stop its nodes, and a pole that
/// got in between them holds the car as a hook does.
void Collisions::findPosts(const std::vector<Vector3>& world, const std::vector<uint32_t>& indices, ground_model_t* gm)
{
    // Same place = same corner: the pictures on a surface split its corners into several.
    std::vector<uint32_t> parent(world.size());
    std::unordered_map<uint64_t, uint32_t> corner;
    corner.reserve(world.size());
    for (uint32_t i = 0; i < parent.size(); ++i)
    {
        const auto mm = [](float v) { return static_cast<uint64_t>(static_cast<int64_t>(std::lround(v * 1000.f)) & 0x1FFFFF); };
        parent[i] = corner.emplace(mm(world[i].x) | mm(world[i].y) << 21 | mm(world[i].z) << 42, i).first->second;
    }
    const auto root = [&](uint32_t i) {
        while (parent[i] != i) i = parent[i] = parent[parent[i]];
        return i;
    };
    for (size_t i = 0; i + 2 < indices.size(); i += 3)
    {
        if (std::max({ indices[i], indices[i + 1], indices[i + 2] }) >= world.size()) continue;
        const uint32_t a = root(indices[i]);
        parent[root(indices[i + 1])] = a;
        parent[root(indices[i + 2])] = a;
    }
    constexpr size_t MOST_CORNERS = 512;
    std::unordered_map<uint32_t, std::vector<uint32_t>> pieces;
    for (uint32_t i = 0; i < parent.size(); ++i)
    {
        std::vector<uint32_t>& p = pieces[root(i)];
        if (p.size() <= MOST_CORNERS) p.push_back(i);
    }
    constexpr float WIDEST = 0.4f, SHORTEST = 0.8f, THINNEST = 0.035f, LOWEST_RAIL = 0.3f;
    for (const auto& entry : pieces)
    {
        const std::vector<uint32_t>& p = entry.second;
        if (p.size() < 6 || p.size() > MOST_CORNERS) continue;
        // Its long axis: between the two ends, each the middle of the corners there.
        Vector3 lo = world[p[0]], hi = lo;
        for (uint32_t i : p) { lo.makeFloor(world[i]); hi.makeCeil(world[i]); }
        const Vector3 size = hi - lo;
        const int d = size.x > size.y ? (size.x > size.z ? 0 : 2) : (size.y > size.z ? 1 : 2);
        if (size[d] < SHORTEST) continue;
        Vector3 low = Vector3::ZERO, high = Vector3::ZERO;
        int lows = 0, highs = 0;
        for (uint32_t i : p)
        {
            const float t = (world[i][d] - lo[d]) / size[d];
            if (t < 0.3f) { low += world[i]; ++lows; }
            if (t > 0.7f) { high += world[i]; ++highs; }
        }
        if (!lows || !highs) continue;
        low /= static_cast<float>(lows);
        const Vector3 axis = (high / static_cast<float>(highs) - low).normalisedCopy();
        const bool upright = std::fabs(axis.y) > 0.85f;
        // How wide it is seen from eight sides: a board is no post.
        const Vector3 u = axis.crossProduct(std::fabs(axis.x) < 0.9f ? Vector3::UNIT_X : Vector3::UNIT_Z).normalisedCopy();
        const Vector3 v = axis.crossProduct(u);
        float wide = 0.f, thin = 1e30f, from = 1e30f, to = -1e30f;
        for (int k = 0; k < 8 && wide <= WIDEST; ++k)
        {
            const float a = static_cast<float>(k) * 3.14159265f / 8.f;
            const Vector3 side = u * std::cos(a) + v * std::sin(a);
            float most = 0.f;
            for (uint32_t i : p) most = std::max(most, std::fabs((world[i] - low).dotProduct(side)));
            wide = std::max(wide, most);
            thin = std::min(thin, most);
        }
        if (thin < THINNEST || wide > WIDEST || wide > thin * 3.f) continue;
        for (uint32_t i : p)
        {
            const float t = (world[i] - low).dotProduct(axis);
            from = std::min(from, t);
            to = std::max(to, t);
        }
        if (to - from < 4.f * wide) continue;
        static_post_t post;
        post.center = low + axis * ((from + to) * 0.5f);
        post.axis = axis;
        post.halfLength = (to - from) * 0.5f;
        post.radius = 0.5f * (thin + wide);
        post.gm = gm;
        // Kerbs and rails in the ground are for the wheels.
        if (!upright && m_terrain && post.center.y - m_terrain->getHeightAt(post.center.x, post.center.z) < LOWEST_RAIL) continue;
        const int index = static_cast<int>(m_mesh_posts.size());
        m_mesh_posts.push_back(post);
        unsigned int before = ~0u;
        const int steps = upright ? 0 : static_cast<int>(post.halfLength * 2.f / (CELL_SIZE * 0.4f)) + 1;
        for (int k = 0; k <= steps; ++k)
        {
            const Vector3 q = post.center + post.axis * (steps ? post.halfLength * (2.f * k / steps - 1.f) : 0.f);
            const int cx = static_cast<int>(std::floor(q.x / CELL_SIZE)), cz = static_cast<int>(std::floor(q.z / CELL_SIZE));
            const unsigned int cell_id = (static_cast<unsigned int>(cx) << 16) + static_cast<unsigned int>(cz);
            if (cell_id == before || cx < 0 || cz < 0 || cx > MAXIMUM_CELL || cz > MAXIMUM_CELL) continue;
            before = cell_id;
            m_mesh_post_cells[cell_id].push_back(index);
        }
    }
}

float Collisions::getSurfaceHeightAt(float x, float z, float maxY) const
{
    float bestY = m_terrain ? m_terrain->getHeightAt(x, z) : 0.0f;
    int refx = static_cast<int>(std::floor(x / static_cast<float>(CELL_SIZE)));
    int refz = static_cast<int>(std::floor(z / static_cast<float>(CELL_SIZE)));
    if (refx < 0 || refz < 0 || refx > MAXIMUM_CELL || refz > MAXIMUM_CELL)
        return bestY;

    int hash = hash_find(refx, refz);
    unsigned int cell_id = (static_cast<unsigned int>(refx) << 16) + static_cast<unsigned int>(refz);
    for (const auto& elem : hashtable[hash])
    {
        if (elem.cell_id != cell_id || !elem.IsCollisionTri())
            continue;
        int idx = elem.element_index - hash_coll_element_t::ELEMENT_TRI_BASE_INDEX;
        if (idx < 0 || idx >= static_cast<int>(m_collision_tris.size()))
            continue;
        const collision_tri_t& tri = m_collision_tris[idx];
        if (!tri.enabled) continue;
        // 2D barycentric test in XZ plane for upward-facing surfaces
        Vector3 e1 = tri.b - tri.a;
        Vector3 e2 = tri.c - tri.a;
        Vector3 normal = e1.crossProduct(e2);
        if (normal.y <= 1e-4f) continue;
        float denom = e1.x * e2.z - e1.z * e2.x;
        if (std::fabs(denom) < 1e-6f) continue;
        float px = x - tri.a.x;
        float pz = z - tri.a.z;
        float u = (px * e2.z - pz * e2.x) / denom;
        float v = (e1.x * pz - e1.z * px) / denom;
        if (u >= -1e-4f && v >= -1e-4f && (u + v) <= 1.0001f)
        {
            float y = tri.a.y + u * e1.y + v * e2.y;
            if (y <= maxY && y > bestY)
                bestY = y;
        }
    }
    return bestY;
}

ground_model_t* Collisions::resolveTerrainGroundModel(float x, float z) const
{
    if (!m_terrain) return defaultgroundgm;
    ground_model_t* ogm = nullptr;
    const char* gmCStr = m_terrain->getGroundModelCStringAt(x, z);
    if (gmCStr && gmCStr[0] != '\0')
    {
        if (gmCStr[0] == 'a' && std::strcmp(gmCStr, "asphalt") == 0) ogm = m_gm_asphalt;
        else if (gmCStr[0] == 'c' && std::strcmp(gmCStr, "concrete") == 0) ogm = m_gm_concrete;
        else if (gmCStr[0] == 's' && std::strcmp(gmCStr, "sand") == 0) ogm = m_gm_sand;
        else if (gmCStr[0] == 'r' && std::strcmp(gmCStr, "rock") == 0) ogm = m_gm_rock;
        else if (gmCStr[0] == 'd' && std::strcmp(gmCStr, "dirt") == 0) ogm = m_gm_dirt;
        else if (gmCStr[0] == 'g' && std::strcmp(gmCStr, "gravel") == 0) ogm = m_gm_gravel;
        else if (gmCStr[0] == 'g' && std::strcmp(gmCStr, "grass") == 0) ogm = m_gm_grass;
        else if (gmCStr[0] == 'm' && std::strcmp(gmCStr, "mud") == 0) ogm = m_gm_mud;
        else
        {
            auto it = ground_models.find(gmCStr);
            if (it != ground_models.end()) ogm = const_cast<ground_model_t*>(&it->second);
        }
    }
    else
    {
        std::string gmName = m_terrain->getGroundModelNameAt(x, z);
        if (!gmName.empty())
        {
            auto it = ground_models.find(gmName);
            if (it != ground_models.end()) ogm = const_cast<ground_model_t*>(&it->second);
        }
    }
    return ogm ? ogm : defaultgroundgm;
}

bool Collisions::raycastDown(
    const Vector3& startPos,
    const Vector3& rayDir,
    float maxDist,
    float& outDist,
    Vector3& outNormal,
    ground_model_t*& outGm) const
{
    bool hit = false;
    float bestT = maxDist;
    Vector3 bestN = Vector3::UNIT_Y;
    ground_model_t* bestGm = defaultgroundgm;

    // 1. Heightfield terrain intersection (1-step Newton refinement for tilted wheel rays)
    if (m_terrain && rayDir.y < -0.10f)
    {
        const float h0 = m_terrain->getHeightAt(startPos.x, startPos.z);
        if (startPos.y <= h0)
        {
            hit = true;
            bestT = 0.0f;
            bestN = m_terrain->getNormalAt(startPos.x, h0, startPos.z);
            bestGm = resolveTerrainGroundModel(startPos.x, startPos.z);
        }
        else
        {
            float tEst = Math::Clamp((startPos.y - h0) / (-rayDir.y), 0.0f, maxDist);
            Vector3 p1 = startPos + rayDir * tEst;
            float h1 = m_terrain->getHeightAt(p1.x, p1.z);
            float tHit = (startPos.y - h1) / (-rayDir.y);
            if (tHit >= 0.0f && tHit <= bestT)
            {
                Vector3 pHit = startPos + rayDir * tHit;
                float hHit = m_terrain->getHeightAt(pHit.x, pHit.z);
                float tRef = (startPos.y - hHit) / (-rayDir.y);
                if (tRef >= -0.05f && tRef <= bestT)
                {
                    hit = true;
                    bestT = std::max(0.0f, tRef);
                    Vector3 pFinal = startPos + rayDir * bestT;
                    bestN = m_terrain->getNormalAt(pFinal.x, hHit, pFinal.z);
                    bestGm = resolveTerrainGroundModel(pFinal.x, pFinal.z);
                }
            }
        }
    }

    // 2. Static collision boxes & triangles in the spatial hash along [startPos .. endPos]
    if (!m_collision_tris.empty() || !m_collision_boxes.empty())
    {
        const Vector3 endPos = startPos + rayDir * bestT;
        const float minY = std::min(startPos.y, endPos.y) - 0.1f;
        const float maxY = std::max(startPos.y, endPos.y) + 0.1f;
        if (minY <= m_collision_aab.getMaximum().y && maxY >= m_collision_aab.getMinimum().y)
        {
            const int x0 = Math::Clamp(static_cast<int>(std::floor(std::min(startPos.x, endPos.x) / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL);
            const int x1 = Math::Clamp(static_cast<int>(std::floor(std::max(startPos.x, endPos.x) / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL);
            const int z0 = Math::Clamp(static_cast<int>(std::floor(std::min(startPos.z, endPos.z) / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL);
            const int z1 = Math::Clamp(static_cast<int>(std::floor(std::max(startPos.z, endPos.z) / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL);

            for (int cx = x0; cx <= x1; ++cx)
            {
                for (int cz = z0; cz <= z1; ++cz)
                {
                    const int hash = hash_find(cx, cz);
                    if (hashtable[hash].empty() || minY > hashtable_height[hash])
                        continue;
                    const unsigned int cell_id = (static_cast<unsigned int>(cx) << 16) + static_cast<unsigned int>(cz);
                    for (const auto& elem : hashtable[hash])
                    {
                        if (elem.cell_id != cell_id)
                            continue;
                        if (elem.IsCollisionBox())
                        {
                            const collision_box_t& cbox = m_collision_boxes[elem.element_index];
                            if (!cbox.enabled || cbox.virt) continue;
                            Vector3 rOrig = startPos;
                            Vector3 rDir = rayDir;
                            Vector3 bLo = cbox.lo;
                            Vector3 bHi = cbox.hi;
                            if (cbox.refined || cbox.selfrotated)
                            {
                                rOrig = startPos - cbox.center;
                                if (cbox.refined)
                                {
                                    rOrig = cbox.unrot * rOrig;
                                    rDir = cbox.unrot * rDir;
                                }
                                if (cbox.selfrotated)
                                {
                                    rOrig = cbox.selfunrot * (rOrig - cbox.selfcenter) + cbox.selfcenter;
                                    rDir = cbox.selfunrot * rDir;
                                }
                                bLo = cbox.relo;
                                bHi = cbox.rehi;
                            }
                            float tmin = 0.0f;
                            float tmax = bestT;
                            int hitAxis = -1;
                            float hitSign = 1.0f;
                            bool ok = true;
                            const float o[3] = {rOrig.x, rOrig.y, rOrig.z};
                            const float d[3] = {rDir.x, rDir.y, rDir.z};
                            const float lo[3] = {bLo.x, bLo.y, bLo.z};
                            const float hi[3] = {bHi.x, bHi.y, bHi.z};
                            for (int ax = 0; ax < 3; ++ax)
                            {
                                if (std::fabs(d[ax]) < 1e-7f)
                                {
                                    if (o[ax] < lo[ax] || o[ax] > hi[ax]) { ok = false; break; }
                                }
                                else
                                {
                                    float invD = 1.0f / d[ax];
                                    float t1 = (lo[ax] - o[ax]) * invD;
                                    float t2 = (hi[ax] - o[ax]) * invD;
                                    float sgn = -1.0f;
                                    if (t1 > t2) { std::swap(t1, t2); sgn = 1.0f; }
                                    if (t1 > tmin) { tmin = t1; hitAxis = ax; hitSign = sgn; }
                                    if (t2 < tmax) tmax = t2;
                                    if (tmin > tmax) { ok = false; break; }
                                }
                            }
                            if (ok && tmin >= 0.0f && tmin < bestT)
                            {
                                Vector3 nLoc = Vector3::UNIT_Y;
                                if (hitAxis == 0) nLoc = Vector3(hitSign, 0.0f, 0.0f);
                                else if (hitAxis == 1) nLoc = Vector3(0.0f, hitSign, 0.0f);
                                else if (hitAxis == 2) nLoc = Vector3(0.0f, 0.0f, hitSign);
                                if (cbox.selfrotated) nLoc = cbox.selfrot * nLoc;
                                if (cbox.refined) nLoc = cbox.rot * nLoc;
                                if (nLoc.dotProduct(rayDir) < 0.05f)
                                {
                                    hit = true;
                                    bestT = tmin;
                                    bestN = nLoc.normalisedCopy();
                                    bestGm = cbox.gm ? cbox.gm : defaultgm;
                                }
                            }
                        }
                        else
                        {
                            const int tidx = elem.element_index - hash_coll_element_t::ELEMENT_TRI_BASE_INDEX;
                            const collision_tri_t& tri = m_collision_tris[tidx];
                            if (!tri.enabled) continue;
                            const Vector3 e1 = tri.b - tri.a;
                            const Vector3 e2 = tri.c - tri.a;
                            const Vector3 pvec = rayDir.crossProduct(e2);
                            const float det = e1.dotProduct(pvec);
                            if (std::fabs(det) < 1e-7f) continue;
                            const float invDet = 1.0f / det;
                            const Vector3 tvec = startPos - tri.a;
                            const float u = tvec.dotProduct(pvec) * invDet;
                            if (u < -0.002f || u > 1.002f) continue;
                            const Vector3 qvec = tvec.crossProduct(e1);
                            const float v = rayDir.dotProduct(qvec) * invDet;
                            if (v < -0.002f || u + v > 1.002f) continue;
                            const float t = e2.dotProduct(qvec) * invDet;
                            if (t >= 0.0f && t < bestT)
                            {
                                Vector3 n = tri.reverse * Vector3::UNIT_Z;
                                if (n.dotProduct(rayDir) > 0.0f)
                                    n = -n;
                                // Accept drivable/sloped surfaces (up to ~78 deg for loop-the-loops!)
                                hit = true;
                                bestT = t;
                                bestN = n.normalisedCopy();
                                bestGm = tri.gm ? tri.gm : defaultgm;
                            }
                        }
                    }
                }
            }
        }
    }

    if (hit)
    {
        outDist = bestT;
        outNormal = bestN;
        outGm = bestGm ? bestGm : defaultgroundgm;
    }
    return hit;
}

bool Collisions::queryPointCollision(
    const Vector3& pos,
    float radius,
    Vector3& outNormal,
    float& outPenetration,
    ground_model_t*& outGm) const
{
    bool hit = false;
    float bestPen = 0.0f;
    Vector3 bestN = Vector3::UNIT_Y;
    ground_model_t* bestGm = defaultgroundgm;

    // 1. Heightfield terrain
    if (m_terrain)
    {
        const float h = m_terrain->getHeightAt(pos.x, pos.z);
        const float pen = h - (pos.y - radius);
        if (pen > 0.0f)
        {
            hit = true;
            bestPen = pen;
            bestN = m_terrain->getNormalAt(pos.x, h, pos.z);
            bestGm = seasonal(resolveTerrainGroundModel(pos.x, pos.z));
        }
    }

    // 2. Static collision boxes & triangles
    struct Face { float out; Vector3 normal; ground_model_t* gm; };
    std::array<Face, 32> faces;
    int faceCount = 0;
    const float reach = radius + 0.22f;
    if ((!m_collision_tris.empty() || !m_collision_boxes.empty()) &&
        pos.y - radius <= m_collision_aab.getMaximum().y &&
        pos.y + radius >= m_collision_aab.getMinimum().y)
    {
        const int x0 = Math::Clamp(static_cast<int>(std::floor((pos.x - radius) / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL);
        const int x1 = Math::Clamp(static_cast<int>(std::floor((pos.x + radius) / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL);
        const int z0 = Math::Clamp(static_cast<int>(std::floor((pos.z - radius) / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL);
        const int z1 = Math::Clamp(static_cast<int>(std::floor((pos.z + radius) / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL);

        for (int cx = x0; cx <= x1; ++cx)
        {
            for (int cz = z0; cz <= z1; ++cz)
            {
                const int hash = hash_find(cx, cz);
                if (hashtable[hash].empty() || (pos.y - radius) > hashtable_height[hash])
                    continue;
                const unsigned int cell_id = (static_cast<unsigned int>(cx) << 16) + static_cast<unsigned int>(cz);
                for (const auto& elem : hashtable[hash])
                {
                    if (elem.cell_id != cell_id)
                        continue;
                    if (elem.IsCollisionBox())
                    {
                        const collision_box_t& cbox = m_collision_boxes[elem.element_index];
                        if (!cbox.enabled || cbox.virt) continue;
                        if (pos.x + radius < cbox.lo.x || pos.x - radius > cbox.hi.x ||
                            pos.y + radius < cbox.lo.y || pos.y - radius > cbox.hi.y ||
                            pos.z + radius < cbox.lo.z || pos.z - radius > cbox.hi.z)
                            continue;

                        Vector3 lp = pos;
                        Vector3 lo = cbox.lo;
                        Vector3 hi = cbox.hi;
                        if (cbox.refined || cbox.selfrotated)
                        {
                            lp = pos - cbox.center;
                            if (cbox.refined) lp = cbox.unrot * lp;
                            if (cbox.selfrotated) lp = cbox.selfunrot * (lp - cbox.selfcenter) + cbox.selfcenter;
                            lo = cbox.relo;
                            hi = cbox.rehi;
                        }
                        const Vector3 clamped(
                            Math::Clamp(lp.x, lo.x, hi.x),
                            Math::Clamp(lp.y, lo.y, hi.y),
                            Math::Clamp(lp.z, lo.z, hi.z));
                        const Vector3 diff = lp - clamped;
                        const float dSq = diff.squaredLength();
                        float pen = 0.0f;
                        Vector3 n = Vector3::UNIT_Y;
                        if (dSq > 1e-8f)
                        {
                            if (dSq >= radius * radius) continue;
                            const float dist = std::sqrt(dSq);
                            pen = radius - dist;
                            n = diff / dist;
                        }
                        else
                        {
                            // Inside box: find shallowest exit face
                            float minExit = lp.z - lo.z; n = Vector3(0, 0, -1);
                            float t = hi.z - lp.z; if (t < minExit) { minExit = t; n = Vector3(0, 0, 1); }
                            t = lp.x - lo.x;       if (t < minExit) { minExit = t; n = Vector3(-1, 0, 0); }
                            t = hi.x - lp.x;       if (t < minExit) { minExit = t; n = Vector3(1, 0, 0); }
                            t = lp.y - lo.y;       if (t < minExit) { minExit = t; n = Vector3(0, -1, 0); }
                            t = hi.y - lp.y;       if (t < minExit) { minExit = t; n = Vector3(0, 1, 0); }
                            pen = minExit + radius;
                        }
                        if (cbox.selfrotated) n = cbox.selfrot * n;
                        if (cbox.refined) n = cbox.rot * n;
                        if (pen > bestPen)
                        {
                            hit = true;
                            bestPen = pen;
                            bestN = n.normalisedCopy();
                            bestGm = defaultgm;
                        }
                    }
                    else
                    {
                        const int tidx = elem.element_index - hash_coll_element_t::ELEMENT_TRI_BASE_INDEX;
                        const collision_tri_t& tri = m_collision_tris[tidx];
                        if (!tri.enabled) continue;
                        if (pos.x + reach < tri.aab.getMinimum().x || pos.x - reach > tri.aab.getMaximum().x ||
                            pos.y + reach < tri.aab.getMinimum().y || pos.y - reach > tri.aab.getMaximum().y ||
                            pos.z + reach < tri.aab.getMinimum().z || pos.z - reach > tri.aab.getMaximum().z)
                            continue;
                        const Vector3 pt = tri.forward * (pos - tri.a);
                        if (pt.x >= -0.04f && pt.y >= -0.04f && (pt.x + pt.y) <= 1.04f && pt.z < reach && pt.z > -reach && faceCount < 32)
                            faces[faceCount++] = { pt.z, (tri.reverse * Vector3::UNIT_Z).normalisedCopy(), tri.gm ? tri.gm : defaultgm };
                    }
                }
            }
        }
    }

    for (int i = 0; i < faceCount; ++i)
    {
        const Face& f = faces[i];
        const float pen = radius - f.out;
        if (pen <= bestPen) continue;
        // Before the near face of a board one is not behind its far face, however thin it is.
        bool outside = false;
        for (int k = 0; k < faceCount && f.out < 0.0f && !outside; ++k)
            outside = faces[k].out >= 0.0f && faces[k].normal.dotProduct(f.normal) < -0.7f;
        if (outside) continue;
        hit = true;
        bestPen = pen;
        bestN = f.normal;
        bestGm = f.gm;
    }

    if (hit)
    {
        outNormal = bestN;
        outPenetration = bestPen;
        outGm = bestGm ? bestGm : defaultgroundgm;
    }
    return hit;
}

static Vector3 closestOnTriangle(const Vector3& p, const Vector3& a, const Vector3& b, const Vector3& c)
{
    const Vector3 ab = b - a, ac = c - a, ap = p - a;
    const float d1 = ab.dotProduct(ap), d2 = ac.dotProduct(ap);
    if (d1 <= 0.f && d2 <= 0.f) return a;
    const Vector3 bp = p - b;
    const float d3 = ab.dotProduct(bp), d4 = ac.dotProduct(bp);
    if (d3 >= 0.f && d4 <= d3) return b;
    const float vc = d1 * d4 - d3 * d2;
    if (vc <= 0.f && d1 >= 0.f && d3 <= 0.f) return a + ab * (d1 / std::max(d1 - d3, 1e-9f));
    const Vector3 cp = p - c;
    const float d5 = ab.dotProduct(cp), d6 = ac.dotProduct(cp);
    if (d6 >= 0.f && d5 <= d6) return c;
    const float vb = d5 * d2 - d1 * d6;
    if (vb <= 0.f && d2 >= 0.f && d6 <= 0.f) return a + ac * (d2 / std::max(d2 - d6, 1e-9f));
    const float va = d3 * d6 - d5 * d4;
    if (va <= 0.f && (d4 - d3) >= 0.f && (d5 - d6) >= 0.f)
        return b + (c - b) * ((d4 - d3) / std::max((d4 - d3) + (d5 - d6), 1e-9f));
    const float sum = va + vb + vc;
    if (sum < 1e-12f) return a;
    return a + ab * (vb / sum) + ac * (vc / sum);
}

float Collisions::sensorClearance(const SensorView& view) const
{
    float best = view.range;
    const Vector3& pos = view.at;
    const float radius = view.range;

    // Heightfield: only ground rising steeply out of the vehicle's own plane counts.
    if (m_terrain)
    {
        for (float d = 0.1f; d < best; d += 0.1f)
        {
            const Vector3 p = pos + view.dir * d;
            if (m_terrain->getHeightAt(p.x, p.z) > p.y - 0.1f)
            {
                best = d;
                break;
            }
        }
    }
    if ((m_collision_tris.empty() && m_collision_boxes.empty()) ||
        pos.y - radius > m_collision_aab.getMaximum().y || pos.y + radius < m_collision_aab.getMinimum().y)
        return best;

    const auto cell = [](float v) { return Math::Clamp(static_cast<int>(std::floor(v / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL); };
    for (int cx = cell(pos.x - radius); cx <= cell(pos.x + radius); ++cx)
    {
        for (int cz = cell(pos.z - radius); cz <= cell(pos.z + radius); ++cz)
        {
            const int hash = hash_find(cx, cz);
            const unsigned int cell_id = (static_cast<unsigned int>(cx) << 16) + static_cast<unsigned int>(cz);
            for (const auto& elem : hashtable[hash])
            {
                if (elem.cell_id != cell_id) continue;
                if (elem.IsCollisionBox())
                {
                    const collision_box_t& cbox = m_collision_boxes[elem.element_index];
                    if (!cbox.enabled || cbox.virt) continue;
                    Vector3 lp = pos, lo = cbox.lo, hi = cbox.hi;
                    const bool turned = cbox.refined || cbox.selfrotated;
                    if (turned)
                    {
                        lp = pos - cbox.center;
                        if (cbox.refined) lp = cbox.unrot * lp;
                        if (cbox.selfrotated) lp = cbox.selfunrot * (lp - cbox.selfcenter) + cbox.selfcenter;
                        lo = cbox.relo;
                        hi = cbox.rehi;
                    }
                    Vector3 q(Math::Clamp(lp.x, lo.x, hi.x), Math::Clamp(lp.y, lo.y, hi.y), Math::Clamp(lp.z, lo.z, hi.z));
                    if (turned)
                    {
                        if (cbox.selfrotated) q = cbox.selfrot * (q - cbox.selfcenter) + cbox.selfcenter;
                        if (cbox.refined) q = cbox.rot * q;
                        q += cbox.center;
                    }
                    view.see(q, best);
                }
                else
                {
                    const collision_tri_t& tri = m_collision_tris[elem.element_index - hash_coll_element_t::ELEMENT_TRI_BASE_INDEX];
                    if (!tri.enabled) continue;
                    const Vector3 &mn = tri.aab.getMinimum(), &mx = tri.aab.getMaximum();
                    if (pos.x + best < mn.x || pos.x - best > mx.x || pos.y + best < mn.y || pos.y - best > mx.y ||
                        pos.z + best < mn.z || pos.z - best > mx.z)
                        continue;
                    // Road surfaces and ramps the wheels can climb are not obstacles.
                    const Vector3 n = (tri.b - tri.a).crossProduct(tri.c - tri.a);
                    if (std::fabs(n.dotProduct(view.up)) > 0.8f * n.length()) continue;
                    view.see(closestOnTriangle(pos, tri.a, tri.b, tri.c), best);
                }
            }
        }
    }
    return best;
}

bool Collisions::groundCollision(node_t* node, float dt)
{
    if (!m_terrain) return false;
    const Vector3& p = node->AbsPosition;
    Real v = m_terrain->getHeightAt(p.x, p.z);
    bool soft = false;
    if (m_snow.active() && p.y < v + m_snow.maxDepth())
    {
        const float d0 = m_snow.fresh(p.x, p.z);
        if (d0 > 0.01f)
        {
            const float floorY = v + d0 * SnowField::FLOOR;
            const float surfY = v + d0 * m_snow.left(p.x, p.z);
            if (p.y < surfY)
                m_snow.press(p.x, p.z, (p.y - v) / d0);   // packs it down to this node: a rut
            if (p.y < surfY && p.y > floorY)
            {
                // Sinking into it is damped in proportion to how deep the node is.
                const float pen = std::min(surfY - p.y, 0.6f);
                node->Forces -= node->Velocity * (SNOW_DRAG * pen * node->mass);
                // Ploughing: what resists is the snow AHEAD of the node in its direction of travel
                // (the cell under it was packed to the node on its first contact). Fresh snow
                // ahead resists all the way through a drift; in a rut it is already packed and
                // the wheel follows it easily; a spinning wheel digs back into its own rut and
                // gets no push out of it.
                const float hx = node->Velocity.x, hz = node->Velocity.z;
                const float sp = std::sqrt(hx * hx + hz * hz);
                // Tyres are handled per wheel (Actor::CalcSnowResistance); this is the body: belly,
                // bumpers, axles ploughing through snow deeper than the ground clearance.
                if (sp > 0.05f && !node->nd_tyre_node)
                {
                    const float dx = hx / sp, dz = hz / sp;
                    const float ax = p.x + dx * SNOW_LOOK, az = p.z + dz * SNOW_LOOK;
                    const float aheadFresh = m_snow.fresh(ax, az);
                    const float aheadSurf = m_terrain->getHeightAt(ax, az) + aheadFresh * m_snow.left(ax, az);
                    const float penA = std::clamp(aheadSurf - p.y, 0.0f, 0.8f);
                    if (penA > 0.0f)
                    {
                        float acc = SNOW_PLOUGH * penA * (1.0f + 0.12f * std::min(sp, 8.0f));
                        acc = std::min(acc, 0.8f * sp / std::max(dt, 1e-5f));   // never reverses it
                        node->Forces.x -= dx * acc * node->mass;
                        node->Forces.z -= dz * acc * node->mass;
                    }
                }
                node->nd_last_collision_gm = seasonal(resolveTerrainGroundModel(p.x, p.z));
                soft = node->nd_tyre_node;   // the body does not get scratched or spark in loose snow
            }
            v = floorY;   // packed snow under it is solid ground
        }
    }
    bool muddy = false;
    if (isMudSoft() && p.y < v + m_mud.maxDepth())
    {
        float floorY = v;
        muddy = mudContact(node, v, dt, floorY);
        soft |= muddy && node->nd_tyre_node;    // the body does not get scratched by it
        v = floorY;
    }
    if (v > p.y)
    {
        ground_model_t* ogm = muddy && m_gm_mud_floor ? m_gm_mud_floor : seasonal(resolveTerrainGroundModel(p.x, p.z));
        Vector3 normal = m_terrain->getNormalAt(p.x, v, p.z);
        node->Forces += primitiveCollision(node, node->Velocity, node->mass, normal, dt, ogm, v - p.y, muddy ? 1.f : contactGrip(node, ogm, normal));
        node->nd_last_collision_gm = ogm;
        return true;
    }
    return soft;
}

bool Collisions::getStaticCollisionInfoInBox(const AxisAlignedBox& box, float& outMaxY) const
{
    outMaxY = -1e30f;
    if (m_collision_tris.empty() && m_collision_boxes.empty())
        return false;
    if (box.isNull() || !box.intersects(m_collision_aab))
        return false;

    const Vector3& bmin = box.getMinimum();
    const Vector3& bmax = box.getMaximum();
    const int ilo_x = Math::Clamp(static_cast<int>(std::floor(bmin.x / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL);
    const int ilo_z = Math::Clamp(static_cast<int>(std::floor(bmin.z / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL);
    const int ihi_x = Math::Clamp(static_cast<int>(std::floor(bmax.x / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL);
    const int ihi_z = Math::Clamp(static_cast<int>(std::floor(bmax.z / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL);

    const int nx = ihi_x - ilo_x + 1;
    const int nz = ihi_z - ilo_z + 1;
    if (nx <= 0 || nz <= 0)
        return false;
    if (nx * nz > 256)
    {
        outMaxY = m_collision_aab.getMaximum().y;
        return true;
    }

    bool found = false;
    float maxY = -1e30f;
    for (int cx = ilo_x; cx <= ihi_x; ++cx)
    {
        for (int cz = ilo_z; cz <= ihi_z; ++cz)
        {
            const int hash = hash_find(cx, cz);
            if (!hashtable[hash].empty() && bmin.y <= hashtable_height[hash])
            {
                found = true;
                if (hashtable_height[hash] > maxY)
                    maxY = hashtable_height[hash];
            }
        }
    }
    if (found)
        outMaxY = maxY;
    return found;
}

bool Collisions::hasStaticCollisionInBox(const AxisAlignedBox& box) const
{
    float unusedMaxY = -1e30f;
    return getStaticCollisionInfoInBox(box, unusedMaxY);
}

void Collisions::collectPosts(const AxisAlignedBox& area, std::vector<static_post_t>& out) const
{
    if ((m_collision_boxes.empty() && m_mesh_posts.empty()) || area.isNull() || !area.intersects(m_collision_aab))
        return;
    const Vector3& lo = area.getMinimum();
    const Vector3& hi = area.getMaximum();
    auto cell = [](float v) { return Math::Clamp(static_cast<int>(std::floor(v / static_cast<float>(CELL_SIZE))), 0, MAXIMUM_CELL); };
    const int x0 = cell(lo.x), x1 = cell(hi.x), z0 = cell(lo.z), z1 = cell(hi.z);
    if ((x1 - x0 + 1) * (z1 - z0 + 1) > 400)
        return; // wreckage spread over half the map
    std::vector<int> seen;
    for (int cx = x0; cx <= x1; ++cx)
    {
        for (int cz = z0; cz <= z1; ++cz)
        {
            const unsigned int cell_id = (static_cast<unsigned int>(cx) << 16) + static_cast<unsigned int>(cz);
            const auto own = m_mesh_post_cells.find(cell_id);
            if (own != m_mesh_post_cells.end())
                for (int i : own->second)
                {
                    const static_post_t& p = m_mesh_posts[i];
                    const float rise = p.halfLength * std::fabs(p.axis.y) + p.radius;
                    if (p.center.y + rise < lo.y || p.center.y - rise > hi.y || std::find(seen.begin(), seen.end(), -1 - i) != seen.end())
                        continue;
                    seen.push_back(-1 - i);
                    out.push_back(p);
                }
            for (const auto& elem : hashtable[hash_find(cx, cz)])
            {
                if (elem.cell_id != cell_id || !elem.IsCollisionBox())
                    continue;
                const collision_box_t& b = m_collision_boxes[elem.element_index];
                if (!b.enabled || b.virt || b.hi.y < lo.y || b.lo.y > hi.y)
                    continue;
                const Vector3 half = (b.rehi - b.relo) * 0.5f;
                if (half.x > 0.35f || half.z > 0.35f || half.y < 0.4f)
                    continue;
                Vector3 axis = Vector3::UNIT_Y;
                if (b.selfrotated) axis = b.selfrot * axis;
                if (b.refined) axis = b.rot * axis;
                if (std::fabs(axis.y) < 0.7f || std::find(seen.begin(), seen.end(), elem.element_index) != seen.end())
                    continue;
                seen.push_back(elem.element_index);
                static_post_t p;
                const Vector3 mid = (b.relo + b.rehi) * 0.5f; // also the centre of the box's own rotation
                p.center = b.center + (b.refined ? b.rot * mid : mid);
                p.axis = axis;
                p.halfLength = half.y;
                p.radius = 0.5f * (half.x + half.z);
                p.gm = b.gm ? b.gm : defaultgm;
                out.push_back(p);
            }
        }
    }
}

// Which side of a box pushes a node out: the nearest one, but never the one opposite to where it came in. Through a board
// of 3 cm the far side is the nearest after half of it, and the node would be let through and then held there.
int Collisions::keepSide(int wall, int box, int side)
{
    return wall == -(2 + box * 8 + (side ^ 1)) ? side ^ 1 : side;
}

// Keeps a node out of a thing thinner than the ground model needs to stop it: under the weight of a car in a crash a node
// creeps on into the wall, and out of a board on its other side. It goes back to the surface at walking pace, no faster.
static void holdOut(node_t* node, const Vector3& normal, float depth, float dt)
{
    const float want = std::min(depth * 40.f, 1.5f);
    const float have = (node->Velocity + node->Forces * (dt / node->mass)).dotProduct(normal);
    if (have < want) node->Forces += normal * ((want - have) * node->mass / dt);
}

/// The plane of what nd_wall names: points outside have normal * p > offset. False: it is no wall, or a low one.
bool Collisions::wallFace(int wall, Vector3& normal, float& offset, float& top) const
{
    if (wall >= 0 && wall < static_cast<int>(m_collision_tris.size()))
    {
        const collision_tri_t& tri = m_collision_tris[wall];
        normal = tri.reverse * Vector3::UNIT_Z;
        offset = normal.dotProduct(tri.a);
        top = tri.aab.getMaximum().y;
        return std::fabs(normal.y) < 0.7f;
    }
    const int code = -2 - wall;
    if (code < 0 || code / 8 >= static_cast<int>(m_collision_boxes.size()) || code % 8 > 3) return false;
    const collision_box_t& box = m_collision_boxes[code / 8];
    const int side = code % 8;
    const bool turned = box.refined || box.selfrotated;
    const Vector3 lo = turned ? box.relo : box.lo, hi = turned ? box.rehi : box.hi;
    normal = side == 0 ? Vector3(0, 0, -1) : side == 1 ? Vector3(0, 0, 1) : side == 2 ? Vector3(-1, 0, 0) : Vector3(1, 0, 0);
    Vector3 on(side == 2 ? lo.x : hi.x, 0.5f * (lo.y + hi.y), side == 0 ? lo.z : hi.z);
    if (side < 2) on.x = 0.5f * (lo.x + hi.x); else on.z = 0.5f * (lo.z + hi.z);
    if (box.selfrotated) { normal = box.selfrot * normal; on = box.selfrot * (on - box.selfcenter) + box.selfcenter; }
    if (box.refined) { normal = box.rot * normal; on = box.rot * on; }
    if (turned) on += box.center;
    offset = normal.dotProduct(on);
    top = box.hi.y;
    return std::fabs(normal.y) < 0.7f;
}

void Collisions::freeWheel(node_t* const* nodes, int count, const Vector3& hub) const
{
    Vector3 normals[50];
    int touching[50];
    int n = 0, best = -1;
    float most = -1e30f;
    for (int i = 0; i < count && i < 50; ++i)
    {
        if (!nodes[i] || nodes[i]->nd_wall == -1) continue;
        float offset, top;
        if (!wallFace(nodes[i]->nd_wall, normals[n], offset, top) || top < hub.y) continue;
        touching[n] = i;
        const float before = normals[n].dotProduct(hub) - offset;       // how far the hub is in front of it
        if (before > most) { most = before; best = n; }
        ++n;
    }
    for (int k = 0; k < n; ++k)
        if (normals[k].dotProduct(normals[best]) < -0.7f)
        {
            nodes[touching[k]]->nd_let_out = 200;
            nodes[touching[k]]->nd_wall = -1;
        }
}

void Collisions::loosen(node_t* nodes, int count) const
{
    constexpr int MOST = 96;
    constexpr float NEAR = 1.2f;
    int touching[MOST];
    Vector3 normals[MOST];
    int n = 0;
    float offset, top;
    for (int i = 0; i < count && n < MOST; ++i)
        if (nodes[i].nd_wall != -1 && wallFace(nodes[i].nd_wall, normals[n], offset, top))
            touching[n++] = i;
    for (int a = 0; a < n; ++a)
        for (int b = a + 1; b < n; ++b)
        {
            node_t& p = nodes[touching[a]];
            node_t& q = nodes[touching[b]];
            if (p.nd_vice > 100 && q.nd_vice > 100) continue;
            if (normals[a].dotProduct(normals[b]) > -0.7f || p.AbsPosition.squaredDistance(q.AbsPosition) > NEAR * NEAR) continue;
            p.nd_vice = q.nd_vice = 200;
        }
}

bool Collisions::nodeCollision(node_t* node, float dt)
{
    if (m_collision_tris.empty() && m_collision_boxes.empty())
        return false;
    if (node->AbsPosition.y > m_collision_aab.getMaximum().y)
        return false;

    int refx = static_cast<int>(std::floor(node->AbsPosition.x / static_cast<float>(CELL_SIZE)));
    int refz = static_cast<int>(std::floor(node->AbsPosition.z / static_cast<float>(CELL_SIZE)));
    if (refx < 0 || refz < 0 || refx > MAXIMUM_CELL || refz > MAXIMUM_CELL)
        return false;

    int hash = hash_find(refx, refz);
    if (hashtable[hash].empty() || node->AbsPosition.y > hashtable_height[hash])
        return false;
    unsigned int cell_id = (static_cast<unsigned int>(refx) << 16) + static_cast<unsigned int>(refz);

    static const Vector3 SIDES[6] = { Vector3(0, 0, -1), Vector3(0, 0, 1), Vector3(-1, 0, 0), Vector3(1, 0, 0), Vector3(0, -1, 0), Vector3(0, 1, 0) };
    const int wall = node->nd_wall;
    int nextWall = -1;
    collision_tri_t* minctri = nullptr;
    float minctridist = 100.0f;
    collision_tri_t* sametri = nullptr;       // the nearest one on the side the node came in through
    float sametridist = 100.0f;
    Vector3 firstFace = Vector3::ZERO;
    bool faced = false, thin = false;         // thin: the node is within reach of both sides of a thing
    Vector3 front = Vector3::ZERO;            // the nearest face the node is still in front of
    float frontdist = 100.0f;
    constexpr float THIN = 0.30f;
    Vector3 cameIn = wall >= 0 && wall < static_cast<int>(m_collision_tris.size()) ? m_collision_tris[wall].reverse * Vector3::UNIT_Z : Vector3::ZERO;
    bool contacted = false;
    const bool letOut = node->nd_let_out > 0;
    if (letOut) --node->nd_let_out;
    const float slip = node->nd_vice > 0 ? 0.04f : 1.f;
    if (node->nd_vice > 0) --node->nd_vice;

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
                        const float depth[6] = { Pos.z - cbox->relo.z, cbox->rehi.z - Pos.z, Pos.x - cbox->relo.x,
                                                 cbox->rehi.x - Pos.x, Pos.y - cbox->relo.y, cbox->rehi.y - Pos.y };
                        int side = 0;
                        for (int i = 1; i < 6; ++i) if (depth[i] < depth[side]) side = i;
                        const int box = hashtable[hash][k].element_index;
                        if (letOut && side < 4) continue;
                        contacted = true;
                        side = keepSide(wall, box, side);
                        nextWall = -(2 + box * 8 + side);
                        Vector3 normal = SIDES[side];

                        if (cbox->selfrotated) normal = cbox->selfrot * normal;
                        if (cbox->refined) normal = cbox->rot * normal;

                        ground_model_t* boxGm = seasonal(cbox->gm ? cbox->gm : defaultgm);
                        node->Forces += primitiveCollision(node, node->Velocity, node->mass, normal, dt, boxGm, 0.f, contactGrip(node, boxGm, normal) * slip);
                        if (depth[side] + depth[side ^ 1] < THIN && side < 4) holdOut(node, normal, depth[side], dt);
                        node->nd_last_collision_gm = boxGm;
                    }
                }
                else
                {
                    const Vector3& at = node->AbsPosition;
                    const float depth[6] = { at.z - cbox->lo.z, cbox->hi.z - at.z, at.x - cbox->lo.x, cbox->hi.x - at.x, at.y - cbox->lo.y, cbox->hi.y - at.y };
                    int side = 0;
                    for (int i = 1; i < 6; ++i) if (depth[i] < depth[side]) side = i;
                    const int box = hashtable[hash][k].element_index;
                    if (letOut && side < 4) continue;
                    contacted = true;
                    side = keepSide(wall, box, side);
                    nextWall = -(2 + box * 8 + side);
                    const Vector3 normal = SIDES[side];

                    ground_model_t* boxGm = seasonal(cbox->gm ? cbox->gm : defaultgm);
                    node->Forces += primitiveCollision(node, node->Velocity, node->mass, normal, dt, boxGm, 0.f, contactGrip(node, boxGm, normal) * slip);
                    if (depth[side] + depth[side ^ 1] < THIN && side < 4) holdOut(node, normal, depth[side], dt);
                    node->nd_last_collision_gm = boxGm;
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
            // Tiny 1.5e-4 barycentric edge epsilon eliminates wheel snag/fall-through on shared road triangle seams!
            if (point.x >= -1.5e-4f && point.y >= -1.5e-4f && (point.x + point.y) <= 1.00015f && point.z < 0.14f && point.z > -0.14f)
            {
                const Vector3 out = ctri->reverse * Vector3::UNIT_Z;
                if (letOut && std::fabs(out.y) < 0.7f) continue;
                if (point.z >= 0.0f)
                {
                    if (point.z < frontdist) { frontdist = point.z; front = out; }
                    continue;
                }
                if (-point.z < minctridist)
                {
                    minctri = ctri;
                    minctridist = -point.z;
                }
                if (wall >= 0 && -point.z < sametridist && cameIn.dotProduct(out) > 0.7f)
                {
                    sametri = ctri;
                    sametridist = -point.z;
                }
                thin = thin || (faced && firstFace.dotProduct(out) < -0.7f);
                if (!faced) firstFace = out;
                faced = true;
            }
        }
    }

    if (minctri)
    {
        Vector3 normal = minctri->reverse * Vector3::UNIT_Z;
        const bool steep = std::fabs(normal.y) < 0.7f;
        if (sametri && normal.dotProduct(cameIn) < -0.7f)
        {
            minctri = sametri;                // the other face of a thin board or pole: see keepSide()
            minctridist = sametridist;
            normal = cameIn = sametri->reverse * Vector3::UNIT_Z;
        }
        // A face is felt up to 14 cm deep, so the far side of a board reaches out in front of it. Whoever is there, or came
        // from behind a sheet that has one side only, is not inside: such a node was held as if by a magnet.
        else if (steep && normal.dotProduct(cameIn) < 0.7f &&
                 (minctridist > 0.03f + 1.5f * dt * std::fabs(node->Velocity.dotProduct(normal)) ||
                  (frontdist <= minctridist && front.dotProduct(normal) < -0.7f)))
            minctri = nullptr;
        if (minctri)
        {
            // Static mesh thickness selects a face. Only terrain feeds depth into the ground model.
            contacted = true;
            nextWall = static_cast<int>(minctri - m_collision_tris.data());
            ground_model_t* triGm = seasonal(minctri->gm);
            node->Forces += primitiveCollision(node, node->Velocity, node->mass, normal, dt, triGm, 0.f, contactGrip(node, triGm, normal) * (steep ? slip : 1.f));
            if (thin && steep) holdOut(node, normal, minctridist, dt);
            node->nd_last_collision_gm = triGm;
        }
    }
    node->nd_wall = nextWall;

    return contacted;
}

Vector3 RoR::primitiveCollision(node_t* node, Vector3 velocity, float mass, Vector3 normal, float dt, ground_model_t* gm, float penetration, float grip)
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
            const Vector3 slipf = node->Forces - Fnormal * normal;
            const Vector3 vt = velocity - Vnormal * normal;
            Vector3 slip = vt;
            const float slipv = slip.normalise();
            const float Greaction = Freaction * gm->strength * node->friction_coef * grip *
                                    (node->nd_tyre_node ? node->nd_axle_grip * TyreSurfaceGrip(node->nd_tyre_kind, gm->winter_class) : 1.0f);
            const float msGreaction = gm->ms * Greaction;

            // The explicit form below is only stable at the full 2 kHz rate.
            if (node->nd_ror_tyre && node->nd_tyre_node && Greaction > 0.0f && dt <= PHYSICS_DT * 1.01f)
            {
                // Upstream Rigs of Rods: static friction with a little smoothing, then the Stribeck curve.
                if (slipv < gm->va && slipf.squaredLength() <= msGreaction * msGreaction)
                    force += Freaction * normal - msGreaction * (1.0f - approx_exp(-slipv / gm->va)) * slip - slipf;
                else
                {
                    const float g = gm->mc + (gm->ms - gm->mc) * approx_exp(-approx_pow(slipv / std::max(1e-6f, gm->vs), gm->alpha));
                    force += Freaction * normal - (g + std::min(gm->t2 * slipv, 5.0f)) * node->nd_side_keep * Greaction * slip;
                }
            }
            else if (dt > 1e-6f && Greaction > 0.0f)
            {
                // Exact single-step implicit Coulomb/Stribeck friction:
                // compute predicted tangential velocity without friction and oppose it up to friction limit,
                // guaranteeing maximum dissipation without ever overshooting zero velocity (zero roof-spin chatter).
                const Vector3 vPred = vt + slipf * (dt / mass);
                const float vPredLen = vPred.length();
                const float maxStopF = (mass / dt) * vPredLen;

                float fricLimit = msGreaction;
                if (slipv >= gm->va)
                {
                    const float g = gm->mc + (gm->ms - gm->mc) * approx_exp(-approx_pow(slipv / std::max(1e-6f, gm->vs), gm->alpha));
                    fricLimit = (g + std::min(gm->t2 * slipv, 5.0f)) * Greaction;
                }
                else if (node->nd_tyre_node && slipv > 0.85f && gm->va > 1.0f)
                {
                    // Full upstream static peak grip (<= 0.85 m/s) with C1-smooth progressive Stribeck damping
                    // across high-speed cornering slip (eliminates 13 Hz FWD polygon wheel-hop while preserving grip).
                    const float t = Ogre::Math::Clamp((slipv - 0.85f) / (gm->va - 0.85f), 0.0f, 1.0f);
                    const float smoothT = t * t * (3.0f - 2.0f * t);
                    const float gEdge = gm->mc + (gm->ms - gm->mc) * approx_exp(-approx_pow(gm->va / std::max(1e-6f, gm->vs), gm->alpha));
                    const float effMu = gm->ms * (1.0f - smoothT) + std::min(gEdge, gm->ms * 0.72f) * smoothT;
                    fricLimit = (effMu + std::min(gm->t2 * slipv, 5.0f)) * Greaction;
                }
                else if (maxStopF > msGreaction)
                {
                    const float g = gm->mc + (gm->ms - gm->mc) * approx_exp(-approx_pow(slipv / std::max(1e-6f, gm->vs), gm->alpha));
                    fricLimit = (g + std::min(gm->t2 * slipv, 5.0f)) * Greaction;
                }

                // Lateral tyre load sensitivity. Above the nominal tread load
                // the available force still increases, but less per extra N.
                // Blend over the existing adhesion interval. The slope reduction
                // is an empirical tyre parameter, not a change to normal support.
                if (node->nd_tyre_node && node->nd_tread_load > 0.f && Freaction > node->nd_tread_load &&
                    node->nd_lateral_speed > 0.85f && gm->va > 1.f)
                {
                    constexpr float loadSensitivity = 0.40f;
                    const float t = Math::Clamp((node->nd_lateral_speed - 0.85f) / (gm->va - 0.85f), 0.f, 1.f);
                    const float sliding = t * t * (3.f - 2.f * t);
                    const float excessFraction = (Freaction - node->nd_tread_load) / Freaction;
                    fricLimit *= 1.f - loadSensitivity * sliding * excessFraction;
                }

                if (maxStopF <= fricLimit)
                {
                    force += Freaction * normal - vPred * (mass / dt);
                }
                else if (vPredLen > 1e-7f)
                {
                    force += Freaction * normal - vPred * (fricLimit / vPredLen);
                }
                else
                {
                    force += Freaction * normal;
                }
            }
            else
            {
                force += Freaction * normal;
            }
            node->nd_avg_collision_slip = node->nd_avg_collision_slip * 0.995f + slipv * 0.005f;
            node->nd_last_collision_slip = slipv * slip;
            node->nd_last_collision_force = std::min(-Freaction, 0.0f) * normal;
        }
    }

    return force;
}

// ------------------------------------------------------------------------------------ deep snow

namespace RoR {
namespace {
inline float SnowHash(int x, int z)
{
    uint32_t h = static_cast<uint32_t>(x) * 374761393u + static_cast<uint32_t>(z) * 668265263u;
    h = (h ^ (h >> 13)) * 1274126177u;
    return static_cast<float>((h ^ (h >> 16)) & 0xFFFFu) * (1.0f / 65535.0f);
}
inline float SnowValueNoise(float x, float z)
{
    const float fx = std::floor(x), fz = std::floor(z);
    const int ix = static_cast<int>(fx), iz = static_cast<int>(fz);
    float tx = x - fx, tz = z - fz;
    tx = tx * tx * (3.0f - 2.0f * tx);
    tz = tz * tz * (3.0f - 2.0f * tz);
    const float a = SnowHash(ix, iz), b = SnowHash(ix + 1, iz);
    const float c = SnowHash(ix, iz + 1), d = SnowHash(ix + 1, iz + 1);
    return (a + (b - a) * tx) + ((c + (d - c) * tx) - (a + (b - a) * tx)) * tz;
}
// 0..1, features ~35 m with smaller ripples (wind drifts).
inline float SnowDrift(float x, float z)
{
    return SnowValueNoise(x / 35.0f, z / 35.0f) * 0.6f
         + SnowValueNoise(x / 11.0f + 17.3f, z / 11.0f - 4.1f) * 0.3f
         + SnowValueNoise(x / 3.7f - 9.2f, z / 3.7f + 2.6f) * 0.1f;
}
} // namespace

void Collisions::buildSnowField(float depth, float x0, float z0, float sx, float sz, bool hasWater, float waterY)
{
    m_snow.configure(x0, z0, sx, sz, depth);
    m_snow_pad = 0.0f;
    if (!m_snow.active() || !m_terrain)
    {
        m_snow.reset();
        return;
    }
    const int w = m_snow.baseW(), h = m_snow.baseH();
    const ground_model_t* packed = getGroundModelByString("packed_snow");

    // 1. Fresh depth from the terrain: thinner on slopes, none under water, thin on roads.
    auto rows = [&](int j0, int j1) {
        for (int j = j0; j < j1; ++j)
        {
            const float z = m_snow.baseCellZ(j);
            for (int i = 0; i < w; ++i)
            {
                const float x = m_snow.baseCellX(i);
                const float y = m_terrain->getHeightAt(x, z);
                if (hasWater && y < waterY + 0.1f)
                {
                    m_snow.setBase(i, j, 0.0f);
                    continue;
                }
                const float ny = m_terrain->getNormalAt(x, y, z).y;
                const float slope = std::clamp((ny - 0.70f) / 0.22f, 0.0f, 1.0f);
                const float drift = 0.45f + 1.15f * SnowDrift(x, z);
                const bool road = m_winter && packed != nullptr && seasonal(resolveTerrainGroundModel(x, z)) == packed;
                m_snow.setBase(i, j, depth * drift * slope * (road ? 0.12f : 1.0f));
            }
        }
    };
    const int nt = std::clamp(static_cast<int>(std::thread::hardware_concurrency()), 1, 8);
    std::vector<std::thread> pool;
    for (int t = 0; t < nt; ++t)
        pool.emplace_back(rows, h * t / nt, h * (t + 1) / nt);
    for (auto& th : pool)
        th.join();

    // 2. Clear it where the map has walkable geometry near the ground: mesh roads, yards,
    //    floors, bridges' ends. Vertical walls are skipped; the snow piles up against them.
    const float cell = m_snow.baseCell();
    std::vector<uint8_t> clear(static_cast<size_t>(w) * h, 0);
    const float reach = m_snow.maxDepth() + 0.35f;
    auto clearCell = [&](int i, int j, float surfaceY) {
        if (i < 0 || j < 0 || i >= w || j >= h)
            return;
        const float ground = m_terrain->getHeightAt(m_snow.baseCellX(i), m_snow.baseCellZ(j));
        if (surfaceY > ground - 0.35f && surfaceY < ground + reach)
            clear[static_cast<size_t>(j) * w + i] = 1;
    };
    for (const collision_tri_t& t : m_collision_tris)
    {
        if (!t.enabled)
            continue;
        const Vector3 n = (t.b - t.a).crossProduct(t.c - t.a);
        const float len = n.length();
        if (len < 1e-6f || std::fabs(n.y) / len < 0.35f)
            continue;
        const float minX = std::min({t.a.x, t.b.x, t.c.x}), maxX = std::max({t.a.x, t.b.x, t.c.x});
        const float minZ = std::min({t.a.z, t.b.z, t.c.z}), maxZ = std::max({t.a.z, t.b.z, t.c.z});
        const int i0 = static_cast<int>(std::floor((minX - x0) / cell)), i1 = static_cast<int>(std::ceil((maxX - x0) / cell));
        const int j0 = static_cast<int>(std::floor((minZ - z0) / cell)), j1 = static_cast<int>(std::ceil((maxZ - z0) / cell));
        if ((i1 - i0 + 1) * (j1 - j0 + 1) > 250000)
            continue;
        // Barycentric test in XZ, height from the triangle's plane.
        const float d = (t.b.z - t.c.z) * (t.a.x - t.c.x) + (t.c.x - t.b.x) * (t.a.z - t.c.z);
        if (std::fabs(d) < 1e-9f)
            continue;
        const float pad = cell * 0.75f;   // also the cells the triangle only partly covers
        for (int j = j0; j <= j1; ++j)
        {
            for (int i = i0; i <= i1; ++i)
            {
                const float px = m_snow.baseCellX(i), pz = m_snow.baseCellZ(j);
                const float l1 = ((t.b.z - t.c.z) * (px - t.c.x) + (t.c.x - t.b.x) * (pz - t.c.z)) / d;
                const float l2 = ((t.c.z - t.a.z) * (px - t.c.x) + (t.a.x - t.c.x) * (pz - t.c.z)) / d;
                const float l3 = 1.0f - l1 - l2;
                const float tol = pad / std::max(std::max(maxX - minX, maxZ - minZ), cell);
                if (l1 < -tol || l2 < -tol || l3 < -tol)
                    continue;
                clearCell(i, j, l1 * t.a.y + l2 * t.b.y + l3 * t.c.y);
            }
        }
    }
    for (const collision_box_t& b : m_collision_boxes)
    {
        if (b.virt || !b.enabled)
            continue;
        const int i0 = static_cast<int>(std::floor((b.lo.x - x0) / cell)), i1 = static_cast<int>(std::ceil((b.hi.x - x0) / cell));
        const int j0 = static_cast<int>(std::floor((b.lo.z - z0) / cell)), j1 = static_cast<int>(std::ceil((b.hi.z - z0) / cell));
        if ((i1 - i0 + 1) * (j1 - j0 + 1) > 250000)
            continue;
        for (int j = j0; j <= j1; ++j)
            for (int i = i0; i <= i1; ++i)
                clearCell(i, j, std::clamp(m_terrain->getHeightAt(m_snow.baseCellX(i), m_snow.baseCellZ(j)), b.lo.y, b.hi.y));
    }

    // 3. Ramp the snow down towards cleared ground over ~2 cells instead of a vertical wall.
    const int r = 2;
    std::vector<uint8_t> near(static_cast<size_t>(w) * h, 0);
    for (int j = 0; j < h; ++j)
        for (int i = 0; i < w; ++i)
        {
            int cnt = 0;
            for (int dj = -r; dj <= r; ++dj)
                for (int di = -r; di <= r; ++di)
                {
                    const int ii = i + di, jj = j + dj;
                    if (ii >= 0 && jj >= 0 && ii < w && jj < h && clear[static_cast<size_t>(jj) * w + ii])
                        ++cnt;
                }
            near[static_cast<size_t>(j) * w + i] = static_cast<uint8_t>(cnt);
        }
    std::vector<uint8_t>& base = m_snow.baseData();
    const float area = static_cast<float>((2 * r + 1) * (2 * r + 1));
    for (size_t k = 0; k < base.size(); ++k)
    {
        if (clear[k])
            base[k] = 0;
        else if (near[k])
            base[k] = static_cast<uint8_t>(base[k] * std::clamp(1.0f - 1.6f * near[k] / area, 0.0f, 1.0f));
    }
    m_snow_pad = m_snow.maxDepth();
}

// ------------------------------------------------------------------------------------------ mud

void Collisions::setMud(float x0, float z0, int w, int h, float cell, const std::vector<float>& depth)
{
    m_mud.reset();
    m_mud_pad = 0.0f;
    m_mud_water = -1e9f;
    const float deepest = depth.empty() ? 0.0f : *std::max_element(depth.begin(), depth.end());
    if (w < 2 || h < 2 || cell <= 0.0f || depth.size() != static_cast<size_t>(w) * h || deepest < 0.02f)
        return;
    m_mud.configure(x0, z0, (w - 1) * cell, (h - 1) * cell, deepest, MUD_FLOOR, deepest, cell);
    for (int j = 0; j < std::min(h, m_mud.baseH()); ++j)
        for (int i = 0; i < std::min(w, m_mud.baseW()); ++i)
            m_mud.setBase(i, j, depth[static_cast<size_t>(j) * w + i]);
    m_mud_pad = deepest;
}

float Collisions::mudFirmness(float x, float z)
{
    const float n = SnowValueNoise(x / 2.6f + 31.7f, z / 2.6f - 12.9f) * 0.65f + SnowValueNoise(x / 0.9f - 5.3f, z / 0.9f + 44.1f) * 0.35f;
    return std::clamp(0.55f + 1.8f * (n - 0.25f), 0.55f, 1.45f);
}

/// A node at or under the surface of the mud. Wheels are counted as a whole in Actor::CalcMudWheels(); here is the body:
/// the belly lies on the mud, is held back by it and leaves a trail. floorY: the hard bottom under the node.
bool Collisions::mudContact(node_t* node, float ground, float dt, float& floorY)
{
    const Vector3& p = node->AbsPosition;
    const float d0 = m_mud.fresh(p.x, p.z);
    if (d0 > 0.01f)
        floorY = ground + d0 * m_mud.floor();
    const float top = ground + d0 * m_mud.left(p.x, p.z);
    if (d0 <= 0.01f || p.y >= top)
    {
        node->nd_mud_bed = -1e9f;
        return false;
    }
    if (node->nd_tyre_node || node->nd_rim_node)
    {
        node->nd_last_collision_gm = m_gm_mud_floor;
        node->nd_last_collision_slip = Vector3(node->Velocity.x, 0.0f, node->Velocity.z);
        return true;
    }
    if (node->nd_belly <= 0.0f)
        return true;
    // It lies on the mud with its share of the underside; what holds it is the mud sticking to it and the wall it pushes.
    constexpr float GIVE = 0.06f;       // sinks in this far before the mud under it is pushed away
    const float pen = top - p.y;
    const Vector3& vel = node->Velocity;
    const float load = std::min(pen / GIVE, 1.0f);
    const float sp = std::sqrt(vel.x * vel.x + vel.z * vel.z);
    const float dx = sp > 0.02f ? vel.x / sp : 0.0f, dz = sp > 0.02f ? vel.z / sp : 0.0f;
    const float ax = p.x + dx * SNOW_LOOK, az = p.z + dz * SNOW_LOOK;
    const float topAhead = sp > 0.02f ? m_terrain->getHeightAt(ax, az) + m_mud.fresh(ax, az) * m_mud.left(ax, az) : top;
    // What carries it (as for the wheels, Actor::CalcMudWheels): gives way for good, creeps, is new where it slides on to.
    const float bears = MUD_BELLY * node->nd_belly;
    const float stiff = std::min(bears / 0.04f, 0.02f * node->mass / (dt * dt));
    float& bed = node->nd_mud_bed;
    if (bed < p.y - 0.3f || bed > ground + d0) bed = top;
    bed += (topAhead - bed) * std::min(1.0f, sp * dt / SNOW_LOOK);
    bed = std::min(bed, p.y + bears / stiff);
    const float lift = std::clamp(stiff * (bed - p.y) - 0.5f * std::sqrt(stiff * node->mass) * vel.y, 0.0f, bears);
    bed -= MUD_CREEP * lift / bears * dt;
    node->Forces.y += lift;
    if (pen > GIVE)
        m_mud.press(p.x, p.z, (p.y + GIVE - ground) / d0);
    if (sp > 0.02f)
    {
        const float ahead = topAhead - p.y;
        float hold = (MUD_STICK * node->nd_belly * load + MUD_WALL * std::sqrt(node->nd_belly) * std::clamp(ahead, 0.0f, 0.7f))
                   * (0.75f + 0.05f * std::min(sp, 20.0f)) * std::min(sp / 0.3f, 1.0f);
        hold = std::min(hold, 0.5f * node->mass * sp / std::max(dt, 1e-5f));      // never pushes it back
        node->Forces.x -= dx * hold;
        node->Forces.z -= dz * hold;
    }
    return true;
}
} // namespace RoR
