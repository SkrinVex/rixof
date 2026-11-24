/*
    This source file is part of Rigs of Rods
    Copyright 2005-2012 Pierre-Michel Ricordel
    Copyright 2007-2012 Thomas Fischer
    Copyright 2013-2024 Petr Ohlidal

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#include "RoRActor.h"
#include "ApproxMath.h"
#include "Collisions.h"
#include "DynamicCollisions.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <fstream>
#include <sstream>

using namespace Ogre;
using namespace RoR;

namespace {

struct ParserBeamDefaults
{
    float spring = DEFAULT_SPRING;
    float damp = DEFAULT_DAMP;
    float deform = BEAM_DEFORM;
    float breaking = BEAM_BREAK;
    float diameter = DEFAULT_BEAM_DIAMETER;
    float plastic_coef = BEAM_PLASTIC_COEF_DEFAULT;
    float scale_spring = 1.0f;
    float scale_damp = 1.0f;
    float scale_deform = 1.0f;
    float scale_break = 1.0f;
    bool user_defined = false;
    bool enable_advanced_deformation = false;
    bool plastic_user_defined = false;

    float GetScaledSpring() const { return spring * scale_spring; }
    float GetScaledDamp() const { return damp * scale_damp; }
    float GetScaledDeform() const
    {
        float d = BEAM_DEFORM;
        float creak = BEAM_CREAK_DEFAULT;
        if (user_defined)
        {
            d = deform;
            if (!enable_advanced_deformation && d < BEAM_DEFORM)
                d = BEAM_DEFORM;
            if (enable_advanced_deformation || (plastic_user_defined && plastic_coef >= BEAM_PLASTIC_COEF_DEFAULT))
                creak = 0.0f;
        }
        if (d < creak) d = creak;
        return d * scale_deform;
    }
    float GetScaledBreak() const { return breaking * scale_break; }
};

struct ParserNodeDefaults
{
    float load_weight = NODE_LOADWEIGHT_DEFAULT;
    float friction = NODE_FRICTION_COEF_DEFAULT;
    float volume = NODE_VOLUME_COEF_DEFAULT;
    float surface = NODE_SURFACE_COEF_DEFAULT;
    std::string options;
};

static std::vector<std::string> SplitArgs(const std::string& line)
{
    std::vector<std::string> out;
    std::string cur;
    for (char ch : line)
    {
        if (ch == ',' || ch == ' ' || ch == '\t')
        {
            if (!cur.empty())
            {
                out.push_back(cur);
                cur.clear();
            }
        }
        else
        {
            cur.push_back(ch);
        }
    }
    if (!cur.empty()) out.push_back(cur);
    return out;
}

static std::vector<std::string> SplitCommaOrSpaceKeepEmpty(const std::string& line)
{
    // Used when commas separate arguments and whitespace may appear around them
    if (line.find(',') != std::string::npos)
    {
        std::vector<std::string> out;
        std::stringstream ss(line);
        std::string item;
        while (std::getline(ss, item, ','))
        {
            StringUtil::trim(item);
            out.push_back(item);
        }
        return out;
    }
    return SplitArgs(line);
}

static float ParseFloat(const std::string& s, float def = 0.0f)
{
    if (s.empty()) return def;
    char* end = nullptr;
    float v = std::strtof(s.c_str(), &end);
    return (end == s.c_str()) ? def : v;
}

static int ParseInt(const std::string& s, int def = 0)
{
    if (s.empty()) return def;
    char* end = nullptr;
    long v = std::strtol(s.c_str(), &end, 10);
    return (end == s.c_str()) ? def : static_cast<int>(v);
}

static std::string StripInlineComment(const std::string& raw)
{
    std::string s = raw;
    if (!s.empty() && s.back() == '\r') s.pop_back();
    StringUtil::trim(s);
    if (s.empty() || s[0] == ';' || (s.size() >= 2 && s[0] == '/' && s[1] == '/'))
        return "";
    // Remove trailing ; comment if any
    auto sc = s.find(';');
    if (sc != std::string::npos) s = s.substr(0, sc);
    auto sl = s.find("//");
    if (sl != std::string::npos) s = s.substr(0, sl);
    StringUtil::trim(s);
    return s;
}

} // namespace

Actor::Actor()
{
    for (int i = 0; i < MAX_CAMERAS; ++i)
    {
        ar_camera_node_pos[i] = NODENUM_INVALID;
        ar_camera_node_dir[i] = NODENUM_INVALID;
        ar_camera_node_roll[i] = NODENUM_INVALID;
    }
    ar_submesh_ground_model.va = 3.0f;
    ar_submesh_ground_model.ms = 0.8f;
    ar_submesh_ground_model.mc = 0.6f;
    ar_submesh_ground_model.t2 = 0.01f;
    ar_submesh_ground_model.vs = 6.0f;
    ar_submesh_ground_model.alpha = 2.0f;
    ar_submesh_ground_model.strength = 1.0f;
    std::strncpy(ar_submesh_ground_model.name, "cab_submesh", 255);
}

Actor::~Actor()
{
    for (int i = 0; i < m_num_wheel_diffs; i++)
    {
        delete m_wheel_diffs[i];
        m_wheel_diffs[i] = nullptr;
    }
    for (int i = 0; i < m_num_axle_diffs; i++)
    {
        delete m_axle_diffs[i];
        m_axle_diffs[i] = nullptr;
    }
}

bool Actor::LoadFromTruckFile(
    const std::string& filePath,
    const Vector3& spawnPos,
    const Quaternion& spawnRot,
    const std::string& torqueModelsText,
    const std::string& inertiaModelsText)
{
    std::ifstream ifs(filePath);
    if (!ifs.is_open()) return false;
    std::ostringstream oss;
    oss << ifs.rdbuf();
    return LoadFromTruckText(oss.str(), filePath, spawnPos, spawnRot, torqueModelsText, inertiaModelsText);
}

bool Actor::LoadFromTruckText(
    const std::string& truckContent,
    const std::string& filename,
    const Vector3& spawnPos,
    const Quaternion& spawnRot,
    const std::string& torqueModelsText,
    const std::string& inertiaModelsText)
{
    // Clean any previous state
    for (int i = 0; i < m_num_wheel_diffs; i++) { delete m_wheel_diffs[i]; m_wheel_diffs[i] = nullptr; }
    for (int i = 0; i < m_num_axle_diffs; i++) { delete m_axle_diffs[i]; m_axle_diffs[i] = nullptr; }
    m_num_wheel_diffs = 0;
    m_num_axle_diffs = 0;
    m_transfer_case.reset();
    m_has_axles_section = false;
    ar_nodes_storage.clear();
    ar_beams_storage.clear();
    ar_shocks_storage.clear();
    ar_hydros.clear();
    ar_rotators_storage.clear();
    ar_submesh_tris.clear();
    ar_cinecam_nodes.clear();
    m_node_id_to_index.clear();
    m_node_name_to_index.clear();
    ar_nodes_id.clear();
    ar_nodes_name.clear();
    ar_nodes_spawn_offsets.clear();
    ar_nodes_override_loadweights.clear();
    ar_minimass.clear();
    ar_beams_invisible.clear();
    ar_beams_user_defined.clear();
    ar_num_nodes = 0;
    ar_num_beams = 0;
    ar_num_shocks = 0;
    ar_num_wheels = 0;
    m_num_proped_wheels = 0;
    ar_num_cameras = 0;
    ar_num_cabs = 0;
    ar_num_collcabs = 0;
    ar_num_contacters = 0;
    ar_num_contactable_nodes = 0;
    ar_has_active_shocks = false;
    m_has_command_beams = false;
    ar_engine.reset();
    ar_managed_materials.clear();
    ar_flexbody_defs.clear();
    ar_prop_defs.clear();
    ar_flexbodies.clear();
    ar_wheel_visuals.clear();
    ar_loaded_meshes.clear();

    if (!inertiaModelsText.empty())
        m_inertia_cfg.LoadDefaultInertiaModelsFromText(inertiaModelsText);

    ar_filename = filename;
    m_spawn_position = spawnPos;
    m_spawn_rotation = spawnRot;
    ar_origin = spawnPos;

    // Reserve generous contiguous storage so pointers (p1, p2, shock, wheel nodes) never invalidate during construction
    ar_nodes_storage.reserve(4096);
    ar_beams_storage.reserve(16384);
    ar_shocks_storage.reserve(512);

    enum class Section
    {
        NONE, GLOBALS, ENGINE, ENGOPTION, ENGTURBO, TORQUECURVE, BRAKES, MINIMASS,
        MANAGEDMATERIALS, FLEXBODIES, PROPS,
        NODES, NODES2, BEAMS, SHOCKS, SHOCKS2, SHOCKS3, HYDROS,
        COMMANDS, COMMANDS2, WHEELS, WHEELS2, MESHWHEELS, MESHWHEELS2, FLEXBODYWHEELS,
        AXLES, CAMERAS, CINECAM, CONTACTERS, FIXES, ROPABLES,
        SUBMESH_TEXCOORDS, SUBMESH_CAB, IGNORED
    };

    Section section = Section::NONE;
    ParserBeamDefaults beamDef;
    ParserNodeDefaults nodeDef;
    float globalMinimass = DEFAULT_MINIMASS;
    int currentDetacherGroup = DEFAULT_DETACHER_GROUP;
    bool currentSubmeshBackmesh = false;
    std::unordered_map<NodeNum_t, std::pair<float, float>> currentSubmeshTexcoords;

    struct DeferredWheel
    {
        int type = 0; // 0=wheels, 1=wheels2, 2=meshwheels, 3=meshwheels2, 4=flexbodywheels
        float radius = 0.4f;
        float rim_radius = 0.25f;
        float width = 0.3f;
        unsigned int num_rays = 10;
        std::string n1, n2, snode, arm;
        int braking = 1;
        int propulsion = 0;
        float mass = 100.0f;
        float tyre_spring = 400000.0f;
        float tyre_damp = 3000.0f;
        float rim_spring = 400000.0f;
        float rim_damp = 3000.0f;
        bool rim_reverse = false;
        std::string rim_mesh;
        std::string band_material;
        ParserBeamDefaults bd;
        ParserNodeDefaults nd;
    };
    std::vector<DeferredWheel> deferredWheels;
    std::vector<std::array<std::string, 4>> deferredAxles;
    std::vector<std::string> deferredAxleOpts;

    auto resolveNode = [&](const std::string& token) -> NodeNum_t
    {
        std::string t = token;
        StringUtil::trim(t);
        if (t.empty()) return NODENUM_INVALID;
        auto itName = m_node_name_to_index.find(t);
        if (itName != m_node_name_to_index.end()) return itName->second;
        int id = ParseInt(t, -1);
        if (id < 0) id = -id; // Legacy RoR rule in RigDef_Parser::_ParseNodeRef
        auto itId = m_node_id_to_index.find(id);
        if (itId != m_node_id_to_index.end()) return itId->second;
        if (id >= 0 && id < ar_num_nodes) return static_cast<NodeNum_t>(id);
        return NODENUM_INVALID;
    };

    auto addNode = [&](int numericId, const std::string& namedId, const Vector3& localPos, const std::string& opts, float loadWeightOverride) -> NodeNum_t
    {
        NodeNum_t idx = static_cast<NodeNum_t>(ar_nodes_storage.size());
        ar_nodes_storage.emplace_back();
        node_t& n = ar_nodes_storage.back();
        n.pos = idx;
        Vector3 rotated = spawnRot * localPos;
        n.AbsPosition = spawnPos + rotated;
        n.RelPosition = n.AbsPosition - ar_origin;
        n.friction_coef = nodeDef.friction;
        n.volume_coef = nodeDef.volume;
        n.surface_coef = nodeDef.surface;
        n.buoyancy = ar_dry_mass / 15.0f;

        std::string allOpts = nodeDef.options + opts;
        if (allOpts.find('c') != std::string::npos) n.nd_no_ground_contact = true;
        if (allOpts.find('m') != std::string::npos) n.nd_no_mouse_grab = true;
        if (allOpts.find('b') != std::string::npos) n.buoyancy = 10000.0f;
        if (nodeDef.load_weight >= 0.0f)
        {
            n.mass = nodeDef.load_weight;
            n.nd_override_mass = true;
            n.nd_loaded_mass = true;
        }
        if (allOpts.find('l') != std::string::npos)
        {
            n.nd_loaded_mass = true;
            if (loadWeightOverride >= 0.0f)
            {
                n.nd_override_mass = true;
                n.mass = loadWeightOverride;
            }
        }

        ar_nodes_id.push_back(numericId);
        ar_nodes_name.push_back(namedId);
        ar_nodes_spawn_offsets.push_back(localPos);
        ar_nodes_override_loadweights.push_back(n.nd_override_mass ? n.mass : -1.0f);
        ar_minimass.push_back(globalMinimass);

        if (numericId >= 0) m_node_id_to_index[numericId] = idx;
        if (!namedId.empty()) m_node_name_to_index[namedId] = idx;

        ar_num_nodes = static_cast<int>(ar_nodes_storage.size());
        ar_nodes = ar_nodes_storage.data();
        return idx;
    };

    auto addBeam = [&](NodeNum_t n1, NodeNum_t n2, const ParserBeamDefaults& bd, int detacherGroup) -> int
    {
        int idx = static_cast<int>(ar_beams_storage.size());
        ar_beams_storage.emplace_back();
        beam_t& b = ar_beams_storage.back();
        b.p1 = &ar_nodes_storage[n1];
        b.p2 = &ar_nodes_storage[n2];
        b.k = bd.GetScaledSpring();
        b.d = bd.GetScaledDamp();
        b.strength = bd.GetScaledBreak();
        float defThresh = bd.GetScaledDeform();
        b.minmaxposnegstress = defThresh;
        b.maxposstress = defThresh;
        b.maxnegstress = -defThresh;
        b.plastic_coef = bd.plastic_coef;
        b.detacher_group = detacherGroup;
        float len = (b.p1->RelPosition - b.p2->RelPosition).length();
        b.L = std::max(0.001f, len);
        b.refL = b.L;

        ar_beams_invisible.push_back(false);
        ar_beams_user_defined.push_back(false);
        ar_num_beams = static_cast<int>(ar_beams_storage.size());
        ar_beams = ar_beams_storage.data();
        return idx;
    };

    // Pending engine options / turbo / torquecurve read in any order
    bool hasEngine = false;
    float engMinRpm = 1000.f, engMaxRpm = 2200.f, engTorque = 1500.f, engDiff = 3.5f;
    float engRev = 8.0f, engNeut = 0.0f;
    std::vector<float> engGears;
    bool hasEngOption = false;
    float eoInertia = 10.f, eoClutch = -1.f, eoCtime = 0.2f, eoStime = 0.5f, eoPstime = 0.2f;
    float eoIrpm = 800.f, eoSrpm = 300.f, eoMaxMix = 0.1f, eoMinMix = 0.0f, eoBrake = -1.f;
    char eoType = 't';
    std::vector<std::pair<float, float>> customTorqueCurvePts;
    std::string namedTorqueModel;
    std::vector<NodeNum_t> fixedNodes;

    std::istringstream iss(truckContent);
    std::string rawLine;
    bool firstLine = true;

    while (std::getline(iss, rawLine))
    {
        if (firstLine)
        {
            firstLine = false;
            std::string title = rawLine;
            if (!title.empty() && title.back() == '\r') title.pop_back();
            StringUtil::trim(title);
            if (!title.empty() && title[0] != ';')
            {
                ar_design_name = title;
                continue;
            }
        }

        std::string line = StripInlineComment(rawLine);
        if (line.empty()) continue;

        // Lowercase first word for keyword matching
        std::string firstTok;
        {
            size_t pos = line.find_first_of(" \t,");
            firstTok = (pos == std::string::npos) ? line : line.substr(0, pos);
            StringUtil::toLowerCase(firstTok);
        }

        // Directives that can appear anywhere
        if (firstTok == "set_beam_defaults")
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line.substr(firstTok.size()));
            beamDef.user_defined = true;
            if (args.size() >= 1) { float v = ParseFloat(args[0], -1.f); beamDef.spring = (v < 0.f) ? DEFAULT_SPRING : v; }
            if (args.size() >= 2) { float v = ParseFloat(args[1], -1.f); beamDef.damp = (v < 0.f) ? DEFAULT_DAMP : v; }
            if (args.size() >= 3) { float v = ParseFloat(args[2], -1.f); beamDef.deform = (v < 0.f) ? BEAM_DEFORM : v; }
            if (args.size() >= 4) { float v = ParseFloat(args[3], -1.f); beamDef.breaking = (v < 0.f) ? BEAM_BREAK : v; }
            if (args.size() >= 5) { float v = ParseFloat(args[4], -1.f); beamDef.diameter = (v < 0.f) ? DEFAULT_BEAM_DIAMETER : v; }
            if (args.size() >= 7) { float v = ParseFloat(args[6], -1.f); if (v >= 0.f) { beamDef.plastic_coef = v; beamDef.plastic_user_defined = true; } }
            continue;
        }
        if (firstTok == "set_beam_defaults_scale")
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line.substr(firstTok.size()));
            if (args.size() >= 1) beamDef.scale_spring = ParseFloat(args[0], 1.f);
            if (args.size() >= 2) beamDef.scale_damp = ParseFloat(args[1], 1.f);
            if (args.size() >= 3) beamDef.scale_deform = ParseFloat(args[2], 1.f);
            if (args.size() >= 4) beamDef.scale_break = ParseFloat(args[3], 1.f);
            continue;
        }
        if (firstTok == "set_node_defaults")
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line.substr(firstTok.size()));
            if (args.size() >= 1) nodeDef.load_weight = ParseFloat(args[0], -1.f);
            if (args.size() >= 2) { float v = ParseFloat(args[1], -1.f); nodeDef.friction = (v < 0.f) ? NODE_FRICTION_COEF_DEFAULT : v; }
            if (args.size() >= 3) { float v = ParseFloat(args[2], -1.f); nodeDef.volume = (v < 0.f) ? NODE_VOLUME_COEF_DEFAULT : v; }
            if (args.size() >= 4) { float v = ParseFloat(args[3], -1.f); nodeDef.surface = (v < 0.f) ? NODE_SURFACE_COEF_DEFAULT : v; }
            if (args.size() >= 5) nodeDef.options = args[4];
            continue;
        }
        if (firstTok == "set_default_minimass")
        {
            auto args = SplitArgs(line.substr(firstTok.size()));
            if (!args.empty()) globalMinimass = ParseFloat(args[0], DEFAULT_MINIMASS);
            continue;
        }
        if (firstTok == "enable_advanced_deformation")
        {
            beamDef.enable_advanced_deformation = true;
            continue;
        }
        if (firstTok == "detacher_group")
        {
            auto args = SplitArgs(line.substr(firstTok.size()));
            if (!args.empty()) currentDetacherGroup = ParseInt(args[0], 0);
            continue;
        }
        if (firstTok == "minimass")
        {
            auto args = SplitArgs(line.substr(firstTok.size()));
            if (!args.empty())
            {
                globalMinimass = ParseFloat(args[0], DEFAULT_MINIMASS);
                if (args.size() >= 2 && args[1].find('l') != std::string::npos)
                    ar_minimass_skip_loaded_nodes = true;
            }
            else
            {
                section = Section::MINIMASS;
            }
            continue;
        }

        // Section headers
        if (firstTok == "globals") { section = Section::GLOBALS; continue; }
        if (firstTok == "engine") { section = Section::ENGINE; continue; }
        if (firstTok == "engoption") { section = Section::ENGOPTION; continue; }
        if (firstTok == "engturbo") { section = Section::ENGTURBO; continue; }
        if (firstTok == "torquecurve") { section = Section::TORQUECURVE; continue; }
        if (firstTok == "brakes") { section = Section::BRAKES; continue; }
        if (firstTok == "nodes") { section = Section::NODES; continue; }
        if (firstTok == "nodes2") { section = Section::NODES2; continue; }
        if (firstTok == "beams") { section = Section::BEAMS; continue; }
        if (firstTok == "shocks") { section = Section::SHOCKS; continue; }
        if (firstTok == "shocks2") { section = Section::SHOCKS2; continue; }
        if (firstTok == "shocks3") { section = Section::SHOCKS3; continue; }
        if (firstTok == "hydros") { section = Section::HYDROS; continue; }
        if (firstTok == "commands") { section = Section::COMMANDS; continue; }
        if (firstTok == "commands2") { section = Section::COMMANDS2; continue; }
        if (firstTok == "wheels") { section = Section::WHEELS; continue; }
        if (firstTok == "wheels2") { section = Section::WHEELS2; continue; }
        if (firstTok == "meshwheels") { section = Section::MESHWHEELS; continue; }
        if (firstTok == "meshwheels2") { section = Section::MESHWHEELS2; continue; }
        if (firstTok == "flexbodywheels") { section = Section::FLEXBODYWHEELS; continue; }
        if (firstTok == "axles") { section = Section::AXLES; continue; }
        if (firstTok == "cameras") { section = Section::CAMERAS; continue; }
        if (firstTok == "cinecam") { section = Section::CINECAM; continue; }
        if (firstTok == "contacters") { section = Section::CONTACTERS; continue; }
        if (firstTok == "fixes") { section = Section::FIXES; continue; }
        if (firstTok == "ropables") { section = Section::ROPABLES; continue; }
        if (firstTok == "submesh")
        {
            currentSubmeshBackmesh = false;
            currentSubmeshTexcoords.clear();
            section = Section::IGNORED;
            continue;
        }
        if (firstTok == "texcoords") { section = Section::SUBMESH_TEXCOORDS; continue; }
        if (firstTok == "cab") { section = Section::SUBMESH_CAB; continue; }
        if (firstTok == "backmesh")
        {
            currentSubmeshBackmesh = true;
            // Mark already-emitted triangles in this submesh? In RoR, backmesh appears after cab in a submesh block!
            // Let's inspect: in b6b0UID-semi.truck & 95bbUID-agoras.truck, `backmesh` appears right after `cab` lines.
            continue;
        }
        if (firstTok == "managedmaterials") { section = Section::MANAGEDMATERIALS; continue; }
        if (firstTok == "flexbodies") { section = Section::FLEXBODIES; continue; }
        if (firstTok == "props") { section = Section::PROPS; continue; }
        if (firstTok == "end") { section = Section::NONE; continue; }

        if (firstTok == "forset" && section == Section::FLEXBODIES && !ar_flexbody_defs.empty())
        {
            std::string rest = line.substr(firstTok.size());
            auto toks = SplitArgs(rest);
            auto& fset = ar_flexbody_defs.back().forsetNodes;
            bool excluding = false;
            for (const auto& tok : toks)
            {
                std::string lt = tok;
                StringUtil::toLowerCase(lt);
                if (lt == "exclude") { excluding = true; continue; }
                if (lt == "include") { excluding = false; continue; }
                auto dash = tok.find('-');
                if (dash != std::string::npos && dash > 0 && dash + 1 < tok.size())
                {
                    int a = ParseInt(tok.substr(0, dash), -1);
                    int b = ParseInt(tok.substr(dash + 1), -1);
                    if (a >= 0 && b >= a)
                    {
                        for (int id = a; id <= b; ++id)
                        {
                            NodeNum_t nid = resolveNode(std::to_string(id));
                            if (nid == NODENUM_INVALID) continue;
                            if (!excluding) fset.push_back(nid);
                            else fset.erase(std::remove(fset.begin(), fset.end(), nid), fset.end());
                        }
                    }
                }
                else
                {
                    NodeNum_t nid = resolveNode(tok);
                    if (nid != NODENUM_INVALID)
                    {
                        if (!excluding) fset.push_back(nid);
                        else fset.erase(std::remove(fset.begin(), fset.end(), nid), fset.end());
                    }
                }
            }
            continue;
        }

        if (firstTok == "forwardcommands" || firstTok == "importcommands" || firstTok == "flares" ||
            firstTok == "flares2" || firstTok == "flares3" ||
            firstTok == "exhausts" || firstTok == "particles" || firstTok == "soundsources" ||
            firstTok == "soundsources2" || firstTok == "meshwheels_config" ||
            firstTok == "author" || firstTok == "fileinfo" || firstTok == "guid" || firstTok == "fileformatversion" ||
            firstTok == "description" || firstTok == "help" || firstTok == "extcamera" || firstTok == "rollon" ||
            firstTok == "disabledefaultsounds" || firstTok == "envmap" || firstTok == "position_nodes" ||
            firstTok == "add_animation" || firstTok == "sectionconfig" || firstTok == "section" ||
            firstTok == "end_section" || firstTok == "collisionboxes" || firstTok == "camerarails" ||
            firstTok == "fusedrag" || firstTok == "wings" || firstTok == "airbrakes" ||
            firstTok == "turboprops" || firstTok == "turbojets" || firstTok == "pistonprops" ||
            firstTok == "screwprops" || firstTok == "anti_lock_brakes" || firstTok == "antilockbrakes" ||
            firstTok == "traction_control" || firstTok == "tractioncontrol" || firstTok == "cruisecontrol" ||
            firstTok == "slidenodes" || firstTok == "ties" || firstTok == "hooks" || firstTok == "ropes" ||
            firstTok == "rotators" || firstTok == "rotators2" || firstTok == "animators" || firstTok == "triggers")
        {
            if (firstTok != "author" && firstTok != "fileinfo" && firstTok != "guid" &&
                firstTok != "fileformatversion" && firstTok != "forwardcommands" && firstTok != "importcommands" &&
                firstTok != "rollon" && firstTok != "disabledefaultsounds" && firstTok != "extcamera" &&
                firstTok != "end_section")
            {
                section = Section::IGNORED;
            }
            continue;
        }

        // Section body parsing
        switch (section)
        {
        case Section::GLOBALS:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 1) ar_dry_mass = ParseFloat(args[0], 1000.f);
            if (args.size() >= 2) ar_load_mass = ParseFloat(args[1], 0.f);
            break;
        }
        case Section::MINIMASS:
        {
            auto args = SplitArgs(line);
            if (!args.empty())
            {
                globalMinimass = ParseFloat(args[0], DEFAULT_MINIMASS);
                if (args.size() >= 2 && args[1].find('l') != std::string::npos)
                    ar_minimass_skip_loaded_nodes = true;
            }
            break;
        }
        case Section::MANAGEDMATERIALS:
        {
            auto args = SplitArgs(line);
            if (args.size() >= 3)
            {
                ManagedMaterialDef mm;
                mm.name = args[0];
                mm.effect = args[1];
                mm.tex1 = (args[2] != "-") ? args[2] : "";
                if (args.size() >= 4 && args[3] != "-") mm.tex2 = args[3];
                if (args.size() >= 5 && args[4] != "-") mm.tex3 = args[4];
                ar_managed_materials.push_back(mm);
            }
            break;
        }
        case Section::FLEXBODIES:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 10)
            {
                FlexBodyDef fb;
                fb.refNode = resolveNode(args[0]);
                fb.xNode = resolveNode(args[1]);
                fb.yNode = resolveNode(args[2]);
                fb.offset = Vector3(ParseFloat(args[3]), ParseFloat(args[4]), ParseFloat(args[5]));
                fb.rotDeg = Vector3(ParseFloat(args[6]), ParseFloat(args[7]), ParseFloat(args[8]));
                auto mtoks = SplitArgs(args[9]);
                if (!mtoks.empty()) fb.meshName = mtoks[0];
                if (!fb.meshName.empty())
                    ar_flexbody_defs.push_back(fb);
            }
            break;
        }
        case Section::PROPS:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 10)
            {
                PropDef pd;
                pd.refNode = resolveNode(args[0]);
                pd.xNode = resolveNode(args[1]);
                pd.yNode = resolveNode(args[2]);
                pd.offset = Vector3(ParseFloat(args[3]), ParseFloat(args[4]), ParseFloat(args[5]));
                pd.rotDeg = Vector3(ParseFloat(args[6]), ParseFloat(args[7]), ParseFloat(args[8]));
                auto mtoks = SplitArgs(args[9]);
                if (!mtoks.empty()) pd.meshName = mtoks[0];
                if (mtoks.size() >= 2 && mtoks[1].find(".mesh") != std::string::npos)
                {
                    pd.isSteeringWheel = true;
                    pd.steerMeshName = mtoks[1];
                    float sx = (mtoks.size() >= 3) ? ParseFloat(mtoks[2], 0.f) : 0.f;
                    float sy = (args.size() >= 11) ? ParseFloat(args[10], 0.f) : 0.f;
                    float sz = (args.size() >= 12) ? ParseFloat(args[11], 0.f) : 0.f;
                    pd.steerOffset = Vector3(sx, sy, sz);
                    pd.steerMaxAngle = (args.size() >= 13) ? ParseFloat(args[12], 450.f) : 450.f;
                }
                if (!pd.meshName.empty())
                    ar_prop_defs.push_back(pd);
            }
            break;
        }
        case Section::ENGINE:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 7)
            {
                hasEngine = true;
                engMinRpm = ParseFloat(args[0], 1000.f);
                engMaxRpm = ParseFloat(args[1], 2200.f);
                engTorque = ParseFloat(args[2], 1500.f);
                engDiff = ParseFloat(args[3], 3.5f);
                engRev = ParseFloat(args[4], 8.0f);
                engNeut = ParseFloat(args[5], 0.0f);
                engGears.clear();
                for (size_t gi = 6; gi < args.size(); ++gi)
                {
                    float g = ParseFloat(args[gi], -1.0f);
                    if (g <= 0.0f) break;
                    engGears.push_back(g);
                }
                if (engGears.empty()) engGears.push_back(3.5f);
            }
            break;
        }
        case Section::ENGOPTION:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            hasEngOption = true;
            if (args.size() >= 1) eoInertia = ParseFloat(args[0], 10.f);
            if (args.size() >= 2 && !args[1].empty()) eoType = args[1][0];
            if (args.size() >= 3) eoClutch = ParseFloat(args[2], -1.f);
            if (args.size() >= 4) eoCtime = ParseFloat(args[3], 0.2f);
            if (args.size() >= 5) eoStime = ParseFloat(args[4], 0.5f);
            if (args.size() >= 6) eoPstime = ParseFloat(args[5], 0.2f);
            if (args.size() >= 7) eoIrpm = ParseFloat(args[6], 800.f);
            if (args.size() >= 8) eoSrpm = ParseFloat(args[7], 300.f);
            if (args.size() >= 9) eoMaxMix = ParseFloat(args[8], 0.1f);
            if (args.size() >= 10) eoMinMix = ParseFloat(args[9], 0.0f);
            if (args.size() >= 11) eoBrake = ParseFloat(args[10], -1.f);
            break;
        }
        case Section::TORQUECURVE:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() == 1) namedTorqueModel = args[0];
            else if (args.size() >= 2) customTorqueCurvePts.emplace_back(ParseFloat(args[0]), ParseFloat(args[1]));
            break;
        }
        case Section::BRAKES:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (!args.empty())
            {
                ar_brake_force = ParseFloat(args[0], 30000.f);
                m_handbrake_force = (args.size() >= 2) ? ParseFloat(args[1], 2.0f * ar_brake_force) : (2.0f * ar_brake_force);
            }
            break;
        }
        case Section::NODES:
        case Section::NODES2:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 4)
            {
                int nid = (section == Section::NODES) ? ParseInt(args[0], -1) : -1;
                std::string nname = (section == Section::NODES2) ? args[0] : "";
                Vector3 pos(ParseFloat(args[1]), ParseFloat(args[2]), ParseFloat(args[3]));
                std::string opts = (args.size() >= 5) ? args[4] : "";
                float lw = (args.size() >= 6) ? ParseFloat(args[5], -1.0f) : -1.0f;
                if (lw < 0.0f && !opts.empty())
                {
                    auto otoks = SplitArgs(opts);
                    if (otoks.size() >= 2)
                    {
                        opts = otoks[0];
                        lw = ParseFloat(otoks[1], -1.0f);
                    }
                }
                addNode(nid, nname, pos, opts, lw);
            }
            break;
        }
        case Section::BEAMS:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 2)
            {
                NodeNum_t n1 = resolveNode(args[0]);
                NodeNum_t n2 = resolveNode(args[1]);
                if (n1 != NODENUM_INVALID && n2 != NODENUM_INVALID && n1 != n2)
                {
                    int bi = addBeam(n1, n2, beamDef, currentDetacherGroup);
                    beam_t& b = ar_beams_storage[bi];
                    b.bm_type = BEAM_NORMAL;
                    ar_beams_user_defined[bi] = true;
                    std::string opts = (args.size() >= 3) ? args[2] : "";
                    if (opts.find('i') != std::string::npos) ar_beams_invisible[bi] = true;
                    if (opts.find('r') != std::string::npos) b.bounded = ROPE;
                    if (opts.find('s') != std::string::npos)
                    {
                        b.bounded = SUPPORTBEAM;
                        b.longbound = (args.size() >= 4) ? ParseFloat(args[3], SUPPORT_BEAM_LIMIT_DEFAULT) : SUPPORT_BEAM_LIMIT_DEFAULT;
                    }
                }
            }
            break;
        }
        case Section::SHOCKS:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 7)
            {
                NodeNum_t n1 = resolveNode(args[0]);
                NodeNum_t n2 = resolveNode(args[1]);
                if (n1 != NODENUM_INVALID && n2 != NODENUM_INVALID)
                {
                    int bi = addBeam(n1, n2, beamDef, currentDetacherGroup);
                    beam_t& b = ar_beams_storage[bi];
                    b.k = ParseFloat(args[2], DEFAULT_SPRING);
                    b.d = ParseFloat(args[3], DEFAULT_DAMP);
                    b.shortbound = ParseFloat(args[4], 0.3f);
                    b.longbound = ParseFloat(args[5], 0.3f);
                    float precomp = ParseFloat(args[6], 1.0f);
                    std::string opts = (args.size() >= 8) ? args[7] : "";
                    if (opts.find('m') != std::string::npos && b.L > 1e-4f)
                    {
                        b.shortbound /= b.L;
                        b.longbound /= b.L;
                    }
                    b.L *= precomp;
                    b.refL *= precomp;
                    b.bounded = SHOCK1;
                    b.bm_type = BEAM_HYDRO;
                    b.strength = beamDef.breaking * 4.0f;
                    if (opts.find('i') != std::string::npos) ar_beams_invisible[bi] = true;

                    shock_t sh;
                    sh.beamid = bi;
                    sh.flags = SHOCK_FLAG_NORMAL;
                    if (opts.find('L') != std::string::npos) { sh.flags = SHOCK_FLAG_LACTIVE; ar_has_active_shocks = true; }
                    if (opts.find('R') != std::string::npos) { sh.flags = SHOCK_FLAG_RACTIVE; ar_has_active_shocks = true; }
                    sh.sbd_spring = beamDef.spring;
                    sh.sbd_damp = beamDef.damp;
                    sh.sbd_break = beamDef.breaking;
                    sh.shock_precompression = precomp;
                    ar_shocks_storage.push_back(sh);
                    ar_shocks = ar_shocks_storage.data();
                    ar_num_shocks = static_cast<int>(ar_shocks_storage.size());
                    ar_beams_storage[bi].shock = &ar_shocks_storage.back();
                }
            }
            break;
        }
        case Section::SHOCKS2:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 13)
            {
                NodeNum_t n1 = resolveNode(args[0]);
                NodeNum_t n2 = resolveNode(args[1]);
                if (n1 != NODENUM_INVALID && n2 != NODENUM_INVALID)
                {
                    int bi = addBeam(n1, n2, beamDef, currentDetacherGroup);
                    beam_t& b = ar_beams_storage[bi];
                    float springin = ParseFloat(args[2]);
                    float dampin = ParseFloat(args[3]);
                    float sprogin = ParseFloat(args[4]);
                    float dprogin = ParseFloat(args[5]);
                    float springout = ParseFloat(args[6]);
                    float dampout = ParseFloat(args[7]);
                    float sprogout = ParseFloat(args[8]);
                    float dprogout = ParseFloat(args[9]);
                    float sb = ParseFloat(args[10]);
                    float lb = ParseFloat(args[11]);
                    float precomp = ParseFloat(args[12], 1.0f);
                    std::string opts = (args.size() >= 14) ? args[13] : "";
                    if (opts.find('m') != std::string::npos && b.L > 1e-4f) { sb /= b.L; lb /= b.L; }
                    else if (opts.find('M') != std::string::npos && b.L > 1e-4f) { sb = (b.L - sb) / b.L; lb = (lb - b.L) / b.L; }
                    b.L *= precomp;
                    b.refL *= precomp;
                    b.shortbound = sb;
                    b.longbound = lb;
                    b.bounded = SHOCK2;
                    b.bm_type = BEAM_HYDRO;
                    b.k = springin;
                    b.d = dampin;
                    b.strength = beamDef.breaking * 4.0f;

                    shock_t sh;
                    sh.beamid = bi;
                    sh.flags = SHOCK_FLAG_ISSHOCK2 | ((opts.find('s') != std::string::npos) ? SHOCK_FLAG_SOFTBUMP : SHOCK_FLAG_NORMAL);
                    sh.springin = springin; sh.dampin = dampin; sh.sprogin = sprogin; sh.dprogin = dprogin;
                    sh.springout = springout; sh.dampout = dampout; sh.sprogout = sprogout; sh.dprogout = dprogout;
                    sh.sbd_spring = beamDef.spring; sh.sbd_damp = beamDef.damp; sh.sbd_break = beamDef.breaking;
                    sh.shock_precompression = precomp;
                    ar_shocks_storage.push_back(sh);
                    ar_shocks = ar_shocks_storage.data();
                    ar_num_shocks = static_cast<int>(ar_shocks_storage.size());
                    ar_beams_storage[bi].shock = &ar_shocks_storage.back();
                }
            }
            break;
        }
        case Section::HYDROS:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 3)
            {
                NodeNum_t n1 = resolveNode(args[0]);
                NodeNum_t n2 = resolveNode(args[1]);
                if (n1 != NODENUM_INVALID && n2 != NODENUM_INVALID)
                {
                    int bi = addBeam(n1, n2, beamDef, currentDetacherGroup);
                    beam_t& b = ar_beams_storage[bi];
                    b.bm_type = BEAM_HYDRO;
                    hydrobeam_t hb;
                    hb.hb_beam_index = static_cast<uint16_t>(bi);
                    hb.hb_ref_length = b.L;
                    hb.hb_speed = ParseFloat(args[2]);
                    std::string opts = (args.size() >= 4) ? args[3] : "n";
                    if (opts.find('j') != std::string::npos || opts.find('i') != std::string::npos) ar_beams_invisible[bi] = true;
                    if (opts.find('s') != std::string::npos) hb.hb_flags |= HYDRO_FLAG_SPEED;
                    if (opts.find('n') != std::string::npos || opts.find('i') != std::string::npos || hb.hb_flags == 0)
                        hb.hb_flags |= HYDRO_FLAG_DIR;
                    if (args.size() >= 7)
                        hb.hb_inertia.SetCmdKeyDelay(m_inertia_cfg, ParseFloat(args[4]), ParseFloat(args[5]), args[6], args.size() >= 8 ? args[7] : args[6]);
                    ar_hydros.push_back(hb);
                }
            }
            break;
        }
        case Section::COMMANDS:
        case Section::COMMANDS2:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 2)
            {
                NodeNum_t n1 = resolveNode(args[0]);
                NodeNum_t n2 = resolveNode(args[1]);
                if (n1 != NODENUM_INVALID && n2 != NODENUM_INVALID)
                {
                    int bi = addBeam(n1, n2, beamDef, currentDetacherGroup);
                    ar_beams_storage[bi].bm_type = BEAM_NORMAL;
                    ar_beams_invisible[bi] = true;
                }
            }
            break;
        }
        case Section::WHEELS:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 12)
            {
                DeferredWheel dw;
                dw.type = 0;
                dw.radius = ParseFloat(args[0], 0.45f);
                dw.width = ParseFloat(args[1], 0.3f);
                dw.num_rays = static_cast<unsigned int>(std::max(4, ParseInt(args[2], 12)));
                dw.n1 = args[3];
                dw.n2 = args[4];
                dw.snode = args[5];
                dw.braking = ParseInt(args[6], 1);
                dw.propulsion = ParseInt(args[7], 0);
                dw.arm = args[8];
                dw.mass = ParseFloat(args[9], 100.0f);
                dw.tyre_spring = ParseFloat(args[10], 400000.0f);
                dw.tyre_damp = ParseFloat(args[11], 3000.0f);
                dw.rim_spring = dw.tyre_spring;
                dw.rim_damp = dw.tyre_damp;
                dw.bd = beamDef;
                dw.nd = nodeDef;
                deferredWheels.push_back(dw);
            }
            break;
        }
        case Section::WHEELS2:
        case Section::FLEXBODYWHEELS:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 14)
            {
                DeferredWheel dw;
                dw.type = (section == Section::WHEELS2) ? 1 : 4;
                dw.rim_radius = ParseFloat(args[1], 0.25f);
                dw.radius = ParseFloat(args[0], 0.45f);
                dw.width = ParseFloat(args[2], 0.3f);
                dw.num_rays = static_cast<unsigned int>(std::max(4, ParseInt(args[3], 12)));
                dw.n1 = args[4];
                dw.n2 = args[5];
                dw.snode = args[6];
                dw.braking = ParseInt(args[7], 1);
                dw.propulsion = ParseInt(args[8], 0);
                dw.arm = args[9];
                dw.mass = ParseFloat(args[10], 100.0f);
                dw.tyre_spring = ParseFloat(args[11], 400000.0f);
                dw.tyre_damp = ParseFloat(args[12], 3000.0f);
                dw.rim_spring = (args.size() >= 15) ? ParseFloat(args[13], 800000.0f) : beamDef.spring;
                dw.rim_damp = (args.size() >= 16) ? ParseFloat(args[14], 4000.0f) : beamDef.damp;
                dw.bd = beamDef;
                dw.nd = nodeDef;
                deferredWheels.push_back(dw);
            }
            break;
        }
        case Section::MESHWHEELS:
        case Section::MESHWHEELS2:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 13)
            {
                DeferredWheel dw;
                dw.type = (section == Section::MESHWHEELS) ? 2 : 3;
                dw.radius = ParseFloat(args[0], 0.45f);
                dw.rim_radius = ParseFloat(args[1], 0.25f);
                dw.width = ParseFloat(args[2], 0.25f);
                dw.num_rays = static_cast<unsigned int>(std::max(4, ParseInt(args[3], 12)));
                dw.n1 = args[4];
                dw.n2 = args[5];
                dw.snode = args[6];
                dw.braking = ParseInt(args[7], 1);
                dw.propulsion = ParseInt(args[8], 0);
                dw.arm = args[9];
                dw.mass = ParseFloat(args[10], 100.0f);
                dw.tyre_spring = ParseFloat(args[11], 400000.0f);
                dw.tyre_damp = ParseFloat(args[12], 3000.0f);
                dw.rim_spring = (section == Section::MESHWHEELS2) ? beamDef.GetScaledSpring() : dw.tyre_spring;
                dw.rim_damp = (section == Section::MESHWHEELS2) ? beamDef.GetScaledDamp() : dw.tyre_damp;
                if (args.size() >= 14)
                {
                    std::string sideStr = args[13];
                    StringUtil::toLowerCase(sideStr);
                    dw.rim_reverse = (!sideStr.empty() && sideStr[0] != 'r');
                }
                if (args.size() >= 15)
                {
                    auto mtoks = SplitArgs(args[14]);
                    if (mtoks.size() >= 1) dw.rim_mesh = mtoks[0];
                    if (mtoks.size() >= 2) dw.band_material = mtoks[1];
                }
                if (args.size() >= 16 && dw.band_material.empty())
                    dw.band_material = args[15];
                dw.bd = beamDef;
                dw.nd = nodeDef;
                deferredWheels.push_back(dw);
            }
            break;
        }
        case Section::AXLES:
        {
            std::vector<std::string> nums;
            std::string opts;
            for (const char* tag : {"w1(", "w2("})
            {
                auto pos = line.find(tag);
                if (pos != std::string::npos)
                {
                    auto lp = line.find('(', pos);
                    auto rp = line.find(')', lp);
                    if (lp != std::string::npos && rp != std::string::npos && rp > lp)
                    {
                        auto sub = SplitArgs(line.substr(lp + 1, rp - lp - 1));
                        for (auto& s : sub) nums.push_back(s);
                    }
                }
            }
            auto dpos = line.find("d(");
            if (dpos != std::string::npos)
            {
                auto lp = line.find('(', dpos);
                auto rp = line.find(')', lp);
                if (lp != std::string::npos && rp != std::string::npos && rp > lp)
                    opts = line.substr(lp + 1, rp - lp - 1);
            }
            if (nums.size() == 4)
            {
                deferredAxles.push_back({nums[0], nums[1], nums[2], nums[3]});
                deferredAxleOpts.push_back(opts);
            }
            break;
        }
        case Section::CAMERAS:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 3 && ar_num_cameras < MAX_CAMERAS)
            {
                ar_camera_node_pos[ar_num_cameras] = resolveNode(args[0]);
                ar_camera_node_dir[ar_num_cameras] = resolveNode(args[1]);
                ar_camera_node_roll[ar_num_cameras] = resolveNode(args[2]);
                ar_num_cameras++;
            }
            break;
        }
        case Section::CINECAM:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 11)
            {
                Vector3 pos(ParseFloat(args[0]), ParseFloat(args[1]), ParseFloat(args[2]));
                NodeNum_t cnode = addNode(-1, "", pos, "c", -1.0f);
                ar_nodes_storage[cnode].nd_cinecam_node = true;
                ar_nodes_storage[cnode].nd_no_ground_contact = true;
                ar_cinecam_nodes.push_back(cnode);
                float cspring = (args.size() >= 12) ? ParseFloat(args[11], 8000.f) : 8000.f;
                float cdamp = (args.size() >= 13) ? ParseFloat(args[12], 800.f) : 800.f;
                for (int k = 0; k < 8; k++)
                {
                    NodeNum_t target = resolveNode(args[3 + k]);
                    if (target != NODENUM_INVALID)
                    {
                        int bi = addBeam(cnode, target, beamDef, DEFAULT_DETACHER_GROUP);
                        ar_beams_storage[bi].k = cspring;
                        ar_beams_storage[bi].d = cdamp;
                        ar_beams_invisible[bi] = true;
                    }
                }
            }
            break;
        }
        case Section::CONTACTERS:
        {
            NodeNum_t nid = resolveNode(line);
            if (nid != NODENUM_INVALID)
                ar_nodes_storage[nid].nd_contacter = true;
            break;
        }
        case Section::FIXES:
        {
            NodeNum_t nid = resolveNode(line);
            if (nid != NODENUM_INVALID)
                fixedNodes.push_back(nid);
            break;
        }
        case Section::SUBMESH_TEXCOORDS:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 3)
            {
                NodeNum_t nid = resolveNode(args[0]);
                if (nid != NODENUM_INVALID)
                {
                    currentSubmeshTexcoords[nid] = {ParseFloat(args[1]), ParseFloat(args[2])};
                }
            }
            break;
        }
        case Section::SUBMESH_CAB:
        {
            auto args = SplitCommaOrSpaceKeepEmpty(line);
            if (args.size() >= 3)
            {
                NodeNum_t n0 = resolveNode(args[0]);
                NodeNum_t n1 = resolveNode(args[1]);
                NodeNum_t n2 = resolveNode(args[2]);
                if (n0 != NODENUM_INVALID && n1 != NODENUM_INVALID && n2 != NODENUM_INVALID)
                {
                    SubmeshCabTri tri;
                    tri.nodes[0] = n0; tri.nodes[1] = n1; tri.nodes[2] = n2;
                    auto t0 = currentSubmeshTexcoords.find(n0);
                    auto t1 = currentSubmeshTexcoords.find(n1);
                    auto t2 = currentSubmeshTexcoords.find(n2);
                    if (t0 != currentSubmeshTexcoords.end()) { tri.u[0] = t0->second.first; tri.v[0] = t0->second.second; }
                    if (t1 != currentSubmeshTexcoords.end()) { tri.u[1] = t1->second.first; tri.v[1] = t1->second.second; }
                    if (t2 != currentSubmeshTexcoords.end()) { tri.u[2] = t2->second.first; tri.v[2] = t2->second.second; }
                    tri.backmesh = currentSubmeshBackmesh;

                    std::string opts = (args.size() >= 4) ? args[3] : "";
                    tri.contact = (opts.find('c') != std::string::npos ||
                                   opts.find('p') != std::string::npos ||
                                   opts.find('u') != std::string::npos ||
                                   opts.find('D') != std::string::npos ||
                                   opts.find('F') != std::string::npos ||
                                   opts.find('S') != std::string::npos);

                    if (ar_num_cabs < MAX_CABS)
                    {
                        ar_cabs[ar_num_cabs * 3 + 0] = n0;
                        ar_cabs[ar_num_cabs * 3 + 1] = n1;
                        ar_cabs[ar_num_cabs * 3 + 2] = n2;
                        if (tri.contact && ar_num_collcabs < MAX_CABS)
                        {
                            ar_collcabs[ar_num_collcabs++] = ar_num_cabs;
                            ar_nodes_storage[n0].nd_cab_node = true;
                            ar_nodes_storage[n1].nd_cab_node = true;
                            ar_nodes_storage[n2].nd_cab_node = true;
                        }
                        ar_num_cabs++;
                    }
                    ar_submesh_tris.push_back(tri);
                }
            }
            break;
        }
        default:
            break;
        }
    }

    if (ar_num_nodes == 0) return false;

    // Build deferred wheels now that all chassis nodes exist
    for (size_t wi = 0; wi < deferredWheels.size() && ar_num_wheels < MAX_WHEELS; ++wi)
    {
        const auto& dw = deferredWheels[wi];
        NodeNum_t a1 = resolveNode(dw.n1);
        NodeNum_t a2 = resolveNode(dw.n2);
        if (a1 == NODENUM_INVALID || a2 == NODENUM_INVALID || a1 == a2) continue;

        // Enforce "second node must have larger Z coordinate than first" (on spawn offsets before rotation)
        if (ar_nodes_spawn_offsets[a1].z > ar_nodes_spawn_offsets[a2].z)
            std::swap(a1, a2);

        NodeNum_t armIdx = resolveNode(dw.arm);
        node_t* armNode = (armIdx != NODENUM_INVALID) ? &ar_nodes_storage[armIdx] : &ar_nodes_storage[a1];

        node_t* rigNode = nullptr;
        if (!dw.snode.empty() && dw.snode != "9999")
        {
            NodeNum_t rIdx = resolveNode(dw.snode);
            if (rIdx != NODENUM_INVALID) rigNode = &ar_nodes_storage[rIdx];
        }

        BuildWheelNodesAndBeams(
            ar_num_wheels,
            dw.num_rays,
            &ar_nodes_storage[a1],
            &ar_nodes_storage[a2],
            armNode,
            rigNode,
            dw.radius,
            dw.rim_radius,
            dw.mass,
            dw.tyre_spring,
            dw.tyre_damp,
            dw.rim_spring,
            dw.rim_damp,
            static_cast<WheelPropulsion>(Math::Clamp(dw.propulsion, 0, 2)),
            static_cast<WheelBraking>(Math::Clamp(dw.braking, 0, 4)),
            dw.nd.friction,
            dw.nd.volume,
            dw.nd.surface,
            1.0f,
            1.0f,
            dw.bd.GetScaledDeform(),
            dw.bd.GetScaledBreak(),
            dw.bd.plastic_coef,
            dw.rim_reverse,
            dw.rim_mesh,
            dw.band_material);

        ar_num_wheels++;
    }

    // Apply fixes
    for (NodeNum_t nid : fixedNodes)
    {
        if (nid >= 0 && nid < ar_num_nodes)
            ar_nodes_storage[nid].nd_immovable = true;
    }

    // Engine initialization
    if (hasEngine)
    {
        ar_engine = std::make_unique<Engine>(engMinRpm, engMaxRpm, engTorque, engRev, engNeut, engGears, engDiff, this);
        if (!torqueModelsText.empty())
            ar_engine->getTorqueCurve()->loadTorqueModelsFromText(torqueModelsText);
        if (!namedTorqueModel.empty())
            ar_engine->getTorqueCurve()->setTorqueModel(namedTorqueModel);
        if (!customTorqueCurvePts.empty())
        {
            ar_engine->getTorqueCurve()->CreateNewCurve(TorqueCurve::customModel);
            for (const auto& pt : customTorqueCurvePts)
                ar_engine->getTorqueCurve()->processLine({StringConverter::toString(pt.first), StringConverter::toString(pt.second)}, TorqueCurve::customModel);
            ar_engine->getTorqueCurve()->setTorqueModel(TorqueCurve::customModel);
        }
        if (hasEngOption)
            ar_engine->SetEngineOptions(eoInertia, eoType, eoClutch, eoCtime, eoStime, eoPstime, eoIrpm, eoSrpm, eoMaxMix, eoMinMix, eoBrake);
        ar_engine->startEngine();
    }

    // Recalculate node masses exactly like Actor::recalculateNodeMasses()
    RecalculateNodeMasses();

    // Update wheel mass sums
    for (int i = 0; i < ar_num_wheels; i++)
    {
        ar_wheels[i].wh_mass = 0.0f;
        for (int j = 0; j < ar_wheels[i].wh_num_nodes; j++)
            ar_wheels[i].wh_mass += ar_wheels[i].wh_nodes[j]->mass;
    }

    // Axles & Differentials
    for (size_t ai = 0; ai < deferredAxles.size(); ++ai)
    {
        NodeNum_t w1n1 = resolveNode(deferredAxles[ai][0]);
        NodeNum_t w1n2 = resolveNode(deferredAxles[ai][1]);
        NodeNum_t w2n1 = resolveNode(deferredAxles[ai][2]);
        NodeNum_t w2n2 = resolveNode(deferredAxles[ai][3]);
        int w1 = -1, w2 = -1;
        for (int wi = 0; wi < ar_num_wheels; ++wi)
        {
            int ax0 = ar_wheels[wi].wh_axis_node_0->pos;
            int ax1 = ar_wheels[wi].wh_axis_node_1->pos;
            if ((ax0 == w1n1 && ax1 == w1n2) || (ax0 == w1n2 && ax1 == w1n1)) w1 = wi;
            if ((ax0 == w2n1 && ax1 == w2n2) || (ax0 == w2n2 && ax1 == w2n1)) w2 = wi;
        }
        if (w1 >= 0 && w2 >= 0)
        {
            auto* diff = new Differential();
            diff->di_idx_1 = w1;
            diff->di_idx_2 = w2;
            const std::string& opts = deferredAxleOpts[ai];
            if (opts.empty())
            {
                diff->AddDifferentialType(OPEN_DIFF);
                diff->AddDifferentialType(LOCKED_DIFF);
            }
            else
            {
                for (char c : opts)
                {
                    if (c == 'l') diff->AddDifferentialType(LOCKED_DIFF);
                    else if (c == 'o') diff->AddDifferentialType(OPEN_DIFF);
                    else if (c == 's') diff->AddDifferentialType(SPLIT_DIFF);
                    else if (c == 'v') diff->AddDifferentialType(VISCOUS_DIFF);
                }
            }
            m_wheel_diffs[m_num_wheel_diffs++] = diff;
        }
    }

    m_has_axles_section = (m_num_wheel_diffs > 0);
    if (m_num_wheel_diffs == 0)
    {
        for (int i = 1; i < m_num_proped_wheels; i++)
        {
            if (i % 2)
            {
                auto* diff = new Differential();
                diff->di_idx_1 = m_proped_wheel_pairs[i - 1];
                diff->di_idx_2 = m_proped_wheel_pairs[i];
                diff->AddDifferentialType(VISCOUS_DIFF);
                m_wheel_diffs[m_num_wheel_diffs++] = diff;
            }
        }
    }
    if (m_num_axle_diffs == 0)
    {
        for (int i = 1; i < m_num_wheel_diffs; i++)
        {
            auto* diff = new Differential();
            diff->di_idx_1 = i - 1;
            diff->di_idx_2 = i;
            diff->AddDifferentialType(m_has_axles_section ? LOCKED_DIFF : VISCOUS_DIFF);
            m_axle_diffs[m_num_axle_diffs++] = diff;
        }
    }

    // Camera nodes
    ar_main_camera_node_pos = (ar_camera_node_pos[0] != NODENUM_INVALID) ? ar_camera_node_pos[0] : 0;
    ar_main_camera_node_dir = (ar_camera_node_dir[0] != NODENUM_INVALID) ? ar_camera_node_dir[0] : 0;
    ar_main_camera_node_roll = (ar_camera_node_roll[0] != NODENUM_INVALID) ? ar_camera_node_roll[0] : 0;
    if (ar_main_camera_node_dir == 0 || ar_main_camera_node_dir == NODENUM_INVALID)
    {
        Vector3 ref = ar_nodes[ar_main_camera_node_pos].RelPosition;
        float maxDist = 0.0f;
        NodeNum_t furthest = 0;
        for (int i = 0; i < ar_num_nodes; i++)
        {
            float d = ar_nodes[i].RelPosition.squaredDistance(ref);
            if (d > maxDist) { maxDist = d; furthest = static_cast<NodeNum_t>(i); }
        }
        ar_main_camera_node_dir = furthest;
        Vector3 dir = ar_nodes[furthest].RelPosition - ref;
        float offset = std::atan2(dir.dotProduct(Vector3::UNIT_Z), dir.dotProduct(Vector3::UNIT_X));
        ar_main_camera_dir_corr = Quaternion(Radian(offset), Vector3::UNIT_Y);
    }

    // Count contacters and build connectivity graph
    ar_num_contacters = 0;
    ar_num_contactable_nodes = 0;
    for (int i = 0; i < ar_num_nodes; i++)
    {
        if (ar_nodes[i].nd_contacter) ar_num_contacters++;
        if (ar_nodes[i].nd_contacter || ar_nodes[i].nd_contactable) ar_num_contactable_nodes++;
    }
    CalcNodeConnectivityGraph();

    if (ar_num_collcabs > 0 && ar_num_contacters > 0)
    {
        m_intra_point_col_detector = std::make_unique<PointColDetector>(this);
    }

    // Snapshot pristine state for SoftReset()
    ar_initial_node_positions.resize(ar_num_nodes);
    ar_initial_node_masses.resize(ar_num_nodes);
    for (int i = 0; i < ar_num_nodes; i++)
    {
        ar_initial_node_positions[i] = ar_nodes[i].AbsPosition - spawnPos;
        ar_initial_node_masses[i] = ar_nodes[i].mass;
    }
    ar_initial_beam_lengths.resize(ar_num_beams);
    ar_initial_beam_strengths.resize(ar_num_beams);
    ar_initial_beam_maxposstress.resize(ar_num_beams);
    ar_initial_beam_maxnegstress.resize(ar_num_beams);
    ar_initial_beam_minmaxstress.resize(ar_num_beams);
    for (int i = 0; i < ar_num_beams; i++)
    {
        ar_initial_beam_lengths[i] = ar_beams[i].refL;
        ar_initial_beam_strengths[i] = ar_beams[i].strength;
        ar_initial_beam_maxposstress[i] = ar_beams[i].maxposstress;
        ar_initial_beam_maxnegstress[i] = ar_beams[i].maxnegstress;
        ar_initial_beam_minmaxstress[i] = ar_beams[i].minmaxposnegstress;
    }

    CalculateAveragePosition();
    UpdateBoundingBoxes();
    return true;
}

void Actor::BuildWheelNodesAndBeams(
    int wheel_id,
    unsigned int num_rays,
    node_t* axis_node_1,
    node_t* axis_node_2,
    node_t* arm_node,
    node_t* rigidity_node,
    float radius,
    float rim_radius,
    float wheel_mass,
    float tyre_spring,
    float tyre_damping,
    float rim_spring,
    float rim_damping,
    WheelPropulsion propulsion,
    WheelBraking braking,
    float node_friction,
    float node_volume,
    float node_surface,
    float spring_scale,
    float damp_scale,
    float deform_thresh,
    float break_thresh,
    float plastic_coef,
    bool rim_reverse,
    const std::string& rim_mesh,
    const std::string& band_material)
{
    wheel_t& wheel = ar_wheels[wheel_id];
    Vector3 axis_vector = axis_node_2->RelPosition - axis_node_1->RelPosition;
    float axis_length = axis_vector.length();
    axis_vector.normalise();

    wheel.wh_braking = braking;
    wheel.wh_propulsed = propulsion;
    wheel.wh_num_nodes = static_cast<int>(2 * num_rays);
    wheel.wh_axis_node_0 = axis_node_1;
    wheel.wh_axis_node_1 = axis_node_2;
    wheel.wh_radius = radius;
    wheel.wh_rim_radius = rim_radius;
    wheel.wh_width = axis_length;
    wheel.wh_arm_node = arm_node;
    wheel.wh_rim_reverse = rim_reverse;
    wheel.wh_rim_mesh = rim_mesh;
    wheel.wh_band_material = band_material;

    float len1 = (axis_node_1->RelPosition - wheel.wh_arm_node->RelPosition).length();
    float len2 = (axis_node_2->RelPosition - wheel.wh_arm_node->RelPosition).length();
    wheel.wh_near_attach_node = (len1 < len2) ? axis_node_1 : axis_node_2;

    if (propulsion != WheelPropulsion::NONE)
    {
        m_proped_wheel_pairs[m_num_proped_wheels++] = wheel_id;
    }

    NodeNum_t base_node_index = static_cast<NodeNum_t>(ar_nodes_storage.size());
    wheel.wh_base_node_idx = base_node_index;
    Vector3 ray_vector = axis_vector.perpendicular() * radius;
    Quaternion ray_rotator(Degree(-360.0f / static_cast<float>(num_rays * 2)), axis_vector);

    // Note: axis_node_1 / axis_node_2 / arm_node / rigidity_node pointers remain valid because ar_nodes_storage is reserved
    int a1_pos = axis_node_1->pos;
    int a2_pos = axis_node_2->pos;
    int rig_pos = rigidity_node ? rigidity_node->pos : -1;

    for (unsigned int i = 0; i < num_rays; i++)
    {
        Vector3 p_out = ar_nodes_storage[a1_pos].RelPosition + ray_vector;
        ray_vector = ray_rotator * ray_vector;

        NodeNum_t out_idx = static_cast<NodeNum_t>(ar_nodes_storage.size());
        ar_nodes_storage.emplace_back();
        node_t& outer = ar_nodes_storage.back();
        outer.pos = out_idx;
        outer.RelPosition = p_out;
        outer.AbsPosition = ar_origin + p_out;
        outer.mass = wheel_mass / (2.0f * static_cast<float>(num_rays));
        outer.friction_coef = node_friction;
        outer.volume_coef = node_volume;
        outer.surface_coef = node_surface;
        outer.buoyancy = ar_dry_mass / 15.0f;
        outer.nd_contacter = true;
        outer.nd_tyre_node = true;
        ar_nodes_id.push_back(-1);
        ar_nodes_name.push_back("");
        ar_nodes_spawn_offsets.push_back(p_out);
        ar_nodes_override_loadweights.push_back(-1.0f);
        ar_minimass.push_back(DEFAULT_MINIMASS);

        Vector3 p_in = ar_nodes_storage[a2_pos].RelPosition + ray_vector;
        ray_vector = ray_rotator * ray_vector;

        NodeNum_t in_idx = static_cast<NodeNum_t>(ar_nodes_storage.size());
        ar_nodes_storage.emplace_back();
        node_t& inner = ar_nodes_storage.back();
        inner.pos = in_idx;
        inner.RelPosition = p_in;
        inner.AbsPosition = ar_origin + p_in;
        inner.mass = wheel_mass / (2.0f * static_cast<float>(num_rays));
        inner.friction_coef = node_friction;
        inner.volume_coef = node_volume;
        inner.surface_coef = node_surface;
        inner.buoyancy = ar_dry_mass / 15.0f;
        inner.nd_contacter = true;
        inner.nd_tyre_node = true;
        ar_nodes_id.push_back(-1);
        ar_nodes_name.push_back("");
        ar_nodes_spawn_offsets.push_back(p_in);
        ar_nodes_override_loadweights.push_back(-1.0f);
        ar_minimass.push_back(DEFAULT_MINIMASS);

        wheel.wh_nodes[i * 2] = &ar_nodes_storage[out_idx];
        wheel.wh_nodes[i * 2 + 1] = &ar_nodes_storage[in_idx];
    }

    ar_num_nodes = static_cast<int>(ar_nodes_storage.size());
    ar_nodes = ar_nodes_storage.data();

    // Update axis/arm/rigidity pointers in case
    wheel.wh_axis_node_0 = &ar_nodes_storage[a1_pos];
    wheel.wh_axis_node_1 = &ar_nodes_storage[a2_pos];

    bool rigidity_beam_side_1 = false;
    if (rig_pos >= 0)
    {
        float d1 = ar_nodes_storage[rig_pos].RelPosition.distance(ar_nodes_storage[a1_pos].RelPosition);
        float d2 = ar_nodes_storage[rig_pos].RelPosition.distance(ar_nodes_storage[a2_pos].RelPosition);
        rigidity_beam_side_1 = (d1 < d2);
    }

    auto addWBeam = [&](int idx1, int idx2, float spring, float damp, float max_contraction, float max_extension, BeamType btype)
    {
        ar_beams_storage.emplace_back();
        beam_t& b = ar_beams_storage.back();
        b.p1 = &ar_nodes_storage[idx1];
        b.p2 = &ar_nodes_storage[idx2];
        b.bm_type = btype;
        b.k = spring * spring_scale;
        b.d = damp * damp_scale;
        b.strength = break_thresh;
        b.minmaxposnegstress = deform_thresh;
        b.maxposstress = deform_thresh;
        b.maxnegstress = -deform_thresh;
        b.plastic_coef = plastic_coef;
        if (max_contraction > 0.f)
        {
            b.shortbound = max_contraction;
            b.longbound = max_extension;
            b.bounded = SHOCK1;
        }
        float len = (b.p1->RelPosition - b.p2->RelPosition).length();
        b.L = std::max(0.001f, len);
        b.refL = b.L;
        ar_beams_invisible.push_back(true);
        ar_beams_user_defined.push_back(false);
        ar_num_beams = static_cast<int>(ar_beams_storage.size());
        ar_beams = ar_beams_storage.data();
    };

    for (unsigned int i = 0; i < num_rays; i++)
    {
        int out_idx = base_node_index + static_cast<int>(i * 2);
        int in_idx = out_idx + 1;

        addWBeam(a1_pos, out_idx, tyre_spring, tyre_damping, 0.66f, 0.0f, BEAM_INVISIBLE);
        addWBeam(a2_pos, in_idx, tyre_spring, tyre_damping, 0.66f, 0.0f, BEAM_INVISIBLE);
        addWBeam(a2_pos, out_idx, tyre_spring, tyre_damping, -1.0f, -1.0f, BEAM_INVISIBLE);
        addWBeam(a1_pos, in_idx, tyre_spring, tyre_damping, -1.0f, -1.0f, BEAM_INVISIBLE);

        int next_out_idx = base_node_index + static_cast<int>(((i + 1) % num_rays) * 2);
        int next_in_idx = next_out_idx + 1;

        addWBeam(out_idx, in_idx, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_INVISIBLE);
        addWBeam(out_idx, next_out_idx, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_INVISIBLE);
        addWBeam(in_idx, next_in_idx, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_INVISIBLE);
        addWBeam(in_idx, next_out_idx, rim_spring, rim_damping, -1.0f, -1.0f, BEAM_INVISIBLE);

        if (rig_pos >= 0)
        {
            int target = rigidity_beam_side_1 ? out_idx : in_idx;
            addWBeam(rig_pos, target, tyre_spring, tyre_damping, -1.0f, -1.0f, BEAM_VIRTUAL);
        }
    }
}

void Actor::RecalculateNodeMasses()
{
    ar_masscount = 0;
    for (int i = 0; i < ar_num_nodes; i++)
    {
        if (!ar_nodes[i].nd_tyre_node && ar_nodes[i].nd_loaded_mass && !ar_nodes[i].nd_override_mass)
            ar_masscount++;
    }

    for (int i = 0; i < ar_num_nodes; i++)
    {
        if (!ar_nodes[i].nd_tyre_node)
        {
            if (!ar_nodes[i].nd_loaded_mass)
                ar_nodes[i].mass = 0.0f;
            else if (!ar_nodes[i].nd_override_mass && ar_masscount > 0)
                ar_nodes[i].mass = ar_load_mass / static_cast<float>(ar_masscount);
            else if (ar_nodes[i].nd_override_mass)
                ar_nodes[i].mass = ar_nodes_override_loadweights[i];
        }
    }

    Real len = 0.0f;
    for (int i = 0; i < ar_num_beams; i++)
    {
        if (ar_beams[i].bm_type != BEAM_VIRTUAL)
        {
            Real half_newlen = ar_beams[i].refL / 2.0f;
            if (!ar_beams[i].p1->nd_tyre_node) len += half_newlen;
            if (!ar_beams[i].p2->nd_tyre_node) len += half_newlen;
        }
    }

    if (len > 1e-6f)
    {
        for (int i = 0; i < ar_num_beams; i++)
        {
            if (ar_beams[i].bm_type != BEAM_VIRTUAL)
            {
                Real half_mass = ar_beams[i].refL * ar_dry_mass / len / 2.0f;
                if (!ar_beams[i].p1->nd_tyre_node) ar_beams[i].p1->mass += half_mass;
                if (!ar_beams[i].p2->nd_tyre_node) ar_beams[i].p2->mass += half_mass;
            }
        }
    }

    for (NodeNum_t cn : ar_cinecam_nodes)
        ar_nodes[cn].mass = 20.0f;

    for (int i = 0; i < ar_num_nodes; i++)
    {
        if (!ar_nodes[i].nd_tyre_node &&
            !(ar_minimass_skip_loaded_nodes && ar_nodes[i].nd_loaded_mass) &&
            ar_nodes[i].mass < ar_minimass[i])
        {
            ar_nodes[i].mass = ar_minimass[i];
        }
    }

    ar_total_mass = 0.0f;
    for (int i = 0; i < ar_num_nodes; i++)
        ar_total_mass += ar_nodes[i].mass;
}

void Actor::CalcNodeConnectivityGraph()
{
    ar_node_to_node_connections.assign(ar_num_nodes, {});
    ar_node_to_beam_connections.assign(ar_num_nodes, {});
    for (int i = 0; i < ar_num_beams; i++)
    {
        if (ar_beams[i].p1 && ar_beams[i].p2 && ar_beams[i].p1->pos >= 0 && ar_beams[i].p2->pos >= 0)
        {
            ar_node_to_node_connections[ar_beams[i].p1->pos].push_back(ar_beams[i].p2->pos);
            ar_node_to_beam_connections[ar_beams[i].p1->pos].push_back(i);
            ar_node_to_node_connections[ar_beams[i].p2->pos].push_back(ar_beams[i].p1->pos);
            ar_node_to_beam_connections[ar_beams[i].p2->pos].push_back(i);
        }
    }
}

int Actor::GetNumActiveConnectedBeams(int nodeid) const
{
    int totallivebeams = 0;
    for (int bi : ar_node_to_beam_connections[nodeid])
    {
        if (!ar_beams[bi].bm_disabled && !ar_beams[bi].bounded)
            totallivebeams++;
    }
    return totallivebeams;
}

void Actor::StepPhysics(Collisions* collisions, float gravity, bool doUpdate, int num_steps)
{
    if (ar_physics_paused || ar_ongoing_reset || ar_state != ActorState::LOCAL_SIMULATED)
        return;

    this->CalcNodes(collisions, gravity);
    this->UpdateBoundingBoxes();
    this->CalcDifferentials();
    this->CalcWheels(doUpdate, num_steps);
    this->CalcShocks(doUpdate, num_steps);
    this->CalcHydros();
    this->CalcCommands(doUpdate);
    this->CalcTruckEngine(doUpdate);
    this->CalcBeams(doUpdate);
    this->CalcCabCollisions();

    if (doUpdate)
    {
        Vector3 camDir = GetCameraDir();
        Vector3 camRoll = GetCameraRoll();
        Vector3 camUp = camDir.crossProduct(camRoll);
        if (num_steps > 0)
        {
            Vector3 avgG = m_camera_gforces_accu / static_cast<float>(num_steps);
            m_camera_local_gforces_cur = Vector3(avgG.dotProduct(camDir), avgG.dotProduct(camRoll), avgG.dotProduct(camUp) + gravity);
        }
        m_camera_gforces_accu = Vector3::ZERO;
        CalculateAveragePosition();
        UpdatePhysicsOrigin();
    }
}

void Actor::CalcNodes(Collisions* collisions, float gravity)
{
    for (NodeNum_t i = 0; i < ar_num_nodes; i++)
    {
        if (!ar_nodes[i].nd_no_ground_contact && collisions)
        {
            Vector3 oripos = ar_nodes[i].AbsPosition;
            bool gContact = collisions->groundCollision(&ar_nodes[i], PHYSICS_DT);
            bool mContact = collisions->nodeCollision(&ar_nodes[i], PHYSICS_DT);
            ar_nodes[i].nd_has_ground_contact = (gContact || mContact);
            if (mContact && ar_nodes[i].Velocity.squaredLength() > 16.0f)
                ar_nodes[i].nd_damaged = true;
            if (ar_nodes[i].nd_has_ground_contact || ar_nodes[i].nd_has_mesh_contact)
                ar_nodes[i].RelPosition += ar_nodes[i].AbsPosition - oripos;
        }

        if (i == ar_main_camera_node_pos)
            m_camera_gforces_accu += ar_nodes[i].Forces / std::max(1.0f, ar_nodes[i].mass);

        if (!ar_nodes[i].nd_immovable)
        {
            ar_nodes[i].Velocity += ar_nodes[i].Forces / std::max(1.0f, ar_nodes[i].mass) * PHYSICS_DT;
            ar_nodes[i].RelPosition += ar_nodes[i].Velocity * PHYSICS_DT;
            ar_nodes[i].AbsPosition = ar_origin + ar_nodes[i].RelPosition;
        }

        ar_nodes[i].Forces = Vector3(0.0f, ar_nodes[i].mass * gravity, 0.0f);

        Real approx_speed = approx_sqrt(ar_nodes[i].Velocity.squaredLength());
        if (approx_speed > 6860.0f && !ar_ongoing_reset)
        {
            SoftReset();
            return;
        }

        if (!ar_disable_aerodyn_turbulent_drag)
        {
            Real defdragxspeed = DEFAULT_DRAG * approx_speed;
            Vector3 drag = -defdragxspeed * ar_nodes[i].Velocity;
            Real maxtur = defdragxspeed * approx_speed * 0.005f;
            drag += maxtur * Vector3(frand_11(), frand_11(), frand_11());
            ar_nodes[i].Forces += drag;
        }
    }
}

void Actor::CalcDifferentials()
{
    if (ar_engine && m_num_proped_wheels > 0)
    {
        float torque = ar_engine->getTorque() / static_cast<float>(m_num_proped_wheels);
        if (m_has_axles_section) torque *= 2.0f;
        for (int i = 0; i < ar_num_wheels; i++)
        {
            if (ar_wheels[i].wh_propulsed != WheelPropulsion::NONE && !ar_wheels[i].wh_is_detached)
                ar_wheels[i].wh_torque += torque;
        }
    }

    for (int i = 0; i < m_num_wheel_diffs; i++)
    {
        wheel_t* axle_wheels[2] = {&ar_wheels[m_wheel_diffs[i]->di_idx_1], &ar_wheels[m_wheel_diffs[i]->di_idx_2]};
        if (axle_wheels[0]->wh_is_detached) axle_wheels[0]->wh_speed = axle_wheels[1]->wh_speed;
        if (axle_wheels[1]->wh_is_detached) axle_wheels[1]->wh_speed = axle_wheels[0]->wh_speed;
    }

    for (int i = 0; i < m_num_axle_diffs; i++)
    {
        int a_1 = m_axle_diffs[i]->di_idx_1;
        int a_2 = m_axle_diffs[i]->di_idx_2;
        DifferentialData diff_data = {
            {(ar_wheels[m_wheel_diffs[a_1]->di_idx_1].wh_speed + ar_wheels[m_wheel_diffs[a_1]->di_idx_2].wh_speed) * 0.5f,
             (ar_wheels[m_wheel_diffs[a_2]->di_idx_1].wh_speed + ar_wheels[m_wheel_diffs[a_2]->di_idx_2].wh_speed) * 0.5f},
            m_axle_diffs[i]->di_delta_rotation,
            {0.0f, 0.0f},
            ar_wheels[m_wheel_diffs[a_1]->di_idx_1].wh_torque + ar_wheels[m_wheel_diffs[a_1]->di_idx_2].wh_torque +
            ar_wheels[m_wheel_diffs[a_2]->di_idx_1].wh_torque + ar_wheels[m_wheel_diffs[a_2]->di_idx_2].wh_torque,
            PHYSICS_DT
        };
        m_axle_diffs[i]->CalcAxleTorque(diff_data);
        m_axle_diffs[i]->di_delta_rotation = diff_data.delta_rotation;
        ar_wheels[m_wheel_diffs[a_1]->di_idx_1].wh_torque = diff_data.out_torque[0] * 0.5f;
        ar_wheels[m_wheel_diffs[a_1]->di_idx_2].wh_torque = diff_data.out_torque[0] * 0.5f;
        ar_wheels[m_wheel_diffs[a_2]->di_idx_1].wh_torque = diff_data.out_torque[1] * 0.5f;
        ar_wheels[m_wheel_diffs[a_2]->di_idx_2].wh_torque = diff_data.out_torque[1] * 0.5f;
    }

    for (int i = 0; i < m_num_wheel_diffs; i++)
    {
        wheel_t* axle_wheels[2] = {&ar_wheels[m_wheel_diffs[i]->di_idx_1], &ar_wheels[m_wheel_diffs[i]->di_idx_2]};
        DifferentialData diff_data = {
            {axle_wheels[0]->wh_speed, axle_wheels[1]->wh_speed},
            m_wheel_diffs[i]->di_delta_rotation,
            {0.0f, 0.0f},
            axle_wheels[0]->wh_torque + axle_wheels[1]->wh_torque,
            PHYSICS_DT
        };
        m_wheel_diffs[i]->CalcAxleTorque(diff_data);
        m_wheel_diffs[i]->di_delta_rotation = diff_data.delta_rotation;
        ar_wheels[m_wheel_diffs[i]->di_idx_1].wh_torque = diff_data.out_torque[0];
        ar_wheels[m_wheel_diffs[i]->di_idx_2].wh_torque = diff_data.out_torque[1];
    }
}

void Actor::CalcWheels(bool doUpdate, int num_steps)
{
    tc_timer += PHYSICS_DT;
    alb_timer += PHYSICS_DT;
    if (alb_timer >= alb_pulse_time) { alb_timer = 0.0f; alb_pulse_state = !alb_pulse_state; }
    if (tc_timer >= tc_pulse_time) { tc_timer = 0.0f; tc_pulse_state = !tc_pulse_state; }

    m_antilockbrake = false;
    m_tractioncontrol = false;
    ar_wheel_spin = 0.0f;
    ar_wheel_speed = 0.0f;

    Vector3 dirVec = GetDirection();

    for (int i = 0; i < ar_num_wheels; i++)
    {
        if (doUpdate)
        {
            ar_wheels[i].debug_rpm = 0.0f;
            ar_wheels[i].debug_torque = 0.0f;
            ar_wheels[i].debug_vel = Vector3::ZERO;
            ar_wheels[i].debug_slip = Vector3::ZERO;
            ar_wheels[i].debug_force = Vector3::ZERO;
            ar_wheels[i].debug_scaled_cforce = Vector3::ZERO;
        }
        if (ar_wheels[i].wh_is_detached || ar_wheels[i].wh_num_nodes <= 0)
            continue;

        float relspeed = ar_nodes[0].Velocity.dotProduct(dirVec);
        float curspeed = std::fabs(relspeed);
        float wheel_slip = std::fabs(ar_wheels[i].wh_speed - relspeed) / std::max(1.0f, curspeed);

        if (tc_mode && std::fabs(ar_wheels[i].wh_torque) > 0.0f && std::fabs(ar_wheels[i].wh_speed) > curspeed && wheel_slip > tc_wheelslip_constant)
        {
            if (tc_pulse_state)
                ar_wheels[i].wh_tc_coef = std::pow(curspeed / std::max(0.01f, std::fabs(ar_wheels[i].wh_speed)), tc_ratio);
            float tc_coef = std::pow(ar_wheels[i].wh_tc_coef, std::min(std::abs(ar_wheels[i].wh_speed) / 5.0f, 1.0f));
            ar_wheels[i].wh_torque *= tc_coef;
            m_tractioncontrol = true;
        }
        else
        {
            ar_wheels[i].wh_tc_coef = 1.0f;
        }

        if (ar_wheels[i].wh_braking != WheelBraking::NONE)
        {
            float abrake = ar_brake_force * ar_brake;
            float hbrake = (ar_parking_brake && ar_wheels[i].wh_braking != WheelBraking::FOOT_ONLY) ? m_handbrake_force : 0.0f;
            float dbrake = 0.0f;
            if ((ar_wheels[i].wh_speed < 20.0f) &&
                (((ar_wheels[i].wh_braking == WheelBraking::FOOT_HAND_SKID_LEFT) && (ar_hydro_dir_state > 0.0f)) ||
                 ((ar_wheels[i].wh_braking == WheelBraking::FOOT_HAND_SKID_RIGHT) && (ar_hydro_dir_state < 0.0f))))
            {
                dbrake = ar_brake_force * std::abs(ar_hydro_dir_state);
            }

            if (abrake != 0.0f || dbrake != 0.0f || hbrake != 0.0f)
            {
                float adbrake = abrake + dbrake;
                if (alb_mode && curspeed > alb_minspeed && curspeed > std::fabs(ar_wheels[i].wh_speed) && adbrake > 0.0f && wheel_slip > 0.25f)
                {
                    if (alb_pulse_state)
                        ar_wheels[i].wh_alb_coef = std::pow(std::fabs(ar_wheels[i].wh_speed) / std::max(0.01f, curspeed), alb_ratio);
                    adbrake *= ar_wheels[i].wh_alb_coef;
                    m_antilockbrake = true;
                }

                float force = -ar_wheels[i].wh_avg_speed * ar_wheels[i].wh_radius * ar_wheels[i].wh_mass / PHYSICS_DT;
                force -= ar_wheels[i].wh_last_retorque;
                if (ar_wheels[i].wh_speed > 0.0f)
                    ar_wheels[i].wh_torque += Math::Clamp(force, -(adbrake + hbrake), 0.0f);
                else
                    ar_wheels[i].wh_torque += Math::Clamp(force, 0.0f, +(adbrake + hbrake));
            }
            else
            {
                ar_wheels[i].wh_alb_coef = 1.0f;
            }
        }

        if (num_steps > 0)
            ar_wheels[i].debug_torque += ar_wheels[i].wh_torque / static_cast<float>(num_steps);

        Vector3 axis = (ar_wheels[i].wh_axis_node_1->RelPosition - ar_wheels[i].wh_axis_node_0->RelPosition).normalisedCopy();
        float axis_precalc = ar_wheels[i].wh_torque / static_cast<Real>(ar_wheels[i].wh_num_nodes);
        float expected_wheel_speed = ar_wheels[i].wh_speed;
        ar_wheels[i].wh_speed = 0.0f;

        Real contact_counter = 0.0f;
        Vector3 slip = Vector3::ZERO;
        Vector3 force = Vector3::ZERO;

        for (int j = 0; j < ar_wheels[i].wh_num_nodes; j++)
        {
            node_t* outer_node = ar_wheels[i].wh_nodes[j];
            node_t* inner_node = (j % 2) ? ar_wheels[i].wh_axis_node_1 : ar_wheels[i].wh_axis_node_0;

            Vector3 radius = outer_node->RelPosition - inner_node->RelPosition;
            float rlen = radius.length();
            float inverted_rlen = (rlen > 1e-6f) ? (1.0f / rlen) : 1.0f;
            if (ar_wheels[i].wh_propulsed == WheelPropulsion::BACKWARD)
                radius = -radius;

            Vector3 dir = axis.crossProduct(radius) * inverted_rlen;
            outer_node->Forces += dir * axis_precalc * inverted_rlen;
            ar_wheels[i].wh_speed += (outer_node->Velocity - inner_node->Velocity).dotProduct(dir);

            if (outer_node->nd_has_ground_contact || outer_node->nd_has_mesh_contact)
            {
                contact_counter += 1.0f;
                float force_ratio = outer_node->nd_last_collision_force.length();
                slip += outer_node->nd_last_collision_slip * force_ratio;
                force += outer_node->nd_last_collision_force;
            }
        }

        if (contact_counter > 0.0f && !force.isZeroLength() && num_steps > 0)
        {
            slip /= force.length();
            slip /= contact_counter;
            force /= contact_counter;
            Vector3 normal = force.normalisedCopy();
            Vector3 v = ar_wheels[i].wh_axis_node_0->Velocity.midPoint(ar_wheels[i].wh_axis_node_1->Velocity);
            Vector3 vel = v - v.dotProduct(normal) * normal;
            ar_wheels[i].debug_vel += vel / static_cast<float>(num_steps);
            ar_wheels[i].debug_slip += slip / static_cast<float>(num_steps);
            ar_wheels[i].debug_force += force / static_cast<float>(num_steps);
        }

        ar_wheels[i].wh_speed /= static_cast<Real>(ar_wheels[i].wh_num_nodes);
        ar_wheels[i].wh_net_rp += (ar_wheels[i].wh_speed / std::max(0.05f, ar_wheels[i].wh_radius)) * PHYSICS_DT;
        ar_wheels[i].wh_avg_speed = ar_wheels[i].wh_avg_speed * 0.99f + ar_wheels[i].wh_speed * 0.1f;
        if (num_steps > 0)
            ar_wheels[i].debug_rpm += RAD_PER_SEC_TO_RPM * ar_wheels[i].wh_speed / std::max(0.05f, ar_wheels[i].wh_radius) / static_cast<float>(num_steps);

        if (ar_wheels[i].wh_propulsed == WheelPropulsion::FORWARD && m_num_proped_wheels > 0)
        {
            float speedacc = ar_wheels[i].wh_speed / static_cast<float>(m_num_proped_wheels);
            ar_wheel_speed += speedacc;
            ar_wheel_spin += speedacc / std::max(0.05f, ar_wheels[i].wh_radius);
        }

        expected_wheel_speed += ((ar_wheels[i].wh_last_torque / std::max(0.05f, ar_wheels[i].wh_radius)) / std::max(1.0f, ar_wheels[i].wh_mass)) * PHYSICS_DT;
        ar_wheels[i].wh_last_retorque = ar_wheels[i].wh_mass * (ar_wheels[i].wh_speed - expected_wheel_speed) / PHYSICS_DT;

        Vector3 rradius = ar_wheels[i].wh_arm_node->RelPosition - ar_wheels[i].wh_near_attach_node->RelPosition;
        Vector3 radius = Plane(axis, ar_wheels[i].wh_near_attach_node->RelPosition).projectVector(rradius);
        float offset = (rradius - radius).length();
        Real rlen = radius.normalise();
        if (rlen > 0.01f && offset * 2.0f < rlen && std::fabs(ar_wheels[i].wh_torque) > 0.01f)
        {
            Vector3 cforce = axis.crossProduct(radius);
            cforce *= (0.5f * ar_wheels[i].wh_torque / rlen) * (1.0f - ((offset * 2.0f) / rlen));
            ar_wheels[i].wh_arm_node->Forces -= cforce;
            ar_wheels[i].wh_near_attach_node->Forces += cforce;
        }

        ar_wheels[i].wh_last_torque = ar_wheels[i].wh_torque;
        ar_wheels[i].wh_torque = 0.0f;
    }

    ar_avg_wheel_speed = ar_avg_wheel_speed * 0.995f + ar_wheel_speed * 0.005f;
    if (ar_engine)
        ar_engine->setWheelSpin(ar_wheel_spin * RAD_PER_SEC_TO_RPM);
}

void Actor::CalcShocks(bool doUpdate, int num_steps)
{
    if (ar_has_active_shocks && m_stabilizer_shock_request)
    {
        if ((m_stabilizer_shock_request == 1 && m_stabilizer_shock_ratio < 0.1f) ||
            (m_stabilizer_shock_request == -1 && m_stabilizer_shock_ratio > -0.1f))
            m_stabilizer_shock_ratio += static_cast<float>(m_stabilizer_shock_request) * PHYSICS_DT * STAB_RATE;

        for (int i = 0; i < ar_num_shocks; i++)
        {
            if (ar_shocks[i].flags & SHOCK_FLAG_RACTIVE)
                ar_beams[ar_shocks[i].beamid].L = ar_beams[ar_shocks[i].beamid].refL * (1.0f + m_stabilizer_shock_ratio);
            else if (ar_shocks[i].flags & SHOCK_FLAG_LACTIVE)
                ar_beams[ar_shocks[i].beamid].L = ar_beams[ar_shocks[i].beamid].refL * (1.0f - m_stabilizer_shock_ratio);
        }
    }
    if (ar_has_active_shocks && doUpdate)
    {
        m_stabilizer_shock_sleep -= PHYSICS_DT * static_cast<float>(num_steps);
        float roll = std::asin(Math::Clamp(GetCameraRoll().dotProduct(Vector3::UNIT_Y), -1.0f, 1.0f));
        if (std::fabs(roll) > 0.2f) m_stabilizer_shock_sleep = -1.0f;
        if (std::fabs(roll) > 0.01f && m_stabilizer_shock_sleep < 0.0f)
        {
            if (roll > 0.0f && m_stabilizer_shock_request != -1) m_stabilizer_shock_request = 1;
            else if (roll < 0.0f && m_stabilizer_shock_request != 1) m_stabilizer_shock_request = -1;
            else { m_stabilizer_shock_request = 0; m_stabilizer_shock_sleep = 3.0f; }
        }
        else
        {
            m_stabilizer_shock_request = 0;
        }
    }
}

void Actor::CalcHydros()
{
    if (ar_hydro_dir_state != 0.0f || ar_hydro_dir_command != 0.0f)
    {
        if (!ar_hydro_speed_coupling_active)
        {
            float smoothing = 1.0f;
            float sensitivity = Math::Clamp(ar_steering_sensitivity, 0.5f, 2.0f);
            float diff = ar_hydro_dir_command - ar_hydro_dir_state;
            float rate = std::exp(-std::min(std::abs(diff), 1.0f) / sensitivity) * diff;
            ar_hydro_dir_state += (10.0f / smoothing) * PHYSICS_DT * rate;
        }
        else
        {
            float sens = Math::Clamp(ar_steering_sensitivity, 0.5f, 2.0f);
            if (ar_hydro_dir_command != 0.0f)
            {
                // Responsive touch/keyboard steering with smooth speed damping (never stalls at highway speed)
                float rate = ar_hydro_speed_coupling_enabled
                    ? std::max(1.35f, 3.4f / (1.0f + std::abs(ar_wheel_speed) * 0.045f))
                    : 3.4f;
                rate *= sens;
                float step = PHYSICS_DT * rate;
                if (ar_hydro_dir_state > ar_hydro_dir_command)
                    ar_hydro_dir_state = std::max(ar_hydro_dir_command, ar_hydro_dir_state - step);
                else
                    ar_hydro_dir_state = std::min(ar_hydro_dir_command, ar_hydro_dir_state + step);
            }
            else
            {
                // Smooth self-centering only when steering input is released
                float dirdelta = PHYSICS_DT * (2.4f * sens);
                if (ar_hydro_dir_state > dirdelta) ar_hydro_dir_state -= dirdelta;
                else if (ar_hydro_dir_state < -dirdelta) ar_hydro_dir_state += dirdelta;
                else ar_hydro_dir_state = 0.0f;
            }
        }
        ar_hydro_dir_state = Math::Clamp(ar_hydro_dir_state, -1.0f, 1.0f);
    }

    for (auto& hydrobeam : ar_hydros)
    {
        float cstate = 0.0f;
        int div = 0;
        if (hydrobeam.hb_flags & HYDRO_FLAG_SPEED)
        {
            if (ar_wheel_speed < 12.0f)
                cstate += ar_hydro_dir_state * (12.0f - ar_wheel_speed) / 12.0f;
            div++;
        }
        if (hydrobeam.hb_flags & HYDRO_FLAG_DIR)
        {
            cstate += ar_hydro_dir_state;
            div++;
        }
        if (hydrobeam.hb_flags & HYDRO_FLAG_AILERON) { cstate += ar_hydro_aileron_state; div++; }
        if (hydrobeam.hb_flags & HYDRO_FLAG_RUDDER) { cstate += ar_hydro_rudder_state; div++; }
        if (hydrobeam.hb_flags & HYDRO_FLAG_ELEVATOR) { cstate += ar_hydro_elevator_state; div++; }
        if (hydrobeam.hb_flags & HYDRO_FLAG_REV_AILERON) { cstate -= ar_hydro_aileron_state; div++; }
        if (hydrobeam.hb_flags & HYDRO_FLAG_REV_RUDDER) { cstate -= ar_hydro_rudder_state; div++; }
        if (hydrobeam.hb_flags & HYDRO_FLAG_REV_ELEVATOR) { cstate -= ar_hydro_elevator_state; div++; }

        cstate = Math::Clamp(cstate, -1.0f, 1.0f);
        if (div)
        {
            cstate /= static_cast<float>(div);
            cstate = hydrobeam.hb_inertia.CalcCmdKeyDelay(cstate, PHYSICS_DT);
            if (!(hydrobeam.hb_flags & HYDRO_FLAG_SPEED) && !hydrobeam.hb_anim_flags)
                ar_hydro_dir_wheel_display = cstate;
            float factor = 1.0f - cstate * hydrobeam.hb_speed;
            ar_beams[hydrobeam.hb_beam_index].L = hydrobeam.hb_ref_length * factor;
        }
    }
}

void Actor::CalcCommands(bool doUpdate)
{
    if (!m_has_command_beams) return;
    // Command key length modulation preserved for extendable rigs
    for (int i = 1; i <= MAX_COMMANDS; i++)
    {
        ar_command_key[i].commandValue = std::max(ar_command_key[i].playerInputValue, ar_command_key[i].triggerInputValue);
        ar_command_key[i].triggerInputValue = 0.0f;
        for (auto& cmd_beam : ar_command_key[i].beams)
        {
            int bbeam = cmd_beam.cmb_beam_index;
            if (bbeam >= ar_num_beams || ar_beams[bbeam].refL == 0.0f) continue;
            float v = ar_command_key[i].command_inertia.CalcCmdKeyDelay(ar_command_key[i].commandValue, PHYSICS_DT);
            int dir = cmd_beam.cmb_is_contraction ? -1 : 1;
            float clen = ar_beams[bbeam].L / ar_beams[bbeam].refL;
            if ((dir > 0 && clen < cmd_beam.cmb_boundary_length) || (dir < 0 && clen > cmd_beam.cmb_boundary_length))
                ar_beams[bbeam].L *= (1.0f + dir * cmd_beam.cmb_speed * v * PHYSICS_DT / ar_beams[bbeam].L);
        }
    }
}

void Actor::CalcTruckEngine(bool doUpdate)
{
    if (ar_engine)
        ar_engine->UpdateEngine(PHYSICS_DT, doUpdate ? 1 : 0);
}

void Actor::CalcBeams(bool trigger_hooks)
{
    for (int i = 0; i < ar_num_beams; i++)
    {
        if (!ar_beams[i].bm_disabled && !ar_beams[i].bm_inter_actor)
        {
            Vector3 dis = ar_beams[i].p1->RelPosition - ar_beams[i].p2->RelPosition;
            Real dislen = dis.squaredLength();
            Real inverted_dislen = fast_invSqrt(dislen);
            dislen *= inverted_dislen;

            Real difftoBeamL = dislen - ar_beams[i].L;
            Real k = ar_beams[i].k;
            Real d = ar_beams[i].d;
            float v = (ar_beams[i].p1->Velocity - ar_beams[i].p2->Velocity).dotProduct(dis) * inverted_dislen;

            if (ar_beams[i].bounded == SHOCK1)
            {
                float interp_ratio = 0.0f;
                if (difftoBeamL > ar_beams[i].longbound * ar_beams[i].L)
                    interp_ratio = difftoBeamL - ar_beams[i].longbound * ar_beams[i].L;
                else if (difftoBeamL < -ar_beams[i].shortbound * ar_beams[i].L)
                    interp_ratio = -difftoBeamL - ar_beams[i].shortbound * ar_beams[i].L;

                if (interp_ratio != 0.0f)
                {
                    float tspring = DEFAULT_SPRING;
                    float tdamp = DEFAULT_DAMP;
                    if (ar_beams[i].bm_type == BEAM_HYDRO && ar_beams[i].shock)
                    {
                        tspring = ar_beams[i].shock->sbd_spring;
                        tdamp = ar_beams[i].shock->sbd_damp;
                    }
                    k += (tspring - k) * interp_ratio;
                    d += (tdamp - d) * interp_ratio;
                }
            }
            else if (ar_beams[i].bounded == SHOCK2)
            {
                this->CalcShocks2(i, difftoBeamL, k, d, v);
            }
            else if (ar_beams[i].bounded == SHOCK3)
            {
                this->CalcShocks3(i, difftoBeamL, k, d, v);
            }
            else if (ar_beams[i].bounded == SUPPORTBEAM)
            {
                if (difftoBeamL > 0.0f)
                {
                    k = 0.0f;
                    d *= 0.1f;
                    float break_limit = (ar_beams[i].longbound > 0.0f) ? ar_beams[i].longbound : SUPPORT_BEAM_LIMIT_DEFAULT;
                    if (difftoBeamL > ar_beams[i].L * break_limit)
                    {
                        ar_beams[i].bm_broken = true;
                        ar_beams[i].bm_disabled = true;
                    }
                }
            }
            else if (ar_beams[i].bounded == ROPE)
            {
                if (difftoBeamL < 0.0f)
                {
                    k = 0.0f;
                    d *= 0.1f;
                }
            }

            if (trigger_hooks && ar_beams[i].bounded && ar_beams[i].bm_type == BEAM_HYDRO)
            {
                ar_beams[i].debug_k = k * std::abs(difftoBeamL);
                ar_beams[i].debug_d = d * std::abs(v);
                ar_beams[i].debug_v = std::abs(v);
            }

            float slen = -k * difftoBeamL - d * v;
            ar_beams[i].stress = slen;

            float len = std::abs(slen);
            if (len > ar_beams[i].minmaxposnegstress)
            {
                if (ar_beams[i].bm_type == BEAM_NORMAL && ar_beams[i].bounded != SHOCK1 && k != 0.0f)
                {
                    if (slen > ar_beams[i].maxposstress && difftoBeamL < 0.0f)
                    {
                        Real yield_length = ar_beams[i].maxposstress / k;
                        Real deform = difftoBeamL + yield_length * (1.0f - ar_beams[i].plastic_coef);
                        Real Lold = ar_beams[i].L;
                        ar_beams[i].L += deform;
                        ar_beams[i].L = std::max(MIN_BEAM_LENGTH, ar_beams[i].L);
                        if (std::fabs(ar_beams[i].L - ar_beams[i].refL) > 0.015f)
                        {
                            ar_beams[i].p1->nd_damaged = true;
                            ar_beams[i].p2->nd_damaged = true;
                        }
                        slen = slen - (slen - ar_beams[i].maxposstress) * 0.5f;
                        len = slen;
                        if (ar_beams[i].L > 0.0f && Lold > ar_beams[i].L)
                        {
                            ar_beams[i].maxposstress *= Lold / ar_beams[i].L;
                            ar_beams[i].minmaxposnegstress = std::min(ar_beams[i].maxposstress, -ar_beams[i].maxnegstress);
                            ar_beams[i].minmaxposnegstress = std::min(ar_beams[i].minmaxposnegstress, ar_beams[i].strength);
                        }
                    }
                    else if (slen < ar_beams[i].maxnegstress && difftoBeamL > 0.0f)
                    {
                        Real yield_length = ar_beams[i].maxnegstress / k;
                        Real deform = difftoBeamL + yield_length * (1.0f - ar_beams[i].plastic_coef);
                        Real Lold = ar_beams[i].L;
                        ar_beams[i].L += deform;
                        if (std::fabs(ar_beams[i].L - ar_beams[i].refL) > 0.015f)
                        {
                            ar_beams[i].p1->nd_damaged = true;
                            ar_beams[i].p2->nd_damaged = true;
                        }
                        slen = slen - (slen - ar_beams[i].maxnegstress) * 0.5f;
                        len = -slen;
                        if (Lold > 0.0f && ar_beams[i].L > Lold)
                        {
                            ar_beams[i].maxnegstress *= ar_beams[i].L / Lold;
                            ar_beams[i].minmaxposnegstress = std::min(ar_beams[i].maxposstress, -ar_beams[i].maxnegstress);
                            ar_beams[i].minmaxposnegstress = std::min(ar_beams[i].minmaxposnegstress, ar_beams[i].strength);
                        }
                        ar_beams[i].strength -= deform * k;
                    }
                }

                if (len > ar_beams[i].strength)
                {
                    if (!((ar_beams[i].p1->nd_cab_node && GetNumActiveConnectedBeams(ar_beams[i].p1->pos) < 3) ||
                          (ar_beams[i].p2->nd_cab_node && GetNumActiveConnectedBeams(ar_beams[i].p2->pos) < 3)))
                    {
                        slen = 0.0f;
                        ar_beams[i].bm_broken = true;
                        ar_beams[i].bm_disabled = true;
                        ar_beams[i].p1->nd_damaged = true;
                        ar_beams[i].p2->nd_damaged = true;

                        if (ar_beams[i].detacher_group > 0)
                        {
                            for (int j = 0; j < ar_num_beams; j++)
                            {
                                if (std::abs(ar_beams[j].detacher_group) == ar_beams[i].detacher_group)
                                {
                                    ar_beams[j].bm_broken = true;
                                    ar_beams[j].bm_disabled = true;
                                }
                            }
                            for (const wheeldetacher_t& wd : ar_wheeldetachers)
                            {
                                if (wd.wd_detacher_group == ar_beams[i].detacher_group)
                                    ar_wheels[wd.wd_wheel_id].wh_is_detached = true;
                            }
                        }
                    }
                    else
                    {
                        ar_beams[i].strength = 2.0f * ar_beams[i].minmaxposnegstress;
                    }
                }
            }

            Vector3 f = dis * (slen * inverted_dislen);
            ar_beams[i].p1->Forces += f;
            ar_beams[i].p2->Forces -= f;
        }
    }
}

void Actor::CalcShocks2(int i, Real difftoBeamL, Real& k, Real& d, Real v)
{
    if (!ar_beams[i].shock) return;
    shock_t* sh = ar_beams[i].shock;
    if (v > 0.0f)
    {
        k = sh->springout;
        d = sh->dampout;
        float logafactor = 1.0f;
        if (ar_beams[i].longbound != 0.0f)
        {
            logafactor = difftoBeamL / (ar_beams[i].longbound * ar_beams[i].L);
            logafactor = std::min(logafactor * logafactor, 1.0f);
        }
        k += sh->sprogout * k * logafactor;
        d += sh->dprogout * d * logafactor;
    }
    else
    {
        k = sh->springin;
        d = sh->dampin;
        float logafactor = 1.0f;
        if (ar_beams[i].shortbound != 0.0f)
        {
            logafactor = difftoBeamL / (ar_beams[i].shortbound * ar_beams[i].L);
            logafactor = std::min(logafactor * logafactor, 1.0f);
        }
        k += sh->sprogin * k * logafactor;
        d += sh->dprogin * d * logafactor;
    }

    if (sh->flags & SHOCK_FLAG_SOFTBUMP)
    {
        float beamsLep = ar_beams[i].L * 0.8f;
        float longboundprelimit = ar_beams[i].longbound * beamsLep;
        float shortboundprelimit = -ar_beams[i].shortbound * beamsLep;
        if (difftoBeamL > longboundprelimit)
        {
            k = sh->springout; d = sh->dampout;
            float logafactor = (ar_beams[i].longbound != 0.0f) ? std::min(std::pow(difftoBeamL / (ar_beams[i].longbound * ar_beams[i].L), 2.0f), 1.0f) : 1.0f;
            k += sh->sprogout * k * logafactor; d += sh->dprogout * d * logafactor;
            float sbFactor = (ar_beams[i].longbound != 0.0f) ? std::min(std::pow(((difftoBeamL - longboundprelimit) * 5.0f) / (ar_beams[i].longbound * ar_beams[i].L), 2.0f), 1.0f) : 1.0f;
            k += (k + 100.0f) * sh->sprogout * sbFactor; d += (d + 100.0f) * sh->dprogout * sbFactor;
            if (v < 0.0f) { k = sh->springin; d = sh->dampin; }
        }
        else if (difftoBeamL < shortboundprelimit)
        {
            k = sh->springin; d = sh->dampin;
            float logafactor = (ar_beams[i].shortbound != 0.0f) ? std::min(std::pow(difftoBeamL / (ar_beams[i].shortbound * ar_beams[i].L), 2.0f), 1.0f) : 1.0f;
            k += sh->sprogin * k * logafactor; d += sh->dprogin * d * logafactor;
            float sbFactor = (ar_beams[i].shortbound != 0.0f) ? std::min(std::pow(((difftoBeamL - shortboundprelimit) * 5.0f) / (ar_beams[i].shortbound * ar_beams[i].L), 2.0f), 1.0f) : 1.0f;
            k += (k + 100.0f) * sh->sprogout * sbFactor; d += (d + 100.0f) * sh->dprogout * sbFactor;
            if (v > 0.0f) { k = sh->springout; d = sh->dampout; }
        }
        if (difftoBeamL > ar_beams[i].longbound * ar_beams[i].L || difftoBeamL < -ar_beams[i].shortbound * ar_beams[i].L)
        {
            k = std::max(k, sh->sbd_spring);
            d = std::max(d, sh->sbd_damp);
        }
    }
    else if (difftoBeamL > ar_beams[i].longbound * ar_beams[i].L || difftoBeamL < -ar_beams[i].shortbound * ar_beams[i].L)
    {
        k = sh->sbd_spring;
        d = sh->sbd_damp;
    }
}

void Actor::CalcShocks3(int i, Real difftoBeamL, Real& k, Real& d, Real v)
{
    if (!ar_beams[i].shock) return;
    shock_t* sh = ar_beams[i].shock;
    if (difftoBeamL > ar_beams[i].longbound * ar_beams[i].L)
    {
        float interp_ratio = difftoBeamL - ar_beams[i].longbound * ar_beams[i].L;
        k += (sh->sbd_spring - k) * interp_ratio;
        d += (sh->sbd_damp - d) * interp_ratio;
    }
    else if (difftoBeamL < -ar_beams[i].shortbound * ar_beams[i].L)
    {
        float interp_ratio = -difftoBeamL - ar_beams[i].shortbound * ar_beams[i].L;
        k += (sh->sbd_spring - k) * interp_ratio;
        d += (sh->sbd_damp - d) * interp_ratio;
    }
    else if (v > 0.0f)
    {
        v = Math::Clamp(std::abs(v), 0.15f, 20.0f);
        k = sh->springout;
        d = (sh->dampout * sh->dslowout * std::min(v, sh->splitout) +
             sh->dampout * sh->dfastout * std::max(0.0f, v - sh->splitout)) / v;
    }
    else if (v < 0.0f)
    {
        v = Math::Clamp(std::abs(v), 0.15f, 20.0f);
        k = sh->springin;
        d = (sh->dampin * sh->dslowin * std::min(v, sh->splitin) +
             sh->dampin * sh->dfastin * std::max(0.0f, v - sh->splitin)) / v;
    }
}

void Actor::CalcCabCollisions()
{
    for (int i = 0; i < ar_num_nodes; i++)
        ar_nodes[i].nd_has_mesh_contact = false;

    if (m_intra_point_col_detector)
    {
        m_intra_point_col_detector->UpdateIntraPoint();
        ResolveIntraActorCollisions(
            PHYSICS_DT,
            *m_intra_point_col_detector,
            ar_num_collcabs,
            ar_collcabs,
            ar_cabs,
            ar_intra_collcabrate,
            ar_nodes,
            ar_collision_range,
            ar_submesh_ground_model);
    }
}

void Actor::CalculateAveragePosition()
{
    if (ar_num_nodes == 0) return;
    Vector3 aposition = Vector3::ZERO;
    for (int n = 0; n < ar_num_nodes; n++)
        aposition += ar_nodes[n].AbsPosition;
    m_avg_node_position = aposition / static_cast<float>(ar_num_nodes);
}

void Actor::UpdateBoundingBoxes()
{
    ar_bounding_box = AxisAlignedBox::BOX_NULL;
    for (int i = 0; i < ar_num_nodes; i++)
        ar_bounding_box.merge(ar_nodes[i].AbsPosition);
    ar_bounding_box.setMinimum(ar_bounding_box.getMinimum() - BOUNDING_BOX_PADDING);
    ar_bounding_box.setMaximum(ar_bounding_box.getMaximum() + BOUNDING_BOX_PADDING);
}

void Actor::UpdatePhysicsOrigin()
{
    if (ar_num_nodes > 0 && ar_nodes[0].RelPosition.squaredLength() > 10000.0f)
    {
        Vector3 offset = ar_nodes[0].RelPosition;
        ar_origin += offset;
        for (int i = 0; i < ar_num_nodes; i++)
            ar_nodes[i].RelPosition -= offset;
    }
}

Vector3 Actor::GetCameraDir() const
{
    if (ar_num_nodes == 0) return Vector3::UNIT_X;
    return (ar_nodes[ar_main_camera_node_pos].RelPosition - ar_nodes[ar_main_camera_node_dir].RelPosition).normalisedCopy();
}

Vector3 Actor::GetCameraRoll() const
{
    if (ar_num_nodes == 0) return Vector3::UNIT_Z;
    return (ar_nodes[ar_main_camera_node_pos].RelPosition - ar_nodes[ar_main_camera_node_roll].RelPosition).normalisedCopy();
}

Vector3 Actor::GetDirection() const
{
    return ar_main_camera_dir_corr * this->GetCameraDir();
}

Vector3 Actor::GetUp() const
{
    Vector3 dir = GetDirection();
    Vector3 roll = ar_main_camera_dir_corr * GetCameraRoll();
    Vector3 up = dir.crossProduct(roll);
    if (up.y < 0.0f) up = -up;
    up.normalise();
    return up;
}

float Actor::GetRotation() const
{
    Vector3 dir = GetDirection();
    return std::atan2(dir.dotProduct(Vector3::UNIT_X), dir.dotProduct(-Vector3::UNIT_Z));
}

float Actor::GetSpeedMs() const
{
    if (ar_num_nodes == 0) return 0.0f;
    Vector3 vsum = Vector3::ZERO;
    for (int i = 0; i < ar_num_nodes; i++) vsum += ar_nodes[i].Velocity;
    return (vsum / static_cast<float>(ar_num_nodes)).length();
}

int Actor::GetBrokenBeamCount() const
{
    int count = 0;
    for (int i = 0; i < ar_num_beams; i++)
        if (ar_beams[i].bm_broken) count++;
    return count;
}

int Actor::GetDeformedBeamCount() const
{
    int count = 0;
    for (int i = 0; i < ar_num_beams; i++)
    {
        if (ar_beams[i].bm_type == BEAM_NORMAL && ar_beams[i].bounded == NOSHOCK &&
            std::fabs(ar_beams[i].L - ar_beams[i].refL) > 0.002f)
        {
            count++;
        }
    }
    return count;
}

int Actor::GetActiveGroundContacts() const
{
    int count = 0;
    for (int i = 0; i < ar_num_nodes; i++)
        if (ar_nodes[i].nd_has_ground_contact || ar_nodes[i].nd_has_mesh_contact) count++;
    return count;
}

void Actor::ResetPosition(const Vector3& spawnPos, const Quaternion& spawnRot)
{
    m_spawn_position = spawnPos;
    m_spawn_rotation = spawnRot;
    SoftReset();
}

void Actor::SoftReset()
{
    ar_ongoing_reset = true;
    ar_origin = m_spawn_position;
    for (int i = 0; i < ar_num_nodes; i++)
    {
        ar_nodes[i].AbsPosition = m_spawn_position + ar_initial_node_positions[i];
        ar_nodes[i].RelPosition = ar_nodes[i].AbsPosition - ar_origin;
        ar_nodes[i].Velocity = Vector3::ZERO;
        ar_nodes[i].Forces = Vector3::ZERO;
        ar_nodes[i].nd_has_ground_contact = false;
        ar_nodes[i].nd_has_mesh_contact = false;
        ar_nodes[i].nd_damaged = false;
        ar_nodes[i].nd_avg_collision_slip = 0.0f;
        ar_nodes[i].nd_last_collision_slip = Vector3::ZERO;
        ar_nodes[i].nd_last_collision_force = Vector3::ZERO;
    }
    for (int i = 0; i < ar_num_beams; i++)
    {
        ar_beams[i].L = ar_initial_beam_lengths[i];
        ar_beams[i].refL = ar_initial_beam_lengths[i];
        ar_beams[i].strength = ar_initial_beam_strengths[i];
        ar_beams[i].maxposstress = ar_initial_beam_maxposstress[i];
        ar_beams[i].maxnegstress = ar_initial_beam_maxnegstress[i];
        ar_beams[i].minmaxposnegstress = ar_initial_beam_minmaxstress[i];
        ar_beams[i].stress = 0.0f;
        ar_beams[i].bm_broken = false;
        ar_beams[i].bm_disabled = false;
    }
    for (int i = 0; i < ar_num_wheels; i++)
    {
        ar_wheels[i].wh_speed = 0.0f;
        ar_wheels[i].wh_avg_speed = 0.0f;
        ar_wheels[i].wh_torque = 0.0f;
        ar_wheels[i].wh_last_torque = 0.0f;
        ar_wheels[i].wh_last_retorque = 0.0f;
        ar_wheels[i].wh_is_detached = false;
    }
    ar_hydro_dir_command = 0.0f;
    ar_hydro_dir_state = 0.0f;
    ar_brake = 0.0f;
    ar_wheel_speed = 0.0f;
    ar_wheel_spin = 0.0f;
    ar_avg_wheel_speed = 0.0f;
    if (ar_engine) ar_engine->startEngine();
    CalculateAveragePosition();
    UpdateBoundingBoxes();
    for (auto& fb : ar_flexbodies) fb.Reset(*this);
    for (auto& wv : ar_wheel_visuals) wv.UpdateTire(*this);
    ar_ongoing_reset = false;
}

void Actor::LoadFlexBodyMeshes(const std::unordered_map<std::string, std::vector<uint8_t>>& meshBuffers)
{
    ar_loaded_meshes.clear();
    ar_flexbodies.clear();
    ar_wheel_visuals.clear();

    for (const auto& kv : meshBuffers)
    {
        RawMeshData rm;
        if (ParseRorMeshBinary(kv.second.data(), kv.second.size(), rm))
            ar_loaded_meshes[kv.first] = std::move(rm);
    }

    for (const auto& def : ar_flexbody_defs)
    {
        auto it = ar_loaded_meshes.find(def.meshName);
        if (it == ar_loaded_meshes.end()) continue;
        FlexBodyInstance inst;
        if (inst.Init(*this, def, it->second))
            ar_flexbodies.push_back(std::move(inst));
    }

    for (int wi = 0; wi < ar_num_wheels; ++wi)
    {
        if (!ar_wheels[wi].wh_rim_mesh.empty())
        {
            FlexWheelVisual wv;
            if (wv.Init(*this, wi))
                ar_wheel_visuals.push_back(std::move(wv));
        }
    }
}

void Actor::UpdateFlexBodies()
{
    for (auto& fb : ar_flexbodies)
        fb.Compute(*this);
    for (auto& wv : ar_wheel_visuals)
        wv.UpdateTire(*this);
}

void Actor::SetThrottle(float throttle)
{
    throttle = Math::Clamp(throttle, 0.0f, 1.0f);
    if (ar_engine) ar_engine->autoSetAcc(throttle);
}

void Actor::SetBrake(float brake)
{
    ar_brake = Math::Clamp(brake, 0.0f, 1.0f);
}

void Actor::SetSteering(float steer)
{
    ar_hydro_dir_command = Math::Clamp(steer, -1.0f, 1.0f);
}

void Actor::SetParkingBrake(bool engaged)
{
    ar_parking_brake = engaged;
}

void Actor::ToggleParkingBrake()
{
    ar_parking_brake = !ar_parking_brake;
}

void Actor::SetReverse(bool reverse)
{
    if (!ar_engine) return;
    if (reverse)
    {
        if (ar_engine->getAutoMode() < SimGearboxMode::MANUAL)
            ar_engine->autoShiftSet(Engine::REAR);
        else
            ar_engine->setGear(-1);
    }
    else
    {
        if (ar_engine->getAutoMode() < SimGearboxMode::MANUAL)
            ar_engine->autoShiftSet(Engine::DRIVE);
        else
            ar_engine->setGear(1);
    }
}

void Actor::ToggleReverse()
{
    if (!ar_engine) return;
    SetReverse(ar_engine->getGear() >= 0);
}

void Actor::ShiftGearUp()
{
    if (ar_engine) ar_engine->shift(1);
}

void Actor::ShiftGearDown()
{
    if (ar_engine) ar_engine->shift(-1);
}

void Actor::ToggleGearboxMode()
{
    if (ar_engine) ar_engine->toggleAutoMode();
}

void Actor::SetCommandInput(int cmdIndex, float val)
{
    if (cmdIndex >= 1 && cmdIndex <= MAX_COMMANDS)
        ar_command_key[cmdIndex].playerInputValue = Math::Clamp(val, 0.0f, 1.0f);
}
